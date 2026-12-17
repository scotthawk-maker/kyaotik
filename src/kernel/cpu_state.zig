//! Read-only snapshot of the CPU protection state Kyaotik runs under (rings phase B, step 1).
//!
//! Hardware ring 3 has to coexist with the UEFI firmware, which owns the GDT, IDT and page tables
//! while boot services are active. Before changing any of them, this module records what the
//! firmware actually set up: control registers, descriptor tables, the task register, and the
//! page-table flags covering Kyaotik's own code and stack. Nothing here writes CPU state.

const std = @import("std");
const builtin = @import("builtin");

pub const Control = struct {
    paging_levels: u8,
    write_protect: bool, // CR0.WP: supervisor writes honour read-only pages
    smep: bool, // CR4.SMEP: supervisor may not execute user pages
    smap: bool, // CR4.SMAP: supervisor may not access user pages (without STAC)
    umip: bool, // CR4.UMIP: SGDT/SIDT/STR fault at CPL 3
    pge: bool,
    nxe: bool, // EFER.NXE: execute-disable bit honoured
    sce: bool, // EFER.SCE: SYSCALL/SYSRET enabled
    long_mode_active: bool, // EFER.LMA
};

pub fn decodeControl(cr0: u64, cr4: u64, efer: u64) Control {
    const bit = struct {
        fn on(v: u64, n: u6) bool {
            return (v >> n) & 1 == 1;
        }
    }.on;
    return .{
        .paging_levels = if (bit(cr4, 12)) 5 else 4,
        .write_protect = bit(cr0, 16),
        .smep = bit(cr4, 20),
        .smap = bit(cr4, 21),
        .umip = bit(cr4, 11),
        .pge = bit(cr4, 7),
        .nxe = bit(efer, 11),
        .sce = bit(efer, 0),
        .long_mode_active = bit(efer, 10),
    };
}

pub const Descriptor = struct {
    present: bool,
    dpl: u2,
    /// true for code/data segments, false for system descriptors (TSS, LDT, gates)
    code_or_data: bool,
    code: bool,
    long_mode: bool,
    sys_type: u4,
};

pub fn decodeDescriptor(raw: u64) Descriptor {
    const access: u8 = @truncate(raw >> 40);
    const flags: u4 = @truncate(raw >> 52);
    return .{
        .present = access & 0x80 != 0,
        .dpl = @truncate(access >> 5),
        .code_or_data = access & 0x10 != 0,
        .code = access & 0x18 == 0x18,
        .long_mode = flags & 0x2 != 0,
        .sys_type = @truncate(access & 0x0F),
    };
}

pub const GdtSummary = struct {
    entries: u16,
    present: u16,
    code64_ring0: u16,
    code64_ring3: u16,
    data_ring3: u16,
    tss: u16,
};

/// Summarises a descriptor table given as raw 8-byte slots. System descriptors in long mode take
/// two slots; their upper half is skipped.
pub fn summarizeGdt(slots: []const u64) GdtSummary {
    var s = GdtSummary{ .entries = @intCast(slots.len), .present = 0, .code64_ring0 = 0, .code64_ring3 = 0, .data_ring3 = 0, .tss = 0 };
    var i: usize = 1; // slot 0 is the null descriptor
    while (i < slots.len) : (i += 1) {
        const d = decodeDescriptor(slots[i]);
        if (!d.present) continue;
        s.present += 1;
        if (d.code_or_data) {
            if (d.code and d.long_mode and d.dpl == 0) s.code64_ring0 += 1;
            if (d.code and d.long_mode and d.dpl == 3) s.code64_ring3 += 1;
            if (!d.code and d.dpl == 3) s.data_ring3 += 1;
        } else {
            if (d.sys_type == 0x9 or d.sys_type == 0xB) s.tss += 1; // available / busy 64-bit TSS
            i += 1; // 16-byte system descriptor
        }
    }
    return s;
}

pub const PageInfo = struct {
    mapped: bool,
    levels_walked: u8,
    /// Effective permissions across all levels (AND of RW/US, OR of NX)
    writable: bool,
    user: bool,
    no_execute: bool,
    page_size: u64,
};

