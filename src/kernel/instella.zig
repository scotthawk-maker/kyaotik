//! instella-moe (AMD Instella-MoE-16B-A3B) loader — Gated MLA + 64-expert MoE, over llm.zig's
//! GGUF/Tensor/matvec engine (sibling to laya_infer.zig; keeps this large arch out of the dense
//! Qwen path in llm.zig while reusing its primitives). THIS FILE: config + tensor mapping only.
//! Forward pass (MLA latent-KV attention, YaRN RoPE, sigmoid top-6/64 MoE + 2 shared, FarSkip
//! 2-stream residuals) is the next stage. Grounded in docs/instella_moe_spec.md + _tensors.json.

const std = @import("std");
const llm = @import("llm.zig");
const bpe = @import("bpe.zig");

pub const ARCH = "instella-moe";

/// gpt2-style BPE tokenizer from the GGUF (token_type optional -> all normal).
pub fn loadTokenizer(alloc: std.mem.Allocator, g: *const llm.Gguf) !bpe.Tokenizer {
    const tokens = try g.stringArray(alloc, "tokenizer.ggml.tokens");
    const types = g.i32Array(alloc, "tokenizer.ggml.token_type", tokens.len) catch blk: {
        const t = try alloc.alloc(i32, tokens.len);
        @memset(t, 1);
        break :blk t;
    };
    const merges = g.mergesArray(alloc, "tokenizer.ggml.merges") catch &[_][]const u8{};
    var tok = try bpe.Tokenizer.init(alloc, tokens, types, merges);
    if (g.getInt("tokenizer.ggml.bos_token_id")) |v| {
        tok.bos = @intCast(v);
    } else {
        tok.bos = 0;
    }
    if (g.getInt("tokenizer.ggml.eos_token_id")) |v| {
        tok.eos = @intCast(v);
    } else {
        tok.eos = 1;
    }
    if (tok.eot == null) {
        tok.eot = tok.token_ids.get("<|EOT|>") orelse 128805;
    }
    return tok;
}

pub const Config = struct {
    n_layer: usize = 27,
    dense_layers: usize = 1, // leading_dense_block_count: layer 0 dense, 1..26 MoE
    d_model: usize = 2048,
    n_head: usize = 16,
    n_kv: usize = 1,
    kv_lora: usize = 512, // kv_lora_rank
    key_len: usize = 544, // attention.key_length (= kv_lora 512 + rope 32 latent)
    key_mla: usize = 128, // per-head key length
    val_mla: usize = 128, // per-head value length
    val_len: usize = 512,
    rope_dim: usize = 32,
    rope_base: f32 = 8_000_000.0,
    yarn_factor: f32 = 40.0,
    yarn_orig_ctx: usize = 4096,
    yarn_beta_fast: f32 = 32.0,
    yarn_beta_slow: f32 = 1.0,
    yarn_log_mul: f32 = 0.1,
    n_expert: usize = 64,
    n_expert_used: usize = 6,
    n_shared: usize = 2,
    expert_ff: usize = 1408,
    dense_ff: usize = 10944,
    shexp_ff: usize = 2816, // n_shared * expert_ff
    expert_scale: f32 = 2.5, // expert_weights_scale
    expert_norm: bool = true, // expert_weights_norm
    gating: i64 = 2, // expert_gating_func: 2 = sigmoid
    vocab: usize = 128896,
    eps: f32 = 1e-6,
    ctx: usize = 32768,

    pub fn fromGguf(g: *const llm.Gguf) Config {
        var c = Config{};
        if (g.getInt(ARCH ++ ".block_count")) |v| c.n_layer = @intCast(v);
        if (g.getInt(ARCH ++ ".leading_dense_block_count")) |v| c.dense_layers = @intCast(v);
        if (g.getInt(ARCH ++ ".embedding_length")) |v| c.d_model = @intCast(v);
        if (g.getInt(ARCH ++ ".attention.head_count")) |v| c.n_head = @intCast(v);
        if (g.getInt(ARCH ++ ".attention.head_count_kv")) |v| c.n_kv = @intCast(v);
        if (g.getInt(ARCH ++ ".attention.kv_lora_rank")) |v| c.kv_lora = @intCast(v);
        if (g.getInt(ARCH ++ ".attention.key_length")) |v| c.key_len = @intCast(v);
        if (g.getInt(ARCH ++ ".attention.key_length_mla")) |v| c.key_mla = @intCast(v);
        if (g.getInt(ARCH ++ ".attention.value_length_mla")) |v| c.val_mla = @intCast(v);
        if (g.getInt(ARCH ++ ".attention.value_length")) |v| c.val_len = @intCast(v);
        if (g.getFloat(ARCH ++ ".attention.layer_norm_rms_epsilon")) |v| c.eps = @floatCast(v);
        if (g.getInt(ARCH ++ ".rope.dimension_count")) |v| c.rope_dim = @intCast(v);
        if (g.getFloat(ARCH ++ ".rope.freq_base")) |v| c.rope_base = @floatCast(v);
        if (g.getFloat(ARCH ++ ".rope.scaling.factor")) |v| c.yarn_factor = @floatCast(v);
        if (g.getInt(ARCH ++ ".rope.scaling.original_context_length")) |v| c.yarn_orig_ctx = @intCast(v);
        if (g.getInt(ARCH ++ ".expert_count")) |v| c.n_expert = @intCast(v);
        if (g.getInt(ARCH ++ ".expert_used_count")) |v| c.n_expert_used = @intCast(v);
        if (g.getInt(ARCH ++ ".expert_shared_count")) |v| c.n_shared = @intCast(v);
        if (g.getInt(ARCH ++ ".expert_feed_forward_length")) |v| c.expert_ff = @intCast(v);
        if (g.getInt(ARCH ++ ".feed_forward_length")) |v| c.dense_ff = @intCast(v);
        if (g.getInt(ARCH ++ ".expert_gating_func")) |v| c.gating = v;
        if (g.getFloat(ARCH ++ ".expert_weights_scale")) |v| c.expert_scale = @floatCast(v);
        if (g.getInt(ARCH ++ ".vocab_size")) |v| c.vocab = @intCast(v);
        c.shexp_ff = c.n_shared * c.expert_ff;
        return c;
    }

    pub fn isMoe(self: Config, layer: usize) bool {
        return layer >= self.dense_layers;
    }
};

const Layer = struct {
    attn_norm: llm.Tensor,
    attn_q: llm.Tensor, // [d_model -> d_model] (q_lora_rank null => direct)
    attn_kv_a_mqa: llm.Tensor, // [d_model -> key_len 544] compress
    attn_kv_a_norm: llm.Tensor, // RMS over kv_lora 512
    attn_k_b: llm.Tensor, // [96,512,16] up-proj (no-rope part)
    attn_v_b: llm.Tensor, // [512,128,16]
    attn_gate: llm.Tensor, // gated MLA
    attn_output: llm.Tensor,
    ffn_norm: llm.Tensor,
    // dense (layer 0)
    ffn_gate: ?llm.Tensor = null,
    ffn_up: ?llm.Tensor = null,
    ffn_down: ?llm.Tensor = null,
    // MoE (layers 1..26)
    ffn_gate_inp: ?llm.Tensor = null, // router [d_model,64] F32
    exp_probs_b: ?llm.Tensor = null, // [64] F32 router bias
    ffn_gate_exps: ?llm.Tensor = null, // [d_model, expert_ff, 64]
    ffn_up_exps: ?llm.Tensor = null,
    ffn_down_exps: ?llm.Tensor = null, // [expert_ff, d_model, 64]
    ffn_gate_shexp: ?llm.Tensor = null, // [d_model, shexp_ff]
    ffn_up_shexp: ?llm.Tensor = null,
    ffn_down_shexp: ?llm.Tensor = null, // [shexp_ff, d_model]
};

