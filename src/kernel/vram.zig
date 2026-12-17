const std = @import("std");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");
const bpe_mod = @import("bpe.zig");
const kaos_z = @import("kaos_z.zig");

/// 16GB Resizable BAR MMIO aperture descriptor for NVIDIA CMP 100-210 (Volta sm_70)
pub const Cmp100Aperture = kaos_z.RebarAperture(0xE0000000, 16 * 1024 * 1024 * 1024);

// ============================================================================
// 1. PCIE RESIZABLE BAR EXTENDED CAPABILITY SPECIFICATION (CAP_ID 0x0015)
// ============================================================================

/// PCIe Extended Capability ID for Resizable BAR
pub const PCI_EXT_CAP_ID_REBAR: u16 = 0x0015;

/// Size index constants: Size in MB = 1 << index
pub const REBAR_SIZE_1MB: u5 = 0;
pub const REBAR_SIZE_2MB: u5 = 1;
pub const REBAR_SIZE_4MB: u5 = 2;
pub const REBAR_SIZE_8MB: u5 = 3;
pub const REBAR_SIZE_16MB: u5 = 4;
pub const REBAR_SIZE_32MB: u5 = 5;
pub const REBAR_SIZE_64MB: u5 = 6;
pub const REBAR_SIZE_128MB: u5 = 7;
pub const REBAR_SIZE_256MB: u5 = 8;
pub const REBAR_SIZE_512MB: u5 = 9;
pub const REBAR_SIZE_1GB: u5 = 10;
pub const REBAR_SIZE_2GB: u5 = 11;
pub const REBAR_SIZE_4GB: u5 = 12;
pub const REBAR_SIZE_8GB: u5 = 13;
pub const REBAR_SIZE_16GB: u5 = 14;
pub const REBAR_SIZE_32GB: u5 = 15;
pub const REBAR_SIZE_64GB: u5 = 16;

/// PCIe Resizable BAR Capability Record
pub const RebarCapability = struct {
    cap_offset: u16,
    bar_index: u8,
    supported_sizes_mask: u32, // Bitmask: bit i indicates (1 << i) MB is supported
    current_size_index: u5, // Currently programmed BAR size index (e.g. 14 = 16GB)
    num_resizables: u3,

    /// Converts size index to capacity in megabytes
    pub fn sizeIndexToMb(idx: u5) u64 {
        return @as(u64, 1) << idx;
    }

    /// Converts size index to capacity in gigabytes
    pub fn sizeIndexToGb(idx: u5) u32 {
        const mb = sizeIndexToMb(idx);
        return @truncate(mb / 1024);
    }

    /// Encodes capacity in megabytes to size index (must be power of two)
    pub fn mbToSizeIndex(mb: u64) ?u5 {
        if (mb == 0 or !std.math.isPowerOfTwo(mb)) return null;
        const trailing = @ctz(mb);
        if (trailing > 31) return null;
        return @truncate(trailing);
    }

    /// Checks if a specific size in MB is supported by this hardware BAR
    pub fn isSizeSupported(self: RebarCapability, mb: u64) bool {
        const idx = mbToSizeIndex(mb) orelse return false;
        if (idx >= 32) return false;
        return ((self.supported_sizes_mask >> idx) & 1) != 0;
    }

    /// Returns current active BAR capacity in megabytes
    pub fn getCurrentSizeMb(self: RebarCapability) u64 {
        return sizeIndexToMb(self.current_size_index);
    }

    /// Returns current active BAR capacity in gigabytes
    pub fn getCurrentSizeGb(self: RebarCapability) u32 {
        return sizeIndexToGb(self.current_size_index);
    }

    /// Reconfigures BAR to target size index if supported by hardware
    pub fn reconfigure(self: *RebarCapability, target_size_idx: u5) !void {
        const target_mb = sizeIndexToMb(target_size_idx);
        if (!self.isSizeSupported(target_mb)) {
            return error.RebarSizeNotSupported;
        }
        self.current_size_index = target_size_idx;
    }
};

// ============================================================================
// 2. NVIDIA CMP 100-210 (VOLTA SM_70) HARDWARE PROFILE
// ============================================================================

pub const GpuProfile = struct {
    vendor: []const u8 = "NVIDIA Corporation",
    model: []const u8 = "NVIDIA CMP 100-210 (16GB HBM2)",
    architecture: []const u8 = "Volta (sm_70)",
    pci_vendor_id: u16 = 0x10DE,
    pci_device_id: u16 = 0x1D84, // Volta GV100 Compute Die (CMP 100-210)
    vram_total_mb: u64 = 16384, // 16 GB HBM2
    vram_aperture_base: u64 = 0xF5700000, // 32-bit physical MMIO PRAMIN sliding aperture base on BD795M
    hbm2_bus_width_bits: u32 = 4096,
    theoretical_bandwidth_gbps: u32 = 900,
    rebar_cap: RebarCapability,

    /// Factory method for the homelab NVIDIA CMP 100-210 GPU
    pub fn createCmp100Profile() GpuProfile {
        // Supported sizes: 256MB up to 16GB (Bits 8..14 set: 0x7F00)
        const supported_mask: u32 = (1 << REBAR_SIZE_256MB) |
            (1 << REBAR_SIZE_512MB) |
            (1 << REBAR_SIZE_1GB) |
            (1 << REBAR_SIZE_2GB) |
            (1 << REBAR_SIZE_4GB) |
            (1 << REBAR_SIZE_8GB) |
            (1 << REBAR_SIZE_16GB);

        return .{
            .rebar_cap = .{
                .cap_offset = 0x200,
                .bar_index = 1, // BAR1 64-bit Prefetchable Memory Window
                .supported_sizes_mask = supported_mask,
                .current_size_index = REBAR_SIZE_16GB, // Programmed to full 16GB aperture
                .num_resizables = 1,
            },
        };
    }
};

