//! Kyaotik Native Ring-0 Inkling 2 / Inkling 2 Loop Inference Engine
//!
//! Executes Thinking Machines Lab's Inkling 2 architecture directly from a
//! 4096-byte LBA-aligned .ksf image (hp_version >= 4):
//!   - Looped transformer core (multi-pass layers with rank-R cross-pass controllers)
//!   - Block Attention Residuals (RMS-normalized depth attention across block outputs)
//!   - Hybrid Sliding-Window / Full Attention with Relative-Position Bias & per-query Sinks
//!   - Causal ShortConv with input-dependent dynamic per-head taps on full-attention layers
//!   - L2-norm clipped Q/K/R, gamma-free V RMSNorm, and full-attention log-scaling (tau)
//!   - Sigmoid-gated top-k MoE with fused gate_up_exps and SITU activation
//!   - Final logit softcapping and padded -> unpadded vocabulary slicing

const std = @import("std");
const ksf = @import("ksf.zig");
const llm = @import("llm.zig");

pub const Error = error{
    InvalidKsf,
    UnsupportedArchitecture,
    MissingTensor,
    ContextFull,
    OutOfMemory,
};

pub const Config = struct {
    n_layer: usize,
    n_embd: usize,
    n_head: usize,
    n_kv_head: usize,
    head_dim: usize,
    n_vocab_padded: usize,
    n_vocab_unpadded: usize,
    n_conv: usize,
    sliding_window: usize,
    swa_mask: u64,
    n_expert: usize,
    n_expert_used: usize,
    n_ff_exp: usize,
    n_relative: usize,
    n_relative_extent: usize,
    attn_res_block_size: usize,
    n_log_scale_floor: usize,
    loop_start: usize,
    loop_end: usize,
    loop_count: usize,
    loop_gate_rank: usize,
    is_looped: bool,
    rms_eps: f32,
    qk_clip: f32,
    relative_clip: f32,
    log_scale_alpha: f32,
    situ_beta: f32,
    situ_linear_beta: f32,
    expert_weights_scale: f32,
    final_logit_softcapping: f32,

    pub fn isSwa(self: Config, phys_layer: usize) bool {
        if (phys_layer >= 64) return false;
        return ((self.swa_mask >> @intCast(phys_layer)) & 1) != 0;
    }

    pub fn kvDim(self: Config) usize {
        return self.n_kv_head * self.head_dim;
    }

    pub fn nSlots(self: Config) usize {
        if (!self.is_looped or self.loop_count <= 1) return self.n_layer;
        return self.n_layer + (self.loop_count - 1) * (self.loop_end - self.loop_start);
    }
};

pub const LoopCtrl = struct {
    down: llm.Tensor,
    gain: llm.Tensor,
    forget: llm.Tensor,
};

pub const LoopWeights = struct {
    msg_query: llm.Tensor,
    ctrl: [4]LoopCtrl, // 0=q, 1=k, 2=v, 3=ffn
};

pub const LayerWeights = struct {
    wq: llm.Tensor,
    wk: llm.Tensor,
    wv: llm.Tensor,
    wo: llm.Tensor,
    wqkv_gate: llm.Tensor,
    attn_q_clip: llm.Tensor,
    attn_sink_proj: llm.Tensor,
    attn_rel: llm.Tensor,
    attn_rel_bias: llm.Tensor,
    attn_rel_clip: llm.Tensor,
    attn_k_conv: llm.Tensor,
    attn_v_conv: llm.Tensor,
    attn_post_conv: llm.Tensor,
    ffn_post_conv: llm.Tensor,
    // SWA uses attn_norm; full-attention uses separate Q/K/V norms + dynamic conv projections.
    attn_norm: ?llm.Tensor = null,
    attn_q_inp_norm: ?llm.Tensor = null,
    attn_k_inp_norm: ?llm.Tensor = null,
    attn_v_inp_norm: ?llm.Tensor = null,
    attn_k_conv_proj: ?llm.Tensor = null,
    attn_v_conv_proj: ?llm.Tensor = null,
    attn_res_query: ?llm.Tensor = null,
    ffn_res_query: llm.Tensor,
    ffn_norm: llm.Tensor,
    ffn_gate_inp: llm.Tensor,
    exp_probs_b: ?llm.Tensor = null,
    ffn_gate_up_exps: llm.Tensor,
    ffn_down_exps: llm.Tensor,
};

