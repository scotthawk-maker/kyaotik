const std = @import("std");
const builtin = @import("builtin");
const cpuid = @import("cpuid.zig");

// ============================================================================
// KYAOTIK PC SPEAKER & PIEZO CHASSIS BUZZER DRIVER
// 8254 PIT Channel 2 (0x42/0x43) & 8255 System Control Port B (0x61)
// Acoustic Physical Presence Feedback (Pairing Chimes, Alarms, Invariant Tones)
// ============================================================================

pub const PIT_CHANNEL2_DATA: u16 = 0x42;
pub const PIT_COMMAND_REG: u16 = 0x43;
pub const SPEAKER_PORT: u16 = 0x61;
pub const PIT_BASE_FREQUENCY_HZ: u32 = 1193182; // 1.193182 MHz base oscillator

// State tracking for telemetry & mock testing
pub const SpeakerMetrics = struct {
    beeps_played: u64 = 0,
    last_frequency_hz: u32 = 0,
    is_sounding: bool = false,
};

pub var global_speaker_metrics: SpeakerMetrics = .{};

fn outb(port: u16, val: u8) void {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        asm volatile ("outb %[val], %[port]"
            :
            : [val] "{al}" (val),
              [port] "{dx}" (port),
        );
    }
}

fn inb(port: u16) u8 {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        return asm volatile ("inb %[port], %[ret]"
            : [ret] "={al}" (-> u8),
            : [port] "{dx}" (port),
        );
    }
    return 0;
}

/// Calibrated delay using rdtsc spin loop
pub fn delayMs(ms: u32) void {
    // Intel Core i5-7500T @ ~2.7 GHz base clock ~= 2,700,000 cycles per ms
    const cycles_per_ms: u64 = 2700000;
    const target_cycles = @as(u64, ms) * cycles_per_ms;
    const start = cpuid.CpuFeatures.rdtsc();
    while ((cpuid.CpuFeatures.rdtsc() -% start) < target_cycles) {
        if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
            asm volatile ("pause");
        } else {
            std.atomic.spinLoopHint();
        }
    }
}

/// Calculate PIT channel 2 divisor for frequency in Hz
pub fn calculateDivisor(freq_hz: u32) u16 {
    if (freq_hz == 0) return 0;
    if (freq_hz >= PIT_BASE_FREQUENCY_HZ) return 1;
    const div = PIT_BASE_FREQUENCY_HZ / freq_hz;
    if (div > 65535) return 65535;
    return @as(u16, @intCast(div));
}

/// Starts emitting a continuous square wave tone at freq_hz
pub fn playTone(freq_hz: u32) void {
    if (freq_hz == 0) {
        mute();
        return;
    }
    const div = calculateDivisor(freq_hz);

    // Command 0xB6: Channel 2, LSB/MSB access, Mode 3 (Square Wave), 16-bit binary
    outb(PIT_COMMAND_REG, 0xB6);
    outb(PIT_CHANNEL2_DATA, @as(u8, @truncate(div & 0xFF)));
    outb(PIT_CHANNEL2_DATA, @as(u8, @truncate((div >> 8) & 0xFF)));

    // Enable speaker gate and data bits (bits 0 and 1 on port 0x61)
    const prev = inb(SPEAKER_PORT);
    outb(SPEAKER_PORT, prev | 0x03);

    global_speaker_metrics.beeps_played += 1;
    global_speaker_metrics.last_frequency_hz = freq_hz;
    global_speaker_metrics.is_sounding = true;
}

/// Silences the PC speaker
pub fn mute() void {
    const prev = inb(SPEAKER_PORT);
    outb(SPEAKER_PORT, prev & ~@as(u8, 0x03));
    global_speaker_metrics.is_sounding = false;
}

/// Plays a tone for duration_ms then mutes
pub fn beep(freq_hz: u32, duration_ms: u32) void {
    playTone(freq_hz);
    delayMs(duration_ms);
    mute();
}

/// 🔔 Acoustic Chime: "Ready to Pair"
/// Plays a single high-clarity A5 (880 Hz) chime for 150ms
pub fn beepReadyToPair() void {
    beep(880, 150);
}

/// 🎺 Acoustic Fanfare: "Chassis Touch Confirmed & Armed"
/// Plays 3 rapid ascending chimes: C6 (1046 Hz) -> E6 (1318 Hz) -> G6 (1568 Hz)
pub fn beepPairingConfirmed() void {
    beep(1046, 75);
    delayMs(45);
    beep(1318, 75);
    delayMs(45);
    beep(1568, 140);
}

/// 🚨 Acoustic Alarm: "Imposter Muzzled / Security Violation"
/// Plays alternating dual-frequency dissonant warble
pub fn beepSecurityAlarm() void {
    var i: u8 = 0;
    while (i < 3) : (i += 1) {
        beep(440, 60);
        beep(370, 60);
    }
}

// ============================================================================
// UNIT TESTS
// ============================================================================

test "speaker divisor calculation" {
    const div_440 = calculateDivisor(440);
    try std.testing.expect(div_440 > 2700 and div_440 < 2720);

    const div_880 = calculateDivisor(880);
    try std.testing.expect(div_880 > 1350 and div_880 < 1360);

    const div_0 = calculateDivisor(0);
    try std.testing.expectEqual(@as(u16, 0), div_0);
}

test "speaker chimes do not crash" {
    beepReadyToPair();
    try std.testing.expect(global_speaker_metrics.beeps_played >= 1);
    try std.testing.expectEqual(@as(u32, 880), global_speaker_metrics.last_frequency_hz);
    try std.testing.expectEqual(false, global_speaker_metrics.is_sounding);

    beepPairingConfirmed();
    try std.testing.expect(global_speaker_metrics.beeps_played >= 4);
    try std.testing.expectEqual(@as(u32, 1568), global_speaker_metrics.last_frequency_hz);
    try std.testing.expectEqual(false, global_speaker_metrics.is_sounding);
}
