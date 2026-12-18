const std = @import("std");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");
const cpuid = @import("cpuid.zig");

// ============================================================================
// 1. ETHERNET FRAMING & CRC-32 FCS SPECIFICATION (IEEE 802.3)
// ============================================================================

pub const MacAddress = [6]u8;

pub const EthernetHeader = extern struct {
    dest_mac: MacAddress,
    src_mac: MacAddress,
    ethertype: u16, // Big-endian (e.g. 0x0800 IPv4, 0x86DD IPv6, 0x1337 Kyaotik)

    pub fn fromSlice(slice: []const u8) ?*align(1) const EthernetHeader {
        if (slice.len < @sizeOf(EthernetHeader)) return null;
        return @ptrCast(slice.ptr);
    }
};

pub const ETHERTYPE_IPV4: u16 = 0x0800;
pub const ETHERTYPE_IPV6: u16 = 0x86DD;
pub const ETHERTYPE_ARP: u16 = 0x0806;
pub const ETHERTYPE_KAOS: u16 = 0x1337;

pub const IP_PROTO_ICMP: u8 = 1;
pub const IP_PROTO_TCP: u8 = 6;
pub const IP_PROTO_UDP: u8 = 17;

/// Strict 20-Byte IPv4 Header (RFC 791)
pub const Ipv4Header = extern struct {
    ver_ihl: u8 = 0x45, // IPv4 (0x40) + 5 dwords IHL (0x05)
    dscp_ecn: u8 = 0,
    total_length: u16, // Big-endian
    identification: u16 = 0,
    flags_fragment: u16 = std.mem.nativeToBig(u16, 0x4000), // Don't Fragment (DF) in network byte order
    ttl: u8 = 64,
    protocol: u8 = IP_PROTO_UDP,
    header_checksum: u16 = 0,
    src_ip: [4]u8,
    dst_ip: [4]u8,

    pub fn initDefault(src: [4]u8, dst: [4]u8, total_len: u16, proto: u8) Ipv4Header {
        return .{
            .ver_ihl = 0x45,
            .dscp_ecn = 0,
            .total_length = std.mem.nativeToBig(u16, total_len),
            .identification = 0,
            .flags_fragment = std.mem.nativeToBig(u16, 0x4000),
            .ttl = 64,
            .protocol = proto,
            .header_checksum = 0,
            .src_ip = src,
            .dst_ip = dst,
        };
    }

    pub fn calculateChecksum(self: *align(1) const Ipv4Header) u16 {
        var hdr_copy = self.*;
        hdr_copy.header_checksum = 0;
        const bytes: *const [20]u8 = @ptrCast(&hdr_copy);
        return computeInternetChecksum(bytes);
    }

    pub fn fromSlice(slice: []const u8) ?*align(1) const Ipv4Header {
        if (slice.len < @sizeOf(Ipv4Header)) return null;
        return @ptrCast(slice.ptr);
    }
};

/// Strict 40-Byte Fixed IPv6 Header (RFC 8200)
pub const Ipv6Header = extern struct {
    ver_tc_flow: u32, // Version (4b = 6) + Traffic Class (8b) + Flow Label (20b)
    payload_length: u16, // Big-endian (excludes 40-byte IPv6 header)
    next_header: u8, // 17 = UDP, 6 = TCP, 58 = ICMPv6
    hop_limit: u8 = 64,
    src_ip: [16]u8,
    dst_ip: [16]u8,

    pub fn initDefault(src: [16]u8, dst: [16]u8, payload_len: u16, next_proto: u8) Ipv6Header {
        return .{
            .ver_tc_flow = std.mem.nativeToBig(u32, 0x60000000), // Version 6
            .payload_length = std.mem.nativeToBig(u16, payload_len),
            .next_header = next_proto,
            .hop_limit = 64,
            .src_ip = src,
            .dst_ip = dst,
        };
    }

    pub fn fromSlice(slice: []const u8) ?*align(1) const Ipv6Header {
        if (slice.len < @sizeOf(Ipv6Header)) return null;
        return @ptrCast(slice.ptr);
    }
};

/// Strict 8-Byte UDP Datagram Header (RFC 768)
pub const UdpHeader = extern struct {
    src_port: u16, // Big-endian
    dst_port: u16, // Big-endian
    length: u16, // Big-endian (Header + Payload)
    checksum: u16 = 0,

    pub fn initDefault(src_p: u16, dst_p: u16, payload_len: u16) UdpHeader {
        return .{
            .src_port = std.mem.nativeToBig(u16, src_p),
            .dst_port = std.mem.nativeToBig(u16, dst_p),
            .length = std.mem.nativeToBig(u16, @as(u16, 8) + payload_len),
            .checksum = 0,
        };
    }

    pub fn fromSlice(slice: []const u8) ?*align(1) const UdpHeader {
        if (slice.len < @sizeOf(UdpHeader)) return null;
        return @ptrCast(slice.ptr);
    }
};

/// RFC 1071 Standard Internet Checksum Calculation with odd-byte right-padding
pub fn computeInternetChecksum(data: []const u8) u16 {
    var sum: u32 = 0;
    var i: usize = 0;
    while (i + 1 < data.len) : (i += 2) {
        const word = std.mem.readInt(u16, data[i..][0..2], .big);
        sum += word;
    }
    if (i < data.len) {
        // RFC 1071 Section 4.1: If odd octet, pad on right with zero to form 16-bit word
        sum += @as(u32, data[i]) << 8;
    }
    while ((sum >> 16) != 0) {
        sum = (sum & 0xFFFF) + (sum >> 16);
    }
    return @truncate(~sum);
}

pub fn computeIpv4Checksum(header_bytes: []const u8) u16 {
    return computeInternetChecksum(header_bytes);
}

/// Computes RFC 768 UDP Checksum over IPv4 pseudo-header, UDP header, and payload
pub fn computeUdpIpv4Checksum(src_ip: [4]u8, dst_ip: [4]u8, udp_header: *align(1) const UdpHeader, payload: []const u8) u16 {
    var sum: u32 = 0;
    // Pseudo-header: Src IP (2x u16)
    sum += std.mem.readInt(u16, src_ip[0..2], .big);
    sum += std.mem.readInt(u16, src_ip[2..4], .big);
    // Pseudo-header: Dst IP (2x u16)
    sum += std.mem.readInt(u16, dst_ip[0..2], .big);
    sum += std.mem.readInt(u16, dst_ip[2..4], .big);
    // Pseudo-header: Zero (1B) + Protocol 17 (1B) -> 0x0011
    sum += IP_PROTO_UDP;
    // Pseudo-header: UDP Length
    sum += std.mem.bigToNative(u16, udp_header.length);

    // UDP Header: src_port, dst_port, length (checksum field treated as 0)
    sum += std.mem.bigToNative(u16, udp_header.src_port);
    sum += std.mem.bigToNative(u16, udp_header.dst_port);
    sum += std.mem.bigToNative(u16, udp_header.length);

    // Payload
    var i: usize = 0;
    while (i + 1 < payload.len) : (i += 2) {
        sum += std.mem.readInt(u16, payload[i..][0..2], .big);
    }
    if (i < payload.len) {
        sum += @as(u32, payload[i]) << 8;
    }

    while ((sum >> 16) != 0) {
        sum = (sum & 0xFFFF) + (sum >> 16);
    }
    const res: u16 = @truncate(~sum);
    return if (res == 0) 0xFFFF else res;
}

/// Computes RFC 8200 UDP Checksum over IPv6 pseudo-header, UDP header, and payload.
/// Mandatory in IPv6. If checksum computes to 0, it must be transmitted as 0xFFFF.
pub fn computeUdpIpv6Checksum(src_ip: [16]u8, dst_ip: [16]u8, udp_header: *align(1) const UdpHeader, payload: []const u8) u16 {
    var sum: u32 = 0;
    // Pseudo-header: Src IPv6 (8x u16)
    var i: usize = 0;
    while (i < 16) : (i += 2) {
        sum += std.mem.readInt(u16, src_ip[i..][0..2], .big);
    }
    // Pseudo-header: Dst IPv6 (8x u16)
    i = 0;
    while (i < 16) : (i += 2) {
        sum += std.mem.readInt(u16, dst_ip[i..][0..2], .big);
    }
    // Upper-Layer Packet Length (u32 big-endian in RFC 8200 pseudo-header)
    const udp_len: u32 = std.mem.bigToNative(u16, udp_header.length);
    sum += (udp_len >> 16);
    sum += (udp_len & 0xFFFF);

    // Zero (3 bytes) + Next Header (1 byte, 17) -> 0x0011
    sum += IP_PROTO_UDP;

    // UDP Header: src_port, dst_port, length
    sum += std.mem.bigToNative(u16, udp_header.src_port);
    sum += std.mem.bigToNative(u16, udp_header.dst_port);
    sum += std.mem.bigToNative(u16, udp_header.length);

    // Payload
    i = 0;
    while (i + 1 < payload.len) : (i += 2) {
        sum += std.mem.readInt(u16, payload[i..][0..2], .big);
    }
    if (i < payload.len) {
        sum += @as(u32, payload[i]) << 8;
    }

    while ((sum >> 16) != 0) {
        sum = (sum & 0xFFFF) + (sum >> 16);
    }
    const res: u16 = @truncate(~sum);
    return if (res == 0) 0xFFFF else res;
}

pub fn formatMac(mac: MacAddress, buf: *[18]u8) []const u8 {
    return std.fmt.bufPrint(buf, "{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}", .{
        mac[0], mac[1], mac[2], mac[3], mac[4], mac[5],
    }) catch "00:00:00:00:00:00";
}

/// Computes standard IEEE 802.3 Ethernet Frame Check Sequence (CRC-32)
pub fn computeFcs(payload: []const u8) u32 {
    return std.hash.Crc32.hash(payload);
}

pub const DeviceStats = struct {
    tx_packets: u64,
    rx_packets: u64,
    tx_bytes: u64,
    rx_bytes: u64,
};

// ============================================================================
// 1b. RFC 826 ADDRESS RESOLUTION PROTOCOL (ARP) SPECIFICATION
// ============================================================================

pub const ARP_OPCODE_REQUEST: u16 = 1;
pub const ARP_OPCODE_REPLY: u16 = 2;
pub const ARP_HW_ETHERNET: u16 = 1;

pub const ArpHeader = extern struct {
    hw_type: u16 = std.mem.nativeToBig(u16, ARP_HW_ETHERNET),
    proto_type: u16 = std.mem.nativeToBig(u16, ETHERTYPE_IPV4),
    hw_len: u8 = 6,
    proto_len: u8 = 4,
    opcode: u16, // Big-endian (1 = Request, 2 = Reply)
    sender_mac: MacAddress,
    sender_ip: [4]u8,
    target_mac: MacAddress,
    target_ip: [4]u8,

    pub fn fromSlice(slice: []const u8) ?*align(1) const ArpHeader {
        if (slice.len < @sizeOf(ArpHeader)) return null;
        return @ptrCast(slice.ptr);
    }
};

/// Returns the sender MAC if `frame` is an ARP Reply from `target_ip` (gateway resolution).
pub fn parseArpReply(frame: []const u8, target_ip: [4]u8) ?MacAddress {
    if (frame.len < 42) return null;
    const eth = EthernetHeader.fromSlice(frame) orelse return null;
    if (std.mem.bigToNative(u16, eth.ethertype) != ETHERTYPE_ARP) return null;
    const arp = ArpHeader.fromSlice(frame[14..]) orelse return null;
    if (std.mem.bigToNative(u16, arp.opcode) != ARP_OPCODE_REPLY) return null;
    if (arp.hw_len != 6 or arp.proto_len != 4) return null;
    if (!std.mem.eql(u8, &arp.sender_ip, &target_ip)) return null;
    return arp.sender_mac;
}

/// Builds an Ethernet + IPv4 + UDP frame (with UDP checksum) around `payload`.
pub fn buildUdpIpv4Frame(
    src_mac: MacAddress,
    dst_mac: MacAddress,
    src_ip: [4]u8,
    dst_ip: [4]u8,
    src_port: u16,
    dst_port: u16,
    payload: []const u8,
    out_frame: []u8,
) !usize {
    const total_ip_len = 20 + 8 + payload.len;
    const total_frame_len = 14 + total_ip_len;
    if (out_frame.len < total_frame_len or total_ip_len > 0xFFFF) return error.BufferTooSmall;

    const eth: *align(1) EthernetHeader = @ptrCast(out_frame[0..14].ptr);
    eth.* = .{ .dest_mac = dst_mac, .src_mac = src_mac, .ethertype = std.mem.nativeToBig(u16, ETHERTYPE_IPV4) };

    var ip_hdr = Ipv4Header.initDefault(src_ip, dst_ip, @intCast(total_ip_len), IP_PROTO_UDP);
    ip_hdr.header_checksum = std.mem.nativeToBig(u16, ip_hdr.calculateChecksum());
    @memcpy(out_frame[14..34], std.mem.asBytes(&ip_hdr));

    var udp_hdr = UdpHeader.initDefault(src_port, dst_port, @intCast(payload.len));
    udp_hdr.checksum = std.mem.nativeToBig(u16, computeUdpIpv4Checksum(src_ip, dst_ip, &udp_hdr, payload));
    @memcpy(out_frame[34..42], std.mem.asBytes(&udp_hdr));

    @memcpy(out_frame[42..total_frame_len], payload);
    return total_frame_len;
}

pub const UdpDatagram = struct {
    src_ip: [4]u8,
    dst_ip: [4]u8,
    src_port: u16,
    dst_port: u16,
    payload: []const u8,
};

/// Parses an Ethernet + IPv4 + UDP frame (any IHL). Returns null for anything else or for
/// lengths that do not fit the frame.
pub fn parseUdpIpv4Frame(frame: []const u8) ?UdpDatagram {
    if (frame.len < 14 + 20 + 8) return null;
    const eth = EthernetHeader.fromSlice(frame) orelse return null;
    if (std.mem.bigToNative(u16, eth.ethertype) != ETHERTYPE_IPV4) return null;
    const ip = Ipv4Header.fromSlice(frame[14..]) orelse return null;
    if ((ip.ver_ihl >> 4) != 4 or ip.protocol != IP_PROTO_UDP) return null;
    const ihl_bytes = @as(usize, ip.ver_ihl & 0x0F) * 4;
    if (ihl_bytes < 20) return null;
    const ip_total_len = std.mem.bigToNative(u16, ip.total_length);
    if (ip_total_len < ihl_bytes + 8 or frame.len < 14 + @as(usize, ip_total_len)) return null;

    const udp_off = 14 + ihl_bytes;
    const udp_len = std.mem.readInt(u16, frame[udp_off + 4 ..][0..2], .big);
    if (udp_len < 8 or udp_len > ip_total_len - ihl_bytes) return null;
    return .{
        .src_ip = ip.src_ip,
        .dst_ip = ip.dst_ip,
        .src_port = std.mem.readInt(u16, frame[udp_off..][0..2], .big),
        .dst_port = std.mem.readInt(u16, frame[udp_off + 2 ..][0..2], .big),
        .payload = frame[udp_off + 8 .. udp_off + udp_len],
    };
}

