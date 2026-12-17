//! Embedding lane (Qwen3-Embedding, design: research/designs/embed.md phase 2a).
//! Last-token pooling over the shared llm.zig engine: tokenise, append the terminal
//! token, forward per token, head RMS norm, L2 normalise, Matryoshka truncate.
//! The lm head is never run (llama.cpp PR #25964 skips it for embeddings).
//! Phase 2a scope: slot load, embed(), /v1/embeddings and kaos_embed. BFS vector
//! storage is phase 2b; this file must not touch src/bfs.

const std = @import("std");
const llm = @import("llm.zig");
const cpuid = @import("cpuid.zig");

/// KV-cache cap for the embed session: the 0.6B model costs ~229 KB/token, so 1024
/// tokens is ~225 MiB (a 32k context would need 7.5 GB and is not allowed).
pub const EMBED_CTX_CAP: usize = 1024;
/// Largest d_model this lane answers with (Qwen3-Embedding-0.6B is 1024).
pub const MAX_DIM: usize = 1024;

pub var ready: bool = false;
pub var status_msg: []const u8 = "not loaded";
pub var blob_bytes: usize = 0;
pub var blob_slice: []const u8 = &.{};
pub var active_slot: ?u8 = null;
pub var last_load_ms: u64 = 0;
pub var last_tokens: usize = 0;
pub var last_ms: u64 = 0;
/// Terminal token appended after every input (Qwen3-Embedding's <|end|>).
pub var terminal_token: u32 = 0;

pub var meta_buf: []u8 = &.{};
pub var weight_buf: []u8 = &.{};
pub var page_alloc_fn: ?*const fn (usize) ?[]u8 = null;
pub var page_free_fn: ?*const fn ([]u8) void = null;

pub var model: llm.Model = undefined;
pub var sess: llm.Session = undefined;
pub var forward_active: u32 = 0;

// Single-threaded kernel: one scratch id buffer, reused like tier2's prompt buffers.
var ids_buf: [EMBED_CTX_CAP]u32 = undefined;

const META_MAX_BYTES: usize = 2 * 1024 * 1024 * 1024;
const META_START_BYTES: usize = 256 * 1024 * 1024;
const META_PROBE_BYTES: usize = 64 * 1024 * 1024;

/// Loads a GGUF blob into the lane's Model+Session. `alloc` must be durable (UEFI pages).
/// Beyond Model.init, the embedding contract holds:
///   1. head_dim must come from `attention.key_length`: a silent d_model/n_head default
///      would mis-shape the 16-head/8-KV layout (design risk, embed.md §8).
///   2. the terminal token id must exist in the GGUF token table.
pub fn initFromBlob(alloc: std.mem.Allocator, blob: []const u8) void {
    ready = false;
    model = llm.Model.init(alloc, blob, EMBED_CTX_CAP) catch |err| {
        status_msg = @errorName(err);
        return;
    };
    const g = model.gguf orelse {
        status_msg = "EmbeddingGgufOnly";
        return;
    };
    if (g.archInt(model.arch, "attention.key_length") == null) {
        status_msg = "MissingAttentionKeyLength";
        return;
    }
    const eos = model.tokenizer.eos orelse {
        status_msg = "MissingTerminalToken";
        return;
    };
    if (eos >= model.tokenizer.tokens.len) {
        status_msg = "TerminalTokenNotInTokenTable";
        return;
    }
    terminal_token = eos;
    sess = llm.Session.init(alloc, &model) catch |err| {
        status_msg = @errorName(err);
        return;
    };
    blob_bytes = blob.len;
    ready = true;
    status_msg = "ready";
}

/// Metadata arena bytes the model needs: model metadata plus the session at EMBED_CTX_CAP.
fn metaBytesFor(cfg: llm.Config, model_bytes: usize) usize {
    const need = model_bytes + llm.Model.sessionBytes(cfg);
    return need + need / 8; // margin for the batch buffers sessionBytes leaves out
}

fn probeMetaBytes(blob: []const u8) ?usize {
    const alloc_fn = page_alloc_fn orelse return null;
    const free_fn = page_free_fn orelse return null;
    var probe: usize = META_PROBE_BYTES;
    while (probe <= META_MAX_BYTES) : (probe *= 2) {
        const scratch = alloc_fn(probe) orelse return null;
        var fba = std.heap.FixedBufferAllocator.init(scratch);
        const res = llm.Model.init(fba.allocator(), blob, EMBED_CTX_CAP);
        if (res) |m| {
            const need = metaBytesFor(m.cfg, fba.end_index);
            free_fn(scratch);
            return need;
        } else |err| {
            free_fn(scratch);
            if (err != error.OutOfMemory) return null;
        }
    }
    return null;
}

