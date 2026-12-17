//! Time series forecast lane: the TimesFM 2.5 forward pass.
//!
//! The numbers match the Hugging Face reference (transformers/models/timesfm2_5) on a fixed
//! input series, so the kernel and the PyTorch model agree step by step.
//!
//! Every weight matrix is read once per forecast. All patches go through a matrix as one
//! matmul over the patch rows, and the flip invariance pair rides in the same batch, so the
//! weight traffic does not grow with the patch count.

const std = @import("std");
const llm = @import("llm.zig");
const ksf = @import("ksf.zig");
const cpuid = @import("cpuid.zig");

pub const ARCH = "timesfm25";
pub const MAX_QUANTILES = 16;
/// Packed config blob: 8 u32 header fields plus MAX_QUANTILES f32 quantile levels.
pub const CONFIG_BLOB_LEN = 8 * 4 + MAX_QUANTILES * 4;
/// Offset of the config blob inside a KSF header file. The blob sits at the start of the
/// reserved area, which begins at file offset 296; hp_version 3 claims 296..308 for the
/// LFM3 sliding-window settings, but a timesfm25 file stays hp_version 1, so its blob
/// keeps starting at file offset 296.
pub const KSF_CONFIG_OFFSET = 296;
/// The reference uses this value for the safe scale and for the statistics floor.
const TOLERANCE: f32 = 1e-6;

pub const Config = struct {
    patch_len: usize = 0,
    context_len: usize = 0,
    horizon_len: usize = 0,
    output_quantile_len: usize = 0,
    decode_index: usize = 0,
    num_quantiles: usize = 0,
    hidden: usize = 0,
    layers: usize = 0,
    heads: usize = 0,
    kv_heads: usize = 0,
    head_dim: usize = 0,
    intermediate: usize = 0,
    rms_eps: f32 = 1e-6,
    rope_base: f32 = 10000.0,
    force_flip_invariance: bool = true,
    infer_is_positive: bool = true,
    use_continuous_quantile_head: bool = true,
    use_bias: bool = false,
    quantiles: [MAX_QUANTILES]f32 = [_]f32{0} ** MAX_QUANTILES,

    pub fn patches(self: Config) usize {
        if (self.patch_len == 0) return 0;
        return self.context_len / self.patch_len;
    }
};

/// One residual block: input layer, activation, output layer, and the residual path.
pub const BlockWeights = struct {
    input: llm.Tensor,
    output: llm.Tensor,
    residual: llm.Tensor,
    input_bias: ?llm.Tensor = null,
    output_bias: ?llm.Tensor = null,
    residual_bias: ?llm.Tensor = null,
};

pub const LayerWeights = struct {
    q: llm.Tensor,
    k: llm.Tensor,
    v: llm.Tensor,
    o: llm.Tensor,
    q_norm: llm.Tensor,
    k_norm: llm.Tensor,
    attn_scale: llm.Tensor,
    ffn_up: llm.Tensor,
    ffn_down: llm.Tensor,
    attn_norm: llm.Tensor,
    post_attn_norm: llm.Tensor,
    pre_ffn_norm: llm.Tensor,
    post_ffn_norm: llm.Tensor,
};

pub const Model = struct {
    alloc: std.mem.Allocator,
    cfg: Config,
    blob: []const u8,
    gguf: ?llm.Gguf = null,
    layers: []LayerWeights,
    input_ff: BlockWeights,
    head_point: BlockWeights,
    head_quantile: BlockWeights,
    /// Bytes of weight data read by one forecast.
    weight_bytes: usize = 0,

    pub fn deinit(self: *Model) void {
        if (self.gguf) |*g| {
            g.kvs.deinit(self.alloc);
            g.tensors.deinit(self.alloc);
        }
        self.alloc.free(self.layers);
        self.* = undefined;
    }
};

pub const Forecast = struct {
    /// Point forecast, one value per horizon step (the decode index channel).
    point: []f32,
    /// Every quantile channel, horizon_len * num_quantiles values.
    channels: []f32,
};

fn readU32(blob: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, blob[off..][0..4], .little);
}

fn readF32(blob: []const u8, off: usize) f32 {
    return @bitCast(readU32(blob, off));
}

/// Fills the lane specific fields from the packed config blob.
pub fn parseConfigBlob(blob: []const u8, cfg: *Config) !void {
    if (blob.len < CONFIG_BLOB_LEN) return error.BadConfig;
    cfg.patch_len = readU32(blob, 0);
    cfg.context_len = readU32(blob, 4);
    cfg.horizon_len = readU32(blob, 8);
    cfg.output_quantile_len = readU32(blob, 12);
    cfg.decode_index = readU32(blob, 16);
    cfg.num_quantiles = readU32(blob, 20);
    const flags = readU32(blob, 24);
    cfg.force_flip_invariance = flags & 1 != 0;
    cfg.infer_is_positive = flags & 2 != 0;
    cfg.use_continuous_quantile_head = flags & 4 != 0;
    cfg.use_bias = flags & 8 != 0;
    for (0..MAX_QUANTILES) |i| cfg.quantiles[i] = readF32(blob, 32 + i * 4);
}

fn requireArch(arch: []const u8) !void {
    if (!std.mem.eql(u8, arch, ARCH)) return error.NotATimesFmModel;
}

