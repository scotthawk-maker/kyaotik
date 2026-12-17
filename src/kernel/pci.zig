const std = @import("std");
const builtin = @import("builtin");
const KaosBfs = @import("../bfs/fs.zig").KaosBfs;
const types = @import("../bfs/types.zig");

// Standard x86_64 PCI I/O Ports
pub const PCI_CONFIG_ADDRESS: u16 = 0xCF8;
pub const PCI_CONFIG_DATA: u16 = 0xCFC;

// Maximum scanned devices tracked in kernel table
pub const MAX_PCI_DEVICES: usize = 64;

pub const PciAddress = struct {
    bus: u8,
    device: u5,
    function: u3,

    pub fn format(self: PciAddress, buf: *[16]u8) []const u8 {
        return std.fmt.bufPrint(buf, "{x:0>2}:{x:0>2}.{d}", .{ self.bus, self.device, self.function }) catch "??:??.?";
    }
};

pub const BarType = enum(u8) {
    None = 0,
    Memory32 = 1,
    Memory64 = 2,
    Io = 3,
};

pub const PciBar = struct {
    bar_type: BarType = .None,
    base_address: u64 = 0,
    size: u64 = 0,
    prefetchable: bool = false,
};

pub const PciDevice = struct {
    addr: PciAddress,
    vendor_id: u16,
    device_id: u16,
    command: u16 = 0,
    status: u16 = 0,
    revision_id: u8 = 0,
    prog_if: u8 = 0,
    subclass: u8 = 0,
    class_code: u8 = 0,
    header_type: u8 = 0,
    bars: [6]PciBar = [_]PciBar{.{}} ** 6,
    subsystem_vendor_id: u16 = 0,
    subsystem_id: u16 = 0,
    interrupt_line: u8 = 0,
    interrupt_pin: u8 = 0,

    pub fn isMultiFunction(self: *const PciDevice) bool {
        return (self.header_type & 0x80) != 0;
    }

    pub fn isDisplayOrCompute(self: *const PciDevice) bool {
        return self.class_code == 0x03;
    }

    pub fn isNvmeStorage(self: *const PciDevice) bool {
        return self.class_code == 0x01 and self.subclass == 0x08;
    }

    pub fn isNetwork(self: *const PciDevice) bool {
        return self.class_code == 0x02;
    }

    pub fn getVendorName(self: *const PciDevice) []const u8 {
        return switch (self.vendor_id) {
            0x10DE => "NVIDIA Corporation",
            0x1002 => "Advanced Micro Devices [AMD/ATI]",
            0x8086 => "Intel Corporation",
            0x1AF4 => "Red Hat, Inc. (VirtIO)",
            0x1B36 => "Red Hat, Inc. (QEMU PCI)",
            0x1234 => "Bochs / QEMU Standard VGA",
            0x10EC => "Realtek Semiconductor",
            0x14E4 => "Broadcom Inc.",
            0x15B7 => "Sandisk Corp / Western Digital NVMe",
            0x144D => "Samsung Electronics Co Ltd NVMe",
            0x1344 => "Micron Technology Inc NVMe",
            0x1E0F => "KIOXIA Corporation NVMe",
            0x1C5C => "SK Hynix NVMe",
            else => "Unknown Vendor",
        };
    }

    pub fn getClassName(self: *const PciDevice) []const u8 {
        return switch (self.class_code) {
            0x00 => "Legacy Device",
            0x01 => "Mass Storage Controller",
            0x02 => "Network Controller",
            0x03 => "Display Controller",
            0x04 => "Multimedia Controller",
            0x05 => "Memory Controller",
            0x06 => "Bridge Device",
            0x07 => "Communication Controller",
            0x08 => "System Peripheral",
            0x09 => "Input Device Controller",
            0x0A => "Docking Station",
            0x0B => "Processor",
            0x0C => "Serial Bus Controller",
            0x0D => "Wireless Controller",
            0x0E => "Intelligent Controller",
            0x0F => "Satellite Controller",
            0x10 => "Encryption Controller",
            0x11 => "Signal Processing",
            0x12 => "Processing Accelerator",
            else => "Unknown Device Class",
        };
    }

    pub fn getSubclassName(self: *const PciDevice) []const u8 {
        switch (self.class_code) {
            0x01 => return switch (self.subclass) {
                0x00 => "SCSI Storage Controller",
                0x01 => "IDE Interface",
                0x04 => "RAID Bus Controller",
                0x06 => "Serial ATA (AHCI)",
                0x07 => "Serial Attached SCSI (SAS)",
                0x08 => "Non-Volatile Memory (NVMe)",
                else => "Mass Storage",
            },
            0x02 => return switch (self.subclass) {
                0x00 => "Ethernet Controller",
                0x80 => "Network Controller",
                else => "Network",
            },
            0x03 => return switch (self.subclass) {
                0x00 => "VGA Compatible Controller",
                0x01 => "XGA Compatible Controller",
                0x02 => "3D Controller / GPGPU",
                else => "Display",
            },
            0x0C => return switch (self.subclass) {
                0x03 => "USB Controller (xHCI/EHCI)",
                0x05 => "SMBus Controller",
                else => "Serial Bus",
            },
            else => return "Standard Subclass",
        }
    }

    pub fn getDeviceDescription(self: *const PciDevice) []const u8 {
        if (self.isDisplayOrCompute()) {
            if (self.vendor_id == 0x10DE) { // NVIDIA
                return switch (self.device_id) {
                    0x2684 => "NVIDIA GeForce RTX 4090 (24GB GDDR6X, Ada sm_89)",
                    0x2704 => "NVIDIA GeForce RTX 4080 (16GB GDDR6X, Ada sm_89)",
                    0x2782 => "NVIDIA GeForce RTX 4070 Ti (12GB GDDR6X, Ada sm_89)",
                    0x2786 => "NVIDIA GeForce RTX 4070 (12GB GDDR6X, Ada sm_89)",
                    0x2204 => "NVIDIA GeForce RTX 3090 (24GB GDDR6X, Ampere sm_86)",
                    0x2206, 0x2216 => "NVIDIA GeForce RTX 3080 (10GB/12GB GDDR6X, Ampere sm_86)",
                    0x2484, 0x2488 => "NVIDIA GeForce RTX 3070 (8GB GDDR6, Ampere sm_86)",
                    0x2503, 0x2504 => "NVIDIA GeForce RTX 3060 (12GB GDDR6, Ampere sm_86)",
                    0x20F1 => "NVIDIA A100 Tensor Core GPU (40GB/80GB HBM2e, Ampere sm_80)",
                    0x2330 => "NVIDIA H100 PCIe (80GB HBM3, Hopper sm_90)",
                    0x1D81, 0x1D84 => "NVIDIA CMP 100-210 (16GB HBM2, Volta sm_70)",
                    0x0FFE => "NVIDIA Quadro K600 (1GB DDR3, 192 CUDA Cores)",
                    0x0FF6 => "NVIDIA Quadro K2000 (2GB GDDR5, 384 CUDA Cores)",
                    0x11FA => "NVIDIA Quadro K4000 (3GB GDDR5, 768 CUDA Cores)",
                    0x11B0 => "NVIDIA Quadro K5000 (4GB GDDR5, 1536 CUDA Cores)",
                    0x107D => "NVIDIA Quadro NVS 310 (512MB/1GB DDR3)",
                    0x107C => "NVIDIA Quadro NVS 315 (1GB DDR3)",
                    0x0FFB => "NVIDIA Quadro K420 (1GB/2GB DDR3)",
                    0x0DFC => "NVIDIA Quadro 400 (512MB DDR3)",
                    0x06DD => "NVIDIA Quadro FX 1800 (768MB GDDR3)",
                    0x1380 => "NVIDIA GeForce GTX 750 (1GB/2GB GDDR5)",
                    0x1381 => "NVIDIA GeForce GTX 750 Ti (2GB/4GB GDDR5)",
                    0x1280, 0x1282 => "NVIDIA GeForce GT 710 (1GB/2GB DDR3)",
                    0x1287, 0x1288 => "NVIDIA GeForce GT 730 (2GB GDDR5)",
                    0x1C82 => "NVIDIA GeForce GTX 1050 Ti (4GB GDDR5)",
                    0x1C81 => "NVIDIA GeForce GTX 1050 (2GB/3GB GDDR5)",
                    else => "NVIDIA Graphics / Compute Accelerator",
                };
            } else if (self.vendor_id == 0x1002) { // AMD
                return switch (self.device_id) {
                    0x744C => "AMD Radeon RX 7900 XTX (24GB GDDR6, RDNA 3 gfx1100)",
                    0x7448 => "AMD Radeon RX 7900 XT (20GB GDDR6, RDNA 3 gfx1100)",
                    0x747E => "AMD Radeon RX 7800 XT (16GB GDDR6, RDNA 3 gfx1101)",
                    0x743F => "AMD Radeon RX 7700 XT (12GB GDDR6, RDNA 3 gfx1102)",
                    0x73BF => "AMD Radeon RX 6800 / 6800 XT / 6900 XT (16GB GDDR6, RDNA 2 gfx1030)",
                    0x73DF => "AMD Radeon RX 6700 XT (12GB GDDR6, RDNA 2 gfx1031)",
                    0x6779 => "AMD Radeon HD 7450 / 6450 (1GB DDR3)",
                    0x683F => "AMD FirePro W2100 (2GB DDR3)",
                    0x675B => "AMD FirePro V3900 (1GB DDR3)",
                    0x6749 => "AMD FirePro V4900 (1GB GDDR5)",
                    0x6837 => "AMD FirePro W5000 (2GB GDDR5)",
                    else => "AMD Radeon / FirePro Graphics Controller",
                };
            } else if (self.vendor_id == 0x8086) { // Intel
                return switch (self.device_id) {
                    0x56A0 => "Intel Arc A770 (16GB GDDR6, Xe-HPG DG2)",
                    0x56A1 => "Intel Arc A750 (8GB GDDR6, Xe-HPG DG2)",
                    0x56A5 => "Intel Arc A380 (6GB GDDR6, Xe-HPG DG2)",
                    0x5912 => "Intel HD Graphics 630 (Unified DRAM, Gen9 EU)",
                    0x4680, 0x4690 => "Intel UHD Graphics 770 (Unified DRAM, Gen12 Xe)",
                    else => "Intel Integrated Graphics Controller",
                };
            }
            return "Discrete PCIe Video / Display Adapter";
        } else if (self.isNetwork()) {
            if (self.vendor_id == 0x10EC) {
                return switch (self.device_id) {
                    0x8125, 0x8126 => "Realtek RTL8125/8126 2.5GbE PCIe Adapter",
                    0x8168 => "Realtek RTL8168/8111 Gigabit Ethernet",
                    else => "Realtek Ethernet Controller",
                };
            } else if (self.vendor_id == 0x8086) {
                return switch (self.device_id) {
                    0x1502 => "Intel 82579LM Gigabit Network Connection",
                    0x1539 => "Intel I211 Gigabit Network Connection",
                    0x1533 => "Intel I210 Gigabit Network Connection",
                    else => "Intel Gigabit Ethernet Controller",
                };
            }
            return "PCIe Network Controller";
        } else if (self.isNvmeStorage()) {
            return "PCIe NVMe Solid-State Storage Controller";
        }
        return self.getClassName();
    }

    pub fn getGpuArch(self: *const PciDevice) []const u8 {
        if (!self.isDisplayOrCompute()) return "Non-GPU";
        if (self.vendor_id == 0x10DE) { // NVIDIA
            return switch (self.device_id) {
                0x2684, 0x2704, 0x2782, 0x2786 => "Ada Lovelace (sm_89)",
                0x2204, 0x2206, 0x2216, 0x2484, 0x2488, 0x2503, 0x2504, 0x20F1 => "Ampere (sm_86/sm_80)",
                0x2330 => "Hopper (sm_90)",
                0x1D81, 0x1D84 => "Volta (sm_70)",
                0x1C81, 0x1C82 => "Pascal (sm_61)",
                0x1380, 0x1381 => "Maxwell (sm_50)",
                0x0FFE, 0x0FF6, 0x11FA, 0x11B0 => "Kepler (sm_30)",
                else => "NVIDIA GPU Architecture",
            };
        } else if (self.vendor_id == 0x1002) { // AMD
            return switch (self.device_id) {
                0x744C, 0x7448, 0x747E, 0x743F => "RDNA 3 (gfx1100)",
                0x73BF, 0x73DF => "RDNA 2 (gfx1030)",
                0x6779, 0x683F, 0x675B, 0x6749, 0x6837 => "GCN 1.0 (TeraScale)",
                else => "AMD Radeon RDNA/GCN",
            };
        } else if (self.vendor_id == 0x8086) { // Intel
            return switch (self.device_id) {
                0x56A0, 0x56A1, 0x56A5 => "Intel Xe-HPG (DG2 Arc)",
                0x5912 => "Intel Gen9 EU (UHD 630)",
                0x4680, 0x4690 => "Intel Gen12 Xe (UHD 770)",
                else => "Intel Integrated / Arc Xe",
            };
        }
        return "Unknown GPU Arch";
    }

    pub fn getEstimatedVramMb(self: *const PciDevice) u64 {
        if (!self.isDisplayOrCompute()) return 0;
        var max_bar_mb: u64 = 0;
        for (self.bars) |bar| {
            if (bar.bar_type == .Memory32 or bar.bar_type == .Memory64) {
                const mb = bar.size / (1024 * 1024);
                if (mb > max_bar_mb) max_bar_mb = mb;
            }
        }
        if (max_bar_mb >= 1024) return max_bar_mb;

        if (self.vendor_id == 0x10DE) { // NVIDIA
            return switch (self.device_id) {
                0x2684, 0x2204 => 24576, // RTX 4090, RTX 3090 (24GB)
                0x2704 => 16384, // RTX 4080 (16GB)
                0x1D81, 0x1D84 => 16384, // CMP 100-210 (16GB)
                0x2782, 0x2786, 0x2503, 0x2504 => 12288, // RTX 4070/Ti, RTX 3060 (12GB)
                0x2206 => 10240, // RTX 3080 (10GB)
                0x2484, 0x2488 => 8192, // RTX 3070 (8GB)
                0x20F1, 0x2330 => 81920, // A100, H100 (80GB)
                0x1C82 => 4096, // GTX 1050 Ti (4GB)
                0x1C81 => 2048, // GTX 1050 (2GB)
                else => if (max_bar_mb > 0) max_bar_mb else 4096,
            };
        } else if (self.vendor_id == 0x1002) { // AMD
            return switch (self.device_id) {
                0x744C => 24576, // RX 7900 XTX (24GB)
                0x7448 => 20480, // RX 7900 XT (20GB)
                0x747E, 0x73BF => 16384, // RX 7800 XT, RX 6800/6900 XT (16GB)
                0x73DF, 0x743F => 12288, // RX 6700 XT, RX 7700 XT (12GB)
                else => if (max_bar_mb > 0) max_bar_mb else 4096,
            };
        } else if (self.vendor_id == 0x8086) { // Intel
            return switch (self.device_id) {
                0x56A0 => 16384, // Arc A770 (16GB)
                0x56A1 => 8192, // Arc A750 (8GB)
                0x56A5 => 6144, // Arc A380 (6GB)
                else => if (max_bar_mb > 0) max_bar_mb else 2048,
            };
        }
        return max_bar_mb;
    }
};

