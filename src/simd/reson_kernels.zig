//! ResonMath Core Kernels: Bare-metal multiplication-free and geometric primitives.
//! Designed for freestanding execution in Kyaotik Ring 0 (AMD Zen 4 AVX-512 native, with scalar fallback).
//!
//! Replaces legacy IEEE-754 floating-point matrix multiplications with:
//! 1. Dual-rail ternary bitwise popcount ({-1, 0, +1} via bitwise logic and vector popcounts).
//! 2. Multiplication-free ternary-weight * int8-activation linear operations (BitNet b1.58 style).
//! 3. Q16.16 Clifford geometric algebra rotor rotations (isomorphic to SO(3) rotations in integer math).

const std = @import("std");
const builtin = @import("builtin");

// ============================================================================
// 1. Dual-Rail Ternary Bitplane Representation
// ============================================================================

/// A 512-element ternary vector encoded as dual-rail bitplanes.
/// - Each weight/element w_i in {-1, 0, +1}.
/// - If w_i = +1: pos[i] = 1, neg[i] = 0
/// - If w_i = -1: pos[i] = 0, neg[i] = 1
/// - If w_i =  0: pos[i] = 0, neg[i] = 0
/// - (pos[i]=1, neg[i]=1) is forbidden and treated as 0 in masking.
pub const Bitplane512 = struct {
    pos: [8]u64 align(64),
    neg: [8]u64 align(64),

    pub const LEN: usize = 512;

    pub fn initEmpty() Bitplane512 {
        return .{
            .pos = [_]u64{0} ** 8,
            .neg = [_]u64{0} ** 8,
        };
    }

    /// Set element i (0 <= i < 512) to value (-1, 0, or +1).
    pub fn set(self: *Bitplane512, i: usize, val: i8) void {
        std.debug.assert(i < LEN);
        const word_idx = i / 64;
        const bit_idx: u6 = @intCast(i % 64);
        const mask = @as(u64, 1) << bit_idx;
        switch (val) {
            1 => {
                self.pos[word_idx] |= mask;
                self.neg[word_idx] &= ~mask;
            },
            -1 => {
                self.pos[word_idx] &= ~mask;
                self.neg[word_idx] |= mask;
            },
            0 => {
                self.pos[word_idx] &= ~mask;
                self.neg[word_idx] &= ~mask;
            },
            else => unreachable,
        }
    }

    /// Get element i as an i8 (-1, 0, or +1).
    pub fn get(self: Bitplane512, i: usize) i8 {
        std.debug.assert(i < LEN);
        const word_idx = i / 64;
        const bit_idx: u6 = @intCast(i % 64);
        const mask = @as(u64, 1) << bit_idx;
        const p = (self.pos[word_idx] & mask) != 0;
        const n = (self.neg[word_idx] & mask) != 0;
        if (p and !n) return 1;
        if (!p and n) return -1;
        return 0;
    }

    /// Evaluates ternary dot product against another 512-bit bitplane using scalar popcount.
    pub inline fn dotScalar(self: Bitplane512, other: Bitplane512) i64 {
        return ternaryDotScalar(&self.pos, &self.neg, &other.pos, &other.neg);
    }

    /// Evaluates ternary dot product against another 512-bit bitplane using AVX-512 vector popcount.
    pub inline fn dotAvx512(self: Bitplane512, other: Bitplane512) i64 {
        return ternaryDotAvx512(&self.pos, &self.neg, &other.pos, &other.neg);
    }
};

// ============================================================================
// 2. Ternary Dot Product Kernels
// ============================================================================

/// Reference scalar dual-rail ternary dot product.
/// Evaluates Dot(A, B) = sum_{i=0..N-1} (A_i * B_i) in pure integer bitwise logic.
/// For each element:
///   +1 * +1 = +1  (A.pos & B.pos)
///   -1 * -1 = +1  (A.neg & B.neg)
///   +1 * -1 = -1  (A.pos & B.neg)
///   -1 * +1 = -1  (A.neg & B.pos)
/// All 0 interactions yield 0.
pub fn ternaryDotScalar(
    a_pos: []const u64,
    a_neg: []const u64,
    b_pos: []const u64,
    b_neg: []const u64,
) i64 {
    std.debug.assert(a_pos.len == a_neg.len);
    std.debug.assert(a_pos.len == b_pos.len);
    std.debug.assert(b_pos.len == b_neg.len);

    var pos_matches: u64 = 0;
    var neg_matches: u64 = 0;

    for (a_pos, a_neg, b_pos, b_neg) |ap, an, bp, bn| {
        // Enforce well-formed dual-rail: clear invalid bits where both pos and neg are 1
        const clean_ap = ap & ~an;
        const clean_an = an & ~ap;
        const clean_bp = bp & ~bn;
        const clean_bn = bn & ~bp;

        const m_pos = (clean_ap & clean_bp) | (clean_an & clean_bn);
        const m_neg = (clean_ap & clean_bn) | (clean_an & clean_bp);

        pos_matches += @popCount(m_pos);
        neg_matches += @popCount(m_neg);
    }

    return @as(i64, @intCast(pos_matches)) - @as(i64, @intCast(neg_matches));
}

