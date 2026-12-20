//! mDNS responder (RFC 6762 / 6763): answers `kyaotik.local` A and `_http._tcp.local` service
//! discovery so a browser finds the appliance at http://kyaotik.local:8080 with zero config.
//! Pure wire format, zero allocation. The packet loop owns framing and time (http.zig).
//!
//! Naming: probe `kyaotik.local` once after the lease. A conflicting answer while probing means
//! another host owns it, so take `kyaotik-<last 2 MAC bytes>.local` and probe again. Once announced
//! we keep the name and re-announce (at most 1/s) when someone else claims it.
const std = @import("std");

pub const PORT: u16 = 5353;
pub const GROUP_IP = [4]u8{ 224, 0, 0, 251 };
pub const GROUP_MAC = [6]u8{ 0x01, 0x00, 0x5E, 0x00, 0x00, 0xFB };
pub const TTL_S: u32 = 120;
/// ponytail: one probe and one 250 ms wait (RFC 6762 asks for three); add probes if a LAN races us.
pub const PROBE_WAIT_MS: u64 = 250;
pub const DEFEND_INTERVAL_MS: u64 = 1000;

const T_A: u16 = 1;
const T_PTR: u16 = 12;
const T_TXT: u16 = 16;
const T_SRV: u16 = 33;
const T_ANY: u16 = 255;
const C_IN: u16 = 1;
const CACHE_FLUSH: u16 = 0x8000; // unique records (RFC 6762 §10.2)
const QU: u16 = 0x8000; // "unicast response wanted" bit on a question's class
const SERVICE = "_http._tcp.local";
const TXT_PATH = "\x06path=/";

const A: u8 = 1;
const PTR: u8 = 2;
const SRV: u8 = 4;
const TXT: u8 = 8;
const ALL: u8 = A | PTR | SRV | TXT;

pub const Phase = enum { idle, probing, announced };

