const std = @import("std");
const builtin = @import("builtin");

/// Intel 8254 Programmable Interval Timer (PIT) Specifications
pub const PIT_BASE_FREQUENCY_HZ: u32 = 1193182; // 1.193182 MHz
pub const PIT_CHANNEL0_DATA: u16 = 0x40;
pub const PIT_CHANNEL1_DATA: u16 = 0x41;
pub const PIT_CHANNEL2_DATA: u16 = 0x42;
pub const PIT_COMMAND_REG: u16 = 0x43;

/// PIT Operating Modes
pub const PitMode = enum(u8) {
    InterruptOnTerminalCount = 0x00,
    HardwareRetriggerableOneShot = 0x02,
    RateGenerator = 0x04, // Mode 2: Periodic pulse rate generator
    SquareWaveGenerator = 0x06, // Mode 3: Periodic square wave
    SoftwareTriggeredStrobe = 0x08,
    HardwareTriggeredStrobe = 0x0A,
};

/// Freestanding Port I/O Helpers (Executed strictly on bare-metal freestanding target)
fn outb(port: u16, val: u8) void {
    if (builtin.os.tag == .freestanding and builtin.cpu.arch == .x86_64) {
        asm volatile ("outb %[val], %[port]"
            :
            : [val] "{al}" (val),
              [port] "{dx}" (port),
        );
    }
}

fn inb(port: u16) u8 {
    if (builtin.os.tag == .freestanding and builtin.cpu.arch == .x86_64) {
        return asm volatile ("inb %[port], %[ret]"
            : [ret] "={al}" (-> u8),
            : [port] "{dx}" (port),
        );
    }
    return 0;
}

pub const PitTimer = struct {
    frequency_hz: u32,
    divisor: u16,
    ticks: u64 = 0,
    uptime_ms: u64 = 0,
    ms_per_tick: u64 = 1,

    /// Calculate the hardware divisor for a given target frequency (Hz)
    pub fn calculateDivisor(target_hz: u32) u16 {
        if (target_hz == 0) return 0;
        if (target_hz >= PIT_BASE_FREQUENCY_HZ) return 1;
        const div = PIT_BASE_FREQUENCY_HZ / target_hz;
        if (div > 65535) return 0; // 0 represents 65536 in 16-bit register (~18.2 Hz)
        return @as(u16, @intCast(div));
    }

    /// Initialize the PIT Channel 0 hardware rate generator
    pub fn init(frequency_hz: u32) PitTimer {
        const safe_hz = if (frequency_hz == 0) 1000 else frequency_hz;
        const div = calculateDivisor(safe_hz);
        const ms_tick: u64 = if (safe_hz >= 1000) 1 else (1000 / safe_hz);

        // Command Byte: Channel 0 (00), Access lobyte/hibyte (11), Mode 2 Rate Generator (010), Binary (0) -> 0x34
        const cmd: u8 = 0x34;
        outb(PIT_COMMAND_REG, cmd);

        const lobyte: u8 = @as(u8, @truncate(div));
        const hibyte: u8 = @as(u8, @truncate(div >> 8));
        outb(PIT_CHANNEL0_DATA, lobyte);
        outb(PIT_CHANNEL0_DATA, hibyte);

        return .{
            .frequency_hz = safe_hz,
            .divisor = div,
            .ticks = 0,
            .uptime_ms = 0,
            .ms_per_tick = ms_tick,
        };
    }

    /// Advance timer tick accumulator (called on IRQ 0 or discrete simulation step)
    pub fn tick(self: *PitTimer) void {
        self.ticks += 1;
        self.uptime_ms += self.ms_per_tick;
    }

    pub fn getUptimeMs(self: *const PitTimer) u64 {
        return self.uptime_ms;
    }

    pub fn getTicks(self: *const PitTimer) u64 {
        return self.ticks;
    }
};

/// Operating Gear for Adaptive APIC Hardware Timer
pub const ApicTimerGear = enum(u8) {
    idle = 0, // 100 Hz / 10ms deadline — maximum thermal cooling & power saving
    normal = 1, // 1,000 Hz / 1ms deadline — balanced kernel timekeeping
    burst = 2, // 10,000 Hz / 100μs deadline — ultra-low latency line-rate packet & token processing
};

