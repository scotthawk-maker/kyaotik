const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const cpuid = @import("cpuid.zig");

// ============================================================================
// KYAOTIK IN-KERNEL BARE-METAL SECURITY & FRINGE DEFENSE SHIELD
// Ring 0 Egress Quarantine (DLP), Ed25519 Code Signing, and Chaotic Jitter
// ============================================================================

pub const DlpVerdict = enum {
    allowed,
    blocked_private_key_pattern,
    blocked_keystore_leak,
    blocked_ghost_vault_token,
};

pub const DlpCheckResult = struct {
    verdict: DlpVerdict,
    risk_score: u8,
    details: []const u8,
};

pub const SecurityMetrics = struct {
    total_dlp_inspected: u64 = 0,
    total_dlp_blocked: u64 = 0,
    total_signatures_verified: u64 = 0,
    total_signatures_failed: u64 = 0,
    total_rebinding_blocked: u64 = 0,
    total_jitter_cycles: u64 = 0,
    total_laya_inspected: u64 = 0,
    total_laya_blocked: u64 = 0,
};

pub var global_security_metrics: SecurityMetrics = .{};

fn has64ConsecutiveHex(text: []const u8) bool {
    if (text.len < 64) return false;
    var consecutive: usize = 0;
    for (text) |ch| {
        const is_hex = (ch >= '0' and ch <= '9') or (ch >= 'a' and ch <= 'f') or (ch >= 'A' and ch <= 'F');
        if (is_hex) {
            consecutive += 1;
            if (consecutive >= 64) return true;
        } else {
            consecutive = 0;
        }
    }
    return false;
}

fn containsCaseInsensitive(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0 or haystack.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        var match = true;
        for (needle, 0..) |n_ch, j| {
            if (std.ascii.toLower(haystack[i + j]) != std.ascii.toLower(n_ch)) {
                match = false;
                break;
            }
        }
        if (match) return true;
    }
    return false;
}

/// Strict dotted-quad parser: exactly four decimal octets, nothing else.
pub fn parseIpv4String(s: []const u8) ?[4]u8 {
    var octets: [4]u8 = [_]u8{0} ** 4;
    var octet_idx: usize = 0;
    var current_val: u32 = 0;
    var digits_in_octet: usize = 0;

    for (s) |c| {
        if (c >= '0' and c <= '9') {
            current_val = current_val * 10 + (c - '0');
            if (current_val > 255) return null;
            digits_in_octet += 1;
        } else if (c == '.') {
            if (digits_in_octet == 0 or octet_idx >= 3) return null;
            octets[octet_idx] = @intCast(current_val);
            octet_idx += 1;
            current_val = 0;
            digits_in_octet = 0;
        } else {
            return null;
        }
    }
    if (digits_in_octet == 0 or octet_idx != 3) return null;
    octets[3] = @intCast(current_val);
    return octets;
}

/// Block explorers whose tx-hash lookups may carry one 64-hex run in the URL.
/// Matches the host exactly or as a subdomain (e.g. api.etherscan.io).
const KNOWN_EXPLORER_HOSTS = [_][]const u8{
    "etherscan.io",
    "arbiscan.io",
    "blockstream.info",
    "mempool.space",
};

/// Extracts the connect host exactly as http_client.ParsedUrl.parse does
/// (optional http:// or https:// prefix, authority up to first '/', host up to first ':').
/// Returns null unless the host is a plain DNS name, so any '@', '?', '#', '%' or '\'
/// trickery in the authority fails closed.
fn urlConnectHost(url: []const u8) ?[]const u8 {
    var rest = url;
    if (std.mem.startsWith(u8, url, "https://")) {
        rest = url[8..];
    } else if (std.mem.startsWith(u8, url, "http://")) {
        rest = url[7..];
    }
    const authority = if (std.mem.indexOfScalar(u8, rest, '/')) |i| rest[0..i] else rest;
    const host = if (std.mem.indexOfScalar(u8, authority, ':')) |i| authority[0..i] else authority;
    if (host.len == 0) return null;
    for (host) |ch| {
        const ok = std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '-';
        if (!ok) return null;
    }
    return host;
}

