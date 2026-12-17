const std = @import("std");
const reson = @import("../simd/reson_kernels.zig");

pub const CliffordRotor3D = reson.CliffordRotor3D;

/// Q16.16 Fixed Point Math Constants
pub const FP_SHIFT: u6 = 16;
pub const FP_ONE: i64 = 1 << FP_SHIFT; // 65536
pub const FP_PI: i64 = 205887; // ~3.1415926 * 65536
pub const FP_TWO_PI: i64 = FP_PI * 2; // 411774 (strictly derived to eliminate quadrant boundary drift)

/// High-Precision Deterministic Sine LUT (257 Entries for [0, PI/2])
/// Static checked-in integer literals eliminating all compile-time and runtime float drift.
const SINE_LUT_256: [257]i64 = [_]i64{
    0,     402,   804,   1206,  1608,  2010,  2412,  2814,
    3216,  3617,  4019,  4420,  4821,  5222,  5623,  6023,
    6424,  6824,  7224,  7623,  8022,  8421,  8820,  9218,
    9616,  10014, 10411, 10808, 11204, 11600, 11996, 12391,
    12785, 13180, 13573, 13966, 14359, 14751, 15143, 15534,
    15924, 16314, 16703, 17091, 17479, 17867, 18253, 18639,
    19024, 19409, 19792, 20175, 20557, 20939, 21320, 21699,
    22078, 22457, 22834, 23210, 23586, 23961, 24335, 24708,
    25080, 25451, 25821, 26190, 26558, 26925, 27291, 27656,
    28020, 28383, 28745, 29106, 29466, 29824, 30182, 30538,
    30893, 31248, 31600, 31952, 32303, 32652, 33000, 33347,
    33692, 34037, 34380, 34721, 35062, 35401, 35738, 36075,
    36410, 36744, 37076, 37407, 37736, 38064, 38391, 38716,
    39040, 39362, 39683, 40002, 40320, 40636, 40951, 41264,
    41576, 41886, 42194, 42501, 42806, 43110, 43412, 43713,
    44011, 44308, 44604, 44898, 45190, 45480, 45769, 46056,
    46341, 46624, 46906, 47186, 47464, 47741, 48015, 48288,
    48559, 48828, 49095, 49361, 49624, 49886, 50146, 50404,
    50660, 50914, 51166, 51417, 51665, 51911, 52156, 52398,
    52639, 52878, 53114, 53349, 53581, 53812, 54040, 54267,
    54491, 54714, 54934, 55152, 55368, 55582, 55794, 56004,
    56212, 56418, 56621, 56823, 57022, 57219, 57414, 57607,
    57798, 57986, 58172, 58356, 58538, 58718, 58896, 59071,
    59244, 59415, 59583, 59750, 59914, 60075, 60235, 60392,
    60547, 60700, 60851, 60999, 61145, 61288, 61429, 61568,
    61705, 61839, 61971, 62101, 62228, 62353, 62476, 62596,
    62714, 62830, 62943, 63054, 63162, 63268, 63372, 63473,
    63572, 63668, 63763, 63854, 63944, 64031, 64115, 64197,
    64277, 64354, 64429, 64501, 64571, 64639, 64704, 64766,
    64827, 64884, 64940, 64993, 65043, 65091, 65137, 65180,
    65220, 65259, 65294, 65328, 65358, 65387, 65413, 65436,
    65457, 65476, 65492, 65505, 65516, 65525, 65531, 65535,
    65536,
};

pub fn fixedMul(a: i64, b: i64) i64 {
    const prod = @as(i128, a) * @as(i128, b);
    // Note: uses truncating division (rounds toward zero).
    // Debug assert guards against intermediate product truncation in freestanding mode.
    const div = @divTrunc(prod, FP_ONE);
    std.debug.assert(div >= std.math.minInt(i64) and div <= std.math.maxInt(i64));
    return @as(i64, @truncate(div));
}

