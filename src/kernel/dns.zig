const std = @import("std");
const net = @import("net.zig");

// ============================================================================
// RFC 1035 BARE-METAL DNS RESOLVER FOR KYAOTIK UNIKERNEL
// Freestanding Zero-Allocation Domain Name System Client
// ============================================================================

pub const DNS_PORT: u16 = 53;

pub const DnsHeader = extern struct {
    id: u16,
    flags: u16,
    qdcount: u16,
    ancount: u16,
    nscount: u16,
    arcount: u16,

    pub fn initQuery(id: u16) DnsHeader {
        return .{
            .id = std.mem.nativeToBig(u16, id),
            .flags = std.mem.nativeToBig(u16, 0x0100), // Standard query with Recursion Desired (RD)
            .qdcount = std.mem.nativeToBig(u16, 1),
            .ancount = 0,
            .nscount = 0,
            .arcount = 0,
        };
    }

    pub fn fromSlice(slice: []const u8) ?*align(1) const DnsHeader {
        if (slice.len < @sizeOf(DnsHeader)) return null;
        return @ptrCast(slice.ptr);
    }
};

pub const DnsType = enum(u16) {
    A = 1,
    NS = 2,
    CNAME = 5,
    SOA = 6,
    PTR = 12,
    MX = 15,
    TXT = 16,
    AAAA = 28,
};

pub const DnsClass = enum(u16) {
    IN = 1,
};

pub const DnsCacheEntry = struct {
    domain: [64]u8,
    domain_len: u8,
    ip: [4]u8,
    ttl_sec: u32,
    valid: bool,
};

pub const DnsCache = struct {
    entries: [16]DnsCacheEntry = [_]DnsCacheEntry{.{
        .domain = [_]u8{0} ** 64,
        .domain_len = 0,
        .ip = [_]u8{0} ** 4,
        .ttl_sec = 0,
        .valid = false,
    }} ** 16,
    count: usize = 0,

    pub fn lookup(self: *const DnsCache, domain: []const u8) ?[4]u8 {
        for (&self.entries) |*e| {
            if (e.valid and e.domain_len == domain.len) {
                if (std.mem.eql(u8, e.domain[0..e.domain_len], domain)) {
                    return e.ip;
                }
            }
        }
        return null;
    }

    pub fn insert(self: *DnsCache, domain: []const u8, ip: [4]u8, ttl: u32) void {
        if (domain.len > 63) return;
        // Check if exists to update
        for (&self.entries) |*e| {
            if (e.valid and e.domain_len == domain.len and std.mem.eql(u8, e.domain[0..e.domain_len], domain)) {
                e.ip = ip;
                e.ttl_sec = ttl;
                return;
            }
        }
        // Round-robin slot replacement
        const slot = self.count % self.entries.len;
        var e = &self.entries[slot];
        @memcpy(e.domain[0..domain.len], domain);
        e.domain_len = @as(u8, @intCast(domain.len));
        e.ip = ip;
        e.ttl_sec = ttl;
        e.valid = true;
        self.count += 1;
    }
};

pub var global_dns_cache: DnsCache = .{};

/// Encodes domain string (e.g. "github.com") into RFC 1035 QNAME wire format
pub fn encodeQname(domain: []const u8, out_buf: []u8) !usize {
    if (domain.len == 0 or domain.len > 253) return error.InvalidDomainLength;
    if (out_buf.len < domain.len + 2) return error.BufferTooSmall;

    var out_idx: usize = 0;
    var start: usize = 0;

    while (start < domain.len) {
        var end = start;
        while (end < domain.len and domain[end] != '.') : (end += 1) {}
        const label_len = end - start;
        if (label_len == 0 or label_len > 63) return error.InvalidLabelLength;

        out_buf[out_idx] = @as(u8, @intCast(label_len));
        out_idx += 1;
        @memcpy(out_buf[out_idx .. out_idx + label_len], domain[start..end]);
        out_idx += label_len;

        start = if (end < domain.len and domain[end] == '.') end + 1 else end;
    }

    out_buf[out_idx] = 0; // Terminating zero byte
    out_idx += 1;
    return out_idx;
}