pub const Responder = struct {
    mac: [6]u8,
    ip: [4]u8,
    port: u16,
    label_buf: [16]u8 = undefined,
    label_len: usize = 0,
    phase: Phase = .idle,
    probe_deadline_ms: u64 = 0,
    last_defend_ms: ?u64 = null,

    pub fn init(mac: [6]u8, ip: [4]u8, port: u16) Responder {
        var r = Responder{ .mac = mac, .ip = ip, .port = port };
        @memcpy(r.label_buf[0..7], "kyaotik");
        r.label_len = 7;
        return r;
    }

    pub fn label(self: *const Responder) []const u8 {
        return self.label_buf[0..self.label_len];
    }

    fn hostName(self: *const Responder, buf: *[32]u8) []const u8 {
        return std.fmt.bufPrint(buf, "{s}.local", .{self.label()}) catch unreachable;
    }

    fn instanceName(self: *const Responder, buf: *[48]u8) []const u8 {
        return std.fmt.bufPrint(buf, "{s}." ++ SERVICE, .{self.label()}) catch unreachable;
    }

    fn takeFallbackName(self: *Responder) void {
        self.label_len = (std.fmt.bufPrint(&self.label_buf, "kyaotik-{x:0>2}{x:0>2}", .{ self.mac[4], self.mac[5] }) catch unreachable).len;
    }

    /// Reply for a query addressed to us, or null. Silent until the name is announced.
    pub fn answer(self: *const Responder, msg: []const u8, out: []u8) ?usize {
        if (self.phase != .announced or msg.len < 12) return null;
        const flags = be16(msg[2..4]);
        if (flags & 0x8000 != 0 or (flags >> 11) & 0xF != 0) return null; // responses, non-QUERY opcodes
        var hb: [32]u8 = undefined;
        var ib: [48]u8 = undefined;
        const host = self.hostName(&hb);
        const inst = self.instanceName(&ib);

        var rd = Reader{ .msg = msg, .pos = 12 };
        var nb: [256]u8 = undefined;
        var an: u8 = 0;
        for (0..be16(msg[4..6])) |_| {
            const q = rd.name(&nb) orelse return null;
            const qtype = rd.int16() orelse return null;
            const qclass = (rd.int16() orelse return null) & ~QU;
            if (qclass != C_IN and qclass != T_ANY) continue;
            const any = qtype == T_ANY;
            if (std.ascii.eqlIgnoreCase(q, host) and (any or qtype == T_A)) an |= A;
            if (std.ascii.eqlIgnoreCase(q, SERVICE) and (any or qtype == T_PTR)) an |= PTR;
            if (std.ascii.eqlIgnoreCase(q, inst)) {
                if (any or qtype == T_SRV) an |= SRV;
                if (any or qtype == T_TXT) an |= TXT;
            }
        }
        if (an == 0) return null;
        var ar: u8 = 0;
        if (an & PTR != 0) ar |= SRV | TXT | A;
        if (an & SRV != 0) ar |= A;
        return self.respond(an, ar & ~an, out);
    }

    /// Unsolicited announcement of every record (RFC 6762 §8.3).
    pub fn announce(self: *const Responder, out: []u8) ?usize {
        return self.respond(ALL, 0, out);
    }

    /// Probe query: ANY <host> with QU, our proposed A record in the authority section.
    pub fn probe(self: *const Responder, out: []u8) ?usize {
        var hb: [32]u8 = undefined;
        const host = self.hostName(&hb);
        var w = Writer{ .out = out };
        w.header(0, 1, 0, 1, 0) catch return null;
        w.name(host) catch return null;
        w.int16(T_ANY) catch return null;
        w.int16(C_IN | QU) catch return null;
        self.record(&w, A) catch return null;
        return w.pos;
    }

    /// Another host's response claiming our host name at a different address.
    pub fn conflicts(self: *const Responder, msg: []const u8) bool {
        if (msg.len < 12 or be16(msg[2..4]) & 0x8000 == 0) return false;
        var hb: [32]u8 = undefined;
        const host = self.hostName(&hb);
        var rd = Reader{ .msg = msg, .pos = 12 };
        var nb: [256]u8 = undefined;
        for (0..be16(msg[4..6])) |_| {
            _ = rd.name(&nb) orelse return false;
            rd.pos += 4;
        }
        const records = @as(usize, be16(msg[6..8])) + be16(msg[8..10]) + be16(msg[10..12]);
        for (0..records) |_| {
            const n = rd.name(&nb) orelse return false;
            const rtype = rd.int16() orelse return false;
            rd.pos += 6; // class, ttl
            const rdlen = rd.int16() orelse return false;
            if (rd.pos + rdlen > msg.len) return false;
            const rdata = msg[rd.pos..][0..rdlen];
            rd.pos += rdlen;
            if (rtype == T_A and rdlen == 4 and std.ascii.eqlIgnoreCase(n, host) and !std.mem.eql(u8, rdata, &self.ip)) return true;
        }
        return false;
    }

    /// Drives probe then announce. Returns a payload to multicast now, or null.
    pub fn tick(self: *Responder, now_ms: u64, out: []u8) ?usize {
        switch (self.phase) {
            .idle => {
                self.phase = .probing;
                self.probe_deadline_ms = now_ms + PROBE_WAIT_MS;
                return self.probe(out);
            },
            .probing => {
                if (now_ms < self.probe_deadline_ms) return null;
                self.phase = .announced;
                return self.announce(out);
            },
            .announced => return null,
        }
    }

    /// Feed every response seen on the wire. Returns a defending announcement to send, or null.
    pub fn onResponse(self: *Responder, msg: []const u8, now_ms: u64, out: []u8) ?usize {
        if (!self.conflicts(msg)) return null;
        switch (self.phase) {
            .probing => {
                self.takeFallbackName();
                self.phase = .idle; // next tick probes the fallback name
                return null;
            },
            .announced => {
                if (self.last_defend_ms) |t| if (now_ms -| t < DEFEND_INTERVAL_MS) return null;
                self.last_defend_ms = now_ms;
                return self.announce(out);
            },
            .idle => return null,
        }
    }

    fn respond(self: *const Responder, an: u8, ar: u8, out: []u8) ?usize {
        var w = Writer{ .out = out };
        w.header(0x8400, 0, @popCount(an), 0, @popCount(ar)) catch return null; // QR + AA
        for ([_]u8{ an, ar }) |set| {
            for ([_]u8{ PTR, SRV, TXT, A }) |rec| {
                if (set & rec != 0) self.record(&w, rec) catch return null;
            }
        }
        return w.pos;
    }

    fn record(self: *const Responder, w: *Writer, rec: u8) !void {
        var hb: [32]u8 = undefined;
        var ib: [48]u8 = undefined;
        const host = self.hostName(&hb);
        const inst = self.instanceName(&ib);
        switch (rec) {
            A => {
                try w.rr(host, T_A, C_IN | CACHE_FLUSH, 4);
                try w.bytes(&self.ip);
            },
            PTR => { // shared record: no cache-flush bit
                try w.rr(SERVICE, T_PTR, C_IN, nameLen(inst));
                try w.name(inst);
            },
            SRV => {
                try w.rr(inst, T_SRV, C_IN | CACHE_FLUSH, @intCast(6 + nameLen(host)));
                try w.int16(0); // priority
                try w.int16(0); // weight
                try w.int16(self.port);
                try w.name(host);
            },
            TXT => {
                try w.rr(inst, T_TXT, C_IN | CACHE_FLUSH, TXT_PATH.len);
                try w.bytes(TXT_PATH);
            },
            else => unreachable,
        }
    }
};

