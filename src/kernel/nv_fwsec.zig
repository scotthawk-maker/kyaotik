//! Turing GSP bring-up, day 1: read-only VBIOS walk to the FWSEC ucode descriptor.
//! Follows nouveau nvkm/subdev/bios/pmu.c (BIT 'p' falcon table) and nvkm/subdev/gsp/fwsec.c (desc v2/v3).
//! Reads the NV_PROM window only. Writes no GPU register.

const std = @import("std");
const volta = @import("volta.zig");
const acr = @import("acr.zig");

pub const FWSEC_TYPE: u8 = 0x85;

pub fn report(dev: volta.VoltaDevice, w: anytype) !void {
    if (!dev.found) return w.writeAll("{\"status\":\"error\",\"message\":\"no NVIDIA display device\"}");
    try w.print("{{\"status\":\"ok\",\"device_id\":\"0x{x:0>4}\",\"boot0\":\"0x{x:0>8}\",\"images\":[", .{ dev.device_id, dev.rd(0) });

    // PCI expansion ROM image chain (same walk as VoltaDevice.scanBiosImages, listed for the record).
    var base: u32 = 0;
    var n: u32 = 0;
    while (base < 0x100000 and n < 8) : (n += 1) {
        const sig = dev.readRomU16(base);
        if (sig != 0xAA55 and sig != 0xBB77 and sig != 0x4E56) break;
        const pcir = base + dev.readRomU16(base + 0x18);
        const hdr = dev.readRomU16(pcir + 0x0A);
        var sz = @as(u32, dev.readRomU16(pcir + 0x10)) * 512;
        const typ = dev.readRomByte(pcir + 0x14);
        var last = (dev.readRomByte(pcir + 0x15) & 0x80) != 0;
        if (typ != 0x70) {
            const npde = (pcir + hdr + 0x0F) & ~@as(u32, 0x0F);
            if (dev.readRomDword(npde) == 0x4544504E) {
                sz = @as(u32, dev.readRomU16(npde + 0x08)) * 512;
                last = (dev.readRomByte(npde + 0x0A) & 0x80) != 0;
            }
        }
        if (n > 0) try w.writeAll(",");
        try w.print("{{\"base\":\"0x{x}\",\"size\":\"0x{x}\",\"type\":\"0x{x:0>2}\",\"sig\":\"0x{x:0>4}\"}}", .{ base, sz, typ, sig });
        if (last or sz == 0) break;
        base += sz;
    }
    try w.writeAll("]");

    const imgs = dev.scanBiosImages();
    try w.print(",\"image0_size\":\"0x{x}\",\"imaged_addr\":\"0x{x}\"", .{ imgs.image0_size, imgs.imaged_addr });

    const bit = dev.findBitTable() orelse return w.writeAll(",\"error\":\"BIT table not found\"}");
    const p = dev.findBitEntry(bit, 'p') orelse return w.writeAll(",\"error\":\"BIT 'p' entry not found\"}");
    try w.print(",\"bit\":\"0x{x}\",\"bit_p\":{{\"ver\":{d},\"len\":{d},\"offset\":\"0x{x}\"}}", .{ bit.offset, p.ver, p.len, p.offset });
    if (p.ver != 2 or p.len < 4) return w.writeAll(",\"error\":\"unexpected BIT 'p' version\"}");

    const tbl = dev.romRd32(p.offset, imgs);
    const t_hdr = dev.romRd08(tbl + 1, imgs);
    const t_len = dev.romRd08(tbl + 2, imgs);
    const t_cnt = dev.romRd08(tbl + 3, imgs);
    try w.print(",\"pmu_table\":{{\"addr\":\"0x{x}\",\"ver\":{d},\"hdr\":{d},\"len\":{d},\"cnt\":{d},\"entries\":[", .{ tbl, dev.romRd08(tbl, imgs), t_hdr, t_len, t_cnt });

    var desc_addr: u32 = 0;
    var i: u32 = 0;
    while (i < t_cnt and i < 32) : (i += 1) {
        const e = tbl + t_hdr + i * t_len;
        const typ = dev.romRd08(e, imgs);
        const data = dev.romRd32(e + 2, imgs);
        if (i > 0) try w.writeAll(",");
        try w.print("{{\"type\":\"0x{x:0>2}\",\"data\":\"0x{x}\"}}", .{ typ, data });
        if (typ == FWSEC_TYPE and data != 0 and desc_addr == 0) desc_addr = data;
    }
    try w.writeAll("]}");
    if (desc_addr == 0) return w.writeAll(",\"error\":\"no FWSEC (type 0x85) entry\"}");

    const d0 = dev.romRd32(desc_addr, imgs);
    const ver = (d0 >> 8) & 0xff;
    try w.print(",\"fwsec_desc\":{{\"addr\":\"0x{x}\",\"hdr\":\"0x{x:0>8}\",\"valid\":{},\"version\":{d},\"size\":{d}", .{ desc_addr, d0, d0 & 1 != 0, ver, d0 >> 16 });
    const names_v2 = [_][]const u8{ "StoredSize", "UncompressedSize", "VirtualEntry", "InterfaceOffset", "IMEMPhysBase", "IMEMLoadSize", "IMEMVirtBase", "IMEMSecBase", "IMEMSecSize", "DMEMOffset", "DMEMPhysBase", "DMEMLoadSize", "altIMEMLoadSize", "altDMEMLoadSize" };
    const names_v3 = [_][]const u8{ "StoredSize", "PKCDataOffset", "InterfaceOffset", "IMEMPhysBase", "IMEMLoadSize", "IMEMVirtBase", "DMEMPhysBase", "DMEMLoadSize" };
    const names: []const []const u8 = if (ver == 2) &names_v2 else if (ver == 3) &names_v3 else &.{};
    for (names, 0..) |name, k| try w.print(",\"{s}\":\"0x{x}\"", .{ name, dev.romRd32(desc_addr + 4 + @as(u32, @intCast(k)) * 4, imgs) });
    if (ver == 3) {
        const x = desc_addr + 4 + 8 * 4;
        try w.print(",\"EngineIdMask\":\"0x{x}\",\"UcodeId\":{d},\"SignatureCount\":{d},\"SignatureVersions\":\"0x{x}\"", .{ dev.romRd16(x, imgs), dev.romRd08(x + 2, imgs), dev.romRd08(x + 3, imgs), dev.romRd16(x + 4, imgs) });
    }
    try w.writeAll("}}");
}

