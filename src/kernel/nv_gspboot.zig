//! Turing GSP bring-up, day 4b: boot GSP-RM 535.113.01 on bare metal.
//! Mirrors nouveau: gsp/tu102.c (tu102_gsp_oneinit, booter), gsp/rm/r535/gsp.c (radix3, libos, rmargs,
//! shared queues, run_cpu_sequencer, r535_gsp_init) and gsp/rm/r535/rpc.c (queue element format).
//! Precondition: FWSEC-FRTS ran this power cycle (WPR2 hi bound non-zero), firmware fetched (/api/nv/gspfw).

const std = @import("std");
const builtin = @import("builtin");
const volta = @import("volta.zig");
const pci = @import("pci.zig");
const gsp = @import("nv_gsp.zig");
const gpfifo = @import("gpfifo.zig");
const sass = @import("sass.zig");

const GSP: usize = 0x110000;
const SEC2: usize = 0x840000;
const PAGE: usize = 0x1000;

// ---- NVIDIA structs (nouveau rm/r535/nvrm/gsp.h, C layout) ----
const GspFwWprMeta = extern struct {
    magic: u64 = 0xdc3aae21371a60b3,
    revision: u64 = 1,
    sysmemAddrOfRadix3Elf: u64 = 0,
    sizeOfRadix3Elf: u64 = 0,
    sysmemAddrOfBootloader: u64 = 0,
    sizeOfBootloader: u64 = 0,
    bootloaderCodeOffset: u64 = 0,
    bootloaderDataOffset: u64 = 0,
    bootloaderManifestOffset: u64 = 0,
    sysmemAddrOfSignature: u64 = 0,
    sizeOfSignature: u64 = 0,
    gspFwRsvdStart: u64 = 0,
    nonWprHeapOffset: u64 = 0,
    nonWprHeapSize: u64 = 0,
    gspFwWprStart: u64 = 0,
    gspFwHeapOffset: u64 = 0,
    gspFwHeapSize: u64 = 0,
    gspFwOffset: u64 = 0,
    bootBinOffset: u64 = 0,
    frtsOffset: u64 = 0,
    frtsSize: u64 = 0,
    gspFwWprEnd: u64 = 0,
    fbSize: u64 = 0,
    vgaWorkspaceOffset: u64 = 0,
    vgaWorkspaceSize: u64 = 0,
    bootCount: u64 = 0,
    partitionRpcAddr: u64 = 0,
    partitionRpcRequestOffset: u16 = 0,
    partitionRpcReplyOffset: u16 = 0,
    elfCodeOffset: u32 = 0,
    elfDataOffset: u32 = 0,
    elfCodeSize: u32 = 0,
    elfDataSize: u32 = 0,
    lsUcodeVersion: u32 = 0,
    gspFwHeapVfPartitionCount: u8 = 0,
    padding: [7]u8 = .{0} ** 7,
    verified: u64 = 0,
};

const LibosRegion = extern struct { id8: u64, pa: u64, size: u64, kind: u8, loc: u8 };

const MsgqTxHeader = extern struct { version: u32, size: u32, msgSize: u32, msgCount: u32, writePtr: u32, flags: u32, rxHdrOff: u32, entryOff: u32 };

const GspArgumentsCached = extern struct {
    sharedMemPhysAddr: u64,
    pageTableEntryCount: u32,
    cmdQueueOffset: u64,
    statQueueOffset: u64,
    locklessCmdQueueOffset: u64 = 0,
    locklessStatQueueOffset: u64 = 0,
    oldLevel: u32 = 0,
    flags: u32 = 0,
    bInPMTransition: u8 = 0,
    gpuInstance: u32 = 0,
    profilerPa: u64 = 0,
    profilerSize: u64 = 0,
};

const BusInfo = extern struct { deviceID: u16 = 0, vendorID: u16 = 0, subdeviceID: u16 = 0, subvendorID: u16 = 0, revisionID: u8 = 0 };
const MuxElem = extern struct { acpiId: u32 = 0, mode: u32 = 0, status: u32 = 0 };
const AcpiMethodData = extern struct {
    bValid: u8 = 0,
    dod_status: u32 = 0,
    dod_len: u32 = 0,
    dod_list: [16]u32 = .{0} ** 16,
    jt_status: u32 = 0,
    jt_caps: u32 = 0,
    jt_rev: u16 = 0,
    jt_sbios: u8 = 0,
    mux_len: u32 = 0,
    mux_mode: [16]MuxElem = .{MuxElem{}} ** 16,
    mux_part: [16]MuxElem = .{MuxElem{}} ** 16,
    caps_status: u32 = 0,
    caps_optimus: u32 = 0,
};
const GspVfInfo = extern struct { totalVFs: u32 = 0, firstVFOffset: u32 = 0, bar0: u64 = 0, bar1: u64 = 0, bar2: u64 = 0, b0: u8 = 0, b1: u8 = 0, b2: u8 = 0 };
const GspSystemInfo = extern struct {
    gpuPhysAddr: u64 = 0,
    gpuPhysFbAddr: u64 = 0,
    gpuPhysInstAddr: u64 = 0,
    nvDomainBusDeviceFunc: u64 = 0,
    simAccessBufPhysAddr: u64 = 0,
    pcieAtomicsOpMask: u64 = 0,
    consoleMemSize: u64 = 0,
    maxUserVa: u64 = 0,
    pciConfigMirrorBase: u32 = 0,
    pciConfigMirrorSize: u32 = 0,
    oorArch: u8 = 0,
    clPdbProperties: u64 = 0,
    Chipset: u32 = 0,
    bools: [6]u8 = .{0} ** 6,
    upstreamAddressValid: u8 = 0,
    FHBBusInfo: BusInfo = .{},
    chipsetIDInfo: BusInfo = .{},
    acpi: AcpiMethodData = .{},
    hypervisorType: u32 = 0,
    bIsPassthru: u8 = 0,
    sysTimerOffsetNs: u64 = 0,
    vf: GspVfInfo = .{},
};

// ---- DMA memory (UEFI pages are identity-mapped: pointer == physical address) ----
const Mem = struct {
    buf: []u8 = &.{},
    fn addr(m: Mem) u64 {
        return @intFromPtr(m.buf.ptr);
    }
};

fn alloc(bytes: usize) ?Mem {
    const n = (bytes + PAGE - 1) & ~(PAGE - 1);
    if (builtin.os.tag != .uefi) return null;
    const bs = std.os.uefi.system_table.boot_services orelse return null;
    const pages = bs.allocatePages(.any, .loader_data, n / PAGE) catch return null;
    const p: [*]u8 = @ptrCast(pages.ptr);
    @memset(p[0..n], 0);
    return .{ .buf = p[0..n] };
}

fn put(comptime T: type, m: Mem, off: usize, v: T) void {
    std.mem.writeInt(T, m.buf[off..][0..@sizeOf(T)], v, .little);
}

fn rd32(b: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, b[off..][0..4], .little);
}

fn waitReg(dev: volta.VoltaDevice, reg: usize, m: u32, want: u32, us: u32) bool {
    var t: u32 = 0;
    while (t < us / 10 + 1) : (t += 1) {
        if (dev.rd(reg) & m == want) return true;
        volta.stallMicroseconds(10);
    }
    return false;
}

fn mask(dev: volta.VoltaDevice, reg: usize, m: u32, v: u32) void {
    dev.wr(reg, (dev.rd(reg) & ~m) | v);
}

/// gm200_flcn_disable (minus PMC) + gp102_flcn_reset_eng + gm200_flcn_enable
fn falconReset(dev: volta.VoltaDevice, base: usize) bool {
    mask(dev, base + 0x048, 3, 0);
    dev.wr(base + 0x014, 0xffffffff);
    return falconResetEng(dev, base);
}

fn falconResetEng(dev: volta.VoltaDevice, base: usize) bool {
    mask(dev, base + 0x3c0, 1, 1);
    volta.stallMicroseconds(10);
    mask(dev, base + 0x3c0, 1, 0);
    const ok = waitReg(dev, base + 0x10c, 0x6, 0, 10000);
    dev.wr(base + 0x084, dev.rd(0));
    return ok;
}

fn falconStart(dev: volta.VoltaDevice, base: usize) void {
    if (dev.rd(base + 0x100) & 0x40 != 0) dev.wr(base + 0x130, 2) else dev.wr(base + 0x100, 2);
}

fn pioImem(dev: volta.VoltaDevice, base: usize, addr: u32, data: []const u8, secure: bool) void {
    dev.wr(base + 0x180, (1 << 24) | (if (secure) @as(u32, 1 << 28) else 0) | addr);
    var k: usize = 0;
    var tag = addr >> 8;
    const n = (data.len + 0xff) & ~@as(usize, 0xff);
    while (k < n) : (k += 4) {
        if (k & 0xff == 0) {
            dev.wr(base + 0x188, tag);
            tag += 1;
        }
        dev.wr(base + 0x184, if (k + 4 <= data.len) rd32(data, k) else 0);
    }
}

fn pioDmem(dev: volta.VoltaDevice, base: usize, addr: u32, data: []const u8) void {
    dev.wr(base + 0x1c0, (1 << 24) | addr);
    var k: usize = 0;
    while (k + 4 <= data.len) : (k += 4) dev.wr(base + 0x1c4, rd32(data, k));
}

// ---- state kept across calls ----
const State = struct {
    fw: Mem = .{},
    lvl0: Mem = .{},
    lvl1: Mem = .{},
    lvl2: Mem = .{},
    sig: Mem = .{},
    boot: Mem = .{},
    meta: Mem = .{},
    libos: Mem = .{},
    loginit: Mem = .{},
    logintr: Mem = .{},
    logrm: Mem = .{},
    rmargs: Mem = .{},
    shm: Mem = .{},
    booter_img: Mem = .{},
    flush: Mem = .{},
    seq: u32 = 0,
};
var st: State = .{};

const SHM_PTES: usize = PAGE; // 129 PTEs fit in one page
const Q_SIZE: usize = 0x40000;
const CMDQ: usize = SHM_PTES;
const MSGQ: usize = SHM_PTES + Q_SIZE;
const ELEM_HDR: usize = 48; // r535_gsp_msg header before rpc
const RPC_HDR: usize = 32;
var push_buf: [PAGE * 8]u8 align(8) = undefined; // off the (small) HTTP handler stack

fn cmdqPush(func: u32, payload: []const u8) bool {
    const shm = st.shm;
    const tx: *align(1) MsgqTxHeader = @ptrCast(shm.buf[CMDQ..].ptr);
    const rpc_len = (RPC_HDR + payload.len + 7) & ~@as(usize, 7);
    const len = (ELEM_HDR + rpc_len + PAGE - 1) & ~(PAGE - 1);
    if (len > PAGE * 8) return false;
    const msg = &push_buf;
    @memset(msg, 0);
    std.mem.writeInt(u32, msg[36..40], st.seq, .little); // sequence
    st.seq += 1;
    std.mem.writeInt(u32, msg[40..44], @intCast(len / PAGE), .little); // elem_count
    const r = msg[ELEM_HDR..];
    std.mem.writeInt(u32, r[0..4], 0x03000000, .little);
    std.mem.writeInt(u32, r[4..8], ('C' << 24) | ('P' << 16) | ('R' << 8) | 'V', .little);
    std.mem.writeInt(u32, r[8..12], @intCast(RPC_HDR + payload.len), .little);
    std.mem.writeInt(u32, r[12..16], func, .little);
    std.mem.writeInt(u32, r[16..20], 0xffffffff, .little);
    std.mem.writeInt(u32, r[20..24], 0xffffffff, .little);
    @memcpy(r[RPC_HDR..][0..payload.len], payload);
    var csum: u64 = 0;
    var i: usize = 0;
    while (i < len) : (i += 8) csum ^= std.mem.readInt(u64, msg[i..][0..8], .little);
    std.mem.writeInt(u32, msg[32..36], @truncate((csum >> 32) ^ csum), .little);
    var wptr = tx.writePtr;
    var off: usize = 0;
    while (off < len) : (off += PAGE) {
        @memcpy(shm.buf[CMDQ + PAGE + wptr * PAGE ..][0..PAGE], msg[off..][0..PAGE]);
        wptr += 1;
        if (wptr == tx.msgCount) wptr = 0;
    }
    // Plain stores are not ordered against the MMIO doorbell: fence the element, then the write pointer.
    asm volatile ("mfence" ::: .{ .memory = true });
    @as(*align(1) volatile u32, &tx.writePtr).* = wptr;
    asm volatile ("mfence" ::: .{ .memory = true });
    return true;
}

/// Builds every sysmem structure GSP-RM needs. Returns an error string or null.
fn prepare(dev: volta.VoltaDevice, lay: *const Layout, gdev: pci.PciDevice) ?[]const u8 {
    const elf = gsp.gsp_elf.data;
    const image = gsp.elfSection(elf, ".fwimage") orelse return "no .fwimage";
    const sig = gsp.elfSection(elf, ".fwsignature_tu10x") orelse return "no .fwsignature_tu10x";

    // Firmware image + radix3 (lvl0 -> lvl1 -> lvl2 -> image pages).
    st.fw = alloc(image.len) orelse return "alloc fw";
    @memcpy(st.fw.buf[0..image.len], image);
    const pages = (image.len + PAGE - 1) / PAGE;
    st.lvl0 = alloc(PAGE) orelse return "alloc lvl0";
    st.lvl1 = alloc(PAGE) orelse return "alloc lvl1";
    st.lvl2 = alloc(pages * 8) orelse return "alloc lvl2";
    if (st.lvl2.buf.len / PAGE > 512) return "image too big for radix3";
    put(u64, st.lvl0, 0, st.lvl1.addr());
    for (0..st.lvl2.buf.len / PAGE) |k| put(u64, st.lvl1, k * 8, st.lvl2.addr() + k * PAGE);
    for (0..pages) |k| put(u64, st.lvl2, k * 8, st.fw.addr() + k * PAGE);

    st.sig = alloc(sig.len) orelse return "alloc sig";
    @memcpy(st.sig.buf[0..sig.len], sig);

    // RISC-V bootloader: nvfw_bin_hdr + RM_RISCV_UCODE_DESC.
    const bl = gsp.bootloader.data;
    const bl_hdr = rd32(bl, 12);
    const bl_data_off = rd32(bl, 16);
    const bl_data_size = rd32(bl, 20);
    st.boot = alloc(bl_data_size) orelse return "alloc boot";
    @memcpy(st.boot.buf[0..bl_data_size], bl[bl_data_off..][0..bl_data_size]);

    // WPR meta.
    st.meta = alloc(@sizeOf(GspFwWprMeta)) orelse return "alloc meta";
    const meta: *align(1) GspFwWprMeta = @ptrCast(st.meta.buf.ptr);
    meta.* = .{
        .sysmemAddrOfRadix3Elf = st.lvl0.addr(),
        .sizeOfRadix3Elf = image.len,
        .sysmemAddrOfBootloader = st.boot.addr(),
        .sizeOfBootloader = bl_data_size,
        .bootloaderCodeOffset = rd32(bl, bl_hdr + 48), // monitorCodeOffset
        .bootloaderDataOffset = rd32(bl, bl_hdr + 40), // monitorDataOffset
        .bootloaderManifestOffset = rd32(bl, bl_hdr + 32), // manifestOffset
        .sysmemAddrOfSignature = st.sig.addr(),
        .sizeOfSignature = sig.len,
        .gspFwRsvdStart = lay.heap_addr,
        .nonWprHeapOffset = lay.heap_addr,
        .nonWprHeapSize = 0x100000,
        .gspFwWprStart = lay.wpr2_addr,
        .gspFwHeapOffset = lay.wpr_heap_addr,
        .gspFwHeapSize = lay.wpr_heap_size,
        .gspFwOffset = lay.elf_addr,
        .bootBinOffset = lay.boot_addr,
        .frtsOffset = lay.frts_addr,
        .frtsSize = 0x100000,
        .gspFwWprEnd = lay.bios_addr & ~@as(u64, 0x1ffff),
        .fbSize = lay.fb,
        .vgaWorkspaceOffset = lay.bios_addr,
        .vgaWorkspaceSize = lay.fb - lay.bios_addr,
    };

    // LIBOS log buffers (PTE array from u64 index 1) + RMARGS.
    st.libos = alloc(PAGE) orelse return "alloc libos";
    st.loginit = alloc(0x10000) orelse return "alloc loginit";
    st.logintr = alloc(0x10000) orelse return "alloc logintr";
    st.logrm = alloc(0x10000) orelse return "alloc logrm";
    st.rmargs = alloc(PAGE) orelse return "alloc rmargs";
    const regions = [_]struct { name: []const u8, m: Mem, ptes: bool }{
        .{ .name = "LOGINIT", .m = st.loginit, .ptes = true },
        .{ .name = "LOGINTR", .m = st.logintr, .ptes = true },
        .{ .name = "LOGRM", .m = st.logrm, .ptes = true },
        .{ .name = "RMARGS", .m = st.rmargs, .ptes = false },
    };
    const args: [*]align(1) LibosRegion = @ptrCast(st.libos.buf.ptr);
    for (regions, 0..) |r, k| {
        var id: u64 = 0;
        for (r.name) |c| id = (id << 8) | c;
        args[k] = .{ .id8 = id, .pa = r.m.addr(), .size = r.m.buf.len, .kind = 1, .loc = 1 };
        if (r.ptes) for (0..r.m.buf.len / PAGE) |p| put(u64, r.m, 8 + p * 8, r.m.addr() + p * PAGE);
    }

    // Shared cmd/msg queues: [PTE page][cmdq 256K][msgq 256K]; 128 + 1 PTEs.
    st.shm = alloc(SHM_PTES + 2 * Q_SIZE) orelse return "alloc shm";
    const nptes: u32 = 129;
    for (0..nptes) |k| put(u64, st.shm, k * 8, st.shm.addr() + k * PAGE);
    const tx: *align(1) MsgqTxHeader = @ptrCast(st.shm.buf[CMDQ..].ptr);
    tx.* = .{ .version = 0, .size = Q_SIZE, .entryOff = PAGE, .msgSize = PAGE, .msgCount = (Q_SIZE - PAGE) / PAGE, .writePtr = 0, .flags = 1, .rxHdrOff = @sizeOf(MsgqTxHeader) };
    const ra: *align(1) GspArgumentsCached = @ptrCast(st.rmargs.buf.ptr);
    ra.* = .{ .sharedMemPhysAddr = st.shm.addr(), .pageTableEntryCount = nptes, .cmdQueueOffset = CMDQ, .statQueueOffset = MSGQ };

    // Queue GSP_SET_SYSTEM_INFO (72) and an empty SET_REGISTRY (73) before boot, as nouveau does.
    var info = GspSystemInfo{
        .gpuPhysAddr = gdev.bars[0].base_address,
        .gpuPhysFbAddr = gdev.bars[1].base_address,
        .gpuPhysInstAddr = gdev.bars[3].base_address,
        .nvDomainBusDeviceFunc = (@as(u64, gdev.addr.bus) << 8) | (@as(u64, gdev.addr.device) << 3) | gdev.addr.function,
        .maxUserVa = 0x7ffffffff000,
        .pciConfigMirrorBase = 0x088000,
        .pciConfigMirrorSize = 0x1000,
    };
    if (!cmdqPush(72, std.mem.asBytes(&info))) return "push system info";
    const reg = [_]u8{ 8, 0, 0, 0, 0, 0, 0, 0 }; // PACKED_REGISTRY_TABLE {size 8, numEntries 0}
    if (!cmdqPush(73, &reg)) return "push registry";
    _ = dev;
    return null;
}

const Layout = struct {
    fb: u64,
    bios_addr: u64,
    frts_addr: u64,
    boot_addr: u64,
    elf_addr: u64,
    wpr_heap_addr: u64,
    wpr_heap_size: u64,
    wpr2_addr: u64,
    heap_addr: u64,
};

fn layout(dev: volta.VoltaDevice, boot_size: u64, elf_size: u64) Layout {
    const r = dev.rd(0x100ce0);
    var fb: u64 = @as(u64, (r >> 4) & 0x3f) << @intCast((r & 0xf) + 20);
    if (r & 0x40000000 != 0) fb = fb / 16 * 15;
    const v = dev.rd(0x625f04);
    var bios = fb - 0x100000;
    if (v & 0x8 != 0) {
        const a = @as(u64, v & 0xffffff00) << 8;
        bios = if (a < bios) fb - 0x20000 else a;
    }
    const frts = (bios & ~@as(u64, 0x1ffff)) - 0x100000;
    const boot_a = (frts - boot_size) & ~@as(u64, 0xfff);
    const elf = (boot_a - elf_size) & ~@as(u64, 0xffff);
    const gb = (fb + (1 << 30) - 1) >> 30;
    const align1m = struct {
        fn f(x: u64) u64 {
            return (x + 0xfffff) & ~@as(u64, 0xfffff);
        }
    }.f;
    const heap_size = @max((8 << 20) + align1m((96 << 10) * gb) + align1m((48 << 10) * 2048), 64);
    const heap_addr = (elf - heap_size) & ~@as(u64, 0xfffff);
    const heap_size2 = (elf - heap_addr) & ~@as(u64, 0xfffff);
    const wpr2 = (heap_addr - @sizeOf(GspFwWprMeta)) & ~@as(u64, 0xfffff);
    return .{ .fb = fb, .bios_addr = bios, .frts_addr = frts, .boot_addr = boot_a, .elf_addr = elf, .wpr_heap_addr = heap_addr, .wpr_heap_size = heap_size2, .wpr2_addr = wpr2, .heap_addr = wpr2 - 0x100000 };
}

/// booter_load on SEC2 (tu102_gsp_booter_ctor + gm200_flcn_fw_load/boot). Returns SEC2 mbox0 (0 = OK).
fn runBooter(dev: volta.VoltaDevice, w: anytype) !bool {
    const b = gsp.booter_load.data;
    const hdr_off = rd32(b, 12);
    const data_off = rd32(b, 16);
    const data_size = rd32(b, 20);
    const hs = b[hdr_off..]; // nvfw_hs_header_v2
    const sig_prod_off = rd32(hs, 0);
    const sig_prod_size = rd32(hs, 4);
    const loc = rd32(b, rd32(hs, 8));
    const sig = rd32(b, rd32(hs, 12));
    const cnt = rd32(b, rd32(hs, 24));
    const lh = b[rd32(hs, 28)..]; // nvfw_hs_load_header_v2
    const os_code_off = rd32(lh, 0);
    const os_code_size = rd32(lh, 4);
    const os_data_off = rd32(lh, 8);
    const os_data_size = rd32(lh, 12);
    const app_off = rd32(lh, 20);
    const app_size = rd32(lh, 24);
    if (cnt == 0) return error.BadBooter;
    const sig_size = sig_prod_size / cnt;
    st.booter_img = alloc(data_size) orelse return error.OutOfMemory;
    const img = st.booter_img.buf[0..data_size];
    @memcpy(img, b[data_off..][0..data_size]);
    @memcpy(img[loc..][0..sig_size], b[sig_prod_off + sig ..][0..sig_size]); // nvkm_falcon_fw_patch, idx 0
    try w.print(",\"booter\":{{\"size\":{d},\"cnt\":{d},\"sig_size\":{d},\"loc\":\"0x{x}\",\"os_code\":[\"0x{x}\",\"0x{x}\"],\"app\":[\"0x{x}\",\"0x{x}\"],\"os_data\":[\"0x{x}\",\"0x{x}\"],\"sec2_debug\":\"0x{x:0>8}\"}}", .{ data_size, cnt, sig_size, loc, os_code_off, os_code_size, app_off, app_size, os_data_off, os_data_size, dev.rd(SEC2 + 0x408) });

    const scrub = falconReset(dev, SEC2);
    mask(dev, SEC2 + 0x624, 0x80, 0x80);
    dev.wr(SEC2 + 0x10c, 0);
    pioImem(dev, SEC2, os_code_off, img[0..os_code_size], false); // nmem
    pioImem(dev, SEC2, app_off, img[os_code_size..][0..app_size], true); // secure app
    pioDmem(dev, SEC2, 0, img[os_data_off..][0..os_data_size]);
    const m = st.meta.addr();
    dev.wr(SEC2 + 0x040, @truncate(m));
    dev.wr(SEC2 + 0x044, @truncate(m >> 32));
    dev.wr(SEC2 + 0x104, os_code_off);
    dev.wr(SEC2 + 0x100, 2);
    const halted = waitReg(dev, SEC2 + 0x100, 0x10, 0x10, 2_000_000);
    const mb0 = dev.rd(SEC2 + 0x040);
    try w.print(",\"sec2\":{{\"scrubbed\":{},\"halted\":{},\"mbox0\":\"0x{x:0>8}\",\"mbox1\":\"0x{x:0>8}\",\"cpuctl\":\"0x{x:0>8}\"}}", .{ scrub, halted, mb0, dev.rd(SEC2 + 0x044), dev.rd(SEC2 + 0x100) });
    return halted and mb0 == 0;
}

/// GSP_RUN_CPU_SEQUENCER (r535_gsp_msg_run_cpu_sequencer).
fn runSequencer(dev: volta.VoltaDevice, p: []u8, app_version: u32) u32 {
    const cmd_index = rd32(p, 4);
    var ptr: usize = 0;
    var n: u32 = 0;
    const cb = p[40..];
    while (ptr < cmd_index) : (n += 1) {
        const op = rd32(cb, ptr * 4);
        const a = cb[(ptr + 1) * 4 ..];
        ptr += 1 + @as(usize, switch (op) {
            0 => 2,
            1 => 3,
            2 => 5,
            3 => 1,
            4 => 2,
            else => 0,
        });
        switch (op) {
            0 => dev.wr(rd32(a, 0), rd32(a, 4)),
            1 => mask(dev, rd32(a, 0), rd32(a, 4), rd32(a, 8)),
            2 => {
                const to = rd32(a, 12);
                _ = waitReg(dev, rd32(a, 0), rd32(a, 4), rd32(a, 8), if (to == 0) 4_000_000 else to);
            },
            3 => volta.stallMicroseconds(rd32(a, 0)),
            4 => std.mem.writeInt(u32, p[8 + rd32(a, 4) * 4 ..][0..4], dev.rd(rd32(a, 0)), .little),
            5 => {
                _ = falconReset(dev, GSP);
                mask(dev, GSP + 0x624, 0x80, 0x80);
                dev.wr(GSP + 0x10c, 0);
            },
            6 => falconStart(dev, GSP),
            7 => _ = waitReg(dev, GSP + 0x100, 0x10, 0x10, 2_000_000),
            8 => {
                _ = falconResetEng(dev, GSP);
                dev.wr(GSP + 0x040, @truncate(st.libos.addr()));
                dev.wr(GSP + 0x044, @truncate(st.libos.addr() >> 32));
                falconStart(dev, SEC2);
                _ = waitReg(dev, 0x1180f8, 0x04000000, 0x04000000, 2_000_000);
                dev.wr(GSP + 0x080, app_version);
            },
            else => return n | 0x80000000,
        }
    }
    return n;
}

/// POST /api/nv/gspboot
pub fn boot(dev: volta.VoltaDevice, w: anytype) !void {
    if (!dev.found) return w.writeAll("{\"status\":\"error\",\"message\":\"no NVIDIA display device\"}");
    if (gsp.gsp_elf.data.len == 0 or gsp.booter_load.data.len == 0 or gsp.bootloader.data.len == 0)
        return w.writeAll("{\"status\":\"error\",\"message\":\"firmware not fetched; POST /api/nv/gspfw first\"}");
    const wpr_hi = dev.rd(0x1fa828);
    try w.print("{{\"wpr2\":[\"0x{x:0>8}\",\"0x{x:0>8}\"]", .{ dev.rd(0x1fa824), wpr_hi });
    if (wpr_hi == 0) return w.writeAll(",\"status\":\"error\",\"message\":\"WPR2 not up; POST /api/nv/frts first\"}");
    if (st.meta.buf.len != 0) return w.writeAll(",\"status\":\"error\",\"message\":\"already attempted this boot; reboot Kyaotik and power-cycle the GPU\"}");

    // PCI: bus master on (GSP DMAs from sysmem) and BAR addresses for system info.
    var devs: [pci.MAX_PCI_DEVICES]pci.PciDevice = undefined;
    const n = pci.scanAllBuses(&devs);
    var gdev: ?pci.PciDevice = null;
    for (devs[0..n]) |d| if (d.vendor_id == 0x10DE and d.class_code == 0x03) {
        gdev = d;
        break;
    };
    const g = gdev orelse return w.writeAll(",\"status\":\"error\",\"message\":\"pci rescan\"}");
    const cmd = pci.readConfigU16(g.addr.bus, g.addr.device, g.addr.function, 0x04);
    pci.writeConfigU16(g.addr.bus, g.addr.device, g.addr.function, 0x04, cmd | 0x6);

    const bl = gsp.bootloader.data;
    const bl_hdr = rd32(bl, 12);
    const app_version = rd32(bl, bl_hdr + 28);
    app_ver = app_version;
    const image = gsp.elfSection(gsp.gsp_elf.data, ".fwimage") orelse return w.writeAll(",\"status\":\"error\",\"message\":\"no .fwimage\"}");
    const lay = layout(dev, rd32(bl, 20), image.len);
    try w.print(",\"layout\":{{\"fb\":\"0x{x}\",\"bios\":\"0x{x}\",\"frts\":\"0x{x}\",\"boot\":\"0x{x}\",\"elf\":\"0x{x}\",\"wpr_heap\":[\"0x{x}\",\"0x{x}\"],\"wpr2\":\"0x{x}\",\"heap\":\"0x{x}\"}},\"app_version\":\"0x{x}\",\"bars\":[\"0x{x}\",\"0x{x}\",\"0x{x}\"]", .{ lay.fb, lay.bios_addr, lay.frts_addr, lay.boot_addr, lay.elf_addr, lay.wpr_heap_addr, lay.wpr_heap_size, lay.wpr2_addr, lay.heap_addr, app_version, g.bars[0].base_address, g.bars[1].base_address, g.bars[3].base_address });

    if (prepare(dev, &lay, g)) |err| return w.print(",\"status\":\"error\",\"message\":\"{s}\"}}", .{err});
    try w.print(",\"sysmem\":{{\"lvl0\":\"0x{x}\",\"meta\":\"0x{x}\",\"libos\":\"0x{x}\",\"shm\":\"0x{x}\",\"fw\":\"0x{x}\"}}", .{ st.lvl0.addr(), st.meta.addr(), st.libos.addr(), st.shm.addr(), st.fw.addr() });

    // Sysmem flush page (NV_PFB_NISO_FLUSH_SYSMEM_ADDR = pa >> 8; nouveau gf100_fb_sysmem_flush_page_init,
    // RM kmemsysProgramSysmemFlushBuffer_GM107). GSP-RM asserts it is valid; Kyaotik never set it.
    st.flush = alloc(PAGE) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"flush page alloc\"}");
    dev.wr(0x100c10, @truncate(st.flush.addr() >> 8));
    try w.print(",\"flush_sysmem\":\"0x{x:0>8}\"", .{dev.rd(0x100c10)});

    // tu102_gsp_oneinit tail: reset GSP (RISC-V mode) and hand it the LIBOS args.
    _ = falconResetEng(dev, GSP);
    dev.wr(GSP + 0x040, @truncate(st.libos.addr()));
    dev.wr(GSP + 0x044, @truncate(st.libos.addr() >> 32));

    if (!try runBooter(dev, w)) return w.writeAll(",\"status\":\"FAIL\",\"stage\":\"booter\"}");

    // r535_gsp_init
    dev.wr(GSP + 0x080, app_version);
    const riscv = dev.rd(GSP + 0x1000 + 0x240);
    try w.print(",\"riscv_active\":{},\"riscv_240\":\"0x{x:0>8}\"", .{ riscv & 1 != 0, riscv });

    // Poll the status queue (up to ~10 s) for GSP_INIT_DONE (0x1001), servicing the CPU sequencer (0x1002).
    const shm = st.shm;
    const msgq_tx: *align(1) volatile MsgqTxHeader = @ptrCast(shm.buf[MSGQ..].ptr);
    const msgq_rptr: *align(1) volatile u32 = @ptrCast(shm.buf[CMDQ + 32 ..].ptr);
    try w.writeAll(",\"msgs\":[");
    var got: u32 = 0;
    var done = false;
    var t: u32 = 0;
    while (t < 100_000 and !done) : (t += 1) {
        const cnt = (Q_SIZE - PAGE) / PAGE;
        const rp = msgq_rptr.*;
        if (msgq_tx.writePtr == rp or msgq_tx.msgCount == 0) {
            volta.stallMicroseconds(100);
            continue;
        }
        const e = shm.buf[MSGQ + PAGE + @as(usize, rp) * PAGE ..];
        const r = e[ELEM_HDR..];
        const func = rd32(r, 12);
        const len = rd32(r, 8);
        const elems = rd32(e, 40);
        var extra: u32 = 0;
        if (func == 0x1002) extra = runSequencer(dev, r[RPC_HDR..], app_version);
        if (func == 0x1001) done = true;
        if (got < 24) {
            if (got > 0) try w.writeAll(",");
            try w.print("[\"0x{x}\",{d},{d},\"0x{x}\"]", .{ func, len, elems, extra });
        }
        got += 1;
        msgq_rptr.* = @intCast((rp + @max(elems, 1)) % cnt);
    }
    try w.print("],\"msg_count\":{d},\"gsp_cpuctl\":\"0x{x:0>8}\",\"gsp_mbox0\":\"0x{x:0>8}\",\"loginit_put\":{d},\"logrm_put\":{d},\"status\":\"{s}\"}}", .{ got, dev.rd(GSP + 0x100), dev.rd(GSP + 0x040), std.mem.readInt(u64, st.loginit.buf[0..8], .little), std.mem.readInt(u64, st.logrm.buf[0..8], .little), if (done) "PASS" else "FAIL" });
    gsp_running = done;
}

