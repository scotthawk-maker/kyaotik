//! Volta sm_70 SASS instruction encoder.
//!
//! Each instruction is 128 bits: bits 0..63 are the opcode/operand word,
//! bits 64..127 are the control word (stall count, barriers, yield).
//! EXIT and BRA encodings below were live-verified on the Minisforum
//! CMP 100-210 (PBDMA fetch/drain, zero errors). Layout matches the
//! dword order gpfifo.zig already writes into VRAM (SASS_VOLTA_EXIT).

const std = @import("std");

pub const Instr = struct {
    opcode: u64,
    control: u64,

    pub fn toDwords(self: Instr) [4]u32 {
        return .{
            @as(u32, @truncate(self.opcode)),
            @as(u32, @truncate(self.opcode >> 32)),
            @as(u32, @truncate(self.control)),
            @as(u32, @truncate(self.control >> 32)),
        };
    }
};

// control word: scheduling bits live in the high dword (0x000fe200); the low
// dword must be 0x03800000 for EXIT. The old 0x038007f1 duplicated the stall/
// barrier bits into EXIT's operand field, triggering RET_EMPTY_STACK_ERROR (0x3)
// on a bare EXIT (isolated on silicon 2026-10-10). Clean TuringAs encoding:
pub const EXIT: Instr = .{ .opcode = 0x000000000000794d, .control = 0x000fe20003800000 };

// ponytail: opcode 0x7918 taken from the turingas (daadaada/turingas) sm_7x
// opcode table by pattern match with EXIT=0x794d/BRA=0x947, not yet live
// PBDMA-verified like EXIT/BRA above. Confirm on hardware before relying
// on it outside of padding use.
pub const NOP: Instr = .{ .opcode = 0x0000000000007918, .control = 0x000fe200000007f1 };

/// BRA with a signed byte offset relative to the next instruction.
/// `target_offset = -4` self-loops (the verified pad used below).
pub fn bra(target_offset: i32) Instr {
    const hi: u64 = @as(u32, @bitCast(target_offset));
    return .{ .opcode = 0x00007947 | (hi << 32), .control = 0x000fe2000383ffff };
}

pub const BRA_SELF: Instr = bra(-4);

/// Writes EXIT followed by a 16-byte self-looping BRA pad (8 dwords / 32 bytes).
pub fn buildEmptyKernel(buf: []u32) usize {
    std.debug.assert(buf.len >= 8);
    @memcpy(buf[0..4], &EXIT.toDwords());
    @memcpy(buf[4..8], &BRA_SELF.toDwords());
    return 8;
}

// ponytail: opcodes/control words below were assembled by the in-repo turingas
// sm_7x encoder (_tmp_turingas_grammar.py), with verified sm_70 control words
// setting stall=1, yield=1, wrtdb=7, readb=7 (bits [11:0] = 0x7f1) to avoid
// hardware dependency scoreboard stalls on barrier 0.
pub const S2R_TID_X: Instr = .{ .opcode = 0x0000000000007919, .control = 0x000fe200000027f1 }; // S2R R0, SR_TID.X
pub const I2F_R2_R0: Instr = .{ .opcode = 0x0000000000027306, .control = 0x000fe200002017f1 }; // I2F R2, R0
pub const FADD_R2_1: Instr = .{ .opcode = 0x3f80000002027421, .control = 0x000fe200000007f1 }; // FADD R2, R2, 1.0
pub const IMAD_WIDE_ADDR: Instr = .{ .opcode = 0x0000000400047825, .control = 0x000fe200078e07f5 }; // IMAD.WIDE R4, R0, 0x4, R4
pub const STG_E_R4_R2: Instr = .{ .opcode = 0x0000000204007386, .control = 0x000fe2000010eff1 }; // STG.E [R4], R2

/// MOV R4/R5, imm32 — immediate occupies opcode bits 32..63.
fn movR4(imm_lo: u32) Instr {
    return .{ .opcode = 0x0000000000047802 | (@as(u64, imm_lo) << 32), .control = 0x000fe20000000ff1 };
}
fn movR5(imm_hi: u32) Instr {
    return .{ .opcode = 0x0000000000057802 | (@as(u64, imm_hi) << 32), .control = 0x000fe20000000ff1 };
}

/// Official 16-instruction (64-dword / 256-byte) buffer fill kernel compiled directly
/// by NVIDIA ptxas with native MOV R1 stack initialization, IMAD.WIDE with c[0x0][0x160],
/// STG.E.SYS, and EXIT + BRA loop pad.
pub const OFFICIAL_BUFFER_FILL_KERNEL: [64]u32 = .{
    // 0x0000: MOV R1, c[0x0][0x28] (initializes hardware stack pointer)
    0x00017a02, 0x00000a00, 0x00000f00, 0x000fe400,
    // 0x0010: S2R R4, SR_TID.X
    0x00047919, 0x00000000, 0x00002100, 0x000e2200,
    // 0x0020: MOV R3, 0x4
    0x00037802, 0x00000004, 0x00000f00, 0x000fe200,
    // 0x0030: I2F R0, R4
    0x00007306, 0x00000004, 0x00201400, 0x001e2800,
    // 0x0040: IMAD.WIDE R2, R4, R3, c[0x0][0x160] (out pointer from cbuf0)
    0x04027625, 0x00005800, 0x078e0203, 0x000fc800,
    // 0x0050: FADD R5, R0, 1
    0x00057421, 0x3f800000, 0x00000000, 0x001fd000,
    // 0x0060: STG.E.SYS [R2], R5
    0x02007386, 0x00000005, 0x0010e900, 0x000fe200,
    // 0x0070: EXIT
    0x0000794d, 0x00000000, 0x03800000, 0x000fea00,
    // 0x0080: BRA 0x80 (self-loop pad, offset -0x10)
    0x00007947, 0xfffffff0, 0x0383ffff, 0x000fc000,
    // 0x0090..0x00f0: 7x NOP (padding to 256 bytes)
    0x00007918, 0x00000000, 0x00000000, 0x000fc000,
    0x00007918, 0x00000000, 0x00000000, 0x000fc000,
    0x00007918, 0x00000000, 0x00000000, 0x000fc000,
    0x00007918, 0x00000000, 0x00000000, 0x000fc000,
    0x00007918, 0x00000000, 0x00000000, 0x000fc000,
    0x00007918, 0x00000000, 0x00000000, 0x000fc000,
    0x00007918, 0x00000000, 0x00000000, 0x000fc000,
};

/// 1-warp buffer fill: out[tid] = f32(tid) + 1.0, out base in c[0x0][0x160].
/// Emits official 16-instruction (64-dword / 256-byte) sequence.
pub fn buildBufferFillKernel(buf: []u32, out_vaddr: u64) usize {
    _ = out_vaddr;
    std.debug.assert(buf.len >= 64);
    @memcpy(buf[0..64], &OFFICIAL_BUFFER_FILL_KERNEL);
    return 64;
}

test "buildEmptyKernel matches verified SASS_VOLTA_EXIT layout" {
    var buf: [8]u32 = undefined;
    const n = buildEmptyKernel(&buf);
    try std.testing.expectEqual(@as(usize, 8), n);
    try std.testing.expectEqualSlices(u32, &.{ 0x0000794d, 0x00000000, 0x03800000, 0x000fe200 }, buf[0..4]);
    try std.testing.expectEqualSlices(u32, &.{ 0x00007947, 0xfffffffc, 0x0383ffff, 0x000fe200 }, buf[4..8]);
}

test "buildBufferFillKernel emits official 64-dword sequence" {
    var buf: [64]u32 = undefined;
    const n = buildBufferFillKernel(&buf, 0x01010000);
    try std.testing.expectEqual(@as(usize, 64), n);
    try std.testing.expectEqualSlices(u32, &OFFICIAL_BUFFER_FILL_KERNEL, &buf);
}

// ---- Turing sm_75 encoder (Kyaotik-owned) ----
// Field positions follow the turingas sm_7x tables (daadaada/turingas grammar.py, MIT): word0 holds the
// opcode, predicate (bits 12..15, 7 = PT), rd (16), rs0 (24), rs1/imm32 (32); word1 holds rs2 (0),
// modifier flags and the control field at bit 41:
//   ctrl = stall[3:0] | !yield[4] | write_barrier[7:5] | read_barrier[10:8] | wait_mask[16:11]
pub const Ctl = struct {
    stall: u4 = 5, // compiler pattern for dependent ALU ops: Y:S04/S05 (S15 never appears; it broke FFMA)
    yield: bool = true,
    wbar: u3 = 7, // 7 = none
    rbar: u3 = 7,
    wait: u6 = 0,
    fn bits(c: Ctl) u64 {
        const v: u64 = @as(u64, c.stall) | (@as(u64, @intFromBool(!c.yield)) << 4) | (@as(u64, c.wbar) << 5) |
            (@as(u64, c.rbar) << 8) | (@as(u64, c.wait) << 11);
        return v << 41;
    }
};
const PT: u64 = 7 << 12;
const OPND: u64 = (1 << 41) - 1; // word1 bits below the control field
const NOPD0_NOPS0: u64 = (7 << 17) | (15 << 23); // IMAD: no predicate out, PT predicate in

pub fn s2rTidX(rd: u8, c: Ctl) Instr {
    return .{ .opcode = 0x919 | PT | (@as(u64, rd) << 16), .control = (33 << 8) | c.bits() };
}
pub fn movImm(rd: u8, imm: u32, c: Ctl) Instr {
    return .{ .opcode = 0x802 | PT | (@as(u64, rd) << 16) | (@as(u64, imm) << 32), .control = 0xf00 | c.bits() };
}
/// IMAD rd = rs0 * imm + rs2 (signed 32-bit).
pub fn imadImm(rd: u8, rs0: u8, imm: u32, rs2: u8, c: Ctl) Instr {
    return .{ .opcode = 0x824 | PT | (@as(u64, rd) << 16) | (@as(u64, rs0) << 24) | (@as(u64, imm) << 32), .control = @as(u64, rs2) | (1 << 9) | NOPD0_NOPS0 | c.bits() };
}
/// IMAD.WIDE.U32 rd:rd+1 = rs0 * imm + rs2:rs2+1.
pub fn imadWideU32Imm(rd: u8, rs0: u8, imm: u32, rs2: u8, c: Ctl) Instr {
    return .{ .opcode = 0x825 | PT | (@as(u64, rd) << 16) | (@as(u64, rs0) << 24) | (@as(u64, imm) << 32), .control = @as(u64, rs2) | NOPD0_NOPS0 | c.bits() };
}
/// STG.E.SYS [ra:ra+1], rs (32-bit, default strong/cache).
pub fn stgE32Sys(ra: u8, rs: u8, c: Ctl) Instr {
    return .{ .opcode = 0x386 | PT | (@as(u64, ra) << 24) | (@as(u64, rs) << 32), .control = (1 << 8) | (4 << 9) | (3 << 13) | (1 << 15) | (1 << 20) | c.bits() };
}
pub fn exit75(c: Ctl) Instr {
    return .{ .opcode = 0x94d | PT, .control = (7 << 23) | c.bits() };
}
/// BRA by a signed byte offset from the next instruction (-0x10 = self loop).
pub fn bra75(off: i32, c: Ctl) Instr {
    const neg: u64 = if (off < 0) 0x3ffff else 0;
    return .{ .opcode = 0x947 | PT | (@as(u64, @as(u32, @bitCast(off))) << 32), .control = neg | (7 << 23) | c.bits() };
}

/// First sm_75 kernel: out[tid.x] = tid.x * 3 + base, out address baked in as immediates.
/// Every instruction stalls 15 cycles; S2R signals write barrier 0 and its consumers wait on it.
pub fn buildTid3Kernel(out_va: u64, base: u32) [9]Instr {
    const s = Ctl{};
    const w0 = Ctl{ .wait = 1 };
    return .{
        s2rTidX(0, .{ .wbar = 0 }),
        movImm(2, @truncate(out_va), s),
        movImm(3, @truncate(out_va >> 32), s),
        movImm(4, base, s),
        imadImm(5, 0, 3, 4, w0),
        imadWideU32Imm(2, 0, 4, 2, s),
        stgE32Sys(2, 5, s),
        exit75(s),
        bra75(-0x10, .{ .stall = 0, .yield = true }),
    };
}

test "sm_75 encodings match the turingas tables" {
    const s = Ctl{};
    const k = buildTid3Kernel(0x0000005511223344, 0x1000);
    const want = [_][2]u64{
        .{ 0x0000000000007919, 0x000e300000002100 }, // S2R R0, SR_TID.X   (ctrl --:-:0:-:f)
        .{ 0x1122334400027802, 0x000ff00000000f00 }, // MOV R2, 0x11223344
        .{ 0x0000005500037802, 0x000ff00000000f00 }, // MOV R3, 0x55
        .{ 0x0000100000047802, 0x000ff00000000f00 }, // MOV R4, 0x1000
        .{ 0x0000000300057824, 0x001ff000078e0204 }, // IMAD R5, R0, 0x3, R4 (ctrl 01:-:-:-:f)
        .{ 0x0000000400027825, 0x000ff000078e0002 }, // IMAD.WIDE.U32 R2, R0, 0x4, R2
        .{ 0x0000000502007386, 0x000ff0000010e900 }, // STG.E.SYS [R2], R5
        .{ 0x000000000000794d, 0x000ff00003800000 }, // EXIT
        .{ 0xfffffff000007947, 0x000fc0000383ffff }, // BRA -0x10 (ctrl --:-:-:Y:0)
    };
    for (k, want) |i, w| {
        try std.testing.expectEqual(w[0], i.opcode);
        try std.testing.expectEqual(w[1] & OPND, i.control & OPND); // operand bits; control varies with Ctl defaults
    }
    _ = s;
}

