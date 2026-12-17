//! Host micro-benchmark: q8Gemm vs q8GemmTiled, one core. zig run -O ReleaseFast -mcpu=native src/simd/bench_q8gemm.zig
const std = @import("std");
const k = @import("lab_kernels.zig");

fn rdtsc() u64 {
    var lo: u32 = undefined;
    var hi: u32 = undefined;
    asm volatile ("rdtsc"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
    );
    return (@as(u64, hi) << 32) | lo;
}

pub fn main() !void {
    const rows = 512;
    const in = 4096;
    const seq = 32;
    const nb = in / 32;
    const a = std.heap.page_allocator;
    const w = try a.alloc(u8, rows * nb * 34);
    const xq = try a.alloc(i8, seq * in);
    const xs = try a.alloc(f32, seq * nb);
    const o1 = try a.alloc(f32, seq * rows);
    const o2 = try a.alloc(f32, seq * rows);
    var prng = std.Random.DefaultPrng.init(1);
    const rnd = prng.random();
    rnd.bytes(w);
    for (0..rows * nb) |b| std.mem.writeInt(u16, w[b * 34 ..][0..2], 0x2000, .little);
    for (xq) |*v| v.* = rnd.int(i8);
    for (xs) |*v| v.* = 0.01 + rnd.float(f32) * 0.01;

    // Repacked copy for q8RpGemm
    const wp = try a.alignedAlloc(u8, .@"64", rows / 16 * nb * k.Q8RP_REC);
    k.repackQ8_0(w.ptr, nb * 34, rows, in, wp.ptr);
    const xu8 = try a.alloc(u8, seq * in);
    for (xq, xu8) |q, *u| u.* = @as(u8, @bitCast(q)) ^ 0x80;
    const o3 = try a.alloc(f32, seq * rows);
    var best_rp: u64 = std.math.maxInt(u64);
    for (0..5) |_| {
        const c0 = rdtsc();
        k.q8RpGemm(wp.ptr, xu8.ptr, xs.ptr, o3.ptr, 0, rows, seq, in, rows);
        best_rp = @min(best_rp, rdtsc() - c0);
    }
    const macs: f64 = @floatFromInt(rows * in * seq);
    var best = [2]u64{ std.math.maxInt(u64), std.math.maxInt(u64) };
    for (0..5) |_| {
        var c0 = rdtsc();
        k.q8Gemm(w.ptr, nb * 34, xq.ptr, xs.ptr, o1.ptr, 0, rows, seq, in, rows);
        best[0] = @min(best[0], rdtsc() - c0);
        c0 = rdtsc();
        k.q8GemmTiled(w.ptr, nb * 34, xq.ptr, xs.ptr, o2.ptr, 0, rows, seq, in, rows);
        best[1] = @min(best[1], rdtsc() - c0);
    }
    // f64 reference: exact per-block int dot, scaled per block
    var max_diff: f64 = 0;
    var max_diff_rp: f64 = 0;
    var max_abs: f64 = 0;
    for (0..seq) |t| for (0..rows) |r| {
        var ref: f64 = 0;
        for (0..nb) |b| {
            const blk = w[(r * nb + b) * 34 ..];
            const d: f64 = @as(f16, @bitCast(std.mem.readInt(u16, blk[0..2], .little)));
            var dot: i64 = 0;
            for (0..32) |e| dot += @as(i64, @as(i8, @bitCast(blk[2 + e]))) * xq[t * in + b * 32 + e];
            ref += d * xs[t * nb + b] * @as(f64, @floatFromInt(dot));
        }
        max_diff = @max(max_diff, @abs(ref - o2[t * rows + r]));
        max_diff_rp = @max(max_diff_rp, @abs(ref - o3[t * rows + r]));
        max_abs = @max(max_abs, @abs(ref));
    };
    const max_rel = max_diff / max_abs;
    std.debug.print("repacked {d:.2} MAC/tsc-cycle  max diff / max |out| {e}\n", .{ macs / @as(f64, @floatFromInt(best_rp)), max_diff_rp / max_abs });
    std.debug.print("old   {d:.2} MAC/tsc-cycle\ntiled {d:.2} MAC/tsc-cycle  speedup {d:.2}x  max diff / max |out| {e}\n", .{
        macs / @as(f64, @floatFromInt(best[0])),                             macs / @as(f64, @floatFromInt(best[1])),
        @as(f64, @floatFromInt(best[0])) / @as(f64, @floatFromInt(best[1])), max_rel,
    });
}
