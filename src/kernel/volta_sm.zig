//! GPC/TPC/SM bring-up for NVIDIA CMP 100-210 (GV100 sm_70).
//! Configures GPC/TPC units, CWD (Compute Work Distributor), DIST tables,
//! and SKED hardware credits per Nouveau ctxgv100/ctxgp100 and Junie directive.

const std = @import("std");
const volta = @import("volta.zig");

pub const GPC_COUNT: u32 = 5;
pub const TOTAL_TPC: u32 = 34;
pub const TOTAL_SM: u32 = 68;

pub const TPC_PER_GPC: [GPC_COUNT]u32 = .{ 7, 7, 7, 7, 6 };
const NSM: usize = 2;

fn gpcAddr(gpc: usize, offset: usize) usize {
    return 0x500000 + gpc * 0x8000 + offset;
}

fn tpcAddr(gpc: usize, tpc: usize, offset: usize) usize {
    return 0x504000 + gpc * 0x8000 + tpc * 0x800 + offset;
}

fn smAddr(gpc: usize, tpc: usize, sm: usize, offset: usize) usize {
    return tpcAddr(gpc, tpc, offset) + sm * 0x80;
}

pub fn initGpcTpcUnits(vdev: anytype) void {
    vdev.wr(0x4188a4, 0x03000000);

    for (0..GPC_COUNT) |gpc| {
        vdev.wr(gpcAddr(gpc, 0x0420), 0xc0000000);
        vdev.wr(gpcAddr(gpc, 0x0900), 0xc0000000);
        vdev.wr(gpcAddr(gpc, 0x1028), 0xc0000000);
        vdev.wr(gpcAddr(gpc, 0x0824), 0xc0000000);
        vdev.wr(gpcAddr(gpc, 0x2c90), 0xffffffff);
        vdev.wr(gpcAddr(gpc, 0x2c94), 0xffffffff);

        for (0..TPC_PER_GPC[gpc]) |tpc| {
            vdev.wr(tpcAddr(gpc, tpc, 0x508), 0xffffffff);
            vdev.wr(tpcAddr(gpc, tpc, 0x50c), 0xffffffff);
            vdev.wr(tpcAddr(gpc, tpc, 0x084), 0xc0000000);
            vdev.wr(tpcAddr(gpc, tpc, 0x430), 0x403f0000);
            vdev.wr(tpcAddr(gpc, tpc, 0x610), 0x00000001);

            for (0..NSM) |sm| {
                vdev.wr(smAddr(gpc, tpc, sm, 0x730), 0);
            }
        }
    }
}

pub const CHECKPOINT_OFFSET: u64 = 0x01020000; // bisection marker (VRAM scratch)

const GoldenTpcEntry = struct { gpc: u8, tpc: u8 };
const GOLDEN_TPC_ORDER = [TOTAL_TPC]GoldenTpcEntry{
    .{ .gpc = 0, .tpc = 0 }, .{ .gpc = 1, .tpc = 0 }, .{ .gpc = 2, .tpc = 0 }, .{ .gpc = 3, .tpc = 0 }, .{ .gpc = 4, .tpc = 0 },
    .{ .gpc = 0, .tpc = 3 }, .{ .gpc = 1, .tpc = 3 }, .{ .gpc = 2, .tpc = 3 }, .{ .gpc = 3, .tpc = 3 }, .{ .gpc = 4, .tpc = 2 },
    .{ .gpc = 0, .tpc = 5 }, .{ .gpc = 1, .tpc = 5 }, .{ .gpc = 2, .tpc = 5 }, .{ .gpc = 3, .tpc = 5 }, .{ .gpc = 4, .tpc = 4 },
    .{ .gpc = 0, .tpc = 1 }, .{ .gpc = 1, .tpc = 1 }, .{ .gpc = 2, .tpc = 1 }, .{ .gpc = 3, .tpc = 1 }, .{ .gpc = 4, .tpc = 1 },
    .{ .gpc = 0, .tpc = 4 }, .{ .gpc = 1, .tpc = 4 }, .{ .gpc = 2, .tpc = 4 }, .{ .gpc = 3, .tpc = 4 }, .{ .gpc = 4, .tpc = 3 },
    .{ .gpc = 0, .tpc = 6 }, .{ .gpc = 1, .tpc = 6 }, .{ .gpc = 2, .tpc = 6 }, .{ .gpc = 3, .tpc = 6 }, .{ .gpc = 0, .tpc = 2 },
    .{ .gpc = 1, .tpc = 2 }, .{ .gpc = 2, .tpc = 2 }, .{ .gpc = 3, .tpc = 2 }, .{ .gpc = 4, .tpc = 5 },
};

