//! Gemma-4 ("gemma4") SPM-style BPE tokenizer for DiffusionGemma GGUF models.
//!
//! Matches `llama.cpp` `src/llama-vocab.cpp` (`LLAMA_VOCAB_TYPE_BPE` + `LLAMA_VOCAB_PRE_TYPE_GEMMA4`):
//! - Pre-partitions special/control tokens (`<|turn>`, `<turn|>`, `<|think|>`, `<|channel>`, `<channel|>`, etc.)
//! - Replaces ASCII space (0x20) with U+2581 (`\xe2\x96\x81`) without adding a leading space prefix
//! - Splits on newline runs (`[^\n]+|[\n]+`), emitting exact all-`\n` vocab matches directly
//! - Runs UTF-8 codepoint BPE merges by rank (leftmost tie-break), with `<0xXX>` byte fallback

const std = @import("std");
const llm = @import("llm.zig");

pub const MergePair = struct {
    left: []const u8,
    right: []const u8,
};

pub const MergePairContext = struct {
    pub fn hash(_: MergePairContext, k: MergePair) u64 {
        var h = std.hash.Wyhash.init(0);
        h.update(k.left);
        h.update("\xff");
        h.update(k.right);
        return h.final();
    }
    pub fn eql(_: MergePairContext, a: MergePair, b: MergePair) bool {
        return std.mem.eql(u8, a.left, b.left) and std.mem.eql(u8, a.right, b.right);
    }
};

const NO_RANK: u32 = std.math.maxInt(u32);
const MAX_PIECE_SYMS: usize = 512;
const MAX_ESC_BYTES: usize = MAX_PIECE_SYMS * 4;

const Symbol = struct {
    start: u16,
    len: u16,
    prev: i16,
    next: i16,
    pair_rank: u32,
};

