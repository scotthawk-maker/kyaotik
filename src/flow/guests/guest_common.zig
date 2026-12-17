//! Zero-dependency freestanding helpers for KaOS-Flow WASM guests (wasm32-freestanding).
//! Pure integer math (zero floats, zero heap) for deterministic cross-target execution.

pub extern "kaos" fn input_read(ptr: [*]u8, cap: usize) i32;
pub extern "kaos" fn output_write(ptr: [*]const u8, len: usize) i32;
pub extern "kaos" fn bfs_read(name_ptr: [*]const u8, name_len: usize, out_ptr: [*]u8, out_cap: usize) i32;
pub extern "kaos" fn bfs_write(name_ptr: [*]const u8, name_len: usize, data_ptr: [*]const u8, data_len: usize) i32;
pub extern "kaos" fn http_fetch(
    method_ptr: [*]const u8,
    method_len: usize,
    url_ptr: [*]const u8,
    url_len: usize,
    body_ptr: [*]const u8,
    body_len: usize,
    out_ptr: [*]u8,
    out_cap: usize,
) i32;
pub extern "kaos" fn wall_time_sec() i64;
pub extern "kaos" fn secret_read(name_ptr: [*]const u8, name_len: usize, out_ptr: [*]u8, out_cap: usize) i32;
/// Runs the TimesFM 2.5 lane over the f32 series at series_ptr (series_len values) and writes the
/// point forecast as f32 values into out_ptr. It returns the number of values written, or -5 when
/// the lane is not available.
pub extern "kaos" fn forecast(series_ptr: [*]const u8, series_len: usize, out_ptr: [*]u8, out_cap: usize) i32;

pub fn eql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        if (ca != cb) return false;
    }
    return true;
}

pub fn startsWith(haystack: []const u8, needle: []const u8) bool {
    if (haystack.len < needle.len) return false;
    return eql(haystack[0..needle.len], needle);
}

pub fn indexOf(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return 0;
    if (haystack.len < needle.len) return null;
    var i: usize = 0;
    const limit = haystack.len - needle.len;
    while (i <= limit) : (i += 1) {
        if (eql(haystack[i .. i + needle.len], needle)) return i;
    }
    return null;
}

pub fn trimSpace(s: []const u8) []const u8 {
    var start: usize = 0;
    var end: usize = s.len;
    while (start < end and (s[start] == ' ' or s[start] == '\n' or s[start] == '\r' or s[start] == '\t')) : (start += 1) {}
    while (end > start and (s[end - 1] == ' ' or s[end - 1] == '\n' or s[end - 1] == '\r' or s[end - 1] == '\t')) : (end -= 1) {}
    return s[start..end];
}

pub fn appendStr(dst: []u8, cursor: *usize, s: []const u8) void {
    if (cursor.* >= dst.len) return;
    const avail = dst.len - cursor.*;
    const n = if (s.len < avail) s.len else avail;
    @memcpy(dst[cursor.* .. cursor.* + n], s[0..n]);
    cursor.* += n;
}

/// Appends `s` while replacing `"` and control chars with spaces so output embeds cleanly inside JSON strings.
pub fn appendJsonSafe(dst: []u8, cursor: *usize, s: []const u8) void {
    for (s) |c| {
        if (cursor.* >= dst.len) return;
        dst[cursor.*] = if (c == '"' or c == '\\' or c < 0x20) ' ' else c;
        cursor.* += 1;
    }
}

pub fn appendU64(dst: []u8, cursor: *usize, val: u64) void {
    var tmp: [24]u8 = undefined;
    var v = val;
    var idx: usize = tmp.len;
    if (v == 0) {
        appendStr(dst, cursor, "0");
        return;
    }
    while (v > 0) : (v /= 10) {
        idx -= 1;
        tmp[idx] = @intCast('0' + (v % 10));
    }
    appendStr(dst, cursor, tmp[idx..]);
}

pub fn appendI64(dst: []u8, cursor: *usize, val: i64) void {
    if (val < 0) {
        appendStr(dst, cursor, "-");
        const mag: u64 = @intCast(-(val + 1));
        appendU64(dst, cursor, mag + 1);
    } else {
        appendU64(dst, cursor, @intCast(val));
    }
}

/// Formats signed integer cents as fixed 2-decimal USD (e.g. 524 -> "5.24", -5 -> "-0.05").
pub fn appendUsdCents(dst: []u8, cursor: *usize, cents: i64, show_plus: bool) void {
    var mag: u64 = 0;
    if (cents < 0) {
        appendStr(dst, cursor, "-$");
        mag = @as(u64, @intCast(-(cents + 1))) + 1;
    } else {
        if (show_plus and cents > 0) {
            appendStr(dst, cursor, "+$");
        } else {
            appendStr(dst, cursor, "$");
        }
        mag = @intCast(cents);
    }
    appendU64(dst, cursor, mag / 100);
    appendStr(dst, cursor, ".");
    const rem = mag % 100;
    if (rem < 10) appendStr(dst, cursor, "0");
    appendU64(dst, cursor, rem);
}

