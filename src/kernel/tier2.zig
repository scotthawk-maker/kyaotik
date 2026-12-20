//! Tier-2: dense generative decoder (System-2 mind) over the existing llm.zig GGUF engine.
//! Mirrors laya.zig: owns a loaded Model + Session + arena. Generation reuses llm.Session.step
//! (resumable one layer at a time) as the yield point so a long decode never starves the
//! single-threaded server/watchdog — the caller passes a `yield` hook kicked between layers.
//! matvec runs on the shared persistent AP pool (llm.pool), so decode is parallel for free.

const std = @import("std");
const builtin = @import("builtin");
const llm = @import("llm.zig");
const ksf = @import("ksf.zig");
const diffusion = @import("diffusion.zig");
pub const lora = @import("lora.zig");
const storage = @import("storage.zig");

pub var ready: bool = false;
pub var status_msg: []const u8 = "not loaded";
pub var blob_bytes: usize = 0;
pub var blob_slice: []const u8 = &.{};
pub var last_tokens: usize = 0;
pub var last_ms: u64 = 0;
pub var lookahead_hits: usize = 0;
pub var lookahead_attempts: usize = 0;
pub var lookahead_enabled: bool = false;
pub var meta_buf: []u8 = &.{};
pub var weight_buf: []u8 = &.{};
pub const WEIGHT_GUARD_PAD: usize = 32 * 1024 * 1024;
pub var active_slot: ?u8 = null;
pub var last_load_ms: u64 = 0;

/// Page allocator for the Tier-2 metadata arena (set by the boot loader and http.zig).
pub var page_alloc_fn: ?*const fn (usize) ?[]u8 = null;
/// Page releaser for the Tier-2 metadata arena.
pub var page_free_fn: ?*const fn ([]u8) void = null;
/// Hard limit for the Tier-2 metadata arena: the model metadata plus the session KV cache.
pub const META_MAX_BYTES: usize = 8 * 1024 * 1024 * 1024;
/// Metadata arena size used until the model's own size is known.
pub const META_START_BYTES: usize = 512 * 1024 * 1024;
/// Scratch arena for the model size probe.
const META_PROBE_BYTES: usize = 64 * 1024 * 1024;

pub var model: llm.Model = undefined;
pub var sess: llm.Session = undefined;

const DIAG_CHUNK_BYTES: usize = 4 * 1024 * 1024;
const DIAG_MAX_CHUNKS: usize = 1536;
var diag_chunk_hashes: [DIAG_MAX_CHUNKS]u64 = [_]u64{0} ** DIAG_MAX_CHUNKS;
var diag_chunk_count: usize = 0;
var diag_layers_hash: u64 = 0;
var diag_vocab_hash: u64 = 0;
var diag_cache_hash: u64 = 0;

fn computeCacheHash() u64 {
    if (!prompt_cache.valid or prompt_cache.snap == null) return 0;
    const s = &prompt_cache.snap.?;
    var h = std.hash.Wyhash.init(0);
    if (s.shortconv_states.len > 0) h.update(std.mem.sliceAsBytes(s.shortconv_states));
    if (s.key_cache.len > 0) h.update(std.mem.sliceAsBytes(s.key_cache));
    if (s.val_cache.len > 0) h.update(std.mem.sliceAsBytes(s.val_cache));
    if (s.logits.len > 0) h.update(std.mem.sliceAsBytes(s.logits));
    return h.final();
}

pub const CTX_CAP = 16384; // bound the KV cache regardless of the model's trained context (~24.6 KB/token for LFM2-1.2B)

pub const DEFAULT_SYSTEM_PROMPT = @import("reese_lfm.zig").DEFAULT_SYSTEM_PROMPT;

pub const PromptCache = struct {
    token_ids: [128]u32 = [_]u32{0} ** 128,
    token_count: usize = 0,
    snap: ?llm.SessionSnapshot = null,
    valid: bool = false,

    pub fn matches(self: *const PromptCache, ids: []const u32) bool {
        if (!prompt_cache_enabled or !self.valid or self.token_count == 0 or self.snap == null) return false;
        if (ids.len < self.token_count) return false;
        return std.mem.eql(u32, self.token_ids[0..self.token_count], ids[0..self.token_count]);
    }
};

pub var prompt_cache: PromptCache = .{};
/// Per-call switch (kaos_generate prompt_cache=false) to force a full prefill for equivalence checks.
pub var prompt_cache_enabled: bool = true;
pub var last_cache_hit: bool = false;
/// LoRA bindings changed since the snapshot was filled: refill in place before the next match.
var prompt_cache_stale: bool = false;

/// Call only where the session is about to be restored or reset: a stale refill runs through sess.
fn promptCacheMatches(ids: []const u32) bool {
    if (prompt_cache_stale) if (prompt_cache.snap) |*s| {
        prompt_cache.valid = false;
        prompt_cache.valid = fillPromptCache(s);
    };
    return prompt_cache.matches(ids);
}

pub fn encodeWithBos(prompt: []const u8, ids: []u32) usize {
    var n: usize = 0;
    // LFM: same rule for GGUF and KSF (KSF has no GGUF metadata); LFM3 GGUFs set add_bos_token=false
    // because llama.cpp's chat template writes <|startoftext|> itself, which skip_bos below honours.
    const add_bos_meta = if (model.cfg.is_lfm) null else if (model.gguf) |g| g.getInt("tokenizer.ggml.add_bos_token") else null;
    const should_add_bos = if (add_bos_meta) |v| v == 1 else blk: {
        if (model.cfg.is_qwen35) break :blk false;
        if (model.cfg.is_lfm) break :blk model.tokenizer.bos != null;
        break :blk model.cfg.rope_neox and model.tokenizer.bos != null;
    };
    const skip_bos = if (model.cfg.is_lfm)
        std.mem.startsWith(u8, prompt, "<|startoftext|>")
    else
        (std.mem.startsWith(u8, prompt, "<|im_start|>") or std.mem.startsWith(u8, prompt, "<|endoftext|>"));
    if (model.tokenizer.bos != null and should_add_bos and !skip_bos) {
        ids[0] = model.tokenizer.bos.?;
        n = 1;
    }
    n += model.tokenizer.encode(prompt, ids[n..]);
    return n;
}

pub fn initPromptCache(alloc: std.mem.Allocator) void {
    if (!ready) return;
    prompt_cache.valid = false;
    if (prompt_cache.snap) |*s| {
        s.deinit(alloc);
        prompt_cache.snap = null;
    }
    var snap = llm.SessionSnapshot.init(alloc, &sess, 128) catch return;
    if (!fillPromptCache(&snap)) {
        snap.deinit(alloc);
        return;
    }
    prompt_cache.snap = snap;
    prompt_cache.valid = true;
}

/// Prefill the system-prompt prefix and copy the session into snap's existing buffers (no allocation).
/// Sets token_ids/token_count; the caller sets valid. Leaves the session reset.
fn fillPromptCache(snap: *llm.SessionSnapshot) bool {
    prompt_cache_stale = false;
    defer sess.reset();
    var sys_buf: [512]u8 = undefined;
    const sys_text = std.fmt.bufPrint(&sys_buf, "<|im_start|>system\n{s}<|im_end|>\n", .{DEFAULT_SYSTEM_PROMPT}) catch return false;

    var ids: [128]u32 = undefined;
    const full = encodeWithBos(sys_text, &ids);
    if (full == 0 or full > 128) return false;
    // Cache only the tokens shared with the client-system form "{default}\n{client}<|im_end|>" (http.zig chat
    // template), so a client system prompt still hits. The tail differs because BPE merges "." with the next "\n".
    var cli_buf: [512]u8 = undefined;
    const cli_text = std.fmt.bufPrint(&cli_buf, "<|im_start|>system\n{s}\nYou<|im_end|>\n", .{DEFAULT_SYSTEM_PROMPT}) catch return false;
    var cli_ids: [256]u32 = undefined;
    const cli_n = encodeWithBos(cli_text, &cli_ids);
    const n = std.mem.indexOfDiff(u32, ids[0..full], cli_ids[0..cli_n]) orelse full;
    if (n == 0) return false;

    sess.reset();
    for (ids[0..n], 0..) |tok, i| sess.forward(tok, i == n - 1) catch return false;
    sess.snapshot(snap) catch return false;
    @memcpy(prompt_cache.token_ids[0..n], ids[0..n]);
    prompt_cache.token_count = n;
    return true;
}

pub const ADAPTER_SLOT: u8 = 6;

pub fn isAutoloadableAdapter(hdr: *const storage.ModelSlotHeader) bool {
    return std.mem.eql(u8, hdr.getArch(), "lora") or std.mem.eql(u8, hdr.getArch(), "dora");
}

/// Reads ADAPTER_SLOT from `dev` and binds the adapter when the base model is ready.
/// Returns true when an adapter was bound, false when skipped (not ready, empty slot,
/// or non-adapter arch), or an error after unbinding any partial state.
pub fn autoloadAdapterFromStorage(dev: *storage.BlockDevice) !bool {
    if (!ready or !dev.present) return false;
    const hdr = dev.readModelSlotHeader(ADAPTER_SLOT) orelse {
        adapter_last_error = null;
        return false;
    };
    if (!isAutoloadableAdapter(&hdr)) {
        adapter_last_error = null;
        return false;
    }
    adapter_last_error = null;
    errdefer |err| {
        adapter_last_error = @errorName(err);
        adapterUnbind();
    }
    try adapterBegin(@intCast(hdr.model_bytes));
    if (dev.readModelSlot(ADAPTER_SLOT, adapter_buf) == null) return error.DmaReadFailed;
    try adapterCommit();
    return true;
}

pub var adapter_buf: []u8 = &.{};
pub var adapter_bound: bool = false;
pub var adapter_last_error: ?[]const u8 = null;
pub var log_fn: ?*const fn (msg: []const u8) void = null;
/// Forward passes in progress. tier2Yield polls the network, so adapter endpoints must refuse while > 0.
pub var forward_active: u32 = 0;
/// Reese attractor pacer on the Tier-2 sampler. Off: the plain 1.15x repetition penalty (A/B switch).
pub var pacer_on: bool = false; // A/B 2026-11-08: off gave 124/250 vs 120/250 at temperature 0 (GSM8K 28 vs 24)
pub var adapter_name: [64]u8 = [_]u8{0} ** 64;
pub var adapter_name_len: usize = 0;
pub var adapter_pairs: usize = 0;
pub var adapter_rank: usize = 0;
pub var adapter_bytes: usize = 0;

pub const MAX_ADAPTER_PAIRS: usize = 256;
pub var lora_pairs: [MAX_ADAPTER_PAIRS]lora.LoraPair = undefined;
pub var lora_pair_count: usize = 0;
var status_buf: [128]u8 = undefined;

fn allocAdapter(bytes: usize) ?[]u8 {
    if (builtin.os.tag == .uefi) {
        const bs = std.os.uefi.system_table.boot_services orelse return null;
        const pages = bs.allocatePages(.any, .loader_data, (bytes + 4095) / 4096) catch return null;
        const p: [*]u8 = @ptrCast(pages.ptr);
        return p[0..bytes];
    }
    return std.heap.page_allocator.alloc(u8, bytes) catch null;
}

fn freeAdapter(mem: []u8) void {
    if (mem.len == 0) return;
    if (builtin.os.tag == .uefi) {
        const bs = std.os.uefi.system_table.boot_services orelse return;
        const p: [*]align(4096) std.os.uefi.Page = @ptrCast(@alignCast(mem.ptr));
        bs.freePages(p[0 .. (mem.len + 4095) / 4096]) catch {};
        return;
    }
    std.heap.page_allocator.free(mem);
}

