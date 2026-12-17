const std = @import("std");
const vram_mod = @import("vram.zig");
const transformer_mod = @import("transformer.zig");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");

// ============================================================================
// 1. GGUF BINARY FILE SPECIFICATION (V2 / V3)
// ============================================================================

pub const GGUF_MAGIC: u32 = 0x46554747; // "GGUF" in little endian
pub const GGUF_VERSION_V2: u32 = 2;
pub const GGUF_VERSION_V3: u32 = 3;
pub const DEFAULT_ALIGNMENT: u32 = 32;

/// GGUF Metadata Value Types
pub const GgufType = enum(u32) {
    UINT8 = 0,
    INT8 = 1,
    UINT16 = 2,
    INT16 = 3,
    UINT32 = 4,
    INT32 = 5,
    FLOAT32 = 6,
    BOOL = 7,
    STRING = 8,
    ARRAY = 9,
    UINT64 = 10,
    INT64 = 11,
    FLOAT64 = 12,
    _,
};

/// Common GGUF Quantization Tensor Types
pub const GgufQuantType = enum(u32) {
    F32 = 0,
    F16 = 1,
    Q4_0 = 2,
    Q4_1 = 3,
    Q5_0 = 6,
    Q5_1 = 7,
    Q8_0 = 8,
    Q8_1 = 9,
    Q2_K = 10,
    Q3_K = 11,
    Q4_K = 12,
    Q5_K = 13,
    Q6_K = 14,
    Q8_K = 15,
    BitNet158 = 99, // Custom 1.58b ternary type
    _,

    pub fn toKernelQuant(self: GgufQuantType) vram_mod.QuantType {
        return switch (self) {
            .F32 => .F32,
            .F16 => .F16,
            .Q4_0 => .Q4_0,
            .Q8_0 => .Q8_0,
            .Q4_K => .Q4_K_M,
            .BitNet158 => .BitNet158,
            else => .Q4_K_M,
        };
    }
};

// ============================================================================
// 2. PARSED GGUF METADATA & MODEL CONFIGURATION
// ============================================================================

pub const GgufMetadata = struct {
    arch: [32]u8 = [_]u8{0} ** 32,
    arch_len: u8 = 0,
    name: [64]u8 = [_]u8{0} ** 64,
    name_len: u8 = 0,
    block_count: u32 = 0, // n_layers
    embedding_length: u32 = 0, // d_model
    feed_forward_length: u32 = 0, // d_ffn
    head_count: u32 = 0, // n_heads
    head_count_kv: u32 = 0, // n_kv_heads
    context_length: u32 = 2048, // max_context_len
    rope_freq_base: f32 = 10000.0,
    vocab_size: u32 = 32000,
    alignment: u32 = DEFAULT_ALIGNMENT,
    quant: vram_mod.QuantType = .Q4_K_M,

    pub fn getArch(self: *const GgufMetadata) []const u8 {
        return self.arch[0..self.arch_len];
    }

    pub fn getName(self: *const GgufMetadata) []const u8 {
        return if (self.name_len > 0) self.name[0..self.name_len] else self.getArch();
    }

    /// Converts parsed GGUF metadata directly into an executable TransformerConfig
    pub fn toTransformerConfig(self: *const GgufMetadata) vram_mod.TransformerConfig {
        var cfg = vram_mod.TransformerConfig{
            .n_layers = if (self.block_count > 0) self.block_count else 4,
            .n_heads = if (self.head_count > 0) self.head_count else 4,
            .n_kv_heads = if (self.head_count_kv > 0) self.head_count_kv else self.head_count,
            .d_model = if (self.embedding_length > 0) self.embedding_length else 256,
            .d_head = if (self.head_count > 0 and self.embedding_length > 0)
                self.embedding_length / self.head_count
            else
                64,
            .d_ffn = if (self.feed_forward_length > 0) self.feed_forward_length else 1024,
            .vocab_size = if (self.vocab_size > 0) self.vocab_size else 1000,
            .max_context_len = if (self.context_length > 0) self.context_length else 2048,
            .quant = self.quant,
        };

        const m_name = self.getName();
        const copy_len = @min(m_name.len, 64);
        var name_buf = [_]u8{0} ** 64;
        @memcpy(name_buf[0..copy_len], m_name[0..copy_len]);
        cfg.name = name_buf[0..copy_len];

        return cfg;
    }
};

