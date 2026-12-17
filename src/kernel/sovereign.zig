//! Sovereign: heavyweight 27B strategic decoder (Ring-0 System-2 mind) over llm.zig.
//! Loads Qwen 3.8 27B GGUF weights directly from NVMe Slot 5 via PCIe Gen 4 DMA.
//! Generation kicks `yield` between layers to ensure network and watchdog stay responsive.
//! Matvec runs parallel over the multi-core AP pool across all 16 Zen 4 cores (32 threads).

const std = @import("std");
const llm = @import("llm.zig");
const ksf = @import("ksf.zig");
const diffusion = @import("diffusion.zig");
pub const dgemma = @import("dgemma.zig");
const gemma_tok = @import("gemma_tok.zig");
const storage = @import("storage.zig");

pub var ready: bool = false;
pub var is_dgemma: bool = false;
pub var status_msg: []const u8 = "not loaded";
pub var blob_bytes: usize = 0;
pub var blob_slice: []const u8 = &.{};
pub var last_tokens: usize = 0;
pub var last_steps: usize = 0;
pub var last_blocks: usize = 0;
pub var last_ms: u64 = 0;
pub var last_ms_per_step: u64 = 0;
pub var last_canvas_head: [16]u32 = [_]u32{0} ** 16;
pub var last_empty_answer: bool = false;
pub var meta_buf: []u8 = &.{};
pub var weight_buf: []u8 = &.{};
pub var active_slot: ?u8 = null;
pub var last_load_ms: u64 = 0;

pub var model: llm.Model = undefined;
pub var dg_model: dgemma.Model = undefined;
pub var dg_tok: gemma_tok.Tokenizer = undefined;
pub var dg_ws: dgemma.Workspace = undefined;
/// Page allocator for the repacked-weight buffer (set by http.zig; too large for meta_buf).
pub var page_alloc_fn: ?*const fn (usize) ?[]u8 = null;
pub var page_free_fn: ?*const fn ([]u8) void = null;
var rp_bufs: [512][]u8 = undefined; // one page allocation per repacked tensor
var n_rp_bufs: usize = 0;
var rp_srcs: [512][]const u8 = undefined; // each repacked tensor's Q8_0 source span in weight_buf
var tensor_bufs: [1024][]u8 = undefined; // per-tensor page allocations for tensor-by-tensor load
pub var n_tensor_bufs: usize = 0;
pub var tensor_alloc_bytes: usize = 0;
var status_buf: [160]u8 = undefined;
/// Page-aligned spans of weight_buf already returned to firmware (ascending). Free weight_buf
/// only through releaseWeights once this is non-empty.
var holes: [512][]u8 = undefined;
pub var n_holes: usize = 0;
pub var trimmed_bytes: usize = 0;
pub var rp_tensors: usize = 0;
pub var rp_eligible: usize = 0;
pub var rp_ms: u64 = 0;
pub var sess: llm.Session = undefined;

const CTX_CAP = 1024; // bound the KV cache for low-latency UEFI execution (fits full MHA 32-head LLaDA)

fn setTensorErrorStatus(prefix: []const u8, name: []const u8) void {
    status_msg = std.fmt.bufPrint(&status_buf, "{s}{s}", .{ prefix, name }) catch prefix;
}

pub fn unload() void {
    ready = false;
    is_dgemma = false;
    status_msg = "unloaded";
    active_slot = null;
}

/// Immediately return one repacked tensor's interior 4 KB pages inside `weight_buf` to firmware
/// so a 26.9 GB model can repack tensor-by-tensor within 64 GB RAM without peaking at 2x weights.
fn trimOneSource(s: []const u8) void {
    const pf = page_free_fn orelse return;
    if (weight_buf.len == 0 or n_holes >= holes.len) return;
    const lo = @intFromPtr(weight_buf.ptr);
    const hi = lo + weight_buf.len;
    const a = std.mem.alignForward(usize, @intFromPtr(s.ptr), 4096);
    const b = std.mem.alignBackward(usize, @intFromPtr(s.ptr) + s.len, 4096);
    if (a < lo or b > hi or b <= a) return;
    const h = @as([*]u8, @ptrFromInt(a))[0 .. b - a];
    holes[n_holes] = h;
    n_holes += 1;
    pf(h);
    trimmed_bytes += h.len;
}

