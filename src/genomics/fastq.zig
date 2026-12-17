const std = @import("std");
const engine = @import("engine.zig");

/// A single genomic sequence read from a FASTQ stream
pub const FastqRead = struct {
    id: []const u8,
    sequence: []const u8,
    quality: []const u8,

    /// Convert the first 32 base pairs of the read into a packed 2-bit 64-bit word
    pub fn toPacked32(self: FastqRead) ?u64 {
        if (self.sequence.len < 32) return null;
        var word: u64 = 0;
        for (0..32) |i| {
            const b = engine.encodeBase(self.sequence[i]);
            word |= (@as(u64, b) << @intCast(i * 2));
        }
        return word;
    }

    /// Calculate the average Phred quality score (Q-score) of the read
    /// Higher is better: Q30 = 99.9% accuracy, Q20 = 99% accuracy.
    pub fn averageQuality(self: FastqRead) f32 {
        if (self.quality.len == 0) return 0.0;
        var total: u32 = 0;
        for (self.quality) |q| {
            // Standard Sanger / Illumina 1.8+ offset is 33
            const phred = if (q >= 33) q - 33 else 0;
            total += phred;
        }
        return @as(f32, @floatFromInt(total)) / @as(f32, @floatFromInt(self.quality.len));
    }
};

/// High-throughput zero-allocation streaming FASTQ iterator
pub const FastqIterator = struct {
    buffer: []const u8,
    cursor: usize = 0,

    pub fn init(buffer: []const u8) FastqIterator {
        return FastqIterator{ .buffer = buffer, .cursor = 0 };
    }

    fn nextLine(self: *FastqIterator) ?[]const u8 {
        if (self.cursor >= self.buffer.len) return null;
        const start = self.cursor;
        while (self.cursor < self.buffer.len and self.buffer[self.cursor] != '\n' and self.buffer[self.cursor] != '\r') {
            self.cursor += 1;
        }
        const line = self.buffer[start..self.cursor];
        if (self.cursor < self.buffer.len and self.buffer[self.cursor] == '\r') {
            self.cursor += 1;
        }
        if (self.cursor < self.buffer.len and self.buffer[self.cursor] == '\n') {
            self.cursor += 1;
        }
        return line;
    }

    pub fn next(self: *FastqIterator) ?FastqRead {
        while (true) {
            const line1 = self.nextLine() orelse return null;
            const trimmed1 = std.mem.trim(u8, line1, " \t\r\n");
            if (trimmed1.len == 0) continue;
            if (trimmed1[0] != '@') continue;

            const seq = self.nextLine() orelse return null;
            const plus = self.nextLine() orelse return null;
            _ = plus;
            const qual = self.nextLine() orelse return null;

            return FastqRead{
                .id = trimmed1[1..],
                .sequence = std.mem.trim(u8, seq, " \t\r\n"),
                .quality = std.mem.trim(u8, qual, " \t\r\n"),
            };
        }
    }
};

test "FASTQ: Parse synthetic 4-line read stream with zero allocations" {
    const raw_fastq =
        \\@SEQ_ID_001 Nanopore raw read sample 1
        \\ATTAAAGGTTTATACCTTCCCAGGTAACAAACCAACCAACT
        \\+
        \\IIIIIIIIIIIIIIIIIIIIIIIIIIIIIIIIIIIIIIIII
        \\@SEQ_ID_002 Nanopore raw read sample 2
        \\CGAACTTTAAAATCTGTGTGGCTGTCACTCGGCTGCATGCT
        \\+
        \\HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH
        \\
    ;

    var iter = FastqIterator.init(raw_fastq);

    // Read 1
    const r1 = iter.next().?;
    try std.testing.expectEqualStrings("SEQ_ID_001 Nanopore raw read sample 1", r1.id);
    try std.testing.expectEqualStrings("ATTAAAGGTTTATACCTTCCCAGGTAACAAACCAACCAACT", r1.sequence);
    try std.testing.expect(r1.sequence.len == 41);
    try std.testing.expect(r1.averageQuality() > 30.0);

    // Verify 2-bit packing on 32-bp prefix
    const packed1 = r1.toPacked32().?;
    try std.testing.expect(packed1 != 0);

    // Read 2
    const r2 = iter.next().?;
    try std.testing.expectEqualStrings("SEQ_ID_002 Nanopore raw read sample 2", r2.id);
    try std.testing.expect(r2.averageQuality() > 30.0);

    // End of stream
    try std.testing.expect(iter.next() == null);
}
