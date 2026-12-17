//! Kyaotik Organic Autonomic Substrate (Unified Energy Model - Epoch 75b)
//!
//! Implements biological operating system dynamics:
//! 1. Synaptic Memory Loom (Unified Energy Substrate, decaying weighted edge graph, zero-heap)
//! 2. Circadian Sleep & Dream Engine (Nightly memory replay, lateral leaps, attention, mass normalisation)
//! 3. Silicon Apoptosis Guard (Programmed cell death & sub-microsecond Ghost Vault regeneration)
//!
//! 100% zero-heap deterministic architecture (static BSS tables, zero allocator churn).

const std = @import("std");
const builtin = @import("builtin");
const cpuid = @import("cpuid.zig");
const ghost_vault = @import("ghost_vault.zig");
pub const organic_invariants = @import("organic_invariants.zig");

// ---- Parameters (spec §2.2 / tools/organic_energy_ref.py) ---------------------------------------
pub const MAX_SYNAPSES: usize = 64;
pub const MAX_EDGES: usize = 128;
pub const MAX_ASSOCIATIONS: usize = 8;
pub const E_MAX: u16 = 65535;
pub const E_NEW: u16 = 8192; // energy of a freshly allocated node
pub const E_TOUCH: u16 = 4096; // touch boost, attenuated by stability: E_TOUCH * (255 - s) / 255
pub const W_HEBB: u8 = 128; // touch co-activation edge weight increment
pub const W_LEAP: u8 = 64; // lateral-leap edge initial weight
pub const LAMBDA_DEFAULT: u16 = 16; // node decay, Q8 (16/256 = 6.25%/dream). API: lambda = 256 - decay_factor
pub const K_STAB: u32 = 192; // max fraction (Q8) of decay that stability can cancel (75%)
pub const LAMBDA_E: u32 = 16; // edge decay, Q8, rounded UP so every edge strictly decays
pub const B: u16 = 4096; // attention budget injected per dream
pub const H_UP: u8 = 128; // habituation added to the attention winner
pub const H_DECAY_SHIFT: u5 = 2; // habituation relaxes by h >> 2 per dream for non-winners
pub const SAL_CAP: u32 = 8192; // salience energy term capped here (== TH_HOT): hot nodes compete on novelty
pub const ALPHA: u8 = 16; // stability gain per dream while E > TH_HOT
pub const BETA: u8 = 32; // stability loss per dream while E < TH_COLD
pub const EPS: u16 = 128; // death threshold: E < EPS => freed, no exemptions
pub const TH_HOT: u16 = 8192; // Tier L1_HOT floor; stability-gain threshold; salience cap
pub const TH_COLD: u16 = 2048; // Tier DRAM_WARM floor; resurfacing band floor; leap eligibility; rehydrate floor
pub const E_TOTAL_MAX: u64 = 262144; // == 4*B*256/LAMBDA_DEFAULT, analytic steady-state mass ceiling
pub const RESURF_PULSE: u16 = 1024; // resurfacing pulse
pub const K_RESURF: usize = 1; // resurfacing draws per Divergent dream
pub const MAX_LEAPS_PER_DREAM: usize = 3; // lateral leaps per Divergent dream
pub const CREATIVE_TICKETS: usize = 2; // resurfacing lottery tickets for creative-domain tags
pub const DECAY_FACTOR_DEFAULT: u16 = 240; // API default mapping: lambda = 256 - 240 = 16

// Aliases for compatibility during transition:
pub const POTENTIATION_BOOST: u16 = E_TOUCH;
pub const DRAM_WARM_THRESHOLD: u16 = TH_HOT;
pub const NVME_COLD_THRESHOLD: u16 = TH_COLD;
pub const PRUNE_THRESHOLD: u16 = EPS;
pub const REHYDRATE_MIN_MATURITY: u8 = 16;

pub const MemoryTier = enum(u8) {
    L1_Cache_Hot = 0,
    DRAM_Warm = 1,
    NVMe_Cold = 2,
    Pruned_Evicted = 3,

    pub fn asString(self: MemoryTier) []const u8 {
        return switch (self) {
            .L1_Cache_Hot => "L1_HOT",
            .DRAM_Warm => "DRAM_WARM",
            .NVMe_Cold => "NVME_COLD",
            .Pruned_Evicted => "PRUNED",
        };
    }
};

/// Pure tier determination from energy (spec §2.4)
pub fn tierOf(energy: u16) MemoryTier {
    if (energy >= TH_HOT) return .L1_Cache_Hot;
    if (energy >= TH_COLD) return .DRAM_Warm;
    if (energy >= EPS) return .NVMe_Cold;
    return .Pruned_Evicted;
}

pub const Q16: u5 = 16;
pub const W_MAX_Q16: i32 = 127 << Q16;

/// Fixed-point Q16 multiplication
pub inline fn mulQ16(a: i32, b: i32) i32 {
    return @intCast((@as(i64, a) * b) >> Q16);
}

/// Oja's Fast Correlational Learning Rule (Normalized Hebbian Bounding)
/// Δwᵢ = η · y · (xᵢ − y · wᵢ)  --> Fixed point ||w||₂ = 1.0 (prevents saturation)
pub fn ojaUpdate(w: []i32, x: []const i32, y: i32, eta: i32) void {
    const y_clamped = std.math.clamp(y, -250 << Q16, 250 << Q16);
    const y_i64: i64 = y_clamped;
    const eta_i64: i64 = eta;

    for (w, x) |*wi, xi| {
        const wi_i64: i64 = wi.*;
        const xi_i64: i64 = xi;
        const pred_i64: i64 = (y_i64 * wi_i64) >> Q16;
        const err_i64: i64 = xi_i64 - pred_i64;
        const y_err_i64: i64 = (y_i64 * err_i64) >> Q16;
        const delta_i64: i64 = (eta_i64 * y_err_i64) >> Q16;
        const new_w = std.math.clamp(wi_i64 + delta_i64, -W_MAX_Q16, W_MAX_Q16);
        wi.* = @intCast(new_w);
    }
}

