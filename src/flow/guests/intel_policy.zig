//! Deterministic, zero-float Trading Intelligence Policy for KaOS-Flow -> Hummingbot V2.
//! Shared between host unit tests (`kaos.flow.intel_policy`) and `wasm32-freestanding` (`hbot_intel.zig`).

const std = @import("std");

pub fn parseAiBiasToken(text: []const u8) i64 {
    if (std.mem.indexOf(u8, text, "[FREEZE]") != null or std.mem.indexOf(u8, text, "EXPLOIT_KEYWORD_MATCH") != null) {
        return -2;
    } else if (std.mem.indexOf(u8, text, "[BEAR]") != null or std.mem.indexOf(u8, text, "BEARISH") != null) {
        return -1;
    } else if (std.mem.indexOf(u8, text, "[BULL]") != null or std.mem.indexOf(u8, text, "BULLISH") != null) {
        return 1;
    }
    return 0;
}

pub fn classifyRegime(exploit_flag: bool, cascade_count: i64, fear_greed: i64, ai_bias: i64) []const u8 {
    if (exploit_flag or cascade_count > 0) {
        return "DEFENSIVE_FREEZE";
    } else if (ai_bias > 0 and fear_greed >= 55) {
        return "BULL_BIAS";
    } else if (ai_bias < 0 or (fear_greed > 0 and fear_greed <= 25)) {
        return "BEAR_BIAS";
    } else {
        return "NEUTRAL";
    }
}

pub fn computeRsiTilt(regime: []const u8, funding_apr_bps: i64) i64 {
    if (std.mem.eql(u8, regime, "DEFENSIVE_FREEZE")) {
        return 0;
    }
    var tilt: i64 = 0;
    if (std.mem.eql(u8, regime, "BULL_BIAS")) {
        tilt = -3;
    } else if (std.mem.eql(u8, regime, "BEAR_BIAS")) {
        tilt = 3;
    }
    if (funding_apr_bps >= 3000) {
        tilt += 2;
    } else if (funding_apr_bps <= -3000) {
        tilt -= 2;
    }
    if (tilt > 5) {
        tilt = 5;
    }
    if (tilt < -5) {
        tilt = -5;
    }
    return tilt;
}
