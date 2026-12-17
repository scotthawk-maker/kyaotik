//! Kyaotik Bare-Metal NVIDIA Volta GPFIFO & Hardware Compute Engine
//!
//! Direct Ring-0 hardware command submission, channel allocation,
//! MMU identity page table generation, QMDv03 descriptor synthesis,
//! and Volta compute dispatch (VOLTA_COMPUTE_A / 0xC3C0)
//! for NVIDIA CMP 100-210 (16GB HBM2, Volta sm_70, 10de:1d84).
//!
//! Architecture inspired by TinyGPU / tinygrad (runtime/ops_nv.py) and
//! open-gpu-kernel-modules (NVIDIA Open GPU Kernel Drivers).

const std = @import("std");
const volta = @import("volta.zig");
pub const sass = @import("sass.zig");
const volta_sm = @import("volta_sm.zig");

const FW_SW_NONCTX = @embedFile("../firmware/gv100/gr/sw_nonctx.bin");
const FW_SW_BUNDLE_INIT = @embedFile("../firmware/gv100/gr/sw_bundle_init.bin");
const FW_SW_METHOD_INIT = @embedFile("../firmware/gv100/gr/sw_method_init.bin");
const FW_SW_CTX = @embedFile("../firmware/gv100/gr/sw_ctx.bin");
// Complete GR-context config replay extracted from the nvidia-580 golden mmiotrace on identical
// CMP 100-210 silicon: 1726 {u32 offset, u32 value} pairs covering the GPC/TPC/PPC/FE/SKED config
// Kyaotik's sw_ctx.bin omitted (~1150 missing regs). Address-dependent regs excluded.
const FW_GR_CONFIG_REPLAY = @embedFile("../firmware/gv100/gr/gr_config_replay.bin");

// ============================================================================
// HBM2 VRAM Memory Layout for GPFIFO Control Structures
// ============================================================================
// Model weights occupy bytes 0 .. 4.68GB.
// Control structures are placed at 16MB (0x01000000), inside the 64MB direct BAR1 aperture.

pub const GPU_CONTROL_BASE: u64 = 0x01000000; // 16MB in 16GB HBM2 VRAM

pub const INST_BLOCK_OFFSET: u64 = GPU_CONTROL_BASE + 0x0000; // 4KB Channel Instance / RAMFC Block
pub const RUNLIST_OFFSET: u64 = GPU_CONTROL_BASE + 0x1000; // 16B Runlist Entry
pub const USERD_OFFSET: u64 = GPU_CONTROL_BASE + 0x2000; // 512B USERD (GPGet / GPPut)
pub const RING_OFFSET: u64 = GPU_CONTROL_BASE + 0x3000; // 8KB GPFIFO Ring Buffer (1024 entries * 8B)
pub const CMDBUF_OFFSET: u64 = GPU_CONTROL_BASE + 0x5000; // 4KB Pushbuffer
pub const QMD_OFFSET: u64 = GPU_CONTROL_BASE + 0x6000; // 256B QMDv03 Descriptor
pub const CBUF0_OFFSET: u64 = GPU_CONTROL_BASE + 0x6400; // 1KB Constant Buffer 0 (Driver Params)
pub const SEMAPHORE_OFFSET: u64 = GPU_CONTROL_BASE + 0x7000; // 64B Release Semaphore
pub const KERNEL_OFFSET: u64 = GPU_CONTROL_BASE + 0x8000; // 4KB SASS Machine Code
pub const PDB_L0_OFFSET: u64 = GPU_CONTROL_BASE + 0x9000; // 4KB Root Page Directory (PDE3)
pub const PDB_L1_OFFSET: u64 = GPU_CONTROL_BASE + 0xA000; // 4KB Page Directory Level 1 (PDE2)
pub const PDB_L2_OFFSET: u64 = GPU_CONTROL_BASE + 0xB000; // 4KB Page Directory Level 2 (PDE1)
pub const PT_L3_OFFSET: u64 = GPU_CONTROL_BASE + 0xC000; // 4KB Page Table Level 3 (PDE0 / 2MB Huge Pages)
pub const PT_L4_OFFSET: u64 = GPU_CONTROL_BASE + 0xD000; // 4KB Page Table Level 4 (4KB PTEs)
pub const OUT_BUFFER_OFFSET: u64 = GPU_CONTROL_BASE + 0x10000; // 64KB Scratch Output Buffer (0x01010000)
pub const CHECKPOINT_OFFSET: u64 = volta_sm.CHECKPOINT_OFFSET;
pub const GRCTX_OFFSET: u64 = GPU_CONTROL_BASE + 0x100000; // 1MB Base for PGRAPH Context Save Area (0x01100000)
pub const CB_RESERVED: u64 = 0x80000; // 512KB Reserved Header (Nouveau ctxgf100.c:1433)
pub const GRCTX_DATA_OFFSET: u64 = GRCTX_OFFSET + CB_RESERVED; // 512KB offset into context buffer (0x01180000)
pub const PAGEPOOL_OFFSET: u64 = GPU_CONTROL_BASE + 0x40000; // 128KB Pagepool
pub const BUNDLE_CB_OFFSET: u64 = GPU_CONTROL_BASE + 0x60000; // 12KB Bundle Circular Buffer
pub const ATTRIB_CB_OFFSET: u64 = GPU_CONTROL_BASE + 0x70000; // 64KB Attrib Circular Buffer
pub const MMIO_LIST_OFFSET: u64 = GPU_CONTROL_BASE + 0x80000; // 4KB MMIO Register List

pub const GPFIFO_ENTRIES: usize = 1024;
pub const VOLTA_COMPUTE_A: u32 = 0x0000C3C0;

// BAR0 Offsets
pub const NV_PPUSHER_DOORBELL: usize = 0x810090; // Volta USERMODE Doorbell (BAR0 + 0x810000 + chid*0x200 + 0x90)
pub const NV_PFIFO_RUNLIST_BASE: usize = 0x002270;
pub const NV_PFIFO_RUNLIST_TRIGGER: usize = 0x002274;
pub const NV_PFIFO_RUNLIST_PENDING: usize = 0x002284;
pub const NV_PFIFO_RUNLIST_ALLOW: usize = 0x002630;
pub const NV_PFIFO_CHAN_BASE: usize = 0x800000;
pub const NV_PFIFO_CHAN_CTRL: usize = 0x800004;

// MMU TLB Invalidation Offsets
pub const NV_PMMU_INVALIDATE_PDB_LO: usize = 0x100CB8;
pub const NV_PMMU_INVALIDATE_PDB_HI: usize = 0x100CEC;
pub const NV_PMMU_INVALIDATE_CMD: usize = 0x100CBC;

// USERD Offsets
pub const USERD_GP_GET: usize = 136; // Byte 136 (dword 34)
pub const USERD_GP_PUT: usize = 140; // Byte 140 (dword 35)

// Subchannel 0 Host Channel Methods (divided by 4)
pub const MTHD_SEM_ADDR_LO: u32 = 0x005C >> 2; // 0x17
pub const MTHD_SEM_ADDR_HI: u32 = 0x0060 >> 2; // 0x18
pub const MTHD_SEM_PAYLOAD_LO: u32 = 0x0064 >> 2; // 0x19
pub const MTHD_SEM_PAYLOAD_HI: u32 = 0x0068 >> 2; // 0x1A
pub const MTHD_SEM_EXECUTE: u32 = 0x006C >> 2; // 0x1B

// Subchannel 1 Compute Engine Pushbuffer Method IDs (divided by 4)
pub const MTHD_SET_OBJECT: u32 = 0x0000 >> 2;
pub const MTHD_SET_SHADER_SHARED_MEMORY_WINDOW_A: u32 = 0x02A0 >> 2;
pub const MTHD_SET_SHADER_SHARED_MEMORY_WINDOW_B: u32 = 0x02A4 >> 2;
pub const MTHD_SET_SHADER_LOCAL_MEMORY_WINDOW_A: u32 = 0x07B0 >> 2;
pub const MTHD_SET_SHADER_LOCAL_MEMORY_WINDOW_B: u32 = 0x07B4 >> 2;
pub const MTHD_SET_SHADER_LOCAL_MEMORY_A: u32 = 0x0790 >> 2;
pub const MTHD_SET_SHADER_LOCAL_MEMORY_B: u32 = 0x0794 >> 2;
pub const MTHD_SET_SHADER_LOCAL_MEMORY_NON_THROTTLED_A: u32 = 0x02E4 >> 2;
pub const MTHD_SET_SHADER_LOCAL_MEMORY_NON_THROTTLED_B: u32 = 0x02E8 >> 2;
pub const MTHD_SET_SHADER_LOCAL_MEMORY_NON_THROTTLED_C: u32 = 0x02EC >> 2;
pub const MTHD_WAIT_FOR_IDLE: u32 = 0x0110 >> 2;
pub const MTHD_INVALIDATE_SHADER_CACHES_NO_WFI: u32 = 0x1698 >> 2;
pub const MTHD_SET_COMPUTE_CLASS_VERSION: u32 = 0x0280 >> 2;
pub const MTHD_SET_QMD_VERSION: u32 = 0x0288 >> 2;
pub const MTHD_INVALIDATE_SKED_CACHES: u32 = 0x0298 >> 2;
pub const MTHD_SET_CWD_REF_COUNTER: u32 = 0x0248 >> 2;
pub const MTHD_SET_VALID_SPAN_OVERFLOW_AREA_A: u32 = 0x0200 >> 2; // 0x0080 (Span overflow A)
pub const MTHD_SET_VALID_SPAN_OVERFLOW_AREA_B: u32 = 0x0204 >> 2; // 0x0081 (Span overflow B)
pub const MTHD_SET_VALID_SPAN_OVERFLOW_AREA_C: u32 = 0x0208 >> 2; // 0x0082 (Span overflow C)
pub const MTHD_SET_RESERVED_SW_METHOD04: u32 = 0x0230 >> 2; // 0x008C (NVIDIA libcuda.so launch init)
pub const MTHD_SET_RESERVED_SW_METHOD07: u32 = 0x023C >> 2; // 0x008F (NVIDIA libcuda.so launch init)
pub const MTHD_SET_RESERVED_SW_METHOD09: u32 = 0x0250 >> 2; // 0x0094 (NVIDIA libcuda.so launch init)
pub const MTHD_SET_CWD_SLOT_COUNT: u32 = 0x02B0 >> 2;
pub const MTHD_SET_SKED_CACHE_CONTROL: u32 = 0x02CC >> 2;
pub const MTHD_SET_SPA_VERSION: u32 = 0x0310 >> 2;
pub const MTHD_SET_RENDER_ENABLE_OVERRIDE: u32 = 0x1944 >> 2;
pub const MTHD_SEND_PCAS_A: u32 = 0x02B4 >> 2;
pub const MTHD_SEND_SIGNALING_PCAS_B: u32 = 0x02BC >> 2; // Volta NVC3C0 primary dispatch kick
pub const MTHD_SEND_SIGNALING_PCAS2_B: u32 = 0x02C0 >> 2; // Turing+ NVC6C0 PCAS2

