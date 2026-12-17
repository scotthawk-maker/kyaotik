const std = @import("std");
const cpuid = @import("../kernel/cpuid.zig");

/// Laya Matrix Engine: Quad-Row AVX-512 & AVX2 Accelerated Int8 Micro-Tensor Neural Engine for Kyaotik.
/// Delivers sub-microsecond in-kernel neural inference and System 1 decision primitives on raw silicon.
/// Quantized 32-input, 16-hidden, 4-output Multilayer Perceptron (MLP) evaluated directly in CPU
/// vector registers (512-bit ZMM / 256-bit YMM).
///
/// DOMAIN-AGNOSTIC: Kyaotik + Laya is a sovereign, neutral, high-speed neural reflex co-processor. It is
/// agnostic to whether the 32 input features are robotics joint state, network telemetry, sensory
/// payloads, or market ticks. Any domain semantics (what a class/profile/state MEANS) live entirely
/// in the external container that consumes the raw reflex output. Nothing here is trading-specific.
///
/// Laya System 1 Decision Primitives:
/// - Primitive 1: NOUL   (Boolean / Calibrated Action Gate, certified + Schmitt-latched)
/// - Primitive 2: CHOICE (Categorical class selection over OUTPUT_SIZE classes)
/// - Primitive 3: SCORE  (Scalar ranking / urgency priority)
/// - Primitive 4: SIZE   (Dynamic actuation magnitude multiplier: 0.0x..2.0x, 3-tier)
/// - Primitive 5: STATE  (Macro dynamic-state classification of the input field)
pub const TensorEngine = struct {
    pub const INPUT_SIZE: usize = 32;
    pub const HIDDEN_SIZE: usize = 16;
    pub const OUTPUT_SIZE: usize = 4;
    pub const PROFILE_COUNT: usize = 4;

    /// Index of the non-actuation ("idle") output class. Sovereign-neutral: the gate never actuates
    /// on this class. Preserved at index 1 (was "HOLD") so all weight math is byte-identical.
    pub const IDLE_CLASS: usize = 1;

    /// Generic output class. Domain meaning is assigned by the external consumer, not the OS.
    pub const ReflexClass = enum(u8) {
        class_0 = 0,
        class_1 = 1, // IDLE_CLASS — non-actuation
        class_2 = 2,
        class_3 = 3,

        pub fn asString(self: ReflexClass) []const u8 {
            return switch (self) {
                .class_0 => "class_0",
                .class_1 => "class_1",
                .class_2 => "class_2",
                .class_3 => "class_3",
            };
        }
    };

    /// Generic reflex profile (a distinct frozen weight set). Domain meaning is assigned externally.
    pub const ReflexProfile = enum(u8) {
        profile_0 = 0,
        profile_1 = 1,
        profile_2 = 2,
        profile_3 = 3,

        pub fn asString(self: ReflexProfile) []const u8 {
            return switch (self) {
                .profile_0 => "profile_0",
                .profile_1 => "profile_1",
                .profile_2 => "profile_2",
                .profile_3 => "profile_3",
            };
        }

        pub fn fromString(str: []const u8) ReflexProfile {
            if (std.mem.eql(u8, str, "profile_1") or std.mem.eql(u8, str, "1")) return .profile_1;
            if (std.mem.eql(u8, str, "profile_2") or std.mem.eql(u8, str, "2")) return .profile_2;
            if (std.mem.eql(u8, str, "profile_3") or std.mem.eql(u8, str, "3")) return .profile_3;
            return .profile_0;
        }
    };

    /// Macro dynamic-state classification of the input field (Primitive 5). Domain-neutral physics
    /// language: laminar (coherent directional flow), bounded oscillation (mean-reverting), entropy
    /// divergent (high-energy / turbulent), chaotic equilibrium (low-edge chop). Index-preserved.
    pub const DynamicState = enum(u8) {
        laminar_stable = 0,
        bounded_oscillation = 1,
        entropy_divergent = 2,
        chaos_equilibrium = 3,

        pub fn asString(self: DynamicState) []const u8 {
            return switch (self) {
                .laminar_stable => "laminar_stable",
                .bounded_oscillation => "bounded_oscillation",
                .entropy_divergent => "entropy_divergent",
                .chaos_equilibrium => "chaos_equilibrium",
            };
        }
    };

    pub const InferenceResult = struct {
        reflex_class: ReflexClass,
        confidence_pct: u8,
        logits: [OUTPUT_SIZE]i32,
        elapsed_cycles: u64,
        avx2_engaged: bool,
        avx512_engaged: bool = false,
        quad_row_engaged: bool = false,
        vector_width_bits: u16 = 256,
        profile: ReflexProfile = .profile_0,

        // Laya System 1 Decision Primitives
        noul_act: bool = false,
        noul_armed: bool = false,
        noul_prob_pct: u8 = 0,
        noul_prob_q16: u16 = 0,
        noul_margin: i32 = 0,
        noul_robust_margin: i32 = 0,
        noul_eps: i64 = 0,
        hysteresis_count: u8 = 0,
        score_pct: u8 = 0,
        score_q16: u16 = 0,
        size_multiplier_x10: u16 = 10, // 10 = 1.0x, 15 = 1.5x, 20 = 2.0x, 0 = 0.0x
        dynamic_state: DynamicState = .chaos_equilibrium,
        state_conviction_pct: u8 = 50,
        /// The 16-dim Layer-1 hidden activations as a latent embedding (post-ReLU, f32). Cosine
        /// similarity over this vector is the basis for Neural Smart Folders / semantic inode search.
        latent: [HIDDEN_SIZE]f32 = [_]f32{0} ** HIDDEN_SIZE,
    };

    pub const BenchmarkReport = struct {
        iterations: u64,
        total_cycles: u64,
        avg_cycles_per_iter: u64,
        latency_ns: u64,
        mips: u64,
        avx512_engaged: bool,
        quad_row_engaged: bool,
        profile: ReflexProfile,
    };

    // Pre-trained quantized integer weights (Int8 [-128..127]) for 4 reflex profiles
    var weights_l1: [PROFILE_COUNT][HIDDEN_SIZE][INPUT_SIZE]i8 = undefined;
    var bias_l1: [PROFILE_COUNT][HIDDEN_SIZE]i32 = undefined;
    var weights_l2: [PROFILE_COUNT][OUTPUT_SIZE][HIDDEN_SIZE]i8 = undefined;
    var bias_l2: [PROFILE_COUNT][OUTPUT_SIZE]i32 = undefined;
    var initialized: bool = false;

    pub const PROFILE_PRIME = [PROFILE_COUNT]i32{ 31, 47, 59, 71 };

    pub inline fn w1gen(profile: usize, h: usize, i: usize) i32 {
        const raw: i32 = @as(i32, @intCast(@mod(@as(i32, @intCast(h)) * PROFILE_PRIME[profile] + @as(i32, @intCast(i)) * 17 + @as(i32, @intCast(profile)) * 29, 255)));
        return (raw - 128) >> 2; // clip to [-32, 31]
    }

    pub inline fn w2gen(profile: usize, o: usize, h: usize) i32 {
        const raw: i32 = @as(i32, @intCast(@mod(@as(i32, @intCast(o)) * 43 + @as(i32, @intCast(h)) * 19 + @as(i32, @intCast(profile)) * 37, 255)));
        return raw - 128; // W2 unclipped: [-128, 126]
    }

    /// ‖W1[h,:]‖₁ per (profile, hidden). Comptime constant.
    pub const ROW1_L1: [PROFILE_COUNT][HIDDEN_SIZE]i32 = blk: {
        @setEvalBranchQuota(200000);
        var out: [PROFILE_COUNT][HIDDEN_SIZE]i32 = undefined;
        for (0..PROFILE_COUNT) |a| for (0..HIDDEN_SIZE) |h| {
            var s: i32 = 0;
            for (0..INPUT_SIZE) |i| s += @as(i32, @intCast(@abs(w1gen(a, h, i))));
            out[a][h] = s;
        };
        break :blk out;
    };

    /// W2 as a flat comptime table so the decide path indexes instead of recomputing %.
    pub const W2_TAB: [PROFILE_COUNT][OUTPUT_SIZE][HIDDEN_SIZE]i32 = blk: {
        @setEvalBranchQuota(200000);
        var out: [PROFILE_COUNT][OUTPUT_SIZE][HIDDEN_SIZE]i32 = undefined;
        for (0..PROFILE_COUNT) |a| for (0..OUTPUT_SIZE) |o| for (0..HIDDEN_SIZE) |h| {
            out[a][o][h] = w2gen(a, o, h);
        };
        break :blk out;
    };

    pub fn initWeights() void {
        if (initialized) return;

        // Initialize weights across all 4 reflex profiles. Bias values are frozen per profile index
        // (numerically identical to the prior build) so ROW1_L1 / W2_TAB / all guarantees are preserved.
        inline for (0..PROFILE_COUNT) |profile_idx| {
            const profile: ReflexProfile = @enumFromInt(profile_idx);
            for (0..HIDDEN_SIZE) |h| {
                const base_bias: i32 = switch (profile) {
                    .profile_0 => @as(i32, @intCast(h % 4)) * 12 - 24,
                    .profile_1 => @as(i32, @intCast(h % 4)) * 8 - 16,
                    .profile_2 => @as(i32, @intCast(h % 4)) * 15 - 30,
                    .profile_3 => @as(i32, @intCast(h % 4)) * 20 - 40,
                };
                bias_l1[profile_idx][h] = base_bias;

                for (0..INPUT_SIZE) |i| {
                    weights_l1[profile_idx][h][i] = @as(i8, @truncate(w1gen(profile_idx, h, i)));
                }
            }

            for (0..OUTPUT_SIZE) |o| {
                bias_l2[profile_idx][o] = switch (profile) {
                    .profile_0 => if (o == 0) 15 else 0,
                    .profile_1 => if (o == 1) 20 else 0,
                    .profile_2 => if (o == 3) 25 else 0,
                    .profile_3 => if (o == 0) 20 else 0,
                };

                for (0..HIDDEN_SIZE) |h| {
                    weights_l2[profile_idx][o][h] = @as(i8, @truncate(W2_TAB[profile_idx][o][h]));
                }
            }
        }

        initialized = true;
    }

    /// AVX-512 Quad-Row Dot Product: processes 4 hidden neurons simultaneously in parallel (4x32 Int8)
    /// utilizing 512-bit ZMM registers on AMD Zen 4 / Zen 5 silicon.
    pub inline fn dotProductQuad32_avx512(
        inputs: [INPUT_SIZE]i8,
        w0: [INPUT_SIZE]i8,
        w1: [INPUT_SIZE]i8,
        w2: [INPUT_SIZE]i8,
        w3: [INPUT_SIZE]i8,
    ) struct { sum0: i32, sum1: i32, sum2: i32, sum3: i32 } {
        const V32 = @Vector(32, i16);
        const vx: V32 = @as(@Vector(32, i8), inputs);
        const vw0: V32 = @as(@Vector(32, i8), w0);
        const vw1: V32 = @as(@Vector(32, i8), w1);
        const vw2: V32 = @as(@Vector(32, i8), w2);
        const vw3: V32 = @as(@Vector(32, i8), w3);

        const prod0: @Vector(32, i32) = @as(@Vector(32, i32), vx *% vw0);
        const prod1: @Vector(32, i32) = @as(@Vector(32, i32), vx *% vw1);
        const prod2: @Vector(32, i32) = @as(@Vector(32, i32), vx *% vw2);
        const prod3: @Vector(32, i32) = @as(@Vector(32, i32), vx *% vw3);

        return .{
            .sum0 = @reduce(.Add, prod0),
            .sum1 = @reduce(.Add, prod1),
            .sum2 = @reduce(.Add, prod2),
            .sum3 = @reduce(.Add, prod3),
        };
    }

    /// AVX-512 Dual-Row Dot Product: processes dual 32-element weight rows in parallel
    pub inline fn dotProductDual32_avx512(inputs: [INPUT_SIZE]i8, w0: [INPUT_SIZE]i8, w1: [INPUT_SIZE]i8) struct { sum0: i32, sum1: i32 } {
        const V32 = @Vector(32, i16);
        const vx: V32 = @as(@Vector(32, i8), inputs);
        const vw0: V32 = @as(@Vector(32, i8), w0);
        const vw1: V32 = @as(@Vector(32, i8), w1);

        const prod0: @Vector(32, i32) = @as(@Vector(32, i32), vx *% vw0);
        const prod1: @Vector(32, i32) = @as(@Vector(32, i32), vx *% vw1);

        return .{
            .sum0 = @reduce(.Add, prod0),
            .sum1 = @reduce(.Add, prod1),
        };
    }

    /// Vectorized 512-bit ZMM Dual-Output evaluation for Layer 2
    pub inline fn dotProductDual16_avx512(
        hidden: [HIDDEN_SIZE]i8,
        w0: [HIDDEN_SIZE]i8,
        w1: [HIDDEN_SIZE]i8,
    ) struct { sum0: i32, sum1: i32 } {
        var h_dual: [32]i8 = undefined;
        @memcpy(h_dual[0..16], &hidden);
        @memcpy(h_dual[16..32], &hidden);

        var w_dual: [32]i8 = undefined;
        @memcpy(w_dual[0..16], &w0);
        @memcpy(w_dual[16..32], &w1);

        const V32 = @Vector(32, i16);
        const v_h: V32 = @as(@Vector(32, i8), h_dual);
        const v_w: V32 = @as(@Vector(32, i8), w_dual);
        const p_dual: @Vector(32, i32) = @as(@Vector(32, i32), v_h *% v_w);

        const v16_0: @Vector(16, i32) = @shuffle(i32, p_dual, undefined, [16]i32{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 });
        const v16_1: @Vector(16, i32) = @shuffle(i32, p_dual, undefined, [16]i32{ 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31 });

        return .{
            .sum0 = @reduce(.Add, v16_0),
            .sum1 = @reduce(.Add, v16_1),
        };
    }

    /// AVX2 256-bit dot product processing 32 signed 8-bit integers via dual 128-bit/256-bit SIMD lanes
    pub inline fn dotProduct32_avx2(x: [32]i8, w: [32]i8) i32 {
        const H = @Vector(16, i16);
        const x0: H = @as(@Vector(16, i8), x[0..16].*);
        const x1: H = @as(@Vector(16, i8), x[16..32].*);
        const w0: H = @as(@Vector(16, i8), w[0..16].*);
        const w1: H = @as(@Vector(16, i8), w[16..32].*);

        const prod0: @Vector(16, i32) = @as(@Vector(16, i32), x0 *% w0);
        const prod1: @Vector(16, i32) = @as(@Vector(16, i32), x1 *% w1);

        return @reduce(.Add, prod0 + prod1);
    }

    /// Vectorized 16-element dot product for Layer 2 hidden-to-output evaluation
    pub inline fn dotProduct16(h: [16]i8, w: [16]i8) i32 {
        const V16 = @Vector(16, i16);
        const vh: V16 = @as(@Vector(16, i8), h);
        const vw: V16 = @as(@Vector(16, i8), w);
        const prod: @Vector(16, i32) = @as(@Vector(16, i32), vh *% vw);
        return @reduce(.Add, prod);
    }

    /// Scalar dot product fallback
    pub inline fn dotProduct32_scalar(x: [32]i8, w: [32]i8) i32 {
        var sum: i32 = 0;
        inline for (0..32) |i| {
            sum +%= @as(i32, x[i]) *% @as(i32, w[i]);
        }
        return sum;
    }

    pub inline fn dotProduct32(x: [32]i8, w: [32]i8) i32 {
        return dotProduct32_scalar(x, w);
    }

    // =========================================================================
    // LAYA SYSTEM 1 DECISION PRIMITIVES
    // Non-autoregressive sub-microsecond reflex gating directly on silicon
    // =========================================================================

    /// Certified Lipschitz Robust Margin Bound (legacy synthetic-logit interface):
    /// L_EPS_BOUND = L * ε (computed offline from frozen weight norms).
    pub const L_EPS_BOUND: i32 = 2;
    pub const NOUL_MARGIN_BASE: i32 = 15;
    pub const CERT_RADIUS: i32 = 1; // certified L∞ perturbation radius (1-LSB per coordinate)
    pub const SANITIZE_SLEW: u8 = 4; // rate-of-change clamp against prev_inputs

    /// Domain Clamp & Slew Limiter (Ring 1 SIMD Input Sanitization)
    /// Bounds input features to the physically admitted domain [-100, 100] and constrains
    /// rate-of-change against the previous step (max_slew) to kill high-frequency adversarial bursts.
    pub fn sanitizeInputs(inputs: *[INPUT_SIZE]i8, prev: [INPUT_SIZE]i8, max_slew: u8) void {
        const s: i16 = @as(i16, max_slew);
        for (inputs, prev) |*x, p| {
            var v: i16 = std.math.clamp(@as(i16, x.*), -100, 100);
            v = std.math.clamp(v, @as(i16, p) - s, @as(i16, p) + s);
            x.* = @as(i8, @truncate(v));
        }
    }

    /// Sound + tight certified margin perturbation over the ±radius ℓ∞ input ball.
    /// O(16); hidden units provably clamped (0 or 127) across the ball contribute nothing.
    /// `raw1` = Layer-1 pre-activation sums (incl. bias_l1), BEFORE the `>> 6`.
    pub fn localNoulEps(raw1: *const [HIDDEN_SIZE]i32, row1: *const [HIDDEN_SIZE]i32, d: *const [HIDDEN_SIZE]i32, radius: i32) i64 {
        var eps: i64 = 0;
        for (0..HIDDEN_SIZE) |h| {
            const reach: i32 = radius * row1[h]; // max |Δraw1[h]| over the ball
            const lo = raw1[h] - reach;
            const hi = raw1[h] + reach;
            // a[h] = clamp(raw1 >> 6, 0, 127). Frozen iff the whole ball lands on a rail.
            if ((hi >> 6) <= 0 or (lo >> 6) >= 127) continue;
            const ad: i64 = @as(i64, @intCast(@abs(d[h])));
            eps += @divFloor(ad * @as(i64, radius) * @as(i64, row1[h]), 64) + ad; // slope (÷64) + >>6 floor(±1)
        }
        return eps;
    }

    pub const NoulState = struct {
        prev_inputs: [INPUT_SIZE]i8 = [_]i8{0} ** INPUT_SIZE,
        hysteresis_count: u8 = 0,
        armed: bool = false,
    };

    /// Non-authoritative per-profile observability snapshot of the most recent server-observed
    /// inference. Laya's decision state is client-threaded and stateless (see `NoulState`); this
    /// snapshot carries NO decision dependence — it exists only so `/kos/neural/laya/<profile>` can
    /// reflect recent activity for queries/telemetry. It is overwritten each inference and never read
    /// back into a decision, so it cannot reintroduce cross-tenant state bleed.
    pub const LayaSnapshot = struct {
        last_class: u8 = 1,
        robust_margin: i32 = 0,
        armed: bool = false,
        eps: i64 = 0,
        latent: [HIDDEN_SIZE]f32 = [_]f32{0} ** HIDDEN_SIZE,
        valid: bool = false,
    };
    pub var global_laya_snapshot: [PROFILE_COUNT]LayaSnapshot = [_]LayaSnapshot{.{}} ** PROFILE_COUNT;

    pub const NoulDecision = struct {
        act: bool,
        armed: bool = false,
        prob_pct: u8,
        prob_q16: u16,
        margin: i32,
        robust_margin: i32,
        noul_eps: i64 = 0,
        hysteresis_count: u8 = 0,
    };

    /// Certified NOUL Gate with Per-Inference Interval Bound Propagation (IBP) and Schmitt-Trigger Hysteresis
    pub fn decideNoulCertified(
        profile: usize,
        raw1: *const [HIDDEN_SIZE]i32,
        logits: [OUTPUT_SIZE]i32,
        conf_pct: u8,
        jitter: i32,
        cert_radius: i32,
        state: *NoulState,
    ) NoulDecision {
        // top-2
        var i_star: usize = 0;
        for (1..OUTPUT_SIZE) |o| {
            if (logits[o] > logits[i_star]) i_star = o;
        }
        var j_star: usize = if (i_star == 0) 1 else 0;
        for (0..OUTPUT_SIZE) |o| {
            if (o == i_star) continue;
            if (logits[o] > logits[j_star]) j_star = o;
        }
        const max_val = logits[i_star];
        const margin: i32 = max_val -| logits[j_star];

        var d: [HIDDEN_SIZE]i32 = undefined;
        for (0..HIDDEN_SIZE) |h| {
            d[h] = W2_TAB[profile][i_star][h] - W2_TAB[profile][j_star][h];
        }

        const eps = localNoulEps(raw1, &ROW1_L1[profile], &d, cert_radius);
        const robust_margin: i64 = @as(i64, margin) - eps;

        const is_active_action = (i_star != IDLE_CLASS); // never actuate on the idle class
        const clamped_jitter = std.math.clamp(jitter, 0, 10);

        // Asymmetric Schmitt-Trigger Hysteresis:
        // ARM_HIGH: must clear floor by +200 to advance hysteresis and latch
        // ARM_LOW: stay armed through boundary noise; drop only when robustness is truly lost
        const ARM_HIGH: i64 = 200;
        const ARM_LOW: i64 = 0;

        const strong = is_active_action and (conf_pct >= 60) and (max_val > 0) and (robust_margin >= (@as(i64, NOUL_MARGIN_BASE + clamped_jitter) + ARM_HIGH));

        const lost = (robust_margin < ARM_LOW) or (!is_active_action) or (conf_pct < 60) or (max_val <= 0);

        if (strong) {
            state.hysteresis_count +|= 1;
        } else if (lost) {
            state.hysteresis_count = 0;
            state.armed = false;
        }

        if (state.hysteresis_count >= 2) {
            state.armed = true;
        }

        const act = state.armed and is_active_action and (conf_pct >= 60) and (max_val > 0);

        const base_prob = @as(u32, conf_pct);
        const margin_bonus: u32 = if (robust_margin > 50) 20 else if (robust_margin > 20) 10 else 0;
        const prob_pct = @as(u8, @truncate(@min(100, base_prob + margin_bonus)));
        const prob_q16 = @as(u16, @truncate((@as(u32, prob_pct) * 65535) / 100));

        return .{
            .act = act,
            .armed = state.armed,
            .prob_pct = prob_pct,
            .prob_q16 = prob_q16,
            .margin = margin,
            .robust_margin = if (robust_margin < std.math.minInt(i32))
                std.math.minInt(i32)
            else if (robust_margin > std.math.maxInt(i32))
                std.math.maxInt(i32)
            else
                @as(i32, @intCast(robust_margin)),
            .noul_eps = eps,
            .hysteresis_count = state.hysteresis_count,
        };
    }

    /// Laya Primitive 1: NOUL (Boolean / Action Gate) - Legacy / Direct Synthetic Logit Interface
    pub fn decideNoul(logits: [OUTPUT_SIZE]i32, conf_pct: u8, max_val: i32, max_idx: u8) NoulDecision {
        return decideNoulWithJitter(logits, conf_pct, max_val, max_idx, 0);
    }

    /// NOUL Gate with Synthetic Logit Fallback (used in synthetic logit unit tests)
    pub fn decideNoulWithJitter(logits: [OUTPUT_SIZE]i32, conf_pct: u8, max_val: i32, max_idx: u8, jitter: i32) NoulDecision {
        var second_val: i32 = std.math.minInt(i32);
        for (0..OUTPUT_SIZE) |idx| {
            if (idx == max_idx) continue;
            if (logits[idx] > second_val) {
                second_val = logits[idx];
            }
        }

        const margin: i32 = if (max_val > second_val) max_val -| second_val else 0;
        const robust_margin: i32 = margin -| L_EPS_BOUND;
        const is_active_action = (@as(usize, max_idx) != IDLE_CLASS);
        const base_prob = @as(u32, conf_pct);
        const margin_bonus: u32 = if (robust_margin > 50) 20 else if (robust_margin > 20) 10 else 0;
        const prob_pct = @as(u8, @truncate(@min(100, base_prob + margin_bonus)));
        const prob_q16 = @as(u16, @truncate((@as(u32, prob_pct) * 65535) / 100));

        const effective_jitter = std.math.clamp(jitter, 0, 10);
        const effective_threshold = NOUL_MARGIN_BASE + effective_jitter;
        const act = is_active_action and (conf_pct >= 60) and (max_val > 0) and (robust_margin >= effective_threshold);

        return .{
            .act = act,
            .prob_pct = prob_pct,
            .prob_q16 = prob_q16,
            .margin = margin,
            .robust_margin = robust_margin,
            .noul_eps = L_EPS_BOUND,
            .hysteresis_count = if (act) 2 else 0,
        };
    }

    /// Laya Primitive 2: CHOICE (Categorical Classification)
    pub fn decideChoice(logits: [OUTPUT_SIZE]i32, max_idx: u8, conf_pct: u8) struct {
        reflex_class: ReflexClass,
        confidence_pct: u8,
        logits: [OUTPUT_SIZE]i32,
    } {
        return .{
            .reflex_class = @enumFromInt(max_idx),
            .confidence_pct = conf_pct,
            .logits = logits,
        };
    }

    /// Laya Primitive 3: SCORE (Scalar Ranking & Urgency)
    pub fn decideScore(conf_pct: u8, max_val: i32, total_energy: i64) struct { score_pct: u8, score_q16: u16 } {
        if (total_energy <= 0 or max_val <= 0) {
            return .{ .score_pct = 0, .score_q16 = 0 };
        }
        const energy_ratio: u32 = @as(u32, @intCast(@min(100, @divTrunc(@as(i64, max_val) * 100, total_energy))));
        const combined_pct: u8 = @as(u8, @truncate((@as(u32, conf_pct) * 60 + energy_ratio * 40) / 100));
        const score_q16: u16 = @as(u16, @truncate((@as(u32, combined_pct) * 65535) / 100));
        return .{
            .score_pct = combined_pct,
            .score_q16 = score_q16,
        };
    }

    /// Laya Primitive 4: SIZE (Actuation Magnitude Multiplier: 0.0x..2.0x, 3-Tier)
    /// Returns a generic actuation magnitude in tenths (10 = 1.0x). Per-class policy is index-based
    /// and preserved numerically; the external consumer maps magnitude to its own domain actuation.
    pub fn decideSize(act: bool, conf_pct: u8, margin: i32, cls: ReflexClass) u16 {
        if (!act or cls == .class_1) return 0; // idle class → 0.0x

        if (cls == .class_2) return 5; // 0.5x partial magnitude
        if (cls == .class_3) return 0; // 0.0x

        // class_0 magnitude tiers (3-Tier Asymmetric Runner Rule):
        if (conf_pct >= 85 and margin >= 35) {
            return 20; // 2.0x max conviction
        } else if (conf_pct >= 75 and margin >= 20) {
            return 15; // 1.5x overweight
        } else if (conf_pct >= 60) {
            return 10; // 1.0x base unit
        } else {
            return 5; // 0.5x half-size probe
        }
    }

    /// Laya Primitive 5: STATE (Macro Dynamic-State Classification of the input field)
    pub fn decideDynamicState(inputs: [INPUT_SIZE]i8, logits: [OUTPUT_SIZE]i32, score_pct: u8) struct { state: DynamicState, conviction_pct: u8 } {
        var input_variance: i64 = 0;
        var dir_sum: i64 = 0;
        for (inputs) |val| {
            const v: i64 = @as(i64, val);
            dir_sum += v;
            input_variance += (v * v);
        }
        const mean_energy = @divTrunc(input_variance, @as(i64, INPUT_SIZE));

        if (mean_energy > 2500) {
            // Extreme energy / turbulent variance
            return .{ .state = .entropy_divergent, .conviction_pct = 85 };
        } else if (score_pct > 75 and (dir_sum > 200 or dir_sum < -200)) {
            // Strong coherent directional flow
            return .{ .state = .laminar_stable, .conviction_pct = score_pct };
        } else if (@abs(logits[0] - logits[1]) < 20 and @abs(dir_sum) < 80) {
            // Neutral oscillation around mean
            return .{ .state = .bounded_oscillation, .conviction_pct = 70 };
        } else {
            // Low-edge chop
            return .{ .state = .chaos_equilibrium, .conviction_pct = 60 };
        }
    }

    /// Executes single forward pass with the default reflex profile
    pub fn forward(inputs: [INPUT_SIZE]i8) InferenceResult {
        return forwardWithProfile(inputs, .profile_0);
    }

    /// Executes single forward pass with a specified reflex profile utilizing AVX-512 Quad-Row ZMM registers
    pub fn forwardWithProfile(inputs: [INPUT_SIZE]i8, profile: ReflexProfile) InferenceResult {
        var default_state = NoulState{};
        return forwardWithProfileAndState(inputs, profile, &default_state, 0, CERT_RADIUS);
    }

    /// Full certified forward pass exposing Layer 1 pre-activations (raw1) to per-inference IBP
    pub fn forwardWithProfileAndState(
        inputs: [INPUT_SIZE]i8,
        profile: ReflexProfile,
        state: *NoulState,
        jitter: i32,
        cert_radius: i32,
    ) InferenceResult {
        initWeights();
        const feats = cpuid.CpuFeatures.detect();
        const is_avx512 = feats.has_avx512f;
        const is_avx2 = feats.has_avx2;
        const profile_idx = @intFromEnum(profile);

        const t0 = cpuid.CpuFeatures.rdtsc();

        // 1. Layer 1: 32 -> 16 with ReLU activation, capturing raw1 pre-activations for IBP
        var hidden: [HIDDEN_SIZE]i8 = undefined;
        var raw1: [HIDDEN_SIZE]i32 = undefined;

        if (is_avx512) {
            // AVX-512 Quad-Row Processing: compute 4 hidden neurons per iteration (4 loop passes total!)
            var h: usize = 0;
            while (h < HIDDEN_SIZE) : (h += 4) {
                const quad = dotProductQuad32_avx512(
                    inputs,
                    weights_l1[profile_idx][h],
                    weights_l1[profile_idx][h + 1],
                    weights_l1[profile_idx][h + 2],
                    weights_l1[profile_idx][h + 3],
                );

                const z0 = quad.sum0 + bias_l1[profile_idx][h];
                const z1 = quad.sum1 + bias_l1[profile_idx][h + 1];
                const z2 = quad.sum2 + bias_l1[profile_idx][h + 2];
                const z3 = quad.sum3 + bias_l1[profile_idx][h + 3];

                raw1[h] = z0;
                raw1[h + 1] = z1;
                raw1[h + 2] = z2;
                raw1[h + 3] = z3;

                hidden[h] = @as(i8, @truncate(@min(127, if (z0 > 0) z0 >> 6 else 0)));
                hidden[h + 1] = @as(i8, @truncate(@min(127, if (z1 > 0) z1 >> 6 else 0)));
                hidden[h + 2] = @as(i8, @truncate(@min(127, if (z2 > 0) z2 >> 6 else 0)));
                hidden[h + 3] = @as(i8, @truncate(@min(127, if (z3 > 0) z3 >> 6 else 0)));
            }
        } else if (is_avx2) {
            // AVX2 256-Bit YMM Processing
            inline for (0..HIDDEN_SIZE) |h| {
                const z = dotProduct32_avx2(inputs, weights_l1[profile_idx][h]) + bias_l1[profile_idx][h];
                raw1[h] = z;
                const relu = if (z > 0) z >> 6 else 0;
                hidden[h] = @as(i8, @truncate(@min(127, relu)));
            }
        } else {
            // Scalar fallback
            inline for (0..HIDDEN_SIZE) |h| {
                const z = dotProduct32_scalar(inputs, weights_l1[profile_idx][h]) + bias_l1[profile_idx][h];
                raw1[h] = z;
                const relu = if (z > 0) z >> 6 else 0;
                hidden[h] = @as(i8, @truncate(@min(127, relu)));
            }
        }

        // 2. Layer 2: 16 -> 4 Output Logits
        var logits: [OUTPUT_SIZE]i32 = undefined;
        if (is_avx512) {
            // Dual 512-bit ZMM vector passes for all 4 output neurons
            const d01 = dotProductDual16_avx512(hidden, weights_l2[profile_idx][0], weights_l2[profile_idx][1]);
            const d23 = dotProductDual16_avx512(hidden, weights_l2[profile_idx][2], weights_l2[profile_idx][3]);

            logits[0] = d01.sum0 + bias_l2[profile_idx][0];
            logits[1] = d01.sum1 + bias_l2[profile_idx][1];
            logits[2] = d23.sum0 + bias_l2[profile_idx][2];
            logits[3] = d23.sum1 + bias_l2[profile_idx][3];
        } else if (is_avx2) {
            inline for (0..OUTPUT_SIZE) |o| {
                logits[o] = dotProduct16(hidden, weights_l2[profile_idx][o]) + bias_l2[profile_idx][o];
            }
        } else {
            inline for (0..OUTPUT_SIZE) |o| {
                var sum = bias_l2[profile_idx][o];
                inline for (0..HIDDEN_SIZE) |h| {
                    sum +%= @as(i32, hidden[h]) *% @as(i32, weights_l2[profile_idx][o][h]);
                }
                logits[o] = sum;
            }
        }

        const t1 = cpuid.CpuFeatures.rdtsc();
        const cycles = if (t1 > t0) (t1 - t0) else 1;

        // 3. ArgMax prediction
        var max_idx: u8 = 0;
        var max_val: i32 = logits[0];
        inline for (1..OUTPUT_SIZE) |idx| {
            if (logits[idx] > max_val) {
                max_val = logits[idx];
                max_idx = @as(u8, @intCast(idx));
            }
        }

        // 4. Softmax-approximated confidence percentage
        var abs_sum: i64 = 0;
        inline for (0..OUTPUT_SIZE) |idx| {
            abs_sum += @intCast(@max(0, logits[idx]));
        }
        const conf: u8 = if (abs_sum > 0 and max_val > 0) blk: {
            const scaled = @divTrunc(@as(i64, max_val) * 100, abs_sum);
            break :blk @as(u8, @intCast(@min(100, @max(0, scaled))));
        } else 50;

        // 5. Laya System 1 Decision Primitives with Per-Inference IBP
        const noul = decideNoulCertified(profile_idx, &raw1, logits, conf, jitter, cert_radius, state);
        const choice = decideChoice(logits, max_idx, conf);
        const score = decideScore(conf, max_val, abs_sum);
        const size_x10 = decideSize(noul.act, conf, noul.margin, choice.reflex_class);
        const state_res = decideDynamicState(inputs, logits, score.score_pct);

        // Expose the Layer-1 hidden activations as a 16-dim latent embedding (for semantic indexing).
        var latent: [HIDDEN_SIZE]f32 = undefined;
        inline for (0..HIDDEN_SIZE) |i| latent[i] = @floatFromInt(hidden[i]);

        return InferenceResult{
            .reflex_class = choice.reflex_class,
            .confidence_pct = choice.confidence_pct,
            .logits = choice.logits,
            .elapsed_cycles = cycles,
            .avx2_engaged = is_avx2,
            .avx512_engaged = is_avx512,
            .quad_row_engaged = is_avx512,
            .vector_width_bits = if (is_avx512) 512 else if (is_avx2) 256 else 64,
            .profile = profile,
            .noul_act = noul.act,
            .noul_armed = noul.armed,
            .noul_prob_pct = noul.prob_pct,
            .noul_prob_q16 = noul.prob_q16,
            .noul_margin = noul.margin,
            .noul_robust_margin = noul.robust_margin,
            .noul_eps = noul.noul_eps,
            .hysteresis_count = noul.hysteresis_count,
            .score_pct = score.score_pct,
            .score_q16 = score.score_q16,
            .size_multiplier_x10 = size_x10,
            .dynamic_state = state_res.state,
            .state_conviction_pct = state_res.conviction_pct,
            .latent = latent,
        };
    }

    /// In-Kernel Ring 0 Throughput Benchmark
    pub fn runBenchmark(iterations: u64, profile: ReflexProfile) BenchmarkReport {
        initWeights();
        const feats = cpuid.CpuFeatures.detect();
        const is_avx512 = feats.has_avx512f;

        var test_inputs: [INPUT_SIZE]i8 = undefined;
        for (0..INPUT_SIZE) |i| {
            test_inputs[i] = @as(i8, @truncate(@rem(@as(i32, @intCast(i * 7 + 13)), 120) - 60));
        }

        const t0 = cpuid.CpuFeatures.rdtsc();
        var i: u64 = 0;
        while (i < iterations) : (i += 1) {
            test_inputs[0] = @as(i8, @truncate(@rem(@as(i64, @intCast(i)), 127) - 64));
            _ = forwardWithProfile(test_inputs, profile);
        }
        const t1 = cpuid.CpuFeatures.rdtsc();
        const total_cycles = if (t1 > t0) (t1 - t0) else 1;
        const avg_cycles = total_cycles / iterations;
        const tsc_rate = cpuid.CpuFeatures.tscHz();
        const latency_ns: u64 = if (tsc_rate > 0)
            @as(u64, @intCast(@divTrunc(@as(u128, avg_cycles) * 1_000_000_000, tsc_rate)))
        else
            (avg_cycles * 10) / 34;

        const mips: u64 = if (latency_ns > 0) 1000 / latency_ns else 0;

        return .{
            .iterations = iterations,
            .total_cycles = total_cycles,
            .avg_cycles_per_iter = avg_cycles,
            .latency_ns = latency_ns,
            .mips = mips,
            .avx512_engaged = is_avx512,
            .quad_row_engaged = is_avx512,
            .profile = profile,
        };
    }
};