fn be16(b: []const u8) u16 {
    return std.mem.readInt(u16, b[0..2], .big);
}

/// Encoded length of an uncompressed dotted name: one length byte per label plus the root.
fn nameLen(dotted: []const u8) u16 {
    return @intCast(dotted.len + 2);
}

const Reader = struct {
    msg: []const u8,
    pos: usize,

    fn int16(self: *Reader) ?u16 {
        if (self.pos + 2 > self.msg.len) return null;
        defer self.pos += 2;
        return be16(self.msg[self.pos..]);
    }

    /// Reads a possibly compressed name as lowercase dotted text. Null on malformed input.
    fn name(self: *Reader, out: *[256]u8) ?[]const u8 {
        var p = self.pos;
        var n: usize = 0;
        var jumped = false;
        var hops: u8 = 0;
        while (true) {
            if (p >= self.msg.len) return null;
            const len = self.msg[p];
            if (len == 0) {
                if (!jumped) self.pos = p + 1;
                return out[0..n];
            }
            if (len & 0xC0 == 0xC0) {
                if (p + 1 >= self.msg.len or hops == 16) return null; // truncated or pointer loop
                if (!jumped) self.pos = p + 2;
                jumped = true;
                hops += 1;
                p = (@as(usize, len & 0x3F) << 8) | self.msg[p + 1];
                continue;
            }
            if (len > 63 or p + 1 + len > self.msg.len or n + len + 1 > out.len) return null;
            if (n > 0) {
                out[n] = '.';
                n += 1;
            }
            for (self.msg[p + 1 ..][0..len]) |c| {
                out[n] = std.ascii.toLower(c);
                n += 1;
            }
            p += 1 + len;
        }
    }
};

const Writer = struct {
    out: []u8,
    pos: usize = 0,

    fn bytes(self: *Writer, b: []const u8) !void {
        if (self.pos + b.len > self.out.len) return error.NoSpace;
        @memcpy(self.out[self.pos..][0..b.len], b);
        self.pos += b.len;
    }
    fn int16(self: *Writer, v: u16) !void {
        var b: [2]u8 = undefined;
        std.mem.writeInt(u16, &b, v, .big);
        try self.bytes(&b);
    }
    fn int32(self: *Writer, v: u32) !void {
        var b: [4]u8 = undefined;
        std.mem.writeInt(u32, &b, v, .big);
        try self.bytes(&b);
    }
    fn header(self: *Writer, flags: u16, qd: u16, an: u16, ns: u16, ar: u16) !void {
        for ([_]u16{ 0, flags, qd, an, ns, ar }) |v| try self.int16(v); // id 0 for multicast
    }
    fn name(self: *Writer, dotted: []const u8) !void {
        var it = std.mem.splitScalar(u8, dotted, '.');
        while (it.next()) |l| {
            if (l.len == 0 or l.len > 63) return error.BadName;
            try self.bytes(&[_]u8{@intCast(l.len)});
            try self.bytes(l);
        }
        try self.bytes(&[_]u8{0});
    }
    fn rr(self: *Writer, n: []const u8, rtype: u16, class: u16, rdlen: u16) !void {
        try self.name(n);
        try self.int16(rtype);
        try self.int16(class);
        try self.int32(TTL_S);
        try self.int16(rdlen);
    }
};

// ============================================================================
// Tests (run by zig build test): wire-format queries as Windows, macOS and Avahi send them
// ============================================================================

const testing = std.testing;
const MAC = [6]u8{ 0x58, 0x47, 0xCA, 0x7B, 0xD4, 0x73 };
const IP = [4]u8{ 10, 10, 1, 92 };

