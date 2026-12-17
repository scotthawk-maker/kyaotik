//! Kyaotik Bare-Metal NVIDIA Volta GV100 Authenticated Code Reset (ACR) Engine
//!
//! Pure Ring-0 SEC2 Falcon Bootloader, WPR (Write-Protected Region) Builder,
//! and FECS / GPCCS Firmware Authenticator for NVIDIA CMP 100-210 (Volta sm_70).
//!
//! Enables hardware compute (VOLTA_COMPUTE_A / 0xC3C0) without Linux, Nouveau,
//! or NVIDIA proprietary kernel modules.

const std = @import("std");
const volta = @import("volta.zig");
const gpfifo = @import("gpfifo.zig");

// Embedded GV100 Official Signed Microcode Blobs
pub const FW_ACR_BL = @embedFile("../firmware/gv100/acr/bl.bin");
pub const FW_ACR_UCODE = @embedFile("../firmware/gv100/acr/ucode_load.bin");
pub const FW_SEC2_DESC = @embedFile("../firmware/gv100/sec2/desc.bin");
pub const FW_SEC2_IMG = @embedFile("../firmware/gv100/sec2/image.bin");
pub const FW_SEC2_SIG = @embedFile("../firmware/gv100/sec2/sig.bin");
pub const FW_FECS_BL = @embedFile("../firmware/gv100/gr/fecs_bl.bin");
pub const FW_FECS_INST = @embedFile("../firmware/gv100/gr/fecs_inst.bin");
pub const FW_FECS_DATA = @embedFile("../firmware/gv100/gr/fecs_data.bin");
pub const FW_FECS_SIG = @embedFile("../firmware/gv100/gr/fecs_sig.bin");
pub const FW_GPCCS_BL = @embedFile("../firmware/gv100/gr/gpccs_bl.bin");
pub const FW_GPCCS_INST = @embedFile("../firmware/gv100/gr/gpccs_inst.bin");
pub const FW_GPCCS_DATA = @embedFile("../firmware/gv100/gr/gpccs_data.bin");
pub const FW_GPCCS_SIG = @embedFile("../firmware/gv100/gr/gpccs_sig.bin");

// VRAM Address Map for ACR & WPR:
// ACR_UCODE_BASE (24MB) and SHADOW_START (25MB) reside inside the 64MB BAR1 aperture for reliable direct staging.
// WPR_START (514MB) and WPR_END (515MB) reside strictly above 384MB (0x18000000) to satisfy SEC2 ACR HW check.
pub const ACR_UCODE_BASE: u64 = 0x01800000; // 24MB in physical VRAM (inside BAR1 64MB)
pub const SHADOW_START: u64 = 0x01900000; // 25MB in physical VRAM (inside BAR1 64MB)
pub const WPR_START: u64 = 0x20200000; // 514MB in physical VRAM (1MB active WPR base)
pub const WPR_END: u64 = 0x20300000; // 515MB in physical VRAM (active WPR limit)

// SEC2 Falcon Registers (BAR0 + 0x087000)
pub const SEC2_BASE: usize = 0x087000;
pub const SEC2_INTR: usize = SEC2_BASE + 0x008;
pub const SEC2_MAILBOX0: usize = SEC2_BASE + 0x040;
pub const SEC2_MAILBOX1: usize = SEC2_BASE + 0x044;
pub const SEC2_CPUCTL: usize = SEC2_BASE + 0x100;
pub const SEC2_BOOTVEC: usize = SEC2_BASE + 0x104;
pub const SEC2_HWCFG: usize = SEC2_BASE + 0x108;
pub const SEC2_STATUS: usize = SEC2_BASE + 0x10C;
pub const SEC2_TRACEPC: usize = SEC2_BASE + 0x14C;
pub const SEC2_IMEMC: usize = SEC2_BASE + 0x180;
pub const SEC2_IMEMD: usize = SEC2_BASE + 0x184;
pub const SEC2_IMEMT: usize = SEC2_BASE + 0x188;
pub const SEC2_DMEMC: usize = SEC2_BASE + 0x1C0;
pub const SEC2_DMEMD: usize = SEC2_BASE + 0x1C4;
pub const SEC2_SCTL: usize = SEC2_BASE + 0x240;
pub const SEC2_RESET: usize = SEC2_BASE + 0x3C0;
pub const SEC2_EMEMC: usize = SEC2_BASE + 0xAC0;
pub const SEC2_EMEMD: usize = SEC2_BASE + 0xAC4;

// Falcon IDs matching Nouveau / NVIDIA OpenRM
pub const FALCON_ID_PMU: u32 = 0;
pub const FALCON_ID_FECS: u32 = 2;
pub const FALCON_ID_GPCCS: u32 = 3;
pub const FALCON_ID_SEC2: u32 = 7;
pub const FALCON_ID_INVALID: u32 = 0xFFFFFFFF;

pub const WPR_HEADER_STATUS_NONE: u32 = 0;
pub const WPR_HEADER_STATUS_COPY: u32 = 1;
pub const WPR_HEADER_STATUS_DONE: u32 = 4;