/// Parse the Sovereign GGUF decoder and allocate its session. `alloc` must be durable (UEFI pages).
pub fn initFromBlob(alloc: std.mem.Allocator, raw_blob: []const u8) void {
    // Strip leading HTTP/1.x headers if the blob was streamed directly into DRAM
    var blob = raw_blob;
    if (blob.len >= 4 and std.mem.startsWith(u8, blob, "HTTP/")) {
        if (std.mem.indexOf(u8, blob[0..@min(blob.len, 8192)], "\r\n\r\n")) |hdr_end| {
            blob = blob[hdr_end + 4 ..];
        }
    } else if (blob.len >= 4 and std.mem.readInt(u32, blob[0..4], .little) != ksf.KSF_MAGIC and std.mem.readInt(u32, blob[0..4], .little) != 0x46554747) {
        if (std.mem.indexOf(u8, blob[0..@min(blob.len, 8192)], "GGUF")) |g_off| {
            blob = blob[g_off..];
        }
    }

    // Free any previous load's repacked tensors first (a reload must not leak).
    if (page_free_fn) |pf| {
        for (rp_bufs[0..n_rp_bufs]) |b| pf(b);
        for (tensor_bufs[0..n_tensor_bufs]) |b| pf(b);
    }
    n_rp_bufs = 0;
    n_tensor_bufs = 0;
    tensor_alloc_bytes = 0;
    rp_tensors = 0;
    rp_eligible = 0;
    rp_ms = 0;
    is_dgemma = false;
    last_steps = 0;
    last_blocks = 0;
    last_ms_per_step = 0;
    last_canvas_head = [_]u32{0} ** 16;
    last_empty_answer = false;

    const is_ksf = blob.len >= 4 and std.mem.readInt(u32, blob[0..4], .little) == ksf.KSF_MAGIC;
    if (is_ksf) {
        model = llm.Model.initFromKsf(alloc, blob, CTX_CAP) catch |e| {
            status_msg = @errorName(e);
            return;
        };
    } else {
        const g = llm.Gguf.parse(alloc, blob) catch |e| {
            status_msg = @errorName(e);
            return;
        };
        if (g.getString("general.architecture")) |arch| {
            if (std.mem.eql(u8, arch, "diffusion-gemma")) {
                dg_model = dgemma.Model.fromGguf(alloc, &g) catch |e| {
                    status_msg = @errorName(e);
                    return;
                };
                dg_tok = gemma_tok.Tokenizer.initFromGguf(alloc, &g) catch |e| {
                    status_msg = @errorName(e);
                    return;
                };
                dg_ws = dgemma.Workspace.init(alloc, &dg_model.cfg, CTX_CAP) catch |e| {
                    status_msg = @errorName(e);
                    return;
                };
                blob_bytes = blob.len;
                blob_slice = blob;
                if (page_alloc_fn) |pa| {
                    if (dgemma.repackQ8Bytes(&dg_model) > 0) {
                        const t_rp = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
                        const on_src = if (@import("builtin").os.tag == .uefi and page_free_fn != null) &trimOneSource else null;
                        rp_tensors = dgemma.repackQ8(&dg_model, pa, &rp_bufs, &rp_srcs, on_src);
                        n_rp_bufs = rp_tensors;
                        rp_eligible = rp_tensors + dgemma.repackQ8Remaining(&dg_model);
                        rp_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% t_rp;
                        if (n_holes > 0) {
                            std.mem.sort([]u8, holes[0..n_holes], {}, struct {
                                fn lt(_: void, x: []u8, y: []u8) bool {
                                    return @intFromPtr(x.ptr) < @intFromPtr(y.ptr);
                                }
                            }.lt);
                            blob_slice = &.{};
                        }
                    }
                }
                is_dgemma = true;
                ready = true;
                status_msg = "ready";
                return;
            }
        }
        model = llm.Model.init(alloc, blob, CTX_CAP) catch |e| {
            status_msg = @errorName(e);
            return;
        };
    }
    if (!model.cfg.causal) if (page_alloc_fn) |pa| {
        if (llm.repackQ8Bytes(&model) > 0) {
            const t_rp = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
            rp_tensors = llm.repackQ8(&model, pa, &rp_bufs, &rp_srcs);
            n_rp_bufs = rp_tensors;
            rp_eligible = rp_tensors + llm.repackQ8Remaining(&model);
            rp_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% t_rp;
        }
    };
    sess = llm.Session.init(alloc, &model) catch |e| {
        status_msg = @errorName(e);
        return;
    };
    blob_bytes = blob.len;
    blob_slice = blob;
    if (@import("builtin").os.tag == .uefi) if (page_free_fn) |pf| trimSources(pf);
    ready = true;
    status_msg = "ready";
}

/// After repack nothing reads the Q8_0 sources of repacked tensors (~8 GB for LLaDA 8B).
/// Return their whole pages inside weight_buf to firmware.
/// ponytail: free errors are swallowed by page_free_fn; a refused partial FreePages keeps the
/// pages allocated until reboot (releaseWeights skips them). Check /health sov_trimmed_mb.
fn trimSources(pf: *const fn ([]u8) void) void {
    if (n_holes > 0 or rp_tensors == 0) return;
    const lo = @intFromPtr(weight_buf.ptr);
    const hi = lo + weight_buf.len;
    for (rp_srcs[0..rp_tensors]) |s| {
        const a = std.mem.alignForward(usize, @intFromPtr(s.ptr), 4096);
        const b = std.mem.alignBackward(usize, @intFromPtr(s.ptr) + s.len, 4096);
        if (a < lo or b > hi or b <= a) continue;
        holes[n_holes] = @as([*]u8, @ptrFromInt(a))[0 .. b - a];
        n_holes += 1;
    }
    if (n_holes == 0) return;
    std.mem.sort([]u8, holes[0..n_holes], {}, struct {
        fn lt(_: void, x: []u8, y: []u8) bool {
            return @intFromPtr(x.ptr) < @intFromPtr(y.ptr);
        }
    }.lt);
    for (holes[0..n_holes]) |h| {
        pf(h);
        trimmed_bytes += h.len;
    }
    blob_slice = &.{}; // the raw blob is no longer whole (VRAM staging must not read it)
}

