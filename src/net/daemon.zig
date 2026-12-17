const std = @import("std");
const builtin = @import("builtin");
const types = @import("../chain/types.zig");
const engine_mod = @import("../chain/engine.zig");
const gossip_mod = @import("gossip.zig");
const wire_mod = @import("wire.zig");
const cpuid_mod = @import("../kernel/cpuid.zig");

pub const DaemonConfig = struct {
    port: u16 = gossip_mod.GOSSIP_PORT,
    bind_address: [16]u8 = [_]u8{0} ** 16, // in6addr_any [::]
    beacon_interval_ms: u64 = 1000,
    is_running: bool = false,
    ghost_mode: bool = false,
    ghost_key: [32]u8 = [_]u8{0} ** 32, // Loaded strictly at runtime (never compile-time secret)
};

// Linux socket constants & structures
const AF_INET6: u32 = 10;
const SOCK_DGRAM: u32 = 2;
const MSG_DONTWAIT: u32 = 0x40;

const sockaddr_in6 = extern struct {
    sin6_family: u16 align(1) = 10,
    sin6_port: u16 align(1) = 0,
    sin6_flowinfo: u32 align(1) = 0,
    sin6_addr: [16]u8 align(1) = [_]u8{0} ** 16,
    sin6_scope_id: u32 align(1) = 0,
};

pub const SEEN_POLICY_CACHE_SIZE: usize = 256;

