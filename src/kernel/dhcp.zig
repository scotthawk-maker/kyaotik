const std = @import("std");
const net = @import("net.zig");

// ============================================================================
// KYAOTIK IN-KERNEL DHCP CLIENT (RFC 2131 / RFC 2132)
// Universal Plug-and-Play Zero-Configuration Networking
// ============================================================================

pub const DHCP_SERVER_PORT: u16 = 67;
pub const DHCP_CLIENT_PORT: u16 = 68;

pub const DHCP_OP_BOOTREQUEST: u8 = 1;
pub const DHCP_OP_BOOTREPLY: u8 = 2;

pub const DHCP_HTYPE_ETHERNET: u8 = 1;
pub const DHCP_HLEN_ETHERNET: u8 = 6;

pub const DHCP_MAGIC_COOKIE: [4]u8 = [_]u8{ 0x63, 0x82, 0x53, 0x63 };

// DHCP Option Codes (RFC 2132)
pub const DHCP_OPT_PAD: u8 = 0;
pub const DHCP_OPT_SUBNET_MASK: u8 = 1;
pub const DHCP_OPT_ROUTER: u8 = 3;
pub const DHCP_OPT_DNS: u8 = 6;
pub const DHCP_OPT_HOSTNAME: u8 = 12;
pub const DHCP_OPT_REQUESTED_IP: u8 = 50;
pub const DHCP_OPT_LEASE_TIME: u8 = 51;
pub const DHCP_OPT_MSG_TYPE: u8 = 53;
pub const DHCP_OPT_SERVER_ID: u8 = 54;
pub const DHCP_OPT_PARAM_REQUEST_LIST: u8 = 55;
pub const DHCP_OPT_VENDOR_CLASS: u8 = 60;
pub const DHCP_OPT_END: u8 = 255;

// DHCP Message Types (Option 53 Values)
pub const DHCP_MSG_DISCOVER: u8 = 1;
pub const DHCP_MSG_OFFER: u8 = 2;
pub const DHCP_MSG_REQUEST: u8 = 3;
pub const DHCP_MSG_DECLINE: u8 = 4;
pub const DHCP_MSG_ACK: u8 = 5;
pub const DHCP_MSG_NAK: u8 = 6;
pub const DHCP_MSG_RELEASE: u8 = 7;
pub const DHCP_MSG_INFORM: u8 = 8;

pub const DhcpLease = struct {
    ip: [4]u8,
    netmask: [4]u8,
    gateway: [4]u8,
    dns: [4]u8,
    server_id: [4]u8,
    lease_time_sec: u32,
};

pub const DhcpOffer = struct {
    offered_ip: [4]u8,
    server_id: [4]u8,
    netmask: [4]u8,
    gateway: [4]u8,
    dns: [4]u8,
    lease_time_sec: u32,
};

pub const BootpHeader = extern struct {
    op: u8,
    htype: u8,
    hlen: u8,
    hops: u8,
    xid: u32,
    secs: u16,
    flags: u16,
    ciaddr: [4]u8,
    yiaddr: [4]u8,
    siaddr: [4]u8,
    giaddr: [4]u8,
    chaddr: [16]u8,
    sname: [64]u8,
    file: [128]u8,
    magic_cookie: [4]u8,
};

const MIN_DHCP_PAYLOAD_LEN: usize = 300;

