const std = @import("std");
const types = @import("../chain/types.zig");
const wire = @import("wire.zig");

pub const MAGIC_GOSSIP: u32 = 0x4B474F53; // 'KGOS' in ASCII (Kyaotik Gossip)
pub const GOSSIP_VERSION: u8 = 1;
pub const GOSSIP_PORT: u16 = 1338;
pub const GOSSIP_PACKET_SIZE: usize = 128;

pub const OPCODE_PEER_PING: u8 = 1;
pub const OPCODE_PEER_PONG: u8 = 2;
pub const OPCODE_BLOCK_ANNOUNCE: u8 = 3;
pub const OPCODE_TX_GOSSIP: u8 = 4;
pub const OPCODE_POLICY_ANNOUNCE: u8 = 5;

/// Exactly 128 bytes - fits in 2 x 64B L1 data cache lines
pub const GossipPacket = extern struct {
    magic: u32 align(1),
    version: u8 align(1),
    opcode: u8 align(1),
    reserved: u16 align(1),
    chain_id: u64 align(1),
    epoch_height: u64 align(1),
    attractor_step: u64 align(1),
    sender_pubkey: [32]u8 align(1),
    payload: [64]u8 align(1),

    pub fn toBytes(self: *const GossipPacket) *const [GOSSIP_PACKET_SIZE]u8 {
        return @ptrCast(self);
    }
};

comptime {
    if (@sizeOf(GossipPacket) != GOSSIP_PACKET_SIZE) {
        @compileError("GossipPacket must be exactly 128 bytes (dual cache-line aligned)");
    }
}

pub const GHOST_NONCE_SIZE: usize = 24; // 192-bit XChaCha20 nonce (16B RDRAND entropy + 8B sequence)
pub const GHOST_TAG_SIZE: usize = 16;
pub const GHOST_PACKET_SIZE: usize = GHOST_NONCE_SIZE + GOSSIP_PACKET_SIZE + GHOST_TAG_SIZE; // Exactly 168 bytes
pub const GHOST_POLICY_PACKET_SIZE: usize = GHOST_NONCE_SIZE + wire.POLICY_PACKET_SIZE + GHOST_TAG_SIZE; // Exactly 256 bytes (4 x 64B cache lines)

pub fn deriveFleetKey(passphrase: []const u8) [32]u8 {
    @setEvalBranchQuota(50000);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update("KAOS_GHOST_MODE_V1\x00\x00\x00\x00");
    hasher.update(passphrase);
    var key: [32]u8 = undefined;
    hasher.final(&key);
    return key;
}

