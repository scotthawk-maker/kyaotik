const std = @import("std");

pub const DEFAULT_CHAIN_ID: u64 = 0x4B414F530001; // 'KYAOTIK\x01'
pub const Address = [20]u8;
pub const Hash = [32]u8;
pub const Signature = [64]u8;

// Atomic Currency Denomination: 1 KOS = 10^9 Eddies (Tiny Chaos)
pub const EDDIES_PER_KOS: u64 = 1_000_000_000;
pub const MILLI_KOS: u64 = 1_000_000;
pub const MICRO_KOS: u64 = 1_000;

// Monetary Policy & Scarcity Invariants:
pub const MAX_SUPPLY_EDDIES: u64 = 21_000_000 * EDDIES_PER_KOS; // 21,000,000.000000000 KOS
pub const GENESIS_SUPPLY_EDDIES: u64 = 1_050_000 * EDDIES_PER_KOS; // 5% Initial Swarm Liquidity & Bounties
pub const BASE_FEE_EDDIES: u64 = 1_000; // 1 micro-KOS (1,000 Eddies) permanently burned per tx
pub const INODE_STORAGE_BOND: u64 = 10_000; // 10 micro-KOS storage bond per account inode
pub const HALVING_INTERVAL_EPOCHS: u64 = 52_560_000; // ~91.25 Days of 150ms Strange Attractor epochs
pub const INITIAL_EPOCH_REWARD: u64 = 100_000_000; // 0.10 KOS (100,000,000 Eddies) per epoch

/// Computes the exact deterministic block reward for a given epoch height.
/// Halves every 52,560,000 epochs until the 21M hard cap is reached, then drops strictly to 0.
pub fn computeEpochReward(height: u64, current_supply: u64) u64 {
    if (current_supply >= MAX_SUPPLY_EDDIES) return 0;
    const era = height / HALVING_INTERVAL_EPOCHS;
    if (era >= 64) return 0;
    const reward = INITIAL_EPOCH_REWARD >> @intCast(era);
    if (current_supply + reward > MAX_SUPPLY_EDDIES) {
        return MAX_SUPPLY_EDDIES - current_supply;
    }
    return reward;
}

pub fn getMonotonicTimeNs() i128 {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) {
        var pc: std.os.windows.LARGE_INTEGER = undefined;
        var freq: std.os.windows.LARGE_INTEGER = undefined;
        _ = std.os.windows.ntdll.RtlQueryPerformanceCounter(&pc);
        _ = std.os.windows.ntdll.RtlQueryPerformanceFrequency(&freq);
        if (freq == 0) return 0;
        return @divTrunc(@as(i128, pc) * 1_000_000_000, @as(i128, freq));
    } else if (builtin.os.tag == .freestanding or builtin.os.tag == .uefi) {
        return 0;
    } else {
        var ts: std.posix.timespec = undefined;
        _ = std.posix.system.clock_gettime(.MONOTONIC, &ts);
        return @as(i128, ts.sec) * 1_000_000_000 + ts.nsec;
    }
}