pub fn fixedSin(theta: i64) i64 {
    const rad = @mod(theta, FP_TWO_PI);
    const quad_len = @divTrunc(FP_PI, 2);

    if (rad <= quad_len) {
        const pos = rad * 256;
        const idx: usize = @intCast(@min(@divTrunc(pos, quad_len), 255));
        const frac = @mod(pos, quad_len);
        const y0 = SINE_LUT_256[idx];
        const y1 = SINE_LUT_256[idx + 1];
        return y0 + @divTrunc((y1 - y0) * frac, quad_len);
    } else if (rad <= FP_PI) {
        const rem = FP_PI - rad;
        const pos = rem * 256;
        const idx: usize = @intCast(@min(@divTrunc(pos, quad_len), 255));
        const frac = @mod(pos, quad_len);
        const y0 = SINE_LUT_256[idx];
        const y1 = SINE_LUT_256[idx + 1];
        return y0 + @divTrunc((y1 - y0) * frac, quad_len);
    } else if (rad <= (FP_PI * 3) / 2) {
        const rem = rad - FP_PI;
        const pos = rem * 256;
        const idx: usize = @intCast(@min(@divTrunc(pos, quad_len), 255));
        const frac = @mod(pos, quad_len);
        const y0 = SINE_LUT_256[idx];
        const y1 = SINE_LUT_256[idx + 1];
        return -(y0 + @divTrunc((y1 - y0) * frac, quad_len));
    } else {
        const rem = FP_TWO_PI - rad;
        const pos = rem * 256;
        const idx: usize = @intCast(@min(@divTrunc(pos, quad_len), 255));
        const frac = @mod(pos, quad_len);
        const y0 = SINE_LUT_256[idx];
        const y1 = SINE_LUT_256[idx + 1];
        return -(y0 + @divTrunc((y1 - y0) * frac, quad_len));
    }
}

pub fn fixedCos(theta: i64) i64 {
    return fixedSin(theta + (FP_PI / 2));
}

