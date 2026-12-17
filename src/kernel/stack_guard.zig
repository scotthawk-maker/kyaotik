const std = @import("std");
const builtin = @import("builtin");
const serial_mod = @import("serial.zig");

/// Default 64-bit stack canary value if RDRAND is unavailable
pub const DEFAULT_CANARY: usize = 0x59A5_4B61_4F53_5541; // "YKaoSUA"

/// Exported GCC/Clang/Zig ABI stack canary guard variable
pub export var __stack_chk_guard: usize = DEFAULT_CANARY;

/// Initialize stack canary with hardware entropy from RDRAND
pub fn initStackCanary() void {
    if (comptime builtin.cpu.arch == .x86_64) {
        var rand_val: u64 = 0;
        var success: u8 = 0;
        asm volatile (
            \\ rdrand %[out]
            \\ setc %[ok]
            : [out] "=r" (rand_val),
              [ok] "=r" (success),
        );
        if (success != 0 and rand_val != 0) {
            __stack_chk_guard = @as(usize, rand_val);
        }
    }
}

/// Exported stack check failure handler invoked when stack canary is corrupted
pub export fn __stack_chk_fail() callconv(.c) noreturn {
    serial_mod.writeSerialString("\n[PANIC] Stack smashing detected! __stack_chk_guard corrupted! Resetting...\n");
    if (comptime builtin.cpu.arch == .x86_64) {
        asm volatile ("outb %[val], %[port]"
            :
            : [val] "{al}" (@as(u8, 0x02)),
              [port] "N{dx}" (@as(u16, 0xCF9)),
        );
        asm volatile ("outb %[val], %[port]"
            :
            : [val] "{al}" (@as(u8, 0x06)),
              [port] "N{dx}" (@as(u16, 0xCF9)),
        );
    }
    while (true) {
        if (comptime builtin.cpu.arch == .x86_64) {
            asm volatile ("cli; hlt");
        }
    }
}

// ----------------------------------------------------------------------------
// Unit Tests
// ----------------------------------------------------------------------------

test "StackGuard: Default Canary Initialization" {
    try std.testing.expect(__stack_chk_guard != 0);
}