/// Ghost Mode Cryptographic Wire Envelope:
/// Wraps a 128-byte GossipPacket into a 168-byte XChaCha20-Poly1305 AEAD frame with zero plaintext magic.
/// Nonce layout: 16 bytes silicon hardware entropy (RDRAND) + 8 bytes monotonic sequence.
/// On the wire, every byte has maximal Shannon entropy (~8.0 bits/byte), indistinguishable from noise.
pub const GhostEnvelope = struct {
    pub fn encrypt(out: *[GHOST_PACKET_SIZE]u8, packet: *const GossipPacket, key: [32]u8, nonce: [GHOST_NONCE_SIZE]u8) void {
        const XChaCha20Poly1305 = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
        @memcpy(out[0..GHOST_NONCE_SIZE], &nonce);

        var tag: [GHOST_TAG_SIZE]u8 = undefined;
        XChaCha20Poly1305.encrypt(
            out[GHOST_NONCE_SIZE .. GHOST_NONCE_SIZE + GOSSIP_PACKET_SIZE],
            &tag,
            std.mem.asBytes(packet),
            "",
            nonce,
            key,
        );
        @memcpy(out[GHOST_NONCE_SIZE + GOSSIP_PACKET_SIZE .. GHOST_PACKET_SIZE], &tag);
    }

    pub fn decrypt(out_packet: *GossipPacket, raw_bytes: []const u8, key: [32]u8) !void {
        if (raw_bytes.len != GHOST_PACKET_SIZE) return error.InvalidPacketLength;
        const XChaCha20Poly1305 = std.crypto.aead.chacha_poly.XChaCha20Poly1305;

        const nonce: *const [GHOST_NONCE_SIZE]u8 = @ptrCast(raw_bytes[0..GHOST_NONCE_SIZE]);
        const ciphertext = raw_bytes[GHOST_NONCE_SIZE .. GHOST_NONCE_SIZE + GOSSIP_PACKET_SIZE];
        const tag: *const [GHOST_TAG_SIZE]u8 = @ptrCast(raw_bytes[GHOST_NONCE_SIZE + GOSSIP_PACKET_SIZE .. GHOST_PACKET_SIZE]);

        var plaintext_buf: [GOSSIP_PACKET_SIZE]u8 = undefined;
        try XChaCha20Poly1305.decrypt(&plaintext_buf, ciphertext, tag.*, "", nonce.*, key);
        out_packet.* = std.mem.bytesToValue(GossipPacket, &plaintext_buf);
    }

    pub fn decryptExt(out_packet: *GossipPacket, out_seq: *u64, raw_bytes: []const u8, key: [32]u8) !void {
        try decrypt(out_packet, raw_bytes, key);
        // Nonce layout: raw_bytes[0..16] = 128-bit hardware random salt, raw_bytes[16..24] = 64-bit sequence counter
        out_seq.* = std.mem.readInt(u64, raw_bytes[16..24], .little);
    }
};

/// Ghost Mode Encrypted Policy Envelope (256 Bytes):
/// Encrypts a 216-byte KaawpPolicyPacket into an XChaCha20-Poly1305 frame for secure P2P gossip.
pub const GhostPolicyEnvelope = struct {
    pub fn encrypt(out: *[GHOST_POLICY_PACKET_SIZE]u8, packet: *const wire.KaawpPolicyPacket, key: [32]u8, nonce: [GHOST_NONCE_SIZE]u8) void {
        const XChaCha20Poly1305 = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
        @memcpy(out[0..GHOST_NONCE_SIZE], &nonce);

        var tag: [GHOST_TAG_SIZE]u8 = undefined;
        XChaCha20Poly1305.encrypt(
            out[GHOST_NONCE_SIZE .. GHOST_NONCE_SIZE + wire.POLICY_PACKET_SIZE],
            &tag,
            std.mem.asBytes(packet),
            "",
            nonce,
            key,
        );
        @memcpy(out[GHOST_NONCE_SIZE + wire.POLICY_PACKET_SIZE .. GHOST_POLICY_PACKET_SIZE], &tag);
    }

    pub fn decrypt(out_packet: *wire.KaawpPolicyPacket, raw_bytes: []const u8, key: [32]u8) !void {
        if (raw_bytes.len != GHOST_POLICY_PACKET_SIZE) return error.InvalidPacketLength;
        const XChaCha20Poly1305 = std.crypto.aead.chacha_poly.XChaCha20Poly1305;

        const nonce: *const [GHOST_NONCE_SIZE]u8 = @ptrCast(raw_bytes[0..GHOST_NONCE_SIZE]);
        const ciphertext = raw_bytes[GHOST_NONCE_SIZE .. GHOST_NONCE_SIZE + wire.POLICY_PACKET_SIZE];
        const tag: *const [GHOST_TAG_SIZE]u8 = @ptrCast(raw_bytes[GHOST_NONCE_SIZE + wire.POLICY_PACKET_SIZE .. GHOST_POLICY_PACKET_SIZE]);

        var plaintext_buf: [wire.POLICY_PACKET_SIZE]u8 = undefined;
        try XChaCha20Poly1305.decrypt(&plaintext_buf, ciphertext, tag.*, "", nonce.*, key);
        out_packet.* = std.mem.bytesToValue(wire.KaawpPolicyPacket, &plaintext_buf);
    }

    pub fn decryptExt(out_packet: *wire.KaawpPolicyPacket, out_seq: *u64, raw_bytes: []const u8, key: [32]u8) !void {
        try decrypt(out_packet, raw_bytes, key);
        out_seq.* = std.mem.readInt(u64, raw_bytes[16..24], .little);
    }
};

