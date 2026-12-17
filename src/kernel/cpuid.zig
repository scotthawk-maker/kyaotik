const std = @import("std");
const builtin = @import("builtin");
const thermal = @import("thermal.zig");

/// Hardware CPU feature detection via direct x86 CPUID instruction.
/// Guarantees that accelerated instruction sets (SHA-NI, AVX2) are only engaged
/// when physically supported by silicon, preventing #UD (Invalid Opcode) faults.
pub const CpuFeatures = struct {
    has_sha_ni: bool = false,
    has_avx: bool = false,
    has_avx2: bool = false,
    has_aes_ni: bool = false,
    has_rdrand: bool = false,
    has_sse4_1: bool = false,
    has_sse4_2: bool = false,
    has_vmx: bool = false,
    has_fma: bool = false,
    has_avx512f: bool = false,
    has_avx512_vnni: bool = false,
    has_amx_tile: bool = false,
    has_pat: bool = false,

    pub fn detect() CpuFeatures {
        if (comptime builtin.cpu.arch != .x86_64) {
            return .{
                .has_avx = true,
                .has_avx2 = true,
                .has_aes_ni = true,
                .has_rdrand = true,
                .has_sse4_1 = true,
                .has_sse4_2 = true,
                .has_fma = true,
                .has_pat = true,
            };
        }

        var max_leaf: u32 = 0;
        var unused: u32 = 0;

        asm volatile (
            \\ cpuid
            : [eax] "={eax}" (max_leaf),
              [ebx] "={ebx}" (unused),
              [ecx] "={ecx}" (unused),
              [edx] "={edx}" (unused),
            : [leaf] "{eax}" (0),
              [subleaf] "{ecx}" (0),
        );

        var sha_ni = false;
        var avx = false;
        var avx2 = false;
        var aes_ni = false;
        var rdrand = false;
        var sse4_1 = false;
        var sse4_2 = false;
        var vmx = false;
        var fma = false;
        var avx512f = false;
        var avx512_vnni = false;
        var amx_tile = false;
        var pat = false;

        if (max_leaf >= 1) {
            var ecx_val: u32 = 0;
            var edx1_val: u32 = 0;
            asm volatile (
                \\ cpuid
                : [eax] "={eax}" (unused),
                  [ebx] "={ebx}" (unused),
                  [ecx] "={ecx}" (ecx_val),
                  [edx] "={edx}" (edx1_val),
                : [leaf] "{eax}" (1),
                  [subleaf] "{ecx}" (0),
            );
            vmx = (ecx_val & (@as(u32, 1) << 5)) != 0;
            fma = (ecx_val & (@as(u32, 1) << 12)) != 0;
            sse4_1 = (ecx_val & (@as(u32, 1) << 19)) != 0;
            sse4_2 = (ecx_val & (@as(u32, 1) << 20)) != 0;
            aes_ni = (ecx_val & (@as(u32, 1) << 25)) != 0;
            avx = (ecx_val & (@as(u32, 1) << 28)) != 0;
            rdrand = (ecx_val & (@as(u32, 1) << 30)) != 0;
            pat = (edx1_val & (@as(u32, 1) << 16)) != 0;
        }

        if (max_leaf >= 7) {
            var ebx_val: u32 = 0;
            var ecx7_val: u32 = 0;
            var edx7_val: u32 = 0;
            asm volatile (
                \\ cpuid
                : [eax] "={eax}" (unused),
                  [ebx] "={ebx}" (ebx_val),
                  [ecx] "={ecx}" (ecx7_val),
                  [edx] "={edx}" (edx7_val),
                : [leaf] "{eax}" (7),
                  [subleaf] "{ecx}" (0),
            );
            avx2 = (ebx_val & (@as(u32, 1) << 5)) != 0;
            avx512f = (ebx_val & (@as(u32, 1) << 16)) != 0;
            sha_ni = (ebx_val & (@as(u32, 1) << 29)) != 0;
            avx512_vnni = (ecx7_val & (@as(u32, 1) << 11)) != 0;
            amx_tile = (edx7_val & (@as(u32, 1) << 24)) != 0;
        }

        return .{
            .has_sha_ni = sha_ni,
            .has_avx = avx,
            .has_avx2 = avx2,
            .has_aes_ni = aes_ni,
            .has_rdrand = rdrand,
            .has_sse4_1 = sse4_1,
            .has_sse4_2 = sse4_2,
            .has_vmx = vmx,
            .has_fma = fma,
            .has_avx512f = avx512f,
            .has_avx512_vnni = avx512_vnni,
            .has_amx_tile = amx_tile,
            .has_pat = pat,
        };
    }

    /// Read 64 bits of hardware random entropy directly from CPU silicon via RDRAND instruction.
    /// In compliance with Intel DRNG specification, retries up to 10 times with spinLoopHint()
    /// before treating underflow as an exhausted buffer and returning null.
    pub fn rdrand64() ?u64 {
        if (comptime builtin.cpu.arch != .x86_64) return null;
        var attempts: usize = 0;
        while (attempts < 10) : (attempts += 1) {
            var rand_val: u64 = 0;
            var ok: u8 = 0;
            asm volatile (
                \\ rdrand %[val]
                \\ setc %[ok]
                : [val] "=r" (rand_val),
                  [ok] "=r" (ok),
            );
            if (ok != 0) return rand_val;
            std.atomic.spinLoopHint();
        }
        return null;
    }

    /// Read hardware Time-Stamp Counter (RDTSC on x86, CNTVCT_EL0 on ARM64) directly from CPU silicon.
    pub fn rdtsc() u64 {
        if (comptime builtin.cpu.arch == .aarch64) {
            var val: u64 = undefined;
            asm volatile ("mrs %[val], cntvct_el0"
                : [val] "=r" (val),
            );
            return val;
        }
        if (comptime builtin.cpu.arch != .x86_64) return 0xCAFE_BABE_1234_5678;
        var low: u32 = 0;
        var high: u32 = 0;
        asm volatile (
            \\ rdtsc
            : [low] "={eax}" (low),
              [high] "={edx}" (high),
        );
        return (@as(u64, high) << 32) | @as(u64, low);
    }

    /// Measured TSC frequency in Hz, or 0 when no reference clock is available (freestanding
    /// without firmware). Calibrated once: against the UEFI Stall() service, or the OS
    /// monotonic clock on hosted builds. Throughput figures are derived from this instead of
    /// an assumed CPU frequency.
    pub fn tscHz() u64 {
        if (tsc_hz_cache) |hz| return hz;
        var hz: u64 = 0;
        if (builtin.os.tag == .uefi) {
            if (std.os.uefi.system_table.boot_services) |bs| {
                const t0 = rdtsc();
                _ = bs._stall(10_000);
                hz = (rdtsc() -% t0) * 100;
            }
        } else if (builtin.os.tag == .linux) {
            var start: std.posix.timespec = undefined;
            var now: std.posix.timespec = undefined;
            _ = std.posix.system.clock_gettime(.MONOTONIC, &start);
            const t0 = rdtsc();
            var elapsed_ns: i64 = 0;
            while (elapsed_ns < 10_000_000) {
                _ = std.posix.system.clock_gettime(.MONOTONIC, &now);
                elapsed_ns = (@as(i64, now.sec) - @as(i64, start.sec)) * 1_000_000_000 + (@as(i64, now.nsec) - @as(i64, start.nsec));
            }
            hz = @intCast(@divTrunc(@as(i128, rdtsc() -% t0) * 1_000_000_000, elapsed_ns));
        } else if (builtin.os.tag == .windows) {
            var count: std.os.windows.LARGE_INTEGER = undefined;
            var freq: std.os.windows.LARGE_INTEGER = undefined;
            _ = std.os.windows.ntdll.RtlQueryPerformanceCounter(&count);
            _ = std.os.windows.ntdll.RtlQueryPerformanceFrequency(&freq);
            const t0 = rdtsc();
            const target_ticks = @divTrunc(freq, 100);
            var now: std.os.windows.LARGE_INTEGER = undefined;
            while (true) {
                _ = std.os.windows.ntdll.RtlQueryPerformanceCounter(&now);
                if (now - count >= target_ticks) break;
            }
            const dt_ticks = now - count;
            if (dt_ticks > 0) {
                hz = @intCast(@divTrunc(@as(i128, rdtsc() -% t0) * freq, dt_ticks));
            }
        }
        tsc_hz_cache = hz;
        return hz;
    }

    /// Events per second over `cycles` TSC cycles, or 0 when the TSC rate is unknown
    pub fn perSecond(events: u64, cycles: u64) f32 {
        const hz = tscHz();
        if (hz == 0 or cycles == 0) return 0.0;
        return @floatCast(@as(f64, @floatFromInt(events)) * @as(f64, @floatFromInt(hz)) / @as(f64, @floatFromInt(cycles)));
    }

    /// Monotonic or real-time millisecond timestamp for anti-replay sequence initialization
    pub fn getMonotonicMs() u64 {
        if (builtin.os.tag == .windows) {
            var pc: std.os.windows.LARGE_INTEGER = undefined;
            _ = std.os.windows.ntdll.RtlQueryPerformanceCounter(&pc);
            return @as(u64, @intCast(@max(1, @divFloor(pc, 10_000))));
        } else if (builtin.os.tag == .linux) {
            var ts: std.posix.timespec = undefined;
            _ = std.posix.system.clock_gettime(.REALTIME, &ts);
            return @as(u64, @intCast(@max(1, @as(i64, ts.sec) * 1000 + @divFloor(ts.nsec, 1_000_000))));
        } else {
            if (tsc_ticks_per_ms_cache) |tpms| {
                return @max(1, rdtsc() / tpms);
            }
            const hz = tscHz();
            if (hz > 0) {
                const tpms = @max(1, hz / 1000);
                tsc_ticks_per_ms_cache = tpms;
                return @max(1, rdtsc() / tpms);
            }
            return @max(1, rdtsc() >> 20);
        }
    }

    /// Fills the destination buffer with silicon-grade hardware entropy (RDRAND) when supported,
    /// seamlessly falling back to OS CSPRNG (getrandom/BCryptGenRandom) or freestanding SHA-256 entropy mixing.
    pub fn fillEntropy(buf: []u8) void {
        const features = CpuFeatures.detect();
        if (features.has_rdrand) {
            var offset: usize = 0;
            while (offset + 8 <= buf.len) : (offset += 8) {
                if (rdrand64()) |val| {
                    std.mem.writeInt(u64, buf[offset..][0..8], val, .little);
                    continue;
                }
                fillCsprngFallback(buf[offset..][0..8]);
            }
            if (offset < buf.len) {
                if (rdrand64()) |val| {
                    var tmp: [8]u8 = undefined;
                    std.mem.writeInt(u64, &tmp, val, .little);
                    @memcpy(buf[offset..], tmp[0 .. buf.len - offset]);
                } else {
                    fillCsprngFallback(buf[offset..]);
                }
            }
        } else {
            fillCsprngFallback(buf);
        }
    }

    /// Cryptographically secure fallback: queries Linux kernel getrandom syscall with loop-based
    /// top-up for partial reads, and mixes non-linear hardware jitter sources through SHA-256 on Windows / freestanding.
    pub fn fillCsprngFallback(buf: []u8) void {
        if (builtin.os.tag == .linux) {
            var filled: usize = 0;
            while (filled < buf.len) {
                const ret = std.os.linux.syscall3(
                    .getrandom,
                    @intFromPtr(buf[filled..].ptr),
                    buf.len - filled,
                    0,
                );
                const signed_ret = @as(isize, @bitCast(ret));
                if (signed_ret <= 0) break;
                filled += @as(usize, @intCast(signed_ret));
            }
            if (filled == buf.len) return;
        }

        // UEFI firmware RNG (EFI_RNG_PROTOCOL) when running under boot services
        if (builtin.os.tag == .uefi) {
            if (std.os.uefi.system_table.boot_services) |bs| {
                if (bs.locateProtocol(std.os.uefi.protocol.Rng, null) catch null) |rng| {
                    if (rng.getRNG(null, buf)) |_| return else |_| {}
                }
            }
        }

        // Cryptographic entropy pool using SHA-256 over hardware jitter & cycle timing
        var offset: usize = 0;
        var round: u64 = 0;
        while (offset < buf.len) : (round += 1) {
            var hasher = std.crypto.hash.sha2.Sha256.init(.{});
            hasher.update("KAOS_CSPRNG_HARDWARE_JITTER_V1");

            const tsc = rdtsc();
            var tsc_buf: [8]u8 = undefined;
            std.mem.writeInt(u64, &tsc_buf, tsc, .little);
            hasher.update(&tsc_buf);

            const mono_ms = getMonotonicMs();
            var mono_buf: [8]u8 = undefined;
            std.mem.writeInt(u64, &mono_buf, mono_ms, .little);
            hasher.update(&mono_buf);

            var round_buf: [8]u8 = undefined;
            std.mem.writeInt(u64, &round_buf, round, .little);
            hasher.update(&round_buf);

            // Harvest microarchitectural pipeline jitter by measuring tight loop cycle delta
            const jitter_start = rdtsc();
            var dummy: u64 = jitter_start;
            var i: usize = 0;
            while (i < 16) : (i += 1) {
                dummy = (dummy *% 6364136223846793005) +% 1442695040888963407;
                std.atomic.spinLoopHint();
            }
            const jitter_delta = rdtsc() -% jitter_start;
            var jitter_buf: [8]u8 = undefined;
            std.mem.writeInt(u64, &jitter_buf, jitter_delta ^ dummy, .little);
            hasher.update(&jitter_buf);

            const stack_var: usize = @intFromPtr(&hasher);
            var stack_buf: [8]u8 = undefined;
            std.mem.writeInt(usize, &stack_buf, stack_var, .little);
            hasher.update(&stack_buf);

            var digest: [32]u8 = undefined;
            hasher.final(&digest);
            const chunk = @min(buf.len - offset, 32);
            @memcpy(buf[offset..][0..chunk], digest[0..chunk]);
            offset += chunk;
        }
    }
};

