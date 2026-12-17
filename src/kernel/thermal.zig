//! Kyaotik In-Kernel Thermal & Fan Curve Governor
//! Directly drives motherboard Super I/O (ITE IT8613E) and AMD Zen 4 CPU SMN sensors in Ring 0.
//! Controls high-speed dual blower fans for the passively cooled NVIDIA CMP 100-210
//! and chassis intake/exhaust fans on the Minisforum BD795M / F1FXM.

const std = @import("std");
const builtin = @import("builtin");
const serial = @import("serial.zig");
const pci = @import("pci.zig");

// --- Super I/O LPC Ports ---
pub const SIO_PRIMARY_ADDR: u16 = 0x2E;
pub const SIO_PRIMARY_DATA: u16 = 0x2F;
pub const SIO_SECONDARY_ADDR: u16 = 0x4E;
pub const SIO_SECONDARY_DATA: u16 = 0x4F;

// ITE IT8613E Chip Identifiers
pub const IT8613E_CHIP_ID: u16 = 0x8613;
pub const ITE_LDN_EC: u8 = 0x04; // Logical Device Number for Environment Controller

// ITE Environment Controller Register Offsets (relative to EC Base)
pub const EC_ADDR_OFFSET: u16 = 0x05;
pub const EC_DATA_OFFSET: u16 = 0x06;

// Internal EC Registers
pub const REG_FAN_TAC1_LSB: u8 = 0x0D;
pub const REG_FAN_TAC2_LSB: u8 = 0x0E;
pub const REG_FAN_TAC3_LSB: u8 = 0x0F;
pub const REG_FAN_TAC1_MSB: u8 = 0x18;
pub const REG_FAN_TAC2_MSB: u8 = 0x19;
pub const REG_FAN_TAC3_MSB: u8 = 0x1A;

pub const REG_FAN_TAC4_LSB: u8 = 0x80;
pub const REG_FAN_TAC4_MSB: u8 = 0x81;
pub const REG_FAN_TAC5_LSB: u8 = 0x82;
pub const REG_FAN_TAC5_MSB: u8 = 0x83;

pub const REG_TEMP1: u8 = 0x29; // CPU / Motherboard Temp
pub const REG_TEMP2: u8 = 0x2A; // System / VRM Temp
pub const REG_TEMP3: u8 = 0x2B; // GPU Intake Temp

pub const REG_FAN_MAIN_CTL: u8 = 0x13; // Fan 1-3 PWM/ON-OFF enable
pub const REG_FAN_EXT_CTL: u8 = 0x14; // Fan 4-5 PWM enable

pub const REG_PWM1_DUTY: u8 = 0x15;
pub const REG_PWM2_DUTY: u8 = 0x16; // Chassis Intake Fan
pub const REG_PWM3_DUTY: u8 = 0x17; // CMP 100-210 Blower Fan 1
pub const REG_PWM4_DUTY_ALT: u8 = 0x1E;
pub const REG_PWM4_DUTY: u8 = 0x7E; // Chassis Exhaust Fan
pub const REG_PWM5_DUTY_ALT: u8 = 0x1F;
pub const REG_PWM5_DUTY: u8 = 0x7F; // CMP 100-210 Blower Fan 2

// AMD Zen 4 SMN Offsets for k10temp
pub const AMD_SMN_ADDR_REG: u8 = 0x60;
pub const AMD_SMN_DATA_REG: u8 = 0x64;
/// SMU::THM::THM_TCON_CUR_TMP, the reported Tctl register on every Zen generation incl. Zen 4
/// (Linux k10temp ZEN_REPORTED_TEMP_CTRL_BASE). Bits [31:21] = temperature in 0.125 degC steps;
/// bit 19 (CUR_TEMP_RANGE_SEL) set means the reading is offset by +49 degC.
/// Epoch 76d: this previously read 0x59954 (= 0x59800 + 0x154, a per-CCD temperature register with
/// its value in bits [10:0]) and decoded bits [31:21] of it, which are constant -- the node reported
/// exactly 88 degC forever regardless of load.
pub const AMD_ZEN_TCTL_OFFSET: u32 = 0x00059800;
pub const AMD_ZEN_CUR_TEMP_RANGE_SEL: u32 = 1 << 19;

