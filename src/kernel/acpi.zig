const std = @import("std");
const cpuid = @import("cpuid.zig");
const builtin = @import("builtin");

// ============================================================================
// KYAOTIK ACPI POWER MANAGEMENT & CPU IDLE SUBSYSTEM (C-STATES & S5 SHUTDOWN)
// Ring 0 Low-Power 'hlt' Sleep, PM1a Control, and Clean Programmatic Power-Off
// ============================================================================

pub const ACPI_PM1A_EVT_BLK_DEFAULT: u16 = 0x1800; // Intel PCH PM1a_STS (Status block)
pub const ACPI_PM1A_EN_DEFAULT: u16 = 0x1802; // Intel PCH PM1a_EN (Enable block)
pub const ACPI_PM1A_CNT_DEFAULT: u16 = 0x1804; // Standard Intel ICH/PCH PM1a control port
pub const ACPI_SMI_EN: u16 = 0x1830; // Intel PCH SMI_EN (SMI Control and Enable register)
pub const ACPI_SLP_TYP_S5: u16 = 0x1C00; // SLP_TYP for S5 soft-off (bits 10..12)
pub const ACPI_SLP_EN: u16 = 0x2000; // Bit 13: Sleep Enable
pub const ACPI_PWRBTN_STS: u16 = 0x0100; // Bit 8: Power Button Status latch
pub const ACPI_SMI_PWRBTN_EN: u32 = 0x00000020; // Bit 5: PWRBTN_SMI_EN in SMI_EN (0x1830)

pub const AcpiMetrics = struct {
    idle_sleeps_executed: u64 = 0,
    total_sleep_cycles: u64 = 0,
    power_off_attempts: u64 = 0,
    power_button_presses: u64 = 0,
    smm_trap_disabled: bool = false,
    is_shutting_down: bool = false,
};

pub var global_acpi_metrics: AcpiMetrics = .{};
pub var mock_power_button_pressed: bool = false;

fn outw(port: u16, val: u16) void {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        asm volatile ("outw %[val], %[port]"
            :
            : [val] "{ax}" (val),
              [port] "{dx}" (port),
        );
    }
}

fn inw(port: u16) u16 {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        return asm volatile ("inw %[port], %[ret]"
            : [ret] "={ax}" (-> u16),
            : [port] "{dx}" (port),
        );
    }
    return 0;
}

fn outl(port: u16, val: u32) void {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        asm volatile ("outl %[val], %[port]"
            :
            : [val] "{eax}" (val),
              [port] "{dx}" (port),
        );
    }
}

fn inl(port: u16) u32 {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        return asm volatile ("inl %[port], %[ret]"
            : [ret] "={eax}" (-> u32),
            : [port] "{dx}" (port),
        );
    }
    return 0;
}

/// Disables BIOS/SMM Power Button Trap on Intel PCH.
/// Prevents Dell firmware from intercepting the physical power button and shutting down / rebooting the machine!
pub fn disableSmmPowerButtonTrap() void {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        if (cpuid.isGenuineIntel()) {
            const current_smi = inl(ACPI_SMI_EN);
            // Clear Bit 5 (PWRBTN_SMI_EN)
            const new_smi = current_smi & ~ACPI_SMI_PWRBTN_EN;
            outl(ACPI_SMI_EN, new_smi);

            // Also clear any pending power button status in PM1a_STS (Write-1-to-Clear)
            outw(ACPI_PM1A_EVT_BLK_DEFAULT, ACPI_PWRBTN_STS);
        }
    }
    global_acpi_metrics.smm_trap_disabled = true;
}

/// Checks physical chassis ACPI Power Button status (Bit 8 on PM1a_STS, 0x1800).
/// If pressed by human, clears status via Write-1-to-Clear (W1C) and returns true.
pub fn checkAndClearPowerButtonPressed() bool {
    if (mock_power_button_pressed) {
        mock_power_button_pressed = false;
        global_acpi_metrics.power_button_presses += 1;
        return true;
    }

    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        if (cpuid.isGenuineIntel()) {
            const sts = inw(ACPI_PM1A_EVT_BLK_DEFAULT);
            if ((sts & ACPI_PWRBTN_STS) != 0) {
                // Write 1 to clear Bit 8 in PM1a_STS so it doesn't trigger again
                outw(ACPI_PM1A_EVT_BLK_DEFAULT, ACPI_PWRBTN_STS);
                global_acpi_metrics.power_button_presses += 1;
                return true;
            }
        }
    }
    return false;
}

/// Short idle backoff for the polling main loop: 32x 'pause' (no 'hlt'). Returns the cycles spent.
pub fn cpuIdleSleep() u64 {
    const t0 = cpuid.CpuFeatures.rdtsc();
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        inline for (0..32) |_| {
            asm volatile ("pause");
        }
    } else {
        std.atomic.spinLoopHint();
    }
    const cycles = cpuid.CpuFeatures.rdtsc() -% t0;
    global_acpi_metrics.idle_sleeps_executed += 1;
    global_acpi_metrics.total_sleep_cycles += cycles;
    return cycles;
}

/// Executes clean ACPI S5 hardware power-off (Shutdown)
pub fn triggerAcpiPowerOff() void {
    global_acpi_metrics.power_off_attempts += 1;
    global_acpi_metrics.is_shutting_down = true;

    // 1. QEMU / Bochs / Cloud ACPI Soft-Off port
    outw(0x604, 0x2000);
    outw(0xB004, 0x2000);

    // 2. Physical Intel PCH PM1a control register
    outw(ACPI_PM1A_CNT_DEFAULT, ACPI_SLP_TYP_S5 | ACPI_SLP_EN);

    // 3. Fallback: halt permanently if power didn't cut instantly
    while (true) {
        _ = cpuIdleSleep();
    }
}

// ============================================================================
// UNIT TESTS
// ============================================================================

test "acpi power button detection and clear" {
    try std.testing.expectEqual(false, checkAndClearPowerButtonPressed());

    // Trigger mock button press
    mock_power_button_pressed = true;
    try std.testing.expectEqual(true, checkAndClearPowerButtonPressed());
    try std.testing.expectEqual(false, checkAndClearPowerButtonPressed());
    try std.testing.expect(global_acpi_metrics.power_button_presses >= 1);
}
