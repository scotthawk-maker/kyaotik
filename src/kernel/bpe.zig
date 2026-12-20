//! Byte-level BPE tokenizer (GPT-2 / Qwen2 family) over a GGUF vocabulary.
//!
//! Zero-copy: token and merge strings are slices into the GGUF blob. Two hash maps
//! (token -> id, merge pair -> rank) are the only allocations.
//!
//! Pre-tokenization follows the Qwen2 regex
//!   (?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+
//! with one approximation: every non-ASCII code point counts as a letter (\p{L}).

const std = @import("std");
const unicode_class = @import("unicode_class.zig");

pub const TokenType = enum(i32) { normal = 1, unknown = 2, control = 3, user_defined = 4, unused = 5, byte = 6, _ };

/// GPT-2 byte <-> printable code point mapping
const ByteMap = struct {
    to_cp: [256]u16,
    from_cp: [324]u8, // code points 0..323 cover the mapped range

    fn init() ByteMap {
        @setEvalBranchQuota(10_000);
        var m = ByteMap{ .to_cp = undefined, .from_cp = [_]u8{0} ** 324 };
        var n: u16 = 0;
        for (0..256) |b| {
            const printable = (b >= 33 and b <= 126) or (b >= 161 and b <= 172) or (b >= 174 and b <= 255);
            if (printable) {
                m.to_cp[b] = @intCast(b);
            } else {
                m.to_cp[b] = 256 + n;
                n += 1;
            }
            m.from_cp[m.to_cp[b]] = @intCast(b);
        }
        return m;
    }
};
const byte_map = ByteMap.init();

/// Decodes a Unicode code point back to raw byte using GPT-2 byte mapping
pub fn decodeByteCp(cp: u21) u8 {
    if (cp < byte_map.from_cp.len) {
        return byte_map.from_cp[cp];
    } else if (cp <= 255) {
        return @truncate(cp);
    } else {
        return '?';
    }
}

pub const MergeInfo = struct {
    rank: u32,
    new_id: u32,
};