/// Decodes a THM_TCON_CUR_TMP value to whole degC (floor), or null if implausible.
pub fn decodeTctl(raw: u32) ?i16 {
    if (raw == 0 or raw == 0xFFFFFFFF) return null;
    var t8: i32 = @intCast((raw >> 21) & 0x7FF);
    if (raw & AMD_ZEN_CUR_TEMP_RANGE_SEL != 0) t8 -= 49 * 8;
    const c = @divFloor(t8, 8);
    if (c <= 0 or c >= 120) return null;
    return @intCast(c);
}

pub const GovernorProfile = enum {
    Auto,
    Quiet,
    Balanced,
    Performance,
    EmergencyMax,
};

pub const ThermalState = struct {
    probed: bool = false,
    it8613_found: bool = false,
    sio_addr_port: u16 = 0,
    sio_data_port: u16 = 0,
    chip_id: u16 = 0,
    ec_base: u16 = 0,

    cpu_temp_c: i16 = 0,
    gpu_temp_c: i16 = 0,
    sys_temp_c: i16 = 0,

    // Fan Speeds in RPM
    fan2_rpm: u32 = 0, // Chassis Intake
    fan3_rpm: u32 = 0, // CMP 100-210 Blower 1
    fan4_rpm: u32 = 0, // Chassis Exhaust
    fan5_rpm: u32 = 0, // CMP 100-210 Blower 2

    // Current PWM Duties (0..255)
    pwm2_duty: u8 = 130,
    pwm3_duty: u8 = 140,
    pwm4_duty: u8 = 130,
    pwm5_duty: u8 = 140,

    manual_override: bool = false,
    profile: GovernorProfile = .Auto,
    poll_count: u64 = 0,
    /// Extension fan leases (act.fan): channel held until this monotonic ms; 0 = governor owns it
    lease_until_ms: [6]u64 = [_]u64{0} ** 6,
};

// --- Fan safety rules: enforced in setFanPwm, the single path to the PWM registers ---
// Nothing (profile, manual override, extension) can go below the floor or stay off full speed
// when hot. Floors: the CMP 100-210 blowers (3, 5) are the card's only cooling.
pub const FAN_FLOOR = [6]u8{ 0, 0, 80, 68, 80, 68 };
/// GPU intake (IT8613 Temp3) and CPU Tctl limits above which every fan runs at 255
pub const HARD_GPU_C: i16 = 80;
pub const HARD_CPU_C: i16 = 95;
/// How long an extension's fan_set holds a fan without being refreshed
pub const LEASE_MS: u64 = 10_000;

pub fn isHot(cpu_c: i16, gpu_c: i16) bool {
    return cpu_c >= HARD_CPU_C or gpu_c >= HARD_GPU_C;
}

/// The duty actually applied for a request: floor-clamped, 255 when hot.
pub fn safeDuty(channel: u8, duty: u8, cpu_c: i16, gpu_c: i16) u8 {
    if (isHot(cpu_c, gpu_c)) return 255;
    const floor = if (channel < FAN_FLOOR.len) FAN_FLOOR[channel] else 0;
    return @max(duty, floor);
}

pub fn leaseActive(channel: u8, now_ms: u64) bool {
    return channel < 6 and now_ms < global_thermal.lease_until_ms[channel];
}

/// Extension control of one fan (channels 2-5): applies the safe duty and holds the fan for LEASE_MS.
/// Returns the duty applied.
pub fn leaseFan(channel: u8, duty: u8, now_ms: u64) u8 {
    global_thermal.lease_until_ms[channel] = now_ms + LEASE_MS;
    setFanPwm(channel, duty);
    return safeDuty(channel, duty, global_thermal.cpu_temp_c, global_thermal.gpu_temp_c);
}

/// Hands a fan back to the governor immediately.
pub fn releaseFan(channel: u8) void {
    if (channel < 6) global_thermal.lease_until_ms[channel] = 0;
}

/// Governor writes skip fans an extension currently holds.
fn governorSet(channel: u8, duty: u8) void {
    if (leaseActive(channel, @import("cpuid.zig").CpuFeatures.getMonotonicMs())) return;
    setFanPwm(channel, duty);
}