// Raw x86_64 32-bit I/O instructions
pub fn outl(port: u16, val: u32) void {
    if (builtin.cpu.arch == .x86_64) {
        asm volatile ("outl %[val], %[port]"
            :
            : [val] "{eax}" (val),
              [port] "{dx}" (port),
        );
    }
}

pub fn inl(port: u16) u32 {
    if (builtin.cpu.arch == .x86_64) {
        return asm volatile ("inl %[port], %[ret]"
            : [ret] "={eax}" (-> u32),
            : [port] "{dx}" (port),
        );
    }
    return 0;
}

/// Constructs 32-bit PCI Configuration Address for port 0xCF8
pub fn makeConfigAddress(bus: u8, slot: u5, func: u3, offset: u8) u32 {
    return (@as(u32, 1) << 31) |
        (@as(u32, bus) << 16) |
        (@as(u32, slot) << 11) |
        (@as(u32, func) << 8) |
        (@as(u32, offset & 0xFC));
}

/// Reads a 32-bit dword from PCI configuration space
pub fn readConfigU32(bus: u8, slot: u5, func: u3, offset: u8) u32 {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        outl(PCI_CONFIG_ADDRESS, makeConfigAddress(bus, slot, func, offset));
        return inl(PCI_CONFIG_DATA);
    } else {
        return mockReadConfig(bus, slot, func, offset);
    }
}

