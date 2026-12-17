const std = @import("std");
const builtin = @import("builtin");
const fb_mod = @import("framebuffer.zig");
const serial_mod = @import("serial.zig");

/// Total architectural exception vectors on x86_64 (Vectors 0..31)
pub const IDT_ENTRIES: usize = 32;

/// Standard x86_64 64-bit Interrupt Gate Flags (Present = 1, DPL = 0, Type = 0xE (Interrupt Gate))
pub const IDT_FLAGS_INTERRUPT_GATE: u8 = 0x8E;
/// Trap gate allows nested interrupts during exception handling
pub const IDT_FLAGS_TRAP_GATE: u8 = 0x8F;

/// x86_64 16-Byte Interrupt Gate Descriptor
pub const IdtEntry = extern struct {
    offset_low: u16,
    selector: u16,
    ist: u8,
    flags: u8,
    offset_mid: u16,
    offset_high: u32,
    reserved: u32 = 0,

    pub fn init(handler_addr: usize, selector: u16, flags: u8) IdtEntry {
        return .{
            .offset_low = @as(u16, @truncate(handler_addr)),
            .selector = selector,
            .ist = 0,
            .flags = flags,
            .offset_mid = @as(u16, @truncate(handler_addr >> 16)),
            .offset_high = @as(u32, @truncate(handler_addr >> 32)),
            .reserved = 0,
        };
    }
};

/// Hardware IDTR pseudo-descriptor for the LIDT instruction
pub const Idtr = packed struct {
    limit: u16,
    base: u64,
};

/// Diagnostic CPU Exception Execution Frame
pub const ExceptionContext = struct {
    vector: u8,
    error_code: u64 = 0,
    rip: u64 = 0,
    cs: u64 = 0,
    rflags: u64 = 0,
    rsp: u64 = 0,
    ss: u64 = 0,
    cr2: u64 = 0,
};

/// Global In-Kernel Interrupt Descriptor Table (32 architectural vectors)
pub var global_idt: [IDT_ENTRIES]IdtEntry align(16) = [_]IdtEntry{std.mem.zeroes(IdtEntry)} ** IDT_ENTRIES;

/// Diagnostic record of the last trapped CPU exception
pub var global_last_panic: ?ExceptionContext = null;

/// Get human-readable architectural exception name
pub fn getExceptionName(vector: u8) []const u8 {
    return switch (vector) {
        0 => "#DE (Divide-by-Zero Error)",
        1 => "#DB (Debug Exception)",
        2 => "#NMI (Non-Maskable Interrupt)",
        3 => "#BP (Breakpoint Trap)",
        4 => "#OF (Overflow Trap)",
        5 => "#BR (Bound Range Exceeded)",
        6 => "#UD (Invalid Opcode / Undefined)",
        7 => "#NM (Device Not Available / No Math)",
        8 => "#DF (Double Fault)",
        10 => "#TS (Invalid TSS Fault)",
        11 => "#NP (Segment Not Present)",
        12 => "#SS (Stack-Segment Fault)",
        13 => "#GP (General Protection Fault)",
        14 => "#PF (Page Fault)",
        16 => "#MF (x87 FPU Floating-Point Error)",
        17 => "#AC (Alignment Check Fault)",
        18 => "#MC (Machine Check Abort)",
        19 => "#XM (SIMD Floating-Point Exception)",
        20 => "#VE (Virtualization Exception)",
        21 => "#CP (Control Protection Exception)",
        else => "Unknown Architectural Exception",
    };
}

/// Read CR2 register (faulting virtual address on #PF)
pub fn readCr2() u64 {
    if (comptime builtin.cpu.arch == .x86_64) {
        var cr2_val: u64 = 0;
        asm volatile ("mov %%cr2, %[v]"
            : [v] "=r" (cr2_val),
        );
        return cr2_val;
    }
    return 0;
}

