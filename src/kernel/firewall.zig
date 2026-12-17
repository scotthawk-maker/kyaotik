const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const cpuid = @import("cpuid.zig");

// ============================================================================
// KYAOTIK BARE-METAL IN-KERNEL FIREWALL & INGRESS DEFENSE ENGINE
// Ring 0 Line-Rate SPI, Single Packet Authorization (SPA), and Adaptive Tarpit
// ============================================================================

pub const FirewallMode = enum {
    normal, // Standard line-rate filtering, auto-ban on exploit probes, tarpitting active
    stealth, // Dark Mode: Default DROP (silent, zero RST). Only SPA-authorized IPs pass
    lockdown, // Emergency: Only loopback and the node's own subnet permitted

    pub fn asString(self: FirewallMode) []const u8 {
        return switch (self) {
            .normal => "NORMAL",
            .stealth => "STEALTH_DARK_MODE",
            .lockdown => "LOCKDOWN_CLUSTER_ONLY",
        };
    }
};

pub const BanReason = enum {
    none,
    manual_ban,
    malicious_probe_tarpit,
    syn_flood_detected,
    rate_limit_exceeded,
    spoofed_identity,

    pub fn asString(self: BanReason) []const u8 {
        return switch (self) {
            .none => "NONE",
            .manual_ban => "MANUAL_OPERATOR_BAN",
            .malicious_probe_tarpit => "MALICIOUS_PATH_PROBE",
            .syn_flood_detected => "SYN_FLOOD_SUSPICION",
            .rate_limit_exceeded => "RATE_LIMIT_EXCEEDED",
            .spoofed_identity => "SPOOFED_IP_IDENTITY",
        };
    }
};

pub const IpReputationEntry = struct {
    ip: [4]u8,
    violation_count: u16,
    last_violation_epoch: u64,
    banned_until_epoch: u64,
    reason: BanReason,
};

pub const MAX_TRACKED_IPS: usize = 64;
pub const MAX_ACTIVE_LEASES: usize = 32;
pub const MAX_TRUSTED_KEYS: usize = 8;
pub const MAX_SEEN_NONCES: usize = 64;
pub const VIOLATION_BAN_THRESHOLD: u16 = 3;
pub const VIOLATION_DECAY_EPOCHS: u64 = 1000; // ~150s at 150ms/epoch
pub const AUTO_BAN_EPOCH_DURATION: u64 = 1000; // ~150s at 150ms/epoch
pub const SPA_MAGIC: u32 = 0x5350414B; // 'SPAK' (Single Packet Authorization Knock)
pub const SPA_MAX_EPOCH_SKEW: u64 = 100; // ±100 epochs (~15s) window
pub const MAX_KNOCKS_PER_EPOCH_GLOBAL: u16 = 16;
pub const MAX_KNOCKS_PER_EPOCH_PER_IP: u16 = 4;

pub const SpaKnockPayloadV1 = extern struct {
    magic: u32 align(1),
    version: u8 align(1),
    nonce: u64 align(1),
    target_ip: [4]u8 align(1),
    lease_duration_epochs: u32 align(1),
    sender_pubkey: [32]u8 align(1),
    signature: [64]u8 align(1),
};

pub const SpaKnockPayloadV2 = extern struct {
    magic: u32 align(1),
    version: u8 align(1),
    epoch: u64 align(1),
    nonce: u64 align(1),
    target_ip: [4]u8 align(1),
    lease_duration_epochs: u32 align(1),
    sender_pubkey: [32]u8 align(1),
    signature: [64]u8 align(1),
};

pub const SpaKnockPayload = SpaKnockPayloadV2;

pub const ActiveLease = struct {
    ip: [4]u8,
    authorized_until_epoch: u64,
    pubkey: [32]u8,
    active: bool,
};