/// Loads a model from a GGUF blob written by tools/timesfm25_to_gguf.py.
pub fn initFromGguf(alloc: std.mem.Allocator, blob: []const u8) !Model {
    var g = try llm.Gguf.parse(alloc, blob);
    errdefer {
        g.kvs.deinit(alloc);
        g.tensors.deinit(alloc);
    }
    const arch = g.getString("general.architecture") orelse return error.NotATimesFmModel;
    try requireArch(arch);

    var cfg = Config{};
    const config_bin = g.getString("timesfm25.config_bin") orelse return error.MissingConfig;
    try parseConfigBlob(config_bin, &cfg);
    cfg.layers = @intCast(g.archInt(ARCH, "block_count") orelse 0);
    cfg.hidden = @intCast(g.archInt(ARCH, "embedding_length") orelse 0);
    cfg.intermediate = @intCast(g.archInt(ARCH, "feed_forward_length") orelse 0);
    cfg.heads = @intCast(g.archInt(ARCH, "attention.head_count") orelse 0);
    const kv_count = g.archInt(ARCH, "attention.head_count_kv");
    cfg.kv_heads = if (kv_count) |v| @intCast(v) else cfg.heads;
    cfg.head_dim = @intCast(g.archInt(ARCH, "attention.key_length") orelse 0);
    cfg.rms_eps = @floatCast(g.archFloat(ARCH, "attention.layer_norm_rms_epsilon") orelse 1e-6);
    cfg.rope_base = @floatCast(g.archFloat(ARCH, "rope.freq_base") orelse 10000.0);
    if (cfg.layers == 0 or cfg.hidden == 0 or cfg.heads == 0 or cfg.head_dim == 0) return error.BadConfig;

    const layers = try alloc.alloc(LayerWeights, cfg.layers);
    errdefer alloc.free(layers);
    for (layers, 0..) |*l, i| {
        var prefix_buf: [32]u8 = undefined;
        var name_buf: [96]u8 = undefined;
        const p = std.fmt.bufPrint(&prefix_buf, "blk.{d}.", .{i}) catch return error.BadShape;
        l.* = .{
            .q = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}attn_q.weight", .{p})),
            .k = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}attn_k.weight", .{p})),
            .v = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}attn_v.weight", .{p})),
            .o = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}attn_output.weight", .{p})),
            .q_norm = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}attn_q_norm.weight", .{p})),
            .k_norm = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}attn_k_norm.weight", .{p})),
            .attn_scale = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}attn_scale.weight", .{p})),
            .ffn_up = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}ffn_up.weight", .{p})),
            .ffn_down = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}ffn_down.weight", .{p})),
            .attn_norm = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}attn_norm.weight", .{p})),
            .post_attn_norm = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}post_attn_norm.weight", .{p})),
            .pre_ffn_norm = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}pre_ffn_norm.weight", .{p})),
            .post_ffn_norm = try g.tensor(try std.fmt.bufPrint(&name_buf, "{s}post_ffn_norm.weight", .{p})),
        };
    }

    var model = Model{
        .alloc = alloc,
        .cfg = cfg,
        .blob = blob,
        .gguf = g,
        .layers = layers,
        .input_ff = .{
            .input = try g.tensor("input_ff.input.weight"),
            .output = try g.tensor("input_ff.output.weight"),
            .residual = try g.tensor("input_ff.residual.weight"),
            .input_bias = g.tensorOpt("input_ff.input.bias") catch null,
            .output_bias = g.tensorOpt("input_ff.output.bias") catch null,
            .residual_bias = g.tensorOpt("input_ff.residual.bias") catch null,
        },
        .head_point = .{
            .input = try g.tensor("head_point.input.weight"),
            .output = try g.tensor("head_point.output.weight"),
            .residual = try g.tensor("head_point.residual.weight"),
            .input_bias = g.tensorOpt("head_point.input.bias") catch null,
            .output_bias = g.tensorOpt("head_point.output.bias") catch null,
            .residual_bias = g.tensorOpt("head_point.residual.bias") catch null,
        },
        .head_quantile = .{
            .input = try g.tensor("head_quantile.input.weight"),
            .output = try g.tensor("head_quantile.output.weight"),
            .residual = try g.tensor("head_quantile.residual.weight"),
            .input_bias = g.tensorOpt("head_quantile.input.bias") catch null,
            .output_bias = g.tensorOpt("head_quantile.output.bias") catch null,
            .residual_bias = g.tensorOpt("head_quantile.residual.bias") catch null,
        },
    };
    model.weight_bytes = ggufWeightBytes(&g);
    return model;
}

fn ggufWeightBytes(g: *const llm.Gguf) usize {
    var total: usize = 0;
    var it = g.tensors.iterator();
    while (it.next()) |entry| {
        const d = entry.value_ptr.*;
        const n_elems = d.ne[0] * d.ne[1] * d.ne[2] * d.ne[3];
        total += switch (d.typ) {
            .f32 => n_elems * 4,
            .f16, .bf16 => n_elems * 2,
            .q8_0 => (n_elems / 32) * 34,
            .q4_0 => (n_elems / 32) * 18,
            .q4_1 => (n_elems / 32) * 20,
            .q5_0 => (n_elems / 32) * 22,
            .q4_k => (n_elems / 256) * 144,
            .q5_k => (n_elems / 256) * 176,
            .q6_k => (n_elems / 256) * 210,
            else => n_elems * 4,
        };
    }
    return total;
}

