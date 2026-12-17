const std = @import("std");
const net = @import("net.zig");
const dns = @import("dns.zig");
const cpuid = @import("cpuid.zig");
const security = @import("security.zig");
const storage = @import("storage.zig");
const watchdog = @import("watchdog.zig");
const tls = std.crypto.tls;

// ============================================================================
// KYAOTIK IN-KERNEL BARE-METAL HTTP & HTTPS CLIENT (RFC 2616 / RFC 7230)
// Autonomous Outbound Internet Egress for Ring-0 AI Agents
// ============================================================================

pub const ParsedUrl = struct {
    scheme: []const u8,
    host: []const u8,
    port: u16,
    path: []const u8,
    is_tls: bool,

    pub fn parse(url: []const u8) !ParsedUrl {
        if (url.len == 0) return error.EmptyUrl;

        var scheme: []const u8 = "http";
        var is_tls: bool = false;
        var default_port: u16 = 80;
        var remainder: []const u8 = url;

        if (std.mem.startsWith(u8, url, "https://")) {
            scheme = "https";
            is_tls = true;
            default_port = 443;
            remainder = url[8..];
        } else if (std.mem.startsWith(u8, url, "http://")) {
            scheme = "http";
            is_tls = false;
            default_port = 80;
            remainder = url[7..];
        }

        // Find path delimiter '/'
        var host_part: []const u8 = remainder;
        var path_part: []const u8 = "/";

        if (std.mem.indexOfScalar(u8, remainder, '/')) |slash_idx| {
            host_part = remainder[0..slash_idx];
            path_part = remainder[slash_idx..];
        }

        // Check for custom port in host (e.g. host:port)
        var port: u16 = default_port;
        var host: []const u8 = host_part;

        if (std.mem.indexOfScalar(u8, host_part, ':')) |colon_idx| {
            host = host_part[0..colon_idx];
            const port_str = host_part[colon_idx + 1 ..];
            port = std.fmt.parseInt(u16, port_str, 10) catch default_port;
        }

        return .{
            .scheme = scheme,
            .host = host,
            .port = port,
            .path = path_part,
            .is_tls = is_tls,
        };
    }
};

pub const HttpResponse = struct {
    status_code: u16,
    status_text: []const u8,
    headers: []const u8,
    body: []const u8,
    total_bytes: usize,

    pub fn parse(raw: []const u8) ?HttpResponse {
        if (raw.len < 12) return null;
        if (!std.mem.startsWith(u8, raw, "HTTP/1.0 ") and !std.mem.startsWith(u8, raw, "HTTP/1.1 ")) {
            return null;
        }

        // Parse status code: e.g. "HTTP/1.1 200 OK\r\n"
        const status_code_str = raw[9..12];
        const status_code = std.fmt.parseInt(u16, status_code_str, 10) catch return null;

        // Find end of status line (bounded to header region)
        const scan_limit = @min(raw.len, 65536);
        const status_line_end = std.mem.indexOf(u8, raw[0..scan_limit], "\r\n") orelse return null;
        const status_text = if (status_line_end > 13) raw[13..status_line_end] else "";

        // Find end of headers ("\r\n\r\n") within scan_limit
        var headers: []const u8 = "";
        var body: []const u8 = "";

        if (std.mem.indexOf(u8, raw[0..scan_limit], "\r\n\r\n")) |hdr_end| {
            headers = if (hdr_end >= status_line_end + 2) raw[status_line_end + 2 .. hdr_end] else ""; // "HTTP/1.1 302 \r\n\r\n": no header lines
            body = raw[hdr_end + 4 ..];
        } else {
            headers = raw[status_line_end + 2 ..];
        }

        return .{
            .status_code = status_code,
            .status_text = status_text,
            .headers = headers,
            .body = body,
            .total_bytes = raw.len,
        };
    }

    /// Extracts Location header if present in response headers
    pub fn getLocation(self: HttpResponse) ?[]const u8 {
        const markers = [_][]const u8{ "Location: ", "location: " };
        for (markers) |marker| {
            if (std.mem.indexOf(u8, self.headers, marker)) |idx| {
                const start = idx + marker.len;
                if (std.mem.indexOf(u8, self.headers[start..], "\r\n")) |end| {
                    return std.mem.trim(u8, self.headers[start .. start + end], " \t");
                }
            }
        }
        return null;
    }
};

/// Formats a complete HTTP/1.1 request wire buffer
pub fn buildHttpRequest(
    method: []const u8,
    path: []const u8,
    host: []const u8,
    body: []const u8,
    out_buf: []u8,
) !usize {
    return buildHttpRequestWithHeaders(method, path, host, "", body, out_buf);
}

fn hasCustomContentType(extra_headers: []const u8) bool {
    var it = std.mem.splitScalar(u8, extra_headers, '\n');
    const prefix = "content-type:";
    while (it.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len >= prefix.len and std.ascii.eqlIgnoreCase(line[0..prefix.len], prefix)) return true;
    }
    return false;
}

/// Formats an HTTP/1.1 request wire buffer with optional extra header lines (`\n` or `\r\n` delimited).
pub fn buildHttpRequestWithHeaders(
    method: []const u8,
    path: []const u8,
    host: []const u8,
    extra_headers: []const u8,
    body: []const u8,
    out_buf: []u8,
) !usize {
    var cursor: usize = 0;
    const line1 = try std.fmt.bufPrint(out_buf[cursor..], "{s} {s} HTTP/1.1\r\nHost: {s}\r\nUser-Agent: KaOS-Agent/1.0 (Bare-Metal x86_64; Ring 0)\r\nAccept: */*\r\nConnection: close\r\n", .{ method, path, host });
    cursor += line1.len;

    if (extra_headers.len > 0) {
        var it = std.mem.splitScalar(u8, extra_headers, '\n');
        while (it.next()) |raw_line| {
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (line.len == 0) continue;
            if (std.mem.indexOfScalar(u8, line, ':') == null) return error.InvalidHeaderLine;
            const hdr = try std.fmt.bufPrint(out_buf[cursor..], "{s}\r\n", .{line});
            cursor += hdr.len;
        }
    }

    if (body.len > 0) {
        if (hasCustomContentType(extra_headers)) {
            const line2 = try std.fmt.bufPrint(out_buf[cursor..], "Content-Length: {d}\r\n", .{body.len});
            cursor += line2.len;
        } else {
            const line2 = try std.fmt.bufPrint(out_buf[cursor..], "Content-Length: {d}\r\nContent-Type: application/json\r\n", .{body.len});
            cursor += line2.len;
        }
    }

    if (cursor + 2 > out_buf.len) return error.BufferTooSmall;
    out_buf[cursor] = '\r';
    out_buf[cursor + 1] = '\n';
    cursor += 2;

    if (body.len > 0) {
        if (cursor + body.len > out_buf.len) return error.BufferTooSmall;
        @memcpy(out_buf[cursor .. cursor + body.len], body);
        cursor += body.len;
    }

    return cursor;
}

/// Formats a modern browser chameleon HTTP/1.1 request wire buffer for sovereign web discovery.
/// Enforces 'Accept-Encoding: identity' so external web servers do not return compressed (gzip/br) streams.
pub fn buildBrowserHttpRequest(
    method: []const u8,
    path: []const u8,
    host: []const u8,
    body: []const u8,
    out_buf: []u8,
) !usize {
    var cursor: usize = 0;
    if (std.mem.eql(u8, host, "api.search.brave.com")) {
        // Key comes from BRAVE_API_KEY at build time; without one the Brave stage is skipped.
        const brave_key = @import("build_options").brave_api_key;
        if (brave_key.len == 0) return error.NoBraveKey;
        const brave_hdr = try std.fmt.bufPrint(
            out_buf[cursor..],
            "{s} {s} HTTP/1.1\r\n" ++
                "Host: {s}\r\n" ++
                "User-Agent: KaOS-EdgePipe/1.0 (Bare-Metal x86_64; Ring 0)\r\n" ++
                "Accept: application/json\r\n" ++
                "Accept-Encoding: identity\r\n" ++
                "X-Subscription-Token: {s}\r\n" ++
                "Connection: close\r\n\r\n",
            .{ method, path, host, brave_key },
        );
        return brave_hdr.len;
    }

    const line1 = try std.fmt.bufPrint(
        out_buf[cursor..],
        "{s} {s} HTTP/1.1\r\n" ++
            "Host: {s}\r\n" ++
            "User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36\r\n" ++
            "Accept: text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8\r\n" ++
            "Accept-Language: en-US,en;q=0.9\r\n" ++
            "Accept-Encoding: identity\r\n" ++
            "Sec-Ch-Ua: \"Chromium\";v=\"124\", \"Google Chrome\";v=\"124\", \"Not-A.Brand\";v=\"99\"\r\n" ++
            "Sec-Ch-Ua-Mobile: ?0\r\n" ++
            "Sec-Ch-Ua-Platform: \"Windows\"\r\n" ++
            "Sec-Fetch-Dest: document\r\n" ++
            "Sec-Fetch-Mode: navigate\r\n" ++
            "Sec-Fetch-Site: none\r\n" ++
            "Sec-Fetch-User: ?1\r\n" ++
            "Upgrade-Insecure-Requests: 1\r\n" ++
            "Connection: close\r\n",
        .{ method, path, host },
    );
    cursor += line1.len;

    if (body.len > 0) {
        const line2 = try std.fmt.bufPrint(out_buf[cursor..], "Content-Length: {d}\r\nContent-Type: application/x-www-form-urlencoded\r\n", .{body.len});
        cursor += line2.len;
    }

    if (cursor + 2 > out_buf.len) return error.BufferTooSmall;
    out_buf[cursor] = '\r';
    out_buf[cursor + 1] = '\n';
    cursor += 2;

    if (body.len > 0) {
        if (cursor + body.len > out_buf.len) return error.BufferTooSmall;
        @memcpy(out_buf[cursor .. cursor + body.len], body);
        cursor += body.len;
    }

    return cursor;
}

/// Parses an IPv4 address string like "10.10.1.118" or "140.82.121.4"
pub fn parseIpv4String(str: []const u8) ?[4]u8 {
    // One strict parser: the old loose loop read "1.2.3.4.evil.com" as 1.2.3.4.
    return security.parseIpv4String(str);
}

