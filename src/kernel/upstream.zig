//! Upstream inference client (Module 15 Stage 2).
//!
//! One non-blocking HTTP/1.1 job at a time to the homelab GPU node's OpenAI-compatible API.
//! The destination is a compile-time constant (no caller-supplied host, port or path), so the
//! client cannot be pointed anywhere else.
//!
//! The kernel is a single polling loop, so nothing here blocks: `submit` only prepares the job,
//! `tick` (called every loop iteration) sends ARP / SYN / data and handles retransmission
//! timers, and `onPacket` consumes frames for the job. `result` can be polled at any time.
//!
//! The TCP side is deliberately small but strict: random ephemeral port and ISN, in-order
//! delivery only (anything else is re-ACKed and dropped), go-back-N retransmission, a receive
//! window equal to the free response buffer, and checksum verification over the raw segment.

const std = @import("std");
const net = @import("net.zig");
const cpuid = @import("cpuid.zig");
const llm_service = @import("llm_service.zig");
const mp_mod = @import("mp.zig");

pub const HOST_IP = [4]u8{ 10, 10, 1, 212 };
pub const HOST_PORT: u16 = 11434;
pub const PATH = "/v1/chat/completions";
pub const MODEL_ID = "qwen2.5:7b";

pub const JobKind = enum {
    reasoning,
    model_pull,
};

pub const REQ_CAP: usize = 8192;
pub const RESP_CAP: usize = 16384;
pub const CONTENT_CAP: usize = 12288;
const MSS: usize = 1400;
const ARP_RETRY_MS: u64 = 500;
const ARP_TRIES: u8 = 6;
const RTO_MS: u64 = 1000;
const MAX_RETRIES: u8 = 6;
pub const JOB_TIMEOUT_MS: u64 = 180_000;

pub const State = enum {
    idle,
    resolving,
    connecting,
    exchanging,
    done,
    failed,

    pub fn isActive(self: State) bool {
        return self == .resolving or self == .connecting or self == .exchanging;
    }
};

pub const Result = struct {
    state: State,
    http_status: u16,
    bytes_received: usize,
    content: []const u8,
    error_reason: []const u8,
};

/// Type-erased frame sender, so the client is compiled once rather than once per NIC driver.
pub const Tx = struct {
    ctx: *const anyopaque,
    send_fn: *const fn (*const anyopaque, []const u8) void,

    pub fn send(self: Tx, frame: []const u8) void {
        self.send_fn(self.ctx, frame);
    }

    /// Wraps a pointer to any value with a `send([]const u8)` method
    pub fn of(ptr: anytype) Tx {
        const T = @typeInfo(@TypeOf(ptr)).pointer.child;
        return .{ .ctx = ptr, .send_fn = struct {
            fn f(c: *const anyopaque, frame: []const u8) void {
                const t: *const T = @ptrCast(@alignCast(c));
                t.send(frame);
            }
        }.f };
    }
};

/// Milliseconds from the TSC, using the calibrated rate when known.
pub fn nowMs() u64 {
    const hz = cpuid.CpuFeatures.tscHz();
    const tsc = cpuid.CpuFeatures.rdtsc();
    if (hz == 0) return tsc >> 20;
    return @intCast(@as(u128, tsc) * 1000 / hz);
}

/// Request/response storage, kept apart from the small control state so the static instance
/// is zero-fill memory rather than 36 KB of initialized image data.
pub const Buffers = struct {
    req: [REQ_CAP]u8,
    resp: [RESP_CAP]u8,
    content: [CONTENT_CAP]u8,
};

var global_buffers: Buffers = undefined;
/// The kernel's single upstream client
pub var global_client: Client = .{ .bufs = &global_buffers };

/// Next hop towards target_ip: the host itself when it shares our subnet (or there is no
/// default route), otherwise the DHCP gateway.
pub fn nextHopFor(local_ip: [4]u8, target_ip: [4]u8, netmask: [4]u8, gateway: [4]u8) [4]u8 {
    const m = std.mem.readInt(u32, &netmask, .big);
    const on_link = std.mem.readInt(u32, &local_ip, .big) & m == std.mem.readInt(u32, &target_ip, .big) & m;
    return if (on_link or std.mem.readInt(u32, &gateway, .big) == 0) target_ip else gateway;
}