/// Ghost Mode Encrypted Dual-Cadence Envelope (256 Bytes):
/// Encrypts a 216-byte KaosKeyBlockPacket or KaosMicroBlockPacket into an XChaCha20-Poly1305 frame.
pub const GhostDualCadenceEnvelope = struct {
    pub fn encrypt(out: *[GHOST_POLICY_PACKET_SIZE]u8, raw_payload: *const [wire.DUAL_CADENCE_PACKET_SIZE]u8, key: [32]u8, nonce: [GHOST_NONCE_SIZE]u8) void {
        const XChaCha20Poly1305 = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
        @memcpy(out[0..GHOST_NONCE_SIZE], &nonce);

        var tag: [GHOST_TAG_SIZE]u8 = undefined;
        XChaCha20Poly1305.encrypt(
            out[GHOST_NONCE_SIZE .. GHOST_NONCE_SIZE + wire.DUAL_CADENCE_PACKET_SIZE],
            &tag,
            raw_payload,
            "",
            nonce,
            key,
        );
        @memcpy(out[GHOST_NONCE_SIZE + wire.DUAL_CADENCE_PACKET_SIZE .. GHOST_POLICY_PACKET_SIZE], &tag);
    }

    pub fn decryptExt(out_payload: *[wire.DUAL_CADENCE_PACKET_SIZE]u8, out_seq: *u64, raw_bytes: []const u8, key: [32]u8) !void {
        if (raw_bytes.len != GHOST_POLICY_PACKET_SIZE) return error.InvalidPacketLength;
        const XChaCha20Poly1305 = std.crypto.aead.chacha_poly.XChaCha20Poly1305;

        const nonce: *const [GHOST_NONCE_SIZE]u8 = @ptrCast(raw_bytes[0..GHOST_NONCE_SIZE]);
        const ciphertext = raw_bytes[GHOST_NONCE_SIZE .. GHOST_NONCE_SIZE + wire.DUAL_CADENCE_PACKET_SIZE];
        const tag: *const [GHOST_TAG_SIZE]u8 = @ptrCast(raw_bytes[GHOST_NONCE_SIZE + wire.DUAL_CADENCE_PACKET_SIZE .. GHOST_POLICY_PACKET_SIZE]);

        try XChaCha20Poly1305.decrypt(out_payload, ciphertext, tag.*, "", nonce.*, key);
        out_seq.* = std.mem.readInt(u64, raw_bytes[16..24], .little);
    }
};

/// RFC 6479 / WireGuard sliding window anti-replay filter.
/// Tracks a 64-datagram sliding window bitmap to eliminate packet replays in O(1) constant time with zero heap allocations.
pub const AntiReplayWindow = struct {
    last_seq: u64 = 0,
    bitmap: u64 = 0,

    pub fn init() AntiReplayWindow {
        return .{
            .last_seq = 0,
            .bitmap = 0,
        };
    }

    /// Checks if a sequence number is valid and not replayed, and updates the window.
    /// Returns true if accepted, false if dropped (duplicate, zero, or too old).
    pub fn checkAndRecord(self: *AntiReplayWindow, seq: u64) bool {
        if (seq == 0) return false;

        if (self.last_seq == 0) {
            self.last_seq = seq;
            self.bitmap = 1;
            return true;
        }

        if (seq > self.last_seq) {
            const diff = seq - self.last_seq;
            if (diff < 64) {
                self.bitmap = (self.bitmap << @intCast(diff)) | 1;
            } else {
                self.bitmap = 1;
            }
            self.last_seq = seq;
            return true;
        } else {
            const diff = self.last_seq - seq;
            if (diff >= 64) {
                // Too old (fell behind the 64-datagram window)
                return false;
            }
            const mask = @as(u64, 1) << @intCast(diff);
            if ((self.bitmap & mask) != 0) {
                // Already seen! Duplicate or replayed datagram!
                return false;
            }
            self.bitmap |= mask;
            return true;
        }
    }
};

