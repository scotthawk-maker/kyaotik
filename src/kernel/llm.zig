//! Real LLM inference over a GGUF file held in memory (Qwen2 and Llama architectures).
//!
//! The whole GGUF file is one blob; tensors and vocabulary strings are slices into it, so
//! loading is a single copy from disk and nothing is converted. Weights stay quantized and
//! are dequantized on the fly inside the row dot products (Q4_K, Q6_K, Q8_0, Q4_0, F16, F32).
//!
//! The forward pass is resumable (`Session.step`): one call runs the embedding, one layer or
//! the final projection, so a single-threaded kernel can interleave it with network polling.
//!
//! Depends only on std, so it builds and is tested on the host as well as in the kernel.

const std = @import("std");
const cpuid = @import("cpuid.zig");
pub const bpe = @import("bpe.zig");
const simd_lab = @import("simd_lab.zig");
pub const ksf = @import("ksf.zig");
pub const reese_lfm = @import("reese_lfm.zig");
pub const layer_pager = @import("layer_pager.zig");
pub const lora = @import("lora.zig");

// ============================================================================
// GGUF in-memory index
// ============================================================================

/// q8_0_rp is KaOS-internal: Q8_0 repacked by lab_kernels.repackQ8_0 (no GGUF id).
pub const GgmlType = enum(u32) { f32 = 0, f16 = 1, q4_0 = 2, q4_1 = 3, q5_0 = 6, q8_0 = 8, q2_k = 10, q4_k = 12, q5_k = 13, q6_k = 14, bf16 = 16, bf16_ggml = 30, nvfp4 = 40, q8_0_rp = 0x1008, _ };

const QK_K = 256;

fn blockInfo(t: GgmlType) ?struct { elems: usize, bytes: usize } {
    return switch (t) {
        .f32 => .{ .elems = 1, .bytes = 4 },
        .f16, .bf16, .bf16_ggml => .{ .elems = 1, .bytes = 2 },
        .q4_0 => .{ .elems = 32, .bytes = 18 },
        .q4_1 => .{ .elems = 32, .bytes = 20 },
        .q5_0 => .{ .elems = 32, .bytes = 22 },
        .q8_0 => .{ .elems = 32, .bytes = 34 },
        .q2_k => .{ .elems = QK_K, .bytes = 84 },
        .q4_k => .{ .elems = QK_K, .bytes = 144 },
        .q5_k => .{ .elems = QK_K, .bytes = 176 },
        .q6_k => .{ .elems = QK_K, .bytes = 210 },
        .nvfp4 => .{ .elems = 64, .bytes = 36 },
        .q8_0_rp, _ => null,
    };
}

pub const Tensor = struct {
    typ: GgmlType,
    ne0: usize, // row length (contiguous dimension)
    ne1: usize, // number of rows
    data: []const u8,
    lora: ?*const lora.LoraPair = null,

    pub fn rowBytes(self: Tensor) usize {
        const bi = blockInfo(self.typ) orelse return 0;
        return self.ne0 / bi.elems * bi.bytes;
    }

    pub fn row(self: Tensor, r: usize) []const u8 {
        const rb = self.rowBytes();
        return self.data[r * rb ..][0..rb];
    }

    pub fn readFloat(self: Tensor, idx: usize) f32 {
        switch (self.typ) {
            .f32 => {
                if (idx * 4 + 4 > self.data.len) return 0.0;
                return @bitCast(std.mem.readInt(u32, self.data[idx * 4 ..][0..4], .little));
            },
            .f16 => {
                if (idx * 2 + 2 > self.data.len) return 0.0;
                const u16_bits = std.mem.readInt(u16, self.data[idx * 2 ..][0..2], .little);
                return @floatCast(@as(f16, @bitCast(u16_bits)));
            },
            .bf16, .bf16_ggml => {
                if (idx * 2 + 2 > self.data.len) return 0.0;
                const u16_bits = std.mem.readInt(u16, self.data[idx * 2 ..][0..2], .little);
                const u32_bits = @as(u32, u16_bits) << 16;
                return @bitCast(u32_bits);
            },
            else => return 0.0,
        }
    }
};

pub const TensorDesc = struct {
    name: []const u8,
    typ: GgmlType,
    ne: [4]u64,
    n_dims: u32,
    offset: u64,
    data: ?[]const u8 = null,

    pub fn byteSize(self: TensorDesc) GgufError!usize {
        const bi = blockInfo(self.typ) orelse return error.UnsupportedTensorType;
        const n_elems = self.ne[0] * self.ne[1] * self.ne[2] * self.ne[3];
        if (self.ne[0] % bi.elems != 0) return error.TensorShapeMismatch;
        return @intCast(n_elems / bi.elems * bi.bytes);
    }
};
pub var last_missing_tensor: [256]u8 = [_]u8{0} ** 256;
pub var last_missing_tensor_len: usize = 0;

pub var diag_embd_norm: f32 = 0;
/// forwardSeqBidir TSC cycles per phase: qkv, attention, wo+ffn, head (caller resets).
pub var seq_cycles: [4]u64 = .{ 0, 0, 0, 0 };
pub var diag_attn_norm: f32 = 0;
pub var diag_ssm_norm: f32 = 0;
pub var diag_l0_norm: f32 = 0;
pub var diag_l1_norm: f32 = 0;
pub var diag_l2_norm: f32 = 0;
pub var diag_l3_norm: f32 = 0;
pub var diag_l31_norm: f32 = 0;
pub var diag_l63_norm: f32 = 0;
pub var diag_hn_norm: f32 = 0;
pub var diag_hn_v0: f32 = 0;
pub var diag_hn_v1: f32 = 0;
pub var diag_hn_v2: f32 = 0;
pub var diag_hn_v3: f32 = 0;
pub var diag_hn_v4: f32 = 0;
pub var diag_l0_v0: f32 = 0;
pub var diag_l0_v1: f32 = 0;
pub var diag_l0_v2: f32 = 0;
pub var diag_l0_v3: f32 = 0;
pub var diag_l0_v4: f32 = 0;
pub var diag_layer_norms: [64]f32 = [_]f32{0} ** 64;

pub const GgufError = error{
    InvalidGgufMagic,
    UnsupportedGgufVersion,
    GgufTruncated,
    GgufMissingKey,
    UnsupportedTensorType,
    MissingTensor,
    TensorShapeMismatch,
    UnsupportedArchitecture,
    OutOfMemory,
};

const Reader = struct {
    b: []const u8,
    p: usize = 0,

    fn need(self: *Reader, n: usize) GgufError!void {
        if (self.p + n > self.b.len) return error.GgufTruncated;
    }
    fn int(self: *Reader, comptime T: type) GgufError!T {
        try self.need(@sizeOf(T));
        const v = std.mem.readInt(T, self.b[self.p..][0..@sizeOf(T)], .little);
        self.p += @sizeOf(T);
        return v;
    }
    fn str(self: *Reader) GgufError![]const u8 {
        const n: usize = @intCast(try self.int(u64));
        try self.need(n);
        const s = self.b[self.p .. self.p + n];
        self.p += n;
        return s;
    }
    fn skipValue(self: *Reader, typ: u32) GgufError!void {
        switch (typ) {
            0, 1, 7 => self.p += 1,
            2, 3 => self.p += 2,
            4, 5, 6 => self.p += 4,
            10, 11, 12 => self.p += 8,
            8 => _ = try self.str(),
            9 => {
                const et = try self.int(u32);
                const n = try self.int(u64);
                var k: u64 = 0;
                while (k < n) : (k += 1) try self.skipValue(et);
            },
            else => return error.GgufTruncated,
        }
        try self.need(0);
    }
};

/// A metadata value we care about: scalars are widened, arrays keep their position.
const KvValue = union(enum) {
    int: i64,
    float: f64,
    string: []const u8,
    array: struct { elem_type: u32, count: u64, pos: usize },
    other,
};

pub const Gguf = struct {
    blob: []const u8,
    kvs: std.StringHashMapUnmanaged(KvValue) = .{},
    tensors: std.StringHashMapUnmanaged(TensorDesc) = .{},
    data_start: usize = 0,

    pub fn parse(alloc: std.mem.Allocator, blob: []const u8) GgufError!Gguf {
        var g = Gguf{ .blob = blob };
        var r = Reader{ .b = blob };
        if (try r.int(u32) != 0x46554747) return error.InvalidGgufMagic;
        const version = try r.int(u32);
        if (version != 2 and version != 3) return error.UnsupportedGgufVersion;
        const n_tensors = try r.int(u64);
        const n_kv = try r.int(u64);

        var k: u64 = 0;
        while (k < n_kv) : (k += 1) {
            const key = try r.str();
            const typ = try r.int(u32);
            const v: KvValue = switch (typ) {
                0 => .{ .int = try r.int(u8) },
                1 => .{ .int = @as(i8, @bitCast(try r.int(u8))) },
                2 => .{ .int = try r.int(u16) },
                3 => .{ .int = @as(i16, @bitCast(try r.int(u16))) },
                4 => .{ .int = try r.int(u32) },
                5 => .{ .int = @as(i32, @bitCast(try r.int(u32))) },
                6 => .{ .float = @as(f32, @bitCast(try r.int(u32))) },
                7 => .{ .int = try r.int(u8) },
                8 => .{ .string = try r.str() },
                10 => .{ .int = @bitCast(try r.int(u64)) },
                11 => .{ .int = @bitCast(try r.int(u64)) },
                12 => .{ .float = @as(f64, @bitCast(try r.int(u64))) },
                9 => blk: {
                    const et = try r.int(u32);
                    const n = try r.int(u64);
                    const pos = r.p;
                    var j: u64 = 0;
                    while (j < n) : (j += 1) try r.skipValue(et);
                    break :blk .{ .array = .{ .elem_type = et, .count = n, .pos = pos } };
                },
                else => return error.GgufTruncated,
            };
            try g.kvs.put(alloc, key, v);
        }

        var t: u64 = 0;
        while (t < n_tensors) : (t += 1) {
            var d = TensorDesc{ .name = try r.str(), .typ = undefined, .ne = .{ 1, 1, 1, 1 }, .n_dims = try r.int(u32), .offset = 0 };
            if (d.n_dims > 4) return error.GgufTruncated;
            for (0..d.n_dims) |i| d.ne[i] = try r.int(u64);
            d.typ = @enumFromInt(try r.int(u32));
            d.offset = try r.int(u64);
            try g.tensors.put(alloc, d.name, d);
        }
        const alignment: usize = if (g.getInt("general.alignment")) |a| @intCast(a) else 32;
        g.data_start = std.mem.alignForward(usize, r.p, alignment);
        return g;
    }

    pub fn getInt(self: *const Gguf, key: []const u8) ?i64 {
        return switch (self.kvs.get(key) orelse return null) {
            .int => |v| v,
            .float => |f| @intFromFloat(f),
            else => null,
        };
    }

    pub fn getFloat(self: *const Gguf, key: []const u8) ?f64 {
        return switch (self.kvs.get(key) orelse return null) {
            .float => |f| f,
            .int => |v| @floatFromInt(v),
            else => null,
        };
    }

    pub fn getString(self: *const Gguf, key: []const u8) ?[]const u8 {
        return switch (self.kvs.get(key) orelse return null) {
            .string => |s| s,
            else => null,
        };
    }

    /// Integer for "<arch>.<suffix>"
    pub fn archInt(self: *const Gguf, arch: []const u8, suffix: []const u8) ?i64 {
        var buf: [128]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s}.{s}", .{ arch, suffix }) catch return null;
        return self.getInt(key);
    }

    pub fn archFloat(self: *const Gguf, arch: []const u8, suffix: []const u8) ?f64 {
        var buf: [128]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s}.{s}", .{ arch, suffix }) catch return null;
        return self.getFloat(key);
    }

    /// archInt, or the largest element of a u32/i32 array (LFM stores per-layer head
    /// counts, 0 on ShortConv layers). Mirrors tools/gguf_to_ksf.py max().
    pub fn archIntMax(self: *const Gguf, arch: []const u8, suffix: []const u8) ?i64 {
        if (self.archInt(arch, suffix)) |v| return v;
        var buf: [128]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s}.{s}", .{ arch, suffix }) catch return null;
        const a = switch (self.kvs.get(key) orelse return null) {
            .array => |a| a,
            else => return null,
        };
        if ((a.elem_type != 4 and a.elem_type != 5) or a.count == 0) return null;
        var r = Reader{ .b = self.blob, .p = a.pos };
        var m: i64 = std.math.minInt(i64);
        for (0..@intCast(a.count)) |_| {
            const u = r.int(u32) catch return null;
            m = @max(m, if (a.elem_type == 4) @as(i64, u) else @as(i64, @as(i32, @bitCast(u))));
        }
        return m;
    }

    /// Slices of a string array, allocated.
    pub fn stringArray(self: *const Gguf, alloc: std.mem.Allocator, key: []const u8) GgufError![]const []const u8 {
        const a = switch (self.kvs.get(key) orelse return error.GgufMissingKey) {
            .array => |a| a,
            else => return error.GgufMissingKey,
        };
        if (a.elem_type != 8) return error.GgufMissingKey;
        const out = try alloc.alloc([]const u8, @intCast(a.count));
        var r = Reader{ .b = self.blob, .p = a.pos };
        for (out) |*s| s.* = try r.str();
        return out;
    }

    /// BPE merges, allocated as "left right" strings. Handles both GGUF encodings: elem_type 8
    /// (classic space-joined strings) and elem_type 9 (HF-export: each merge a [left,right] pair).
    pub fn mergesArray(self: *const Gguf, alloc: std.mem.Allocator, key: []const u8) GgufError![]const []const u8 {
        const a = switch (self.kvs.get(key) orelse return error.GgufMissingKey) {
            .array => |a| a,
            else => return error.GgufMissingKey,
        };
        const out = try alloc.alloc([]const u8, @intCast(a.count));
        var r = Reader{ .b = self.blob, .p = a.pos };
        if (a.elem_type == 8) {
            for (out) |*s| s.* = try r.str();
            return out;
        }
        if (a.elem_type != 9) return error.GgufMissingKey;
        for (out) |*s| {
            const et = try r.int(u32);
            const n = try r.int(u64);
            if (et != 8 or n != 2) return error.GgufTruncated;
            const left = try r.str();
            const right = try r.str();
            const joined = try alloc.alloc(u8, left.len + 1 + right.len);
            @memcpy(joined[0..left.len], left);
            joined[left.len] = ' ';
            @memcpy(joined[left.len + 1 ..], right);
            s.* = joined;
        }
        return out;
    }

    /// i32 array (token types), allocated.
    pub fn i32Array(self: *const Gguf, alloc: std.mem.Allocator, key: []const u8, expected: usize) GgufError![]const i32 {
        const out = try alloc.alloc(i32, expected);
        @memset(out, @intFromEnum(bpe.TokenType.normal));
        const a = switch (self.kvs.get(key) orelse return out) {
            .array => |a| a,
            else => return out,
        };
        if (a.elem_type != 5 and a.elem_type != 4) return out;
        var r = Reader{ .b = self.blob, .p = a.pos };
        for (0..@min(expected, @as(usize, @intCast(a.count)))) |i| out[i] = @bitCast(try r.int(u32));
        return out;
    }

    pub fn tensor(self: *const Gguf, name: []const u8) GgufError!Tensor {
        const d = self.tensors.get(name) orelse {
            var pos: usize = 0;
            const copied = @min(name.len, last_missing_tensor.len);
            @memcpy(last_missing_tensor[0..copied], name[0..copied]);
            pos += copied;
            if (std.mem.startsWith(u8, name, "blk.")) {
                if (std.mem.indexOfScalarPos(u8, name, 4, '.')) |dot2| {
                    const prefix = name[0 .. dot2 + 1];
                    if (pos + 8 < last_missing_tensor.len) {
                        const hint = " (found:";
                        @memcpy(last_missing_tensor[pos .. pos + hint.len], hint);
                        pos += hint.len;
                        var it = self.tensors.iterator();
                        var count: usize = 0;
                        while (it.next()) |entry| {
                            if (std.mem.startsWith(u8, entry.key_ptr.*, prefix)) {
                                const tname = entry.key_ptr.*;
                                const short = if (tname.len > prefix.len) tname[prefix.len..] else tname;
                                if (pos + short.len + 2 < last_missing_tensor.len and count < 4) {
                                    last_missing_tensor[pos] = ' ';
                                    pos += 1;
                                    @memcpy(last_missing_tensor[pos .. pos + short.len], short);
                                    pos += short.len;
                                    count += 1;
                                }
                            }
                        }
                        if (pos < last_missing_tensor.len) {
                            last_missing_tensor[pos] = ')';
                            pos += 1;
                        }
                    }
                }
            }
            last_missing_tensor_len = pos;
            return error.MissingTensor;
        };
        const n_elems = d.ne[0] * d.ne[1] * d.ne[2] * d.ne[3];
        // ponytail: per-tensor NVMe loader populates d.data (and d.typ = .q8_0_rp) directly in the GGUF index
        if (d.data) |slice| {
            return .{ .typ = d.typ, .ne0 = @intCast(d.ne[0]), .ne1 = @intCast(n_elems / d.ne[0]), .data = slice };
        }
        const bi = blockInfo(d.typ) orelse {
            last_missing_tensor_len = @min(name.len, last_missing_tensor.len);
            @memcpy(last_missing_tensor[0..last_missing_tensor_len], name[0..last_missing_tensor_len]);
            return error.UnsupportedTensorType;
        };
        if (d.ne[0] % bi.elems != 0) return error.TensorShapeMismatch;
        const bytes: usize = @intCast(n_elems / bi.elems * bi.bytes);
        const start = self.data_start + @as(usize, @intCast(d.offset));
        if (start + bytes > self.blob.len) return error.GgufTruncated;
        return .{ .typ = d.typ, .ne0 = @intCast(d.ne[0]), .ne1 = @intCast(n_elems / d.ne[0]), .data = self.blob[start .. start + bytes] };
    }

    pub fn tensorSpan(self: *const Gguf, d: TensorDesc) GgufError!struct { offset: usize, size: usize, ne0: usize, ne1: usize } {
        const sz = try d.byteSize();
        const n_elems = d.ne[0] * d.ne[1] * d.ne[2] * d.ne[3];
        return .{
            .offset = self.data_start + @as(usize, @intCast(d.offset)),
            .size = sz,
            .ne0 = @intCast(d.ne[0]),
            .ne1 = @intCast(n_elems / d.ne[0]),
        };
    }

    pub fn tensorOpt(self: *const Gguf, name: []const u8) GgufError!?Tensor {
        if (!self.tensors.contains(name)) return null;
        return try self.tensor(name);
    }
};

// ============================================================================
// Quantized row dot products
// ============================================================================

const V8 = @Vector(8, f32);
const V16 = @Vector(16, f32);
const bit_indices_16 = @Vector(16, u4){ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };

inline fn f16to32(b: []const u8) f32 {
    const u = std.mem.readInt(u16, b[0..2], .little);
    if ((u & 0x7C00) == 0x7C00) return 0.0; // Inf/NaN bit patterns -> 0
    // No magnitude clamp: real weights exceed 1.0 (outlier channels, e.g. LFM2 blk.3 ffn_down).
    return @floatCast(@as(f16, @bitCast(u)));
}

inline fn loadV16(x: []const f32) V16 {
    return x[0..16].*;
}

/// dot(q[0..32] as unsigned nibble/byte values, x[0..32]) given 32 u8 values in `q`.
inline fn dotU8x32(q: [32]u8, x: []const f32) f32 {
    const qv0: @Vector(16, u8) = q[0..16].*;
    const qv1: @Vector(16, u8) = q[16..32].*;
    const acc0 = @as(V16, @floatFromInt(qv0)) * loadV16(x[0..16]);
    const acc1 = @as(V16, @floatFromInt(qv1)) * loadV16(x[16..32]);
    return @reduce(.Add, acc0 + acc1);
}

inline fn dotI8x32(q: [32]i8, x: []const f32) f32 {
    const qv0: @Vector(16, i8) = q[0..16].*;
    const qv1: @Vector(16, i8) = q[16..32].*;
    const acc0 = @as(V16, @floatFromInt(qv0)) * loadV16(x[0..16]);
    const acc1 = @as(V16, @floatFromInt(qv1)) * loadV16(x[16..32]);
    return @reduce(.Add, acc0 + acc1);
}

inline fn sum32(x: []const f32) f32 {
    const a: V16 = loadV16(x[0..16]);
    const b: V16 = loadV16(x[16..32]);
    return @reduce(.Add, a + b);
}

pub fn scaleMinK4(j: usize, q: []const u8) struct { sc: u8, m: u8 } {
    if (j < 4) return .{ .sc = q[j] & 63, .m = q[j + 4] & 63 };
    return .{
        .sc = (q[j + 4] & 0xF) | ((q[j - 4] >> 6) << 4),
        .m = (q[j + 4] >> 4) | ((q[j] >> 6) << 4),
    };
}

fn dotQ8_0(row: []const u8, x: []const f32) f32 {
    var total: f32 = 0;
    var b: usize = 0;
    while (b * 34 < row.len) : (b += 1) {
        if ((b + 16) * 34 < row.len and (b & 1 == 0)) {
            @prefetch(row.ptr + (b + 16) * 34, .{ .rw = .read, .locality = 0, .cache = .data });
        }
        const blk = row[b * 34 ..][0..34];
        const q: *const [32]i8 = @ptrCast(blk[2..34]);
        const s = f16to32(blk[0..2]);
        const d = dotI8x32(q.*, x[b * 32 ..]);
        const term = s * d;
        if (!std.math.isNan(term) and !std.math.isInf(term)) {
            total += term;
        }
    }
    return total;
}

fn dotQ4_0(row: []const u8, x: []const f32) f32 {
    var total: f32 = 0;
    var b: usize = 0;
    while (b * 18 < row.len) : (b += 1) {
        if ((b + 24) * 18 < row.len and (b & 3 == 0)) {
            @prefetch(row.ptr + (b + 24) * 18, .{ .rw = .read, .locality = 0, .cache = .data });
        }
        const blk = row[b * 18 ..][0..18];
        const raw: @Vector(16, u8) = blk[2..18].*;
        const lo: @Vector(16, u8) = raw & @as(@Vector(16, u8), @splat(0x0F));
        const hi: @Vector(16, u8) = raw >> @as(@Vector(16, u3), @splat(4));
        const q0_i32: @Vector(16, i32) = @as(@Vector(16, i32), lo) - @as(@Vector(16, i32), @splat(8));
        const q1_i32: @Vector(16, i32) = @as(@Vector(16, i32), hi) - @as(@Vector(16, i32), @splat(8));
        const acc0 = @as(V16, @floatFromInt(q0_i32)) * loadV16(x[b * 32 ..][0..16]);
        const acc1 = @as(V16, @floatFromInt(q1_i32)) * loadV16(x[b * 32 + 16 ..][0..16]);
        const s = f16to32(blk[0..2]);
        const sum = @reduce(.Add, acc0 + acc1);
        const term = s * sum;
        if (!std.math.isNan(term) and !std.math.isInf(term)) {
            total += term;
        }
    }
    return if (std.math.isNan(total) or std.math.isInf(total)) 0.0 else total;
}

fn dotQ4_0_scalar(row: []const u8, x: []const f32) f32 {
    var total: f32 = 0;
    var b: usize = 0;
    while (b * 18 < row.len) : (b += 1) {
        if ((b + 24) * 18 < row.len and (b & 3 == 0)) {
            @prefetch(row.ptr + (b + 24) * 18, .{ .rw = .read, .locality = 0, .cache = .data });
        }
        const blk = row[b * 18 ..][0..18];
        const s = f16to32(blk[0..2]);
        var sum: f32 = 0;
        for (0..16) |i| {
            const byte = blk[2 + i];
            const lo: f32 = @floatFromInt(@as(i32, byte & 0x0F) - 8);
            const hi: f32 = @floatFromInt(@as(i32, byte >> 4) - 8);
            sum += lo * x[b * 32 + i] + hi * x[b * 32 + 16 + i];
        }
        total += s * sum;
    }
    return if (std.math.isNan(total) or std.math.isInf(total)) 0.0 else total;
}

fn dotQ4_1(row: []const u8, x: []const f32) f32 {
    var total: f32 = 0;
    var b: usize = 0;
    while (b * 20 < row.len) : (b += 1) {
        const blk = row[b * 20 ..][0..20];
        const d = f16to32(blk[0..2]);
        const m = f16to32(blk[2..4]);
        const raw: @Vector(16, u8) = blk[4..20].*;
        const lo: @Vector(16, u8) = raw & @as(@Vector(16, u8), @splat(0x0F));
        const hi: @Vector(16, u8) = raw >> @as(@Vector(16, u3), @splat(4));
        const q0: @Vector(16, f32) = @floatFromInt(lo);
        const q1: @Vector(16, f32) = @floatFromInt(hi);
        const acc0 = q0 * loadV16(x[b * 32 ..][0..16]);
        const acc1 = q1 * loadV16(x[b * 32 + 16 ..][0..16]);
        const sum_q = @reduce(.Add, acc0 + acc1);
        const sum_x = sum32(x[b * 32 ..][0..32]);
        const term = d * sum_q + m * sum_x;
        if (!std.math.isNan(term) and !std.math.isInf(term)) {
            total += term;
        }
    }
    return if (std.math.isNan(total) or std.math.isInf(total)) 0.0 else total;
}

fn dotQ5_0(row: []const u8, x: []const f32) f32 {
    var total: f32 = 0;
    var b: usize = 0;
    while (b * 22 < row.len) : (b += 1) {
        const blk = row[b * 22 ..][0..22];
        const qh = std.mem.readInt(u32, blk[2..6], .little);
        const qh0 = @as(u16, @truncate(qh));
        const qh1 = @as(u16, @truncate(qh >> 16));

        const raw: @Vector(16, u8) = blk[6..22].*;
        const lo: @Vector(16, u8) = raw & @as(@Vector(16, u8), @splat(0x0F));
        const hi: @Vector(16, u8) = raw >> @as(@Vector(16, u3), @splat(4));

        const bits0: @Vector(16, u16) = (@as(@Vector(16, u16), @splat(qh0)) >> bit_indices_16) & @as(@Vector(16, u16), @splat(1));
        const bits1: @Vector(16, u16) = (@as(@Vector(16, u16), @splat(qh1)) >> bit_indices_16) & @as(@Vector(16, u16), @splat(1));
        const h0: @Vector(16, u8) = @truncate(bits0);
        const h1: @Vector(16, u8) = @truncate(bits1);

        const val0 = lo | (h0 << @as(@Vector(16, u3), @splat(4)));
        const val1 = hi | (h1 << @as(@Vector(16, u3), @splat(4)));

        const q0_i32: @Vector(16, i32) = @as(@Vector(16, i32), val0) - @as(@Vector(16, i32), @splat(16));
        const q1_i32: @Vector(16, i32) = @as(@Vector(16, i32), val1) - @as(@Vector(16, i32), @splat(16));

        const acc0 = @as(V16, @floatFromInt(q0_i32)) * loadV16(x[b * 32 ..][0..16]);
        const acc1 = @as(V16, @floatFromInt(q1_i32)) * loadV16(x[b * 32 + 16 ..][0..16]);

        const s = f16to32(blk[0..2]);
        const sum = @reduce(.Add, acc0 + acc1);
        const term = s * sum;
        if (!std.math.isNan(term) and !std.math.isInf(term)) {
            total += term;
        }
    }
    return total;
}

fn dotBf16(row: []const u8, x: []const f32) f32 {
    var acc: f32 = 0;
    for (0..x.len) |i| {
        const u = @as(u32, std.mem.readInt(u16, row[i * 2 ..][0..2], .little)) << 16;
        acc += @as(f32, @bitCast(u)) * x[i];
    }
    return acc;
}

fn dotF32(row: []const u8, x: []const f32) f32 {
    var acc: V16 = @splat(0);
    var i: usize = 0;
    const n = x.len;
    while (i + 16 <= n) : (i += 16) {
        var w_buf: [16]f32 = undefined;
        for (0..16) |k| {
            w_buf[k] = @as(f32, @bitCast(std.mem.readInt(u32, row[(i + k) * 4 ..][0..4], .little)));
        }
        const wv: V16 = w_buf;
        const xv: V16 = loadV16(x[i..][0..16]);
        acc += wv * xv;
    }
    var s = @reduce(.Add, acc);
    while (i < n) : (i += 1) {
        s += @as(f32, @bitCast(std.mem.readInt(u32, row[i * 4 ..][0..4], .little))) * x[i];
    }
    return s;
}

fn dotF16(row: []const u8, x: []const f32) f32 {
    var acc: f32 = 0;
    for (0..x.len) |i| acc += f16to32(row[i * 2 ..][0..2]) * x[i];
    return acc;
}