fn announced() Responder {
    var r = Responder.init(MAC, IP, 8080);
    r.phase = .announced;
    return r;
}

/// Builds a one-question query the way resolvers send it.
fn query(buf: []u8, qname: []const u8, qtype: u16, qclass: u16) []const u8 {
    var w = Writer{ .out = buf };
    w.header(0, 1, 0, 0, 0) catch unreachable;
    w.name(qname) catch unreachable;
    w.int16(qtype) catch unreachable;
    w.int16(qclass) catch unreachable;
    return buf[0..w.pos];
}

const Parsed = struct { an: u16, ar: u16, types: [8]u16 = undefined, n: usize = 0, a_ip: ?[4]u8 = null, srv_port: ?u16 = null, ptr_target: [256]u8 = undefined, ptr_len: usize = 0 };

fn parse(msg: []const u8) !Parsed {
    try testing.expectEqual(@as(u16, 0x8400), be16(msg[2..4]));
    try testing.expectEqual(@as(u16, 0), be16(msg[4..6]));
    var p = Parsed{ .an = be16(msg[6..8]), .ar = be16(msg[10..12]) };
    var rd = Reader{ .msg = msg, .pos = 12 };
    var nb: [256]u8 = undefined;
    for (0..p.an + p.ar) |_| {
        _ = rd.name(&nb) orelse return error.Malformed;
        const t = rd.int16().?;
        rd.pos += 6;
        const len = rd.int16().?;
        const data = msg[rd.pos..][0..len];
        p.types[p.n] = t;
        p.n += 1;
        if (t == T_A) p.a_ip = data[0..4].*;
        if (t == T_SRV) p.srv_port = be16(data[4..6]);
        if (t == T_PTR) {
            var sub = Reader{ .msg = msg, .pos = rd.pos };
            const target = sub.name(&p.ptr_target) orelse return error.Malformed;
            p.ptr_len = target.len;
        }
        rd.pos += len;
    }
    try testing.expectEqual(msg.len, rd.pos);
    return p;
}

test "mdns: kyaotik.local A query gets the node address" {
    const r = announced();
    var qb: [128]u8 = undefined;
    var out: [512]u8 = undefined;
    const n = r.answer(query(&qb, "kyaotik.local", T_A, C_IN), &out).?;
    const p = try parse(out[0..n]);
    try testing.expectEqual(@as(u16, 1), p.an);
    try testing.expectEqual(@as(u16, 0), p.ar);
    try testing.expectEqual(IP, p.a_ip.?);
}

test "mdns: case-insensitive name and QU bit are accepted" {
    const r = announced();
    var qb: [128]u8 = undefined;
    var out: [512]u8 = undefined;
    const p = try parse(out[0..r.answer(query(&qb, "KyAoTiK.LOCAL", T_ANY, C_IN | QU), &out).?]);
    try testing.expectEqual(IP, p.a_ip.?);
}

test "mdns: _http._tcp.local PTR browse returns the instance plus SRV, TXT and A" {
    const r = announced();
    var qb: [128]u8 = undefined;
    var out: [512]u8 = undefined;
    const p = try parse(out[0..r.answer(query(&qb, SERVICE, T_PTR, C_IN), &out).?]);
    try testing.expectEqual(@as(u16, 1), p.an);
    try testing.expectEqual(@as(u16, 3), p.ar);
    try testing.expectEqual(T_PTR, p.types[0]);
    try testing.expectEqualStrings("kyaotik._http._tcp.local", p.ptr_target[0..p.ptr_len]);
    try testing.expectEqual(@as(u16, 8080), p.srv_port.?);
    try testing.expectEqual(IP, p.a_ip.?);
}

test "mdns: compressed second question is resolved through its pointer" {
    const r = announced();
    // Q1: _http._tcp.local PTR. Q2: "kyaotik" + pointer to "local" inside Q1 (offset 12 + 1+5 + 1+4).
    var qb: [128]u8 = undefined;
    var w = Writer{ .out = &qb };
    try w.header(0, 2, 0, 0, 0);
    try w.name(SERVICE);
    try w.int16(T_PTR);
    try w.int16(C_IN);
    try w.bytes(&[_]u8{ 7, 'k', 'y', 'a', 'o', 't', 'i', 'k', 0xC0, 12 + 6 + 5 });
    try w.int16(T_A);
    try w.int16(C_IN);
    var out: [512]u8 = undefined;
    const p = try parse(out[0..r.answer(qb[0..w.pos], &out).?]);
    try testing.expectEqual(@as(u16, 2), p.an); // PTR and A both answered
    try testing.expectEqual(@as(u16, 2), p.ar); // SRV and TXT, A not repeated
}

