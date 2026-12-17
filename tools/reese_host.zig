//! Host runner for the kernel's own Reese decoder (tier2 + llm + bpe), to debug off-node.
//!   zig build reese-host -Doptimize=ReleaseFast -- tok    <file.ksf> <probes.jsonl> <out.jsonl>
//!   zig build reese-host -Doptimize=ReleaseFast -- logits <file.ksf> <probes.jsonl> <out.jsonl> [k=10]
//!   zig build reese-host -Doptimize=ReleaseFast -- gen    <file.ksf> <probes.jsonl> <out.jsonl> [max_tokens=96]
//!   zig build reese-host -Doptimize=ReleaseFast -- layers <file.ksf> <probes.jsonl> <out.jsonl> [probe_id]
//!     residual stream after the embedding and after each layer, at the last prompt token
//! Prompts match tools/silicon_probe.py: user-only ChatML (the kernel adds BOS), greedy.
//! Host builds use llm.zig's pure-Zig Q4_K path, not the node's Zen 4 objects: expect near, not
//! bit-identical, agreement with silicon.
const std = @import("std");
const kaos = @import("kaos");
const tier2 = kaos.kernel.tier2;

const Probe = struct { id: []const u8, question: []const u8 };
const Top = struct { id: u32, logit: f32 };

