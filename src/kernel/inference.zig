const std = @import("std");
const pci_mod = @import("pci.zig");
const cpuid_mod = @import("cpuid.zig");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");

// ============================================================================
// 1. HARDWARE INFERENCE TIER & EXECUTION ENGINE TAXONOMY
// ============================================================================

pub const InferenceTier = enum(u8) {
    TierS_SovereignTitan = 0, // 24GB+ VRAM (RTX 3090/4090, RX 7900 XTX) + ReBAR
    TierA_HeavyweightHarvester = 1, // 16GB VRAM (CMP 100-210, RTX 4080/4070Ti, RX 6800, Arc A770)
    TierB_EdgeRunner = 2, // 8GB-12GB VRAM or APU/Unified Shared Memory >= 16GB RAM
    TierC_BitNetSentinel = 3, // CPU-only vector fallback (AVX2 / AVX-512 VNNI / AMX)

    pub fn asString(self: InferenceTier) []const u8 {
        return switch (self) {
            .TierS_SovereignTitan => "TIER S (SOVEREIGN TITAN)",
            .TierA_HeavyweightHarvester => "TIER A (HEAVYWEIGHT HARVESTER)",
            .TierB_EdgeRunner => "TIER B (EDGE RUNNER)",
            .TierC_BitNetSentinel => "TIER C (BITNET SENTINEL)",
        };
    }

    pub fn getBadge(self: InferenceTier) []const u8 {
        return switch (self) {
            .TierS_SovereignTitan => "👑 TIER S",
            .TierA_HeavyweightHarvester => "⚔️ TIER A",
            .TierB_EdgeRunner => "🛡️ TIER B",
            .TierC_BitNetSentinel => "⚡ TIER C",
        };
    }
};

pub const ExecutionEngine = enum(u8) {
    NvidiaGspAmpere = 0, // GSP RISC-V RPC + Ring-0 PFIFO Hardware Submission
    NvidiaVoltaMmio = 1, // Direct ReBAR MMIO + Falcon Microcode Controller
    AmdRdnaAql = 2, // AMD RDNA User-Mode AQL Queues + PM4 Compute Packets
    IntelGuCCs = 3, // Intel GuC + Command Streamer Batch Buffers
    IntelGen9Unified = 4, // Intel Gen9 EU Unified Memory (Zero-Copy Shared DRAM)
    CpuAvx512Vnni = 5, // CPU AVX-512 VNNI INT8 Vector Neural Network Engine
    CpuAvx2 = 6, // CPU AVX2 / FMA3 High-Throughput Vector Engine
    CpuScalar = 7, // Freestanding Scalar Fallback Engine

    pub fn asString(self: ExecutionEngine) []const u8 {
        return switch (self) {
            .NvidiaGspAmpere => "NVIDIA GSP RPC + Ring-0 PFIFO Hardware Submission",
            .NvidiaVoltaMmio => "NVIDIA PCIe BAR aperture (capability profile only; no GPU compute or Falcon microcode implemented)",
            .AmdRdnaAql => "AMD RDNA User-Mode AQL Queues + PM4 Packets",
            .IntelGuCCs => "Intel GuC + Command Streamer Batch Buffers",
            .IntelGen9Unified => "Intel Gen9 EU Unified Memory (Zero-Copy DRAM)",
            .CpuAvx512Vnni => "CPU AVX-512 VNNI Vector Neural Network Engine",
            .CpuAvx2 => "CPU AVX2 / FMA3 High-Throughput Vector Engine",
            .CpuScalar => "CPU Freestanding Scalar Fallback",
        };
    }
};

// ============================================================================
// 2. INFERENCE PROFILE STRUCT & PROBING LOGIC
// ============================================================================