/// AVX-512 / Vector-optimized dual-rail ternary dot product.
/// On AMD Zen 4 with AVX512_VPOPCNTDQ, processes 512 elements per iteration in parallel.
pub fn ternaryDotAvx512(
    a_pos: []const u64,
    a_neg: []const u64,
    b_pos: []const u64,
    b_neg: []const u64,
) i64 {
    std.debug.assert(a_pos.len == a_neg.len);
    std.debug.assert(a_pos.len == b_pos.len);
    std.debug.assert(b_pos.len == b_neg.len);
    std.debug.assert(a_pos.len % 8 == 0); // Must be multiple of 512 elements

    const V = @Vector(8, u64);
    var total_pos: u64 = 0;
    var total_neg: u64 = 0;

    var i: usize = 0;
    while (i < a_pos.len) : (i += 8) {
        const ap: V = a_pos[i..][0..8].*;
        const an: V = a_neg[i..][0..8].*;
        const bp: V = b_pos[i..][0..8].*;
        const bn: V = b_neg[i..][0..8].*;

        const clean_ap = ap & ~an;
        const clean_an = an & ~ap;
        const clean_bp = bp & ~bn;
        const clean_bn = bn & ~bp;

        const m_pos = (clean_ap & clean_bp) | (clean_an & clean_bn);
        const m_neg = (clean_ap & clean_bn) | (clean_an & clean_bp);

        // In Zig, @popCount on @Vector(8, u64) returns @Vector(8, u7).
        // Widen to @Vector(8, u64) to prevent u7 reduction overflow (> 127).
        const pc_pos: @Vector(8, u64) = @popCount(m_pos);
        const pc_neg: @Vector(8, u64) = @popCount(m_neg);

        total_pos += @reduce(.Add, pc_pos);
        total_neg += @reduce(.Add, pc_neg);
    }

    return @as(i64, @intCast(total_pos)) - @as(i64, @intCast(total_neg));
}

// ============================================================================
// 3. Multiplication-Free Ternary Weight * Int8 Activation Matvec
// ============================================================================

/// Multiplication-free matrix-vector product for BitNet b1.58 style inference.
/// y = W * x where W is ternary {-1, 0, +1} (dual-rail bitplanes) and x is int8.
/// Rows must be multiple of 1, cols must be multiple of 64.
pub fn ternaryInt8Matvec(
    w_pos: [*]const u64,
    w_neg: [*]const u64,
    x: [*]const i8,
    y: [*]i32,
    rows: usize,
    cols: usize,
) void {
    const words_per_row = cols / 64;
    for (0..rows) |r| {
        var row_acc: i32 = 0;
        const row_offset = r * words_per_row;
        for (0..words_per_row) |w_idx| {
            const p = w_pos[row_offset + w_idx];
            const n = w_neg[row_offset + w_idx];
            const act_offset = w_idx * 64;

            // Process 64 bytes using bitmask testing without multiplication
            var bit: u6 = 0;
            while (true) : (bit += 1) {
                const mask = @as(u64, 1) << bit;
                const val = @as(i32, x[act_offset + bit]);
                if ((p & mask) != 0) {
                    row_acc += val;
                } else if ((n & mask) != 0) {
                    row_acc -= val;
                }
                if (bit == 63) break;
            }
        }
        y[r] = row_acc;
    }
}

// ============================================================================
// 4. Q16.16 Clifford Geometric Algebra (Rotor / Phase Accumulator)
// ============================================================================

/// Q16.16 fixed-point scaling factor: 1.0 = 65,536.
pub const Q16_SCALE: i32 = 65536;

pub inline fn q16Mul(a: i32, b: i32) i32 {
    const wide: i64 = @as(i64, a) * @as(i64, b);
    return @intCast(@divTrunc(wide, Q16_SCALE));
}