/// Resolves host string to IPv4 (IPv4 literal / localhost, DNS cache, live UDP DNS, then offline bootstrap fallbacks)
pub fn resolveHostToIp(host: []const u8) ?[4]u8 {
    // 1. Literal IPv4 or loopback check (e.g. "10.10.1.118", "localhost")
    if (parseIpv4String(host)) |ip| return ip;
    if (std.mem.eql(u8, host, "localhost")) return [4]u8{ 127, 0, 0, 1 };

    // 2. DNS Cache check
    if (dns.global_dns_cache.lookup(host)) |cached_ip| return cached_ip;

    // 3. Live DNS resolution over wire if transport and nameserver/gateway are available
    if (transport) |tr| {
        if (dns_server_ip orelse gateway_ip) |dns_srv| {
            if (dnsResolveHost(tr, host, dns_srv)) |ip| return ip;
        }
    }

    // 4. Known bootstrap host fallbacks (used when offline / transport == null or if live DNS fails)
    if (std.mem.eql(u8, host, "github.com")) return [4]u8{ 140, 82, 121, 4 };
    if (std.mem.eql(u8, host, "api.github.com")) return [4]u8{ 140, 82, 121, 6 };
    if (std.mem.eql(u8, host, "google.com")) return [4]u8{ 142, 250, 217, 110 };
    if (std.mem.eql(u8, host, "news.google.com")) return [4]u8{ 142, 251, 210, 110 };
    if (std.mem.eql(u8, host, "api.search.brave.com")) return [4]u8{ 15, 197, 138, 111 };
    if (std.mem.eql(u8, host, "search.brave.com")) return [4]u8{ 3, 170, 103, 100 };
    if (std.mem.eql(u8, host, "api.coingecko.com")) return [4]u8{ 104, 18, 28, 148 };
    if (std.mem.eql(u8, host, "news.ycombinator.com")) return [4]u8{ 209, 216, 230, 207 };
    if (std.mem.eql(u8, host, "cloudflare.com")) return [4]u8{ 104, 16, 132, 229 };
    if (std.mem.eql(u8, host, "api.kraken.com")) return [4]u8{ 104, 17, 185, 205 };
    if (std.mem.eql(u8, host, "api.duckduckgo.com")) return [4]u8{ 40, 89, 244, 232 };
    if (std.mem.eql(u8, host, "duckduckgo.com")) return [4]u8{ 40, 89, 244, 232 };
    if (std.mem.eql(u8, host, "html.duckduckgo.com")) return [4]u8{ 40, 89, 244, 232 };

    return null;
}

/// Dispatches an active UDP DNS query over the wire to server_ip (port 53),
/// parses the response, populates global_dns_cache, and returns the resolved IPv4.
fn dnsResolveHost(tr: Transport, host: []const u8, server_ip: [4]u8) ?[4]u8 {
    const is_lan = sameSubnet24(tr.local_ip, server_ip);
    const next_hop_ip = if (is_lan) server_ip else (gateway_ip orelse server_ip);
    const remote_mac = arpResolve(tr, next_hop_ip) orelse return null;

    var query_buf: [512]u8 = undefined;
    const query_id = @as(u16, @truncate(cpuid.CpuFeatures.rdtsc() & 0xFFFF));
    const q_len = dns.buildDnsQueryPacket(query_id, host, &query_buf) catch return null;

    var frame_buf: [1514]u8 = undefined;
    const src_port: u16 = 49152 + @as(u16, @truncate(cpuid.CpuFeatures.rdtsc() & 0x3FFF));
    const frame_len = dns.buildDnsUdpFrame(
        tr.local_mac,
        remote_mac,
        tr.local_ip,
        server_ip,
        src_port,
        query_buf[0..q_len],
        &frame_buf,
    ) catch return null;

    var tries: usize = 0;
    var rx_frame: [2048]u8 = undefined;
    while (tries < 3) : (tries += 1) {
        tr.send(frame_buf[0..frame_len]);
        const deadline = cpuid.CpuFeatures.getMonotonicMs() + 300;
        while (cpuid.CpuFeatures.getMonotonicMs() < deadline) {
            if (tr.poll(&rx_frame)) |n| {
                if (n >= 42) {
                    const ether_type = std.mem.readInt(u16, rx_frame[12..14], .big);
                    if (ether_type == 0x0800 and rx_frame[23] == net.IP_PROTO_UDP) {
                        const dst_port = std.mem.readInt(u16, rx_frame[36..38], .big);
                        if (dst_port == src_port) {
                            const udp_payload = rx_frame[42..n];
                            if (dns.parseDnsResponse(udp_payload, query_id) catch null) |ip| {
                                dns.global_dns_cache.insert(host, ip, 300);
                                return ip;
                            }
                        }
                    }
                }
            }
        }
    }
    return null;
}

/// Outbound frame transport, bound by the boot layer once a NIC + DHCP lease exist.
/// Single-threaded/cooperative: `poll` is non-blocking and returns the next RX frame length or null.
pub const Transport = struct {
    local_mac: net.MacAddress,
    local_ip: [4]u8,
    send: *const fn (frame: []const u8) void,
    poll: *const fn (dest: []u8) ?usize,
    /// Native NIC path with a dedicated network core: tell it which local TCP port is ours, and when we wait
    /// for an ARP reply, so it routes those frames to our ring (null on transports we poll directly).
    bind_port: ?*const fn (port: u16) void = null,
    arp_watch: ?*const fn (on: bool) void = null,
};
pub var transport: ?Transport = null;

/// Reusable static client TCP connection buffer to prevent 262 KiB stack allocations
/// in freestanding UEFI runtime where stack size is bounded.
var static_conn: net.TcpConnection = undefined;

fn initStaticConn(
    local_mac: net.MacAddress,
    remote_mac: net.MacAddress,
    local_ip: [4]u8,
    remote_ip: [4]u8,
    local_port: u16,
    remote_port: u16,
) *net.TcpConnection {
    if (transport) |t| if (t.bind_port) |bind| bind(local_port);
    static_conn.state = .closed;
    static_conn.local_mac = local_mac;
    static_conn.remote_mac = remote_mac;
    static_conn.local_ip = local_ip;
    static_conn.remote_ip = remote_ip;
    static_conn.local_port = local_port;
    static_conn.remote_port = remote_port;
    static_conn.local_seq = 0x2000;
    static_conn.remote_seq = 0;
    static_conn.rx_len = 0;
    static_conn.rx_sink = null;
    static_conn.stream_fn = null;
    static_conn.stream_ctx = null;
    return &static_conn;
}

fn sameSubnet24(a: [4]u8, b: [4]u8) bool {
    return a[0] == b[0] and a[1] == b[1] and a[2] == b[2];
}

fn setStatusText(res: *FetchResult, msg: []const u8) void {
    const n = @min(msg.len, res.status_text.len);
    @memcpy(res.status_text[0..n], msg[0..n]);
    res.status_text_len = @intCast(n);
}

/// ARP-resolves target_ip on the local subnet; retries the request until a reply or timeout.
fn arpResolve(tr: Transport, target_ip: [4]u8) ?net.MacAddress {
    if (tr.arp_watch) |w| w(true);
    defer if (tr.arp_watch) |w| w(false);
    var frame: [2048]u8 = undefined;
    const req = net.buildArpRequest(tr.local_mac, tr.local_ip, target_ip);
    var tries: usize = 0;
    while (tries < 5) : (tries += 1) {
        tr.send(&req);
        const deadline = cpuid.CpuFeatures.getMonotonicMs() + 200;
        while (cpuid.CpuFeatures.getMonotonicMs() < deadline) {
            if (tr.poll(&frame)) |n| {
                if (net.parseArpReply(frame[0..n], target_ip)) |mac| return mac;
            }
        }
    }
    return null;
}

/// Parses the raw HTTP response in `raw` into `res` + `out_body`.
fn parseResponseInto(raw: []const u8, res: *FetchResult, out_body: []u8) void {
    const r = HttpResponse.parse(raw) orelse {
        res.status_code = 502;
        setStatusText(res, "Bad Response");
        return;
    };
    res.status_code = r.status_code;
    setStatusText(res, r.status_text);
    const cap = @min(out_body.len, @as(usize, security.global_egress_policy.body_cap_bytes));
    const n = @min(r.body.len, cap);
    @memcpy(out_body[0..n], r.body[0..n]);
    res.body_len = n;
    res.policy_capped = n < r.body.len;
    res.success = r.status_code >= 200 and r.status_code < 400;
    if (r.status_code >= 301 and r.status_code <= 308) {
        if (r.getLocation()) |loc| {
            const clen = @min(loc.len, res.redirect_url.len);
            @memcpy(res.redirect_url[0..clen], loc[0..clen]);
            res.redirect_url_len = @as(u16, @intCast(clen));
        }
    }
}

var http_req_wire_buf: [6144]u8 = undefined;