var app_ver: u32 = 0;
var gsp_running = false;
var reply_buf: [PAGE * 16]u8 align(8) = undefined;

// ---- day 6: first host -> GSP RPC with a reply ----
const FbRegion = extern struct { base: u64, limit: u64, reserved: u64, performance: u32, supportCompressed: u8, supportISO: u8, bProtected: u8, blackList: [17]u8 };
const GspStaticConfigInfo = extern struct {
    grCapsBits: [23]u8,
    gid_index: u32,
    gid_flags: u32,
    gid_length: u32,
    gid_data: [256]u8,
    gpcMask: u32,
    tpcInfo: [32][2]u32,
    zcullInfo: [32][2]u32,
    sku_board: u32,
    sku_chars: [24]u8,
    sku_cycle: u32,
    numFBRegions: u32,
    fbRegion: [16]FbRegion,
    computeBranding: u32,
    // NV0080_CTRL_GPU_GET_SRIOV_CAPS_PARAMS is a nested 8-aligned struct: it starts at an 8-byte boundary
    // (flattening it put every later field 8 bytes early).
    sriov: extern struct { u32s: [3]u32, u64s: [6]u64, bools: [7]u8 },
    sriovMaxGfid: u32,
    engineCaps: [2]u32,
    sm_info: [9]u32,
    poisonFuseEnabled: u8,
    fb_length: u64,
    fbio_mask: u32,
    fb_bus_width: u32,
    fb_ram_type: u32,
    fbp_mask: u32,
    l2_cache_size: u32,
    gfxpBufferSize: [5]u32,
    gfxpBufferAlignment: [5]u32,
    gpuNameString: [64]u8,
    gpuShortNameString: [64]u8,
    gpuNameString_Unicode: [64]u16,
    sku_bools: [12]u8,
    bar1PdeBase: u64,
    bar2PdeBase: u64,
    bVbiosValid: u8,
    vbiosSubVendor: u32,
    vbiosSubDevice: u32,
    misc_bools: [3]u8,
    heads: [2]u32,
    maxres: [3]u32,
    displaylessMaxPixels: u64,
    hInternalClient: u32,
    hInternalDevice: u32,
    hInternalSubdevice: u32,
    tail_bools: [3]u8,
};
comptime { // offsets from 535.113.01 gsp_static_config.h (C layout)
    std.debug.assert(@offsetOf(GspStaticConfigInfo, "sriov") == 1624);
    std.debug.assert(@offsetOf(GspStaticConfigInfo, "fb_length") == 1752);
    std.debug.assert(@offsetOf(GspStaticConfigInfo, "hInternalClient") == 2152);
    std.debug.assert(@sizeOf(GspStaticConfigInfo) == 2168);
}

var seen: [8]u32 = undefined; // other messages recv() drained while waiting (diagnostics)
var seen_n: u32 = 0;

/// Waits for an RPC whose function == want, servicing the CPU sequencer meanwhile. Copies the rpc (header +
/// payload) into reply_buf, honouring queue wrap. Returns its length or null on timeout.
fn recv(dev: volta.VoltaDevice, want: u32, timeout_ms: u32) ?usize {
    const shm = st.shm;
    const msgq_tx: *align(1) volatile MsgqTxHeader = @ptrCast(shm.buf[MSGQ..].ptr);
    const msgq_rptr: *align(1) volatile u32 = @ptrCast(shm.buf[CMDQ + 32 ..].ptr);
    const cnt: u32 = (Q_SIZE - PAGE) / PAGE;
    var t: u32 = 0;
    while (t < timeout_ms * 10) : (t += 1) {
        const rp = msgq_rptr.*;
        if (msgq_tx.writePtr == rp) {
            volta.stallMicroseconds(100);
            continue;
        }
        const e0 = shm.buf[MSGQ + PAGE + @as(usize, rp) * PAGE ..];
        const elems = @max(rd32(e0, 40), 1);
        if (elems > 16) return null;
        for (0..elems) |k| {
            const slot = (rp + @as(u32, @intCast(k))) % cnt;
            @memcpy(reply_buf[k * PAGE ..][0..PAGE], shm.buf[MSGQ + PAGE + @as(usize, slot) * PAGE ..][0..PAGE]);
        }
        msgq_rptr.* = (rp + elems) % cnt;
        const r = reply_buf[ELEM_HDR..];
        const func = rd32(r, 12);
        if (func == 0x1002) _ = runSequencer(dev, r[RPC_HDR..], app_ver);
        if (func == want) return @min(rd32(r, 8), reply_buf.len - ELEM_HDR);
        if (seen_n < seen.len) seen[seen_n] = func;
        seen_n += 1;
    }
    return null;
}

/// GET /api/nv/gspq: read-only queue and GSP state.
pub fn queueState(dev: volta.VoltaDevice, w: anytype) !void {
    if (st.shm.buf.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"no GSP boot this session\"}");
    const s = st.shm.buf;
    try w.print("{{\"cmdq_wptr\":{d},\"cmdq_count\":{d},\"gsp_cmdq_rptr\":{d},\"msgq_wptr\":{d},\"msgq_count\":{d},\"host_msgq_rptr\":{d},\"riscv_240\":\"0x{x:0>8}\",\"gsp_cpuctl\":\"0x{x:0>8}\",\"gsp_mbox0\":\"0x{x:0>8}\",\"gsp_mbox1\":\"0x{x:0>8}\",\"gsp_c00\":\"0x{x:0>8}\",\"riscv_pc_lo\":\"0x{x:0>8}\",\"loginit_put\":{d},\"logintr_put\":{d},\"logrm_put\":{d},\"seq\":{d}", .{
        rd32(s, CMDQ + 16),                                  rd32(s, CMDQ + 12),                                  rd32(s, MSGQ + 32),                                rd32(s, MSGQ + 16),
        rd32(s, MSGQ + 12),                                  rd32(s, CMDQ + 32),                                  dev.rd(GSP + 0x1240),                              dev.rd(GSP + 0x100),
        dev.rd(GSP + 0x040),                                 dev.rd(GSP + 0x044),                                 dev.rd(GSP + 0xc00),                               dev.rd(GSP + 0x1000 + 0x38c),
        std.mem.readInt(u64, st.loginit.buf[0..8], .little), std.mem.readInt(u64, st.logintr.buf[0..8], .little), std.mem.readInt(u64, st.logrm.buf[0..8], .little), st.seq,
    });
    // Last message copied by recv(): rpc header words and payload as hex + printable text.
    const r = reply_buf[ELEM_HDR..];
    try w.writeAll(",\"last_rpc_hdr\":[");
    for (0..8) |k| try w.print("{s}\"0x{x}\"", .{ if (k > 0) "," else "", rd32(r, k * 4) });
    try w.writeAll("],\"last_payload_hex\":\"");
    for (r[RPC_HDR..][0..64]) |b| try w.print("{x:0>2}", .{b});
    try w.writeAll("\",\"last_payload_text\":\"");
    for (r[RPC_HDR..][0..288]) |b| try w.writeByte(if (b >= 0x20 and b < 0x7f and b != '"' and b != '\\') b else '.');
    try w.writeAll("\"}");
}

/// GET /api/nv/gsplog?b=init|intr|rm: raw LIBOS log words [0..put] as hex (decoded on the host).
pub fn logDump(path: []const u8, w: anytype) !void {
    if (st.shm.buf.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"no GSP boot this session\"}");
    const m = if (std.mem.endsWith(u8, path, "=init")) st.loginit else if (std.mem.endsWith(u8, path, "=intr")) st.logintr else st.logrm;
    const pp = std.mem.readInt(u64, m.buf[0..8], .little);
    const n: usize = @min(pp, 1500);
    try w.print("{{\"put\":{d},\"words\":\"", .{pp});
    // put is an absolute u64 index (word 0 = put, words 1..16 = PTEs, then entries); dump words 0..put.
    for (0..n) |k| try w.print("{x:0>16}", .{std.mem.readInt(u64, m.buf[k * 8 ..][0..8], .little)});
    try w.writeAll("\"}");
}

/// POST /api/nv/gspinfo: GET_GSP_STATIC_INFO (65), nouveau r535_gsp_get_static_info.
pub fn staticInfo(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gsp_running) return w.writeAll("{\"status\":\"error\",\"message\":\"GSP not running; POST /api/nv/gspboot first\"}");
    var req: GspStaticConfigInfo = std.mem.zeroes(GspStaticConfigInfo);
    if (!cmdqPush(65, std.mem.asBytes(&req))) return w.writeAll("{\"status\":\"error\",\"message\":\"push\"}");
    dev.wr(GSP + 0xc00, 0); // doorbell (r535_gsp_cmdq_push)
    seen_n = 0;
    const len = recv(dev, 65, 5000) orelse {
        try w.print("{{\"status\":\"FAIL\",\"message\":\"no reply\",\"sizeof\":{d},\"gsp_cpuctl\":\"0x{x:0>8}\",\"other_msgs\":{d},\"other_funcs\":[", .{ @sizeOf(GspStaticConfigInfo), dev.rd(GSP + 0x100), seen_n });
        for (seen[0..@min(seen_n, seen.len)], 0..) |f, k| try w.print("{s}\"0x{x}\"", .{ if (k > 0) "," else "", f });
        return w.writeAll("]}");
    };
    const r = reply_buf[ELEM_HDR..];
    const result = rd32(r, 16);
    const info: *align(1) const GspStaticConfigInfo = @ptrCast(r[RPC_HDR..].ptr);
    fb_regions = info.fbRegion;
    fb_nregions = @min(info.numFBRegions, 16);
    h_int_client = info.hInternalClient;
    h_int_subdev = info.hInternalSubdevice;
    var gpcs: u32 = 0;
    var tpcs: u32 = 0;
    for (0..32) |g| if (info.gpcMask & (@as(u32, 1) << @intCast(g)) != 0) {
        gpcs += 1;
        tpcs += @popCount(info.tpcInfo[g][1]);
    };
    try w.print("{{\"rpc_len\":{d},\"sizeof\":{d},\"rpc_result\":\"0x{x}\",\"name\":\"{s}\",\"short\":\"{s}\",\"gpcs\":{d},\"tpcs\":{d},\"gpc_mask\":\"0x{x}\",\"fb_length\":\"0x{x}\",\"fb_bus_width\":{d},\"fb_ram_type\":{d},\"l2_cache\":{d},\"fbp_mask\":\"0x{x}\",\"fb_regions\":{d},\"vbios_sub\":\"0x{x}:0x{x}\",\"bar2_pde\":\"0x{x}\",\"h_client\":\"0x{x}\",\"h_device\":\"0x{x}\",\"h_subdevice\":\"0x{x}\",\"sm_info\":[{d},{d},{d},{d},{d}],\"status\":\"{s}\"}}", .{
        len,                                     @sizeOf(GspStaticConfigInfo),                 result,
        std.mem.sliceTo(&info.gpuNameString, 0), std.mem.sliceTo(&info.gpuShortNameString, 0), gpcs,
        tpcs,                                    info.gpcMask,                                 info.fb_length,
        info.fb_bus_width,                       info.fb_ram_type,                             info.l2_cache_size,
        info.fbp_mask,                           info.numFBRegions,                            info.vbiosSubVendor,
        info.vbiosSubDevice,                     info.bar2PdeBase,                             info.hInternalClient,
        info.hInternalDevice,                    info.hInternalSubdevice,                      info.sm_info[0],
        info.sm_info[3],                         info.sm_info[4],                              info.sm_info[7],
        info.sm_info[8],                         if (result == 0) "PASS" else "FAIL",
    });
}

// ---- day 7: RM objects via GSP_RM_ALLOC (103), nouveau r535_gsp_client/device/subdevice_ctor ----
const H_CLIENT: u32 = 0xc1d00000;
const H_DEVICE: u32 = 0xde1d0000;
const H_SUBDEV: u32 = 0x5d1d0000;

/// rpc_gsp_rm_alloc_v03_00 (32 B) + params. Returns the RM status from the reply, or null on no reply.
fn rmAlloc(dev: volta.VoltaDevice, h_parent: u32, h_object: u32, class: u32, params: []const u8) ?u32 {
    var p: [32 + 384]u8 = std.mem.zeroes([32 + 384]u8); // channel params are 360 B
    if (params.len > 384) return null;
    std.mem.writeInt(u32, p[0..4], H_CLIENT, .little);
    std.mem.writeInt(u32, p[4..8], h_parent, .little);
    std.mem.writeInt(u32, p[8..12], h_object, .little);
    std.mem.writeInt(u32, p[12..16], class, .little);
    std.mem.writeInt(u32, p[20..24], @intCast(params.len), .little);
    @memcpy(p[32..][0..params.len], params);
    if (!cmdqPush(103, p[0 .. 32 + params.len])) return null;
    dev.wr(GSP + 0xc00, 0);
    _ = recv(dev, 103, 5000) orelse return null;
    return rd32(reply_buf[ELEM_HDR + RPC_HDR ..], 16);
}

/// POST /api/nv/rmalloc: NV01_ROOT client -> NV01_DEVICE_0 -> NV20_SUBDEVICE_0. Status 0 = NV_OK.
pub fn rmAllocBasic(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gsp_running) return w.writeAll("{\"status\":\"error\",\"message\":\"GSP not running; POST /api/nv/gspboot first\"}");
    var root: [108]u8 = std.mem.zeroes([108]u8); // NV0000_ALLOC_PARAMETERS
    std.mem.writeInt(u32, root[0..4], H_CLIENT, .little);
    std.mem.writeInt(u32, root[4..8], 0xffffffff, .little); // processID = ~0
    var devp: [56]u8 = std.mem.zeroes([56]u8); // NV0080_ALLOC_PARAMETERS
    std.mem.writeInt(u32, devp[4..8], H_CLIENT, .little); // hClientShare
    const sub = std.mem.zeroes([4]u8); // NV2080_ALLOC_PARAMETERS { subDeviceId = 0 }
    const steps = [_]struct { name: []const u8, parent: u32, obj: u32, class: u32, params: []const u8 }{
        .{ .name = "client", .parent = H_CLIENT, .obj = H_CLIENT, .class = 0x0000, .params = &root },
        .{ .name = "device", .parent = H_CLIENT, .obj = H_DEVICE, .class = 0x0080, .params = &devp },
        .{ .name = "subdevice", .parent = H_DEVICE, .obj = H_SUBDEV, .class = 0x2080, .params = &sub },
    };
    try w.writeAll("{");
    var ok = true;
    for (steps, 0..) |s, i| {
        seen_n = 0;
        const r = rmAlloc(dev, s.parent, s.obj, s.class, s.params);
        try w.print("{s}\"{s}\":", .{ if (i > 0) "," else "", s.name });
        if (r) |status| try w.print("\"0x{x}\"", .{status}) else try w.print("\"no reply (other msgs {d})\"", .{seen_n});
        if (r == null or r.? != 0) {
            ok = false;
            break;
        }
    }
    rm_ready = ok;
    try w.print(",\"status\":\"{s}\"}}", .{if (ok) "PASS" else "FAIL"});
}
var rm_ready = false;

// ---- day 8: externally owned VA space + copy-engine channel + one DMA copy ----
const H_VAS: u32 = 0x90f10000;
const H_CHAN: u32 = 0xf1f00000;
const H_CE: u32 = 0xc5b50000;
const VA_BASE: u64 = 0x40000000; // PD3 0, PD2 0, PD1 2, PD0 0, PT 0..
const CH_PAGES = 12; // 0-4 page tables, 5 inst, 6 userd, 7 gpfifo, 8 pushbuf, 9 src, 10 dst, 11 semaphore
const VRAM_PAGES = 512; // 2 MiB of VRAM at VA_BASE + 2 MiB through a second PT (PD0[1])
var fb_regions: [16]FbRegion = undefined;
var fb_nregions: u32 = 0;

/// Physical VRAM for the test: 256 MiB into the largest unprotected region GSP-RM reported.
// ponytail: fixed offset, no allocator; add a VRAM bump/PMA allocator when weights get loaded.
fn pickVram() ?u64 {
    var best: ?FbRegion = null;
    for (fb_regions[0..fb_nregions]) |reg| {
        if (reg.bProtected != 0 or reg.limit <= reg.base) continue;
        if (best == null or reg.limit - reg.base > best.?.limit - best.?.base) best = reg;
    }
    const b = best orelse return null;
    if (b.limit - b.base < 0x10000000 + VRAM_PAGES * PAGE) return null;
    return (b.base + 0x10000000) & ~@as(u64, 0x1fffff);
}
var ctrl_buf: [2048]u8 align(8) = undefined;
var h_int_client: u32 = 0; // GSP-RM internal client/subdevice (static info), for INTERNAL_* controls
var h_int_subdev: u32 = 0;

fn rmControl(dev: volta.VoltaDevice, h_object: u32, cmd: u32, params: []u8) ?u32 {
    return rmControlC(dev, H_CLIENT, h_object, cmd, params);
}

/// rpc_gsp_rm_control_v03_00 (24 B) + params; params are copied back from the reply. Returns RM status.
fn rmControlC(dev: volta.VoltaDevice, h_client: u32, h_object: u32, cmd: u32, params: []u8) ?u32 {
    if (params.len > ctrl_buf.len - 24) return null;
    @memset(&ctrl_buf, 0);
    std.mem.writeInt(u32, ctrl_buf[0..4], h_client, .little);
    std.mem.writeInt(u32, ctrl_buf[4..8], h_object, .little);
    std.mem.writeInt(u32, ctrl_buf[8..12], cmd, .little);
    std.mem.writeInt(u32, ctrl_buf[16..20], @intCast(params.len), .little);
    @memcpy(ctrl_buf[24..][0..params.len], params);
    if (!cmdqPush(76, ctrl_buf[0 .. 24 + params.len])) return null;
    dev.wr(GSP + 0xc00, 0);
    _ = recv(dev, 76, 5000) orelse return null;
    const r = reply_buf[ELEM_HDR + RPC_HDR ..];
    @memcpy(params, r[24..][0..params.len]);
    return rd32(r, 12);
}

/// Plain RPC (status in the rpc header result field).
fn rpcSimple(dev: volta.VoltaDevice, func: u32, payload: []const u8) ?u32 {
    if (!cmdqPush(func, payload)) return null;
    dev.wr(GSP + 0xc00, 0);
    _ = recv(dev, func, 5000) orelse return null;
    return rd32(reply_buf[ELEM_HDR..], 16);
}

fn pde(pa: u64) u64 {
    return (pa >> 4) | (2 << 1) | (1 << 3); // aperture SYS_COH, VOL
}

/// POST /api/nv/cecopy: VA space (externally owned) + SET_PAGE_DIRECTORY + TURING_CHANNEL_GPFIFO_A on a copy
/// engine + TURING_DMA_COPY_A, then one 4 KiB sysmem->sysmem copy with a semaphore release.
pub fn ceCopy(dev: volta.VoltaDevice, body: []const u8, w: anytype) !void {
    if (!rm_ready) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/rmalloc first\"}");
    var ce_type: u32 = 0xb; // RM_ENGINE_TYPE_COPY2 by default; {"ce":N} picks COPYN
    if (std.mem.indexOf(u8, body, "\"ce\":")) |i| {
        const d = body[i + 5];
        if (d >= '0' and d <= '9') ce_type = 9 + (d - '0');
    }
    try w.print("{{\"ce_engine_type\":{d}", .{ce_type});

    // Engines and method buffer size.
    var eng: [252]u8 = std.mem.zeroes([252]u8);
    const es = rmControl(dev, H_SUBDEV, 0x20800170, &eng) orelse return w.writeAll(",\"status\":\"FAIL\",\"stage\":\"engines\"}");
    const ecount = @min(rd32(&eng, 0), 62);
    try w.print(",\"engines_status\":\"0x{x}\",\"engines\":[", .{es});
    for (0..ecount) |k| try w.print("{s}{d}", .{ if (k > 0) "," else "", rd32(&eng, 4 + k * 4) });
    var mb: [4]u8 = std.mem.zeroes([4]u8);
    const ms = rmControl(dev, H_SUBDEV, 0x20802a08, &mb) orelse return w.writeAll("],\"status\":\"FAIL\",\"stage\":\"mthdbuf\"}");
    var mth_size: u32 = std.mem.readInt(u32, &mb, .little);
    if (mth_size == 0) mth_size = 0x5000;
    try w.print("],\"mthdbuf\":[\"0x{x}\",{d}]", .{ ms, mth_size });

    const mem = alloc(CH_PAGES * PAGE) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"alloc\"}");
    const mth = alloc(mth_size) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"alloc mthd\"}");
    const base = mem.addr();
    const pg = struct {
        fn pa(b: u64, i: usize) u64 {
            return b + i * PAGE;
        }
        fn va(i: usize) u64 {
            return VA_BASE + i * PAGE;
        }
    };
    // GMMU v2 page tables (sysmem, coherent): PD3[0] -> PD2[0] -> PD1[2] -> PD0[0].small -> PT[i] -> page i.
    put(u64, mem, 0, pde(pg.pa(base, 1)));
    put(u64, mem, PAGE, pde(pg.pa(base, 2)));
    put(u64, mem, 2 * PAGE + 2 * 8, pde(pg.pa(base, 3)));
    put(u64, mem, 3 * PAGE + 8, pde(pg.pa(base, 4))); // dual PDE: big at +0 (none), small at +8
    for (0..CH_PAGES) |i| put(u64, mem, 4 * PAGE + i * 8, (pg.pa(base, i) >> 4) | 1 | (2 << 1) | (1 << 3));
    // VRAM: PD0[1].small -> PT2 -> 512 x 4 KiB of video memory (aperture VIDEO, not volatile).
    const vram = pickVram() orelse return w.writeAll(",\"status\":\"error\",\"message\":\"no VRAM region; POST /api/nv/gspinfo first\"}");
    const pt2 = alloc(PAGE) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"alloc pt2\"}");
    put(u64, mem, 3 * PAGE + 16 + 8, pde(pt2.addr()));
    for (0..VRAM_PAGES) |i| put(u64, pt2, i * 8, ((vram + i * PAGE) >> 4) | 1);
    const vram_va = VA_BASE + 0x200000;
    try w.print(",\"fb_regions\":[", .{});
    for (fb_regions[0..fb_nregions], 0..) |reg, k| try w.print("{s}[\"0x{x}\",\"0x{x}\",{d}]", .{ if (k > 0) "," else "", reg.base, reg.limit, reg.bProtected });
    try w.print("],\"vram_pa\":\"0x{x}\"", .{vram});
    asm volatile ("mfence" ::: .{ .memory = true });

    // 1. FERMI_VASPACE_A, externally owned (NV_VASPACE_ALLOCATION_PARAMETERS, 48 B).
    var vas: [48]u8 = std.mem.zeroes([48]u8);
    std.mem.writeInt(u32, vas[4..8], 0x8, .little);
    std.mem.writeInt(u64, vas[8..16], 0x0001fffffb000000, .little);
    std.mem.writeInt(u64, vas[40..48], 0x1000, .little);
    const s1 = rmAlloc(dev, H_DEVICE, H_VAS, 0x90f1, &vas);
    try w.print(",\"vaspace\":\"0x{x}\"", .{s1 orelse 0xdead});
    if (s1 != 0) return w.writeAll(",\"status\":\"FAIL\"}");

    // 2. SET_PAGE_DIRECTORY (54): rpc_set_page_directory_v1E_05, 48 B. flags = SYSMEM_COH | ALL_CHANNELS.
    var spd: [48]u8 = std.mem.zeroes([48]u8);
    std.mem.writeInt(u32, spd[0..4], H_CLIENT, .little);
    std.mem.writeInt(u32, spd[4..8], H_DEVICE, .little);
    std.mem.writeInt(u64, spd[16..24], base, .little);
    std.mem.writeInt(u32, spd[24..28], 4, .little);
    std.mem.writeInt(u32, spd[28..32], 0x9, .little);
    std.mem.writeInt(u32, spd[32..36], H_VAS, .little);
    const s2 = rpcSimple(dev, 54, &spd);
    try w.print(",\"set_pd\":\"0x{x}\"", .{s2 orelse 0xdead});
    if (s2 != 0) return w.writeAll(",\"status\":\"FAIL\"}");

    // 3. TURING_CHANNEL_GPFIFO_A under the device (NV_CHANNEL_ALLOC_PARAMS, 360 B).
    var ch: [360]u8 = std.mem.zeroes([360]u8);
    std.mem.writeInt(u64, ch[8..16], pg.va(7), .little);
    std.mem.writeInt(u32, ch[16..20], 512, .little);
    std.mem.writeInt(u32, ch[28..32], H_VAS, .little);
    std.mem.writeInt(u32, ch[128..132], ce_type, .little);
    const descs = [_][2]u64{ .{ pg.pa(base, 5), 4096 }, .{ pg.pa(base, 6), 512 }, .{ pg.pa(base, 5), 512 }, .{ mth.addr(), mth_size } };
    for (descs, 0..) |d, k| {
        const o = 144 + k * 24;
        std.mem.writeInt(u64, ch[o..][0..8], d[0], .little);
        std.mem.writeInt(u64, ch[o + 8 ..][0..8], d[1], .little);
        std.mem.writeInt(u32, ch[o + 16 ..][0..4], 1, .little); // ADDR_SYSMEM
    }
    std.mem.writeInt(u32, ch[244..248], 0x15, .little); // ADMIN, no error notifiers
    const s3 = rmAlloc(dev, H_DEVICE, H_CHAN, 0xc46f, &ch);
    try w.print(",\"channel\":\"0x{x}\"", .{s3 orelse 0xdead});
    if (s3 != 0) return w.writeAll(",\"status\":\"FAIL\"}");

    // 4. Bind to the copy engine, enable scheduling, add the copy object, get the doorbell token.
    var bind: [4]u8 = undefined;
    std.mem.writeInt(u32, &bind, ce_type, .little);
    const s4 = rmControl(dev, H_CHAN, 0xa06f0104, &bind);
    var sched = [8]u8{ 1, 0, 0, 0, 0, 0, 0, 0 };
    const s5 = rmControl(dev, H_CHAN, 0xa06f0103, sched[0..2]);
    var cep: [8]u8 = undefined;
    std.mem.writeInt(u32, cep[0..4], 1, .little);
    std.mem.writeInt(u32, cep[4..8], ce_type, .little);
    const s6 = rmAlloc(dev, H_CHAN, H_CE, 0xc5b5, &cep);
    var tok: [4]u8 = std.mem.zeroes([4]u8);
    const s7 = rmControl(dev, H_CHAN, 0xc36f0108, &tok);
    const token = std.mem.readInt(u32, &tok, .little);
    try w.print(",\"bind\":\"0x{x}\",\"schedule\":\"0x{x}\",\"ce_obj\":\"0x{x}\",\"token\":[\"0x{x}\",\"0x{x}\"]", .{ s4 orelse 0xdead, s5 orelse 0xdead, s6 orelse 0xdead, s7 orelse 0xdead, token });
    if (s4 != 0 or s5 != 0 or s6 != 0 or s7 != 0) return w.writeAll(",\"status\":\"FAIL\"}");

    // 5. Round trip through VRAM: src page 9 -> VRAM, VRAM -> dst page 10, then release semaphore page 11.
    for (0..PAGE / 4) |k| put(u32, mem, 9 * PAGE + k * 4, @as(u32, @intCast(k)) ^ 0xa5a50000);
    const pb = mem.buf[8 * PAGE ..];
    const src = pg.va(9);
    const dst = pg.va(10);
    const sem = pg.va(11);
    const words = [_]u32{
        gpfifo.makePacket(4, 0x000 >> 2, 1), 0xc5b5,
        gpfifo.makePacket(4, 0x400 >> 2, 8), @truncate(src >> 32), @truncate(src), @truncate(vram_va >> 32), @truncate(vram_va), PAGE, PAGE, PAGE, 1,
        gpfifo.makePacket(4, 0x300 >> 2, 1), 2 | 4 | (1 << 7) | (1 << 8), // non-pipelined, flush, no semaphore
        gpfifo.makePacket(4, 0x400 >> 2, 8), @truncate(vram_va >> 32), @truncate(vram_va), @truncate(dst >> 32), @truncate(dst), PAGE, PAGE, PAGE, 1,
        gpfifo.makePacket(4, 0x240 >> 2, 3), @truncate(sem >> 32), @truncate(sem), 0xc0ffee01,
        gpfifo.makePacket(4, 0x300 >> 2, 1), 2 | 4 | (1 << 3) | (1 << 7) | (1 << 8), // non-pipelined, flush, sem release, pitch/pitch
    };
    for (words, 0..) |v, k| std.mem.writeInt(u32, pb[k * 4 ..][0..4], v, .little);
    put(u32, mem, 7 * PAGE, @truncate(pg.va(8)));
    put(u32, mem, 7 * PAGE + 4, @as(u32, @truncate(pg.va(8) >> 32)) | (@as(u32, words.len) << 10));
    asm volatile ("mfence" ::: .{ .memory = true });
    const userd: *align(1) volatile u32 = @ptrCast(mem.buf[6 * PAGE + 0x8c ..].ptr);
    userd.* = 1; // GPPut
    asm volatile ("mfence" ::: .{ .memory = true });
    dev.wr(0x810090, token); // NV_USERMODE_NOTIFY_CHANNEL_PENDING (TU102)

    const semp: *align(1) volatile u32 = @ptrCast(mem.buf[11 * PAGE ..].ptr);
    var t: u32 = 0;
    while (t < 10_000 and semp.* != 0xc0ffee01) : (t += 1) volta.stallMicroseconds(100);
    const match = std.mem.eql(u8, mem.buf[9 * PAGE ..][0..PAGE], mem.buf[10 * PAGE ..][0..PAGE]);
    const gpget: *align(1) volatile u32 = @ptrCast(mem.buf[6 * PAGE + 0x88 ..].ptr);
    try w.print(",\"sem\":\"0x{x:0>8}\",\"wait_us\":{d},\"gp_get\":{d},\"dst0\":\"0x{x:0>8}\",\"copy_match\":{},\"status\":\"{s}\"}}", .{ semp.*, t * 100, gpget.*, rd32(mem.buf, 10 * PAGE), match, if (match and semp.* == 0xc0ffee01) "PASS" else "FAIL" });
}

// ---- day 9: GR golden context + TURING_COMPUTE_A (nouveau r535_gr_oneinit / r535_gr_promote_ctx) ----
const H_VAS2: u32 = 0x90f10001;
const H_GCH: u32 = 0xf1f00001;
const H_3D: u32 = 0xc5970000;
const H_COMP: u32 = 0xc5c00000;
const H_TSG: u32 = 0xa06c0000;
const H_CS: u32 = 0x90670000;

/// Kyaotik-owned GMMU v2 tables in sysmem; tables are allocated on demand. Map before SET_PAGE_DIRECTORY
/// (there is no TLB invalidate yet).
const Gmmu = struct {
    root: u64,
    fn table(e: *align(1) u64) ?u64 {
        if (e.* == 0) {
            const t = alloc(PAGE) orelse return null;
            e.* = pde(t.addr());
        }
        return (e.* & ~@as(u64, 0xff)) << 4;
    }
    fn ent(pa: u64, off: u64) *align(1) u64 {
        return @ptrFromInt(pa + off);
    }
    fn map(g: Gmmu, va: u64, pa: u64, flags: u64) bool {
        const pd2 = table(ent(g.root, ((va >> 47) & 3) * 8)) orelse return false;
        const pd1 = table(ent(pd2, ((va >> 38) & 511) * 8)) orelse return false;
        const pd0 = table(ent(pd1, ((va >> 29) & 511) * 8)) orelse return false;
        const pt = table(ent(pd0, ((va >> 21) & 255) * 16 + 8)) orelse return false; // dual PDE, small half
        ent(pt, ((va >> 12) & 511) * 8).* = (pa >> 4) | flags;
        return true;
    }
    fn mapRange(g: Gmmu, va: u64, pa: u64, len: u64, flags: u64) bool {
        var o: u64 = 0;
        while (o < len) : (o += PAGE) if (!g.map(va + o, pa + o, flags)) return false;
        return true;
    }
};
const PTE_SYS: u64 = 1 | (2 << 1) | (1 << 3); // valid, SYS_COH, volatile
const PTE_VID_PRIV: u64 = 1 | (1 << 5); // valid, VIDEO, privileged