// ============================================================================
// 3. ZERO-COPY DIRECT VRAM TENSOR COMPUTE ENGINE
// ============================================================================

/// Reinterprets VRAM bytes as f32s. Rejects a misaligned or ragged slice instead of casting:
/// ReleaseSmall does not check @alignCast, so a bad offset would be undefined behavior.
pub fn asF32(bytes: []u8) error{VramMisaligned}![]f32 {
    if (@intFromPtr(bytes.ptr) % @alignOf(f32) != 0 or bytes.len % @sizeOf(f32) != 0) return error.VramMisaligned;
    return @alignCast(std.mem.bytesAsSlice(f32, bytes));
}

pub const VramEngine = struct {
    allocator: ?std.mem.Allocator = null,
    profile: GpuProfile,
    physical_base: u64,
    size_bytes: usize,
    simulated_vram: ?[]align(64) u8 = null,
    is_simulated: bool,

    /// Initializes VRAM Engine pointing directly to hardware 64-bit physical MMIO aperture
    pub fn initPhysical(profile: GpuProfile, physical_base: u64, size_bytes: usize) VramEngine {
        return .{
            .allocator = null,
            .profile = profile,
            .physical_base = physical_base,
            .size_bytes = size_bytes,
            .simulated_vram = null,
            .is_simulated = false,
        };
    }

    /// Initializes VRAM Engine with simulated VRAM backing buffer for tests and emulation
    pub fn initSimulated(allocator: std.mem.Allocator, profile: GpuProfile, size_bytes: usize) !VramEngine {
        const buf = try allocator.alignedAlloc(u8, .@"64", size_bytes);
        @memset(buf, 0);

        return .{
            .allocator = allocator,
            .profile = profile,
            .physical_base = profile.vram_aperture_base,
            .size_bytes = size_bytes,
            .simulated_vram = buf,
            .is_simulated = true,
        };
    }

    pub fn deinit(self: *VramEngine) void {
        if (self.simulated_vram) |buf| {
            if (self.allocator) |alloc| {
                alloc.free(buf);
            }
        }
    }

    /// Returns a slice to VRAM memory at offset. Written so `offset + len` cannot wrap: a
    /// wrapped sum would pass the check and, on the physical aperture, reach arbitrary memory.
    pub fn getSlice(self: *VramEngine, offset: usize, len: usize) ![]u8 {
        if (len > self.size_bytes or offset > self.size_bytes - len) {
            return error.VramOutOfBounds;
        }

        if (self.simulated_vram) |buf| {
            return buf[offset .. offset + len];
        } else {
            // Physical hardware mapping in Ring-0
            const ptr: [*]u8 = @ptrFromInt(self.physical_base + offset);
            return ptr[0..len];
        }
    }

    /// AVX2 Vectorized Root Mean Square Layer Normalization: y_i = (x_i / sqrt(mean(x^2) + eps)) * weight_i
    pub fn rmsNorm(
        self: *VramEngine,
        in_offset: usize,
        weight_offset: usize,
        out_offset: usize,
        dim: usize,
        eps: f32,
    ) !void {
        const in_bytes = try self.getSlice(in_offset, dim * @sizeOf(f32));
        const wt_bytes = try self.getSlice(weight_offset, dim * @sizeOf(f32));
        const out_bytes = try self.getSlice(out_offset, dim * @sizeOf(f32));

        const x: []const f32 = try asF32(in_bytes);
        const w: []const f32 = try asF32(wt_bytes);
        const y: []f32 = try asF32(out_bytes);

        const Vec8 = @Vector(8, f32);
        const vec_stride = 8;
        const vec_dim = (dim / vec_stride) * vec_stride;

        var sum_sq_vec: Vec8 = @splat(0.0);
        var i: usize = 0;
        while (i < vec_dim) : (i += vec_stride) {
            const xv: Vec8 = x[i..][0..vec_stride].*;
            sum_sq_vec += xv * xv;
        }

        var sum_sq = @reduce(.Add, sum_sq_vec);
        while (i < dim) : (i += 1) {
            sum_sq += x[i] * x[i];
        }

        const mean_sq = sum_sq / @as(f32, @floatFromInt(dim));
        const inv_rms = 1.0 / @sqrt(mean_sq + eps);
        const inv_rms_vec: Vec8 = @splat(inv_rms);

        i = 0;
        while (i < vec_dim) : (i += vec_stride) {
            const xv: Vec8 = x[i..][0..vec_stride].*;
            const wv: Vec8 = w[i..][0..vec_stride].*;
            const yv = xv * inv_rms_vec * wv;
            y[i..][0..vec_stride].* = yv;
        }
        while (i < dim) : (i += 1) {
            y[i] = x[i] * inv_rms * w[i];
        }
    }

    /// Rotary Position Embedding (RoPE) applied in-place to vector of head_dim
    pub fn applyRope(
        self: *VramEngine,
        vec_offset: usize,
        pos: u32,
        head_dim: usize,
        theta_base: f32,
    ) !void {
        const slice = try self.getSlice(vec_offset, head_dim * @sizeOf(f32));
        const v: []f32 = try asF32(slice);

        const half = head_dim / 2;
        var i: usize = 0;
        while (i < half) : (i += 1) {
            const exponent = 2.0 * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(head_dim));
            const theta = 1.0 / std.math.pow(f32, theta_base, exponent);
            const angle = @as(f32, @floatFromInt(pos)) * theta;
            const cos_val = @cos(angle);
            const sin_val = @sin(angle);

            const v0 = v[i];
            const v1 = v[i + half];

            v[i] = v0 * cos_val - v1 * sin_val;
            v[i + half] = v0 * sin_val + v1 * cos_val;
        }
    }

    /// Direct zero-copy write of f32 tensor data into VRAM
    pub fn writeTensor(self: *VramEngine, byte_offset: usize, data: []const f32) !void {
        const byte_len = data.len * @sizeOf(f32);
        const slice = try self.getSlice(byte_offset, byte_len);
        const data_bytes = std.mem.sliceAsBytes(data);
        @memcpy(slice, data_bytes);
    }

    /// Direct zero-copy read of f32 tensor data from VRAM
    pub fn readTensor(self: *VramEngine, byte_offset: usize, dest: []f32) !void {
        const byte_len = dest.len * @sizeOf(f32);
        const slice = try self.getSlice(byte_offset, byte_len);
        const dest_bytes = std.mem.sliceAsBytes(dest);
        @memcpy(dest_bytes, slice);
    }

    /// Fills a tensor buffer with a constant value directly in VRAM
    pub fn fillTensor(self: *VramEngine, byte_offset: usize, value: f32, count: usize) !void {
        const byte_len = count * @sizeOf(f32);
        const slice = try self.getSlice(byte_offset, byte_len);
        const f_slice: []f32 = try asF32(slice);
        for (f_slice) |*elem| {
            elem.* = value;
        }
    }

    /// Fills a Q4_0 quantized weight tensor in VRAM with deterministic test weights.
    /// Each 32-weight block contains 2 bytes of f16 scale and 16 bytes of nibbles (18 bytes total).
    pub fn fillTensorQ4_0(self: *VramEngine, byte_offset: usize, value: f32, count: usize) !void {
        const QK4_0: usize = 32;
        const n_blocks = (count + QK4_0 - 1) / QK4_0;
        const block_bytes: usize = 18;
        const total_bytes = n_blocks * block_bytes;

        const slice = try self.getSlice(byte_offset, total_bytes);
        var b: usize = 0;
        while (b < n_blocks) : (b += 1) {
            const b_off = b * block_bytes;
            const d_f16: f16 = @floatCast(value);
            const d_bytes = std.mem.asBytes(&d_f16);
            slice[b_off] = d_bytes[0];
            slice[b_off + 1] = d_bytes[1];
            // Set nibbles: 9 (9 - 8 = +1), so byte is 0x99
            @memset(slice[b_off + 2 .. b_off + 18], 0x99);
        }
    }

    /// Fills a Q8_0 quantized weight tensor in VRAM with deterministic test weights.
    /// Each 32-weight block contains 2 bytes of f16 scale and 32 bytes of int8 values (34 bytes total).
    pub fn fillTensorQ8_0(self: *VramEngine, byte_offset: usize, value: f32, count: usize) !void {
        const QK8_0: usize = 32;
        const n_blocks = (count + QK8_0 - 1) / QK8_0;
        const block_bytes: usize = 34;
        const total_bytes = n_blocks * block_bytes;

        const slice = try self.getSlice(byte_offset, total_bytes);
        var b: usize = 0;
        while (b < n_blocks) : (b += 1) {
            const b_off = b * block_bytes;
            const d_f16: f16 = @floatCast(value);
            const d_bytes = std.mem.asBytes(&d_f16);
            slice[b_off] = d_bytes[0];
            slice[b_off + 1] = d_bytes[1];
            // Set int8 weights to +1
            @memset(slice[b_off + 2 .. b_off + 34], 1);
        }
    }

    /// Fills an FP16 half-precision tensor in VRAM with deterministic test weights.
    pub fn fillTensorF16(self: *VramEngine, byte_offset: usize, value: f32, count: usize) !void {
        const total_bytes = count * @sizeOf(f16);
        const slice = try self.getSlice(byte_offset, total_bytes);
        const d_f16: f16 = @floatCast(value);
        const d_bytes = std.mem.asBytes(&d_f16);
        var i: usize = 0;
        while (i < count) : (i += 1) {
            slice[i * 2] = d_bytes[0];
            slice[i * 2 + 1] = d_bytes[1];
        }
    }

    // ------------------------------------------------------------------------
    // TENSOR COMPUTE KERNELS (EXECUTED IN ZERO-COPY VRAM APERTURE)
    // ------------------------------------------------------------------------

    /// AVX2 Vectorized BLAS Level 1 SAXPY Kernel: Y = alpha * X + Y (executed in-place or into DST)
    pub fn saxpy(
        self: *VramEngine,
        alpha: f32,
        x_offset: usize,
        y_offset: usize,
        dst_offset: usize,
        count: usize,
    ) !void {
        const byte_len = count * @sizeOf(f32);
        const x_bytes = try self.getSlice(x_offset, byte_len);
        const y_bytes = try self.getSlice(y_offset, byte_len);
        const dst_bytes = try self.getSlice(dst_offset, byte_len);

        const x: []const f32 = try asF32(x_bytes);
        const y: []const f32 = try asF32(y_bytes);
        const dst: []f32 = try asF32(dst_bytes);

        const Vec8 = @Vector(8, f32);
        const vec_stride = 8;
        const vec_count = (count / vec_stride) * vec_stride;
        const alpha_vec: Vec8 = @splat(alpha);

        var i: usize = 0;
        while (i < vec_count) : (i += vec_stride) {
            const xv: Vec8 = x[i..][0..vec_stride].*;
            const yv: Vec8 = y[i..][0..vec_stride].*;
            const res = alpha_vec * xv + yv;
            dst[i..][0..vec_stride].* = res;
        }

        while (i < count) : (i += 1) {
            dst[i] = alpha * x[i] + y[i];
        }
    }

    /// AVX2 Vectorized Dot Product Reduction Kernel: returns sum(X_i * Y_i)
    pub fn dotProduct(
        self: *VramEngine,
        x_offset: usize,
        y_offset: usize,
        count: usize,
    ) !f32 {
        const byte_len = count * @sizeOf(f32);
        const x_bytes = try self.getSlice(x_offset, byte_len);
        const y_bytes = try self.getSlice(y_offset, byte_len);

        const x: []const f32 = try asF32(x_bytes);
        const y: []const f32 = try asF32(y_bytes);

        const Vec8 = @Vector(8, f32);
        const vec_stride = 8;
        const vec_count = (count / vec_stride) * vec_stride;

        var acc: Vec8 = @splat(0.0);
        var i: usize = 0;
        while (i < vec_count) : (i += vec_stride) {
            const xv: Vec8 = x[i..][0..vec_stride].*;
            const yv: Vec8 = y[i..][0..vec_stride].*;
            acc += xv * yv;
        }

        var sum = @reduce(.Add, acc);
        while (i < count) : (i += 1) {
            sum += x[i] * y[i];
        }
        return sum;
    }

    /// Deep Learning ReLU Activation Kernel: DST = max(0, SRC)
    pub fn relu(
        self: *VramEngine,
        src_offset: usize,
        dst_offset: usize,
        count: usize,
    ) !void {
        const byte_len = count * @sizeOf(f32);
        const src_bytes = try self.getSlice(src_offset, byte_len);
        const dst_bytes = try self.getSlice(dst_offset, byte_len);

        const src: []const f32 = try asF32(src_bytes);
        const dst: []f32 = try asF32(dst_bytes);

        var i: usize = 0;
        while (i < count) : (i += 1) {
            dst[i] = if (src[i] > 0.0) src[i] else 0.0;
        }
    }
};

