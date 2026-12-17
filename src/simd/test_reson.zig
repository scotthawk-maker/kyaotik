//! Comprehensive Mathematical Property and Parity Tests for ResonMath Primitives.

const std = @import("std");
const r = @import("reson_kernels.zig");

test "Bitplane512 basic set and get" {
    var bp = r.Bitplane512.initEmpty();

    try std.testing.expectEqual(@as(i8, 0), bp.get(0));
    try std.testing.expectEqual(@as(i8, 0), bp.get(63));
    try std.testing.expectEqual(@as(i8, 0), bp.get(511));

    bp.set(0, 1);
    bp.set(1, -1);
    bp.set(63, 1);
    bp.set(64, -1);
    bp.set(511, 1);

    try std.testing.expectEqual(@as(i8, 1), bp.get(0));
    try std.testing.expectEqual(@as(i8, -1), bp.get(1));
    try std.testing.expectEqual(@as(i8, 1), bp.get(63));
    try std.testing.expectEqual(@as(i8, -1), bp.get(64));
    try std.testing.expectEqual(@as(i8, 1), bp.get(511));

    // Resetting to 0
    bp.set(0, 0);
    try std.testing.expectEqual(@as(i8, 0), bp.get(0));
}

test "Ternary dot product: mathematical identities" {
    var a = r.Bitplane512.initEmpty();
    var b = r.Bitplane512.initEmpty();
    var zero = r.Bitplane512.initEmpty();

    // Populate a with known pattern
    a.set(0, 1);
    a.set(1, 1);
    a.set(2, -1);
    a.set(3, -1);
    a.set(4, 1); // 3 positive, 2 negative = 5 non-zero elements

    // Nullification: A . 0 == 0
    const dot_zero = r.ternaryDotScalar(&a.pos, &a.neg, &zero.pos, &zero.neg);
    try std.testing.expectEqual(@as(i64, 0), dot_zero);

    // Self-reflection: A . A == sum(a_i^2) == 5
    const dot_self = r.ternaryDotScalar(&a.pos, &a.neg, &a.pos, &a.neg);
    try std.testing.expectEqual(@as(i64, 5), dot_self);

    // Inversion: A . (-A) == -5
    var neg_a = r.Bitplane512.initEmpty();
    for (0..512) |i| {
        neg_a.set(i, -a.get(i));
    }
    const dot_neg = r.ternaryDotScalar(&a.pos, &a.neg, &neg_a.pos, &neg_a.neg);
    try std.testing.expectEqual(@as(i64, -5), dot_neg);

    // Orthogonality: A . B where B has non-overlapping non-zeros
    b.set(10, 1);
    b.set(11, -1);
    const dot_ortho = r.ternaryDotScalar(&a.pos, &a.neg, &b.pos, &b.neg);
    try std.testing.expectEqual(@as(i64, 0), dot_ortho);
}

test "Ternary dot product: Vector vs Scalar parity across 10,000 random vectors" {
    var prng = std.Random.DefaultPrng.init(0x1337_2026_1025);
    const random = prng.random();

    var a_pos: [8]u64 = undefined;
    var a_neg: [8]u64 = undefined;
    var b_pos: [8]u64 = undefined;
    var b_neg: [8]u64 = undefined;

    for (0..10_000) |_| {
        for (0..8) |i| {
            a_pos[i] = random.int(u64);
            a_neg[i] = random.int(u64) & ~a_pos[i]; // Disjoint
            b_pos[i] = random.int(u64);
            b_neg[i] = random.int(u64) & ~b_pos[i]; // Disjoint
        }

        const res_scalar = r.ternaryDotScalar(&a_pos, &a_neg, &b_pos, &b_neg);
        const res_vector = r.ternaryDotAvx512(&a_pos, &a_neg, &b_pos, &b_neg);

        try std.testing.expectEqual(res_scalar, res_vector);
    }
}

test "Multiplication-free ternary * int8 matvec parity" {
    var prng = std.Random.DefaultPrng.init(0xCAFE_BABE_2026);
    const random = prng.random();

    const ROWS = 4;
    const COLS = 128; // 2 words per row
    var w_pos: [ROWS * 2]u64 = undefined;
    var w_neg: [ROWS * 2]u64 = undefined;
    var x: [COLS]i8 = undefined;
    var y_kernel: [ROWS]i32 = undefined;
    var y_ref: [ROWS]i32 = undefined;

    for (&w_pos) |*p| p.* = random.int(u64);
    for (&w_neg, 0..) |*n, idx| n.* = random.int(u64) & ~w_pos[idx];
    for (&x) |*v| v.* = @as(i8, @truncate(random.int(i16)));

    // Reference calculation
    for (0..ROWS) |row| {
        var acc: i32 = 0;
        for (0..COLS) |col| {
            const word_idx = row * 2 + (col / 64);
            const bit_idx: u6 = @intCast(col % 64);
            const mask = @as(u64, 1) << bit_idx;
            const p = (w_pos[word_idx] & mask) != 0;
            const n = (w_neg[word_idx] & mask) != 0;
            const w_val: i32 = if (p) 1 else if (n) -1 else 0;
            acc += w_val * @as(i32, x[col]);
        }
        y_ref[row] = acc;
    }

    r.ternaryInt8Matvec(&w_pos, &w_neg, &x, &y_kernel, ROWS, COLS);

    for (0..ROWS) |i| {
        try std.testing.expectEqual(y_ref[i], y_kernel[i]);
    }
}