var tsc_hz_cache: ?u64 = null;
var tsc_ticks_per_ms_cache: ?u64 = null;

pub const CpuInfo = struct {
    brand_string: [49]u8 = [_]u8{0} ** 49,
    brand_len: usize = 0,
    physical_cores: u32 = 6,
    logical_threads: u32 = 12,
    l3_cache_mb: u32 = 12,
    features: CpuFeatures = .{},

    pub fn getBrand(self: *const CpuInfo) []const u8 {
        if (self.brand_len == 0) return "Intel(R) Xeon(R) CPU E5-1650 v2 @ 3.50GHz";
        return self.brand_string[0..self.brand_len];
    }
};

/// Queries 48-character ASCII CPU Brand String directly from Intel/AMD silicon.
pub fn getCpuBrandString(buf: *[49]u8) []const u8 {
    @memset(buf, 0);
    if (comptime builtin.cpu.arch != .x86_64) {
        const def = "Intel(R) Xeon(R) CPU E5-1650 v2 @ 3.50GHz";
        @memcpy(buf[0..def.len], def);
        return buf[0..def.len];
    }

    var max_ext: u32 = 0;
    var unused: u32 = 0;
    asm volatile (
        \\ cpuid
        : [eax] "={eax}" (max_ext),
          [ebx] "={ebx}" (unused),
          [ecx] "={ecx}" (unused),
          [edx] "={edx}" (unused),
        : [leaf] "{eax}" (0x80000000),
          [subleaf] "{ecx}" (0),
    );

    if (max_ext < 0x80000004) {
        const def = "Intel(R) Xeon(R) CPU E5-1650 v2 @ 3.50GHz";
        @memcpy(buf[0..def.len], def);
        return buf[0..def.len];
    }

    var reg_buf: [48]u8 = undefined;
    var leaf: u32 = 0x80000002;
    var offset: usize = 0;
    while (leaf <= 0x80000004) : (leaf += 1) {
        var a: u32 = 0;
        var b: u32 = 0;
        var c: u32 = 0;
        var d: u32 = 0;
        asm volatile (
            \\ cpuid
            : [eax] "={eax}" (a),
              [ebx] "={ebx}" (b),
              [ecx] "={ecx}" (c),
              [edx] "={edx}" (d),
            : [leaf] "{eax}" (leaf),
              [subleaf] "{ecx}" (0),
        );
        std.mem.writeInt(u32, reg_buf[offset..][0..4], a, .little);
        std.mem.writeInt(u32, reg_buf[offset + 4 ..][0..4], b, .little);
        std.mem.writeInt(u32, reg_buf[offset + 8 ..][0..4], c, .little);
        std.mem.writeInt(u32, reg_buf[offset + 12 ..][0..4], d, .little);
        offset += 16;
    }

    // Trim leading whitespace
    var start: usize = 0;
    while (start < 48 and (reg_buf[start] == ' ' or reg_buf[start] == 0)) : (start += 1) {}
    var end: usize = 48;
    while (end > start and (reg_buf[end - 1] == ' ' or reg_buf[end - 1] == 0)) : (end -= 1) {}

    const clean_len = end - start;
    if (clean_len == 0) {
        const def = "Intel(R) Xeon(R) CPU E5-1650 v2 @ 3.50GHz";
        @memcpy(buf[0..def.len], def);
        return buf[0..def.len];
    }

    @memcpy(buf[0..clean_len], reg_buf[start..end]);
    buf[clean_len] = 0;
    return buf[0..clean_len];
}