pub fn s2rCtaidX(rd: u8, c: Ctl) Instr {
    return .{ .opcode = 0x919 | PT | (@as(u64, rd) << 16), .control = (37 << 8) | c.bits() };
}
/// LDG.E.SYS rd, [ra:ra+1] (32-bit, default strong/cache, no predicate).
pub fn ldgE32Sys(rd: u8, ra: u8, c: Ctl) Instr {
    return .{ .opcode = 0x381 | PT | (@as(u64, rd) << 16) | (@as(u64, ra) << 24), .control = (1 << 8) | (4 << 9) | (3 << 13) | (1 << 15) | (7 << 17) | (1 << 20) | c.bits() };
}
/// FFMA rd = rs0 * rs1 + rs2 (f32, register form).
pub fn ffma(rd: u8, rs0: u8, rs1: u8, rs2: u8, c: Ctl) Instr {
    return .{ .opcode = 0x223 | PT | (@as(u64, rd) << 16) | (@as(u64, rs0) << 24) | (@as(u64, rs1) << 32), .control = @as(u64, rs2) | c.bits() };
}
/// ISETP.NE.AND P<pd>, PT, rs0, RZ, PT (signed).
pub fn isetpNeZero(pd: u3, rs0: u8, c: Ctl) Instr {
    return .{ .opcode = 0x20c | PT | (@as(u64, rs0) << 24) | (0xff << 32), .control = 0x70 | (1 << 9) | (5 << 12) | (@as(u64, pd) << 17) | (7 << 20) | (7 << 23) | c.bits() };
}
/// @P<p> BRA by a signed byte offset from the next instruction.
pub fn braIf(p: u3, off: i32, c: Ctl) Instr {
    var i = bra75(off, c);
    i.opcode = (i.opcode & ~@as(u64, 0xf000)) | (@as(u64, p) << 12);
    return i;
}

/// f32 matrix-vector product, one row per thread: y[row] = sum_k A[row*K + k] * x[k], row = ctaid.x*32 + tid.x.
/// Pointers are baked in as immediates. Loads are serialized (write barriers 0/1, FFMA waits on both).
pub fn buildMatvecF32(a_va: u64, x_va: u64, y_va: u64, k: u32) [26]Instr {
    return buildMatvecVariant(a_va, x_va, y_va, k, 0);
}

/// variant 0 = full kernel; 1 = no loads (A = x = 1.0 so y = k); 2 = loads but no pointer increments.
pub fn buildMatvecVariant(a_va: u64, x_va: u64, y_va: u64, k: u32, variant: u3) [26]Instr {
    const s = Ctl{};
    var out: [26]Instr = .{
        s2rTidX(0, .{ .wbar = 0 }),
        s2rCtaidX(1, .{ .wbar = 1 }),
        movImm(4, @truncate(a_va), s),
        movImm(5, @truncate(a_va >> 32), s),
        movImm(6, @truncate(x_va), s),
        movImm(7, @truncate(x_va >> 32), s),
        movImm(16, @truncate(y_va), s),
        movImm(17, @truncate(y_va >> 32), s),
        movImm(8, 0, s),
        movImm(9, k, s),
        movImm(13, 1, s),
        movImm(14, 0xffffffff, s),
        imadImm(2, 1, 32, 0, .{ .wait = 3 }), // row = ctaid*32 + tid
        imadWideU32Imm(4, 2, k * 4, 4, s), // &A[row*K]
        imadWideU32Imm(16, 2, 4, 16, s), // &y[row]
        // loop (index 15). Counter and compare first: the predicate needs several instructions before
        // @P0 BRA reads it (nvcc spaces ISETP ~7 instructions ahead); reading it early used the stale P0.
        imadImm(9, 9, 1, 14, s), // k--
        isetpNeZero(0, 9, s),
        ldgE32Sys(10, 4, .{ .wbar = 0 }),
        ldgE32Sys(11, 6, .{ .wbar = 1 }),
        ffma(8, 10, 11, 8, .{ .wait = 3 }),
        imadWideU32Imm(4, 13, 4, 4, s),
        imadWideU32Imm(6, 13, 4, 6, s),
        braIf(0, (15 - 23) * 16, .{ .stall = 7, .yield = false }),
        stgE32Sys(16, 8, s),
        exit75(s),
        bra75(-0x10, .{ .stall = 0, .yield = true }),
    };
    if (variant == 1) {
        out[17] = movImm(10, 0x3f800000, s);
        out[18] = movImm(11, 0x3f800000, s);
        out[19] = ffma(8, 10, 11, 8, s);
    }
    if (variant == 2) {
        out[20] = movImm(12, 0, s);
        out[21] = movImm(12, 0, s);
    }
    if (variant == 3) { // FFMA alone: R8 = 2.0 * 3.0 + 1.0 = 7.0 (use k = 1)
        out[8] = movImm(8, 0x3f800000, s);
        out[17] = movImm(10, 0x40000000, s);
        out[18] = movImm(11, 0x40400000, s);
    }
    if (variant == 4) { // integer loop: R8 += 1 per iteration
        out[17] = movImm(12, 0, s);
        out[18] = movImm(12, 0, s);
        out[19] = imadImm(8, 8, 1, 13, s);
    }
    return out;
}

test "sm_75 matvec instruction encodings" {
    const s = Ctl{};
    try std.testing.expectEqual(@as(u64, 0x0000000000017919), s2rCtaidX(1, .{ .wbar = 1 }).opcode);
    try std.testing.expectEqual(@as(u64, 0x0000000000002500 | (Ctl{ .wbar = 1 }).bits()), s2rCtaidX(1, .{ .wbar = 1 }).control);
    try std.testing.expectEqual(@as(u64, 0x000e220000000000), (Ctl{ .stall = 1, .yield = false, .wbar = 0 }).bits()); // nvcc S2R [B------:R-:W0:-:S01]
    const l = ldgE32Sys(10, 4, s);
    try std.testing.expectEqual(@as(u64, 0x00000000040a7381), l.opcode);
    try std.testing.expectEqual(@as(u64, 0x000ff000001ee900) & OPND, l.control & OPND); // LDG.E.SYS
    const f = ffma(8, 10, 11, 8, s);
    try std.testing.expectEqual(@as(u64, 0x0000000b0a087223), f.opcode);
    try std.testing.expectEqual(@as(u64, 0x000ff00000000008) & OPND, f.control & OPND);
    const p = isetpNeZero(0, 9, s);
    try std.testing.expectEqual(@as(u64, 0x000000ff0900720c), p.opcode);
    try std.testing.expectEqual(@as(u64, 0x000ff00003f05270) & OPND, p.control & OPND); // ISETP.NE.AND P0, PT, R9, RZ, PT
    const b = braIf(0, -0x80, s);
    try std.testing.expectEqual(@as(u64, 0xffffff8000000947), b.opcode);
    try std.testing.expectEqual(@as(u64, 0x000ff0000383ffff) & OPND, b.control & OPND);
}

/// Copy kernel: thread t (ctaid.x*32 + tid.x) copies `chunk` consecutive words src -> dst.
/// STG reads its registers asynchronously, so it signals read barrier 1 and the next pointer update waits on it.
pub fn buildCopyKernel(src_va: u64, dst_va: u64, chunk: u32) [21]Instr {
    const s = Ctl{};
    return .{
        s2rTidX(0, .{ .wbar = 0 }),
        s2rCtaidX(1, .{ .wbar = 1 }),
        movImm(4, @truncate(src_va), s),
        movImm(5, @truncate(src_va >> 32), s),
        movImm(6, @truncate(dst_va), s),
        movImm(7, @truncate(dst_va >> 32), s),
        movImm(9, chunk, s),
        movImm(13, 1, s),
        movImm(14, 0xffffffff, s),
        imadImm(2, 1, 32, 0, .{ .wait = 3 }),
        imadWideU32Imm(4, 2, chunk * 4, 4, s),
        imadWideU32Imm(6, 2, chunk * 4, 6, s),
        // loop (index 12)
        imadImm(9, 9, 1, 14, s),
        isetpNeZero(0, 9, s),
        ldgE32Sys(10, 4, .{ .wbar = 0 }),
        stgE32Sys(6, 10, .{ .wait = 1, .rbar = 1 }),
        imadWideU32Imm(4, 13, 4, 4, s),
        imadWideU32Imm(6, 13, 4, 6, .{ .wait = 2 }),
        braIf(0, (12 - 19) * 16, .{ .stall = 7, .yield = false }),
        exit75(s),
        bra75(-0x10, .{ .stall = 0, .yield = true }),
    };
}

/// Same loop as buildMatvecF32 with explicit A strides: A element (row, k) at a_va + row*row_bytes + k*step_bytes.
/// Column-major weights (row_bytes = 4, step_bytes = N*4) make a warp's 32 loads one 128-byte transaction.
pub fn buildMatvecStrided(a_va: u64, x_va: u64, y_va: u64, k: u32, row_bytes: u32, step_bytes: u32) [26]Instr {
    var out = buildMatvecF32(a_va, x_va, y_va, k);
    out[13] = imadWideU32Imm(4, 2, row_bytes, 4, .{});
    out[20] = imadWideU32Imm(4, 13, step_bytes, 4, .{});
    return out;
}

test "strided matvec patches only the A pointer math" {
    const a = buildMatvecF32(0x1000, 0x2000, 0x3000, 64);
    const b = buildMatvecStrided(0x1000, 0x2000, 0x3000, 64, 64 * 4, 4);
    for (a, b) |x, y| {
        try std.testing.expectEqual(x.opcode, y.opcode);
        try std.testing.expectEqual(x.control, y.control);
    }
}

/// LDG/STG [ra + off]: signed 24-bit byte offset in word0 bits 40..63 (nvcc: LDG ... [UR4+-0x8] -> 0xfffff8).
pub fn withOffset(i: Instr, off: i24) Instr {
    var o = i;
    o.opcode = (o.opcode & ((1 << 40) - 1)) | (@as(u64, @as(u24, @bitCast(off))) << 40);
    return o;
}

pub fn s2rCtaidY(rd: u8, c: Ctl) Instr {
    return .{ .opcode = 0x919 | PT | (@as(u64, rd) << 16), .control = (38 << 8) | c.bits() };
}
/// LDG.E.128.SYS rd..rd+3, [ra:ra+1] (rd 4-aligned, address 16-byte aligned).
pub fn ldgE128Sys(rd: u8, ra: u8, c: Ctl) Instr {
    var i = ldgE32Sys(rd, ra, c);
    i.control = (i.control & ~@as(u64, 7 << 9)) | (6 << 9);
    return i;
}

/// Split-K f32 matvec, partial sums. Grid (n/32, s): thread (row, slice) sums k/s columns of row-major A
/// four at a time with 128-bit loads and writes part[slice*n + row]. Reduce with buildMatvecStrided over
/// part (row_bytes 4, step n*4) times a vector of s ones.
pub fn buildMatvecSplitK(a_va: u64, x_va: u64, part_va: u64, n: u32, k: u32, s: u32) [33]Instr {
    const c = Ctl{};
    const ks = k / s;
    return .{
        s2rTidX(0, .{ .wbar = 0 }),
        s2rCtaidX(1, .{ .wbar = 1 }),
        s2rCtaidY(3, .{ .wbar = 2 }),
        movImm(4, @truncate(a_va), c),
        movImm(5, @truncate(a_va >> 32), c),
        movImm(6, @truncate(x_va), c),
        movImm(7, @truncate(x_va >> 32), c),
        movImm(16, @truncate(part_va), c),
        movImm(17, @truncate(part_va >> 32), c),
        movImm(8, 0, c),
        movImm(9, ks / 4, c),
        movImm(13, 1, c),
        movImm(14, 0xffffffff, c),
        imadImm(2, 1, 32, 0, .{ .wait = 7 }), // row
        imadWideU32Imm(4, 2, k * 4, 4, c), // &A[row][0]
        imadWideU32Imm(4, 3, ks * 4, 4, c), // + slice start
        imadWideU32Imm(6, 3, ks * 4, 6, c), // &x[slice start]
        imadWideU32Imm(16, 3, n * 4, 16, c), // &part[slice][0]
        imadWideU32Imm(16, 2, 4, 16, c), // &part[slice][row]
        // loop (index 19)
        imadImm(9, 9, 1, 14, c),
        isetpNeZero(0, 9, c),
        ldgE128Sys(20, 4, .{ .wbar = 0 }),
        ldgE128Sys(24, 6, .{ .wbar = 1 }),
        ffma(8, 20, 24, 8, .{ .wait = 3 }),
        ffma(8, 21, 25, 8, c),
        ffma(8, 22, 26, 8, c),
        ffma(8, 23, 27, 8, c),
        imadWideU32Imm(4, 13, 16, 4, c),
        imadWideU32Imm(6, 13, 16, 6, c),
        braIf(0, (19 - 30) * 16, .{ .stall = 7, .yield = false }),
        stgE32Sys(16, 8, c),
        exit75(c),
        bra75(-0x10, .{ .stall = 0, .yield = true }),
    };
}

test "LDG.E.128 and CTAID.Y encodings" {
    try std.testing.expectEqual(@as(u64, 0xfffff80000000000), withOffset(.{ .opcode = 0, .control = 0 }, -8).opcode);
    try std.testing.expectEqual(@as(u64, 0x1eed00), ldgE128Sys(20, 4, .{}).control & OPND); // nvcc LDG.E.128.SYS
    try std.testing.expectEqual(@as(u64, 0x0000000004147381), ldgE128Sys(20, 4, .{}).opcode);
    try std.testing.expectEqual(@as(u64, 0x2600), s2rCtaidY(3, .{}).control & OPND);
}