/// Loads a model from a KSF blob written by tools/gguf_to_ksf.py.
pub fn initFromKsf(alloc: std.mem.Allocator, blob: []const u8) !Model {
    if (blob.len < ksf.SECTOR_SIZE) return error.BadShape;
    // The tensor table is read as a struct, so the blob must start on an aligned address.
    if (@intFromPtr(blob.ptr) % 8 != 0) return error.BadShape;
    _ = ksf.verify(blob, 0) catch return error.BadShape;
    const hdr = ksf.parseHeaderSector(@ptrCast(blob[0..ksf.SECTOR_SIZE])) orelse return error.BadShape;
    try requireArch(hdr.getArch());

    var cfg = Config{};
    try parseConfigBlob(std.mem.asBytes(hdr)[KSF_CONFIG_OFFSET..][0..CONFIG_BLOB_LEN], &cfg);
    cfg.layers = hdr.n_layer;
    cfg.hidden = hdr.n_embd;
    cfg.intermediate = hdr.n_ffn;
    cfg.heads = hdr.n_head;
    cfg.kv_heads = if (hdr.n_kv_head != 0) hdr.n_kv_head else hdr.n_head;
    cfg.head_dim = if (hdr.head_dim != 0) hdr.head_dim else hdr.n_embd / hdr.n_head;
    cfg.rms_eps = hdr.rms_eps;
    cfg.rope_base = hdr.rope_base;
    if (cfg.layers == 0 or cfg.hidden == 0 or cfg.heads == 0) return error.BadConfig;

    const descs = ksf.parseTensorTable(blob, hdr.tensor_table_lba, hdr.tensor_count);
    if (descs.len != hdr.tensor_count) return error.BadShape;

    const get = struct {
        fn tensor(b: []const u8, ds: []const ksf.TensorDesc, name: []const u8) !llm.Tensor {
            const desc = ksf.findTensor(ds, name) orelse return error.MissingTensor;
            const start = std.math.mul(usize, desc.lba_offset, ksf.SECTOR_SIZE) catch return error.BadShape;
            const end = std.math.add(usize, start, desc.byte_size) catch return error.BadShape;
            if (end > b.len) return error.BadShape;
            const rows = if (desc.n_dims >= 3)
                @as(usize, desc.dims[1]) * @as(usize, desc.dims[2])
            else if (desc.n_dims > 1)
                @as(usize, desc.dims[1])
            else
                1;
            return llm.Tensor{
                .typ = @enumFromInt(@intFromEnum(desc.data_type)),
                .ne0 = @as(usize, desc.dims[0]),
                .ne1 = rows,
                .data = b[start..][0..@as(usize, desc.byte_size)],
            };
        }
    }.tensor;

    // The optional bias rows follow the GGUF loader: a model without biases keeps them unset.
    const tensorOpt = struct {
        fn tensor(b: []const u8, ds: []const ksf.TensorDesc, name: []const u8) ?llm.Tensor {
            const desc = ksf.findTensor(ds, name) orelse return null;
            const start = std.math.mul(usize, desc.lba_offset, ksf.SECTOR_SIZE) catch return null;
            const end = std.math.add(usize, start, desc.byte_size) catch return null;
            if (end > b.len) return null;
            const rows = if (desc.n_dims >= 3)
                @as(usize, desc.dims[1]) * @as(usize, desc.dims[2])
            else if (desc.n_dims > 1)
                @as(usize, desc.dims[1])
            else
                1;
            return llm.Tensor{
                .typ = @enumFromInt(@intFromEnum(desc.data_type)),
                .ne0 = @as(usize, desc.dims[0]),
                .ne1 = rows,
                .data = b[start..][0..@as(usize, desc.byte_size)],
            };
        }
    }.tensor;

    const layers = try alloc.alloc(LayerWeights, cfg.layers);
    errdefer alloc.free(layers);
    for (layers, 0..) |*l, i| {
        var prefix_buf: [32]u8 = undefined;
        var name_buf: [96]u8 = undefined;
        const p = std.fmt.bufPrint(&prefix_buf, "blk.{d}.", .{i}) catch return error.BadShape;
        l.* = .{
            .q = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}attn_q.weight", .{p})),
            .k = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}attn_k.weight", .{p})),
            .v = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}attn_v.weight", .{p})),
            .o = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}attn_output.weight", .{p})),
            .q_norm = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}attn_q_norm.weight", .{p})),
            .k_norm = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}attn_k_norm.weight", .{p})),
            .attn_scale = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}attn_scale.weight", .{p})),
            .ffn_up = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}ffn_up.weight", .{p})),
            .ffn_down = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}ffn_down.weight", .{p})),
            .attn_norm = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}attn_norm.weight", .{p})),
            .post_attn_norm = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}post_attn_norm.weight", .{p})),
            .pre_ffn_norm = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}pre_ffn_norm.weight", .{p})),
            .post_ffn_norm = try get(blob, descs, try std.fmt.bufPrint(&name_buf, "{s}post_ffn_norm.weight", .{p})),
        };
    }

    var total: usize = 0;
    for (descs) |d| total += @intCast(d.byte_size);

    return .{
        .alloc = alloc,
        .cfg = cfg,
        .blob = blob,
        .layers = layers,
        .input_ff = .{
            .input = try get(blob, descs, "input_ff.input.weight"),
            .output = try get(blob, descs, "input_ff.output.weight"),
            .residual = try get(blob, descs, "input_ff.residual.weight"),
            .input_bias = tensorOpt(blob, descs, "input_ff.input.bias"),
            .output_bias = tensorOpt(blob, descs, "input_ff.output.bias"),
            .residual_bias = tensorOpt(blob, descs, "input_ff.residual.bias"),
        },
        .head_point = .{
            .input = try get(blob, descs, "head_point.input.weight"),
            .output = try get(blob, descs, "head_point.output.weight"),
            .residual = try get(blob, descs, "head_point.residual.weight"),
            .input_bias = tensorOpt(blob, descs, "head_point.input.bias"),
            .output_bias = tensorOpt(blob, descs, "head_point.output.bias"),
            .residual_bias = tensorOpt(blob, descs, "head_point.residual.bias"),
        },
        .head_quantile = .{
            .input = try get(blob, descs, "head_quantile.input.weight"),
            .output = try get(blob, descs, "head_quantile.output.weight"),
            .residual = try get(blob, descs, "head_quantile.residual.weight"),
            .input_bias = tensorOpt(blob, descs, "head_quantile.input.bias"),
            .output_bias = tensorOpt(blob, descs, "head_quantile.output.bias"),
            .residual_bias = tensorOpt(blob, descs, "head_quantile.residual.bias"),
        },
        .weight_bytes = total,
    };
}