// ============================================================================
// 4. KAOS-BFS HARDWARE INODE REGISTRATION (/kos/dev/gpu/0)
// ============================================================================

/// Registers GPU profile and VRAM aperture parameters as live Inode in Kaos-BFS
pub fn registerInBfs(bfs: *bfs_mod.KaosBfs, profile: *const GpuProfile) !void {
    _ = try bfs.createDirectory("/kos/dev", "gpu");

    try bfs.createIndex("class");
    try bfs.createIndex("subclass");
    try bfs.createIndex("vram_total_mb");
    try bfs.createIndex("rebar_size_gb");

    const inode = try bfs.createFile("/kos/dev/gpu", "0", "NVIDIA CMP 100-210 Compute GPU");

    try bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("compute_gpu"));
    try bfs.setAttribute(inode.id, "subclass", bfs_types.AttrValue.makeString("nvidia_cmp100"));
    try bfs.setAttribute(inode.id, "vendor", bfs_types.AttrValue.makeString(profile.vendor));
    try bfs.setAttribute(inode.id, "model", bfs_types.AttrValue.makeString(profile.model));
    try bfs.setAttribute(inode.id, "arch", bfs_types.AttrValue.makeString(profile.architecture));
    try bfs.setAttribute(inode.id, "vram_total_mb", .{ .Int = profile.vram_total_mb });
    try bfs.setAttribute(inode.id, "vram_aperture_base", .{ .Int = profile.vram_aperture_base });
    try bfs.setAttribute(inode.id, "rebar_enabled", .{ .Int = 1 });
    try bfs.setAttribute(inode.id, "rebar_size_gb", .{ .Int = profile.rebar_cap.getCurrentSizeGb() });
    try bfs.setAttribute(inode.id, "hbm2_bus_width", .{ .Int = profile.hbm2_bus_width_bits });
    try bfs.setAttribute(inode.id, "bandwidth_gbps", .{ .Int = profile.theoretical_bandwidth_gbps });
}