pub const FirewallMetrics = struct {
    packets_inspected: u64 = 0,
    packets_allowed: u64 = 0,
    packets_dropped: u64 = 0,
    packets_tarpitted: u64 = 0,
    spa_knocks_received: u64 = 0,
    spa_knocks_verified: u64 = 0,
    spa_knocks_rejected: u64 = 0,
    auto_bans_triggered: u64 = 0,
    manual_bans: u64 = 0,
    // Circadian ingress classification counters (Epoch 76a)
    ambient_pkts: u64 = 0,
    mgmt_pkts: u64 = 0,
    activity_pkts: u64 = 0,
};

pub const LEASE_DURATION_S: u64 = 120;
pub const MAX_MGMT_LEASES: usize = 8;

pub const ManagementLease = struct {
    ip: [4]u8 = [_]u8{0} ** 4,
    until_tsc: u64 = 0,
};

pub const PacketClass = enum(u8) {
    ambient,
    mgmt,
    activity,
};

pub const MGMT_PORT_HTTP: u16 = 8080;
pub const MGMT_PORT_UDP_RPC: u16 = 1337;
pub const MGMT_PORT_UDP_STREAM: u16 = 1339;

/// Zero-heap line-rate packet classifier for circadian accounting (spec §3).
pub fn classifyPacket(
    packet: []const u8,
    local_ip: [4]u8,
    subnet_mask: ?[4]u8,
    is_mgmt_peer: bool,
    http_port: u16,
    udp_rpc_port: u16,
) PacketClass {
    if (packet.len < 14 + 20) return .activity;
    const eth_type = std.mem.readInt(u16, packet[12..14], .big);
    if (eth_type != 0x0800) return .activity;

    const ip_hdr = packet[14..];
    const ihl_words = ip_hdr[0] & 0x0F;
    if (ihl_words < 5) return .activity;
    const ihl_bytes = @as(usize, ihl_words) * 4;
    if (ip_hdr.len < ihl_bytes) return .activity;

    const dst_ip = ip_hdr[16..20][0..4].*;
    const proto = ip_hdr[9];

    // Rule 1: ambient (limited broadcast, subnet broadcast, or multicast 224.0.0.0/4)
    const is_limited_bcast = (dst_ip[0] == 255 and dst_ip[1] == 255 and dst_ip[2] == 255 and dst_ip[3] == 255);
    const is_multicast = (dst_ip[0] >= 224 and dst_ip[0] <= 239);
    var is_subnet_bcast = false;
    if (subnet_mask) |mask| {
        const bcast = [4]u8{
            local_ip[0] | ~mask[0],
            local_ip[1] | ~mask[1],
            local_ip[2] | ~mask[2],
            local_ip[3] | ~mask[3],
        };
        if (ipEqual(dst_ip, bcast)) is_subnet_bcast = true;
    }

    if (is_limited_bcast or is_multicast or is_subnet_bcast) {
        return .ambient;
    }

    // Rule 2: mgmt (TCP port 8080 or UDP port 1337/1339/8080 from active management lease holder)
    if (is_mgmt_peer) {
        const l4_offset = 14 + ihl_bytes;
        if (proto == 6) { // TCP
            if (packet.len >= l4_offset + 4) {
                const dst_port = std.mem.readInt(u16, packet[l4_offset + 2 .. l4_offset + 4][0..2], .big);
                if (dst_port == http_port or dst_port == 8088) return .mgmt;
            }
        } else if (proto == 17) { // UDP
            if (packet.len >= l4_offset + 4) {
                const dst_port = std.mem.readInt(u16, packet[l4_offset + 2 .. l4_offset + 4][0..2], .big);
                if (dst_port == udp_rpc_port or dst_port == http_port or dst_port == MGMT_PORT_UDP_STREAM) return .mgmt;
            }
        }
    }

    // Rule 3: activity
    return .activity;
}

pub const IngressDecision = enum {
    allow,
    drop_banned,
    drop_lockdown,
    drop_stealth_unauthorized,
    tarpit,

    pub fn asString(self: IngressDecision) []const u8 {
        return switch (self) {
            .allow => "ALLOW",
            .drop_banned => "DROP_BANNED",
            .drop_lockdown => "DROP_LOCKDOWN",
            .drop_stealth_unauthorized => "DROP_STEALTH_UNAUTHORIZED",
            .tarpit => "TARPIT_TRAPPED",
        };
    }
};

