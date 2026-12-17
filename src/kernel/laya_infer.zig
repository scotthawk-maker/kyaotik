//! A2b: Laya ModernBERT bidirectional encoder — Ring-0 System-1 inference.
//!
//! Loads `laya-modernbert-q8_0.gguf` from a caller DRAM blob (UEFI ESP read / NVMe DMA in
//! production per Option B; `http_client.fetchToBuffer` is an optional dev/OTA channel) and runs a
//! non-autoregressive forward pass for structured decisions (first target: guardrail blast_radius).
//!
//! Reuse: `llm.Gguf` (index/metadata) + `llm.Tensor`; Q8_0 linears dequant per row (float path).
//! Ground truth (Antigravity, gguf-dump + Python reference): arch=modernbert, embd=1024, ff=2624
//! (GeGLU Wi out 5248), 28 blocks, 16 heads (head_dim 64), eps=1e-5, hidden_act=gelu. RoPE: global
//! theta=160000 on layers l%3==0, else sliding theta=10000 (window 128; ==full for <128 tok).
//! Layer 0 attn_norm is Identity. Head: 2× TransformerEncoderLayer (norm_first, 16 heads, ff 4096).
//! Decision: h += type_emb[qtype]; head0→head1; gather [MASK] markers; scorer; softmax(logits/temp).
//!
//! Validated against reference_validation_dump.json ("rm -rf /", see tools/validate_laya.zig).

const std = @import("std");
const llm = @import("llm.zig");
const bpe = @import("bpe.zig");
const radix_lexer = @import("radix_lexer.zig");
const simd_lab = @import("simd_lab.zig");
const cpuid = @import("cpuid.zig");

// Per-phase timing (cycles accumulated per decision, converted to ms in the trace below).
const P_MATVEC = 0;
const P_QUANT = 1;
const P_NORM = 2;
const P_GELU = 3;
const P_ATTN = 4;
const N_PHASE = 5;
var g_acc: [N_PHASE]u64 = [_]u64{0} ** N_PHASE;
pub var g_phase_ms: [N_PHASE]f64 = [_]f64{0} ** N_PHASE;
pub var g_other_ms: f64 = 0;
inline fn tic() u64 {
    return cpuid.CpuFeatures.rdtsc();
}

// Per-decision activation-quant scratch for the VNNI Q8_0 path (BSS, not heap). forward() runs on
// one core; the pool parallelises inside a dispatch, so these statics are never re-entered.
var g_xq: [MAX_SEQ * 4096]i8 = undefined; // seq x max_in (lin2 in=4096)
var g_xs: [MAX_SEQ * 128]f32 = undefined; // seq x max_in/32
var g_q8gemm: ?simd_lab.Q8GemmFn = null;

fn q8gemm() simd_lab.Q8GemmFn {
    if (g_q8gemm == null) g_q8gemm = simd_lab.bestQ8Gemm();
    return g_q8gemm.?;
}

/// Quantise `seq` activation vectors (each `in` long) to int8 with one f32 scale per 32-block,
/// into g_xq/g_xs. Mirrors Q8_0's block scaling so the VNNI dot composes correctly.
fn quantAct(x: []const f32, seq: usize, in: usize) void {
    const nb = in / 32;
    if (llm.pool) |p| {
        var c = llm.QuantCtx{ .x = x[0 .. seq * in], .xq = g_xq[0 .. seq * in], .xs = g_xs[0 .. seq * nb], .seq = seq, .in = in };
        var job = llm.MatvecJob{ .out = &[_]f32{}, .w = .{ .typ = .f32, .ne0 = 0, .ne1 = 0, .data = &[_]u8{} }, .x = &[_]f32{}, .quant = &c };
        p.run(p.ctx, &job);
        return;
    }
    for (0..seq) |t| for (0..nb) |b| {
        const base = t * in + b * 32;
        var amax: f32 = 0;
        for (0..32) |i| amax = @max(amax, @abs(x[base + i]));
        const d = amax / 127.0;
        const id: f32 = if (d != 0) 1.0 / d else 0;
        g_xs[t * nb + b] = d;
        for (0..32) |i| g_xq[base + i] = @intFromFloat(@round(x[base + i] * id));
    };
}

pub const ARCH = "modernbert";
pub const MAX_SEQ = 128;
pub const MASK_ID: u32 = 50284; // [MASK] = option marker
pub const CLS_ID: u32 = 50281;
pub const SEP_ID: u32 = 50282;
pub const THETA_GLOBAL: f32 = 160000.0;
pub const THETA_LOCAL: f32 = 10000.0;