pub const Tokenizer = struct {
    tokens: []const []const u8,
    types: []const i32,
    token_ids: std.StringHashMapUnmanaged(u32) = .{},
    merge_ranks: std.StringHashMapUnmanaged(u32) = .{},
    merge_pairs: std.AutoHashMapUnmanaged(u64, MergeInfo) = .{},
    byte_to_token: [256]?u32 = [_]?u32{null} ** 256,
    specials: []u32 = &.{},
    bos: ?u32 = null,
    eos: ?u32 = null,
    eot: ?u32 = null,
    digit_group: u8 = 1,

    /// `tokens`/`types` index by token id; `merges` are "left right" strings in rank order.
    pub fn init(alloc: std.mem.Allocator, tokens: []const []const u8, types: []const i32, merges: []const []const u8) !Tokenizer {
        var t = Tokenizer{ .tokens = tokens, .types = types };
        try t.token_ids.ensureTotalCapacity(alloc, @intCast(tokens.len));
        var n_special: usize = 0;
        for (tokens, 0..) |s, id| {
            t.token_ids.putAssumeCapacity(s, @intCast(id));
            if (isSpecial(s, types[id])) n_special += 1;
        }
        try t.merge_ranks.ensureTotalCapacity(alloc, @intCast(merges.len));
        for (merges, 0..) |m, rank| t.merge_ranks.putAssumeCapacity(m, @intCast(rank));

        // Precompute byte_to_token mapping for 1-clock-cycle initial piece encoding
        for (0..256) |b| {
            var buf: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(byte_map.to_cp[b], &buf) catch unreachable;
            t.byte_to_token[b] = t.token_ids.get(buf[0..len]);
        }

        // Precompute integer-pair merge table for zero-string, zero-alloc BPE execution
        try t.merge_pairs.ensureTotalCapacity(alloc, @intCast(merges.len));
        var concat_buf: [512]u8 = undefined;
        for (merges, 0..) |m, rank| {
            const space_idx = std.mem.indexOfScalar(u8, m, ' ') orelse continue;
            const left = m[0..space_idx];
            const right = m[space_idx + 1 ..];
            if (left.len == 1 and right.len == 1 and ascii_table[left[0]] == .digit and ascii_table[right[0]] == .digit) {
                t.digit_group = 3;
            }
            const id_left = t.token_ids.get(left) orelse continue;
            const id_right = t.token_ids.get(right) orelse continue;
            if (left.len + right.len <= concat_buf.len) {
                @memcpy(concat_buf[0..left.len], left);
                @memcpy(concat_buf[left.len .. left.len + right.len], right);
                const merged_str = concat_buf[0 .. left.len + right.len];
                if (t.token_ids.get(merged_str)) |new_id| {
                    const key = (@as(u64, id_left) << 32) | @as(u64, id_right);
                    t.merge_pairs.putAssumeCapacity(key, .{ .rank = @intCast(rank), .new_id = new_id });
                }
            }
        }

        t.specials = try alloc.alloc(u32, n_special);
        var k: usize = 0;
        for (types, 0..) |ty, id| {
            if (isSpecial(tokens[id], ty) and tokens[id].len > 0) {
                t.specials[k] = @intCast(id);
                k += 1;
            }
        }
        t.specials = t.specials[0..k];
        t.eot = t.token_ids.get("<|im_end|>") orelse t.token_ids.get("<|eot_id|>") orelse t.token_ids.get("<|EOT|>") orelse t.token_ids.get("<\xef\xbd\x9cend of sentence\xef\xbd\x9c>") orelse t.token_ids.get("<\xef\xbd\x9cend\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c>");
        t.eos = t.token_ids.get("<|endoftext|>") orelse t.token_ids.get("</s>") orelse t.token_ids.get("<|EOT|>") orelse t.token_ids.get("<\xef\xbd\x9cend of sentence\xef\xbd\x9c>") orelse t.token_ids.get("<\xef\xbd\x9cend\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c>");
        return t;
    }

    pub fn deinit(self: *Tokenizer, alloc: std.mem.Allocator) void {
        self.token_ids.deinit(alloc);
        self.merge_ranks.deinit(alloc);
        self.merge_pairs.deinit(alloc);
        if (self.specials.len > 0) alloc.free(self.specials);
        self.* = undefined;
    }

    fn isSpecialType(ty: i32) bool {
        return ty == @intFromEnum(TokenType.control) or ty == @intFromEnum(TokenType.user_defined);
    }

    fn isSpecial(s: []const u8, ty: i32) bool {
        if (isSpecialType(ty)) return true;
        if (s.len >= 3 and s[0] == '<' and (s[s.len - 1] == '>' or std.mem.endsWith(u8, s, "\xef\xbd\x9c>"))) return true;
        return false;
    }

    pub fn isControl(self: *const Tokenizer, id: u32) bool {
        return id < self.types.len and self.types[id] == @intFromEnum(TokenType.control);
    }

    pub fn isEndOfGeneration(self: *const Tokenizer, id: u32) bool {
        if (self.eos != null and id == self.eos.?) return true;
        if (self.eot != null and id == self.eot.?) return true;
        // Large model vocabularies (Qwen2.5 151643/151645, Llama 3 128001/128009, Instella 128805)
        if (self.tokens.len >= 128000) {
            if (id == 151643 or id == 151645 or id == 128001 or id == 128009 or id == 128805) return true;
            if (self.tokens.len == 128806 and id == 1) return true; // Instella EOS
        }
        if (id < self.tokens.len) {
            const s = self.tokens[id];
            if (std.mem.eql(u8, s, "<|im_end|>") or
                std.mem.eql(u8, s, "<|endoftext|>") or
                std.mem.eql(u8, s, "<|eot_id|>") or
                std.mem.eql(u8, s, "<|EOT|>") or
                std.mem.eql(u8, s, "</s>") or
                std.mem.eql(u8, s, "<\xef\xbd\x9cend of sentence\xef\xbd\x9c>") or
                std.mem.eql(u8, s, "<\xef\xbd\x9cend\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c>") or
                std.mem.eql(u8, s, "<\xef\xbd\x9cUser\xef\xbd\x9c>"))
            {
                return true;
            }
        }
        return false;
    }

    /// Appends the bytes of `id` to `out` and returns how many were written. Control tokens
    /// produce no text.
    pub fn decodeToken(self: *const Tokenizer, id: u32, out: []u8) usize {
        if (id >= self.tokens.len or self.isControl(id)) return 0;
        const s = self.tokens[id];
        if (self.types[id] == @intFromEnum(TokenType.user_defined)) {
            const n = @min(s.len, out.len);
            @memcpy(out[0..n], s[0..n]);
            return n;
        }
        var w: usize = 0;
        var view = std.unicode.Utf8View.initUnchecked(s);
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            if (w >= out.len) break;
            out[w] = if (cp < byte_map.from_cp.len) byte_map.from_cp[cp] else '?';
            w += 1;
        }
        return w;
    }

    /// Encodes `text` into `out`; special-token strings (e.g. `<|im_start|>`) map to their ids.
    /// Returns the number of tokens written (truncated at out.len).
    pub fn encode(self: *const Tokenizer, text: []const u8, out: []u32) usize {
        var n: usize = 0;
        var i: usize = 0;
        var seg_start: usize = 0;
        while (i < text.len) {
            if (text[i] == '<' or text[i] == '[') {
                if (self.matchSpecial(text[i..])) |sp| {
                    n += self.encodeOrdinary(text[seg_start..i], out[n..]);
                    if (n < out.len) {
                        out[n] = sp.id;
                        n += 1;
                    }
                    i += sp.len;
                    seg_start = i;
                    continue;
                }
            }
            i += 1;
        }
        n += self.encodeOrdinary(text[seg_start..], out[n..]);
        return n;
    }

    const SpecialMatch = struct { id: u32, len: usize };

    fn matchSpecial(self: *const Tokenizer, s: []const u8) ?SpecialMatch {
        var best: ?SpecialMatch = null;
        for (self.specials) |id| {
            const t = self.tokens[id];
            if (t.len > 0 and std.mem.startsWith(u8, s, t) and (best == null or t.len > best.?.len)) {
                best = .{ .id = id, .len = t.len };
            }
        }
        return best;
    }

    pub fn encodeOrdinary(self: *const Tokenizer, text: []const u8, out: []u32) usize {
        var n: usize = 0;
        var i: usize = 0;
        while (i < text.len and n < out.len) {
            const len = preTokenLenDigits(text[i..], self.digit_group);
            n += self.bpePiece(text[i .. i + len], out[n..]);
            i += len;
        }
        return n;
    }

    /// Fast zero-alloc encoder with leading space prepended (standard for BPE word prefixes).
    pub fn encodeWithLeadingSpace(self: *const Tokenizer, text: []const u8, out: []u32) usize {
        if (text.len == 0) {
            if (out.len == 0) return 0;
            if (self.byte_to_token[' ']) |id| {
                out[0] = id;
                return 1;
            }
            return 0;
        }
        var buf: [512]u8 = undefined;
        if (text.len + 1 > buf.len) {
            var n: usize = 0;
            if (self.byte_to_token[' ']) |id| {
                if (out.len > 0) {
                    out[0] = id;
                    n = 1;
                }
            }
            return n + self.encodeOrdinary(text, out[n..]);
        }
        buf[0] = ' ';
        @memcpy(buf[1 .. 1 + text.len], text);
        return self.encodeOrdinary(buf[0 .. 1 + text.len], out);
    }

    const MAX_PIECE = 256;

    /// Byte-level BPE on one pre-token. Long pieces are processed in MAX_PIECE-byte chunks.
    pub fn bpePiece(self: *const Tokenizer, piece: []const u8, out: []u32) usize {
        if (piece.len > MAX_PIECE) {
            var n: usize = 0;
            var off: usize = 0;
            while (off < piece.len and n < out.len) : (off += MAX_PIECE) {
                n += self.bpePiece(piece[off..@min(piece.len, off + MAX_PIECE)], out[n..]);
            }
            return n;
        }

        // Fast path: Zero-allocation flat integer-pair BPE merge lattice
        var syms: [MAX_PIECE]u32 = undefined;
        var can_fast: bool = true;
        for (piece, 0..) |b, i| {
            if (self.byte_to_token[b]) |id| {
                syms[i] = id;
            } else {
                can_fast = false;
                break;
            }
        }

        if (can_fast) {
            var n_sym: usize = piece.len;
            while (n_sym > 1) {
                var best_rank: u32 = std.math.maxInt(u32);
                var best_i: usize = 0;
                var best_new_id: u32 = 0;

                for (0..n_sym - 1) |k| {
                    const key = (@as(u64, syms[k]) << 32) | @as(u64, syms[k + 1]);
                    if (self.merge_pairs.get(key)) |info| {
                        if (info.rank < best_rank) {
                            best_rank = info.rank;
                            best_i = k;
                            best_new_id = info.new_id;
                        }
                    }
                }
                if (best_rank == std.math.maxInt(u32)) break;

                // Merge symbol best_i with best_i + 1
                syms[best_i] = best_new_id;
                if (best_i + 2 < n_sym) {
                    std.mem.copyForwards(u32, syms[best_i + 1 .. n_sym - 1], syms[best_i + 2 .. n_sym]);
                }
                n_sym -= 1;
            }

            const count = @min(n_sym, out.len);
            @memcpy(out[0..count], syms[0..count]);
            return count;
        }

        // Slow fallback for partial/toy vocabularies with missing byte tokens
        return self.bpePieceSlow(piece, out);
    }

    /// Slow fallback for partial/toy vocabularies missing single-byte tokens
    fn bpePieceSlow(self: *const Tokenizer, piece: []const u8, out: []u32) usize {
        // Byte-level encode: each byte becomes a 1-2 byte UTF-8 symbol, laid out contiguously
        var enc: [MAX_PIECE * 2]u8 = undefined;
        var starts: [MAX_PIECE + 1]u16 = undefined;
        var n_sym: usize = 0;
        var w: usize = 0;
        for (piece) |b| {
            starts[n_sym] = @intCast(w);
            n_sym += 1;
            w += std.unicode.utf8Encode(byte_map.to_cp[b], enc[w..]) catch unreachable;
        }
        starts[n_sym] = @intCast(w);

        var key_buf: [MAX_PIECE * 2 + 1]u8 = undefined;
        while (n_sym > 1) {
            var best_rank: u32 = std.math.maxInt(u32);
            var best_i: usize = 0;
            for (0..n_sym - 1) |k| {
                const a = enc[starts[k]..starts[k + 1]];
                const b = enc[starts[k + 1]..starts[k + 2]];
                @memcpy(key_buf[0..a.len], a);
                key_buf[a.len] = ' ';
                @memcpy(key_buf[a.len + 1 .. a.len + 1 + b.len], b);
                if (self.merge_ranks.get(key_buf[0 .. a.len + 1 + b.len])) |r| {
                    if (r < best_rank) {
                        best_rank = r;
                        best_i = k;
                    }
                }
            }
            if (best_rank == std.math.maxInt(u32)) break;
            // Merge symbol best_i with best_i+1 by dropping the boundary between them
            std.mem.copyForwards(u16, starts[best_i + 1 .. n_sym], starts[best_i + 2 .. n_sym + 1]);
            n_sym -= 1;
        }

        var n: usize = 0;
        for (0..n_sym) |k| {
            if (n >= out.len) break;
            const sym = enc[starts[k]..starts[k + 1]];
            if (self.token_ids.get(sym)) |id| {
                out[n] = id;
                n += 1;
            } else {
                // Unmergeable symbol not in the vocabulary: fall back to its single bytes
                var sv = std.unicode.Utf8View.initUnchecked(sym);
                var it = sv.iterator();
                while (it.nextCodepointSlice()) |cps| {
                    if (n >= out.len) break;
                    if (self.token_ids.get(cps)) |id| {
                        out[n] = id;
                        n += 1;
                    }
                }
            }
        }
        return n;
    }
};