// Global singleton thermal state
pub var global_thermal: ThermalState = .{};

// --- Low-Level Port I/O with Host Test Isolation ---

fn outPort8(port: u16, val: u8) void {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        serial.outb(port, val);
    }
}

fn inPort8(port: u16) u8 {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        return serial.inb(port);
    }
    return 0;
}

// --- Super I/O Configuration Protocol ---

fn enterSioConfig(addr_port: u16) void {
    outPort8(addr_port, 0x87);
    outPort8(addr_port, 0x01);
    outPort8(addr_port, 0x55);
    if (addr_port == SIO_PRIMARY_ADDR) {
        outPort8(addr_port, 0x55);
    } else {
        outPort8(addr_port, 0xAA);
    }
}

fn exitSioConfig(addr_port: u16, data_port: u16) void {
    outPort8(addr_port, 0x02);
    outPort8(data_port, 0x02);
}

fn readSioReg(addr_port: u16, data_port: u16, reg: u8) u8 {
    outPort8(addr_port, reg);
    return inPort8(data_port);
}

fn writeSioReg(addr_port: u16, data_port: u16, reg: u8, val: u8) void {
    outPort8(addr_port, reg);
    outPort8(data_port, val);
}

// --- Hardware watchdog (ITE IT8613E WDT, logical device 7) ---
//
// Register layout and configuration follow the Linux it87_wdt driver, which supports the IT8613:
// LDN 0x07 (GPIO); 0x71 WDTCTRL, 0x72 WDTCFG, 0x73/0x74 timeout LSB/MSB. Writing a non-zero
// timeout starts (or restarts, i.e. kicks) the countdown; writing 0 stops it. Opt-in: Kyaotik never
// arms it at boot. Whether the WDT output is wired to reset on a given board is only known after
// a test_expire run on that board.

pub const SIO_LDN_GPIO: u8 = 0x07;
pub const WDT_REG_CTRL: u8 = 0x71;
pub const WDT_REG_CFG: u8 = 0x72;
pub const WDT_REG_VAL_LSB: u8 = 0x73;
pub const WDT_REG_VAL_MSB: u8 = 0x74;
pub const WDT_CFG_TOV1: u8 = 0x80; // timeout counted in seconds (not minutes)
pub const WDT_CFG_KRST: u8 = 0x40; // assert KRST# on timeout
pub const WDT_CFG_PWROK: u8 = 0x10; // pulse PWROK on timeout (set by Linux for all but IT8721)
pub const WDT_MIN_SECONDS: u16 = 10;
pub const WDT_MAX_SECONDS: u16 = 600;
/// Kicks are rate-limited; the timeout is at least 10 s, so 1 s leaves ample margin
pub const WDT_KICK_INTERVAL_MS: u64 = 1000;

/// WDTCFG value for a timeout (pure; tested): seconds unit plus the reset outputs when running.
pub fn wdtConfigByte(seconds: u16) u8 {
    return if (seconds == 0) WDT_CFG_TOV1 else WDT_CFG_TOV1 | WDT_CFG_KRST | WDT_CFG_PWROK;
}

var wdt_ctrl_initialized = false;

/// Programs the IT8613 WDT (0 stops it). Arming state and kicks live in watchdog.zig.
pub fn wdtArmRaw(seconds: u16) bool {
    const st = &global_thermal;
    if (!st.probed) _ = probeIt8613();
    if (!st.it8613_found or st.chip_id != IT8613E_CHIP_ID) return false;
    const a = st.sio_addr_port;
    const d = st.sio_data_port;
    enterSioConfig(a);
    writeSioReg(a, d, 0x07, SIO_LDN_GPIO);
    if (!wdt_ctrl_initialized) {
        writeSioReg(a, d, WDT_REG_CTRL, 0x00); // as the Linux driver does for the IT8613
        wdt_ctrl_initialized = true;
    }
    writeSioReg(a, d, WDT_REG_CFG, wdtConfigByte(seconds));
    writeSioReg(a, d, WDT_REG_VAL_LSB, @truncate(seconds));
    writeSioReg(a, d, WDT_REG_VAL_MSB, @truncate(seconds >> 8));
    exitSioConfig(a, d);
    return true;
}