pub const Weights = struct {
    g: llm.Gguf,
    cfg: Config,
    token_embd: llm.Tensor,
    output: llm.Tensor,
    output_norm: llm.Tensor,
    layers: [32]Layer = undefined, // n_layer (27) <= 32

    pub fn load(alloc: std.mem.Allocator, blob: []const u8) !Weights {
        const g = try llm.Gguf.parse(alloc, blob);
        const cfg = Config.fromGguf(&g);
        if (cfg.n_layer > 32) return error.TensorShapeMismatch;
        var w = Weights{
            .g = g,
            .cfg = cfg,
            .token_embd = try g.tensor("token_embd.weight"),
            .output = g.tensor("output.weight") catch try g.tensor("token_embd.weight"), // tied fallback
            .output_norm = try g.tensor("output_norm.weight"),
        };
        var nb: [64]u8 = undefined;
        for (0..cfg.n_layer) |i| {
            w.layers[i] = .{
                .attn_norm = try g.tensor(bn(&nb, i, "attn_norm.weight")),
                .attn_q = try g.tensor(bn(&nb, i, "attn_q.weight")),
                .attn_kv_a_mqa = try g.tensor(bn(&nb, i, "attn_kv_a_mqa.weight")),
                .attn_kv_a_norm = try g.tensor(bn(&nb, i, "attn_kv_a_norm.weight")),
                .attn_k_b = try g.tensor(bn(&nb, i, "attn_k_b.weight")),
                .attn_v_b = try g.tensor(bn(&nb, i, "attn_v_b.weight")),
                .attn_gate = try g.tensor(bn(&nb, i, "attn_gate.weight")),
                .attn_output = try g.tensor(bn(&nb, i, "attn_output.weight")),
                .ffn_norm = try g.tensor(bn(&nb, i, "ffn_norm.weight")),
            };
            if (cfg.isMoe(i)) {
                w.layers[i].ffn_gate_inp = try g.tensor(bn(&nb, i, "ffn_gate_inp.weight"));
                w.layers[i].exp_probs_b = try g.tensor(bn(&nb, i, "exp_probs_b.bias"));
                w.layers[i].ffn_gate_exps = try g.tensor(bn(&nb, i, "ffn_gate_exps.weight"));
                w.layers[i].ffn_up_exps = try g.tensor(bn(&nb, i, "ffn_up_exps.weight"));
                w.layers[i].ffn_down_exps = try g.tensor(bn(&nb, i, "ffn_down_exps.weight"));
                w.layers[i].ffn_gate_shexp = try g.tensor(bn(&nb, i, "ffn_gate_shexp.weight"));
                w.layers[i].ffn_up_shexp = try g.tensor(bn(&nb, i, "ffn_up_shexp.weight"));
                w.layers[i].ffn_down_shexp = try g.tensor(bn(&nb, i, "ffn_down_shexp.weight"));
            } else {
                w.layers[i].ffn_gate = try g.tensor(bn(&nb, i, "ffn_gate.weight"));
                w.layers[i].ffn_up = try g.tensor(bn(&nb, i, "ffn_up.weight"));
                w.layers[i].ffn_down = try g.tensor(bn(&nb, i, "ffn_down.weight"));
            }
        }
        return w;
    }
};

pub fn bn(buf: []u8, i: usize, suffix: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "blk.{d}.{s}", .{ i, suffix }) catch unreachable;
}

// --- Forward pass (single-token decode), grounded on docs/instella_moe_cpp_ref.cpp,
//     validated per-stage vs docs/instella_moe_ref_trace.json (token 100, pos 0). ---

pub const Trace = struct {
    embd: f64 = 0,
    attn_in: f64 = 0,
    q_nope: f64 = 0,
    q_pe: f64 = 0,
    kv_cmpr_norm: f64 = 0,
    q_absorbed: f64 = 0,
    attn_out_pregate: f64 = 0,
    attn_gated: f64 = 0,
    attn_o_proj: f64 = 0,
    attn_res: f64 = 0,
    ffn_out: f64 = 0,
    ffn_shexp: f64 = 0,
    moe_out: f64 = 0,
    res_full: f64 = 0,
    router_top: [8]usize = [_]usize{0} ** 8,
};

fn sumf(x: []const f32) f64 {
    var s: f64 = 0;
    for (x) |v| s += @as(f64, v);
    return s;
}

/// Per-head / per-expert 2D view of a 3D weight (slice `idx` of `rows` rows, each ne0 wide).
fn sub(t: llm.Tensor, idx: usize, rows: usize) llm.Tensor {
    const rb = t.rowBytes();
    return .{ .typ = t.typ, .ne0 = t.ne0, .ne1 = rows, .data = t.data[idx * rows * rb ..][0 .. rows * rb] };
}

fn rmsNorm(x: []const f32, wt: llm.Tensor, eps: f32, out: []f32) void {
    var ss: f32 = 0;
    for (x) |v| ss += v * v;
    const inv = 1.0 / @sqrt(ss / @as(f32, @floatFromInt(x.len)) + eps);
    const wf = std.mem.bytesAsSlice(f32, wt.data);
    for (out, 0..) |*o, i| o.* = x[i] * inv * wf[i];
}

fn sigmoid(x: f32) f32 {
    return 1.0 / (1.0 + llm.fastExp(-x));
}
fn silu(x: f32) f32 {
    return x * sigmoid(x);
}

/// Precompute YaRN RoPE cos/sin once per token position (eliminates 459x redundant pow/cos/sin per token).
fn ropePrecompute(pos: usize, cfg: Config, cos_out: *[16]f32, sin_out: *[16]f32) void {
    if (pos == 0) return;
    const nd: f32 = @floatFromInt(cfg.rope_dim);
    const half = cfg.rope_dim / 2;
    const freq_scale = 1.0 / cfg.yarn_factor;
    const ext_factor: f32 = 1.0;
    const two_pi = 6.2831853;
    const octx: f32 = @floatFromInt(cfg.yarn_orig_ctx);
    const lo = @max(0.0, @floor(nd * @log(octx / (cfg.yarn_beta_fast * two_pi)) / (2.0 * @log(cfg.rope_base))));
    const hi = @min(nd - 1.0, @ceil(nd * @log(octx / (cfg.yarn_beta_slow * two_pi)) / (2.0 * @log(cfg.rope_base))));
    const denom = @max(hi - lo, 0.001);
    const p: f32 = @floatFromInt(pos);
    for (0..half) |i| {
        const fi: f32 = @floatFromInt(i);
        const freq = std.math.pow(f32, cfg.rope_base, -2.0 * fi / nd);
        const theta_extrap = p * freq;
        const theta_interp = freq_scale * theta_extrap;
        const ramp = 1.0 - std.math.clamp((fi - lo) / denom, 0.0, 1.0);
        const mix = ramp * ext_factor;
        const theta = theta_interp * (1.0 - mix) + theta_extrap * mix;
        cos_out[i] = @cos(theta);
        sin_out[i] = @sin(theta);
    }
}

inline fn ropeApply(vec: []f32, pos: usize, cos_in: *const [16]f32, sin_in: *const [16]f32, half: usize) void {
    if (pos == 0) return;
    for (0..half) |i| {
        const co = cos_in[i];
        const si = sin_in[i];
        const x0 = vec[2 * i];
        const x1 = vec[2 * i + 1];
        vec[2 * i] = x0 * co - x1 * si;
        vec[2 * i + 1] = x0 * si + x1 * co;
    }
}

/// kq_scale = mscale^2 / sqrt(n_embd_head_k_mla), grounded in docs/instella_moe_cpp_ref.cpp lines 34 & 117-134.
fn kqScale(cfg: Config) f32 {
    const l = @log(cfg.yarn_factor);
    // [TAG_DEEPSEEK2_YARN_LOG_MUL_FIX] cancel the 0.1f factor from the convert script -> 1.0f
    const yarn_log_mul = cfg.yarn_log_mul / 0.1;
    const mscale = 1.0 + 0.1 * yarn_log_mul * l;
    return (mscale * mscale) / @sqrt(@as(f32, @floatFromInt(cfg.key_mla)));
}

const AttnProjCtx = struct {
    L: Layer,
    xq: []const i8,
    xs: []const f32,
    gate: []f32,
    q: []f32,
    kvpe: []f32,
    gate_blks: usize,
    q_blks: usize,
    kv_blks: usize,
    seq: usize = 1,
};

