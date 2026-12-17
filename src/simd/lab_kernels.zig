//! SIMD lab kernels (shared with tools/simd_lab). Plain Zig: the instructions they compile to depend
//! on the CPU model of the object they are built into (see obj_*.zig and build.zig), so one source
//! yields a baseline, an AVX2 and a Zen 4 (AVX-512 + VNNI) version inside the same Kyaotik image.

const std = @import("std");
const builtin = @import("builtin");
/// Whether this object is compiled with AVX2 (the specialised kernels only pay off with it)
const has_avx2 = builtin.cpu.arch == .x86_64 and std.Target.x86.featureSetHas(builtin.cpu.features, .avx2);

/// y = W . x for int8 weights/activations with int32 accumulation (the tensor engine's core op).
/// `cols` must be a multiple of 64. Version 1: one accumulator, so every multiply-add waits for the
/// previous one (latency-bound). Kept as the reference the faster versions are checked against.
pub fn matvecC(w: [*]const i8, x: [*]const i8, y: [*]i32, rows: usize, cols: usize) callconv(.c) void {
    const L = 64;
    for (0..rows) |r| {
        var acc: @Vector(L, i32) = @splat(0);
        const row = w + r * cols;
        var c: usize = 0;
        while (c < cols) : (c += L) {
            const wv: @Vector(L, i8) = row[c..][0..L].*;
            const xv: @Vector(L, i8) = x[c..][0..L].*;
            acc += @as(@Vector(L, i32), wv) * @as(@Vector(L, i32), xv);
        }
        y[r] = @reduce(.Add, acc);
    }
}

/// Version 2: four independent accumulators over 256-byte steps, so consecutive multiply-adds do
/// not depend on each other and the CPU can overlap them. Same result (integer addition is exact).
/// `cols` must be a multiple of 256.
inline fn matvecMulti(w: [*]const i8, x: [*]const i8, y: [*]i32, rows: usize, cols: usize) void {
    const L = 64;
    const V = @Vector(L, i32);
    for (0..rows) |r| {
        var a0: V = @splat(0);
        var a1: V = @splat(0);
        var a2: V = @splat(0);
        var a3: V = @splat(0);
        const row = w + r * cols;
        var c: usize = 0;
        while (c < cols) : (c += 4 * L) {
            inline for (0..4) |u| {
                const wv: @Vector(L, i8) = row[c + u * L ..][0..L].*;
                const xv: @Vector(L, i8) = x[c + u * L ..][0..L].*;
                const p = @as(V, wv) * @as(V, xv);
                switch (u) {
                    0 => a0 += p,
                    1 => a1 += p,
                    2 => a2 += p,
                    else => a3 += p,
                }
            }
        }
        y[r] = @reduce(.Add, (a0 + a1) + (a2 + a3));
    }
}

/// Column sizes with a compile-time-specialised kernel. Measured on Zen 4 (2026-10-03): a known
/// inner-loop length lets the compiler use the VNNI path (vpmovsxbw + vpdpwssd); with a run-time
/// length it widened to int32 and used vpmulld instead (~4x the instructions, 2.1x slower).
/// Covers the lab shape and the hidden sizes of common transformer models.
pub const FAST_COLS = [_]usize{ 256, 512, 768, 1024, 1536, 2048, 2560, 3072, 4096, 5120, 8192, 11008, 14336 };

/// Fast matvec: dispatches to the specialised kernel for `cols` when there is one, else the general
/// multi-accumulator kernel (cols % 256 == 0) or version 1 (cols % 64 == 0). Same result either way.
pub fn matvecFastC(w: [*]const i8, x: [*]const i8, y: [*]i32, rows: usize, cols: usize) callconv(.c) void {
    // Without AVX2 the specialised kernels measured 8 % slower than version 1 (node, 2026-10-03)
    if (comptime !has_avx2) return matvecC(w, x, y, rows, cols);
    inline for (FAST_COLS) |c| {
        if (cols == c) return matvecMulti(w, x, y, rows, c);
    }
    if (cols % 256 == 0) return matvecMulti(w, x, y, rows, cols);
    matvecC(w, x, y, rows, cols);
}