/// Formats an Ethernet + IPv4 + UDP broadcast frame encapsulating a DHCP payload
fn buildUdpBroadcastFrame(
    src_mac: [6]u8,
    src_port: u16,
    dst_port: u16,
    dhcp_payload_len: usize,
    out_frame: []u8,
) !usize {
    const total_udp_len = 8 + dhcp_payload_len;
    const total_ip_len = 20 + total_udp_len;
    const total_frame_len = 14 + total_ip_len;

    if (out_frame.len < total_frame_len) return error.BufferTooSmall;

    // 1. Ethernet Header (14 bytes)
    @memset(out_frame[0..6], 0xFF); // Broadcast FF:FF:FF:FF:FF:FF
    @memcpy(out_frame[6..12], &src_mac);
    out_frame[12] = 0x08;
    out_frame[13] = 0x00; // EtherType: IPv4

    // 2. IPv4 Header (20 bytes)
    out_frame[14] = 0x45; // Version 4, IHL 5
    out_frame[15] = 0x10; // DSCP / Low Delay
    std.mem.writeInt(u16, out_frame[16..18][0..2], @intCast(total_ip_len), .big);
    out_frame[18] = 0x00; // Identification
    out_frame[19] = 0x00;
    out_frame[20] = 0x00; // Flags / Frag Offset
    out_frame[21] = 0x00;
    out_frame[22] = 128; // TTL
    out_frame[23] = net.IP_PROTO_UDP;
    out_frame[24] = 0x00; // Checksum placeholder
    out_frame[25] = 0x00;
    @memset(out_frame[26..30], 0x00); // Src IP: 0.0.0.0
    @memset(out_frame[30..34], 0xFF); // Dst IP: 255.255.255.255

    // Compute IPv4 Header Checksum
    const ip_chk = net.computeInternetChecksum(out_frame[14..34]);
    std.mem.writeInt(u16, out_frame[24..26][0..2], ip_chk, .big);

    // 3. UDP Header (8 bytes)
    std.mem.writeInt(u16, out_frame[34..36][0..2], src_port, .big);
    std.mem.writeInt(u16, out_frame[36..38][0..2], dst_port, .big);
    std.mem.writeInt(u16, out_frame[38..40][0..2], @intCast(total_udp_len), .big);
    out_frame[40] = 0x00; // UDP Checksum: 0 (disabled in IPv4)
    out_frame[41] = 0x00;

    return total_frame_len;
}

/// Builds a complete RFC 2131 DHCPDISCOVER broadcast Ethernet frame
pub fn buildDiscover(mac: [6]u8, xid: u32, preferred_ip: ?[4]u8, out_frame: []u8) !usize {
    const hdr_offset = 14 + 20 + 8; // 42 bytes
    if (out_frame.len < hdr_offset + @sizeOf(BootpHeader) + 64) return error.BufferTooSmall;

    var bp: BootpHeader = std.mem.zeroes(BootpHeader);
    bp.op = DHCP_OP_BOOTREQUEST;
    bp.htype = DHCP_HTYPE_ETHERNET;
    bp.hlen = DHCP_HLEN_ETHERNET;
    bp.hops = 0;
    bp.xid = std.mem.nativeToBig(u32, xid);
    bp.secs = 0;
    bp.flags = std.mem.nativeToBig(u16, 0x8000); // Broadcast flag
    @memcpy(bp.chaddr[0..6], &mac);
    @memcpy(&bp.magic_cookie, &DHCP_MAGIC_COOKIE);

    const bp_bytes = std.mem.asBytes(&bp);
    @memcpy(out_frame[hdr_offset .. hdr_offset + bp_bytes.len], bp_bytes);

    var opt_idx = hdr_offset + bp_bytes.len;

    // Option 53: DHCP Message Type = DHCPDISCOVER (1)
    out_frame[opt_idx] = DHCP_OPT_MSG_TYPE;
    out_frame[opt_idx + 1] = 1;
    out_frame[opt_idx + 2] = DHCP_MSG_DISCOVER;
    opt_idx += 3;

    // Option 50: Requested IP Address (preferred hint)
    if (preferred_ip) |pip| {
        out_frame[opt_idx] = DHCP_OPT_REQUESTED_IP;
        out_frame[opt_idx + 1] = 4;
        @memcpy(out_frame[opt_idx + 2 .. opt_idx + 6], &pip);
        opt_idx += 6;
    }

    // Option 12: Host Name = "kyaotik-node"
    const hostname = "kyaotik-node";
    out_frame[opt_idx] = DHCP_OPT_HOSTNAME;
    out_frame[opt_idx + 1] = @intCast(hostname.len);
    @memcpy(out_frame[opt_idx + 2 .. opt_idx + 2 + hostname.len], hostname);
    opt_idx += 2 + hostname.len;

    // Option 55: Parameter Request List (1=Subnet, 3=Router, 6=DNS)
    out_frame[opt_idx] = DHCP_OPT_PARAM_REQUEST_LIST;
    out_frame[opt_idx + 1] = 3;
    out_frame[opt_idx + 2] = DHCP_OPT_SUBNET_MASK;
    out_frame[opt_idx + 3] = DHCP_OPT_ROUTER;
    out_frame[opt_idx + 4] = DHCP_OPT_DNS;
    opt_idx += 5;

    // Option 60: Vendor Class Identifier = "KaOS-Sovereign-Unikernel"
    const vendor = "KaOS-Sovereign-Unikernel";
    out_frame[opt_idx] = DHCP_OPT_VENDOR_CLASS;
    out_frame[opt_idx + 1] = @intCast(vendor.len);
    @memcpy(out_frame[opt_idx + 2 .. opt_idx + 2 + vendor.len], vendor);
    opt_idx += 2 + vendor.len;

    // Option 255: End
    out_frame[opt_idx] = DHCP_OPT_END;
    opt_idx += 1;

    // Pad to minimum BOOTP payload length (300 bytes)
    const dhcp_len = opt_idx - hdr_offset;
    const final_dhcp_len = @max(dhcp_len, MIN_DHCP_PAYLOAD_LEN);
    if (final_dhcp_len > dhcp_len) {
        @memset(out_frame[opt_idx .. hdr_offset + final_dhcp_len], 0);
    }

    return buildUdpBroadcastFrame(mac, DHCP_CLIENT_PORT, DHCP_SERVER_PORT, final_dhcp_len, out_frame);
}

