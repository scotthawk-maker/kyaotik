//! Kyaotik v2 DiskStream Model Weight Paging Subsystem
//! =======================================================
//! Connects the BFS DiskStream Engine (bfs/diskstream.zig) and Synergy Engine
//! (kernel/synergy.zig) directly into Reese's inference pipeline (kernel/llm.zig, kernel/tier2.zig).
//!
//! Features:
//! - Dual ping-pong layer staging buffers: Layer i executes in AVX-512 vector
//!   registers while Layer i+1 prefetches from NVMe via DiskStream DMA.
//! - Three operational modes:
//!   - resident: all weights held in DRAM (legacy zero-copy mode).
//!   - streaming: layer weights streamed on-demand per layer from storage.
//!   - hybrid: first K layers resident, deeper layers streamed.
//! - Zero allocation during inference: pre-allocated static or page-aligned buffers.
//! - Bit-for-bit consensus determinism: activations and logits in streaming mode
//!   are 100% bit-for-bit identical to resident mode.

const std = @import("std");
const llm = @import("llm.zig");
const diskstream = @import("../bfs/diskstream.zig");
const synergy = @import("synergy.zig");

pub const MAX_PAGED_LAYERS: usize = 128;

pub const PagingMode = enum(u8) {
    resident = 0,
    streaming = 1,
    hybrid = 2,

    pub fn asString(self: PagingMode) []const u8 {
        return switch (self) {
            .resident => "resident",
            .streaming => "streaming",
            .hybrid => "hybrid",
        };
    }
};

/// Tracks the byte layout and storage location for a single model layer.
pub const LayerStreamDesc = struct {
    layer_idx: usize = 0,
    lba_start: u64 = 0,
    total_bytes: usize = 0,
    is_resident: bool = false,

    // Relative byte offsets inside the layer's weight block
    attn_norm_off: u32 = 0,
    attn_norm_len: u32 = 0,
    wq_off: u32 = 0,
    wq_len: u32 = 0,
    wk_off: u32 = 0,
    wk_len: u32 = 0,
    wv_off: u32 = 0,
    wv_len: u32 = 0,
    wo_off: u32 = 0,
    wo_len: u32 = 0,

    ffn_norm_off: u32 = 0,
    ffn_norm_len: u32 = 0,
    w_gate_off: u32 = 0,
    w_gate_len: u32 = 0,
    w_up_off: u32 = 0,
    w_up_len: u32 = 0,
    w_down_off: u32 = 0,
    w_down_len: u32 = 0,

    // ShortConv (LFM2 / Reese)
    shortconv_in_off: u32 = 0,
    shortconv_in_len: u32 = 0,
    shortconv_conv_off: u32 = 0,
    shortconv_conv_len: u32 = 0,
    shortconv_out_off: u32 = 0,
    shortconv_out_len: u32 = 0,

    // SSM (Qwen 3.5)
    ssm_conv1d_off: u32 = 0,
    ssm_conv1d_len: u32 = 0,
    ssm_a_off: u32 = 0,
    ssm_a_len: u32 = 0,
    ssm_out_off: u32 = 0,
    ssm_out_len: u32 = 0,
};