/// Q8_0 weight row (interleaved 34-byte blocks: f16 scale + 32 int8) dotted with an int8-quantised
/// activation that carries one f32 scale per 32-block. Per-block int32 accumulate (the int8*int8
/// widens to the VNNI vpdpwssd path on zen4) then scaled to f32 — correct for Q8_0's per-block
/// scales, unlike the whole-row accumulate of matvecFastC. `cols` must be a multiple of 32.
/// Batched Q8_0 GEMM over a row range × all tokens, in ONE call (amortises the cross-object
/// indirect call that per-(row,token) dispatch paid millions of times, and gives the inner
/// vpdpwssd loop something big to inline). out is seq×rows_total row-major; weight row r is at
/// w + r*row_bytes (Q8_0: per 32-block, 2-byte f16 scale + 32 int8).
pub fn q8Gemm(w: [*]const u8, row_bytes: usize, xq: [*]const i8, xs: [*]const f32, out: [*]f32, r0: usize, r1: usize, seq: usize, in: usize, rows_total: usize) callconv(.c) void {
    if (comptime !has_avx2) {
        if (seq == 1) {
            const nb = in / 32;
            var r = r0;
            while (r + 2 <= r1) : (r += 2) {
                const w0 = w + r * row_bytes;
                const w1 = w0 + row_bytes;
                var a0: f32 = 0;
                var a1: f32 = 0;
                var a2: f32 = 0;
                var a3: f32 = 0;
                var b0: f32 = 0;
                var b1: f32 = 0;
                var b2: f32 = 0;
                var b3: f32 = 0;
                var off: usize = 0;
                var b: usize = 0;
                while (b + 4 <= nb) : (b += 4) {
                    if (b + 12 < nb) {
                        const pf_off = (b + 12) * 34;
                        @prefetch(w0 + pf_off, .{ .rw = .read, .locality = 3, .cache = .data });
                        @prefetch(w0 + pf_off + 64, .{ .rw = .read, .locality = 3, .cache = .data });
                        @prefetch(w1 + pf_off, .{ .rw = .read, .locality = 3, .cache = .data });
                        @prefetch(w1 + pf_off + 64, .{ .rw = .read, .locality = 3, .cache = .data });
                    }
                    inline for (0..4) |u| {
                        const xv: @Vector(32, i8) = xq[(b + u) * 32 ..][0..32].*;
                        const x16: @Vector(32, i16) = xv;
                        const xsb = xs[b + u];
                        const doff = off + 2;

                        const ws0 = f16to32_q4(w0 + off);
                        const wv0: @Vector(32, i16) = @as(@Vector(32, i8), @bitCast(@as(@Vector(32, u8), w0[doff..][0..32].*)));
                        const dot0: i32 = @reduce(.Add, @as(@Vector(32, i32), wv0) * @as(@Vector(32, i32), x16));
                        const val0 = (ws0 * xsb) * @as(f32, @floatFromInt(dot0));

                        const ws1 = f16to32_q4(w1 + off);
                        const wv1: @Vector(32, i16) = @as(@Vector(32, i8), @bitCast(@as(@Vector(32, u8), w1[doff..][0..32].*)));
                        const dot1: i32 = @reduce(.Add, @as(@Vector(32, i32), wv1) * @as(@Vector(32, i32), x16));
                        const val1 = (ws1 * xsb) * @as(f32, @floatFromInt(dot1));

                        switch (u) {
                            0 => {
                                a0 += val0;
                                b0 += val1;
                            },
                            1 => {
                                a1 += val0;
                                b1 += val1;
                            },
                            2 => {
                                a2 += val0;
                                b2 += val1;
                            },
                            else => {
                                a3 += val0;
                                b3 += val1;
                            },
                        }
                        off += 34;
                    }
                }
                var sum0: f32 = (a0 + a1) + (a2 + a3);
                var sum1: f32 = (b0 + b1) + (b2 + b3);
                while (b < nb) : (b += 1) {
                    const xv: @Vector(32, i8) = xq[b * 32 ..][0..32].*;
                    const x16: @Vector(32, i16) = xv;
                    const xsb = xs[b];
                    const doff = off + 2;

                    const ws0 = f16to32_q4(w0 + off);
                    const wv0: @Vector(32, i16) = @as(@Vector(32, i8), @bitCast(@as(@Vector(32, u8), w0[doff..][0..32].*)));
                    const dot0: i32 = @reduce(.Add, @as(@Vector(32, i32), wv0) * @as(@Vector(32, i32), x16));
                    sum0 += (ws0 * xsb) * @as(f32, @floatFromInt(dot0));

                    const ws1 = f16to32_q4(w1 + off);
                    const wv1: @Vector(32, i16) = @as(@Vector(32, i8), @bitCast(@as(@Vector(32, u8), w1[doff..][0..32].*)));
                    const dot1: i32 = @reduce(.Add, @as(@Vector(32, i32), wv1) * @as(@Vector(32, i32), x16));
                    sum1 += (ws1 * xsb) * @as(f32, @floatFromInt(dot1));

                    off += 34;
                }
                out[r + 0] = if (std.math.isNan(sum0) or std.math.isInf(sum0)) 0.0 else sum0;
                out[r + 1] = if (std.math.isNan(sum1) or std.math.isInf(sum1)) 0.0 else sum1;
            }
            while (r < r1) : (r += 1) {
                const w_row = w + r * row_bytes;
                var sum: f32 = 0;
                var off: usize = 0;
                var b: usize = 0;
                while (b < nb) : (b += 1) {
                    const ws = f16to32_q4(w_row + off);
                    off += 2;
                    const wv: @Vector(32, i16) = @as(@Vector(32, i8), @bitCast(@as(@Vector(32, u8), w_row[off..][0..32].*)));
                    const xv: @Vector(32, i16) = @as(@Vector(32, i8), xq[b * 32 ..][0..32].*);
                    const dot: i32 = @reduce(.Add, @as(@Vector(32, i32), wv) * @as(@Vector(32, i32), xv));
                    sum += ws * xs[b] * @as(f32, @floatFromInt(dot));
                    off += 32;
                }
                out[r] = if (std.math.isNan(sum) or std.math.isInf(sum)) 0.0 else sum;
            }
            return;
        }
    }
    q8GemmTiled(w, row_bytes, xq, xs, out, r0, r1, seq, in, rows_total);
}

