//! Hardware watchdog with backends, most portable first:
//!   1. AMD FCH watchdog (chipset, most AMD systems): registers and sequence follow the Linux
//!      sp5100_tco driver, "efch_mmio" path (FCH SMBus 1022:790B, revision >= 0x51).
//!   2. ITE IT8613 Super I/O watchdog (board-specific; see thermal.zig). On the alpha node it
//!      programs fine but its expiry did not reset the board (2026-10-03).
//! Armed at boot with MAX_SECONDS (uefi_boot.zig); the kernel main loop kicks it about once a second while armed;
//! planned reboots and kernel handovers disarm it first.

const std = @import("std");
const builtin = @import("builtin");
const pci = @import("pci.zig");
const thermal = @import("thermal.zig");
const kz_drivers = @import("kz_drivers.zig");

pub const Backend = enum {
    none,
    amd_fch,
    ite_it8613,

    pub fn name(self: Backend) []const u8 {
        return switch (self) {
            .none => "none",
            .amd_fch => "amd_fch",
            .ite_it8613 => "ite_it8613_wdt",
        };
    }
};

pub const MIN_SECONDS: u16 = 10;
pub const MAX_SECONDS: u16 = 600;
pub const KICK_INTERVAL_MS: u64 = 1000;

// --- AMD FCH (sp5100_tco efch_mmio) ---
pub const FCH_SMBUS_VENDOR: u16 = 0x1022;
pub const FCH_SMBUS_DEVICE: u16 = 0x790B; // PCI_DEVICE_ID_AMD_KERNCZ_SMBUS at 00:14.0
pub const AMD_ZEN_SMBUS_PCI_REV: u8 = 0x51;
pub const EFCH_PM_ACPI_MMIO_PM_ADDR: usize = 0xFED80000 + 0x300;
pub const EFCH_PM_DECODEEN: usize = 0x00;
pub const EFCH_PM_DECODEEN_WDT_TMREN: u8 = 0x80;
pub const EFCH_PM_DECODEEN3: usize = 0x03;
pub const EFCH_PM_DECODEEN_SECOND_RES: u8 = 0x03; // bits 1:0
pub const EFCH_PM_WATCHDOG_DISABLE: u8 = 0x0C; // bits 3:2
pub const EFCH_PM_ISACONTROL: usize = 0x04;
pub const EFCH_PM_ISACONTROL_MMIOEN: u8 = 0x02;
pub const EFCH_PM_WDT_ADDR: usize = 0xFEB00000;
pub const EFCH_PM_ACPI_MMIO_WDT_ADDR: usize = 0xFED80000 + 0xB00;
pub const WDT_START_STOP: u32 = 1 << 0;
pub const WDT_FIRED: u32 = 1 << 1;
/// Despite the Linux name SP5100_WDT_ACTION_RESET: SET = power off, CLEAR = reset
/// (driver parameter "action: 0 to reset, 1 to poweroff"). Kyaotik always clears it.
pub const WDT_ACTION_POWEROFF: u32 = 1 << 2;
pub const WDT_DISABLED: u32 = 1 << 3;
pub const WDT_TRIGGER: u32 = 1 << 7;

/// Control value for arming (pure; tested): keep other bits, clear power-off action, start.
pub fn fchArmControl(ctrl: u32) u32 {
    return (ctrl & ~WDT_ACTION_POWEROFF) | WDT_START_STOP;
}

/// Boot-probe control value (pure; tested): clear power-off action, stop timer, and write 1 to RW1C WDT_FIRED.
pub fn fchBootControl(ctrl: u32) u32 {
    return (ctrl & ~(WDT_ACTION_POWEROFF | WDT_START_STOP)) | WDT_FIRED;
}

pub const State = struct {
    probed: bool = false,
    backend: Backend = .none,
    detail: []const u8 = "not probed",
    fch_base: usize = 0,
    /// The chipset reported that the previous reset was caused by its watchdog
    fired_at_boot: bool = false,
    armed: bool = false,
    timeout_s: u16 = 0,
    kicks: u64 = 0,
    last_kick_ms: u64 = 0,
    test_expire: bool = false,
};

pub var global: State = .{};

const on_uefi = builtin.cpu.arch == .x86_64 and builtin.os.tag == .uefi;

