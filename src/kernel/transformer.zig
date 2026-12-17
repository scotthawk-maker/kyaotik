const std = @import("std");
const vram_mod = @import("vram.zig");
const inference_mod = @import("inference.zig");
const cpuid_mod = @import("cpuid.zig");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");

/// Name reported for the in-kernel transformer: it runs a tiny synthetic-weight network, not
/// a trained model, and must not be presented as one.
pub const BENCHMARK_MODEL_NAME = "Kernel-MicroTransformer-Benchmark";

// ============================================================================
// 1. FAST FREESTANDING ACTIVATION MATH & SAMPLING PRIMITIVES
// ============================================================================

/// Fast numeric sigmoid: 1 / (1 + exp(-x))
pub inline fn sigmoid(x: f32) f32 {
    if (x > 12.0) return 1.0;
    if (x < -12.0) return 0.0;
    return 1.0 / (1.0 + std.math.exp(-x));
}

/// Swish / SiLU Activation: x * sigmoid(x)
pub inline fn silu(x: f32) f32 {
    return x * sigmoid(x);
}

/// In-place Softmax over float slice with numerical stability (subtract max)
pub fn softmax(slice: []f32) void {
    if (slice.len == 0) return;

    var max_val: f32 = slice[0];
    for (slice[1..]) |v| {
        if (v > max_val) max_val = v;
    }

    var sum: f32 = 0.0;
    for (slice) |*v| {
        v.* = std.math.exp(v.* - max_val);
        sum += v.*;
    }

    if (sum > 0.0) {
        const inv_sum = 1.0 / sum;
        for (slice) |*v| {
            v.* *= inv_sum;
        }
    }
}

/// AVX2 256-bit Vectorized Dot Product between two float slices
pub inline fn vectorDotProduct(a: []const f32, b: []const f32) f32 {
    const Vec8 = @Vector(8, f32);
    const vec_len = (a.len / 8) * 8;
    var acc0: Vec8 = @splat(0.0);
    var acc1: Vec8 = @splat(0.0);
    const unroll16 = (a.len / 16) * 16;
    var i: usize = 0;
    while (i < unroll16) : (i += 16) {
        acc0 += @as(Vec8, a[i..][0..8].*) * @as(Vec8, b[i..][0..8].*);
        acc1 += @as(Vec8, a[i + 8 ..][0..8].*) * @as(Vec8, b[i + 8 ..][0..8].*);
    }
    while (i < vec_len) : (i += 8) {
        acc0 += @as(Vec8, a[i..][0..8].*) * @as(Vec8, b[i..][0..8].*);
    }
    var sum = @reduce(.Add, acc0 + acc1);
    while (i < a.len) : (i += 1) {
        sum += a[i] * b[i];
    }
    return sum;
}

/// AVX2 256-bit Vectorized SAXPY: dst += scale * src
pub inline fn vectorSaxpy(dst: []f32, scale: f32, src: []const f32) void {
    const Vec8 = @Vector(8, f32);
    const vec_len = (dst.len / 8) * 8;
    const s_vec: Vec8 = @splat(scale);
    var i: usize = 0;
    while (i < vec_len) : (i += 8) {
        const d: Vec8 = dst[i..][0..8].*;
        const sv: Vec8 = src[i..][0..8].*;
        dst[i..][0..8].* = d + sv * s_vec;
    }
    while (i < dst.len) : (i += 1) {
        dst[i] += scale * src[i];
    }
}

/// AVX2 256-bit Vectorized ArgMax token selector across arbitrary logit lengths (e.g. 151,936)
pub fn sampleArgmaxAvx2(logits: []const f32) u32 {
    if (logits.len == 0) return 0;
    if (logits.len < 16) {
        var best_idx: u32 = 0;
        var max_val: f32 = logits[0];
        for (logits[1..], 1..) |val, idx| {
            if (val > max_val) {
                max_val = val;
                best_idx = @truncate(idx);
            }
        }
        return best_idx;
    }

    const Vec8 = @Vector(8, f32);
    const Vec8u = @Vector(8, u32);

    var max_vals: Vec8 = logits[0..8].*;
    const base_indices: Vec8u = .{ 0, 1, 2, 3, 4, 5, 6, 7 };
    var max_indices: Vec8u = base_indices;

    const vec_len = (logits.len / 8) * 8;
    var i: usize = 8;
    while (i < vec_len) : (i += 8) {
        const v: Vec8 = logits[i..][0..8].*;
        const idx: Vec8u = @as(Vec8u, @splat(@as(u32, @truncate(i)))) + base_indices;
        const mask = v > max_vals;
        max_vals = @select(f32, mask, v, max_vals);
        max_indices = @select(u32, mask, idx, max_indices);
    }

    var best_val: f32 = max_vals[0];
    var best_idx: u32 = max_indices[0];
    inline for (1..8) |lane| {
        if (max_vals[lane] > best_val) {
            best_val = max_vals[lane];
            best_idx = max_indices[lane];
        }
    }

    while (i < logits.len) : (i += 1) {
        if (logits[i] > best_val) {
            best_val = logits[i];
            best_idx = @truncate(i);
        }
    }

    return best_idx;
}

/// Greedy argmax token selector (AVX2-accelerated)
pub fn sampleArgmax(logits: []const f32) u32 {
    return sampleArgmaxAvx2(logits);
}

/// Fast freestanding PRNG based on xorshift32 for temperature sampling
/// A zero state is a fixed point of xorshift (it would return 0 forever), so it is replaced.
pub inline fn xorshift32(state: *u32) u32 {
    var x = if (state.* == 0) 0x9E3779B9 else state.*;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    state.* = x;
    return x;
}

/// Temperature scaling and sampling from logits
pub fn sampleTemperature(logits: []const f32, temperature: f32, seed: *u32, temp_buf: []f32) u32 {
    if (temperature < 0.02 or logits.len == 0) {
        return sampleArgmax(logits);
    }

    const n = @min(logits.len, temp_buf.len);
    const inv_temp = 1.0 / temperature;
    var max_val: f32 = logits[0] * inv_temp;
    for (logits[1..n]) |l| {
        const scaled = l * inv_temp;
        if (scaled > max_val) max_val = scaled;
    }

    var sum: f32 = 0.0;
    for (logits[0..n], 0..) |l, i| {
        const p = std.math.exp(l * inv_temp - max_val);
        temp_buf[i] = p;
        sum += p;
    }

    if (sum <= 0.0) return sampleArgmax(logits);

    // Random roll between 0.0 and sum
    const rnd = @as(f32, @floatFromInt(xorshift32(seed) % 1000000)) / 1000000.0 * sum;
    var accum: f32 = 0.0;
    for (temp_buf[0..n], 0..) |p, i| {
        accum += p;
        if (accum >= rnd) return @truncate(i);
    }
    return @truncate(n - 1);
}

// ============================================================================
// 2. GIGATOKEN AVX2 SIMD & L1 CACHED TOKENIZER (ZERO REGEX, ZERO HEAP ALLOC)
// ============================================================================

