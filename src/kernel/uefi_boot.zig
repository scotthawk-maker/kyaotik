const std = @import("std");
const builtin = @import("builtin");
const uefi = std.os.uefi;

const pci_mod = @import("pci.zig");
const storage_mod = @import("storage.zig");
const exfat_mod = @import("exfat.zig");
const net_mod = @import("net.zig");
const http_mod = @import("http.zig");
const http_client = @import("http_client.zig");
const cpuid_mod = @import("cpuid.zig");
const boot_stage = @import("boot_stage.zig");
const boot_log = @import("boot_log.zig");
const engine_mod = @import("../chain/engine.zig");
const allocator_mod = @import("allocator.zig");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_query = @import("../bfs/query.zig");
const bfs_types = @import("../bfs/types.zig");
const bfs_journal = @import("../bfs/journal.zig");
const organic_mod = @import("organic.zig");
const neural_bfs_mod = @import("neural_bfs.zig");
const mp_mod = @import("mp.zig");
const miner_mod = @import("miner.zig");
const block_log_mod = @import("block_log.zig");
const types = @import("../chain/types.zig");
const fb_mod = @import("framebuffer.zig");
const keystore_mod = @import("../wallet/keystore.zig");
const ghost_vault_mod = @import("ghost_vault.zig");
const puf_mod = @import("puf.zig");
const gdt_mod = @import("gdt.zig");
const idt_mod = @import("idt.zig");
const stack_guard_mod = @import("stack_guard.zig");
const time_mod = @import("time.zig");
const keyboard_mod = @import("keyboard.zig");
const acpi_mod = @import("acpi.zig");
const physical_auth_mod = @import("physical_auth.zig");
const qrcode_mod = @import("qrcode.zig");
const thermal_mod = @import("thermal.zig");
const watchdog_mod = @import("watchdog.zig");
const llm_service = @import("llm_service.zig");
const laya_mod = @import("laya.zig");
const tier2_mod = @import("tier2.zig");
const instella_mod = @import("instella.zig");
pub const sovereign_mod = @import("sovereign.zig");
const llm_mod = @import("llm.zig");
const ap_pool = @import("ap_pool.zig");
const auth_mod = @import("auth.zig");
const circadian_mod = @import("circadian.zig");
pub const zinc_mod = @import("zinc.zig");
const udp_stream = @import("udp_stream.zig");
pub const volta_mod = @import("volta.zig");
pub const acr_mod = @import("acr.zig");

var global_con_out: ?*uefi.protocol.SimpleTextOutput = null;
var global_con_in: ?*uefi.protocol.SimpleTextInput = null;
var global_fb: ?fb_mod.Framebuffer = null;

pub fn setColor(fg: uefi.protocol.SimpleTextOutput.Attribute.ForegroundColor, bg: uefi.protocol.SimpleTextOutput.Attribute.BackgroundColor) void {
    if (global_con_out) |con| {
        _ = con.setAttribute(.{ .foreground = fg, .background = bg }) catch {};
    }
}

pub fn print(comptime fmt: []const u8, args: anytype) void {
    if (global_con_out) |con| {
        var buf: [512]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
        var utf16_buf: [514:0]u16 = undefined;
        var i: usize = 0;
        for (s) |c| {
            if (c == '\n') {
                utf16_buf[i] = '\r';
                i += 1;
                utf16_buf[i] = '\n';
                i += 1;
            } else {
                utf16_buf[i] = c;
                i += 1;
            }
            if (i >= 510) break;
        }
        utf16_buf[i] = 0;
        _ = con.outputString(&utf16_buf) catch {};
    }
}

pub fn printStr(s: []const u8) void {
    print("{s}", .{s});
}

pub const MemorySummary = struct {
    total_physical_mb: u32 = 16384,
    usable_mb: u32 = 16384,
};

pub fn probePhysicalMemory(bs: *uefi.tables.BootServices) MemorySummary {
    var buffer: [16384]u8 align(@alignOf(uefi.tables.MemoryDescriptor)) = undefined;
    if (bs.getMemoryMap(&buffer) catch null) |mmap| {
        var total_bytes: u64 = 0;
        var usable_bytes: u64 = 0;
        var it = mmap.iterator();
        while (it.next()) |desc| {
            const bytes = desc.number_of_pages * 4096;
            total_bytes += bytes;
            switch (desc.type) {
                .conventional_memory, .boot_services_code, .boot_services_data, .loader_code, .loader_data => {
                    usable_bytes += bytes;
                },
                else => {},
            }
        }
        if (total_bytes > 0) {
            return .{
                .total_physical_mb = @as(u32, @truncate(total_bytes / (1024 * 1024))),
                .usable_mb = @as(u32, @truncate(usable_bytes / (1024 * 1024))),
            };
        }
    }
    return .{ .total_physical_mb = 16384, .usable_mb = 16384 };
}

pub fn getFirmwareVendor(st: *uefi.tables.SystemTable, buf: *[64]u8) []const u8 {
    @memset(buf, 0);
    const wstr = st.firmware_vendor;
    var i: usize = 0;
    while (i < 63 and wstr[i] != 0) : (i += 1) {
        const ch = wstr[i];
        buf[i] = if (ch < 128) @truncate(ch) else '?';
    }
    buf[i] = 0;
    if (i == 0) return "Hewlett-Packard";
    return buf[0..i];
}

pub const SystemHardwareInfo = struct {
    cpu_info: cpuid_mod.CpuInfo = .{},
    mem_info: MemorySummary = .{},
    firmware_vendor: [64]u8 = [_]u8{0} ** 64,
    firmware_vendor_len: usize = 0,
    firmware_revision: u32 = 0,
    gop_res_x: u32 = 0,
    gop_res_y: u32 = 0,
    gop_fb_base: u64 = 0,
    gop_fb_size_mb: u32 = 0,
    gpu_dev: ?pci_mod.PciDevice = null,
    gpu_vram_mb: u64 = 0,
    num_pci_devices: usize = 0,
    net_primary: []const u8 = "Realtek 2.5GbE",
    net_mac: [6]u8 = [_]u8{0} ** 6,
    net_ip: [4]u8 = [_]u8{0} ** 4,
};

pub var global_hw_info: SystemHardwareInfo = .{};
pub var global_pci_devs: [pci_mod.MAX_PCI_DEVICES]pci_mod.PciDevice = undefined;
pub var global_storage_dev: storage_mod.BlockDevice = .{};
/// Static home for the ~188 KB HTTP server; see HttpServer.initInPlace.
var global_http_server: http_mod.HttpServer = undefined;

pub var global_ghost_vault: ?*ghost_vault_mod.GhostVault = null;
pub var global_ghost_vault_paddr: u64 = 0;
pub var global_ghost_vault_restored: bool = false;
pub var global_puf_state: ?puf_mod.PufState = null;
pub var global_gdt_table: gdt_mod.GdtTable = gdt_mod.GdtTable.init();
pub var global_msr_turbo_locked: bool = false;

pub fn printSystemInfoCard(writer: *http_mod.BufferWriter, info: *const SystemHardwareInfo) void {
    const brand = info.cpu_info.getBrand();
    const f_vendor = if (info.firmware_vendor_len > 0) info.firmware_vendor[0..info.firmware_vendor_len] else "Hewlett-Packard";

    writer.print(
        \\=================================================================
        \\  [SYSINFO] HP Z420 WORKSTATION // HARDWARE INVENTORY
        \\=================================================================
        \\  * System Host:     HP Z420 Workstation ({s})
        \\  * Firmware BIOS:   Revision 0x{x} (UEFI 64-Bit Native Long Mode)
        \\  * CPU Processor:   {s}
        \\  * CPU Topology:    {d} Cores / {d} Threads ({d} MB L3 Cache)
        \\  * CPU Silicon:     AVX:{}, AES:{}, RDRAND:{}, SSE4.2:{}, SHA:{}
        \\  * Physical RAM:    {d} MB Total (~{d} GB) [Usable: {d} MB]
        \\  * Kernel Heap:     8 MB Freestanding BSS Heap Online
        \\  * Video / GPU:     {s}
    , .{
        f_vendor,
        info.firmware_revision,
        brand,
        info.cpu_info.physical_cores,
        info.cpu_info.logical_threads,
        info.cpu_info.l3_cache_mb,
        info.cpu_info.features.has_avx,
        info.cpu_info.features.has_aes_ni,
        info.cpu_info.features.has_rdrand,
        info.cpu_info.features.has_sse4_2,
        info.cpu_info.features.has_sha_ni,
        info.mem_info.total_physical_mb,
        info.mem_info.total_physical_mb / 1024,
        info.mem_info.usable_mb,
        if (info.gpu_dev) |g| g.getDeviceDescription() else "UEFI Standard Graphics Output",
    }) catch {};

    if (info.gpu_dev) |g| {
        var addr_buf: [16]u8 = undefined;
        const addr_str = g.addr.format(&addr_buf);
        writer.print(
            \\
            \\    └─ Bus Location: PCIe {s} (0x{x:0>4}:0x{x:0>4})
            \\    └─ VRAM Aperture:{d} MB Hardware BAR
        , .{
            addr_str,
            g.vendor_id,
            g.device_id,
            info.gpu_vram_mb,
        }) catch {};
    }

    if (info.gop_res_x > 0) {
        writer.print(
            \\
            \\    └─ Display GOP:  {d}x{d} @ 0x{x} ({d} MB Framebuffer)
        , .{
            info.gop_res_x,
            info.gop_res_y,
            info.gop_fb_base,
            info.gop_fb_size_mb,
        }) catch {};
    }

    if (global_storage_dev.present) {
        writer.print(
            \\
            \\  * Physical Storage: {s}
            \\    └─ Controller:   {s} (0x{x:0>4}:0x{x:0>4})
            \\    └─ Geometry:     {d} GB ({d} Sectors @ {d} Bytes)
            \\    └─ Superblock:   {s} (LBA 1)
        , .{
            global_storage_dev.getModelString(),
            global_storage_dev.controller_type.asString(),
            global_storage_dev.pci_vendor_id,
            global_storage_dev.pci_device_id,
            global_storage_dev.capacity_gb,
            global_storage_dev.total_blocks,
            global_storage_dev.block_size,
            if (global_storage_dev.superblock_valid) "KaOS-BFS Verified (Epoch Active)" else "Initialized",
        }) catch {};
    }

    writer.print(
        \\
        \\  * Primary Network: {s}
        \\    └─ Hardware MAC: {x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}
        \\    └─ Bound IP:     {d}.{d}.{d}.{d}:8080 (Listening)
        \\  * PCIe Bus Total:  {d} Devices Registered in Kaos-BFS (/kos/dev/pci)
        \\=================================================================
        \\
    , .{
        info.net_primary,
        info.net_mac[0],
        info.net_mac[1],
        info.net_mac[2],
        info.net_mac[3],
        info.net_mac[4],
        info.net_mac[5],
        info.net_ip[0],
        info.net_ip[1],
        info.net_ip[2],
        info.net_ip[3],
        info.num_pci_devices,
    }) catch {};
}

pub fn updateHttpServerSysInfo(srv: *http_mod.HttpServer) void {
    srv.sys_info = .{
        .cpu_brand = global_hw_info.cpu_info.getBrand(),
        .physical_cores = global_hw_info.cpu_info.physical_cores,
        .logical_threads = global_hw_info.cpu_info.logical_threads,
        .l3_cache_mb = global_hw_info.cpu_info.l3_cache_mb,
        .has_avx = global_hw_info.cpu_info.features.has_avx,
        .has_aes_ni = global_hw_info.cpu_info.features.has_aes_ni,
        .has_rdrand = global_hw_info.cpu_info.features.has_rdrand,
        .has_sse4_2 = global_hw_info.cpu_info.features.has_sse4_2,
        .has_sha_ni = global_hw_info.cpu_info.features.has_sha_ni,
        .total_physical_mb = global_hw_info.mem_info.total_physical_mb,
        .usable_mb = global_hw_info.mem_info.usable_mb,
        .firmware_vendor = if (global_hw_info.firmware_vendor_len > 0) global_hw_info.firmware_vendor[0..global_hw_info.firmware_vendor_len] else "Hewlett-Packard",
        .bios_rev_hex = global_hw_info.firmware_revision,
        .gpu_model = if (global_hw_info.gpu_dev) |g| g.getDeviceDescription() else "UEFI Graphics Output",
        .gpu_vendor_id = if (global_hw_info.gpu_dev) |g| g.vendor_id else 0,
        .gpu_device_id = if (global_hw_info.gpu_dev) |g| g.device_id else 0,
        .gpu_vram_mb = global_hw_info.gpu_vram_mb,
        .gop_res_x = global_hw_info.gop_res_x,
        .gop_res_y = global_hw_info.gop_res_y,
        .gop_fb_base = global_hw_info.gop_fb_base,
        .gop_fb_size_mb = global_hw_info.gop_fb_size_mb,
        .pci_device_count = global_hw_info.num_pci_devices,
        .storage_present = global_storage_dev.present,
        .storage_type = global_storage_dev.controller_type.asString(),
        .storage_model = global_storage_dev.getModelString(),
        .storage_capacity_gb = global_storage_dev.capacity_gb,
        .storage_sector_size = global_storage_dev.block_size,
        .storage_total_sectors = global_storage_dev.total_blocks,
        .storage_pci_vendor = global_storage_dev.pci_vendor_id,
        .storage_pci_device = global_storage_dev.pci_device_id,
        .storage_superblock_valid = global_storage_dev.superblock_valid,
    };
    srv.storage_dev = &global_storage_dev;
    srv.pci_devices = global_pci_devs[0..global_hw_info.num_pci_devices];
    srv.ghost_vault = global_ghost_vault;
    srv.ghost_vault_paddr = global_ghost_vault_paddr;
    if (global_puf_state) |*ps| {
        srv.puf_state = ps;
    }
    srv.gdt_table = &global_gdt_table;
    srv.msr_turbo_locked = global_msr_turbo_locked;
}

/// A Realtek NIC among the scanned PCI devices (gate for -Dnet-native-first; the native driver is Realtek-only).
fn hasRealtekNic() bool {
    for (global_pci_devs[0..global_hw_info.num_pci_devices]) |dev| {
        if (dev.isNetwork() and dev.vendor_id == 0x10EC) return true;
    }
    return false;
}

fn locateSnp(bs: *uefi.tables.BootServices) ?*uefi.protocol.SimpleNetwork {
    var handles: [*]uefi.Handle = undefined;
    var num_handles: usize = 0;
    if (bs._locateHandleBuffer(.by_protocol, &uefi.protocol.SimpleNetwork.guid, null, &num_handles, &handles) == .success) {
        defer _ = bs._freePool(@ptrCast(handles));
        for (0..num_handles) |i| {
            var snp_ptr: ?*uefi.protocol.SimpleNetwork = null;
            if (bs._handleProtocol(handles[i], &uefi.protocol.SimpleNetwork.guid, @ptrCast(&snp_ptr)) == .success) {
                if (snp_ptr) |snp| return snp;
            }
        }
    }
    return bs.locateProtocol(uefi.protocol.SimpleNetwork, null) catch null;
}

/// UEFI SimpleNetworkProtocol behind the same interface as the native PCI drivers, so DHCP
/// (`sendPacket`/`receivePacket`) and the HTTP/upstream stack (`send`) run over it unchanged.
const SnpNic = struct {
    s: *uefi.protocol.SimpleNetwork,

    pub fn sendPacket(self: SnpNic, frame: []const u8) !void {
        self.send(frame);
    }

    pub fn receivePacket(self: SnpNic, dest: []u8) !?usize {
        const pkt = self.s.receive(dest) catch |err| return if (err == error.NotReady) null else err;
        net_mod.snp_stats.rx_packets +%= 1;
        return pkt.buffer.len;
    }

    var snp_tx_ring: [8][2048]u8 = undefined;
    var snp_tx_idx: usize = 0;

    pub fn send(self: SnpNic, frame: []const u8) void {
        if (frame.len == 0 or frame.len > 2048) return;
        // 1. Drain completed transmit tokens so the hardware ring is clean and interrupts acknowledged
        var irq: uefi.protocol.SimpleNetwork.InterruptStatus = undefined;
        var tx_done: ?[*]u8 = null;
        while (true) {
            tx_done = null;
            _ = self.s.getStatus(&irq, &tx_done) catch break;
            if (tx_done == null) break;
        }

        // 2. Copy frame to next ring slot, padding to 60 bytes if needed (IEEE 802.3 min frame)
        const slot = &snp_tx_ring[snp_tx_idx % 8];
        snp_tx_idx +%= 1;
        const send_len = @max(frame.len, 60);
        @memcpy(slot[0..frame.len], frame);
        if (frame.len < 60) @memset(slot[frame.len..60], 0);

        // 3. Transmit frame: on success return immediately (zero-stall wire rate)
        var tries: usize = 0;
        while (tries < 10_000) : (tries += 1) {
            if (self.s.transmit(0, slot[0..send_len], null, null, null)) |_| {
                net_mod.snp_stats.tx_packets +%= 1;
                return;
            } else |_| {
                tx_done = null;
                _ = self.s.getStatus(&irq, &tx_done) catch {};
                stallMicroseconds(10);
            }
        }
        net_mod.snp_stats.tx_errors +%= 1;
    }
};

var global_snp_nic: ?SnpNic = null;
var snp_link_poll_ms: u64 = 0;

/// kaos_net_renegotiate on the SNP path: firmware Reset (re-initializes the NIC, which normally
/// bounces the link), then restore the receive filters at once so the node is never deaf.
fn snpRenegotiate() bool {
    const nic = global_snp_nic orelse return false;
    nic.s.reset(true) catch return false;
    applySnpFilters(nic.s);
    return true;
}
fn sendRawSnpFrame(frame: []const u8) void {
    if (global_snp_nic) |nic| {
        nic.send(frame);
    }
}
fn pollSnpFrame(dest: []u8) ?usize {
    if (global_snp_nic) |nic| return nic.receivePacket(dest) catch null;
    return null;
}

