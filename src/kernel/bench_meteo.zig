const std = @import("std");
const meteo = @import("meteo.zig");
const cpuid = @import("cpuid.zig");

pub fn main() !void {
    // Norman OK May 3, 1999 Moore Sounding
    const sounding = meteo.AtmosphericState{
        .temp_c = 28.0,
        .dewpoint_c = 21.0,
        .pressure_hpa = 985.0,
        .cape_j_kg = 4500.0,
        .srh_m2_s2 = 350.0,
        .bulk_wind_shear_mps = 25.0,
        .storm_speed_mps = 18.0,
        .storm_heading_deg = 45.0,
    };

    // Warm-up
    var warmup: u64 = 0;
    while (warmup < 1000) : (warmup += 1) {
        _ = meteo.MeteoPhysics.evaluateProfile(sounding, 35.4676, -97.5164, 35.2226, -97.7431);
    }

    // Benchmark 100,000 full atmospheric evaluations
    const iterations = 100_000;
    const t0 = cpuid.CpuFeatures.rdtsc();
    var i: usize = 0;
    var last_metric: meteo.MeteorologicalMetrics = undefined;
    while (i < iterations) : (i += 1) {
        last_metric = meteo.MeteoPhysics.evaluateProfile(sounding, 35.4676, -97.5164, 35.2226, -97.7431);
    }
    const t1 = cpuid.CpuFeatures.rdtsc();
    const total_cycles = t1 -% t0;
    const cycles_per_eval = @as(f64, @floatFromInt(total_cycles)) / @as(f64, @floatFromInt(iterations));

    // Assume 4.5 GHz base frequency for AMD Zen 4
    const ns_per_eval = (cycles_per_eval / 4.5);

    std.debug.print("====================================================================\n", .{});
    std.debug.print("   KYAOTIK IN-KERNEL METEOROLOGICAL & CONVECTIVE PHYSICS BENCHMARK\n", .{});
    std.debug.print("====================================================================\n\n", .{});

    std.debug.print("• Atmospheric Profile Results:\n", .{});
    std.debug.print("  - Saturated Vapor Pressure: {d:.2} hPa | Actual: {d:.2} hPa\n", .{ last_metric.sat_vapor_pressure_hpa, last_metric.vapor_pressure_hpa });
    std.debug.print("  - Relative Humidity:       {d:.1}%\n", .{last_metric.relative_humidity_pct});
    std.debug.print("  - Lifted Condensation Lvl: {d:.1} m ({d:.0} ft)\n", .{ last_metric.lcl_height_m, last_metric.lcl_height_ft });
    std.debug.print("  - Energy-Helicity Index:   {d:.2} (Extreme Supercell Potential)\n", .{last_metric.ehi_index});
    std.debug.print("  - Significant Tornado Par: {d:.2} (Violent Tornado Threat)\n", .{last_metric.stp_index});
    std.debug.print("  - Threat Classification:   {s}\n", .{@tagName(last_metric.threat_classification)});
    std.debug.print("  - Downstream Lead Time:    {d:.1} seconds ({d:.1} minutes)\n", .{ last_metric.time_to_impact_s, last_metric.time_to_impact_s / 60.0 });
    std.debug.print("  - Cross-Track Error:       {d:.2} km\n", .{last_metric.cross_track_error_km});
    std.debug.print("  - Hardware SCRAM Actuated: {}\n\n", .{last_metric.scram_required});

    std.debug.print("• Silicon Performance Benchmarks (AMD Zen 4 Architecture):\n", .{});
    std.debug.print("  - Iterations Evaluated:    {d}\n", .{iterations});
    std.debug.print("  - Total CPU Clock Cycles:  {d}\n", .{total_cycles});
    std.debug.print("  - Average Clock Cycles:    {d:.2} cycles / full profile\n", .{cycles_per_eval});
    std.debug.print("  - Nanosecond Latency:      {d:.2} nanoseconds / evaluation\n", .{ns_per_eval});
    std.debug.print("  - Line-Rate Throughput:    {d:.0} evaluations / second\n", .{1_000_000_000.0 / ns_per_eval});
    std.debug.print("====================================================================\n", .{});
}