test "Clifford Rotor 3D: identity and reversion" {
    const id = r.CliffordRotor3D.identity();
    try std.testing.expectEqual(r.Q16_SCALE, id.s);
    try std.testing.expectEqual(@as(i32, 0), id.b12);
    try std.testing.expectEqual(@as(i32, 0), id.b23);
    try std.testing.expectEqual(@as(i32, 0), id.b31);

    // Identity norm is 1.0 (Q16_SCALE)
    try std.testing.expectEqual(r.Q16_SCALE, id.normSquared());

    // Identity * Identity == Identity
    const id2 = id.mul(id);
    try std.testing.expectEqual(id.s, id2.s);

    // Vector rotation with identity leaves vector unchanged
    const v = [3]i32{ 10 * r.Q16_SCALE, -5 * r.Q16_SCALE, 3 * r.Q16_SCALE };
    const rotated = id.rotateVector(v[0], v[1], v[2]);
    try std.testing.expectEqual(v[0], rotated[0]);
    try std.testing.expectEqual(v[1], rotated[1]);
    try std.testing.expectEqual(v[2], rotated[2]);
}

test "Clifford Rotor 3D: 90-degree planar rotation in integer Q16.16" {
    // A 90-degree rotation in the e1-e2 plane around e3:
    // Angle theta = pi / 2
    // Half-angle = pi / 4
    // cos(pi/4) = 1/sqrt(2) approx 0.70710678 -> 46341 in Q16.16
    // sin(pi/4) = 1/sqrt(2) approx 0.70710678 -> 46341 in Q16.16
    // R = cos(pi/4) - b12 * sin(pi/4) = 46341 - 46341 * e12
    const cos_pi_4: i32 = 46341;
    const sin_pi_4: i32 = 46341;

    const r_90 = r.CliffordRotor3D{
        .s = cos_pi_4,
        .b12 = sin_pi_4,
        .b23 = 0,
        .b31 = 0,
    };

    // Vector v = (1.0, 0, 0)
    const vx = r.Q16_SCALE;
    const vy: i32 = 0;
    const vz: i32 = 0;

    const rotated = r_90.rotateVector(vx, vy, vz);

    // After +90 degree rotation in e1-e2 plane:
    // x' should be 0, y' should be +1.0 (Q16_SCALE = 65536)
    try std.testing.expect(@abs(rotated[0]) <= 2);
    try std.testing.expect(@abs(rotated[1] - r.Q16_SCALE) <= 2);
    try std.testing.expectEqual(@as(i32, 0), rotated[2]);
}

test "ResonMLP: Threshold compression into Bitplane512" {
    const mlp = @import("reson_mlp.zig");
    var z = [_]i32{0} ** mlp.HIDDEN_DIM;

    // Set sample threshold triggers
    z[0] = 20; // > 16 -> +1
    z[1] = -25; // < -16 -> -1
    z[2] = 10; // in [-16, 16] -> 0
    z[63] = 17; // > 16 -> +1
    z[64] = -100; // < -16 -> -1
    z[511] = 50; // > 16 -> +1

    const bp = mlp.thresholdToBitplane512(&z, 16);

    try std.testing.expectEqual(@as(i8, 1), bp.get(0));
    try std.testing.expectEqual(@as(i8, -1), bp.get(1));
    try std.testing.expectEqual(@as(i8, 0), bp.get(2));
    try std.testing.expectEqual(@as(i8, 1), bp.get(63));
    try std.testing.expectEqual(@as(i8, -1), bp.get(64));
    try std.testing.expectEqual(@as(i8, 1), bp.get(511));
}

test "ResonMLP: Scalar vs AVX-512 full forward pass bit-exact parity across 500 inputs" {
    const mlp = @import("reson_mlp.zig");
    var rng = std.Random.DefaultPrng.init(0x1337_BEEF);
    const random = rng.random();

    // Allocate synthetic weights
    var w1: [mlp.HIDDEN_DIM]r.Bitplane512 = undefined;
    for (&w1) |*w| {
        for (&w.pos) |*p| p.* = random.int(u64);
        for (&w.neg) |*n| n.* = random.int(u64);
        // Clear collision bits
        for (&w.pos, &w.neg) |*p, *n| {
            const overlap = p.* & n.*;
            p.* &= ~overlap;
            n.* &= ~overlap;
        }
    }

    var w2: [mlp.OUTPUT_DIM]r.Bitplane512 = undefined;
    for (&w2) |*w| {
        for (&w.pos) |*p| p.* = random.int(u64);
        for (&w.neg) |*n| n.* = random.int(u64);
        for (&w.pos, &w.neg) |*p, *n| {
            const overlap = p.* & n.*;
            p.* &= ~overlap;
            n.* &= ~overlap;
        }
    }

    // Run 500 forward passes comparing scalar against AVX-512
    for (0..500) |_| {
        var input = r.Bitplane512.initEmpty();
        for (&input.pos) |*p| p.* = random.int(u64);
        for (&input.neg) |*n| n.* = random.int(u64);
        for (&input.pos, &input.neg) |*p, *n| {
            const overlap = p.* & n.*;
            p.* &= ~overlap;
            n.* &= ~overlap;
        }

        const out_scalar = mlp.forwardScalar(input, &w1, &w2, 16);
        const out_avx = mlp.forwardAvx512(input, &w1, &w2, 16);

        try std.testing.expectEqual(out_scalar.best_class, out_avx.best_class);
        try std.testing.expectEqual(out_scalar.max_logit, out_avx.max_logit);
        try std.testing.expectEqual(out_scalar.hidden_density, out_avx.hidden_density);
        try std.testing.expectEqualSlices(i32, &out_scalar.logits, &out_avx.logits);
    }
}