fn attnProjWork(raw_ctx: ?*anyopaque, blk_idx: usize) void {
    const a: *const AttnProjCtx = @ptrCast(@alignCast(raw_ctx));
    const gemm = llm.getQ8Gemm();
    if (blk_idx < a.gate_blks) {
        const rows = a.L.attn_gate.ne1;
        const in = a.L.attn_gate.ne0;
        const r0 = blk_idx * 16;
        const r1 = @min(rows, r0 + 16);
        gemm(a.L.attn_gate.data.ptr, a.L.attn_gate.rowBytes(), a.xq.ptr, a.xs.ptr, a.gate.ptr, r0, r1, a.seq, in, rows);
    } else if (blk_idx < a.gate_blks + a.q_blks) {
        const b = blk_idx - a.gate_blks;
        const rows = a.L.attn_q.ne1;
        const in = a.L.attn_q.ne0;
        const r0 = b * 16;
        const r1 = @min(rows, r0 + 16);
        gemm(a.L.attn_q.data.ptr, a.L.attn_q.rowBytes(), a.xq.ptr, a.xs.ptr, a.q.ptr, r0, r1, a.seq, in, rows);
    } else {
        const b = blk_idx - (a.gate_blks + a.q_blks);
        const rows = a.L.attn_kv_a_mqa.ne1;
        const in = a.L.attn_kv_a_mqa.ne0;
        const r0 = b * 16;
        const r1 = @min(rows, r0 + 16);
        gemm(a.L.attn_kv_a_mqa.data.ptr, a.L.attn_kv_a_mqa.rowBytes(), a.xq.ptr, a.xs.ptr, a.kvpe.ptr, r0, r1, a.seq, in, rows);
    }
}

const SwigluFuseCtx = struct {
    w_gate: llm.Tensor,
    w_up: llm.Tensor,
    xq: []const i8,
    xs: []const f32,
    gq: []i8,
    gs: []f32,
};

fn swigluFuseWork(raw_ctx: ?*anyopaque, blk_idx: usize) void {
    const s: *const SwigluFuseCtx = @ptrCast(@alignCast(raw_ctx));
    const ff = s.w_gate.ne1;
    const in = s.w_gate.ne0;
    const rb = s.w_gate.rowBytes();
    const r0 = blk_idx * 32;
    if (r0 >= ff) return;
    const r1 = @min(ff, r0 + 32);
    const count = r1 - r0;
    const gemm = llm.getQ8Gemm();
    var g_tmp: [32]f32 align(64) = [_]f32{0} ** 32;
    var u_tmp: [32]f32 align(64) = [_]f32{0} ** 32;
    gemm(s.w_gate.data.ptr + r0 * rb, rb, s.xq.ptr, s.xs.ptr, (&g_tmp).ptr, 0, count, 1, in, count);
    gemm(s.w_up.data.ptr + r0 * rb, rb, s.xq.ptr, s.xs.ptr, (&u_tmp).ptr, 0, count, 1, in, count);
    for (0..count) |i| {
        g_tmp[i] = silu(g_tmp[i]) * u_tmp[i];
    }
    llm.quantizeQ8_0(g_tmp[0..32], s.gq[r0..][0..32], s.gs[blk_idx..][0..1]);
}

fn ffnSwigluPreQuant(A: std.mem.Allocator, x: []const f32, xq: []const i8, xs: []const f32, w_gate: llm.Tensor, w_up: llm.Tensor, w_down: llm.Tensor, out: []f32) void {
    const ff = w_gate.ne1;
    const nb = ff / 32;
    const gq = A.alloc(i8, ff) catch return;
    const gs = A.alloc(f32, nb) catch return;
    var sctx = SwigluFuseCtx{ .w_gate = w_gate, .w_up = w_up, .xq = xq, .xs = xs, .gq = gq, .gs = gs };
    const n_blks = nb;
    if (llm.pool) |p| {
        var ptok = llm.PTokenCtx{ .ctx = @ptrCast(&sctx), .work = &swigluFuseWork, .n = n_blks };
        var job = llm.MatvecJob{ .out = &[_]f32{}, .w = dummy_tensor, .x = &[_]f32{}, .ptoken = &ptok };
        p.run(p.ctx, &job);
    } else {
        for (0..n_blks) |b| swigluFuseWork(@ptrCast(&sctx), b);
    }
    llm.matvecPreQuantQ8(out, w_down, x, gq, gs);
}

const MoeGateUpCtx = struct {
    c: Config,
    L: Layer,
    chosen: [8]usize,
    xq: []const i8,
    xs: []const f32,
    gq_all: []i8,
    gs_all: []f32,
    sh_gq: []i8,
    sh_gs: []f32,
    blks_per_exp: usize,
    routed_blks: usize,
};

fn moeGateUpWork(raw_ctx: ?*anyopaque, blk_idx: usize) void {
    const m: *const MoeGateUpCtx = @ptrCast(@alignCast(raw_ctx));
    const in = m.c.d_model;
    const gemm = llm.getQ8Gemm();
    var g_tmp: [32]f32 align(64) = [_]f32{0} ** 32;
    var u_tmp: [32]f32 align(64) = [_]f32{0} ** 32;

    if (blk_idx < m.routed_blks) {
        const k = blk_idx / m.blks_per_exp;
        const b = blk_idx % m.blks_per_exp;
        const e = m.chosen[k];
        const ff = m.c.expert_ff;
        const nb = ff / 32;
        const r0 = b * 32;
        if (r0 >= ff) return;
        const count = @min(@as(usize, 32), ff - r0);
        const wg = sub(m.L.ffn_gate_exps.?, e, ff);
        const wu = sub(m.L.ffn_up_exps.?, e, ff);
        const rb = wg.rowBytes();
        gemm(wg.data.ptr + r0 * rb, rb, m.xq.ptr, m.xs.ptr, (&g_tmp).ptr, 0, count, 1, in, count);
        gemm(wu.data.ptr + r0 * rb, rb, m.xq.ptr, m.xs.ptr, (&u_tmp).ptr, 0, count, 1, in, count);
        for (0..count) |i| g_tmp[i] = silu(g_tmp[i]) * u_tmp[i];
        llm.quantizeQ8_0(g_tmp[0..32], m.gq_all[k * ff + r0 ..][0..32], m.gs_all[k * nb + b ..][0..1]);
    } else {
        const b = blk_idx - m.routed_blks;
        const sh_ff = m.c.shexp_ff;
        const r0 = b * 32;
        if (r0 >= sh_ff) return;
        const count = @min(@as(usize, 32), sh_ff - r0);
        const wg = m.L.ffn_gate_shexp.?;
        const wu = m.L.ffn_up_shexp.?;
        const rb = wg.rowBytes();
        gemm(wg.data.ptr + r0 * rb, rb, m.xq.ptr, m.xs.ptr, (&g_tmp).ptr, 0, count, 1, in, count);
        gemm(wu.data.ptr + r0 * rb, rb, m.xq.ptr, m.xs.ptr, (&u_tmp).ptr, 0, count, 1, in, count);
        for (0..count) |i| g_tmp[i] = silu(g_tmp[i]) * u_tmp[i];
        llm.quantizeQ8_0(g_tmp[0..32], m.sh_gq[r0..][0..32], m.sh_gs[b..][0..1]);
    }
}

const MoeDownCtx = struct {
    c: Config,
    L: Layer,
    chosen: [8]usize,
    wgts: [8]f32,
    gq_all: []const i8,
    gs_all: []const f32,
    sh_gq: []const i8,
    sh_gs: []const f32,
    attn_out: []const f32,
    sh_out: []f32,
    moe_out: []f32,
    res_nort: []f32,
    res_full: []f32,
};