/// Adaptive APIC One-Shot Hardware Timer
/// Co-designed with Reese (Ring-0 resident on Minisforum BD795M) & Qwen 2.5 Coder
/// to dynamically throttle interrupt rates during idle periods and prevent core thermal churn.
pub const AdaptiveApicTimer = struct {
    bus_frequency_hz: u64 = 100_000_000, // 100 MHz typical APIC base timer clock
    current_gear: ApicTimerGear = .normal,
    target_hz: u32 = 1000,
    initial_count: u32 = 100_000,
    ticks_accumulated: u64 = 0,
    monotonic_ns_accumulated: u64 = 0,
    idle_streak: u32 = 0,

    pub fn init(bus_hz: u64) AdaptiveApicTimer {
        const safe_bus = if (bus_hz == 0) 100_000_000 else bus_hz;
        const timer = AdaptiveApicTimer{
            .bus_frequency_hz = safe_bus,
            .current_gear = .normal,
            .target_hz = 1000,
            .initial_count = @as(u32, @intCast(@min(safe_bus / 1000, 0xFFFFFFFF))),
            .ticks_accumulated = 0,
            .monotonic_ns_accumulated = 0,
            .idle_streak = 0,
        };
        return timer;
    }

    /// Sets the timer operating gear and recalculates the APIC initial count register value
    pub fn setGear(self: *AdaptiveApicTimer, gear: ApicTimerGear) void {
        self.current_gear = gear;
        self.target_hz = switch (gear) {
            .idle => 100,
            .normal => 1000,
            .burst => 10000,
        };
        const count = self.bus_frequency_hz / self.target_hz;
        self.initial_count = @as(u32, @intCast(@min(count, 0xFFFFFFFF)));
    }

    /// Called by kernel scheduler when work is queued (packets, RPC, AI generation)
    pub fn boostBurst(self: *AdaptiveApicTimer) void {
        self.idle_streak = 0;
        if (self.current_gear != .burst) {
            self.setGear(.burst);
        }
    }

    /// Called by kernel scheduler during idle halts (cpuIdleSleep / hlt)
    pub fn noteIdle(self: *AdaptiveApicTimer) void {
        self.idle_streak +%= 1;
        // After 10 consecutive idle periods, step down to idle gear to cool silicon
        if (self.idle_streak >= 10 and self.current_gear != .idle) {
            self.setGear(.idle);
        } else if (self.idle_streak >= 2 and self.current_gear == .burst) {
            self.setGear(.normal);
        }
    }

    /// Advances tick counter and monotonic nanoseconds bit-for-bit
    pub fn onInterrupt(self: *AdaptiveApicTimer) void {
        self.ticks_accumulated += 1;
        const ns_per_tick = (@as(u128, 1_000_000_000) / self.target_hz);
        self.monotonic_ns_accumulated += @as(u64, @intCast(ns_per_tick));
    }
};

test "AdaptiveApicTimer gears and thermal throttle transitions" {
    var timer = AdaptiveApicTimer.init(100_000_000);
    try std.testing.expectEqual(ApicTimerGear.normal, timer.current_gear);
    try std.testing.expectEqual(@as(u32, 100_000), timer.initial_count);

    // Boost on burst workload
    timer.boostBurst();
    try std.testing.expectEqual(ApicTimerGear.burst, timer.current_gear);
    try std.testing.expectEqual(@as(u32, 10_000), timer.initial_count);

    // 2 idles drop to normal
    timer.noteIdle();
    timer.noteIdle();
    try std.testing.expectEqual(ApicTimerGear.normal, timer.current_gear);

    // 10 idles drop to idle gear for thermal relief
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        timer.noteIdle();
    }
    try std.testing.expectEqual(ApicTimerGear.idle, timer.current_gear);
    try std.testing.expectEqual(@as(u32, 1_000_000), timer.initial_count);

    // Interrupt monotonic accumulator
    timer.onInterrupt();
    try std.testing.expectEqual(@as(u64, 1), timer.ticks_accumulated);
    try std.testing.expectEqual(@as(u64, 10_000_000), timer.monotonic_ns_accumulated); // 10ms at 100Hz
}