/// Bumped on every (un)bind: lora_pairs[] addresses are reused, so the GPU copies are keyed on this too.
pub var adapter_gen: u32 = 0;

pub fn clearLoraBindings() void {
    adapter_gen +%= 1;
    prompt_cache_stale = true;
    if (!ready) return;
    for (model.layers) |*l| {
        l.wq.lora = null;
        l.wk.lora = null;
        l.wv.lora = null;
        l.wo.lora = null;
        if (l.shortconv_in) |*t| t.lora = null;
        if (l.shortconv_out) |*t| t.lora = null;
        l.w_gate.lora = null;
        l.w_down.lora = null;
        l.w_up.lora = null;
    }
}

pub fn adapterUnbind() void {
    clearLoraBindings();
    if (adapter_buf.len > 0) {
        freeAdapter(adapter_buf);
        adapter_buf = &.{};
    }
    adapter_bound = false;
    adapter_pairs = 0;
    adapter_rank = 0;
    adapter_bytes = 0;
    adapter_name_len = 0;
    lora_pair_count = 0;
}

pub fn adapterBegin(bytes: usize) !void {
    if (bytes > 256 * 1024 * 1024) return error.TooLarge;
    if (bytes < ksf.SECTOR_SIZE) return error.TooSmall;
    if (adapter_buf.len > 0 or adapter_bound) {
        adapterUnbind();
    }
    const buf = allocAdapter(bytes) orelse return error.OutOfMemory;
    adapter_buf = buf;
    adapter_bytes = bytes;
}

pub fn adapterWriteChunk(off: usize, chunk: []const u8) !void {
    if (adapter_buf.len == 0) return error.NotAllocated;
    if (off + chunk.len > adapter_buf.len) return error.OutOfBounds;
    @memcpy(adapter_buf[off .. off + chunk.len], chunk);
}

pub fn findLayerTensor(base_name: []const u8) ?*llm.Tensor {
    if (!ready) return null;
    if (!std.mem.startsWith(u8, base_name, "blk.")) return null;
    const rest = base_name["blk.".len..];
    const dot_idx = std.mem.indexOfScalar(u8, rest, '.') orelse return null;
    const layer_idx = std.fmt.parseInt(usize, rest[0..dot_idx], 10) catch return null;
    if (layer_idx >= model.layers.len) return null;

    const mod_name = rest[dot_idx + 1 ..];
    const l = &model.layers[layer_idx];

    if (std.mem.eql(u8, mod_name, "attn_q.weight")) return if (l.is_shortconv or l.is_ssm) null else &l.wq;
    if (std.mem.eql(u8, mod_name, "attn_k.weight")) return if (l.is_shortconv or l.is_ssm) null else &l.wk;
    if (std.mem.eql(u8, mod_name, "attn_v.weight")) return if (l.is_shortconv or l.is_ssm) null else &l.wv;
    if (std.mem.eql(u8, mod_name, "attn_output.weight")) return if (l.is_shortconv or l.is_ssm) null else &l.wo;
    if (std.mem.eql(u8, mod_name, "shortconv.in_proj.weight")) {
        if (l.shortconv_in != null) return &l.shortconv_in.?;
        return null;
    }
    if (std.mem.eql(u8, mod_name, "shortconv.out_proj.weight")) {
        if (l.shortconv_out != null) return &l.shortconv_out.?;
        return null;
    }
    if (std.mem.eql(u8, mod_name, "ffn_gate.weight")) return &l.w_gate;
    if (std.mem.eql(u8, mod_name, "ffn_down.weight")) return &l.w_down;
    if (std.mem.eql(u8, mod_name, "ffn_up.weight")) return &l.w_up;

    return null;
}

fn resetAdapterBindings(msg: []const u8) void {
    clearLoraBindings();
    adapter_bound = false;
    adapter_pairs = 0;
    adapter_rank = 0;
    adapter_name_len = 0;
    lora_pair_count = 0;
    if (ready) status_msg = msg;
}

pub fn adapterCommit() !void {
    if (adapter_buf.len == 0) {
        resetAdapterBindings("NotAllocated");
        return error.NotAllocated;
    }
    const hdr = ksf.verify(adapter_buf, 0) catch |err| {
        resetAdapterBindings(@errorName(err));
        return err;
    };
    if (!std.mem.eql(u8, hdr.getArch(), "lora")) {
        resetAdapterBindings("InvalidArchitecture");
        return error.InvalidArchitecture;
    }
    if (!ready) {
        resetAdapterBindings("ModelNotReady");
        return error.ModelNotReady;
    }

    const hp = ksf.parseHpBlock(adapter_buf) catch |err| {
        resetAdapterBindings(@errorName(err));
        return err;
    };
    const base_arch = hp.getBaseArch();
    const base_blocks = hp.getBaseBlockCount();
    if (base_arch.len > 0 and !std.mem.eql(u8, base_arch, model.arch)) {
        resetAdapterBindings(std.fmt.bufPrint(&status_buf, "adapter base_arch mismatch: expected {s}, got {s}", .{ model.arch, base_arch }) catch "adapter base_arch mismatch");
        return error.BaseArchMismatch;
    }
    if (base_blocks != 0 and @as(usize, base_blocks) != model.cfg.n_layer) {
        resetAdapterBindings(std.fmt.bufPrint(&status_buf, "adapter base_block_count mismatch: expected {d}, got {d}", .{ model.cfg.n_layer, base_blocks }) catch "adapter base_block_count mismatch");
        return error.BaseBlockCountMismatch;
    }

    const tensor_descs = ksf.parseTensorTable(adapter_buf, hdr.tensor_table_lba, hdr.tensor_count);
    if (tensor_descs.len != hdr.tensor_count or hdr.tensor_count % 2 != 0) {
        resetAdapterBindings("InvalidTensorCount");
        return error.InvalidTensorCount;
    }
    const num_pairs = hdr.tensor_count / 2;
    if (num_pairs > MAX_ADAPTER_PAIRS) {
        resetAdapterBindings("TooManyPairs");
        return error.TooManyPairs;
    }

    clearLoraBindings();
    lora_pair_count = 0;
    var common_rank: usize = 0;

    for (0..num_pairs) |pi| {
        const da = &tensor_descs[pi * 2];
        const db = &tensor_descs[pi * 2 + 1];

        const name_a = da.getName();
        const name_b = db.getName();
        if (!std.mem.endsWith(u8, name_a, ".lora_a") or !std.mem.endsWith(u8, name_b, ".lora_b")) {
            resetAdapterBindings("InvalidTensorName");
            return error.InvalidTensorName;
        }
        const base_a = name_a[0 .. name_a.len - ".lora_a".len];
        const base_b = name_b[0 .. name_b.len - ".lora_b".len];
        if (!std.mem.eql(u8, base_a, base_b)) {
            resetAdapterBindings("NameMismatch");
            return error.NameMismatch;
        }

        const in = da.dims[0];
        const r_a = da.dims[1];
        const r_b = db.dims[0];
        const out = db.dims[1];

        if (r_a != r_b or r_a == 0) {
            resetAdapterBindings("RankMismatch");
            return error.RankMismatch;
        }
        if (common_rank == 0) common_rank = r_a;

        const target_ten = findLayerTensor(base_a) orelse {
            resetAdapterBindings("TargetTensorNotFound");
            return error.TargetTensorNotFound;
        };

        if (target_ten.ne0 != in or target_ten.ne1 != out) {
            resetAdapterBindings("DimensionMismatch");
            return error.DimensionMismatch;
        }

        const off_a = @as(usize, @intCast(da.lba_offset)) * ksf.SECTOR_SIZE;
        const off_b = @as(usize, @intCast(db.lba_offset)) * ksf.SECTOR_SIZE;
        const sz_a = @as(usize, @intCast(da.byte_size));
        const sz_b = @as(usize, @intCast(db.byte_size));
        if (off_a + sz_a > adapter_buf.len or off_b + sz_b > adapter_buf.len) {
            resetAdapterBindings("TensorOutOfBounds");
            return error.TensorOutOfBounds;
        }
        if (sz_a != in * r_a * @sizeOf(f32) or sz_b != out * r_b * @sizeOf(f32)) {
            resetAdapterBindings("InvalidByteSize");
            return error.InvalidByteSize;
        }

        const ptr_a: [*]const f32 = @ptrCast(@alignCast(adapter_buf.ptr + off_a));
        const ptr_b: [*]const f32 = @ptrCast(@alignCast(adapter_buf.ptr + off_b));

        lora_pairs[pi] = lora.LoraPair{
            .a = ptr_a[0 .. r_a * in],
            .b = ptr_b[0 .. out * r_b],
            .r = r_a,
            .in = in,
            .out = out,
        };

        target_ten.lora = &lora_pairs[pi];
        lora_pair_count += 1;
    }

    adapter_bound = true;
    adapter_pairs = num_pairs;
    adapter_rank = common_rank;
    const mname = hdr.getName();
    const clen = @min(mname.len, adapter_name.len);
    @memset(&adapter_name, 0);
    @memcpy(adapter_name[0..clen], mname[0..clen]);
    adapter_name_len = clen;
    adapter_bytes = adapter_buf.len;
    status_msg = "ready";
    prompt_cache_stale = true;
}

pub fn unload() void {
    adapterUnbind();
    ready = false;
    status_msg = "unloaded";
    active_slot = null;
    prompt_cache.valid = false;
}

pub fn setPagingMode(mode: llm.layer_pager.PagingMode) void {
    if (model.pager) |p| {
        p.mode = mode;
    }
}

pub fn getPager() ?*llm.layer_pager.LayerWeightPager {
    return model.pager;
}

/// Auto-detects KSF or GGUF decoder and allocates its session. `alloc` must be durable (UEFI pages).
pub fn initFromBlob(alloc: std.mem.Allocator, blob: []const u8) void {
    adapterUnbind();
    // Fact keys and mu belong to the old weights. A KSF load below restores its own saved membrane.
    probe_blob = null;
    if (reese.reese_initialized) reese.global_reese.plasticity.clearFacts();
    const is_ksf = blob.len >= 4 and std.mem.readInt(u32, blob[0..4], .little) == ksf.KSF_MAGIC;
    if (is_ksf) {
        model = llm.Model.initFromKsf(alloc, blob, CTX_CAP) catch |err| {
            status_msg = @errorName(err);
            return;
        };
    } else {
        model = llm.Model.init(alloc, blob, CTX_CAP) catch |err| {
            status_msg = @errorName(err);
            return;
        };
    }
    sess = llm.Session.init(alloc, &model) catch |err| {
        status_msg = @errorName(err);
        return;
    };
    blob_bytes = blob.len;
    blob_slice = blob;
    ready = true;
    status_msg = "ready";
    llm.debug_nan_layer = -1;
    @memset(&llm.debug_nan_stage, 0);
    @memcpy(llm.debug_nan_stage[0..4], "none");
    initPromptCache(alloc);

    diag_chunk_count = @min(DIAG_MAX_CHUNKS, (blob.len + DIAG_CHUNK_BYTES - 1) / DIAG_CHUNK_BYTES);
    for (0..diag_chunk_count) |ci| {
        const s = ci * DIAG_CHUNK_BYTES;
        const e = @min(blob.len, s + DIAG_CHUNK_BYTES);
        diag_chunk_hashes[ci] = std.hash.Wyhash.hash(0, blob[s..e]);
    }
    diag_layers_hash = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(model.layers));
    diag_vocab_hash = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(model.tokenizer.tokens));
    diag_cache_hash = computeCacheHash();
}