/// Builds a 42-byte RFC 826 ARP Request Ethernet frame
pub fn buildArpRequest(sender_mac: MacAddress, sender_ip: [4]u8, target_ip: [4]u8) [42]u8 {
    var frame: [42]u8 = undefined;
    const eth: *align(1) EthernetHeader = @ptrCast(frame[0..14].ptr);
    eth.* = .{
        .dest_mac = [_]u8{0xFF} ** 6,
        .src_mac = sender_mac,
        .ethertype = std.mem.nativeToBig(u16, ETHERTYPE_ARP),
    };
    const arp: *align(1) ArpHeader = @ptrCast(frame[14..42].ptr);
    arp.* = .{
        .hw_type = std.mem.nativeToBig(u16, ARP_HW_ETHERNET),
        .proto_type = std.mem.nativeToBig(u16, ETHERTYPE_IPV4),
        .hw_len = 6,
        .proto_len = 4,
        .opcode = std.mem.nativeToBig(u16, ARP_OPCODE_REQUEST),
        .sender_mac = sender_mac,
        .sender_ip = sender_ip,
        .target_mac = [_]u8{0x00} ** 6,
        .target_ip = target_ip,
    };
    return frame;
}

/// One-shot ARP learning cache (8 entries, ring replace): the periodic NTP resync
/// sends from the serving loop, which cannot block on ARP, so handleArpPacket
/// remembers the sender MAC/IP of every well-formed request or reply here.
pub const ArpCacheEntry = struct { ip: [4]u8, mac: [6]u8 };
var arp_cache: [8]ArpCacheEntry = undefined;
var arp_cache_len: usize = 0;
var arp_cache_next: usize = 0;

fn arpCacheLearn(ip: [4]u8, mac: [6]u8) void {
    if (std.mem.eql(u8, &ip, &[_]u8{ 0, 0, 0, 0 })) return;
    for (arp_cache[0..arp_cache_len]) |*e| {
        if (std.mem.eql(u8, &e.ip, &ip)) {
            @memcpy(&e.mac, &mac);
            return;
        }
    }
    if (arp_cache_len < arp_cache.len) {
        arp_cache[arp_cache_len] = .{ .ip = ip, .mac = mac };
        arp_cache_len += 1;
    } else {
        arp_cache[arp_cache_next] = .{ .ip = ip, .mac = mac };
        arp_cache_next = (arp_cache_next + 1) % arp_cache.len;
    }
}

/// Looks up a MAC learned by handleArpPacket (or stored by a blocking resolution).
pub fn arpCacheLookup(ip: [4]u8) ?[6]u8 {
    for (arp_cache[0..arp_cache_len]) |e| {
        if (std.mem.eql(u8, &e.ip, &ip)) return e.mac;
    }
    return null;
}

/// Stores a MAC resolved by other means (e.g. the blocking boot-time ARP) into the cache.
pub fn arpCacheStore(ip: [4]u8, mac: [6]u8) void {
    arpCacheLearn(ip, mac);
}

/// Evaluates an incoming packet; if it is an ARP Request for local_ip, generates a 42-byte ARP Reply frame.
pub fn handleArpPacket(packet: []const u8, local_mac: MacAddress, local_ip: [4]u8) ?[42]u8 {
    if (packet.len < 42) return null;
    const eth = EthernetHeader.fromSlice(packet) orelse return null;
    if (std.mem.bigToNative(u16, eth.ethertype) != ETHERTYPE_ARP) return null;

    const arp = ArpHeader.fromSlice(packet[14..]) orelse return null;
    if (std.mem.bigToNative(u16, arp.hw_type) != ARP_HW_ETHERNET) return null;
    if (std.mem.bigToNative(u16, arp.proto_type) != ETHERTYPE_IPV4) return null;
    if (arp.hw_len != 6 or arp.proto_len != 4) return null;
    // Learn the sender's MAC only from packets addressed to us (RFC 826 merge rule),
    // so a broadcast for another host cannot plant an entry.
    if (std.mem.eql(u8, &arp.target_ip, &local_ip)) arpCacheLearn(arp.sender_ip, arp.sender_mac);
    if (std.mem.bigToNative(u16, arp.opcode) != ARP_OPCODE_REQUEST) return null;

    if (!std.mem.eql(u8, &arp.target_ip, &local_ip)) return null;

    var reply: [42]u8 = undefined;
    const rep_eth: *align(1) EthernetHeader = @ptrCast(reply[0..14].ptr);
    rep_eth.* = .{
        .dest_mac = arp.sender_mac,
        .src_mac = local_mac,
        .ethertype = std.mem.nativeToBig(u16, ETHERTYPE_ARP),
    };
    const rep_arp: *align(1) ArpHeader = @ptrCast(reply[14..42].ptr);
    rep_arp.* = .{
        .hw_type = std.mem.nativeToBig(u16, ARP_HW_ETHERNET),
        .proto_type = std.mem.nativeToBig(u16, ETHERTYPE_IPV4),
        .hw_len = 6,
        .proto_len = 4,
        .opcode = std.mem.nativeToBig(u16, ARP_OPCODE_REPLY),
        .sender_mac = local_mac,
        .sender_ip = local_ip,
        .target_mac = arp.sender_mac,
        .target_ip = arp.sender_ip,
    };
    return reply;
}

/// Broadcasts a Gratuitous ARP announcement to instantly update switch MAC tables and client ARP caches.
pub fn sendGratuitousArp(drv: anytype, mac: MacAddress, ip: [4]u8) void {
    var garp_buf: [60]u8 = [_]u8{0} ** 60;
    @memset(garp_buf[0..6], 0xFF);
    @memcpy(garp_buf[6..12], &mac);
    garp_buf[12] = 0x08;
    garp_buf[13] = 0x06;
    garp_buf[14] = 0x00;
    garp_buf[15] = 0x01;
    garp_buf[16] = 0x08;
    garp_buf[17] = 0x00;
    garp_buf[18] = 0x06;
    garp_buf[19] = 0x04;
    garp_buf[20] = 0x00;
    garp_buf[21] = 0x02;
    @memcpy(garp_buf[22..28], &mac);
    @memcpy(garp_buf[28..32], &ip);
    @memset(garp_buf[32..38], 0xFF);
    @memcpy(garp_buf[38..42], &ip);

    for (0..3) |_| {
        drv.sendPacket(&garp_buf) catch {};
    }
}

/// Evaluates an incoming packet; if it is an ICMP Echo Request for local_ip, generates an ICMP Echo Reply.
/// Global ICMP echo-reply budget (fixed window): at most ICMP_ECHO_BURST replies per
/// ICMP_ECHO_WINDOW_MS, so a ping flood cannot monopolise the single-core packet loop or TX.
pub const ICMP_ECHO_BURST: u32 = 20;
pub const ICMP_ECHO_WINDOW_MS: u64 = 100;
pub const IcmpRateLimiter = struct {
    window_start_ms: u64 = 0,
    sent: u32 = 0,
    dropped: u64 = 0,

    pub fn allow(self: *IcmpRateLimiter, now_ms: u64) bool {
        if (now_ms -| self.window_start_ms >= ICMP_ECHO_WINDOW_MS) {
            self.window_start_ms = now_ms;
            self.sent = 0;
        }
        if (self.sent >= ICMP_ECHO_BURST) {
            self.dropped += 1;
            return false;
        }
        self.sent += 1;
        return true;
    }
};
pub var global_icmp_limiter: IcmpRateLimiter = .{};

pub fn handleIcmpPacket(packet: []const u8, local_mac: MacAddress, local_ip: [4]u8, out_pkt: []u8) ?usize {
    if (packet.len < 14 + 20 + 8) return null;
    const eth = EthernetHeader.fromSlice(packet) orelse return null;
    if (std.mem.bigToNative(u16, eth.ethertype) != ETHERTYPE_IPV4) return null;

    const ipv4 = Ipv4Header.fromSlice(packet[14..]) orelse return null;
    if (ipv4.protocol != IP_PROTO_ICMP) return null;
    if (!std.mem.eql(u8, &ipv4.dst_ip, &local_ip)) return null;

    // IPv4 Version must be 4
    if ((ipv4.ver_ihl >> 4) != 4) return null;

    // IHL is in 32-bit words; minimum 5 words (20 bytes), maximum 15 words (60 bytes)
    const ihl_words = ipv4.ver_ihl & 0x0F;
    if (ihl_words < 5) return null;
    const ihl_bytes = @as(usize, ihl_words) * 4;

    const ip_total_len = std.mem.bigToNative(u16, ipv4.total_length);
    // Total length must cover IPv4 header plus at least an 8-byte ICMP header (RFC 792)
    if (ip_total_len < ihl_bytes + 8) return null;
    if (packet.len < 14 + ip_total_len or out_pkt.len < 14 + ip_total_len) return null;

    const icmp_offset = 14 + ihl_bytes;
    const icmp_type = packet[icmp_offset];
    const icmp_code = packet[icmp_offset + 1];

    // Only respond to Echo Request (Type 8, Code 0)
    if (icmp_type != 8 or icmp_code != 0) return null;

    // Copy original packet structure
    @memcpy(out_pkt[0 .. 14 + ip_total_len], packet[0 .. 14 + ip_total_len]);

    // Swap MACs
    @memcpy(out_pkt[0..6], &eth.src_mac);
    @memcpy(out_pkt[6..12], &local_mac);

    // Swap IPs in IPv4 Header
    @memcpy(out_pkt[14 + 12 .. 14 + 16], &local_ip);
    @memcpy(out_pkt[14 + 16 .. 14 + 20], &ipv4.src_ip);

    // Recompute IPv4 Header Checksum
    out_pkt[14 + 10] = 0;
    out_pkt[14 + 11] = 0;
    const ip_csum = computeIpv4Checksum(out_pkt[14 .. 14 + ihl_bytes]);
    std.mem.writeInt(u16, out_pkt[14 + 10 .. 14 + 12][0..2], ip_csum, .big);

    // Modify ICMP: Type 0 (Echo Reply)
    out_pkt[icmp_offset] = 0; // Echo Reply
    out_pkt[icmp_offset + 2] = 0; // Reset checksum
    out_pkt[icmp_offset + 3] = 0;

    const icmp_len = ip_total_len - ihl_bytes;
    const icmp_csum = computeInternetChecksum(out_pkt[icmp_offset .. icmp_offset + icmp_len]);
    std.mem.writeInt(u16, out_pkt[icmp_offset + 2 .. icmp_offset + 4][0..2], icmp_csum, .big);

    return 14 + ip_total_len;
}

/// Processes an incoming IPv4 UDP packet. If destined for local_ip:target_port (default 1337),
/// builds a UDP response frame carrying the given payload.
pub fn handleUdpRpcPacket(
    packet: []const u8,
    out_pkt: []u8,
    local_mac: [6]u8,
    local_ip: [4]u8,
    target_port: u16,
    payload_response: []const u8,
) ?usize {
    if (packet.len < 14 + 20 + 8) return null;
    const eth: *align(1) const EthernetHeader = @ptrCast(packet[0..14].ptr);
    if (std.mem.bigToNative(u16, eth.ethertype) != ETHERTYPE_IPV4) return null;

    const ipv4: *align(1) const Ipv4Header = @ptrCast(packet[14..34].ptr);
    if (ipv4.protocol != IP_PROTO_UDP) return null;
    if (!std.mem.eql(u8, &ipv4.dst_ip, &local_ip)) return null;

    // IPv4 Version must be 4
    if ((ipv4.ver_ihl >> 4) != 4) return null;

    // IHL is in 32-bit words; minimum 5 words (20 bytes)
    const ihl_words = ipv4.ver_ihl & 0x0F;
    if (ihl_words < 5) return null;
    const ihl_bytes = @as(usize, ihl_words) * 4;

    const ip_total_len = std.mem.bigToNative(u16, ipv4.total_length);
    // Total length must cover IPv4 header plus at least an 8-byte UDP header
    if (ip_total_len < ihl_bytes + 8) return null;
    if (packet.len < 14 + ip_total_len) return null;

    const udp_offset = 14 + ihl_bytes;
    const dst_p = std.mem.readInt(u16, packet[udp_offset + 2 .. udp_offset + 4][0..2], .big);
    if (dst_p != target_port) return null;

    const src_p = std.mem.readInt(u16, packet[udp_offset .. udp_offset + 2][0..2], .big);
    const udp_len = std.mem.readInt(u16, packet[udp_offset + 4 .. udp_offset + 6][0..2], .big);
    if (udp_len < 8 or udp_len > ip_total_len - ihl_bytes) return null;

    const udp_total_len = 8 + payload_response.len;
    const total_frame_len = 14 + 20 + udp_total_len;
    if (out_pkt.len < total_frame_len) return null;

    // 1. Ethernet Header (14B)
    @memcpy(out_pkt[0..6], &eth.src_mac);
    @memcpy(out_pkt[6..12], &local_mac);
    out_pkt[12] = 0x08;
    out_pkt[13] = 0x00;

    // 2. IPv4 Header (20B)
    out_pkt[14] = 0x45; // Version 4, IHL 5
    out_pkt[15] = 0x00; // DSCP / ECN
    std.mem.writeInt(u16, out_pkt[16..18][0..2], @intCast(20 + udp_total_len), .big);
    out_pkt[18] = 0x00; // ID
    out_pkt[19] = 0x00;
    out_pkt[20] = 0x40; // Flags: Don't Fragment (DF)
    out_pkt[21] = 0x00;
    out_pkt[22] = 64; // TTL
    out_pkt[23] = IP_PROTO_UDP;
    out_pkt[24] = 0x00; // Checksum placeholder
    out_pkt[25] = 0x00;
    @memcpy(out_pkt[26..30], &local_ip);
    @memcpy(out_pkt[30..34], &ipv4.src_ip);
    const ip_csum = computeIpv4Checksum(out_pkt[14..34]);
    std.mem.writeInt(u16, out_pkt[24..26][0..2], ip_csum, .big);

    // 3. UDP Header (8B)
    std.mem.writeInt(u16, out_pkt[34..36][0..2], target_port, .big); // Src port
    std.mem.writeInt(u16, out_pkt[36..38][0..2], src_p, .big); // Dst port
    std.mem.writeInt(u16, out_pkt[38..40][0..2], @intCast(udp_total_len), .big);
    out_pkt[40] = 0x00; // UDP checksum optional in IPv4 (0x0000 = disabled per RFC 768)
    out_pkt[41] = 0x00;

    // 4. Payload
    @memcpy(out_pkt[42 .. 42 + payload_response.len], payload_response);

    return total_frame_len;
}

// ============================================================================
// 1c. RFC 793 / RFC 9293 TRANSMISSION CONTROL PROTOCOL (TCP) SPECIFICATION
// ============================================================================

pub const TCP_FLAG_FIN: u8 = 0x01;
pub const TCP_FLAG_SYN: u8 = 0x02;
pub const TCP_FLAG_RST: u8 = 0x04;
pub const TCP_FLAG_PSH: u8 = 0x08;
pub const TCP_FLAG_ACK: u8 = 0x10;
pub const TCP_FLAG_URG: u8 = 0x20;
pub const TCP_FLAG_ECE: u8 = 0x40;
pub const TCP_FLAG_CWR: u8 = 0x80;

pub const TcpHeader = extern struct {
    src_port: u16, // Big-endian
    dst_port: u16, // Big-endian
    seq_num: u32, // Big-endian
    ack_num: u32, // Big-endian
    data_offset_res: u8 = 0x50, // Upper 4 bits: header length in 32-bit words (5 = 20B); lower 4: reserved
    flags: u8, // TCP Flags
    window_size: u16, // Big-endian
    checksum: u16 = 0, // Big-endian
    urgent_ptr: u16 = 0, // Big-endian

    pub fn getDataOffsetBytes(self: *align(1) const TcpHeader) usize {
        return @as(usize, self.data_offset_res >> 4) * 4;
    }

    pub fn hasFlag(self: *align(1) const TcpHeader, flag: u8) bool {
        return (self.flags & flag) != 0;
    }

    pub fn fromSlice(slice: []const u8) ?*align(1) const TcpHeader {
        if (slice.len < @sizeOf(TcpHeader)) return null;
        return @ptrCast(slice.ptr);
    }
};