// ============================================================================
// 3. TENSOR ENTRY DESCRIPTOR
// ============================================================================

pub const TensorEntry = struct {
    name: [64]u8 = [_]u8{0} ** 64,
    name_len: u8 = 0,
    n_dims: u32 = 0,
    dims: [4]u64 = [_]u64{ 1, 1, 1, 1 },
    quant_type: GgufQuantType = .F32,
    offset_in_data: u64 = 0,
    size_bytes: usize = 0,

    pub fn getName(self: *const TensorEntry) []const u8 {
        return self.name[0..self.name_len];
    }
};

// ============================================================================
// 4. FREESTANDING ZERO-COPY GGUF PARSER
// ============================================================================

/// Deepest nesting of GGUF array values accepted
const MAX_ARRAY_DEPTH: u8 = 8;

pub const GgufParser = struct {
    data: []const u8,
    cursor: usize = 0,
    header: vram_mod.GgufHeader = undefined,
    metadata: GgufMetadata = .{},
    tensor_data_offset: usize = 0,

    pub fn init(data: []const u8) !GgufParser {
        if (data.len < 24) return error.GgufBufferTooSmall;

        var parser = GgufParser{
            .data = data,
            .cursor = 0,
        };

        try parser.parseHeader();
        return parser;
    }

    fn readU8(self: *GgufParser) !u8 {
        if (self.cursor + 1 > self.data.len) return error.UnexpectedEof;
        const val = self.data[self.cursor];
        self.cursor += 1;
        return val;
    }

    fn readU32(self: *GgufParser) !u32 {
        if (self.cursor + 4 > self.data.len) return error.UnexpectedEof;
        const val = std.mem.readInt(u32, self.data[self.cursor..][0..4], .little);
        self.cursor += 4;
        return val;
    }

    fn readU64(self: *GgufParser) !u64 {
        if (self.cursor + 8 > self.data.len) return error.UnexpectedEof;
        const val = std.mem.readInt(u64, self.data[self.cursor..][0..8], .little);
        self.cursor += 8;
        return val;
    }

    fn readF32(self: *GgufParser) !f32 {
        const u = try self.readU32();
        return @bitCast(u);
    }

    fn readString(self: *GgufParser) ![]const u8 {
        const len_u64 = try self.readU64();
        if (len_u64 > 1024 * 1024) return error.GgufStringTooLarge;
        const len: usize = @truncate(len_u64);
        if (self.cursor + len > self.data.len) return error.UnexpectedEof;
        const str = self.data[self.cursor .. self.cursor + len];
        self.cursor += len;
        return str;
    }

    fn skipValue(self: *GgufParser, val_type: GgufType) !void {
        return self.skipValueNested(val_type, 0);
    }

    /// Nested arrays recurse; the depth cap keeps a crafted file from exhausting the stack.
    fn skipValueNested(self: *GgufParser, val_type: GgufType, depth: u8) !void {
        switch (val_type) {
            .UINT8, .INT8, .BOOL => _ = try self.readU8(),
            .UINT16, .INT16 => {
                if (self.cursor + 2 > self.data.len) return error.UnexpectedEof;
                self.cursor += 2;
            },
            .UINT32, .INT32, .FLOAT32 => _ = try self.readU32(),
            .UINT64, .INT64, .FLOAT64 => _ = try self.readU64(),
            .STRING => _ = try self.readString(),
            .ARRAY => {
                if (depth >= MAX_ARRAY_DEPTH) return error.GgufArrayTooDeep;
                const elem_type_raw = try self.readU32();
                const elem_type: GgufType = @enumFromInt(elem_type_raw);
                const count = try self.readU64();
                var i: u64 = 0;
                while (i < count) : (i += 1) {
                    try self.skipValueNested(elem_type, depth + 1);
                }
            },
            else => return error.UnsupportedGgufType,
        }
    }

    /// Parses and verifies GGUF magic and version
    pub fn parseHeader(self: *GgufParser) !void {
        const magic = try self.readU32();
        if (magic != GGUF_MAGIC) return error.InvalidGgufMagic;

        const version = try self.readU32();
        if (version != GGUF_VERSION_V2 and version != GGUF_VERSION_V3) {
            return error.UnsupportedGgufVersion;
        }

        const tensor_count = try self.readU64();
        const metadata_kv_count = try self.readU64();

        self.header = vram_mod.GgufHeader{
            .magic = magic,
            .version = version,
            .tensor_count = tensor_count,
            .metadata_kv_count = metadata_kv_count,
        };
    }

    /// Parses all metadata key-value pairs and extracts model architecture
    pub fn parseAllMetadata(self: *GgufParser) !GgufMetadata {
        var i: u64 = 0;
        while (i < self.header.metadata_kv_count) : (i += 1) {
            const key = try self.readString();
            const val_type_raw = try self.readU32();
            const val_type: GgufType = @enumFromInt(val_type_raw);

            if (std.mem.eql(u8, key, "general.architecture")) {
                const arch_str = try self.readString();
                const copy_len = @min(arch_str.len, 32);
                @memcpy(self.metadata.arch[0..copy_len], arch_str[0..copy_len]);
                self.metadata.arch_len = @truncate(copy_len);
            } else if (std.mem.eql(u8, key, "general.name")) {
                const name_str = try self.readString();
                const copy_len = @min(name_str.len, 64);
                @memcpy(self.metadata.name[0..copy_len], name_str[0..copy_len]);
                self.metadata.name_len = @truncate(copy_len);
            } else if (std.mem.endsWith(u8, key, ".block_count") or std.mem.endsWith(u8, key, ".layer_count")) {
                if (val_type == .UINT32) {
                    self.metadata.block_count = try self.readU32();
                } else if (val_type == .UINT64) {
                    self.metadata.block_count = @truncate(try self.readU64());
                } else {
                    try self.skipValue(val_type);
                }
            } else if (std.mem.endsWith(u8, key, ".embedding_length")) {
                if (val_type == .UINT32) {
                    self.metadata.embedding_length = try self.readU32();
                } else if (val_type == .UINT64) {
                    self.metadata.embedding_length = @truncate(try self.readU64());
                } else {
                    try self.skipValue(val_type);
                }
            } else if (std.mem.endsWith(u8, key, ".feed_forward_length")) {
                if (val_type == .UINT32) {
                    self.metadata.feed_forward_length = try self.readU32();
                } else if (val_type == .UINT64) {
                    self.metadata.feed_forward_length = @truncate(try self.readU64());
                } else {
                    try self.skipValue(val_type);
                }
            } else if (std.mem.endsWith(u8, key, ".attention.head_count")) {
                if (val_type == .UINT32) {
                    self.metadata.head_count = try self.readU32();
                } else if (val_type == .UINT64) {
                    self.metadata.head_count = @truncate(try self.readU64());
                } else {
                    try self.skipValue(val_type);
                }
            } else if (std.mem.endsWith(u8, key, ".attention.head_count_kv")) {
                if (val_type == .UINT32) {
                    self.metadata.head_count_kv = try self.readU32();
                } else if (val_type == .UINT64) {
                    self.metadata.head_count_kv = @truncate(try self.readU64());
                } else {
                    try self.skipValue(val_type);
                }
            } else if (std.mem.endsWith(u8, key, ".context_length")) {
                if (val_type == .UINT32) {
                    self.metadata.context_length = try self.readU32();
                } else if (val_type == .UINT64) {
                    self.metadata.context_length = @truncate(try self.readU64());
                } else {
                    try self.skipValue(val_type);
                }
            } else if (std.mem.endsWith(u8, key, ".rope.freq_base")) {
                if (val_type == .FLOAT32) {
                    self.metadata.rope_freq_base = try self.readF32();
                } else {
                    try self.skipValue(val_type);
                }
            } else if (std.mem.eql(u8, key, "general.alignment")) {
                if (val_type == .UINT32) {
                    const alignment = try self.readU32();
                    // alignForward requires a power of two; reject anything else from the file
                    if (alignment == 0 or !std.math.isPowerOfTwo(alignment)) return error.GgufInvalidAlignment;
                    self.metadata.alignment = alignment;
                } else {
                    try self.skipValue(val_type);
                }
            } else if (std.mem.eql(u8, key, "tokenizer.ggml.tokens")) {
                if (val_type == .ARRAY) {
                    const elem_type_raw = try self.readU32();
                    const count = try self.readU64();
                    self.metadata.vocab_size = @truncate(count);
                    if (elem_type_raw == 8) { // STRING
                        vram_mod.Qwen2Vocab.blob_base = self.data.ptr;
                        const take: u32 = @truncate(@min(count, vram_mod.MAX_VOCAB_TOKENS));
                        vram_mod.Qwen2Vocab.token_count = take;
                        var tid: u32 = 0;
                        while (tid < take) : (tid += 1) {
                            const slen_u64 = try self.readU64();
                            const slen: usize = @truncate(slen_u64);
                            if (self.cursor + slen > self.data.len) return error.UnexpectedEof;
                            vram_mod.Qwen2Vocab.tokens[tid] = .{
                                .offset = @truncate(self.cursor),
                                .len = @truncate(@min(slen, 65535)),
                            };
                            self.cursor += slen;
                        }
                        while (tid < count) : (tid += 1) {
                            const slen_u64 = try self.readU64();
                            const slen: usize = @truncate(slen_u64);
                            if (self.cursor + slen > self.data.len) return error.UnexpectedEof;
                            self.cursor += slen;
                        }
                    } else {
                        var k_sub: u64 = 0;
                        while (k_sub < count) : (k_sub += 1) {
                            try self.skipValueNested(@enumFromInt(elem_type_raw), 1);
                        }
                    }
                } else {
                    try self.skipValue(val_type);
                }
            } else if (std.mem.eql(u8, key, "general.file_type")) {
                const ft = try self.readU32();
                const q_type: GgufQuantType = @enumFromInt(ft);
                self.metadata.quant = q_type.toKernelQuant();
            } else {
                try self.skipValue(val_type);
            }
        }

        return self.metadata;
    }

    /// Parses the tensor descriptor at current cursor
    pub fn parseNextTensor(self: *GgufParser) !TensorEntry {
        const name_str = try self.readString();
        var entry = TensorEntry{};
        const copy_len = @min(name_str.len, 64);
        @memcpy(entry.name[0..copy_len], name_str[0..copy_len]);
        entry.name_len = @truncate(copy_len);

        const n_dims = try self.readU32();
        if (n_dims > 4) return error.UnsupportedTensorDimensions;
        entry.n_dims = n_dims;

        var d: u32 = 0;
        var total_elements: usize = 1;
        while (d < n_dims) : (d += 1) {
            const dim_val = try self.readU64();
            entry.dims[d] = dim_val;
            total_elements = std.math.mul(usize, total_elements, dim_val) catch return error.GgufTensorTooLarge;
        }

        const q_raw = try self.readU32();
        entry.quant_type = @enumFromInt(q_raw);
        entry.offset_in_data = try self.readU64();

        // Byte size from the quantization's bytes-per-block ratio, in checked integer math
        // (the float version could overflow usize, which @intFromFloat does not check)
        const ratio: [2]usize = switch (entry.quant_type) {
            .F32 => .{ 4, 1 },
            .F16 => .{ 2, 1 },
            .Q8_0 => .{ 34, 32 }, // 34 bytes / 32 elements
            .BitNet158 => .{ 1, 4 }, // 2 bits per element
            else => .{ 18, 32 }, // Q4_0 / Q4_K: 18 bytes / 32 elements
        };
        const scaled = std.math.mul(usize, total_elements, ratio[0]) catch return error.GgufTensorTooLarge;
        entry.size_bytes = scaled / ratio[1];

        return entry;
    }

    /// Aligns cursor to start of binary tensor data block
    pub fn finalizeTensorHeaders(self: *GgufParser) usize {
        const align_boundary: usize = self.metadata.alignment;
        self.tensor_data_offset = std.mem.alignForward(usize, self.cursor, align_boundary);
        return self.tensor_data_offset;
    }
};