/// Metadata arena bytes a model needs: the model metadata (index, tokenizer, layer table)
/// plus the session state at CTX_CAP tokens.
pub fn metaBytesFor(cfg: llm.Config, model_bytes: usize) usize {
    // A non-causal model also holds the input and the query sequence.
    const seq = if (cfg.causal) 0 else 2 * cfg.ctx * cfg.d_model * @sizeOf(f32);
    // The prompt cache keeps a 128-token copy of the KV cache beside the session.
    const snap = 2 * cfg.n_layer * 128 * cfg.kvDim() * @sizeOf(f32) + cfg.vocab * @sizeOf(f32);
    const need = model_bytes + llm.Model.sessionBytes(cfg) + seq + snap;
    // The margin covers the batch buffers that sessionBytes leaves out.
    return need + need / 8;
}

/// Measures the metadata arena a model needs. The probe loads the model into a scratch
/// arena, so the answer holds the model's own metadata plus its session state.
/// Returns null when the blob does not parse as a model.
fn probeMetaBytes(blob: []const u8) ?usize {
    const alloc_fn = page_alloc_fn orelse return null;
    const free_fn = page_free_fn orelse return null;
    const is_ksf = blob.len >= 4 and std.mem.readInt(u32, blob[0..4], .little) == ksf.KSF_MAGIC;
    var probe: usize = META_PROBE_BYTES;
    while (probe <= META_MAX_BYTES) : (probe *= 2) {
        const scratch = alloc_fn(probe) orelse return null;
        var fba = std.heap.FixedBufferAllocator.init(scratch);
        const res = if (is_ksf)
            llm.Model.initFromKsf(fba.allocator(), blob, CTX_CAP)
        else
            llm.Model.init(fba.allocator(), blob, CTX_CAP);
        if (res) |m| {
            const need = metaBytesFor(m.cfg, fba.end_index);
            free_fn(scratch);
            return need;
        } else |err| {
            free_fn(scratch);
            // A broken model stays broken; only a small probe arena is worth another try.
            if (err != error.OutOfMemory) return null;
        }
    }
    return null;
}

/// Loads `blob` into a metadata arena sized from the model instead of a fixed cap. The
/// arena grows when the model needs more room and fails closed with OutOfMemory at
/// META_MAX_BYTES. Returns true when the model is ready.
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
            // Free the old arena before the larger allocation, the weight buffer pattern.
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
            // The model itself is broken: keep its own error and release the arena.
            if (meta_buf.len > 0) {
                free_fn(meta_buf);
                meta_buf = &.{};
            }
            return false;
        }
        // The model needs more room than the probe found: free the arena, grow, retry.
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

pub const PrefillVerify = struct { tokens: usize, max_diff: f32, argmax_seq: usize, argmax_pf: usize, seq_ms: u64, pf_ms: u64, route_diff: u64 = 0 };

/// Prefills one fixed multi-chunk prompt per token and then with prefillLfm, and compares the
/// last-token logits. Resets the session (the prompt cache restores on the next request).
pub fn verifyPrefill(limit: usize, yield: *const fn () void) !PrefillVerify {
    forward_active += 1;
    defer forward_active -= 1;
    if (!ready) return error.NotLoaded;
    if (sess.pf_x.len == 0) return error.NoPrefillBuffers;
    const clock = @import("cpuid.zig").CpuFeatures;
    var buf: [4096]u8 = undefined;
    const text = try std.fmt.bufPrint(&buf, "<|im_start|>system\n{s}<|im_end|>\n<|im_start|>user\n{s}<|im_end|>\n<|im_start|>assistant\n", .{ DEFAULT_SYSTEM_PROMPT, "Kyaotik is a bare-metal unikernel written in Zig. It boots over the network through UEFI, " ++
        "loads model weights from NVMe slots, and serves an HTTP API on port 8080. Each node runs one kernel image, and the kernel " ++
        "schedules inference across every core with a work-stealing pool. Explain in three sentences why a unikernel can serve " ++
        "a language model with lower latency than a general-purpose operating system, and name one risk of the design." });
    const ids = &gen_ids;
    const n = @min(limit, encodeWithBos(text, ids)); // a short prefix leaves little room for drift to compound
    if (n < 2) return error.PromptTooShort;
    const v = model.cfg.vocab;
    const ref = sess.batch_logits[0..v];

    sess.reset(); // reset() also zeroes moe_expert_hits, so each run's histogram starts at 0
    const t0 = clock.getMonotonicMs();
    for (ids[0 .. n - 1]) |tok| try runPass(tok, false, yield);
    try runPass(ids[n - 1], true, yield);
    const seq_ms = clock.getMonotonicMs() -% t0;
    @memcpy(ref, sess.logits[0..v]);
    const h1 = sess.moe_expert_hits;

    sess.reset();
    const t1 = clock.getMonotonicMs();
    var i: usize = 0;
    while (i + 1 < n) {
        const end = @min(n - 1, i + llm.SEQ_CHUNK);
        try sess.prefillLfm(ids[i..end], yield);
        i = end;
    }
    try runPass(ids[n - 1], true, yield);
    const pf_ms = clock.getMonotonicMs() -% t1;

    var r: PrefillVerify = .{ .tokens = n, .max_diff = 0, .argmax_seq = 0, .argmax_pf = 0, .seq_ms = seq_ms, .pf_ms = pf_ms };
    // Expert-pick histogram difference: 0 means both runs routed every (token, layer) the same way, up to swaps.
    for (h1, sess.moe_expert_hits) |a, b| r.route_diff += @abs(@as(i64, a) - b);
    for (0..v) |k| {
        r.max_diff = @max(r.max_diff, @abs(ref[k] - sess.logits[k]));
        if (ref[k] > ref[r.argmax_seq]) r.argmax_seq = k;
        if (sess.logits[k] > sess.logits[r.argmax_pf]) r.argmax_pf = k;
    }
    sess.reset();
    return r;
}

pub const FirstToken = struct { tool_id: u32, tool_p: f32, tool_rank: usize, top: [5]u32, top_p: [5]f32 };

/// Next-token distribution after a rendered chat `prompt` (as generate prefills it), with the
/// plastic membrane on or bypassed: where `<|tool_call_start|>` ranks at the first reply position.
pub fn firstToken(prompt: []const u8, bypass: bool, yield: *const fn () void) !FirstToken {
    forward_active += 1;
    defer forward_active -= 1;
    if (!ready or !model.cfg.is_lfm) return error.NotLoaded;
    const ids = &gen_ids;
    const n = encodeWithBos(prompt, ids);
    if (n < 2 or n >= CTX_CAP) return error.BadPrompt;
    var r: FirstToken = .{ .tool_id = 0, .tool_p = 0, .tool_rank = 0, .top = [_]u32{0} ** 5, .top_p = [_]f32{0} ** 5 };
    for (model.tokenizer.tokens, 0..) |t, i| if (std.mem.eql(u8, t, "<|tool_call_start|>")) {
        r.tool_id = @intCast(i);
    };
    if (reese.reese_initialized) reese.slot_mask = reese.global_reese.plasticity.maskFor(ids[0..n]);
    reese.bypass = bypass;
    defer reese.bypass = false;
    sess.reset();
    var i: usize = 0;
    while (i + 1 < n) {
        const end = @min(n - 1, i + llm.SEQ_CHUNK);
        try sess.prefillLfm(ids[i..end], yield);
        i = end;
    }
    try runPass(ids[n - 1], true, yield);
    const lg = sess.logits[0..model.cfg.vocab];
    var mx: f32 = -3.4e38;
    for (lg) |v| mx = @max(mx, v);
    var sum: f32 = 0;
    for (lg) |v| sum += @exp(v - mx);
    const tool_l = lg[r.tool_id];
    for (lg) |v| {
        if (v > tool_l) r.tool_rank += 1;
    }
    r.tool_p = @exp(tool_l - mx) / sum;
    for (0..5) |k| {
        var best: usize = 0;
        var best_v: f32 = -3.4e38;
        for (lg, 0..) |v, j| {
            if (v > best_v and std.mem.indexOfScalar(u32, r.top[0..k], @intCast(j)) == null) {
                best_v = v;
                best = j;
            }
        }
        r.top[k] = @intCast(best);
        r.top_p[k] = @exp(best_v - mx) / sum;
    }
    sess.reset();
    return r;
}

pub fn tokenText(id: u32) []const u8 {
    return if (id < model.tokenizer.tokens.len) model.tokenizer.tokens[id] else "?";
}

/// Runs one resumable forward pass to completion, kicking `yield` every 4 layers and on completion.
pub fn runPass(token: u32, want_logits: bool, yield: *const fn () void) !void {
    try sess.begin(token);
    var layer_step: usize = 0;
    while (!sess.step(want_logits)) {
        layer_step += 1;
        if (layer_step % 4 == 0) yield();
    }
    yield();
}

/// Applies 1.15x repetition penalty over recently generated tokens to prevent degeneration
pub fn applyRepetitionPenalty(logits: []f32, tokens: []const u32, penalty: f32) void {
    if (penalty <= 1.0 or tokens.len == 0) return;
    for (tokens, 0..) |tok, i| {
        if (std.mem.indexOfScalar(u32, tokens[0..i], tok) != null) continue; // once per distinct token
        if (tok < logits.len) {
            const v = logits[tok];
            if (v > 0) {
                logits[tok] = v / penalty;
            } else {
                logits[tok] = v * penalty;
            }
        }
    }
}

/// Applies a mild presence penalty (1.10x) against recent prompt tokens (excluding punctuation and control tokens)
pub fn applyPromptRepetitionPenalty(logits: []f32, prompt_tokens: []const u32, penalty: f32) void {
    if (penalty <= 1.0 or prompt_tokens.len == 0) return;
    const window = if (prompt_tokens.len > 256) prompt_tokens[prompt_tokens.len - 256 ..] else prompt_tokens;
    for (window, 0..) |tok, i| {
        if (tok < 256) continue;
        if (std.mem.indexOfScalar(u32, window[0..i], tok) != null) continue;
        if (tok < logits.len) {
            const v = logits[tok];
            if (v > 0) {
                logits[tok] = v / penalty;
            } else {
                logits[tok] = v * penalty;
            }
        }
    }
}

/// Detects cyclic loops of period L in 1..16 over candidate next token and history.
/// If an n-gram cycle repeats consecutively, returns true to break generation early.
/// ponytail: off for thinking models, whose worked arithmetic repeats short token patterns; max_tokens is the cap.
pub var repetition_loop_guard: bool = true;

pub fn isRepetitionLoop(history: []const u32, next_tok: u32) bool {
    if (!repetition_loop_guard) return false;
    const p = history.len;
    if (p < 3) return false;

    // Fast check: 1-token loop: e.g. A A A + A (4 in a row)
    if (next_tok == history[p - 1] and
        next_tok == history[p - 2] and
        next_tok == history[p - 3])
    {
        return true;
    }

    // 2-token cycle: e.g. A B A B A + B (3 repeats = 6 tokens)
    if (p >= 5 and
        next_tok == history[p - 2] and
        history[p - 1] == history[p - 3] and
        history[p - 2] == history[p - 4] and
        history[p - 3] == history[p - 5])
    {
        return true;
    }

    // Generalized n-gram cycle check for period L in 3..16 (2 full consecutive cycles)
    const max_period: usize = @min(16, (p + 1) / 2);
    var period: usize = 3;
    while (period <= max_period) : (period += 1) {
        if (next_tok != history[p - period]) continue;

        var matches: bool = true;
        var k: usize = 1;
        while (k < period) : (k += 1) {
            if (history[p - k] != history[p - period - k]) {
                matches = false;
                break;
            }
        }
        if (matches) return true;
    }

    return false;
}