pub const StrangeAttractor = struct {
    x: i64,
    y: i64,
    z: i64 = 0,
    rotor: CliffordRotor3D = CliffordRotor3D.identity(),
    a: i64, // -1.4 * 65536 = -91750
    b: i64, //  1.6 * 65536 = 104857
    c: i64, //  1.0 * 65536 = 65536
    d: i64, //  0.7 * 65536 = 45875
    step_count: u64 = 0,
    last_dx: i64 = 0,
    last_dy: i64 = 0,
    last_dz: i64 = 0,
    lyapunov_velocity: u64 = 0,

    pub fn initFromSeed(seed: [32]u8) StrangeAttractor {
        const s0 = std.mem.readInt(i64, seed[0..8], .little);
        const s1 = std.mem.readInt(i64, seed[8..16], .little);
        const s2 = std.mem.readInt(i64, seed[16..24], .little);

        return StrangeAttractor{
            .x = @mod(s0, FP_ONE * 2) - FP_ONE,
            .y = @mod(s1, FP_ONE * 2) - FP_ONE,
            .z = @mod(s2, FP_ONE * 2) - FP_ONE,
            .rotor = CliffordRotor3D.identity(),
            .a = -91750,
            .b = 104857,
            .c = 65536,
            .d = 45875,
            .step_count = 0,
            .last_dx = 0,
            .last_dy = 0,
            .last_dz = 0,
            .lyapunov_velocity = 0,
        };
    }

    /// Bit-for-Bit Deterministic Clifford Attractor with 3D Geometric Clifford Rotor:
    /// X_{n+1} = sin(a * Y_n) + c * cos(a * X_n)
    /// Y_{n+1} = sin(b * X_n) + d * cos(b * Y_n)
    /// Z_{n+1} = sin(X_{n+1} * Y_{n+1}) + cos(Z_n)
    /// R_{n+1} = R_n * dR(b12, b23, b31)
    pub fn step(self: *StrangeAttractor) void {
        const prev_x = self.x;
        const prev_y = self.y;
        const prev_z = self.z;

        const sin_ay = fixedSin(fixedMul(self.a, self.y));
        const cos_ax = fixedCos(fixedMul(self.a, self.x));
        const next_x = sin_ay + fixedMul(self.c, cos_ax);

        const sin_bx = fixedSin(fixedMul(self.b, self.x));
        const cos_by = fixedCos(fixedMul(self.b, self.y)); // Fixed: self.b parameter
        const next_y = sin_bx + fixedMul(self.d, cos_by);

        // 3D phase projection: non-linear Z coupling
        const next_z = fixedSin(fixedMul(next_x, next_y)) + fixedCos(self.z);

        self.x = next_x;
        self.y = next_y;
        self.z = next_z;
        self.step_count += 1;

        const raw_dx = next_x - prev_x;
        const raw_dy = next_y - prev_y;
        const raw_dz = next_z - prev_z;
        self.last_dx = raw_dx;
        self.last_dy = raw_dy;
        self.last_dz = raw_dz;
        self.lyapunov_velocity = @as(u64, @intCast(@abs(raw_dx))) + @as(u64, @intCast(@abs(raw_dy))) + @as(u64, @intCast(@abs(raw_dz)));

        // Infinitesimal rotor phase progression
        const dx = @as(i32, @truncate(@divTrunc(raw_dx, 256)));
        const dy = @as(i32, @truncate(@divTrunc(raw_dy, 256)));
        const dz = @as(i32, @truncate(@divTrunc(raw_dz, 256)));

        const dR = (CliffordRotor3D{
            .s = reson.Q16_SCALE,
            .b12 = dx,
            .b23 = dy,
            .b31 = dz,
        }).normalize();
        self.rotor = self.rotor.mul(dR).normalize();
    }

    /// Rotate a 3D vector using the Clifford attractor's live geometric rotor
    pub fn rotateVector(self: *const StrangeAttractor, vx: i32, vy: i32, vz: i32) [3]i32 {
        return self.rotor.rotateVector(vx, vy, vz);
    }

    pub fn harvestEntropy(self: *StrangeAttractor) [32]u8 {
        self.step();
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KAOS_ATTRACTOR_V2\x00\x00\x00");
        var buf: [8]u8 = undefined;
        std.mem.writeInt(i64, &buf, self.x, .little);
        hasher.update(&buf);
        std.mem.writeInt(i64, &buf, self.y, .little);
        hasher.update(&buf);
        std.mem.writeInt(u64, &buf, self.step_count, .little);
        hasher.update(&buf);

        var digest: [32]u8 = undefined;
        hasher.final(&digest);
        return digest;
    }

    /// Harvest full 3D rotor-augmented entropy
    pub fn harvestRotorEntropy(self: *StrangeAttractor) [32]u8 {
        self.step();
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KAOS_ROTOR_ATTRACTOR_V1");
        var buf8: [8]u8 = undefined;
        std.mem.writeInt(i64, &buf8, self.x, .little);
        hasher.update(&buf8);
        std.mem.writeInt(i64, &buf8, self.y, .little);
        hasher.update(&buf8);
        std.mem.writeInt(i64, &buf8, self.z, .little);
        hasher.update(&buf8);

        var buf4: [4]u8 = undefined;
        std.mem.writeInt(i32, &buf4, self.rotor.s, .little);
        hasher.update(&buf4);
        std.mem.writeInt(i32, &buf4, self.rotor.b12, .little);
        hasher.update(&buf4);
        std.mem.writeInt(i32, &buf4, self.rotor.b23, .little);
        hasher.update(&buf4);
        std.mem.writeInt(i32, &buf4, self.rotor.b31, .little);
        hasher.update(&buf4);

        std.mem.writeInt(u64, &buf8, self.step_count, .little);
        hasher.update(&buf8);

        var digest: [32]u8 = undefined;
        hasher.final(&digest);
        return digest;
    }

    pub fn getChaoticDelayMs(self: *const StrangeAttractor) u64 {
        const abs_x = @abs(self.x);
        return 100 + (@as(u64, @intCast(abs_x)) % 100);
    }

    /// Read chaotic delay in ms using 3D rotor spin magnitude
    pub fn getRotorDelayMs(self: *const StrangeAttractor) u64 {
        const spin: u64 = @as(u64, @intCast(@abs(self.rotor.b12))) +
            @as(u64, @intCast(@abs(self.rotor.b23))) +
            @as(u64, @intCast(@abs(self.rotor.b31)));
        return 100 + (spin % 100);
    }
};

/// Deterministic Attractor Pacer for Continuous Inference & Speculative Sampling
/// Modulates dynamic temperature and phase-space repetition penalty vectors based on
/// Clifford strange attractor Lyapunov kinetic velocity and spatial phase proximity.
pub const PACER_HISTORY_CAP: usize = 256;