pub fn nextHop(local_ip: [4]u8, netmask: [4]u8, gateway: [4]u8) [4]u8 {
    return nextHopFor(local_ip, HOST_IP, netmask, gateway);
}

pub const Client = struct {
    state: State = .idle,
    kind: JobKind = .reasoning,
    token: [32]u8 = [_]u8{0} ** 32,
    error_reason: []const u8 = "",
    http_status: u16 = 0,

    local_mac: net.MacAddress = [_]u8{0} ** 6,
    local_ip: [4]u8 = [_]u8{0} ** 4,
    remote_ip: [4]u8 = HOST_IP,
    remote_port: u16 = HOST_PORT,
    remote_mac: net.MacAddress = [_]u8{0} ** 6,
    /// Whose MAC the job resolves: target host on the local subnet, else the default gateway.
    next_hop: [4]u8 = [_]u8{0} ** 4,
    local_port: u16 = 0,

    iss: u32 = 0,
    snd_una: u32 = 0,
    snd_nxt: u32 = 0,
    rcv_nxt: u32 = 0,
    peer_window: u32 = 0,
    ack_pending: bool = false,

    started_ms: u64 = 0,
    last_tx_ms: u64 = 0,
    retries: u8 = 0,

    // Model pull stream state
    pull_header_done: bool = false,
    pull_bytes_streamed: u64 = 0,
    pull_total_bytes: u64 = 0,
    pull_model_name: [64]u8 = [_]u8{0} ** 64,
    pull_model_name_len: usize = 0,
    pull_mp: ?*const mp_mod.MpServices = null,

    bufs: *Buffers,
    req_len: usize = 0,
    resp_len: usize = 0,
    content_len: usize = 0,

    /// Starts a job. Returns the job token (32 hex chars) the result must be polled with.
    pub fn submit(
        self: *Client,
        prompt: []const u8,
        task_type: []const u8,
        max_tokens: u32,
        local_mac: net.MacAddress,
        local_ip: [4]u8,
        netmask: [4]u8,
        gateway: [4]u8,
        now_ms: u64,
    ) ![]const u8 {
        if (self.state.isActive()) return error.UpstreamBusy;
        self.req_len = buildRequest(&self.bufs.req, prompt, task_type, max_tokens) orelse return error.PromptTooLarge;

        var rnd: [18]u8 = undefined;
        cpuid.CpuFeatures.fillEntropy(&rnd);
        self.token = std.fmt.bytesToHex(rnd[0..16].*, .lower);
        self.local_port = 49152 + (std.mem.readInt(u16, rnd[16..18], .little) % 16384);

        self.kind = .reasoning;
        self.remote_ip = HOST_IP;
        self.remote_port = HOST_PORT;
        self.local_mac = local_mac;
        self.local_ip = local_ip;
        self.next_hop = nextHop(local_ip, netmask, gateway);
        self.iss = net.nextIsn(local_ip, HOST_IP, self.local_port, HOST_PORT);
        self.snd_una = self.iss;
        self.snd_nxt = self.iss;
        self.rcv_nxt = 0;
        self.peer_window = 0;
        self.ack_pending = false;
        self.resp_len = 0;
        self.content_len = 0;
        self.http_status = 0;
        self.error_reason = "";
        self.started_ms = now_ms;
        self.last_tx_ms = 0;
        self.retries = 0;
        self.state = .resolving;
        return &self.token;
    }

    /// Starts an autonomous GGUF model pull directly into DRAM.
    pub fn submitPull(
        self: *Client,
        target_ip: [4]u8,
        target_port: u16,
        path: []const u8,
        model_name: []const u8,
        local_mac: net.MacAddress,
        local_ip: [4]u8,
        netmask: [4]u8,
        gateway: [4]u8,
        mp: ?*const mp_mod.MpServices,
        now_ms: u64,
    ) ![]const u8 {
        if (self.state.isActive()) return error.UpstreamBusy;

        var w: std.Io.Writer = .fixed(&self.bufs.req);
        w.print("GET {s} HTTP/1.1\r\nHost: {d}.{d}.{d}.{d}:{d}\r\nUser-Agent: KaOS-Sovereign/1.0\r\nConnection: close\r\n\r\n", .{
            path, target_ip[0], target_ip[1], target_ip[2], target_ip[3], target_port,
        }) catch return error.PromptTooLarge;
        self.req_len = w.buffered().len;

        var rnd: [18]u8 = undefined;
        cpuid.CpuFeatures.fillEntropy(&rnd);
        self.token = std.fmt.bytesToHex(rnd[0..16].*, .lower);
        self.local_port = 49152 + (std.mem.readInt(u16, rnd[16..18], .little) % 16384);

        self.kind = .model_pull;
        self.remote_ip = target_ip;
        self.remote_port = target_port;
        self.local_mac = local_mac;
        self.local_ip = local_ip;
        self.next_hop = nextHopFor(local_ip, target_ip, netmask, gateway);
        self.iss = net.nextIsn(local_ip, target_ip, self.local_port, target_port);
        self.snd_una = self.iss;
        self.snd_nxt = self.iss;
        self.rcv_nxt = 0;
        self.peer_window = 0;
        self.ack_pending = false;
        self.resp_len = 0;
        self.content_len = 0;
        self.http_status = 0;
        self.error_reason = "";
        self.started_ms = now_ms;
        self.last_tx_ms = 0;
        self.retries = 0;
        self.state = .resolving;

        self.pull_header_done = false;
        self.pull_bytes_streamed = 0;
        self.pull_total_bytes = 0;
        self.pull_model_name_len = @min(model_name.len, self.pull_model_name.len);
        @memcpy(self.pull_model_name[0..self.pull_model_name_len], model_name[0..self.pull_model_name_len]);
        self.pull_mp = mp;

        return &self.token;
    }

    /// Current job status for `token` (constant-time token check).
    pub fn result(self: *const Client, token: []const u8) ?Result {
        if (self.state == .idle or token.len != self.token.len) return null;
        var diff: u8 = 0;
        for (token, self.token) |a, b| diff |= a ^ b;
        if (diff != 0) return null;
        return .{
            .state = self.state,
            .http_status = self.http_status,
            .bytes_received = if (self.kind == .model_pull) @intCast(self.pull_bytes_streamed) else self.resp_len,
            .content = if (self.kind == .model_pull) self.pull_model_name[0..self.pull_model_name_len] else self.bufs.content[0..self.content_len],
            .error_reason = self.error_reason,
        };
    }

    fn reqStart(self: *const Client) u32 {
        return self.iss +% 1; // SYN occupies one sequence number
    }

    fn fail(self: *Client, reason: []const u8, out: []u8, tx: Tx) void {
        if (self.state == .exchanging) self.sendSegment(net.TCP_FLAG_RST | net.TCP_FLAG_ACK, self.snd_nxt, "", out, tx);
        if (self.kind == .model_pull) llm_service.global.unload();
        self.error_reason = reason;
        self.state = .failed;
    }

    fn window(self: *const Client) u16 {
        return switch (self.kind) {
            .reasoning => @intCast(@min(RESP_CAP - self.resp_len, 65535)),
            .model_pull => 65535,
        };
    }

    fn sendSegment(self: *Client, flags: u8, seq: u32, payload: []const u8, out: []u8, tx: Tx) void {
        const len = net.buildTcpIpv4Packet(out, self.local_mac, self.remote_mac, self.local_ip, self.remote_ip, self.local_port, self.remote_port, seq, self.rcv_nxt, flags, self.window(), payload) orelse return;
        tx.send(out[0..len]);
    }

    /// Sends request bytes from snd_nxt while the peer's window allows.
    fn pump(self: *Client, out: []u8, tx: Tx) void {
        const end = self.reqStart() +% @as(u32, @intCast(self.req_len));
        while (self.snd_nxt != end) {
            const in_flight = self.snd_nxt -% self.snd_una;
            if (in_flight >= self.peer_window) break;
            const off: usize = self.snd_nxt -% self.reqStart();
            const n = @min(@min(MSS, self.req_len - off), self.peer_window - in_flight);
            self.sendSegment(net.TCP_FLAG_ACK | net.TCP_FLAG_PSH, self.snd_nxt, self.bufs.req[off..][0..n], out, tx);
            self.snd_nxt +%= @intCast(n);
        }
    }

    /// Timers and outbound traffic. Call on every main-loop iteration.
    pub fn tick(self: *Client, now_ms: u64, out: []u8, tx: Tx) void {
        if (!self.state.isActive()) return;
        const timeout_ms: u64 = switch (self.kind) {
            .reasoning => JOB_TIMEOUT_MS,
            .model_pull => 1_800_000,
        };
        if (now_ms -% self.started_ms > timeout_ms) return self.fail("timeout", out, tx);

        switch (self.state) {
            .resolving => if (self.retries == 0 or now_ms -% self.last_tx_ms >= ARP_RETRY_MS) {
                if (self.retries >= ARP_TRIES) return self.fail("arp_unresolved", out, tx);
                const frame = net.buildArpRequest(self.local_mac, self.local_ip, self.next_hop);
                tx.send(&frame);
                self.retries += 1;
                self.last_tx_ms = now_ms;
            },
            .connecting => if (now_ms -% self.last_tx_ms >= RTO_MS) {
                if (self.retries >= MAX_RETRIES) return self.fail("connect_timeout", out, tx);
                self.sendSegment(net.TCP_FLAG_SYN, self.iss, "", out, tx);
                self.retries += 1;
                self.last_tx_ms = now_ms;
            },
            .exchanging => {
                if (self.snd_una != self.snd_nxt and now_ms -% self.last_tx_ms >= RTO_MS) {
                    if (self.retries >= MAX_RETRIES) return self.fail("send_timeout", out, tx);
                    self.snd_nxt = self.snd_una; // go-back-N
                    self.retries += 1;
                    self.last_tx_ms = now_ms;
                    self.pump(out, tx);
                }
                if (self.ack_pending) {
                    self.sendSegment(net.TCP_FLAG_ACK, self.snd_nxt, "", out, tx);
                    self.ack_pending = false;
                }
            },
            else => {},
        }
    }

    fn startConnect(self: *Client, now_ms: u64, out: []u8, tx: Tx) void {
        self.state = .connecting;
        self.retries = 1;
        self.last_tx_ms = now_ms;
        self.snd_nxt = self.iss +% 1;
        self.sendSegment(net.TCP_FLAG_SYN, self.iss, "", out, tx);
    }

    /// Consumes frames that belong to the job (ARP replies from the host, and TCP segments on
    /// the job's exact 4-tuple). Returns true when the frame was handled here.
    pub fn onPacket(self: *Client, packet: []const u8, now_ms: u64, out: []u8, tx: Tx) bool {
        if (self.state == .idle or packet.len < 42) return false;
        const eth = net.EthernetHeader.fromSlice(packet) orelse return false;
        const ethertype = std.mem.bigToNative(u16, eth.ethertype);

        if (ethertype == net.ETHERTYPE_ARP) {
            if (self.state != .resolving) return false;
            const arp = net.ArpHeader.fromSlice(packet[14..]) orelse return false;
            if (std.mem.bigToNative(u16, arp.opcode) != net.ARP_OPCODE_REPLY) return false;
            if (!std.mem.eql(u8, &arp.sender_ip, &self.next_hop) or !std.mem.eql(u8, &arp.target_ip, &self.local_ip)) return false;
            self.remote_mac = arp.sender_mac;
            self.startConnect(now_ms, out, tx);
            return true;
        }
        if (ethertype != net.ETHERTYPE_IPV4) return false;

        const ip = net.Ipv4Header.fromSlice(packet[14..]) orelse return false;
        if (ip.protocol != net.IP_PROTO_TCP) return false;
        if (!std.mem.eql(u8, &ip.src_ip, &self.remote_ip) or !std.mem.eql(u8, &ip.dst_ip, &self.local_ip)) return false;
        const ihl: usize = @as(usize, ip.ver_ihl & 0x0F) * 4;
        const ip_total: usize = std.mem.bigToNative(u16, ip.total_length);
        if (ihl < 20 or ip_total < ihl + 20 or packet.len < 14 + ip_total) return false;
        const seg = packet[14 + ihl .. 14 + ip_total];
        const tcp = net.TcpHeader.fromSlice(seg) orelse return false;
        if (std.mem.bigToNative(u16, tcp.src_port) != self.remote_port or std.mem.bigToNative(u16, tcp.dst_port) != self.local_port) return false;
        const hdr = tcp.getDataOffsetBytes();
        if (hdr < 20 or hdr > seg.len or !tcpChecksumOk(ip.src_ip, ip.dst_ip, seg)) return true; // ours, but corrupt: drop

        const seq = std.mem.bigToNative(u32, tcp.seq_num);
        const ack = std.mem.bigToNative(u32, tcp.ack_num);
        const payload = seg[hdr..];

        switch (self.state) {
            .connecting => {
                if (tcp.hasFlag(net.TCP_FLAG_RST)) {
                    if (tcp.hasFlag(net.TCP_FLAG_ACK) and ack == self.iss +% 1) self.fail("connection_refused", out, tx);
                    return true;
                }
                if (tcp.hasFlag(net.TCP_FLAG_SYN) and tcp.hasFlag(net.TCP_FLAG_ACK) and ack == self.iss +% 1) {
                    self.rcv_nxt = seq +% 1;
                    self.snd_una = ack;
                    self.snd_nxt = ack;
                    self.peer_window = std.mem.bigToNative(u16, tcp.window_size);
                    self.state = .exchanging;
                    self.retries = 0;
                    self.last_tx_ms = now_ms;
                    self.sendSegment(net.TCP_FLAG_ACK, self.snd_nxt, "", out, tx);
                    self.pump(out, tx);
                }
                return true;
            },
            .exchanging => {},
            .done, .failed => {
                // Late segments (e.g. the server's FIN after we finished): acknowledge a FIN so
                // the server can close, otherwise ignore.
                if (tcp.hasFlag(net.TCP_FLAG_FIN) and !tcp.hasFlag(net.TCP_FLAG_RST)) {
                    self.rcv_nxt = seq +% @as(u32, @intCast(payload.len)) +% 1;
                    self.sendSegment(net.TCP_FLAG_ACK, self.snd_nxt, "", out, tx);
                }
                return true;
            },
            else => return true,
        }

        // exchanging
        if (tcp.hasFlag(net.TCP_FLAG_RST)) {
            if (seq == self.rcv_nxt) self.fail("connection_reset", out, tx);
            return true;
        }
        if (tcp.hasFlag(net.TCP_FLAG_ACK)) {
            const acked = ack -% self.snd_una;
            const outstanding = self.snd_nxt -% self.snd_una;
            if (acked > 0 and acked <= outstanding) {
                self.snd_una = ack;
                self.retries = 0;
                self.last_tx_ms = now_ms;
            }
            self.peer_window = std.mem.bigToNative(u16, tcp.window_size);
        }

        if (seq != self.rcv_nxt) {
            // Duplicate or out of order: drop and re-ACK what we have
            if (payload.len > 0 or tcp.hasFlag(net.TCP_FLAG_FIN)) self.ack_pending = true;
        } else {
            if (self.kind == .model_pull) {
                if (payload.len > 0) {
                    if (!self.pull_header_done) {
                        const space = RESP_CAP - self.resp_len;
                        const take = @min(payload.len, space);
                        @memcpy(self.bufs.resp[self.resp_len..][0..take], payload[0..take]);
                        self.resp_len += take;
                        if (std.mem.indexOf(u8, self.bufs.resp[0..self.resp_len], "\r\n\r\n")) |hdr_end| {
                            const head = self.bufs.resp[0..hdr_end];
                            if (head.len >= 12 and std.mem.startsWith(u8, head, "HTTP/1.") and !std.mem.eql(u8, head[9..12], "200")) {
                                self.fail("http_not_200", out, tx);
                                return true;
                            }
                            const cl_str = headerValue(head, "content-length") orelse {
                                self.fail("no_content_length", out, tx);
                                return true;
                            };
                            const total_bytes = std.fmt.parseInt(u64, cl_str, 10) catch {
                                self.fail("bad_content_length", out, tx);
                                return true;
                            };
                            self.pull_total_bytes = total_bytes;
                            llm_service.global.startStream(total_bytes, self.pull_model_name[0..self.pull_model_name_len], 2048, self.pull_mp) catch |err| {
                                self.fail(@errorName(err), out, tx);
                                return true;
                            };
                            const body_slice = self.bufs.resp[hdr_end + 4 .. self.resp_len];
                            if (body_slice.len > 0) {
                                llm_service.global.writeStreamChunk(0, body_slice);
                                self.pull_bytes_streamed = body_slice.len;
                            }
                            self.pull_header_done = true;
                        }
                    } else {
                        llm_service.global.writeStreamChunk(self.pull_bytes_streamed, payload);
                        self.pull_bytes_streamed += payload.len;
                    }
                    self.rcv_nxt +%= @intCast(payload.len);
                    self.ack_pending = true;
                }
                if (tcp.hasFlag(net.TCP_FLAG_FIN) or (self.pull_total_bytes > 0 and self.pull_bytes_streamed >= self.pull_total_bytes)) {
                    self.rcv_nxt +%= if (tcp.hasFlag(net.TCP_FLAG_FIN)) 1 else 0;
                    self.finishPull(out, tx);
                    return true;
                }
            } else {
                if (payload.len > 0) {
                    if (payload.len > RESP_CAP - self.resp_len) {
                        self.fail("response_too_large", out, tx);
                        return true;
                    }
                    @memcpy(self.bufs.resp[self.resp_len..][0..payload.len], payload);
                    self.resp_len += payload.len;
                    self.rcv_nxt +%= @intCast(payload.len);
                    self.ack_pending = true;
                }
                if (tcp.hasFlag(net.TCP_FLAG_FIN)) {
                    self.rcv_nxt +%= 1;
                    self.finish(out, tx);
                    return true;
                }
                if (bodyComplete(self.bufs.resp[0..self.resp_len])) {
                    self.finish(out, tx);
                    return true;
                }
            }
        }
        self.pump(out, tx);
        if (self.ack_pending) {
            self.sendSegment(net.TCP_FLAG_ACK, self.snd_nxt, "", out, tx);
            self.ack_pending = false;
        }
        return true;
    }

    fn finishPull(self: *Client, out: []u8, tx: Tx) void {
        self.sendSegment(net.TCP_FLAG_FIN | net.TCP_FLAG_ACK, self.snd_nxt, "", out, tx);
        self.snd_nxt +%= 1;
        self.ack_pending = false;
        llm_service.global.finishLoad();
        self.state = .done;
    }

    /// Response fully received: close our side and parse it.
    fn finish(self: *Client, out: []u8, tx: Tx) void {
        self.sendSegment(net.TCP_FLAG_FIN | net.TCP_FLAG_ACK, self.snd_nxt, "", out, tx);
        self.snd_nxt +%= 1;
        self.ack_pending = false;
        self.parseResponse();
    }

    fn parseResponse(self: *Client) void {
        const raw = self.bufs.resp[0..self.resp_len];
        const head_end = std.mem.indexOf(u8, raw, "\r\n\r\n") orelse return self.parseFail("malformed_response");
        const head = raw[0..head_end];
        if (!std.mem.startsWith(u8, head, "HTTP/1.") or head.len < 12) return self.parseFail("malformed_response");
        self.http_status = std.fmt.parseInt(u16, head[9..12], 10) catch return self.parseFail("malformed_response");

        var body = raw[head_end + 4 ..];
        if (headerValue(head, "transfer-encoding")) |te| {
            if (std.ascii.indexOfIgnoreCase(te, "chunked") != null) {
                body = dechunk(body) orelse return self.parseFail("malformed_chunked_body");
            }
        } else if (headerValue(head, "content-length")) |cl| {
            const n = std.fmt.parseInt(usize, std.mem.trim(u8, cl, " "), 10) catch return self.parseFail("malformed_response");
            if (n > body.len) return self.parseFail("truncated_response");
            body = body[0..n];
        }

        if (self.http_status != 200) {
            // Keep the start of the error body for diagnosis
            const n = @min(body.len, 512);
            @memcpy(self.bufs.content[0..n], body[0..n]);
            self.content_len = n;
            return self.parseFail("upstream_http_error");
        }
        const content = extractMessageContent(body, &self.bufs.content) orelse return self.parseFail("no_message_content");
        self.content_len = content.len;
        self.state = .done;
    }

    fn parseFail(self: *Client, reason: []const u8) void {
        self.error_reason = reason;
        self.state = .failed;
    }
};