fn isKnownExplorerHost(host: []const u8) bool {
    for (KNOWN_EXPLORER_HOSTS) |domain| {
        if (std.ascii.eqlIgnoreCase(host, domain)) return true;
        if (host.len > domain.len + 1) {
            const suffix_start = host.len - domain.len;
            if (host[suffix_start - 1] == '.' and std.ascii.eqlIgnoreCase(host[suffix_start..], domain)) return true;
        }
    }
    return false;
}

/// True if `prefix` (the URL text before a hex run) ends with a tx-hash marker:
/// "/tx/", "/tx/0x", "txhash=" or "txhash=0x" (case-insensitive).
fn endsWithTxMarker(prefix: []const u8) bool {
    const markers = [_][]const u8{ "/tx/0x", "/tx/", "txhash=0x", "txhash=" };
    for (markers) |m| {
        if (prefix.len >= m.len and std.ascii.eqlIgnoreCase(prefix[prefix.len - m.len ..], m)) return true;
    }
    return false;
}

/// Scans a URL for runs of 64+ hex characters. Fails closed: a run is exempt only when
/// the connect host is a known explorer, the run is exactly 64 chars (one tx hash), and it
/// directly follows a tx-hash marker. At most one run per URL is exempt.
fn urlHasUnexemptedHexRun(url: []const u8) bool {
    const explorer = if (urlConnectHost(url)) |h| isKnownExplorerHost(h) else false;
    var exempted_one = false;
    var i: usize = 0;
    while (i < url.len) {
        if (!std.ascii.isHex(url[i])) {
            i += 1;
            continue;
        }
        const run_start = i;
        while (i < url.len and std.ascii.isHex(url[i])) : (i += 1) {}
        const run_len = i - run_start;
        if (run_len < 64) continue;

        const exempt = explorer and !exempted_one and run_len == 64 and endsWithTxMarker(url[0..run_start]);
        if (!exempt) return true;
        exempted_one = true;
    }
    return false;
}

/// Scans outbound network payloads and URLs for potential private key exfiltration
pub fn checkEgressDataLossPrevention(body: []const u8, url: []const u8) DlpCheckResult {
    global_security_metrics.total_dlp_inspected += 1;

    // Check for explicit sensitive string patterns (case-insensitive across body and url)
    const forbidden_terms = [_][]const u8{
        "private_key",
        "privatekey",
        "private-key",
        "secret_seed",
        "secretkey",
        "ghost_vault",
        "mnemonic",
        "efiruntimeservicesdata",
        "0x7e000000",
    };

    for (forbidden_terms) |term| {
        if (containsCaseInsensitive(body, term) or containsCaseInsensitive(url, term)) {
            global_security_metrics.total_dlp_blocked += 1;
            return .{
                .verdict = .blocked_keystore_leak,
                .risk_score = 95,
                .details = "Outbound transmission blocked: Contains protected keystore or ghost vault descriptor",
            };
        }
    }

    // Check for 64-character raw hex strings in body or URL (raw 256-bit private key pattern).
    // The URL scan exempts at most one tx-hash run, and only on a known explorer host.
    if (has64ConsecutiveHex(body) or urlHasUnexemptedHexRun(url)) {
        global_security_metrics.total_dlp_blocked += 1;
        return .{
            .verdict = .blocked_private_key_pattern,
            .risk_score = 99,
            .details = "Outbound transmission blocked: Detected 256-bit unencrypted hex private key pattern",
        };
    }

    return .{
        .verdict = .allowed,
        .risk_score = 0,
        .details = "Payload cleared DLP egress inspection",
    };
}

/// Runtime egress policy normally loaded from /kos/config/egress. Deny wins over
/// allow. Host match is exact. A malformed, incomplete, or unknown-key policy
/// fails closed and the caller keeps the compiled defaults.
pub const EgressPolicy = struct {
    pub const max_hosts: usize = 16;
    pub const max_host_len: usize = 128;

    pub const Entry = struct {
        len: usize = 0,
        bytes: [max_host_len]u8 = [_]u8{0} ** max_host_len,
    };

    pub const HostList = struct {
        count: usize = 0,
        entries: [max_hosts]Entry = [_]Entry{.{}} ** max_hosts,

        pub fn host(l: *const HostList, i: usize) []const u8 {
            return l.entries[i].bytes[0..l.entries[i].len];
        }

        pub fn containsHost(l: *const HostList, wanted: []const u8) bool {
            var i: usize = 0;
            while (i < l.count) : (i += 1) {
                if (std.mem.eql(u8, l.host(i), wanted)) return true;
            }
            return false;
        }

        pub fn set(l: *HostList, i: usize, value: []const u8) bool {
            if (value.len == 0 or value.len > max_host_len or i >= max_hosts) return false;
            @memcpy(l.entries[i].bytes[0..value.len], value);
            l.entries[i].len = value.len;
            return true;
        }
    };

    allow: HostList = .{},
    deny: HostList = .{},
    body_cap_bytes: u32 = 16384,
    deadline_ms: u32 = 3000,
    post_allowed: bool = false,
};

