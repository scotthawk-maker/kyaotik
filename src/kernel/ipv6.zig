const std = @import("std");
const cpuid = @import("cpuid.zig");

// ============================================================================
// KYAOTIK BARE-METAL IPV6 STACK & DEFENSE SHIELD (RFC 8200 / RFC 4861 / RFC 7217)
// Ring 0 SLAAC, ICMPv6, RA Guard, Extension Header Sanitizer, and Chaotic IID
// ============================================================================

pub const IPV6_ADDR_LEN: usize = 16;
pub const IPV6_HEADER_LEN: usize = 40;
pub const ETHERTYPE_IPV6: u16 = 0x86DD;

// Next Header Protocol Types
pub const NEXT_HEADER_HOPOPT: u8 = 0;
pub const NEXT_HEADER_TCP: u8 = 6;
pub const NEXT_HEADER_UDP: u8 = 17;
pub const NEXT_HEADER_ROUTING: u8 = 43;
pub const NEXT_HEADER_FRAGMENT: u8 = 44;
pub const NEXT_HEADER_ESP: u8 = 50;
pub const NEXT_HEADER_AH: u8 = 51;
pub const NEXT_HEADER_ICMPV6: u8 = 58;
pub const NEXT_HEADER_NONE: u8 = 59;
pub const NEXT_HEADER_DESTOPT: u8 = 60;

// ICMPv6 Types
pub const ICMPV6_ECHO_REQUEST: u8 = 128;
pub const ICMPV6_ECHO_REPLY: u8 = 129;
pub const ICMPV6_ROUTER_SOLICIT: u8 = 133;
pub const ICMPV6_ROUTER_ADVERT: u8 = 134;
pub const ICMPV6_NEIGHBOR_SOLICIT: u8 = 135;
pub const ICMPV6_NEIGHBOR_ADVERT: u8 = 136;

pub const Ipv6Address = [16]u8;

pub const Ipv6Header = extern struct {
    vtc_fl: u32 align(1), // Version (4b), Traffic Class (8b), Flow Label (20b)
    payload_length: u16 align(1),
    next_header: u8 align(1),
    hop_limit: u8 align(1),
    src_ip: Ipv6Address align(1),
    dst_ip: Ipv6Address align(1),

    pub fn getVersion(self: *const Ipv6Header) u4 {
        const be = std.mem.bigToNative(u32, self.vtc_fl);
        return @truncate(be >> 28);
    }

    pub fn getPayloadLength(self: *const Ipv6Header) u16 {
        return std.mem.bigToNative(u16, self.payload_length);
    }
};

pub const Icmpv6Header = extern struct {
    msg_type: u8 align(1),
    code: u8 align(1),
    checksum: u16 align(1),
    body: [4]u8 align(1),
};

pub fn ipv6Equal(a: Ipv6Address, b: Ipv6Address) bool {
    return std.mem.eql(u8, &a, &b);
}

/// Checks if IPv6 address is Link-Local (fe80::/10)
pub fn isLinkLocal(addr: Ipv6Address) bool {
    return addr[0] == 0xFE and (addr[1] & 0xC0) == 0x80;
}

/// Checks if IPv6 address is Loopback (::1)
pub fn isLoopback(addr: Ipv6Address) bool {
    var i: usize = 0;
    while (i < 15) : (i += 1) {
        if (addr[i] != 0) return false;
    }
    return addr[15] == 1;
}

/// Checks if IPv6 address is in RFC 4193 Unique Local space (fc00::/7)
pub fn isUniqueLocal(addr: Ipv6Address) bool {
    return (addr[0] & 0xFE) == 0xFC;
}

/// Generates SLAAC EUI-64 Link-Local IPv6 address from physical NIC MAC
pub fn generateEui64LinkLocal(mac: [6]u8) Ipv6Address {
    var addr: Ipv6Address = [_]u8{0} ** 16;
    addr[0] = 0xFE;
    addr[1] = 0x80;
    // Modified EUI-64: invert Universal/Local bit (bit 1 of first byte)
    addr[8] = mac[0] ^ 0x02;
    addr[9] = mac[1];
    addr[10] = mac[2];
    addr[11] = 0xFF;
    addr[12] = 0xFE;
    addr[13] = mac[3];
    addr[14] = mac[4];
    addr[15] = mac[5];
    return addr;
}

/// Formats 128-bit IPv6 address into readable hexadecimal string
pub fn formatIpv6(addr: Ipv6Address, out_buf: []u8) []const u8 {
    var cursor: usize = 0;
    var i: usize = 0;
    while (i < 16) : (i += 2) {
        if (i > 0 and cursor < out_buf.len) {
            out_buf[cursor] = ':';
            cursor += 1;
        }
        const word: u16 = (@as(u16, addr[i]) << 8) | @as(u16, addr[i + 1]);
        const formatted = std.fmt.bufPrint(out_buf[cursor..], "{x}", .{word}) catch break;
        cursor += formatted.len;
    }
    return out_buf[0..cursor];
}

/// Parses IPv6 address string into 16-byte raw array
pub fn parseIpv6String(str: []const u8) ?Ipv6Address {
    if (str.len == 0 or str.len > 45) return null;

    // Fast handle loopback "::1"
    if (std.mem.eql(u8, str, "::1")) {
        var addr: Ipv6Address = [_]u8{0} ** 16;
        addr[15] = 1;
        return addr;
    }

    var addr: Ipv6Address = [_]u8{0} ** 16;
    var word_idx: usize = 0;
    var it = std.mem.splitScalar(u8, str, ':');
    while (it.next()) |part| {
        if (part.len == 0) continue;
        if (word_idx >= 8) return null;
        const val = std.fmt.parseInt(u16, part, 16) catch return null;
        addr[word_idx * 2] = @truncate(val >> 8);
        addr[word_idx * 2 + 1] = @truncate(val & 0xFF);
        word_idx += 1;
    }

    if (word_idx > 0) return addr;
    return null;
}
