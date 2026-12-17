//! ResonMath Micro-Benchmarking Lab: Cycle-accurate comparative analysis.
//! Compares legacy IEEE-style Int8 multiply-accumulate against ResonMath Ternary Bitwise Popcount.
//!
//! Build:
//!   zig build-exe src/simd/reson_lab.zig -O ReleaseFast
//!   .\reson_lab.exe

const std = @import("std");
const builtin = @import("builtin");
const k = @import("lab_kernels.zig");
const r = @import("reson_kernels.zig");
const mlp = @import("reson_mlp.zig");

const ROWS: usize = 512;
const COLS: usize = 4096;
const ROUNDS: usize = 31;

// Legacy int8 buffers (ROWS * COLS bytes = 2,097,152 bytes = 2 MiB)
var legacy_weights: [ROWS * COLS]i8 align(64) = undefined;
var legacy_act: [COLS]i8 align(64) = undefined;
var legacy_out: [ROWS]i32 align(64) = undefined;

// ResonMath dual-rail bitplanes:
// For COLS = 4096, each row has 4096 bits = 64 u64 words (512 bytes per rail).
// ROWS * 64 u64 words = 32,768 u64 = 262,144 bytes per rail.
// Total weights = 512 KiB (4x smaller than legacy int8!)
const WORDS_PER_ROW: usize = COLS / 64;
var reson_w_pos: [ROWS * WORDS_PER_ROW]u64 align(64) = undefined;
var reson_w_neg: [ROWS * WORDS_PER_ROW]u64 align(64) = undefined;
var reson_act_pos: [WORDS_PER_ROW]u64 align(64) = undefined;
var reson_act_neg: [WORDS_PER_ROW]u64 align(64) = undefined;
var reson_out: [ROWS]i64 align(64) = undefined;

// ResonMLP end-to-end buffers (512 -> 512 -> 64)
var mlp_w1: [mlp.HIDDEN_DIM]r.Bitplane512 align(64) = undefined;
var mlp_w2: [mlp.OUTPUT_DIM]r.Bitplane512 align(64) = undefined;
var mlp_input: r.Bitplane512 align(64) = undefined;
var mlp_out: mlp.ResonMlpOutput = undefined;

inline fn rdtsc() u64 {
    var lo: u32 = undefined;
    var hi: u32 = undefined;
    asm volatile ("rdtsc"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
    );
    return (@as(u64, hi) << 32) | lo;
}

var legacy_ptr: *const fn ([*]const i8, [*]const i8, [*]i32, usize, usize) callconv(.c) void = &k.matvecFastC;

fn runResonPopcount(w_p: [*]const u64, w_n: [*]const u64, a_p: [*]const u64, a_n: [*]const u64, y: [*]i64, rows: usize, cols: usize) callconv(.c) void {
    const words_per_row = cols / 64;
    for (0..rows) |r_idx| {
        const off = r_idx * words_per_row;
        y[r_idx] = r.ternaryDotAvx512(w_p[off..][0..words_per_row], w_n[off..][0..words_per_row], a_p[0..words_per_row], a_n[0..words_per_row]);
    }
}

var reson_ptr: *const fn ([*]const u64, [*]const u64, [*]const u64, [*]const u64, [*]i64, usize, usize) callconv(.c) void = &runResonPopcount;

fn runResonMlpForward(in: *const r.Bitplane512, w1: [*]const r.Bitplane512, w2: [*]const r.Bitplane512, th: i32, out: *mlp.ResonMlpOutput) callconv(.c) void {
    out.* = mlp.forwardAvx512(in.*, w1[0..mlp.HIDDEN_DIM], w2[0..mlp.OUTPUT_DIM], th);
}

var mlp_ptr: *const fn (*const r.Bitplane512, [*]const r.Bitplane512, [*]const r.Bitplane512, i32, *mlp.ResonMlpOutput) callconv(.c) void = &runResonMlpForward;