pub const PolicyVerdict = struct {
    blocked: bool,
    reason: []const u8,
};

/// Compiled-in policy. Allow holds example.com only, so the default egress
/// surface stays restrictive until the owner writes a wider policy file.
pub fn egressPolicyDefaults() EgressPolicy {
    var p = EgressPolicy{};
    p.allow.count = 1;
    const seed = "example.com";
    for (seed, 0..) |ch, i| p.allow.entries[0].bytes[i] = ch;
    p.allow.entries[0].len = seed.len;
    return p;
}

pub var global_egress_policy: EgressPolicy = egressPolicyDefaults();

/// Restores the compiled-in policy defaults. This is the fail-closed path for
/// a lost, malformed, or unknown policy file.
pub fn resetEgressPolicyDefaults() void {
    global_egress_policy = egressPolicyDefaults();
}

fn egressSkipWs(s: []const u8, pos: *usize) void {
    while (pos.* < s.len and (s[pos.*] == ' ' or s[pos.*] == '\t' or s[pos.*] == '\r' or s[pos.*] == '\n')) pos.* += 1;
}

fn egressParseString(s: []const u8, pos: *usize, out: *EgressPolicy.Entry) bool {
    egressSkipWs(s, pos);
    if (pos.* >= s.len or s[pos.*] != '"') return false;
    pos.* += 1;
    var n: usize = 0;
    while (true) {
        if (pos.* >= s.len) return false;
        const ch = s[pos.*];
        if (ch == '"') break;
        if (ch == '\\' or ch < 0x20 or n >= EgressPolicy.max_host_len) return false;
        out.bytes[n] = ch;
        n += 1;
        pos.* += 1;
    }
    pos.* += 1;
    if (n == 0) return false;
    out.len = n;
    return true;
}

fn egressParseHostList(s: []const u8, pos: *usize, list: *EgressPolicy.HostList) bool {
    egressSkipWs(s, pos);
    if (pos.* >= s.len or s[pos.*] != '[') return false;
    pos.* += 1;
    egressSkipWs(s, pos);
    if (pos.* < s.len and s[pos.*] == ']') {
        pos.* += 1;
        return true;
    }
    while (true) {
        if (list.count >= EgressPolicy.max_hosts) return false;
        var e = EgressPolicy.Entry{};
        if (!egressParseString(s, pos, &e)) return false;
        list.entries[list.count] = e;
        list.count += 1;
        egressSkipWs(s, pos);
        if (pos.* >= s.len) return false;
        if (s[pos.*] == ',') {
            pos.* += 1;
            continue;
        }
        break;
    }
    egressSkipWs(s, pos);
    if (pos.* >= s.len or s[pos.*] != ']') return false;
    pos.* += 1;
    return true;
}

fn egressParseUint(s: []const u8, pos: *usize, out: *u32) bool {
    egressSkipWs(s, pos);
    if (pos.* >= s.len) return false;
    const c0 = s[pos.*];
    if (c0 < '1' or c0 > '9') return false;
    var v: u64 = 0;
    while (pos.* < s.len and s[pos.*] >= '0' and s[pos.*] <= '9') {
        v = v * 10 + (s[pos.*] - '0');
        if (v > 4_000_000_000) return false;
        pos.* += 1;
    }
    out.* = @intCast(v);
    return true;
}