pub const PCAS_SIGNALING_SCHEDULE_INVALIDATE: u32 = 0x00000003; // Bit 0: INVALIDATE | Bit 1: SCHEDULE
pub const PCAS_ACTION_PREFETCH_SCHEDULE: u32 = 9;

// FECS Context Switch & Binding Registers
pub const NV_PGRAPH_FECS_CMD_ARG0: usize = 0x409500;
pub const NV_PGRAPH_FECS_CMD: usize = 0x409504;
pub const NV_PGRAPH_FECS_INTR: usize = 0x409800;
pub const NV_PGRAPH_FECS_CTXSW_STATUS: usize = 0x409804;
pub const NV_PGRAPH_FECS_CURR_CTX: usize = 0x409B00;

pub const FECS_CMD_CTX_SAVE: u32 = 0x00000001;
pub const FECS_CMD_BIND_POINTER: u32 = 0x00000003;
pub const FECS_CMD_WFI_GOLDEN_SAVE: u32 = 0x00000009;
pub const FECS_CMD_START_CTXSW: u32 = 0x00000039;

/// Minimal Volta sm_70 EXIT SASS Instruction with BRA loop pad (32 bytes / 8 dwords)
pub const SASS_VOLTA_EXIT: [8]u32 = blk: {
    var buf: [8]u32 = undefined;
    _ = sass.buildEmptyKernel(&buf);
    break :blk buf;
};

/// GPFIFO State & Diagnostics
pub const GpfifoState = struct {
    initialized: bool = false,
    is_compute: bool = false,
    channel_bound: bool = false,
    runlist_committed: bool = false,
    fecs_bind_ok: bool = false,
    fecs_save_ok: bool = false,
    doorbell_poked: bool = false,
    gp_get: u32 = 0,
    gp_put: u32 = 0,
    semaphore_val: u32 = 0,
    host_semaphore_val: u32 = 0,
    engine_status: u32 = 0,
    mmu_fault_addr: u32 = 0,
    mmu_fault_info: u32 = 0,
    bar1_mapped: bool = false,
    dispatch_success: bool = false,
};

pub var global_state: GpfifoState = .{};

/// Fast batch writer to physical VRAM via direct BAR1 aperture with PRAMIN fallback
pub fn writeVramDwords(vdev: volta.VoltaDevice, target_addr: u64, words: []const u32) void {
    const b1 = vdev.bar1_ptr orelse volta.getBar1Ptr();
    if (b1) |ptr| {
        if ((target_addr + words.len * 4) <= (vdev.bar1_size_mb * 1024 * 1024)) {
            const start_idx = target_addr / 4;
            for (words, 0..) |w, i| {
                ptr[start_idx + i] = w;
            }
            return;
        }
    }
    var addr = target_addr;
    var current_win: u64 = 0xFFFFFFFFFFFFFFFF;
    for (words) |w| {
        const win_base = addr & ~@as(u64, 0xFFFF);
        if (win_base != current_win) {
            vdev.setBar0Window(win_base);
            current_win = win_base;
        }
        const in_win = @as(u32, @truncate(addr & 0xFFFF));
        vdev.wr(volta.PRAMIN_BASE + in_win, w);
        addr += 4;
    }
    if (current_win != 0xFFFFFFFFFFFFFFFF) {
        vdev.setBar0Window(0);
    }
}

/// Fast batch reader from physical VRAM via direct BAR1 aperture with PRAMIN fallback
pub fn readVramDwords(vdev: volta.VoltaDevice, target_addr: u64, out: []u32) void {
    const b1 = vdev.bar1_ptr orelse volta.getBar1Ptr();
    if (b1) |ptr| {
        if ((target_addr + out.len * 4) <= (vdev.bar1_size_mb * 1024 * 1024)) {
            const start_idx = target_addr / 4;
            for (out, 0..) |*w, i| {
                w.* = ptr[start_idx + i];
            }
            return;
        }
    }
    var addr = target_addr;
    var current_win: u64 = 0xFFFFFFFFFFFFFFFF;
    for (out) |*w| {
        const win_base = addr & ~@as(u64, 0xFFFF);
        if (win_base != current_win) {
            vdev.setBar0Window(win_base);
            current_win = win_base;
        }
        const in_win = @as(u32, @truncate(addr & 0xFFFF));
        w.* = vdev.rd(volta.PRAMIN_BASE + in_win);
        addr += 4;
    }
    if (current_win != 0xFFFFFFFFFFFFFFFF) {
        vdev.setBar0Window(0);
    }
}

/// Write bitfield value into 256-byte QMD descriptor array
pub fn setQmdBitfield(qmd: *[64]u32, hi: usize, lo: usize, val: u64) void {
    const total_bits = hi - lo + 1;
    const mask = if (total_bits >= 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(total_bits)) - 1;
    const masked_val = val & mask;

    const start_dword = lo / 32;
    const end_dword = hi / 32;
    const lo_shift = lo % 32;

    if (start_dword == end_dword) {
        const dw_mask = @as(u32, @truncate(mask << @intCast(lo_shift)));
        qmd[start_dword] = (qmd[start_dword] & ~dw_mask) | @as(u32, @truncate(masked_val << @intCast(lo_shift)));
    } else {
        const low_bits = 32 - lo_shift;
        const low_mask = (@as(u32, 1) << @intCast(low_bits)) - 1;
        qmd[start_dword] = (qmd[start_dword] & ~(@as(u32, low_mask << @intCast(lo_shift)))) | @as(u32, @truncate((masked_val & low_mask) << @intCast(lo_shift)));

        const high_val = masked_val >> @intCast(low_bits);
        const high_bits = (hi % 32) + 1;
        const high_mask = (@as(u32, 1) << @intCast(high_bits)) - 1;
        qmd[end_dword] = (qmd[end_dword] & ~high_mask) | @as(u32, @truncate(high_val & high_mask));
    }
}

/// Initialize GPU MMU Identity Page Tables in VRAM for Volta NV_MMU_VER2
pub fn initMmuPageTables(vdev: volta.VoltaDevice) void {
    // 1. Root Page Directory (PDE3 / Level 0)
    // Points to Level 1 table at PDB_L1_OFFSET (aperture 1 = VRAM, no_ats = 1 -> 0x22)
    var pdb_l0: [1024]u32 = [_]u32{0} ** 1024;
    const pde0_val: u64 = (PDB_L1_OFFSET >> 4) | 0x22;
    pdb_l0[0] = @as(u32, @truncate(pde0_val));
    pdb_l0[1] = @as(u32, @truncate(pde0_val >> 32));
    writeVramDwords(vdev, PDB_L0_OFFSET, &pdb_l0);

    // 2. Page Directory Level 1 (PDE2)
    // Points to Level 2 table at PDB_L2_OFFSET (aperture 1 = VRAM, no_ats = 1 -> 0x22)
    var pdb_l1: [1024]u32 = [_]u32{0} ** 1024;
    const pde1_val: u64 = (PDB_L2_OFFSET >> 4) | 0x22;
    pdb_l1[0] = @as(u32, @truncate(pde1_val));
    pdb_l1[1] = @as(u32, @truncate(pde1_val >> 32));
    writeVramDwords(vdev, PDB_L1_OFFSET, &pdb_l1);

    // 3. Page Directory Level 2 (PDE1, 512MB per entry)
    // Entry 0 covers VA 0 .. 512MB (where GPU_CONTROL_BASE 0x01000000 lives)
    // Entry 16 covers VA 8.0GB .. 8.5GB (0x200000000)
    var pdb_l2: [1024]u32 = [_]u32{0} ** 1024;
    const pde2_val: u64 = (PT_L3_OFFSET >> 4) | 0x22;
    pdb_l2[0 * 2 + 0] = @as(u32, @truncate(pde2_val));
    pdb_l2[0 * 2 + 1] = @as(u32, @truncate(pde2_val >> 32));
    pdb_l2[16 * 2 + 0] = @as(u32, @truncate(pde2_val));
    pdb_l2[16 * 2 + 1] = @as(u32, @truncate(pde2_val >> 32));
    writeVramDwords(vdev, PDB_L2_OFFSET, &pdb_l2);

    // 4. Page Table Level 3 (DUAL PDE / Level 3, 16 bytes per entry)
    // Entry 0 covers 0..2MB, Entry 8 covers 16MB .. 18MB (0x01000000 .. 0x01200000)
    // Points to small page table (4KB) at PT_L4_OFFSET
    var pt_l3: [1024]u32 = [_]u32{0} ** 1024;
    const dual_w0: u32 = 0x00000000; // Big PDE valid=0, priv=0 (allows small page table SPTE walk)
    const dual_w1: u32 = 0x00000000;
    const dual_pde_target: u64 = (PT_L4_OFFSET >> 4) | 0x02; // aperture_small = 1 (VRAM)
    const dual_w2: u32 = @as(u32, @truncate(dual_pde_target));
    const dual_w3: u32 = @as(u32, @truncate(dual_pde_target >> 32));

    inline for ([_]usize{ 0, 8 }) |e| {
        pt_l3[e * 4 + 0] = dual_w0;
        pt_l3[e * 4 + 1] = dual_w1;
        pt_l3[e * 4 + 2] = dual_w2;
        pt_l3[e * 4 + 3] = dual_w3;
    }
    writeVramDwords(vdev, PT_L3_OFFSET, &pt_l3);

    // 5. Page Table Level 4 (4KB PTEs at PT_L4_OFFSET, 8 bytes per entry)
    // Identity map 512 entries = 2MB (0x01000000 .. 0x01200000)
    var pt_l4: [1024]u32 = [_]u32{0} ** 1024;
    const base_paddr: u64 = 0x01000000;
    var i: usize = 0;
    while (i < 512) : (i += 1) {
        const paddr = base_paddr + @as(u64, i) * 4096;
        const pte_lo: u32 = @as(u32, @truncate((paddr >> 4) | 0x01)); // valid = 1, priv = 0, aperture = 0 (VRAM)
        const pte_hi: u32 = @as(u32, @truncate(paddr >> 36)); // kind = 0 (linear untiled pitch)
        pt_l4[i * 2 + 0] = pte_lo;
        pt_l4[i * 2 + 1] = pte_hi;
    }
    writeVramDwords(vdev, PT_L4_OFFSET, &pt_l4);

    // 6. Invalidate PDB in Hardware MMU & Flush TLBs
    const pdb_inv_addr = (PDB_L0_OFFSET >> 12) << 4;
    vdev.wr(NV_PMMU_INVALIDATE_PDB_LO, @as(u32, @truncate(pdb_inv_addr)));
    vdev.wr(NV_PMMU_INVALIDATE_PDB_HI, 0);
    vdev.wr(NV_PMMU_INVALIDATE_CMD, 0x80000003); // PAGE_ALL | ALL_PDB
    _ = vdev.rd(NV_PMMU_INVALIDATE_CMD);
}