/// Turrigiano Multiplicative Homeostatic Synaptic Scaling
pub fn synapticScale(w: []i32, target_abs_sum: i64) void {
    var s: i128 = 0;
    for (w) |wi| {
        const abs_w: i128 = if (wi == std.math.minInt(i32))
            @as(i128, std.math.maxInt(i32)) + 1
        else
            @as(i128, @intCast(@abs(wi)));
        s += abs_w;
    }
    if (s <= target_abs_sum or s == 0) return;

    const target_i128: i128 = target_abs_sum;
    for (w) |*wi| {
        const num: i128 = @as(i128, wi.*) * target_i128;
        const rounded: i128 = if (num >= 0)
            @divTrunc(num * 2 + s, s * 2)
        else
            @divTrunc(num * 2 - s, s * 2);
        wi.* = @intCast(std.math.clamp(rounded, -W_MAX_Q16, W_MAX_Q16));
    }
}

pub const Handle = packed struct(u16) {
    slot: u6,
    gen: u10,
};

pub const SynapticNode = struct {
    tag: [32]u8 = [_]u8{0} ** 32,
    tag_len: u8 = 0,
    energy: u16 = 0, // E. May be < EPS (even 0) between dreams; liveness is isLive(), not energy
    stability: u8 = 0, // s, Q8 (s/256). Successor of maturity
    habituation: u8 = 0, // h, Q8. Recent attention; drives novelty
    gen: u10 = 0, // bumped on every free; never reset
    // telemetry only — NO rule may read these:
    touches: u32 = 0,
    last_touch_cycles: u64 = 0,

    pub fn getTag(self: *const SynapticNode) []const u8 {
        return self.tag[0..self.tag_len];
    }

    pub fn tier(self: *const SynapticNode) MemoryTier {
        return tierOf(self.energy);
    }

    /// Slot occupancy, the single liveness predicate (reference model: "slot occupied").
    /// Energy may legally sit below EPS (even 0) between dreams, e.g. after `punish`; only the
    /// dream's death step (via freeNode) releases a slot. Never test liveness via `energy`.
    pub fn isLive(self: *const SynapticNode) bool {
        return self.tag_len > 0;
    }
};

pub const Edge = struct {
    a: Handle,
    b: Handle,
    w: u8 = 0, // w == 0 => empty; canonical a.slot < b.slot
};

pub const Rng = struct {
    x: u64,

    pub fn init(seed: u64) Rng {
        return .{ .x = if (seed == 0) 0x9E3779B97F4A7C15 else seed };
    }

    pub fn next(self: *Rng) u64 {
        var x = self.x;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.x = x;
        return x *% 0x2545F4914F6CDD1D;
    }
};

pub const CREATIVE_PREFIXES = [_][]const u8{
    "research.",
    "physics.",
    "neural.",
    "fringe.",
};

pub fn isCreative(tag: []const u8) bool {
    for (CREATIVE_PREFIXES) |prefix| {
        if (std.mem.startsWith(u8, tag, prefix)) return true;
    }
    return false;
}

pub fn getDomain(tag: []const u8) []const u8 {
    const dot = std.mem.indexOfScalar(u8, tag, '.') orelse tag.len;
    return tag[0..dot];
}