fn mmio8(addr: usize) *volatile u8 {
    return @ptrFromInt(addr);
}
fn mmio32(addr: usize) *volatile u32 {
    return @ptrFromInt(addr);
}

fn fchProbe() bool {
    if (comptime !on_uefi) return false;
    const vid = pci.readConfigU16(0, 0x14, 0, 0x00);
    const did = pci.readConfigU16(0, 0x14, 0, 0x02);
    if (vid != FCH_SMBUS_VENDOR or did != FCH_SMBUS_DEVICE) {
        global.detail = "no AMD FCH SMBus at 00:14.0";
        return false;
    }
    const rev = pci.readConfigU8(0, 0x14, 0, 0x08);
    if (rev < AMD_ZEN_SMBUS_PCI_REV) {
        global.detail = "AMD FCH older than Zen (efch_mmio not applicable)";
        return false;
    }
    const pm = EFCH_PM_ACPI_MMIO_PM_ADDR;
    // Enable the watchdog timer decode if the firmware left it off
    if (mmio8(pm + EFCH_PM_DECODEEN).* & EFCH_PM_DECODEEN_WDT_TMREN == 0) {
        mmio8(pm + EFCH_PM_DECODEEN).* |= EFCH_PM_DECODEEN_WDT_TMREN;
    }
    if (mmio8(pm + EFCH_PM_DECODEEN).* & EFCH_PM_DECODEEN_WDT_TMREN == 0) {
        global.detail = "AMD FCH: failed to enable the watchdog timer decode";
        return false;
    }
    // Pick the watchdog register block: primary, else the ACPI MMIO alias if enabled
    var base: usize = EFCH_PM_WDT_ADDR;
    if (mmio32(base).* == 0xFFFF_FFFF) {
        if (mmio8(pm + EFCH_PM_ISACONTROL).* & EFCH_PM_ISACONTROL_MMIOEN != 0) {
            base = EFCH_PM_ACPI_MMIO_WDT_ADDR;
        }
        if (mmio32(base).* == 0xFFFF_FFFF) {
            global.detail = "AMD FCH: watchdog registers not decoded";
            return false;
        }
    }
    // Enable: clear the disable bits, select one-second resolution
    const d3 = mmio8(pm + EFCH_PM_DECODEEN3);
    d3.* = (d3.* & ~EFCH_PM_WATCHDOG_DISABLE) | EFCH_PM_DECODEEN_SECOND_RES;
    const ctrl = mmio32(base).*;
    if (ctrl & WDT_DISABLED != 0) {
        global.detail = "AMD FCH: watchdog disabled by firmware";
        return false;
    }
    global.fired_at_boot = ctrl & WDT_FIRED != 0;
    // Reset action, stopped (as sp5100_tco_timer_init)
    mmio32(base).* = fchBootControl(ctrl);
    global.fch_base = base;
    global.detail = if (base == EFCH_PM_WDT_ADDR) "AMD FCH watchdog at 0xFEB00000" else "AMD FCH watchdog at 0xFED80B00";
    return true;
}

pub fn probe() void {
    if (global.probed) return;
    global.probed = true;
    if (fchProbe()) {
        global.backend = .amd_fch;
        return;
    }
    if (comptime on_uefi) {
        if (!thermal.global_thermal.probed) _ = thermal.probeIt8613();
        if (thermal.global_thermal.it8613_found and thermal.global_thermal.chip_id == thermal.IT8613E_CHIP_ID) {
            global.backend = .ite_it8613;
            global.detail = "ITE IT8613 Super I/O watchdog (board wiring unverified; did not reset the alpha node)";
        }
    }
}

fn hwSet(seconds: u16) bool {
    switch (global.backend) {
        .none => return false,
        .ite_it8613 => return thermal.wdtArmRaw(seconds),
        .amd_fch => {
            if (comptime !on_uefi) return false;
            if (global.fch_base == EFCH_PM_WDT_ADDR) {
                if (seconds == 0) {
                    kz_drivers.AmdFchWdt.disarm();
                } else {
                    kz_drivers.AmdFchWdt.arm(seconds);
                }
                return true;
            }
            const c = mmio32(global.fch_base);
            if (seconds == 0) {
                c.* = c.* & ~WDT_START_STOP;
                return true;
            }
            mmio32(global.fch_base + 4).* = seconds; // count
            const v = fchArmControl(c.*);
            c.* = v;
            c.* = v | WDT_TRIGGER; // load the count and start
            return true;
        },
    }
}