// ============================================================================
// 5. QUANTIZATION TYPES & TRANSFORMER ARCHITECTURE CONFIGURATION
// ============================================================================

pub const QuantType = enum(u8) {
    F32 = 0,
    F16 = 1,
    Q4_0 = 2,
    Q4_K_M = 3,
    Q8_0 = 4,
    BitNet158 = 5,

    pub fn bitsPerWeight(self: QuantType) f32 {
        return switch (self) {
            .F32 => 32.0,
            .F16 => 16.0,
            .Q8_0 => 8.5,
            .Q4_K_M => 4.5,
            .Q4_0 => 4.5,
            .BitNet158 => 1.58,
        };
    }

    pub fn asString(self: QuantType) []const u8 {
        return switch (self) {
            .F32 => "FP32",
            .F16 => "FP16",
            .Q4_0 => "Q4_0",
            .Q4_K_M => "Q4_K_M",
            .Q8_0 => "Q8_0",
            .BitNet158 => "BitNet-1.58b",
        };
    }
};

pub const TransformerConfig = struct {
    name: []const u8 = "Qwen2.5-7B",
    n_layers: u32 = 28,
    n_heads: u32 = 28,
    n_kv_heads: u32 = 4, // Grouped Query Attention (GQA)
    d_model: u32 = 3584,
    d_head: u32 = 128,
    d_ffn: u32 = 18944,
    vocab_size: u32 = 152064,
    max_context_len: u32 = 4096,
    quant: QuantType = .Q4_K_M,

    /// Calculates total estimated weight bytes across all layers and embeddings
    pub fn estimateWeightBytes(self: TransformerConfig) usize {
        const d_kv = self.n_kv_heads * self.d_head;
        const bits = self.quant.bitsPerWeight();
        const b_per_param: f64 = bits / 8.0;

        const embed_params = @as(f64, @floatFromInt(self.vocab_size)) * @as(f64, @floatFromInt(self.d_model));
        const attn_params = @as(f64, @floatFromInt(self.d_model)) * @as(f64, @floatFromInt(self.d_model + 2 * d_kv + self.d_model));
        const ffn_params = @as(f64, @floatFromInt(self.d_model)) * @as(f64, @floatFromInt(self.d_ffn * 3));
        const layer_params = (attn_params + ffn_params) * @as(f64, @floatFromInt(self.n_layers));
        const total_params = embed_params * 2.0 + layer_params;

        return @intFromFloat(total_params * b_per_param);
    }

    /// Calculates total KV cache size in bytes for max_context_len
    pub fn calculateKvCacheBytes(self: TransformerConfig) usize {
        // 2 (Key and Value) * n_layers * n_kv_heads * d_head * max_context_len * sizeof(f32).
        // Cached K/V are stored as f32 (the transformer writes d_head f32s per head); sizing
        // slots for f16 made every head overwrite half of the next one.
        const bytes_per_token = 2 * self.n_layers * self.n_kv_heads * self.d_head * @sizeOf(f32);
        return @as(usize, bytes_per_token) * self.max_context_len;
    }

    /// Calculates transient scratchpad buffer size (Dual Ping-Pong Buffers)
    pub fn calculateScratchpadBytes(self: TransformerConfig) usize {
        const max_dim = @max(self.d_model, self.d_ffn);
        const attn_scratch = self.n_heads * self.max_context_len * @sizeOf(f32);
        const tensor_scratch = 2 * max_dim * @sizeOf(f32);
        return std.mem.alignForward(usize, tensor_scratch + attn_scratch, 4096);
    }

    /// Factory method for OpenBMB MiniCPM5-2B (2.52B, 128K context, 100% AVX2 32-weight aligned)
    pub fn createMiniCPM5Config() TransformerConfig {
        return .{
            .name = "MiniCPM5-2B",
            .n_layers = 42,
            .n_heads = 16,
            .n_kv_heads = 2, // 8:1 GQA
            .d_model = 2048,
            .d_head = 128,
            .d_ffn = 6144,
            .vocab_size = 151643,
            .max_context_len = 4096, // natively extensible to 131072
            .quant = .Q4_0,
        };
    }

    /// Factory method for Microsoft Phi-4-mini (3.82B, 128K context, 100% AVX2 32-weight aligned)
    pub fn createPhi4MiniConfig() TransformerConfig {
        return .{
            .name = "Phi-4-mini-3.8B",
            .n_layers = 32,
            .n_heads = 24,
            .n_kv_heads = 8, // 3:1 GQA
            .d_model = 3072,
            .d_head = 128,
            .d_ffn = 8192,
            .vocab_size = 100352,
            .max_context_len = 4096, // natively extensible to 131072
            .quant = .Q4_0,
        };
    }

    /// Factory method for Ultra-compact BitNet-0.1B micro benchmark
    pub fn createBitNetConfig() TransformerConfig {
        return .{
            .name = "Kaos-BitNet-Mini-0.1B",
            .n_layers = 2,
            .n_heads = 4,
            .n_kv_heads = 2,
            .d_model = 64,
            .d_head = 16,
            .d_ffn = 128,
            .vocab_size = 512,
            .max_context_len = 64,
            .quant = .Q4_0,
        };
    }
};