/// WPR Header matching struct wpr_header_v1
pub const WprHeaderV1 = extern struct {
    falcon_id: u32,
    lsb_offset: u32,
    bootstrap_owner: u32,
    lazy_bootstrap: u32,
    bin_version: u32,
    status: u32,
};

/// LSB Header Tail matching struct lsb_header_tail
pub const LsbHeaderTail = extern struct {
    ucode_off: u32,
    ucode_size: u32,
    data_size: u32,
    bl_code_size: u32,
    bl_imem_off: u32,
    bl_data_off: u32,
    bl_data_size: u32,
    app_code_off: u32,
    app_code_size: u32,
    app_data_off: u32,
    app_data_size: u32,
    flags: u32,
};

/// LSB Header v1 (Signature + Tail)
pub const LsbHeaderV1 = extern struct {
    signature: [192]u8, // struct lsf_signature_v1 (192 bytes)
    tail: LsbHeaderTail, // 48 bytes
};

/// Falcon Bootloader DMEM Descriptor v2 (strictly 4-byte packed matching NVIDIA HW & Nouveau __packed)
pub const FlcnBlDmemDescV2 = extern struct {
    reserved: [4]u32 = [_]u32{0} ** 4,
    signature: [4]u32 = [_]u32{0} ** 4,
    ctx_dma: u32 = 0,
    code_dma_base_lo: u32 = 0,
    code_dma_base_hi: u32 = 0,
    non_sec_code_off: u32 = 0,
    non_sec_code_size: u32 = 0,
    sec_code_off: u32 = 0,
    sec_code_size: u32 = 0,
    code_entry_point: u32 = 0,
    data_dma_base_lo: u32 = 0,
    data_dma_base_hi: u32 = 0,
    data_size: u32 = 0,
    argc: u32 = 0,
    argv: u32 = 0,

    pub fn setCodeDmaBase(self: *FlcnBlDmemDescV2, addr: u64) void {
        self.code_dma_base_lo = @truncate(addr);
        self.code_dma_base_hi = @truncate(addr >> 32);
    }

    pub fn setDataDmaBase(self: *FlcnBlDmemDescV2, addr: u64) void {
        self.data_dma_base_lo = @truncate(addr);
        self.data_dma_base_hi = @truncate(addr >> 32);
    }
};

/// Region properties inside FlcnAcrDescV1
pub const RegionProp = extern struct {
    start_addr: u32 = 0,
    end_addr: u32 = 0,
    region_id: u32 = 0,
    read_mask: u32 = 0,
    write_mask: u32 = 0,
    client_mask: u32 = 0,
    shadow_mem_start_addr: u32 = 0,
};

/// ACR Descriptor v1 matching struct flcn_acr_desc_v1 in Nouveau
pub const FlcnAcrDescV1 = extern struct {
    reserved_dmem: [512]u8 = [_]u8{0} ** 512,
    signatures: [4]u32 = [_]u32{0} ** 4,
    wpr_region_id: u32 = 1,
    wpr_offset: u32 = 0,
    mmu_memory_range: u32 = 0,
    no_regions: u32 = 2,
    region_props: [2]RegionProp = [_]RegionProp{ .{}, .{} },
    ucode_blob_size: u32 = 0,
    ucode_blob_base: u64 = 0,
    vpr_enabled: u32 = 0,
    vpr_start: u32 = 0,
    vpr_end: u32 = 0,
    hdcp_policies: u32 = 0,
};

/// Static staging buffers in BSS to prevent dynamic allocation
var wpr_staging_buffer: [262144]u8 align(4096) = [_]u8{0} ** 262144;
var ucode_load_buffer: [32768]u8 align(4096) = [_]u8{0} ** 32768;

/// Helper to align an integer up to boundary `a`
inline fn alignUp(val: usize, a: usize) usize {
    return (val + (a - 1)) & ~(a - 1);
}

/// Helper to read 32-bit LE word from byte slice
inline fn readU32Le(bytes: []const u8, off: usize) u32 {
    const ptr: *const [4]u8 = bytes[off..][0..4];
    return std.mem.readInt(u32, ptr, .little);
}