fn alignUp(v: u64, bits: u6) u64 {
    const m = (@as(u64, 1) << bits) - 1;
    return (v + m) & ~m;
}

fn log2Ceil(v: u64) u6 {
    var b: u6 = 0;
    while ((@as(u64, 1) << b) < v and b < 40) b += 1;
    return b;
}

/// POST /api/nv/grinit: golden GR context on a GR channel, then TURING_COMPUTE_A and one compute-engine
/// semaphore release.
pub fn grInit(dev: volta.VoltaDevice, w: anytype) !void {
    if (!rm_ready or h_int_client == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/gspinfo and /api/nv/rmalloc first\"}");
    var vnext = pickVram() orelse return w.writeAll("{\"status\":\"error\",\"message\":\"no VRAM region\"}");

    // 1. Context buffer sizes for GR engine 0 (25 x {size, alignment}).
    var info: [1600]u8 = std.mem.zeroes([1600]u8);
    const si = rmControlC(dev, h_int_client, h_int_subdev, 0x20800a32, &info) orelse return w.writeAll("{\"status\":\"FAIL\",\"stage\":\"ctxinfo\"}");
    try w.print("{{\"ctxinfo\":\"0x{x}\"", .{si});
    if (si != 0) return w.writeAll(",\"status\":\"FAIL\"}");

    // 2. Allocate + map each buffer. {engine id, promote id, init, ro, mapped}
    const Map = struct { id0: u32, id1: u16, init: bool, ro: bool, mapped: bool };
    const maps = [_]Map{
        .{ .id0 = 0x00, .id1 = 0, .init = true, .ro = false, .mapped = true }, // MAIN
        .{ .id0 = 0x10, .id1 = 2, .init = true, .ro = false, .mapped = true }, // PATCH
        .{ .id0 = 0x11, .id1 = 3, .init = false, .ro = false, .mapped = true }, // BUNDLE_CB
        .{ .id0 = 0x0d, .id1 = 4, .init = false, .ro = false, .mapped = true }, // PAGEPOOL
        .{ .id0 = 0x13, .id1 = 5, .init = false, .ro = false, .mapped = true }, // ATTRIBUTE_CB
        .{ .id0 = 0x14, .id1 = 6, .init = false, .ro = false, .mapped = true }, // RTV_CB_GLOBAL
        .{ .id0 = 0x17, .id1 = 9, .init = true, .ro = false, .mapped = true }, // FECS_EVENT
        .{ .id0 = 0x18, .id1 = 10, .init = true, .ro = true, .mapped = false }, // PRIV_ACCESS_MAP (non-mapped)
        .{ .id0 = 0x18, .id1 = 11, .init = true, .ro = true, .mapped = true }, // UNRESTRICTED_PRIV_ACCESS_MAP
    };
    const root = alloc(PAGE) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"alloc\"}");
    const g = Gmmu{ .root = root.addr() };
    var prom: [560]u8 = std.mem.zeroes([560]u8);
    var va_next: u64 = 0x80000000;
    var n: u32 = 0;
    try w.writeAll(",\"bufs\":[");
    for (maps) |m| {
        const raw: u64 = rd32(&info, m.id0 * 8);
        var size: u64 = raw;
        if (size == 0) continue;
        if (m.id1 == 0) size = alignUp(size, 12) + 64 * PAGE; // per-subctx headers
        size = alignUp(size, 12);
        const page: u6 = if (size >= 1 << 21) 21 else if (size >= 1 << 16) 16 else 12;
        const va_align: u6 = if (m.id1 == 5) log2Ceil(size) else page;
        vnext = alignUp(vnext, page);
        const pa = vnext;
        vnext += size;
        if (vnext > 0x174b70000) return w.writeAll("],\"status\":\"error\",\"message\":\"VRAM\"}");
        const e = prom[48 + n * 32 ..];
        std.mem.writeInt(u16, e[28..30], m.id1, .little);
        e[30] = @intFromBool(m.init);
        e[31] = @intFromBool(!m.mapped);
        var va: u64 = 0;
        if (m.mapped) {
            va_next = alignUp(va_next, va_align);
            va = va_next;
            va_next += size;
            if (!g.mapRange(va, pa, size, PTE_VID_PRIV | (@as(u64, @intFromBool(m.ro)) << 6))) return w.writeAll("],\"status\":\"error\",\"message\":\"map\"}");
            std.mem.writeInt(u64, e[8..16], va, .little);
        }
        if (m.init) {
            std.mem.writeInt(u64, e[0..8], pa, .little);
            std.mem.writeInt(u64, e[16..24], size, .little); // MAIN incl. 64 per-subctx headers, as kernel RM sizes it
            std.mem.writeInt(u32, e[24..28], 4, .little); // physAttr (nouveau)
        }
        try w.print("{s}[{d},\"0x{x}\",\"0x{x}\",\"0x{x}\",\"align 0x{x}\"]", .{ if (n > 0) "," else "", m.id1, size, pa, va, rd32(&info, m.id0 * 8 + 4) });
        n += 1;
    }
    try w.writeAll("]");

    // 3. Channel memory (sysmem): 0 inst, 1 userd, 2 gpfifo, 3 pushbuf, 4 semaphore, 5 code, 6 QMD, 7 output.
    const ch = alloc(8 * PAGE) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"alloc ch\"}");
    var mb: [4]u8 = std.mem.zeroes([4]u8);
    _ = rmControl(dev, H_SUBDEV, 0x20802a08, &mb);
    const mth_size = @max(std.mem.readInt(u32, &mb, .little), 0x5000);
    const mth = alloc(mth_size) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"alloc mthd\"}");
    const cva = VA_BASE;
    if (!g.mapRange(cva, ch.addr(), 8 * PAGE, PTE_SYS)) return w.writeAll(",\"status\":\"error\",\"message\":\"map ch\"}");
    // Shader local memory (TLS) for the compute launch: 16 MiB VRAM (64 KiB per SM slot, generous).
    const tls_pa = alignUp(vnext, 21);
    const tls_va: u64 = 0xa0000000;
    if (tls_pa + 0x1000000 > 0x174b70000 or !g.mapRange(tls_va, tls_pa, 0x1000000, 1)) return w.writeAll(",\"status\":\"error\",\"message\":\"tls\"}");
    // VRAM window for weights + sysmem scratch for later kernels, both mapped now (no TLB invalidate yet).
    const vwin_pa = alignUp(tls_pa + 0x1000000, 21);
    // Map all free VRAM (up to RM/WPR at 0x174b70000) at VWIN_VA: tests use the first 64 MiB, weights the rest.
    const vwin_size = (0x174b70000 - vwin_pa) & ~@as(u64, 0x1fffff);
    if (vwin_size < 0x8000000 or !g.mapRange(VWIN_VA, vwin_pa, vwin_size, 1)) return w.writeAll(",\"status\":\"error\",\"message\":\"vwin\"}");
    // 8 MiB sysmem for the matvec path (code, QMDs, quantized x, y, semaphores).
    const gsys = alloc(GSYS_SIZE) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"gsys\"}");
    if (!g.mapRange(GSYS_VA, gsys.addr(), GSYS_SIZE, PTE_SYS)) return w.writeAll(",\"status\":\"error\",\"message\":\"map gsys\"}");
    const scratch = alloc(SCRATCH_SIZE) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"scratch\"}");
    if (!g.mapRange(SCRATCH_VA, scratch.addr(), SCRATCH_SIZE, PTE_SYS)) return w.writeAll(",\"status\":\"error\",\"message\":\"map scratch\"}");
    asm volatile ("mfence" ::: .{ .memory = true });

    // 4. RM-managed VA space (nouveau r535_mmu_promote_vmm): RM adopts our PD3/PD2/PD1 for its reserved
    // range 4 GiB..4.5 GiB (SPLIT_VAS_SERVER_RM_MANAGED_VA_START/SIZE); everything else stays ours.
    var vas: [48]u8 = std.mem.zeroes([48]u8); // index GPU_NEW, flags 0
    const s1 = rmAlloc(dev, H_DEVICE, H_VAS2, 0x90f1, &vas) orelse 0xdead;
    const rsvd: u64 = 0x100000000;
    const pd2 = Gmmu.table(Gmmu.ent(g.root, ((rsvd >> 47) & 3) * 8)) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"pd2\"}");
    const pd1 = Gmmu.table(Gmmu.ent(pd2, ((rsvd >> 38) & 511) * 8)) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"pd1\"}");
    asm volatile ("mfence" ::: .{ .memory = true });
    var cpy: [184]u8 = std.mem.zeroes([184]u8); // NV90F1_CTRL_VASPACE_COPY_SERVER_RESERVED_PDES_PARAMS
    std.mem.writeInt(u64, cpy[8..16], 0x20000000, .little);
    std.mem.writeInt(u64, cpy[16..24], rsvd, .little);
    std.mem.writeInt(u64, cpy[24..32], rsvd + 0x20000000 - 1, .little);
    std.mem.writeInt(u32, cpy[32..36], 3, .little);
    const lv = [_]struct { pa: u64, size: u64, shift: u8 }{ .{ .pa = g.root, .size = 0x20, .shift = 47 }, .{ .pa = pd2, .size = 0x1000, .shift = 38 }, .{ .pa = pd1, .size = 0x1000, .shift = 29 } };
    for (lv, 0..) |l, k| {
        const o = 40 + k * 24;
        std.mem.writeInt(u64, cpy[o..][0..8], l.pa, .little);
        std.mem.writeInt(u64, cpy[o + 8 ..][0..8], l.size, .little);
        std.mem.writeInt(u32, cpy[o + 16 ..][0..4], 4, .little); // GMMU_APERTURE_SYS_COH (tables in sysmem)
        cpy[o + 20] = l.shift;
    }
    const s2 = if (s1 == 0) rmControl(dev, H_VAS2, 0x90f10106, &cpy) orelse 0xdead else 0xdead;
    try w.print(",\"vaspace\":\"0x{x}\",\"copy_pdes\":\"0x{x}\"", .{ s1, s2 });
    if (s2 != 0) return w.writeAll(",\"status\":\"FAIL\"}");

    // 5. GR channel under the device (nouveau golden channel).
    var cp: [360]u8 = std.mem.zeroes([360]u8);
    std.mem.writeInt(u64, cp[8..16], cva + 2 * PAGE, .little);
    std.mem.writeInt(u32, cp[16..20], 512, .little);
    std.mem.writeInt(u32, cp[28..32], H_VAS2, .little); // hVASpace
    std.mem.writeInt(u32, cp[128..132], 1, .little); // RM_ENGINE_TYPE_GR0
    // Instance block + RAMFC in VRAM (nouveau: addressSpace 2 = FBMEM, cached), zeroed through PRAMIN
    // (below 256 MiB, where PRAMIN works after GFW boot). USERD and the method buffer stay in sysmem.
    const inst_vram: u64 = 0x08000000;
    dev.setBar0Window(inst_vram);
    var z: u32 = 0;
    while (z < PAGE) : (z += 4) dev.wr(volta.PRAMIN_BASE + z, 0);
    const Desc = struct { base: u64, size: u64, space: u32, cache: u32 };
    const descs = [_]Desc{
        .{ .base = inst_vram, .size = 4096, .space = 2, .cache = 1 },
        .{ .base = ch.addr() + PAGE, .size = 512, .space = 1, .cache = 0 },
        .{ .base = inst_vram, .size = 512, .space = 2, .cache = 1 },
        .{ .base = mth.addr(), .size = mth_size, .space = 1, .cache = 0 },
    };
    for (descs, 0..) |d, k| {
        const o = 144 + k * 24;
        std.mem.writeInt(u64, cp[o..][0..8], d.base, .little);
        std.mem.writeInt(u64, cp[o + 8 ..][0..8], d.size, .little);
        std.mem.writeInt(u32, cp[o + 16 ..][0..4], d.space, .little);
        std.mem.writeInt(u32, cp[o + 20 ..][0..4], d.cache, .little);
    }
    std.mem.writeInt(u32, cp[244..248], 0x15, .little);
    const s3 = rmAlloc(dev, H_DEVICE, H_GCH, 0xc46f, &cp) orelse 0xdead;
    try w.print(",\"channel\":\"0x{x}\"", .{s3});
    if (s3 != 0) return w.writeAll(",\"status\":\"FAIL\"}");

    // 6. Promote the context buffers, then 3D (golden context init) and compute objects.
    std.mem.writeInt(u32, prom[0..4], 1, .little); // engineType GR0
    std.mem.writeInt(u32, prom[12..16], H_CLIENT, .little); // hChanClient
    std.mem.writeInt(u32, prom[16..20], H_GCH, .little); // hObject
    // RM-managed VA space: one pass, PA + VA per entry (nouveau r535_gr_promote_ctx).
    std.mem.writeInt(u32, prom[40..44], n, .little);
    const s4 = rmControl(dev, H_SUBDEV, 0x2080012b, &prom) orelse 0xdead;
    try w.print(",\"promote\":\"0x{x}\"", .{s4});
    if (s4 != 0) return w.writeAll(",\"status\":\"FAIL\"}");
    const s5 = rmAlloc(dev, H_GCH, H_3D, 0xc597, &.{}) orelse 0xdead;
    const s6 = rmAlloc(dev, H_GCH, H_COMP, 0xc5c0, &.{}) orelse 0xdead;
    try w.print(",\"turing_a\":\"0x{x}\",\"compute\":\"0x{x}\"", .{ s5, s6 });
    if (s5 != 0 or s6 != 0) return w.writeAll(",\"status\":\"FAIL\"}");

    // 7. Schedule and run: SET_OBJECT compute on subc 1, then a compute-engine report semaphore release.
    var bind: [4]u8 = undefined;
    std.mem.writeInt(u32, &bind, 1, .little);
    const s7 = rmControl(dev, H_GCH, 0xa06f0104, &bind) orelse 0xdead;
    var sched = [2]u8{ 1, 0 };
    const s8 = rmControl(dev, H_GCH, 0xa06f0103, &sched) orelse 0xdead;
    var tok: [4]u8 = std.mem.zeroes([4]u8);
    const s9 = rmControl(dev, H_GCH, 0xc36f0108, &tok) orelse 0xdead;
    const token = std.mem.readInt(u32, &tok, .little);
    try w.print(",\"bind\":\"0x{x}\",\"schedule\":\"0x{x}\",\"token\":[\"0x{x}\",\"0x{x}\"]", .{ s7, s8, s9, token });
    if (s7 != 0 or s8 != 0 or s9 != 0) return w.writeAll(",\"status\":\"FAIL\"}");
    const sem = cva + 4 * PAGE;
    const words = [_]u32{
        gpfifo.makePacket(1, 0x000 >> 2, 1), 0xc5c0,
        gpfifo.makePacket(1, 0x1b00 >> 2, 4), @truncate(sem >> 32), @truncate(sem), 0xc0ffee02, 0x10000000, // ONE_WORD release
    };
    const pb = ch.buf[3 * PAGE ..];
    for (words, 0..) |v, k| std.mem.writeInt(u32, pb[k * 4 ..][0..4], v, .little);
    std.mem.writeInt(u32, ch.buf[2 * PAGE ..][0..4], @truncate(cva + 3 * PAGE), .little);
    std.mem.writeInt(u32, ch.buf[2 * PAGE + 4 ..][0..4], @as(u32, @truncate((cva + 3 * PAGE) >> 32)) | (@as(u32, words.len) << 10), .little);
    asm volatile ("mfence" ::: .{ .memory = true });
    const userd: *align(1) volatile u32 = @ptrCast(ch.buf[PAGE + 0x8c ..].ptr);
    userd.* = 1;
    asm volatile ("mfence" ::: .{ .memory = true });
    dev.wr(0x810090, token);
    const semp: *align(1) volatile u32 = @ptrCast(ch.buf[4 * PAGE ..].ptr);
    var t: u32 = 0;
    while (t < 10_000 and semp.* != 0xc0ffee02) : (t += 1) volta.stallMicroseconds(100);
    const gpget: *align(1) volatile u32 = @ptrCast(ch.buf[PAGE + 0x88 ..].ptr);
    try w.print(",\"sem\":\"0x{x:0>8}\",\"wait_us\":{d},\"gp_get\":{d}", .{ semp.*, t * 100, gpget.* });
    if (semp.* != 0xc0ffee02) return w.writeAll(",\"status\":\"FAIL\"}");

    // 8. Two launches (QMD v02_02): A = EXIT-only kernel (launch path), B = out[tid] = tid * 3 + 0x1000
    // for 32 threads (sass.zig sm_75 encoder). Each QMD releases its own semaphore.
    const out_va = cva + 7 * PAGE;
    const kern = sass.buildTid3Kernel(out_va, 0x1000);
    for (kern, 0..) |ins, k| for (ins.toDwords(), 0..) |d, j| std.mem.writeInt(u32, ch.buf[5 * PAGE + k * 16 + j * 4 ..][0..4], d, .little);
    const empty = [_]sass.Instr{ sass.exit75(.{}), sass.bra75(-0x10, .{ .stall = 0, .yield = true }) };
    for (empty, 0..) |ins, k| for (ins.toDwords(), 0..) |d, j| std.mem.writeInt(u32, ch.buf[5 * PAGE + 0x800 + k * 16 + j * 4 ..][0..4], d, .little);
    @memset(ch.buf[7 * PAGE ..][0..PAGE], 0);
    const qsem = sem + 0x10;
    for ([_]u64{ 0x800, 0 }, [_]u32{ 0xc0ffee0a, 0xc0ffee03 }, [_]u64{ 0, 0x100 }, [_]u64{ 0, 4 }) |code_off, val, qoff, soff| {
        var qmd = gpfifo.buildComputeQmd(cva + 5 * PAGE + code_off, qsem + soff, val, 1, 32, false);
        gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75); // SASS_VERSION sm_75
        gpfifo.setQmdBitfield(&qmd, 1015, 992, 0); // SHADER_LOCAL_MEMORY_CRS_SIZE = 0 (Mesa gv100)
        for (qmd, 0..) |d, k| std.mem.writeInt(u32, ch.buf[6 * PAGE + qoff + k * 4 ..][0..4], d, .little);
    }
    const per_sm: u64 = 0x10000;
    const lw = [_]u32{
        gpfifo.makePacket(1, 0x0790 >> 2, 2), @truncate(tls_va >> 32), @truncate(tls_va), // SET_SHADER_LOCAL_MEMORY_A/B
        gpfifo.makePacket(1, 0x02e4 >> 2, 3), @truncate(per_sm >> 32), @truncate(per_sm & ~@as(u64, 0x7fff)), 0xff, // NON_THROTTLED A/B/C
        gpfifo.makePacket(1, 0x02a0 >> 2, 2), 0, 0xfe000000, // shared memory window
        gpfifo.makePacket(1, 0x07b0 >> 2, 2), 0, 0xff000000, // local memory window
        gpfifo.makePacket(1, 0x0310 >> 2, 1), 0x400,
        gpfifo.makePacket(1, 0x02b4 >> 2, 1), @truncate((cva + 6 * PAGE) >> 8), // SEND_PCAS_A (QMD A >> 8)
        gpfifo.makePacket(1, 0x02bc >> 2, 1), 3, // SEND_SIGNALING_PCAS_B: invalidate + schedule
        gpfifo.makePacket(1, 0x0110 >> 2, 1), 0, // WAIT_FOR_IDLE
        gpfifo.makePacket(1, 0x02b4 >> 2, 1), @truncate((cva + 6 * PAGE + 0x100) >> 8), // QMD B
        gpfifo.makePacket(1, 0x02bc >> 2, 1), 3,
        gpfifo.makePacket(1, 0x0110 >> 2, 1), 0,
    };
    const pb2 = ch.buf[3 * PAGE + 0x400 ..];
    for (lw, 0..) |v, k| std.mem.writeInt(u32, pb2[k * 4 ..][0..4], v, .little);
    std.mem.writeInt(u32, ch.buf[2 * PAGE + 8 ..][0..4], @truncate(cva + 3 * PAGE + 0x400), .little);
    std.mem.writeInt(u32, ch.buf[2 * PAGE + 12 ..][0..4], @as(u32, @truncate((cva + 3 * PAGE + 0x400) >> 32)) | (@as(u32, lw.len) << 10), .little);
    asm volatile ("mfence" ::: .{ .memory = true });
    userd.* = 2;
    asm volatile ("mfence" ::: .{ .memory = true });
    dev.wr(0x810090, token);
    const asemp: *align(1) volatile u32 = @ptrCast(ch.buf[4 * PAGE + 0x10 ..].ptr);
    const qsemp: *align(1) volatile u32 = @ptrCast(ch.buf[4 * PAGE + 0x14 ..].ptr);
    t = 0;
    while (t < 10_000 and qsemp.* != 0xc0ffee03) : (t += 1) volta.stallMicroseconds(100);
    try w.print(",\"empty_sem\":\"0x{x:0>8}\"", .{asemp.*});
    var good: u32 = 0;
    for (0..32) |i| {
        if (rd32(ch.buf, 7 * PAGE + i * 4) == @as(u32, @intCast(i)) * 3 + 0x1000) good += 1;
    }
    if (good == 32) gx = .{ .ready = true, .g = g, .ch = ch, .cva = cva, .token = token, .gp_put = 2, .vnext = vwin_pa + vwin_size, .runs = 0, .scratch = scratch, .vwin_size = vwin_size, .gsys = gsys };
    try w.print(",\"kernel_sem\":\"0x{x:0>8}\",\"kernel_wait_us\":{d},\"gp_get2\":{d},\"out\":[\"0x{x}\",\"0x{x}\",\"0x{x}\"],\"out_ok\":{d},\"status\":\"{s}\"}}", .{ qsemp.*, t * 100, gpget.*, rd32(ch.buf, 7 * PAGE), rd32(ch.buf, 7 * PAGE + 4), rd32(ch.buf, 7 * PAGE + 124), good, if (good == 32) "PASS" else "FAIL" });
}

// ---- persistent compute context (set by a passing grinit) ----
const Gx = struct { ready: bool = false, g: Gmmu = .{ .root = 0 }, ch: Mem = .{}, cva: u64 = 0, token: u32 = 0, gp_put: u32 = 0, vnext: u64 = 0, runs: u32 = 0, scratch: Mem = .{}, vwin_size: u64 = 0, gsys: Mem = .{} };
const GSYS_VA: u64 = 0xd0000000;
const GSYS_SIZE: usize = 0x2000000; // 0..8 MiB per-call matvec path, 8..32 MiB token command lists
const SCRATCH_VA: u64 = 0xc0000000;
const SCRATCH_SIZE: usize = 0x2000000; // 32 MiB
const VWIN_VA: u64 = 0x200000000; // 64 MiB VRAM window (outside RM's 4..4.5 GiB range)
const VWIN_SIZE: u64 = 0x4000000;

/// Push one compute launch (QMD at qmd_va) on the persistent GR channel and wait for its QMD semaphore.
/// Returns the wait in microseconds, or null on timeout.
fn launchQmd(dev: volta.VoltaDevice, qmd_va: u64, sem: *align(1) volatile u32, val: u32) ?u32 {
    const ch = gx.ch;
    const cva = gx.cva;
    const pbo: u64 = 0x800 + @as(u64, gx.gp_put % 4) * 0x100;
    const lw = [_]u32{
        gpfifo.makePacket(1, 0x02b4 >> 2, 1), @truncate(qmd_va >> 8),
        gpfifo.makePacket(1, 0x02bc >> 2, 1), 3,
        gpfifo.makePacket(1, 0x0110 >> 2, 1), 0,
    };
    for (lw, 0..) |v, k| std.mem.writeInt(u32, ch.buf[3 * PAGE + pbo + k * 4 ..][0..4], v, .little);
    const slot: usize = gx.gp_put % 512;
    std.mem.writeInt(u32, ch.buf[2 * PAGE + slot * 8 ..][0..4], @truncate(cva + 3 * PAGE + pbo), .little);
    std.mem.writeInt(u32, ch.buf[2 * PAGE + slot * 8 + 4 ..][0..4], @as(u32, @truncate((cva + 3 * PAGE + pbo) >> 32)) | (@as(u32, lw.len) << 10), .little);
    gx.gp_put = (gx.gp_put + 1) % 512;
    asm volatile ("mfence" ::: .{ .memory = true });
    const userd: *align(1) volatile u32 = @ptrCast(ch.buf[PAGE + 0x8c ..].ptr);
    userd.* = gx.gp_put;
    asm volatile ("mfence" ::: .{ .memory = true });
    dev.wr(0x810090, gx.token);
    var t: u32 = 0;
    while (t < 2_000_000 and sem.* != val) : (t += 1) volta.stallMicroseconds(1);
    return if (sem.* == val) t else null;
}

fn jsonU32(body: []const u8, key: []const u8) ?u32 {
    const i = std.mem.indexOf(u8, body, key) orelse return null;
    var j = i + key.len;
    while (j < body.len and body[j] == ' ') j += 1;
    var e = j;
    while (e < body.len and body[e] >= '0' and body[e] <= '9') e += 1;
    return std.fmt.parseInt(u32, body[j..e], 10) catch null;
}

/// POST /api/nv/matvec: y = A x in f32 (N = K = 256, one row per thread) on the GPU vs the CPU.
/// Small integer inputs keep every partial sum exact, so the check is bit-exact.
pub fn matvec(dev: volta.VoltaDevice, body: []const u8, w: anytype) !void {
    if (!gx.ready or gx.scratch.buf.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    // Optional {"grid":G,"k":K} (single digits/numbers) for isolating faults; defaults 8 CTAs x 256.
    const grid: u32 = jsonU32(body, "\"grid\":") orelse 8;
    const K: u32 = @min(jsonU32(body, "\"k\":") orelse 256, 256);
    const N: u32 = @as(u32, @min(grid, 8)) * 32;
    const sb = gx.scratch.buf;
    const A_OFF = 0;
    const X_OFF = 0x40000;
    const Y_OFF = 0x41000;
    const CODE_OFF: usize = 0x42000 + @as(usize, (gx.runs + 1) % 8) * 0x200; // fresh code VA per launch (no stale i-cache)
    const QMD_OFF = 0x43000;
    const SEM_OFF = 0x44000;
    var r: u32 = 0;
    while (r < N) : (r += 1) {
        var k: u32 = 0;
        while (k < K) : (k += 1) {
            const v: f32 = @floatFromInt(@as(i32, @intCast((r * 7 + k * 3) % 5)) - 2);
            std.mem.writeInt(u32, sb[A_OFF + (r * K + k) * 4 ..][0..4], @bitCast(v), .little);
        }
    }
    for (0..K) |k| std.mem.writeInt(u32, sb[X_OFF + k * 4 ..][0..4], @bitCast(@as(f32, @floatFromInt(k % 4))), .little);
    @memset(sb[Y_OFF..][0 .. N * 4], 0xff);
    const variant: u3 = @intCast(@min(jsonU32(body, "\"variant\":") orelse 0, 4));
    const kern = sass.buildMatvecVariant(SCRATCH_VA + A_OFF, SCRATCH_VA + X_OFF, SCRATCH_VA + Y_OFF, K, variant);
    for (kern, 0..) |ins, i| for (ins.toDwords(), 0..) |d, j| std.mem.writeInt(u32, sb[CODE_OFF + i * 16 + j * 4 ..][0..4], d, .little);
    gx.runs += 1;
    const val: u32 = 0xa7a70000 + gx.runs;
    var qmd = gpfifo.buildComputeQmd(SCRATCH_VA + CODE_OFF, SCRATCH_VA + SEM_OFF, val, N / 32, 32, false);
    gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75);
    gpfifo.setQmdBitfield(&qmd, 1015, 992, 0);
    // Lead 1: make the completion semaphore wait for the kernel's stores (default was FE_NONE / L1_NONE).
    gpfifo.setQmdBitfield(&qmd, 366, 366, 1); // RELEASE_MEMBAR_TYPE = FE_SYSMEMBAR
    gpfifo.setQmdBitfield(&qmd, 369, 368, 1); // CWD_MEMBAR_TYPE = L1_SYSMEMBAR
    for (qmd, 0..) |d, i| std.mem.writeInt(u32, sb[QMD_OFF + i * 4 ..][0..4], d, .little);
    const sem: *align(1) volatile u32 = @ptrCast(sb[SEM_OFF..].ptr);
    const us = launchQmd(dev, SCRATCH_VA + QMD_OFF, sem, val);
    // Control check: snapshot y at semaphore time, wait 5 ms, count rows that changed afterwards.
    var snap: [256]u32 = undefined;
    for (0..N) |row| snap[row] = @as(*align(1) volatile u32, @ptrCast(sb[Y_OFF + row * 4 ..].ptr)).*;
    volta.stallMicroseconds(5000);
    var late: u32 = 0;
    for (0..N) |row| {
        if (snap[row] != rd32(sb, Y_OFF + row * 4)) late += 1;
    }
    var good: u32 = 0;
    var first_bad: i64 = -1;
    for (0..N) |row| {
        var acc: f32 = 0;
        for (0..K) |k| {
            const a: f32 = @bitCast(rd32(sb, A_OFF + (row * K + k) * 4));
            const x: f32 = @bitCast(rd32(sb, X_OFF + k * 4));
            acc = @mulAdd(f32, a, x, acc);
        }
        if (rd32(sb, Y_OFF + row * 4) == @as(u32, @bitCast(acc))) good += 1 else if (first_bad < 0) first_bad = @intCast(row);
    }
    const y0: f32 = @bitCast(rd32(sb, Y_OFF));
    const y1: f32 = @bitCast(rd32(sb, Y_OFF + 4));
    try w.print("{{\"n\":{d},\"k\":{d},\"gpu_us\":{d},\"y0\":{d},\"y1\":{d},\"y31\":{d},\"y0_raw\":\"0x{x:0>8}\",\"rows_ok\":{d},\"rows_changed_after_sem\":{d},\"first_bad\":{d},\"status\":\"{s}\"}}", .{ N, K, us orelse 0, y0, y1, @as(f32, @bitCast(rd32(sb, Y_OFF + 31 * 4))), rd32(sb, Y_OFF), good, late, first_bad, if (good == N) "PASS" else if (us == null) "TIMEOUT" else "FAIL" });
}
var gx: Gx = .{};

/// Bump allocator for free VRAM above the context buffers (region ends at 0x174b70000, RM/WPR above).
// ponytail: bump only, no free; a real allocator when weights get loaded and unloaded.
pub fn vramAlloc(size: u64, align_bits: u6) ?u64 {
    if (!gx.ready) return null;
    const pa = alignUp(gx.vnext, align_bits);
    if (pa + size > 0x174b70000) return null;
    gx.vnext = pa + alignUp(size, 12);
    return pa;
}

/// POST /api/nv/run: launch the tid*3+base kernel again on the existing GR channel (no reboot).
pub fn runAgain(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gx.ready) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    gx.runs += 1;
    const ch = gx.ch;
    const cva = gx.cva;
    const base: u32 = 0x2000 + gx.runs * 0x100;
    const val: u32 = 0xc0de0000 + gx.runs;
    const kern = sass.buildTid3Kernel(cva + 7 * PAGE, base);
    for (kern, 0..) |ins, k| for (ins.toDwords(), 0..) |d, j| std.mem.writeInt(u32, ch.buf[5 * PAGE + k * 16 + j * 4 ..][0..4], d, .little);
    @memset(ch.buf[7 * PAGE ..][0..PAGE], 0);
    var qmd = gpfifo.buildComputeQmd(cva + 5 * PAGE, cva + 4 * PAGE + 0x20, val, 1, 32, false);
    gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75);
    gpfifo.setQmdBitfield(&qmd, 1015, 992, 0);
    for (qmd, 0..) |d, k| std.mem.writeInt(u32, ch.buf[6 * PAGE + 0x200 + k * 4 ..][0..4], d, .little);
    const pbo: u64 = 0x800 + @as(u64, gx.gp_put % 4) * 0x100;
    const lw = [_]u32{
        gpfifo.makePacket(1, 0x02b4 >> 2, 1), @truncate((cva + 6 * PAGE + 0x200) >> 8),
        gpfifo.makePacket(1, 0x02bc >> 2, 1), 3,
        gpfifo.makePacket(1, 0x0110 >> 2, 1), 0,
    };
    for (lw, 0..) |v, k| std.mem.writeInt(u32, ch.buf[3 * PAGE + pbo + k * 4 ..][0..4], v, .little);
    const slot: usize = gx.gp_put % 512;
    std.mem.writeInt(u32, ch.buf[2 * PAGE + slot * 8 ..][0..4], @truncate(cva + 3 * PAGE + pbo), .little);
    std.mem.writeInt(u32, ch.buf[2 * PAGE + slot * 8 + 4 ..][0..4], @as(u32, @truncate((cva + 3 * PAGE + pbo) >> 32)) | (@as(u32, lw.len) << 10), .little);
    gx.gp_put = (gx.gp_put + 1) % 512;
    asm volatile ("mfence" ::: .{ .memory = true });
    const userd: *align(1) volatile u32 = @ptrCast(ch.buf[PAGE + 0x8c ..].ptr);
    userd.* = gx.gp_put;
    asm volatile ("mfence" ::: .{ .memory = true });
    dev.wr(0x810090, gx.token);
    const semp: *align(1) volatile u32 = @ptrCast(ch.buf[4 * PAGE + 0x20 ..].ptr);
    var t: u32 = 0;
    while (t < 10_000 and semp.* != val) : (t += 1) volta.stallMicroseconds(10);
    var good: u32 = 0;
    for (0..32) |i| {
        if (rd32(ch.buf, 7 * PAGE + i * 4) == @as(u32, @intCast(i)) * 3 + base) good += 1;
    }
    try w.print("{{\"run\":{d},\"base\":\"0x{x}\",\"wait_us\":{d},\"out_ok\":{d},\"status\":\"{s}\"}}", .{ gx.runs, base, t * 10, good, if (good == 32) "PASS" else "FAIL" });
}

