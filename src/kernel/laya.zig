//! A2c: Laya Ring-0 subsystem — owns the loaded ModernBERT weights + tokenizer and serves
//! System-1 decisions. The math is in laya_infer.zig; this holds global state, a dedicated
//! inference arena (never the 8 MiB kernel bump heap), and the MP-pool wiring.
//!
//! Weights come from a caller DRAM blob (ESP read at boot in production; LAN fetchToBuffer as a
//! dev channel). Load is fire-once and degrades safely: on any failure `ready` stays false and the
//! tools report status_msg, leaving the rest of the node unaffected.

const std = @import("std");
const laya_infer = @import("laya_infer.zig");
const llm = @import("llm.zig");
const bpe = @import("bpe.zig");
const radix_lexer = @import("radix_lexer.zig");

pub var ready: bool = false;
pub var status_msg: []const u8 = "not loaded (no weights)";
pub var blob_bytes: usize = 0;
pub var blob_slice: []const u8 = &.{};
pub var last_ms: u64 = 0;
pub var meta_buf: []u8 = &.{};
pub var weight_buf: []u8 = &.{};
pub var active_slot: ?u8 = null;
pub var last_load_ms: u64 = 0;

var weights: laya_infer.Weights = undefined;
var tok: bpe.Tokenizer = undefined;
var radix: radix_lexer.RadixLexer = undefined;
var radix_ready: bool = false;
var arena_mem: ?[]u8 = null;

pub const MAX_OPTS = 8;
const ARENA_BYTES = 16 * 1024 * 1024; // batched forward() working set for <=128 tokens (~5 MiB at seq 70)

pub fn unload() void {
    ready = false;
    radix_ready = false;
    status_msg = "unloaded";
    active_slot = null;
}

pub fn getTokenizer() ?*const bpe.Tokenizer {
    if (ready) return &tok;
    return null;
}

pub fn getRadixLexer() ?*const radix_lexer.RadixLexer {
    if (ready and radix_ready) return &radix;
    return null;
}

/// Parse weights + tokenizer from `blob` (must stay valid for the node's lifetime). `alloc` must be
/// a durable allocator (UEFI pool / allocatePages) — NOT the kernel bump heap.
pub fn initFromBlob(alloc: std.mem.Allocator, blob: []const u8) void {
    weights = laya_infer.Weights.load(alloc, blob) catch {
        status_msg = "weights parse failed";
        return;
    };
    tok = laya_infer.loadTokenizer(alloc, &weights.g) catch {
        status_msg = "tokenizer load failed";
        return;
    };
    radix = radix_lexer.RadixLexer.init();
    radix.populateFromTokenizer(&tok);
    radix_ready = true;
    arena_mem = alloc.alloc(u8, ARENA_BYTES) catch {
        status_msg = "inference arena alloc failed";
        return;
    };
    blob_bytes = blob.len;
    blob_slice = blob;
    ready = true;
    status_msg = "ready";
}

/// Wire the parallel matvec pool (Kyaotik MP services) once APs are up.
pub fn wirePool(pool: llm.Pool) void {
    llm.pool = pool;
}

/// qtype: 0=choice 1=score 2=noul. opts are "label: criterion" strings (space prepended internally).
/// Returns argmax option index; fills out_probs. Resets the arena each call (no persistent alloc).
pub fn decide(qtype: usize, instructions: []const u8, opts: []const []const u8, state: []const u8, out_probs: []f32) !usize {
    if (!ready) return error.NotLoaded;
    const t0 = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
    var fba = std.heap.FixedBufferAllocator.init(arena_mem.?);
    // BPE only: the radix lexer's greedy longest-prefix match is not BPE (" safety" -> " safe" "ty"),
    // which moved the validate_laya.zig case from 96.9% to 87.7%. Tokenizing is not the cost here.
    const r = try laya_infer.decide(&weights, &tok, qtype, instructions, opts, state, fba.allocator(), out_probs);
    last_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% t0;
    return r;
}

pub fn writeStatus(w: *std.Io.Writer) void {
    if (ready) {
        const ms = laya_infer.g_phase_ms;
        w.print("{{\"ready\":true,\"status\":\"ready\",\"model_bytes\":{d},\"n_layer\":{d},\"n_embd\":{d},\"n_head\":{d},\"n_vocab\":{d},\"last_decide_ms\":{d},\"parallel\":{}", .{
            blob_bytes, weights.cfg.n_layer, weights.cfg.n_embd, weights.cfg.n_head, weights.cfg.n_vocab, last_ms, llm.pool != null,
        }) catch {};
        w.print(",\"phase_ms\":{{\"matvec\":{d:.1},\"quant\":{d:.1},\"norm\":{d:.1},\"gelu\":{d:.1},\"attn\":{d:.1},\"other\":{d:.1}}}}}", .{
            ms[0], ms[1], ms[2], ms[3], ms[4], laya_infer.g_other_ms,
        }) catch {};
    } else {
        w.print("{{\"ready\":false,\"status\":\"{s}\"}}", .{status_msg}) catch {};
    }
}

pub fn labelFor(i: usize) []const u8 {
    return if (i < laya_infer.BLAST_RADIUS_LABELS.len) laya_infer.BLAST_RADIUS_LABELS[i] else "?";
}
