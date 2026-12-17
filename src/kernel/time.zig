const std = @import("std");
const cpuid = @import("cpuid.zig");
const builtin = @import("builtin");

// ============================================================================
// KYAOTIK REAL WALL-CLOCK TIME & RFC 5905 NTP CLIENT
// Ring 0 CMOS RTC Hardware Access (Ports 0x70/0x71) and Network Time Sync
// ============================================================================

pub const CMOS_ADDR_PORT: u16 = 0x70;
pub const CMOS_DATA_PORT: u16 = 0x71;

pub const NTP_PORT: u16 = 123;
pub const NTP_PACKET_LEN: usize = 48;
pub const NTP_EPOCH_DELTA: u64 = 2208988800; // Seconds between Jan 1 1900 and Jan 1 1970

pub const DateTime = struct {
    year: u16,
    month: u8,
    day: u8,
    hour: u8,
    minute: u8,
    second: u8,

    pub fn toUnixTimestamp(self: DateTime) u64 {
        const y = @as(i64, self.year);
        const m = @as(i64, self.month);
        const d = @as(i64, self.day);

        // Days before month in non-leap year
        const days_before_month = [_]i64{ 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 };

        var total_days: i64 = (y - 1970) * 365;

        // Leap years since 1970
        var leap_years: i64 = 0;
        var cur_y: i64 = 1970;
        while (cur_y < y) : (cur_y += 1) {
            if ((@mod(cur_y, 4) == 0 and @mod(cur_y, 100) != 0) or (@mod(cur_y, 400) == 0)) {
                leap_years += 1;
            }
        }
        total_days += leap_years;

        // Add days in current year
        if (m >= 1 and m <= 12) {
            total_days += days_before_month[@as(usize, @intCast(m - 1))];
            if (m > 2 and ((@mod(y, 4) == 0 and @mod(y, 100) != 0) or (@mod(y, 400) == 0))) {
                total_days += 1;
            }
        }
        total_days += (d - 1);

        const total_seconds = total_days * 86400 +
            @as(i64, self.hour) * 3600 +
            @as(i64, self.minute) * 60 +
            @as(i64, self.second);

        return if (total_seconds > 0) @as(u64, @intCast(total_seconds)) else 0;
    }

    pub fn formatIso8601(self: DateTime, out_buf: []u8) []const u8 {
        return std.fmt.bufPrint(out_buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
            self.year, self.month, self.day, self.hour, self.minute, self.second,
        }) catch "1970-01-01T00:00:00Z";
    }
};

pub const TimeSource = enum {
    uninitialized,
    cmos_rtc,
    ntp_network,
};

pub const SystemClock = struct {
    boot_unix_sec: u64 = 0,
    boot_rdtsc: u64 = 0,
    /// Sub-second part of the anchor (NTP only; the RTC has 1 s resolution).
    boot_frac_ns: u32 = 0,
    current_unix_sec: u64 = 0,
    last_source: TimeSource = .uninitialized,
    ntp_sync_count: u64 = 0,
    ntp_failures: u64 = 0,
    ntp_diag: [128]u8 = [_]u8{0} ** 128,
    ntp_diag_len: usize = 0,

    pub fn setDiag(self: *SystemClock, msg: []const u8) void {
        const n = @min(msg.len, self.ntp_diag.len);
        @memcpy(self.ntp_diag[0..n], msg[0..n]);
        self.ntp_diag_len = n;
    }

    pub fn getDiag(self: *const SystemClock) []const u8 {
        return self.ntp_diag[0..self.ntp_diag_len];
    }

    pub fn getUnixTimestamp(self: *const SystemClock) u64 {
        if (self.boot_unix_sec == 0) return 0;
        const elapsed_cycles = cpuid.CpuFeatures.rdtsc() -% self.boot_rdtsc;
        return self.boot_unix_sec + elapsed_cycles / tscHzOrNominal();
    }

    /// Wall-clock time in nanoseconds (RTC/NTP anchor + measured TSC elapsed). 0 if unset.
    pub fn getUnixTimeNs(self: *const SystemClock) i128 {
        if (self.boot_unix_sec == 0) return 0;
        const elapsed_cycles = cpuid.CpuFeatures.rdtsc() -% self.boot_rdtsc;
        const elapsed_ns = @divTrunc(@as(i128, elapsed_cycles) * 1_000_000_000, tscHzOrNominal());
        return @as(i128, self.boot_unix_sec) * 1_000_000_000 + self.boot_frac_ns + elapsed_ns;
    }

    /// Re-anchors the clock to an NTP reply, keeping its sub-second fraction.
    pub fn updateFromNtpTime(self: *SystemClock, t: NtpTime) void {
        self.updateFromNtp(t.unix_sec);
        self.boot_frac_ns = t.frac_ns;
    }

    /// Measured TSC frequency; a fixed 3.2 GHz guess drifted by minutes per hour on
    /// machines with a different TSC rate (2.7 GHz i5-7500T).
    fn tscHzOrNominal() u64 {
        const hz = cpuid.CpuFeatures.tscHz();
        return if (hz > 0) hz else 3_200_000_000;
    }

    pub fn updateFromNtp(self: *SystemClock, ntp_unix_sec: u64) void {
        self.boot_unix_sec = ntp_unix_sec;
        self.boot_rdtsc = cpuid.CpuFeatures.rdtsc();
        self.boot_frac_ns = 0;
        self.current_unix_sec = ntp_unix_sec;
        self.last_source = .ntp_network;
        self.ntp_sync_count += 1;
    }
};