/// POST /api/nv/init: the whole bring-up in one call (FRTS, firmware fetch, GSP boot, static info,
/// RM objects, GR context + test kernels). Leaves the persistent compute context ready.
pub fn initAll(dev: volta.VoltaDevice, w: anytype) !void {
    if (gx.ready) return w.writeAll("{\"status\":\"ok\",\"message\":\"already initialized\"}");
    try w.writeAll("{\"frts\":");
    try @import("nv_fwsec.zig").runFrts(dev, true, w);
    try w.writeAll(",\"gspfw\":");
    try gsp.fetchReport(w);
    try w.writeAll(",\"gspboot\":");
    try boot(dev, w);
    if (!gsp_running) return w.writeAll(",\"status\":\"FAIL\"}");
    try w.writeAll(",\"gspinfo\":");
    try staticInfo(dev, w);
    try w.writeAll(",\"rmalloc\":");
    try rmAllocBasic(dev, w);
    try w.writeAll(",\"grinit\":");
    try grInit(dev, w);
    try w.print(",\"status\":\"{s}\"}}", .{if (gx.ready) "PASS" else "FAIL"});
}

/// POST /api/nv/gspmsgs: drain every pending GSP->CPU message; report function, length and the first
/// 96 payload bytes (RC_TRIGGERED 0x1004, MMU_FAULT_QUEUED 0x1005, OS_ERROR_LOG 0x1006, ...).
pub fn drainMsgs(dev: volta.VoltaDevice, w: anytype) !void {
    if (st.shm.buf.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"no GSP boot this session\"}");
    try w.writeAll("{\"msgs\":[");
    var n: u32 = 0;
    const shm = st.shm;
    const msgq_tx: *align(1) volatile MsgqTxHeader = @ptrCast(shm.buf[MSGQ..].ptr);
    const msgq_rptr: *align(1) volatile u32 = @ptrCast(shm.buf[CMDQ + 32 ..].ptr);
    const cnt: u32 = (Q_SIZE - PAGE) / PAGE;
    _ = dev;
    while (n < 40) : (n += 1) {
        const rp = msgq_rptr.*;
        if (msgq_tx.writePtr == rp) break;
        const elems = @min(@max(rd32(shm.buf[MSGQ + PAGE + @as(usize, rp) * PAGE ..], 40), 1), 16);
        for (0..elems) |k| {
            const slot = (rp + @as(u32, @intCast(k))) % cnt;
            @memcpy(reply_buf[k * PAGE ..][0..PAGE], shm.buf[MSGQ + PAGE + @as(usize, slot) * PAGE ..][0..PAGE]);
        }
        msgq_rptr.* = (rp + elems) % cnt;
        const r = reply_buf[ELEM_HDR..];
        try w.print("{s}{{\"func\":\"0x{x}\",\"len\":{d},\"result\":\"0x{x}\",\"payload\":\"", .{ if (n > 0) "," else "", rd32(r, 12), rd32(r, 8), rd32(r, 16) });
        for (r[RPC_HDR..][0..32]) |b| try w.print("{x:0>2}", .{b});
        try w.writeAll("\",\"text\":\"");
        const plen = @min(rd32(r, 8) -| RPC_HDR, 900);
        for (r[RPC_HDR + 12 ..][0..plen]) |b| {
            if (b == 0) break;
            try w.writeByte(if (b >= 0x20 and b < 0x7f and b != '"' and b != 0x5c) b else ' ');
        }
        try w.writeAll("\"}");
    }
    try w.print("],\"count\":{d}}}", .{n});
}

/// GET /api/nv/reg?off=0x...: read one BAR0 register of the NVIDIA display device (read-only).
pub fn regRead(dev: volta.VoltaDevice, path: []const u8, w: anytype) !void {
    const i = std.mem.indexOf(u8, path, "off=") orelse return w.writeAll("{\"status\":\"error\",\"message\":\"off=\"}");
    var tail = path[i + 4 ..];
    if (std.mem.startsWith(u8, tail, "0x")) tail = tail[2..];
    const off = std.fmt.parseInt(u32, tail, 16) catch return w.writeAll("{\"status\":\"error\",\"message\":\"hex\"}");
    if (off >= 0x1000000 or off & 3 != 0) return w.writeAll("{\"status\":\"error\",\"message\":\"range\"}");
    try w.print("{{\"off\":\"0x{x}\",\"val\":\"0x{x:0>8}\"}}", .{ off, dev.rd(off) });
}

/// POST /api/nv/bench: 2048x2048 f32 matvec. A is built on the CPU in sysmem, copied into the VRAM window
/// by a GPU copy kernel, then y = A x runs from sysmem and from VRAM; the VRAM result is checked bit-exactly.
pub fn bench(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gx.ready or gx.scratch.buf.len < SCRATCH_SIZE) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    const N: u32 = 2048;
    const K: u32 = 2048;
    const sb = gx.scratch.buf;
    const A_OFF: usize = 0; // 16 MiB
    const X_OFF: usize = 0x1000000;
    const Y_OFF: usize = 0x1004000;
    const CODE_OFF: usize = 0x1010000;
    const QMD_OFF: usize = 0x1018000;
    const SEM_OFF: usize = 0x101c000;
    var r: u32 = 0;
    while (r < N) : (r += 1) {
        var k: u32 = 0;
        while (k < K) : (k += 1) {
            const v: f32 = @floatFromInt(@as(i32, @intCast((r * 7 + k * 3) % 5)) - 2);
            std.mem.writeInt(u32, sb[A_OFF + (@as(usize, r) * K + k) * 4 ..][0..4], @bitCast(v), .little);
        }
    }
    for (0..K) |k| std.mem.writeInt(u32, sb[X_OFF + k * 4 ..][0..4], @bitCast(@as(f32, @floatFromInt(k % 4))), .little);
    const sem: *align(1) volatile u32 = @ptrCast(sb[SEM_OFF..].ptr);
    const Job = struct { code: []const sass.Instr, grid: u32, grid_y: u32 = 1, regs: u32 = 32 };
    var times: [8]u32 = .{ 0, 0, 0, 0, 0, 0, 0, 0 };
    const copy = sass.buildCopyKernel(SCRATCH_VA + A_OFF, VWIN_VA, 256); // 4M words / (512 CTAs * 32 threads)
    const mv_sys = sass.buildMatvecF32(SCRATCH_VA + A_OFF, SCRATCH_VA + X_OFF, SCRATCH_VA + Y_OFF, K);
    const mv_vid = sass.buildMatvecF32(VWIN_VA, SCRATCH_VA + X_OFF, SCRATCH_VA + Y_OFF + 0x2000, K);
    const copy_t = sass.buildCopyKernel(SCRATCH_VA + A_OFF, VWIN_VA + 0x1000000, 256);
    const mv_col = sass.buildMatvecStrided(VWIN_VA + 0x1000000, SCRATCH_VA + X_OFF, SCRATCH_VA + Y_OFF + 0x4000, K, 4, N * 4);
    const S: u32 = 16; // K slices for split-K
    const PART_VA = VWIN_VA + 0x2000000;
    for (0..S) |i| std.mem.writeInt(u32, sb[X_OFF + 0x2000 + i * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    const XV_VA = VWIN_VA + 0x2100000; // x (+ ones at +0x2000) copied into VRAM
    const copy_x = sass.buildCopyKernel(SCRATCH_VA + X_OFF, XV_VA, 66); // 32 threads x 66 words = x + 64 ones
    for (S..64) |i| std.mem.writeInt(u32, sb[X_OFF + 0x2000 + i * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    const mv_split = sass.buildMatvecSplitK16(VWIN_VA, XV_VA, PART_VA, N, K, S);
    const mv_red = sass.buildMatvecStrided(PART_VA, XV_VA + 0x2000, SCRATCH_VA + Y_OFF + 0x6000, S, 4, N * 4);
    const jobs = [_]Job{ .{ .code = &copy, .grid = 512 }, .{ .code = &mv_sys, .grid = N / 32 }, .{ .code = &mv_vid, .grid = N / 32 }, .{ .code = &copy_t, .grid = 512 }, .{ .code = &mv_col, .grid = N / 32 }, .{ .code = &copy_x, .grid = 1 }, .{ .code = &mv_split, .grid = N / 32, .grid_y = S, .regs = 64 }, .{ .code = &mv_red, .grid = N / 32 } };
    @memset(sb[Y_OFF..][0 .. 4 * 0x2000], 0xff);
    for (jobs, 0..) |j, ji| {
        if (ji == 3) { // rewrite the sysmem staging copy of A column-major for the coalesced kernel
            var c: u32 = 0;
            while (c < K) : (c += 1) {
                var rr: u32 = 0;
                while (rr < N) : (rr += 1) {
                    const v: f32 = @floatFromInt(@as(i32, @intCast((rr * 7 + c * 3) % 5)) - 2);
                    std.mem.writeInt(u32, sb[A_OFF + (@as(usize, c) * N + rr) * 4 ..][0..4], @bitCast(v), .little);
                }
            }
        }
        const code_off = CODE_OFF + ji * 0x400;
        for (j.code, 0..) |ins, i| for (ins.toDwords(), 0..) |d, q| std.mem.writeInt(u32, sb[code_off + i * 16 + q * 4 ..][0..4], d, .little);
        gx.runs += 1;
        const val: u32 = 0xbe0c0000 + gx.runs;
        var qmd = gpfifo.buildComputeQmd(SCRATCH_VA + code_off, SCRATCH_VA + SEM_OFF, val, j.grid, 32, false);
        gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75);
        gpfifo.setQmdBitfield(&qmd, 1015, 992, 0);
        gpfifo.setQmdBitfield(&qmd, 366, 366, 1);
        gpfifo.setQmdBitfield(&qmd, 369, 368, 1);
        gpfifo.setQmdBitfield(&qmd, 431, 416, j.grid_y); // CTA_RASTER_HEIGHT
        gpfifo.setQmdBitfield(&qmd, 991, 984, j.regs); // REGISTER_COUNT
        gpfifo.setQmdBitfield(&qmd, 656, 648, j.regs); // REGISTER_COUNT_V
        const qoff = QMD_OFF + ji * 0x100;
        for (qmd, 0..) |d, i| std.mem.writeInt(u32, sb[qoff + i * 4 ..][0..4], d, .little);
        times[ji] = launchQmd(dev, SCRATCH_VA + qoff, sem, val) orelse return w.print("{{\"status\":\"TIMEOUT\",\"job\":{d}}}", .{ji});
    }
    var ok_sys: u32 = 0;
    var ok_vid: u32 = 0;
    var ok_col: u32 = 0;
    var ok_split: u32 = 0;
    for (0..N) |row| {
        var acc: f32 = 0;
        for (0..K) |k| {
            const a: f32 = @floatFromInt(@as(i32, @intCast((row * 7 + k * 3) % 5)) - 2);
            const x: f32 = @bitCast(rd32(sb, X_OFF + k * 4));
            acc = @mulAdd(f32, a, x, acc);
        }
        const want: u32 = @bitCast(acc);
        if (rd32(sb, Y_OFF + row * 4) == want) ok_sys += 1;
        if (rd32(sb, Y_OFF + 0x2000 + row * 4) == want) ok_vid += 1;
        if (rd32(sb, Y_OFF + 0x4000 + row * 4) == want) ok_col += 1;
        if (rd32(sb, Y_OFF + 0x6000 + row * 4) == want) ok_split += 1;
    }
    const mb: u32 = N * K * 4 / (1024 * 1024);
    try w.print("{{\"n\":{d},\"k\":{d},\"a_mib\":{d},\"copy_us\":{d},\"matvec_sysmem_us\":{d},\"matvec_vram_us\":{d},\"vram_gbps\":{d},\"rows_ok_sysmem\":{d},\"rows_ok_vram\":{d},\"matvec_vram_colmajor_us\":{d},\"colmajor_gbps\":{d},\"rows_ok_colmajor\":{d},\"splitk_us\":[{d},{d}],\"splitk_gbps\":{d},\"rows_ok_splitk\":{d},\"status\":\"{s}\"}}", .{ N, K, mb, times[0], times[1], times[2], if (times[2] > 0) @as(u64, N) * K * 4 / 1000 / times[2] else 0, ok_sys, ok_vid, times[4], if (times[4] > 0) @as(u64, N) * K * 4 / 1000 / times[4] else 0, ok_col, times[6], times[7], if (times[6] + times[7] > 0) @as(u64, N) * K * 4 / 1000 / (times[6] + times[7]) else 0, ok_split, if (ok_vid == N and ok_sys == N and ok_col == N and ok_split == N) "PASS" else "FAIL" });
}

/// POST /api/nv/q8bench: 2048x2048 Q8_0 matvec (int8 weights + f32 block scales, x quantized to int8),
/// split-K on the GPU from VRAM vs the same q8_0 x q8_0 dot on the CPU (bit-exact).
pub fn q8bench(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gx.ready or gx.scratch.buf.len < SCRATCH_SIZE) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    const N: u32 = 2048;
    const K: u32 = 2048;
    const S: u32 = 16;
    const NB = K / 32;
    const sb = gx.scratch.buf;
    // Staging (sysmem), copied to VRAM as one block.
    const W_OFF: usize = 0;
    const DW_OFF: usize = 0x400000;
    const QX_OFF: usize = 0x480000;
    const DX_OFF: usize = 0x480800;
    const ONES_OFF: usize = 0x481000;
    const STAGE_WORDS: u32 = 512 * 32 * 73; // >= 0x481040 / 4
    const Y_OFF: usize = 0x1004000 + 0x8000;
    const CODE_OFF: usize = 0x1012000;
    const QMD_OFF: usize = 0x1018800;
    const SEM_OFF: usize = 0x101c100;
    const V = VWIN_VA + 0x2200000; // VRAM copy of the staging block
    const PART_VA = VWIN_VA + 0x2000000;
    var r: u32 = 0;
    while (r < N) : (r += 1) {
        var k: u32 = 0;
        while (k < K) : (k += 1) sb[W_OFF + @as(usize, r) * K + k] = @bitCast(@as(i8, @intCast(@as(i32, @intCast((r * 7 + k * 3) % 5)) - 2)));
        for (0..NB) |b| std.mem.writeInt(u32, sb[DW_OFF + (@as(usize, r) * NB + b) * 4 ..][0..4], @bitCast(0.5 + @as(f32, @floatFromInt((b + r) % 3)) * 0.25), .little);
    }
    for (0..K) |k| sb[QX_OFF + k] = @bitCast(@as(i8, @intCast(@as(i32, @intCast(k % 7)) - 3)));
    for (0..NB) |b| std.mem.writeInt(u32, sb[DX_OFF + b * 4 ..][0..4], @bitCast(0.25 * @as(f32, @floatFromInt(1 + b % 2))), .little);
    for (0..32) |i| std.mem.writeInt(u32, sb[ONES_OFF + i * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    @memset(sb[Y_OFF..][0 .. N * 4], 0xff);
    const sem: *align(1) volatile u32 = @ptrCast(sb[SEM_OFF..].ptr);
    const copy = sass.buildCopyKernel(SCRATCH_VA + W_OFF, V, STAGE_WORDS / (512 * 32));
    const part = sass.buildMatvecQ8SplitK(V + W_OFF, V + DW_OFF, V + QX_OFF, V + DX_OFF, PART_VA, N, K, S);
    const red = sass.buildMatvecStrided(PART_VA, V + ONES_OFF, SCRATCH_VA + Y_OFF, S, 4, N * 4);
    const Job = struct { code: []const sass.Instr, grid: u32, grid_y: u32 = 1, regs: u32 = 32 };
    const jobs = [_]Job{ .{ .code = &copy, .grid = 512 }, .{ .code = &part, .grid = N / 32, .grid_y = S, .regs = 48 }, .{ .code = &red, .grid = N / 32 } };
    var times: [3]u32 = .{ 0, 0, 0 };
    for (jobs, 0..) |j, ji| {
        const code_off = CODE_OFF + ji * 0x400;
        for (j.code, 0..) |ins, i| for (ins.toDwords(), 0..) |d, q| std.mem.writeInt(u32, sb[code_off + i * 16 + q * 4 ..][0..4], d, .little);
        gx.runs += 1;
        const val: u32 = 0x9a800000 + gx.runs;
        var qmd = gpfifo.buildComputeQmd(SCRATCH_VA + code_off, SCRATCH_VA + SEM_OFF, val, j.grid, 32, false);
        gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75);
        gpfifo.setQmdBitfield(&qmd, 1015, 992, 0);
        gpfifo.setQmdBitfield(&qmd, 366, 366, 1);
        gpfifo.setQmdBitfield(&qmd, 369, 368, 1);
        gpfifo.setQmdBitfield(&qmd, 431, 416, j.grid_y);
        gpfifo.setQmdBitfield(&qmd, 991, 984, j.regs);
        gpfifo.setQmdBitfield(&qmd, 656, 648, j.regs);
        const qoff = QMD_OFF + ji * 0x100;
        for (qmd, 0..) |d, i| std.mem.writeInt(u32, sb[qoff + i * 4 ..][0..4], d, .little);
        times[ji] = launchQmd(dev, SCRATCH_VA + qoff, sem, val) orelse return w.print("{{\"status\":\"TIMEOUT\",\"job\":{d}}}", .{ji});
    }
    // CPU: same order as the GPU (per slice: blocks in order, acc = fma(float(isum), dw*dx, acc); then slices summed in order).
    var ok: u32 = 0;
    var first_bad: i64 = -1;
    for (0..N) |row| {
        var total: f32 = 0;
        for (0..S) |sl| {
            var acc: f32 = 0;
            for (0..NB / S) |bi| {
                const b = sl * (NB / S) + bi;
                var isum: i32 = 0;
                for (0..32) |q| {
                    const kk = b * 32 + q;
                    isum += @as(i32, @as(i8, @bitCast(sb[W_OFF + row * K + kk]))) * @as(i32, @as(i8, @bitCast(sb[QX_OFF + kk])));
                }
                const dw: f32 = @bitCast(rd32(sb, DW_OFF + (row * NB + b) * 4));
                const dx: f32 = @bitCast(rd32(sb, DX_OFF + b * 4));
                acc = @mulAdd(f32, @floatFromInt(isum), dw * dx, acc);
            }
            total = @mulAdd(f32, acc, 1.0, total);
        }
        if (rd32(sb, Y_OFF + row * 4) == @as(u32, @bitCast(total))) ok += 1 else if (first_bad < 0) first_bad = @intCast(row);
    }
    const bytes: u64 = @as(u64, N) * K + @as(u64, N) * NB * 4; // weights + scales
    try w.print("{{\"n\":{d},\"k\":{d},\"weight_mib\":{d},\"copy_us\":{d},\"q8_us\":[{d},{d}],\"q8_gbps\":{d},\"y0\":{d},\"rows_ok\":{d},\"first_bad\":{d},\"status\":\"{s}\"}}", .{ N, K, bytes / (1024 * 1024), times[0], times[1], times[2], if (times[1] + times[2] > 0) bytes / 1000 / (times[1] + times[2]) else 0, @as(f32, @bitCast(rd32(sb, Y_OFF))), ok, first_bad, if (ok == N) "PASS" else "FAIL" });
}

var q4_x: [2048]f32 = undefined;
var q4_y_cpu: [2048]f32 = undefined;

/// POST /api/nv/q4k: blk.0.shortconv_out of the loaded Tier-2 LFM2 model (Q4_K, 2048x2048) on the GPU.
/// Checks: bit-exact vs a CPU run of the same repacked formula, and the error vs Kyaotik's real CPU
/// matvec (llm.matvec, q8_K activations) on the same f32 x.
pub fn q4kReal(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gx.ready or gx.scratch.buf.len < SCRATCH_SIZE) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    const tier2 = @import("tier2.zig");
    const llm = @import("llm.zig");
    if (!tier2.ready or tier2.model.layers.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"Tier-2 model not loaded\"}");
    const t = tier2.model.layers[0].shortconv_out orelse return w.writeAll("{\"status\":\"error\",\"message\":\"layer 0 has no shortconv_out\"}");
    if (t.typ != .q4_k or t.ne0 != 2048 or t.ne1 != 2048) return w.print("{{\"status\":\"error\",\"typ\":\"{s}\",\"ne\":[{d},{d}]}}", .{ @tagName(t.typ), t.ne0, t.ne1 });
    const N: u32 = 2048;
    const K: u32 = 2048;
    const S: u32 = 16;
    const NSB = K / 32;
    const sb = gx.scratch.buf;
    const W_OFF: usize = 0;
    const S_OFF: usize = 0x200000;
    const NM_OFF: usize = 0x280000;
    const QX_OFF: usize = 0x300000;
    const DX_OFF: usize = 0x300800;
    const XS_OFF: usize = 0x300c00;
    const ONES_OFF: usize = 0x301000;
    const Y_OFF: usize = 0x1004000 + 0xa000;
    const CODE_OFF: usize = 0x1012000;
    const QMD_OFF: usize = 0x1018800;
    const SEM_OFF: usize = 0x101c200;
    const V = VWIN_VA + 0x2200000;
    const PART_VA = VWIN_VA + 0x2000000;
    // Repack Q4_K -> W4 (qs bytes as-is) + per-sub-block f32 scale / negated min.
    for (0..N) |r| {
        const row = t.row(r);
        for (0..K / 256) |b| {
            const blk = row[b * 144 ..][0..144];
            const d: f32 = @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, blk[0..2], .little))));
            const dmin: f32 = @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, blk[2..4], .little))));
            @memcpy(sb[W_OFF + r * (K / 2) + b * 128 ..][0..128], blk[16..144]);
            for (0..8) |j| {
                const sm = llm.scaleMinK4(j, blk[4..16]);
                const idx = r * NSB + b * 8 + j;
                std.mem.writeInt(u32, sb[S_OFF + idx * 4 ..][0..4], @bitCast(d * @as(f32, @floatFromInt(sm.sc))), .little);
                std.mem.writeInt(u32, sb[NM_OFF + idx * 4 ..][0..4], @bitCast(-(dmin * @as(f32, @floatFromInt(sm.m)))), .little);
            }
        }
    }
    // Activation: deterministic f32 x, quantized per 32 like q8 (dx = max|x|/127).
    for (0..K) |k| q4_x[k] = @as(f32, @floatFromInt(@as(i32, @intCast((k * 37) % 101)) - 50)) / 25.0;
    for (0..NSB) |j| {
        var amax: f32 = 0;
        for (0..32) |q| amax = @max(amax, @abs(q4_x[j * 32 + q]));
        const dx: f32 = if (amax > 0) amax / 127.0 else 1.0;
        var sum: i32 = 0;
        for (0..32) |q| {
            const v: i32 = @intFromFloat(@round(q4_x[j * 32 + q] / dx));
            sb[QX_OFF + j * 32 + q] = @bitCast(@as(i8, @intCast(v)));
            sum += v;
        }
        std.mem.writeInt(u32, sb[DX_OFF + j * 4 ..][0..4], @bitCast(dx), .little);
        std.mem.writeInt(u32, sb[XS_OFF + j * 4 ..][0..4], @bitCast(dx * @as(f32, @floatFromInt(sum))), .little);
    }
    for (0..32) |i| std.mem.writeInt(u32, sb[ONES_OFF + i * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    @memset(sb[Y_OFF..][0 .. N * 4], 0xff);
    const sem: *align(1) volatile u32 = @ptrCast(sb[SEM_OFF..].ptr);
    const copy = sass.buildCopyKernel(SCRATCH_VA, V, 49); // 512*32*49 words >= 0x301080 bytes
    var kbuf: [128]sass.Instr = undefined;
    const part = sass.buildMatvecQ4KSplitK(&kbuf, V + W_OFF, V + S_OFF, V + NM_OFF, V + QX_OFF, V + DX_OFF, V + XS_OFF, PART_VA, N, K, S);
    const red = sass.buildMatvecStrided(PART_VA, V + ONES_OFF, SCRATCH_VA + Y_OFF, S, 4, N * 4);
    const Job = struct { code: []const sass.Instr, grid: u32, grid_y: u32 = 1, regs: u32 = 32 };
    const jobs = [_]Job{ .{ .code = &copy, .grid = 512 }, .{ .code = part, .grid = N / 32, .grid_y = S, .regs = 80 }, .{ .code = &red, .grid = N / 32 } };
    var times: [3]u32 = .{ 0, 0, 0 };
    for (jobs, 0..) |j, ji| {
        const code_off = CODE_OFF + ji * 0x800;
        for (j.code, 0..) |ins, i| for (ins.toDwords(), 0..) |dw, q| std.mem.writeInt(u32, sb[code_off + i * 16 + q * 4 ..][0..4], dw, .little);
        gx.runs += 1;
        const val: u32 = 0x94c00000 + gx.runs;
        var qmd = gpfifo.buildComputeQmd(SCRATCH_VA + code_off, SCRATCH_VA + SEM_OFF, val, j.grid, 32, false);
        gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75);
        gpfifo.setQmdBitfield(&qmd, 1015, 992, 0);
        gpfifo.setQmdBitfield(&qmd, 366, 366, 1);
        gpfifo.setQmdBitfield(&qmd, 369, 368, 1);
        gpfifo.setQmdBitfield(&qmd, 431, 416, j.grid_y);
        gpfifo.setQmdBitfield(&qmd, 991, 984, j.regs);
        gpfifo.setQmdBitfield(&qmd, 656, 648, j.regs);
        const qoff = QMD_OFF + ji * 0x100;
        for (qmd, 0..) |dw, i| std.mem.writeInt(u32, sb[qoff + i * 4 ..][0..4], dw, .little);
        times[ji] = launchQmd(dev, SCRATCH_VA + qoff, sem, val) orelse return w.print("{{\"status\":\"TIMEOUT\",\"job\":{d}}}", .{ji});
    }
    // 1) Bit-exact: same formula and order on the CPU.
    var exact: u32 = 0;
    for (0..N) |r| {
        var total: f32 = 0;
        for (0..S) |slc| {
            var acc: f32 = 0;
            for (0..(K / S) / 64) |ci| {
                const c = slc * (K / S) / 64 + ci;
                var il: i32 = 0;
                var ih: i32 = 0;
                for (0..32) |q| {
                    const byte = sb[W_OFF + r * (K / 2) + c * 32 + q];
                    il += @as(i32, byte & 0xf) * @as(i32, @as(i8, @bitCast(sb[QX_OFF + c * 64 + q])));
                    ih += @as(i32, byte >> 4) * @as(i32, @as(i8, @bitCast(sb[QX_OFF + c * 64 + 32 + q])));
                }
                inline for (.{ 0, 1 }) |h| {
                    const g = 2 * c + h;
                    const s: f32 = @bitCast(rd32(sb, S_OFF + (r * NSB + g) * 4));
                    const nm: f32 = @bitCast(rd32(sb, NM_OFF + (r * NSB + g) * 4));
                    const dx: f32 = @bitCast(rd32(sb, DX_OFF + g * 4));
                    const xs: f32 = @bitCast(rd32(sb, XS_OFF + g * 4));
                    acc = @mulAdd(f32, @floatFromInt(if (h == 0) il else ih), s * dx, acc);
                    acc = @mulAdd(f32, nm, xs, acc);
                }
            }
            total = @mulAdd(f32, acc, 1.0, total);
        }
        if (rd32(sb, Y_OFF + r * 4) == @as(u32, @bitCast(total))) exact += 1;
    }
    // 2) Kyaotik's real CPU path on the same f32 x.
    llm.matvec(&q4_y_cpu, t, &q4_x);
    var max_err: f32 = 0;
    var max_ref: f32 = 0;
    var se: f64 = 0;
    var sr: f64 = 0;
    for (0..N) |r| {
        const g: f32 = @bitCast(rd32(sb, Y_OFF + r * 4));
        const e = @abs(g - q4_y_cpu[r]);
        max_err = @max(max_err, e);
        max_ref = @max(max_ref, @abs(q4_y_cpu[r]));
        se += @as(f64, e) * e;
        sr += @as(f64, q4_y_cpu[r]) * q4_y_cpu[r];
    }
    const rel = if (sr > 0) @sqrt(se / sr) else 0;
    const bytes: u64 = @as(u64, N) * K / 2 + @as(u64, N) * NSB * 8;
    try w.print("{{\"tensor\":\"blk.0.shortconv.out_proj\",\"typ\":\"q4_k\",\"gpu_us\":[{d},{d}],\"copy_us\":{d},\"gpu_bytes_kib\":{d},\"rows_bit_exact\":{d},\"y0_gpu\":{d},\"y0_cpu_kyaotik\":{d},\"max_abs_err\":{d},\"max_abs_ref\":{d},\"rel_rms_err\":{d},\"status\":\"{s}\"}}", .{ times[1], times[2], times[0], bytes / 1024, exact, @as(f32, @bitCast(rd32(sb, Y_OFF))), q4_y_cpu[0], max_err, max_ref, rel, if (exact == N and rel < 0.02) "PASS" else "FAIL" });
}

var q6_x: [7168]f32 = undefined;
var q6_y_cpu: [2048]f32 = undefined;