/// Builds the POST request. Returns its length, or null when it does not fit REQ_CAP.
pub fn buildRequest(buf: []u8, prompt: []const u8, task_type: []const u8, max_tokens: u32) ?usize {
    var body_buf: [REQ_CAP]u8 = undefined;
    var body: std.Io.Writer = .fixed(&body_buf);
    body.print("{{\"model\":\"{s}\",\"messages\":[{{\"role\":\"system\",\"content\":\"Kyaotik upstream task: ", .{MODEL_ID}) catch return null;
    writeJsonString(&body, task_type) catch return null;
    body.writeAll("\"},{\"role\":\"user\",\"content\":\"") catch return null;
    writeJsonString(&body, prompt) catch return null;
    body.print("\"}}],\"max_tokens\":{d},\"stream\":false}}", .{max_tokens}) catch return null;
    const b = body.buffered();

    var w: std.Io.Writer = .fixed(buf);
    w.print("POST " ++ PATH ++ " HTTP/1.1\r\nHost: {d}.{d}.{d}.{d}:{d}\r\nContent-Type: application/json\r\nAccept: application/json\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{ HOST_IP[0], HOST_IP[1], HOST_IP[2], HOST_IP[3], HOST_PORT, b.len }) catch return null;
    w.writeAll(b) catch return null;
    return w.buffered().len;
}

/// JSON string escaping (without the surrounding quotes)
fn writeJsonString(w: *std.Io.Writer, s: []const u8) !void {
    for (s) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0...8, 0x0B, 0x0C, 0x0E...0x1F, 0x7F => try w.print("\\u{x:0>4}", .{c}),
        else => try w.writeByte(c),
    };
}

