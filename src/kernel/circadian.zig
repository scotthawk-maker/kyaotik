//! Circadian Pressure Engine (Epoch 76a)
//! Normative companion to docs/SPEC_EPOCH76_CIRCADIAN.md and tools/circadian_ref.py.
//! Integer-exact, zero-heap, deterministic continuous circadian state machine.

const std = @import("std");
const cpuid = @import("cpuid.zig");

pub const DreamState = enum(u8) {
    Waking_Active = 0,
    Drowsy_Idle = 1,
    REM_Consolidation = 2,
    Deep_C_State = 3,

    pub fn asString(self: DreamState) []const u8 {
        return switch (self) {
            .Waking_Active => "WAKING_ACTIVE",
            .Drowsy_Idle => "DROWSY_IDLE",
            .REM_Consolidation => "REM_CONSOLIDATION",
            .Deep_C_State => "DEEP_C_STATE",
        };
    }
};

// ---- Parameters (spec §2.2) ------------------------------------------------------------------
pub const Q: u16 = 256; // Pressure full scale (Q8)
pub const F: u5 = 16; // Fixed-point shift for temperatures (Q16 degC)
pub const CAL_TICKS: usize = 8; // Boot baseline = lower median of first 8 valid temperature ticks
pub const SPAN_T: i32 = 16; // degC above baseline at which thermal pressure saturates
pub const T_CRIT: i16 = 95; // Absolute override (degC, raw reading): >= T_CRIT forces WAKING
pub const T_CRIT_RELEASE: i16 = 92; // Override released below this
pub const T0_MIN: i16 = 20; // Baseline clamp min
pub const T0_MAX_MARGIN: i16 = 3; // Baseline clamp max = T_CRIT - T0_MAX_MARGIN (92 degC)
pub const TS_SHIFT: u5 = 2; // Smoothed temperature T_s += (T - T_s) >> 2 per tick (tau ~ 4 s)
pub const QUIET_TICKS: u32 = 60; // Baseline may drift UP only after 60 s with zero activity AND zero work
pub const T0_UP_SHIFT: u5 = 10; // Upward drift T0 += (T_s - T0) >> 10 per quiet tick, tau ~ 17 min
pub const T0_DOWN_SHIFT: u5 = 3; // Downward tracking T0 += (T_s - T0) >> 3 when T_s < T0 (tau ~ 8 s)
pub const R_WAKE: u32 = 20; // Activity packets/s for full activity pressure
pub const W_WAKE: u32 = 50; // Kernel work units/s for full work pressure
pub const EWMA_SHIFT: u5 = 2; // Rate EWMA alpha = 1/4 per tick

// Half-degree Schmitt-trigger thresholds (2 degC hysteresis)
pub const UP_REM: u16 = 56; // REM -> DROWSY at p >= 56 (+3.5 degC)
pub const UP_DROWSY: u16 = 152; // DROWSY -> WAKING at p >= 152 (+9.5 degC)
pub const DOWN_DROWSY: u16 = 24; // DROWSY -> REM at p < 24 (+1.5 degC)
pub const DOWN_WAKING: u16 = 120; // WAKING -> DROWSY at p < 120 (+7.5 degC)

/// EWMA step that rounds TOWARD the target (ceil going up, floor going down), so it converges
/// exactly without asymptotic stall.
pub fn approach(x: i32, target: i32, comptime shift: u5) i32 {
    const d: i32 = target - x;
    if (d > 0) {
        return x + ((d + ((1 << shift) - 1)) >> shift);
    } else {
        return x + (d >> shift);
    }
}

pub const Sample = struct {
    temp_c: ?i16 = null,
    act_pkts: u64 = 0,
    work_ms: u64 = 0,
    dt_ms: u32 = 1000,
};