/// Builds the complete 3-Falcon WPR image (SEC2 + FECS + GPCCS) in `wpr_staging_buffer`
pub fn buildWprImage() usize {
    @memset(&wpr_staging_buffer, 0);

    // Initial offset in WPR: 11 * sizeof(WprHeaderV1) aligned to 256 + 0x100
    // 11 * 24 = 264 -> align 256 = 512 + 256 = 768 (0x300)
    var wpr_off: usize = 768;
    var hdr_write_off: usize = 0;

    // --- Falcon 0: SEC2 RTOS (NVKM_ACR_LSF_SEC2, id = 7) ---
    {
        wpr_off = alignUp(wpr_off, 256);
        const lsb_off = wpr_off;
        wpr_off += @sizeOf(LsbHeaderV1); // 240 bytes

        wpr_off = alignUp(wpr_off, 4096);
        const img_off = wpr_off;
        wpr_off += FW_SEC2_IMG.len; // 91,136 bytes

        wpr_off = alignUp(wpr_off, 256);
        const bld_off = wpr_off;
        const bld_size: usize = 256;
        wpr_off += bld_size;

        const wpr_hdr = WprHeaderV1{
            .falcon_id = FALCON_ID_SEC2,
            .lsb_offset = @truncate(lsb_off),
            .bootstrap_owner = FALCON_ID_SEC2,
            .lazy_bootstrap = 0, // SEC2 RTOS boots immediately
            .bin_version = 3,
            .status = WPR_HEADER_STATUS_COPY,
        };
        const hdr_slice = std.mem.asBytes(&wpr_hdr);
        @memcpy(wpr_staging_buffer[hdr_write_off .. hdr_write_off + hdr_slice.len], hdr_slice);
        hdr_write_off += @sizeOf(WprHeaderV1);

        var lsb: LsbHeaderV1 = undefined;
        @memcpy(&lsb.signature, FW_SEC2_SIG[0..192]);
        lsb.tail = LsbHeaderTail{
            .ucode_off = @truncate(img_off),
            .ucode_size = 0x5700, // 22,272
            .data_size = 0x10D00, // 68,864
            .bl_code_size = 0x200, // 512
            .bl_imem_off = 0xFD00,
            .bl_data_off = @truncate(bld_off),
            .bl_data_size = 0x100, // 256
            .app_code_off = 0x700, // 1792
            .app_code_size = 0x21D0, // 8656
            .app_data_off = 0x5700, // 22,272
            .app_data_size = 0x53F4, // 21,492
            .flags = 0,
        };
        const lsb_slice = std.mem.asBytes(&lsb);
        @memcpy(wpr_staging_buffer[lsb_off .. lsb_off + lsb_slice.len], lsb_slice);

        // Copy SEC2 full image (bootloader + app)
        @memcpy(wpr_staging_buffer[img_off .. img_off + FW_SEC2_IMG.len], FW_SEC2_IMG);

        // Write SEC2 BLD descriptor
        var bld = FlcnBlDmemDescV2{
            .ctx_dma = 7, // FALCON_SEC2_DMAIDX_UCODE -> Physical VRAM via aperture 0x618 = 4
            .non_sec_code_off = 0x500, // 1280
            .non_sec_code_size = 0x21D0, // 8656
            .sec_code_off = 0,
            .sec_code_size = 0,
            .code_entry_point = 0x500, // 1280
            .data_size = 0x53F4, // 21,492
            .argc = 1,
            .argv = 0x01000000,
        };
        bld.setCodeDmaBase(WPR_START + img_off + 512);
        bld.setDataDmaBase(WPR_START + img_off + 512 + 21760);
        const bld_slice = std.mem.asBytes(&bld);
        @memcpy(wpr_staging_buffer[bld_off .. bld_off + bld_slice.len], bld_slice);
    }

    // --- Falcons 1 & 2: FECS and GPCCS ---
    const FalconSpec = struct {
        name: []const u8,
        id: u32,
        bl: []const u8,
        inst: []const u8,
        data: []const u8,
        sig: []const u8,
        flags: u32,
    };

    const falcons = [_]FalconSpec{
        .{
            .name = "fecs",
            .id = FALCON_ID_FECS,
            .bl = FW_FECS_BL,
            .inst = FW_FECS_INST,
            .data = FW_FECS_DATA,
            .sig = FW_FECS_SIG,
            .flags = 0,
        },
        .{
            .name = "gpccs",
            .id = FALCON_ID_GPCCS,
            .bl = FW_GPCCS_BL,
            .inst = FW_GPCCS_INST,
            .data = FW_GPCCS_DATA,
            .sig = FW_GPCCS_SIG,
            .flags = 1, // FORCE_PRIV_LOAD
        },
    };

    for (falcons) |f| {
        // Parse bootloader header from *_bl.bin
        const bl_hdr_off = readU32Le(f.bl, 12);
        const bl_data_off = readU32Le(f.bl, 16);
        const bl_data_sz = readU32Le(f.bl, 20);
        const bl_start_tag = readU32Le(f.bl, bl_hdr_off);
        const bl_code_sz = readU32Le(f.bl, bl_hdr_off + 12);

        const bl_size = alignUp(bl_code_sz, 256);
        const app_code_off: usize = 0;
        const app_code_size = alignUp(f.inst.len, 256);
        const app_data_off = app_code_size;
        const app_data_size = alignUp(f.data.len, 256);
        const app_size = app_code_size + app_data_size;
        const img_size = bl_size + app_size;

        const ucode_size = alignUp(app_data_off, 256) + bl_size;
        const d_size = app_size + bl_size - ucode_size;

        // 1. Allocate LSB header (aligned to 256)
        wpr_off = alignUp(wpr_off, 256);
        const lsb_off = wpr_off;
        wpr_off += @sizeOf(LsbHeaderV1); // 240 bytes

        // 2. Allocate Image (aligned to 4096)
        wpr_off = alignUp(wpr_off, 4096);
        const img_off = wpr_off;
        wpr_off += img_size;

        // 3. Allocate BLD descriptor (aligned to 256)
        wpr_off = alignUp(wpr_off, 256);
        const bld_off = wpr_off;
        const bld_size = alignUp(@sizeOf(FlcnBlDmemDescV2), 256);
        wpr_off += bld_size;

        // Write WPR header into header table at beginning of WPR
        const sig_ver = readU32Le(f.sig, 80); // sig->version
        const wpr_hdr = WprHeaderV1{
            .falcon_id = f.id,
            .lsb_offset = @truncate(lsb_off),
            .bootstrap_owner = FALCON_ID_SEC2,
            .lazy_bootstrap = 0, // Direct ACR boot of FECS & GPCCS without RTOS
            .bin_version = sig_ver,
            .status = WPR_HEADER_STATUS_COPY,
        };
        const hdr_slice = std.mem.asBytes(&wpr_hdr);
        @memcpy(wpr_staging_buffer[hdr_write_off .. hdr_write_off + hdr_slice.len], hdr_slice);
        hdr_write_off += @sizeOf(WprHeaderV1);

        // Write LSB Header (Signature + Tail)
        var lsb: LsbHeaderV1 = undefined;
        @memcpy(&lsb.signature, f.sig[0..192]);
        lsb.tail = LsbHeaderTail{
            .ucode_off = @truncate(img_off),
            .ucode_size = @truncate(ucode_size),
            .data_size = @truncate(d_size),
            .bl_code_size = @truncate(bl_size),
            .bl_imem_off = @truncate(bl_start_tag << 8),
            .bl_data_off = @truncate(bld_off),
            .bl_data_size = @truncate(bld_size),
            .app_code_off = @truncate(bl_size + app_code_off),
            .app_code_size = @truncate(app_code_size),
            .app_data_off = @truncate(bl_size + app_data_off),
            .app_data_size = @truncate(app_data_size),
            .flags = f.flags,
        };
        const lsb_slice = std.mem.asBytes(&lsb);
        @memcpy(wpr_staging_buffer[lsb_off .. lsb_off + lsb_slice.len], lsb_slice);

        // Assemble Image: BL payload + inst + data
        const bl_code = f.bl[bl_data_off .. bl_data_off + bl_data_sz];
        @memcpy(wpr_staging_buffer[img_off .. img_off + bl_code.len], bl_code);
        const inst_dest = img_off + bl_size + app_code_off;
        @memcpy(wpr_staging_buffer[inst_dest .. inst_dest + f.inst.len], f.inst);
        const data_dest = img_off + bl_size + app_data_off;
        @memcpy(wpr_staging_buffer[data_dest .. data_dest + f.data.len], f.data);

        // Assemble BLD descriptor (adjusted to physical WPR_START in VRAM)
        const code_dma = WPR_START + img_off + bl_size + app_code_off;
        const data_dma = WPR_START + img_off + bl_size + app_data_off;
        var bld = FlcnBlDmemDescV2{
            .ctx_dma = 0, // Physical VRAM
            .non_sec_code_off = @truncate(app_code_off),
            .non_sec_code_size = @truncate(app_code_size),
            .code_entry_point = 0,
            .data_size = @truncate(app_data_size),
        };
        bld.setCodeDmaBase(code_dma);
        bld.setDataDmaBase(data_dma);
        const bld_slice = std.mem.asBytes(&bld);
        @memcpy(wpr_staging_buffer[bld_off .. bld_off + bld_slice.len], bld_slice);
    }

    // Write terminating WPR header
    const term_hdr = WprHeaderV1{
        .falcon_id = FALCON_ID_INVALID,
        .lsb_offset = 0,
        .bootstrap_owner = 0,
        .lazy_bootstrap = 0,
        .bin_version = 0,
        .status = WPR_HEADER_STATUS_NONE,
    };
    const term_slice = std.mem.asBytes(&term_hdr);
    @memcpy(wpr_staging_buffer[hdr_write_off .. hdr_write_off + term_slice.len], term_slice);

    return wpr_off;
}