/// Phase 1: active TCP client to a LAN peer on the same /24. ARP -> SYN/ACK handshake ->
/// send request -> drain response into out_body -> remote FIN closes it.
fn lanFetch(tr: Transport, parsed: ParsedUrl, method: []const u8, extra_headers: []const u8, body: []const u8, target_ip: [4]u8, res: *FetchResult, out_body: []u8) void {
    const is_lan = sameSubnet24(tr.local_ip, target_ip);
    const next_hop_ip = if (is_lan) target_ip else (gateway_ip orelse target_ip);
    const remote_mac = arpResolve(tr, next_hop_ip) orelse {
        res.status_code = 504;
        setStatusText(res, "ARP Timeout");
        return;
    };

    const local_port: u16 = 49152 + @as(u16, @truncate(cpuid.CpuFeatures.rdtsc() & 0x3FFF));
    const conn = initStaticConn(tr.local_mac, remote_mac, tr.local_ip, target_ip, local_port, parsed.port);
    defer if (tr.bind_port) |bind| bind(0); // release the client port (initStaticConn binds it)

    var pkt: [2048]u8 = undefined;
    var rx: [2048]u8 = undefined;

    const syn = conn.sendSyn(&pkt) orelse {
        res.status_code = 500;
        return;
    };
    tr.send(pkt[0..syn]);

    var deadline = cpuid.CpuFeatures.getMonotonicMs() + 2000;
    while (conn.state != .established and cpuid.CpuFeatures.getMonotonicMs() < deadline) {
        if (tr.poll(&rx)) |n| {
            if (conn.handlePacket(rx[0..n], &pkt) catch null) |r| tr.send(pkt[0..r]);
        }
    }
    if (conn.state != .established) {
        res.status_code = 504;
        setStatusText(res, "Connect Timeout");
        return;
    }

    const req_len = buildHttpRequestWithHeaders(method, parsed.path, parsed.host, extra_headers, body, &http_req_wire_buf) catch {
        res.status_code = 500;
        return;
    };
    var tx_off: usize = 0;
    while (tx_off < req_len) {
        const chunk_len = @min(req_len - tx_off, 1400);
        const data = conn.sendData(http_req_wire_buf[tx_off .. tx_off + chunk_len], &pkt) orelse {
            res.status_code = 500;
            return;
        };
        tr.send(pkt[0..data]);
        tx_off += chunk_len;
    }

    // Drain the response; ACK data segments, forward the FIN|ACK, stop once remote closes.
    deadline = cpuid.CpuFeatures.getMonotonicMs() + @min(@as(u64, 3000), @as(u64, security.global_egress_policy.deadline_ms));
    while (cpuid.CpuFeatures.getMonotonicMs() < deadline) {
        if (tr.poll(&rx)) |n| {
            const before = conn.rx_len;
            if (conn.handlePacket(rx[0..n], &pkt) catch null) |r| {
                tr.send(pkt[0..r]);
            } else if (conn.rx_len > before) {
                if (conn.sendAck(&pkt)) |a| tr.send(pkt[0..a]);
            }
            // reset() on final ACK wipes rx_len, so parse while it is still intact (last_ack)
            if (conn.state == .last_ack or conn.state == .closed) break;
            deadline = cpuid.CpuFeatures.getMonotonicMs() + 1000; // extend while bytes flow
        }
    }

    parseResponseInto(conn.rx_buf[0..conn.rx_len], res, out_body);

    // Laya Wire Sentry: Screen inbound payload for indirect prompt injection or poisoning
    if (laya_inbound_sentry_fn) |sentry| {
        if (res.body_len > 0 and !sentry(out_body[0..res.body_len])) {
            res.status_code = 403;
            setStatusText(res, "Laya Sentry: Inbound Quarantined");
            const p = std.fmt.bufPrint(out_body, "{{\"error\":\"POISON_QUARANTINED\",\"detail\":\"Laya intercepted untrusted prompt injection on wire\"}}", .{}) catch "";
            res.body_len = p.len;
        }
    }
}

// ============================================================================
// PURE-ZIG TLS 1.3 CLIENT ADAPTER (RFC 8446)
// Zero Libc, Zero OpenSSL, Sovereign Egress directly from Ring 0
// ============================================================================

var tls_sock_read_buf: [20480]u8 = undefined;
var tls_sock_write_buf: [20480]u8 = undefined;
var tls_read_buf: [20480]u8 = undefined;
var tls_write_buf: [20480]u8 = undefined;
var tls_raw_resp_buf: [65536]u8 = undefined;

const TlsSocketState = struct {
    tr: ?Transport = null,
    conn: ?*net.TcpConnection = null,
    rx_consumed: usize = 0,
    http_rx_start: usize = 0,
    pkt_buf: [2048]u8 = undefined,
    rx_buf: [2048]u8 = undefined,

    pub fn reset(self: *TlsSocketState, tr: Transport, conn: *net.TcpConnection) void {
        self.tr = tr;
        self.conn = conn;
        self.rx_consumed = 0;
        self.http_rx_start = 0;
        tls_sock_reader.seek = 0;
        tls_sock_reader.end = 0;
        tls_sock_writer.end = 0;
    }
};
var tls_state: TlsSocketState = .{};

fn fillTlsEntropy(out: *[tls.Client.Options.entropy_len]u8) void {
    var cursor: usize = 0;
    while (cursor < out.len) {
        var val: u64 = cpuid.CpuFeatures.rdrand64() orelse (cpuid.CpuFeatures.rdtsc() ^ 0x9e3779b97f4a7c15);
        if (val == 0) val = cpuid.CpuFeatures.rdtsc() +% 0x517cc1b727220a95;
        const copy_len = @min(8, out.len - cursor);
        const bytes: [8]u8 = @bitCast(val);
        @memcpy(out[cursor .. cursor + copy_len], bytes[0..copy_len]);
        cursor += copy_len;
    }
}

fn tlsReadStream(io_r: *std.Io.Reader, io_w: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
    _ = io_r;
    const dest = limit.slice(io_w.writableSliceGreedy(1) catch return error.ReadFailed);
    if (dest.len == 0) return 0;

    const tr = tls_state.tr orelse return error.ReadFailed;
    const conn = tls_state.conn orelse return error.ReadFailed;

    // 1. Consume from existing conn.rx_buf if available
    if (conn.rx_len > tls_state.rx_consumed) {
        const avail = conn.rx_len - tls_state.rx_consumed;
        const to_copy = @min(avail, dest.len);
        @memcpy(dest[0..to_copy], conn.rx_buf[tls_state.rx_consumed .. tls_state.rx_consumed + to_copy]);
        tls_state.rx_consumed += to_copy;
        io_w.advance(to_copy);
        return to_copy;
    }

    // If remote already sent FIN (last_ack) or closed/reset, no more bytes will arrive
    if (conn.state != .established) {
        return error.EndOfStream;
    }

    // 2. Poll NIC until new packet arrives or timeout (3000ms before HTTP body starts, 400ms trailing idle)
    const wait_ms: u64 = if (conn.rx_len <= tls_state.http_rx_start + 700) 3000 else 400;
    var deadline = cpuid.CpuFeatures.getMonotonicMs() + wait_ms;
    while (cpuid.CpuFeatures.getMonotonicMs() < deadline) {
        if (tr.poll(&tls_state.rx_buf)) |n| {
            const before = conn.rx_len;
            if (conn.handlePacket(tls_state.rx_buf[0..n], &tls_state.pkt_buf) catch null) |r| {
                tr.send(tls_state.pkt_buf[0..r]);
            } else if (conn.rx_len > before) {
                if (conn.sendAck(&tls_state.pkt_buf)) |a| tr.send(tls_state.pkt_buf[0..a]);
            }

            if (conn.rx_len > tls_state.rx_consumed) {
                const avail = conn.rx_len - tls_state.rx_consumed;
                const to_copy = @min(avail, dest.len);
                @memcpy(dest[0..to_copy], conn.rx_buf[tls_state.rx_consumed .. tls_state.rx_consumed + to_copy]);
                tls_state.rx_consumed += to_copy;
                io_w.advance(to_copy);
                return to_copy;
            }

            if (conn.state != .established) break;
            deadline = cpuid.CpuFeatures.getMonotonicMs() + 350;
        }
    }

    if (conn.rx_len > tls_state.rx_consumed) {
        const avail = conn.rx_len - tls_state.rx_consumed;
        const to_copy = @min(avail, dest.len);
        @memcpy(dest[0..to_copy], conn.rx_buf[tls_state.rx_consumed .. tls_state.rx_consumed + to_copy]);
        tls_state.rx_consumed += to_copy;
        io_w.advance(to_copy);
        return to_copy;
    }

    return error.EndOfStream;
}

fn tlsWriteDrain(io_w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
    _ = splat;
    const tr = tls_state.tr orelse return error.WriteFailed;
    const conn = tls_state.conn orelse return error.WriteFailed;
    var total_consumed: usize = 0;

    // Send buffered bytes
    const buffered = io_w.buffered();
    if (buffered.len > 0) {
        var offset: usize = 0;
        while (offset < buffered.len) {
            const chunk_len = @min(buffered.len - offset, 1400);
            const tcp_pkt = conn.sendData(buffered[offset .. offset + chunk_len], &tls_state.pkt_buf) orelse return error.WriteFailed;
            tr.send(tls_state.pkt_buf[0..tcp_pkt]);
            offset += chunk_len;
        }
        total_consumed += buffered.len;
    }

    // Send data chunks
    for (data) |chunk| {
        var offset: usize = 0;
        while (offset < chunk.len) {
            const chunk_len = @min(chunk.len - offset, 1400);
            const tcp_pkt = conn.sendData(chunk[offset .. offset + chunk_len], &tls_state.pkt_buf) orelse return error.WriteFailed;
            tr.send(tls_state.pkt_buf[0..tcp_pkt]);
            offset += chunk_len;
        }
        total_consumed += chunk.len;
    }

    return io_w.consume(total_consumed);
}

var tls_sock_reader: std.Io.Reader = .{
    .vtable = &.{
        .stream = tlsReadStream,
    },
    .buffer = &tls_sock_read_buf,
    .seek = 0,
    .end = 0,
};

var tls_sock_writer: std.Io.Writer = .{
    .vtable = &.{
        .drain = tlsWriteDrain,
    },
    .buffer = &tls_sock_write_buf,
    .end = 0,
};