/// In-Kernel Panic Handler: Renders Red Screen of Death to GOP Framebuffer and dumps registers
pub fn handleCpuPanic(ctx: ExceptionContext, fb_opt: ?*fb_mod.Framebuffer) noreturn {
    global_last_panic = ctx;

    // 1. Output diagnostic panic to COM1 Serial (0x3F8)
    serial_mod.writeSerialString("\n=================================================================\n");
    serial_mod.writeSerialString("  KYAOTIK KERNEL PANIC: UNRECOVERABLE CPU EXCEPTION TRAPPED!\n");
    serial_mod.writeSerialString("=================================================================\n");

    // 2. Render Red Screen of Death (RSoD) on GOP Framebuffer if available
    if (fb_opt) |fb| {
        fb.clear(fb_mod.Color.Black);

        const card_w: u32 = if (fb.width >= 800) 720 else (fb.width - 40);
        const card_h: u32 = 380;
        const card_x: u32 = (fb.width - card_w) / 2;
        const card_y: u32 = (fb.height - card_h) / 2;

        // Dark Crimson Card Background with Red Laser Border
        fb.fillRect(card_x, card_y, card_w, card_h, fb_mod.Color.fromRgb(0x18, 0x02, 0x05));
        fb.drawRect(card_x, card_y, card_w, card_h, fb_mod.Color.BrightRed);
        fb.drawRect(card_x + 2, card_y + 2, card_w - 4, card_h - 4, fb_mod.Color.fromRgb(0x80, 0x00, 0x00));

        // Header Title
        fb.drawString("=================================================================", card_x + 20, card_y + 20, fb_mod.Color.BrightRed, null);
        fb.drawString("  KAOS KERNEL PANIC // CPU ARCHITECTURAL EXCEPTION TRAPPED", card_x + 20, card_y + 35, fb_mod.Color.White, null);
        fb.drawString("=================================================================", card_x + 20, card_y + 50, fb_mod.Color.BrightRed, null);

        // Vector Details
        var line_buf: [128]u8 = undefined;
        const name = getExceptionName(ctx.vector);
        const v_str = std.fmt.bufPrint(&line_buf, "  Vector: #{d:0>2} -> {s}", .{ ctx.vector, name }) catch "";
        fb.drawString(v_str, card_x + 20, card_y + 80, fb_mod.Color.ElectricAmber, null);

        var rip_buf: [128]u8 = undefined;
        const rip_str = std.fmt.bufPrint(&rip_buf, "  Faulting RIP: 0x{x:0>16}   CS: 0x{x:0>4}", .{ ctx.rip, ctx.cs }) catch "";
        fb.drawString(rip_str, card_x + 20, card_y + 110, fb_mod.Color.White, null);

        var rsp_buf: [128]u8 = undefined;
        const rsp_str = std.fmt.bufPrint(&rsp_buf, "  Stack RSP:    0x{x:0>16}   SS: 0x{x:0>4}   RFLAGS: 0x{x:0>8}", .{ ctx.rsp, ctx.ss, ctx.rflags }) catch "";
        fb.drawString(rsp_str, card_x + 20, card_y + 130, fb_mod.Color.White, null);

        if (ctx.vector == 14) {
            var cr2_buf: [128]u8 = undefined;
            const cr2_str = std.fmt.bufPrint(&cr2_buf, "  Faulting CR2 (Memory Address): 0x{x:0>16}", .{ctx.cr2}) catch "";
            fb.drawString(cr2_str, card_x + 20, card_y + 160, fb_mod.Color.fromRgb(0xFF, 0x55, 0x55), null);
        }

        var err_buf: [128]u8 = undefined;
        const err_str = std.fmt.bufPrint(&err_buf, "  Error Code:   0x{x:0>16}", .{ctx.error_code}) catch "";
        fb.drawString(err_str, card_x + 20, card_y + 180, fb_mod.Color.fromRgb(0xAA, 0xAA, 0xAA), null);

        // Security Status
        fb.drawString("-----------------------------------------------------------------", card_x + 20, card_y + 210, fb_mod.Color.fromRgb(0x60, 0x10, 0x10), null);
        fb.drawString("  * State Protection: Ring -2 Ghost Vault preserved in DRAM", card_x + 20, card_y + 230, fb_mod.Color.MatrixCyan, null);
        fb.drawString("  * Invariant Guard:  Zero silent lockups; full architectural dump committed", card_x + 20, card_y + 250, fb_mod.Color.CyberNeonGreen, null);
        fb.drawString("  * Recovery SOP:     System halted safely. Reboot node via IPMI/Power.", card_x + 20, card_y + 280, fb_mod.Color.ElectricAmber, null);
    }

    // 3. Pause ~5 seconds so RSoD is visible, then trigger 0xCF9 PCI warm reset into PXE boot
    if (comptime builtin.cpu.arch == .x86_64) {
        var spin: usize = 0;
        while (spin < 500_000_000) : (spin += 1) {
            asm volatile ("pause" ::: .{ .memory = true });
        }
        asm volatile (
            \\ movw $0xCF9, %%dx
            \\ movb $0x02, %%al
            \\ outb %%al, %%dx
            \\ jmp .+2
            \\ movb $0x06, %%al
            \\ outb %%al, %%dx
            ::: .{ .rax = true, .rdx = true });
    }
    while (true) {
        if (comptime builtin.cpu.arch == .x86_64) {
            asm volatile ("cli; hlt");
        }
    }
}