fn swishInPlace(v: []f32) void {
    for (v) |*x| {
        if (x.* < -80.0) {
            x.* = 0.0;
            continue;
        }
        x.* = x.* / (1.0 + @exp(-x.*));
    }
}

fn softplus(x: f32) f32 {
    if (x > 20.0) return x;
    return @log(1.0 + @exp(x));
}

/// The rotary table of one position. The cosines and the sines depend on the position and
/// the head dim only, so one table serves every head and every sequence of a position.
const RopeTable = struct {
    cs: [64]f32 = undefined,
    sn: [64]f32 = undefined,
    pairs: usize = 0,

    /// Builds the table of one position. The values match the rotary kernel of the
    /// language model lane.
    fn build(hd: usize, pos: usize, base: f32) RopeTable {
        var self = RopeTable{ .pairs = hd / 2 };
        const ln_base = @log(base);
        for (0..self.pairs) |i| {
            const freq = @exp(-ln_base * @as(f32, @floatFromInt(2 * i)) / @as(f32, @floatFromInt(hd)));
            const theta = @as(f32, @floatFromInt(pos)) * freq;
            self.cs[i] = @cos(theta);
            self.sn[i] = @sin(theta);
        }
        return self;
    }

    /// Rotates one head of the row with the table.
    fn apply(self: *const RopeTable, x: []f32) void {
        const half = self.pairs;
        for (0..half) |i| {
            const cs = self.cs[i];
            const sn = self.sn[i];
            const a = x[i];
            const b = x[i + half];
            x[i] = a * cs - b * sn;
            x[i + half] = a * sn + b * cs;
        }
    }
};

/// Adds one bias row to every row of a (rows x cols) buffer.
fn addBiasRows(out: []f32, rows: usize, cols: usize, bias: ?llm.Tensor, tmp: []f32) void {
    const b = bias orelse return;
    if (tmp.len < cols) return;
    llm.dequantRow(b, 0, tmp[0..cols]);
    for (0..rows) |r| {
        const row = out[r * cols ..][0..cols];
        for (row, tmp[0..cols]) |*o, bv| o.* += bv;
    }
}

/// Runs one matrix over a batch of rows. The batch is split into chunks that the Q8_0
/// kernel takes, so the fast integer path stays on for a long series.
fn matvecRows(out: []f32, w: llm.Tensor, x: []const f32, rows: usize) void {
    var r0: usize = 0;
    while (r0 < rows) {
        const n = @min(llm.SEQ_CHUNK, rows - r0);
        llm.matvecSeq(out[r0 * w.ne1 ..][0 .. n * w.ne1], w, x[r0 * w.ne0 ..][0 .. n * w.ne0], n);
        r0 += n;
    }
}

/// Runs the input block over a batch of patch rows.
fn runInputBlock(w: *const BlockWeights, x: []const f32, tmp: []f32, tmp2: []f32, out: []f32, rows: usize, hidden: usize, bias_tmp: []f32) void {
    matvecRows(tmp[0 .. rows * hidden], w.input, x, rows);
    addBiasRows(tmp[0 .. rows * hidden], rows, hidden, w.input_bias, bias_tmp);
    swishInPlace(tmp[0 .. rows * hidden]);
    matvecRows(tmp2[0 .. rows * hidden], w.output, tmp, rows);
    addBiasRows(tmp2[0 .. rows * hidden], rows, hidden, w.output_bias, bias_tmp);
    matvecRows(out[0 .. rows * hidden], w.residual, x, rows);
    addBiasRows(out[0 .. rows * hidden], rows, hidden, w.residual_bias, bias_tmp);
    for (out[0 .. rows * hidden], tmp2[0 .. rows * hidden]) |*o, v| o.* += v;
}

/// Runs an output head over the rows of the last patch.
fn runHead(w: *const BlockWeights, x: []const f32, mid: []f32, out: []f32, res: []f32, rows: usize, hidden: usize, out_dim: usize, bias_tmp: []f32) void {
    matvecRows(mid[0 .. rows * hidden], w.input, x, rows);
    addBiasRows(mid[0 .. rows * hidden], rows, hidden, w.input_bias, bias_tmp);
    swishInPlace(mid[0 .. rows * hidden]);
    matvecRows(out[0 .. rows * out_dim], w.output, mid, rows);
    addBiasRows(out[0 .. rows * out_dim], rows, out_dim, w.output_bias, bias_tmp);
    matvecRows(res[0 .. rows * out_dim], w.residual, x, rows);
    addBiasRows(res[0 .. rows * out_dim], rows, out_dim, w.residual_bias, bias_tmp);
    for (out[0 .. rows * out_dim], res[0 .. rows * out_dim]) |*o, v| o.* += v;
}

/// Per stage timings of one forecast, in TSC ticks. The host benchmark fills this.
pub const Profile = struct {
    /// The scratch allocations of one forecast.
    alloc: u64 = 0,
    /// Preprocess: pad, normalize, patch statistics, and the token rows.
    prep: u64 = 0,
    /// The input block.
    input_block: u64 = 0,
    /// Every decoder layer.
    layers: u64 = 0,
    /// The attention part of every layer.
    attn: u64 = 0,
    /// The feed forward part of every layer.
    ffn: u64 = 0,
    /// The output heads.
    heads: u64 = 0,
    /// The tail: denormalize, flip invariance, and the quantile channels.
    post: u64 = 0,
    /// The attention part of one layer.
    layer_attn: [MAX_LAYERS]u64 = [_]u64{0} ** MAX_LAYERS,
    /// The feed forward part of one layer.
    layer_ffn: [MAX_LAYERS]u64 = [_]u64{0} ** MAX_LAYERS,
    /// The query, key and value matmuls of every layer.
    qkv: u64 = 0,
    /// The rotary position and the head norms of every layer.
    rope: u64 = 0,
    /// The attention scores and the value sum of every layer.
    scores: u64 = 0,
};