/// Applies golden 34-TPC / 3-PPC topology, ROP tile mapping across all 3 apertures,
/// TPBUS masks, and PD credit distribution grounded against NVIDIA 580 GV100 silicon trace.
pub fn applyGoldenTopology(vdev: anytype) void {
    // 1. GPC & PD TPC floorsweep counts (5 GPCs: 7, 7, 7, 7, 6 TPCs -> 0x00067777)
    vdev.wr(0x405870, 0x00067777); // DS TPC count per GPC
    vdev.wr(0x405874, 0x00000000);
    vdev.wr(0x405878, 0x00000000);
    vdev.wr(0x40587c, 0x00000000);
    vdev.wr(0x406028, 0x00067777); // PD TPC count per GPC
    vdev.wr(0x40602c, 0x00000000);
    vdev.wr(0x406030, 0x00000000);
    vdev.wr(0x406034, 0x00000000);

    // 2. GPC Broadcast TPC & PPC Count
    // Bits [15:8] = 0x22 (34 TPCs), Bits [7:0] = 0x03 (3 PPCs per GPC)
    vdev.wr(0x418bb8, 0x00002203);

    // 3. ROP Tile Maps across 3 Apertures:
    // Aperture A: GCC / TPBUS (0x40780c..0x407824)
    // Aperture B: GPC Broadcast (0x418b08..0x418b20)
    // Aperture C: ROP Broadcast (0x41bf00..0x41bf18)
    const rop_tile_keys = [7]u32{
        0x00418820, // Tile key 0
        0x02020c41, // Tile key 1
        0x04101062, // Tile key 2
        0x06208083, // Tile key 3
        0x00310404, // Tile key 4
        0x3ff20c41, // Tile key 5
        0x3fffffff, // Tile key 6
    };
    inline for (rop_tile_keys, 0..) |val, i| {
        const off: u32 = @intCast(i * 4);
        vdev.wr(0x40780c + off, val); // GCC / TPBUS aperture
        vdev.wr(0x418b08 + off, val); // GPC Broadcast aperture
        vdev.wr(0x41bf00 + off, val); // ROP Broadcast aperture
    }

    // 4. ROP Broadcast TPC Count
    vdev.wr(0x41bfd0, 0x00002203); // 34 TPCs, 3 PPCs

    // 5. TPBUS Routing Masks (0x41bfb0..0x41bfc0)
    vdev.wr(0x41bfb0, 0x10080402);
    vdev.wr(0x41bfb4, 0x121a1e20);
    vdev.wr(0x41bfb8, 0x10080402);
    vdev.wr(0x41bfbc, 0x121a1e20);
    vdev.wr(0x41bfc0, 0x10080402);

    // 6. TPBUS ROP Tile Mapping Count
    // Bits [15:8] = 0x22 (34 TPCs), Bits [7:0] = 0x03 (3 PPCs)
    vdev.wr(0x4078bc, 0x00002203);

    // 7. PD (Pixel/Compute Dispatcher) Credits (0x4064d0..0x4064ec)
    vdev.wr(0x4064d0, 0x01010101); // 1 credit per channel bank
    vdev.wr(0x4064d4, 0x00000000);
    vdev.wr(0x4064d8, 0x00000000);
    vdev.wr(0x4064dc, 0x00000000);
    vdev.wr(0x4064e0, 0x00000000);
    vdev.wr(0x4064e4, 0x00000000);
    vdev.wr(0x4064e8, 0x00000000);
    vdev.wr(0x4064ec, 0x00000000);

    // 8. PD Mode
    vdev.wr(0x406500, 0x00000000); // Golden is 0x0

    // 9. GCC Credit Array (0x4070a0..0x4070dc)
    var gcc_addr: u32 = 0x4070a0;
    while (gcc_addr <= 0x4070dc) : (gcc_addr += 4) {
        vdev.wr(gcc_addr, 0x01010101);
    }

    // 10. ROP Tile Map Repeats (0x0a418820 broadcast across 36 entries in each aperture)
    var ti: u32 = 0;
    while (ti < 36) : (ti += 1) {
        const off: u32 = ti * 4;
        vdev.wr(0x407828 + off, 0x0a418820);
        vdev.wr(0x418b24 + off, 0x0a418820);
        vdev.wr(0x41bf1c + off, 0x0a418820);
    }
}