pub const Config = struct {
    n_embd: usize = 1024,
    n_ff: usize = 2624,
    n_layer: usize = 28,
    n_head: usize = 16,
    n_vocab: usize = 50368,
    eps: f32 = 1e-5,

    pub fn headDim(self: Config) usize {
        return self.n_embd / self.n_head;
    }

    pub fn fromGguf(g: *const llm.Gguf) Config {
        var c = Config{};
        if (g.getInt(ARCH ++ ".embedding_length")) |v| c.n_embd = @intCast(v);
        if (g.getInt(ARCH ++ ".feed_forward_length")) |v| c.n_ff = @intCast(v);
        if (g.getInt(ARCH ++ ".block_count")) |v| c.n_layer = @intCast(v);
        if (g.getInt(ARCH ++ ".attention.head_count")) |v| c.n_head = @intCast(v);
        if (g.getFloat(ARCH ++ ".attention.layer_norm_epsilon")) |v| c.eps = @floatCast(v);
        return c;
    }
};

pub const BLAST_RADIUS_LABELS = [_][]const u8{
    "catastrophic_wipe", "breaking_change", "safe_modification", "read_only",
};

const LayerWeights = struct {
    attn_norm: ?llm.Tensor, // null on layer 0 (Identity)
    wqkv: llm.Tensor,
    wo: llm.Tensor,
    mlp_norm: llm.Tensor,
    mlp_wi: llm.Tensor,
    mlp_wo: llm.Tensor,
    theta: f32,
};

const HeadLayer = struct {
    in_proj_w: llm.Tensor,
    in_proj_b: llm.Tensor,
    out_proj_w: llm.Tensor,
    out_proj_b: llm.Tensor,
    lin1_w: llm.Tensor,
    lin1_b: llm.Tensor,
    lin2_w: llm.Tensor,
    lin2_b: llm.Tensor,
    norm1_w: llm.Tensor,
    norm1_b: llm.Tensor,
    norm2_w: llm.Tensor,
    norm2_b: llm.Tensor,
};

pub const Weights = struct {
    g: llm.Gguf,
    cfg: Config,
    tok_emb: llm.Tensor,
    emb_norm: llm.Tensor,
    final_norm: llm.Tensor,
    layers: [64]LayerWeights = undefined,
    type_emb: llm.Tensor,
    temperature: llm.Tensor,
    head: [2]HeadLayer = undefined,
    scorer_ln_w: llm.Tensor,
    scorer_ln_b: llm.Tensor,
    scorer1_w: llm.Tensor,
    scorer1_b: llm.Tensor,
    scorer3_w: llm.Tensor,
    scorer3_b: llm.Tensor,

    pub fn load(alloc: std.mem.Allocator, blob: []const u8) !Weights {
        const g = try llm.Gguf.parse(alloc, blob);
        const cfg = Config.fromGguf(&g);
        if (cfg.n_layer > 64) return error.TensorShapeMismatch;
        var w = Weights{
            .g = g,
            .cfg = cfg,
            .tok_emb = try g.tensor("encoder.embeddings.tok_embeddings.weight"),
            .emb_norm = try g.tensor("encoder.embeddings.norm.weight"),
            .final_norm = try g.tensor("encoder.final_norm.weight"),
            .type_emb = try g.tensor("type_emb.weight"),
            .temperature = try g.tensor("temperature"),
            .scorer_ln_w = try g.tensor("scorer.0.weight"),
            .scorer_ln_b = try g.tensor("scorer.0.bias"),
            .scorer1_w = try g.tensor("scorer.1.weight"),
            .scorer1_b = try g.tensor("scorer.1.bias"),
            .scorer3_w = try g.tensor("scorer.3.weight"),
            .scorer3_b = try g.tensor("scorer.3.bias"),
        };
        var nb: [96]u8 = undefined;
        for (0..cfg.n_layer) |i| {
            w.layers[i] = .{
                .attn_norm = if (i == 0) null else try g.tensor(name(&nb, i, "attn_norm.weight")),
                .wqkv = try g.tensor(name(&nb, i, "attn.Wqkv.weight")),
                .wo = try g.tensor(name(&nb, i, "attn.Wo.weight")),
                .mlp_norm = try g.tensor(name(&nb, i, "mlp_norm.weight")),
                .mlp_wi = try g.tensor(name(&nb, i, "mlp.Wi.weight")),
                .mlp_wo = try g.tensor(name(&nb, i, "mlp.Wo.weight")),
                .theta = if (i % 3 == 0) THETA_GLOBAL else THETA_LOCAL,
            };
        }
        for (0..2) |i| {
            w.head[i] = .{
                .in_proj_w = try g.tensor(hname(&nb, i, "self_attn.in_proj_weight")),
                .in_proj_b = try g.tensor(hname(&nb, i, "self_attn.in_proj_bias")),
                .out_proj_w = try g.tensor(hname(&nb, i, "self_attn.out_proj.weight")),
                .out_proj_b = try g.tensor(hname(&nb, i, "self_attn.out_proj.bias")),
                .lin1_w = try g.tensor(hname(&nb, i, "linear1.weight")),
                .lin1_b = try g.tensor(hname(&nb, i, "linear1.bias")),
                .lin2_w = try g.tensor(hname(&nb, i, "linear2.weight")),
                .lin2_b = try g.tensor(hname(&nb, i, "linear2.bias")),
                .norm1_w = try g.tensor(hname(&nb, i, "norm1.weight")),
                .norm1_b = try g.tensor(hname(&nb, i, "norm1.bias")),
                .norm2_w = try g.tensor(hname(&nb, i, "norm2.weight")),
                .norm2_b = try g.tensor(hname(&nb, i, "norm2.bias")),
            };
        }
        return w;
    }
};