/// Computes RFC 793 TCP Checksum over IPv4 pseudo-header, TCP header, and payload.
pub fn computeTcpIpv4Checksum(src_ip: [4]u8, dst_ip: [4]u8, tcp_header: *align(1) const TcpHeader, payload: []const u8) u16 {
    var sum: u32 = 0;
    // Pseudo-header: Src IP (2x u16)
    sum += std.mem.readInt(u16, src_ip[0..2], .big);
    sum += std.mem.readInt(u16, src_ip[2..4], .big);
    // Pseudo-header: Dst IP (2x u16)
    sum += std.mem.readInt(u16, dst_ip[0..2], .big);
    sum += std.mem.readInt(u16, dst_ip[2..4], .big);
    // Pseudo-header: Zero (1B) + Protocol 6 (1B) -> 0x0006
    sum += IP_PROTO_TCP;
    // Pseudo-header: TCP Length = header len (usually 20) + payload.len
    const tcp_hdr_len = tcp_header.getDataOffsetBytes();
    const total_tcp_len: u16 = @intCast(tcp_hdr_len + payload.len);
    sum += total_tcp_len;

    // TCP Header words:
    sum += std.mem.bigToNative(u16, tcp_header.src_port);
    sum += std.mem.bigToNative(u16, tcp_header.dst_port);
    const seq = std.mem.bigToNative(u32, tcp_header.seq_num);
    sum += @as(u16, @truncate(seq >> 16));
    sum += @as(u16, @truncate(seq & 0xFFFF));
    const ack = std.mem.bigToNative(u32, tcp_header.ack_num);
    sum += @as(u16, @truncate(ack >> 16));
    sum += @as(u16, @truncate(ack & 0xFFFF));

    const offset_and_flags: u16 = (@as(u16, tcp_header.data_offset_res) << 8) | @as(u16, tcp_header.flags);
    sum += offset_and_flags;
    sum += std.mem.bigToNative(u16, tcp_header.window_size);
    // Checksum treated as 0 during computation
    sum += std.mem.bigToNative(u16, tcp_header.urgent_ptr);

    // Options (if header > 20 bytes):
    if (tcp_hdr_len > 20) {
        const raw_hdr: [*]const u8 = @ptrCast(tcp_header);
        var opt_i: usize = 20;
        while (opt_i + 1 < tcp_hdr_len) : (opt_i += 2) {
            sum += std.mem.readInt(u16, raw_hdr[opt_i..][0..2], .big);
        }
    }

    // Payload:
    var i: usize = 0;
    while (i + 1 < payload.len) : (i += 2) {
        sum += std.mem.readInt(u16, payload[i..][0..2], .big);
    }
    if (i < payload.len) {
        sum += @as(u32, payload[i]) << 8;
    }

    while ((sum >> 16) != 0) {
        sum = (sum & 0xFFFF) + (sum >> 16);
    }
    const res: u16 = @truncate(~sum);
    return if (res == 0) 0xFFFF else res;
}

/// Computes RFC 8200 TCP Checksum over IPv6 pseudo-header, TCP header, and payload.
pub fn computeTcpIpv6Checksum(src_ip: [16]u8, dst_ip: [16]u8, tcp_header: *align(1) const TcpHeader, payload: []const u8) u16 {
    var sum: u32 = 0;
    // Pseudo-header: Src IPv6 (8x u16)
    var i: usize = 0;
    while (i < 16) : (i += 2) {
        sum += std.mem.readInt(u16, src_ip[i..][0..2], .big);
    }
    // Pseudo-header: Dst IPv6 (8x u16)
    i = 0;
    while (i < 16) : (i += 2) {
        sum += std.mem.readInt(u16, dst_ip[i..][0..2], .big);
    }
    // Upper-Layer Packet Length (u32 big-endian)
    const tcp_hdr_len = tcp_header.getDataOffsetBytes();
    const total_tcp_len: u32 = @intCast(tcp_hdr_len + payload.len);
    sum += (total_tcp_len >> 16);
    sum += (total_tcp_len & 0xFFFF);

    // Zero (3 bytes) + Next Header (1 byte, 6) -> 0x0006
    sum += IP_PROTO_TCP;

    // TCP Header words:
    sum += std.mem.bigToNative(u16, tcp_header.src_port);
    sum += std.mem.bigToNative(u16, tcp_header.dst_port);
    const seq = std.mem.bigToNative(u32, tcp_header.seq_num);
    sum += @as(u16, @truncate(seq >> 16));
    sum += @as(u16, @truncate(seq & 0xFFFF));
    const ack = std.mem.bigToNative(u32, tcp_header.ack_num);
    sum += @as(u16, @truncate(ack >> 16));
    sum += @as(u16, @truncate(ack & 0xFFFF));

    const offset_and_flags: u16 = (@as(u16, tcp_header.data_offset_res) << 8) | @as(u16, tcp_header.flags);
    sum += offset_and_flags;
    sum += std.mem.bigToNative(u16, tcp_header.window_size);
    sum += std.mem.bigToNative(u16, tcp_header.urgent_ptr);

    // Payload:
    i = 0;
    while (i + 1 < payload.len) : (i += 2) {
        sum += std.mem.readInt(u16, payload[i..][0..2], .big);
    }
    if (i < payload.len) {
        sum += @as(u32, payload[i]) << 8;
    }

    while ((sum >> 16) != 0) {
        sum = (sum & 0xFFFF) + (sum >> 16);
    }
    const res: u16 = @truncate(~sum);
    return if (res == 0) 0xFFFF else res;
}

/// Constructs a complete Ethernet + IPv4 + TCP frame with calculated checksums.
pub fn buildTcpIpv4Packet(
    out: []u8,
    src_mac: MacAddress,
    dst_mac: MacAddress,
    src_ip: [4]u8,
    dst_ip: [4]u8,
    src_port: u16,
    dst_port: u16,
    seq: u32,
    ack: u32,
    flags: u8,
    window: u16,
    payload: []const u8,
) ?usize {
    const is_syn = (flags & TCP_FLAG_SYN) != 0;
    const opt_len: usize = if (is_syn) 4 else 0;
    const tcp_hdr_len: usize = 20 + opt_len;
    const total_len = 14 + 20 + tcp_hdr_len + payload.len;
    if (out.len < total_len) return null;

    // 1. Ethernet Header (14B)
    const eth: *align(1) EthernetHeader = @ptrCast(out[0..14].ptr);
    eth.* = .{
        .dest_mac = dst_mac,
        .src_mac = src_mac,
        .ethertype = std.mem.nativeToBig(u16, ETHERTYPE_IPV4),
    };

    // 2. IPv4 Header (20B)
    const ipv4: *align(1) Ipv4Header = @ptrCast(out[14..34].ptr);
    ipv4.* = Ipv4Header.initDefault(src_ip, dst_ip, @intCast(20 + tcp_hdr_len + payload.len), IP_PROTO_TCP);
    ipv4.header_checksum = std.mem.nativeToBig(u16, ipv4.calculateChecksum());

    // 3. TCP Header (20B)
    const tcp: *align(1) TcpHeader = @ptrCast(out[34..54].ptr);
    tcp.* = .{
        .src_port = std.mem.nativeToBig(u16, src_port),
        .dst_port = std.mem.nativeToBig(u16, dst_port),
        .seq_num = std.mem.nativeToBig(u32, seq),
        .ack_num = std.mem.nativeToBig(u32, ack),
        .data_offset_res = if (is_syn) 0x60 else 0x50, // 6 dwords (24B) or 5 dwords (20B)
        .flags = flags,
        .window_size = std.mem.nativeToBig(u16, window),
        .checksum = 0,
        .urgent_ptr = 0,
    };

    // 3b. TCP Options (MSS = 1460 on SYN)
    if (is_syn) {
        out[54] = 0x02; // Option Kind: MSS
        out[55] = 0x04; // Option Length: 4
        out[56] = 0x05; // MSS = 1460 (0x05B4)
        out[57] = 0xB4;
    }

    // 4. Payload
    if (payload.len > 0) {
        @memcpy(out[34 + tcp_hdr_len .. 34 + tcp_hdr_len + payload.len], payload);
    }

    // 5. TCP Checksum
    tcp.checksum = std.mem.nativeToBig(u16, computeTcpIpv4Checksum(src_ip, dst_ip, tcp, payload));

    return total_len;
}

/// Per-boot ISN secret. It used to be a constant in the source with a per-connection counter as
/// the clock, which made every sequence number predictable (blind spoofing/injection).
var isn_secret: [16]u8 = undefined;
var isn_secret_ready: bool = false;

/// The ISN key, drawn on first use from RDRAND (falling back to the UEFI RNG protocol, then
/// the SHA-256 jitter pool). Single-threaded: only the network poll loop calls it.
fn isnSecret() [16]u8 {
    if (!isn_secret_ready) {
        cpuid.CpuFeatures.fillEntropy(&isn_secret);
        isn_secret_ready = true;
    }
    return isn_secret;
}

/// Last clock tick (TSC / 4000) handed to the ISN generator
var isn_last_tick: u64 = 0;

/// The ISN clock (TSC units, a multiple of 4000). Each call is at least one tick past the last:
/// the raw TSC rolls over a tick only every ~1us, so two SYNs for the same 4-tuple inside one
/// tick got the same ISN, and the TSC is not guaranteed monotonic across cores. Single-threaded
/// like isnSecret().
fn isnClock() u64 {
    const now = cpuid.CpuFeatures.rdtsc() / 4000;
    const tick = if (now > isn_last_tick) now else isn_last_tick + 1;
    isn_last_tick = tick;
    return tick * 4000;
}

/// A fresh ISN for an outgoing connection (per-boot secret, strictly advancing TSC clock)
pub fn nextIsn(src_ip: [4]u8, dst_ip: [4]u8, src_port: u16, dst_port: u16) u32 {
    return generateCryptographicIsn(src_ip, dst_ip, src_port, dst_port, isnSecret(), isnClock());
}

/// RFC 6528 / RFC 9293 Cryptographic Initial Sequence Number (ISN) Generator
/// Uses SipHash-2-4 keyed PRF over 4-tuple plus a clock (callers pass the TSC).
pub fn generateCryptographicIsn(
    src_ip: [4]u8,
    dst_ip: [4]u8,
    src_port: u16,
    dst_port: u16,
    key: [16]u8,
    monotonic_time_ns: u64,
) u32 {
    // 1. Monotonic timer component M (RFC 6528: increments every ~4 microseconds)
    const m_clock: u32 = @truncate(monotonic_time_ns / 4000);

    // 2. Cryptographic PRF F(4-tuple, key) via SipHash-2-4
    var input: [12]u8 = undefined;
    @memcpy(input[0..4], &src_ip);
    @memcpy(input[4..8], &dst_ip);
    input[8] = @truncate(src_port >> 8);
    input[9] = @truncate(src_port);
    input[10] = @truncate(dst_port >> 8);
    input[11] = @truncate(dst_port);

    const siphash = std.crypto.auth.siphash.SipHash64(2, 4);
    var out: [8]u8 = undefined;
    siphash.create(&out, &input, &key);
    const prf_32 = std.mem.readInt(u32, out[0..4], .little);

    // ISN = M + F(4-tuple, key)
    return m_clock +% prf_32;
}

pub const TcpState = enum {
    closed,
    listen,
    syn_sent,
    syn_received,
    established,
    close_wait,
    last_ack,
    fin_wait_1,
    fin_wait_2,
    closing,
    time_wait,
};

