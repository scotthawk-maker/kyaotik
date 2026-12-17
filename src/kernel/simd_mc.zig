//! Multicore SIMD lab: the shape-specialised int8 matvec (best tier on this CPU) on 1..N logical
//! processors via UEFI MP Services. A 8192 x 4096 int8 matrix (32 MB) is split into row slices,
//! one per participating thread; each thread repeats its slice `passes` times so the cost of
//! waking the APs is amortised, and times its own compute so dispatch overhead is reported apart.
//!
//! Every participating core enables its own AVX/AVX-512 state first (CR4/XCR0 are per core);
//! running vector code on a core without it would fault.

const std = @import("std");
const builtin = @import("builtin");
const cpuid = @import("cpuid.zig");
const mp_mod = @import("mp.zig");
const lab = @import("simd_lab.zig");

pub const ROWS = 8192;
pub const COLS = 4096;
pub const MAX_THREADS = 64;

var weights: [ROWS * COLS]i8 align(64) = undefined;
var act: [COLS]i8 align(64) = undefined;
var out: [ROWS]i32 align(64) = undefined;
var filled = false;

pub const Mode = enum { physical_cores, all_threads };

const Ctx = struct {
    f: *const fn ([*]const i8, [*]const i8, [*]i32, usize, usize) callconv(.c) void,
    /// XCR0 bits the chosen tier needs on every participating core (0 for baseline)
    need_xcr0: u64 = 0,
    mp: ?*const mp_mod.MpServices,
    /// processor number -> participates (BSP decides from the topology; APs look themselves up)
    participate: [MAX_THREADS]bool = [_]bool{false} ** MAX_THREADS,
    slices: usize,
    rows_per: usize,
    passes: usize,
    claimed: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    exited: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    compute_ticks_max: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    compute_ticks_sum: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    vector_state_failures: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
};

fn rdtsc() u64 {
    return cpuid.CpuFeatures.rdtsc();
}

fn work(ctx: *Ctx) void {
    while (true) {
        const s = ctx.claimed.fetchAdd(1, .acq_rel);
        if (s >= ctx.slices) break;
        const r0 = s * ctx.rows_per;
        const t0 = rdtsc();
        for (0..ctx.passes) |_| ctx.f(@as([*]const i8, &weights) + r0 * COLS, &act, @as([*]i32, &out) + r0, ctx.rows_per, COLS);
        const dt = rdtsc() -% t0;
        _ = ctx.compute_ticks_sum.fetchAdd(dt, .acq_rel);
        _ = ctx.compute_ticks_max.fetchMax(dt, .acq_rel);
    }
}

fn apEntry(arg: ?*anyopaque) callconv(.c) void {
    const ctx: *Ctx = @ptrCast(@alignCast(arg.?));
    defer _ = ctx.exited.fetchAdd(1, .acq_rel);
    const me = if (ctx.mp) |m| (m.whoAmI() catch return) else return;
    if (me >= MAX_THREADS or !ctx.participate[me]) return;
    // Per-core vector state before any AVX instruction on this core. Decided by the tier the BSP
    // chose, never by re-checking this core's own (not yet enabled) state: the first version did
    // that, concluded "baseline", skipped enabling, then ran AVX-512 code and faulted the AP.
    if (ctx.need_xcr0 != 0) {
        const x = cpuid.enableAvxState() orelse 0;
        if (x & ctx.need_xcr0 != ctx.need_xcr0) {
            _ = ctx.vector_state_failures.fetchAdd(1, .acq_rel);
            return;
        }
    }
    work(ctx);
}

/// Run state is static, not on the BSP stack: a late AP must never write into a dead stack frame.
var g_ctx: Ctx = undefined;
/// Set while APs may still touch g_ctx; a run that timed out leaves it set and later runs refuse.
var g_busy = std.atomic.Value(bool).init(false);
/// Wait budget for the APs before giving up (TSC ticks; ~5 s at 2.5 GHz)
const AP_WAIT_TICKS: u64 = 12_500_000_000;

pub const RunResult = struct {
    threads: usize,
    mode: Mode,
    tier: lab.Tier,
    passes: usize,
    wall_ticks: u64,
    compute_ticks_max: u64,
    macs: u64,
    checksum: u64,
    dispatch: []const u8,
    vector_state_failures: usize,
    ok: bool = true,
};

fn fill() void {
    if (filled) return;
    var s: u64 = 0x4B414F53_2026_1003;
    var i: usize = 0;
    while (i < weights.len) : (i += 8) {
        s ^= s << 13;
        s ^= s >> 7;
        s ^= s << 17;
        inline for (0..8) |b| weights[i + b] = @bitCast(@as(u8, @truncate(s >> (b * 8))));
    }
    for (&act, 0..) |*a, j| a.* = @bitCast(@as(u8, @truncate(j *% 2654435761)));
    filled = true;
}

