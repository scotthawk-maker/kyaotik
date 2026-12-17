//! Sovereign 70-Channel YouTube Intelligence Harvester WASM Guest (Card L143).
//! Sweeps all 18 AI Engineering and 52 Crypto/Macro YouTube Atom XML feeds via
//! persistent rolling shards in KaOS-BFS, filters out uploads older than 7 days,
//! preserves clickable `https://youtu.be/<id>` links + channel + date, and
//! appends sub-second `liquid-1.2b` (`10.10.1.212:11438`) takeaway synthesis.
//!
//! Rebuild via: zig build flow-wasm

const c = @import("guest_common.zig");

var arena: [32 * 1024]u8 = undefined;

const AI_CHANNEL_COUNT: usize = 19;
const AI_CID_SUFFIXES =
    "2EQzAewrC10KCDFSS4j-zA" ++ "55ODQSvARtgSyc8ThfiepQ" ++ "vi5jNRoRVm436TVAXet1kQ" ++
    "n8ujwUInbJkBhffxqAPBVQ" ++ "XUPKJO5MZQN11PqgIvyuvQ" ++ "rqM0Ym_NbK1fqeQG2VIohg" ++
    "UyeluBRhGPCW4rPe_UvBZQ" ++ "6biysICWOJ-C3P4Tyeggzg" ++ "aTznQhurW5AaiYPbhEA-KA" ++
    "_iD0xppBwwsrM9DegC5cQQ" ++ "MlGfpWw-RUdWX_JbLCukXg" ++ "9AdQPUe4BdVJ8M9X7wxHUA" ++
    "clbTgsnYUy3vmrptIqCmqQ" ++ "O8Zn2g_fx4RS5JWjYfLviQ" ++ "gK_jxvgUZ7iJKlZUS3YvuA" ++
    "JgIbYl6C5no72a0NUAPcTA" ++ "wgKmJM4ZJQRJ-U5NjvR2dg" ++ "5tzGpWWEqHGD71h7TRmdeA" ++
    "_x36zCEGilGpB1m-V4gmjg";

const CR_CHANNEL_COUNT: usize = 52;
const CR_CID_SUFFIXES =
    "4VPa7EOvObpyCRI4YKRQRw" ++ "AGsnTCpw7pvhR4RAlEQGzg" ++ "RvqjQPSeaWn-uEx-w0XOIg" ++
    "crEA_xd9Ldf1C8DIJYdyyA" ++ "F7qxcn-V0oXpqrcIHGFcdA" ++ "qK_GSMbpiV8spgD3ZGloSw" ++
    "4UIG0VvHi6AftF0icVebfw" ++ "fGTzEQaBxuwQh7MnPSajJQ" ++ "8hI87gt0dmTAIEupEcsckA" ++
    "AtkD9j9AWP6D8hNlEx2x2w" ++ "DGHZE1XwVGi5ocnaMYmb6A" ++ "DyqyTWHYMWY5ie6xOCgG0w" ++
    "EL45QB7k-UnGa05GAx6HZA" ++ "EL7E93I1iBhjIoqRpGqUng" ++ "GHBUXjDCeiIXNdKR0HUZnA" ++
    "H6KS5IiLfTyunVHPCDYT8Q" ++ "INYmekjuqT3MBimXrGP48Q" ++ "Iju7wfqEKBOmafb2tzZZJg" ++
    "KQvGU-qtjEthINeViNbn6A" ++ "LRino1K8CXmdwPODBnCu7A" ++ "MsNbBn0XJKySH2sXnj53RA" ++
    "Nl82eTtmV6_LuaCruv1XHw" ++ "OsrhjHW5gvELkQ8Px2tgCg" ++ "QwWWkS0EqKjq3RKT6r3pQA" ++
    "R4HApCTYNfOuZ0nIENAqPg" ++ "S-OYnmtzCYXXB7DiVGf7-g" ++ "T3woWx8vrz4Jf69D_3e9Bw" ++
    "T44w6854K62cSiwA1aiXfw" ++ "VhGuP02AYOAizHo4TlvEgA" ++ "XDchDJ0Tkbh3muRuzaTTDw" ++
    "X_MdaGkjJwY8vGvytybE7w" ++ "XiC87Wd_jvSsqx7J3cLZSQ" ++ "Y0xL8V6NzzFcwzHCgB8orQ" ++
    "Y2ifv8iH1Dsgjrz-h3lWLQ" ++ "ZZzo055Pg5z4i5wB9-wVUA" ++ "dbmNBwxeziIf21q2Xl5vpw" ++
    "eCxt3tYbtSkJvaznNjQimQ" ++ "iR8vS0gcIKrAxwXN9eRoZg" ++ "imwtfLgNaYI_f4MxYE88EA" ++
    "iz9xt9vtTRD2FMd-J6l_CQ" ++ "nNVV4-VmwMJ4rgPLYIGKuw" ++ "nThE8FLrlN-tYvZhZL0uaA" ++
    "nkpXr1o0VtLAmZGRpCILYQ" ++ "qopDWSeAyA2v2y2Udi-yQQ" ++ "s1LxJFihn45CkGSdLGHQgw" ++
    "sYYksPHiGqXHPoHI-fm5sg" ++ "ulbCXJjmY85N8OPw9GF9Mg" ++ "w2NDyMltL29c3h4KkidOGg" ++
    "wfsHLKyCp98lbZEHyrGA-g" ++ "xzzdEnDRbylLMWmaMjywOA" ++ "ybasP-2D2b5kTLAb_kvhWQ" ++
    "4saKkqAn0znKTxttpyQWZQ";