// ---------------------------------------------------------------------------
// Integer path for K-quants: the activation vector is quantized once per matvec to int8
// with one scale per 256 values (llama.cpp's Q8_K), then each weight block is an integer
// dot product in 16-bit lanes (products fit: |q6| <= 32 and |q4| <= 15 times 127).
// ---------------------------------------------------------------------------

pub const MAX_ACT = 32768;
/// Max tokens per batched int8 K-quant matvec (one weight sweep serves all of them).
pub const SEQ_CHUNK = 64; // covers a 52-token LLaDA canvas in one weight sweep
pub const Q8Act = struct {
    q: []const i8,
    d: []const f32, // one scale per 256
    bsum: []const i32, // sum of q per 32 (Q4_K min term)
};

pub const Q8ActBuf = struct {
    q: [MAX_ACT]i8 align(64) = undefined,
    d: [MAX_ACT / QK_K]f32 align(64) = undefined,
    bsum: [MAX_ACT / 32]i32 align(64) = undefined,

    pub fn quantize(self: *Q8ActBuf, x: []const f32) Q8Act {
        const nb = x.len / QK_K;
        for (0..nb) |b| {
            const xb = x[b * QK_K ..][0..QK_K];
            var amax: f32 = 0;
            for (xb) |v| {
                if (!std.math.isNan(v) and !std.math.isInf(v)) {
                    amax = @max(amax, @abs(v));
                }
            }
            const d = amax / 127.0;
            const id: f32 = if (d != 0) 1.0 / d else 0;
            self.d[b] = d;
            for (0..QK_K) |i| {
                const scaled = @round(xb[i] * id);
                const clamped = if (std.math.isNan(scaled) or std.math.isInf(scaled))
                    0.0
                else
                    std.math.clamp(scaled, -127.0, 127.0);
                self.q[b * QK_K + i] = @intFromFloat(clamped);
            }
            for (0..QK_K / 32) |c| {
                var s: i32 = 0;
                for (self.q[b * QK_K + c * 32 ..][0..32]) |v| s += v;
                self.bsum[b * (QK_K / 32) + c] = s;
            }
        }
        return .{ .q = self.q[0..x.len], .d = self.d[0..nb], .bsum = self.bsum[0 .. x.len / 32] };
    }
};

/// sum(a[i] * b[i]) for 32 values, a as unsigned or signed small ints, in 32-lane vector arithmetic
inline fn idot32(comptime A: type, a: *const [32]A, b: *const [32]i8) i32 {
    const V32 = @Vector(32, i16);
    const va: V32 = @as(V32, a.*);
    const vb: V32 = @as(V32, @as(@Vector(32, i8), b.*));
    return @reduce(.Add, @as(@Vector(32, i32), va * vb));
}

inline fn idot32Vec(comptime A: type, a: @Vector(32, A), b: []const i8) i32 {
    const V32 = @Vector(32, i16);
    const va: V32 = @as(V32, a);
    const vb: V32 = @as(V32, @as(@Vector(32, i8), b[0..32].*));
    return @reduce(.Add, @as(@Vector(32, i32), va * vb));
}

fn dotQ4K_q8(row: []const u8, a: Q8Act) f32 {
    var total: f32 = 0;
    var b: usize = 0;
    while (b * 144 < row.len) : (b += 1) {
        if ((b + 3) * 144 < row.len) {
            const pf = row.ptr + (b + 3) * 144;
            @prefetch(pf, .{ .rw = .read, .locality = 0, .cache = .data });
            @prefetch(pf + 64, .{ .rw = .read, .locality = 0, .cache = .data });
            @prefetch(pf + 128, .{ .rw = .read, .locality = 0, .cache = .data });
        }
        const blk = row[b * 144 ..][0..144];
        const d = f16to32(blk[0..2]) * a.d[b];
        const dmin = f16to32(blk[2..4]) * a.d[b];
        const scales = blk[4..16];
        var acc_v: @Vector(32, i32) = @splat(0);
        var summ: i32 = 0;
        for (0..4) |j| {
            const q = blk[16 + j * 32 ..][0..32];
            const qv: @Vector(32, u8) = q.*;
            const lo = qv & @as(@Vector(32, u8), @splat(0xF));
            const hi = qv >> @as(@Vector(32, u3), @splat(4));
            const s0 = scaleMinK4(2 * j, scales);
            const s1 = scaleMinK4(2 * j + 1, scales);
            const xq = a.q[b * QK_K + j * 64 ..];

            const s0_splat: @Vector(32, i32) = @splat(@as(i32, s0.sc));
            const s1_splat: @Vector(32, i32) = @splat(@as(i32, s1.sc));
            const vlo: @Vector(32, i16) = @as(@Vector(32, i16), lo);
            const x0: @Vector(32, i16) = @as(@Vector(32, i16), @as(@Vector(32, i8), xq[0..32].*));
            acc_v += @as(@Vector(32, i32), vlo * x0) * s0_splat;

            const vhi: @Vector(32, i16) = @as(@Vector(32, i16), hi);
            const x1: @Vector(32, i16) = @as(@Vector(32, i16), @as(@Vector(32, i8), xq[32..64].*));
            acc_v += @as(@Vector(32, i32), vhi * x1) * s1_splat;

            summ += @as(i32, s0.m) * a.bsum[b * 8 + 2 * j] + @as(i32, s1.m) * a.bsum[b * 8 + 2 * j + 1];
        }
        total += d * @as(f32, @floatFromInt(@reduce(.Add, acc_v))) - dmin * @as(f32, @floatFromInt(summ));
    }
    return total;
}

fn dotQ5K_q8(row: []const u8, a: Q8Act) f32 {
    var total: f32 = 0;
    var b: usize = 0;
    while (b * 176 < row.len) : (b += 1) {
        if ((b + 3) * 176 < row.len) {
            const pf = row.ptr + (b + 3) * 176;
            @prefetch(pf, .{ .rw = .read, .locality = 0, .cache = .data });
            @prefetch(pf + 64, .{ .rw = .read, .locality = 0, .cache = .data });
            @prefetch(pf + 128, .{ .rw = .read, .locality = 0, .cache = .data });
        }
        const blk = row[b * 176 ..][0..176];
        const d = f16to32(blk[0..2]) * a.d[b];
        const dmin = f16to32(blk[2..4]) * a.d[b];
        const scales = blk[4..16];
        const qh = blk[16..48];
        const qs = blk[48..176];
        var acc_v: @Vector(32, i32) = @splat(0);
        var summ: i32 = 0;
        var mask1: u8 = 1;
        var mask2: u8 = 2;
        for (0..4) |j| {
            const q = qs[j * 32 ..][0..32];
            const qv: @Vector(32, u8) = q.*;
            const lo = qv & @as(@Vector(32, u8), @splat(0xF));
            const hi = qv >> @as(@Vector(32, u3), @splat(4));
            var b1: [32]u8 = undefined;
            var b2: [32]u8 = undefined;
            for (0..32) |l| {
                b1[l] = if ((qh[l] & mask1) != 0) 16 else 0;
                b2[l] = if ((qh[l] & mask2) != 0) 16 else 0;
            }
            const q0: @Vector(32, u8) = lo + @as(@Vector(32, u8), b1);
            const q1: @Vector(32, u8) = hi + @as(@Vector(32, u8), b2);
            const s0 = scaleMinK4(2 * j, scales);
            const s1 = scaleMinK4(2 * j + 1, scales);
            const xq = a.q[b * QK_K + j * 64 ..];

            const s0_splat: @Vector(32, i32) = @splat(@as(i32, s0.sc));
            const s1_splat: @Vector(32, i32) = @splat(@as(i32, s1.sc));
            const v0: @Vector(32, i16) = @as(@Vector(32, i16), q0);
            const x0: @Vector(32, i16) = @as(@Vector(32, i16), @as(@Vector(32, i8), xq[0..32].*));
            acc_v += @as(@Vector(32, i32), v0 * x0) * s0_splat;

            const v1: @Vector(32, i16) = @as(@Vector(32, i16), q1);
            const x1: @Vector(32, i16) = @as(@Vector(32, i16), @as(@Vector(32, i8), xq[32..64].*));
            acc_v += @as(@Vector(32, i32), v1 * x1) * s1_splat;

            summ += @as(i32, s0.m) * a.bsum[b * 8 + 2 * j] + @as(i32, s1.m) * a.bsum[b * 8 + 2 * j + 1];
            mask1 <<= 2;
            mask2 <<= 2;
        }
        total += d * @as(f32, @floatFromInt(@reduce(.Add, acc_v))) - dmin * @as(f32, @floatFromInt(summ));
    }
    return total;
}

fn dotQ2K_q8(row: []const u8, a: Q8Act) f32 {
    const V16i = @Vector(16, i32);
    var total: f32 = 0;
    var b: usize = 0;
    while (b * 84 < row.len) : (b += 1) {
        const blk = row[b * 84 ..][0..84];
        const d = f16to32(blk[80..82]) * a.d[b];
        const dmin = f16to32(blk[82..84]) * a.d[b];
        var acc: i32 = 0;
        var summ: i32 = 0;
        for (0..2) |half| {
            const qv: @Vector(32, u8) = blk[16 + half * 32 ..][0..32].*;
            for (0..4) |j| {
                const is0 = half * 8 + j * 2;
                const shift: @Vector(32, u3) = @splat(@intCast(j * 2));
                const q: [32]u8 = (qv >> shift) & @as(@Vector(32, u8), @splat(3));
                const off = b * QK_K + half * 128 + j * 32;
                const x0: V16i = @as(@Vector(16, i8), a.q[off..][0..16].*);
                const x1: V16i = @as(@Vector(16, i8), a.q[off + 16 ..][0..16].*);
                const q0: V16i = @as(@Vector(16, u8), q[0..16].*);
                const q1: V16i = @as(@Vector(16, u8), q[16..32].*);
                acc += @as(i32, blk[is0] & 0xF) * @reduce(.Add, q0 * x0) + @as(i32, blk[is0 + 1] & 0xF) * @reduce(.Add, q1 * x1);
                const s0 = @reduce(.Add, x0);
                summ += @as(i32, blk[is0] >> 4) * s0 + @as(i32, blk[is0 + 1] >> 4) * (a.bsum[off / 32] - s0);
            }
        }
        total += d * @as(f32, @floatFromInt(acc)) - dmin * @as(f32, @floatFromInt(summ));
    }
    return total;
}

const kvalues_mxfp4 = [16]f32{ 0, 1, 2, 3, 4, 6, 8, 12, 0, -1, -2, -3, -4, -6, -8, -12 };

pub fn ue4m3ToF32(x: u8) f32 {
    if (x == 0 or x == 0x7F) return 0.0;
    const exp: i32 = @intCast((x >> 3) & 0xF);
    const man: f32 = @floatFromInt(x & 0x7);
    const raw: f32 = if (exp == 0)
        std.math.ldexp(man, -9)
    else
        std.math.ldexp(1.0 + man / 8.0, exp - 7);
    return raw * 0.5;
}

fn dotNvfp4(row: []const u8, x: []const f32) f32 {
    var total: f32 = 0;
    const nb = x.len / 64;
    for (0..nb) |b| {
        const blk = row[b * 36 ..][0..36];
        const qs = blk[4..36];
        for (0..4) |s| {
            const d = ue4m3ToF32(blk[s]);
            var sub: f32 = 0;
            const xb = x[b * 64 + s * 16 ..][0..16];
            for (0..8) |j| {
                const byte = qs[s * 8 + j];
                sub += kvalues_mxfp4[byte & 0x0F] * xb[j] + kvalues_mxfp4[byte >> 4] * xb[j + 8];
            }
            total += d * sub;
        }
    }
    return total;
}

pub fn rowDot(t: Tensor, r: usize, x: []const f32) f32 {
    const row = t.row(r);
    return switch (t.typ) {
        .q2_k, .q4_k, .q5_k, .q6_k => 0, // matvec routes K-quants through the int8 path
        .q8_0 => dotQ8_0(row, x),
        .q5_0 => dotQ5_0(row, x),
        .q4_0 => dotQ4_0(row, x),
        .q4_1 => dotQ4_1(row, x),
        .f16 => dotF16(row, x),
        .bf16, .bf16_ggml => dotBf16(row, x),
        .f32 => dotF32(row, x),
        .nvfp4 => dotNvfp4(row, x),
        .q8_0_rp, _ => 0,
    };
}

/// out[r] = W[r] . x for r in [r0, r1)
pub fn matvecRange(out: []f32, w: Tensor, x: []const f32, r0: usize, r1: usize) void {
    for (r0..r1) |r| {
        if (r + 1 < r1) {
            const next_row = w.row(r + 1);
            if (next_row.len >= 128) {
                @prefetch(next_row.ptr, .{ .rw = .read, .locality = 0, .cache = .data });
                @prefetch(next_row.ptr + 64, .{ .rw = .read, .locality = 0, .cache = .data });
            }
        }
        const v = rowDot(w, r, x);
        out[r] = if (std.math.isNan(v) or std.math.isInf(v)) 0.0 else v;
    }
}

var g_q4k_matvec: ?simd_lab.Q4kMatvecFn = null;
inline fn getQ4kMatvec() simd_lab.Q4kMatvecFn {
    if (g_q4k_matvec == null) g_q4k_matvec = simd_lab.bestQ4kMatvec();
    return g_q4k_matvec.?;
}

var g_q6k_matvec: ?simd_lab.Q6kMatvecFn = null;
inline fn getQ6kMatvec() simd_lab.Q6kMatvecFn {
    if (g_q6k_matvec == null) g_q6k_matvec = simd_lab.bestQ6kMatvec();
    return g_q6k_matvec.?;
}

fn matvecRangeQ8(out: []f32, w: Tensor, a: Q8Act, r0: usize, r1: usize) void {
    switch (w.typ) {
        .q4_k => {
            const f = getQ4kMatvec();
            f(w.data.ptr, w.rowBytes(), a.q.ptr, a.d.ptr, a.bsum.ptr, out.ptr, r0, r1, w.ne0);
        },
        .q5_k => for (r0..r1) |r| {
            if (r + 1 < r1) {
                const next_row = w.row(r + 1);
                if (next_row.len >= 128) {
                    @prefetch(next_row.ptr, .{ .rw = .read, .locality = 0, .cache = .data });
                    @prefetch(next_row.ptr + 64, .{ .rw = .read, .locality = 0, .cache = .data });
                }
            }
            const v = dotQ5K_q8(w.row(r), a);
            out[r] = if (std.math.isNan(v) or std.math.isInf(v)) 0.0 else v;
        },
        .q6_k => getQ6kMatvec()(w.data.ptr, w.rowBytes(), a.q.ptr, a.d.ptr, out.ptr, r0, r1, w.ne0),
        .q2_k => for (r0..r1) |r| {
            const v = dotQ2K_q8(w.row(r), a);
            out[r] = if (std.math.isNan(v) or std.math.isInf(v)) 0.0 else v;
        },
        else => unreachable,
    }
}

fn matvecRangeQ8Seq(out: []f32, w: Tensor, acts: []const Q8Act, seq: usize, r0: usize, r1: usize) void {
    const rows = w.ne1;
    switch (w.typ) {
        .q4_k => {
            // Best-tier (Zen 4 VNNI) kernel once per token; the 16-row grab stays in L2 across tokens.
            const f = getQ4kMatvec();
            for (0..seq) |t| f(w.data.ptr, w.rowBytes(), acts[t].q.ptr, acts[t].d.ptr, acts[t].bsum.ptr, out.ptr + t * rows, r0, r1, w.ne0);
        },
        .q5_k => for (r0..r1) |r| {
            if (r + 1 < r1) {
                const next_row = w.row(r + 1);
                if (next_row.len >= 128) {
                    @prefetch(next_row.ptr, .{ .rw = .read, .locality = 0, .cache = .data });
                    @prefetch(next_row.ptr + 64, .{ .rw = .read, .locality = 0, .cache = .data });
                }
            }
            const r_row = w.row(r);
            for (0..seq) |t| {
                const v = dotQ5K_q8(r_row, acts[t]);
                out[t * rows + r] = if (std.math.isNan(v) or std.math.isInf(v)) 0.0 else v;
            }
        },
        .q6_k => {
            // Best-tier kernel once per token; the 16-row grab stays in L2 across tokens.
            const f = getQ6kMatvec();
            for (0..seq) |t| f(w.data.ptr, w.rowBytes(), acts[t].q.ptr, acts[t].d.ptr, out.ptr + t * rows, r0, r1, w.ne0);
        },
        .q2_k => for (r0..r1) |r| {
            for (0..seq) |t| {
                const v = dotQ2K_q8(w.row(r), acts[t]);
                out[t * rows + r] = if (std.math.isNan(v) or std.math.isInf(v)) 0.0 else v;
            }
        },
        else => unreachable,
    }
}

/// Optional worker pool for matvec. `run(ctx, job)` must call `matvecWorker(job)` on every
/// worker and return only once all have returned. The kernel wires this to UEFI MP services;
/// when null (or for small matrices) matvec runs on the calling core.
pub const Pool = struct {
    ctx: ?*anyopaque,
    run: *const fn (ctx: ?*anyopaque, job: *MatvecJob) void,
};
pub var pool: ?Pool = null;

pub const MatvecJob = struct {
    out: []f32,
    w: Tensor,
    x: []const f32,
    xq: ?Q8Act = null,
    /// >1 batches a GEMM: `x` holds `seq` input vectors (row-major, each w.ne0 long) and `out`
    /// holds `seq` output vectors (each w.ne1 long). One dispatch covers the whole sequence,
    /// amortising AP-startup over seq×rows work. Float path only (xq must be null).
    seq: usize = 1,
    /// Batched int8 K-quant path: one Q8Act per sequence token (up to 4 tokens).
    xqs: ?[]const Q8Act = null,
    /// VNNI Q8_0 path (all three set together): activations pre-quantised to int8 with one f32
    /// scale per 32-block. xq8 = seq×in int8, xs8 = seq×(in/32) f32, q8dot = best-tier kernel.
    xq8: ?[]const i8 = null,
    /// Repacked Q8_0 path (w.typ == .q8_0_rp): u8-biased activations; per-32 scales in xs8.
    xu8: ?[]const u8 = null,
    xs8: ?[]const f32 = null,
    q8gemm: ?*const fn ([*]const u8, usize, [*]const i8, [*]const f32, [*]f32, usize, usize, usize, usize, usize) callconv(.c) void = null,
    /// When set, the workers run multi-head attention instead of a matvec: next_row indexes
    /// (query*n_head + head) tasks. w/x/out above are unused.
    attn: ?*const AttnCtx = null,
    /// When set, the workers quantise activations to int8 (per-32-block): next_row indexes tokens.
    quant: ?*const QuantCtx = null,
    /// When set, the workers run an arbitrary per-token callback: next_row indexes tokens 0..n.
    ptoken: ?*const PTokenCtx = null,
    next_row: std.atomic.Value(usize) align(64) = .init(0),
};

pub const PTokenCtx = struct {
    ctx: ?*anyopaque,
    work: *const fn (?*anyopaque, usize) void,
    n: usize,
};

fn ptokenWorker(job: *MatvecJob, c: *const PTokenCtx) void {
    const grab: usize = if (c.n <= 32) 1 else TOKEN_GRAB;
    while (true) {
        const t0 = job.next_row.fetchAdd(grab, .monotonic);
        if (t0 >= c.n) return;
        const t1 = @min(c.n, t0 + grab);
        for (t0..t1) |t| c.work(c.ctx, t);
    }
}

pub const AttnCtx = struct {
    q: []const f32,
    k: []const f32,
    v: []const f32,
    out: []f32,
    seq: usize,
    nh: usize,
    hd: usize,
};

pub const QuantCtx = struct {
    x: []const f32, // seq*in
    xq: []i8, // seq*in
    xs: []f32, // seq*(in/32)
    seq: usize,
    in: usize,
    xu8: []u8 = &.{}, // optional seq*in: xq ^ 0x80 for the repacked (u8 x s8) GEMM
};

fn quantWorker(job: *MatvecJob, c: *const QuantCtx) void {
    const nb = c.in / 32;
    while (true) {
        const t0 = job.next_row.fetchAdd(TOKEN_GRAB, .monotonic);
        if (t0 >= c.seq) return;
        const t1 = @min(c.seq, t0 + TOKEN_GRAB);
        // Same routine as the serial path, so pool and 1-core quantization are bit-identical.
        for (t0..t1) |t| {
            quantizeQ8_0(c.x[t * c.in ..][0..c.in], c.xq[t * c.in ..][0..c.in], c.xs[t * nb ..][0..nb]);
            if (c.xu8.len > 0) for (c.xq[t * c.in ..][0..c.in], c.xu8[t * c.in ..][0..c.in]) |q, *u| {
                u.* = @as(u8, @bitCast(q)) ^ 0x80;
            };
        }
    }
}

/// Fast exp (range-reduce + 5th-order poly, ~1e-6), avoiding the slow freestanding @exp used
/// 2.2M times in softmax. Shared by the parallel and scalar attention paths so both match.
pub fn fastExp(x: f32) f32 {
    if (x < -87.0) return 0;
    if (x > 88.0) return 3.0e38;
    const log2e: f32 = 1.44269504;
    const kf = @floor(x * log2e + 0.5);
    const r = x - kf * 0.69314718;
    const p = 1.0 + r * (1.0 + r * (0.5 + r * (0.16666667 + r * (0.041666668 + r * 0.008333334))));
    const ki: i32 = @intFromFloat(kf);
    const bits: u32 = @bitCast((ki + 127) << 23);
    return p * @as(f32, @bitCast(bits));
}

fn attnWorker(job: *MatvecJob, a: *const AttnCtx) void {
    const stride = a.nh * a.hd;
    const scale = 1.0 / @sqrt(@as(f32, @floatFromInt(a.hd)));
    const tasks = a.seq * a.nh;
    while (true) {
        const t0 = job.next_row.fetchAdd(ROWS_PER_GRAB, .monotonic);
        if (t0 >= tasks) return;
        const t1 = @min(tasks, t0 + ROWS_PER_GRAB);
        for (t0..t1) |task| {
            const head = task / a.seq; // head-major: one grab reuses one head's K/V from L2
            const i = task % a.seq;
            const off = head * a.hd;
            const qi = a.q[i * stride + off ..][0..a.hd];
            var scores: [512]f32 = undefined; // seq <= 512 (AP stacks are 32 KB)
            var maxs: f32 = -3.4e38;
            for (0..a.seq) |j| {
                scores[j] = dot(qi, a.k[j * stride + off ..][0..a.hd]) * scale;
                maxs = @max(maxs, scores[j]);
            }
            var sum: f32 = 0;
            for (0..a.seq) |j| {
                scores[j] = fastExp(scores[j] - maxs);
                sum += scores[j];
            }
            const oi = a.out[i * stride + off ..][0..a.hd]; // aliases qi: scores are done
            @memset(oi, 0);
            for (0..a.seq) |j| {
                const sj: V16 = @splat(scores[j]);
                const vj = a.v[j * stride + off ..][0..a.hd];
                var e: usize = 0;
                while (e + 16 <= a.hd) : (e += 16) oi[e..][0..16].* = loadV16(oi[e..]) + sj * loadV16(vj[e..]);
                while (e < a.hd) : (e += 1) oi[e] += scores[j] * vj[e];
            }
            for (oi) |*o| o.* /= sum;
        }
    }
}

const ROWS_PER_GRAB = 16;
const TOKEN_GRAB = 2; // per-token work (quant/ptoken): small so short seqs saturate all cores

/// Grabs row blocks until none are left; safe to run on any number of cores at once.
pub fn matvecWorker(job: *MatvecJob) void {
    if (job.attn) |a| return attnWorker(job, a);
    if (job.quant) |c| return quantWorker(job, c);
    if (job.ptoken) |c| return ptokenWorker(job, c);
    const rows = job.w.ne1;
    const in = job.w.ne0;
    while (true) {
        const r0 = job.next_row.fetchAdd(ROWS_PER_GRAB, .monotonic);
        if (r0 >= rows) return;
        const r1 = @min(rows, r0 + ROWS_PER_GRAB);
        if (job.xu8) |xu| {
            g_q8rp_gemm.?(job.w.data.ptr, xu.ptr, job.xs8.?.ptr, job.out.ptr, r0, r1, job.seq, in, rows);
        } else if (job.q8gemm) |g| {
            // One batched kernel call per grab: row range × all tokens, inner VNNI loop inlined.
            g(job.w.data.ptr, job.w.rowBytes(), job.xq8.?.ptr, job.xs8.?.ptr, job.out.ptr, r0, r1, job.seq, in, rows);
        } else if (job.xqs) |acts| {
            matvecRangeQ8Seq(job.out, job.w, acts, job.seq, r0, r1);
        } else if (job.seq > 1) {
            for (r0..r1) |r| {
                for (0..job.seq) |t| {
                    const xt = job.x[t * in ..][0..in];
                    const v = rowDot(job.w, r, xt);
                    job.out[t * rows + r] = if (std.math.isNan(v) or std.math.isInf(v)) 0.0 else v;
                }
            }
        } else if (job.xq) |a| matvecRangeQ8(job.out, job.w, a, r0, r1) else matvecRange(job.out, job.w, job.x, r0, r1);
    }
}

/// Activation scratch for the integer path (one per calling core; matvec is called from the
/// kernel's main core only, workers only read it).
var act_buf: Q8ActBuf align(64) = .{};
var act_bufs: [SEQ_CHUNK]Q8ActBuf align(64) = [_]Q8ActBuf{.{}} ** SEQ_CHUNK;
var act_slice: [SEQ_CHUNK]Q8Act = undefined;

var g_q8_gemm: ?simd_lab.Q8GemmFn = null;
pub inline fn getQ8Gemm() simd_lab.Q8GemmFn {
    if (g_q8_gemm == null) g_q8_gemm = simd_lab.bestQ8Gemm();
    return g_q8_gemm.?;
}

var act_q8_xq: [MAX_ACT]i8 align(64) = undefined;
var act_q8_xs: [MAX_ACT / 32]f32 align(64) = undefined;

pub fn quantizeQ8_0(x: []const f32, xq: []i8, xs: []f32) void {
    const nb = x.len / 32;
    const min_bound: V16 = @splat(-127.0);
    const max_bound: V16 = @splat(127.0);

    for (0..nb) |b| {
        const v0: V16 = x[b * 32 ..][0..16].*;
        const v1: V16 = x[b * 32 + 16 ..][0..16].*;
        const amax = @reduce(.Max, @max(@abs(v0), @abs(v1)));

        const d = amax / 127.0;
        const id: f32 = if (d != 0) 1.0 / d else 0;
        xs[b] = d;

        const id_vec: V16 = @splat(id);
        const s0 = @min(@max(@round(v0 * id_vec), min_bound), max_bound);
        const s1 = @min(@max(@round(v1 * id_vec), min_bound), max_bound);

        const iv0: @Vector(16, i32) = @intFromFloat(s0);
        const iv1: @Vector(16, i32) = @intFromFloat(s1);

        const b0: @Vector(16, i8) = @intCast(iv0);
        const b1: @Vector(16, i8) = @intCast(iv1);

        xq[b * 32 ..][0..16].* = b0;
        xq[b * 32 + 16 ..][0..16].* = b1;
    }

    if (x.len % 32 != 0) {
        const remainder = x.len % 32;
        const xb = x[nb * 32 ..][0..remainder];
        var amax: f32 = 0;
        for (xb) |v| {
            if (!std.math.isNan(v) and !std.math.isInf(v)) {
                amax = @max(amax, @abs(v));
            }
        }
        const d = amax / 127.0;
        const id: f32 = if (d != 0) 1.0 / d else 0;
        xs[nb] = d;
        for (0..remainder) |i| {
            const scaled = @round(xb[i] * id);
            const clamped = if (std.math.isNan(scaled) or std.math.isInf(scaled))
                0.0
            else
                std.math.clamp(scaled, -127.0, 127.0);
            xq[nb * 32 + i] = @intFromFloat(clamped);
        }
    }
}

pub fn matvecPreQuantQ8(out: []f32, w: Tensor, x: []const f32, xq: []const i8, xs: []const f32) void {
    var job = MatvecJob{
        .out = out,
        .w = w,
        .x = x,
        .xq8 = xq,
        .xs8 = xs,
        .q8gemm = getQ8Gemm(),
    };
    if (pool) |p| {
        if (w.ne1 >= 256) {
            p.run(p.ctx, &job);
            if (w.lora) |lp| lora.addLora(out, lp, x, 1);
            return;
        }
    }
    matvecWorker(&job);
    if (w.lora) |lp| lora.addLora(out, lp, x, 1);
}