// Raw x86_64 16-bit I/O instructions
pub fn outw(port: u16, val: u16) void {
    if (builtin.cpu.arch == .x86_64) {
        asm volatile ("outw %[val], %[port]"
            :
            : [val] "{ax}" (val),
              [port] "{dx}" (port),
        );
    }
}

pub fn inw(port: u16) u16 {
    if (builtin.cpu.arch == .x86_64) {
        return asm volatile ("inw %[port], %[ret]"
            : [ret] "={ax}" (-> u16),
            : [port] "{dx}" (port),
        );
    }
    return 0;
}

/// Reads a 16-bit word from PCI configuration space
pub fn readConfigU16(bus: u8, slot: u5, func: u3, offset: u8) u16 {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        outl(PCI_CONFIG_ADDRESS, makeConfigAddress(bus, slot, func, offset));
        return inw(PCI_CONFIG_DATA + (offset & 2));
    } else {
        const dword = readConfigU32(bus, slot, func, offset);
        const shift: u5 = @intCast((offset & 2) * 8);
        return @truncate(dword >> shift);
    }
}

/// Reads an 8-bit byte from PCI configuration space
pub fn readConfigU8(bus: u8, slot: u5, func: u3, offset: u8) u8 {
    const dword = readConfigU32(bus, slot, func, offset);
    const shift: u5 = @intCast((offset & 3) * 8);
    return @truncate(dword >> shift);
}