fn moeDownWork(raw_ctx: ?*anyopaque, blk_idx: usize) void {
    const m: *const MoeDownCtx = @ptrCast(@alignCast(raw_ctx));
    const d = m.c.d_model;
    const ff = m.c.expert_ff;
    const nb = ff / 32;
    const sh_ff = m.c.shexp_ff;
    const r0 = blk_idx * 16;
    if (r0 >= d) return;
    const r1 = @min(d, r0 + 16);
    const count = r1 - r0;
    const gemm = llm.getQ8Gemm();

    var sh_tmp: [16]f32 align(64) = undefined;
    const w_sh_dn = m.L.ffn_down_shexp.?;
    gemm(w_sh_dn.data.ptr + r0 * w_sh_dn.rowBytes(), w_sh_dn.rowBytes(), m.sh_gq.ptr, m.sh_gs.ptr, (&sh_tmp).ptr, 0, count, 1, sh_ff, count);

    var acc: [16]f32 align(64) = [_]f32{0} ** 16;
    var d_tmp: [16]f32 align(64) = undefined;
    for (0..m.c.n_expert_used) |k| {
        const e = m.chosen[k];
        const wgt = m.wgts[k];
        const wd = sub(m.L.ffn_down_exps.?, e, d);
        const rb = wd.rowBytes();
        const gqk = m.gq_all[k * ff ..][0..ff];
        const gsk = m.gs_all[k * nb ..][0..nb];
        gemm(wd.data.ptr + r0 * rb, rb, gqk.ptr, gsk.ptr, (&d_tmp).ptr, 0, count, 1, ff, count);
        for (0..count) |i| acc[i] += wgt * d_tmp[i];
    }
    for (0..count) |i| {
        const idx = r0 + i;
        m.sh_out[idx] = sh_tmp[i];
        m.moe_out[idx] = acc[i];
        const rn = m.attn_out[idx] + sh_tmp[i];
        m.res_nort[idx] = rn;
        m.res_full[idx] = rn + acc[i];
    }
}

fn moeFfnCombined(A: std.mem.Allocator, c: Config, L: Layer, x: []const f32, xq: []const i8, xs: []const f32, attn_out: []const f32, sh_out: []f32, moe_out: []f32, res_nort: []f32, res_full: []f32, trace: ?*Trace) void {
    var logits: [64]f32 = undefined;
    llm.matvecLocal(logits[0..c.n_expert], L.ffn_gate_inp.?, x);
    const bias = std.mem.bytesAsSlice(f32, L.exp_probs_b.?.data);
    // Instella adds exp_probs_b to the logits PRE-sigmoid. Select by the biased LOGIT (unsaturated,
    // ranks by raw); weight by sigmoid(biased) (saturated ~1 -> uniform). Verified vs ref trace.
    var biased: [64]f32 = undefined;
    var probs: [64]f32 = undefined;
    for (0..c.n_expert) |e| {
        biased[e] = logits[e] + bias[e];
        probs[e] = sigmoid(biased[e]);
    }
    var chosen: [8]usize = undefined;
    var used = [_]bool{false} ** 64;
    for (0..c.n_expert_used) |k| {
        var best: usize = 0;
        var bestv: f32 = -3.4e38;
        for (0..c.n_expert) |e| {
            if (used[e]) continue;
            if (biased[e] > bestv) {
                bestv = biased[e];
                best = e;
            }
        }
        used[best] = true;
        chosen[k] = best;
    }
    var wsum: f32 = 0;
    for (0..c.n_expert_used) |k| wsum += probs[chosen[k]];
    const inv_wsum = if (wsum > 1e-12) 1.0 / wsum else 0.0;
    var wgts: [8]f32 = [_]f32{0} ** 8;
    for (0..c.n_expert_used) |k| {
        wgts[k] = probs[chosen[k]] * inv_wsum * c.expert_scale;
    }

    const nu = c.n_expert_used;
    const ff = c.expert_ff;
    const nb = ff / 32;
    const sh_ff = c.shexp_ff;
    const sh_nb = sh_ff / 32;
    const gq_all = A.alloc(i8, nu * ff) catch return;
    const gs_all = A.alloc(f32, nu * nb) catch return;
    const sh_gq = A.alloc(i8, sh_ff) catch return;
    const sh_gs = A.alloc(f32, sh_nb) catch return;

    const blks_per_exp = nb;
    const routed_blks = nu * blks_per_exp;
    const total_gu_blks = routed_blks + sh_nb;
    var gu_ctx = MoeGateUpCtx{
        .c = c,
        .L = L,
        .chosen = chosen,
        .xq = xq,
        .xs = xs,
        .gq_all = gq_all,
        .gs_all = gs_all,
        .sh_gq = sh_gq,
        .sh_gs = sh_gs,
        .blks_per_exp = blks_per_exp,
        .routed_blks = routed_blks,
    };
    if (llm.pool) |p| {
        var ptok = llm.PTokenCtx{ .ctx = @ptrCast(&gu_ctx), .work = &moeGateUpWork, .n = total_gu_blks };
        var job = llm.MatvecJob{ .out = &[_]f32{}, .w = dummy_tensor, .x = &[_]f32{}, .ptoken = &ptok };
        p.run(p.ctx, &job);
    } else {
        for (0..total_gu_blks) |b| moeGateUpWork(@ptrCast(&gu_ctx), b);
    }

    var dn_ctx = MoeDownCtx{
        .c = c,
        .L = L,
        .chosen = chosen,
        .wgts = wgts,
        .gq_all = gq_all,
        .gs_all = gs_all,
        .sh_gq = sh_gq,
        .sh_gs = sh_gs,
        .attn_out = attn_out,
        .sh_out = sh_out,
        .moe_out = moe_out,
        .res_nort = res_nort,
        .res_full = res_full,
    };
    const total_dn_blks = (c.d_model + 15) / 16;
    if (llm.pool) |p| {
        var ptok = llm.PTokenCtx{ .ctx = @ptrCast(&dn_ctx), .work = &moeDownWork, .n = total_dn_blks };
        var job = llm.MatvecJob{ .out = &[_]f32{}, .w = dummy_tensor, .x = &[_]f32{}, .ptoken = &ptok };
        p.run(p.ctx, &job);
    } else {
        for (0..total_dn_blks) |b| moeDownWork(@ptrCast(&dn_ctx), b);
    }

    if (trace) |t| for (0..c.n_expert_used) |k| {
        t.router_top[k] = chosen[k];
    };
}

const MlaHeadCtx = struct {
    c: Config,
    L: Layer,
    il: usize,
    pos: usize,
    seq: usize = 1,
    kq_scale: f32,
    q: []const f32,
    gate: []const f32 = &[_]f32{},
    kcache: []const f32,
    qabs: []f32,
    pregate: []f32,
    pg_xq: []i8 = &[_]i8{},
    pg_xs: []f32 = &[_]f32{},
    fuse_gate_quant: bool = false,
    scores_all: []f32,
    score_stride: usize,
};

fn mlaHeadWork(raw_ctx: ?*anyopaque, h: usize) void {
    const m: *const MlaHeadCtx = @ptrCast(@alignCast(raw_ctx));
    const nh = m.c.n_head;
    const hk = m.c.key_mla;
    const rope = m.c.rope_dim;
    const nope = hk - rope;
    const lora = m.c.kv_lora;
    const hv = m.c.val_mla;
    const key = m.c.key_len;
    const w_kb = sub(m.L.attn_k_b, h, lora);
    const w_vb = sub(m.L.attn_v_b, h, hv);
    const scores_buf = m.scores_all[h * m.score_stride ..];
    const V16 = @Vector(16, f32);

    for (0..m.seq) |t| {
        const pos_t = m.pos + t;
        const q_t = m.q[t * nh * hk ..];
        const qabs_h = m.qabs[(t * nh + h) * lora ..][0..lora];
        const q_nope_h = q_t[h * hk ..][0..nope];
        const q_pe_h = q_t[h * hk + nope ..][0..rope];
        llm.matvecLocal(qabs_h, w_kb, q_nope_h);

        var qcur_h: [544]f32 align(64) = undefined;
        @memcpy(qcur_h[0..lora], qabs_h);
        @memcpy(qcur_h[lora..key], q_pe_h);

        const scores = scores_buf[0 .. pos_t + 1];
        var mx: f32 = -3.4e38;
        for (0..pos_t + 1) |j| {
            const kj = m.kcache[(m.il * m.c.ctx + j) * key ..][0..key];
            var acc0: V16 = @splat(0);
            var acc1: V16 = @splat(0);
            var e: usize = 0;
            while (e + 32 <= key) : (e += 32) {
                const q0: V16 = qcur_h[e..][0..16].*;
                const k0: V16 = kj[e..][0..16].*;
                const q1: V16 = qcur_h[e + 16 ..][0..16].*;
                const k1: V16 = kj[e + 16 ..][0..16].*;
                acc0 += q0 * k0;
                acc1 += q1 * k1;
            }
            var dp: f32 = @reduce(.Add, acc0 + acc1);
            while (e < key) : (e += 1) dp += qcur_h[e] * kj[e];
            scores[j] = dp * m.kq_scale;
            mx = @max(mx, scores[j]);
        }
        var smu: f32 = 0;
        for (0..pos_t + 1) |j| {
            scores[j] = llm.fastExp(scores[j] - mx);
            smu += scores[j];
        }
        const inv_smu = if (smu > 1e-12) 1.0 / smu else 0.0;
        var attv_h: [512]f32 align(64) = [_]f32{0} ** 512;
        for (0..pos_t + 1) |j| {
            const vj = m.kcache[(m.il * m.c.ctx + j) * key ..][0..lora];
            const wj: V16 = @splat(scores[j] * inv_smu);
            var e: usize = 0;
            while (e + 16 <= lora) : (e += 16) {
                const av: V16 = attv_h[e..][0..16].*;
                const vv: V16 = vj[e..][0..16].*;
                attv_h[e..][0..16].* = av + wj * vv;
            }
        }
        const pg_h = m.pregate[(t * nh + h) * hv ..][0..hv];
        llm.matvecLocal(pg_h, w_vb, attv_h[0..lora]);
        if (m.fuse_gate_quant) {
            const g_h = m.gate[(t * nh + h) * hv ..][0..hv];
            for (0..hv) |i| pg_h[i] *= sigmoid(g_h[i]);
            llm.quantizeQ8_0(pg_h, m.pg_xq[(t * nh + h) * hv ..][0..hv], m.pg_xs[(t * nh + h) * (hv / 32) ..][0 .. hv / 32]);
        }
    }
}

