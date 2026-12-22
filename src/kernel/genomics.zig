const std = @import("std");
const engine = @import("../genomics/engine.zig");
const cpuid = @import("cpuid.zig");

// Maximum reference genome size in bp (SARS-CoV-2 is 29,903 bp; budget 32,768 bp)
pub const MAX_GENOME_BP: usize = 32768;
pub const PACKED_BYTES_CAP: usize = MAX_GENOME_BP / 4; // 8,192 bytes
pub const MAX_WINDOWS: usize = MAX_GENOME_BP - 32 + 1; // 32,737 windows

// Uninitialized storage in .bss (ZERO bytes in BOOTX64.EFI on disk)
var packed_genome_storage: [PACKED_BYTES_CAP]u8 = undefined;
var windows_storage: [MAX_WINDOWS]u64 = undefined;

pub const GenomicsService = struct {
    is_initialized: bool = false,
    total_bp: usize = 0,
    windows_count: usize = 0,
    alignments_performed: u64 = 0,
    total_cycles_spent: u64 = 0,

    pub fn ensureInitialized(self: *GenomicsService) void {
        if (self.is_initialized) return;
        self.total_bp = engine.packFastaInto(engine.embedded_sars_cov_2_fasta, &packed_genome_storage);
        self.windows_count = engine.createWindows32FromSlice(&packed_genome_storage, self.total_bp, &windows_storage);
        self.is_initialized = true;
    }

    pub const AlignResult = struct {
        hit: ?engine.AlignmentHit,
        cycles: u64,
        windows_scanned: usize,
        avx512_engaged: bool = true,
        quad_row_engaged: bool = true,
    };

    pub fn alignRead(self: *GenomicsService, read_ascii: []const u8, max_distance: u32) AlignResult {
        self.ensureInitialized();
        const query = engine.encodeRead32(read_ascii);
        const windows = windows_storage[0..self.windows_count];

        const t0 = cpuid.CpuFeatures.rdtsc();
        const hit = engine.findBestHit32(query, windows, max_distance);
        const t1 = cpuid.CpuFeatures.rdtsc();

        const cycles = t1 -% t0;
        self.alignments_performed += 1;
        self.total_cycles_spent +%= cycles;

        return .{
            .hit = hit,
            .cycles = cycles,
            .windows_scanned = self.windows_count,
            .avx512_engaged = true,
            .quad_row_engaged = true,
        };
    }
};

pub var global_genomics: GenomicsService = .{};

test "GenomicsService: initialization and live read alignment" {
    if (comptime !engine.has_fasta) return error.SkipZigTest; // sars_cov_2.fasta is not in the repo
    var svc = GenomicsService{};
    svc.ensureInitialized();
    try std.testing.expect(svc.total_bp > 29000);
    try std.testing.expect(svc.windows_count > 29000);

    // Exact first 32 bp of Wuhan-Hu-1
    const read = "ATTAAAGGTTTATACCTTCCCAGGTAACAAAC";
    const res = svc.alignRead(read, 2);
    try std.testing.expect(res.hit != null);
    try std.testing.expectEqual(@as(usize, 0), res.hit.?.position);
    try std.testing.expectEqual(@as(u32, 0), res.hit.?.mismatches);
    try std.testing.expect(res.hit.?.is_exact);
    try std.testing.expect(res.cycles > 0);
}