pub const Model = struct {
    alloc: std.mem.Allocator,
    cfg: Config,
    name_buf: [64]u8 = [_]u8{0} ** 64,
    name_len: usize = 0,
    bos_id: u32 = 1,
    eos_id: u32 = 2,
    blob: []const u8 = &.{},
    vocab_off: usize = 0,
    vocab_count: usize = 0,
    token_pool: []const u8 = &.{}, // full bytes of tokens longer than 48 B (ksf.TokenPool)
    tok_embd: llm.Tensor,
    tok_norm: llm.Tensor,
    output: llm.Tensor,
    output_norm: llm.Tensor,
    output_res_query: llm.Tensor,
    layers: []LayerWeights,
    loop_layers: []LoopWeights,

    pub fn name(self: *const Model) []const u8 {
        return self.name_buf[0..self.name_len];
    }

    pub fn decodeToken(self: *const Model, tok: u32, out: []u8) usize {
        if (tok >= self.vocab_count) return 0;
        const o = self.vocab_off + @as(usize, tok) * @sizeOf(ksf.TokenDesc);
        if (o + @sizeOf(ksf.TokenDesc) > self.blob.len) return 0;
        var td_buf: [@sizeOf(ksf.TokenDesc)]u8 align(8) = undefined;
        @memcpy(&td_buf, self.blob[o .. o + @sizeOf(ksf.TokenDesc)]);
        const td: *const ksf.TokenDesc = @ptrCast(&td_buf);
        const piece = td.fullText(self.token_pool);
        const n = @min(piece.len, out.len);
        @memcpy(out[0..n], piece[0..n]);
        return n;
    }

    /// Greedy longest-match tokenizer over KSF TokenDesc table (zero-alloc).
    pub fn encodeText(self: *const Model, text: []const u8, out: []u32) usize {
        if (self.vocab_count == 0 or out.len == 0) return 0;
        var pos: usize = 0;
        var count: usize = 0;
        while (pos < text.len and count < out.len) {
            var best_id: u32 = 0;
            var best_len: usize = 0;
            for (0..self.vocab_count) |tid| {
                const o = self.vocab_off + tid * @sizeOf(ksf.TokenDesc);
                if (o + @sizeOf(ksf.TokenDesc) > self.blob.len) break;
                var td_buf: [@sizeOf(ksf.TokenDesc)]u8 align(8) = undefined;
                @memcpy(&td_buf, self.blob[o .. o + @sizeOf(ksf.TokenDesc)]);
                const td: *const ksf.TokenDesc = @ptrCast(&td_buf);
                const piece = td.fullText(self.token_pool);
                if (piece.len > best_len and piece.len <= text.len - pos and
                    std.mem.eql(u8, text[pos .. pos + piece.len], piece))
                {
                    best_len = piece.len;
                    best_id = @intCast(tid);
                }
            }
            if (best_len == 0) {
                pos += 1;
            } else {
                out[count] = best_id;
                count += 1;
                pos += best_len;
            }
        }
        return count;
    }

    pub fn sessionBytes(c: Config, max_ctx: usize) usize {
        const n_slots = c.nSlots();
        const kv_dim = c.kvDim();
        const q_dim = c.n_head * c.head_dim;
        const hist_depth = c.n_conv - 1;
        const max_blocks = (c.n_layer + c.attn_res_block_size - 1) / c.attn_res_block_size + 2;
        const rank = @max(@as(usize, 1), c.loop_gate_rank);
        const f32_elems =
            2 * n_slots * max_ctx * kv_dim +
            2 * n_slots * kv_dim * hist_depth +
            2 * n_slots * c.n_embd * hist_depth +
            16 * c.n_embd +
            (4 * max_blocks + 2) * c.n_embd +
            (max_blocks + 1) +
            rank +
            3 * q_dim +
            4 * kv_dim +
            c.n_conv * c.n_kv_head +
            c.n_head * c.n_relative +
            c.n_head +
            max_ctx +
            2 * c.n_expert +
            3 * c.n_ff_exp +
            c.n_vocab_padded;
        return f32_elems * @sizeOf(f32) + c.n_expert_used * @sizeOf(usize) + 64 * 1024;
    }

    pub fn initFromKsf(alloc: std.mem.Allocator, blob: []const u8) Error!Model {
        if (blob.len < ksf.SECTOR_SIZE) return error.InvalidKsf;
        var hdr_sector: [ksf.SECTOR_SIZE]u8 align(8) = undefined;
        @memcpy(&hdr_sector, blob[0..ksf.SECTOR_SIZE]);
        const hdr = ksf.parseHeaderSector(&hdr_sector) orelse return error.InvalidKsf;
        if (hdr.hp_version < 4) return error.InvalidKsf;

        const arch = hdr.getArch();
        const is_looped = std.mem.eql(u8, arch, "inkling2_loop");
        if (!is_looped and !std.mem.eql(u8, arch, "inkling2")) return error.UnsupportedArchitecture;

        const ic = hdr.inkling2;
        const n_layer: usize = hdr.n_layer;
        const n_embd: usize = hdr.n_embd;
        const n_head: usize = hdr.n_head;
        const n_kv_head: usize = if (hdr.n_kv_head > 0) hdr.n_kv_head else n_head;
        const head_dim: usize = if (hdr.head_dim > 0) hdr.head_dim else (if (n_head > 0) n_embd / n_head else 0);
        const n_conv: usize = hdr.l_cache;

        if (n_layer == 0 or n_embd == 0 or n_head == 0 or n_kv_head == 0 or head_dim == 0 or
            n_head % n_kv_head != 0 or n_conv < 2 or ic.n_expert == 0 or hdr.n_experts_used == 0 or
            hdr.n_experts_used > ic.n_expert or ic.n_ff_exp == 0 or ic.n_relative == 0 or
            ic.n_relative_extent == 0 or ic.attn_res_block_size == 0 or ic.n_log_scale_floor == 0 or
            ic.n_vocab_unpadded == 0 or ic.n_vocab_unpadded > hdr.n_vocab)
        {
            return error.InvalidKsf;
        }
        if (is_looped) {
            if (ic.loop_count < 2 or ic.loop_gate_rank == 0 or ic.loop_start == 0 or
                ic.loop_start >= ic.loop_end or ic.loop_end > n_layer or
                ic.loop_start % ic.attn_res_block_size != 0 or ic.loop_end % ic.attn_res_block_size != 0)
            {
                return error.InvalidKsf;
            }
        }

        const cfg = Config{
            .n_layer = n_layer,
            .n_embd = n_embd,
            .n_head = n_head,
            .n_kv_head = n_kv_head,
            .head_dim = head_dim,
            .n_vocab_padded = hdr.n_vocab,
            .n_vocab_unpadded = ic.n_vocab_unpadded,
            .n_conv = n_conv,
            .sliding_window = hdr.sliding_window,
            .swa_mask = ic.swa_mask,
            .n_expert = ic.n_expert,
            .n_expert_used = hdr.n_experts_used,
            .n_ff_exp = ic.n_ff_exp,
            .n_relative = ic.n_relative,
            .n_relative_extent = ic.n_relative_extent,
            .attn_res_block_size = ic.attn_res_block_size,
            .n_log_scale_floor = ic.n_log_scale_floor,
            .loop_start = ic.loop_start,
            .loop_end = ic.loop_end,
            .loop_count = if (is_looped) ic.loop_count else 1,
            .loop_gate_rank = ic.loop_gate_rank,
            .is_looped = is_looped,
            .rms_eps = hdr.rms_eps,
            .qk_clip = ic.qk_clip,
            .relative_clip = ic.relative_clip,
            .log_scale_alpha = ic.log_scale_alpha,
            .situ_beta = ic.situ_beta,
            .situ_linear_beta = ic.situ_linear_beta,
            .expert_weights_scale = ic.expert_weights_scale,
            .final_logit_softcapping = ic.final_logit_softcapping,
        };

        const tbl_off = @as(usize, hdr.tensor_table_lba) * ksf.SECTOR_SIZE;
        const tbl_bytes = @as(usize, hdr.tensor_count) * @sizeOf(ksf.TensorDesc);
        if (tbl_off + tbl_bytes > blob.len) return error.InvalidKsf;

        const Loader = struct {
            blob: []const u8,
            tbl_off: usize,
            count: usize,

            fn find(self: @This(), tname: []const u8) ?llm.Tensor {
                for (0..self.count) |idx| {
                    const o = self.tbl_off + idx * @sizeOf(ksf.TensorDesc);
                    var desc_buf: [@sizeOf(ksf.TensorDesc)]u8 align(8) = undefined;
                    @memcpy(&desc_buf, self.blob[o .. o + @sizeOf(ksf.TensorDesc)]);
                    const desc: *const ksf.TensorDesc = @ptrCast(&desc_buf);
                    if (std.mem.eql(u8, desc.getName(), tname)) {
                        const data_off = @as(usize, @intCast(desc.lba_offset)) * ksf.SECTOR_SIZE;
                        const byte_len = @as(usize, @intCast(desc.byte_size));
                        if (data_off + byte_len > self.blob.len) return null;
                        const ne0: usize = desc.dims[0];
                        const ne1: usize = if (desc.n_dims >= 2 and desc.dims[1] > 0) desc.dims[1] else 1;
                        const ne2: usize = if (desc.n_dims >= 3 and desc.dims[2] > 0) desc.dims[2] else 1;
                        return .{
                            .typ = @enumFromInt(@intFromEnum(desc.data_type)),
                            .ne0 = ne0,
                            .ne1 = ne1 * ne2,
                            .data = self.blob[data_off .. data_off + byte_len],
                        };
                    }
                }
                return null;
            }

            fn req(self: @This(), tname: []const u8) Error!llm.Tensor {
                return self.find(tname) orelse error.MissingTensor;
            }

            fn reqBlk(self: @This(), i: usize, suffix: []const u8) Error!llm.Tensor {
                var nb: [64]u8 = undefined;
                const s = std.fmt.bufPrint(&nb, "blk.{d}.{s}", .{ i, suffix }) catch return error.MissingTensor;
                return self.req(s);
            }

            fn optBlk(self: @This(), i: usize, suffix: []const u8) ?llm.Tensor {
                var nb: [64]u8 = undefined;
                const s = std.fmt.bufPrint(&nb, "blk.{d}.{s}", .{ i, suffix }) catch return null;
                return self.find(s);
            }
        };

        const ld = Loader{ .blob = blob, .tbl_off = tbl_off, .count = hdr.tensor_count };

        const tok_embd = try ld.req("token_embd.weight");
        const tok_norm = try ld.req("token_embd_norm.weight");
        const output = try ld.req("output.weight");
        const output_norm = try ld.req("output_norm.weight");
        const output_res_query = try ld.req("output_res_query.weight");

        const layers = alloc.alloc(LayerWeights, n_layer) catch return error.OutOfMemory;
        errdefer alloc.free(layers);

        for (0..n_layer) |i| {
            const is_swa = cfg.isSwa(i);
            layers[i] = .{
                .wq = try ld.reqBlk(i, "attn_q.weight"),
                .wk = try ld.reqBlk(i, "attn_k.weight"),
                .wv = try ld.reqBlk(i, "attn_v.weight"),
                .wo = try ld.reqBlk(i, "attn_output.weight"),
                .wqkv_gate = try ld.reqBlk(i, "attn_gate.weight"),
                .attn_q_clip = try ld.reqBlk(i, "attn_q_clip.weight"),
                .attn_sink_proj = try ld.reqBlk(i, "attn_sink_proj.weight"),
                .attn_rel = try ld.reqBlk(i, "attn_rel.weight"),
                .attn_rel_bias = try ld.reqBlk(i, "attn_rel_bias.weight"),
                .attn_rel_clip = try ld.reqBlk(i, "attn_rel_clip.weight"),
                .attn_k_conv = try ld.reqBlk(i, "attn_k_conv.weight"),
                .attn_v_conv = try ld.reqBlk(i, "attn_v_conv.weight"),
                .attn_post_conv = try ld.reqBlk(i, "attn_post_conv.weight"),
                .ffn_post_conv = try ld.reqBlk(i, "ffn_post_conv.weight"),
                .attn_norm = if (is_swa) try ld.reqBlk(i, "attn_norm.weight") else null,
                .attn_q_inp_norm = if (!is_swa) try ld.reqBlk(i, "attn_q_inp_norm.weight") else null,
                .attn_k_inp_norm = if (!is_swa) try ld.reqBlk(i, "attn_k_inp_norm.weight") else null,
                .attn_v_inp_norm = if (!is_swa) try ld.reqBlk(i, "attn_v_inp_norm.weight") else null,
                .attn_k_conv_proj = if (!is_swa) try ld.reqBlk(i, "attn_k_conv_proj.weight") else null,
                .attn_v_conv_proj = if (!is_swa) try ld.reqBlk(i, "attn_v_conv_proj.weight") else null,
                .attn_res_query = if (i > 0) try ld.reqBlk(i, "attn_res_query.weight") else null,
                .ffn_res_query = try ld.reqBlk(i, "ffn_res_query.weight"),
                .ffn_norm = try ld.reqBlk(i, "ffn_norm.weight"),
                .ffn_gate_inp = try ld.reqBlk(i, "ffn_gate_inp.weight"),
                .exp_probs_b = ld.optBlk(i, "exp_probs_b.bias"),
                .ffn_gate_up_exps = try ld.reqBlk(i, "ffn_gate_up_exps.weight"),
                .ffn_down_exps = try ld.reqBlk(i, "ffn_down_exps.weight"),
            };
        }

        const n_loop = if (is_looped) (cfg.loop_end - cfg.loop_start) else 0;
        const loop_layers = alloc.alloc(LoopWeights, n_loop) catch return error.OutOfMemory;
        errdefer alloc.free(loop_layers);

        const ctrl_names = [4][]const u8{ "q", "k", "v", "ffn" };
        for (0..n_loop) |idx| {
            const ip = cfg.loop_start + idx;
            loop_layers[idx].msg_query = try ld.reqBlk(ip, "loop_msg_query.weight");
            for (0..4) |c| {
                var b0: [64]u8 = undefined;
                var b1: [64]u8 = undefined;
                var b2: [64]u8 = undefined;
                const s_dn = std.fmt.bufPrint(&b0, "loop_{s}_ctrl_down.weight", .{ctrl_names[c]}) catch return error.MissingTensor;
                const s_gn = std.fmt.bufPrint(&b1, "loop_{s}_ctrl_gain.weight", .{ctrl_names[c]}) catch return error.MissingTensor;
                const s_fg = std.fmt.bufPrint(&b2, "loop_{s}_ctrl_forget.weight", .{ctrl_names[c]}) catch return error.MissingTensor;
                loop_layers[idx].ctrl[c] = .{
                    .down = try ld.reqBlk(ip, s_dn),
                    .gain = try ld.reqBlk(ip, s_gn),
                    .forget = try ld.reqBlk(ip, s_fg),
                };
            }
        }

        var m = Model{
            .alloc = alloc,
            .cfg = cfg,
            .bos_id = hdr.bos_token_id,
            .eos_id = hdr.eos_token_id,
            .blob = blob,
            .vocab_off = @as(usize, hdr.vocab_table_lba) * ksf.SECTOR_SIZE,
            .vocab_count = hdr.vocab_count,
            .token_pool = ksf.tokenPool(hdr.*, blob),
            .tok_embd = tok_embd,
            .tok_norm = tok_norm,
            .output = output,
            .output_norm = output_norm,
            .output_res_query = output_res_query,
            .layers = layers,
            .loop_layers = loop_layers,
        };
        const nm = hdr.getName();
        m.name_len = @min(nm.len, m.name_buf.len);
        @memcpy(m.name_buf[0..m.name_len], nm[0..m.name_len]);
        return m;
    }

    pub fn deinit(self: *Model) void {
        self.alloc.free(self.layers);
        self.alloc.free(self.loop_layers);
    }
};