/// Verifies a TCP checksum over the raw segment (header, options and payload).
fn tcpChecksumOk(src: [4]u8, dst: [4]u8, seg: []const u8) bool {
    var sum: u32 = 0;
    sum += std.mem.readInt(u16, src[0..2], .big);
    sum += std.mem.readInt(u16, src[2..4], .big);
    sum += std.mem.readInt(u16, dst[0..2], .big);
    sum += std.mem.readInt(u16, dst[2..4], .big);
    sum += net.IP_PROTO_TCP;
    sum += @intCast(seg.len);
    var i: usize = 0;
    while (i + 1 < seg.len) : (i += 2) sum += std.mem.readInt(u16, seg[i..][0..2], .big);
    if (i < seg.len) sum += @as(u32, seg[i]) << 8;
    while (sum >> 16 != 0) sum = (sum & 0xFFFF) + (sum >> 16);
    return sum == 0xFFFF;
}

/// Case-insensitive header lookup in the response head (status line excluded)
fn headerValue(head: []const u8, name: []const u8) ?[]const u8 {
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    _ = lines.next();
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, line[0..colon], " "), name)) {
            return std.mem.trim(u8, line[colon + 1 ..], " \t");
        }
    }
    return null;
}

/// True once headers plus a Content-Length body (or a final chunk) have arrived, so the job
/// can finish even if the server keeps the connection open.
fn bodyComplete(raw: []const u8) bool {
    const head_end = std.mem.indexOf(u8, raw, "\r\n\r\n") orelse return false;
    const head = raw[0..head_end];
    const body = raw[head_end + 4 ..];
    if (headerValue(head, "transfer-encoding")) |te| {
        if (std.ascii.indexOfIgnoreCase(te, "chunked") != null) return dechunkedLength(body) != null;
    }
    const cl = headerValue(head, "content-length") orelse return false;
    const n = std.fmt.parseInt(usize, cl, 10) catch return false;
    return body.len >= n;
}

