//! Host benchmark for the whisper ASR lane.
//!
//! It runs the real checkpoint over the jfk clip and prints the time of every stage:
//! the mel front end, the convolution front end, each encoder layer (attention and feed
//! forward), the decoder cross attention memory, every decoder step (self attention,
//! cross attention, feed forward, the vocabulary projection) and the sampler.
//!
//! Build (from the repo root):
//!
//! ```
//! zig build-exe -OReleaseFast -mcpu x86_64_v3 --cache-dir .zigcache --global-cache-dir .zigcache \
//!     --name whisper-bench src/bench_whisper.zig
//! ```
//!
//! Run:
//!
//! ```
//! .\whisper-bench.exe --model C:/Users/you/kaos-data/whisper/ggml-large-v3-turbo-q8_0.bin \
//!     --wav src/fixtures/asr_jfk.wav --seconds 7.0 --threads 16
//! ```

const std = @import("std");
const whisper = @import("kernel/whisper.zig");
const llm = @import("kernel/llm.zig");

/// The io of the clock.
var g_io: std.Io = undefined;

/// A monotonic nanosecond clock for the profiler.
fn nowNs() u64 {
    return @intCast(std.Io.Clock.awake.now(g_io).nanoseconds);
}

fn ms(from: u64, to: u64) f64 {
    return @as(f64, @floatFromInt(to - from)) / 1e6;
}

/// A thread pool that runs the whisper lane the way the node runs it: the pool covers
/// every worker, and the calling core takes a share of the work.
const HostPool = struct {
    threads: []std.Thread,
    current_job: ?*llm.MatvecJob = null,
    generation: std.atomic.Value(u32) = .init(0),
    active_workers: std.atomic.Value(u32) = .init(0),
    stop: std.atomic.Value(bool) = .init(false),

    fn init(alloc: std.mem.Allocator, n_workers: usize) !*HostPool {
        const self = try alloc.create(HostPool);
        self.* = .{ .threads = try alloc.alloc(std.Thread, n_workers) };
        for (self.threads) |*t| {
            t.* = try std.Thread.spawn(.{}, workerLoop, .{self});
        }
        return self;
    }

    fn deinit(self: *HostPool, alloc: std.mem.Allocator) void {
        self.stop.store(true, .release);
        _ = self.generation.fetchAdd(1, .acq_rel);
        for (self.threads) |t| t.join();
        alloc.free(self.threads);
        alloc.destroy(self);
    }

    fn workerLoop(self: *HostPool) void {
        var last_gen: u32 = 0;
        while (true) {
            while (true) {
                const g = self.generation.load(.acquire);
                if (g != last_gen) {
                    last_gen = g;
                    break;
                }
                std.atomic.spinLoopHint();
            }
            if (self.stop.load(.acquire)) return;
            if (self.current_job) |job| {
                llm.matvecWorker(job);
            }
            _ = self.active_workers.fetchSub(1, .acq_rel);
        }
    }

    fn runJob(ctx: ?*anyopaque, job: *llm.MatvecJob) void {
        const self: *HostPool = @ptrCast(@alignCast(ctx.?));
        const nw: u32 = @intCast(self.threads.len);
        if (nw == 0) {
            llm.matvecWorker(job);
            return;
        }
        self.current_job = job;
        self.active_workers.store(nw, .release);
        _ = self.generation.fetchAdd(1, .acq_rel);
        llm.matvecWorker(job);
        while (self.active_workers.load(.acquire) != 0) {
            std.atomic.spinLoopHint();
        }
    }
};