/// Phase 2: Active pure-Zig TLS 1.3 sovereign HTTPS client directly from Ring 0
fn tlsFetch(
    tr: Transport,
    parsed: ParsedUrl,
    method: []const u8,
    extra_headers: []const u8,
    body: []const u8,
    target_ip: [4]u8,
    res: *FetchResult,
    out_body: []u8,
    browser_mode: bool,
) void {
    const is_lan = sameSubnet24(tr.local_ip, target_ip);
    const next_hop_ip = if (is_lan) target_ip else (gateway_ip orelse target_ip);
    const remote_mac = arpResolve(tr, next_hop_ip) orelse {
        res.status_code = 504;
        setStatusText(res, "ARP Timeout");
        return;
    };

    const local_port: u16 = 49152 + @as(u16, @truncate(cpuid.CpuFeatures.rdtsc() & 0x3FFF));
    const conn = initStaticConn(tr.local_mac, remote_mac, tr.local_ip, target_ip, local_port, parsed.port);
    defer if (tr.bind_port) |bind| bind(0); // release the client port (initStaticConn binds it)

    var pkt: [2048]u8 = undefined;
    var rx: [2048]u8 = undefined;

    // 1. TCP 3-Way Handshake (SYN -> SYN/ACK -> ESTABLISHED)
    const syn = conn.sendSyn(&pkt) orelse {
        res.status_code = 500;
        return;
    };
    tr.send(pkt[0..syn]);

    const deadline = cpuid.CpuFeatures.getMonotonicMs() + 2500;
    while (conn.state != .established and cpuid.CpuFeatures.getMonotonicMs() < deadline) {
        if (tr.poll(&rx)) |n| {
            if (conn.handlePacket(rx[0..n], &pkt) catch null) |r| tr.send(pkt[0..r]);
        }
    }
    if (conn.state != .established) {
        res.status_code = 504;
        setStatusText(res, "Connect Timeout");
        return;
    }

    // 2. Initialize Pure-Zig TLS 1.3 Client
    tls_state.reset(tr, conn);

    var entropy: [tls.Client.Options.entropy_len]u8 = undefined;
    fillTlsEntropy(&entropy);

    const opts: tls.Client.Options = .{
        .host = .{ .explicit = parsed.host },
        .ca = .no_verification,
        .write_buffer = &tls_write_buf,
        .read_buffer = &tls_read_buf,
        .entropy = &entropy,
        .realtime_now = std.Io.Timestamp.zero,
        .allow_truncation_attacks = true,
    };

    var client = tls.Client.init(&tls_sock_reader, &tls_sock_writer, opts) catch |err| {
        res.status_code = 525;
        setStatusText(res, "TLS Handshake Failed");
        const p = std.fmt.bufPrint(out_body, "{{\"error\":\"TLS_HANDSHAKE_FAILED\",\"err\":\"{s}\"}}", .{@errorName(err)}) catch "";
        res.body_len = p.len;
        return;
    };

    // 3. Build & Write Encrypted HTTP Request
    const req_len = if (browser_mode)
        buildBrowserHttpRequest(method, parsed.path, parsed.host, body, &http_req_wire_buf) catch {
            res.status_code = 500;
            return;
        }
    else
        buildHttpRequestWithHeaders(method, parsed.path, parsed.host, extra_headers, body, &http_req_wire_buf) catch {
            res.status_code = 500;
            return;
        };

    client.writer.writeAll(http_req_wire_buf[0..req_len]) catch {
        res.status_code = 500;
        return;
    };
    client.writer.flush() catch {
        res.status_code = 500;
        return;
    };
    tls_sock_writer.flush() catch {
        res.status_code = 500;
        return;
    };
    tls_state.http_rx_start = conn.rx_len;

    // 4. Read Decrypted HTTP Response into static buffer
    var total_read: usize = 0;
    while (total_read < tls_raw_resp_buf.len) {
        const n = client.reader.readSliceShort(tls_raw_resp_buf[total_read..]) catch |err| {
            if (err == error.EndOfStream) break;
            break;
        };
        if (n == 0) break;
        total_read += n;

        if (std.mem.indexOf(u8, tls_raw_resp_buf[0..total_read], "\r\n\r\n")) |hdr_end| {
            const headers = tls_raw_resp_buf[0..hdr_end];
            if (std.mem.startsWith(u8, headers, "HTTP/1.1 204 ") or std.mem.startsWith(u8, headers, "HTTP/1.0 204 ")) {
                break;
            }
            const cl_opt = std.mem.indexOf(u8, headers, "Content-Length: ") orelse
                std.mem.indexOf(u8, headers, "content-length: ");
            if (cl_opt) |cl_idx| {
                const cl_start = cl_idx + 16;
                if (std.mem.indexOf(u8, headers[cl_start..], "\r\n")) |cl_end| {
                    const cl_str = std.mem.trim(u8, headers[cl_start .. cl_start + cl_end], " \t");
                    if (std.fmt.parseInt(usize, cl_str, 10)) |content_len| {
                        const body_read = total_read - (hdr_end + 4);
                        if (body_read >= content_len) break;
                    } else |_| {}
                }
            } else if (std.mem.indexOf(u8, headers, "Transfer-Encoding: chunked") != null or
                std.mem.indexOf(u8, headers, "transfer-encoding: chunked") != null)
            {
                // Chunked transfer ends with "\r\n0\r\n\r\n" or "0\r\n\r\n"
                const body_part = tls_raw_resp_buf[hdr_end + 4 .. total_read];
                if (std.mem.indexOf(u8, body_part, "\r\n0\r\n\r\n") != null or std.mem.startsWith(u8, body_part, "0\r\n\r\n")) {
                    break;
                }
            }
        }
    }

    parseResponseInto(tls_raw_resp_buf[0..total_read], res, out_body);

    // Laya Wire Sentry: Screen inbound payload for indirect prompt injection or poisoning
    if (laya_inbound_sentry_fn) |sentry| {
        if (res.body_len > 0 and !sentry(out_body[0..res.body_len])) {
            res.status_code = 403;
            setStatusText(res, "Laya Sentry: Inbound Quarantined");
            const p = std.fmt.bufPrint(out_body, "{{\"error\":\"POISON_QUARANTINED\",\"detail\":\"Laya intercepted untrusted prompt injection on wire\"}}", .{}) catch "";
            res.body_len = p.len;
        }
    }
}

pub const DownloadResult = struct {
    ok: bool = false,
    status_code: u16 = 0,
    body: []const u8 = &[_]u8{}, // slice into the caller's sink
    total_bytes: usize = 0, // raw bytes received (headers + body)
};

pub var progress_fn: ?*const fn (bytes: usize) void = null;
pub var gateway_ip: ?[4]u8 = null;
pub var dns_server_ip: ?[4]u8 = null;
pub var laya_inbound_sentry_fn: ?*const fn (body: []const u8) bool = null;

/// A2a: streams a large GET body (e.g. a model blob) from a same-/24 LAN peer straight into
/// `sink` (caller DRAM, typically from UEFI allocatePages), bypassing the 16 KiB rx_buf. The
/// whole HTTP response lands in `sink`; the returned body slice points past the headers.
/// Relies on `Connection: close` (buildHttpRequest sets it): drains until the remote FIN.
pub fn fetchToBuffer(url: []const u8, sink: []u8) DownloadResult {
    return fetchToBufferWith(transport orelse return .{}, url, sink);
}

/// Bytes received so far by the running fetchToBufferWith (readable from another core).
pub var fetch_bytes = std.atomic.Value(usize).init(0);

/// fetchToBuffer over an explicit transport: a background core runs it while the BSP holds `transport` null
/// (so no other fetch touches the shared static connection meanwhile).
pub fn fetchToBufferWith(tr: Transport, url: []const u8, sink: []u8) DownloadResult {
    fetch_bytes.store(0, .release);
    const parsed = ParsedUrl.parse(url) catch return .{};
    if (parsed.is_tls) return .{}; // no in-kernel TLS
    const target_ip = resolveHostToIp(parsed.host) orelse return .{};
    if (!sameSubnet24(tr.local_ip, target_ip)) return .{}; // LAN only (phase 1 transport)

    const remote_mac = arpResolve(tr, target_ip) orelse return .{};
    const local_port: u16 = 49152 + @as(u16, @truncate(cpuid.CpuFeatures.rdtsc() & 0x3FFF));
    if (tr.bind_port) |bind| bind(local_port); // explicit: `transport` may be null while a background fetch runs
    defer if (tr.bind_port) |bind| bind(0); // stop steering late FIN/RST retransmits into a ring nobody reads
    const conn = initStaticConn(tr.local_mac, remote_mac, tr.local_ip, target_ip, local_port, parsed.port);
    conn.rx_sink = sink; // payload streams here instead of the fixed rx_buf

    var pkt: [2048]u8 = undefined;
    var rx: [4096]u8 = undefined;

    const syn = conn.sendSyn(&pkt) orelse return .{};
    tr.send(pkt[0..syn]);
    var deadline = cpuid.CpuFeatures.getMonotonicMs() + 2000;
    while (conn.state != .established and cpuid.CpuFeatures.getMonotonicMs() < deadline) {
        if (tr.poll(&rx)) |n| {
            if (conn.handlePacket(rx[0..n], &pkt) catch null) |r| tr.send(pkt[0..r]);
        }
    }
    if (conn.state != .established) return .{};

    var req_buf: [1024]u8 = undefined;
    const req_len = buildHttpRequest("GET", parsed.path, parsed.host, "", &req_buf) catch return .{};
    const data = conn.sendData(req_buf[0..req_len], &pkt) orelse return .{};
    tr.send(pkt[0..data]);

    // Drain the full body. Idle-extend while bytes flow; absolute ceiling guards a dead peer.
    // The 15 s idle deadline below catches a dead peer; this ceiling only bounds a live transfer. At the ~3.3 MB/s
    // this TCP path reaches, a 16.9 GB model needs ~85 min (60 min truncated Instella at ~12 GB, 2026-12-03).
    const ceiling = cpuid.CpuFeatures.getMonotonicMs() + 4 * 3_600_000;
    deadline = cpuid.CpuFeatures.getMonotonicMs() + 15_000;
    var last_progress: usize = 0;
    var unacked_bytes: usize = 0;
    while (cpuid.CpuFeatures.getMonotonicMs() < deadline and cpuid.CpuFeatures.getMonotonicMs() < ceiling) {
        watchdog.kick(cpuid.CpuFeatures.getMonotonicMs());
        var rx_any = false;
        // Drain a burst of available packets from hardware FIFO in a tight loop
        while (tr.poll(&rx)) |n| {
            watchdog.kick(cpuid.CpuFeatures.getMonotonicMs());
            const before = conn.rx_len;
            if (conn.handlePacket(rx[0..n], &pkt) catch null) |r| {
                tr.send(pkt[0..r]);
            }
            const newly_absorbed = conn.rx_len -| before;
            if (newly_absorbed > 0) rx_any = true;
            unacked_bytes += newly_absorbed;

            // If we accumulated >= 32 KiB of unacked data, ACK now to keep peer window moving
            if (unacked_bytes >= 32768) {
                if (conn.sendAck(&pkt)) |a| tr.send(pkt[0..a]);
                unacked_bytes = 0;
            }
            if (conn.state == .last_ack or conn.state == .closed or conn.state == .listen) break;
        }

        if (rx_any) {
            fetch_bytes.store(conn.rx_len, .release);
            deadline = cpuid.CpuFeatures.getMonotonicMs() + 15_000;
            // Send pending ACK if any unacked bytes remain after queue drained
            if (unacked_bytes > 0) {
                if (conn.sendAck(&pkt)) |a| tr.send(pkt[0..a]);
                unacked_bytes = 0;
            }
            if (progress_fn) |pfn| {
                if (conn.rx_len -| last_progress >= 512 * 1024 * 1024) {
                    pfn(conn.rx_len);
                    last_progress = conn.rx_len;
                }
            }
        }
        if (conn.state == .last_ack or conn.state == .closed or conn.state == .listen) break;
    }

    const raw = sink[0..conn.rx_len];
    const r = HttpResponse.parse(raw) orelse return .{ .total_bytes = conn.rx_len };
    // A timeout ends the loop without the peer's FIN: a short body against Content-Length is a failed download.
    const complete = if (NvmeStreamCtx.parseContentLength(r.headers)) |cl| r.body.len >= cl else true;
    return .{
        .ok = r.status_code >= 200 and r.status_code < 300 and r.body.len > 0 and complete,
        .status_code = r.status_code,
        .body = r.body,
        .total_bytes = conn.rx_len,
    };
}