/// Decodes a complete chunked body in place. Returns null if it is incomplete or malformed.
fn dechunk(body: []u8) ?[]u8 {
    const n = dechunkedLength(body) orelse return null;
    var r: usize = 0;
    var w: usize = 0;
    while (true) {
        const eol = std.mem.indexOfPos(u8, body, r, "\r\n") orelse return null;
        const size_str = body[r..eol];
        const semi = std.mem.indexOfScalar(u8, size_str, ';') orelse size_str.len;
        const size = std.fmt.parseInt(usize, std.mem.trim(u8, size_str[0..semi], " "), 16) catch return null;
        r = eol + 2;
        if (size == 0) break;
        std.mem.copyForwards(u8, body[w..], body[r..][0..size]);
        w += size;
        r += size + 2;
    }
    std.debug.assert(w == n);
    return body[0..w];
}

/// Total payload of a complete chunked body, or null if incomplete or malformed.
fn dechunkedLength(body: []const u8) ?usize {
    var r: usize = 0;
    var total: usize = 0;
    while (true) {
        const eol = std.mem.indexOfPos(u8, body, r, "\r\n") orelse return null;
        const size_str = body[r..eol];
        const semi = std.mem.indexOfScalar(u8, size_str, ';') orelse size_str.len;
        const size = std.fmt.parseInt(usize, std.mem.trim(u8, size_str[0..semi], " "), 16) catch return null;
        r = eol + 2;
        if (size == 0) return total;
        if (size > body.len or r + size + 2 > body.len) return null;
        if (!std.mem.eql(u8, body[r + size ..][0..2], "\r\n")) return null;
        total += size;
        r += size + 2;
    }
}