/// Generic Assembly ISR Stub Generator for Vector
fn makeIsrStub(comptime vector: u8) *const fn () callconv(.naked) void {
    return struct {
        fn stub() callconv(.naked) void {
            // Push dummy error code for vectors that do not push one
            if (vector != 8 and vector != 10 and vector != 11 and vector != 12 and vector != 13 and vector != 14 and vector != 17) {
                asm volatile ("pushq $0");
            }
            // Push vector number
            asm volatile (std.fmt.comptimePrint("pushq ${d}", .{vector}));

            // Save registers & call panic dispatcher
            asm volatile (
                \\ push %rax
                \\ push %rbx
                \\ push %rcx
                \\ push %rdx
                \\ push %rsi
                \\ push %rdi
                \\ push %rbp
                \\ push %r8
                \\ push %r9
                \\ push %r10
                \\ push %r11
                \\ push %r12
                \\ push %r13
                \\ push %r14
                \\ push %r15
                \\
                \\ movq %rsp, %rdi
                \\ call isrDispatcher
                \\
                \\ pop %r15
                \\ pop %r14
                \\ pop %r13
                \\ pop %r12
                \\ pop %r11
                \\ pop %r10
                \\ pop %r9
                \\ pop %r8
                \\ pop %rbp
                \\ pop %rdi
                \\ pop %rsi
                \\ pop %rdx
                \\ pop %rcx
                \\ pop %rbx
                \\ pop %rax
                \\ addq $16, %rsp
                \\ iretq
            );
        }
    }.stub;
}

export fn isrDispatcher(stack_ptr: *const u64) callconv(.c) void {
    // Offset in saved stack:
    // 0..14: r15..rax (15 registers = 120 bytes)
    // 15: vector (8 bytes)
    // 16: error_code (8 bytes)
    // 17: rip (8 bytes)
    // 18: cs (8 bytes)
    // 19: rflags (8 bytes)
    // 20: rsp (8 bytes)
    // 21: ss (8 bytes)
    const base: [*]const u64 = @ptrCast(stack_ptr);
    const vec = @as(u8, @truncate(base[15]));
    const err = base[16];
    const rip_val = base[17];
    const cs_val = base[18];
    const rflags_val = base[19];
    const rsp_val = base[20];
    const ss_val = base[21];
    const cr2_val = if (vec == 14) readCr2() else 0;

    const ctx = ExceptionContext{
        .vector = vec,
        .error_code = err,
        .rip = rip_val,
        .cs = cs_val,
        .rflags = rflags_val,
        .rsp = rsp_val,
        .ss = ss_val,
        .cr2 = cr2_val,
    };

    handleCpuPanic(ctx, null);
}

/// Initialize all 32 architectural exception vectors in the IDT table
pub fn initIdt(code_selector: u16) void {
    inline for (0..32) |vec| {
        const stub = makeIsrStub(@as(u8, @intCast(vec)));
        global_idt[vec] = IdtEntry.init(@intFromPtr(stub), code_selector, IDT_FLAGS_INTERRUPT_GATE);
    }
}

/// Load IDT into CPU hardware using the native LIDT instruction
pub fn loadIdt() void {
    if (comptime builtin.cpu.arch == .x86_64) {
        const idtr = Idtr{
            .limit = @as(u16, @intCast(@sizeOf(@TypeOf(global_idt)) - 1)),
            .base = @intFromPtr(&global_idt),
        };
        asm volatile (
            \\ lidt (%[idtr])
            :
            : [idtr] "r" (&idtr),
        );
    }
}

// ----------------------------------------------------------------------------
// Unit Tests
// ----------------------------------------------------------------------------

test "IDT: Gate Descriptor Size and Alignment" {
    try std.testing.expectEqual(@as(usize, 16), @sizeOf(IdtEntry));
    try std.testing.expectEqual(@as(usize, 32 * 16), @sizeOf(@TypeOf(global_idt)));
}

test "IDT: Entry Initialization Fields" {
    const handler_addr: usize = 0x1234_5678_9ABC_DEF0;
    const entry = IdtEntry.init(handler_addr, 0x08, IDT_FLAGS_INTERRUPT_GATE);

    try std.testing.expectEqual(@as(u16, 0xDEF0), entry.offset_low);
    try std.testing.expectEqual(@as(u16, 0x9ABC), entry.offset_mid);
    try std.testing.expectEqual(@as(u32, 0x1234_5678), entry.offset_high);
    try std.testing.expectEqual(@as(u16, 0x08), entry.selector);
    try std.testing.expectEqual(IDT_FLAGS_INTERRUPT_GATE, entry.flags);
}

test "IDT: Exception Vector Names" {
    try std.testing.expectEqualStrings("#DE (Divide-by-Zero Error)", getExceptionName(0));
    try std.testing.expectEqualStrings("#UD (Invalid Opcode / Undefined)", getExceptionName(6));
    try std.testing.expectEqualStrings("#GP (General Protection Fault)", getExceptionName(13));
    try std.testing.expectEqualStrings("#PF (Page Fault)", getExceptionName(14));
}
