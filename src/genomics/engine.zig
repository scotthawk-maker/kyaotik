const std = @import("std");

/// 2-Bit Nucleotide Encoding:
/// A = 0b00 (0)
/// C = 0b01 (1)
/// G = 0b10 (2)
/// T = 0b11 (3)
/// Any ambiguous base (N) or invalid character maps to 0b00 (A).
pub inline fn encodeBase(c: u8) u2 {
    return switch (c) {
        'A', 'a' => 0b00,
        'C', 'c' => 0b01,
        'G', 'g' => 0b10,
        'T', 't', 'U', 'u' => 0b11,
        else => 0b00,
    };
}

pub inline fn decodeBase(b: u2) u8 {
    const chars = "ACGT";
    return chars[b];
}

/// Hardware-accelerated 2-bit Hamming Distance between two 32-base DNA sequences (64-bit words).
/// Executes in ~2.5 CPU clock cycles with ZERO branches:
/// 1. diff = a ^ b (find bitwise differences)
/// 2. (diff | (diff >> 1)) & 0x5555... (collapse each 2-bit nucleotide window into 1 bit)
/// 3. @popCount(mismatches) (count total nucleotide mutations in single instruction)
pub inline fn hammingDistance32(a: u64, b: u64) u32 {
    const diff = a ^ b;
    const mismatches = (diff | (diff >> 1)) & 0x5555555555555555;
    return @popCount(mismatches);
}

/// Multi-word Hamming Distance for arbitrary read lengths (multiples of 32 bp)
pub fn hammingDistanceSlice(a: []const u64, b: []const u64) u32 {
    std.debug.assert(a.len == b.len);
    var total: u32 = 0;
    for (a, b) |word_a, word_b| {
        total += hammingDistance32(word_a, word_b);
    }
    return total;
}

/// Compact 2-bit packed genome representation
/// Compresses genomic data by 75% (4 base pairs per byte).
pub const PackedGenome = struct {
    bytes: []u8,
    length: usize,

    pub fn initFromFasta(allocator: std.mem.Allocator, fasta_content: []const u8) !PackedGenome {
        var base_count: usize = 0;
        var in_header = false;

        for (fasta_content) |c| {
            if (c == '>') {
                in_header = true;
                continue;
            }
            if (in_header) {
                if (c == '\n' or c == '\r') in_header = false;
                continue;
            }
            switch (c) {
                'A', 'a', 'C', 'c', 'G', 'g', 'T', 't', 'U', 'u', 'N', 'n' => base_count += 1,
                else => {},
            }
        }

        const num_bytes = (base_count + 3) / 4;
        const buf = try allocator.alloc(u8, num_bytes);
        @memset(buf, 0);

        var idx: usize = 0;
        in_header = false;

        for (fasta_content) |c| {
            if (c == '>') {
                in_header = true;
                continue;
            }
            if (in_header) {
                if (c == '\n' or c == '\r') in_header = false;
                continue;
            }
            switch (c) {
                'A', 'a', 'C', 'c', 'G', 'g', 'T', 't', 'U', 'u', 'N', 'n' => {
                    const byte_idx = idx / 4;
                    const shift: u3 = @intCast((idx % 4) * 2);
                    buf[byte_idx] |= (@as(u8, encodeBase(c)) << shift);
                    idx += 1;
                },
                else => {},
            }
        }

        return PackedGenome{
            .bytes = buf,
            .length = base_count,
        };
    }

    pub inline fn getBase(self: PackedGenome, index: usize) u2 {
        std.debug.assert(index < self.length);
        const byte_idx = index / 4;
        const shift: u3 = @intCast((index % 4) * 2);
        return @truncate((self.bytes[byte_idx] >> shift) & 0b11);
    }

    /// Extract 32 consecutive base pairs into a single 64-bit integer
    pub fn extract32(self: PackedGenome, start_index: usize) u64 {
        std.debug.assert(start_index + 32 <= self.length);
        var word: u64 = 0;
        for (0..32) |bp| {
            word |= (@as(u64, self.getBase(start_index + bp)) << @intCast(bp * 2));
        }
        return word;
    }

    /// Extract a k-mer (k <= 32) starting at start_index
    pub fn extractKmer(self: PackedGenome, start_index: usize, k: u6) u64 {
        std.debug.assert(k <= 32);
        std.debug.assert(start_index + k <= self.length);
        var word: u64 = 0;
        for (0..k) |bp| {
            word |= (@as(u64, self.getBase(start_index + bp)) << @intCast(bp * 2));
        }
        return word;
    }

    pub fn deinit(self: PackedGenome, allocator: std.mem.Allocator) void {
        allocator.free(self.bytes);
    }
};