/// Formats lamports (10^9 = 1 SOL) as 3-decimal SOL (e.g. 65400000 -> "0.065").
pub fn appendMilliSol(dst: []u8, cursor: *usize, lamports: i64) void {
    if (lamports <= 0) {
        appendStr(dst, cursor, "0.000");
        return;
    }
    const msol: u64 = @intCast(@divTrunc(lamports, 1_000_000));
    appendU64(dst, cursor, msol / 1000);
    appendStr(dst, cursor, ".");
    const rem = msol % 1000;
    if (rem < 100) appendStr(dst, cursor, "0");
    if (rem < 10) appendStr(dst, cursor, "0");
    appendU64(dst, cursor, rem);
}

/// Extracts a JSON scalar value (string contents or raw number/bool) for `"key":`.
pub fn findJsonScalar(json: []const u8, key: []const u8) ?[]const u8 {
    var pat_buf: [72]u8 = undefined;
    if (key.len + 2 > pat_buf.len) return null;
    pat_buf[0] = '"';
    @memcpy(pat_buf[1 .. 1 + key.len], key);
    pat_buf[1 + key.len] = '"';
    const pat = pat_buf[0 .. key.len + 2];

    var search_from: usize = 0;
    while (search_from < json.len) {
        const rel = indexOf(json[search_from..], pat) orelse return null;
        var pos = search_from + rel + pat.len;
        while (pos < json.len and (json[pos] == ' ' or json[pos] == '\t' or json[pos] == '\r' or json[pos] == '\n')) : (pos += 1) {}
        if (pos >= json.len or json[pos] != ':') {
            search_from += rel + pat.len;
            continue;
        }
        pos += 1;
        while (pos < json.len and (json[pos] == ' ' or json[pos] == '\t' or json[pos] == '\r' or json[pos] == '\n')) : (pos += 1) {}
        if (pos >= json.len) return null;

        if (json[pos] == '"') {
            pos += 1;
            const start = pos;
            while (pos < json.len and json[pos] != '"') {
                if (json[pos] == '\\' and pos + 1 < json.len) {
                    pos += 2;
                } else {
                    pos += 1;
                }
            }
            return json[start..pos];
        } else {
            const start = pos;
            while (pos < json.len and json[pos] != ',' and json[pos] != '}' and json[pos] != ']' and json[pos] != ' ' and json[pos] != '\r' and json[pos] != '\n') : (pos += 1) {}
            return json[start..pos];
        }
    }
    return null;
}

/// Parses an integer string (e.g. "60000000", "-12") into i64.
pub fn parseIntI64(raw: []const u8) i64 {
    const s = trimSpace(raw);
    if (s.len == 0) return 0;
    var idx: usize = 0;
    var neg = false;
    if (s[0] == '-') {
        neg = true;
        idx = 1;
    } else if (s[0] == '+') {
        idx = 1;
    }
    var acc: i64 = 0;
    while (idx < s.len and s[idx] >= '0' and s[idx] <= '9') : (idx += 1) {
        acc = acc * 10 + @as(i64, s[idx] - '0');
    }
    return if (neg) -acc else acc;
}

/// Parses a decimal number string (e.g. "5.2458", "-0.05", "1.5") into signed integer cents (* 100).
pub fn parseFixedCents(raw: []const u8) i64 {
    const s = trimSpace(raw);
    if (s.len == 0) return 0;
    var idx: usize = 0;
    var neg = false;
    if (s[0] == '-') {
        neg = true;
        idx = 1;
    } else if (s[0] == '+') {
        idx = 1;
    }
    var whole: i64 = 0;
    while (idx < s.len and s[idx] >= '0' and s[idx] <= '9') : (idx += 1) {
        whole = whole * 10 + @as(i64, s[idx] - '0');
    }
    var frac: i64 = 0;
    if (idx < s.len and s[idx] == '.') {
        idx += 1;
        if (idx < s.len and s[idx] >= '0' and s[idx] <= '9') {
            frac += @as(i64, s[idx] - '0') * 10;
            idx += 1;
            if (idx < s.len and s[idx] >= '0' and s[idx] <= '9') {
                frac += @as(i64, s[idx] - '0');
            }
        }
    }
    const total = whole * 100 + frac;
    return if (neg) -total else total;
}

