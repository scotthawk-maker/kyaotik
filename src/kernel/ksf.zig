//! Kyaotik Synaptic Fabric (KSF / .ksf): Bare-Metal AI Model Topology
//! Replaces legacy GGUF with pure 4096-byte LBA-aligned NVMe direct DMA,
//! zero-parser struct casting in Ring 0, and persistent in-situ plastic membranes.

const std = @import("std");

pub const KSF_MAGIC: u32 = 0x46534F4B; // "KOSF" (little-endian: 0x4B, 0x4F, 0x53, 0x46)
/// 2: MergeDesc.rank holds a token-pool offset when len > 24 (long merges). 1: rank is the index.
pub const KSF_VERSION: u32 = 2;
pub const KSF_VERSION_MIN: u32 = 1;
pub const HP_VERSION: u32 = 4;
pub const HP_OFFSET: usize = 232;
pub const INKLING2_CFG_OFFSET: usize = 312;
pub const HP_ROPE_NEOX: u32 = 1 << 0;
pub const HP_NON_CAUSAL: u32 = 1 << 1; // LLaDA bidirectional attention
pub const SECTOR_SIZE: usize = 4096;

pub const INTEGRITY_OFFSET: usize = 4080;
pub const INTEGRITY_MAGIC: u32 = 0x4946534B; // "KSFI" little-endian
pub const INTEGRITY_CRC32: u32 = 1; // CRC-32/ISO-HDLC (zlib.crc32, std.hash.Crc32)

/// Optional checksums over Sector 0 bytes [0, 4080) and the descriptor tables [4096, tablesEndBytes).
pub const Integrity = extern struct {
    magic: u32 = 0,
    algo: u32 = 0,
    header_crc: u32 = 0,
    tables_crc: u32 = 0,
};

pub const TOKEN_POOL_OFFSET: usize = 4064;

/// Full bytes of tokens longer than TokenDesc.text, packed back to back. Each long TokenDesc keeps the
/// 48-byte prefix in `text` (len <= 48, so older readers still work) and stores the pool offset (u32)
/// and full length (u16) in `reserved`. Written right after the merge table.
pub const TokenPool = extern struct {
    lba: u32 = 0,
    sectors: u32 = 0,
    bytes: u32 = 0,
    pad: u32 = 0,
};

/// Inkling 2 / Inkling 2 Loop hyperparameters at Header offset 312 (hp_version >= 4).
pub const Inkling2Config = extern struct {
    swa_mask: u64 = 0, // bit i = 1 if physical layer i is sliding-window attention
    n_vocab_unpadded: u32 = 0,
    n_expert: u32 = 0,
    n_ff_exp: u32 = 0,
    n_relative: u32 = 0,
    n_relative_extent: u32 = 0,
    attn_res_block_size: u32 = 0,
    n_log_scale_floor: u32 = 0,
    loop_start: u32 = 0,
    loop_end: u32 = 0,
    loop_count: u32 = 0,
    loop_gate_rank: u32 = 0,
    inkling_flags: u32 = 0, // bit 0 = loop_varying
    qk_clip: f32 = 0,
    relative_clip: f32 = 0,
    log_scale_alpha: f32 = 0,
    situ_beta: f32 = 0,
    situ_linear_beta: f32 = 0,
    expert_weights_scale: f32 = 0,
    final_logit_softcapping: f32 = 0,
    pad: u32 = 0,
};

comptime {
    if (@sizeOf(Inkling2Config) != 88) {
        @compileError(std.fmt.comptimePrint("Inkling2Config size must be 88 bytes, got {d}", .{@sizeOf(Inkling2Config)}));
    }
}

/// Parsed hyperparameter and optional adapter base-identity block starting at Header offset 232.
pub const HpBlock = struct {
    hp_version: u32 = 0,
    n_kv_head: u32 = 0,
    head_dim: u32 = 0,
    rope_base: f32 = 0,
    rms_eps: f32 = 0,
    hp_flags: u32 = 0,
    n_experts_used: u32 = 0,
    base_arch: [32]u8 = [_]u8{0} ** 32,
    base_block_count: u32 = 0,
    sliding_window: u32 = 0,
    swa_pattern: u32 = 0,
    rope_base_swa: f32 = 0,

    pub fn hasHparams(self: *const HpBlock) bool {
        return self.hp_version >= 1 and self.hp_version <= HP_VERSION;
    }

    pub fn getBaseArch(self: *const HpBlock) []const u8 {
        if (self.hp_version < 2) return "";
        const len = std.mem.indexOfScalar(u8, &self.base_arch, 0) orelse self.base_arch.len;
        return self.base_arch[0..len];
    }

    pub fn getBaseBlockCount(self: *const HpBlock) u32 {
        if (self.hp_version < 2) return 0;
        return self.base_block_count;
    }
};