/// Builds a complete RFC 1035 DNS Question packet
pub fn buildDnsQueryPacket(id: u16, domain: []const u8, out_pkt: []u8) !usize {
    const hdr_size = @sizeOf(DnsHeader);
    if (out_pkt.len < hdr_size + domain.len + 6) return error.BufferTooSmall;

    const hdr = DnsHeader.initQuery(id);
    @memcpy(out_pkt[0..hdr_size], std.mem.asBytes(&hdr));

    const qname_len = try encodeQname(domain, out_pkt[hdr_size..]);
    var idx = hdr_size + qname_len;

    // QTYPE: A (0x0001)
    out_pkt[idx] = 0x00;
    out_pkt[idx + 1] = 0x01;
    idx += 2;

    // QCLASS: IN (0x0001)
    out_pkt[idx] = 0x00;
    out_pkt[idx + 1] = 0x01;
    idx += 2;

    return idx;
}

/// Parses a DNS response payload and extracts the first matching IPv4 A record address.
pub fn parseDnsResponse(response: []const u8, expected_id: u16) !?[4]u8 {
    const hdr = DnsHeader.fromSlice(response) orelse return error.ResponseTooShort;
    const resp_id = std.mem.bigToNative(u16, hdr.id);
    if (expected_id != 0 and resp_id != expected_id) return error.TransactionIdMismatch;

    const flags = std.mem.bigToNative(u16, hdr.flags);
    const rcode = flags & 0x000F;
    if (rcode != 0) return null; // Non-zero RCODE (e.g. NXDOMAIN = 3)

    const ancount = std.mem.bigToNative(u16, hdr.ancount);
    if (ancount == 0) return null; // No answers

    const qdcount = std.mem.bigToNative(u16, hdr.qdcount);
    var cursor: usize = @sizeOf(DnsHeader);

    // Skip question section
    var q_idx: usize = 0;
    while (q_idx < qdcount and cursor < response.len) : (q_idx += 1) {
        // Skip QNAME
        while (cursor < response.len) {
            const b = response[cursor];
            if (b == 0) {
                cursor += 1;
                break;
            } else if ((b & 0xC0) == 0xC0) {
                // Compression pointer
                cursor += 2;
                break;
            } else {
                cursor += 1 + @as(usize, b);
            }
        }
        cursor += 4; // Skip QTYPE (2) + QCLASS (2)
    }

    // Parse answer records
    var a_idx: usize = 0;
    while (a_idx < ancount and cursor + 10 <= response.len) : (a_idx += 1) {
        // Skip Name
        if ((response[cursor] & 0xC0) == 0xC0) {
            cursor += 2;
        } else {
            while (cursor < response.len) {
                const b = response[cursor];
                if (b == 0) {
                    cursor += 1;
                    break;
                } else if ((b & 0xC0) == 0xC0) {
                    cursor += 2;
                    break;
                } else {
                    cursor += 1 + @as(usize, b);
                }
            }
        }

        if (cursor + 10 > response.len) return null;

        const atype = std.mem.readInt(u16, response[cursor..][0..2], .big);
        const aclass = std.mem.readInt(u16, response[cursor + 2 ..][0..2], .big);
        const ttl = std.mem.readInt(u32, response[cursor + 4 ..][0..4], .big);
        _ = ttl;
        const rdlen = std.mem.readInt(u16, response[cursor + 8 ..][0..2], .big);
        cursor += 10;

        if (cursor + rdlen > response.len) return null;

        // If Type A (1) and Class IN (1) and RDLENGTH == 4
        if (atype == 1 and aclass == 1 and rdlen == 4) {
            var ip: [4]u8 = undefined;
            @memcpy(&ip, response[cursor .. cursor + 4]);
            return ip;
        }

        cursor += rdlen;
    }

    return null;
}

/// Builds a complete RFC 3596 DNS AAAA Question packet for IPv6 address resolution
pub fn buildDnsAaaaQueryPacket(id: u16, domain: []const u8, out_pkt: []u8) !usize {
    const hdr_size = @sizeOf(DnsHeader);
    if (out_pkt.len < hdr_size + domain.len + 6) return error.BufferTooSmall;

    const hdr = DnsHeader.initQuery(id);
    @memcpy(out_pkt[0..hdr_size], std.mem.asBytes(&hdr));

    const qname_len = try encodeQname(domain, out_pkt[hdr_size..]);
    var idx = hdr_size + qname_len;

    // QTYPE: AAAA (0x001C = 28)
    out_pkt[idx] = 0x00;
    out_pkt[idx + 1] = 0x1C;
    idx += 2;

    // QCLASS: IN (0x0001)
    out_pkt[idx] = 0x00;
    out_pkt[idx + 1] = 0x01;
    idx += 2;

    return idx;
}