pub const AttractorPacer = struct {
    history_tokens: [PACER_HISTORY_CAP]u32 = [_]u32{0} ** PACER_HISTORY_CAP,
    history_phases: [PACER_HISTORY_CAP]i32 = [_]i32{0} ** PACER_HISTORY_CAP,
    history_len: usize = 0,
    last_dyn_temp: f32 = 0.70,
    last_lyapunov: u64 = 0,

    pub fn init() AttractorPacer {
        return .{};
    }

    /// Computes dynamic temperature modulated by Clifford Lyapunov kinetic velocity.
    /// Bounded in [0.15, 1.10]. High kinetic velocity expands temperature for chaotic exploration;
    /// low velocity contracts temperature for confident convergence.
    pub fn computeDynamicTemperature(lyapunov_velocity: u64, base_temp: f32) f32 {
        if (base_temp <= 0.0) return 0.0;
        const norm_v = @as(f32, @floatFromInt(lyapunov_velocity)) / @as(f32, @floatFromInt(FP_ONE));
        const factor = 0.5 + 0.5 * @min(2.0, norm_v);
        return @max(0.15, @min(1.10, base_temp * factor));
    }

    /// Modulates logits with dynamic temperature and phase-space proximity repetition penalties.
    /// Returns the modulated dynamic temperature.
    pub fn applyPacing(
        self: *AttractorPacer,
        logits: []f32,
        tokens: []const u32,
        current_phase_x: i64,
        lyapunov_velocity: u64,
        base_temp: f32,
    ) f32 {
        const dyn_temp = computeDynamicTemperature(lyapunov_velocity, base_temp);
        self.last_dyn_temp = dyn_temp;
        self.last_lyapunov = lyapunov_velocity;

        if (logits.len == 0 or tokens.len == 0) return dyn_temp;

        const cur_px = @as(i32, @truncate(@divTrunc(current_phase_x, 256)));
        const check_len = @min(tokens.len, @min(self.history_len, PACER_HISTORY_CAP));

        for (0..check_len) |idx| {
            const tok = tokens[tokens.len - 1 - idx];
            // Penalise each distinct token once (nearest occurrence), not once per repeat.
            if (std.mem.indexOfScalar(u32, tokens[tokens.len - idx ..], tok) != null) continue;
            if (tok < logits.len) {
                const hist_slot = if (self.history_len > idx) (self.history_len - 1 - idx) % PACER_HISTORY_CAP else 0;
                const hist_px = self.history_phases[hist_slot];
                const diff: i64 = @as(i64, cur_px) - @as(i64, hist_px);
                const phase_dist = @as(f32, @floatFromInt(@abs(diff))) / 256.0;
                // Proximity penalty: If emitted under a similar phase (< 0.5), amplify penalty to 1.35x
                const penalty: f32 = if (phase_dist < 0.5) 1.35 else 1.15;
                const v = logits[tok];
                if (v > 0) {
                    logits[tok] = v / penalty;
                } else {
                    logits[tok] = v * penalty;
                }
            }
        }

        return dyn_temp;
    }

    /// Records token and phase coordinate into history ring buffer
    pub fn recordToken(self: *AttractorPacer, token: u32, phase_x: i64) void {
        const slot = self.history_len % PACER_HISTORY_CAP;
        self.history_tokens[slot] = token;
        self.history_phases[slot] = @as(i32, @truncate(@divTrunc(phase_x, 256)));
        self.history_len += 1;
    }

    /// Resets history buffer
    pub fn reset(self: *AttractorPacer) void {
        self.history_len = 0;
        @memset(&self.history_tokens, 0);
        @memset(&self.history_phases, 0);
    }
};

pub const OrbitResult = struct {
    terminal_v: [4]i64,
    lyapunov_energy: u64,
    resonance_hash: [32]u8,
};

