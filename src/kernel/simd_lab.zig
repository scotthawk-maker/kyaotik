//! In-kernel SIMD lab: the same kernels as tools/simd_lab, built into the UEFI image three times
//! (baseline / AVX2 / Zen 4 AVX-512+VNNI) and selected at run time. A tier runs only when the CPU
//! has the instructions AND the OS state for them is enabled (CR4.OSXSAVE + XCR0); otherwise it is
//! reported unavailable with the reason, never attempted.
//!
//! Honesty rules (the old mkaos_simd_benchmark broke all three): fresh inputs every round, the
//! same inputs and function for every tier (checksums must match), every result consumed.

const std = @import("std");
const builtin = @import("builtin");
const cpuid = @import("cpuid.zig");
const k = @import("../simd/lab_kernels.zig");

pub const ROWS = 512;
pub const COLS = 4096;
pub const MIX_N = 1 << 16;
pub const ROUNDS = 21;

var weights: [ROWS * COLS]i8 align(64) = undefined;
var act: [COLS]i8 align(64) = undefined;
var out: [ROWS]i32 align(64) = undefined;
var mix_in: [MIX_N]u64 align(64) = undefined;

pub const Tier = enum {
    baseline,
    avx2,
    zen4,

    pub fn name(self: Tier) []const u8 {
        return switch (self) {
            .baseline => "baseline",
            .avx2 => "avx2",
            .zen4 => "zen4_avx512_vnni",
        };
    }
};

const MatvecFastFn = *const fn ([*]const i8, [*]const i8, [*]i32, usize, usize) callconv(.c) void;
const MatvecFn = *const fn ([*]const i8, [*]const i8, [*]i32, usize, usize) callconv(.c) void;
const MixFn = *const fn ([*]const u64, usize, u64) callconv(.c) u64;
pub const Q8DotFn = *const fn ([*]const u8, [*]const i8, [*]const f32, usize) callconv(.c) f32;
pub const Q8GemmFn = *const fn ([*]const u8, usize, [*]const i8, [*]const f32, [*]f32, usize, usize, usize, usize, usize) callconv(.c) void;
pub const Q4kMatvecFn = *const fn ([*]const u8, usize, [*]const i8, [*]const f32, [*]const i32, [*]f32, usize, usize, usize) callconv(.c) void;
pub const Q6kMatvecFn = *const fn ([*]const u8, usize, [*]const i8, [*]const f32, [*]f32, usize, usize, usize) callconv(.c) void;
pub const Q8RpGemmFn = *const fn ([*]const u8, [*]const u8, [*]const f32, [*]f32, usize, usize, usize, usize, usize) callconv(.c) void;

const on_uefi = builtin.cpu.arch == .x86_64 and builtin.os.tag == .uefi;