pub const DataType = enum(u32) {
    fp32 = 0,
    fp16 = 1,
    q4_0 = 2,
    q4_1 = 3,
    q5_0 = 6,
    q8_0 = 8,
    q2_k = 10,
    q4_k = 12,
    q5_k = 13,
    q6_k = 14,
    bf16 = 16,
    bf16_ggml = 30,
    nvfp4 = 40,
    _,
};

/// LBA 0: Strict 4096-Byte Hardware-Aligned Superblock
pub const Header = extern struct {
    magic: u32 = KSF_MAGIC,
    version: u32 = KSF_VERSION,
    total_file_bytes: u64 = 0,
    total_lba_sectors: u64 = 0,
    plastic_membrane_lba: u64 = 0,

    architecture: [32]u8 = [_]u8{0} ** 32,
    model_name: [64]u8 = [_]u8{0} ** 64,

    // Architectural Hyperparameters
    tensor_count: u32 = 0,
    n_layer: u32 = 0,
    n_embd: u32 = 0,
    n_ffn: u32 = 0,
    n_head: u32 = 0,
    n_vocab: u32 = 0,
    l_cache: u32 = 0, // Short-convolution circular buffer depth (3 for LFM2)
    plastic_membrane_bytes: u32 = 0,
    tensor_table_lba: u32 = 1,
    tensor_table_sectors: u32 = 1,

    vocab_table_lba: u32 = 0,
    vocab_table_sectors: u32 = 0,
    vocab_count: u32 = 0,

    merge_table_lba: u32 = 0,
    merge_table_sectors: u32 = 0,
    merge_count: u32 = 0,

    bos_token_id: u32 = 1,
    eos_token_id: u32 = 2,

    clifford_seed: [32]u8 = [_]u8{0} ** 32,

    // Attention hyperparameters (offset 232). hp_version 0 = absent (files before 2026-11-04):
    // llm.initFromKsf then keeps the old LFM2 values and refuses every other architecture.
    // hp_version 1 adds attention hyperparameters; hp_version 2 adds optional adapter base identity;
    // hp_version 3 adds the LFM3 sliding-window settings below.
    hp_version: u32 = 0,
    n_kv_head: u32 = 0,
    head_dim: u32 = 0, // 0 = n_embd / n_head
    rope_base: f32 = 0,
    rms_eps: f32 = 0,
    hp_flags: u32 = 0, // HP_ROPE_NEOX | HP_NON_CAUSAL
    n_experts_used: u32 = 0,

    // Optional base-model identity for .ksa adapters (offset 260, hp_version >= 2; empty/0 = absent)
    base_arch: [32]u8 = [_]u8{0} ** 32,
    base_block_count: u32 = 0,

    // LFM3 sliding-window attention (offset 296, hp_version >= 3; 0 = file predates v3)
    sliding_window: u32 = 0,
    swa_pattern: u32 = 0, // layer period: every Nth model layer is a sliding window layer
    rope_base_swa: f32 = 0,

    // Inkling 2 / Inkling 2 Loop hyperparameters (offset 312, hp_version >= 4)
    inkling2_pad: u32 = 0,
    inkling2: Inkling2Config = .{},

    // Hardware alignment pad to strictly 4096 bytes (1 NVMe physical block)
    reserved: [3664]u8 = [_]u8{0} ** 3664,

    // Overflow pool for tokens longer than TokenDesc.text (offset 4064). sectors 0 = absent.
    token_pool: TokenPool = .{},

    // Container integrity (offset 4080, last 16 bytes of Sector 0). Independent of hp_version:
    // integrity_magic 0 = absent (files before 2026-11-22), so older kernels and older files are unaffected.
    integrity: Integrity = .{},

    pub fn isValid(self: *const Header) bool {
        return self.magic == KSF_MAGIC and self.version >= KSF_VERSION_MIN and self.version <= KSF_VERSION;
    }

    pub fn hasHparams(self: *const Header) bool {
        return self.hp_version >= 1 and self.hp_version <= HP_VERSION;
    }

    pub fn getArch(self: *const Header) []const u8 {
        const len = std.mem.indexOfScalar(u8, &self.architecture, 0) orelse self.architecture.len;
        return self.architecture[0..len];
    }

    pub fn getName(self: *const Header) []const u8 {
        const len = std.mem.indexOfScalar(u8, &self.model_name, 0) orelse self.model_name.len;
        return self.model_name[0..len];
    }

    pub fn getBaseArch(self: *const Header) []const u8 {
        if (self.hp_version < 2) return "";
        const len = std.mem.indexOfScalar(u8, &self.base_arch, 0) orelse self.base_arch.len;
        return self.base_arch[0..len];
    }

    pub fn getBaseBlockCount(self: *const Header) u32 {
        if (self.hp_version < 2) return 0;
        return self.base_block_count;
    }

    pub fn parseHp(self: *const Header) HpBlock {
        return .{
            .hp_version = self.hp_version,
            .n_kv_head = if (self.hp_version >= 1) self.n_kv_head else 0,
            .head_dim = if (self.hp_version >= 1) self.head_dim else 0,
            .rope_base = if (self.hp_version >= 1) self.rope_base else 0,
            .rms_eps = if (self.hp_version >= 1) self.rms_eps else 0,
            .hp_flags = if (self.hp_version >= 1) self.hp_flags else 0,
            .n_experts_used = if (self.hp_version >= 1) self.n_experts_used else 0,
            .base_arch = if (self.hp_version >= 2) self.base_arch else [_]u8{0} ** 32,
            .base_block_count = if (self.hp_version >= 2) self.base_block_count else 0,
            .sliding_window = if (self.hp_version >= 3) self.sliding_window else 0,
            .swa_pattern = if (self.hp_version >= 3) self.swa_pattern else 0,
            .rope_base_swa = if (self.hp_version >= 3) self.rope_base_swa else 0,
        };
    }
};