/// Parses an incoming Ethernet frame; if it is a valid DHCPOFFER matching xid and MAC, returns DhcpOffer
/// A lease address the node can actually use: not 0.0.0.0/8, loopback, or
/// multicast / reserved / broadcast (224.0.0.0 and up). Rejects junk from rogue servers.
pub fn isUsableLeaseIp(ip: [4]u8) bool {
    return ip[0] != 0 and ip[0] != 127 and ip[0] < 224;
}

pub fn parseOffer(packet: []const u8, mac: [6]u8, xid: u32) ?DhcpOffer {
    if (packet.len < 14 + 20 + 8 + @sizeOf(BootpHeader)) return null;

    // Ethernet
    const eth = net.EthernetHeader.fromSlice(packet) orelse return null;
    if (std.mem.bigToNative(u16, eth.ethertype) != net.ETHERTYPE_IPV4) return null;

    // IPv4
    const ipv4 = net.Ipv4Header.fromSlice(packet[14..]) orelse return null;
    if (ipv4.protocol != net.IP_PROTO_UDP) return null;
    const ihl_bytes = @as(usize, ipv4.ver_ihl & 0x0F) * 4;
    if (ihl_bytes < 20 or packet.len < 14 + ihl_bytes + 8 + @sizeOf(BootpHeader)) return null;

    // UDP
    const udp_offset = 14 + ihl_bytes;
    const dst_port = std.mem.readInt(u16, packet[udp_offset + 2 .. udp_offset + 4][0..2], .big);
    if (dst_port != DHCP_CLIENT_PORT) return null;

    // BOOTP / DHCP
    const bp_offset = udp_offset + 8;
    const bp: *align(1) const BootpHeader = @ptrCast(packet[bp_offset .. bp_offset + @sizeOf(BootpHeader)].ptr);

    if (bp.op != DHCP_OP_BOOTREPLY) return null;
    if (std.mem.bigToNative(u32, bp.xid) != xid) return null;
    if (!std.mem.eql(u8, bp.chaddr[0..6], &mac)) return null;
    if (!std.mem.eql(u8, &bp.magic_cookie, &DHCP_MAGIC_COOKIE)) return null;
    if (!isUsableLeaseIp(bp.yiaddr)) return null;

    var offer = DhcpOffer{
        .offered_ip = bp.yiaddr,
        .server_id = [_]u8{ 0, 0, 0, 0 },
        .netmask = [_]u8{ 255, 255, 255, 0 },
        .gateway = [_]u8{ 0, 0, 0, 0 },
        .dns = [_]u8{ 1, 1, 1, 1 },
        .lease_time_sec = 86400,
    };

    var is_offer = false;
    var opt_idx = bp_offset + @sizeOf(BootpHeader);
    while (opt_idx < packet.len) {
        const opt_code = packet[opt_idx];
        if (opt_code == DHCP_OPT_END) break;
        if (opt_code == DHCP_OPT_PAD) {
            opt_idx += 1;
            continue;
        }
        if (opt_idx + 1 >= packet.len) break;
        const opt_len = packet[opt_idx + 1];
        const val_start = opt_idx + 2;
        const val_end = val_start + opt_len;
        if (val_end > packet.len) break;

        switch (opt_code) {
            DHCP_OPT_MSG_TYPE => {
                if (opt_len >= 1 and packet[val_start] == DHCP_MSG_OFFER) {
                    is_offer = true;
                }
            },
            DHCP_OPT_SERVER_ID => {
                if (opt_len >= 4) @memcpy(&offer.server_id, packet[val_start .. val_start + 4]);
            },
            DHCP_OPT_SUBNET_MASK => {
                if (opt_len >= 4) @memcpy(&offer.netmask, packet[val_start .. val_start + 4]);
            },
            DHCP_OPT_ROUTER => {
                if (opt_len >= 4) @memcpy(&offer.gateway, packet[val_start .. val_start + 4]);
            },
            DHCP_OPT_DNS => {
                if (opt_len >= 4) @memcpy(&offer.dns, packet[val_start .. val_start + 4]);
            },
            DHCP_OPT_LEASE_TIME => {
                if (opt_len >= 4) {
                    offer.lease_time_sec = std.mem.readInt(u32, packet[val_start .. val_start + 4][0..4], .big);
                }
            },
            else => {},
        }
        opt_idx = val_end;
    }

    if (!is_offer) return null;
    return offer;
}