const ext = if (on_uefi) struct {
    extern fn kaos_simd_matvec_baseline([*]const i8, [*]const i8, [*]i32, usize, usize) callconv(.c) void;
    extern fn kaos_simd_matvec_fast_baseline([*]const i8, [*]const i8, [*]i32, usize, usize) callconv(.c) void;
    extern fn kaos_simd_matvec_fast_avx2([*]const i8, [*]const i8, [*]i32, usize, usize) callconv(.c) void;
    extern fn kaos_simd_matvec_fast_zen4([*]const i8, [*]const i8, [*]i32, usize, usize) callconv(.c) void;
    extern fn kaos_simd_mix_baseline([*]const u64, usize, u64) callconv(.c) u64;
    extern fn kaos_simd_matvec_avx2([*]const i8, [*]const i8, [*]i32, usize, usize) callconv(.c) void;
    extern fn kaos_simd_mix_avx2([*]const u64, usize, u64) callconv(.c) u64;
    extern fn kaos_simd_matvec_zen4([*]const i8, [*]const i8, [*]i32, usize, usize) callconv(.c) void;
    extern fn kaos_simd_mix_zen4([*]const u64, usize, u64) callconv(.c) u64;
    extern fn kaos_simd_q8rowdot_baseline([*]const u8, [*]const i8, [*]const f32, usize) callconv(.c) f32;
    extern fn kaos_simd_q8rowdot_avx2([*]const u8, [*]const i8, [*]const f32, usize) callconv(.c) f32;
    extern fn kaos_simd_q8rowdot_zen4([*]const u8, [*]const i8, [*]const f32, usize) callconv(.c) f32;
    extern fn kaos_simd_q8gemm_baseline([*]const u8, usize, [*]const i8, [*]const f32, [*]f32, usize, usize, usize, usize, usize) callconv(.c) void;
    extern fn kaos_simd_q8gemm_avx2([*]const u8, usize, [*]const i8, [*]const f32, [*]f32, usize, usize, usize, usize, usize) callconv(.c) void;
    extern fn kaos_simd_q8gemm_zen4([*]const u8, usize, [*]const i8, [*]const f32, [*]f32, usize, usize, usize, usize, usize) callconv(.c) void;
    extern fn kaos_simd_q4k_matvec_baseline([*]const u8, usize, [*]const i8, [*]const f32, [*]const i32, [*]f32, usize, usize, usize) callconv(.c) void;
    extern fn kaos_simd_q4k_matvec_avx2([*]const u8, usize, [*]const i8, [*]const f32, [*]const i32, [*]f32, usize, usize, usize) callconv(.c) void;
    extern fn kaos_simd_q4k_matvec_zen4([*]const u8, usize, [*]const i8, [*]const f32, [*]const i32, [*]f32, usize, usize, usize) callconv(.c) void;
    extern fn kaos_simd_q6k_matvec_baseline([*]const u8, usize, [*]const i8, [*]const f32, [*]f32, usize, usize, usize) callconv(.c) void;
    extern fn kaos_simd_q6k_matvec_avx2([*]const u8, usize, [*]const i8, [*]const f32, [*]f32, usize, usize, usize) callconv(.c) void;
    extern fn kaos_simd_q6k_matvec_zen4([*]const u8, usize, [*]const i8, [*]const f32, [*]f32, usize, usize, usize) callconv(.c) void;
    extern fn kaos_simd_q8rp_gemm_baseline([*]const u8, [*]const u8, [*]const f32, [*]f32, usize, usize, usize, usize, usize) callconv(.c) void;
    extern fn kaos_simd_q8rp_gemm_avx2([*]const u8, [*]const u8, [*]const f32, [*]f32, usize, usize, usize, usize, usize) callconv(.c) void;
    extern fn kaos_simd_q8rp_gemm_zen4([*]const u8, [*]const u8, [*]const f32, [*]f32, usize, usize, usize, usize, usize) callconv(.c) void;
} else struct {};

/// Best-tier Q8_0 int8-activation row dot available on this CPU (zen4 VNNI if present).
pub fn bestQ8RowDot() Q8DotFn {
    if (comptime on_uefi) {
        if (available(.zen4).ok) return &ext.kaos_simd_q8rowdot_zen4;
        if (available(.avx2).ok) return &ext.kaos_simd_q8rowdot_avx2;
        return &ext.kaos_simd_q8rowdot_baseline;
    }
    return &k.q8RowDot;
}

/// Best-tier batched Q8_0 GEMM (one call per row-grab; where VNNI actually pays off).
pub fn bestQ8Gemm() Q8GemmFn {
    if (comptime on_uefi) {
        if (available(.zen4).ok) return &ext.kaos_simd_q8gemm_zen4;
        if (available(.avx2).ok) return &ext.kaos_simd_q8gemm_avx2;
        return &ext.kaos_simd_q8gemm_baseline;
    }
    return &k.q8Gemm;
}