/// Initialize PGRAPH Context Save Area, MMIO List, and Work Buffers in VRAM
/// Wait for PGRAPH to go idle (Nouveau gf100_gr_wait_idle: 0x40060c bit 0 clear).
fn grWaitIdle(vdev: volta.VoltaDevice) void {
    var poll: usize = 0;
    while (poll < 10000) : (poll += 1) {
        _ = vdev.rd(0x400700); // flush FIFO_ENGINE_STATUS
        if ((vdev.rd(0x000200) & 0x1000) == 0) return; // GR not enabled
        if ((vdev.rd(0x40060c) & 0x1) == 0) return; // GR not busy
        volta.stallMicroseconds(10);
    }
}

/// Play sw_ctx.bin context-register MMIO list via direct PGRAPH writes (Nouveau gf100_gr_mmio
/// during gf100_grctx_generate). 12-byte entries {u32 addr, u32 reserved(0), u32 data}, runs
/// pre-expanded (pitch=0). This populates per-context GR state (CB/attrib/pagepool sizes,
/// GPC/TPC/PPC config) so the WFI golden save captures a COMPLETE context. Without it the saved
/// golden image has no compute config -> FECS CTXCTL_ISR (code 0) on switch-in, SKED stuck at
/// WAIT_CWD_ACK. MUST run in the golden-gen window (after bind, before bundle/method, before save).
fn playGrInitContext(vdev: volta.VoltaDevice) void {
    const w = std.mem.bytesAsSlice(u32, @as([]align(@alignOf(u32)) const u8, @alignCast(FW_SW_CTX)));
    var i: usize = 0;
    while (i + 2 < w.len) : (i += 3) {
        vdev.wr(w[i], w[i + 2]); // addr <- data; w[i+1] is the reserved pitch field (always 0)
    }
}

/// Replay the complete GR-context config captured from the nvidia driver (identical silicon).
/// {u32 offset, u32 value} pairs. Fills the ~1150 GPC/TPC/PPC/FE config regs sw_ctx.bin omitted.
fn playGrConfigReplay(vdev: volta.VoltaDevice) void {
    const w = std.mem.bytesAsSlice(u32, @as([]align(@alignOf(u32)) const u8, @alignCast(FW_GR_CONFIG_REPLAY)));
    var i: usize = 0;
    while (i + 1 < w.len) : (i += 2) {
        vdev.wr(w[i], w[i + 1]);
    }
}

/// Play sw_bundle_init.bin as flat {addr,data} av pairs via the ICMD path
/// (Nouveau gf100_gr_icmd: 0x400208/0x400204/0x400200).
fn playGrInitBundle(vdev: volta.VoltaDevice) void {
    const w = std.mem.bytesAsSlice(u32, @as([]align(@alignOf(u32)) const u8, @alignCast(FW_SW_BUNDLE_INIT)));
    vdev.wr(0x400208, 0x80000000); // enter ICMD mode
    var i: usize = 0;
    while (i + 1 < w.len) : (i += 2) {
        const addr = w[i];
        vdev.wr(0x400204, w[i + 1]);
        vdev.wr(0x400200, addr);
        if ((addr & 0xffff) == 0xe100) grWaitIdle(vdev); // GO_IDLE bundle
        var poll: usize = 0;
        while (poll < 2000) : (poll += 1) { // wait ICMD busy (0x400700 bit 2) clear
            if ((vdev.rd(0x400700) & 0x00000004) == 0) break;
            volta.stallMicroseconds(5);
        }
    }
    vdev.wr(0x400208, 0x00000000); // exit ICMD mode
}

/// Play sw_method_init.bin as flat {raw_addr,data} av pairs via the MTHD path
/// (Nouveau gf100_gr_mthd: 0x40448c=data, 0x404488=0x80000000|raw_addr, where
/// raw_addr packs class in bits 15:0 and method_index in bits 31:16).
fn playGrInitMethod(vdev: volta.VoltaDevice) void {
    const w = std.mem.bytesAsSlice(u32, @as([]align(@alignOf(u32)) const u8, @alignCast(FW_SW_METHOD_INIT)));
    var i: usize = 0;
    while (i + 1 < w.len) : (i += 2) {
        vdev.wr(0x40448c, w[i + 1]);
        vdev.wr(0x404488, 0x80000000 | w[i]);
    }
}

/// Set once initGrPreInit has run; cleared on force_reset so a reset re-inits PGRAPH.
pub var gr_preinit_done: bool = false;

/// GPC MMU init (Nouveau gm200_gr_init_gpc_mmu). MUST precede the GPCCS/FECS falcon start —
/// otherwise FECS's boot-time HUB->GPC0 MMIO handshake never gets ack'd (bit 6 of 0x409400)
/// and FECS spins forever at ucode 0x0E45.
pub fn initGpcMmu(vdev: volta.VoltaDevice) void {
    vdev.wr(0x418880, vdev.rd(0x100c80) & 0xf0001fff);
    vdev.wr(0x418890, 0x00000000);
    vdev.wr(0x418894, 0x00000000);
    vdev.wr(0x4188b4, vdev.rd(0x100cc8));
    vdev.wr(0x4188b8, vdev.rd(0x100ccc));
    vdev.wr(0x4188b0, vdev.rd(0x100cc4));
}

/// PGRAPH pre-init that MUST complete before the GPCCS/FECS falcons are started
/// (Nouveau gf100_gr_init order: disable FIFO, GPC MMU, sw_nonctx, FE power, GPC/TPC
/// exceptions, CB config, enable FIFO). Idempotent; cleared on force_reset.
pub fn initGrPreInit(vdev: volta.VoltaDevice) void {
    if (gr_preinit_done) return;

    // 0. Disable PGRAPH FIFO access during initialization
    vdev.wr(0x400500, 0x00000000);

    // 0b. GPC MMU FIRST — un-blocks FECS boot (see initGpcMmu)
    initGpcMmu(vdev);

    // 1. Stream all 341 register pairs from sw_nonctx.bin (matching Nouveau gf100_gr_init)
    const words = std.mem.bytesAsSlice(u32, @as([]align(@alignOf(u32)) const u8, @alignCast(FW_SW_NONCTX)));
    var idx: usize = 0;
    while (idx + 1 < words.len) : (idx += 2) {
        vdev.wr(words[idx], words[idx + 1]);
    }

    // 2. Clear SCC RAM (Nouveau gf100_grctx_generate: 0x40802c = 1)
    vdev.wr(0x40802c, 0x00000001);

    // 3. Force Front-End power mode ON & ack all PGRAPH exception sources (Nouveau gf100.c:2401-2416)
    vdev.wr(0x404170, 0x00000012); // FE_PWR_MODE FORCE_ON
    vdev.wr(0x404000, 0xc0000000); // FE exception ack
    vdev.wr(0x404600, 0xc0000000); // MEMFMT exception ack
    vdev.wr(0x408030, 0xc0000000); // SCC exception ack
    vdev.wr(0x406018, 0xc0000000); // PD exception ack
    vdev.wr(0x404490, 0xc0000000); // PRI exception ack
    vdev.wr(0x405840, 0xc0000000); // DS exception ack
    vdev.wr(0x405844, 0x00ffffff); // DS exception mask

    // 3b. Initialize all GPCs, TPCs, and SMs (writes 0x504430=0x403f0000 etc. while GR is quiescent)
    volta_sm.initGpcTpcUnits(vdev);

    // Direct MMIO configuration of SKED, Bundle CB & Pagepool (matching Nouveau gf100_grctx_generate)
    vdev.wr(0x408004, @as(u32, @truncate(BUNDLE_CB_OFFSET >> 8)));
    vdev.wr(0x408008, 0x80000000 | (0x3000 >> 8));
    vdev.wr(0x418e24, @as(u32, @truncate(BUNDLE_CB_OFFSET >> 8)));
    vdev.wr(0x418e28, 0x80000000 | (0x3000 >> 8));
    vdev.wr(0x40800c, @as(u32, @truncate(PAGEPOOL_OFFSET >> 8)));
    vdev.wr(0x408010, 0x8007d800);
    vdev.wr(0x419004, @as(u32, @truncate(PAGEPOOL_OFFSET >> 8)));
    vdev.wr(0x419008, 0x8007d800);
    vdev.wr(0x4064c8, 0x01801680);
    vdev.wr(0x406500, 0x00000001);
    vdev.wr(0x418810, 0x80000000 | @as(u32, @truncate(ATTRIB_CB_OFFSET >> 12)));
    vdev.wr(0x419848, 0x10000000 | @as(u32, @truncate(ATTRIB_CB_OFFSET >> 12)));
    vdev.wr(0x419c2c, 0x10000000 | @as(u32, @truncate(ATTRIB_CB_OFFSET >> 12)));
    vdev.wr(0x419e00, 0x00000000 | @as(u32, @truncate(ATTRIB_CB_OFFSET >> 12)));
    vdev.wr(0x419e04, 0x80000000 | (0x10000 >> 7));

    // 4. Re-enable PGRAPH FIFO command acceptance (bit0=enable, bit16=0 prevents ctx desync)
    vdev.wr(0x400500, 0x00000001);

    gr_preinit_done = true;
}