pub const Session = struct {
    alloc: std.mem.Allocator,
    model: *const Model,
    max_ctx: usize,
    pos: usize = 0,

    // Per-virtual-slot KV cache: [n_slots * max_ctx * kv_dim]
    k_cache: []f32,
    v_cache: []f32,
    // Per-virtual-slot ShortConv histories: [n_slots * channels * (n_conv - 1)]
    conv_k: []f32,
    conv_v: []f32,
    conv_ao: []f32,
    conv_fo: []f32,

    // Pre-allocated scratch buffers (zero allocations in forward)
    cur: []f32,
    inp_sa: []f32,
    ffn_inp: []f32,
    prelude: []f32,
    inputs: [3][]f32,
    messages: [4][]f32,
    blocks_buf: []f32, // [max_blocks * n_embd]
    prelude_blocks_buf: []f32, // [max_blocks * n_embd]
    bank_buf: []f32, // [max_blocks * n_embd]
    bank_out: []f32,
    mix_states: []f32, // [(max_blocks + 1) * n_embd]
    mix_scores: []f32, // [max_blocks + 1]
    ctrl_in: []f32, // [2 * n_embd]
    ctrl_g: []f32, // [loop_gate_rank]
    ctrl_gain: []f32, // [n_embd]
    ctrl_forget: []f32, // [n_embd]
    q_buf: []f32, // [n_head * head_dim]
    k_buf: []f32, // [kv_dim]
    v_buf: []f32, // [kv_dim]
    k_conv_out: []f32, // [kv_dim]
    v_conv_out: []f32, // [kv_dim]
    dyn_buf: []f32, // [n_conv * n_kv_head]
    r_buf: []f32, // [n_head * n_relative]
    sinks_buf: []f32, // [n_head]
    attn_scores: []f32, // [max_ctx]
    attn_out: []f32, // [n_head * head_dim]
    gate_buf: []f32, // [n_head * head_dim]
    proj_out: []f32, // [n_embd]
    conv_tmp: []f32, // [n_embd]
    router_logits: []f32, // [n_expert]
    router_probs: []f32, // [n_expert]
    sel_experts: []usize, // [n_expert_used]
    moe_gu: []f32, // [2 * n_ff_exp]
    moe_hid: []f32, // [n_ff_exp]
    moe_exp_out: []f32, // [n_embd]
    moe_acc: []f32, // [n_embd]
    logits_padded: []f32, // [n_vocab_padded]
    logits: []f32, // slice [0..n_vocab_unpadded] into logits_padded

    max_blocks: usize,

    pub fn init(alloc: std.mem.Allocator, model: *const Model, max_ctx: usize) Error!Session {
        const c = model.cfg;
        const n_slots = c.nSlots();
        const kv_dim = c.kvDim();
        const q_dim = c.n_head * c.head_dim;
        const hist_depth = c.n_conv - 1;
        const max_blocks = (c.n_layer + c.attn_res_block_size - 1) / c.attn_res_block_size + 2;
        const rank = @max(@as(usize, 1), c.loop_gate_rank);

        const k_cache = alloc.alloc(f32, n_slots * max_ctx * kv_dim) catch return error.OutOfMemory;
        const v_cache = alloc.alloc(f32, n_slots * max_ctx * kv_dim) catch return error.OutOfMemory;
        const conv_k = alloc.alloc(f32, n_slots * kv_dim * hist_depth) catch return error.OutOfMemory;
        const conv_v = alloc.alloc(f32, n_slots * kv_dim * hist_depth) catch return error.OutOfMemory;
        const conv_ao = alloc.alloc(f32, n_slots * c.n_embd * hist_depth) catch return error.OutOfMemory;
        const conv_fo = alloc.alloc(f32, n_slots * c.n_embd * hist_depth) catch return error.OutOfMemory;

        @memset(k_cache, 0);
        @memset(v_cache, 0);
        @memset(conv_k, 0);
        @memset(conv_v, 0);
        @memset(conv_ao, 0);
        @memset(conv_fo, 0);

        const logits_padded = alloc.alloc(f32, c.n_vocab_padded) catch return error.OutOfMemory;

        const s = Session{
            .alloc = alloc,
            .model = model,
            .max_ctx = max_ctx,
            .k_cache = k_cache,
            .v_cache = v_cache,
            .conv_k = conv_k,
            .conv_v = conv_v,
            .conv_ao = conv_ao,
            .conv_fo = conv_fo,
            .cur = alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            .inp_sa = alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            .ffn_inp = alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            .prelude = alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            .inputs = .{
                alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
                alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
                alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            },
            .messages = .{
                alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
                alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
                alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
                alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            },
            .blocks_buf = alloc.alloc(f32, max_blocks * c.n_embd) catch return error.OutOfMemory,
            .prelude_blocks_buf = alloc.alloc(f32, max_blocks * c.n_embd) catch return error.OutOfMemory,
            .bank_buf = alloc.alloc(f32, max_blocks * c.n_embd) catch return error.OutOfMemory,
            .bank_out = alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            .mix_states = alloc.alloc(f32, (max_blocks + 1) * c.n_embd) catch return error.OutOfMemory,
            .mix_scores = alloc.alloc(f32, max_blocks + 1) catch return error.OutOfMemory,
            .ctrl_in = alloc.alloc(f32, 2 * c.n_embd) catch return error.OutOfMemory,
            .ctrl_g = alloc.alloc(f32, rank) catch return error.OutOfMemory,
            .ctrl_gain = alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            .ctrl_forget = alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            .q_buf = alloc.alloc(f32, q_dim) catch return error.OutOfMemory,
            .k_buf = alloc.alloc(f32, kv_dim) catch return error.OutOfMemory,
            .v_buf = alloc.alloc(f32, kv_dim) catch return error.OutOfMemory,
            .k_conv_out = alloc.alloc(f32, kv_dim) catch return error.OutOfMemory,
            .v_conv_out = alloc.alloc(f32, kv_dim) catch return error.OutOfMemory,
            .dyn_buf = alloc.alloc(f32, c.n_conv * c.n_kv_head) catch return error.OutOfMemory,
            .r_buf = alloc.alloc(f32, c.n_head * c.n_relative) catch return error.OutOfMemory,
            .sinks_buf = alloc.alloc(f32, c.n_head) catch return error.OutOfMemory,
            .attn_scores = alloc.alloc(f32, max_ctx) catch return error.OutOfMemory,
            .attn_out = alloc.alloc(f32, q_dim) catch return error.OutOfMemory,
            .gate_buf = alloc.alloc(f32, q_dim) catch return error.OutOfMemory,
            .proj_out = alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            .conv_tmp = alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            .router_logits = alloc.alloc(f32, c.n_expert) catch return error.OutOfMemory,
            .router_probs = alloc.alloc(f32, c.n_expert) catch return error.OutOfMemory,
            .sel_experts = alloc.alloc(usize, c.n_expert_used) catch return error.OutOfMemory,
            .moe_gu = alloc.alloc(f32, 2 * c.n_ff_exp) catch return error.OutOfMemory,
            .moe_hid = alloc.alloc(f32, c.n_ff_exp) catch return error.OutOfMemory,
            .moe_exp_out = alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            .moe_acc = alloc.alloc(f32, c.n_embd) catch return error.OutOfMemory,
            .logits_padded = logits_padded,
            .logits = logits_padded[0..c.n_vocab_unpadded],
            .max_blocks = max_blocks,
        };
        @memset(s.logits_padded, 0);
        return s;
    }

    pub fn deinit(self: *Session) void {
        const a = self.alloc;
        a.free(self.k_cache);
        a.free(self.v_cache);
        a.free(self.conv_k);
        a.free(self.conv_v);
        a.free(self.conv_ao);
        a.free(self.conv_fo);
        a.free(self.cur);
        a.free(self.inp_sa);
        a.free(self.ffn_inp);
        a.free(self.prelude);
        for (self.inputs) |b| a.free(b);
        for (self.messages) |b| a.free(b);
        a.free(self.blocks_buf);
        a.free(self.prelude_blocks_buf);
        a.free(self.bank_buf);
        a.free(self.bank_out);
        a.free(self.mix_states);
        a.free(self.mix_scores);
        a.free(self.ctrl_in);
        a.free(self.ctrl_g);
        a.free(self.ctrl_gain);
        a.free(self.ctrl_forget);
        a.free(self.q_buf);
        a.free(self.k_buf);
        a.free(self.v_buf);
        a.free(self.k_conv_out);
        a.free(self.v_conv_out);
        a.free(self.dyn_buf);
        a.free(self.r_buf);
        a.free(self.sinks_buf);
        a.free(self.attn_scores);
        a.free(self.attn_out);
        a.free(self.gate_buf);
        a.free(self.proj_out);
        a.free(self.conv_tmp);
        a.free(self.router_logits);
        a.free(self.router_probs);
        a.free(self.sel_experts);
        a.free(self.moe_gu);
        a.free(self.moe_hid);
        a.free(self.moe_exp_out);
        a.free(self.moe_acc);
        a.free(self.logits_padded);
    }

    pub fn reset(self: *Session) void {
        self.pos = 0;
        @memset(self.conv_k, 0);
        @memset(self.conv_v, 0);
        @memset(self.conv_ao, 0);
        @memset(self.conv_fo, 0);
    }

    pub fn forward(self: *Session, token: u32, compute_logits: bool) error{ContextFull}!void {
        if (self.pos >= self.max_ctx) return error.ContextFull;
        const m = self.model;
        const c = m.cfg;
        const pos = self.pos;

        const ratio = (@as(f32, @floatFromInt(pos + 1))) / @as(f32, @floatFromInt(c.n_log_scale_floor));
        const tau: f32 = 1.0 + c.log_scale_alpha * @log(@max(@as(f32, 1.0), ratio));

        // Token embedding + RMSNorm
        const tok_idx: usize = @min(@as(usize, token), c.n_vocab_padded - 1);
        llm.dequantRow(m.tok_embd, tok_idx, self.cur);
        rmsNormInPlace(self.cur, m.tok_norm, c.rms_eps);

        var n_blocks: usize = 0;

        if (!c.is_looped) {
            for (0..c.n_layer) |il| {
                self.runLayer(il, il, pos, tau, &n_blocks, false, null);
            }
        } else {
            // Prelude: [0, loop_start)
            for (0..c.loop_start) |il| {
                self.runLayer(il, il, pos, tau, &n_blocks, false, null);
            }

            // Save prelude state for repeated passes
            @memcpy(self.prelude, self.cur);
            const prelude_n_blocks = n_blocks;
            @memcpy(self.prelude_blocks_buf[0 .. prelude_n_blocks * c.n_embd], self.blocks_buf[0 .. prelude_n_blocks * c.n_embd]);

            const core_len = c.loop_end - c.loop_start;
            for (0..c.loop_count) |pass| {
                var bank_n: usize = 0;
                if (pass > 0) {
                    const bank_start = prelude_n_blocks + 1;
                    bank_n = if (n_blocks > bank_start) n_blocks - bank_start else 0;
                    if (bank_n > 0) {
                        @memcpy(
                            self.bank_buf[0 .. bank_n * c.n_embd],
                            self.blocks_buf[bank_start * c.n_embd .. (bank_start + bank_n) * c.n_embd],
                        );
                    }
                    @memcpy(self.bank_out, self.cur);
                    @memcpy(self.cur, self.prelude);
                    n_blocks = prelude_n_blocks;
                    @memcpy(self.blocks_buf[0 .. n_blocks * c.n_embd], self.prelude_blocks_buf[0 .. n_blocks * c.n_embd]);
                }

                for (c.loop_start..c.loop_end) |ip| {
                    const il = if (pass == 0) ip else c.n_layer + (pass - 1) * core_len + (ip - c.loop_start);
                    if (pass == 0) {
                        self.runLayer(il, ip, pos, tau, &n_blocks, false, null);
                    } else {
                        const loop = &m.loop_layers[ip - c.loop_start];
                        self.mixMulti(self.bank_buf, bank_n, self.bank_out, loop.msg_query, 4, &self.messages);
                        self.runLayer(il, ip, pos, tau, &n_blocks, true, loop);
                    }
                }
            }

            // Post-loop: [loop_end, n_layer)
            for (c.loop_end..c.n_layer) |il| {
                self.runLayer(il, il, pos, tau, &n_blocks, false, null);
            }
        }

        if (compute_logits) {
            const out_arr = [1][]f32{self.proj_out};
            self.mixMulti(self.blocks_buf, n_blocks, self.cur, m.output_res_query, 1, &out_arr);
            rmsNormInPlace(self.proj_out, m.output_norm, c.rms_eps);
            llm.matvec(self.logits_padded, m.output, self.proj_out);
            if (c.final_logit_softcapping > 0.0) {
                const cap = c.final_logit_softcapping;
                const inv_cap = 1.0 / cap;
                for (self.logits_padded[0..c.n_vocab_unpadded]) |*v| {
                    v.* = cap * std.math.tanh(v.* * inv_cap);
                }
            }
        }

        self.pos += 1;
    }

    fn runLayer(
        self: *Session,
        il: usize,
        ip: usize,
        pos: usize,
        tau: f32,
        n_blocks: *usize,
        has_msg: bool,
        loop: ?*const LoopWeights,
    ) void {
        const m = self.model;
        const c = m.cfg;
        const layer = &m.layers[ip];
        const is_swa = c.isSwa(ip);
        const kv_dim = c.kvDim();
        const q_dim = c.n_head * c.head_dim;
        const extent = if (is_swa) c.sliding_window else c.n_relative_extent;
        const hist_depth = c.n_conv - 1;

        @memcpy(self.inp_sa, self.cur);

        // Attention residual mixing
        if (layer.attn_res_query) |rq| {
            if (is_swa) {
                const one = [1][]f32{self.inputs[0]};
                self.mixMulti(self.blocks_buf, n_blocks.*, self.cur, rq, 1, &one);
                @memcpy(self.inputs[1], self.inputs[0]);
                @memcpy(self.inputs[2], self.inputs[0]);
            } else {
                self.mixMulti(self.blocks_buf, n_blocks.*, self.cur, rq, 3, &self.inputs);
            }
        } else {
            @memcpy(self.inputs[0], self.cur);
            @memcpy(self.inputs[1], self.cur);
            @memcpy(self.inputs[2], self.cur);
        }

        if (has_msg) {
            const lp = loop.?;
            for (0..3) |j| {
                self.applyControl(self.inputs[j], self.messages[j], &lp.ctrl[j]);
            }
        }

        if (is_swa and has_msg) {
            const nw = layer.attn_norm.?;
            for (0..3) |j| rmsNormInPlace(self.inputs[j], nw, c.rms_eps);
        } else if (is_swa) {
            rmsNormInPlace(self.inputs[0], layer.attn_norm.?, c.rms_eps);
            @memcpy(self.inputs[1], self.inputs[0]);
            @memcpy(self.inputs[2], self.inputs[0]);
        } else {
            rmsNormInPlace(self.inputs[0], layer.attn_q_inp_norm.?, c.rms_eps);
            rmsNormInPlace(self.inputs[1], layer.attn_k_inp_norm.?, c.rms_eps);
            rmsNormInPlace(self.inputs[2], layer.attn_v_inp_norm.?, c.rms_eps);
        }

        // Q, K, V, R projections + K/V shortconv
        llm.matvec(self.q_buf, layer.wq, self.inputs[0]);
        llm.matvec(self.k_buf, layer.wk, self.inputs[1]);
        llm.matvec(self.v_buf, layer.wv, self.inputs[2]);

        const k_hist = self.conv_k[il * kv_dim * hist_depth .. (il + 1) * kv_dim * hist_depth];
        const v_hist = self.conv_v[il * kv_dim * hist_depth .. (il + 1) * kv_dim * hist_depth];

        if (is_swa) {
            convolve(self.k_conv_out, self.k_buf, layer.attn_k_conv, null, k_hist, c.n_conv);
            convolve(self.v_conv_out, self.v_buf, layer.attn_v_conv, null, v_hist, c.n_conv);
        } else {
            llm.matvec(self.dyn_buf, layer.attn_k_conv_proj.?, self.inputs[1]);
            convolve(self.k_conv_out, self.k_buf, layer.attn_k_conv, self.dyn_buf, k_hist, c.n_conv);
            llm.matvec(self.dyn_buf, layer.attn_v_conv_proj.?, self.inputs[2]);
            convolve(self.v_conv_out, self.v_buf, layer.attn_v_conv, self.dyn_buf, v_hist, c.n_conv);
        }

        llm.matvec(self.r_buf, layer.attn_rel, self.inputs[0]);

        clipHeads(self.q_buf, c.head_dim, c.n_head, layer.attn_q_clip, c.qk_clip);
        clipHeads(self.k_conv_out, c.head_dim, c.n_kv_head, null, c.qk_clip);
        for (0..c.n_kv_head) |h| {
            const seg = self.v_conv_out[h * c.head_dim .. (h + 1) * c.head_dim];
            rmsNormNoWeight(seg, seg, c.rms_eps);
        }
        clipHeads(self.r_buf, c.n_relative, c.n_head, layer.attn_rel_clip, c.relative_clip);

        if (!is_swa) {
            for (self.q_buf) |*v| v.* *= tau;
            for (self.r_buf) |*v| v.* *= tau;
        }

        // Write K, V to virtual slot cache
        const slot_base = il * self.max_ctx * kv_dim;
        @memcpy(self.k_cache[slot_base + pos * kv_dim ..][0..kv_dim], self.k_conv_out);
        @memcpy(self.v_cache[slot_base + pos * kv_dim ..][0..kv_dim], self.v_conv_out);

        // Sinks & Attention with relative-position bias
        llm.matvec(self.sinks_buf, layer.attn_sink_proj, self.inputs[0]);

        const start_j: usize = if (is_swa and pos + 1 > c.sliding_window) pos + 1 - c.sliding_window else 0;
        const win_len = pos + 1 - start_j;
        const group = c.n_head / c.n_kv_head;
        const inv_sqrt_hd: f32 = 1.0 / @sqrt(@as(f32, @floatFromInt(c.head_dim)));

        @memset(self.attn_out, 0);
        for (0..c.n_head) |h| {
            const kvh = h / group;
            const qh = self.q_buf[h * c.head_dim ..][0..c.head_dim];
            const rh = self.r_buf[h * c.n_relative ..][0..c.n_relative];
            const sink = self.sinks_buf[h];

            var max_s: f32 = 0.0; // zero sink in softmax
            for (0..win_len) |idx| {
                const j = start_j + idx;
                const kj = self.k_cache[slot_base + j * kv_dim + kvh * c.head_dim ..][0..c.head_dim];
                const qk = llm.dot(qh, kj) * inv_sqrt_hd;
                const dist = pos - j;
                const rb = if (dist < extent) llm.rowDot(layer.attn_rel_bias, dist, rh) else 0.0;
                const sc = qk + rb - sink;
                self.attn_scores[idx] = sc;
                if (sc > max_s) max_s = sc;
            }

            var denom: f32 = @exp(0.0 - max_s);
            for (0..win_len) |idx| {
                const e = @exp(self.attn_scores[idx] - max_s);
                self.attn_scores[idx] = e;
                denom += e;
            }
            const inv_denom = 1.0 / denom;
            const out_h = self.attn_out[h * c.head_dim ..][0..c.head_dim];
            for (0..win_len) |idx| {
                const p_w = self.attn_scores[idx] * inv_denom;
                const j = start_j + idx;
                const vj = self.v_cache[slot_base + j * kv_dim + kvh * c.head_dim ..][0..c.head_dim];
                for (0..c.head_dim) |d| out_h[d] += p_w * vj[d];
            }
        }

        // Output gate, wo, and post-attention shortconv
        llm.matvec(self.gate_buf, layer.wqkv_gate, self.inputs[0]);
        for (0..q_dim) |i| {
            self.attn_out[i] *= sigmoid(self.gate_buf[i]);
        }
        llm.matvec(self.proj_out, layer.wo, self.attn_out);
        const ao_hist = self.conv_ao[il * c.n_embd * hist_depth .. (il + 1) * c.n_embd * hist_depth];
        convolve(self.conv_tmp, self.proj_out, layer.attn_post_conv, null, ao_hist, c.n_conv);

        // Block Attention Residual boundary
        if (ip % c.attn_res_block_size == 0) {
            @memcpy(self.blocks_buf[n_blocks.* * c.n_embd ..][0..c.n_embd], self.inp_sa);
            n_blocks.* += 1;
            @memcpy(self.cur, self.conv_tmp);
        } else {
            for (0..c.n_embd) |i| self.cur[i] = self.inp_sa[i] + self.conv_tmp[i];
        }

        @memcpy(self.ffn_inp, self.cur);

        // MoE input mix + optional loop controller + RMSNorm
        const ffn_one = [1][]f32{self.proj_out};
        self.mixMulti(self.blocks_buf, n_blocks.*, self.cur, layer.ffn_res_query, 1, &ffn_one);
        if (has_msg) {
            self.applyControl(self.proj_out, self.messages[3], &loop.?.ctrl[3]);
        }
        rmsNormInPlace(self.proj_out, layer.ffn_norm, c.rms_eps);

        // MoE routing (sigmoid + optional bias -> top-k -> normalize -> scale)
        llm.matvec(self.router_logits, layer.ffn_gate_inp, self.proj_out);
        for (0..c.n_expert) |e| {
            self.router_probs[e] = sigmoid(self.router_logits[e]);
        }
        for (0..c.n_expert_used) |k| {
            var best_e: usize = 0;
            var best_v: f32 = -std.math.inf(f32);
            for (0..c.n_expert) |e| {
                var used = false;
                for (0..k) |prev| {
                    if (self.sel_experts[prev] == e) {
                        used = true;
                        break;
                    }
                }
                if (used) continue;
                const b: f32 = if (layer.exp_probs_b) |bt| bt.readFloat(e) else 0.0;
                const score = self.router_probs[e] + b;
                if (score > best_v) {
                    best_v = score;
                    best_e = e;
                }
            }
            self.sel_experts[k] = best_e;
        }

        var w_sum: f32 = 0.0;
        for (self.sel_experts) |e| w_sum += self.router_probs[e];
        w_sum += 1e-20;

        @memset(self.moe_acc, 0);
        const gu_rows = 2 * c.n_ff_exp;
        const inv_beta = 1.0 / c.situ_beta;
        const inv_lb = if (c.situ_linear_beta > 0.0) 1.0 / c.situ_linear_beta else 0.0;

        for (self.sel_experts) |e| {
            const ew = (self.router_probs[e] / w_sum) * c.expert_weights_scale;
            const gu_t = expertSlice(layer.ffn_gate_up_exps, e, gu_rows);
            const dn_t = expertSlice(layer.ffn_down_exps, e, c.n_embd);

            llm.matvec(self.moe_gu, gu_t, self.proj_out);
            for (0..c.n_ff_exp) |j| {
                const g = self.moe_gu[j];
                const u = self.moe_gu[c.n_ff_exp + j];
                const act = c.situ_beta * std.math.tanh(g * inv_beta) * sigmoid(g);
                const up_v = if (c.situ_linear_beta > 0.0) c.situ_linear_beta * std.math.tanh(u * inv_lb) else u;
                self.moe_hid[j] = act * up_v;
            }
            llm.matvec(self.moe_exp_out, dn_t, self.moe_hid);
            for (0..c.n_embd) |d| self.moe_acc[d] += ew * self.moe_exp_out[d];
        }

        const fo_hist = self.conv_fo[il * c.n_embd * hist_depth .. (il + 1) * c.n_embd * hist_depth];
        convolve(self.conv_tmp, self.moe_acc, layer.ffn_post_conv, null, fo_hist, c.n_conv);

        for (0..c.n_embd) |i| self.cur[i] = self.ffn_inp[i] + self.conv_tmp[i];
    }

    fn mixMulti(
        self: *Session,
        blocks_buf: []const f32,
        n_blocks: usize,
        cur: []const f32,
        query: llm.Tensor,
        n_q: usize,
        outs: []const []f32,
    ) void {
        const d = self.model.cfg.n_embd;
        const n_states = n_blocks + 1;
        for (0..n_blocks) |b| {
            rmsNormNoWeight(self.mix_states[b * d ..][0..d], blocks_buf[b * d ..][0..d], 1e-6);
        }
        rmsNormNoWeight(self.mix_states[n_blocks * d ..][0..d], cur, 1e-6);

        const inv_sqrt_d: f32 = 1.0 / @sqrt(@as(f32, @floatFromInt(d)));
        for (0..n_q) |qi| {
            var max_s: f32 = -std.math.inf(f32);
            for (0..n_states) |si| {
                const st = self.mix_states[si * d ..][0..d];
                const sc = llm.rowDot(query, qi, st) * inv_sqrt_d;
                self.mix_scores[si] = sc;
                if (sc > max_s) max_s = sc;
            }
            var sum_e: f32 = 0.0;
            for (0..n_states) |si| {
                const e = @exp(self.mix_scores[si] - max_s);
                self.mix_scores[si] = e;
                sum_e += e;
            }
            const inv_s = 1.0 / sum_e;
            @memset(outs[qi], 0);
            for (0..n_states) |si| {
                const p = self.mix_scores[si] * inv_s;
                const st = self.mix_states[si * d ..][0..d];
                for (0..d) |k| outs[qi][k] += p * st[k];
            }
        }
    }

    fn applyControl(self: *Session, cur: []f32, msg: []const f32, ctrl: *const LoopCtrl) void {
        const d = self.model.cfg.n_embd;
        rmsNormNoWeight(self.ctrl_in[0..d], cur, 1e-6);
        rmsNormNoWeight(self.ctrl_in[d .. 2 * d], msg, 1e-6);
        llm.matvec(self.ctrl_g, ctrl.down, self.ctrl_in);
        llm.matvec(self.ctrl_gain, ctrl.gain, self.ctrl_g);
        llm.matvec(self.ctrl_forget, ctrl.forget, self.ctrl_g);
        for (0..d) |i| {
            const gain = std.math.tanh(self.ctrl_gain[i]);
            const forget = std.math.tanh(self.ctrl_forget[i]);
            cur[i] = cur[i] - forget * cur[i] + gain * msg[i];
        }
    }
};