pub const TcpConnection = struct {
    state: TcpState = .closed,
    local_mac: MacAddress = [_]u8{0} ** 6,
    remote_mac: MacAddress = [_]u8{0} ** 6,
    local_ip: [4]u8 = [_]u8{0} ** 4,
    remote_ip: [4]u8 = [_]u8{0} ** 4,
    local_port: u16 = 0,
    remote_port: u16 = 0,
    local_seq: u32 = 0x2000,
    remote_seq: u32 = 0,
    rx_buf: [262144]u8 = undefined,
    rx_len: usize = 0,
    /// When set, received payload is appended here instead of the fixed 256 KiB rx_buf,
    /// so a large transfer (e.g. a model blob) can stream into caller DRAM. rx_len still
    /// counts total bytes written. Overflow past the sink is dropped, not wrapped.
    rx_sink: ?[]u8 = null,
    /// Monotonic ms of the last segment for this slot (HttpServer reclaims idle slots by it).
    last_active_ms: u64 = 0,
    /// Optional streaming callback to sink payload directly to storage or custom sink
    stream_fn: ?*const fn (ctx: ?*anyopaque, chunk: []const u8) bool = null,
    stream_ctx: ?*anyopaque = null,

    pub fn absorb(self: *TcpConnection, payload: []const u8) void {
        if (self.stream_fn) |sfn| {
            if (sfn(self.stream_ctx, payload)) {
                self.rx_len += payload.len;
                return;
            }
        }
        const dst = self.rx_sink orelse self.rx_buf[0..];
        if (self.rx_len >= dst.len) return;
        const to_copy = @min(payload.len, dst.len - self.rx_len);
        @memcpy(dst[self.rx_len .. self.rx_len + to_copy], payload[0..to_copy]);
        self.rx_len += to_copy;
    }

    /// The bytes received so far: the streamed sink when one is set, else the
    /// fixed 256 KiB rx_buf. Both hold the request head followed by the body,
    /// so the HTTP layer can parse either the same way.
    pub fn rxBytes(self: *const TcpConnection) []const u8 {
        if (self.rx_sink) |s| return s[0..@min(self.rx_len, s.len)];
        return self.rx_buf[0..self.rx_len];
    }

    /// Moves the bytes received so far into `sink` and streams every further
    /// payload there, so a body that outgrows the fixed rx_buf lands in caller
    /// DRAM. The sink must hold at least the bytes already received.
    pub fn switchToSink(self: *TcpConnection, sink: []u8) bool {
        if (self.rx_len > sink.len) return false;
        @memcpy(sink[0..self.rx_len], self.rx_buf[0..self.rx_len]);
        self.rx_sink = sink;
        return true;
    }

    pub fn initListen(local_mac: MacAddress, local_ip: [4]u8, local_port: u16) TcpConnection {
        return .{
            .state = .listen,
            .local_mac = local_mac,
            .remote_mac = [_]u8{0} ** 6,
            .local_ip = local_ip,
            .remote_ip = [_]u8{0} ** 4,
            .local_port = local_port,
            .remote_port = 0,
            .local_seq = 0x2000,
            .remote_seq = 0,
            .rx_len = 0,
        };
    }

    pub fn initConnect(
        local_mac: MacAddress,
        remote_mac: MacAddress,
        local_ip: [4]u8,
        remote_ip: [4]u8,
        local_port: u16,
        remote_port: u16,
    ) TcpConnection {
        return .{
            .state = .closed,
            .local_mac = local_mac,
            .remote_mac = remote_mac,
            .local_ip = local_ip,
            .remote_ip = remote_ip,
            .local_port = local_port,
            .remote_port = remote_port,
            .local_seq = 0x2000,
            .remote_seq = 0,
            .rx_len = 0,
        };
    }

    pub fn sendSyn(self: *TcpConnection, out_pkt: []u8) ?usize {
        self.local_seq = generateCryptographicIsn(self.local_ip, self.remote_ip, self.local_port, self.remote_port, isnSecret(), isnClock());
        self.state = .syn_sent;
        const syn_len = buildTcpIpv4Packet(
            out_pkt,
            self.local_mac,
            self.remote_mac,
            self.local_ip,
            self.remote_ip,
            self.local_port,
            self.remote_port,
            self.local_seq,
            0,
            TCP_FLAG_SYN,
            65535,
            &[_]u8{},
        );
        self.local_seq +%= 1;
        return syn_len;
    }

    pub fn reset(self: *TcpConnection) void {
        self.state = .listen;
        self.remote_mac = [_]u8{0} ** 6;
        self.remote_ip = [_]u8{0} ** 4;
        self.remote_port = 0;
        self.remote_seq = 0;
        self.rx_len = 0;
        self.rx_sink = null;
        self.stream_fn = null;
        self.stream_ctx = null;
        if (self.local_port == 23) self.local_port = 22;
    }

    /// Processes an incoming Ethernet + IPv4 + TCP packet destined for this connection.
    /// If a response packet needs to be sent (e.g. SYN-ACK, ACK), it is written to out_pkt and returns bytes written.
    pub fn handlePacket(self: *TcpConnection, packet: []const u8, out_pkt: []u8) !?usize {
        if (packet.len < 54) return null; // 14 + 20 + 20
        const eth = EthernetHeader.fromSlice(packet) orelse return null;
        if (std.mem.bigToNative(u16, eth.ethertype) != ETHERTYPE_IPV4) return null;

        const ipv4 = Ipv4Header.fromSlice(packet[14..]) orelse return null;
        if (ipv4.protocol != IP_PROTO_TCP) return null;
        if (!std.mem.eql(u8, &ipv4.dst_ip, &self.local_ip)) return null;

        // RFC 791 Dynamic IHL verification
        const ihl_bytes = @as(usize, ipv4.ver_ihl & 0x0F) * 4;
        if (ihl_bytes < 20 or packet.len < 14 + ihl_bytes + 20) return null;

        // IPv4 Header checksum verification (RFC 791, 0 = offload/loopback bypass)
        if (ipv4.header_checksum != 0 and computeIpv4Checksum(packet[14 .. 14 + ihl_bytes]) != 0) return null;

        const tcp = TcpHeader.fromSlice(packet[14 + ihl_bytes ..]) orelse return null;
        const dst_p = std.mem.bigToNative(u16, tcp.dst_port);
        const is_shell_port = (self.local_port == 22 or self.local_port == 23) and (dst_p == 22 or dst_p == 23);
        if (dst_p != self.local_port and !is_shell_port) return null;

        const src_p = std.mem.bigToNative(u16, tcp.src_port);

        // RFC 793: Enforce strict 4-tuple match if connection is active, but allow new inbound SYN to recycle listening socket
        if (tcp.hasFlag(TCP_FLAG_SYN) and !tcp.hasFlag(TCP_FLAG_ACK) and self.state == .listen) {
            self.reset();
            self.local_port = dst_p;
        } else if (self.state != .listen) {
            if (!std.mem.eql(u8, &ipv4.src_ip, &self.remote_ip)) return null;
            if (src_p != self.remote_port) return null;
        }

        const seq = std.mem.bigToNative(u32, tcp.seq_num);
        const ack = std.mem.bigToNative(u32, tcp.ack_num);
        const ip_total_len = std.mem.bigToNative(u16, ipv4.total_length);
        const tcp_hdr_len = tcp.getDataOffsetBytes();
        if (tcp_hdr_len < 20 or ip_total_len < ihl_bytes + tcp_hdr_len) return null;
        const actual_payload_len = ip_total_len - ihl_bytes - tcp_hdr_len;
        const payload_offset = 14 + ihl_bytes + tcp_hdr_len;
        if (packet.len < payload_offset + actual_payload_len) return null;
        const payload = packet[payload_offset .. payload_offset + actual_payload_len];

        switch (self.state) {
            .syn_sent => {
                if (tcp.hasFlag(TCP_FLAG_SYN) and tcp.hasFlag(TCP_FLAG_ACK)) {
                    if (ack == self.local_seq) {
                        self.remote_mac = eth.src_mac;
                        self.remote_seq = seq +% 1;
                        self.state = .established;

                        const ack_len = buildTcpIpv4Packet(
                            out_pkt,
                            self.local_mac,
                            self.remote_mac,
                            self.local_ip,
                            self.remote_ip,
                            self.local_port,
                            self.remote_port,
                            self.local_seq,
                            self.remote_seq,
                            TCP_FLAG_ACK,
                            65535,
                            &[_]u8{},
                        );
                        return ack_len;
                    }
                }
            },
            .listen => {
                if (tcp.hasFlag(TCP_FLAG_SYN)) {
                    self.remote_mac = eth.src_mac;
                    self.remote_ip = ipv4.src_ip;
                    self.remote_port = src_p;
                    self.remote_seq = seq +% 1;
                    self.local_seq = generateCryptographicIsn(self.remote_ip, self.local_ip, self.remote_port, self.local_port, isnSecret(), isnClock());
                    self.state = .syn_received;

                    const syn_ack_len = buildTcpIpv4Packet(
                        out_pkt,
                        self.local_mac,
                        self.remote_mac,
                        self.local_ip,
                        self.remote_ip,
                        self.local_port,
                        self.remote_port,
                        self.local_seq,
                        self.remote_seq,
                        TCP_FLAG_SYN | TCP_FLAG_ACK,
                        65535,
                        &[_]u8{},
                    );
                    self.local_seq +%= 1;
                    return syn_ack_len;
                }
            },
            .syn_received => {
                if (tcp.hasFlag(TCP_FLAG_RST)) {
                    self.reset();
                    return null;
                }
                // Our SYN-ACK was lost: the client retransmits its SYN. Answer it again.
                if (tcp.hasFlag(TCP_FLAG_SYN) and !tcp.hasFlag(TCP_FLAG_ACK)) {
                    return buildTcpIpv4Packet(out_pkt, self.local_mac, self.remote_mac, self.local_ip, self.remote_ip, self.local_port, self.remote_port, self.local_seq -% 1, self.remote_seq, TCP_FLAG_SYN | TCP_FLAG_ACK, 65535, &[_]u8{});
                }
                if (tcp.hasFlag(TCP_FLAG_ACK)) {
                    if (ack == self.local_seq) {
                        self.state = .established;
                    }
                }
                if (payload.len > 0 and self.state == .established) {
                    self.absorb(payload);
                    self.remote_seq = seq +% @as(u32, @intCast(payload.len));
                }
            },
            .established => {
                if (tcp.hasFlag(TCP_FLAG_RST)) {
                    self.reset();
                    return null;
                }
                const fin_seq_ok = tcp.hasFlag(TCP_FLAG_FIN) and (seq == self.remote_seq or (seq == self.remote_seq +% 1 and payload.len == 0));
                if (seq == self.remote_seq or fin_seq_ok) {
                    if (tcp.hasFlag(TCP_FLAG_FIN)) {
                        if (payload.len > 0) self.absorb(payload);
                        self.remote_seq = seq +% @as(u32, @intCast(payload.len)) +% 1;
                        self.state = .last_ack; // Send FIN|ACK and enter LAST_ACK to prevent zombie leak
                        const fin_ack_len = buildTcpIpv4Packet(
                            out_pkt,
                            self.local_mac,
                            self.remote_mac,
                            self.local_ip,
                            self.remote_ip,
                            self.local_port,
                            self.remote_port,
                            self.local_seq,
                            self.remote_seq,
                            TCP_FLAG_FIN | TCP_FLAG_ACK,
                            65535,
                            &[_]u8{},
                        );
                        self.local_seq +%= 1;
                        return fin_ack_len;
                    } else if (payload.len > 0) {
                        self.absorb(payload);
                        self.remote_seq = seq +% @as(u32, @intCast(payload.len));
                    }
                } else {
                    return self.sendAck(out_pkt);
                }
            },
            .fin_wait_1 => {
                const is_fin = tcp.hasFlag(TCP_FLAG_FIN);
                const is_ack = tcp.hasFlag(TCP_FLAG_ACK) and ack == self.local_seq;
                if (is_fin) {
                    self.remote_seq = seq +% @as(u32, @intCast(payload.len)) +% 1;
                    const ack_len = self.sendAck(out_pkt);
                    self.reset();
                    return ack_len;
                } else if (is_ack) {
                    self.state = .fin_wait_2;
                }
            },
            .fin_wait_2 => {
                if (tcp.hasFlag(TCP_FLAG_FIN)) {
                    self.remote_seq = seq +% @as(u32, @intCast(payload.len)) +% 1;
                    const ack_len = self.sendAck(out_pkt);
                    self.reset();
                    return ack_len;
                }
            },
            .last_ack => {
                if (tcp.hasFlag(TCP_FLAG_FIN)) {
                    self.remote_seq = seq +% @as(u32, @intCast(payload.len)) +% 1;
                    const ack_len = self.sendAck(out_pkt);
                    self.reset();
                    return ack_len;
                }
                if (tcp.hasFlag(TCP_FLAG_ACK)) {
                    if (ack == self.local_seq) {
                        self.reset(); // Clean socket recycling
                    }
                }
            },
            .close_wait => {
                if (tcp.hasFlag(TCP_FLAG_RST)) {
                    self.reset();
                }
            },
            else => {},
        }
        return null;
    }

    /// Sends data payload as PSH|ACK packet over TCP.
    pub fn sendData(self: *TcpConnection, data: []const u8, out_pkt: []u8) ?usize {
        if (self.state != .established and self.state != .close_wait) return null;
        const sent = buildTcpIpv4Packet(
            out_pkt,
            self.local_mac,
            self.remote_mac,
            self.local_ip,
            self.remote_ip,
            self.local_port,
            self.remote_port,
            self.local_seq,
            self.remote_seq,
            TCP_FLAG_PSH | TCP_FLAG_ACK,
            65535,
            data,
        );
        if (sent != null) {
            self.local_seq +%= @as(u32, @intCast(data.len));
        }
        return sent;
    }

    /// Sends a pure ACK packet acknowledging remote data.
    pub fn sendAck(self: *TcpConnection, out_pkt: []u8) ?usize {
        if (self.state == .closed) return null;
        return buildTcpIpv4Packet(
            out_pkt,
            self.local_mac,
            self.remote_mac,
            self.local_ip,
            self.remote_ip,
            self.local_port,
            self.remote_port,
            self.local_seq,
            self.remote_seq,
            TCP_FLAG_ACK,
            65535,
            &[_]u8{},
        );
    }

    /// Sends FIN|ACK packet to close connection.
    pub fn sendFin(self: *TcpConnection, out_pkt: []u8) ?usize {
        const sent = buildTcpIpv4Packet(
            out_pkt,
            self.local_mac,
            self.remote_mac,
            self.local_ip,
            self.remote_ip,
            self.local_port,
            self.remote_port,
            self.local_seq,
            self.remote_seq,
            TCP_FLAG_FIN | TCP_FLAG_ACK,
            65535,
            &[_]u8{},
        );
        if (sent != null) {
            self.local_seq +%= 1;
            if (self.state == .established) {
                self.state = .fin_wait_1;
            } else if (self.state == .close_wait) {
                self.state = .last_ack;
            }
        }
        return sent;
    }
};

pub const NetworkDeviceType = enum {
    intel_e1000,
    intel_i225,
    realtek_rtl8125,
    virtio_net,

    pub fn getSubclassName(self: NetworkDeviceType) []const u8 {
        return switch (self) {
            .intel_e1000 => "intel_e1000",
            .intel_i225 => "intel_i225",
            .realtek_rtl8125 => "realtek_rtl8125",
            .virtio_net => "virtio_net",
        };
    }
};

pub const NetworkVTable = struct {
    send: *const fn (ctx: *anyopaque, packet: []const u8) anyerror!void,
    receive: *const fn (ctx: *anyopaque, dest: []u8) anyerror!?usize,
    getMac: *const fn (ctx: *anyopaque, buf: *[18]u8) []const u8,
    getSpeedMbps: *const fn (ctx: *anyopaque) u32,
    getModelName: *const fn (ctx: *anyopaque) []const u8,
    isLinkUp: *const fn (ctx: *anyopaque) bool,
    getStats: *const fn (ctx: *anyopaque) DeviceStats,
    deinit: *const fn (ctx: *anyopaque) void,
};

pub const NetworkDevice = struct {
    ctx: *anyopaque,
    vtable: *const NetworkVTable,
    device_type: NetworkDeviceType,
    name: [16]u8 = [_]u8{0} ** 16,
    name_len: u8 = 0,

    pub fn initCustom(ctx: *anyopaque, vtable: *const NetworkVTable, dev_type: NetworkDeviceType, ifname: []const u8) NetworkDevice {
        var dev = NetworkDevice{
            .ctx = ctx,
            .vtable = vtable,
            .device_type = dev_type,
            .name_len = @truncate(@min(ifname.len, 16)),
        };
        @memcpy(dev.name[0..dev.name_len], ifname[0..dev.name_len]);
        return dev;
    }

    pub fn getName(self: *const NetworkDevice) []const u8 {
        return self.name[0..self.name_len];
    }

    pub fn send(self: *const NetworkDevice, packet: []const u8) !void {
        return self.vtable.send(self.ctx, packet);
    }

    pub fn receive(self: *const NetworkDevice, dest: []u8) !?usize {
        return self.vtable.receive(self.ctx, dest);
    }

    pub fn getMac(self: *const NetworkDevice, buf: *[18]u8) []const u8 {
        return self.vtable.getMac(self.ctx, buf);
    }

    pub fn getSpeedMbps(self: *const NetworkDevice) u32 {
        return self.vtable.getSpeedMbps(self.ctx);
    }

    pub fn getModelName(self: *const NetworkDevice) []const u8 {
        return self.vtable.getModelName(self.ctx);
    }

    pub fn isLinkUp(self: *const NetworkDevice) bool {
        return self.vtable.isLinkUp(self.ctx);
    }

    pub fn getStats(self: *const NetworkDevice) DeviceStats {
        return self.vtable.getStats(self.ctx);
    }

    pub fn deinit(self: *NetworkDevice) void {
        self.vtable.deinit(self.ctx);
    }
};

// ============================================================================
// 3. INTEL 82540EM / I225-V DRIVER FAMILY
// ============================================================================

pub const REG_CTRL: usize = 0x0000;
pub const REG_STATUS: usize = 0x0008;
pub const REG_EERD: usize = 0x0014;
pub const REG_CTRL_EXT: usize = 0x0018;
pub const REG_ICR: usize = 0x00C0;
pub const REG_IMS: usize = 0x00D0;
pub const REG_RCTL: usize = 0x0100;
pub const REG_TCTL: usize = 0x0400;
pub const REG_TIPG: usize = 0x0410;

pub const CTRL_EXT_DRV_LOAD: u32 = 1 << 28; // Driver Loaded (Claims ownership from Intel ME/AMT)

pub const REG_RDBAL: usize = 0x2800;
pub const REG_RDBAH: usize = 0x2804;
pub const REG_RDLEN: usize = 0x2808;
pub const REG_RDH: usize = 0x2810;
pub const REG_RDT: usize = 0x2818;

pub const REG_TDBAL: usize = 0x3800;
pub const REG_TDBAH: usize = 0x3804;
pub const REG_TDLEN: usize = 0x3808;
pub const REG_TDH: usize = 0x3810;
pub const REG_TDT: usize = 0x3818;

pub const REG_RAL0: usize = 0x5400;
pub const REG_RAH0: usize = 0x5404;

pub const CTRL_SLU: u32 = 1 << 6;
pub const CTRL_RST: u32 = 1 << 26;

pub const STATUS_FD: u32 = 1 << 0;
pub const STATUS_LU: u32 = 1 << 1;
pub const STATUS_SPEED_1000: u32 = 2 << 6;