/// Scans backwards through combined prompt and generated history to find 2-gram matches.
/// When the trailing 2-gram matches an earlier sequence, extracts up to 2 candidate tokens.
pub fn findLookaheadCandidates(history: []const u32, out_cands: *[2]u32) usize {
    if (history.len < 4) return 0;
    const g0 = history[history.len - 2];
    const g1 = history[history.len - 1];

    var i: usize = history.len - 3;
    while (true) {
        if (history[i] == g0 and history[i + 1] == g1) {
            var count: usize = 0;
            if (i + 2 < history.len - 1) {
                out_cands[0] = history[i + 2];
                count = 1;
                if (i + 3 < history.len - 1) {
                    out_cands[1] = history[i + 3];
                    count = 2;
                }
            }
            if (count > 0) return count;
        }
        if (i == 0) break;
        i -= 1;
    }
    return 0;
}

/// Autoregressive generate: encodes `prompt`, prefills, then emits up to `max_new` detokenized
/// chunks via `emit`, kicking `yield` between every layer. Greedy if temperature <= 0.
var gen_ids: [CTX_CAP + 1]u32 = undefined; // static: too large for the kernel stack
pub var last_prompt_tokens: usize = 0;
pub var last_hit_length: bool = false; // decode ended on the token budget, not on EOS/stop

/// Prompt length in tokens (BOS included); CTX_CAP + 1 means "over the cap".
pub fn promptTokens(prompt: []const u8) usize {
    return encodeWithBos(prompt, &gen_ids);
}

/// Emits one generated token. LFM2 tool-call markers are control tokens that decodeToken drops,
/// but the OpenAI layer needs them, so they are emitted by their vocabulary text.
fn emitToken(tok: u32, emit: *const fn ([]const u8) void) void {
    var tb: [256]u8 = undefined;
    const w = model.tokenizer.decodeToken(tok, &tb);
    if (w > 0) {
        emit(tb[0..w]);
    } else if (tok < model.tokenizer.tokens.len and std.mem.startsWith(u8, model.tokenizer.tokens[tok], "<|tool_call_")) {
        emit(model.tokenizer.tokens[tok]);
    }
}

const tool_grammar = @import("tool_grammar.zig");

/// Set by the OpenAI layer for one request that carries tools; null otherwise.
pub const ToolMode = struct {
    specs: []const tool_grammar.Spec,
    allow_force: bool, // last message is the user's: the threshold below may force a call
    required: bool = false, // tool_choice "required": always call
};
pub var tool_mode: ?ToolMode = null;
pub const DEFAULT_REPETITION_PENALTY: f32 = 1.15;
/// Set per request by handleReeseChat, which restores the default.
pub var repetition_penalty: f32 = DEFAULT_REPETITION_PENALTY;

/// ponytail: one global threshold, calibrated 2026-11-06 on 32 prompts with short tool descriptions:
/// 12/14 tool tasks have P(<|tool_call_start|>) >= 0.0012 at the first reply position, 0/18 no-tool
/// prompts do (max 0.00111). Thin margin; recalibrate with more prompts if false calls show up.
pub const TOOL_FORCE_P: f32 = 0.0012;
/// With a tool adapter bound (v1, 2026-11-08, 16 probe prompts): tool tasks >= 0.0359, no-tool prompts <= 0.0014.
pub const TOOL_FORCE_P_ADAPTER: f32 = 0.01;

/// Decides at the first reply position whether to call a tool (the model's own top choice, or
/// forced by TOOL_FORCE_P / tool_choice "required"); if so decodes `[name(args)]` greedily under
/// tool_grammar and emits it between the call markers. Returns the token count, or null for text.
fn toolCall(tm: ToolMode, budget: usize, emit: *const fn ([]const u8) void, yield: *const fn () void) !?usize {
    var start_id: ?u32 = null;
    var end_id: ?u32 = null;
    for (model.tokenizer.tokens, 0..) |t, i| {
        if (std.mem.eql(u8, t, "<|tool_call_start|>")) start_id = @intCast(i);
        if (std.mem.eql(u8, t, "<|tool_call_end|>")) end_id = @intCast(i);
    }
    const s_id = start_id orelse return null;
    const e_id = end_id orelse return null;
    if (budget < 8) return null;
    const lg = sess.logits[0..model.cfg.vocab];
    var mx: f32 = -3.4e38;
    for (lg) |v| mx = @max(mx, v);
    var sum: f32 = 0;
    for (lg) |v| sum += @exp(v - mx);
    const p = @exp(lg[s_id] - mx) / sum;
    if (!(lg[s_id] >= mx or tm.required or (tm.allow_force and p >= (if (adapter_bound) TOOL_FORCE_P_ADAPTER else TOOL_FORCE_P)))) return null;

    emitToken(s_id, emit);
    var produced: usize = 1;
    try runPass(s_id, true, yield);
    var g = tool_grammar.Grammar.init(tm.specs);
    var tb: [256]u8 = undefined;
    while (produced + 1 < budget and !llm.stop_requested) {
        // Highest-logit token whose text keeps the call valid (only tokens above the running best are checked).
        var best: ?u32 = null;
        var best_v: f32 = -3.4e38;
        for (lg, 0..) |v, j| {
            if (v <= best_v) continue;
            const w = model.tokenizer.decodeToken(@intCast(j), &tb);
            if (!g.accepts(tb[0..w])) continue;
            best = @intCast(j);
            best_v = v;
        }
        const tok = best orelse break;
        const w = model.tokenizer.decodeToken(tok, &tb);
        _ = g.feedAll(tb[0..w]);
        emitToken(tok, emit);
        produced += 1;
        if (g.done()) {
            emitToken(e_id, emit);
            return produced + 1;
        }
        try runPass(tok, true, yield);
    }
    return produced; // budget or stop hit mid-call: the parser reports it as content
}

/// GPU-only token path, installed by nv_gspboot (POST /api/nv/chat). reset(ids) starts a sequence and returns how
/// many leading prompt tokens its prefix cache already holds (null: use the CPU path); forward(tok, pos,
/// want_logits) runs one token and returns the logits (null: GPU failure).
pub const GpuDecoder = struct {
    reset: *const fn ([]const u32) ?usize,
    forward: *const fn (u32, u32, bool) ?[]f32,
    ctx: usize,
};
pub var gpu_decoder: ?GpuDecoder = null;
pub var gpu_generations: u64 = 0;
pub var gpu_failures: u64 = 0;

/// The decode loop of generate() on the GPU decoder (no PLD speculation, no prompt cache). Returns false when the
/// GPU declined before any output (the caller then runs the CPU path); a mid-run GPU failure ends the reply and
/// uninstalls the decoder.
fn generateGpu(gd: GpuDecoder, ids: []u32, n: usize, budget: usize, temperature: f32, seed: u64, emit: *const fn ([]const u8) void, yield: *const fn () void, t0: u64) !bool {
    const start = gd.reset(ids[0..n]) orelse return false;
    gpu_generations += 1;
    last_cache_hit = start > 0;
    llm.stop_requested = false;
    var logits: []f32 = undefined;
    for (ids[start..n], start..) |tok, i| {
        if (llm.stop_requested) return true;
        logits = gd.forward(tok, @intCast(i), i == n - 1) orelse {
            gpu_failures += 1;
            gpu_decoder = null;
            return false; // nothing emitted yet: the CPU path takes the request
        };
        yield();
    }
    var rng = seed ^ 0x9E3779B97F4A7C15;
    var produced: usize = 0;
    const GenHist = struct {
        var h: [CTX_CAP]u32 = undefined; // static: replies past 1024 tokens overran a stack array; budget < CTX_CAP
    };
    const gen_history = &GenHist.h;
    if (reese.reese_initialized) {
        reese.global_reese.pacer.reset();
        if (temperature <= 0) reese.global_reese.attractor = reese.global_reese.attractor_origin;
    }
    while (produced < budget) {
        if (llm.stop_requested) break;
        const hist_slice = if (produced > 256) gen_history[produced - 256 .. produced] else gen_history[0..@min(produced, gen_history.len)];
        var effective_temp = temperature;
        if (reese.reese_initialized and pacer_on) {
            _ = reese.global_reese.stepAttractor();
            effective_temp = reese.global_reese.pacer.applyPacing(logits, hist_slice, reese.global_reese.last_phase_x, reese.global_reese.last_lyapunov, temperature);
        } else {
            applyRepetitionPenalty(logits, hist_slice, repetition_penalty);
        }
        const next = llm.sample(logits, effective_temp, &rng);
        if (reese.reese_initialized and pacer_on) reese.global_reese.pacer.recordToken(next, reese.global_reese.last_phase_x);
        if (model.tokenizer.isEndOfGeneration(next) or isRepetitionLoop(gen_history[0..@min(produced, gen_history.len)], next)) break;
        if (produced < gen_history.len) gen_history[produced] = next;
        if (n + produced < ids.len) ids[n + produced] = next;
        emitToken(next, emit);
        produced += 1;
        if (llm.stop_requested or produced >= budget) break;
        logits = gd.forward(next, @intCast(n + produced - 1), true) orelse {
            gpu_failures += 1;
            gpu_decoder = null;
            break;
        };
        yield();
    }
    last_hit_length = produced >= budget;
    last_tokens = produced;
    last_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% t0;
    return true;
}