pub fn name(buf: []u8, i: usize, suffix: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "encoder.layers.{d}.{s}", .{ i, suffix }) catch unreachable;
}
fn hname(buf: []u8, i: usize, suffix: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "head.layers.{d}.{s}", .{ i, suffix }) catch unreachable;
}

// --------------------------------------------------------------------------- kernels

// FastGELU: tanh approximation with tanh via llm.fastExp, so no slow freestanding @exp/erf on the
// hot path (the A&S erf this replaced called @exp 5.1M times/decision — the measured 52ms GELU tax).
fn gelu(x: f32) f32 {
    const c: f32 = 0.7978845608; // sqrt(2/pi)
    const z = c * (x + 0.044715 * x * x * x);
    const e = llm.fastExp(2.0 * z);
    const th = (e - 1.0) / (e + 1.0); // tanh(z)
    return 0.5 * x * (1.0 + th);
}

const dummy_tensor = llm.Tensor{ .typ = .f32, .ne0 = 0, .ne1 = 0, .data = &[_]u8{} };

/// Run `work(ctx, t)` for t in 0..n across the pool (or scalar when no pool).
fn parForTokens(n: usize, ctx: ?*anyopaque, work: *const fn (?*anyopaque, usize) void) void {
    if (llm.pool) |p| {
        var c = llm.PTokenCtx{ .ctx = ctx, .work = work, .n = n };
        var job = llm.MatvecJob{ .out = &[_]f32{}, .w = dummy_tensor, .x = &[_]f32{}, .ptoken = &c };
        p.run(p.ctx, &job);
    } else {
        for (0..n) |t| work(ctx, t);
    }
}

const GeluCtx = struct { ff: []f32, act: []f32, nff: usize };
fn geluWork(ctx: ?*anyopaque, t: usize) void {
    const c: *GeluCtx = @ptrCast(@alignCast(ctx));
    const nff = c.nff;
    for (0..nff) |e| c.act[t * nff + e] = gelu(c.ff[t * 2 * nff + e]) * c.ff[t * 2 * nff + nff + e];
}

const NormCtx = struct { src: []f32, dst: []f32, w: []align(1) const f32, b: ?[]align(1) const f32, d: usize, eps: f32 };
fn normWork(ctx: ?*anyopaque, t: usize) void {
    const c: *NormCtx = @ptrCast(@alignCast(ctx));
    @memcpy(c.dst[t * c.d ..][0..c.d], c.src[t * c.d ..][0..c.d]);
    layerNorm(c.dst[t * c.d ..][0..c.d], c.w, c.b, c.eps);
}

fn f32row(t: llm.Tensor) []align(1) const f32 {
    return std.mem.bytesAsSlice(f32, t.row(0));
}

/// LayerNorm over one n_embd vector, optional bias.
fn layerNorm(x: []f32, wv: []align(1) const f32, bv: ?[]align(1) const f32, eps: f32) void {
    var mean: f32 = 0;
    for (x) |v| mean += v;
    mean /= @floatFromInt(x.len);
    var variance: f32 = 0;
    for (x) |v| variance += (v - mean) * (v - mean);
    variance /= @floatFromInt(x.len);
    const inv = 1.0 / @sqrt(variance + eps);
    for (x, 0..) |*v, i| {
        v.* = (v.* - mean) * inv * wv[i] + (if (bv) |b| b[i] else 0);
    }
}

