//! Windows/Linux twin of src/kernel/simd_lab.zig: the SAME kernels (lab_kernels.zig), buffers,
//! PRNG sequence, rounds and statistics, so Kyaotik and a hosted OS can be compared like for like.
//! Times are converted to microseconds with a TSC rate calibrated against the OS clock.
//!
//!   zig build-exe src/simd/host_lab.zig -O ReleaseFast -mcpu=<baseline|x86_64_v3|znver4>

const std = @import("std");
const builtin = @import("builtin");
const k = @import("lab_kernels.zig");

const ROWS = 512;
const COLS = 4096;
const MIX_N = 1 << 16;
const ROUNDS = 21;

var weights: [ROWS * COLS]i8 align(64) = undefined;
var act: [COLS]i8 align(64) = undefined;
var out: [ROWS]i32 align(64) = undefined;
var mix_in: [MIX_N]u64 align(64) = undefined;

extern "kernel32" fn QueryPerformanceCounter(count: *i64) callconv(.winapi) i32;
extern "kernel32" fn GetCurrentThread() callconv(.winapi) *anyopaque;
extern "kernel32" fn SetThreadAffinityMask(thread: *anyopaque, mask: usize) callconv(.winapi) usize;

/// SMT experiment: a thread pinned to the benchmark core's sibling that spins with PAUSE, like
/// an idle UEFI application processor in the firmware's wait loop.
var spin_stop = std.atomic.Value(bool).init(false);
fn siblingSpinner() void {
    _ = SetThreadAffinityMask(GetCurrentThread(), 1 << 1);
    while (!spin_stop.load(.monotonic)) std.atomic.spinLoopHint();
}
extern "kernel32" fn QueryPerformanceFrequency(freq: *i64) callconv(.winapi) i32;

inline fn rdtsc() u64 {
    var lo: u32 = undefined;
    var hi: u32 = undefined;
    asm volatile ("rdtsc"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
    );
    return (@as(u64, hi) << 32) | lo;
}

fn tscMhz() u64 {
    var f: i64 = 0;
    var q0: i64 = 0;
    var q1: i64 = 0;
    _ = QueryPerformanceFrequency(&f);
    _ = QueryPerformanceCounter(&q0);
    const t0 = rdtsc();
    while (true) {
        _ = QueryPerformanceCounter(&q1);
        if (q1 - q0 >= @divTrunc(f, 5)) break; // ~200 ms
    }
    const t1 = rdtsc();
    const secs_x1e6: u64 = @intCast(@divTrunc((q1 - q0) * 1_000_000, f));
    return (t1 - t0) / secs_x1e6;
}

const Rng = struct {
    s: u64,
    fn next(self: *Rng) u64 {
        self.s ^= self.s << 13;
        self.s ^= self.s >> 7;
        self.s ^= self.s << 17;
        return self.s;
    }
};

extern "kernel32" fn GetCommandLineA() callconv(.winapi) [*:0]const u8;

/// Called through runtime pointers, exactly as the kernel does (no inlining or specialisation on
/// the constant sizes), so host and Kyaotik run the same machine code shape.
var mv_ptr: *const fn ([*]const i8, [*]const i8, [*]i32, usize, usize) callconv(.c) void = &k.matvecC;
var mx_ptr: *const fn ([*]const u64, usize, u64) callconv(.c) u64 = &k.mixC;

pub fn main() void {
    _ = SetThreadAffinityMask(GetCurrentThread(), 1 << 0); // benchmark on logical CPU 0
    const spin = std.mem.endsWith(u8, std.mem.trimEnd(u8, std.mem.span(GetCommandLineA()), " "), " spin");
    var spinner: ?std.Thread = null;
    if (spin) spinner = std.Thread.spawn(.{}, siblingSpinner, .{}) catch null;
    defer if (spinner) |t| {
        spin_stop.store(true, .monotonic);
        t.join();
    };
    const mhz = tscMhz();
    var rng = Rng{ .s = 0x4B414F53_2026_1003 };
    var mv: [ROUNDS]u64 = undefined;
    var mx: [ROUNDS]u64 = undefined;
    var hot: [ROUNDS]u64 = undefined;
    var l2: [ROUNDS]u64 = undefined;
    var mv_check: u64 = 0;
    var mx_check: u64 = 0;
    for (0..ROUNDS) |i| {
        var w: usize = 0;
        while (w < weights.len) : (w += 8) {
            const v = rng.next();
            inline for (0..8) |b| weights[w + b] = @bitCast(@as(u8, @truncate(v >> (b * 8))));
        }
        for (&act) |*a| a.* = @bitCast(@as(u8, @truncate(rng.next())));
        const t0 = rdtsc();
        @as(*volatile @TypeOf(mv_ptr), &mv_ptr).*(&weights, &act, &out, ROWS, COLS);
        const t1 = rdtsc();
        mv[i] = t1 -% t0;
        const h0 = rdtsc();
        @as(*volatile @TypeOf(mv_ptr), &mv_ptr).*(&weights, &act, &out, ROWS, COLS);
        const h1 = rdtsc();
        hot[i] = h1 -% h0;
        @as(*volatile @TypeOf(mv_ptr), &mv_ptr).*(&weights, &act, &out, 64, COLS);
        const s0 = rdtsc();
        @as(*volatile @TypeOf(mv_ptr), &mv_ptr).*(&weights, &act, &out, 64, COLS);
        const s1 = rdtsc();
        l2[i] = s1 -% s0;
        @as(*volatile @TypeOf(mv_ptr), &mv_ptr).*(&weights, &act, &out, ROWS, COLS);
        for (out) |o| mv_check = mv_check *% 31 +% @as(u64, @bitCast(@as(i64, o)));

        for (&mix_in) |*m| m.* = rng.next();
        const seed = rng.next();
        const t2 = rdtsc();
        const h = @as(*volatile @TypeOf(mx_ptr), &mx_ptr).*(&mix_in, MIX_N, seed);
        const t3 = rdtsc();
        mx[i] = t3 -% t2;
        mx_check = mx_check *% 31 +% h;
    }
    std.mem.sort(u64, &mv, {}, std.sort.asc(u64));
    std.mem.sort(u64, &mx, {}, std.sort.asc(u64));
    std.mem.sort(u64, &hot, {}, std.sort.asc(u64));
    std.mem.sort(u64, &l2, {}, std.sort.asc(u64));
    const hot_us100 = hot[ROUNDS / 2] * 100 / mhz;
    const l2_ns = l2[ROUNDS / 2] * 1000 / mhz;
    const p50 = mv[ROUNDS / 2];
    const us100 = p50 * 100 / mhz;
    const mx_ns100 = mx[ROUNDS / 2] * 100_000 / mhz / MIX_N;
    std.debug.print(
        \\{{"build":"{s}","sibling_spinning":{},"tsc_mhz":{d},"matvec_us_p50":{d}.{d:0>2},"matvec_ticks_p50":{d},"p90":{d},"max":{d},"mix_ns_per_word":{d}.{d:0>2},"hot_us":{d}.{d:0>2},"l2_64rows_ns":{d},"matvec_checksum":"{x}","mix_checksum":"{x}"}}
        \\
    , .{ builtin.cpu.model.name, spinner != null, mhz, us100 / 100, us100 % 100, p50, mv[(ROUNDS * 9) / 10], mv[ROUNDS - 1], mx_ns100 / 100, mx_ns100 % 100, hot_us100 / 100, hot_us100 % 100, l2_ns, mv_check, mx_check });
}