pub var global_clock: SystemClock = .{};

// Port I/O Helpers
fn outb(port: u16, val: u8) void {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        asm volatile ("outb %[val], %[port]"
            :
            : [val] "{al}" (val),
              [port] "{dx}" (port),
        );
    }
}

fn inb(port: u16) u8 {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        return asm volatile ("inb %[port], %[val]"
            : [val] "={al}" (-> u8),
            : [port] "{dx}" (port),
        );
    }
    return 0;
}

fn readCmosRegister(reg: u8) u8 {
    outb(CMOS_ADDR_PORT, reg);
    return inb(CMOS_DATA_PORT);
}

fn isCmosUpdateInProgress() bool {
    outb(CMOS_ADDR_PORT, 0x0A);
    return (inb(CMOS_DATA_PORT) & 0x80) != 0;
}

fn bcdToBinary(val: u8) u8 {
    return (val & 0x0F) + ((val / 16) * 10);
}

/// Reads the real wall-clock date and time from physical CMOS RTC
pub fn readCmosRtc() DateTime {
    // Wait until CMOS update is complete
    var wait_spins: usize = 0;
    while (isCmosUpdateInProgress() and wait_spins < 100000) : (wait_spins += 1) {
        std.atomic.spinLoopHint();
    }

    var sec = readCmosRegister(0x00);
    var min = readCmosRegister(0x02);
    var hour = readCmosRegister(0x04);
    var day = readCmosRegister(0x07);
    var month = readCmosRegister(0x08);
    var year_short = readCmosRegister(0x09);
    var century = readCmosRegister(0x32);

    const reg_b = readCmosRegister(0x0B);
    const is_binary = (reg_b & 0x04) != 0;
    const is_24h = (reg_b & 0x02) != 0;

    if (!is_binary) {
        sec = bcdToBinary(sec);
        min = bcdToBinary(min);
        hour = bcdToBinary(hour & 0x7F);
        day = bcdToBinary(day);
        month = bcdToBinary(month);
        year_short = bcdToBinary(year_short);
        if (century != 0) century = bcdToBinary(century);
    }

    if (!is_24h and (hour & 0x80) != 0) {
        hour = ((hour & 0x7F) + 12) % 24;
    }

    const full_year: u16 = if (century > 0)
        @as(u16, century) * 100 + @as(u16, year_short)
    else
        2000 + @as(u16, year_short);

    return .{
        .year = full_year,
        .month = if (month >= 1 and month <= 12) month else 1,
        .day = if (day >= 1 and day <= 31) day else 1,
        .hour = if (hour < 24) hour else 0,
        .minute = if (min < 60) min else 0,
        .second = if (sec < 60) sec else 0,
    };
}

/// Initializes global system clock from hardware CMOS RTC
pub fn initFromHardwareRtc() DateTime {
    const dt = readCmosRtc();
    const unix = dt.toUnixTimestamp();
    global_clock.boot_unix_sec = unix;
    global_clock.boot_rdtsc = cpuid.CpuFeatures.rdtsc();
    global_clock.boot_frac_ns = 0;
    global_clock.current_unix_sec = unix;
    global_clock.last_source = .cmos_rtc;
    return dt;
}