/// Prepares the `ucode_load` payload with signature patch and FlcnAcrDescV1
pub fn prepareUcodeLoadPayload() usize {
    @memset(&ucode_load_buffer, 0);

    // Payload starts at offset 512 in FW_ACR_UCODE
    const payload_size = FW_ACR_UCODE.len - 512;
    @memcpy(ucode_load_buffer[0..payload_size], FW_ACR_UCODE[512..]);

    // Apply production signature patch:
    // Signature bytes from offset 0x130 (16 bytes) copied to offset 0x3E20
    const sig_bytes = FW_ACR_UCODE[0x130 .. 0x130 + 16];
    @memcpy(ucode_load_buffer[0x3E20 .. 0x3E20 + 16], sig_bytes);

    // Construct and embed FlcnAcrDescV1 at offset 0x2F00
    var desc = FlcnAcrDescV1{};
    desc.wpr_region_id = 1;
    desc.no_regions = 2;
    desc.region_props[0] = RegionProp{
        .start_addr = @truncate(WPR_START >> 8),
        .end_addr = @truncate(WPR_END >> 8),
        .region_id = 1,
        .read_mask = 0xF,
        .write_mask = 0xC,
        .client_mask = 0x2,
        .shadow_mem_start_addr = @truncate(SHADOW_START >> 8),
    };

    const desc_slice = std.mem.asBytes(&desc);
    @memcpy(ucode_load_buffer[0x2F00 .. 0x2F00 + desc_slice.len], desc_slice);

    return payload_size;
}

