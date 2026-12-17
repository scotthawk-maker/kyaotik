const std = @import("std");

/// Dynamic US Eastern (`America/New_York`) timezone sentinel:
/// automatically selects EDT (`-240` min, UTC-4) or EST (`-300` min, UTC-5)
/// using exact US statutory DST boundaries (2nd Sunday in March 07:00 UTC to
/// 1st Sunday in November 06:00 UTC).
pub const TZ_AMERICA_NEW_YORK: i16 = std.math.minInt(i16);

pub const CivilDateTime = struct {
    year: i32,
    month: u8, // 1..12
    day: u8, // 1..31
    hour: u8, // 0..23
    minute: u8, // 0..59
    dow: u8, // 0=Sunday .. 6=Saturday
};

/// Pure-integer Gregorian civil date to Unix epoch days (1970-01-01 == 0).
pub fn daysFromCivil(year: i32, month: u8, day: u8) i64 {
    const y: i32 = year - @as(i32, if (month <= 2) 1 else 0);
    const era: i32 = @divFloor(y, 400);
    const yoe: u32 = @intCast(y - era * 400);
    const m: u32 = month;
    const mp: u32 = if (m > 2) m - 3 else m + 9;
    const doy: u32 = (153 * mp + 2) / 5 + @as(u32, day) - 1;
    const doe: u32 = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return @as(i64, era) * 146097 + @as(i64, doe) - 719468;
}

/// Pure-integer Unix seconds + signed minute offset -> civil calendar fields + weekday.
pub fn civilFromUnixWithOffset(unix_sec: u64, offset_min: i16) CivilDateTime {
    const local_sec: i64 = @as(i64, @intCast(unix_sec)) + @as(i64, offset_min) * 60;
    const days: i64 = @divFloor(local_sec, 86400);
    const rem_sec: u32 = @intCast(@mod(local_sec, 86400));

    const hour: u8 = @intCast(rem_sec / 3600);
    const minute: u8 = @intCast((rem_sec % 3600) / 60);
    const dow: u8 = @intCast(@mod(days + 4, 7));

    const z: i64 = days + 719468;
    const era: i64 = @divFloor(z, 146097);
    const doe: u32 = @intCast(z - era * 146097);
    const yoe: u32 = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    const y: i32 = @as(i32, @intCast(yoe)) + @as(i32, @intCast(era)) * 400;
    const doy: u32 = doe - (365 * yoe + yoe / 4 - yoe / 100);
    const mp: u32 = (5 * doy + 2) / 153;
    const d: u8 = @intCast(doy - (153 * mp + 2) / 5 + 1);
    const m: u8 = @intCast(if (mp < 10) mp + 3 else mp - 9);
    const year: i32 = if (m <= 2) y + 1 else y;

    return .{
        .year = year,
        .month = m,
        .day = d,
        .hour = hour,
        .minute = minute,
        .dow = dow,
    };
}

/// Evaluates whether `unix_sec` (UTC) falls inside US Daylight Saving Time (`EDT`, UTC-4):
/// starts 2nd Sunday in March at 02:00 EST (07:00 UTC) and ends 1st Sunday in November at 02:00 EDT (06:00 UTC).
pub fn isUsEasternDst(unix_sec: u64) bool {
    const utc = civilFromUnixWithOffset(unix_sec, 0);

    const mar1_days = daysFromCivil(utc.year, 3, 1);
    const mar1_dow = @mod(mar1_days + 4, 7);
    const mar_2nd_sun_days = mar1_days + @mod(7 - mar1_dow, 7) + 7;
    const dst_start_utc: i64 = mar_2nd_sun_days * 86400 + 7 * 3600;

    const nov1_days = daysFromCivil(utc.year, 11, 1);
    const nov1_dow = @mod(nov1_days + 4, 7);
    const nov_1st_sun_days = nov1_days + @mod(7 - nov1_dow, 7);
    const dst_end_utc: i64 = nov_1st_sun_days * 86400 + 6 * 3600;

    const u: i64 = @intCast(unix_sec);
    return u >= dst_start_utc and u < dst_end_utc;
}

pub fn resolveOffsetMin(unix_sec: u64, tz_offset_min: i16) i16 {
    if (tz_offset_min == TZ_AMERICA_NEW_YORK) {
        return if (isUsEasternDst(unix_sec)) -240 else -300;
    }
    return tz_offset_min;
}

pub fn parseTimezoneOffset(tz_raw: []const u8) !i16 {
    const tz = std.mem.trim(u8, tz_raw, " \t");
    if (tz.len == 0 or std.mem.eql(u8, tz, "America/New_York") or std.mem.eql(u8, tz, "US/Eastern")) {
        return TZ_AMERICA_NEW_YORK;
    }
    if (std.mem.eql(u8, tz, "UTC") or std.mem.eql(u8, tz, "Z") or std.mem.eql(u8, tz, "Etc/UTC")) {
        return 0;
    }
    if (std.mem.eql(u8, tz, "EST")) return -300;
    if (std.mem.eql(u8, tz, "EDT")) return -240;

    if (tz.len == 6 and (tz[0] == '+' or tz[0] == '-') and tz[3] == ':') {
        const hh = std.fmt.parseInt(i16, tz[1..3], 10) catch return error.InvalidTimezone;
        const mm = std.fmt.parseInt(i16, tz[4..6], 10) catch return error.InvalidTimezone;
        if (hh < 0 or hh > 14 or mm < 0 or mm > 59) return error.InvalidTimezone;
        const total: i16 = hh * 60 + mm;
        return if (tz[0] == '-') -total else total;
    }
    return error.InvalidTimezone;
}

