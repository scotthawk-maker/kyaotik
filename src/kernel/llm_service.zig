//! Kernel glue for real LLM inference (llm.zig): loads a GGUF from the host's ext4 disk into
//! RAM, indexes it, and runs generation jobs, all advanced from the main poll loop so the
//! network stays responsive.
//!
//! Weights live in system RAM (UEFI LoaderData pages). The CPU cannot compute efficiently
//! out of a GPU BAR (uncached PCIe reads) and Kyaotik has no GPU compute driver, so RAM is the
//! only place a CPU forward pass can run from at useful speed.

const std = @import("std");
const builtin = @import("builtin");
const uefi = std.os.uefi;
const llm = @import("llm.zig");
const inkling2 = @import("inkling2.zig");
const ksf = @import("ksf.zig");
const mp_mod = @import("mp.zig");
const cpuid = @import("cpuid.zig");
const vram_mod = @import("vram.zig");

pub const Phase = enum { empty, loading, ready, failed };

/// Bytes read from disk per main-loop tick (~20 ms at NVMe/BlockIo speeds).
const LOAD_CHUNK: usize = 8 * 1024 * 1024;
/// Tokenizer maps, tensor index and other metadata.
const META_BYTES: usize = 96 * 1024 * 1024;
pub const DEFAULT_CTX: usize = 2048;
pub const MAX_PROMPT_TOKENS = 2048;
pub const TEXT_CAP = 16 * 1024;

// Large buffers live in .bss (undefined); only small fields are in the Service struct, whose
// defaults would otherwise be emitted into the image's .data section.
var prompt_storage: [MAX_PROMPT_TOKENS]u32 = undefined;
var text_storage: [TEXT_CAP]u8 = undefined;
var path_storage: [256]u8 = undefined;