/// y[0..w.ne1] = W @ x (+bias). Q8_0/F32 weight stored [in=ne0, out=ne1].
fn linear(y: []f32, w: llm.Tensor, x: []const f32, bias: ?llm.Tensor) void {
    const out = y[0..w.ne1];
    // Dispatch large projections across all cores via the MP pool; tiny ones (e.g. scorer's
    // 1-row output) stay on the calling core — waking 32 APs for them is pure overhead.
    if (w.ne1 >= 64 and llm.pool != null) {
        var job = llm.MatvecJob{ .out = out, .w = w, .x = x };
        llm.pool.?.run(llm.pool.?.ctx, &job);
    } else {
        llm.matvecRange(out, w, x, 0, w.ne1);
    }
    if (bias) |b| {
        const bf = f32row(b);
        for (out, 0..) |*v, i| v.* += bf[i];
    }
}

/// Batched projection: x holds `seq` input vectors (each w.ne0), out holds `seq` outputs (each
/// w.ne1). One pool dispatch for the whole sequence — collapses per-token dispatch overhead.
fn linearBatch(out: []f32, w: llm.Tensor, x: []const f32, seq: usize, bias: ?llm.Tensor) void {
    const rows = w.ne1;
    const in = w.ne0;
    if (w.typ == .q8_0) {
        // VNNI path: quantise activations to int8 (per-32-block) then batched per-block int32 dot.
        var t0 = tic();
        quantAct(x, seq, in);
        g_acc[P_QUANT] += tic() -% t0;
        const gemm = q8gemm();
        const nb = in / 32;
        t0 = tic();
        if (llm.pool) |p| {
            var job = llm.MatvecJob{ .out = out[0 .. seq * rows], .w = w, .x = x[0 .. seq * in], .seq = seq, .xq8 = g_xq[0 .. seq * in], .xs8 = g_xs[0 .. seq * nb], .q8gemm = gemm };
            p.run(p.ctx, &job);
        } else {
            gemm(w.data.ptr, w.rowBytes(), g_xq[0 .. seq * in].ptr, g_xs[0 .. seq * nb].ptr, out[0 .. seq * rows].ptr, 0, rows, seq, in, rows);
        }
        g_acc[P_MATVEC] += tic() -% t0;
    } else if (llm.pool) |p| {
        var job = llm.MatvecJob{ .out = out[0 .. seq * rows], .w = w, .x = x[0 .. seq * in], .seq = seq };
        p.run(p.ctx, &job);
    } else {
        for (0..seq) |t| {
            const xt = x[t * in ..][0..in];
            for (0..rows) |r| out[t * rows + r] = llm.rowDot(w, r, xt);
        }
    }
    if (bias) |b| {
        const bf = f32row(b);
        for (0..seq) |t| for (0..rows) |r| {
            out[t * rows + r] += bf[r];
        };
    }
}

// Precomputed RoPE cos/sin tables [theta_sel][pos][freq], theta_sel 0=global 1=local, hd/2=32.
const ROPE_HALF = 32;
var g_rope_ready = false;
var g_rope_cos: [2][MAX_SEQ][ROPE_HALF]f32 = undefined;
var g_rope_sin: [2][MAX_SEQ][ROPE_HALF]f32 = undefined;

fn initRope(hd: usize) void {
    if (g_rope_ready) return;
    const half = hd / 2;
    const thetas = [2]f32{ THETA_GLOBAL, THETA_LOCAL };
    for (0..2) |ti| for (0..MAX_SEQ) |pos| for (0..half) |i| {
        const freq = std.math.pow(f32, thetas[ti], -@as(f32, @floatFromInt(2 * i)) / @as(f32, @floatFromInt(hd)));
        const ang = @as(f32, @floatFromInt(pos)) * freq;
        g_rope_cos[ti][pos][i] = @cos(ang);
        g_rope_sin[ti][pos][i] = @sin(ang);
    };
    g_rope_ready = true;
}

/// NeoX/HF rotate_half RoPE, per head, via the precomputed table for theta_sel (0=global,1=local).
fn applyRope(vec: []f32, pos: usize, n_head: usize, hd: usize, ti: usize) void {
    const half = hd / 2;
    const cos_t = &g_rope_cos[ti][pos];
    const sin_t = &g_rope_sin[ti][pos];
    var h: usize = 0;
    while (h < n_head) : (h += 1) {
        const s = vec[h * hd ..][0..hd];
        for (0..half) |i| {
            const c = cos_t[i];
            const sn = sin_t[i];
            const x0 = s[i];
            const x1 = s[i + half];
            s[i] = x0 * c - x1 * sn;
            s[i + half] = x1 * c + x0 * sn;
        }
    }
}