/// Best-tier batched Q4_K matvec range (ReleaseFast + Zen 4 VNNI when present).
pub fn bestQ4kMatvec() Q4kMatvecFn {
    if (comptime on_uefi) {
        if (available(.zen4).ok) return &ext.kaos_simd_q4k_matvec_zen4;
        if (available(.avx2).ok) return &ext.kaos_simd_q4k_matvec_avx2;
        return &ext.kaos_simd_q4k_matvec_baseline;
    }
    return &k.q4kMatvecRange;
}

/// Best-tier Q6_K matvec range (LLaDA / Llama output heads).
pub fn bestQ6kMatvec() Q6kMatvecFn {
    if (comptime on_uefi) {
        if (available(.zen4).ok) return &ext.kaos_simd_q6k_matvec_zen4;
        if (available(.avx2).ok) return &ext.kaos_simd_q6k_matvec_avx2;
        return &ext.kaos_simd_q6k_matvec_baseline;
    }
    return &k.q6kMatvecRange;
}

/// Best-tier repacked Q8_0 GEMM (AMD u8s8s32-style layout; vpdpbusd on Zen 4).
pub fn bestQ8RpGemm() Q8RpGemmFn {
    if (comptime on_uefi) {
        if (available(.zen4).ok) return &ext.kaos_simd_q8rp_gemm_zen4;
        if (available(.avx2).ok) return &ext.kaos_simd_q8rp_gemm_avx2;
        return &ext.kaos_simd_q8rp_gemm_baseline;
    }
    return &k.q8RpGemm;
}

fn kernels(t: Tier) struct { mv: MatvecFn, fast: MatvecFastFn, mx: MixFn } {
    if (comptime on_uefi) {
        return switch (t) {
            .baseline => .{ .mv = &ext.kaos_simd_matvec_baseline, .fast = &ext.kaos_simd_matvec_fast_baseline, .mx = &ext.kaos_simd_mix_baseline },
            .avx2 => .{ .mv = &ext.kaos_simd_matvec_avx2, .fast = &ext.kaos_simd_matvec_fast_avx2, .mx = &ext.kaos_simd_mix_avx2 },
            .zen4 => .{ .mv = &ext.kaos_simd_matvec_zen4, .fast = &ext.kaos_simd_matvec_fast_zen4, .mx = &ext.kaos_simd_mix_zen4 },
        };
    }
    // Hosted builds (tests): one generic build of the same source for every tier
    return .{ .mv = &k.matvecC, .fast = &k.matvecFastC, .mx = &k.mixC };
}

/// Public entry for other kernel code (e.g. multicore dispatch): the fast matvec of the best tier
/// available on this CPU right now.
pub fn bestFastMatvec() struct { tier: Tier, f: MatvecFastFn } {
    inline for (.{ Tier.zen4, Tier.avx2 }) |t| {
        if (available(t).ok) return .{ .tier = t, .f = kernels(t).fast };
    }
    return .{ .tier = .baseline, .f = kernels(.baseline).fast };
}

fn cpuidRaw(leaf: u32, sub: u32) [4]u32 {
    if (comptime builtin.cpu.arch != .x86_64) return .{ 0, 0, 0, 0 };
    var a: u32 = undefined;
    var b: u32 = undefined;
    var c: u32 = undefined;
    var d: u32 = undefined;
    asm volatile ("cpuid"
        : [a] "={eax}" (a),
          [b] "={ebx}" (b),
          [c] "={ecx}" (c),
          [d] "={edx}" (d),
        : [leaf] "{eax}" (leaf),
          [sub] "{ecx}" (sub),
    );
    return .{ a, b, c, d };
}

fn bit(v: u32, n: u5) bool {
    return (v >> n) & 1 == 1;
}