fn expertSlice(t: llm.Tensor, expert_idx: usize, rows_per_expert: usize) llm.Tensor {
    const rb = t.rowBytes();
    const stride = rows_per_expert * rb;
    return .{
        .typ = t.typ,
        .ne0 = t.ne0,
        .ne1 = rows_per_expert,
        .data = t.data[expert_idx * stride ..][0..stride],
    };
}

fn sigmoid(v: f32) f32 {
    return 1.0 / (1.0 + @exp(-v));
}

fn rmsNormNoWeight(out: []f32, x: []const f32, eps: f32) void {
    var ss: f32 = 0.0;
    for (x) |v| ss += v * v;
    const inv = 1.0 / @sqrt(ss / @as(f32, @floatFromInt(x.len)) + eps);
    for (out, x) |*o, v| o.* = v * inv;
}

fn rmsNormInPlace(x: []f32, w: llm.Tensor, eps: f32) void {
    var ss: f32 = 0.0;
    for (x) |v| ss += v * v;
    const inv = 1.0 / @sqrt(ss / @as(f32, @floatFromInt(x.len)) + eps);
    for (x, 0..) |*v, i| v.* = v.* * inv * w.readFloat(i);
}

fn clipHeads(x: []f32, head_dim: usize, n_heads: usize, scale: ?llm.Tensor, threshold: f32) void {
    for (0..n_heads) |h| {
        const off = h * head_dim;
        if (scale) |st| {
            for (0..head_dim) |i| {
                x[off + i] *= st.readFloat(off + i);
            }
        }
        var ss: f32 = 0.0;
        for (0..head_dim) |i| ss += x[off + i] * x[off + i];
        const norm = @sqrt(ss) + 1e-6;
        const factor = std.math.clamp(threshold / norm, 0.0, 1.0);
        for (0..head_dim) |i| x[off + i] *= factor;
    }
}