/// The active stage timer. The kernel leaves it unset, so the forecast path has no timers.
pub var profile: ?*Profile = null;

/// Marks the stage boundaries of the forecast path.
const StageTimer = struct {
    prof: ?*Profile,
    mark: u64 = 0,

    fn start(self: *StageTimer) void {
        if (self.prof != null) self.mark = cpuid.CpuFeatures.rdtsc();
    }

    /// The current tick count. The caller uses it for a span that holds other spans.
    fn now(_: *StageTimer) u64 {
        return cpuid.CpuFeatures.rdtsc();
    }

    /// Adds the time since the last mark to the field and starts a new mark.
    fn add(self: *StageTimer, field: *u64) void {
        if (self.prof != null) {
            const tick = cpuid.CpuFeatures.rdtsc();
            field.* += tick - self.mark;
            self.mark = tick;
        }
    }
};

/// One forecast over a context series. The point forecast lands in point_out and every
/// quantile channel lands in channels_out.
pub fn forecast(self: *const Model, series: []const f32, point_out: []f32, channels_out: []f32) !void {
    const cfg = self.cfg;
    if (series.len == 0) return error.BadInput;
    if (cfg.patch_len == 0 or cfg.context_len == 0 or cfg.context_len % cfg.patch_len != 0) return error.BadConfig;
    if (cfg.num_quantiles == 0 or cfg.num_quantiles > MAX_QUANTILES) return error.BadConfig;
    if (cfg.heads == 0 or cfg.kv_heads == 0 or cfg.heads % cfg.kv_heads != 0) return error.BadConfig;

    const alloc = self.alloc;
    const P = cfg.patches();
    const H = cfg.hidden;
    const I = cfg.intermediate;
    const nh = cfg.heads;
    const hd = cfg.head_dim;
    const n_rep = nh / cfg.kv_heads;
    const qkv_dim = nh * hd;
    const kv_dim = cfg.kv_heads * hd;
    const Q = cfg.num_quantiles;
    const seqs: usize = if (cfg.force_flip_invariance) 2 else 1;

    // The padded patches hold no data. The attention masks their keys, and no other patch
    // reads them, so the forecast only needs the live patches at the end of the context.
    // The batch holds those and nothing else, which keeps a short series cheap.
    const n_series = @min(series.len, cfg.context_len);
    const front_pad = cfg.context_len - n_series;
    const num_masked = front_pad / cfg.patch_len;
    const live = P - num_masked;
    const B = live * seqs;

    if (point_out.len < cfg.horizon_len) return error.BadInput;
    if (channels_out.len < cfg.horizon_len * Q) return error.BadInput;

    var timer = StageTimer{ .prof = profile };
    timer.start();

    const padded = try alloc.alloc(f32, cfg.context_len);
    defer alloc.free(padded);
    const normed = try alloc.alloc(f32, cfg.context_len);
    defer alloc.free(normed);
    const tok = try alloc.alloc(f32, B * 2 * cfg.patch_len);
    defer alloc.free(tok);
    const hidden = try alloc.alloc(f32, B * H);
    defer alloc.free(hidden);
    const tmp = try alloc.alloc(f32, B * H);
    defer alloc.free(tmp);
    const tmp2 = try alloc.alloc(f32, B * H);
    defer alloc.free(tmp2);
    const qbuf = try alloc.alloc(f32, B * qkv_dim);
    defer alloc.free(qbuf);
    const kbuf = try alloc.alloc(f32, B * kv_dim);
    defer alloc.free(kbuf);
    const vbuf = try alloc.alloc(f32, B * kv_dim);
    defer alloc.free(vbuf);
    const attn = try alloc.alloc(f32, B * qkv_dim);
    defer alloc.free(attn);
    const ff = try alloc.alloc(f32, B * I);
    defer alloc.free(ff);
    const scores = try alloc.alloc(f32, nh * live * live);
    defer alloc.free(scores);
    const head_in = try alloc.alloc(f32, seqs * H);
    defer alloc.free(head_in);
    const head_mid = try alloc.alloc(f32, seqs * H);
    defer alloc.free(head_mid);
    const head_out = try alloc.alloc(f32, seqs * cfg.horizon_len * Q);
    defer alloc.free(head_out);
    const head_res = try alloc.alloc(f32, seqs * cfg.horizon_len * Q);
    defer alloc.free(head_res);
    const spread_out = try alloc.alloc(f32, seqs * cfg.output_quantile_len * Q);
    defer alloc.free(spread_out);
    const spread_res = try alloc.alloc(f32, seqs * cfg.output_quantile_len * Q);
    defer alloc.free(spread_res);
    const bias_tmp = try alloc.alloc(f32, @max(H, @max(qkv_dim, I)));
    defer alloc.free(bias_tmp);
    const head_bias_tmp = try alloc.alloc(f32, @max(H, cfg.horizon_len * Q));
    defer alloc.free(head_bias_tmp);
    const spread_bias_tmp = try alloc.alloc(f32, @max(H, cfg.output_quantile_len * Q));
    defer alloc.free(spread_bias_tmp);
    const spread_avg = try alloc.alloc(f32, cfg.output_quantile_len * Q);
    defer alloc.free(spread_avg);
    const scale_buf = try alloc.alloc(f32, hd);
    defer alloc.free(scale_buf);
    const rope_tables = try alloc.alloc(RopeTable, live);
    defer alloc.free(rope_tables);
    for (rope_tables, 0..) |*table, t| {
        table.* = RopeTable.build(hd, t, cfg.rope_base);
    }
    const norm_buf = try alloc.alloc(f32, hd);
    defer alloc.free(norm_buf);
    const patch_mu = try alloc.alloc(f32, P);
    defer alloc.free(patch_mu);
    const patch_sigma = try alloc.alloc(f32, P);
    defer alloc.free(patch_sigma);
    const channels = try alloc.alloc(f32, cfg.horizon_len * Q);
    defer alloc.free(channels);
    if (timer.prof) |p| timer.add(&p.alloc);

    // 1. Preprocess: keep the tail of the series and pad the front with zeros.
    @memset(padded, 0);
    @memcpy(padded[front_pad..][0..n_series], series[series.len - n_series ..]);
    var input_min: f32 = padded[front_pad];
    for (padded[front_pad..][0..n_series]) |v| input_min = @min(input_min, v);

    // 2. Global statistics of the padded series, then the reversible normalization.
    var sum: f64 = 0;
    for (padded) |v| sum += v;
    const mu_global: f32 = @floatCast(sum / @as(f64, @floatFromInt(padded.len)));
    var var_sum: f64 = 0;
    for (padded) |v| {
        const d = @as(f64, v) - @as(f64, mu_global);
        var_sum += d * d;
    }
    const denom: f64 = if (padded.len > 1) @as(f64, @floatFromInt(padded.len - 1)) else 1.0;
    const sigma_global: f32 = @floatCast(@sqrt(var_sum / denom));
    const safe_global: f32 = if (sigma_global < TOLERANCE) 1.0 else sigma_global;
    for (padded, 0..) |v, i| normed[i] = (v - mu_global) / safe_global;

    // 3. Running statistics per patch over the valid values of the normalized series.
    var count: usize = 0;
    var run_mean: f32 = 0;
    var run_m2: f64 = 0;
    for (0..P) |p| {
        const base = p * cfg.patch_len;
        for (0..cfg.patch_len) |i| {
            const idx = base + i;
            if (idx < front_pad) continue;
            const v = normed[idx];
            count += 1;
            const delta = v - run_mean;
            run_mean += delta / @as(f32, @floatFromInt(count));
            run_m2 += @as(f64, delta) * @as(f64, v - run_mean);
        }
        patch_mu[p] = run_mean;
        patch_sigma[p] = if (count > 0) @floatCast(@sqrt(run_m2 / @as(f64, @floatFromInt(count)))) else 0.0;
    }

    // 4. Tokenizer input: the patch normalized by its own statistics, plus the patch mask.
    // The flipped sequence carries the negated values and the same mask. The live patches
    // keep the position they have in the context, because the padded ones are dropped.
    for (0..live) |lp| {
        const p = num_masked + lp;
        const base = p * cfg.patch_len;
        const row = lp * 2 * cfg.patch_len;
        const safe_patch: f32 = if (patch_sigma[p] < TOLERANCE) 1.0 else patch_sigma[p];
        for (0..cfg.patch_len) |i| {
            const idx = base + i;
            const masked = idx < front_pad;
            const v = if (masked) 0.0 else (normed[idx] - patch_mu[p]) / safe_patch;
            tok[row + i] = v;
            tok[row + cfg.patch_len + i] = if (masked) 1.0 else 0.0;
            if (seqs == 2) {
                const frow = (live + lp) * 2 * cfg.patch_len;
                tok[frow + i] = -v;
                tok[frow + cfg.patch_len + i] = tok[row + cfg.patch_len + i];
            }
        }
    }

    // 5. Input block: one matmul over the patch rows.
    if (timer.prof) |p| timer.add(&p.prep);
    runInputBlock(&self.input_ff, tok, tmp, tmp2, hidden, B, H, bias_tmp);
    if (timer.prof) |p| timer.add(&p.input_block);

    // 6. Decoder layers.
    for (self.layers, 0..) |layer, li| {
        // Attention.
        const attn_start = timer.now();
        for (0..B) |r| {
            llm.rmsNorm(tmp[r * H ..][0..H], hidden[r * H ..][0..H], layer.attn_norm, cfg.rms_eps);
        }
        timer.start();
        matvecRows(qbuf[0 .. B * qkv_dim], layer.q, tmp, B);
        matvecRows(kbuf[0 .. B * kv_dim], layer.k, tmp, B);
        matvecRows(vbuf[0 .. B * kv_dim], layer.v, tmp, B);
        if (timer.prof) |p| timer.add(&p.qkv);

        llm.dequantRow(layer.attn_scale, 0, scale_buf);
        for (scale_buf) |*s| s.* = softplus(s.*) * 1.442695041 / @sqrt(@as(f32, @floatFromInt(hd)));

        for (0..seqs) |s| {
            const base = s * live;
            for (0..nh) |head| {
                const kv_head = head / n_rep;
                for (0..live) |t| {
                    const qrow = qbuf[(base + t) * qkv_dim + head * hd ..][0..hd];
                    const krow = kbuf[(base + t) * kv_dim + kv_head * hd ..][0..hd];
                    rope_tables[t].apply(qrow);
                    rope_tables[t].apply(krow);
                    llm.rmsNorm(norm_buf, qrow, layer.q_norm, cfg.rms_eps);
                    @memcpy(qrow, norm_buf);
                    llm.rmsNorm(norm_buf, krow, layer.k_norm, cfg.rms_eps);
                    @memcpy(krow, norm_buf);
                    for (0..hd) |i| qrow[i] *= scale_buf[i];
                }
                if (timer.prof) |p| timer.add(&p.rope);
                // Attention weights: causal over the live patches.
                for (0..live) |t| {
                    const srow = scores[(head * live + t) * live ..][0..live];
                    for (0..live) |j| {
                        if (j > t) {
                            srow[j] = -1e30;
                        } else {
                            const qrow = qbuf[(base + t) * qkv_dim + head * hd ..][0..hd];
                            const krow = kbuf[(base + j) * kv_dim + kv_head * hd ..][0..hd];
                            srow[j] = llm.dot(qrow, krow);
                        }
                    }
                    llm.softmax(srow);
                    const orow = attn[(base + t) * qkv_dim + head * hd ..][0..hd];
                    for (0..hd) |i| {
                        var acc: f32 = 0;
                        for (0..live) |j| {
                            acc += srow[j] * vbuf[(base + j) * kv_dim + kv_head * hd + i];
                        }
                        orow[i] = acc;
                    }
                }
                if (timer.prof) |p| timer.add(&p.scores);
            }
        }

        matvecRows(tmp2[0 .. B * H], layer.o, attn, B);
        for (0..B) |r| {
            llm.rmsNorm(tmp[r * H ..][0..H], tmp2[r * H ..][0..H], layer.post_attn_norm, cfg.rms_eps);
            for (tmp[r * H ..][0..H], hidden[r * H ..][0..H]) |*norm, *v| norm.* += v.*;
        }
        @memcpy(hidden[0 .. B * H], tmp[0 .. B * H]);
        const attn_end = timer.now();

        // Feed forward.
        for (0..B) |r| {
            llm.rmsNorm(tmp[r * H ..][0..H], hidden[r * H ..][0..H], layer.pre_ffn_norm, cfg.rms_eps);
        }
        matvecRows(ff[0 .. B * I], layer.ffn_up, tmp, B);
        swishInPlace(ff);
        matvecRows(tmp2[0 .. B * H], layer.ffn_down, ff, B);
        for (0..B) |r| {
            llm.rmsNorm(tmp[r * H ..][0..H], tmp2[r * H ..][0..H], layer.post_ffn_norm, cfg.rms_eps);
            for (tmp[r * H ..][0..H], hidden[r * H ..][0..H]) |*norm, *v| norm.* += v.*;
        }
        @memcpy(hidden[0 .. B * H], tmp[0 .. B * H]);
        if (timer.prof) |p| {
            p.layer_attn[li] = attn_end - attn_start;
            p.layer_ffn[li] = timer.now() - attn_end;
            p.layers += p.layer_attn[li] + p.layer_ffn[li];
            p.attn += p.layer_attn[li];
            p.ffn += p.layer_ffn[li];
        }
    }
    timer.start();

    // 7. Output heads on the last patch of every sequence.
    for (0..seqs) |s| {
        const src = (s * live + live - 1) * H;
        @memcpy(head_in[s * H ..][0..H], hidden[src..][0..H]);
    }
    runHead(&self.head_point, head_in, head_mid, head_out, head_res, seqs, H, cfg.horizon_len * Q, head_bias_tmp);
    runHead(&self.head_quantile, head_in, head_mid, spread_out, spread_res, seqs, H, cfg.output_quantile_len * Q, spread_bias_tmp);
    if (timer.prof) |p| timer.add(&p.heads);

    // 8. Denormalize every head row with the statistics of its own patch.
    const last_mu = patch_mu[P - 1];
    const last_sigma = patch_sigma[P - 1];
    for (0..seqs) |s| {
        const mu: f32 = if (s == 1) -last_mu else last_mu;
        const row = s * cfg.horizon_len * Q;
        for (head_out[row..][0 .. cfg.horizon_len * Q]) |*v| v.* = v.* * last_sigma + mu;
        const srow = s * cfg.output_quantile_len * Q;
        for (spread_out[srow..][0 .. cfg.output_quantile_len * Q]) |*v| v.* = v.* * last_sigma + mu;
    }

    // 9. Flip invariance: the average of the forecast and the flipped forecast.
    const horizon = cfg.horizon_len;
    const out_q_len = cfg.output_quantile_len;
    if (seqs == 2) {
        for (0..horizon) |h| {
            for (0..Q) |q| {
                const flipped: usize = if (q == 0) 0 else Q - q;
                channels[h * Q + q] = (head_out[h * Q + q] - head_out[horizon * Q + h * Q + flipped]) / 2.0;
            }
        }
        for (0..out_q_len) |h| {
            for (0..Q) |q| {
                const flipped: usize = if (q == 0) 0 else Q - q;
                spread_avg[h * Q + q] = (spread_out[h * Q + q] - spread_out[out_q_len * Q + h * Q + flipped]) / 2.0;
            }
        }
    } else {
        @memcpy(channels, head_out[0 .. horizon * Q]);
        @memcpy(spread_avg, spread_out[0 .. out_q_len * Q]);
    }

    // 10. Continuous quantile head: the spread head moves every other channel.
    const median_index = @min(cfg.decode_index, Q - 1);
    if (cfg.use_continuous_quantile_head) {
        const max_q_horizon = @min(horizon, cfg.output_quantile_len);
        for (1..Q) |q| {
            if (q == median_index) continue;
            for (0..max_q_horizon) |h| {
                const spread = spread_avg[h * Q + q] - spread_avg[h * Q + median_index];
                channels[h * Q + q] = spread + channels[h * Q + median_index];
            }
        }
    }

    // 11. Denormalize with the global statistics and keep a non negative series positive.
    for (0..horizon) |h| {
        for (0..Q) |q| {
            channels[h * Q + q] = channels[h * Q + q] * sigma_global + mu_global;
        }
    }
    if (cfg.infer_is_positive and input_min >= 0) {
        for (channels) |*v| v.* = @max(v.*, 0.0);
    }

    const point_index = @min(cfg.decode_index, Q - 1);
    for (0..horizon) |h| {
        point_out[h] = channels[h * Q + point_index];
    }
    @memcpy(channels_out[0 .. horizon * Q], channels);
    if (timer.prof) |p| timer.add(&p.post);
}