/// XCR0 if the OS has enabled XSAVE state management (CR4.OSXSAVE), else null. Reads CR4 first:
/// XGETBV itself faults when OSXSAVE is off.
pub fn currentXcr0() ?u64 {
    if (comptime !on_uefi) return null;
    var cr4: u64 = undefined;
    asm volatile ("mov %%cr4, %[v]"
        : [v] "=r" (cr4),
    );
    if ((cr4 >> 18) & 1 == 0) return null;
    var lo: u32 = undefined;
    var hi: u32 = undefined;
    asm volatile ("xgetbv"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
        : [c] "{ecx}" (@as(u32, 0)),
    );
    return (@as(u64, hi) << 32) | lo;
}

pub const Availability = struct { ok: bool, reason: []const u8 };

/// Data placement and prefetcher state, to explain differences between machines and OSes.
pub const Placement = struct {
    weights_mod64: usize,
    act_mod64: usize,
    mix_mod64: usize,
    /// AMD MSR 0xC0000108 (bits set = prefetchers disabled); null off AMD or off silicon
    amd_prefetch_ctl: ?u64,
};

pub fn placement() Placement {
    return .{
        .weights_mod64 = @intFromPtr(&weights) % 64,
        .act_mod64 = @intFromPtr(&act) % 64,
        .mix_mod64 = @intFromPtr(&mix_in) % 64,
        .amd_prefetch_ctl = if (comptime on_uefi) cpuid.readMsrSafe(cpuid.MSR_AMD_PREFETCH_CTL) else null,
    };
}

/// Whether a tier may run on this CPU right now: instructions present (CPUID) and register state
/// enabled (XCR0). Hosted builds run the generic code for every tier.
pub fn available(t: Tier) Availability {
    if (comptime !on_uefi) return .{ .ok = true, .reason = "host build: generic code for every tier" };
    if (t == .baseline) return .{ .ok = true, .reason = "always" };
    const l1 = cpuidRaw(1, 0);
    const l7 = cpuidRaw(7, 0);
    const ext1 = cpuidRaw(0x8000_0001, 0);
    // x86-64-v3 (what the avx2 object is compiled for): AVX, AVX2, BMI1, BMI2, FMA, F16C, MOVBE, LZCNT
    const v3 = bit(l1[2], 28) and bit(l7[1], 5) and bit(l7[1], 3) and bit(l7[1], 8) and bit(l1[2], 12) and
        bit(l1[2], 29) and bit(l1[2], 22) and bit(ext1[2], 5);
    if (!v3) return .{ .ok = false, .reason = "CPU lacks x86-64-v3 (AVX2 tier) instructions" };
    const xcr0 = currentXcr0() orelse return .{ .ok = false, .reason = "CR4.OSXSAVE off: AVX state not enabled" };
    if (xcr0 & 0x7 != 0x7) return .{ .ok = false, .reason = "XCR0 lacks x87/SSE/AVX state" };
    if (t == .avx2) return .{ .ok = true, .reason = "x86-64-v3 + XCR0 AVX" };
    // zen4 object uses the full Zen 4 ISA: require an AMD family 19h+ part with AVX-512F + VNNI
    if (!cpuid.isAuthenticAmd()) return .{ .ok = false, .reason = "Zen 4 tier needs an AMD CPU" };
    const fam = ((l1[0] >> 8) & 0xF) + ((l1[0] >> 20) & 0xFF);
    if (fam < 0x19 or !bit(l7[1], 16) or !bit(l7[2], 11)) return .{ .ok = false, .reason = "not a Zen 4 class CPU (AVX-512F + VNNI)" };
    if (xcr0 & 0xE0 != 0xE0) return .{ .ok = false, .reason = "XCR0 lacks AVX-512 (opmask/ZMM) state" };
    return .{ .ok = true, .reason = "Zen 4 + XCR0 AVX-512" };
}