/// Writes a 32-bit dword to PCI configuration space
pub fn writeConfigU32(bus: u8, slot: u5, func: u3, offset: u8, val: u32) void {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        outl(PCI_CONFIG_ADDRESS, makeConfigAddress(bus, slot, func, offset));
        outl(PCI_CONFIG_DATA, val);
    }
}

/// Writes a 16-bit word to PCI configuration space without touching adjacent registers
pub fn writeConfigU16(bus: u8, slot: u5, func: u3, offset: u8, val: u16) void {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        outl(PCI_CONFIG_ADDRESS, makeConfigAddress(bus, slot, func, offset));
        outw(PCI_CONFIG_DATA + (offset & 2), val);
    } else {
        mockWriteConfigU16(bus, slot, func, offset, val);
    }
}

pub const PowerTransitionResult = struct {
    found: bool,
    old_state: u16,
    new_state: u16,
};

/// Transitions a PCI device from D3hot to D0 active power state via PMCSR
/// per PCI Bus Power Management Interface Spec r1.2 §5.4.1.
/// Returns PowerTransitionResult with found status, old PMCSR, and verified new PMCSR.
pub fn setPowerStateD0(bus: u8, slot: u5, func: u3) PowerTransitionResult {
    const status = readConfigU16(bus, slot, func, 0x06);
    // Bit 4 of Status indicates Capabilities List presence
    if ((status & (1 << 4)) == 0) return .{ .found = false, .old_state = 0, .new_state = 0 };

    var cap_ptr = readConfigU8(bus, slot, func, 0x34) & 0xFC;
    var safety: usize = 0;
    while (cap_ptr != 0 and safety < 48) : (safety += 1) {
        const cap_id = readConfigU8(bus, slot, func, cap_ptr);
        if (cap_id == 0x01) {
            // PCI Power Management Capability found (Cap ID 0x01)
            // PMCSR is at cap_offset + 0x04 (16-bit)
            const pmcsr_offset = cap_ptr + 4;
            const pmcsr = readConfigU16(bus, slot, func, pmcsr_offset);
            // Clear PowerState bits [1:0] to 00b (D0 state), preserve other control bits
            const new_pmcsr = pmcsr & ~@as(u16, 0x8003);
            writeConfigU16(bus, slot, func, pmcsr_offset, new_pmcsr);
            const verify_pmcsr = readConfigU16(bus, slot, func, pmcsr_offset);
            return .{ .found = true, .old_state = pmcsr, .new_state = verify_pmcsr };
        }
        cap_ptr = readConfigU8(bus, slot, func, cap_ptr + 1) & 0xFC;
    }
    return .{ .found = false, .old_state = 0, .new_state = 0 };
}