/// Parses a DNS response payload and extracts the first matching IPv6 AAAA record address.
pub fn parseDnsAaaaResponse(response: []const u8, expected_id: u16) !?[16]u8 {
    const hdr = DnsHeader.fromSlice(response) orelse return error.ResponseTooShort;
    const resp_id = std.mem.bigToNative(u16, hdr.id);
    if (expected_id != 0 and resp_id != expected_id) return error.TransactionIdMismatch;

    const flags = std.mem.bigToNative(u16, hdr.flags);
    const rcode = flags & 0x000F;
    if (rcode != 0) return null;

    const ancount = std.mem.bigToNative(u16, hdr.ancount);
    if (ancount == 0) return null;

    const qdcount = std.mem.bigToNative(u16, hdr.qdcount);
    var cursor: usize = @sizeOf(DnsHeader);

    var q_idx: usize = 0;
    while (q_idx < qdcount and cursor < response.len) : (q_idx += 1) {
        while (cursor < response.len) {
            const b = response[cursor];
            if (b == 0) {
                cursor += 1;
                break;
            } else if ((b & 0xC0) == 0xC0) {
                cursor += 2;
                break;
            } else {
                cursor += 1 + @as(usize, b);
            }
        }
        cursor += 4;
    }

    var a_idx: usize = 0;
    while (a_idx < ancount and cursor < response.len) : (a_idx += 1) {
        if (cursor < response.len and (response[cursor] & 0xC0) == 0xC0) {
            cursor += 2;
        } else {
            while (cursor < response.len) {
                const b = response[cursor];
                if (b == 0) {
                    cursor += 1;
                    break;
                } else if ((b & 0xC0) == 0xC0) {
                    cursor += 2;
                    break;
                } else {
                    cursor += 1 + @as(usize, b);
                }
            }
        }

        if (cursor + 10 > response.len) return null;

        const atype = std.mem.readInt(u16, response[cursor..][0..2], .big);
        const aclass = std.mem.readInt(u16, response[cursor + 2 ..][0..2], .big);
        const rdlen = std.mem.readInt(u16, response[cursor + 8 ..][0..2], .big);
        cursor += 10;

        if (cursor + rdlen > response.len) return null;

        // If Type AAAA (28) and Class IN (1) and RDLENGTH == 16
        if (atype == 28 and aclass == 1 and rdlen == 16) {
            var ip: [16]u8 = undefined;
            @memcpy(&ip, response[cursor .. cursor + 16]);
            return ip;
        }

        cursor += rdlen;
    }

    return null;
}

/// Encapsulates a DNS UDP Query into an Ethernet + IPv4 frame for transmission via e1000e NIC
pub fn buildDnsUdpFrame(
    src_mac: [6]u8,
    dst_mac: [6]u8,
    src_ip: [4]u8,
    dns_server_ip: [4]u8,
    src_port: u16,
    dns_payload: []const u8,
    out_frame: []u8,
) !usize {
    const total_udp_len = 8 + dns_payload.len;
    const total_ip_len = 20 + total_udp_len;
    const total_frame_len = 14 + total_ip_len;

    if (out_frame.len < total_frame_len) return error.BufferTooSmall;

    // 1. Ethernet Header (14 bytes)
    @memcpy(out_frame[0..6], &dst_mac);
    @memcpy(out_frame[6..12], &src_mac);
    out_frame[12] = 0x08;
    out_frame[13] = 0x00; // EtherType: IPv4

    // 2. IPv4 Header (20 bytes)
    var ip_hdr = net.Ipv4Header.initDefault(src_ip, dns_server_ip, @as(u16, @intCast(total_ip_len)), net.IP_PROTO_UDP);
    ip_hdr.header_checksum = std.mem.nativeToBig(u16, ip_hdr.calculateChecksum());
    @memcpy(out_frame[14..34], std.mem.asBytes(&ip_hdr));

    // 3. UDP Header (8 bytes)
    const udp_hdr = net.UdpHeader.initDefault(src_port, DNS_PORT, @as(u16, @intCast(dns_payload.len)));
    @memcpy(out_frame[34..42], std.mem.asBytes(&udp_hdr));

    // 4. DNS Payload
    @memcpy(out_frame[42..total_frame_len], dns_payload);

    return total_frame_len;
}