fn convolve(
    out: []f32,
    cur: []const f32,
    weight: llm.Tensor,
    dynamic: ?[]const f32,
    hist: []f32,
    n_conv: usize,
) void {
    const n_ch = cur.len;
    const hdepth = n_conv - 1;
    const scale: f32 = 1.0 / @sqrt(@as(f32, @floatFromInt((if (dynamic != null) @as(usize, 2) else @as(usize, 1)) * n_conv + 1)));

    const dyn_heads: usize = if (dynamic) |d| d.len / n_conv else 0;
    const hd: usize = if (dyn_heads > 0) n_ch / dyn_heads else 0;

    for (0..n_ch) |c| {
        const hrow = hist[c * hdepth ..][0..hdepth];
        var acc: f32 = 0.0;
        // Static causal taps: k = 0..hdepth-1 use history, k = hdepth uses cur[c]
        for (0..hdepth) |k| {
            acc += hrow[k] * weight.readFloat(c * n_conv + k);
        }
        acc += cur[c] * weight.readFloat(c * n_conv + hdepth);

        // Dynamic per-head taps (lag 0 = cur[c], lag l = hrow[hdepth - l])
        if (dynamic) |d| {
            const h = c / hd;
            const taps = d[h * n_conv ..][0..n_conv];
            acc += cur[c] * taps[0];
            for (1..n_conv) |lag| {
                acc += hrow[hdepth - lag] * taps[lag];
            }
        }

        // Shift history left and append cur[c]
        for (0..hdepth - 1) |k| hrow[k] = hrow[k + 1];
        hrow[hdepth - 1] = cur[c];

        out[c] = (cur[c] + acc) * scale;
    }
}