comptime {
    if (AI_CID_SUFFIXES.len != AI_CHANNEL_COUNT * 22) @compileError("AI_CID_SUFFIXES length mismatch");
    if (CR_CID_SUFFIXES.len != CR_CHANNEL_COUNT * 22) @compileError("CR_CID_SUFFIXES length mismatch");
}

fn parseFixedDigits(s: []const u8) ?u32 {
    var acc: u32 = 0;
    for (s) |ch| {
        if (ch < '0' or ch > '9') return null;
        acc = acc * 10 + @as(u32, ch - '0');
    }
    return acc;
}

/// Converts ISO-8601 prefix `YYYY-MM-DD` (year >= 1970) to days since 1970-01-01 using 32-bit unsigned civil math.
fn parseIsoEpochDay(s: []const u8) ?i64 {
    if (s.len < 10 or s[4] != '-' or s[7] != '-') return null;
    const y = parseFixedDigits(s[0..4]) orelse return null;
    const m = parseFixedDigits(s[5..7]) orelse return null;
    const d = parseFixedDigits(s[8..10]) orelse return null;
    if (y < 1970 or m < 1 or m > 12 or d < 1 or d > 31) return null;
    const yr: u32 = if (m <= 2) y - 1 else y;
    const era: u32 = yr / 400;
    const yoe: u32 = yr - era * 400;
    const mp: u32 = if (m > 2) m - 3 else m + 9;
    const doy: u32 = (153 * mp + 2) / 5 + d - 1;
    const doe: u32 = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return @as(i64, era * 146097 + doe) - 719468;
}

fn extractXmlTag(xml: []const u8, open_tag: []const u8, close_tag: []const u8) ?[]const u8 {
    const rel_open = c.indexOf(xml, open_tag) orelse return null;
    const start = rel_open + open_tag.len;
    const rel_close = c.indexOf(xml[start..], close_tag) orelse return null;
    var raw = c.trimSpace(xml[start .. start + rel_close]);
    if (c.startsWith(raw, "<![CDATA[") and raw.len >= 12) {
        raw = raw[9 .. raw.len - 3];
    }
    return raw;
}

fn appendXmlClean(dst: []u8, cursor: *usize, raw: []const u8, max_chars: usize) void {
    var idx: usize = 0;
    var count: usize = 0;
    while (idx < raw.len and count < max_chars and cursor.* < dst.len) : (count += 1) {
        if (c.startsWith(raw[idx..], "&amp;")) {
            dst[cursor.*] = '&';
            cursor.* += 1;
            idx += 5;
        } else if (c.startsWith(raw[idx..], "&quot;")) {
            dst[cursor.*] = '\'';
            cursor.* += 1;
            idx += 6;
        } else if (c.startsWith(raw[idx..], "&#39;") or c.startsWith(raw[idx..], "&apos;")) {
            dst[cursor.*] = '\'';
            cursor.* += 1;
            idx += if (raw[idx + 1] == '#') 5 else 6;
        } else {
            const ch = raw[idx];
            dst[cursor.*] = if (ch == '[' or ch == ']' or ch == '"' or ch == '\\' or ch < 0x20) ' ' else ch;
            cursor.* += 1;
            idx += 1;
        }
    }
}

