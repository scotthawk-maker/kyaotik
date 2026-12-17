const std = @import("std");
const types = @import("../chain/types.zig");
const engine_mod = @import("../chain/engine.zig");
const session_mod = @import("../wallet/session.zig");
const Ed25519 = std.crypto.sign.Ed25519;

pub const MAGIC_KAOS: u32 = 0x4B414F53; // 'KYAOTIK' in ASCII
pub const VERSION_1: u8 = 1;

pub const OPCODE_TX_SUBMIT: u8 = 1;
pub const OPCODE_POLICY_REGISTER: u8 = 2;
pub const OPCODE_STATE_QUERY: u8 = 3;
pub const OPCODE_QUERY_RESP: u8 = 4;

pub const FLAG_SESSION_KEY: u16 = 0x0001; // Bit 0: Signed by ephemeral session key
pub const MIN_PRIORITY_FEE: u64 = 1_000; // 1,000 Eddies minimum hurdle
pub const PACKET_SIZE: usize = 156;

/// Canonical KAAWP v1 Fixed-Size Binary Packet (156 Bytes).
/// Packed extern struct with align(1) for zero-copy NIC copy-on-ingress.
pub const KaawpPacket = extern struct {
    magic: u32 align(1) = MAGIC_KAOS,
    version: u8 align(1) = VERSION_1,
    opcode: u8 align(1) = OPCODE_TX_SUBMIT,
    flags: u16 align(1) = 0,
    chain_id: u64 align(1) = types.DEFAULT_CHAIN_ID,
    nonce: u64 align(1) = 0,
    sender_pubkey: [32]u8 align(1),
    receiver: [20]u8 align(1),
    amount: u64 align(1),
    priority_fee: u64 align(1),
    signature: [64]u8 align(1),

    comptime {
        if (@sizeOf(KaawpPacket) != PACKET_SIZE) {
            @compileError("KaawpPacket must be exactly 156 bytes");
        }
    }

    /// Computes deterministic SHA-256 digest over the first 92 bytes (everything preceding signature)
    pub fn computeDigest(self: *const KaawpPacket) types.Hash {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KAAWP_V1\x00\x00\x00\x00\x00\x00\x00\x00");
        hasher.update(std.mem.asBytes(self)[0..92]);
        var out: types.Hash = undefined;
        hasher.final(&out);
        return out;
    }

    /// Signs the packet in-place using the given Ed25519 keypair
    pub fn sign(self: *KaawpPacket, keypair: Ed25519.KeyPair) !void {
        const digest = self.computeDigest();
        const sig = try keypair.sign(&digest, null);
        self.signature = sig.toBytes();
    }

    /// Verifies cryptographic signature strictly using sender_pubkey
    pub fn verifySignature(self: *const KaawpPacket) bool {
        const digest = self.computeDigest();
        const pk = Ed25519.PublicKey.fromBytes(self.sender_pubkey) catch return false;
        const sig = Ed25519.Signature.fromBytes(self.signature);
        sig.verifyStrict(&digest, pk) catch return false;
        return true;
    }

    /// Converts a validated KAAWP v1 packet into a sovereign Transaction ready for mempool insertion
    pub fn toTransaction(self: *const KaawpPacket) types.Transaction {
        return types.Transaction{
            .chain_id = self.chain_id,
            .tx_id = self.computeDigest(),
            .sender_pubkey = self.sender_pubkey,
            .receiver = self.receiver,
            .amount = self.amount,
            .priority_fee = self.priority_fee,
            .nonce = self.nonce,
            .signature = self.signature,
        };
    }
};

/// 1:1 Bounded Query Response Datagram (<= 156 Bytes) to eliminate UDP amplification
pub const KaawpQueryResponse = extern struct {
    magic: u32 align(1) = MAGIC_KAOS,
    version: u8 align(1) = VERSION_1,
    opcode: u8 align(1) = OPCODE_QUERY_RESP,
    reserved: u16 align(1) = 0,
    epoch_height: u64 align(1),
    account_address: [20]u8 align(1),
    balance_eddies: u128 align(1),
    nonce: u64 align(1),
    state_root: [32]u8 align(1),
    latest_block_hash: [32]u8 align(1),
    padding: [32]u8 align(1) = [_]u8{0} ** 32,

    comptime {
        if (@sizeOf(KaawpQueryResponse) != PACKET_SIZE) {
            @compileError("KaawpQueryResponse must be exactly 156 bytes");
        }
    }
};