const dummy_tensor = llm.Tensor{ .typ = .f32, .ne0 = 0, .ne1 = 0, .data = &[_]u8{} };

pub const Session = struct {
    w: *const Weights,
    kcache: []f32, // [n_layer * ctx * key_len]; K = kv_cmpr_norm(512)++k_pe(32), V = first 512
    logits: []f32,

    pub fn init(alloc: std.mem.Allocator, w: *const Weights) !Session {
        const c = w.cfg;
        return .{
            .w = w,
            .kcache = try alloc.alloc(f32, c.n_layer * c.ctx * c.key_len),
            .logits = try alloc.alloc(f32, c.vocab),
        };
    }

    pub fn forward(self: *Session, A: std.mem.Allocator, token: u32, pos: usize, trace: ?*Trace) !void {
        return self.forwardEx(A, token, pos, trace, true);
    }

    pub fn forwardEx(self: *Session, A: std.mem.Allocator, token: u32, pos: usize, trace: ?*Trace, compute_logits: bool) !void {
        const w = self.w;
        const c = w.cfg;
        const d = c.d_model;
        const nh = c.n_head;
        const hk = c.key_mla;
        const rope = c.rope_dim;
        const nope = hk - rope;
        const lora = c.kv_lora;
        const hv = c.val_mla;
        const key = c.key_len;

        const x = try A.alloc(f32, d);
        const an = try A.alloc(f32, d);
        const q = try A.alloc(f32, nh * hk);
        const gate = try A.alloc(f32, nh * hv);
        const kvpe = try A.alloc(f32, key);
        const kvn = try A.alloc(f32, lora);
        const qabs = try A.alloc(f32, nh * lora);
        const pregate = try A.alloc(f32, nh * hv);
        const cur = try A.alloc(f32, d);
        const res_full = try A.alloc(f32, d);
        const res_nort = try A.alloc(f32, d);
        const fin = try A.alloc(f32, d);
        const attn_out = try A.alloc(f32, d);
        const moe = try A.alloc(f32, d);
        const sh = try A.alloc(f32, d);
        const score_stride = pos + 2;
        const scores_all = try A.alloc(f32, nh * score_stride);

        var act_xq: [2048]i8 align(64) = undefined;
        var act_xs: [64]f32 align(64) = undefined;
        var rope_cos: [16]f32 align(64) = undefined;
        var rope_sin: [16]f32 align(64) = undefined;
        ropePrecompute(pos, c, &rope_cos, &rope_sin);
        const half_rope = rope / 2;

        llm.dequantRow(w.token_embd, token, x);
        if (trace) |t| t.embd = sumf(x);
        @memcpy(res_full, x);
        @memcpy(res_nort, x);

        const kq_scale = kqScale(c);
        const gate_blks = (nh * hv + 15) / 16;
        const q_blks = (nh * hk + 15) / 16;
        const kv_blks = (key + 15) / 16;
        const total_aproj_blks = gate_blks + q_blks + kv_blks;
        const fuse_gq = (trace == null);

        for (0..c.n_layer) |il| {
            const L = w.layers[il];
            rmsNorm(res_nort, L.attn_norm, c.eps, an);
            if (trace) |t| if (il == 0) {
                t.attn_in = sumf(an);
            };
            llm.quantizeQ8_0(an, act_xq[0..d], act_xs[0 .. d / 32]);
            var aproj_ctx = AttnProjCtx{
                .L = L,
                .xq = act_xq[0..d],
                .xs = act_xs[0 .. d / 32],
                .gate = gate,
                .q = q,
                .kvpe = kvpe,
                .gate_blks = gate_blks,
                .q_blks = q_blks,
                .kv_blks = kv_blks,
                .seq = 1,
            };
            if (llm.pool) |p| {
                var ptok = llm.PTokenCtx{ .ctx = @ptrCast(&aproj_ctx), .work = &attnProjWork, .n = total_aproj_blks };
                var job = llm.MatvecJob{ .out = &[_]f32{}, .w = dummy_tensor, .x = &[_]f32{}, .ptoken = &ptok };
                p.run(p.ctx, &job);
            } else {
                for (0..total_aproj_blks) |b| attnProjWork(@ptrCast(&aproj_ctx), b);
            }
            const kpe = kvpe[lora..key];
            for (0..nh) |h| ropeApply(q[h * hk + nope ..][0..rope], pos, &rope_cos, &rope_sin, half_rope);
            ropeApply(kpe, pos, &rope_cos, &rope_sin, half_rope);
            rmsNorm(kvpe[0..lora], L.attn_kv_a_norm, c.eps, kvn);

            const koff = (il * c.ctx + pos) * key;
            @memcpy(self.kcache[koff..][0..lora], kvn);
            @memcpy(self.kcache[koff + lora ..][0..rope], kpe);

            var mla_ctx = MlaHeadCtx{
                .c = c,
                .L = L,
                .il = il,
                .pos = pos,
                .seq = 1,
                .kq_scale = kq_scale,
                .q = q,
                .gate = gate,
                .kcache = self.kcache,
                .qabs = qabs,
                .pregate = pregate,
                .pg_xq = act_xq[0..d],
                .pg_xs = act_xs[0 .. d / 32],
                .fuse_gate_quant = fuse_gq,
                .scores_all = scores_all,
                .score_stride = score_stride,
            };
            if (llm.pool) |p| {
                var ptok = llm.PTokenCtx{ .ctx = @ptrCast(&mla_ctx), .work = &mlaHeadWork, .n = nh };
                var job = llm.MatvecJob{ .out = &[_]f32{}, .w = dummy_tensor, .x = &[_]f32{}, .ptoken = &ptok };
                p.run(p.ctx, &job);
            } else {
                for (0..nh) |h| mlaHeadWork(@ptrCast(&mla_ctx), h);
            }

            if (fuse_gq) {
                llm.matvecPreQuantQ8(cur, L.attn_output, pregate, act_xq[0..d], act_xs[0 .. d / 32]);
            } else {
                if (trace) |t| if (il == 0) {
                    var qn: f64 = 0;
                    var qp: f64 = 0;
                    for (0..nh) |h| {
                        qn += sumf(q[h * hk ..][0..nope]);
                        qp += sumf(q[h * hk + nope ..][0..rope]);
                    }
                    t.q_nope = qn;
                    t.q_pe = qp;
                    t.kv_cmpr_norm = sumf(kvn);
                    t.q_absorbed = sumf(qabs);
                    t.attn_out_pregate = sumf(pregate);
                };
                for (0..nh * hv) |i| pregate[i] *= sigmoid(gate[i]);
                if (trace) |t| if (il == 0) {
                    t.attn_gated = sumf(pregate);
                };
                llm.matvec(cur, L.attn_output, pregate);
            }
            if (trace) |t| if (il == 0) {
                t.attn_o_proj = sumf(cur);
            };
            for (0..d) |i| attn_out[i] = cur[i] + res_full[i];
            if (trace) |t| if (il == 0) {
                t.attn_res = sumf(attn_out);
            };
            rmsNorm(res_full, L.ffn_norm, c.eps, fin);
            llm.quantizeQ8_0(fin, act_xq[0..d], act_xs[0 .. d / 32]);
            if (!c.isMoe(il)) {
                ffnSwigluPreQuant(A, fin, act_xq[0..d], act_xs[0 .. d / 32], L.ffn_gate.?, L.ffn_up.?, L.ffn_down.?, cur);
                if (trace) |t| if (il == 0) {
                    t.ffn_out = sumf(cur);
                };
                for (0..d) |i| res_full[i] = attn_out[i] + cur[i];
                @memcpy(res_nort, res_full);
            } else {
                moeFfnCombined(A, c, L, fin, act_xq[0..d], act_xs[0 .. d / 32], attn_out, sh, moe, res_nort, res_full, if (il == 1) trace else null);
                if (trace) |t| if (il == 1) {
                    t.ffn_shexp = sumf(sh);
                    t.moe_out = sumf(moe);
                };
            }
            if (trace) |t| if (il == 1) {
                t.res_full = sumf(res_full);
            };
        }
        if (compute_logits or trace != null) {
            rmsNorm(res_full, w.output_norm, c.eps, cur);
            llm.matvec(self.logits, w.output, cur);
        }
    }

    /// Layer-Resident L3-Hot Batched Prefill (`seq <= 16` tokens).
    /// Outer loop is `for (0..c.n_layer) |il|` so each layer's MLA projections (`attn_gate`, `attn_q`,
    /// `attn_kv_a_mqa`, `attn_output`) are batched with `seq` and each layer's Shared Expert (`19.3 MB`)
    /// + Hot Routed Experts (`3.375 MB` each) stay resident in the `64 MB` L3 cache across the token batch.
    pub fn forwardBatch(self: *Session, A: std.mem.Allocator, tokens: []const u32, pos0: usize, compute_last_logits: bool) !void {
        const seq = tokens.len;
        if (seq == 0) return;
        if (seq == 1) return self.forwardEx(A, tokens[0], pos0, null, compute_last_logits);

        const w = self.w;
        const c = w.cfg;
        const d = c.d_model;
        const nb_d = d / 32;
        const nh = c.n_head;
        const hk = c.key_mla;
        const rope = c.rope_dim;
        const half_rope = rope / 2;
        const nope = hk - rope;
        const lora = c.kv_lora;
        const hv = c.val_mla;
        const key = c.key_len;

        const an = try A.alloc(f32, seq * d);
        const q = try A.alloc(f32, seq * nh * hk);
        const gate = try A.alloc(f32, seq * nh * hv);
        const kvpe = try A.alloc(f32, seq * key);
        const kvn = try A.alloc(f32, lora);
        const qabs = try A.alloc(f32, seq * nh * lora);
        const pregate = try A.alloc(f32, seq * nh * hv);
        const cur = try A.alloc(f32, seq * d);
        const res_full = try A.alloc(f32, seq * d);
        const res_nort = try A.alloc(f32, seq * d);
        const fin = try A.alloc(f32, seq * d);
        const attn_out = try A.alloc(f32, seq * d);
        const moe = try A.alloc(f32, d);
        const sh = try A.alloc(f32, d);
        const score_stride = pos0 + seq + 2;
        const scores_all = try A.alloc(f32, nh * score_stride);
        const act_xq = try A.alloc(i8, seq * d);
        const act_xs = try A.alloc(f32, seq * nb_d);

        var rope_cos: [16][16]f32 align(64) = undefined;
        var rope_sin: [16][16]f32 align(64) = undefined;
        for (0..seq) |t| {
            ropePrecompute(pos0 + t, c, &rope_cos[t], &rope_sin[t]);
            const rf_t = res_full[t * d ..][0..d];
            llm.dequantRow(w.token_embd, tokens[t], rf_t);
            @memcpy(res_nort[t * d ..][0..d], rf_t);
        }

        const kq_scale = kqScale(c);
        const gate_blks = (nh * hv + 15) / 16;
        const q_blks = (nh * hk + 15) / 16;
        const kv_blks = (key + 15) / 16;
        const total_aproj_blks = gate_blks + q_blks + kv_blks;

        for (0..c.n_layer) |il| {
            const L = w.layers[il];
            for (0..seq) |t| {
                const rn_t = res_nort[t * d ..][0..d];
                const an_t = an[t * d ..][0..d];
                rmsNorm(rn_t, L.attn_norm, c.eps, an_t);
                llm.quantizeQ8_0(an_t, act_xq[t * d ..][0..d], act_xs[t * nb_d ..][0..nb_d]);
            }

            var aproj_ctx = AttnProjCtx{
                .L = L,
                .xq = act_xq,
                .xs = act_xs,
                .gate = gate,
                .q = q,
                .kvpe = kvpe,
                .gate_blks = gate_blks,
                .q_blks = q_blks,
                .kv_blks = kv_blks,
                .seq = seq,
            };
            if (llm.pool) |p| {
                var ptok = llm.PTokenCtx{ .ctx = @ptrCast(&aproj_ctx), .work = &attnProjWork, .n = total_aproj_blks };
                var job = llm.MatvecJob{ .out = &[_]f32{}, .w = dummy_tensor, .x = &[_]f32{}, .ptoken = &ptok };
                p.run(p.ctx, &job);
            } else {
                for (0..total_aproj_blks) |b| attnProjWork(@ptrCast(&aproj_ctx), b);
            }

            for (0..seq) |t| {
                const pos_t = pos0 + t;
                const q_t = q[t * nh * hk ..][0 .. nh * hk];
                const kvpe_t = kvpe[t * key ..][0..key];
                const kpe_t = kvpe_t[lora..key];
                for (0..nh) |h| ropeApply(q_t[h * hk + nope ..][0..rope], pos_t, &rope_cos[t], &rope_sin[t], half_rope);
                ropeApply(kpe_t, pos_t, &rope_cos[t], &rope_sin[t], half_rope);
                rmsNorm(kvpe_t[0..lora], L.attn_kv_a_norm, c.eps, kvn);

                const koff = (il * c.ctx + pos_t) * key;
                @memcpy(self.kcache[koff..][0..lora], kvn);
                @memcpy(self.kcache[koff + lora ..][0..rope], kpe_t);
            }

            var mla_ctx = MlaHeadCtx{
                .c = c,
                .L = L,
                .il = il,
                .pos = pos0,
                .seq = seq,
                .kq_scale = kq_scale,
                .q = q,
                .gate = gate,
                .kcache = self.kcache,
                .qabs = qabs,
                .pregate = pregate,
                .pg_xq = act_xq,
                .pg_xs = act_xs,
                .fuse_gate_quant = true,
                .scores_all = scores_all,
                .score_stride = score_stride,
            };
            if (llm.pool) |p| {
                var ptok = llm.PTokenCtx{ .ctx = @ptrCast(&mla_ctx), .work = &mlaHeadWork, .n = nh };
                var job = llm.MatvecJob{ .out = &[_]f32{}, .w = dummy_tensor, .x = &[_]f32{}, .ptoken = &ptok };
                p.run(p.ctx, &job);
            } else {
                for (0..nh) |h| mlaHeadWork(@ptrCast(&mla_ctx), h);
            }

            llm.matvecPreQuantQ8Seq(cur, L.attn_output, pregate, act_xq, act_xs, seq);

            for (0..seq) |t| {
                const cur_t = cur[t * d ..][0..d];
                const rf_t = res_full[t * d ..][0..d];
                const ao_t = attn_out[t * d ..][0..d];
                const fin_t = fin[t * d ..][0..d];
                for (0..d) |i| ao_t[i] = cur_t[i] + rf_t[i];
                rmsNorm(rf_t, L.ffn_norm, c.eps, fin_t);
                llm.quantizeQ8_0(fin_t, act_xq[t * d ..][0..d], act_xs[t * nb_d ..][0..nb_d]);
            }

            if (!c.isMoe(il)) {
                for (0..seq) |t| {
                    const fin_t = fin[t * d ..][0..d];
                    const cur_t = cur[t * d ..][0..d];
                    const ao_t = attn_out[t * d ..][0..d];
                    const rf_t = res_full[t * d ..][0..d];
                    const rn_t = res_nort[t * d ..][0..d];
                    ffnSwigluPreQuant(A, fin_t, act_xq[t * d ..][0..d], act_xs[t * nb_d ..][0..nb_d], L.ffn_gate.?, L.ffn_up.?, L.ffn_down.?, cur_t);
                    for (0..d) |i| rf_t[i] = ao_t[i] + cur_t[i];
                    @memcpy(rn_t, rf_t);
                }
            } else {
                for (0..seq) |t| {
                    const fin_t = fin[t * d ..][0..d];
                    const ao_t = attn_out[t * d ..][0..d];
                    const rf_t = res_full[t * d ..][0..d];
                    const rn_t = res_nort[t * d ..][0..d];
                    moeFfnCombined(A, c, L, fin_t, act_xq[t * d ..][0..d], act_xs[t * nb_d ..][0..nb_d], ao_t, sh, moe, rn_t, rf_t, null);
                }
            }
        }
        if (compute_last_logits) {
            const last_rf = res_full[(seq - 1) * d ..][0..d];
            rmsNorm(last_rf, w.output_norm, c.eps, cur[0..d]);
            llm.matvec(self.logits, w.output, cur[0..d]);
        }
    }

    /// Autoregressive decode. `arena` is reset per token (forward allocs its working set per call).
    pub fn generate(self: *Session, arena: *std.heap.ArenaAllocator, tok: *const bpe.Tokenizer, prompt: []const u8, max_new: usize, temperature: f32, seed: u64, emit: *const fn ([]const u8) void) !void {
        var ids: [4096]u32 = undefined;
        const n = tok.encode(prompt, &ids);
        if (n == 0) return;
        var rng = seed ^ 0x9E3779B97F4A7C15;
        var pos: usize = 0;
        while (pos < n) {
            const batch_end = @min(n, pos + 16);
            _ = arena.reset(.retain_capacity);
            try self.forwardBatch(arena.allocator(), ids[pos..batch_end], pos, batch_end == n);
            pos = batch_end;
        }
        var produced: usize = 0;
        while (produced < max_new) {
            const next = llm.sample(self.logits, temperature, &rng);
            if (tok.isEndOfGeneration(next)) break;
            var tb: [256]u8 = undefined;
            const wlen = tok.decodeToken(next, &tb);
            if (wlen > 0) emit(tb[0..wlen]);
            produced += 1;
            _ = arena.reset(.retain_capacity);
            try self.forwardEx(arena.allocator(), next, pos, null, true);
            pos += 1;
        }
    }
};