// ---------------------------------------------------------------------------
// Day 2: FWSEC-FRTS on the GSP falcon (nouveau gsp/fwsec.c v2 path + gsp/tu102.c + falcon/gm200.c).
// ---------------------------------------------------------------------------

const GSP: usize = 0x110000; // Turing GSP falcon base
// VRAM staging area for the FWSEC image. After GFW boot, PRAMIN answers only below 128 MB and near the top
// of VRAM on this TU106 (0x10000000 and up read 0xbad0ac.., /api/nv/vram scan 2026-11-29), so stage at 64 MB.
const STAGE: u64 = 0x4000000;
const FW_BL = @embedFile("../firmware/tu102/acr/bl.bin"); // linux-firmware nvidia/tu102/acr/bl.bin
const CMD_FRTS: u32 = 0x15;
const MAX_IMG: usize = 0x10000;
var img_buf: [MAX_IMG]u8 align(4) = undefined;

const Fwsec = struct {
    imgs: volta.VoltaDevice.BiosImages,
    desc_addr: u32,
    hdr_size: u32,
    iface_off: u32,
    imem_phys: u32,
    imem_load: u32,
    imem_sec_base: u32,
    imem_sec_size: u32,
    dmem_off: u32,
    dmem_load: u32,
};

fn descField(dev: volta.VoltaDevice, d: u32, imgs: volta.VoltaDevice.BiosImages, k: u32) u32 {
    return dev.romRd32(d + 4 + k * 4, imgs); // v2 fields after Hdr: 0 StoredSize .. 13 altDMEMLoadSize
}