/// 1. The Synaptic Memory Loom (Unified Energy Substrate)
pub const SynapticLoom = struct {
    nodes: [MAX_SYNAPSES]SynapticNode = [_]SynapticNode{.{}} ** MAX_SYNAPSES,
    edges: [MAX_EDGES]Edge = [_]Edge{.{ .a = .{ .slot = 0, .gen = 0 }, .b = .{ .slot = 0, .gen = 0 }, .w = 0 }} ** MAX_EDGES,
    last_active: ?Handle = null,
    node_count: u8 = 0,
    total_touches: u64 = 0,
    total_decays: u64 = 0,
    /// Lifetime count of slots released through freeNode (deaths + evictions).
    total_freed: u64 = 0,

    pub fn init() SynapticLoom {
        var loom = SynapticLoom{};
        loom.seedPrimordial(0, "sys.cpu.avx512");
        loom.seedPrimordial(1, "sys.thermal.diode");
        loom.seedPrimordial(2, "net.filter.kaawp");
        loom.seedPrimordial(3, "mem.fastpath.pool");
        loom.node_count = 4;
        loom.total_touches = 4;
        loom.last_active = Handle{ .slot = 3, .gen = 0 };
        return loom;
    }

    fn seedPrimordial(self: *SynapticLoom, idx: usize, tag: []const u8) void {
        const n = &self.nodes[idx];
        const copy_len = @min(tag.len, n.tag.len);
        @memcpy(n.tag[0..copy_len], tag[0..copy_len]);
        n.tag_len = @as(u8, @intCast(copy_len));
        n.energy = E_NEW;
        n.stability = 0;
        n.habituation = 0;
        n.gen = 0;
        n.touches = 1;
        n.last_touch_cycles = 0;
    }

    pub fn liveCount(self: *const SynapticLoom) usize {
        var count: usize = 0;
        for (&self.nodes) |*n| {
            if (n.isLive()) count += 1;
        }
        return count;
    }

    pub fn slotOf(self: *const SynapticLoom, node: *const SynapticNode) usize {
        const ptr_val = @intFromPtr(node);
        const base_val = @intFromPtr(&self.nodes[0]);
        return (ptr_val - base_val) / @sizeOf(SynapticNode);
    }

    pub fn degreeOf(self: *const SynapticLoom, k: usize) usize {
        var deg: usize = 0;
        for (&self.edges) |e| {
            if (e.w > 0 and (e.a.slot == k or e.b.slot == k)) {
                deg += 1;
            }
        }
        return deg;
    }

    pub fn findNode(self: *SynapticLoom, tag: []const u8) ?*SynapticNode {
        for (&self.nodes) |*n| {
            if (n.isLive() and std.mem.eql(u8, n.getTag(), tag)) {
                return n;
            }
        }
        return null;
    }

    pub fn findNodeConst(self: *const SynapticLoom, tag: []const u8) ?*const SynapticNode {
        for (&self.nodes) |*n| {
            if (n.isLive() and std.mem.eql(u8, n.getTag(), tag)) {
                return n;
            }
        }
        return null;
    }

    /// The ONLY way a node leaves the loom (death, eviction, test reset). Spec §2.4.
    pub fn freeNode(self: *SynapticLoom, k: usize) void {
        if (k >= MAX_SYNAPSES) return;
        if (!self.nodes[k].isLive()) return;

        const g: u10 = self.nodes[k].gen +% 1;
        self.nodes[k] = .{};
        self.nodes[k].gen = g;

        for (&self.edges) |*e| {
            if (e.w > 0 and (e.a.slot == k or e.b.slot == k)) {
                e.* = .{ .a = .{ .slot = 0, .gen = 0 }, .b = .{ .slot = 0, .gen = 0 }, .w = 0 };
            }
        }

        if (self.last_active) |la| {
            if (la.slot == k) self.last_active = null;
        }

        self.node_count -|= 1;
        self.total_freed +%= 1;
    }

    /// Saturating add of weighted undirected edge; on full table replace weakest only if strictly weaker.
    pub fn edgeAdd(self: *SynapticLoom, h_a: Handle, h_b: Handle, dw: u8) bool {
        if (h_a.slot == h_b.slot) return false;
        const first = if (h_a.slot < h_b.slot) h_a else h_b;
        const second = if (h_a.slot < h_b.slot) h_b else h_a;

        for (&self.edges) |*e| {
            if (e.w > 0 and e.a.slot == first.slot and e.b.slot == second.slot) {
                e.a = first;
                e.b = second;
                e.w = @min(255, @as(u16, e.w) + dw);
                return true;
            }
        }

        var empty_idx: ?usize = null;
        var weakest_idx: usize = 0;
        var min_w: u8 = 255;
        var min_a: u6 = 63;
        var min_b: u6 = 63;
        var active_count: usize = 0;

        for (&self.edges, 0..) |*e, idx| {
            if (e.w == 0) {
                if (empty_idx == null) empty_idx = idx;
            } else {
                active_count += 1;
                if (active_count == 1 or e.w < min_w or (e.w == min_w and (e.a.slot < min_a or (e.a.slot == min_a and e.b.slot < min_b)))) {
                    min_w = e.w;
                    min_a = e.a.slot;
                    min_b = e.b.slot;
                    weakest_idx = idx;
                }
            }
        }

        if (active_count < MAX_EDGES and empty_idx != null) {
            self.edges[empty_idx.?] = .{ .a = first, .b = second, .w = @min(255, dw) };
            return true;
        }

        if (min_w >= dw) return false;
        self.edges[weakest_idx] = .{ .a = first, .b = second, .w = @min(255, dw) };
        return true;
    }

    /// Touches a memory pathway, applying energy boost and Hebbian co-activation. Spec §2.4.
    pub fn touch(self: *SynapticLoom, tag: []const u8) *SynapticNode {
        defer organic_invariants.enforceLoom(self, .post_touch);
        self.total_touches +%= 1;
        const now = cpuid.CpuFeatures.rdtsc();

        var k_opt: ?usize = null;
        for (&self.nodes, 0..) |*n, idx| {
            if (n.isLive() and std.mem.eql(u8, n.getTag(), tag)) {
                k_opt = idx;
                break;
            }
        }

        const k: usize = if (k_opt) |found_k| blk: {
            const n = &self.nodes[found_k];
            const boost: u32 = (@as(u32, E_TOUCH) * (255 - @as(u32, n.stability))) / 255;
            n.energy = @as(u16, @intCast(@min(@as(u32, E_MAX), @as(u32, n.energy) + boost)));
            n.touches +%= 1;
            n.last_touch_cycles = now;
            break :blk found_k;
        } else blk: {
            var free_slot: ?usize = null;
            for (&self.nodes, 0..) |*n, idx| {
                if (!n.isLive()) {
                    free_slot = idx;
                    break;
                }
            }
            if (free_slot == null) {
                var min_e: u16 = 65535;
                var victim: usize = 0;
                var found_victim = false;
                for (&self.nodes, 0..) |*n, idx| {
                    if (n.isLive()) {
                        if (!found_victim or n.energy < min_e) {
                            min_e = n.energy;
                            victim = idx;
                            found_victim = true;
                        }
                    }
                }
                self.freeNode(victim);
                free_slot = victim;
            }
            const alloc_k = free_slot.?;
            const saved_gen = self.nodes[alloc_k].gen;
            self.nodes[alloc_k] = .{
                .energy = E_NEW,
                .stability = 0,
                .habituation = 0,
                .gen = saved_gen,
                .touches = 1,
                .last_touch_cycles = now,
            };
            const copy_len = @min(tag.len, self.nodes[alloc_k].tag.len);
            @memcpy(self.nodes[alloc_k].tag[0..copy_len], tag[0..copy_len]);
            self.nodes[alloc_k].tag_len = @as(u8, @intCast(copy_len));
            self.node_count += 1;
            break :blk alloc_k;
        };

        if (self.last_active) |la| {
            if (la.slot != k and la.gen == self.nodes[la.slot].gen and self.nodes[la.slot].isLive()) {
                _ = self.edgeAdd(la, .{ .slot = @intCast(k), .gen = self.nodes[k].gen }, W_HEBB);
            }
        }
        self.last_active = .{ .slot = @intCast(k), .gen = self.nodes[k].gen };
        return &self.nodes[k];
    }

    pub fn touchWithReward(self: *SynapticLoom, tag: []const u8, reward: u16) *SynapticNode {
        const node = self.touch(tag);
        node.energy = @as(u16, @intCast(@min(@as(u32, E_MAX), @as(u32, node.energy) + reward)));
        return node;
    }

    pub fn punish(self: *SynapticLoom, tag: []const u8, penalty: u16) ?*SynapticNode {
        const node = self.findNode(tag) orelse return null;
        node.energy -|= penalty;
        if (node.stability > 0) {
            node.stability -|= @min(node.stability, @as(u8, @truncate(penalty / 1024)));
        }
        return node;
    }

    pub fn associate(self: *SynapticLoom, tag_a: []const u8, tag_b: []const u8) void {
        const na = self.findNode(tag_a) orelse self.touch(tag_a);
        const nb = self.findNode(tag_b) orelse self.touch(tag_b);
        const ha: Handle = .{ .slot = @intCast(self.slotOf(na)), .gen = na.gen };
        const hb: Handle = .{ .slot = @intCast(self.slotOf(nb)), .gen = nb.gen };
        _ = self.edgeAdd(ha, hb, W_HEBB);
    }

    pub fn restoreNode(self: *SynapticLoom, tag: []const u8, energy: u16, stability: u8, touches: u32) void {
        if (self.findNode(tag)) |n| {
            if (energy > n.energy) n.energy = energy;
            if (stability > n.stability) n.stability = stability;
            if (touches > n.touches) n.touches = touches;
            return;
        }
        for (&self.nodes) |*n| {
            if (!n.isLive()) {
                const saved_gen = n.gen;
                n.* = .{
                    .energy = energy,
                    .stability = stability,
                    .habituation = 0,
                    .gen = saved_gen,
                    .touches = touches,
                    .last_touch_cycles = 0,
                };
                const copy_len = @min(tag.len, n.tag.len);
                @memcpy(n.tag[0..copy_len], tag[0..copy_len]);
                n.tag_len = @as(u8, @intCast(copy_len));
                self.node_count += 1;
                return;
            }
        }
    }

    pub fn relinkByTagWithWeight(self: *SynapticLoom, tag_a: []const u8, tag_b: []const u8, w: u8) void {
        const na = self.findNode(tag_a) orelse return;
        const nb = self.findNode(tag_b) orelse return;
        const ha: Handle = .{ .slot = @intCast(self.slotOf(na)), .gen = na.gen };
        const hb: Handle = .{ .slot = @intCast(self.slotOf(nb)), .gen = nb.gen };
        _ = self.edgeAdd(ha, hb, w);
    }

    pub fn relinkByTag(self: *SynapticLoom, tag_a: []const u8, tag_b: []const u8) void {
        self.relinkByTagWithWeight(tag_a, tag_b, W_HEBB);
    }

    pub fn decay(self: *SynapticLoom, factor: u16) void {
        self.total_decays +%= 1;
        const lam: u32 = if (factor <= 256) (256 - factor) else LAMBDA_DEFAULT;
        for (&self.nodes) |*n| {
            if (!n.isLive()) continue;
            const s_u32: u32 = n.stability;
            const lam_eff: u32 = (lam * (256 - ((s_u32 * K_STAB) >> 8))) >> 8;
            const loss: u32 = (@as(u32, n.energy) * lam_eff) >> 8;
            n.energy -|= @as(u16, @intCast(loss));
        }
        for (&self.edges) |*e| {
            if (e.w == 0) continue;
            const loss: u32 = (@as(u32, e.w) * LAMBDA_E + 255) >> 8;
            if (loss >= e.w) {
                e.* = .{ .a = .{ .slot = 0, .gen = 0 }, .b = .{ .slot = 0, .gen = 0 }, .w = 0 };
            } else {
                e.w -= @as(u8, @intCast(loss));
            }
        }
    }

    pub fn formatSynapticLens(self: *const SynapticLoom, out_buf: []u8) usize {
        var cursor: usize = 0;
        const prefix = std.fmt.bufPrint(out_buf[cursor..], "[Synaptic Loom | ", .{}) catch return 0;
        cursor += prefix.len;

        var hot_count: usize = 0;
        for (&self.nodes) |*n| {
            if (n.isLive() and n.tier() == .L1_Cache_Hot) {
                hot_count += 1;
            }
        }

        const hot_hdr = std.fmt.bufPrint(out_buf[cursor..], "Hot: {d} | Pathways: ", .{hot_count}) catch return cursor;
        cursor += hot_hdr.len;

        var printed: usize = 0;
        for (&self.nodes, 0..) |*n, slot| {
            if (!n.isLive() or n.tier() != .L1_Cache_Hot) continue;
            if (printed > 0) {
                const sep = std.fmt.bufPrint(out_buf[cursor..], ", ", .{}) catch return cursor;
                cursor += sep.len;
            }
            const node_hdr = std.fmt.bufPrint(out_buf[cursor..], "{s}(w:{d},stab:{d}", .{ n.getTag(), n.energy, n.stability }) catch return cursor;
            cursor += node_hdr.len;

            var a_printed: usize = 0;
            for (&self.edges) |*e| {
                if (e.w > 0 and (e.a.slot == slot or e.b.slot == slot)) {
                    if (a_printed == 0) {
                        const assoc_pre = std.fmt.bufPrint(out_buf[cursor..], ",assoc:[", .{}) catch return cursor;
                        cursor += assoc_pre.len;
                    } else {
                        const a_sep = std.fmt.bufPrint(out_buf[cursor..], ",", .{}) catch return cursor;
                        cursor += a_sep.len;
                    }
                    const target_slot = if (e.a.slot == slot) e.b.slot else e.a.slot;
                    const a_tag = std.fmt.bufPrint(out_buf[cursor..], "{s}", .{self.nodes[target_slot].getTag()}) catch return cursor;
                    cursor += a_tag.len;
                    a_printed += 1;
                }
            }
            if (a_printed > 0) {
                const assoc_post = std.fmt.bufPrint(out_buf[cursor..], "]", .{}) catch return cursor;
                cursor += assoc_post.len;
            }
            const node_post = std.fmt.bufPrint(out_buf[cursor..], ")", .{}) catch return cursor;
            cursor += node_post.len;
            printed += 1;
            if (printed >= 6) break;
        }

        if (printed == 0) {
            for (&self.nodes) |*n| {
                if (!n.isLive() or n.tier() != .DRAM_Warm) continue;
                if (printed > 0) {
                    const sep = std.fmt.bufPrint(out_buf[cursor..], ", ", .{}) catch return cursor;
                    cursor += sep.len;
                }
                const warm_str = std.fmt.bufPrint(out_buf[cursor..], "{s}(w:{d},warm)", .{ n.getTag(), n.energy }) catch return cursor;
                cursor += warm_str.len;
                printed += 1;
                if (printed >= 4) break;
            }
        }

        const suffix = std.fmt.bufPrint(out_buf[cursor..], "]", .{}) catch return cursor;
        cursor += suffix.len;
        return cursor;
    }

    pub fn getMetrics(self: *const SynapticLoom) struct {
        active_synapses: usize,
        l1_hot_count: usize,
        dram_warm_count: usize,
        nvme_cold_count: usize,
        pruned_count: usize,
        total_associations: usize,
        total_touches: u64,
        total_decays: u64,
    } {
        var l1_hot: usize = 0;
        var dram_warm: usize = 0;
        var nvme_cold: usize = 0;
        var assocs: usize = 0;
        var active: usize = 0;

        for (&self.nodes) |*n| {
            if (!n.isLive()) continue;
            active += 1;
            switch (n.tier()) {
                .L1_Cache_Hot => l1_hot += 1,
                .DRAM_Warm => dram_warm += 1,
                .NVMe_Cold => nvme_cold += 1,
                // Live but sub-EPS between dreams (e.g. after punish): awaiting the next death step.
                .Pruned_Evicted => {},
            }
        }
        for (&self.edges) |*e| {
            if (e.w > 0) assocs += 1;
        }

        return .{
            .active_synapses = active,
            .l1_hot_count = l1_hot,
            .dram_warm_count = dram_warm,
            .nvme_cold_count = nvme_cold,
            .pruned_count = @intCast(self.total_freed),
            .total_associations = assocs,
            .total_touches = self.total_touches,
            .total_decays = self.total_decays,
        };
    }
};