/// Enables Bus Master (DMA), Memory Space, and I/O Space on PCI device
pub fn enableBusMasteringAndMemory(dev: *const PciDevice) void {
    const cmd = readConfigU16(dev.addr.bus, dev.addr.device, dev.addr.function, 0x04);
    writeConfigU16(dev.addr.bus, dev.addr.device, dev.addr.function, 0x04, cmd | 0x0007);
}

/// Safely sizes a PCI BAR per PCI Local Bus Spec §6.2.5.1
pub fn probeBarSize(bus: u8, slot: u5, func: u3, bar_offset: u8, original_bar: u32) u64 {
    if ((builtin.os.tag != .freestanding and builtin.os.tag != .uefi) or builtin.cpu.arch != .x86_64) {
        return 1024 * 1024 * 1024; // 1GB default in test mode
    }

    // Disable Memory and I/O Space decoding in Command register (bits 0 and 1)
    const cmd = readConfigU16(bus, slot, func, 0x04);
    writeConfigU16(bus, slot, func, 0x04, cmd & ~@as(u16, 0x0003));

    // Write all 1s to probe size
    writeConfigU32(bus, slot, func, bar_offset, 0xFFFFFFFF);
    const mask = readConfigU32(bus, slot, func, bar_offset);

    // Restore original BAR
    writeConfigU32(bus, slot, func, bar_offset, original_bar);

    // Restore Command register
    writeConfigU16(bus, slot, func, 0x04, cmd);

    if (mask == 0 or mask == 0xFFFFFFFF) return 0;

    const is_io = (original_bar & 1) == 1;
    const base_mask: u32 = if (is_io) ~@as(u32, 0x3) else ~@as(u32, 0xF);
    const size_mask = mask & base_mask;
    if (size_mask == 0) return 0;

    const size: u64 = (~size_mask) +% 1;
    return size;
}