pub fn initGrContext(vdev: volta.VoltaDevice) void {
    // PGRAPH pre-init (GPC MMU, sw_nonctx, exceptions, CB config). Normally already done by
    // bootstrapSec2Acr before the falcons start; idempotent no-op here once done.
    initGrPreInit(vdev);

    // 5. Enable PGRAPH interrupts
    vdev.wr(0x400100, 0xffffffff);
    vdev.wr(0x40013c, 0xffffffff);
    vdev.wr(0x400124, 0x00000002);

    // 6. Enable FECS & GPCCS Falcon interrupts (INTR_EN_SET)
    vdev.wr(0x409004, 0xffffffff); // Clear pending FECS interrupts
    vdev.wr(0x409010, 0xffffffff); // Enable FECS interrupts (INTR_EN_SET)
    vdev.wr(0x41a004, 0xffffffff); // Clear pending GPCCS interrupts
    vdev.wr(0x41a010, 0xffffffff); // Enable GPCCS interrupts (INTR_EN_SET)
    vdev.wr(0x409840, 0xffffffff); // Unmask FECS interrupts in PGRAPH

    // 5. Build MMIO List: register (addr, data) pairs for Falcon HUB playback
    const mmio_pairs = [_]u32{
        // --- Pagepool ---
        0x40800c, @as(u32, @truncate(PAGEPOOL_OFFSET >> 8)),
        0x408010, 0x8007d800,
        0x419004, @as(u32, @truncate(PAGEPOOL_OFFSET >> 8)),
        0x419008, 0x00000000,

        // --- Bundle Circular Buffer (12KB / 0x3000) ---
        0x408004, @as(u32, @truncate(BUNDLE_CB_OFFSET >> 8)),
        0x408008, 0x80000000 | (0x3000 >> 8),
        0x418e24, @as(u32, @truncate(BUNDLE_CB_OFFSET >> 8)),
        0x418e28, 0x80000000 | (0x3000 >> 8),
        0x4064c8, 0x01801680, // state_limit 0x180, token_limit 0x1680

        // --- Attrib Circular Buffer (64KB / 0x10000) ---
        0x418810, 0x80000000 | @as(u32, @truncate(ATTRIB_CB_OFFSET >> 12)),
        0x419848, 0x10000000 | @as(u32, @truncate(ATTRIB_CB_OFFSET >> 12)),
        0x419c2c, 0x10000000 | @as(u32, @truncate(ATTRIB_CB_OFFSET >> 12)),
        0x419e00, 0x00000000 | @as(u32, @truncate(ATTRIB_CB_OFFSET >> 12)),
        0x419e04, 0x80000000 | (0x10000 >> 7),
    };
    writeVramDwords(vdev, MMIO_LIST_OFFSET, &mmio_pairs);

    // 2. Build GRCTX Header (matching Nouveau gf100_gr_chan_bind)
    var grctx_hdr: [64]u32 = [_]u32{0} ** 64;
    grctx_hdr[0x10 / 4] = @as(u32, @truncate(mmio_pairs.len / 2)); // mmio_nr / 2 (pair count)
    grctx_hdr[0x14 / 4] = @as(u32, @truncate(MMIO_LIST_OFFSET)); // lower_32(mmio_vma)
    grctx_hdr[0x18 / 4] = @as(u32, @truncate(MMIO_LIST_OFFSET >> 32)); // upper_32(mmio_vma)
    grctx_hdr[0x1c / 4] = 1;
    // Header must live where inst[0x210] points (ctx->addr + CB_RESERVED), i.e.
    // GRCTX_DATA_OFFSET — that's where FECS loads/validates the context header.
    // (nouveau gf100_gr_chan_new writes the header at ctx->addr + CB_RESERVED.)
    writeVramDwords(vdev, GRCTX_DATA_OFFSET, &grctx_hdr);

    // 3. NV_PGRAPH_FE_PWR_MODE_AUTO (Nouveau ctxgf100.c:1463) — must be AUTO, not FORCE_ON,
    // for FE's idle-detect to report true drain during the bind/main/golden-save sequence.
    // Restore FORCE_ON before returning: nouveau only holds AUTO transiently inside the
    // golden-context-generate call. Leaving it AUTO lets FE clock-gate while idle between
    // the runlist/USERD/CWD writes that follow, and the next raw MMIO access behind FE can
    // physically stall BAR0 on real silicon (verified live 2026-10-10: full node hang,
    // including the unrelated MCP telemetry channel, recoverable only by power cycle).
    vdev.wr(0x404170, 0x00000010);
    vdev.wr(0x404170, 0x00000012);
}

/// Initialize the 4KB Channel Instance Block (RAMFC) in VRAM
pub fn initInstanceBlock(vdev: volta.VoltaDevice, enable_pgraph: bool) void {
    _ = enable_pgraph;
    var inst: [1024]u32 = [_]u32{0} ** 1024;

    // RAMFC values for Volta GV100 (matching nouveau gv100_chan_ramfc_write)
    inst[0x008 / 4] = @as(u32, @truncate(USERD_OFFSET));
    inst[0x00C / 4] = @as(u32, @truncate(USERD_OFFSET >> 32));
    inst[0x010 / 4] = 0x0000FACE; // RAMFC sync magic
    inst[0x030 / 4] = 0x7FFFF902; // Aperture config
    inst[0x048 / 4] = @as(u32, @truncate(RING_OFFSET));
    inst[0x04C / 4] = @as(u32, @truncate(RING_OFFSET >> 32)) | (10 << 16); // 1024 entries (ilog2(1024) = 10)
    inst[0x084 / 4] = 0x20400000;
    inst[0x094 / 4] = 0x30000FFF;
    inst[0x09C / 4] = 0x00000100;
    inst[0x0AC / 4] = 0x0001001F; // BIT(16) ENG_CTX_VALID + Subchannels 0..4 valid (Nouveau gv100_ectx_bind)
    inst[0x0B8 / 4] = 0xF8000000;
    inst[0x0E4 / 4] = 0x00000020; // Privileged channel
    inst[0x0E8 / 4] = 0x00000000; // Channel 0
    inst[0x0F4 / 4] = 0x00001100; // Fetch enable + priv
    inst[0x0F8 / 4] = 0x10003080;
    inst[0x0FC / 4] = 0x10000010;

    // GPU MMU Root Page Directory Base (PDB)
    // base = BIT(10) (VER2) | BIT(11) (64KB) | pdb_addr
    inst[0x200 / 4] = @as(u32, @truncate(PDB_L0_OFFSET)) | (1 << 10) | (1 << 11);
    inst[0x204 / 4] = @as(u32, @truncate(PDB_L0_OFFSET >> 32));
    inst[0x208 / 4] = 0xFFFFFFFF; // limit - 1 (lower 32)
    inst[0x20C / 4] = 0x0001FFFF; // limit - 1 (upper 17 bits for 49-bit VA space)

    // PGRAPH Context pointer (points to ctx->addr + CB_RESERVED | 4 per Nouveau ctxgf100.c:1488)
    inst[0x210 / 4] = @as(u32, @truncate(GRCTX_DATA_OFFSET)) | 4;
    inst[0x214 / 4] = @as(u32, @truncate(GRCTX_DATA_OFFSET >> 32));
    inst[0x218 / 4] = 0x00000000;
    inst[0x21C / 4] = 0x00000000;

    // Subcontext Table (64 subcontexts, 16 bytes each at 0x2A0)
    inst[0x298 / 4] = 1; // subcontext 0 valid
    inst[0x29C / 4] = 0;
    inst[0x2A0 / 4] = inst[0x200 / 4];
    inst[0x2A4 / 4] = inst[0x204 / 4];
    inst[0x2A8 / 4] = 0;

    var s: usize = 1;
    while (s < 64) : (s += 1) {
        inst[(0x2A0 + s * 0x10) / 4] = 0x00000001;
        inst[(0x2A4 + s * 0x10) / 4] = 0x00000001;
        inst[(0x2A8 + s * 0x10) / 4] = 0x00000000;
    }

    writeVramDwords(vdev, INST_BLOCK_OFFSET, &inst);
}

/// Initialize USERD Block in VRAM (512 bytes)
pub fn initUserd(vdev: volta.VoltaDevice) void {
    var userd: [128]u32 = [_]u32{0} ** 128;
    writeVramDwords(vdev, USERD_OFFSET, &userd);
}

/// Bind Channel Instance Block to Falcon FECS and perform WFI Golden Context Save
pub fn bindAndSaveGrContext(vdev: volta.VoltaDevice) bool {
    const inst_pfn = @as(u32, @truncate(INST_BLOCK_OFFSET >> 12));
    const inst_arg: u32 = 0x80000000 | inst_pfn; // 0x80001000

    // 0. Configure Falcon DMA / Memory Interface for FECS (0x409xxx)
    vdev.wr(0x409054, 0x40000001); // DMA_BURST: 32B burst & physical transactions
    vdev.wr(0x409010, (1 << 10) | (1 << 8)); // Unmask Host Doorbell (bit 10) & Subintr (bit 8)
    vdev.wr(0x409018, 0x0001ffff); // Route interrupts to Falcon core

    // 1. Ensure GRCTX Header validity at GRCTX_DATA_OFFSET = ctx->addr + CB_RESERVED,
    // where inst[0x210] points and FECS reads the header (Nouveau gf100_gr_chan_new)
    vdev.writeVramU32(GRCTX_DATA_OFFSET + 0x1c, 1);
    vdev.writeVramU32(GRCTX_DATA_OFFSET + 0x20, 0);
    vdev.writeVramU32(GRCTX_DATA_OFFSET + 0x28, 0);
    vdev.writeVramU32(GRCTX_DATA_OFFSET + 0x2c, 0);

    // 2. Clear FECS interrupt/completion status (bits 4 and 5 in 0x409800)
    vdev.wr(NV_PGRAPH_FECS_INTR, vdev.rd(NV_PGRAPH_FECS_INTR) & ~@as(u32, 0x00000030));

    // 3. Configure FECS completion routing (0x30) and issue FECS_CMD_BIND_POINTER (0x03) with inst_arg
    vdev.wr(0x409840, 0x00000030);
    vdev.wr(NV_PGRAPH_FECS_CMD_ARG0, inst_arg);
    vdev.wr(NV_PGRAPH_FECS_CMD, FECS_CMD_BIND_POINTER);

    // 4. Poll 0x409800: bit 4 (0x10) = success, bit 5 (0x20) = error
    var bind_poll: usize = 0;
    var bind_ok = false;
    while (bind_poll < 5000) : (bind_poll += 1) {
        const stat = vdev.rd(NV_PGRAPH_FECS_INTR);
        if ((stat & 0xFFFF0000) == 0xBADF0000 or (stat & 0xFFFF0000) == 0xBAD00000) break; // PRI bus fault
        if ((stat & 0x00000020) != 0) break; // Error
        if ((stat & 0x00000010) != 0) {
            bind_ok = true;
            vdev.wr(NV_PGRAPH_FECS_INTR, stat & 0x00000010); // Ack
            break;
        }
        volta.stallMicroseconds(10);
    }
    global_state.fecs_bind_ok = bind_ok;

    // 4b. Configure CWD, DIST tables, DS/PD TPC masks, SKED, sw_bundle_init, and sw_method_init
    // between BIND and WFI_GOLDEN_SAVE (matching golden_gr_init_fullspec.txt lines 12184..17616)
    // so PGRAPH FE's Method RAM (0xC3C0) and the golden context image are fully populated.
    if (bind_ok) {
        vdev.wr(0x404170, 0x00000012); // FE_PWR_MODE FORCE_ON
        vdev.wr(0x404154, 0x00000000); // PRI_FE_GO_IDLE_ON_STATUS = 0
        volta.stallMicroseconds(10);
        volta_sm.initCwdAndSked(vdev);
        playGrInitBundle(vdev);
        grWaitIdle(vdev);
        playGrInitMethod(vdev);
        grWaitIdle(vdev);
        vdev.wr(0x404170, 0x00000010); // FE_PWR_MODE AUTO for WFI drain
        volta.stallMicroseconds(10);
        grWaitIdle(vdev);
    }

    // 5. Issue FECS_CMD_WFI_GOLDEN_SAVE (0x09) with inst_arg (golden_gr_init_fullspec.txt line 17615)
    vdev.wr(NV_PGRAPH_FECS_INTR, vdev.rd(NV_PGRAPH_FECS_INTR) & ~@as(u32, 0x00000003));
    vdev.wr(0x409840, 0x00000003);
    vdev.wr(NV_PGRAPH_FECS_CMD_ARG0, inst_arg);
    vdev.wr(NV_PGRAPH_FECS_CMD, FECS_CMD_WFI_GOLDEN_SAVE);

    // 6. Poll 0x409800: bit 0 (0x01) = success, bit 1 (0x02) = error (2000ms per Nouveau nvkm_msec)
    var save_poll: usize = 0;
    var save_ok = false;
    while (save_poll < 200000) : (save_poll += 1) {
        const stat = vdev.rd(NV_PGRAPH_FECS_INTR);
        if ((stat & 0xFFFF0000) == 0xBADF0000 or (stat & 0xFFFF0000) == 0xBAD00000) break; // PRI bus fault
        if ((stat & 0x00000002) != 0) break; // Error
        if ((stat & 0x00000001) != 0) {
            save_ok = true;
            vdev.wr(NV_PGRAPH_FECS_INTR, stat & 0x00000001); // Ack
            break;
        }
        volta.stallMicroseconds(10);
    }
    global_state.fecs_save_ok = save_ok;

    // 7. Golden post-save context restore & activation (golden_gr_init_fullspec.txt lines 17869..17877)
    // Re-bind instance block pointer to FECS
    vdev.wr(NV_PGRAPH_FECS_INTR, vdev.rd(NV_PGRAPH_FECS_INTR) & ~@as(u32, 0x00000033));
    vdev.wr(0x409840, 0x00000030);
    vdev.wr(NV_PGRAPH_FECS_CMD_ARG0, inst_arg);
    vdev.wr(NV_PGRAPH_FECS_CMD, FECS_CMD_BIND_POINTER);
    var rebind_poll: usize = 0;
    while (rebind_poll < 5000) : (rebind_poll += 1) {
        const stat = vdev.rd(NV_PGRAPH_FECS_INTR);
        if ((stat & 0x00000010) != 0) {
            vdev.wr(NV_PGRAPH_FECS_INTR, stat & 0x00000010);
            break;
        }
        volta.stallMicroseconds(10);
    }

    // Issue FECS_CMD_START_CTXSW (0x00000039) to LOAD / RESTORE CONTEXT into PGRAPH
    vdev.wr(NV_PGRAPH_FECS_INTR, vdev.rd(NV_PGRAPH_FECS_INTR) & ~@as(u32, 0x00000003));
    vdev.wr(0x409840, 0x00000001); // CTX_SW_FLAGS: Load context
    vdev.wr(NV_PGRAPH_FECS_CMD_ARG0, 0x00000039);
    vdev.wr(NV_PGRAPH_FECS_CMD, FECS_CMD_START_CTXSW);
    var load_poll: usize = 0;
    while (load_poll < 50000) : (load_poll += 1) {
        const stat = vdev.rd(NV_PGRAPH_FECS_INTR);
        if ((stat & 0xFFFF0000) == 0xBADF0000) break;
        if ((stat & 0x00000002) != 0) break;
        if ((stat & 0x00000001) != 0) {
            vdev.wr(NV_PGRAPH_FECS_INTR, stat & 0x00000001);
            break;
        }
        volta.stallMicroseconds(10);
    }

    // Ack CTXCTL & clear interrupt latches
    vdev.wr(0x409804, 0x00000001);
    vdev.wr(0x409c20, 0x00000001);
    vdev.wr(0x409c24, 0x00000001);
    vdev.wr(0x400100, 0x00080000);

    // 8. Restore FE_PWR_MODE FORCE_ON and set CURR_CTX with VALID bit 31
    vdev.wr(0x404170, 0x00000012);
    vdev.wr(NV_PGRAPH_FECS_CURR_CTX, 0x80000000 | inst_pfn);

    return bind_ok;
}