// ---- Circadian Sleep & Dream Consolidation ------------------------------------------------------
pub const DreamState = @import("circadian.zig").DreamState;

pub const DreamMode = enum(u8) {
    Sterile = 0,
    Divergent = 1,

    pub fn asString(self: DreamMode) []const u8 {
        return switch (self) {
            .Sterile => "STERILE_CONSOLIDATION",
            .Divergent => "ADHD_DIVERGENT_FLOW",
        };
    }
};

pub const MAX_DAYDREAMS: usize = 8;
comptime {
    std.debug.assert(MAX_DAYDREAMS <= 9);
}

pub const LeapEdge = struct {
    from: [32]u8 = [_]u8{0} ** 32,
    from_len: u8 = 0,
    to: [32]u8 = [_]u8{0} ** 32,
    to_len: u8 = 0,

    pub fn getFrom(self: *const LeapEdge) []const u8 {
        return self.from[0..self.from_len];
    }

    pub fn getTo(self: *const LeapEdge) []const u8 {
        return self.to[0..self.to_len];
    }
};

pub const DreamResult = struct {
    synapses_pruned: u32,
    duration_ns: u64,
    digest_hex: [64]u8,
    mode: DreamMode = .Sterile,
    lateral_leaps: u32 = 0,
    hyperfocus_tag: [32]u8 = [_]u8{0} ** 32,
    hyperfocus_tag_len: u8 = 0,
    creative_stash_saved: u32 = 0, // always 0 in 75b (deprecated)
    chaos_resurfaced: u32 = 0,
    leaps: [MAX_LEAPS_PER_DREAM]LeapEdge = [_]LeapEdge{.{}} ** MAX_LEAPS_PER_DREAM,
    leap_count: u8 = 0,
    mass: u64 = 0,

    pub fn getHyperfocusTag(self: *const DreamResult) []const u8 {
        return self.hyperfocus_tag[0..self.hyperfocus_tag_len];
    }
};