/// POST /api/nv/q6k: blk.0.ffn_down of the loaded Tier-2 LFM2 model (Q6_K, 7168 in x 2048 out) on the GPU.
/// Same two checks as /api/nv/q4k.
pub fn q6kReal(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gx.ready or gx.scratch.buf.len < SCRATCH_SIZE) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    const tier2 = @import("tier2.zig");
    const llm = @import("llm.zig");
    if (!tier2.ready or tier2.model.layers.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"Tier-2 model not loaded\"}");
    const t = tier2.model.layers[0].w_down;
    if (t.typ != .q6_k or t.ne0 != 7168 or t.ne1 != 2048) return w.print("{{\"status\":\"error\",\"typ\":\"{s}\",\"ne\":[{d},{d}]}}", .{ @tagName(t.typ), t.ne0, t.ne1 });
    const N: u32 = 2048;
    const K: u32 = 7168;
    const S: u32 = 16;
    const sb = gx.scratch.buf;
    const W_OFF: usize = 0; // 14 MiB int8
    const S_OFF: usize = 0x1200000; // 3.5 MiB f32 per 16
    const QX_OFF: usize = 0x1600000;
    const DX_OFF: usize = 0x1602000;
    const ONES_OFF: usize = 0x1603000;
    const Y_OFF: usize = 0x1004000 + 0xc000;
    const CODE_OFF: usize = 0x1012000;
    const QMD_OFF: usize = 0x1018800;
    const SEM_OFF: usize = 0x101c300;
    const V = VWIN_VA + 0x2200000;
    const PART_VA = VWIN_VA + 0x2000000;
    for (0..N) |r| {
        const row = t.row(r);
        for (0..K / 256) |b| {
            const blk = row[b * 210 ..][0..210];
            const d: f32 = @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, blk[208..210], .little))));
            const dst = sb[W_OFF + r * K + b * 256 ..][0..256];
            for (0..2) |nh| {
                const ql = blk[nh * 64 ..];
                const qh = blk[128 + nh * 32 ..];
                for (0..32) |l| {
                    const o = nh * 128;
                    dst[o + l] = @bitCast(@as(i8, @intCast(@as(i32, (ql[l] & 0xF) | (((qh[l] >> 0) & 3) << 4)) - 32)));
                    dst[o + l + 32] = @bitCast(@as(i8, @intCast(@as(i32, (ql[l + 32] & 0xF) | (((qh[l] >> 2) & 3) << 4)) - 32)));
                    dst[o + l + 64] = @bitCast(@as(i8, @intCast(@as(i32, (ql[l] >> 4) | (((qh[l] >> 4) & 3) << 4)) - 32)));
                    dst[o + l + 96] = @bitCast(@as(i8, @intCast(@as(i32, (ql[l + 32] >> 4) | (((qh[l] >> 6) & 3) << 4)) - 32)));
                }
            }
            for (0..16) |g| {
                const sc: f32 = @floatFromInt(@as(i8, @bitCast(blk[192 + g])));
                std.mem.writeInt(u32, sb[S_OFF + (r * (K / 16) + b * 16 + g) * 4 ..][0..4], @bitCast(d * sc), .little);
            }
        }
    }
    for (0..K) |k| q6_x[k] = @as(f32, @floatFromInt(@as(i32, @intCast((k * 53) % 97)) - 48)) / 30.0;
    for (0..K / 32) |j| {
        var amax: f32 = 0;
        for (0..32) |q| amax = @max(amax, @abs(q6_x[j * 32 + q]));
        const dx: f32 = if (amax > 0) amax / 127.0 else 1.0;
        for (0..32) |q| sb[QX_OFF + j * 32 + q] = @bitCast(@as(i8, @intFromFloat(@round(q6_x[j * 32 + q] / dx))));
        std.mem.writeInt(u32, sb[DX_OFF + j * 4 ..][0..4], @bitCast(dx), .little);
    }
    for (0..32) |i| std.mem.writeInt(u32, sb[ONES_OFF + i * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    @memset(sb[Y_OFF..][0 .. N * 4], 0xff);
    const sem: *align(1) volatile u32 = @ptrCast(sb[SEM_OFF..].ptr);
    const copy = sass.buildCopyKernel(SCRATCH_VA, V, 357); // 512*32*357 words >= 0x1604000 bytes
    var kbuf: [96]sass.Instr = undefined;
    const part = sass.buildMatvecQ6SplitK(&kbuf, V + W_OFF, V + S_OFF, V + QX_OFF, V + DX_OFF, PART_VA, N, K, S);
    const red = sass.buildMatvecStrided(PART_VA, V + ONES_OFF, SCRATCH_VA + Y_OFF, S, 4, N * 4);
    const Job = struct { code: []const sass.Instr, grid: u32, grid_y: u32 = 1, regs: u32 = 32 };
    const jobs = [_]Job{ .{ .code = &copy, .grid = 512 }, .{ .code = part, .grid = N / 32, .grid_y = S, .regs = 56 }, .{ .code = &red, .grid = N / 32 } };
    var times: [3]u32 = .{ 0, 0, 0 };
    for (jobs, 0..) |j, ji| {
        const code_off = CODE_OFF + ji * 0x800;
        for (j.code, 0..) |ins, i| for (ins.toDwords(), 0..) |dw, q| std.mem.writeInt(u32, sb[code_off + i * 16 + q * 4 ..][0..4], dw, .little);
        gx.runs += 1;
        const val: u32 = 0x96c00000 + gx.runs;
        var qmd = gpfifo.buildComputeQmd(SCRATCH_VA + code_off, SCRATCH_VA + SEM_OFF, val, j.grid, 32, false);
        gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75);
        gpfifo.setQmdBitfield(&qmd, 1015, 992, 0);
        gpfifo.setQmdBitfield(&qmd, 366, 366, 1);
        gpfifo.setQmdBitfield(&qmd, 369, 368, 1);
        gpfifo.setQmdBitfield(&qmd, 431, 416, j.grid_y);
        gpfifo.setQmdBitfield(&qmd, 991, 984, j.regs);
        gpfifo.setQmdBitfield(&qmd, 656, 648, j.regs);
        const qoff = QMD_OFF + ji * 0x100;
        for (qmd, 0..) |dw, i| std.mem.writeInt(u32, sb[qoff + i * 4 ..][0..4], dw, .little);
        times[ji] = launchQmd(dev, SCRATCH_VA + qoff, sem, val) orelse return w.print("{{\"status\":\"TIMEOUT\",\"job\":{d}}}", .{ji});
    }
    var exact: u32 = 0;
    for (0..N) |r| {
        var total: f32 = 0;
        for (0..S) |slc| {
            var acc: f32 = 0;
            for (0..(K / S) / 32) |bi| {
                const b = slc * (K / S) / 32 + bi;
                var ia: i32 = 0;
                var ib: i32 = 0;
                for (0..16) |q| {
                    ia += @as(i32, @as(i8, @bitCast(sb[W_OFF + r * K + b * 32 + q]))) * @as(i32, @as(i8, @bitCast(sb[QX_OFF + b * 32 + q])));
                    ib += @as(i32, @as(i8, @bitCast(sb[W_OFF + r * K + b * 32 + 16 + q]))) * @as(i32, @as(i8, @bitCast(sb[QX_OFF + b * 32 + 16 + q])));
                }
                const dx: f32 = @bitCast(rd32(sb, DX_OFF + b * 4));
                const sa: f32 = @bitCast(rd32(sb, S_OFF + (r * (K / 16) + 2 * b) * 4));
                const sbb: f32 = @bitCast(rd32(sb, S_OFF + (r * (K / 16) + 2 * b + 1) * 4));
                acc = @mulAdd(f32, @floatFromInt(ia), sa * dx, acc);
                acc = @mulAdd(f32, @floatFromInt(ib), sbb * dx, acc);
            }
            total = @mulAdd(f32, acc, 1.0, total);
        }
        if (rd32(sb, Y_OFF + r * 4) == @as(u32, @bitCast(total))) exact += 1;
    }
    llm.matvec(&q6_y_cpu, t, &q6_x);
    var max_err: f32 = 0;
    var max_ref: f32 = 0;
    var se: f64 = 0;
    var sr: f64 = 0;
    for (0..N) |r| {
        const g: f32 = @bitCast(rd32(sb, Y_OFF + r * 4));
        const e = @abs(g - q6_y_cpu[r]);
        max_err = @max(max_err, e);
        max_ref = @max(max_ref, @abs(q6_y_cpu[r]));
        se += @as(f64, e) * e;
        sr += @as(f64, q6_y_cpu[r]) * q6_y_cpu[r];
    }
    const rel = if (sr > 0) @sqrt(se / sr) else 0;
    try w.print("{{\"tensor\":\"blk.0.ffn_down\",\"typ\":\"q6_k\",\"gpu_us\":[{d},{d}],\"copy_us\":{d},\"rows_bit_exact\":{d},\"y0_gpu\":{d},\"y0_cpu_kyaotik\":{d},\"max_abs_err\":{d},\"max_abs_ref\":{d},\"rel_rms_err\":{d},\"status\":\"{s}\"}}", .{ times[1], times[2], times[0], exact, @as(f32, @bitCast(rd32(sb, Y_OFF))), q6_y_cpu[0], max_err, max_ref, rel, if (exact == N and rel < 0.02) "PASS" else "FAIL" });
}

/// POST /api/nv/q4knative: blk.0.shortconv_out (Q4_K) read in native GGUF block format from VRAM
/// (raw tensor bytes, no repack). Checks bit-exactness vs the same integer/float order on the CPU and the
/// error vs llm.matvec.
pub fn q4kNative(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gx.ready or gx.scratch.buf.len < SCRATCH_SIZE) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    const tier2 = @import("tier2.zig");
    const llm = @import("llm.zig");
    if (!tier2.ready or tier2.model.layers.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"Tier-2 model not loaded\"}");
    const t = tier2.model.layers[0].shortconv_out orelse return w.writeAll("{\"status\":\"error\",\"message\":\"no shortconv_out\"}");
    if (t.typ != .q4_k or t.ne0 != 2048 or t.ne1 != 2048) return w.writeAll("{\"status\":\"error\",\"message\":\"unexpected tensor\"}");
    const N: u32 = 2048;
    const K: u32 = 2048;
    const S: u32 = 8; // one 256-block per thread
    const RB: usize = K / 256 * 144;
    const sb = gx.scratch.buf;
    const W_OFF: usize = 0; // raw tensor, N * RB = 2.25 MiB
    const QX_OFF: usize = 0x300000;
    const DX_OFF: usize = 0x300800;
    const NXS_OFF: usize = 0x300c00;
    const ONES_OFF: usize = 0x301000;
    const Y_OFF: usize = 0x1004000 + 0xe000;
    const SEM_OFF: usize = 0x101c400;
    const V = VWIN_VA + 0x2200000;
    const PART_VA = VWIN_VA + 0x2000000;
    @memcpy(sb[W_OFF..][0 .. N * RB], t.data[0 .. N * RB]);
    for (0..K) |k| q4_x[k] = @as(f32, @floatFromInt(@as(i32, @intCast((k * 37) % 101)) - 50)) / 25.0;
    for (0..K / 256) |b| {
        var amax: f32 = 0;
        for (0..256) |q| amax = @max(amax, @abs(q4_x[b * 256 + q]));
        const dx: f32 = if (amax > 0) amax / 127.0 else 1.0;
        std.mem.writeInt(u32, sb[DX_OFF + b * 4 ..][0..4], @bitCast(dx), .little);
        for (0..8) |j| {
            var sum: i32 = 0;
            for (0..32) |q| {
                const v: i32 = @intFromFloat(@round(q4_x[b * 256 + j * 32 + q] / dx));
                sb[QX_OFF + b * 256 + j * 32 + q] = @bitCast(@as(i8, @intCast(v)));
                sum += v;
            }
            std.mem.writeInt(i32, sb[NXS_OFF + (b * 8 + j) * 4 ..][0..4], -sum, .little);
        }
    }
    for (0..32) |i| std.mem.writeInt(u32, sb[ONES_OFF + i * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    @memset(sb[Y_OFF..][0 .. N * 4], 0xff);
    const sem: *align(1) volatile u32 = @ptrCast(sb[SEM_OFF..].ptr);
    const copy = sass.buildCopyKernel(SCRATCH_VA, V, 49);
    var kbuf: [512]sass.Instr = undefined;
    const part = sass.buildMatvecQ4KNative(&kbuf, V + W_OFF, V + QX_OFF, V + DX_OFF, V + NXS_OFF, PART_VA, N, K, S);
    const red = sass.buildMatvecStrided(PART_VA, V + ONES_OFF, SCRATCH_VA + Y_OFF, S, 4, N * 4);
    const Job = struct { code: []const sass.Instr, code_off: usize, grid: u32, grid_y: u32 = 1, regs: u32 = 32 };
    const jobs = [_]Job{ .{ .code = &copy, .code_off = 0x1012000, .grid = 512 }, .{ .code = part, .code_off = 0x1012400, .grid = N / 32, .grid_y = S, .regs = 72 }, .{ .code = &red, .code_off = 0x1014000, .grid = N / 32 } };
    var times: [3]u32 = .{ 0, 0, 0 };
    for (jobs, 0..) |j, ji| {
        for (j.code, 0..) |ins, i| for (ins.toDwords(), 0..) |dw, q| std.mem.writeInt(u32, sb[j.code_off + i * 16 + q * 4 ..][0..4], dw, .little);
        gx.runs += 1;
        const val: u32 = 0x9a5e0000 + gx.runs;
        var qmd = gpfifo.buildComputeQmd(SCRATCH_VA + j.code_off, SCRATCH_VA + SEM_OFF, val, j.grid, 32, false);
        gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75);
        gpfifo.setQmdBitfield(&qmd, 1015, 992, 0);
        gpfifo.setQmdBitfield(&qmd, 366, 366, 1);
        gpfifo.setQmdBitfield(&qmd, 369, 368, 1);
        gpfifo.setQmdBitfield(&qmd, 431, 416, j.grid_y);
        gpfifo.setQmdBitfield(&qmd, 991, 984, j.regs);
        gpfifo.setQmdBitfield(&qmd, 656, 648, j.regs);
        const qoff: usize = 0x1018800 + ji * 0x100;
        for (qmd, 0..) |dw, i| std.mem.writeInt(u32, sb[qoff + i * 4 ..][0..4], dw, .little);
        times[ji] = launchQmd(dev, SCRATCH_VA + qoff, sem, val) orelse return w.print("{{\"status\":\"TIMEOUT\",\"job\":{d},\"code_instrs\":{d}}}", .{ ji, part.len });
    }
    var exact: u32 = 0;
    for (0..N) |r| {
        var total: f32 = 0;
        for (0..S) |slc| {
            var acc: f32 = 0;
            const b = slc; // one block per slice
            const blk = sb[W_OFF + r * RB + b * 144 ..][0..144];
            const d: f32 = @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, blk[0..2], .little))));
            const dmin: f32 = @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, blk[2..4], .little))));
            var A: i32 = 0;
            var B: i32 = 0;
            for (0..4) |cc| {
                var il: i32 = 0;
                var ih: i32 = 0;
                for (0..32) |q| {
                    const byte = blk[16 + cc * 32 + q];
                    il += @as(i32, byte & 0xf) * @as(i32, @as(i8, @bitCast(sb[QX_OFF + b * 256 + cc * 64 + q])));
                    ih += @as(i32, byte >> 4) * @as(i32, @as(i8, @bitCast(sb[QX_OFF + b * 256 + cc * 64 + 32 + q])));
                }
                const s0 = llm.scaleMinK4(2 * cc, blk[4..16]);
                const s1 = llm.scaleMinK4(2 * cc + 1, blk[4..16]);
                A += @as(i32, s0.sc) * il + @as(i32, s1.sc) * ih;
                B += @as(i32, s0.m) * std.mem.readInt(i32, sb[NXS_OFF + (b * 8 + 2 * cc) * 4 ..][0..4], .little) + @as(i32, s1.m) * std.mem.readInt(i32, sb[NXS_OFF + (b * 8 + 2 * cc + 1) * 4 ..][0..4], .little);
            }
            const dx: f32 = @bitCast(rd32(sb, DX_OFF + b * 4));
            acc = @mulAdd(f32, @floatFromInt(A), d * dx, acc);
            acc = @mulAdd(f32, @floatFromInt(B), dmin * dx, acc);
            total = @mulAdd(f32, acc, 1.0, total);
        }
        if (rd32(sb, Y_OFF + r * 4) == @as(u32, @bitCast(total))) exact += 1;
    }
    llm.matvec(&q4_y_cpu, t, &q4_x);
    var max_err: f32 = 0;
    var se: f64 = 0;
    var sr: f64 = 0;
    for (0..N) |r| {
        const g: f32 = @bitCast(rd32(sb, Y_OFF + r * 4));
        const e = @abs(g - q4_y_cpu[r]);
        max_err = @max(max_err, e);
        se += @as(f64, e) * e;
        sr += @as(f64, q4_y_cpu[r]) * q4_y_cpu[r];
    }
    const rel = if (sr > 0) @sqrt(se / sr) else 0;
    try w.print("{{\"tensor\":\"blk.0.shortconv.out_proj\",\"format\":\"q4_k native\",\"code_instrs\":{d},\"gpu_us\":[{d},{d}],\"bytes_kib\":{d},\"rows_bit_exact\":{d},\"y0_gpu\":{d},\"y0_cpu_kyaotik\":{d},\"max_abs_err\":{d},\"rel_rms_err\":{d},\"status\":\"{s}\"}}", .{ part.len, times[1], times[2], N * RB / 1024, exact, @as(f32, @bitCast(rd32(sb, Y_OFF))), q4_y_cpu[0], max_err, rel, if (exact == N and rel < 0.02) "PASS" else "FAIL" });
}

/// POST /api/nv/q6knative: blk.0.ffn_down (Q6_K) in native blocks (padded 210 -> 224 B) from VRAM.
pub fn q6kNative(dev: volta.VoltaDevice, body: []const u8, w: anytype) !void {
    const dbg: u8 = @intCast(@min(jsonU32(body, "\"dbg\":") orelse 0, 3));
    if (!gx.ready or gx.scratch.buf.len < SCRATCH_SIZE) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    const tier2 = @import("tier2.zig");
    const llm = @import("llm.zig");
    if (!tier2.ready or tier2.model.layers.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"Tier-2 model not loaded\"}");
    const t = tier2.model.layers[0].w_down;
    if (t.typ != .q6_k or t.ne0 != 7168 or t.ne1 != 2048) return w.writeAll("{\"status\":\"error\",\"message\":\"unexpected tensor\"}");
    const N: u32 = 2048;
    const K: u32 = 7168;
    const S: u32 = 14; // 28 super-blocks per row, 2 per thread
    const NBK = K / 256;
    const sb = gx.scratch.buf;
    const W_OFF: usize = 0; // N * 28 * 224 = 12.25 MiB
    const QX_OFF: usize = 0x1200000;
    const DX_OFF: usize = 0x1202000;
    const N32_OFF: usize = 0x1203000;
    const ONES_OFF: usize = 0x1204000;
    const Y_OFF: usize = 0x1100000; // clear of the code slots at 0x1012000..0x1018800
    const SEM_OFF: usize = 0x101c500;
    const V = VWIN_VA + 0x2200000;
    const PART_VA = VWIN_VA + 0x2000000;
    for (0..N) |r| {
        const row = t.row(r);
        for (0..NBK) |b| {
            const dst = sb[W_OFF + (r * NBK + b) * 224 ..][0..224];
            @memcpy(dst[0..210], row[b * 210 ..][0..210]);
            @memset(dst[210..224], 0);
        }
    }
    for (0..K) |k| q6_x[k] = @as(f32, @floatFromInt(@as(i32, @intCast((k * 53) % 97)) - 48)) / 30.0;
    for (0..NBK) |b| {
        var amax: f32 = 0;
        for (0..256) |q| amax = @max(amax, @abs(q6_x[b * 256 + q]));
        const dx: f32 = if (amax > 0) amax / 127.0 else 1.0;
        std.mem.writeInt(u32, sb[DX_OFF + b * 4 ..][0..4], @bitCast(dx), .little);
        for (0..16) |g| {
            var sum: i32 = 0;
            for (0..16) |q| {
                const v: i32 = @intFromFloat(@round(q6_x[b * 256 + g * 16 + q] / dx));
                sb[QX_OFF + b * 256 + g * 16 + q] = @bitCast(@as(i8, @intCast(v)));
                sum += v;
            }
            std.mem.writeInt(i32, sb[N32_OFF + (b * 16 + g) * 4 ..][0..4], -32 * sum, .little);
        }
    }
    for (0..32) |i| std.mem.writeInt(u32, sb[ONES_OFF + i * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    @memset(sb[Y_OFF..][0 .. N * 4], 0xff);
    const sem: *align(1) volatile u32 = @ptrCast(sb[SEM_OFF..].ptr);
    const copy = sass.buildCopyKernel(SCRATCH_VA, V, 289); // 512*32*289 words >= 0x1204080 bytes
    var kbuf: [1024]sass.Instr = undefined;
    const part = sass.buildMatvecQ6KNativeDbg(&kbuf, V + W_OFF, V + QX_OFF, V + DX_OFF, V + N32_OFF, PART_VA, N, K, S, dbg);
    const red = sass.buildMatvecStrided(PART_VA, V + ONES_OFF, SCRATCH_VA + Y_OFF, S, 4, N * 4);
    const Job = struct { code: []const sass.Instr, code_off: usize, grid: u32, grid_y: u32 = 1, regs: u32 = 32 };
    // code: copy 0x1012000, partials 0x1012400 (<= 0x3000), reduce 0x1015800; QMDs from 0x1018800.
    const jobs = [_]Job{ .{ .code = &copy, .code_off = 0x1012000, .grid = 512 }, .{ .code = part, .code_off = 0x1012400, .grid = N / 32, .grid_y = S, .regs = 112 }, .{ .code = &red, .code_off = 0x1015800, .grid = N / 32 } };
    if (part.len * 16 > 0x3400) return w.print("{{\"status\":\"error\",\"message\":\"kernel too long\",\"instrs\":{d}}}", .{part.len});
    var times: [3]u32 = .{ 0, 0, 0 };
    for (jobs, 0..) |j, ji| {
        for (j.code, 0..) |ins, i| for (ins.toDwords(), 0..) |dw, q| std.mem.writeInt(u32, sb[j.code_off + i * 16 + q * 4 ..][0..4], dw, .little);
        gx.runs += 1;
        const val: u32 = 0x96a00000 + gx.runs;
        var qmd = gpfifo.buildComputeQmd(SCRATCH_VA + j.code_off, SCRATCH_VA + SEM_OFF, val, j.grid, 32, false);
        gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75);
        gpfifo.setQmdBitfield(&qmd, 1015, 992, 0);
        gpfifo.setQmdBitfield(&qmd, 366, 366, 1);
        gpfifo.setQmdBitfield(&qmd, 369, 368, 1);
        gpfifo.setQmdBitfield(&qmd, 431, 416, j.grid_y);
        gpfifo.setQmdBitfield(&qmd, 991, 984, j.regs);
        gpfifo.setQmdBitfield(&qmd, 656, 648, j.regs);
        const qoff: usize = 0x1018800 + ji * 0x100;
        for (qmd, 0..) |dw, i| std.mem.writeInt(u32, sb[qoff + i * 4 ..][0..4], dw, .little);
        times[ji] = launchQmd(dev, SCRATCH_VA + qoff, sem, val) orelse return w.print("{{\"status\":\"TIMEOUT\",\"job\":{d},\"instrs\":{d}}}", .{ ji, part.len });
    }
    if (dbg != 0) {
        // Copy part[0][0..N] (slice 0) back to sysmem and compare with the CPU value of the first super-block.
        const back = sass.buildCopyKernel(PART_VA, SCRATCH_VA + 0x1110000, N / 32);
        for (back, 0..) |ins, i| for (ins.toDwords(), 0..) |dw, q| std.mem.writeInt(u32, sb[0x1016000 + i * 16 + q * 4 ..][0..4], dw, .little);
        gx.runs += 1;
        const val: u32 = 0x96a00000 + gx.runs;
        var qmd = gpfifo.buildComputeQmd(SCRATCH_VA + 0x1016000, SCRATCH_VA + SEM_OFF, val, 1, 32, false);
        gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75);
        gpfifo.setQmdBitfield(&qmd, 1015, 992, 0);
        gpfifo.setQmdBitfield(&qmd, 366, 366, 1);
        gpfifo.setQmdBitfield(&qmd, 369, 368, 1);
        for (qmd, 0..) |dw, i| std.mem.writeInt(u32, sb[0x1018b00 + i * 4 ..][0..4], dw, .little);
        _ = launchQmd(dev, SCRATCH_VA + 0x1018b00, sem, val) orelse return w.writeAll("{\"status\":\"TIMEOUT\",\"job\":\"copyback\"}");
        var ok: u32 = 0;
        var shown: u32 = 0;
        try w.print("{{\"dbg\":{d},\"samples\":[", .{dbg});
        for (0..N) |r| {
            const blk = sb[W_OFF + r * NBK * 224 ..][0..224];
            var A: i32 = 0;
            for (0..2) |nh| {
                const ql = blk[nh * 64 ..];
                const qh = blk[128 + nh * 32 ..];
                var gs: [8]i32 = .{0} ** 8;
                for (0..32) |l| {
                    const vals = [4]i32{ @as(i32, (ql[l] & 0xF) | (((qh[l] >> 0) & 3) << 4)), @as(i32, (ql[l + 32] & 0xF) | (((qh[l] >> 2) & 3) << 4)), @as(i32, (ql[l] >> 4) | (((qh[l] >> 4) & 3) << 4)), @as(i32, (ql[l + 32] >> 4) | (((qh[l] >> 6) & 3) << 4)) };
                    for (vals, 0..) |v, qq| gs[2 * qq + l / 16] += v * @as(i32, @as(i8, @bitCast(sb[QX_OFF + nh * 128 + qq * 32 + l])));
                }
                for (0..8) |gl| A += @as(i32, @as(i8, @bitCast(blk[192 + nh * 8 + gl]))) * (gs[gl] + std.mem.readInt(i32, sb[N32_OFF + (nh * 8 + gl) * 4 ..][0..4], .little));
            }
            const d: f32 = @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, blk[208..210], .little))));
            const want: u32 = switch (dbg) {
                1 => @bitCast(A),
                2 => @bitCast(d * @as(f32, @bitCast(rd32(sb, DX_OFF)))),
                else => @bitCast(@as(f32, @floatFromInt(A))),
            };
            const got = rd32(sb, 0x1110000 + r * 4);
            if (got == want) ok += 1 else if (shown < 4) {
                try w.print("{s}[{d},\"0x{x:0>8}\",\"0x{x:0>8}\"]", .{ if (shown > 0) "," else "", r, got, want });
                shown += 1;
            }
        }
        return w.print("],\"match\":{d}}}", .{ok});
    }
    var exact: u32 = 0;
    for (0..N) |r| {
        var total: f32 = 0;
        for (0..S) |slc| {
            var acc: f32 = 0;
            for (0..NBK / S) |bi| {
                const b = slc * (NBK / S) + bi;
                const blk = sb[W_OFF + (r * NBK + b) * 224 ..][0..224];
                var A: i32 = 0;
                for (0..2) |nh| {
                    const ql = blk[nh * 64 ..];
                    const qh = blk[128 + nh * 32 ..];
                    var gs: [8]i32 = .{0} ** 8;
                    for (0..32) |l| {
                        const vals = [4]i32{
                            @as(i32, (ql[l] & 0xF) | (((qh[l] >> 0) & 3) << 4)),
                            @as(i32, (ql[l + 32] & 0xF) | (((qh[l] >> 2) & 3) << 4)),
                            @as(i32, (ql[l] >> 4) | (((qh[l] >> 4) & 3) << 4)),
                            @as(i32, (ql[l + 32] >> 4) | (((qh[l] >> 6) & 3) << 4)),
                        };
                        for (vals, 0..) |v, qq| {
                            const e = nh * 128 + qq * 32 + l;
                            gs[2 * qq + l / 16] += v * @as(i32, @as(i8, @bitCast(sb[QX_OFF + b * 256 + e])));
                        }
                    }
                    for (0..8) |gl| {
                        const g = nh * 8 + gl;
                        const sc: i32 = @as(i8, @bitCast(blk[192 + g]));
                        A += sc * (gs[gl] + std.mem.readInt(i32, sb[N32_OFF + (b * 16 + g) * 4 ..][0..4], .little));
                    }
                }
                const d: f32 = @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, blk[208..210], .little))));
                const dx: f32 = @bitCast(rd32(sb, DX_OFF + b * 4));
                acc = @mulAdd(f32, @floatFromInt(A), d * dx, acc);
            }
            total = @mulAdd(f32, acc, 1.0, total);
        }
        if (rd32(sb, Y_OFF + r * 4) == @as(u32, @bitCast(total))) exact += 1;
    }
    llm.matvec(&q6_y_cpu, t, &q6_x);
    var max_err: f32 = 0;
    var se: f64 = 0;
    var sr: f64 = 0;
    for (0..N) |r| {
        const g: f32 = @bitCast(rd32(sb, Y_OFF + r * 4));
        const e = @abs(g - q6_y_cpu[r]);
        max_err = @max(max_err, e);
        se += @as(f64, e) * e;
        sr += @as(f64, q6_y_cpu[r]) * q6_y_cpu[r];
    }
    const rel = if (sr > 0) @sqrt(se / sr) else 0;
    try w.print("{{\"tensor\":\"blk.0.ffn_down\",\"format\":\"q6_k native (224 B blocks)\",\"instrs\":{d},\"gpu_us\":[{d},{d}],\"bytes_kib\":{d},\"rows_bit_exact\":{d},\"y0_gpu\":{d},\"y0_cpu_kyaotik\":{d},\"max_abs_err\":{d},\"rel_rms_err\":{d},\"status\":\"{s}\"}}", .{ part.len, times[1], times[2], N * NBK * 224 / 1024, exact, @as(f32, @bitCast(rd32(sb, Y_OFF))), q6_y_cpu[0], max_err, rel, if (exact == N and rel < 0.02) "PASS" else "FAIL" });
}

// ---- hybrid decode: model weights resident in VRAM, llm.matvec dispatches to the GPU ----
const UpEntry = struct { cpu: usize, len: usize, va: u64, typ: llm_mod.GgmlType };
const llm_mod = @import("llm.zig");
var up_tab: [512]UpEntry = undefined;
var up_n: usize = 0;
var up_next: u64 = VWIN_VA + 0x4000000; // above the 64 MiB test area
var gpu_busy = std.atomic.Value(bool).init(false);
pub var gpu_calls: u64 = 0;
var fail_n: u32 = 0;
var fail_k: u32 = 0;
var fail_typ: u32 = 0;
pub var gpu_us_total: u64 = 0;

fn upFind(p: usize) ?UpEntry {
    for (up_tab[0..up_n]) |e| if (p >= e.cpu and p < e.cpu + e.len) return e;
    return null;
}

/// Launch a list of (code, grid, grid_y, regs) jobs from the gsys area; returns total us or null on timeout.
fn gsysRun(dev: volta.VoltaDevice, jobs: []const GJob) ?u32 {
    const gs = gx.gsys.buf;
    const sem: *align(1) volatile u32 = @ptrCast(gs[0x7ff000..].ptr);
    var total: u32 = 0;
    var code_off: usize = 0;
    for (jobs, 0..) |j, ji| {
        for (j.code, 0..) |ins, i| for (ins.toDwords(), 0..) |dw, q| std.mem.writeInt(u32, gs[code_off + i * 16 + q * 4 ..][0..4], dw, .little);
        gx.runs += 1;
        const val: u32 = 0x60000000 + gx.runs;
        var qmd = gpfifo.buildComputeQmd(GSYS_VA + code_off, GSYS_VA + 0x7ff000, val, j.grid, 32, false);
        gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75);
        gpfifo.setQmdBitfield(&qmd, 1015, 992, 0);
        gpfifo.setQmdBitfield(&qmd, 366, 366, 1);
        gpfifo.setQmdBitfield(&qmd, 369, 368, 1);
        gpfifo.setQmdBitfield(&qmd, 431, 416, j.grid_y);
        gpfifo.setQmdBitfield(&qmd, 991, 984, j.regs);
        gpfifo.setQmdBitfield(&qmd, 656, 648, j.regs);
        const qoff: usize = 0x7f0000 + ji * 0x100;
        for (qmd, 0..) |dw, i| std.mem.writeInt(u32, gs[qoff + i * 4 ..][0..4], dw, .little);
        total += launchQmd(dev, GSYS_VA + qoff, sem, val) orelse return null;
        code_off += (j.code.len * 16 + 0xff) & ~@as(usize, 0xff);
    }
    return total;
}
const GJob = struct { code: []const sass.Instr, grid: u32, grid_y: u32 = 1, regs: u32 = 32 };

/// POST /api/nv/upload: copy every Q4_K / Q6_K weight of the loaded Tier-2 model into VRAM (Q6_K blocks padded
/// 210 -> 224 B) and record CPU range -> GPU VA. Staging goes through the 32 MiB sysmem scratch and the copy kernel.
var up_us: u64 = 0;
/// Copy one Q4_K/Q6_K tensor into VRAM (Q6_K blocks padded 210 -> 224 B) and record CPU range -> GPU VA.
fn upTensor(dev: volta.VoltaDevice, t: llm_mod.Tensor) ?u64 {
    if (up_n == up_tab.len or (t.typ != .q4_k and t.typ != .q6_k)) return null;
    const vend = VWIN_VA + gx.vwin_size;
    const sb = gx.scratch.buf;
    const dst_len: u64 = if (t.typ == .q6_k) t.data.len / 210 * 224 else t.data.len;
    const va = up_next;
    if (va + dst_len > vend) return null;
    var done: u64 = 0;
    while (done < dst_len) {
        // Q6_K chunks hold whole 224-byte blocks, or every later chunk starts mid-block
        const chunk: u64 = @min(dst_len - done, @as(u64, if (t.typ == .q6_k) 0x1000000 / 224 * 224 else 0x1000000));
        if (t.typ == .q6_k) {
            const b0 = done / 224;
            const nb = (chunk + 223) / 224;
            for (0..nb) |bi| {
                const d = sb[bi * 224 ..][0..224];
                @memcpy(d[0..210], t.data[(b0 + bi) * 210 ..][0..210]);
                @memset(d[210..224], 0);
            }
        } else @memcpy(sb[0..chunk], t.data[done..][0..chunk]);
        const words: u32 = @intCast((chunk + 3) / 4);
        const threads = (words + 63) / 64;
        const copy = sass.buildCopyKernel(SCRATCH_VA, va + done, 64);
        // the kernel copies grid*32*64 words; round the grid up (overshoot stays inside scratch/VRAM slack)
        up_us += gsysRun(dev, &.{.{ .code = &copy, .grid = (threads + 31) / 32 }}) orelse return null;
        done += chunk;
    }
    up_tab[up_n] = .{ .cpu = @intFromPtr(t.data.ptr), .len = t.data.len, .va = va, .typ = t.typ };
    up_n += 1;
    up_next = ((va + dst_len + 0xffff) & ~@as(u64, 0xffff)) + 0x10000; // 64 KiB gap keeps copy overshoot clear
    return va;
}