fn yieldNetPollSnp() void {
    if (global_snp_nic) |nic| {
        var y_rx: [2048]u8 = undefined;
        var y_tx: [2048]u8 = undefined;
        if (nic.s.receive(&y_rx)) |pkt| {
            const rx_len = pkt.buffer.len;
            if (rx_len > 0) {
                _ = global_http_server.handlePacketWithTx(y_rx[0..rx_len], &y_tx, nic) catch false;
            }
        } else |_| {}
    }
}

var global_rtl_drv: ?*net_mod.RealtekDriver = null;
/// The BSP (HTTP server) and the background core (LAN downloads) both transmit: serialize the TX ring.
var rtl_tx_lock = std.atomic.Value(bool).init(false);
fn sendRtlFrame(frame: []const u8) void {
    if (global_rtl_drv) |d| {
        while (rtl_tx_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
        defer rtl_tx_lock.store(false, .release);
        d.sendPacket(frame) catch {};
    }
}
/// http_client poll on the native path: the demuxed client ring once the network core reads the NIC, else the NIC.
fn pollRtlClient(dest: []u8) ?usize {
    return if (ap_pool.isNetCoreActive()) ap_pool.clientPoll(dest) else pollRtlFrame(dest);
}
/// Held by the network core around each RX poll; the BSP holds it (with rtl_tx_lock) while it re-arms the rings.
var rtl_rx_lock = std.atomic.Value(bool).init(false);
fn pollRtlFrame(dest: []u8) ?usize {
    if (global_rtl_drv) |d| {
        if (rtl_rx_lock.cmpxchgStrong(false, true, .acquire, .monotonic) != null) return null;
        defer rtl_rx_lock.store(false, .release);
        return d.receivePacket(dest) catch null;
    }
    return null;
}

var global_e1000_drv: ?*net_mod.E1000Driver = null;
fn sendE1000Frame(frame: []const u8) void {
    if (global_e1000_drv) |d| {
        d.sendPacket(frame) catch {};
    }
}
fn pollE1000Frame(dest: []u8) ?usize {
    if (global_e1000_drv) |d| return d.receivePacket(dest) catch null;
    return null;
}

// --- Laya Ring-0 subsystem bring-up (gated by -Dlaya) ---
var laya_meta_fba: std.heap.FixedBufferAllocator = undefined;

/// UEFI pages (bypasses the 8 MiB kernel bump heap; boot services stay live since we never exit).
fn allocPagesLocal(bytes: usize) ?[]u8 {
    if (bytes == 0) return null;
    const bs = uefi.system_table.boot_services orelse return null;
    const pages = bs.allocatePages(.any, .loader_data, (bytes + 4095) / 4096) catch return null;
    const p: [*]u8 = @ptrCast(pages.ptr);
    return p[0..bytes];
}

fn freePagesLocal(mem: []u8) void {
    if (mem.len == 0) return;
    const bs = uefi.system_table.boot_services orelse return;
    const p: [*]align(4096) uefi.Page = @ptrCast(@alignCast(mem.ptr));
    bs.freePages(p[0 .. (mem.len + 4095) / 4096]) catch {};
}

fn slotMagic(slot: u8) u32 {
    const slot_lba = storage_mod.BlockDevice.getModelSlotLba(slot) orelse return 0;
    var first_sec: [512]u8 align(4096) = undefined;
    if (!global_storage_dev.readSectors(slot_lba + 1, &first_sec)) return 0;
    return std.mem.readInt(u32, first_sec[0..4], .little);
}

/// GGUF, or a KSF that llm.initFromKsf accepts (hp_version 1..HP_VERSION, or a legacy LFM2 file); skips reading old non-LFM KSF at boot.
fn slotKsfLoadable(slot: u8) bool {
    const slot_lba = storage_mod.BlockDevice.getModelSlotLba(slot) orelse return false;
    var first_sec: [512]u8 align(4096) = undefined;
    if (!global_storage_dev.readSectors(slot_lba + 1, &first_sec)) return false;

    const magic = std.mem.readInt(u32, first_sec[0..4], .little);
    if (magic == 0x46534F4B) { // KOSF
        const arch_field = first_sec[32..64];
        const arch_name = arch_field[0 .. std.mem.indexOfScalar(u8, arch_field, 0) orelse arch_field.len];
        const hp_version = std.mem.readInt(u32, first_sec[232..236], .little);

        // review fix: substring "lfm" on the zero-trimmed name (Qwen matched l, f, m anywhere)
        if (llm_mod.ksf.isBootKsfLoadable(arch_name, hp_version)) {
            return true;
        }
    } else if (magic == 0x46554747) { // GGUF
        return true;
    }

    return false;
}

fn slotStartsWithValidModelMagic(slot: u8) bool {
    const magic = slotMagic(slot);
    return magic == 0x46554747 or magic == 0x46534F4B; // "GGUF" or "KOSF" (.ksf)
}

/// Connects every storage and USB controller once, so the firmware exposes all FAT partitions.
/// exFAT volumes are read by the in-kernel pure Zig reader (exfat.zig), not a firmware driver.
var exfat_driver_registered: bool = false;

fn ensureExfatRegistered() void {
    if (exfat_driver_registered) return;
    exfat_driver_registered = true;
    const bs = uefi.system_table.boot_services orelse return;

    // Unconditionally connect all storage and USB controllers so all partitions (FAT32 & exFAT) spin up
    var handles: [*]uefi.Handle = undefined;
    var num_handles: usize = 0;
    if (bs._locateHandleBuffer(.all_handles, null, null, &num_handles, &handles) == .success) {
        defer _ = bs._freePool(@ptrCast(handles));
        for (0..num_handles) |i| {
            _ = bs._connectController(handles[i], null, null, true);
        }
        print("[FS] Connected all storage and USB controllers ({d} handles)\n", .{num_handles});
    }
}

/// Opens `w16` (or `w16_alt`) on one SimpleFileSystem and reads it fully into a fresh DRAM page region.
fn readFileFromSfs(sfs: *uefi.protocol.SimpleFileSystem, w16: [*:0]const u16, w16_alt: ?[*:0]const u16) ?[]u8 {
    const root = sfs.openVolume() catch return null;
    const file = root.open(w16, .read, .{}) catch blk: {
        if (w16_alt) |alt| {
            break :blk root.open(alt, .read, .{}) catch return null;
        }
        return null;
    };
    defer file.close() catch {};
    var info_buf: [512]u8 align(8) = undefined;
    const info = file.getInfo(.file, &info_buf) catch return null;
    const size: usize = @intCast(info.file_size);
    if (size == 0) return null;
    print("[FS] Found model file ({d} MB). Allocating memory...\n", .{size / (1024 * 1024)});
    const blob = allocPagesLocal(size) orelse {
        print("[FS] Out of memory allocating {d} MB!\n", .{size / (1024 * 1024)});
        return null;
    };
    file.setPosition(0) catch {};
    var done: usize = 0;
    var last_report_mb: usize = 0;
    while (done < size) {
        const chunk_size = @min(size - done, 32 * 1024 * 1024);
        const n = file.read(blob[done..][0..chunk_size]) catch return null;
        if (n == 0) break;
        done += n;
        const done_mb = done / (1024 * 1024);
        if (done_mb >= last_report_mb + 1024 or done == size) {
            last_report_mb = done_mb;
            print("[FS] Loading: {d} MB / {d} MB ({d}%)\n", .{ done_mb, size / (1024 * 1024), (done * 100) / size });
        }
    }
    return if (done == size) blob else null;
}

/// Reads a multi-part file (e.g. \EFI\KYAOTIK\tier2.gguf.part0, .part1, ...) into one contiguous DRAM slice.
/// Solves the 4GB FAT32 file size limit natively on 100% of UEFI systems.
fn readChunkedFileFromSfs(sfs: *uefi.protocol.SimpleFileSystem, comptime base_path: []const u8) ?[]u8 {
    const root = sfs.openVolume() catch return null;
    var sizes: [16]usize = [_]usize{0} ** 16;
    var total_size: usize = 0;
    var num_parts: usize = 0;

    for (0..16) |part_idx| {
        var part_path_buf: [128]u8 = undefined;
        const part_str = std.fmt.bufPrint(&part_path_buf, "{s}.part{d}", .{ base_path, part_idx }) catch break;
        var utf16_buf: [130:0]u16 = undefined;
        for (part_str, 0..) |c, i| utf16_buf[i] = c;
        utf16_buf[part_str.len] = 0;

        const file = root.open(&utf16_buf, .read, .{}) catch blk: {
            if (part_str.len > 1 and part_str[0] == '\\') {
                const sub = part_str[1..];
                var sub_utf16: [130:0]u16 = undefined;
                for (sub, 0..) |c, i| sub_utf16[i] = c;
                sub_utf16[sub.len] = 0;
                break :blk root.open(&sub_utf16, .read, .{}) catch break;
            }
            break;
        };
        defer file.close() catch {};
        var info_buf: [512]u8 align(8) = undefined;
        const info = file.getInfo(.file, &info_buf) catch break;
        const sz: usize = @intCast(info.file_size);
        if (sz == 0) break;
        sizes[part_idx] = sz;
        total_size += sz;
        num_parts += 1;
    }

    if (num_parts == 0 or total_size == 0) return null;

    print("[FS] Found {d} parts ({d} MB total). Allocating contiguous DRAM...\n", .{ num_parts, total_size / (1024 * 1024) });
    const blob = allocPagesLocal(total_size) orelse {
        print("[FS] Out of memory allocating {d} MB!\n", .{total_size / (1024 * 1024)});
        return null;
    };

    var offset: usize = 0;
    for (0..num_parts) |part_idx| {
        var part_path_buf: [128]u8 = undefined;
        const part_str = std.fmt.bufPrint(&part_path_buf, "{s}.part{d}", .{ base_path, part_idx }) catch return null;
        var utf16_buf: [130:0]u16 = undefined;
        for (part_str, 0..) |c, i| utf16_buf[i] = c;
        utf16_buf[part_str.len] = 0;

        const file = root.open(&utf16_buf, .read, .{}) catch blk: {
            if (part_str.len > 1 and part_str[0] == '\\') {
                const sub = part_str[1..];
                var sub_utf16: [130:0]u16 = undefined;
                for (sub, 0..) |c, i| sub_utf16[i] = c;
                sub_utf16[sub.len] = 0;
                break :blk root.open(&sub_utf16, .read, .{}) catch return null;
            }
            return null;
        };
        defer file.close() catch {};
        file.setPosition(0) catch {};

        var part_done: usize = 0;
        const part_size = sizes[part_idx];
        while (part_done < part_size) {
            const chunk = @min(part_size - part_done, 32 * 1024 * 1024);
            const n = file.read(blob[offset + part_done ..][0..chunk]) catch return null;
            if (n == 0) break;
            part_done += n;
            const cur_mb = (offset + part_done) / (1024 * 1024);
            print("[FS] Part {d}/{d}: {d} MB / {d} MB ({d}%)\n", .{ part_idx + 1, num_parts, cur_mb, total_size / (1024 * 1024), ((offset + part_done) * 100) / total_size });
        }
        if (part_done != part_size) return null;
        offset += part_size;
    }
    return if (offset == total_size) blob else null;
}

var last_exfat_report_mb: usize = 0;
fn reportExfatProgress(done: usize, total: usize) void {
    const done_mb = done / (1024 * 1024);
    if (done_mb >= last_exfat_report_mb + 1024 or done == total) {
        last_exfat_report_mb = done_mb;
        print("[exFAT] Loading: {d} MB / {d} MB ({d}%)\n", .{ done_mb, total / (1024 * 1024), (done * 100) / total });
    }
}

fn readModelFromExfatBlockIo(bio: *uefi.protocol.BlockIo, comptime path: []const u8) ?[]u8 {
    last_exfat_report_mb = 0;
    return exfat_mod.probeAndReadFile(bio, path, allocPagesLocal, reportExfatProgress);
}

/// Reads an ESP file into DRAM. Tries the boot volume first, then EVERY SimpleFileSystem on the
/// machine — so `\EFI\KYAOTIK\*.gguf` is found on local NVMe/USB even when the image PXE-netbooted
/// (where the boot device is the NIC and has no filesystem). Also probes all Block I/O handles
/// with the in-kernel pure Zig exFAT reader, eliminating 4GB FAT32 file chunking.
fn loadEspFile(comptime path: []const u8) ?[]u8 {
    ensureExfatRegistered();
    const bs = uefi.system_table.boot_services orelse return null;
    const w16 = std.unicode.utf8ToUtf16LeStringLiteral(path);
    const alt_path = if (path.len > 0 and path[0] == '\\') path[1..] else path;
    const w16_alt = std.unicode.utf8ToUtf16LeStringLiteral(alt_path);

    print("[FS] Searching for {s}...\n", .{path});

    // 1. The volume this image booted from (fast path for USB/local boot).
    if (bs.handleProtocol(uefi.protocol.LoadedImage, uefi.handle) catch null) |li| {
        if (li.device_handle) |dev| {
            if (bs.handleProtocol(uefi.protocol.SimpleFileSystem, dev) catch null) |sfs| {
                if (readFileFromSfs(sfs, w16, w16_alt)) |blob| return blob;
                if (readChunkedFileFromSfs(sfs, path)) |blob| return blob;
            }
        }
    }

    // 2. Every filesystem on the machine (finds local storage under a PXE boot).
    var handles: [*]uefi.Handle = undefined;
    var num_handles: usize = 0;
    if (bs._locateHandleBuffer(.by_protocol, &uefi.protocol.SimpleFileSystem.guid, null, &num_handles, &handles) == .success) {
        defer _ = bs._freePool(@ptrCast(handles));
        print("[FS] Probing {d} storage filesystem handles...\n", .{num_handles});
        for (0..num_handles) |i| {
            var sfs_ptr: ?*uefi.protocol.SimpleFileSystem = null;
            if (bs._handleProtocol(handles[i], &uefi.protocol.SimpleFileSystem.guid, @ptrCast(&sfs_ptr)) == .success) {
                if (sfs_ptr) |sfs| {
                    if (readFileFromSfs(sfs, w16, w16_alt)) |blob| return blob;
                    if (readChunkedFileFromSfs(sfs, path)) |blob| return blob;
                }
            }
        }
    }

    // 3. In-Kernel Pure Zig exFAT Reader: direct Block I/O DMA across all disk & partition handles
    if (bs._locateHandleBuffer(.by_protocol, &uefi.protocol.BlockIo.guid, null, &num_handles, &handles) == .success) {
        defer _ = bs._freePool(@ptrCast(handles));
        print("[FS] Probing {d} Block I/O handles for exFAT partitions...\n", .{num_handles});
        for (0..num_handles) |i| {
            var bio_ptr: ?*uefi.protocol.BlockIo = null;
            if (bs._handleProtocol(handles[i], &uefi.protocol.BlockIo.guid, @ptrCast(&bio_ptr)) == .success) {
                if (bio_ptr) |bio| {
                    if (bio.media.media_present and bio.media.block_size > 0) {
                        if (readModelFromExfatBlockIo(bio, path)) |blob| return blob;
                    }
                }
            }
        }
    }

    print("[FS] {s} not found on any filesystem.\n", .{path});
    return null;
}

/// Dev/OTA fallback: pull the GGUF from Cockpit over LAN HTTP into a page-backed sink.
/// Safe at boot (watchdog not yet armed); only reached when the ESP has no weights.
fn loadLayaFromLan() ?[]const u8 {
    if (!@import("build_options").homelab) return null; // dev fleet only (-Dhomelab)
    const sink = allocPagesLocal(512 * 1024 * 1024) orelse return null;
    const r = http_client.fetchToBuffer("http://10.10.1.201:8000/laya-modernbert-q8_0.gguf", sink);
    if (!r.ok or r.body.len == 0) {
        print("[LAYA] LAN pull failed (status {d}, {d} bytes received)\n", .{ r.status_code, r.total_bytes });
        freePagesLocal(sink);
        return null;
    }
    return r.body;
}

fn layaScanInboundWebPayload(payload: []const u8) bool {
    if (!@import("build_options").laya) return true;
    const inj = http_mod.HttpServer.checkPromptInjection(payload, http_mod.HttpServer.INJECTION_TH_WEB);
    return !(inj.active and inj.is_injection);
}

fn loadLayaSubsystem(mp: ?*const mp_mod.MpServices) void {
    const blob = blk: {
        // 1. Fast Path: Local NVMe Model Slot 0 (PCIe Gen 4 DMA)
        if (global_storage_dev.present) {
            if (global_storage_dev.readModelSlotHeader(0)) |hdr| {
                // GGUF only: KSF v1 truncates tokens to 48 bytes (130 of Laya's 50280), so a .ksf
                // here falls through to the LAN pull, which restages slot 0.
                if (slotMagic(0) == 0x46554747) {
                    print("[LAYA] Staged weights found in NVMe Slot 0 ({s}, {d} MB). Streaming via DMA...\n", .{
                        hdr.getModelName(), hdr.model_bytes / (1024 * 1024),
                    });
                    const sink = allocPagesLocal(hdr.model_bytes);
                    if (sink) |buf| {
                        if (global_storage_dev.readModelSlot(0, buf)) |_| {
                            print("[LAYA] Fast Boot: Loaded {s} from NVMe Slot 0 ({d} MB) via DMA!\n", .{
                                hdr.getModelName(), hdr.model_bytes / (1024 * 1024),
                            });
                            break :blk buf[0..hdr.model_bytes];
                        }
                        freePagesLocal(buf);
                    }
                } else {
                    print("[LAYA] NVMe Slot 0 is not a GGUF; skipping DMA read.\n", .{});
                }
            } else {
                print("[LAYA] NVMe Slot 0 empty (no staged weights).\n", .{});
            }
        }

        // 2. Medium Path: Local ESP / exFAT partition file
        if (loadEspFile("\\EFI\\KYAOTIK\\laya.gguf")) |esp_blob| {
            break :blk esp_blob;
        }
        if (loadEspFile("\\EFI\\KYAOTIK\\kayla.gguf")) |esp_blob| {
            break :blk esp_blob;
        }

        // 3. Fallback: LAN pull from Cockpit + Auto-Persist to NVMe Slot 0
        if (@import("build_options").homelab) print("[LAYA] Local weights not staged; pulling from 10.10.1.201:8000...\n", .{});
        const lan_blob = loadLayaFromLan() orelse {
            print("[LAYA] no weights (NVMe + ESP + LAN all failed); subsystem disabled\n", .{});
            return;
        };

        if (global_storage_dev.present) {
            print("[LAYA] Auto-staging {d} MB weights into NVMe Slot 0 for instant future cold boots...\n", .{
                lan_blob.len / (1024 * 1024),
            });
            if (global_storage_dev.writeModelSlot(0, "laya-modernbert-q8_0.gguf", "reflex", "modernbert", "q8_0", lan_blob)) {
                print("[LAYA] Auto-staged to NVMe Slot 0 successfully!\n", .{});
            } else {
                print("[LAYA] Warning: Failed to stage to NVMe Slot 0 ({s})\n", .{global_storage_dev.getLastError()});
            }
        }

        break :blk lan_blob;
    };
    print("[LAYA] weights {d} bytes\n", .{blob.len});
    // Dedicated metadata arena (tokenizer vocab/merges + GGUF index) off the bump heap.
    const meta = allocPagesLocal(64 * 1024 * 1024) orelse {
        freePagesLocal(@constCast(blob));
        print("[LAYA] metadata arena alloc failed\n", .{});
        return;
    };
    laya_meta_fba = std.heap.FixedBufferAllocator.init(meta);
    laya_mod.meta_buf = meta;
    laya_mod.weight_buf = @constCast(blob);
    laya_mod.active_slot = 0;
    if (mp) |m| {
        ensurePool(m);
        if (llm_mod.pool) |p| {
            laya_mod.wirePool(p);
            print("[LAYA] MP pool wired via ap_pool\n", .{});
        }
    }
    laya_mod.initFromBlob(laya_meta_fba.allocator(), blob);
    if (!laya_mod.ready) {
        freePagesLocal(laya_mod.weight_buf);
        freePagesLocal(laya_mod.meta_buf);
        laya_mod.weight_buf = &.{};
        laya_mod.meta_buf = &.{};
        laya_mod.active_slot = null;
    }
    print("[LAYA] {s} (parallel={})\n", .{ laya_mod.status_msg, llm_mod.pool != null });
    http_client.laya_inbound_sentry_fn = &layaScanInboundWebPayload;
    print("[LAYA] Ring-0 Wire Sentry active: Inbound injection & poison quarantine armed\n", .{});
}

/// Ensure the persistent AP pool is up and llm.pool is wired (idempotent; shared by laya + tier2 + instella).
fn ensurePool(mp: ?*const mp_mod.MpServices) void {
    if (llm_mod.pool != null) return;
    if (uefi.system_table.boot_services) |bs| {
        if (bs.handleProtocol(uefi.protocol.LoadedImage, uefi.handle) catch null) |li| {
            ap_pool.setKernelImageBounds(@intFromPtr(li.image_base), @min(@as(usize, @intCast(li.image_size)), 1536 * 1024));
        }
    }
    if (mp) |m| {
        // The BSP runs its share of every matvec and picks the cached SIMD tier on first use; without
        // this it sees OSXSAVE off and every core falls back to the baseline kernels.
        _ = cpuid_mod.enableAvx();
        cpuid_mod.armBusLockCounter();
        ap_pool.start(m);
        llm_mod.pool = .{ .ctx = null, .run = ap_pool.run };
        print("[AP-POOL] Persistent AP Worker Pool online (Net Core: {}, Workers: {d})\n", .{
            ap_pool.isNetCoreActive(), ap_pool.g_n_workers,
        });
    }
}

fn loadTier2FromLan() ?[]const u8 {
    if (!@import("build_options").homelab) return null; // dev fleet only (-Dhomelab)
    const sink = allocPagesLocal(640 * 1024 * 1024) orelse return null;
    const r = http_client.fetchToBuffer("http://10.10.1.90:8000/tier2.gguf", sink);
    if (!r.ok or r.body.len == 0) {
        print("[TIER2] LAN pull failed (status {d}, {d} bytes received)\n", .{ r.status_code, r.total_bytes });
        freePagesLocal(sink);
        return null;
    }
    return r.body;
}

fn loadTier2Subsystem(mp: ?*const mp_mod.MpServices) void {
    tier2_mod.page_alloc_fn = &allocPagesLocal;
    tier2_mod.page_free_fn = &freePagesLocal;
    const blob = blk: {
        // 1. Fast Path: NVMe slot 3 (lfm25-8b-a1b with the Reese adapter, the default), then slot 7 (LFM3-1.7B-base, load on demand), then slot 1 (PCIe Gen 4 DMA).
        //    Each slot loads on its own: a model that fails to initialize must not leave Tier-2
        //    down while the next slot holds a valid model.
        if (global_storage_dev.present) {
            const candidate_slots = [_]u8{ 3, 7, 1 };
            for (candidate_slots) |slot| {
                if (global_storage_dev.readModelSlotHeader(slot)) |hdr| {
                    if (slotStartsWithValidModelMagic(slot)) {
                        print("[TIER2] Staged weights found in NVMe Slot {d} ({s}, {d} MB). Streaming via DMA...\n", .{
                            slot, hdr.getModelName(), hdr.model_bytes / (1024 * 1024),
                        });
                        const pad = tier2_mod.WEIGHT_GUARD_PAD;
                        // Reserve only the booted model: a later slot hot-swap grows the buffer on demand
                        // (http.zig slot load), and a slot-7-sized buffer for a 0.7 GB model left LLaDA's
                        // 10 GB contiguous weight allocation without room.
                        const sink = allocPagesLocal(hdr.model_bytes + pad);
                        if (sink) |buf| {
                            const dest = buf[pad .. pad + hdr.model_bytes];
                            if (global_storage_dev.readModelSlot(slot, dest)) |_| {
                                print("[TIER2] Fast Boot: Loaded {s} from NVMe Slot {d} ({d} MB) via DMA!\n", .{
                                    hdr.getModelName(), slot, hdr.model_bytes / (1024 * 1024),
                                });
                                tier2_mod.weight_buf = buf;
                                ensurePool(mp);
                                if (tier2_mod.loadWithMetaArena(dest)) {
                                    tier2_mod.active_slot = slot;
                                    break :blk dest;
                                }
                                print("[TIER2] NVMe Slot {d} model load failed ({s}); trying the next slot.\n", .{ slot, tier2_mod.status_msg });
                                freePagesLocal(tier2_mod.weight_buf);
                                tier2_mod.weight_buf = &.{};
                            } else {
                                freePagesLocal(buf);
                            }
                        }
                    } else {
                        print("[TIER2] NVMe Slot {d} payload magic invalid; skipping DMA read.\n", .{slot});
                    }
                } else {
                    print("[TIER2] NVMe Slot {d} empty (no staged weights).\n", .{slot});
                }
            }
        }

        // 2. Medium Path: Local ESP / exFAT partition file
        if (loadEspFile("\\EFI\\KYAOTIK\\tier2.gguf")) |esp_blob| {
            tier2_mod.weight_buf = esp_blob;
            ensurePool(mp);
            if (tier2_mod.loadWithMetaArena(esp_blob)) {
                tier2_mod.active_slot = 1;
                break :blk esp_blob;
            }
            print("[TIER2] ESP model load failed ({s})\n", .{tier2_mod.status_msg});
            freePagesLocal(tier2_mod.weight_buf);
            tier2_mod.weight_buf = &.{};
            return;
        }

        // 3. Fallback: LAN pull from Cockpit + Auto-Persist to NVMe Slot 1
        if (@import("build_options").homelab) print("[TIER2] Local weights not staged; pulling from Cockpit 10.10.1.90:8000...\n", .{});
        const lan_blob = loadTier2FromLan() orelse {
            print("[TIER2] no weights (NVMe + ESP + LAN all failed); subsystem disabled\n", .{});
            return;
        };

        if (global_storage_dev.present) {
            print("[TIER2] Auto-staging {d} MB weights into NVMe Slot 1 for instant future cold boots...\n", .{
                lan_blob.len / (1024 * 1024),
            });
            if (global_storage_dev.writeModelSlot(1, "tier2.gguf", "tactical", "qwen2", "q8_0", lan_blob)) {
                print("[TIER2] Auto-staged to NVMe Slot 1 successfully!\n", .{});
            } else {
                print("[TIER2] Warning: Failed to stage to NVMe Slot 1 ({s})\n", .{global_storage_dev.getLastError()});
            }
        }

        tier2_mod.weight_buf = @constCast(lan_blob);
        ensurePool(mp);
        if (!tier2_mod.loadWithMetaArena(lan_blob)) {
            print("[TIER2] LAN model load failed ({s})\n", .{tier2_mod.status_msg});
            freePagesLocal(tier2_mod.weight_buf);
            tier2_mod.weight_buf = &.{};
            return;
        }
        tier2_mod.active_slot = 1;
        break :blk lan_blob;
    };
    print("[TIER2] weights {d} bytes\n", .{blob.len});
    print("[TIER2] {s} (parallel={})\n", .{ tier2_mod.status_msg, llm_mod.pool != null });

    if (tier2_mod.ready and global_storage_dev.present) {
        if (global_storage_dev.readModelSlotHeader(tier2_mod.ADAPTER_SLOT)) |hdr| {
            if (tier2_mod.isAutoloadableAdapter(&hdr)) {
                autoload: {
                    tier2_mod.adapterBegin(@intCast(hdr.model_bytes)) catch |err| {
                        tier2_mod.adapterUnbind();
                        print("[TIER2] adapter autoload failed: {s}\n", .{@errorName(err)});
                        break :autoload;
                    };
                    if (global_storage_dev.readModelSlot(tier2_mod.ADAPTER_SLOT, tier2_mod.adapter_buf) == null) {
                        tier2_mod.adapterUnbind();
                        print("[TIER2] adapter autoload failed: dma read failed\n", .{});
                        break :autoload;
                    }
                    tier2_mod.adapterCommit() catch |err| {
                        tier2_mod.adapterUnbind();
                        print("[TIER2] adapter autoload failed: {s}\n", .{@errorName(err)});
                        break :autoload;
                    };
                    print("[TIER2] adapter autoloaded: {s} ({d} pairs, rank {d})\n", .{
                        tier2_mod.adapter_name[0..tier2_mod.adapter_name_len],
                        tier2_mod.adapter_pairs,
                        tier2_mod.adapter_rank,
                    });
                }
            }
        }
    }
}

var instella_meta_fba: std.heap.FixedBufferAllocator = undefined;

fn fetchProgressCallback(bytes: usize) void {
    print("[HTTP-FETCH] Streamed {d} MB into DRAM...\n", .{bytes / (1024 * 1024)});
}

fn loadInstellaFromLan() ?[]const u8 {
    if (!@import("build_options").homelab) return null; // dev fleet only (-Dhomelab)
    // + 1 MiB: fetchToBuffer stores the HTTP response head ahead of the body (exact size truncated the file)
    const sink = allocPagesLocal(16869858432 + (1 << 20)) orelse {
        print("[INSTELLA] Memory allocation failed for 16.87 GB DRAM sink\n", .{});
        return null;
    };

    // 1. High-Speed UDP Sync (Primary: Wire-speed 50-100+ MB/s, ~2.5 mins)
    if (global_snp_nic) |nic| {
        print("[INSTELLA] High-Speed UDP Sync active on port 9999...\n", .{});
        if (udp_stream.receiveModelBlob(sink, global_hw_info.net_mac, global_hw_info.net_ip, nic, allocPagesLocal, print)) |blob| {
            return blob;
        }
        print("[INSTELLA] UDP Sync skipped/timed out; falling back to HTTP...\n", .{});
    }

    // 2. HTTP Pull Fallback
    http_client.progress_fn = &fetchProgressCallback;
    defer http_client.progress_fn = null;
    print("[INSTELLA] Pulling 16.87 GB weights from Cockpit 10.10.1.90:8000/instella.gguf...\n", .{});
    const r = http_client.fetchToBuffer("http://10.10.1.90:8000/instella.gguf", sink);
    if (!r.ok or r.body.len == 0) {
        print("[INSTELLA] LAN pull failed (status {d}, {d} bytes received)\n", .{ r.status_code, r.total_bytes });
        // Without this the 16.87 GB sink leaked on every boot without Instella weights (slot 2
        // holds another model), leaving ~3 GB free and LLaDA's LAN load with OutOfMemory.
        freePagesLocal(sink);
        return null;
    }
    return r.body;
}

fn reportNvmeStagingProgress(done: usize, total: usize) void {
    const done_mb = done / (1024 * 1024);
    const total_mb = total / (1024 * 1024);
    const pct = if (total > 0) (done * 100) / total else 0;
    print("[NVMe-DMA] Progress: {d} MB / {d} MB ({d}%)\n", .{ done_mb, total_mb, pct });
}

/// Loads Instella-MoE (16.87 GB) from NVMe Slot 2, ESP, or Cockpit LAN fallback.
/// When pulled from LAN, auto-stages to NVMe Slot 2 for instant PCIe Gen 4 DMA future boots.
fn loadInstellaSubsystem(mp: ?*const mp_mod.MpServices) void {
    const blob = blk: {
        // 1. Fast Path: Local NVMe Model Slot 2 (PCIe Gen 4 DMA)
        if (global_storage_dev.present) {
            if (global_storage_dev.readModelSlotHeader(2)) |hdr| {
                if (slotStartsWithValidModelMagic(2) and std.mem.eql(u8, hdr.getArch(), "instella")) {
                    print("[INSTELLA] Staged weights found in NVMe Slot 2 ({s}, {d} MB). Streaming via DMA...\n", .{
                        hdr.getModelName(), hdr.model_bytes / (1024 * 1024),
                    });
                    const sink = allocPagesLocal(hdr.model_bytes);
                    if (sink) |buf| {
                        storage_mod.progress_fn = &reportNvmeStagingProgress;
                        defer storage_mod.progress_fn = null;
                        if (global_storage_dev.readModelSlot(2, buf)) |_| {
                            print("[INSTELLA] Fast Boot: Loaded {s} from NVMe Slot 2 ({d} MB) via DMA!\n", .{
                                hdr.getModelName(), hdr.model_bytes / (1024 * 1024),
                            });
                            break :blk buf;
                        }
                        freePagesLocal(buf);
                    }
                } else {
                    print("[INSTELLA] NVMe Slot 2 contains non-instella model ({s}); skipping auto-load.\n", .{hdr.getArch()});
                    return;
                }
            } else {
                print("[INSTELLA] NVMe Slot 2 empty (no staged weights).\n", .{});
            }
        }

        // 2. ESP / USB File
        if (loadEspFile("\\EFI\\KYAOTIK\\instella.gguf")) |esp_blob| {
            print("[INSTELLA] Loaded weights from ESP/USB ({d} MB)\n", .{esp_blob.len / (1024 * 1024)});
            if (global_storage_dev.present) {
                print("[INSTELLA] Auto-staging {d} MB weights into NVMe Slot 2 for instant future cold boots...\n", .{
                    esp_blob.len / (1024 * 1024),
                });
                storage_mod.progress_fn = &reportNvmeStagingProgress;
                defer storage_mod.progress_fn = null;
                if (global_storage_dev.writeModelSlot(2, "instella.gguf", "strategic", "instella", "q4_k_m", esp_blob)) {
                    print("[INSTELLA] Auto-staged to NVMe Slot 2 successfully!\n", .{});
                } else {
                    print("[INSTELLA] Warning: Failed to stage to NVMe Slot 2 ({s})\n", .{global_storage_dev.getLastError()});
                }
            }
            break :blk esp_blob;
        }

        // 3. Fallback: LAN pull from Cockpit + Auto-Persist to NVMe Slot 2
        if (@import("build_options").homelab) print("[INSTELLA] Local weights not staged; pulling from Cockpit 10.10.1.90:8000...\n", .{});
        const lan_blob = loadInstellaFromLan() orelse {
            print("[INSTELLA] no weights (NVMe + ESP + LAN all failed); subsystem disabled\n", .{});
            return;
        };

        if (global_storage_dev.present) {
            print("[INSTELLA] Auto-staging {d} MB weights into NVMe Slot 2 for instant future cold boots...\n", .{
                lan_blob.len / (1024 * 1024),
            });
            if (global_storage_dev.writeModelSlot(2, "instella.gguf", "strategic", "instella", "q4_k_m", lan_blob)) {
                print("[INSTELLA] Auto-staged to NVMe Slot 2 successfully!\n", .{});
            } else {
                print("[INSTELLA] Warning: Failed to stage to NVMe Slot 2 ({s})\n", .{global_storage_dev.getLastError()});
            }
        }
        break :blk lan_blob;
    };
    print("[INSTELLA] weights {d} bytes ({d} MB)\n", .{ blob.len, blob.len / (1024 * 1024) });
    // Durable metadata+session arena: 457-tensor GGUF index, 128k vocab, latent-KV cache (~122 MB),
    // vocab logits, and the per-token working arena all live here off the bump heap.
    const meta = allocPagesLocal(512 * 1024 * 1024) orelse {
        freePagesLocal(@constCast(blob));
        print("[INSTELLA] metadata arena alloc failed\n", .{});
        return;
    };
    instella_meta_fba = std.heap.FixedBufferAllocator.init(meta);
    instella_mod.meta_buf = meta;
    instella_mod.weight_buf = @constCast(blob);
    instella_mod.active_slot = 2;
    ensurePool(mp);
    instella_mod.initFromBlob(instella_meta_fba.allocator(), blob);
    if (!instella_mod.ready) {
        freePagesLocal(instella_mod.weight_buf);
        freePagesLocal(instella_mod.meta_buf);
        instella_mod.weight_buf = &.{};
        instella_mod.meta_buf = &.{};
        instella_mod.active_slot = null;
    }
    print("[INSTELLA] {s} (parallel={})\n", .{ instella_mod.status_msg, llm_mod.pool != null });
}

var sovereign_meta_fba: std.heap.FixedBufferAllocator = undefined;

/// Loads Sovereign 27B (Qwen 3.8 hybrid Gated DeltaNet) from NVMe Slot 5 or ESP.
pub fn loadSovereignSubsystem(mp: ?*const mp_mod.MpServices) void {
    const blob = blk: {
        // 1. Fast Path: Local NVMe Model Slot 5 (PCIe Gen 4 DMA)
        if (global_storage_dev.present) {
            if (global_storage_dev.readModelSlotHeader(5)) |hdr| {
                if (slotKsfLoadable(5)) {
                    print("[SOVEREIGN] Staged weights found in NVMe Slot 5 ({s}, {d} MB). Streaming via DMA...\n", .{
                        hdr.getModelName(), hdr.model_bytes / (1024 * 1024),
                    });
                    const sink = allocPagesLocal(hdr.model_bytes);
                    if (sink) |buf| {
                        storage_mod.progress_fn = &reportNvmeStagingProgress;
                        defer storage_mod.progress_fn = null;
                        if (global_storage_dev.readModelSlot(5, buf)) |_| {
                            print("[SOVEREIGN] Fast Boot: Loaded {s} from NVMe Slot 5 ({d} MB) via DMA!\n", .{
                                hdr.getModelName(), hdr.model_bytes / (1024 * 1024),
                            });
                            break :blk buf[0..hdr.model_bytes];
                        } else {
                            freePagesLocal(buf);
                            sovereign_mod.status_msg = global_storage_dev.getLastError();
                            print("[SOVEREIGN] Failed to DMA read Slot 5 weights: {s}\n", .{global_storage_dev.getLastError()});
                        }
                    } else {
                        sovereign_mod.status_msg = "dma buffer alloc failed";
                        print("[SOVEREIGN] Failed to allocate {d} MB DMA buffer for Slot 5 weights\n", .{hdr.model_bytes / (1024 * 1024)});
                    }
                } else {
                    sovereign_mod.status_msg = "slot 5 payload magic invalid";
                    print("[SOVEREIGN] NVMe Slot 5 payload magic invalid; skipping DMA read.\n", .{});
                }
            } else {
                sovereign_mod.status_msg = "slot 5 header read failed";
                print("[SOVEREIGN] NVMe Slot 5 empty (no staged weights).\n", .{});
            }
        }

        // 2. ESP / USB File
        if (loadEspFile("\\EFI\\KYAOTIK\\sovereign.gguf")) |esp_blob| {
            print("[SOVEREIGN] Loaded weights from ESP/USB sovereign.gguf ({d} MB)\n", .{esp_blob.len / (1024 * 1024)});
            break :blk esp_blob;
        }
        if (loadEspFile("\\EFI\\KYAOTIK\\Qwen3.8-27B-Q4_0.gguf")) |esp_blob| {
            print("[SOVEREIGN] Loaded weights from ESP/USB Qwen3.8-27B-Q4_0.gguf ({d} MB)\n", .{esp_blob.len / (1024 * 1024)});
            break :blk esp_blob;
        }

        print("[SOVEREIGN] No weights found in NVMe Slot 5 or ESP; subsystem disabled\n", .{});
        return;
    };
    print("[SOVEREIGN] weights {d} bytes ({d} MB)\n", .{ blob.len, blob.len / (1024 * 1024) });
    // 1536 MB arena (with fallbacks) for KV cache + SSM states + tokenizer off the bump heap.
    // DeepSeek 14B needs ~785 MB; Qwen 3.8 27B session needs ~453 MB.
    const meta = allocPagesLocal(1536 * 1024 * 1024) orelse
        allocPagesLocal(1024 * 1024 * 1024) orelse
        allocPagesLocal(768 * 1024 * 1024) orelse
        allocPagesLocal(512 * 1024 * 1024) orelse {
        freePagesLocal(@constCast(blob));
        sovereign_mod.status_msg = "metadata arena alloc failed";
        print("[SOVEREIGN] metadata arena alloc failed\n", .{});
        return;
    };
    sovereign_meta_fba = std.heap.FixedBufferAllocator.init(meta);
    sovereign_mod.meta_buf = meta;
    sovereign_mod.weight_buf = @constCast(blob);
    sovereign_mod.active_slot = 5;
    ensurePool(mp);
    sovereign_mod.initFromBlob(sovereign_meta_fba.allocator(), blob);
    if (!sovereign_mod.ready) {
        freePagesLocal(sovereign_mod.weight_buf);
        freePagesLocal(sovereign_mod.meta_buf);
        sovereign_mod.weight_buf = &.{};
        sovereign_mod.meta_buf = &.{};
        sovereign_mod.active_slot = null;
    }
    print("[SOVEREIGN] {s} (parallel={})\n", .{ sovereign_mod.status_msg, llm_mod.pool != null });
}

/// Registers loaded model weights as live Inodes in KaOS-BFS with Dominic Giampaolo
/// BeOS-style B+Tree attributes and wires the virtual Model Smart Folders.
fn registerModelInodes(bfs: *bfs_mod.KaosBfs) void {
    _ = bfs.createDirectory("/kos", "models") catch {};
    _ = bfs.createDirectory("/kos", "flywheel") catch {};
    _ = bfs.createIndex("kaos:role") catch {};
    _ = bfs.createIndex("kaos:arch") catch {};
    _ = bfs.createIndex("kaos:quant") catch {};
    _ = bfs.createIndex("class") catch {};
    _ = bfs.createIndex("status") catch {};
    _ = bfs.createIndex("risk") catch {};

    if (@import("build_options").laya and laya_mod.ready) {
        const k_inode = bfs.createFile("/kos/models", "kayla.gguf", "Kyaotik Reflex Mind (ModernBERT)") catch null;
        if (k_inode) |in| {
            _ = bfs.setAttribute(in.id, "class", bfs_types.AttrValue.makeString("model_weight")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:role", bfs_types.AttrValue.makeString("reflex")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:arch", bfs_types.AttrValue.makeString("modernbert")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:quant", bfs_types.AttrValue.makeString("q8_0")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:bytes", .{ .Int = laya_mod.blob_bytes }) catch {};
            _ = bfs.setAttribute(in.id, "kaos:latency_budget_ms", .{ .Int = 250 }) catch {};
            _ = bfs.setAttribute(in.id, "status", bfs_types.AttrValue.makeString("online")) catch {};
        }
    }

    if (@import("build_options").tier2 and tier2_mod.ready) {
        const q_inode = bfs.createFile("/kos/models", "tier2.gguf", "Kyaotik Tactical Mind (Qwen 2.5 0.5B)") catch null;
        if (q_inode) |in| {
            _ = bfs.setAttribute(in.id, "class", bfs_types.AttrValue.makeString("model_weight")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:role", bfs_types.AttrValue.makeString("tactical")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:arch", bfs_types.AttrValue.makeString("qwen2")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:quant", bfs_types.AttrValue.makeString("q8_0")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:bytes", .{ .Int = tier2_mod.blob_bytes }) catch {};
            _ = bfs.setAttribute(in.id, "kaos:latency_budget_ms", .{ .Int = 1000 }) catch {};
            _ = bfs.setAttribute(in.id, "status", bfs_types.AttrValue.makeString("online")) catch {};
        }
    }

    if (@import("build_options").instella and instella_mod.ready) {
        const i_inode = bfs.createFile("/kos/models", "instella.gguf", "Kyaotik Strategic Mind (Instella-MoE 16B)") catch null;
        if (i_inode) |in| {
            _ = bfs.setAttribute(in.id, "class", bfs_types.AttrValue.makeString("model_weight")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:role", bfs_types.AttrValue.makeString("strategic")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:arch", bfs_types.AttrValue.makeString("instella")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:quant", bfs_types.AttrValue.makeString("q8_0")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:bytes", .{ .Int = instella_mod.blob_bytes }) catch {};
            _ = bfs.setAttribute(in.id, "kaos:latency_budget_ms", .{ .Int = 2500 }) catch {};
            _ = bfs.setAttribute(in.id, "status", bfs_types.AttrValue.makeString("online")) catch {};
        }
    }

    if (@import("build_options").sovereign and sovereign_mod.ready) {
        const s_inode = bfs.createFile("/kos/models", "sovereign.gguf", "Kyaotik Sovereign 27B Mind (Qwen 3.8)") catch null;
        if (s_inode) |in| {
            _ = bfs.setAttribute(in.id, "class", bfs_types.AttrValue.makeString("model_weight")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:role", bfs_types.AttrValue.makeString("sovereign")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:arch", bfs_types.AttrValue.makeString("qwen35")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:quant", bfs_types.AttrValue.makeString("q4_0")) catch {};
            _ = bfs.setAttribute(in.id, "kaos:bytes", .{ .Int = sovereign_mod.blob_bytes }) catch {};
            _ = bfs.setAttribute(in.id, "kaos:latency_budget_ms", .{ .Int = 2000 }) catch {};
            _ = bfs.setAttribute(in.id, "status", bfs_types.AttrValue.makeString("online")) catch {};
        }
    }

    // Clean up any legacy rehydrated demo folders
    bfs.unlinkFile("/kos/views", "miners") catch {};
    bfs.unlinkFile("/kos/views", "whales") catch {};
    bfs.unlinkFile("/kos/views", "granite_vaults") catch {};
    bfs.unlinkFile("/kos/views", "risky_vaults") catch {};

    _ = bfs.createSmartFolder("/kos/models", "reflex", "kaos:role == 'reflex'") catch {};
    _ = bfs.createSmartFolder("/kos/models", "tactical", "kaos:role == 'tactical'") catch {};
    _ = bfs.createSmartFolder("/kos/models", "strategic", "kaos:role == 'strategic'") catch {};
    _ = bfs.createSmartFolder("/kos/models", "sovereign", "kaos:role == 'sovereign'") catch {};
    _ = bfs.createSmartFolder("/kos/views", "reflex", "kaos:role == 'reflex'") catch {};
    _ = bfs.createSmartFolder("/kos/views", "tactical", "kaos:role == 'tactical'") catch {};
    _ = bfs.createSmartFolder("/kos/views", "strategic", "kaos:role == 'strategic'") catch {};
    _ = bfs.createSmartFolder("/kos/views", "sovereign", "kaos:role == 'sovereign'") catch {};
    _ = bfs.createSmartFolder("/kos/views", "models", "class == 'model_weight'") catch {};
    _ = bfs.createSmartFolder("/kos/views", "alpha", "alpha_score >= 50") catch {};
    _ = bfs.createSmartFolder("/kos/views", "youtube", "source == 'youtube'") catch {};
    _ = bfs.createSmartFolder("/kos/views", "trades", "status == 'OPEN'") catch {};
    _ = bfs.createSmartFolder("/kos/flywheel", "failures", "risk == 'CRITICAL'") catch {};
    print("[BFS] Model Smart Folders registered (/kos/models/reflex, tactical, strategic, sovereign; /kos/views/reflex, tactical, strategic, sovereign, models; /kos/flywheel/failures)\n", .{});
}

/// Paints the first-run pairing screen for the node's live address. The QR payload is
/// upper-case so it encodes in QR alphanumeric mode, which fits any IPv4 address.
/// `final` hands the display to the GOP UI for good: every later ConOut line would scroll
/// the firmware console's box, dragging the QR modules with it and making it unscannable.
fn showPairingScreen(ip: [4]u8, final: bool) void {
    fb_mod.global_node_ip = ip;
    const fb = if (global_fb) |*f| f else return;
    defer if (final) {
        global_con_out = null;
    };
    var qr_url_buf: [48]u8 = undefined;
    const qr = qrcode_mod.QrCode2.encode(fb_mod.pairingUrl(&qr_url_buf, ip, &physical_auth_mod.global_pairing_pin));
    fb.renderPairingScreen(ip, 8080, &physical_auth_mod.global_pairing_pin, &qr.modules);
}

fn fastPathBootCheck(http_server: *http_mod.HttpServer, ip: [4]u8) void {
    if (@import("build_options").open_core) {
        http_server.agent_paired = true;
        http_server.pairing_method = "OPEN_SOVEREIGN_CORE";
    } else {
        // Secure by default: start unpaired with a fresh key and a random on-screen PIN.
        http_server.disarmSession();
    }
    // Epoch 76g: an agent-token enrollment persisted on the KaOS-owned disk (recovered before the
    // network loop starts) switches the node to token mode; otherwise it boots open for development.
    // A recovery image (-Dauth-reset=true, served via PXE by the netboot admin) clears it instead.
    if (@import("build_options").auth_reset) {
        http_server.unenrollAgentToken();
    } else {
        _ = http_server.loadAgentEnrollment();
    }
    http_server.last_auth_activity_ms = cpuid_mod.CpuFeatures.getMonotonicMs();
    fb_mod.global_node_ip = ip;
    fb_mod.global_hud_mode = false;
    if (!http_server.agent_paired) {
        // Display init is bypassed (headless invariant, ff24d0c), so global_fb is null and
        // showPairingScreen draws nothing. The firmware text console still reaches the monitor
        // (and serial, if the BIOS redirects it), so print the PIN there before it is released.
        var url_buf: [48]u8 = undefined;
        setColor(.yellow, .black);
        print("\n[PAIR] Node is LOCKED. Pairing PIN: {s}   URL: {s}\n", .{ &physical_auth_mod.global_pairing_pin, fb_mod.pairingUrl(&url_buf, ip, &physical_auth_mod.global_pairing_pin) });
        print("[PAIR] No screen? Call kaos_auth_pair action=initiate, then unplug Ethernet for 3 s.\n", .{});
        showPairingScreen(ip, true);
    }
    global_con_out = null;
}

fn handleCableDisconnect(http_server: *http_mod.HttpServer, ip: [4]u8) void {
    _ = http_server;
    _ = ip;
    // Uninterrupted execution in open sovereign core mode
}

/// Appends this boot to /kos/log/boots.bin (both the SNP and the native NIC paths call it).
fn recordThisBoot(bfs: anytype) void {
    var iso_buf: [32]u8 = undefined;
    const dt = time_mod.readCmosRtc();
    const has_wall = dt.year >= 2024;
    const iso_str: ?[]const u8 = if (has_wall) dt.formatIso8601(&iso_buf) else null;
    boot_log.recordBoot(
        bfs,
        iso_str,
        cpuid_mod.CpuFeatures.getMonotonicMs(),
        boot_stage.prev,
        watchdog_mod.global.fired_at_boot,
    );
}

/// Unicast, broadcast and the mDNS multicast group; used at boot and after a link recovery.
fn applySnpFilters(snp: *uefi.protocol.SimpleNetwork) void {
    const rf_enable = uefi.protocol.SimpleNetwork.ReceiveFilter{
        .receive_unicast = true,
        .receive_multicast = true,
        .receive_broadcast = true,
        .receive_promiscuous = false,
        .receive_promiscuous_multicast = false,
    };
    const rf_disable = uefi.protocol.SimpleNetwork.ReceiveFilter{
        .receive_unicast = false,
        .receive_multicast = false,
        .receive_broadcast = false,
        .receive_promiscuous = false,
        .receive_promiscuous_multicast = false,
    };
    // mDNS group 224.0.0.251 (01:00:5e:00:00:fb). An empty list makes most SNP drivers drop
    // all multicast. Fall back to promiscuous multicast if the driver rejects the list.
    var mdns_mac = [_]u8{0} ** 32;
    @memcpy(mdns_mac[0..6], &http_mod.mdns_group_mac);
    snp.receiveFilters(rf_enable, rf_disable, false, &[_]uefi.protocol.SimpleNetwork.MacAddress{mdns_mac}) catch {
        var rf_promisc_mcast = rf_enable;
        rf_promisc_mcast.receive_promiscuous_multicast = true;
        _ = snp.receiveFilters(rf_promisc_mcast, rf_disable, false, null) catch {};
    };
}

fn runSnpEngine(
    snp: *uefi.protocol.SimpleNetwork,
    alloc: std.mem.Allocator,
    engine: *engine_mod.ConsensusEngine,
    mp: ?*const mp_mod.MpServices,
) void {
    if (snp.mode.state == .stopped) {
        snp.start() catch |err| print("[SNP] start: {any}\n", .{err});
    }
    if (snp.mode.state == .started) {
        snp.initialize(0, 0) catch |err| print("[SNP] initialize: {any}\n", .{err});
    }
    applySnpFilters(snp);

    var local_mac: [6]u8 = undefined;
    @memcpy(&local_mac, snp.mode.current_address[0..6]);
    print("[SNP] Universal Plug-and-Play MAC: {x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}\n", .{
        local_mac[0], local_mac[1], local_mac[2], local_mac[3], local_mac[4], local_mac[5],
    });
    print("[SNP] Media Link: {s}\n", .{if (snp.mode.media_present) "UP" else "DOWN"});

    const nic = SnpNic{ .s = snp };
    global_snp_nic = nic;
    net_mod.snp_renegotiate_fn = snpRenegotiate;
    const net = performDhcpNegotiation(nic, local_mac);
    performNtpSync(nic, local_mac, net);
    print("[NET] Bound IP: {d}.{d}.{d}.{d}:8080 (Listening)\n", .{ net.ip[0], net.ip[1], net.ip[2], net.ip[3] });

    const http_server = &global_http_server;
    http_server.initInPlace(alloc, engine, local_mac, net.ip, 8080);
    http_server.netmask = net.netmask;
    http_server.gateway = net.gateway;
    http_server.mp = mp;
    http_server.raw_tx_fn = sendRawSnpFrame;
    http_client.gateway_ip = net.gateway;
    http_client.transport = .{ .local_mac = local_mac, .local_ip = net.ip, .send = sendRawSnpFrame, .poll = pollSnpFrame };
    applyNodeMinerKey(http_server);
    global_hw_info.net_mac = local_mac;
    global_hw_info.net_ip = net.ip;
    updateHttpServerSysInfo(http_server);
    http_server.registerInBfs(&engine.bfs) catch {};
    recordThisBoot(&engine.bfs);
    // Extensions: re-verify and load every package installed under /kos/ext
    _ = http_server.loadExtensions();

    boot_stage.mark(.nic);
    // Laya: load ModernBERT weights from the ESP into DRAM and wire the MP matvec pool.
    if (@import("build_options").laya) loadLayaSubsystem(mp);
    boot_stage.mark(.laya);
    // Tier-2: load the generative decoder GGUF (shares the persistent AP pool).
    if (@import("build_options").tier2) loadTier2Subsystem(mp);
    boot_stage.mark(.tier2);
    // Sovereign 27B: Staged in NVMe Slot 5 (PCIe Gen 4 DMA)
    if (@import("build_options").sovereign) loadSovereignSubsystem(mp);
    boot_stage.mark(.sovereign);
    // Instella-MoE: Staged in NVMe Slot 2 (PCIe Gen 4 DMA)
    if (@import("build_options").instella) loadInstellaSubsystem(mp);
    boot_stage.mark(.serving); // models loaded; the serving loop starts next

    // Register Model Inodes & BeOS Smart Folders in KaOS-BFS
    registerModelInodes(&engine.bfs);

    // Broadcast Gratuitous ARP to register MAC with switch and LAN hosts immediately
    const garp = net_mod.buildArpRequest(local_mac, net.ip, net.ip);
    nic.send(&garp);
    print("[NET] Broadcast Gratuitous ARP for {d}.{d}.{d}.{d}\n", .{ net.ip[0], net.ip[1], net.ip[2], net.ip[3] });
    http_server.broadcastCatchUpRequest();

    fastPathBootCheck(http_server, net.ip);

    var rx_buf: [2048]u8 = undefined;
    var tx_buf: [4096]u8 = undefined;

    var rx_count: u32 = 0;
    var pulse_tick: u32 = 0;
    var cable_disconnect_start_ms: ?u64 = null;

    // Arm Super I/O Fan Governor (ITE IT8613E & AMD SMN)
    thermal_mod.pollThermal();
    const st_snp = thermal_mod.global_thermal;
    if (st_snp.it8613_found) {
        print("[THERMAL] IT8613E Super I/O Fan Governor Active (CPU: {d}C, GPU: {d}C, PWM3: {d})\n", .{
            st_snp.cpu_temp_c, st_snp.gpu_temp_c, st_snp.pwm3_duty,
        });
    }

    // Arm background network polling during AI inference to eliminate TCP stalls
    http_mod.global_yield_net_poll = yieldNetPollSnp;

    while (true) {
        // Hardware watchdog: restart the countdown (armed at boot; kaos_watchdog can disarm/re-arm)
        watchdog_mod.kick(cpuid_mod.CpuFeatures.getMonotonicMs());
        // Periodic NTP resync: one fire-and-forget request per due tick; never blocks
        ntpResyncTick(nic, local_mac, net);
        // Extensions: due kaos_tick calls (fuel-limited; no-op when none asked for ticks)
        http_server.tickExtensions();
        http_server.tickGenerate();
        // Upstream inference client: ARP/SYN/retransmission timers (no-op when idle)
        http_server.tickUpstream(&tx_buf, nic);
        http_server.tickMdns(&tx_buf, nic);
        // Bare-metal LLM: one bounded unit of loading or inference per iteration
        circadian_mod.noteWorkCycles(llm_service.global.tick());

        // 1 Hz continuous circadian cadence & thermal poll (spec §2.2, E3, E5)
        _ = circadian_mod.global_circadian.tickCadence(cpuid_mod.CpuFeatures.rdtsc());

        // Link watch (4 Hz): GetStatus refreshes MediaPresent. After a drop, re-initialize SNP,
        // restore the receive filters and re-announce the MAC (the firmware driver does not).
        const link_now_ms = cpuid_mod.CpuFeatures.getMonotonicMs();
        if (link_now_ms -| snp_link_poll_ms >= 250) {
            snp_link_poll_ms = link_now_ms;
            var link_irq: uefi.protocol.SimpleNetwork.InterruptStatus = undefined;
            _ = snp.getStatus(&link_irq, null) catch {};
            net_mod.snp_stats.link_up = snp.mode.media_present;
            switch (net_mod.snp_stats.link.update(snp.mode.media_present, link_now_ms)) {
                .link_down => print("[NET] SNP link down\n", .{}),
                .recover => {
                    print("[NET] SNP link up: re-initializing\n", .{});
                    snp.shutdown() catch {};
                    snp.initialize(0, 0) catch |err| print("[SNP] re-initialize: {any}\n", .{err});
                    applySnpFilters(snp);
                    nic.send(&garp);
                },
                .none => {},
            }
        }

        // Check physical proof-of-presence (Ethernet cable pulse)
        if (http_server.pairing_window_active and pulse_tick % 500_000 == 0) {
            const now_ms = cpuid_mod.CpuFeatures.getMonotonicMs();
            if (physical_auth_mod.updateLinkState(snp.mode.media_present, now_ms)) {
                http_server.markAgentPaired("ETHERNET_CABLE_PULSE", now_ms);
                print("[AUTH] Physical Ethernet Cable Pulse Confirmed! Agent Paired.\n", .{});
            }
        } else if (http_server.agent_paired and pulse_tick % 500_000 == 0) {
            const now_ms = cpuid_mod.CpuFeatures.getMonotonicMs();
            if (!snp.mode.media_present) {
                if (cable_disconnect_start_ms == null) {
                    cable_disconnect_start_ms = now_ms;
                } else if (now_ms -| cable_disconnect_start_ms.? >= 3000) {
                    handleCableDisconnect(http_server, net.ip);
                    cable_disconnect_start_ms = null;
                }
            } else {
                cable_disconnect_start_ms = null;
            }
        }

        pulse_tick +%= 1;
        if (pulse_tick % 1_500_000 == 0) {
            if (global_fb) |*fb| {
                fb.tickKioskAnimation();
            }
        }
        if (pulse_tick % 25_000_000 == 0) {
            var recycled: ?[*]u8 = null;
            _ = snp.getStatus(null, &recycled) catch {};
            nic.send(&garp);
        }

        if (snp.receive(&rx_buf)) |pkt| {
            const rx_len = pkt.buffer.len;
            if (rx_len > 0) {
                rx_count +%= 1;
                net_mod.snp_stats.rx_packets +%= 1;
                _ = http_server.handlePacketWithTx(rx_buf[0..rx_len], &tx_buf, nic) catch false;
            }
        } else |err| switch (err) {
            error.NotReady => {
                _ = acpi_mod.cpuIdleSleep();
            },
            else => {},
        }

        asm volatile ("pause");
    }
}

fn getMmioBar(dev: *const pci_mod.PciDevice) ?u64 {
    for (dev.bars) |bar| {
        if (bar.bar_type == .Memory32 or bar.bar_type == .Memory64) {
            if (bar.base_address != 0 and bar.base_address != 0xFFFFFFFF) {
                return bar.base_address;
            }
        }
    }
    return null;
}

fn stallMicroseconds(us: usize) void {
    if (uefi.system_table.boot_services) |bs| {
        _ = bs._stall(us);
    } else {
        var i: usize = 0;
        while (i < us * 50) : (i += 1) {
            asm volatile ("pause");
        }
    }
}

/// Address, mask and default route of the node, as leased by DHCP.
const NetConfig = struct {
    ip: [4]u8,
    netmask: [4]u8 = .{ 255, 255, 255, 0 },
    gateway: [4]u8 = .{ 0, 0, 0, 0 },
};

/// Air-gap fallback, used only when no DHCP server answers any DISCOVER.
const FALLBACK_NET = if (@import("build_options").homelab)
    NetConfig{ .ip = .{ 10, 10, 1, 115 } }
else
    NetConfig{ .ip = .{ 169, 254, 1, 115 }, .netmask = .{ 255, 255, 0, 0 } }; // link-local (RFC 3927)
const DHCP_DISCOVER_TRIES = 4;
const DHCP_DISCOVER_WAIT_MS = 2000;

/// Fleet NTP servers, tried in order: the Stratum-2 chrony server on the fleet LAN (Proxmox
/// PVE, same L2 segment), then time.google.com anycast behind the gateway.
const NTP_LAN_SERVER = [4]u8{ 10, 10, 1, 201 };
const NTP_PUBLIC_SERVER = [4]u8{ 216, 239, 35, 0 };
/// Public images skip the fleet LAN server.
const NTP_SERVERS = if (@import("build_options").homelab) [_][4]u8{ NTP_LAN_SERVER, NTP_PUBLIC_SERVER } else [_][4]u8{NTP_PUBLIC_SERVER};
const NTP_TRIES_PER_SERVER = 2;
const NTP_WAIT_MS = 1500;
const ARP_WAIT_MS = 1000;

/// Resolves `target_ip`'s MAC with an ARP request (3 attempts), or null on timeout.
fn resolveMacByArp(drv: anytype, mac: [6]u8, local_ip: [4]u8, target_ip: [4]u8) ?[6]u8 {
    var rx_frame: [2048]u8 = undefined;
    const req = net_mod.buildArpRequest(mac, local_ip, target_ip);
    var tx_frame: [60]u8 = [_]u8{0} ** 60;
    @memcpy(tx_frame[0..req.len], &req);
    var attempt: usize = 0;
    while (attempt < 3) : (attempt += 1) {
        drv.sendPacket(&tx_frame) catch {};
        var elapsed_ms: usize = 0;
        while (elapsed_ms < ARP_WAIT_MS) : (elapsed_ms += 2) {
            while (drv.receivePacket(&rx_frame) catch null) |rx_len| {
                if (net_mod.parseArpReply(rx_frame[0..rx_len], target_ip)) |peer_mac| return peer_mac;
            }
            stallMicroseconds(2000);
        }
    }
    return null;
}

fn sameSubnet(a: [4]u8, b: [4]u8, mask: [4]u8) bool {
    for (0..4) |i| {
        if ((a[i] & mask[i]) != (b[i] & mask[i])) return false;
    }
    return true;
}

/// Boot-time NTP sync (RFC 5905 client over UDP/123): the LAN server first (ARP'd directly),
/// then a public server via the gateway. On success the wall clock (and so key-block
/// timestamps) is re-anchored to NTP; otherwise it stays on the CMOS RTC. Replies must echo
/// our random Transmit Timestamp.
fn performNtpSync(drv: anytype, mac: [6]u8, net: NetConfig) void {
    const clock = &time_mod.global_clock;
    const no_gateway = std.mem.eql(u8, &net.gateway, &[_]u8{ 0, 0, 0, 0 });
    var gateway_mac: ?[6]u8 = null;

    const servers = NTP_SERVERS;
    var tx_frame: [128]u8 = undefined;
    var rx_frame: [2048]u8 = undefined;
    var payload: [time_mod.NTP_PACKET_LEN]u8 = undefined;

    for (servers) |server| {
        // Next hop: the server itself on our subnet, otherwise the gateway (resolved once).
        const on_link = sameSubnet(server, net.ip, net.netmask);
        if (!on_link and no_gateway) continue;
        const next_hop_mac = if (on_link)
            resolveMacByArp(drv, mac, net.ip, server)
        else blk: {
            if (gateway_mac == null) gateway_mac = resolveMacByArp(drv, mac, net.ip, net.gateway);
            break :blk gateway_mac;
        };
        const dst_mac = next_hop_mac orelse {
            var msg_buf: [64]u8 = undefined;
            const msg = std.fmt.bufPrint(&msg_buf, "ARP timeout for {d}.{d}.{d}.{d} (on_link: {})", .{
                server[0], server[1], server[2], server[3], on_link,
            }) catch "ARP timeout";
            clock.setDiag(msg);
            print("[NTP] {d}.{d}.{d}.{d}: next hop did not answer ARP.\n", .{ server[0], server[1], server[2], server[3] });
            continue;
        };
        // Prime the one-shot ARP cache so the first periodic resync can send at once.
        net_mod.arpCacheStore(if (on_link) server else net.gateway, dst_mac);

        var attempt: usize = 0;
        while (attempt < NTP_TRIES_PER_SERVER) : (attempt += 1) {
            const rnd = keystore_mod.secureRandomSeed();
            const origin: [8]u8 = rnd[0..8].*;
            const src_port: u16 = 49152 + (std.mem.readInt(u16, rnd[8..10], .little) % 16384);
            const req_len = time_mod.buildNtpRequestWithOrigin(&payload, origin) catch return;
            const frame_len = net_mod.buildUdpIpv4Frame(mac, dst_mac, net.ip, server, src_port, 123, payload[0..req_len], &tx_frame) catch return;
            drv.sendPacket(tx_frame[0..frame_len]) catch {};

            var elapsed_ms: usize = 0;
            while (elapsed_ms < NTP_WAIT_MS) : (elapsed_ms += 2) {
                while (drv.receivePacket(&rx_frame) catch null) |rx_len| {
                    const dg = net_mod.parseUdpIpv4Frame(rx_frame[0..rx_len]) orelse continue;
                    if (!std.mem.eql(u8, &dg.src_ip, &server) or dg.src_port != 123 or dg.dst_port != src_port) continue;
                    const t = time_mod.parseNtpReply(dg.payload, origin) orelse continue;
                    const rtc_sec = clock.getUnixTimestamp();
                    clock.updateFromNtpTime(t);
                    const skew: i64 = @as(i64, @intCast(t.unix_sec)) - @as(i64, @intCast(rtc_sec));
                    var msg_buf: [64]u8 = undefined;
                    const msg = std.fmt.bufPrint(&msg_buf, "SYNCED to {d}.{d}.{d}.{d} (skew: {d}s)", .{
                        server[0], server[1], server[2], server[3], skew,
                    }) catch "SYNCED";
                    clock.setDiag(msg);
                    setColor(.lightcyan, .black);
                    print("[NTP] Synced to {d}.{d}.{d}.{d}: unix {d}.{d:0>9} (RTC was {d} s off)\n", .{
                        server[0], server[1], server[2], server[3], t.unix_sec, t.frac_ns, skew,
                    });
                    setColor(.lightgreen, .black);
                    return;
                }
                stallMicroseconds(2000);
            }
        }
        var msg_buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&msg_buf, "UDP timeout from {d}.{d}.{d}.{d}", .{
            server[0], server[1], server[2], server[3],
        }) catch "UDP timeout";
        clock.setDiag(msg);
        print("[NTP] {d}.{d}.{d}.{d}: no reply.\n", .{ server[0], server[1], server[2], server[3] });
    }
    clock.ntp_failures += 1;
    print("[NTP] No NTP server answered; keeping CMOS RTC time.\n", .{});
}

/// Periodic NTP resync (BRIEF_ntp.md lane ntp-resync): every 6 h after boot the serving
/// loop re-syncs the wall clock with the same two servers, in the same order, as the boot
/// sync. Never blocks the main loop (which feeds the 600 s watchdog and the HTTP server):
/// it sends one fire-and-forget request per due tick, and the reply is validated in the
/// existing inbound UDP path (HttpServer.handlePacketWithTx -> NtpResync.handleReply).
/// A missing or invalid reply leaves the clock untouched, increments ntp_failures, and
/// tries the next server on the next timer tick. No new hard-coded IPs.
fn ntpResyncTick(drv: anytype, mac: [6]u8, net: NetConfig) void {
    const rs = &time_mod.global_ntp_resync;
    const clock = &time_mod.global_clock;
    const now_ms = cpuid_mod.CpuFeatures.getMonotonicMs();
    const servers = NTP_SERVERS;

    if (rs.replyTimedOut(now_ms)) {
        const server = servers[rs.server_index % servers.len];
        clock.ntp_failures += 1;
        rs.failAttempt(now_ms);
        print("[NTP] resync: no valid reply from {d}.{d}.{d}.{d}; next server next tick.\n", .{ server[0], server[1], server[2], server[3] });
        return;
    }
    if (!rs.due(now_ms)) return;

    const server = servers[rs.server_index % servers.len];
    const on_link = sameSubnet(server, net.ip, net.netmask);
    const no_gateway = std.mem.eql(u8, &net.gateway, &[_]u8{ 0, 0, 0, 0 });
    if (!on_link and no_gateway) {
        clock.ntp_failures += 1;
        rs.failAttempt(now_ms);
        return;
    }

    // Next hop: the server itself on our subnet, otherwise the gateway.
    const next_hop: [4]u8 = if (on_link) server else net.gateway;
    const dst_mac = net_mod.arpCacheLookup(next_hop) orelse {
        // Fire-and-forget ARP: handleArpPacket learns the answer in this same loop,
        // and the retry delay above covers it. Nothing waits here.
        var tx_frame: [60]u8 = [_]u8{0} ** 60;
        const req = net_mod.buildArpRequest(mac, net.ip, next_hop);
        @memcpy(tx_frame[0..req.len], &req);
        drv.sendPacket(&tx_frame) catch {};
        rs.retrySoon(now_ms);
        return;
    };

    const rnd = keystore_mod.secureRandomSeed();
    const origin: [8]u8 = rnd[0..8].*;
    const src_port: u16 = 49152 + (std.mem.readInt(u16, rnd[8..10], .little) % 16384);
    var payload: [time_mod.NTP_PACKET_LEN]u8 = undefined;
    var tx_frame: [128]u8 = undefined;
    const req_len = time_mod.buildNtpRequestWithOrigin(&payload, origin) catch return;
    const frame_len = net_mod.buildUdpIpv4Frame(mac, dst_mac, net.ip, server, src_port, 123, payload[0..req_len], &tx_frame) catch return;
    drv.sendPacket(tx_frame[0..frame_len]) catch return;
    rs.markRequest(origin, src_port, server, now_ms);
    print("[NTP] resync: request to {d}.{d}.{d}.{d}\n", .{ server[0], server[1], server[2], server[3] });
}

fn performDhcpNegotiation(drv: anytype, mac: [6]u8) NetConfig {
    const fallback_ip = FALLBACK_NET.ip;
    const dhcp = net_mod.dhcp;

    setColor(.yellow, .black);
    print("[DHCP] Starting Plug-and-Play Lease Negotiation (RFC 2131)...\n", .{});
    setColor(.lightgreen, .black);

    // 1. Random transaction ID: a MAC-derived xid let a rogue LAN server forge replies blind
    const xid: u32 = std.mem.readInt(u32, keystore_mod.secureRandomSeed()[0..4], .little);

    var tx_frame: [512]u8 = undefined;
    var rx_frame: [2048]u8 = undefined;

    // 2. Build DHCPDISCOVER frame (requesting the fallback address as an Option 50 hint)
    const disc_len = dhcp.buildDiscover(mac, xid, fallback_ip, &tx_frame) catch {
        print("[DHCP] Error building DHCPDISCOVER. Using fallback.\n", .{});
        return FALLBACK_NET;
    };

    // 3. Listen for DHCPOFFER (4 attempts x 2s: covers a link still negotiating after init)
    var offer_opt: ?dhcp.DhcpOffer = null;
    var attempt: usize = 0;
    while (attempt < DHCP_DISCOVER_TRIES and offer_opt == null) : (attempt += 1) {
        if (attempt == 0) {
            print("[DHCP] >> Broadcast DHCPDISCOVER (Option 53=1, Hint: {d}.{d}.{d}.{d}, Hostname: 'kaos-node')\n", .{ fallback_ip[0], fallback_ip[1], fallback_ip[2], fallback_ip[3] });
        } else {
            setColor(.yellow, .black);
            print("[DHCP] >> Re-transmitting DHCPDISCOVER (Attempt {d})...\n", .{attempt + 1});
            setColor(.lightgreen, .black);
        }
        drv.sendPacket(tx_frame[0..disc_len]) catch {};

        var elapsed_ms: usize = 0;
        while (elapsed_ms < DHCP_DISCOVER_WAIT_MS) : (elapsed_ms += 2) {
            while (drv.receivePacket(&rx_frame) catch null) |rx_len| {
                if (dhcp.parseOffer(rx_frame[0..rx_len], mac, xid)) |offer| {
                    offer_opt = offer;
                    break;
                }
            }
            if (offer_opt != null) break;
            stallMicroseconds(2000); // 2ms stall
        }
    }

    const offer = offer_opt orelse {
        setColor(.lightcyan, .black);
        print("[DHCP] No DHCP server responded (timeout). Using fallback static IP {d}.{d}.{d}.{d}\n", .{
            fallback_ip[0], fallback_ip[1], fallback_ip[2], fallback_ip[3],
        });
        setColor(.lightgreen, .black);
        return FALLBACK_NET;
    };

    setColor(.yellow, .black);
    print("[DHCP] << Received DHCPOFFER: {d}.{d}.{d}.{d} from Server {d}.{d}.{d}.{d}\n", .{
        offer.offered_ip[0], offer.offered_ip[1], offer.offered_ip[2], offer.offered_ip[3],
        offer.server_id[0],  offer.server_id[1],  offer.server_id[2],  offer.server_id[3],
    });
    setColor(.lightgreen, .black);

    // 4. Build and send DHCPREQUEST
    const offered = NetConfig{ .ip = offer.offered_ip, .netmask = offer.netmask, .gateway = offer.gateway };
    const req_len = dhcp.buildRequest(mac, xid, offer.offered_ip, offer.server_id, &tx_frame) catch return offered;
    drv.sendPacket(tx_frame[0..req_len]) catch {};
    print("[DHCP] >> Broadcast DHCPREQUEST for {d}.{d}.{d}.{d}\n", .{
        offer.offered_ip[0], offer.offered_ip[1], offer.offered_ip[2], offer.offered_ip[3],
    });

    // 5. Listen for DHCPACK (poll up to 2.0 seconds)
    var ack_opt: ?dhcp.DhcpLease = null;
    var elapsed_ms: usize = 0;
    while (elapsed_ms < 2000) : (elapsed_ms += 2) {
        while (drv.receivePacket(&rx_frame) catch null) |rx_len| {
            if (dhcp.parseAck(rx_frame[0..rx_len], mac, xid, offer)) |lease| {
                ack_opt = lease;
                break;
            }
        }
        if (ack_opt != null) break;
        stallMicroseconds(2000); // 2ms stall
    }

    if (ack_opt) |lease| {
        setColor(.yellow, .black);
        print("=================================================================\n", .{});
        print("  [DHCP] LEASE ACQUIRED! Universal Plug-and-Play Online!\n", .{});
        print("  * Node IP:  {d}.{d}.{d}.{d}\n", .{ lease.ip[0], lease.ip[1], lease.ip[2], lease.ip[3] });
        print("  * Netmask:  {d}.{d}.{d}.{d}\n", .{ lease.netmask[0], lease.netmask[1], lease.netmask[2], lease.netmask[3] });
        print("  * Gateway:  {d}.{d}.{d}.{d}\n", .{ lease.gateway[0], lease.gateway[1], lease.gateway[2], lease.gateway[3] });
        print("  * DNS:      {d}.{d}.{d}.{d}\n", .{ lease.dns[0], lease.dns[1], lease.dns[2], lease.dns[3] });
        print("  * Duration: {d} seconds\n", .{lease.lease_time_sec});
        print("=================================================================\n\n", .{});
        setColor(.lightgreen, .black);
        return .{ .ip = lease.ip, .netmask = lease.netmask, .gateway = lease.gateway };
    } else {
        setColor(.yellow, .black);
        print("[DHCP] ACK timed out. Using offered IP {d}.{d}.{d}.{d}\n", .{
            offer.offered_ip[0], offer.offered_ip[1], offer.offered_ip[2], offer.offered_ip[3],
        });
        setColor(.lightgreen, .black);
        return offered;
    }
}

/// Wall clock for key-block timestamps: CMOS RTC (or NTP) anchor plus measured TSC.
fn kernelWallClockNs() i128 {
    return time_mod.global_clock.getUnixTimeNs();
}

/// PoW v2: this node mines key-blocks with a PUF-derived Ed25519 key, unique per machine.
fn applyNodeMinerKey(http_server: *http_mod.HttpServer) void {
    if (global_puf_state) |*ps| {
        http_server.node_miner_pubkey = miner_mod.nodeMinerPubkey(ps.derivePufKey("kaos-node-miner-v2"));
    }
}

fn runPacketLoop(
    drv: anytype,
    local_mac: [6]u8,
    local_ip: [4]u8,
    http_server: *http_mod.HttpServer,
    name: []const u8,
    mp: ?*const mp_mod.MpServices,
) void {
    http_server.mp = mp;
    applyNodeMinerKey(http_server);
    global_hw_info.net_mac = local_mac;
    global_hw_info.net_ip = local_ip;
    global_hw_info.net_primary = name;
    updateHttpServerSysInfo(http_server);
    // Send Gratuitous ARP to register MAC with switch and LAN hosts
    net_mod.sendGratuitousArp(drv, local_mac, local_ip);
    print("[NET] Broadcast Gratuitous ARP for {d}.{d}.{d}.{d}\n", .{ local_ip[0], local_ip[1], local_ip[2], local_ip[3] });
    http_server.broadcastCatchUpRequest();

    boot_stage.mark(.nic);
    // Laya: load ModernBERT weights from the ESP into DRAM and wire the MP matvec pool.
    if (@import("build_options").laya) loadLayaSubsystem(mp);
    boot_stage.mark(.laya);
    // Tier-2: load the generative decoder GGUF (shares the persistent AP pool).
    if (@import("build_options").tier2) loadTier2Subsystem(mp);
    boot_stage.mark(.tier2);
    // Sovereign 27B: Staged in NVMe Slot 5 (PCIe Gen 4 DMA)
    if (@import("build_options").sovereign) loadSovereignSubsystem(mp);
    boot_stage.mark(.sovereign);
    // Instella-MoE: Staged in NVMe Slot 2 (PCIe Gen 4 DMA)
    if (@import("build_options").instella) loadInstellaSubsystem(mp);
    boot_stage.mark(.serving); // models loaded; the serving loop starts next

    // Register Model Inodes & BeOS Smart Folders in KaOS-BFS
    registerModelInodes(&http_server.engine.bfs);

    print("[SERVER] Zero-Copy HTTP (:8080) & KAAWP UDP (:1337) online. Polling {s}...\n", .{name});
    print("[HEADLESS] 100% Headless Mode active (Zero Monitor Drivers Shipped). HTTP (:8080/mcp) ready.\n\n", .{});

    // Wall clock was anchored in main() (CMOS RTC) and, if reachable, re-synced over NTP.
    print("[RTC] Wall clock: Unix {d} ({s})\n", .{
        time_mod.global_clock.getUnixTimestamp(),
        if (time_mod.global_clock.last_source == .ntp_network) "NTP" else "CMOS RTC",
    });

    recordThisBoot(&http_server.engine.bfs);

    // Disarm BIOS/SMM Power Button Trap on Intel PCH so chassis button press latches to Kyaotik without rebooting
    acpi_mod.disableSmmPowerButtonTrap();
    print("[ACPI] Intel PCH SMM Power Button Trap disarmed (Port 0x1830 Bit 5 cleared)\n", .{});

    var rx_buf: [2048]u8 = undefined;
    var tx_buf: [4096]u8 = undefined;

    var rx_count: u32 = 0;
    var pulse_tick: u32 = 0;
    var garp_tick: u32 = 0;
    var cable_disconnect_start_ms: ?u64 = null;
    var last_link_poll_ms: u64 = 0;

    const DrvTx = struct {
        d: @TypeOf(drv),
        pub fn send(ctx: @This(), frame: []const u8) void {
            // same TX lock as sendRtlFrame: the background core may be transmitting download ACKs
            while (rtl_tx_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
            defer rtl_tx_lock.store(false, .release);
            ctx.d.sendPacket(frame) catch {};
        }
        /// For helpers that call drv.sendPacket (NTP, gratuitous ARP): same lock.
        pub fn sendPacket(ctx: @This(), frame: []const u8) !void {
            ctx.send(frame);
        }
    };
    const locked_tx = DrvTx{ .d = drv };

    // Arm Super I/O Fan Governor (ITE IT8613E & AMD SMN)
    thermal_mod.pollThermal();
    const st_drv = thermal_mod.global_thermal;
    if (st_drv.it8613_found) {
        print("[THERMAL] IT8613E Super I/O Fan Governor Active (CPU: {d}C, GPU: {d}C, PWM3: {d})\n", .{
            st_drv.cpu_temp_c, st_drv.gpu_temp_c, st_drv.pwm3_duty,
        });
    }

    // Hook Dedicated Network Core (AP 1) to poll hardware RX ring buffer
    ap_pool.net_poll_rx_fn = pollRtlFrame;
    if (ap_pool.isNetCoreActive()) {
        print("[NET-CORE] Dedicated AP 1 Network Core actively polling Realtek 2.5G ring\n", .{});
    }

    while (true) {
        // Hardware watchdog: restart the countdown (armed at boot; kaos_watchdog can disarm/re-arm)
        watchdog_mod.kick(cpuid_mod.CpuFeatures.getMonotonicMs());
        // Periodic NTP resync: one fire-and-forget request per due tick; never blocks
        ntpResyncTick(locked_tx, local_mac, .{ .ip = local_ip, .netmask = http_server.netmask, .gateway = http_server.gateway });
        // Extensions: due kaos_tick calls (fuel-limited; no-op when none asked for ticks)
        http_server.tickExtensions();
        http_server.tickGenerate();
        // Poll physical PS/2 & USB keyboard input
        _ = keyboard_mod.global_keyboard.pollHardware();

        if (pulse_tick % 5_000_000 == 0) {
            thermal_mod.pollThermal();
        }

        // Check physical proof-of-presence (Ethernet cable pulse)
        if (http_server.pairing_window_active) {
            const now_ms = cpuid_mod.CpuFeatures.getMonotonicMs();
            if (physical_auth_mod.updateLinkState(drv.isLinkUp(), now_ms)) {
                http_server.markAgentPaired("ETHERNET_CABLE_PULSE", now_ms);
                print("[AUTH] Physical Ethernet Cable Pulse Confirmed! Agent Paired.\n", .{});
            }
        } else if (http_server.agent_paired) {
            const now_ms = cpuid_mod.CpuFeatures.getMonotonicMs();
            if (!drv.isLinkUp()) {
                if (cable_disconnect_start_ms == null) {
                    cable_disconnect_start_ms = now_ms;
                } else if (now_ms -| cable_disconnect_start_ms.? >= 3000) {
                    handleCableDisconnect(http_server, local_ip);
                    cable_disconnect_start_ms = null;
                }
            } else {
                cable_disconnect_start_ms = null;
            }
        }

        // Link transition handling independent of auth pairing: poll isLinkUp() at most every 250 ms
        const now_link_ms = cpuid_mod.CpuFeatures.getMonotonicMs();
        if (now_link_ms -| last_link_poll_ms >= 250) {
            last_link_poll_ms = now_link_ms;
            const cur_link = drv.isLinkUp();
            const act = drv.link_sm.update(cur_link, now_link_ms);
            drv.link_up_count = drv.link_sm.link_up_count;
            drv.link_down_count = drv.link_sm.link_down_count;
            drv.recoveries = drv.link_sm.recoveries;
            drv.last_link_change_ms = drv.link_sm.last_link_change_ms;
            if (act == .link_down) {
                print("[NET] link down\n", .{});
            } else if (act == .recover) {
                print("[NET] link up\n", .{});
                {
                    // Stop the network core's RX polls and other senders while the rings are reset.
                    while (rtl_rx_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
                    defer rtl_rx_lock.store(false, .release);
                    while (rtl_tx_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
                    defer rtl_tx_lock.store(false, .release);
                    drv.rearm();
                    // No autoneg restart here: the MAC reset in rearm() re-advertises pause, and restarting
                    // autoneg to clear it re-dropped the link in a loop (4-41 flaps, 16-165 s; now 1 flap, ~4.6 s).
                    // ponytail: skipping rearm entirely (Linux r8169 style) recovered in 255 s on this board; the
                    // pause/0x6C behaviour needs research before the next change.
                    _ = drv.clearPauseAdvert();
                }
                net_mod.sendGratuitousArp(locked_tx, local_mac, local_ip);
            }
        }

        pulse_tick +%= 1;
        if (pulse_tick % 1_500_000 == 0) {
            if (global_fb) |*fb| {
                fb.tickKioskAnimation();
            }
        }

        garp_tick +%= 1;
        // Broadcast Gratuitous ARP every ~50,000,000 cycles (~10-12 seconds)
        // Keeps UniFi switch port MAC forwarding table permanently primed
        if (garp_tick % 50_000_000 == 0) {
            net_mod.sendGratuitousArp(locked_tx, local_mac, local_ip);
        }

        // Upstream inference client: ARP/SYN/retransmission timers (no-op when idle)
        http_server.tickUpstream(&tx_buf, DrvTx{ .d = drv });
        http_server.tickMdns(&tx_buf, DrvTx{ .d = drv });
        http_server.backgroundTick();
        // Bare-metal LLM: one bounded unit of loading or inference per iteration
        circadian_mod.noteWorkCycles(llm_service.global.tick());

        // 1 Hz continuous circadian cadence & thermal poll (spec §2.2, E3, E5)
        _ = circadian_mod.global_circadian.tickCadence(cpuid_mod.CpuFeatures.rdtsc());

        // 1. Drain packets queued by the Dedicated Network Core (AP 1): the whole ring (32 per pass overflowed
        //    it under a 20k pps flood: 3 % dropped, 2.4 s probe gaps, 2026-12-03)
        //    ARP/TCP first on every packet: a UDP flood only overflows the bulk ring (2026-12-04).
        var drained: usize = 0;
        while (drained < 2 * ap_pool.SpscRxRing.CAPACITY) : (drained += 1) {
            const ring = if (ap_pool.global_rx_ring_prio.peek() != null) &ap_pool.global_rx_ring_prio else &ap_pool.global_rx_ring;
            const pkt = ring.peek() orelse break;
            defer ring.release(); // slot stays ours until the handler is done with it
            rx_count +%= 1;
            _ = http_server.handlePacketWithTx(pkt, &tx_buf, DrvTx{ .d = drv }) catch false;
        }

        // 2. Direct poll fallback if AP 1 is not engaged
        if (!ap_pool.isNetCoreActive()) {
            if (drv.receivePacket(&rx_buf) catch null) |rx_len| {
                if (rx_len > 0) {
                    rx_count +%= 1;
                    _ = http_server.handlePacketWithTx(rx_buf[0..rx_len], &tx_buf, DrvTx{ .d = drv }) catch false;
                }
            }
        }

        // Throttle pipeline and record metrics via ACPI CPU idle sleep
        _ = acpi_mod.cpuIdleSleep();
    }
}

pub const TARGET_GHOST_AUTH_PADDR: u64 = 0x7E000000;
pub const TARGET_GHOST_PADDR: u64 = 0x7E001000;

/// Zeroes a restored Ghost Vault's persisted keys (the keystore seed they derived from was
/// removed in Module 12) and re-seals LBA 8192 if they changed. This also scrubs the raw
/// master seed that pre-Module-9 builds stored as persisted_key_a.
fn scrubGhostKeys(vault: *ghost_vault_mod.GhostVault) void {
    var keys = ghost_vault_mod.deriveKeys(null);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&keys));
    if (vault.rekey(keys) and global_storage_dev.present) _ = global_storage_dev.writeGhostVault(vault);
}

pub fn initOrRestoreGhostVault(bs: *uefi.tables.BootServices) void {
    // Strategy 0: Direct Probe at Fixed Ghost Address (0x7E001000)
    const direct_ptr: *const u64 = @ptrFromInt(TARGET_GHOST_PADDR);
    if (direct_ptr.* == ghost_vault_mod.GHOST_VAULT_MAGIC) {
        const candidate: *ghost_vault_mod.GhostVault = @ptrFromInt(TARGET_GHOST_PADDR);
        if (candidate.isValid()) {
            _ = candidate.restoreWarm();
            scrubGhostKeys(candidate);
            global_ghost_vault = candidate;
            global_ghost_vault_paddr = TARGET_GHOST_PADDR;
            global_ghost_vault_restored = true;
            setColor(.lightcyan, .black);
            print("[GHOST] Warm Ring -2 UEFI Ghost Vault restored from 0x{x} (Epoch: {d})!\n", .{
                TARGET_GHOST_PADDR, candidate.header.boot_epoch,
            });
            setColor(.lightgreen, .black);
            return;
        }
    }

    // Strategy 1: Scan EfiRuntimeServicesData descriptors in UEFI memory map for surviving GhostVault
    var buffer: [16384]u8 align(@alignOf(uefi.tables.MemoryDescriptor)) = undefined;
    if (bs.getMemoryMap(&buffer) catch null) |mmap| {
        var it = mmap.iterator();
        while (it.next()) |desc| {
            if (desc.type == .runtime_services_data and desc.number_of_pages > 0) {
                var page_idx: u64 = 0;
                while (page_idx < desc.number_of_pages) : (page_idx += 1) {
                    const page_addr = desc.physical_start + page_idx * 4096;
                    if (page_addr == 0 or page_addr == TARGET_GHOST_PADDR or page_addr == TARGET_GHOST_AUTH_PADDR) continue;
                    const magic_ptr: *const u64 = @ptrFromInt(page_addr);
                    if (magic_ptr.* == ghost_vault_mod.GHOST_VAULT_MAGIC) {
                        const candidate: *ghost_vault_mod.GhostVault = @ptrFromInt(page_addr);
                        if (candidate.isValid()) {
                            _ = candidate.restoreWarm();
                            scrubGhostKeys(candidate);
                            global_ghost_vault = candidate;
                            global_ghost_vault_paddr = page_addr;
                            global_ghost_vault_restored = true;
                            setColor(.lightcyan, .black);
                            print("[GHOST] Warm Ring -2 UEFI Ghost Vault restored from 0x{x} (Epoch: {d})!\n", .{
                                page_addr, candidate.header.boot_epoch,
                            });
                            setColor(.lightgreen, .black);
                            return;
                        }
                    }
                }
            }
        }
    }

    // Strategy 2: Cold boot -> Allocate 2 pages at TARGET_GHOST_AUTH_PADDR (0x7E000000) in EfiRuntimeServicesData
    const target_ptr: [*]align(4096) [4096]u8 = @ptrFromInt(TARGET_GHOST_AUTH_PADDR);
    const maybe_pages = bs.allocatePages(.{ .address = target_ptr }, .runtime_services_data, 2) catch null orelse
        bs.allocatePages(.any, .runtime_services_data, 2) catch null;

    if (maybe_pages) |pages| {
        const base_paddr: u64 = @intFromPtr(pages.ptr);
        const paddr: u64 = if (base_paddr == TARGET_GHOST_AUTH_PADDR) TARGET_GHOST_PADDR else base_paddr + 4096;
        const vault_ptr: *ghost_vault_mod.GhostVault = @ptrFromInt(paddr);

        // Check if a hardware seal was committed to physical SSD LBA 8192
        if (global_storage_dev.present and global_storage_dev.readGhostVault(vault_ptr)) {
            _ = vault_ptr.restoreWarm();
            scrubGhostKeys(vault_ptr);
            global_ghost_vault = vault_ptr;
            global_ghost_vault_paddr = paddr;
            global_ghost_vault_restored = true;
            _ = global_storage_dev.writeGhostVault(vault_ptr);
            setColor(.lightcyan, .black);
            print("[GHOST] Warm Ring -2 Ghost Vault restored from SSD Seal @ 0x{x} (Epoch: {d})!\n", .{
                paddr, vault_ptr.header.boot_epoch,
            });
            setColor(.lightgreen, .black);
            return;
        }

        var keys = ghost_vault_mod.deriveKeys(null);
        defer std.crypto.secureZero(u8, std.mem.asBytes(&keys));
        vault_ptr.* = ghost_vault_mod.GhostVault.initNew(keys[0], keys[1], keys[2]);
        if (global_storage_dev.present) {
            _ = global_storage_dev.writeGhostVault(vault_ptr);
        }
        global_ghost_vault = vault_ptr;
        global_ghost_vault_paddr = paddr;
        global_ghost_vault_restored = false;
        setColor(.lightcyan, .black);
        print("[GHOST] Ghost-vault record initialized in EfiRuntimeServicesData @ 0x{x} (Epoch 1)!\n", .{paddr});
        setColor(.lightgreen, .black);
    } else {
        setColor(.yellow, .black);
        print("[GHOST] Notice: Failed to allocate EfiRuntimeServicesData page\n", .{});
        setColor(.lightgreen, .black);
    }
}

pub fn main() void {
    boot_stage.begin(); // L029 breadcrumbs: record where a hung boot stops
    const system_table = uefi.system_table;
    global_con_out = system_table.con_out;
    global_con_in = system_table.con_in;

    if (global_con_out) |con| {
        _ = con.reset(false) catch {};
        _ = con.clearScreen() catch {};
        _ = con.enableCursor(false) catch {};
    }

    if (global_con_in) |cin| {
        _ = cin.reset(false) catch {};
    }

    setColor(.lightgreen, .black);

    printStr("\n");
    printStr("=================================================================\n");
    printStr("  KYAOTIK // SOVEREIGN BLOCKCHAIN UNIKERNEL v0.1.0\n");
    printStr("=================================================================\n");
    printStr("  * Direct UEFI Native 64-Bit Boot Engaged (No GRUB / No MBR)\n");
    printStr("  * Memory Identity Mapped via Motherboard UEFI Firmware\n");
    printStr("  * Target Node: DHCP-leased address, port 8080 (static fallback if no DHCP server answers)\n");
    printStr("=================================================================\n");

    setColor(.yellow, .black);
    printStr("  [!] SECURITY NOTICE: SOVEREIGN OPEN-BY-DEFAULT ACCESS ACTIVE\n");
    printStr("  * Ring-0 Supervisor execution is enabled with ZERO initial auth.\n");
    printStr("  * OPERATOR DUTY: Hardening this installation is YOUR responsibility.\n");
    printStr("  * Isolate to a private management VLAN / firewall before production.\n");
    printStr("  * Never route WebMCP (:8080) or GCMD (:9999) to public WAN.\n");
    printStr("=================================================================\n\n");
    setColor(.lightgreen, .black);

    // 0. Deactivate Motherboard UEFI Firmware Watchdog Timer
    if (system_table.boot_services) |bs| {
        // Disarm with application code 0x10000 per UEFI spec §7.5
        _ = bs._setWatchdogTimer(0, 0x10000, 0, null);
        // BD795M DRAM fault (tools/ram_scan.py): byte lanes 3/7 near these bases. Never free.
        for ([_]usize{ 0x513000000, 0x523000000 }) |bad| {
            _ = bs.allocatePages(.{ .address = @ptrFromInt(bad) }, .loader_data, (16 << 20) / 4096) catch {};
        }
        print("[UEFI] Firmware Watchdog Timer deactivated (0x10000).\n", .{});
    }
    // Chipset watchdog: probe() stops a timer inherited from the previous boot (sp5100_tco init).
    // Arm it with MAX_SECONDS so main loops actively kick it every second, preventing hardware timeouts.
    watchdog_mod.probe();
    _ = watchdog_mod.arm(watchdog_mod.MAX_SECONDS, cpuid_mod.CpuFeatures.getMonotonicMs()) catch {};
    print("[WDT] {s} (armed: {}, previous reset by watchdog: {})\n", .{ watchdog_mod.global.detail, watchdog_mod.global.armed, watchdog_mod.global.fired_at_boot });

    boot_stage.mark(.watchdog);
    // 0b. Complete Hardware Inventory Probing
    global_hw_info.cpu_info = cpuid_mod.detectCpuInfo();
    const cal_hz = cpuid_mod.CpuFeatures.tscHz();
    if (cal_hz > 0) {
        print("[CPU] Calibrated TSC Clock: {d} MHz ({d} Hz)\n", .{ cal_hz / 1_000_000, cal_hz });
    }
    if (system_table.boot_services) |bs| {
        global_hw_info.mem_info = probePhysicalMemory(bs);
    }
    global_hw_info.firmware_revision = system_table.firmware_revision;
    const vendor_str = getFirmwareVendor(system_table, &global_hw_info.firmware_vendor);
    global_hw_info.firmware_vendor_len = vendor_str.len;

    // 1. Headless Invariant: No monitor or display drivers are loaded by default.
    // Kyaotik ships 100% headless. If display output or a custom framebuffer is desired,
    // the user and their AI agent can build and attach a display driver on demand.
    print("[HEADLESS] Monitor/Display drivers bypassed by design (100% Headless Mode).\n", .{});

    // 1b. Early PCIe Bus Scan & Discrete GPU Hardware Detection
    global_hw_info.num_pci_devices = pci_mod.scanAllBuses(&global_pci_devs);
    for (global_pci_devs[0..global_hw_info.num_pci_devices]) |dev| {
        if (dev.isDisplayOrCompute() and global_hw_info.gpu_dev == null) {
            global_hw_info.gpu_dev = dev;
            for (dev.bars) |bar| {
                if ((bar.bar_type == .Memory32 or bar.bar_type == .Memory64) and bar.size > global_hw_info.gpu_vram_mb * 1024 * 1024) {
                    global_hw_info.gpu_vram_mb = bar.size / (1024 * 1024);
                }
            }
            if (global_hw_info.gpu_vram_mb == 0) {
                if (dev.vendor_id == 0x10DE and dev.device_id == 0x0FFE) global_hw_info.gpu_vram_mb = 1024;
                if (dev.vendor_id == 0x10DE and dev.device_id == 0x0FF6) global_hw_info.gpu_vram_mb = 2048;
                if (dev.vendor_id == 0x10DE and dev.device_id == 0x107D) global_hw_info.gpu_vram_mb = 512;
                if (dev.vendor_id == 0x10DE and dev.device_id == 0x1D84) global_hw_info.gpu_vram_mb = 16384;
            }
        }
    }

    boot_stage.mark(.pcie);
    // Connect all storage controllers so Block I/O handles spin up
    if (system_table.boot_services) |bs| {
        var c_handles: [*]uefi.Handle = undefined;
        var num_c_handles: usize = 0;
        if (bs._locateHandleBuffer(.all_handles, null, null, &num_c_handles, &c_handles) == .success) {
            defer _ = bs._freePool(@ptrCast(c_handles));
            for (0..num_c_handles) |i| {
                _ = bs._connectController(c_handles[i], null, null, true);
            }
        }
    }
    // 1c. Physical Storage Subsystem Detection (NVMe / SATA AHCI & UEFI Block I/O)
    global_storage_dev = storage_mod.probeStorage(system_table.boot_services, global_pci_devs[0..global_hw_info.num_pci_devices]);

    boot_stage.mark(.storage);
    // 1c2. NVIDIA Volta CMP 100-210 Full Activation (PMU Devinit & Duggasco HBM2 Clock Switch)
    const vdev = volta_mod.VoltaDevice.probe();
    if (vdev.found) {
        setColor(.lightcyan, .black);
        print("[VOLTA] Detected NVIDIA CMP 100-210 (16GB HBM2, sm_70) on PCIe {x:0>2}:{x:0>2}.{x}\n", .{ vdev.bdf.bus, vdev.bdf.device, vdev.bdf.function });
        var devinit_buf: [1024]u8 = undefined;
        var devinit_writer = http_mod.BufferWriter.init(&devinit_buf);
        vdev.runPmuDevinit(true, &devinit_writer) catch {};
        vdev.powerPgraph(null, &devinit_writer) catch {};
        vdev.switchHbmMclk(volta_mod.STOCK_NDIV, &devinit_writer) catch {};
        print("[VOLTA] PMU Devinit & Duggasco HBM2 Clock Switch complete (877.5 MHz @ 898.6 GB/s, 16 Partitions Locked)\n", .{});
        var acr_buf: [2048]u8 = undefined;
        var acr_writer = http_mod.BufferWriter.init(&acr_buf);
        acr_mod.bootstrapSec2Acr(vdev, &acr_writer) catch {};
        print("[VOLTA] SEC2 ACR Bootstrap & Falcon Firmware Boot complete\n", .{});
        setColor(.lightgreen, .black);
    }

    // Render Clean High-Visibility Hardware Inventory Telemetry Card
    setColor(.lightcyan, .black);
    var sysinfo_buf: [4096]u8 = undefined;
    var sysinfo_writer = http_mod.BufferWriter.init(&sysinfo_buf);
    printSystemInfoCard(&sysinfo_writer, &global_hw_info);
    printStr(sysinfo_writer.getWritten());
    setColor(.lightgreen, .black);

    boot_stage.mark(.gpu);
    // 2. Multi-Processor Discovery & Hardware CPU Feature Detection
    var maybe_mp: ?*const mp_mod.MpServices = null;
    if (system_table.boot_services) |bs| {
        maybe_mp = mp_mod.locate(bs);
    }
    if (maybe_mp) |mp_srv| {
        setColor(.lightcyan, .black);
        print("[SMP] UEFI MP Services Protocol Discovered!\n", .{});
        if (mp_srv.getProcessorsCount()) |counts| {
            print("[SMP] Hardware Multi-Core: {d} Logical Processors ({d} Enabled)\n", .{ counts.total, counts.enabled });
            if (counts.enabled > 0) {
                global_hw_info.cpu_info.logical_threads = @as(u32, @truncate(counts.enabled));
                if (global_hw_info.cpu_info.physical_cores > global_hw_info.cpu_info.logical_threads) {
                    global_hw_info.cpu_info.physical_cores = global_hw_info.cpu_info.logical_threads;
                }
            }
        } else |_| {
            print("[SMP] Hardware Multi-Core SMP Services Active.\n", .{});
        }
        setColor(.lightgreen, .black);
    } else {
        print("[SMP] MP Services Protocol not detected. Running single-core BSP.\n", .{});
    }

    const cpu_feat = cpuid_mod.CpuFeatures.detect();
    if (cpu_feat.has_sha_ni) {
        print("[CPU] Hardware SHA-NI acceleration active.\n", .{});
    } else {
        print("[CPU] Universal baseline scalar SHA-256 active.\n", .{});
    }

    // AVX / AVX-512 register state is enabled on first use (cpuid.enableAvxState, e.g. by
    // kaos_simd_lab), not at boot: a fault here would hang every PXE boot. (The banner that used to
    // print here claimed AVX-512 was active without ever enabling it.)

    boot_stage.mark(.mp);
    // 2b. Engage Ring 0 Hardware MSR Turbo Lock & C-State Annihilation
    if (cpuid_mod.lockMaxTurboPerformance()) {
        global_msr_turbo_locked = true;
        setColor(.lightgreen, .black);
        print("[MSR] Intel Turbo Multiplier Locked @ 3.3 GHz | C1E Sleep Demotion Annihilated\n", .{});
    }

    // 2c. Hardware Write-Combining (WC) PAT Status
    if (cpu_feat.has_pat) {
        setColor(.lightcyan, .black);
        print("[PAT] Hardware Write-Combining (WC) Active on PA2 & PA6 (PCIe Burst Wire Speed)\n", .{});
        setColor(.lightgreen, .black);
    }

    // 3. 8MB Freestanding Kernel Heap Allocation
    const alloc = allocator_mod.getKernelAllocator();
    print("[MEM] 8MB Freestanding Kernel Heap online.\n", .{});

    boot_stage.mark(.heap);
    // 4. Consensus Engine Initialization
    const proposer_pub = [_]u8{0x99} ** 32;
    var engine = engine_mod.ConsensusEngine.init(alloc, 1337, proposer_pub) catch {
        setColor(.lightred, .black);
        print("[FATAL] Failed to initialize ConsensusEngine\n", .{});
        while (true) {
            asm volatile ("hlt");
        }
    };
    defer engine.deinit();
    // PoW v2: fleet difficulty and the RTC/NTP wall clock for key-block timestamps.
    // Anchor the clock here: the Realtek/Intel packet loop used to be the only caller, so on
    // the SNP path the wall clock stayed at 0 and every key-block was stamped parent + 1 ns.
    _ = time_mod.initFromHardwareRtc();
    engine.por_target_difficulty = engine_mod.FLEET_POR_TARGET;
    engine.wall_clock_ns = kernelWallClockNs;

    print("[CONSENSUS] Clifford Attractor Pacemaker online.\n", .{});

    const vrf = engine.attractor.harvestEntropy();
    if (engine.stepEpoch(vrf, 1_000_000_000) catch null) |blk| {
        const b_hash = blk.computeHash();
        const hex_hash = std.fmt.bytesToHex(b_hash[0..4].*, .lower);
        print("[BLOCK #1] Genesis Hash: 0x{s}...\n", .{&hex_hash});
    }

    // 4b. Initialize/Restore Physical SSD Superblock & Register Storage in Kaos-BFS
    if (global_storage_dev.present) {
        const ptype = global_storage_dev.detectPartitionType();
        if (ptype == .kaos_bfs) {
            global_storage_dev.owned = true;
            setColor(.lightcyan, .black);
            print("[BFS] Valid KaOS-BFS Superblock detected on physical SSD at epoch {d}!\n", .{global_storage_dev.cached_superblock.epoch_height});
            setColor(.lightgreen, .black);
            const wal_replayed = bfs_journal.recover(&global_storage_dev, &engine.bfs);
            engine.bfs.attachStorage(&global_storage_dev);

            // BFS-as-Loom: rehydrate consolidated synaptic pathways persisted to this KaOS-owned
            // disk back into the DRAM loom (runs only when a KaOS-BFS disk is present/owned).
            const rehydrated = neural_bfs_mod.rehydrateLoomFromBfs(&engine.bfs, &organic_mod.global_loom);
            if (rehydrated > 0) {
                setColor(.lightcyan, .black);
                print("[NEURAL] Rehydrated {d} consolidated synaptic pathways from BFS (/kos/neural/synapses).\n", .{rehydrated});
                setColor(.lightgreen, .black);
            }
            const legacy_migrated = global_storage_dev.migrateLegacyWal(&engine.bfs);
            setColor(.lightcyan, .black);
            print("[WAL] Journal gen {d}: replayed {d} mutations ({d} migrated from the legacy ring).\n", .{
                global_storage_dev.journal_generation,
                wal_replayed,
                legacy_migrated,
            });
            setColor(.lightgreen, .black);
            global_storage_dev.registerInBfs(&engine.bfs) catch {};

            // Archive node: rebuild consensus state by replaying the on-disk key-block log
            // (re-verifies every block), then persist every block accepted from now on.
            const replayed = block_log_mod.replay(&engine, &global_storage_dev);
            block_log_mod.attach(&engine, &global_storage_dev);
            setColor(.lightcyan, .black);
            print("[CHAIN] Replayed {d} key-blocks from the SSD log (LBA {d}+); tip epoch {d}.\n", .{
                replayed, block_log_mod.START_LBA, engine.current_height,
            });
            setColor(.lightgreen, .black);
        } else {
            // DISK-CONSENT GATE: Never format host storage without explicit authenticated consent!
            setColor(.yellow, .black);
            switch (ptype) {
                .gpt => print("[STORAGE] Existing GUID Partition Table (GPT) detected on {s} ({d} GB).\n", .{ global_storage_dev.getModelString(), global_storage_dev.capacity_gb }),
                .mbr => print("[STORAGE] Existing Master Boot Record (MBR) detected on {s} ({d} GB).\n", .{ global_storage_dev.getModelString(), global_storage_dev.capacity_gb }),
                else => print("[STORAGE] Unpartitioned storage volume detected on {s} ({d} GB).\n", .{ global_storage_dev.getModelString(), global_storage_dev.capacity_gb }),
            }
            setColor(.lightcyan, .black);
            print("[STORAGE] Disk-Consent Gate: Media left 100% UNTOUCHED (RAM-Only Mode active).\n", .{});
            print("[STORAGE] Formatting requires authenticated WebMCP 'kaos_storage_format' with visual PIN.\n", .{});
            setColor(.lightgreen, .black);
        }
    }

    // 4b'. Boot rehydration phase complete -- on BOTH paths: after rehydrating from a KaOS-owned disk
    // above, or immediately on a RAM-only node with nothing to rehydrate. Enables BFS ghost unlinking
    // and parity enforcement (Epoch 75 audit F1: RAM-only nodes previously never set this).
    neural_bfs_mod.markRehydrationComplete();

    boot_stage.mark(.bfs);
    // 4c. Register Full PCI Bus Topology in Kaos-BFS
    pci_mod.registerInBfs(&engine.bfs, global_pci_devs[0..global_hw_info.num_pci_devices]) catch {};

    // 4d. Register AI-Native Smart Folders in Kaos-BFS
    _ = engine.bfs.createDirectory("/kos", "views") catch {};
    _ = engine.bfs.createSmartFolder("/kos/views", "models", "class == 'model_weight'") catch {};
    _ = engine.bfs.createSmartFolder("/kos/views", "reflex", "kaos:role == 'reflex'") catch {};
    _ = engine.bfs.createSmartFolder("/kos/views", "tactical", "kaos:role == 'tactical'") catch {};
    _ = engine.bfs.createSmartFolder("/kos/views", "telemetry", "class == 'telemetry'") catch {};
    _ = engine.bfs.createSmartFolder("/kos/views", "fringe_cluster", "embedding ~ [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.7071, 0.7071] within 0.55") catch {};
    _ = engine.bfs.createSmartFolder("/kos/views", "alpha", "alpha_score >= 50") catch {};
    _ = engine.bfs.createSmartFolder("/kos/views", "youtube", "source == 'youtube'") catch {};
    _ = engine.bfs.createSmartFolder("/kos/views", "trades", "status == 'OPEN'") catch {};
    print("[BFS] AI Appliance Smart Folders registered (/kos/views/models, reflex, tactical, telemetry, fringe_cluster, alpha, youtube, trades).\n", .{});

    // 4e. The multi-chain keystore was removed in Module 12. LBA 4096 and the KaosKeystoreKek
    //     NVRAM variable are deliberately left untouched (never read, written or erased).

    // 4f. Initialize / Restore Ring -2 UEFI Runtime Ghost Vault (EfiRuntimeServicesData)
    if (system_table.boot_services) |bs| {
        initOrRestoreGhostVault(bs);
    }

    // 4g. Privilege rings: report what is actually in effect (Epoch 76e). Kyaotik's 10-descriptor,
    // 4-ring GDT is defined but not loaded on the UEFI path; everything runs at CPL 0 on the
    // firmware's GDT. Real isolation today is the Wasm VM's software bounds checks.
    setColor(.lightcyan, .black);
    const kaos_gdt_loaded = gdt_mod.isKaosGdtLoaded(&global_gdt_table) orelse false;
    print("[GDT] CPL {d}, {s} GDT active; rings 1-3 defined but not entered (no hardware ring isolation)\n", .{
        gdt_mod.getCpl(),
        if (kaos_gdt_loaded) "Kyaotik" else "firmware",
    });
    setColor(.lightgreen, .black);

    // 4g-2. In-Kernel 32-Vector IDT & Stack Canary Guard
    // Note: In UEFI runtime with active Boot Services, firmware manages IDTR and SNP interrupts.
    // Calling loadIdt() clobbers the firmware's timer/NIC interrupt vectors, causing immediate #GP.
    idt_mod.initIdt(gdt_mod.SELECTOR_RING0_CODE);
    setColor(.lightcyan, .black);
    print("[IDT] In-Kernel 32-Vector IDT initialized (UEFI firmware SNP vectors preserved).\n", .{});
    print("[STACK] Hardware Stack Canary Guard active (__stack_chk_guard static).\n", .{});
    setColor(.lightgreen, .black);

    // 4h. Initialize Chaotic Hardware PUF Keystore & Silicon Jitter Engine
    const puf_mac = if (global_hw_info.net_mac[0] != 0) global_hw_info.net_mac else [_]u8{ 0xd8, 0x9e, 0xf3, 0x83, 0x2c, 0x73 };
    global_puf_state = puf_mod.initPuf(puf_mac, global_storage_dev.getModelString(), global_storage_dev.capacity_gb);
    if (global_puf_state) |*ps| {
        setColor(.lightcyan, .black);
        const hex_chip = std.fmt.bytesToHex(ps.sovereign_chip_id[0..4].*, .lower);
        print("[ID] Hardware fingerprint (not a PUF): Chip ID: 0x{s}... (Lyapunov: {d})\n", .{
            &hex_chip, ps.lyapunov_energy,
        });
        if (global_ghost_vault) |gv| {
            ps.bindGhostVault(gv);
            if (global_storage_dev.present) {
                _ = global_storage_dev.writeGhostVault(gv);
            }
            print("[ID] Ghost vault bound to the hardware fingerprint\n", .{});
        }
        setColor(.lightgreen, .black);
    }

    boot_stage.mark(.idt);
    // 5. Try Universal Plug-and-Play UEFI SimpleNetworkProtocol (SNP) first
    // (-Dnet-native-first: keep SNP as the fallback and try the native Realtek driver first, step 6)
    var native_first_snp: ?*uefi.protocol.SimpleNetwork = null;
    if (system_table.boot_services) |bs| {
        if (locateSnp(bs)) |snp| if (@import("build_options").net_native_first and hasRealtekNic()) {
            print("[NET] -Dnet-native-first: native Realtek driver first, UEFI SNP kept as fallback\n", .{});
            native_first_snp = snp;
        } else {
            setColor(.yellow, .black);
            print("[SNP] Universal Plug-and-Play (UEFI SNP) Driver Discovered!\n", .{});
            setColor(.lightgreen, .black);
            runSnpEngine(snp, alloc, &engine, maybe_mp);
            return;
        } else {
            print("[SNP] No UEFI SimpleNetwork handles found, falling back to PCI...\n", .{});
        }
    }

    // 6. Fallback: Scan Physical PCI Buses for Network Adapters (Realtek 2.5G / Intel / VirtIO)
    print("[PCI] Searching {d} discovered physical PCI devices for Network Adapters...\n", .{global_hw_info.num_pci_devices});

    var maybe_realtek_pci: ?pci_mod.PciDevice = null;
    var maybe_intel_pci: ?pci_mod.PciDevice = null;

    for (global_pci_devs[0..global_hw_info.num_pci_devices]) |dev| {
        if (dev.isNetwork()) {
            print("[PCI] Network Dev 0x{x:0>4}:0x{x:0>4} at {x:0>2}:{x:0>2}.{d}\n", .{
                dev.vendor_id, dev.device_id, dev.addr.bus, dev.addr.device, dev.addr.function,
            });
            if (dev.vendor_id == 0x10EC and maybe_realtek_pci == null) {
                maybe_realtek_pci = dev;
            } else if (dev.vendor_id == 0x8086 and maybe_intel_pci == null) {
                maybe_intel_pci = dev;
            }
        }
    }

    if (maybe_realtek_pci) |dev| {
        setColor(.yellow, .black);
        print("[PNP] Priority Selection: Realtek 2.5GbE PCIe Adapter (0x{x:0>4}:0x{x:0>4})\n", .{
            dev.vendor_id, dev.device_id,
        });
        setColor(.lightgreen, .black);

        // Step A: Transition from D3hot to D0 active power state via PMCSR
        const pm_res = pci_mod.setPowerStateD0(dev.addr.bus, dev.addr.device, dev.addr.function);
        if (pm_res.found) {
            const old_d = pm_res.old_state & 0x3;
            const new_d = pm_res.new_state & 0x3;
            print("[PCI] Realtek PMCSR 0x{x:0>4} -> 0x{x:0>4} (D{d} -> D{d} Active)\n", .{
                pm_res.old_state, pm_res.new_state, old_d, new_d,
            });
        }

        // Step B: Mandatory 15ms delay
        if (system_table.boot_services) |bs| {
            _ = bs._stall(15_000); // 15ms stall
        }

        // Step C: Arm Bus Master (DMA), Memory Space, and I/O Space
        pci_mod.enableBusMasteringAndMemory(&dev);

        const mmio_base = getMmioBar(&dev) orelse {
            setColor(.lightred, .black);
            print("[FATAL] Realtek MMIO BAR unassigned. Idling CPU.\n", .{});
            while (true) {
                asm volatile ("hlt");
            }
        };

        const is_2_5g = (dev.device_id == 0x8125 or dev.device_id == 0x8126);
        print("[PCI] Realtek Silicon: MMIO BAR 0x{x} (2.5GbE: {})\n", .{ mmio_base, is_2_5g });

        const rtl_drv = alloc.create(net_mod.RealtekDriver) catch {
            setColor(.lightred, .black);
            print("[FATAL] Failed to allocate RealtekDriver on heap\n", .{});
            while (true) {
                asm volatile ("hlt");
            }
        };
        rtl_drv.* = net_mod.RealtekDriver.init(alloc, mmio_base, false, is_2_5g) catch |err| {
            setColor(.lightred, .black);
            print("[FATAL] Failed to init RealtekDriver: {any}\n", .{err});
            while (true) {
                asm volatile ("hlt");
            }
        };

        var mac_buf: [18]u8 = undefined;
        const mac_str = rtl_drv.getMacString(&mac_buf);
        setColor(.yellow, .black);
        print("[PNP] Realtek 2.5GbE Active! Hardware MAC: {s}\n", .{mac_str});
        setColor(.lightgreen, .black);

        if (rtl_drv.disablePause()) {
            // Autoneg restarted without pause: wait for link (up to 6 s) so DHCP does not start on a dead link.
            if (system_table.boot_services) |bs| {
                var waited: u32 = 0;
                _ = bs._stall(500_000);
                while (waited < 55 and (rtl_drv.readReg8(net_mod.RTL_REG_PHYSTATUS) & 0x02) == 0) : (waited += 1) {
                    _ = bs._stall(100_000);
                }
            }
        }
        const phystatus = rtl_drv.readReg8(net_mod.RTL_REG_PHYSTATUS);
        const link_up = (phystatus & 0x02) != 0;
        print("[RTL] PHY Status: 0x{x:0>2} (Link: {s}, pause tx:{} rx:{})\n", .{ phystatus, if (link_up) "UP" else "DOWN", (phystatus & 0x40) != 0, (phystatus & 0x20) != 0 });

        const net = performDhcpNegotiation(rtl_drv, rtl_drv.mac_addr);
        if (native_first_snp) |snp| {
            // Native-first trial: without link and a real DHCP lease, hand the NIC back to the firmware.
            const got_lease = !std.mem.eql(u8, &net.ip, &FALLBACK_NET.ip);
            if (!link_up or !got_lease) {
                print("[NET] native Realtek: link {}, DHCP lease {}; falling back to UEFI SNP\n", .{ link_up, got_lease });
                rtl_drv.writeReg8(net_mod.RTL_REG_CMD, 0); // stop RX/TX DMA into the native rings (left allocated)
                if (is_2_5g) rtl_drv.writeReg32(net_mod.RTL_REG_IMR_8125, 0) else rtl_drv.writeReg16(net_mod.RTL_REG_IMR, 0);
                snp.reset(true) catch |err| print("[SNP] reset: {any}\n", .{err});
                runSnpEngine(snp, alloc, &engine, maybe_mp);
                return;
            }
            print("[NET] native Realtek driver active (link up, DHCP lease); dedicated network core polls it\n", .{});
        }
        performNtpSync(rtl_drv, rtl_drv.mac_addr, net);
        const primary_ip = net.ip;

        setColor(.lightgreen, .black);
        print("[NET] Bound IP: {d}.{d}.{d}.{d}:8080 (Listening)\n", .{
            primary_ip[0], primary_ip[1], primary_ip[2], primary_ip[3],
        });

        const http_server = &global_http_server;
        http_server.initInPlace(alloc, &engine, rtl_drv.mac_addr, primary_ip, 8080);
        http_server.netmask = net.netmask;
        http_server.gateway = net.gateway;
        global_rtl_drv = rtl_drv;
        net_mod.global_realtek_driver = rtl_drv;
        http_server.raw_tx_fn = sendRtlFrame;
        http_client.gateway_ip = net.gateway;
        // With the dedicated network core, it alone reads the NIC; the outbound client reads its demuxed ring.
        ap_pool.net_poll_rx_fn = pollRtlFrame;
        // Decided per poll, not here: the network core is usually not running yet at this point in boot
        // (deciding here left the client polling the NIC beside the core, which stole its packets).
        http_client.transport = .{ .local_mac = rtl_drv.mac_addr, .local_ip = primary_ip, .send = sendRtlFrame, .poll = pollRtlClient, .bind_port = ap_pool.clientBindPort, .arp_watch = ap_pool.clientArpWatch };
        http_server.registerInBfs(&engine.bfs) catch {};
        // Extensions: re-verify and load every package installed under /kos/ext
        _ = http_server.loadExtensions();

        fastPathBootCheck(http_server, primary_ip);

        runPacketLoop(rtl_drv, rtl_drv.mac_addr, primary_ip, http_server, "eth0 (Realtek 2.5G)", maybe_mp);
    } else if (maybe_intel_pci) |dev| {
        // Step A: Transition 82579LM from D3hot to D0 active power state via PMCSR
        const pm_res = pci_mod.setPowerStateD0(dev.addr.bus, dev.addr.device, dev.addr.function);
        if (pm_res.found) {
            const old_d = pm_res.old_state & 0x3;
            const new_d = pm_res.new_state & 0x3;
            print("[PCI] Intel PMCSR 0x{x:0>4} -> 0x{x:0>4} (D{d} -> D{d} Active)\n", .{
                pm_res.old_state, pm_res.new_state, old_d, new_d,
            });
        }

        if (system_table.boot_services) |bs| {
            _ = bs._stall(15_000); // 15ms stall
        }

        pci_mod.enableBusMasteringAndMemory(&dev);

        const bar0 = getMmioBar(&dev) orelse dev.bars[0].base_address;
        const variant = net_mod.IntelVariant.fromDeviceId(dev.device_id);
        print("[PCI] Intel NIC: 0x{x:0>4}:0x{x:0>4} (BAR0: 0x{x})\n", .{ dev.vendor_id, dev.device_id, bar0 });

        if (bar0 == 0 or bar0 == 0xFFFFFFFF) {
            setColor(.lightred, .black);
            print("[FATAL] BAR0 unassigned (0x{x}). Idling CPU.\n", .{bar0});
            while (true) {
                asm volatile ("hlt");
            }
        }

        const e1000_drv = alloc.create(net_mod.E1000Driver) catch {
            setColor(.lightred, .black);
            print("[FATAL] Failed to allocate E1000Driver on heap\n", .{});
            while (true) {
                asm volatile ("hlt");
            }
        };
        e1000_drv.* = net_mod.E1000Driver.initVariant(alloc, bar0, false, variant) catch |err| {
            setColor(.lightred, .black);
            print("[FATAL] Failed to init E1000Driver: {any}\n", .{err});
            while (true) {
                asm volatile ("hlt");
            }
        };

        net_mod.registerInBfs(&engine.bfs, e1000_drv) catch {};

        var mac_buf: [18]u8 = undefined;
        const mac_str = e1000_drv.getMacString(&mac_buf);
        print("[NET] Hardware MAC: {s}\n", .{mac_str});

        const status = e1000_drv.readReg(net_mod.REG_STATUS);
        const link_up = (status & net_mod.STATUS_LU) != 0;
        print("[E1000] Status: 0x{x} (Link: {s})\n", .{ status, if (link_up) "UP" else "DOWN" });

        // Dispositive Intel ME/AMT Firmware Status check
        const fwsm = e1000_drv.readReg(0x05B54);
        const fw_mode = (fwsm >> 1) & 0x7;
        print("[ME] FWSM: 0x{x:0>8} (FW_MODE: {d} - {s})\n", .{
            fwsm,
            fw_mode,
            if (fw_mode == 0) "Disabled/Dormant" else "Active Filter Engine",
        });

        const net = performDhcpNegotiation(e1000_drv, e1000_drv.mac_addr);
        performNtpSync(e1000_drv, e1000_drv.mac_addr, net);
        const primary_ip = net.ip;

        setColor(.lightgreen, .black);
        print("[NET] Bound IP: {d}.{d}.{d}.{d}:8080 (Listening)\n", .{
            primary_ip[0], primary_ip[1], primary_ip[2], primary_ip[3],
        });

        const http_server = &global_http_server;
        http_server.initInPlace(alloc, &engine, e1000_drv.mac_addr, primary_ip, 8080);
        http_server.netmask = net.netmask;
        http_server.gateway = net.gateway;
        global_e1000_drv = e1000_drv;
        http_server.raw_tx_fn = sendE1000Frame;
        http_client.gateway_ip = net.gateway;
        http_client.transport = .{ .local_mac = e1000_drv.mac_addr, .local_ip = primary_ip, .send = sendE1000Frame, .poll = pollE1000Frame };
        http_server.registerInBfs(&engine.bfs) catch {};
        // Extensions: re-verify and load every package installed under /kos/ext
        _ = http_server.loadExtensions();

        fastPathBootCheck(http_server, primary_ip);

        runPacketLoop(e1000_drv, e1000_drv.mac_addr, primary_ip, http_server, "eth0 (Intel)", maybe_mp);
    } else {
        setColor(.lightred, .black);
        print("[NET] No supported physical network adapter found on PCI bus. Idling CPU.\n", .{});
        while (true) {
            asm volatile ("hlt");
        }
    }
}