pub fn generate(prompt: []const u8, max_new: usize, temperature: f32, seed: u64, emit: *const fn ([]const u8) void, yield: *const fn () void) !void {
    forward_active += 1;
    defer forward_active -= 1;
    if (!ready) return error.NotLoaded;
    const t0 = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
    // Circadian work input (spec §4): chat, kaos_generate and agent paths all route through here.
    const work_t0 = @import("cpuid.zig").CpuFeatures.rdtsc();
    defer @import("circadian.zig").noteWorkCycles(@import("cpuid.zig").CpuFeatures.rdtsc() -% work_t0);
    const ids = &gen_ids;
    const n = encodeWithBos(prompt, ids);
    if (n == 0) return;
    last_prompt_tokens = n;
    last_hit_length = false;
    // One slot past CTX_CAP detects a prompt the tokenizer would otherwise truncate; keep >= 1 slot to decode.
    if (n >= CTX_CAP) return error.ContextLengthExceeded;
    const budget = @min(max_new, CTX_CAP - n);
    if (reese.reese_initialized) reese.slot_mask = reese.global_reese.plasticity.maskFor(ids[0..n]);

    // GPU-only decode (nv_gspboot, POST /api/nv/chat): same sampling/pacer as below, no PLD / tool grammar.
    if (gpu_decoder) |gd| if (tool_mode == null and n + budget <= gd.ctx) {
        if (try generateGpu(gd, ids, n, budget, temperature, seed, emit, yield, t0)) return;
    };

    var start_idx: usize = 0;
    last_cache_hit = promptCacheMatches(ids[0..n]);
    if (last_cache_hit) {
        sess.restore(&prompt_cache.snap.?);
        start_idx = prompt_cache.token_count;
    } else {
        sess.reset();
    }

    llm.stop_requested = false;
    // Prefill: every prompt token advances the KV cache; only the last needs logits.
    if (start_idx < n) {
        var i = start_idx;
        // LFM2: all but the last token in SEQ_CHUNK batches (one weight sweep per chunk).
        while (sess.pf_x.len > 0 and i + 1 < n) {
            if (llm.stop_requested) return;
            const end = @min(n - 1, i + llm.SEQ_CHUNK);
            try sess.prefillLfm(ids[i..end], yield);
            i = end;
        }
        for (ids[i..n], i..) |tok, j| {
            if (llm.stop_requested) return;
            try runPass(tok, j == n - 1, yield);
        }
    }
    if (tool_mode) |tm| if (try toolCall(tm, budget, emit, yield)) |calls_tokens| {
        last_hit_length = false;
        last_tokens = calls_tokens;
        last_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% t0;
        return;
    };

    var rng = seed ^ 0x9E3779B97F4A7C15;
    var produced: usize = 0;
    const GenHist = struct {
        var h: [CTX_CAP]u32 = undefined; // static: replies past 1024 tokens overran a stack array; budget < CTX_CAP
    };
    const gen_history = &GenHist.h;
    // PLD token history: gen_ids already holds the prompt and has CTX_CAP + 1 slots.
    const all_tokens: []u32 = ids[0..];

    if (reese.reese_initialized) {
        reese.global_reese.pacer.reset();
        // The pacer's repetition penalty depends on the attractor phase, which otherwise carries
        // over from earlier requests: temperature 0 must give the same text for the same prompt.
        if (temperature <= 0) reese.global_reese.attractor = reese.global_reese.attractor_origin;
    }

    while (produced < budget) {
        if (llm.stop_requested) break;
        const hist_slice = if (produced > 256) gen_history[produced - 256 .. produced] else gen_history[0..produced];
        var effective_temp = temperature;
        if (reese.reese_initialized and pacer_on) {
            _ = reese.global_reese.stepAttractor();
            effective_temp = reese.global_reese.pacer.applyPacing(
                sess.logits,
                hist_slice,
                reese.global_reese.last_phase_x,
                reese.global_reese.last_lyapunov,
                temperature,
            );
        } else {
            applyRepetitionPenalty(sess.logits, hist_slice, repetition_penalty);
        }
        const next = llm.sample(sess.logits, effective_temp, &rng);
        if (reese.reese_initialized and pacer_on) {
            reese.global_reese.pacer.recordToken(next, reese.global_reese.last_phase_x);
        }
        if (model.tokenizer.isEndOfGeneration(next) or isRepetitionLoop(gen_history[0..produced], next)) break;
        if (produced < gen_history.len) {
            gen_history[produced] = next;
        }
        if (n + produced < all_tokens.len) {
            all_tokens[n + produced] = next;
        }
        emitToken(next, emit);
        produced += 1;
        if (llm.stop_requested or produced >= budget) break;

        // Prompt Lookahead Decoding (PLD): speculative multi-token emission
        const total_tokens = @min(n + produced, all_tokens.len);
        var cands: [2]u32 = undefined;
        const n_cands = if (lookahead_enabled and !model.cfg.is_qwen35 and !model.layers[0].is_ssm and sess.pos + 3 < model.cfg.ctx)
            findLookaheadCandidates(all_tokens[0..total_tokens], &cands)
        else
            0;

        if (n_cands == 0) {
            runPass(next, true, yield) catch break;
        } else if (n_cands == 1) {
            lookahead_attempts += 1;
            const base_pos = sess.pos;
            const batch_toks = [_]u32{ next, cands[0] };
            yield();
            sess.forwardBatch(&batch_toks, true) catch {
                runPass(next, true, yield) catch break;
                continue;
            };
            yield();
            const vocab = model.cfg.vocab;
            const h_slice0 = if (produced > 64) gen_history[produced - 64 .. produced] else gen_history[0..produced];
            applyRepetitionPenalty(sess.batch_logits[0..vocab], h_slice0, repetition_penalty);
            const target0 = llm.sample(sess.batch_logits[0..vocab], temperature, &rng);

            if (target0 == cands[0]) {
                lookahead_hits += 1;
                if (model.tokenizer.isEndOfGeneration(cands[0]) or isRepetitionLoop(gen_history[0..produced], cands[0])) {
                    if (produced < gen_history.len) gen_history[produced] = cands[0];
                    if (n + produced < all_tokens.len) all_tokens[n + produced] = cands[0];
                    emitToken(cands[0], emit);
                    produced += 1;
                    break;
                }
                if (produced < gen_history.len) gen_history[produced] = cands[0];
                if (n + produced < all_tokens.len) all_tokens[n + produced] = cands[0];
                emitToken(cands[0], emit);
                produced += 1;
            } else {
                sess.pos = base_pos + 1;
                if (model.tokenizer.isEndOfGeneration(target0) or isRepetitionLoop(gen_history[0..produced], target0)) {
                    if (produced < gen_history.len) gen_history[produced] = target0;
                    if (n + produced < all_tokens.len) all_tokens[n + produced] = target0;
                    emitToken(target0, emit);
                    produced += 1;
                    break;
                }
                if (produced < gen_history.len) gen_history[produced] = target0;
                if (n + produced < all_tokens.len) all_tokens[n + produced] = target0;
                emitToken(target0, emit);
                produced += 1;
                runPass(target0, true, yield) catch break;
            }
        } else {
            lookahead_attempts += 1;
            const base_pos = sess.pos;
            const batch_toks = [_]u32{ next, cands[0], cands[1] };
            yield();
            sess.forwardBatch(&batch_toks, true) catch {
                runPass(next, true, yield) catch break;
                continue;
            };
            yield();
            const vocab = model.cfg.vocab;
            const h_slice0 = if (produced > 64) gen_history[produced - 64 .. produced] else gen_history[0..produced];
            applyRepetitionPenalty(sess.batch_logits[0..vocab], h_slice0, repetition_penalty);
            const target0 = llm.sample(sess.batch_logits[0..vocab], temperature, &rng);

            if (target0 != cands[0]) {
                sess.pos = base_pos + 1;
                if (model.tokenizer.isEndOfGeneration(target0) or isRepetitionLoop(gen_history[0..produced], target0)) {
                    if (produced < gen_history.len) gen_history[produced] = target0;
                    if (n + produced < all_tokens.len) all_tokens[n + produced] = target0;
                    emitToken(target0, emit);
                    produced += 1;
                    break;
                }
                if (produced < gen_history.len) gen_history[produced] = target0;
                if (n + produced < all_tokens.len) all_tokens[n + produced] = target0;
                emitToken(target0, emit);
                produced += 1;
                runPass(target0, true, yield) catch break;
            } else {
                lookahead_hits += 1;
                if (model.tokenizer.isEndOfGeneration(cands[0]) or isRepetitionLoop(gen_history[0..produced], cands[0])) {
                    sess.pos = base_pos + 2;
                    if (produced < gen_history.len) gen_history[produced] = cands[0];
                    if (n + produced < all_tokens.len) all_tokens[n + produced] = cands[0];
                    emitToken(cands[0], emit);
                    produced += 1;
                    break;
                }
                if (produced < gen_history.len) gen_history[produced] = cands[0];
                if (n + produced < all_tokens.len) all_tokens[n + produced] = cands[0];
                emitToken(cands[0], emit);
                produced += 1;

                if (produced >= budget or llm.stop_requested) {
                    sess.pos = base_pos + 2;
                    break;
                }

                const h_slice1 = if (produced > 64) gen_history[produced - 64 .. produced] else gen_history[0..produced];
                applyRepetitionPenalty(sess.batch_logits[vocab .. 2 * vocab], h_slice1, repetition_penalty);
                const target1 = llm.sample(sess.batch_logits[vocab .. 2 * vocab], temperature, &rng);

                if (target1 == cands[1]) {
                    lookahead_hits += 1;
                    if (model.tokenizer.isEndOfGeneration(cands[1]) or isRepetitionLoop(gen_history[0..produced], cands[1])) {
                        if (produced < gen_history.len) gen_history[produced] = cands[1];
                        if (n + produced < all_tokens.len) all_tokens[n + produced] = cands[1];
                        emitToken(cands[1], emit);
                        produced += 1;
                        break;
                    }
                    if (produced < gen_history.len) gen_history[produced] = cands[1];
                    if (n + produced < all_tokens.len) all_tokens[n + produced] = cands[1];
                    emitToken(cands[1], emit);
                    produced += 1;
                } else {
                    sess.pos = base_pos + 2;
                    if (model.tokenizer.isEndOfGeneration(target1) or isRepetitionLoop(gen_history[0..produced], target1)) {
                        if (produced < gen_history.len) gen_history[produced] = target1;
                        if (n + produced < all_tokens.len) all_tokens[n + produced] = target1;
                        emitToken(target1, emit);
                        produced += 1;
                        break;
                    }
                    if (produced < gen_history.len) gen_history[produced] = target1;
                    if (n + produced < all_tokens.len) all_tokens[n + produced] = target1;
                    emitToken(target1, emit);
                    produced += 1;
                    runPass(target1, true, yield) catch break;
                }
            }
        }
    }
    last_hit_length = produced >= budget;
    last_tokens = produced;
    last_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% t0;
}

/// Discrete masked diffusion decoding using Clifford Strange Attractor consensus noise.
pub fn diffuse(prompt: []const u8, max_new: usize, steps: u16, temperature: f32, seed: u64, emit: *const fn ([]const u8) void, yield: *const fn () void) !void {
    if (!ready) return error.NotLoaded;
    const t0 = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
    const ids = &gen_ids;
    const n = encodeWithBos(prompt, ids);
    if (n == 0) return;
    last_prompt_tokens = n;
    last_hit_length = false;
    if (n >= CTX_CAP) return error.ContextLengthExceeded;
    const budget = @min(max_new, CTX_CAP - n);
    if (budget == 0) return;

    var seed_32: [32]u8 = undefined;
    std.mem.writeInt(u64, seed_32[0..8], seed, .little);
    std.mem.writeInt(u64, seed_32[8..16], seed ^ 0x5555555555555555, .little);
    std.mem.writeInt(u64, seed_32[16..24], seed ^ 0xAAAAAAAAAAAAAAAA, .little);
    std.mem.writeInt(u64, seed_32[24..32], seed ^ 0x0123456789ABCDEF, .little);

    const mask_id = if (model.tokenizer.eos) |e| e else diffusion.DEFAULT_MASK_TOKEN_ID;
    const num_steps = if (steps == 0) 4 else steps;
    var sampler = diffusion.DiscreteDiffusionSampler(1024).init(seed_32, mask_id, num_steps);
    if (temperature > 0) {
        sampler.temperature = @intFromFloat(temperature * @as(f32, @floatFromInt(diffusion.FP_ONE)));
    }

    try sampler.setPrompt(ids[0..n]);
    try sampler.setGenLength(budget);

    var preds: [1024]u32 = [_]u32{0} ** 1024;
    var scores: [1024]i64 = [_]i64{0} ** 1024;

    while (!sampler.isFinished()) {
        if (llm.stop_requested) break;

        // Reset session and prefill prompt
        sess.reset();
        for (ids[0..n], 0..) |tok, i| {
            if (llm.stop_requested) return;
            try runPass(tok, i == n - 1, yield);
        }

        // Forward sweep through canvas to evaluate candidate predictions and confidence
        var pos = sampler.prompt_len;
        while (pos < sampler.canvas_len) : (pos += 1) {
            if (llm.stop_requested) break;
            const tok = sampler.canvas[pos];
            if (tok.is_masked and !tok.is_anchor) {
                var best_tok: u32 = 0;
                var max_logit: f32 = -std.math.inf(f32);
                const V = model.cfg.vocab;
                for (sess.logits[0..V], 0..) |l, idx| {
                    if (l > max_logit) {
                        max_logit = l;
                        best_tok = @intCast(idx);
                    }
                }
                preds[pos] = best_tok;

                // Confidence approximation in Q16.16: margin over runner-up
                var second_logit: f32 = -std.math.inf(f32);
                for (sess.logits[0..V], 0..) |l, idx| {
                    if (idx != best_tok and l > second_logit) {
                        second_logit = l;
                    }
                }
                const margin = @max(0.0, max_logit - second_logit);
                const conf_q16: i64 = @intFromFloat(@min(10.0, margin) * @as(f32, @floatFromInt(diffusion.FP_ONE)));
                scores[pos] = conf_q16;
            }
            try runPass(if (tok.is_masked) preds[pos] else tok.token_id, true, yield);
        }

        // Apply diffusion top-K transfer step
        _ = try sampler.step(preds[0..sampler.canvas_len], scores[0..sampler.canvas_len]);
        yield();
    }

    // Emit all generated tokens
    for (sampler.canvas[sampler.prompt_len..sampler.canvas_len]) |tok| {
        if (model.tokenizer.isEndOfGeneration(tok.token_id)) break;
        var tb: [256]u8 = undefined;
        const w = model.tokenizer.decodeToken(tok.token_id, &tb);
        if (w > 0) {
            emit(tb[0..w]);
        }
    }

    last_tokens = budget;
    last_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% t0;
}