comptime {
    if (@sizeOf(Header) != SECTOR_SIZE) {
        @compileError(std.fmt.comptimePrint("Header size must be exactly 4096 bytes, got {d}", .{@sizeOf(Header)}));
    }
    if (@offsetOf(Header, "hp_version") != HP_OFFSET) {
        @compileError(std.fmt.comptimePrint("hp_version offset must be 232, got {d}", .{@offsetOf(Header, "hp_version")}));
    }
    if (@offsetOf(Header, "base_arch") != 260) {
        @compileError(std.fmt.comptimePrint("base_arch offset must be 260, got {d}", .{@offsetOf(Header, "base_arch")}));
    }
    if (@offsetOf(Header, "base_block_count") != 292) {
        @compileError(std.fmt.comptimePrint("base_block_count offset must be 292, got {d}", .{@offsetOf(Header, "base_block_count")}));
    }
    if (@offsetOf(Header, "sliding_window") != 296) {
        @compileError(std.fmt.comptimePrint("sliding_window offset must be 296, got {d}", .{@offsetOf(Header, "sliding_window")}));
    }
    if (@offsetOf(Header, "swa_pattern") != 300) {
        @compileError(std.fmt.comptimePrint("swa_pattern offset must be 300, got {d}", .{@offsetOf(Header, "swa_pattern")}));
    }
    if (@offsetOf(Header, "rope_base_swa") != 304) {
        @compileError(std.fmt.comptimePrint("rope_base_swa offset must be 304, got {d}", .{@offsetOf(Header, "rope_base_swa")}));
    }
    if (@offsetOf(Header, "token_pool") != TOKEN_POOL_OFFSET) {
        @compileError(std.fmt.comptimePrint("token_pool offset must be 4064, got {d}", .{@offsetOf(Header, "token_pool")}));
    }
    if (@offsetOf(Header, "integrity") != INTEGRITY_OFFSET) {
        @compileError(std.fmt.comptimePrint("integrity offset must be 4080, got {d}", .{@offsetOf(Header, "integrity")}));
    }
    if (@offsetOf(Header, "inkling2") != INKLING2_CFG_OFFSET) {
        @compileError(std.fmt.comptimePrint("inkling2 offset must be 312, got {d}", .{@offsetOf(Header, "inkling2")}));
    }
}

