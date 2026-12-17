//! Freestanding Zig WASM flow guest for KaOS-Flow v1.0 (Card L134).
//! Exercises flow-scoped host imports: wall_time_sec, secret_read, http_fetch,
//! input_read, and output_write across >64 KiB multi-page linear memory (3 pages).
//!
//! Rebuild via: zig build flow-wasm

extern "kaos" fn input_read(ptr: [*]u8, cap: usize) i32;
extern "kaos" fn output_write(ptr: [*]const u8, len: usize) i32;
extern "kaos" fn http_fetch(
    method_ptr: [*]const u8,
    method_len: usize,
    url_ptr: [*]const u8,
    url_len: usize,
    body_ptr: [*]const u8,
    body_len: usize,
    out_ptr: [*]u8,
    out_cap: usize,
) i32;
extern "kaos" fn wall_time_sec() i64;
extern "kaos" fn secret_read(name_ptr: [*]const u8, name_len: usize, out_ptr: [*]u8, out_cap: usize) i32;
extern "kaos" fn forecast(series_ptr: [*]const u8, series_len: usize, out_ptr: [*]u8, out_cap: usize) i32;

// 96 KiB BSS scratch (> 64 KiB single-page sandbox cap) to verify MAX_FLOW_PAGES (8 pages).
var flow_arena: [96 * 1024]u8 = undefined;

fn appendStr(dst: []u8, cursor: *usize, s: []const u8) void {
    const avail = dst.len - cursor.*;
    const n = if (s.len < avail) s.len else avail;
    @memcpy(dst[cursor.* .. cursor.* + n], s[0..n]);
    cursor.* += n;
}

fn appendU64(dst: []u8, cursor: *usize, val: u64) void {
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

export fn check_secret_denied() i32 {
    var buf: [64]u8 = undefined;
    const name = "api_token";
    return secret_read(name.ptr, name.len, &buf, buf.len);
}

export fn check_http_denied() i32 {
    var buf: [64]u8 = undefined;
    const m = "GET";
    const u = "http://10.10.1.212:11438/health";
    return http_fetch(m.ptr, m.len, u.ptr, u.len, m.ptr, 0, &buf, buf.len);
}

export fn check_forecast_denied() i32 {
    var series = [_]f32{ 1.0, 2.0, 3.0, 4.0 };
    var out: [64]u8 = undefined;
    return forecast(@ptrCast(&series), series.len, &out, out.len);
}

export fn main() i32 {
    const ts = wall_time_sec();
    if (ts < 0) return @intCast(ts);

    // Path traversal on secret_read must always be rejected with -4
    var secret_buf: [128]u8 = undefined;
    const evil_name = "../wallets/tx.key";
    if (secret_read(evil_name.ptr, evil_name.len, &secret_buf, secret_buf.len) != -4) {
        return -40;
    }

    // Buffer-too-small check (-3) — never silently truncate secrets
    var tiny_buf: [2]u8 = undefined;
    const sec_name = "api_token";
    if (secret_read(sec_name.ptr, sec_name.len, &tiny_buf, tiny_buf.len) != -3) {
        return -30;
    }

    const sec_len = secret_read(sec_name.ptr, sec_name.len, &secret_buf, secret_buf.len);
    if (sec_len <= 0) return sec_len;

    // Read upstream target URL from input_read (or default)
    const url_slot = flow_arena[0..256];
    const in_n = input_read(url_slot.ptr, url_slot.len);
    const default_url = "http://10.10.1.212:11438/health";
    const target_url: []const u8 = if (in_n > 0) url_slot[0..@intCast(in_n)] else default_url;

    const http_slot = flow_arena[256..4352];
    const method = "POST";
    const token_slice = secret_buf[0..@intCast(sec_len)];
    const http_n = http_fetch(
        method.ptr,
        method.len,
        target_url.ptr,
        target_url.len,
        token_slice.ptr,
        token_slice.len,
        http_slot.ptr,
        http_slot.len,
    );
    if (http_n < 0) return http_n;

    // Format structured summary into upper region of multi-page arena (> 64 KiB offset)
    const out_slot = flow_arena[70 * 1024 .. 74 * 1024];
    var pos: usize = 0;
    appendStr(out_slot, &pos, "ts=");
    appendU64(out_slot, &pos, @intCast(ts));
    appendStr(out_slot, &pos, "|sec_len=");
    appendU64(out_slot, &pos, @intCast(sec_len));
    appendStr(out_slot, &pos, "|resp=");
    appendStr(out_slot, &pos, http_slot[0..@intCast(http_n)]);

    const emit_rc = output_write(out_slot.ptr, pos);
    if (emit_rc < 0) return emit_rc;
    return 0;
}