var gen_alloc: std.mem.Allocator = undefined;
var gen_buf: std.ArrayList(u8) = .empty;
fn emit(s: []const u8) void {
    gen_buf.appendSlice(gen_alloc, s) catch {};
}
fn noYield() void {}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 5) {
        std.debug.print("usage: reese-host tok|logits|gen <file.ksf> <probes.jsonl> <out.jsonl> [n]\n", .{});
        std.process.exit(2);
    }
    const mode = args[1];
    const gpa = init.gpa;
    const cwd = std.Io.Dir.cwd();

    // initFromKsf needs a 4096-aligned blob that outlives the model.
    const raw = try cwd.readFileAlloc(init.io, args[2], gpa, .unlimited);
    const blob = try std.heap.page_allocator.alignedAlloc(u8, .fromByteUnits(4096), raw.len);
    @memcpy(blob, raw);
    gpa.free(raw);
    tier2.initFromBlob(std.heap.page_allocator, blob);
    if (!tier2.ready) {
        std.debug.print("load failed: {s}\n", .{tier2.status_msg});
        std.process.exit(1);
    }

    // layers mode takes a probe id as its last argument; the other modes take a count.
    const is_layers = std.mem.eql(u8, mode, "layers");
    const select: ?[]const u8 = if (is_layers and args.len > 5) args[5] else null;
    const n_arg: usize = if (!is_layers and args.len > 5) try std.fmt.parseInt(usize, args[5], 10) else if (std.mem.eql(u8, mode, "gen")) 96 else 10;
    const probes_src = try cwd.readFileAlloc(init.io, args[3], gpa, .limited(16 * 1024 * 1024));
    defer gpa.free(probes_src);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    gen_alloc = gpa;
    defer gen_buf.deinit(gpa);

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var ids: [2048]u32 = undefined;
    var done: usize = 0;
    var lines = std.mem.splitScalar(u8, probes_src, '\n');
    while (lines.next()) |line| {
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        if (std.mem.eql(u8, mode, "chat")) {
            // Each line is an OpenAI request body; same render/generate/parse path as the kernel /v1 route.
            const oc = kaos.kernel.openai_chat;
            oc.lfm25_format = tier2.model.cfg.vocab >= 128000;
            if (oc.lfm25_format) tier2.repetition_penalty = 1.05;
            tier2.repetition_loop_guard = !oc.lfm25_format;
            const pbuf = try a.alloc(u8, 128 * 1024);
            const r = try oc.render(a, line, kaos.kernel.reese_lfm.DEFAULT_SYSTEM_PROMPT, pbuf, true);
            gen_buf.clearRetainingCapacity();
            try tier2.generate(r.prompt, r.max_tokens orelse n_arg, r.temperature orelse 0, 0, &emit, &noYield);
            const reply = try oc.parseReply(a, gen_buf.items, r.has_tools);
            const meta: oc.Meta = .{ .id = done, .created = 0, .model = r.model, .prompt_tokens = tier2.last_prompt_tokens, .completion_tokens = tier2.last_tokens };
            var aw: std.Io.Writer.Allocating = .init(a);
            try oc.writeCompletion(&aw.writer, meta, reply, oc.finishReason(reply, tier2.last_hit_length));
            try out.print(gpa, "{s}\n", .{aw.written()});
            done += 1;
            std.debug.print("[{d}] raw: {s}\n", .{ done, gen_buf.items });
            continue;
        }
        const p = try std.json.parseFromSliceLeaky(Probe, a, line, .{ .ignore_unknown_fields = true });
        const prompt = try std.fmt.allocPrint(a, "<|im_start|>user\n{s}<|im_end|>\n<|im_start|>assistant\n", .{p.question});
        const n = tier2.encodeWithBos(prompt, &ids);

        if (std.mem.eql(u8, mode, "tok")) {
            try out.print(gpa, "{f}\n", .{std.json.fmt(.{ .id = p.id, .ids = ids[0..n] }, .{})});
        } else if (std.mem.eql(u8, mode, "logits")) {
            tier2.sess.reset();
            for (ids[0..n], 0..) |t, i| try tier2.runPass(t, i == n - 1, &noYield);
            const top = try topK(a, tier2.sess.logits, n_arg);
            try out.print(gpa, "{f}\n", .{std.json.fmt(.{ .id = p.id, .ids = ids[0..n], .top = top }, .{})});
        } else if (is_layers) {
            // Residual stream at every prompt position: after the embedding, then after each layer.
            // Logits are requested only on the last position, exactly as generate() prefills.
            if (select) |want| if (!std.mem.eql(u8, p.id, want)) continue;
            tier2.sess.reset();
            var per_pos: std.ArrayList([][]f32) = .empty;
            for (ids[0..n], 0..) |t, pos| {
                var snaps: std.ArrayList([]f32) = .empty;
                try tier2.sess.begin(t);
                while (true) {
                    const ran = tier2.sess.phase == .embed or tier2.sess.phase == .layer;
                    const finished = tier2.sess.step(pos == n - 1);
                    if (ran) try snaps.append(a, try a.dupe(f32, tier2.sess.x));
                    if (finished) break;
                }
                try per_pos.append(a, snaps.items);
            }
            try out.print(gpa, "{f}\n", .{std.json.fmt(.{ .id = p.id, .ids = ids[0..n], .x = per_pos.items }, .{})});
        } else if (std.mem.eql(u8, mode, "gen")) {
            gen_buf.clearRetainingCapacity();
            try tier2.generate(prompt, n_arg, 0, 0, &emit, &noYield);
            try out.print(gpa, "{f}\n", .{std.json.fmt(.{ .id = p.id, .completion = gen_buf.items }, .{})});
        } else {
            std.debug.print("unknown mode {s}\n", .{mode});
            std.process.exit(2);
        }
        done += 1;
        std.debug.print("[{d}] {s}\n", .{ done, p.id });
    }
    try cwd.writeFile(init.io, .{ .sub_path = args[4], .data = out.items });
    std.debug.print("reese-host {s}: {d} probes -> {s}\n", .{ mode, done, args[4] });
}

/// k largest logits, highest first. ponytail: O(k*vocab) selection; fine for k <= 50.
fn topK(a: std.mem.Allocator, logits: []const f32, k: usize) ![]Top {
    const res = try a.alloc(Top, @min(k, logits.len));
    for (res, 0..) |*r, j| {
        var best: u32 = 0;
        var best_v: f32 = -std.math.inf(f32);
        for (logits, 0..) |v, i| {
            if (v <= best_v) continue;
            var taken = false;
            for (res[0..j]) |prev| taken = taken or prev.id == i;
            if (!taken) {
                best = @intCast(i);
                best_v = v;
            }
        }
        r.* = .{ .id = best, .logit = best_v };
    }
    return res;
}