/// Initialize Runlist Buffer in VRAM with Volta TSG/CGRP Header (16B) + Channel Entry (16B)
pub fn initRunlist(vdev: volta.VoltaDevice) void {
    const cgrp_w0: u32 = (128 << 24) | (3 << 16) | 0x00000001; // TSG / CGRP header
    const runlist_entries = [8]u32{
        // Entry 0: CGRP Header (16 bytes = 4 dwords)
        cgrp_w0,
        1, // 1 channel in this CGRP
        0, // cgrp id 0
        0,
        // Entry 1: Channel 0 Entry (16 bytes = 4 dwords)
        @as(u32, @truncate(USERD_OFFSET)),
        @as(u32, @truncate(USERD_OFFSET >> 32)),
        @as(u32, @truncate(INST_BLOCK_OFFSET)),
        @as(u32, @truncate(INST_BLOCK_OFFSET >> 32)),
    };
    writeVramDwords(vdev, RUNLIST_OFFSET, &runlist_entries);
}

/// Commit Runlist 0 to hardware command processor
pub fn commitRunlist(vdev: volta.VoltaDevice) bool {
    // 1. Unblock Runlist 0
    vdev.wr(NV_PFIFO_RUNLIST_ALLOW, 0);

    // 2. Set target address (VRAM = target 0)
    const runl_pfn = @as(u32, @truncate(RUNLIST_OFFSET >> 12));
    vdev.wr(NV_PFIFO_RUNLIST_BASE, runl_pfn);

    // 3. Trigger commit: (runl_id << 20) | count (runl_id = 0, count = 2)
    // RUNLIST_SUBMIT = (runlist_id<<20) | length. Golden trace: the COMPUTE channel is submitted on
    // RUNLIST 0 with 0x00000002 (the 0xc00000 writes were the driver scanning OTHER engines' runlists,
    // not the compute channel). So runlist_id=0, length=2.
    vdev.wr(NV_PFIFO_RUNLIST_TRIGGER, (0 << 20) | 2);
    _ = vdev.rd(NV_PFIFO_RUNLIST_TRIGGER);

    // 4. Poll until pending bit 20 clears in 0x002284
    var poll: usize = 0;
    while (poll < 1000) : (poll += 1) {
        if ((vdev.rd(NV_PFIFO_RUNLIST_PENDING) & 0x00100000) == 0) return true;
        volta.stallMicroseconds(10);
    }
    return false;
}

/// Build QMDv02 Compute Descriptor for Volta sm_70
pub fn buildComputeQmd(kernel_paddr: u64, sem_paddr: u64, sem_val: u32, grid_x: u32, block_x: u32, has_cbuf: bool) [64]u32 {
    var qmd: [64]u32 = [_]u32{0} ** 64;

    // Architecture & Versioning (Volta sm_70 QMDv02_02)
    setQmdBitfield(&qmd, 579, 576, 2); // QMD_VERSION = 2 (Mesa sm_70)
    setQmdBitfield(&qmd, 583, 580, 2); // QMD_MAJOR_VERSION = 2
    setQmdBitfield(&qmd, 1023, 1016, 0x70); // SASS_VERSION = 0x70 (Volta sm_70)

    // Compute Scheduler Flags & Group ID (Mesa sm_70 clc3c0qmd.h)
    setQmdBitfield(&qmd, 133, 128, 0); // QMD_GROUP_ID = 0 (Mesa sm_70)
    setQmdBitfield(&qmd, 134, 134, 1); // SM_GLOBAL_CACHING_ENABLE = 1
    setQmdBitfield(&qmd, 140, 140, 0); // REQUIRE_SCHEDULING_PCAS = 0 (immediate hardware dispatch per Mesa gv100_compute_setup_launch_desc)
    // CWD Reference Counter binding & Credit Management (clc3c0qmd.h)
    setQmdBitfield(&qmd, 357, 352, 0); // CWD_REFERENCE_COUNT_ID = 0 (disabled per Mesa)
    setQmdBitfield(&qmd, 365, 358, 0); // CWD_REFERENCE_COUNT_DELTA_MINUS_ONE = 0
    setQmdBitfield(&qmd, 366, 366, 0); // RELEASE_MEMBAR_TYPE = 0 (FE_NONE per Mesa)
    setQmdBitfield(&qmd, 367, 367, 0); // CWD_REFERENCE_COUNT_INCR_ENABLE = 0 (disabled per Mesa)
    setQmdBitfield(&qmd, 369, 368, 0); // CWD_MEMBAR_TYPE = 0 (L1_NONE per Mesa)
    setQmdBitfield(&qmd, 371, 371, 0); // CWD_REFERENCE_COUNT_DECR_ENABLE = 0 (disabled per Mesa - unblocks WAIT_CWD_ACK)
    setQmdBitfield(&qmd, 378, 378, 1); // API_VISIBLE_CALL_LIMIT = 1 (NO_CHECK per Mesa)
    setQmdBitfield(&qmd, 382, 382, 0); // SAMPLER_INDEX = 0 (INDEPENDENTLY per Mesa)
    setQmdBitfield(&qmd, 959, 955, if (has_cbuf) 1 else 0); // BARRIER_COUNT (0 for empty kernel, 1 for vector kernel)

    setQmdBitfield(&qmd, 186, 186, 1); // INVALIDATE_TEXTURE_HEADER_CACHE = 1
    setQmdBitfield(&qmd, 187, 187, 1); // INVALIDATE_TEXTURE_SAMPLER_CACHE = 1
    setQmdBitfield(&qmd, 188, 188, 1); // INVALIDATE_TEXTURE_DATA_CACHE = 1
    setQmdBitfield(&qmd, 189, 189, 1); // INVALIDATE_SHADER_DATA_CACHE = 1
    setQmdBitfield(&qmd, 190, 190, 1); // INVALIDATE_INSTRUCTION_CACHE = 1 (forces SM to fetch fresh SASS from VRAM)
    setQmdBitfield(&qmd, 191, 191, 1); // INVALIDATE_SHADER_CONSTANT_CACHE = 1

    // Constant Buffer 0 (cbuf_0 driver parameters)
    if (has_cbuf) {
        setQmdBitfield(&qmd, 640, 640, 1); // CONSTANT_BUFFER_VALID_0 = 1
        setQmdBitfield(&qmd, 1055, 1024, CBUF0_OFFSET & 0xFFFFFFFF);
        setQmdBitfield(&qmd, 1072, 1056, (CBUF0_OFFSET >> 32) & 0x1FFFF);
        setQmdBitfield(&qmd, 1074, 1074, 1); // CONSTANT_BUFFER_INVALIDATE_0 = 1
        setQmdBitfield(&qmd, 1087, 1075, 23); // 23 * 16 = 368 bytes (units of 16B)
    } else {
        setQmdBitfield(&qmd, 640, 640, 0); // CONSTANT_BUFFER_VALID_0 = 0
        setQmdBitfield(&qmd, 1074, 1074, 0);
        setQmdBitfield(&qmd, 1087, 1075, 0);
    }

    // Shared Memory Configuration (Mesa defaults for Volta sm_70)
    setQmdBitfield(&qmd, 561, 544, 0); // SHARED_MEMORY_SIZE = 0 bytes
    setQmdBitfield(&qmd, 568, 562, 3); // MIN_SM_CONFIG_SHARED_MEM_SIZE = 3 (8KB)
    setQmdBitfield(&qmd, 575, 569, 25); // MAX_SM_CONFIG_SHARED_MEM_SIZE = 25 (96KB)
    setQmdBitfield(&qmd, 663, 657, 3); // TARGET_SM_CONFIG_SHARED_MEM_SIZE = 3 (8KB)

    // Shader Local Memory & Program Prefetch
    setQmdBitfield(&qmd, 951, 928, 0); // SHADER_LOCAL_MEMORY_LOW_SIZE = 0
    setQmdBitfield(&qmd, 983, 960, 0); // SHADER_LOCAL_MEMORY_HIGH_SIZE = 0
    setQmdBitfield(&qmd, 991, 984, 32); // REGISTER_COUNT = 32 (Mesa sm_70 granularity)
    // bits 992..1015 = SHADER_LOCAL_MEMORY_CRS_SIZE (Call-Return Stack size: 0x800 = 2048B per Mesa nve4_compute.c:661).
    // 0 caused RET_EMPTY_STACK_ERROR (0x3) because the warp had 0 bytes of call stack allocated.
    setQmdBitfield(&qmd, 1015, 992, 0x800); // SHADER_LOCAL_MEMORY_CRS_SIZE = 0x800 (2048 bytes)

    // Grid Dimensions
    setQmdBitfield(&qmd, 415, 384, grid_x); // CTA_RASTER_WIDTH
    setQmdBitfield(&qmd, 431, 416, 1); // CTA_RASTER_HEIGHT
    setQmdBitfield(&qmd, 463, 448, 1); // CTA_RASTER_DEPTH

    // Block / Thread Dimensions
    setQmdBitfield(&qmd, 607, 592, block_x); // CTA_THREAD_DIMENSION0 (e.g. 32 threads)
    setQmdBitfield(&qmd, 623, 608, 1); // CTA_THREAD_DIMENSION1
    setQmdBitfield(&qmd, 639, 624, 1); // CTA_THREAD_DIMENSION2
    setQmdBitfield(&qmd, 656, 648, 32); // REGISTER_COUNT_V = 32 (Mesa sm_70 granularity)
    setQmdBitfield(&qmd, 671, 664, 0); // FREE_CTA_SLOTS_EMPTY_SM = 0 (unconstrained per Mesa)
    setQmdBitfield(&qmd, 703, 672, 0); // SM_DISABLE_MASK_LOWER = 0
    setQmdBitfield(&qmd, 735, 704, 0); // SM_DISABLE_MASK_UPPER = 0

    // Kernel Machine Code Program Address. bits 256..287 = PROGRAM_OFFSET = entry offset within the
    // program = 0 (kernel entry is the first instruction). Kyaotik was writing kernel_paddr>>8 here
    // (mislabeled "prefetch") -> warp entry VA = PROGRAM_ADDRESS + 0x10080 -> fetched zeros -> RET_EMPTY_STACK.
    setQmdBitfield(&qmd, 287, 256, 0); // PROGRAM_OFFSET = 0
    setQmdBitfield(&qmd, 1567, 1536, kernel_paddr & 0xFFFFFFFF); // PROGRAM_ADDRESS_LOWER
    setQmdBitfield(&qmd, 1584, 1568, (kernel_paddr >> 32) & 0x1FFFF); // PROGRAM_ADDRESS_UPPER

    // Release Semaphore (QMDv02 Layout)
    setQmdBitfield(&qmd, 138, 138, 1); // SEMAPHORE_RELEASE_ENABLE0 = 1
    setQmdBitfield(&qmd, 767, 736, sem_paddr & 0xFFFFFFFF); // RELEASE0_ADDRESS_LOWER
    setQmdBitfield(&qmd, 775, 768, (sem_paddr >> 32) & 0xFF); // RELEASE0_ADDRESS_UPPER
    setQmdBitfield(&qmd, 799, 799, 1); // RELEASE0_STRUCTURE_SIZE = 1 (ONE_WORD)
    setQmdBitfield(&qmd, 831, 800, sem_val); // RELEASE0_PAYLOAD

    return qmd;
}