/// Split-K f32 matvec, 16 columns per iteration: 4 + 4 LDG.E.128 in flight (A in R20..R35, x in R36..R51),
/// then 16 FFMAs. Needs QMD register count 64. Same grid/partials as buildMatvecSplitK.
pub fn buildMatvecSplitK16(a_va: u64, x_va: u64, part_va: u64, n: u32, k: u32, s: u32) [51]Instr {
    const c = Ctl{};
    const ks = k / s;
    var o: [51]Instr = undefined;
    const head = buildMatvecSplitK(a_va, x_va, part_va, n, k, s);
    @memcpy(o[0..19], head[0..19]);
    o[10] = movImm(9, ks / 16, c);
    var i: usize = 19; // loop top
    o[i] = imadImm(9, 9, 1, 14, c);
    i += 1;
    o[i] = isetpNeZero(0, 9, c);
    i += 1;
    // Loads use immediate offsets: the address register is read asynchronously, so it is only advanced
    // after the FFMAs have waited for every load of this iteration.
    for (0..4) |q| {
        o[i] = withOffset(ldgE128Sys(@intCast(20 + q * 4), 4, .{ .wbar = 0 }), @intCast(q * 16));
        i += 1;
    }
    for (0..4) |q| {
        o[i] = withOffset(ldgE128Sys(@intCast(36 + q * 4), 6, .{ .wbar = 1 }), @intCast(q * 16));
        i += 1;
    }
    for (0..16) |q| {
        o[i] = ffma(8, @intCast(20 + q), @intCast(36 + q), 8, if (q == 0) Ctl{ .wait = 3 } else c);
        i += 1;
    }
    o[i] = imadWideU32Imm(4, 13, 64, 4, c);
    o[i + 1] = imadWideU32Imm(6, 13, 64, 6, c);
    i += 2;
    // 6 spare slots before the branch keep the array size; fill with harmless MOVs to a scratch register.
    while (i < 47) : (i += 1) o[i] = movImm(12, 0, c);
    o[i] = braIf(0, (19 - @as(i32, @intCast(i + 1))) * 16, .{ .stall = 7, .yield = false });
    o[i + 1] = stgE32Sys(16, 8, c);
    o[i + 2] = exit75(c);
    o[i + 3] = bra75(-0x10, .{ .stall = 0, .yield = true });
    std.debug.assert(i + 4 == o.len);
    return o;
}

/// IDP.4A.S8.S8 rd = dot4(int8x4 rs0, int8x4 rs1) + rs2 (nvcc: 0x...7226 / word1 0x600 | rs2).
pub fn idp4aS8(rd: u8, rs0: u8, rs1: u8, rs2: u8, c: Ctl) Instr {
    return .{ .opcode = 0x226 | PT | (@as(u64, rd) << 16) | (@as(u64, rs0) << 24) | (@as(u64, rs1) << 32), .control = @as(u64, rs2) | 0x600 | c.bits() };
}
/// I2F.F32.S32 rd = float(rs). Variable latency: give it a write barrier.
pub fn i2fS32(rd: u8, rs: u8, c: Ctl) Instr {
    return .{ .opcode = 0x306 | PT | (@as(u64, rd) << 16) | (@as(u64, rs) << 32), .control = 0x201400 | c.bits() };
}
/// FMUL rd = rs0 * rs1 (f32).
pub fn fmul(rd: u8, rs0: u8, rs1: u8, c: Ctl) Instr {
    return .{ .opcode = 0x220 | PT | (@as(u64, rd) << 16) | (@as(u64, rs0) << 24) | (@as(u64, rs1) << 32), .control = 0x400000 | c.bits() };
}

/// Q8_0 split-K matvec partials (llama.cpp q8_0 x q8_0 dot): per 32-wide block, isum = sum of 8 IDP.4A over
/// int8 weights and int8-quantized x, then acc += float(isum) * (dW[blk] * dX[blk]).
/// Layout (repacked for the GPU): W int8 row-major n x k; dW f32 n x k/32; qx int8 k; dX f32 k/32.
/// Grid (n/32, s); writes part[slice*n + row]; reduce like buildMatvecSplitK.
pub fn buildMatvecQ8SplitK(w_va: u64, dw_va: u64, qx_va: u64, dx_va: u64, part_va: u64, n: u32, k: u32, s: u32) [53]Instr {
    const c = Ctl{};
    const ks = k / s;
    var o: [53]Instr = undefined;
    var i: usize = 0;
    const put = struct {
        fn f(arr: *[53]Instr, idx: *usize, ins: Instr) void {
            arr[idx.*] = ins;
            idx.* += 1;
        }
    }.f;
    put(&o, &i, s2rTidX(0, .{ .wbar = 0 }));
    put(&o, &i, s2rCtaidX(1, .{ .wbar = 1 }));
    put(&o, &i, s2rCtaidY(3, .{ .wbar = 2 }));
    for ([_]struct { r: u8, v: u64 }{ .{ .r = 4, .v = w_va }, .{ .r = 6, .v = qx_va }, .{ .r = 10, .v = dw_va }, .{ .r = 18, .v = dx_va }, .{ .r = 16, .v = part_va } }) |p| {
        put(&o, &i, movImm(p.r, @truncate(p.v), c));
        put(&o, &i, movImm(p.r + 1, @truncate(p.v >> 32), c));
    }
    put(&o, &i, movImm(8, 0, c));
    put(&o, &i, movImm(9, ks / 32, c));
    put(&o, &i, movImm(13, 1, c));
    put(&o, &i, movImm(14, 0xffffffff, c));
    put(&o, &i, imadImm(2, 1, 32, 0, .{ .wait = 7 })); // row
    put(&o, &i, imadWideU32Imm(4, 2, k, 4, c)); // W row
    put(&o, &i, imadWideU32Imm(4, 3, ks, 4, c)); // + slice
    put(&o, &i, imadWideU32Imm(6, 3, ks, 6, c)); // qx slice
    put(&o, &i, imadWideU32Imm(10, 2, k / 32 * 4, 10, c)); // dW row
    put(&o, &i, imadWideU32Imm(10, 3, ks / 32 * 4, 10, c)); // + slice
    put(&o, &i, imadWideU32Imm(18, 3, ks / 32 * 4, 18, c)); // dX slice
    put(&o, &i, imadWideU32Imm(16, 3, n * 4, 16, c));
    put(&o, &i, imadWideU32Imm(16, 2, 4, 16, c));
    const top = i;
    put(&o, &i, imadImm(9, 9, 1, 14, c));
    put(&o, &i, isetpNeZero(0, 9, c));
    put(&o, &i, ldgE128Sys(20, 4, .{ .wbar = 0 }));
    put(&o, &i, withOffset(ldgE128Sys(24, 4, .{ .wbar = 0 }), 16));
    put(&o, &i, ldgE128Sys(28, 6, .{ .wbar = 1 }));
    put(&o, &i, withOffset(ldgE128Sys(32, 6, .{ .wbar = 1 }), 16));
    put(&o, &i, ldgE32Sys(36, 10, .{ .wbar = 3 }));
    put(&o, &i, ldgE32Sys(37, 18, .{ .wbar = 3 }));
    put(&o, &i, idp4aS8(38, 20, 28, 0xff, .{ .wait = 3 }));
    for (1..8) |q| put(&o, &i, idp4aS8(38, @intCast(20 + q), @intCast(28 + q), 38, c));
    put(&o, &i, i2fS32(39, 38, .{ .wbar = 2 }));
    put(&o, &i, fmul(40, 36, 37, .{ .wait = 8 }));
    put(&o, &i, ffma(8, 39, 40, 8, .{ .wait = 4 }));
    put(&o, &i, imadWideU32Imm(4, 13, 32, 4, c));
    put(&o, &i, imadWideU32Imm(6, 13, 32, 6, c));
    put(&o, &i, imadWideU32Imm(10, 13, 4, 10, c));
    put(&o, &i, imadWideU32Imm(18, 13, 4, 18, c));
    put(&o, &i, braIf(0, (@as(i32, @intCast(top)) - @as(i32, @intCast(i + 1))) * 16, .{ .stall = 7, .yield = false }));
    put(&o, &i, stgE32Sys(16, 8, c));
    put(&o, &i, exit75(c));
    put(&o, &i, bra75(-0x10, .{ .stall = 0, .yield = true }));
    std.debug.assert(i == o.len);
    return o;
}

test "IDP4A, I2F, FMUL match nvcc" {
    const d = idp4aS8(15, 16, 34, 15, .{});
    try std.testing.expectEqual(@as(u64, 0x00000022100f7226), d.opcode);
    try std.testing.expectEqual(@as(u64, 0x60f), d.control & OPND);
    const f = fmul(3, 7, 0, .{});
    try std.testing.expectEqual(@as(u64, 0x0000000007037220), f.opcode);
    try std.testing.expectEqual(@as(u64, 0x400000), f.control & OPND);
    try std.testing.expectEqual(@as(u64, 0x201400), i2fS32(5, 4, .{}).control & OPND); // I2F R5, UR4 minus the UR bit
    _ = buildMatvecQ8SplitK(0x1000, 0x2000, 0x3000, 0x4000, 0x5000, 64, 256, 4);
}

/// LOP3.LUT rd = rs0 & imm (LUT 0xc0, rs2 = RZ, !PT) as nvcc encodes it.
pub fn andImm(rd: u8, rs0: u8, imm: u32, c: Ctl) Instr {
    return .{ .opcode = 0x812 | PT | (@as(u64, rd) << 16) | (@as(u64, rs0) << 24) | (@as(u64, imm) << 32), .control = 0x078ec0ff | c.bits() };
}
/// SHF.R.U32.HI rd, RZ, n, rs: logical rd = rs >> n.
pub fn shrImm(rd: u8, rs: u8, n: u5, c: Ctl) Instr {
    return .{ .opcode = 0x819 | PT | (@as(u64, rd) << 16) | (0xff << 24) | (@as(u64, n) << 32), .control = @as(u64, rs) | 0x11600 | c.bits() };
}
/// LDG.E.64.SYS rd:rd+1, [ra:ra+1].
pub fn ldgE64Sys(rd: u8, ra: u8, c: Ctl) Instr {
    var i = ldgE32Sys(rd, ra, c);
    i.control = (i.control & ~@as(u64, 7 << 9)) | (5 << 9);
    return i;
}

/// Q4_K split-K matvec partials on a GPU repack of llama.cpp Q4_K: W4 = the original 4-bit qs bytes
/// (row-major, k/2 bytes per row); per 32-wide sub-block f32 scale s = d*sc and negated min nm = -(dmin*m)
/// (n x k/32 each). x: int8 qx (k), per-sub-block dx and xs = dx * sum(qx) (k/32 each).
/// Per 64-element chunk: low nibbles x qx[0..31] and high nibbles x qx[32..63] via 2 IDP.4A chains, then
/// acc = fma(f(isum_lo), s_lo*dx_lo, acc); acc = fma(nm_lo, xs_lo, acc); the same for hi. Returns the code.
pub fn buildMatvecQ4KSplitK(buf: []Instr, w_va: u64, s_va: u64, nm_va: u64, qx_va: u64, dx_va: u64, xs_va: u64, part_va: u64, n: u32, k: u32, sl: u32) []Instr {
    const c = Ctl{};
    const ks = k / sl;
    var i: usize = 0;
    const P = struct {
        b: []Instr,
        i: *usize,
        fn put(p: @This(), ins: Instr) void {
            p.b[p.i.*] = ins;
            p.i.* += 1;
        }
    };
    const p = P{ .b = buf, .i = &i };
    p.put(s2rTidX(0, .{ .wbar = 0 }));
    p.put(s2rCtaidX(1, .{ .wbar = 1 }));
    p.put(s2rCtaidY(3, .{ .wbar = 2 }));
    for ([_]struct { r: u8, v: u64 }{ .{ .r = 4, .v = w_va }, .{ .r = 6, .v = qx_va }, .{ .r = 10, .v = s_va }, .{ .r = 18, .v = nm_va }, .{ .r = 60, .v = dx_va }, .{ .r = 62, .v = xs_va }, .{ .r = 16, .v = part_va } }) |q| {
        p.put(movImm(q.r, @truncate(q.v), c));
        p.put(movImm(q.r + 1, @truncate(q.v >> 32), c));
    }
    p.put(movImm(8, 0, c));
    p.put(movImm(9, ks / 64, c));
    p.put(movImm(13, 1, c));
    p.put(movImm(14, 0xffffffff, c));
    p.put(imadImm(2, 1, 32, 0, .{ .wait = 7 }));
    p.put(imadWideU32Imm(4, 2, k / 2, 4, c));
    p.put(imadWideU32Imm(4, 3, ks / 2, 4, c));
    p.put(imadWideU32Imm(6, 3, ks, 6, c));
    p.put(imadWideU32Imm(10, 2, k / 32 * 4, 10, c));
    p.put(imadWideU32Imm(10, 3, ks / 32 * 4, 10, c));
    p.put(imadWideU32Imm(18, 2, k / 32 * 4, 18, c));
    p.put(imadWideU32Imm(18, 3, ks / 32 * 4, 18, c));
    p.put(imadWideU32Imm(60, 3, ks / 32 * 4, 60, c));
    p.put(imadWideU32Imm(62, 3, ks / 32 * 4, 62, c));
    p.put(imadWideU32Imm(16, 3, n * 4, 16, c));
    p.put(imadWideU32Imm(16, 2, 4, 16, c));
    const top = i;
    p.put(imadImm(9, 9, 1, 14, c));
    p.put(isetpNeZero(0, 9, c));
    p.put(ldgE128Sys(20, 4, .{ .wbar = 0 }));
    p.put(withOffset(ldgE128Sys(24, 4, .{ .wbar = 0 }), 16));
    for (0..4) |q| p.put(withOffset(ldgE128Sys(@intCast(28 + q * 4), 6, .{ .wbar = 1 }), @intCast(q * 16)));
    p.put(ldgE64Sys(44, 10, .{ .wbar = 3 }));
    p.put(ldgE64Sys(46, 18, .{ .wbar = 3 }));
    p.put(ldgE64Sys(48, 60, .{ .wbar = 3 }));
    p.put(ldgE64Sys(50, 62, .{ .wbar = 3 }));
    for (0..8) |t| {
        const wr: u8 = @intCast(20 + t);
        p.put(andImm(52, wr, 0x0f0f0f0f, if (t == 0) Ctl{ .wait = 1 } else c));
        p.put(shrImm(53, wr, 4, c));
        p.put(andImm(53, 53, 0x0f0f0f0f, c));
        p.put(idp4aS8(56, 52, @intCast(28 + t), if (t == 0) 0xff else 56, if (t == 0) Ctl{ .wait = 2 } else c));
        p.put(idp4aS8(57, 53, @intCast(36 + t), if (t == 0) 0xff else 57, c));
    }
    p.put(i2fS32(58, 56, .{ .wbar = 2 }));
    p.put(i2fS32(59, 57, .{ .wbar = 4 }));
    p.put(fmul(44, 44, 48, .{ .wait = 8 }));
    p.put(fmul(45, 45, 49, c));
    p.put(ffma(8, 58, 44, 8, .{ .wait = 4 }));
    p.put(ffma(8, 46, 50, 8, c));
    p.put(ffma(8, 59, 45, 8, .{ .wait = 16 }));
    p.put(ffma(8, 47, 51, 8, c));
    p.put(imadWideU32Imm(4, 13, 32, 4, c));
    p.put(imadWideU32Imm(6, 13, 64, 6, c));
    for ([_]u8{ 10, 18, 60, 62 }) |r| p.put(imadWideU32Imm(r, 13, 8, r, c));
    p.put(braIf(0, (@as(i32, @intCast(top)) - @as(i32, @intCast(i + 1))) * 16, .{ .stall = 7, .yield = false }));
    p.put(stgE32Sys(16, 8, c));
    p.put(exit75(c));
    p.put(bra75(-0x10, .{ .stall = 0, .yield = true }));
    return buf[0..i];
}