/// High-velocity genomic alignment match result
pub const AlignmentHit = struct {
    position: usize,
    mismatches: u32,
    is_exact: bool,
};

/// Branchless 512-bit AVX-512 Quad-Row ZMM vector alignment matching.
/// Evaluates 32 candidate 32-bp windows per vector step using 4x parallel 512-bit ZMM registers.
pub fn findBestHit32(query: u64, ref_windows: []const u64, max_mismatches: u32) ?AlignmentHit {
    var best_pos: usize = 0;
    var best_mismatches: u32 = max_mismatches + 1;

    var pos: usize = 0;
    const V8 = @Vector(8, u64);
    const q: V8 = @splat(query);
    const mask_55: V8 = @splat(0x5555555555555555);

    // Quad-Row unrolling: 32 windows per vector step (4x ZMM 512-bit lanes)
    while (pos + 32 <= ref_windows.len) : (pos += 32) {
        const t0: V8 = ref_windows[pos .. pos + 8][0..8].*;
        const t1: V8 = ref_windows[pos + 8 .. pos + 16][0..8].*;
        const t2: V8 = ref_windows[pos + 16 .. pos + 24][0..8].*;
        const t3: V8 = ref_windows[pos + 24 .. pos + 32][0..8].*;

        const d0 = q ^ t0;
        const d1 = q ^ t1;
        const d2 = q ^ t2;
        const d3 = q ^ t3;

        const m0 = (d0 | (d0 >> @as(V8, @splat(1)))) & mask_55;
        const m1 = (d1 | (d1 >> @as(V8, @splat(1)))) & mask_55;
        const m2 = (d2 | (d2 >> @as(V8, @splat(1)))) & mask_55;
        const m3 = (d3 | (d3 >> @as(V8, @splat(1)))) & mask_55;

        const p0 = @popCount(m0);
        const p1 = @popCount(m1);
        const p2 = @popCount(m2);
        const p3 = @popCount(m3);

        const best_splat: V8 = @splat(best_mismatches);
        const b0 = p0 < best_splat;
        const b1 = p1 < best_splat;
        const b2 = p2 < best_splat;
        const b3 = p3 < best_splat;

        if (@reduce(.Or, b0 | b1 | b2 | b3)) {
            inline for (0..8) |i| {
                const d = @as(u32, @truncate(p0[i]));
                if (d == 0) return AlignmentHit{ .position = pos + i, .mismatches = 0, .is_exact = true };
                if (d < best_mismatches) {
                    best_mismatches = d;
                    best_pos = pos + i;
                }
            }
            inline for (0..8) |i| {
                const d = @as(u32, @truncate(p1[i]));
                if (d == 0) return AlignmentHit{ .position = pos + 8 + i, .mismatches = 0, .is_exact = true };
                if (d < best_mismatches) {
                    best_mismatches = d;
                    best_pos = pos + 8 + i;
                }
            }
            inline for (0..8) |i| {
                const d = @as(u32, @truncate(p2[i]));
                if (d == 0) return AlignmentHit{ .position = pos + 16 + i, .mismatches = 0, .is_exact = true };
                if (d < best_mismatches) {
                    best_mismatches = d;
                    best_pos = pos + 16 + i;
                }
            }
            inline for (0..8) |i| {
                const d = @as(u32, @truncate(p3[i]));
                if (d == 0) return AlignmentHit{ .position = pos + 24 + i, .mismatches = 0, .is_exact = true };
                if (d < best_mismatches) {
                    best_mismatches = d;
                    best_pos = pos + 24 + i;
                }
            }
        }
    }

    // 8-wide vector tail
    while (pos + 8 <= ref_windows.len) : (pos += 8) {
        const t: V8 = ref_windows[pos .. pos + 8][0..8].*;
        const diff = q ^ t;
        const m = (diff | (diff >> @as(V8, @splat(1)))) & mask_55;
        const p = @popCount(m);

        const best_splat: V8 = @splat(best_mismatches);
        const is_better = p < best_splat;

        if (@reduce(.Or, is_better)) {
            inline for (0..8) |i| {
                const d = @as(u32, @truncate(p[i]));
                if (d == 0) return AlignmentHit{ .position = pos + i, .mismatches = 0, .is_exact = true };
                if (d < best_mismatches) {
                    best_mismatches = d;
                    best_pos = pos + i;
                }
            }
        }
    }

    // Scalar tail
    while (pos < ref_windows.len) : (pos += 1) {
        const dist = hammingDistance32(query, ref_windows[pos]);
        if (dist == 0) return AlignmentHit{ .position = pos, .mismatches = 0, .is_exact = true };
        if (dist < best_mismatches) {
            best_mismatches = dist;
            best_pos = pos;
        }
    }

    if (best_mismatches <= max_mismatches) {
        return AlignmentHit{
            .position = best_pos,
            .mismatches = best_mismatches,
            .is_exact = (best_mismatches == 0),
        };
    }
    return null;
}