test "inkling2: NVFP4 dequantRow and rowDot parity" {
    // 1 NVFP4 block = 64 elements = 4 UE4M3 scales + 32 nibble bytes (36 bytes total).
    // UE4M3 0x38 => exp=7, man=0 => raw = 1.0 * 2^0 = 1.0 => scale = 0.5
    // Nibble 0x21 => lo=1 (k=1 -> 0.5), hi=2 (k=2 -> 1.0); 0x9A => lo=10 (-2 -> -1.0), hi=9 (-1 -> -0.5)
    var blk = [_]u8{0} ** 36;
    blk[0] = 0x38;
    blk[1] = 0x38;
    blk[2] = 0x38;
    blk[3] = 0x38;
    blk[4] = 0x21; // elem[0]=0.5, elem[8]=1.0
    blk[5] = 0x9A; // elem[1]=-1.0, elem[9]=-0.5

    const t = llm.Tensor{
        .typ = .nvfp4,
        .ne0 = 64,
        .ne1 = 1,
        .data = &blk,
    };
    var row = [_]f32{0} ** 64;
    llm.dequantRow(t, 0, &row);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), row[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), row[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), row[8], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, -0.5), row[9], 1e-6);

    var x = [_]f32{0} ** 64;
    for (0..64) |i| x[i] = @as(f32, @floatFromInt(i + 1));
    const expected = llm.dot(&row, &x);
    const got = llm.rowDot(t, 0, &x);
    try std.testing.expectApproxEqAbs(expected, got, 1e-5);
}