pub const GigaTokenizer = struct {
    pub const CharClass = enum(u8) {
        whitespace = 0,
        letter = 1,
        digit = 2,
        punctuation = 3,
        control = 4,
        extended = 5,
    };

    pub const CHAR_CLASS_TABLE: [256]CharClass = initCharClassTable();

    fn initCharClassTable() [256]CharClass {
        var tbl: [256]CharClass = [_]CharClass{.punctuation} ** 256;
        for (0..256) |i| {
            const b: u8 = @truncate(i);
            if (b < 32) {
                if (b == ' ' or b == '\t' or b == '\r' or b == '\n') {
                    tbl[i] = .whitespace;
                } else {
                    tbl[i] = .control;
                }
            } else if (b == ' ') {
                tbl[i] = .whitespace;
            } else if ((b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or b == '_') {
                tbl[i] = .letter;
            } else if (b >= '0' and b <= '9') {
                tbl[i] = .digit;
            } else if (b >= 128) {
                tbl[i] = .extended;
            } else {
                tbl[i] = .punctuation;
            }
        }
        return tbl;
    }

    /// AVX2 32-byte SIMD vector delimiter scanner:
    /// Scans 32 bytes simultaneously to identify whitespace delimiters (' ', '\n', '\t', '\r')
    /// using vector comparison without scalar branch penalties.
    pub inline fn findNextDelimiterSimd(chunk: *const [32]u8) usize {
        const Vec32 = @Vector(32, u8);
        const v: Vec32 = chunk.*;
        const spaces: Vec32 = @splat(' ');
        const newlines: Vec32 = @splat('\n');
        const tabs: Vec32 = @splat('\t');
        const crs: Vec32 = @splat('\r');

        const is_delim = (v == spaces) | (v == newlines) | (v == tabs) | (v == crs);

        if (!@reduce(.Or, is_delim)) return 32;

        inline for (0..32) |i| {
            if (is_delim[i]) return i;
        }
        return 32;
    }

    pub inline fn fnv1a32(bytes: []const u8) u32 {
        var hash: u32 = 0x811c9dc5;
        for (bytes) |b| {
            hash = (hash ^ @as(u32, b)) *% 0x01000193;
        }
        return hash;
    }

    pub const GigaCacheEntry = struct {
        len: u8 = 0,
        word: [32]u8 = [_]u8{0} ** 32,
        token_count: u8 = 0,
        tokens: [32]u32 = [_]u32{0} ** 32,
    };

    pub const CACHE_CAPACITY = 1024;
    pub var global_token_cache: [CACHE_CAPACITY]GigaCacheEntry = [_]GigaCacheEntry{.{}} ** CACHE_CAPACITY;

    pub fn clearCache() void {
        @memset(std.mem.asBytes(&global_token_cache), 0);
    }

    pub const GigaTokenMetrics = struct {
        token_count: usize,
        bytes_processed: usize,
        cache_hits: usize,
        cache_misses: usize,
        hit_ratio_percent: f32,
        total_cycles: u64,
        throughput_mb_s: f32,
        throughput_gb_s: f32,
    };

    /// Encodes text with full performance telemetry, AVX2 SIMD boundary scanning, and L1 cache lookups
    pub fn encodeWithMetrics(text: []const u8, out_tokens: []u32) struct { tokens: []const u32, metrics: GigaTokenMetrics } {
        const t_start = cpuid_mod.CpuFeatures.rdtsc();

        var token_count: usize = 0;
        var cursor: usize = 0;
        var cache_hits: usize = 0;
        var cache_misses: usize = 0;

        while (cursor < text.len and token_count < out_tokens.len) {
            // 1. Identify chunk
            var chunk_len: usize = 0;
            var direct_vocab_id: ?u32 = null;

            // Check compound/multi-char vocabulary words first
            for (ByteTokenizer.COMMON_VOCAB) |vocab_entry| {
                if (vocab_entry.word.len > 1 and text.len - cursor >= vocab_entry.word.len and
                    std.mem.eql(u8, text[cursor .. cursor + vocab_entry.word.len], vocab_entry.word))
                {
                    chunk_len = vocab_entry.word.len;
                    direct_vocab_id = vocab_entry.id;
                    break;
                }
            }

            if (chunk_len == 0) {
                // Character-class / delimiter boundary chunking
                const b = text[cursor];
                const cls = CHAR_CLASS_TABLE[b];

                if (cls == .whitespace) {
                    if (b == ' ') {
                        chunk_len = 1;
                        direct_vocab_id = 259;
                    } else if (b == '\n') {
                        chunk_len = 1;
                        direct_vocab_id = 260;
                    } else {
                        chunk_len = 1;
                    }
                } else if (cls == .letter) {
                    // If remaining text >= 32, use AVX2 SIMD delimiter scan to accelerate boundary detection
                    if (text.len - cursor >= 32) {
                        const d_idx = findNextDelimiterSimd(text[cursor..][0..32]);
                        if (d_idx < 32 and d_idx > 0) {
                            var all_letters = true;
                            var k: usize = 1;
                            while (k < d_idx) : (k += 1) {
                                if (CHAR_CLASS_TABLE[text[cursor + k]] != .letter) {
                                    all_letters = false;
                                    break;
                                }
                            }
                            if (all_letters) {
                                chunk_len = d_idx;
                            }
                        }
                    }
                    if (chunk_len == 0) {
                        var end = cursor + 1;
                        const max_end = @min(cursor + 32, text.len);
                        while (end < max_end and CHAR_CLASS_TABLE[text[end]] == .letter) : (end += 1) {}
                        chunk_len = end - cursor;
                    }
                } else if (cls == .digit) {
                    var end = cursor + 1;
                    const max_end = @min(cursor + 32, text.len);
                    while (end < max_end and CHAR_CLASS_TABLE[text[end]] == .digit) : (end += 1) {}
                    chunk_len = end - cursor;
                } else if (cls == .extended) {
                    var utf8_len: usize = 1;
                    if (b & 0xE0 == 0xC0) utf8_len = 2;
                    if (b & 0xF0 == 0xE0) utf8_len = 3;
                    if (b & 0xF8 == 0xF0) utf8_len = 4;
                    chunk_len = @min(utf8_len, text.len - cursor);
                } else {
                    chunk_len = 1;
                }
            }

            const chunk = text[cursor .. cursor + chunk_len];

            // 2. Direct-Mapped L1 Cache Lookup
            const hash = fnv1a32(chunk);
            const slot = hash % CACHE_CAPACITY;
            const entry = &global_token_cache[slot];

            if (entry.len == chunk.len and std.mem.eql(u8, entry.word[0..entry.len], chunk)) {
                // CACHE HIT!
                cache_hits += 1;
                const copy_cnt = @min(@as(usize, entry.token_count), out_tokens.len - token_count);
                for (entry.tokens[0..copy_cnt]) |t| {
                    out_tokens[token_count] = t;
                    token_count += 1;
                }
            } else {
                // CACHE MISS: resolve token(s)
                cache_misses += 1;
                var res_tokens: [32]u32 = undefined;
                var res_len: usize = 0;

                if (direct_vocab_id) |vid| {
                    res_tokens[0] = vid;
                    res_len = 1;
                } else {
                    // Check if full chunk matches any entry in COMMON_VOCAB
                    var vocab_match = false;
                    for (ByteTokenizer.COMMON_VOCAB) |vocab_entry| {
                        if (std.mem.eql(u8, chunk, vocab_entry.word)) {
                            res_tokens[0] = vocab_entry.id;
                            res_len = 1;
                            vocab_match = true;
                            break;
                        }
                    }

                    if (!vocab_match) {
                        // Fall back to byte-level token emission
                        for (chunk) |byte_val| {
                            if (res_len < 32) {
                                res_tokens[res_len] = ByteTokenizer.BYTE_OFFSET + @as(u32, byte_val);
                                res_len += 1;
                            }
                        }
                    }
                }

                // Populate L1 Cache Entry
                entry.len = @truncate(chunk.len);
                @memcpy(entry.word[0..chunk.len], chunk);
                entry.token_count = @truncate(res_len);
                for (0..res_len) |idx| {
                    entry.tokens[idx] = res_tokens[idx];
                }

                // Emit into out_tokens
                const copy_cnt = @min(res_len, out_tokens.len - token_count);
                for (res_tokens[0..copy_cnt]) |t| {
                    out_tokens[token_count] = t;
                    token_count += 1;
                }
            }

            cursor += chunk_len;
        }

        const elapsed_cycles = cpuid_mod.CpuFeatures.rdtsc() -% t_start;
        const total_events = cache_hits + cache_misses;
        const hit_ratio = if (total_events > 0)
            (@as(f32, @floatFromInt(cache_hits)) / @as(f32, @floatFromInt(total_events))) * 100.0
        else
            0.0;

        // Measured TSC rate, not an assumed 3 GHz (0 when the rate is unknown)
        const mb_s = cpuid_mod.CpuFeatures.perSecond(text.len, elapsed_cycles) / (1024.0 * 1024.0);
        const gb_s = mb_s / 1024.0;

        return .{
            .tokens = out_tokens[0..token_count],
            .metrics = .{
                .token_count = token_count,
                .bytes_processed = text.len,
                .cache_hits = cache_hits,
                .cache_misses = cache_misses,
                .hit_ratio_percent = hit_ratio,
                .total_cycles = elapsed_cycles,
                .throughput_mb_s = mb_s,
                .throughput_gb_s = gb_s,
            },
        };
    }

    /// Fast token encoding returning token slice
    pub fn encode(text: []const u8, out_tokens: []u32) []const u32 {
        const res = encodeWithMetrics(text, out_tokens);
        return res.tokens;
    }
};

// ============================================================================
// 3. FREESTANDING BYTE-FALLBACK & VOCAB TOKENIZER (BACKWARD COMPATIBLE)
// ============================================================================

pub const ByteTokenizer = struct {
    pub const TOKEN_UNK: u32 = 0;
    pub const TOKEN_BOS: u32 = 1;
    pub const TOKEN_EOS: u32 = 2;
    pub const QWEN2_EOS: u32 = 151643; // <|im_end|>
    pub const BYTE_OFFSET: u32 = 3;

    pub const VocabWord = struct {
        id: u32,
        word: []const u8,
    };

    pub const COMMON_VOCAB: [16]VocabWord = .{
        .{ .id = 259, .word = " " },
        .{ .id = 260, .word = "\n" },
        .{ .id = 261, .word = "KaOS" }, // vocabulary entry: keep the original text (token 261)
        .{ .id = 262, .word = "VRAM" },
        .{ .id = 263, .word = "Ring 0" },
        .{ .id = 264, .word = "inference" },
        .{ .id = 265, .word = "bare-metal" },
        .{ .id = 266, .word = "transformer" },
        .{ .id = 267, .word = "token" },
        .{ .id = 268, .word = "cycles" },
        .{ .id = 269, .word = "TPS" },
        .{ .id = 270, .word = "quant" },
        .{ .id = 271, .word = " weights" },
        .{ .id = 272, .word = "model" },
        .{ .id = 273, .word = "zero-alloc" },
        .{ .id = 274, .word = "ready" },
    };

    /// Encodes UTF-8 text using the AVX2 GigaTokenizer with L1 cache and zero heap allocation
    pub fn encode(text: []const u8, out_tokens: []u32) []const u32 {
        return GigaTokenizer.encode(text, out_tokens);
    }

    /// Decodes a single token ID into a string buffer
    pub fn decodeToken(token_id: u32, out_buf: []u8) []const u8 {
        if (vram_mod.Qwen2Vocab.token_count > 0) {
            if (vram_mod.Qwen2Vocab.isEos(token_id)) {
                const s = "</s>";
                const copy_len = @min(s.len, out_buf.len);
                @memcpy(out_buf[0..copy_len], s[0..copy_len]);
                return out_buf[0..copy_len];
            }
            if (token_id < vram_mod.Qwen2Vocab.token_count) {
                const n_decoded = vram_mod.Qwen2Vocab.decodeTokenBytes(token_id, out_buf);
                return out_buf[0..n_decoded];
            }
        }

        if (token_id == TOKEN_UNK) {
            const s = "<unk>";
            const copy_len = @min(s.len, out_buf.len);
            @memcpy(out_buf[0..copy_len], s[0..copy_len]);
            return out_buf[0..copy_len];
        } else if (token_id == TOKEN_BOS) {
            const s = "<s>";
            const copy_len = @min(s.len, out_buf.len);
            @memcpy(out_buf[0..copy_len], s[0..copy_len]);
            return out_buf[0..copy_len];
        } else if (token_id == TOKEN_EOS or token_id == QWEN2_EOS) {
            const s = "</s>";
            const copy_len = @min(s.len, out_buf.len);
            @memcpy(out_buf[0..copy_len], s[0..copy_len]);
            return out_buf[0..copy_len];
        } else if (token_id >= BYTE_OFFSET and token_id < BYTE_OFFSET + 256) {
            if (out_buf.len > 0) {
                out_buf[0] = @truncate(token_id - BYTE_OFFSET);
                return out_buf[0..1];
            }
            return out_buf[0..0];
        } else {
            for (COMMON_VOCAB) |entry| {
                if (entry.id == token_id) {
                    const copy_len = @min(entry.word.len, out_buf.len);
                    @memcpy(out_buf[0..copy_len], entry.word[0..copy_len]);
                    return out_buf[0..copy_len];
                }
            }
            const s = " ";
            const copy_len = @min(s.len, out_buf.len);
            @memcpy(out_buf[0..copy_len], s[0..copy_len]);
            return out_buf[0..copy_len];
        }
    }

    /// Decodes a sequence of tokens into UTF-8 text
    pub fn decode(tokens: []const u32, out_str: []u8) []const u8 {
        var str_len: usize = 0;
        var token_buf: [128]u8 = undefined;

        for (tokens) |tok| {
            if (vram_mod.Qwen2Vocab.token_count > 0) {
                if (vram_mod.Qwen2Vocab.isEos(tok) or tok == QWEN2_EOS) break;
            } else {
                if (tok == TOKEN_EOS or tok == QWEN2_EOS) break;
            }
            const piece = decodeToken(tok, &token_buf);
            if (str_len + piece.len > out_str.len) break;
            @memcpy(out_str[str_len .. str_len + piece.len], piece);
            str_len += piece.len;
        }

        return out_str[0..str_len];
    }
};

// ============================================================================
// 3. MODEL TENSOR WEIGHT LAYOUT (WEIGHTS SLAB OFFSETS)
// ============================================================================

pub const LayerOffsets = struct {
    attn_norm: usize,
    wq: usize,
    wk: usize,
    wv: usize,
    wo: usize,
    ffn_norm: usize,
    w_gate: usize,
    w_up: usize,
    w_down: usize,
};

pub const ModelOffsets = struct {
    config: vram_mod.TransformerConfig,
    embed_tokens: usize,
    layers: [MAX_LAYERS]LayerOffsets = undefined,
    final_norm: usize,
    lm_head: usize,
    total_weights_bytes: usize,

    pub const MAX_LAYERS: usize = 64;

    /// Computes deterministic byte offsets for all model tensors in Weights Slab. Configs with
    /// more layers than the table holds are rejected: the forward pass iterates n_layers, so a
    /// silently truncated table would be indexed past its end.
    pub fn compute(cfg: vram_mod.TransformerConfig) error{TooManyLayers}!ModelOffsets {
        if (cfg.n_layers > MAX_LAYERS) return error.TooManyLayers;
        var layout = ModelOffsets{
            .config = cfg,
            .embed_tokens = 0,
            .final_norm = 0,
            .lm_head = 0,
            .total_weights_bytes = 0,
        };

        var cur: usize = 0;
        const b_per_param = cfg.quant.bitsPerWeight() / 8.0;

        // 1. Embeddings: [vocab_size, d_model]
        const embed_params = @as(f64, @floatFromInt(cfg.vocab_size)) * @as(f64, @floatFromInt(cfg.d_model));
        layout.embed_tokens = cur;
        cur += std.mem.alignForward(usize, @intFromFloat(embed_params * b_per_param), 64);

        // 2. Transformer Layers
        const d_kv = cfg.n_kv_heads * cfg.d_head;
        const n_layers = cfg.n_layers;

        var l: u32 = 0;
        while (l < n_layers) : (l += 1) {
            // Attention Norm: [d_model] FP32 weights
            layout.layers[l].attn_norm = cur;
            cur += std.mem.alignForward(usize, cfg.d_model * @sizeOf(f32), 64);

            // WQ: [d_model, n_heads * d_head]
            const wq_params = @as(f64, @floatFromInt(cfg.d_model)) * @as(f64, @floatFromInt(cfg.n_heads * cfg.d_head));
            layout.layers[l].wq = cur;
            cur += std.mem.alignForward(usize, @intFromFloat(wq_params * b_per_param), 64);

            // WK: [d_model, d_kv]
            const wk_params = @as(f64, @floatFromInt(cfg.d_model)) * @as(f64, @floatFromInt(d_kv));
            layout.layers[l].wk = cur;
            cur += std.mem.alignForward(usize, @intFromFloat(wk_params * b_per_param), 64);

            // WV: [d_model, d_kv]
            layout.layers[l].wv = cur;
            cur += std.mem.alignForward(usize, @intFromFloat(wk_params * b_per_param), 64);

            // WO: [n_heads * d_head, d_model]
            layout.layers[l].wo = cur;
            cur += std.mem.alignForward(usize, @intFromFloat(wq_params * b_per_param), 64);

            // FFN Norm: [d_model] FP32 weights
            layout.layers[l].ffn_norm = cur;
            cur += std.mem.alignForward(usize, cfg.d_model * @sizeOf(f32), 64);

            // Gate: [d_model, d_ffn]
            const gate_params = @as(f64, @floatFromInt(cfg.d_model)) * @as(f64, @floatFromInt(cfg.d_ffn));
            layout.layers[l].w_gate = cur;
            cur += std.mem.alignForward(usize, @intFromFloat(gate_params * b_per_param), 64);

            // Up: [d_model, d_ffn]
            layout.layers[l].w_up = cur;
            cur += std.mem.alignForward(usize, @intFromFloat(gate_params * b_per_param), 64);

            // Down: [d_ffn, d_model]
            layout.layers[l].w_down = cur;
            cur += std.mem.alignForward(usize, @intFromFloat(gate_params * b_per_param), 64);
        }

        // 3. Final RMSNorm: [d_model] FP32
        layout.final_norm = cur;
        cur += std.mem.alignForward(usize, cfg.d_model * @sizeOf(f32), 64);

        // 4. LM Head: [d_model, vocab_size]
        layout.lm_head = cur;
        cur += std.mem.alignForward(usize, @intFromFloat(embed_params * b_per_param), 64);

        layout.total_weights_bytes = cur;
        return layout;
    }
};

// ============================================================================
// 3. SCRATCHPAD ACTIVATION BUFFER LAYOUT (ZERO-ALLOCATION IN-VRAM BUFFERS)
// ============================================================================

pub const ActivationBuffers = struct {
    x_residual: usize, // [d_model] f32
    x_norm: usize, // [d_model] f32
    q: usize, // [n_heads * d_head] f32
    k: usize, // [n_kv_heads * d_head] f32
    v: usize, // [n_kv_heads * d_head] f32
    attn_scores: usize, // [max_context_len] f32
    attn_out: usize, // [d_model] f32
    ffn_gate: usize, // [d_ffn] f32
    ffn_up: usize, // [d_ffn] f32
    ffn_out: usize, // [d_model] f32
    logits: usize, // [vocab_size] f32
    sample_probs: usize, // [vocab_size] f32
    total_bytes: usize,

    pub fn compute(base_offset: usize, cfg: vram_mod.TransformerConfig) ActivationBuffers {
        var cur = base_offset;

        const x_res = cur;
        cur += std.mem.alignForward(usize, cfg.d_model * @sizeOf(f32), 64);

        const x_nm = cur;
        cur += std.mem.alignForward(usize, cfg.d_model * @sizeOf(f32), 64);

        const q_off = cur;
        cur += std.mem.alignForward(usize, cfg.n_heads * cfg.d_head * @sizeOf(f32), 64);

        const k_off = cur;
        cur += std.mem.alignForward(usize, cfg.n_kv_heads * cfg.d_head * @sizeOf(f32), 64);

        const v_off = cur;
        cur += std.mem.alignForward(usize, cfg.n_kv_heads * cfg.d_head * @sizeOf(f32), 64);

        const scores_off = cur;
        cur += std.mem.alignForward(usize, cfg.max_context_len * @sizeOf(f32), 64);

        const attn_o = cur;
        cur += std.mem.alignForward(usize, cfg.d_model * @sizeOf(f32), 64);

        const ffn_g = cur;
        cur += std.mem.alignForward(usize, cfg.d_ffn * @sizeOf(f32), 64);

        const ffn_u = cur;
        cur += std.mem.alignForward(usize, cfg.d_ffn * @sizeOf(f32), 64);

        const ffn_o = cur;
        cur += std.mem.alignForward(usize, cfg.d_model * @sizeOf(f32), 64);

        const log_off = cur;
        cur += std.mem.alignForward(usize, cfg.vocab_size * @sizeOf(f32), 64);

        const smp_off = cur;
        cur += std.mem.alignForward(usize, cfg.vocab_size * @sizeOf(f32), 64);

        return .{
            .x_residual = x_res,
            .x_norm = x_nm,
            .q = q_off,
            .k = k_off,
            .v = v_off,
            .attn_scores = scores_off,
            .attn_out = attn_o,
            .ffn_gate = ffn_g,
            .ffn_up = ffn_u,
            .ffn_out = ffn_o,
            .logits = log_off,
            .sample_probs = smp_off,
            .total_bytes = cur - base_offset,
        };
    }
};

// ============================================================================
// 4. BARE-VRAM MATRIX MULTIPLICATION KERNELS
// ============================================================================

/// AVX2 256-bit Vectorized Matrix-Vector Multiplication: y = W * x
/// Processes 8 floating-point Multiply-Accumulates per cycle in AVX2 vector registers
pub fn matmulF32(
    vram: *vram_mod.VramEngine,
    w_offset: usize,
    x_offset: usize,
    y_offset: usize,
    rows: usize,
    cols: usize,
) !void {
    const w_bytes = try vram.getSlice(w_offset, rows * cols * @sizeOf(f32));
    const x_bytes = try vram.getSlice(x_offset, cols * @sizeOf(f32));
    const y_bytes = try vram.getSlice(y_offset, rows * @sizeOf(f32));

    const w: []const f32 = try vram_mod.asF32(w_bytes);
    const x: []const f32 = try vram_mod.asF32(x_bytes);
    const y: []f32 = try vram_mod.asF32(y_bytes);

    const Vec8 = @Vector(8, f32);
    const unroll = 4;
    const block_size = unroll * 8;
    const block_cols = (cols / block_size) * block_size;
    const vec_cols = (cols / 8) * 8;

    var r: usize = 0;
    while (r < rows) : (r += 1) {
        const row_w = w[r * cols .. (r + 1) * cols];
        var acc0: Vec8 = @splat(0.0);
        var acc1: Vec8 = @splat(0.0);
        var acc2: Vec8 = @splat(0.0);
        var acc3: Vec8 = @splat(0.0);

        var c: usize = 0;
        while (c < block_cols) : (c += block_size) {
            acc0 += @as(Vec8, row_w[c..][0..8].*) * @as(Vec8, x[c..][0..8].*);
            acc1 += @as(Vec8, row_w[c + 8 ..][0..8].*) * @as(Vec8, x[c + 8 ..][0..8].*);
            acc2 += @as(Vec8, row_w[c + 16 ..][0..8].*) * @as(Vec8, x[c + 16 ..][0..8].*);
            acc3 += @as(Vec8, row_w[c + 24 ..][0..8].*) * @as(Vec8, x[c + 24 ..][0..8].*);
        }

        while (c < vec_cols) : (c += 8) {
            acc0 += @as(Vec8, row_w[c..][0..8].*) * @as(Vec8, x[c..][0..8].*);
        }

        var dot = @reduce(.Add, (acc0 + acc1) + (acc2 + acc3));

        while (c < cols) : (c += 1) {
            dot += row_w[c] * x[c];
        }

        y[r] = dot;
    }
}

/// Fused Dual Matrix-Vector Multiplication: y0 = W0 * x, y1 = W1 * x
/// Loads x vector once into AVX2 registers and computes two linear projections simultaneously,
/// cutting memory bandwidth in half for WK/WV and SwiGLU Gate/Up projections.
pub fn matmulF32Fused2(
    vram: *vram_mod.VramEngine,
    w0_offset: usize,
    w1_offset: usize,
    x_offset: usize,
    y0_offset: usize,
    y1_offset: usize,
    rows: usize,
    cols: usize,
) !void {
    const w0_bytes = try vram.getSlice(w0_offset, rows * cols * @sizeOf(f32));
    const w1_bytes = try vram.getSlice(w1_offset, rows * cols * @sizeOf(f32));
    const x_bytes = try vram.getSlice(x_offset, cols * @sizeOf(f32));
    const y0_bytes = try vram.getSlice(y0_offset, rows * @sizeOf(f32));
    const y1_bytes = try vram.getSlice(y1_offset, rows * @sizeOf(f32));

    const w0: []const f32 = try vram_mod.asF32(w0_bytes);
    const w1: []const f32 = try vram_mod.asF32(w1_bytes);
    const x: []const f32 = try vram_mod.asF32(x_bytes);
    const y0: []f32 = try vram_mod.asF32(y0_bytes);
    const y1: []f32 = try vram_mod.asF32(y1_bytes);

    const Vec8 = @Vector(8, f32);
    const vec_stride = 8;
    const vec_cols = (cols / vec_stride) * vec_stride;

    var r: usize = 0;
    while (r < rows) : (r += 1) {
        const row_w0 = w0[r * cols .. (r + 1) * cols];
        const row_w1 = w1[r * cols .. (r + 1) * cols];
        var acc0: Vec8 = @splat(0.0);
        var acc1: Vec8 = @splat(0.0);

        var c: usize = 0;
        while (c < vec_cols) : (c += vec_stride) {
            const xv: Vec8 = x[c..][0..vec_stride].*;
            const wv0: Vec8 = row_w0[c..][0..vec_stride].*;
            const wv1: Vec8 = row_w1[c..][0..vec_stride].*;
            acc0 += wv0 * xv;
            acc1 += wv1 * xv;
        }

        var dot0 = @reduce(.Add, acc0);
        var dot1 = @reduce(.Add, acc1);

        while (c < cols) : (c += 1) {
            const xv = x[c];
            dot0 += row_w0[c] * xv;
            dot1 += row_w1[c] * xv;
        }

        y0[r] = dot0;
        y1[r] = dot1;
    }
}

/// Fused Triple Matrix-Vector Multiplication: y0 = W0 * x, y1 = W1 * x, y2 = W2 * x
/// Loads x vector once into AVX2 registers and computes Q, K, V projections simultaneously for MHA.
pub fn matmulF32Fused3(
    vram: *vram_mod.VramEngine,
    w0_offset: usize,
    w1_offset: usize,
    w2_offset: usize,
    x_offset: usize,
    y0_offset: usize,
    y1_offset: usize,
    y2_offset: usize,
    rows: usize,
    cols: usize,
) !void {
    const w0_bytes = try vram.getSlice(w0_offset, rows * cols * @sizeOf(f32));
    const w1_bytes = try vram.getSlice(w1_offset, rows * cols * @sizeOf(f32));
    const w2_bytes = try vram.getSlice(w2_offset, rows * cols * @sizeOf(f32));
    const x_bytes = try vram.getSlice(x_offset, cols * @sizeOf(f32));
    const y0_bytes = try vram.getSlice(y0_offset, rows * @sizeOf(f32));
    const y1_bytes = try vram.getSlice(y1_offset, rows * @sizeOf(f32));
    const y2_bytes = try vram.getSlice(y2_offset, rows * @sizeOf(f32));

    const w0: []const f32 = try vram_mod.asF32(w0_bytes);
    const w1: []const f32 = try vram_mod.asF32(w1_bytes);
    const w2: []const f32 = try vram_mod.asF32(w2_bytes);
    const x: []const f32 = try vram_mod.asF32(x_bytes);
    const y0: []f32 = try vram_mod.asF32(y0_bytes);
    const y1: []f32 = try vram_mod.asF32(y1_bytes);
    const y2: []f32 = try vram_mod.asF32(y2_bytes);

    const Vec8 = @Vector(8, f32);
    const vec_stride = 8;
    const vec_cols = (cols / vec_stride) * vec_stride;

    var r: usize = 0;
    while (r < rows) : (r += 1) {
        const row_w0 = w0[r * cols .. (r + 1) * cols];
        const row_w1 = w1[r * cols .. (r + 1) * cols];
        const row_w2 = w2[r * cols .. (r + 1) * cols];
        var acc0: Vec8 = @splat(0.0);
        var acc1: Vec8 = @splat(0.0);
        var acc2: Vec8 = @splat(0.0);

        var c: usize = 0;
        while (c < vec_cols) : (c += vec_stride) {
            const xv: Vec8 = x[c..][0..vec_stride].*;
            const wv0: Vec8 = row_w0[c..][0..vec_stride].*;
            const wv1: Vec8 = row_w1[c..][0..vec_stride].*;
            const wv2: Vec8 = row_w2[c..][0..vec_stride].*;
            acc0 += wv0 * xv;
            acc1 += wv1 * xv;
            acc2 += wv2 * xv;
        }

        var dot0 = @reduce(.Add, acc0);
        var dot1 = @reduce(.Add, acc1);
        var dot2 = @reduce(.Add, acc2);

        while (c < cols) : (c += 1) {
            const xv = x[c];
            dot0 += row_w0[c] * xv;
            dot1 += row_w1[c] * xv;
            dot2 += row_w2[c] * xv;
        }

        y0[r] = dot0;
        y1[r] = dot1;
        y2[r] = dot2;
    }
}

/// BitNet 1.58b Ternary Matrix-Vector Multiplication: y = (W_ternary * x) * scale
/// Weights are packed 4 weights per byte: 00 = 0, 01 = +1, 10 = -1
/// Eliminates floating-point multipliers: executes via pure integer addition and subtraction!
pub fn matmulBitNet158(
    vram: *vram_mod.VramEngine,
    w_offset: usize,
    x_offset: usize,
    y_offset: usize,
    rows: usize,
    cols: usize,
    scale: f32,
) !void {
    const bytes_per_row = (cols + 3) / 4;
    const w_bytes = try vram.getSlice(w_offset, rows * bytes_per_row);
    const x_bytes = try vram.getSlice(x_offset, cols * @sizeOf(f32));
    const y_bytes = try vram.getSlice(y_offset, rows * @sizeOf(f32));

    const x: []const f32 = try vram_mod.asF32(x_bytes);
    const y: []f32 = try vram_mod.asF32(y_bytes);

    const full_blocks = cols / 4;

    var r: usize = 0;
    while (r < rows) : (r += 1) {
        var dot: f32 = 0.0;
        const row_start = r * bytes_per_row;

        var b_idx: usize = 0;
        while (b_idx < full_blocks) : (b_idx += 1) {
            const byte = w_bytes[row_start + b_idx];
            const base_c = b_idx * 4;

            const c0 = byte & 0x03;
            if (c0 == 1) dot += x[base_c] else if (c0 == 2) dot -= x[base_c];

            const c1 = (byte >> 2) & 0x03;
            if (c1 == 1) dot += x[base_c + 1] else if (c1 == 2) dot -= x[base_c + 1];

            const c2 = (byte >> 4) & 0x03;
            if (c2 == 1) dot += x[base_c + 2] else if (c2 == 2) dot -= x[base_c + 2];

            const c3 = (byte >> 6) & 0x03;
            if (c3 == 1) dot += x[base_c + 3] else if (c3 == 2) dot -= x[base_c + 3];
        }

        var c = full_blocks * 4;
        if (c < cols) {
            const byte = w_bytes[row_start + full_blocks];
            var shift: u3 = 0;
            while (c < cols) : (c += 1) {
                const code = (byte >> shift) & 0x03;
                if (code == 1) dot += x[c] else if (code == 2) dot -= x[c];
                shift +%= 2;
            }
        }

        y[r] = dot * scale;
    }
}

pub const BlockQ4_0 = extern struct {
    d: f16,
    qs: [16]u8,
};

pub const QK4_0: usize = 32;

/// AVX2 256-bit Vectorized Q4_0 Matrix-Vector Multiplication: y = W_q4_0 * x
/// Directly processes 4-bit block-quantized weights (18 bytes per 32 weights).
/// Cuts memory bandwidth traffic by 7.11x over FP32, maximizing throughput on bare silicon!
pub fn matmulQ4_0(
    vram: *vram_mod.VramEngine,
    w_offset: usize,
    x_offset: usize,
    y_offset: usize,
    rows: usize,
    cols: usize,
) !void {
    const blocks_per_row = (cols + QK4_0 - 1) / QK4_0;
    const row_bytes = blocks_per_row * @sizeOf(BlockQ4_0);

    const w_bytes = try vram.getSlice(w_offset, rows * row_bytes);
    const x_bytes = try vram.getSlice(x_offset, cols * @sizeOf(f32));
    const y_bytes = try vram.getSlice(y_offset, rows * @sizeOf(f32));

    const x: []const f32 = try vram_mod.asF32(x_bytes);
    const y: []f32 = try vram_mod.asF32(y_bytes);

    const Vec8 = @Vector(8, f32);

    var r: usize = 0;
    while (r < rows) : (r += 1) {
        var row_sum: f32 = 0.0;
        const row_start = r * row_bytes;

        var b: usize = 0;
        while (b < blocks_per_row) : (b += 1) {
            const block_off = row_start + (b * @sizeOf(BlockQ4_0));
            const block = std.mem.bytesToValue(BlockQ4_0, w_bytes[block_off..][0..@sizeOf(BlockQ4_0)]);
            const d: f32 = @floatCast(block.d);

            const col_base = b * QK4_0;
            if (col_base + QK4_0 <= cols) {
                var w0: [8]f32 = undefined;
                var w1: [8]f32 = undefined;
                var w2: [8]f32 = undefined;
                var w3: [8]f32 = undefined;

                inline for (0..8) |i| {
                    w0[i] = @as(f32, @floatFromInt(@as(i8, @intCast(block.qs[i] & 0x0F)) - 8));
                    w1[i] = @as(f32, @floatFromInt(@as(i8, @intCast(block.qs[8 + i] & 0x0F)) - 8));
                    w2[i] = @as(f32, @floatFromInt(@as(i8, @intCast(block.qs[i] >> 4)) - 8));
                    w3[i] = @as(f32, @floatFromInt(@as(i8, @intCast(block.qs[8 + i] >> 4)) - 8));
                }

                const wv0: Vec8 = w0;
                const wv1: Vec8 = w1;
                const wv2: Vec8 = w2;
                const wv3: Vec8 = w3;

                const xv0: Vec8 = x[col_base..][0..8].*;
                const xv1: Vec8 = x[col_base + 8 ..][0..8].*;
                const xv2: Vec8 = x[col_base + 16 ..][0..8].*;
                const xv3: Vec8 = x[col_base + 24 ..][0..8].*;

                const acc01 = wv0 * xv0 + wv1 * xv1;
                const acc23 = wv2 * xv2 + wv3 * xv3;
                const acc = acc01 + acc23;

                row_sum += @reduce(.Add, acc) * d;
            } else {
                var i: usize = 0;
                var b_dot: f32 = 0.0;
                while (col_base + i < cols) : (i += 1) {
                    const q: i8 = if (i < 16)
                        @as(i8, @intCast(block.qs[i] & 0x0F)) - 8
                    else
                        @as(i8, @intCast(block.qs[i - 16] >> 4)) - 8;
                    b_dot += @as(f32, @floatFromInt(q)) * x[col_base + i];
                }
                row_sum += b_dot * d;
            }
        }

        y[r] = row_sum;
    }
}

pub const BlockQ8_0 = extern struct {
    d: f16,
    qs: [32]i8,
};

pub const QK8_0: usize = 32;

/// AVX2 256-bit Vectorized Q8_0 Matrix-Vector Multiplication: y = W_q8_0 * x
/// Directly processes 8-bit block-quantized weights (34 bytes per 32 weights).
/// Provides high dynamic range and near-lossless INT8 precision on bare silicon!
pub fn matmulQ8_0(
    vram: *vram_mod.VramEngine,
    w_offset: usize,
    x_offset: usize,
    y_offset: usize,
    rows: usize,
    cols: usize,
) !void {
    const blocks_per_row = (cols + QK8_0 - 1) / QK8_0;
    const row_bytes = blocks_per_row * @sizeOf(BlockQ8_0);

    const w_bytes = try vram.getSlice(w_offset, rows * row_bytes);
    const x_bytes = try vram.getSlice(x_offset, cols * @sizeOf(f32));
    const y_bytes = try vram.getSlice(y_offset, rows * @sizeOf(f32));

    const x: []const f32 = try vram_mod.asF32(x_bytes);
    const y: []f32 = try vram_mod.asF32(y_bytes);

    const Vec8 = @Vector(8, f32);

    var r: usize = 0;
    while (r < rows) : (r += 1) {
        var row_sum: f32 = 0.0;
        const row_start = r * row_bytes;

        var b: usize = 0;
        while (b < blocks_per_row) : (b += 1) {
            const block_off = row_start + (b * @sizeOf(BlockQ8_0));
            const block = std.mem.bytesToValue(BlockQ8_0, w_bytes[block_off..][0..@sizeOf(BlockQ8_0)]);
            const d: f32 = @floatCast(block.d);

            const col_base = b * QK8_0;
            if (col_base + QK8_0 <= cols) {
                var w0: [8]f32 = undefined;
                var w1: [8]f32 = undefined;
                var w2: [8]f32 = undefined;
                var w3: [8]f32 = undefined;

                inline for (0..8) |i| {
                    w0[i] = @as(f32, @floatFromInt(block.qs[i]));
                    w1[i] = @as(f32, @floatFromInt(block.qs[8 + i]));
                    w2[i] = @as(f32, @floatFromInt(block.qs[16 + i]));
                    w3[i] = @as(f32, @floatFromInt(block.qs[24 + i]));
                }

                const wv0: Vec8 = w0;
                const wv1: Vec8 = w1;
                const wv2: Vec8 = w2;
                const wv3: Vec8 = w3;

                const xv0: Vec8 = x[col_base..][0..8].*;
                const xv1: Vec8 = x[col_base + 8 ..][0..8].*;
                const xv2: Vec8 = x[col_base + 16 ..][0..8].*;
                const xv3: Vec8 = x[col_base + 24 ..][0..8].*;

                const acc01 = wv0 * xv0 + wv1 * xv1;
                const acc23 = wv2 * xv2 + wv3 * xv3;
                const acc = acc01 + acc23;

                row_sum += @reduce(.Add, acc) * d;
            } else {
                var i: usize = 0;
                while (col_base + i < cols) : (i += 1) {
                    const q_f = @as(f32, @floatFromInt(block.qs[i]));
                    row_sum += q_f * d * x[col_base + i];
                }
            }
        }

        y[r] = row_sum;
    }
}

/// AVX2 256-bit Vectorized IEEE 754 Half-Precision (FP16) Matrix-Vector Multiplication: y = W_fp16 * x
/// Direct hardware alignment with NVIDIA Volta CMP 100-210 HBM2 memory architecture.
pub fn matmulF16(
    vram: *vram_mod.VramEngine,
    w_offset: usize,
    x_offset: usize,
    y_offset: usize,
    rows: usize,
    cols: usize,
) !void {
    const w_bytes = try vram.getSlice(w_offset, rows * cols * @sizeOf(f16));
    const x_bytes = try vram.getSlice(x_offset, cols * @sizeOf(f32));
    const y_bytes = try vram.getSlice(y_offset, rows * @sizeOf(f32));

    const x: []const f32 = try vram_mod.asF32(x_bytes);
    const y: []f32 = try vram_mod.asF32(y_bytes);

    const Vec8 = @Vector(8, f32);
    const vec_stride: usize = 8;
    const vec_cols = (cols / vec_stride) * vec_stride;

    var r: usize = 0;
    while (r < rows) : (r += 1) {
        var acc: Vec8 = @splat(0.0);
        const row_off = r * cols * @sizeOf(f16);
        const row_slice = w_bytes[row_off .. row_off + cols * @sizeOf(f16)];

        var c: usize = 0;
        while (c < vec_cols) : (c += vec_stride) {
            var w_arr: [8]f32 = undefined;
            inline for (0..8) |i| {
                const f16_val = std.mem.bytesToValue(f16, row_slice[(c + i) * @sizeOf(f16) .. (c + i + 1) * @sizeOf(f16)]);
                w_arr[i] = @floatCast(f16_val);
            }
            const wv: Vec8 = w_arr;
            const xv: Vec8 = x[c..][0..vec_stride].*;
            acc += wv * xv;
        }

        var row_sum = @reduce(.Add, acc);
        while (c < cols) : (c += 1) {
            const f16_val = std.mem.bytesToValue(f16, row_slice[c * @sizeOf(f16) .. (c + 1) * @sizeOf(f16)]);
            row_sum += @as(f32, @floatCast(f16_val)) * x[c];
        }

        y[r] = row_sum;
    }
}

// ============================================================================
// 5. BARE-VRAM AUTOREGRESSIVE TRANSFORMER SESSION
// ============================================================================

pub const StepMetrics = struct {
    token_id: u32,
    pos: u32,
    total_cycles: u64,
    rms_cycles: u64,
    attn_cycles: u64,
    ffn_cycles: u64,
    tokens_per_sec: f32,
};

pub const GenerationResult = struct {
    tokens_generated: u32,
    prompt_tokens_len: u32,
    ttft_cycles: u64,
    decode_cycles: u64,
    total_cycles: u64,
    tokens_per_sec: f32,
    stopped_on_eos: bool,
};

pub const TransformerSession = struct {
    config: vram_mod.TransformerConfig,
    slab_mgr: vram_mod.VramSlabManager,
    offsets: ModelOffsets,
    activations: ActivationBuffers,
    vram: *vram_mod.VramEngine,
    current_pos: u32 = 0,

    /// Initializes a Transformer inference session bound to Bare-VRAM slabs
    pub fn init(
        vram: *vram_mod.VramEngine,
        slab_mgr: vram_mod.VramSlabManager,
        config: vram_mod.TransformerConfig,
    ) error{TooManyLayers}!TransformerSession {
        const offsets = try ModelOffsets.compute(config);
        const act_base = slab_mgr.getScratchBufferAOffset();
        const activations = ActivationBuffers.compute(act_base, config);

        return .{
            .config = config,
            .slab_mgr = slab_mgr,
            .offsets = offsets,
            .activations = activations,
            .vram = vram,
            .current_pos = 0,
        };
    }

    /// Dispatches matrix-vector multiplication based on model quantization type
    pub inline fn matmulDispatch(
        self: *TransformerSession,
        w_offset: usize,
        x_offset: usize,
        y_offset: usize,
        rows: usize,
        cols: usize,
    ) !void {
        switch (self.config.quant) {
            .Q4_0 => try matmulQ4_0(self.vram, w_offset, x_offset, y_offset, rows, cols),
            .Q8_0 => try matmulQ8_0(self.vram, w_offset, x_offset, y_offset, rows, cols),
            .F16 => try matmulF16(self.vram, w_offset, x_offset, y_offset, rows, cols),
            .BitNet158 => try matmulBitNet158(self.vram, w_offset, x_offset, y_offset, rows, cols, 0.05),
            else => try matmulF32(self.vram, w_offset, x_offset, y_offset, rows, cols),
        }
    }

    /// Single Autoregressive Token Forward Pass with Temperature and Seed
    pub fn forwardTokenWithTemp(self: *TransformerSession, input_token: u32, temperature: f32, seed: *u32) !StepMetrics {
        const t_start = cpuid_mod.CpuFeatures.rdtsc();
        var rms_total_cycles: u64 = 0;
        var attn_total_cycles: u64 = 0;
        var ffn_total_cycles: u64 = 0;

        const pos = self.current_pos;
        // The KV cache and attention-score buffers hold max_context_len positions; past that,
        // writes would land in the next layer's cache or the scratch slab.
        if (pos >= self.config.max_context_len) return error.ContextFull;
        const d_model = self.config.d_model;
        const d_head = self.config.d_head;
        const n_heads = self.config.n_heads;
        const n_kv = self.config.n_kv_heads;
        const d_ffn = self.config.d_ffn;

        // 1. Embedding Lookup -> x_residual buffer
        // Look up token embedding row from Weights Slab
        const token_clamped = @min(input_token, self.config.vocab_size - 1);
        if (self.config.quant == .Q4_0) {
            const blocks_per_row = (d_model + QK4_0 - 1) / QK4_0;
            const row_bytes = blocks_per_row * @sizeOf(BlockQ4_0);
            const embed_row_offset = self.offsets.embed_tokens + (token_clamped * row_bytes);
            const w_bytes = try self.vram.getSlice(embed_row_offset, row_bytes);
            const res_bytes = try self.vram.getSlice(self.activations.x_residual, d_model * @sizeOf(f32));
            const x_res: []f32 = try vram_mod.asF32(res_bytes);

            var b: usize = 0;
            while (b < blocks_per_row) : (b += 1) {
                const block_off = b * @sizeOf(BlockQ4_0);
                const block = std.mem.bytesToValue(BlockQ4_0, w_bytes[block_off..][0..@sizeOf(BlockQ4_0)]);
                const d: f32 = @floatCast(block.d);
                const col_base = b * QK4_0;
                var i: usize = 0;
                while (i < 16 and col_base + i < d_model) : (i += 1) {
                    const q0: i8 = @as(i8, @intCast(block.qs[i] & 0x0F)) - 8;
                    x_res[col_base + i] = @as(f32, @floatFromInt(q0)) * d;
                }
                while (i < 32 and col_base + i < d_model) : (i += 1) {
                    const q1: i8 = @as(i8, @intCast(block.qs[i - 16] >> 4)) - 8;
                    x_res[col_base + i] = @as(f32, @floatFromInt(q1)) * d;
                }
            }
        } else if (self.config.quant == .Q8_0) {
            const blocks_per_row = (d_model + QK8_0 - 1) / QK8_0;
            const row_bytes = blocks_per_row * @sizeOf(BlockQ8_0);
            const embed_row_offset = self.offsets.embed_tokens + (token_clamped * row_bytes);
            const w_bytes = try self.vram.getSlice(embed_row_offset, row_bytes);
            const res_bytes = try self.vram.getSlice(self.activations.x_residual, d_model * @sizeOf(f32));
            const x_res: []f32 = try vram_mod.asF32(res_bytes);

            var b: usize = 0;
            while (b < blocks_per_row) : (b += 1) {
                const block_off = b * @sizeOf(BlockQ8_0);
                const block = std.mem.bytesToValue(BlockQ8_0, w_bytes[block_off..][0..@sizeOf(BlockQ8_0)]);
                const d: f32 = @floatCast(block.d);
                const col_base = b * QK8_0;
                var i: usize = 0;
                while (i < QK8_0 and col_base + i < d_model) : (i += 1) {
                    x_res[col_base + i] = @as(f32, @floatFromInt(block.qs[i])) * d;
                }
            }
        } else if (self.config.quant == .F16) {
            const embed_row_offset = self.offsets.embed_tokens + (token_clamped * d_model * @sizeOf(f16));
            const w_bytes = try self.vram.getSlice(embed_row_offset, d_model * @sizeOf(f16));
            const res_bytes = try self.vram.getSlice(self.activations.x_residual, d_model * @sizeOf(f32));
            const x_res: []f32 = try vram_mod.asF32(res_bytes);

            var i: usize = 0;
            while (i < d_model) : (i += 1) {
                const f16_val = std.mem.bytesToValue(f16, w_bytes[i * 2 .. (i + 1) * 2]);
                x_res[i] = @floatCast(f16_val);
            }
        } else {
            const embed_row_offset = self.offsets.embed_tokens + (token_clamped * d_model * @sizeOf(f32));
            const src_bytes = try self.vram.getSlice(embed_row_offset, d_model * @sizeOf(f32));
            const dst_bytes = try self.vram.getSlice(self.activations.x_residual, d_model * @sizeOf(f32));
            @memcpy(dst_bytes, src_bytes);
        }

        // 2. Multi-Layer Transformer Loop
        var l: u32 = 0;
        while (l < self.config.n_layers) : (l += 1) {
            const layer = self.offsets.layers[l];

            // ----------------------------------------------------------------
            // 2A. Attention Pre-RMSNorm
            // ----------------------------------------------------------------
            const t_rms0 = cpuid_mod.CpuFeatures.rdtsc();
            try self.vram.rmsNorm(
                self.activations.x_residual,
                layer.attn_norm,
                self.activations.x_norm,
                d_model,
                1e-5,
            );
            rms_total_cycles +%= cpuid_mod.CpuFeatures.rdtsc() -% t_rms0;

            // ----------------------------------------------------------------
            // 2B. Q, K, V Projections
            // ----------------------------------------------------------------
            const t_attn0 = cpuid_mod.CpuFeatures.rdtsc();
            if (self.config.quant == .F32 and n_heads == n_kv) {
                try matmulF32Fused3(
                    self.vram,
                    layer.wq,
                    layer.wk,
                    layer.wv,
                    self.activations.x_norm,
                    self.activations.q,
                    self.activations.k,
                    self.activations.v,
                    n_heads * d_head,
                    d_model,
                );
            } else if (self.config.quant == .F32) {
                try self.matmulDispatch(layer.wq, self.activations.x_norm, self.activations.q, n_heads * d_head, d_model);
                try matmulF32Fused2(
                    self.vram,
                    layer.wk,
                    layer.wv,
                    self.activations.x_norm,
                    self.activations.k,
                    self.activations.v,
                    n_kv * d_head,
                    d_model,
                );
            } else {
                try self.matmulDispatch(layer.wq, self.activations.x_norm, self.activations.q, n_heads * d_head, d_model);
                try self.matmulDispatch(layer.wk, self.activations.x_norm, self.activations.k, n_kv * d_head, d_model);
                try self.matmulDispatch(layer.wv, self.activations.x_norm, self.activations.v, n_kv * d_head, d_model);
            }

            // ----------------------------------------------------------------
            // 2C. Rotary Position Embedding (RoPE)
            // ----------------------------------------------------------------
            var h: u32 = 0;
            while (h < n_heads) : (h += 1) {
                const q_head_off = self.activations.q + (h * d_head * @sizeOf(f32));
                try self.vram.applyRope(q_head_off, pos, d_head, 10000.0);
            }

            var kv_h: u32 = 0;
            while (kv_h < n_kv) : (kv_h += 1) {
                const k_head_off = self.activations.k + (kv_h * d_head * @sizeOf(f32));
                try self.vram.applyRope(k_head_off, pos, d_head, 10000.0);

                // Write K and V to KV-Cache Slab
                const k_cache_off = self.slab_mgr.getKvKeyOffset(l, kv_h, pos);
                const v_cache_off = self.slab_mgr.getKvValOffset(l, kv_h, pos);

                const k_slice = try self.vram.getSlice(k_head_off, d_head * @sizeOf(f32));
                const v_slice = try self.vram.getSlice(self.activations.v + (kv_h * d_head * @sizeOf(f32)), d_head * @sizeOf(f32));

                const k_dst = try self.vram.getSlice(k_cache_off, d_head * @sizeOf(f32));
                const v_dst = try self.vram.getSlice(v_cache_off, d_head * @sizeOf(f32));

                @memcpy(k_dst, k_slice);
                @memcpy(v_dst, v_slice);
            }

            // ----------------------------------------------------------------
            // 2D. Grouped-Query Attention (GQA) & Softmax
            // ----------------------------------------------------------------
            const q_bytes = try self.vram.getSlice(self.activations.q, n_heads * d_head * @sizeOf(f32));
            const q_all: []const f32 = try vram_mod.asF32(q_bytes);

            const scores_bytes = try self.vram.getSlice(self.activations.attn_scores, (pos + 1) * @sizeOf(f32));
            const scores: []f32 = try vram_mod.asF32(scores_bytes);

            const scale = 1.0 / @sqrt(@as(f32, @floatFromInt(d_head)));
            const group_size = n_heads / n_kv;

            h = 0;
            while (h < n_heads) : (h += 1) {
                const assigned_kv = h / group_size;
                const q_head = q_all[h * d_head .. (h + 1) * d_head];

                // Compute attention scores for tokens 0..pos with AVX2 vector dot product
                var t: u32 = 0;
                while (t <= pos) : (t += 1) {
                    const k_hist_off = self.slab_mgr.getKvKeyOffset(l, assigned_kv, t);
                    const k_hist_bytes = try self.vram.getSlice(k_hist_off, d_head * @sizeOf(f32));
                    const k_hist: []const f32 = try vram_mod.asF32(k_hist_bytes);

                    scores[t] = vectorDotProduct(q_head, k_hist) * scale;
                }

                // In-place Softmax
                softmax(scores);

                // Weighted sum over historical values with AVX2 vector SAXPY
                const head_out_off = self.activations.attn_out + (h * d_head * @sizeOf(f32));
                const head_out_bytes = try self.vram.getSlice(head_out_off, d_head * @sizeOf(f32));
                const head_out: []f32 = try vram_mod.asF32(head_out_bytes);
                @memset(head_out, 0.0);

                t = 0;
                while (t <= pos) : (t += 1) {
                    const score = scores[t];
                    const v_hist_off = self.slab_mgr.getKvValOffset(l, assigned_kv, t);
                    const v_hist_bytes = try self.vram.getSlice(v_hist_off, d_head * @sizeOf(f32));
                    const v_hist: []const f32 = try vram_mod.asF32(v_hist_bytes);

                    vectorSaxpy(head_out, score, v_hist);
                }
            }

            // Output projection: W_O
            // ping-pong write: use activations.ffn_out as temp projection buffer
            try self.matmulDispatch(layer.wo, self.activations.attn_out, self.activations.ffn_out, d_model, n_heads * d_head);

            // Residual connection: x_residual += attn_out
            try self.vram.saxpy(1.0, self.activations.ffn_out, self.activations.x_residual, self.activations.x_residual, d_model);
            attn_total_cycles +%= cpuid_mod.CpuFeatures.rdtsc() -% t_attn0;

            // ----------------------------------------------------------------
            // 2E. Feed-Forward SwiGLU Network
            // ----------------------------------------------------------------
            const t_ffn0 = cpuid_mod.CpuFeatures.rdtsc();

            // Pre-FFN RMSNorm
            try self.vram.rmsNorm(
                self.activations.x_residual,
                layer.ffn_norm,
                self.activations.x_norm,
                d_model,
                1e-5,
            );

            // Gate & Up Projections (Fused dual matmul for F32)
            if (self.config.quant == .F32) {
                try matmulF32Fused2(
                    self.vram,
                    layer.w_gate,
                    layer.w_up,
                    self.activations.x_norm,
                    self.activations.ffn_gate,
                    self.activations.ffn_up,
                    d_ffn,
                    d_model,
                );
            } else {
                try self.matmulDispatch(layer.w_gate, self.activations.x_norm, self.activations.ffn_gate, d_ffn, d_model);
                try self.matmulDispatch(layer.w_up, self.activations.x_norm, self.activations.ffn_up, d_ffn, d_model);
            }

            // Element-wise SwiGLU: gate = silu(gate) * up
            const gate_bytes = try self.vram.getSlice(self.activations.ffn_gate, d_ffn * @sizeOf(f32));
            const up_bytes = try self.vram.getSlice(self.activations.ffn_up, d_ffn * @sizeOf(f32));
            const gate: []f32 = try vram_mod.asF32(gate_bytes);
            const up: []const f32 = try vram_mod.asF32(up_bytes);

            for (gate, up) |*g, u_val| {
                g.* = silu(g.*) * u_val;
            }

            // Down projection
            try self.matmulDispatch(layer.w_down, self.activations.ffn_gate, self.activations.ffn_out, d_model, d_ffn);

            // Residual connection: x_residual += ffn_out
            try self.vram.saxpy(1.0, self.activations.ffn_out, self.activations.x_residual, self.activations.x_residual, d_model);
            ffn_total_cycles +%= cpuid_mod.CpuFeatures.rdtsc() -% t_ffn0;
        }

        // 3. Final RMSNorm
        try self.vram.rmsNorm(
            self.activations.x_residual,
            self.offsets.final_norm,
            self.activations.x_norm,
            d_model,
            1e-5,
        );

        // 4. LM Head Projection to Logits
        try self.matmulDispatch(self.offsets.lm_head, self.activations.x_norm, self.activations.logits, self.config.vocab_size, d_model);

        // 5. Sampling
        const logits_bytes = try self.vram.getSlice(self.activations.logits, self.config.vocab_size * @sizeOf(f32));
        const logits: []const f32 = try vram_mod.asF32(logits_bytes);

        const next_token = if (temperature <= 0.01)
            sampleArgmax(logits)
        else blk: {
            const smp_bytes = try self.vram.getSlice(self.activations.sample_probs, self.config.vocab_size * @sizeOf(f32));
            const smp_buf: []f32 = try vram_mod.asF32(smp_bytes);
            break :blk sampleTemperature(logits, temperature, seed, smp_buf);
        };

        // Advance context position
        self.current_pos += 1;

        const total_cycles = cpuid_mod.CpuFeatures.rdtsc() -% t_start;
        const tps = cpuid_mod.CpuFeatures.perSecond(1, total_cycles);

        return .{
            .token_id = next_token,
            .pos = pos,
            .total_cycles = total_cycles,
            .rms_cycles = rms_total_cycles,
            .attn_cycles = attn_total_cycles,
            .ffn_cycles = ffn_total_cycles,
            .tokens_per_sec = tps,
        };
    }

    /// Single Autoregressive Token Forward Pass: executes greedy token generation (backward-compatible)
    pub fn forwardToken(self: *TransformerSession, input_token: u32) !StepMetrics {
        var dummy_seed: u32 = 0x12345678;
        return self.forwardTokenWithTemp(input_token, 0.0, &dummy_seed);
    }

    /// Autoregressive Generation Loop: Prefills prompt tokens into KV-cache,
    /// then decodes new tokens until EOS or max_new_tokens reached.
    pub fn generate(
        self: *TransformerSession,
        prompt_tokens: []const u32,
        max_new_tokens: u32,
        temperature: f32,
        eos_token: u32,
        out_tokens: []u32,
    ) !GenerationResult {
        if (prompt_tokens.len == 0 or max_new_tokens == 0 or out_tokens.len == 0) {
            return .{
                .tokens_generated = 0,
                .prompt_tokens_len = @truncate(prompt_tokens.len),
                .ttft_cycles = 0,
                .decode_cycles = 0,
                .total_cycles = 0,
                .tokens_per_sec = 0.0,
                .stopped_on_eos = false,
            };
        }

        const t_start = cpuid_mod.CpuFeatures.rdtsc();
        var rng_seed: u32 = @truncate(t_start ^ 0x5DEECE66);

        // 1. Prefill Phase: process prompt tokens 0..len-2 through KV-cache
        if (prompt_tokens.len > 1) {
            var i: usize = 0;
            while (i < prompt_tokens.len - 1) : (i += 1) {
                _ = try self.forwardTokenWithTemp(prompt_tokens[i], 0.0, &rng_seed);
            }
        }

        // 2. First Decode Token (Time to First Token)
        const t_ttft_start = cpuid_mod.CpuFeatures.rdtsc();
        const last_prompt_tok = prompt_tokens[prompt_tokens.len - 1];
        var step_res = try self.forwardTokenWithTemp(last_prompt_tok, temperature, &rng_seed);
        const ttft_cycles = cpuid_mod.CpuFeatures.rdtsc() -% t_ttft_start;

        var cur_token = step_res.token_id;
        out_tokens[0] = cur_token;
        var tokens_gen: u32 = 1;
        var stopped_on_eos = if (vram_mod.Qwen2Vocab.token_count > 0)
            (cur_token == eos_token or cur_token == ByteTokenizer.QWEN2_EOS or vram_mod.Qwen2Vocab.isEos(cur_token))
        else
            (cur_token == eos_token or cur_token == ByteTokenizer.TOKEN_EOS or cur_token == ByteTokenizer.QWEN2_EOS);

        const t_decode_start = cpuid_mod.CpuFeatures.rdtsc();
        // Each decoded token after the first takes one more context position
        const ctx_left: u32 = self.config.max_context_len -| self.current_pos;
        const max_gen = @min(@min(max_new_tokens, @as(u32, @truncate(out_tokens.len))), ctx_left + 1);

        // 3. Autoregressive Decode Loop
        while (tokens_gen < max_gen and !stopped_on_eos) {
            step_res = try self.forwardTokenWithTemp(cur_token, temperature, &rng_seed);
            cur_token = step_res.token_id;
            out_tokens[tokens_gen] = cur_token;
            tokens_gen += 1;

            const is_eos = if (vram_mod.Qwen2Vocab.token_count > 0)
                (cur_token == eos_token or cur_token == ByteTokenizer.QWEN2_EOS or vram_mod.Qwen2Vocab.isEos(cur_token))
            else
                (cur_token == eos_token or cur_token == ByteTokenizer.TOKEN_EOS or cur_token == ByteTokenizer.QWEN2_EOS);

            if (is_eos) {
                stopped_on_eos = true;
                break;
            }
        }

        const decode_cycles = cpuid_mod.CpuFeatures.rdtsc() -% t_decode_start;
        const total_cycles = cpuid_mod.CpuFeatures.rdtsc() -% t_start;

        const tps = if (tokens_gen > 1)
            cpuid_mod.CpuFeatures.perSecond(tokens_gen - 1, decode_cycles)
        else
            cpuid_mod.CpuFeatures.perSecond(tokens_gen, total_cycles);

        return .{
            .tokens_generated = tokens_gen,
            .prompt_tokens_len = @truncate(prompt_tokens.len),
            .ttft_cycles = ttft_cycles,
            .decode_cycles = decode_cycles,
            .total_cycles = total_cycles,
            .tokens_per_sec = tps,
            .stopped_on_eos = stopped_on_eos,
        };
    }

    /// High-level text generation helper: encodes prompt string, runs generation, decodes output string
    pub fn generateText(
        self: *TransformerSession,
        prompt: []const u8,
        max_new_tokens: u32,
        temperature: f32,
        out_text: []u8,
    ) !GenerationResult {
        var prompt_tok_buf: [128]u32 = undefined;
        var gen_tok_buf: [128]u32 = undefined;

        const prompt_tokens = ByteTokenizer.encode(prompt, &prompt_tok_buf);
        const p_slice = if (prompt_tokens.len > 0) prompt_tokens else blk: {
            prompt_tok_buf[0] = ByteTokenizer.TOKEN_BOS;
            break :blk prompt_tok_buf[0..1];
        };

        // Keep the newest prompt tokens that fit the context window, with room for one output
        const room = self.config.max_context_len -| self.current_pos;
        if (room == 0) return error.ContextFull;
        const p_fit = p_slice[p_slice.len - @min(p_slice.len, room) ..];

        const max_gen = @min(max_new_tokens, 128);
        const result = try self.generate(p_fit, max_gen, temperature, ByteTokenizer.TOKEN_EOS, gen_tok_buf[0..max_gen]);

        const gen_slice = gen_tok_buf[0..result.tokens_generated];
        _ = ByteTokenizer.decode(gen_slice, out_text);

        return result;
    }

    /// Registers the live Transformer Session and telemetry into Kaos-BFS
    pub fn registerInBfs(self: *const TransformerSession, bfs: *bfs_mod.KaosBfs) !void {
        _ = try bfs.ensurePath("/kos/sys/inference");

        try bfs.createIndex("class");
        try bfs.createIndex("model");
        try bfs.createIndex("pos");

        const inode = try bfs.createFile("/kos/sys/inference", "transformer", "Bare-VRAM Transformer Engine");

        try bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("transformer_session"));
        try bfs.setAttribute(inode.id, "model", bfs_types.AttrValue.makeString(self.config.name));
        try bfs.setAttribute(inode.id, "quant", bfs_types.AttrValue.makeString(self.config.quant.asString()));
        try bfs.setAttribute(inode.id, "pos", .{ .Int = self.current_pos });
        try bfs.setAttribute(inode.id, "n_layers", .{ .Int = self.config.n_layers });
        try bfs.setAttribute(inode.id, "d_model", .{ .Int = self.config.d_model });
        try bfs.setAttribute(inode.id, "d_head", .{ .Int = self.config.d_head });
        try bfs.setAttribute(inode.id, "n_heads", .{ .Int = self.config.n_heads });
        try bfs.setAttribute(inode.id, "n_kv_heads", .{ .Int = self.config.n_kv_heads });
        try bfs.setAttribute(inode.id, "max_context", .{ .Int = self.config.max_context_len });
    }
};
