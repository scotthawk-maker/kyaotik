//! Host-side DiffusionGemma 26B-A4B (Gemma-4 MoE + dual-region prefix-LM/bidirectional canvas)
//! unified step-0 forward pass over a memory-mapped GGUF image.
//!
//! Uses `src/kernel/llm.zig` primitives (`Gguf`, `Tensor`, `matvecSeq`, `matvec`, `rmsNorm`,
//! `ropePartial`, `dot`, `softmax`, `gelu`, `subTensor`, `dequantRow`) directly on quantized weights.

const std = @import("std");
const builtin = @import("builtin");
pub const llm = @import("llm.zig");
pub const gemma_tok = @import("gemma_tok.zig");
const cpuid = @import("cpuid.zig");
const lab = @import("../simd/lab_kernels.zig");

pub const MAX_LAYERS: usize = 30;
pub const MAX_EXPERTS: usize = 128;

pub const PAD_TOKEN_ID: u32 = 0;
pub const EOS_TOKEN_ID: u32 = 1;
pub const BOS_TOKEN_ID: u32 = 2;
pub const TURN_END_TOKEN_ID: u32 = 106;
/// Default PRNG seed for DiffusionGemma canvas init and EB renoise when caller omits `seed`.
pub const DEFAULT_SEED: u64 = 42;

pub inline fn isStopToken(id: u32) bool {
    return id == EOS_TOKEN_ID or id == TURN_END_TOKEN_ID;
}

/// Cuts `canvas` at the first `<eos>` (1) or `<turn|>` (106), or at the onset of a
/// stride 1..2 repetition loop (>= 6 repeats, e.g. trailing `<pad>` fill), matching
/// `trim_canvas` in `diffusion-cli.cpp`.
pub fn trimCanvas(canvas: []const u32) []const u32 {
    var cut: usize = canvas.len;
    for (canvas, 0..) |id, i| {
        if (isStopToken(id)) {
            cut = i;
            break;
        }
    }
    var i: usize = 0;
    while (i + 1 < cut) : (i += 1) {
        var loop = false;
        var stride: usize = 1;
        while (stride <= 2 and !loop) : (stride += 1) {
            var reps: usize = 0;
            var j: usize = i;
            while (j + stride < canvas.len and canvas[j] == canvas[j + stride]) : (j += stride) {
                reps += 1;
            }
            loop = (reps >= 6);
        }
        if (loop) {
            cut = i;
            break;
        }
    }
    return canvas[0..cut];
}

pub const LayerSum = struct {
    prompt_sum: f64,
    canvas_sum: f64,
};

pub const TopEntry = struct {
    id: u32,
    logit: f32,
};

pub fn findTop5(logits: []const f32) [5]TopEntry {
    var top: [5]TopEntry = [_]TopEntry{.{ .id = 0, .logit = -std.math.inf(f32) }} ** 5;
    for (logits, 0..) |v, idx| {
        if (v > top[4].logit) {
            var pos: usize = 4;
            while (pos > 0 and v > top[pos - 1].logit) : (pos -= 1) {
                top[pos] = top[pos - 1];
            }
            top[pos] = .{ .id = @intCast(idx), .logit = v };
        }
    }
    return top;
}

pub fn lookupIdLogits(logits: []const f32, ids: []const u32, out: []TopEntry) []TopEntry {
    const n = @min(ids.len, out.len);
    for (ids[0..n], 0..) |id, i| {
        out[i] = .{
            .id = id,
            .logit = if (id < logits.len) logits[id] else -std.math.inf(f32),
        };
    }
    return out[0..n];
}

pub const DualRowParity = struct {
    pass: bool,
    top1_id_match: bool,
    worst_id: u32,
    worst_u_diff: f32,
    worst_kv_diff: ?f32,
};

pub fn checkRowDualParity(
    got_top1_id: u32,
    id_logits: [5]TopEntry,
    ref_unified: [5]TopEntry,
    ref_kv: [5]TopEntry,
    tol: f32,
) DualRowParity {
    const top1_id_match = got_top1_id == ref_unified[0].id;
    var all_ok = true;
    var worst_id: u32 = ref_unified[0].id;
    var worst_u_diff: f32 = -1.0;
    var worst_kv_diff: ?f32 = null;
    var worst_ok = true;

    for (ref_unified, 0..) |u, k| {
        const u_diff = @abs(id_logits[k].logit - u.logit);
        var kv_diff: ?f32 = null;
        for (ref_kv) |kv| {
            if (kv.id == u.id) {
                kv_diff = @abs(id_logits[k].logit - kv.logit);
                break;
            }
        }
        const id_ok = (id_logits[k].id == u.id) and
            ((u_diff <= tol) or (if (kv_diff) |kd| kd <= tol else false));
        if (!id_ok) all_ok = false;

        const take = if (k == 0)
            true
        else if (!id_ok and worst_ok)
            true
        else if (id_ok == worst_ok)
            (u_diff > worst_u_diff)
        else
            false;

        if (take) {
            worst_id = u.id;
            worst_u_diff = u_diff;
            worst_kv_diff = kv_diff;
            worst_ok = id_ok;
        }
    }

    return .{
        .pass = top1_id_match and all_ok,
        .top1_id_match = top1_id_match,
        .worst_id = worst_id,
        .worst_u_diff = worst_u_diff,
        .worst_kv_diff = worst_kv_diff,
    };
}

pub const RowParity = struct {
    top1_id_match: bool,
    top1_diff: f32,
    overlap: u8,

    pub fn pass(self: RowParity, max_top1_diff: f32, min_overlap: u8) bool {
        return self.top1_id_match and self.top1_diff <= max_top1_diff and self.overlap >= min_overlap;
    }
};

// ponytail: single helper checks step-0 top-1 id match, logit diff, and top-5 set overlap.
pub fn compareTop5Row(got: [5]TopEntry, ref: [5]TopEntry) RowParity {
    var overlap: u8 = 0;
    for (ref) |r| {
        for (got) |g| {
            if (g.id == r.id) {
                overlap += 1;
                break;
            }
        }
    }
    return .{
        .top1_id_match = got[0].id == ref[0].id,
        .top1_diff = @abs(got[0].logit - ref[0].logit),
        .overlap = overlap,
    };
}

pub const Phase = enum(usize) {
    embed = 0,
    sc = 1,
    attn_proj = 2,
    attn_core = 3,
    ffn_dense = 4,
    router = 5,
    experts = 6,
    norms = 7,
    lm_head = 8,
    sampler = 9,
};
pub const NUM_PHASES: usize = 10;
pub var phase_cycles: [NUM_PHASES]u64 = [_]u64{0} ** NUM_PHASES;

inline fn addPhase(tsc: *u64, comptime p: Phase) void {
    const now = cpuid.CpuFeatures.rdtsc();
    phase_cycles[@intFromEnum(p)] +%= now -% tsc.*;
    tsc.* = now;
}

// ponytail: shared JSON writer formats dg_phase_ms and dg_phase_total_ms for both /health and kaos_dgemma_probe.
pub fn writePhaseMs(w: *std.Io.Writer) void {
    const hz = cpuid.CpuFeatures.tscHz();
    const tpms: f64 = @floatFromInt(if (hz > 0) @max(1, hz / 1000) else (1 << 20));
    var tot: u64 = 0;
    for (phase_cycles) |c| tot +|= c;
    w.print("\"dg_phase_ms\":{{\"embed\":{d:.2},\"sc\":{d:.2},\"attn_proj\":{d:.2},\"attn_core\":{d:.2},\"ffn_dense\":{d:.2},\"router\":{d:.2},\"experts\":{d:.2},\"norms\":{d:.2},\"lm_head\":{d:.2},\"sampler\":{d:.2}}},\"dg_phase_total_ms\":{d:.2}", .{
        @as(f64, @floatFromInt(phase_cycles[@intFromEnum(Phase.embed)])) / tpms,
        @as(f64, @floatFromInt(phase_cycles[@intFromEnum(Phase.sc)])) / tpms,
        @as(f64, @floatFromInt(phase_cycles[@intFromEnum(Phase.attn_proj)])) / tpms,
        @as(f64, @floatFromInt(phase_cycles[@intFromEnum(Phase.attn_core)])) / tpms,
        @as(f64, @floatFromInt(phase_cycles[@intFromEnum(Phase.ffn_dense)])) / tpms,
        @as(f64, @floatFromInt(phase_cycles[@intFromEnum(Phase.router)])) / tpms,
        @as(f64, @floatFromInt(phase_cycles[@intFromEnum(Phase.experts)])) / tpms,
        @as(f64, @floatFromInt(phase_cycles[@intFromEnum(Phase.norms)])) / tpms,
        @as(f64, @floatFromInt(phase_cycles[@intFromEnum(Phase.lm_head)])) / tpms,
        @as(f64, @floatFromInt(phase_cycles[@intFromEnum(Phase.sampler)])) / tpms,
        @as(f64, @floatFromInt(tot)) / tpms,
    }) catch {};
}

pub const LayerHookFn = *const fn (
    ctx: ?*anyopaque,
    il: usize,
    l_out: []const f32,
    moe_probs: []const f32,
) void;

/// Reads an integer (or boolean) metadata value at index `idx` if stored as a GGUF array,
/// or returns the scalar integer if stored as a single value.
// ponytail: reads array elements directly from g.blob without allocating a slice.
fn readIntAt(g: *const llm.Gguf, key: []const u8, idx: usize) ?i64 {
    const kv = g.kvs.get(key) orelse return null;
    return switch (kv) {
        .int => |v| v,
        .float => |f| @intFromFloat(f),
        .array => |a| {
            if (idx >= a.count) return null;
            return switch (a.elem_type) {
                0, 7 => @as(i64, g.blob[a.pos + idx]),
                1 => @as(i64, @as(i8, @bitCast(g.blob[a.pos + idx]))),
                2 => @as(i64, std.mem.readInt(u16, g.blob[a.pos + idx * 2 ..][0..2], .little)),
                3 => @as(i64, std.mem.readInt(i16, g.blob[a.pos + idx * 2 ..][0..2], .little)),
                4 => @as(i64, std.mem.readInt(u32, g.blob[a.pos + idx * 4 ..][0..4], .little)),
                5 => @as(i64, std.mem.readInt(i32, g.blob[a.pos + idx * 4 ..][0..4], .little)),
                10 => @as(i64, @bitCast(std.mem.readInt(u64, g.blob[a.pos + idx * 8 ..][0..8], .little))),
                11 => std.mem.readInt(i64, g.blob[a.pos + idx * 8 ..][0..8], .little),
                else => null,
            };
        },
        else => null,
    };
}