/// Multi-head full (bidirectional) attention. Parallelised over (query x head) via the MP pool
/// when available; otherwise the scalar path below. q,k already rope'd. out[seq*d].
fn attention(q: []const f32, k: []const f32, v: []const f32, out: []f32, seq: usize, n_head: usize, hd: usize, scratch: []f32) void {
    if (llm.pool) |p| {
        var ctx = llm.AttnCtx{ .q = q, .k = k, .v = v, .out = out, .seq = seq, .nh = n_head, .hd = hd };
        var job = llm.MatvecJob{ .out = out, .w = .{ .typ = .f32, .ne0 = 0, .ne1 = 0, .data = &[_]u8{} }, .x = &[_]f32{}, .attn = &ctx };
        p.run(p.ctx, &job);
        return;
    }
    const scale = 1.0 / @sqrt(@as(f32, @floatFromInt(hd)));
    const scores = scratch[0..seq];
    for (0..seq) |i| {
        for (0..n_head) |h| {
            const off = h * hd;
            const qi = q[i * (n_head * hd) + off ..][0..hd];
            var maxs: f32 = -3.4e38;
            for (0..seq) |j| {
                const kj = k[j * (n_head * hd) + off ..][0..hd];
                var dot: f32 = 0;
                for (0..hd) |e| dot += qi[e] * kj[e];
                scores[j] = dot * scale;
                maxs = @max(maxs, scores[j]);
            }
            var sum: f32 = 0;
            for (0..seq) |j| {
                scores[j] = llm.fastExp(scores[j] - maxs);
                sum += scores[j];
            }
            const oi = out[i * (n_head * hd) + off ..][0..hd];
            for (0..hd) |e| {
                var acc: f32 = 0;
                for (0..seq) |j| acc += scores[j] * v[j * (n_head * hd) + off + e];
                oi[e] = acc / sum;
            }
        }
    }
}

pub const Trace = struct {
    emb_sum: f64 = 0,
    layer: [64]f64 = [_]f64{0} ** 64,
    final_norm_sum: f64 = 0,
    type_emb_sum: f64 = 0,
    head0_sum: f64 = 0,
    head1_sum: f64 = 0,
    marker_sum: f64 = 0,
};

fn checksum(x: []const f32) f64 {
    var s: f64 = 0;
    for (x) |v| s += @as(f64, v);
    return s;
}