/// Strict 128-Byte Fixed-Width Tensor Descriptor
pub const TensorDesc = extern struct {
    name: [64]u8 = [_]u8{0} ** 64,
    n_dims: u32 = 0,
    dims: [4]u32 = [_]u32{0} ** 4,
    data_type: DataType = .fp32,
    lba_offset: u64 = 0, // Physical 4096-byte sector offset
    lba_count: u64 = 0, // Number of 4096-byte sectors
    byte_size: u64 = 0, // Unpadded byte size
    reserved: [16]u8 = [_]u8{0} ** 16,

    pub fn getName(self: *const TensorDesc) []const u8 {
        const len = std.mem.indexOfScalar(u8, &self.name, 0) orelse self.name.len;
        return self.name[0..len];
    }
};

comptime {
    if (@sizeOf(TensorDesc) != 128) {
        @compileError(std.fmt.comptimePrint("TensorDesc size must be exactly 128 bytes, got {d}", .{@sizeOf(TensorDesc)}));
    }
}

/// Strict 64-Byte Fixed-Width Vocabulary Token Descriptor
pub const TokenDesc = extern struct {
    token_id: u32 = 0,
    token_type: i32 = 1,
    len: u16 = 0,
    reserved: [6]u8 = [_]u8{0} ** 6,
    text: [48]u8 = [_]u8{0} ** 48,

    pub fn getText(self: *const TokenDesc) []const u8 {
        const l = @min(@as(usize, self.len), self.text.len);
        return self.text[0..l];
    }

    /// Full token bytes: the pool entry when this token overflowed `text` and the entry is in bounds,
    /// otherwise the inline text. `pool` comes from `tokenPool` (empty for files without a pool).
    pub fn fullText(self: *const TokenDesc, pool: []const u8) []const u8 {
        const full = std.mem.readInt(u16, self.reserved[4..6], .little);
        if (full > self.len) {
            const off = std.mem.readInt(u32, self.reserved[0..4], .little);
            if (@as(usize, off) + full <= pool.len) return pool[off..][0..full];
        }
        return self.getText();
    }
};

/// The token overflow pool of a verified image (`blob` covers at least `tablesEndBytes`), or empty.
pub fn tokenPool(h: Header, blob: []const u8) []const u8 {
    const p = h.token_pool;
    if (p.sectors == 0 or p.bytes > p.sectors * SECTOR_SIZE) return &.{};
    const start = @as(usize, p.lba) * SECTOR_SIZE;
    if (start + p.bytes > blob.len) return &.{};
    return blob[start..][0..p.bytes];
}

comptime {
    if (@sizeOf(TokenDesc) != 64) {
        @compileError(std.fmt.comptimePrint("TokenDesc size must be exactly 64 bytes, got {d}", .{@sizeOf(TokenDesc)}));
    }
}

/// Strict 32-Byte Fixed-Width BPE Merge Descriptor
pub const MergeDesc = extern struct {
    rank: u32 = 0,
    len: u16 = 0,
    reserved: [2]u8 = [_]u8{0} ** 2,
    text: [24]u8 = [_]u8{0} ** 24,

    pub fn getText(self: *const MergeDesc) []const u8 {
        const l = @min(@as(usize, self.len), self.text.len);
        return self.text[0..l];
    }

    /// Full merge bytes. A merge longer than `text` keeps its 24-byte prefix inline, its full length in
    /// `len` and its token-pool offset in `rank` (rank is the descriptor index, so it is free to reuse).
    pub fn fullText(self: *const MergeDesc, pool: []const u8) []const u8 {
        if (self.len > self.text.len and @as(usize, self.rank) + self.len <= pool.len) return pool[self.rank..][0..self.len];
        return self.getText();
    }
};

test "KSF: version 1 and 2 headers are valid, 3 is not" {
    var h = Header{ .version = 1 };
    try std.testing.expect(h.isValid());
    h.version = 2;
    try std.testing.expect(h.isValid());
    h.version = 3;
    try std.testing.expect(!h.isValid());
}