test "inkling2: tiny-inkling2.ksf looped MoE forward parity" {
    const ksf_blob = @embedFile("../fixtures/tiny-inkling2.ksf");
    const exp_bytes = @embedFile("../fixtures/tiny-inkling2-expected.f32");

    var model = try Model.initFromKsf(std.testing.allocator, ksf_blob);
    defer model.deinit();

    try std.testing.expectEqual(@as(usize, 6), model.cfg.n_layer);
    try std.testing.expectEqual(@as(usize, 10), model.cfg.nSlots());
    try std.testing.expectEqual(@as(usize, 12), model.cfg.n_vocab_unpadded);

    var sess = try Session.init(std.testing.allocator, &model, 16);
    defer sess.deinit();

    const tokens = [_]u32{ 1, 4, 7, 2, 9, 5 };
    const vocab = model.cfg.n_vocab_unpadded;
    try std.testing.expectEqual(tokens.len * vocab * 4, exp_bytes.len);

    var max_err: f32 = 0.0;
    for (tokens, 0..) |tok, pos| {
        try sess.forward(tok, true);
        for (0..vocab) |v| {
            const off = (pos * vocab + v) * 4;
            const exp: f32 = @bitCast(std.mem.readInt(u32, exp_bytes[off..][0..4], .little));
            const err = @abs(sess.logits[v] - exp);
            if (err > max_err) max_err = err;
            try std.testing.expectApproxEqAbs(exp, sess.logits[v], 1e-4);
        }
    }
    try std.testing.expect(max_err < 1e-4);
}

test "inkling2: llm_service end-to-end stream load and generateSync" {
    const llm_service = @import("llm_service.zig");
    const ksf_blob = @embedFile("../fixtures/tiny-inkling2.ksf");

    var svc: llm_service.Service = .{};
    defer svc.unload();

    try svc.startStream(ksf_blob.len, "tiny-inkling2.ksf", 32, null);
    svc.writeStreamChunk(0, ksf_blob);
    svc.finishLoad();

    try std.testing.expectEqual(llm_service.Phase.ready, svc.phase);
    try std.testing.expect(svc.is_inkling2);
    try std.testing.expectEqualStrings("Inkling2Tiny", svc.name());

    var out: [64]u8 = undefined;
    const res = try svc.generateSync("ab", 4, &out);
    try std.testing.expect(res.tokens > 0);
    try std.testing.expect(res.text.len > 0);
}