pub const CircadianEngine = struct {
    state: DreamState = .Waking_Active,
    cal: [CAL_TICKS]i16 = [_]i16{0} ** CAL_TICKS,
    cal_n: u8 = 0,
    calibrated: bool = false,
    t0: ?i32 = null, // Baseline, degC in Q16
    ts: ?i32 = null, // Smoothed temperature, degC in Q16
    r_act_q8: u32 = 0, // EWMA activity rate, packets/s in Q8
    r_work_q8: u32 = 0, // EWMA work rate, units/s in Q8
    quiet: u32 = 0,
    crit: bool = false,
    p: u16 = Q,
    p_t: u16 = Q,
    p_a: u16 = 0,
    p_w: u16 = 0,

    pub fn init() CircadianEngine {
        return .{};
    }

    pub fn getT0C(self: *const CircadianEngine) ?f32 {
        if (self.t0) |t| {
            return @as(f32, @floatFromInt(t)) / 65536.0;
        }
        return null;
    }

    pub fn getTsC(self: *const CircadianEngine) ?f32 {
        if (self.ts) |t| {
            return @as(f32, @floatFromInt(t)) / 65536.0;
        }
        return null;
    }

    /// Pure integer-exact circadian state transition (spec §2.3, matching tools/circadian_ref.py).
    pub fn step(self: *CircadianEngine, s: Sample) DreamState {
        // (1) RATES -> EWMA (Q8); snap sub-1/s residue to 0 so "quiet" is reachable
        const dt: u64 = if (s.dt_ms == 0) 1000 else @as(u64, s.dt_ms);
        const r_act_calc: u64 = (s.act_pkts * 256 * 1000) / dt;
        const r_work_calc: u64 = (s.work_ms * 256 * 1000) / dt;
        const r_act: i32 = @as(i32, @intCast(@min(r_act_calc, @as(u64, 1 << 24))));
        const r_work: i32 = @as(i32, @intCast(@min(r_work_calc, @as(u64, 1 << 24))));

        self.r_act_q8 = @as(u32, @intCast(approach(@as(i32, @intCast(self.r_act_q8)), r_act, EWMA_SHIFT)));
        self.r_work_q8 = @as(u32, @intCast(approach(@as(i32, @intCast(self.r_work_q8)), r_work, EWMA_SHIFT)));

        if (r_act == 0 and self.r_act_q8 < Q) {
            self.r_act_q8 = 0;
        }
        if (r_work == 0 and self.r_work_q8 < Q) {
            self.r_work_q8 = 0;
        }

        self.p_a = @min(Q, @as(u16, @intCast(self.r_act_q8 / R_WAKE)));
        self.p_w = @min(Q, @as(u16, @intCast(self.r_work_q8 / W_WAKE)));

        // (2) BOOT CALIBRATION: WAKING until CAL_TICKS valid temperature samples
        if (self.t0 == null) {
            if (s.temp_c) |tc| {
                if (self.cal_n < CAL_TICKS) {
                    self.cal[self.cal_n] = tc;
                    self.cal_n += 1;
                }
            }
            if (self.cal_n < CAL_TICKS) {
                self.state = .Waking_Active;
                self.p = Q;
                self.p_t = Q;
                return self.state;
            }

            var sorted_cal = self.cal;
            for (0..CAL_TICKS) |i| {
                for (i + 1..CAL_TICKS) |j| {
                    if (sorted_cal[j] < sorted_cal[i]) {
                        const tmp = sorted_cal[i];
                        sorted_cal[i] = sorted_cal[j];
                        sorted_cal[j] = tmp;
                    }
                }
            }

            const med: i32 = sorted_cal[(CAL_TICKS - 1) / 2];
            const clamped_med: i32 = std.math.clamp(med, @as(i32, T0_MIN), @as(i32, T_CRIT - T0_MAX_MARGIN));
            self.t0 = clamped_med << F;
            self.ts = med << F;
            self.calibrated = true;
        }

        // (3) SMOOTHED TEMPERATURE, BASELINE ADAPTATION, THERMAL PRESSURE
        if (s.temp_c == null) {
            self.p_t = 0;
        } else {
            const raw_t: i16 = s.temp_c.?;
            const raw_q16: i32 = @as(i32, raw_t) << F;
            self.ts = approach(self.ts.?, raw_q16, TS_SHIFT);

            const is_quiet = (self.p_a == 0 and self.p_w == 0);
            self.quiet = if (is_quiet) self.quiet + 1 else 0;

            if (self.ts.? < self.t0.?) {
                self.t0 = approach(self.t0.?, self.ts.?, T0_DOWN_SHIFT);
            } else if (self.quiet >= QUIET_TICKS and (self.ts.? - self.t0.?) < (@as(i32, 3) << (F - 1))) {
                self.t0 = approach(self.t0.?, self.ts.?, T0_UP_SHIFT);
            }

            const min_bound: i32 = @as(i32, T0_MIN) << F;
            const max_bound: i32 = @as(i32, T_CRIT - T0_MAX_MARGIN) << F;
            self.t0 = std.math.clamp(self.t0.?, min_bound, max_bound);

            const d: i32 = @max(0, self.ts.? - self.t0.?);
            self.p_t = @min(Q, @as(u16, @intCast(@divFloor(d >> (F - 8), SPAN_T))));

            if (raw_t >= T_CRIT) {
                self.crit = true;
            } else if (raw_t < T_CRIT_RELEASE) {
                self.crit = false;
            }
        }

        // (4) COMBINE + SCHMITT QUANTISATION
        self.p = if (self.crit) Q else @max(self.p_t, @max(self.p_a, self.p_w));
        var st: DreamState = self.state;
        switch (st) {
            .REM_Consolidation => {
                if (self.p >= UP_DROWSY) {
                    st = .Waking_Active;
                } else if (self.p >= UP_REM) {
                    st = .Drowsy_Idle;
                }
            },
            .Drowsy_Idle => {
                if (self.p >= UP_DROWSY) {
                    st = .Waking_Active;
                } else if (self.p < DOWN_DROWSY) {
                    st = .REM_Consolidation;
                }
            },
            .Waking_Active, .Deep_C_State => {
                if (self.p < DOWN_DROWSY) {
                    st = .REM_Consolidation;
                } else if (self.p < DOWN_WAKING) {
                    st = .Drowsy_Idle;
                }
            },
        }
        self.state = st;
        return st;
    }

    /// Formats the dominant waking pressure channel for deferral reporting (spec §5.2).
    pub fn formatDominantChannel(self: *const CircadianEngine, buf: []u8, raw_temp_c: f32) []const u8 {
        if (self.crit) {
            return std.fmt.bufPrint(buf, "deferred: critical thermal temp={d:.2}C >= {d}C", .{ raw_temp_c, T_CRIT }) catch "deferred: critical thermal";
        }
        if (self.p_a >= self.p_t and self.p_a >= self.p_w) {
            const pps = self.r_act_q8 / 256;
            return std.fmt.bufPrint(buf, "deferred: activity p_a={d} ({d} pkt/s)", .{ self.p_a, pps }) catch "deferred: activity";
        }
        if (self.p_w >= self.p_t and self.p_w >= self.p_a) {
            const wps = self.r_work_q8 / 256;
            return std.fmt.bufPrint(buf, "deferred: work p_w={d} ({d} ms/s)", .{ self.p_w, wps }) catch "deferred: work";
        }
        const temp = self.getTsC() orelse raw_temp_c;
        return std.fmt.bufPrint(buf, "deferred: thermal p_t={d} ({d:.2}C)", .{ self.p_t, temp }) catch "deferred: thermal";
    }

    /// Evaluates 1 Hz cadence using synthetic or real parameters (spec §2.2, test 40p).
    pub fn tickCadenceWith(
        self: *CircadianEngine,
        now_tsc: u64,
        tsc_hz: u64,
        last_tsc: *u64,
        last_act: *u64,
        current_act: u64,
        work_ms: u64,
        temp_c: ?i16,
    ) ?DreamState {
        if (tsc_hz == 0) {
            const act_delta = current_act -| last_act.*;
            last_act.* = current_act;
            return self.step(.{
                .temp_c = temp_c,
                .act_pkts = act_delta,
                .work_ms = work_ms,
                .dt_ms = 1000,
            });
        }

        if (last_tsc.* == 0) {
            last_tsc.* = now_tsc;
            last_act.* = current_act;
            return null;
        }

        const elapsed = now_tsc -| last_tsc.*;
        if (elapsed < tsc_hz) {
            return null;
        }

        last_tsc.* = now_tsc;
        const dt_ms: u32 = @as(u32, @truncate((elapsed * 1000) / tsc_hz));
        const act_delta = current_act -| last_act.*;
        last_act.* = current_act;

        return self.step(.{
            .temp_c = temp_c,
            .act_pkts = act_delta,
            .work_ms = work_ms,
            .dt_ms = if (dt_ms > 0) dt_ms else 1000,
        });
    }

    /// Primary kernel 1 Hz cadence hook for main NIC loops (spec §2.2).
    pub fn tickCadence(self: *CircadianEngine, now_tsc: u64) ?DreamState {
        const fw = &@import("firewall.zig").global_firewall;
        const tsc_hz = cpuid.CpuFeatures.tscHz();
        const elapsed = if (last_tick_tsc > 0) now_tsc -| last_tick_tsc else 0;
        if (tsc_hz == 0) {
            fallback_ticks +%= 1;
            if (fallback_ticks % 5_000_000 != 0) return null;
        } else if (last_tick_tsc > 0 and elapsed < tsc_hz) {
            return null;
        }
        @import("thermal.zig").pollThermal();
        const th = &@import("thermal.zig").global_thermal;
        const temp_c: ?i16 = if (th.cpu_temp_c > 0) @as(i16, @intCast(th.cpu_temp_c)) else null;
        const work = if (last_tick_tsc == 0 and tsc_hz > 0) 0 else getAndResetWorkMs(tsc_hz);
        return self.tickCadenceWith(
            now_tsc,
            tsc_hz,
            &last_tick_tsc,
            &last_act_pkts,
            fw.metrics.activity_pkts,
            work,
            temp_c,
        );
    }
};

pub var last_tick_tsc: u64 = 0;
pub var last_act_pkts: u64 = 0;
pub var fallback_ticks: u64 = 0;

pub var global_circadian: CircadianEngine = .{};

pub var global_work_cycles: u64 = 0;

/// Adds work from elapsed TSC cycles (spec §4, R4).
pub fn noteWorkCycles(cycles: u64) void {
    _ = @atomicRmw(u64, &global_work_cycles, .Add, cycles, .monotonic);
}

/// Adds kernel work duration in milliseconds, converting to cycles via tscHz (spec §4).
pub fn noteWork(ms: u32) void {
    const hz = cpuid.CpuFeatures.tscHz();
    if (hz > 0) {
        const cycles = (@as(u64, ms) * hz) / 1000;
        noteWorkCycles(cycles);
    }
}

/// Consumes and resets the accumulated work counter, returning equivalent milliseconds (R4).
pub fn getAndResetWorkMs(tsc_hz: u64) u64 {
    if (tsc_hz == 0) return 0;
    const cycles = @atomicRmw(u64, &global_work_cycles, .Xchg, 0, .monotonic);
    return (cycles * 1000) / tsc_hz;
}