pub const RCTL_EN: u32 = 1 << 1;
pub const RCTL_SBP: u32 = 1 << 2;
pub const RCTL_UPE: u32 = 1 << 3;
pub const RCTL_MPE: u32 = 1 << 4;
pub const RCTL_LBM_MAC: u32 = 1 << 6;
pub const RCTL_BAM: u32 = 1 << 15;
pub const RCTL_BSIZE_2048: u32 = 0 << 16;
pub const RCTL_SECRC: u32 = 1 << 26;

pub const TCTL_EN: u32 = 1 << 1;
pub const TCTL_PSP: u32 = 1 << 3;
pub const TCTL_CT: u32 = 0x0F << 4;
pub const TCTL_COLD: u32 = 0x40 << 12;

pub const TX_CMD_EOP: u8 = 1 << 0;
pub const TX_CMD_IFCS: u8 = 1 << 1;
pub const TX_CMD_RS: u8 = 1 << 3;

pub const TX_STATUS_DD: u8 = 1 << 0;
pub const RX_STATUS_DD: u8 = 1 << 0;
pub const RX_STATUS_EOP: u8 = 1 << 1;

pub const RING_SIZE: usize = 256;
pub const PACKET_BUFFER_SIZE: usize = 2048;

pub const IntelVariant = enum {
    e1000_82540em,
    e1000e_82574l,
    i211_at,
    i225_v,
    i226_v,

    pub fn fromDeviceId(device_id: u16) IntelVariant {
        return switch (device_id) {
            0x100E, 0x1004, 0x100F => .e1000_82540em,
            0x1539, 0x1533 => .i211_at,
            0x15F2, 0x15F3 => .i225_v,
            0x125B, 0x125C, 0x125D => .i226_v,
            else => .e1000e_82574l,
        };
    }

    pub fn getModelName(self: IntelVariant) []const u8 {
        return switch (self) {
            .e1000_82540em => "Intel 82540EM Gigabit Ethernet",
            .e1000e_82574l => "Intel 82574L Gigabit Network Connection",
            .i211_at => "Intel I211 Gigabit Network Connection",
            .i225_v => "Intel I225-V 2.5G Ethernet Controller",
            .i226_v => "Intel I226-V 2.5G Ethernet Controller",
        };
    }

    pub fn getSpeedMbps(self: IntelVariant) u32 {
        return switch (self) {
            .e1000_82540em, .e1000e_82574l, .i211_at => 1000,
            .i225_v, .i226_v => 2500,
        };
    }

    pub fn getSubclass(self: IntelVariant) []const u8 {
        return switch (self) {
            .e1000_82540em, .e1000e_82574l, .i211_at => "intel_e1000",
            .i225_v, .i226_v => "intel_i225",
        };
    }
};

pub const RxDesc = extern struct {
    buffer_addr: u64,
    length: u16,
    checksum: u16,
    status: u8,
    errors: u8,
    special: u16,
};

pub const TxDesc = extern struct {
    buffer_addr: u64,
    length: u16,
    cso: u8,
    cmd: u8,
    status: u8,
    css: u8,
    special: u16,
};

pub const E1000Driver = struct {
    allocator: std.mem.Allocator,
    bar0_base: u64,
    mac_addr: MacAddress,
    is_simulated: bool,
    loopback_enabled: bool,
    variant: IntelVariant = .e1000_82540em,

    rx_ring: []align(4096) RxDesc,
    tx_ring: []align(4096) TxDesc,
    rx_buffers: []u8,
    tx_buffers: []u8,

    rx_head: u16 = 0,
    rx_tail: u16 = 0,
    tx_head: u16 = 0,
    tx_tail: u16 = 0,

    tx_packets: u64 = 0,
    rx_packets: u64 = 0,
    tx_errors: u64 = 0,
    tx_bytes: u64 = 0,
    rx_bytes: u64 = 0,

    link_up_count: u64 = 0,
    link_down_count: u64 = 0,
    recoveries: u64 = 0,
    last_link_change_ms: u64 = 0,
    link_sm: LinkStateMachine = .{},

    pub fn init(allocator: std.mem.Allocator, bar0: u64, simulated: bool) !E1000Driver {
        return initVariant(allocator, bar0, simulated, .e1000_82540em);
    }

    pub fn initVariant(allocator: std.mem.Allocator, bar0: u64, simulated: bool, variant: IntelVariant) !E1000Driver {
        const default_mac: MacAddress = [_]u8{ 0x52, 0x54, 0x00, 0x12, 0x34, 0x56 };

        const rx_desc_ring = try allocator.alignedAlloc(RxDesc, .fromByteUnits(4096), RING_SIZE);
        const tx_desc_ring = try allocator.alignedAlloc(TxDesc, .fromByteUnits(4096), RING_SIZE);

        const rx_bufs = try allocator.alloc(u8, RING_SIZE * PACKET_BUFFER_SIZE);
        const tx_bufs = try allocator.alloc(u8, RING_SIZE * PACKET_BUFFER_SIZE);

        @memset(rx_bufs, 0);
        @memset(tx_bufs, 0);

        for (rx_desc_ring, 0..) |*desc, idx| {
            const buf_ptr = @intFromPtr(rx_bufs.ptr) + idx * PACKET_BUFFER_SIZE;
            desc.* = .{
                .buffer_addr = buf_ptr,
                .length = 0,
                .checksum = 0,
                .status = 0,
                .errors = 0,
                .special = 0,
            };
        }

        for (tx_desc_ring) |*desc| {
            desc.* = .{
                .buffer_addr = 0,
                .length = 0,
                .cso = 0,
                .cmd = 0,
                .status = TX_STATUS_DD,
                .css = 0,
                .special = 0,
            };
        }

        var driver = E1000Driver{
            .allocator = allocator,
            .bar0_base = bar0,
            .mac_addr = default_mac,
            .is_simulated = simulated,
            .loopback_enabled = simulated,
            .variant = variant,
            .rx_ring = rx_desc_ring,
            .tx_ring = tx_desc_ring,
            .rx_buffers = rx_bufs,
            .tx_buffers = tx_bufs,
            .rx_head = 0,
            .rx_tail = @truncate(RING_SIZE - 1),
            .tx_head = 0,
            .tx_tail = 0,
        };

        if (!simulated) {
            driver.initHardware();
        }

        return driver;
    }

    pub fn deinit(self: *E1000Driver) void {
        self.allocator.free(self.rx_ring);
        self.allocator.free(self.tx_ring);
        self.allocator.free(self.rx_buffers);
        self.allocator.free(self.tx_buffers);
    }

    pub fn writeReg(self: *const E1000Driver, offset: usize, value: u32) void {
        if (self.is_simulated) return;
        const reg_ptr: *volatile u32 = @ptrFromInt(self.bar0_base + offset);
        reg_ptr.* = value;
    }

    pub fn readReg(self: *const E1000Driver, offset: usize) u32 {
        if (self.is_simulated) {
            if (offset == REG_STATUS) {
                return STATUS_LU | STATUS_FD | STATUS_SPEED_1000;
            }
            return 0;
        }
        const reg_ptr: *volatile u32 = @ptrFromInt(self.bar0_base + offset);
        return reg_ptr.*;
    }

    fn initHardware(self: *E1000Driver) void {
        if (self.variant == .e1000_82540em) {
            self.writeReg(REG_CTRL, CTRL_RST);
            var i: usize = 0;
            while (i < 10000) : (i += 1) {
                std.atomic.spinLoopHint();
            }
            self.writeReg(REG_CTRL, CTRL_SLU);
        } else {
            // Physical Intel e1000e / 82579LM controller reset
            const curr_ctrl = self.readReg(REG_CTRL);
            self.writeReg(REG_CTRL, curr_ctrl | CTRL_RST);
            // Delay at least 5ms after reset assertion per Intel 82579LM spec §4.1
            var rst_delay: usize = 0;
            while (rst_delay < 2_000_000) : (rst_delay += 1) {
                std.atomic.spinLoopHint();
            }
            var i: usize = 0;
            while (i < 50000) : (i += 1) {
                if ((self.readReg(REG_CTRL) & CTRL_RST) == 0) break;
                std.atomic.spinLoopHint();
            }
        }

        // Check if physical hardware / BIOS pre-initialized RAL0 and RAH0 with factory MAC
        var hw_low = self.readReg(REG_RAL0);
        var hw_high = self.readReg(REG_RAH0);
        var attempts: usize = 0;
        while (attempts < 20000 and ((hw_high & (@as(u32, 1) << 31)) == 0 or hw_low == 0 or hw_low == 0xFFFFFFFF)) : (attempts += 1) {
            std.atomic.spinLoopHint();
            hw_low = self.readReg(REG_RAL0);
            hw_high = self.readReg(REG_RAH0);
        }

        if ((hw_high & (@as(u32, 1) << 31)) != 0 and hw_low != 0 and hw_low != 0xFFFFFFFF) {
            self.mac_addr[0] = @truncate(hw_low);
            self.mac_addr[1] = @truncate(hw_low >> 8);
            self.mac_addr[2] = @truncate(hw_low >> 16);
            self.mac_addr[3] = @truncate(hw_low >> 24);
            self.mac_addr[4] = @truncate(hw_high);
            self.mac_addr[5] = @truncate(hw_high >> 8);
        } else {
            // Physical fallback: no factory MAC readable, so use a locally administered unicast MAC
            // (02:xx:xx:xx:xx:xx) from the TSC. ponytail: new MAC each boot, persist it if DHCP churn matters.
            if (self.variant != .e1000_82540em) {
                const r = cpuid.CpuFeatures.rdtsc() *% 0x9E3779B97F4A7C15;
                self.mac_addr = [_]u8{ 0x02, @truncate(r >> 24), @truncate(r >> 32), @truncate(r >> 40), @truncate(r >> 48), @truncate(r >> 56) };
            }
            const low_mac = @as(u32, self.mac_addr[0]) |
                (@as(u32, self.mac_addr[1]) << 8) |
                (@as(u32, self.mac_addr[2]) << 16) |
                (@as(u32, self.mac_addr[3]) << 24);
            const high_mac = @as(u32, self.mac_addr[4]) |
                (@as(u32, self.mac_addr[5]) << 8) |
                (@as(u32, 1) << 31);

            self.writeReg(REG_RAL0, low_mac);
            self.writeReg(REG_RAH0, high_mac);
        }

        const rx_base = @intFromPtr(self.rx_ring.ptr);
        self.writeReg(REG_RDBAL, @truncate(rx_base));
        self.writeReg(REG_RDBAH, @truncate(rx_base >> 32));
        self.writeReg(REG_RDLEN, @truncate(RING_SIZE * @sizeOf(RxDesc)));
        self.writeReg(REG_RDH, 0);
        self.writeReg(REG_RDT, @truncate(RING_SIZE - 1));

        const tx_base = @intFromPtr(self.tx_ring.ptr);
        self.writeReg(REG_TDBAL, @truncate(tx_base));
        self.writeReg(REG_TDBAH, @truncate(tx_base >> 32));
        self.writeReg(REG_TDLEN, @truncate(RING_SIZE * @sizeOf(TxDesc)));
        self.writeReg(REG_TDH, 0);
        self.writeReg(REG_TDT, 0);

        const rctl_flags = RCTL_EN | RCTL_UPE | RCTL_MPE | RCTL_BAM | RCTL_BSIZE_2048 | RCTL_SECRC |
            (if (self.loopback_enabled) RCTL_LBM_MAC else 0);
        self.writeReg(REG_RCTL, rctl_flags);

        const tctl_flags = TCTL_EN | TCTL_PSP | TCTL_CT | TCTL_COLD;
        self.writeReg(REG_TCTL, tctl_flags);
        self.writeReg(REG_TIPG, 0x0060200A);

        // Disable interrupts for line-rate polling mode and clear pending
        self.writeReg(0x00D8, 0xFFFFFFFF);
        _ = self.readReg(REG_ICR);

        // Notify Intel Management Engine (ME/AMT) that host OS driver has loaded
        // and claims full ownership of the network stack (disables ME TCP RST filtering on port 8080)
        const ctrl_ext = self.readReg(REG_CTRL_EXT);
        self.writeReg(REG_CTRL_EXT, ctrl_ext | CTRL_EXT_DRV_LOAD);
    }

    pub fn sendPacket(self: *E1000Driver, payload: []const u8) !void {
        if (payload.len > PACKET_BUFFER_SIZE) {
            self.tx_errors += 1;
            return error.PacketTooLarge;
        }

        const slot = self.tx_tail;
        const desc = &self.tx_ring[slot];

        const tx_buf_offset = @as(usize, slot) * PACKET_BUFFER_SIZE;
        const tx_buf = self.tx_buffers[tx_buf_offset .. tx_buf_offset + payload.len];
        @memcpy(tx_buf, payload);

        @as(*volatile u64, &desc.buffer_addr).* = @intFromPtr(tx_buf.ptr);
        @as(*volatile u16, &desc.length).* = @truncate(payload.len);
        @as(*volatile u8, &desc.cmd).* = TX_CMD_EOP | TX_CMD_IFCS | TX_CMD_RS;
        @as(*volatile u8, &desc.status).* = 0;

        self.tx_tail = @truncate((@as(usize, self.tx_tail) + 1) % RING_SIZE);
        self.writeReg(REG_TDT, self.tx_tail);

        self.tx_packets += 1;
        self.tx_bytes += payload.len;

        if (self.is_simulated and self.loopback_enabled) {
            try self.simulateRxLoopback(payload);
            desc.status = TX_STATUS_DD;
        }
    }

    pub fn receivePacket(self: *E1000Driver, dest: []u8) !?usize {
        const slot = self.rx_head;
        const desc = &self.rx_ring[slot];

        const status = @as(*const volatile u8, &desc.status).*;
        if ((status & RX_STATUS_DD) == 0) return null;

        // The device-reported length indexes a 2048-byte slot: never trust it past the slot or
        // the caller's buffer. Oversize frames are dropped but the descriptor is still recycled,
        // so one bad frame cannot stall the RX ring.
        const pkt_len: usize = @as(*const volatile u16, &desc.length).*;
        const accept = pkt_len <= PACKET_BUFFER_SIZE and pkt_len <= dest.len;
        if (accept) {
            const rx_buf_offset = @as(usize, slot) * PACKET_BUFFER_SIZE;
            @memcpy(dest[0..pkt_len], self.rx_buffers[rx_buf_offset .. rx_buf_offset + pkt_len]);
        }

        @as(*volatile u8, &desc.status).* = 0;
        @as(*volatile u16, &desc.length).* = 0;

        self.rx_head = @truncate((@as(usize, self.rx_head) + 1) % RING_SIZE);
        self.rx_tail = slot;
        self.writeReg(REG_RDT, slot);
        if (!accept) return null;

        self.rx_packets += 1;
        self.rx_bytes += pkt_len;

        return pkt_len;
    }

    fn simulateRxLoopback(self: *E1000Driver, payload: []const u8) !void {
        const slot = self.rx_head;
        const desc = &self.rx_ring[slot];

        const rx_buf_offset = @as(usize, slot) * PACKET_BUFFER_SIZE;
        const rx_buf = self.rx_buffers[rx_buf_offset .. rx_buf_offset + payload.len];
        @memcpy(rx_buf, payload);

        desc.length = @truncate(payload.len);
        desc.status = RX_STATUS_DD | RX_STATUS_EOP;
    }

    pub fn getMacString(self: *const E1000Driver, buf: *[18]u8) []const u8 {
        return formatMac(self.mac_addr, buf);
    }

    pub fn isLinkUp(self: *const E1000Driver) bool {
        return (self.readReg(REG_STATUS) & STATUS_LU) != 0;
    }

    pub fn disablePause(self: *const E1000Driver) bool {
        _ = self;
        return false;
    }

    pub fn clearPauseAdvert(self: *const E1000Driver) bool {
        _ = self;
        return false;
    }

    pub fn rearm(self: *E1000Driver) void {
        _ = self;
    }

    pub fn asNetworkDevice(self: *E1000Driver, ifname: []const u8) NetworkDevice {
        const vtable = struct {
            const vt = NetworkVTable{
                .send = sendAdapter,
                .receive = receiveAdapter,
                .getMac = getMacAdapter,
                .getSpeedMbps = getSpeedAdapter,
                .getModelName = getModelAdapter,
                .isLinkUp = isLinkUpAdapter,
                .getStats = getStatsAdapter,
                .deinit = deinitAdapter,
            };

            fn sendAdapter(ctx: *anyopaque, pkt: []const u8) anyerror!void {
                const drv: *E1000Driver = @ptrCast(@alignCast(ctx));
                return drv.sendPacket(pkt);
            }
            fn receiveAdapter(ctx: *anyopaque, dest: []u8) anyerror!?usize {
                const drv: *E1000Driver = @ptrCast(@alignCast(ctx));
                return drv.receivePacket(dest);
            }
            fn getMacAdapter(ctx: *anyopaque, buf: *[18]u8) []const u8 {
                const drv: *E1000Driver = @ptrCast(@alignCast(ctx));
                return drv.getMacString(buf);
            }
            fn getSpeedAdapter(ctx: *anyopaque) u32 {
                const drv: *E1000Driver = @ptrCast(@alignCast(ctx));
                return drv.variant.getSpeedMbps();
            }
            fn getModelAdapter(ctx: *anyopaque) []const u8 {
                const drv: *E1000Driver = @ptrCast(@alignCast(ctx));
                return drv.variant.getModelName();
            }
            fn isLinkUpAdapter(ctx: *anyopaque) bool {
                const drv: *E1000Driver = @ptrCast(@alignCast(ctx));
                return (drv.readReg(REG_STATUS) & STATUS_LU) != 0;
            }
            fn getStatsAdapter(ctx: *anyopaque) DeviceStats {
                const drv: *E1000Driver = @ptrCast(@alignCast(ctx));
                return .{
                    .tx_packets = drv.tx_packets,
                    .rx_packets = drv.rx_packets,
                    .tx_bytes = drv.tx_bytes,
                    .rx_bytes = drv.rx_bytes,
                };
            }
            fn deinitAdapter(ctx: *anyopaque) void {
                const drv: *E1000Driver = @ptrCast(@alignCast(ctx));
                drv.deinit();
            }
        };

        const dev_type: NetworkDeviceType = if (self.variant == .i225_v or self.variant == .i226_v)
            .intel_i225
        else
            .intel_e1000;

        return NetworkDevice.initCustom(self, &vtable.vt, dev_type, ifname);
    }
};