/// Fully initializes CWD, DIST tables, TPC routing, and un-gates SKED credits.
pub fn initCwdAndSked(vdev: anytype) void {
    // 1. Establish Golden 34-TPC / 3-PPC crossbar routing & credit topology
    applyGoldenTopology(vdev);

    // 2. Configure per-GPC TPC counts
    for (0..GPC_COUNT) |gpc| {
        vdev.wr(gpcAddr(gpc, 0x0c08), TPC_PER_GPC[gpc]);
    }

    // 3. Configure SM ID routing inside GPC and TPC blocks (golden interleaved order lines 13118-13219)
    for (GOLDEN_TPC_ORDER, 0..) |entry, idx| {
        const logical_tpc: u32 = @intCast(idx);
        const gpc: usize = entry.gpc;
        const tpc: usize = entry.tpc;
        vdev.wr(tpcAddr(gpc, tpc, 0x608), logical_tpc);
        vdev.wr(gpcAddr(gpc, 0x0c10 + (tpc * 4)), logical_tpc);
        vdev.wr(tpcAddr(gpc, tpc, 0x088), logical_tpc);
    }

    // 4. Populate CWD TPC/GPC number and total SM count, enable CWD engine (GOLDEN t=1009.0118)
    vdev.wr(0x405b00, 0x00000000); // CWD_TPC_GPC (zeroed initially)
    vdev.wr(0x405b04, 0x00000044); // 68 SM slots (matches TOTAL_SM on CMP 100-210)
    vdev.wr(0x405b10, 0xff001800); // GOLDEN CWD_CONTROL (DISPATCH_EN, wait for SKED bridge)
    vdev.wr(0x405b20, 0x04044444); // FS_GPC_CREDIT0: 4 credits per GPC (GPCs 0..3)
    vdev.wr(0x405b24, 0x00000004); // FS_GPC_CREDIT1: 4 credits for GPC 4
    vdev.wr(0x405b28, 0x00006800); // GOLDEN DISPATCH_LIMIT (26624 slots)
    vdev.wr(0x405b2c, 0x00000000); // GOLDEN CWD pad
    vdev.wr(0x405b30, 0x00000001); // Pulse CWD credit strobe
    vdev.wr(0x405b34, 0x00000001); // Pulse CWD fifo strobe
    vdev.wr(0x405b30, 0x00000000); // GOLDEN CWD credit strobe idle
    vdev.wr(0x405b34, 0x00000000); // GOLDEN CWD fifo strobe idle
    vdev.wr(0x405b3c, 0x00000000); // GOLDEN CWD pad
    vdev.wr(0x40803c, 0x00000010); // SKED CCACHE / SM config (sw_nonctx.bin & Nouveau gm107.c:70)

    // Nouveau gv100_grctx_unkn88c
    vdev.wr(0x41a88c, 0x00000010); // GPCCS unkn88c
    vdev.wr(0x408a14, 0x00000010); // SKED unkn88c

    // Golden TPC & SM run control (lines 3831-3850 of golden_gr_init_fullspec.txt)
    vdev.wr(0x419e00, 0x00101000); // TPC config (golden trace line 13256)
    vdev.wr(0x419e04, 0x800112f4); // TPC status/credit enable (golden trace line 13257)
    vdev.wr(0x419e84, 0x00001c00);
    vdev.wr(0x419e90, 0x00000000);
    vdev.wr(0x419e94, 0x00000000);
    vdev.wr(0x419ea4, 0x00000100); // Global TPC Run Enable (bit 8)
    vdev.wr(0x419ea8, 0x04c1eb72);
    vdev.wr(0x419eac, 0x00000174);
    vdev.wr(0x419eb0, 0x00000000);
    vdev.wr(0x419eb4, 0x00000000);
    vdev.wr(0x419f04, 0x00001c00);
    vdev.wr(0x419f28, 0x04c1eb72);
    vdev.wr(0x419f2c, 0x00000174);
    vdev.wr(0x419f84, 0x00001c00);
    vdev.wr(0x419fa8, 0x04c1eb72);
    vdev.wr(0x419fac, 0x00000174);

    for (0..GPC_COUNT) |gpc| {
        vdev.wr(gpcAddr(gpc, 0x0ea4), 0x00000100); // GPC TPC Run Enable (bit 8)
        for (0..TPC_PER_GPC[gpc]) |tpc| {
            vdev.wr(tpcAddr(gpc, tpc, 0x610), 1);
            for (0..NSM) |sm| {
                vdev.wr(smAddr(gpc, tpc, sm, 0x730), 0);
            }
        }
    }
    vdev.wr(0x404468, 0x00ffffff); // FE to SM dispatch flow control enable (Nouveau ctxgk110)
    vdev.wr(0x404480, 0x00000001); // FE dispatch enable (Nouveau ctxgk110)
    vdev.wr(0x404498, 0x00000001); // FE dispatch mode (Nouveau ctxgk110)
    vdev.wr(0x400500, 0x00000001); // Re-enable PGRAPH FIFO command & semaphore acceptance (bit16=0)
    vdev.wr(0x409804, 0x00000001); // FECS falcon interrupt clear
    vdev.wr(0x409c20, 0x00000001); // FE CTXCTL interrupt ack
    vdev.wr(0x409c24, 0x00000001);
    vdev.wr(0x400100, 0x00080000); // clear NV_PGRAPH_INTR bit19 CTXCTL

    // 5. CWD DIST (0x405b60, 9 DWORDs) + GPCS (0x405ba0, 11 DWORDs) SM routing tables.
    // GOLDEN mmiotrace literals (nvidia 580, identical CMP 100-210 floorsweep 5 GPC / 7,7,7,7,6 TPC).
    // Kyaotik previously COMPUTED these with the wrong nibble packing (tpc in low nibble; silicon needs
    // tpc<<4), so CWD routed CTAs to the wrong SMs and never ACKed SKED.
    const dist_words = [9]u32{
        0x30201000, 0x21110140, 0x12024131, 0x03423222, 0x43332313,
        0x34241404, 0x25150544, 0x26160635, 0x00004536,
    };
    const gpcs_words = [11]u32{
        0x0f0a0500, 0x100b0601, 0x110c0702, 0x120d0803, 0x130e0904, 0x00000000,
        0x001d1914, 0x001e1a15, 0x001f1b16, 0x00201c17, 0x00002118,
    };
    for (dist_words, 0..) |val, i| {
        vdev.wr(0x405b60 + @as(u32, @intCast(i * 4)), val);
    }
    for (gpcs_words, 0..) |val, i| {
        vdev.wr(0x405ba0 + @as(u32, @intCast(i * 4)), val);
    }

    // 6. Apply GV100 context hardware quirks & BLCG unmasks
    vdev.wr(0x41980c, vdev.rd(0x41980c) | 0x10);
    vdev.wr(0x41be08, vdev.rd(0x41be08) | 0x04);
    vdev.wr(0x4064c0, vdev.rd(0x4064c0) | 0x80000000);
    vdev.wr(0x405800, vdev.rd(0x405800) | 0x08000000);
    vdev.wr(0x419c00, vdev.rd(0x419c00) | 0x08);
    vdev.wr(0x400088, vdev.rd(0x400088) | 0x00060000);
    vdev.wr(0x419bd8, vdev.rd(0x419bd8) & ~@as(u32, 0x700));
    vdev.wr(0x4188a4, vdev.rd(0x4188a4) | 0x03000000);
    vdev.wr(0x405bf0, 0x0000c444); // GOLDEN (nvidia 580) — was 0x0 BLCG-disable
    vdev.wr(0x405bf4, 0x00000000); // GOLDEN CWD BLCG unmask (un-gate CWD clock domain)
    vdev.wr(0x407000, 0x00000000); // SKED BLCG disabled (un-throttle SKED clock domain)
    vdev.wr(0x408040, 0x00000404); // GOLDEN (nvidia 580) — was 0x0 BLCG-disable

    // 7. Configure SKED, Bundle & Pagepool
    vdev.wr(0x408004, 0x00010600); // SKED Bundle base >> 8 (BUNDLE_CB_OFFSET = 0x01060000)
    vdev.wr(0x408008, 0x80000030); // SKED Bundle size & enable (12KB / 0x3000)
    vdev.wr(0x418e24, 0x00010600); // GPC Bundle base >> 8 (matches BUNDLE_CB_OFFSET = 0x01060000)
    vdev.wr(0x418e28, 0x80000030); // GPC Bundle size & enable
    var gpc_r: u32 = 0x418ea0;
    while (gpc_r <= 0x418ed8) : (gpc_r += 4) {
        vdev.wr(gpc_r, 0x00000d80); // Golden GPC run controls (t=1009.0126..1009.0127)
    }
    vdev.wr(0x40800c, 0x00010400); // Pagepool base >> 8 (PAGEPOOL_OFFSET = 0x01040000)
    vdev.wr(0x408010, 0x8007d800); // Pagepool size & enable (bit 31 VALID)
    vdev.wr(0x419004, 0x00010400); // TPC Pagepool base >> 8
    vdev.wr(0x419008, 0x8007d800); // TPC Pagepool size & enable
    vdev.wr(0x4064c8, 0x01801680); // Bundle limits (state 0x180, token 0x1680)
    vdev.wr(0x406500, 0x00000000); // GR_406500 golden is 0x0
    vdev.wr(0x408014, 0x00000069); // GOLDEN ✓
    vdev.wr(0x408018, 0xe100e100); // GOLDEN (GO_IDLE bundle markers) — was 0x0
    vdev.wr(0x40801c, 0x000001f6); // GOLDEN — Kyaotik was MISSING this
    vdev.wr(0x40802c, 0x00000001); // Init SCC RAM (Nouveau ctxgf100.c:1470)

    // GOLDEN SKED & CWD hardware bridge registers (t=1009.0120..1009.0371)
    vdev.wr(0x408800, 0x32080a00); // SKED_CWD_BRIDGE_0
    vdev.wr(0x408804, 0x00000000); // SKED_CWD_CREDIT (disabled during config)
    vdev.wr(0x408808, 0x10000005); // SKED_CWD_CONFIG
    vdev.wr(0x408840, 0x00000e0b); // SKED_CWD_LIMIT
    vdev.wr(0x408844, 0x00000000); // SKED_CWD_PAD
    vdev.wr(0x408900, 0x3080b800); // SKED_CWD_ROUTING_0
    vdev.wr(0x408904, 0x62038000); // SKED_CWD_ROUTING_1
    vdev.wr(0x408908, 0x12c01007); // SKED_CWD_ROUTING_2
    vdev.wr(0x40894c, 0x00780000); // SKED_CWD_DRAIN
    vdev.wr(0x408980, 0x0000011d); // SKED_CWD_STATUS_MASK
    vdev.wr(0x408954, 0x0000ffff); // SKED_CREDIT_MASK
    vdev.wr(0x408988, 0x08040201); // SKED_INTERRUPT_ROUTE_0
    vdev.wr(0x40898c, 0x80402010); // SKED_INTERRUPT_ROUTE_1
    vdev.wr(0x408ad0, 0x00000000); // SKED_DEBUG_0
    vdev.wr(0x408ad4, 0x00000000); // SKED_DEBUG_1
    vdev.wr(0x408ad8, 0x00000000); // SKED_DEBUG_2
    vdev.wr(0x408adc, 0x00000000); // SKED_DEBUG_3

    // Restore active CWD TPC/GPC routing & release SKED channel credit
    vdev.wr(0x405b00, 0x00002205); // Active (TOTAL_TPC<<8)|GPC_COUNT (t=1009.0129)

    // Bind class 0xC3C0 across FE subchannels 0..7 via PRI register (GOLDEN t=1009.0371)
    for (0..8) |i| {
        vdev.wr(0x404488, 0x8d00c3c0 | (@as(u32, @intCast(i)) << 16));
        vdev.wr(0x40448c, 0x9e1e1e00);
    }

    vdev.wr(0x408804, 0x04000000); // GOLDEN SKED credit/channel release (t=1009.0371)

    vdev.wr(0x408000, 0x00800800); // GOLDEN SKED main control (nvidia 580)
    vdev.wr(0x408030, 0x80000000); // GOLDEN exception-clear sequence: set then
    vdev.wr(0x408030, 0xc0000000); // clear (ack)
    vdev.wr(0x404000, 0x80000000); // Clear FE interrupt latch
    vdev.wr(0x404600, 0xc0000000); // Clear FE trap latch
    vdev.wr(0x404490, 0xc0000000); // Clear FE ucode latch
}

pub fn scanSmStatus(vdev: anytype, writer: anytype) !void {
    try writer.writeAll("{\"sm_errors\":[");
    var first = true;
    for (0..GPC_COUNT) |gpc| {
        for (0..TPC_PER_GPC[gpc]) |tpc| {
            for (0..NSM) |sm| {
                const warp_err = vdev.rd(smAddr(gpc, tpc, sm, 0x730));
                const global_err = vdev.rd(smAddr(gpc, tpc, sm, 0x734));
                if (warp_err == 0 and global_err == 0) continue;
                if (!first) try writer.writeAll(",");
                first = false;
                try writer.print(
                    "{{\"gpc\":{d},\"tpc\":{d},\"sm\":{d},\"warp_err\":{d},\"global_err\":{d}}}",
                    .{ gpc, tpc, sm, warp_err, global_err },
                );
            }
        }
    }
    try writer.writeAll("]}");
}