pub const Service = struct {
    phase: Phase = .empty,
    err: []const u8 = &.{},

    // Load state
    path_len: usize = 0,
    file_size: u64 = 0,
    loaded: u64 = 0,
    blob: []u8 = &.{},
    meta_mem: []u8 = &.{},
    sess_mem: []u8 = &.{},
    ctx_limit: usize = DEFAULT_CTX,
    load_start_ms: u64 = 0,
    load_ms: u64 = 0,

    is_inkling2: bool = false,
    model: llm.Model = undefined,
    session: llm.Session = undefined,
    ink_model: inkling2.Model = undefined,
    ink_session: inkling2.Session = undefined,
    mp: ?*const mp_mod.MpServices = null,
    cores: usize = 1,

    gen: Gen = .{},

    pub const Gen = struct {
        active: bool = false,
        done: bool = false,
        job_id: u32 = 0,
        prompt: *[MAX_PROMPT_TOKENS]u32 = &prompt_storage,
        n_prompt: usize = 0,
        fed: usize = 0, // prompt tokens already run through the model
        max_new: usize = 0,
        produced: usize = 0,
        temperature: f32 = 0,
        rng: u64 = 0,
        text: *[TEXT_CAP]u8 = &text_storage,
        text_len: usize = 0,
        stop_reason: []const u8 = &.{},
        start_ms: u64 = 0,
        prefill_ms: u64 = 0,
        end_ms: u64 = 0,
    };

    pub fn path(self: *const Service) []const u8 {
        return path_storage[0..self.path_len];
    }

    pub fn name(self: *const Service) []const u8 {
        if (self.phase != .ready) return "";
        return if (self.is_inkling2) self.ink_model.name() else self.model.name;
    }

    pub fn unload(self: *Service) void {
        llm.pool = null;
        self.is_inkling2 = false;
        freePages(self.blob);
        freePages(self.meta_mem);
        freePages(self.sess_mem);
        self.blob = &.{};
        self.meta_mem = &.{};
        self.sess_mem = &.{};
        self.gen = .{ .job_id = self.gen.job_id };
        vram_mod.Qwen2Vocab.reset();
        self.phase = .empty;
    }

    fn fail(self: *Service, why: []const u8) void {
        self.err = why;
        self.phase = .failed;
        llm.pool = null;
    }

    /// Advances loading or generation by one bounded unit of work. Call every loop iteration.
    /// Returns TSC cycles spent on work, or 0 if idle.
    pub fn tick(self: *Service) u64 {
        switch (self.phase) {
            .loading => {
                const t0 = cpuid.CpuFeatures.rdtsc();
                self.tickLoad();
                return cpuid.CpuFeatures.rdtsc() -% t0;
            },
            .ready => {
                if (self.gen.active) {
                    const t0 = cpuid.CpuFeatures.rdtsc();
                    self.tickGen();
                    return cpuid.CpuFeatures.rdtsc() -% t0;
                }
                return 0;
            },
            else => return 0,
        }
    }

    /// Starts loading model from incoming network stream (HTTP/UDP).
    pub fn startStream(self: *Service, total_bytes: u64, name_str: []const u8, ctx: usize, mp: ?*const mp_mod.MpServices) error{ Busy, OutOfMemory }!void {
        if (self.phase == .loading or self.gen.active) return error.Busy;
        self.unload();
        self.blob = allocPages(@intCast(total_bytes)) orelse return error.OutOfMemory;
        self.file_size = total_bytes;
        self.loaded = 0;
        var actual_len: usize = 0;
        while (actual_len < name_str.len and name_str[actual_len] != 0) : (actual_len += 1) {}
        self.path_len = @min(actual_len, path_storage.len);
        @memcpy(path_storage[0..self.path_len], name_str[0..self.path_len]);
        self.ctx_limit = if (ctx > 0) ctx else DEFAULT_CTX;
        self.mp = mp;
        self.cores = 1;
        self.phase = .loading;
        self.load_start_ms = cpuid.CpuFeatures.getMonotonicMs();
        self.err = "";
    }

    /// Starts loading model from raw binary TCP stream (port 8082).
    /// Bypasses HTTP/JSON-RPC wrappers for maximum line-rate throughput.
    pub fn startRawTcpStream(self: *Service, max_bytes: usize, mp: ?*const mp_mod.MpServices) error{ Busy, OutOfMemory }!void {
        if (self.phase == .loading and self.blob.len > 0) return;
        var try_bytes = max_bytes;
        while (try_bytes >= 256 * 1024 * 1024) : (try_bytes -%= 256 * 1024 * 1024) {
            if (self.startStream(try_bytes, "qwen2_raw_tcp.gguf", DEFAULT_CTX, mp)) |_| {
                self.file_size = 0;
                return;
            } else |e| {
                if (e == error.Busy) return error.Busy;
            }
        }
        return error.OutOfMemory;
    }

    /// Appends a raw chunk directly to the in-memory DRAM model blob.
    pub fn writeRawChunk(self: *Service, data: []const u8) void {
        self.writeStreamChunk(self.loaded, data);
    }

    /// Finalizes raw TCP stream upon connection close (FIN), parsing GGUF metadata.
    pub fn finishRawTcpStream(self: *Service) void {
        if (self.phase != .loading) return;
        if (self.loaded == 0) {
            self.unload();
            return;
        }
        if (self.file_size > 0 and self.loaded < self.file_size) {
            return self.fail("stream truncated before expected file size");
        }
        self.file_size = self.loaded;
        self.finishLoad();
    }

    /// Appends a chunk to the streamed model blob.
    pub fn writeStreamChunk(self: *Service, offset: u64, data: []const u8) void {
        if (self.phase != .loading) return;
        if (offset + data.len > self.blob.len) return;
        // Strictly contiguous: drop gap chunks to prevent zero holes in DRAM and trigger sender rewind
        if (offset > self.loaded) return;
        @memcpy(self.blob[@intCast(offset)..@intCast(offset + data.len)], data);
        if (offset + data.len > self.loaded) self.loaded = offset + data.len;
    }

    fn tickLoad(self: *Service) void {
        if (self.file_size > 0 and self.loaded >= self.file_size) {
            self.finishLoad();
        }
    }

    /// The file is fully in `blob`: index the GGUF, set up the KV cache and the core pool.
    pub fn finishLoad(self: *Service) void {
        if (self.loaded > 0 and self.loaded < self.blob.len) {
            self.blob = self.blob[0..@intCast(self.loaded)];
        }
        self.meta_mem = allocPages(META_BYTES) orelse return self.fail("out of memory (metadata)");
        var meta_fba = std.heap.FixedBufferAllocator.init(self.meta_mem);

        // Detect Inkling 2 / Inkling 2 Loop KSF images before falling through to llm.Model.init
        var inkling_detected = false;
        if (self.blob.len >= ksf.SECTOR_SIZE) {
            var hdr_buf: [ksf.SECTOR_SIZE]u8 align(8) = undefined;
            @memcpy(&hdr_buf, self.blob[0..ksf.SECTOR_SIZE]);
            if (ksf.parseHeaderSector(&hdr_buf)) |hdr| {
                const a = hdr.getArch();
                if (std.mem.eql(u8, a, "inkling2") or std.mem.eql(u8, a, "inkling2_loop")) {
                    inkling_detected = true;
                }
            }
        }

        if (inkling_detected) {
            self.ink_model = inkling2.Model.initFromKsf(meta_fba.allocator(), self.blob) catch |e| {
                return self.fail(@errorName(e));
            };
            self.sess_mem = allocPages(inkling2.Model.sessionBytes(self.ink_model.cfg, self.ctx_limit)) orelse return self.fail("out of memory (KV cache)");
            var sess_fba = std.heap.FixedBufferAllocator.init(self.sess_mem);
            self.ink_session = inkling2.Session.init(sess_fba.allocator(), &self.ink_model, self.ctx_limit) catch return self.fail("session allocation");
            self.is_inkling2 = true;
        } else {
            self.is_inkling2 = false;
            self.model = llm.Model.init(meta_fba.allocator(), self.blob, self.ctx_limit) catch |e| {
                if ((e == error.MissingTensor or e == error.UnsupportedTensorType) and llm.last_missing_tensor_len > 0) {
                    return self.fail(llm.last_missing_tensor[0..llm.last_missing_tensor_len]);
                }
                return self.fail(@errorName(e));
            };
            self.sess_mem = allocPages(llm.Model.sessionBytes(self.model.cfg)) orelse return self.fail("out of memory (KV cache)");
            var sess_fba = std.heap.FixedBufferAllocator.init(self.sess_mem);
            self.session = llm.Session.init(sess_fba.allocator(), &self.model) catch return self.fail("session allocation");
        }

        self.cores = 1;
        if (self.mp) |mp| {
            if (mp.getProcessorsCount()) |c| {
                if (c.enabled > 1) {
                    self.cores = c.enabled;
                    llm.pool = .{ .ctx = @ptrCast(@constCast(mp)), .run = mpRun };
                }
            } else |_| {}
        }
        self.load_ms = cpuid.CpuFeatures.getMonotonicMs() -| self.load_start_ms;
        // Zero-alloc population of Qwen2 BPE vocabulary table for instant logit projection
        vram_mod.Qwen2Vocab.populateFromBlob(self.blob);
        self.phase = .ready;
    }

    fn encodePrompt(self: *const Service, prompt: []const u8, buf: []u32, chat: bool) usize {
        const tok = &self.model.tokenizer;
        var n: usize = 0;
        if (chat and tok.token_ids.get("<|im_start|>") != null) {
            n += tok.encode("<|im_start|>user\n", buf[n..]);
            n += tok.encode(prompt, buf[n..]);
            n += tok.encode("<|im_end|>\n<|im_start|>assistant\n", buf[n..]);
        } else {
            const add_bos_meta = if (self.model.gguf) |g| g.getInt("tokenizer.ggml.add_bos_token") else null;
            const should_add_bos = if (add_bos_meta) |v| v == 1 else blk: {
                if (self.model.cfg.is_qwen35 or self.model.cfg.rope_neox) break :blk false; // Qwen family never prepends BOS
                break :blk self.model.tokenizer.bos != null;
            };
            if (tok.bos != null and should_add_bos and !std.mem.startsWith(u8, prompt, "<|im_start|>") and !std.mem.startsWith(u8, prompt, "<|endoftext|>")) {
                buf[0] = tok.bos.?;
                n = 1;
            }
            n += tok.encode(prompt, buf[n..]);
        }
        if (n == 0) {
            buf[0] = if (tok.bos) |b| b else 1;
            n = 1;
        }
        return n;
    }

    /// Queues a generation job. With `chat`, the prompt is wrapped in the ChatML template
    /// when the vocabulary has <|im_start|>.
    pub fn submit(self: *Service, prompt: []const u8, max_new: usize, temperature: f32, chat: bool) error{ NotReady, Busy, PromptTooLong }!u32 {
        if (self.phase != .ready) return error.NotReady;
        if (self.gen.active) return error.Busy;
        const id = self.gen.job_id +% 1;
        self.gen = .{ .job_id = id, .max_new = max_new, .temperature = temperature, .rng = cpuid.CpuFeatures.rdtsc() | 1 };
        const n = if (self.is_inkling2) blk: {
            const cnt = self.ink_model.encodeText(prompt, self.gen.prompt);
            if (cnt == 0) {
                self.gen.prompt[0] = self.ink_model.bos_id;
                break :blk 1;
            }
            break :blk cnt;
        } else self.encodePrompt(prompt, self.gen.prompt, chat);
        const ctx_cap = if (self.is_inkling2) self.ink_session.max_ctx else self.model.cfg.ctx;
        if (n >= MAX_PROMPT_TOKENS - 1 or n + max_new > ctx_cap) return error.PromptTooLong;
        self.gen.n_prompt = n;
        self.gen.start_ms = cpuid.CpuFeatures.getMonotonicMs();
        self.gen.active = true;
        if (self.is_inkling2) self.ink_session.reset() else self.session.reset();
        return id;
    }

    fn tickGen(self: *Service) void {
        const g = &self.gen;
        if (self.is_inkling2) {
            if (g.fed < g.n_prompt) {
                const is_last = (g.fed + 1 == g.n_prompt);
                self.ink_session.forward(g.prompt[g.fed], is_last) catch return self.finish("context_full");
                g.fed += 1;
                return;
            }
            if (g.produced == 0 and g.prefill_ms == 0) g.prefill_ms = @max(1, cpuid.CpuFeatures.getMonotonicMs() -| g.start_ms);
            const next = llm.sample(self.ink_session.logits, g.temperature, &g.rng);
            if (next == self.ink_model.eos_id) return self.finish("eos");
            g.text_len += self.ink_model.decodeToken(next, g.text[g.text_len..]);
            g.produced += 1;
            if (g.produced >= g.max_new) return self.finish("max_tokens");
            if (g.text_len + 64 >= TEXT_CAP) return self.finish("text_buffer_full");
            self.ink_session.forward(next, true) catch return self.finish("context_full");
            return;
        }
        const s = &self.session;
        if (s.phase != .idle) {
            // Logits are needed for the last prompt token and every generated token
            if (!s.step(g.fed == g.n_prompt)) return;
            return; // pass complete; act on it next tick
        }
        if (g.fed < g.n_prompt) {
            s.begin(g.prompt[g.fed]) catch return self.finish("context_full");
            g.fed += 1;
            return;
        }
        if (g.produced == 0 and g.prefill_ms == 0) g.prefill_ms = @max(1, cpuid.CpuFeatures.getMonotonicMs() -| g.start_ms);
        const next = llm.sample(s.logits, g.temperature, &g.rng);
        if (self.model.tokenizer.isEndOfGeneration(next) or next == 151643) return self.finish("eos");
        g.text_len += self.model.tokenizer.decodeToken(next, g.text[g.text_len..]);
        g.produced += 1;
        if (g.produced >= g.max_new) return self.finish("max_tokens");
        if (g.text_len + 64 >= TEXT_CAP) return self.finish("text_buffer_full");
        s.begin(next) catch return self.finish("context_full");
    }

    fn finish(self: *Service, reason: []const u8) void {
        self.gen.stop_reason = reason;
        self.gen.active = false;
        self.gen.done = true;
        self.gen.end_ms = cpuid.CpuFeatures.getMonotonicMs();
    }

    /// Decode speed of the current/last job in tokens per second (0 before decoding).
    pub fn tokensPerSec(self: *const Service) f64 {
        const g = &self.gen;
        const end = if (g.done) g.end_ms else cpuid.CpuFeatures.getMonotonicMs();
        const decode_ms = end -| (g.start_ms + g.prefill_ms);
        if (g.produced == 0 or decode_ms == 0) return 0;
        return @as(f64, @floatFromInt(g.produced)) * 1000.0 / @as(f64, @floatFromInt(decode_ms));
    }

    /// Synchronous generation runner with 256-bit AVX2 SIMD ArgMax and Qwen2 BPE decoding.
    pub fn generateSync(self: *Service, prompt: []const u8, max_tokens: usize, out_buf: []u8) !struct { text: []const u8, tokens: usize, tps: f64 } {
        if (self.phase != .ready) return error.NotReady;
        if (self.is_inkling2) {
            var p_tokens: [MAX_PROMPT_TOKENS]u32 = undefined;
            var n_prompt = self.ink_model.encodeText(prompt, &p_tokens);
            if (n_prompt == 0) {
                p_tokens[0] = self.ink_model.bos_id;
                n_prompt = 1;
            }
            const max_p = @min(n_prompt, self.ink_session.max_ctx - 2);
            self.ink_session.reset();
            const t0 = cpuid.CpuFeatures.getMonotonicMs();
            for (p_tokens[0..max_p], 0..) |t, i| {
                self.ink_session.forward(t, i + 1 == max_p) catch return error.ContextFull;
            }
            var text_len: usize = 0;
            var produced: usize = 0;
            const target_max = @min(max_tokens, 256);
            while (produced < target_max) : (produced += 1) {
                const next = llm.argmax(self.ink_session.logits);
                if (next == self.ink_model.eos_id) break;
                var t_buf: [128]u8 = undefined;
                const nd = self.ink_model.decodeToken(next, &t_buf);
                if (text_len + nd > out_buf.len) break;
                @memcpy(out_buf[text_len .. text_len + nd], t_buf[0..nd]);
                text_len += nd;
                self.ink_session.forward(next, true) catch break;
            }
            const elapsed_ms = @max(1, cpuid.CpuFeatures.getMonotonicMs() -| t0);
            const tps = @as(f64, @floatFromInt(produced)) * 1000.0 / @as(f64, @floatFromInt(elapsed_ms));
            return .{ .text = out_buf[0..text_len], .tokens = produced, .tps = tps };
        }
        const tok = &self.model.tokenizer;
        var p_tokens: [MAX_PROMPT_TOKENS]u32 = undefined;
        const n_prompt = self.encodePrompt(prompt, &p_tokens, true);

        const max_p = @min(n_prompt, self.model.cfg.ctx - 2);
        self.session.reset();
        const t0 = cpuid.CpuFeatures.getMonotonicMs();

        for (p_tokens[0..max_p], 0..) |t, i| {
            self.session.forward(t, i + 1 == max_p) catch return error.ContextFull;
        }

        var text_len: usize = 0;
        var produced: usize = 0;
        const target_max = @min(max_tokens, 256);

        while (produced < target_max) : (produced += 1) {
            // AVX2 256-bit SIMD ArgMax scan across 151,936 logits
            const next = llm.argmax(self.session.logits);

            // EOS boundary: 151643 == <|im_end|>, or tokenizer EOS
            if (next == 151643 or tok.isEndOfGeneration(next) or vram_mod.Qwen2Vocab.isEos(next)) {
                const eos_marker = "<|endoftext|>";
                if (text_len + eos_marker.len <= out_buf.len) {
                    @memcpy(out_buf[text_len .. text_len + eos_marker.len], eos_marker);
                    text_len += eos_marker.len;
                }
                break;
            }

            var t_buf: [128]u8 = undefined;
            const nd = if (vram_mod.Qwen2Vocab.token_count > 0)
                vram_mod.Qwen2Vocab.decodeTokenBytes(next, &t_buf)
            else
                tok.decodeToken(next, &t_buf);
            const piece = t_buf[0..nd];

            if (text_len + piece.len > out_buf.len) break;
            @memcpy(out_buf[text_len .. text_len + piece.len], piece);
            text_len += piece.len;

            self.session.forward(next, true) catch break;
        }

        const elapsed_ms = @max(1, cpuid.CpuFeatures.getMonotonicMs() -| t0);
        const tps = @as(f64, @floatFromInt(produced)) * 1000.0 / @as(f64, @floatFromInt(elapsed_ms));

        return .{
            .text = out_buf[0..text_len],
            .tokens = produced,
            .tps = tps,
        };
    }
};