// ============================================================================
// Lane state
// ============================================================================

/// The lane cap on the series length of one request.
pub const MAX_SERIES: usize = 4096;
/// The lane cap on the horizon of one request. The model horizon must fit in it.
pub const MAX_HORIZON: usize = 256;
/// The lane cap on the layers of a loaded model. The layer table holds the tensor
/// pointers only, so it fits in one small page allocation.
pub const MAX_LAYERS: usize = 64;

/// True when a model is loaded and ready to forecast.
pub var ready: bool = false;
/// The last lane status message. The HTTP layer shows it to the caller.
pub var status_msg: []const u8 = "not loaded";
/// The NVMe slot that holds the loaded model.
pub var active_slot: ?u8 = null;
/// The load time of the current model in milliseconds.
pub var last_load_ms: u64 = 0;
/// The forecast time of the last request in milliseconds.
pub var last_ms: u64 = 0;
/// The size of the loaded blob in bytes.
pub var blob_bytes: usize = 0;
/// The loaded blob. It stays alive while the lane is ready.
pub var blob_slice: []const u8 = &.{};
/// The pages that hold the model weights.
pub var weight_buf: []u8 = &.{};
/// The pages that hold the layer table of the model.
pub var meta_buf: []u8 = &.{};
/// The page allocator of the platform. The loader sets it before the load.
pub var page_alloc_fn: ?*const fn (usize) ?[]u8 = null;
/// The page free function of the platform. The loader sets it before the load.
pub var page_free_fn: ?*const fn ([]u8) void = null;
/// The loaded model.
pub var lane_model: ?Model = null;