// --- Ring-0 subsystem singleton (mirrors tier2.zig): owns the loaded Weights + Session +
//     tokenizer on a durable allocator, plus a per-token working arena. Decode is async at
//     per-token granularity — one full forward per genStep, driven by the main loop's
//     tickGenerate so the HTTP server + watchdog stay live between tokens. ---

pub var ready: bool = false;
pub var status_msg: []const u8 = "not loaded";
pub var blob_bytes: usize = 0;
pub var blob_slice: []const u8 = &.{};
pub var last_tokens: usize = 0;
pub var last_ms: u64 = 0;
pub var meta_buf: []u8 = &.{};
pub var weight_buf: []u8 = &.{};
pub var active_slot: ?u8 = null;
pub var last_load_ms: u64 = 0;

const CTX_CAP = 2048; // bound the latent-KV cache (27*2048*544*f32 ~ 122 MB) vs the 32k trained ctx

var weights: Weights = undefined;
var session: Session = undefined;
var tokenizer: bpe.Tokenizer = undefined;
var work_fba: std.heap.FixedBufferAllocator = undefined;

pub fn unload() void {
    ready = false;
    status_msg = "unloaded";
    active_slot = null;
}

/// Parse the Instella GGUF and allocate session + tokenizer. `alloc` must be durable (UEFI pages).
pub fn initFromBlob(alloc: std.mem.Allocator, blob: []const u8) void {
    weights = Weights.load(alloc, blob) catch |err| {
        status_msg = @errorName(err);
        return;
    };
    if (weights.cfg.ctx > CTX_CAP) weights.cfg.ctx = CTX_CAP; // bound kcache before Session.init
    tokenizer = loadTokenizer(alloc, &weights.g) catch |err| {
        status_msg = @errorName(err);
        return;
    };
    session = Session.init(alloc, &weights) catch |err| {
        status_msg = @errorName(err);
        return;
    };
    const work_slice = alloc.alloc(u8, 16 * 1024 * 1024) catch |err| {
        status_msg = @errorName(err);
        return;
    };
    work_fba = std.heap.FixedBufferAllocator.init(work_slice);
    blob_bytes = blob.len;
    blob_slice = blob;
    ready = true;
    status_msg = "ready";
}