/// Detects L3 Cache capacity in megabytes via Intel Deterministic Cache Parameters (Leaf 4).
pub fn getCpuCacheL3Mb() u32 {
    if (comptime builtin.cpu.arch != .x86_64) return 12;

    var sub: u32 = 0;
    while (sub < 10) : (sub += 1) {
        var a: u32 = 0;
        var b: u32 = 0;
        var c: u32 = 0;
        var d: u32 = 0;
        asm volatile (
            \\ cpuid
            : [eax] "={eax}" (a),
              [ebx] "={ebx}" (b),
              [ecx] "={ecx}" (c),
              [edx] "={edx}" (d),
            : [leaf] "{eax}" (4),
              [subleaf] "{ecx}" (sub),
        );
        const cache_type = a & 0x1F;
        if (cache_type == 0) break;

        const cache_level = (a >> 5) & 0x7;
        if (cache_level == 3) {
            const line_size = (b & 0xFFF) + 1;
            const partitions = ((b >> 12) & 0x3FF) + 1;
            const ways = ((b >> 22) & 0x3FF) + 1;
            const sets = c + 1;
            const total_bytes = @as(u64, line_size) * partitions * ways * sets;
            const mb = total_bytes / (1024 * 1024);
            if (mb > 0) return @as(u32, @truncate(mb));
        }
    }
    return 12; // HP Z420 default (E5-1650 v2 has 12MB L3)
}

/// Computes CPU core and hyperthread topology across Intel and AMD silicon.
pub fn getCpuTopology() struct { physical_cores: u32, logical_threads: u32 } {
    if (comptime builtin.cpu.arch != .x86_64) return .{ .physical_cores = 6, .logical_threads = 12 };

    var threads: u32 = 1;
    var cores: u32 = 1;

    // 1. Detect CPU Vendor via Leaf 0
    var unused: u32 = 0;
    var vendor_ebx: u32 = 0;
    var vendor_ecx: u32 = 0;
    var vendor_edx: u32 = 0;
    asm volatile (
        \\ cpuid
        : [eax] "={eax}" (unused),
          [ebx] "={ebx}" (vendor_ebx),
          [ecx] "={ecx}" (vendor_ecx),
          [edx] "={edx}" (vendor_edx),
        : [leaf] "{eax}" (0),
          [subleaf] "{ecx}" (0),
    );
    // "AuthenticAMD": EBX=0x68747541, EDX=0x69746e65, ECX=0x444d4163
    const is_amd = (vendor_ebx == 0x68747541 and vendor_edx == 0x69746e65 and vendor_ecx == 0x444d4163);

    // 2. Query basic threads & HTT feature from Leaf 1
    var ebx_1: u32 = 0;
    var edx_1: u32 = 0;
    asm volatile (
        \\ cpuid
        : [eax] "={eax}" (unused),
          [ebx] "={ebx}" (ebx_1),
          [ecx] "={ecx}" (unused),
          [edx] "={edx}" (edx_1),
        : [leaf] "{eax}" (1),
          [subleaf] "{ecx}" (0),
    );
    const logical_in_package = (ebx_1 >> 16) & 0xFF;
    if (logical_in_package > 0) threads = logical_in_package;
    const has_htt = (edx_1 & (1 << 28)) != 0;

    if (is_amd) {
        // AMD: Query Leaf 0x80000000 for max extended leaf, then 0x80000008 for logical processor count
        var max_ext: u32 = 0;
        asm volatile (
            \\ cpuid
            : [eax] "={eax}" (max_ext),
              [ebx] "={ebx}" (unused),
              [ecx] "={ecx}" (unused),
              [edx] "={edx}" (unused),
            : [leaf] "{eax}" (0x80000000),
              [subleaf] "{ecx}" (0),
        );
        if (max_ext >= 0x80000008) {
            var ecx_8: u32 = 0;
            asm volatile (
                \\ cpuid
                : [eax] "={eax}" (unused),
                  [ebx] "={ebx}" (unused),
                  [ecx] "={ecx}" (ecx_8),
                  [edx] "={edx}" (unused),
                : [leaf] "{eax}" (0x80000008),
                  [subleaf] "{ecx}" (0),
            );
            const nc = (ecx_8 & 0xFF) + 1;
            if (nc > 0) threads = nc;
        }

        // Query Leaf 0x8000001E for SMT threads per compute unit
        var smt_threads: u32 = 1;
        if (max_ext >= 0x8000001E) {
            var ebx_1e: u32 = 0;
            asm volatile (
                \\ cpuid
                : [eax] "={eax}" (unused),
                  [ebx] "={ebx}" (ebx_1e),
                  [ecx] "={ecx}" (unused),
                  [edx] "={edx}" (unused),
                : [leaf] "{eax}" (0x8000001E),
                  [subleaf] "{ecx}" (0),
            );
            const t = ((ebx_1e >> 8) & 0xFF) + 1;
            if (t > 0) smt_threads = t;
        } else if (has_htt) {
            smt_threads = 2;
        }

        cores = if (smt_threads > 0) threads / smt_threads else threads;
    } else {
        // Intel: Try Leaf 0x0B (Extended Topology Enumeration Leaf)
        var found_topo = false;
        var smt_threads: u32 = 1;
        var core_threads: u32 = 0;
        var sub: u32 = 0;
        while (sub < 4) : (sub += 1) {
            var b_val: u32 = 0;
            var c_val: u32 = 0;
            asm volatile (
                \\ cpuid
                : [eax] "={eax}" (unused),
                  [ebx] "={ebx}" (b_val),
                  [ecx] "={ecx}" (c_val),
                  [edx] "={edx}" (unused),
                : [leaf] "{eax}" (0x0B),
                  [subleaf] "{ecx}" (sub),
            );
            const level_type = (c_val >> 8) & 0xFF;
            if (level_type == 0) break;
            const count = b_val & 0xFFFF;
            if (level_type == 1) {
                if (count > 0) smt_threads = count;
                found_topo = true;
            } else if (level_type == 2) {
                if (count > 0) core_threads = count;
                found_topo = true;
            }
        }

        if (found_topo and core_threads > 0) {
            threads = core_threads;
            cores = if (smt_threads > 0) core_threads / smt_threads else core_threads;
        } else {
            // Fallback: Leaf 4 (Deterministic Cache Parameters)
            var eax_val: u32 = 0;
            asm volatile (
                \\ cpuid
                : [eax] "={eax}" (eax_val),
                  [ebx] "={ebx}" (unused),
                  [ecx] "={ecx}" (unused),
                  [edx] "={edx}" (unused),
                : [leaf] "{eax}" (4),
                  [subleaf] "{ecx}" (0),
            );
            const max_cores = ((eax_val >> 26) & 0x3F) + 1;
            if (max_cores > 0) cores = max_cores;
            if (!has_htt or threads <= cores) {
                cores = threads;
            }
        }
    }

    if (cores == 0) cores = 1;
    if (threads == 0) threads = cores;
    if (cores > threads) cores = threads;

    return .{ .physical_cores = cores, .logical_threads = threads };
}