test "MergeDesc.fullText reads a long merge from the pool" {
    const long = "\u{0120}Illegal ArgumentException";
    const pool = "xx" ++ long;
    var m = MergeDesc{ .rank = 2, .len = long.len };
    @memcpy(&m.text, long[0..24]);
    try std.testing.expectEqualStrings(long, m.fullText(pool));
    try std.testing.expectEqualStrings(long[0..24], m.fullText(""));
    var s = MergeDesc{ .rank = 5, .len = 4 };
    @memcpy(s.text[0..4], "Re e");
    try std.testing.expectEqualStrings("Re e", s.fullText(pool));
}

comptime {
    if (@sizeOf(MergeDesc) != 32) {
        @compileError(std.fmt.comptimePrint("MergeDesc size must be exactly 32 bytes, got {d}", .{@sizeOf(MergeDesc)}));
    }
}

/// Zero-parser direct memory cast: casts a 4096-byte raw sector to *const Header
pub fn parseHeaderSector(sector: *const [SECTOR_SIZE]u8) ?*const Header {
    const hdr: *const Header = @ptrCast(@alignCast(sector));
    if (hdr.isValid() and hdr.hp_version <= HP_VERSION) return hdr;
    return null;
}

/// True when `llm.initFromKsf` accepts a boot-slot KSF header: hp_version 1..=HP_VERSION,
/// or legacy hp_version 0 on LFM architectures; versions above HP_VERSION always fail closed.
pub fn isBootKsfLoadable(arch_name: []const u8, hp_version: u32) bool {
    return hp_version <= HP_VERSION and (hp_version >= 1 or std.mem.indexOf(u8, arch_name, "lfm") != null);
}

/// Zero-copy slice into the tensor descriptor table starting at sector lba
pub fn parseTensorTable(blob: []const u8, lba: u32, count: u32) []const TensorDesc {
    if (count == 0 or lba == 0) return &.{};
    const offset = @as(usize, lba) * SECTOR_SIZE;
    const bytes_needed = @as(usize, count) * @sizeOf(TensorDesc);
    if (offset + bytes_needed > blob.len) return &.{};
    const ptr: [*]const TensorDesc = @ptrCast(@alignCast(blob.ptr + offset));
    return ptr[0..count];
}

/// Zero-copy slice into the vocabulary token table starting at sector lba
pub fn parseTokenTable(blob: []const u8, lba: u32, count: u32) []const TokenDesc {
    if (count == 0 or lba == 0) return &.{};
    const offset = @as(usize, lba) * SECTOR_SIZE;
    const bytes_needed = @as(usize, count) * @sizeOf(TokenDesc);
    if (offset + bytes_needed > blob.len) return &.{};
    const ptr: [*]const TokenDesc = @ptrCast(@alignCast(blob.ptr + offset));
    return ptr[0..count];
}

/// Zero-copy slice into the BPE merge table starting at sector lba
pub fn parseMergeTable(blob: []const u8, lba: u32, count: u32) []const MergeDesc {
    if (count == 0 or lba == 0) return &.{};
    const offset = @as(usize, lba) * SECTOR_SIZE;
    const bytes_needed = @as(usize, count) * @sizeOf(MergeDesc);
    if (offset + bytes_needed > blob.len) return &.{};
    const ptr: [*]const MergeDesc = @ptrCast(@alignCast(blob.ptr + offset));
    return ptr[0..count];
}

/// Finds a tensor by name in a contiguous slice of TensorDesc (zero heap allocations)
pub fn findTensor(descs: []const TensorDesc, target_name: []const u8) ?*const TensorDesc {
    for (descs) |*t| {
        if (std.mem.eql(u8, t.getName(), target_name)) {
            return t;
        }
    }
    return null;
}

pub const VerifyError = error{ TooSmall, BadMagic, UnsupportedHpVersion, SizeMismatch, NotSectorMultiple, TableOutOfBounds, TensorOutOfBounds, TensorUndersized, NoMembrane, MembraneOutOfBounds, UnsupportedChecksum, ChecksumMismatch };