// ============================================================================
// 5. BARE-VRAM STREAMING WEIGHT LOADER
// ============================================================================

pub const LoadReport = struct {
    tensors_loaded: u32,
    total_bytes_streamed: usize,
    weights_slab_capacity: usize,
    fits_in_vram: bool,
    model_name: []const u8,
};

pub const StreamOptions = struct {
    tensor_start: u32 = 0,
    max_tensors: ?u32 = null,
    max_bytes: ?usize = null,
};

pub const GgufStreamLoader = struct {
    pub const MAX_STREAM_TENSORS: usize = 1024;
    var g_stream_tensor_entries: [MAX_STREAM_TENSORS]TensorEntry = undefined;

    /// Streams all GGUF tensor binary weights directly into the VRAM Weights Slab
    pub fn loadStream(
        vram: *vram_mod.VramEngine,
        slab_mgr: *const vram_mod.VramSlabManager,
        gguf_bytes: []const u8,
    ) !LoadReport {
        var parser = try GgufParser.init(gguf_bytes);
        const meta = try parser.parseAllMetadata();

        var tensors_loaded: u32 = 0;
        var total_bytes: usize = 0;
        var entries: [256]TensorEntry = undefined;
        const count = @min(parser.header.tensor_count, 256);

        var t_idx: usize = 0;
        while (t_idx < count) : (t_idx += 1) {
            entries[t_idx] = try parser.parseNextTensor();
        }

        const data_start = parser.finalizeTensorHeaders();
        const base_weights = slab_mgr.weights_offset;

        // Stream each tensor chunk directly into the VRAM Weights Slab
        t_idx = 0;
        while (t_idx < count) : (t_idx += 1) {
            const tensor = entries[t_idx];
            const tensor_bytes = tensor.size_bytes;
            // Overflow-checked: a wrapped sum would pass the bounds test and slice out of range
            const src_offset = std.math.add(usize, data_start, tensor.offset_in_data) catch return error.GgufTensorPayloadTruncated;
            const src_end = std.math.add(usize, src_offset, tensor_bytes) catch return error.GgufTensorPayloadTruncated;
            if (src_end > gguf_bytes.len) {
                return error.GgufTensorPayloadTruncated;
            }

            const dst_offset = base_weights + total_bytes;
            const dst_end = std.math.add(usize, dst_offset, tensor_bytes) catch return error.WeightsSlabOverflow;
            if (dst_end > slab_mgr.weights_size) {
                return error.WeightsSlabOverflow;
            }

            const raw_payload = gguf_bytes[src_offset..src_end];
            const vram_dst = try vram.getSlice(dst_offset, tensor_bytes);
            @memcpy(vram_dst, raw_payload);

            total_bytes += std.mem.alignForward(usize, tensor_bytes, 64);
            tensors_loaded += 1;
        }

        return .{
            .tensors_loaded = tensors_loaded,
            .total_bytes_streamed = total_bytes,
            .weights_slab_capacity = slab_mgr.weights_size,
            .fits_in_vram = total_bytes <= slab_mgr.weights_size,
            .model_name = meta.getName(),
        };
    }

    /// Streams all GGUF tensor binary weights directly from an ext4 inode into Bare-VRAM,
    /// supporting progressive slab streaming and instantaneous metadata probing.
    /// Registers the loaded model and its GGUF metadata into Kaos-BFS
    pub fn registerInBfs(bfs: *bfs_mod.KaosBfs, report: *const LoadReport, meta: *const GgufMetadata) !void {
        _ = try bfs.ensurePath("/kos/models");

        try bfs.createIndex("class");
        try bfs.createIndex("arch");
        try bfs.createIndex("tensors");
        try bfs.createIndex("bytes");

        const inode = try bfs.createFile("/kos/models", meta.getName(), "Loaded GGUF Model");

        try bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("gguf_model"));
        try bfs.setAttribute(inode.id, "arch", bfs_types.AttrValue.makeString(meta.getArch()));
        try bfs.setAttribute(inode.id, "tensors", .{ .Int = report.tensors_loaded });
        try bfs.setAttribute(inode.id, "bytes", .{ .Int = report.total_bytes_streamed });
        try bfs.setAttribute(inode.id, "layers", .{ .Int = meta.block_count });
        try bfs.setAttribute(inode.id, "d_model", .{ .Int = meta.embedding_length });
        try bfs.setAttribute(inode.id, "heads", .{ .Int = meta.head_count });
        try bfs.setAttribute(inode.id, "ctx_len", .{ .Int = meta.context_length });
    }
};