pub fn q8RowDot(w_row: [*]const u8, xq: [*]const i8, xs: [*]const f32, cols: usize) callconv(.c) f32 {
    const nb = cols / 32;
    var off: usize = 0;
    var b: usize = 0;

    var s0: f32 = 0;
    var s1: f32 = 0;
    var s2: f32 = 0;
    var s3: f32 = 0;

    // 4-way unrolled accumulator loop: hides 4-cycle Zen 4 FMA latency
    while (b + 4 <= nb) : (b += 4) {
        inline for (0..4) |u| {
            const ws: f32 = @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, w_row[off..][0..2], .little))));
            off += 2;
            const wu: @Vector(32, u8) = w_row[off..][0..32].*;
            const wv: @Vector(32, i8) = @bitCast(wu);
            const xv: @Vector(32, i8) = xq[(b + u) * 32 ..][0..32].*;
            const w16: @Vector(32, i16) = wv;
            const x16: @Vector(32, i16) = xv;
            const dot: i32 = @reduce(.Add, @as(@Vector(32, i32), w16) * @as(@Vector(32, i32), x16));
            const val = ws * xs[b + u] * @as(f32, @floatFromInt(dot));
            switch (u) {
                0 => s0 += val,
                1 => s1 += val,
                2 => s2 += val,
                else => s3 += val,
            }
            off += 32;
        }
    }

    var sum: f32 = (s0 + s1) + (s2 + s3);
    while (b < nb) : (b += 1) {
        const ws: f32 = @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, w_row[off..][0..2], .little))));
        off += 2;
        const wu: @Vector(32, u8) = w_row[off..][0..32].*;
        const wv: @Vector(32, i8) = @bitCast(wu);
        const xv: @Vector(32, i8) = xq[b * 32 ..][0..32].*;
        const w16: @Vector(32, i16) = wv;
        const x16: @Vector(32, i16) = xv;
        const dot: i32 = @reduce(.Add, @as(@Vector(32, i32), w16) * @as(@Vector(32, i32), x16));
        sum += ws * xs[b] * @as(f32, @floatFromInt(dot));
        off += 32;
    }
    return sum;
}

/// Batched 64-bit lane mixing (multiply-xor-shift over 8 independent lanes). `n` must be a
/// multiple of 8.
pub fn mixC(input: [*]const u64, n: usize, seed: u64) callconv(.c) u64 {
    const V = @Vector(8, u64);
    const k1: V = @splat(0xa0761d6478bd642f);
    const k2: V = @splat(0xe7037ed1a0b428db);
    var acc: V = @splat(seed);
    var i: usize = 0;
    while (i < n) : (i += 8) {
        var v: V = input[i..][0..8].*;
        v = (v ^ k1) *% (acc | @as(V, @splat(1)));
        v ^= v >> @as(@Vector(8, u6), @splat(29));
        acc = (acc ^ v) *% k2;
    }
    return @reduce(.Xor, acc);
}

inline fn scaleMinK4(j: usize, q: [*]const u8) struct { sc: u8, m: u8 } {
    if (j < 4) return .{ .sc = q[j] & 63, .m = q[j + 4] & 63 };
    return .{
        .sc = (q[j + 4] & 0xF) | ((q[j - 4] >> 6) << 4),
        .m = (q[j + 4] >> 4) | ((q[j] >> 6) << 4),
    };
}

inline fn f16to32_q4(b: [*]const u8) f32 {
    const u = std.mem.readInt(u16, b[0..2], .little);
    if ((u & 0x7C00) == 0x7C00) return 0.0; // Inf/NaN bit patterns -> 0
    // No magnitude clamp: K-quant scales and weights can exceed 1.0.
    return @floatCast(@as(f16, @bitCast(u)));
}