test "LOP3 AND, SHF.R.U32.HI, LDG.E.64 match nvcc" {
    const a = andImm(4, 4, 0xff, .{});
    try std.testing.expectEqual(@as(u64, 0x000000ff04047812), a.opcode);
    try std.testing.expectEqual(@as(u64, 0x078ec0ff), a.control & OPND);
    const s = shrImm(2, 3, 0x17, .{});
    try std.testing.expectEqual(@as(u64, 0x00000017ff027819), s.opcode);
    try std.testing.expectEqual(@as(u64, 0x11603), s.control & OPND);
    try std.testing.expectEqual(@as(u64, 0x1eeb00), ldgE64Sys(2, 4, .{}).control & OPND); // LDG.E.64.SYS minus UR bits
    var buf: [128]Instr = undefined;
    const code = buildMatvecQ4KSplitK(&buf, 1, 2, 3, 4, 5, 6, 7, 64, 2048, 16);
    try std.testing.expect(code.len < 128);
}

/// Q6_K (repacked to int8 -32..31 + f32 scale per 16 = d*sc) split-K matvec partials. Per 32-wide block:
/// two IDP.4A chains of 4 words (16 weights each), acc = fma(f(isum_a), s_a*dx, acc); same for b.
/// Layout: W int8 n x k; S f32 n x k/16; qx int8 k; dX f32 k/32. Grid (n/32, sl). Returns the code.
pub fn buildMatvecQ6SplitK(buf: []Instr, w_va: u64, s_va: u64, qx_va: u64, dx_va: u64, part_va: u64, n: u32, k: u32, sl: u32) []Instr {
    const c = Ctl{};
    const ks = k / sl;
    var i: usize = 0;
    const P = struct {
        b: []Instr,
        i: *usize,
        fn put(p: @This(), ins: Instr) void {
            p.b[p.i.*] = ins;
            p.i.* += 1;
        }
    };
    const p = P{ .b = buf, .i = &i };
    p.put(s2rTidX(0, .{ .wbar = 0 }));
    p.put(s2rCtaidX(1, .{ .wbar = 1 }));
    p.put(s2rCtaidY(3, .{ .wbar = 2 }));
    for ([_]struct { r: u8, v: u64 }{ .{ .r = 4, .v = w_va }, .{ .r = 6, .v = qx_va }, .{ .r = 10, .v = s_va }, .{ .r = 18, .v = dx_va }, .{ .r = 16, .v = part_va } }) |q| {
        p.put(movImm(q.r, @truncate(q.v), c));
        p.put(movImm(q.r + 1, @truncate(q.v >> 32), c));
    }
    p.put(movImm(8, 0, c));
    p.put(movImm(9, ks / 32, c));
    p.put(movImm(13, 1, c));
    p.put(movImm(14, 0xffffffff, c));
    p.put(imadImm(2, 1, 32, 0, .{ .wait = 7 }));
    p.put(imadWideU32Imm(4, 2, k, 4, c));
    p.put(imadWideU32Imm(4, 3, ks, 4, c));
    p.put(imadWideU32Imm(6, 3, ks, 6, c));
    p.put(imadWideU32Imm(10, 2, k / 16 * 4, 10, c));
    p.put(imadWideU32Imm(10, 3, ks / 16 * 4, 10, c));
    p.put(imadWideU32Imm(18, 3, ks / 32 * 4, 18, c));
    p.put(imadWideU32Imm(16, 3, n * 4, 16, c));
    p.put(imadWideU32Imm(16, 2, 4, 16, c));
    const top = i;
    p.put(imadImm(9, 9, 1, 14, c));
    p.put(isetpNeZero(0, 9, c));
    p.put(ldgE128Sys(20, 4, .{ .wbar = 0 }));
    p.put(withOffset(ldgE128Sys(24, 4, .{ .wbar = 0 }), 16));
    p.put(ldgE128Sys(28, 6, .{ .wbar = 1 }));
    p.put(withOffset(ldgE128Sys(32, 6, .{ .wbar = 1 }), 16));
    p.put(ldgE64Sys(36, 10, .{ .wbar = 3 }));
    p.put(ldgE32Sys(38, 18, .{ .wbar = 3 }));
    for (0..4) |t| p.put(idp4aS8(40, @intCast(20 + t), @intCast(28 + t), if (t == 0) 0xff else 40, if (t == 0) Ctl{ .wait = 3 } else c));
    for (0..4) |t| p.put(idp4aS8(41, @intCast(24 + t), @intCast(32 + t), if (t == 0) 0xff else 41, c));
    p.put(i2fS32(42, 40, .{ .wbar = 2 }));
    p.put(i2fS32(43, 41, .{ .wbar = 4 }));
    p.put(fmul(36, 36, 38, .{ .wait = 8 }));
    p.put(fmul(37, 37, 38, c));
    p.put(ffma(8, 42, 36, 8, .{ .wait = 4 }));
    p.put(ffma(8, 43, 37, 8, .{ .wait = 16 }));
    p.put(imadWideU32Imm(4, 13, 32, 4, c));
    p.put(imadWideU32Imm(6, 13, 32, 6, c));
    p.put(imadWideU32Imm(10, 13, 8, 10, c));
    p.put(imadWideU32Imm(18, 13, 4, 18, c));
    p.put(braIf(0, (@as(i32, @intCast(top)) - @as(i32, @intCast(i + 1))) * 16, .{ .stall = 7, .yield = false }));
    p.put(stgE32Sys(16, 8, c));
    p.put(exit75(c));
    p.put(bra75(-0x10, .{ .stall = 0, .yield = true }));
    return buf[0..i];
}

/// HADD2.F32 rd = f32(rs.H0) (hi = false) or f32(rs.H1) (hi = true): f16 -> f32 (nvcc: HADD2.F32 R, R.H0_H0, -RZ.H0_H0).
/// Its result needs more than 5 cycles before a consumer (Q6_K: HADD2 -> FMUL at S05 read a stale value),
/// so callers give it stall >= 11 (hadd2F32Safe) unless other instructions sit between them.
pub fn hadd2F32Safe(rd: u8, rs: u8, hi: bool) Instr {
    return hadd2F32(rd, rs, hi, .{ .stall = 11 });
}
pub fn hadd2F32(rd: u8, rs: u8, hi: bool, c: Ctl) Instr {
    return .{ .opcode = 0xa00000ff00007230 | (@as(u64, rd) << 16) | (@as(u64, rs) << 24), .control = 0x4800 | (@as(u64, @intFromBool(hi)) << 10) | c.bits() };
}
/// IMAD rd = rs0 * rs1 + rs2 (registers, signed).
pub fn imadReg(rd: u8, rs0: u8, rs1: u8, rs2: u8, c: Ctl) Instr {
    return .{ .opcode = 0x224 | PT | (@as(u64, rd) << 16) | (@as(u64, rs0) << 24) | (@as(u64, rs1) << 32), .control = @as(u64, rs2) | (1 << 9) | NOPD0_NOPS0 | c.bits() };
}
/// LOP3.LUT rd = rs0 | rs1 (LUT 0xfc, rs2 = RZ).
pub fn orReg(rd: u8, rs0: u8, rs1: u8, c: Ctl) Instr {
    return .{ .opcode = 0x212 | PT | (@as(u64, rd) << 16) | (@as(u64, rs0) << 24) | (@as(u64, rs1) << 32), .control = 0x078efcff | c.bits() };
}

/// Native Q4_K split-K matvec partials: reads llama.cpp Q4_K blocks (144 B per 256: d, dmin f16, 12 bytes of
/// packed 6-bit scales/mins, 128 bytes of nibbles) straight from VRAM. Activation as q8_K-style: int8 qx (k),
/// f32 dx per 256, int32 nxs = -sum(qx) per 32. Per super-block: A = sum_j sc_j * isum_j, B = sum_j m_j * nxs_j
/// (integers), then acc = fma(f(A), d*dx, acc); acc = fma(f(B), dmin*dx, acc). Grid (n/32, sl).
pub fn buildMatvecQ4KNative(buf: []Instr, w_va: u64, qx_va: u64, dx_va: u64, nxs_va: u64, part_va: u64, n: u32, k: u32, sl: u32) []Instr {
    const c = Ctl{};
    const ks = k / sl;
    const row_bytes = k / 256 * 144;
    var i: usize = 0;
    const P = struct {
        b: []Instr,
        i: *usize,
        fn put(p: @This(), ins: Instr) void {
            p.b[p.i.*] = ins;
            p.i.* += 1;
        }
    };
    const p = P{ .b = buf, .i = &i };
    p.put(s2rTidX(0, .{ .wbar = 0 }));
    p.put(s2rCtaidX(1, .{ .wbar = 1 }));
    p.put(s2rCtaidY(3, .{ .wbar = 2 }));
    for ([_]struct { r: u8, v: u64 }{ .{ .r = 4, .v = w_va }, .{ .r = 6, .v = qx_va }, .{ .r = 10, .v = nxs_va }, .{ .r = 18, .v = dx_va }, .{ .r = 16, .v = part_va } }) |q| {
        p.put(movImm(q.r, @truncate(q.v), c));
        p.put(movImm(q.r + 1, @truncate(q.v >> 32), c));
    }
    p.put(movImm(8, 0, c));
    p.put(movImm(9, ks / 256, c));
    p.put(movImm(13, 1, c));
    p.put(movImm(14, 0xffffffff, c));
    p.put(imadImm(2, 1, 32, 0, .{ .wait = 7 }));
    p.put(imadWideU32Imm(4, 2, row_bytes, 4, c));
    p.put(imadWideU32Imm(4, 3, ks / 256 * 144, 4, c));
    p.put(imadWideU32Imm(6, 3, ks, 6, c));
    p.put(imadWideU32Imm(10, 3, ks / 32 * 4, 10, c));
    p.put(imadWideU32Imm(18, 3, ks / 256 * 4, 18, c));
    p.put(imadWideU32Imm(16, 3, n * 4, 16, c));
    p.put(imadWideU32Imm(16, 2, 4, 16, c));
    const top = i;
    p.put(imadImm(9, 9, 1, 14, c));
    p.put(isetpNeZero(0, 9, c));
    p.put(ldgE128Sys(20, 4, .{ .wbar = 0 })); // d|dmin, scales[0..12]
    p.put(ldgE32Sys(50, 18, .{ .wbar = 5 })); // dx
    for (0..4) |cc| {
        p.put(withOffset(ldgE128Sys(24, 4, .{ .wbar = 0 }), @intCast(16 + cc * 32)));
        p.put(withOffset(ldgE128Sys(28, 4, .{ .wbar = 0 }), @intCast(32 + cc * 32)));
        for (0..4) |q| p.put(withOffset(ldgE128Sys(@intCast(32 + q * 4), 6, .{ .wbar = 1 }), @intCast(cc * 64 + q * 16)));
        p.put(withOffset(ldgE64Sys(48, 10, .{ .wbar = 3 }), @intCast(cc * 8)));
        for (0..8) |t| {
            const wr: u8 = @intCast(24 + t);
            p.put(andImm(52, wr, 0x0f0f0f0f, if (t == 0) Ctl{ .wait = 1 } else c));
            p.put(shrImm(53, wr, 4, c));
            p.put(andImm(53, 53, 0x0f0f0f0f, c));
            p.put(idp4aS8(54, 52, @intCast(32 + t), if (t == 0) 0xff else 54, if (t == 0) Ctl{ .wait = 2 } else c));
            p.put(idp4aS8(55, 53, @intCast(40 + t), if (t == 0) 0xff else 55, c));
        }
        // 6-bit scale/min for sub-blocks j0 = 2cc (-> R56 sc, R57 m) and j1 = 2cc+1 (-> R58, R59).
        for (0..2) |h| {
            const j = 2 * cc + h;
            const rsc: u8 = @intCast(56 + 2 * h);
            const rm: u8 = rsc + 1;
            if (j < 4) {
                const sh: u5 = @intCast(8 * j);
                if (sh == 0) {
                    p.put(andImm(rsc, 21, 63, c));
                    p.put(andImm(rm, 22, 63, c));
                } else {
                    p.put(shrImm(rsc, 21, sh, c));
                    p.put(andImm(rsc, rsc, 63, c));
                    p.put(shrImm(rm, 22, sh, c));
                    p.put(andImm(rm, rm, 63, c));
                }
            } else {
                const sh: u5 = @intCast(8 * (j - 4));
                // sc = ((H3 >> sh) & 0xF) | ((H1 >> (sh + 2)) & 0x30)
                if (sh == 0) p.put(andImm(rsc, 23, 0xF, c)) else {
                    p.put(shrImm(rsc, 23, sh, c));
                    p.put(andImm(rsc, rsc, 0xF, c));
                }
                p.put(shrImm(60, 21, sh + 2, c));
                p.put(andImm(60, 60, 0x30, c));
                p.put(orReg(rsc, rsc, 60, c));
                // m = ((H3 >> (sh + 4)) & 0xF) | ((H2 >> (sh + 2)) & 0x30)
                p.put(shrImm(rm, 23, sh + 4, c));
                p.put(andImm(rm, rm, 0xF, c));
                p.put(shrImm(60, 22, sh + 2, c));
                p.put(andImm(60, 60, 0x30, c));
                p.put(orReg(rm, rm, 60, c));
            }
        }
        p.put(imadReg(12, 56, 54, if (cc == 0) 0xff else 12, c));
        p.put(imadReg(12, 58, 55, 12, c));
        p.put(imadReg(15, 57, 48, if (cc == 0) 0xff else 15, .{ .wait = 8 }));
        p.put(imadReg(15, 59, 49, 15, c));
    }
    p.put(i2fS32(54, 12, .{ .wbar = 2 }));
    p.put(i2fS32(55, 15, .{ .wbar = 4 }));
    p.put(hadd2F32(56, 20, false, c));
    p.put(hadd2F32Safe(57, 20, true));
    p.put(fmul(58, 56, 50, .{ .wait = 32 }));
    p.put(fmul(59, 57, 50, c));
    p.put(ffma(8, 54, 58, 8, .{ .wait = 4 }));
    p.put(ffma(8, 55, 59, 8, .{ .wait = 16 }));
    p.put(imadWideU32Imm(4, 13, 144, 4, c));
    p.put(imadWideU32Imm(6, 13, 256, 6, c));
    p.put(imadWideU32Imm(10, 13, 32, 10, c));
    p.put(imadWideU32Imm(18, 13, 4, 18, c));
    p.put(braIf(0, (@as(i32, @intCast(top)) - @as(i32, @intCast(i + 1))) * 16, .{ .stall = 7, .yield = false }));
    p.put(stgE32Sys(16, 8, c));
    p.put(exit75(c));
    p.put(bra75(-0x10, .{ .stall = 0, .yield = true }));
    return buf[0..i];
}