/// Result of 3-Tier Anti-DoS Ingress Pipeline
pub const IngressVerdict = enum {
    Valid,
    DropStateless, // Failed Tier 1: Magic, Version, ChainID, or Priority Fee hurdle
    DropPreflight, // Failed Tier 2: Account balance or nonce invalid in BFS/Engine
    DropCrypto, // Failed Tier 3: Cryptographic signature mismatch
};

/// Three-Tier Anti-DoS Ingress Filter
pub const IngressFilter = struct {
    expected_chain_id: u64 = types.DEFAULT_CHAIN_ID,
    min_fee: u64 = MIN_PRIORITY_FEE,

    /// TIER 1: Stateless Line-Rate Filter (< 10 CPU cycles)
    pub fn verifyStateless(self: *const IngressFilter, packet: *const KaawpPacket) bool {
        if (packet.magic != MAGIC_KAOS) return false;
        if (packet.version != VERSION_1) return false;
        if (packet.chain_id != self.expected_chain_id) return false;
        if (packet.priority_fee < self.min_fee) return false;
        return true;
    }

    /// TIER 2: State Pre-Flight Check (< 50 CPU cycles)
    pub fn verifyPreflight(
        self: *const IngressFilter,
        packet: *const KaawpPacket,
        engine: *const engine_mod.ConsensusEngine,
    ) bool {
        _ = self;
        const is_session = (packet.flags & FLAG_SESSION_KEY) != 0;
        const debit_addr: types.Address = if (is_session) blk: {
            const tracker = engine.getSessionTracker(packet.sender_pubkey) orelse return false;
            // Check session expiration & per-tx limit (including fee)
            if (engine.current_height > tracker.policy.expires_at_epoch) return false;
            const total_spend_res = @addWithOverflow(packet.amount, packet.priority_fee);
            if (total_spend_res[1] != 0) return false;
            if (total_spend_res[0] > tracker.policy.max_amount_per_tx) return false;
            // Check allowed receiver if whitelist is active
            if (!tracker.policy.isWildcardReceiver()) {
                if (!std.mem.eql(u8, &packet.receiver, &tracker.policy.allowed_receiver)) {
                    return false;
                }
            }
            break :blk tracker.policy.master_address;
        } else types.computeAddress(packet.sender_pubkey);

        const acct = engine.accounts.get(debit_addr) orelse return false;
        const needed = @as(u128, packet.amount) + @as(u128, packet.priority_fee);
        if (acct.balance_kos < needed) return false;

        // Nonce check: reject stale nonces
        if (packet.nonce < acct.nonce) return false;

        return true;
    }

    /// TIER 3: Cryptographic Verification (~50,000 CPU cycles)
    pub fn verifyCrypto(self: *const IngressFilter, packet: *const KaawpPacket) bool {
        _ = self;
        return packet.verifySignature();
    }

    /// Complete 3-Tier Pipeline Execution
    pub fn processIngress(
        self: *const IngressFilter,
        packet: *const KaawpPacket,
        engine: *const engine_mod.ConsensusEngine,
    ) IngressVerdict {
        if (!self.verifyStateless(packet)) return .DropStateless;
        if (!self.verifyPreflight(packet, engine)) return .DropPreflight;
        if (!self.verifyCrypto(packet)) return .DropCrypto;
        return .Valid;
    }

    /// Policy Ingress TIER 1: Stateless Line-Rate Filter (< 10 CPU cycles)
    pub fn verifyPolicyStateless(self: *const IngressFilter, packet: *const KaawpPolicyPacket) bool {
        if (packet.magic != MAGIC_KAOS) return false;
        if (packet.version != VERSION_1) return false;
        if (packet.opcode != OPCODE_POLICY_REGISTER) return false;
        if (packet.chain_id != self.expected_chain_id) return false;
        if (packet.max_hops == 0 or packet.hop_count >= packet.max_hops) return false;
        return true;
    }

    /// Policy Ingress TIER 2: State Pre-Flight Check (< 50 CPU cycles)
    pub fn verifyPolicyPreflight(
        self: *const IngressFilter,
        packet: *const KaawpPolicyPacket,
        engine: *const engine_mod.ConsensusEngine,
    ) bool {
        _ = self;
        const acct = engine.accounts.get(packet.master_address) orelse return false;
        if (packet.nonce < acct.nonce) return false;

        // Anti-DoS Preflight: Deduplication check (< 50 cycles, before Tier 3 Ed25519)
        if (engine.session_trackers.contains(packet.session_pubkey)) return false;
        for (engine.policy_mempool.items) |p| {
            if (std.mem.eql(u8, &p.session_pubkey, &packet.session_pubkey)) return false;
        }

        return true;
    }

    /// Policy Ingress TIER 3: Cryptographic Master Signature Verification
    pub fn verifyPolicyCrypto(self: *const IngressFilter, packet: *const KaawpPolicyPacket) bool {
        _ = self;
        return packet.verifyMasterSignature();
    }

    /// Complete 3-Tier Pipeline Execution for Policy Registration
    pub fn processPolicyIngress(
        self: *const IngressFilter,
        packet: *const KaawpPolicyPacket,
        engine: *const engine_mod.ConsensusEngine,
    ) IngressVerdict {
        if (!self.verifyPolicyStateless(packet)) return .DropStateless;
        if (!self.verifyPolicyPreflight(packet, engine)) return .DropPreflight;
        if (!self.verifyPolicyCrypto(packet)) return .DropCrypto;
        return .Valid;
    }
};