/// Code of the last failed fetchSafe: -N for HTTP status N, -1 for no response, -4/-5 for a host refusal.
pub var last_fetch_err: i32 = 0;

pub fn fetchSafe(method: []const u8, url: []const u8, body: []const u8, out: []u8) ?[]const u8 {
    const dummy = " ";
    const bptr: [*]const u8 = if (body.len > 0) body.ptr else dummy.ptr;
    const n = http_fetch(method.ptr, method.len, url.ptr, url.len, bptr, body.len, out.ptr, out.len);
    if (n < 0) {
        last_fetch_err = n;
        return null;
    }
    return out[0..@intCast(n)];
}

pub fn easternDayBucket(wall_sec: i64) i64 {
    if (wall_sec <= 18000) return 0;
    return @divTrunc(wall_sec - 18000, 86400);
}

pub const HlSnapshot = struct {
    ok: bool,
    eq_cents: i64,
    spot_usdc_cents: i64,
    ntl_cents: i64,
};

pub fn sumJsonFieldCents(json: []const u8, key: []const u8) i64 {
    var pat_buf: [72]u8 = undefined;
    if (key.len + 2 > pat_buf.len) return 0;
    pat_buf[0] = '"';
    @memcpy(pat_buf[1 .. 1 + key.len], key);
    pat_buf[1 + key.len] = '"';
    const pat = pat_buf[0 .. key.len + 2];

    var total: i64 = 0;
    var offset: usize = 0;
    while (offset < json.len) {
        const rel = indexOf(json[offset..], pat) orelse break;
        const match_end = offset + rel + pat.len;
        var pos = match_end;
        while (pos < json.len and (json[pos] == ' ' or json[pos] == '\t' or json[pos] == '\r' or json[pos] == '\n')) : (pos += 1) {}
        if (pos < json.len and json[pos] == ':') {
            if (findJsonScalar(json[offset + rel ..], key)) |v| {
                total += parseFixedCents(v);
            }
        }
        offset = match_end;
    }
    return total;
}

pub fn parseSpotUsdcCents(spot_json: []const u8) i64 {
    const usdc_idx = indexOf(spot_json, "\"USDC\"") orelse return 0;
    var obj_start = usdc_idx;
    while (obj_start > 0 and spot_json[obj_start] != '{') : (obj_start -= 1) {}
    const rel_end = indexOf(spot_json[usdc_idx..], "}") orelse (spot_json.len - usdc_idx);
    const obj = spot_json[obj_start .. usdc_idx + rel_end];
    if (findJsonScalar(obj, "total")) |v| return parseFixedCents(v);
    return 0;
}

/// Queries both `clearinghouseState` and `spotClearinghouseState` so Hyperliquid Unified Accounts
/// report full settled USDC collateral (`USDC.total` + open perps `unrealizedPnl`) instead of only margin `hold`.
pub fn fetchHyperliquidUnified(rx: []u8) HlSnapshot {
    const ch_req = "{\"type\":\"clearinghouseState\",\"user\":\"0x0000000000000000000000000000000000000000\"}";
    const sp_req = "{\"type\":\"spotClearinghouseState\",\"user\":\"0x0000000000000000000000000000000000000000\"}";

    var perp_ok = false;
    var perp_eq_cents: i64 = 0;
    var ntl_cents: i64 = 0;
    var upnl_cents: i64 = 0;

    if (fetchSafe("POST", "https://api.hyperliquid.xyz/info", ch_req, rx)) |ch| {
        perp_ok = true;
        if (findJsonScalar(ch, "accountValue")) |v| perp_eq_cents = parseFixedCents(v);
        if (findJsonScalar(ch, "totalNtlPos")) |v| ntl_cents = parseFixedCents(v);
        upnl_cents = sumJsonFieldCents(ch, "unrealizedPnl");
    }

    var spot_ok = false;
    var spot_usdc_cents: i64 = 0;
    if (fetchSafe("POST", "https://api.hyperliquid.xyz/info", sp_req, rx)) |sp| {
        spot_ok = true;
        spot_usdc_cents = parseSpotUsdcCents(sp);
    }

    if (!perp_ok and !spot_ok) {
        return .{ .ok = false, .eq_cents = 0, .spot_usdc_cents = 0, .ntl_cents = 0 };
    }

    const eq_cents = if (spot_usdc_cents > 0 and (spot_usdc_cents + upnl_cents) > perp_eq_cents)
        spot_usdc_cents + upnl_cents
    else
        perp_eq_cents + spot_usdc_cents;

    return .{
        .ok = true,
        .eq_cents = eq_cents,
        .spot_usdc_cents = spot_usdc_cents,
        .ntl_cents = ntl_cents,
    };
}