/// Validated 5-field cron schedule (`minute hour dom month dow`).
pub const CronSpec = struct {
    minutes: u64, // bits 0..59
    hours: u32, // bits 0..23
    dom: u32, // bits 1..31
    months: u16, // bits 1..12
    dow: u8, // bits 0..6 (Sunday == 0, cron 7 mapped to 0)
    dom_wildcard: bool,
    dow_wildcard: bool,

    pub fn parse(expr: []const u8) !CronSpec {
        var tok = std.mem.tokenizeAny(u8, expr, " \t");
        const f_min = tok.next() orelse return error.InvalidCronExpression;
        const f_hr = tok.next() orelse return error.InvalidCronExpression;
        const f_dom = tok.next() orelse return error.InvalidCronExpression;
        const f_mon = tok.next() orelse return error.InvalidCronExpression;
        const f_dow = tok.next() orelse return error.InvalidCronExpression;
        if (tok.next() != null) return error.InvalidCronExpression;

        const min_mask = try parseField(f_min, 0, 59, false);
        const hr_mask = try parseField(f_hr, 0, 23, false);
        const dom_mask = try parseField(f_dom, 1, 31, false);
        const mon_mask = try parseField(f_mon, 1, 12, false);
        const dow_mask = try parseField(f_dow, 0, 7, true);

        return .{
            .minutes = min_mask,
            .hours = @intCast(hr_mask),
            .dom = @intCast(dom_mask),
            .months = @intCast(mon_mask),
            .dow = @intCast(dow_mask),
            .dom_wildcard = std.mem.eql(u8, f_dom, "*"),
            .dow_wildcard = std.mem.eql(u8, f_dow, "*"),
        };
    }

    pub fn matchesUnix(self: CronSpec, unix_sec: u64, tz_offset_min: i16) bool {
        const dt = civilFromUnixWithOffset(unix_sec, resolveOffsetMin(unix_sec, tz_offset_min));
        if (((self.minutes >> @intCast(dt.minute)) & 1) == 0) return false;
        if (((self.hours >> @intCast(dt.hour)) & 1) == 0) return false;
        if (((self.months >> @intCast(dt.month)) & 1) == 0) return false;

        const dom_ok = ((self.dom >> @intCast(dt.day)) & 1) != 0;
        const dow_ok = ((self.dow >> @intCast(dt.dow)) & 1) != 0;
        if (!self.dom_wildcard and !self.dow_wildcard) {
            return dom_ok or dow_ok;
        }
        return dom_ok and dow_ok;
    }

    fn parseField(field: []const u8, min_val: u8, max_val: u8, map_seven_to_zero: bool) !u64 {
        if (field.len == 0) return error.InvalidCronExpression;
        var mask: u64 = 0;
        var parts = std.mem.splitScalar(u8, field, ',');
        while (parts.next()) |part| {
            if (part.len == 0) return error.InvalidCronExpression;

            var range_part = part;
            var step: u8 = 1;
            if (std.mem.indexOfScalar(u8, part, '/')) |slash_idx| {
                range_part = part[0..slash_idx];
                const step_str = part[slash_idx + 1 ..];
                if (step_str.len == 0 or std.mem.indexOfScalar(u8, step_str, '/') != null) {
                    return error.InvalidCronExpression;
                }
                step = std.fmt.parseInt(u8, step_str, 10) catch return error.InvalidCronExpression;
                if (step == 0) return error.InvalidCronExpression;
            }

            var start: u8 = min_val;
            var end: u8 = if (map_seven_to_zero and std.mem.eql(u8, range_part, "*")) 6 else max_val;

            if (!std.mem.eql(u8, range_part, "*")) {
                if (std.mem.indexOfScalar(u8, range_part, '-')) |dash_idx| {
                    const s_str = range_part[0..dash_idx];
                    const e_str = range_part[dash_idx + 1 ..];
                    if (s_str.len == 0 or e_str.len == 0 or std.mem.indexOfScalar(u8, e_str, '-') != null) {
                        return error.InvalidCronExpression;
                    }
                    start = std.fmt.parseInt(u8, s_str, 10) catch return error.InvalidCronExpression;
                    end = std.fmt.parseInt(u8, e_str, 10) catch return error.InvalidCronExpression;
                    if (start < min_val or end > max_val or start > end) {
                        return error.InvalidCronExpression;
                    }
                } else {
                    if (step != 1) return error.InvalidCronExpression;
                    const val = std.fmt.parseInt(u8, range_part, 10) catch return error.InvalidCronExpression;
                    if (val < min_val or val > max_val) return error.InvalidCronExpression;
                    start = val;
                    end = val;
                }
            }

            var v: u16 = start;
            while (v <= end) : (v += step) {
                const bit: u6 = if (map_seven_to_zero and v == 7) 0 else @intCast(v);
                mask |= (@as(u64, 1) << bit);
            }
        }
        if (mask == 0) return error.InvalidCronExpression;
        return mask;
    }
};