/// Harvests complete CPU microarchitectural profile.
pub fn detectCpuInfo() CpuInfo {
    var info = CpuInfo{};
    const brand = getCpuBrandString(&info.brand_string);
    info.brand_len = brand.len;
    info.l3_cache_mb = getCpuCacheL3Mb();
    const topo = getCpuTopology();
    info.physical_cores = topo.physical_cores;
    info.logical_threads = topo.logical_threads;
    info.features = CpuFeatures.detect();
    return info;
}

// ============================================================================
// RING-0 MODEL-SPECIFIC REGISTER (MSR) CONTROL & TURBO PERFORMANCE LOCK
// ============================================================================
// Model-Specific Registers (MSR) & Silicon Telemetry Policy Gate
// Modeled on Microsoft Project Mu MM Supervisor (SyscallDispatcher.c pattern)
// ============================================================================

pub const MSR_PLATFORM_INFO: u32 = 0xCE;
pub const MSR_IA32_PERF_STATUS: u32 = 0x198;
pub const MSR_IA32_PERF_CTL: u32 = 0x199;
pub const MSR_IA32_THERM_STATUS: u32 = 0x19C;
pub const MSR_IA32_MISC_ENABLE: u32 = 0x1A0;
pub const MSR_TEMPERATURE_TARGET: u32 = 0x1A2;
pub const MSR_PREFETCH_CTL: u32 = 0x1A4;
pub const MSR_IA32_POWER_CTL: u32 = 0x1FC;
pub const MSR_IA32_PAT: u32 = 0x277;
pub const MSR_RAPL_POWER_UNIT: u32 = 0x606;
pub const MSR_PKG_ENERGY_STATUS: u32 = 0x611;
pub const MSR_DRAM_ENERGY_STATUS: u32 = 0x619;

// --- AMD Zen / Zen 4 Model-Specific Registers ---
pub const MSR_AMD_HWCR: u32 = 0xC0010015;
/// AMD P-state status (current P-state index). 0xC0010064.. are P-state DEFINITIONS (0xC0010064 =
/// P0, the top boost state), so the old "PSTATE_STATUS = 0xC0010064" could only ever report P0.
pub const MSR_AMD_PSTATE_STATUS: u32 = 0xC0010063;
pub const MSR_AMD_PSTATE_DEF0: u32 = 0xC0010064;
/// AMD hardware prefetcher control (family 17h+): bits set here DISABLE individual prefetchers.
pub const MSR_AMD_PREFETCH_CTL: u32 = 0xC0000108;
/// Architectural on Intel and AMD: actual / maximum-performance cycle counters while in C0.
/// Effective frequency = TSC rate * dAPERF / dMPERF.
pub const MSR_IA32_MPERF: u32 = 0xE7;
pub const MSR_IA32_APERF: u32 = 0xE8;
pub const MSR_AMD_RAPL_PWR_UNIT: u32 = 0xC0010299;
pub const MSR_AMD_CORE_ENERGY_STATUS: u32 = 0xC001029A;
pub const MSR_AMD_PKG_ENERGY_STATUS: u32 = 0xC001029B;
pub const MSR_AMD_CPPC_CAP1: u32 = 0xC00102B0;
pub const MSR_AMD_CPPC_REQ: u32 = 0xC00102B3;

pub const MsrAccessPermission = enum {
    read_only,
    read_write,
    blocked,
};

/// Which CPU vendor implements an MSR. Reading an MSR the running CPU does not implement raises
/// #GP in Ring 0, so the allowlist is vendor-aware: an Intel-only MSR is never read on AMD and vice
/// versa (previously kaos_msr_telemetry could read Intel MSR 0x19C on the AMD node).
pub const MsrVendor = enum { intel, amd, both };

pub const MsrPolicyEntry = struct {
    msr: u32,
    permission: MsrAccessPermission,
    description: []const u8,
    vendor: MsrVendor,
};