fn hwKick() bool {
    switch (global.backend) {
        .none => return false,
        .ite_it8613 => return thermal.wdtArmRaw(global.timeout_s),
        .amd_fch => {
            if (comptime !on_uefi) return false;
            if (global.fch_base == EFCH_PM_WDT_ADDR) {
                kz_drivers.AmdFchWdt.kick();
                return true;
            }
            const c = mmio32(global.fch_base);
            c.* = c.* | WDT_TRIGGER;
            return true;
        },
    }
}

/// Remaining count read back from the hardware (meaning depends on the backend), or null
pub fn readCount() ?u32 {
    switch (global.backend) {
        .none => return null,
        .ite_it8613 => return if (thermal.wdtReadRemaining()) |v| v else null,
        .amd_fch => return if (comptime on_uefi) (if (global.fch_base == EFCH_PM_WDT_ADDR) kz_drivers.AmdFchWdt.read_remaining() else mmio32(global.fch_base + 4).*) else null,
    }
}

pub const Error = error{ NoWatchdogHardware, TimeoutOutOfRange };

pub fn arm(seconds: u16, now_ms: u64) Error!void {
    if (seconds < MIN_SECONDS or seconds > MAX_SECONDS) return error.TimeoutOutOfRange;
    probe();
    if (!hwSet(seconds)) return error.NoWatchdogHardware;
    global.armed = true;
    global.timeout_s = seconds;
    global.test_expire = false;
    global.last_kick_ms = now_ms;
}

pub fn disarm() void {
    if (!global.armed) return;
    _ = hwSet(0);
    global.armed = false;
    global.test_expire = false;
}

pub fn kick(now_ms: u64) void {
    if (!global.armed or global.test_expire) return;
    if (now_ms -% global.last_kick_ms < KICK_INTERVAL_MS) return;
    if (hwKick()) {
        global.kicks += 1;
        global.last_kick_ms = now_ms;
    }
}

/// Adaptive Zero-Allocation Watchdog Refresh Controller co-designed by Reese & Qwen Coder.
/// Dynamically scales refresh rate between 50ms (high load/contention)
/// and 150ms (idle/quiescent) to mitigate heartbeat flooding and DoS.
pub const AdaptiveWatchdogTimer = struct {
    // Aligned to 64-byte cacheline for Zen 4
    current_interval_ms: std.atomic.Value(u64) align(64) = std.atomic.Value(u64).init(100),
    last_kick_ms: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    total_kicks: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    _pad: [40]u8 = [_]u8{0} ** 40,

    pub const MIN_INTERVAL_MS: u64 = 50;
    pub const MAX_INTERVAL_MS: u64 = 150;
    pub const BASELINE_INTERVAL_MS: u64 = 100;

    pub fn init() AdaptiveWatchdogTimer {
        return .{};
    }

    /// Evaluates current workload (e.g. pending queue length, packet arrival rate)
    /// and dynamically calculates next refresh interval in integer ms using linear interpolation.
    pub fn adaptInterval(self: *AdaptiveWatchdogTimer, pending_workload: u32) u64 {
        var target_ms: u64 = BASELINE_INTERVAL_MS;
        if (pending_workload > 100) {
            target_ms = MIN_INTERVAL_MS;
        } else if (pending_workload == 0) {
            target_ms = MAX_INTERVAL_MS;
        } else {
            target_ms = MAX_INTERVAL_MS - ((pending_workload * (MAX_INTERVAL_MS - MIN_INTERVAL_MS)) / 100);
        }

        if (target_ms < MIN_INTERVAL_MS) target_ms = MIN_INTERVAL_MS;
        if (target_ms > MAX_INTERVAL_MS) target_ms = MAX_INTERVAL_MS;

        self.current_interval_ms.store(target_ms, .release);
        return target_ms;
    }

    pub fn kick(self: *AdaptiveWatchdogTimer, now_ms: u64) void {
        self.last_kick_ms.store(now_ms, .release);
        _ = self.total_kicks.fetchAdd(1, .monotonic);
    }

    pub fn shouldKick(self: *const AdaptiveWatchdogTimer, now_ms: u64) bool {
        const last = self.last_kick_ms.load(.acquire);
        const interval = self.current_interval_ms.load(.acquire);
        return (now_ms >= last + interval);
    }
};