// --- v2 resumable generation: one Session.step (one layer) per genStep, driven from the main
// loop so a long decode never blocks other requests. ---
const Gen = struct {
    active: bool = false,
    ids: [CTX_CAP]u32 = undefined,
    n_prompt: usize = 0,
    idx: usize = 0,
    phase: enum { prefill, decode } = .prefill,
    produced: usize = 0,
    max_new: usize = 0,
    temp: f32 = 0,
    rng: u64 = 0,
    cur_token: u32 = 0,
    t0: u64 = 0,
};
var gen: Gen = .{};
var gen_text: [12288]u8 = undefined; // accumulated output for async polling
var gen_text_len: usize = 0;

pub fn genActive() bool {
    return gen.active;
}
pub fn genProduced() usize {
    return gen.produced;
}
pub fn genText() []const u8 {
    return gen_text[0..gen_text_len];
}

/// Begin a streamed generation. Returns false if not ready / empty prompt.
pub fn genStart(prompt: []const u8, max_new: usize, temperature: f32, seed: u64) bool {
    if (!ready) return false;
    gen = .{};
    gen.n_prompt = encodeWithBos(prompt, &gen.ids);
    if (gen.n_prompt == 0) return false;
    if (reese.reese_initialized) reese.slot_mask = reese.global_reese.plasticity.maskFor(gen.ids[0..gen.n_prompt]);

    var start_idx: usize = 0;
    if (promptCacheMatches(gen.ids[0..gen.n_prompt])) {
        sess.restore(&prompt_cache.snap.?);
        start_idx = prompt_cache.token_count;
    } else {
        sess.reset();
    }

    gen.max_new = max_new;
    gen.temp = temperature;
    gen.rng = seed ^ 0x9E3779B97F4A7C15;
    gen.t0 = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
    gen_text_len = 0;

    if (reese.reese_initialized) {
        reese.global_reese.pacer.reset();
        // The pacer's repetition penalty depends on the attractor phase, which otherwise carries
        // over from earlier requests: temperature 0 must give the same text for the same prompt.
        if (temperature <= 0) reese.global_reese.attractor = reese.global_reese.attractor_origin;
    }

    if (start_idx < gen.n_prompt) {
        gen.phase = .prefill;
        gen.idx = start_idx;
        gen.cur_token = gen.ids[start_idx];
        sess.begin(gen.cur_token) catch return false;
    } else {
        gen.phase = .decode;
        gen.idx = start_idx;
        gen.cur_token = gen.ids[gen.n_prompt - 1];
    }
    gen.active = true;
    return true;
}

/// Advance generation by one layer. Returns a token's decoded text when one is produced this call,
/// else null. When the run finishes, genActive() goes false. `out` holds the decoded bytes.
pub fn genStep(out: []u8) ?[]const u8 {
    if (!gen.active) return null;
    const want = gen.phase == .decode or (gen.phase == .prefill and gen.idx == gen.n_prompt - 1);
    if (!sess.step(want)) return null; // one layer advanced; forward not yet complete
    // forward of gen.cur_token complete
    if (gen.phase == .prefill and gen.idx < gen.n_prompt - 1) {
        gen.idx += 1;
        gen.cur_token = gen.ids[gen.idx];
        sess.begin(gen.cur_token) catch {
            gen.active = false;
            return null;
        };
        return null;
    }
    gen.phase = .decode; // logits are ready
    const gen_start = gen.n_prompt;
    const hist_end = @min(gen_start + gen.produced, gen.ids.len);
    const hist_start = @min(gen_start, hist_end);
    const hist_slice = if (hist_end > hist_start + 256) gen.ids[hist_end - 256 .. hist_end] else gen.ids[hist_start..hist_end];
    var effective_temp = gen.temp;
    if (reese.reese_initialized and pacer_on) {
        _ = reese.global_reese.stepAttractor();
        effective_temp = reese.global_reese.pacer.applyPacing(
            sess.logits,
            hist_slice,
            reese.global_reese.last_phase_x,
            reese.global_reese.last_lyapunov,
            gen.temp,
        );
    } else {
        applyRepetitionPenalty(sess.logits, hist_slice, repetition_penalty);
    }
    const next = llm.sample(sess.logits, effective_temp, &gen.rng);
    if (reese.reese_initialized and pacer_on) {
        reese.global_reese.pacer.recordToken(next, reese.global_reese.last_phase_x);
    }
    if (model.tokenizer.isEndOfGeneration(next) or isRepetitionLoop(gen.ids[hist_start..hist_end], next) or gen.produced >= gen.max_new or hist_end >= gen.ids.len) {
        gen.active = false;
        last_tokens = gen.produced;
        last_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% gen.t0;
        return null;
    }
    if (gen_start + gen.produced < gen.ids.len) {
        gen.ids[gen_start + gen.produced] = next;
    }
    const wlen = model.tokenizer.decodeToken(next, out);
    if (wlen > 0) { // accumulate for async status polling
        const room = @min(wlen, gen_text.len - gen_text_len);
        @memcpy(gen_text[gen_text_len..][0..room], out[0..room]);
        gen_text_len += room;
    }
    gen.produced += 1;
    sess.begin(next) catch {
        gen.active = false;
    };
    gen.cur_token = next;
    if (gen.active) last_tokens = gen.produced;
    return if (wlen > 0) out[0..wlen] else null;
}

pub fn writeStatus(w: *std.Io.Writer) void {
    if (ready) {
        const fmt_str = if (model.gguf != null) "gguf" else "ksf";
        const hz = @import("cpuid.zig").CpuFeatures.tscHz();
        const tpms: u64 = if (hz > 0) @max(1, hz / 1000) else (1 << 20);
        const prefill_ms: f64 = @as(f64, @floatFromInt(sess.prefill_cycles)) / @as(f64, @floatFromInt(tpms));
        const layer_ms: f64 = @as(f64, @floatFromInt(sess.layer_cycles)) / @as(f64, @floatFromInt(tpms));
        const head_ms: f64 = @as(f64, @floatFromInt(sess.head_cycles)) / @as(f64, @floatFromInt(tpms));
        const shortconv_ms: f64 = @as(f64, @floatFromInt(sess.shortconv_cycles)) / @as(f64, @floatFromInt(tpms));
        const attn_ms: f64 = @as(f64, @floatFromInt(sess.attn_cycles)) / @as(f64, @floatFromInt(tpms));
        const moe_ms: f64 = @as(f64, @floatFromInt(sess.moe_cycles)) / @as(f64, @floatFromInt(tpms));
        const dense_ffn_ms: f64 = @as(f64, @floatFromInt(sess.dense_ffn_cycles)) / @as(f64, @floatFromInt(tpms));
        const tot_cycles = sess.layer_cycles +| sess.head_cycles;
        const head_pct: f64 = if (tot_cycles > 0) @as(f64, @floatFromInt(sess.head_cycles)) * 100.0 / @as(f64, @floatFromInt(tot_cycles)) else 0.0;
        const pld_rate: f64 = if (lookahead_attempts > 0) @as(f64, @floatFromInt(lookahead_hits)) / @as(f64, @floatFromInt(lookahead_attempts)) else 0.0;
        w.print("{{\"ready\":true,\"status\":\"ready\",\"model\":\"{s}\",\"format\":\"{s}\",\"arch\":\"{s}\",\"model_bytes\":{d},\"n_layer\":{d},\"ctx\":{d},\"vocab\":{d},\"last_tokens\":{d},\"last_ms\":{d},\"tok_per_s\":{d:.1},\"prefill_ms\":{d:.1},\"prefill_tokens\":{d},\"head_ms\":{d:.1},\"layer_ms\":{d:.1},\"shortconv_ms\":{d:.1},\"attn_ms\":{d:.1},\"moe_ms\":{d:.1},\"dense_ffn_ms\":{d:.1},\"head_pct\":{d:.1},\"head_calls\":{d},\"parallel\":{},\"lookahead_hits\":{d},\"lookahead_attempts\":{d},\"lookahead_rate\":{d:.2}", .{
            model.name,     fmt_str,            model.arch,                                                                                               blob_bytes,   model.cfg.n_layer,   model.cfg.ctx,   model.cfg.vocab,
            last_tokens,    last_ms,            if (last_ms > 0) @as(f64, @floatFromInt(last_tokens)) * 1000.0 / @as(f64, @floatFromInt(last_ms)) else 0, prefill_ms,   sess.prefill_tokens, head_ms,         layer_ms,
            shortconv_ms,   attn_ms,            moe_ms,                                                                                                   dense_ffn_ms, head_pct,            sess.head_calls, llm.pool != null,
            lookahead_hits, lookahead_attempts, pld_rate,
        }) catch {};
        var moe_active_experts: usize = 0;
        var moe_top_expert: usize = 0;
        var moe_top_hits: u32 = 0;
        for (sess.moe_expert_hits, 0..) |h, ei| {
            if (h > 0) moe_active_experts += 1;
            if (h > moe_top_hits) {
                moe_top_hits = h;
                moe_top_expert = ei;
            }
        }
        w.print(",\"moe_dispatches\":{d},\"moe_active_experts\":{d},\"moe_top_expert\":{d},\"moe_hits\":[", .{
            sess.moe_dispatches,
            moe_active_experts,
            moe_top_expert,
        }) catch {};
        for (sess.moe_expert_hits, 0..) |h, ei| {
            if (ei > 0) w.writeAll(",") catch {};
            w.print("{d}", .{h}) catch {};
        }
        w.writeAll("],\"moe_layer_top1\":[") catch {};
        for (sess.moe_layer_top1, 0..) |t1, li| {
            if (li > 0) w.writeAll(",") catch {};
            w.print("{d}", .{t1}) catch {};
        }
        w.writeAll("]") catch {};
        if (model.pager) |p| {
            w.print(",\"paging_mode\":\"{s}\",\"pager_flips\":{d},\"pager_hits\":{d},\"pager_misses\":{d},\"pager_streamed_bytes\":{d}", .{
                p.mode.asString(),
                p.flips_count,
                p.prefetch_hits,
                p.cache_misses,
                p.streamed_bytes,
            }) catch {};
        }
        var dirty_chunks: usize = 0;
        var first_dirty_mb: isize = -1;
        var last_dirty_mb: isize = -1;
        for (0..diag_chunk_count) |ci| {
            const s = ci * DIAG_CHUNK_BYTES;
            const e = @min(blob_slice.len, s + DIAG_CHUNK_BYTES);
            if (std.hash.Wyhash.hash(0, blob_slice[s..e]) != diag_chunk_hashes[ci]) {
                dirty_chunks += 1;
                const mb: isize = @intCast(ci * 4);
                if (first_dirty_mb == -1) first_dirty_mb = mb;
                last_dirty_mb = mb;
            }
        }
        const layers_dirty = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(model.layers)) != diag_layers_hash;
        const vocab_dirty = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(model.tokenizer.tokens)) != diag_vocab_hash;
        const cache_dirty = computeCacheHash() != diag_cache_hash;
        const top_tok = llm.argmax(sess.logits[0..model.cfg.vocab]);
        const top_logit: f32 = if (top_tok < sess.logits.len and !std.math.isNan(sess.logits[top_tok]) and !std.math.isInf(sess.logits[top_tok])) sess.logits[top_tok] else 0.0;
        const nan_stage_str = std.mem.sliceTo(&llm.debug_nan_stage, 0);
        w.print(",\"dirty_chunks\":{d},\"first_dirty_mb\":{d},\"last_dirty_mb\":{d},\"layers_dirty\":{},\"vocab_dirty\":{},\"cache_dirty\":{},\"nan_layer\":{d},\"nan_stage\":\"{s}\",\"embd_norm\":{d:.2},\"l0_norm\":{d:.2},\"hn_norm\":{d:.2},\"top_tok\":{d},\"top_logit\":{d:.2},\"weight_ptr\":{d},\"meta_ptr\":{d}", .{
            dirty_chunks,
            first_dirty_mb,
            last_dirty_mb,
            layers_dirty,
            vocab_dirty,
            cache_dirty,
            llm.debug_nan_layer,
            nan_stage_str,
            if (std.math.isNan(llm.diag_embd_norm) or std.math.isInf(llm.diag_embd_norm)) @as(f32, -1.0) else llm.diag_embd_norm,
            if (std.math.isNan(llm.diag_l0_norm) or std.math.isInf(llm.diag_l0_norm)) @as(f32, -1.0) else llm.diag_l0_norm,
            if (std.math.isNan(llm.diag_hn_norm) or std.math.isInf(llm.diag_hn_norm)) @as(f32, -1.0) else llm.diag_hn_norm,
            top_tok,
            top_logit,
            @intFromPtr(blob_slice.ptr),
            @intFromPtr(meta_buf.ptr),
        }) catch {};
        w.print(",\"generating\":{},\"gen_tokens\":{d},\"text\":{f},\"pacer_on\":{},\"forward_active\":{d},\"adapter\":{{\"bound\":{},\"name\":\"{s}\",\"pairs\":{d},\"rank\":{d},\"bytes\":{d},\"last_error\":{f}}}}}", .{
            gen.active,
            gen.produced,
            std.json.fmt(gen_text[0..gen_text_len], .{}),
            pacer_on,
            forward_active,
            adapter_bound,
            adapter_name[0..adapter_name_len],
            adapter_pairs,
            adapter_rank,
            adapter_bytes,
            std.json.fmt(adapter_last_error, .{}),
        }) catch {};
        return;
    } else {
        w.print("{{\"ready\":false,\"status\":\"{s}\",\"pacer_on\":{},\"forward_active\":{d},\"adapter\":{{\"bound\":{},\"name\":\"{s}\",\"pairs\":{d},\"rank\":{d},\"bytes\":{d},\"last_error\":{f}}}}}", .{
            status_msg,
            pacer_on,
            forward_active,
            adapter_bound,
            adapter_name[0..adapter_name_len],
            adapter_pairs,
            adapter_rank,
            adapter_bytes,
            std.json.fmt(adapter_last_error, .{}),
        }) catch {};
    }
}