// ============================================================================
// 4. REALTEK RTL8169 / RTL8125 (2.5GbE) DRIVER
// ============================================================================

pub const RTL_REG_IDR0: usize = 0x00; // MAC Address Bytes 0-3
pub const RTL_REG_IDR4: usize = 0x04; // MAC Address Bytes 4-5
pub const RTL_REG_TNPDS: usize = 0x20; // Transmit Normal Priority Descriptors (64-bit)
pub const RTL_REG_INT_CFG0_8125: usize = 0x34; // Interrupt Config 0 (RTL8125 2.5GbE)
pub const RTL_REG_CMD: usize = 0x37; // Command Register
pub const RTL_REG_TPPOLL: usize = 0x38; // Transmit Priority Polling (RTL8168/8169)
pub const RTL_REG_IMR_8125: usize = 0x38; // 32-bit Interrupt Mask Register (RTL8125 2.5GbE)
pub const RTL_REG_IMR: usize = 0x3C; // 16-bit Interrupt Mask Register (RTL8168/8169)
pub const RTL_REG_ISR_8125: usize = 0x3C; // 32-bit Interrupt Status Register (RTL8125 2.5GbE)
pub const RTL_REG_ISR: usize = 0x3E; // 16-bit Interrupt Status Register (RTL8168/8169)
pub const RTL_REG_TCR: usize = 0x40; // Transmit Configuration Register
pub const RTL_REG_RCR: usize = 0x44; // Receive Configuration Register
pub const RTL_REG_TPPOLL_8125: usize = 0x90; // Transmit Priority Polling (RTL8125 2.5GbE)
pub const RTL_REG_GPHY_OCP: usize = 0xB8; // PHY OCP access window (RTL8168G+/8125), Linux r8169 GPHY_OCP
pub const RTL_REG_PHYSTATUS: usize = 0x6C; // bit1 link, bit5 RxFlowCtrl, bit6 TxFlowCtrl (resolved pause)
pub const RTL_REG_RMS: usize = 0xDA; // Rx Max Packet Size
pub const RTL_REG_RDSAR: usize = 0xE4; // Receive Descriptor Start Address (64-bit)

pub const RTL_CMD_RESET: u8 = 1 << 4;
pub const RTL_CMD_RX_EN: u8 = 1 << 3;
pub const RTL_CMD_TX_EN: u8 = 1 << 2;

pub const RTL_DESC_OWN: u32 = 1 << 31; // 1 = NIC owns, 0 = CPU owns
pub const RTL_DESC_EOR: u32 = 1 << 30; // End of Ring
pub const RTL_DESC_FS: u32 = 1 << 29; // First Segment
pub const RTL_DESC_LS: u32 = 1 << 28; // Last Segment
pub const RTL_DESC_LEN_MASK: u32 = 0x3FFF; // Max 16383 bytes

pub const LinkAction = enum {
    none,
    link_down,
    recover,
};

pub const LinkSample = struct {
    up: bool,
    time_ms: u64,
};

pub const LinkStateMachine = struct {
    link_is_up: bool = true,
    link_up_count: u64 = 0,
    link_down_count: u64 = 0,
    recoveries: u64 = 0,
    last_link_change_ms: u64 = 0,

    pub fn update(self: *LinkStateMachine, sample_up: bool, time_ms: u64) LinkAction {
        if (self.link_is_up and !sample_up) {
            self.link_is_up = false;
            self.link_down_count += 1;
            self.last_link_change_ms = time_ms;
            return .link_down;
        } else if (!self.link_is_up and sample_up) {
            self.link_is_up = true;
            self.link_up_count += 1;
            self.recoveries += 1;
            self.last_link_change_ms = time_ms;
            return .recover;
        }
        return .none;
    }
};

pub fn runLinkTransitionSequence(initial_up: bool, samples: []const LinkSample) struct {
    link_up_count: u64,
    link_down_count: u64,
    recoveries: u64,
    last_link_change_ms: u64,
    action: LinkAction,
} {
    var sm = LinkStateMachine{ .link_is_up = initial_up };
    var act: LinkAction = .none;
    for (samples) |s| {
        act = sm.update(s.up, s.time_ms);
    }
    return .{
        .link_up_count = sm.link_up_count,
        .link_down_count = sm.link_down_count,
        .recoveries = sm.recoveries,
        .last_link_change_ms = sm.last_link_change_ms,
        .action = act,
    };
}

/// Realtek 16-byte hardware descriptor (Section 5.3)
pub const RealtekDesc = extern struct {
    opts1: u32,
    opts2: u32,
    buffer_addr: u64,
};