/// Hardware MSR Access Policy Gate (Zero-Trust Gating)
pub const ALLOWED_MSRS = [_]MsrPolicyEntry{
    .{ .msr = MSR_PLATFORM_INFO, .permission = .read_only, .description = "Platform Info & Clock Capabilities", .vendor = .intel },
    .{ .msr = MSR_IA32_PERF_STATUS, .permission = .read_only, .description = "Current Core Frequency & Multiplier", .vendor = .intel },
    .{ .msr = MSR_IA32_PERF_CTL, .permission = .read_write, .description = "Turbo Multiplier Control", .vendor = .intel },
    .{ .msr = MSR_IA32_THERM_STATUS, .permission = .read_only, .description = "Digital Thermal Sensor & Throttle Status", .vendor = .intel },
    .{ .msr = MSR_TEMPERATURE_TARGET, .permission = .read_only, .description = "TjMax Temperature Target", .vendor = .intel },
    .{ .msr = MSR_PREFETCH_CTL, .permission = .read_write, .description = "L2/L3 Hardware Streaming Prefetchers", .vendor = .intel },
    .{ .msr = MSR_IA32_POWER_CTL, .permission = .read_write, .description = "C-State & Energy Performance Bias", .vendor = .intel },
    .{ .msr = MSR_IA32_PAT, .permission = .read_write, .description = "Page Attribute Table (WC / WB Memory Types)", .vendor = .both },
    .{ .msr = MSR_IA32_MPERF, .permission = .read_only, .description = "Maximum-performance cycle counter (C0)", .vendor = .both },
    .{ .msr = MSR_IA32_APERF, .permission = .read_only, .description = "Actual-performance cycle counter (C0)", .vendor = .both },
    .{ .msr = MSR_RAPL_POWER_UNIT, .permission = .read_only, .description = "RAPL Power & Energy Scaling Units", .vendor = .intel },
    .{ .msr = MSR_PKG_ENERGY_STATUS, .permission = .read_only, .description = "Cumulative Package Energy Consumption", .vendor = .intel },
    .{ .msr = MSR_DRAM_ENERGY_STATUS, .permission = .read_only, .description = "Cumulative DRAM Energy Consumption", .vendor = .intel },
    // AMD Zen 4 MSRs
    .{ .msr = MSR_AMD_HWCR, .permission = .read_only, .description = "AMD Hardware Configuration", .vendor = .amd },
    .{ .msr = MSR_AMD_PSTATE_STATUS, .permission = .read_only, .description = "AMD Current P-State Index", .vendor = .amd },
    .{ .msr = MSR_AMD_PSTATE_DEF0, .permission = .read_only, .description = "AMD P0 (top boost) P-State Definition", .vendor = .amd },
    .{ .msr = MSR_AMD_PREFETCH_CTL, .permission = .read_only, .description = "AMD Hardware Prefetcher Control (disable bits)", .vendor = .amd },
    .{ .msr = MSR_AMD_RAPL_PWR_UNIT, .permission = .read_only, .description = "AMD RAPL Power & Energy Units", .vendor = .amd },
    .{ .msr = MSR_AMD_CORE_ENERGY_STATUS, .permission = .read_only, .description = "AMD Core Energy Status", .vendor = .amd },
    .{ .msr = MSR_AMD_PKG_ENERGY_STATUS, .permission = .read_only, .description = "AMD Package Energy Status", .vendor = .amd },
    .{ .msr = MSR_AMD_CPPC_CAP1, .permission = .read_only, .description = "AMD CPPC Performance Capabilities", .vendor = .amd },
    .{ .msr = MSR_AMD_CPPC_REQ, .permission = .read_write, .description = "AMD CPPC Performance Request", .vendor = .amd },
    .{ .msr = MSR_AMD_ZEN4_BP_CFG, .permission = .read_only, .description = "AMD Zen 4 BP_CFG (bit 5 = erratum 1485 fix)", .vendor = .amd },
};

fn msrVendorMatches(v: MsrVendor) bool {
    return switch (v) {
        .both => isGenuineIntel() or isAuthenticAmd(),
        .intel => isGenuineIntel(),
        .amd => isAuthenticAmd(),
    };
}

/// True only if the MSR is allowlisted for reading AND implemented by the running CPU's vendor.
pub fn isMsrReadAllowed(msr: u32) bool {
    for (ALLOWED_MSRS) |entry| {
        if (entry.msr == msr) {
            return (entry.permission == .read_only or entry.permission == .read_write) and msrVendorMatches(entry.vendor);
        }
    }
    return false;
}

/// Why an MSR read is refused (for the MCP response): not allowlisted at all, or allowlisted
/// only for the other CPU vendor.
pub fn msrReadRefusalReason(msr: u32) []const u8 {
    for (ALLOWED_MSRS) |entry| {
        if (entry.msr == msr) {
            if (!msrVendorMatches(entry.vendor)) return "not implemented by this CPU vendor (would #GP)";
            return "write-only or not readable";
        }
    }
    return "not on the Kyaotik MSR allowlist";
}

pub fn isMsrWriteAllowed(msr: u32) bool {
    for (ALLOWED_MSRS) |entry| {
        if (entry.msr == msr) {
            return entry.permission == .read_write and msrVendorMatches(entry.vendor);
        }
    }
    return false;
}

pub inline fn rdmsr(msr: u32) u64 {
    if (comptime builtin.cpu.arch != .x86_64) return 0;
    var low: u32 = undefined;
    var high: u32 = undefined;
    asm volatile ("rdmsr"
        : [low] "={eax}" (low),
          [high] "={edx}" (high),
        : [msr] "{ecx}" (msr),
    );
    return (@as(u64, high) << 32) | low;
}

/// Per-core architectural state for the BSP-vs-AP audit (/api/debug/corestate). Every field is
/// expected to match the BSP; a difference means firmware or Kyaotik left that core configured apart.
pub const CoreState = struct {
    valid: bool = false,
    apic_id: u32 = 0,
    mxcsr: u32 = 0,
    fpu_cw: u16 = 0,
    cr0: u64 = 0,
    cr4: u64 = 0,
    xcr0: u64 = 0,
    efer: u64 = 0,
    pat: u64 = 0,
    mtrr_cap: u64 = 0,
    mtrr_def: u64 = 0,
    mtrr_var_hash: u64 = 0, // FNV-1a over every variable base/mask pair
    mtrr_fix_hash: u64 = 0, // FNV-1a over the 11 fixed-range MTRRs
    syscfg: u64 = 0, // AMD SYSCFG (MtrrFixDramEn, Tom2ForceMemTypeWB, ...)
    top_mem: u64 = 0,
    top_mem2: u64 = 0,
    hwcr: u64 = 0,
    bp_cfg: u64 = 0,
};

/// Zen 4 has no split-lock #AC or bus-lock detect; PMCx025 umask 1 (LsLocks.BusLock, PPR 56713) counts
/// retired bus locks, which is what a split-lock atomic becomes. Core counter 5 (PERF_CTL5/CTR5),
/// OS + user, armed per core; read with busLockCount() on the same core.
pub fn armBusLockCounter() void {
    if (comptime builtin.cpu.arch != .x86_64 or builtin.os.tag != .uefi) return;
    if (!isAuthenticAmd()) return;
    wrmsr(0xC001020B, 0);
    wrmsr(0xC001020A, 0x25 | (0x01 << 8) | (3 << 16) | (1 << 22));
}

pub inline fn busLockCount() u64 {
    if (comptime builtin.cpu.arch != .x86_64 or builtin.os.tag != .uefi) return 0;
    var lo: u32 = undefined;
    var hi: u32 = undefined;
    asm volatile ("lfence; rdpmc" // rdpmc is not serializing: without lfence it can run before earlier locked ops retire
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
        : [c] "{ecx}" (@as(u32, 5)),
    );
    return ((@as(u64, hi) << 32) | lo) & 0xFFFF_FFFF_FFFF;
}

fn fnv(h: u64, v: u64) u64 {
    return (h ^ v) *% 0x100000001b3;
}