const Gen = struct {
    active: bool = false,
    ids: [4096]u32 = undefined,
    n_prompt: usize = 0,
    pos: usize = 0,
    produced: usize = 0,
    max_new: usize = 0,
    temp: f32 = 0,
    rng: u64 = 0,
    phase: enum { prefill, decode } = .prefill,
    t0: u64 = 0,
};
var gen: Gen = .{};
var gen_text: [12288]u8 = undefined;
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

fn genFinish() void {
    gen.active = false;
    last_tokens = gen.produced;
    last_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% gen.t0;
}

/// Begin a streamed generation. Returns false if not ready / empty prompt.
pub fn genStart(prompt: []const u8, max_new: usize, temperature: f32, seed: u64) bool {
    if (!ready) return false;
    gen = .{};
    gen.n_prompt = tokenizer.encode(prompt, &gen.ids);
    if (gen.n_prompt == 0) return false;
    gen.max_new = max_new;
    gen.temp = temperature;
    gen.rng = seed ^ 0x9E3779B97F4A7C15;
    gen.phase = .prefill;
    gen.pos = 0;
    gen.t0 = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
    gen_text_len = 0;
    gen.active = true;
    return true;
}

/// Advance generation by one full-token forward. Returns a token's decoded text when one is
/// produced this call, else null. When the run finishes, genActive() goes false.
pub fn genStep(out: []u8) ?[]const u8 {
    if (!gen.active) return null;
    work_fba.reset();
    if (gen.phase == .prefill) {
        const batch_end = @min(gen.n_prompt, gen.pos + 16);
        session.forwardBatch(work_fba.allocator(), gen.ids[gen.pos..batch_end], gen.pos, batch_end == gen.n_prompt) catch {
            genFinish();
            return null;
        };
        gen.pos = batch_end;
        if (gen.pos < gen.n_prompt) return null; // more prompt tokens to prefill
        gen.phase = .decode; // last prompt token's logits are ready; sample on the next tick
        gen.t0 = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
        return null;
    }
    // decode: logits from the previous forward are current — sample the next token.
    const next = llm.sample(session.logits, gen.temp, &gen.rng);
    if (llm.stop_requested or tokenizer.isEndOfGeneration(next) or gen.produced >= gen.max_new) {
        genFinish();
        return null;
    }
    const wlen = tokenizer.decodeToken(next, out);
    if (wlen > 0) {
        const room = @min(wlen, gen_text.len - gen_text_len);
        @memcpy(gen_text[gen_text_len..][0..room], out[0..room]);
        gen_text_len += room;
    }
    gen.produced += 1;
    work_fba.reset();
    session.forwardEx(work_fba.allocator(), next, gen.pos, null, true) catch {
        genFinish();
        return null;
    };
    gen.pos += 1;
    last_tokens = gen.produced;
    return if (wlen > 0) out[0..wlen] else null;
}

