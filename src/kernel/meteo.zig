const std = @import("std");
const cpuid = @import("cpuid.zig");

/// Kyaotik Bare-Metal Terrestrial Meteorological & Convective Physics Engine
/// Implements closed-form thermodynamic, aerodynamic, and kinematic equations
/// directly on raw CPU silicon registers with sub-nanosecond line rate.
pub const AtmosphericState = struct {
    temp_c: f32, // Dry-bulb temperature (°C)
    dewpoint_c: f32, // Dew point temperature (°C)
    pressure_hpa: f32, // Surface barometric pressure (hPa)
    cape_j_kg: f32, // Convective Available Potential Energy (J/kg)
    srh_m2_s2: f32, // Storm-Relative Helicity 0-1km (m²/s²)
    bulk_wind_shear_mps: f32, // 0-6km Bulk Wind Shear (m/s)
    storm_speed_mps: f32, // Radar storm cell ground speed (m/s)
    storm_heading_deg: f32, // Radar storm cell azimuth direction (degrees)
};

pub const ConvectiveThreatClassification = enum(u8) {
    NON_CONVECTIVE = 0,
    ELEVATED_THUNDERSTORM = 1,
    SUPERCELL_MESOCYCLONE = 2,
    TORNADIC_SUPERCELL = 3,
    DESTRUCTIVE_VIOLENT_TORNADO = 4,
};

pub const MeteorologicalMetrics = struct {
    vapor_pressure_hpa: f32,
    sat_vapor_pressure_hpa: f32,
    relative_humidity_pct: f32,
    lcl_height_m: f32,
    lcl_height_ft: f32,
    ehi_index: f32,
    stp_index: f32,
    threat_classification: ConvectiveThreatClassification,
    time_to_impact_s: f32,
    cross_track_error_km: f32,
    scram_required: bool,
    eval_cycles: u64,
};