// --- In-situ fact learning (keyed PlasticMembrane slots, see reese_lfm.zig) ---
// The membrane acts only on the final-layer state before the head, so every position's logits
// are head(h + delta(h)) and nothing upstream changes. Learning is therefore head-only:
// capture pre-membrane states once, then optimize the slot value against the output head.

const reese = @import("reese_lfm.zig");
const DIM = reese.PlasticMembrane.DIM;
const MAX_VOCAB = 65536;
// The membrane acts after the last layer, so a slot cannot reach the KV cache: it steers short
// answers only. Every steered token must win: a word split into subwords ("Zi"+"rcon") is only
// learned when each piece is top-1, or the prior completes the first piece ("Zi" -> "Zig").
const MAX_POS = 3; // answer tokens a fact steers
const PROBE_POS = 8; // trailing positions kept per probe
const ITERS = 12;

/// Max per-position KL(before || after) on the probe prompts. Calibration knob.
pub var kl_max: f32 = 0.05;

const PROBES = [_][]const u8{
    "Hello, how are you today?",
    "Write a haiku about the ocean.",
    "What is 17 times 23?",
    "Explain what a CPU cache is.",
    "Translate 'good morning' into French.",
    "List three primary colors.",
    "Who wrote Romeo and Juliet?",
    "Give me one tip for writing clean code.",
};

var probe_h: [PROBES.len][PROBE_POS][DIM]f32 = undefined;
var probe_n: [PROBES.len]usize = undefined;
var probe_blob: ?[*]const u8 = null;
var cap_h: [MAX_POS][DIM]f32 = undefined;
var logits2: [MAX_VOCAB]f32 = undefined;
var undo: reese.PlasticMembrane = undefined;

pub const LearnResult = struct {
    ok: bool,
    reason: []const u8,
    slot: usize = 0,
    positions: usize = 0,
    loss_before: f32 = 0,
    loss_after: f32 = 0,
    kl: f32 = 0,
    /// Every steered answer token is the argmax at its position with the new slot applied.
    anchor_top: bool = false,
    /// |delta| / tau. Below 1 = the 1-nat margin was reached inside the budget.
    delta_ratio: f32 = 0,
    /// tau / |h| actually used (TAUS[0], or TAUS[1] after a failed first pass).
    tau: f32 = 0,
    /// Smallest margin over the steered tokens (log p(ans[t]) minus the best other token).
    margin: f32 = 0,
    /// Required token ids gating the slot (see reese_lfm.PlasticDiskHeader.req_tokens).
    anchors: [4]u32 = .{ 0, 0, 0, 0 },
};

const TAUS = [_]f32{ 0.2, 0.35 };
const MARGIN: f32 = 1.0; // nats: early stop once ans[0] leads by this much

fn anchorMargin(lp: []const f32, a: u32) f32 {
    var best: f32 = -std.math.inf(f32);
    for (lp, 0..) |v, i| {
        if (i != a) best = @max(best, v);
    }
    return lp[a] - best;
}

/// Weighted fact loss over the M steered positions; adds the gradient into `grad` when given.
fn factLoss(M: usize, gate: []const f32, lw: []const f32, ans: []const u32, delta: []const f32, gn: []const f32, grad: ?[]f32) struct { loss: f32, margin: f32 } {
    var z: [DIM]f32 = undefined;
    var loss: f32 = 0;
    var margin: f32 = 0;
    for (0..M) |t| {
        for (&z, cap_h[t], delta) |*o, h, d| o.* = h + gate[t] * d;
        loss += lw[t] * headLossGrad(model.output, gn, model.cfg.rms_eps, &z, ans[t], sess.logits, grad, lw[t] * gate[t]);
        const mt = anchorMargin(sess.logits[0..model.cfg.vocab], ans[t]);
        margin = if (t == 0) mt else @min(margin, mt);
    }
    return .{ .loss = loss, .margin = margin };
}

/// logits = W * (g * z / rms(z)). Writes the normalized input into `u`.
fn headLogits(w: llm.Tensor, gn: []const f32, eps: f32, z: []const f32, u: []f32, logits: []f32) f32 {
    var ss: f32 = 0;
    for (z) |v| ss += v * v;
    const inv = 1 / @sqrt(ss / @as(f32, @floatFromInt(z.len)) + eps);
    for (u, z, gn) |*o, v, g| o.* = v * inv * g;
    llm.matvec(logits, w, u);
    return inv;
}

fn logSoftmax(l: []f32) void {
    const mx = std.mem.max(f32, l);
    var sum: f32 = 0;
    for (l) |v| sum += @exp(v - mx);
    const lse = mx + @log(sum);
    for (l) |*v| v.* -= lse;
}

/// Returns L = -log p(y | z) through rmsNorm(gn) + W, and adds scale * dL/dz into `grad`.
/// ponytail: the W^T product skips vocab rows with p < 1e-4 (dropped mass bounds the error); sweep all rows if that ever matters.
pub fn headLossGrad(w: llm.Tensor, gn: []const f32, eps: f32, z: []const f32, y: u32, logits: []f32, grad: ?[]f32, scale: f32) f32 {
    var u: [DIM]f32 = undefined;
    const inv = headLogits(w, gn, eps, z, u[0..z.len], logits);
    logSoftmax(logits);
    const loss = -logits[y];
    const g = grad orelse return loss;
    var du = [_]f32{0} ** DIM;
    var row: [DIM]f32 = undefined;
    for (logits, 0..) |lp, i| {
        const p = @exp(lp);
        if (p < 1e-4 and i != y) continue;
        const c = p - @as(f32, if (i == y) 1 else 0);
        llm.dequantRow(w, i, row[0..z.len]);
        for (du[0..z.len], row[0..z.len]) |*d, r| d.* += c * r;
    }
    // d/dz of rmsNorm: inv * (dn - n * (n . dn) / D), dn = g * du, n = z * inv
    var ndn: f32 = 0;
    for (0..z.len) |d| ndn += z[d] * inv * gn[d] * du[d];
    const D: f32 = @floatFromInt(z.len);
    for (0..z.len) |d| g[d] += scale * inv * (gn[d] * du[d] - z[d] * inv * ndn / D);
    return loss;
}

/// Prefills the chat turn for `user` (system prompt from the cache), membrane bypassed by the caller.
/// Keeps the trailing `keep.len` final-layer states (keep[i] gets the i-th of them).
fn prefillUser(user: []const u8, keep: [][DIM]f32, yield: *const fn () void) !usize {
    var buf: [4096]u8 = undefined;
    const text = try std.fmt.bufPrint(&buf, "<|im_start|>system\n{s}<|im_end|>\n<|im_start|>user\n{s}<|im_end|>\n<|im_start|>assistant\n", .{ DEFAULT_SYSTEM_PROMPT, user });
    var ids: [2048]u32 = undefined;
    const n = encodeWithBos(text, &ids);
    var i: usize = 0;
    if (promptCacheMatches(ids[0..n])) {
        sess.restore(&prompt_cache.snap.?);
        i = prompt_cache.token_count;
    } else sess.reset();
    const first_kept = @max(i, n -| keep.len);
    while (i < n) : (i += 1) {
        try runPass(ids[i], false, yield);
        if (i >= first_kept) @memcpy(&keep[i - first_kept], sess.x[0..DIM]);
    }
    return n - first_kept;
}

/// The question's entity: the last run of words that hold a digit or start upper-case ("X99",
/// "Mars Colony Alpha", "Station Kepler-7"). A capitalised word at a sentence start ("Reply",
/// "One" after "?") only counts when it holds a digit. Words are [A-Za-z0-9-] runs, so "X99's" yields "X99". Empty when none.
/// ponytail: lexical heuristic (lower-case entities are missed -> the slot stays ungated); a
/// tokenizer-level NER is the upgrade if that matters.
pub fn entitySpan(q: []const u8) []const u8 {
    var best_start: usize = 0;
    var best_end: usize = 0;
    var run_start: ?usize = null;
    var run_end: usize = 0;
    var i: usize = 0;
    var first = true; // at a sentence start: capitalisation there is grammar, not a name
    while (i < q.len) {
        if (!(std.ascii.isAlphanumeric(q[i]) or q[i] == '-')) {
            if (q[i] == '.' or q[i] == '?' or q[i] == '!' or q[i] == ':') first = true;
            // Only a single space continues a run; anything else ends it.
            if (!(q[i] == ' ' and run_start != null and run_end == i)) {
                if (run_start) |rs| {
                    best_start = rs;
                    best_end = run_end;
                }
                run_start = null;
            }
            i += 1;
            continue;
        }
        const w0 = i;
        var digit = false;
        while (i < q.len and (std.ascii.isAlphanumeric(q[i]) or q[i] == '-')) : (i += 1) digit = digit or std.ascii.isDigit(q[i]);
        const ent = digit or (std.ascii.isUpper(q[w0]) and !first);
        first = false;
        if (ent) {
            if (run_start == null) run_start = w0;
            run_end = i;
        } else if (run_start) |rs| {
            best_start = rs;
            best_end = run_end;
            run_start = null;
        }
    }
    if (run_start) |rs| return q[rs..run_end];
    return q[best_start..best_end];
}
/// Probe states depend only on the weights, so they are captured once per loaded model.
/// mu (the gate's centering) is set from them only if the membrane has none yet.
fn ensureProbes(mem: *reese.PlasticMembrane, yield: *const fn () void) !void {
    if (probe_blob == blob_slice.ptr) return;
    var sum = [_]f32{0} ** DIM;
    var cnt: u32 = 0;
    for (PROBES, 0..) |p, i| {
        probe_n[i] = try prefillUser(p, &probe_h[i], yield);
        for (probe_h[i][0..probe_n[i]]) |*h| {
            for (&sum, h) |*s, v| s.* += v;
            cnt += 1;
        }
    }
    if (mem.header.mu_count == 0) {
        for (&mem.mu, sum) |*m, s| m.* = s / @as(f32, @floatFromInt(cnt));
        mem.header.mu_count = cnt;
    }
    probe_blob = blob_slice.ptr;
}