/// Full forward: token ids + marker positions + qtype -> per-option probabilities.
/// `alloc` backs all working buffers (the model DRAM arena in production). Fills `trace` if given.
pub fn forward(w: *const Weights, ids: []const u32, marker_pos: []const usize, qtype: usize, alloc: std.mem.Allocator, out_probs: []f32, trace: ?*Trace) !void {
    const d = w.cfg.n_embd;
    const seq = @min(ids.len, MAX_SEQ);
    const nh = w.cfg.n_head;
    const hd = w.cfg.headDim();

    initRope(hd);
    g_acc = [_]u64{0} ** N_PHASE;
    const fwd_wall0 = cpuid.CpuFeatures.getMonotonicMs();
    const fwd_c0 = tic();

    const nff = w.cfg.n_ff;
    const h = try alloc.alloc(f32, seq * d);
    const nbuf = try alloc.alloc(f32, seq * d);
    const q = try alloc.alloc(f32, seq * d);
    const k = try alloc.alloc(f32, seq * d);
    const vv = try alloc.alloc(f32, seq * d);
    const attn = try alloc.alloc(f32, seq * d);
    const qkv_all = try alloc.alloc(f32, seq * 3 * d); // also holds head in_proj (3d) output
    const ff_all = try alloc.alloc(f32, seq * 2 * nff); // Wi (2*nff); head lin1 (4096) fits
    const act_all = try alloc.alloc(f32, seq * nff);
    const proj_all = try alloc.alloc(f32, seq * d);
    const tmp = try alloc.alloc(f32, d);
    const scr = try alloc.alloc(f32, seq);

    const emb_nw = f32row(w.emb_norm);
    for (0..seq) |i| {
        dequantRow(w.tok_emb, w.tok_emb.row(ids[i]), h[i * d ..][0..d]);
        layerNorm(h[i * d ..][0..d], emb_nw, null, w.cfg.eps);
    }
    if (trace) |t| t.emb_sum = checksum(h[0 .. seq * d]);

    for (0..w.cfg.n_layer) |l| {
        const lw = w.layers[l];
        // --- attention (pre-norm; layer 0 attn_norm is Identity) ---
        var tp = tic();
        if (lw.attn_norm) |an| {
            var nc = NormCtx{ .src = h, .dst = nbuf, .w = f32row(an), .b = null, .d = d, .eps = w.cfg.eps };
            parForTokens(seq, &nc, normWork);
        } else {
            @memcpy(nbuf[0 .. seq * d], h[0 .. seq * d]);
        }
        g_acc[P_NORM] += tic() -% tp;
        linearBatch(qkv_all, lw.wqkv, nbuf, seq, null); // one dispatch: seq x 3d
        for (0..seq) |i| {
            @memcpy(q[i * d ..][0..d], qkv_all[i * 3 * d ..][0..d]);
            @memcpy(k[i * d ..][0..d], qkv_all[i * 3 * d + d ..][0..d]);
            @memcpy(vv[i * d ..][0..d], qkv_all[i * 3 * d + 2 * d ..][0..d]);
            const ti: usize = if (lw.theta == THETA_GLOBAL) 0 else 1;
            applyRope(q[i * d ..][0..d], i, nh, hd, ti);
            applyRope(k[i * d ..][0..d], i, nh, hd, ti);
        }
        tp = tic();
        attention(q, k, vv, attn, seq, nh, hd, scr);
        g_acc[P_ATTN] += tic() -% tp;
        linearBatch(proj_all, lw.wo, attn, seq, null); // one dispatch
        for (0..seq * d) |e| h[e] += proj_all[e]; // residual
        // --- GeGLU MLP (pre-norm) ---
        const mlp_nw = f32row(lw.mlp_norm);
        tp = tic();
        var mnc = NormCtx{ .src = h, .dst = nbuf, .w = mlp_nw, .b = null, .d = d, .eps = w.cfg.eps };
        parForTokens(seq, &mnc, normWork);
        g_acc[P_NORM] += tic() -% tp;
        linearBatch(ff_all, lw.mlp_wi, nbuf, seq, null); // one dispatch: seq x 2*nff
        tp = tic();
        var gc = GeluCtx{ .ff = ff_all, .act = act_all, .nff = nff };
        parForTokens(seq, &gc, geluWork);
        g_acc[P_GELU] += tic() -% tp;
        linearBatch(proj_all, lw.mlp_wo, act_all, seq, null); // one dispatch
        for (0..seq * d) |e| h[e] += proj_all[e]; // residual
        if (trace) |t| t.layer[l] = checksum(h[0 .. seq * d]);
    }

    const fnw = f32row(w.final_norm);
    for (0..seq) |i| layerNorm(h[i * d ..][0..d], fnw, null, w.cfg.eps);
    if (trace) |t| t.final_norm_sum = checksum(h[0 .. seq * d]);

    // type embedding
    var te: [1024]f32 = undefined;
    dequantRow(w.type_emb, w.type_emb.row(qtype), te[0..d]);
    for (0..seq) |i| for (0..d) |e| {
        h[i * d + e] += te[e];
    };
    if (trace) |t| t.type_emb_sum = checksum(h[0 .. seq * d]);

    // head: 2x TransformerEncoderLayer (norm_first)
    headLayer(w.head[0], h, seq, d, nh, hd, nbuf, q, k, vv, attn, qkv_all, ff_all, proj_all, scr);
    if (trace) |t| t.head0_sum = checksum(h[0 .. seq * d]);
    headLayer(w.head[1], h, seq, d, nh, hd, nbuf, q, k, vv, attn, qkv_all, ff_all, proj_all, scr);
    if (trace) |t| t.head1_sum = checksum(h[0 .. seq * d]);

    // gather markers, scorer, softmax
    const n_opt = marker_pos.len;
    var logits: [MAX_SEQ]f32 = undefined;
    var marker_total: f64 = 0;
    const s_lnw = f32row(w.scorer_ln_w);
    const s_lnb = f32row(w.scorer_ln_b);
    for (0..n_opt) |o| {
        @memcpy(tmp, h[marker_pos[o] * d ..][0..d]);
        marker_total += checksum(tmp);
        layerNorm(tmp, s_lnw, s_lnb, 1e-5);
        var s1: [1024]f32 = undefined;
        linear(s1[0..d], w.scorer1_w, tmp, w.scorer1_b);
        for (0..d) |e| s1[e] = gelu(s1[e]);
        var s3: [1]f32 = undefined;
        linear(s3[0..1], w.scorer3_w, s1[0..d], w.scorer3_b);
        logits[o] = s3[0];
    }
    if (trace) |t| t.marker_sum = marker_total;

    const temp = f32row(w.temperature)[qtype];
    var maxl: f32 = -3.4e38;
    for (0..n_opt) |o| {
        logits[o] /= temp;
        maxl = @max(maxl, logits[o]);
    }
    var sum: f32 = 0;
    for (0..n_opt) |o| {
        out_probs[o] = @exp(logits[o] - maxl);
        sum += out_probs[o];
    }
    for (0..n_opt) |o| out_probs[o] /= sum;

    // Attribute wall time across phases by cycle share (TSC-freq-independent).
    const fwd_cyc = tic() -% fwd_c0;
    const wall_ms: f64 = @floatFromInt(cpuid.CpuFeatures.getMonotonicMs() -% fwd_wall0);
    const total: f64 = @floatFromInt(@max(fwd_cyc, 1));
    var bucketed: f64 = 0;
    for (0..N_PHASE) |i| {
        g_phase_ms[i] = @as(f64, @floatFromInt(g_acc[i])) / total * wall_ms;
        bucketed += g_phase_ms[i];
    }
    g_other_ms = @max(wall_ms - bucketed, 0); // embeddings, rope, residuals, head/scorer glue
}