/// Synchronous generation for REST endpoints (mirrors tier2.zig).
pub fn generate(prompt: []const u8, max_new: usize, temperature: f32, seed: u64, emit: *const fn ([]const u8) void, yield_fn: *const fn () void) !void {
    if (!ready) return error.NotReady;
    llm.stop_requested = false;
    var ids: [4096]u32 = undefined;
    const n = tokenizer.encode(prompt, &ids);
    if (n == 0) return error.EmptyPrompt;
    var rng = seed ^ 0x9E3779B97F4A7C15;
    var pos: usize = 0;
    while (pos < n) {
        if (llm.stop_requested) break;
        const batch_end = @min(n, pos + 16);
        work_fba.reset();
        try session.forwardBatch(work_fba.allocator(), ids[pos..batch_end], pos, batch_end == n);
        pos = batch_end;
        yield_fn();
    }
    const decode_t0 = @import("cpuid.zig").CpuFeatures.getMonotonicMs();
    var produced: usize = 0;
    while (produced < max_new) {
        const next = llm.sample(session.logits, temperature, &rng);
        if (llm.stop_requested or tokenizer.isEndOfGeneration(next)) break;
        var tb: [256]u8 = undefined;
        const wlen = tokenizer.decodeToken(next, &tb);
        if (wlen > 0) emit(tb[0..wlen]);
        if (llm.stop_requested) break;
        produced += 1;
        work_fba.reset();
        try session.forwardEx(work_fba.allocator(), next, pos, null, true);
        pos += 1;
        yield_fn();
    }
    last_tokens = produced;
    last_ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs() -% decode_t0;
}

pub fn writeStatus(w: *std.Io.Writer) void {
    if (ready) {
        w.print("{{\"ready\":true,\"status\":\"ready\",\"model\":\"instella-moe\",\"arch\":\"{s}\",\"model_bytes\":{d},\"n_layer\":{d},\"ctx\":{d},\"vocab\":{d},\"n_expert\":{d},\"last_tokens\":{d},\"last_ms\":{d},\"tok_per_s\":{d:.2},\"parallel\":{}", .{
            ARCH,        blob_bytes, weights.cfg.n_layer,                                                                                      weights.cfg.ctx,  weights.cfg.vocab, weights.cfg.n_expert,
            last_tokens, last_ms,    if (last_ms > 0) @as(f64, @floatFromInt(last_tokens)) * 1000.0 / @as(f64, @floatFromInt(last_ms)) else 0, llm.pool != null,
        }) catch {};
        w.print(",\"generating\":{},\"gen_tokens\":{d},\"text\":{f}}}", .{ gen.active, gen.produced, std.json.fmt(gen_text[0..gen_text_len], .{}) }) catch {};
    } else {
        w.print("{{\"ready\":false,\"status\":\"{s}\"}}", .{status_msg}) catch {};
    }
}

pub fn verifyBatchEquivalence(alloc: std.mem.Allocator) !void {
    const c = Config{
        .n_layer = 2,
        .dense_layers = 1,
        .d_model = 64,
        .n_head = 2,
        .n_kv = 1,
        .kv_lora = 32,
        .key_len = 64,
        .key_mla = 64,
        .val_mla = 32,
        .val_len = 32,
        .rope_dim = 32,
        .n_expert = 4,
        .n_expert_used = 2,
        .n_shared = 1,
        .expert_ff = 64,
        .dense_ff = 64,
        .shexp_ff = 64,
        .vocab = 32,
        .ctx = 16,
    };

    const makeF32 = struct {
        fn f(a: std.mem.Allocator, ne0: usize, ne1: usize, seed_v: u32) !llm.Tensor {
            const bytes = try a.alloc(u8, ne0 * ne1 * 4);
            const slice = std.mem.bytesAsSlice(f32, bytes);
            for (slice, 0..) |*v, idx| {
                const h = (@as(u32, @truncate(idx)) *% 2654435761) ^ seed_v;
                v.* = (@as(f32, @floatFromInt(h & 0xFF)) - 128.0) * 0.002;
            }
            return .{ .typ = .f32, .ne0 = ne0, .ne1 = ne1, .data = bytes };
        }
    }.f;

    const makeQ8 = struct {
        fn f(a: std.mem.Allocator, ne0: usize, ne1: usize, seed_v: u32) !llm.Tensor {
            const nb = ne0 / 32;
            const bytes = try a.alloc(u8, ne1 * nb * 34);
            var idx: usize = 0;
            for (0..ne1 * nb) |blk| {
                const scale: f16 = 0.01;
                std.mem.writeInt(u16, bytes[blk * 34 ..][0..2], @bitCast(scale), .little);
                for (0..32) |j| {
                    const h = (@as(u32, @truncate(idx)) *% 2654435761) ^ seed_v;
                    bytes[blk * 34 + 2 + j] = @bitCast(@as(i8, @intCast(@as(i32, @intCast(h & 0x1F)) - 16)));
                    idx += 1;
                }
            }
            return .{ .typ = .q8_0, .ne0 = ne0, .ne1 = ne1, .data = bytes };
        }
    }.f;

    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const ta = arena.allocator();

    var w = Weights{
        .g = undefined,
        .cfg = c,
        .token_embd = try makeQ8(ta, c.d_model, c.vocab, 1),
        .output = try makeQ8(ta, c.d_model, c.vocab, 2),
        .output_norm = try makeF32(ta, c.d_model, 1, 3),
    };
    for (0..c.n_layer) |il| {
        const s: u32 = @intCast((il + 1) * 100);
        w.layers[il] = .{
            .attn_norm = try makeF32(ta, c.d_model, 1, s + 1),
            .attn_q = try makeQ8(ta, c.d_model, c.n_head * c.key_mla, s + 2),
            .attn_kv_a_mqa = try makeQ8(ta, c.d_model, c.key_len, s + 3),
            .attn_kv_a_norm = try makeF32(ta, c.kv_lora, 1, s + 4),
            .attn_k_b = try makeQ8(ta, c.key_mla - c.rope_dim, c.kv_lora * c.n_head, s + 5),
            .attn_v_b = try makeQ8(ta, c.kv_lora, c.val_mla * c.n_head, s + 6),
            .attn_gate = try makeQ8(ta, c.d_model, c.n_head * c.val_mla, s + 7),
            .attn_output = try makeQ8(ta, c.n_head * c.val_mla, c.d_model, s + 8),
            .ffn_norm = try makeF32(ta, c.d_model, 1, s + 9),
        };
        if (!c.isMoe(il)) {
            w.layers[il].ffn_gate = try makeQ8(ta, c.d_model, c.dense_ff, s + 10);
            w.layers[il].ffn_up = try makeQ8(ta, c.d_model, c.dense_ff, s + 11);
            w.layers[il].ffn_down = try makeQ8(ta, c.dense_ff, c.d_model, s + 12);
        } else {
            w.layers[il].ffn_gate_inp = try makeF32(ta, c.d_model, c.n_expert, s + 13);
            w.layers[il].exp_probs_b = try makeF32(ta, c.n_expert, 1, s + 14);
            w.layers[il].ffn_gate_exps = try makeQ8(ta, c.d_model, c.expert_ff * c.n_expert, s + 15);
            w.layers[il].ffn_up_exps = try makeQ8(ta, c.d_model, c.expert_ff * c.n_expert, s + 16);
            w.layers[il].ffn_down_exps = try makeQ8(ta, c.expert_ff, c.d_model * c.n_expert, s + 17);
            w.layers[il].ffn_gate_shexp = try makeQ8(ta, c.d_model, c.shexp_ff, s + 18);
            w.layers[il].ffn_up_shexp = try makeQ8(ta, c.d_model, c.shexp_ff, s + 19);
            w.layers[il].ffn_down_shexp = try makeQ8(ta, c.shexp_ff, c.d_model, s + 20);
        }
    }

    var sess_seq = try Session.init(ta, &w);
    var sess_bat = try Session.init(ta, &w);
    const work_buf = try ta.alloc(u8, 4 * 1024 * 1024);
    var fba = std.heap.FixedBufferAllocator.init(work_buf);

    const toks = [_]u32{ 3, 7, 11, 15, 2 };
    for (toks, 0..) |tok, pos| {
        fba.reset();
        try sess_seq.forwardEx(fba.allocator(), tok, pos, null, pos + 1 == toks.len);
    }

    fba.reset();
    try sess_bat.forwardBatch(fba.allocator(), &toks, 0, true);

    for (0..c.vocab) |i| {
        try std.testing.expectApproxEqAbs(sess_seq.logits[i], sess_bat.logits[i], 1e-4);
    }
}