pub var global: Service = .{};

/// Matvec on all cores: every AP runs the worker (blocking), then the BSP finishes any rows
/// left over (e.g. if MP services refused the dispatch).
pub fn mpRun(ctx: ?*anyopaque, job: *llm.MatvecJob) void {
    const mp: *const mp_mod.MpServices = @ptrCast(@alignCast(ctx.?));
    mp.startupAllAPs(cpuid.ApEntry(apEntry, "kaos_llm_service_ap").ptr, job, 0) catch {};
    llm.matvecWorker(job);
}

fn apEntry(arg: ?*anyopaque) callconv(.c) void {
    _ = cpuid.enableAvx();
    llm.matvecWorker(@ptrCast(@alignCast(arg.?)));
}

fn allocPages(bytes: usize) ?[]u8 {
    if (bytes == 0) return null;
    if (builtin.os.tag == .uefi) {
        const bs = uefi.system_table.boot_services orelse return null;
        const pages = bs.allocatePages(.any, .loader_data, (bytes + 4095) / 4096) catch return null;
        const p: [*]u8 = @ptrCast(pages.ptr);
        return p[0..bytes];
    }
    return std.heap.page_allocator.alloc(u8, bytes) catch null;
}

fn freePages(mem: []u8) void {
    if (mem.len == 0) return;
    if (builtin.os.tag == .uefi) {
        const bs = uefi.system_table.boot_services orelse return;
        const p: [*]align(4096) uefi.Page = @ptrCast(@alignCast(mem.ptr));
        bs.freePages(p[0 .. (mem.len + 4095) / 4096]) catch {};
        return;
    }
    std.heap.page_allocator.free(mem);
}