test "dns: encodeQname" {
    var buf: [64]u8 = undefined;
    const len = try encodeQname("github.com", &buf);
    try std.testing.expectEqual(@as(usize, 12), len);
    try std.testing.expectEqualStrings("\x06github\x03com\x00", buf[0..len]);
}

test "dns: buildDnsQueryPacket" {
    var pkt: [128]u8 = undefined;
    const pkt_len = try buildDnsQueryPacket(0x1337, "google.com", &pkt);
    try std.testing.expect(pkt_len > @sizeOf(DnsHeader));
    const hdr = DnsHeader.fromSlice(&pkt).?;
    try std.testing.expectEqual(@as(u16, 0x1337), std.mem.bigToNative(u16, hdr.id));
    try std.testing.expectEqual(@as(u16, 1), std.mem.bigToNative(u16, hdr.qdcount));
}

test "dns: parseDnsResponse" {
    // Construct a mock DNS response for "example.com" -> 93.184.216.34
    var resp: [128]u8 = [_]u8{0} ** 128;
    var hdr = DnsHeader.initQuery(0x55AA);
    hdr.flags = std.mem.nativeToBig(u16, 0x8180); // Response, Recursion Desired, Recursion Available
    hdr.qdcount = std.mem.nativeToBig(u16, 1);
    hdr.ancount = std.mem.nativeToBig(u16, 1);
    @memcpy(resp[0..@sizeOf(DnsHeader)], std.mem.asBytes(&hdr));

    var idx: usize = @sizeOf(DnsHeader);
    const qlen = try encodeQname("example.com", resp[idx..]);
    idx += qlen;
    resp[idx] = 0x00;
    resp[idx + 1] = 0x01; // QTYPE A
    resp[idx + 2] = 0x00;
    resp[idx + 3] = 0x01; // QCLASS IN
    idx += 4;

    // Answer: Name pointer to 0x000C
    resp[idx] = 0xC0;
    resp[idx + 1] = 0x0C;
    idx += 2;
    resp[idx] = 0x00;
    resp[idx + 1] = 0x01;
    idx += 2; // TYPE A
    resp[idx] = 0x00;
    resp[idx + 1] = 0x01;
    idx += 2; // CLASS IN
    resp[idx] = 0x00;
    resp[idx + 1] = 0x00;
    resp[idx + 2] = 0x01;
    resp[idx + 3] = 0x2C;
    idx += 4; // TTL 300
    resp[idx] = 0x00;
    resp[idx + 1] = 0x04;
    idx += 2; // RDLENGTH 4
    resp[idx] = 93;
    resp[idx + 1] = 184;
    resp[idx + 2] = 216;
    resp[idx + 3] = 34;
    idx += 4; // 93.184.216.34

    const parsed_ip = try parseDnsResponse(resp[0..idx], 0x55AA);
    try std.testing.expect(parsed_ip != null);
    try std.testing.expectEqual([4]u8{ 93, 184, 216, 34 }, parsed_ip.?);
}

test "dns: DnsCache" {
    var cache: DnsCache = .{};
    try std.testing.expect(cache.lookup("github.com") == null);
    cache.insert("github.com", [4]u8{ 140, 82, 121, 4 }, 3600);
    const hit = cache.lookup("github.com");
    try std.testing.expect(hit != null);
    try std.testing.expectEqual([4]u8{ 140, 82, 121, 4 }, hit.?);
}

test "dns: buildDnsUdpFrame RFC 791 IPv4 checksum" {
    var pkt: [128]u8 = undefined;
    const pkt_len = try buildDnsQueryPacket(0x1337, "google.com", &pkt);
    var frame: [256]u8 = undefined;
    const flen = try buildDnsUdpFrame(
        [6]u8{ 0xd8, 0x9e, 0xf3, 0x83, 0x2c, 0x73 },
        [6]u8{ 0x00, 0x11, 0x22, 0x33, 0x44, 0x55 },
        [4]u8{ 10, 10, 1, 143 },
        [4]u8{ 1, 1, 1, 1 },
        53123,
        pkt[0..pkt_len],
        &frame,
    );
    try std.testing.expect(flen >= 14 + 20 + 8 + pkt_len);
    try std.testing.expectEqual(@as(u16, 0), net.computeIpv4Checksum(frame[14..34]));
}