fn findFwsec(dev: volta.VoltaDevice) ?Fwsec {
    const imgs = dev.scanBiosImages();
    const bit = dev.findBitTable() orelse return null;
    const p = dev.findBitEntry(bit, 'p') orelse return null;
    if (p.ver != 2 or p.len < 4) return null;
    const tbl = dev.romRd32(p.offset, imgs);
    const t_hdr = dev.romRd08(tbl + 1, imgs);
    const t_len = dev.romRd08(tbl + 2, imgs);
    const t_cnt = dev.romRd08(tbl + 3, imgs);
    var i: u32 = 0;
    while (i < t_cnt) : (i += 1) {
        const e = tbl + t_hdr + i * t_len;
        if (dev.romRd08(e, imgs) != FWSEC_TYPE) continue;
        const d = dev.romRd32(e + 2, imgs);
        if (d == 0) continue;
        const h = dev.romRd32(d, imgs);
        if (h & 1 == 0 or (h >> 8) & 0xff != 2) return null; // v2 only (Turing)
        return .{
            .imgs = imgs,
            .desc_addr = d,
            .hdr_size = h >> 16,
            .iface_off = descField(dev, d, imgs, 3),
            .imem_phys = descField(dev, d, imgs, 4),
            .imem_load = descField(dev, d, imgs, 5),
            .imem_sec_base = descField(dev, d, imgs, 7),
            .imem_sec_size = descField(dev, d, imgs, 8),
            .dmem_off = descField(dev, d, imgs, 9),
            .dmem_load = descField(dev, d, imgs, 11),
        };
    }
    return null;
}

fn rd32(b: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, b[off..][0..4], .little);
}

fn wr32(b: []u8, off: usize, v: u32) void {
    std.mem.writeInt(u32, b[off..][0..4], v, .little);
}

fn fbSizeBytes(dev: volta.VoltaDevice) u64 {
    const r = dev.rd(0x100ce0);
    var sz: u64 = @as(u64, (r >> 4) & 0x3f) << @intCast((r & 0xf) + 20);
    if (r & 0x40000000 != 0) sz = sz / 16 * 15;
    return sz;
}

/// tu102_gsp_vga_workspace_addr
fn vgaWorkspace(dev: volta.VoltaDevice, fb: u64) u64 {
    const base = fb - 0x100000;
    const r = dev.rd(0x625f04);
    if (r & 0x8 == 0) return base;
    const a = @as(u64, r & 0xffffff00) << 8;
    return if (a < base) fb - 0x20000 else a;
}

/// PRAMIN window writes. nouveau: 0x1700 = VRAM address >> 16 (target VRAM).
fn vramWrite(dev: volta.VoltaDevice, addr: u64, bytes: []const u8) void {
    var win: u64 = ~@as(u64, 0);
    var off: usize = 0;
    while (off < bytes.len) : (off += 4) {
        const a = addr + off;
        if (a & ~@as(u64, 0xffff) != win) {
            win = a & ~@as(u64, 0xffff);
            dev.wr(volta.NV_PBUS_BAR0_WINDOW, @truncate(win >> 16));
            _ = dev.rd(volta.NV_PBUS_BAR0_WINDOW);
        }
        dev.wr(volta.PRAMIN_BASE + @as(usize, @truncate(a & 0xffff)), rd32(bytes, off));
    }
}

fn vramRead(dev: volta.VoltaDevice, addr: u64) u32 {
    dev.wr(volta.NV_PBUS_BAR0_WINDOW, @truncate(addr >> 16));
    _ = dev.rd(volta.NV_PBUS_BAR0_WINDOW);
    return dev.rd(volta.PRAMIN_BASE + @as(usize, @truncate(addr & 0xffff)));
}