pub const P2PDaemon = struct {
    allocator: std.mem.Allocator,
    engine: *engine_mod.ConsensusEngine,
    config: DaemonConfig,
    socket_fd: i32 = -1,
    tx_seq: u64 = 1,
    seen_policies: [SEEN_POLICY_CACHE_SIZE][32]u8 = [_][32]u8{[_]u8{0} ** 32} ** SEEN_POLICY_CACHE_SIZE,
    seen_policy_idx: usize = 0,

    pub fn hasSeenPolicy(self: *const P2PDaemon, digest: *const [32]u8) bool {
        for (self.seen_policies) |seen| {
            if (std.mem.eql(u8, &seen, digest)) return true;
        }
        return false;
    }

    pub fn markPolicySeen(self: *P2PDaemon, digest: *const [32]u8) void {
        self.seen_policies[self.seen_policy_idx] = digest.*;
        self.seen_policy_idx = (self.seen_policy_idx + 1) % SEEN_POLICY_CACHE_SIZE;
    }

    pub fn init(allocator: std.mem.Allocator, engine: *engine_mod.ConsensusEngine, config: DaemonConfig) P2PDaemon {
        // Initialize monotonic sequence from millisecond real-time clock to prevent sliding-window desync across reboots
        const initial_seq: u64 = cpuid_mod.CpuFeatures.getMonotonicMs();
        return .{
            .allocator = allocator,
            .engine = engine,
            .config = config,
            .socket_fd = -1,
            .tx_seq = initial_seq,
            .seen_policies = [_][32]u8{[_]u8{0} ** 32} ** SEEN_POLICY_CACHE_SIZE,
            .seen_policy_idx = 0,
        };
    }

    pub fn deinit(self: *P2PDaemon) void {
        self.stop();
    }

    pub fn bind(self: *P2PDaemon) !void {
        if (comptime builtin.os.tag != .linux) {
            // For non-Linux host emulators (e.g. Windows/freestanding), mark as running in simulated loopback
            self.socket_fd = 9999;
            self.config.is_running = true;
            return;
        }

        const fd_usize = std.os.linux.syscall3(.socket, AF_INET6, SOCK_DGRAM, 0);
        if (@as(isize, @bitCast(fd_usize)) < 0) {
            return error.SocketCreationFailed;
        }
        const fd: i32 = @intCast(fd_usize);

        // Ensure RFC 3493 dual-stack reception by disabling IPV6_V6ONLY
        var v6only: i32 = 0;
        _ = std.os.linux.syscall5(
            .setsockopt,
            @as(usize, @bitCast(@as(isize, fd))),
            41, // IPPROTO_IPV6
            26, // IPV6_V6ONLY
            @intFromPtr(&v6only),
            @sizeOf(i32),
        );

        var sa = sockaddr_in6{
            .sin6_family = 10,
            .sin6_port = std.mem.nativeToBig(u16, self.config.port),
            .sin6_flowinfo = 0,
            .sin6_addr = self.config.bind_address,
            .sin6_scope_id = 0,
        };

        const bind_res = std.os.linux.syscall3(.bind, @as(usize, @bitCast(@as(isize, fd))), @intFromPtr(&sa), @sizeOf(sockaddr_in6));
        if (@as(isize, @bitCast(bind_res)) < 0) {
            _ = std.os.linux.syscall1(.close, @as(usize, @bitCast(@as(isize, fd))));
            return error.BindFailed;
        }

        self.socket_fd = fd;
        self.config.is_running = true;
    }

    pub fn stop(self: *P2PDaemon) void {
        if (self.socket_fd >= 0) {
            if (comptime builtin.os.tag == .linux) {
                _ = std.os.linux.syscall1(.close, @as(usize, @bitCast(@as(isize, self.socket_fd))));
            }
            self.socket_fd = -1;
        }
        self.config.is_running = false;
    }

    pub fn buildGhostEnvelope(self: *P2PDaemon, packet: *const gossip_mod.GossipPacket, out: *[gossip_mod.GHOST_PACKET_SIZE]u8) void {
        var nonce: [gossip_mod.GHOST_NONCE_SIZE]u8 = undefined;
        cpuid_mod.CpuFeatures.fillEntropy(nonce[0..16]);
        const seq = self.tx_seq;
        self.tx_seq +%= 1;
        std.mem.writeInt(u64, nonce[16..24], seq, .little);
        gossip_mod.GhostEnvelope.encrypt(out, packet, self.config.ghost_key, nonce);
    }

    pub fn buildGhostPolicyEnvelope(self: *P2PDaemon, packet: *const wire_mod.KaawpPolicyPacket, out: *[gossip_mod.GHOST_POLICY_PACKET_SIZE]u8) void {
        var nonce: [gossip_mod.GHOST_NONCE_SIZE]u8 = undefined;
        cpuid_mod.CpuFeatures.fillEntropy(nonce[0..16]);
        const seq = self.tx_seq;
        self.tx_seq +%= 1;
        std.mem.writeInt(u64, nonce[16..24], seq, .little);
        gossip_mod.GhostPolicyEnvelope.encrypt(out, packet, self.config.ghost_key, nonce);
    }

    pub fn sendPacketTo(self: *P2PDaemon, target_ip: [16]u8, target_port: u16, packet: *const gossip_mod.GossipPacket, now_ms: i64) !void {
        _ = now_ms;
        if (self.socket_fd < 0) return error.NotBound;
        if (comptime builtin.os.tag != .linux) return;

        var sa = sockaddr_in6{
            .sin6_family = 10,
            .sin6_port = std.mem.nativeToBig(u16, target_port),
            .sin6_flowinfo = 0,
            .sin6_addr = target_ip,
            .sin6_scope_id = 0,
        };

        if (self.config.ghost_mode) {
            var ghost_buf: [gossip_mod.GHOST_PACKET_SIZE]u8 = undefined;
            self.buildGhostEnvelope(packet, &ghost_buf);

            _ = std.os.linux.syscall6(
                .sendto,
                @as(usize, @bitCast(@as(isize, self.socket_fd))),
                @intFromPtr(&ghost_buf),
                gossip_mod.GHOST_PACKET_SIZE,
                0,
                @intFromPtr(&sa),
                @sizeOf(sockaddr_in6),
            );
        } else {
            const raw_bytes = packet.toBytes();
            _ = std.os.linux.syscall6(
                .sendto,
                @as(usize, @bitCast(@as(isize, self.socket_fd))),
                @intFromPtr(raw_bytes),
                gossip_mod.GOSSIP_PACKET_SIZE,
                0,
                @intFromPtr(&sa),
                @sizeOf(sockaddr_in6),
            );
        }
    }

    pub fn sendPingTo(self: *P2PDaemon, target_ip: [16]u8, target_port: u16, now_ms: i64) !void {
        const ping = self.engine.peer_table.buildPing(
            self.engine.current_height,
            self.engine.attractor.step_count,
            now_ms,
        );
        return self.sendPacketTo(target_ip, target_port, &ping, now_ms);
    }

    pub fn broadcastPings(self: *P2PDaemon, now_ms: i64) void {
        self.engine.peer_table.lock.lock();
        defer self.engine.peer_table.lock.unlock();

        for (0..self.engine.peer_table.count) |i| {
            const p = self.engine.peer_table.peers[i];
            if (p.port > 0) {
                self.sendPingTo(p.address, p.port, now_ms) catch {};
            }
        }
    }

    pub fn broadcastBlockAnnounce(self: *P2PDaemon, height: u64, step: u64, block_hash: [32]u8, state_root: [32]u8, now_ms: i64) void {
        const announce = self.engine.peer_table.buildBlockAnnounce(
            height,
            step,
            block_hash,
            state_root,
        );
        self.engine.peer_table.lock.lock();
        defer self.engine.peer_table.lock.unlock();

        for (0..self.engine.peer_table.count) |i| {
            const p = self.engine.peer_table.peers[i];
            if (p.port > 0) {
                self.sendPacketTo(p.address, p.port, &announce, now_ms) catch {};
            }
        }
    }

    pub fn sendPolicyTo(self: *P2PDaemon, target_ip: [16]u8, target_port: u16, packet: *const wire_mod.KaawpPolicyPacket, now_ms: i64) !void {
        _ = now_ms;
        if (self.socket_fd < 0) return error.NotBound;
        if (comptime builtin.os.tag != .linux) return;

        var sa = sockaddr_in6{
            .sin6_family = 10,
            .sin6_port = std.mem.nativeToBig(u16, target_port),
            .sin6_flowinfo = 0,
            .sin6_addr = target_ip,
            .sin6_scope_id = 0,
        };

        if (self.config.ghost_mode) {
            var ghost_buf: [gossip_mod.GHOST_POLICY_PACKET_SIZE]u8 = undefined;
            self.buildGhostPolicyEnvelope(packet, &ghost_buf);

            _ = std.os.linux.syscall6(
                .sendto,
                @as(usize, @bitCast(@as(isize, self.socket_fd))),
                @intFromPtr(&ghost_buf),
                gossip_mod.GHOST_POLICY_PACKET_SIZE,
                0,
                @intFromPtr(&sa),
                @sizeOf(sockaddr_in6),
            );
        } else {
            _ = std.os.linux.syscall6(
                .sendto,
                @as(usize, @bitCast(@as(isize, self.socket_fd))),
                @intFromPtr(packet),
                wire_mod.POLICY_PACKET_SIZE,
                0,
                @intFromPtr(&sa),
                @sizeOf(sockaddr_in6),
            );
        }
    }

    pub fn broadcastPolicy(self: *P2PDaemon, packet: *const wire_mod.KaawpPolicyPacket, now_ms: i64) void {
        const policy_digest = packet.toPolicy().computeDigest();
        self.markPolicySeen(&policy_digest);
        self.broadcastPolicyExcept(packet, [_]u8{0} ** 16, 0, now_ms);
    }

    pub fn broadcastPolicyExcept(self: *P2PDaemon, packet: *const wire_mod.KaawpPolicyPacket, skip_ip: [16]u8, skip_port: u16, now_ms: i64) void {
        if (packet.max_hops == 0 or packet.hop_count + 1 >= packet.max_hops) return;
        var relay_pkt = packet.*;
        relay_pkt.hop_count +%= 1;

        self.engine.peer_table.lock.lock();
        defer self.engine.peer_table.lock.unlock();

        for (0..self.engine.peer_table.count) |i| {
            const p = self.engine.peer_table.peers[i];
            if (p.port > 0) {
                if (p.port == skip_port and std.mem.eql(u8, &p.address, &skip_ip)) continue;
                self.sendPolicyTo(p.address, p.port, &relay_pkt, now_ms) catch {};
            }
        }
    }

    pub fn buildGhostKeyBlockEnvelope(self: *P2PDaemon, header: *const types.KeyBlockHeader, out: *[gossip_mod.GHOST_POLICY_PACKET_SIZE]u8) void {
        const pkt = wire_mod.KaosKeyBlockPacket.fromHeader(header);
        var nonce: [gossip_mod.GHOST_NONCE_SIZE]u8 = undefined;
        cpuid_mod.CpuFeatures.fillEntropy(nonce[0..16]);
        const seq = self.tx_seq;
        self.tx_seq +%= 1;
        std.mem.writeInt(u64, nonce[16..24], seq, .little);
        gossip_mod.GhostDualCadenceEnvelope.encrypt(out, std.mem.asBytes(&pkt), self.config.ghost_key, nonce);
    }

    pub fn buildGhostMicroBlockEnvelope(self: *P2PDaemon, header: *const types.MicroBlockHeader, out: *[gossip_mod.GHOST_POLICY_PACKET_SIZE]u8) void {
        const pkt = wire_mod.KaosMicroBlockPacket.fromHeader(header);
        var nonce: [gossip_mod.GHOST_NONCE_SIZE]u8 = undefined;
        cpuid_mod.CpuFeatures.fillEntropy(nonce[0..16]);
        const seq = self.tx_seq;
        self.tx_seq +%= 1;
        std.mem.writeInt(u64, nonce[16..24], seq, .little);
        gossip_mod.GhostDualCadenceEnvelope.encrypt(out, std.mem.asBytes(&pkt), self.config.ghost_key, nonce);
    }

    /// Builds the reply to a get-work request: the 216-byte work packet, sealed in a 256-byte
    /// Ghost envelope when Ghost Mode is on. Returns the frame to send.
    pub fn buildWorkFrame(self: *P2PDaemon, out: *[gossip_mod.GHOST_POLICY_PACKET_SIZE]u8) []const u8 {
        const work = self.engine.currentWork();
        const pkt = wire_mod.KaosWorkPacket{
            .chain_id = work.chain_id,
            .epoch_height = work.epoch_height,
            .previous_key_hash = work.previous_key_hash,
            .attractor_seed = work.attractor_seed,
            .target_difficulty = work.target_difficulty,
        };
        if (!self.config.ghost_mode) {
            @memcpy(out[0..wire_mod.DUAL_CADENCE_PACKET_SIZE], std.mem.asBytes(&pkt));
            return out[0..wire_mod.DUAL_CADENCE_PACKET_SIZE];
        }
        var nonce: [gossip_mod.GHOST_NONCE_SIZE]u8 = undefined;
        cpuid_mod.CpuFeatures.fillEntropy(nonce[0..16]);
        std.mem.writeInt(u64, nonce[16..24], self.tx_seq, .little);
        self.tx_seq +%= 1;
        gossip_mod.GhostDualCadenceEnvelope.encrypt(out, std.mem.asBytes(&pkt), self.config.ghost_key, nonce);
        return out;
    }

    fn sendWorkTo(self: *P2PDaemon, target_ip: [16]u8, target_port: u16) void {
        if (self.socket_fd < 0 or comptime builtin.os.tag != .linux) return;
        var buf: [gossip_mod.GHOST_POLICY_PACKET_SIZE]u8 = undefined;
        const frame = self.buildWorkFrame(&buf);
        var sa = sockaddr_in6{
            .sin6_family = 10,
            .sin6_port = std.mem.nativeToBig(u16, target_port),
            .sin6_flowinfo = 0,
            .sin6_addr = target_ip,
            .sin6_scope_id = 0,
        };
        _ = std.os.linux.syscall6(
            .sendto,
            @as(usize, @bitCast(@as(isize, self.socket_fd))),
            @intFromPtr(frame.ptr),
            frame.len,
            0,
            @intFromPtr(&sa),
            @sizeOf(sockaddr_in6),
        );
    }

    pub fn sendKeyBlockTo(self: *P2PDaemon, target_ip: [16]u8, target_port: u16, header: *const types.KeyBlockHeader, now_ms: i64) !void {
        _ = now_ms;
        if (self.socket_fd < 0) return error.NotBound;
        if (comptime builtin.os.tag != .linux) return;

        var sa = sockaddr_in6{
            .sin6_family = 10,
            .sin6_port = std.mem.nativeToBig(u16, target_port),
            .sin6_flowinfo = 0,
            .sin6_addr = target_ip,
            .sin6_scope_id = 0,
        };

        if (self.config.ghost_mode) {
            var ghost_buf: [gossip_mod.GHOST_POLICY_PACKET_SIZE]u8 = undefined;
            self.buildGhostKeyBlockEnvelope(header, &ghost_buf);

            _ = std.os.linux.syscall6(
                .sendto,
                @as(usize, @bitCast(@as(isize, self.socket_fd))),
                @intFromPtr(&ghost_buf),
                gossip_mod.GHOST_POLICY_PACKET_SIZE,
                0,
                @intFromPtr(&sa),
                @sizeOf(sockaddr_in6),
            );
        } else {
            const pkt = wire_mod.KaosKeyBlockPacket.fromHeader(header);
            _ = std.os.linux.syscall6(
                .sendto,
                @as(usize, @bitCast(@as(isize, self.socket_fd))),
                @intFromPtr(&pkt),
                wire_mod.DUAL_CADENCE_PACKET_SIZE,
                0,
                @intFromPtr(&sa),
                @sizeOf(sockaddr_in6),
            );
        }
    }

    pub fn broadcastKeyBlock(self: *P2PDaemon, header: *const types.KeyBlockHeader, now_ms: i64) void {
        self.broadcastKeyBlockExcept(header, [_]u8{0} ** 16, 0, now_ms);
    }

    pub fn broadcastKeyBlockExcept(self: *P2PDaemon, header: *const types.KeyBlockHeader, skip_ip: [16]u8, skip_port: u16, now_ms: i64) void {
        self.engine.peer_table.lock.lock();
        defer self.engine.peer_table.lock.unlock();

        for (0..self.engine.peer_table.count) |i| {
            const p = self.engine.peer_table.peers[i];
            if (p.port > 0) {
                if (p.port == skip_port and std.mem.eql(u8, &p.address, &skip_ip)) continue;
                self.sendKeyBlockTo(p.address, p.port, header, now_ms) catch {};
            }
        }
    }

    pub fn sendMicroBlockTo(self: *P2PDaemon, target_ip: [16]u8, target_port: u16, header: *const types.MicroBlockHeader, now_ms: i64) !void {
        _ = now_ms;
        if (self.socket_fd < 0) return error.NotBound;
        if (comptime builtin.os.tag != .linux) return;

        var sa = sockaddr_in6{
            .sin6_family = 10,
            .sin6_port = std.mem.nativeToBig(u16, target_port),
            .sin6_flowinfo = 0,
            .sin6_addr = target_ip,
            .sin6_scope_id = 0,
        };

        if (self.config.ghost_mode) {
            var ghost_buf: [gossip_mod.GHOST_POLICY_PACKET_SIZE]u8 = undefined;
            self.buildGhostMicroBlockEnvelope(header, &ghost_buf);

            _ = std.os.linux.syscall6(
                .sendto,
                @as(usize, @bitCast(@as(isize, self.socket_fd))),
                @intFromPtr(&ghost_buf),
                gossip_mod.GHOST_POLICY_PACKET_SIZE,
                0,
                @intFromPtr(&sa),
                @sizeOf(sockaddr_in6),
            );
        } else {
            const pkt = wire_mod.KaosMicroBlockPacket.fromHeader(header);
            _ = std.os.linux.syscall6(
                .sendto,
                @as(usize, @bitCast(@as(isize, self.socket_fd))),
                @intFromPtr(&pkt),
                wire_mod.DUAL_CADENCE_PACKET_SIZE,
                0,
                @intFromPtr(&sa),
                @sizeOf(sockaddr_in6),
            );
        }
    }

    pub fn broadcastMicroBlock(self: *P2PDaemon, header: *const types.MicroBlockHeader, now_ms: i64) void {
        self.broadcastMicroBlockExcept(header, [_]u8{0} ** 16, 0, now_ms);
    }

    pub fn broadcastMicroBlockExcept(self: *P2PDaemon, header: *const types.MicroBlockHeader, skip_ip: [16]u8, skip_port: u16, now_ms: i64) void {
        self.engine.peer_table.lock.lock();
        defer self.engine.peer_table.lock.unlock();

        for (0..self.engine.peer_table.count) |i| {
            const p = self.engine.peer_table.peers[i];
            if (p.port > 0) {
                if (p.port == skip_port and std.mem.eql(u8, &p.address, &skip_ip)) continue;
                self.sendMicroBlockTo(p.address, p.port, header, now_ms) catch {};
            }
        }
    }

    pub fn pollIncoming(self: *P2PDaemon, now_ms: i64) !?gossip_mod.IngressResult {
        if (self.socket_fd < 0) return error.NotBound;
        if (comptime builtin.os.tag != .linux) return null;

        var buf: [512]u8 align(8) = undefined;
        var src_sa: sockaddr_in6 = undefined;
        var src_len: u32 = @sizeOf(sockaddr_in6);

        const ret = std.os.linux.syscall6(
            .recvfrom,
            @as(usize, @bitCast(@as(isize, self.socket_fd))),
            @intFromPtr(&buf),
            buf.len,
            MSG_DONTWAIT,
            @intFromPtr(&src_sa),
            @intFromPtr(&src_len),
        );

        const signed_ret = @as(isize, @bitCast(ret));
        if (signed_ret <= 0) return null;

        const bytes_read: usize = @intCast(signed_ret);
        const sender_port = std.mem.bigToNative(u16, src_sa.sin6_port);

        return self.handleRawFrame(buf[0..bytes_read], src_sa.sin6_addr, sender_port, now_ms);
    }

    pub fn handleRawFrame(self: *P2PDaemon, frame: []const u8, sender_ip: [16]u8, sender_port: u16, now_ms: i64) ?gossip_mod.IngressResult {
        if (self.config.ghost_mode) {
            // In Ghost Mode: accept 168-byte gossip frames or 256-byte policy/key/micro frames
            if (frame.len == gossip_mod.GHOST_PACKET_SIZE) {
                var decrypted_pkt: gossip_mod.GossipPacket = undefined;
                var seq: u64 = 0;
                gossip_mod.GhostEnvelope.decryptExt(&decrypted_pkt, &seq, frame, self.config.ghost_key) catch {
                    return null; // Silent drop unauthorized or corrupted packet (Poly1305 MAC failure)
                };

                return self.engine.peer_table.processPacketExt(
                    std.mem.asBytes(&decrypted_pkt),
                    sender_ip,
                    sender_port,
                    now_ms,
                    seq,
                );
            } else if (frame.len == gossip_mod.GHOST_POLICY_PACKET_SIZE) {
                var payload_buf: [wire_mod.DUAL_CADENCE_PACKET_SIZE]u8 = undefined;
                var seq: u64 = 0;
                gossip_mod.GhostDualCadenceEnvelope.decryptExt(&payload_buf, &seq, frame, self.config.ghost_key) catch {
                    return null; // Silent drop unauthorized or corrupted packet (Poly1305 MAC failure)
                };

                const magic = std.mem.readInt(u32, payload_buf[0..4], .little);
                if (magic == wire_mod.MAGIC_KAOS) {
                    const decrypted_policy: *const wire_mod.KaawpPolicyPacket = @ptrCast(&payload_buf);
                    // Check peer anti-replay window
                    _ = self.engine.peer_table.addOrUpdatePeerWithSeq(
                        sender_ip,
                        sender_port,
                        decrypted_policy.master_pubkey,
                        self.engine.current_height,
                        self.engine.attractor.step_count,
                        now_ms,
                        false,
                        seq,
                    ) catch |err| switch (err) {
                        error.ReplayDetected => return .DropReplay,
                        error.PeerTableFull => return .PeerTableFull,
                    };

                    // Check hop limit
                    if (decrypted_policy.max_hops == 0 or decrypted_policy.hop_count >= decrypted_policy.max_hops) {
                        return .DropHopLimit;
                    }

                    // Content-Hash Seen Cache Deduplication Check
                    const policy_digest = decrypted_policy.toPolicy().computeDigest();
                    if (self.hasSeenPolicy(&policy_digest)) {
                        return .DropDuplicate;
                    }

                    const verdict = self.engine.submitPolicyPacket(decrypted_policy.*);
                    if (verdict != .Valid) return null;

                    // Write to seen-cache ONLY after Tier 3 cryptographic authentication succeeds
                    self.markPolicySeen(&policy_digest);

                    self.broadcastPolicyExcept(decrypted_policy, sender_ip, sender_port, now_ms);
                    return .AcceptedPolicyRegister;
                } else if (magic == wire_mod.MAGIC_KEY_BLOCK) {
                    const pkt: *const wire_mod.KaosKeyBlockPacket = @ptrCast(&payload_buf);
                    const key_block = pkt.toHeader();

                    _ = self.engine.peer_table.addOrUpdatePeerWithSeq(
                        sender_ip,
                        sender_port,
                        pkt.proposer_pubkey,
                        pkt.epoch_height,
                        self.engine.attractor.step_count,
                        now_ms,
                        false,
                        seq,
                    ) catch |err| switch (err) {
                        error.ReplayDetected => return .DropReplay,
                        error.PeerTableFull => return .PeerTableFull,
                    };

                    self.engine.applyKeyBlock(&key_block) catch return null;

                    self.broadcastKeyBlockExcept(&key_block, sender_ip, sender_port, now_ms);
                    return .AcceptedKeyBlock;
                } else if (magic == wire_mod.MAGIC_MICRO_BLOCK) {
                    const pkt: *const wire_mod.KaosMicroBlockPacket = @ptrCast(&payload_buf);
                    const micro_block = pkt.toHeader();

                    self.engine.applyMicroBlock(&micro_block) catch return null;

                    self.broadcastMicroBlockExcept(&micro_block, sender_ip, sender_port, now_ms);
                    return .AcceptedMicroBlock;
                } else if (magic == wire_mod.MAGIC_GET_WORK) {
                    self.sendWorkTo(sender_ip, sender_port);
                    return .AnsweredGetWork;
                } else {
                    return null;
                }
            } else {
                return null; // Silent drop scanner probe
            }
        } else {
            if (frame.len == gossip_mod.GOSSIP_PACKET_SIZE) {
                return self.engine.peer_table.processPacketExt(
                    frame,
                    sender_ip,
                    sender_port,
                    now_ms,
                    null,
                );
            } else if (frame.len == wire_mod.DUAL_CADENCE_PACKET_SIZE) {
                const magic = std.mem.readInt(u32, frame[0..4], .little);
                if (magic == wire_mod.MAGIC_KAOS) {
                    const pkt: *const wire_mod.KaawpPolicyPacket = @ptrCast(@alignCast(frame.ptr));

                    // Check hop limit
                    if (pkt.max_hops == 0 or pkt.hop_count >= pkt.max_hops) {
                        return .DropHopLimit;
                    }

                    // Content-Hash Seen Cache Deduplication Check
                    const policy_digest = pkt.toPolicy().computeDigest();
                    if (self.hasSeenPolicy(&policy_digest)) {
                        return .DropDuplicate;
                    }

                    const verdict = self.engine.submitPolicyPacket(pkt.*);
                    if (verdict != .Valid) return null;

                    // Write to seen-cache ONLY after Tier 3 cryptographic authentication succeeds
                    self.markPolicySeen(&policy_digest);

                    self.broadcastPolicyExcept(pkt, sender_ip, sender_port, now_ms);
                    return .AcceptedPolicyRegister;
                } else if (magic == wire_mod.MAGIC_KEY_BLOCK) {
                    const pkt: *const wire_mod.KaosKeyBlockPacket = @ptrCast(@alignCast(frame.ptr));
                    const key_block = pkt.toHeader();
                    self.engine.applyKeyBlock(&key_block) catch return null;
                    self.broadcastKeyBlockExcept(&key_block, sender_ip, sender_port, now_ms);
                    return .AcceptedKeyBlock;
                } else if (magic == wire_mod.MAGIC_MICRO_BLOCK) {
                    const pkt: *const wire_mod.KaosMicroBlockPacket = @ptrCast(@alignCast(frame.ptr));
                    const micro_block = pkt.toHeader();
                    self.engine.applyMicroBlock(&micro_block) catch return null;
                    self.broadcastMicroBlockExcept(&micro_block, sender_ip, sender_port, now_ms);
                    return .AcceptedMicroBlock;
                } else if (magic == wire_mod.MAGIC_GET_WORK) {
                    self.sendWorkTo(sender_ip, sender_port);
                    return .AnsweredGetWork;
                } else {
                    return null;
                }
            } else {
                return null;
            }
        }
    }
};
