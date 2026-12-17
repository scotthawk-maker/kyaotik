//! Kyaotik Multicore Bare-Metal Key-Block Miner
//! Runs the Proof-of-Resonance key-block search (engine.evaluatePorNonce) across the BSP and
//! the application processors via UEFI MP Services, stopping at the first valid solution.

const std = @import("std");
const mp_mod = @import("mp.zig");
const cpuid = @import("cpuid.zig");
const engine_mod = @import("../chain/engine.zig");
const types = @import("../chain/types.zig");

/// Waking the APs through UEFI costs ~31 ms on the OptiPlex firmware. A PoR nonce costs
/// ~51k TSC cycles, so below this budget (~150 ms on one core) the search stays on the BSP.
pub const AP_DISPATCH_MIN_NONCES: u64 = 8192;

/// How the search was executed: parallel (APs + BSP concurrently), serial (blocking
/// StartupAllAPs, BSP slice after the APs), bsp_only (AP dispatch failed), or single
/// (budget below AP_DISPATCH_MIN_NONCES, one core requested, or no MP services).
pub const DispatchMode = enum {
    parallel,
    serial,
    bsp_only,
    single,

    pub fn asString(self: DispatchMode) []const u8 {
        return @tagName(self);
    }
};

pub const Solution = struct {
    nonce: u64,
    resonance_hash: types.Hash,
};

pub const SearchResult = struct {
    solution: ?Solution,
    dispatch: DispatchMode,
    threads_used: usize,
    cores_used: usize,
    nonces_evaluated: u64,
    elapsed_cycles: u64,
    elapsed_ms: u64,
    hashrate_hps: u64,
};

pub const SearchContext = struct {
    work: engine_mod.MiningWork,
    miner_pubkey: [32]u8,
    /// Header timestamp and body root committed by the proof; fixed for the whole search.
    timestamp_ns: i128,
    tx_root: types.Hash = [_]u8{0} ** 32,
    start_nonce: u64,
    total_nonces: u64,
    slices: usize,
    claimed_slice: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    exited: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    evaluated: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    found: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    // Written once by the worker that wins the `found` exchange; read after every worker exits.
    found_nonce: u64 = 0,
    found_resonance: types.Hash = [_]u8{0} ** 32,
};

inline fn rdtsc() u64 {
    var lo: u32 = undefined;
    var hi: u32 = undefined;
    asm volatile ("rdtsc"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
    );
    return (@as(u64, hi) << 32) | @as(u64, lo);
}

/// Worker executed by the BSP and every dispatched AP: claims one nonce slice and scans it
/// until it finds a solution or another core does. Surplus workers exit immediately.
pub fn searchWorker(raw_ctx: ?*anyopaque) callconv(.c) void {
    const ctx: *SearchContext = @ptrCast(@alignCast(raw_ctx orelse return));
    // Last action: after this the caller may release ctx, so nothing touches it afterwards.
    defer _ = ctx.exited.fetchAdd(1, .seq_cst);

    const slice = ctx.claimed_slice.fetchAdd(1, .seq_cst);
    if (slice >= ctx.slices) return;

    const per_slice = ctx.total_nonces / ctx.slices;
    const first = ctx.start_nonce +% @as(u64, slice) * per_slice;
    const count = if (slice == ctx.slices - 1) ctx.total_nonces - @as(u64, slice) * per_slice else per_slice;

    var i: u64 = 0;
    while (i < count) : (i += 1) {
        if (ctx.found.load(.acquire)) break;
        const nonce = first +% i;
        if (engine_mod.evaluatePorNonce(&ctx.work, ctx.miner_pubkey, ctx.timestamp_ns, ctx.tx_root, nonce)) |resonance_hash| {
            if (ctx.found.cmpxchgStrong(false, true, .acq_rel, .acquire) == null) {
                ctx.found_nonce = nonce;
                ctx.found_resonance = resonance_hash;
            }
            i += 1;
            break;
        }
    }
    _ = ctx.evaluated.fetchAdd(i, .seq_cst);
}