pub const RealtekDriver = struct {
    allocator: std.mem.Allocator,
    bar0_base: u64,
    mac_addr: MacAddress,
    is_simulated: bool,
    loopback_enabled: bool,
    is_2_5gbe: bool = true,

    rx_ring: []align(4096) RealtekDesc,
    tx_ring: []align(4096) RealtekDesc,
    rx_buffers: []u8,
    tx_buffers: []u8,

    rx_head: u16 = 0,
    tx_tail: u16 = 0,

    tx_packets: u64 = 0,
    rx_packets: u64 = 0,
    tx_errors: u64 = 0,
    tx_bytes: u64 = 0,
    rx_bytes: u64 = 0,

    link_up_count: u64 = 0,
    link_down_count: u64 = 0,
    recoveries: u64 = 0,
    last_link_change_ms: u64 = 0,
    link_sm: LinkStateMachine = .{},

    pub fn init(allocator: std.mem.Allocator, bar0: u64, simulated: bool, is_2_5g: bool) !RealtekDriver {
        const default_mac: MacAddress = [_]u8{ 0x00, 0xE0, 0x4C, 0x68, 0x81, 0x25 };

        const rx_desc_ring = try allocator.alignedAlloc(RealtekDesc, .fromByteUnits(4096), RING_SIZE);
        const tx_desc_ring = try allocator.alignedAlloc(RealtekDesc, .fromByteUnits(4096), RING_SIZE);

        const rx_bufs = try allocator.alloc(u8, RING_SIZE * PACKET_BUFFER_SIZE);
        const tx_bufs = try allocator.alloc(u8, RING_SIZE * PACKET_BUFFER_SIZE);

        @memset(rx_bufs, 0);
        @memset(tx_bufs, 0);

        // Pre-arm RX descriptors with OWN=1 (NIC owned)
        for (rx_desc_ring, 0..) |*desc, idx| {
            const buf_ptr = @intFromPtr(rx_bufs.ptr) + idx * PACKET_BUFFER_SIZE;
            var opts1: u32 = RTL_DESC_OWN | @as(u32, PACKET_BUFFER_SIZE);
            if (idx == RING_SIZE - 1) opts1 |= RTL_DESC_EOR;
            desc.* = .{
                .opts1 = opts1,
                .opts2 = 0,
                .buffer_addr = buf_ptr,
            };
        }

        // Initialize TX descriptors with OWN=0 (CPU owned)
        for (tx_desc_ring, 0..) |*desc, idx| {
            var opts1: u32 = 0;
            if (idx == RING_SIZE - 1) opts1 |= RTL_DESC_EOR;
            desc.* = .{
                .opts1 = opts1,
                .opts2 = 0,
                .buffer_addr = 0,
            };
        }

        var driver = RealtekDriver{
            .allocator = allocator,
            .bar0_base = bar0,
            .mac_addr = default_mac,
            .is_simulated = simulated,
            .loopback_enabled = simulated,
            .is_2_5gbe = is_2_5g,
            .rx_ring = rx_desc_ring,
            .tx_ring = tx_desc_ring,
            .rx_buffers = rx_bufs,
            .tx_buffers = tx_bufs,
            .rx_head = 0,
            .tx_tail = 0,
        };

        if (!simulated) {
            driver.initHardware();
        }

        return driver;
    }

    pub fn writeReg8(self: *const RealtekDriver, offset: usize, val: u8) void {
        const reg: *volatile u8 = @ptrFromInt(self.bar0_base + offset);
        reg.* = val;
    }
    pub fn readReg8(self: *const RealtekDriver, offset: usize) u8 {
        const reg: *volatile u8 = @ptrFromInt(self.bar0_base + offset);
        return reg.*;
    }
    pub fn writeReg16(self: *const RealtekDriver, offset: usize, val: u16) void {
        const reg: *volatile u16 = @ptrFromInt(self.bar0_base + offset);
        reg.* = val;
    }
    pub fn readReg16(self: *const RealtekDriver, offset: usize) u16 {
        const reg: *volatile u16 = @ptrFromInt(self.bar0_base + offset);
        return reg.*;
    }
    pub fn writeReg32(self: *const RealtekDriver, offset: usize, val: u32) void {
        const reg: *volatile u32 = @ptrFromInt(self.bar0_base + offset);
        reg.* = val;
    }
    pub fn readReg32(self: *const RealtekDriver, offset: usize) u32 {
        const reg: *volatile u32 = @ptrFromInt(self.bar0_base + offset);
        return reg.*;
    }

    fn initHardware(self: *RealtekDriver) void {
        // 1. Software Reset
        self.writeReg8(RTL_REG_CMD, RTL_CMD_RESET);
        var safety: usize = 0;
        while (safety < 50000 and (self.readReg8(RTL_REG_CMD) & RTL_CMD_RESET) != 0) : (safety += 1) {
            std.atomic.spinLoopHint();
        }

        // 2. Unlock configuration registers (93C46 unlock: 0x50 = 0xC0)
        self.writeReg8(0x50, 0xC0);

        // 3. Read Hardware MAC Address from IDR0 - IDR5
        self.mac_addr[0] = self.readReg8(RTL_REG_IDR0);
        self.mac_addr[1] = self.readReg8(RTL_REG_IDR0 + 1);
        self.mac_addr[2] = self.readReg8(RTL_REG_IDR0 + 2);
        self.mac_addr[3] = self.readReg8(RTL_REG_IDR0 + 3);
        self.mac_addr[4] = self.readReg8(RTL_REG_IDR4);
        self.mac_addr[5] = self.readReg8(RTL_REG_IDR4 + 1);

        // Fallback to default if MAC is unread
        if ((self.mac_addr[0] == 0 and self.mac_addr[1] == 0 and self.mac_addr[2] == 0) or
            (self.mac_addr[0] == 0xFF and self.mac_addr[1] == 0xFF))
        {
            self.mac_addr = [_]u8{ 0x00, 0xE0, 0x4C, 0x68, 0x81, 0x25 };
        }

        // 4. Set Max RX Packet Size (RMS = 2048)
        self.writeReg16(RTL_REG_RMS, @truncate(PACKET_BUFFER_SIZE));

        // 5. Set RX Descriptor Ring Base Address (64-bit RDSAR at 0xE4: High before Low for hardware latch)
        const rx_base = @intFromPtr(self.rx_ring.ptr);
        self.writeReg32(RTL_REG_RDSAR + 4, @truncate(rx_base >> 32));
        self.writeReg32(RTL_REG_RDSAR, @truncate(rx_base));

        // 6. Set TX Normal Priority Descriptor Ring Base Address (64-bit TNPDS at 0x20: High before Low)
        const tx_base = @intFromPtr(self.tx_ring.ptr);
        self.writeReg32(RTL_REG_TNPDS + 4, @truncate(tx_base >> 32));
        self.writeReg32(RTL_REG_TNPDS, @truncate(tx_base));

        // 7. Configure RX (RCR at 0x44): Accept All/Promiscuous (bit 0), Physical MAC match (bit 1), Multicast (bit 2), Broadcast (bit 3), RX FIFO unlimited (7 << 8)
        self.writeReg32(RTL_REG_RCR, 0x0000070F);

        // 8. Configure TX (TCR at 0x40): Standard Interframe Gap
        self.writeReg32(RTL_REG_TCR, 0x03000000);

        // 9. Lock configuration registers (0x50 = 0x00)
        self.writeReg8(0x50, 0x00);

        // 10. Disable interrupts for polling mode and clear all pending hardware status
        if (self.is_2_5gbe) {
            self.writeReg8(RTL_REG_INT_CFG0_8125, 0x00);
            self.writeReg32(RTL_REG_IMR_8125, 0x00000000);
            self.writeReg32(RTL_REG_ISR_8125, 0xFFFFFFFF);
        } else {
            self.writeReg16(RTL_REG_IMR, 0x0000);
            self.writeReg16(RTL_REG_ISR, 0xFFFF);
        }

        // 11. Enable RX and TX (CMD = RX_EN | TX_EN)
        self.writeReg8(RTL_REG_CMD, RTL_CMD_RX_EN | RTL_CMD_TX_EN);
    }

    // PHY registers over GPHY_OCP: standard MII register n lives at OCP 0xA400 + 2n. Read: write the
    // address, wait for bit 31 to set, data in bits 0-15. Write: address | data | bit 31, wait for it
    // to clear (Linux r8169: r8168_phy_ocp_read/write, r8168g_mdio_read/write).
    const OCP_STD_PHY_BASE: u32 = 0xA400;
    const OCPAR_FLAG: u32 = 0x8000_0000;

    fn phyRead(self: *const RealtekDriver, mii_reg: u32) ?u16 {
        self.writeReg32(RTL_REG_GPHY_OCP, (OCP_STD_PHY_BASE + mii_reg * 2) << 15);
        for (0..10_000) |_| {
            const v = self.readReg32(RTL_REG_GPHY_OCP);
            if (v & OCPAR_FLAG != 0) return @truncate(v);
            std.atomic.spinLoopHint();
        }
        return null;
    }

    fn phyWrite(self: *const RealtekDriver, mii_reg: u32, val: u16) bool {
        self.writeReg32(RTL_REG_GPHY_OCP, OCPAR_FLAG | ((OCP_STD_PHY_BASE + mii_reg * 2) << 15) | val);
        for (0..10_000) |_| {
            if (self.readReg32(RTL_REG_GPHY_OCP) & OCPAR_FLAG == 0) return true;
            std.atomic.spinLoopHint();
        }
        return false;
    }

    /// Stops 802.3x pause: clears PAUSE_CAP/PAUSE_ASYM (MII ADVERTISE bits 10/11) and restarts
    /// autoneg, so both ends resolve to no flow control. Without this the MAC sends XOFF whenever
    /// Kyaotik stops draining RX (e.g. during NVMe weight loads), stalling the switch port and peers.
    /// RTL8125/8126 only. Returns true when autoneg was restarted (link drops for ~2-3 s).
/// Link-recovery diagnostics (BSP only): how often autoneg was restarted and the MAC re-armed.
pub var rtl_diag_autoneg_restarts: u64 = 0;
pub var rtl_diag_pause_readvertised: u64 = 0; // disablePause found PAUSE bits set again (e.g. after a reset)
pub var rtl_diag_rearms: u64 = 0;

    pub fn disablePause(self: *const RealtekDriver) bool {
        if (self.is_simulated or !self.is_2_5gbe) return false;
        const MII_ADVERTISE = 4;
        const MII_BMCR = 0;
        const adv = self.phyRead(MII_ADVERTISE) orelse return false;
        if (adv & 0x0C00 == 0) return false;
        rtl_diag_pause_readvertised += 1;
        if (!self.phyWrite(MII_ADVERTISE, adv & ~@as(u16, 0x0C00))) return false;
        rtl_diag_autoneg_restarts += 1;
        const bmcr = self.phyRead(MII_BMCR) orelse return false;
        return self.phyWrite(MII_BMCR, bmcr | 0x1000 | 0x0200); // ANENABLE | ANRESTART
    }

    /// Link-recovery variant of disablePause: clears PAUSE_CAP/PAUSE_ASYM in MII ADVERTISE but does NOT
    /// restart autoneg (the new advertisement applies at the next negotiation). The MAC soft reset in
    /// rearm() re-advertises pause on the RTL8125, so restarting autoneg on every recovery re-dropped the
    /// link each time: 4-41 flaps and 16-165 s offline per renegotiation (2026-12-05, diag counters).
    pub fn clearPauseAdvert(self: *const RealtekDriver) bool {
        if (self.is_simulated or !self.is_2_5gbe) return false;
        const MII_ADVERTISE = 4;
        const adv = self.phyRead(MII_ADVERTISE) orelse return false;
        if (adv & 0x0C00 == 0) return false;
        rtl_diag_pause_readvertised += 1;
        return self.phyWrite(MII_ADVERTISE, adv & ~@as(u16, 0x0C00));
    }

    pub fn deinit(self: *RealtekDriver) void {
        self.allocator.free(self.rx_ring);
        self.allocator.free(self.tx_ring);
        self.allocator.free(self.rx_buffers);
        self.allocator.free(self.tx_buffers);
    }

    pub fn getPauseTx(self: *const RealtekDriver) bool {
        if (self.is_simulated) return false;
        return (self.readReg8(RTL_REG_PHYSTATUS) & 0x40) != 0;
    }

    pub fn getPauseRx(self: *const RealtekDriver) bool {
        if (self.is_simulated) return false;
        return (self.readReg8(RTL_REG_PHYSTATUS) & 0x20) != 0;
    }

    pub fn restartAutoneg(self: *const RealtekDriver) bool {
        if (self.is_simulated or !self.is_2_5gbe) return false;
        const MII_BMCR = 0;
        const bmcr = self.phyRead(MII_BMCR) orelse return false;
        rtl_diag_autoneg_restarts += 1;
        return self.phyWrite(MII_BMCR, bmcr | 0x1000 | 0x0200); // ANENABLE | ANRESTART
    }

    /// Link came back after a drop: return both rings to their boot state, then run the full
    /// init (soft reset, config unlock, ring bases, RCR/TCR, lock, RX/TX enable). The soft reset
    /// also rewinds the NIC's internal ring pointers, which plain base-register writes do not.
    pub fn rearm(self: *RealtekDriver) void {
        for (self.rx_ring, 0..) |*desc, idx| {
            var opts1: u32 = RTL_DESC_OWN | @as(u32, PACKET_BUFFER_SIZE);
            if (idx == RING_SIZE - 1) opts1 |= RTL_DESC_EOR;
            desc.* = .{ .opts1 = opts1, .opts2 = 0, .buffer_addr = @intFromPtr(self.rx_buffers.ptr) + idx * PACKET_BUFFER_SIZE };
        }
        for (self.tx_ring, 0..) |*desc, idx| {
            desc.* = .{ .opts1 = if (idx == RING_SIZE - 1) RTL_DESC_EOR else 0, .opts2 = 0, .buffer_addr = 0 };
        }
        self.rx_head = 0;
        self.tx_tail = 0;
        rtl_diag_rearms += 1;
        if (!self.is_simulated) self.initHardware();
    }

    pub fn isLinkUp(self: *const RealtekDriver) bool {
        if (self.is_simulated) return true;
        return (self.readReg8(0x6C) & 0x02) != 0;
    }

    pub fn sendPacket(self: *RealtekDriver, payload: []const u8) !void {
        if (payload.len > PACKET_BUFFER_SIZE) {
            self.tx_errors += 1;
            return error.PacketTooLarge;
        }

        const slot = self.tx_tail;
        const desc = &self.tx_ring[slot];

        if ((desc.opts1 & RTL_DESC_OWN) != 0) {
            self.tx_errors += 1;
            return error.TxRingBusy;
        }

        // IEEE 802.3 minimum Ethernet frame length is 60 bytes (excluding 4-byte FCS)
        const frame_len = @max(payload.len, 60);

        const tx_buf_offset = @as(usize, slot) * PACKET_BUFFER_SIZE;
        const tx_buf = self.tx_buffers[tx_buf_offset .. tx_buf_offset + frame_len];
        @memcpy(tx_buf[0..payload.len], payload);
        if (frame_len > payload.len) {
            @memset(tx_buf[payload.len..frame_len], 0);
        }

        desc.buffer_addr = @intFromPtr(tx_buf.ptr);
        var opts1: u32 = RTL_DESC_OWN | RTL_DESC_FS | RTL_DESC_LS | (@as(u32, @truncate(frame_len)) & RTL_DESC_LEN_MASK);
        if (slot == RING_SIZE - 1) opts1 |= RTL_DESC_EOR;
        std.atomic.spinLoopHint();
        desc.opts1 = opts1;

        // Ensure descriptor write is drained to RAM before ringing PCIe doorbell
        asm volatile ("sfence");

        self.tx_tail = @truncate((@as(usize, self.tx_tail) + 1) % RING_SIZE);
        self.tx_packets += 1;
        self.tx_bytes += frame_len;

        if (self.is_simulated) {
            if (self.loopback_enabled) {
                try self.simulateRxLoopback(payload);
            }
            desc.opts1 &= ~RTL_DESC_OWN;
        } else {
            // Poke hardware TPPOLL register to trigger DMA transmission
            // RTL8125 (2.5GbE) uses 16-bit register at 0x90 with BIT(0) for Queue 0 (RTL_W16(tp, TxPoll_8125, BIT(0)))
            if (self.is_2_5gbe) {
                self.writeReg16(RTL_REG_TPPOLL_8125, 0x0001);
            } else {
                self.writeReg8(RTL_REG_TPPOLL, 0x40);
            }
        }
    }

    pub fn receivePacket(self: *RealtekDriver, dest: []u8) !?usize {
        // Acknowledge and clear pending hardware interrupts on bare-metal silicon to prevent RDU stall
        if (!self.is_simulated) {
            if (self.is_2_5gbe) {
                const isr = self.readReg32(RTL_REG_ISR_8125);
                if (isr != 0) {
                    self.writeReg32(RTL_REG_ISR_8125, isr);
                }
            } else {
                const isr = self.readReg16(RTL_REG_ISR);
                if (isr != 0) {
                    self.writeReg16(RTL_REG_ISR, isr);
                }
            }
        }

        const slot = self.rx_head;
        const desc = &self.rx_ring[slot];

        // Volatile read of opts1 ensures CPU fetches fresh descriptor state from RAM
        const opts1 = @as(*volatile u32, @ptrCast(&desc.opts1)).*;

        // If NIC still owns descriptor, no new packet is available
        if ((opts1 & RTL_DESC_OWN) != 0) return null;

        // Load fence to ensure descriptor status is observed before packet payload buffer
        asm volatile ("lfence");

        const pkt_len = opts1 & RTL_DESC_LEN_MASK;

        // If hardware returned zero-length or descriptor error, drop and advance
        if (pkt_len == 0) {
            var rearm_opts: u32 = RTL_DESC_OWN | @as(u32, PACKET_BUFFER_SIZE);
            if (slot == RING_SIZE - 1) rearm_opts |= RTL_DESC_EOR;
            @as(*volatile u32, @ptrCast(&desc.opts1)).* = rearm_opts;
            asm volatile ("sfence");
            self.rx_head = @truncate((@as(usize, self.rx_head) + 1) % RING_SIZE);
            return null;
        }

        const to_copy = @min(pkt_len, dest.len, PACKET_BUFFER_SIZE); // 14-bit length vs 2048-byte slot
        const rx_buf_offset = @as(usize, slot) * PACKET_BUFFER_SIZE;
        const rx_buf = self.rx_buffers[rx_buf_offset .. rx_buf_offset + to_copy];
        @memcpy(dest[0..to_copy], rx_buf);

        // Rearm descriptor for NIC ownership and advance ring head
        var rearm_opts: u32 = RTL_DESC_OWN | @as(u32, PACKET_BUFFER_SIZE);
        if (slot == RING_SIZE - 1) rearm_opts |= RTL_DESC_EOR;
        @as(*volatile u32, @ptrCast(&desc.opts1)).* = rearm_opts;
        asm volatile ("sfence");

        self.rx_head = @truncate((@as(usize, self.rx_head) + 1) % RING_SIZE);
        self.rx_packets += 1;
        self.rx_bytes += to_copy;

        return to_copy;
    }

    fn simulateRxLoopback(self: *RealtekDriver, payload: []const u8) !void {
        const slot = self.rx_head;
        const desc = &self.rx_ring[slot];

        const rx_buf_offset = @as(usize, slot) * PACKET_BUFFER_SIZE;
        const rx_buf = self.rx_buffers[rx_buf_offset .. rx_buf_offset + payload.len];
        @memcpy(rx_buf, payload);

        var opts1: u32 = RTL_DESC_FS | RTL_DESC_LS | (@as(u32, @truncate(payload.len)) & RTL_DESC_LEN_MASK);
        if (slot == RING_SIZE - 1) opts1 |= RTL_DESC_EOR;
        desc.opts1 = opts1;
    }

    pub fn getMacString(self: *const RealtekDriver, buf: *[18]u8) []const u8 {
        return formatMac(self.mac_addr, buf);
    }

    pub fn asNetworkDevice(self: *RealtekDriver, ifname: []const u8) NetworkDevice {
        const vtable = struct {
            const vt = NetworkVTable{
                .send = sendAdapter,
                .receive = receiveAdapter,
                .getMac = getMacAdapter,
                .getSpeedMbps = getSpeedAdapter,
                .getModelName = getModelAdapter,
                .isLinkUp = isLinkUpAdapter,
                .getStats = getStatsAdapter,
                .deinit = deinitAdapter,
            };

            fn sendAdapter(ctx: *anyopaque, pkt: []const u8) anyerror!void {
                const drv: *RealtekDriver = @ptrCast(@alignCast(ctx));
                return drv.sendPacket(pkt);
            }
            fn receiveAdapter(ctx: *anyopaque, dest: []u8) anyerror!?usize {
                const drv: *RealtekDriver = @ptrCast(@alignCast(ctx));
                return drv.receivePacket(dest);
            }
            fn getMacAdapter(ctx: *anyopaque, buf: *[18]u8) []const u8 {
                const drv: *RealtekDriver = @ptrCast(@alignCast(ctx));
                return drv.getMacString(buf);
            }
            fn getSpeedAdapter(ctx: *anyopaque) u32 {
                const drv: *RealtekDriver = @ptrCast(@alignCast(ctx));
                return if (drv.is_2_5gbe) 2500 else 1000;
            }
            fn getModelAdapter(ctx: *anyopaque) []const u8 {
                const drv: *RealtekDriver = @ptrCast(@alignCast(ctx));
                return if (drv.is_2_5gbe)
                    "Realtek RTL8125 2.5GbE Gaming NIC"
                else
                    "Realtek RTL8168/8111 PCI-E Gigabit Ethernet";
            }
            fn isLinkUpAdapter(ctx: *anyopaque) bool {
                const drv: *RealtekDriver = @ptrCast(@alignCast(ctx));
                return drv.isLinkUp();
            }
            fn getStatsAdapter(ctx: *anyopaque) DeviceStats {
                const drv: *RealtekDriver = @ptrCast(@alignCast(ctx));
                return .{
                    .tx_packets = drv.tx_packets,
                    .rx_packets = drv.rx_packets,
                    .tx_bytes = drv.tx_bytes,
                    .rx_bytes = drv.rx_bytes,
                };
            }
            fn deinitAdapter(ctx: *anyopaque) void {
                const drv: *RealtekDriver = @ptrCast(@alignCast(ctx));
                drv.deinit();
            }
        };

        return NetworkDevice.initCustom(self, &vtable.vt, .realtek_rtl8125, ifname);
    }
};

pub var global_realtek_driver: ?*RealtekDriver = null;

/// Live counters for the UEFI SimpleNetwork (SNP) path, which the node uses after a PXE boot
/// (uefi_boot.runSnpEngine). kaos_net_status reports these when the native driver is not active.
pub const SnpStats = struct {
    link_up: bool = true,
    tx_packets: u64 = 0,
    rx_packets: u64 = 0,
    tx_errors: u64 = 0,
    link: LinkStateMachine = .{},
};
pub var snp_stats: SnpStats = .{};
/// SNP-path link bounce for kaos_net_renegotiate (set by uefi_boot.runSnpEngine).
pub var snp_renegotiate_fn: ?*const fn () bool = null;

// ============================================================================
// 5. VIRTIO-NET 10GbE PARAVIRTUALIZED DRIVER (KVM / QEMU / PROXMOX)
// ============================================================================

pub const VIRTQ_SIZE: usize = 64;

pub const VRING_DESC_F_NEXT: u16 = 1;
pub const VRING_DESC_F_WRITE: u16 = 2;

pub const VRingDesc = extern struct {
    addr: u64,
    len: u32,
    flags: u16,
    next: u16,
};

pub const VRingAvail = extern struct {
    flags: u16,
    idx: u16,
    ring: [VIRTQ_SIZE]u16,
    used_event: u16,
};

pub const VRingUsedElem = extern struct {
    id: u32,
    len: u32,
};

pub const VRingUsed = extern struct {
    flags: u16,
    idx: u16,
    ring: [VIRTQ_SIZE]VRingUsedElem,
    avail_event: u16,
};