pub fn ipEqual(a: [4]u8, b: [4]u8) bool {
    return a[0] == b[0] and a[1] == b[1] and a[2] == b[2] and a[3] == b[3];
}

/// Loopback or an IP on the node's own subnet. An unknown (zero) netmask falls back to /24.
pub fn isNodeSubnetIp(ip: [4]u8, node_ip: [4]u8, netmask: [4]u8) bool {
    if (ip[0] == 127 and ip[1] == 0 and ip[2] == 0 and ip[3] == 1) return true;
    const mask = if (std.mem.allEqual(u8, &netmask, 0)) [4]u8{ 255, 255, 255, 0 } else netmask;
    for (ip, node_ip, mask) |a, b, m| {
        if ((a & m) != (b & m)) return false;
    }
    return true;
}

pub const MALICIOUS_PATTERNS = [_][]const u8{
    "/wp-admin",
    "/wp-login",
    "/.env",
    "/phpmyadmin",
    "/pma",
    "/xmlrpc.php",
    "/.git",
    "/cgi-bin",
    "/setup.php",
    "/shell",
    "/admin.php",
    "/actuator",
    "/config.json",
    "/id_rsa",
    "/passwd",
};

fn matchProbePattern(path: []const u8, pattern: []const u8) bool {
    if (pattern.len == 0 or path.len < pattern.len) return false;
    var p_idx: usize = 0;
    while (p_idx + pattern.len <= path.len) : (p_idx += 1) {
        var matched = true;
        var pat_i: usize = 0;
        var path_i: usize = p_idx;
        while (pat_i < pattern.len and path_i < path.len) {
            const pat_c = pattern[pat_i];
            if (pat_c == '.' and path_i + 2 < path.len and path[path_i] == '%' and path[path_i + 1] == '2' and (path[path_i + 2] == 'e' or path[path_i + 2] == 'E')) {
                path_i += 3;
                pat_i += 1;
            } else if (std.ascii.toLower(path[path_i]) == std.ascii.toLower(pat_c)) {
                path_i += 1;
                pat_i += 1;
            } else {
                matched = false;
                break;
            }
        }
        if (matched and pat_i == pattern.len) return true;
    }
    return false;
}

pub fn isMaliciousProbe(path: []const u8) bool {
    for (MALICIOUS_PATTERNS) |pattern| {
        if (matchProbePattern(path, pattern)) return true;
    }
    return false;
}