pub const Config = struct {
    n_layer: usize,
    n_embd: usize,
    n_head: usize,
    n_head_kv: [MAX_LAYERS]usize,
    is_swa: [MAX_LAYERS]bool,
    n_swa: usize,
    head_dim_full: usize,
    head_dim_swa: usize,
    n_rot_full: usize,
    n_rot_swa: usize,
    rope_base_full: f32,
    rope_base_swa: f32,
    rms_eps: f32,
    n_ff: usize,
    n_ff_exp: usize,
    n_expert: usize,
    n_expert_used: usize,
    n_vocab: usize,
    canvas_length: usize,
    final_logit_softcapping: f32,
    eb_max_steps: usize,
    eb_t_min: f32,
    eb_t_max: f32,
    eb_entropy_bound: f32,
    eb_stability_threshold: usize,
    eb_confidence_threshold: f32,

    pub fn fromGguf(g: *const llm.Gguf) !Config {
        const arch = g.getString("general.architecture") orelse return error.GgufMissingKey;
        if (!std.mem.eql(u8, arch, "diffusion-gemma")) return error.UnsupportedArchitecture;

        const n_layer: usize = @intCast(g.getInt("diffusion-gemma.block_count") orelse return error.GgufMissingKey);
        if (n_layer == 0 or n_layer > MAX_LAYERS) return error.TensorShapeMismatch;

        const n_embd: usize = @intCast(g.getInt("diffusion-gemma.embedding_length") orelse return error.GgufMissingKey);
        const n_head: usize = @intCast(readIntAt(g, "diffusion-gemma.attention.head_count", 0) orelse return error.GgufMissingKey);
        const head_dim_full: usize = @intCast(readIntAt(g, "diffusion-gemma.attention.key_length", 0) orelse 512);
        const head_dim_swa: usize = if (readIntAt(g, "diffusion-gemma.attention.key_length_swa", 0)) |v| @intCast(v) else head_dim_full;
        const n_rot_full: usize = @intCast(g.getInt("diffusion-gemma.rope.dimension_count") orelse @as(i64, @intCast(head_dim_full)));
        const n_rot_swa: usize = if (g.getInt("diffusion-gemma.rope.dimension_count_swa")) |v|
            @intCast(v)
        else
            @min(n_rot_full, head_dim_swa);

        var n_head_kv: [MAX_LAYERS]usize = [_]usize{0} ** MAX_LAYERS;
        var is_swa: [MAX_LAYERS]bool = [_]bool{false} ** MAX_LAYERS;
        for (0..n_layer) |il| {
            // Default 5:1 sliding-to-full pattern ((il % 6) != 5) if sliding_window_pattern is absent.
            const swa_val = readIntAt(g, "diffusion-gemma.attention.sliding_window_pattern", il);
            is_swa[il] = if (swa_val) |v| (v != 0) else ((il % 6) != 5);
            const kv_val = readIntAt(g, "diffusion-gemma.attention.head_count_kv", il) orelse
                readIntAt(g, "diffusion-gemma.attention.head_count_kv", 0) orelse
                return error.GgufMissingKey;
            n_head_kv[il] = @intCast(kv_val);
        }

        const tok_embd = try g.tensor("token_embd.weight");

        return .{
            .n_layer = n_layer,
            .n_embd = n_embd,
            .n_head = n_head,
            .n_head_kv = n_head_kv,
            .is_swa = is_swa,
            .n_swa = @intCast(g.getInt("diffusion-gemma.attention.sliding_window") orelse 1024),
            .head_dim_full = head_dim_full,
            .head_dim_swa = head_dim_swa,
            .n_rot_full = n_rot_full,
            .n_rot_swa = n_rot_swa,
            .rope_base_full = @floatCast(g.getFloat("diffusion-gemma.rope.freq_base") orelse 1_000_000.0),
            .rope_base_swa = @floatCast(g.getFloat("diffusion-gemma.rope.freq_base_swa") orelse 10_000.0),
            .rms_eps = @floatCast(g.getFloat("diffusion-gemma.attention.layer_norm_rms_epsilon") orelse 1e-6),
            .n_ff = @intCast(readIntAt(g, "diffusion-gemma.feed_forward_length", 0) orelse return error.GgufMissingKey),
            .n_ff_exp = @intCast(readIntAt(g, "diffusion-gemma.expert_feed_forward_length", 0) orelse return error.GgufMissingKey),
            .n_expert = @intCast(g.getInt("diffusion-gemma.expert_count") orelse 128),
            .n_expert_used = @intCast(readIntAt(g, "diffusion-gemma.expert_used_count", 0) orelse 8),
            .n_vocab = tok_embd.ne1,
            .canvas_length = @intCast(g.getInt("diffusion.canvas_length") orelse 256),
            .final_logit_softcapping = @floatCast(g.getFloat("diffusion-gemma.final_logit_softcapping") orelse 30.0),
            .eb_max_steps = @intCast(g.getInt("diffusion.eb_max_steps") orelse 48),
            .eb_t_min = @floatCast(g.getFloat("diffusion.eb_t_min") orelse 0.4),
            .eb_t_max = @floatCast(g.getFloat("diffusion.eb_t_max") orelse 0.8),
            .eb_entropy_bound = @floatCast(g.getFloat("diffusion.eb_entropy_bound") orelse 0.1),
            .eb_stability_threshold = @intCast(g.getInt("diffusion.eb_stability_threshold") orelse 1),
            .eb_confidence_threshold = @floatCast(g.getFloat("diffusion.eb_confidence_threshold") orelse 0.005),
        };
    }
};

pub const LayerWeights = struct {
    attn_norm: llm.Tensor,
    wq: llm.Tensor,
    wk: llm.Tensor,
    wv: ?llm.Tensor, // null on global attention layers (V reuses raw K before K-norm and RoPE)
    wo: llm.Tensor,
    attn_q_norm: llm.Tensor,
    attn_k_norm: llm.Tensor,
    attn_post_norm: llm.Tensor,

    out_scale: llm.Tensor,
    enc_out_scale: llm.Tensor,

    ffn_norm: llm.Tensor,
    ffn_gate: llm.Tensor,
    ffn_up: llm.Tensor,
    ffn_down: llm.Tensor,
    ffn_post_norm_1: llm.Tensor,

    ffn_pre_norm_2: llm.Tensor,
    ffn_gate_inp: llm.Tensor,
    ffn_gate_inp_s: llm.Tensor,
    ffn_gate_up_exps: llm.Tensor,
    ffn_down_exps: llm.Tensor,
    ffn_down_exps_s: llm.Tensor,
    ffn_post_norm_2: llm.Tensor,

    ffn_post_norm: llm.Tensor,
};

pub const Model = struct {
    cfg: Config,
    name: []const u8 = "diffusion-gemma",
    tok_embd: llm.Tensor,
    output_norm: llm.Tensor,
    output: llm.Tensor,
    rope_freqs: ?llm.Tensor,
    sc_pre_norm: ?llm.Tensor,
    sc_gate: ?llm.Tensor,
    sc_up: ?llm.Tensor,
    sc_down: ?llm.Tensor,
    layers: []LayerWeights,

    pub fn fromGguf(alloc: std.mem.Allocator, g: *const llm.Gguf) !Model {
        const cfg = try Config.fromGguf(g);
        const name = g.getString("general.name") orelse "diffusion-gemma";
        const tok_embd = try g.tensor("token_embd.weight");
        const output_norm = try g.tensor("output_norm.weight");
        const output = (try g.tensorOpt("output.weight")) orelse tok_embd;
        const rope_freqs = try g.tensorOpt("rope_freqs.weight");
        const sc_pre_norm = try g.tensorOpt("self_cond_pre_norm.weight");
        const sc_gate = try g.tensorOpt("self_cond_gate.weight");
        const sc_up = try g.tensorOpt("self_cond_up.weight");
        const sc_down = try g.tensorOpt("self_cond_down.weight");

        const layers = try alloc.alloc(LayerWeights, cfg.n_layer);
        var buf: [96]u8 = undefined;
        const bname = struct {
            fn f(b: []u8, il: usize, suffix: []const u8) []const u8 {
                return std.fmt.bufPrint(b, "blk.{d}.{s}", .{ il, suffix }) catch unreachable;
            }
        }.f;

        for (layers, 0..) |*l, il| {
            l.* = .{
                .attn_norm = try g.tensor(bname(&buf, il, "attn_norm.weight")),
                .wq = try g.tensor(bname(&buf, il, "attn_q.weight")),
                .wk = try g.tensor(bname(&buf, il, "attn_k.weight")),
                .wv = try g.tensorOpt(bname(&buf, il, "attn_v.weight")),
                .wo = try g.tensor(bname(&buf, il, "attn_output.weight")),
                .attn_q_norm = try g.tensor(bname(&buf, il, "attn_q_norm.weight")),
                .attn_k_norm = try g.tensor(bname(&buf, il, "attn_k_norm.weight")),
                .attn_post_norm = try g.tensor(bname(&buf, il, "post_attention_norm.weight")),
                .out_scale = try g.tensor(bname(&buf, il, "layer_output_scale.weight")),
                .enc_out_scale = try g.tensor(bname(&buf, il, "enc_layer_output_scale.weight")),
                .ffn_norm = try g.tensor(bname(&buf, il, "ffn_norm.weight")),
                .ffn_gate = try g.tensor(bname(&buf, il, "ffn_gate.weight")),
                .ffn_up = try g.tensor(bname(&buf, il, "ffn_up.weight")),
                .ffn_down = try g.tensor(bname(&buf, il, "ffn_down.weight")),
                .ffn_post_norm_1 = try g.tensor(bname(&buf, il, "post_ffw_norm_1.weight")),
                .ffn_pre_norm_2 = try g.tensor(bname(&buf, il, "pre_ffw_norm_2.weight")),
                .ffn_gate_inp = try g.tensor(bname(&buf, il, "ffn_gate_inp.weight")),
                .ffn_gate_inp_s = try g.tensor(bname(&buf, il, "ffn_gate_inp.scale")),
                .ffn_gate_up_exps = try g.tensor(bname(&buf, il, "ffn_gate_up_exps.weight")),
                .ffn_down_exps = try g.tensor(bname(&buf, il, "ffn_down_exps.weight")),
                .ffn_down_exps_s = try g.tensor(bname(&buf, il, "ffn_down_exps.scale")),
                .ffn_post_norm_2 = try g.tensor(bname(&buf, il, "post_ffw_norm_2.weight")),
                .ffn_post_norm = try g.tensor(bname(&buf, il, "post_ffw_norm.weight")),
            };
        }

        return .{
            .cfg = cfg,
            .name = name,
            .tok_embd = tok_embd,
            .output_norm = output_norm,
            .output = output,
            .rope_freqs = rope_freqs,
            .sc_pre_norm = sc_pre_norm,
            .sc_gate = sc_gate,
            .sc_up = sc_up,
            .sc_down = sc_down,
            .layers = layers,
        };
    }
};

fn rpEligible(m: *const Model, t: llm.Tensor) bool {
    return t.typ == .q8_0 and t.ne1 % 16 == 0 and t.ne0 % 32 == 0 and t.data.ptr != m.tok_embd.data.ptr;
}

pub fn isRepackEligibleDesc(d: llm.TensorDesc) bool {
    const n_rows = d.ne[1] * d.ne[2] * d.ne[3];
    return d.typ == .q8_0 and (d.ne[0] % 32 == 0) and (n_rows % 16 == 0) and !std.mem.eql(u8, d.name, "token_embd.weight") and !std.mem.endsWith(u8, d.name, "_exps.weight"); // MoE expert weights stay raw Q8_0: they are memory-bandwidth-bound and the repacked layout is 17.6% larger.
}

pub fn coveringSectors(byte_off: usize, byte_len: usize) struct { start_sec: u64, head_off: usize, n_sec: usize, cov_bytes: usize } {
    const start_sec: u64 = byte_off / 512;
    const head_off: usize = byte_off % 512;
    const cov_bytes: usize = std.mem.alignForward(usize, head_off + byte_len, 512);
    return .{
        .start_sec = start_sec,
        .head_off = head_off,
        .n_sec = cov_bytes / 512,
        .cov_bytes = cov_bytes,
    };
}

const rp_layer_fields = .{ "wq", "wk", "wo", "ffn_gate", "ffn_up", "ffn_down", "ffn_gate_up_exps", "ffn_down_exps" };
const rp_sc_fields = .{ "sc_gate", "sc_up", "sc_down" };

pub fn repackQ8Bytes(m: *const Model) usize {
    var n: usize = if (rpEligible(m, m.output)) llm.rpBytes(m.output) else 0;
    inline for (rp_sc_fields) |f| {
        if (@field(m, f)) |t| if (rpEligible(m, t)) {
            n += llm.rpBytes(t);
        };
    }
    for (m.layers) |l| {
        if (l.wv) |wv| if (rpEligible(m, wv)) {
            n += llm.rpBytes(wv);
        };
        inline for (rp_layer_fields) |f| {
            if (rpEligible(m, @field(l, f))) n += llm.rpBytes(@field(l, f));
        }
    }
    return n;
}

pub fn repackQ8Remaining(m: *const Model) usize {
    var n: usize = if (rpEligible(m, m.output)) 1 else 0;
    inline for (rp_sc_fields) |f| {
        if (@field(m, f)) |t| if (rpEligible(m, t)) {
            n += 1;
        };
    }
    for (m.layers) |l| {
        if (l.wv) |wv| if (rpEligible(m, wv)) {
            n += 1;
        };
        inline for (rp_layer_fields) |f| {
            if (rpEligible(m, @field(l, f))) n += 1;
        }
    }
    return n;
}

/// Repack every eligible Q8_0 matmul weight of `m` to `.q8_0_rp` using `llm.repackTensorQ8`.
/// When `on_src_repacked` is provided (e.g. on UEFI for a 26.9 GB blob), it is invoked immediately
/// after each tensor is repacked so the source tensor's interior 4 KB pages can be returned to
/// firmware before allocating the next tensor's repack buffer.
pub fn repackQ8(
    m: *Model,
    alloc_fn: *const fn (usize) ?[]u8,
    bufs: [][]u8,
    srcs: [][]const u8,
    on_src_repacked: ?*const fn ([]const u8) void,
) usize {
    var count: usize = 0;
    const helper = struct {
        fn one(
            model: *Model,
            t: *llm.Tensor,
            af: *const fn (usize) ?[]u8,
            bs: [][]u8,
            ss: [][]const u8,
            cb: ?*const fn ([]const u8) void,
            cnt: *usize,
        ) bool {
            if (!rpEligible(model, t.*)) return true;
            if (cnt.* >= bs.len) return false;
            const buf = af(llm.rpBytes(t.*)) orelse return false;
            const src = t.data;
            bs[cnt.*] = buf;
            ss[cnt.*] = src;
            t.* = llm.repackTensorQ8(t.*, buf);
            cnt.* += 1;
            if (cb) |f| f(src);
            return true;
        }
    };

    if (!helper.one(m, &m.output, alloc_fn, bufs, srcs, on_src_repacked, &count)) return count;
    inline for (rp_sc_fields) |f| {
        if (@field(m, f)) |*t| {
            if (!helper.one(m, t, alloc_fn, bufs, srcs, on_src_repacked, &count)) return count;
        }
    }
    for (m.layers) |*l| {
        if (l.wv) |*wv| {
            if (!helper.one(m, wv, alloc_fn, bufs, srcs, on_src_repacked, &count)) return count;
        }
        inline for (rp_layer_fields) |f| {
            if (!helper.one(m, &@field(l, f), alloc_fn, bufs, srcs, on_src_repacked, &count)) return count;
        }
    }
    return count;
}