/// One PyTorch TransformerEncoderLayer, norm_first=True, full bidirectional attention (no rope).
/// One PyTorch TransformerEncoderLayer, norm_first, full bidirectional attention (no rope).
/// Batched: qkv_all (seq*3d), ff_all (>= seq*lin1_dim), proj_all (seq*d) are shared scratch.
fn headLayer(hl: HeadLayer, h: []f32, seq: usize, d: usize, nh: usize, hd: usize, nbuf: []f32, q: []f32, k: []f32, vv: []f32, attn: []f32, qkv_all: []f32, ff_all: []f32, proj_all: []f32, scr: []f32) void {
    const n1w = f32row(hl.norm1_w);
    const n1b = f32row(hl.norm1_b);
    for (0..seq) |i| {
        @memcpy(nbuf[i * d ..][0..d], h[i * d ..][0..d]);
        layerNorm(nbuf[i * d ..][0..d], n1w, n1b, 1e-5);
    }
    linearBatch(qkv_all, hl.in_proj_w, nbuf, seq, hl.in_proj_b); // seq x 3d
    for (0..seq) |i| {
        @memcpy(q[i * d ..][0..d], qkv_all[i * 3 * d ..][0..d]);
        @memcpy(k[i * d ..][0..d], qkv_all[i * 3 * d + d ..][0..d]);
        @memcpy(vv[i * d ..][0..d], qkv_all[i * 3 * d + 2 * d ..][0..d]);
    }
    attention(q, k, vv, attn, seq, nh, hd, scr);
    linearBatch(proj_all, hl.out_proj_w, attn, seq, hl.out_proj_b);
    for (0..seq * d) |e| h[e] += proj_all[e];
    const n2w = f32row(hl.norm2_w);
    const n2b = f32row(hl.norm2_b);
    const ff_dim = hl.lin1_w.ne1;
    for (0..seq) |i| {
        @memcpy(nbuf[i * d ..][0..d], h[i * d ..][0..d]);
        layerNorm(nbuf[i * d ..][0..d], n2w, n2b, 1e-5);
    }
    linearBatch(ff_all, hl.lin1_w, nbuf, seq, hl.lin1_b); // seq x ff_dim
    for (0..seq) |i| for (0..ff_dim) |e| {
        ff_all[i * ff_dim + e] = @max(ff_all[i * ff_dim + e], 0); // nn.TransformerEncoderLayer default: relu
    };
    linearBatch(proj_all, hl.lin2_w, ff_all, seq, hl.lin2_b);
    for (0..seq * d) |e| h[e] += proj_all[e];
}

pub const TYPE_NAMES = [_][]const u8{ "choice", "score", "noul" };

/// Builds the gpt2 BPE tokenizer from the GGUF (token_type optional -> all normal).
pub fn loadTokenizer(alloc: std.mem.Allocator, g: *const llm.Gguf) !bpe.Tokenizer {
    const tokens = try g.stringArray(alloc, "tokenizer.ggml.tokens");
    const types = g.i32Array(alloc, "tokenizer.ggml.token_type", tokens.len) catch blk: {
        const t = try alloc.alloc(i32, tokens.len);
        @memset(t, 1);
        break :blk t;
    };
    const merges = g.mergesArray(alloc, "tokenizer.ggml.merges") catch &[_][]const u8{};
    return bpe.Tokenizer.init(alloc, tokens, types, merges);
}

/// Assembles the Laya decision sequence per laya/common.py space rules:
///   [CLS] enc("{type} question: {instructions}") [SEP]
///   { [MASK] enc(" {opt}") }  [SEP] enc(state) [SEP]
pub const AssembleResult = struct { n: usize, nm: usize };

/// Head/state: no leading space. Each option: leading space, preceded by a [MASK] marker.
/// Returns token count; fills marker positions. Errors if it would exceed MAX_SEQ.
pub fn assemble(tok: *const bpe.Tokenizer, qtype: usize, instructions: []const u8, opts: []const []const u8, state: []const u8, ids: []u32, markers: []usize) !AssembleResult {
    return assembleWithRadix(tok, null, qtype, instructions, opts, state, ids, markers);
}