pub fn matvecPreQuantQ8Seq(out: []f32, w: Tensor, x: []const f32, xq: []const i8, xs: []const f32, seq: usize) void {
    var job = MatvecJob{
        .out = out,
        .w = w,
        .x = x,
        .seq = seq,
        .xq8 = xq,
        .xs8 = xs,
        .q8gemm = getQ8Gemm(),
    };
    if (pool) |p| {
        if (w.ne1 >= 256) {
            p.run(p.ctx, &job);
            if (w.lora) |lp| lora.addLora(out, lp, x, seq);
            return;
        }
    }
    matvecWorker(&job);
    if (w.lora) |lp| lora.addLora(out, lp, x, seq);
}

pub fn matvecLocal(out: []f32, w: Tensor, x: []const f32) void {
    if (w.typ == .q8_0 and x.len <= 2048 and (x.len % 32 == 0)) {
        var l_xq: [2048]i8 align(64) = undefined;
        var l_xs: [64]f32 align(64) = undefined;
        quantizeQ8_0(x, l_xq[0..x.len], l_xs[0 .. x.len / 32]);
        const gemm = getQ8Gemm();
        gemm(w.data.ptr, w.rowBytes(), l_xq[0..x.len].ptr, l_xs[0 .. x.len / 32].ptr, out.ptr, 0, w.ne1, 1, w.ne0, w.ne1);
        if (w.lora) |lp| lora.addLora(out, lp, x, 1);
        return;
    }
    matvecRange(out, w, x, 0, w.ne1);
    if (w.lora) |lp| lora.addLora(out, lp, x, 1);
}

/// Optional GPU route (set by nv_gspboot.hybrid): returns true when it computed `out`.
pub var gpu_matvec: ?*const fn ([]f32, Tensor, []const f32) bool = null;

pub fn matvec(out: []f32, w: Tensor, x: []const f32) void {
    if (gpu_matvec) |f| if (f(out, w, x)) return;
    if (w.typ == .q8_0_rp) return matvecQ8Rp(out, w, quantizeSeqQ8(x, 1, w.ne0), 1);
    var job = MatvecJob{ .out = out, .w = w, .x = x };
    if ((w.typ == .q2_k or w.typ == .q4_k or w.typ == .q5_k or w.typ == .q6_k) and x.len <= MAX_ACT) {
        job.xq = act_buf.quantize(x);
    } else if (w.typ == .q8_0 and x.len <= MAX_ACT and (x.len % 32 == 0)) {
        quantizeQ8_0(x, act_q8_xq[0..x.len], act_q8_xs[0 .. x.len / 32]);
        job.xq8 = act_q8_xq[0..x.len];
        job.xs8 = act_q8_xs[0 .. x.len / 32];
        job.q8gemm = getQ8Gemm();
    }
    if (pool) |p| {
        if (w.ne1 >= 256) {
            p.run(p.ctx, &job);
            if (w.lora) |lp| lora.addLora(out, lp, x, 1);
            return;
        }
    }
    matvecWorker(&job);
    if (w.lora) |lp| lora.addLora(out, lp, x, 1);
}

var q8seq_xq: [SEQ_CHUNK * MAX_ACT]i8 align(64) = undefined;
var q8seq_xs: [SEQ_CHUNK * MAX_ACT / 32]f32 align(64) = undefined;
var q8seq_xu8: [SEQ_CHUNK * MAX_ACT]u8 align(64) = undefined;
pub const Q8Seq = struct { xq: []const i8, xs: []const f32, xu8: []const u8, x: []const f32 = &[_]f32{} };

/// Quantize `seq` activation vectors (each `in` long, in % 32 == 0) to Q8_0 int8 + per-32 scale,
/// on the pool when present. The result lives in one shared buffer until the next call, so
/// several matvecs over the same input (Q/K/V, gate/up) can reuse it.
pub fn quantizeSeqQ8(x: []const f32, seq: usize, in: usize) Q8Seq {
    const nb = in / 32;
    if (pool) |p| {
        var c = QuantCtx{ .x = x[0 .. seq * in], .xq = q8seq_xq[0 .. seq * in], .xs = q8seq_xs[0 .. seq * nb], .seq = seq, .in = in, .xu8 = q8seq_xu8[0 .. seq * in] };
        var qjob = MatvecJob{ .out = &[_]f32{}, .w = .{ .typ = .f32, .ne0 = 0, .ne1 = 0, .data = &[_]u8{} }, .x = &[_]f32{}, .quant = &c };
        p.run(p.ctx, &qjob);
    } else for (0..seq) |t| {
        quantizeQ8_0(x[t * in ..][0..in], q8seq_xq[t * in ..][0..in], q8seq_xs[t * nb ..][0..nb]);
        for (q8seq_xq[t * in ..][0..in], q8seq_xu8[t * in ..][0..in]) |q, *u| u.* = @as(u8, @bitCast(q)) ^ 0x80;
    }
    return .{ .xq = q8seq_xq[0 .. seq * in], .xs = q8seq_xs[0 .. seq * nb], .xu8 = q8seq_xu8[0 .. seq * in], .x = x[0 .. seq * in] };
}

var g_q8rp_gemm: ?simd_lab.Q8RpGemmFn = null;

/// out (seq x w.ne1) = repacked-Q8_0 w x pre-quantized activations, rows split across the pool.
pub fn matvecQ8Rp(out: []f32, w: Tensor, q: Q8Seq, seq: usize) void {
    if (g_q8rp_gemm == null) g_q8rp_gemm = simd_lab.bestQ8RpGemm();
    var job = MatvecJob{ .out = out, .w = w, .x = &[_]f32{}, .seq = seq, .xs8 = q.xs, .xu8 = q.xu8 };
    if (pool) |p| if (w.ne1 >= 256) {
        p.run(p.ctx, &job);
        if (w.lora) |lp| if (q.x.len >= seq * lp.in) lora.addLora(out, lp, q.x, seq);
        return;
    };
    matvecWorker(&job);
    if (w.lora) |lp| if (q.x.len >= seq * lp.in) lora.addLora(out, lp, q.x, seq);
}

pub fn matvecSeq(out: []f32, w: Tensor, x: []const f32, seq: usize) void {
    if (seq <= 1) return matvec(out, w, x);
    const in = w.ne0;
    if (w.typ == .q8_0 and seq <= SEQ_CHUNK and in <= MAX_ACT and in % 32 == 0) {
        const q = quantizeSeqQ8(x, seq, in);
        return matvecPreQuantQ8Seq(out, w, x, q.xq, q.xs, seq);
    }
    // ponytail: q8_0_rp takes one chunk (<= SEQ_CHUNK tokens) per call; forwardSeqBidir chunks.
    if (w.typ == .q8_0_rp) return matvecQ8Rp(out, w, quantizeSeqQ8(x, seq, in), seq);
    var job = MatvecJob{ .out = out, .w = w, .x = x, .seq = seq };
    if ((w.typ == .q2_k or w.typ == .q4_k or w.typ == .q5_k or w.typ == .q6_k) and in <= MAX_ACT and seq <= SEQ_CHUNK) {
        for (0..seq) |t| {
            act_slice[t] = act_bufs[t].quantize(x[t * in .. (t + 1) * in]);
        }
        job.xqs = act_slice[0..seq];
    }
    if (pool) |p| {
        if (w.ne1 >= 256) {
            p.run(p.ctx, &job);
            if (w.lora) |lp| lora.addLora(out, lp, x, seq);
            return;
        }
    }
    matvecWorker(&job);
    if (w.lora) |lp| lora.addLora(out, lp, x, seq);
}

var verify_x_buf: [4 * 4096]f32 align(64) = undefined;
var verify_out_single: [4 * 18944]f32 align(64) = undefined;
var verify_out_seq: [4 * 18944]f32 align(64) = undefined;

pub fn verifyMatvecSeq(w: Tensor) struct { max_diff: f32, single_ms: u64, seq_ms: u64, match: bool } {
    const in = w.ne0;
    const rows = w.ne1;
    if (in > 4096 or rows > 18944) return .{ .max_diff = 0, .single_ms = 0, .seq_ms = 0, .match = false };

    var seed: u64 = 0x12345678;
    for (verify_x_buf[0 .. 4 * in]) |*val| {
        seed = seed *% 6364136223846793005 +% 1442695040888963407;
        val.* = @as(f32, @floatFromInt(@as(i32, @truncate(@as(i64, @bitCast(seed >> 32)))))) / 2147483648.0;
    }

    const t0 = cpuid.CpuFeatures.getMonotonicMs();
    for (0..4) |t| {
        matvec(verify_out_single[t * rows .. (t + 1) * rows], w, verify_x_buf[t * in .. (t + 1) * in]);
    }
    const single_ms = cpuid.CpuFeatures.getMonotonicMs() -% t0;

    const t1 = cpuid.CpuFeatures.getMonotonicMs();
    matvecSeq(verify_out_seq[0 .. 4 * rows], w, verify_x_buf[0 .. 4 * in], 4);
    const seq_ms = cpuid.CpuFeatures.getMonotonicMs() -% t1;

    var max_d: f32 = 0;
    for (0..4 * rows) |i| {
        const d = @abs(verify_out_single[i] - verify_out_seq[i]);
        if (d > max_d) max_d = d;
    }
    return .{
        .max_diff = max_d,
        .single_ms = single_ms,
        .seq_ms = seq_ms,
        .match = (max_d < 1e-4),
    };
}

/// Dequantizes one row into f32 (embedding lookup). Uses the dot kernels against unit
/// vectors would be slow, so each type is decoded directly.
pub fn dequantRow(t: Tensor, r: usize, out: []f32) void {
    const row = t.row(r);
    switch (t.typ) {
        .f32 => for (out, 0..) |*o, i| {
            o.* = @bitCast(std.mem.readInt(u32, row[i * 4 ..][0..4], .little));
        },
        .f16 => for (out, 0..) |*o, i| {
            o.* = f16to32(row[i * 2 ..][0..2]);
        },
        .bf16, .bf16_ggml => for (out, 0..) |*o, i| {
            const u = @as(u32, std.mem.readInt(u16, row[i * 2 ..][0..2], .little)) << 16;
            o.* = @bitCast(u);
        },
        .nvfp4 => for (0..out.len / 64) |b| {
            const blk = row[b * 36 ..][0..36];
            const qs = blk[4..36];
            for (0..4) |s| {
                const d = ue4m3ToF32(blk[s]);
                const ob = out[b * 64 + s * 16 ..][0..16];
                for (0..8) |j| {
                    const byte = qs[s * 8 + j];
                    ob[j] = kvalues_mxfp4[byte & 0x0F] * d;
                    ob[j + 8] = kvalues_mxfp4[byte >> 4] * d;
                }
            }
        },
        .q8_0 => for (0..out.len / 32) |b| {
            const blk = row[b * 34 ..];
            const d = f16to32(blk[0..2]);
            for (0..32) |l| out[b * 32 + l] = d * @as(f32, @floatFromInt(@as(i8, @bitCast(blk[2 + l]))));
        },
        .q5_0 => for (0..out.len / 32) |b| {
            const blk = row[b * 22 ..];
            const d = f16to32(blk[0..2]);
            const dv: V16 = @splat(d);
            const qh = std.mem.readInt(u32, blk[2..6], .little);
            const qh0 = @as(u16, @truncate(qh));
            const qh1 = @as(u16, @truncate(qh >> 16));

            const raw: @Vector(16, u8) = blk[6..22].*;
            const lo: @Vector(16, u8) = raw & @as(@Vector(16, u8), @splat(0x0F));
            const hi: @Vector(16, u8) = raw >> @as(@Vector(16, u3), @splat(4));

            const bits0: @Vector(16, u16) = (@as(@Vector(16, u16), @splat(qh0)) >> bit_indices_16) & @as(@Vector(16, u16), @splat(1));
            const bits1: @Vector(16, u16) = (@as(@Vector(16, u16), @splat(qh1)) >> bit_indices_16) & @as(@Vector(16, u16), @splat(1));
            const h0: @Vector(16, u8) = @truncate(bits0);
            const h1: @Vector(16, u8) = @truncate(bits1);

            const val0 = lo | (h0 << @as(@Vector(16, u3), @splat(4)));
            const val1 = hi | (h1 << @as(@Vector(16, u3), @splat(4)));

            const q0: @Vector(16, i8) = @bitCast(val0 -% @as(@Vector(16, u8), @splat(16)));
            const q1: @Vector(16, i8) = @bitCast(val1 -% @as(@Vector(16, u8), @splat(16)));

            out[b * 32 ..][0..16].* = @as(V16, @floatFromInt(q0)) * dv;
            out[b * 32 + 16 ..][0..16].* = @as(V16, @floatFromInt(q1)) * dv;
        },
        .q4_0 => for (0..out.len / 32) |b| {
            const blk = row[b * 18 ..];
            const d = f16to32(blk[0..2]);
            const dv: V16 = @splat(d);
            const raw: @Vector(16, u8) = blk[2..18].*;
            const lo: @Vector(16, u8) = raw & @as(@Vector(16, u8), @splat(0x0F));
            const hi: @Vector(16, u8) = raw >> @as(@Vector(16, u3), @splat(4));
            const q0: @Vector(16, i8) = @bitCast(lo -% @as(@Vector(16, u8), @splat(8)));
            const q1: @Vector(16, i8) = @bitCast(hi -% @as(@Vector(16, u8), @splat(8)));
            out[b * 32 ..][0..16].* = @as(V16, @floatFromInt(q0)) * dv;
            out[b * 32 + 16 ..][0..16].* = @as(V16, @floatFromInt(q1)) * dv;
        },
        .q4_1 => for (0..out.len / 32) |b| {
            const blk = row[b * 20 ..];
            const d = f16to32(blk[0..2]);
            const m = f16to32(blk[2..4]);
            for (0..16) |j| {
                const q = blk[4 + j];
                out[b * 32 + j] = @as(f32, @floatFromInt(q & 0x0F)) * d + m;
                out[b * 32 + 16 + j] = @as(f32, @floatFromInt(q >> 4)) * d + m;
            }
        },
        .q2_k => for (0..out.len / QK_K) |b| {
            const blk = row[b * 84 ..][0..84];
            const d = f16to32(blk[80..82]);
            const dmin = f16to32(blk[82..84]);
            for (0..2) |half| {
                const q = blk[16 + half * 32 ..][0..32];
                const is_base = half * 8;
                for (0..4) |j| {
                    const shift: u3 = @intCast(j * 2);
                    const sc0 = blk[is_base + j * 2] & 0x0F;
                    const m0 = blk[is_base + j * 2] >> 4;
                    const sc1 = blk[is_base + j * 2 + 1] & 0x0F;
                    const m1 = blk[is_base + j * 2 + 1] >> 4;
                    const dl0 = d * @as(f32, @floatFromInt(sc0));
                    const ml0 = dmin * @as(f32, @floatFromInt(m0));
                    const dl1 = d * @as(f32, @floatFromInt(sc1));
                    const ml1 = dmin * @as(f32, @floatFromInt(m1));
                    const base = b * QK_K + half * 128 + j * 32;
                    for (0..16) |l| {
                        out[base + l] = dl0 * @as(f32, @floatFromInt((q[l] >> shift) & 3)) - ml0;
                        out[base + 16 + l] = dl1 * @as(f32, @floatFromInt((q[16 + l] >> shift) & 3)) - ml1;
                    }
                }
            }
        },
        .q4_k => for (0..out.len / QK_K) |b| {
            const blk = row[b * 144 ..][0..144];
            const d = f16to32(blk[0..2]);
            const dmin = f16to32(blk[2..4]);
            for (0..4) |j| {
                const s0 = scaleMinK4(2 * j, blk[4..16]);
                const s1 = scaleMinK4(2 * j + 1, blk[4..16]);
                for (0..32) |l| {
                    const q = blk[16 + j * 32 + l];
                    out[b * QK_K + j * 64 + l] = d * @as(f32, @floatFromInt(s0.sc)) * @as(f32, @floatFromInt(q & 0xF)) - dmin * @as(f32, @floatFromInt(s0.m));
                    out[b * QK_K + j * 64 + 32 + l] = d * @as(f32, @floatFromInt(s1.sc)) * @as(f32, @floatFromInt(q >> 4)) - dmin * @as(f32, @floatFromInt(s1.m));
                }
            }
        },
        .q5_k => for (0..out.len / QK_K) |b| {
            const blk = row[b * 176 ..][0..176];
            const d = f16to32(blk[0..2]);
            const dmin = f16to32(blk[2..4]);
            const scales = blk[4..16];
            const qh = blk[16..48];
            const qs = blk[48..176];
            var mask1: u8 = 1;
            var mask2: u8 = 2;
            for (0..4) |j| {
                const s0 = scaleMinK4(2 * j, scales);
                const s1 = scaleMinK4(2 * j + 1, scales);
                const d1 = d * @as(f32, @floatFromInt(s0.sc));
                const m1 = dmin * @as(f32, @floatFromInt(s0.m));
                const d2 = d * @as(f32, @floatFromInt(s1.sc));
                const m2 = dmin * @as(f32, @floatFromInt(s1.m));
                const ql = qs[j * 32 ..][0..32];
                for (0..32) |l| {
                    const b1: f32 = if ((qh[l] & mask1) != 0) 16.0 else 0.0;
                    const b2: f32 = if ((qh[l] & mask2) != 0) 16.0 else 0.0;
                    out[b * QK_K + j * 64 + l] = d1 * (@as(f32, @floatFromInt(ql[l] & 0xF)) + b1) - m1;
                    out[b * QK_K + j * 64 + 32 + l] = d2 * (@as(f32, @floatFromInt(ql[l] >> 4)) + b2) - m2;
                }
                mask1 <<= 2;
                mask2 <<= 2;
            }
        },
        .q6_k => for (0..out.len / QK_K) |b| {
            const blk = row[b * 210 ..][0..210];
            const d = f16to32(blk[208..210]);
            for (0..2) |n| {
                const ql = blk[n * 64 ..];
                const qh = blk[128 + n * 32 ..];
                const sc = blk[192 + n * 8 ..];
                for (0..32) |l| {
                    const is = l / 16;
                    const q1 = @as(i32, (ql[l] & 0xF) | (((qh[l] >> 0) & 3) << 4)) - 32;
                    const q2 = @as(i32, (ql[l + 32] & 0xF) | (((qh[l] >> 2) & 3) << 4)) - 32;
                    const q3 = @as(i32, (ql[l] >> 4) | (((qh[l] >> 4) & 3) << 4)) - 32;
                    const q4 = @as(i32, (ql[l + 32] >> 4) | (((qh[l] >> 6) & 3) << 4)) - 32;
                    const base = b * QK_K + n * 128;
                    out[base + l] = d * @as(f32, @floatFromInt(@as(i8, @bitCast(sc[is])))) * @as(f32, @floatFromInt(q1));
                    out[base + l + 32] = d * @as(f32, @floatFromInt(@as(i8, @bitCast(sc[is + 2])))) * @as(f32, @floatFromInt(q2));
                    out[base + l + 64] = d * @as(f32, @floatFromInt(@as(i8, @bitCast(sc[is + 4])))) * @as(f32, @floatFromInt(q3));
                    out[base + l + 96] = d * @as(f32, @floatFromInt(@as(i8, @bitCast(sc[is + 6])))) * @as(f32, @floatFromInt(q4));
                }
            }
        },
        .q8_0_rp, _ => @memset(out, 0),
    }
}

// ============================================================================
// Model
// ============================================================================

pub const Config = struct {
    n_layer: usize,
    d_model: usize,
    n_head: usize,
    n_kv_head: usize,
    head_dim: usize,
    d_ff: usize,
    vocab: usize,
    ctx: usize,
    rope_base: f32,
    rms_eps: f32,
    rope_neox: bool, // Qwen2: rotate (i, i+d/2); Llama: rotate adjacent pairs
    causal: bool = true, // false: LLaDA bidirectional attention (forwardSeqBidir)

    // Spark-X (spark2_5) hybrid attention + headwise gating
    is_spark: bool = false,
    sliding_window: usize = 512,
    rope_base_swa: f32 = 10000.0,
    swa_pattern: usize = 4, // LFM3: every Nth model layer is a sliding window layer

    // ShortConv kernel length per channel (LFM2: 3 taps, LFM3: 7 taps). The loader
    // takes it from the shortconv.conv.weight tensor shape.
    conv_taps: usize = 3,

    // Qwen 3.5 / 3.8 Gated DeltaNet + Hybrid Attention
    is_qwen35: bool = false,
    // Plain Qwen3 attention (no fused q/gate: attn_q carries n_head*head_dim rows,
    // q_norm/k_norm before RoPE, full-dim rotation)
    is_qwen3: bool = false,
    is_lfm: bool = false,
    full_attn_interval: usize = 4,
    d_inner: usize = 6144,
    d_conv: usize = 4,
    d_state: usize = 128,
    n_ssm_heads: usize = 48,
    n_ssm_groups: usize = 16,
    rope_dim_count: usize = 64,

    // Liquid LFM2 MoE (e.g. LFM2-8B-A1B: 32 experts, top-4 routing, moe_d_ff=1792)
    n_experts: usize = 0,
    n_experts_used: usize = 0,
    moe_d_ff: usize = 0,

    pub fn kvDim(self: Config) usize {
        return self.n_kv_head * self.head_dim;
    }
};

pub fn subTensor(t: Tensor, idx: usize, rows: usize) Tensor {
    const span = if (t.typ == .q8_0_rp) (rows / 16) * (t.ne0 / 32) * lab.Q8RP_REC else rows * t.rowBytes();
    return .{ .typ = t.typ, .ne0 = t.ne0, .ne1 = rows, .data = t.data[idx * span ..][0..span] };
}

pub const Layer = struct {
    attn_norm: Tensor,
    wq: Tensor,
    wk: Tensor,
    wv: Tensor,
    bq: ?Tensor,
    bk: ?Tensor,
    bv: ?Tensor,
    wo: Tensor,
    ffn_norm: Tensor,
    w_gate: Tensor,
    w_up: Tensor,
    w_down: Tensor,

    // SSM / Gated DeltaNet tensors (for Qwen 3.5 / 3.8)
    ssm_conv1d: ?Tensor = null,
    ssm_a: ?Tensor = null,
    ssm_alpha: ?Tensor = null,
    ssm_beta: ?Tensor = null,
    ssm_dt_bias: ?Tensor = null,
    ssm_norm: ?Tensor = null,
    ssm_out: ?Tensor = null,
    attn_gate: ?Tensor = null,

    // Q/K norms (for Full Attention layers)
    q_norm: ?Tensor = null,
    k_norm: ?Tensor = null,

    // Sandwich norms (LFM3): applied after the attention/conv block and after the FFN
    post_attn_norm: ?Tensor = null,
    post_ffw_norm: ?Tensor = null,

    // Rotary pairs to rotate (0: every pair of the head dim). LFM3 full attention
    // layers rotate only the first half of the pairs (partial RoPE factor 0.5).
    rope_pairs: usize = 0,

    // ShortConv (for Liquid LFM2 / Reese)
    shortconv_in: ?Tensor = null,
    shortconv_conv: ?Tensor = null,
    shortconv_out: ?Tensor = null,
    is_shortconv: bool = false,

    // Sparse MoE (for Liquid LFM2-8B-A1B: layers 2..23)
    ffn_gate_inp: ?Tensor = null,
    exp_probs_b: ?Tensor = null,
    ffn_gate_exps: ?Tensor = null,
    ffn_up_exps: ?Tensor = null,
    ffn_down_exps: ?Tensor = null,
    is_moe: bool = false,

    is_ssm: bool = false,
    is_swa: bool = false,
    ssm_idx: usize = 0,
    attn_idx: usize = 0,
};

pub const MAX_LAYERS = 128;

/// GGUF tensor source for bindLayersByName.
const GgufSrc = struct {
    g: *const Gguf,
    fn opt(self: GgufSrc, name: []const u8) !?Tensor {
        return self.g.tensorOpt(name);
    }
    fn req(self: GgufSrc, name: []const u8) !Tensor {
        return self.g.tensor(name);
    }
};

/// Binds layers by tensor name: ShortConv, attention (q/k norm, gate), dense or MoE FFN,
/// LFM3 sandwich norms and SWA. Shared by initFromKsf and the LFM branch of the GGUF
/// loader, so both build the same layers for the same weights. `src` has
/// `opt(name) !?Tensor` and `req(name) !Tensor`.
fn bindLayersByName(alloc: std.mem.Allocator, cfg: Config, is_lfm3: bool, src: anytype) ![]Layer {
    const n_head = cfg.n_head;
    const layers = try alloc.alloc(Layer, cfg.n_layer);
    var buf: [96]u8 = undefined;
    var attn_counter: usize = 0;
    for (layers, 0..) |*l, i| {
        const n = struct {
            fn f(b: []u8, li: usize, s: []const u8) []const u8 {
                return std.fmt.bufPrint(b, "blk.{d}.{s}", .{ li, s }) catch unreachable;
            }
        }.f;

        const attn_norm = try src.req(n(&buf, i, "attn_norm.weight"));
        // LFM3 uses a sandwich norm: ffn_norm feeds the FFN and post_attention_norm
        // follows the attention block. Older KSF files carry only one of the two.
        const post_attn_norm = try src.opt(n(&buf, i, "post_attention_norm.weight"));
        // LFM2 keeps its old priority (post_attention_norm, else ffn_norm); only LFM3 splits them.
        const ffn_norm = if (is_lfm3)
            (try src.opt(n(&buf, i, "ffn_norm.weight"))) orelse
                (try src.req(n(&buf, i, "post_attention_norm.weight")))
        else
            (try src.opt(n(&buf, i, "post_attention_norm.weight"))) orelse
                (try src.req(n(&buf, i, "ffn_norm.weight")));

        const ffn_gate_inp = try src.opt(n(&buf, i, "ffn_gate_inp.weight"));
        const exp_probs_b = try src.opt(n(&buf, i, "exp_probs_b.bias"));
        const ffn_gate_exps = try src.opt(n(&buf, i, "ffn_gate_exps.weight"));
        const ffn_up_exps = try src.opt(n(&buf, i, "ffn_up_exps.weight"));
        const ffn_down_exps = try src.opt(n(&buf, i, "ffn_down_exps.weight"));
        const is_moe = ffn_gate_inp != null and ffn_gate_exps != null and ffn_up_exps != null and ffn_down_exps != null;

        const w_gate = if (is_moe) ffn_gate_exps.? else try src.req(n(&buf, i, "ffn_gate.weight"));
        const w_up = if (is_moe) ffn_up_exps.? else try src.req(n(&buf, i, "ffn_up.weight"));
        const w_down = if (is_moe) ffn_down_exps.? else try src.req(n(&buf, i, "ffn_down.weight"));

        const sc_in = try src.opt(n(&buf, i, "shortconv.in_proj.weight"));
        const sc_conv = try src.opt(n(&buf, i, "shortconv.conv.weight"));
        const sc_out = try src.opt(n(&buf, i, "shortconv.out_proj.weight"));
        const is_sc = sc_in != null and sc_conv != null and sc_out != null;

        // ShortConv layers have no attention weights (placeholders, never used); attention layers must have all four,
        // or the wrong-shaped placeholder would be multiplied into the q buffer.
        const wq = if (is_sc) (try src.opt(n(&buf, i, "attn_q.weight")) orelse w_gate) else try src.req(n(&buf, i, "attn_q.weight"));
        const wk = if (is_sc) (try src.opt(n(&buf, i, "attn_k.weight")) orelse wq) else try src.req(n(&buf, i, "attn_k.weight"));
        const wv = if (is_sc) (try src.opt(n(&buf, i, "attn_v.weight")) orelse wq) else try src.req(n(&buf, i, "attn_v.weight"));
        const wo = if (is_sc) (try src.opt(n(&buf, i, "attn_output.weight")) orelse w_down) else try src.req(n(&buf, i, "attn_output.weight"));

        const q_norm = try src.opt(n(&buf, i, "attn_q_norm.weight"));
        const k_norm = try src.opt(n(&buf, i, "attn_k_norm.weight"));
        const attn_gate = try src.opt(n(&buf, i, "attn_gate.weight"));
        // The forward paths keep the per-head gate values in a [64]f32 stack buffer.
        if (attn_gate != null and n_head > 64) return error.UnsupportedModel;
        const post_ffw_norm = try src.opt(n(&buf, i, "post_ffw_norm.weight"));

        const curr_attn_idx = if (!is_sc) blk: {
            const idx = attn_counter;
            attn_counter += 1;
            break :blk idx;
        } else 0;

        // LFM3 marks every cfg.swa_pattern-th model layer as a sliding window layer.
        const layer_swa = is_lfm3 and !is_sc and (i % cfg.swa_pattern == 0);

        l.* = .{
            .attn_norm = attn_norm,
            .wq = wq,
            .wk = wk,
            .wv = wv,
            .bq = try src.opt(n(&buf, i, "attn_q.bias")),
            .bk = try src.opt(n(&buf, i, "attn_k.bias")),
            .bv = try src.opt(n(&buf, i, "attn_v.bias")),
            .wo = wo,
            .ffn_norm = ffn_norm,
            .w_gate = w_gate,
            .w_up = w_up,
            .w_down = w_down,
            .q_norm = q_norm,
            .k_norm = k_norm,
            .post_attn_norm = post_attn_norm,
            .post_ffw_norm = post_ffw_norm,
            .attn_gate = attn_gate,
            // LFM3 marks every fourth model layer as a sliding window layer.
            .is_swa = layer_swa,
            // LFM3 full attention layers keep the frequency progression of the full
            // head dim and rotate only the first half of the rotary pairs.
            .rope_pairs = if (is_lfm3 and !is_sc and !layer_swa) cfg.head_dim / 4 else 0,
            .shortconv_in = sc_in,
            .shortconv_conv = sc_conv,
            .shortconv_out = sc_out,
            .is_shortconv = is_sc,
            .ffn_gate_inp = ffn_gate_inp,
            .exp_probs_b = exp_probs_b,
            .ffn_gate_exps = ffn_gate_exps,
            .ffn_up_exps = ffn_up_exps,
            .ffn_down_exps = ffn_down_exps,
            .is_moe = is_moe,
            .is_ssm = false,
            .attn_idx = curr_attn_idx,
        };
    }
    return layers;
}