/// Walks the page tables for `vaddr`. `readPhys` returns the u64 at a physical address (the
/// firmware identity-maps memory, so on silicon this is a plain load).
pub fn walk(cr3: u64, vaddr: u64, levels: u8, ctx: anytype, comptime readPhys: fn (@TypeOf(ctx), u64) u64) PageInfo {
    var info = PageInfo{ .mapped = false, .levels_walked = 0, .writable = true, .user = true, .no_execute = false, .page_size = 0 };
    var table: u64 = cr3 & 0x000F_FFFF_FFFF_F000;
    var level: u8 = levels;
    while (level >= 1) : (level -= 1) {
        const shift: u6 = @intCast(12 + 9 * @as(u32, level - 1));
        const index = (vaddr >> shift) & 0x1FF;
        const entry = readPhys(ctx, table + index * 8);
        info.levels_walked += 1;
        if (entry & 1 == 0) return info; // not present
        info.writable = info.writable and (entry & 0x2 != 0);
        info.user = info.user and (entry & 0x4 != 0);
        info.no_execute = info.no_execute or (entry >> 63 == 1);
        const large = entry & 0x80 != 0 and (level == 2 or level == 3);
        if (level == 1 or large) {
            info.mapped = true;
            info.page_size = @as(u64, 1) << shift;
            return info;
        }
        table = entry & 0x000F_FFFF_FFFF_F000;
    }
    return info;
}

pub const Snapshot = struct {
    cr0: u64,
    cr3: u64,
    cr4: u64,
    efer: u64,
    gdt_base: u64,
    gdt_limit: u16,
    idt_base: u64,
    idt_limit: u16,
    tr: u16,
    control: Control,
    gdt: GdtSummary,
    code_page: PageInfo,
    stack_page: PageInfo,
};

const TableReg = extern struct { limit: u16 align(1), base: u64 align(1) };

pub fn readPhysDirect(_: void, addr: u64) u64 {
    return @as(*const volatile u64, @ptrFromInt(addr)).*;
}

/// Live snapshot on the bare-metal UEFI target; null elsewhere (hosted tests run at CPL 3, where
/// these instructions fault or are meaningless).
pub fn read() ?Snapshot {
    if (comptime !(builtin.cpu.arch == .x86_64 and builtin.os.tag == .uefi)) return null;
    var cr0: u64 = undefined;
    var cr3: u64 = undefined;
    var cr4: u64 = undefined;
    asm volatile ("mov %%cr0, %[v]"
        : [v] "=r" (cr0),
    );
    asm volatile ("mov %%cr3, %[v]"
        : [v] "=r" (cr3),
    );
    asm volatile ("mov %%cr4, %[v]"
        : [v] "=r" (cr4),
    );
    var lo: u32 = undefined;
    var hi: u32 = undefined;
    asm volatile ("rdmsr"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
        : [msr] "{ecx}" (@as(u32, 0xC0000080)),
    );
    const efer = (@as(u64, hi) << 32) | lo;
    var gdtr: TableReg = undefined;
    var idtr: TableReg = undefined;
    asm volatile ("sgdt (%[d])"
        :
        : [d] "r" (&gdtr),
        : .{ .memory = true });
    asm volatile ("sidt (%[d])"
        :
        : [d] "r" (&idtr),
        : .{ .memory = true });
    var tr: u16 = 0;
    asm volatile ("str %[t]"
        : [t] "=r" (tr),
    );

    const control = decodeControl(cr0, cr4, efer);
    const n_slots = @min((@as(usize, gdtr.limit) + 1) / 8, 64);
    const slots = @as([*]const u64, @ptrFromInt(gdtr.base))[0..n_slots];
    var stack_marker: u64 = 0;
    return .{
        .cr0 = cr0,
        .cr3 = cr3,
        .cr4 = cr4,
        .efer = efer,
        .gdt_base = gdtr.base,
        .gdt_limit = gdtr.limit,
        .idt_base = idtr.base,
        .idt_limit = idtr.limit,
        .tr = tr,
        .control = control,
        .gdt = summarizeGdt(slots),
        .code_page = walk(cr3, @intFromPtr(&read), control.paging_levels, {}, readPhysDirect),
        .stack_page = walk(cr3, @intFromPtr(&stack_marker), control.paging_levels, {}, readPhysDirect),
    };
}