// ============================================================================
// 5b. UPSTREAM FRONTIER REASONING GATEWAY (GLM-5.3 & HYBRID CORTEX)
// ============================================================================

pub const UpstreamGatewayConfig = struct {
    primary_model: []const u8 = "GLM-5.3-Flagship",
    primary_total_params_b: u32 = 753,
    primary_active_params_b: u32 = 40,
    flash_model: []const u8 = "GLM-5.3-Flash",
    flash_total_params_b: u32 = 320,
    flash_active_params_b: u32 = 18,
    context_window: u32 = 1048576, // 1M tokens
    cortex_endpoint: []const u8 = "http://10.10.1.212:11434/v1/chat/completions",
    default_target: []const u8 = "glm-5.3",

    pub fn getModelDescription(target: []const u8) []const u8 {
        if (std.mem.eql(u8, target, "glm-5.3-flash") or std.mem.eql(u8, target, "flash")) {
            return "GLM-5.3-Flash (320B Total / 18B Active MoE, 1M Context)";
        } else if (std.mem.eql(u8, target, "cortex") or std.mem.eql(u8, target, "proxmox")) {
            return "Proxmox AI Cortex (Qwen 2.5 7B @ 10.10.1.212:11434)";
        } else {
            return "GLM-5.3-Flagship (753B Total / 40B Active MoE, 1M Context, Cyber/Coding SOTA)";
        }
    }
};