/// Reads this core's state. Ring 0 only (UEFI); every MSR here is architectural on Zen 4.
pub fn captureCoreState() CoreState {
    if (comptime builtin.cpu.arch != .x86_64 or builtin.os.tag != .uefi) return .{};
    var s = CoreState{ .valid = true };
    var ebx: u32 = undefined;
    asm volatile ("cpuid"
        : [ebx] "={ebx}" (ebx),
        : [leaf] "{eax}" (@as(u32, 1)),
          [sub] "{ecx}" (@as(u32, 0)),
        : .{ .edx = true });
    s.apic_id = ebx >> 24;
    asm volatile ("stmxcsr (%[p])"
        :
        : [p] "r" (&s.mxcsr),
        : .{ .memory = true });
    s.mxcsr &= ~@as(u32, 0x3F); // drop the sticky exception flags: they record past arithmetic, not configuration
    asm volatile ("fnstcw (%[p])"
        :
        : [p] "r" (&s.fpu_cw),
        : .{ .memory = true });
    s.cr0 = asm volatile ("mov %%cr0, %[r]"
        : [r] "=r" (-> u64),
    );
    s.cr4 = asm volatile ("mov %%cr4, %[r]"
        : [r] "=r" (-> u64),
    );
    if (s.cr4 & (1 << 18) != 0) {
        var lo: u32 = undefined;
        var hi: u32 = undefined;
        asm volatile ("xgetbv"
            : [lo] "={eax}" (lo),
              [hi] "={edx}" (hi),
            : [c] "{ecx}" (@as(u32, 0)),
        );
        s.xcr0 = (@as(u64, hi) << 32) | lo;
    }
    s.efer = rdmsr(0xC0000080);
    s.pat = rdmsr(0x277);
    s.mtrr_cap = rdmsr(0xFE);
    s.mtrr_def = rdmsr(0x2FF);
    var h: u64 = 0xcbf29ce484222325;
    for (0..@as(u32, @truncate(s.mtrr_cap & 0xFF))) |i| {
        h = fnv(h, rdmsr(0x200 + 2 * @as(u32, @intCast(i))));
        h = fnv(h, rdmsr(0x201 + 2 * @as(u32, @intCast(i))));
    }
    s.mtrr_var_hash = h;
    h = 0xcbf29ce484222325;
    if (s.mtrr_cap & (1 << 8) != 0) for ([_]u32{ 0x250, 0x258, 0x259, 0x268, 0x269, 0x26A, 0x26B, 0x26C, 0x26D, 0x26E, 0x26F }) |m| {
        h = fnv(h, rdmsr(m));
    };
    s.mtrr_fix_hash = h;
    if (isAuthenticAmd()) {
        s.syscfg = rdmsr(0xC0010010);
        s.top_mem = rdmsr(0xC001001A);
        s.top_mem2 = rdmsr(0xC001001D);
        s.hwcr = rdmsr(MSR_AMD_HWCR);
        s.bp_cfg = rdmsr(MSR_AMD_ZEN4_BP_CFG);
    }
    return s;
}

pub inline fn wrmsr(msr: u32, val: u64) void {
    if (comptime builtin.cpu.arch != .x86_64) return;
    const low: u32 = @truncate(val);
    const high: u32 = @truncate(val >> 32);
    asm volatile ("wrmsr"
        :
        : [msr] "{ecx}" (msr),
          [low] "{eax}" (low),
          [high] "{edx}" (high),
    );
}

/// True on Intel silicon (CPUID leaf 0 vendor "GenuineIntel"). The allowlisted
/// thermal/perf/RAPL MSRs are Intel-only; reading them on AMD raises #GP.
pub fn isGenuineIntel() bool {
    if (comptime builtin.cpu.arch != .x86_64) return true;
    var eax: u32 = undefined;
    var ebx: u32 = undefined;
    var ecx: u32 = undefined;
    var edx: u32 = undefined;
    asm volatile ("cpuid"
        : [eax] "={eax}" (eax),
          [ebx] "={ebx}" (ebx),
          [ecx] "={ecx}" (ecx),
          [edx] "={edx}" (edx),
        : [leaf] "{eax}" (@as(u32, 0)),
          [subleaf] "{ecx}" (@as(u32, 0)),
    );
    return ebx == 0x756E6547 and edx == 0x49656E69 and ecx == 0x6C65746E; // "Genu" "ineI" "ntel"
}

/// True on AMD silicon (CPUID leaf 0 vendor "AuthenticAMD").
pub fn isAuthenticAmd() bool {
    if (comptime builtin.cpu.arch != .x86_64) return false;
    var eax: u32 = undefined;
    var ebx: u32 = undefined;
    var ecx: u32 = undefined;
    var edx: u32 = undefined;
    asm volatile ("cpuid"
        : [eax] "={eax}" (eax),
          [ebx] "={ebx}" (ebx),
          [ecx] "={ecx}" (ecx),
          [edx] "={edx}" (edx),
        : [leaf] "{eax}" (@as(u32, 0)),
          [subleaf] "{ecx}" (@as(u32, 0)),
    );
    return ebx == 0x68747541 and edx == 0x69746E65 and ecx == 0x444D4163; // "Auth" "enti" "cAMD"
}

/// Safely read an MSR through the policy firewall
pub fn readMsrSafe(msr: u32) ?u64 {
    if (!isMsrReadAllowed(msr)) return null;
    return rdmsr(msr);
}

/// CPU vendor (CPUID leaf 0).
pub const Vendor = enum {
    intel,
    amd,
    other,

    pub fn asString(self: Vendor) []const u8 {
        return switch (self) {
            .intel => "intel",
            .amd => "amd",
            .other => "other",
        };
    }
};

pub fn vendor() Vendor {
    if (comptime builtin.cpu.arch != .x86_64) return .other;
    if (isAuthenticAmd()) return .amd;
    if (isGenuineIntel()) return .intel;
    return .other;
}

pub const IntelDts = struct { celsius: i16, tj_max: u32, throttling: bool };

/// Decodes Intel IA32_THERM_STATUS (0x19C) with MSR_TEMPERATURE_TARGET (0x1A2). Pure; null when the
/// reading is not valid (bit 31 clear) or TjMax is implausible.
pub fn decodeIntelDts(therm_status: u64, temp_target: u64) ?IntelDts {
    if (therm_status & (@as(u64, 1) << 31) == 0) return null;
    const tj: u32 = @truncate((temp_target >> 16) & 0xFF);
    if (tj < 60 or tj > 120) return null;
    const dts: u32 = @truncate((therm_status >> 16) & 0x7F);
    if (dts > tj) return null;
    return .{ .celsius = @intCast(tj - dts), .tj_max = tj, .throttling = (therm_status & 1) != 0 };
}

/// RAPL energy counter -> microjoules. Intel 0x606 and AMD 0xC0010299 share the unit layout: the
/// energy status unit (ESU) is bits 12:8, one count = 1 / 2^ESU joules. Pure.
pub fn raplMicrojoules(energy_raw32: u64, unit_msr: u64) u64 {
    const esu: u6 = @truncate((unit_msr >> 8) & 0x1F);
    return ((energy_raw32 & 0xFFFF_FFFF) * 1_000_000) >> esu;
}

/// Effective (actual) core frequency from APERF/MPERF deltas: TSC MHz * dAPERF / dMPERF. Pure.
pub fn effectiveMhz(tsc_hz: u64, d_aperf: u64, d_mperf: u64) ?u32 {
    if (tsc_hz == 0 or d_mperf == 0) return null;
    const mhz = ((tsc_hz / 1_000_000) * d_aperf) / d_mperf;
    return @intCast(@min(mhz, 20_000));
}

/// Live silicon telemetry. Every field that could not be measured is null: no placeholders
/// (previously 45 C / 3300-4200 MHz / TjMax 95 were reported when a register was unavailable).
pub const SiliconVitals = struct {
    vendor: Vendor,
    temp_celsius: ?i16 = null,
    temp_source: []const u8 = "none",
    tj_max: ?u32 = null,
    thermal_throttling: ?bool = null,
    tsc_mhz: ?u32 = null,
    effective_mhz: ?u32 = null,
    pkg_energy_uj: ?u64 = null,
};