pub fn uploadModel(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gx.ready or gx.gsys.buf.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    const tier2 = @import("tier2.zig");
    if (!tier2.ready) return w.writeAll("{\"status\":\"error\",\"message\":\"Tier-2 model not loaded\"}");
    if (up_n != 0) return w.print("{{\"status\":\"ok\",\"message\":\"already uploaded\",\"tensors\":{d}}}", .{up_n});
    const vend = VWIN_VA + gx.vwin_size;
    var bytes: u64 = 0;
    up_us = 0;
    for (tier2.model.layers) |l| {
        const cands = [_]?llm_mod.Tensor{ l.wq, l.wk, l.wv, l.wo, l.w_gate, l.w_up, l.w_down, l.shortconv_in, l.shortconv_out, l.ffn_gate_exps, l.ffn_up_exps, l.ffn_down_exps };
        for (cands) |ot| {
            const t = ot orelse continue;
            if (t.typ != .q4_k and t.typ != .q6_k) continue;
            if (t.data.len == 0 or upFind(@intFromPtr(t.data.ptr)) != null) continue;
            const dst_len: u64 = if (t.typ == .q6_k) t.data.len / 210 * 224 else t.data.len;
            _ = upTensor(dev, t) orelse return w.print("{{\"status\":\"error\",\"message\":\"upload failed (table/VRAM full or timeout)\",\"tensors\":{d},\"mib\":{d}}}", .{ up_n, bytes >> 20 });
            bytes += dst_len;
        }
    }
    try w.print("{{\"tensors\":{d},\"vram_mib\":{d},\"copy_ms\":{d},\"vram_free_mib\":{d},\"status\":\"ok\"}}", .{ up_n, bytes >> 20, up_us / 1000, (vend - up_next) >> 20 });
}

var hq: [7168]i8 = undefined;