/// Decodes a Base Address Register (BAR)
pub fn decodeBar(raw_bar: u32, raw_bar_high: u32) PciBar {
    if (raw_bar == 0 or raw_bar == 0xFFFFFFFF) {
        return .{ .bar_type = .None, .base_address = 0 };
    }
    if ((raw_bar & 1) == 1) {
        // I/O Space BAR
        return .{
            .bar_type = .Io,
            .base_address = raw_bar & ~@as(u64, 0x3),
            .prefetchable = false,
        };
    } else {
        // Memory Space BAR
        const mem_type = (raw_bar >> 1) & 0x3;
        const prefetch = ((raw_bar >> 3) & 0x1) == 1;
        if (mem_type == 2) {
            // 64-bit Memory BAR
            const addr: u64 = (@as(u64, raw_bar_high) << 32) | (raw_bar & ~@as(u64, 0xF));
            return .{
                .bar_type = .Memory64,
                .base_address = addr,
                .prefetchable = prefetch,
            };
        } else {
            // 32-bit Memory BAR
            return .{
                .bar_type = .Memory32,
                .base_address = raw_bar & ~@as(u64, 0xF),
                .prefetchable = prefetch,
            };
        }
    }
}

/// Probes a specific PCI function
pub fn probeDevice(bus: u8, slot: u5, func: u3) ?PciDevice {
    const vendor_id = readConfigU16(bus, slot, func, 0x00);
    if (vendor_id == 0xFFFF or vendor_id == 0x0000) return null;

    const device_id = readConfigU16(bus, slot, func, 0x02);
    const command = readConfigU16(bus, slot, func, 0x04);
    const status = readConfigU16(bus, slot, func, 0x06);
    const revision_id = readConfigU8(bus, slot, func, 0x08);
    const prog_if = readConfigU8(bus, slot, func, 0x09);
    const subclass = readConfigU8(bus, slot, func, 0x0A);
    const class_code = readConfigU8(bus, slot, func, 0x0B);
    const header_type = readConfigU8(bus, slot, func, 0x0E);

    var dev = PciDevice{
        .addr = .{ .bus = bus, .device = slot, .function = func },
        .vendor_id = vendor_id,
        .device_id = device_id,
        .command = command,
        .status = status,
        .revision_id = revision_id,
        .prog_if = prog_if,
        .subclass = subclass,
        .class_code = class_code,
        .header_type = header_type,
    };

    // Standard Endpoint Header (Type 0x00)
    if ((header_type & 0x7F) == 0x00) {
        var bar_idx: u8 = 0;
        while (bar_idx < 6) : (bar_idx += 1) {
            const bar_offset = 0x10 + (bar_idx * 4);
            const raw_bar = readConfigU32(bus, slot, func, bar_offset);
            if (raw_bar == 0 or raw_bar == 0xFFFFFFFF) continue;

            const is_64bit = ((raw_bar & 1) == 0) and (((raw_bar >> 1) & 3) == 2);
            var raw_bar_high: u32 = 0;
            if (is_64bit and bar_idx < 5) {
                raw_bar_high = readConfigU32(bus, slot, func, bar_offset + 4);
            }

            dev.bars[bar_idx] = decodeBar(raw_bar, raw_bar_high);
            dev.bars[bar_idx].size = probeBarSize(bus, slot, func, bar_offset, raw_bar);
            if (is_64bit) {
                bar_idx += 1; // 64-bit BAR consumes two 32-bit registers
            }
        }

        dev.subsystem_vendor_id = readConfigU16(bus, slot, func, 0x2C);
        dev.subsystem_id = readConfigU16(bus, slot, func, 0x2E);
        dev.interrupt_line = readConfigU8(bus, slot, func, 0x3C);
        dev.interrupt_pin = readConfigU8(bus, slot, func, 0x3D);
    }

    return dev;
}