/// Remaining countdown as read back from the chip, or null without an IT8613
pub fn wdtReadRemaining() ?u16 {
    const st = &global_thermal;
    if (!st.it8613_found or st.chip_id != IT8613E_CHIP_ID) return null;
    const a = st.sio_addr_port;
    const d = st.sio_data_port;
    enterSioConfig(a);
    writeSioReg(a, d, 0x07, SIO_LDN_GPIO);
    const lo = readSioReg(a, d, WDT_REG_VAL_LSB);
    const hi = readSioReg(a, d, WDT_REG_VAL_MSB);
    exitSioConfig(a, d);
    return (@as(u16, hi) << 8) | lo;
}

// --- Environment Controller Register Access ---

pub fn readEcReg(ec_base: u16, reg: u8) u8 {
    if (ec_base == 0) return 0;
    outPort8(ec_base + EC_ADDR_OFFSET, reg);
    return inPort8(ec_base + EC_DATA_OFFSET);
}

pub fn writeEcReg(ec_base: u16, reg: u8, val: u8) void {
    if (ec_base == 0) return;
    outPort8(ec_base + EC_ADDR_OFFSET, reg);
    outPort8(ec_base + EC_DATA_OFFSET, val);
}

// --- Super I/O Detection & Initialization ---

pub fn probeIt8613() bool {
    global_thermal.probed = true;
    const ports = [_][2]u16{
        .{ SIO_PRIMARY_ADDR, SIO_PRIMARY_DATA },
        .{ SIO_SECONDARY_ADDR, SIO_SECONDARY_DATA },
    };

    for (ports) |p| {
        const addr_port = p[0];
        const data_port = p[1];

        enterSioConfig(addr_port);
        const id_high = readSioReg(addr_port, data_port, 0x20);
        const id_low = readSioReg(addr_port, data_port, 0x21);
        const chip_id = (@as(u16, id_high) << 8) | id_low;

        if (chip_id == IT8613E_CHIP_ID or chip_id == 0x8728 or chip_id == 0x8628 or chip_id == 0x8686) {
            // Select Environment Controller (LDN 0x04)
            writeSioReg(addr_port, data_port, 0x07, ITE_LDN_EC);

            // Activate EC if inactive
            const act = readSioReg(addr_port, data_port, 0x30);
            if ((act & 1) == 0) {
                writeSioReg(addr_port, data_port, 0x30, 0x01);
            }

            // Read Base Address (Registers 0x60 / 0x61)
            const base_high = readSioReg(addr_port, data_port, 0x60);
            const base_low = readSioReg(addr_port, data_port, 0x61);
            const ec_base = (@as(u16, base_high) << 8) | base_low;

            exitSioConfig(addr_port, data_port);

            if (ec_base != 0 and ec_base != 0xFFFF) {
                global_thermal.it8613_found = true;
                global_thermal.sio_addr_port = addr_port;
                global_thermal.sio_data_port = data_port;
                global_thermal.chip_id = chip_id;
                global_thermal.ec_base = ec_base;

                // Ensure Software Manual PWM Mode enabled on all fan channels
                configureFanModes(ec_base);
                return true;
            }
        } else {
            exitSioConfig(addr_port, data_port);
        }
    }

    return false;
}

fn configureFanModes(ec_base: u16) void {
    if (ec_base == 0) return;

    // Enable tachometers and PWM mode in Main Control Register (0x13)
    const cur_main = readEcReg(ec_base, REG_FAN_MAIN_CTL);
    writeEcReg(ec_base, REG_FAN_MAIN_CTL, cur_main | 0x70); // enable tach 1-3

    // Enable Extended Control for Fan 4 & 5 (0x14)
    const cur_ext = readEcReg(ec_base, REG_FAN_EXT_CTL);
    writeEcReg(ec_base, REG_FAN_EXT_CTL, cur_ext | 0x0C); // enable tach 4 & 5
}

// --- Temperature & Fan Tachometer Reading ---