/// High-level in-kernel HTTP fetch result structure
pub const FetchResult = struct {
    status_code: u16,
    status_text: [32]u8,
    status_text_len: u8,
    resolved_ip: [4]u8,
    is_tls: bool,
    body_len: usize,
    cycles_taken: u64,
    success: bool,
    redirect_url: [256]u8 = [_]u8{0} ** 256,
    redirect_url_len: u16 = 0,
    policy_capped: bool = false,
};

/// High-level autonomous HTTP/HTTPS fetcher with single-hop redirect following
fn fetchUrlInternal(
    url: []const u8,
    method: []const u8,
    extra_headers: []const u8,
    body: []const u8,
    out_body: []u8,
    browser_mode: bool,
) FetchResult {
    return fetchUrlInternalWithRedirect(url, method, extra_headers, body, out_body, browser_mode, 1);
}

fn fetchUrlInternalWithRedirect(
    url: []const u8,
    method: []const u8,
    extra_headers: []const u8,
    body: []const u8,
    out_body: []u8,
    browser_mode: bool,
    redirects_left: u8,
) FetchResult {
    const t0 = cpuid.CpuFeatures.rdtsc();

    var res: FetchResult = .{
        .status_code = 0,
        .status_text = [_]u8{0} ** 32,
        .status_text_len = 0,
        .resolved_ip = [_]u8{0} ** 4,
        .is_tls = false,
        .body_len = 0,
        .cycles_taken = 0,
        .success = false,
    };

    const parsed = ParsedUrl.parse(url) catch {
        res.cycles_taken = cpuid.CpuFeatures.rdtsc() -% t0;
        return res;
    };

    res.is_tls = parsed.is_tls;

    // 0. Runtime egress policy verdict (owner-controlled /kos/config/egress)
    const policy_verdict = security.checkEgressPolicy(&security.global_egress_policy, parsed.host, method);
    if (policy_verdict.blocked) {
        res.status_code = 403;
        const blocked_msg = "BLOCKED_BY_EGRESS_POLICY";
        @memcpy(res.status_text[0..blocked_msg.len], blocked_msg);
        res.status_text_len = @as(u8, @intCast(blocked_msg.len));
        const payload = std.fmt.bufPrint(out_body,
            \\{{"error":"EGRESS_POLICY_BLOCKED","reason":"{s}","host":"{s}"}}
        , .{
            policy_verdict.reason,
            parsed.host,
        }) catch "";
        res.body_len = payload.len;
        res.cycles_taken = cpuid.CpuFeatures.rdtsc() -% t0;
        return res;
    }

    // 1. Egress Data Loss Prevention (DLP) Guard
    var dlp_res = security.checkEgressDataLossPrevention(body, url);
    if (dlp_res.verdict == .allowed and extra_headers.len > 0) {
        dlp_res = security.checkEgressDataLossPrevention(extra_headers, url);
    }
    if (dlp_res.verdict != .allowed) {
        res.status_code = 403;
        const blocked_msg = "BLOCKED_BY_DLP_POLICY";
        @memcpy(res.status_text[0..blocked_msg.len], blocked_msg);
        res.status_text_len = @as(u8, @intCast(blocked_msg.len));
        const payload = std.fmt.bufPrint(out_body,
            \\{{"error":"DLP_BLOCKED","verdict":"{s}","risk_score":{d},"details":"{s}"}}
        , .{
            @tagName(dlp_res.verdict),
            dlp_res.risk_score,
            dlp_res.details,
        }) catch "";
        res.body_len = payload.len;
        res.cycles_taken = cpuid.CpuFeatures.rdtsc() -% t0;
        return res;
    }

    const target_ip = resolveHostToIp(parsed.host) orelse {
        res.cycles_taken = cpuid.CpuFeatures.rdtsc() -% t0;
        return res;
    };
    res.resolved_ip = target_ip;

    // 2. Anti-DNS Rebinding Guard
    if (security.isDnsRebindingAttempt(parsed.host, target_ip)) {
        res.status_code = 403;
        const rebinding_msg = "DNS_REBINDING_BLOCKED";
        @memcpy(res.status_text[0..rebinding_msg.len], rebinding_msg);
        res.status_text_len = @as(u8, @intCast(rebinding_msg.len));
        const payload = std.fmt.bufPrint(out_body,
            \\{{"error":"DNS_REBINDING_BLOCKED","host":"{s}","resolved_ip":"{d}.{d}.{d}.{d}"}}
        , .{
            parsed.host,
            target_ip[0],
            target_ip[1],
            target_ip[2],
            target_ip[3],
        }) catch "";
        res.body_len = payload.len;
        res.cycles_taken = cpuid.CpuFeatures.rdtsc() -% t0;
        return res;
    }

    // 3. Kos's Fringe Chaotic Attractor Packet Jitter (Dynamic entropy from CPU timestamp)
    const jitter_entropy = cpuid.CpuFeatures.rdtsc();
    _ = security.applyChaoticPacketJitter(@as(i64, @bitCast(jitter_entropy)), @as(i64, @bitCast(jitter_entropy >> 32)));

    if (parsed.is_tls) {
        if (transport) |tr| {
            if (sameSubnet24(tr.local_ip, target_ip) or gateway_ip != null) {
                tlsFetch(tr, parsed, method, extra_headers, body, target_ip, &res, out_body, browser_mode); // Ring 0 Sovereign TLS 1.3
            } else {
                res.status_code = 501;
                setStatusText(&res, "Gateway IP Missing");
                const p = std.fmt.bufPrint(out_body, "{{\"error\":\"NOT_IMPLEMENTED\",\"detail\":\"off-subnet routing requires default gateway IP\"}}", .{}) catch "";
                res.body_len = p.len;
            }
        } else {
            res.status_code = 501;
            setStatusText(&res, "No Transport");
            const p = std.fmt.bufPrint(out_body, "{{\"error\":\"NOT_IMPLEMENTED\",\"detail\":\"no outbound HTTP transport bound\"}}", .{}) catch "";
            res.body_len = p.len;
        }
    } else if (transport) |tr| {
        if (sameSubnet24(tr.local_ip, target_ip) or gateway_ip != null) {
            lanFetch(tr, parsed, method, extra_headers, body, target_ip, &res, out_body); // LAN + Gateway WAN egress
        } else {
            res.status_code = 501;
            setStatusText(&res, "Gateway IP Missing");
            const p = std.fmt.bufPrint(out_body, "{{\"error\":\"NOT_IMPLEMENTED\",\"detail\":\"off-subnet routing requires default gateway IP\"}}", .{}) catch "";
            res.body_len = p.len;
        }
    } else {
        res.status_code = 501;
        setStatusText(&res, "No Transport");
        const p = std.fmt.bufPrint(out_body, "{{\"error\":\"NOT_IMPLEMENTED\",\"detail\":\"no outbound HTTP transport bound\"}}", .{}) catch "";
        res.body_len = p.len;
    }

    // 4. Single-hop 301/302/307/308 redirect following
    if (res.status_code >= 301 and res.status_code <= 308 and res.redirect_url_len > 0 and redirects_left > 0) {
        const next_raw = res.redirect_url[0..res.redirect_url_len];
        var full_buf: [512]u8 = undefined;
        var next_target = next_raw;
        if (std.mem.startsWith(u8, next_raw, "/")) {
            if (std.fmt.bufPrint(&full_buf, "{s}://{s}{s}", .{ parsed.scheme, parsed.host, next_raw }) catch null) |fb| {
                next_target = fb;
            }
        }
        return fetchUrlInternalWithRedirect(next_target, "GET", extra_headers, "", out_body, browser_mode, redirects_left - 1);
    }

    res.cycles_taken = cpuid.CpuFeatures.rdtsc() -% t0;
    return res;
}

/// High-level autonomous HTTP/HTTPS fetcher
pub fn fetchUrl(
    url: []const u8,
    method: []const u8,
    body: []const u8,
    out_body: []u8,
) FetchResult {
    return fetchUrlInternal(url, method, "", body, out_body, false);
}

/// High-level autonomous HTTP/HTTPS fetcher with custom request headers (`\n` or `\r\n` separated)
pub fn fetchUrlWithHeaders(
    url: []const u8,
    method: []const u8,
    extra_headers: []const u8,
    body: []const u8,
    out_body: []u8,
) FetchResult {
    return fetchUrlInternal(url, method, extra_headers, body, out_body, false);
}

/// Chameleon browser in-kernel HTTP/HTTPS fetcher for sovereign Edge Pipe harvesting
pub fn fetchUrlBrowser(
    url: []const u8,
    method: []const u8,
    body: []const u8,
    out_body: []u8,
) FetchResult {
    return fetchUrlInternal(url, method, "", body, out_body, true);
}