/// Create Pushbuffer Packet: increasing method (SEC_OP=1, bit 29); matches working header 0x20050017
pub inline fn makePacket(subc: u32, mthd: u32, count: u32) u32 {
    return (2 << 28) | (count << 16) | (subc << 13) | (mthd & 0x1FFF);
}

/// Create Pushbuffer Packet: non-increasing method (typ=6); NVC0_FIFO_PKHDR_NI
pub inline fn makePacketNi(subc: u32, mthd: u32, count: u32) u32 {
    return 0x60000000 | (count << 16) | (subc << 13) | (mthd & 0x1FFF);
}

/// Build Host Semaphore Pushbuffer on Subchannel 0 (Atomic 4-word increasing packet)
pub fn buildHostPushbuffer(sem_paddr: u64, payload: u32) [5]u32 {
    return [5]u32{
        // Increasing packet on subch 0 starting at SEMAPHOREA (0x10 >> 2 = 0x04)
        // typ = 1 (increasing, 2<<28), count = 4, subc = 0, mthd = 0x04 -> 0x20040004
        0x20040004,
        @as(u32, @truncate(sem_paddr >> 32)) & 0xFF,
        @as(u32, @truncate(sem_paddr)) & 0xFFFFFFFC,
        payload,
        (1 << 24) | 0x02, // RELEASE_SIZE_4BYTE | OPERATION_RELEASE
    };
}

/// Build Command Pushbuffer for Compute Dispatch matching Volta NVC3C0 specification (118 DWORDs)
pub fn buildComputePushbuffer(qmd_paddr: u64) [118]u32 {
    const local_window: u64 = @as(u64, 0x7293) << 32;
    const shared_window: u64 = @as(u64, 0x7294) << 32;
    var buf: [118]u32 = undefined;
    var idx: usize = 0;

    // 1. Bind subchannel 1 to VOLTA_COMPUTE_A (0xC3C0)
    buf[idx] = makePacket(1, MTHD_SET_OBJECT, 1);
    idx += 1;
    buf[idx] = VOLTA_COMPUTE_A;
    idx += 1;

    // 2. Shader local memory window (0x07B0 UPPER, 0x07B4 LOWER)
    buf[idx] = makePacket(1, MTHD_SET_SHADER_LOCAL_MEMORY_WINDOW_A, 1);
    idx += 1;
    buf[idx] = @as(u32, @truncate(local_window >> 32));
    idx += 1;
    buf[idx] = makePacket(1, MTHD_SET_SHADER_LOCAL_MEMORY_WINDOW_B, 1);
    idx += 1;
    buf[idx] = @as(u32, @truncate(local_window));
    idx += 1;

    // 3. Shader shared memory window (0x02A0 UPPER, 0x02A4 LOWER)
    buf[idx] = makePacket(1, MTHD_SET_SHADER_SHARED_MEMORY_WINDOW_A, 1);
    idx += 1;
    buf[idx] = @as(u32, @truncate(shared_window >> 32));
    idx += 1;
    buf[idx] = makePacket(1, MTHD_SET_SHADER_SHARED_MEMORY_WINDOW_B, 1);
    idx += 1;
    buf[idx] = @as(u32, @truncate(shared_window));
    idx += 1;

    // 4. Shader local memory address (0x0790 UPPER, 0x0794 LOWER)
    // Placed at 0x01040000 (inside the 2MB page table mapped range 0x01000000..0x01200000, 32KB aligned)
    buf[idx] = makePacket(1, MTHD_SET_SHADER_LOCAL_MEMORY_A, 1);
    idx += 1;
    buf[idx] = 0x00000000;
    idx += 1;
    buf[idx] = makePacket(1, MTHD_SET_SHADER_LOCAL_MEMORY_B, 1);
    idx += 1;
    buf[idx] = 0x01040000;
    idx += 1;

    // 5. Shader local memory non-throttled size & max SMs (0x02E4, 0x02E8, 0x02EC)
    buf[idx] = makePacket(1, MTHD_SET_SHADER_LOCAL_MEMORY_NON_THROTTLED_A, 1);
    idx += 1;
    buf[idx] = 0x00000000;
    idx += 1;
    buf[idx] = makePacket(1, MTHD_SET_SHADER_LOCAL_MEMORY_NON_THROTTLED_B, 1);
    idx += 1;
    buf[idx] = 0x00020000;
    idx += 1;
    buf[idx] = makePacket(1, MTHD_SET_SHADER_LOCAL_MEMORY_NON_THROTTLED_C, 1);
    idx += 1;
    buf[idx] = 0x00000044;
    idx += 1; // 68 SMs

    // 6. Set SPA Architecture Version (sm_70: 0x0700)
    buf[idx] = makePacket(1, MTHD_SET_SPA_VERSION, 1);
    idx += 1;
    buf[idx] = 0x0700;
    idx += 1;

    // 7. Invalidate shader caches without WFI
    buf[idx] = makePacket(1, MTHD_INVALIDATE_SHADER_CACHES_NO_WFI, 1);
    idx += 1;
    buf[idx] = 0x00001011;
    idx += 1;

    // 8. Class & Version
    buf[idx] = makePacket(1, MTHD_SET_COMPUTE_CLASS_VERSION, 1);
    idx += 1;
    buf[idx] = 0xC3C0C3C0;
    idx += 1;
    buf[idx] = makePacket(1, MTHD_SET_QMD_VERSION, 1);
    idx += 1;
    buf[idx] = 0x00020002;
    idx += 1;

    // 8b. CWD Reference Counters (Mesa GV100 nve4_compute.c:113)
    buf[idx] = makePacketNi(1, MTHD_SET_CWD_REF_COUNTER, 64);
    idx += 1;
    var rci: u32 = 64;
    while (rci > 0) {
        rci -= 1;
        buf[idx] = 0x00038000 | rci;
        idx += 1;
    }
    buf[idx] = makePacket(1, MTHD_WAIT_FOR_IDLE, 1);
    idx += 1;
    buf[idx] = 0;
    idx += 1;

    // 9. Scheduler & CWD Configuration (Mesa GV100)
    buf[idx] = makePacket(1, MTHD_SET_CWD_SLOT_COUNT, 1);
    idx += 1;
    buf[idx] = 0x00000044;
    idx += 1; // 68 SM slots (matches TOTAL_SM)
    buf[idx] = makePacket(1, MTHD_INVALIDATE_SKED_CACHES, 1);
    idx += 1;
    buf[idx] = 0x00000001;
    idx += 1;
    buf[idx] = makePacket(1, MTHD_SET_SKED_CACHE_CONTROL, 1);
    idx += 1;
    buf[idx] = 0x00000001;
    idx += 1;

    // NVIDIA libcuda.so launch init handshake (FUN_005ab930 lines 185-186)
    buf[idx] = makePacket(1, MTHD_SET_RESERVED_SW_METHOD07, 1);
    idx += 1;
    buf[idx] = 1;
    idx += 1;
    buf[idx] = makePacket(1, MTHD_SET_RESERVED_SW_METHOD09, 1);
    idx += 1;
    buf[idx] = 1;
    idx += 1;

    // NVIDIA libcuda.so span overflow area & launch handshake (FUN_005ab930 lines 190-215)
    buf[idx] = makePacket(1, MTHD_SET_VALID_SPAN_OVERFLOW_AREA_A, 3);
    idx += 1;
    buf[idx] = 0;
    idx += 1; // Area A (upper 32-bits)
    buf[idx] = 0;
    idx += 1; // Area B (lower 32-bits)
    buf[idx] = 0;
    idx += 1; // Area C (size/limit)
    buf[idx] = makePacket(1, MTHD_SET_RESERVED_SW_METHOD04, 1);
    idx += 1;
    buf[idx] = 1;
    idx += 1;

    // 10. Enclose dispatch in SET_RENDER_ENABLE_OVERRIDE (Mesa nvk_cmd_dispatch.c:394)
    buf[idx] = makePacket(1, MTHD_SET_RENDER_ENABLE_OVERRIDE, 1);
    idx += 1;
    buf[idx] = 1;
    idx += 1; // MODE_ALWAYS_RENDER

    // 11. Send PCAS A: QMD address shifted by 8 (256-byte aligned)
    buf[idx] = makePacket(1, MTHD_SEND_PCAS_A, 1);
    idx += 1;
    buf[idx] = @as(u32, @truncate(qmd_paddr >> 8));
    idx += 1;

    // 12. Volta Native Hardware Launch: SEND_SIGNALING_PCAS_B (0x02BC = 0x00000003)
    buf[idx] = makePacket(1, MTHD_SEND_SIGNALING_PCAS_B, 1);
    idx += 1;
    buf[idx] = PCAS_SIGNALING_SCHEDULE_INVALIDATE;
    idx += 1; // 0x3 (INVALIDATE | SCHEDULE)

    // 13. Restore render enable (Mesa nvk_cmd_dispatch.c:409)
    // NOTE: DO NOT emit MTHD_WAIT_FOR_IDLE (0x0110). Completion is signaled asynchronously
    // via VRAM semaphore release polled by the CPU.
    buf[idx] = makePacket(1, MTHD_SET_RENDER_ENABLE_OVERRIDE, 1);
    idx += 1;
    buf[idx] = 0;
    idx += 1; // MODE_USE_RENDER_ENABLE

    std.debug.assert(idx == 118);
    return buf;
}