fn readFanTach(ec_base: u16, lsb_reg: u8, msb_reg: u8) u32 {
    if (ec_base == 0) return 0;
    const lsb = readEcReg(ec_base, lsb_reg);
    const msb = readEcReg(ec_base, msb_reg);
    const count: u32 = (@as(u32, msb) << 8) | lsb;

    // 0 or 0xFFFF indicates stopped or disconnected fan
    if (count == 0 or count >= 0xFFFE) return 0;

    // Standard ITE internal clock divisor: 1,350,000 / count = RPM
    return 1350000 / count;
}

pub const CpuTemp = struct {
    celsius: i16,
    source: []const u8,
    tj_max: ?u32 = null,
    throttling: ?bool = null,
};

/// CPU temperature on AMD and Intel: AMD Tctl via SMN (k10temp), Intel digital thermal sensor via
/// IA32_THERM_STATUS / TEMPERATURE_TARGET. Null when neither applies (the Super I/O fallback in
/// pollThermal then takes over). Test builds skip the Intel MSR path (rdmsr faults in user mode).
pub fn readCpuTemp() ?CpuTemp {
    const cpuid = @import("cpuid.zig");
    switch (cpuid.vendor()) {
        .amd => if (readCpuTempAmdSmn()) |c| return .{ .celsius = c, .source = "amd_smn_tctl" },
        .intel => {
            if (comptime builtin.is_test) return null;
            const st = cpuid.readMsrSafe(cpuid.MSR_IA32_THERM_STATUS) orelse return null;
            const tt = cpuid.readMsrSafe(cpuid.MSR_TEMPERATURE_TARGET) orelse return null;
            const d = cpuid.decodeIntelDts(st, tt) orelse return null;
            return .{ .celsius = d.celsius, .source = "intel_dts", .tj_max = d.tj_max, .throttling = d.throttling };
        },
        .other => {},
    }
    return null;
}

pub fn readCpuTempAmdSmn() ?i16 {
    // Probe Host Bridge (00:00.0)
    // Check if Vendor is AMD (0x1022)
    const vendor = pci.readConfigU16(0, 0, 0, 0x00);
    if (vendor != 0x1022) return null;

    pci.writeConfigU32(0, 0, 0, AMD_SMN_ADDR_REG, AMD_ZEN_TCTL_OFFSET);
    return decodeTctl(pci.readConfigU32(0, 0, 0, AMD_SMN_DATA_REG));
}

// --- Fan Duty Cycle Output ---

pub fn setFanPwm(channel: u8, requested: u8) void {
    const duty = safeDuty(channel, requested, global_thermal.cpu_temp_c, global_thermal.gpu_temp_c);
    const ec_base = global_thermal.ec_base;
    if (ec_base == 0) return;

    switch (channel) {
        2 => {
            writeEcReg(ec_base, REG_PWM2_DUTY, duty);
            global_thermal.pwm2_duty = duty;
        },
        3 => {
            writeEcReg(ec_base, REG_PWM3_DUTY, duty);
            global_thermal.pwm3_duty = duty;
        },
        4 => {
            writeEcReg(ec_base, REG_PWM4_DUTY, duty);
            writeEcReg(ec_base, REG_PWM4_DUTY_ALT, duty);
            global_thermal.pwm4_duty = duty;
        },
        5 => {
            writeEcReg(ec_base, REG_PWM5_DUTY, duty);
            writeEcReg(ec_base, REG_PWM5_DUTY_ALT, duty);
            global_thermal.pwm5_duty = duty;
        },
        else => {},
    }
}

// --- Fan Curve Governor ---

pub fn calculateGpuPwm(gpu_temp: i16) u8 {
    // Proven curve from nvidia-fan-control.py for passively cooled CMP 100-210:
    // < 42°C: PWM 68 (~26.5%, ~2,400 RPM whisper idle)
    // 42 - 50°C: 68..115 (~45%, ~5,800 RPM)
    // 50 - 60°C: 115..153 (~60%, ~6,800 RPM)
    // 60 - 70°C: 153..192 (~75%, ~7,600 RPM)
    // 70 - 80°C: 192..230 (~90%, ~8,100 RPM)
    // > 80°C: 255 (100% emergency blast)
    if (gpu_temp <= 0) return 140; // Safe default (~55%) when sensor is cold/unprobed

    if (gpu_temp < 42) {
        return 68;
    } else if (gpu_temp < 50) {
        const delta: i32 = gpu_temp - 42;
        return @as(u8, @intCast(68 + @divTrunc(delta * (115 - 68), 8)));
    } else if (gpu_temp < 60) {
        const delta: i32 = gpu_temp - 50;
        return @as(u8, @intCast(115 + @divTrunc(delta * (153 - 115), 10)));
    } else if (gpu_temp < 70) {
        const delta: i32 = gpu_temp - 60;
        return @as(u8, @intCast(153 + @divTrunc(delta * (192 - 153), 10)));
    } else if (gpu_temp < 80) {
        const delta: i32 = gpu_temp - 70;
        return @as(u8, @intCast(192 + @divTrunc(delta * (230 - 192), 10)));
    } else {
        return 255;
    }
}