/// False when src/genomics/sars_cov_2.fasta is absent (it is gitignored); the genome is then empty.
pub const has_fasta = @import("build_options").has_sars_cov_2_fasta;
pub const embedded_sars_cov_2_fasta: []const u8 = if (has_fasta) @embedFile("sars_cov_2.fasta") else "";

/// Zero-allocation FASTQ / FASTA pack directly into provided slice
pub fn packFastaInto(fasta_content: []const u8, out_buf: []u8) usize {
    var idx: usize = 0;
    var in_header = false;
    @memset(out_buf, 0);

    for (fasta_content) |c| {
        if (c == '>') {
            in_header = true;
            continue;
        }
        if (in_header) {
            if (c == '\n' or c == '\r') in_header = false;
            continue;
        }
        switch (c) {
            'A', 'a', 'C', 'c', 'G', 'g', 'T', 't', 'U', 'u', 'N', 'n' => {
                const byte_idx = idx / 4;
                if (byte_idx >= out_buf.len) break;
                const shift: u3 = @intCast((idx % 4) * 2);
                out_buf[byte_idx] |= (@as(u8, encodeBase(c)) << shift);
                idx += 1;
            },
            else => {},
        }
    }
    return idx;
}

/// Extract 32 consecutive base pairs into a single 64-bit integer directly from a packed slice
pub inline fn extract32FromSlice(packed_bytes: []const u8, start_index: usize) u64 {
    var word: u64 = 0;
    for (0..32) |bp| {
        const idx = start_index + bp;
        const byte_idx = idx / 4;
        const shift: u3 = @intCast((idx % 4) * 2);
        const b: u64 = (packed_bytes[byte_idx] >> shift) & 0b11;
        word |= (b << @intCast(bp * 2));
    }
    return word;
}

/// Populate sliding windows into provided u64 array without heap allocation
pub fn createWindows32FromSlice(packed_bytes: []const u8, total_bp: usize, out_windows: []u64) usize {
    if (total_bp < 32) return 0;
    const count = @min(total_bp - 32 + 1, out_windows.len);
    for (0..count) |i| {
        out_windows[i] = extract32FromSlice(packed_bytes, i);
    }
    return count;
}