pub const Daydream = struct {
    dream_epoch: u32 = 0,
    timestamp_cycles: u64 = 0,
    hyperfocus: [32]u8 = [_]u8{0} ** 32,
    hyperfocus_len: u8 = 0,
    lateral_leaps: u32 = 0,
    creative_stash_saved: u32 = 0,
    chaos_resurfaced: u32 = 0,
    synapses_pruned: u32 = 0,
    leaps: [MAX_LEAPS_PER_DREAM]LeapEdge = [_]LeapEdge{.{}} ** MAX_LEAPS_PER_DREAM,
    leap_count: u8 = 0,
    waking_digest: [64]u8 = [_]u8{0} ** 64,
    valid: bool = false,

    pub fn getHyperfocus(self: *const Daydream) []const u8 {
        return self.hyperfocus[0..self.hyperfocus_len];
    }

    pub fn getWakingDigest(self: *const Daydream) []const u8 {
        return &self.waking_digest;
    }

    pub fn fromResult(res: *const DreamResult, dream_epoch: u32, timestamp_cycles: u64) Daydream {
        return .{
            .dream_epoch = dream_epoch,
            .timestamp_cycles = timestamp_cycles,
            .hyperfocus = res.hyperfocus_tag,
            .hyperfocus_len = res.hyperfocus_tag_len,
            .lateral_leaps = res.lateral_leaps,
            .creative_stash_saved = res.creative_stash_saved,
            .chaos_resurfaced = res.chaos_resurfaced,
            .synapses_pruned = res.synapses_pruned,
            .leaps = res.leaps,
            .leap_count = res.leap_count,
            .waking_digest = res.digest_hex,
            .valid = true,
        };
    }
};

fn writeJsonEscaped(out: []u8, cursor: *usize, str: []const u8) bool {
    for (str) |c| {
        if (c == '"' or c == '\\') {
            if (cursor.* + 2 > out.len) return false;
            out[cursor.*] = '\\';
            out[cursor.* + 1] = c;
            cursor.* += 2;
        } else if (c == '\n') {
            if (cursor.* + 2 > out.len) return false;
            out[cursor.*] = '\\';
            out[cursor.* + 1] = 'n';
            cursor.* += 2;
        } else if (c == '\r') {
            if (cursor.* + 2 > out.len) return false;
            out[cursor.*] = '\\';
            out[cursor.* + 1] = 'r';
            cursor.* += 2;
        } else if (c == '\t') {
            if (cursor.* + 2 > out.len) return false;
            out[cursor.*] = '\\';
            out[cursor.* + 1] = 't';
            cursor.* += 2;
        } else if (c >= 0x20 and c <= 0x7E) {
            if (cursor.* + 1 > out.len) return false;
            out[cursor.*] = c;
            cursor.* += 1;
        } else {
            if (cursor.* + 1 > out.len) return false;
            out[cursor.*] = '?';
            cursor.* += 1;
        }
    }
    return true;
}

fn writeSlice(out: []u8, cursor: *usize, text: []const u8) bool {
    if (cursor.* + text.len > out.len) return false;
    @memcpy(out[cursor.*..][0..text.len], text);
    cursor.* += text.len;
    return true;
}

fn writeFmt(out: []u8, cursor: *usize, comptime fmt: []const u8, args: anytype) bool {
    if (cursor.* >= out.len) return false;
    const slice = std.fmt.bufPrint(out[cursor.*..], fmt, args) catch return false;
    cursor.* += slice.len;
    return true;
}