/// GET /api/nv/vram: PRAMIN diagnostics. Writes test patterns only at STAGE (VRAM 256 MB) and STAGE + 0x40.
pub fn vramProbe(dev: volta.VoltaDevice, w: anytype) !void {
    if (!dev.found) return w.writeAll("{\"status\":\"error\",\"message\":\"no NVIDIA display device\"}");
    const w0 = dev.rd(volta.NV_PBUS_BAR0_WINDOW);
    const before = vramRead(dev, STAGE);
    const r1700 = dev.rd(volta.NV_PBUS_BAR0_WINDOW);
    dev.wr(volta.PRAMIN_BASE, 0xA5A55A5A);
    dev.wr(volta.PRAMIN_BASE + 0x40, 0x12345678);
    const a = dev.rd(volta.PRAMIN_BASE);
    const b = dev.rd(volta.PRAMIN_BASE + 0x40);
    dev.wr(volta.NV_PBUS_BAR0_WINDOW, 0);
    const z = dev.rd(volta.PRAMIN_BASE);
    const again = vramRead(dev, STAGE);
    // Read-only scan: which VRAM addresses answer through PRAMIN (no writes).
    const scan = [_]u64{ 0, 0x100000, 0x1000000, 0x4000000, 0x8000000, 0x10000000, 0x40000000, 0x100000000, 0x17fe00000, 0x17ff00000, 0x17ffe0000 };
    try w.writeAll("{\"scan\":[");
    for (scan, 0..) |sa, i| {
        if (i > 0) try w.writeAll(",");
        try w.print("[\"0x{x}\",\"0x{x:0>8}\"]", .{ sa, vramRead(dev, sa) });
    }
    // nova-core gfw_boot: NV_PGC6_AON_SECURE_SCRATCH_GROUP_05 progress (0x118234 bits 7:0 == 0xff), priv mask 0x118128.
    try w.print("],\"gfw_boot_118234\":\"0x{x:0>8}\",\"gfw_mask_118128\":\"0x{x:0>8}\",", .{ dev.rd(0x118234), dev.rd(0x118128) });
    dev.wr(volta.NV_PBUS_BAR0_WINDOW, w0);
    try w.print("\"status\":\"ok\",\"win_orig\":\"0x{x:0>8}\",\"win_set\":\"0x{x:0>8}\",\"before\":\"0x{x:0>8}\",\"read_a\":\"0x{x:0>8}\",\"read_b\":\"0x{x:0>8}\",\"vram0\":\"0x{x:0>8}\",\"reread\":\"0x{x:0>8}\",\"pfb_100c80\":\"0x{x:0>8}\",\"pmc_enable\":\"0x{x:0>8}\"}}", .{ w0, r1700, before, a, b, z, again, dev.rd(0x100c80), dev.rd(0x000200) });
}

fn waitBits(dev: volta.VoltaDevice, reg: usize, mask: u32, want: u32, ms: u32) bool {
    var t: u32 = 0;
    while (t < ms * 10) : (t += 1) {
        if (dev.rd(reg) & mask == want) return true;
        volta.stallMicroseconds(100);
    }
    return false;
}