pub const POLICY_PACKET_SIZE: usize = 216;
pub const DEFAULT_MAX_HOPS: u8 = 8;

/// Canonical KAAWP v1 Fixed-Size Policy Registration Binary Packet (216 Bytes).
/// Transmits an on-chain, cryptographically signed SessionPolicy from a master wallet.
pub const KaawpPolicyPacket = extern struct {
    magic: u32 align(1) = MAGIC_KAOS,
    version: u8 align(1) = VERSION_1,
    opcode: u8 align(1) = OPCODE_POLICY_REGISTER,
    hop_count: u8 align(1) = 0,
    max_hops: u8 align(1) = DEFAULT_MAX_HOPS,
    chain_id: u64 align(1) = types.DEFAULT_CHAIN_ID,
    nonce: u64 align(1) = 0,
    master_address: [20]u8 align(1),
    master_pubkey: [32]u8 align(1),
    session_pubkey: [32]u8 align(1),
    max_amount_per_tx: u64 align(1),
    max_hourly_spend: u64 align(1),
    expires_at_epoch: u64 align(1),
    allowed_receiver: [20]u8 align(1),
    master_signature: [64]u8 align(1),

    comptime {
        if (@sizeOf(KaawpPolicyPacket) != POLICY_PACKET_SIZE) {
            @compileError("KaawpPolicyPacket must be exactly 216 bytes");
        }
    }

    pub fn toPolicy(self: *const KaawpPolicyPacket) session_mod.SessionPolicy {
        return session_mod.SessionPolicy{
            .master_address = self.master_address,
            .master_pubkey = self.master_pubkey,
            .session_pubkey = self.session_pubkey,
            .max_amount_per_tx = self.max_amount_per_tx,
            .max_hourly_spend = self.max_hourly_spend,
            .expires_at_epoch = self.expires_at_epoch,
            .allowed_receiver = self.allowed_receiver,
            .master_signature = self.master_signature,
        };
    }

    pub fn fromPolicy(policy: session_mod.SessionPolicy, chain_id: u64, nonce: u64) KaawpPolicyPacket {
        return KaawpPolicyPacket{
            .magic = MAGIC_KAOS,
            .version = VERSION_1,
            .opcode = OPCODE_POLICY_REGISTER,
            .hop_count = 0,
            .max_hops = DEFAULT_MAX_HOPS,
            .chain_id = chain_id,
            .nonce = nonce,
            .master_address = policy.master_address,
            .master_pubkey = policy.master_pubkey,
            .session_pubkey = policy.session_pubkey,
            .max_amount_per_tx = policy.max_amount_per_tx,
            .max_hourly_spend = policy.max_hourly_spend,
            .expires_at_epoch = policy.expires_at_epoch,
            .allowed_receiver = policy.allowed_receiver,
            .master_signature = policy.master_signature,
        };
    }

    pub fn verifyMasterSignature(self: *const KaawpPolicyPacket) bool {
        const policy = self.toPolicy();
        return policy.verifyMasterSignature();
    }
};