/// Parses the hyperparameter block at Header offset 232 from any alignment, keeping backward
/// compatibility with hp_version 0 and 1 files while exposing hp_version 2 adapter base identity
/// and the hp_version 3 LFM3 sliding-window settings.
pub fn parseHpBlock(blob: []const u8) VerifyError!HpBlock {
    if (blob.len < SECTOR_SIZE) return error.TooSmall;
    const ver = std.mem.readInt(u32, blob[4..8], .little);
    if (std.mem.readInt(u32, blob[0..4], .little) != KSF_MAGIC or ver < KSF_VERSION_MIN or ver > KSF_VERSION) return error.BadMagic;
    const hp_ver = std.mem.readInt(u32, blob[HP_OFFSET..][0..4], .little);
    if (hp_ver > HP_VERSION) return error.UnsupportedHpVersion;
    if (hp_ver == 0) return .{ .hp_version = 0 };
    var out = HpBlock{
        .hp_version = hp_ver,
        .n_kv_head = std.mem.readInt(u32, blob[HP_OFFSET + 4 ..][0..4], .little),
        .head_dim = std.mem.readInt(u32, blob[HP_OFFSET + 8 ..][0..4], .little),
        .rope_base = @bitCast(std.mem.readInt(u32, blob[HP_OFFSET + 12 ..][0..4], .little)),
        .rms_eps = @bitCast(std.mem.readInt(u32, blob[HP_OFFSET + 16 ..][0..4], .little)),
        .hp_flags = std.mem.readInt(u32, blob[HP_OFFSET + 20 ..][0..4], .little),
        .n_experts_used = std.mem.readInt(u32, blob[HP_OFFSET + 24 ..][0..4], .little),
    };
    if (hp_ver >= 2) {
        @memcpy(&out.base_arch, blob[HP_OFFSET + 28 ..][0..32]);
        out.base_block_count = std.mem.readInt(u32, blob[HP_OFFSET + 60 ..][0..4], .little);
    }
    if (hp_ver >= 3) {
        out.sliding_window = std.mem.readInt(u32, blob[HP_OFFSET + 64 ..][0..4], .little);
        out.swa_pattern = std.mem.readInt(u32, blob[HP_OFFSET + 68 ..][0..4], .little);
        out.rope_base_swa = @bitCast(std.mem.readInt(u32, blob[HP_OFFSET + 72 ..][0..4], .little));
    }
    return out;
}

/// Structural check of a whole .ksf image before any zero-parser cast trusts it.
/// Copies descriptors out, so it works on a buffer of any alignment.
/// min_membrane_bytes = 0 skips the plasticity extent check.
pub fn verify(blob: []const u8, min_membrane_bytes: u32) VerifyError!Header {
    return verifyPrefix(blob, blob.len, min_membrane_bytes);
}

/// Byte length of the image prefix that holds the header and all descriptor tables (tensor, vocab, merge).
/// A host tool reads this much, not the whole image, and passes it to `verifyPrefix`.
pub fn tablesEndBytes(h: Header) u64 {
    var end: u64 = SECTOR_SIZE;
    for ([_][2]u64{
        .{ h.tensor_table_lba, h.tensor_table_sectors },
        .{ h.vocab_table_lba, h.vocab_table_sectors },
        .{ h.merge_table_lba, h.merge_table_sectors },
        .{ h.token_pool.lba, h.token_pool.sectors },
    }) |t| if (t[1] > 0) {
        end = @max(end, (t[0] + t[1]) * SECTOR_SIZE);
    };
    return end;
}