pub const PeerEntry = struct {
    address: [16]u8, // IPv6 or IPv4-mapped IPv6
    port: u16,
    pubkey: [32]u8,
    last_height: u64,
    last_attractor_step: u64,
    last_seen_ms: i64,
    is_active: bool,
    is_pinned: bool = false, // Protected against LRU eviction (bootstrap nodes)
    replay_window: AntiReplayWindow = AntiReplayWindow.init(),
};

pub const IngressResult = enum {
    AcceptedPing,
    AcceptedPong,
    AcceptedBlockAnnounce,
    AcceptedTxGossip,
    AcceptedPolicyRegister,
    AcceptedKeyBlock,
    AcceptedMicroBlock,
    AnsweredGetWork,
    DropInvalidMagic,
    DropInvalidVersion,
    DropChainMismatch,
    DropTruncated,
    DropReplay,
    DropDuplicate,
    DropHopLimit,
    PeerTableFull,
};

pub const MAX_PEERS: usize = 32;

pub const GossipSpinLock = struct {
    state: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    pub fn lock(self: *GossipSpinLock) void {
        while (self.state.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }

    pub fn unlock(self: *GossipSpinLock) void {
        self.state.store(false, .release);
    }
};

/// Zero-allocation, freestanding P2P Peer Table
pub const PeerTable = struct {
    peers: [MAX_PEERS]PeerEntry,
    count: usize,
    chain_id: u64,
    local_pubkey: [32]u8,
    lock: GossipSpinLock,

    pub fn init(chain_id: u64, local_pubkey: [32]u8) PeerTable {
        return .{
            .peers = [_]PeerEntry{.{
                .address = [_]u8{0} ** 16,
                .port = 0,
                .pubkey = [_]u8{0} ** 32,
                .last_height = 0,
                .last_attractor_step = 0,
                .last_seen_ms = 0,
                .is_active = false,
                .is_pinned = false,
            }} ** MAX_PEERS,
            .count = 0,
            .chain_id = chain_id,
            .local_pubkey = local_pubkey,
            .lock = .{},
        };
    }

    pub fn findPeer(self: *PeerTable, pubkey: [32]u8) ?usize {
        for (0..self.count) |i| {
            if (std.mem.eql(u8, &self.peers[i].pubkey, &pubkey)) {
                return i;
            }
        }
        return null;
    }

    pub fn findPeerByAddrPort(self: *PeerTable, addr: [16]u8, port: u16) ?usize {
        for (0..self.count) |i| {
            if (self.peers[i].port == port and std.mem.eql(u8, &self.peers[i].address, &addr)) {
                return i;
            }
        }
        return null;
    }

    pub fn pinPeer(self: *PeerTable, pubkey: [32]u8) bool {
        self.lock.lock();
        defer self.lock.unlock();
        if (self.findPeer(pubkey)) |idx| {
            self.peers[idx].is_pinned = true;
            return true;
        }
        return false;
    }

    pub fn addOrUpdatePeer(
        self: *PeerTable,
        addr: [16]u8,
        port: u16,
        pubkey: [32]u8,
        height: u64,
        step: u64,
        now_ms: i64,
    ) !bool {
        return self.addOrUpdatePeerWithSeq(addr, port, pubkey, height, step, now_ms, false, null);
    }

    pub fn addOrUpdatePeerExt(
        self: *PeerTable,
        addr: [16]u8,
        port: u16,
        pubkey: [32]u8,
        height: u64,
        step: u64,
        now_ms: i64,
        is_pinned: bool,
    ) !bool {
        return self.addOrUpdatePeerWithSeq(addr, port, pubkey, height, step, now_ms, is_pinned, null);
    }

    pub fn addOrUpdatePeerWithSeq(
        self: *PeerTable,
        addr: [16]u8,
        port: u16,
        pubkey: [32]u8,
        height: u64,
        step: u64,
        now_ms: i64,
        is_pinned: bool,
        seq_opt: ?u64,
    ) !bool {
        self.lock.lock();
        defer self.lock.unlock();

        var target_idx: ?usize = self.findPeer(pubkey);
        // Match by (IP, Port) tuple to deduplicate bootstrap peers (KOS-WAN-RED-01)
        if (target_idx == null and port > 0) {
            target_idx = self.findPeerByAddrPort(addr, port);
        }

        if (target_idx) |idx| {
            if (seq_opt) |seq| {
                if (!self.peers[idx].replay_window.checkAndRecord(seq)) {
                    return error.ReplayDetected;
                }
            }
            self.peers[idx].address = addr;
            self.peers[idx].port = port;
            self.peers[idx].pubkey = pubkey; // Real Ed25519 pubkey updates placeholder
            self.peers[idx].last_height = height;
            self.peers[idx].last_attractor_step = step;
            self.peers[idx].last_seen_ms = now_ms;
            self.peers[idx].is_active = true;
            if (is_pinned) self.peers[idx].is_pinned = true;
            return false; // updated existing
        }

        var new_entry = PeerEntry{
            .address = addr,
            .port = port,
            .pubkey = pubkey,
            .last_height = height,
            .last_attractor_step = step,
            .last_seen_ms = now_ms,
            .is_active = true,
            .is_pinned = is_pinned,
            .replay_window = AntiReplayWindow.init(),
        };
        if (seq_opt) |seq| {
            if (!new_entry.replay_window.checkAndRecord(seq)) {
                return error.ReplayDetected;
            }
        }

        if (self.count < MAX_PEERS) {
            self.peers[self.count] = new_entry;
            self.count += 1;
            return true; // added new
        }

        // LRU Eviction: Peer table full. Find oldest non-pinned peer
        var oldest_idx: ?usize = null;
        var oldest_seen: i64 = std.math.maxInt(i64);

        for (0..self.count) |i| {
            if (!self.peers[i].is_pinned and self.peers[i].last_seen_ms < oldest_seen) {
                oldest_seen = self.peers[i].last_seen_ms;
                oldest_idx = i;
            }
        }

        if (oldest_idx) |idx| {
            self.peers[idx] = new_entry;
            return true; // evicted oldest unpinned peer
        }

        // All 32 peers are pinned bootstrap nodes!
        return error.PeerTableFull;
    }

    pub fn getActiveCount(self: *PeerTable) usize {
        self.lock.lock();
        defer self.lock.unlock();
        var active: usize = 0;
        for (0..self.count) |i| {
            if (self.peers[i].is_active) active += 1;
        }
        return active;
    }

    pub fn processPacket(
        self: *PeerTable,
        raw_bytes: []const u8,
        sender_addr: [16]u8,
        sender_port: u16,
        now_ms: i64,
    ) IngressResult {
        return self.processPacketExt(raw_bytes, sender_addr, sender_port, now_ms, null);
    }

    pub fn processPacketExt(
        self: *PeerTable,
        raw_bytes: []const u8,
        sender_addr: [16]u8,
        sender_port: u16,
        now_ms: i64,
        seq_opt: ?u64,
    ) IngressResult {
        if (raw_bytes.len < GOSSIP_PACKET_SIZE) return .DropTruncated;

        const pkt: *const GossipPacket = @ptrCast(raw_bytes.ptr);
        if (pkt.magic != MAGIC_GOSSIP) return .DropInvalidMagic;
        if (pkt.version != GOSSIP_VERSION) return .DropInvalidVersion;
        if (pkt.chain_id != self.chain_id) return .DropChainMismatch;

        // Auto-register / update peer in table with anti-replay check
        _ = self.addOrUpdatePeerWithSeq(
            sender_addr,
            sender_port,
            pkt.sender_pubkey,
            pkt.epoch_height,
            pkt.attractor_step,
            now_ms,
            false,
            seq_opt,
        ) catch |err| switch (err) {
            error.ReplayDetected => return .DropReplay,
            error.PeerTableFull => return .PeerTableFull,
        };

        return switch (pkt.opcode) {
            OPCODE_PEER_PING => .AcceptedPing,
            OPCODE_PEER_PONG => .AcceptedPong,
            OPCODE_BLOCK_ANNOUNCE => .AcceptedBlockAnnounce,
            OPCODE_TX_GOSSIP => .AcceptedTxGossip,
            else => .DropTruncated,
        };
    }

    pub fn buildPing(self: *const PeerTable, height: u64, step: u64, now_ms: i64) GossipPacket {
        var pkt = GossipPacket{
            .magic = MAGIC_GOSSIP,
            .version = GOSSIP_VERSION,
            .opcode = OPCODE_PEER_PING,
            .reserved = 0,
            .chain_id = self.chain_id,
            .epoch_height = height,
            .attractor_step = step,
            .sender_pubkey = self.local_pubkey,
            .payload = [_]u8{0} ** 64,
        };
        std.mem.writeInt(i64, pkt.payload[0..8], now_ms, .little);
        return pkt;
    }

    pub fn buildPong(self: *const PeerTable, height: u64, step: u64, block_hash: [32]u8, state_root: [32]u8) GossipPacket {
        var pkt = GossipPacket{
            .magic = MAGIC_GOSSIP,
            .version = GOSSIP_VERSION,
            .opcode = OPCODE_PEER_PONG,
            .reserved = 0,
            .chain_id = self.chain_id,
            .epoch_height = height,
            .attractor_step = step,
            .sender_pubkey = self.local_pubkey,
            .payload = [_]u8{0} ** 64,
        };
        @memcpy(pkt.payload[0..32], &block_hash);
        @memcpy(pkt.payload[32..64], &state_root);
        return pkt;
    }

    pub fn buildBlockAnnounce(self: *const PeerTable, height: u64, step: u64, block_hash: [32]u8, state_root: [32]u8) GossipPacket {
        var pkt = GossipPacket{
            .magic = MAGIC_GOSSIP,
            .version = GOSSIP_VERSION,
            .opcode = OPCODE_BLOCK_ANNOUNCE,
            .reserved = 0,
            .chain_id = self.chain_id,
            .epoch_height = height,
            .attractor_step = step,
            .sender_pubkey = self.local_pubkey,
            .payload = [_]u8{0} ** 64,
        };
        @memcpy(pkt.payload[0..32], &block_hash);
        @memcpy(pkt.payload[32..64], &state_root);
        return pkt;
    }
};

/// Formats a 16-byte IPv6 or IPv4-mapped address into a human-readable string buffer
pub fn formatAddress(addr: [16]u8, buf: []u8) []const u8 {
    const is_v4 = std.mem.allEqual(u8, addr[0..10], 0) and addr[10] == 0xff and addr[11] == 0xff;
    if (is_v4) {
        return std.fmt.bufPrint(buf, "::ffff:{d}.{d}.{d}.{d}", .{
            addr[12], addr[13], addr[14], addr[15],
        }) catch "::unknown";
    }

    var groups: [8]u16 = undefined;
    for (0..8) |i| {
        groups[i] = std.mem.readInt(u16, addr[i * 2 ..][0..2], .big);
    }
    return std.fmt.bufPrint(buf, "{x}:{x}:{x}:{x}:{x}:{x}:{x}:{x}", .{
        groups[0], groups[1], groups[2], groups[3],
        groups[4], groups[5], groups[6], groups[7],
    }) catch "::unknown";
}

/// Freestanding parsing of IPv4, IPv4-mapped IPv6, or native IPv6 string into [16]u8
pub fn parseAddress(raw_str: []const u8) ?[16]u8 {
    var str = std.mem.trim(u8, raw_str, " \t\r\n");
    if (str.len >= 2 and str[0] == '[' and str[str.len - 1] == ']') {
        str = str[1 .. str.len - 1];
    }
    if (str.len == 0) return null;

    // 1. Dotted IPv4 (pure dotted e.g. "127.0.0.1")
    if (std.mem.indexOfScalar(u8, str, '.') != null and std.mem.indexOfScalar(u8, str, ':') == null) {
        var it = std.mem.splitScalar(u8, str, '.');
        var bytes: [4]u8 = undefined;
        var idx: usize = 0;
        while (it.next()) |part| {
            if (idx >= 4) return null;
            bytes[idx] = std.fmt.parseInt(u8, part, 10) catch return null;
            idx += 1;
        }
        if (idx != 4) return null;
        return [16]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, bytes[0], bytes[1], bytes[2], bytes[3] };
    }

    // 2. IPv4-mapped IPv6 (e.g. "::ffff:192.0.2.1" or "::192.0.2.1")
    if (std.mem.indexOfScalar(u8, str, '.') != null and std.mem.indexOfScalar(u8, str, ':') != null) {
        const last_colon = std.mem.lastIndexOfScalar(u8, str, ':') orelse return null;
        const v4_part = str[last_colon + 1 ..];
        const v6_prefix = str[0 .. last_colon + 1];

        var it = std.mem.splitScalar(u8, v4_part, '.');
        var bytes: [4]u8 = undefined;
        var idx: usize = 0;
        while (it.next()) |part| {
            if (idx >= 4) return null;
            bytes[idx] = std.fmt.parseInt(u8, part, 10) catch return null;
            idx += 1;
        }
        if (idx != 4) return null;

        if (std.ascii.eqlIgnoreCase(v6_prefix, "::ffff:") or std.ascii.eqlIgnoreCase(v6_prefix, "::")) {
            return [16]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, bytes[0], bytes[1], bytes[2], bytes[3] };
        }
        return null;
    }

    // 2. IPv6
    var out: [16]u8 = [_]u8{0} ** 16;
    if (std.mem.indexOf(u8, str, "::")) |double_colon_idx| {
        const left = str[0..double_colon_idx];
        const right = str[double_colon_idx + 2 ..];

        var left_groups: [8]u16 = undefined;
        var left_count: usize = 0;
        if (left.len > 0) {
            var it = std.mem.splitScalar(u8, left, ':');
            while (it.next()) |part| {
                if (left_count >= 8) return null;
                left_groups[left_count] = std.fmt.parseInt(u16, part, 16) catch return null;
                left_count += 1;
            }
        }

        var right_groups: [8]u16 = undefined;
        var right_count: usize = 0;
        if (right.len > 0) {
            var it = std.mem.splitScalar(u8, right, ':');
            while (it.next()) |part| {
                if (right_count >= 8) return null;
                right_groups[right_count] = std.fmt.parseInt(u16, part, 16) catch return null;
                right_count += 1;
            }
        }

        if (left_count + right_count > 7) return null;
        const zero_count = 8 - (left_count + right_count);

        for (0..left_count) |i| {
            std.mem.writeInt(u16, out[i * 2 ..][0..2], left_groups[i], .big);
        }
        const right_offset = (left_count + zero_count) * 2;
        for (0..right_count) |i| {
            std.mem.writeInt(u16, out[right_offset + i * 2 ..][0..2], right_groups[i], .big);
        }
        return out;
    } else {
        var it = std.mem.splitScalar(u8, str, ':');
        var count: usize = 0;
        while (it.next()) |part| {
            if (count >= 8) return null;
            const val = std.fmt.parseInt(u16, part, 16) catch return null;
            std.mem.writeInt(u16, out[count * 2 ..][0..2], val, .big);
            count += 1;
        }
        if (count != 8) return null;
        return out;
    }
}