/// SEC2 Falcon Bootstrap Status Report
pub const Sec2AcrStatus = struct {
    reset_ok: bool = false,
    scrubbing_done: bool = false,
    context_bound: bool = false,
    imem_loaded: bool = false,
    dmem_loaded: bool = false,
    dmem_verified: bool = false,
    cpu_started: bool = false,
    cpu_halted: bool = false,
    mailbox0: u32 = 0xDEADBEEF,
    mailbox1: u32 = 0,
    cpuctl: u32 = 0,
    trace_pc: u32 = 0,
    intr: u32 = 0,
    sctl: u32 = 0,
    hwcfg: u32 = 0,
    code_limit: u32 = 0,
    data_limit: u32 = 0,
    trace_tidx: u32 = 0,
    trace_count: usize = 0,
    trace_pcs: [32]u32 = [_]u32{0} ** 32,
    wpr_start: u32 = 0,
    wpr_limit: u32 = 0,
    fecs_cpuctl: u32 = 0,
    gpccs_cpuctl: u32 = 0,
    fecs_status: u32 = 0,
    pgraph_status: u32 = 0,
    auth_success: bool = false,
};

/// Load Falcon bootloader (e.g. FECS or GPCCS) into Falcon IMEM with tag and DMEM descriptor
pub fn loadFalconBootloader(
    dev: volta.VoltaDevice,
    base: usize,
    fw_bl: []const u8,
    bootvec: u32,
    desc: FlcnBlDmemDescV2,
) void {
    if (fw_bl.len < 0x40 + 256) return;
    const bl_code = fw_bl[0x40..@min(fw_bl.len, 0x40 + 512)];
    const bl_dwords = std.mem.bytesAsSlice(u32, bl_code);

    // 1. Stop Falcon CPU: wr(base + 0x100, 0)
    dev.wr(base + 0x100, 0);
    volta.stallMicroseconds(100);

    // 2. Configure Falcon DMA Apertures & Physical Bypass (matching Nouveau falcon_gm200.c:285-286)
    dev.wr(base + 0x600, 4); // FALCON_DMAIDX_UCODE -> Physical VRAM
    dev.wr(base + 0x604, 4); // FALCON_DMAIDX_VIRT -> Direct Physical VRAM
    dev.wr(base + 0x608, 4); // FALCON_DMAIDX_PHYS_VID -> Physical VRAM
    dev.wr(base + 0x60C, 5); // FALCON_DMAIDX_PHYS_SYS_COH
    dev.wr(base + 0x610, 6); // FALCON_DMAIDX_PHYS_SYS_NCOH
    dev.wr(base + 0x624, dev.rd(base + 0x624) | 0x80); // Physical bypass for Falcon DMAs
    dev.wr(base + 0x10C, 0); // Disable virtual context binding

    // 3. Load Bootloader into IMEM at bootvec
    dev.wr(base + 0x180, (1 << 24) | bootvec);
    var tag: u32 = bootvec >> 8;
    for (bl_dwords, 0..) |w, i| {
        if ((i & 0x3F) == 0) {
            dev.wr(base + 0x188, tag); // IMEMT
            tag += 1;
        }
        dev.wr(base + 0x184, w); // IMEMD
    }

    // 4. Load FlcnBlDmemDescV2 into Falcon DMEM Port 0 at 0x0000
    const desc_bytes = std.mem.asBytes(&desc);
    const desc_dwords = std.mem.bytesAsSlice(u32, desc_bytes);
    dev.wr(base + 0x1C0, (1 << 24) | 0x0000);
    for (desc_dwords) |dw| {
        dev.wr(base + 0x1C4, dw);
    }

    // 5. Configure BOOTVEC and start Falcon CPU
    dev.wr(base + 0x104, bootvec);
    dev.wr(base + 0x100, 2); // Start Falcon CPU
}