pub fn calculateChassisPwm(cpu_temp: i16, gpu_temp: i16) u8 {
    var base_pwm: i32 = 130;

    if (cpu_temp > 0) {
        if (cpu_temp < 50) {
            base_pwm = 130;
        } else if (cpu_temp < 70) {
            const delta: i32 = cpu_temp - 50;
            base_pwm = 130 + @divTrunc(delta * (183 - 130), 20);
        } else {
            const delta: i32 = @min(20, @as(i32, cpu_temp) - 70);
            base_pwm = 183 + @divTrunc(delta * (255 - 183), 20);
        }
    }

    if (gpu_temp >= 55) {
        base_pwm = @max(base_pwm, 183);
    }
    if (gpu_temp >= 70) {
        base_pwm = @max(base_pwm, 220);
    }

    const clamped = @min(255, @max(80, base_pwm));
    return @as(u8, @intCast(clamped));
}

// --- Main Thermal Poll & Autonomous Step ---

pub fn pollThermal() void {
    if (!global_thermal.probed) {
        _ = probeIt8613();
    }

    // 1. CPU temperature from the CPU itself (AMD Tctl / Intel DTS), independent of Super I/O
    const smn_temp: ?i16 = if (readCpuTemp()) |t| t.celsius else null;
    if (smn_temp) |cpu_c| {
        global_thermal.cpu_temp_c = cpu_c;
    }

    // If no supported Super I/O Environment Controller was found, skip EC register polling and fan PWM
    if (!global_thermal.it8613_found) return;

    const ec = global_thermal.ec_base;

    if (smn_temp == null) {
        const raw_t1 = readEcReg(ec, REG_TEMP1);
        global_thermal.cpu_temp_c = @as(i8, @bitCast(raw_t1));
    }

    const raw_t2 = readEcReg(ec, REG_TEMP2);
    global_thermal.sys_temp_c = @as(i8, @bitCast(raw_t2));

    const raw_t3 = readEcReg(ec, REG_TEMP3);
    const ec_gpu_intake = @as(i8, @bitCast(raw_t3));
    // If dedicated NVML/MMIO GPU temp is not active, use IT8613 Temp 3 (GPU Intake)
    global_thermal.gpu_temp_c = ec_gpu_intake;

    // 2. Read Tachometers (RPM)
    global_thermal.fan2_rpm = readFanTach(ec, REG_FAN_TAC2_LSB, REG_FAN_TAC2_MSB);
    global_thermal.fan3_rpm = readFanTach(ec, REG_FAN_TAC3_LSB, REG_FAN_TAC3_MSB);
    global_thermal.fan4_rpm = readFanTach(ec, REG_FAN_TAC4_LSB, REG_FAN_TAC4_MSB);
    global_thermal.fan5_rpm = readFanTach(ec, REG_FAN_TAC5_LSB, REG_FAN_TAC5_MSB);

    global_thermal.poll_count += 1;

    // Hard limit: full speed on every fan, whoever holds it (setFanPwm applies 255 when hot)
    if (isHot(global_thermal.cpu_temp_c, global_thermal.gpu_temp_c)) {
        for ([_]u8{ 2, 3, 4, 5 }) |ch| setFanPwm(ch, 255);
        return;
    }

    // 3. Autonomous Governor Step (if not manual override)
    if (!global_thermal.manual_override) {
        switch (global_thermal.profile) {
            .Auto => {
                const target_gpu = calculateGpuPwm(global_thermal.gpu_temp_c);
                const target_chassis = calculateChassisPwm(global_thermal.cpu_temp_c, global_thermal.gpu_temp_c);

                // Ramp up immediately on temperature rise
                if (target_gpu >= global_thermal.pwm3_duty or global_thermal.poll_count % 3 == 0) {
                    governorSet(3, target_gpu);
                    governorSet(5, target_gpu);
                }

                if (target_chassis != global_thermal.pwm2_duty) {
                    governorSet(2, target_chassis);
                    governorSet(4, target_chassis);
                }
            },
            .Quiet => {
                governorSet(2, 100);
                governorSet(3, 85);
                governorSet(4, 100);
                governorSet(5, 85);
            },
            .Balanced => {
                governorSet(2, 140);
                governorSet(3, 140);
                governorSet(4, 140);
                governorSet(5, 140);
            },
            .Performance => {
                governorSet(2, 192);
                governorSet(3, 200);
                governorSet(4, 192);
                governorSet(5, 200);
            },
            .EmergencyMax => {
                governorSet(2, 255);
                governorSet(3, 255);
                governorSet(4, 255);
                governorSet(5, 255);
            },
        }
    }
}