pub fn computeOrbit(attractor_seed: [32]u8, nonce: u64) OrbitResult {
    var v: [4]i64 = undefined;
    var seed_hasher = std.crypto.hash.sha2.Sha256.init(.{});
    seed_hasher.update("KAOS_POR_V1\x00\x00\x00\x00\x00");
    seed_hasher.update(&attractor_seed);
    var nonce_buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &nonce_buf, nonce, .little);
    seed_hasher.update(&nonce_buf);
    var seed: [32]u8 = undefined;
    seed_hasher.final(&seed);

    v[0] = @mod(std.mem.readInt(i64, seed[0..8], .little), FP_ONE * 2) - FP_ONE;
    v[1] = @mod(std.mem.readInt(i64, seed[8..16], .little), FP_ONE * 2) - FP_ONE;
    v[2] = @mod(std.mem.readInt(i64, seed[16..24], .little), FP_ONE * 2) - FP_ONE;
    v[3] = @mod(std.mem.readInt(i64, seed[24..32], .little), FP_ONE * 2) - FP_ONE;

    const a: i64 = -91750; // -1.4 * 65536
    const b: i64 = 104857; //  1.6 * 65536
    const c: i64 = 65536; //  1.0 * 65536
    const d: i64 = 45875; //  0.7 * 65536

    var lyapunov_energy: u64 = 0;

    var step_idx: usize = 0;
    while (step_idx < 128) : (step_idx += 1) {
        const prev_x = v[0];
        const prev_y = v[1];
        const prev_z = v[2];
        const prev_w = v[3];

        // 4D Clifford-Lattice Evolution (bounded in [-2.5 * FP_ONE, +2.5 * FP_ONE])
        const sin_ay = fixedSin(fixedMul(a, v[1]));
        const cos_ax = fixedCos(fixedMul(a, v[0]));
        const next_x = sin_ay + fixedMul(c, cos_ax);

        const sin_bx = fixedSin(fixedMul(b, v[0]));
        const cos_by = fixedCos(fixedMul(b, v[1]));
        const next_y = sin_bx + fixedMul(d, cos_by);

        // Z and W coupled into X and Y non-linear phase space
        const next_z = fixedSin(fixedMul(next_x, next_y)) + fixedCos(v[3]);
        const next_w = fixedSin(v[2]) + fixedCos(next_x + next_y);

        v[0] = next_x;
        v[1] = next_y;
        v[2] = next_z;
        v[3] = next_w;

        lyapunov_energy += @abs(next_x - prev_x) + @abs(next_y - prev_y) + @abs(next_z - prev_z) + @abs(next_w - prev_w);
    }

    var res_hasher = std.crypto.hash.sha2.Sha256.init(.{});
    res_hasher.update("KAOS_RESONANCE_V1");
    for (v) |coord| {
        var b8: [8]u8 = undefined;
        std.mem.writeInt(i64, &b8, coord, .little);
        res_hasher.update(&b8);
    }
    var energy_buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &energy_buf, lyapunov_energy, .little);
    res_hasher.update(&energy_buf);

    var resonance_hash: [32]u8 = undefined;
    res_hasher.final(&resonance_hash);

    return OrbitResult{
        .terminal_v = v,
        .lyapunov_energy = lyapunov_energy,
        .resonance_hash = resonance_hash,
    };
}

/// PoR v3 proof hash: SHA256("KAOS_POR_PROOF_V3" || resonance_hash || miner_pubkey ||
/// timestamp_ns as i128 LE || tx_root). Committing the timestamp and the body root means a
/// relay can neither re-stamp a solved key-block nor swap its transactions without redoing
/// the work.
pub fn porProofHash(resonance_hash: [32]u8, miner_pubkey: [32]u8, timestamp_ns: i128, tx_root: [32]u8) [32]u8 {
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update("KAOS_POR_PROOF_V3");
    hasher.update(&resonance_hash);
    hasher.update(&miner_pubkey);
    var ts_buf: [16]u8 = undefined;
    std.mem.writeInt(i128, &ts_buf, timestamp_ns, .little);
    hasher.update(&ts_buf);
    hasher.update(&tx_root);
    var out: [32]u8 = undefined;
    hasher.final(&out);
    return out;
}

pub fn verifyProofOfResonance(
    attractor_seed: [32]u8,
    nonce: u64,
    claimed_resonance_hash: [32]u8,
    miner_pubkey: [32]u8,
    timestamp_ns: i128,
    tx_root: [32]u8,
    target_difficulty: [32]u8,
) bool {
    const orbit = computeOrbit(attractor_seed, nonce);

    // 1. Verify claimed resonance hash matches exact orbit simulation
    if (!std.mem.eql(u8, &orbit.resonance_hash, &claimed_resonance_hash)) return false;

    // 2. Verify chaotic energy floor (rejects low-entropy / zero cycles)
    const min_energy = (128 * FP_ONE) / 4;
    if (orbit.lyapunov_energy < min_energy) return false;

    // 3. Verify Target Difficulty Inequality: porProofHash(resonance, pubkey, timestamp, tx_root) < target
    const final_hash = porProofHash(orbit.resonance_hash, miner_pubkey, timestamp_ns, tx_root);
    return std.mem.order(u8, &final_hash, &target_difficulty) == .lt;
}