pub const BareMetalFirewall = struct {
    mode: FirewallMode = .normal,
    tracked_ips: [MAX_TRACKED_IPS]IpReputationEntry = [_]IpReputationEntry{.{
        .ip = [_]u8{ 0, 0, 0, 0 },
        .violation_count = 0,
        .last_violation_epoch = 0,
        .banned_until_epoch = 0,
        .reason = .none,
    }} ** MAX_TRACKED_IPS,
    tracked_count: usize = 0,

    leases: [MAX_ACTIVE_LEASES]ActiveLease = [_]ActiveLease{.{
        .ip = [_]u8{ 0, 0, 0, 0 },
        .authorized_until_epoch = 0,
        .pubkey = [_]u8{0} ** 32,
        .active = false,
    }} ** MAX_ACTIVE_LEASES,
    lease_count: usize = 0,

    trusted_keys: [MAX_TRUSTED_KEYS][32]u8 = [_][32]u8{[_]u8{0} ** 32} ** MAX_TRUSTED_KEYS,
    trusted_key_count: usize = 0,

    seen_nonces: [MAX_SEEN_NONCES]u64 = [_]u64{0} ** MAX_SEEN_NONCES,
    nonce_idx: usize = 0,

    knock_rate_epoch: u64 = 0,
    global_knocks_this_epoch: u16 = 0,
    src_ip_knocks_this_epoch: u16 = 0,
    last_knock_src_ip: [4]u8 = [_]u8{0} ** 4,

    metrics: FirewallMetrics = .{},

    mgmt_leases: [MAX_MGMT_LEASES]ManagementLease = [_]ManagementLease{.{}} ** MAX_MGMT_LEASES,
    mgmt_lease_count: usize = 0,

    pub fn init() BareMetalFirewall {
        return .{};
    }

    /// Notes a management peer with an explicit duration in TSC ticks.
    pub fn noteManagementPeerWithDuration(self: *BareMetalFirewall, ip: [4]u8, now_tsc: u64, duration_tsc: u64) void {
        if (ipEqual(ip, [_]u8{0} ** 4)) return;

        // Check if existing lease for this IP
        for (self.mgmt_leases[0..self.mgmt_lease_count]) |*lease| {
            if (ipEqual(lease.ip, ip)) {
                lease.until_tsc = now_tsc + duration_tsc;
                return;
            }
        }

        // If table has space, append
        if (self.mgmt_lease_count < MAX_MGMT_LEASES) {
            self.mgmt_leases[self.mgmt_lease_count] = .{
                .ip = ip,
                .until_tsc = now_tsc + duration_tsc,
            };
            self.mgmt_lease_count += 1;
            return;
        }

        // If table is full, evict the entry with earliest until_tsc
        var earliest_idx: usize = 0;
        var earliest_until: u64 = self.mgmt_leases[0].until_tsc;
        for (self.mgmt_leases[1..], 1..) |lease, i| {
            if (lease.until_tsc < earliest_until) {
                earliest_until = lease.until_tsc;
                earliest_idx = i;
            }
        }
        self.mgmt_leases[earliest_idx] = .{
            .ip = ip,
            .until_tsc = now_tsc + duration_tsc,
        };
    }

    /// Notes a management peer using calibrated tscHz() and 120s TTL (spec §3).
    pub fn noteManagementPeer(self: *BareMetalFirewall, ip: [4]u8, now_tsc: u64) void {
        const tsc_hz = cpuid.CpuFeatures.tscHz();
        if (tsc_hz == 0) return;
        self.noteManagementPeerWithDuration(ip, now_tsc, LEASE_DURATION_S * tsc_hz);
    }

    /// Checks if an IP holds an active (non-expired) management lease.
    pub fn isManagementPeer(self: *const BareMetalFirewall, ip: [4]u8, now_tsc: u64) bool {
        for (self.mgmt_leases[0..self.mgmt_lease_count]) |lease| {
            if (ipEqual(lease.ip, ip) and lease.until_tsc > now_tsc) {
                return true;
            }
        }
        return false;
    }

    /// Returns count of non-expired management leases.
    pub fn activeMgmtLeasesCount(self: *const BareMetalFirewall, now_tsc: u64) usize {
        var count: usize = 0;
        for (self.mgmt_leases[0..self.mgmt_lease_count]) |lease| {
            if (lease.until_tsc > now_tsc) {
                count += 1;
            }
        }
        return count;
    }

    /// Classifies an ingress packet and increments the corresponding counter (spec §3).
    pub fn classifyAndRecord(
        self: *BareMetalFirewall,
        packet: []const u8,
        local_ip: [4]u8,
        subnet_mask: ?[4]u8,
        now_tsc: u64,
        http_port: u16,
        udp_rpc_port: u16,
    ) PacketClass {
        var is_mgmt = false;
        if (packet.len >= 14 + 20) {
            const src_ip = packet[14 + 12 .. 14 + 16][0..4].*;
            is_mgmt = self.isManagementPeer(src_ip, now_tsc);
        }
        const class = classifyPacket(packet, local_ip, subnet_mask, is_mgmt, http_port, udp_rpc_port);
        switch (class) {
            .ambient => self.metrics.ambient_pkts += 1,
            .mgmt => self.metrics.mgmt_pkts += 1,
            .activity => self.metrics.activity_pkts += 1,
        }
        return class;
    }

    /// Enrolls an operator-pinned trusted Ed25519 public key for SPA authorization
    pub fn addTrustedKey(self: *BareMetalFirewall, pubkey: [32]u8) bool {
        for (self.trusted_keys[0..self.trusted_key_count]) |tk| {
            if (std.mem.eql(u8, &tk, &pubkey)) return true;
        }
        if (self.trusted_key_count >= MAX_TRUSTED_KEYS) return false;
        self.trusted_keys[self.trusted_key_count] = pubkey;
        self.trusted_key_count += 1;
        return true;
    }

    /// Checks if a public key belongs to the trusted operator allowlist
    pub fn isTrustedKey(self: *const BareMetalFirewall, pubkey: [32]u8) bool {
        for (self.trusted_keys[0..self.trusted_key_count]) |tk| {
            if (std.mem.eql(u8, &tk, &pubkey)) return true;
        }
        return false;
    }

    /// Checks if an IP is currently banned
    pub fn isIpBanned(self: *const BareMetalFirewall, ip: [4]u8, current_epoch: u64) bool {
        for (self.tracked_ips[0..self.tracked_count]) |entry| {
            if (ipEqual(entry.ip, ip)) {
                if (entry.banned_until_epoch > current_epoch) {
                    return true;
                }
            }
        }
        return false;
    }

    /// Records a security violation (e.g. probing malicious endpoints)
    pub fn recordViolation(self: *BareMetalFirewall, ip: [4]u8, reason: BanReason, current_epoch: u64) bool {
        var found_idx: ?usize = null;
        for (self.tracked_ips[0..self.tracked_count], 0..) |entry, i| {
            if (ipEqual(entry.ip, ip)) {
                found_idx = i;
                break;
            }
        }

        if (found_idx) |i| {
            var entry = &self.tracked_ips[i];
            // Decay violation count if previous violation was outside decay window
            if (current_epoch > entry.last_violation_epoch and (current_epoch - entry.last_violation_epoch) > VIOLATION_DECAY_EPOCHS) {
                entry.violation_count = 0;
            }
            entry.violation_count += 1;
            entry.last_violation_epoch = current_epoch;
            entry.reason = reason;

            if (entry.violation_count >= VIOLATION_BAN_THRESHOLD) {
                entry.banned_until_epoch = current_epoch + AUTO_BAN_EPOCH_DURATION;
                self.metrics.auto_bans_triggered += 1;
                return true;
            }
            return false;
        }

        // New IP: allocate new slot or reclaim expired slot
        const target_slot = blk: {
            if (self.tracked_count < MAX_TRACKED_IPS) {
                const new_idx = self.tracked_count;
                self.tracked_count += 1;
                break :blk new_idx;
            }
            // 1. Reclaim expired ban slots (manual or auto)
            for (self.tracked_ips[0..self.tracked_count], 0..) |entry, i| {
                if (entry.banned_until_epoch > 0 and entry.banned_until_epoch <= current_epoch) {
                    break :blk i;
                }
            }
            // 2. Reclaim unbanned slots with 0 strikes
            for (self.tracked_ips[0..self.tracked_count], 0..) |entry, i| {
                if (entry.banned_until_epoch == 0 and entry.violation_count == 0) {
                    break :blk i;
                }
            }
            // 3. Evict entry with oldest last_violation_epoch, strictly preserving active manual bans
            var oldest_auto_idx: ?usize = null;
            var oldest_epoch: u64 = std.math.maxInt(u64);
            for (self.tracked_ips[0..self.tracked_count], 0..) |entry, i| {
                const is_active_manual = (entry.reason == .manual_ban and entry.banned_until_epoch > current_epoch);
                if (!is_active_manual and entry.last_violation_epoch < oldest_epoch) {
                    oldest_epoch = entry.last_violation_epoch;
                    oldest_auto_idx = i;
                }
            }
            if (oldest_auto_idx) |idx| break :blk idx;

            // 4. If all are active manual bans, evict the manual ban expiring earliest
            var earliest_idx: usize = 0;
            var earliest_ban: u64 = std.math.maxInt(u64);
            for (self.tracked_ips[0..self.tracked_count], 0..) |entry, i| {
                if (entry.banned_until_epoch < earliest_ban) {
                    earliest_ban = entry.banned_until_epoch;
                    earliest_idx = i;
                }
            }
            break :blk earliest_idx;
        };

        // Fully reset target slot to prevent inheriting previous state
        self.tracked_ips[target_slot] = .{
            .ip = ip,
            .violation_count = 1,
            .last_violation_epoch = current_epoch,
            .banned_until_epoch = 0,
            .reason = reason,
        };
        return false;
    }

    /// Manually ban an IP
    pub fn manualBan(self: *BareMetalFirewall, ip: [4]u8, duration_epochs: u64, current_epoch: u64) void {
        var found_idx: ?usize = null;
        for (self.tracked_ips[0..self.tracked_count], 0..) |entry, i| {
            if (ipEqual(entry.ip, ip)) {
                found_idx = i;
                break;
            }
        }
        const idx = found_idx orelse blk: {
            if (self.tracked_count < MAX_TRACKED_IPS) {
                const new_idx = self.tracked_count;
                self.tracked_count += 1;
                break :blk new_idx;
            }
            // 1. Look for expired ban slot (manual or auto)
            for (self.tracked_ips[0..self.tracked_count], 0..) |entry, i| {
                if (entry.banned_until_epoch > 0 and entry.banned_until_epoch <= current_epoch) {
                    break :blk i;
                }
            }
            // 2. Look for non-manual ban slot with oldest violation
            var oldest_auto_idx: ?usize = null;
            var oldest_epoch: u64 = std.math.maxInt(u64);
            for (self.tracked_ips[0..self.tracked_count], 0..) |entry, i| {
                if (entry.reason != .manual_ban and entry.last_violation_epoch < oldest_epoch) {
                    oldest_epoch = entry.last_violation_epoch;
                    oldest_auto_idx = i;
                }
            }
            if (oldest_auto_idx) |i| break :blk i;

            // 3. Fallback: evict earliest expiring ban
            var evict_idx: usize = 0;
            var earliest_ban: u64 = std.math.maxInt(u64);
            for (self.tracked_ips[0..self.tracked_count], 0..) |entry, i| {
                if (entry.banned_until_epoch < earliest_ban) {
                    earliest_ban = entry.banned_until_epoch;
                    evict_idx = i;
                }
            }
            break :blk evict_idx;
        };

        self.tracked_ips[idx] = .{
            .ip = ip,
            .violation_count = VIOLATION_BAN_THRESHOLD,
            .last_violation_epoch = current_epoch,
            .banned_until_epoch = current_epoch + duration_epochs,
            .reason = .manual_ban,
        };
        self.metrics.manual_bans += 1;
    }

    /// Unban an IP
    pub fn unbanIp(self: *BareMetalFirewall, ip: [4]u8) bool {
        for (self.tracked_ips[0..self.tracked_count], 0..) |entry, i| {
            if (ipEqual(entry.ip, ip)) {
                self.tracked_ips[i].banned_until_epoch = 0;
                self.tracked_ips[i].violation_count = 0;
                self.tracked_ips[i].reason = .none;
                return true;
            }
        }
        return false;
    }

    /// Checks if IP has an active SPA lease
    pub fn isSpaAuthorized(self: *const BareMetalFirewall, ip: [4]u8, current_epoch: u64) bool {
        for (self.leases[0..self.lease_count]) |lease| {
            if (lease.active and ipEqual(lease.ip, ip)) {
                if (lease.authorized_until_epoch > current_epoch) {
                    return true;
                }
            }
        }
        return false;
    }

    /// Verifies and processes Single Packet Authorization knock.
    /// Binds target_ip strictly to packet source IP (src_ip).
    /// Enforces trusted operator public key, anti-replay nonce cache, and timestamp window.
    pub fn processSpaKnock(self: *BareMetalFirewall, raw_bytes: []const u8, src_ip: [4]u8, current_epoch: u64) bool {
        self.metrics.spa_knocks_received += 1;

        if (raw_bytes.len < @sizeOf(SpaKnockPayloadV2)) {
            self.metrics.spa_knocks_rejected += 1;
            return false;
        }

        const magic = std.mem.readInt(u32, raw_bytes[0..4][0..4], .little);
        if (magic != SPA_MAGIC) {
            self.metrics.spa_knocks_rejected += 1;
            return false;
        }

        const version = raw_bytes[4];
        // Strictly require version 2 (V1 with no timestamp/epoch dropped per security audit)
        if (version != 2) {
            self.metrics.spa_knocks_rejected += 1;
            return false;
        }

        const knock: *const SpaKnockPayloadV2 = @ptrCast(@alignCast(raw_bytes.ptr));

        // Reject nonce 0 outright (cannot be replayed or bypass zero-initialized cache)
        if (knock.nonce == 0) {
            self.metrics.spa_knocks_rejected += 1;
            return false;
        }

        // Epoch timestamp skew check (±SPA_MAX_EPOCH_SKEW epochs)
        const epoch_diff = if (knock.epoch > current_epoch)
            knock.epoch - current_epoch
        else
            current_epoch - knock.epoch;
        if (epoch_diff > SPA_MAX_EPOCH_SKEW) {
            self.metrics.spa_knocks_rejected += 1;
            return false;
        }

        // S3: Source-IP Binding - target_ip MUST match the packet's source IP
        if (!ipEqual(knock.target_ip, src_ip)) {
            self.metrics.spa_knocks_rejected += 1;
            return false;
        }

        // Pre-Verification Rate Limiting: Prevent CPU DoS via Ed25519 signature flood
        if (current_epoch != self.knock_rate_epoch) {
            self.knock_rate_epoch = current_epoch;
            self.global_knocks_this_epoch = 0;
            self.src_ip_knocks_this_epoch = 0;
            self.last_knock_src_ip = src_ip;
        }

        if (self.global_knocks_this_epoch >= MAX_KNOCKS_PER_EPOCH_GLOBAL) {
            self.metrics.spa_knocks_rejected += 1;
            return false; // Global knock budget exceeded
        }

        if (ipEqual(self.last_knock_src_ip, src_ip)) {
            if (self.src_ip_knocks_this_epoch >= MAX_KNOCKS_PER_EPOCH_PER_IP) {
                self.metrics.spa_knocks_rejected += 1;
                return false; // Per-source knock budget exceeded
            }
            self.src_ip_knocks_this_epoch += 1;
        } else {
            self.last_knock_src_ip = src_ip;
            self.src_ip_knocks_this_epoch = 1;
        }
        self.global_knocks_this_epoch += 1;

        // S1: Operator-Pinned Trusted Public Key Check
        if (!self.isTrustedKey(knock.sender_pubkey)) {
            self.metrics.spa_knocks_rejected += 1;
            return false;
        }

        // S2: Anti-Replay Nonce Cache
        for (self.seen_nonces) |sn| {
            if (sn != 0 and sn == knock.nonce) {
                self.metrics.spa_knocks_rejected += 1;
                return false; // Replayed knock
            }
        }

        // Verify Ed25519 signature
        const pk = Ed25519.PublicKey.fromBytes(knock.sender_pubkey) catch {
            self.metrics.spa_knocks_rejected += 1;
            return false;
        };
        const sig = Ed25519.Signature.fromBytes(knock.signature);
        const signed_len = 4 + 1 + 8 + 8 + 4 + 4; // 29 bytes: magic(4) + ver(1) + epoch(8) + nonce(8) + target_ip(4) + dur(4)
        sig.verify(raw_bytes[0..signed_len], pk) catch {
            self.metrics.spa_knocks_rejected += 1;
            return false;
        };

        // Record nonce to prevent reuse
        self.seen_nonces[self.nonce_idx] = knock.nonce;
        self.nonce_idx = (self.nonce_idx + 1) % MAX_SEEN_NONCES;

        // Signature verified! Punch dynamic lease
        // S5: Clamp lease duration (min 10 epochs, max 2000 epochs ~= 5 minutes)
        const lease_duration = if (knock.lease_duration_epochs == 0) 400 else @min(knock.lease_duration_epochs, 2000);
        const expires_at = current_epoch + lease_duration;

        // S4: Reclaim expired leases before evicting active leases
        var target_slot: ?usize = null;
        for (self.leases[0..self.lease_count], 0..) |lease, i| {
            if (lease.active and ipEqual(lease.ip, knock.target_ip)) {
                target_slot = i;
                break;
            }
        }

        if (target_slot == null) {
            for (self.leases[0..self.lease_count], 0..) |lease, i| {
                if (!lease.active or lease.authorized_until_epoch <= current_epoch) {
                    target_slot = i;
                    break;
                }
            }
        }

        if (target_slot == null and self.lease_count < MAX_ACTIVE_LEASES) {
            target_slot = self.lease_count;
            self.lease_count += 1;
        }

        const slot_idx = target_slot orelse blk: {
            var soonest_idx: usize = 0;
            var earliest_expiry: u64 = std.math.maxInt(u64);
            for (self.leases[0..self.lease_count], 0..) |lease, i| {
                if (lease.authorized_until_epoch < earliest_expiry) {
                    earliest_expiry = lease.authorized_until_epoch;
                    soonest_idx = i;
                }
            }
            break :blk soonest_idx;
        };

        self.leases[slot_idx] = .{
            .ip = knock.target_ip,
            .authorized_until_epoch = expires_at,
            .pubkey = knock.sender_pubkey,
            .active = true,
        };

        self.metrics.spa_knocks_verified += 1;
        return true;
    }

    /// Line-Rate Ingress Packet Filter: Evaluates an incoming packet in <20 CPU cycles
    pub fn inspectIngress(self: *BareMetalFirewall, src_ip: [4]u8, path: []const u8, current_epoch: u64, node_ip: [4]u8, netmask: [4]u8) IngressDecision {
        self.metrics.packets_inspected += 1;

        // 1. Check if IP is banned
        if (self.isIpBanned(src_ip, current_epoch)) {
            self.metrics.packets_dropped += 1;
            return .drop_banned;
        }

        // 2. Peers on the node's own subnet are always trusted
        if (isNodeSubnetIp(src_ip, node_ip, netmask)) {
            self.metrics.packets_allowed += 1;
            return .allow;
        }

        // 3. In Lockdown Mode: Drop all traffic from outside the node's subnet
        if (self.mode == .lockdown) {
            self.metrics.packets_dropped += 1;
            return .drop_lockdown;
        }

        // 4. In Stealth Mode: Default DROP unless IP holds an active SPA lease
        if (self.mode == .stealth) {
            if (!self.isSpaAuthorized(src_ip, current_epoch)) {
                self.metrics.packets_dropped += 1;
                return .drop_stealth_unauthorized;
            }
        }

        // 5. Tarpit Inspection: Check for malicious scanner paths
        if (path.len > 0 and isMaliciousProbe(path)) {
            _ = self.recordViolation(src_ip, .malicious_probe_tarpit, current_epoch);
            self.metrics.packets_tarpitted += 1;
            return .tarpit;
        }

        self.metrics.packets_allowed += 1;
        return .allow;
    }

    /// Moving Target Defense: Computes chaotic rendezvous port from Clifford Attractor
    pub fn computeChaoticPort(base_port: u16, attr_x: i64, attr_y: i64) u16 {
        const combined = @as(u64, @bitCast(@as(i64, attr_x ^ attr_y)));
        const offset: u16 = @truncate(combined % 1000); // 0..999
        if (base_port > 65535 - 999) {
            return base_port - offset;
        }
        return base_port + offset;
    }
};

pub var global_firewall: BareMetalFirewall = .{};