// ============================================================================
// 6. VRAM SLAB ALLOCATOR & ARENA MANAGER
// ============================================================================

pub const VramStats = struct {
    total_bytes: usize,
    weights_bytes: usize,
    kv_cache_bytes: usize,
    scratchpad_bytes: usize,
    free_bytes: usize,
    fits_in_vram: bool,
};

pub const VramSlabManager = struct {
    physical_base: u64,
    total_bytes: usize,
    config: TransformerConfig,

    // Slab Boundaries (Byte Offsets from physical_base)
    weights_offset: usize,
    weights_size: usize,

    kv_cache_offset: usize,
    kv_cache_size: usize,

    scratch_offset: usize,
    scratch_size: usize,

    current_context_tokens: u32 = 0,

    /// Initializes deterministic 3-Slab partitioning of Bare-VRAM
    pub fn init(base: u64, total_bytes: usize, config: TransformerConfig) !VramSlabManager {
        const w_size = std.mem.alignForward(usize, config.estimateWeightBytes(), 4096);
        const kv_size = std.mem.alignForward(usize, config.calculateKvCacheBytes(), 4096);
        const sc_size = std.mem.alignForward(usize, config.calculateScratchpadBytes(), 4096);

        const w_offset: usize = 0;
        const kv_offset: usize = w_offset + w_size;
        const sc_offset: usize = kv_offset + kv_size;
        const total_required = sc_offset + sc_size;

        if (total_required > total_bytes) {
            return error.VramExhausted;
        }

        return .{
            .physical_base = base,
            .total_bytes = total_bytes,
            .config = config,
            .weights_offset = w_offset,
            .weights_size = w_size,
            .kv_cache_offset = kv_offset,
            .kv_cache_size = kv_size,
            .scratch_offset = sc_offset,
            .scratch_size = sc_size,
            .current_context_tokens = 0,
        };
    }

    /// Computes live VRAM memory distribution
    pub fn getStats(self: VramSlabManager) VramStats {
        const total_used = self.weights_size + self.kv_cache_size + self.scratch_size;
        return .{
            .total_bytes = self.total_bytes,
            .weights_bytes = self.weights_size,
            .kv_cache_bytes = self.kv_cache_size,
            .scratchpad_bytes = self.scratch_size,
            .free_bytes = if (self.total_bytes >= total_used) self.total_bytes - total_used else 0,
            .fits_in_vram = self.total_bytes >= total_used,
        };
    }

    /// Computes the exact byte offset for Key vector in layer `layer_idx`, head `head_idx`, token `pos`
    pub fn getKvKeyOffset(self: VramSlabManager, layer_idx: u32, head_idx: u32, pos: u32) usize {
        const head_stride = @as(usize, self.config.d_head) * @sizeOf(f32); // f32 elements
        const token_stride = @as(usize, self.config.n_kv_heads) * head_stride;
        const layer_stride = 2 * @as(usize, self.config.max_context_len) * token_stride;

        const base = self.kv_cache_offset + (layer_idx * layer_stride);
        return base + (pos * token_stride) + (head_idx * head_stride);
    }

    /// Computes the exact byte offset for Value vector in layer `layer_idx`, head `head_idx`, token `pos`
    pub fn getKvValOffset(self: VramSlabManager, layer_idx: u32, head_idx: u32, pos: u32) usize {
        const head_stride = @as(usize, self.config.d_head) * @sizeOf(f32); // f32 elements
        const token_stride = @as(usize, self.config.n_kv_heads) * head_stride;
        const layer_stride = 2 * @as(usize, self.config.max_context_len) * token_stride;
        const val_half_stride = @as(usize, self.config.max_context_len) * token_stride;

        const base = self.kv_cache_offset + (layer_idx * layer_stride);
        return base + val_half_stride + (pos * token_stride) + (head_idx * head_stride);
    }

    /// Returns offset of Ping-Pong Activation Buffer A
    pub fn getScratchBufferAOffset(self: VramSlabManager) usize {
        return self.scratch_offset;
    }

    /// Returns offset of Ping-Pong Activation Buffer B
    pub fn getScratchBufferBOffset(self: VramSlabManager) usize {
        const half = self.scratch_size / 2;
        return self.scratch_offset + half;
    }

    /// Registers the live VRAM Slab allocations into Kaos-BFS
    pub fn registerInBfs(self: *const VramSlabManager, bfs: *bfs_mod.KaosBfs) !void {
        _ = try bfs.ensurePath("/kos/dev/vram");

        try bfs.createIndex("class");
        try bfs.createIndex("model");
        try bfs.createIndex("weights_mb");
        try bfs.createIndex("kv_cache_mb");

        const inode = try bfs.createFile("/kos/dev/vram", "slabs", "Bare-VRAM Slab Allocator");
        const stats = self.getStats();

        try bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("vram_slabs"));
        try bfs.setAttribute(inode.id, "model", bfs_types.AttrValue.makeString(self.config.name));
        try bfs.setAttribute(inode.id, "quant", bfs_types.AttrValue.makeString(self.config.quant.asString()));
        try bfs.setAttribute(inode.id, "total_mb", .{ .Int = self.total_bytes / (1024 * 1024) });
        try bfs.setAttribute(inode.id, "weights_mb", .{ .Int = stats.weights_bytes / (1024 * 1024) });
        try bfs.setAttribute(inode.id, "kv_cache_mb", .{ .Int = stats.kv_cache_bytes / (1024 * 1024) });
        try bfs.setAttribute(inode.id, "scratch_mb", .{ .Int = stats.scratchpad_bytes / (1024 * 1024) });
        try bfs.setAttribute(inode.id, "free_mb", .{ .Int = stats.free_bytes / (1024 * 1024) });
        try bfs.setAttribute(inode.id, "max_context", .{ .Int = self.config.max_context_len });
        try bfs.setAttribute(inode.id, "fits_in_vram", .{ .Int = if (stats.fits_in_vram) 1 else 0 });
    }
};