/// The request buffers. The kernel serves one forecast at a time.
pub var series_buf: [MAX_SERIES]f32 = undefined;
pub var point_buf: [MAX_HORIZON]f32 = undefined;
pub var channel_buf: [MAX_HORIZON * MAX_QUANTILES]f32 = undefined;

/// The layer table arena. It outlives the model, so the model can free its layers.
var lane_fba: std.heap.FixedBufferAllocator = undefined;
/// Forecast scratch in the lane arena: patched context, attention scores, and the FFN rows.
/// ponytail: fixed 512 MB, sized well above the 200M model at its full context; derive it
/// from cfg if a larger TimesFM appears.
pub const SCRATCH_BYTES: usize = 512 * 1024 * 1024;

/// Loads a KSF blob into the lane. The blob must stay alive while the lane is ready.
pub fn loadFromKsf(blob: []const u8) bool {
    ready = false;
    status_msg = "not loaded";
    if (lane_model) |*m| {
        m.deinit();
        lane_model = null;
    }
    const alloc_fn = page_alloc_fn orelse {
        status_msg = "NoPageAllocator";
        return false;
    };
    const table_bytes = MAX_LAYERS * @sizeOf(LayerWeights) + SCRATCH_BYTES;
    if (meta_buf.len < table_bytes) {
        if (meta_buf.len > 0) if (page_free_fn) |free_fn| free_fn(meta_buf);
        meta_buf = alloc_fn(table_bytes) orelse {
            status_msg = "OutOfMemory";
            return false;
        };
    }
    lane_fba = std.heap.FixedBufferAllocator.init(meta_buf);
    var m = initFromKsf(lane_fba.allocator(), blob) catch |err| {
        status_msg = @errorName(err);
        return false;
    };
    if (m.cfg.horizon_len > MAX_HORIZON or m.cfg.num_quantiles > MAX_QUANTILES or m.cfg.layers > MAX_LAYERS) {
        m.deinit();
        status_msg = "BadConfig";
        return false;
    }
    lane_model = m;
    blob_bytes = blob.len;
    blob_slice = blob;
    ready = true;
    status_msg = "ready";
    return true;
}