/// Free weight_buf, skipping the spans trimSources already returned. Resets weight_buf.
pub fn releaseWeights(free_fn: *const fn ([]u8) void) void {
    // ponytail: also release per-tensor and repacked page buffers so reload/unload leaves zero leaks
    for (rp_bufs[0..n_rp_bufs]) |b| free_fn(b);
    n_rp_bufs = 0;
    for (tensor_bufs[0..n_tensor_bufs]) |b| free_fn(b);
    n_tensor_bufs = 0;
    tensor_alloc_bytes = 0;
    rp_tensors = 0;
    rp_eligible = 0;
    if (weight_buf.len > 0) {
        var start = @intFromPtr(weight_buf.ptr);
        const end = start + weight_buf.len;
        for (holes[0..n_holes]) |h| {
            const hs = @intFromPtr(h.ptr);
            if (hs > start) free_fn(@as([*]u8, @ptrFromInt(start))[0 .. hs - start]);
            start = hs + h.len;
        }
        if (end > start) free_fn(@as([*]u8, @ptrFromInt(start))[0 .. end - start]);
    }
    weight_buf = &.{};
    blob_slice = &.{};
    n_holes = 0;
    trimmed_bytes = 0;
}

fn blockDevReadSectors(ctx: *anyopaque, lba: u64, buf: []u8) bool {
    const sdev: *storage.BlockDevice = @ptrCast(@alignCast(ctx));
    return sdev.readSectors(lba, buf);
}

pub fn loadDgemmaFromSlot(
    sdev: *storage.BlockDevice,
    slot: u8,
    model_bytes: usize,
    alloc_fn: *const fn (usize) ?[]u8,
    free_fn: *const fn ([]u8) void,
) !void {
    const slot_lba = storage.BlockDevice.getModelSlotLba(slot) orelse {
        setTensorErrorStatus("ReadFailed at tensor ", "<header>");
        return error.EmptySlot;
    };
    return loadDgemmaFromSectors(sdev, &blockDevReadSectors, slot_lba + 1, model_bytes, alloc_fn, free_fn);
}