/// Scans all 256 PCI buses and 32 devices per bus
pub fn scanAllBuses(out: *[MAX_PCI_DEVICES]PciDevice) usize {
    if (builtin.os.tag != .freestanding and builtin.os.tag != .uefi) {
        // In host emulator mode, return registered mock devices if present
        const mocks = getMockDevices();
        if (mocks.len > 0) {
            const count = @min(mocks.len, MAX_PCI_DEVICES);
            @memcpy(out[0..count], mocks[0..count]);
            return count;
        }
    }

    var count: usize = 0;
    var bus: u16 = 0;
    while (bus < 256) : (bus += 1) {
        var slot: u5 = 0;
        while (true) {
            const maybe_dev0 = probeDevice(@truncate(bus), slot, 0);
            if (maybe_dev0) |dev0| {
                if (count < MAX_PCI_DEVICES) {
                    out[count] = dev0;
                    count += 1;
                }
                if (dev0.isMultiFunction()) {
                    var func: u3 = 1;
                    while (true) {
                        if (probeDevice(@truncate(bus), slot, func)) |devF| {
                            if (count < MAX_PCI_DEVICES) {
                                out[count] = devF;
                                count += 1;
                            }
                        }
                        if (func == 7) break;
                        func += 1;
                    }
                }
            }
            if (slot == 31) break;
            slot += 1;
        }
    }
    return count;
}

/// Registers discovered PCIe devices as live Inodes in Kaos-BFS
pub fn registerInBfs(bfs: *KaosBfs, devices: []const PciDevice) !void {
    _ = try bfs.createDirectory("/kos/dev", "pci");

    // Index key attributes for high-speed sub-microsecond B-tree queries
    try bfs.createIndex("class");
    try bfs.createIndex("subclass");
    try bfs.createIndex("vendor_id");
    try bfs.createIndex("device_id");

    for (devices) |dev| {
        var name_buf: [32]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buf, "{x:0>2}_{x:0>2}_{d}", .{ dev.addr.bus, dev.addr.device, dev.addr.function }) catch "pci_dev";

        var desc_buf: [128]u8 = undefined;
        const desc = std.fmt.bufPrint(&desc_buf, "{s} | {s} ({s})", .{ dev.getVendorName(), dev.getClassName(), dev.getSubclassName() }) catch "PCI Device";

        const inode = try bfs.createFile("/kos/dev/pci", name, desc);

        try bfs.setAttribute(inode.id, "class", .{ .Int = dev.class_code });
        try bfs.setAttribute(inode.id, "subclass", .{ .Int = dev.subclass });
        try bfs.setAttribute(inode.id, "vendor_id", .{ .Int = dev.vendor_id });
        try bfs.setAttribute(inode.id, "device_id", .{ .Int = dev.device_id });
        try bfs.setAttribute(inode.id, "vendor", types.AttrValue.makeString(dev.getVendorName()));
        try bfs.setAttribute(inode.id, "class_name", types.AttrValue.makeString(dev.getClassName()));
        try bfs.setAttribute(inode.id, "bar0", .{ .Int = dev.bars[0].base_address });
        try bfs.setAttribute(inode.id, "status", types.AttrValue.makeString("online"));
    }
}

// =========================================================================
// Mock Provider for Host Emulator Testing
// =========================================================================

var g_mock_count: usize = 0;
var g_mock_devices: [16]PciDevice = undefined;

pub fn resetMocks() void {
    g_mock_count = 0;
}

pub fn addMockDevice(dev: PciDevice) void {
    if (g_mock_count < g_mock_devices.len) {
        g_mock_devices[g_mock_count] = dev;
        g_mock_count += 1;
    }
}

pub fn getMockDevices() []const PciDevice {
    return g_mock_devices[0..g_mock_count];
}

fn mockReadConfig(bus: u8, slot: u5, func: u3, offset: u8) u32 {
    for (getMockDevices()) |dev| {
        if (dev.addr.bus == bus and dev.addr.device == slot and dev.addr.function == func) {
            switch (offset & 0xFC) {
                0x00 => return (@as(u32, dev.device_id) << 16) | dev.vendor_id,
                0x04 => return (@as(u32, dev.status) << 16) | dev.command,
                0x08 => return (@as(u32, dev.class_code) << 24) | (@as(u32, dev.subclass) << 16) | (@as(u32, dev.prog_if) << 8) | dev.revision_id,
                0x0C => return (@as(u32, dev.header_type) << 16),
                0x10 => return @truncate(dev.bars[0].base_address),
                0x14 => return @truncate(dev.bars[0].base_address >> 32),
                0x18 => return @truncate(dev.bars[1].base_address),
                0x1C => return @truncate(dev.bars[1].base_address >> 32),
                0x40 => return 0x00000005, // Mock FWSTS1: Working state 5, normal mode
                0x48 => return 0x00000000, // Mock FWSTS2
                else => return 0,
            }
        }
    }
    return 0xFFFFFFFF;
}