fn checksum() u64 {
    var c: u64 = 0;
    for (out) |o| c = c *% 31 +% @as(u64, @bitCast(@as(i64, o)));
    return c;
}

/// Runs the matvec on `threads` logical processors (BSP included). `mode` picks one thread per
/// physical core (SMT sibling idle in the firmware loop) or every enabled thread.
/// `passes_per_thread`: every thread does the work of passes_per_thread full-matrix passes, in
/// every configuration, so wall time stays similar and throughput is directly comparable.
pub fn run(mp: ?*const mp_mod.MpServices, threads_req: usize, mode: Mode, passes_per_thread: usize) RunResult {
    // Enable the BSP's vector state BEFORE choosing a tier: the tier check reads XCR0, and on a
    // fresh boot nothing has enabled it yet (first silicon run picked the baseline tier).
    _ = cpuid.enableAvxState();
    const best = lab.bestFastMatvec();
    if (g_busy.load(.acquire)) return .{ .threads = 0, .mode = mode, .tier = best.tier, .passes = 0, .wall_ticks = 0, .compute_ticks_max = 0, .macs = 0, .checksum = 0, .dispatch = "refused: earlier AP run did not finish", .vector_state_failures = 0, .ok = false };
    fill();
    const need: u64 = switch (best.tier) {
        .baseline => 0,
        .avx2 => 0x7,
        .zen4 => 0xE7,
    };
    g_ctx = Ctx{ .f = best.f, .need_xcr0 = need, .mp = mp, .slices = 1, .rows_per = ROWS, .passes = passes_per_thread };
    // Clear the output: a slice no core computed must fail the checksum, not inherit a previous
    // run's correct values (that hid the AP fault in the first silicon run)
    @memset(&out, 0);
    const ctx = &g_ctx;

    // Choose participants: BSP first, then APs by topology
    var chosen: usize = 1;
    var bsp_index: usize = 0;
    if (mp) |m| {
        const topo = mp_mod.detectTopology(m);
        bsp_index = topo.bsp_index;
        ctx.participate[bsp_index] = true;
        const limit = @min(topo.total_cpus, MAX_THREADS, topo.details.len);
        for (0..limit) |i| {
            if (chosen >= threads_req) break;
            const d = topo.details[i];
            if (d.is_bsp or !d.enabled) continue;
            if (mode == .physical_cores and d.thread != 0) continue;
            ctx.participate[i] = true;
            chosen += 1;
        }
    }
    // Slices: a power of two that divides ROWS, at least one per thread
    var slices: usize = 1;
    while (slices < chosen) slices *= 2;
    ctx.slices = slices;
    ctx.rows_per = ROWS / slices;
    // Same MACs per thread in every configuration: each thread covers ~ROWS/chosen rows, so it
    // repeats them passes_per_thread * chosen times (= ROWS * passes_per_thread rows of work)
    ctx.passes = passes_per_thread * chosen;

    var dispatch: []const u8 = "single";
    var ok = true;
    const t0 = rdtsc();
    const enabled: usize = if (chosen > 1) (if (mp.?.getProcessorsCount()) |cnt| cnt.enabled else |_| 1) else 1;
    if (chosen > 1 and enabled > 1) {
        g_busy.store(true, .release);
        if (mp.?.startupAllAPsNoWait(cpuid.ApEntry(apEntry, "kaos_simd_mc_ap").ptr, ctx)) |_| {
            dispatch = "parallel";
            work(ctx);
            // every enabled AP calls apEntry (non-participants return at once): wait for all,
            // with a deadline so a missing AP is an error, not a hang
            while (ctx.exited.load(.acquire) < enabled - 1) {
                if (rdtsc() -% t0 > AP_WAIT_TICKS) {
                    dispatch = "ap_timeout";
                    ok = false;
                    break;
                }
                asm volatile ("pause");
            }
            if (ok) g_busy.store(false, .release);
        } else |_| {
            g_busy.store(false, .release);
            dispatch = "bsp_only";
            work(ctx);
        }
    } else {
        work(ctx);
    }
    const wall = rdtsc() -% t0;

    return .{
        .threads = chosen,
        .mode = mode,
        .tier = best.tier,
        .passes = ctx.passes,
        .wall_ticks = wall,
        .compute_ticks_max = ctx.compute_ticks_max.load(.acquire),
        .macs = @as(u64, ROWS) * COLS * ctx.passes, // every slice repeated ctx.passes times
        .checksum = checksum(),
        .dispatch = dispatch,
        .vector_state_failures = ctx.vector_state_failures.load(.acquire),
        .ok = ok,
    };
}