pub const Result = struct {
    tier: Tier,
    avail: Availability,
    mv_p50: u64 = 0,
    mv_p90: u64 = 0,
    mv_max: u64 = 0,
    mv_check: u64 = 0,
    mx_p50: u64 = 0,
    mx_check: u64 = 0,
    /// Diagnostics: the same matvec repeated on data the first pass just read (hot), and a
    /// 64-row matrix (256 KB, fits in L2). Separates compute speed from where the data comes from.
    mv_hot_p50: u64 = 0,
    mv_l2_p50: u64 = 0,
    /// Shape-specialised kernel (matvecFast) on the same data; must give the same checksum
    mv_fast_p50: u64 = 0,
    fast_check: u64 = 0,
};

const Rng = struct {
    s: u64,
    fn next(self: *Rng) u64 {
        self.s ^= self.s << 13;
        self.s ^= self.s >> 7;
        self.s ^= self.s << 17;
        return self.s;
    }
};

fn rdtsc() u64 {
    return cpuid.CpuFeatures.rdtsc();
}

fn sortAsc(xs: []u64) void {
    std.mem.sort(u64, xs, {}, std.sort.asc(u64));
}

/// Runs one tier. Every tier uses the same PRNG seed, so identical inputs: checksums must match.
pub fn runTier(t: Tier, rounds: usize) Result {
    var r = Result{ .tier = t, .avail = available(t) };
    if (!r.avail.ok) return r;
    const kf = kernels(t);
    var rng = Rng{ .s = 0x4B414F53_2026_1003 };
    var mv: [64]u64 = undefined;
    var mx: [64]u64 = undefined;
    var hot: [64]u64 = undefined;
    var l2: [64]u64 = undefined;
    var fast: [64]u64 = undefined;
    const n: usize = @min(rounds, mv.len); // explicit: @min narrows to u7 against the constant 64
    for (0..n) |i| {
        var w: usize = 0;
        while (w < weights.len) : (w += 8) {
            const v = rng.next();
            inline for (0..8) |b| weights[w + b] = @bitCast(@as(u8, @truncate(v >> (b * 8))));
        }
        for (&act) |*a| a.* = @bitCast(@as(u8, @truncate(rng.next())));
        const t0 = rdtsc();
        kf.mv(&weights, &act, &out, ROWS, COLS);
        const t1 = rdtsc();
        mv[i] = t1 -% t0;
        const h0 = rdtsc();
        kf.mv(&weights, &act, &out, ROWS, COLS);
        const h1 = rdtsc();
        hot[i] = h1 -% h0;
        kf.mv(&weights, &act, &out, 64, COLS); // warm the 256 KB slice
        const s0 = rdtsc();
        kf.mv(&weights, &act, &out, 64, COLS);
        const s1 = rdtsc();
        l2[i] = s1 -% s0;
        const f0 = rdtsc();
        kf.fast(&weights, &act, &out, ROWS, COLS);
        const f1 = rdtsc();
        fast[i] = f1 -% f0;
        for (out) |o| r.fast_check = r.fast_check *% 31 +% @as(u64, @bitCast(@as(i64, o)));
        kf.mv(&weights, &act, &out, ROWS, COLS); // restore full output for the checksum
        for (out) |o| r.mv_check = r.mv_check *% 31 +% @as(u64, @bitCast(@as(i64, o)));

        for (&mix_in) |*m| m.* = rng.next();
        const seed = rng.next();
        const t2 = rdtsc();
        const h = kf.mx(&mix_in, MIX_N, seed);
        const t3 = rdtsc();
        mx[i] = t3 -% t2;
        r.mx_check = r.mx_check *% 31 +% h;
    }
    sortAsc(mv[0..n]);
    sortAsc(mx[0..n]);
    r.mv_p50 = mv[n / 2];
    r.mv_p90 = mv[(n * 9) / 10];
    r.mv_max = mv[n - 1];
    r.mx_p50 = mx[n / 2];
    sortAsc(hot[0..n]);
    sortAsc(fast[0..n]);
    r.mv_fast_p50 = fast[n / 2];
    sortAsc(l2[0..n]);
    r.mv_hot_p50 = hot[n / 2];
    r.mv_l2_p50 = l2[n / 2];
    return r;
}