/// Builds a complete RFC 2131 DHCPREQUEST broadcast Ethernet frame
pub fn buildRequest(
    mac: [6]u8,
    xid: u32,
    requested_ip: [4]u8,
    server_id: [4]u8,
    out_frame: []u8,
) !usize {
    const hdr_offset = 14 + 20 + 8; // 42 bytes
    if (out_frame.len < hdr_offset + @sizeOf(BootpHeader) + 64) return error.BufferTooSmall;

    var bp: BootpHeader = std.mem.zeroes(BootpHeader);
    bp.op = DHCP_OP_BOOTREQUEST;
    bp.htype = DHCP_HTYPE_ETHERNET;
    bp.hlen = DHCP_HLEN_ETHERNET;
    bp.hops = 0;
    bp.xid = std.mem.nativeToBig(u32, xid);
    bp.secs = 0;
    bp.flags = std.mem.nativeToBig(u16, 0x8000); // Broadcast flag
    @memcpy(bp.chaddr[0..6], &mac);
    @memcpy(&bp.magic_cookie, &DHCP_MAGIC_COOKIE);

    const bp_bytes = std.mem.asBytes(&bp);
    @memcpy(out_frame[hdr_offset .. hdr_offset + bp_bytes.len], bp_bytes);

    var opt_idx = hdr_offset + bp_bytes.len;

    // Option 53: DHCP Message Type = DHCPREQUEST (3)
    out_frame[opt_idx] = DHCP_OPT_MSG_TYPE;
    out_frame[opt_idx + 1] = 1;
    out_frame[opt_idx + 2] = DHCP_MSG_REQUEST;
    opt_idx += 3;

    // Option 50: Requested IP Address
    out_frame[opt_idx] = DHCP_OPT_REQUESTED_IP;
    out_frame[opt_idx + 1] = 4;
    @memcpy(out_frame[opt_idx + 2 .. opt_idx + 6], &requested_ip);
    opt_idx += 6;

    // Option 54: Server Identifier
    out_frame[opt_idx] = DHCP_OPT_SERVER_ID;
    out_frame[opt_idx + 1] = 4;
    @memcpy(out_frame[opt_idx + 2 .. opt_idx + 6], &server_id);
    opt_idx += 6;

    // Option 12: Host Name = "kyaotik-node"
    const hostname = "kyaotik-node";
    out_frame[opt_idx] = DHCP_OPT_HOSTNAME;
    out_frame[opt_idx + 1] = @intCast(hostname.len);
    @memcpy(out_frame[opt_idx + 2 .. opt_idx + 2 + hostname.len], hostname);
    opt_idx += 2 + hostname.len;

    // Option 55: Parameter Request List (1=Subnet, 3=Router, 6=DNS)
    out_frame[opt_idx] = DHCP_OPT_PARAM_REQUEST_LIST;
    out_frame[opt_idx + 1] = 3;
    out_frame[opt_idx + 2] = DHCP_OPT_SUBNET_MASK;
    out_frame[opt_idx + 3] = DHCP_OPT_ROUTER;
    out_frame[opt_idx + 4] = DHCP_OPT_DNS;
    opt_idx += 5;

    // Option 255: End
    out_frame[opt_idx] = DHCP_OPT_END;
    opt_idx += 1;

    // Pad to minimum BOOTP payload length (300 bytes)
    const dhcp_len = opt_idx - hdr_offset;
    const final_dhcp_len = @max(dhcp_len, MIN_DHCP_PAYLOAD_LEN);
    if (final_dhcp_len > dhcp_len) {
        @memset(out_frame[opt_idx .. hdr_offset + final_dhcp_len], 0);
    }

    return buildUdpBroadcastFrame(mac, DHCP_CLIENT_PORT, DHCP_SERVER_PORT, final_dhcp_len, out_frame);
}