/// Directly load Falcon firmware (inst + data) into IMEM and DMEM starting at 0x0000 via PIO (matching Nouveau gf100_gr_init_fw)
pub fn loadFalconPio(
    dev: volta.VoltaDevice,
    base: usize,
    code: []const u8,
    data: []const u8,
) void {
    // 1. Stop Falcon CPU: wr(base + 0x100, 0)
    dev.wr(base + 0x100, 0);
    volta.stallMicroseconds(100);

    // 2. Set DMACTL require_ctx = 0
    dev.wr(base + 0x10C, 0);

    // 3. Load IMEM starting at 0x0000 (Port 0 auto-increment write bit 24)
    dev.wr(base + 0x180, (1 << 24) | 0x0000);
    const code_dwords = code.len / 4;
    var tag: u32 = 0;
    for (0..code_dwords) |i| {
        if ((i & 0x3F) == 0) {
            dev.wr(base + 0x188, tag);
            tag += 1;
        }
        const dw = std.mem.readInt(u32, code[i * 4 ..][0..4], .little);
        dev.wr(base + 0x184, dw);
    }
    const code_rem = code.len % 4;
    if (code_rem != 0) {
        if ((code_dwords & 0x3F) == 0) {
            dev.wr(base + 0x188, tag);
            tag += 1;
        }
        var buf: [4]u8 = [_]u8{0} ** 4;
        @memcpy(buf[0..code_rem], code[code_dwords * 4 ..]);
        dev.wr(base + 0x184, std.mem.readInt(u32, &buf, .little));
    }
    // Pad remainder to 64 words (256 bytes)
    var pad = code_dwords + if (code_rem != 0) @as(usize, 1) else 0;
    while ((pad & 0x3F) != 0) : (pad += 1) {
        dev.wr(base + 0x184, 0);
    }

    // 4. Load DMEM starting at 0x0000 (Port 0 auto-increment write bit 24)
    dev.wr(base + 0x1C0, (1 << 24) | 0x0000);
    const data_dwords = data.len / 4;
    for (0..data_dwords) |i| {
        const dw = std.mem.readInt(u32, data[i * 4 ..][0..4], .little);
        dev.wr(base + 0x1C4, dw);
    }
    const data_rem = data.len % 4;
    if (data_rem != 0) {
        var buf: [4]u8 = [_]u8{0} ** 4;
        @memcpy(buf[0..data_rem], data[data_dwords * 4 ..]);
        dev.wr(base + 0x1C4, std.mem.readInt(u32, &buf, .little));
    }

    // 5. Configure BOOTVEC to 0x0000
    dev.wr(base + 0x104, 0x0000);
}