pub const Tokenizer = struct {
    tokens: []const []const u8,
    token_types: []const i32,
    token_to_id: std.StringHashMapUnmanaged(u32) = .{},
    merge_ranks: std.HashMapUnmanaged(MergePair, u32, MergePairContext, 80) = .{},
    bos_id: u32 = 2,
    eos_id: u32 = 1,
    turn_end_id: u32 = 106,
    pad_id: u32 = 0,
    mask_id: u32 = 4,
    add_bos: bool = true,
    add_space_prefix: bool = false,

    pub fn init(
        alloc: std.mem.Allocator,
        tokens: []const []const u8,
        merges: []const []const u8,
        token_types: []const i32,
        bos_id: u32,
        eos_id: u32,
        add_bos: bool,
        add_space_prefix: bool,
    ) !Tokenizer {
        var t = Tokenizer{
            .tokens = tokens,
            .token_types = token_types,
            .bos_id = bos_id,
            .eos_id = eos_id,
            .add_bos = add_bos,
            .add_space_prefix = add_space_prefix,
        };
        try t.token_to_id.ensureTotalCapacity(alloc, @intCast(tokens.len));
        for (tokens, 0..) |s, i| {
            t.token_to_id.putAssumeCapacity(s, @intCast(i));
        }
        if (t.token_to_id.get("<turn|>")) |id| t.turn_end_id = id;
        if (t.token_to_id.get("<pad>")) |id| t.pad_id = id;
        if (t.token_to_id.get("<mask>")) |id| t.mask_id = id;

        try t.merge_ranks.ensureTotalCapacity(alloc, @intCast(merges.len));
        for (merges, 0..) |m, rank| {
            if (m.len >= 3) {
                if (std.mem.indexOfScalarPos(u8, m, 1, ' ')) |sp| {
                    const pair = MergePair{ .left = m[0..sp], .right = m[sp + 1 ..] };
                    if (!t.merge_ranks.contains(pair)) {
                        t.merge_ranks.putAssumeCapacity(pair, @intCast(rank));
                    }
                }
            }
        }
        return t;
    }

    pub fn initFromGguf(alloc: std.mem.Allocator, g: *const llm.Gguf) !Tokenizer {
        const tokens = try g.stringArray(alloc, "tokenizer.ggml.tokens");
        const merges = g.mergesArray(alloc, "tokenizer.ggml.merges") catch &[_][]const u8{};
        const token_types = try g.i32Array(alloc, "tokenizer.ggml.token_type", tokens.len);
        const bos_id: u32 = @intCast(g.getInt("tokenizer.ggml.bos_token_id") orelse 2);
        const eos_id: u32 = @intCast(g.getInt("tokenizer.ggml.eos_token_id") orelse 1);
        const add_bos = (g.getInt("tokenizer.ggml.add_bos_token") orelse 1) != 0;
        const add_space_prefix = (g.getInt("tokenizer.ggml.add_space_prefix") orelse 0) != 0;
        return init(alloc, tokens, merges, token_types, bos_id, eos_id, add_bos, add_space_prefix);
    }

    pub inline fn isStopToken(self: *const Tokenizer, id: u32) bool {
        return id == self.eos_id or id == self.turn_end_id or id == 1 or id == 106;
    }

    pub fn isSpecialToken(self: *const Tokenizer, id: u32) bool {
        if (id < self.token_types.len) {
            const tt = self.token_types[id];
            // GGUF token_type: 2 = unknown, 3 = control, 4 = user_defined
            if (tt == 2 or tt == 3 or tt == 4) return true;
        }
        if (id < self.tokens.len) {
            const s = self.tokens[id];
            if (s.len >= 3 and s[0] == '<' and s[s.len - 1] == '>') {
                if (std.mem.startsWith(u8, s, "<|") or
                    std.mem.endsWith(u8, s, "|>") or
                    std.mem.eql(u8, s, "<bos>") or
                    std.mem.eql(u8, s, "<eos>") or
                    std.mem.eql(u8, s, "<pad>") or
                    std.mem.eql(u8, s, "<unk>") or
                    std.mem.eql(u8, s, "<mask>"))
                {
                    return true;
                }
            }
        }
        return false;
    }

    const SpecialMatch = struct { id: u32, len: usize };

    /// Match a special token starting at `text[pos]` (greedy longest match).
    fn matchSpecialAt(self: *const Tokenizer, text: []const u8, pos: usize) ?SpecialMatch {
        if (pos >= text.len or text[pos] != '<') return null;
        const max_end = @min(text.len, pos + 64);
        var best: ?SpecialMatch = null;
        var end = pos + 2;
        while (end <= max_end) : (end += 1) {
            const ch = text[end - 1];
            if (ch == '\n') break;
            if (ch == '>') {
                const cand = text[pos..end];
                if (self.token_to_id.get(cand)) |id| {
                    if (self.isSpecialToken(id)) {
                        best = .{ .id = id, .len = cand.len };
                    }
                }
            }
        }
        return best;
    }

    inline fn lookupPairRank(self: *const Tokenizer, esc: []const u8, a: Symbol, b: Symbol) u32 {
        const left = esc[a.start .. a.start + a.len];
        const right = esc[b.start .. b.start + b.len];
        return self.merge_ranks.get(.{ .left = left, .right = right }) orelse NO_RANK;
    }

    fn emitByteFallback(self: *const Tokenizer, byte: u8, out: []u32, n: *usize) void {
        if (n.* >= out.len) return;
        var buf: [6]u8 = undefined;
        const tag = std.fmt.bufPrint(&buf, "<0x{X:0>2}>", .{byte}) catch return;
        if (self.token_to_id.get(tag)) |id| {
            out[n.*] = id;
            n.* += 1;
        }
    }

    /// Encode a single non-newline chunk of UTF-8 text (up to MAX_PIECE_SYMS codepoints per slice).
    /// ponytail: cached pair_rank per symbol avoids a heap priority queue (~2 hash lookups/merge).
    fn encodeSymbolChunk(self: *const Tokenizer, esc: []const u8, syms: []Symbol, out: []u32, n: *usize) void {
        if (syms.len == 0) return;
        var i: usize = 0;
        while (i + 1 < syms.len) : (i += 1) {
            syms[i].pair_rank = self.lookupPairRank(esc, syms[i], syms[i + 1]);
        }
        syms[syms.len - 1].pair_rank = NO_RANK;

        while (true) {
            var best_rank: u32 = NO_RANK;
            var best_idx: i16 = -1;
            var cur: i16 = 0;
            while (cur >= 0) {
                const ucur: usize = @intCast(cur);
                if (syms[ucur].pair_rank < best_rank) {
                    best_rank = syms[ucur].pair_rank;
                    best_idx = cur;
                }
                cur = syms[ucur].next;
            }
            if (best_idx < 0 or best_rank == NO_RANK) break;

            const left_u: usize = @intCast(best_idx);
            const right_i = syms[left_u].next;
            if (right_i < 0) break;
            const right_u: usize = @intCast(right_i);

            syms[left_u].len += syms[right_u].len;
            syms[right_u].len = 0;
            const next_i = syms[right_u].next;
            syms[left_u].next = next_i;
            if (next_i >= 0) {
                syms[@intCast(next_i)].prev = best_idx;
            }

            syms[left_u].pair_rank = if (next_i >= 0)
                self.lookupPairRank(esc, syms[left_u], syms[@intCast(next_i)])
            else
                NO_RANK;

            const prev_i = syms[left_u].prev;
            if (prev_i >= 0) {
                const prev_u: usize = @intCast(prev_i);
                syms[prev_u].pair_rank = self.lookupPairRank(esc, syms[prev_u], syms[left_u]);
            }
        }

        var walk: i16 = 0;
        while (walk >= 0) {
            const uwalk: usize = @intCast(walk);
            const sym = syms[uwalk];
            if (sym.len > 0) {
                const str = esc[sym.start .. sym.start + sym.len];
                if (self.token_to_id.get(str)) |id| {
                    if (n.* < out.len) {
                        out[n.*] = id;
                        n.* += 1;
                    }
                } else {
                    for (str) |b| self.emitByteFallback(b, out, n);
                }
            }
            walk = sym.next;
        }
    }

    fn encodeNonNewlineWord(self: *const Tokenizer, word: []const u8, out: []u32, n: *usize) void {
        var esc_buf: [MAX_ESC_BYTES]u8 = undefined;
        var syms: [MAX_PIECE_SYMS]Symbol = undefined;

        var pos: usize = 0;
        while (pos < word.len and n.* < out.len) {
            var esc_len: usize = 0;
            var sym_count: usize = 0;

            while (pos < word.len and sym_count < MAX_PIECE_SYMS) {
                if (word[pos] == ' ') {
                    if (esc_len + 3 > esc_buf.len) break;
                    esc_buf[esc_len + 0] = 0xe2;
                    esc_buf[esc_len + 1] = 0x96;
                    esc_buf[esc_len + 2] = 0x81;
                    syms[sym_count] = .{
                        .start = @intCast(esc_len),
                        .len = 3,
                        .prev = @as(i16, @intCast(sym_count)) - 1,
                        .next = @intCast(sym_count + 1),
                        .pair_rank = NO_RANK,
                    };
                    esc_len += 3;
                    sym_count += 1;
                    pos += 1;
                } else {
                    const clen = @min(word.len - pos, utf8CodepointLen(word[pos]));
                    if (esc_len + clen > esc_buf.len) break;
                    @memcpy(esc_buf[esc_len .. esc_len + clen], word[pos .. pos + clen]);
                    syms[sym_count] = .{
                        .start = @intCast(esc_len),
                        .len = @intCast(clen),
                        .prev = @as(i16, @intCast(sym_count)) - 1,
                        .next = @intCast(sym_count + 1),
                        .pair_rank = NO_RANK,
                    };
                    esc_len += clen;
                    sym_count += 1;
                    pos += clen;
                }
            }
            if (sym_count > 0) {
                syms[sym_count - 1].next = -1;
                self.encodeSymbolChunk(esc_buf[0..esc_len], syms[0..sym_count], out, n);
            }
        }
    }

    fn encodeRawSpan(self: *const Tokenizer, raw: []const u8, out: []u32, n: *usize) void {
        var p: usize = 0;
        while (p < raw.len and n.* < out.len) {
            if (raw[p] == '\n') {
                var q = p + 1;
                while (q < raw.len and raw[q] == '\n') : (q += 1) {}
                const nl_run = raw[p..q];
                // llama-vocab.cpp PR 21343: all-'\n' word matches directly if in vocab
                if (self.token_to_id.get(nl_run)) |id| {
                    out[n.*] = id;
                    n.* += 1;
                } else {
                    // Split into individual '\n' codepoints and BPE-merge / fallback
                    self.encodeNonNewlineWord(nl_run, out, n);
                }
                p = q;
            } else {
                var q = p + 1;
                while (q < raw.len and raw[q] != '\n') : (q += 1) {}
                self.encodeNonNewlineWord(raw[p..q], out, n);
                p = q;
            }
        }
    }

    /// Encode UTF-8 text into `out`, prepending BOS when `self.add_bos` is true.
    pub fn encode(self: *const Tokenizer, text: []const u8, out: []u32) usize {
        return self.encodeEx(text, self.add_bos, out);
    }

    pub fn encodeEx(self: *const Tokenizer, text: []const u8, prepend_bos: bool, out: []u32) usize {
        var n: usize = 0;
        if (prepend_bos and n < out.len) {
            out[n] = self.bos_id;
            n += 1;
        }
        if (text.len == 0) return n;

        var seg_start: usize = 0;
        var i: usize = 0;
        while (i < text.len and n < out.len) {
            if (self.matchSpecialAt(text, i)) |sp| {
                if (i > seg_start) {
                    self.encodeRawSpan(text[seg_start..i], out, &n);
                }
                if (n < out.len) {
                    out[n] = sp.id;
                    n += 1;
                }
                i += sp.len;
                seg_start = i;
            } else {
                i += 1;
            }
        }
        if (seg_start < text.len and n < out.len) {
            self.encodeRawSpan(text[seg_start..], out, &n);
        }
        return n;
    }

    /// Decode a single token ID into `buf` (converting `▁` to `' '` and `<0xXX>` to byte).
    /// Returns empty slice for control/stop tokens.
    pub fn decodeToken(self: *const Tokenizer, id: u32, buf: []u8) []const u8 {
        if (id >= self.tokens.len or self.isStopToken(id)) return buf[0..0];
        if (id < self.token_types.len and self.token_types[id] == 3) return buf[0..0];
        const raw = self.tokens[id];
        if (raw.len == 6 and std.mem.startsWith(u8, raw, "<0x") and raw[5] == '>') {
            if (std.fmt.parseInt(u8, raw[3..5], 16)) |b| {
                if (buf.len >= 1) {
                    buf[0] = b;
                    return buf[0..1];
                }
            } else |_| {}
        }
        var out_len: usize = 0;
        var j: usize = 0;
        while (j < raw.len) {
            if (j + 3 <= raw.len and raw[j] == 0xe2 and raw[j + 1] == 0x96 and raw[j + 2] == 0x81) {
                if (out_len < buf.len) {
                    buf[out_len] = ' ';
                    out_len += 1;
                }
                j += 3;
            } else {
                if (out_len < buf.len) {
                    buf[out_len] = raw[j];
                    out_len += 1;
                }
                j += 1;
            }
        }
        return buf[0..out_len];
    }

    /// Decode a sequence of token IDs into `out_buf`, stopping at `<eos>` (1) or `<turn|>` (106).
    pub fn decode(self: *const Tokenizer, ids: []const u32, out_buf: []u8) []const u8 {
        var pos: usize = 0;
        var piece_buf: [256]u8 = undefined;
        for (ids) |id| {
            if (self.isStopToken(id)) break;
            const piece = self.decodeToken(id, &piece_buf);
            const n = @min(piece.len, out_buf.len - pos);
            @memcpy(out_buf[pos .. pos + n], piece[0..n]);
            pos += n;
            if (pos >= out_buf.len) break;
        }
        return out_buf[0..pos];
    }
};