/// Batched Q4_K row range × int8 activation dot products with dual-row unrolling and independent accumulators.
/// On Zen 4 this compiles with znver4 VNNI + dual 512-bit ports in ReleaseFast.
pub fn q4kMatvecRange(
    w: [*]const u8,
    row_bytes: usize,
    xq: [*]const i8,
    xd: [*]const f32,
    xbsum: [*]const i32,
    out: [*]f32,
    r0: usize,
    r1: usize,
    in: usize,
) callconv(.c) void {
    const nb = in / 256;
    var r = r0;

    // Dual-Row Loop: processes 2 rows concurrently, loading activations ONCE
    while (r + 2 <= r1) : (r += 2) {
        const w0 = w + r * row_bytes;
        const w1 = w + (r + 1) * row_bytes;

        if (r + 3 < r1) {
            const next_row0 = w + (r + 2) * row_bytes;
            const next_row1 = w + (r + 3) * row_bytes;
            @prefetch(next_row0, .{ .rw = .read, .locality = 0, .cache = .data });
            @prefetch(next_row0 + 64, .{ .rw = .read, .locality = 0, .cache = .data });
            @prefetch(next_row1, .{ .rw = .read, .locality = 0, .cache = .data });
            @prefetch(next_row1 + 64, .{ .rw = .read, .locality = 0, .cache = .data });
        }

        var total0: f32 = 0;
        var total1: f32 = 0;
        var b: usize = 0;

        while (b < nb) : (b += 1) {
            const blk0 = w0 + b * 144;
            const blk1 = w1 + b * 144;

            if (b + 3 < nb) {
                const pf0 = w0 + (b + 3) * 144;
                const pf1 = w1 + (b + 3) * 144;
                @prefetch(pf0, .{ .rw = .read, .locality = 0, .cache = .data });
                @prefetch(pf0 + 64, .{ .rw = .read, .locality = 0, .cache = .data });
                @prefetch(pf1, .{ .rw = .read, .locality = 0, .cache = .data });
                @prefetch(pf1 + 64, .{ .rw = .read, .locality = 0, .cache = .data });
            }

            const xd_b = xd[b];
            const d0 = f16to32_q4(blk0[0..2]) * xd_b;
            const dmin0 = f16to32_q4(blk0[2..4]) * xd_b;
            const scales0 = blk0 + 4;

            const d1 = f16to32_q4(blk1[0..2]) * xd_b;
            const dmin1 = f16to32_q4(blk1[2..4]) * xd_b;
            const scales1 = blk1 + 4;

            var a0: @Vector(32, i32) = @splat(0);
            var a1: @Vector(32, i32) = @splat(0);
            var a2: @Vector(32, i32) = @splat(0);
            var a3: @Vector(32, i32) = @splat(0);

            var b0: @Vector(32, i32) = @splat(0);
            var b1: @Vector(32, i32) = @splat(0);
            var b2: @Vector(32, i32) = @splat(0);
            var b3: @Vector(32, i32) = @splat(0);

            var summ0: i32 = 0;
            var summ1: i32 = 0;

            inline for (0..4) |j| {
                const act_base = xq + (b * 256 + j * 64);
                // Activations loaded once for both rows!
                const x0: @Vector(32, i16) = @as(@Vector(32, i16), @as(@Vector(32, i8), act_base[0..32].*));
                const x1: @Vector(32, i16) = @as(@Vector(32, i16), @as(@Vector(32, i8), (act_base + 32)[0..32].*));

                // Row 0
                const q0 = blk0 + 16 + j * 32;
                const qv0: @Vector(32, u8) = q0[0..32].*;
                const lo0 = qv0 & @as(@Vector(32, u8), @splat(0xF));
                const hi0 = qv0 >> @as(@Vector(32, u3), @splat(4));
                const s0_0 = scaleMinK4(2 * j, scales0);
                const s1_0 = scaleMinK4(2 * j + 1, scales0);

                const p0_0 = @as(@Vector(32, i32), @as(@Vector(32, i16), lo0) * x0) * @as(@Vector(32, i32), @splat(@as(i32, s0_0.sc)));
                const p1_0 = @as(@Vector(32, i32), @as(@Vector(32, i16), hi0) * x1) * @as(@Vector(32, i32), @splat(@as(i32, s1_0.sc)));

                // Row 1
                const q1 = blk1 + 16 + j * 32;
                const qv1: @Vector(32, u8) = q1[0..32].*;
                const lo1 = qv1 & @as(@Vector(32, u8), @splat(0xF));
                const hi1 = qv1 >> @as(@Vector(32, u3), @splat(4));
                const s0_1 = scaleMinK4(2 * j, scales1);
                const s1_1 = scaleMinK4(2 * j + 1, scales1);

                const p0_1 = @as(@Vector(32, i32), @as(@Vector(32, i16), lo1) * x0) * @as(@Vector(32, i32), @splat(@as(i32, s0_1.sc)));
                const p1_1 = @as(@Vector(32, i32), @as(@Vector(32, i16), hi1) * x1) * @as(@Vector(32, i32), @splat(@as(i32, s1_1.sc)));

                switch (j) {
                    0 => {
                        a0 += p0_0;
                        a1 += p1_0;
                        b0 += p0_1;
                        b1 += p1_1;
                    },
                    1 => {
                        a2 += p0_0;
                        a3 += p1_0;
                        b2 += p0_1;
                        b3 += p1_1;
                    },
                    2 => {
                        a0 += p0_0;
                        a1 += p1_0;
                        b0 += p0_1;
                        b1 += p1_1;
                    },
                    else => {
                        a2 += p0_0;
                        a3 += p1_0;
                        b2 += p0_1;
                        b3 += p1_1;
                    },
                }

                const bs0 = xbsum[b * 8 + 2 * j];
                const bs1 = xbsum[b * 8 + 2 * j + 1];
                summ0 += @as(i32, s0_0.m) * bs0 + @as(i32, s1_0.m) * bs1;
                summ1 += @as(i32, s0_1.m) * bs0 + @as(i32, s1_1.m) * bs1;
            }

            const acc_total0 = (a0 + a1) + (a2 + a3);
            const acc_total1 = (b0 + b1) + (b2 + b3);
            total0 += d0 * @as(f32, @floatFromInt(@reduce(.Add, acc_total0))) - dmin0 * @as(f32, @floatFromInt(summ0));
            total1 += d1 * @as(f32, @floatFromInt(@reduce(.Add, acc_total1))) - dmin1 * @as(f32, @floatFromInt(summ1));
        }

        out[r + 0] = if (std.math.isNan(total0) or std.math.isInf(total0)) 0.0 else total0;
        out[r + 1] = if (std.math.isNan(total1) or std.math.isInf(total1)) 0.0 else total1;
    }

    // Residual single row loop if r1 - r0 is odd
    while (r < r1) : (r += 1) {
        const w_row = w + r * row_bytes;
        var total: f32 = 0;
        var b: usize = 0;
        while (b < nb) : (b += 1) {
            const blk = w_row + b * 144;
            const d = f16to32_q4(blk[0..2]) * xd[b];
            const dmin = f16to32_q4(blk[2..4]) * xd[b];
            const scales = blk + 4;

            var a0: @Vector(32, i32) = @splat(0);
            var a1: @Vector(32, i32) = @splat(0);
            var summ: i32 = 0;

            inline for (0..4) |j| {
                const q = blk + 16 + j * 32;
                const qv: @Vector(32, u8) = q[0..32].*;
                const lo = qv & @as(@Vector(32, u8), @splat(0xF));
                const hi = qv >> @as(@Vector(32, u3), @splat(4));
                const s0 = scaleMinK4(2 * j, scales);
                const s1 = scaleMinK4(2 * j + 1, scales);
                const act_base = xq + (b * 256 + j * 64);

                const s0_splat: @Vector(32, i32) = @splat(@as(i32, s0.sc));
                const s1_splat: @Vector(32, i32) = @splat(@as(i32, s1.sc));
                const vlo: @Vector(32, i16) = @as(@Vector(32, i16), lo);
                const vhi: @Vector(32, i16) = @as(@Vector(32, i16), hi);
                const x0: @Vector(32, i16) = @as(@Vector(32, i16), @as(@Vector(32, i8), act_base[0..32].*));
                const x1: @Vector(32, i16) = @as(@Vector(32, i16), @as(@Vector(32, i8), (act_base + 32)[0..32].*));

                a0 += @as(@Vector(32, i32), vlo * x0) * s0_splat;
                a1 += @as(@Vector(32, i32), vhi * x1) * s1_splat;
                summ += @as(i32, s0.m) * xbsum[b * 8 + 2 * j] + @as(i32, s1.m) * xbsum[b * 8 + 2 * j + 1];
            }
            total += d * @as(f32, @floatFromInt(@reduce(.Add, a0 + a1))) - dmin * @as(f32, @floatFromInt(summ));
        }
        out[r] = if (std.math.isNan(total) or std.math.isInf(total)) 0.0 else total;
    }
}