test "mdns: ignores other names, responses, probing phase and malformed packets" {
    var r = announced();
    var qb: [128]u8 = undefined;
    var out: [512]u8 = undefined;
    try testing.expectEqual(@as(?usize, null), r.answer(query(&qb, "printer.local", T_A, C_IN), &out));
    var resp = qb;
    const q = query(&resp, "kyaotik.local", T_A, C_IN);
    resp[2] = 0x84; // QR set: a response, not a query
    try testing.expectEqual(@as(?usize, null), r.answer(q, &out));
    try testing.expectEqual(@as(?usize, null), r.answer(q[0..11], &out));
    // Pointer loop: name points at itself.
    const loop = [_]u8{ 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0xC0, 12, 0, 1, 0, 1 };
    try testing.expectEqual(@as(?usize, null), r.answer(&loop, &out));
    r.phase = .probing;
    try testing.expectEqual(@as(?usize, null), r.answer(query(&qb, "kyaotik.local", T_A, C_IN), &out));
}

test "mdns: lease tick probes, then announces every record after the wait" {
    var r = Responder.init(MAC, IP, 8080);
    var out: [512]u8 = undefined;
    const n = r.tick(1000, &out).?;
    try testing.expectEqual(Phase.probing, r.phase);
    try testing.expectEqual(@as(u16, 1), be16(out[4..6])); // one question
    try testing.expectEqual(@as(u16, 1), be16(out[8..10])); // proposed A in authority
    var rd = Reader{ .msg = out[0..n], .pos = 12 };
    var nb: [256]u8 = undefined;
    try testing.expectEqualStrings("kyaotik.local", rd.name(&nb).?);
    try testing.expectEqual(T_ANY, rd.int16().?);
    try testing.expectEqual(C_IN | QU, rd.int16().?);
    try testing.expectEqual(@as(?usize, null), r.tick(1000 + PROBE_WAIT_MS - 1, &out));
    const p = try parse(out[0..r.tick(1000 + PROBE_WAIT_MS, &out).?]);
    try testing.expectEqual(@as(u16, 4), p.an);
    try testing.expectEqual(Phase.announced, r.phase);
    try testing.expectEqual(@as(?usize, null), r.tick(99_999, &out));
}

fn foreignClaim(buf: []u8, host: []const u8, ip: [4]u8) []const u8 {
    var w = Writer{ .out = buf };
    w.header(0x8400, 0, 1, 0, 0) catch unreachable;
    w.rr(host, T_A, C_IN | CACHE_FLUSH, 4) catch unreachable;
    w.bytes(&ip) catch unreachable;
    return buf[0..w.pos];
}

test "mdns: collision while probing falls back to kyaotik-<MAC4>.local" {
    var r = Responder.init(MAC, IP, 8080);
    var out: [512]u8 = undefined;
    var cb: [128]u8 = undefined;
    _ = r.tick(0, &out);
    try testing.expectEqual(@as(?usize, null), r.onResponse(foreignClaim(&cb, "kyaotik.local", .{ 10, 10, 1, 50 }), 10, &out));
    try testing.expectEqualStrings("kyaotik-d473", r.label());
    try testing.expectEqual(Phase.idle, r.phase);
    const n = r.tick(20, &out).?; // probes the fallback name
    var rd = Reader{ .msg = out[0..n], .pos = 12 };
    var nb: [256]u8 = undefined;
    try testing.expectEqualStrings("kyaotik-d473.local", rd.name(&nb).?);
    // Our own address in someone's cache is not a conflict.
    try testing.expect(!r.conflicts(foreignClaim(&cb, "kyaotik-d473.local", IP)));
}

test "mdns: announced name is defended at most once per second" {
    var r = announced();
    var out: [512]u8 = undefined;
    var cb: [128]u8 = undefined;
    const claim = foreignClaim(&cb, "kyaotik.local", .{ 10, 10, 1, 50 });
    try testing.expect(r.onResponse(claim, 5000, &out) != null);
    try testing.expectEqual(@as(?usize, null), r.onResponse(claim, 5500, &out));
    try testing.expect(r.onResponse(claim, 6000, &out) != null);
    try testing.expectEqualStrings("kyaotik", r.label());
}