pub const Model = struct {
    gguf: ?Gguf = null,
    cfg: Config,
    arch: []const u8,
    name: []const u8,
    tok_embd: Tensor,
    token_embd_norm: ?Tensor = null,
    output_norm: Tensor,
    output: Tensor, // == tok_embd when the embeddings are tied
    layers: []Layer,
    tokenizer: bpe.Tokenizer,
    pager: ?*layer_pager.LayerWeightPager = null,

    /// Indexes a GGUF blob. `max_ctx` caps the context (and so the KV cache) below the
    /// model's trained length.
    pub fn init(alloc: std.mem.Allocator, blob: []const u8, max_ctx: usize) !Model {
        const g = try Gguf.parse(alloc, blob);
        const arch = g.getString("general.architecture") orelse return error.GgufMissingKey;
        const is_spark = std.mem.eql(u8, arch, "spark2_5");
        const is_qwen3 = std.mem.eql(u8, arch, "qwen3");
        const is_qwen35 = std.mem.eql(u8, arch, "qwen35") or std.mem.eql(u8, arch, "qwen3.8");
        const is_qwen2 = is_qwen3 or is_qwen35 or std.mem.eql(u8, arch, "qwen2") or std.mem.eql(u8, arch, "qwen2.5");
        const is_llada = std.mem.eql(u8, arch, "llada");
        const is_lfm3 = std.mem.eql(u8, arch, "lfm3");
        // Exact names: a substring test let any "*lfm*" architecture through to the LFM binder.
        const is_lfm = is_lfm3 or std.mem.eql(u8, arch, "lfm2") or std.mem.eql(u8, arch, "lfm2moe");
        if (!is_qwen2 and !std.mem.eql(u8, arch, "llama") and !std.mem.eql(u8, arch, "mistral") and !is_spark and !is_llada and !is_lfm) return error.UnsupportedArchitecture;

        const n_layer_total: usize = @intCast(g.archInt(arch, "block_count") orelse return error.GgufMissingKey);
        const nextn: usize = if (g.archInt(arch, "nextn_predict_layers")) |v| @intCast(v) else 0;
        const n_layer = if (n_layer_total > nextn) n_layer_total - nextn else n_layer_total;
        const d_model: usize = @intCast(g.archInt(arch, "embedding_length") orelse return error.GgufMissingKey);
        const n_head: usize = @intCast(g.archIntMax(arch, "attention.head_count") orelse return error.GgufMissingKey);
        const n_kv: usize = @intCast(g.archIntMax(arch, "attention.head_count_kv") orelse @as(i64, @intCast(n_head)));
        const d_ff: usize = @intCast(g.archInt(arch, "feed_forward_length") orelse return error.GgufMissingKey);
        const train_ctx: usize = @intCast(g.archInt(arch, "context_length") orelse 2048);
        if (n_layer > MAX_LAYERS or n_head == 0 or n_kv == 0 or n_head % n_kv != 0) return error.TensorShapeMismatch;

        const tok_embd = try g.tensor("token_embd.weight");
        // LFM: MoE shape and ShortConv kernel length come from the tensor shapes, as in initFromKsf.
        var n_experts: usize = 0;
        var moe_d_ff: usize = 0;
        var conv_taps: usize = 3;
        if (is_lfm) {
            var it = g.tensors.iterator();
            while (it.next()) |e| {
                const d = e.value_ptr.*;
                if (n_experts == 0 and d.n_dims >= 3 and std.mem.endsWith(u8, e.key_ptr.*, ".ffn_gate_exps.weight")) {
                    moe_d_ff = @intCast(d.ne[1]);
                    n_experts = @intCast(d.ne[2]);
                } else if (std.mem.endsWith(u8, e.key_ptr.*, ".shortconv.conv.weight") and d.ne[0] > 1) {
                    conv_taps = @intCast(d.ne[0]);
                }
            }
        }
        const cfg = Config{
            .n_layer = n_layer,
            .d_model = d_model,
            .n_head = n_head,
            .n_kv_head = n_kv,
            .head_dim = if ((is_qwen35 or is_qwen3 or is_spark or is_lfm) and (g.archInt(arch, "attention.key_length") orelse 0) > 0)
                @intCast(g.archInt(arch, "attention.key_length").?)
            else
                d_model / n_head,
            .d_ff = @max(d_ff, moe_d_ff),
            .vocab = tok_embd.ne1,
            .ctx = @min(train_ctx, max_ctx),
            .rope_base = @floatCast(g.archFloat(arch, "rope.freq_base") orelse @as(f64, if (is_lfm) 1000000.0 else 10000.0)),
            .rms_eps = @floatCast(g.archFloat(arch, "attention.layer_norm_rms_epsilon") orelse @as(f64, if (is_lfm) 1e-5 else 1e-6)),
            .rope_neox = is_qwen2 or is_spark or is_lfm,
            .causal = !is_llada,
            .is_lfm = is_lfm,
            .n_experts = n_experts,
            .n_experts_used = if (n_experts == 0) 0 else if (g.archInt(arch, "expert_used_count")) |v| (if (v > 0) @intCast(v) else 4) else 4,
            .moe_d_ff = moe_d_ff,
            .conv_taps = conv_taps,

            .is_spark = is_spark,
            .sliding_window = if ((is_spark or is_lfm3) and g.archInt(arch, "attention.sliding_window") != null)
                @intCast(@max(g.archInt(arch, "attention.sliding_window").?, 0))
            else if (is_lfm3)
                256
            else
                512,
            .swa_pattern = if (is_lfm3 and g.archInt(arch, "attention.sliding_window_pattern") != null)
                @intCast(@max(g.archInt(arch, "attention.sliding_window_pattern").?, 0))
            else
                4,
            .rope_base_swa = if ((is_spark or is_lfm3) and g.archFloat(arch, "rope.freq_base_swa") != null)
                @floatCast(g.archFloat(arch, "rope.freq_base_swa").?)
            else
                10000.0,

            .is_qwen35 = is_qwen35,
            .is_qwen3 = is_qwen3,
            .full_attn_interval = if (g.archInt(arch, "full_attention_interval")) |v| @intCast(v) else 4,
            .d_inner = if (g.archInt(arch, "ssm.inner_size")) |v| @intCast(v) else 6144,
            .d_conv = if (g.archInt(arch, "ssm.conv_kernel")) |v| @intCast(v) else 4,
            .d_state = if (g.archInt(arch, "ssm.state_size")) |v| @intCast(v) else 128,
            .n_ssm_heads = if (g.archInt(arch, "ssm.time_step_rank")) |v| @intCast(v) else 48,
            .n_ssm_groups = if (g.archInt(arch, "ssm.group_count")) |v| @intCast(v) else 16,
            // Qwen 3.5 only; LFM keeps the default so GGUF and KSF configs match.
            .rope_dim_count = if (!is_lfm) if (g.archInt(arch, "rope.dimension_count")) |v| @intCast(v) else 64 else 64,
        };
        if (tok_embd.ne0 != d_model) return error.TensorShapeMismatch;
        // Same checks as initFromKsf: a zero window or pattern divides by zero / empties attention in the forward pass.
        if (is_lfm3 and (cfg.sliding_window == 0 or cfg.swa_pattern == 0 or !(cfg.rope_base_swa > 0))) return error.TensorShapeMismatch;
        if (is_lfm and (!(cfg.rope_base > 0) or !(cfg.rms_eps > 0) or cfg.head_dim == 0)) return error.TensorShapeMismatch;

        const layers = if (is_lfm)
            try bindLayersByName(alloc, cfg, is_lfm3, GgufSrc{ .g = &g })
        else
            try alloc.alloc(Layer, n_layer);
        var buf: [96]u8 = undefined;
        var ssm_counter: usize = 0;
        var attn_counter: usize = 0;

        // LFM layers were bound above; the loop below handles the other architectures.
        for (layers[0..if (is_lfm) 0 else n_layer], 0..) |*l, i| {
            const n = struct {
                fn f(b: []u8, li: usize, s: []const u8) []const u8 {
                    return std.fmt.bufPrint(b, "blk.{d}.{s}", .{ li, s }) catch unreachable;
                }
            }.f;
            const attn_norm = try g.tensor(n(&buf, i, "attn_norm.weight"));
            const ffn_norm = (try g.tensorOpt(n(&buf, i, "post_attention_norm.weight"))) orelse (try g.tensor(n(&buf, i, "ffn_norm.weight")));

            var w_gate: Tensor = undefined;
            var w_up: Tensor = undefined;
            const gu_name = n(&buf, i, "ffn_gate_up.weight");
            if (g.tensors.contains(gu_name)) {
                const wgu = try g.tensor(gu_name);
                if (wgu.ne1 != 2 * d_ff) return error.TensorShapeMismatch;
                const r_bytes = wgu.rowBytes();
                w_gate = .{ .typ = wgu.typ, .ne0 = wgu.ne0, .ne1 = d_ff, .data = wgu.data[0 .. d_ff * r_bytes] };
                w_up = .{ .typ = wgu.typ, .ne0 = wgu.ne0, .ne1 = d_ff, .data = wgu.data[d_ff * r_bytes .. 2 * d_ff * r_bytes] };
            } else {
                w_gate = try g.tensor(n(&buf, i, "ffn_gate.weight"));
                w_up = try g.tensor(n(&buf, i, "ffn_up.weight"));
            }
            const w_down = try g.tensor(n(&buf, i, "ffn_down.weight"));

            if (is_spark) {
                // Spark-X (spark2_5) Layer: packed attn_qkv, attn_gate, wo, ffn_gate, ffn_up, ffn_down
                const wqkv = try g.tensor(n(&buf, i, "attn_qkv.weight"));
                const q_dim = n_head * cfg.head_dim;
                const kv_dim = n_kv * cfg.head_dim;
                const total_dim = q_dim + 2 * kv_dim;
                if (wqkv.ne1 != total_dim) return error.TensorShapeMismatch;
                const r_bytes = wqkv.rowBytes();
                const wq = Tensor{ .typ = wqkv.typ, .ne0 = wqkv.ne0, .ne1 = q_dim, .data = wqkv.data[0 .. q_dim * r_bytes] };
                const wk = Tensor{ .typ = wqkv.typ, .ne0 = wqkv.ne0, .ne1 = kv_dim, .data = wqkv.data[q_dim * r_bytes .. (q_dim + kv_dim) * r_bytes] };
                const wv = Tensor{ .typ = wqkv.typ, .ne0 = wqkv.ne0, .ne1 = kv_dim, .data = wqkv.data[(q_dim + kv_dim) * r_bytes .. total_dim * r_bytes] };
                const attn_gate = try g.tensor(n(&buf, i, "attn_gate.weight"));
                const wo = try g.tensor(n(&buf, i, "attn_output.weight"));

                // Spark-X hybrid pattern: 3 SWA layers (0, 1, 2) followed by 1 Full Attention layer (3)
                const is_swa = (i % 4 != 3);

                l.* = .{
                    .attn_norm = attn_norm,
                    .wq = wq,
                    .wk = wk,
                    .wv = wv,
                    .bq = null,
                    .bk = null,
                    .bv = null,
                    .wo = wo,
                    .ffn_norm = ffn_norm,
                    .w_gate = w_gate,
                    .w_up = w_up,
                    .w_down = w_down,
                    .attn_gate = attn_gate,
                    .is_swa = is_swa,
                    .is_ssm = false,
                    .attn_idx = attn_counter,
                };
                attn_counter += 1;
            } else if (is_qwen35 and g.tensors.contains(n(&buf, i, "ssm_a"))) {
                // SSM Layer
                const wqkv = try g.tensor(n(&buf, i, "attn_qkv.weight"));
                const attn_gate = try g.tensor(n(&buf, i, "attn_gate.weight"));
                const ssm_conv1d = try g.tensor(n(&buf, i, "ssm_conv1d.weight"));
                const ssm_alpha = try g.tensor(n(&buf, i, "ssm_alpha.weight"));
                const ssm_beta = try g.tensor(n(&buf, i, "ssm_beta.weight"));
                const ssm_dt_bias = try g.tensor(n(&buf, i, "ssm_dt.bias"));
                const ssm_a = try g.tensor(n(&buf, i, "ssm_a"));
                const ssm_norm = try g.tensor(n(&buf, i, "ssm_norm.weight"));
                const ssm_out = try g.tensor(n(&buf, i, "ssm_out.weight"));

                l.* = .{
                    .attn_norm = attn_norm,
                    .wq = wqkv,
                    .wk = undefined,
                    .wv = undefined,
                    .bq = null,
                    .bk = null,
                    .bv = null,
                    .wo = ssm_out,
                    .ffn_norm = ffn_norm,
                    .w_gate = w_gate,
                    .w_up = w_up,
                    .w_down = w_down,
                    .ssm_conv1d = ssm_conv1d,
                    .ssm_a = ssm_a,
                    .ssm_alpha = ssm_alpha,
                    .ssm_beta = ssm_beta,
                    .ssm_dt_bias = ssm_dt_bias,
                    .ssm_norm = ssm_norm,
                    .ssm_out = ssm_out,
                    .attn_gate = attn_gate,
                    .is_ssm = true,
                    .ssm_idx = ssm_counter,
                };
                ssm_counter += 1;
            } else if (is_qwen35 or is_qwen3) {
                // Full Attention Layer in Qwen35 / plain Qwen3 (same tensor names)
                const wq = try g.tensor(n(&buf, i, "attn_q.weight"));
                const wk = try g.tensor(n(&buf, i, "attn_k.weight"));
                const wv = try g.tensor(n(&buf, i, "attn_v.weight"));
                const wo = try g.tensor(n(&buf, i, "attn_output.weight"));
                const q_norm = try g.tensor(n(&buf, i, "attn_q_norm.weight"));
                const k_norm = try g.tensor(n(&buf, i, "attn_k_norm.weight"));

                l.* = .{
                    .attn_norm = attn_norm,
                    .wq = wq,
                    .wk = wk,
                    .wv = wv,
                    .bq = null,
                    .bk = null,
                    .bv = null,
                    .wo = wo,
                    .ffn_norm = ffn_norm,
                    .w_gate = w_gate,
                    .w_up = w_up,
                    .w_down = w_down,
                    .q_norm = q_norm,
                    .k_norm = k_norm,
                    .is_ssm = false,
                    .attn_idx = attn_counter,
                };
                attn_counter += 1;
            } else {
                // Standard Llama / Qwen2 layer
                const wo = try g.tensor(n(&buf, i, "attn_output.weight"));
                var wq: Tensor = undefined;
                var wk: Tensor = undefined;
                var wv: Tensor = undefined;
                const qkv_name = n(&buf, i, "attn_qkv.weight");
                if (g.tensors.contains(qkv_name)) {
                    const wqkv = try g.tensor(qkv_name);
                    const kv_dim = cfg.kvDim();
                    const total_dim = d_model + 2 * kv_dim;
                    if (wqkv.ne1 != total_dim) return error.TensorShapeMismatch;
                    const r_bytes = wqkv.rowBytes();
                    wq = .{ .typ = wqkv.typ, .ne0 = wqkv.ne0, .ne1 = d_model, .data = wqkv.data[0 .. d_model * r_bytes] };
                    wk = .{ .typ = wqkv.typ, .ne0 = wqkv.ne0, .ne1 = kv_dim, .data = wqkv.data[d_model * r_bytes .. (d_model + kv_dim) * r_bytes] };
                    wv = .{ .typ = wqkv.typ, .ne0 = wqkv.ne0, .ne1 = kv_dim, .data = wqkv.data[(d_model + kv_dim) * r_bytes .. total_dim * r_bytes] };
                } else {
                    wq = try g.tensor(n(&buf, i, "attn_q.weight"));
                    wk = try g.tensor(n(&buf, i, "attn_k.weight"));
                    wv = try g.tensor(n(&buf, i, "attn_v.weight"));
                }
                l.* = .{
                    .attn_norm = attn_norm,
                    .wq = wq,
                    .wk = wk,
                    .wv = wv,
                    .bq = try g.tensorOpt(n(&buf, i, "attn_q.bias")),
                    .bk = try g.tensorOpt(n(&buf, i, "attn_k.bias")),
                    .bv = try g.tensorOpt(n(&buf, i, "attn_v.bias")),
                    .wo = wo,
                    .ffn_norm = ffn_norm,
                    .w_gate = w_gate,
                    .w_up = w_up,
                    .w_down = w_down,
                    .is_ssm = false,
                    .attn_idx = i, // KV cache slot; 0 for every layer made them overwrite each other in forward()
                };
            }
        }

        const tokens = try g.stringArray(alloc, "tokenizer.ggml.tokens");
        const types = g.i32Array(alloc, "tokenizer.ggml.token_type", tokens.len) catch blk: {
            const t = try alloc.alloc(i32, tokens.len);
            @memset(t, 1);
            break :blk t;
        };
        const merges = g.mergesArray(alloc, "tokenizer.ggml.merges") catch &[_][]const u8{};
        var tok = try bpe.Tokenizer.init(alloc, tokens, types, merges);
        if (g.getInt("tokenizer.ggml.bos_token_id")) |v| {
            tok.bos = @intCast(v);
        } else if (is_qwen35 or is_qwen2 or is_lfm) {
            tok.bos = 1; // Qwen family standard BOS fallback; LFM matches gguf_to_ksf.py
        }
        if (g.getInt("tokenizer.ggml.eos_token_id")) |v| tok.eos = @intCast(v);

        return .{
            .gguf = g,
            .cfg = cfg,
            .arch = arch,
            .name = g.getString("general.name") orelse arch,
            .tok_embd = tok_embd,
            // LFM2 GGUFs name the final norm token_embd_norm (initFromKsf falls back the same way).
            .output_norm = (try g.tensorOpt("output_norm.weight")) orelse try g.tensor(if (is_lfm) "token_embd_norm.weight" else "output_norm.weight"),
            .output = (try g.tensorOpt("output.weight")) orelse tok_embd,
            .layers = layers,
            .tokenizer = tok,
        };
    }

    /// Directly binds a Kyaotik Synaptic Fabric (.ksf) blob. Zero GGUF parser overhead,
    /// zero string hash allocations, sector-aligned LBA DMA pointers.
    pub fn initFromKsf(alloc: std.mem.Allocator, blob: []const u8, max_ctx: usize) !Model {
        if (blob.len < ksf.SECTOR_SIZE) return error.InvalidKsf;
        _ = ksf.verify(blob, 0) catch return error.InvalidKsf;
        const hdr = ksf.parseHeaderSector(@ptrCast(blob[0..ksf.SECTOR_SIZE])) orelse return error.InvalidKsf;
        if (hdr.n_head == 0 or hdr.n_embd == 0 or hdr.n_layer == 0) return error.InvalidKsf;

        const arch = hdr.getArch();
        const is_lfm = std.mem.startsWith(u8, arch, "lfm") or std.mem.indexOf(u8, arch, "lfm") != null;
        const is_lfm3 = std.mem.eql(u8, arch, "lfm3");
        const has_hp = hdr.hasHparams();
        // Without the header values only the LFM2 defaults below are known to be right.
        if (!has_hp and !is_lfm) return error.KsfMissingHparams;
        const n_kv_hp: usize = if (has_hp) hdr.n_kv_head else 0;
        if (has_hp and (n_kv_hp == 0 or hdr.n_head % hdr.n_kv_head != 0 or hdr.rope_base <= 0 or hdr.rms_eps <= 0)) return error.InvalidKsf;
        // hp_version 3 files must carry usable sliding-window settings; a zero window or
        // period would make every attention pass read nothing and divide by zero.
        if (hdr.hp_version >= 3 and (hdr.sliding_window == 0 or hdr.swa_pattern == 0 or hdr.rope_base_swa <= 0)) return error.InvalidKsf;

        const descs = ksf.parseTensorTable(blob, hdr.tensor_table_lba, hdr.tensor_count);
        if (descs.len != hdr.tensor_count) return error.KsfTensorTableCorrupt;

        const helper = struct {
            fn getTensor(b: []const u8, ds: []const ksf.TensorDesc, target_name: []const u8) !Tensor {
                const desc = ksf.findTensor(ds, target_name) orelse return error.MissingTensor;
                const data_start = std.math.mul(usize, desc.lba_offset, ksf.SECTOR_SIZE) catch return error.TensorOutOfBounds;
                const data_end = std.math.add(usize, data_start, desc.byte_size) catch return error.TensorOutOfBounds;
                if (data_end > b.len) return error.TensorOutOfBounds;
                const rows = if (desc.n_dims >= 3)
                    @as(usize, desc.dims[1]) * @as(usize, desc.dims[2])
                else if (desc.n_dims > 1)
                    @as(usize, desc.dims[1])
                else
                    1;
                return Tensor{
                    .typ = @enumFromInt(@intFromEnum(desc.data_type)),
                    .ne0 = @as(usize, desc.dims[0]),
                    .ne1 = rows,
                    .data = b[data_start .. data_start + @as(usize, desc.byte_size)],
                };
            }
            fn getTensorOpt(b: []const u8, ds: []const ksf.TensorDesc, target_name: []const u8) ?Tensor {
                const desc = ksf.findTensor(ds, target_name) orelse return null;
                const data_start = std.math.mul(usize, desc.lba_offset, ksf.SECTOR_SIZE) catch return null;
                const data_end = std.math.add(usize, data_start, desc.byte_size) catch return null;
                if (data_end > b.len) return null;
                const rows = if (desc.n_dims >= 3)
                    @as(usize, desc.dims[1]) * @as(usize, desc.dims[2])
                else if (desc.n_dims > 1)
                    @as(usize, desc.dims[1])
                else
                    1;
                return Tensor{
                    .typ = @enumFromInt(@intFromEnum(desc.data_type)),
                    .ne0 = @as(usize, desc.dims[0]),
                    .ne1 = rows,
                    .data = b[data_start .. data_start + @as(usize, desc.byte_size)],
                };
            }
        };

        const KsfSrc = struct {
            b: []const u8,
            ds: []const ksf.TensorDesc,
            fn opt(self: @This(), name: []const u8) !?Tensor {
                return helper.getTensorOpt(self.b, self.ds, name);
            }
            fn req(self: @This(), name: []const u8) !Tensor {
                return helper.getTensor(self.b, self.ds, name);
            }
        };

        const tok_embd = try helper.getTensor(blob, descs, "token_embd.weight");
        const d_model: usize = @intCast(hdr.n_embd);
        const n_layer: usize = @intCast(hdr.n_layer);
        const n_head: usize = @intCast(hdr.n_head);
        const d_ff: usize = @intCast(hdr.n_ffn);

        var n_experts: usize = 0;
        var n_experts_used: usize = 0;
        var moe_d_ff: usize = 0;
        for (descs) |*td| {
            if (td.n_dims >= 3 and std.mem.endsWith(u8, td.getName(), ".ffn_gate_exps.weight")) {
                moe_d_ff = @as(usize, td.dims[1]);
                n_experts = @as(usize, td.dims[2]);
                n_experts_used = if (has_hp and hdr.n_experts_used != 0) hdr.n_experts_used else 4;
                break;
            }
        }

        // A KSF written before the hp block (hp_version 0) declares no KV-head count, so the
        // loader used the LFM2 default of 8. LFM3 has 4 KV heads, so that count made the K and
        // V buffers twice as long as the attn_k tensors: matvec filled only the first half and
        // the NaN check read the unwritten tail. Take the attention shape from the tensors
        // when the header stays silent.
        var shape_kv: usize = 0;
        var shape_hd: usize = 0;
        if (!has_hp) {
            var qname: [96]u8 = undefined;
            var kname: [96]u8 = undefined;
            var li: usize = 0;
            while (li < n_layer) : (li += 1) {
                const qn = std.fmt.bufPrint(&qname, "blk.{d}.attn_q.weight", .{li}) catch break;
                const kn = std.fmt.bufPrint(&kname, "blk.{d}.attn_k.weight", .{li}) catch break;
                const qd = ksf.findTensor(descs, qn) orelse continue;
                const kd = ksf.findTensor(descs, kn) orelse continue;
                const q_rows: usize = if (qd.n_dims >= 3)
                    @as(usize, qd.dims[1]) * @as(usize, qd.dims[2])
                else if (qd.n_dims > 1)
                    @as(usize, qd.dims[1])
                else
                    1;
                const k_rows: usize = if (kd.n_dims >= 3)
                    @as(usize, kd.dims[1]) * @as(usize, kd.dims[2])
                else if (kd.n_dims > 1)
                    @as(usize, kd.dims[1])
                else
                    1;
                if (n_head == 0 or q_rows == 0 or k_rows == 0 or q_rows % n_head != 0) continue;
                const hd = q_rows / n_head;
                if (hd == 0 or k_rows % hd != 0) continue;
                shape_hd = hd;
                shape_kv = k_rows / hd;
                break;
            }
        }

        // The shortconv kernel length lives in the tensor shape: LFM2 stores 3 taps per
        // channel, LFM3 stores 7. The KSF header has no field for it.
        var conv_taps: usize = 3;
        for (descs) |*td| {
            if (td.n_dims >= 1 and std.mem.endsWith(u8, td.getName(), ".shortconv.conv.weight")) {
                if (td.dims[0] > 1) conv_taps = @intCast(td.dims[0]);
                break;
            }
        }

        const cfg = Config{
            .n_layer = n_layer,
            .d_model = d_model,
            .n_head = n_head,
            .n_kv_head = if (has_hp) n_kv_hp else if (shape_kv != 0) shape_kv else 8,
            .head_dim = if (has_hp and hdr.head_dim != 0) hdr.head_dim else if (shape_hd != 0) shape_hd else d_model / n_head,
            .d_ff = @max(d_ff, moe_d_ff),
            .vocab = tok_embd.ne1, // derive from the embedding tensor, not header metadata (matches GGUF path; a stale/padded hdr.n_vocab overruns the output matvec)
            .ctx = max_ctx, // caller's cap (tier2.CTX_CAP); a fixed 2048 here broke prompts past 2048 tokens
            .rope_base = if (has_hp) hdr.rope_base else 1000000.0,
            .rms_eps = if (has_hp) hdr.rms_eps else 1e-5,
            .rope_neox = if (has_hp) hdr.hp_flags & ksf.HP_ROPE_NEOX != 0 else true,
            .causal = !has_hp or hdr.hp_flags & ksf.HP_NON_CAUSAL == 0,
            .is_qwen35 = false,
            .is_lfm = is_lfm,
            .n_experts = n_experts,
            .n_experts_used = n_experts_used,
            .moe_d_ff = moe_d_ff,
            .conv_taps = conv_taps,
            // LFM3 keeps a 256 token window on its sliding attention layers. hp_version 3
            // files carry the window, the SWA layer period, and the SWA rope base in the
            // header; older files keep the LFM3 defaults below.
            .sliding_window = if (hdr.hp_version >= 3) @intCast(hdr.sliding_window) else if (is_lfm3) 256 else 512,
            .swa_pattern = if (hdr.hp_version >= 3) @intCast(hdr.swa_pattern) else 4,
            .rope_base_swa = if (hdr.hp_version >= 3) hdr.rope_base_swa else 10000.0,
        };

        const layers = try bindLayersByName(alloc, cfg, is_lfm3, KsfSrc{ .b = blob, .ds = descs });
        var buf: [96]u8 = undefined;

        // Initialize tokenizer from zero-copy TokenDesc and MergeDesc tables
        const token_descs = ksf.parseTokenTable(blob, hdr.vocab_table_lba, hdr.vocab_count);
        const merge_descs = ksf.parseMergeTable(blob, hdr.merge_table_lba, hdr.merge_count);

        const token_strings = try alloc.alloc([]const u8, token_descs.len);
        const token_types = try alloc.alloc(i32, token_descs.len);
        const token_pool = ksf.tokenPool(hdr.*, blob);
        for (token_descs, 0..) |*td, idx| {
            token_strings[idx] = td.fullText(token_pool);
            token_types[idx] = td.token_type;
        }

        const merge_strings = try alloc.alloc([]const u8, merge_descs.len);
        for (merge_descs, 0..) |*md, idx| {
            merge_strings[idx] = md.fullText(token_pool);
        }

        var tok = try bpe.Tokenizer.init(alloc, token_strings, token_types, merge_strings);
        tok.bos = hdr.bos_token_id;
        tok.eos = hdr.eos_token_id;

        const token_embd_norm = helper.getTensorOpt(blob, descs, "token_embd_norm.weight");
        const output_norm = helper.getTensorOpt(blob, descs, "output_norm.weight") orelse
            (token_embd_norm orelse tok_embd);
        const output = helper.getTensorOpt(blob, descs, "output.weight") orelse tok_embd;

        // Auto-restore in-situ plastic membrane if non-zero updates exist in KSF NVMe image
        if (is_lfm and hdr.plastic_membrane_lba > 0 and hdr.plastic_membrane_bytes >= @sizeOf(reese_lfm.PlasticMembrane)) {
            const mem_offset = @as(usize, hdr.plastic_membrane_lba) * ksf.SECTOR_SIZE;
            if (mem_offset + @sizeOf(reese_lfm.PlasticMembrane) <= blob.len) {
                const mem_slice = blob[mem_offset..][0..@sizeOf(reese_lfm.PlasticMembrane)];
                const saved_membrane: *const reese_lfm.PlasticMembrane = @ptrCast(@alignCast(mem_slice.ptr));
                if (saved_membrane.header.magic == 0x504C4153 and (saved_membrane.header.updates_count > 0 or saved_membrane.header.route_updates > 0) and saved_membrane.header.updates_count < 100_000_000) {
                    reese_lfm.ensureInit();
                    reese_lfm.global_reese.plasticity = saved_membrane.*;
                    if (saved_membrane.header.version < 4) reese_lfm.global_reese.plasticity.clearFacts();
                    reese_lfm.global_reese.synaptic_updates = reese_lfm.global_reese.plasticity.header.updates_count;
                    reese_lfm.global_reese.last_lyapunov = saved_membrane.header.lyapunov_energy;
                    reese_lfm.global_reese.last_phase_x = saved_membrane.header.phase_x;
                    reese_lfm.global_reese.last_phase_y = saved_membrane.header.phase_y;
                }
            }
        }

        // Auto-configure LayerWeightPager stream descriptors from KSF LBA offsets
        for (0..n_layer) |li| {
            var desc = layer_pager.LayerStreamDesc{
                .layer_idx = li,
            };
            var min_lba: u64 = std.math.maxInt(u64);
            var max_lba_end: u64 = 0;

            const n_str = struct {
                fn f(b: []u8, l_idx: usize, s: []const u8) []const u8 {
                    return std.fmt.bufPrint(b, "blk.{d}.{s}", .{ l_idx, s }) catch unreachable;
                }
            }.f;

            const inspect = struct {
                fn run(ds: []const ksf.TensorDesc, tname: []const u8, min_l: *u64, max_l: *u64, off: *u32, len: *u32) void {
                    if (ksf.findTensor(ds, tname)) |td| {
                        if (td.lba_offset < min_l.*) min_l.* = td.lba_offset;
                        const end = td.lba_offset + td.lba_count;
                        if (end > max_l.*) max_l.* = end;
                        off.* = @truncate(td.lba_offset * ksf.SECTOR_SIZE);
                        len.* = @truncate(td.byte_size);
                    }
                }
            }.run;

            inspect(descs, n_str(&buf, li, "attn_norm.weight"), &min_lba, &max_lba_end, &desc.attn_norm_off, &desc.attn_norm_len);
            inspect(descs, n_str(&buf, li, "attn_q.weight"), &min_lba, &max_lba_end, &desc.wq_off, &desc.wq_len);
            inspect(descs, n_str(&buf, li, "attn_k.weight"), &min_lba, &max_lba_end, &desc.wk_off, &desc.wk_len);
            inspect(descs, n_str(&buf, li, "attn_v.weight"), &min_lba, &max_lba_end, &desc.wv_off, &desc.wv_len);
            inspect(descs, n_str(&buf, li, "attn_output.weight"), &min_lba, &max_lba_end, &desc.wo_off, &desc.wo_len);
            inspect(descs, n_str(&buf, li, "ffn_norm.weight"), &min_lba, &max_lba_end, &desc.ffn_norm_off, &desc.ffn_norm_len);
            inspect(descs, n_str(&buf, li, "ffn_gate.weight"), &min_lba, &max_lba_end, &desc.w_gate_off, &desc.w_gate_len);
            inspect(descs, n_str(&buf, li, "ffn_up.weight"), &min_lba, &max_lba_end, &desc.w_up_off, &desc.w_up_len);
            inspect(descs, n_str(&buf, li, "ffn_down.weight"), &min_lba, &max_lba_end, &desc.w_down_off, &desc.w_down_len);
            inspect(descs, n_str(&buf, li, "shortconv.in_proj.weight"), &min_lba, &max_lba_end, &desc.shortconv_in_off, &desc.shortconv_in_len);
            inspect(descs, n_str(&buf, li, "shortconv.conv.weight"), &min_lba, &max_lba_end, &desc.shortconv_conv_off, &desc.shortconv_conv_len);
            inspect(descs, n_str(&buf, li, "shortconv.out_proj.weight"), &min_lba, &max_lba_end, &desc.shortconv_out_off, &desc.shortconv_out_len);

            if (min_lba != std.math.maxInt(u64) and max_lba_end >= min_lba) {
                desc.lba_start = min_lba;
                desc.total_bytes = @intCast((max_lba_end - min_lba) * ksf.SECTOR_SIZE);
                const base_byte: u32 = @truncate(min_lba * ksf.SECTOR_SIZE);
                if (desc.attn_norm_len > 0) desc.attn_norm_off -%= base_byte;
                if (desc.wq_len > 0) desc.wq_off -%= base_byte;
                if (desc.wk_len > 0) desc.wk_off -%= base_byte;
                if (desc.wv_len > 0) desc.wv_off -%= base_byte;
                if (desc.wo_len > 0) desc.wo_off -%= base_byte;
                if (desc.ffn_norm_len > 0) desc.ffn_norm_off -%= base_byte;
                if (desc.w_gate_len > 0) desc.w_gate_off -%= base_byte;
                if (desc.w_up_len > 0) desc.w_up_off -%= base_byte;
                if (desc.w_down_len > 0) desc.w_down_off -%= base_byte;
                if (desc.shortconv_in_len > 0) desc.shortconv_in_off -%= base_byte;
                if (desc.shortconv_conv_len > 0) desc.shortconv_conv_off -%= base_byte;
                if (desc.shortconv_out_len > 0) desc.shortconv_out_off -%= base_byte;
                layer_pager.global_pager.setLayerDesc(li, desc);
            }
        }
        layer_pager.global_pager.n_layers = n_layer;

        return .{
            .gguf = null,
            .cfg = cfg,
            .arch = arch,
            .name = hdr.getName(),
            .tok_embd = tok_embd,
            .token_embd_norm = if (is_lfm) null else token_embd_norm,
            .output_norm = output_norm,
            .output = output,
            .layers = layers,
            .tokenizer = tok,
            .pager = &layer_pager.global_pager,
        };
    }

    /// Bytes of per-session state (KV cache + activations) for `ctx` positions.
    pub fn sessionBytes(cfg: Config) usize {
        const kv = 2 * cfg.n_layer * cfg.ctx * cfg.kvDim();
        const act = 4 * cfg.d_model + 2 * cfg.kvDim() + 2 * cfg.d_ff + cfg.n_head * cfg.ctx + cfg.vocab;
        return (kv + act) * @sizeOf(f32) + 4096;
    }
};