/// Q6_K row range × int8 activations (one scale per 256 in xd), out[r] for r in r0..r1.
/// Moved from llm.zig so it builds per CPU tier (znver4 + ReleaseFast on Zen 4).
pub fn q6kMatvecRange(
    w: [*]const u8,
    row_bytes: usize,
    xq: [*]const i8,
    xd: [*]const f32,
    out: [*]f32,
    r0: usize,
    r1: usize,
    in: usize,
) callconv(.c) void {
    const nb = in / 256;
    for (r0..r1) |r| {
        const row = w + r * row_bytes;
        if (r + 1 < r1) {
            @prefetch(row + row_bytes, .{ .rw = .read, .locality = 0, .cache = .data });
            @prefetch(row + row_bytes + 64, .{ .rw = .read, .locality = 0, .cache = .data });
        }
        var total: f32 = 0;
        for (0..nb) |b| {
            const blk = row + b * 210;
            if (b + 3 < nb) {
                const pf = blk + 3 * 210;
                inline for (.{ 0, 64, 128, 192 }) |o| @prefetch(pf + o, .{ .rw = .read, .locality = 0, .cache = .data });
            }
            var sumi: i32 = 0;
            for (0..2) |n| {
                const ql = blk + n * 64;
                const qh = blk + 128 + n * 32;
                const sc: *const [8]i8 = @ptrCast(blk + 192 + n * 8);
                const V32 = @Vector(32, u8);
                const m4: V32 = @splat(0xF);
                const m3: V32 = @splat(3);
                const l0: V32 = ql[0..32].*;
                const l1: V32 = ql[32..64].*;
                const h: V32 = qh[0..32].*;
                const q = [4]V32{
                    (l0 & m4) | ((h & m3) << @splat(4)),
                    (l1 & m4) | (((h >> @splat(2)) & m3) << @splat(4)),
                    (l0 >> @splat(4)) | (((h >> @splat(4)) & m3) << @splat(4)),
                    (l1 >> @splat(4)) | (((h >> @splat(6)) & m3) << @splat(4)),
                };
                const x = xq + b * 256 + n * 128;
                for (0..4) |g| {
                    const qs: [32]i8 = @bitCast(@as(@Vector(32, i8), @bitCast(q[g])) - @as(@Vector(32, i8), @splat(32)));
                    const H = @Vector(16, i16);
                    const a0: H = @as(@Vector(16, i8), qs[0..16].*);
                    const a1: H = @as(@Vector(16, i8), qs[16..32].*);
                    const x0: H = @as(@Vector(16, i8), x[g * 32 ..][0..16].*);
                    const x1: H = @as(@Vector(16, i8), x[g * 32 + 16 ..][0..16].*);
                    sumi += @as(i32, sc[2 * g]) * @reduce(.Add, @as(@Vector(16, i32), a0 * x0)) +
                        @as(i32, sc[2 * g + 1]) * @reduce(.Add, @as(@Vector(16, i32), a1 * x1));
                }
            }
            total += f16to32_q4(blk + 208) * xd[b] * @as(f32, @floatFromInt(sumi));
        }
        out[r] = if (std.math.isNan(total) or std.math.isInf(total)) 0.0 else total;
    }
}