pub fn main(init: std.process.Init) !void {
    const alloc = init.gpa;
    const io = init.io;
    g_io = io;

    var model_path: []const u8 = "C:/Users/you/kaos-data/whisper/ggml-large-v3-turbo-q8_0.bin";
    var wav_path: []const u8 = "src/fixtures/asr_jfk.wav";
    var seconds: f64 = 7.0;
    var max_tokens: usize = 64;
    var threads: usize = 0;

    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    var ai: usize = 1;
    while (ai < argv.len) : (ai += 1) {
        const a = argv[ai];
        if (std.mem.eql(u8, a, "--model") and ai + 1 < argv.len) {
            model_path = argv[ai + 1];
            ai += 1;
        } else if (std.mem.eql(u8, a, "--wav") and ai + 1 < argv.len) {
            wav_path = argv[ai + 1];
            ai += 1;
        } else if (std.mem.eql(u8, a, "--seconds") and ai + 1 < argv.len) {
            seconds = std.fmt.parseFloat(f64, argv[ai + 1]) catch seconds;
            ai += 1;
        } else if (std.mem.eql(u8, a, "--max-tokens") and ai + 1 < argv.len) {
            max_tokens = std.fmt.parseInt(usize, argv[ai + 1], 10) catch max_tokens;
            ai += 1;
        } else if (std.mem.eql(u8, a, "--threads") and ai + 1 < argv.len) {
            threads = std.fmt.parseInt(usize, argv[ai + 1], 10) catch threads;
            ai += 1;
        }
    }

    var out_buf: [8192]u8 = undefined;
    var fw = std.Io.File.stdout().writer(io, &out_buf);
    const w = &fw.interface;

    try w.print("whisper host benchmark\n", .{});
    try w.print("  model:   {s}\n", .{model_path});
    try w.print("  wav:     {s}\n", .{wav_path});
    try w.print("  seconds: {d:.2}\n", .{seconds});

    // the worker pool (the node runs the same lane on the AP cores)
    var pool: ?*HostPool = null;
    if (threads > 0) {
        pool = try HostPool.init(alloc, threads - 1);
        whisper.setPool(pool, HostPool.runJob);
        try w.print("  threads: {d}\n", .{threads});
    } else {
        try w.print("  threads: 1 (no pool)\n", .{});
    }
    defer if (pool) |p| {
        whisper.setPool(null, null);
        p.deinit(alloc);
    };
    try w.print("\n", .{});

    const t_start = nowNs();

    const model_bytes = try std.Io.Dir.cwd().readFileAlloc(io, model_path, alloc, .limited(1024 * 1024 * 1024));
    defer alloc.free(model_bytes);
    const wav_bytes = try std.Io.Dir.cwd().readFileAlloc(io, wav_path, alloc, .limited(64 * 1024 * 1024));
    defer alloc.free(wav_bytes);

    var samples = try whisper.parseWavMono16(alloc, wav_bytes);
    const want = @as(usize, @intFromFloat(seconds * @as(f64, @floatFromInt(whisper.sample_rate))));
    if (want > 0 and want < samples.len) samples = samples[0..want];

    var prof = whisper.Profiler{ .now = nowNs };
    whisper.profiler = &prof;
    defer whisper.profiler = null;

    const t_parse0 = nowNs();
    const model = try whisper.Model.parse(alloc, model_bytes);
    const t_parse = nowNs();

    const plan = whisper.MelPlan.init();
    const n_frames = whisper.melFrameCount(samples.len);
    const mel_buf = try alloc.alloc(f32, model.hp.n_mels * n_frames);
    defer alloc.free(mel_buf);
    const scratch = try alloc.alloc(f32, samples.len + whisper.stage_1_pad + 2 * whisper.stage_2_pad + 4096);
    defer alloc.free(scratch);

    const t_mel0 = nowNs();
    const mel = whisper.logMelSpectrogram(&plan, samples, model.filters, mel_buf, scratch, 0);
    const t_mel = nowNs();

    const t_enc0 = nowNs();
    const enc = try whisper.encode(alloc, &model, mel, 0);
    const t_enc = nowNs();

    const t_dec0 = nowNs();
    var dec = try whisper.Decoder.init(alloc, &model, enc);
    const t_dec = nowNs();

    // the prompt: <|startoftranscript|>, the language and the task token
    var n_past: usize = 0;
    try dec.step(model.sp.sot, n_past);
    n_past += 1;
    if (model.multilingual) {
        try dec.step(model.sp.lang_first, n_past);
        n_past += 1;
        try dec.step(model.sp.transcribe, n_past);
        n_past += 1;
    }

    var sampler = whisper.Sampler{
        .model = &model,
        .generated = &.{},
        .logprobs = try alloc.alloc(f32, model.hp.n_vocab),
        .seek_delta = 100 * 100,
    };
    defer alloc.free(sampler.logprobs);

    var tokens: std.ArrayList(i32) = .empty;
    defer tokens.deinit(alloc);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(alloc);

    const t_loop0 = nowNs();
    var i: usize = 0;
    while (i < max_tokens) : (i += 1) {
        const t_sample = nowNs();
        const token = sampler.sample(dec.logits);
        prof.sampler_ms[i] = @as(f64, @floatFromInt(nowNs() - t_sample)) / 1e6;
        try tokens.append(alloc, token);
        sampler.generated = tokens.items;
        if (token == model.sp.eot) break;
        try text.appendSlice(alloc, model.tokenText(token));
        try dec.step(token, n_past + i);
    }
    const t_loop = nowNs();
    prof.n_steps = tokens.items.len;
    const t_end = nowNs();

    // ---------------------------------------------------------------- report
    try w.print("model: vocab {d}, audio ctx {d}, state {d}, encoder layers {d}, text layers {d}\n", .{
        model.hp.n_vocab,
        model.hp.n_audio_ctx,
        model.hp.n_audio_state,
        model.hp.n_audio_layer,
        model.hp.n_text_layer,
    });
    try w.print("clip: {d} samples ({d:.2} s), mel frames {d}\n\n", .{
        samples.len,
        @as(f64, @floatFromInt(samples.len)) / @as(f64, @floatFromInt(whisper.sample_rate)),
        mel.n_frames,
    });

    try w.print("stage                     time (ms)\n", .{});
    try w.print("model parse              {d:>10.1}\n", .{ms(t_parse0, t_parse)});
    try w.print("mel front end            {d:>10.1}\n", .{ms(t_mel0, t_mel)});
    try w.print("encoder total            {d:>10.1}\n", .{ms(t_enc0, t_enc)});
    try w.print("  conv front end         {d:>10.1}\n", .{prof.conv_ms});
    var enc_attn: f64 = 0;
    var enc_ffn: f64 = 0;
    var enc_soft: f64 = 0;
    var enc_core: f64 = 0;
    for (0..prof.n_layers) |l| {
        enc_attn += prof.enc_attn_ms[l];
        enc_ffn += prof.enc_ffn_ms[l];
        enc_soft += prof.enc_attn_soft_ms[l];
        enc_core += prof.enc_attn_core_ms[l];
    }
    try w.print("  attention (all layers) {d:>10.1}\n", .{enc_attn});
    try w.print("    core of it           {d:>10.1}\n", .{enc_core});
    try w.print("    softmax of it        {d:>10.1}\n", .{enc_soft});
    try w.print("  feed forward (all)     {d:>10.1}\n", .{enc_ffn});
    try w.print("decoder init             {d:>10.1}\n", .{ms(t_dec0, t_dec)});
    try w.print("  cross attention memory  {d:>10.1}\n", .{prof.dec_kv_ms});
    try w.print("decoder loop             {d:>10.1}\n", .{ms(t_loop0, t_loop)});
    try w.print("total                    {d:>10.1}\n", .{ms(t_start, t_end)});

    try w.print("\nencoder layers (ms)\n", .{});
    try w.print("  layer   attention   feed forward\n", .{});
    for (0..prof.n_layers) |l| {
        try w.print("  {d:>5}  {d:>9.1}  {d:>12.1}\n", .{ l, prof.enc_attn_ms[l], prof.enc_ffn_ms[l] });
    }

    try w.print("\ndecoder steps (ms)\n", .{});
    try w.print("  step   self    cross      ffn   logits  sampler\n", .{});
    for (0..prof.n_steps) |t| {
        try w.print("  {d:>4}  {d:>6.1}  {d:>6.1}  {d:>6.1}  {d:>6.1}  {d:>7.1}\n", .{
            t,
            prof.dec_self_ms[t],
            prof.dec_cross_ms[t],
            prof.dec_ffn_ms[t],
            prof.dec_logits_ms[t],
            prof.sampler_ms[t],
        });
    }

    try w.print("\ntokens ({d}):\n", .{tokens.items.len});
    for (tokens.items) |t| try w.print(" {d}", .{t});
    try w.print("\n\ntext: {s}\n", .{text.items});
    try w.flush();
}