/// Writes (question -> answer) into one keyed membrane slot. Rejects (and restores the membrane)
/// when the answer's loss does not drop or any probe position moves more than kl_max.
pub fn learnFact(question: []const u8, answer: []const u8, yield: *const fn () void) LearnResult {
    if (!ready or !model.cfg.is_lfm) return .{ .ok = false, .reason = "tier2 LFM model not loaded" };
    if (gen.active) return .{ .ok = false, .reason = "generation active" };
    if (model.cfg.d_model != DIM or model.cfg.vocab > MAX_VOCAB) return .{ .ok = false, .reason = "model shape mismatch" };
    reese.ensureInit();
    reese.bypass = true;
    defer reese.bypass = false;
    reese.slot_mask = 0xFF; // learning and the KL guard see every slot (conservative)
    return learnInner(&reese.global_reese.plasticity, question, answer, yield) catch |e| .{ .ok = false, .reason = @errorName(e) };
}

fn learnInner(mem: *reese.PlasticMembrane, question: []const u8, answer: []const u8, yield: *const fn () void) !LearnResult {
    try ensureProbes(mem, yield);
    const w = model.output;
    const eps = model.cfg.rms_eps;
    var gn: [DIM]f32 = undefined;
    llm.dequantRow(model.output_norm, 0, &gn);

    var ans: [256]u32 = undefined;
    const n_ans = model.tokenizer.encode(answer, &ans);
    const M = @min(n_ans, MAX_POS);
    if (M == 0) return .{ .ok = false, .reason = "empty answer" };

    // States that predict ans[t]: end of the user turn, then teacher-forced answer prefix.
    _ = try prefillUser(question, cap_h[0..1], yield);
    // Entity tokens as they appear mid-sentence (leading space), last 4 kept: the slot's gate span.
    var anchors = [_]u32{ 0, 0, 0, 0 };
    const ent = entitySpan(question);
    var n_anc: usize = 0;
    if (ent.len > 0) {
        var eb: [128]u8 = undefined;
        const lead: []const u8 = if (@intFromPtr(ent.ptr) > @intFromPtr(question.ptr)) " " else "";
        const etxt = std.fmt.bufPrint(&eb, "{s}{s}", .{ lead, ent[0..@min(ent.len, 120)] }) catch ent;
        var eids: [64]u32 = undefined;
        const ne = model.tokenizer.encode(etxt, &eids);
        n_anc = @min(ne, anchors.len);
        @memcpy(anchors[0..n_anc], eids[ne - n_anc .. ne]);
    }
    for (1..M) |t| {
        try runPass(ans[t - 1], false, yield);
        @memcpy(&cap_h[t], sess.x[0..DIM]);
    }

    // Key: mean of the unit centered states, Gram-Schmidt against the other slots.
    var key = [_]f32{0} ** DIM;
    for (cap_h[0..M]) |*h| {
        var nn: f32 = 0;
        for (h, mem.mu) |v, m| nn += (v - m) * (v - m);
        const inv = if (nn > 0) 1 / @sqrt(nn) else 0;
        for (&key, h, mem.mu) |*k, v, m| k.* += (v - m) * inv;
    }
    const slot = mem.pickSlot(&key, anchors[0..n_anc]);
    var gate: [MAX_POS]f32 = undefined;
    var any = false;
    for (0..M) |t| {
        gate[t] = mem.gateOf(&key, &cap_h[t]);
        any = any or gate[t] > 0;
    }
    if (!any) return .{ .ok = false, .reason = "key gate closed (lower reese_lfm.gate_theta)", .slot = slot };

    undo = mem.*;
    mem.clearSlot(slot);
    // Base state = capture + the other slots' contribution. cap_h becomes base from here on.
    var hnorm: f32 = 0;
    for (cap_h[0..M]) |*h| {
        mem.forwardAdd(h, h);
        var nn: f32 = 0;
        for (h) |v| nn += v * v;
        hnorm += @sqrt(nn) / @as(f32, @floatFromInt(M));
    }

    // Normalized gradient descent on delta, |delta| <= tau |h|. Stops once every steered token leads by 1 nat, so
    // delta is the smallest edit that works; a failed pass retries once with the larger tau.
    var delta = [_]f32{0} ** DIM;
    var lw: [MAX_POS]f32 = undefined;
    for (0..M) |t| lw[t] = 1 / @as(f32, @floatFromInt(M));
    const before = factLoss(M, &gate, &lw, &ans, &delta, &gn, null);
    var res = LearnResult{ .ok = false, .reason = "answer token not top choice", .slot = slot, .positions = M, .loss_before = before.loss, .anchors = anchors };
    if (before.margin >= MARGIN) {
        mem.* = undo;
        res.ok = true;
        res.reason = "already known (no slot written)";
        res.margin = before.margin;
        res.anchor_top = true;
        return res;
    }
    var tau: f32 = 0;
    var after = before;
    for (TAUS) |tf| {
        tau = tf * hnorm;
        res.tau = tf;
        @memset(&delta, 0);
        for (0..ITERS) |_| {
            var grad = [_]f32{0} ** DIM;
            if (factLoss(M, &gate, &lw, &ans, &delta, &gn, &grad).margin >= MARGIN) break;
            var gg: f32 = 0;
            for (grad) |v| gg += v * v;
            if (gg == 0) break;
            const s = (tau / 4) / @sqrt(gg);
            for (&delta, grad) |*d, v| d.* -= s * v;
            var dd: f32 = 0;
            for (delta) |v| dd += v * v;
            if (@sqrt(dd) > tau) {
                const c = tau / @sqrt(dd);
                for (&delta) |*d| d.* *= c;
            }
            yield();
        }
        after = factLoss(M, &gate, &lw, &ans, &delta, &gn, null);
        if (after.margin > 0) break;
    }
    var dn: f32 = 0;
    for (delta) |v| dn += v * v;
    res.loss_after = after.loss;
    res.margin = after.margin;
    res.anchor_top = after.margin > 0;
    res.delta_ratio = if (tau > 0) @sqrt(dn) / tau else 0;
    if (!res.anchor_top) {
        mem.* = undo;
        return res;
    }
    mem.setSlot(slot, &key, &delta);
    mem.header.req_tokens[slot] = anchors;

    // Fluency guard: KL(before || after) at every kept probe position.
    var u: [DIM]f32 = undefined;
    for (0..PROBES.len) |i| {
        for (probe_h[i][0..probe_n[i]]) |*h| {
            var zb: [DIM]f32 = h.*;
            undo.forwardAdd(h, &zb);
            var za: [DIM]f32 = h.*;
            mem.forwardAdd(h, &za);
            if (std.mem.eql(f32, &zb, &za)) continue;
            const V = model.cfg.vocab;
            _ = headLogits(w, &gn, eps, &zb, &u, logits2[0..V]);
            logSoftmax(logits2[0..V]);
            _ = headLogits(w, &gn, eps, &za, &u, sess.logits[0..V]);
            logSoftmax(sess.logits[0..V]);
            var kl: f32 = 0;
            for (logits2[0..V], sess.logits[0..V]) |lb, la| kl += @exp(lb) * (lb - la);
            res.kl = @max(res.kl, kl);
        }
        yield();
    }
    if (res.kl > kl_max) {
        mem.* = undo;
        res.reason = "probe KL above kl_max";
        return res;
    }
    reese.global_reese.synaptic_updates = mem.header.updates_count;
    res.ok = true;
    res.reason = "learned";
    return res;
}

test "Prompt Lookahead: findLookaheadCandidates basic bigram matching" {
    const hist = [_]u32{ 10, 20, 30, 40, 10, 20 };
    var cands: [2]u32 = undefined;
    const n = findLookaheadCandidates(&hist, &cands);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqual(@as(u32, 30), cands[0]);
    try std.testing.expectEqual(@as(u32, 40), cands[1]);
}

test "Prompt Lookahead: findLookaheadCandidates single candidate" {
    // The trailing 2-gram (20, 30) matches at index 1, and only one token follows that match.
    const hist = [_]u32{ 10, 20, 30, 20, 30 };
    var cands: [2]u32 = undefined;
    const n = findLookaheadCandidates(&hist, &cands);
    try std.testing.expectEqual(@as(usize, 1), n);
    try std.testing.expectEqual(@as(u32, 20), cands[0]);
}

test "Prompt Lookahead: findLookaheadCandidates no match" {
    const hist = [_]u32{ 10, 20, 30, 40, 50, 60 };
    var cands: [2]u32 = undefined;
    const n = findLookaheadCandidates(&hist, &cands);
    try std.testing.expectEqual(@as(usize, 0), n);
}

test "Prompt Lookahead: findLookaheadCandidates short history" {
    const hist = [_]u32{ 10, 20, 10 };
    var cands: [2]u32 = undefined;
    const n = findLookaheadCandidates(&hist, &cands);
    try std.testing.expectEqual(@as(usize, 0), n);
}

test "Tier2: autoloadAdapterFromStorage checks ready, slot arch, and cleans up on bad payload" {
    var mock = storage.MockMemory.init();
    var dev = storage.BlockDevice{
        .present = true,
        .owned = true,
        .mock_memory = &mock,
    };
    const prev_ready = ready;
    defer ready = prev_ready;
    defer adapterUnbind();

    // Base model not ready -> skipped
    ready = false;
    try std.testing.expectEqual(false, try autoloadAdapterFromStorage(&dev));

    // Ready, empty slot -> skipped
    ready = true;
    try std.testing.expectEqual(false, try autoloadAdapterFromStorage(&dev));

    // Non-adapter arch in ADAPTER_SLOT -> skipped
    const dummy = [_]u8{0} ** ksf.SECTOR_SIZE;
    try std.testing.expect(dev.writeModelSlot(ADAPTER_SLOT, "base.ksf", "tactical", "lfm2moe", "q4_k", &dummy));
    try std.testing.expectEqual(false, try autoloadAdapterFromStorage(&dev));

    // Autoloadable "lora" header with invalid payload -> error, state unbound, and last_error recorded
    try std.testing.expect(dev.writeModelSlot(ADAPTER_SLOT, "bad.lora", "adapter", "lora", "f16", &dummy));
    try std.testing.expectError(error.BadMagic, autoloadAdapterFromStorage(&dev));
    try std.testing.expectEqual(false, adapter_bound);
    try std.testing.expectEqual(@as(usize, 0), adapter_buf.len);
    try std.testing.expectEqualStrings("BadMagic", adapter_last_error.?);
    var sbuf: [512]u8 = undefined;
    var sw: std.Io.Writer = .fixed(&sbuf);
    ready = false;
    writeStatus(&sw);
    try std.testing.expect(std.mem.indexOf(u8, sw.buffered(), "\"last_error\":\"BadMagic\"") != null);
    adapter_last_error = null;
}
