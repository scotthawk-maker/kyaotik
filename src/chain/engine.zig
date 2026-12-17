const std = @import("std");
const types = @import("types.zig");
const attractor_mod = @import("../kernel/strange_attractor.zig");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");
const session_mod = @import("../wallet/session.zig");
const wire_mod = @import("../net/wire.zig");
const gossip_mod = @import("../net/gossip.zig");

pub const Account = struct {
    address: types.Address,
    balance_kos: u128,
    nonce: u64,
};

pub const SpinLock = struct {
    state: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    pub fn lock(self: *SpinLock) void {
        while (self.state.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }

    pub fn unlock(self: *SpinLock) void {
        self.state.store(false, .release);
    }
};

/// Cacheline-isolated Optimistic Sequence Lock co-designed by Reese & Qwen Coder
/// for AMD Zen 4 Ring-0 multi-core consensus and state transitions.
/// Readers sample `sequence` without locking; writers serialize via dedicated writer_lock cacheline.
pub const OptimisticSeqLock = struct {
    // Sequence counter aligned to a dedicated 64-byte cache line
    sequence: std.atomic.Value(u64) align(64) = std.atomic.Value(u64).init(0),
    _pad_seq: [56]u8 = [_]u8{0} ** 56,

    // Writer lock in a separate 64-byte cache line to prevent false sharing between writers and readers
    writer_lock: std.atomic.Value(bool) align(64) = std.atomic.Value(bool).init(false),
    _pad_writer: [63]u8 = [_]u8{0} ** 63,

    pub fn readBegin(self: *const OptimisticSeqLock) u64 {
        while (true) {
            const seq = self.sequence.load(.acquire);
            if ((seq & 1) == 0) return seq;
            std.atomic.spinLoopHint();
        }
    }

    pub fn readRetry(self: *const OptimisticSeqLock, seq: u64) bool {
        // Keep the caller's data reads ahead of this check. x86 only: other ISAs need a real fence.
        asm volatile ("" ::: .{ .memory = true });
        const current_seq = self.sequence.load(.acquire);
        return current_seq != seq;
    }

    pub fn writeBegin(self: *OptimisticSeqLock) void {
        while (self.writer_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
        _ = self.sequence.fetchAdd(1, .acq_rel);
        // Keep the caller's data writes behind the odd sequence. x86 only: other ISAs need a real fence.
        asm volatile ("" ::: .{ .memory = true });
    }

    pub fn writeEnd(self: *OptimisticSeqLock) void {
        _ = self.sequence.fetchAdd(1, .release);
        self.writer_lock.store(false, .release);
    }
};

pub const Mempool = struct {
    allocator: std.mem.Allocator,
    lock: SpinLock = .{},
    txs: std.ArrayList(types.Transaction) = .empty,

    pub fn init(allocator: std.mem.Allocator) Mempool {
        return .{
            .allocator = allocator,
            .lock = .{},
            .txs = .empty,
        };
    }

    pub fn deinit(self: *Mempool) void {
        self.txs.deinit(self.allocator);
    }

    pub fn push(self: *Mempool, tx: types.Transaction) !void {
        self.lock.lock();
        defer self.lock.unlock();
        try self.txs.append(self.allocator, tx);
    }

    pub fn pop(self: *Mempool) ?types.Transaction {
        self.lock.lock();
        defer self.lock.unlock();
        if (self.txs.items.len == 0) return null;
        return self.txs.orderedRemove(0);
    }

    pub fn count(self: *Mempool) usize {
        self.lock.lock();
        defer self.lock.unlock();
        return self.txs.items.len;
    }

    /// Upper bound on queued transactions: caps the memory a valid-signature flood on the
    /// gossip port can pin in the 8 MB kernel heap (each queued tx is ~200 B).
    pub const MAX_MEMPOOL_TXS: usize = 1024;

    /// Adds `tx` unless a transaction with the same tx_id is already queued or the mempool is
    /// full. Returns error.MempoolFull at the cap so ingress can drop the datagram.
    pub fn pushUnique(self: *Mempool, tx: types.Transaction) !void {
        self.lock.lock();
        defer self.lock.unlock();
        for (self.txs.items) |q| {
            if (std.mem.eql(u8, &q.tx_id, &tx.tx_id)) return;
        }
        if (self.txs.items.len >= MAX_MEMPOOL_TXS) return error.MempoolFull;
        try self.txs.append(self.allocator, tx);
    }

    pub fn removeById(self: *Mempool, tx_id: types.Hash) void {
        self.lock.lock();
        defer self.lock.unlock();
        var i: usize = 0;
        while (i < self.txs.items.len) {
            if (std.mem.eql(u8, &self.txs.items[i].tx_id, &tx_id)) {
                _ = self.txs.orderedRemove(i);
            } else i += 1;
        }
    }
};

const smt_mod = @import("smt.zig");

/// Canonical immutable snapshot of consensus-bearing state.
/// Allocated in pinned memory across epochs; swapped via an 8-byte atomic pointer.
pub const SovereignState = struct {
    epoch_height: u64,
    block_hash: types.Hash,
    state_root: types.Hash,
    bfs_tree_root: u64,
    smt_root_idx: u32,
    account_count: u32,
    circulating_supply: u64 = types.GENESIS_SUPPLY_EDDIES,
    total_burned: u64 = 0,
};

/// Default key-block target: SHA256(resonance_hash || miner_pubkey) must fall below it, about
/// one in 4096 nonces. (It used to be all 0xFF, which accepted virtually any nonce.)
pub const DEFAULT_POR_TARGET: types.Hash = [_]u8{ 0x00, 0x0F } ++ [_]u8{0xFF} ** 30;

/// Bare-metal fleet target (PoW v2): 17 leading zero bits, about one in 131,072 nonces.
/// Measured on the 4-core OptiPlex: 79k PoR nonces/s in parallel dispatch, so ~1.7 s per block.
/// DEFAULT_POR_TARGET stays as-is for the host daemon and the Python-miner parity vectors.
pub const FLEET_POR_TARGET: types.Hash = [_]u8{ 0x00, 0x00, 0x7F } ++ [_]u8{0xFF} ** 29;

/// A key-block may not claim a timestamp further than this ahead of the local wall clock.
/// Tight enough that a miner cannot fake slow blocks to ease difficulty; the fleet syncs over
/// NTP at boot, and a node whose clock is more than this far behind will reject peers' blocks.
pub const MAX_KEY_BLOCK_FUTURE_DRIFT_NS: i128 = 2 * 60 * 1_000_000_000;

// ---------------------------------------------------------------------------------------------
// Difficulty retargeting (PoW v2 step 3): a rolling 16-block window, recalculated every block.
// ---------------------------------------------------------------------------------------------

/// Target block spacing.
pub const TARGET_SPACING_NS: i128 = 2_000_000_000;
/// Blocks whose targets are averaged; their timespan is measured over RETARGET_WINDOW intervals.
pub const RETARGET_WINDOW: usize = 16;
/// Median-Time-Past window: a new key-block must be stamped after the median of these.
pub const MTP_WINDOW: usize = 11;
/// Key-block history kept by the engine: RETARGET_WINDOW + 1 timestamps span 16 intervals.
pub const KEY_HISTORY_LEN: usize = RETARGET_WINDOW + 1;

pub const KeyBlockRecord = struct {
    timestamp_ns: i128,
    /// The target the block was mined against.
    target: types.Hash,
};

pub fn targetToInt(target: types.Hash) u256 {
    return std.mem.readInt(u256, &target, .big);
}

pub fn intToTarget(value: u256) types.Hash {
    var out: types.Hash = undefined;
    std.mem.writeInt(u256, &out, value, .big);
    return out;
}

/// Easiest target retargeting may reach: the genesis target x 4 (saturating).
pub fn powLimitFor(genesis_target: types.Hash) u256 {
    const g = targetToInt(genesis_target);
    return if (g > std.math.maxInt(u256) / 4) std.math.maxInt(u256) else g * 4;
}

/// Next target from a full history window (oldest first, KEY_HISTORY_LEN records): the average
/// target of the last RETARGET_WINDOW blocks, scaled by actual / expected timespan. The timespan
/// is clamped to [1/4, 4] x expected (so the target moves at most 4x against the window
/// average, and one lying timestamp cannot do more), and the result to [1, pow_limit].
/// Integer-only and deterministic: every node derives the same target from the same headers.
pub fn retargetFromWindow(history: []const KeyBlockRecord, pow_limit: u256) types.Hash {
    std.debug.assert(history.len == KEY_HISTORY_LEN);
    var sum: u512 = 0;
    for (history[1..]) |rec| sum += targetToInt(rec.target);
    const avg: u512 = sum / RETARGET_WINDOW;

    const expected: i128 = TARGET_SPACING_NS * RETARGET_WINDOW;
    const actual = std.math.clamp(
        history[history.len - 1].timestamp_ns - history[0].timestamp_ns,
        @divTrunc(expected, 4),
        expected * 4,
    );
    var next: u512 = avg * @as(u512, @intCast(actual)) / @as(u512, @intCast(expected));
    if (next > pow_limit) next = pow_limit;
    if (next == 0) next = 1;
    return intToTarget(@intCast(next));
}

/// Median of the last MTP_WINDOW key-block timestamps (0 with no history).
pub fn medianTimePast(history: []const KeyBlockRecord) i128 {
    const n = @min(history.len, MTP_WINDOW);
    if (n == 0) return 0;
    var times: [MTP_WINDOW]i128 = undefined;
    for (history[history.len - n ..], 0..) |rec, i| times[i] = rec.timestamp_ns;
    std.mem.sort(i128, times[0..n], {}, std.sort.asc(i128));
    return times[n / 2];
}

/// Evaluates one Proof-of-Resonance nonce for `work`. Returns the resonance hash when the
/// nonce is a valid solution for `miner_pubkey` at `timestamp_ns` (the proof commits the
/// header timestamp, so a search fixes it up front), null otherwise. Pure and allocation-free,
/// so it is safe to run concurrently on application processors.
pub fn evaluatePorNonce(work: *const MiningWork, miner_pubkey: [32]u8, timestamp_ns: i128, tx_root: types.Hash, nonce: u64) ?types.Hash {
    const orbit = attractor_mod.computeOrbit(work.attractor_seed, nonce);
    const min_energy = (128 * attractor_mod.FP_ONE) / 4;
    if (orbit.lyapunov_energy < min_energy) return null;

    const final_hash = attractor_mod.porProofHash(orbit.resonance_hash, miner_pubkey, timestamp_ns, tx_root);
    if (std.mem.order(u8, &final_hash, &work.target_difficulty) != .lt) return null;
    return orbit.resonance_hash;
}

/// Assembles the key-block header for a `work` item solved at `timestamp_ns`.
pub fn buildKeyBlock(
    work: *const MiningWork,
    miner_pubkey: [32]u8,
    timestamp_ns: i128,
    nonce: u64,
    resonance_hash: types.Hash,
) types.KeyBlockHeader {
    return .{
        .chain_id = work.chain_id,
        .epoch_height = work.epoch_height,
        .previous_key_hash = work.previous_key_hash,
        .proposer_pubkey = miner_pubkey,
        .attractor_seed = work.attractor_seed,
        .nonce = nonce,
        .por_resonance_hash = resonance_hash,
        .timestamp_ns = timestamp_ns,
    };
}

/// The key-block a miner must extend next. `attractor_seed` is bound to the chain tip, so a
/// solution is only valid for one (epoch, parent) pair and cannot be replayed or pre-mined.
pub const MiningWork = struct {
    chain_id: u64,
    epoch_height: u64,
    previous_key_hash: types.Hash,
    attractor_seed: types.Hash,
    target_difficulty: types.Hash,
};

/// attractor_seed = SHA256(previous_key_hash || epoch_height as u64 little-endian)
pub fn deriveAttractorSeed(previous_key_hash: types.Hash, epoch_height: u64) types.Hash {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update(&previous_key_hash);
    var buf8: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf8, epoch_height, .little);
    h.update(&buf8);
    var out: types.Hash = undefined;
    h.final(&out);
    return out;
}

/// A key-block's ordered transactions (at most MAX_BLOCK_TXS).
pub const BlockBody = struct {
    txs: [types.MAX_BLOCK_TXS]types.Transaction = undefined,
    len: usize = 0,

    pub fn slice(self: *const BlockBody) []const types.Transaction {
        return self.txs[0..self.len];
    }

    pub fn from(txs: []const types.Transaction) BlockBody {
        var b = BlockBody{};
        b.len = @min(txs.len, types.MAX_BLOCK_TXS);
        @memcpy(b.txs[0..b.len], txs[0..b.len]);
        return b;
    }
};

/// Accounts one key-block can touch: the miner plus a sender and receiver per transaction.
pub const MAX_TOUCHED_ACCOUNTS: usize = 2 * types.MAX_BLOCK_TXS + 1;

pub const TipSnapshot = struct {
    epoch_height: u64 = 0,
    latest_block_hash: types.Hash = [_]u8{0} ** 32,
    latest_key_hash: types.Hash = [_]u8{0} ** 32,
    latest_key_timestamp_ns: i128 = 0,
    conductor_epoch: u64 = 0,
    active_conductor: ?[32]u8 = null,
    circulating_supply: u64 = 0,
    total_burned: u64 = 0,
    state_slot_idx: usize = 0,
    current_smt_root_idx: u32 = 0,
    smt_epoch: u32 = 0,
    key_history: [KEY_HISTORY_LEN]KeyBlockRecord = undefined,
    key_history_len: usize = 0,
    touched_addrs: [MAX_TOUCHED_ACCOUNTS]types.Address = undefined,
    touched_prev: [MAX_TOUCHED_ACCOUNTS]?Account = undefined,
    touched_len: usize = 0,
    /// The applied block's body, returned to the mempool if the block is rolled back.
    body: BlockBody = .{},
    valid: bool = false,

    pub fn initEmpty() TipSnapshot {
        return .{};
    }
};

pub const BlockIngressDecision = enum {
    Applied,
    TieBreakWon, // Competitor won tie-break: rolled back local block and applied competitor
    TieBreakLost, // Local block won tie-break: retained local block, rejected competitor
    IgnoredStale, // Block is for older epoch or unknown tip
    RejectedInvalid, // Failed validation
};

pub const KEY_BLOCK_CACHE_CAP: usize = 64;

/// Durable key-block log (the archive node's SSD, see kernel/block_log.zig). Unset on
/// RAM-only nodes.
pub const KeyBlockLog = struct {
    ctx: *anyopaque,
    store: *const fn (ctx: *anyopaque, header: *const types.KeyBlockHeader, body: []const types.Transaction) void,
    erase: *const fn (ctx: *anyopaque, height: u64) void,
};

pub const ConsensusEngine = struct {
    pub const MAX_LIVE_LEDGER_BLOCKS: usize = 256;

    allocator: std.mem.Allocator,
    chain_id: u64,
    proposer_pubkey: [32]u8,
    bfs: bfs_mod.KaosBfs,
    accounts: std.AutoHashMap(types.Address, Account),
    dirty_accounts: std.AutoHashMap(types.Address, void),
    mempool: Mempool,
    attractor: attractor_mod.StrangeAttractor,
    smt_slab: smt_mod.SmtSlab,
    current_smt_root_idx: u32 = smt_mod.EMPTY_NODE_INDEX,
    session_trackers: std.AutoHashMap([32]u8, session_mod.SessionTracker),
    policy_mempool: std.ArrayList(session_mod.SessionPolicy) = .empty,

    // Pinned ring of SovereignState slots in heap memory
    state_bank: *[4]SovereignState,
    state_slot_idx: usize = 0,

    // THE 8-BYTE ATOMIC POINTER:
    // Strictly an 8-byte pointer (align 8), swapped via a single-instruction @atomicStore
    active_state: *const SovereignState,

    current_height: u64 = 0,
    latest_block_hash: types.Hash = [_]u8{0} ** 32,
    peer_table: gossip_mod.PeerTable,

    // Tokenomics & Monetary Policy
    circulating_supply: u64 = types.GENESIS_SUPPLY_EDDIES,
    total_burned: u64 = 0,
    enable_epoch_rewards: bool = false,
    storage_bond: u64 = 0,

    // Dual-Cadence Consensus & Proof-of-Resonance (PoR)
    active_conductor: ?[32]u8 = null,
    conductor_epoch: u64 = 0,
    current_micro_step: u32 = 0,
    latest_key_hash: types.Hash = [_]u8{0} ** 32,
    latest_key_timestamp_ns: i128 = 0,
    /// Last KEY_HISTORY_LEN accepted key-blocks, oldest first (retargeting and MTP).
    key_history: [KEY_HISTORY_LEN]KeyBlockRecord = undefined,
    key_history_len: usize = 0,
    latest_micro_hash: types.Hash = [_]u8{0} ** 32,
    por_target_difficulty: types.Hash = DEFAULT_POR_TARGET,
    /// Wall-clock source for key-block timestamps. The bare-metal kernel points this at the
    /// RTC/NTP clock. When unset, timestamps fall back to the monotonic clock and the
    /// future-drift check is skipped (as it is for a zero reading).
    wall_clock_ns: ?*const fn () i128 = null,
    tip_snapshot: TipSnapshot = TipSnapshot.initEmpty(),
    key_block_cache: [KEY_BLOCK_CACHE_CAP]wire_mod.KaosKeyBlockPacket = [_]wire_mod.KaosKeyBlockPacket{.{
        .magic = wire_mod.MAGIC_KEY_BLOCK,
        .version = wire_mod.VERSION_1,
        .reserved = [_]u8{0} ** 3,
        .chain_id = types.DEFAULT_CHAIN_ID,
        .epoch_height = 0,
        .nonce = 0,
        .timestamp_ns = 0,
        .proposer_pubkey = [_]u8{0} ** 32,
        .attractor_seed = [_]u8{0} ** 32,
        .previous_key_hash = [_]u8{0} ** 32,
        .por_resonance_hash = [_]u8{0} ** 32,
    }} ** KEY_BLOCK_CACHE_CAP,
    key_block_cache_count: usize = 0,
    key_block_log: ?KeyBlockLog = null,
    /// Bodies of the cached key-blocks (heap: 64 x ~1 KB is too big for the boot stack).
    body_cache: ?*[KEY_BLOCK_CACHE_CAP]BlockBody = null,
    /// Key-blocks replayed from the archive log at boot (telemetry).
    replayed_blocks: u64 = 0,

    pub fn init(allocator: std.mem.Allocator, chain_id: u64, proposer_pubkey: [32]u8) !ConsensusEngine {
        const bfs = try bfs_mod.KaosBfs.init(allocator);
        const seed = [_]u8{0x7A} ** 32;

        const bank = try allocator.create([4]SovereignState);
        bank[0] = SovereignState{
            .epoch_height = 0,
            .block_hash = [_]u8{0} ** 32,
            .state_root = smt_mod.EMPTY_HASHES[0],
            .bfs_tree_root = bfs.root_inode_id,
            .smt_root_idx = smt_mod.EMPTY_NODE_INDEX,
            .account_count = 0,
            .circulating_supply = types.GENESIS_SUPPLY_EDDIES,
            .total_burned = 0,
        };

        return ConsensusEngine{
            .allocator = allocator,
            .chain_id = chain_id,
            .proposer_pubkey = proposer_pubkey,
            .bfs = bfs,
            .accounts = std.AutoHashMap(types.Address, Account).init(allocator),
            .dirty_accounts = std.AutoHashMap(types.Address, void).init(allocator),
            .mempool = Mempool.init(allocator),
            .attractor = attractor_mod.StrangeAttractor.initFromSeed(seed),
            .smt_slab = smt_mod.SmtSlab.init(allocator),
            .current_smt_root_idx = smt_mod.EMPTY_NODE_INDEX,
            .session_trackers = std.AutoHashMap([32]u8, session_mod.SessionTracker).init(allocator),
            .policy_mempool = .empty,
            .state_bank = bank,
            .state_slot_idx = 0,
            .active_state = &bank[0],
            .current_height = 0,
            .latest_block_hash = [_]u8{0} ** 32,
            .peer_table = gossip_mod.PeerTable.init(chain_id, proposer_pubkey),
            .circulating_supply = types.GENESIS_SUPPLY_EDDIES,
            .total_burned = 0,
            .enable_epoch_rewards = false,
            .storage_bond = 0,
        };
    }

    /// Boot-time crash recovery: scan Kaos-BFS to reconstruct working state, accounts, and block height.
    pub fn recoverFromBfs(allocator: std.mem.Allocator, chain_id: u64, proposer_pubkey: [32]u8, bfs: bfs_mod.KaosBfs) !ConsensusEngine {
        var accounts = std.AutoHashMap(types.Address, Account).init(allocator);
        const dirty_accounts = std.AutoHashMap(types.Address, void).init(allocator);

        // 1. Scan /kos/state for existing account inodes
        var fs = bfs;
        var state_it = try fs.dirIterator("/kos/state");
        while (state_it.next()) |in| {
            const hex_name = in.getName();
            if (hex_name.len != 40) continue;
            var addr: types.Address = undefined;
            _ = std.fmt.hexToBytes(&addr, hex_name) catch continue;

            const bal: u128 = if (in.getAttribute("balance")) |attr| attr.Int else 0;
            const nonce: u64 = if (in.getAttribute("nonce")) |attr| @as(u64, @intCast(attr.Int)) else 0;

            try accounts.put(addr, .{
                .address = addr,
                .balance_kos = bal,
                .nonce = nonce,
            });
        }

        // 2. Determine highest confirmed block height
        var ledger_it = try fs.dirIterator("/kos/ledger");

        var max_height: u64 = 0;
        var latest_hash: types.Hash = [_]u8{0} ** 32;

        while (ledger_it.next()) |in| {
            const h: u64 = if (in.getAttribute("height")) |attr| @as(u64, @intCast(attr.Int)) else 0;
            if (h >= max_height) {
                max_height = h;
                const data = in.getData();
                if (std.mem.indexOf(u8, data, "HASH=0x")) |idx| {
                    if (data.len >= idx + 7 + 64) {
                        const hash_hex = data[idx + 7 .. idx + 7 + 64];
                        _ = std.fmt.hexToBytes(&latest_hash, hash_hex) catch {};
                    }
                }
            }
        }

        // 3. Reconstruct SMT Root from recovered accounts
        var smt_slab = smt_mod.SmtSlab.init(allocator);
        var current_smt_root_idx: u32 = smt_mod.EMPTY_NODE_INDEX;
        var leaves: std.ArrayList(smt_mod.LeafEntry) = .empty;
        defer leaves.deinit(allocator);

        var it = accounts.iterator();
        while (it.next()) |entry| {
            try leaves.append(allocator, .{
                .key = computeAccountSmtKey(entry.key_ptr.*),
                .value_hash = computeAccountValHash(entry.value_ptr.*),
                .is_deleted = false,
            });
        }

        const state_root = if (leaves.items.len > 0) blk: {
            const res = try smt_slab.updateBatch(current_smt_root_idx, leaves.items);
            current_smt_root_idx = res.root_idx;
            break :blk res.state_root;
        } else smt_mod.EMPTY_HASHES[0];

        const bank = try allocator.create([4]SovereignState);
        bank[0] = SovereignState{
            .epoch_height = max_height,
            .block_hash = latest_hash,
            .state_root = state_root,
            .bfs_tree_root = bfs.root_inode_id,
            .smt_root_idx = current_smt_root_idx,
            .account_count = @intCast(accounts.count()),
        };

        const seed = [_]u8{0x7A} ** 32;

        return ConsensusEngine{
            .allocator = allocator,
            .chain_id = chain_id,
            .proposer_pubkey = proposer_pubkey,
            .bfs = bfs,
            .accounts = accounts,
            .dirty_accounts = dirty_accounts,
            .mempool = Mempool.init(allocator),
            .attractor = attractor_mod.StrangeAttractor.initFromSeed(seed),
            .smt_slab = smt_slab,
            .current_smt_root_idx = current_smt_root_idx,
            .session_trackers = std.AutoHashMap([32]u8, session_mod.SessionTracker).init(allocator),
            .policy_mempool = .empty,
            .state_bank = bank,
            .state_slot_idx = 0,
            .active_state = &bank[0],
            .current_height = max_height,
            .latest_block_hash = latest_hash,
            .peer_table = gossip_mod.PeerTable.init(chain_id, proposer_pubkey),
            .storage_bond = 0,
        };
    }

    pub fn deinit(self: *ConsensusEngine) void {
        self.bfs.deinit();
        self.accounts.deinit();
        self.dirty_accounts.deinit();
        self.mempool.deinit();
        self.smt_slab.deinit();
        self.session_trackers.deinit();
        self.policy_mempool.deinit(self.allocator);
        self.allocator.destroy(self.state_bank);
        if (self.body_cache) |bc| self.allocator.destroy(bc);
    }

    /// Registers a cryptographically authorized agent session policy
    pub fn registerSessionPolicy(self: *ConsensusEngine, policy: session_mod.SessionPolicy) !void {
        if (!policy.verifyMasterSignature()) return error.InvalidMasterSignature;
        if (!self.accounts.contains(policy.master_address)) return error.MasterAccountNotFound;

        const tracker = session_mod.SessionTracker.init(policy, self.current_height);
        try self.session_trackers.put(policy.session_pubkey, tracker);

        // Record policy registration in Kaos-BFS
        var policy_name_buf: [64]u8 = undefined;
        const sess_hex = std.fmt.bytesToHex(policy.session_pubkey, .lower);
        const policy_name = std.fmt.bufPrint(&policy_name_buf, "{s}", .{sess_hex[0..16]}) catch "policy";
        _ = self.bfs.createFile("/kos/policies", policy_name, &policy.master_address) catch null;
    }

    /// Submits a cryptographically authorized session policy to the consensus mempool for in-block sealing
    pub fn queueSessionPolicy(self: *ConsensusEngine, policy: session_mod.SessionPolicy) !void {
        if (!policy.verifyMasterSignature()) return error.InvalidMasterSignature;
        if (!self.accounts.contains(policy.master_address)) return error.MasterAccountNotFound;

        // Dedup check 1: Already active in session_trackers
        if (self.session_trackers.contains(policy.session_pubkey)) return error.PolicyAlreadyActive;

        // Dedup check 2: Already queued in policy_mempool
        for (self.policy_mempool.items) |p| {
            if (std.mem.eql(u8, &p.session_pubkey, &policy.session_pubkey)) {
                return error.PolicyAlreadyQueued;
            }
        }

        try self.policy_mempool.append(self.allocator, policy);
    }

    /// Ingests a raw KAAWP v1 policy packet through 3-tier filtering and queues for consensus sealing
    pub fn submitPolicyPacket(self: *ConsensusEngine, packet: wire_mod.KaawpPolicyPacket) wire_mod.IngressVerdict {
        const filter = wire_mod.IngressFilter{
            .expected_chain_id = self.chain_id,
        };
        const verdict = filter.processPolicyIngress(&packet, self);
        if (verdict != .Valid) return verdict;

        self.queueSessionPolicy(packet.toPolicy()) catch return .DropPreflight;
        return .Valid;
    }

    /// Retrieve active session tracker pointer for inspection or verification
    pub fn getSessionTracker(self: *const ConsensusEngine, session_pubkey: [32]u8) ?*const session_mod.SessionTracker {
        return self.session_trackers.getPtr(session_pubkey);
    }

    /// Ingests a raw KAAWP v1 packet through the 3-Tier Anti-DoS pipeline and enqueues to mempool
    pub fn submitPacket(self: *ConsensusEngine, packet: wire_mod.KaawpPacket) wire_mod.IngressVerdict {
        const filter = wire_mod.IngressFilter{
            .expected_chain_id = self.chain_id,
        };
        const verdict = filter.processIngress(&packet, self);
        if (verdict != .Valid) return verdict;

        const tx = packet.toTransaction();
        self.mempool.push(tx) catch return .DropPreflight;
        return .Valid;
    }

    /// Acquire an atomic point-in-time value copy of SovereignState.
    /// Takes ~12ns (single .acquire load + 88-byte value copy onto caller stack).
    /// Readers own their copy independently of ring-buffer slot wraparound in state_bank.
    pub fn getSnapshot(self: *const ConsensusEngine) SovereignState {
        const ptr = @atomicLoad(*const SovereignState, &self.active_state, .acquire);
        return ptr.*;
    }

    /// Derives uniform 256-bit SMT key from address (eliminating the 96 zero-suffix level tax)
    pub fn computeAccountSmtKey(addr: types.Address) smt_mod.Hash {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KOS_ACCOUNT\x00\x00\x00\x00\x00");
        hasher.update(&addr);
        var out: smt_mod.Hash = undefined;
        hasher.final(&out);
        return out;
    }

    /// Computes cryptographic hash of account state (balance || nonce)
    pub fn computeAccountValHash(acct: Account) smt_mod.Hash {
        var val_hasher = std.crypto.hash.sha2.Sha256.init(.{});
        var buf16: [16]u8 = undefined;
        var buf8: [8]u8 = undefined;
        std.mem.writeInt(u128, &buf16, acct.balance_kos, .little);
        val_hasher.update(&buf16);
        std.mem.writeInt(u64, &buf8, acct.nonce, .little);
        val_hasher.update(&buf8);
        var val_hash: smt_mod.Hash = undefined;
        val_hasher.final(&val_hash);
        return val_hash;
    }

    pub fn credit(self: *ConsensusEngine, addr: types.Address, amount: u128) !void {
        var acct = self.accounts.get(addr) orelse Account{
            .address = addr,
            .balance_kos = 0,
            .nonce = 0,
        };
        acct.balance_kos += amount;
        try self.accounts.put(addr, acct);
        try self.dirty_accounts.put(addr, {});

        // Sync to Kaos-BFS
        try self.syncAccountToBfs(acct);
    }

    pub fn syncAccountToBfs(self: *ConsensusEngine, acct: Account) !void {
        const hex_addr = std.fmt.bytesToHex(acct.address, .lower);
        var data_buf: [128]u8 = undefined;
        const data_str = try std.fmt.bufPrint(&data_buf, "KOS_ACCOUNT:0x{s}:BALANCE={d}:NONCE={d}\n", .{ &hex_addr, acct.balance_kos, acct.nonce });

        const inode = try self.bfs.createFile("/kos/state", &hex_addr, data_str);
        try self.bfs.setAttribute(inode.id, "balance", .{ .Int = acct.balance_kos });
        try self.bfs.setAttribute(inode.id, "nonce", .{ .Int = acct.nonce });
        try self.bfs.setAttribute(inode.id, "token", bfs_types.AttrValue.makeString("KOS"));
    }

    pub fn stepEpoch(self: *ConsensusEngine, vrf_beacon: types.Hash, timestamp_ns: i128) !types.BlockHeader {
        return self.sealEpoch(vrf_beacon, timestamp_ns, self.enable_epoch_rewards, true);
    }

    /// Executes the mempool, commits state and seals the next block. `proposer_reward` mints the
    /// epoch reward to this node's own proposer key; key-block sealing passes false because the
    /// reward goes to the key-block miner and must be identical on every node.
    fn sealEpoch(self: *ConsensusEngine, vrf_beacon: types.Hash, timestamp_ns: i128, proposer_reward: bool, run_mempool: bool) !types.BlockHeader {
        const proposer_addr = types.computeAddress(self.proposer_pubkey);
        var executed_txs: u32 = 0;

        var deferred_txs: std.ArrayList(types.Transaction) = .empty;
        defer deferred_txs.deinit(self.allocator);

        // COW Staging Overlay: isolate uncommitted mutations from canonical working state
        var staged_accounts = std.AutoHashMap(types.Address, Account).init(self.allocator);
        defer staged_accounts.deinit();

        // 1. Strange Attractor Lyapunov Epoch Reward Minting (if enabled)
        if (proposer_reward) {
            const epoch_reward = types.computeEpochReward(self.current_height, self.circulating_supply);
            if (epoch_reward > 0) {
                var prop_acct = staged_accounts.get(proposer_addr) orelse (self.accounts.get(proposer_addr) orelse Account{
                    .address = proposer_addr,
                    .balance_kos = 0,
                    .nonce = 0,
                });
                prop_acct.balance_kos += epoch_reward;
                try staged_accounts.put(proposer_addr, prop_acct);
                self.circulating_supply += epoch_reward;
            }
        }

        // 0. Commit pending consensus policy registrations for this epoch
        var policy_idx: usize = 0;
        while (policy_idx < self.policy_mempool.items.len) : (policy_idx += 1) {
            const policy = self.policy_mempool.items[policy_idx];
            self.registerSessionPolicy(policy) catch continue;
        }
        self.policy_mempool.clearRetainingCapacity();

        // Process mempool transactions (dev stepEpoch only: key-blocks carry their own body)
        while (if (run_mempool) self.mempool.pop() else null) |tx| {
            // 1. Cross-Chain Replay Defense
            if (tx.chain_id != self.chain_id) continue;

            if (!tx.verifySignature()) continue;

            // Resolve debit address: if sender_pubkey is a registered session key, validate policy & debit master
            var debit_addr: types.Address = undefined;
            var active_session_tracker: ?*session_mod.SessionTracker = null;

            if (self.session_trackers.getPtr(tx.sender_pubkey)) |tracker| {
                // Enforce kernel policy invariants (including miner tip fee)
                tracker.validateSpend(tx.amount, tx.priority_fee, tx.receiver, self.current_height) catch continue;
                debit_addr = tracker.policy.master_address;
                active_session_tracker = tracker;
            } else {
                // If this transaction was signed with KAAWP session flags (0x0001),
                // it MUST have a registered SessionPolicy. Unregistered session keys are rejected immediately!
                const kaawp_session = tx.computeKaawpDigest(0x0001);
                if (std.mem.eql(u8, &tx.tx_id, &kaawp_session)) {
                    continue;
                }
                debit_addr = types.computeAddress(tx.sender_pubkey);
            }

            var debit_acct = staged_accounts.get(debit_addr) orelse (self.accounts.get(debit_addr) orelse continue);
            const total_required = @as(u128, tx.amount) + @as(u128, tx.priority_fee);
            if (debit_acct.balance_kos < total_required) continue;

            // Enforce Kaos-BFS Inode Storage Bond (if enabled)
            if (self.storage_bond > 0) {
                const remaining_bal = debit_acct.balance_kos - total_required;
                if (remaining_bal > 0 and remaining_bal < self.storage_bond) {
                    continue; // Cannot violate account storage bond
                }
            }

            // 2. Nonce Gap Protection: Defer future nonces instead of dropping
            if (tx.nonce > debit_acct.nonce) {
                try deferred_txs.append(self.allocator, tx);
                continue;
            }
            if (tx.nonce < debit_acct.nonce) {
                continue; // Stale nonce: drop
            }

            // Execute Debit in staging
            debit_acct.balance_kos -= total_required;
            debit_acct.nonce += 1;
            try staged_accounts.put(debit_addr, debit_acct);

            // Record confirmed spend velocity against session policy (amount + fee)
            if (active_session_tracker) |tracker| {
                tracker.recordSpend(tx.amount + tx.priority_fee, self.current_height);
            }

            // Execute Credit to Receiver in staging
            var receiver_acct = staged_accounts.get(tx.receiver) orelse (self.accounts.get(tx.receiver) orelse Account{
                .address = tx.receiver,
                .balance_kos = 0,
                .nonce = 0,
            });
            receiver_acct.balance_kos += tx.amount;
            try staged_accounts.put(tx.receiver, receiver_acct);

            // Dual-Tier Fee Economy: Base Fee Burn + Proposer Priority Tip
            if (tx.priority_fee > 0) {
                const burn_fee = @min(@as(u64, @intCast(tx.priority_fee)), types.BASE_FEE_EDDIES);
                const proposer_tip = tx.priority_fee - burn_fee;

                // Permanent Deflationary Burn
                if (burn_fee > 0) {
                    self.total_burned += burn_fee;
                    self.circulating_supply -%= burn_fee;
                }

                // Credit Priority Tip to Proposer in staging
                if (proposer_tip > 0) {
                    var prop_acct = staged_accounts.get(proposer_addr) orelse (self.accounts.get(proposer_addr) orelse Account{
                        .address = proposer_addr,
                        .balance_kos = 0,
                        .nonce = 0,
                    });
                    prop_acct.balance_kos += proposer_tip;
                    try staged_accounts.put(proposer_addr, prop_acct);
                }
            }

            executed_txs += 1;
        }

        // Re-queue deferred valid future transactions into mempool for next epoch
        for (deferred_txs.items) |tx| {
            try self.mempool.push(tx);
        }

        const next_height = self.current_height + 1;
        try self.smt_slab.advanceEpoch(@intCast(next_height));

        // Compute deterministic State Root via Sparse Merkle Tree ONLY from dirty accounts
        var leaves: std.ArrayList(smt_mod.LeafEntry) = .empty;
        defer leaves.deinit(self.allocator);

        // 1. Collect accounts dirtied via direct credit() before this epoch
        var dirty_it = self.dirty_accounts.keyIterator();
        while (dirty_it.next()) |addr_ptr| {
            const addr = addr_ptr.*;
            const acct = staged_accounts.get(addr) orelse self.accounts.get(addr).?;
            try leaves.append(self.allocator, .{
                .key = computeAccountSmtKey(addr),
                .value_hash = computeAccountValHash(acct),
                .is_deleted = false,
            });
        }

        // 2. Collect accounts dirtied during this epoch's transaction staging
        var stage_it = staged_accounts.iterator();
        while (stage_it.next()) |entry| {
            if (!self.dirty_accounts.contains(entry.key_ptr.*)) {
                try leaves.append(self.allocator, .{
                    .key = computeAccountSmtKey(entry.key_ptr.*),
                    .value_hash = computeAccountValHash(entry.value_ptr.*),
                    .is_deleted = false,
                });
            }
        }

        const state_root: types.Hash = if (leaves.items.len > 0) blk: {
            const res = try self.smt_slab.updateBatch(self.current_smt_root_idx, leaves.items);
            self.current_smt_root_idx = res.root_idx;
            break :blk res.state_root;
        } else self.smt_slab.getNodeHash(self.current_smt_root_idx, 0);

        // TWO-PHASE COMMIT:
        // Only after SMT validation succeeds do we commit staged accounts to canonical state and BFS
        var commit_it = staged_accounts.iterator();
        while (commit_it.next()) |entry| {
            try self.accounts.put(entry.key_ptr.*, entry.value_ptr.*);
            try self.syncAccountToBfs(entry.value_ptr.*);
        }
        self.dirty_accounts.clearRetainingCapacity();

        // Increment Epoch Height and Seal Block
        self.current_height = next_height;
        const header = types.BlockHeader{
            .chain_id = self.chain_id,
            .epoch_height = self.current_height,
            .previous_block_hash = self.latest_block_hash,
            .state_root = state_root,
            .vrf_beacon = vrf_beacon,
            .tx_count = executed_txs,
            .timestamp_ns = timestamp_ns,
        };

        self.latest_block_hash = header.computeHash();

        // Write Block record to Kaos-BFS
        var block_name_buf: [32]u8 = undefined;
        const block_name = try std.fmt.bufPrint(&block_name_buf, "block_{d}", .{self.current_height});
        const block_hash_hex = std.fmt.bytesToHex(self.latest_block_hash, .lower);
        var block_data_buf: [256]u8 = undefined;
        const block_data = try std.fmt.bufPrint(&block_data_buf, "EPOCH={d}|TXS={d}|HASH=0x{s}\n", .{ self.current_height, executed_txs, &block_hash_hex });

        const blk_inode = try self.bfs.createFile("/kos/ledger", block_name, block_data);
        try self.bfs.setAttribute(blk_inode.id, "height", .{ .Int = self.current_height });
        try self.bfs.setAttribute(blk_inode.id, "tx_count", .{ .Int = executed_txs });

        // Rolling ledger retention: prune blocks older than MAX_LIVE_LEDGER_BLOCKS from live BFS
        if (self.current_height > MAX_LIVE_LEDGER_BLOCKS) {
            const prune_height = self.current_height - MAX_LIVE_LEDGER_BLOCKS;
            var prune_name_buf: [32]u8 = undefined;
            const prune_name = std.fmt.bufPrint(&prune_name_buf, "block_{d}", .{prune_height}) catch "";
            if (prune_name.len > 0) {
                self.bfs.unlinkFile("/kos/ledger", prune_name) catch {};
            }
        }

        // Update candidate SovereignState in pinned ring buffer
        const next_slot = (self.state_slot_idx + 1) % self.state_bank.len;
        self.state_bank[next_slot] = SovereignState{
            .epoch_height = self.current_height,
            .block_hash = self.latest_block_hash,
            .state_root = state_root,
            .bfs_tree_root = self.bfs.root_inode_id,
            .smt_root_idx = self.current_smt_root_idx,
            .account_count = @intCast(self.accounts.count()),
            .circulating_supply = self.circulating_supply,
            .total_burned = self.total_burned,
        };

        // THE 8-BYTE ATOMIC POINTER SWAP:
        // Hardware atomic release store on x86_64 quadword (align 8)
        @atomicStore(*const SovereignState, &self.active_state, &self.state_bank[next_slot], .release);
        self.state_slot_idx = next_slot;

        return header;
    }

    pub fn computeStateRoot(self: *ConsensusEngine) !types.Hash {
        if (self.dirty_accounts.count() == 0) {
            return self.smt_slab.getNodeHash(self.current_smt_root_idx, 0);
        }

        var leaves: std.ArrayList(smt_mod.LeafEntry) = .empty;
        defer leaves.deinit(self.allocator);

        var dirty_it = self.dirty_accounts.keyIterator();
        while (dirty_it.next()) |addr_ptr| {
            const addr = addr_ptr.*;
            if (self.accounts.get(addr)) |acct| {
                try leaves.append(self.allocator, .{
                    .key = computeAccountSmtKey(addr),
                    .value_hash = computeAccountValHash(acct),
                    .is_deleted = false,
                });
            }
        }

        const res = try self.smt_slab.updateBatch(self.current_smt_root_idx, leaves.items);
        self.current_smt_root_idx = res.root_idx;
        self.dirty_accounts.clearRetainingCapacity();
        return res.state_root;
    }

    /// The next key-block to mine. Key-blocks are the only thing that advances height, so the
    /// next key-block is for current_height + 1 and extends the latest key hash.
    pub fn currentWork(self: *const ConsensusEngine) MiningWork {
        const epoch = self.current_height + 1;
        return .{
            .chain_id = self.chain_id,
            .epoch_height = epoch,
            .previous_key_hash = self.latest_key_hash,
            .attractor_seed = deriveAttractorSeed(self.latest_key_hash, epoch),
            .target_difficulty = self.nextTargetDifficulty(),
        };
    }

    pub fn keyHistory(self: *const ConsensusEngine) []const KeyBlockRecord {
        return self.key_history[0..self.key_history_len];
    }

    fn pushKeyHistory(self: *ConsensusEngine, rec: KeyBlockRecord) void {
        if (self.key_history_len < KEY_HISTORY_LEN) {
            self.key_history[self.key_history_len] = rec;
            self.key_history_len += 1;
        } else {
            std.mem.copyForwards(KeyBlockRecord, self.key_history[0 .. KEY_HISTORY_LEN - 1], self.key_history[1..]);
            self.key_history[KEY_HISTORY_LEN - 1] = rec;
        }
    }

    /// Target for the next key-block: `por_target_difficulty` (the genesis target) until the
    /// window is full, then the rolling retarget, never easier than genesis x 4.
    pub fn nextTargetDifficulty(self: *const ConsensusEngine) types.Hash {
        if (self.key_history_len < KEY_HISTORY_LEN) return self.por_target_difficulty;
        return retargetFromWindow(self.keyHistory(), powLimitFor(self.por_target_difficulty));
    }

    /// Mean spacing of the key-blocks in the history window, or null with fewer than two.
    pub fn averageKeyBlockSpacingNs(self: *const ConsensusEngine) ?i128 {
        const h = self.keyHistory();
        if (h.len < 2) return null;
        return @divTrunc(h[h.len - 1].timestamp_ns - h[0].timestamp_ns, @as(i128, @intCast(h.len - 1)));
    }

    /// Local wall-clock reading used for key-block timestamps (0 when no clock is available).
    pub fn wallClockNs(self: *const ConsensusEngine) i128 {
        if (self.wall_clock_ns) |f| return f();
        return types.getMonotonicTimeNs();
    }

    /// Timestamp for a new key-block: the local clock, but always after the Median-Time-Past.
    pub fn nextKeyBlockTimestamp(self: *const ConsensusEngine) i128 {
        return @max(self.wallClockNs(), medianTimePast(self.keyHistory()) + 1);
    }

    /// Validates a Proof-of-Resonance Key-Block and seals the next block with it: credits the
    /// miner's reward, executes the mempool, and advances height, state root and tip together.
    /// A key-block must extend the current tip: the next epoch, the current key hash as parent,
    /// and the seed derived from both. Replays and blocks for any other epoch are rejected.
    pub fn applyKeyBlock(self: *ConsensusEngine, header: *const types.KeyBlockHeader) !void {
        return self.applyKeyBlockWithBody(header, &.{});
    }

    /// Stages one plain signed transfer against the parent state (plus earlier transfers of the
    /// same block). Any failure makes the whole block invalid: validators never skip, so
    /// every node executes exactly the same body. Session-key (KAAWP) spends are not valid in
    /// blocks yet (v1: their policies are not on-chain).
    pub fn stageTransfer(
        self: *const ConsensusEngine,
        staged: *std.AutoHashMap(types.Address, Account),
        tx: *const types.Transaction,
        burned: *u64,
        tips: *u128,
    ) !void {
        if (tx.chain_id != self.chain_id) return error.TxWrongChain;
        const digest = tx.computeDigest();
        if (!std.mem.eql(u8, &tx.tx_id, &digest) or !tx.verifySignature()) return error.TxBadSignature;
        const from = types.computeAddress(tx.sender_pubkey);
        var sender = staged.get(from) orelse (self.accounts.get(from) orelse return error.TxUnknownSender);
        if (tx.nonce < sender.nonce) return error.TxNonceStale; // already consumed: never valid again
        if (tx.nonce > sender.nonce) return error.TxNonceFuture; // may become valid once earlier nonces land
        const total = @as(u128, tx.amount) + tx.priority_fee;
        if (sender.balance_kos < total) return error.TxInsufficientBalance;
        sender.balance_kos -= total;
        sender.nonce += 1;
        try staged.put(from, sender);

        var to = staged.get(tx.receiver) orelse (self.accounts.get(tx.receiver) orelse Account{ .address = tx.receiver, .balance_kos = 0, .nonce = 0 });
        to.balance_kos += tx.amount;
        try staged.put(tx.receiver, to);

        const burn = @min(tx.priority_fee, types.BASE_FEE_EDDIES);
        burned.* += burn;
        tips.* += tx.priority_fee - burn;
    }

    /// Miner side: picks up to MAX_BLOCK_TXS mempool transactions that are valid in sequence
    /// against the tip state. Transactions that can never become valid are dropped.
    pub fn selectBlockBody(self: *ConsensusEngine) BlockBody {
        var body = BlockBody{};
        var staged = std.AutoHashMap(types.Address, Account).init(self.allocator);
        defer staged.deinit();
        var burned: u64 = 0;
        var tips: u128 = 0;
        var drop: [16]types.Hash = undefined;
        var drop_len: usize = 0;

        self.mempool.lock.lock();
        for (self.mempool.txs.items) |*tx| {
            if (body.len == types.MAX_BLOCK_TXS) break;
            self.stageTransfer(&staged, tx, &burned, &tips) catch |err| {
                if ((err == error.TxWrongChain or err == error.TxBadSignature or err == error.TxNonceStale) and drop_len < drop.len) {
                    drop[drop_len] = tx.tx_id;
                    drop_len += 1;
                }
                continue;
            };
            body.txs[body.len] = tx.*;
            body.len += 1;
        }
        self.mempool.lock.unlock();
        for (drop[0..drop_len]) |id| self.mempool.removeById(id);
        return body;
    }

    fn putAccount(self: *ConsensusEngine, acct: Account) !void {
        try self.accounts.put(acct.address, acct);
        try self.dirty_accounts.put(acct.address, {});
        try self.syncAccountToBfs(acct);
    }

    /// Validates a key-block and its body and seals the next block with them: executes the
    /// body (all-or-nothing), credits the miner's reward and tips, and advances height, state
    /// root and tip together. The same inputs give the same state on every node.
    pub fn applyKeyBlockWithBody(self: *ConsensusEngine, header: *const types.KeyBlockHeader, body: []const types.Transaction) !void {
        if (header.chain_id != self.chain_id) return error.InvalidChainId;
        const work = self.currentWork();
        if (header.epoch_height != work.epoch_height) return error.KeyBlockNotNextEpoch;
        if (!std.mem.eql(u8, &header.previous_key_hash, &work.previous_key_hash)) return error.KeyBlockNotOnTip;
        if (!std.mem.eql(u8, &header.attractor_seed, &work.attractor_seed)) return error.InvalidAttractorSeed;

        // Timestamps must be after the Median-Time-Past of the last 11 key-blocks (one miner
        // cannot drag chain time backwards) and not run far ahead of the local clock. The drift
        // check needs a real wall clock: the monotonic fallback counts from boot, so comparing
        // it with a peer's timestamps would reject peers with longer uptime.
        if (header.timestamp_ns <= medianTimePast(self.keyHistory())) return error.KeyBlockTimestampBeforeMedian;
        if (self.wall_clock_ns) |clock| {
            const now_ns = clock();
            if (now_ns > 0 and header.timestamp_ns > now_ns + MAX_KEY_BLOCK_FUTURE_DRIFT_NS) {
                return error.KeyBlockTimestampTooFarAhead;
            }
        }

        // The body must be exactly what the header commits to
        if (body.len != header.tx_count or body.len > types.MAX_BLOCK_TXS) return error.BlockBodyMismatch;
        const tx_root = types.computeTxRoot(body);
        if (!std.mem.eql(u8, &tx_root, &header.tx_root)) return error.BlockBodyMismatch;

        // Verify PoR Resonance Proof (commits timestamp and tx_root: re-stamping or swapping
        // the body invalidates it)
        if (!attractor_mod.verifyProofOfResonance(
            header.attractor_seed,
            header.nonce,
            header.por_resonance_hash,
            header.proposer_pubkey,
            header.timestamp_ns,
            header.tx_root,
            work.target_difficulty,
        )) {
            return error.InvalidProofOfResonance;
        }

        // Execute the body against the parent state before changing anything
        var staged = std.AutoHashMap(types.Address, Account).init(self.allocator);
        defer staged.deinit();
        var burned: u64 = 0;
        var tips: u128 = 0;
        for (body) |*tx| try self.stageTransfer(&staged, tx, &burned, &tips);

        // Snapshot every touched account, then commit: body, reward, tips, burn
        const miner_addr = types.computeAddress(header.proposer_pubkey);
        self.takeTipSnapshot(miner_addr, body);
        var stage_it = staged.iterator();
        while (stage_it.next()) |entry| try self.putAccount(entry.value_ptr.*);
        const epoch_reward = types.computeEpochReward(header.epoch_height, self.circulating_supply);
        if (epoch_reward > 0) {
            try self.credit(miner_addr, epoch_reward);
            self.circulating_supply += epoch_reward;
        }
        if (tips > 0) try self.credit(miner_addr, tips);
        if (burned > 0) {
            self.total_burned += burned;
            self.circulating_supply -%= burned;
        }

        // Seal the block: the key hash is the beacon and the header timestamp the block time,
        // so every node that applies this key-block derives the same block hash and state root.
        const key_hash = header.computeHash();
        _ = try self.sealEpoch(key_hash, header.timestamp_ns, false, false);

        // Install new Attractor Conductor for the micro-block epoch
        self.active_conductor = header.proposer_pubkey;
        self.conductor_epoch = header.epoch_height;
        self.current_micro_step = 0;
        self.latest_key_hash = key_hash;
        self.latest_key_timestamp_ns = header.timestamp_ns;
        self.pushKeyHistory(.{ .timestamp_ns = header.timestamp_ns, .target = work.target_difficulty });

        // Record in key-block cache for P2P sync serving
        const cache_pkt = wire_mod.KaosKeyBlockPacket.fromHeader(header);
        self.key_block_cache[header.epoch_height % KEY_BLOCK_CACHE_CAP] = cache_pkt;
        if (self.key_block_cache_count < KEY_BLOCK_CACHE_CAP) self.key_block_cache_count += 1;
        if (self.body_cache == null) {
            self.body_cache = self.allocator.create([KEY_BLOCK_CACHE_CAP]BlockBody) catch null;
        }
        if (self.body_cache) |bc| bc[header.epoch_height % KEY_BLOCK_CACHE_CAP] = BlockBody.from(body);

        for (body) |*tx| self.mempool.removeById(tx.tx_id);
        if (self.key_block_log) |log| log.store(log.ctx, header, body);
    }

    /// Body of a cached key-block (empty when the block had none or is not cached).
    pub fn getKeyBlockBodyByEpoch(self: *const ConsensusEngine, epoch: u64) []const types.Transaction {
        if (self.getKeyBlockByEpoch(epoch) == null) return &.{};
        const bc = self.body_cache orelse return &.{};
        return bc[epoch % KEY_BLOCK_CACHE_CAP].slice();
    }

    pub fn takeTipSnapshot(self: *ConsensusEngine, next_proposer_addr: types.Address, body: []const types.Transaction) void {
        self.tip_snapshot = .{
            .epoch_height = self.current_height,
            .latest_block_hash = self.latest_block_hash,
            .latest_key_hash = self.latest_key_hash,
            .latest_key_timestamp_ns = self.latest_key_timestamp_ns,
            .conductor_epoch = self.conductor_epoch,
            .active_conductor = self.active_conductor,
            .circulating_supply = self.circulating_supply,
            .total_burned = self.total_burned,
            .state_slot_idx = self.state_slot_idx,
            .current_smt_root_idx = self.current_smt_root_idx,
            .smt_epoch = self.smt_slab.current_epoch,
            .key_history = self.key_history,
            .key_history_len = self.key_history_len,
            .body = BlockBody.from(body),
            .valid = true,
        };
        const snap = &self.tip_snapshot;
        snap.touched_addrs[0] = next_proposer_addr;
        snap.touched_len = 1;
        for (body) |*tx| {
            snap.touched_addrs[snap.touched_len] = types.computeAddress(tx.sender_pubkey);
            snap.touched_addrs[snap.touched_len + 1] = tx.receiver;
            snap.touched_len += 2;
        }
        for (snap.touched_addrs[0..snap.touched_len], 0..) |addr, i| snap.touched_prev[i] = self.accounts.get(addr);
    }

    pub fn rollbackTip(self: *ConsensusEngine) !void {
        if (!self.tip_snapshot.valid) return error.NoValidSnapshot;

        const snap = self.tip_snapshot;
        const rolled_back_height = self.current_height;

        self.current_height = snap.epoch_height;
        self.latest_block_hash = snap.latest_block_hash;
        self.latest_key_hash = snap.latest_key_hash;
        self.latest_key_timestamp_ns = snap.latest_key_timestamp_ns;
        self.conductor_epoch = snap.conductor_epoch;
        self.active_conductor = snap.active_conductor;
        self.circulating_supply = snap.circulating_supply;
        self.total_burned = snap.total_burned;
        self.current_smt_root_idx = snap.current_smt_root_idx;
        self.smt_slab.current_epoch = snap.smt_epoch;
        self.key_history = snap.key_history;
        self.key_history_len = snap.key_history_len;

        // Restore active state slot and atomic pointer
        self.state_slot_idx = snap.state_slot_idx;
        @atomicStore(*const SovereignState, &self.active_state, &self.state_bank[snap.state_slot_idx], .release);

        // Restore every account the block touched (all captured before any change) and its BFS file
        for (0..snap.touched_len) |i| {
            const addr = snap.touched_addrs[i];
            if (snap.touched_prev[i]) |prev_acct| {
                try self.accounts.put(addr, prev_acct);
                try self.syncAccountToBfs(prev_acct);
            } else {
                _ = self.accounts.remove(addr);
                const hex_addr = std.fmt.bytesToHex(addr, .lower);
                self.bfs.unlinkFile("/kos/state", &hex_addr) catch {};
            }
        }
        // The rolled-back block's transactions are pending again
        for (snap.body.slice()) |tx| self.mempool.pushUnique(tx) catch {};

        // Clean up BFS ledger file for the rolled back block
        var block_name_buf: [32]u8 = undefined;
        const block_name = std.fmt.bufPrint(&block_name_buf, "block_{d}", .{rolled_back_height}) catch "";
        if (block_name.len > 0) {
            self.bfs.unlinkFile("/kos/ledger", block_name) catch {};
        }

        // Invalidate rolled-back block in key-block cache and the durable log (a tie-break
        // winner overwrites it; if its apply fails, replay must not resurrect the loser)
        self.key_block_cache[rolled_back_height % KEY_BLOCK_CACHE_CAP].epoch_height = 0;
        if (self.key_block_log) |log| log.erase(log.ctx, rolled_back_height);

        self.dirty_accounts.clearRetainingCapacity();
        self.tip_snapshot.valid = false;
    }

    pub fn getKeyBlockByEpoch(self: *const ConsensusEngine, epoch: u64) ?wire_mod.KaosKeyBlockPacket {
        if (epoch == 0 or epoch > self.current_height) return null;
        if (self.current_height > KEY_BLOCK_CACHE_CAP and epoch <= self.current_height - KEY_BLOCK_CACHE_CAP) return null;
        const pkt = self.key_block_cache[epoch % KEY_BLOCK_CACHE_CAP];
        if (pkt.epoch_height == epoch) return pkt;
        return null;
    }

    pub fn prevalidateCompetingKeyBlock(self: *const ConsensusEngine, header: *const types.KeyBlockHeader, body: []const types.Transaction) !void {
        if (!self.tip_snapshot.valid) return error.NoValidSnapshot;
        if (body.len != header.tx_count or body.len > types.MAX_BLOCK_TXS) return error.BlockBodyMismatch;
        if (!std.mem.eql(u8, &types.computeTxRoot(body), &header.tx_root)) return error.BlockBodyMismatch;
        const snap = &self.tip_snapshot;
        if (header.chain_id != self.chain_id) return error.InvalidChainId;
        if (header.epoch_height != self.current_height) return error.KeyBlockNotNextEpoch;
        if (!std.mem.eql(u8, &header.previous_key_hash, &snap.latest_key_hash)) return error.KeyBlockNotOnTip;

        const expected_seed = deriveAttractorSeed(snap.latest_key_hash, header.epoch_height);
        if (!std.mem.eql(u8, &header.attractor_seed, &expected_seed)) return error.InvalidAttractorSeed;

        const hist = snap.key_history[0..snap.key_history_len];
        if (header.timestamp_ns <= medianTimePast(hist)) return error.KeyBlockTimestampBeforeMedian;
        if (self.wall_clock_ns) |clock| {
            const now_ns = clock();
            if (now_ns > 0 and header.timestamp_ns > now_ns + MAX_KEY_BLOCK_FUTURE_DRIFT_NS) {
                return error.KeyBlockTimestampTooFarAhead;
            }
        }

        const target = if (hist.len < KEY_HISTORY_LEN) self.por_target_difficulty else retargetFromWindow(hist, powLimitFor(self.por_target_difficulty));
        if (!attractor_mod.verifyProofOfResonance(
            header.attractor_seed,
            header.nonce,
            header.por_resonance_hash,
            header.proposer_pubkey,
            header.timestamp_ns,
            header.tx_root,
            target,
        )) {
            return error.InvalidProofOfResonance;
        }
    }

    pub fn handleKeyBlockIngress(self: *ConsensusEngine, header: *const types.KeyBlockHeader) BlockIngressDecision {
        return self.handleKeyBlockIngressWithBody(header, &.{});
    }

    pub fn handleKeyBlockIngressWithBody(self: *ConsensusEngine, header: *const types.KeyBlockHeader, body: []const types.Transaction) BlockIngressDecision {
        if (header.chain_id != self.chain_id) return .RejectedInvalid;

        // Case 1: Next epoch block extending current tip
        if (header.epoch_height == self.current_height + 1 and std.mem.eql(u8, &header.previous_key_hash, &self.latest_key_hash)) {
            self.applyKeyBlockWithBody(header, body) catch return .RejectedInvalid;
            return .Applied;
        }

        // Case 2: Competing block at SAME height (split epoch / race condition)
        if (header.epoch_height == self.current_height and self.tip_snapshot.valid and std.mem.eql(u8, &header.previous_key_hash, &self.tip_snapshot.latest_key_hash)) {
            const incoming_hash = header.computeHash();
            const local_hash = self.latest_key_hash;

            // Deterministic tie-break: strictly lower numerical hash wins
            if (std.mem.order(u8, &incoming_hash, &local_hash) == .lt) {
                // Prevalidate incoming block against parent snapshot before rolling back!
                self.prevalidateCompetingKeyBlock(header, body) catch return .RejectedInvalid;

                // Incoming block is strictly better: rollback local block and apply incoming.
                // If its body turns out invalid, restore the local block.
                const local_pkt = self.getKeyBlockByEpoch(self.current_height) orelse return .RejectedInvalid;
                const local_header = local_pkt.toHeader();
                const local_body = BlockBody.from(self.getKeyBlockBodyByEpoch(self.current_height));
                self.rollbackTip() catch return .RejectedInvalid;
                self.applyKeyBlockWithBody(header, body) catch {
                    self.applyKeyBlockWithBody(&local_header, local_body.slice()) catch {};
                    return .RejectedInvalid;
                };
                return .TieBreakWon;
            } else {
                // Local block is better or equal: retain local block
                return .TieBreakLost;
            }
        }

        return .IgnoredStale;
    }

    /// Verifies and applies a 150ms streamed Micro-Block from the active Conductor
    pub fn applyMicroBlock(self: *ConsensusEngine, header: *const types.MicroBlockHeader) !void {
        if (header.chain_id != self.chain_id) return error.InvalidChainId;
        if (header.epoch_height != self.conductor_epoch) return error.StaleConductorEpoch;
        const conductor = self.active_conductor orelse return error.NoActiveConductor;

        if (!header.verifyConductorSignature(conductor)) {
            return error.InvalidConductorSignature;
        }

        self.current_micro_step = header.micro_step;
        self.latest_micro_hash = header.computeDigest();
    }

    /// Searches for a valid Proof-of-Resonance nonce on the calling core
    pub fn mineKeyBlock(
        self: *const ConsensusEngine,
        miner_pubkey: [32]u8,
        start_nonce: u64,
        max_attempts: u64,
    ) ?types.KeyBlockHeader {
        const work = self.currentWork();
        const timestamp_ns = self.nextKeyBlockTimestamp();
        var nonce = start_nonce;
        var attempts: u64 = 0;
        while (attempts < max_attempts) : ({
            attempts += 1;
            nonce +%= 1;
        }) {
            if (evaluatePorNonce(&work, miner_pubkey, timestamp_ns, [_]u8{0} ** 32, nonce)) |resonance_hash| {
                return buildKeyBlock(&work, miner_pubkey, timestamp_ns, nonce, resonance_hash);
            }
        }
        return null;
    }
};