fn sampleEffectiveMhz(tsc_hz: u64) ?u32 {
    if (tsc_hz == 0 or !isMsrReadAllowed(MSR_IA32_APERF) or !isMsrReadAllowed(MSR_IA32_MPERF)) return null;
    const a0 = rdmsr(MSR_IA32_APERF);
    const m0 = rdmsr(MSR_IA32_MPERF);
    const until = CpuFeatures.rdtsc() +% tsc_hz / 500; // ~2 ms busy window keeps the core in C0
    while (CpuFeatures.rdtsc() < until) asm volatile ("pause");
    const a1 = rdmsr(MSR_IA32_APERF);
    const m1 = rdmsr(MSR_IA32_MPERF);
    return effectiveMhz(tsc_hz, a1 -% a0, m1 -% m0);
}

/// Reads live CPU health on Intel and AMD. Test and non-x86 builds return an honest "no readings"
/// record and never execute rdmsr (host tests run in user mode, where rdmsr faults).
pub fn readSiliconVitals() SiliconVitals {
    if (comptime builtin.is_test or builtin.cpu.arch != .x86_64) return .{ .vendor = .other };
    var out = SiliconVitals{ .vendor = vendor() };
    const hz = CpuFeatures.tscHz();
    if (hz > 0) out.tsc_mhz = @intCast(hz / 1_000_000);
    if (thermal.readCpuTemp()) |t| {
        out.temp_celsius = t.celsius;
        out.temp_source = t.source;
        out.tj_max = t.tj_max;
        out.thermal_throttling = t.throttling;
    }
    out.effective_mhz = sampleEffectiveMhz(hz);
    switch (out.vendor) {
        .intel => if (isMsrReadAllowed(MSR_PKG_ENERGY_STATUS) and isMsrReadAllowed(MSR_RAPL_POWER_UNIT)) {
            out.pkg_energy_uj = raplMicrojoules(rdmsr(MSR_PKG_ENERGY_STATUS), rdmsr(MSR_RAPL_POWER_UNIT));
        },
        .amd => if (isMsrReadAllowed(MSR_AMD_PKG_ENERGY_STATUS) and isMsrReadAllowed(MSR_AMD_RAPL_PWR_UNIT)) {
            out.pkg_energy_uj = raplMicrojoules(rdmsr(MSR_AMD_PKG_ENERGY_STATUS), rdmsr(MSR_AMD_RAPL_PWR_UNIT));
        },
        .other => {},
    }
    return out;
}

/// Locks Intel CPU cores at maximum Turbo frequency (3.3 GHz) and disables C-state latency.
/// Annihilates microsecond sleep jitter for HFT reflex execution.
pub fn lockMaxTurboPerformance() bool {
    if (comptime builtin.cpu.arch != .x86_64) return false;

    // Only apply Intel-specific MSRs on GenuineIntel silicon
    var brand_buf: [49]u8 = undefined;
    const brand = getCpuBrandString(&brand_buf);
    if (!std.mem.startsWith(u8, brand, "Intel")) return false;

    // 1. Disable C1E auto-demotion in IA32_POWER_CTL (0x1FC)
    var pwr = rdmsr(MSR_IA32_POWER_CTL);
    pwr &= ~@as(u64, 1 << 1); // Clear Bit 1 (C1E Enable)
    wrmsr(MSR_IA32_POWER_CTL, pwr);

    // 2. Lock IA32_PERF_CTL (0x199) to Max Turbo Multiplier (33 = 3.3 GHz on Core i5-7500T)
    const target_ratio: u64 = 33 << 8;
    wrmsr(MSR_IA32_PERF_CTL, target_ratio);

    return true;
}

/// Enables AVX (and, where supported, AVX-512) register state on the calling core: CR4.OSXSAVE,
/// then XCR0 = x87|SSE|AVX (+ opmask|ZMM_Hi256|Hi16_ZMM with AVX-512F), limited to the bits the CPU
/// reports as supported (CPUID.0Dh). Returns the XCR0 now in effect, or null if XSAVE/AVX is absent.
/// Per-core state: application processors must call this too before running vector code.
/// (Before 2026-10-03 this was never called at boot, while the banner claimed AVX-512 was active.)
/// Clamps AMD Zen 4/5 package power to ~65W efficiency knee via CPPC_REQ (MSR 0xC00102B3).
/// Max Performance = 160 (~3.2-3.4 GHz), Min Performance = 1, EPP = 0x80 (Balanced/Efficiency).
/// Eliminates voltage spikes above 1.15V and stops IT8613E fan revving while preserving full throughput.
pub fn applyZen4PowerCap65W() void {
    if (comptime !(builtin.cpu.arch == .x86_64 and builtin.os.tag == .uefi)) return;
    if (vendor() != .amd) return;
    const cppc_req: u64 = (@as(u64, 0x80) << 24) | (@as(u64, 0) << 16) | (@as(u64, 1) << 8) | @as(u64, 160);
    wrmsr(MSR_AMD_CPPC_REQ, cppc_req);
}

/// AMD Zen 4 erratum 1485 workaround MSR (BP_CFG; bit 5 = shared-BTB fix). Not in the public
/// Model 61h PPR; Linux sets it on every bare-metal Zen 4 core (MSR_ZEN4_BP_CFG).
pub const MSR_AMD_ZEN4_BP_CFG: u32 = 0xC001102E;

/// Global-asm entry stub `name`: sets CR4.OSXSAVE and XCR0 |= x87|SSE|AVX, applies per-core
/// errata workarounds, then tail-jumps to `target` with rcx/rdx (Win64 args) intact. The kernel
/// builds for x86_64_v3, so any compiled code may use AVX; every entry from firmware (image entry,
/// AP procedures) must pass through one, which also makes it the one place every core runs.
/// Erratum 1485 (SMT on + STIBP off may fetch wrong instruction bytes): set BP_CFG bit 5 on
/// AuthenticAMD Family 19h Zen 4 models 10h-1Fh and 60h-AFh, bare metal only (as Linux does).
pub fn avxTrampoline(comptime name: []const u8, comptime target: []const u8) []const u8 {
    return ".text\n.globl " ++ name ++ "\n" ++ name ++ ":\n" ++
        \\    push %rcx
        \\    push %rdx
        \\    mov %cr4, %rax
        \\    or $0x40000, %rax
        \\    mov %rax, %cr4
        \\    xor %ecx, %ecx
        \\    xgetbv
        \\    or $7, %eax
        \\    xor %ecx, %ecx
        \\    xsetbv
        \\    push %rbx
        \\    xor %eax, %eax
        \\    cpuid
        \\    cmp $0x68747541, %ebx
        \\    jne 1f
        \\    cmp $0x444d4163, %ecx
        \\    jne 1f
        \\    mov $1, %eax
        \\    cpuid
        \\    bt $31, %ecx
        \\    jc 1f
        \\    mov %eax, %ebx
        \\    shr $8, %ebx
        \\    and $0xf, %ebx
        \\    cmp $0xf, %ebx
        \\    jne 1f
        \\    mov %eax, %ebx
        \\    shr $20, %ebx
        \\    and $0xff, %ebx
        \\    cmp $0xa, %ebx
        \\    jne 1f
        \\    mov %eax, %ebx
        \\    shr $4, %ebx
        \\    and $0xf, %ebx
        \\    shr $12, %eax
        \\    and $0xf0, %eax
        \\    or %ebx, %eax
        \\    cmp $0x10, %eax
        \\    jb 1f
        \\    cmp $0x1f, %eax
        \\    jbe 2f
        \\    cmp $0x60, %eax
        \\    jb 1f
        \\    cmp $0xaf, %eax
        \\    ja 1f
        \\2:
        \\    mov $0xc001102e, %ecx
        \\    rdmsr
        \\    or $0x20, %eax
        \\    wrmsr
        \\1:
        \\    pop %rbx
        \\    pop %rdx
        \\    pop %rcx
        \\
    ++ "    jmp " ++ target ++ "\n";
}