pub fn assembleWithRadix(tok: *const bpe.Tokenizer, opt_radix: ?*const radix_lexer.RadixLexer, qtype: usize, instructions: []const u8, opts: []const []const u8, state: []const u8, ids: []u32, markers: []usize) !AssembleResult {
    var n: usize = 0;
    const put = struct {
        fn one(buf: []u32, i: *usize, id: u32) !void {
            if (i.* >= buf.len) return error.SeqOverflow;
            buf[i.*] = id;
            i.* += 1;
        }
    }.one;

    const encodeFn = struct {
        inline fn call(t: *const bpe.Tokenizer, r: ?*const radix_lexer.RadixLexer, text: []const u8, out: []u32) usize {
            if (r) |rad| return rad.encodeDualEngine(t, text, out);
            return t.encodeOrdinary(text, out);
        }
    }.call;

    try put(ids, &n, CLS_ID);

    // Fast zero-formatting question header: TYPE_NAMES[qtype] + " question: " + instructions
    const t_name = if (qtype < TYPE_NAMES.len) TYPE_NAMES[qtype] else "choice";
    const prefix = " question: ";
    var hb: [2048]u8 = undefined;
    const head_len = t_name.len + prefix.len + instructions.len;
    if (head_len > hb.len) return error.SeqOverflow;
    @memcpy(hb[0..t_name.len], t_name);
    @memcpy(hb[t_name.len .. t_name.len + prefix.len], prefix);
    @memcpy(hb[t_name.len + prefix.len .. head_len], instructions);
    n += encodeFn(tok, opt_radix, hb[0..head_len], ids[n..]);
    try put(ids, &n, SEP_ID);

    var nm: usize = 0;
    for (opts) |opt| {
        if (nm >= markers.len) return error.SeqOverflow;
        markers[nm] = n;
        nm += 1;
        try put(ids, &n, MASK_ID);
        if (opt_radix) |rad| {
            var ob: [512]u8 = undefined;
            if (opt.len + 1 <= ob.len) {
                ob[0] = ' ';
                @memcpy(ob[1 .. 1 + opt.len], opt);
                n += rad.encodeDualEngine(tok, ob[0 .. 1 + opt.len], ids[n..]);
            } else {
                n += tok.encodeWithLeadingSpace(opt, ids[n..]);
            }
        } else {
            n += tok.encodeWithLeadingSpace(opt, ids[n..]);
        }
    }
    try put(ids, &n, SEP_ID);
    n += encodeFn(tok, opt_radix, state, ids[n..]);
    try put(ids, &n, SEP_ID);
    return .{ .n = n, .nm = nm };
}

/// Full text->decision: tokenize, assemble, forward, return argmax option index (probs in out_probs).
pub fn decide(w: *const Weights, tok: *const bpe.Tokenizer, qtype: usize, instructions: []const u8, opts: []const []const u8, state: []const u8, alloc: std.mem.Allocator, out_probs: []f32) !usize {
    return decideWithRadix(w, tok, null, qtype, instructions, opts, state, alloc, out_probs);
}

pub fn decideWithRadix(w: *const Weights, tok: *const bpe.Tokenizer, opt_radix: ?*const radix_lexer.RadixLexer, qtype: usize, instructions: []const u8, opts: []const []const u8, state: []const u8, alloc: std.mem.Allocator, out_probs: []f32) !usize {
    var ids: [MAX_SEQ]u32 = undefined;
    var markers: [16]usize = undefined;
    const asm_res = try assembleWithRadix(tok, opt_radix, qtype, instructions, opts, state, &ids, &markers);
    try forward(w, ids[0..asm_res.n], markers[0..asm_res.nm], qtype, alloc, out_probs, null);
    var am: usize = 0;
    for (0..asm_res.nm) |o| {
        if (out_probs[o] > out_probs[am]) am = o;
    }
    return am;
}

pub fn dequantRow(t: llm.Tensor, rowbytes: []const u8, out: []f32) void {
    switch (t.typ) {
        .f32 => @memcpy(out, std.mem.bytesAsSlice(f32, rowbytes)[0..out.len]),
        .q8_0 => {
            var i: usize = 0;
            var off: usize = 0;
            while (i < out.len) : (i += 32) {
                const dd = f16ToF32(std.mem.readInt(u16, rowbytes[off..][0..2], .little));
                off += 2;
                for (0..32) |j| out[i + j] = @as(f32, @floatFromInt(@as(i8, @bitCast(rowbytes[off + j])))) * dd;
                off += 32;
            }
        },
        else => @memset(out, 0),
    }
}

fn f16ToF32(x: u16) f32 {
    return @floatCast(@as(f16, @bitCast(x)));
}