/// Builds an RFC 5905 NTP Client Request Datagram (48 Bytes, Mode 3, Version 4)
pub fn buildNtpRequest(out_buf: []u8) !usize {
    if (out_buf.len < NTP_PACKET_LEN) return error.BufferTooSmall;
    @memset(out_buf[0..NTP_PACKET_LEN], 0);

    // LI = 0 (no warning), VN = 4 (IPv4/IPv6 NTPv4), Mode = 3 (Client)
    // 00 100 011 = 0x23
    out_buf[0] = 0x23;

    // Transmit Timestamp (seconds since 1900)
    const cur_unix = global_clock.getUnixTimestamp();
    const ntp_sec: u32 = @truncate(cur_unix + NTP_EPOCH_DELTA);
    out_buf[40] = @truncate(ntp_sec >> 24);
    out_buf[41] = @truncate(ntp_sec >> 16);
    out_buf[42] = @truncate(ntp_sec >> 8);
    out_buf[43] = @truncate(ntp_sec & 0xFF);

    return NTP_PACKET_LEN;
}

/// Builds an NTP client request whose Transmit Timestamp is the caller's 8 random bytes.
/// A genuine server echoes them back as the Originate Timestamp (RFC 5905 §8), which lets
/// parseNtpReply reject blind spoofed replies.
pub fn buildNtpRequestWithOrigin(out_buf: []u8, origin: [8]u8) !usize {
    if (out_buf.len < NTP_PACKET_LEN) return error.BufferTooSmall;
    @memset(out_buf[0..NTP_PACKET_LEN], 0);
    out_buf[0] = 0x23; // LI = 0, VN = 4, Mode = 3 (client)
    @memcpy(out_buf[40..48], &origin);
    return NTP_PACKET_LEN;
}

pub const NtpTime = struct {
    unix_sec: u64,
    frac_ns: u32,
};

/// Validates an NTP server reply to a buildNtpRequestWithOrigin request and returns the
/// server's Transmit Timestamp. Rejects: wrong mode, kiss-of-death (stratum 0) or invalid
/// stratum, unsynchronised leap indicator, and an Originate Timestamp that is not ours.
pub fn parseNtpReply(resp: []const u8, origin: [8]u8) ?NtpTime {
    if (resp.len < NTP_PACKET_LEN) return null;
    const leap = resp[0] >> 6;
    const mode = resp[0] & 0x07;
    const stratum = resp[1];
    if (mode != 4 or leap == 3 or stratum == 0 or stratum > 15) return null;
    if (!std.mem.eql(u8, resp[24..32], &origin)) return null;

    const ntp_seconds = std.mem.readInt(u32, resp[40..44], .big);
    if (ntp_seconds <= NTP_EPOCH_DELTA) return null;
    const frac = std.mem.readInt(u32, resp[44..48], .big);
    return .{
        .unix_sec = ntp_seconds - NTP_EPOCH_DELTA,
        .frac_ns = @intCast((@as(u64, frac) * 1_000_000_000) >> 32),
    };
}