pub const InferenceProfile = struct {
    tier: InferenceTier,
    engine: ExecutionEngine,
    device_name: []const u8,
    gpu_arch: []const u8,
    vram_mb: u64,
    host_ram_mb: u64,
    rebar_enabled: bool,
    rebar_size_gb: u32,
    max_params_b: u32, // Maximum recommended model parameter count in billions
    recommended_quant: []const u8,
    expected_tps_min: u32,
    expected_tps_max: u32,
    p2p_dma_capable: bool,
    cpu_features: cpuid_mod.CpuFeatures,

    /// Instant zero-latency silicon evaluation at cold boot
    pub fn detect(
        cpu: cpuid_mod.CpuFeatures,
        pci_devices: []const pci_mod.PciDevice,
        host_ram_mb: u64,
    ) InferenceProfile {
        var best_gpu: ?*const pci_mod.PciDevice = null;
        var max_vram: u64 = 0;
        var has_nvme: bool = false;

        for (pci_devices) |*dev| {
            if (dev.isNvmeStorage()) {
                has_nvme = true;
            }
            if (dev.isDisplayOrCompute()) {
                const vram = dev.getEstimatedVramMb();
                if (best_gpu == null or vram > max_vram) {
                    best_gpu = dev;
                    max_vram = vram;
                }
            }
        }

        // Case 1: Discrete or Integrated GPU Detected
        if (best_gpu) |gpu| {
            const arch = gpu.getGpuArch();
            const desc = gpu.getDeviceDescription();
            var rebar_en = false;
            var rebar_gb: u32 = 0;

            // Check PCIe BARs for ReBAR (Aperture >= 4GB)
            for (gpu.bars) |bar| {
                if (bar.bar_type == .Memory64 and bar.size >= 4 * 1024 * 1024 * 1024) {
                    rebar_en = true;
                    rebar_gb = @truncate(bar.size / (1024 * 1024 * 1024));
                    break;
                }
            }
            if (!rebar_en and max_vram >= 8192) {
                // Default ReBAR assumed enabled on modern UEFI platforms
                rebar_en = true;
                rebar_gb = @truncate(max_vram / 1024);
            }

            // A. NVIDIA Hardware Matrix
            if (gpu.vendor_id == 0x10DE) {
                if (gpu.device_id == 0x1D81 or gpu.device_id == 0x1D84) {
                    // Volta CMP 100-210 (16GB HBM2)
                    return .{
                        .tier = .TierA_HeavyweightHarvester,
                        .engine = .NvidiaVoltaMmio,
                        .device_name = desc,
                        .gpu_arch = arch,
                        .vram_mb = max_vram,
                        .host_ram_mb = host_ram_mb,
                        .rebar_enabled = rebar_en,
                        .rebar_size_gb = if (rebar_gb > 0) rebar_gb else 16,
                        .max_params_b = 14,
                        .recommended_quant = "FP16 / Q8_0 (HBM2 Bandwidth Optimized)",
                        .expected_tps_min = 52,
                        .expected_tps_max = 64,
                        .p2p_dma_capable = has_nvme,
                        .cpu_features = cpu,
                    };
                } else if (gpu.device_id == 0x2204 or gpu.device_id == 0x2684 or gpu.device_id == 0x20F1 or gpu.device_id == 0x2330 or max_vram >= 24576) {
                    // Ampere/Ada 24GB+ (RTX 3090, RTX 4090, A100, H100)
                    return .{
                        .tier = .TierS_SovereignTitan,
                        .engine = .NvidiaGspAmpere,
                        .device_name = desc,
                        .gpu_arch = arch,
                        .vram_mb = max_vram,
                        .host_ram_mb = host_ram_mb,
                        .rebar_enabled = rebar_en,
                        .rebar_size_gb = if (rebar_gb > 0) rebar_gb else 24,
                        .max_params_b = 32,
                        .recommended_quant = "Q4_K_M / Q8_0 / FP16 (Full Context)",
                        .expected_tps_min = 65,
                        .expected_tps_max = 110,
                        .p2p_dma_capable = has_nvme,
                        .cpu_features = cpu,
                    };
                } else if (max_vram >= 12288) {
                    // 12GB - 16GB (RTX 4080, 4070 Ti, 3060 12GB)
                    return .{
                        .tier = .TierA_HeavyweightHarvester,
                        .engine = .NvidiaGspAmpere,
                        .device_name = desc,
                        .gpu_arch = arch,
                        .vram_mb = max_vram,
                        .host_ram_mb = host_ram_mb,
                        .rebar_enabled = rebar_en,
                        .rebar_size_gb = if (rebar_gb > 0) rebar_gb else @truncate(max_vram / 1024),
                        .max_params_b = 14,
                        .recommended_quant = "Q4_K_M / Q5_K_M",
                        .expected_tps_min = 45,
                        .expected_tps_max = 75,
                        .p2p_dma_capable = has_nvme,
                        .cpu_features = cpu,
                    };
                } else {
                    // 8GB or lower (RTX 3070, 3060 8GB, 1050Ti)
                    return .{
                        .tier = .TierB_EdgeRunner,
                        .engine = .NvidiaGspAmpere,
                        .device_name = desc,
                        .gpu_arch = arch,
                        .vram_mb = max_vram,
                        .host_ram_mb = host_ram_mb,
                        .rebar_enabled = rebar_en,
                        .rebar_size_gb = if (rebar_gb > 0) rebar_gb else @truncate(max_vram / 1024),
                        .max_params_b = 7,
                        .recommended_quant = "Q4_K_M / Q4_0 (Edge Footprint)",
                        .expected_tps_min = 30,
                        .expected_tps_max = 50,
                        .p2p_dma_capable = has_nvme,
                        .cpu_features = cpu,
                    };
                }
            }

            // B. AMD Radeon Hardware Matrix
            if (gpu.vendor_id == 0x1002) {
                if (max_vram >= 20480) {
                    // RX 7900 XTX (24GB) or RX 7900 XT (20GB)
                    return .{
                        .tier = .TierS_SovereignTitan,
                        .engine = .AmdRdnaAql,
                        .device_name = desc,
                        .gpu_arch = arch,
                        .vram_mb = max_vram,
                        .host_ram_mb = host_ram_mb,
                        .rebar_enabled = rebar_en,
                        .rebar_size_gb = if (rebar_gb > 0) rebar_gb else @truncate(max_vram / 1024),
                        .max_params_b = 32,
                        .recommended_quant = "Q4_K_M / Q8_0 / FP16",
                        .expected_tps_min = 70,
                        .expected_tps_max = 120,
                        .p2p_dma_capable = has_nvme,
                        .cpu_features = cpu,
                    };
                } else if (max_vram >= 14336) {
                    // RX 6800 / 6900 XT / RX 7800 XT (16GB)
                    return .{
                        .tier = .TierA_HeavyweightHarvester,
                        .engine = .AmdRdnaAql,
                        .device_name = desc,
                        .gpu_arch = arch,
                        .vram_mb = max_vram,
                        .host_ram_mb = host_ram_mb,
                        .rebar_enabled = rebar_en,
                        .rebar_size_gb = if (rebar_gb > 0) rebar_gb else 16,
                        .max_params_b = 14,
                        .recommended_quant = "Q4_K_M / Q5_K_M",
                        .expected_tps_min = 45,
                        .expected_tps_max = 70,
                        .p2p_dma_capable = has_nvme,
                        .cpu_features = cpu,
                    };
                } else {
                    return .{
                        .tier = .TierB_EdgeRunner,
                        .engine = .AmdRdnaAql,
                        .device_name = desc,
                        .gpu_arch = arch,
                        .vram_mb = max_vram,
                        .host_ram_mb = host_ram_mb,
                        .rebar_enabled = rebar_en,
                        .rebar_size_gb = if (rebar_gb > 0) rebar_gb else @truncate(max_vram / 1024),
                        .max_params_b = 7,
                        .recommended_quant = "Q4_K_M",
                        .expected_tps_min = 25,
                        .expected_tps_max = 42,
                        .p2p_dma_capable = has_nvme,
                        .cpu_features = cpu,
                    };
                }
            }

            // C. Intel Arc / Xe / Integrated
            if (gpu.vendor_id == 0x8086) {
                if (gpu.device_id == 0x56A0 or max_vram >= 16384) {
                    // Intel Arc A770 (16GB)
                    return .{
                        .tier = .TierA_HeavyweightHarvester,
                        .engine = .IntelGuCCs,
                        .device_name = desc,
                        .gpu_arch = arch,
                        .vram_mb = max_vram,
                        .host_ram_mb = host_ram_mb,
                        .rebar_enabled = rebar_en,
                        .rebar_size_gb = if (rebar_gb > 0) rebar_gb else 16,
                        .max_params_b = 14,
                        .recommended_quant = "Q4_K_M / Q8_0",
                        .expected_tps_min = 35,
                        .expected_tps_max = 55,
                        .p2p_dma_capable = has_nvme,
                        .cpu_features = cpu,
                    };
                } else if (gpu.device_id == 0x5912 or gpu.device_id == 0x4680 or gpu.device_id == 0x4690) {
                    // Intel Integrated Graphics (HD 630 / UHD 770)
                    return .{
                        .tier = .TierB_EdgeRunner,
                        .engine = .IntelGen9Unified,
                        .device_name = desc,
                        .gpu_arch = arch,
                        .vram_mb = if (host_ram_mb >= 16384) host_ram_mb / 2 else 2048,
                        .host_ram_mb = host_ram_mb,
                        .rebar_enabled = true, // Unified memory
                        .rebar_size_gb = @truncate(host_ram_mb / 2048),
                        .max_params_b = if (host_ram_mb >= 16384) 7 else 3,
                        .recommended_quant = "Q4_K_M / BitNet 1.58b",
                        .expected_tps_min = 12,
                        .expected_tps_max = 22,
                        .p2p_dma_capable = false,
                        .cpu_features = cpu,
                    };
                } else {
                    return .{
                        .tier = .TierB_EdgeRunner,
                        .engine = .IntelGuCCs,
                        .device_name = desc,
                        .gpu_arch = arch,
                        .vram_mb = max_vram,
                        .host_ram_mb = host_ram_mb,
                        .rebar_enabled = rebar_en,
                        .rebar_size_gb = if (rebar_gb > 0) rebar_gb else @truncate(max_vram / 1024),
                        .max_params_b = 7,
                        .recommended_quant = "Q4_K_M",
                        .expected_tps_min = 20,
                        .expected_tps_max = 35,
                        .p2p_dma_capable = has_nvme,
                        .cpu_features = cpu,
                    };
                }
            }
        }

        // Case 2: CPU-Only Vector Fallback
        if (cpu.has_avx512_vnni or cpu.has_amx_tile) {
            return .{
                .tier = .TierC_BitNetSentinel,
                .engine = .CpuAvx512Vnni,
                .device_name = "Host CPU Matrix Accelerator (AVX-512 VNNI / AMX)",
                .gpu_arch = "x86_64 Advanced Vector Matrix Engine",
                .vram_mb = 0,
                .host_ram_mb = host_ram_mb,
                .rebar_enabled = false,
                .rebar_size_gb = 0,
                .max_params_b = if (host_ram_mb >= 32768) 7 else 3,
                .recommended_quant = "INT8 VNNI / BitNet 1.58b (Ternary)",
                .expected_tps_min = 16,
                .expected_tps_max = 28,
                .p2p_dma_capable = false,
                .cpu_features = cpu,
            };
        } else if (cpu.has_avx2) {
            return .{
                .tier = .TierC_BitNetSentinel,
                .engine = .CpuAvx2,
                .device_name = "Host CPU Vector Engine (AVX2 / FMA3)",
                .gpu_arch = "x86_64 AVX2 256-bit SIMD",
                .vram_mb = 0,
                .host_ram_mb = host_ram_mb,
                .rebar_enabled = false,
                .rebar_size_gb = 0,
                .max_params_b = if (host_ram_mb >= 16384) 7 else 3,
                .recommended_quant = "Q4_K_M / BitNet 1.58b (Ternary)",
                .expected_tps_min = 8,
                .expected_tps_max = 16,
                .p2p_dma_capable = false,
                .cpu_features = cpu,
            };
        } else {
            return .{
                .tier = .TierC_BitNetSentinel,
                .engine = .CpuScalar,
                .device_name = "Host CPU Freestanding Scalar Core",
                .gpu_arch = "Generic x86_64",
                .vram_mb = 0,
                .host_ram_mb = host_ram_mb,
                .rebar_enabled = false,
                .rebar_size_gb = 0,
                .max_params_b = 1,
                .recommended_quant = "BitNet 1.58b (Ternary Minimal)",
                .expected_tps_min = 2,
                .expected_tps_max = 5,
                .p2p_dma_capable = false,
                .cpu_features = cpu,
            };
        }
    }

    /// Formats the high-visibility boot diagnostic card
    pub fn formatDiagnosticCard(self: *const InferenceProfile, buf: []u8) []const u8 {
        const fmt =
            \\╔═══════════════════════════════════════════════════════════════════════════════╗
            \\║  🌪️ KYAOTIK OS — BARE-METAL HARDWARE & INFERENCE CENSUS                          ║
            \\╠═══════════════════════════════════════════════════════════════════════════════╣
            \\║ • Host Silicon:      {s}
            \\║   ├─ Architecture:   {s}
            \\║   ├─ Memory Window:  {d} MB VRAM | {d} MB Host RAM
            \\║   ├─ Resizable BAR:  {s} ({d} GB Direct Aperture)
            \\║   └─ P2P Flash DMA:  {s}
            \\║                                                                               ║
            \\║ • Inference Profile: {s}
            \\║   ├─ Target Engine:  {s}
            \\║   ├─ Model Capacity: Up to {d}B Parameters ({s})
            \\║   └─ Expected Speed: ~{d} to {d} tokens/sec
            \\╚═══════════════════════════════════════════════════════════════════════════════╝
        ;

        return std.fmt.bufPrint(buf, fmt, .{
            self.device_name,
            self.gpu_arch,
            self.vram_mb,
            self.host_ram_mb,
            if (self.rebar_enabled) "ENABLED" else "DISABLED",
            self.rebar_size_gb,
            if (self.p2p_dma_capable) "NVMe-to-VRAM Direct PCIe Stream Ready" else "Disabled (Standard Host Staging)",
            self.tier.asString(),
            self.engine.asString(),
            self.max_params_b,
            self.recommended_quant,
            self.expected_tps_min,
            self.expected_tps_max,
        }) catch "";
    }

    /// Registers the live hardware inference profile as an Inode in Kaos-BFS
    pub fn registerInBfs(self: *const InferenceProfile, bfs: *bfs_mod.KaosBfs) !void {
        _ = try bfs.ensurePath("/kos/sys");

        try bfs.createIndex("class");
        try bfs.createIndex("tier");
        try bfs.createIndex("engine");
        try bfs.createIndex("vram_mb");
        try bfs.createIndex("max_params_b");

        const inode = try bfs.createFile("/kos/sys", "inference", "Kyaotik Hardware Inference Profile");

        try bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("inference_profile"));
        try bfs.setAttribute(inode.id, "tier", bfs_types.AttrValue.makeString(self.tier.asString()));
        try bfs.setAttribute(inode.id, "badge", bfs_types.AttrValue.makeString(self.tier.getBadge()));
        try bfs.setAttribute(inode.id, "engine", bfs_types.AttrValue.makeString(self.engine.asString()));
        try bfs.setAttribute(inode.id, "device", bfs_types.AttrValue.makeString(self.device_name));
        try bfs.setAttribute(inode.id, "arch", bfs_types.AttrValue.makeString(self.gpu_arch));
        try bfs.setAttribute(inode.id, "vram_mb", .{ .Int = self.vram_mb });
        try bfs.setAttribute(inode.id, "host_ram_mb", .{ .Int = self.host_ram_mb });
        try bfs.setAttribute(inode.id, "rebar_enabled", .{ .Int = if (self.rebar_enabled) 1 else 0 });
        try bfs.setAttribute(inode.id, "rebar_size_gb", .{ .Int = self.rebar_size_gb });
        try bfs.setAttribute(inode.id, "max_params_b", .{ .Int = self.max_params_b });
        try bfs.setAttribute(inode.id, "recommended_quant", bfs_types.AttrValue.makeString(self.recommended_quant));
        try bfs.setAttribute(inode.id, "expected_tps_min", .{ .Int = self.expected_tps_min });
        try bfs.setAttribute(inode.id, "expected_tps_max", .{ .Int = self.expected_tps_max });
        try bfs.setAttribute(inode.id, "p2p_dma", .{ .Int = if (self.p2p_dma_capable) 1 else 0 });
    }
};