/// Main Ring-0 SEC2 ACR Bootstrap Procedure
pub fn bootstrapSec2Acr(vdev: volta.VoltaDevice, writer: anytype) !void {
    if (!vdev.found) {
        try writer.writeAll("{\"status\":\"error\",\"message\":\"CMP 100-210 hardware not detected\"}");
        return;
    }

    var dev = vdev;
    var status = Sec2AcrStatus{};

    // Step 0: Ensure GPU MMU Page Tables & Instance Block are initialized in VRAM
    gpfifo.initMmuPageTables(dev);
    gpfifo.initInstanceBlock(dev, true);

    // Step 1: Reset SEC2 Falcon and wait for memory scrubbing
    dev.wr(SEC2_RESET, 1);
    volta.stallMicroseconds(10);
    dev.wr(SEC2_RESET, 0);

    var scrub_timeout: usize = 1000;
    while (scrub_timeout > 0) : (scrub_timeout -= 1) {
        const s = dev.rd(SEC2_STATUS);
        if ((s & 0x06) == 0) {
            status.scrubbing_done = true;
            break;
        }
        volta.stallMicroseconds(10);
    }
    status.reset_ok = true;

    // Step 2: Build 3-Falcon WPR image in RAM and stage into VRAM at SHADOW_START
    const wpr_size = buildWprImage();
    const wpr_dwords = std.mem.bytesAsSlice(u32, wpr_staging_buffer[0..wpr_size]);
    gpfifo.writeVramDwords(dev, SHADOW_START, wpr_dwords);

    // Step 3: Prepare ucode_load image in RAM and stage into VRAM at ACR_UCODE_BASE
    const ucode_size = prepareUcodeLoadPayload();
    const ucode_dwords = std.mem.bytesAsSlice(u32, ucode_load_buffer[0..ucode_size]);
    gpfifo.writeVramDwords(dev, ACR_UCODE_BASE, ucode_dwords);

    // Step 4: Falcon Aperture Configuration & Physical Bypass (Nouveau falcon_gm200.c:285-286 & gm200_flcn_enable)
    dev.wr(SEC2_BASE + 0x600, 4); // FALCON_DMAIDX_UCODE -> Physical VRAM
    dev.wr(SEC2_BASE + 0x604, 4); // FALCON_DMAIDX_VIRT -> Direct Physical VRAM
    dev.wr(SEC2_BASE + 0x608, 4); // FALCON_DMAIDX_PHYS_VID -> Physical VRAM
    dev.wr(SEC2_BASE + 0x60C, 5); // FALCON_DMAIDX_PHYS_SYS_COH
    dev.wr(SEC2_BASE + 0x610, 6); // FALCON_DMAIDX_PHYS_SYS_NCOH
    dev.wr(SEC2_BASE + 0x618, 4); // FALCON_SEC2_DMAIDX_UCODE -> Physical VRAM
    dev.wr(SEC2_BASE + 0x624, dev.rd(SEC2_BASE + 0x624) | 0x80); // Physical bypass for Falcon DMAs
    dev.wr(SEC2_BASE + 0x10C, 0); // Disable instance binding, enforce physical bypass (Nouveau falcon_gm200.c:286)
    dev.wr(SEC2_BASE + 0x084, dev.rd(0x000000)); // SCRATCH3 = PMC boot0 chip ID (Nouveau gm200_flcn_enable:179)
    status.context_bound = true;

    // Step 5: Read HW configuration and load `acr_bl` into SEC2 IMEM
    const hwcfg = dev.rd(SEC2_HWCFG);
    status.hwcfg = hwcfg;
    status.code_limit = (hwcfg & 0x1FF) << 8;
    status.data_limit = (hwcfg & 0x3FE00) >> 1;

    const bl_code = FW_ACR_BL[512..1024];
    const bl_dwords = std.mem.bytesAsSlice(u32, bl_code);

    // Load `acr_bl` strictly at the top of SRAM (code_limit - 512).
    // Physical SRAM 0x0000 must remain scrubbed clean for bl.bin's xcld DMA transfer from VRAM.
    if (status.code_limit >= bl_code.len) {
        const top_start = @as(u32, @truncate(status.code_limit - bl_code.len));
        dev.wr(SEC2_IMEMC, (1 << 24) | top_start);
        var tag_top: u32 = 0xFD;
        for (bl_dwords, 0..) |w, i| {
            if ((i & 0x3F) == 0) {
                dev.wr(SEC2_IMEMT, tag_top);
                tag_top += 1;
            }
            dev.wr(SEC2_IMEMD, w);
        }
    }
    status.imem_loaded = true;

    // Step 6: Construct and load FlcnBlDmemDescV2 into SEC2 DMEM port 0 (0x1C0 / 0x1C4)
    var hsdesc = FlcnBlDmemDescV2{
        .ctx_dma = 1, // FALCON_DMAIDX_VIRT (Direct physical VRAM aperture 0x604 = 4)
        .non_sec_code_off = 0x0000,
        .non_sec_code_size = 0x0100, // 256 bytes
        .sec_code_off = 0x0100,
        .sec_code_size = 0x2E00, // 11,776 bytes
        .code_entry_point = 0x0000,
        .data_size = 0x1000, // 4,096 bytes
        .argc = 0,
        .argv = 0,
    };
    hsdesc.setCodeDmaBase(ACR_UCODE_BASE);
    hsdesc.setDataDmaBase(ACR_UCODE_BASE + 0x2F00);
    const hsdesc_dwords = std.mem.bytesAsSlice(u32, std.mem.asBytes(&hsdesc));

    // Write to DMEM Port 0 (0x1C0 / 0x1C4) with write auto-increment (BIT 24)
    dev.wr(SEC2_DMEMC, (1 << 24) | 0x0000);
    for (hsdesc_dwords) |w| {
        dev.wr(SEC2_DMEMD, w);
    }

    // Mirror to EMEM (0xAC0 / 0xAC4) with write auto-increment (BIT 24)
    dev.wr(SEC2_EMEMC, (1 << 24) | 0x0000);
    for (hsdesc_dwords) |w| {
        dev.wr(SEC2_EMEMD, w);
    }

    // Readback verification from DMEM Port 0 (BIT 25 = read auto-increment)
    dev.wr(SEC2_DMEMC, (1 << 25) | 0x0000);
    var dmem_match = true;
    for (hsdesc_dwords) |expected| {
        const actual = dev.rd(SEC2_DMEMD);
        if (actual != expected) {
            dmem_match = false;
        }
    }
    status.dmem_loaded = true;
    status.dmem_verified = dmem_match;

    // Step 7: Configure boot vector and mailboxes
    dev.wr(SEC2_BOOTVEC, 0xFD00);
    dev.wr(SEC2_MAILBOX0, 0xDEADA5A5);
    dev.wr(SEC2_MAILBOX1, 0xCAFEBABE);

    // Step 8: Assert CPUCTL START (0x2)
    dev.wr(SEC2_CPUCTL, 2);
    dev.wr(SEC2_BASE + 0x130, 2); // CPUCTL_ALIAS START (Nouveau falcon_v1.c:98)
    _ = dev.rd(0x000000); // PCIe flush
    status.cpu_started = true;

    // Step 9: Poll execution completion (up to 1000 ms)
    var poll: usize = 0;
    while (poll < 1000) : (poll += 1) {
        const ctl = dev.rd(SEC2_CPUCTL);
        const mbox0 = dev.rd(SEC2_MAILBOX0);
        if ((ctl & 0x10) != 0 or mbox0 == 0) {
            status.cpu_halted = true;
            break;
        }
        volta.stallMicroseconds(1000); // 1 ms
    }

    status.cpuctl = dev.rd(SEC2_CPUCTL);
    status.mailbox0 = dev.rd(SEC2_MAILBOX0);
    status.mailbox1 = dev.rd(SEC2_MAILBOX1);
    status.trace_pc = dev.rd(SEC2_TRACEPC);
    status.intr = dev.rd(SEC2_INTR);
    status.sctl = dev.rd(SEC2_SCTL);

    // Read full TRACE PC buffer
    const tidx = dev.rd(SEC2_BASE + 0x148);
    status.trace_tidx = tidx;
    const nr = (tidx & 0x00FF0000) >> 16;
    const trace_count = @min(nr, 32);
    status.trace_count = trace_count;
    var sp: u32 = 0;
    while (sp < trace_count) : (sp += 1) {
        dev.wr(SEC2_BASE + 0x148, sp);
        status.trace_pcs[sp] = dev.rd(SEC2_BASE + 0x14C);
    }

    // Read hardware WPR registers (0x100CD4) matching Nouveau gm200_acr_wpr_check
    dev.wr(0x100CD4, 2);
    status.wpr_start = @as(u32, @truncate((dev.rd(0x100CD4) & 0xFFFFFF00) << 8));
    dev.wr(0x100CD4, 3);
    const wpr_lim_raw = dev.rd(0x100CD4);
    if ((wpr_lim_raw & 0xFFFFFF00) != 0) {
        status.wpr_limit = @as(u32, @truncate(((wpr_lim_raw & 0xFFFFFF00) << 8) + 0x20000));
    } else {
        status.wpr_limit = wpr_lim_raw;
    }

    status.auth_success = (status.mailbox0 == 0 or (status.wpr_start != 0 and status.wpr_limit != 0));

    // Step 10: If ACR authentication succeeded, bootstrap FECS & GPCCS
    if (status.auth_success) {
        // Stop both Falcons & reset status
        dev.wr(0x409800, 0);
        dev.wr(0x41A10C, 0);
        dev.wr(0x40910C, 0);

        // Load firmware directly via PIO matching Nouveau gf100_gr_init_fw
        loadFalconPio(dev, 0x41A000, FW_GPCCS_INST, FW_GPCCS_DATA);
        loadFalconPio(dev, 0x409000, FW_FECS_INST, FW_FECS_DATA);

        // PGRAPH pre-init MUST precede the falcon start (Nouveau gf100_gr_init ordering):
        // GPC MMU + sw_nonctx + GPC/TPC exceptions, else FECS hangs at ucode 0x0E45 waiting
        // on an unacknowledged HUB->GPC0 MMIO transaction.
        gpfifo.initGrPreInit(dev);

        // Start GPCCS first, then FECS second (matching Nouveau gf100.c:1790-1791 & falcon_v1.c:98)
        dev.wr(0x41A100, 2); // Start GPCCS
        dev.wr(0x41A130, 2); // CPUCTL_ALIAS START
        volta.stallMicroseconds(100);
        dev.wr(0x409100, 2); // Start FECS
        dev.wr(0x409130, 2); // CPUCTL_ALIAS START

        // Poll 0x409800 & 1 (up to 100ms) for FECS boot completion
        var fecs_poll: usize = 0;
        var fecs_ready = false;
        while (fecs_poll < 100) : (fecs_poll += 1) {
            if ((dev.rd(0x409800) & 1) != 0) {
                fecs_ready = true;
                break;
            }
            volta.stallMicroseconds(1000);
        }

        if (fecs_ready) {
            // Set watchdog timeout = 0x7FFFFFFF (Method 0x21)
            dev.wr(0x409500, 0x7FFFFFFF);
            dev.wr(0x409504, 0x21);
            volta.stallMicroseconds(100);
        }

        // (GPC/TPC/SM bring-up now happens in gpfifo.initGrPreInit, before the falcon start.)

        // Unmask PGRAPH interrupts
        dev.wr(0x409840, 0xFFFFFFFF);
        volta.stallMicroseconds(1000);
    }

    // Inspect Falcon statuses in PGRAPH
    status.fecs_cpuctl = dev.rd(0x409100);
    status.gpccs_cpuctl = dev.rd(0x41A100);
    status.fecs_status = dev.rd(0x409800);
    status.pgraph_status = dev.rd(0x400700);

    try writer.print(
        \\{{"status":"ok","sec2_acr":{{"auth_success":{},"dmem_verified":{},"mailbox0":"0x{x:0>8}","mailbox1":"0x{x:0>8}","cpuctl":"0x{x:0>8}","sctl":"0x{x:0>8}","hwcfg":"0x{x:0>8}","code_limit":{d},"data_limit":{d},"trace_tidx":"0x{x:0>8}","intr":"0x{x:0>8}","wpr_start":"0x{x:0>8}","wpr_limit":"0x{x:0>8}","fecs_cpuctl":"0x{x:0>8}","gpccs_cpuctl":"0x{x:0>8}","fecs_status":"0x{x:0>8}","pgraph_status":"0x{x:0>8}","wpr_bytes":{d},"ucode_bytes":{d},"context_bound":{},"trace_pcs":[
    , .{
        status.auth_success,
        status.dmem_verified,
        status.mailbox0,
        status.mailbox1,
        status.cpuctl,
        status.sctl,
        status.hwcfg,
        status.code_limit,
        status.data_limit,
        status.trace_tidx,
        status.intr,
        status.wpr_start,
        status.wpr_limit,
        status.fecs_cpuctl,
        status.gpccs_cpuctl,
        status.fecs_status,
        status.pgraph_status,
        wpr_size,
        ucode_size,
        status.context_bound,
    });
    for (0..status.trace_count) |idx| {
        if (idx > 0) try writer.writeAll(",");
        try writer.print("\"0x{x:0>8}\"", .{status.trace_pcs[idx]});
    }
    try writer.writeAll("]}}");
}