fn mockWriteConfigU16(bus: u8, slot: u5, func: u3, offset: u8, val: u16) void {
    for (g_mock_devices[0..g_mock_count]) |*dev| {
        if (dev.addr.bus == bus and dev.addr.device == slot and dev.addr.function == func) {
            if ((offset & 0xFE) == 0x04) {
                dev.command = val;
            }
        }
    }
}

// =========================================================================
// Intel Management Engine / HECI Surveillance (Ring -3 Imposter Detection)
// =========================================================================

pub const HeciImposterTelemetry = struct {
    present: bool,
    bus: u8 = 0,
    device: u5 = 22,
    function: u3 = 0,
    vendor_id: u16 = 0,
    device_id: u16 = 0,
    bar0: u64 = 0,
    fwsts1: u32 = 0,
    fwsts2: u32 = 0,
    working_state_code: u4 = 0,
    working_state_str: []const u8 = "Unknown",
    operation_mode_code: u4 = 0,
    operation_mode_str: []const u8 = "Unknown",
    mfg_mode: bool = false,
    hap_bit_active: bool = false,
    error_code: u4 = 0,
    error_str: []const u8 = "None",
};

pub fn probeHeciImposter() HeciImposterTelemetry {
    // Intel HECI1 (CSME/MEI) is fixed at Bus 0, Device 22 (0x16), Function 0
    const bus: u8 = 0;
    const slot: u5 = 22;
    const func: u3 = 0;

    const id_dword = readConfigU32(bus, slot, func, 0x00);
    const vendor_id: u16 = @truncate(id_dword);
    const device_id: u16 = @truncate(id_dword >> 16);

    // 0xFFFF or 0x0000 means HECI is hidden / disabled / not responding
    if (vendor_id == 0xFFFF or vendor_id == 0x0000 or vendor_id != 0x8086) {
        return .{
            .present = false,
            .vendor_id = vendor_id,
            .device_id = device_id,
        };
    }

    const bar0_raw = readConfigU32(bus, slot, func, 0x10);
    const bar0_high = readConfigU32(bus, slot, func, 0x14);
    const bar0: u64 = if ((bar0_raw & 0x06) == 0x04)
        (@as(u64, bar0_high) << 32) | (bar0_raw & ~@as(u64, 0xF))
    else
        bar0_raw & ~@as(u64, 0xF);

    // Read CSME Firmware Status Registers
    // Offset 0x40 = HECI1_FS / FWSTS1
    // Offset 0x48 = HECI1_FS2 / FWSTS2
    const fwsts1 = readConfigU32(bus, slot, func, 0x40);
    const fwsts2 = readConfigU32(bus, slot, func, 0x48);

    const working_state_code: u4 = @truncate(fwsts1 & 0x0F);
    const mfg_mode = ((fwsts1 >> 4) & 0x01) == 1;
    const operation_mode_code: u4 = @truncate((fwsts1 >> 16) & 0x0F);
    const error_code: u4 = @truncate((fwsts1 >> 12) & 0x0F);

    const working_state_str = switch (working_state_code) {
        0 => "Reset",
        1 => "Initializing",
        2 => "Recovery",
        3 => "Test",
        4 => "Disabled",
        5 => "Working",
        6 => "Transition",
        else => "Reserved",
    };

    const operation_mode_str = switch (operation_mode_code) {
        0 => "Normal",
        1 => "Ignored",
        2 => "Alt_Disable_HAP",
        3 => "Soft_Temp_Disable",
        4 => "SECOVR_JMPR",
        5 => "SECOVR_HECI_MSG",
        else => "Reserved",
    };

    const hap_bit_active = (operation_mode_code == 2);

    const error_str = switch (error_code) {
        0 => "No_Error",
        1 => "Uncategorized",
        2 => "Disabled",
        3 => "Image_Failure",
        else => "Unknown_Error",
    };

    return .{
        .present = true,
        .bus = bus,
        .device = slot,
        .function = func,
        .vendor_id = vendor_id,
        .device_id = device_id,
        .bar0 = bar0,
        .fwsts1 = fwsts1,
        .fwsts2 = fwsts2,
        .working_state_code = working_state_code,
        .working_state_str = working_state_str,
        .operation_mode_code = operation_mode_code,
        .operation_mode_str = operation_mode_str,
        .mfg_mode = mfg_mode,
        .hap_bit_active = hap_bit_active,
        .error_code = error_code,
        .error_str = error_str,
    };
}