pub var debug_nan_layer: isize = -1;
pub var debug_nan_stage: [64]u8 = "none".* ++ [_]u8{0} ** 60;
pub var debug_nan_pos: usize = 0;
pub var debug_nan_idx: usize = 0;
pub var debug_nan_bits: u32 = 0;

pub fn checkNanPos(buf: []const f32, layer: isize, stage: []const u8, pos: usize) bool {
    for (buf, 0..) |v, idx| {
        if (std.math.isNan(v) or std.math.isInf(v)) {
            if (debug_nan_layer == -1) {
                debug_nan_layer = layer;
                debug_nan_pos = pos;
                debug_nan_idx = idx;
                debug_nan_bits = @bitCast(v);
                @memset(&debug_nan_stage, 0);
                _ = std.fmt.bufPrint(&debug_nan_stage, "{s}:i={d}:0x{x}", .{ stage, idx, debug_nan_bits }) catch {
                    const len = @min(stage.len, debug_nan_stage.len);
                    @memcpy(debug_nan_stage[0..len], stage[0..len]);
                };
            }
            return true;
        }
    }
    return false;
}

pub fn checkNan(buf: []const f32, layer: isize, stage: []const u8) bool {
    return checkNanPos(buf, layer, stage, 0);
}

pub inline fn silu(x: f32) f32 {
    const exp_arg = std.math.clamp(-x, -80.0, 80.0);
    return x / (1.0 + fastExp(exp_arg)); // freestanding @exp is slow; clamp only the exp argument
}

pub inline fn fastExpV16(x: V16) V16 {
    const log2e: V16 = @splat(1.44269504);
    const c1: V16 = @splat(0.69314718);
    const half: V16 = @splat(0.5);
    const one: V16 = @splat(1.0);
    const c_inv6: V16 = @splat(0.16666667);
    const c_inv24: V16 = @splat(0.041666668);
    const c_inv120: V16 = @splat(0.008333334);

    const kf = @floor(@mulAdd(V16, x, log2e, half));
    const r = x - kf * c1;
    var p = @mulAdd(V16, r, c_inv120, c_inv24);
    p = @mulAdd(V16, r, p, c_inv6);
    p = @mulAdd(V16, r, p, half);
    p = @mulAdd(V16, r, p, one);
    p = @mulAdd(V16, r, p, one);

    const ki: @Vector(16, i32) = @intFromFloat(kf);
    const shift: @Vector(16, u5) = @splat(23);
    const bias: @Vector(16, i32) = @splat(127);
    const bits: @Vector(16, u32) = @bitCast((ki + bias) << shift);
    return p * @as(V16, @bitCast(bits));
}

pub inline fn siluV16(x: V16) V16 {
    const min_bound: V16 = @splat(-80.0);
    const max_bound: V16 = @splat(80.0);
    const one: V16 = @splat(1.0);
    const exp_arg = @min(@max(-x, min_bound), max_bound);
    return x / (one + fastExpV16(exp_arg));
}

pub inline fn swigluVectorized(g_slice: []f32, u_slice: []const f32) void {
    const len = g_slice.len;
    var idx: usize = 0;
    while (idx + 16 <= len) : (idx += 16) {
        const g_vec: V16 = g_slice[idx..][0..16].*;
        const u_vec: V16 = u_slice[idx..][0..16].*;
        g_slice[idx..][0..16].* = siluV16(g_vec) * u_vec;
    }
    while (idx < len) : (idx += 1) {
        g_slice[idx] = silu(g_slice[idx]) * u_slice[idx];
    }
}

pub inline fn sigmoid(x: f32) f32 {
    const c = std.math.clamp(x, -80.0, 80.0);
    return 1.0 / (1.0 + @exp(-c));
}

pub inline fn gelu(x: f32) f32 {
    const c = std.math.clamp(x, -20.0, 20.0);
    return 0.5 * x * (1.0 + std.math.tanh(0.7978845608 * (c + 0.044715 * c * c * c)));
}

// ============================================================================
// Inference session (resumable forward pass)
// ============================================================================

const lab = @import("../simd/lab_kernels.zig");

fn rpEligible(m: *const Model, t: Tensor) bool {
    return t.typ == .q8_0 and t.ne1 % 16 == 0 and t.ne0 % 32 == 0 and t.data.ptr != m.tok_embd.data.ptr;
}

pub fn rpBytes(t: Tensor) usize {
    return t.ne1 / 16 * (t.ne0 / 32) * lab.Q8RP_REC;
}

/// Repack one Q8_0 tensor into dst (64-byte aligned, rpBytes(t) long) as q8_0_rp.
pub fn repackTensorQ8(t: Tensor, dst: []u8) Tensor {
    lab.repackQ8_0(t.data.ptr, t.rowBytes(), t.ne1, t.ne0, dst.ptr);
    return .{ .typ = .q8_0_rp, .ne0 = t.ne0, .ne1 = t.ne1, .data = dst[0..rpBytes(t)], .lora = t.lora };
}

const rp_fields = .{ "wq", "wk", "wv", "wo", "w_gate", "w_up", "w_down" };

/// Bytes needed to repack every eligible Q8_0 matmul weight of m (not tied embeddings).
pub fn repackQ8Bytes(m: *const Model) usize {
    var n: usize = if (rpEligible(m, m.output)) rpBytes(m.output) else 0;
    for (m.layers) |l| inline for (rp_fields) |f| {
        if (rpEligible(m, @field(l, f))) n += rpBytes(@field(l, f));
    };
    return n;
}

/// Eligible Q8_0 matmul weights of m not yet repacked.
pub fn repackQ8Remaining(m: *const Model) usize {
    var n: usize = if (rpEligible(m, m.output)) 1 else 0;
    for (m.layers) |l| inline for (rp_fields) |f| {
        if (rpEligible(m, @field(l, f))) n += 1;
    };
    return n;
}

/// Repack every eligible Q8_0 matmul weight of m, one page allocation per tensor (fits fragmented
/// memory where a single ~10 GB block does not). Each buffer is recorded in `bufs` so the caller can
/// free it on reload. Stops at the first failed allocation; tensors not repacked stay Q8_0 (the
/// dispatch is per tensor). Returns the number of tensors repacked.
/// ponytail: serial byte shuffle (~5 s for 8.5 GB); a pool split by row group if load time matters.
pub fn repackQ8(m: *Model, alloc_fn: *const fn (usize) ?[]u8, bufs: [][]u8, srcs: [][]const u8) usize {
    var count: usize = 0;
    if (rpEligible(m, m.output) and count < bufs.len) {
        const buf = alloc_fn(rpBytes(m.output)) orelse return count;
        bufs[count] = buf;
        srcs[count] = m.output.data;
        m.output = repackTensorQ8(m.output, buf);
        count += 1;
    }
    for (m.layers) |*l| inline for (rp_fields) |f| {
        if (rpEligible(m, @field(l, f))) {
            if (count >= bufs.len) return count;
            const buf = alloc_fn(rpBytes(@field(l, f))) orelse return count;
            bufs[count] = buf;
            srcs[count] = @field(l, f).data;
            @field(l, f) = repackTensorQ8(@field(l, f), buf);
            count += 1;
        }
    };
    return count;
}