/// Read the bisection marker back through the BAR0 PRAMIN window (same path checkStop writes).
pub fn readCheckpointPramin(dev: volta.VoltaDevice) u32 {
    dev.setBar0Window(CHECKPOINT_OFFSET & ~@as(u64, 0xFFFF));
    const v = dev.rd(volta.PRAMIN_BASE + @as(u32, @truncate(CHECKPOINT_OFFSET & 0xFFFC)));
    dev.setBar0Window(0);
    return v;
}

fn checkStop(dev: volta.VoltaDevice, stop_at_opt: ?u32, step: u32) !void {
    // Marker goes through the BAR0 PRAMIN window, never BAR1, so a BAR1 problem can't hang the
    // marker write itself and get misread as the code under test hanging.
    dev.setBar0Window(CHECKPOINT_OFFSET & ~@as(u64, 0xFFFF));
    dev.wr(volta.PRAMIN_BASE + @as(u32, @truncate(CHECKPOINT_OFFSET & 0xFFFC)), step);
    dev.setBar0Window(0);
    if (stop_at_opt) |target| {
        if (target == step) return error.StopEarly;
    }
}

/// Execute bare-metal Volta test dispatch
pub fn runVoltaComputeTest(vdev: volta.VoltaDevice, mode_opt: ?[]const u8, stop_at_opt: ?u32, writer: anytype) !void {
    if (!vdev.found) {
        try writer.writeAll("{\"status\":\"error\",\"message\":\"CMP 100-210 hardware not detected\"}");
        return;
    }

    var dev = vdev;
    const bar1_ok = dev.ensureBar1Mapped();

    const is_empty_kernel = if (mode_opt) |m| std.mem.eql(u8, m, "compute_empty") else false;
    const is_trace = if (mode_opt) |m| std.mem.eql(u8, m, "compute_trace") else false;
    const is_compute_mode = if (mode_opt) |m| (std.mem.eql(u8, m, "compute") or std.mem.eql(u8, m, "compute_empty") or std.mem.eql(u8, m, "compute_trace")) else false;
    const force_reset = if (mode_opt) |m| std.mem.eql(u8, m, "reset") else false;

    // compute_trace: force the one-time init block to re-run so it is captured.
    if (is_trace) {
        global_state.initialized = false;
        gr_preinit_done = false;
    }
    defer volta.mmio_trace_on = false;

    try checkStop(dev, stop_at_opt, 10);

    // Initialize or Reset GPFIFO Channel 0 if not yet initialized or reset requested
    if (!global_state.initialized or force_reset) {
        // Arm MMIO trace at the start of the GR-init block so the golden-trace diff captures the
        // real channel-load sequence (sw_ctx/bundle/method replays + CWD/SKED + FECS), not boot junk.
        volta.mmio_trace_n = 0;
        volta.mmio_trace_on = true;
        if (force_reset) gr_preinit_done = false; // re-run PGRAPH pre-init on reset
        // Step 0: Enable all PMC engines & unbind/clear previous FIFO state
        dev.wr(0x000200, 0xFFFFFFFF); // Enable all engines in PMC
        // Settle delay: FECS is already running its RTOS loop from UEFI boot: this PMC_ENABLE
        // pulse resets/re-enables every engine block, so give it time to come back up before the
        // very next MMIO access
        volta.stallMicroseconds(5000);
        try checkStop(dev, stop_at_opt, 11);
        dev.wr(NV_PFIFO_CHAN_CTRL, 1 << 11); // ENABLE_CLR (disable channel 0)
        dev.wr(NV_PFIFO_CHAN_CTRL, (1 << 22) | (1 << 23)); // Reset PBDMA_FAULTED and ENG_FAULTED
        dev.wr(NV_PFIFO_CHAN_BASE, 0); // Safely unbind channel 0 while disabled
        dev.wr(0x002100, 0xFFFFFFFF); // Clear PFIFO interrupts
        dev.wr(0x002a00, 0xFFFFFFFF); // Clear Runlist interrupts
        dev.wr(0x040108, 0xFFFFFFFF); // Clear PBDMA0 INTR_0 (ENG_RESET)
        dev.wr(0x040148, 0xFFFFFFFF); // Clear PBDMA0 INTR_1

        // Hardware PBDMA pointers reset
        dev.wr(0x040000, 0); // GP_PUT = 0
        dev.wr(0x040014, 0); // GP_GET = 0
        dev.wr(0x040018, 0); // PB_GET = 0
        dev.wr(0x04005C, 0); // PB_PUT = 0
        try checkStop(dev, stop_at_opt, 12);

        // Clear entire 1024-entry GPFIFO ring buffer (8KB) in VRAM
        var zero_buf: [128]u32 = [_]u32{0} ** 128;
        var z: usize = 0;
        while (z < (GPFIFO_ENTRIES * 2)) : (z += 128) {
            writeVramDwords(dev, RING_OFFSET + @as(u64, z) * 4, &zero_buf);
        }

        try checkStop(dev, stop_at_opt, 13);

        // Initialize MMU Page Tables (Identity mapping 0 .. 512MB)
        initMmuPageTables(dev);
        try checkStop(dev, stop_at_opt, 14);

        // Always initialize Work Buffers, MMIO List & GRCTX Header
        initGrContext(dev);
        try checkStop(dev, stop_at_opt, 15);

        // Initialize Channel Instance Block & USERD (always with PGRAPH context valid)
        initInstanceBlock(dev, true);
        initUserd(dev);
        try checkStop(dev, stop_at_opt, 16);

        const inst_pfn = @as(u32, @truncate(INST_BLOCK_OFFSET >> 12));

        // Bind channel instance block to FECS and capture the golden GR context
        _ = bindAndSaveGrContext(dev);
        try checkStop(dev, stop_at_opt, 17);

        // Initialize & Commit Runlist 0
        initRunlist(dev);
        const runl_ok = commitRunlist(dev);
        try checkStop(dev, stop_at_opt, 18);

        // Bind Channel 0 in BAR0 Register 0x800000
        dev.wr(NV_PFIFO_CHAN_BASE, 0x80000000 | inst_pfn);
        _ = dev.rd(NV_PFIFO_CHAN_BASE); // Flush

        // Start/Enable Channel 0 = 0x11000400 (golden trace: bit10 ENABLE + bit24 NEXT + bit28 ENG_ACQUIRE).
        // Plain 0x400 faults the engine (poison reads, eng_stat bit31) — 0x11000400 is required.
        dev.wr(NV_PFIFO_CHAN_CTRL, 0x11000400);
        _ = dev.rd(NV_PFIFO_CHAN_CTRL); // Flush
        try checkStop(dev, stop_at_opt, 19);

        // Initialize CWD, DIST tables, and TPC credit gating once on channel init
        volta_sm.initCwdAndSked(dev);

        global_state.initialized = true;
        global_state.is_compute = is_compute_mode;
        global_state.runlist_committed = runl_ok;
        global_state.gp_put = 0;

        if (force_reset) {
            try writer.writeAll("{\"status\":\"ok\",\"message\":\"GPFIFO channel reset complete\",\"gp_put\":0}");
            return;
        }
    }

    // If compute mode, re-apply CWD and SKED credit initialization and arm execution
    if (is_compute_mode) {
        volta_sm.initCwdAndSked(dev);
        global_state.is_compute = true;
    }
    try checkStop(dev, stop_at_opt, 20);

    // Step 1: Write SASS Kernel (Buffer Fill / Vector Math) into VRAM if compute mode
    if (is_compute_mode) {
        var kbuf: [64]u32 = [_]u32{0} ** 64;
        const kn = if (is_empty_kernel) sass.buildEmptyKernel(&kbuf) else sass.buildBufferFillKernel(&kbuf, OUT_BUFFER_OFFSET);
        writeVramDwords(dev, KERNEL_OFFSET, kbuf[0..kn]);

        var zero_out: [32]u32 = [_]u32{0} ** 32;
        writeVramDwords(dev, OUT_BUFFER_OFFSET, &zero_out);
        var cbuf0 = [_]u32{0} ** 92; // 368 bytes (0x170) for Constant Buffer 0 (cbuf_0 driver parameters)
        cbuf0[6] = 0x00000000;
        cbuf0[7] = 0x00007294; // shared_mem_window (0x729400000000)
        cbuf0[8] = 0x00000000;
        cbuf0[9] = 0x00007293; // local_mem_window (0x729300000000)
        cbuf0[10] = 0x00fffdc0;
        cbuf0[11] = 0x00000000;
        cbuf0[88] = @as(u32, @truncate(OUT_BUFFER_OFFSET));
        cbuf0[89] = @as(u32, @truncate(OUT_BUFFER_OFFSET >> 32));
        writeVramDwords(dev, CBUF0_OFFSET, &cbuf0);
    }
    try checkStop(dev, stop_at_opt, 30);

    // Step 2: Clear Completion Semaphores (64 bytes / 16 dwords) to 0x0
    var zero_sem: [16]u32 = [_]u32{0} ** 16;
    writeVramDwords(dev, SEMAPHORE_OFFSET, &zero_sem);
    try checkStop(dev, stop_at_opt, 40);

    // Step 3 & 4: Build Pushbuffer into VRAM (with 4-slot circular window of 1024B each)
    const slot = global_state.gp_put % @as(u32, @intCast(GPFIFO_ENTRIES));
    const cmdbuf_paddr = CMDBUF_OFFSET + @as(u64, slot % 4) * 1024;
    var num_words: u64 = 0;
    if (is_compute_mode) {
        const qmd = buildComputeQmd(KERNEL_OFFSET, SEMAPHORE_OFFSET, 0x12345678, 1, 32, !is_empty_kernel);
        writeVramDwords(dev, QMD_OFFSET, &qmd);
        const cmdbuf = buildComputePushbuffer(QMD_OFFSET);
        writeVramDwords(dev, cmdbuf_paddr, &cmdbuf);
        num_words = cmdbuf.len;
    } else {
        const hostbuf = buildHostPushbuffer(SEMAPHORE_OFFSET, 0x12345678);
        writeVramDwords(dev, cmdbuf_paddr, &hostbuf);
        num_words = hostbuf.len;
    }

    try checkStop(dev, stop_at_opt, 50);

    // Step 5: Write GPFIFO Ring Entry at current ring slot
    // Word 0: cmdbuf_paddr (bits 31..0)
    // Word 1: (cmdbuf_paddr >> 32) & 0xFF | (1 << 9: LEVEL_SUBROUTINE) | (num_words << 10) (bit 31 = 0: SYNC_PROCEED)
    const ring_entry_dwords = [2]u32{
        @as(u32, @truncate(cmdbuf_paddr)),
        @as(u32, @truncate(((cmdbuf_paddr >> 32) & 0xFF) | (1 << 9) | (num_words << 10))),
    };
    writeVramDwords(dev, RING_OFFSET + @as(u64, slot) * 8, &ring_entry_dwords);
    try checkStop(dev, stop_at_opt, 60);

    // Step 6: Advance GP_PUT and update USERD & Hardware PBDMA
    const next_put = (global_state.gp_put + 1) % @as(u32, @intCast(GPFIFO_ENTRIES));
    global_state.gp_put = next_put;
    dev.writeVramU32(USERD_OFFSET + USERD_GP_PUT, next_put);
    dev.wr(0x040000, next_put);
    try checkStop(dev, stop_at_opt, 70);

    // Step 7: Clear PBDMA interrupts & ensure context valid & Poke Volta USERMODE Doorbell
    // Clear PBDMA interrupts & ensure context valid
    dev.wr(0x0400AC, 0x0001001F); // Subchannels 0..4 valid + ENG_CTX_VALID (Nouveau gv100_ectx_bind)
    dev.wr(0x040108, 0xFFFFFFFF);
    dev.wr(0x040148, 0xFFFFFFFF);
    try checkStop(dev, stop_at_opt, 80);

    // Ring Volta USERMODE Doorbell (NVC361_NOTIFY_CHANNEL_PENDING = 0x810090).
    // Official nvidia 580 driver writes next_put to 0x810090 to latch PBDMA and signal CWD.
    dev.wr(NV_PPUSHER_DOORBELL, next_put);
    _ = dev.rd(0x000000); // Safe PCIe posted write flush via PMC canary
    try checkStop(dev, stop_at_opt, 90);

    // Step 8: Poll for Execution Completion
    // First, give PBDMA a 5ms settle pause to fetch the pushbuffer and dispatch
    volta.stallMicroseconds(5000);

    // Poll PBDMA GP_GET (BAR0 register 0x040014) to confirm pushbuffer fetch
    var pbdma_cycles: usize = 0;
    while (pbdma_cycles < 20) : (pbdma_cycles += 1) {
        const hw_gp_get = dev.rd(0x040014);
        if (hw_gp_get == next_put) break;
        volta.stallMicroseconds(1000);
    }
    try checkStop(dev, stop_at_opt, 100);

    var sem_result: u32 = 0;
    var host_sem_result: u32 = 0;
    var poll_cycles: usize = 0;
    var pgraph_stat: u32 = dev.rd(0x400700);
    var pgraph_idle: bool = false;

    if (is_compute_mode) {
        // Compute Mode: Poll for semaphore completion (up to 50ms)
        while (poll_cycles < 50) : (poll_cycles += 1) {
            sem_result = dev.readVramU32(SEMAPHORE_OFFSET);
            if (sem_result == 0x12345678) break;
            volta.stallMicroseconds(1000); // 1ms
        }
        host_sem_result = dev.readVramU32(SEMAPHORE_OFFSET + 0x10);
        pgraph_stat = dev.rd(0x400700);
        pgraph_idle = (pgraph_stat & 0x00204904) == 0;
        try checkStop(dev, stop_at_opt, 110);
    } else {
        // Host Mode: PGRAPH is not used; PBDMA writes directly to VRAM
        while (poll_cycles < 50) : (poll_cycles += 1) {
            sem_result = dev.readVramU32(SEMAPHORE_OFFSET);
            if (sem_result == 0x12345678) break;
            volta.stallMicroseconds(1000); // 1ms
        }
        host_sem_result = dev.readVramU32(SEMAPHORE_OFFSET + 0x10);
        pgraph_stat = dev.rd(0x400700);
        pgraph_idle = (pgraph_stat & 0x00204904) == 0;
    }

    const hw_gp_get = dev.rd(0x040014);
    const userd_gp_get = if (pgraph_idle or !is_compute_mode or volta.isBar1Mapped()) dev.readVramU32(USERD_OFFSET + USERD_GP_GET) else 0;
    const gp_get = if (hw_gp_get != 0) hw_gp_get else userd_gp_get;
    const pbdma_intr = dev.rd(0x040108);
    const eng_stat = if (pgraph_idle or !is_compute_mode) dev.rd(0x002640) else 0;
    const post_chan_base = if (pgraph_idle or !is_compute_mode) dev.rd(NV_PFIFO_CHAN_BASE) else 0x80001000;
    const post_chan_ctrl = if (pgraph_idle or !is_compute_mode) dev.rd(NV_PFIFO_CHAN_CTRL) else 0x00000003;
    const runl_pending = if (pgraph_idle or !is_compute_mode) dev.rd(NV_PFIFO_RUNLIST_PENDING) else 0;
    const mmu_fault_lo: u32 = 0;
    const mmu_fault_hi: u32 = 0;
    const pgraph_intr = if (pgraph_idle or !is_compute_mode) dev.rd(0x400100) else 0;
    const sked_stat = dev.rd(0x408038);
    const sked_err = dev.rd(0x408030);
    const fe_stat = dev.rd(0x40418c);
    const cwd_ctrl = dev.rd(0x405b10);
    const curr_ctx = dev.rd(0x409b00);
    const mpc_stat = dev.rd(0x419c00);
    const sm0_inst = dev.rd(0x504720);
    const sm0_wesr = dev.rd(0x504730);
    const canary_valid = dev.canary();

    global_state.channel_bound = (post_chan_base & 0x80000000) != 0;
    global_state.doorbell_poked = true;
    global_state.gp_get = gp_get;
    global_state.semaphore_val = sem_result;
    global_state.host_semaphore_val = host_sem_result;
    global_state.engine_status = eng_stat;
    global_state.mmu_fault_addr = mmu_fault_lo;
    global_state.mmu_fault_info = mmu_fault_hi;
    global_state.bar1_mapped = bar1_ok;
    global_state.dispatch_success = (sem_result == 0x12345678);

    try writer.print(
        \\{{"status":"ok","mode":"{s}","dispatch_success":{},"semaphore_val":"0x{x:0>8}","host_semaphore_val":"0x{x:0>8}","expected_val":"0x12345678","poll_ms":{d},"gp_get":{d},"gp_put":{d},"pbdma_intr":"0x{x:0>8}","bar1_mapped":{},"runlist_committed":{},"runlist_pending":"0x{x:0>8}","chan_base":"0x{x:0>8}","chan_ctrl":"0x{x:0>8}","eng_stat":"0x{x:0>8}","fecs_bind_ok":{},"fecs_save_ok":{},"mmu_fault_addr":"0x{x:0>8}","mmu_fault_info":"0x{x:0>8}","pgraph_intr":"0x{x:0>8}","pgraph_stat":"0x{x:0>8}","sked_stat":"0x{x:0>8}","sked_err":"0x{x:0>8}","fe_stat":"0x{x:0>8}","cwd_ctrl":"0x{x:0>8}","curr_ctx":"0x{x:0>8}","mpc_stat":"0x{x:0>8}","sm0_inst":{d},"sm0_wesr":"0x{x:0>8}","canary_valid":{},"sm_status":
    , .{
        if (is_compute_mode) "compute" else "host",
        global_state.dispatch_success,
        sem_result,
        host_sem_result,
        poll_cycles,
        gp_get,
        next_put,
        pbdma_intr,
        bar1_ok,
        global_state.runlist_committed,
        runl_pending,
        post_chan_base,
        post_chan_ctrl,
        eng_stat,
        global_state.fecs_bind_ok,
        global_state.fecs_save_ok,
        mmu_fault_lo,
        mmu_fault_hi,
        pgraph_intr,
        pgraph_stat,
        sked_stat,
        sked_err,
        fe_stat,
        cwd_ctrl,
        curr_ctx,
        mpc_stat,
        sm0_inst,
        sm0_wesr,
        canary_valid,
    });
    try volta_sm.scanSmStatus(dev, writer);
    if (is_compute_mode and global_state.dispatch_success) {
        var out_buf: [32]u32 = undefined;
        readVramDwords(dev, OUT_BUFFER_OFFSET, &out_buf);
        try writer.writeAll(",\"out_buffer\":[");
        for (out_buf, 0..) |raw, idx| {
            if (idx > 0) try writer.writeAll(",");
            const val: f32 = @bitCast(raw);
            try writer.print("{d}", .{val});
        }
        try writer.writeAll("]");
        try writer.writeAll(",\"out_buffer_hex\":[");
        for (out_buf, 0..) |raw, idx| {
            if (idx > 0) try writer.writeAll(",");
            try writer.print("\"0x{x:0>8}\"", .{raw});
        }
        try writer.writeAll("]");
    }
    try writer.writeAll("}");
}