test "calculateGpuPwm curve steps" {
    // Idle < 42°C
    try std.testing.expectEqual(@as(u8, 68), calculateGpuPwm(35));
    try std.testing.expectEqual(@as(u8, 68), calculateGpuPwm(41));

    // Mid range 45°C
    const pwm45 = calculateGpuPwm(45);
    try std.testing.expect(pwm45 >= 68 and pwm45 <= 115);

    // 55°C
    const pwm55 = calculateGpuPwm(55);
    try std.testing.expect(pwm55 >= 115 and pwm55 <= 153);

    // 75°C
    const pwm75 = calculateGpuPwm(75);
    try std.testing.expect(pwm75 >= 192 and pwm75 <= 230);

    // Extreme > 80°C
    try std.testing.expectEqual(@as(u8, 255), calculateGpuPwm(82));

    // Sensor unprobed / cold fallback
    try std.testing.expectEqual(@as(u8, 140), calculateGpuPwm(0));
    try std.testing.expectEqual(@as(u8, 140), calculateGpuPwm(-1));
}

test "calculateChassisPwm curve steps" {
    // Normal CPU temp, cool GPU
    const pwm_cool = calculateChassisPwm(45, 40);
    try std.testing.expectEqual(@as(u8, 130), pwm_cool);

    // Hot CPU
    const pwm_hot_cpu = calculateChassisPwm(75, 40);
    try std.testing.expect(pwm_hot_cpu >= 183);

    // Hot GPU raises chassis minimum to 183
    const pwm_hot_gpu = calculateChassisPwm(40, 56);
    try std.testing.expect(pwm_hot_gpu >= 183);

    // Very hot GPU raises chassis minimum to 220
    const pwm_very_hot_gpu = calculateChassisPwm(40, 72);
    try std.testing.expect(pwm_very_hot_gpu >= 220);
}

test "fan safety: floors, hot override, leases expire" {
    try std.testing.expectEqual(@as(u8, 68), safeDuty(3, 0, 40, 40)); // blower never below idle
    try std.testing.expectEqual(@as(u8, 80), safeDuty(2, 10, 40, 40));
    try std.testing.expectEqual(@as(u8, 200), safeDuty(5, 200, 40, 40));
    try std.testing.expectEqual(@as(u8, 255), safeDuty(3, 68, 40, HARD_GPU_C)); // hot GPU intake
    try std.testing.expectEqual(@as(u8, 255), safeDuty(2, 80, HARD_CPU_C, 40)); // hot CPU
    const saved = global_thermal;
    defer global_thermal = saved;
    global_thermal.cpu_temp_c = 40;
    global_thermal.gpu_temp_c = 40;
    try std.testing.expectEqual(@as(u8, 68), leaseFan(3, 5, 1_000));
    try std.testing.expect(leaseActive(3, 1_000 + LEASE_MS - 1));
    try std.testing.expect(!leaseActive(3, 1_000 + LEASE_MS)); // expires on its own
    _ = leaseFan(5, 255, 1_000);
    releaseFan(5);
    try std.testing.expect(!leaseActive(5, 1_001));
}