/// Strict parser for /kos/config/egress content. All five keys are required;
/// any unknown key, duplicate key, bad value, empty string entry, or trailing
/// content makes the whole policy null so the caller keeps the defaults.
pub fn parseEgressPolicy(content: []const u8) ?EgressPolicy {
    const s = std.mem.trim(u8, content, " \t\r\n");
    if (s.len == 0) return null;
    var p = EgressPolicy{};
    var seen_allow = false;
    var seen_deny = false;
    var seen_cap = false;
    var seen_deadline = false;
    var seen_post = false;
    var pos: usize = 0;
    egressSkipWs(s, &pos);
    if (pos >= s.len or s[pos] != '{') return null;
    pos += 1;
    skip_done: {
        while (true) {
            egressSkipWs(s, &pos);
            if (pos >= s.len or s[pos] != '"') return null;
            const kend = std.mem.indexOfScalarPos(u8, s, pos + 1, '"') orelse return null;
            const key = s[pos + 1 .. kend];
            pos = kend + 1;
            egressSkipWs(s, &pos);
            if (pos >= s.len or s[pos] != ':') return null;
            pos += 1;
            egressSkipWs(s, &pos);
            if (std.mem.eql(u8, key, "allow")) {
                if (seen_allow) return null;
                seen_allow = true;
                if (!egressParseHostList(s, &pos, &p.allow)) return null;
            } else if (std.mem.eql(u8, key, "deny")) {
                if (seen_deny) return null;
                seen_deny = true;
                if (!egressParseHostList(s, &pos, &p.deny)) return null;
            } else if (std.mem.eql(u8, key, "body_cap_bytes")) {
                if (seen_cap) return null;
                seen_cap = true;
                if (!egressParseUint(s, &pos, &p.body_cap_bytes)) return null;
            } else if (std.mem.eql(u8, key, "deadline_ms")) {
                if (seen_deadline) return null;
                seen_deadline = true;
                if (!egressParseUint(s, &pos, &p.deadline_ms)) return null;
            } else if (std.mem.eql(u8, key, "post_allowed")) {
                if (seen_post) return null;
                seen_post = true;
                if (std.mem.startsWith(u8, s[pos..], "true")) {
                    p.post_allowed = true;
                    pos += 4;
                } else if (std.mem.startsWith(u8, s[pos..], "false")) {
                    p.post_allowed = false;
                    pos += 5;
                } else return null;
            } else return null;
            egressSkipWs(s, &pos);
            if (pos >= s.len) return null;
            if (s[pos] == ',') {
                pos += 1;
                continue;
            }
            if (s[pos] == '}')
                break :skip_done;
            return null;
        }
    }
    pos += 1;
    if (!(seen_allow and seen_deny and seen_cap and seen_deadline and seen_post)) return null;
    egressSkipWs(s, &pos);
    if (pos != s.len) return null;
    return p;
}

/// Owner-host decision for one fetch. The POST switch first, then deny wins,
/// then the allow list. An empty allow list lifts the host restriction.
pub fn checkEgressPolicy(p: *const EgressPolicy, host: []const u8, method: []const u8) PolicyVerdict {
    if (!p.post_allowed and !std.ascii.eqlIgnoreCase(method, "GET")) {
        return .{ .blocked = true, .reason = "post_not_allowed" };
    }
    if (p.deny.containsHost(host)) {
        return .{ .blocked = true, .reason = "host_denied" };
    }
    if (p.allow.count == 0) {
        return .{ .blocked = false, .reason = "allow_empty" };
    }
    if (p.allow.containsHost(host)) {
        return .{ .blocked = false, .reason = "host_allowed" };
    }
    return .{ .blocked = true, .reason = "host_not_in_allow" };
}

/// Verifies Ed25519 signature of downloaded bytecode or update payloads
pub fn verifyPayloadSignature(
    payload: []const u8,
    signature_bytes: *const [64]u8,
    public_key_bytes: *const [32]u8,
) bool {
    const pk = Ed25519.PublicKey.fromBytes(public_key_bytes.*) catch {
        global_security_metrics.total_signatures_failed += 1;
        return false;
    };
    const sig = Ed25519.Signature.fromBytes(signature_bytes.*);
    sig.verify(payload, pk) catch {
        global_security_metrics.total_signatures_failed += 1;
        return false;
    };
    global_security_metrics.total_signatures_verified += 1;
    return true;
}