/// `verify` over a prefix of an image whose full length is `file_len`; `head` must cover `tablesEndBytes`.
/// Every bounds check runs against `file_len`, so the result matches `verify` on the whole image.
pub fn verifyPrefix(head: []const u8, file_len: u64, min_membrane_bytes: u32) VerifyError!Header {
    if (head.len < SECTOR_SIZE) return error.TooSmall;
    const h = std.mem.bytesToValue(Header, head[0..SECTOR_SIZE]);
    if (!h.isValid()) return error.BadMagic;
    if (h.hp_version > HP_VERSION) return error.UnsupportedHpVersion;
    if (h.total_file_bytes != file_len) return error.SizeMismatch;
    if (file_len % SECTOR_SIZE != 0) return error.NotSectorMultiple;
    const n_sec: u64 = file_len / SECTOR_SIZE;
    const blob = head;

    const tables = [_]struct { lba: u64, sectors: u64, bytes: u64 }{
        .{ .lba = h.tensor_table_lba, .sectors = h.tensor_table_sectors, .bytes = @as(u64, h.tensor_count) * @sizeOf(TensorDesc) },
        .{ .lba = h.vocab_table_lba, .sectors = h.vocab_table_sectors, .bytes = @as(u64, h.vocab_count) * @sizeOf(TokenDesc) },
        .{ .lba = h.merge_table_lba, .sectors = h.merge_table_sectors, .bytes = @as(u64, h.merge_count) * @sizeOf(MergeDesc) },
        .{ .lba = h.token_pool.lba, .sectors = h.token_pool.sectors, .bytes = h.token_pool.bytes },
    };
    for (tables) |t| {
        if (t.bytes == 0) continue;
        if (t.lba == 0 or t.lba + t.sectors > n_sec or t.bytes > t.sectors * SECTOR_SIZE) return error.TableOutOfBounds;
    }
    if (h.integrity.magic == INTEGRITY_MAGIC) {
        if (h.integrity.algo != INTEGRITY_CRC32) return error.UnsupportedChecksum;
        const end = tablesEndBytes(h);
        if (blob.len < end) return error.TooSmall;
        if (std.hash.Crc32.hash(blob[0..INTEGRITY_OFFSET]) != h.integrity.header_crc or
            std.hash.Crc32.hash(blob[SECTOR_SIZE..@intCast(end)]) != h.integrity.tables_crc) return error.ChecksumMismatch;
    }
    // The descriptor loop below reads only the tensor table; a short prefix must still cover it.
    if (blob.len < @as(u64, h.tensor_table_lba) * SECTOR_SIZE + @as(u64, h.tensor_count) * @sizeOf(TensorDesc)) return error.TooSmall;

    const tt: usize = @as(usize, h.tensor_table_lba) * SECTOR_SIZE;
    for (0..h.tensor_count) |i| {
        const d = std.mem.bytesToValue(TensorDesc, blob[tt + i * @sizeOf(TensorDesc) ..][0..@sizeOf(TensorDesc)]);
        const t_end = std.math.add(u64, d.lba_offset, d.lba_count) catch return error.TensorOutOfBounds;
        if (d.lba_offset == 0 or t_end > n_sec) return error.TensorOutOfBounds;
        if (d.byte_size > d.lba_count * SECTOR_SIZE) return error.TensorUndersized;
    }

    if (min_membrane_bytes > 0) {
        if (h.plastic_membrane_lba == 0 or h.plastic_membrane_bytes < min_membrane_bytes) return error.NoMembrane;
        const sectors = (@as(u64, h.plastic_membrane_bytes) + SECTOR_SIZE - 1) / SECTOR_SIZE;
        const m_end = std.math.add(u64, h.plastic_membrane_lba, sectors) catch return error.MembraneOutOfBounds;
        if (m_end > n_sec) return error.MembraneOutOfBounds;
    }
    return h;
}

// ============================================================================
// Unit Tests: Verification of Kyaotik Synaptic Fabric Layout & Direct Casts
// ============================================================================

test "KSF: Header 4096-byte LBA alignment and zero-parse pointer cast" {
    var raw_sector: [SECTOR_SIZE]u8 align(4096) = [_]u8{0} ** SECTOR_SIZE;

    var mock_hdr = Header{
        .magic = KSF_MAGIC,
        .version = KSF_VERSION,
        .tensor_count = 12,
        .n_layer = 16,
        .n_embd = 2048,
        .l_cache = 3,
        .plastic_membrane_lba = 1024,
        .plastic_membrane_bytes = 65536,
    };
    @memcpy(mock_hdr.architecture[0..4], "lfm2");
    @memcpy(mock_hdr.model_name[0..5], "Reese");

    @memcpy(raw_sector[0..@sizeOf(Header)], std.mem.asBytes(&mock_hdr));

    const parsed = parseHeaderSector(&raw_sector) orelse return error.InvalidHeader;
    try std.testing.expect(parsed.isValid());
    try std.testing.expectEqualStrings("lfm2", parsed.getArch());
    try std.testing.expectEqualStrings("Reese", parsed.getName());
    try std.testing.expectEqual(@as(u32, 16), parsed.n_layer);
    try std.testing.expectEqual(@as(u32, 2048), parsed.n_embd);
    try std.testing.expectEqual(@as(u32, 3), parsed.l_cache);
    try std.testing.expectEqual(@as(u64, 1024), parsed.plastic_membrane_lba);
    try std.testing.expectEqual(@as(u32, 65536), parsed.plastic_membrane_bytes);
}