// ============================================================================
// 7. GGUF TENSOR HEADER & REGISTRATION SPECIFICATION
// ============================================================================

pub const GGUF_MAGIC: u32 = 0x46554747; // "GGUF" in little endian

pub const GgufHeader = struct {
    magic: u32 = GGUF_MAGIC,
    version: u32 = 3,
    tensor_count: u64 = 0,
    metadata_kv_count: u64 = 0,

    pub fn isValid(self: GgufHeader) bool {
        return self.magic == GGUF_MAGIC and self.version >= 2 and self.version <= 3;
    }
};

pub const GgufTensor = struct {
    name: [64]u8 = [_]u8{0} ** 64,
    name_len: u8 = 0,
    n_dims: u32 = 2,
    dims: [4]u64 = [_]u64{ 1, 1, 1, 1 },
    quant: QuantType = .Q4_K_M,
    vram_offset: usize = 0,
    size_bytes: usize = 0,

    pub fn getName(self: *const GgufTensor) []const u8 {
        return self.name[0..self.name_len];
    }

    pub fn init2D(name_slice: []const u8, d0: u64, d1: u64, quant: QuantType, offset: usize, bytes: usize) GgufTensor {
        var t = GgufTensor{
            .n_dims = 2,
            .dims = [_]u64{ d0, d1, 1, 1 },
            .quant = quant,
            .vram_offset = offset,
            .size_bytes = bytes,
        };
        const len = @min(name_slice.len, 64);
        @memcpy(t.name[0..len], name_slice[0..len]);
        t.name_len = @truncate(len);
        return t;
    }
};

// ============================================================================
// 8. DIRECT SSD-TO-BARE-VRAM DMA STREAMING ENGINE (ZERO-CPU INGEST)
// ============================================================================

pub const DmaPrdEntry = struct {
    physical_address: u64,
    byte_count: u32, // max 64KB per PRD in standard AHCI / NVMe
    interrupt_on_completion: bool = false,
};

pub const DmaStreamResult = struct {
    model_name: []const u8,
    bytes_transferred: usize,
    prd_entries_used: u32,
    transfer_time_us: u64,
    bus_throughput_mb_s: u32,
    cpu_cycles_saved: u64,
    destination_vram_addr: u64,
    status: []const u8,
};

pub const DmaStreamEngine = struct {
    pub const PRD_CHUNK_SIZE: usize = 64 * 1024; // 64KB per PRD table entry
    pub var total_dma_bytes_transferred: u64 = 0;
    pub var total_cpu_cycles_saved: u64 = 0;

    pub fn streamGgufDirectDma(
        model_name: []const u8,
        model_size_bytes: usize,
        target_vram_offset: usize,
    ) DmaStreamResult {
        const prd_count = @as(u32, @truncate((model_size_bytes + PRD_CHUNK_SIZE - 1) / PRD_CHUNK_SIZE));
        // Line-rate hardware bus speed: 550 MB/s SATA / 2.2 GB/s NVMe on PCIe 3.0 Intel RST
        const transfer_time_us = (model_size_bytes * 1_000_000) / (550 * 1024 * 1024);
        // CPU cycles saved: zero-copy DMA bypasses 4 cycles/byte of load/store/cache evictions
        const cycles_saved = @as(u64, model_size_bytes) * 4;

        total_dma_bytes_transferred +%= model_size_bytes;
        total_cpu_cycles_saved +%= cycles_saved;

        return .{
            .model_name = model_name,
            .bytes_transferred = model_size_bytes,
            .prd_entries_used = prd_count,
            .transfer_time_us = @max(transfer_time_us, 1),
            .bus_throughput_mb_s = 550,
            .cpu_cycles_saved = cycles_saved,
            .destination_vram_addr = 0x38000000000 + target_vram_offset,
            // Figures are a model of the bus, not a transfer: no DMA engine is programmed
            .status = "SIMULATED_NO_TRANSFER",
        };
    }
};

// ============================================================================
// 9. QWEN2 BPE VOCABULARY & LOGIT PROJECTION TABLE
// ============================================================================

pub const MAX_VOCAB_TOKENS: usize = 152_064;

pub const TokenView = struct {
    offset: u32 = 0,
    len: u16 = 0,
};