/// Pairwise int16 multiply-add, 32 lanes -> 16 int32 (the vpmaddwd / vpdpwssd shape).
inline fn madd16(a: @Vector(32, i16), b: @Vector(32, i16)) @Vector(16, i32) {
    const p = @as(@Vector(32, i32), a) * @as(@Vector(32, i32), b);
    const ev = comptime blk: {
        var m: [16]i32 = undefined;
        for (&m, 0..) |*v, i| v.* = @intCast(2 * i);
        break :blk m;
    };
    const od = comptime blk: {
        var m: [16]i32 = undefined;
        for (&m, 0..) |*v, i| v.* = @intCast(2 * i + 1);
        break :blk m;
    };
    return @shuffle(i32, p, undefined, ev) + @shuffle(i32, p, undefined, od);
}

/// R rows x T tokens Q8_0 micro-tile: per-block int dot stays in 16 lanes and is scaled into a
/// float vector accumulator; one horizontal reduce per (row, token) at the end.
inline fn q8Tile(comptime R: usize, comptime T: usize, w: [*]const u8, row_bytes: usize, xq: [*]const i8, xs: [*]const f32, out: [*]f32, r: usize, t0: usize, in: usize, rows_total: usize) void {
    const nb = in / 32;
    var acc: [R][T]@Vector(16, f32) = undefined;
    inline for (0..R) |i| inline for (0..T) |j| {
        acc[i][j] = @splat(0);
    };
    for (0..nb) |b| {
        var wv: [R]@Vector(32, i16) = undefined;
        var wd: [R]f32 = undefined;
        inline for (0..R) |i| {
            const blk = w + (r + i) * row_bytes + b * 34;
            if (b + 8 < nb) @prefetch(blk + 8 * 34, .{ .rw = .read, .locality = 3, .cache = .data });
            wd[i] = f16to32_q4(blk);
            wv[i] = @as(@Vector(32, i8), @bitCast(@as(@Vector(32, u8), blk[2..34].*)));
        }
        inline for (0..T) |j| {
            const xv: @Vector(32, i16) = @as(@Vector(32, i8), xq[(t0 + j) * in + b * 32 ..][0..32].*);
            const xd = xs[(t0 + j) * nb + b];
            inline for (0..R) |i| {
                const d: @Vector(16, f32) = @splat(wd[i] * xd);
                acc[i][j] = @mulAdd(@Vector(16, f32), @floatFromInt(madd16(wv[i], xv)), d, acc[i][j]);
            }
        }
    }
    inline for (0..R) |i| inline for (0..T) |j| {
        const s = @reduce(.Add, acc[i][j]);
        out[(t0 + j) * rows_total + r + i] = if (std.math.isNan(s) or std.math.isInf(s)) 0.0 else s;
    };
}

const has_vnni512 = builtin.cpu.arch == .x86_64 and
    std.Target.x86.featureSetHas(builtin.cpu.features, .avx512vnni) and
    std.Target.x86.featureSetHas(builtin.cpu.features, .avx512bw);

/// acc += sum over each 4-byte group of a(u8) * b(i8): one vpdpbusd (AVX-512 VNNI).
inline fn dpbusd(acc: @Vector(16, i32), a: @Vector(64, u8), b: @Vector(64, i8)) @Vector(16, i32) {
    return asm ("vpdpbusd %[b], %[a], %[r]"
        : [r] "=v" (-> @Vector(16, i32)),
        : [a] "v" (a),
          [b] "v" (b),
          [acc] "0" (acc),
    );
}