pub const Transaction = struct {
    chain_id: u64,
    tx_id: Hash,
    sender_pubkey: [32]u8,
    receiver: Address,
    amount: u64,
    priority_fee: u64,
    nonce: u64,
    signature: Signature,

    pub fn computeDigest(self: *const Transaction) Hash {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KOS_TX_V1\x00\x00\x00\x00\x00\x00\x00");
        var buf: [8]u8 = undefined;

        std.mem.writeInt(u64, &buf, self.chain_id, .little);
        hasher.update(&buf);
        hasher.update(&self.sender_pubkey);
        hasher.update(&self.receiver);

        std.mem.writeInt(u64, &buf, self.amount, .little);
        hasher.update(&buf);
        std.mem.writeInt(u64, &buf, self.priority_fee, .little);
        hasher.update(&buf);
        std.mem.writeInt(u64, &buf, self.nonce, .little);
        hasher.update(&buf);

        var digest: Hash = undefined;
        hasher.final(&digest);
        return digest;
    }

    pub fn computeKaawpDigest(self: *const Transaction, flags: u16) Hash {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KAAWP_V1\x00\x00\x00\x00\x00\x00\x00\x00");

        var buf4: [4]u8 = undefined;
        var buf2: [2]u8 = undefined;
        var buf8: [8]u8 = undefined;

        std.mem.writeInt(u32, &buf4, 0x4B414F53, .little); // MAGIC_KAOS
        hasher.update(&buf4);

        const hdr = [2]u8{ 1, 1 }; // version=1, opcode=1 (TX_SUBMIT)
        hasher.update(&hdr);

        std.mem.writeInt(u16, &buf2, flags, .little);
        hasher.update(&buf2);

        std.mem.writeInt(u64, &buf8, self.chain_id, .little);
        hasher.update(&buf8);

        std.mem.writeInt(u64, &buf8, self.nonce, .little);
        hasher.update(&buf8);

        hasher.update(&self.sender_pubkey);
        hasher.update(&self.receiver);

        std.mem.writeInt(u64, &buf8, self.amount, .little);
        hasher.update(&buf8);

        std.mem.writeInt(u64, &buf8, self.priority_fee, .little);
        hasher.update(&buf8);

        var digest: Hash = undefined;
        hasher.final(&digest);
        return digest;
    }

    /// Fixed wire / disk encoding (180 bytes), used for block bodies and KTX1 gossip.
    pub fn encodeWire(self: *const Transaction) [TX_WIRE_SIZE]u8 {
        var out: [TX_WIRE_SIZE]u8 = undefined;
        std.mem.writeInt(u64, out[0..8], self.chain_id, .little);
        @memcpy(out[8..40], &self.tx_id);
        @memcpy(out[40..72], &self.sender_pubkey);
        @memcpy(out[72..92], &self.receiver);
        std.mem.writeInt(u64, out[92..100], self.amount, .little);
        std.mem.writeInt(u64, out[100..108], self.priority_fee, .little);
        std.mem.writeInt(u64, out[108..116], self.nonce, .little);
        @memcpy(out[116..180], &self.signature);
        return out;
    }

    pub fn decodeWire(b: *const [TX_WIRE_SIZE]u8) Transaction {
        return .{
            .chain_id = std.mem.readInt(u64, b[0..8], .little),
            .tx_id = b[8..40].*,
            .sender_pubkey = b[40..72].*,
            .receiver = b[72..92].*,
            .amount = std.mem.readInt(u64, b[92..100], .little),
            .priority_fee = std.mem.readInt(u64, b[100..108], .little),
            .nonce = std.mem.readInt(u64, b[108..116], .little),
            .signature = b[116..180].*,
        };
    }

    pub fn verifySignature(self: *const Transaction) bool {
        const ed = std.crypto.sign.Ed25519;
        const pk = ed.PublicKey.fromBytes(self.sender_pubkey) catch return false;
        const sig = ed.Signature.fromBytes(self.signature);

        // 1. Authenticate against standard KOS_TX_V1 format
        const standard_digest = self.computeDigest();
        if (std.mem.eql(u8, &self.tx_id, &standard_digest)) {
            sig.verifyStrict(&standard_digest, pk) catch return false;
            return true;
        }

        // 2. Authenticate against KAAWP v1 Direct (flags = 0)
        const kaawp_direct = self.computeKaawpDigest(0);
        if (std.mem.eql(u8, &self.tx_id, &kaawp_direct)) {
            sig.verifyStrict(&kaawp_direct, pk) catch return false;
            return true;
        }

        // 3. Authenticate against KAAWP v1 Session Signed (flags = 0x0001)
        const kaawp_session = self.computeKaawpDigest(0x0001);
        if (std.mem.eql(u8, &self.tx_id, &kaawp_session)) {
            sig.verifyStrict(&kaawp_session, pk) catch return false;
            return true;
        }

        return false;
    }
};

pub fn computeAddress(pubkey: [32]u8) Address {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(&pubkey, &digest, .{});
    var addr: Address = undefined;
    @memcpy(&addr, digest[0..20]);
    return addr;
}

pub const BlockHeader = struct {
    chain_id: u64,
    epoch_height: u64,
    previous_block_hash: Hash,
    state_root: Hash,
    vrf_beacon: Hash,
    tx_count: u32,
    timestamp_ns: i128,

    pub fn computeHash(self: *const BlockHeader) Hash {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KOS_BLOCK_V1\x00\x00\x00\x00");
        var buf8: [8]u8 = undefined;
        var buf4: [4]u8 = undefined;

        std.mem.writeInt(u64, &buf8, self.chain_id, .little);
        hasher.update(&buf8);
        std.mem.writeInt(u64, &buf8, self.epoch_height, .little);
        hasher.update(&buf8);
        hasher.update(&self.previous_block_hash);
        hasher.update(&self.state_root);
        hasher.update(&self.vrf_beacon);

        std.mem.writeInt(u32, &buf4, self.tx_count, .little);
        hasher.update(&buf4);

        var buf16: [16]u8 = undefined;
        std.mem.writeInt(u128, &buf16, @as(u128, @bitCast(self.timestamp_ns)), .little);
        hasher.update(&buf16);

        var out: Hash = undefined;
        hasher.final(&out);
        return out;
    }
};