pub fn main() void {
    var prng = std.Random.DefaultPrng.init(0x5EED_2026_1025);
    const random = prng.random();

    // 1. Initialize legacy weights and activations
    for (&legacy_weights) |*w| w.* = @as(i8, @truncate(random.int(i16)));
    for (&legacy_act) |*a| a.* = @as(i8, @truncate(random.int(i16)));

    // 2. Initialize ResonMath dual-rail bitplanes
    for (0..ROWS * WORDS_PER_ROW) |idx| {
        const p = random.int(u64);
        const n = random.int(u64) & ~p; // Strictly disjoint
        reson_w_pos[idx] = p;
        reson_w_neg[idx] = n;
    }
    for (0..WORDS_PER_ROW) |idx| {
        const p = random.int(u64);
        const n = random.int(u64) & ~p;
        reson_act_pos[idx] = p;
        reson_act_neg[idx] = n;
    }

    // 3. Initialize ResonMLP layers (512 -> 512 -> 64)
    for (&mlp_w1) |*w| {
        for (&w.pos) |*p| p.* = random.int(u64);
        for (&w.neg) |*n| n.* = random.int(u64);
        for (&w.pos, &w.neg) |*p, *n| {
            const overlap = p.* & n.*;
            p.* &= ~overlap;
            n.* &= ~overlap;
        }
    }
    for (&mlp_w2) |*w| {
        for (&w.pos) |*p| p.* = random.int(u64);
        for (&w.neg) |*n| n.* = random.int(u64);
        for (&w.pos, &w.neg) |*p, *n| {
            const overlap = p.* & n.*;
            p.* &= ~overlap;
            n.* &= ~overlap;
        }
    }
    for (&mlp_input.pos) |*p| p.* = random.int(u64);
    for (&mlp_input.neg) |*n| n.* = random.int(u64);
    for (&mlp_input.pos, &mlp_input.neg) |*p, *n| {
        const overlap = p.* & n.*;
        p.* &= ~overlap;
        n.* &= ~overlap;
    }

    var legacy_ticks: [ROUNDS]u64 = undefined;
    var reson_ticks: [ROUNDS]u64 = undefined;
    var mlp_ticks: [ROUNDS]u64 = undefined;
    var legacy_check: u64 = 0;
    var reson_check: u64 = 0;
    var mlp_check: u64 = 0;

    // Warm up caches
    @as(*volatile @TypeOf(legacy_ptr), &legacy_ptr).*(&legacy_weights, &legacy_act, &legacy_out, ROWS, COLS);
    @as(*volatile @TypeOf(reson_ptr), &reson_ptr).*(&reson_w_pos, &reson_w_neg, &reson_act_pos, &reson_act_neg, &reson_out, ROWS, COLS);
    @as(*volatile @TypeOf(mlp_ptr), &mlp_ptr).*(&mlp_input, &mlp_w1, &mlp_w2, 16, &mlp_out);

    // Benchmark rounds
    for (0..ROUNDS) |rnd| {
        // Benchmark Legacy Int8 Matvec (512 x 4096 = 2,097,152 MACs)
        const t0 = rdtsc();
        @as(*volatile @TypeOf(legacy_ptr), &legacy_ptr).*(&legacy_weights, &legacy_act, &legacy_out, ROWS, COLS);
        const t1 = rdtsc();
        legacy_ticks[rnd] = t1 -% t0;
        for (legacy_out) |o| legacy_check = legacy_check *% 31 +% @as(u64, @bitCast(@as(i64, o)));

        // Benchmark ResonMath Ternary Popcount (512 x 4096 = 2,097,152 synapses)
        const t2 = rdtsc();
        @as(*volatile @TypeOf(reson_ptr), &reson_ptr).*(&reson_w_pos, &reson_w_neg, &reson_act_pos, &reson_act_neg, &reson_out, ROWS, COLS);
        const t3 = rdtsc();
        reson_ticks[rnd] = t3 -% t2;
        for (reson_out) |o| reson_check = reson_check *% 31 +% @as(u64, @bitCast(o));

        // Benchmark ResonMLP Full Forward Pass (512 -> 512 -> 64 = 294,912 synapses + threshold + argmax)
        const t4 = rdtsc();
        @as(*volatile @TypeOf(mlp_ptr), &mlp_ptr).*(&mlp_input, &mlp_w1, &mlp_w2, 16, &mlp_out);
        const t5 = rdtsc();
        mlp_ticks[rnd] = t5 -% t4;
        mlp_check = mlp_check *% 31 +% @as(u64, mlp_out.best_class) +% @as(u64, @bitCast(@as(i64, mlp_out.max_logit)));
    }

    // Sort to extract medians
    std.mem.sort(u64, &legacy_ticks, {}, std.sort.asc(u64));
    std.mem.sort(u64, &reson_ticks, {}, std.sort.asc(u64));
    std.mem.sort(u64, &mlp_ticks, {}, std.sort.asc(u64));

    const legacy_p50 = legacy_ticks[ROUNDS / 2];
    const reson_p50 = reson_ticks[ROUNDS / 2];
    const mlp_p50 = mlp_ticks[ROUNDS / 2];

    const total_ops: f64 = @as(f64, @floatFromInt(ROWS * COLS));
    const legacy_ops_per_tick = total_ops / @as(f64, @floatFromInt(legacy_p50));
    const reson_ops_per_tick = total_ops / @as(f64, @floatFromInt(reson_p50));
    const speedup = @as(f64, @floatFromInt(legacy_p50)) / @as(f64, @floatFromInt(reson_p50));

    // At 4.2 GHz base clock:
    const mlp_ns_est = (@as(f64, @floatFromInt(mlp_p50)) / 4.2);
    const mlp_inferences_per_sec = 4_200_000_000.0 / @as(f64, @floatFromInt(mlp_p50));

    std.debug.print(
        \\================================================================================
        \\ResonMath vs. Legacy Math Silicon Benchmark (Shape: {d} rows x {d} cols)
        \\================================================================================
        \\Total Synaptic Evaluations: {d:10} ops
        \\
        \\Memory Footprint:
        \\  - Legacy Int8 Weights:    2,097,152 bytes (2.00 MiB)
        \\  - ResonMath Dual-Rail:      524,288 bytes (0.50 MiB)  -> 4.0x Memory Compression!
        \\
        \\CPU Clock Cycle Results (p50 Median over {d} rounds):
        \\  - Legacy Int8 Matvec:     {d:10} cycles ({d:.2} ops/cycle)
        \\  - ResonMath Popcount:     {d:10} cycles ({d:.2} ops/cycle)
        \\
        \\Speedup Ratio:              {d:.2}x FASTER
        \\================================================================================
        \\ResonMLP End-to-End Neural Forward Pass (512 inputs -> 512 hidden -> 64 outputs)
        \\================================================================================
        \\Total Synapses Evaluated:     294,912 synapses (multiplication-free!)
        \\Total Weight Footprint:        73,728 bytes (72.0 KiB - 100% L2 cache resident!)
        \\
        \\Latency & Throughput (p50 Median):
        \\  - Cycles / Full Inference:  {d:10} cycles
        \\  - Est. Physical Latency:    {d:10.1} ns (~{d:.2} microseconds @ 4.2GHz)
        \\  - Inference Throughput:     {d:10.0} full inferences / second
        \\  - Active Hidden Density:    {d:10} / 512 neurons active
        \\================================================================================
        \\Checksums: Legacy={x}, Reson={x}, Mlp={x}
        \\
    , .{
        ROWS,
        COLS,
        ROWS * COLS,
        ROUNDS,
        legacy_p50,
        legacy_ops_per_tick,
        reson_p50,
        reson_ops_per_tick,
        speedup,
        mlp_p50,
        mlp_ns_est,
        mlp_ns_est / 1000.0,
        mlp_inferences_per_sec,
        mlp_out.hidden_density,
        legacy_check,
        reson_check,
        mlp_check,
    });
}