/// Searches `total_nonces` nonces from `start_nonce` for a key-block solving `work` with the
/// header timestamp `timestamp_ns` and body root `tx_root`.
pub fn runPorSearch(
    mp: ?*const mp_mod.MpServices,
    work: engine_mod.MiningWork,
    miner_pubkey: [32]u8,
    timestamp_ns: i128,
    tx_root: types.Hash,
    start_nonce: u64,
    total_nonces: u64,
    requested_cores: ?usize,
) SearchResult {
    var enabled_cpus: usize = 1;
    var num_cores: usize = 1;
    if (mp) |mp_srv| {
        if (mp_srv.getProcessorsCount()) |counts| {
            enabled_cpus = counts.enabled;
            num_cores = counts.enabled;
            if (requested_cores) |req| {
                if (req > 0) num_cores = @min(counts.enabled, req);
            }
        } else |_| {}
    }
    const use_aps = mp != null and num_cores > 1 and total_nonces >= AP_DISPATCH_MIN_NONCES;

    var ctx = SearchContext{
        .work = work,
        .miner_pubkey = miner_pubkey,
        .timestamp_ns = timestamp_ns,
        .tx_root = tx_root,
        .start_nonce = start_nonce,
        .total_nonces = total_nonces,
        .slices = if (use_aps) num_cores else 1,
    };

    const start_cycles = rdtsc();

    var dispatch: DispatchMode = .single;
    var threads_active: usize = 1;
    if (use_aps) {
        const mp_srv = mp.?;

        // 1. Dispatch to the APs. Prefer non-blocking so the BSP searches in parallel;
        //    blocking StartupAllAPs only returns after every AP has finished (serial timing).
        if (mp_srv.startupAllAPsNoWait(cpuid.ApEntry(searchWorker, "kaos_miner_search_ap").ptr, &ctx)) |_| {
            dispatch = .parallel;
        } else |_| if (mp_srv.startupAllAPs(cpuid.ApEntry(searchWorker, "kaos_miner_search_ap").ptr, &ctx, 0)) |_| {
            dispatch = .serial;
        } else |_| {
            dispatch = .bsp_only;
        }

        if (dispatch == .bsp_only) {
            // No APs ran: the BSP scans every slice itself.
            while (ctx.claimed_slice.load(.seq_cst) < ctx.slices) {
                searchWorker(&ctx);
            }
        } else {
            threads_active = num_cores;
            // 2. BSP searches its own slice.
            searchWorker(&ctx);

            // 3. Every enabled AP runs the worker (surplus ones exit at once), plus the BSP.
            //    Wait for all of them to return, since ctx lives on this stack.
            while (ctx.exited.load(.seq_cst) < enabled_cpus) {
                asm volatile ("pause");
            }
        }
    } else {
        searchWorker(&ctx);
    }

    const elapsed_cycles = rdtsc() -% start_cycles;
    const tsc_freq_hz: u64 = blk: {
        const measured = cpuid.CpuFeatures.tscHz();
        break :blk if (measured > 0) measured else 3_500_000_000;
    };
    const nonces_evaluated = ctx.evaluated.load(.seq_cst);
    const hashrate: u64 = if (elapsed_cycles > 0)
        @truncate(@divTrunc(@as(u128, nonces_evaluated) * @as(u128, tsc_freq_hz), elapsed_cycles))
    else
        0;

    const topo = cpuid.getCpuTopology();
    const physical_cores = if (topo.logical_threads > 0)
        @max(1, (threads_active * topo.physical_cores) / topo.logical_threads)
    else
        threads_active;

    return .{
        .solution = if (ctx.found.load(.seq_cst)) .{ .nonce = ctx.found_nonce, .resonance_hash = ctx.found_resonance } else null,
        .dispatch = dispatch,
        .threads_used = threads_active,
        .cores_used = physical_cores,
        .nonces_evaluated = nonces_evaluated,
        .elapsed_cycles = elapsed_cycles,
        .elapsed_ms = (elapsed_cycles * 1000) / tsc_freq_hz,
        .hashrate_hps = hashrate,
    };
}

/// Deterministic per-node miner key derived from the chaotic hardware PUF (Ed25519 seed from
/// PufState.derivePufKey("kaos-node-miner-v2")). Returns the public key.
pub fn nodeMinerPubkey(puf_key_seed: [32]u8) [32]u8 {
    const kp = std.crypto.sign.Ed25519.KeyPair.generateDeterministic(puf_key_seed) catch
        return puf_key_seed;
    return kp.public_key.toBytes();
}

// ============================================================================
// BITCOIN DOUBLE-SHA256 MULTICORE AP MINING ENGINE
// ============================================================================

pub fn isHashBelowTarget(hash: [32]u8, target: [32]u8) bool {
    var i: usize = 32;
    while (i > 0) {
        i -= 1;
        if (hash[i] < target[i]) return true;
        if (hash[i] > target[i]) return false;
    }
    return true;
}

pub fn evaluateBtcNonce(base_hasher: *const std.crypto.hash.sha2.Sha256, tail_prefix: *const [12]u8, nonce: u32, target: [32]u8) ?[32]u8 {
    var hasher = base_hasher.*;
    var tail: [16]u8 = undefined;
    @memcpy(tail[0..12], tail_prefix);
    std.mem.writeInt(u32, tail[12..16], nonce, .little);
    hasher.update(&tail);
    var hash1: [32]u8 = undefined;
    hasher.final(&hash1);

    var hash2: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(&hash1, &hash2, .{});

    if (isHashBelowTarget(hash2, target)) {
        return hash2;
    }
    return null;
}

pub const BtcSearchResult = struct {
    found: bool,
    winning_nonce: u32,
    winning_hash: [32]u8,
    dispatch: DispatchMode,
    threads_used: usize,
    cores_used: usize,
    nonces_evaluated: u64,
    elapsed_cycles: u64,
    elapsed_ms: u64,
    hashrate_hps: u64,
};