/// Periodic NTP resync state (BRIEF_ntp.md): the serving loop re-syncs the wall clock
/// every 6 h using the same two servers in the same order as the boot sync. Requests are
/// fire-and-forget: the reply is validated in the inbound UDP path, and a missing or
/// invalid reply moves to the next server on the next timer tick. All decision logic is
/// pure (driven by an explicit now_ms) so tests do not need a clock.
pub const NtpResync = struct {
    /// Full resync interval: 6 hours.
    pub const INTERVAL_MS: u64 = 6 * 60 * 60 * 1000;
    /// How long a sent request may wait for its reply before counting a failure.
    pub const REPLY_TIMEOUT_MS: u64 = 5000;
    /// Delay before the next attempt once a next-hop MAC must be ARP'd first.
    pub const ARP_RETRY_MS: u64 = 250;
    /// Delay before trying the next server after a missing or invalid reply.
    pub const RETRY_DELAY_MS: u64 = 2000;

    /// Monotonic ms of the next due resync attempt (first due one interval after boot).
    next_due_ms: u64 = INTERVAL_MS,
    /// Server index for the next attempt; the caller maps it over its server list.
    server_index: u8 = 0,
    /// Non-zero while a request is outstanding: the reply must match this origin
    /// (echoed in Originate Timestamp) and this destination UDP port.
    src_port: u16 = 0,
    origin: [8]u8 = [_]u8{0} ** 8,
    /// The server the outstanding request went to; a reply from any other source is ignored.
    server_ip: [4]u8 = [_]u8{0} ** 4,
    request_sent_ms: u64 = 0,

    /// True when a resync attempt is due: the interval elapsed and no request is outstanding.
    pub fn due(self: *const NtpResync, now_ms: u64) bool {
        return self.src_port == 0 and now_ms >= self.next_due_ms;
    }

    /// True when an outstanding request has waited past REPLY_TIMEOUT_MS. The caller
    /// then counts one failure and moves to the next server on the next tick.
    pub fn replyTimedOut(self: *const NtpResync, now_ms: u64) bool {
        return self.src_port != 0 and (now_ms -% self.request_sent_ms) >= REPLY_TIMEOUT_MS;
    }

    /// Records a just-sent request so only its reply is accepted.
    pub fn markRequest(self: *NtpResync, origin: [8]u8, src_port: u16, server_ip: [4]u8, now_ms: u64) void {
        self.origin = origin;
        self.server_ip = server_ip;
        self.src_port = src_port;
        self.request_sent_ms = now_ms;
    }

    /// One missing or invalid reply: count it and try the next server on the next tick.
    pub fn failAttempt(self: *NtpResync, now_ms: u64) void {
        self.src_port = 0;
        self.server_index +%= 1;
        self.next_due_ms = now_ms + RETRY_DELAY_MS;
    }

    /// Retries the same server shortly (e.g. while waiting for ARP to resolve).
    pub fn retrySoon(self: *NtpResync, now_ms: u64) void {
        self.next_due_ms = now_ms + ARP_RETRY_MS;
    }

    /// A successful resync: wait a full interval and restart from the first server.
    pub fn scheduleNext(self: *NtpResync, now_ms: u64) void {
        self.src_port = 0;
        self.server_index = 0;
        self.next_due_ms = now_ms + INTERVAL_MS;
    }

    /// Handles a UDP packet claimed to be an NTP reply. Returns true only when the
    /// packet belongs to the outstanding request (ports match); then a valid reply
    /// re-anchors the clock (bumping ntp_sync_count), and anything else leaves the
    /// clock untouched, counts ntp_failures, and defers to the next server.
    pub fn handleReply(self: *NtpResync, clock: *SystemClock, resp: []const u8, src_ip: [4]u8, src_port: u16, dst_port: u16, now_ms: u64) bool {
        if (self.src_port == 0 or dst_port != self.src_port or src_port != NTP_PORT) return false;
        if (!std.mem.eql(u8, &src_ip, &self.server_ip)) return false;
        if (parseNtpReply(resp, self.origin)) |t| {
            clock.updateFromNtpTime(t);
            clock.setDiag("NTP resync");
            self.scheduleNext(now_ms);
            return true;
        }
        clock.setDiag("NTP resync: invalid reply");
        clock.ntp_failures += 1;
        self.failAttempt(now_ms);
        return true;
    }
};

pub var global_ntp_resync: NtpResync = .{};

/// Parses an RFC 5905 NTP Server Response and extracts Unix UTC Timestamp
pub fn parseNtpResponse(resp: []const u8) ?u64 {
    if (resp.len < NTP_PACKET_LEN) {
        global_clock.ntp_failures += 1;
        return null;
    }

    // Check Mode in byte 0: Mode 4 = Server, Mode 5 = Broadcast
    const mode = resp[0] & 0x07;
    if (mode != 4 and mode != 5) {
        global_clock.ntp_failures += 1;
        return null;
    }

    // Transmit Timestamp is at offset 40..43 (seconds)
    const s0 = @as(u32, resp[40]) << 24;
    const s1 = @as(u32, resp[41]) << 16;
    const s2 = @as(u32, resp[42]) << 8;
    const s3 = @as(u32, resp[43]);
    const ntp_seconds = s0 | s1 | s2 | s3;

    if (ntp_seconds <= NTP_EPOCH_DELTA) {
        global_clock.ntp_failures += 1;
        return null;
    }

    const unix_sec: u64 = ntp_seconds - NTP_EPOCH_DELTA;
    global_clock.updateFromNtp(unix_sec);
    return unix_sec;
}