// ---------------------------------------------------------------------------
// Qwen2 pre-tokenizer (see module doc)
// ---------------------------------------------------------------------------

const Class = enum { letter, digit, space, newline, other };

const AsciiClass = enum(u8) {
    letter,
    digit,
    space,
    newline,
    other,
    utf8_lead,
};

const ascii_table: [256]AsciiClass = blk: {
    @setEvalBranchQuota(10_000);
    var t: [256]AsciiClass = undefined;
    for (0..256) |b| {
        if (b >= 0x80) {
            t[b] = .utf8_lead;
        } else if (b == '\r' or b == '\n') {
            t[b] = .newline;
        } else if (b == ' ' or b == '\t' or b == 0x0B or b == 0x0C) {
            t[b] = .space;
        } else if ((b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z')) {
            t[b] = .letter;
        } else if (b >= '0' and b <= '9') {
            t[b] = .digit;
        } else {
            t[b] = .other;
        }
    }
    break :blk t;
};

inline fn charInfoAt(s: []const u8, i: usize) struct { cls: Class, len: usize } {
    const b = s[i];
    const a = ascii_table[b];
    if (a != .utf8_lead) {
        return .{
            .cls = switch (a) {
                .letter => .letter,
                .digit => .digit,
                .space => .space,
                .newline => .newline,
                .other => .other,
                .utf8_lead => unreachable,
            },
            .len = 1,
        };
    }
    const len = std.unicode.utf8ByteSequenceLength(b) catch return .{ .cls = .letter, .len = 1 };
    if (i + len > s.len) return .{ .cls = .letter, .len = 1 };
    const cp = std.unicode.utf8Decode(s[i .. i + len]) catch return .{ .cls = .letter, .len = 1 };
    return .{ .cls = classifyCp(cp), .len = len };
}

inline fn classifyCp(cp: u21) Class {
    return switch (unicode_class.lookup(cp) orelse return .letter) {
        .digit => .digit,
        .space => .space,
        .other => .other,
    };
}

/// Length in bytes of the pre-token starting at s[0] (s.len > 0).
pub fn preTokenLen(s: []const u8) usize {
    return preTokenLenDigits(s, 1);
}

pub fn preTokenLenDigits(s: []const u8, max_digits: u8) usize {
    const c0 = charInfoAt(s, 0);
    const k0 = c0.cls;

    // 1. Contractions: 's 't 're 've 'm 'll 'd (case-insensitive)
    if (s[0] == '\'' and s.len >= 2) {
        const a = std.ascii.toLower(s[1]);
        if (a == 's' or a == 't' or a == 'm' or a == 'd') return 2;
        if (s.len >= 3) {
            const b = std.ascii.toLower(s[2]);
            if ((a == 'r' and b == 'e') or (a == 'v' and b == 'e') or (a == 'l' and b == 'l')) return 3;
        }
    }

    // 2. [^\r\n\p{L}\p{N}]?\p{L}+
    {
        var i: usize = 0;
        if (k0 != .newline and k0 != .letter and k0 != .digit) i = c0.len;
        const start_letters = i;
        while (i < s.len) {
            const b = s[i];
            if (ascii_table[b] == .letter) {
                i += 1;
            } else if (b < 0x80) {
                break;
            } else {
                const c = charInfoAt(s, i);
                if (c.cls != .letter) break;
                i += c.len;
            }
        }
        if (i > start_letters) return i;
    }

    // 3. \p{N} (Qwen2: single digit) or \p{N}{1,3} (LFM2/Llama3: up to 3 consecutive digits)
    if (k0 == .digit) {
        var i: usize = c0.len;
        var count: u8 = 1;
        while (count < max_digits and i < s.len) : (count += 1) {
            const b = s[i];
            if (ascii_table[b] == .digit) {
                i += 1;
            } else if (b < 0x80) {
                break;
            } else {
                const c = charInfoAt(s, i);
                if (c.cls != .digit) break;
                i += c.len;
            }
        }
        return i;
    }

    // 4. ' ?[^\s\p{L}\p{N}]+[\r\n]*'
    {
        var i: usize = 0;
        if (s[0] == ' ') i = 1;
        const start_other = i;
        while (i < s.len) {
            const b = s[i];
            if (ascii_table[b] == .other) {
                i += 1;
            } else if (b < 0x80) {
                break;
            } else {
                const c = charInfoAt(s, i);
                if (c.cls != .other) break;
                i += c.len;
            }
        }
        if (i > start_other) {
            while (i < s.len and (s[i] == '\r' or s[i] == '\n')) i += 1;
            return i;
        }
    }

    // 5-7. Whitespace runs
    var end: usize = 0;
    var last_nl: ?usize = null;
    while (end < s.len) {
        const b = s[end];
        if (ascii_table[b] == .space) {
            end += 1;
        } else if (ascii_table[b] == .newline) {
            end += 1;
            last_nl = end;
        } else if (b < 0x80) {
            break;
        } else {
            const c = charInfoAt(s, end);
            if (c.cls != .space) break;
            end += c.len;
        }
    }
    if (end == 0) return c0.len; // no rule matched: single code point
    if (last_nl) |nl| return nl; // \s*[\r\n]+
    if (end == s.len) return end; // \s+(?!\S) at end of text
    // \s+(?!\S): leave the last whitespace code point to prefix the next token
    var last_start: usize = 0;
    var j: usize = 0;
    while (j < end) {
        last_start = j;
        const b = s[j];
        if (b < 0x80) {
            j += 1;
        } else {
            j += (charInfoAt(s, j)).len;
        }
    }
    if (last_start > 0) return last_start;
    return end; // \s+
}