/// Static Zero-Allocation Network Ingress Buffer (Copy-on-Ingress)
pub const NetworkIngressBuffer = struct {
    pub const CAPACITY: usize = 1024; // 1024 * 156B = ~160KB pinned ring memory

    slots: [CAPACITY]KaawpPacket = undefined,
    head: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    tail: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),

    /// Atomically snapshots packet from NIC/UDP socket onto private kernel memory (3ns Copy-on-Ingress)
    pub fn pushFromNic(self: *NetworkIngressBuffer, raw_bytes: *const [PACKET_SIZE]u8) bool {
        const t = self.tail.load(.monotonic);
        const h = self.head.load(.acquire);

        if (t -% h >= CAPACITY) {
            return false; // Queue saturated: drop packet statelessly without stalling kernel
        }

        const slot_idx = t & (CAPACITY - 1);
        @memcpy(std.mem.asBytes(&self.slots[slot_idx]), raw_bytes);
        self.tail.store(t +% 1, .release);
        return true;
    }

    /// Dequeues next safe, stack-isolated packet for verification and processing
    pub fn pop(self: *NetworkIngressBuffer) ?KaawpPacket {
        const h = self.head.load(.monotonic);
        const t = self.tail.load(.acquire);

        if (h == t) return null;

        const slot_idx = h & (CAPACITY - 1);
        const pkt = self.slots[slot_idx];
        self.head.store(h +% 1, .release);
        return pkt;
    }

    pub fn count(self: *const NetworkIngressBuffer) usize {
        const h = self.head.load(.monotonic);
        const t = self.tail.load(.acquire);
        return t -% h;
    }
};

pub const MAGIC_KEY_BLOCK: u32 = 0x4B4B4559; // 'KKEY'
pub const MAGIC_MICRO_BLOCK: u32 = 0x4B4D4943; // 'KMIC'
pub const DUAL_CADENCE_PACKET_SIZE: usize = 216;
pub const MAGIC_GET_WORK: u32 = 0x4B47574B; // 'KGWK': miner asks for the current work
pub const MAGIC_WORK: u32 = 0x4B57524B; // 'KWRK': daemon's reply
pub const MAGIC_SYNC_REQ: u32 = 0x4B53594E; // 'KSYN': node asks for missing block range
pub const MAGIC_SYNC_RESP: u32 = 0x4B535253; // 'KSRS': sync response header
pub const MAGIC_TX: u32 = 0x3158544B; // 'KTX1': a signed transaction for peers' mempools

/// KTX1: one signed transaction (Transaction.encodeWire) padded to the fleet packet size.
pub const KaosTxPacket = extern struct {
    magic: u32 align(1) = MAGIC_TX,
    version: u8 align(1) = VERSION_1,
    reserved: [3]u8 align(1) = [_]u8{0} ** 3,
    tx: [types.TX_WIRE_SIZE]u8 align(1),
    padding: [28]u8 align(1) = [_]u8{0} ** 28,

    comptime {
        if (@sizeOf(KaosTxPacket) != DUAL_CADENCE_PACKET_SIZE) {
            @compileError("KaosTxPacket must be exactly 216 bytes");
        }
    }
};

/// Mining work for the next key-block, sent in reply to a 216-byte MAGIC_GET_WORK frame. The
/// reply is no larger than the request, so the exchange cannot amplify spoofed traffic.
pub const KaosWorkPacket = extern struct {
    magic: u32 align(1) = MAGIC_WORK,
    version: u8 align(1) = VERSION_1,
    reserved: [3]u8 align(1) = [_]u8{0} ** 3,
    chain_id: u64 align(1),
    epoch_height: u64 align(1),
    previous_key_hash: [32]u8 align(1),
    attractor_seed: [32]u8 align(1),
    target_difficulty: [32]u8 align(1),
    padding: [96]u8 align(1) = [_]u8{0} ** 96,

    comptime {
        if (@sizeOf(KaosWorkPacket) != DUAL_CADENCE_PACKET_SIZE) {
            @compileError("KaosWorkPacket must be exactly 216 bytes");
        }
    }
};