/// Parses an incoming Ethernet frame; if it is a valid DHCPACK matching xid and MAC, returns DhcpLease
pub fn parseAck(packet: []const u8, mac: [6]u8, xid: u32, fallback_offer: DhcpOffer) ?DhcpLease {
    if (packet.len < 14 + 20 + 8 + @sizeOf(BootpHeader)) return null;

    // Ethernet
    const eth = net.EthernetHeader.fromSlice(packet) orelse return null;
    if (std.mem.bigToNative(u16, eth.ethertype) != net.ETHERTYPE_IPV4) return null;

    // IPv4
    const ipv4 = net.Ipv4Header.fromSlice(packet[14..]) orelse return null;
    if (ipv4.protocol != net.IP_PROTO_UDP) return null;
    const ihl_bytes = @as(usize, ipv4.ver_ihl & 0x0F) * 4;
    if (ihl_bytes < 20 or packet.len < 14 + ihl_bytes + 8 + @sizeOf(BootpHeader)) return null;

    // UDP
    const udp_offset = 14 + ihl_bytes;
    const dst_port = std.mem.readInt(u16, packet[udp_offset + 2 .. udp_offset + 4][0..2], .big);
    if (dst_port != DHCP_CLIENT_PORT) return null;

    // BOOTP / DHCP
    const bp_offset = udp_offset + 8;
    const bp: *align(1) const BootpHeader = @ptrCast(packet[bp_offset .. bp_offset + @sizeOf(BootpHeader)].ptr);

    if (bp.op != DHCP_OP_BOOTREPLY) return null;
    if (std.mem.bigToNative(u32, bp.xid) != xid) return null;
    if (!std.mem.eql(u8, bp.chaddr[0..6], &mac)) return null;
    if (!std.mem.eql(u8, &bp.magic_cookie, &DHCP_MAGIC_COOKIE)) return null;

    var lease = DhcpLease{
        .ip = if (isUsableLeaseIp(bp.yiaddr)) bp.yiaddr else fallback_offer.offered_ip,
        .netmask = fallback_offer.netmask,
        .gateway = fallback_offer.gateway,
        .dns = fallback_offer.dns,
        .server_id = fallback_offer.server_id,
        .lease_time_sec = fallback_offer.lease_time_sec,
    };

    var is_ack = false;
    var opt_idx = bp_offset + @sizeOf(BootpHeader);
    while (opt_idx < packet.len) {
        const opt_code = packet[opt_idx];
        if (opt_code == DHCP_OPT_END) break;
        if (opt_code == DHCP_OPT_PAD) {
            opt_idx += 1;
            continue;
        }
        if (opt_idx + 1 >= packet.len) break;
        const opt_len = packet[opt_idx + 1];
        const val_start = opt_idx + 2;
        const val_end = val_start + opt_len;
        if (val_end > packet.len) break;

        switch (opt_code) {
            DHCP_OPT_MSG_TYPE => {
                if (opt_len >= 1 and packet[val_start] == DHCP_MSG_ACK) {
                    is_ack = true;
                }
            },
            DHCP_OPT_SERVER_ID => {
                if (opt_len >= 4) @memcpy(&lease.server_id, packet[val_start .. val_start + 4]);
            },
            DHCP_OPT_SUBNET_MASK => {
                if (opt_len >= 4) @memcpy(&lease.netmask, packet[val_start .. val_start + 4]);
            },
            DHCP_OPT_ROUTER => {
                if (opt_len >= 4) @memcpy(&lease.gateway, packet[val_start .. val_start + 4]);
            },
            DHCP_OPT_DNS => {
                if (opt_len >= 4) @memcpy(&lease.dns, packet[val_start .. val_start + 4]);
            },
            DHCP_OPT_LEASE_TIME => {
                if (opt_len >= 4) {
                    lease.lease_time_sec = std.mem.readInt(u32, packet[val_start .. val_start + 4][0..4], .big);
                }
            },
            else => {},
        }
        opt_idx = val_end;
    }

    if (!is_ack) return null;
    return lease;
}