/// Host thread pool wired to `llm.pool` so `matvecSeq`, `matvec`, and per-token jobs saturate all CPU cores.
/// On bare-metal UEFI, the kernel AP pool (`llm.pool`) is used directly instead.
pub const HostPool = if (builtin.os.tag == .uefi) struct {} else struct {
    threads: []std.Thread,
    current_job: ?*llm.MatvecJob = null,
    generation: std.atomic.Value(u32) = .init(0),
    active_workers: std.atomic.Value(u32) = .init(0),
    stop: std.atomic.Value(bool) = .init(false),

    pub fn init(alloc: std.mem.Allocator) !*HostPool {
        const cpu_count = std.Thread.getCpuCount() catch 8;
        const n_workers: usize = if (cpu_count > 1) @min(cpu_count - 1, 31) else 0;
        const self = try alloc.create(HostPool);
        self.* = .{
            .threads = try alloc.alloc(std.Thread, n_workers),
        };
        for (self.threads) |*t| {
            t.* = try std.Thread.spawn(.{}, workerLoop, .{self});
        }
        llm.pool = .{
            .ctx = self,
            .run = runJob,
        };
        return self;
    }

    pub fn deinit(self: *HostPool, alloc: std.mem.Allocator) void {
        llm.pool = null;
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

fn runPerToken(n: usize, ctx: ?*anyopaque, work: *const fn (?*anyopaque, usize) void) void {
    if (llm.pool) |p| {
        var pt = llm.PTokenCtx{ .ctx = ctx, .work = work, .n = n };
        var job = llm.MatvecJob{
            .out = &[_]f32{},
            .w = .{ .typ = .f32, .ne0 = 0, .ne1 = 0, .data = &[_]u8{} },
            .x = &[_]f32{},
            .ptoken = &pt,
        };
        p.run(p.ctx, &job);
    } else {
        for (0..n) |t| work(ctx, t);
    }
}

// ponytail: chunks sequences > llm.SEQ_CHUNK (64) into standard llm.matvecSeq calls.
fn matvecBatch(out: []f32, w: llm.Tensor, x: []const f32, n_tokens: usize) void {
    var t0: usize = 0;
    while (t0 < n_tokens) {
        const chunk = @min(llm.SEQ_CHUNK, n_tokens - t0);
        llm.matvecSeq(
            out[t0 * w.ne1 ..][0 .. chunk * w.ne1],
            w,
            x[t0 * w.ne0 ..][0 .. chunk * w.ne0],
            chunk,
        );
        t0 += chunk;
    }
}

// ponytail: quantizes each SEQ_CHUNK slice of shared input x once for paired gate+up projections.
fn matvecBatchPair(out0: []f32, w0: llm.Tensor, out1: []f32, w1: llm.Tensor, x: []const f32, n_tokens: usize) void {
    const in = w0.ne0;
    var t0: usize = 0;
    while (t0 < n_tokens) {
        const chunk = @min(llm.SEQ_CHUNK, n_tokens - t0);
        const xc = x[t0 * in ..][0 .. chunk * in];
        const o0 = out0[t0 * w0.ne1 ..][0 .. chunk * w0.ne1];
        const o1 = out1[t0 * w1.ne1 ..][0 .. chunk * w1.ne1];
        if (chunk > 1 and w0.ne0 == w1.ne0 and in <= llm.MAX_ACT and (in % 32 == 0) and w0.typ == w1.typ and (w0.typ == .q8_0_rp or w0.typ == .q8_0)) {
            const q = llm.quantizeSeqQ8(xc, chunk, in);
            if (w0.typ == .q8_0_rp) {
                llm.matvecQ8Rp(o0, w0, q, chunk);
                llm.matvecQ8Rp(o1, w1, q, chunk);
            } else {
                llm.matvecPreQuantQ8Seq(o0, w0, xc, q.xq, q.xs, chunk);
                llm.matvecPreQuantQ8Seq(o1, w1, xc, q.xq, q.xs, chunk);
            }
        } else {
            llm.matvecSeq(o0, w0, xc, chunk);
            llm.matvecSeq(o1, w1, xc, chunk);
        }
        t0 += chunk;
    }
}

const FfnGeluMulCtx = struct {
    gate: []f32,
    up: []const f32,
    n_ff: usize,
};

fn ffnGeluMulTokenWork(raw_ctx: ?*anyopaque, t: usize) void {
    const ctx: *const FfnGeluMulCtx = @ptrCast(@alignCast(raw_ctx.?));
    const n_ff = ctx.n_ff;
    const g_row = ctx.gate[t * n_ff ..][0..n_ff];
    const u_row = ctx.up[t * n_ff ..][0..n_ff];
    for (g_row, u_row) |*g_val, u_val| {
        g_val.* = fastGelu(g_val.*) * u_val;
    }
}

// ponytail: single-pass V16 RMSNorm (reads F32 weights directly without dequantRow; safe for out == x).
inline fn rmsInv(x: []const f32, eps: f32) f32 {
    var acc: @Vector(16, f32) = @splat(0);
    var i: usize = 0;
    while (i + 16 <= x.len) : (i += 16) {
        const v: @Vector(16, f32) = x[i..][0..16].*;
        acc += v * v;
    }
    var ss = @reduce(.Add, acc);
    while (i < x.len) : (i += 1) ss += x[i] * x[i];
    return 1.0 / @sqrt(ss / @as(f32, @floatFromInt(x.len)) + eps);
}

inline fn rmsNormWithInv(out: []f32, x: []const f32, w: llm.Tensor, inv: f32) void {
    if (w.typ == .f32) {
        const inv_v: @Vector(16, f32) = @splat(inv);
        var i: usize = 0;
        while (i + 16 <= x.len) : (i += 16) {
            const xv: @Vector(16, f32) = x[i..][0..16].*;
            const wv: @Vector(16, f32) = @as(*align(1) const @Vector(16, f32), @ptrCast(w.data.ptr + i * 4)).*;
            out[i..][0..16].* = wv * xv * inv_v;
        }
        while (i < x.len) : (i += 1) {
            const w_val: f32 = @bitCast(std.mem.readInt(u32, w.data[i * 4 ..][0..4], .little));
            out[i] = w_val * x[i] * inv;
        }
    } else {
        for (out, x, 0..) |*o, xv, i| {
            o.* = w.readFloat(i) * xv * inv;
        }
    }
}

inline fn rmsNormFast(out: []f32, x: []const f32, w: llm.Tensor, eps: f32) void {
    rmsNormWithInv(out, x, w, rmsInv(x, eps));
}

// ponytail: unweighted ggml_rms_norm (llm.rmsNorm multiplies by a weight tensor).
fn rmsNormNoWeight(out: []f32, x: []const f32, eps: f32) void {
    var ss: f32 = 0.0;
    for (x) |v| ss += v * v;
    const inv = 1.0 / @sqrt(ss / @as(f32, @floatFromInt(x.len)) + eps);
    const inv_v: @Vector(16, f32) = @splat(inv);
    var i: usize = 0;
    while (i + 16 <= x.len) : (i += 16) {
        const xv: @Vector(16, f32) = x[i..][0..16].*;
        out[i..][0..16].* = xv * inv_v;
    }
    while (i < x.len) : (i += 1) out[i] = x[i] * inv;
}

// ponytail: proportional RoPE on global layers divides per-pair frequency by rope_freqs.weight;
// SWA layers have no frequency factors and delegate directly to llm.ropePartial.
fn ropeWithFactors(v: []f32, n_heads: usize, hd: usize, rot_dim: usize, pos: usize, base: f32, freqs: ?llm.Tensor) void {
    const f = freqs orelse {
        llm.ropePartial(v, n_heads, hd, rot_dim, pos, base, true);
        return;
    };
    const half = rot_dim / 2;
    if (half == 0 or n_heads == 0) return;
    const ln_base = @log(base);
    var cs_buf: [256]f32 = undefined;
    var sn_buf: [256]f32 = undefined;
    const limit = @min(half, cs_buf.len);
    for (0..limit) |i| {
        const freq = @exp(-ln_base * @as(f32, @floatFromInt(2 * i)) / @as(f32, @floatFromInt(rot_dim)));
        const fw: f32 = if (f.typ == .f32)
            @bitCast(std.mem.readInt(u32, f.data[i * 4 ..][0..4], .little))
        else
            f.readFloat(i);
        const theta = (@as(f32, @floatFromInt(pos)) * freq) / fw;
        cs_buf[i] = @cos(theta);
        sn_buf[i] = @sin(theta);
    }
    for (0..n_heads) |h| {
        const x = v[h * hd ..][0..hd];
        for (0..limit) |i| {
            const a = x[i];
            const b = x[i + half];
            x[i] = a * cs_buf[i] - b * sn_buf[i];
            x[i + half] = a * sn_buf[i] + b * cs_buf[i];
        }
    }
}

const QkvPrepCtx = struct {
    m: *const Model,
    l: *const LayerWeights,
    il: usize,
    q_buf: []f32,
    k_buf: []f32,
    v_buf: []f32,
};

fn qkvPrepTokenWork(raw_ctx: ?*anyopaque, t: usize) void {
    const ctx: *const QkvPrepCtx = @ptrCast(@alignCast(raw_ctx.?));
    const cfg = &ctx.m.cfg;
    const l = ctx.l;
    const is_swa = cfg.is_swa[ctx.il];
    const hd = if (is_swa) cfg.head_dim_swa else cfg.head_dim_full;
    const n_rot = if (is_swa) cfg.n_rot_swa else cfg.n_rot_full;
    const n_head = cfg.n_head;
    const n_head_kv = cfg.n_head_kv[ctx.il];
    const q_dim = n_head * hd;
    const kv_dim = n_head_kv * hd;

    const qt = ctx.q_buf[t * q_dim ..][0..q_dim];
    const kt = ctx.k_buf[t * kv_dim ..][0..kv_dim];
    const vt = ctx.v_buf[t * kv_dim ..][0..kv_dim];

    for (0..n_head) |h| {
        const qh = qt[h * hd ..][0..hd];
        rmsNormFast(qh, qh, l.attn_q_norm, cfg.rms_eps);
    }
    for (0..n_head_kv) |h| {
        const kh = kt[h * hd ..][0..hd];
        rmsNormFast(kh, kh, l.attn_k_norm, cfg.rms_eps);

        const vh = vt[h * hd ..][0..hd];
        rmsNormNoWeight(vh, vh, cfg.rms_eps);
    }

    const rope_base = if (is_swa) cfg.rope_base_swa else cfg.rope_base_full;
    const rope_freqs = if (is_swa) null else ctx.m.rope_freqs;
    ropeWithFactors(qt, n_head, hd, n_rot, t, rope_base, rope_freqs);
    ropeWithFactors(kt, n_head_kv, hd, n_rot, t, rope_base, rope_freqs);
}

const RmsNormBatchCtx = struct {
    out: []f32,
    x: []const f32,
    w: llm.Tensor,
    n_embd: usize,
    eps: f32,
};

fn rmsNormBatchTokenWork(raw_ctx: ?*anyopaque, t: usize) void {
    const ctx: *const RmsNormBatchCtx = @ptrCast(@alignCast(raw_ctx.?));
    const d = ctx.n_embd;
    rmsNormFast(ctx.out[t * d ..][0..d], ctx.x[t * d ..][0..d], ctx.w, ctx.eps);
}

const PostAttnNormsCtx = struct {
    cur: []const f32,
    inpL: []const f32,
    attn_out: []f32,
    normed: []f32,
    moe_in_all: []f32,
    router_in_all: []f32,
    attn_post_norm: llm.Tensor,
    ffn_norm: llm.Tensor,
    ffn_pre_norm_2: llm.Tensor,
    ffn_gate_inp_s: llm.Tensor,
    n_embd: usize,
    eps: f32,
    inv_sqrt_embd: f32,
};

// ponytail: fuses attn_post_norm + residual + ffn_norm + ffn_pre_norm_2 + router_in_all in one L1 pass per token.
fn postAttnNormsTokenWork(raw_ctx: ?*anyopaque, t: usize) void {
    const ctx: *const PostAttnNormsCtx = @ptrCast(@alignCast(raw_ctx.?));
    const d = ctx.n_embd;
    const c_row = ctx.cur[t * d ..][0..d];
    const inp_row = ctx.inpL[t * d ..][0..d];
    const ao_row = ctx.attn_out[t * d ..][0..d];
    const norm_row = ctx.normed[t * d ..][0..d];
    const mi_row = ctx.moe_in_all[t * d ..][0..d];
    const ri_row = ctx.router_in_all[t * d ..][0..d];

    rmsNormFast(ao_row, c_row, ctx.attn_post_norm, ctx.eps);
    var i: usize = 0;
    while (i + 16 <= d) : (i += 16) {
        const av: @Vector(16, f32) = ao_row[i..][0..16].*;
        const iv: @Vector(16, f32) = inp_row[i..][0..16].*;
        ao_row[i..][0..16].* = av + iv;
    }
    while (i < d) : (i += 1) ao_row[i] += inp_row[i];

    const inv = rmsInv(ao_row, ctx.eps);
    rmsNormWithInv(norm_row, ao_row, ctx.ffn_norm, inv);
    rmsNormWithInv(mi_row, ao_row, ctx.ffn_pre_norm_2, inv);
    rmsNormNoWeight(ri_row, ao_row, ctx.eps);

    if (ctx.ffn_gate_inp_s.typ == .f32) {
        const inv_sqrt_v: @Vector(16, f32) = @splat(ctx.inv_sqrt_embd);
        i = 0;
        while (i + 16 <= d) : (i += 16) {
            const rv: @Vector(16, f32) = ri_row[i..][0..16].*;
            const sv: @Vector(16, f32) = @as(*align(1) const @Vector(16, f32), @ptrCast(ctx.ffn_gate_inp_s.data.ptr + i * 4)).*;
            ri_row[i..][0..16].* = rv * inv_sqrt_v * sv;
        }
        while (i < d) : (i += 1) {
            const s_val: f32 = @bitCast(std.mem.readInt(u32, ctx.ffn_gate_inp_s.data[i * 4 ..][0..4], .little));
            ri_row[i] = ri_row[i] * ctx.inv_sqrt_embd * s_val;
        }
    } else {
        for (ri_row, 0..) |*r, j| {
            r.* = r.* * ctx.inv_sqrt_embd * ctx.ffn_gate_inp_s.readFloat(j);
        }
    }
}

const MoeCombineNormCtx = struct {
    moe_acc_all: []f32,
    cur_moe: []f32,
    cur_mlp: []const f32,
    attn_out: []const f32,
    inpL: []f32,
    moe_exp_down: []const f32,
    moe_chosen_idx: []const u32,
    moe_chosen_scale: []const f32,
    ffn_post_norm_2: llm.Tensor,
    ffn_post_norm: llm.Tensor,
    n_embd: usize,
    n_expert_used: usize,
    P: usize,
    eps: f32,
    enc_scale: f32,
    dec_scale: f32,
};

// ponytail: fuses 8-expert weighted sum, ffn_post_norm_2, MLP+MoE combine, ffn_post_norm, and residual scale on the pool.
fn moeCombineNormTokenWork(raw_ctx: ?*anyopaque, t: usize) void {
    const ctx: *const MoeCombineNormCtx = @ptrCast(@alignCast(raw_ctx.?));
    const d = ctx.n_embd;
    const acc = ctx.moe_acc_all[t * d ..][0..d];
    @memset(acc, 0.0);
    const base = t * ctx.n_expert_used;
    for (0..ctx.n_expert_used) |k| {
        const dst: usize = ctx.moe_chosen_idx[base + k];
        const scale = ctx.moe_chosen_scale[base + k];
        const scale_v: @Vector(16, f32) = @splat(scale);
        const dv = ctx.moe_exp_down[dst * d ..][0..d];
        var i: usize = 0;
        while (i + 16 <= d) : (i += 16) {
            const av: @Vector(16, f32) = acc[i..][0..16].*;
            const d_vec: @Vector(16, f32) = dv[i..][0..16].*;
            acc[i..][0..16].* = av + scale_v * d_vec;
        }
        while (i < d) : (i += 1) acc[i] += scale * dv[i];
    }
    const moe_row = ctx.cur_moe[t * d ..][0..d];
    rmsNormFast(moe_row, acc, ctx.ffn_post_norm_2, ctx.eps);

    const mlp_row = ctx.cur_mlp[t * d ..][0..d];
    var i: usize = 0;
    while (i + 16 <= d) : (i += 16) {
        const mv1: @Vector(16, f32) = mlp_row[i..][0..16].*;
        const mv2: @Vector(16, f32) = moe_row[i..][0..16].*;
        acc[i..][0..16].* = mv1 + mv2;
    }
    while (i < d) : (i += 1) acc[i] = mlp_row[i] + moe_row[i];

    rmsNormFast(acc, acc, ctx.ffn_post_norm, ctx.eps);

    const scale = if (t < ctx.P) ctx.enc_scale else ctx.dec_scale;
    const scale_v: @Vector(16, f32) = @splat(scale);
    const out_row = ctx.inpL[t * d ..][0..d];
    const ao_row = ctx.attn_out[t * d ..][0..d];
    i = 0;
    while (i + 16 <= d) : (i += 16) {
        const av: @Vector(16, f32) = acc[i..][0..16].*;
        const aov: @Vector(16, f32) = ao_row[i..][0..16].*;
        out_row[i..][0..16].* = (av + aov) * scale_v;
    }
    while (i < d) : (i += 1) out_row[i] = (acc[i] + ao_row[i]) * scale;
}

const ATTN_Q_BLK: usize = 4;

const AttnScoreCtx = struct {
    m: *const Model,
    il: usize,
    P: usize,
    N: usize,
    n_q_blks: usize,
    q_buf: []const f32,
    k_buf: []const f32,
    v_buf: []const f32,
    attn_out_heads: []f32,
};

// ponytail: head-major (head, query_block) tasks keep KV head kvh hot in L2 with 4-key unrolled Q.K and V16 V accumulation.
fn attnScoreBlockWork(raw_ctx: ?*anyopaque, task: usize) void {
    const ctx: *const AttnScoreCtx = @ptrCast(@alignCast(raw_ctx.?));
    const cfg = &ctx.m.cfg;
    const is_swa = cfg.is_swa[ctx.il];
    const hd = if (is_swa) cfg.head_dim_swa else cfg.head_dim_full;
    const n_head = cfg.n_head;
    const n_head_kv = cfg.n_head_kv[ctx.il];
    const q_dim = n_head * hd;
    const kv_dim = n_head_kv * hd;
    const group = n_head / n_head_kv;

    const h = task / ctx.n_q_blks;
    const qb = task % ctx.n_q_blks;
    const q0 = qb * ATTN_Q_BLK;
    const q1 = @min(ctx.N, q0 + ATTN_Q_BLK);
    const kvh = h / group;
    const kv_off = kvh * hd;

    var scores_buf: [2048]f32 = undefined;
    for (q0..q1) |q| {
        // ponytail: unified prefix-LM + SWA mask reduces to one contiguous key interval [k_start..k_end) per query.
        const k_start: usize = if (q < ctx.P)
            (if (is_swa and q >= cfg.n_swa) q + 1 - cfg.n_swa else 0)
        else
            (if (is_swa and ctx.P >= cfg.n_swa) ctx.P + 1 - cfg.n_swa else 0);
        const k_end: usize = if (q < ctx.P) q + 1 else ctx.N;
        const n_keys = k_end - k_start;
        const scores = scores_buf[0..n_keys];

        const qh = ctx.q_buf[q * q_dim + h * hd ..][0..hd];
        const out_h = ctx.attn_out_heads[q * q_dim + h * hd ..][0..hd];

        var mx: f32 = -3.4e38;
        var idx: usize = 0;
        while (idx + 4 <= n_keys) : (idx += 4) {
            const k0 = k_start + idx;
            const kh0 = ctx.k_buf[(k0 + 0) * kv_dim + kv_off ..][0..hd];
            const kh1 = ctx.k_buf[(k0 + 1) * kv_dim + kv_off ..][0..hd];
            const kh2 = ctx.k_buf[(k0 + 2) * kv_dim + kv_off ..][0..hd];
            const kh3 = ctx.k_buf[(k0 + 3) * kv_dim + kv_off ..][0..hd];
            var s0: f32 = 0.0;
            var s1: f32 = 0.0;
            var s2: f32 = 0.0;
            var s3: f32 = 0.0;
            for (0..hd) |e| {
                const qv = qh[e];
                s0 += qv * kh0[e];
                s1 += qv * kh1[e];
                s2 += qv * kh2[e];
                s3 += qv * kh3[e];
            }
            scores[idx + 0] = s0;
            scores[idx + 1] = s1;
            scores[idx + 2] = s2;
            scores[idx + 3] = s3;
            if (s0 > mx) mx = s0;
            if (s1 > mx) mx = s1;
            if (s2 > mx) mx = s2;
            if (s3 > mx) mx = s3;
        }
        while (idx < n_keys) : (idx += 1) {
            const k = k_start + idx;
            const kh = ctx.k_buf[k * kv_dim + kv_off ..][0..hd];
            var s: f32 = 0.0;
            for (0..hd) |e| s += qh[e] * kh[e];
            scores[idx] = s;
            if (s > mx) mx = s;
        }

        var sum: f32 = 0.0;
        for (scores) |*sv| {
            sv.* = @exp(sv.* - mx);
            sum += sv.*;
        }
        const inv_sum: f32 = if (sum > 1e-12) 1.0 / sum else 0.0;

        @memset(out_h, 0);
        for (k_start..k_end, 0..) |k, k_idx| {
            const vh = ctx.v_buf[k * kv_dim + kv_off ..][0..hd];
            const a = scores[k_idx] * inv_sum;
            const av: @Vector(16, f32) = @splat(a);
            var e: usize = 0;
            while (e + 16 <= hd) : (e += 16) {
                const ov: @Vector(16, f32) = out_h[e..][0..16].*;
                const vv: @Vector(16, f32) = vh[e..][0..16].*;
                out_h[e..][0..16].* = ov + av * vv;
            }
            while (e < hd) : (e += 1) out_h[e] += a * vh[e];
        }
    }
}

const ScSoftEmbedCtx = struct {
    m: *const Model,
    sc_pre_norm: llm.Tensor,
    sc_logits: []const f32,
    sc_temp_inv: f32,
    soft_buf: []f32,
    normed_buf: []f32,
};

fn scSoftEmbedTokenWork(raw_ctx: ?*anyopaque, c_idx: usize) void {
    const ctx: *const ScSoftEmbedCtx = @ptrCast(@alignCast(raw_ctx.?));
    const cfg = &ctx.m.cfg;
    const n_vocab = cfg.n_vocab;
    const n_embd = cfg.n_embd;
    const sc_row = ctx.sc_logits[c_idx * n_vocab ..][0..n_vocab];

    var max_z: f32 = -std.math.inf(f32);
    for (sc_row) |v| {
        const z = v * ctx.sc_temp_inv;
        if (z > max_z) max_z = z;
    }
    // Accumulate Z in f64 so <pad> (vid=0, exp(0)=1.0) does not swamp 262,143 tail terms in f32.
    var Z: f64 = 0.0;
    for (sc_row) |v| {
        Z += @as(f64, @exp(v * ctx.sc_temp_inv - max_z));
    }
    const inv_Z: f64 = 1.0 / Z;

    const soft_row = ctx.soft_buf[c_idx * n_embd ..][0..n_embd];
    @memset(soft_row, 0.0);
    var tmp_emb: [2816]f32 = undefined;

    // ponytail: skip vocab entries with negligible softmax probability (< 1e-8) and renormalize by kept mass.
    var kept_p: f64 = 0.0;
    for (sc_row, 0..) |v, vid| {
        const p64 = @as(f64, @exp(v * ctx.sc_temp_inv - max_z)) * inv_Z;
        if (p64 <= 1e-8) continue;
        kept_p += p64;
        const p: f32 = @floatCast(p64);
        llm.dequantRow(ctx.m.tok_embd, vid, tmp_emb[0..n_embd]);
        for (soft_row, tmp_emb[0..n_embd]) |*s, te| s.* += p * te;
    }

    const renorm: f32 = if (kept_p > 0.0) @floatCast(1.0 / kept_p) else 1.0;
    const embd_scale: f32 = @sqrt(@as(f32, @floatFromInt(n_embd))) * renorm;
    for (soft_row) |*s| s.* *= embd_scale;
    rmsNormFast(ctx.normed_buf[c_idx * n_embd ..][0..n_embd], soft_row, ctx.sc_pre_norm, cfg.rms_eps);
}

const SoftcapCtx = struct {
    logits: []f32,
    n_vocab: usize,
    cap: f32,
    inv_cap: f32,
};

fn softcapTokenWork(raw_ctx: ?*anyopaque, r: usize) void {
    const ctx: *const SoftcapCtx = @ptrCast(@alignCast(raw_ctx.?));
    const row = ctx.logits[r * ctx.n_vocab ..][0..ctx.n_vocab];
    for (row) |*v| {
        v.* = std.math.tanh(v.* * ctx.inv_cap) * ctx.cap;
    }
}

const RouterGateCtx = struct {
    probs: []f32,
    w_gate: llm.Tensor,
    x: []const f32,
    n_tokens: usize,
};

// ponytail: batched F32 router gate (n_tokens x n_embd by n_embd x n_expert) across all AP workers;
// llm.matvecSeq skips llm.pool when ne1 (128) < 256 and re-reads the F32 weight row per token.
fn routerGateExpertWork(raw_ctx: ?*anyopaque, e: usize) void {
    const ctx: *const RouterGateCtx = @ptrCast(@alignCast(raw_ctx.?));
    const in = ctx.w_gate.ne0;
    const rows = ctx.w_gate.ne1;
    const n_tokens = ctx.n_tokens;
    if (ctx.w_gate.typ == .f32) {
        const w_row = ctx.w_gate.row(e);
        var t: usize = 0;
        while (t + 4 <= n_tokens) : (t += 4) {
            const x0 = ctx.x[(t + 0) * in ..][0..in];
            const x1 = ctx.x[(t + 1) * in ..][0..in];
            const x2 = ctx.x[(t + 2) * in ..][0..in];
            const x3 = ctx.x[(t + 3) * in ..][0..in];
            var acc0: @Vector(16, f32) = @splat(0);
            var acc1: @Vector(16, f32) = @splat(0);
            var acc2: @Vector(16, f32) = @splat(0);
            var acc3: @Vector(16, f32) = @splat(0);
            var i: usize = 0;
            while (i + 16 <= in) : (i += 16) {
                const wv: @Vector(16, f32) = @as(*align(1) const @Vector(16, f32), @ptrCast(w_row.ptr + i * 4)).*;
                acc0 += wv * x0[i..][0..16].*;
                acc1 += wv * x1[i..][0..16].*;
                acc2 += wv * x2[i..][0..16].*;
                acc3 += wv * x3[i..][0..16].*;
            }
            var s0 = @reduce(.Add, acc0);
            var s1 = @reduce(.Add, acc1);
            var s2 = @reduce(.Add, acc2);
            var s3 = @reduce(.Add, acc3);
            while (i < in) : (i += 1) {
                const w_val: f32 = @bitCast(std.mem.readInt(u32, w_row[i * 4 ..][0..4], .little));
                s0 += w_val * x0[i];
                s1 += w_val * x1[i];
                s2 += w_val * x2[i];
                s3 += w_val * x3[i];
            }
            ctx.probs[(t + 0) * rows + e] = if (std.math.isNan(s0) or std.math.isInf(s0)) 0.0 else s0;
            ctx.probs[(t + 1) * rows + e] = if (std.math.isNan(s1) or std.math.isInf(s1)) 0.0 else s1;
            ctx.probs[(t + 2) * rows + e] = if (std.math.isNan(s2) or std.math.isInf(s2)) 0.0 else s2;
            ctx.probs[(t + 3) * rows + e] = if (std.math.isNan(s3) or std.math.isInf(s3)) 0.0 else s3;
        }
        while (t < n_tokens) : (t += 1) {
            const xt = ctx.x[t * in ..][0..in];
            var acc: @Vector(16, f32) = @splat(0);
            var i: usize = 0;
            while (i + 16 <= in) : (i += 16) {
                const wv: @Vector(16, f32) = @as(*align(1) const @Vector(16, f32), @ptrCast(w_row.ptr + i * 4)).*;
                acc += wv * xt[i..][0..16].*;
            }
            var s = @reduce(.Add, acc);
            while (i < in) : (i += 1) {
                const w_val: f32 = @bitCast(std.mem.readInt(u32, w_row[i * 4 ..][0..4], .little));
                s += w_val * xt[i];
            }
            ctx.probs[t * rows + e] = if (std.math.isNan(s) or std.math.isInf(s)) 0.0 else s;
        }
    } else {
        for (0..n_tokens) |t| {
            const xt = ctx.x[t * in ..][0..in];
            const v = llm.rowDot(ctx.w_gate, e, xt);
            ctx.probs[t * rows + e] = if (std.math.isNan(v) or std.math.isInf(v)) 0.0 else v;
        }
    }
}

const RouterTopkCtx = struct {
    probs: []f32,
    down_scales: *const [MAX_EXPERTS]f32,
    n_expert: usize,
    n_expert_used: usize,
    chosen_idx: []u32,
    chosen_scale: []f32,
};

fn routerTopkTokenWork(raw_ctx: ?*anyopaque, t: usize) void {
    const ctx: *const RouterTopkCtx = @ptrCast(@alignCast(raw_ctx.?));
    const n_expert = ctx.n_expert;
    const n_expert_used = ctx.n_expert_used;
    const probs = ctx.probs[t * n_expert ..][0..n_expert];
    llm.softmax(probs);

    var chosen_idx: [16]usize = undefined;
    var chosen_w: [16]f32 = undefined;
    var used: [MAX_EXPERTS]bool = [_]bool{false} ** MAX_EXPERTS;
    var w_sum: f32 = 0.0;
    for (0..n_expert_used) |k| {
        var best_e: usize = 0;
        var best_p: f32 = -1.0;
        for (0..n_expert) |e| {
            if (!used[e] and probs[e] > best_p) {
                best_p = probs[e];
                best_e = e;
            }
        }
        used[best_e] = true;
        chosen_idx[k] = best_e;
        chosen_w[k] = best_p;
        w_sum += best_p;
    }
    const denom = @max(w_sum, 6.103515625e-5);
    const base = t * n_expert_used;
    for (0..n_expert_used) |k| {
        const e = chosen_idx[k];
        ctx.chosen_idx[base + k] = @intCast(e);
        ctx.chosen_scale[base + k] = (chosen_w[k] / denom) * ctx.down_scales[e];
    }
}

pub fn routeMoEBatch(
    probs_out: []f32,
    chosen_idx_out: []u32,
    chosen_scale_out: []f32,
    w_gate: llm.Tensor,
    down_exps_s: llm.Tensor,
    router_in: []const f32,
    n_tokens: usize,
    n_expert: usize,
    n_expert_used: usize,
) void {
    var gate_ctx = RouterGateCtx{
        .probs = probs_out,
        .w_gate = w_gate,
        .x = router_in,
        .n_tokens = n_tokens,
    };
    runPerToken(n_expert, &gate_ctx, routerGateExpertWork);

    var down_scales: [MAX_EXPERTS]f32 = [_]f32{0.0} ** MAX_EXPERTS;
    for (0..n_expert) |e| {
        down_scales[e] = down_exps_s.readFloat(e);
    }
    var topk_ctx = RouterTopkCtx{
        .probs = probs_out,
        .down_scales = &down_scales,
        .n_expert = n_expert,
        .n_expert_used = n_expert_used,
        .chosen_idx = chosen_idx_out,
        .chosen_scale = chosen_scale_out,
    };
    runPerToken(n_tokens, &topk_ctx, routerTopkTokenWork);
}

// ponytail: FastGELU via llm.fastExp avoids 65M freestanding std.math.tanh calls per pass while matching to ~2e-7.
inline fn fastGelu(x: f32) f32 {
    const c = std.math.clamp(x, -10.0, 10.0);
    const z = 0.7978845608 * (c + 0.044715 * c * c * c);
    const e = llm.fastExp(2.0 * z);
    return 0.5 * x * (1.0 + (e - 1.0) / (e + 1.0));
}

const MoeQuantScatterCtx = struct {
    moe_in_all: []const f32,
    chosen_idx: []const u32,
    xq: []i8,
    xs: []f32,
    n_embd: usize,
    n_expert_used: usize,
};

fn moeQuantScatterTokenWork(raw_ctx: ?*anyopaque, t: usize) void {
    const ctx: *const MoeQuantScatterCtx = @ptrCast(@alignCast(raw_ctx.?));
    const n_embd = ctx.n_embd;
    const nb = n_embd / 32;
    var xq_local: [4096]i8 align(64) = undefined;
    var xs_local: [128]f32 align(64) = undefined;
    llm.quantizeQ8_0(
        ctx.moe_in_all[t * n_embd ..][0..n_embd],
        xq_local[0..n_embd],
        xs_local[0..nb],
    );
    const base = t * ctx.n_expert_used;
    for (0..ctx.n_expert_used) |k| {
        const dst: usize = ctx.chosen_idx[base + k];
        @memcpy(ctx.xq[dst * n_embd ..][0..n_embd], xq_local[0..n_embd]);
        @memcpy(ctx.xs[dst * nb ..][0..nb], xs_local[0..nb]);
    }
}

const MoeExpGemmCtx = struct {
    w_exps: llm.Tensor,
    active_exps: *const [MAX_EXPERTS]u16,
    exp_counts: *const [MAX_EXPERTS]u32,
    exp_offsets: *const [MAX_EXPERTS]u32,
    xq: []const i8,
    xs: []const f32,
    out: []f32,
    in: usize,
    rows: usize,
    tiles_per_exp: usize,
    q8gemm: @TypeOf(llm.getQ8Gemm()),
};

// ponytail: spreads (expert, 16-row tile) work items across all AP workers in one dispatch.
fn moeExpGemmTileWork(raw_ctx: ?*anyopaque, idx: usize) void {
    const ctx: *const MoeExpGemmCtx = @ptrCast(@alignCast(raw_ctx.?));
    const e: usize = ctx.active_exps[idx / ctx.tiles_per_exp];
    const ti: usize = idx % ctx.tiles_per_exp;
    const r0 = ti * 16;
    const r1 = @min(ctx.rows, r0 + 16);
    const count: usize = ctx.exp_counts[e];
    const off: usize = ctx.exp_offsets[e];
    const nb = ctx.in / 32;
    const w_sub = llm.subTensor(ctx.w_exps, e, ctx.rows);
    ctx.q8gemm(
        w_sub.data.ptr,
        w_sub.rowBytes(),
        ctx.xq[off * ctx.in ..].ptr,
        ctx.xs[off * nb ..].ptr,
        ctx.out[off * ctx.rows ..].ptr,
        r0,
        r1,
        count,
        ctx.in,
        ctx.rows,
    );
}

const MoeActQuantCtx = struct {
    exp_gu: []const f32,
    exp_act: []f32,
    xq: []i8,
    xs: []f32,
    n_ff_exp: usize,
};

fn moeActQuantRouteWork(raw_ctx: ?*anyopaque, dst: usize) void {
    const ctx: *const MoeActQuantCtx = @ptrCast(@alignCast(raw_ctx.?));
    const n_ff_exp = ctx.n_ff_exp;
    const nb = n_ff_exp / 32;
    const gu = ctx.exp_gu[dst * 2 * n_ff_exp ..][0 .. 2 * n_ff_exp];
    const act = ctx.exp_act[dst * n_ff_exp ..][0..n_ff_exp];
    for (0..n_ff_exp) |j| {
        act[j] = fastGelu(gu[j]) * gu[n_ff_exp + j];
    }
    llm.quantizeQ8_0(
        act,
        ctx.xq[dst * n_ff_exp ..][0..n_ff_exp],
        ctx.xs[dst * nb ..][0..nb],
    );
}

/// Reusable activation and grouped-MoE buffers for `forwardUnifiedWithScratch`.
pub const ForwardScratch = struct {
    max_seq: usize,
    inpL: []f32,
    normed: []f32,
    cur: []f32,
    attn_out: []f32,
    cur_mlp: []f32,
    cur_moe: []f32,
    moe_probs_layer: []f32,
    q_buf: []f32,
    k_buf: []f32,
    v_buf: []f32,
    attn_out_heads: []f32,
    ffn_gate_buf: []f32,
    ffn_up_buf: []f32,
    moe_in_all: []f32,
    router_in_all: []f32,
    moe_acc_all: []f32,
    moe_exp_in: []f32,
    moe_exp_gu: []f32,
    moe_exp_act: []f32,
    moe_exp_down: []f32,
    moe_exp_xq: []i8,
    moe_exp_xs: []f32,
    moe_chosen_idx: []u32,
    moe_chosen_scale: []f32,
    moe_bucket_tok: []u32,

    pub fn init(alloc: std.mem.Allocator, cfg: *const Config, max_seq: usize) !ForwardScratch {
        const n_embd = cfg.n_embd;
        const n_ff_exp = cfg.n_ff_exp;
        const max_hd = @max(cfg.head_dim_full, cfg.head_dim_swa);
        const max_q_dim = cfg.n_head * max_hd;
        var max_kv_dim: usize = 0;
        for (0..cfg.n_layer) |il| {
            const hd = if (cfg.is_swa[il]) cfg.head_dim_swa else cfg.head_dim_full;
            max_kv_dim = @max(max_kv_dim, cfg.n_head_kv[il] * hd);
        }
        const n_routes = max_seq * cfg.n_expert_used;
        const max_exp_in = @max(n_embd, n_ff_exp);

        const inpL = try alloc.alloc(f32, max_seq * n_embd);
        errdefer alloc.free(inpL);
        const normed = try alloc.alloc(f32, max_seq * n_embd);
        errdefer alloc.free(normed);
        const cur = try alloc.alloc(f32, max_seq * n_embd);
        errdefer alloc.free(cur);
        const attn_out = try alloc.alloc(f32, max_seq * n_embd);
        errdefer alloc.free(attn_out);
        const cur_mlp = try alloc.alloc(f32, max_seq * n_embd);
        errdefer alloc.free(cur_mlp);
        const cur_moe = try alloc.alloc(f32, max_seq * n_embd);
        errdefer alloc.free(cur_moe);
        const moe_probs_layer = try alloc.alloc(f32, max_seq * cfg.n_expert);
        errdefer alloc.free(moe_probs_layer);
        const q_buf = try alloc.alloc(f32, max_seq * max_q_dim);
        errdefer alloc.free(q_buf);
        const k_buf = try alloc.alloc(f32, max_seq * max_kv_dim);
        errdefer alloc.free(k_buf);
        const v_buf = try alloc.alloc(f32, max_seq * max_kv_dim);
        errdefer alloc.free(v_buf);
        const attn_out_heads = try alloc.alloc(f32, max_seq * max_q_dim);
        errdefer alloc.free(attn_out_heads);
        const ffn_gate_buf = try alloc.alloc(f32, max_seq * cfg.n_ff);
        errdefer alloc.free(ffn_gate_buf);
        const ffn_up_buf = try alloc.alloc(f32, max_seq * cfg.n_ff);
        errdefer alloc.free(ffn_up_buf);
        const moe_in_all = try alloc.alloc(f32, max_seq * n_embd);
        errdefer alloc.free(moe_in_all);
        const router_in_all = try alloc.alloc(f32, max_seq * n_embd);
        errdefer alloc.free(router_in_all);
        const moe_acc_all = try alloc.alloc(f32, max_seq * n_embd);
        errdefer alloc.free(moe_acc_all);
        const moe_exp_in = try alloc.alloc(f32, max_seq * n_embd);
        errdefer alloc.free(moe_exp_in);
        const moe_exp_gu = try alloc.alloc(f32, n_routes * 2 * n_ff_exp);
        errdefer alloc.free(moe_exp_gu);
        const moe_exp_act = try alloc.alloc(f32, n_routes * n_ff_exp);
        errdefer alloc.free(moe_exp_act);
        const moe_exp_down = try alloc.alloc(f32, n_routes * n_embd);
        errdefer alloc.free(moe_exp_down);
        const moe_exp_xq = try alloc.alloc(i8, n_routes * max_exp_in);
        errdefer alloc.free(moe_exp_xq);
        const moe_exp_xs = try alloc.alloc(f32, n_routes * (max_exp_in / 32 + 1));
        errdefer alloc.free(moe_exp_xs);
        const moe_chosen_idx = try alloc.alloc(u32, n_routes);
        errdefer alloc.free(moe_chosen_idx);
        const moe_chosen_scale = try alloc.alloc(f32, n_routes);
        errdefer alloc.free(moe_chosen_scale);
        const moe_bucket_tok = try alloc.alloc(u32, n_routes);
        errdefer alloc.free(moe_bucket_tok);

        return .{
            .max_seq = max_seq,
            .inpL = inpL,
            .normed = normed,
            .cur = cur,
            .attn_out = attn_out,
            .cur_mlp = cur_mlp,
            .cur_moe = cur_moe,
            .moe_probs_layer = moe_probs_layer,
            .q_buf = q_buf,
            .k_buf = k_buf,
            .v_buf = v_buf,
            .attn_out_heads = attn_out_heads,
            .ffn_gate_buf = ffn_gate_buf,
            .ffn_up_buf = ffn_up_buf,
            .moe_in_all = moe_in_all,
            .router_in_all = router_in_all,
            .moe_acc_all = moe_acc_all,
            .moe_exp_in = moe_exp_in,
            .moe_exp_gu = moe_exp_gu,
            .moe_exp_act = moe_exp_act,
            .moe_exp_down = moe_exp_down,
            .moe_exp_xq = moe_exp_xq,
            .moe_exp_xs = moe_exp_xs,
            .moe_chosen_idx = moe_chosen_idx,
            .moe_chosen_scale = moe_chosen_scale,
            .moe_bucket_tok = moe_bucket_tok,
        };
    }

    pub fn deinit(self: *ForwardScratch, alloc: std.mem.Allocator) void {
        alloc.free(self.inpL);
        alloc.free(self.normed);
        alloc.free(self.cur);
        alloc.free(self.attn_out);
        alloc.free(self.cur_mlp);
        alloc.free(self.cur_moe);
        alloc.free(self.moe_probs_layer);
        alloc.free(self.q_buf);
        alloc.free(self.k_buf);
        alloc.free(self.v_buf);
        alloc.free(self.attn_out_heads);
        alloc.free(self.ffn_gate_buf);
        alloc.free(self.ffn_up_buf);
        alloc.free(self.moe_in_all);
        alloc.free(self.router_in_all);
        alloc.free(self.moe_acc_all);
        alloc.free(self.moe_exp_in);
        alloc.free(self.moe_exp_gu);
        alloc.free(self.moe_exp_act);
        alloc.free(self.moe_exp_down);
        alloc.free(self.moe_exp_xq);
        alloc.free(self.moe_exp_xs);
        alloc.free(self.moe_chosen_idx);
        alloc.free(self.moe_chosen_scale);
        alloc.free(self.moe_bucket_tok);
        self.* = undefined;
    }
};

/// Durable workspace for sovereign multi-step / multi-block diffusion generation.
pub const Workspace = struct {
    scratch: ForwardScratch,
    cur_logits: []f32,
    prev_logits: []f32,

    pub fn init(alloc: std.mem.Allocator, cfg: *const Config, max_seq: usize) !Workspace {
        var scratch = try ForwardScratch.init(alloc, cfg, max_seq);
        errdefer scratch.deinit(alloc);
        const cur_logits = try alloc.alloc(f32, cfg.canvas_length * cfg.n_vocab);
        errdefer alloc.free(cur_logits);
        const prev_logits = try alloc.alloc(f32, cfg.canvas_length * cfg.n_vocab);
        errdefer alloc.free(prev_logits);
        return .{
            .scratch = scratch,
            .cur_logits = cur_logits,
            .prev_logits = prev_logits,
        };
    }

    pub fn deinit(self: *Workspace, alloc: std.mem.Allocator) void {
        alloc.free(self.cur_logits);
        alloc.free(self.prev_logits);
        self.scratch.deinit(alloc);
        self.* = undefined;
    }
};

pub fn forwardUnifiedWithScratch(
    s: *ForwardScratch,
    m: *const Model,
    prompt_ids: []const u32,
    canvas_ids: []const u32,
    layer_sums_out: []LayerSum,
    canvas_logits_out: []f32,
    sc_logits: ?[]const f32,
    sc_temp_inv: f32,
    layer_hook_ctx: ?*anyopaque,
    layer_hook: ?LayerHookFn,
    yield_fn: ?*const fn () void,
) !void {
    const cfg = &m.cfg;
    const P = prompt_ids.len;
    const C = canvas_ids.len;
    const N = P + C;
    if (N > s.max_seq) return error.ContextLengthExceeded;
    const n_embd = cfg.n_embd;
    const n_ff_exp = cfg.n_ff_exp;

    const inpL = s.inpL[0 .. N * n_embd];
    const normed = s.normed[0 .. N * n_embd];
    const cur = s.cur[0 .. N * n_embd];
    const attn_out = s.attn_out[0 .. N * n_embd];
    const cur_mlp = s.cur_mlp[0 .. N * n_embd];
    const cur_moe = s.cur_moe[0 .. N * n_embd];
    const moe_probs_layer = s.moe_probs_layer[0 .. N * cfg.n_expert];
    const ffn_gate_buf = s.ffn_gate_buf[0 .. N * cfg.n_ff];
    const ffn_up_buf = s.ffn_up_buf[0 .. N * cfg.n_ff];

    // 1. Embedding lookup + sqrt(n_embd) scaling + optional self-conditioning + unweighted RMSNorm on canvas rows
    @memset(&phase_cycles, 0);
    var tsc = cpuid.CpuFeatures.rdtsc();
    const embd_scale: f32 = @sqrt(@as(f32, @floatFromInt(n_embd)));
    for (0..P) |t| {
        const row = inpL[t * n_embd ..][0..n_embd];
        llm.dequantRow(m.tok_embd, prompt_ids[t], row);
        for (row) |*v| v.* *= embd_scale;
    }
    for (0..C) |c_idx| {
        const t = P + c_idx;
        const row = inpL[t * n_embd ..][0..n_embd];
        llm.dequantRow(m.tok_embd, canvas_ids[c_idx], row);
        for (row) |*v| v.* *= embd_scale;
    }
    addPhase(&tsc, .embed);
    if (sc_logits) |sc| {
        const sc_pre_norm = m.sc_pre_norm orelse return error.GgufMissingKey;
        const sc_gate = m.sc_gate orelse return error.GgufMissingKey;
        const sc_up = m.sc_up orelse return error.GgufMissingKey;
        const sc_down = m.sc_down orelse return error.GgufMissingKey;

        var sc_ctx = ScSoftEmbedCtx{
            .m = m,
            .sc_pre_norm = sc_pre_norm,
            .sc_logits = sc,
            .sc_temp_inv = sc_temp_inv,
            .soft_buf = cur[0 .. C * n_embd],
            .normed_buf = normed[0 .. C * n_embd],
        };
        runPerToken(C, &sc_ctx, scSoftEmbedTokenWork);

        matvecBatchPair(ffn_gate_buf[0 .. C * cfg.n_ff], sc_gate, ffn_up_buf[0 .. C * cfg.n_ff], sc_up, normed[0 .. C * n_embd], C);
        var sc_gelu_ctx = FfnGeluMulCtx{
            .gate = ffn_gate_buf[0 .. C * cfg.n_ff],
            .up = ffn_up_buf[0 .. C * cfg.n_ff],
            .n_ff = cfg.n_ff,
        };
        runPerToken(C, &sc_gelu_ctx, ffnGeluMulTokenWork);
        matvecBatch(cur[0 .. C * n_embd], sc_down, ffn_gate_buf[0 .. C * cfg.n_ff], C);
        for (inpL[P * n_embd .. N * n_embd], cur[0 .. C * n_embd]) |*dst, sig| {
            dst.* += sig;
        }
        addPhase(&tsc, .sc);
    }
    for (0..C) |c_idx| {
        const row = inpL[(P + c_idx) * n_embd ..][0..n_embd];
        rmsNormNoWeight(row, row, cfg.rms_eps);
    }
    addPhase(&tsc, .embed);

    // 2. Transformer layers 0..29
    const moe_in_all = s.moe_in_all[0 .. N * n_embd];
    const router_in_all = s.router_in_all[0 .. N * n_embd];
    const moe_acc_all = s.moe_acc_all[0 .. N * n_embd];
    const inv_sqrt_embd = 1.0 / @sqrt(@as(f32, @floatFromInt(n_embd)));

    for (0..cfg.n_layer) |il| {
        tsc = cpuid.CpuFeatures.rdtsc();
        const l = &m.layers[il];
        const is_swa = cfg.is_swa[il];
        const hd = if (is_swa) cfg.head_dim_swa else cfg.head_dim_full;
        const q_dim = cfg.n_head * hd;
        const kv_dim = cfg.n_head_kv[il] * hd;

        // A. Pre-attention norm
        var norm_a_ctx = RmsNormBatchCtx{
            .out = normed,
            .x = inpL,
            .w = l.attn_norm,
            .n_embd = n_embd,
            .eps = cfg.rms_eps,
        };
        runPerToken(N, &norm_a_ctx, rmsNormBatchTokenWork);
        addPhase(&tsc, .norms);

        // B. Q, K, V projections
        matvecBatch(s.q_buf[0 .. N * q_dim], l.wq, normed, N);
        matvecBatch(s.k_buf[0 .. N * kv_dim], l.wk, normed, N);
        if (l.wv) |wv| {
            matvecBatch(s.v_buf[0 .. N * kv_dim], wv, normed, N);
        } else {
            @memcpy(s.v_buf[0 .. N * kv_dim], s.k_buf[0 .. N * kv_dim]);
        }
        addPhase(&tsc, .attn_proj);

        // C. Per-head Q/K/V norms + RoPE
        var prep_ctx = QkvPrepCtx{
            .m = m,
            .l = l,
            .il = il,
            .q_buf = s.q_buf[0 .. N * q_dim],
            .k_buf = s.k_buf[0 .. N * kv_dim],
            .v_buf = s.v_buf[0 .. N * kv_dim],
        };
        runPerToken(N, &prep_ctx, qkvPrepTokenWork);
        addPhase(&tsc, .norms);

        // D. Multi-head attention with unified prefix-LM + SWA mask
        const n_q_blks = (N + ATTN_Q_BLK - 1) / ATTN_Q_BLK;
        var score_ctx = AttnScoreCtx{
            .m = m,
            .il = il,
            .P = P,
            .N = N,
            .n_q_blks = n_q_blks,
            .q_buf = s.q_buf[0 .. N * q_dim],
            .k_buf = s.k_buf[0 .. N * kv_dim],
            .v_buf = s.v_buf[0 .. N * kv_dim],
            .attn_out_heads = s.attn_out_heads[0 .. N * q_dim],
        };
        runPerToken(cfg.n_head * n_q_blks, &score_ctx, attnScoreBlockWork);
        addPhase(&tsc, .attn_core);

        // E. Attention output projection + post-attention norm + residual + FFN/MoE/router pre-norms
        matvecBatch(cur, l.wo, s.attn_out_heads[0 .. N * q_dim], N);
        addPhase(&tsc, .attn_proj);
        var post_attn_ctx = PostAttnNormsCtx{
            .cur = cur,
            .inpL = inpL,
            .attn_out = attn_out,
            .normed = normed,
            .moe_in_all = moe_in_all,
            .router_in_all = router_in_all,
            .attn_post_norm = l.attn_post_norm,
            .ffn_norm = l.ffn_norm,
            .ffn_pre_norm_2 = l.ffn_pre_norm_2,
            .ffn_gate_inp_s = l.ffn_gate_inp_s,
            .n_embd = n_embd,
            .eps = cfg.rms_eps,
            .inv_sqrt_embd = inv_sqrt_embd,
        };
        runPerToken(N, &post_attn_ctx, postAttnNormsTokenWork);
        addPhase(&tsc, .norms);

        // F. Shared dense MLP branch
        matvecBatchPair(ffn_gate_buf, l.ffn_gate, ffn_up_buf, l.ffn_up, normed, N);
        var ffn_gelu_ctx = FfnGeluMulCtx{
            .gate = ffn_gate_buf,
            .up = ffn_up_buf,
            .n_ff = cfg.n_ff,
        };
        runPerToken(N, &ffn_gelu_ctx, ffnGeluMulTokenWork);
        matvecBatch(cur, l.ffn_down, ffn_gate_buf, N);
        addPhase(&tsc, .ffn_dense);
        var norm_f1_ctx = RmsNormBatchCtx{
            .out = cur_mlp,
            .x = cur,
            .w = l.ffn_post_norm_1,
            .n_embd = n_embd,
            .eps = cfg.rms_eps,
        };
        runPerToken(N, &norm_f1_ctx, rmsNormBatchTokenWork);
        addPhase(&tsc, .norms);

        // G. Sparse MoE branch (128 experts, top-8) grouped by expert (one matvecSeq batch per expert)
        // ponytail: CSR-style expert bucketing runs one matvecBatch per active expert over all routed tokens.
        routeMoEBatch(
            moe_probs_layer,
            s.moe_chosen_idx[0 .. N * cfg.n_expert_used],
            s.moe_chosen_scale[0 .. N * cfg.n_expert_used],
            l.ffn_gate_inp,
            l.ffn_down_exps_s,
            router_in_all,
            N,
            cfg.n_expert,
            cfg.n_expert_used,
        );

        var exp_counts: [MAX_EXPERTS]u32 = [_]u32{0} ** MAX_EXPERTS;
        for (s.moe_chosen_idx[0 .. N * cfg.n_expert_used]) |e| {
            exp_counts[e] += 1;
        }

        var exp_offsets: [MAX_EXPERTS]u32 = [_]u32{0} ** MAX_EXPERTS;
        var exp_cursor: [MAX_EXPERTS]u32 = [_]u32{0} ** MAX_EXPERTS;
        var running_off: u32 = 0;
        for (0..cfg.n_expert) |e| {
            exp_offsets[e] = running_off;
            exp_cursor[e] = running_off;
            running_off += exp_counts[e];
        }
        for (0..N) |t| {
            const base = t * cfg.n_expert_used;
            for (0..cfg.n_expert_used) |k| {
                const e = s.moe_chosen_idx[base + k];
                const dst = exp_cursor[e];
                exp_cursor[e] = dst + 1;
                s.moe_bucket_tok[dst] = @intCast(t);
                s.moe_chosen_idx[base + k] = dst;
            }
        }
        addPhase(&tsc, .router);

        if (l.ffn_gate_up_exps.typ == .q8_0 and l.ffn_down_exps.typ == .q8_0 and (n_embd % 32 == 0) and (n_ff_exp % 32 == 0) and n_embd <= 4096) {
            var active_exps: [MAX_EXPERTS]u16 = [_]u16{0} ** MAX_EXPERTS;
            var n_active: usize = 0;
            for (0..cfg.n_expert) |e| {
                if (exp_counts[e] > 0) {
                    active_exps[n_active] = @intCast(e);
                    n_active += 1;
                }
            }
            const total_routes: usize = running_off;
            const q8gemm = llm.getQ8Gemm();

            var qs_ctx = MoeQuantScatterCtx{
                .moe_in_all = moe_in_all,
                .chosen_idx = s.moe_chosen_idx[0..total_routes],
                .xq = s.moe_exp_xq[0 .. total_routes * n_embd],
                .xs = s.moe_exp_xs[0 .. total_routes * (n_embd / 32)],
                .n_embd = n_embd,
                .n_expert_used = cfg.n_expert_used,
            };
            runPerToken(N, &qs_ctx, moeQuantScatterTokenWork);

            const rows_gu = 2 * n_ff_exp;
            const tiles_gu = (rows_gu + 15) / 16;
            var gu_ctx = MoeExpGemmCtx{
                .w_exps = l.ffn_gate_up_exps,
                .active_exps = &active_exps,
                .exp_counts = &exp_counts,
                .exp_offsets = &exp_offsets,
                .xq = s.moe_exp_xq[0 .. total_routes * n_embd],
                .xs = s.moe_exp_xs[0 .. total_routes * (n_embd / 32)],
                .out = s.moe_exp_gu[0 .. total_routes * rows_gu],
                .in = n_embd,
                .rows = rows_gu,
                .tiles_per_exp = tiles_gu,
                .q8gemm = q8gemm,
            };
            runPerToken(n_active * tiles_gu, &gu_ctx, moeExpGemmTileWork);

            var act_ctx = MoeActQuantCtx{
                .exp_gu = s.moe_exp_gu[0 .. total_routes * rows_gu],
                .exp_act = s.moe_exp_act[0 .. total_routes * n_ff_exp],
                .xq = s.moe_exp_xq[0 .. total_routes * n_ff_exp],
                .xs = s.moe_exp_xs[0 .. total_routes * (n_ff_exp / 32)],
                .n_ff_exp = n_ff_exp,
            };
            runPerToken(total_routes, &act_ctx, moeActQuantRouteWork);

            const tiles_down = (n_embd + 15) / 16;
            var down_ctx = MoeExpGemmCtx{
                .w_exps = l.ffn_down_exps,
                .active_exps = &active_exps,
                .exp_counts = &exp_counts,
                .exp_offsets = &exp_offsets,
                .xq = s.moe_exp_xq[0 .. total_routes * n_ff_exp],
                .xs = s.moe_exp_xs[0 .. total_routes * (n_ff_exp / 32)],
                .out = s.moe_exp_down[0 .. total_routes * n_embd],
                .in = n_ff_exp,
                .rows = n_embd,
                .tiles_per_exp = tiles_down,
                .q8gemm = q8gemm,
            };
            runPerToken(n_active * tiles_down, &down_ctx, moeExpGemmTileWork);
        } else {
            for (0..cfg.n_expert) |e| {
                const count: usize = exp_counts[e];
                if (count == 0) continue;
                const off: usize = exp_offsets[e];
                const tok_list = s.moe_bucket_tok[off .. off + count];

                const exp_in = s.moe_exp_in[0 .. count * n_embd];
                for (tok_list, 0..) |t_u32, idx| {
                    const t: usize = t_u32;
                    @memcpy(
                        exp_in[idx * n_embd ..][0..n_embd],
                        moe_in_all[t * n_embd ..][0..n_embd],
                    );
                }

                const w_gu = llm.subTensor(l.ffn_gate_up_exps, e, 2 * n_ff_exp);
                const exp_gu = s.moe_exp_gu[0 .. count * 2 * n_ff_exp];
                matvecBatch(exp_gu, w_gu, exp_in, count);

                const exp_act = s.moe_exp_act[0 .. count * n_ff_exp];
                for (0..count) |idx| {
                    const gu = exp_gu[idx * 2 * n_ff_exp ..][0 .. 2 * n_ff_exp];
                    const act = exp_act[idx * n_ff_exp ..][0..n_ff_exp];
                    for (0..n_ff_exp) |j| {
                        act[j] = fastGelu(gu[j]) * gu[n_ff_exp + j];
                    }
                }

                const w_down = llm.subTensor(l.ffn_down_exps, e, n_embd);
                const exp_down = s.moe_exp_down[off * n_embd ..][0 .. count * n_embd];
                matvecBatch(exp_down, w_down, exp_act, count);
            }
        }
        addPhase(&tsc, .experts);
        // H. Combine 8-expert MoE + MLP, post-FFN norms, residual, and region-aware output scale
        var moe_comb_ctx = MoeCombineNormCtx{
            .moe_acc_all = moe_acc_all,
            .cur_moe = cur_moe,
            .cur_mlp = cur_mlp,
            .attn_out = attn_out,
            .inpL = inpL,
            .moe_exp_down = s.moe_exp_down[0 .. N * cfg.n_expert_used * n_embd],
            .moe_chosen_idx = s.moe_chosen_idx[0 .. N * cfg.n_expert_used],
            .moe_chosen_scale = s.moe_chosen_scale[0 .. N * cfg.n_expert_used],
            .ffn_post_norm_2 = l.ffn_post_norm_2,
            .ffn_post_norm = l.ffn_post_norm,
            .n_embd = n_embd,
            .n_expert_used = cfg.n_expert_used,
            .P = P,
            .eps = cfg.rms_eps,
            .enc_scale = l.enc_out_scale.readFloat(0),
            .dec_scale = l.out_scale.readFloat(0),
        };
        runPerToken(N, &moe_comb_ctx, moeCombineNormTokenWork);
        addPhase(&tsc, .norms);

        if (il < layer_sums_out.len) {
            var p_sum: f64 = 0.0;
            for (inpL[0 .. P * n_embd]) |v| p_sum += @as(f64, v);
            var c_sum: f64 = 0.0;
            for (inpL[P * n_embd .. N * n_embd]) |v| c_sum += @as(f64, v);
            layer_sums_out[il] = .{ .prompt_sum = p_sum, .canvas_sum = c_sum };
        }
        if (layer_hook) |hook| {
            hook(layer_hook_ctx, il, inpL, moe_probs_layer);
        }
        if (yield_fn) |y| y();
    }

    // 3. Final output norm + logits projection + tanh softcapping on requested canvas rows
    const n_logit_rows = @min(C, canvas_logits_out.len / cfg.n_vocab);
    if (n_logit_rows > 0) {
        tsc = cpuid.CpuFeatures.rdtsc();
        var out_norm_ctx = RmsNormBatchCtx{
            .out = normed[0 .. n_logit_rows * n_embd],
            .x = inpL[P * n_embd .. (P + n_logit_rows) * n_embd],
            .w = m.output_norm,
            .n_embd = n_embd,
            .eps = cfg.rms_eps,
        };
        runPerToken(n_logit_rows, &out_norm_ctx, rmsNormBatchTokenWork);
        addPhase(&tsc, .norms);
        matvecBatch(
            canvas_logits_out[0 .. n_logit_rows * cfg.n_vocab],
            m.output,
            normed[0 .. n_logit_rows * n_embd],
            n_logit_rows,
        );
        if (cfg.final_logit_softcapping > 0.0) {
            var sc_out_ctx = SoftcapCtx{
                .logits = canvas_logits_out[0 .. n_logit_rows * cfg.n_vocab],
                .n_vocab = cfg.n_vocab,
                .cap = cfg.final_logit_softcapping,
                .inv_cap = 1.0 / cfg.final_logit_softcapping,
            };
            runPerToken(n_logit_rows, &sc_out_ctx, softcapTokenWork);
        }
        addPhase(&tsc, .lm_head);
    }
}

/// Executes the unified forward pass over `prompt_ids ++ canvas_ids` (with optional self-conditioning).
/// Records per-layer `(prompt_sum, canvas_sum)` into `layer_sums_out[0..cfg.n_layer]`,
/// invokes `layer_hook` (if provided) after each layer with the layer output `[N x n_embd]`
/// and router probabilities `[N x n_expert]`, and fills `canvas_logits_out` for the first
/// `canvas_logits_out.len / cfg.n_vocab` canvas rows.
pub fn forwardUnified(
    alloc: std.mem.Allocator,
    m: *const Model,
    prompt_ids: []const u32,
    canvas_ids: []const u32,
    layer_sums_out: []LayerSum,
    canvas_logits_out: []f32,
    sc_logits: ?[]const f32,
    sc_temp_inv: f32,
    layer_hook_ctx: ?*anyopaque,
    layer_hook: ?LayerHookFn,
) !void {
    const N = prompt_ids.len + canvas_ids.len;
    var scratch = try ForwardScratch.init(alloc, &m.cfg, N);
    defer scratch.deinit(alloc);
    return forwardUnifiedWithScratch(
        &scratch,
        m,
        prompt_ids,
        canvas_ids,
        layer_sums_out,
        canvas_logits_out,
        sc_logits,
        sc_temp_inv,
        layer_hook_ctx,
        layer_hook,
        null,
    );
}

pub fn ebStepTemp(cfg: *const Config, step_idx: usize) f32 {
    const S = @max(@as(usize, 1), cfg.eb_max_steps);
    const cur_step = S - @min(step_idx, S);
    return cfg.eb_t_min + (cfg.eb_t_max - cfg.eb_t_min) * (@as(f32, @floatFromInt(cur_step)) / @as(f32, @floatFromInt(S)));
}

pub const EbStepResult = struct {
    accepted_count: usize,
    mean_entropy: f32,
};

const EbSampleCtx = struct {
    logits: []const f32,
    n_vocab: usize,
    temp_inv: f32,
    u_draws: []const f32,
    entropy: []f32,
    argmax_out: []u32,
    denoiser: []u32,
};

fn ebSampleTokenWork(raw_ctx: ?*anyopaque, pos: usize) void {
    const ctx: *const EbSampleCtx = @ptrCast(@alignCast(raw_ctx.?));
    const n_vocab = ctx.n_vocab;
    const row = ctx.logits[pos * n_vocab ..][0..n_vocab];
    var m_val: f32 = -std.math.inf(f32);
    var amax: u32 = 0;
    for (row, 0..) |v, idx| {
        const z = v * ctx.temp_inv;
        if (z > m_val) {
            m_val = z;
            amax = @intCast(idx);
        }
    }
    // Accumulate Z, cum, and H in f64 to avoid f32 swamping across 262,144 vocab terms.
    var Z: f64 = 0.0;
    for (row) |v| {
        Z += @as(f64, @exp(v * ctx.temp_inv - m_val));
    }
    const target: f64 = @as(f64, ctx.u_draws[pos]) * Z;
    var cum: f64 = 0.0;
    var H: f64 = 0.0;
    var sampled: u32 = @intCast(n_vocab - 1);
    var picked = false;
    for (row, 0..) |v, idx| {
        const e: f64 = @as(f64, @exp(v * ctx.temp_inv - m_val));
        const p: f64 = e / Z;
        if (p > 0.0) {
            H -= p * @log(p);
        }
        cum += e;
        if (!picked and cum >= target) {
            sampled = @intCast(idx);
            picked = true;
        }
    }
    ctx.entropy[pos] = @floatCast(H);
    ctx.argmax_out[pos] = amax;
    ctx.denoiser[pos] = sampled;
}

/// Runs one step of the entropy-bound sampler (`diffusion_generate_entropy_bound` in `diffusion.cpp`).
pub fn ebSampleStep(
    cfg: *const Config,
    logits: []const f32,
    temp_inv: f32,
    rng: std.Random,
    argmax_out: []u32,
    next_canvas_out: []u32,
) EbStepResult {
    const tsc0 = cpuid.CpuFeatures.rdtsc();
    defer phase_cycles[@intFromEnum(Phase.sampler)] = cpuid.CpuFeatures.rdtsc() -% tsc0;
    const C = argmax_out.len;
    const n_vocab = cfg.n_vocab;
    var u_draws: [1024]f32 = undefined;
    var renoise: [1024]u32 = undefined;
    var entropy: [1024]f32 = undefined;
    var denoiser: [1024]u32 = undefined;
    var order: [1024]usize = undefined;
    var accepted: [1024]bool = [_]bool{false} ** 1024;

    for (0..C) |pos| {
        u_draws[pos] = rng.float(f32);
        renoise[pos] = rng.uintLessThan(u32, @intCast(n_vocab));
    }

    var sample_ctx = EbSampleCtx{
        .logits = logits,
        .n_vocab = n_vocab,
        .temp_inv = temp_inv,
        .u_draws = u_draws[0..C],
        .entropy = entropy[0..C],
        .argmax_out = argmax_out,
        .denoiser = denoiser[0..C],
    };
    runPerToken(C, &sample_ctx, ebSampleTokenWork);

    for (0..C) |i| order[i] = i;
    const SortCtx = struct {
        ent: []const f32,
        pub fn lessThan(sc: @This(), a: usize, b: usize) bool {
            if (sc.ent[a] != sc.ent[b]) return sc.ent[a] < sc.ent[b];
            return a < b;
        }
    };
    std.mem.sort(usize, order[0..C], SortCtx{ .ent = entropy[0..C] }, SortCtx.lessThan);

    var cum_e: f64 = 0.0;
    var accepted_count: usize = 0;
    for (0..C) |k| {
        const pos = order[k];
        const h: f64 = entropy[pos];
        cum_e += h;
        if (cum_e - h <= @as(f64, cfg.eb_entropy_bound)) {
            accepted[pos] = true;
            accepted_count += 1;
        }
    }

    var entropy_sum: f32 = 0.0;
    for (0..C) |pos| {
        next_canvas_out[pos] = if (accepted[pos]) denoiser[pos] else renoise[pos];
        entropy_sum += entropy[pos];
    }

    return .{
        .accepted_count = accepted_count,
        .mean_entropy = entropy_sum / @as(f32, @floatFromInt(C)),
    };
}

pub const GenerateResult = struct {
    tokens: usize,
    steps: usize,
    blocks: usize,
    prompt_len: usize,
    prompt_head: [8]u32,
    canvas_head: [16]u32 = [_]u32{0} ** 16,
    empty_answer: bool = false,
};

/// Runs the entropy-bound sampler with block-autoregressive canvases of `cfg.canvas_length` (256),
/// prefilling the empty thought block (`<|channel>thought\n<channel|>`) by default when `prompt`
/// is not already chat-formatted, and stopping at `<turn|>` (106), `<eos>` (1), or `max_tokens`.
pub fn generateDiffuse(
    ws: *Workspace,
    m: *const Model,
    tok: *const gemma_tok.Tokenizer,
    prompt: []const u8,
    max_tokens: usize,
    steps_override: u16,
    seed: u64,
    emit: *const fn ([]const u8) void,
    yield: *const fn () void,
) !GenerateResult {
    const cfg = &m.cfg;
    const C = cfg.canvas_length;
    if (C == 0 or C > 1024) return error.TensorShapeMismatch;

    var ctx_ids: [2048]u32 = undefined;
    var fmt_buf: [4096]u8 = undefined;
    const formatted = if (std.mem.startsWith(u8, prompt, "<|turn>") or std.mem.startsWith(u8, prompt, "<bos>"))
        prompt
    else
        std.fmt.bufPrint(&fmt_buf, "<|turn>user\n{s}<turn|>\n<|turn>model\n<|channel>thought\n<channel|>", .{prompt}) catch prompt;

    var ctx_len = tok.encode(formatted, &ctx_ids);
    if (ctx_len == 0) return error.ContextLengthExceeded;
    if (ctx_len + C > ws.scratch.max_seq or ctx_len + C > ctx_ids.len) return error.ContextLengthExceeded;

    var res = GenerateResult{
        .tokens = 0,
        .steps = 0,
        .blocks = 0,
        .prompt_len = ctx_len,
        .prompt_head = [_]u32{0} ** 8,
    };
    for (0..@min(ctx_len, 8)) |i| res.prompt_head[i] = ctx_ids[i];

    const budget = if (max_tokens == 0) C else max_tokens;
    const n_blocks = @max(@as(usize, 1), (budget + C - 1) / C);
    const max_steps: usize = if (steps_override > 0) @as(usize, steps_override) else cfg.eb_max_steps;

    var prng = std.Random.DefaultPrng.init(seed);
    const rng = prng.random();

    var canvas: [1024]u32 = undefined;
    var argmax_buf: [1024]u32 = [_]u32{0} ** 1024;
    var prev_argmax: [1024]u32 = undefined;
    var cur_logits = ws.cur_logits[0 .. C * cfg.n_vocab];
    var prev_logits = ws.prev_logits[0 .. C * cfg.n_vocab];
    var non_ws_bytes: usize = 0;

    llm.stop_requested = false;
    var b: usize = 0;
    while (b < n_blocks and res.tokens < budget) : (b += 1) {
        if (llm.stop_requested) break;
        if (ctx_len + C > ws.scratch.max_seq or ctx_len + C > ctx_ids.len) break;

        for (0..C) |i| canvas[i] = rng.uintLessThan(u32, @intCast(cfg.n_vocab));
        @memset(prev_argmax[0..C], std.math.maxInt(u32));
        var held: usize = 0;
        var prev_temp_inv: f32 = 1.0;

        for (0..max_steps) |step_idx| {
            if (llm.stop_requested) break;
            const t = ebStepTemp(cfg, step_idx);
            const temp_inv: f32 = 1.0 / t;

            try forwardUnifiedWithScratch(
                &ws.scratch,
                m,
                ctx_ids[0..ctx_len],
                canvas[0..C],
                &.{},
                cur_logits,
                if (step_idx == 0) null else prev_logits,
                prev_temp_inv,
                null,
                null,
                yield,
            );

            const step_res = ebSampleStep(cfg, cur_logits, temp_inv, rng, argmax_buf[0..C], canvas[0..C]);
            held = if (std.mem.eql(u32, prev_argmax[0..C], argmax_buf[0..C])) held + 1 else 0;
            const confident = step_res.mean_entropy < cfg.eb_confidence_threshold;
            const finished = (held >= cfg.eb_stability_threshold) and confident;

            @memcpy(prev_argmax[0..C], argmax_buf[0..C]);
            prev_temp_inv = temp_inv;
            std.mem.swap([]f32, &cur_logits, &prev_logits);
            res.steps += 1;
            yield();

            if (finished) break;
        }

        if (b == 0) {
            for (0..@min(C, 16)) |i| res.canvas_head[i] = argmax_buf[i];
        }
        res.blocks += 1;
        const trimmed = trimCanvas(argmax_buf[0..C]);
        const take = @min(trimmed.len, budget - res.tokens);
        var piece_buf: [256]u8 = undefined;
        for (trimmed[0..take]) |id| {
            const piece = tok.decodeToken(id, &piece_buf);
            if (piece.len > 0) {
                non_ws_bytes += std.mem.trim(u8, piece, " \t\r\n").len;
                emit(piece);
            }
        }
        res.tokens += take;

        if (trimmed.len < C or res.tokens >= budget) break;
        @memcpy(ctx_ids[ctx_len .. ctx_len + trimmed.len], trimmed);
        ctx_len += trimmed.len;
    }

    res.empty_answer = (non_ws_bytes == 0);
    return res;
}
