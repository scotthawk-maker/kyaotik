//! Embedding side table (embed.md phase 2b): RAM-only 256-dim int8 vectors keyed by
//! BFS inode slot, one f32 dequant scale per entry. AttrValue and every persisted
//! layout are untouched: the table is a boot-scoped index the embed lane fills via
//! the kaos_embed_index MCP tool, and nothing here survives a reboot.
//!
//! The query form `emb ~ "free text" within <t>` embeds the probe text once per
//! query (cached) and ranks the table by cosine, best first. bfs/ must not import
//! the kernel embed lane, so the lane registers an embed function pointer at load;
//! until then no free-text query matches (probeVector returns null).
//!
//! Keyed by inode slot, stamped with the inode id: a reused slot simply overwrites
//! the old vector, and rank() revalidates every id through the live inode table so
//! unlinked or re-used inodes drop out of results without a tombstone pass.

const std = @import("std");

/// Attribute name that routes a query to this table.
pub const ATTR_NAME = "emb";
/// Storage width: the Matryoshka-truncated Qwen3-Embedding tail the table keeps.
pub const DIM: usize = 256;
/// One entry per inode slot (types.MAX_INODES).
const MAX_ENTRIES: usize = 4096;

pub const Entry = struct {
    id: u64, // inode id at insert time; rank() revalidates it against the inode table
    scale: f32, // dequant scale: value = q[i] * scale
    q: [DIM]i8,
};

var entries: [MAX_ENTRIES]Entry = undefined;
var present: [MAX_ENTRIES]bool = [_]bool{false} ** MAX_ENTRIES;
pub var live: usize = 0;

/// The embed lane registers this at load: L2-normalized output, at least DIM wide.
/// Returns the number of floats written, 0 on failure (lane not ready, too long, ...).
pub var embed_fn: ?*const fn (text: []const u8, out: []f32) usize = null;

/// Quantizes `vec` (up to DIM floats, L2-normalized) into the slot and stamps the id.
pub fn set(slot: u16, id: u64, vec: []const f32) void {
    if (slot >= MAX_ENTRIES) return;
    const n = @min(vec.len, DIM);
    var amax: f32 = 0;
    for (vec[0..n]) |v| amax = @max(amax, @abs(v));
    const e = &entries[slot];
    e.id = id;
    if (amax == 0) {
        e.scale = 0;
        @memset(&e.q, 0);
    } else {
        e.scale = amax / 127.0;
        for (vec[0..n], 0..) |v, i| e.q[i] = @intFromFloat(std.math.clamp(@round(v / e.scale), -127, 127));
        @memset(e.q[n..], 0);
    }
    if (!present[slot]) {
        present[slot] = true;
        live += 1;
    }
}

/// The entry of `slot`, or null when it was never embedded.
pub fn get(slot: u16) ?*const Entry {
    if (slot >= MAX_ENTRIES or !present[slot]) return null;
    return &entries[slot];
}

/// Drops the entry of `slot` (present only for explicit clears; reuse overwrites).
pub fn clear(slot: u16) void {
    if (slot >= MAX_ENTRIES or !present[slot]) return;
    present[slot] = false;
    live -= 1;
}

// One cached probe: queries re-parse per attribute scan, the kernel is single
// threaded and one embed of the probe per distinct text is all that is needed.
var probe_text_buf: [1024]u8 = undefined;
var probe_text_len: usize = 0;
var probe_vec: [DIM]f32 = undefined;
var probe_valid = false;

/// Embeds `text` via the registered lane function (first call) and returns the
/// cached probe vector, or null when the lane is not loaded or rejected the text.
pub fn probeVector(text: []const u8) ?[]const f32 {
    if (!probe_valid or probe_text_len != text.len or !std.mem.eql(u8, probe_text_buf[0..probe_text_len], text)) {
        const f = embed_fn orelse return null;
        if (text.len == 0 or text.len > probe_text_buf.len) return null;
        const n = f(text, &probe_vec);
        if (n == 0) return null;
        @memcpy(probe_text_buf[0..text.len], text);
        probe_text_len = text.len;
        probe_valid = true;
    }
    return probe_vec[0..DIM];
}

/// Cosine of the quantized entry against an L2-normalized probe vector. The
/// per-entry scale cancels (|probe| == 1 by the lane contract); 0 when all-zero.
pub fn cosine(e: *const Entry, probe: []const f32) f32 {
    const n = @min(probe.len, DIM);
    var dot: f32 = 0;
    var qnorm: f32 = 0;
    for (e.q[0..n], probe[0..n]) |qi, p| {
        const qf: f32 = @floatFromInt(qi);
        dot += qf * p;
        qnorm += qf * qf;
    }
    if (qnorm == 0) return 0;
    return dot / @sqrt(qnorm);
}

/// True when the slot's entry reaches the threshold against the embedded probe.
pub fn semanticMatch(slot: u16, text: []const u8, threshold: f32) bool {
    const e = get(slot) orelse return false;
    const probe = probeVector(text) orelse return false;
    return cosine(e, probe) >= threshold;
}

pub const Ranked = struct {
    id: u64,
    slot: u16,
    score: f32,
};

// Ranked results land in this single scratch buffer: the kernel is single threaded
// and count()/iterator() calls are sequential (each re-ranks before streaming).
var rank_buf: [MAX_ENTRIES]Ranked = undefined;

/// Every entry with cosine >= threshold against the embedded probe, best first.
/// Returns an empty slice when the lane is not loaded (no entry matches).
pub fn rank(text: []const u8, threshold: f32) []Ranked {
    const probe = probeVector(text) orelse return &[_]Ranked{};
    var n: usize = 0;
    for (0..MAX_ENTRIES) |s| {
        if (!present[s]) continue;
        const e = &entries[s];
        const c = cosine(e, probe);
        if (c >= threshold) {
            rank_buf[n] = .{ .id = e.id, .slot = @intCast(s), .score = c };
            n += 1;
        }
    }
    const bestFirst = struct {
        fn lt(_: void, a: Ranked, b: Ranked) bool {
            return a.score > b.score;
        }
    }.lt;
    std.mem.sort(Ranked, rank_buf[0..n], {}, bestFirst);
    return rank_buf[0..n];
}

/// Resets the table and probe cache (tests; a kernel boot starts zeroed anyway).
pub fn reset() void {
    present = [_]bool{false} ** MAX_ENTRIES;
    live = 0;
    probe_valid = false;
    probe_text_len = 0;
}