/// POST /api/nv/frts. run=false: parse, patch and report only (no GPU writes). run=true: execute FWSEC-FRTS.
pub fn runFrts(dev: volta.VoltaDevice, run: bool, w: anytype) !void {
    if (!dev.found) return w.writeAll("{\"status\":\"error\",\"message\":\"no NVIDIA display device\"}");
    const wpr_lo0 = dev.rd(0x1fa824);
    const wpr_hi0 = dev.rd(0x1fa828);
    const fb = fbSizeBytes(dev);
    const vga = vgaWorkspace(dev, fb);
    const frts_size: u64 = 0x100000;
    const frts_addr = (vga & ~@as(u64, 0x1ffff)) - frts_size;
    try w.print("{{\"run\":{},\"fb\":\"0x{x}\",\"r625f04\":\"0x{x:0>8}\",\"vga_ws\":\"0x{x}\",\"frts_addr\":\"0x{x}\",\"wpr2_before\":[\"0x{x:0>8}\",\"0x{x:0>8}\"]", .{ run, fb, dev.rd(0x625f04), vga, frts_addr, wpr_lo0, wpr_hi0 });

    const f = findFwsec(dev) orelse return w.writeAll(",\"status\":\"error\",\"message\":\"FWSEC v2 descriptor not found\"}");
    const size = f.dmem_off + f.dmem_load;
    if (size > MAX_IMG or f.imem_load + f.dmem_load != size) return w.writeAll(",\"status\":\"error\",\"message\":\"unexpected FWSEC layout\"}");
    const img = img_buf[0..size];
    for (img, 0..) |*b, k| b.* = dev.romRd08(f.desc_addr + f.hdr_size + @as(u32, @intCast(k)), f.imgs);

    // nvkm_gsp_fwsec_patch: appif v1 -> DMEMMAPPER (id 4) -> init_cmd + FRTS command buffer.
    const dmem = img[f.dmem_off..];
    const ai = f.iface_off;
    if (dmem[ai] != 1) return w.writeAll(",\"status\":\"error\",\"message\":\"appif header version != 1\"}");
    var mapper: ?u32 = null;
    var e: u32 = 0;
    while (e < dmem[ai + 3]) : (e += 1) {
        const ent = ai + dmem[ai + 1] + e * dmem[ai + 2];
        if (rd32(dmem, ent) == 4) mapper = rd32(dmem, ent + 4);
    }
    const m = mapper orelse return w.writeAll(",\"status\":\"error\",\"message\":\"no DMEMMAPPER entry\"}");
    const sig = rd32(dmem, m);
    const cmd_in = rd32(dmem, m + 0x08);
    try w.print(",\"mapper\":\"0x{x}\",\"mapper_sig\":\"0x{x:0>8}\",\"cmd_in\":\"0x{x}\",\"cmd_in_size\":\"0x{x}\",\"init_cmd_old\":\"0x{x}\"", .{ m, sig, cmd_in, rd32(dmem, m + 0x0c), rd32(dmem, m + 0x2c) });
    if (sig != 0x50414D44) return w.writeAll(",\"status\":\"error\",\"message\":\"DMEMMAPPER signature is not DMAP\"}");
    if (cmd_in + 44 > f.dmem_load) return w.writeAll(",\"status\":\"error\",\"message\":\"command buffer outside DMEM image\"}");
    wr32(dmem, m + 0x2c, CMD_FRTS);
    // read_vbios {ver 1, hdr 24, addr u64 0, size 0, flags 2} + frts_region {ver 1, hdr 20, addr>>12, size>>12, type FB=2}
    const cmd = [_]u32{ 1, 24, 0, 0, 0, 2, 1, 20, @truncate(frts_addr >> 12), @truncate(frts_size >> 12), 2 };
    for (cmd, 0..) |v, k| wr32(dmem, cmd_in + k * 4, v);

    // Bootloader: nvfw_bin_hdr {magic, ver, size, header_offset, data_offset, data_size} + nvfw_bl_desc.
    const bl_hdr_off = rd32(FW_BL, 12);
    const bl_data_off = rd32(FW_BL, 16);
    const start_tag = rd32(FW_BL, bl_hdr_off);
    const bl_code_off = rd32(FW_BL, bl_hdr_off + 8);
    const bl_code_size = rd32(FW_BL, bl_hdr_off + 12);
    const boot_addr = start_tag << 8;
    const bl_code = FW_BL[bl_data_off + bl_code_off ..][0..bl_code_size];
    const bl_pad = (bl_code_size + 0xff) & ~@as(u32, 0xff);
    const hwcfg = dev.rd(GSP + 0x108);
    const code_limit = (hwcfg & 0x1ff) << 8;
    try w.print(",\"bl\":{{\"magic\":\"0x{x}\",\"start_tag\":\"0x{x}\",\"code_size\":\"0x{x}\"}},\"gsp_hwcfg\":\"0x{x:0>8}\",\"code_limit\":\"0x{x}\",\"gsp_cpuctl\":\"0x{x:0>8}\"", .{ rd32(FW_BL, 0), start_tag, bl_code_size, hwcfg, code_limit, dev.rd(GSP + 0x100) });
    if (rd32(FW_BL, 0) != 0x10de or code_limit < bl_pad) return w.writeAll(",\"status\":\"error\",\"message\":\"bad bootloader or IMEM size\"}");
    // Reset state is lo = 0x1ffffe00, hi = 0 (empty). nova-core treats a non-zero hi bound as "WPR2 already up".
    if (wpr_hi0 != 0) return w.writeAll(",\"status\":\"error\",\"message\":\"WPR2 already set; FRTS refuses. Power-cycle first.\"}");
    if (!run) return w.writeAll(",\"status\":\"dry_run_ok\"}");

    // Stage the patched image in VRAM and verify it.
    vramWrite(dev, STAGE, img);
    const ok_stage = vramRead(dev, STAGE) == rd32(img, 0) and vramRead(dev, STAGE + f.dmem_off + cmd_in) == 1;
    dev.wr(volta.NV_PBUS_BAR0_WINDOW, 0);
    try w.print(",\"stage_verified\":{}", .{ok_stage});
    if (!ok_stage) return w.writeAll(",\"status\":\"error\",\"message\":\"VRAM staging readback mismatch\"}");

    // gm200_flcn_disable + gp102_flcn_reset_eng + gm200_flcn_enable
    dev.wr(GSP + 0x048, dev.rd(GSP + 0x048) & ~@as(u32, 3));
    dev.wr(GSP + 0x014, 0xffffffff);
    dev.wr(GSP + 0x3c0, dev.rd(GSP + 0x3c0) | 1);
    volta.stallMicroseconds(10);
    dev.wr(GSP + 0x3c0, dev.rd(GSP + 0x3c0) & ~@as(u32, 1));
    const scrubbed = waitBits(dev, GSP + 0x10c, 0x6, 0, 10);
    dev.wr(GSP + 0x084, dev.rd(0));

    // gm200_flcn_fw_load (no bind): physical DMA, then the BL into the top of IMEM with tag boot_addr >> 8.
    dev.wr(GSP + 0x624, dev.rd(GSP + 0x624) | 0x80);
    dev.wr(GSP + 0x10c, 0);
    const imem_at = code_limit - bl_pad;
    dev.wr(GSP + 0x180, (1 << 24) | imem_at);
    var k: u32 = 0;
    var tag = boot_addr >> 8;
    while (k < bl_pad) : (k += 4) {
        if (k & 0xff == 0) {
            dev.wr(GSP + 0x188, tag);
            tag += 1;
        }
        dev.wr(GSP + 0x184, if (k < bl_code_size) rd32(bl_code, k) else 0);
    }

    // tu102_gsp_fwsec_load_bld, image in VRAM: ctx_dma PHYS_VID (2) and 0x608 = physical local FB (4).
    var desc = acr.FlcnBlDmemDescV2{
        .ctx_dma = 2,
        .non_sec_code_off = f.imem_phys,
        .non_sec_code_size = f.imem_load - f.imem_sec_size,
        .sec_code_off = f.imem_sec_base,
        .sec_code_size = f.imem_sec_size,
        .code_entry_point = 0,
        .data_size = f.dmem_load,
    };
    desc.setCodeDmaBase(STAGE);
    desc.setDataDmaBase(STAGE + f.dmem_off);
    dev.wr(GSP + 0x608, (dev.rd(GSP + 0x608) & ~@as(u32, 7)) | 4);
    dev.wr(GSP + 0x1c0, (1 << 24) | 0);
    for (std.mem.bytesAsSlice(u32, std.mem.asBytes(&desc))) |dw| dev.wr(GSP + 0x1c4, dw);

    // gm200_flcn_fw_boot: mbox0 = 0, bootvec, start, wait up to 2 s for halt.
    dev.wr(GSP + 0x040, 0);
    dev.wr(GSP + 0x104, boot_addr);
    dev.wr(GSP + 0x100, 2);
    const halted = waitBits(dev, GSP + 0x100, 0x10, 0x10, 2000);
    const mbox0 = dev.rd(GSP + 0x040);
    const scratch = dev.rd(0x001438);
    const lo = dev.rd(0x1fa824);
    const hi = dev.rd(0x1fa828);
    const pass = halted and mbox0 == 0 and (scratch >> 16) == 0 and hi != 0;
    try w.print(",\"scrubbed\":{},\"imem_at\":\"0x{x}\",\"halted\":{},\"cpuctl\":\"0x{x:0>8}\",\"mbox0\":\"0x{x:0>8}\",\"mbox1\":\"0x{x:0>8}\",\"scratch_0e\":\"0x{x:0>8}\",\"wpr2_after\":[\"0x{x:0>8}\",\"0x{x:0>8}\"],\"wpr2_lo_addr\":\"0x{x}\",\"wpr2_hi_addr\":\"0x{x}\",\"status\":\"{s}\"}}", .{ scrubbed, imem_at, halted, dev.rd(GSP + 0x100), mbox0, dev.rd(GSP + 0x044), scratch, lo, hi, @as(u64, lo & 0xfffffff0) << 8, @as(u64, hi & 0xfffffff0) << 8, if (pass) "PASS" else "FAIL" });
}