/// A Rotor in 3D Euclidean Clifford Algebra Cl_{3,0}.
/// Even subalgebra (isomorphic to unit quaternions):
///   R = s + B_12 * e_12 + B_23 * e_23 + B_31 * e_31
/// where e_12^2 = e_23^2 = e_31^2 = -1, and e_12 * e_23 = -e_31.
pub const CliffordRotor3D = struct {
    s: i32, // Scalar component (Q16.16)
    b12: i32, // e12 bivector component (Q16.16)
    b23: i32, // e23 bivector component (Q16.16)
    b31: i32, // e31 bivector component (Q16.16)

    pub fn identity() CliffordRotor3D {
        return .{
            .s = Q16_SCALE,
            .b12 = 0,
            .b23 = 0,
            .b31 = 0,
        };
    }

    /// Geometric product of two rotors: R3 = R1 * R2
    pub fn mul(r1: CliffordRotor3D, r2: CliffordRotor3D) CliffordRotor3D {
        return .{
            .s = q16Mul(r1.s, r2.s) - q16Mul(r1.b12, r2.b12) - q16Mul(r1.b23, r2.b23) - q16Mul(r1.b31, r2.b31),
            .b12 = q16Mul(r1.s, r2.b12) + q16Mul(r1.b12, r2.s) - q16Mul(r1.b23, r2.b31) + q16Mul(r1.b31, r2.b23),
            .b23 = q16Mul(r1.s, r2.b23) + q16Mul(r1.b23, r2.s) - q16Mul(r1.b31, r2.b12) + q16Mul(r1.b12, r2.b31),
            .b31 = q16Mul(r1.s, r2.b31) + q16Mul(r1.b31, r2.s) - q16Mul(r1.b12, r2.b23) + q16Mul(r1.b23, r2.b12),
        };
    }

    /// Reversion (conjugate) of rotor: ~R = s - B12*e12 - B23*e23 - B31*e31
    pub fn reverse(self: CliffordRotor3D) CliffordRotor3D {
        return .{
            .s = self.s,
            .b12 = -self.b12,
            .b23 = -self.b23,
            .b31 = -self.b31,
        };
    }

    /// Squared norm in Q16.16: ||R||^2 = s^2 + b12^2 + b23^2 + b31^2
    pub fn normSquared(self: CliffordRotor3D) i32 {
        return q16Mul(self.s, self.s) + q16Mul(self.b12, self.b12) + q16Mul(self.b23, self.b23) + q16Mul(self.b31, self.b31);
    }

    /// Renormalize rotor in Q16.16 to prevent accumulation of numerical drift
    pub fn normalize(self: CliffordRotor3D) CliffordRotor3D {
        const n2 = self.normSquared();
        if (n2 <= 0) return identity();
        // Approximate 1/sqrt(n2) via integer fixed-point iteration
        // In Q16.16, if n2 is close to 65536, factor = (3*Q16_SCALE - n2) / 2
        const factor = @divTrunc(3 * Q16_SCALE - n2, 2);
        return .{
            .s = q16Mul(self.s, factor),
            .b12 = q16Mul(self.b12, factor),
            .b23 = q16Mul(self.b23, factor),
            .b31 = q16Mul(self.b31, factor),
        };
    }

    /// Rotate a 3D vector v = (x, y, z) by rotor: v' = R * v * ~R
    pub fn rotateVector(self: CliffordRotor3D, vx: i32, vy: i32, vz: i32) [3]i32 {
        // Using quaternion-style sandwich product formula in Q16.16:
        // v' = v + 2 * cross(b, cross(b, v) + s * v)
        // where b = (b23, b31, b12) corresponds to the dual vector of the bivectors
        const bx = self.b23;
        const by = self.b31;
        const bz = self.b12;

        // t = 2 * cross(b, v)
        const tx = 2 * (q16Mul(by, vz) - q16Mul(bz, vy));
        const ty = 2 * (q16Mul(bz, vx) - q16Mul(bx, vz));
        const tz = 2 * (q16Mul(bx, vy) - q16Mul(by, vx));

        // v' = v + s * t + cross(b, t)
        const rx = vx + q16Mul(self.s, tx) + (q16Mul(by, tz) - q16Mul(bz, ty));
        const ry = vy + q16Mul(self.s, ty) + (q16Mul(bz, tx) - q16Mul(bx, tz));
        const rz = vz + q16Mul(self.s, tz) + (q16Mul(bx, ty) - q16Mul(by, tx));

        return [3]i32{ rx, ry, rz };
    }
};