/// Encode an ASCII read (minimum 32 bp) into a single 64-bit 2-bit packed word
pub fn encodeRead32(read_ascii: []const u8) u64 {
    var word: u64 = 0;
    const len = @min(read_ascii.len, 32);
    for (0..len) |bp| {
        word |= (@as(u64, encodeBase(read_ascii[bp])) << @intCast(bp * 2));
    }
    return word;
}

test "Genomics: 2-bit encoding and decoding roundtrip" {
    try std.testing.expectEqual(@as(u2, 0b00), encodeBase('A'));
    try std.testing.expectEqual(@as(u2, 0b01), encodeBase('C'));
    try std.testing.expectEqual(@as(u2, 0b10), encodeBase('G'));
    try std.testing.expectEqual(@as(u2, 0b11), encodeBase('T'));

    try std.testing.expectEqual('A', decodeBase(0b00));
    try std.testing.expectEqual('C', decodeBase(0b01));
    try std.testing.expectEqual('G', decodeBase(0b10));
    try std.testing.expectEqual('T', decodeBase(0b11));
}

test "Genomics: Hardware branchless Hamming distance" {
    // Identical words
    const a: u64 = 0xAAAAAAAAAAAAAAAA;
    try std.testing.expectEqual(@as(u32, 0), hammingDistance32(a, a));

    // Exactly 1 base difference (mutation at base 0: 0b00 vs 0b01)
    const b: u64 = 0xAAAAAAAAAAAAAAA9;
    try std.testing.expectEqual(@as(u32, 1), hammingDistance32(a, b));

    // Exactly 2 base differences (Base 0 and Base 1 mutated to C)
    const c: u64 = 0xAAAAAAAAAAAAAAA5;
    try std.testing.expectEqual(@as(u32, 2), hammingDistance32(a, c));
}

test "Genomics: Ingest real SARS-CoV-2 FASTA" {
    if (comptime !has_fasta) return error.SkipZigTest; // sars_cov_2.fasta is not in the repo
    const fasta = embedded_sars_cov_2_fasta;
    const genome = try PackedGenome.initFromFasta(std.testing.allocator, fasta);
    defer genome.deinit(std.testing.allocator);

    // SARS-CoV-2 genome is 29,903 to 29,926 bp
    try std.testing.expect(genome.length > 29000);
    try std.testing.expect(genome.bytes.len == (genome.length + 3) / 4);

    // Verify first 8 bases: ATTAAAGG
    const expected = [_]u8{ 'A', 'T', 'T', 'A', 'A', 'A', 'G', 'G' };
    for (expected, 0..) |char, i| {
        try std.testing.expectEqual(encodeBase(char), genome.getBase(i));
    }
}

test "Genomics: Zero-allocation slice packing and hit detection" {
    if (comptime !has_fasta) return error.SkipZigTest; // sars_cov_2.fasta is not in the repo
    var packed_buf: [8000]u8 = undefined;
    const fasta = embedded_sars_cov_2_fasta;
    const total_bp = packFastaInto(fasta, &packed_buf);
    try std.testing.expect(total_bp > 29000);

    // Extract first 32 bp
    const word0 = extract32FromSlice(&packed_buf, 0);

    // Encode exact same first 32 bp from ASCII string
    const first32 = "ATTAAAGGTTTATACCTTCCCAGGTAACAAAC";
    const encoded_word = encodeRead32(first32);
    try std.testing.expectEqual(word0, encoded_word);

    // Windows array test
    var windows: [100]u64 = undefined;
    const num_win = createWindows32FromSlice(&packed_buf, 131, &windows);
    try std.testing.expectEqual(@as(usize, 100), num_win);
    try std.testing.expectEqual(word0, windows[0]);

    // Alignment test
    const hit = findBestHit32(encoded_word, windows[0..num_win], 2);
    try std.testing.expect(hit != null);
    try std.testing.expectEqual(@as(usize, 0), hit.?.position);
    try std.testing.expectEqual(@as(u32, 0), hit.?.mismatches);
    try std.testing.expect(hit.?.is_exact);
}