fn serializeDaydreamEntry(d: *const Daydream, out: []u8, cursor: *usize) bool {
    const RESERVE_CLOSURE = 2;
    if (cursor.* + RESERVE_CLOSURE >= out.len) return false;

    if (!writeSlice(out, cursor, "{\"dream_epoch\":")) return false;
    if (!writeFmt(out, cursor, "{d}", .{d.dream_epoch})) return false;
    if (!writeSlice(out, cursor, ",\"mode\":\"ADHD_DIVERGENT_FLOW\",\"timestamp_cycles\":")) return false;
    if (!writeFmt(out, cursor, "{d}", .{d.timestamp_cycles})) return false;
    if (!writeSlice(out, cursor, ",\"hyperfocus_pathway\":\"")) return false;
    if (!writeJsonEscaped(out, cursor, d.getHyperfocus())) return false;
    if (!writeSlice(out, cursor, "\",\"lateral_leaps\":")) return false;
    if (!writeFmt(out, cursor, "{d}", .{d.lateral_leaps})) return false;
    if (!writeSlice(out, cursor, ",\"creative_stash_saved\":")) return false;
    if (!writeFmt(out, cursor, "{d}", .{d.creative_stash_saved})) return false;
    if (!writeSlice(out, cursor, ",\"chaos_resurfaced\":")) return false;
    if (!writeFmt(out, cursor, "{d}", .{d.chaos_resurfaced})) return false;
    if (!writeSlice(out, cursor, ",\"synapses_pruned\":")) return false;
    if (!writeFmt(out, cursor, "{d}", .{d.synapses_pruned})) return false;
    if (!writeSlice(out, cursor, ",\"associations_formed\":[")) return false;

    const leaps_to_write = @min(@as(usize, d.leap_count), MAX_LEAPS_PER_DREAM);
    for (0..leaps_to_write) |idx| {
        if (idx > 0) {
            if (!writeSlice(out, cursor, ",")) return false;
        }
        const edge = &d.leaps[idx];
        if (!writeSlice(out, cursor, "{\"from\":\"")) return false;
        if (!writeJsonEscaped(out, cursor, edge.getFrom())) return false;
        if (!writeSlice(out, cursor, "\",\"to\":\"")) return false;
        if (!writeJsonEscaped(out, cursor, edge.getTo())) return false;
        if (!writeSlice(out, cursor, "\"}")) return false;
    }

    if (!writeSlice(out, cursor, "],\"waking_digest\":\"")) return false;
    if (!writeSlice(out, cursor, d.getWakingDigest())) return false;
    if (!writeSlice(out, cursor, "\"}")) return false;

    if (cursor.* + RESERVE_CLOSURE > out.len) return false;
    return true;
}

pub const DaydreamCache = struct {
    ring: [MAX_DAYDREAMS]Daydream = [_]Daydream{.{}} ** MAX_DAYDREAMS,
    count: usize = 0,
    head: usize = 0,

    pub fn push(self: *DaydreamCache, d: Daydream) void {
        var entry = d;
        entry.valid = true;
        if (self.count == 0) {
            self.ring[0] = entry;
            self.head = 0;
            self.count = 1;
        } else {
            self.head = (self.head + 1) % MAX_DAYDREAMS;
            self.ring[self.head] = entry;
            if (self.count < MAX_DAYDREAMS) {
                self.count += 1;
            }
        }
    }

    pub fn serialize(self: *const DaydreamCache, out: []u8) usize {
        const prefix = "{\"version\":1,\"count\":0,\"daydreams\":[";
        if (out.len < prefix.len + 2) return 0;

        @memcpy(out[0..prefix.len], prefix);
        var cursor: usize = prefix.len;

        var emitted: usize = 0;
        const total = @min(self.count, MAX_DAYDREAMS);

        for (0..total) |i| {
            const slot = (self.head + MAX_DAYDREAMS - (i % MAX_DAYDREAMS)) % MAX_DAYDREAMS;
            const d = &self.ring[slot];
            if (!d.valid) continue;

            const checkpoint = cursor;
            if (emitted > 0) {
                if (!writeSlice(out, &cursor, ",")) {
                    cursor = checkpoint;
                    break;
                }
            }

            if (!serializeDaydreamEntry(d, out, &cursor)) {
                cursor = checkpoint;
                break;
            }
            emitted += 1;
        }

        out[21] = '0' + @as(u8, @intCast(emitted));
        out[cursor] = ']';
        out[cursor + 1] = '}';
        cursor += 2;
        return cursor;
    }
};