pub const NvmeStreamCtx = struct {
    pub const StallRecord = struct {
        offset: u64 = 0,
        reason: []const u8 = "closed",
        idle_s: u64 = 0,
    };

    sdev: *storage.BlockDevice,
    data_lba: u64,
    max_sectors: u64,
    sectors_written: u64 = 0,
    total_bytes: u64 = 0,
    content_length: u64 = 0,
    resume_from: u64 = 0,
    is_resume: bool = false,
    resumes: u32 = 0,
    stall_count: usize = 0,
    stalls: [24]StallRecord = [_]StallRecord{.{}} ** 24,
    hasher: std.hash.Wyhash = std.hash.Wyhash.init(0),
    bounce_buf: [65536]u8 align(4096) = undefined,
    bounce_len: usize = 0,
    hdr_parsed: bool = false,
    hdr_buf: [4096]u8 = undefined,
    hdr_len: usize = 0,
    err: bool = false,

    pub fn parseContentLength(headers: []const u8) ?u64 {
        var it = std.mem.splitSequence(u8, headers, "\r\n");
        const prefix = "content-length:";
        while (it.next()) |line| {
            if (line.len >= prefix.len and std.ascii.eqlIgnoreCase(line[0..prefix.len], prefix)) {
                const val_str = std.mem.trim(u8, line[prefix.len..], " \t");
                if (val_str.len == 0) return null;
                const cl = std.fmt.parseInt(u64, val_str, 10) catch return null;
                return if (cl > 0) cl else null;
            }
        }
        return null;
    }

    pub fn parseContentRange(headers: []const u8, expected_total: u64) ?u64 {
        if (expected_total == 0) return null;
        var it = std.mem.splitSequence(u8, headers, "\r\n");
        const prefix = "content-range:";
        const unit = "bytes ";
        while (it.next()) |line| {
            if (line.len >= prefix.len and std.ascii.eqlIgnoreCase(line[0..prefix.len], prefix)) {
                const val = std.mem.trim(u8, line[prefix.len..], " \t");
                if (val.len <= unit.len or !std.ascii.eqlIgnoreCase(val[0..unit.len], unit)) return null;
                const spec = std.mem.trim(u8, val[unit.len..], " \t");
                const dash = std.mem.indexOfScalar(u8, spec, '-') orelse return null;
                const slash = std.mem.indexOfScalar(u8, spec, '/') orelse return null;
                if (dash == 0 or slash <= dash + 1 or slash + 1 >= spec.len) return null;
                const start = std.fmt.parseInt(u64, spec[0..dash], 10) catch return null;
                const end = std.fmt.parseInt(u64, spec[dash + 1 .. slash], 10) catch return null;
                const total = std.fmt.parseInt(u64, spec[slash + 1 ..], 10) catch return null;
                if (total != expected_total or start > end or end + 1 != expected_total) return null;
                return start;
            }
        }
        return null;
    }

    // ponytail: bitmask rounds down to a whole 512-byte sector
    pub fn roundDownToSector(byte_offset: u64) u64 {
        return byte_offset & ~@as(u64, 511);
    }

    pub fn prepareResume(self: *NvmeStreamCtx) ?u64 {
        if (self.err or self.content_length == 0) return null;
        if (!self.hdr_parsed and !self.is_resume) return null;
        const whole_sectors = self.bounce_len / 512;
        if (whole_sectors > 0) {
            if (self.sectors_written + whole_sectors + 1 > self.max_sectors) {
                self.err = true;
                return null;
            }
            const whole_bytes = whole_sectors * 512;
            if (!self.sdev.writeSectorsBulk(self.data_lba + self.sectors_written, self.bounce_buf[0..whole_bytes])) {
                self.err = true;
                return null;
            }
            self.hasher.update(self.bounce_buf[0..whole_bytes]);
            self.sectors_written += whole_sectors;
        }
        _ = self.sdev.flush();
        self.bounce_len = 0;
        self.total_bytes = roundDownToSector(self.total_bytes);
        self.resume_from = self.total_bytes;
        self.is_resume = true;
        self.hdr_parsed = false;
        self.hdr_len = 0;
        return self.resume_from;
    }

    pub fn callback(ctx_ptr: ?*anyopaque, chunk: []const u8) bool {
        const self: *NvmeStreamCtx = @ptrCast(@alignCast(ctx_ptr orelse return false));
        if (self.err) return false;

        var payload = chunk;
        if (!self.hdr_parsed) {
            const space = self.hdr_buf.len - self.hdr_len;
            const to_copy = @min(payload.len, space);
            @memcpy(self.hdr_buf[self.hdr_len .. self.hdr_len + to_copy], payload[0..to_copy]);
            self.hdr_len += to_copy;

            if (std.mem.indexOf(u8, self.hdr_buf[0..self.hdr_len], "\r\n\r\n")) |hdr_end| {
                const header_slice = self.hdr_buf[0..hdr_end];
                if (self.is_resume) {
                    if (!std.mem.containsAtLeast(u8, header_slice, 1, " 206 ") or
                        parseContentRange(header_slice, self.content_length) != self.resume_from)
                    {
                        self.err = true;
                        return false;
                    }
                } else {
                    if (!std.mem.containsAtLeast(u8, header_slice, 1, " 200 ")) {
                        self.err = true;
                        return false;
                    }
                    self.content_length = parseContentLength(header_slice) orelse {
                        self.err = true;
                        return false;
                    };
                }
                self.hdr_parsed = true;
                const body_start_offset = hdr_end + 4;
                const rem_in_hdr = self.hdr_len - body_start_offset;
                if (rem_in_hdr > 0) {
                    self.writePayload(self.hdr_buf[body_start_offset..self.hdr_len]);
                }
                if (payload.len > to_copy) {
                    payload = payload[to_copy..];
                } else {
                    return !self.err;
                }
            } else {
                if (self.hdr_len == self.hdr_buf.len) {
                    self.err = true;
                    return false;
                }
                return true;
            }
        }

        self.writePayload(payload);
        return !self.err;
    }

    fn writePayload(self: *NvmeStreamCtx, data: []const u8) void {
        self.total_bytes += data.len;
        if (self.content_length > 0 and self.total_bytes > self.content_length) {
            self.err = true;
            return;
        }

        var src_off: usize = 0;
        while (src_off < data.len) {
            const avail = self.bounce_buf.len - self.bounce_len;
            const take = @min(avail, data.len - src_off);
            @memcpy(self.bounce_buf[self.bounce_len .. self.bounce_len + take], data[src_off .. src_off + take]);
            self.bounce_len += take;
            src_off += take;

            if (self.bounce_len == self.bounce_buf.len) {
                if (self.sectors_written + 128 + 1 > self.max_sectors) {
                    self.err = true;
                    return;
                }
                if (!self.sdev.writeSectorsBulk(self.data_lba + self.sectors_written, &self.bounce_buf)) {
                    self.err = true;
                    return;
                }
                self.hasher.update(&self.bounce_buf);
                self.sectors_written += 128;
                self.bounce_len = 0;
            }
        }
    }

    pub fn finalize(self: *NvmeStreamCtx) bool {
        if (self.err or !self.hdr_parsed or self.content_length == 0) return false;
        if (self.total_bytes != self.content_length) {
            self.sdev.recordError("short read {d} of {d} bytes", .{ self.total_bytes, self.content_length });
            return false;
        }
        if (self.bounce_len > 0) {
            self.hasher.update(self.bounce_buf[0..self.bounce_len]);
            const rem_sectors = (self.bounce_len + 511) / 512;
            if (self.sectors_written + rem_sectors + 1 > self.max_sectors) return false;
            @memset(self.bounce_buf[self.bounce_len .. rem_sectors * 512], 0);
            if (!self.sdev.writeSectorsBulk(self.data_lba + self.sectors_written, self.bounce_buf[0 .. rem_sectors * 512])) {
                return false;
            }
            self.sectors_written += rem_sectors;
            self.bounce_len = 0;
        }
        return true;
    }
};

pub var global_nvme_stream_ctx: NvmeStreamCtx = undefined;

