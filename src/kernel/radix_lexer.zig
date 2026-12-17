//! Pillar 3 / Engine B: Kyaotik Radix-256 Compile-Time Fast Lexer
//!
//! Sub-50ns single-cycle-per-byte deterministic tokenization for OS reality:
//! syscall names, reflex labels, hardware metrics, security directives, and financial tickers.
//!
//! Dual-Engine Architecture:
//! - Engine B (RadixLexer): 1 cycle/byte Trie traversal for hot OS and reflex tokens.
//! - Engine A (bpe.zig): Zero-allocation integer-pair BPE lattice fallback for arbitrary text.

const std = @import("std");
const bpe = @import("bpe.zig");

pub const MAX_NODES = 1024;

pub const RadixNode = struct {
    next: [256]u16 = [_]u16{0} ** 256,
    token_id: ?u32 = null,
};

pub const RadixLexer = struct {
    nodes: [MAX_NODES]RadixNode = undefined,
    node_count: u16 = 1, // Node 0 is root

    pub fn init() RadixLexer {
        var lex = RadixLexer{};
        lex.reset();
        return lex;
    }

    pub fn reset(self: *RadixLexer) void {
        self.node_count = 1;
        self.nodes[0] = RadixNode{};
    }

    /// Inserts a word and its corresponding model token ID into the Radix-256 tree.
    pub fn insert(self: *RadixLexer, word: []const u8, token_id: u32) error{TableFull}!void {
        if (word.len == 0) return;
        var curr: u16 = 0;
        for (word) |b| {
            if (self.nodes[curr].next[b] == 0) {
                if (self.node_count >= MAX_NODES) return error.TableFull;
                const next_idx = self.node_count;
                self.nodes[next_idx] = RadixNode{};
                self.nodes[curr].next[b] = next_idx;
                self.node_count += 1;
                curr = next_idx;
            } else {
                curr = self.nodes[curr].next[b];
            }
        }
        self.nodes[curr].token_id = token_id;
    }

    pub const Match = struct {
        token_id: u32,
        len: usize,
    };

    /// Fast single-cycle-per-byte prefix lookup. Returns longest terminal match.
    pub inline fn lookup(self: *const RadixLexer, text: []const u8) ?Match {
        if (text.len == 0) return null;
        var curr: u16 = 0;
        var best: ?Match = null;
        for (text, 0..) |b, i| {
            const next = self.nodes[curr].next[b];
            if (next == 0) break;
            curr = next;
            if (self.nodes[curr].token_id) |id| {
                best = .{ .token_id = id, .len = i + 1 };
            }
        }
        return best;
    }

    /// Curated vocabulary of ultra-hot OS telemetry, reflex choices, and security keywords.
    pub const HOT_VOCABULARY = [_][]const u8{
        // System 1 Reflex Choices & Guardrails
        "catastrophic_wipe",  "breaking_change",  "safe_modification",  "read_only",
        " catastrophic_wipe", " breaking_change", " safe_modification", " read_only",
        "safe",               " safe",            "destructive",        " destructive",
        "danger",             " danger",          "BULLISH",            " BULLISH",
        "BEARISH",            " BEARISH",         "NEUTRAL",            " NEUTRAL",
        "choice",             " choice",          "score",              " score",
        "noul",               " noul",            "question:",          " question:",
        "question",           " question",        "true",               " true",
        "false",              " false",

        // OS Commands & System File Paths
                  "rm",                 " rm",
        "-rf",                " -rf",             "cat",                " cat",
        "echo",               " echo",            "ls",                 " ls",
        "mkdir",              " touch",           "chmod",              "reboot",
        " reboot",            "/kos",             "/sys",               "/kos/",
        "/sys/",              "/bin",             "/usr",               "info",
        "status",             "health",           "kernel",             "panic",
        "audit",

        // Hardware, Registers & Subsystems
                     "cpu",              "ram",                "vram",
        "gpu",                "nvme",             "pci",                "pcie",
        "bar0",               "dma",              "tsc",                "msr",
        "apic",               "sm",               "tpc",                "sked",
        "cwd",                "qmd",

        // Trading & Financial Telemetry
                     "SOL",                " SOL",
        "USDT",               " USDT",            "BTC",                " BTC",
        "ETH",                " ETH",             "bid",                "ask",
        "fill",               "order",            "buy",                "sell",
        "price",              "volume",
    };

    /// Populates the Radix tree from an active Tokenizer (binding real model token IDs).
    pub fn populateFromTokenizer(self: *RadixLexer, tok: *const bpe.Tokenizer) void {
        self.reset();
        for (HOT_VOCABULARY) |word| {
            // 1. Direct lookup in vocabulary
            if (tok.token_ids.get(word)) |id| {
                self.insert(word, id) catch break;
                continue;
            }

            // 2. Lookup with GPT-2 byte-mapped representation (e.g. ' ' -> Ġ)
            var mapped_buf: [128]u8 = undefined;
            var w: usize = 0;
            var can_map: bool = true;
            for (word) |b| {
                if (b == ' ') {
                    if (w + 2 > mapped_buf.len) {
                        can_map = false;
                        break;
                    }
                    mapped_buf[w] = 0xc4;
                    mapped_buf[w + 1] = 0xa0;
                    w += 2;
                } else if (b >= 33 and b <= 126) {
                    if (w + 1 > mapped_buf.len) {
                        can_map = false;
                        break;
                    }
                    mapped_buf[w] = b;
                    w += 1;
                } else {
                    can_map = false;
                    break;
                }
            }
            if (can_map and w > 0) {
                if (tok.token_ids.get(mapped_buf[0..w])) |id| {
                    self.insert(word, id) catch break;
                    continue;
                }
            }

            // 3. Fallback: single token from encodeOrdinary
            var out_buf: [4]u32 = undefined;
            const n = tok.encodeOrdinary(word, &out_buf);
            if (n == 1) {
                self.insert(word, out_buf[0]) catch break;
            }
        }
    }

    /// Dual-Engine Tokenizer: fast-path Radix Lexer with fallback to Engine A BPE.
    pub fn encodeDualEngine(self: *const RadixLexer, tok: *const bpe.Tokenizer, text: []const u8, out: []u32) usize {
        var n: usize = 0;
        var i: usize = 0;
        while (i < text.len and n < out.len) {
            // 1. Fast Path: Radix-256 Lexer
            if (self.lookup(text[i..])) |m| {
                out[n] = m.token_id;
                n += 1;
                i += m.len;
                continue;
            }

            // 2. Engine A Fallback: Zero-Alloc Integer Lattice BPE Piece
            const len = bpe.preTokenLen(text[i..]);
            n += tok.bpePiece(text[i .. i + len], out[n..]);
            i += len;
        }
        return n;
    }
};