pub const CircadianDreamEngine = struct {
    state: DreamState = .Waking_Active,
    total_dreams_completed: u32 = 0,
    synapses_pruned_total: u32 = 0,
    last_dream_cycles: u64 = 0,
    last_dream_duration_ns: u64 = 0,
    associative_digest: [32]u8 = [_]u8{0} ** 32,
    invariant_violations: u32 = 0,
    last_violation: organic_invariants.Violation = .none,
    last_violation_slot: u8 = 0xFF,

    pub fn init() CircadianDreamEngine {
        return .{};
    }

    /// Pure integer-exact dream pipeline (spec §2.3, matching tools/organic_energy_ref.py)
    pub fn dream(self: *CircadianDreamEngine, loom: *SynapticLoom, rng: *Rng, lam: u16, divergent: bool) DreamResult {
        _ = self;
        var result: DreamResult = .{
            .synapses_pruned = 0,
            .duration_ns = 0,
            .digest_hex = [_]u8{0} ** 64,
            .mode = if (divergent) .Divergent else .Sterile,
            .lateral_leaps = 0,
            .hyperfocus_tag = [_]u8{0} ** 32,
            .hyperfocus_tag_len = 0,
            .creative_stash_saved = 0,
            .chaos_resurfaced = 0,
            .leaps = [_]LeapEdge{.{}} ** MAX_LEAPS_PER_DREAM,
            .leap_count = 0,
            .mass = 0,
        };

        // (1) DECAY
        const lam_u32: u32 = lam;
        for (&loom.nodes) |*n| {
            if (!n.isLive()) continue;
            const s_u32: u32 = n.stability;
            const lam_eff: u32 = (lam_u32 * (256 - ((s_u32 * K_STAB) >> 8))) >> 8;
            const loss: u32 = (@as(u32, n.energy) * lam_eff) >> 8;
            n.energy -|= @as(u16, @intCast(loss));
        }
        for (&loom.edges) |*e| {
            if (e.w == 0) continue;
            const loss: u32 = (@as(u32, e.w) * LAMBDA_E + 255) >> 8;
            if (loss >= e.w) {
                e.* = .{ .a = .{ .slot = 0, .gen = 0 }, .b = .{ .slot = 0, .gen = 0 }, .w = 0 };
            } else {
                e.w -= @as(u8, @intCast(loss));
            }
        }

        // (2) ATTENTION
        var best_win: ?usize = null;
        var max_salience: u64 = 0;
        for (&loom.nodes, 0..) |*n, i| {
            if (!n.isLive()) continue;
            const sal: u64 = @as(u64, @min(@as(u32, n.energy), SAL_CAP)) * @as(u64, (255 - @as(u32, n.habituation)));
            if (best_win == null or sal > max_salience) {
                max_salience = sal;
                best_win = i;
            }
        }

        if (best_win) |win| {
            const win_tag = loom.nodes[win].getTag();
            const copy_len = @min(win_tag.len, result.hyperfocus_tag.len);
            @memcpy(result.hyperfocus_tag[0..copy_len], win_tag[0..copy_len]);
            result.hyperfocus_tag_len = @as(u8, @intCast(copy_len));

            var nb_slots: [MAX_EDGES]usize = undefined;
            var nb_weights: [MAX_EDGES]u8 = undefined;
            var nb_a: [MAX_EDGES]u6 = undefined;
            var nb_b: [MAX_EDGES]u6 = undefined;
            var nb_count: usize = 0;
            var tot_w: u32 = 0;

            for (&loom.edges) |*e| {
                if (e.w > 0 and (e.a.slot == win or e.b.slot == win)) {
                    nb_slots[nb_count] = if (e.a.slot == win) e.b.slot else e.a.slot;
                    nb_weights[nb_count] = e.w;
                    nb_a[nb_count] = e.a.slot;
                    nb_b[nb_count] = e.b.slot;
                    nb_count += 1;
                    tot_w += e.w;
                }
            }

            // Sort neighbours by (a, b) ascending
            for (0..nb_count) |idx1| {
                for (idx1 + 1..nb_count) |idx2| {
                    if (nb_a[idx2] < nb_a[idx1] or (nb_a[idx2] == nb_a[idx1] and nb_b[idx2] < nb_b[idx1])) {
                        std.mem.swap(usize, &nb_slots[idx1], &nb_slots[idx2]);
                        std.mem.swap(u8, &nb_weights[idx1], &nb_weights[idx2]);
                        std.mem.swap(u6, &nb_a[idx1], &nb_a[idx2]);
                        std.mem.swap(u6, &nb_b[idx1], &nb_b[idx2]);
                    }
                }
            }

            const half: u32 = B / 2;
            var given: u32 = 0;
            if (tot_w > 0) {
                for (0..nb_count) |k| {
                    const j = nb_slots[k];
                    const ew = nb_weights[k];
                    const g: u32 = (half * ew) / tot_w;
                    loom.nodes[j].energy = @as(u16, @intCast(@min(@as(u32, E_MAX), @as(u32, loom.nodes[j].energy) + g)));
                    given += g;
                }
            }
            loom.nodes[win].energy = @as(u16, @intCast(@min(@as(u32, E_MAX), @as(u32, loom.nodes[win].energy) + (B - given))));

            for (&loom.nodes, 0..) |*n, i| {
                if (!n.isLive()) continue;
                if (i == win) {
                    n.habituation = @as(u8, @intCast(@min(255, @as(u32, n.habituation) + H_UP)));
                } else {
                    n.habituation -= (n.habituation >> H_DECAY_SHIFT);
                }
            }
        }

        if (divergent) {
            // (3) LATERAL LEAPS
            var cands: [2016]u16 = undefined;
            var cands_len: usize = 0;

            // Adjacency bitset built once per dream (512 B, zero-heap): the pair test below becomes
            // O(1), making candidate construction O(n^2 + E) instead of O(n^2 * E). Epoch 75 audit
            // F3: the per-pair edge scan cost 146-172 us at a full 64-slot pool on Zen 4.
            var adj: [MAX_SYNAPSES]u64 = [_]u64{0} ** MAX_SYNAPSES;
            for (&loom.edges) |*e| {
                if (e.w == 0) continue;
                adj[e.a.slot] |= @as(u64, 1) << e.b.slot;
                adj[e.b.slot] |= @as(u64, 1) << e.a.slot;
            }

            for (0..MAX_SYNAPSES) |a| {
                if (loom.nodes[a].energy < TH_COLD) continue;
                const dom_a = getDomain(loom.nodes[a].getTag());
                for (a + 1..MAX_SYNAPSES) |b| {
                    if (loom.nodes[b].energy < TH_COLD) continue;
                    const dom_b = getDomain(loom.nodes[b].getTag());
                    if (std.mem.eql(u8, dom_a, dom_b)) continue;

                    const has_edge = (adj[a] >> @as(u6, @intCast(b))) & 1 != 0;
                    if (!has_edge) {
                        cands[cands_len] = (@as(u16, @intCast(a)) << 6) | @as(u16, @intCast(b));
                        cands_len += 1;
                    }
                }
            }

            for (0..MAX_LEAPS_PER_DREAM) |_| {
                if (cands_len == 0) break;
                const pick_idx = @as(usize, @intCast(rng.next() % cands_len));
                const packed_val = cands[pick_idx];

                std.mem.copyForwards(u16, cands[pick_idx .. cands_len - 1], cands[pick_idx + 1 .. cands_len]);
                cands_len -= 1;

                const a: u6 = @truncate(packed_val >> 6);
                const b: u6 = @truncate(packed_val & 0x3F);

                const ha: Handle = .{ .slot = a, .gen = loom.nodes[a].gen };
                const hb: Handle = .{ .slot = b, .gen = loom.nodes[b].gen };
                if (loom.edgeAdd(ha, hb, W_LEAP)) {
                    result.lateral_leaps += 1;
                    if (result.leap_count < MAX_LEAPS_PER_DREAM) {
                        var edge_record = &result.leaps[result.leap_count];
                        const tag_a = loom.nodes[a].getTag();
                        const tag_b = loom.nodes[b].getTag();
                        const ca = @min(tag_a.len, edge_record.from.len);
                        @memcpy(edge_record.from[0..ca], tag_a[0..ca]);
                        edge_record.from_len = @as(u8, @intCast(ca));
                        const cb = @min(tag_b.len, edge_record.to.len);
                        @memcpy(edge_record.to[0..cb], tag_b[0..cb]);
                        edge_record.to_len = @as(u8, @intCast(cb));
                        result.leap_count += 1;
                    }
                }
            }

            // (4) RESURFACING
            for (0..K_RESURF) |_| {
                var band: [128]u8 = undefined;
                var band_len: usize = 0;
                for (0..MAX_SYNAPSES) |i| {
                    const e = loom.nodes[i].energy;
                    if (e >= TH_COLD and e < TH_HOT) {
                        const tickets = if (isCreative(loom.nodes[i].getTag())) CREATIVE_TICKETS else 1;
                        for (0..tickets) |_| {
                            if (band_len < band.len) {
                                band[band_len] = @intCast(i);
                                band_len += 1;
                            }
                        }
                    }
                }
                if (band_len == 0) break;
                const pick_k = band[@as(usize, @intCast(rng.next() % band_len))];
                loom.nodes[pick_k].energy = @as(u16, @intCast(@min(@as(u32, E_MAX), @as(u32, loom.nodes[pick_k].energy) + RESURF_PULSE)));
                result.chaos_resurfaced += 1;
            }
        }

        // (5) MASS NORMALISATION
        var tot_mass: u64 = 0;
        for (&loom.nodes) |*n| {
            if (n.energy > 0) tot_mass += n.energy;
        }
        if (tot_mass > E_TOTAL_MAX) {
            for (&loom.nodes) |*n| {
                if (n.energy > 0) {
                    n.energy = @as(u16, @intCast((@as(u64, n.energy) * E_TOTAL_MAX) / tot_mass));
                }
            }
            tot_mass = 0;
            for (&loom.nodes) |*n| {
                if (n.energy > 0) tot_mass += n.energy;
            }
        }
        result.mass = tot_mass;

        // (6) STABILITY
        for (&loom.nodes) |*n| {
            if (!n.isLive()) continue;
            if (n.energy > TH_HOT) {
                n.stability = @as(u8, @intCast(@min(255, @as(u32, n.stability) + ALPHA)));
            } else if (n.energy < TH_COLD) {
                n.stability -|= BETA;
            }
        }

        // (7) DEATH
        var freed_count: u32 = 0;
        for (0..MAX_SYNAPSES) |i| {
            if (loom.nodes[i].isLive() and loom.nodes[i].energy < EPS) {
                loom.freeNode(i);
                freed_count += 1;
            }
        }
        result.synapses_pruned = freed_count;

        return result;
    }

    /// Full dream consolidation with configurable mode, lambda, and seed override
    pub fn executeDreamConsolidationFull(
        self: *CircadianDreamEngine,
        loom: *SynapticLoom,
        mode: DreamMode,
        lam: u16,
        seed_override: ?u64,
    ) DreamResult {
        const t0 = cpuid.CpuFeatures.rdtsc();
        self.state = .REM_Consolidation;

        const seed = if (seed_override) |s| s else blk: {
            const raw = std.mem.readInt(u64, self.associative_digest[0..8], .little) ^ @as(u64, self.total_dreams_completed);
            break :blk if (raw == 0) 0x9E3779B97F4A7C15 else raw;
        };
        var rng = Rng.init(seed);

        var result = self.dream(loom, &rng, lam, mode == .Divergent);

        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        for (&loom.nodes) |*n| {
            if (!n.isLive()) continue;
            hasher.update(n.getTag());
            hasher.update(std.mem.asBytes(&n.energy));
            hasher.update(std.mem.asBytes(&n.stability));
            hasher.update(std.mem.asBytes(&n.habituation));
        }
        hasher.final(&self.associative_digest);

        const t1 = cpuid.CpuFeatures.rdtsc();
        const cycles = t1 -% t0;
        const duration_ns = (cycles * 10) / 25;

        self.last_dream_cycles = cycles;
        self.last_dream_duration_ns = duration_ns;
        self.total_dreams_completed +%= 1;
        self.synapses_pruned_total +%= result.synapses_pruned;
        self.state = .Waking_Active;

        result.duration_ns = duration_ns;
        result.digest_hex = std.fmt.bytesToHex(self.associative_digest, .lower);

        organic_invariants.enforceLoom(loom, .post_dream);
        return result;
    }

    pub fn executeDreamConsolidationWithMode(self: *CircadianDreamEngine, loom: *SynapticLoom, mode: DreamMode) DreamResult {
        return self.executeDreamConsolidationFull(loom, mode, LAMBDA_DEFAULT, null);
    }

    pub fn executeDreamConsolidation(self: *CircadianDreamEngine, loom: *SynapticLoom) DreamResult {
        return self.executeDreamConsolidationWithMode(loom, .Sterile);
    }
};