/// Tensor-by-tensor loader for DiffusionGemma: reads only the GGUF header sectors first, then
/// allocates each tensor's pages individually and repacks Q8_0 matmul weights from a reusable
/// bounce buffer without ever keeping a raw Q8_0 copy.
pub fn loadDgemmaFromSectors(
    ctx: *anyopaque,
    read_fn: *const fn (*anyopaque, u64, []u8) bool,
    data_lba: u64,
    model_bytes: usize,
    alloc_fn: *const fn (usize) ?[]u8,
    free_fn: *const fn ([]u8) void,
) !void {
    ready = false;
    is_dgemma = false;
    active_slot = null;
    releaseWeights(free_fn);
    page_alloc_fn = alloc_fn;
    page_free_fn = free_fn;
    rp_ms = 0;
    last_steps = 0;
    last_blocks = 0;
    last_ms_per_step = 0;

    var own_meta = false;
    if (meta_buf.len == 0) {
        meta_buf = alloc_fn(1536 * 1024 * 1024) orelse
            alloc_fn(1024 * 1024 * 1024) orelse
            alloc_fn(768 * 1024 * 1024) orelse
            alloc_fn(64 * 1024 * 1024) orelse {
            setTensorErrorStatus("OutOfMemory at tensor ", "<meta>");
            return error.OutOfMemory;
        };
        own_meta = true;
    }
    errdefer if (own_meta and meta_buf.len > 0) {
        free_fn(meta_buf);
        meta_buf = &.{};
    };

    const total_aligned = std.mem.alignForward(usize, model_bytes, 512);
    const max_hdr: usize = @min(total_aligned, @min(std.mem.alignBackward(usize, meta_buf.len / 4, 512), 32 * 1024 * 1024));
    const step_bytes: usize = @min(max_hdr, 2 * 1024 * 1024);
    if (max_hdr == 0 or step_bytes == 0) {
        setTensorErrorStatus("ReadFailed at tensor ", "<header>");
        return error.DmaReadFailed;
    }

    var fba = std.heap.FixedBufferAllocator.init(meta_buf);
    var g: llm.Gguf = undefined;
    var cur_bytes: usize = 0;
    var parsed = false;
    while (cur_bytes < max_hdr) {
        const next_bytes: usize = @min(max_hdr, cur_bytes + step_bytes);
        if (!read_fn(ctx, data_lba + (cur_bytes / 512), meta_buf[cur_bytes..next_bytes])) {
            setTensorErrorStatus("ReadFailed at tensor ", "<header>");
            return error.DmaReadFailed;
        }
        cur_bytes = next_bytes;
        fba.end_index = std.mem.alignForward(usize, cur_bytes, 16);
        if (llm.Gguf.parse(fba.allocator(), meta_buf[0..@min(cur_bytes, model_bytes)])) |parsed_g| {
            g = parsed_g;
            parsed = true;
            break;
        } else |err| switch (err) {
            error.GgufTruncated, error.OutOfMemory => continue,
            else => {
                status_msg = @errorName(err);
                return error.ModelInitFailed;
            },
        }
    }
    if (!parsed) {
        setTensorErrorStatus("ReadFailed at tensor ", "<header>");
        return error.DmaReadFailed;
    }

    const arch = g.getString("general.architecture") orelse {
        status_msg = "GgufMissingKey";
        return error.ModelInitFailed;
    };
    if (!std.mem.eql(u8, arch, "diffusion-gemma")) {
        status_msg = "UnsupportedArchitecture";
        return error.ModelInitFailed;
    }

    const n_t = g.tensors.count();
    if (n_t > tensor_bufs.len) {
        status_msg = "TooManyTensors";
        return error.ModelInitFailed;
    }
    const descs = fba.allocator().alloc(*llm.TensorDesc, n_t) catch {
        setTensorErrorStatus("OutOfMemory at tensor ", "<descs>");
        return error.OutOfMemory;
    };
    {
        var it = g.tensors.valueIterator();
        var idx: usize = 0;
        while (it.next()) |val_ptr| : (idx += 1) {
            descs[idx] = val_ptr;
        }
    }
    std.mem.sort(*llm.TensorDesc, descs, {}, struct {
        fn lt(_: void, a: *llm.TensorDesc, b: *llm.TensorDesc) bool {
            if (a.offset != b.offset) return a.offset < b.offset;
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lt);

    errdefer {
        ready = false;
        is_dgemma = false;
        releaseWeights(free_fn);
    }
    {
        const bounce_cap: usize = @min(total_aligned + 4096, 16 * 1024 * 1024);
        const bounce_buf = alloc_fn(@max(bounce_cap, 65536)) orelse {
            setTensorErrorStatus("OutOfMemory at tensor ", if (descs.len > 0) descs[0].name else "<bounce>");
            return error.OutOfMemory;
        };
        defer free_fn(bounce_buf);

        for (descs) |d| {
            const span = g.tensorSpan(d.*) catch |err| {
                status_msg = @errorName(err);
                return error.ModelInitFailed;
            };
            if (span.offset + span.size > model_bytes) {
                setTensorErrorStatus("ReadFailed at tensor ", d.name);
                return error.DmaReadFailed;
            }
            if (dgemma.isRepackEligibleDesc(d.*)) {
                const raw_shape = llm.Tensor{ .typ = .q8_0, .ne0 = span.ne0, .ne1 = span.ne1, .data = &.{} };
                const rp_len = llm.rpBytes(raw_shape);
                const rp_buf = alloc_fn(rp_len) orelse {
                    setTensorErrorStatus("OutOfMemory at tensor ", d.name);
                    return error.OutOfMemory;
                };
                tensor_bufs[n_tensor_bufs] = rp_buf;
                n_tensor_bufs += 1;
                tensor_alloc_bytes += rp_buf.len;

                const row_bytes = (span.ne0 / 32) * 34;
                const group_bytes = 16 * row_bytes;
                const max_groups = @max(@as(usize, 1), (bounce_buf.len - 1024) / group_bytes);
                const max_rows = max_groups * 16;

                var r0: usize = 0;
                while (r0 < span.ne1) {
                    const rows_chunk = @min(span.ne1 - r0, max_rows);
                    const chunk_off = span.offset + r0 * row_bytes;
                    const chunk_bytes = rows_chunk * row_bytes;
                    const cov = dgemma.coveringSectors(chunk_off, chunk_bytes);
                    if (!read_fn(ctx, data_lba + cov.start_sec, bounce_buf[0..cov.cov_bytes])) {
                        setTensorErrorStatus("ReadFailed at tensor ", d.name);
                        return error.DmaReadFailed;
                    }
                    const t_rp_0 = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
                    const chunk_src = llm.Tensor{
                        .typ = .q8_0,
                        .ne0 = span.ne0,
                        .ne1 = rows_chunk,
                        .data = bounce_buf[cov.head_off .. cov.head_off + chunk_bytes],
                    };
                    const dst_off = (r0 / 16) * (span.ne0 / 32) * 640;
                    const dst_len = llm.rpBytes(chunk_src);
                    _ = llm.repackTensorQ8(chunk_src, rp_buf[dst_off .. dst_off + dst_len]);
                    rp_ms += @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% t_rp_0;
                    r0 += rows_chunk;
                }
                d.typ = .q8_0_rp;
                d.data = rp_buf[0..rp_len];
                rp_tensors += 1;
                rp_eligible += 1;
            } else {
                const t_buf = alloc_fn(span.size) orelse {
                    setTensorErrorStatus("OutOfMemory at tensor ", d.name);
                    return error.OutOfMemory;
                };
                tensor_bufs[n_tensor_bufs] = t_buf;
                n_tensor_bufs += 1;
                tensor_alloc_bytes += t_buf.len;

                var done: usize = 0;
                while (done < span.size) {
                    const cur_off = span.offset + done;
                    const head_off = cur_off % 512;
                    const max_payload = bounce_buf.len - head_off - 512;
                    const chunk = @min(span.size - done, max_payload);
                    const cov = dgemma.coveringSectors(cur_off, chunk);
                    if (!read_fn(ctx, data_lba + cov.start_sec, bounce_buf[0..cov.cov_bytes])) {
                        setTensorErrorStatus("ReadFailed at tensor ", d.name);
                        return error.DmaReadFailed;
                    }
                    @memcpy(t_buf[done .. done + chunk], bounce_buf[cov.head_off .. cov.head_off + chunk]);
                    done += chunk;
                }
                d.data = t_buf[0..span.size];
            }
        }
    }

    dg_model = dgemma.Model.fromGguf(fba.allocator(), &g) catch |e| {
        status_msg = @errorName(e);
        return error.ModelInitFailed;
    };
    dg_tok = gemma_tok.Tokenizer.initFromGguf(fba.allocator(), &g) catch |e| {
        status_msg = @errorName(e);
        return error.ModelInitFailed;
    };
    const ws_seq: usize = if (meta_buf.len >= 1024 * 1024 * 1024) CTX_CAP else @max(@as(usize, 64), dg_model.cfg.canvas_length + 128);
    dg_ws = dgemma.Workspace.init(fba.allocator(), &dg_model.cfg, ws_seq) catch |e| {
        status_msg = @errorName(e);
        return error.ModelInitFailed;
    };
    blob_bytes = model_bytes;
    blob_slice = &.{};
    is_dgemma = true;
    ready = true;
    status_msg = "ready";
}

pub fn getModelName() []const u8 {
    if (ready) return if (is_dgemma) dg_model.name else model.name;
    return "sovereign";
}

/// Runs one resumable forward pass to completion, kicking `yield` between layers.
pub fn runPass(token: u32, want_logits: bool, yield: *const fn () void) !void {
    try sess.begin(token);
    while (!sess.step(want_logits)) yield();
}

/// Runs a batched forward pass over S tokens (S <= 4) in a single pass across weights in DRAM.
pub fn runBatch(tokens: []const u32, want_logits: bool, yield: *const fn () void) !void {
    _ = yield;
    try sess.forwardBatch(tokens, want_logits);
}

pub fn verifyBatch() llm.Session.BatchVerifyResult {
    if (!ready or is_dgemma) return .{ .match = false, .max_diff = -1, .single_ms = 0, .batch_ms = 0 };
    return sess.verifyForwardBatch();
}

pub var last_next_tok: u32 = 0;
pub var last_nan_count: usize = 0;
pub var last_l_min: f32 = 0;
pub var last_l_max: f32 = 0;
pub var prompt_n: usize = 0;
pub var prompt_toks: [8]u32 = [_]u32{0} ** 8;
pub var paris_logit: f32 = 0;
pub var top5_toks: [5]u32 = [_]u32{0} ** 5;
pub var top5_logits: [5]f32 = [_]f32{0} ** 5;

var diff_preds: [1024]u32 = [_]u32{0} ** 1024;
var diff_scores: [1024]i64 = [_]i64{0} ** 1024;
var diff_capture: bool = false;
var diff_tsc_total: u64 = 0;

fn captureTop5(logits: []const f32) void {
    for (0..5) |k| {
        var best_idx: usize = 0;
        var best_val: f32 = -1e38;
        for (logits, 0..) |v, tid| {
            if (std.math.isNan(v) or v <= best_val) continue;
            if (std.mem.indexOfScalar(u32, top5_toks[0..k], @intCast(tid)) != null) continue;
            best_val = v;
            best_idx = tid;
        }
        top5_toks[k] = @intCast(best_idx);
        top5_logits[k] = best_val;
    }
}

/// forwardSeqBidir callback: argmax prediction and Q16.16 softmax confidence.
fn scoreLogits(pos: usize, logits: []const f32) void {
    var best_tok: usize = 0;
    var max_logit: f32 = -std.math.inf(f32);
    var second_logit: f32 = -std.math.inf(f32);
    for (logits, 0..) |l, idx| {
        if (l > max_logit) {
            second_logit = max_logit;
            max_logit = l;
            best_tok = idx;
        } else if (l > second_logit) second_logit = l;
    }
    diff_preds[pos] = @intCast(best_tok);
    // Step-0 top-5 at the first generated slot, for /health (llama-diffusion-cli reference check).
    if (diff_capture and pos == prompt_n) {
        diff_capture = false;
        captureTop5(logits);
    }
    // LLaDA low_confidence: softmax probability of the argmax token.
    var sum: f32 = 0;
    for (logits) |l| sum += llm.fastExp(l - max_logit);
    diff_scores[pos] = @intFromFloat(@as(f32, @floatFromInt(diffusion.FP_ONE)) / sum);
}

/// Runs one unified step-0 forward pass (self-conditioning off) on `prompt_ids + canvas_ids`
/// and writes the softcapped top-5 `(id, logit)` for canvas rows `0..rows-1` into `top5_out`.
pub fn probeDgemma(
    prompt_ids: []const u32,
    canvas_ids: []const u32,
    rows: usize,
    top5_out: [][5]dgemma.TopEntry,
    yield: *const fn () void,
) !u64 {
    if (!ready or !is_dgemma) return error.NotLoaded;
    const n_vocab = dg_model.cfg.n_vocab;
    const max_rows = @min(canvas_ids.len, dg_ws.cur_logits.len / n_vocab);
    const n_rows = @min(@min(rows, top5_out.len), max_rows);
    if (n_rows == 0 or prompt_ids.len == 0) return error.InvalidArgument;

    const t0 = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
    const tsc0 = @import("cpuid.zig").CpuFeatures.rdtsc();
    try dgemma.forwardUnifiedWithScratch(
        &dg_ws.scratch,
        &dg_model,
        prompt_ids,
        canvas_ids,
        &.{},
        dg_ws.cur_logits[0 .. n_rows * n_vocab],
        null,
        1.0,
        null,
        null,
        yield,
    );
    diff_tsc_total = @import("cpuid.zig").CpuFeatures.rdtsc() -% tsc0;
    const elapsed_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% t0;
    last_ms = elapsed_ms;
    last_steps = 1;
    last_ms_per_step = elapsed_ms;
    prompt_n = prompt_ids.len;
    prompt_toks = [_]u32{0} ** 8;
    for (0..@min(prompt_ids.len, 8)) |i| prompt_toks[i] = prompt_ids[i];

    for (0..n_rows) |r| {
        const row_logits = dg_ws.cur_logits[r * n_vocab ..][0..n_vocab];
        top5_out[r] = dgemma.findTop5(row_logits);
    }
    for (0..5) |k| {
        top5_toks[k] = top5_out[0][k].id;
        top5_logits[k] = top5_out[0][k].logit;
    }
    return elapsed_ms;
}

/// Discrete masked diffusion decoding (LLaDA) or entropy-bound block-autoregressive canvas diffusion (DiffusionGemma).
pub fn diffuse(prompt: []const u8, max_new: usize, steps: u16, temperature: f32, seed: u64, emit: *const fn ([]const u8) void, yield: *const fn () void) !void {
    if (!ready) return error.NotLoaded;
    const t0 = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
    if (is_dgemma) {
        const tsc0 = @import("cpuid.zig").CpuFeatures.rdtsc();
        const res = try dgemma.generateDiffuse(&dg_ws, &dg_model, &dg_tok, prompt, max_new, steps, seed, emit, yield);
        diff_tsc_total = @import("cpuid.zig").CpuFeatures.rdtsc() -% tsc0;
        prompt_n = res.prompt_len;
        prompt_toks = res.prompt_head;
        last_tokens = res.tokens;
        last_steps = res.steps;
        last_blocks = res.blocks;
        last_canvas_head = res.canvas_head;
        last_empty_answer = res.empty_answer;
        last_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% t0;
        last_ms_per_step = if (res.steps > 0) last_ms / @as(u64, @intCast(res.steps)) else 0;
        return;
    }
    sess.reset();
    var ids: [2048]u32 = undefined;
    var n: usize = 0;
    const add_bos_meta = if (model.gguf) |g| g.getInt("tokenizer.ggml.add_bos_token") else null;
    const should_add_bos = if (add_bos_meta) |v| v == 1 else blk: {
        if (model.cfg.is_qwen35) break :blk false;
        break :blk model.cfg.rope_neox and model.tokenizer.bos != null;
    };
    if (model.tokenizer.bos != null and should_add_bos and !std.mem.startsWith(u8, prompt, "<|im_start|>") and !std.mem.startsWith(u8, prompt, "<|endoftext|>") and !std.mem.startsWith(u8, prompt, "<|begin_of_text|>")) {
        ids[0] = model.tokenizer.bos.?;
        n = 1;
    }
    // LLaDA-Instruct is out of distribution on a raw prompt: wrap it in its chat template.
    if (!model.cfg.causal and !std.mem.startsWith(u8, prompt, "<|")) {
        n += model.tokenizer.encode("<|start_header_id|>user<|end_header_id|>\n\n", ids[n..]);
        n += model.tokenizer.encode(prompt, ids[n..]);
        n += model.tokenizer.encode("<|eot_id|><|start_header_id|>assistant<|end_header_id|>\n\n", ids[n..]);
    } else n += model.tokenizer.encode(prompt, ids[n..]);
    if (n == 0) return;
    if (n >= CTX_CAP) return error.ContextLengthExceeded;
    const budget = @min(max_new, CTX_CAP - n);
    if (budget == 0) return;

    var seed_32: [32]u8 = undefined;
    std.mem.writeInt(u64, seed_32[0..8], seed, .little);
    std.mem.writeInt(u64, seed_32[8..16], seed ^ 0x5555555555555555, .little);
    std.mem.writeInt(u64, seed_32[16..24], seed ^ 0xAAAAAAAAAAAAAAAA, .little);
    std.mem.writeInt(u64, seed_32[24..32], seed ^ 0x0123456789ABCDEF, .little);

    const mask_id: u32 = if (std.mem.eql(u8, model.arch, "llada")) diffusion.DEFAULT_MASK_TOKEN_ID else (model.tokenizer.eos orelse diffusion.DEFAULT_MASK_TOKEN_ID);
    const num_steps = if (steps == 0) 4 else steps;
    var sampler = diffusion.DiscreteDiffusionSampler(1024).init(seed_32, mask_id, num_steps);
    if (temperature > 0) {
        sampler.temperature = @intFromFloat(temperature * @as(f32, @floatFromInt(diffusion.FP_ONE)));
    }

    try sampler.setPrompt(ids[0..n]);
    try sampler.setGenLength(budget);
    sampler.setBlockLen(32); // LLaDA chat.py block_length

    if (model.cfg.causal) return error.NotBidirectional; // diffusion needs a non-causal model (LLaDA)
    prompt_n = n;
    for (0..@min(n, 8)) |idx| prompt_toks[idx] = ids[idx];
    diff_capture = true;
    llm.seq_cycles = .{ 0, 0, 0, 0 };
    const tsc0 = @import("cpuid.zig").CpuFeatures.rdtsc();
    defer diff_tsc_total = @import("cpuid.zig").CpuFeatures.rdtsc() -% tsc0;

    var seq_ids: [1024]u32 = undefined;
    var steps_done: usize = 0;
    while (!sampler.isFinished()) {
        if (llm.stop_requested) break;

        // One bidirectional pass over prompt + canvas yields predictions for every slot.
        for (sampler.canvas[0..sampler.canvas_len], 0..) |ct, i| seq_ids[i] = ct.token_id;
        try sess.forwardSeqBidir(seq_ids[0..sampler.canvas_len], sampler.prompt_len, &scoreLogits, yield);

        // Apply diffusion top-K transfer step
        _ = try sampler.step(diff_preds[0..sampler.canvas_len], diff_scores[0..sampler.canvas_len]);
        steps_done += 1;
        yield();
    }

    var produced: usize = 0;
    // Emit all generated tokens
    for (sampler.canvas[sampler.prompt_len..sampler.canvas_len]) |tok| {
        if (model.tokenizer.isEndOfGeneration(tok.token_id)) break;
        var tb: [256]u8 = undefined;
        const w = model.tokenizer.decodeToken(tok.token_id, &tb);
        if (w > 0) {
            emit(tb[0..w]);
            produced += 1;
        }
    }
    last_tokens = produced;
    last_steps = steps_done;
    last_blocks = @max(@as(usize, 1), (budget + 31) / 32);
    last_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% t0;
    last_ms_per_step = if (steps_done > 0) last_ms / @as(u64, @intCast(steps_done)) else 0;
}

/// Autoregressive generate: encodes `prompt`, prefills, then emits up to `max_new` detokenized
/// chunks via `emit`, kicking `yield` between every layer.
pub fn generate(prompt: []const u8, max_new: usize, temperature: f32, seed: u64, emit: *const fn ([]const u8) void, yield: *const fn () void) !void {
    if (!ready) return error.NotLoaded;
    if (is_dgemma) return diffuse(prompt, max_new, 0, temperature, seed, emit, yield);
    const t0 = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
    llm.debug_nan_layer = -1;
    llm.debug_nan_pos = 0;
    @memset(&llm.debug_nan_stage, 0);
    @memcpy(llm.debug_nan_stage[0..4], "none");
    sess.reset();
    var ids: [2048]u32 = undefined;
    var n: usize = 0;
    const add_bos_meta = if (model.gguf) |g| g.getInt("tokenizer.ggml.add_bos_token") else null;
    const should_add_bos = if (add_bos_meta) |v| v == 1 else blk: {
        if (model.cfg.is_qwen35) break :blk false; // Qwen family never prepends BOS
        break :blk model.cfg.rope_neox and model.tokenizer.bos != null;
    };
    if (model.tokenizer.bos != null and should_add_bos and !std.mem.startsWith(u8, prompt, "<|im_start|>") and !std.mem.startsWith(u8, prompt, "<|endoftext|>") and !std.mem.startsWith(u8, prompt, "<|begin_of_text|>")) {
        ids[0] = model.tokenizer.bos.?;
        n = 1;
    }
    n += model.tokenizer.encode(prompt, ids[n..]);
    if (n == 0) return;
    prompt_n = n;
    for (0..@min(n, 8)) |idx| prompt_toks[idx] = ids[idx];

    llm.stop_requested = false;
    // Prefill: batch 4 tokens per pass; only the last batch needs logits.
    var p_idx: usize = 0;
    while (p_idx < n) {
        if (llm.stop_requested) return;
        const batch_end = @min(n, p_idx + 4);
        try runBatch(ids[p_idx..batch_end], batch_end == n, yield);
        p_idx = batch_end;
    }

    // Inspect logits after prefill
    var nc: usize = 0;
    var mn: f32 = 1e38;
    var mx: f32 = -1e38;
    for (sess.logits) |v| {
        if (std.math.isNan(v)) {
            nc += 1;
        } else {
            if (v < mn) mn = v;
            if (v > mx) mx = v;
        }
    }
    last_nan_count = nc;
    last_l_min = if (mn == 1e38) 0 else mn;
    last_l_max = if (mx == -1e38) 0 else mx;

    paris_logit = if (sess.logits.len > 11751) sess.logits[11751] else -999.0;
    for (0..5) |k| {
        var best_idx: usize = 0;
        var best_val: f32 = -1e38;
        for (sess.logits, 0..) |v, tid| {
            if (std.math.isNan(v)) continue;
            var already: bool = false;
            for (0..k) |prev| {
                if (top5_toks[prev] == tid) {
                    already = true;
                    break;
                }
            }
            if (!already and v > best_val) {
                best_val = v;
                best_idx = tid;
            }
        }
        top5_toks[k] = @intCast(best_idx);
        top5_logits[k] = best_val;
    }

    var rng = seed;
    var produced: usize = 0;
    while (produced < max_new) : (produced += 1) {
        if (llm.stop_requested) break;
        const next_tok = if (temperature <= 0)
            llm.sample(sess.logits, 0, &rng)
        else
            llm.sampleMinP(sess.logits, temperature, 0.05, &rng);

        if (produced == 0) last_next_tok = next_tok;

        if (model.tokenizer.isEndOfGeneration(next_tok) or next_tok == 0) break;
        var piece_buf: [256]u8 = undefined;
        const w = model.tokenizer.decodeToken(next_tok, &piece_buf);
        if (w > 0) emit(piece_buf[0..w]);
        try runPass(next_tok, true, yield);
    }
    last_tokens = produced;
    last_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -| t0;
}

pub fn writeStatus(w: *std.Io.Writer) void {
    if (ready) {
        const m_name = if (is_dgemma) dg_model.name else model.name;
        const m_arch = if (is_dgemma) "diffusion-gemma" else model.arch;
        const m_layers = if (is_dgemma) dg_model.cfg.n_layer else model.cfg.n_layer;
        const tps: f64 = if (last_ms > 0) @as(f64, @floatFromInt(last_tokens)) * 1000.0 / @as(f64, @floatFromInt(last_ms)) else 0;
        w.print("{{\"status\":\"ready\",\"model\":\"{s}\",\"arch\":\"{s}\",\"bytes\":{d},\"layers\":{d},\"tok_per_s\":{d:.2},\"nan_layer\":{d},\"nan_stage\":\"{s}\",\"nan_pos\":{d},\"tok0\":{d},\"nan_cnt\":{d},\"l_min\":{d:.2},\"l_max\":{d:.2},\"paris_l\":{d:.2},\"top0\":{d},\"top0_l\":{d:.2},\"top1\":{d},\"top1_l\":{d:.2},\"top2\":{d},\"top2_l\":{d:.2}", .{
            m_name,              m_arch,                                   blob_bytes,        m_layers,       tps,
            llm.debug_nan_layer, std.mem.sliceTo(&llm.debug_nan_stage, 0), llm.debug_nan_pos, last_next_tok,  last_nan_count,
            last_l_min,          last_l_max,                               paris_logit,       top5_toks[0],   top5_logits[0],
            top5_toks[1],        top5_logits[1],                           top5_toks[2],      top5_logits[2],
        }) catch {};
        w.print(",\"pn\":{d},\"p0\":{d},\"p1\":{d},\"p2\":{d},\"p3\":{d},\"p4\":{d},\"embd_n\":{d:.4},\"attn_n\":{d:.4},\"ssm_n\":{d:.4},\"l0_n\":{d:.4},\"l1_n\":{d:.4},\"l2_n\":{d:.4},\"l3_n\":{d:.4},\"l0_v0\":{d:.6},\"l0_v1\":{d:.6},\"l0_v2\":{d:.6},\"l0_v3\":{d:.6},\"l0_v4\":{d:.6}", .{
            prompt_n,
            prompt_toks[0],
            prompt_toks[1],
            prompt_toks[2],
            prompt_toks[3],
            prompt_toks[4],
            llm.diag_embd_norm,
            llm.diag_attn_norm,
            llm.diag_ssm_norm,
            llm.diag_l0_norm,
            llm.diag_l1_norm,
            llm.diag_l2_norm,
            llm.diag_l3_norm,
            llm.diag_l0_v0,
            llm.diag_l0_v1,
            llm.diag_l0_v2,
            llm.diag_l0_v3,
            llm.diag_l0_v4,
        }) catch {};
        const last_li = if (m_layers > 0) m_layers - 1 else 0;
        const weight_mb: usize = (if (tensor_alloc_bytes > 0) tensor_alloc_bytes else weight_buf.len) >> 20;
        w.print(",\"top3\":{d},\"top3_l\":{d:.2},\"top4\":{d},\"top4_l\":{d:.2}", .{ top5_toks[3], top5_logits[3], top5_toks[4], top5_logits[4] }) catch {};
        w.print(",\"seq_cyc\":[{d},{d},{d},{d},{d}],\"rp\":{d},\"rp_eligible\":{d},\"rp_ms\":{d},\"weight_mb\":{d},\"load_ms\":{d},\"steps\":{d},\"blocks\":{d},\"ms_per_step\":{d}", .{
            llm.seq_cycles[0],
            llm.seq_cycles[1],
            llm.seq_cycles[2],
            llm.seq_cycles[3],
            diff_tsc_total,
            rp_tensors,
            rp_eligible,
            rp_ms,
            weight_mb,
            last_load_ms,
            last_steps,
            last_blocks,
            last_ms_per_step,
        }) catch {};
        w.print(",\"last_layer\":{d},\"last_layer_n\":{d:.4},\"hn_n\":{d:.4},\"hn_v0\":{d:.6},\"hn_v1\":{d:.6},\"hn_v2\":{d:.6},\"hn_v3\":{d:.6},\"hn_v4\":{d:.6},", .{
            last_li,
            llm.diag_layer_norms[last_li],
            llm.diag_hn_norm,
            llm.diag_hn_v0,
            llm.diag_hn_v1,
            llm.diag_hn_v2,
            llm.diag_hn_v3,
            llm.diag_hn_v4,
        }) catch {};
        dgemma.writePhaseMs(w);
        w.writeAll("}") catch {};
    } else {
        w.print("{{\"status\":\"{s}\"}}", .{status_msg}) catch {};
    }
}