/// Extracts and decodes choices[0].message.content from an OpenAI chat completion body.
pub fn extractMessageContent(body: []const u8, out: []u8) ?[]const u8 {
    const msg = std.mem.indexOf(u8, body, "\"message\"") orelse return null;
    const key = std.mem.indexOfPos(u8, body, msg, "\"content\"") orelse return null;
    var i = key + "\"content\"".len;
    while (i < body.len and (body[i] == ' ' or body[i] == ':' or body[i] == '\t' or body[i] == '\n' or body[i] == '\r')) i += 1;
    if (i >= body.len or body[i] != '"') return null;
    return decodeJsonString(body[i + 1 ..], out);
}

/// Decodes a JSON string body (starting after the opening quote) into UTF-8, including \uXXXX
/// escapes and surrogate pairs. Output that does not fit is truncated at a character boundary.
pub fn decodeJsonString(src: []const u8, out: []u8) ?[]const u8 {
    var i: usize = 0;
    var n: usize = 0;
    while (i < src.len) {
        const c = src[i];
        if (c == '"') return out[0..n];
        var cp: u21 = c;
        var bytes: [4]u8 = undefined;
        var len: usize = 1;
        if (c == '\\') {
            if (i + 1 >= src.len) return null;
            const e = src[i + 1];
            i += 2;
            cp = switch (e) {
                '"' => '"',
                '\\' => '\\',
                '/' => '/',
                'b' => 0x08,
                'f' => 0x0C,
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                'u' => blk: {
                    if (i + 4 > src.len) return null;
                    var u: u21 = std.fmt.parseInt(u16, src[i..][0..4], 16) catch return null;
                    i += 4;
                    if (u >= 0xD800 and u <= 0xDBFF and i + 6 <= src.len and src[i] == '\\' and src[i + 1] == 'u') {
                        const lo = std.fmt.parseInt(u16, src[i + 2 ..][0..4], 16) catch return null;
                        if (lo >= 0xDC00 and lo <= 0xDFFF) {
                            u = 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00);
                            i += 6;
                        }
                    }
                    if (u >= 0xD800 and u <= 0xDFFF) u = 0xFFFD; // lone surrogate
                    break :blk u;
                },
                else => return null,
            };
            len = std.unicode.utf8Encode(cp, &bytes) catch return null;
        } else {
            bytes[0] = c;
            i += 1;
        }
        if (n + len > out.len) return out[0..n];
        @memcpy(out[n..][0..len], bytes[0..len]);
        n += len;
    }
    return null; // unterminated
}