/// llm.matvec hook: if `w` lies in an uploaded tensor, run it on the GPU (native Q4_K / Q6_K kernel + reduce).
fn gpuMatvec(out: []f32, w: llm_mod.Tensor, x: []const f32) bool {
    if (!gx.ready or up_n == 0) return false;
    const e = upFind(@intFromPtr(w.data.ptr)) orelse return false;
    const n: u32 = @intCast(w.ne1);
    const k: u32 = @intCast(w.ne0);
    if (n % 32 != 0 or k % 256 != 0 or k > hq.len or n * 4 > 0x80000) return false;
    if (gpu_busy.swap(true, .acquire)) return false;
    defer gpu_busy.store(false, .release);
    const dev = volta.VoltaDevice.probeAny();
    const gs = gx.gsys.buf;
    // gsys layout: code 0..0x40000, qx 0x400000, dx 0x402000, sums 0x403000, ones 0x404000, part VRAM, y 0x500000
    const QX: usize = 0x400000;
    const DX: usize = 0x402000;
    const SM: usize = 0x403000;
    const ONES: usize = 0x404000;
    const Y: usize = 0x500000;
    const nb = k / 256;
    for (0..nb) |b| {
        var amax: f32 = 0;
        for (x[b * 256 ..][0..256]) |v| amax = @max(amax, @abs(v));
        const dx: f32 = if (amax > 0) amax / 127.0 else 1.0;
        std.mem.writeInt(u32, gs[DX + b * 4 ..][0..4], @bitCast(dx), .little);
        for (0..256) |q| {
            const v: i32 = @intFromFloat(@round(x[b * 256 + q] / dx));
            hq[b * 256 + q] = @intCast(@max(-127, @min(127, v)));
        }
    }
    @memcpy(gs[QX..][0..k], @as([*]const u8, @ptrCast(&hq))[0..k]);
    if (e.typ == .q4_k) {
        for (0..k / 32) |j| {
            var sum: i32 = 0;
            for (hq[j * 32 ..][0..32]) |v| sum += v;
            std.mem.writeInt(i32, gs[SM + j * 4 ..][0..4], -sum, .little);
        }
    } else {
        for (0..k / 16) |j| {
            var sum: i32 = 0;
            for (hq[j * 16 ..][0..16]) |v| sum += v;
            std.mem.writeInt(i32, gs[SM + j * 4 ..][0..4], -32 * sum, .little);
        }
    }
    var S: u32 = nb;
    while (S > 16 and S % 2 == 0) S /= 2;
    for (0..S) |i| std.mem.writeInt(u32, gs[ONES + i * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    const off = @intFromPtr(w.data.ptr) - e.cpu;
    const wva = e.va + if (e.typ == .q6_k) off / 210 * 224 else off;
    const PART = VWIN_VA + 0x2000000;
    var kbuf: [1024]sass.Instr = undefined;
    const part = if (e.typ == .q4_k)
        sass.buildMatvecQ4KNative(&kbuf, wva, GSYS_VA + QX, GSYS_VA + DX, GSYS_VA + SM, PART, n, k, S)
    else
        sass.buildMatvecQ6KNative(&kbuf, wva, GSYS_VA + QX, GSYS_VA + DX, GSYS_VA + SM, PART, n, k, S);
    const red = sass.buildMatvecStrided(PART, GSYS_VA + ONES, GSYS_VA + Y, S, 4, n * 4);
    const us = gsysRun(dev, &.{ .{ .code = part, .grid = n / 32, .grid_y = S, .regs = if (e.typ == .q4_k) 72 else 112 }, .{ .code = &red, .grid = n / 32 } }) orelse {
        // A GPU fault kills the channel; every later launch would time out. Switch the route off and remember why.
        llm_mod.gpu_matvec = null;
        fail_n = n;
        fail_k = k;
        fail_typ = @intFromEnum(e.typ);
        return false;
    };
    for (out[0..n], 0..) |*o, i| o.* = @bitCast(rd32(gs, Y + i * 4));
    gpu_calls += 1;
    gpu_us_total += us;
    return true;
}

/// POST /api/nv/hybrid {"on":1|0}: route uploaded weights through the GPU in llm.matvec.
pub fn hybrid(body: []const u8, w: anytype) !void {
    const on = (jsonU32(body, "\"on\":") orelse 1) != 0;
    if (on and up_n == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/upload first\"}");
    llm_mod.gpu_matvec = if (on) &gpuMatvec else null;
    try w.print("{{\"hybrid\":{},\"gpu_calls\":{d},\"gpu_us_total\":{d},\"last_fail\":[{d},{d},{d}],\"status\":\"ok\"}}", .{ on, gpu_calls, gpu_us_total, fail_typ, fail_n, fail_k });
}

var st_x: [7168]f32 = undefined;
var st_cpu: [8192]f32 = undefined;
var st_gpu: [8192]f32 = undefined;

/// POST /api/nv/selftest: every uploaded tensor (first expert slice for 3-D tensors) once through gpuMatvec
/// and once through the CPU path; reports shape, GPU time and relative RMS error. Stops at the first failure.
pub fn selfTest(w: anytype) !void {
    if (up_n == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/upload first\"}");
    const tier2 = @import("tier2.zig");
    var shapes: [64][3]u32 = undefined;
    var ns: usize = 0;
    try w.writeAll("{\"shapes\":[");
    var first = true;
    for (tier2.model.layers) |l| {
        const cands = [_]?llm_mod.Tensor{ l.wq, l.wk, l.wv, l.wo, l.w_gate, l.w_up, l.w_down, l.shortconv_in, l.shortconv_out, l.ffn_gate_exps, l.ffn_up_exps, l.ffn_down_exps };
        for (cands, 0..) |ot, ci| {
            var t = ot orelse continue;
            if (t.typ != .q4_k and t.typ != .q6_k) continue;
            if (ci >= 9) { // 3-D expert tensor: rows per expert = data.len / (n_expert * rowBytes); use expert 0
                const ne = 32; // LFM2.5-8B-A1B
                t = llm_mod.subTensor(t, 0, t.ne1 / ne);
            }
            const key = [3]u32{ @intFromEnum(t.typ), @intCast(t.ne1), @intCast(t.ne0) };
            var dup = false;
            for (shapes[0..ns]) |sk| {
                if (sk[0] == key[0] and sk[1] == key[1] and sk[2] == key[2]) dup = true;
            }
            if (dup or ns == shapes.len) continue;
            shapes[ns] = key;
            ns += 1;
            const n = t.ne1;
            const k = t.ne0;
            if (k > st_x.len or n > st_cpu.len) continue;
            for (0..k) |i| st_x[i] = @as(f32, @floatFromInt(@as(i32, @intCast((i * 37) % 101)) - 50)) / 40.0;
            const saved = llm_mod.gpu_matvec;
            llm_mod.gpu_matvec = null;
            llm_mod.matvec(st_cpu[0..n], t, st_x[0..k]);
            llm_mod.gpu_matvec = saved;
            const c0 = gpu_calls;
            const us0 = gpu_us_total;
            const ok = gpuMatvec(st_gpu[0..n], t, st_x[0..k]);
            var se: f64 = 0;
            var sr: f64 = 0;
            if (ok) for (0..n) |i| {
                const e = st_gpu[i] - st_cpu[i];
                se += @as(f64, e) * e;
                sr += @as(f64, st_cpu[i]) * st_cpu[i];
            };
            const rel = if (sr > 0) @sqrt(se / sr) else 0;
            try w.print("{s}[\"{s}\",{d},{d},{},{d},{d}]", .{ if (first) "" else ",", @tagName(t.typ), n, k, ok, if (gpu_calls > c0) gpu_us_total - us0 else 0, rel });
            first = false;
            if (!ok) return w.print("],\"status\":\"FAIL\",\"last_fail\":[{d},{d},{d}]}}", .{ fail_typ, fail_n, fail_k });
        }
    }
    try w.writeAll("],\"status\":\"ok\"}");
}

// ---- GPU-only step 1: one token's matmuls as a single submission ----
// gsys token area: code 8..24 MiB, QMDs 24..26 MiB, pushbuffer 26..27 MiB, q8 activations 27..28 MiB, sem 31 MiB.
const TK_CODE: usize = 0x800000;
const TK_QMD: usize = 0x1800000;
const TK_PB: usize = 0x1a00000;
const TK_X: usize = 0x1b00000;
const TK_SEM: usize = 0x1f00000;

const TkB = struct {
    code_off: usize = TK_CODE,
    nq: usize = 0,
    pb: usize = 0, // dwords
    fn launch(b: *TkB, code: []const sass.Instr, grid: u32, grid_y: u32, regs: u32) bool {
        const gs = gx.gsys.buf;
        if (b.code_off + code.len * 16 > TK_QMD or TK_QMD + (b.nq + 1) * 256 > TK_PB or (b.pb + 8) * 4 > TK_X - TK_PB) return false;
        for (code, 0..) |ins, i| for (ins.toDwords(), 0..) |dw, q| std.mem.writeInt(u32, gs[b.code_off + i * 16 + q * 4 ..][0..4], dw, .little);
        var qmd = gpfifo.buildComputeQmd(GSYS_VA + b.code_off, GSYS_VA + TK_SEM + 0x100, 0, grid, 32, false);
        gpfifo.setQmdBitfield(&qmd, 138, 138, 0); // no per-launch semaphore
        gpfifo.setQmdBitfield(&qmd, 1023, 1016, 0x75);
        gpfifo.setQmdBitfield(&qmd, 1015, 992, 0);
        gpfifo.setQmdBitfield(&qmd, 366, 366, 1);
        gpfifo.setQmdBitfield(&qmd, 369, 368, 1);
        gpfifo.setQmdBitfield(&qmd, 431, 416, grid_y);
        gpfifo.setQmdBitfield(&qmd, 991, 984, regs);
        gpfifo.setQmdBitfield(&qmd, 656, 648, regs);
        const qoff = TK_QMD + b.nq * 256;
        for (qmd, 0..) |dw, i| std.mem.writeInt(u32, gs[qoff + i * 4 ..][0..4], dw, .little);
        const words = [_]u32{
            gpfifo.makePacket(1, 0x02b4 >> 2, 1), @truncate((GSYS_VA + qoff) >> 8),
            gpfifo.makePacket(1, 0x02bc >> 2, 1), 3,
            gpfifo.makePacket(1, 0x0110 >> 2, 1), 0, // WAIT_FOR_IDLE: the next launch depends on this one
        };
        for (words, 0..) |v, k| std.mem.writeInt(u32, gs[TK_PB + (b.pb + k) * 4 ..][0..4], v, .little);
        b.pb += words.len;
        b.code_off = (b.code_off + code.len * 16 + 0xff) & ~@as(usize, 0xff);
        b.nq += 1;
        return true;
    }
};

/// POST /api/nv/tokbench: build the matmuls of one LFM2.5 token (every layer's projections plus experts 0..3 of
/// each MoE layer, gate/up/down) from the uploaded weights with fixed q8 activations, submit them as one
/// pushbuffer (WFI between launches, no CPU in between) and time the whole chain.
pub fn tokBench(dev: volta.VoltaDevice, w: anytype) !void {
    if (up_n == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/upload first\"}");
    const tier2 = @import("tier2.zig");
    const gs = gx.gsys.buf;
    // Fixed activations for every input width k (<= 7168): qx, dx per 256, q4 sums per 32 / q6 sums per 16.
    const QX = TK_X;
    const DX = TK_X + 0x2000;
    const S4 = TK_X + 0x3000;
    const S6 = TK_X + 0x4000;
    const ONES = TK_X + 0x6000;
    for (0..7168) |i| gs[QX + i] = @bitCast(@as(i8, @intCast(@as(i32, @intCast((i * 37) % 101)) - 50)));
    for (0..28) |b| std.mem.writeInt(u32, gs[DX + b * 4 ..][0..4], @bitCast(@as(f32, 0.01)), .little);
    for (0..7168 / 32) |j| std.mem.writeInt(i32, gs[S4 + j * 4 ..][0..4], 0, .little);
    for (0..7168 / 16) |j| std.mem.writeInt(i32, gs[S6 + j * 4 ..][0..4], 0, .little);
    for (0..32) |i| std.mem.writeInt(u32, gs[ONES + i * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    const PART = VWIN_VA + 0x2000000;
    const YOUT = VWIN_VA + 0x2100000;
    var b = TkB{};
    var nmv: u32 = 0;
    var bytes: u64 = 0;
    var kbuf: [1024]sass.Instr = undefined;
    for (tier2.model.layers) |l| {
        var jobs: [16]llm_mod.Tensor = undefined;
        var nj: usize = 0;
        // Same rule as the forward pass: shortconv layers use in/out_proj; wq..wo there are unused placeholders.
        const dense = if (l.is_shortconv) [_]?llm_mod.Tensor{ l.shortconv_in, l.shortconv_out, null, null } else [_]?llm_mod.Tensor{ l.wq, l.wk, l.wv, l.wo };
        for (dense) |ot| if (ot) |t| {
            jobs[nj] = t;
            nj += 1;
        };
        if (l.ffn_gate_exps) |ge| {
            const rows = ge.ne1 / 32;
            for (0..4) |e| {
                jobs[nj] = llm_mod.subTensor(ge, e, rows);
                jobs[nj + 1] = llm_mod.subTensor(l.ffn_up_exps.?, e, rows);
                jobs[nj + 2] = llm_mod.subTensor(l.ffn_down_exps.?, e, l.ffn_down_exps.?.ne1 / 32);
                nj += 3;
            }
        } else {
            for ([_]llm_mod.Tensor{ l.w_gate, l.w_up, l.w_down }) |t| {
                jobs[nj] = t;
                nj += 1;
            }
        }
        for (jobs[0..nj]) |t| {
            if (t.typ != .q4_k and t.typ != .q6_k) continue;
            const e = upFind(@intFromPtr(t.data.ptr)) orelse continue;
            const n: u32 = @intCast(t.ne1);
            const k: u32 = @intCast(t.ne0);
            if (n % 32 != 0 or k % 256 != 0) continue;
            const off = @intFromPtr(t.data.ptr) - e.cpu;
            const wva = e.va + if (e.typ == .q6_k) off / 210 * 224 else off;
            var S: u32 = k / 256;
            while (S > 16 and S % 2 == 0) S /= 2;
            const part = if (t.typ == .q4_k)
                sass.buildMatvecQ4KNative(&kbuf, wva, GSYS_VA + QX, GSYS_VA + DX, GSYS_VA + S4, PART, n, k, S)
            else
                sass.buildMatvecQ6KNative(&kbuf, wva, GSYS_VA + QX, GSYS_VA + DX, GSYS_VA + S6, PART, n, k, S);
            const red = sass.buildMatvecStrided(PART, GSYS_VA + ONES, YOUT, S, 4, n * 4);
            if (!b.launch(part, n / 32, S, if (t.typ == .q4_k) 72 else 112) or !b.launch(&red, n / 32, 1, 32))
                return w.print("{{\"status\":\"error\",\"message\":\"token area full\",\"matvecs\":{d}}}", .{nmv});
            nmv += 1;
            bytes += if (t.typ == .q6_k) t.data.len / 210 * 224 else t.data.len;
        }
    }
    // Final semaphore release on the compute class after the last WFI.
    const sem_va = GSYS_VA + TK_SEM;
    gx.runs += 1;
    const val: u32 = 0x70000000 + gx.runs;
    const tail = [_]u32{ gpfifo.makePacket(1, 0x1b00 >> 2, 4), @truncate(sem_va >> 32), @truncate(sem_va), val, 0x10000000 };
    for (tail, 0..) |v, k| std.mem.writeInt(u32, gs[TK_PB + (b.pb + k) * 4 ..][0..4], v, .little);
    b.pb += tail.len;
    // One GPFIFO entry for the whole token (length field is 21 bits of dwords).
    const ch = gx.ch;
    const slot: usize = gx.gp_put % 512;
    const pbva = GSYS_VA + TK_PB;
    std.mem.writeInt(u32, ch.buf[2 * PAGE + slot * 8 ..][0..4], @truncate(pbva), .little);
    std.mem.writeInt(u32, ch.buf[2 * PAGE + slot * 8 + 4 ..][0..4], @as(u32, @truncate(pbva >> 32)) | (@as(u32, @intCast(b.pb)) << 10), .little);
    gx.gp_put = (gx.gp_put + 1) % 512;
    const sem: *align(1) volatile u32 = @ptrCast(gs[TK_SEM..].ptr);
    sem.* = 0;
    asm volatile ("mfence" ::: .{ .memory = true });
    const t0 = cpuidRdtsc();
    const userd: *align(1) volatile u32 = @ptrCast(ch.buf[PAGE + 0x8c ..].ptr);
    userd.* = gx.gp_put;
    asm volatile ("mfence" ::: .{ .memory = true });
    dev.wr(0x810090, gx.token);
    var t: u32 = 0;
    while (t < 5_000_000 and sem.* != val) : (t += 1) volta.stallMicroseconds(1);
    const t1 = cpuidRdtsc();
    if (sem.* != val) return w.print("{{\"status\":\"TIMEOUT\",\"matvecs\":{d},\"launches\":{d}}}", .{ nmv, b.nq });
    try w.print("{{\"matvecs\":{d},\"launches\":{d},\"pb_dwords\":{d},\"weight_mib\":{d},\"gpu_us\":{d},\"tsc_cycles\":{d},\"implied_tok_s_matmul_only\":{d},\"status\":\"ok\"}}", .{ nmv, b.nq, b.pb, bytes >> 20, t, t1 - t0, if (t > 0) 1_000_000 / t else 0 });
}

fn cpuidRdtsc() u64 {
    var lo: u32 = undefined;
    var hi: u32 = undefined;
    asm volatile ("rdtsc"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
    );
    return (@as(u64, hi) << 32) | lo;
}

var qt_ref: @import("llm.zig").Q8ActBuf = .{};
/// POST /api/nv/quanttest: GPU q8_K activation quantization (sass.buildQuantQ8K) vs llm.Q8ActBuf.quantize on 8192 values.
pub fn quantTest(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gx.ready or gx.gsys.buf.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    const K: usize = 8192;
    const X: usize = 0x1c00000;
    const QQ: usize = 0x1c10000;
    const QD: usize = 0x1c14000;
    const QS: usize = 0x1c15000;
    const Q6: usize = 0x1c16000;
    const gs = gx.gsys.buf;
    const x: []f32 = @as([*]f32, @ptrCast(@alignCast(gs[X..].ptr)))[0..K];
    for (0..K) |k| {
        const b = k / 256;
        const scale: f32 = if (b == 3) 0 else @as(f32, @floatFromInt(b % 7 + 1)) * 0.37;
        x[k] = scale * (@as(f32, @floatFromInt(@as(i32, @intCast((k * 7919) % 1009)) - 504)) / 97.0);
    }
    @memset(gs[QQ..Q6 + K / 16 * 4], 0xaa);
    const code = sass.buildQuantQ8K(GSYS_VA + X, GSYS_VA + QQ, GSYS_VA + QD, GSYS_VA + QS, GSYS_VA + Q6);
    const us = gsysRun(dev, &.{.{ .code = &code, .grid = K / 256, .regs = 48 }}) orelse return w.writeAll("{\"status\":\"TIMEOUT\"}");
    const ref = qt_ref.quantize(x);
    var q_exact: u32 = 0;
    var q_off1: u32 = 0;
    var q_bad: u32 = 0;
    for (0..K) |k| {
        const d = @as(i32, @as(i8, @bitCast(gs[QQ + k]))) - ref.q[k];
        if (d == 0) q_exact += 1 else if (d == 1 or d == -1) q_off1 += 1 else q_bad += 1;
    }
    var dx_maxrel: f32 = 0;
    for (0..K / 256) |b| {
        const g: f32 = @bitCast(rd32(gs, QD + b * 4));
        const r = ref.d[b];
        dx_maxrel = @max(dx_maxrel, if (r == 0) @abs(g) else @abs(g - r) / r);
    }
    var sum_bad: u32 = 0; // sums must match the GPU's own qx exactly
    for (0..K / 16) |g| {
        var s: i32 = 0;
        for (0..16) |q| s += @as(i8, @bitCast(gs[QQ + g * 16 + q]));
        if (@as(i32, @bitCast(rd32(gs, Q6 + g * 4))) != -32 * s) sum_bad += 1;
        if (g % 2 == 1) {
            for (0..16) |q| s += @as(i8, @bitCast(gs[QQ + (g - 1) * 16 + q]));
            if (@as(i32, @bitCast(rd32(gs, QS + g / 2 * 4))) != -s) sum_bad += 1;
        }
    }
    const ok = q_bad == 0 and sum_bad == 0 and dx_maxrel < 1e-6;
    try w.print("{{\"status\":\"{s}\",\"us\":{d},\"q_exact\":{d},\"q_off1\":{d},\"q_bad\":{d},\"dx_maxrel\":{e},\"sum_bad\":{d},\"q0\":[{d},{d},{d},{d}],\"ref0\":[{d},{d},{d},{d}]", .{
        if (ok) "PASS" else "FAIL", us, q_exact, q_off1, q_bad, dx_maxrel, sum_bad,
        @as(i8, @bitCast(gs[QQ])), @as(i8, @bitCast(gs[QQ + 1])), @as(i8, @bitCast(gs[QQ + 2])), @as(i8, @bitCast(gs[QQ + 3])),
        ref.q[0], ref.q[1], ref.q[2], ref.q[3],
    });
    try w.writeAll(",\"dx\":[");
    for (0..K / 256) |b| try w.print("{s}[{e},{e}]", .{ if (b == 0) "" else ",", @as(f32, @bitCast(rd32(gs, QD + b * 4))), ref.d[b] });
    try w.writeAll("],\"n32\":[");
    for (0..16) |g| {
        var s: i32 = 0;
        for (0..16) |q| s += @as(i8, @bitCast(gs[QQ + g * 16 + q]));
        try w.print("{s}[{d},{d}]", .{ if (g == 0) "" else ",", @as(i32, @bitCast(rd32(gs, Q6 + g * 4))), -32 * s });
    }
    try w.writeAll("],\"bq\":[");
    for (0..K / 256) |b| {
        var e: u32 = 0;
        for (0..256) |q| e += @intFromBool(@as(i8, @bitCast(gs[QQ + b * 256 + q])) != ref.q[b * 256 + q]);
        try w.print("{s}{d}", .{ if (b == 0) "" else ",", e });
    }
    try w.writeAll("]}");
}

/// POST /api/nv/smallops: RMSNorm, SwiGLU, scaled residual add and 3-tap shortconv on the GPU vs CPU formulas (n = 2048).
pub fn smallOps(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gx.ready or gx.gsys.buf.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    const llm = @import("llm.zig");
    const N: usize = 2048;
    const B: usize = 0x1d00000;
    const gs = gx.gsys.buf;
    const F = struct {
        fn at(g: []u8, off: usize, n: usize) []f32 {
            return @as([*]f32, @ptrCast(@alignCast(g[off..].ptr)))[0..n];
        }
        fn val(k: usize, salt: usize, scale: f32) f32 {
            return scale * (@as(f32, @floatFromInt(@as(i32, @intCast((k * 7919 + salt * 104729) % 1009)) - 504)) / 504.0);
        }
    };
    const xa = F.at(gs, B, N);
    const wa = F.at(gs, B + 0x2000, N);
    const ya = F.at(gs, B + 0x4000, N);
    const ga = F.at(gs, B + 0x6000, N);
    const ua = F.at(gs, B + 0x8000, N);
    const ha = F.at(gs, B + 0xa000, N);
    const ra = F.at(gs, B + 0xc000, N);
    const da = F.at(gs, B + 0xe000, N);
    const sa = F.at(gs, B + 0x10000, 1);
    const bcx = F.at(gs, B + 0x12000, 3 * N);
    const cw = F.at(gs, B + 0x18000, 3 * N);
    const cst = F.at(gs, B + 0x1e000, 2 * N);
    const co = F.at(gs, B + 0x22000, N);
    var r_ref: [2048]f32 = undefined;
    var st_ref: [4096]f32 = undefined;
    for (0..N) |k| {
        xa[k] = F.val(k, 1, 3.0);
        wa[k] = F.val(k, 2, 1.5);
        ga[k] = F.val(k, 3, 20.0);
        ua[k] = F.val(k, 4, 2.0);
        ra[k] = F.val(k, 5, 4.0);
        da[k] = F.val(k, 6, 1.0);
        r_ref[k] = ra[k];
    }
    sa[0] = 0.37;
    for (0..3 * N) |k| {
        bcx[k] = F.val(k, 7, 2.0);
        cw[k] = F.val(k, 8, 0.5);
    }
    for (0..2 * N) |k| {
        cst[k] = F.val(k, 9, 1.0);
        st_ref[k] = cst[k];
    }
    @memset(ya, 0);
    @memset(ha, 0);
    @memset(co, 0);
    const eps: f32 = 1e-5;
    const V = GSYS_VA + B;
    var kb: [4][512]sass.Instr = undefined;
    const jobs = [_]GJob{
        .{ .code = sass.buildRmsNorm(&kb[0], V, V + 0x2000, V + 0x4000, N, eps), .grid = 1, .regs = 48 },
        .{ .code = sass.buildSwiglu(&kb[1], V + 0x6000, V + 0x8000, V + 0xa000), .grid = N / 32 },
        .{ .code = sass.buildAxpy(&kb[2], V + 0xc000, V + 0xe000, V + 0x10000), .grid = N / 32 },
        .{ .code = sass.buildShortConv3(&kb[3], V + 0x12000, V + 0x18000, V + 0x1e000, V + 0x22000, N), .grid = N / 32 },
    };
    var us: [4]u32 = undefined;
    for (jobs, 0..) |j, ji| us[ji] = gsysRun(dev, &.{j}) orelse return w.print("{{\"status\":\"TIMEOUT\",\"job\":{d}}}", .{ji});
    var err = [_]f32{0} ** 4; // max |gpu - cpu| / (|cpu| + 1e-3)
    const E = struct {
        fn upd(e: *f32, g: f32, c: f32) void {
            const d = if (std.math.isNan(g)) 1e9 else @abs(g - c) / (@abs(c) + 1e-3);
            e.* = @max(e.*, d);
        }
    };
    var ss: f32 = 0;
    for (xa) |v| ss += v * v;
    const inv = 1.0 / @sqrt(ss / @as(f32, @floatFromInt(N)) + eps);
    for (0..N) |k| {
        E.upd(&err[0], ya[k], wa[k] * xa[k] * inv);
        E.upd(&err[1], ha[k], llm.silu(ga[k]) * ua[k]);
        E.upd(&err[2], ra[k], r_ref[k] + 0.37 * da[k]);
        const h = bcx[k] * bcx[2 * N + k];
        const o = bcx[N + k] * (st_ref[2 * k] * cw[3 * k] + st_ref[2 * k + 1] * cw[3 * k + 1] + h * cw[3 * k + 2]);
        E.upd(&err[3], co[k], o);
        E.upd(&err[3], cst[2 * k], st_ref[2 * k + 1]);
        E.upd(&err[3], cst[2 * k + 1], h);
    }
    const tol = [_]f32{ 1e-5, 1e-5, 1e-6, 1e-5 };
    var ok = true;
    for (err, tol) |e, t| ok = ok and e < t;
    try w.print("{{\"status\":\"{s}\",\"rmsnorm\":{{\"err\":{e},\"us\":{d}}},\"swiglu\":{{\"err\":{e},\"us\":{d}}},\"axpy\":{{\"err\":{e},\"us\":{d}}},\"shortconv\":{{\"err\":{e},\"us\":{d}}},\"y0\":[{e},{e}],\"h0\":[{e},{e}]}}", .{
        if (ok) "PASS" else "FAIL", err[0], us[0], err[1], us[1], err[2], us[2], err[3], us[3], ya[0], wa[0] * xa[0] * inv, ha[0], llm.silu(ga[0]) * ua[0],
    });
}

/// POST /api/nv/attntest: per-head RMSNorm + NeoX RoPE (32 heads, pos 77) and decode attention
/// (32 q heads, 8 kv heads, hd 64, T = 1/33/77/256) on the GPU vs CPU formulas.
pub fn attnTest(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gx.ready or gx.gsys.buf.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    const llm = @import("llm.zig");
    const A: usize = 0x1d40000;
    const NH: usize = 32;
    const NKV: usize = 8;
    const KVD: usize = NKV * 64;
    const CTX: u32 = 256;
    const gs = gx.gsys.buf;
    const F = struct {
        fn at(g: []u8, off: usize, n: usize) []f32 {
            return @as([*]f32, @ptrCast(@alignCast(g[off..].ptr)))[0..n];
        }
        fn val(k: usize, salt: usize, scale: f32) f32 {
            return scale * (@as(f32, @floatFromInt(@as(i32, @intCast((k * 7919 + salt * 104729) % 1009)) - 504)) / 504.0);
        }
        fn upd(e: *f32, g: f32, c: f32) void {
            const d = if (std.math.isNan(g)) 1e9 else @abs(g - c) / (@abs(c) + 1e-3);
            e.* = @max(e.*, d);
        }
    };
    const V = GSYS_VA + A;
    // --- head norm + rope ---
    const src = F.at(gs, A + 0x130000, NH * 64);
    const nw = F.at(gs, A + 0x132000, 64);
    const tab = F.at(gs, A + 0x132400, 96);
    const dst = F.at(gs, A + 0x133000, NH * 64);
    const pos: usize = 77;
    const base: f32 = 1000000.0;
    for (src, 0..) |*v, k| v.* = F.val(k, 11, 3.0);
    for (nw, 0..) |*v, k| v.* = 1.0 + F.val(k, 12, 0.5);
    const ln_base = @log(base);
    for (0..32) |i| {
        const freq = @exp(-ln_base * @as(f32, @floatFromInt(2 * i)) / 64.0);
        const theta = @as(f32, @floatFromInt(pos)) * freq;
        tab[i] = @cos(theta);
        tab[32 + i] = @sin(theta);
        tab[64 + i] = -@sin(theta);
    }
    @memset(dst, 0);
    var kb: [1024]sass.Instr = undefined;
    const us_rope = gsysRun(dev, &.{.{ .code = sass.buildHeadNormRope(&kb, V + 0x130000, V + 0x132000, V + 0x132400, V + 0x133000, 1e-5), .grid = NH }}) orelse return w.writeAll("{\"status\":\"TIMEOUT\",\"job\":\"rope\"}");
    var ref: [NH * 64]f32 = undefined;
    for (0..NH) |h| {
        var ss: f32 = 0;
        for (0..64) |j| ss += src[h * 64 + j] * src[h * 64 + j];
        const inv = 1.0 / @sqrt(ss / 64.0 + 1e-5);
        for (0..64) |j| ref[h * 64 + j] = nw[j] * src[h * 64 + j] * inv;
    }
    llm.ropePairs(&ref, NH, 64, 32, pos, base, true);
    var e_rope: f32 = 0;
    for (0..NH * 64) |k| F.upd(&e_rope, dst[k], ref[k]);
    try w.print("{{\"rope\":{{\"err\":{e},\"us\":{d}}},\"attn\":[", .{ e_rope, us_rope });
    // --- attention ---
    const q = F.at(gs, A, NH * 64);
    const out = F.at(gs, A + 0x2000, NH * 64);
    const bias = F.at(gs, A + 0xc000, CTX);
    const kc = F.at(gs, A + 0x20000, CTX * KVD);
    const vc = F.at(gs, A + 0xa0000, CTX * KVD);
    for (q, 0..) |*v, k| v.* = F.val(k, 13, 2.0);
    for (kc, 0..) |*v, k| v.* = F.val(k, 14, 2.0);
    for (vc, 0..) |*v, k| v.* = F.val(k, 15, 1.0);
    var ok = e_rope < 1e-5;
    for ([_]u32{ 1, 33, 77, 256 }, 0..) |T, ti| {
        for (bias, 0..) |*b, t| b.* = if (t < T) 0 else -1e30;
        @memset(out, 0);
        const code = sass.buildAttnDecode(&kb, V, V + 0x20000, V + 0xa0000, V + 0x4000, V + 0xc000, V + 0x2000, NH, NKV, T, CTX);
        const us = gsysRun(dev, &.{.{ .code = code, .grid = NH, .regs = 168 }}) orelse return w.print("{{\"T\":{d},\"status\":\"TIMEOUT\"}}]}}", .{T});
        var err: f32 = 0;
        var att: [256]f32 = undefined;
        for (0..NH) |h| {
            const kvh = h / (NH / NKV);
            var m: f32 = -3e38;
            for (0..T) |t| {
                var s: f32 = 0;
                for (0..64) |j| s += q[h * 64 + j] * kc[t * KVD + kvh * 64 + j];
                att[t] = s / 8.0;
                m = @max(m, att[t]);
            }
            var sum: f32 = 0;
            for (att[0..T]) |*a| {
                a.* = @exp(a.* - m);
                sum += a.*;
            }
            for (0..64) |j| {
                var o: f32 = 0;
                for (0..T) |t| o += att[t] * vc[t * KVD + kvh * 64 + j];
                F.upd(&err, out[h * 64 + j], o / sum);
            }
        }
        ok = ok and err < 1e-4;
        try w.print("{s}{{\"T\":{d},\"err\":{e},\"us\":{d},\"o0\":{e}}}", .{ if (ti == 0) "" else ",", T, err, us, out[0] });
    }
    try w.print("],\"status\":\"{s}\"}}", .{if (ok) "PASS" else "FAIL"});
}

/// POST /api/nv/moetest: GPU MoE routing (sass.buildMoeRoute) vs a CPU copy of llm forwardFfn routing.
/// Cases: distinct logits, exact ties, negative bias, n_exp 20 with top_k 8 (padded lanes).
pub fn moeTest(dev: volta.VoltaDevice, w: anytype) !void {
    if (!gx.ready or gx.gsys.buf.len == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/init first\"}");
    const llm = @import("llm.zig");
    const M: usize = 0x1e80000;
    const gs = gx.gsys.buf;
    const lg = @as([*]f32, @ptrCast(@alignCast(gs[M..].ptr)))[0..32];
    const bs = @as([*]f32, @ptrCast(@alignCast(gs[M + 0x100 ..].ptr)))[0..32];
    const ids = @as([*]u32, @ptrCast(@alignCast(gs[M + 0x200 ..].ptr)))[0..8];
    const wt = @as([*]f32, @ptrCast(@alignCast(gs[M + 0x300 ..].ptr)))[0..8];
    const Case = struct { n_exp: usize, top_k: u32 };
    const cases = [_]Case{ .{ .n_exp = 32, .top_k = 4 }, .{ .n_exp = 32, .top_k = 4 }, .{ .n_exp = 32, .top_k = 4 }, .{ .n_exp = 20, .top_k = 8 } };
    var all_ok = true;
    try w.writeAll("{\"cases\":[");
    for (cases, 0..) |cs, ci| {
        for (0..32) |e| {
            const v: f32 = @as(f32, @floatFromInt(@as(i32, @intCast((e * 37 + ci * 11) % 61)) - 30)) / 7.0;
            lg[e] = switch (ci) {
                1 => @as(f32, @floatFromInt(e % 5)) * 0.5 - 1.0, // many exact ties
                else => v,
            };
            bs[e] = if (e >= cs.n_exp) -3.0e38 else if (ci == 2) -0.3 * @as(f32, @floatFromInt(e % 3)) else 0;
        }
        @memset(ids, 0xffffffff);
        @memset(wt, 0);
        var kb: [512]sass.Instr = undefined;
        const code = sass.buildMoeRoute(&kb, GSYS_VA + M, GSYS_VA + M + 0x100, GSYS_VA + M + 0x200, GSYS_VA + M + 0x300, cs.top_k);
        const us = gsysRun(dev, &.{.{ .code = code, .grid = 1, .regs = 64 }}) orelse return w.print("],\"status\":\"TIMEOUT\",\"case\":{d}}}", .{ci});
        // CPU reference: llm.zig forwardFfn routing
        var rw: [32]f32 = undefined;
        var sc: [32]f32 = undefined;
        for (0..cs.n_exp) |e| {
            rw[e] = llm.sigmoid(lg[e]);
            sc[e] = rw[e] + bs[e];
        }
        var chosen: [8]usize = undefined;
        var used = [_]bool{false} ** 32;
        var w_sum: f32 = 0;
        for (0..cs.top_k) |k| {
            var best_e: usize = 0;
            var best: f32 = -3.4e38;
            for (0..cs.n_exp) |e| {
                if (used[e]) continue;
                if (sc[e] > best) {
                    best = sc[e];
                    best_e = e;
                }
            }
            used[best_e] = true;
            chosen[k] = best_e;
            w_sum += rw[best_e];
        }
        const inv: f32 = 1.0 / (w_sum + 1e-6);
        var id_ok = true;
        var werr: f32 = 0;
        for (0..cs.top_k) |k| {
            if (ids[k] != chosen[k]) id_ok = false;
            const r = rw[chosen[k]] * inv;
            werr = @max(werr, if (std.math.isNan(wt[k])) 1e9 else @abs(wt[k] - r) / @abs(r));
        }
        const ok = id_ok and werr < 1e-5;
        all_ok = all_ok and ok;
        try w.print("{s}{{\"ok\":{},\"us\":{d},\"werr\":{e},\"gpu\":[", .{ if (ci == 0) "" else ",", ok, us, werr });
        for (0..cs.top_k) |k| try w.print("{s}{d}", .{ if (k == 0) "" else ",", ids[k] });
        try w.writeAll("],\"cpu\":[");
        for (0..cs.top_k) |k| try w.print("{s}{d}", .{ if (k == 0) "" else ",", chosen[k] });
        try w.writeAll("]}");
    }
    try w.print("],\"status\":\"{s}\"}}", .{if (all_ok) "PASS" else "FAIL"});
}

// ---- GPU-only step 5: one full LFM2 token per submission ----
// gsys activations (TK_A..+3 MiB, shared with the step-2..4 test areas), params + KV cache in VRAM.
const TK_A: usize = 0x1c00000;
const TA = struct {
    const X = 0x0; // residual (f32 2048)
    const XB = 0x2000; // normed / mixer out
    const QX = 0x4000; // q8 activations (k <= 7168)
    const DX = 0x6000;
    const NXS = 0x6100;
    const N32 = 0x6800;
    const ONES = 0x7000; // 16 x 1.0
    const ONE = 0x7100;
    const BCX = 0x8000;
    const Q = 0xe000;
    const KT = 0x10000;
    const AO = 0x11000;
    const HB = 0x14000;
    const HB2 = 0x1c000;
    const Y = 0x24000;
    const ROPE = 0x26000;
    const SEL = 0x26200;
    const WSEL = 0x26300;
    const RLOG = 0x26400;
    const RBIAS = 0x26800; // 24 x 32 f32
    const BIAS = 0x28000; // attention mask row, TK_CTX f32
    // attention scratch (32 x TK_CTX f32) lives in VRAM: tk_att
    const SCST = 0x40000; // shortconv state, 24 x 2 x 2048 f32 (indexed by layer)
    const QX2 = 0xa0000; // second q8 set: expert hidden (QX keeps the MoE input for all experts)
    const DX2 = 0xa2000;
    const NXS2 = 0xa2100;
    const N322 = 0xa2800;
    const LT = 0xa3000; // LoRA t = A x (32 f32, rows >= r are zero)
    const LY = 0xa4000; // LoRA B t (<= 7168 f32)
    const XF = 0x200000; // output-normed final hidden
    const LOGITS = 0x210000; // vocab f32 (128000 -> 0x29d000)
};
const TK_CTX: u32 = 4096; // KV cache 96 MiB in VRAM; attention cost grows linearly with position
const TkPar = struct { attn_norm: u64 = 0, ffn_norm: u64 = 0, qn: u64 = 0, kn: u64 = 0, conv: u64 = 0, router: u64 = 0 };
var tk_par: [32]TkPar = undefined;
var tk_onorm: u64 = 0;
var tk_kv: u64 = 0;
var tk_att: u64 = 0;
var tk_ready = false;

/// Copy bytes (or zeros) into fresh VRAM through the sysmem scratch and the copy kernel; returns the VA.
fn vramPut(dev: volta.VoltaDevice, src: ?[]const u8, len: usize) ?u64 {
    const vend = VWIN_VA + gx.vwin_size;
    const va = up_next;
    if (va + len > vend) return null;
    const sb = gx.scratch.buf;
    var done: usize = 0;
    while (done < len) {
        const chunk = @min(len - done, 0x1000000);
        if (src) |s| @memcpy(sb[0..chunk], s[done..][0..chunk]) else @memset(sb[0..chunk], 0);
        const words: u32 = @intCast((chunk + 3) / 4);
        const threads = (words + 63) / 64;
        const copy = sass.buildCopyKernel(SCRATCH_VA, va + done, 64);
        _ = gsysRun(dev, &.{.{ .code = &copy, .grid = (threads + 31) / 32 }}) orelse return null;
        done += chunk;
    }
    up_next = ((va + len + 0xffff) & ~@as(u64, 0xffff)) + 0x10000;
    return va;
}

fn f32Put(dev: volta.VoltaDevice, t: llm_mod.Tensor) ?u64 {
    if (t.typ != .f32) return null;
    return vramPut(dev, t.data, t.data.len);
}

/// Bytes per expert of a 3-D expert tensor in VRAM (32 experts; Q6_K blocks padded 210 -> 224).
fn expStride(t: llm_mod.Tensor) u64 {
    const per: u64 = t.data.len / 32;
    return if (t.typ == .q6_k) per / 210 * 224 else per;
}

/// Uploaded-weight VA of a Q4_K/Q6_K tensor (or slice).
fn wVa(t: llm_mod.Tensor) ?u64 {
    const e = upFind(@intFromPtr(t.data.ptr)) orelse return null;
    const off = @intFromPtr(t.data.ptr) - e.cpu;
    return e.va + if (e.typ == .q6_k) off / 210 * 224 else off;
}

const LoraPair = @import("lora.zig").LoraPair;
const LoraUp = struct { p: *const LoraPair, a: u64, b: u64, gen: u32 };
var lora_tab: [160]LoraUp = undefined;
var lora_n: usize = 0;
var tk_lora = false; // emit LoRA launches (Reese mode)
var tk_no_head = false; // emit layers only (Reese mode: the CPU applies the membrane before the head)

fn loraFind(p: *const LoraPair) ?LoraUp {
    for (lora_tab[0..lora_n]) |e| if (e.p == p and e.gen == @import("tier2.zig").adapter_gen) return e;
    return null;
}

/// Copy scratch[0..len] into fresh VRAM (len <= 16 MiB).
fn vramFromScratch(dev: volta.VoltaDevice, len: usize) ?u64 {
    const va = up_next;
    if (va + len > VWIN_VA + gx.vwin_size) return null;
    if (!scratchTo(dev, va, len)) return null;
    up_next = ((va + len + 0xffff) & ~@as(u64, 0xffff)) + 0x10000;
    return va;
}

/// Copy scratch[0..len] into VRAM at `va` (already allocated).
fn scratchTo(dev: volta.VoltaDevice, va: u64, len: usize) bool {
    const words: u32 = @intCast((len + 3) / 4);
    const copy = sass.buildCopyKernel(SCRATCH_VA, va, 64);
    _ = gsysRun(dev, &.{.{ .code = &copy, .grid = ((words + 63) / 64 + 31) / 32 }}) orelse return false;
    return true;
}

/// Upload one LoRA pair padded to rank 32: A as [32, in] (rows >= r zero), B as [out, 32] (cols >= r zero).
fn loraUpload(dev: volta.VoltaDevice, p: *const LoraPair) ?LoraUp {
    const gen = @import("tier2.zig").adapter_gen;
    // Same address after an adapter swap (static lora_pairs[]): rewrite the stale copy in place, same shape.
    var old: ?*LoraUp = null;
    for (lora_tab[0..lora_n]) |*e| if (e.p == p) {
        if (e.gen == gen) return e.*;
        old = e;
        break;
    };
    if (p.r == 0 or p.r > 32 or p.in % 32 != 0 or p.out % 32 != 0) return null;
    if (old == null and lora_n == lora_tab.len) return null;
    const sb = gx.scratch.buf;
    const alen = 32 * p.in * 4;
    @memset(sb[0..alen], 0);
    @memcpy(sb[0 .. p.r * p.in * 4], @as([*]const u8, @ptrCast(p.a.ptr))[0 .. p.r * p.in * 4]);
    const a = if (old) |o| (if (scratchTo(dev, o.a, alen)) o.a else return null) else vramFromScratch(dev, alen) orelse return null;
    const blen = p.out * 32 * 4;
    @memset(sb[0..blen], 0);
    for (0..p.out) |row| @memcpy(sb[row * 128 ..][0 .. p.r * 4], @as([*]const u8, @ptrCast(p.b[row * p.r ..].ptr))[0 .. p.r * 4]);
    const b = if (old) |o| (if (scratchTo(dev, o.b, blen)) o.b else return null) else vramFromScratch(dev, blen) orelse return null;
    if (old) |o| {
        o.gen = gen;
        return o.*;
    }
    lora_tab[lora_n] = .{ .p = p, .a = a, .b = b, .gen = gen };
    lora_n += 1;
    return lora_tab[lora_n - 1];
}

/// Upload every LoRA pair the token path applies (the same tensors the CPU forward applies it to).
fn tkLoraPrepare(dev: volta.VoltaDevice) ?[]const u8 {
    for (@import("tier2.zig").model.layers) |l| {
        const ts = if (l.is_shortconv) [_]?llm_mod.Tensor{ l.shortconv_in, l.shortconv_out, null, null } else [_]?llm_mod.Tensor{ l.wq, l.wk, l.wv, l.wo };
        for (ts) |ot| if (ot) |t| if (t.lora) |lp| {
            _ = loraUpload(dev, lp) orelse return "lora upload";
        };
        if (!l.is_moe) for ([_]llm_mod.Tensor{ l.w_gate, l.w_up, l.w_down }) |t| if (t.lora) |lp| {
            _ = loraUpload(dev, lp) orelse return "lora upload";
        };
    }
    return null;
}

const TkEmit = struct {
    b: TkB = .{},
    kb: [1024]sass.Instr = undefined,
    fail: bool = false,
    fn go(s: *TkEmit, code: []const sass.Instr, grid: u32, grid_y: u32, regs: u32) void {
        if (!s.b.launch(code, grid, grid_y, regs)) s.fail = true;
    }
    fn norm(s: *TkEmit, src: usize, w: u64, dst: usize, eps: f32) void {
        s.go(sass.buildRmsNorm(&s.kb, GSYS_VA + TK_A + src, w, GSYS_VA + TK_A + dst, 2048, eps), 1, 1, 48);
    }
    fn quant(s: *TkEmit, src: usize, k: u32) void {
        s.quantTo(src, k, 0);
    }
    fn quantTo(s: *TkEmit, src: usize, k: u32, set: u1) void {
        const A = GSYS_VA + TK_A;
        const o = qset(set);
        const code = sass.buildQuantQ8K(A + src, A + o[0], A + o[1], A + o[2], A + o[3]);
        s.go(&code, k / 256, 1, 48);
    }
    fn qset(set: u1) [4]usize {
        return if (set == 0) .{ TA.QX, TA.DX, TA.NXS, TA.N32 } else .{ TA.QX2, TA.DX2, TA.NXS2, TA.N322 };
    }
    fn split(k: u32) u32 {
        var S: u32 = k / 256;
        while (S > 16 and S % 2 == 0) S /= 2;
        return S;
    }
    /// y = W x for an uploaded Q4_K/Q6_K tensor; out_va is any GPU VA.
    fn mv(s: *TkEmit, t: llm_mod.Tensor, out_va: u64) void {
        const wva = wVa(t) orelse {
            s.fail = true;
            return;
        };
        const n: u32 = @intCast(t.ne1);
        const k: u32 = @intCast(t.ne0);
        s.mvAt(t.typ, wva, null, n, k, out_va, 0);
    }
    /// sel: (sel_va, k_idx, expert stride) -> weight base read from the router's choice on the GPU.
    fn mvAt(s: *TkEmit, typ: llm_mod.GgmlType, wva: u64, sel: ?struct { u32, u64 }, n: u32, k: u32, out_va: u64, set: u1) void {
        const A = GSYS_VA + TK_A;
        const o = qset(set);
        const PART = VWIN_VA + 0x2000000;
        const S = split(k);
        const q4 = typ == .q4_k;
        const part = if (sel) |sl| (if (q4)
            sass.buildMatvecQ4KNativeSel(&s.kb, A + TA.SEL, sl[0], wva, sl[1], A + o[0], A + o[1], A + o[2], PART, n, k, S)
        else
            sass.buildMatvecQ6KNativeSel(&s.kb, A + TA.SEL, sl[0], wva, sl[1], A + o[0], A + o[1], A + o[3], PART, n, k, S)) else if (q4)
            sass.buildMatvecQ4KNative(&s.kb, wva, A + o[0], A + o[1], A + o[2], PART, n, k, S)
        else
            sass.buildMatvecQ6KNative(&s.kb, wva, A + o[0], A + o[1], A + o[3], PART, n, k, S);
        s.go(part, n / 32, S, if (q4) 72 else 112);
        const red = sass.buildMatvecStrided(PART, A + TA.ONES, out_va, S, 4, n * 4);
        s.go(&red, n / 32, 1, 32);
    }
    /// y = W x (+ B A x_f32 when Reese mode and the tensor carries a LoRA pair). x_off: f32 input in TA.
    fn mvL(s: *TkEmit, t: llm_mod.Tensor, x_off: usize, out_va: u64) void {
        s.mv(t, out_va);
        if (!tk_lora) return;
        const lp = t.lora orelse return;
        const e = loraFind(lp) orelse {
            s.fail = true;
            return;
        };
        const A = GSYS_VA + TK_A;
        const PART = VWIN_VA + 0x2000000;
        const k: u32 = @intCast(lp.in);
        const n: u32 = @intCast(lp.out);
        const sa: u32 = if (k % 32 == 0) 8 else 1;
        const pa = sass.buildMatvecSplitK(e.a, A + x_off, PART, 32, k, sa);
        s.go(&pa, 1, sa, 64);
        const ra = sass.buildMatvecStrided(PART, A + TA.ONES, A + TA.LT, sa, 4, 32 * 4);
        s.go(&ra, 1, 1, 32);
        const pb = sass.buildMatvecSplitK(e.b, A + TA.LT, A + TA.LY, n, 32, 1);
        s.go(&pb, n / 32, 1, 64);
        s.go(sass.buildAxpy(&s.kb, out_va, A + TA.LY, A + TA.ONE), n / 32, 1, 32);
    }
    fn axpy(s: *TkEmit, d: usize, sv: usize) void {
        const A = GSYS_VA + TK_A;
        s.go(sass.buildAxpy(&s.kb, A + TA.X, A + d, A + sv), 2048 / 32, 1, 32);
    }
};

/// Emit one token (position pos) into a fresh TkB. Returns false on a missing tensor / full area.
fn tkEmitHead(s: *TkEmit) void {
    const m = &@import("tier2.zig").model;
    s.norm(TA.X, tk_onorm, TA.XF, m.cfg.rms_eps);
    s.quant(TA.XF, 2048);
    s.mv(m.output, GSYS_VA + TK_A + TA.LOGITS);
}

/// mix_only: emit layers[0..nl) and then only the mixer (attention / shortconv) of layer nl.
fn tkEmitLayers(s: *TkEmit, pos: u32, nl: usize, mix_only: bool) void {
    const tier2 = @import("tier2.zig");
    const m = &tier2.model;
    const c = m.cfg;
    const A = GSYS_VA + TK_A;
    const eps = c.rms_eps;
    for (m.layers[0..@min(nl + @intFromBool(mix_only), m.layers.len)], 0..) |l, li| {
        const p = tk_par[li];
        s.norm(TA.X, p.attn_norm, TA.XB, eps);
        s.quant(TA.XB, 2048);
        if (l.is_shortconv) {
            s.mvL(l.shortconv_in.?, TA.XB, A + TA.BCX);
            s.go(sass.buildShortConv3(&s.kb, A + TA.BCX, p.conv, A + TA.SCST + li * 0x4000, A + TA.XB, 2048), 2048 / 32, 1, 32);
            s.quant(TA.XB, 2048);
            s.mvL(l.shortconv_out.?, TA.XB, A + TA.Y);
        } else {
            const kv_l = tk_kv + l.attn_idx * TK_CTX * 2048 * 2;
            const kc = kv_l;
            const vc = kv_l + TK_CTX * 2048;
            s.mvL(l.wq, TA.XB, A + TA.Q);
            s.mvL(l.wk, TA.XB, A + TA.KT);
            s.mvL(l.wv, TA.XB, vc + pos * 2048);
            s.go(sass.buildHeadNormRope(&s.kb, A + TA.Q, p.qn, A + TA.ROPE, A + TA.Q, eps), 32, 1, 32);
            s.go(sass.buildHeadNormRope(&s.kb, A + TA.KT, p.kn, A + TA.ROPE, kc + pos * 2048, eps), 8, 1, 32);
            s.go(sass.buildAttnDecode(&s.kb, A + TA.Q, kc, vc, tk_att, A + TA.BIAS, A + TA.AO, 32, 8, pos + 1, TK_CTX), 32, 1, 168);
            s.quant(TA.AO, 2048);
            s.mvL(l.wo, TA.AO, A + TA.Y);
        }
        s.axpy(TA.Y, TA.ONE);
        if (mix_only and li == nl) break;
        // FFN
        s.norm(TA.X, p.ffn_norm, TA.XB, eps);
        s.quant(TA.XB, 2048);
        if (!l.is_moe) {
            const ff: u32 = @intCast(l.w_gate.ne1);
            s.mvL(l.w_gate, TA.XB, A + TA.HB);
            s.mvL(l.w_up, TA.XB, A + TA.HB2);
            s.go(sass.buildSwiglu(&s.kb, A + TA.HB, A + TA.HB2, A + TA.HB), ff / 32, 1, 32);
            s.quant(TA.HB, ff);
            s.mvL(l.w_down, TA.HB, A + TA.Y);
            s.axpy(TA.Y, TA.ONE);
        } else {
            const PART = VWIN_VA + 0x2000000;
            const rsplit = sass.buildMatvecSplitK(p.router, A + TA.XB, PART, 32, 2048, 8);
            s.go(&rsplit, 1, 8, 64);
            const rred = sass.buildMatvecStrided(PART, A + TA.ONES, A + TA.RLOG, 8, 4, 32 * 4);
            s.go(&rred, 1, 1, 32);
            s.go(sass.buildMoeRoute(&s.kb, A + TA.RLOG, A + TA.RBIAS + li * 128, A + TA.SEL, A + TA.WSEL, @intCast(c.n_experts_used)), 1, 1, 64);
            const ge = l.ffn_gate_exps.?;
            const ue = l.ffn_up_exps.?;
            const de = l.ffn_down_exps.?;
            const ff: u32 = @intCast(c.moe_d_ff);
            const gst: u64 = expStride(ge);
            const ust: u64 = expStride(ue);
            const dst: u64 = expStride(de);
            for (0..c.n_experts_used) |k| {
                const ki: u32 = @intCast(k);
                if (tk_fixed) {
                    s.mvAt(ge.typ, (wVa(ge) orelse 0) + k * gst, null, ff, 2048, A + TA.HB, 0);
                    s.mvAt(ue.typ, (wVa(ue) orelse 0) + k * ust, null, ff, 2048, A + TA.HB2, 0);
                } else {
                    s.mvAt(ge.typ, wVa(ge) orelse 0, .{ ki, gst }, ff, 2048, A + TA.HB, 0);
                    s.mvAt(ue.typ, wVa(ue) orelse 0, .{ ki, ust }, ff, 2048, A + TA.HB2, 0);
                }
                s.go(sass.buildSwiglu(&s.kb, A + TA.HB, A + TA.HB2, A + TA.HB), ff / 32, 1, 32);
                s.quantTo(TA.HB, ff, 1);
                if (tk_fixed) s.mvAt(de.typ, (wVa(de) orelse 0) + k * dst, null, 2048, ff, A + TA.Y, 1) else s.mvAt(de.typ, wVa(de) orelse 0, .{ ki, dst }, 2048, ff, A + TA.Y, 1);
                s.axpy(TA.Y, TA.WSEL + k * 4);
            }
        }
    }
    if (nl == m.layers.len and !mix_only and !tk_no_head) tkEmitHead(s);
}

/// Submit a built TkB as one GPFIFO entry with a final semaphore; returns GPU microseconds or null on timeout.
fn tkSubmit(dev: volta.VoltaDevice, b: *TkB) ?u32 {
    const gs = gx.gsys.buf;
    const sem_va = GSYS_VA + TK_SEM;
    gx.runs += 1;
    const val: u32 = 0x70000000 + gx.runs;
    const tail = [_]u32{ gpfifo.makePacket(1, 0x1b00 >> 2, 4), @truncate(sem_va >> 32), @truncate(sem_va), val, 0x10000000 };
    for (tail, 0..) |v, k| std.mem.writeInt(u32, gs[TK_PB + (b.pb + k) * 4 ..][0..4], v, .little);
    b.pb += tail.len;
    const ch = gx.ch;
    const slot: usize = gx.gp_put % 512;
    const pbva = GSYS_VA + TK_PB;
    std.mem.writeInt(u32, ch.buf[2 * PAGE + slot * 8 ..][0..4], @truncate(pbva), .little);
    std.mem.writeInt(u32, ch.buf[2 * PAGE + slot * 8 + 4 ..][0..4], @as(u32, @truncate(pbva >> 32)) | (@as(u32, @intCast(b.pb)) << 10), .little);
    gx.gp_put = (gx.gp_put + 1) % 512;
    const sem: *align(1) volatile u32 = @ptrCast(gs[TK_SEM..].ptr);
    sem.* = 0;
    asm volatile ("mfence" ::: .{ .memory = true });
    const userd: *align(1) volatile u32 = @ptrCast(ch.buf[PAGE + 0x8c ..].ptr);
    userd.* = gx.gp_put;
    asm volatile ("mfence" ::: .{ .memory = true });
    dev.wr(0x810090, gx.token);
    var t: u32 = 0;
    while (t < 5_000_000 and sem.* != val) : (t += 1) volta.stallMicroseconds(1);
    return if (sem.* == val) t else null;
}

fn tkF(off: usize, n: usize) []f32 {
    return @as([*]f32, @ptrCast(@alignCast(gx.gsys.buf[TK_A + off ..].ptr)))[0..n];
}

/// One-time upload of the f32 params (norms, conv taps, routers), the KV cache and the output head.
/// Returns an error message or null.
fn tkPrepare(dev: volta.VoltaDevice) ?[]const u8 {
    const tier2 = @import("tier2.zig");
    const m = &tier2.model;
    if (tk_ready) return null;
    for (m.layers, 0..) |l, li| {
        var p = TkPar{};
        p.attn_norm = f32Put(dev, l.attn_norm) orelse return "attn_norm";
        p.ffn_norm = f32Put(dev, l.ffn_norm) orelse return "ffn_norm";
        if (l.is_shortconv) p.conv = f32Put(dev, l.shortconv_conv.?) orelse return "conv";
        if (!l.is_shortconv) {
            p.qn = f32Put(dev, l.q_norm.?) orelse return "q_norm";
            p.kn = f32Put(dev, l.k_norm.?) orelse return "k_norm";
        }
        if (l.is_moe) p.router = f32Put(dev, l.ffn_gate_inp.?) orelse return "router";
        tk_par[li] = p;
    }
    tk_onorm = f32Put(dev, m.output_norm) orelse return "output_norm";
    tk_kv = vramPut(dev, null, tkAttnLayers() * TK_CTX * 2048 * 2) orelse return "kv"; // zero-filled once
    tk_att = vramPut(dev, null, 32 * TK_CTX * 4) orelse return "att scratch";
    if (upFind(@intFromPtr(m.output.data.ptr)) == null) _ = upTensor(dev, m.output) orelse return "output head upload";
    tk_ready = true;
    return null;
}

fn tkAttnLayers() usize {
    var n: usize = 0;
    for (@import("tier2.zig").model.layers) |l| n += @intFromBool(!l.is_shortconv);
    return n;
}

/// Sequence start: zero KV cache + shortconv state, mask row -1e30, constants, router biases.
fn tkResetSeq(dev: volta.VoltaDevice) bool {
    _ = dev;
    const m = &@import("tier2.zig").model;
    // KV rows from an earlier sequence stay: rows >= T are masked by the -1e30 bias (they only need to be finite).
    pc_len = 0; // any new sequence may overwrite the cached prefix rows; chatReset re-arms a matching hit
    @memset(tkF(TA.SCST, 24 * 2 * 2048), 0);
    for (tkF(TA.BIAS, TK_CTX)) |*b| b.* = -1e30;
    for (tkF(TA.ONES, 16)) |*o| o.* = 1.0;
    tkF(TA.ONE, 1)[0] = 1.0;
    for (m.layers, 0..) |l, li| {
        for (tkF(TA.RBIAS + li * 128, 32), 0..) |*v, e| v.* = if (l.exp_probs_b) |eb| eb.readFloat(e) else 0;
    }
    return true;
}

/// CPU per-token inputs: embedding row, rope table, mask entry.
fn tkInputs(tok: u32, pos: u32) void {
    const m = &@import("tier2.zig").model;
    llm_mod.dequantRow(m.tok_embd, tok, tkF(TA.X, 2048));
    const tab = tkF(TA.ROPE, 96);
    const ln_base = @log(m.cfg.rope_base);
    for (0..32) |i| {
        const freq = @exp(-ln_base * @as(f32, @floatFromInt(2 * i)) / 64.0);
        const theta = @as(f32, @floatFromInt(pos)) * freq;
        tab[i] = @cos(theta);
        tab[32 + i] = @sin(theta);
        tab[64 + i] = -@sin(theta);
    }
    tkF(TA.BIAS, TK_CTX)[pos] = 0;
}

/// Runs the CPU path as the base model: LoRA pointers nulled, Reese plasticity bypassed, GPU matvec hook off,
/// adapter endpoints held off via forward_active. end() restores everything exactly.
const BaseModelGuard = struct {
    saved: [32][9]?*const @import("lora.zig").LoraPair = undefined,
    byp: bool = false,
    gpu: @TypeOf(llm_mod.gpu_matvec) = null,
    fn begin(g: *BaseModelGuard) void {
        const tier2 = @import("tier2.zig");
        for (tier2.model.layers, 0..) |*l, i| g.saved[i] = .{ l.wq.lora, l.wk.lora, l.wv.lora, l.wo.lora, if (l.shortconv_in) |t| t.lora else null, if (l.shortconv_out) |t| t.lora else null, l.w_gate.lora, l.w_up.lora, l.w_down.lora };
        tier2.forward_active += 1;
        tier2.clearLoraBindings();
        g.byp = llm_mod.reese_lfm.bypass;
        llm_mod.reese_lfm.bypass = true;
        g.gpu = llm_mod.gpu_matvec;
        llm_mod.gpu_matvec = null;
    }
    fn end(g: *BaseModelGuard) void {
        const tier2 = @import("tier2.zig");
        llm_mod.gpu_matvec = g.gpu;
        llm_mod.reese_lfm.bypass = g.byp;
        for (tier2.model.layers, 0..) |*l, i| {
            const sv = g.saved[i];
            l.wq.lora = sv[0];
            l.wk.lora = sv[1];
            l.wv.lora = sv[2];
            l.wo.lora = sv[3];
            if (l.shortconv_in) |*t| t.lora = sv[4];
            if (l.shortconv_out) |*t| t.lora = sv[5];
            l.w_gate.lora = sv[6];
            l.w_up.lora = sv[7];
            l.w_down.lora = sv[8];
        }
        tier2.forward_active -= 1;
    }
};

var tk_emit: TkEmit = .{};
var tk_xprev: [2048]f32 = undefined;
var tk_fixed = false; // diag: experts 0..top_k-1 by direct pointer instead of the router choice
var tk_ref_logits: [128000]f32 = undefined;
var tk_gpu_logits: [128000]f32 = undefined;

/// POST /api/nv/token: run tokens 0..n-1 (fixed ids) through the GPU-only path, one submission per token, and the
/// CPU path in a scratch session with the LoRA adapter and Reese plasticity off (restored before returning).
/// Reports per position: GPU us, build us, rel RMS of the output-normed hidden, top-1 GPU vs CPU.
pub fn tokenTest(dev: volta.VoltaDevice, body: []const u8, w: anytype) !void {
    if (up_n == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/upload first\"}");
    const tier2 = @import("tier2.zig");
    const llm = llm_mod;
    if (!tier2.ready or tier2.forward_active != 0 or tier2.sess.phase != .idle) return w.writeAll("{\"status\":\"busy\"}");
    const m = &tier2.model;
    const c = m.cfg;
    // Report the facts this path assumes and stop on anything it does not support.
    const l0 = m.layers[0];
    try w.print("{{\"facts\":{{\"output\":\"{s}\",\"tok_embd\":\"{s}\",\"onorm\":\"{s}\",\"embd_norm\":{},\"post_attn_norm\":{},\"post_ffw_norm\":{},\"n_exp\":{d},\"top_k\":{d},\"moe_d_ff\":{d},\"neox\":{},\"rope_base\":{d},\"eps\":{e},\"attn\":[", .{
        @tagName(m.output.typ), @tagName(m.tok_embd.typ), @tagName(m.output_norm.typ), m.token_embd_norm != null, l0.post_attn_norm != null, l0.post_ffw_norm != null, c.n_experts, c.n_experts_used, c.moe_d_ff, c.rope_neox, c.rope_base, c.rms_eps,
    });
    var unsupported: ?[]const u8 = null;
    for (m.layers, 0..) |l, li| {
        if (!l.is_shortconv) try w.print("{s}{d}", .{ if (li == 0 or m.layers[0].is_shortconv and li == 0) "" else ",", li });
        if (l.post_attn_norm != null or l.post_ffw_norm != null) unsupported = "sandwich norm";
        if (l.is_moe) {
            const gi = l.ffn_gate_inp orelse {
                unsupported = "no router";
                continue;
            };
            if (gi.typ != .f32) unsupported = @tagName(gi.typ);
            if (l.exp_probs_b) |eb| if (eb.typ != .f32) {
                unsupported = "exp_probs_b type";
            };
        }
        if (!l.is_shortconv and (l.q_norm == null or l.k_norm == null)) unsupported = "no q/k norm";
        if (l.is_ssm) unsupported = "ssm layer";
    }
    try w.writeAll("]}");
    if (m.layers.len > 32 or c.d_model != 2048 or c.n_head != 32 or c.n_kv_head != 8 or c.head_dim != 64 or !c.rope_neox or c.n_experts != 32 or c.conv_taps != 3 or m.token_embd_norm != null) unsupported = "shape";
    if (unsupported) |u| return w.print(",\"status\":\"unsupported\",\"why\":\"{s}\"}}", .{u});

    if (tkPrepare(dev)) |msg| return w.print(",\"status\":\"error\",\"message\":\"{s}\"}}", .{msg});

    if (!tkResetSeq(dev)) return w.writeAll(",\"status\":\"TIMEOUT\",\"at\":\"kv zero\"}");
    const gs = gx.gsys.buf;
    const F = struct {
        fn at(off: usize, n: usize) []f32 {
            return tkF(off, n);
        }
    };

    // CPU reference: scratch session, LoRA + plasticity off, restored on return.
    var guard = BaseModelGuard{};
    guard.begin();
    defer guard.end();
    var m2 = tier2.model;
    m2.cfg.ctx = 64;
    const af = tier2.page_alloc_fn orelse return w.writeAll(",\"status\":\"error\",\"message\":\"no page alloc\"}");
    const ff = tier2.page_free_fn orelse return w.writeAll(",\"status\":\"error\",\"message\":\"no page free\"}");
    const arena = af(64 << 20) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"arena\"}");
    defer ff(arena);
    var fba = std.heap.FixedBufferAllocator.init(arena);
    var ref = llm.Session.init(fba.allocator(), &m2) catch return w.writeAll(",\"status\":\"error\",\"message\":\"session\"}");
    ref.reset();

    if (jsonU32(body, "\"sens\":")) |pl| {
        // CPU-only sensitivity: same token, x scaled by (1 +- 2e-4) after layer pl, compare final hidden + top-1.
        var base_xb: [2048]f32 = undefined;
        var tops: [2]usize = undefined;
        for (0..2) |run| {
            ref.reset();
            ref.begin(1) catch return w.writeAll(",\"status\":\"error\"}");
            var done = false;
            var perturbed = false;
            while (!done) {
                if (run == 1 and !perturbed and ref.phase == .layer and ref.layer_idx == pl) {
                    for (ref.x[0..2048], 0..) |*v, i| v.* *= if (i % 2 == 0) 1.0002 else 0.9998;
                    perturbed = true;
                }
                done = ref.step(true);
            }
            var top: usize = 0;
            for (0..@as(usize, @intCast(m.output.ne1))) |i| if (ref.logits[i] > ref.logits[top]) {
                top = i;
            };
            tops[run] = top;
            if (run == 0) @memcpy(&base_xb, ref.xb[0..2048]);
        }
        var se: f64 = 0;
        var sr: f64 = 0;
        for (base_xb, ref.xb[0..2048]) |a, b| {
            se += @as(f64, a - b) * (a - b);
            sr += @as(f64, a) * a;
        }
        return w.print(",\"sens_after_layer\":{d},\"cpu_vs_cpu_rel\":{d:.5},\"top\":[{d},{d}],\"status\":\"diag\"}}", .{ pl, @sqrt(se / sr), tops[0], tops[1] });
    }
    const toks = [_]u32{ 1, 1000, 2000, 5000, 9000, 12345, 77, 4242 };
    const diag_l: ?usize = if (jsonU32(body, "\"layers\":")) |v| @min(v, m.layers.len) else null;
    const vocab: usize = @intCast(m.output.ne1);
    try w.writeAll(",\"pos\":[");
    var all_ok = true;
    var top_match: u32 = 0;
    for (toks, 0..) |tok, pi| {
        const pos: u32 = @intCast(pi);
        tkInputs(tok, pos);
        const local = diag_l != null and diag_l.? > 0 and jsonU32(body, "\"local\":") != null;
        if (local) {
            tk_emit = .{};
            tkEmitLayers(&tk_emit, pos, diag_l.? - 1, false);
            _ = tkSubmit(dev, &tk_emit.b) orelse return w.writeAll("],\"status\":\"TIMEOUT\",\"at\":\"local\"}");
            @memcpy(&tk_xprev, F.at(TA.X, 2048));
            llm.dequantRow(m.tok_embd, tok, F.at(TA.X, 2048));
            @memset(F.at(TA.SCST, 24 * 2 * 2048), 0);
        }
        const t0 = cpuidRdtsc();
        tk_emit = .{};
        tk_fixed = jsonU32(body, "\"fixed\":") != null;
        tkEmitLayers(&tk_emit, pos, diag_l orelse m.layers.len, jsonU32(body, "\"mix\":") != null);
        const t1 = cpuidRdtsc();
        if (tk_emit.fail) return w.print("],\"status\":\"error\",\"message\":\"emit failed\",\"launches\":{d}}}", .{tk_emit.b.nq});
        const us = tkSubmit(dev, &tk_emit.b) orelse return w.print("],\"status\":\"TIMEOUT\",\"pos\":{d},\"launches\":{d}}}", .{ pos, tk_emit.b.nq });
        if (diag_l) |L| {
            ref.begin(tok) catch return w.writeAll("],\"status\":\"error\"}");
            if (local) {
                while (!(ref.phase == .layer and ref.layer_idx == L - 1) and !ref.step(false)) {}
                @memcpy(ref.x[0..2048], &tk_xprev);
                _ = ref.step(false);
            } else while (!(ref.phase == .layer and ref.layer_idx == L) and !ref.step(false)) {}
            const gx_ = F.at(TA.X, 2048);
            var se: f64 = 0;
            var sr: f64 = 0;
            for (gx_, ref.x[0..2048]) |g, r| {
                se += @as(f64, g - r) * (g - r);
                sr += @as(f64, r) * r;
            }
            try w.print("{{\"diag_layers\":{d},\"rel_x\":{d:.6},\"gx0\":[{e},{e}],\"cx0\":[{e},{e}],\"nan\":{{", .{ L, if (sr > 0) @sqrt(se / sr) else 1, gx_[0], gx_[1], ref.x[0], ref.x[1] });
            const bufs = [_]struct { n: []const u8, o: usize, k: usize }{ .{ .n = "X", .o = TA.X, .k = 2048 }, .{ .n = "XB", .o = TA.XB, .k = 2048 }, .{ .n = "BCX", .o = TA.BCX, .k = 6144 }, .{ .n = "Y", .o = TA.Y, .k = 2048 }, .{ .n = "Q", .o = TA.Q, .k = 2048 }, .{ .n = "AO", .o = TA.AO, .k = 2048 }, .{ .n = "HB", .o = TA.HB, .k = 1792 }, .{ .n = "HB2", .o = TA.HB2, .k = 1792 }, .{ .n = "RLOG", .o = TA.RLOG, .k = 32 }, .{ .n = "WSEL", .o = TA.WSEL, .k = 4 }, .{ .n = "DX", .o = TA.DX, .k = 8 } };
            for (bufs, 0..) |bf, bi| {
                var nn: u32 = 0;
                for (F.at(bf.o, bf.k)) |v| nn += @intFromBool(std.math.isNan(v) or std.math.isInf(v));
                try w.print("{s}\"{s}\":{d}", .{ if (bi == 0) "" else ",", bf.n, nn });
            }
            const sel = @as([*]const u32, @ptrCast(@alignCast(gs[TK_A + TA.SEL ..].ptr)));
            if (L > 0 and m.layers[L - 1].is_moe and jsonU32(body, "\"mix\":") == null) {
                const lm = m.layers[L - 1];
                const e = if (tk_fixed) c.n_experts_used - 1 else sel[c.n_experts_used - 1] & 31;
                const dff = c.moe_d_ff;
                var cu: [2048]f32 = undefined;
                llm.matvec(cu[0..dff], llm.subTensor(lm.ffn_up_exps.?, e, dff), F.at(TA.XB, 2048));
                var cd: [2048]f32 = undefined;
                llm.matvec(cd[0..2048], llm.subTensor(lm.ffn_down_exps.?, e, 2048), F.at(TA.HB, dff));
                const R = struct {
                    fn rel(g: []const f32, r: []const f32) f64 {
                        var a: f64 = 0;
                        var b: f64 = 0;
                        for (g, r) |x, y| {
                            a += @as(f64, x - y) * (x - y);
                            b += @as(f64, y) * y;
                        }
                        return if (b > 0) @sqrt(a / b) else 1;
                    }
                };
                var rl: [32]f32 = undefined;
                llm.matvecLocal(rl[0..32], lm.ffn_gate_inp.?, F.at(TA.XB, 2048));
                var rmax: f32 = 0;
                for (rl, F.at(TA.RLOG, 32)) |cv, gv| rmax = @max(rmax, @abs(cv - gv));
                try w.print("\"rlog_maxabs\":{e},\"cpu_top1\":{d},\"rl\":[", .{ rmax, ref.moe_layer_top1[L - 1] });
                for (0..32) |q| try w.print("{s}{d:.4}", .{ if (q == 0) "" else ",", rl[q] });
                try w.writeAll("],");
                {
                    var rw: [32]f32 = undefined;
                    var sc: [32]f32 = undefined;
                    for (0..32) |e2| {
                        rw[e2] = llm.sigmoid(rl[e2]);
                        sc[e2] = rw[e2] + (if (lm.exp_probs_b) |eb| eb.readFloat(e2) else 0);
                    }
                    var used = [_]bool{false} ** 32;
                    var ids: [8]usize = undefined;
                    var wsum: f32 = 0;
                    for (0..c.n_experts_used) |k2| {
                        var be: usize = 0;
                        var bs: f32 = -3.4e38;
                        for (0..32) |e2| if (!used[e2] and sc[e2] > bs) {
                            bs = sc[e2];
                            be = e2;
                        };
                        used[be] = true;
                        ids[k2] = be;
                        wsum += rw[be];
                    }
                    try w.writeAll("\"cpu_route\":[");
                    for (0..c.n_experts_used) |k2| try w.print("{s}[{d},{e},{e},{e}]", .{ if (k2 == 0) "" else ",", ids[k2], rw[ids[k2]] / (wsum + 1e-6), F.at(TA.WSEL, 8)[k2], sc[ids[k2]] });
                    try w.writeAll("],");
                }
                try w.print("\"types\":[\"{s}\",\"{s}\",\"{s}\"],\"rel_up\":{d:.5},\"rel_down\":{d:.5},\"y0\":[{e},{e}],", .{ @tagName(lm.ffn_gate_exps.?.typ), @tagName(lm.ffn_up_exps.?.typ), @tagName(lm.ffn_down_exps.?.typ), R.rel(F.at(TA.HB2, dff), cu[0..dff]), R.rel(F.at(TA.Y, 2048), &cd), F.at(TA.Y, 2048)[0], cd[0] });
            }
            return w.print("}},\"sel\":[{d},{d},{d},{d}],\"wsel0\":{e}}}],\"status\":\"diag\"}}", .{ sel[0], sel[1], sel[2], sel[3], F.at(TA.WSEL, 1)[0] });
        }
        // CPU reference for the same token.
        ref.forward(tok, true) catch return w.writeAll("],\"status\":\"error\",\"message\":\"ref ctx\"}");
        const xf = F.at(TA.XF, 2048);
        var se: f64 = 0;
        var sr: f64 = 0;
        for (xf, ref.xb[0..2048]) |g, r| {
            se += @as(f64, g - r) * (g - r);
            sr += @as(f64, r) * r;
        }
        const rel = if (sr > 0) @sqrt(se / sr) else 1;
        @memcpy(tk_gpu_logits[0..vocab], F.at(TA.LOGITS, vocab));
        var ga: usize = 0;
        var ca: usize = 0;
        for (0..vocab) |i| {
            if (tk_gpu_logits[i] > tk_gpu_logits[ga]) ga = i;
            if (ref.logits[i] > ref.logits[ca]) ca = i;
        }
        // Final-hidden distance is not a pass criterion: the model amplifies 2e-4 input noise to ~0.1-0.9 (CPU vs
        // CPU, {"sens":L}). Correctness = per-layer local parity ({"layers":L,"local":1}); here only no NaN.
        all_ok = all_ok and !std.math.isNan(rel);
        top_match += @intFromBool(ga == ca);
        try w.print("{s}{{\"pos\":{d},\"tok\":{d},\"gpu_us\":{d},\"build_us\":{d},\"launches\":{d},\"rel\":{d:.5},\"top_gpu\":{d},\"top_cpu\":{d}}}", .{ if (pi == 0) "" else ",", pos, tok, us, (t1 - t0) / 2500, tk_emit.b.nq, rel, ga, ca });
    }
    try w.print("],\"top1_match\":{d},\"status\":\"{s}\"}}", .{ top_match, if (all_ok) "PASS" else "FAIL" });
}

/// First reason the GPU token path cannot run the loaded model, or null.
fn tkUnsupported() ?[]const u8 {
    const m = &@import("tier2.zig").model;
    const c = m.cfg;
    if (m.layers.len > 32 or c.d_model != 2048 or c.n_head != 32 or c.n_kv_head != 8 or c.head_dim != 64 or !c.rope_neox or c.n_experts != 32 or c.conv_taps != 3 or m.token_embd_norm != null) return "shape";
    if (m.output.typ != .q6_k and m.output.typ != .q4_k) return "output head type";
    for (m.layers) |l| {
        if (l.post_attn_norm != null or l.post_ffw_norm != null) return "sandwich norm";
        if (l.is_ssm) return "ssm layer";
        if (!l.is_shortconv and (l.q_norm == null or l.k_norm == null)) return "no q/k norm";
        if (l.is_moe) {
            const gi = l.ffn_gate_inp orelse return "no router";
            if (gi.typ != .f32) return "router type";
            if (l.exp_probs_b) |eb| if (eb.typ != .f32) return "exp_probs_b type";
        }
    }
    return null;
}

/// JSON string value for key (simple escapes only: \" \\ \n \t \/). Returns the unescaped length.
fn jsonStr(body: []const u8, key: []const u8, out: []u8) ?usize {
    var pat_buf: [64]u8 = undefined;
    const pat = std.fmt.bufPrint(&pat_buf, "\"{s}\":\"", .{key}) catch return null;
    const at = std.mem.indexOf(u8, body, pat) orelse return null;
    var i = at + pat.len;
    var n: usize = 0;
    while (i < body.len and n < out.len) : (i += 1) {
        var ch = body[i];
        if (ch == '"') return n;
        if (ch == '\\' and i + 1 < body.len) {
            i += 1;
            ch = switch (body[i]) {
                'n' => '\n',
                't' => '\t',
                else => body[i],
            };
        }
        out[n] = ch;
        n += 1;
    }
    return null;
}

fn writeEsc(w: anytype, s: []const u8) !void {
    for (s) |ch| switch (ch) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0...8, 0x0B, 0x0C, 0x0E...0x1F, 0x7F => try w.print("\\u{x:0>4}", .{ch}),
        else => try w.writeByte(ch),
    };
}

fn argmax(v: []const f32) u32 {
    var best: usize = 0;
    for (v, 0..) |x, i| {
        if (x > v[best]) best = i;
    }
    return @intCast(best);
}

var gen_ids: [TK_CTX]u32 = undefined;
var gen_cpu: [TK_CTX]u32 = undefined;
var gen_prompt: [4096]u8 = undefined;

/// POST /api/nv/generate {"prompt":"...","max":64,"cpu":1}: greedy generation on the GPU-only path (base model:
/// no LoRA, no Reese plasticity). Prompt tokens go through one at a time. "cpu":1 also runs the CPU base model
/// greedily in a scratch session for comparison (same guard as /api/nv/token).
pub fn generate(dev: volta.VoltaDevice, body: []const u8, w: anytype) !void {
    if (up_n == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/upload first\"}");
    const tier2 = @import("tier2.zig");
    if (!tier2.ready or tier2.forward_active != 0 or tier2.sess.phase != .idle) return w.writeAll("{\"status\":\"busy\"}");
    if (tkUnsupported()) |u| return w.print("{{\"status\":\"unsupported\",\"why\":\"{s}\"}}", .{u});
    const m = &tier2.model;
    const plen = jsonStr(body, "prompt", &gen_prompt) orelse return w.writeAll("{\"status\":\"error\",\"message\":\"prompt\"}");
    const max_new: usize = jsonU32(body, "\"max\":") orelse 64;
    var ids: [TK_CTX]u32 = undefined;
    const n = tier2.encodeWithBos(gen_prompt[0..plen], &ids);
    if (n == 0 or n + max_new > TK_CTX) return w.print("{{\"status\":\"error\",\"message\":\"prompt {d} + max {d} > ctx {d}\"}}", .{ n, max_new, TK_CTX });
    tier2.forward_active += 1;
    defer tier2.forward_active -= 1;
    if (tkPrepare(dev)) |msg| return w.print("{{\"status\":\"error\",\"message\":\"{s}\"}}", .{msg});
    // Reese mode: LoRA adapter on the GPU + the plastic membrane on the CPU between layers and head.
    const reese_mode = jsonU32(body, "\"reese\":") != null;
    const reese = llm_mod.reese_lfm;
    tk_lora = reese_mode;
    tk_no_head = reese_mode;
    defer {
        tk_lora = false;
        tk_no_head = false;
    }
    if (reese_mode) {
        if (tkLoraPrepare(dev)) |msg| return w.print("{{\"status\":\"error\",\"message\":\"{s}\"}}", .{msg});
        if (reese.reese_initialized) reese.slot_mask = reese.global_reese.plasticity.maskFor(ids[0..n]);
    }
    const membrane = reese_mode and m.cfg.is_lfm and !reese.bypass;
    if (!tkResetSeq(dev)) return w.writeAll("{\"status\":\"TIMEOUT\",\"at\":\"kv zero\"}");
    const vocab: usize = @intCast(m.output.ne1);
    const ms = @import("cpuid.zig").CpuFeatures.getMonotonicMs;
    var gpu_us: u64 = 0;
    const t0 = ms();
    var produced: usize = 0;
    var next: u32 = 0;
    var pos: u32 = 0;
    var t_pre: u64 = 0;
    while (true) : (pos += 1) {
        const tok = if (pos < n) ids[pos] else next;
        if (pos >= n) {
            gen_ids[produced] = tok;
            produced += 1;
            if (m.tokenizer.isEndOfGeneration(tok) or produced >= max_new) break;
        }
        tkInputs(tok, pos);
        tk_emit = .{};
        tk_fixed = false;
        tkEmitLayers(&tk_emit, pos, m.layers.len, false);
        if (tk_emit.fail) return w.writeAll("{\"status\":\"error\",\"message\":\"emit failed\"}");
        gpu_us += tkSubmit(dev, &tk_emit.b) orelse return w.print("{{\"status\":\"TIMEOUT\",\"pos\":{d}}}", .{pos});
        if (reese_mode) {
            if (membrane) {
                reese.ensureInit();
                const x = tkF(TA.X, 2048);
                reese.global_reese.plasticity.forwardAdd(x, x);
            }
            tk_emit = .{};
            tkEmitHead(&tk_emit);
            gpu_us += tkSubmit(dev, &tk_emit.b) orelse return w.print("{{\"status\":\"TIMEOUT\",\"pos\":{d},\"at\":\"head\"}}", .{pos});
        }
        next = argmax(tkF(TA.LOGITS, vocab));
        if (pos + 1 == n) t_pre = ms();
    }
    const t1 = ms();
    const dec_ms = t1 -% t_pre;
    try w.print("{{\"reese\":{},\"lora_pairs\":{d},\"prompt_tokens\":{d},\"new_tokens\":{d},\"prefill_ms\":{d},\"decode_ms\":{d},\"decode_tok_s\":{d:.1},\"gpu_ms\":{d},\"text\":\"", .{ reese_mode, lora_n, n, produced, t_pre -% t0, dec_ms, if (dec_ms > 0) @as(f64, @floatFromInt(produced)) * 1000.0 / @as(f64, @floatFromInt(dec_ms)) else 0, gpu_us / 1000 });
    var tb: [256]u8 = undefined;
    for (gen_ids[0..produced]) |t| try writeEsc(w, tb[0..m.tokenizer.decodeToken(t, &tb)]);
    try w.writeAll("\"");
    if (jsonU32(body, "\"cpu\":") != null) {
        var guard = BaseModelGuard{};
        const saved_gpu = llm_mod.gpu_matvec;
        if (!reese_mode) guard.begin() else llm_mod.gpu_matvec = null;
        defer if (!reese_mode) guard.end() else {
            llm_mod.gpu_matvec = saved_gpu;
        };
        var m2 = tier2.model;
        m2.cfg.ctx = TK_CTX;
        const af = tier2.page_alloc_fn orelse return w.writeAll(",\"status\":\"error\"}");
        const ff = tier2.page_free_fn orelse return w.writeAll(",\"status\":\"error\"}");
        const arena = af(96 << 20) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"arena\"}");
        defer ff(arena);
        var fba = std.heap.FixedBufferAllocator.init(arena);
        var ref = llm_mod.Session.init(fba.allocator(), &m2) catch return w.writeAll(",\"status\":\"error\",\"message\":\"session\"}");
        ref.reset();
        const c0 = ms();
        var cn: usize = 0;
        var ct: u32 = 0;
        var cpre: u64 = 0;
        var i: usize = 0;
        while (true) : (i += 1) {
            const tok = if (i < n) ids[i] else ct;
            if (i >= n) {
                gen_cpu[cn] = tok;
                cn += 1;
                if (m.tokenizer.isEndOfGeneration(tok) or cn >= max_new) break;
            }
            ref.forward(tok, true) catch break;
            ct = argmax(ref.logits[0..vocab]);
            if (i + 1 == n) cpre = ms();
        }
        const cms = ms() -% cpre;
        var same: usize = 0;
        while (same < @min(cn, produced) and gen_cpu[same] == gen_ids[same]) same += 1;
        try w.print(",\"cpu_prefill_ms\":{d},\"cpu_decode_tok_s\":{d:.1},\"same_prefix_tokens\":{d},\"cpu_text\":\"", .{ cpre -% c0, if (cms > 0) @as(f64, @floatFromInt(cn)) * 1000.0 / @as(f64, @floatFromInt(cms)) else 0, same });
        for (gen_cpu[0..cn]) |t| try writeEsc(w, tb[0..m.tokenizer.decodeToken(t, &tb)]);
        try w.writeAll("\"");
    }
    try w.writeAll(",\"status\":\"ok\"}");
}

// ---- tier2 GPU decoder hook (POST /api/nv/chat) ----
// Prefix cache: the shortconv state right after the system-prompt prefix (tier2.prompt_cache ids). KV rows of the
// prefix stay valid in VRAM because later positions never overwrite them. Keyed on the ids + bound adapter.
var pc_scst: [24 * 2 * 2048]f32 = undefined;
var pc_ids: [512]u32 = undefined;
var pc_len: usize = 0; // tokens covered by pc_scst (0 = empty)
var pc_sig: usize = 0;
var pc_target: usize = 0; // this sequence: snapshot after processing pc_target tokens
var pc_hits: u64 = 0;
var seq_ids: [TK_CTX]u32 = undefined;

fn loraSig() usize {
    var h: usize = @import("tier2.zig").adapter_gen; // pointers repeat across adapters
    for (@import("tier2.zig").model.layers) |l| {
        for ([_]?llm_mod.Tensor{ l.wq, l.wk, l.wv, l.wo, l.shortconv_in, l.shortconv_out, l.w_gate, l.w_up, l.w_down }) |ot| if (ot) |t| {
            h = h *% 31 +% (if (t.lora) |lp| @intFromPtr(lp) else 0);
        };
    }
    return h;
}

fn chatReset(ids: []const u32) ?usize {
    if (!gx.ready or up_n == 0 or !tk_ready or ids.len == 0) return null;
    const dev = chat_dev;
    if (tkLoraPrepare(dev) != null) return null; // a newly bound adapter uploads here
    const cached = pc_len;
    if (!tkResetSeq(dev)) return null;
    const tier2 = @import("tier2.zig");
    const pc = &tier2.prompt_cache;
    const sig = loraSig();
    pc_target = 0;
    const p = if (pc.valid) pc.token_count else 0;
    if (p == 0 or p >= ids.len or p > pc_ids.len or !std.mem.eql(u32, ids[0..p], pc.token_ids[0..p])) return 0;
    if (cached == p and pc_sig == sig and std.mem.eql(u32, ids[0..p], pc_ids[0..p])) {
        pc_len = cached;
        @memcpy(tkF(TA.SCST, pc_scst.len), &pc_scst);
        for (tkF(TA.BIAS, p)) |*b| b.* = 0;
        @memcpy(seq_ids[0..p], ids[0..p]);
        pc_hits += 1;
        return p;
    }
    pc_len = 0; // rebuild during this sequence
    pc_target = p;
    pc_sig = sig;
    @memcpy(pc_ids[0..p], ids[0..p]);
    return 0;
}

/// One token through the GPU path with whatever the CPU path has bound: LoRA per tensor, membrane unless bypassed.
fn chatForward(tok: u32, pos: u32, want_logits: bool) ?[]f32 {
    if (pos >= TK_CTX) return null;
    if (gpu_busy.swap(true, .acquire)) return null;
    defer gpu_busy.store(false, .release);
    const m = &@import("tier2.zig").model;
    const reese = llm_mod.reese_lfm;
    const dev = chat_dev; // probeAny() rescans PCI (~8 ms): resolved once in chat()
    tk_lora = true;
    tk_no_head = true;
    tk_fixed = false;
    defer {
        tk_lora = false;
        tk_no_head = false;
    }
    const c0 = cpuidRdtsc();
    if (pos > 0 and ct_last != 0) {
        ct_gap +%= c0 -% ct_last;
        ct_ngap += 1;
    }
    defer {
        ct_last = cpuidRdtsc();
        ct_fwd +%= ct_last -% c0;
    }
    tkInputs(tok, pos);
    seq_ids[pos] = tok;
    tk_emit = .{};
    tkEmitLayers(&tk_emit, pos, m.layers.len, false);
    if (tk_emit.fail) return null;
    const c1 = cpuidRdtsc();
    ct_build +%= c1 -% c0;
    _ = tkSubmit(dev, &tk_emit.b) orelse return null;
    ct_sub +%= cpuidRdtsc() -% c1;
    ct_n += 1;
    if (pc_target > 0 and pos + 1 == pc_target) {
        @memcpy(&pc_scst, tkF(TA.SCST, pc_scst.len));
        pc_len = pc_target;
    }
    if (!want_logits) return tkF(TA.LOGITS, 0);
    if (m.cfg.is_lfm and !reese.bypass) {
        reese.ensureInit();
        const x = tkF(TA.X, 2048);
        reese.global_reese.plasticity.forwardAdd(x, x);
    }
    tk_emit = .{};
    tkEmitHead(&tk_emit);
    const c2 = cpuidRdtsc();
    _ = tkSubmit(dev, &tk_emit.b) orelse return null;
    ct_head +%= cpuidRdtsc() -% c2;
    chat_tokens += 1;
    // Sampling makes several passes over the logits: give it a cached copy (gsys is uncached for the CPU).
    const vocab: usize = @intCast(m.output.ne1);
    const c3 = cpuidRdtsc();
    @memcpy(chat_logits[0..vocab], tkF(TA.LOGITS, vocab));
    ct_copy +%= cpuidRdtsc() -% c3;
    return chat_logits[0..vocab];
}
var chat_tokens: u64 = 0;
var chat_dev: volta.VoltaDevice = undefined;
var chat_logits: [128000]f32 = undefined;
var ct_copy: u64 = 0;
var ct_last: u64 = 0;
var ct_gap: u64 = 0; // TSC cycles between forwards (tier2 sampling, emit, yield)
var ct_ngap: u64 = 0;
var ct_fwd: u64 = 0; // TSC cycles: whole forward, emit/build, layer submit+wait, head submit+wait
var ct_build: u64 = 0;
var ct_sub: u64 = 0;
var ct_head: u64 = 0;
var ct_n: u64 = 0;

/// POST /api/nv/chat {"on":1|0}: route tier2.generate (chat / kaos_generate) through the GPU path.
pub fn chat(dev: volta.VoltaDevice, body: []const u8, w: anytype) !void {
    const tier2 = @import("tier2.zig");
    const on = (jsonU32(body, "\"on\":") orelse 1) != 0;
    if (on) {
        if (up_n == 0) return w.writeAll("{\"status\":\"error\",\"message\":\"POST /api/nv/upload first\"}");
        if (!tier2.ready or tier2.forward_active != 0) return w.writeAll("{\"status\":\"busy\"}");
        if (tkUnsupported()) |u| return w.print("{{\"status\":\"unsupported\",\"why\":\"{s}\"}}", .{u});
        if (tkPrepare(dev)) |msg| return w.print("{{\"status\":\"error\",\"message\":\"{s}\"}}", .{msg});
        if (tkLoraPrepare(dev)) |msg| return w.print("{{\"status\":\"error\",\"message\":\"{s}\"}}", .{msg});
        chat_dev = dev;
        tier2.gpu_decoder = .{ .reset = &chatReset, .forward = &chatForward, .ctx = TK_CTX };
    } else tier2.gpu_decoder = null;
    try w.print("{{\"gpu_chat\":{},\"ctx\":{d},\"lora_pairs\":{d},\"generations\":{d},\"failures\":{d},\"tokens\":{d},\"prefix_hits\":{d},\"prefix_len\":{d},\"per_fwd_us\":{{\"n\":{d},\"total\":{d},\"build\":{d},\"layers_gpu\":{d},\"head_gpu\":{d},\"logit_copy\":{d},\"between\":{d}}},\"status\":\"ok\"}}", .{ tier2.gpu_decoder != null, TK_CTX, lora_n, tier2.gpu_generations, tier2.gpu_failures, chat_tokens, pc_hits, pc_len, ct_n, ct_fwd / @max(ct_n, 1) / 2500, ct_build / @max(ct_n, 1) / 2500, ct_sub / @max(ct_n, 1) / 2500, ct_head / @max(chat_tokens, 1) / 2500, ct_copy / @max(chat_tokens, 1) / 2500, ct_gap / @max(ct_ngap, 1) / 2500 });
}