pub const Session = struct {
    m: *const Model,
    pos: usize = 0,
    phase: enum { idle, embed, layer, head } = .idle,
    layer_idx: usize = 0,
    token: u32 = 0,
    n_kv_layers: usize = 0,
    prefill_cycles: u64 = 0,
    prefill_tokens: usize = 0,
    layer_cycles: u64 = 0,
    head_cycles: u64 = 0,
    head_calls: usize = 0,
    shortconv_cycles: u64 = 0,
    attn_cycles: u64 = 0,
    moe_cycles: u64 = 0,
    dense_ffn_cycles: u64 = 0,
    moe_dispatches: u64 = 0,
    moe_expert_hits: [32]u32 = [_]u32{0} ** 32,
    moe_layer_top1: [24]u8 = [_]u8{255} ** 24,

    x: []f32,
    xb: []f32,
    xb2: []f32,
    q: []f32,
    k: []f32,
    v: []f32,
    hb: []f32,
    hb2: []f32,
    att: []f32,
    logits: []f32,
    key_cache: []f32,
    val_cache: []f32,
    /// Per attention layer (`attn_idx`): first KV slot and slot count. LFM3 sliding-window
    /// layers keep a ring of `sliding_window + SEQ_CHUNK` slots (a prefill chunk writes all
    /// its K/V before it attends); every other layer keeps the full `ctx`.
    kv_base: []usize = &.{},
    kv_cap: []usize = &.{},

    // Qwen 3.5 / 3.8 SSM & Hybrid buffers
    ssm_states: []f32 = &.{},
    conv_states: []f32 = &.{},
    qkv_mixed: []f32 = &.{},
    conv_out: []f32 = &.{},
    ssm_z: []f32 = &.{},
    ssm_beta: []f32 = &.{},
    ssm_gate: []f32 = &.{},
    ssm_out_act: []f32 = &.{},
    q_full: []f32 = &.{},
    attn_gate: []f32 = &.{},
    head_norm_buf: []f32 = &.{},

    // Liquid LFM2 / Reese ShortConv buffers
    shortconv_states: []f32 = &.{},
    shortconv_in_buf: []f32 = &.{},

    // Batched Speculative Verification buffers (up to 4 tokens)
    batch_x: []f32 = &.{},
    batch_xb: []f32 = &.{},
    batch_xb2: []f32 = &.{},
    batch_q: []f32 = &.{},
    batch_k: []f32 = &.{},
    batch_v: []f32 = &.{},
    batch_hb: []f32 = &.{},
    batch_hb2: []f32 = &.{},
    batch_logits: []f32 = &.{},

    // Bidirectional full-sequence buffers (ctx * d_model), only when !causal
    seq_x: []f32 = &.{},
    seq_q: []f32 = &.{},
    // LFM2 chunked prefill scratch (SEQ_CHUNK tokens each); empty when not LFM or the alloc failed.
    pf_x: []f32 = &.{},
    pf_xb: []f32 = &.{},
    pf_in: []f32 = &.{},
    pf_q: []f32 = &.{},
    pf_k: []f32 = &.{},
    pf_v: []f32 = &.{},
    pf_o: []f32 = &.{},
    pf_d: []f32 = &.{},
    pf_hb: []f32 = &.{},
    pf_hb2: []f32 = &.{},
    pf_moe: []f32 = &.{}, // expert outputs per (token, rank), summed in rank order like forwardFfn

    pub fn init(alloc: std.mem.Allocator, m: *const Model) !Session {
        const c = m.cfg;
        // Any arch can project q wider than d_model (head_dim from attention.key_length), so size
        // for the wider of the two. A d_model-only buffer overflowed into k for Qwen3-Embedding.
        const q_len = @max(c.d_model, c.n_head * c.head_dim);
        const xb2_len = @max(c.d_model, c.n_head * c.head_dim);

        var n_ssm: usize = 0;
        var n_attn: usize = 0;
        for (m.layers) |l| {
            if (l.is_ssm) n_ssm += 1 else if (!l.is_shortconv) n_attn += 1;
        }

        const conv_dim = 2 * c.n_ssm_groups * c.d_state + c.d_inner;
        const n_kv_layers = if (c.is_qwen35 or c.is_lfm) n_attn else c.n_layer;

        var ssm_states: []f32 = &.{};
        var conv_states: []f32 = &.{};
        var qkv_mixed: []f32 = &.{};
        var conv_out: []f32 = &.{};
        var ssm_z: []f32 = &.{};
        var ssm_beta: []f32 = &.{};
        var ssm_gate: []f32 = &.{};
        var ssm_out_act: []f32 = &.{};
        var q_full: []f32 = &.{};
        var attn_gate: []f32 = &.{};
        var head_norm_buf: []f32 = &.{};

        if (c.is_qwen35) {
            if (n_ssm > 0) {
                ssm_states = try alloc.alloc(f32, n_ssm * c.n_ssm_heads * c.d_state * c.d_state);
                conv_states = try alloc.alloc(f32, n_ssm * 3 * conv_dim);
                @memset(ssm_states, 0);
                @memset(conv_states, 0);
            }
            qkv_mixed = try alloc.alloc(f32, conv_dim);
            conv_out = try alloc.alloc(f32, conv_dim);
            ssm_z = try alloc.alloc(f32, c.d_inner);
            ssm_beta = try alloc.alloc(f32, c.n_ssm_heads);
            ssm_gate = try alloc.alloc(f32, c.n_ssm_heads);
            ssm_out_act = try alloc.alloc(f32, c.d_inner);
            q_full = try alloc.alloc(f32, c.n_head * c.head_dim * 2);
            attn_gate = try alloc.alloc(f32, c.n_head * c.head_dim);
            head_norm_buf = try alloc.alloc(f32, @max(c.head_dim, c.d_state));
        }
        if (c.is_qwen3 and head_norm_buf.len == 0) {
            // Plain Qwen3 applies q_norm/k_norm per head through the shared head buffer.
            head_norm_buf = try alloc.alloc(f32, c.head_dim);
        }
        var shortconv_states: []f32 = &.{};
        var shortconv_in_buf: []f32 = &.{};
        if (c.is_lfm) {
            // Each channel keeps conv_taps - 1 past values (LFM2: 2, LFM3: 6).
            shortconv_states = try alloc.alloc(f32, c.n_layer * (@max(c.conv_taps, 2) - 1) * c.d_model);
            @memset(shortconv_states, 0);
            shortconv_in_buf = try alloc.alloc(f32, 3 * c.d_model);
            if (head_norm_buf.len == 0) head_norm_buf = try alloc.alloc(f32, c.head_dim);
        }

        const kv_cap = try alloc.alloc(usize, n_kv_layers);
        const kv_base = try alloc.alloc(usize, n_kv_layers);
        @memset(kv_cap, c.ctx);
        if (c.is_lfm) for (m.layers) |l| {
            if (l.is_swa and l.attn_idx < n_kv_layers) kv_cap[l.attn_idx] = @min(c.ctx, c.sliding_window + SEQ_CHUNK);
        };
        var kv_slots: usize = 0;
        for (kv_cap, kv_base) |cap, *base| {
            base.* = kv_slots;
            kv_slots += cap;
        }

        const bw: usize = if (c.causal) 4 else SEQ_CHUNK; // forwardSeqBidir chunk width
        var s: Session = .{
            .m = m,
            .x = try alloc.alloc(f32, c.d_model),
            .xb = try alloc.alloc(f32, c.d_model),
            .xb2 = try alloc.alloc(f32, xb2_len),
            .q = try alloc.alloc(f32, q_len),
            .k = try alloc.alloc(f32, c.kvDim()),
            .v = try alloc.alloc(f32, c.kvDim()),
            .hb = try alloc.alloc(f32, c.d_ff),
            .hb2 = try alloc.alloc(f32, c.d_ff),
            .att = try alloc.alloc(f32, c.n_head * c.ctx),
            .logits = try alloc.alloc(f32, c.vocab),
            .key_cache = try alloc.alloc(f32, kv_slots * c.kvDim()),
            .val_cache = try alloc.alloc(f32, kv_slots * c.kvDim()),
            .kv_base = kv_base,
            .kv_cap = kv_cap,
            .ssm_states = ssm_states,
            .conv_states = conv_states,
            .qkv_mixed = qkv_mixed,
            .conv_out = conv_out,
            .ssm_z = ssm_z,
            .ssm_beta = ssm_beta,
            .ssm_gate = ssm_gate,
            .ssm_out_act = ssm_out_act,
            .q_full = q_full,
            .attn_gate = attn_gate,
            .head_norm_buf = head_norm_buf,
            .shortconv_states = shortconv_states,
            .shortconv_in_buf = shortconv_in_buf,
            .batch_x = try alloc.alloc(f32, 4 * c.d_model),
            .batch_xb = try alloc.alloc(f32, bw * c.d_model),
            .batch_xb2 = try alloc.alloc(f32, 4 * xb2_len),
            .batch_q = try alloc.alloc(f32, 4 * q_len),
            .batch_k = try alloc.alloc(f32, bw * c.kvDim()),
            .batch_v = try alloc.alloc(f32, bw * c.kvDim()),
            .batch_hb = try alloc.alloc(f32, bw * c.d_ff),
            .batch_hb2 = try alloc.alloc(f32, bw * c.d_ff),
            .batch_logits = try alloc.alloc(f32, bw * c.vocab),
            .seq_x = if (c.causal) &.{} else try alloc.alloc(f32, c.ctx * c.d_model),
            .seq_q = if (c.causal) &.{} else try alloc.alloc(f32, c.ctx * c.d_model),
            .n_kv_layers = n_kv_layers,
        };
        if (c.is_lfm) prefill: {
            const S = SEQ_CHUNK;
            const dm = c.d_model;
            const kv = c.kvDim();
            const ff = @max(c.d_ff, c.moe_d_ff);
            const buf = alloc.alloc(f32, S * (8 * dm + 2 * kv + 2 * ff)) catch break :prefill; // prefillLfm falls back to per-token
            const moe = alloc.alloc(f32, S * 8 * dm) catch break :prefill;
            var off: usize = 0;
            inline for (.{ .{ "pf_x", dm }, .{ "pf_xb", dm }, .{ "pf_in", 3 * dm }, .{ "pf_q", dm }, .{ "pf_o", dm }, .{ "pf_d", dm } }) |f| {
                @field(s, f[0]) = buf[off..][0 .. S * f[1]];
                off += S * f[1];
            }
            s.pf_k = buf[off..][0 .. S * kv];
            off += S * kv;
            s.pf_v = buf[off..][0 .. S * kv];
            off += S * kv;
            s.pf_hb = buf[off..][0 .. S * ff];
            off += S * ff;
            s.pf_hb2 = buf[off..][0 .. S * ff];
            s.pf_moe = moe;
        }
        return s;
    }

    pub fn resetTiming(self: *Session) void {
        self.prefill_cycles = 0;
        self.prefill_tokens = 0;
        self.layer_cycles = 0;
        self.head_cycles = 0;
        self.head_calls = 0;
        self.shortconv_cycles = 0;
        self.attn_cycles = 0;
        self.moe_cycles = 0;
        self.dense_ffn_cycles = 0;
        self.moe_dispatches = 0;
        @memset(&self.moe_expert_hits, 0);
        @memset(&self.moe_layer_top1, 255);
    }

    pub fn reset(self: *Session) void {
        self.pos = 0;
        self.phase = .idle;
        self.resetTiming();
        if (self.conv_states.len > 0) @memset(self.conv_states, 0);
        if (self.ssm_states.len > 0) @memset(self.ssm_states, 0);
        if (self.shortconv_states.len > 0) @memset(self.shortconv_states, 0);
        // KV cache is not cleared: attention only reads positions already written this pass
        // (causal: <= pos; bidirectional: 0..S-1 written before attention). Clearing it was a
        // 1 GB memset per LLaDA request (~210 ms) and ~400 MB per Reese request.
    }

    /// Captures the active prefix KV-cache, convolution and SSM state into a snapshot.
    /// Fails if pos exceeds snap.max_pos: a truncated KV copy would not match the recurrent state.
    pub fn snapshot(self: *const Session, snap: *SessionSnapshot) error{SnapshotTooSmall}!void {
        if (self.pos > snap.max_pos) return error.SnapshotTooSmall;
        const copy_pos = self.pos;
        snap.pos = copy_pos;

        if (snap.shortconv_states.len > 0 and self.shortconv_states.len >= snap.shortconv_states.len) {
            @memcpy(snap.shortconv_states, self.shortconv_states[0..snap.shortconv_states.len]);
        }
        if (snap.ssm_states.len > 0 and self.ssm_states.len >= snap.ssm_states.len) {
            @memcpy(snap.ssm_states, self.ssm_states[0..snap.ssm_states.len]);
        }
        if (snap.conv_states.len > 0 and self.conv_states.len >= snap.conv_states.len) {
            @memcpy(snap.conv_states, self.conv_states[0..snap.conv_states.len]);
        }

        const kv_dim = snap.kv_dim;
        for (0..snap.n_kv_layers) |i| {
            const src_off = self.kv_base[i] * kv_dim;
            const dst_off = i * snap.max_pos * kv_dim;
            const n_elements = @min(copy_pos, self.kv_cap[i]) * kv_dim;
            if (n_elements > 0) {
                @memcpy(snap.key_cache[dst_off .. dst_off + n_elements], self.key_cache[src_off .. src_off + n_elements]);
                @memcpy(snap.val_cache[dst_off .. dst_off + n_elements], self.val_cache[src_off .. src_off + n_elements]);
            }
        }
        if (snap.logits.len > 0 and self.logits.len >= snap.logits.len) {
            @memcpy(snap.logits, self.logits[0..snap.logits.len]);
        }
    }

    /// Restores session state from a snapshot without clearing or recalculating prefix tokens.
    pub fn restore(self: *Session, snap: *const SessionSnapshot) void {
        self.pos = snap.pos;
        self.phase = .idle;
        self.layer_idx = 0;
        self.resetTiming();

        if (snap.shortconv_states.len > 0 and self.shortconv_states.len >= snap.shortconv_states.len) {
            @memcpy(self.shortconv_states[0..snap.shortconv_states.len], snap.shortconv_states);
        }
        if (snap.ssm_states.len > 0 and self.ssm_states.len >= snap.ssm_states.len) {
            @memcpy(self.ssm_states[0..snap.ssm_states.len], snap.ssm_states);
        }
        if (snap.conv_states.len > 0 and self.conv_states.len >= snap.conv_states.len) {
            @memcpy(self.conv_states[0..snap.conv_states.len], snap.conv_states);
        }

        const kv_dim = snap.kv_dim;
        for (0..snap.n_kv_layers) |i| {
            const dst_off = self.kv_base[i] * kv_dim;
            const src_off = i * snap.max_pos * kv_dim;
            const n_elements = @min(snap.pos, self.kv_cap[i]) * kv_dim;
            if (n_elements > 0) {
                @memcpy(self.key_cache[dst_off .. dst_off + n_elements], snap.key_cache[src_off .. src_off + n_elements]);
                @memcpy(self.val_cache[dst_off .. dst_off + n_elements], snap.val_cache[src_off .. src_off + n_elements]);
            }
        }
        if (snap.logits.len > 0 and self.logits.len >= snap.logits.len) {
            @memcpy(self.logits[0..snap.logits.len], snap.logits);
        }
    }

    /// Element offset of position `p` in attention layer `ai`'s K/V region (ring for LFM3 SWA layers).
    inline fn kvOff(self: *const Session, ai: usize, p: usize) usize {
        return (self.kv_base[ai] + p % self.kv_cap[ai]) * self.m.cfg.kvDim();
    }

    /// Starts a forward pass for `token` at the current position.
    pub fn begin(self: *Session, token: u32) error{ContextFull}!void {
        if (self.pos >= self.m.cfg.ctx) return error.ContextFull;
        self.token = token;
        self.phase = .embed;
        self.layer_idx = 0;
    }

    /// Advances the pass by one unit (embedding, one layer, or the output head).
    /// Returns true once `logits` holds the result for this position.
    pub fn step(self: *Session, compute_logits: bool) bool {
        const m = self.m;
        const c = m.cfg;
        switch (self.phase) {
            .idle => return true,
            .embed => {
                const t0 = cpuid.CpuFeatures.rdtsc();
                dequantRow(m.tok_embd, self.token, self.x);
                if (m.token_embd_norm) |ten| {
                    rmsNorm(self.xb, self.x, ten, c.rms_eps);
                    @memcpy(self.x, self.xb);
                }
                _ = checkNan(self.x, 999, "embed");
                if (self.pos == 0) {
                    var s: f32 = 0;
                    for (self.x) |v| s += v * v;
                    diag_embd_norm = @sqrt(s);
                }
                self.phase = if (c.n_layer > 0) .layer else .head;
                const dt = cpuid.CpuFeatures.rdtsc() -% t0;
                if (compute_logits) self.layer_cycles +%= dt else self.prefill_cycles +%= dt;
            },
            .layer => {
                const t0 = cpuid.CpuFeatures.rdtsc();
                if (m.pager) |p| {
                    p.activate(self.layer_idx, &m.layers[self.layer_idx]);
                }
                self.forwardLayer(self.layer_idx);
                if (m.pager) |p| {
                    p.onLayerComplete(self.layer_idx);
                }
                _ = checkNan(self.x, @intCast(self.layer_idx), "layer_out");
                if (self.pos == 0) {
                    var s_all: f32 = 0;
                    for (self.x) |v| s_all += v * v;
                    if (self.layer_idx < 64) diag_layer_norms[self.layer_idx] = @sqrt(s_all);

                    if (self.layer_idx == 0) {
                        diag_l0_norm = @sqrt(s_all);
                        diag_l0_v0 = self.x[0];
                        diag_l0_v1 = self.x[1];
                        diag_l0_v2 = self.x[2];
                        diag_l0_v3 = self.x[3];
                        diag_l0_v4 = self.x[4];
                    } else if (self.layer_idx == 1) {
                        var s: f32 = 0;
                        for (self.x) |v| s += v * v;
                        diag_l1_norm = @sqrt(s);
                    } else if (self.layer_idx == 2) {
                        var s: f32 = 0;
                        for (self.x) |v| s += v * v;
                        diag_l2_norm = @sqrt(s);
                    } else if (self.layer_idx == 3) {
                        var s: f32 = 0;
                        for (self.x) |v| s += v * v;
                        diag_l3_norm = @sqrt(s);
                    } else if (self.layer_idx == 31) {
                        var s: f32 = 0;
                        for (self.x) |v| s += v * v;
                        diag_l31_norm = @sqrt(s);
                    } else if (self.layer_idx == 63) {
                        var s: f32 = 0;
                        for (self.x) |v| s += v * v;
                        diag_l63_norm = @sqrt(s);
                    }
                }
                self.layer_idx += 1;
                if (self.layer_idx == c.n_layer) {
                    if (m.cfg.is_lfm and !reese_lfm.bypass) {
                        reese_lfm.ensureInit();
                        reese_lfm.global_reese.plasticity.forwardAdd(self.x, self.x);
                    }
                    self.phase = .head;
                }
                const dt = cpuid.CpuFeatures.rdtsc() -% t0;
                if (compute_logits) self.layer_cycles +%= dt else self.prefill_cycles +%= dt;
            },
            .head => {
                if (compute_logits) {
                    const t0 = cpuid.CpuFeatures.rdtsc();
                    rmsNorm(self.xb, self.x, m.output_norm, c.rms_eps);
                    _ = checkNan(self.xb, 998, "head_norm");
                    var s: f32 = 0;
                    for (self.xb) |v| s += v * v;
                    diag_hn_norm = @sqrt(s);
                    diag_hn_v0 = self.xb[0];
                    diag_hn_v1 = self.xb[1];
                    diag_hn_v2 = self.xb[2];
                    diag_hn_v3 = self.xb[3];
                    diag_hn_v4 = self.xb[4];
                    matvec(self.logits, m.output, self.xb);
                    _ = checkNan(self.logits, 997, "head_logits");
                    self.head_cycles +%= cpuid.CpuFeatures.rdtsc() -% t0;
                    self.head_calls += 1;
                } else {
                    self.prefill_tokens += 1;
                }
                self.pos += 1;
                self.phase = .idle;
                return true;
            },
        }
        return false;
    }

    /// Runs a complete forward pass.
    pub fn forward(self: *Session, token: u32, compute_logits: bool) error{ContextFull}!void {
        try self.begin(token);
        while (!self.step(compute_logits)) {}
    }

    /// Runs a batched forward pass over S tokens (S <= 4) in a single pass across weights in DRAM.
    pub fn forwardBatch(self: *Session, tokens: []const u32, compute_logits: bool) error{ContextFull}!void {
        const S = tokens.len;
        if (S == 0) return;
        if (S == 1) return self.forward(tokens[0], compute_logits);
        if (self.pos + S > self.m.cfg.ctx) return error.ContextFull;

        if (self.m.cfg.is_qwen35 or self.m.cfg.is_qwen3 or self.m.cfg.is_lfm or self.m.cfg.n_experts > 0 or self.m.layers[0].is_ssm or S > 4) {
            for (tokens, 0..) |tok, i| {
                const want = compute_logits and (i == S - 1);
                try self.forward(tok, want);
            }
            return;
        }

        const m = self.m;
        const c = m.cfg;
        const kv_dim = c.kvDim();
        const hd = c.head_dim;
        const group = c.n_head / c.n_kv_head;
        const scale = 1.0 / @sqrt(@as(f32, @floatFromInt(hd)));

        // 1. Embedding lookup for all S tokens
        for (tokens, 0..) |tok, t| {
            dequantRow(m.tok_embd, tok, self.batch_x[t * c.d_model .. (t + 1) * c.d_model]);
        }

        // 2. Transformer layers
        for (m.layers, 0..) |l, li| {
            // A. Attention RMSNorm
            for (0..S) |t| {
                rmsNorm(self.batch_xb[t * c.d_model .. (t + 1) * c.d_model], self.batch_x[t * c.d_model .. (t + 1) * c.d_model], l.attn_norm, c.rms_eps);
            }

            // B. Q, K, V projections via matvecSeq
            matvecSeq(self.batch_q[0 .. S * c.d_model], l.wq, self.batch_xb[0 .. S * c.d_model], S);
            matvecSeq(self.batch_k[0 .. S * kv_dim], l.wk, self.batch_xb[0 .. S * c.d_model], S);
            matvecSeq(self.batch_v[0 .. S * kv_dim], l.wv, self.batch_xb[0 .. S * c.d_model], S);

            if (l.bq) |b| for (0..S) |t| addBias(self.batch_q[t * c.d_model .. (t + 1) * c.d_model], b);
            if (l.bk) |b| for (0..S) |t| addBias(self.batch_k[t * kv_dim .. (t + 1) * kv_dim], b);
            if (l.bv) |b| for (0..S) |t| addBias(self.batch_v[t * kv_dim .. (t + 1) * kv_dim], b);

            const layer_off = li * c.ctx * kv_dim;

            // C. RoPE & KV-Cache store
            for (0..S) |t| {
                const curr_pos = self.pos + t;
                const qt = self.batch_q[t * c.d_model .. (t + 1) * c.d_model];
                const kt = self.batch_k[t * kv_dim .. (t + 1) * kv_dim];
                const vt = self.batch_v[t * kv_dim .. (t + 1) * kv_dim];

                rope(qt, c.n_head, hd, curr_pos, c.rope_base, c.rope_neox);
                rope(kt, c.n_kv_head, hd, curr_pos, c.rope_base, c.rope_neox);

                @memcpy(self.key_cache[layer_off + curr_pos * kv_dim ..][0..kv_dim], kt);
                @memcpy(self.val_cache[layer_off + curr_pos * kv_dim ..][0..kv_dim], vt);
            }

            // D. Causal Attention
            for (0..S) |t| {
                const curr_pos = self.pos + t;
                const qt = self.batch_q[t * c.d_model .. (t + 1) * c.d_model];
                const out_t = self.batch_xb2[t * c.d_model .. (t + 1) * c.d_model];
                @memset(out_t, 0);

                for (0..c.n_head) |h| {
                    const qh = qt[h * hd .. (h + 1) * hd];
                    const kvh = h / group;
                    const att = self.att[h * c.ctx ..][0 .. curr_pos + 1];
                    for (0..curr_pos + 1) |past_p| {
                        const k_past = self.key_cache[layer_off + past_p * kv_dim + kvh * hd ..][0..hd];
                        att[past_p] = dot(qh, k_past) * scale;
                    }
                    softmax(att);
                    const out_h = out_t[h * hd .. (h + 1) * hd];
                    for (0..curr_pos + 1) |past_p| {
                        const v_past = self.val_cache[layer_off + past_p * kv_dim + kvh * hd ..][0..hd];
                        const a = att[past_p];
                        for (out_h, v_past) |*o, vv| o.* += a * vv;
                    }
                }
            }

            // E. Output projection via matvecSeq + Residual
            matvecSeq(self.batch_xb[0 .. S * c.d_model], l.wo, self.batch_xb2[0 .. S * c.d_model], S);
            for (0..S) |t| {
                const xt = self.batch_x[t * c.d_model .. (t + 1) * c.d_model];
                const xbt = self.batch_xb[t * c.d_model .. (t + 1) * c.d_model];
                for (xt, xbt) |*xi, d| xi.* += d;
            }

            // F. SwiGLU FFN via matvecSeq
            for (0..S) |t| {
                rmsNorm(self.batch_xb[t * c.d_model .. (t + 1) * c.d_model], self.batch_x[t * c.d_model .. (t + 1) * c.d_model], l.ffn_norm, c.rms_eps);
            }

            matvecSeq(self.batch_hb[0 .. S * c.d_ff], l.w_gate, self.batch_xb[0 .. S * c.d_model], S);
            matvecSeq(self.batch_hb2[0 .. S * c.d_ff], l.w_up, self.batch_xb[0 .. S * c.d_model], S);

            for (0..S) |t| {
                const hbt = self.batch_hb[t * c.d_ff .. (t + 1) * c.d_ff];
                const hb2t = self.batch_hb2[t * c.d_ff .. (t + 1) * c.d_ff];
                swigluVectorized(hbt, hb2t);
            }

            matvecSeq(self.batch_xb[0 .. S * c.d_model], l.w_down, self.batch_hb[0 .. S * c.d_ff], S);
            for (0..S) |t| {
                const xt = self.batch_x[t * c.d_model .. (t + 1) * c.d_model];
                const xbt = self.batch_xb[t * c.d_model .. (t + 1) * c.d_model];
                for (xt, xbt) |*xi, d| xi.* += d;
            }
        }

        // 3. Final Norm and Output Logits via matvecSeq
        if (compute_logits) {
            for (0..S) |t| {
                if (m.cfg.is_lfm and !reese_lfm.bypass) {
                    reese_lfm.ensureInit();
                    const xt = self.batch_x[t * c.d_model .. (t + 1) * c.d_model];
                    reese_lfm.global_reese.plasticity.forwardAdd(xt, xt);
                }
                rmsNorm(self.batch_xb[t * c.d_model .. (t + 1) * c.d_model], self.batch_x[t * c.d_model .. (t + 1) * c.d_model], m.output_norm, c.rms_eps);
            }
            matvecSeq(self.batch_logits[0 .. S * c.vocab], m.output, self.batch_xb[0 .. S * c.d_model], S);
            @memcpy(self.logits[0..c.vocab], self.batch_logits[(S - 1) * c.vocab .. S * c.vocab]);
        }

        self.pos += S;
        self.phase = .idle;
    }

    const SeqOp = enum { attn_norm, rope_kv, wo_resid_norm, swiglu, resid, head_norm };
    const SeqOpCtx = struct { s: *Session, l: *const Layer, op: SeqOp, t0: usize, layer_off: usize };

    /// One token (chunk index i) of a forwardSeqBidir per-token step; pure per token, so the
    /// pool can run tokens in parallel.
    fn seqOpWork(ctx: ?*anyopaque, i: usize) void {
        const o: *const SeqOpCtx = @ptrCast(@alignCast(ctx.?));
        const s = o.s;
        const c = s.m.cfg;
        const d = c.d_model;
        const kv_dim = c.kvDim();
        const p = o.t0 + i;
        const x = s.seq_x[p * d ..][0..d];
        const xb = s.batch_xb[i * d ..][0..d];
        switch (o.op) {
            .attn_norm => rmsNorm(xb, x, o.l.attn_norm, c.rms_eps),
            .rope_kv => {
                const kt = s.batch_k[i * kv_dim ..][0..kv_dim];
                rope(s.seq_q[p * d ..][0..d], c.n_head, c.head_dim, p, c.rope_base, c.rope_neox);
                rope(kt, c.n_kv_head, c.head_dim, p, c.rope_base, c.rope_neox);
                @memcpy(s.key_cache[o.layer_off + p * kv_dim ..][0..kv_dim], kt);
                @memcpy(s.val_cache[o.layer_off + p * kv_dim ..][0..kv_dim], s.batch_v[i * kv_dim ..][0..kv_dim]);
            },
            .wo_resid_norm => {
                for (x, xb) |*xi, v| xi.* += v;
                rmsNorm(xb, x, o.l.ffn_norm, c.rms_eps);
            },
            .swiglu => swigluVectorized(s.batch_hb[i * c.d_ff ..][0..c.d_ff], s.batch_hb2[i * c.d_ff ..][0..c.d_ff]),
            .resid => for (x, xb) |*xi, v| {
                xi.* += v;
            },
            .head_norm => rmsNorm(xb, x, s.m.output_norm, c.rms_eps),
        }
    }

    fn perToken(self: *Session, l: *const Layer, op: SeqOp, t0: usize, n: usize, layer_off: usize) void {
        var ctx = SeqOpCtx{ .s = self, .l = l, .op = op, .t0 = t0, .layer_off = layer_off };
        if (pool) |p| {
            var pt = PTokenCtx{ .ctx = @ptrCast(&ctx), .work = &seqOpWork, .n = n };
            var job = MatvecJob{ .out = &[_]f32{}, .w = .{ .typ = .f32, .ne0 = 0, .ne1 = 0, .data = &[_]u8{} }, .x = &[_]f32{}, .ptoken = &pt };
            p.run(p.ctx, &job);
        } else for (0..n) |i| seqOpWork(@ptrCast(&ctx), i);
    }

    /// matvecSeq, or reuse an already-quantized Q8_0 input when the weight is Q8_0.
    fn mvShared(out: []f32, w: Tensor, x: []const f32, n: usize, q: ?Q8Seq) void {
        if (q) |qq| {
            if (w.typ == .q8_0) return matvecPreQuantQ8Seq(out, w, x, qq.xq, qq.xs, n);
            if (w.typ == .q8_0_rp) return matvecQ8Rp(out, w, qq, n);
        }
        matvecSeq(out, w, x, n);
    }

    /// Full-sequence forward for non-causal models (LLaDA): every position attends to every
    /// position, so nothing carries over between calls. Calls `on_logits(pos, logits)` for each
    /// pos >= logits_from. Projections run in chunks of SEQ_CHUNK (one weight sweep per chunk).
    pub fn forwardSeqBidir(self: *Session, tokens: []const u32, logits_from: usize, on_logits: *const fn (usize, []const f32) void, yield: *const fn () void) error{ContextFull}!void {
        const m = self.m;
        const c = m.cfg;
        const S = tokens.len;
        const d = c.d_model;
        if (S == 0 or S > c.ctx or self.seq_x.len < S * d) return error.ContextFull;
        const kv_dim = c.kvDim();
        const hd = c.head_dim;
        const group = c.n_head / c.n_kv_head;
        const scale = 1.0 / @sqrt(@as(f32, @floatFromInt(hd)));

        for (tokens, 0..) |tok, t| dequantRow(m.tok_embd, tok, self.seq_x[t * d ..][0..d]);

        for (m.layers) |l| {
            const layer_off = l.attn_idx * c.ctx * kv_dim;

            var tsc = cpuid.CpuFeatures.rdtsc();
            // Q for every position into seq_q; K, V into the KV cache.
            var t0: usize = 0;
            while (t0 < S) : (t0 += SEQ_CHUNK) {
                const n = @min(SEQ_CHUNK, S - t0);
                self.perToken(&l, .attn_norm, t0, n, layer_off);
                const xb = self.batch_xb[0 .. n * d];
                const qkv_q: ?Q8Seq = if ((l.wq.typ == .q8_0 or l.wq.typ == .q8_0_rp) and d % 32 == 0) quantizeSeqQ8(xb, n, d) else null;
                mvShared(self.seq_q[t0 * d ..][0 .. n * d], l.wq, xb, n, qkv_q);
                mvShared(self.batch_k[0 .. n * kv_dim], l.wk, xb, n, qkv_q);
                mvShared(self.batch_v[0 .. n * kv_dim], l.wv, xb, n, qkv_q);
                self.perToken(&l, .rope_kv, t0, n, layer_off);
            }
            seq_cycles[0] +%= cpuid.CpuFeatures.rdtsc() -% tsc;
            tsc = cpuid.CpuFeatures.rdtsc();

            // Bidirectional attention over all S positions. Each head's output overwrites its own
            // q slice in seq_q, which is safe because the scores are done before the write.
            // ponytail: attnWorker's score buffer caps S at 512; longer canvases use the 1-core loop.
            if (pool != null and S <= 512 and c.n_kv_head == c.n_head) {
                var ctx = AttnCtx{ .q = self.seq_q[0 .. S * d], .k = self.key_cache[layer_off..][0 .. S * kv_dim], .v = self.val_cache[layer_off..][0 .. S * kv_dim], .out = self.seq_q[0 .. S * d], .seq = S, .nh = c.n_head, .hd = hd };
                var job = MatvecJob{ .out = self.seq_q[0 .. S * d], .w = .{ .typ = .f32, .ne0 = 0, .ne1 = 0, .data = &[_]u8{} }, .x = &[_]f32{}, .attn = &ctx };
                pool.?.run(pool.?.ctx, &job);
            } else for (0..S) |p| {
                for (0..c.n_head) |h| {
                    const qh = self.seq_q[p * d + h * hd ..][0..hd];
                    const kvh = h / group;
                    const att = self.att[h * c.ctx ..][0..S];
                    for (0..S) |t| att[t] = dot(qh, self.key_cache[layer_off + t * kv_dim + kvh * hd ..][0..hd]) * scale;
                    softmax(att);
                    @memset(qh, 0);
                    for (0..S) |t| {
                        const vt = self.val_cache[layer_off + t * kv_dim + kvh * hd ..][0..hd];
                        for (qh, vt) |*o, vv| o.* += att[t] * vv;
                    }
                }
            }
            seq_cycles[1] +%= cpuid.CpuFeatures.rdtsc() -% tsc;
            tsc = cpuid.CpuFeatures.rdtsc();

            // Output projection, residual, SwiGLU FFN, residual.
            t0 = 0;
            while (t0 < S) : (t0 += SEQ_CHUNK) {
                const n = @min(SEQ_CHUNK, S - t0);
                matvecSeq(self.batch_xb[0 .. n * d], l.wo, self.seq_q[t0 * d ..][0 .. n * d], n);
                self.perToken(&l, .wo_resid_norm, t0, n, layer_off);
                const xb = self.batch_xb[0 .. n * d];
                const gu_q: ?Q8Seq = if ((l.w_gate.typ == .q8_0 or l.w_gate.typ == .q8_0_rp) and d % 32 == 0) quantizeSeqQ8(xb, n, d) else null;
                mvShared(self.batch_hb[0 .. n * c.d_ff], l.w_gate, xb, n, gu_q);
                mvShared(self.batch_hb2[0 .. n * c.d_ff], l.w_up, xb, n, gu_q);
                self.perToken(&l, .swiglu, t0, n, layer_off);
                const hb = self.batch_hb[0 .. n * c.d_ff];
                const down_q: ?Q8Seq = if ((l.w_down.typ == .q8_0 or l.w_down.typ == .q8_0_rp) and c.d_ff % 32 == 0) quantizeSeqQ8(hb, n, c.d_ff) else null;
                mvShared(self.batch_xb[0 .. n * d], l.w_down, hb, n, down_q);
                self.perToken(&l, .resid, t0, n, layer_off);
            }
            seq_cycles[2] +%= cpuid.CpuFeatures.rdtsc() -% tsc;
            yield();
        }

        // Output head; no logit shift (pos predicts pos).
        const tsc_head = cpuid.CpuFeatures.rdtsc();
        defer seq_cycles[3] +%= cpuid.CpuFeatures.rdtsc() -% tsc_head;
        var t0: usize = logits_from;
        while (t0 < S) : (t0 += SEQ_CHUNK) {
            const n = @min(SEQ_CHUNK, S - t0);
            self.perToken(&m.layers[0], .head_norm, t0, n, 0);
            matvecSeq(self.batch_logits[0 .. n * c.vocab], m.output, self.batch_xb[0 .. n * d], n);
            for (0..n) |i| on_logits(t0 + i, self.batch_logits[i * c.vocab ..][0..c.vocab]);
        }
    }

    pub const BatchVerifyResult = struct { match: bool, max_diff: f32, single_ms: u64, batch_ms: u64 };

    pub fn verifyForwardBatch(self: *Session) BatchVerifyResult {
        const test_toks = [_]u32{ 151644, 872, 198, 279 };
        const v = self.m.cfg.vocab;
        self.reset();
        const t0 = cpuid.CpuFeatures.getMonotonicMs();
        self.forwardBatch(&test_toks, true) catch return .{ .match = false, .max_diff = -1, .single_ms = 0, .batch_ms = 0 };
        const batch_ms = cpuid.CpuFeatures.getMonotonicMs() -% t0;

        self.reset();
        const t1 = cpuid.CpuFeatures.getMonotonicMs();
        for (test_toks) |t| {
            self.forward(t, true) catch return .{ .match = false, .max_diff = -1, .single_ms = 0, .batch_ms = 0 };
        }
        const single_ms = cpuid.CpuFeatures.getMonotonicMs() -% t1;

        var max_d: f32 = 0;
        const batch_last = self.batch_logits[3 * v .. 4 * v];
        for (0..v) |i| {
            const d = @abs(self.logits[i] - batch_last[i]);
            if (d > max_d) max_d = d;
        }
        return .{
            .match = (max_d < 1e-3),
            .max_diff = max_d,
            .single_ms = single_ms,
            .batch_ms = batch_ms,
        };
    }

    /// LFM2 prompt prefill of up to SEQ_CHUNK tokens without logits: every weight matrix (and each
    /// routed expert) is swept once per chunk instead of once per token. Same math as calling
    /// `forward(tok, false)` per token, up to float summation order. Yields after each layer.
    pub fn prefillLfm(self: *Session, tokens: []const u32, yield: *const fn () void) error{ContextFull}!void {
        const S = tokens.len;
        if (S == 0) return;
        if (self.pos + S > self.m.cfg.ctx) return error.ContextFull;
        if (S == 1 or S > SEQ_CHUNK or self.pf_x.len == 0) {
            for (tokens) |tok| try self.forward(tok, false);
            return;
        }
        const t0 = cpuid.CpuFeatures.rdtsc();
        const m = self.m;
        const c = m.cfg;
        const dm = c.d_model;
        for (tokens, 0..) |tok, t| {
            const xt = self.pf_x[t * dm ..][0..dm];
            dequantRow(m.tok_embd, tok, xt);
            if (m.token_embd_norm) |ten| {
                rmsNorm(self.xb, xt, ten, c.rms_eps);
                @memcpy(xt, self.xb);
            }
        }
        for (m.layers, 0..) |l, li| {
            if (m.pager) |p| p.activate(li, &m.layers[li]);
            if (l.is_shortconv) self.pfShortConv(li, S) else self.pfAttn(li, S);
            self.pfFfn(li, S);
            if (m.pager) |p| p.onLayerComplete(li);
            yield();
        }
        @memcpy(self.x, self.pf_x[(S - 1) * dm ..][0..dm]);
        self.pos += S;
        self.prefill_tokens += S;
        self.prefill_cycles +%= cpuid.CpuFeatures.rdtsc() -% t0;
    }

    fn pfNorm(self: *Session, w: Tensor, S: usize) void {
        const dm = self.m.cfg.d_model;
        for (0..S) |t| rmsNorm(self.pf_xb[t * dm ..][0..dm], self.pf_x[t * dm ..][0..dm], w, self.m.cfg.rms_eps);
    }

    fn pfResidual(self: *Session, S: usize) void {
        for (self.pf_x[0 .. S * self.m.cfg.d_model], self.pf_d[0 .. S * self.m.cfg.d_model]) |*xi, d| xi.* += d;
    }

    /// Batched forwardShortConvLayer: projections batched, the conv state advances token by token.
    fn pfShortConv(self: *Session, li: usize, S: usize) void {
        const t_sc0 = cpuid.CpuFeatures.rdtsc();
        const c = self.m.cfg;
        const l = self.m.layers[li];
        const dm = c.d_model;
        self.pfNorm(l.attn_norm, S);
        matvecSeq(self.pf_in[0 .. S * 3 * dm], l.shortconv_in.?, self.pf_xb[0 .. S * dm], S);
        const conv_w: [*]const f32 = @ptrCast(@alignCast(l.shortconv_conv.?.data.ptr));
        const taps = @max(c.conv_taps, 2);
        const state_len = taps - 1;
        const state_base = li * state_len * dm;
        for (0..S) |t| {
            const in = self.pf_in[t * 3 * dm ..][0 .. 3 * dm];
            const out = self.pf_o[t * dm ..][0..dm];
            for (0..dm) |ch| {
                const h = in[ch] * in[2 * dm + ch];
                const sbase = state_base + ch * state_len;
                var conv_out: f32 = h * conv_w[ch * taps + taps - 1];
                for (0..state_len) |j| {
                    conv_out += self.shortconv_states[sbase + j] * conv_w[ch * taps + j];
                }
                for (0..state_len - 1) |j| {
                    self.shortconv_states[sbase + j] = self.shortconv_states[sbase + j + 1];
                }
                self.shortconv_states[sbase + state_len - 1] = h;
                const val = in[dm + ch] * conv_out;
                out[ch] = if (std.math.isNan(val) or std.math.isInf(val)) 0.0 else std.math.clamp(val, -65500.0, 65500.0);
            }
        }
        matvecSeq(self.pf_d[0 .. S * dm], l.shortconv_out.?, self.pf_o[0 .. S * dm], S);
        // Sandwich norm: the block output is normed before the residual add (LFM3)
        if (l.post_attn_norm) |pn| {
            for (0..S) |t| {
                rmsNorm(self.pf_o[t * dm ..][0..dm], self.pf_d[t * dm ..][0..dm], pn, c.rms_eps);
            }
            @memcpy(self.pf_d[0 .. S * dm], self.pf_o[0 .. S * dm]);
        }
        self.pfResidual(S);
        self.shortconv_cycles +%= cpuid.CpuFeatures.rdtsc() -% t_sc0;
    }

    /// Batched forwardStandardAttnLayer: Q/K/V/O batched; RoPE, KV store and causal attention per token.
    fn pfAttn(self: *Session, li: usize, S: usize) void {
        const t_attn0 = cpuid.CpuFeatures.rdtsc();
        const c = self.m.cfg;
        const l = self.m.layers[li];
        const dm = c.d_model;
        const kv_dim = c.kvDim();
        const hd = c.head_dim;
        self.pfNorm(l.attn_norm, S);
        matvecSeq(self.pf_q[0 .. S * dm], l.wq, self.pf_xb[0 .. S * dm], S);
        matvecSeq(self.pf_k[0 .. S * kv_dim], l.wk, self.pf_xb[0 .. S * dm], S);
        matvecSeq(self.pf_v[0 .. S * kv_dim], l.wv, self.pf_xb[0 .. S * dm], S);
        for (0..S) |t| {
            const q = self.pf_q[t * dm ..][0..dm];
            const k = self.pf_k[t * kv_dim ..][0..kv_dim];
            const v = self.pf_v[t * kv_dim ..][0..kv_dim];
            if (l.bq) |b| addBias(q, b);
            if (l.bk) |b| addBias(k, b);
            if (l.bv) |b| addBias(v, b);
            if (l.q_norm) |qn| for (0..c.n_head) |h| {
                const qh = q[h * hd ..][0..hd];
                rmsNorm(self.head_norm_buf[0..hd], qh, qn, c.rms_eps);
                @memcpy(qh, self.head_norm_buf[0..hd]);
            };
            if (l.k_norm) |kn| for (0..c.n_kv_head) |h| {
                const kh = k[h * hd ..][0..hd];
                rmsNorm(self.head_norm_buf[0..hd], kh, kn, c.rms_eps);
                @memcpy(kh, self.head_norm_buf[0..hd]);
            };
            // Sliding window layers use their own rope base (LFM3: 10000).
            const rope_freq = if (l.is_swa) c.rope_base_swa else c.rope_base;
            ropePairs(q, c.n_head, hd, l.rope_pairs, self.pos + t, rope_freq, c.rope_neox);
            ropePairs(k, c.n_kv_head, hd, l.rope_pairs, self.pos + t, rope_freq, c.rope_neox);
            @memcpy(self.key_cache[self.kvOff(l.attn_idx, self.pos + t)..][0..kv_dim], k);
            @memcpy(self.val_cache[self.kvOff(l.attn_idx, self.pos + t)..][0..kv_dim], v);
        }
        // One pool task per head (each owns att[h * ctx ..]); same arithmetic as the serial loop.
        var at = PfAttnCtx{ .s = self, .S = S, .li = li };
        if (pool) |p| {
            var pt = PTokenCtx{ .ctx = @ptrCast(&at), .work = &pfAttnHead, .n = c.n_head };
            var job = MatvecJob{ .out = &[_]f32{}, .w = .{ .typ = .f32, .ne0 = 0, .ne1 = 0, .data = &[_]u8{} }, .x = &[_]f32{}, .ptoken = &pt };
            p.run(p.ctx, &job);
        } else for (0..c.n_head) |h| pfAttnHead(@ptrCast(&at), h);
        // Headwise sigmoid gate on the attention output (LFM3 attn_gate.weight)
        if (l.attn_gate) |ag| {
            var gate_vals: [64]f32 = undefined;
            for (0..S) |t| {
                const gates = gate_vals[0..c.n_head];
                matvec(gates, ag, self.pf_xb[t * dm ..][0..dm]);
                for (0..c.n_head) |h| {
                    const g = sigmoid(gates[h]);
                    const out = self.pf_o[t * dm + h * hd ..][0..hd];
                    for (out) |*o| o.* *= g;
                }
            }
        }
        matvecSeq(self.pf_d[0 .. S * dm], l.wo, self.pf_o[0 .. S * dm], S);
        // Sandwich norm: the block output is normed before the residual add (LFM3)
        if (l.post_attn_norm) |pn| {
            for (0..S) |t| {
                rmsNorm(self.pf_o[t * dm ..][0..dm], self.pf_d[t * dm ..][0..dm], pn, c.rms_eps);
            }
            @memcpy(self.pf_d[0 .. S * dm], self.pf_o[0 .. S * dm]);
        }
        self.pfResidual(S);
        self.attn_cycles +%= cpuid.CpuFeatures.rdtsc() -% t_attn0;
    }

    const PfAttnCtx = struct { s: *Session, S: usize, li: usize };

    /// Causal GQA attention of head `h` for every token of the prefill chunk.
    fn pfAttnHead(ctx: ?*anyopaque, h: usize) void {
        const a: *const PfAttnCtx = @ptrCast(@alignCast(ctx));
        const self = a.s;
        const c = self.m.cfg;
        const l = self.m.layers[a.li];
        const dm = c.d_model;
        const hd = c.head_dim;
        const kvh = h / (c.n_head / c.n_kv_head);
        const scale = 1.0 / @sqrt(@as(f32, @floatFromInt(hd)));
        for (0..a.S) |t| {
            const p = self.pos + t;
            const start_t: usize = if (l.is_swa and p >= c.sliding_window) (p + 1 - c.sliding_window) else 0;
            const active_len = p + 1 - start_t;
            const qh = self.pf_q[t * dm + h * hd ..][0..hd];
            const att = self.att[h * c.ctx ..][0..active_len];
            for (start_t..p + 1, 0..) |j, idx| att[idx] = dot(qh, self.key_cache[self.kvOff(l.attn_idx, j) + kvh * hd ..][0..hd]) * scale;
            softmax(att);
            const out = self.pf_o[t * dm + h * hd ..][0..hd];
            @memset(out, 0);
            for (start_t..p + 1, 0..) |j, idx| {
                const vt = self.val_cache[self.kvOff(l.attn_idx, j) + kvh * hd ..][0..hd];
                for (out, vt) |*o, vv| o.* += att[idx] * vv;
            }
        }
    }

    /// Batched forwardFfn. MoE: route every token, then run each chosen expert once over the
    /// tokens that picked it (gathered into pf_o). Outputs land in pf_moe per (token, rank) and are
    /// added in rank order, so the result is bit-identical to forwardFfn (near-tie routing in later
    /// layers flips on 1e-5 summation-order noise otherwise).
    fn pfFfn(self: *Session, li: usize, S: usize) void {
        const t_ffn0 = cpuid.CpuFeatures.rdtsc();
        const c = self.m.cfg;
        const l = self.m.layers[li];
        const dm = c.d_model;
        self.pfNorm(l.ffn_norm, S);
        if (!l.is_moe or c.n_experts == 0 or c.n_experts_used == 0 or c.moe_d_ff == 0) {
            const ff = l.w_gate.ne1; // per-token layout follows the tensor, as forwardFfn's matvec does
            matvecSeq(self.pf_hb[0 .. S * ff], l.w_gate, self.pf_xb[0 .. S * dm], S);
            matvecSeq(self.pf_hb2[0 .. S * ff], l.w_up, self.pf_xb[0 .. S * dm], S);
            swigluVectorized(self.pf_hb[0 .. S * ff], self.pf_hb2[0 .. S * ff]);
            matvecSeq(self.pf_d[0 .. S * dm], l.w_down, self.pf_hb[0 .. S * ff], S);
            // Sandwich norm: the FFN output is normed before the residual add (LFM3)
            if (l.post_ffw_norm) |pn| {
                for (0..S) |t| {
                    rmsNorm(self.pf_o[t * dm ..][0..dm], self.pf_d[t * dm ..][0..dm], pn, c.rms_eps);
                }
                @memcpy(self.pf_d[0 .. S * dm], self.pf_o[0 .. S * dm]);
            }
            self.pfResidual(S);
            self.dense_ffn_cycles +%= cpuid.CpuFeatures.rdtsc() -% t_ffn0;
            return;
        }
        self.moe_dispatches +%= S;
        const n_exp = @min(c.n_experts, 64);
        const top_k = @min(c.n_experts_used, 8);
        const exp_ff = c.moe_d_ff;
        var chosen: [SEQ_CHUNK][8]u8 = undefined;
        var weight: [SEQ_CHUNK][8]f32 = undefined;
        for (0..S) |t| {
            var router_logits: [64]f32 = [_]f32{0} ** 64;
            matvecLocal(router_logits[0..n_exp], l.ffn_gate_inp.?, self.pf_xb[t * dm ..][0..dm]);
            var rw: [64]f32 = [_]f32{0} ** 64;
            var score: [64]f32 = [_]f32{0} ** 64;
            for (0..n_exp) |e| {
                rw[e] = sigmoid(router_logits[e]);
                score[e] = rw[e] + if (l.exp_probs_b) |b_ten| b_ten.readFloat(e) else 0.0;
            }
            var used: [64]bool = [_]bool{false} ** 64;
            var w_sum: f32 = 0.0;
            for (0..top_k) |k| {
                var best_e: usize = 0;
                var best_score: f32 = -3.4e38;
                for (0..n_exp) |e| {
                    if (!used[e] and score[e] > best_score) {
                        best_score = score[e];
                        best_e = e;
                    }
                }
                used[best_e] = true;
                chosen[t][k] = @intCast(best_e);
                w_sum += rw[best_e];
                if (best_e < self.moe_expert_hits.len) self.moe_expert_hits[best_e] +%= 1;
            }
            const inv_sum: f32 = 1.0 / (w_sum + 1e-6);
            for (0..top_k) |k| weight[t][k] = rw[chosen[t][k]] * inv_sum;
            if (li < self.moe_layer_top1.len and top_k > 0) self.moe_layer_top1[li] = chosen[t][0];
        }
        var slot_of: [SEQ_CHUNK]u16 = undefined; // t * 8 + rank
        for (0..n_exp) |e| {
            var n: usize = 0;
            for (0..S) |t| for (0..top_k) |k| if (chosen[t][k] == e) {
                slot_of[n] = @intCast(t * 8 + k);
                @memcpy(self.pf_o[n * dm ..][0..dm], self.pf_xb[t * dm ..][0..dm]);
                n += 1;
            };
            if (n == 0) continue;
            const hb = self.pf_hb[0 .. n * exp_ff];
            const hb2 = self.pf_hb2[0 .. n * exp_ff];
            matvecSeq(hb, subTensor(l.ffn_gate_exps.?, e, exp_ff), self.pf_o[0 .. n * dm], n);
            matvecSeq(hb2, subTensor(l.ffn_up_exps.?, e, exp_ff), self.pf_o[0 .. n * dm], n);
            swigluVectorized(hb, hb2);
            matvecSeq(self.pf_d[0 .. n * dm], subTensor(l.ffn_down_exps.?, e, dm), hb, n);
            for (0..n) |j| @memcpy(self.pf_moe[@as(usize, slot_of[j]) * dm ..][0..dm], self.pf_d[j * dm ..][0..dm]);
        }
        for (0..S) |t| {
            const xt = self.pf_x[t * dm ..][0..dm];
            for (0..top_k) |k| for (xt, self.pf_moe[(t * 8 + k) * dm ..][0..dm]) |*xi, d| {
                xi.* += weight[t][k] * d;
            };
        }
        self.moe_cycles +%= cpuid.CpuFeatures.rdtsc() -% t_ffn0;
    }

    fn forwardLayer(self: *Session, li: usize) void {
        const l = self.m.layers[li];
        if (l.is_shortconv) {
            self.forwardShortConvLayer(li);
        } else if (l.is_ssm) {
            self.forwardSsmLayer(li);
        } else if (self.m.cfg.is_qwen35) {
            self.forwardQwen35AttnLayer(li);
        } else if (self.m.cfg.is_qwen3) {
            self.forwardQwen3AttnLayer(li);
        } else if (self.m.cfg.is_spark) {
            self.forwardSparkAttnLayer(li);
        } else {
            self.forwardStandardAttnLayer(li);
        }
    }

    fn forwardSparkAttnLayer(self: *Session, li: usize) void {
        const m = self.m;
        const c = m.cfg;
        const l = m.layers[li];
        const kv_dim = c.kvDim();
        const hd = c.head_dim;

        // 1. RMSNorm on input x
        rmsNorm(self.xb, self.x, l.attn_norm, c.rms_eps);

        // 2. Compute Q, K, V
        matvec(self.q, l.wq, self.xb);
        matvec(self.k, l.wk, self.xb);
        matvec(self.v, l.wv, self.xb);

        // 3. RoPE: SWA layers use rope_base_swa, Full Attention layers use rope_base
        const rope_freq = if (l.is_swa) c.rope_base_swa else c.rope_base;
        rope(self.q, c.n_head, hd, self.pos, rope_freq, c.rope_neox);
        rope(self.k, c.n_kv_head, hd, self.pos, rope_freq, c.rope_neox);

        // 4. Update KV cache
        const layer_off = l.attn_idx * c.ctx * kv_dim;
        @memcpy(self.key_cache[layer_off + self.pos * kv_dim ..][0..kv_dim], self.k);
        @memcpy(self.val_cache[layer_off + self.pos * kv_dim ..][0..kv_dim], self.v);

        // 5. Grouped-Query Attention with optional Sliding Window
        const group = c.n_head / c.n_kv_head;
        const scale = 1.0 / @sqrt(@as(f32, @floatFromInt(hd)));
        const start_t: usize = if (l.is_swa and self.pos >= c.sliding_window) (self.pos + 1 - c.sliding_window) else 0;
        const active_len = self.pos + 1 - start_t;

        for (0..c.n_head) |h| {
            const qh = self.q[h * hd ..][0..hd];
            const kvh = h / group;
            const att = self.att[h * c.ctx ..][0..active_len];
            for (start_t..self.pos + 1, 0..) |t, idx| {
                const kt = self.key_cache[layer_off + t * kv_dim + kvh * hd ..][0..hd];
                att[idx] = dot(qh, kt) * scale;
            }
            softmax(att);
            const out = self.xb2[h * hd ..][0..hd];
            @memset(out, 0);
            for (start_t..self.pos + 1, 0..) |t, idx| {
                const vt = self.val_cache[layer_off + t * kv_dim + kvh * hd ..][0..hd];
                const a = att[idx];
                for (out, vt) |*o, vv| o.* += a * vv;
            }
        }

        // 6. Headwise Sigmoid Gating (from post-attn_norm xb)
        if (l.attn_gate) |ag| {
            var gate_vals: [64]f32 = undefined;
            const gates = gate_vals[0..c.n_head];
            matvec(gates, ag, self.xb);
            for (0..c.n_head) |h| {
                const g = sigmoid(gates[h]);
                const out = self.xb2[h * hd ..][0..hd];
                for (out) |*o| o.* *= g;
            }
        }

        // 7. Output projection: from (n_head * head_dim) to d_model
        matvec(self.xb, l.wo, self.xb2[0 .. c.n_head * hd]);
        for (self.x, self.xb) |*xi, d| xi.* += d;

        // 8. GELU-gated Feed-Forward (SwiGLU with GELU activation)
        rmsNorm(self.xb, self.x, l.ffn_norm, c.rms_eps);
        matvec(self.hb, l.w_gate, self.xb);
        matvec(self.hb2, l.w_up, self.xb);
        for (self.hb, self.hb2) |*g, u| g.* = gelu(g.*) * u;
        matvec(self.xb, l.w_down, self.hb);
        for (self.x, self.xb) |*xi, d| xi.* += d;
    }

    fn forwardStandardAttnLayer(self: *Session, li: usize) void {
        const t_attn0 = cpuid.CpuFeatures.rdtsc();
        const m = self.m;
        const c = m.cfg;
        const l = m.layers[li];
        const kv_dim = c.kvDim();
        const hd = c.head_dim;

        rmsNorm(self.xb, self.x, l.attn_norm, c.rms_eps);
        _ = checkNanPos(self.xb, @intCast(li), "std_attn_norm", self.pos);
        matvec(self.q, l.wq, self.xb);
        matvec(self.k, l.wk, self.xb);
        matvec(self.v, l.wv, self.xb);
        _ = checkNanPos(self.q, @intCast(li), "std_wq", self.pos);
        _ = checkNanPos(self.k, @intCast(li), "std_wk", self.pos);
        _ = checkNanPos(self.v, @intCast(li), "std_wv", self.pos);
        if (l.bq) |b| addBias(self.q, b);
        if (l.bk) |b| addBias(self.k, b);
        if (l.bv) |b| addBias(self.v, b);

        if (l.q_norm) |qn| {
            for (0..c.n_head) |h| {
                const qh = self.q[h * hd ..][0..hd];
                rmsNorm(self.head_norm_buf[0..hd], qh, qn, c.rms_eps);
                @memcpy(qh, self.head_norm_buf[0..hd]);
            }
        }
        if (l.k_norm) |kn| {
            for (0..c.n_kv_head) |h| {
                const kh = self.k[h * hd ..][0..hd];
                rmsNorm(self.head_norm_buf[0..hd], kh, kn, c.rms_eps);
                @memcpy(kh, self.head_norm_buf[0..hd]);
            }
        }

        // Sliding window layers use their own rope base (LFM3: 10000).
        const rope_freq = if (l.is_swa) c.rope_base_swa else c.rope_base;
        ropePairs(self.q, c.n_head, hd, l.rope_pairs, self.pos, rope_freq, c.rope_neox);
        ropePairs(self.k, c.n_kv_head, hd, l.rope_pairs, self.pos, rope_freq, c.rope_neox);

        @memcpy(self.key_cache[self.kvOff(l.attn_idx, self.pos)..][0..kv_dim], self.k);
        @memcpy(self.val_cache[self.kvOff(l.attn_idx, self.pos)..][0..kv_dim], self.v);

        // Grouped-query attention
        const group = c.n_head / c.n_kv_head;
        const scale = 1.0 / @sqrt(@as(f32, @floatFromInt(hd)));
        const start_t: usize = if (l.is_swa and self.pos >= c.sliding_window) (self.pos + 1 - c.sliding_window) else 0;
        const active_len = self.pos + 1 - start_t;
        for (0..c.n_head) |h| {
            const qh = self.q[h * hd ..][0..hd];
            const kvh = h / group;
            const att = self.att[h * c.ctx ..][0..active_len];
            for (start_t..self.pos + 1, 0..) |t, idx| {
                const kt = self.key_cache[self.kvOff(l.attn_idx, t) + kvh * hd ..][0..hd];
                att[idx] = dot(qh, kt) * scale;
            }
            softmax(att);
            const out = self.xb2[h * hd ..][0..hd];
            @memset(out, 0);
            for (start_t..self.pos + 1, 0..) |t, idx| {
                const vt = self.val_cache[self.kvOff(l.attn_idx, t) + kvh * hd ..][0..hd];
                const a = att[idx];
                for (out, vt) |*o, vv| o.* += a * vv;
            }
        }

        // Headwise sigmoid gate on the attention output (LFM3 attn_gate.weight)
        if (l.attn_gate) |ag| {
            var gate_vals: [64]f32 = undefined;
            const gates = gate_vals[0..c.n_head];
            matvec(gates, ag, self.xb);
            for (0..c.n_head) |h| {
                const g = sigmoid(gates[h]);
                const out = self.xb2[h * hd ..][0..hd];
                for (out) |*o| o.* *= g;
            }
        }

        matvec(self.xb, l.wo, self.xb2[0..c.d_model]);
        _ = checkNanPos(self.xb, @intCast(li), "std_wo", self.pos);
        // Sandwich norm: the block output is normed before the residual add (LFM3)
        if (l.post_attn_norm) |pn| {
            rmsNorm(self.xb2[0..c.d_model], self.xb[0..c.d_model], pn, c.rms_eps);
            @memcpy(self.xb[0..c.d_model], self.xb2[0..c.d_model]);
        }
        for (self.x, self.xb) |*xi, d| xi.* += d;
        self.attn_cycles +%= cpuid.CpuFeatures.rdtsc() -% t_attn0;

        // SwiGLU feed-forward (dense or LFM2 Sparse MoE)
        self.forwardFfn(li);
    }

    fn forwardShortConvLayer(self: *Session, li: usize) void {
        const t_sc0 = cpuid.CpuFeatures.rdtsc();
        const m = self.m;
        const c = m.cfg;
        const l = m.layers[li];
        const dm = c.d_model;

        // 1. RMSNorm input
        rmsNorm(self.xb, self.x, l.attn_norm, c.rms_eps);
        _ = checkNanPos(self.xb, @intCast(li), "sc_norm", self.pos);

        // 2. in_proj: projects dm (2048) -> 3 * dm (6144)
        matvec(self.shortconv_in_buf, l.shortconv_in.?, self.xb);
        _ = checkNanPos(self.shortconv_in_buf, @intCast(li), "sc_in", self.pos);

        const b_gate = self.shortconv_in_buf[0..dm];
        const c_gate = self.shortconv_in_buf[dm .. 2 * dm];
        const x_in = self.shortconv_in_buf[2 * dm .. 3 * dm];

        // 3. Conv weights: shape (taps, dm) in fp32. Tap 0 multiplies the oldest value.
        const conv_w: [*]const f32 = @ptrCast(@alignCast(l.shortconv_conv.?.data.ptr));
        const taps = @max(c.conv_taps, 2);
        const state_len = taps - 1;
        const state_base = li * state_len * dm;

        // 4. Elementwise multiply B * x, Causal Conv1D, then gate with C
        for (0..dm) |ch| {
            const h = b_gate[ch] * x_in[ch];
            const sbase = state_base + ch * state_len;

            var conv_out: f32 = h * conv_w[ch * taps + taps - 1];
            for (0..state_len) |j| {
                conv_out += self.shortconv_states[sbase + j] * conv_w[ch * taps + j];
            }

            // Shift the state and append the current value
            for (0..state_len - 1) |j| {
                self.shortconv_states[sbase + j] = self.shortconv_states[sbase + j + 1];
            }
            self.shortconv_states[sbase + state_len - 1] = h;

            // Second gate: C * conv_out (stored in self.xb)
            const val = c_gate[ch] * conv_out;
            if (std.math.isNan(val) or std.math.isInf(val)) {
                _ = checkNanPos((&val)[0..1], @intCast(li), "sc_gate", self.pos);
                self.xb[ch] = 0.0;
            } else {
                self.xb[ch] = std.math.clamp(val, -65500.0, 65500.0);
            }
        }

        // 5. out_proj: projects dm (2048) -> dm (2048)
        matvec(self.xb2[0..dm], l.shortconv_out.?, self.xb[0..dm]);
        _ = checkNanPos(self.xb2[0..dm], @intCast(li), "sc_out", self.pos);

        // Sandwich norm: the block output is normed before the residual add (LFM3)
        if (l.post_attn_norm) |pn| {
            rmsNorm(self.xb[0..dm], self.xb2[0..dm], pn, c.rms_eps);
            @memcpy(self.xb2[0..dm], self.xb[0..dm]);
        }

        // 6. Residual add
        for (self.x, self.xb2[0..dm]) |*xi, d| xi.* += d;
        self.shortconv_cycles +%= cpuid.CpuFeatures.rdtsc() -% t_sc0;

        // 7. SwiGLU FFN (dense or LFM2 Sparse MoE)
        self.forwardFfn(li);
    }

    fn forwardFfn(self: *Session, li: usize) void {
        const t_ffn0 = cpuid.CpuFeatures.rdtsc();
        const m = self.m;
        const c = m.cfg;
        const l = m.layers[li];

        rmsNorm(self.xb, self.x, l.ffn_norm, c.rms_eps);
        _ = checkNanPos(self.xb, @intCast(li), "ffn_norm", self.pos);

        if (!l.is_moe or c.n_experts == 0 or c.n_experts_used == 0 or c.moe_d_ff == 0) {
            matvec(self.hb, l.w_gate, self.xb);
            matvec(self.hb2, l.w_up, self.xb);
            swigluVectorized(self.hb, self.hb2);
            matvec(self.xb, l.w_down, self.hb);
            // Sandwich norm: the FFN output is normed before the residual add (LFM3)
            if (l.post_ffw_norm) |pn| {
                rmsNorm(self.xb2[0..c.d_model], self.xb[0..c.d_model], pn, c.rms_eps);
                @memcpy(self.xb[0..c.d_model], self.xb2[0..c.d_model]);
            }
            for (self.x, self.xb) |*xi, d| xi.* += d;
            self.dense_ffn_cycles +%= cpuid.CpuFeatures.rdtsc() -% t_ffn0;
            return;
        }

        self.moe_dispatches +%= 1;
        const n_exp = @min(c.n_experts, 64);
        const top_k = @min(c.n_experts_used, 8);
        const exp_ff = c.moe_d_ff;

        var router_logits: [64]f32 = [_]f32{0} ** 64;
        matvecLocal(router_logits[0..n_exp], l.ffn_gate_inp.?, self.xb);
        _ = checkNanPos(router_logits[0..n_exp], @intCast(li), "moe_router", self.pos);

        var routing_weights: [64]f32 = [_]f32{0} ** 64;
        var scores_for_routing: [64]f32 = [_]f32{0} ** 64;
        for (0..n_exp) |e| {
            const rw = sigmoid(router_logits[e]);
            routing_weights[e] = rw;
            const bias_val = if (l.exp_probs_b) |b_ten| b_ten.readFloat(e) else 0.0;
            scores_for_routing[e] = rw + bias_val;
        }

        var chosen: [8]usize = [_]usize{0} ** 8;
        var used: [64]bool = [_]bool{false} ** 64;
        var w_sum: f32 = 0.0;
        for (0..top_k) |k| {
            var best_e: usize = 0;
            var best_score: f32 = -3.4e38;
            for (0..n_exp) |e| {
                if (used[e]) continue;
                if (scores_for_routing[e] > best_score) {
                    best_score = scores_for_routing[e];
                    best_e = e;
                }
            }
            used[best_e] = true;
            chosen[k] = best_e;
            w_sum += routing_weights[best_e];
            if (best_e < self.moe_expert_hits.len) self.moe_expert_hits[best_e] +%= 1;
        }
        if (li < self.moe_layer_top1.len and top_k > 0) {
            self.moe_layer_top1[li] = @truncate(chosen[0]);
        }

        const inv_sum: f32 = 1.0 / (w_sum + 1e-6);

        for (0..top_k) |k| {
            const e = chosen[k];
            const weight = routing_weights[e] * inv_sum;
            const w_gate_e = subTensor(l.ffn_gate_exps.?, e, exp_ff);
            const w_up_e = subTensor(l.ffn_up_exps.?, e, exp_ff);
            const w_down_e = subTensor(l.ffn_down_exps.?, e, c.d_model);

            const hb_e = self.hb[0..exp_ff];
            const hb2_e = self.hb2[0..exp_ff];
            matvec(hb_e, w_gate_e, self.xb);
            matvec(hb2_e, w_up_e, self.xb);
            _ = checkNanPos(hb_e, @intCast(li), "moe_gate", self.pos);
            _ = checkNanPos(hb2_e, @intCast(li), "moe_up", self.pos);
            swigluVectorized(hb_e, hb2_e);
            matvec(self.xb2[0..c.d_model], w_down_e, hb_e);
            _ = checkNanPos(self.xb2[0..c.d_model], @intCast(li), "moe_down", self.pos);
            for (self.x, self.xb2[0..c.d_model]) |*xi, d| xi.* += weight * d;
        }
        self.moe_cycles +%= cpuid.CpuFeatures.rdtsc() -% t_ffn0;
    }

    fn forwardSsmLayer(self: *Session, li: usize) void {
        const m = self.m;
        const c = m.cfg;
        const l = m.layers[li];
        const s_idx = l.ssm_idx;

        rmsNorm(self.xb, self.x, l.attn_norm, c.rms_eps);
        _ = checkNan(self.xb, @intCast(li), "ssm_attn_norm");
        if (self.pos == 0 and li == 0) {
            var s: f32 = 0;
            for (self.xb) |v| s += v * v;
            diag_attn_norm = @sqrt(s);
        }

        matvec(self.qkv_mixed, l.wq, self.xb);
        _ = checkNan(self.qkv_mixed, @intCast(li), "ssm_wq");
        matvec(self.ssm_z, l.attn_gate.?, self.xb);
        _ = checkNan(self.ssm_z, @intCast(li), "ssm_z");
        matvec(self.ssm_beta, l.ssm_beta.?, self.xb);
        _ = checkNan(self.ssm_beta, @intCast(li), "ssm_beta");
        matvec(self.ssm_gate, l.ssm_alpha.?, self.xb);
        _ = checkNan(self.ssm_gate, @intCast(li), "ssm_alpha");

        for (self.ssm_beta) |*b| {
            b.* = sigmoid(b.*);
        }

        const dt_t = l.ssm_dt_bias.?;
        const ssm_a_t = l.ssm_a.?;
        for (self.ssm_gate, 0..) |*g, h| {
            const dt = dt_t.readFloat(h);
            const a = ssm_a_t.readFloat(h);
            const val = g.* + dt;
            const sp = if (val > 20.0) val else if (val < -20.0) @exp(val) else @log(1.0 + @exp(val));
            g.* = sp * a;
        }

        // 1D Causal Convolution: conv_channels = d_inner + 2 * n_ssm_groups * d_state
        const conv_channels = c.d_inner + 2 * c.n_ssm_groups * c.d_state;
        const conv_off = s_idx * 3 * conv_channels;
        const hist = self.conv_states[conv_off .. conv_off + 3 * conv_channels];
        const conv_t = l.ssm_conv1d.?;

        // Convolve BEFORE updating state to avoid double-counting current input (ZINC Bug Fix #12)
        for (0..conv_channels) |ch| {
            var sum: f32 = 0;
            for (0..4) |ki| {
                const kw = conv_t.readFloat(ch * 4 + ki);
                const sv = if (ki < 3) hist[ki * conv_channels + ch] else self.qkv_mixed[ch];
                sum += kw * sv;
            }
            self.conv_out[ch] = silu(sum);
        }

        // Shift conv state left and write current input as newest entry
        std.mem.copyForwards(f32, hist[0 .. 2 * conv_channels], hist[conv_channels .. 3 * conv_channels]);
        @memcpy(hist[2 * conv_channels .. 3 * conv_channels], self.qkv_mixed[0..conv_channels]);

        _ = checkNan(self.conv_out, @intCast(li), "ssm_conv_out");

        const qk_dim = c.d_state * c.n_ssm_groups;
        const q_raw = self.conv_out[0..qk_dim];
        const k_raw = self.conv_out[qk_dim .. 2 * qk_dim];
        const v_raw = self.conv_out[2 * qk_dim .. 2 * qk_dim + c.d_inner];

        // L2 Norm on Q and K heads (per-head normalization across n_ssm_groups)
        for (0..c.n_ssm_groups) |h| {
            const qh = q_raw[h * c.d_state ..][0..c.d_state];
            const kh = k_raw[h * c.d_state ..][0..c.d_state];
            var q_sq: f32 = 0;
            var k_sq: f32 = 0;
            for (qh, kh) |qv, kv| {
                q_sq += qv * qv;
                k_sq += kv * kv;
            }
            const inv_q = 1.0 / @sqrt(q_sq + c.rms_eps);
            const inv_k = 1.0 / @sqrt(k_sq + c.rms_eps);
            for (qh) |*qv| qv.* *= inv_q;
            for (kh) |*kv| kv.* *= inv_k;
        }

        // Recurrence over ssm heads
        const state_stride = c.d_state * c.d_state;
        const state_off = s_idx * c.n_ssm_heads * state_stride;
        const states = self.ssm_states[state_off .. state_off + c.n_ssm_heads * state_stride];
        const scale: f32 = 1.0 / @sqrt(@as(f32, @floatFromInt(c.d_state)));

        const norm_t = l.ssm_norm.?;
        const norm_is_per_head = norm_t.ne0 >= c.d_inner;

        for (0..c.n_ssm_heads) |h| {
            // Modulo interleaving: Key/Query head mapping (ZINC reference)
            const k_hi = if (c.n_ssm_groups == c.n_ssm_heads) h else h % c.n_ssm_groups;
            const qh = q_raw[k_hi * c.d_state ..][0..c.d_state];
            const kh = k_raw[k_hi * c.d_state ..][0..c.d_state];
            const vh = v_raw[h * c.d_state ..][0..c.d_state];

            const s_head = states[h * state_stride ..][0..state_stride];
            const decay = @exp(std.math.clamp(self.ssm_gate[h], -80.0, 0.0));
            const beta_h = self.ssm_beta[h];

            for (s_head) |*sv| sv.* *= decay;

            for (0..c.d_state) |j| {
                const row_j = s_head[j * c.d_state ..][0..c.d_state];
                var sum: f32 = 0;
                for (row_j, kh) |s_val, k_val| sum += s_val * k_val;
                const d_j = (vh[j] - sum) * beta_h;
                for (row_j, kh) |*s_val, k_val| s_val.* += d_j * k_val;
            }

            const out_h = self.ssm_out_act[h * c.d_state ..][0..c.d_state];
            for (0..c.d_state) |j| {
                const row_j = s_head[j * c.d_state ..][0..c.d_state];
                var sum: f32 = 0;
                for (row_j, qh) |s_val, q_val| sum += s_val * q_val;
                out_h[j] = sum * scale;
            }

            // Gated Norm: RMSNorm(out_h) * SiLU(z_h)
            var sq: f32 = 0;
            for (out_h) |v| sq += v * v;
            const inv_rms = 1.0 / @sqrt(sq / @as(f32, @floatFromInt(c.d_state)) + c.rms_eps);

            const zh = self.ssm_z[h * c.d_state ..][0..c.d_state];
            for (0..c.d_state) |i| {
                const norm_idx = if (norm_is_per_head) h * c.d_state + i else i % c.d_state;
                const nw = norm_t.readFloat(norm_idx);
                const nv = (out_h[i] * inv_rms) * nw;
                out_h[i] = nv * silu(zh[i]);
            }
        }
        _ = checkNan(self.ssm_out_act, @intCast(li), "ssm_out_act");

        matvec(self.xb, l.wo, self.ssm_out_act);
        _ = checkNan(self.xb, @intCast(li), "ssm_wo");
        for (self.x, self.xb) |*xi, d| {
            if (!std.math.isNan(d) and !std.math.isInf(d)) xi.* += d;
        }
        _ = checkNan(self.x, @intCast(li), "ssm_resid1");
        if (self.pos == 0 and li == 0) {
            var s: f32 = 0;
            for (self.x) |v| s += v * v;
            diag_ssm_norm = @sqrt(s);
        }

        // SwiGLU FFN
        rmsNorm(self.xb, self.x, l.ffn_norm, c.rms_eps);
        _ = checkNanPos(self.xb, @intCast(li), "ssm_ffn_norm", self.pos);
        matvec(self.hb, l.w_gate, self.xb);
        _ = checkNanPos(self.hb, @intCast(li), "ssm_w_gate", self.pos);
        matvec(self.hb2, l.w_up, self.xb);
        _ = checkNanPos(self.hb2, @intCast(li), "ssm_w_up", self.pos);
        swigluVectorized(self.hb, self.hb2);
        _ = checkNanPos(self.hb, @intCast(li), "ssm_ffn_glu", self.pos);
        matvec(self.xb, l.w_down, self.hb);
        _ = checkNanPos(self.xb, @intCast(li), "ssm_w_down", self.pos);
        for (self.x, self.xb) |*xi, d| {
            if (!std.math.isNan(d) and !std.math.isInf(d)) xi.* += d;
        }
        _ = checkNanPos(self.x, @intCast(li), "ssm_resid2", self.pos);
    }

    /// Plain Qwen3 (and Qwen3-Embedding) attention layer, the graph of llama.cpp
    /// src/models/qwen3.cpp: attn RMS norm, Q/K/V, per-head q_norm/k_norm, full-dim
    /// RoPE, causal GQA attention, output projection, SwiGLU FFN. Unlike the Qwen 3.5
    /// hybrid there is no fused attention gate: attn_q carries n_head*head_dim rows.
    fn forwardQwen3AttnLayer(self: *Session, li: usize) void {
        const m = self.m;
        const c = m.cfg;
        const l = m.layers[li];
        const kv_dim = c.kvDim();
        const hd = c.head_dim;

        rmsNorm(self.xb, self.x, l.attn_norm, c.rms_eps);
        _ = checkNan(self.xb, @intCast(li), "attn_norm");

        matvec(self.q, l.wq, self.xb);
        _ = checkNan(self.q, @intCast(li), "attn_wq");
        matvec(self.k, l.wk, self.xb);
        _ = checkNan(self.k, @intCast(li), "attn_wk");
        matvec(self.v, l.wv, self.xb);
        _ = checkNan(self.v, @intCast(li), "attn_wv");

        // Per-head Q-Norm and K-Norm (before RoPE, llama.cpp qwen3.cpp order)
        for (0..c.n_head) |h| {
            const qh = self.q[h * hd ..][0..hd];
            if (l.q_norm) |qn| {
                rmsNorm(self.head_norm_buf[0..hd], qh, qn, c.rms_eps);
                @memcpy(qh, self.head_norm_buf[0..hd]);
            }
        }
        for (0..c.n_kv_head) |h| {
            const kh = self.k[h * hd ..][0..hd];
            if (l.k_norm) |kn| {
                rmsNorm(self.head_norm_buf[0..hd], kh, kn, c.rms_eps);
                @memcpy(kh, self.head_norm_buf[0..hd]);
            }
        }
        _ = checkNan(self.q, @intCast(li), "attn_q_norm");
        _ = checkNan(self.k, @intCast(li), "attn_k_norm");

        // Full-dim RoPE (n_rot = head_dim, rope_neox)
        rope(self.q, c.n_head, hd, self.pos, c.rope_base, c.rope_neox);
        rope(self.k, c.n_kv_head, hd, self.pos, c.rope_base, c.rope_neox);
        _ = checkNan(self.q, @intCast(li), "attn_q_rope");
        _ = checkNan(self.k, @intCast(li), "attn_k_rope");

        const layer_off = l.attn_idx * c.ctx * kv_dim;
        @memcpy(self.key_cache[layer_off + self.pos * kv_dim ..][0..kv_dim], self.k);
        @memcpy(self.val_cache[layer_off + self.pos * kv_dim ..][0..kv_dim], self.v);

        // Grouped-query attention
        const group = c.n_head / c.n_kv_head;
        const scale = 1.0 / @sqrt(@as(f32, @floatFromInt(hd)));
        for (0..c.n_head) |h| {
            const qh = self.q[h * hd ..][0..hd];
            const kvh = h / group;
            const att = self.att[h * c.ctx ..][0 .. self.pos + 1];
            for (0..self.pos + 1) |t| {
                const kt = self.key_cache[layer_off + t * kv_dim + kvh * hd ..][0..hd];
                att[t] = dot(qh, kt) * scale;
            }
            softmax(att);
            const out = self.xb2[h * hd ..][0..hd];
            @memset(out, 0);
            for (0..self.pos + 1) |t| {
                const vt = self.val_cache[layer_off + t * kv_dim + kvh * hd ..][0..hd];
                const a = att[t];
                for (out, vt) |*o, vv| o.* += a * vv;
            }
        }
        _ = checkNan(self.xb2[0 .. c.n_head * hd], @intCast(li), "attn_xb2");

        matvec(self.xb, l.wo, self.xb2[0 .. c.n_head * hd]);
        _ = checkNan(self.xb, @intCast(li), "attn_wo");
        for (self.x, self.xb) |*xi, d| {
            if (!std.math.isNan(d) and !std.math.isInf(d)) xi.* += d;
        }
        _ = checkNan(self.x, @intCast(li), "attn_resid1");

        // SwiGLU feed-forward
        rmsNorm(self.xb, self.x, l.ffn_norm, c.rms_eps);
        _ = checkNanPos(self.xb, @intCast(li), "attn_ffn_norm", self.pos);
        matvec(self.hb, l.w_gate, self.xb);
        _ = checkNanPos(self.hb, @intCast(li), "attn_w_gate", self.pos);
        matvec(self.hb2, l.w_up, self.xb);
        _ = checkNanPos(self.hb2, @intCast(li), "attn_w_up", self.pos);
        swigluVectorized(self.hb, self.hb2);
        _ = checkNanPos(self.hb, @intCast(li), "attn_ffn_glu", self.pos);
        matvec(self.xb, l.w_down, self.hb);
        _ = checkNanPos(self.xb, @intCast(li), "attn_w_down", self.pos);
        for (self.x, self.xb) |*xi, d| {
            if (!std.math.isNan(d) and !std.math.isInf(d)) xi.* += d;
        }
        _ = checkNanPos(self.x, @intCast(li), "attn_resid2", self.pos);
    }
    fn forwardQwen35AttnLayer(self: *Session, li: usize) void {
        const m = self.m;
        const c = m.cfg;
        const l = m.layers[li];
        const kv_dim = c.kvDim();
        const hd = c.head_dim;

        rmsNorm(self.xb, self.x, l.attn_norm, c.rms_eps);
        _ = checkNan(self.xb, @intCast(li), "attn_norm");

        matvec(self.q_full, l.wq, self.xb);
        _ = checkNan(self.q_full, @intCast(li), "attn_wq");
        matvec(self.k, l.wk, self.xb);
        _ = checkNan(self.k, @intCast(li), "attn_wk");
        matvec(self.v, l.wv, self.xb);
        _ = checkNan(self.v, @intCast(li), "attn_wv");

        // De-interleave Q and Gate, and apply Q-Norm
        for (0..c.n_head) |h| {
            const head_full = self.q_full[h * 2 * hd ..];
            const qh = self.q[h * hd ..][0..hd];
            const gh = self.attn_gate[h * hd ..][0..hd];
            @memcpy(qh, head_full[0..hd]);
            @memcpy(gh, head_full[hd .. 2 * hd]);
            if (l.q_norm) |qn| {
                rmsNorm(self.head_norm_buf[0..hd], qh, qn, c.rms_eps);
                @memcpy(qh, self.head_norm_buf[0..hd]);
            }
        }
        _ = checkNan(self.q, @intCast(li), "attn_q_norm");

        // Apply K-Norm
        if (l.k_norm) |kn| {
            for (0..c.n_kv_head) |h| {
                const kh = self.k[h * hd ..][0..hd];
                rmsNorm(self.head_norm_buf[0..hd], kh, kn, c.rms_eps);
                @memcpy(kh, self.head_norm_buf[0..hd]);
            }
        }
        _ = checkNan(self.k, @intCast(li), "attn_k_norm");

        // Partial RoPE
        const rot_dim = if (c.rope_dim_count > 0) c.rope_dim_count else hd;
        ropePartial(self.q, c.n_head, hd, rot_dim, self.pos, c.rope_base, c.rope_neox);
        ropePartial(self.k, c.n_kv_head, hd, rot_dim, self.pos, c.rope_base, c.rope_neox);
        _ = checkNan(self.q, @intCast(li), "attn_q_rope");
        _ = checkNan(self.k, @intCast(li), "attn_k_rope");

        const layer_off = l.attn_idx * c.ctx * kv_dim;
        @memcpy(self.key_cache[layer_off + self.pos * kv_dim ..][0..kv_dim], self.k);
        @memcpy(self.val_cache[layer_off + self.pos * kv_dim ..][0..kv_dim], self.v);

        // Grouped-query attention
        const group = c.n_head / c.n_kv_head;
        const scale = 1.0 / @sqrt(@as(f32, @floatFromInt(hd)));
        for (0..c.n_head) |h| {
            const qh = self.q[h * hd ..][0..hd];
            const kvh = h / group;
            const att = self.att[h * c.ctx ..][0 .. self.pos + 1];
            for (0..self.pos + 1) |t| {
                const kt = self.key_cache[layer_off + t * kv_dim + kvh * hd ..][0..hd];
                att[t] = dot(qh, kt) * scale;
            }
            softmax(att);
            const out = self.xb2[h * hd ..][0..hd];
            @memset(out, 0);
            for (0..self.pos + 1) |t| {
                const vt = self.val_cache[layer_off + t * kv_dim + kvh * hd ..][0..hd];
                const a = att[t];
                for (out, vt) |*o, vv| o.* += a * vv;
            }

            // Gated Attention: multiply by sigmoid(gate)
            const gh = self.attn_gate[h * hd ..][0..hd];
            for (out, gh) |*o, gv| {
                const sig = sigmoid(gv);
                o.* *= sig;
            }
        }
        _ = checkNan(self.xb2[0 .. c.n_head * hd], @intCast(li), "attn_xb2");

        matvec(self.xb, l.wo, self.xb2[0 .. c.n_head * hd]);
        _ = checkNan(self.xb, @intCast(li), "attn_wo");
        for (self.x, self.xb) |*xi, d| {
            if (!std.math.isNan(d) and !std.math.isInf(d)) xi.* += d;
        }
        _ = checkNan(self.x, @intCast(li), "attn_resid1");

        // SwiGLU feed-forward
        rmsNorm(self.xb, self.x, l.ffn_norm, c.rms_eps);
        _ = checkNanPos(self.xb, @intCast(li), "attn_ffn_norm", self.pos);
        matvec(self.hb, l.w_gate, self.xb);
        _ = checkNanPos(self.hb, @intCast(li), "attn_w_gate", self.pos);
        matvec(self.hb2, l.w_up, self.xb);
        _ = checkNanPos(self.hb2, @intCast(li), "attn_w_up", self.pos);
        swigluVectorized(self.hb, self.hb2);
        _ = checkNanPos(self.hb, @intCast(li), "attn_ffn_glu", self.pos);
        matvec(self.xb, l.w_down, self.hb);
        _ = checkNanPos(self.xb, @intCast(li), "attn_w_down", self.pos);
        for (self.x, self.xb) |*xi, d| {
            if (!std.math.isNan(d) and !std.math.isInf(d)) xi.* += d;
        }
        _ = checkNanPos(self.x, @intCast(li), "attn_resid2", self.pos);
    }
};