/// Extracts unescaped `"content":"..."` from `choices[0].message` (escaped `\"content\"` inside reasoning is skipped).
fn extractOpenAiContent(json: []const u8, dst: []u8, cursor: *usize, max_bytes: usize) bool {
    var scan: usize = c.indexOf(json, "\"message\"") orelse return false;
    while (scan < json.len) {
        const rel = c.indexOf(json[scan..], "\"content\"") orelse return false;
        const kpos = scan + rel;
        scan = kpos + 9;
        if (kpos > 0 and json[kpos - 1] == '\\') continue;
        var i = scan;
        while (i < json.len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n')) : (i += 1) {}
        if (i >= json.len or json[i] != ':') continue;
        i += 1;
        while (i < json.len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n')) : (i += 1) {}
        if (i >= json.len or json[i] != '"') return false;
        i += 1;
        const start_out = cursor.*;
        var written: usize = 0;
        while (i < json.len) : (i += 1) {
            if (json[i] == '\\' and i + 1 < json.len) {
                i += 1;
                if (written < max_bytes and cursor.* < dst.len) {
                    const esc_ch: u8 = switch (json[i]) {
                        'n' => '\n',
                        't' => ' ',
                        'r' => 0,
                        '"' => '\'',
                        '\\' => '/',
                        else => json[i],
                    };
                    if (esc_ch != 0) {
                        dst[cursor.*] = esc_ch;
                        cursor.* += 1;
                        written += 1;
                    }
                }
                continue;
            }
            if (json[i] == '"') return cursor.* > start_out;
            if (written < max_bytes and cursor.* < dst.len) {
                dst[cursor.*] = json[i];
                cursor.* += 1;
                written += 1;
            }
        }
        return false;
    }
    return false;
}

export fn main() i32 {
    const in_buf = arena[0..128];
    const in_n = c.input_read(in_buf.ptr, in_buf.len);
    const mode = if (in_n > 0) c.trimSpace(in_buf[0..@intCast(in_n)]) else "yt_ai";
    const is_ai = !c.eql(mode, "yt_crypto");

    const ts = c.wall_time_sec();
    const rx = arena[256 .. 256 + 12288];
    const out = arena[12800 .. 12800 + 2048];
    const new_buf = arena[15000 .. 15000 + 1400];
    const prev_buf = arena[16500 .. 16500 + 1200];
    const merged_buf = arena[17800 .. 17800 + 1200];
    const req_buf = arena[19100 .. 19100 + 2400];

    const total = if (is_ai) AI_CHANNEL_COUNT else CR_CHANNEL_COUNT;
    const suffixes = if (is_ai) AI_CID_SUFFIXES else CR_CID_SUFFIXES;
    const batch_size: usize = if (is_ai) 4 else 5;
    const idx_leaf = if (is_ai) "yt_ai_idx.txt" else "yt_cr_idx.txt";
    const rec_leaf = if (is_ai) "yt_ai_recent.txt" else "yt_cr_recent.txt";

    var idx_raw: [32]u8 = undefined;
    const idx_n = c.bfs_read(idx_leaf.ptr, idx_leaf.len, &idx_raw, idx_raw.len);
    var start_idx: usize = 0;
    if (idx_n > 0) {
        const parsed = c.parseIntI64(idx_raw[0..@intCast(idx_n)]);
        if (parsed >= 0) start_idx = @as(usize, @intCast(parsed)) % total;
    }
    const next_idx = (start_idx + batch_size) % total;
    var nbuf: [24]u8 = undefined;
    var nlen: usize = 0;
    c.appendU64(&nbuf, &nlen, next_idx);
    _ = c.bfs_write(idx_leaf.ptr, idx_leaf.len, &nbuf, nlen);

    const prev_n = c.bfs_read(rec_leaf.ptr, rec_leaf.len, prev_buf.ptr, prev_buf.len);
    const prev_slice = if (prev_n > 0) prev_buf[0..@intCast(prev_n)] else "";

    const wall_day: i64 = if (ts >= 1_700_000_000) @divTrunc(ts, 86400) else 0;
    var new_pos: usize = 0;

    var step: usize = 0;
    while (step < batch_size) : (step += 1) {
        const ch_i = (start_idx + step) % total;
        const suf = suffixes[ch_i * 22 .. ch_i * 22 + 22];
        var ubuf: [96]u8 = undefined;
        var up: usize = 0;
        c.appendStr(&ubuf, &up, "https://www.youtube.com/feeds/videos.xml?channel_id=UC");
        c.appendStr(&ubuf, &up, suf);

        const xml = c.fetchSafe("GET", ubuf[0..up], "", rx) orelse continue;
        const first_entry = c.indexOf(xml, "<entry>") orelse continue;
        const ch_title = extractXmlTag(xml[0..first_entry], "<title>", "</title>") orelse "";

        var ecur: usize = first_entry;
        var entry_cnt: usize = 0;
        while (ecur < xml.len and entry_cnt < 2 and new_pos + 180 < new_buf.len) {
            const rel_e = c.indexOf(xml[ecur..], "<entry>") orelse break;
            const estart = ecur + rel_e + 7;
            const rel_end = c.indexOf(xml[estart..], "</entry>") orelse break;
            const entry_xml = xml[estart .. estart + rel_end];
            ecur = estart + rel_end + 8;
            entry_cnt += 1;

            const pub_raw = extractXmlTag(entry_xml, "<published>", "</published>") orelse "";
            if (wall_day > 0 and pub_raw.len >= 10) {
                if (parseIsoEpochDay(pub_raw[0..10])) |pday| {
                    if (wall_day - pday > 7) continue;
                }
            }

            const title = extractXmlTag(entry_xml, "<title>", "</title>") orelse continue;
            if (title.len == 0) continue;
            const vid_id = extractXmlTag(entry_xml, "<yt:videoId>", "</yt:videoId>") orelse "";

            if (vid_id.len > 0) {
                if (c.indexOf(prev_slice, vid_id) != null or c.indexOf(new_buf[0..new_pos], vid_id) != null) {
                    continue;
                }
            }

            c.appendStr(new_buf, &new_pos, "- ");
            if (vid_id.len > 0) {
                c.appendStr(new_buf, &new_pos, "[");
                appendXmlClean(new_buf, &new_pos, title, 72);
                c.appendStr(new_buf, &new_pos, "](https://youtu.be/");
                c.appendJsonSafe(new_buf, &new_pos, vid_id[0..if (vid_id.len > 16) 16 else vid_id.len]);
                c.appendStr(new_buf, &new_pos, ")");
            } else {
                appendXmlClean(new_buf, &new_pos, title, 72);
            }
            if (ch_title.len > 0 or pub_raw.len >= 10) {
                c.appendStr(new_buf, &new_pos, " (");
                if (ch_title.len > 0) {
                    appendXmlClean(new_buf, &new_pos, ch_title, 22);
                    if (pub_raw.len >= 10) c.appendStr(new_buf, &new_pos, ", ");
                }
                if (pub_raw.len >= 10) c.appendStr(new_buf, &new_pos, pub_raw[0..10]);
                c.appendStr(new_buf, &new_pos, ")");
            }
            c.appendStr(new_buf, &new_pos, "\n");
        }
    }

    var mpos: usize = 0;
    c.appendStr(merged_buf, &mpos, new_buf[0..new_pos]);
    c.appendStr(merged_buf, &mpos, prev_slice);
    if (mpos > 900) {
        var cut: usize = 900;
        while (cut > 0 and merged_buf[cut - 1] != '\n') : (cut -= 1) {}
        mpos = if (cut > 0) cut else 900;
    }
    const merged = c.trimSpace(merged_buf[0..mpos]);
    if (mpos > 0) {
        _ = c.bfs_write(rec_leaf.ptr, rec_leaf.len, merged_buf.ptr, mpos);
    }

    var pos: usize = 0;
    c.appendStr(out, &pos, if (is_ai) "YouTube AI Engineering (7d Active, " else "YouTube Crypto Pulse (7d Active, ");
    c.appendU64(out, &pos, start_idx + 1);
    c.appendStr(out, &pos, "..");
    c.appendU64(out, &pos, if (start_idx + batch_size <= total) start_idx + batch_size else total);
    c.appendStr(out, &pos, "/");
    c.appendU64(out, &pos, total);
    c.appendStr(out, &pos, ")\n");

    if (merged.len == 0) {
        c.appendStr(out, &pos, "No recent uploads in last 7 days for polled channels.");
    } else {
        c.appendStr(out, &pos, merged);

        var rpos: usize = 0;
        c.appendStr(req_buf, &rpos, "{\"model\":\"liquid-1.2b\",\"temperature\":0.2,\"max_tokens\":180,\"messages\":[{\"role\":\"user\",\"content\":\"");
        c.appendStr(req_buf, &rpos, if (is_ai)
            "Give 3 concise engineering takeaway bullets (max 18 words each) from these recent YouTube uploads:\\n"
        else
            "Give 3 concise crypto market sentiment bullets (max 18 words each) from these uploads. End with exactly one tag ([BULL] or [BEAR] or [NEUTRAL]):\\n");
        for (merged) |ch| {
            if (rpos + 4 >= req_buf.len - 16) break;
            if (ch == '\n') {
                c.appendStr(req_buf, &rpos, "\\n");
            } else if (ch != '"' and ch != '\\' and ch >= 0x20) {
                req_buf[rpos] = ch;
                rpos += 1;
            }
        }
        c.appendStr(req_buf, &rpos, "\"}]}");

        if (c.fetchSafe("POST", "http://10.10.1.212:11438/v1/chat/completions", req_buf[0..rpos], rx)) |ai_resp| {
            const hdr = "\nAI Takeaways:\n";
            if (pos + hdr.len + 64 < 1850) {
                const saved_pos = pos;
                c.appendStr(out, &pos, hdr);
                if (!extractOpenAiContent(ai_resp, out, &pos, 1850 - pos)) {
                    pos = saved_pos;
                }
            }
        }
    }

    const feed_leaf = "alpha_feed.txt";
    _ = c.bfs_write(feed_leaf.ptr, feed_leaf.len, out.ptr, pos);

    if (c.output_write(out.ptr, pos) < 0) return -10;
    return 0;
}