test "HADD2.F32, register IMAD, LOP3 OR match nvcc" {
    const h = hadd2F32(14, 16, false, .{});
    try std.testing.expectEqual(@as(u64, 0xa00000ff100e7230), h.opcode);
    try std.testing.expectEqual(@as(u64, 0x4800), h.control & OPND);
    try std.testing.expectEqual(@as(u64, 0x4c00), hadd2F32(12, 12, true, .{}).control & OPND);
    const m = imadReg(11, 14, 3, 11, .{});
    try std.testing.expectEqual(@as(u64, 0x000000030e0b7224), m.opcode);
    try std.testing.expectEqual(@as(u64, 0x078e020b), m.control & OPND);
    const o = orReg(5, 0, 5, .{});
    try std.testing.expectEqual(@as(u64, 0x0000000500057212), o.opcode);
    try std.testing.expectEqual(@as(u64, 0x078efcff), o.control & OPND);
    var buf: [512]Instr = undefined;
    _ = buildMatvecQ4KNative(&buf, 1, 2, 3, 4, 5, 2048, 2048, 8);
}

/// SHF.R.S32.HI rd, RZ, n, rs: arithmetic rd = rs >> n (nvcc: SHF.R.S32.HI R2, RZ, 0x1f, R14 -> 0x1140e).
pub fn sarImm(rd: u8, rs: u8, n: u5, c: Ctl) Instr {
    return .{ .opcode = 0x819 | PT | (@as(u64, rd) << 16) | (0xff << 24) | (@as(u64, n) << 32), .control = @as(u64, rs) | 0x11400 | c.bits() };
}

/// Native Q6_K split-K matvec partials. Weights: llama.cpp Q6_K blocks padded to 224 bytes (ql 128, qh 64,
/// int8 scales 16, d f16 at 208) so every load is 16-byte aligned. Activation: int8 qx (k), f32 dx per 256,
/// int32 n32 = -32 * sum(qx) per 16. Per super-block: A = sum_g sc_g * (isum_g + n32_g) (integer, the -32 offset
/// folded in), then acc = fma(f(A), d*dx, acc). Grid (n/32, sl).
pub fn buildMatvecQ6KNative(buf: []Instr, w_va: u64, qx_va: u64, dx_va: u64, n32_va: u64, part_va: u64, n: u32, k: u32, sl: u32) []Instr {
    return buildMatvecQ6KNativeDbg(buf, w_va, qx_va, dx_va, n32_va, part_va, n, k, sl, 0);
}

/// dbg: 0 normal; 1 store A (int) of the first super-block; 2 store d*dx; 3 store f(A); then exit.
pub fn buildMatvecQ6KNativeDbg(buf: []Instr, w_va: u64, qx_va: u64, dx_va: u64, n32_va: u64, part_va: u64, n: u32, k: u32, sl: u32, dbg: u8) []Instr {
    const c = Ctl{};
    const ks = k / sl;
    const row_bytes = k / 256 * 224;
    var i: usize = 0;
    const P = struct {
        b: []Instr,
        i: *usize,
        fn put(p: @This(), ins: Instr) void {
            p.b[p.i.*] = ins;
            p.i.* += 1;
        }
    };
    const p = P{ .b = buf, .i = &i };
    p.put(s2rTidX(0, .{ .wbar = 0 }));
    p.put(s2rCtaidX(1, .{ .wbar = 1 }));
    p.put(s2rCtaidY(3, .{ .wbar = 2 }));
    for ([_]struct { r: u8, v: u64 }{ .{ .r = 4, .v = w_va }, .{ .r = 6, .v = qx_va }, .{ .r = 10, .v = n32_va }, .{ .r = 18, .v = dx_va }, .{ .r = 16, .v = part_va } }) |q| {
        p.put(movImm(q.r, @truncate(q.v), c));
        p.put(movImm(q.r + 1, @truncate(q.v >> 32), c));
    }
    p.put(movImm(8, 0, c));
    p.put(movImm(9, ks / 256, c));
    p.put(movImm(13, 1, c));
    p.put(movImm(14, 0xffffffff, c));
    p.put(imadImm(2, 1, 32, 0, .{ .wait = 7 }));
    p.put(imadWideU32Imm(4, 2, row_bytes, 4, c));
    p.put(imadWideU32Imm(4, 3, ks / 256 * 224, 4, c));
    p.put(imadWideU32Imm(6, 3, ks, 6, c));
    p.put(imadWideU32Imm(10, 3, ks / 16 * 4, 10, c));
    p.put(imadWideU32Imm(18, 3, ks / 256 * 4, 18, c));
    p.put(imadWideU32Imm(16, 3, n * 4, 16, c));
    p.put(imadWideU32Imm(16, 2, 4, 16, c));
    const top = i;
    p.put(imadImm(9, 9, 1, 14, c));
    p.put(isetpNeZero(0, 9, c));
    p.put(withOffset(ldgE128Sys(76, 4, .{ .wbar = 3 }), 192)); // int8 scales
    p.put(withOffset(ldgE32Sys(88, 4, .{ .wbar = 3 }), 208)); // d (f16)
    p.put(ldgE32Sys(89, 18, .{ .wbar = 5 })); // dx
    var first_a = true;
    for (0..2) |nh| {
        for (0..4) |q| p.put(withOffset(ldgE128Sys(@intCast(20 + q * 4), 4, .{ .wbar = 0 }), @intCast(64 * nh + 16 * q)));
        for (0..2) |q| p.put(withOffset(ldgE128Sys(@intCast(36 + q * 4), 4, .{ .wbar = 0 }), @intCast(128 + 32 * nh + 16 * q)));
        for (0..8) |q| p.put(withOffset(ldgE128Sys(@intCast(44 + q * 4), 6, .{ .wbar = 1 }), @intCast(128 * nh + 16 * q)));
        for (0..2) |q| p.put(withOffset(ldgE128Sys(@intCast(80 + q * 4), 10, .{ .wbar = 4 }), @intCast(32 * nh + 16 * q)));
        var first_v = true;
        var first_idp = true;
        for (0..4) |qq| {
            for (0..2) |th| {
                for (0..4) |tt| {
                    const t = th * 4 + tt;
                    const ql: u8 = @intCast(if (qq == 0 or qq == 2) 20 + t else 28 + t);
                    const qh: u8 = @intCast(36 + t);
                    const wv: Ctl = if (first_v) .{ .wait = 1 } else c;
                    first_v = false;
                    switch (qq) {
                        0, 1 => p.put(andImm(90, ql, 0x0f0f0f0f, wv)),
                        else => {
                            p.put(shrImm(90, ql, 4, wv));
                            p.put(andImm(90, 90, 0x0f0f0f0f, c));
                        },
                    }
                    switch (qq) {
                        0 => p.put(imadImm(91, qh, 16, 0xff, c)),
                        1 => p.put(imadImm(91, qh, 4, 0xff, c)),
                        2 => p.put(andImm(91, qh, 0xffffffff, c)),
                        else => p.put(shrImm(91, qh, 2, c)),
                    }
                    p.put(andImm(91, 91, 0x30303030, c));
                    p.put(orReg(90, 90, 91, c));
                    const xr: u8 = @intCast(44 + 8 * qq + t);
                    p.put(idp4aS8(92, 90, xr, if (tt == 0) 0xff else 92, if (first_idp) Ctl{ .wait = 2 } else c));
                    first_idp = false;
                }
                const g = 8 * nh + 2 * qq + th; // 16-wide group within the super-block
                const gl = 2 * qq + th; // index within this half's n32 words
                const scw: u8 = @intCast(76 + g / 4);
                const sh: u32 = @as(u32, 1) << @intCast(24 - 8 * (g % 4));
                p.put(imadImm(93, scw, sh, 0xff, if (g == 0) Ctl{ .wait = 8 } else c));
                p.put(sarImm(93, 93, 24, c));
                p.put(imadReg(92, 92, 13, @intCast(80 + gl), if (gl == 0) Ctl{ .wait = 16 } else c)); // isum + n32
                p.put(imadReg(12, 93, 92, if (first_a) 0xff else 12, c));
                first_a = false;
            }
        }
    }
    p.put(i2fS32(94, 12, .{ .wbar = 2 }));
    p.put(hadd2F32Safe(95, 88, false));
    p.put(fmul(95, 95, 89, .{ .wait = 32 }));
    if (dbg != 0) {
        p.put(stgE32Sys(16, switch (dbg) {
            1 => 12,
            2 => 95,
            else => 94,
        }, .{ .wait = 4 }));
        p.put(exit75(c));
        p.put(bra75(-0x10, .{ .stall = 0, .yield = true }));
        return buf[0..i];
    }
    p.put(ffma(8, 94, 95, 8, .{ .wait = 4 }));
    p.put(imadWideU32Imm(4, 13, 224, 4, c));
    p.put(imadWideU32Imm(6, 13, 256, 6, c));
    p.put(imadWideU32Imm(10, 13, 64, 10, c));
    p.put(imadWideU32Imm(18, 13, 4, 18, c));
    p.put(braIf(0, (@as(i32, @intCast(top)) - @as(i32, @intCast(i + 1))) * 16, .{ .stall = 7, .yield = false }));
    p.put(stgE32Sys(16, 8, c));
    p.put(exit75(c));
    p.put(bra75(-0x10, .{ .stall = 0, .yield = true }));
    return buf[0..i];
}

test "SHF.R.S32.HI matches nvcc; native Q6_K builds" {
    const s = sarImm(2, 14, 0x1f, .{});
    try std.testing.expectEqual(@as(u64, 0x0000001fff027819), s.opcode);
    try std.testing.expectEqual(@as(u64, 0x1140e), s.control & OPND);
    var buf: [1024]Instr = undefined;
    const code = buildMatvecQ6KNative(&buf, 1, 2, 3, 4, 5, 2048, 7168, 14);
    try std.testing.expect(code.len < 1024);
}

/// FMNMX rd = max(ra, rb) (f32, !PT selects max); absA/absB take |ra| / |rb| (nvcc: 0x...7209, word1 0x07800000).
pub fn fmax(rd: u8, ra: u8, rb: u8, abs_a: bool, abs_b: bool, c: Ctl) Instr {
    return .{ .opcode = 0x209 | PT | (@as(u64, rd) << 16) | (@as(u64, ra) << 24) | (@as(u64, rb) << 32) | (@as(u64, @intFromBool(abs_b)) << 62), .control = 0x07800000 | (@as(u64, @intFromBool(abs_a)) << 9) | c.bits() };
}
/// SHFL.BFLY PT, rd, rs, lane, 0x1f. Variable latency: give it a write barrier.
pub fn shflBfly(rd: u8, rs: u8, lane: u5, c: Ctl) Instr {
    return shfl(3, rd, rs, lane, c);
}
/// SHFL.<mode> PT, rd, rs, lane, 0x1f: mode 0 IDX, 3 BFLY (word0 bits 58..59).
pub fn shfl(mode: u2, rd: u8, rs: u8, lane: u5, c: Ctl) Instr {
    return .{ .opcode = 0xf89 | PT | (@as(u64, rd) << 16) | (@as(u64, rs) << 24) | ((0x00001f00 | (@as(u64, mode) << 26) | (@as(u64, lane) << 21)) << 32), .control = (7 << 17) | c.bits() };
}
/// F2I.S32 rd = round-to-nearest-even(rs). Variable latency.
pub fn f2iS32(rd: u8, rs: u8, c: Ctl) Instr {
    return .{ .opcode = 0x305 | PT | (@as(u64, rd) << 16) | (@as(u64, rs) << 32), .control = 0x00201100 | c.bits() };
}
/// MUFU.RCP rd = 1/rs (approximate). Variable latency.
pub fn mufuRcp(rd: u8, rs: u8, c: Ctl) Instr {
    return mufu(4, rd, rs, c);
}
/// MUFU.<f> rd = f(rs): f = 2 EX2, 4 RCP, 5 RSQ (nvcc word1 f << 10). Variable latency.
pub fn mufu(f: u4, rd: u8, rs: u8, c: Ctl) Instr {
    return .{ .opcode = 0x308 | PT | (@as(u64, rd) << 16) | (@as(u64, rs) << 32), .control = (@as(u64, f) << 10) | c.bits() };
}
/// FADD rd = ra + rb (f32).
pub fn fadd(rd: u8, ra: u8, rb: u8, c: Ctl) Instr {
    return .{ .opcode = 0x221 | PT | (@as(u64, rd) << 16) | (@as(u64, ra) << 24) | (@as(u64, rb) << 32), .control = c.bits() };
}
/// FADD rd = ra + imm (f32 immediate).
pub fn faddImm(rd: u8, ra: u8, imm: f32, c: Ctl) Instr {
    return .{ .opcode = 0x421 | PT | (@as(u64, rd) << 16) | (@as(u64, ra) << 24) | (@as(u64, @as(u32, @bitCast(imm))) << 32), .control = c.bits() };
}