/// Preserves the active prefix KV-cache, shortconv and SSM state for instant prompt caching.
pub const SessionSnapshot = struct {
    pos: usize = 0,
    max_pos: usize = 0,
    n_kv_layers: usize = 0,
    kv_dim: usize = 0,
    shortconv_states: []f32 = &.{},
    ssm_states: []f32 = &.{},
    conv_states: []f32 = &.{},
    key_cache: []f32 = &.{},
    val_cache: []f32 = &.{},
    logits: []f32 = &.{},

    pub fn init(alloc: std.mem.Allocator, sess: *const Session, max_pos: usize) !SessionSnapshot {
        const c = sess.m.cfg;
        const n_kv_layers = sess.n_kv_layers;
        const kv_dim = c.kvDim();
        const kv_len = n_kv_layers * max_pos * kv_dim;

        return .{
            .pos = 0,
            .max_pos = max_pos,
            .n_kv_layers = n_kv_layers,
            .kv_dim = kv_dim,
            .shortconv_states = if (sess.shortconv_states.len > 0) try alloc.alloc(f32, sess.shortconv_states.len) else &.{},
            .ssm_states = if (sess.ssm_states.len > 0) try alloc.alloc(f32, sess.ssm_states.len) else &.{},
            .conv_states = if (sess.conv_states.len > 0) try alloc.alloc(f32, sess.conv_states.len) else &.{},
            .key_cache = if (kv_len > 0) try alloc.alloc(f32, kv_len) else &.{},
            .val_cache = if (kv_len > 0) try alloc.alloc(f32, kv_len) else &.{},
            .logits = if (sess.logits.len > 0) try alloc.alloc(f32, sess.logits.len) else &.{},
        };
    }

    pub fn deinit(self: *SessionSnapshot, alloc: std.mem.Allocator) void {
        if (self.shortconv_states.len > 0) alloc.free(self.shortconv_states);
        if (self.ssm_states.len > 0) alloc.free(self.ssm_states);
        if (self.conv_states.len > 0) alloc.free(self.conv_states);
        if (self.key_cache.len > 0) alloc.free(self.key_cache);
        if (self.val_cache.len > 0) alloc.free(self.val_cache);
        if (self.logits.len > 0) alloc.free(self.logits);
        self.* = .{};
    }
};