/// Like q8Tile, but two Q8_0 blocks per vpdpbusd. Weights are biased to u8 (w ^ 0x80 = w + 128)
/// and each accumulator starts at -128 * (sum of x per 4-byte group), so the result is w . x.
/// Lanes 0-7 hold block b, lanes 8-15 block b+1. `in` must be a multiple of 64.
inline fn q8TileDp(comptime R: usize, comptime T: usize, w: [*]const u8, row_bytes: usize, xq: [*]const i8, xs: [*]const f32, out: [*]f32, r: usize, t0: usize, in: usize, rows_total: usize) void {
    const nb = in / 32;
    const lo8 = comptime blk: {
        var m: [16]bool = undefined;
        for (&m, 0..) |*v, i| v.* = i < 8;
        break :blk m;
    };
    const cat = comptime blk: {
        var m: [64]i32 = undefined;
        for (&m, 0..) |*v, i| v.* = if (i < 32) @intCast(i) else -@as(i32, @intCast(i - 32)) - 1;
        break :blk m;
    };
    const ones: @Vector(64, u8) = @splat(1);
    const bias: @Vector(64, u8) = @splat(0x80);
    var acc: [R][T]@Vector(16, f32) = undefined;
    inline for (0..R) |i| inline for (0..T) |j| {
        acc[i][j] = @splat(0);
    };
    var b: usize = 0;
    while (b < nb) : (b += 2) {
        var wu: [R]@Vector(64, u8) = undefined;
        var wsc: [R]@Vector(16, f32) = undefined;
        inline for (0..R) |i| {
            const b0 = w + (r + i) * row_bytes + b * 34;
            const b1 = b0 + 34;
            if (b + 8 < nb) @prefetch(b0 + 8 * 34, .{ .rw = .read, .locality = 3, .cache = .data });
            const v0: @Vector(32, u8) = b0[2..34].*;
            const v1: @Vector(32, u8) = b1[2..34].*;
            wu[i] = @shuffle(u8, v0, v1, cat) ^ bias;
            wsc[i] = @select(f32, lo8, @as(@Vector(16, f32), @splat(f16to32_q4(b0))), @as(@Vector(16, f32), @splat(f16to32_q4(b1))));
        }
        inline for (0..T) |j| {
            const xv: @Vector(64, i8) = xq[(t0 + j) * in + b * 32 ..][0..64].*;
            const corr = -(dpbusd(@splat(0), ones, xv) << @splat(7));
            const xb = xs + (t0 + j) * nb + b;
            const xsc = @select(f32, lo8, @as(@Vector(16, f32), @splat(xb[0])), @as(@Vector(16, f32), @splat(xb[1])));
            inline for (0..R) |i| {
                const dot = dpbusd(corr, wu[i], xv);
                acc[i][j] = @mulAdd(@Vector(16, f32), @floatFromInt(dot), wsc[i] * xsc, acc[i][j]);
            }
        }
    }
    inline for (0..R) |i| inline for (0..T) |j| {
        const s = @reduce(.Add, acc[i][j]);
        out[(t0 + j) * rows_total + r + i] = if (std.math.isNan(s) or std.math.isInf(s)) 0.0 else s;
    };
}

/// Batched Q8_0 GEMM, register-tiled 4 rows x 4 tokens (same signature and output as q8Gemm).
pub fn q8GemmTiled(w: [*]const u8, row_bytes: usize, xq: [*]const i8, xs: [*]const f32, out: [*]f32, r0: usize, r1: usize, seq: usize, in: usize, rows_total: usize) callconv(.c) void {
    @setEvalBranchQuota(20000);
    var r = r0;
    while (r < r1) : (r += 4) {
        const nr = @min(4, r1 - r);
        var t: usize = 0;
        while (t < seq) : (t += 4) {
            const nt = @min(4, seq - t);
            switch (nr) {
                inline 1...4 => |R| switch (nt) {
                    inline 1...4 => |T| if (T >= 2 and has_vnni512 and in % 64 == 0) q8TileDp(R, T, w, row_bytes, xq, xs, out, r, t, in, rows_total) else q8Tile(R, T, w, row_bytes, xq, xs, out, r, t, in, rows_total),
                    else => unreachable,
                },
                else => unreachable,
            }
        }
    }
}

/// AMD-style repacked Q8_0 (after AOCL lpgemm's u8s8s32 layout). One record per (16-row group,
/// 32-wide block): 8 x 64 bytes of weights where each 64-byte line holds 16 rows x 4 consecutive
/// k (so one vpdpbusd covers 16 rows), then 16 f32 row scales, then 16 i32 corrections
/// (-128 * sum of the row's 32 weights) that cancel the +128 bias on u8 activations.
pub const Q8RP_REC = 640;

pub fn repackQ8_0(src: [*]const u8, row_bytes: usize, rows: usize, in: usize, dst: [*]u8) void {
    const nb = in / 32;
    for (0..rows / 16) |g| for (0..nb) |b| {
        const rec = dst + (g * nb + b) * Q8RP_REC;
        const scl: *[16]f32 = @ptrCast(@alignCast(rec + 512));
        const cor: *[16]i32 = @ptrCast(@alignCast(rec + 576));
        for (0..16) |r| {
            const blk = src + (g * 16 + r) * row_bytes + b * 34;
            scl[r] = f16to32_q4(blk);
            var s: i32 = 0;
            for (0..32) |e| {
                s += @as(i8, @bitCast(blk[2 + e]));
                rec[(e / 4) * 64 + r * 4 + e % 4] = blk[2 + e];
            }
            cor[r] = -128 * s;
        }
    };
}

inline fn dpbusdAny(acc: @Vector(16, i32), a: @Vector(64, u8), b: @Vector(64, i8)) @Vector(16, i32) {
    if (has_vnni512) return dpbusd(acc, a, b);
    const aa: [64]u8 = a;
    const bb: [64]i8 = b;
    var o: [16]i32 = acc;
    for (0..16) |l| for (0..4) |j| {
        o[l] += @as(i32, aa[l * 4 + j]) * bb[l * 4 + j];
    };
    return o;
}