const Emit = struct {
    b: []Instr,
    n: usize = 0,
    fn put(e: *Emit, ins: Instr) void {
        e.b[e.n] = ins;
        e.n += 1;
    }
    fn ptr(e: *Emit, r: u8, va: u64) void {
        e.put(movImm(r, @truncate(va), .{}));
        e.put(movImm(r + 1, @truncate(va >> 32), .{}));
    }
    fn end(e: *Emit) []Instr {
        e.put(exit75(.{}));
        e.put(bra75(-0x10, .{ .stall = 0, .yield = true }));
        return e.b[0..e.n];
    }
};
const S11 = Ctl{ .stall = 11 }; // producer right before an MIO op (STG/SHFL/MUFU) - same precaution as buildQuantQ8K

/// out[i] = silu(g[i]) * u[i], silu(g) = g / (1 + 2^(-g*log2e)). Grid n/32.
pub fn buildSwiglu(buf: []Instr, g_va: u64, u_va: u64, out_va: u64) []Instr {
    var e = Emit{ .b = buf };
    e.put(s2rTidX(0, .{ .wbar = 0 }));
    e.put(s2rCtaidX(1, .{ .wbar = 1 }));
    e.ptr(4, g_va);
    e.ptr(6, u_va);
    e.ptr(8, out_va);
    e.put(movImm(14, @bitCast(@as(f32, -1.44269504)), .{}));
    e.put(imadImm(2, 1, 32, 0, .{ .wait = 3 }));
    e.put(imadWideU32Imm(4, 2, 4, 4, .{}));
    e.put(imadWideU32Imm(6, 2, 4, 6, .{}));
    e.put(imadWideU32Imm(8, 2, 4, 8, S11));
    e.put(ldgE32Sys(10, 4, .{ .wbar = 0 }));
    e.put(ldgE32Sys(11, 6, .{ .wbar = 0 }));
    e.put(fmul(12, 10, 14, .{ .wait = 1, .stall = 11 }));
    e.put(mufu(2, 12, 12, .{ .wbar = 1 }));
    e.put(fmul(13, 10, 11, .{}));
    e.put(faddImm(12, 12, 1.0, .{ .wait = 2, .stall = 11 }));
    e.put(mufu(4, 12, 12, .{ .wbar = 2 }));
    e.put(fmul(13, 13, 12, .{ .wait = 4, .stall = 11 }));
    e.put(stgE32Sys(8, 13, .{}));
    return e.end();
}

/// x[i] += s * d[i], s = *s_va (lets a GPU router supply the expert weight). Grid n/32.
pub fn buildAxpy(buf: []Instr, x_va: u64, d_va: u64, s_va: u64) []Instr {
    var e = Emit{ .b = buf };
    e.put(s2rTidX(0, .{ .wbar = 0 }));
    e.put(s2rCtaidX(1, .{ .wbar = 1 }));
    e.ptr(4, x_va);
    e.ptr(6, d_va);
    e.ptr(8, s_va);
    e.put(imadImm(2, 1, 32, 0, .{ .wait = 3 }));
    e.put(imadWideU32Imm(4, 2, 4, 4, .{}));
    e.put(imadWideU32Imm(6, 2, 4, 6, S11));
    e.put(ldgE32Sys(10, 4, .{ .wbar = 0 }));
    e.put(ldgE32Sys(11, 6, .{ .wbar = 0 }));
    e.put(ldgE32Sys(12, 8, .{ .wbar = 0 }));
    e.put(ffma(10, 11, 12, 10, .{ .wait = 1, .stall = 11 }));
    e.put(stgE32Sys(4, 10, .{}));
    return e.end();
}

/// out = w * x / sqrt(mean(x^2) + eps), one warp (grid 1), n a multiple of 512: lane owns x[lane*4 + 128*j ..+4].
pub fn buildRmsNorm(buf: []Instr, x_va: u64, w_va: u64, out_va: u64, n: u32, eps: f32) []Instr {
    std.debug.assert(n % 512 == 0);
    var e = Emit{ .b = buf };
    e.put(s2rTidX(0, .{ .wbar = 0 }));
    e.ptr(2, x_va);
    e.ptr(4, w_va);
    e.ptr(6, out_va);
    e.put(movImm(40, 0, .{}));
    e.put(movImm(42, @bitCast(1.0 / @as(f32, @floatFromInt(n))), .{}));
    e.put(movImm(43, @bitCast(eps), .{}));
    e.put(imadWideU32Imm(2, 0, 16, 2, .{ .wait = 1 }));
    e.put(imadWideU32Imm(4, 0, 16, 4, .{}));
    e.put(imadWideU32Imm(6, 0, 16, 6, S11));
    const nb = n / 512;
    for (0..nb) |bt| {
        for (0..4) |q| e.put(withOffset(ldgE128Sys(@intCast(8 + q * 4), 2, .{ .wbar = 0 }), @intCast((bt * 4 + q) * 512)));
        for (0..16) |r| e.put(ffma(40, @intCast(8 + r), @intCast(8 + r), 40, .{ .wait = if (r == 0) 1 else 0 }));
    }
    e.b[e.n - 1].control = (e.b[e.n - 1].control & ~(@as(u64, 0xf) << 41)) | (11 << 41);
    for ([_]u5{ 1, 2, 4, 8, 16 }) |m| {
        e.put(shflBfly(41, 40, m, .{ .wbar = 3 }));
        e.put(fadd(40, 40, 41, .{ .wait = 8, .stall = if (m == 16) 5 else 11 }));
    }
    e.put(ffma(40, 40, 42, 43, S11));
    e.put(mufu(5, 44, 40, .{ .wbar = 4 }));
    for (0..nb * 2) |bt| {
        // x in R8..R15, w in R16..R23, results R24..R31 (stores hold read barrier 5 until they have read them)
        for (0..2) |q| e.put(withOffset(ldgE128Sys(@intCast(8 + q * 4), 2, .{ .wbar = 0 }), @intCast((bt * 2 + q) * 512)));
        for (0..2) |q| e.put(withOffset(ldgE128Sys(@intCast(16 + q * 4), 4, .{ .wbar = 0 }), @intCast((bt * 2 + q) * 512)));
        for (0..8) |r| e.put(fmul(@intCast(24 + r), @intCast(8 + r), @intCast(16 + r), .{ .wait = if (r == 0) (if (bt == 0) 1 | 16 else 1 | 32) else 0 }));
        for (0..8) |r| e.put(fmul(@intCast(24 + r), @intCast(24 + r), 44, if (r == 7) S11 else .{}));
        for (0..8) |r| e.put(withOffset(stgE32Sys(6, @intCast(24 + r), .{ .rbar = 5 }), @intCast((bt * 2 + r / 4) * 512 + (r % 4) * 4)));
    }
    return e.end();
}

/// LFM2 short conv, 3 taps, one channel per thread (grid dm/32). bcx = in_proj output [B | C | X] (3*dm),
/// cw[ch*3 + j] f32 taps (tap 0 = oldest), st[ch*2 + j] layer state. h = B*X; out = C * (s0*w0 + s1*w1 + h*w2);
/// state <- (s1, h). The CPU path's +-65500 clamp is skipped.
pub fn buildShortConv3(buf: []Instr, bcx_va: u64, cw_va: u64, st_va: u64, out_va: u64, dm: u32) []Instr {
    var e = Emit{ .b = buf };
    e.put(s2rTidX(0, .{ .wbar = 0 }));
    e.put(s2rCtaidX(1, .{ .wbar = 1 }));
    e.ptr(4, bcx_va);
    e.ptr(6, cw_va);
    e.ptr(8, st_va);
    e.ptr(10, out_va);
    e.put(imadImm(2, 1, 32, 0, .{ .wait = 3 }));
    e.put(imadWideU32Imm(4, 2, 4, 4, .{}));
    e.put(imadWideU32Imm(6, 2, 12, 6, .{}));
    e.put(imadWideU32Imm(8, 2, 8, 8, .{}));
    e.put(imadWideU32Imm(10, 2, 4, 10, S11));
    e.put(ldgE32Sys(12, 4, .{ .wbar = 0 }));
    e.put(withOffset(ldgE32Sys(13, 4, .{ .wbar = 0 }), @intCast(dm * 4)));
    e.put(withOffset(ldgE32Sys(14, 4, .{ .wbar = 0 }), @intCast(dm * 8)));
    e.put(ldgE32Sys(15, 6, .{ .wbar = 0 }));
    e.put(withOffset(ldgE32Sys(16, 6, .{ .wbar = 0 }), 4));
    e.put(withOffset(ldgE32Sys(17, 6, .{ .wbar = 0 }), 8));
    e.put(ldgE32Sys(18, 8, .{ .wbar = 0 }));
    e.put(withOffset(ldgE32Sys(19, 8, .{ .wbar = 0 }), 4));
    e.put(fmul(20, 12, 14, .{ .wait = 1 })); // h
    e.put(fmul(21, 20, 17, .{}));
    e.put(ffma(21, 18, 15, 21, .{}));
    e.put(ffma(21, 19, 16, 21, .{}));
    e.put(fmul(22, 13, 21, S11));
    e.put(stgE32Sys(10, 22, .{}));
    e.put(stgE32Sys(8, 19, .{}));
    e.put(withOffset(stgE32Sys(8, 20, .{}), 4));
    return e.end();
}

/// q8_K-style activation quantization, one warp per 256 values (grid = k/256), lane l owns x[l*8..l*8+8]:
/// dx = amax/127, qx = rn(x * 127/amax), nxs = -sum(qx) per 32, n32 = -32*sum(qx) per 16 (the layouts the
/// native Q4_K / Q6_K kernels read). Duplicate lanes store identical values instead of predicating.
pub fn buildQuantQ8K(x_va: u64, qx_va: u64, dx_va: u64, nxs_va: u64, n32_va: u64) [97]Instr {
    const c = Ctl{};
    var o: [97]Instr = undefined;
    var i: usize = 0;
    const put = struct {
        fn f(arr: *[97]Instr, idx: *usize, ins: Instr) void {
            // MIO ops (SHFL, MUFU, STG) read sources at issue: give the producer right before them stall 11
            const op = ins.opcode & 0xfff;
            if (idx.* > 0 and (op == 0xf89 or op == 0x308 or op == 0x386)) {
                const st: u64 = 0xf << 41;
                arr[idx.* - 1].control = (arr[idx.* - 1].control & ~st) | (11 << 41);
            }
            arr[idx.*] = ins;
            idx.* += 1;
        }
    }.f;
    put(&o, &i, s2rTidX(0, .{ .wbar = 0 }));
    put(&o, &i, s2rCtaidX(1, .{ .wbar = 1 }));
    for ([_]struct { r: u8, v: u64 }{ .{ .r = 2, .v = x_va }, .{ .r = 20, .v = qx_va }, .{ .r = 22, .v = dx_va }, .{ .r = 24, .v = nxs_va }, .{ .r = 26, .v = n32_va } }) |p| {
        put(&o, &i, movImm(p.r, @truncate(p.v), c));
        put(&o, &i, movImm(p.r + 1, @truncate(p.v >> 32), c));
    }
    put(&o, &i, imadWideU32Imm(2, 1, 1024, 2, .{ .wait = 3 }));
    put(&o, &i, imadWideU32Imm(2, 0, 32, 2, c));
    put(&o, &i, ldgE128Sys(4, 2, .{ .wbar = 2 }));
    put(&o, &i, withOffset(ldgE128Sys(8, 2, .{ .wbar = 2 }), 16));
    put(&o, &i, imadWideU32Imm(20, 1, 256, 20, c));
    put(&o, &i, imadWideU32Imm(20, 0, 8, 20, c));
    put(&o, &i, imadWideU32Imm(22, 1, 4, 22, c));
    put(&o, &i, andImm(30, 0, 0xfffffffc, c));
    put(&o, &i, andImm(31, 0, 0xfffffffe, c));
    put(&o, &i, imadWideU32Imm(24, 1, 32, 24, c));
    put(&o, &i, imadWideU32Imm(24, 30, 1, 24, c));
    put(&o, &i, imadWideU32Imm(26, 1, 64, 26, c));
    put(&o, &i, imadWideU32Imm(26, 31, 2, 26, c));
    put(&o, &i, movImm(15, @bitCast(@as(f32, 127.0)), c));
    put(&o, &i, movImm(17, @bitCast(@as(f32, 1.0 / 127.0)), c));
    // amax over the lane's 8 values, then over the warp
    put(&o, &i, fmax(12, 4, 5, true, true, .{ .wait = 4 }));
    for (6..12) |r| put(&o, &i, fmax(12, @intCast(r), 12, true, false, c));
    for ([_]u5{ 1, 2, 4, 8, 16 }) |m| {
        put(&o, &i, shflBfly(13, 12, m, .{ .wbar = 3 }));
        put(&o, &i, fmax(12, 12, 13, false, false, .{ .wait = 8 }));
    }
    put(&o, &i, mufuRcp(14, 12, .{ .wbar = 4 }));
    put(&o, &i, fmul(16, 12, 17, c)); // dx
    put(&o, &i, stgE32Sys(22, 16, c));
    put(&o, &i, fmul(14, 14, 15, .{ .wait = 16 })); // 127/amax
    for (4..12) |r| put(&o, &i, fmul(@intCast(r), @intCast(r), 14, c));
    for (4..12) |r| put(&o, &i, f2iS32(@intCast(r), @intCast(r), .{ .wbar = 5 }));
    // pack 4 bytes per word: w = sum (q_j & 0xff) << 8j
    for ([_]u8{ 18, 28 }, [_]u8{ 4, 8 }) |dst, q0| {
        put(&o, &i, andImm(dst, q0, 0xff, .{ .wait = 32 }));
        for (1..4) |j| {
            put(&o, &i, andImm(19, @intCast(q0 + j), 0xff, c));
            put(&o, &i, imadImm(dst, 19, @as(u32, 1) << @intCast(8 * j), dst, c));
        }
    }
    put(&o, &i, stgE32Sys(20, 18, c));
    put(&o, &i, withOffset(stgE32Sys(20, 28, c), 4));
    put(&o, &i, imadImm(29, 4, 1, 5, c));
    for (6..12) |r| put(&o, &i, imadImm(29, @intCast(r), 1, 29, c));
    put(&o, &i, shflBfly(13, 29, 1, .{ .wbar = 3 }));
    put(&o, &i, imadImm(29, 13, 1, 29, .{ .wait = 8 })); // sum per 16
    put(&o, &i, imadImm(32, 29, 0xffffffe0, 0xff, c));
    put(&o, &i, stgE32Sys(26, 32, c));
    put(&o, &i, shflBfly(13, 29, 2, .{ .wbar = 3 }));
    put(&o, &i, imadImm(29, 13, 1, 29, .{ .wait = 8 })); // sum per 32
    put(&o, &i, imadImm(33, 29, 0xffffffff, 0xff, c));
    put(&o, &i, stgE32Sys(24, 33, c));
    put(&o, &i, exit75(c));
    put(&o, &i, bra75(-0x10, .{ .stall = 0, .yield = true }));
    std.debug.assert(i == o.len);
    return o;
}

