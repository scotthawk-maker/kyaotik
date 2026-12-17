const std = @import("std");

pub const uefi_boot = @import("kernel/uefi_boot.zig");
const cpuid = @import("kernel/cpuid.zig");

// The UEFI entry symbol EfiMain is an asm stub that enables AVX state before any x86_64_v3 code
// runs on the BSP. Declaring EfiMain here makes std.start skip its own; efiMain mirrors its body.
pub const EfiMain = {};
fn efiMain(handle: std.os.uefi.Handle, system_table: *std.os.uefi.tables.SystemTable) callconv(.c) usize {
    std.os.uefi.handle = handle;
    std.os.uefi.system_table = system_table;
    main();
    return 0;
}
comptime {
    @export(&efiMain, .{ .name = "kaos_efi_main" });
    asm (cpuid.avxTrampoline("EfiMain", "kaos_efi_main"));
}

/// Freestanding std.log handler. The default logger writes to stderr through std.Io.Threaded,
/// which needs getrandom/IOV_MAX and does not exist on the UEFI target; referencing it fails to
/// compile (hit when the vendored wick WebAssembly engine calls std.log.warn). Diagnostics are
/// surfaced through Kyaotik's own channels (MCP responses, serial), so this discards std.log output.
pub const std_options: std.Options = .{
    .logFn = kaosLogFn,
};

fn kaosLogFn(
    comptime _: std.log.Level,
    comptime _: @TypeOf(.enum_literal),
    comptime _: []const u8,
    _: anytype,
) void {}

/// Private boot stack. UEFI only guarantees the image 128 KiB of stack, and
/// firmware that places a guard page under it (OVMF, AMI Aptio V) turns any
/// overflow into #PF -> #DF -> triple fault: an instant reset with no output.
/// The kernel's deepest path (main -> packet handling) needs several hundred
/// KiB, so it runs here instead; `.bss` costs no image bytes.
const BOOT_STACK_SIZE = 2 << 20;
var boot_stack: [BOOT_STACK_SIZE]u8 align(16) = undefined;

fn kernelMain() callconv(.c) void {
    uefi_boot.main();
}

pub fn main() void {
    // Win64 ABI: 16-byte aligned before the call, plus 32 bytes of shadow
    // space. rbx is callee-saved, so it carries the firmware stack across.
    asm volatile (
        \\ mov %%rsp, %%rbx
        \\ mov %[top], %%rsp
        \\ sub $32, %%rsp
        \\ call *%[entry]
        \\ mov %%rbx, %%rsp
        :
        : [top] "r" (@intFromPtr(&boot_stack) + BOOT_STACK_SIZE),
          [entry] "r" (&kernelMain),
        : .{ .rax = true, .rbx = true, .rcx = true, .rdx = true, .r8 = true, .r9 = true, .r10 = true, .r11 = true, .xmm0 = true, .xmm1 = true, .xmm2 = true, .xmm3 = true, .xmm4 = true, .xmm5 = true, .memory = true, .cc = true });
}