pub const TX_WIRE_SIZE: usize = 180;
/// Transactions a key-block may carry: header + 6 x 180 B fits one 1,472-byte UDP payload.
pub const MAX_BLOCK_TXS: usize = 6;

/// Commitment to a block body: SHA256("KAOS_TX_ROOT_V1" || count u32 LE || SHA256(wire_i)...).
/// An empty body commits to the all-zero root. Each leaf hashes the full 180-byte encoding,
/// so the signature and tx_id are committed too.
pub fn computeTxRoot(txs: []const Transaction) Hash {
    if (txs.len == 0) return [_]u8{0} ** 32;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update("KAOS_TX_ROOT_V1");
    var count_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &count_buf, @intCast(txs.len), .little);
    hasher.update(&count_buf);
    for (txs) |*tx| {
        var leaf: Hash = undefined;
        std.crypto.hash.sha2.Sha256.hash(&tx.encodeWire(), &leaf, .{});
        hasher.update(&leaf);
    }
    var out: Hash = undefined;
    hasher.final(&out);
    return out;
}

pub const KeyBlockHeader = struct {
    chain_id: u64,
    epoch_height: u64,
    previous_key_hash: Hash,
    proposer_pubkey: [32]u8, // Miner public key that discovered the resonance solution
    attractor_seed: Hash,
    nonce: u64,
    por_resonance_hash: Hash, // Orbital terminal vector hash in Q16.16
    timestamp_ns: i128,
    /// Body commitment (computeTxRoot) and size; zero for an empty body.
    tx_root: Hash = [_]u8{0} ** 32,
    tx_count: u32 = 0,

    pub fn computeHash(self: *const KeyBlockHeader) Hash {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KOS_KEY_V1\x00\x00\x00\x00\x00\x00");
        var buf8: [8]u8 = undefined;
        std.mem.writeInt(u64, &buf8, self.chain_id, .little);
        hasher.update(&buf8);
        std.mem.writeInt(u64, &buf8, self.epoch_height, .little);
        hasher.update(&buf8);
        hasher.update(&self.previous_key_hash);
        hasher.update(&self.proposer_pubkey);
        hasher.update(&self.attractor_seed);
        std.mem.writeInt(u64, &buf8, self.nonce, .little);
        hasher.update(&buf8);
        hasher.update(&self.por_resonance_hash);
        var buf16: [16]u8 = undefined;
        std.mem.writeInt(u128, &buf16, @as(u128, @bitCast(self.timestamp_ns)), .little);
        hasher.update(&buf16);
        hasher.update(&self.tx_root);
        var buf4: [4]u8 = undefined;
        std.mem.writeInt(u32, &buf4, self.tx_count, .little);
        hasher.update(&buf4);
        var out: Hash = undefined;
        hasher.final(&out);
        return out;
    }
};

pub const MicroBlockHeader = struct {
    chain_id: u64,
    epoch_height: u64,
    micro_step: u32, // 0..65 within the 10-second epoch (~150ms per micro step)
    previous_micro_hash: Hash,
    state_root: Hash,
    tx_count: u32,
    timestamp_ns: i128,
    conductor_sig: Signature, // Signed by active Attractor Conductor

    pub fn computeDigest(self: *const MicroBlockHeader) Hash {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KOS_MICRO_V1\x00\x00\x00\x00");
        var buf8: [8]u8 = undefined;
        var buf4: [4]u8 = undefined;
        std.mem.writeInt(u64, &buf8, self.chain_id, .little);
        hasher.update(&buf8);
        std.mem.writeInt(u64, &buf8, self.epoch_height, .little);
        hasher.update(&buf8);
        std.mem.writeInt(u32, &buf4, self.micro_step, .little);
        hasher.update(&buf4);
        hasher.update(&self.previous_micro_hash);
        hasher.update(&self.state_root);
        std.mem.writeInt(u32, &buf4, self.tx_count, .little);
        hasher.update(&buf4);
        var buf16: [16]u8 = undefined;
        std.mem.writeInt(u128, &buf16, @as(u128, @bitCast(self.timestamp_ns)), .little);
        hasher.update(&buf16);
        var out: Hash = undefined;
        hasher.final(&out);
        return out;
    }

    pub fn verifyConductorSignature(self: *const MicroBlockHeader, conductor_pubkey: [32]u8) bool {
        const ed = std.crypto.sign.Ed25519;
        const pk = ed.PublicKey.fromBytes(conductor_pubkey) catch return false;
        const sig = ed.Signature.fromBytes(self.conductor_sig);
        const digest = self.computeDigest();
        sig.verifyStrict(&digest, pk) catch return false;
        return true;
    }
};