// ---- Silicon Apoptosis Guard -------------------------------------------------------------------
pub const ApoptosisReason = enum(u8) {
    MemoryCorruption = 0,
    InstructionTimeout = 1,
    EntropyDepletion = 2,
    ThermalHazard = 3,
    ManualDrill = 4,

    pub fn asString(self: ApoptosisReason) []const u8 {
        return switch (self) {
            .MemoryCorruption => "MEM_CORRUPTION",
            .InstructionTimeout => "CYCLE_TIMEOUT",
            .EntropyDepletion => "ENTROPY_DEPLETED",
            .ThermalHazard => "THERMAL_HAZARD",
            .ManualDrill => "OPERATOR_DRILL",
        };
    }
};

pub const ApoptosisGuard = struct {
    total_apoptosis_events: u32 = 0,
    last_regen_latency_ns: u64 = 0,
    last_culprit_id: u32 = 0,
    last_reason: ApoptosisReason = .ManualDrill,

    pub fn init() ApoptosisGuard {
        return .{};
    }

    pub fn triggerApoptosis(
        self: *ApoptosisGuard,
        cell_id: u32,
        cell_memory: []u8,
        reason: ApoptosisReason,
    ) struct {
        regenerated: bool,
        latency_ns: u64,
        cycles: u64,
    } {
        const t0 = cpuid.CpuFeatures.rdtsc();

        @memset(cell_memory, 0x00);

        const golden_sig = "KAOS_GOLDEN_CELL_REGEN_V1";
        const copy_len = @min(cell_memory.len, golden_sig.len);
        @memcpy(cell_memory[0..copy_len], golden_sig[0..copy_len]);

        const t1 = cpuid.CpuFeatures.rdtsc();
        const cycles = t1 -% t0;
        const latency_ns = (cycles * 10) / 25;

        self.total_apoptosis_events += 1;
        self.last_culprit_id = cell_id;
        self.last_reason = reason;
        self.last_regen_latency_ns = latency_ns;

        return .{
            .regenerated = true,
            .latency_ns = latency_ns,
            .cycles = cycles,
        };
    }
};

// Global singleton organic substrate
pub var global_loom: SynapticLoom = SynapticLoom.init();
pub var global_dream: CircadianDreamEngine = CircadianDreamEngine.init();
pub var global_apoptosis: ApoptosisGuard = ApoptosisGuard.init();
pub var global_daydreams: DaydreamCache = .{};