pub const BtcSearchContext = struct {
    header: [80]u8,
    target: [32]u8,
    base_hasher: std.crypto.hash.sha2.Sha256,
    tail_prefix: [12]u8,
    start_nonce: u32,
    total_nonces: u32,
    slices: usize,
    claimed_slice: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    exited: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    evaluated: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    found: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    found_nonce: u32 = 0,
    found_hash: [32]u8 = [_]u8{0} ** 32,
};

pub fn btcSearchWorker(raw_ctx: ?*anyopaque) callconv(.c) void {
    const ctx: *BtcSearchContext = @ptrCast(@alignCast(raw_ctx orelse return));
    defer _ = ctx.exited.fetchAdd(1, .seq_cst);

    const slice = ctx.claimed_slice.fetchAdd(1, .seq_cst);
    if (slice >= ctx.slices) return;

    const per_slice = ctx.total_nonces / @as(u32, @intCast(ctx.slices));
    const first = ctx.start_nonce +% @as(u32, @intCast(slice)) *% per_slice;
    const count = if (slice == ctx.slices - 1) ctx.total_nonces -% @as(u32, @intCast(slice)) *% per_slice else per_slice;

    var i: u32 = 0;
    while (i < count) : (i += 1) {
        if (ctx.found.load(.acquire)) break;
        const nonce = first +% i;
        if (evaluateBtcNonce(&ctx.base_hasher, &ctx.tail_prefix, nonce, ctx.target)) |hash| {
            if (ctx.found.cmpxchgStrong(false, true, .acq_rel, .acquire) == null) {
                ctx.found_nonce = nonce;
                ctx.found_hash = hash;
            }
            i += 1;
            break;
        }
    }
    _ = ctx.evaluated.fetchAdd(i, .seq_cst);
}

pub fn runBtcSearch(
    mp: ?*const mp_mod.MpServices,
    header: [80]u8,
    target: [32]u8,
    start_nonce: u32,
    total_nonces: u32,
    requested_cores: ?usize,
) BtcSearchResult {
    var enabled_cpus: usize = 1;
    var num_cores: usize = 1;
    if (mp) |mp_srv| {
        if (mp_srv.getProcessorsCount()) |counts| {
            enabled_cpus = counts.enabled;
            num_cores = counts.enabled;
            if (requested_cores) |req| {
                if (req > 0) num_cores = @min(counts.enabled, req);
            }
        } else |_| {}
    }
    const use_aps = mp != null and num_cores > 1 and total_nonces >= AP_DISPATCH_MIN_NONCES;

    var base_hasher = std.crypto.hash.sha2.Sha256.init(.{});
    base_hasher.update(header[0..64]);

    var ctx = BtcSearchContext{
        .header = header,
        .target = target,
        .base_hasher = base_hasher,
        .tail_prefix = header[64..76].*,
        .start_nonce = start_nonce,
        .total_nonces = total_nonces,
        .slices = if (use_aps) num_cores else 1,
    };

    const start_cycles = rdtsc();

    var dispatch: DispatchMode = .single;
    var threads_active: usize = 1;
    if (use_aps) {
        const mp_srv = mp.?;
        if (mp_srv.startupAllAPsNoWait(cpuid.ApEntry(btcSearchWorker, "kaos_miner_btc_ap").ptr, &ctx)) |_| {
            dispatch = .parallel;
        } else |_| if (mp_srv.startupAllAPs(cpuid.ApEntry(btcSearchWorker, "kaos_miner_btc_ap").ptr, &ctx, 0)) |_| {
            dispatch = .serial;
        } else |_| {
            dispatch = .bsp_only;
        }

        if (dispatch == .bsp_only) {
            while (ctx.claimed_slice.load(.seq_cst) < ctx.slices) {
                btcSearchWorker(&ctx);
            }
        } else {
            threads_active = num_cores;
            btcSearchWorker(&ctx);
            while (ctx.exited.load(.seq_cst) < enabled_cpus) {
                asm volatile ("pause");
            }
        }
    } else {
        btcSearchWorker(&ctx);
    }

    const elapsed_cycles = rdtsc() -% start_cycles;
    const tsc_freq_hz: u64 = blk: {
        const measured = cpuid.CpuFeatures.tscHz();
        break :blk if (measured > 0) measured else 3_500_000_000;
    };
    const nonces_evaluated = ctx.evaluated.load(.seq_cst);
    const hashrate: u64 = if (elapsed_cycles > 0)
        @truncate(@divTrunc(@as(u128, nonces_evaluated) * @as(u128, tsc_freq_hz), elapsed_cycles))
    else
        0;

    const topo = cpuid.getCpuTopology();
    const physical_cores = if (topo.logical_threads > 0)
        @max(1, (threads_active * topo.physical_cores) / topo.logical_threads)
    else
        threads_active;

    return .{
        .found = ctx.found.load(.seq_cst),
        .winning_nonce = ctx.found_nonce,
        .winning_hash = ctx.found_hash,
        .dispatch = dispatch,
        .threads_used = threads_active,
        .cores_used = physical_cores,
        .nonces_evaluated = nonces_evaluated,
        .elapsed_cycles = elapsed_cycles,
        .elapsed_ms = (elapsed_cycles * 1000) / tsc_freq_hz,
        .hashrate_hps = hashrate,
    };
}