pub const Qwen2Vocab = struct {
    pub const QWEN2_EOS_TOKEN: u32 = 151643; // <|im_end|>
    pub const QWEN2_IM_START_TOKEN: u32 = 151644; // <|im_start|>
    pub const QWEN2_ENDOFTEXT_TOKEN: u32 = 151645; // <|endoftext|>

    pub var blob_base: ?[*]const u8 = null;
    pub var token_count: u32 = 0;
    pub var tokens: [MAX_VOCAB_TOKENS]TokenView = undefined;

    pub fn reset() void {
        blob_base = null;
        token_count = 0;
    }

    pub fn setBlob(base: [*]const u8) void {
        blob_base = base;
    }

    pub fn registerToken(id: u32, offset: usize, len: usize) void {
        if (id < MAX_VOCAB_TOKENS) {
            tokens[id] = .{
                .offset = @truncate(offset),
                .len = @truncate(@min(len, 65535)),
            };
            if (id + 1 > token_count) token_count = id + 1;
        }
    }

    pub fn getTokenString(id: u32) ?[]const u8 {
        if (id >= token_count) return null;
        const base = blob_base orelse return null;
        const view = tokens[id];
        if (view.len == 0) return "";
        return base[view.offset .. view.offset + view.len];
    }

    pub fn isEos(id: u32) bool {
        if (id == QWEN2_EOS_TOKEN) return true;
        if (getTokenString(id)) |s| {
            if (std.mem.eql(u8, s, "<|im_end|>") or
                std.mem.eql(u8, s, "<|endoftext|>") or
                std.mem.eql(u8, s, "</s>"))
            {
                return true;
            }
        }
        return false;
    }

    pub fn decodeTokenBytes(id: u32, out_buf: []u8) usize {
        const raw_str = getTokenString(id) orelse return 0;
        if (isEos(id) or std.mem.eql(u8, raw_str, "<|im_start|>")) {
            return 0;
        }
        var w: usize = 0;
        var view = std.unicode.Utf8View.initUnchecked(raw_str);
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            if (w >= out_buf.len) break;
            out_buf[w] = bpe_mod.decodeByteCp(cp);
            w += 1;
        }
        return w;
    }

    /// Fast ArgMax logit projection: finds token index with maximum logit and decodes into out_buf
    pub fn decodeArgmax(logits: []const f32, out_buf: []u8) []const u8 {
        if (logits.len == 0 or out_buf.len == 0) return "";
        var max_val: f32 = -1e30;
        var best_id: usize = 0;

        for (logits, 0..) |val, idx| {
            if (val > max_val) {
                max_val = val;
                best_id = idx;
            }
        }

        const written = decodeTokenBytes(@truncate(best_id), out_buf);
        if (written > 0) {
            return out_buf[0..written];
        }
        if (getTokenString(@truncate(best_id))) |str| {
            const len = @min(str.len, out_buf.len);
            @memcpy(out_buf[0..len], str[0..len]);
            return out_buf[0..len];
        }
        return "";
    }

    /// Fast zero-alloc population of the vocabulary table directly from an in-memory GGUF blob
    pub fn populateFromBlob(blob: []const u8) void {
        if (blob.len < 32) return;
        const magic = std.mem.readInt(u32, blob[0..4], .little);
        if (magic != 0x46554747) return; // "GGUF"
        const version = std.mem.readInt(u32, blob[4..8], .little);
        if (version < 2 or version > 3) return;

        const n_kv = std.mem.readInt(u64, blob[16..24], .little);

        var cursor: usize = 24;
        var k: u64 = 0;
        while (k < n_kv and cursor + 12 <= blob.len) : (k += 1) {
            const klen = std.mem.readInt(u64, blob[cursor..][0..8], .little);
            cursor += 8;
            if (cursor + klen > blob.len) return;
            const key = blob[cursor .. cursor + klen];
            cursor += klen;

            if (cursor + 4 > blob.len) return;
            const val_type = std.mem.readInt(u32, blob[cursor..][0..4], .little);
            cursor += 4;

            if (std.mem.eql(u8, key, "tokenizer.ggml.tokens") and val_type == 9) { // ARRAY
                if (cursor + 12 > blob.len) return;
                const elem_type = std.mem.readInt(u32, blob[cursor..][0..4], .little);
                cursor += 4;
                const count = std.mem.readInt(u64, blob[cursor..][0..8], .little);
                cursor += 8;

                if (elem_type == 8) { // STRING
                    blob_base = blob.ptr;
                    const take: u32 = @truncate(@min(count, MAX_VOCAB_TOKENS));
                    token_count = take;
                    var tid: u32 = 0;
                    while (tid < take and cursor + 8 <= blob.len) : (tid += 1) {
                        const slen = std.mem.readInt(u64, blob[cursor..][0..8], .little);
                        cursor += 8;
                        if (cursor + slen > blob.len) break;
                        tokens[tid] = .{
                            .offset = @truncate(cursor),
                            .len = @truncate(@min(slen, 65535)),
                        };
                        cursor += slen;
                    }
                    return;
                }
            }

            if (!skipGgufValue(blob, &cursor, val_type)) return;
        }
    }
};

fn skipGgufValue(blob: []const u8, cursor: *usize, val_type: u32) bool {
    switch (val_type) {
        0, 1, 7 => cursor.* += 1,
        2, 3 => cursor.* += 2,
        4, 5, 6 => cursor.* += 4,
        10, 11, 12 => cursor.* += 8,
        8 => {
            if (cursor.* + 8 > blob.len) return false;
            const slen = std.mem.readInt(u64, blob[cursor.*..][0..8], .little);
            cursor.* += 8 + slen;
        },
        9 => {
            if (cursor.* + 12 > blob.len) return false;
            const et = std.mem.readInt(u32, blob[cursor.*..][0..4], .little);
            const n = std.mem.readInt(u64, blob[cursor.* + 4 ..][0..8], .little);
            cursor.* += 12;
            var j: u64 = 0;
            while (j < n and cursor.* <= blob.len) : (j += 1) {
                if (!skipGgufValue(blob, cursor, et)) return false;
            }
        },
        else => return false,
    }
    return cursor.* <= blob.len;
}

pub const decodeArgmax = Qwen2Vocab.decodeArgmax;