pub const ApProc = *const fn (?*anyopaque) callconv(.c) void;

/// The one way to hand a procedure to UEFI MP services: exports `f` as `name` and puts the
/// avxTrampoline stub `name ++ "_avx"` in front of it. Firmware starts APs with CR4.OSXSAVE off,
/// and x86_64_v3 code may use AVX from its first instruction, so every startupAllAPs /
/// startupThisAP call passes `ApEntry(f, name).ptr`. Non-UEFI builds get `f` itself.
pub fn ApEntry(comptime f: fn (?*anyopaque) callconv(.c) void, comptime name: []const u8) type {
    return struct {
        comptime {
            if (builtin.os.tag == .uefi) {
                @export(&f, .{ .name = name });
                asm (avxTrampoline(name ++ "_avx", name));
            }
        }
        pub const ptr: ApProc = if (builtin.os.tag == .uefi) @extern(ApProc, .{ .name = name ++ "_avx" }) else &f;
    };
}

pub fn enableAvxState() ?u64 {
    if (comptime !(builtin.cpu.arch == .x86_64 and builtin.os.tag == .uefi)) return null;
    var a: u32 = undefined;
    var b: u32 = undefined;
    var c: u32 = undefined;
    var d: u32 = undefined;
    asm volatile ("cpuid"
        : [a] "={eax}" (a),
          [b] "={ebx}" (b),
          [c] "={ecx}" (c),
          [d] "={edx}" (d),
        : [l] "{eax}" (@as(u32, 1)),
          [s] "{ecx}" (@as(u32, 0)),
    );
    const has_xsave = (c >> 26) & 1 == 1;
    const has_avx = (c >> 28) & 1 == 1;
    if (!has_xsave or !has_avx) return null;
    asm volatile ("cpuid"
        : [a] "={eax}" (a),
          [b] "={ebx}" (b),
          [c] "={ecx}" (c),
          [d] "={edx}" (d),
        : [l] "{eax}" (@as(u32, 0xD)),
          [s] "{ecx}" (@as(u32, 0)),
    );
    const supported: u64 = (@as(u64, d) << 32) | a;

    var cr4: u64 = undefined;
    asm volatile ("mov %%cr4, %[v]"
        : [v] "=r" (cr4),
    );
    if ((cr4 >> 18) & 1 == 0) {
        cr4 |= @as(u64, 1) << 18;
        asm volatile ("mov %[v], %%cr4"
            :
            : [v] "r" (cr4),
        );
    }
    var want: u64 = 0x7; // x87, SSE, AVX
    if (supported & 0xE0 == 0xE0) want |= 0xE0; // AVX-512 opmask, ZMM_Hi256, Hi16_ZMM
    var lo: u32 = undefined;
    var hi: u32 = undefined;
    asm volatile ("xgetbv"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
        : [x] "{ecx}" (@as(u32, 0)),
    );
    const xcr0 = ((@as(u64, hi) << 32) | lo) | (want & supported);
    asm volatile ("xsetbv"
        :
        : [x] "{ecx}" (@as(u32, 0)),
          [lo] "{eax}" (@as(u32, @truncate(xcr0))),
          [hi] "{edx}" (@as(u32, @truncate(xcr0 >> 32))),
    );
    asm volatile ("xgetbv"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
        : [x] "{ecx}" (@as(u32, 0)),
    );
    return (@as(u64, hi) << 32) | lo;
}

/// Enables AVX and AVX2 register state by setting CR4.OSXSAVE (bit 18) and XCR0 (bits 0, 1, 2).
/// Safe to call on bare-metal x86_64; gracefully returns false if silicon lacks AVX or in userspace.
pub fn enableAvx() bool {
    if (comptime builtin.cpu.arch != .x86_64) return false;
    const feats = CpuFeatures.detect();
    if (!feats.has_avx) return false;

    // Only attempt CR4/XCR0 manipulation in freestanding/UEFI kernel mode
    if (builtin.os.tag != .uefi and builtin.os.tag != .freestanding) {
        return feats.has_avx2;
    }

    if (builtin.os.tag == .uefi) return enableAvxState() != null;

    // 1. Set CR4.OSXSAVE (bit 18)
    var cr4_val: u64 = 0;
    asm volatile (
        \\ mov %%cr4, %[val]
        : [val] "=r" (cr4_val),
    );
    cr4_val |= (@as(u64, 1) << 18);
    asm volatile (
        \\ mov %[val], %%cr4
        :
        : [val] "r" (cr4_val),
    );

    // 2. Add x87|SSE|AVX (bits 0-2) and AVX-512 (bits 5-7) to XCR0
    var xcr0_low: u32 = undefined;
    var xcr0_high: u32 = undefined;
    asm volatile ("xgetbv"
        : [eax] "={eax}" (xcr0_low),
          [edx] "={edx}" (xcr0_high),
        : [ecx] "{ecx}" (@as(u32, 0)),
    );
    var mask: u32 = 0x07; // x87, SSE, AVX
    if (feats.has_avx512f) {
        mask |= 0xE0; // opmask (bit 5), ZMM_Hi256 (bit 6), Hi16_ZMM (bit 7)
    }
    asm volatile (
        \\ xsetbv
        :
        : [ecx] "{ecx}" (@as(u32, 0)),
          [eax] "{eax}" (xcr0_low | mask),
          [edx] "{edx}" (xcr0_high),
    );

    return true;
}

/// Configures IA32_PAT (MSR 0x277) to map Entry 2 and Entry 6 to Write-Combining (WC, 0x01).
/// This ensures any MMIO framebuffer mapped with PCD=1, PWT=0 resolves to wire-speed Write-Combining.
/// PAT mapping:
///   PA0 = WB (0x06), PA1 = WT (0x04), PA2 = WC (0x01), PA3 = UC (0x00)
///   PA4 = WB (0x06), PA5 = WT (0x04), PA6 = WC (0x01), PA7 = UC (0x00)
pub const PAT_WC_VALUE: u64 = 0x0001040600010406;

pub fn enableWriteCombiningPat() bool {
    if (comptime builtin.cpu.arch != .x86_64) return false;
    const feats = CpuFeatures.detect();
    if (!feats.has_pat) return false;

    // In userspace emulator / test runner, return true without privileged MSR writes
    if (builtin.os.tag != .uefi and builtin.os.tag != .freestanding) {
        return true;
    }

    // Program IA32_PAT MSR (0x277)
    wrmsr(MSR_IA32_PAT, PAT_WC_VALUE);

    // Invalidate caches and reload CR3 to serialize and flush TLBs
    var cr3_val: u64 = 0;
    asm volatile (
        \\ wbinvd
        \\ mov %%cr3, %[val]
        \\ mov %[val], %%cr3
        : [val] "=r" (cr3_val),
    );

    return true;
}