/// Frees the lane model. The weight pages are freed by the caller.
pub fn unload() void {
    if (lane_model) |*m| {
        m.deinit();
        lane_model = null;
    }
    ready = false;
    status_msg = "not loaded";
    active_slot = null;
    blob_bytes = 0;
    blob_slice = &.{};
}

/// Runs one forecast over a series. The point forecast lands in point_buf and the
/// quantile channels in channel_buf. It returns the number of steps.
pub fn forecastSeries(series: []const f32, horizon: usize) !usize {
    const m = if (lane_model) |*mm| mm else return error.NotLoaded;
    if (m.cfg.horizon_len > MAX_HORIZON) return error.BadConfig;
    try forecast(m, series, point_buf[0..m.cfg.horizon_len], channel_buf[0 .. m.cfg.horizon_len * m.cfg.num_quantiles]);
    if (horizon == 0) return m.cfg.horizon_len;
    return @min(horizon, m.cfg.horizon_len);
}

/// The channel index of a quantile level. Channel 0 is the mean channel.
pub fn quantileChannel(level: f32) ?usize {
    const m = if (lane_model) |mm| mm else return null;
    for (m.cfg.quantiles, 0..) |q, i| {
        if (@abs(q - level) < 1e-6) return i + 1;
    }
    return null;
}

/// Copies one quantile channel of the last forecast into a contiguous buffer. It returns the
/// number of values copied.
pub fn quantileValues(channel: usize, out: []f32) usize {
    const m = if (lane_model) |mm| mm else return 0;
    const h = m.cfg.horizon_len;
    const q = m.cfg.num_quantiles;
    if (channel >= q) return 0;
    var i: usize = 0;
    while (i < h and i < out.len) : (i += 1) out[i] = channel_buf[i * q + channel];
    return i;
}

/// Parses a JSON array of numbers into a buffer. It returns the number of values.
pub fn parseSeries(text: []const u8, out: []f32) usize {
    var i: usize = 0;
    var count: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if ((c >= '0' and c <= '9') or c == '-' or c == '+' or c == '.') {
            const start = i;
            i += 1;
            while (i < text.len) {
                const d = text[i];
                if ((d >= '0' and d <= '9') or d == '-' or d == '+' or d == '.' or d == 'e' or d == 'E') {
                    i += 1;
                } else break;
            }
            const v = std.fmt.parseFloat(f32, text[start..i]) catch continue;
            if (count < out.len) {
                out[count] = v;
                count += 1;
            }
        } else {
            i += 1;
        }
    }
    return count;
}