pub const VirtioNetHeader = extern struct {
    flags: u8,
    gso_type: u8,
    hdr_len: u16,
    gso_size: u16,
    csum_start: u16,
    csum_offset: u16,
};

pub const VirtioNetDriver = struct {
    allocator: std.mem.Allocator,
    bar0_base: u64,
    mac_addr: MacAddress,
    is_simulated: bool,
    loopback_enabled: bool,

    rx_desc: []align(4096) VRingDesc,
    rx_avail: []align(4096) VRingAvail,
    rx_used: []align(4096) VRingUsed,

    tx_desc: []align(4096) VRingDesc,
    tx_avail: []align(4096) VRingAvail,
    tx_used: []align(4096) VRingUsed,

    rx_buffers: []u8,
    tx_buffers: []u8,

    last_used_rx: u16 = 0,
    free_head_tx: u16 = 0,

    tx_packets: u64 = 0,
    rx_packets: u64 = 0,
    tx_errors: u64 = 0,
    tx_bytes: u64 = 0,
    rx_bytes: u64 = 0,

    link_up_count: u64 = 0,
    link_down_count: u64 = 0,
    recoveries: u64 = 0,
    last_link_change_ms: u64 = 0,
    link_sm: LinkStateMachine = .{},

    pub fn init(allocator: std.mem.Allocator, bar0: u64, simulated: bool) !VirtioNetDriver {
        const default_mac: MacAddress = [_]u8{ 0x52, 0x54, 0x00, 0xDE, 0xAD, 0x01 };

        const rx_desc = try allocator.alignedAlloc(VRingDesc, .fromByteUnits(4096), VIRTQ_SIZE);
        const tx_desc = try allocator.alignedAlloc(VRingDesc, .fromByteUnits(4096), VIRTQ_SIZE);

        const rx_avail = try allocator.alignedAlloc(VRingAvail, .fromByteUnits(4096), 1);
        const tx_avail = try allocator.alignedAlloc(VRingAvail, .fromByteUnits(4096), 1);
        const rx_used = try allocator.alignedAlloc(VRingUsed, .fromByteUnits(4096), 1);
        const tx_used = try allocator.alignedAlloc(VRingUsed, .fromByteUnits(4096), 1);

        @memset(std.mem.sliceAsBytes(rx_avail), 0);
        @memset(std.mem.sliceAsBytes(tx_avail), 0);
        @memset(std.mem.sliceAsBytes(rx_used), 0);
        @memset(std.mem.sliceAsBytes(tx_used), 0);

        const rx_bufs = try allocator.alloc(u8, VIRTQ_SIZE * PACKET_BUFFER_SIZE);
        const tx_bufs = try allocator.alloc(u8, VIRTQ_SIZE * PACKET_BUFFER_SIZE);
        @memset(rx_bufs, 0);
        @memset(tx_bufs, 0);

        for (rx_desc, 0..) |*desc, idx| {
            const buf_ptr = @intFromPtr(rx_bufs.ptr) + idx * PACKET_BUFFER_SIZE;
            desc.* = .{
                .addr = buf_ptr,
                .len = @truncate(PACKET_BUFFER_SIZE),
                .flags = VRING_DESC_F_WRITE,
                .next = 0,
            };
            rx_avail[0].ring[idx] = @truncate(idx);
        }
        rx_avail[0].idx = @truncate(VIRTQ_SIZE);

        for (tx_desc, 0..) |*desc, idx| {
            desc.* = .{
                .addr = 0,
                .len = 0,
                .flags = 0,
                .next = @truncate((idx + 1) % VIRTQ_SIZE),
            };
        }

        return VirtioNetDriver{
            .allocator = allocator,
            .bar0_base = bar0,
            .mac_addr = default_mac,
            .is_simulated = simulated,
            .loopback_enabled = true,
            .rx_desc = rx_desc,
            .rx_avail = rx_avail,
            .rx_used = rx_used,
            .tx_desc = tx_desc,
            .tx_avail = tx_avail,
            .tx_used = tx_used,
            .rx_buffers = rx_bufs,
            .tx_buffers = tx_bufs,
            .last_used_rx = 0,
            .free_head_tx = 0,
        };
    }

    pub fn deinit(self: *VirtioNetDriver) void {
        self.allocator.free(self.rx_desc);
        self.allocator.free(self.tx_desc);
        self.allocator.free(self.rx_avail);
        self.allocator.free(self.tx_avail);
        self.allocator.free(self.rx_used);
        self.allocator.free(self.tx_used);
        self.allocator.free(self.rx_buffers);
        self.allocator.free(self.tx_buffers);
    }

    pub fn sendPacket(self: *VirtioNetDriver, payload: []const u8) !void {
        const total_len = @sizeOf(VirtioNetHeader) + payload.len;
        if (total_len > PACKET_BUFFER_SIZE) return error.PacketTooLarge;

        const slot = self.free_head_tx;
        const desc = &self.tx_desc[slot];
        self.free_head_tx = desc.next;

        const tx_buf_offset = @as(usize, slot) * PACKET_BUFFER_SIZE;
        const tx_buf = self.tx_buffers[tx_buf_offset .. tx_buf_offset + total_len];

        const hdr_bytes = @sizeOf(VirtioNetHeader);
        @memset(tx_buf[0..hdr_bytes], 0);
        @memcpy(tx_buf[hdr_bytes..total_len], payload);

        desc.addr = @intFromPtr(tx_buf.ptr);
        desc.len = @truncate(total_len);
        desc.flags = 0;

        const avail_idx = self.tx_avail[0].idx % VIRTQ_SIZE;
        self.tx_avail[0].ring[avail_idx] = slot;
        self.tx_avail[0].idx +%= 1;

        self.tx_packets += 1;
        self.tx_bytes += payload.len;

        if (self.is_simulated and self.loopback_enabled) {
            try self.simulateRxLoopback(payload);
        }

        if (self.is_simulated) {
            desc.next = self.free_head_tx;
            self.free_head_tx = slot;
        }
    }

    pub fn receivePacket(self: *VirtioNetDriver, dest: []u8) !?usize {
        if (self.last_used_rx == self.rx_used[0].idx) return null;

        const used_idx = self.last_used_rx % VIRTQ_SIZE;
        const elem = self.rx_used[0].ring[used_idx];
        self.last_used_rx +%= 1;

        // Device-supplied id and length index our buffer array: an id outside the queue cannot
        // be recycled and is ignored; a bad length drops the frame but still recycles the buffer.
        if (elem.id >= VIRTQ_SIZE) return null;
        const hdr_bytes = @sizeOf(VirtioNetHeader);
        const accept = elem.len >= hdr_bytes and elem.len <= PACKET_BUFFER_SIZE and elem.len - hdr_bytes <= dest.len;
        const payload_len: usize = if (accept) elem.len - hdr_bytes else 0;
        if (accept) {
            const rx_buf_offset = @as(usize, elem.id) * PACKET_BUFFER_SIZE;
            @memcpy(dest[0..payload_len], self.rx_buffers[rx_buf_offset + hdr_bytes .. rx_buf_offset + elem.len]);
        }

        const avail_idx = self.rx_avail[0].idx % VIRTQ_SIZE;
        self.rx_avail[0].ring[avail_idx] = @truncate(elem.id);
        self.rx_avail[0].idx +%= 1;
        if (!accept) return null;

        self.rx_packets += 1;
        self.rx_bytes += payload_len;

        return payload_len;
    }

    fn simulateRxLoopback(self: *VirtioNetDriver, payload: []const u8) !void {
        const avail_idx = (self.rx_avail[0].idx -% 1) % VIRTQ_SIZE;
        const desc_id = self.rx_avail[0].ring[avail_idx];

        const rx_buf_offset = @as(usize, desc_id) * PACKET_BUFFER_SIZE;
        const hdr_bytes = @sizeOf(VirtioNetHeader);
        @memset(self.rx_buffers[rx_buf_offset .. rx_buf_offset + hdr_bytes], 0);
        @memcpy(self.rx_buffers[rx_buf_offset + hdr_bytes .. rx_buf_offset + hdr_bytes + payload.len], payload);

        const used_idx = self.rx_used[0].idx % VIRTQ_SIZE;
        self.rx_used[0].ring[used_idx] = .{
            .id = desc_id,
            .len = @truncate(hdr_bytes + payload.len),
        };
        self.rx_used[0].idx +%= 1;
    }

    pub fn getMacString(self: *const VirtioNetDriver, buf: *[18]u8) []const u8 {
        return formatMac(self.mac_addr, buf);
    }

    pub fn asNetworkDevice(self: *VirtioNetDriver, ifname: []const u8) NetworkDevice {
        const vtable = struct {
            const vt = NetworkVTable{
                .send = sendAdapter,
                .receive = receiveAdapter,
                .getMac = getMacAdapter,
                .getSpeedMbps = getSpeedAdapter,
                .getModelName = getModelAdapter,
                .isLinkUp = isLinkUpAdapter,
                .getStats = getStatsAdapter,
                .deinit = deinitAdapter,
            };

            fn sendAdapter(ctx: *anyopaque, pkt: []const u8) anyerror!void {
                const drv: *VirtioNetDriver = @ptrCast(@alignCast(ctx));
                return drv.sendPacket(pkt);
            }
            fn receiveAdapter(ctx: *anyopaque, dest: []u8) anyerror!?usize {
                const drv: *VirtioNetDriver = @ptrCast(@alignCast(ctx));
                return drv.receivePacket(dest);
            }
            fn getMacAdapter(ctx: *anyopaque, buf: *[18]u8) []const u8 {
                const drv: *VirtioNetDriver = @ptrCast(@alignCast(ctx));
                return drv.getMacString(buf);
            }
            fn getSpeedAdapter(ctx: *anyopaque) u32 {
                _ = ctx;
                return 10000;
            }
            fn getModelAdapter(ctx: *anyopaque) []const u8 {
                _ = ctx;
                return "VirtIO Paravirtualized 10G Network Adapter";
            }
            fn isLinkUpAdapter(ctx: *anyopaque) bool {
                _ = ctx;
                return true;
            }
            fn getStatsAdapter(ctx: *anyopaque) DeviceStats {
                const drv: *VirtioNetDriver = @ptrCast(@alignCast(ctx));
                return .{
                    .tx_packets = drv.tx_packets,
                    .rx_packets = drv.rx_packets,
                    .tx_bytes = drv.tx_bytes,
                    .rx_bytes = drv.rx_bytes,
                };
            }
            fn deinitAdapter(ctx: *anyopaque) void {
                const drv: *VirtioNetDriver = @ptrCast(@alignCast(ctx));
                drv.deinit();
            }
        };

        return NetworkDevice.initCustom(self, &vtable.vt, .virtio_net, ifname);
    }
};

// ============================================================================
// 6. NETWORK MANAGER & MULTI-NIC KAOS-BFS REGISTRATION
// ============================================================================

pub const NetworkManager = struct {
    allocator: std.mem.Allocator,
    devices: [8]?NetworkDevice = [_]?NetworkDevice{null} ** 8,
    device_count: usize = 0,

    pub fn init(allocator: std.mem.Allocator) NetworkManager {
        return .{
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *NetworkManager) void {
        for (&self.devices) |*dev_opt| {
            if (dev_opt.*) |*dev| {
                dev.deinit();
                dev_opt.* = null;
            }
        }
        self.device_count = 0;
    }

    pub fn addDevice(self: *NetworkManager, dev: NetworkDevice) !usize {
        if (self.device_count >= self.devices.len) return error.DeviceTableFull;
        const idx = self.device_count;
        self.devices[idx] = dev;
        self.device_count += 1;
        return idx;
    }

    pub fn getDevice(self: *const NetworkManager, name: []const u8) ?NetworkDevice {
        for (self.devices[0..self.device_count]) |dev_opt| {
            if (dev_opt) |dev| {
                if (std.mem.eql(u8, dev.getName(), name)) return dev;
            }
        }
        return null;
    }

    pub fn registerAllInBfs(self: *const NetworkManager, bfs: *bfs_mod.KaosBfs) !void {
        _ = try bfs.createDirectory("/kos/dev", "net");
        try bfs.createIndex("class");
        try bfs.createIndex("subclass");
        try bfs.createIndex("speed_mbps");
        try bfs.createIndex("mac");

        for (self.devices[0..self.device_count]) |dev_opt| {
            if (dev_opt) |dev| {
                const ifname = dev.getName();
                const inode = try bfs.createFile("/kos/dev/net", ifname, dev.getModelName());

                var mac_buf: [18]u8 = undefined;
                const mac_str = dev.getMac(&mac_buf);

                try bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("network_nic"));
                try bfs.setAttribute(inode.id, "subclass", bfs_types.AttrValue.makeString(dev.device_type.getSubclassName()));
                try bfs.setAttribute(inode.id, "vendor", bfs_types.AttrValue.makeString(
                    switch (dev.device_type) {
                        .intel_e1000, .intel_i225 => "Intel Corporation",
                        .realtek_rtl8125 => "Realtek Semiconductor",
                        .virtio_net => "Red Hat, Inc. (VirtIO)",
                    },
                ));
                try bfs.setAttribute(inode.id, "model", bfs_types.AttrValue.makeString(dev.getModelName()));
                try bfs.setAttribute(inode.id, "mac", bfs_types.AttrValue.makeString(mac_str));
                try bfs.setAttribute(inode.id, "link_status", bfs_types.AttrValue.makeString(if (dev.isLinkUp()) "UP" else "DOWN"));
                try bfs.setAttribute(inode.id, "speed_mbps", .{ .Int = dev.getSpeedMbps() });
                try bfs.setAttribute(inode.id, "duplex", bfs_types.AttrValue.makeString("FULL"));
            }
        }
    }
};

/// Backward-compatible registration helper for standalone E1000Driver
pub fn registerInBfs(bfs: *bfs_mod.KaosBfs, driver: *const E1000Driver) !void {
    _ = try bfs.createDirectory("/kos/dev", "net");

    try bfs.createIndex("class");
    try bfs.createIndex("subclass");
    try bfs.createIndex("speed_mbps");
    try bfs.createIndex("mac");

    const inode = try bfs.createFile("/kos/dev/net", "eth0", driver.variant.getModelName());

    var mac_buf: [18]u8 = undefined;
    const mac_str = driver.getMacString(&mac_buf);

    try bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("network_nic"));
    try bfs.setAttribute(inode.id, "subclass", bfs_types.AttrValue.makeString(driver.variant.getSubclass()));
    try bfs.setAttribute(inode.id, "vendor", bfs_types.AttrValue.makeString("Intel Corporation"));
    try bfs.setAttribute(inode.id, "model", bfs_types.AttrValue.makeString(driver.variant.getModelName()));
    try bfs.setAttribute(inode.id, "mac", bfs_types.AttrValue.makeString(mac_str));
    try bfs.setAttribute(inode.id, "link_status", bfs_types.AttrValue.makeString("UP"));
    try bfs.setAttribute(inode.id, "speed_mbps", .{ .Int = driver.variant.getSpeedMbps() });
    try bfs.setAttribute(inode.id, "duplex", bfs_types.AttrValue.makeString("FULL"));
    try bfs.setAttribute(inode.id, "bar0", .{ .Int = driver.bar0_base });
    try bfs.setAttribute(inode.id, "rx_ring_size", .{ .Int = RING_SIZE });
    try bfs.setAttribute(inode.id, "tx_ring_size", .{ .Int = RING_SIZE });
    try bfs.setAttribute(inode.id, "loopback_mode", .{ .Int = if (driver.loopback_enabled) 1 else 0 });
}

pub const dhcp = @import("dhcp.zig");
pub const DhcpLease = dhcp.DhcpLease;