test "KSF: TensorDesc 128-byte fixed width and lookup" {
    var descs: [2]TensorDesc = undefined;

    // Tensor 0: ShortConv weight filter
    descs[0] = TensorDesc{
        .n_dims = 3,
        .dims = [_]u32{ 16, 3, 2048, 0 },
        .data_type = .fp32,
        .lba_offset = 2,
        .lba_count = 96,
        .byte_size = 393216,
    };
    @memcpy(descs[0].name[0..13], "shortconv.w1d");

    // Tensor 1: Plastic Membrane
    descs[1] = TensorDesc{
        .n_dims = 2,
        .dims = [_]u32{ 2048, 4, 0, 0 },
        .data_type = .fp32,
        .lba_offset = 98,
        .lba_count = 16,
        .byte_size = 65536,
    };
    @memcpy(descs[1].name[0..14], "plastic.matrix");

    const t0 = findTensor(&descs, "shortconv.w1d");
    try std.testing.expect(t0 != null);
    try std.testing.expectEqual(@as(u64, 2), t0.?.lba_offset);
    try std.testing.expectEqual(@as(u64, 393216), t0.?.byte_size);

    const t1 = findTensor(&descs, "plastic.matrix");
    try std.testing.expect(t1 != null);
    try std.testing.expectEqual(@as(u64, 98), t1.?.lba_offset);

    const t_none = findTensor(&descs, "nonexistent");
    try std.testing.expect(t_none == null);
}

test "KSF: TokenDesc 64-byte layout and zero-copy table slice" {
    var token_sector: [SECTOR_SIZE]u8 align(4096) = [_]u8{0} ** SECTOR_SIZE;
    var t0 = TokenDesc{
        .token_id = 0,
        .token_type = 3, // Control token
        .len = 12,
    };
    @memcpy(t0.text[0..12], "<|im_start|>");

    var t1 = TokenDesc{
        .token_id = 1,
        .token_type = 1, // Normal token
        .len = 5,
    };
    @memcpy(t1.text[0..5], "Reese");

    @memcpy(token_sector[0..64], std.mem.asBytes(&t0));
    @memcpy(token_sector[64..128], std.mem.asBytes(&t1));

    // Construct a mock multi-sector blob with vocab table at LBA 1
    var blob: [8192]u8 align(4096) = [_]u8{0} ** 8192;
    @memcpy(blob[4096..8192], &token_sector);

    const tokens = parseTokenTable(&blob, 1, 2);
    try std.testing.expectEqual(@as(usize, 2), tokens.len);
    try std.testing.expectEqual(@as(u32, 0), tokens[0].token_id);
    try std.testing.expectEqual(@as(i32, 3), tokens[0].token_type);
    try std.testing.expectEqualStrings("<|im_start|>", tokens[0].getText());

    try std.testing.expectEqual(@as(u32, 1), tokens[1].token_id);
    try std.testing.expectEqual(@as(i32, 1), tokens[1].token_type);
    try std.testing.expectEqualStrings("Reese", tokens[1].getText());
}

test "KSF: MergeDesc 32-byte layout and zero-copy table slice" {
    var merge_sector: [SECTOR_SIZE]u8 align(4096) = [_]u8{0} ** SECTOR_SIZE;
    var m0 = MergeDesc{
        .rank = 0,
        .len = 3,
    };
    @memcpy(m0.text[0..3], "t h");

    var m1 = MergeDesc{
        .rank = 1,
        .len = 4,
    };
    @memcpy(m1.text[0..4], "th e");

    @memcpy(merge_sector[0..32], std.mem.asBytes(&m0));
    @memcpy(merge_sector[32..64], std.mem.asBytes(&m1));

    var blob: [8192]u8 align(4096) = [_]u8{0} ** 8192;
    @memcpy(blob[4096..8192], &merge_sector);

    const merges = parseMergeTable(&blob, 1, 2);
    try std.testing.expectEqual(@as(usize, 2), merges.len);
    try std.testing.expectEqual(@as(u32, 0), merges[0].rank);
    try std.testing.expectEqualStrings("t h", merges[0].getText());

    try std.testing.expectEqual(@as(u32, 1), merges[1].rank);
    try std.testing.expectEqualStrings("th e", merges[1].getText());
}