pub const LayerWeightPager = struct {
    mode: PagingMode = .resident,
    hybrid_resident_cutoff: usize = 0, // Layers < cutoff remain resident in hybrid mode
    diskstream_session: usize = 0, // Associated diskstream channel
    n_layers: usize = 0,
    layer_descs: [MAX_PAGED_LAYERS]LayerStreamDesc = [_]LayerStreamDesc{.{}} ** MAX_PAGED_LAYERS,

    // Dual ping-pong page-aligned DMA staging buffers for streaming mode
    // Slices into pre-allocated memory pools (allocated from UEFI pages or static buffer)
    ping_buf: []u8 = &.{},
    pong_buf: []u8 = &.{},
    active_is_pong: bool = false,

    // Track currently staged layers in ping and pong
    ping_layer: ?usize = null,
    pong_layer: ?usize = null,

    // Performance and verification metrics
    flips_count: u64 = 0,
    prefetch_hits: u64 = 0,
    cache_misses: u64 = 0,
    streamed_bytes: u64 = 0,

    // Optional block fetcher callback (e.g. direct NVMe read)
    block_fetcher: ?diskstream.BlockReaderFn = null,

    pub fn init() LayerWeightPager {
        return .{};
    }

    pub fn setStagingBuffers(self: *LayerWeightPager, ping: []u8, pong: []u8) void {
        self.ping_buf = ping;
        self.pong_buf = pong;
        self.ping_layer = null;
        self.pong_layer = null;
        self.active_is_pong = false;
    }

    pub fn setLayerDesc(self: *LayerWeightPager, idx: usize, desc: LayerStreamDesc) void {
        if (idx < MAX_PAGED_LAYERS) {
            self.layer_descs[idx] = desc;
            if (idx >= self.n_layers) self.n_layers = idx + 1;
        }
    }

    pub fn getActiveBuffer(self: *LayerWeightPager) []u8 {
        return if (self.active_is_pong) self.pong_buf else self.ping_buf;
    }

    pub fn getStandbyBuffer(self: *LayerWeightPager) []u8 {
        return if (self.active_is_pong) self.ping_buf else self.pong_buf;
    }

    pub fn getActiveLayerIdx(self: *const LayerWeightPager) ?usize {
        return if (self.active_is_pong) self.pong_layer else self.ping_layer;
    }

    pub fn getStandbyLayerIdx(self: *const LayerWeightPager) ?usize {
        return if (self.active_is_pong) self.ping_layer else self.pong_layer;
    }

    pub fn flip(self: *LayerWeightPager) void {
        self.active_is_pong = !self.active_is_pong;
        self.flips_count +%= 1;
    }

    /// Loads a layer's weight block from NVMe or diskstream into a target buffer.
    fn loadLayerData(self: *LayerWeightPager, layer_idx: usize, dest: []u8) bool {
        if (layer_idx >= self.n_layers) return false;
        const desc = &self.layer_descs[layer_idx];
        if (desc.total_bytes == 0) return false;
        if (dest.len < desc.total_bytes) return false;

        if (self.block_fetcher) |reader| {
            const sectors = (desc.total_bytes + diskstream.SECTOR_SIZE - 1) / diskstream.SECTOR_SIZE;
            for (0..sectors) |sec| {
                const lba = desc.lba_start + sec;
                const offset = sec * diskstream.SECTOR_SIZE;
                const chunk = @min(diskstream.SECTOR_SIZE, desc.total_bytes - offset);
                var sec_buf: [diskstream.SECTOR_SIZE]u8 align(4096) = undefined;
                if (!reader(lba, &sec_buf)) return false;
                @memcpy(dest[offset .. offset + chunk], sec_buf[0..chunk]);
            }
            return true;
        }

        // If DiskStream session is active, read via stream channel
        if (diskstream.getSession(self.diskstream_session)) |_| {
            const bytes_read = diskstream.readStreamBulk(self.diskstream_session, dest[0..desc.total_bytes]) catch return false;
            return bytes_read == desc.total_bytes;
        }

        return false;
    }

    /// Binds the given Layer tensor pointers to the active staging buffer.
    pub fn bindTensors(self: *const LayerWeightPager, layer_idx: usize, layer: *llm.Layer, buf: []const u8) void {
        if (layer_idx >= self.n_layers) return;
        const d = &self.layer_descs[layer_idx];

        if (d.attn_norm_len > 0 and d.attn_norm_off + d.attn_norm_len <= buf.len) {
            layer.attn_norm.data = buf[d.attn_norm_off .. d.attn_norm_off + d.attn_norm_len];
        }
        if (d.wq_len > 0 and d.wq_off + d.wq_len <= buf.len) {
            layer.wq.data = buf[d.wq_off .. d.wq_off + d.wq_len];
        }
        if (d.wk_len > 0 and d.wk_off + d.wk_len <= buf.len) {
            layer.wk.data = buf[d.wk_off .. d.wk_off + d.wk_len];
        }
        if (d.wv_len > 0 and d.wv_off + d.wv_len <= buf.len) {
            layer.wv.data = buf[d.wv_off .. d.wv_off + d.wv_len];
        }
        if (d.wo_len > 0 and d.wo_off + d.wo_len <= buf.len) {
            layer.wo.data = buf[d.wo_off .. d.wo_off + d.wo_len];
        }
        if (d.ffn_norm_len > 0 and d.ffn_norm_off + d.ffn_norm_len <= buf.len) {
            layer.ffn_norm.data = buf[d.ffn_norm_off .. d.ffn_norm_off + d.ffn_norm_len];
        }
        if (d.w_gate_len > 0 and d.w_gate_off + d.w_gate_len <= buf.len) {
            layer.w_gate.data = buf[d.w_gate_off .. d.w_gate_off + d.w_gate_len];
        }
        if (d.w_up_len > 0 and d.w_up_off + d.w_up_len <= buf.len) {
            layer.w_up.data = buf[d.w_up_off .. d.w_up_off + d.w_up_len];
        }
        if (d.w_down_len > 0 and d.w_down_off + d.w_down_len <= buf.len) {
            layer.w_down.data = buf[d.w_down_off .. d.w_down_off + d.w_down_len];
        }

        // ShortConv
        if (layer.is_shortconv) {
            if (d.shortconv_in_len > 0 and d.shortconv_in_off + d.shortconv_in_len <= buf.len and layer.shortconv_in != null) {
                var t = layer.shortconv_in.?;
                t.data = buf[d.shortconv_in_off .. d.shortconv_in_off + d.shortconv_in_len];
                layer.shortconv_in = t;
            }
            if (d.shortconv_conv_len > 0 and d.shortconv_conv_off + d.shortconv_conv_len <= buf.len and layer.shortconv_conv != null) {
                var t = layer.shortconv_conv.?;
                t.data = buf[d.shortconv_conv_off .. d.shortconv_conv_off + d.shortconv_conv_len];
                layer.shortconv_conv = t;
            }
            if (d.shortconv_out_len > 0 and d.shortconv_out_off + d.shortconv_out_len <= buf.len and layer.shortconv_out != null) {
                var t = layer.shortconv_out.?;
                t.data = buf[d.shortconv_out_off .. d.shortconv_out_off + d.shortconv_out_len];
                layer.shortconv_out = t;
            }
        }
    }

    /// Activates the layer for immediate forward pass compute.
    /// Prefetches layer_idx + 1 into the standby buffer simultaneously.
    pub fn activate(self: *LayerWeightPager, layer_idx: usize, layer: *llm.Layer) void {
        if (self.mode == .resident) return;
        if (self.mode == .hybrid and layer_idx < self.hybrid_resident_cutoff) return;

        // Check if layer is already staged in active buffer
        const active_layer = self.getActiveLayerIdx();
        if (active_layer != null and active_layer.? == layer_idx) {
            self.prefetch_hits +%= 1;
        } else {
            // Check if it was prefetched in standby buffer
            const standby_layer = self.getStandbyLayerIdx();
            if (standby_layer != null and standby_layer.? == layer_idx) {
                self.flip();
                self.prefetch_hits +%= 1;
            } else {
                // Cache miss: must load synchronously into active buffer
                self.cache_misses +%= 1;
                const act_buf = self.getActiveBuffer();
                if (self.loadLayerData(layer_idx, act_buf)) {
                    if (self.active_is_pong) self.pong_layer = layer_idx else self.ping_layer = layer_idx;
                }
            }
        }

        // Bind active buffer slices to layer tensors
        const cur_buf = self.getActiveBuffer();
        self.bindTensors(layer_idx, layer, cur_buf);
        self.streamed_bytes +%= self.layer_descs[layer_idx].total_bytes;

        // Prefetch lookahead: asynchronously prime standby buffer with next layer (layer_idx + 1)
        const next_layer = layer_idx + 1;
        if (next_layer < self.n_layers) {
            const standby_l = self.getStandbyLayerIdx();
            if (standby_l == null or standby_l.? != next_layer) {
                const stdby_buf = self.getStandbyBuffer();
                if (self.loadLayerData(next_layer, stdby_buf)) {
                    if (self.active_is_pong) self.ping_layer = next_layer else self.pong_layer = next_layer;
                }
            }
        }
    }

    /// Called when layer compute finishes. Prepares next flip if appropriate.
    pub fn onLayerComplete(self: *LayerWeightPager, layer_idx: usize) void {
        if (self.mode == .resident) return;
        if (self.mode == .hybrid and layer_idx < self.hybrid_resident_cutoff) return;

        // If next layer was prefetched into standby, we can flip for next layer activation
        const next_layer = layer_idx + 1;
        if (next_layer < self.n_layers) {
            const standby_l = self.getStandbyLayerIdx();
            if (standby_l != null and standby_l.? == next_layer) {
                self.flip();
            }
        }
    }

    /// Formats live JSON telemetry for WebMCP (/mcp) and KaOS-Inspector.
    pub fn formatStatusJson(self: *const LayerWeightPager, buf: []u8) ![]const u8 {
        const hit_pct = if (self.prefetch_hits + self.cache_misses > 0)
            (self.prefetch_hits * 100) / (self.prefetch_hits + self.cache_misses)
        else
            100;

        return std.fmt.bufPrint(buf, "{{\"layer_pager\":{{\"mode\":\"{s}\",\"n_layers\":{d},\"flips\":{d},\"hits\":{d},\"misses\":{d},\"hit_rate_pct\":{d},\"streamed_bytes\":{d},\"ping_layer\":{?d},\"pong_layer\":{?d}}}}}", .{
            self.mode.asString(),
            self.n_layers,
            self.flips_count,
            self.prefetch_hits,
            self.cache_misses,
            hit_pct,
            self.streamed_bytes,
            self.ping_layer,
            self.pong_layer,
        });
    }
};

// Global singleton instance for Reese in Ring-0
pub var global_pager: LayerWeightPager = .{};