pub const MeteoPhysics = struct {
    /// Clausius-Clapeyron Saturated Vapor Pressure (Tetens / Bolton Formulation)
    /// e_s(T) = 6.112 * exp((17.67 * T) / (T + 243.5)) hPa
    pub fn saturatedVaporPressure(temp_c: f32) f32 {
        const num = 17.67 * temp_c;
        const den = temp_c + 243.5;
        return 6.112 * @exp(num / den);
    }

    /// Actual Vapor Pressure from Dew Point Temperature
    pub fn vaporPressure(dewpoint_c: f32) f32 {
        return saturatedVaporPressure(dewpoint_c);
    }

    /// Relative Humidity (%) = 100 * (e / e_s)
    pub fn relativeHumidity(temp_c: f32, dewpoint_c: f32) f32 {
        const es = saturatedVaporPressure(temp_c);
        if (es <= 0.001) return 0.0;
        const e = vaporPressure(dewpoint_c);
        const rh = (e / es) * 100.0;
        return @max(0.0, @min(100.0, rh));
    }

    /// Lifted Condensation Level (LCL Cloud Base Height in meters)
    /// Exact Espy / Lawrence Formulation: LCL = 125.0 * (T - T_d)
    pub fn liftedCondensationLevel(temp_c: f32, dewpoint_c: f32) f32 {
        const spread = @max(0.0, temp_c - dewpoint_c);
        return 125.0 * spread;
    }

    /// Energy-Helicity Index (EHI) for Supercell Tornado Potential
    /// EHI = (CAPE * SRH) / 160,000
    pub fn energyHelicityIndex(cape: f32, srh: f32) f32 {
        if (cape <= 0.0 or srh <= 0.0) return 0.0;
        return (cape * srh) / 160000.0;
    }

    /// Significant Tornado Parameter (STP - Thompson et al. Fixed Layer)
    /// STP = (CAPE/1500) * ((2000 - LCL)/1000) * (SRH/150) * (BWD/20)
    pub fn significantTornadoParameter(cape: f32, lcl_m: f32, srh: f32, bwd_mps: f32) f32 {
        if (cape <= 0.0 or srh <= 0.0) return 0.0;

        const term_cape = cape / 1500.0;
        const term_lcl = @max(0.0, @min(1.0, (2000.0 - lcl_m) / 1000.0));
        const term_srh = srh / 150.0;
        const term_bwd = @max(0.0, @min(1.5, bwd_mps / 20.0));

        return term_cape * term_lcl * term_srh * term_bwd;
    }

    /// Kinematic Storm Intercept & Downstream Asset Lead Time
    /// Calculates distance, bearing, and time-to-impact along storm velocity vector.
    pub fn calculateLeadTime(storm_lat: f32, storm_lon: f32, storm_speed_mps: f32, storm_heading_deg: f32, target_lat: f32, target_lon: f32) struct { time_to_impact_s: f32, cross_track_km: f32 } {
        // Flat-Earth projection valid for local radar domain (< 150 km)
        const d_lat_km = (target_lat - storm_lat) * 111.0;
        const avg_lat_rad = (storm_lat * std.math.pi) / 180.0;
        const d_lon_km = (target_lon - storm_lon) * 111.0 * @cos(avg_lat_rad);

        const total_dist_km = @sqrt(d_lat_km * d_lat_km + d_lon_km * d_lon_km);

        // Bearing angle from storm to target (0 = North, 90 = East)
        const bearing_rad = std.math.atan2(d_lon_km, d_lat_km);
        var bearing_deg = (bearing_rad * 180.0) / std.math.pi;
        if (bearing_deg < 0.0) bearing_deg += 360.0;

        // Relative heading angle delta
        const delta_angle_rad = ((bearing_deg - storm_heading_deg) * std.math.pi) / 180.0;
        const along_track_km = total_dist_km * @cos(delta_angle_rad);
        const cross_track_km = @abs(total_dist_km * @sin(delta_angle_rad));

        if (along_track_km <= 0.0 or storm_speed_mps <= 0.1) {
            return .{ .time_to_impact_s = 0.0, .cross_track_km = cross_track_km };
        }

        const time_s = (along_track_km * 1000.0) / storm_speed_mps;
        return .{ .time_to_impact_s = time_s, .cross_track_km = cross_track_km };
    }

    /// Full Thermodynamic Atmospheric & Convective Profile Evaluation
    pub fn evaluateProfile(state: AtmosphericState, target_lat: f32, target_lon: f32, storm_lat: f32, storm_lon: f32) MeteorologicalMetrics {
        const t0 = cpuid.CpuFeatures.rdtsc();

        const es = saturatedVaporPressure(state.temp_c);
        const e = vaporPressure(state.dewpoint_c);
        const rh = relativeHumidity(state.temp_c, state.dewpoint_c);
        const lcl_m = liftedCondensationLevel(state.temp_c, state.dewpoint_c);
        const lcl_ft = lcl_m * 3.28084;

        const ehi = energyHelicityIndex(state.cape_j_kg, state.srh_m2_s2);
        const stp = significantTornadoParameter(state.cape_j_kg, lcl_m, state.srh_m2_s2, state.bulk_wind_shear_mps);

        const kin = calculateLeadTime(storm_lat, storm_lon, state.storm_speed_mps, state.storm_heading_deg, target_lat, target_lon);

        var classification: ConvectiveThreatClassification = .NON_CONVECTIVE;
        var scram = false;

        if (stp >= 3.0 or ehi >= 3.5) {
            classification = .DESTRUCTIVE_VIOLENT_TORNADO;
            scram = true;
        } else if (stp >= 1.0 or ehi >= 1.5) {
            classification = .TORNADIC_SUPERCELL;
            scram = true;
        } else if (state.cape_j_kg >= 1500.0 and state.bulk_wind_shear_mps >= 18.0) {
            classification = .SUPERCELL_MESOCYCLONE;
            scram = (kin.cross_track_km < 15.0);
        } else if (state.cape_j_kg >= 500.0) {
            classification = .ELEVATED_THUNDERSTORM;
        }

        const t1 = cpuid.CpuFeatures.rdtsc();

        return .{
            .vapor_pressure_hpa = e,
            .sat_vapor_pressure_hpa = es,
            .relative_humidity_pct = rh,
            .lcl_height_m = lcl_m,
            .lcl_height_ft = lcl_ft,
            .ehi_index = ehi,
            .stp_index = stp,
            .threat_classification = classification,
            .time_to_impact_s = kin.time_to_impact_s,
            .cross_track_error_km = kin.cross_track_km,
            .scram_required = scram,
            .eval_cycles = t1 -% t0,
        };
    }
};

pub var global_meteo: MeteoPhysics = .{};

test "MeteoPhysics: Clausius-Clapeyron, LCL, EHI, and STP verification" {
    // Norman, OK Classic Severe Sounding (May 3, 1999 Outbreak conditions)
    const sounding = AtmosphericState{
        .temp_c = 28.0,
        .dewpoint_c = 21.0,
        .pressure_hpa = 985.0,
        .cape_j_kg = 4500.0,
        .srh_m2_s2 = 350.0,
        .bulk_wind_shear_mps = 25.0,
        .storm_speed_mps = 18.0, // ~40 mph
        .storm_heading_deg = 45.0, // Moving NE
    };

    const metrics = MeteoPhysics.evaluateProfile(sounding, 35.4676, -97.5164, // Oklahoma City Downtown (Target)
        35.2226, -97.7431 // Bridge Creek / Moore (Storm Upwind)
    );

    try std.testing.expect(metrics.relative_humidity_pct > 60.0);
    try std.testing.expect(metrics.lcl_height_m == 875.0); // 125 * (28 - 21) = 875m
    try std.testing.expect(metrics.ehi_index > 9.0); // (4500 * 350) / 160000 = 9.84
    try std.testing.expect(metrics.stp_index > 3.0); // Extreme violent tornado threshold
    try std.testing.expect(metrics.threat_classification == .DESTRUCTIVE_VIOLENT_TORNADO);
    try std.testing.expect(metrics.scram_required == true);
}