/// Verifies hex-encoded Ed25519 signature and public key over payload
pub fn verifyPayloadHex(
    payload: []const u8,
    sig_hex: []const u8,
    pubkey_hex: []const u8,
) bool {
    if (sig_hex.len != 128 or pubkey_hex.len != 64) {
        global_security_metrics.total_signatures_failed += 1;
        return false;
    }
    var sig_bytes: [64]u8 = undefined;
    var pk_bytes: [32]u8 = undefined;

    _ = std.fmt.hexToBytes(&sig_bytes, sig_hex) catch {
        global_security_metrics.total_signatures_failed += 1;
        return false;
    };
    _ = std.fmt.hexToBytes(&pk_bytes, pubkey_hex) catch {
        global_security_metrics.total_signatures_failed += 1;
        return false;
    };

    return verifyPayloadSignature(payload, &sig_bytes, &pk_bytes);
}

/// Anti-DNS Rebinding Guard: blocks public domain names resolving to internal/loopback IPs
pub fn isDnsRebindingAttempt(domain: []const u8, ip: [4]u8) bool {
    // If the domain is an explicit IPv4 address literal that matches the target IP,
    // ONLY exempt homelab cluster fleet IPs (10.10.1.0/24), and only in -Dhomelab builds!
    // All other internal literals (127.0.0.1, 169.254.169.254, 192.168.x.x, 10.x outside .1) are blocked!
    if (parseIpv4String(domain)) |parsed_ip| {
        if (std.mem.eql(u8, &parsed_ip, &ip)) {
            if (@import("build_options").homelab and ip[0] == 10 and ip[1] == 10 and ip[2] == 1) return false;
        }
    }

    // Explicit homelab local hostname allowlist (only if resolving to 10.10.1.0/24)
    const is_explicit_local = std.mem.eql(u8, domain, "dockge-core") or
        std.mem.eql(u8, domain, "ubuntu-ai");

    if (@import("build_options").homelab and is_explicit_local and (ip[0] == 10 and ip[1] == 10 and ip[2] == 1)) return false;

    // Check 0.0.0.0/8 (Local / Current Network)
    if (ip[0] == 0) {
        global_security_metrics.total_rebinding_blocked += 1;
        return true;
    }

    // Check loopback (127.0.0.0/8)
    if (ip[0] == 127) {
        global_security_metrics.total_rebinding_blocked += 1;
        return true;
    }

    // Check Link-Local / Cloud Metadata (169.254.0.0/16, e.g. 169.254.169.254)
    if (ip[0] == 169 and ip[1] == 254) {
        global_security_metrics.total_rebinding_blocked += 1;
        return true;
    }

    // Check Carrier-Grade NAT / Shared Address Space (100.64.0.0/10)
    if (ip[0] == 100 and (ip[1] >= 64 and ip[1] <= 127)) {
        global_security_metrics.total_rebinding_blocked += 1;
        return true;
    }

    // Check RFC 1918 private space: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
    if (ip[0] == 10 or (ip[0] == 192 and ip[1] == 168) or (ip[0] == 172 and ip[1] >= 16 and ip[1] <= 31)) {
        global_security_metrics.total_rebinding_blocked += 1;
        return true;
    }

    // Check Multicast (224.0.0.0/4)
    if (ip[0] >= 224 and ip[0] <= 239) {
        global_security_metrics.total_rebinding_blocked += 1;
        return true;
    }

    // Check Reserved / Broadcast (240.0.0.0/4)
    if (ip[0] >= 240) {
        global_security_metrics.total_rebinding_blocked += 1;
        return true;
    }

    return false;
}

/// Kos's Fringe Breakthrough #2: Injects subtle chaotic jitter based on Clifford Attractor coordinates
pub fn applyChaoticPacketJitter(attr_x: i64, attr_y: i64) u64 {
    const combined: u64 = @as(u64, @bitCast(@as(i64, attr_x ^ attr_y)));
    const jitter_cycles: u64 = 40 + (combined & 0x7F); // 40..167 cycles

    // Subtle CPU pause spin to mask packet transmission timing
    const t0 = cpuid.CpuFeatures.rdtsc();
    while ((cpuid.CpuFeatures.rdtsc() -% t0) < jitter_cycles) {
        std.atomic.spinLoopHint();
    }

    global_security_metrics.total_jitter_cycles += jitter_cycles;
    return jitter_cycles;
}