inline fn utf8CodepointLen(first_byte: u8) usize {
    if ((first_byte & 0x80) == 0) return 1;
    if ((first_byte & 0xE0) == 0xC0) return 2;
    if ((first_byte & 0xF0) == 0xE0) return 3;
    if ((first_byte & 0xF8) == 0xF0) return 4;
    return 1;
}

// ============================================================================
// Unit Tests
// ============================================================================

test "gemma_tok: synthetic Gemma-4 BPE merges, special tokens, and newline runs" {
    const tokens = [_][]const u8{
        "<pad>", // 0
        "<eos>", // 1
        "<bos>", // 2
        "<unk>", // 3
        "<mask>", // 4
        "<|turn>", // 5
        "<turn|>", // 6
        "\n", // 7
        "u", // 8
        "s", // 9
        "e", // 10
        "r", // 11
        "us", // 12
        "er", // 13
        "user", // 14
        "\xe2\x96\x81", // 15 ('▁')
        "h", // 16
        "i", // 17
        "\xe2\x96\x81h", // 18
        "\xe2\x96\x81hi", // 19
        "<0x21>", // 20 ('!')
    };
    const merges = [_][]const u8{
        "u s",
        "e r",
        "us er",
        "\xe2\x96\x81 h",
        "\xe2\x96\x81h i",
    };
    const token_types = [_]i32{
        3, 3, 3, 2, 3, 4, 4,
        1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, 1, 6,
    };

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const tok = try Tokenizer.init(arena.allocator(), &tokens, &merges, &token_types, 2, 1, true, false);
    var out: [32]u32 = undefined;
    const n = tok.encode("<|turn>user\n hi!<turn|>", &out);
    try std.testing.expectEqualSlices(u32, &[_]u32{ 2, 5, 14, 7, 19, 20, 6 }, out[0..n]);

    var dec_buf: [64]u8 = undefined;
    // Decoding [14, 19, 20, 6, 14] stops at <turn|> (id 6)
    const dec = tok.decode(&[_]u32{ 14, 19, 20, 6, 14 }, &dec_buf);
    try std.testing.expectEqualStrings("user hi!", dec);
}