/// One 16-row group x T tokens on the repacked layout: 8 vpdpbusd per block per token into an
/// int32 accumulator (no horizontal work), then one convert + scale + FMA per block per token.
inline fn q8rpTile(comptime T: usize, wp: [*]const u8, xu8: [*]const u8, xs: [*]const f32, out: [*]f32, g: usize, t0: usize, in: usize, rows_total: usize) void {
    const nb = in / 32;
    var facc: [T]@Vector(16, f32) = undefined;
    inline for (0..T) |t| facc[t] = @splat(0);
    for (0..nb) |b| {
        const rec = wp + (g * nb + b) * Q8RP_REC;
        if (b + 2 < nb) @prefetch(rec + 2 * Q8RP_REC, .{ .rw = .read, .locality = 3, .cache = .data });
        const dw: @Vector(16, f32) = @as(*const [16]f32, @ptrCast(@alignCast(rec + 512))).*;
        const corr: @Vector(16, i32) = @as(*const [16]i32, @ptrCast(@alignCast(rec + 576))).*;
        var ia: [T]@Vector(16, i32) = undefined;
        inline for (0..T) |t| ia[t] = corr;
        inline for (0..8) |gi| {
            const wv: @Vector(64, i8) = @bitCast(@as(*const [64]u8, @ptrCast(@alignCast(rec + gi * 64))).*);
            inline for (0..T) |t| {
                const xw = std.mem.readInt(u32, xu8[(t0 + t) * in + b * 32 + gi * 4 ..][0..4], .little);
                ia[t] = dpbusdAny(ia[t], @bitCast(@as(@Vector(16, u32), @splat(xw))), wv);
            }
        }
        inline for (0..T) |t| {
            const sc = dw * @as(@Vector(16, f32), @splat(xs[(t0 + t) * nb + b]));
            facc[t] = @mulAdd(@Vector(16, f32), @floatFromInt(ia[t]), sc, facc[t]);
        }
    }
    inline for (0..T) |t| {
        var v: [16]f32 = facc[t];
        for (&v) |*e| e.* = if (std.math.isNan(e.*) or std.math.isInf(e.*)) 0.0 else e.*;
        out[(t0 + t) * rows_total + g * 16 ..][0..16].* = v;
    }
}

/// Repacked Q8_0 GEMM over rows r0..r1 (multiples of 16) x seq tokens. xu8 = int8 activations
/// ^ 0x80 (biased to u8), xs = per-32 activation scales. out is seq x rows_total row-major.
pub fn q8RpGemm(wp: [*]const u8, xu8: [*]const u8, xs: [*]const f32, out: [*]f32, r0: usize, r1: usize, seq: usize, in: usize, rows_total: usize) callconv(.c) void {
    @setEvalBranchQuota(20000);
    var g = r0 / 16;
    while (g < r1 / 16) : (g += 1) {
        var t: usize = 0;
        while (t < seq) : (t += 8) {
            switch (@min(8, seq - t)) {
                inline 1...8 => |T| q8rpTile(T, wp, xu8, xs, out, g, t, in, rows_total),
                else => unreachable,
            }
        }
    }
}

test "q8Gemm matches scalar f32 reference across seq, odd rows, in=96/128, and NaN clamp" {
    const a = std.testing.allocator;
    const rows: usize = 7;
    var prng = std.Random.DefaultPrng.init(0x1174_2026_1212);
    const rnd = prng.random();

    for ([_]usize{ 96, 128 }) |in| {
        const nb = in / 32;
        const row_bytes = nb * 34;
        const w = try a.alloc(u8, rows * row_bytes);
        defer a.free(w);

        for (0..rows) |r| {
            for (0..nb) |b| {
                const blk = w[(r * nb + b) * 34 ..];
                const raw_scale: u16 = @intCast(0x2000 + rnd.uintLessThan(u16, 0x1800));
                std.mem.writeInt(u16, blk[0..2], raw_scale, .little);
                for (2..34) |e| blk[e] = rnd.int(u8);
            }
        }

        for ([_]usize{ 1, 3, 5 }) |seq| {
            const xq = try a.alloc(i8, seq * in);
            defer a.free(xq);
            const xs = try a.alloc(f32, seq * nb);
            defer a.free(xs);
            const out = try a.alloc(f32, seq * rows);
            defer a.free(out);

            for (xq) |*v| v.* = rnd.int(i8);
            for (xs) |*v| v.* = 0.01 + rnd.float(f32) * 0.05;

            q8Gemm(w.ptr, row_bytes, xq.ptr, xs.ptr, out.ptr, 0, rows, seq, in, rows);

            for (0..seq) |t| {
                for (0..rows) |r| {
                    var ref: f32 = 0;
                    for (0..nb) |b| {
                        const blk = w[(r * nb + b) * 34 ..];
                        const ws = f16to32_q4(blk.ptr);
                        var dot: i32 = 0;
                        for (0..32) |e| {
                            dot += @as(i32, @as(i8, @bitCast(blk[2 + e]))) * @as(i32, xq[t * in + b * 32 + e]);
                        }
                        ref += ws * xs[t * nb + b] * @as(f32, @floatFromInt(dot));
                    }
                    const got = out[t * rows + r];
                    try std.testing.expect(!std.math.isNan(got) and !std.math.isInf(got));
                    const rel_diff = @abs(got - ref) / @max(@abs(ref), @as(f32, 1e-6));
                    try std.testing.expect(rel_diff < 1e-5);
                }
            }

            // Inject one NaN-producing block via activation scale and check clamp to 0.0.
            xs[0 * nb + 1] = std.math.nan(f32);
            q8Gemm(w.ptr, row_bytes, xq.ptr, xs.ptr, out.ptr, 0, rows, seq, in, rows);
            for (0..rows) |r| {
                try std.testing.expectEqual(@as(f32, 0.0), out[r]);
            }
        }
    }
}