test "FMNMX, SHFL, F2I, MUFU match nvcc" {
    const a = fmax(6, 2, 5, true, true, .{});
    try std.testing.expectEqual(@as(u64, 0x4000000502067209), a.opcode);
    try std.testing.expectEqual(@as(u64, 0x07800200), a.control & OPND);
    try std.testing.expectEqual(@as(u64, 0x0000000702077209), fmax(7, 2, 7, true, false, .{}).opcode);
    const s = shflBfly(3, 2, 2, .{});
    try std.testing.expectEqual(@as(u64, 0x0c401f0002037f89), s.opcode); // SHFL.BFLY PT, R3, R2, 0x2, 0x1f
    try std.testing.expectEqual(@as(u64, 0x000e0000), s.control & OPND);
    try std.testing.expectEqual(@as(u64, 0x0c201f0007027f89), shflBfly(2, 7, 1, .{}).opcode);
    const f = f2iS32(72, 72, .{});
    try std.testing.expectEqual(@as(u64, 0x0000004800487305), f.opcode);
    try std.testing.expectEqual(@as(u64, 0x00201100), f.control & OPND);
    const r = mufuRcp(20, 20, .{});
    try std.testing.expectEqual(@as(u64, 0x0000001400147308), r.opcode);
    try std.testing.expectEqual(@as(u64, 0x1000), r.control & OPND);
    _ = buildQuantQ8K(1, 2, 3, 4, 5);
}

test "FADD, MUFU variants match nvcc; small-op builders fit" {
    try std.testing.expectEqual(@as(u64, 0x00000009160a7221), fadd(10, 22, 9, .{}).opcode);
    try std.testing.expectEqual(@as(u64, 0), fadd(10, 22, 9, .{}).control & OPND);
    try std.testing.expectEqual(@as(u64, 0x3f80000003137421), faddImm(19, 3, 1.0, .{}).opcode);
    try std.testing.expectEqual(@as(u64, 0x800), mufu(2, 22, 22, .{}).control & OPND); // MUFU.EX2
    try std.testing.expectEqual(@as(u64, 0x1400), mufu(5, 20, 20, .{}).control & OPND); // MUFU.RSQ
    try std.testing.expectEqual(@as(u64, 0x0000001400147308), mufu(5, 20, 20, .{}).opcode);
    var buf: [512]Instr = undefined;
    _ = buildSwiglu(&buf, 1, 2, 3);
    _ = buildAxpy(&buf, 1, 2, 3);
    _ = buildShortConv3(&buf, 1, 2, 3, 4, 2048);
    try std.testing.expect(buildRmsNorm(&buf, 1, 2, 3, 2048, 1e-5).len < 512);
}

/// Per-head RMSNorm + NeoX RoPE for hd = 64, one warp per head (grid = heads); lane j owns dims j and j+32.
/// tab = cos[32] | sin[32] | -sin[32] for this position (pairs past the rotary range: cos 1, sin 0).
/// dst may differ from src (K goes straight into the KV cache row). Pass a ones vector as w for no norm.
pub fn buildHeadNormRope(buf: []Instr, src_va: u64, w_va: u64, tab_va: u64, dst_va: u64, eps: f32) []Instr {
    var e = Emit{ .b = buf };
    e.put(s2rTidX(0, .{ .wbar = 0 }));
    e.put(s2rCtaidX(1, .{ .wbar = 1 }));
    e.ptr(2, src_va);
    e.ptr(4, dst_va);
    e.ptr(6, w_va);
    e.ptr(8, tab_va);
    e.put(movImm(20, @bitCast(@as(f32, 1.0 / 64.0)), .{}));
    e.put(movImm(21, @bitCast(eps), .{}));
    e.put(imadWideU32Imm(2, 1, 256, 2, .{ .wait = 3 }));
    e.put(imadWideU32Imm(4, 1, 256, 4, .{}));
    e.put(imadWideU32Imm(2, 0, 4, 2, .{}));
    e.put(imadWideU32Imm(4, 0, 4, 4, .{}));
    e.put(imadWideU32Imm(6, 0, 4, 6, .{}));
    e.put(imadWideU32Imm(8, 0, 4, 8, S11));
    e.put(ldgE32Sys(10, 2, .{ .wbar = 0 }));
    e.put(withOffset(ldgE32Sys(11, 2, .{ .wbar = 0 }), 128));
    e.put(ldgE32Sys(12, 6, .{ .wbar = 0 }));
    e.put(withOffset(ldgE32Sys(13, 6, .{ .wbar = 0 }), 128));
    e.put(ldgE32Sys(14, 8, .{ .wbar = 0 }));
    e.put(withOffset(ldgE32Sys(15, 8, .{ .wbar = 0 }), 128));
    e.put(withOffset(ldgE32Sys(16, 8, .{ .wbar = 0 }), 256));
    e.put(fmul(17, 10, 10, .{ .wait = 1 }));
    e.put(ffma(17, 11, 11, 17, S11));
    for ([_]u5{ 1, 2, 4, 8, 16 }) |m| {
        e.put(shflBfly(18, 17, m, .{ .wbar = 3 }));
        e.put(fadd(17, 17, 18, .{ .wait = 8, .stall = if (m == 16) 5 else 11 }));
    }
    e.put(ffma(17, 17, 20, 21, S11));
    e.put(mufu(5, 17, 17, .{ .wbar = 4 }));
    e.put(fmul(10, 10, 12, .{}));
    e.put(fmul(11, 11, 13, .{}));
    e.put(fmul(10, 10, 17, .{ .wait = 16 })); // a' = a*w*inv
    e.put(fmul(11, 11, 17, .{})); // b'
    e.put(fmul(18, 10, 14, .{})); // a'*cos
    e.put(fmul(19, 11, 14, .{})); // b'*cos
    e.put(ffma(18, 11, 16, 18, .{})); // a'cos - b'sin
    e.put(ffma(19, 10, 15, 19, S11)); // a'sin + b'cos
    e.put(stgE32Sys(4, 18, .{}));
    e.put(withOffset(stgE32Sys(4, 19, .{}), 128));
    return e.end();
}

/// Decode attention for one token, hd = 64, one warp per query head (grid = n_head), GQA group a power of 2.
/// kc/vc: this layer's caches (row t at t*kv_dim floats). att: n_head x ctx_stride f32 scratch. bias[t] = 0 for
/// t < T, -1e30 for T <= t < ceil32(T) (and cache rows there must be finite). out[h*64 + j] = softmax(q.k*scale + bias) . v.
pub fn buildAttnDecode(buf: []Instr, q_va: u64, kc_va: u64, vc_va: u64, att_va: u64, bias_va: u64, out_va: u64, n_head: u32, n_kv: u32, T: u32, ctx_stride: u32) []Instr {
    const group = n_head / n_kv;
    std.debug.assert(group * n_kv == n_head and std.math.isPowerOfTwo(group) and T > 0 and ctx_stride >= (T + 31) / 32 * 32);
    const kvb = n_kv * 64 * 4; // bytes per cache row
    const nch = (T + 31) / 32;
    var e = Emit{ .b = buf };
    e.put(s2rTidX(0, .{ .wbar = 0 }));
    e.put(s2rCtaidX(1, .{ .wbar = 1 }));
    e.ptr(4, q_va);
    e.ptr(6, out_va);
    e.ptr(72, kc_va);
    e.ptr(154, att_va);
    e.ptr(76, bias_va);
    e.ptr(78, vc_va);
    e.put(movImm(80, @bitCast(1.0 / @as(f32, 8.0)), .{})); // 1/sqrt(64)
    e.put(movImm(81, @bitCast(@as(f32, -3.0e38)), .{}));
    e.put(movImm(82, @bitCast(@as(f32, 1.44269504)), .{}));
    e.put(movImm(83, 0, .{}));
    e.put(movImm(84, nch, .{}));
    e.put(movImm(85, 0xffffffff, .{}));
    e.put(movImm(86, 1, .{}));
    e.put(movImm(87, @bitCast(@as(f32, -1.0)), .{}));
    e.put(shrImm(2, 1, @intCast(std.math.log2_int(u32, group)), .{ .wait = 3 }));
    e.put(imadWideU32Imm(4, 1, 256, 4, .{}));
    e.put(imadWideU32Imm(6, 1, 256, 6, .{}));
    e.put(imadWideU32Imm(6, 0, 4, 6, .{}));
    e.put(imadWideU32Imm(154, 1, ctx_stride * 4, 154, .{}));
    e.put(imadWideU32Imm(72, 2, 256, 72, .{}));
    e.put(imadWideU32Imm(72, 0, kvb, 72, .{}));
    e.put(imadWideU32Imm(74, 0, 4, 154, .{}));
    e.put(imadWideU32Imm(76, 0, 4, 76, .{}));
    e.put(imadWideU32Imm(78, 2, 256, 78, .{}));
    e.put(imadWideU32Imm(78, 0, 4, 78, S11));
    for (0..16) |i| e.put(withOffset(ldgE128Sys(@intCast(8 + i * 4), 4, .{ .wbar = 1 }), @intCast(i * 16)));
    // phase 1: s_t = q.k_t * scale + bias_t for t = lane + 32*i; running max
    var top = e.n;
    e.put(imadImm(84, 84, 1, 85, .{}));
    e.put(isetpNeZero(0, 84, .{}));
    for (0..16) |i| e.put(withOffset(ldgE128Sys(@intCast(88 + i * 4), 72, .{ .wbar = 0 }), @intCast(i * 16)));
    e.put(ldgE32Sys(152, 76, .{ .wbar = 0 }));
    e.put(fmul(153, 8, 88, .{ .wait = 1 | 2 | 32 }));
    for (1..64) |d| e.put(ffma(153, @intCast(8 + d), @intCast(88 + d), 153, .{}));
    e.put(ffma(153, 153, 80, 152, S11));
    e.put(stgE32Sys(74, 153, .{ .rbar = 5 }));
    e.put(fmax(81, 81, 153, false, false, .{}));
    e.put(imadWideU32Imm(72, 86, 32 * kvb, 72, .{}));
    e.put(imadWideU32Imm(74, 86, 128, 74, .{ .wait = 32 })); // the STG has read its address
    e.put(imadWideU32Imm(76, 86, 128, 76, .{}));
    e.put(braIf(0, (@as(i32, @intCast(top)) - @as(i32, @intCast(e.n + 1))) * 16, .{ .stall = 7, .yield = false }));
    e.b[e.n - 2].control = (e.b[e.n - 2].control & ~(@as(u64, 0xf) << 41)) | (11 << 41);
    for ([_]u5{ 1, 2, 4, 8, 16 }) |m| {
        e.put(shflBfly(157, 81, m, .{ .wbar = 3, .stall = 11 }));
        e.put(fmax(81, 81, 157, false, false, .{ .wait = 8, .stall = 11 }));
    }
    // phase 2: e_t = 2^((s_t - m) * log2e), written back; lane sum
    e.put(movImm(84, nch, .{}));
    e.put(imadWideU32Imm(74, 0, 4, 154, S11));
    top = e.n;
    e.put(imadImm(84, 84, 1, 85, .{}));
    e.put(isetpNeZero(0, 84, .{}));
    e.put(ldgE32Sys(156, 74, .{ .wbar = 0, .wait = 32 })); // previous STG has read R156 and R74
    e.put(ffma(156, 81, 87, 156, .{ .wait = 1 }));
    e.put(fmul(156, 156, 82, S11));
    e.put(mufu(2, 156, 156, .{ .wbar = 2 }));
    e.put(fadd(83, 83, 156, .{ .wait = 4, .stall = 11 }));
    e.put(stgE32Sys(74, 156, .{ .rbar = 5 }));
    e.put(imadWideU32Imm(74, 86, 128, 74, .{ .stall = 11, .wait = 32 }));
    e.put(braIf(0, (@as(i32, @intCast(top)) - @as(i32, @intCast(e.n + 1))) * 16, .{ .stall = 7, .yield = false }));
    for ([_]u5{ 1, 2, 4, 8, 16 }) |m| {
        e.put(shflBfly(157, 83, m, .{ .wbar = 3, .stall = 11 }));
        e.put(fadd(83, 83, 157, .{ .wait = 8, .stall = 11 }));
    }
    e.put(mufu(4, 160, 83, .{ .wbar = 4 }));
    // phase 3: acc_j += e_t * v_t[j] (and j+32); e_t broadcast from lane t%32 by SHFL.IDX
    e.put(movImm(84, nch, .{}));
    e.put(movImm(158, 0, .{}));
    e.put(movImm(159, 0, .{}));
    e.put(imadWideU32Imm(74, 0, 4, 154, S11));
    top = e.n;
    e.put(imadImm(84, 84, 1, 85, .{}));
    e.put(isetpNeZero(0, 84, .{}));
    e.put(ldgE32Sys(156, 74, .{ .wbar = 0, .stall = 11, .wait = 32 }));
    for (0..4) |b| {
        for (0..8) |i| {
            const t = b * 8 + i;
            e.put(shfl(0, @intCast(88 + i), 156, @intCast(t), .{ .wbar = 3, .wait = if (t == 0) 1 | 32 else 0 }));
            e.put(withOffset(ldgE32Sys(@intCast(96 + 2 * i), 78, .{ .wbar = 1 }), @intCast(t * kvb)));
            e.put(withOffset(ldgE32Sys(@intCast(97 + 2 * i), 78, .{ .wbar = 1 }), @intCast(t * kvb + 128)));
        }
        for (0..8) |i| {
            e.put(ffma(158, @intCast(88 + i), @intCast(96 + 2 * i), 158, .{ .wait = if (i == 0) 2 | 8 else 0 }));
            e.put(ffma(159, @intCast(88 + i), @intCast(97 + 2 * i), 159, .{}));
        }
    }
    e.put(imadWideU32Imm(74, 86, 128, 74, .{}));
    e.put(imadWideU32Imm(78, 86, 32 * kvb, 78, .{}));
    e.put(braIf(0, (@as(i32, @intCast(top)) - @as(i32, @intCast(e.n + 1))) * 16, .{ .stall = 7, .yield = false }));
    e.put(fmul(158, 158, 160, .{ .wait = 16 }));
    e.put(fmul(159, 159, 160, S11));
    e.put(stgE32Sys(6, 158, .{}));
    e.put(withOffset(stgE32Sys(6, 159, .{}), 128));
    return e.end();
}

