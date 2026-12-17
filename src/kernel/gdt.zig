const std = @import("std");
const builtin = @import("builtin");

/// Total number of descriptors in the Kyaotik Hierarchical Multi-Ring GDT
pub const GDT_ENTRIES: usize = 10;

/// Standard x86_64 Segment Selectors with Requested Privilege Levels (RPL)
pub const SELECTOR_RING0_CODE: u16 = 0x08;
pub const SELECTOR_RING0_DATA: u16 = 0x10;
pub const SELECTOR_RING1_CODE: u16 = 0x18 | 1; // RPL = 1
pub const SELECTOR_RING1_DATA: u16 = 0x20 | 1; // RPL = 1
pub const SELECTOR_RING2_CODE: u16 = 0x28 | 2; // RPL = 2
pub const SELECTOR_RING2_DATA: u16 = 0x30 | 2; // RPL = 2
pub const SELECTOR_RING3_CODE: u16 = 0x38 | 3; // RPL = 3
pub const SELECTOR_RING3_DATA: u16 = 0x40 | 3; // RPL = 3
pub const SELECTOR_RING2_COMPAT_CODE: u16 = 0x48 | 2; // RPL = 2 (32-bit Compat Mode)

/// Hardware GDT Pseudo-Descriptor for the LGDT instruction
pub const GdtDescriptor = packed struct {
    limit: u16,
    base: u64,
};

/// 10-Entry Hardware Global Descriptor Table providing 4-Ring privilege separation
pub const GdtTable = extern struct {
    entries: [GDT_ENTRIES]u64 align(16) = [_]u64{
        0x0000000000000000, // 0x00: Null Descriptor
        0x00209A0000000000, // 0x08: Ring 0 Code (64-bit Long Mode, DPL 0, Read/Execute)
        0x0000920000000000, // 0x10: Ring 0 Data (64-bit Long Mode, DPL 0, Read/Write)
        0x0020BA0000000000, // 0x18: Ring 1 Code (64-bit Sentinel, DPL 1, Read/Execute)
        0x0000B20000000000, // 0x20: Ring 1 Data (64-bit Sentinel, DPL 1, Read/Write)
        0x0020DA0000000000, // 0x28: Ring 2 Code (64-bit Guest VM, DPL 2, Read/Execute)
        0x0000D20000000000, // 0x30: Ring 2 Data (64-bit Guest VM, DPL 2, Read/Write)
        0x0020FA0000000000, // 0x38: Ring 3 Code (64-bit Userspace, DPL 3, Read/Execute)
        0x0000F20000000000, // 0x40: Ring 3 Data (64-bit Userspace, DPL 3, Read/Write)
        0x0040DA000000FFFF, // 0x48: Ring 2 Compat (32-bit Protected Mode, DPL 2, Limit 64KB)
    },

    pub fn init() GdtTable {
        return GdtTable{};
    }

    /// Load the GDT into CPU silicon using native LGDT instruction
    pub fn load(self: *const GdtTable) void {
        if (comptime builtin.cpu.arch == .x86_64) {
            const desc = GdtDescriptor{
                .limit = @as(u16, @intCast(@sizeOf(GdtTable) - 1)),
                .base = @intFromPtr(self),
            };
            asm volatile (
                \\ lgdt (%[desc])
                :
                : [desc] "r" (&desc),
            );
        }
    }
};

/// Base address of the descriptor table the CPU is actually using (SGDT), or null where it cannot
/// be read safely: only probed on the bare-metal UEFI target. Hosted builds (tests) may run at CPL 3
/// under UMIP, where SGDT faults.
pub fn activeGdtBase() ?u64 {
    if (comptime builtin.cpu.arch == .x86_64 and builtin.os.tag == .uefi) {
        var desc: GdtDescriptor = undefined;
        asm volatile ("sgdt (%[d])"
            :
            : [d] "r" (&desc),
            : .{ .memory = true });
        return desc.base;
    }
    return null;
}

/// True / false when probed, null when unknown. Kyaotik runs as a UEFI application and never calls
/// GdtTable.load() on that path, so on silicon this reports false: the firmware's GDT is active and
/// Kyaotik's 4-ring table is only defined (Epoch 76e honesty fix).
pub fn isKaosGdtLoaded(table: *const GdtTable) ?bool {
    const base = activeGdtBase() orelse return null;
    return base == @intFromPtr(table);
}

/// Query Current Privilege Level (CPL) directly from CS segment register
pub fn getCpl() u2 {
    if (comptime builtin.cpu.arch == .x86_64) {
        var cs: u16 = 0;
        asm volatile ("movw %%cs, %[cs]"
            : [cs] "=r" (cs),
        );
        return @as(u2, @truncate(cs & 3));
    }
    return 0; // Baseline Ring 0 in host simulation
}

/// Query active Code Segment (CS) register
pub fn getCs() u16 {
    if (comptime builtin.cpu.arch == .x86_64) {
        var cs: u16 = 0;
        asm volatile ("movw %%cs, %[cs]"
            : [cs] "=r" (cs),
        );
        return cs;
    }
    return SELECTOR_RING0_CODE;
}

/// Query active Data Segment (DS) register
pub fn getDs() u16 {
    if (comptime builtin.cpu.arch == .x86_64) {
        var ds: u16 = 0;
        asm volatile ("movw %%ds, %[ds]"
            : [ds] "=r" (ds),
        );
        return ds;
    }
    return SELECTOR_RING0_DATA;
}

/// Query active Stack Segment (SS) register
pub fn getSs() u16 {
    if (comptime builtin.cpu.arch == .x86_64) {
        var ss: u16 = 0;
        asm volatile ("movw %%ss, %[ss]"
            : [ss] "=r" (ss),
        );
        return ss;
    }
    return SELECTOR_RING0_DATA;
}

/// Role description for each hardware privilege ring
pub fn getRingRole(ring: u2) []const u8 {
    return switch (ring) {
        0 => "Bare-Metal Core & Kernel Memory",
        1 => "System Sentinel & Policy Guard",
        2 => "Guest Wasm Runtime & AI Agent Sandbox",
        3 => "Untrusted Userspace Payloads",
    };
}

/// Demotes execution to Ring 3 (CPL3) via 64-bit retfq with an isolated user stack
/// Modeled on Microsoft Project Mu MM Supervisor (InvokeDemotedRoutine / AsmCallGateTransfer.nasm)
pub fn invokeDemotedSubagent(
    entry_fn: *const fn () void,
    user_stack_top: usize,
) void {
    if (comptime builtin.cpu.arch == .x86_64) {
        asm volatile (
            \\ pushq %[ss]
            \\ pushq %[rsp_val]
            \\ pushfq
            \\ pushq %[cs]
            \\ pushq %[rip_val]
            \\ retfq
            :
            : [ss] "r" (@as(u64, SELECTOR_RING3_DATA)),
              [rsp_val] "r" (@as(u64, user_stack_top)),
              [cs] "r" (@as(u64, SELECTOR_RING3_CODE)),
              [rip_val] "r" (@intFromPtr(entry_fn)),
        );
    } else {
        entry_fn();
    }
}