/// Streams a multi-gigabyte GGUF model directly from LAN HTTP into an NVMe Model Slot
/// using 64KB sector DMA chunks. Eliminates DRAM allocation pressure completely (<70KB working memory).
pub fn fetchToNvmeSlot(
    url: []const u8,
    sdev: *storage.BlockDevice,
    slot: u8,
    model_name: []const u8,
    role: []const u8,
    arch: []const u8,
    quant: []const u8,
) bool {
    global_nvme_stream_ctx.resumes = 0;
    global_nvme_stream_ctx.stall_count = 0;
    global_nvme_stream_ctx.content_length = 0;
    global_nvme_stream_ctx.resume_from = 0;
    global_nvme_stream_ctx.is_resume = false;
    global_nvme_stream_ctx.total_bytes = 0;

    if (!sdev.present or !sdev.owned) return false;
    const tr = transport orelse return false;
    const parsed = ParsedUrl.parse(url) catch return false;
    if (parsed.is_tls) return false;
    const target_ip = resolveHostToIp(parsed.host) orelse return false;
    if (!sameSubnet24(tr.local_ip, target_ip) and gateway_ip == null) return false;

    const next_hop_ip = if (sameSubnet24(tr.local_ip, target_ip)) target_ip else (gateway_ip orelse target_ip);
    const remote_mac = arpResolve(tr, next_hop_ip) orelse return false;

    const slot_lba = storage.BlockDevice.getModelSlotLba(slot) orelse return false;
    const max_sectors = storage.BlockDevice.getModelSlotMaxSectors(slot);

    global_nvme_stream_ctx.sdev = sdev;
    global_nvme_stream_ctx.data_lba = slot_lba + 1;
    global_nvme_stream_ctx.max_sectors = max_sectors;
    global_nvme_stream_ctx.sectors_written = 0;
    global_nvme_stream_ctx.hasher = std.hash.Wyhash.init(0);
    global_nvme_stream_ctx.bounce_len = 0;
    global_nvme_stream_ctx.hdr_parsed = false;
    global_nvme_stream_ctx.hdr_len = 0;
    global_nvme_stream_ctx.err = false;

    var pkt: [2048]u8 = undefined;
    var rx: [2048]u8 = undefined;
    var req_buf: [1024]u8 = undefined;

    const ceiling = cpuid.CpuFeatures.getMonotonicMs() + 3_600_000; // 60 min ceiling
    var last_progress_bytes: u64 = 0;

    while (cpuid.CpuFeatures.getMonotonicMs() < ceiling) {
        const local_port: u16 = 49152 + @as(u16, @truncate((cpuid.CpuFeatures.rdtsc() +% global_nvme_stream_ctx.resumes) & 0x3FFF));
        const conn = initStaticConn(tr.local_mac, remote_mac, tr.local_ip, target_ip, local_port, parsed.port);
        defer if (tr.bind_port) |bind| bind(0); // release the client port (initStaticConn binds it)
        conn.stream_fn = &NvmeStreamCtx.callback;
        conn.stream_ctx = &global_nvme_stream_ctx;

        const syn = conn.sendSyn(&pkt) orelse break;
        tr.send(pkt[0..syn]);

        const syn_deadline = cpuid.CpuFeatures.getMonotonicMs() + 3000;
        while (conn.state != .established and cpuid.CpuFeatures.getMonotonicMs() < syn_deadline) {
            watchdog.kick(cpuid.CpuFeatures.getMonotonicMs());
            if (tr.poll(&rx)) |n| {
                if (conn.handlePacket(rx[0..n], &pkt) catch null) |r| tr.send(pkt[0..r]);
            }
        }
        if (conn.state != .established) break;

        // ponytail: inline Range header on resume
        const req_len = if (!global_nvme_stream_ctx.is_resume)
            buildHttpRequest("GET", parsed.path, parsed.host, "", &req_buf) catch break
        else
            (std.fmt.bufPrint(
                &req_buf,
                "GET {s} HTTP/1.1\r\nHost: {s}\r\nUser-Agent: KaOS-Agent/1.0 (Bare-Metal x86_64; Ring 0)\r\nAccept: */*\r\nRange: bytes={d}-\r\nConnection: close\r\n\r\n",
                .{ parsed.path, parsed.host, global_nvme_stream_ctx.resume_from },
            ) catch break).len;

        const data = conn.sendData(req_buf[0..req_len], &pkt) orelse break;
        tr.send(pkt[0..data]);

        var last_byte_ms: u64 = cpuid.CpuFeatures.getMonotonicMs();
        var unacked_bytes: usize = 0;

        while (cpuid.CpuFeatures.getMonotonicMs() -| last_byte_ms < 30_000 and cpuid.CpuFeatures.getMonotonicMs() < ceiling) {
            watchdog.kick(cpuid.CpuFeatures.getMonotonicMs());
            var rx_any = false;

            while (tr.poll(&rx)) |n| {
                watchdog.kick(cpuid.CpuFeatures.getMonotonicMs());
                if (net.handleArpPacket(rx[0..n], tr.local_mac, tr.local_ip)) |rep| {
                    tr.send(&rep);
                }
                const before = conn.rx_len;
                const body_before = global_nvme_stream_ctx.total_bytes;
                if (conn.handlePacket(rx[0..n], &pkt) catch null) |r| {
                    tr.send(pkt[0..r]);
                }
                const newly_absorbed = conn.rx_len -| before;
                if (newly_absorbed > 0) rx_any = true;
                if (global_nvme_stream_ctx.total_bytes > body_before) {
                    last_byte_ms = cpuid.CpuFeatures.getMonotonicMs();
                }
                unacked_bytes += newly_absorbed;

                if (unacked_bytes >= 2920) {
                    if (conn.sendAck(&pkt)) |a| tr.send(pkt[0..a]);
                    unacked_bytes = 0;
                }
                if (conn.state == .last_ack or conn.state == .closed or conn.state == .listen or global_nvme_stream_ctx.err) break;
                if (global_nvme_stream_ctx.hdr_parsed and global_nvme_stream_ctx.content_length > 0 and global_nvme_stream_ctx.total_bytes >= global_nvme_stream_ctx.content_length) break;
            }

            if (rx_any or conn.state == .last_ack or conn.state == .closed or conn.state == .listen or global_nvme_stream_ctx.err) {
                if (unacked_bytes > 0) {
                    if (conn.sendAck(&pkt)) |a| tr.send(pkt[0..a]);
                    unacked_bytes = 0;
                }
                if (progress_fn) |pfn| {
                    if (global_nvme_stream_ctx.total_bytes -| last_progress_bytes >= 256 * 1024 * 1024) {
                        pfn(global_nvme_stream_ctx.total_bytes);
                        last_progress_bytes = global_nvme_stream_ctx.total_bytes;
                    }
                }
                if (conn.state == .last_ack or conn.state == .closed or conn.state == .listen or global_nvme_stream_ctx.err) break;
            }
            if (global_nvme_stream_ctx.hdr_parsed and global_nvme_stream_ctx.content_length > 0 and global_nvme_stream_ctx.total_bytes >= global_nvme_stream_ctx.content_length) break;
        }

        if (global_nvme_stream_ctx.err) break;
        if (global_nvme_stream_ctx.hdr_parsed and global_nvme_stream_ctx.content_length > 0 and global_nvme_stream_ctx.total_bytes == global_nvme_stream_ctx.content_length) break;

        const idle_s = (cpuid.CpuFeatures.getMonotonicMs() -| last_byte_ms) / 1000;
        if (global_nvme_stream_ctx.stall_count < global_nvme_stream_ctx.stalls.len) {
            global_nvme_stream_ctx.stalls[global_nvme_stream_ctx.stall_count] = .{
                .offset = global_nvme_stream_ctx.total_bytes,
                .reason = @tagName(conn.state),
                .idle_s = idle_s,
            };
            global_nvme_stream_ctx.stall_count += 1;
        }
        if (conn.state == .established) {
            if (net.buildTcpIpv4Packet(&pkt, conn.local_mac, conn.remote_mac, conn.local_ip, conn.remote_ip, conn.local_port, conn.remote_port, conn.local_seq, conn.remote_seq, net.TCP_FLAG_RST | net.TCP_FLAG_ACK, 0, &[_]u8{})) |rst_len| {
                tr.send(pkt[0..rst_len]);
            }
        }
        if (global_nvme_stream_ctx.resumes >= 20) break;
        if (global_nvme_stream_ctx.prepareResume() == null) break;
        global_nvme_stream_ctx.resumes += 1;
    }

    if (global_nvme_stream_ctx.content_length > 0 and global_nvme_stream_ctx.total_bytes < global_nvme_stream_ctx.content_length) {
        sdev.recordError("short read {d} of {d} bytes", .{ global_nvme_stream_ctx.total_bytes, global_nvme_stream_ctx.content_length });
        return false;
    }
    if (global_nvme_stream_ctx.err or !global_nvme_stream_ctx.finalize()) return false;

    // Commit ModelSlotHeader
    var hdr = storage.ModelSlotHeader{
        .model_bytes = global_nvme_stream_ctx.total_bytes,
        .payload_checksum = @truncate(global_nvme_stream_ctx.hasher.final()),
    };
    const n_len = @min(model_name.len, 64);
    @memcpy(hdr.model_name[0..n_len], model_name[0..n_len]);
    const r_len = @min(role.len, 16);
    @memcpy(hdr.role[0..r_len], role[0..r_len]);
    const a_len = @min(arch.len, 16);
    @memcpy(hdr.arch[0..a_len], arch[0..a_len]);
    const q_len = @min(quant.len, 16);
    @memcpy(hdr.quant[0..q_len], quant[0..q_len]);
    hdr.header_checksum = hdr.computeHeaderChecksum();

    var aligned_hdr: [512]u8 align(4096) = undefined;
    @memcpy(aligned_hdr[0..512], std.mem.asBytes(&hdr));
    if (!sdev.writeSectors(slot_lba, &aligned_hdr)) return false;
    _ = sdev.flush();

    return true;
}

test "http_client: tls 1.3 client initialization and entropy generation" {
    var entropy: [tls.Client.Options.entropy_len]u8 = undefined;
    fillTlsEntropy(&entropy);
    // Verify hardware entropy is active
    var non_zero = false;
    for (entropy) |b| {
        if (b != 0) {
            non_zero = true;
            break;
        }
    }
    try std.testing.expect(non_zero);

    const opts: tls.Client.Options = .{
        .host = .{ .explicit = "api.kraken.com" },
        .ca = .no_verification,
        .write_buffer = &tls_write_buf,
        .read_buffer = &tls_read_buf,
        .entropy = &entropy,
        .realtime_now = std.Io.Timestamp.zero,
        .allow_truncation_attacks = true,
    };
    try std.testing.expectEqualStrings("api.kraken.com", opts.host.explicit);
}

test "http_client: ParsedUrl comprehensive parsing" {
    // 1. Standard HTTP
    const p1 = try ParsedUrl.parse("http://example.com/foo/bar");
    try std.testing.expectEqualStrings("http", p1.scheme);
    try std.testing.expectEqualStrings("example.com", p1.host);
    try std.testing.expectEqualStrings("/foo/bar", p1.path);
    try std.testing.expectEqual(@as(u16, 80), p1.port);
    try std.testing.expect(!p1.is_tls);

    // 2. Standard HTTPS
    const p2 = try ParsedUrl.parse("https://api.kraken.com/0/public/Ticker?pair=SOLUSD");
    try std.testing.expectEqualStrings("https", p2.scheme);
    try std.testing.expectEqualStrings("api.kraken.com", p2.host);
    try std.testing.expectEqualStrings("/0/public/Ticker?pair=SOLUSD", p2.path);
    try std.testing.expectEqual(@as(u16, 443), p2.port);
    try std.testing.expect(p2.is_tls);

    // 3. Custom Port
    const p3 = try ParsedUrl.parse("https://custom.host:8443/api/v1");
    try std.testing.expectEqualStrings("custom.host", p3.host);
    try std.testing.expectEqual(@as(u16, 8443), p3.port);
    try std.testing.expect(p3.is_tls);

    // 4. Root path default
    const p4 = try ParsedUrl.parse("https://duckduckgo.com");
    try std.testing.expectEqualStrings("duckduckgo.com", p4.host);
    try std.testing.expectEqualStrings("/", p4.path);

    // 5. Empty URL error
    try std.testing.expectError(error.EmptyUrl, ParsedUrl.parse(""));
}

test "http_client: parseIpv4String valid and invalid inputs" {
    // Valid cases
    const ip1 = parseIpv4String("10.10.1.92").?;
    try std.testing.expectEqual([4]u8{ 10, 10, 1, 92 }, ip1);

    const ip2 = parseIpv4String("192.168.1.1").?;
    try std.testing.expectEqual([4]u8{ 192, 168, 1, 1 }, ip2);

    const ip3 = parseIpv4String("255.255.255.255").?;
    try std.testing.expectEqual([4]u8{ 255, 255, 255, 255 }, ip3);

    // Invalid / Malformed cases
    try std.testing.expect(parseIpv4String("256.0.0.1") == null);
    try std.testing.expect(parseIpv4String("10.10.1") == null);
    try std.testing.expect(parseIpv4String("10.10.1.1.1") == null);
    try std.testing.expect(parseIpv4String("1.2.3.4.evil.com") == null);
    try std.testing.expect(parseIpv4String("hello.world") == null);
    try std.testing.expect(parseIpv4String("") == null);
}