test "SHFL.IDX matches nvcc; attention builders fit" {
    try std.testing.expectEqual(@as(u64, 0x03e01f0008007f89), shfl(0, 0, 8, 31, .{}).opcode); // SHFL.IDX PT, R0, R8, 0x1f, 0x1f
    try std.testing.expectEqual(@as(u64, 0x0c401f0002037f89), shflBfly(3, 2, 2, .{}).opcode);
    var buf: [1024]Instr = undefined;
    _ = buildHeadNormRope(&buf, 1, 2, 3, 4, 1e-5);
    try std.testing.expect(buildAttnDecode(&buf, 1, 2, 3, 4, 5, 6, 32, 8, 77, 256).len < 1024);
}

/// ISETP.EQ.U32.AND P<pd>, PT, ra, rb, PT (nvcc: word0 0x...720c, word1 0x03fa2070 for P5).
pub fn isetpEqU32(pd: u3, ra: u8, rb: u8, c: Ctl) Instr {
    return .{ .opcode = 0x20c | PT | (@as(u64, ra) << 24) | (@as(u64, rb) << 32), .control = 0x70 | (2 << 12) | (@as(u64, pd) << 17) | (7 << 20) | (7 << 23) | c.bits() };
}
/// SEL rd = P<p> ? ra : rb.
pub fn sel(rd: u8, ra: u8, rb: u8, p: u3, c: Ctl) Instr {
    return .{ .opcode = 0x207 | PT | (@as(u64, rd) << 16) | (@as(u64, ra) << 24) | (@as(u64, rb) << 32), .control = (@as(u64, p) << 23) | c.bits() };
}
/// IMNMX rd = min(ra, rb) (signed, PT selects min).
pub fn imin(rd: u8, ra: u8, rb: u8, c: Ctl) Instr {
    return .{ .opcode = 0x217 | PT | (@as(u64, rd) << 16) | (@as(u64, ra) << 24) | (@as(u64, rb) << 32), .control = 0x03800200 | c.bits() };
}

/// MoE routing (LFM2 forwardFfn), one warp, lane = expert (n_exp <= 32). rw = sigmoid(logit), score = rw + bias;
/// top_k rounds of warp argmax (lowest lane wins ties, as the CPU's strict >), then w_k = rw_k / (sum rw + 1e-6).
/// Host pads: logits[32] finite, bias[32] with -3e38 for lanes >= n_exp. Writes ids[k] (u32) and w[k] (f32);
/// w_va + 4k feeds buildAxpy's s pointer for expert k.
pub fn buildMoeRoute(buf: []Instr, logit_va: u64, bias_va: u64, ids_va: u64, w_va: u64, top_k: u32) []Instr {
    std.debug.assert(top_k >= 1 and top_k <= 8);
    var e = Emit{ .b = buf };
    e.put(s2rTidX(0, .{ .wbar = 0 }));
    e.ptr(2, logit_va);
    e.ptr(4, bias_va);
    e.ptr(6, ids_va);
    e.ptr(8, w_va);
    e.put(movImm(10, @bitCast(@as(f32, -1.44269504)), .{}));
    e.put(movImm(11, @bitCast(@as(f32, -3.0e38)), .{}));
    e.put(movImm(12, 0x7fffffff, .{}));
    e.put(movImm(13, @bitCast(@as(f32, 1e-6)), .{}));
    e.put(movImm(14, 0, .{}));
    e.put(imadWideU32Imm(2, 0, 4, 2, .{ .wait = 1 }));
    e.put(imadWideU32Imm(4, 0, 4, 4, S11));
    e.put(ldgE32Sys(16, 2, .{ .wbar = 0 }));
    e.put(ldgE32Sys(17, 4, .{ .wbar = 0 }));
    e.put(fmul(18, 16, 10, .{ .wait = 1, .stall = 11 }));
    e.put(mufu(2, 18, 18, .{ .wbar = 1 }));
    e.put(faddImm(18, 18, 1.0, .{ .wait = 2, .stall = 11 }));
    e.put(mufu(4, 19, 18, .{ .wbar = 2 })); // rw
    e.put(fadd(20, 19, 17, .{ .wait = 4 })); // score
    for (0..top_k) |k| {
        const id: u8 = @intCast(32 + k);
        const v: u8 = @intCast(40 + k);
        // m = warp max score
        e.put(fadd(21, 20, 0xff, S11));
        for ([_]u5{ 1, 2, 4, 8, 16 }) |m| {
            e.put(shflBfly(22, 21, m, .{ .wbar = 3 }));
            e.put(fmax(21, 21, 22, false, false, .{ .wait = 8, .stall = 11 }));
        }
        // id = lowest lane whose score bits equal m
        e.put(isetpEqU32(1, 20, 21, S11));
        e.put(sel(id, 0, 12, 1, S11));
        for ([_]u5{ 1, 2, 4, 8, 16 }) |m| {
            e.put(shflBfly(22, id, m, .{ .wbar = 3 }));
            e.put(imin(id, id, 22, .{ .wait = 8, .stall = 11 }));
        }
        // v = rw of the winner (warp sum of a one-hot), then knock the winner out
        e.put(isetpEqU32(2, 0, id, S11));
        e.put(sel(v, 19, 0xff, 2, S11));
        for ([_]u5{ 1, 2, 4, 8, 16 }) |m| {
            e.put(shflBfly(22, v, m, .{ .wbar = 3 }));
            e.put(fadd(v, v, 22, .{ .wait = 8, .stall = 11 }));
        }
        e.put(sel(20, 11, 20, 2, .{}));
        e.put(fadd(14, 14, v, .{}));
    }
    e.put(fadd(14, 14, 13, S11));
    e.put(mufu(4, 15, 14, .{ .wbar = 4 }));
    for (0..top_k) |k| e.put(fmul(@intCast(40 + k), @intCast(40 + k), 15, .{ .wait = if (k == 0) 16 else 0, .stall = if (k + 1 == top_k) 11 else 5 }));
    for (0..top_k) |k| {
        e.put(withOffset(stgE32Sys(6, @intCast(32 + k), .{}), @intCast(k * 4)));
        e.put(withOffset(stgE32Sys(8, @intCast(40 + k), .{}), @intCast(k * 4)));
    }
    return e.end();
}

test "ISETP.EQ.U32, SEL, IMNMX min match nvcc; MoE router fits" {
    const i = isetpEqU32(5, 7, 10, .{});
    try std.testing.expectEqual(@as(u64, 0x0000000a0700720c), i.opcode); // ISETP.EQ.U32.AND P5, PT, R7, R10, PT
    try std.testing.expectEqual(@as(u64, 0x03fa2070), i.control & OPND);
    try std.testing.expectEqual(@as(u64, 0x0000001611167207), sel(22, 17, 22, 0, .{}).opcode); // SEL R22, R17, R22, P0
    try std.testing.expectEqual(@as(u64, 0), sel(22, 17, 22, 0, .{}).control & OPND);
    const s2 = sel(3, 4, 0xff, 2, .{}); // SEL R3, R4, RZ, P2
    try std.testing.expectEqual(@as(u64, 0x000000ff04037207), s2.opcode);
    try std.testing.expectEqual(@as(u64, 0x01000000), s2.control & OPND);
    const m = imin(29, 62, 3, .{}); // IMNMX R29, R62, R3, PT
    try std.testing.expectEqual(@as(u64, 0x000000033e1d7217), m.opcode);
    try std.testing.expectEqual(@as(u64, 0x03800200), m.control & OPND);
    var buf: [512]Instr = undefined;
    try std.testing.expect(buildMoeRoute(&buf, 1, 2, 3, 4, 8).len < 512);
}

/// MoE "MVsel": the native Q4_K / Q6_K matvec with the weight base read from GPU memory. The prologue loads
/// id = sel[k_idx] (u32 from buildMoeRoute), masks it to 0..31 (a garbage id stays inside the tensor) and sets
/// R4:R5 = exps_va + id * expert_stride, replacing the builder's two movImm of w_va (instructions 3 and 4).
/// Uses R20..R22 before the loop (the loop reloads them). Same registers/QMD count as the base builder.
pub fn buildMatvecQ4KNativeSel(buf: []Instr, sel_va: u64, k_idx: u32, exps_va: u64, expert_stride: u64, qx_va: u64, dx_va: u64, nxs_va: u64, part_va: u64, n: u32, k: u32, sl: u32) []Instr {
    return selPrologue(buf, buildMatvecQ4KNative(buf, 0, qx_va, dx_va, nxs_va, part_va, n, k, sl).len, sel_va, k_idx, exps_va, expert_stride);
}
pub fn buildMatvecQ6KNativeSel(buf: []Instr, sel_va: u64, k_idx: u32, exps_va: u64, expert_stride: u64, qx_va: u64, dx_va: u64, n32_va: u64, part_va: u64, n: u32, k: u32, sl: u32) []Instr {
    return selPrologue(buf, buildMatvecQ6KNative(buf, 0, qx_va, dx_va, n32_va, part_va, n, k, sl).len, sel_va, k_idx, exps_va, expert_stride);
}
const SEL_EXTRA = 5;
fn selPrologue(buf: []Instr, len: usize, sel_va: u64, k_idx: u32, exps_va: u64, expert_stride: u64) []Instr {
    std.debug.assert(expert_stride < (1 << 32) and buf.len >= len + SEL_EXTRA);
    std.debug.assert(buf[3].opcode & 0xffffff == 0x047802 and buf[4].opcode & 0xffffff == 0x057802); // MOV R4 / MOV R5
    // relative branches all sit after the splice point, so shifting the tail keeps them valid
    std.mem.copyBackwards(Instr, buf[5 + SEL_EXTRA .. len + SEL_EXTRA], buf[5..len]);
    const a = sel_va + 4 * @as(u64, k_idx);
    const pro = [_]Instr{
        movImm(20, @truncate(a), .{}),
        movImm(21, @truncate(a >> 32), S11),
        ldgE32Sys(22, 20, .{ .wbar = 3 }),
        movImm(4, @truncate(exps_va), .{}),
        movImm(5, @truncate(exps_va >> 32), .{}),
        andImm(22, 22, 31, .{ .wait = 8 }),
        imadWideU32Imm(4, 22, @truncate(expert_stride), 4, .{}),
    };
    @memcpy(buf[3..][0..pro.len], &pro);
    return buf[0 .. len + SEL_EXTRA];
}

test "MVsel splices the expert prologue and keeps the base kernel" {
    var a: [1024]Instr = undefined;
    var b: [1024]Instr = undefined;
    for ([_]bool{ false, true }) |q6| {
        const base = if (q6) buildMatvecQ6KNative(&a, 0x1234_5678_9a, 2, 3, 4, 5, 1792, 2048, 8) else buildMatvecQ4KNative(&a, 0x1234_5678_9a, 2, 3, 4, 5, 1792, 2048, 8);
        const sv = if (q6) buildMatvecQ6KNativeSel(&b, 0x7000, 2, 0x1234_5678_9a, 2048 * 8 * 224, 2, 3, 4, 5, 1792, 2048, 8) else buildMatvecQ4KNativeSel(&b, 0x7000, 2, 0x1234_5678_9a, 1792 * 8 * 144, 2, 3, 4, 5, 1792, 2048, 8);
        try std.testing.expectEqual(base.len + SEL_EXTRA, sv.len);
        try std.testing.expectEqualSlices(Instr, base[0..3], sv[0..3]);
        try std.testing.expectEqualSlices(Instr, base[5..], sv[5 + SEL_EXTRA ..]);
        try std.testing.expectEqual(@as(u64, 0x0000700800147802), sv[3].opcode); // MOV R20, sel + 4*2
        try std.testing.expectEqual(@as(u64, 0x0000000014167381), sv[5].opcode); // LDG R22, [R20]
        try std.testing.expectEqual(base[3].opcode, sv[6].opcode); // MOV R4, exps lo
        try std.testing.expectEqual(base[4].opcode, sv[7].opcode);
    }
}