test "gemma_tok: DiffusionGemma GGUF reference_unified and reference_steps prompt_ids" {
    const gguf_path = "C:\\Users\\you\\kaos-data\\diffusiongemma\\diffusiongemma-26B-A4B-it-Q8_0.gguf";
    // Needs the local 26.9 GB GGUF; skip on machines without it (CI, public checkouts).
    const file = std.Io.Dir.cwd().openFile(std.Options.debug_io, gguf_path, .{}) catch |e| switch (e) {
        error.FileNotFound => return error.SkipZigTest,
        else => return e,
    };
    defer file.close(std.Options.debug_io);

    // GGUF header + KV + tensor descriptors fit in the first 24 MiB (g.data_start ~ 16 MiB).
    const hdr_bytes = 24 * 1024 * 1024;
    const buf = try std.testing.allocator.alloc(u8, hdr_bytes);
    defer std.testing.allocator.free(buf);
    const n_read = try file.readPositionalAll(std.Options.debug_io, buf, 0);

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    // Parse only KVs from the prefix buffer using a minimal GGUF KV reader so we don't check
    // tensor payload bounds against the 26.9 GB file size.
    const g = try parseGgufHeaderOnly(arena.allocator(), buf[0..n_read]);
    const tok = try Tokenizer.initFromGguf(arena.allocator(), &g);

    var ids: [64]u32 = undefined;

    // Vector 1: reference_unified.json prompt_ids
    const prompt_unified = "<|turn>system\n<|think|>\n<turn|>\n<|turn>user\nWhat is the capital of France?<turn|>\n<|turn>model\n";
    const expected_unified = [_]u32{
        2,    105, 9731, 107,  98,  107,  106,    107, 105, 2364, 107,
        3689, 563, 506,  5279, 529, 7001, 236881, 106, 107, 105,  4368,
        107,
    };
    const n_unified = tok.encode(prompt_unified, &ids);
    try std.testing.expectEqualSlices(u32, &expected_unified, ids[0..n_unified]);

    // Vector 2: reference_steps.json prompt_ids
    const prompt_steps = "<|turn>user\nWhat is the capital of France?<turn|>\n<|turn>model\n<|channel>thought\n<channel|>";
    const expected_steps = [_]u32{
        2,   105, 2364, 107,  3689, 563, 506,   5279, 529, 7001, 236881,
        106, 107, 105,  4368, 107,  100, 45518, 107,  101,
    };
    const n_steps = tok.encode(prompt_steps, &ids);
    try std.testing.expectEqualSlices(u32, &expected_steps, ids[0..n_steps]);
}

/// Parses a GGUF prefix containing all KVs (setting n_tensors = 0 in a copy of the 24-byte header
/// if needed, or calling `llm.Gguf.parse` directly since `llm.Gguf.parse` only reads descriptors).
fn parseGgufHeaderOnly(alloc: std.mem.Allocator, prefix: []const u8) !llm.Gguf {
    return llm.Gguf.parse(alloc, prefix);
}