pub fn dot(a: []const f32, b: []const f32) f32 {
    var acc: V16 = @splat(0);
    var i: usize = 0;
    while (i + 16 <= a.len) : (i += 16) acc += loadV16(a[i..]) * loadV16(b[i..]);
    var s = @reduce(.Add, acc);
    while (i < a.len) : (i += 1) s += a[i] * b[i];
    return s;
}

pub fn rmsNorm(out: []f32, x: []const f32, w: Tensor, eps: f32) void {
    var acc: V16 = @splat(0);
    var i: usize = 0;
    while (i + 16 <= x.len) : (i += 16) {
        const v: V16 = loadV16(x[i..]);
        acc += v * v;
    }
    var ss = @reduce(.Add, acc);
    while (i < x.len) : (i += 1) ss += x[i] * x[i];

    const inv = 1.0 / @sqrt(ss / @as(f32, @floatFromInt(x.len)) + eps);
    dequantRow(w, 0, out); // norm weights are F32 [d_model]

    const inv_v: V16 = @splat(inv);
    i = 0;
    while (i + 16 <= x.len) : (i += 16) {
        const wv: V16 = loadV16(out[i..]);
        const xv: V16 = loadV16(x[i..]);
        out[i..][0..16].* = wv * xv * inv_v;
    }
    while (i < x.len) : (i += 1) out[i] *= x[i] * inv;
}

fn addBias(v: []f32, b: Tensor) void {
    for (v, 0..) |*o, i| o.* += @bitCast(std.mem.readInt(u32, b.data[i * 4 ..][0..4], .little));
}

pub fn rope(v: []f32, n_heads: usize, hd: usize, pos: usize, base: f32, neox: bool) void {
    ropePairs(v, n_heads, hd, 0, pos, base, neox);
}

/// Rotates the first `pairs` rotary pairs of every head. A `pairs` value of 0 rotates
/// every pair of the head dim. The frequency progression always follows the full head
/// dim, so a partial rotation rotates the high frequency pairs and leaves the rest still.
pub fn ropePairs(v: []f32, n_heads: usize, hd: usize, pairs: usize, pos: usize, base: f32, neox: bool) void {
    const half = hd / 2;
    if (half == 0 or n_heads == 0) return;
    const npair = if (pairs == 0 or pairs > half) half else pairs;
    const ln_base = @log(base);
    var cs_buf: [256]f32 = undefined;
    var sn_buf: [256]f32 = undefined;
    const limit = @min(npair, cs_buf.len);
    for (0..limit) |i| {
        const freq = @exp(-ln_base * @as(f32, @floatFromInt(2 * i)) / @as(f32, @floatFromInt(hd)));
        const theta = @as(f32, @floatFromInt(pos)) * freq;
        cs_buf[i] = @cos(theta);
        sn_buf[i] = @sin(theta);
    }
    for (0..n_heads) |h| {
        const x = v[h * hd ..][0..hd];
        for (0..limit) |i| {
            const cs = cs_buf[i];
            const sn = sn_buf[i];
            const ia = if (neox) i else 2 * i;
            const ib = if (neox) i + half else 2 * i + 1;
            const a = x[ia];
            const b = x[ib];
            x[ia] = a * cs - b * sn;
            x[ib] = a * sn + b * cs;
        }
    }
}

pub fn ropePartial(v: []f32, n_heads: usize, hd: usize, rot_dim: usize, pos: usize, base: f32, neox: bool) void {
    const half = rot_dim / 2;
    if (half == 0 or n_heads == 0) return;
    const ln_base = @log(base);
    var cs_buf: [256]f32 = undefined;
    var sn_buf: [256]f32 = undefined;
    const limit = @min(half, cs_buf.len);
    for (0..limit) |i| {
        const freq = @exp(-ln_base * @as(f32, @floatFromInt(2 * i)) / @as(f32, @floatFromInt(rot_dim)));
        const theta = @as(f32, @floatFromInt(pos)) * freq;
        cs_buf[i] = @cos(theta);
        sn_buf[i] = @sin(theta);
    }
    for (0..n_heads) |h| {
        const x = v[h * hd ..][0..hd];
        for (0..limit) |i| {
            const cs = cs_buf[i];
            const sn = sn_buf[i];
            const ia = if (neox) i else 2 * i;
            const ib = if (neox) i + half else 2 * i + 1;
            const a = x[ia];
            const b = x[ib];
            x[ia] = a * cs - b * sn;
            x[ib] = a * sn + b * cs;
        }
    }
}

/// softmax for sampling over the vocabulary: 16-wide fastExp (freestanding @exp costs ~8 ms per 128k-token
/// vocab). x must be NaN-free. Terms below e^-87 flush to ~0 (min-p drops them anyway).
fn softmaxFast(x: []f32) void {
    var mx: f32 = -3.4e38;
    for (x) |v| mx = @max(mx, v);
    const mxv: V16 = @splat(mx);
    const lo: V16 = @splat(-87.0);
    var acc: V16 = @splat(0);
    var i: usize = 0;
    while (i + 16 <= x.len) : (i += 16) {
        const e = fastExpV16(@max(@as(V16, x[i..][0..16].*) - mxv, lo));
        x[i..][0..16].* = e;
        acc += e;
    }
    var sum = @reduce(.Add, acc);
    while (i < x.len) : (i += 1) {
        x[i] = fastExp(@max(x[i] - mx, -87.0));
        sum += x[i];
    }
    const inv: f32 = if (sum > 1e-12) 1.0 / sum else 0.0;
    for (x) |*v| v.* *= inv;
}

test "softmaxFast matches softmax" {
    var a: [1000]f32 = undefined;
    var b: [1000]f32 = undefined;
    for (&a, 0..) |*v, i| v.* = @as(f32, @floatFromInt(@as(i32, @intCast((i * 7919) % 211)) - 105)) / 7.0;
    b = a;
    softmax(&a);
    softmaxFast(&b);
    for (a, b) |p, q| try std.testing.expect(@abs(p - q) <= 1e-6 + 1e-5 * p);
}

pub fn softmax(x: []f32) void {
    var mx: f32 = -3.4e38;
    for (x) |v| {
        if (!std.math.isNan(v) and v > mx) mx = v;
    }
    var sum: f32 = 0;
    for (x) |*v| {
        v.* = if (std.math.isNan(v.*)) 0.0 else @exp(v.* - mx);
        sum += v.*;
    }
    const inv_sum = if (sum > 1e-12) 1.0 / sum else 0.0;
    for (x) |*v| v.* *= inv_sum;
}

pub fn argmax(x: []const f32) u32 {
    if (x.len == 0) return 0;
    var best: usize = 0;
    var max_v: f32 = -3.4e38;
    for (x, 0..) |v, i| {
        if (!std.math.isNan(v) and v > max_v) {
            max_v = v;
            best = i;
        }
    }
    return @intCast(best);
}

pub var stop_requested: bool = false;

/// Temperature + Min-P sampling with an xorshift state; temperature <= 0 is greedy.
/// min_p = 0.05 dynamically filters tokens whose probability is less than 5% of the top token.
pub fn sample(logits: []f32, temperature: f32, rng: *u64) u32 {
    return sampleMinP(logits, temperature, 0.05, rng);
}

pub fn sampleMinP(logits: []f32, temperature: f32, min_p: f32, rng: *u64) u32 {
    if (temperature <= 0) return argmax(logits);
    for (logits) |*l| {
        if (std.math.isNan(l.*)) l.* = -1e9;
        l.* /= temperature;
    }
    softmaxFast(logits);
    if (min_p > 0 and min_p < 1.0) {
        var p_max: f32 = 0;
        for (logits) |p| {
            if (p > p_max) p_max = p;
        }
        const threshold = p_max * min_p;
        var filtered_sum: f32 = 0;
        for (logits) |*p| {
            if (p.* < threshold) {
                p.* = 0.0;
            } else {
                filtered_sum += p.*;
            }
        }
        if (filtered_sum > 1e-12) {
            const inv_f = 1.0 / filtered_sum;
            for (logits) |*p| p.* *= inv_f;
        }
    }
    rng.* ^= rng.* << 13;
    rng.* ^= rng.* >> 7;
    rng.* ^= rng.* << 17;
    const r = @as(f32, @floatFromInt(rng.* >> 40)) / @as(f32, @floatFromInt(@as(u64, 1) << 24));
    var cdf: f32 = 0;
    for (logits, 0..) |p, i| {
        cdf += p;
        if (r < cdf) return @intCast(i);
    }
    return @intCast(logits.len - 1);
}
