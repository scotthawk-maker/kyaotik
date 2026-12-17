const std = @import("std");
const reson = @import("reson_kernels.zig");
const Bitplane512 = reson.Bitplane512;
const CliffordRotor3D = reson.CliffordRotor3D;

/// ============================================================================
/// 🧠 ResonMLP: Multiplication-Free Dual-Rail Ternary Neural Inference Network
/// ============================================================================
/// Fully hardware-accelerated 2-layer Multilayer Perceptron executing on AMD Zen 4
/// with zero floating-point arithmetic and zero hardware multiplier instructions.
///
/// Topology:
/// - Input Layer:  512 ternary features (128 bytes: Bitplane512)
/// - Hidden Layer: 512 neurons (512 x 512 ternary weights = 64 KiB)
/// - Activation:   Ternary threshold gating (+1 if z > theta, -1 if z < -theta, 0 else)
/// - Output Layer: 64 output classes (64 x 512 ternary weights = 8 KiB)
/// - Total Weight Footprint: 72 KiB (resides 100% inside CPU L2 cache)
/// ============================================================================
pub const HIDDEN_DIM: usize = 512;
pub const OUTPUT_DIM: usize = 64;
pub const DEFAULT_THRESHOLD: i32 = 16;

pub const ResonMlpOutput = struct {
    best_class: u8,
    max_logit: i32,
    logits: [OUTPUT_DIM]i32,
    hidden_density: u32,
};

/// Compresses 512 signed integer accumulators into a dual-rail Bitplane512.
pub fn thresholdToBitplane512(z: []const i32, threshold: i32) Bitplane512 {
    std.debug.assert(z.len >= HIDDEN_DIM);
    var out = Bitplane512.initEmpty();

    var w: usize = 0;
    while (w < 8) : (w += 1) {
        var pos_word: u64 = 0;
        var neg_word: u64 = 0;
        const base = w * 64;

        inline for (0..64) |b| {
            const val = z[base + b];
            const mask = @as(u64, 1) << @as(u6, @intCast(b));
            if (val > threshold) {
                pos_word |= mask;
            } else if (val < -threshold) {
                neg_word |= mask;
            }
        }

        out.pos[w] = pos_word;
        out.neg[w] = neg_word;
    }

    return out;
}

/// Evaluates full forward pass using reference scalar popcounts.
pub fn forwardScalar(
    input: Bitplane512,
    w1: []const Bitplane512,
    w2: []const Bitplane512,
    threshold: i32,
) ResonMlpOutput {
    std.debug.assert(w1.len >= HIDDEN_DIM);
    std.debug.assert(w2.len >= OUTPUT_DIM);

    // 1. Layer 1: Hidden projection (512 scalar dot products)
    var z_hidden: [HIDDEN_DIM]i32 = undefined;
    for (0..HIDDEN_DIM) |j| {
        z_hidden[j] = @intCast(w1[j].dotScalar(input));
    }

    // 2. Non-linear activation: Ternary threshold compression
    const hidden_bitplane = thresholdToBitplane512(&z_hidden, threshold);

    // Compute active hidden density
    var density: u32 = 0;
    for (hidden_bitplane.pos, hidden_bitplane.neg) |p, n| {
        density += @as(u32, @intCast(@popCount(p | n)));
    }

    // 3. Layer 2: Output projection (64 scalar dot products)
    var logits: [OUTPUT_DIM]i32 = undefined;
    var best_class: u8 = 0;
    var max_logit: i32 = std.math.minInt(i32);

    for (0..OUTPUT_DIM) |k| {
        const logit: i32 = @intCast(w2[k].dotScalar(hidden_bitplane));
        logits[k] = logit;
        if (logit > max_logit) {
            max_logit = logit;
            best_class = @intCast(k);
        }
    }

    return .{
        .best_class = best_class,
        .max_logit = max_logit,
        .logits = logits,
        .hidden_density = density,
    };
}

/// Evaluates full forward pass using hardware-accelerated AVX-512 vector popcounts.
pub fn forwardAvx512(
    input: Bitplane512,
    w1: []const Bitplane512,
    w2: []const Bitplane512,
    threshold: i32,
) ResonMlpOutput {
    std.debug.assert(w1.len >= HIDDEN_DIM);
    std.debug.assert(w2.len >= OUTPUT_DIM);

    // 1. Layer 1: Hidden projection (512 AVX-512 vector dot products)
    var z_hidden: [HIDDEN_DIM]i32 = undefined;
    for (0..HIDDEN_DIM) |j| {
        z_hidden[j] = @intCast(w1[j].dotAvx512(input));
    }

    // 2. Non-linear activation: Ternary threshold compression
    const hidden_bitplane = thresholdToBitplane512(&z_hidden, threshold);

    // Compute active hidden density
    var density: u32 = 0;
    for (hidden_bitplane.pos, hidden_bitplane.neg) |p, n| {
        density += @as(u32, @intCast(@popCount(p | n)));
    }

    // 3. Layer 2: Output projection (64 AVX-512 vector dot products)
    var logits: [OUTPUT_DIM]i32 = undefined;
    var best_class: u8 = 0;
    var max_logit: i32 = std.math.minInt(i32);

    for (0..OUTPUT_DIM) |k| {
        const logit: i32 = @intCast(w2[k].dotAvx512(hidden_bitplane));
        logits[k] = logit;
        if (logit > max_logit) {
            max_logit = logit;
            best_class = @intCast(k);
        }
    }

    return .{
        .best_class = best_class,
        .max_logit = max_logit,
        .logits = logits,
        .hidden_density = density,
    };
}

/// Standalone ResonMLP model container with preallocated weights.
pub const ResonMLP = struct {
    w1: [HIDDEN_DIM]Bitplane512,
    w2: [OUTPUT_DIM]Bitplane512,

    pub fn initDeterministic() ResonMLP {
        var self: ResonMLP = undefined;
        for (0..HIDDEN_DIM) |j| {
            var bp = Bitplane512.initEmpty();
            for (0..8) |w| {
                const seed = @as(u64, @intCast(j * 8 + w + 1));
                bp.pos[w] = seed *% 6364136223846793005 ^ 0xAAAAAAAAAAAAAAAA;
                bp.neg[w] = (seed *% 1442695040888963407 ^ 0x5555555555555555) & ~bp.pos[w];
            }
            self.w1[j] = bp;
        }
        for (0..OUTPUT_DIM) |k| {
            var bp = Bitplane512.initEmpty();
            for (0..8) |w| {
                const seed = @as(u64, @intCast(k * 8 + w + 1000));
                bp.pos[w] = seed *% 2862933555777941757 ^ 0x3333333333333333;
                bp.neg[w] = (seed *% 7046029254386353087 ^ 0xCCCCCCCCCCCCCCCC) & ~bp.pos[w];
            }
            self.w2[k] = bp;
        }
        return self;
    }

    pub fn forward(self: *const ResonMLP, input: Bitplane512, threshold: i32) ResonMlpOutput {
        return forwardAvx512(input, &self.w1, &self.w2, threshold);
    }
};