test "http_client: buildHttpRequest wire formatting" {
    var buf: [1024]u8 = undefined;

    // GET request
    const len1 = try buildHttpRequest("GET", "/0/public/Ticker?pair=SOLUSD", "api.kraken.com", "", &buf);
    const req1 = buf[0..len1];
    try std.testing.expect(std.mem.startsWith(u8, req1, "GET /0/public/Ticker?pair=SOLUSD HTTP/1.1\r\n"));
    try std.testing.expect(std.mem.indexOf(u8, req1, "Host: api.kraken.com\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, req1, "User-Agent: KaOS-Agent/1.0") != null);
    try std.testing.expect(std.mem.indexOf(u8, req1, "Connection: close\r\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, req1, "\r\n\r\n"));

    // POST request with body
    const body = "{\"query\":\"solana price\"}";
    const len2 = try buildHttpRequest("POST", "/v1/chat", "10.10.1.201", body, &buf);
    const req2 = buf[0..len2];
    try std.testing.expect(std.mem.startsWith(u8, req2, "POST /v1/chat HTTP/1.1\r\n"));
    try std.testing.expect(std.mem.indexOf(u8, req2, "Content-Length: 24\r\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, req2, body));

    // Buffer overflow guard
    var tiny_buf: [16]u8 = undefined;
    try std.testing.expectError(error.NoSpaceLeft, buildHttpRequest("GET", "/", "localhost", "", &tiny_buf));
}

test "http_client: HttpResponse parsing" {
    // Standard 200 OK
    const raw200 = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 13\r\n\r\n{\"status\":\"ok\"}";
    const resp200 = HttpResponse.parse(raw200).?;
    try std.testing.expectEqual(@as(u16, 200), resp200.status_code);
    try std.testing.expectEqualStrings("OK", resp200.status_text);
    try std.testing.expectEqualStrings("{\"status\":\"ok\"}", resp200.body);

    // 404 Not Found
    const raw404 = "HTTP/1.1 404 Not Found\r\nServer: nginx\r\n\r\nPage missing";
    const resp404 = HttpResponse.parse(raw404).?;
    try std.testing.expectEqual(@as(u16, 404), resp404.status_code);
    try std.testing.expectEqualStrings("Not Found", resp404.status_text);
    try std.testing.expectEqualStrings("Page missing", resp404.body);

    // Malformed / Non-HTTP
    try std.testing.expect(HttpResponse.parse("GARBAGE DATA NOT HTTP") == null);
    try std.testing.expect(HttpResponse.parse("") == null);
}

test "http_client: resolveHostToIp bootstrap routing" {
    // Literal IP
    const ip_lit = resolveHostToIp("10.10.1.92").?;
    try std.testing.expectEqual([4]u8{ 10, 10, 1, 92 }, ip_lit);

    // Bootstrap host table
    const kraken_ip = resolveHostToIp("api.kraken.com").?;
    try std.testing.expectEqual([4]u8{ 104, 17, 185, 205 }, kraken_ip);

    const ddg_ip = resolveHostToIp("api.duckduckgo.com").?;
    try std.testing.expectEqual([4]u8{ 40, 89, 244, 232 }, ddg_ip);

    const gh_ip = resolveHostToIp("github.com").?;
    try std.testing.expectEqual([4]u8{ 140, 82, 121, 4 }, gh_ip);
}

test "http_client: TLS 1.3 ClientHello wire format validation" {
    const MockSink = struct {
        fn readStream(r: *std.Io.Reader, w: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
            _ = r;
            _ = w;
            _ = limit;
            return error.EndOfStream;
        }

        fn writeDrain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
            _ = splat;
            var total: usize = 0;
            const buffered = w.buffered();
            if (buffered.len > 0) {
                total += buffered.len;
            }
            for (data) |chunk| {
                total += chunk.len;
            }
            return w.consume(total);
        }
    };

    var mock_r_buf: [20480]u8 = undefined;
    var mock_reader: std.Io.Reader = .{
        .vtable = &.{ .stream = MockSink.readStream },
        .buffer = &mock_r_buf,
        .seek = 0,
        .end = 0,
    };

    var mock_w_buf: [20480]u8 = undefined;
    var mock_writer: std.Io.Writer = .{
        .vtable = &.{ .drain = MockSink.writeDrain },
        .buffer = &mock_w_buf,
        .end = 0,
    };

    var r_buf: [20480]u8 = undefined;
    var w_buf: [20480]u8 = undefined;
    var entropy: [tls.Client.Options.entropy_len]u8 = undefined;
    fillTlsEntropy(&entropy);

    const opts: tls.Client.Options = .{
        .host = .{ .explicit = "api.kraken.com" },
        .ca = .no_verification,
        .write_buffer = &w_buf,
        .read_buffer = &r_buf,
        .entropy = &entropy,
        .realtime_now = std.Io.Timestamp.zero,
        .allow_truncation_attacks = true,
    };

    const res = tls.Client.init(&mock_reader, &mock_writer, opts);
    try std.testing.expectError(error.TlsConnectionTruncated, res);
}

test "http_client: buildBrowserHttpRequest chameleon headers" {
    var buf: [2048]u8 = undefined;
    const len = try buildBrowserHttpRequest("GET", "/html/?q=SpaceX", "html.duckduckgo.com", "", &buf);
    const req = buf[0..len];

    try std.testing.expect(std.mem.startsWith(u8, req, "GET /html/?q=SpaceX HTTP/1.1\r\n"));
    try std.testing.expect(std.mem.indexOf(u8, req, "Host: html.duckduckgo.com\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, req, "User-Agent: Mozilla/5.0") != null);
    try std.testing.expect(std.mem.indexOf(u8, req, "Accept-Encoding: identity\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, req, "Sec-Ch-Ua: ") != null);
    try std.testing.expect(std.mem.indexOf(u8, req, "Sec-Ch-Ua-Platform: \"Windows\"\r\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, req, "\r\n\r\n"));
}

test "http_client: resolveHostToIp duckduckgo html host" {
    const ip = resolveHostToIp("html.duckduckgo.com").?;
    try std.testing.expectEqual([4]u8{ 40, 89, 244, 232 }, ip);
}

test "http_client: NvmeStreamCtx Content-Length, Content-Range, and resume sector rounding" {
    // 1. Content-Length parsing: normal, missing, malformed
    try std.testing.expectEqual(@as(?u64, 26_878_831_200), NvmeStreamCtx.parseContentLength("HTTP/1.1 200 OK\r\nContent-Length: 26878831200\r\nConnection: close"));
    try std.testing.expectEqual(@as(?u64, 4096), NvmeStreamCtx.parseContentLength("HTTP/1.1 200 OK\r\ncontent-length:  4096 \r\n"));
    try std.testing.expectEqual(@as(?u64, null), NvmeStreamCtx.parseContentLength("HTTP/1.1 200 OK\r\nAccept-Ranges: bytes"));
    try std.testing.expectEqual(@as(?u64, null), NvmeStreamCtx.parseContentLength("HTTP/1.1 200 OK\r\nContent-Length: abc"));
    try std.testing.expectEqual(@as(?u64, null), NvmeStreamCtx.parseContentLength("HTTP/1.1 200 OK\r\nContent-Length: 0"));
    try std.testing.expectEqual(@as(?u64, null), NvmeStreamCtx.parseContentLength("HTTP/1.1 200 OK\r\nContent-Length: "));

    // 2. Content-Range parsing: normal, missing, malformed, wrong total
    const cr_hdr = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 11539382272-26878831199/26878831200\r\nConnection: close";
    try std.testing.expectEqual(@as(?u64, 11_539_382_272), NvmeStreamCtx.parseContentRange(cr_hdr, 26_878_831_200));
    try std.testing.expectEqual(@as(?u64, null), NvmeStreamCtx.parseContentRange("HTTP/1.1 206 Partial Content\r\nAccept-Ranges: bytes", 26_878_831_200));
    try std.testing.expectEqual(@as(?u64, null), NvmeStreamCtx.parseContentRange("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes bad", 26_878_831_200));
    try std.testing.expectEqual(@as(?u64, null), NvmeStreamCtx.parseContentRange("HTTP/1.1 206 Partial Content\r\nContent-Range: items 0-99/100", 100));
    try std.testing.expectEqual(@as(?u64, null), NvmeStreamCtx.parseContentRange("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 50-10/100", 100));
    try std.testing.expectEqual(@as(?u64, null), NvmeStreamCtx.parseContentRange("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-50/100", 100));
    try std.testing.expectEqual(@as(?u64, null), NvmeStreamCtx.parseContentRange(cr_hdr, 99_999_999));

    // 3. Resume-offset sector rounding
    try std.testing.expectEqual(@as(u64, 0), NvmeStreamCtx.roundDownToSector(0));
    try std.testing.expectEqual(@as(u64, 0), NvmeStreamCtx.roundDownToSector(511));
    try std.testing.expectEqual(@as(u64, 512), NvmeStreamCtx.roundDownToSector(512));
    try std.testing.expectEqual(@as(u64, 512), NvmeStreamCtx.roundDownToSector(513));
    try std.testing.expectEqual(@as(u64, 11_539_382_272), NvmeStreamCtx.roundDownToSector(11_539_382_476));

    // 4. Short-read rejection and resume-from-sector-boundary end-to-end
    var mock = storage.MockMemory{};
    var sdev = storage.BlockDevice{ .present = true, .owned = true, .mock_memory = &mock };
    var payload: [2000]u8 = undefined;
    for (&payload, 0..) |*b, i| b.* = @truncate(i *% 31 +% 7);

    var ctx = NvmeStreamCtx{ .sdev = &sdev, .data_lba = 10, .max_sectors = 100 };
    try std.testing.expect(NvmeStreamCtx.callback(&ctx, "HTTP/1.1 200 OK\r\nContent-Length: 2000\r\n\r\n"));
    try std.testing.expect(NvmeStreamCtx.callback(&ctx, payload[0..1200]));
    try std.testing.expect(!ctx.finalize());
    try std.testing.expectEqualStrings("short read 1200 of 2000 bytes", sdev.getLastError());

    const resume_off = ctx.prepareResume().?;
    try std.testing.expectEqual(@as(u64, 1024), resume_off);
    try std.testing.expectEqual(@as(u64, 2), ctx.sectors_written);
    try std.testing.expect(NvmeStreamCtx.callback(&ctx, "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 1024-1999/2000\r\n\r\n"));
    try std.testing.expect(NvmeStreamCtx.callback(&ctx, payload[1024..2000]));
    try std.testing.expect(ctx.finalize());
    try std.testing.expectEqual(std.hash.Wyhash.hash(0, &payload), ctx.hasher.final());
}