pub const KaosKeyBlockPacket = extern struct {
    magic: u32 align(1) = MAGIC_KEY_BLOCK,
    version: u8 align(1) = VERSION_1,
    reserved: [3]u8 align(1) = [_]u8{0} ** 3,
    chain_id: u64 align(1) = types.DEFAULT_CHAIN_ID,
    epoch_height: u64 align(1),
    nonce: u64 align(1),
    timestamp_ns: i128 align(1),
    proposer_pubkey: [32]u8 align(1),
    attractor_seed: [32]u8 align(1),
    previous_key_hash: [32]u8 align(1),
    por_resonance_hash: [32]u8 align(1),
    // Body commitment in the former padding; up to tx_count x 180-byte txs follow the
    // packet in the same datagram.
    tx_root: [32]u8 align(1) = [_]u8{0} ** 32,
    tx_count: u32 align(1) = 0,
    padding: [4]u8 align(1) = [_]u8{0} ** 4,

    comptime {
        if (@sizeOf(KaosKeyBlockPacket) != DUAL_CADENCE_PACKET_SIZE) {
            @compileError("KaosKeyBlockPacket must be exactly 216 bytes");
        }
    }

    pub fn toHeader(self: *const KaosKeyBlockPacket) types.KeyBlockHeader {
        return types.KeyBlockHeader{
            .chain_id = self.chain_id,
            .epoch_height = self.epoch_height,
            .previous_key_hash = self.previous_key_hash,
            .proposer_pubkey = self.proposer_pubkey,
            .attractor_seed = self.attractor_seed,
            .nonce = self.nonce,
            .por_resonance_hash = self.por_resonance_hash,
            .timestamp_ns = self.timestamp_ns,
            .tx_root = self.tx_root,
            .tx_count = self.tx_count,
        };
    }

    pub fn fromHeader(header: *const types.KeyBlockHeader) KaosKeyBlockPacket {
        return KaosKeyBlockPacket{
            .tx_root = header.tx_root,
            .tx_count = header.tx_count,
            .chain_id = header.chain_id,
            .epoch_height = header.epoch_height,
            .nonce = header.nonce,
            .timestamp_ns = header.timestamp_ns,
            .proposer_pubkey = header.proposer_pubkey,
            .attractor_seed = header.attractor_seed,
            .previous_key_hash = header.previous_key_hash,
            .por_resonance_hash = header.por_resonance_hash,
        };
    }
};

pub const KaosMicroBlockPacket = extern struct {
    magic: u32 align(1) = MAGIC_MICRO_BLOCK,
    version: u8 align(1) = VERSION_1,
    reserved: [3]u8 align(1) = [_]u8{0} ** 3,
    chain_id: u64 align(1) = types.DEFAULT_CHAIN_ID,
    epoch_height: u64 align(1),
    micro_step: u32 align(1),
    tx_count: u32 align(1),
    timestamp_ns: i128 align(1),
    previous_micro_hash: [32]u8 align(1),
    state_root: [32]u8 align(1),
    conductor_sig: [64]u8 align(1),
    padding: [40]u8 align(1) = [_]u8{0} ** 40,

    comptime {
        if (@sizeOf(KaosMicroBlockPacket) != DUAL_CADENCE_PACKET_SIZE) {
            @compileError("KaosMicroBlockPacket must be exactly 216 bytes");
        }
    }

    pub fn toHeader(self: *const KaosMicroBlockPacket) types.MicroBlockHeader {
        return types.MicroBlockHeader{
            .chain_id = self.chain_id,
            .epoch_height = self.epoch_height,
            .micro_step = self.micro_step,
            .previous_micro_hash = self.previous_micro_hash,
            .state_root = self.state_root,
            .tx_count = self.tx_count,
            .timestamp_ns = self.timestamp_ns,
            .conductor_sig = self.conductor_sig,
        };
    }

    pub fn fromHeader(header: *const types.MicroBlockHeader) KaosMicroBlockPacket {
        return KaosMicroBlockPacket{
            .chain_id = header.chain_id,
            .epoch_height = header.epoch_height,
            .micro_step = header.micro_step,
            .tx_count = header.tx_count,
            .timestamp_ns = header.timestamp_ns,
            .previous_micro_hash = header.previous_micro_hash,
            .state_root = header.state_root,
            .conductor_sig = header.conductor_sig,
        };
    }
};

pub const KaosSyncRequestPacket = extern struct {
    magic: u32 align(1) = MAGIC_SYNC_REQ,
    version: u8 align(1) = VERSION_1,
    reserved: [3]u8 align(1) = [_]u8{0} ** 3,
    chain_id: u64 align(1) = types.DEFAULT_CHAIN_ID,
    start_epoch: u64 align(1),
    max_blocks: u32 align(1),
    requester_pubkey: [32]u8 align(1),
    padding: [156]u8 align(1) = [_]u8{0} ** 156,

    comptime {
        if (@sizeOf(KaosSyncRequestPacket) != DUAL_CADENCE_PACKET_SIZE) {
            @compileError("KaosSyncRequestPacket must be exactly 216 bytes");
        }
    }
};