/// Loads `blob` into a metadata arena sized from the model (the tier2 pattern). The
/// arena grows on OutOfMemory and fails closed at META_MAX_BYTES.
pub fn loadWithMetaArena(blob: []const u8) bool {
    const alloc_fn = page_alloc_fn orelse {
        status_msg = "OutOfMemory";
        return false;
    };
    const free_fn = page_free_fn orelse {
        status_msg = "OutOfMemory";
        return false;
    };
    var size: usize = META_START_BYTES;
    if (probeMetaBytes(blob)) |need| {
        if (need > META_MAX_BYTES) {
            status_msg = "OutOfMemory";
            return false;
        }
        size = need;
    }
    while (true) {
        if (meta_buf.len < size) {
            if (meta_buf.len > 0) {
                free_fn(meta_buf);
                meta_buf = &.{};
            }
            meta_buf = alloc_fn(size) orelse {
                status_msg = "OutOfMemory";
                return false;
            };
        }
        var fba = std.heap.FixedBufferAllocator.init(meta_buf);
        ready = false;
        initFromBlob(fba.allocator(), blob);
        if (ready) return true;
        if (!std.mem.eql(u8, status_msg, "OutOfMemory")) {
            if (meta_buf.len > 0) {
                free_fn(meta_buf);
                meta_buf = &.{};
            }
            return false;
        }
        if (meta_buf.len > 0) {
            free_fn(meta_buf);
            meta_buf = &.{};
        }
        if (size >= META_MAX_BYTES) {
            status_msg = "OutOfMemory";
            return false;
        }
        size = @min(size * 2, META_MAX_BYTES);
    }
}

pub fn unload() void {
    ready = false;
    status_msg = "unloaded";
    active_slot = null;
}

/// Embeds `text`. Tokenises, appends the terminal token, runs the resumable forward
/// pass token by token (no lm head), applies the exact head-phase RMS norm
/// (llm.zig .head op) and L2-normalises the truncated slice like llama.cpp's
/// common_embd_normalize. `dims` 0 selects the model's full width.
/// Returns the number of floats written to `out`.
pub fn embed(text: []const u8, dims: usize, out: []f32, yield: *const fn () void) error{ NotReady, ContextFull, BufferTooSmall, ZeroVector }!usize {
    if (!ready) return error.NotReady;
    const d_model = model.cfg.d_model;
    const want = if (dims == 0 or dims > d_model) d_model else dims;
    if (out.len < want) return error.BufferTooSmall;

    var n = model.tokenizer.encode(text, &ids_buf);
    if (n >= ids_buf.len) return error.ContextFull; // overlong input: no chunking in 2a
    ids_buf[n] = terminal_token;
    n += 1;

    const t0 = cpuid.CpuFeatures.getMonotonicMs();
    forward_active += 1;
    defer forward_active -= 1;
    sess.reset();
    for (ids_buf[0..n]) |tok| {
        yield();
        sess.forward(tok, false) catch |err| return switch (err) {
            error.ContextFull => error.ContextFull,
        };
    }
    // sess.x is the last-token hidden state; the .head phase skipped (compute_logits
    // false), so the head norm runs here and the lm head matvec never executes.
    llm.rmsNorm(sess.xb, sess.x, model.output_norm, model.cfg.rms_eps);
    var sum: f64 = 0;
    for (sess.xb[0..want]) |v| sum += @as(f64, v) * @as(f64, v);
    if (sum == 0) return error.ZeroVector; // all-zero hidden state: no direction to normalise
    const inv = 1.0 / @sqrt(sum);
    for (sess.xb[0..want], out[0..want]) |v, *o| o.* = @floatCast(@as(f64, v) * inv);

    last_tokens = n;
    last_ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
    return want;
}

/// Writes the lane status as a JSON object (the tier2 writeStatus shape, embed subset).
pub fn writeStatus(w: *std.Io.Writer) void {
    // model is `undefined` until the first successful load: only read it when ready.
    const arch: []const u8 = if (ready) model.arch else "";
    const name: []const u8 = if (ready) model.name else "";
    const d_model: usize = if (ready) model.cfg.d_model else 0;
    w.print(
        \\{{"ready":{},"status":"{s}","arch":"{s}","name":"{s}","d_model":{d},"dims":{d},"terminal_token":{d},"active_slot":{},
    , .{
        ready,
        status_msg,
        arch,
        name,
        d_model,
        d_model,
        terminal_token,
        if (active_slot) |s| s else 255,
    }) catch return;
    if (ready) {
        w.print(
            \\"last_tokens":{d},"last_ms":{d},"blob_bytes":{d},"load_ms":{d}}}
        , .{ last_tokens, last_ms, blob_bytes, last_load_ms }) catch return;
    } else {
        w.writeAll("\"last_tokens\":0,\"last_ms\":0,\"blob_bytes\":0,\"load_ms\":0}") catch return;
    }
}
