const std = @import("std");
const gfx = @import("gfx.zig");

/// Clifford Strange Attractor
/// Equations:
///   x_{n+1} = sin(a * y_n) + c * cos(a * x_n)
///   y_{n+1} = sin(b * x_n) + d * cos(b * y_n)
pub const CliffordAttractor = struct {
    a: f64,
    b: f64,
    c: f64,
    d: f64,
    x: f64 = 0.1,
    y: f64 = 0.1,
    step_count: u64 = 0,

    /// Direct initialization with explicit parameters
    pub fn init(a: f64, b: f64, c: f64, d: f64, x0: f64, y0: f64) CliffordAttractor {
        return .{
            .a = a,
            .b = b,
            .c = c,
            .d = d,
            .x = if (x0 == 0.0) 0.1 else x0,
            .y = if (y0 == 0.0) 0.1 else y0,
            .step_count = 0,
        };
    }

    /// Classic Clifford chaotic regime
    pub fn initClassic() CliffordAttractor {
        return init(-1.4, 1.6, 1.0, 0.7, 0.1, 0.1);
    }

    /// Direct raw mapping from 32-byte PUF seed into [-3.0, 3.0]
    pub fn initRawSeed(seed: [32]u8) CliffordAttractor {
        const s0 = std.mem.readInt(u64, seed[0..8], .little);
        const s1 = std.mem.readInt(u64, seed[8..16], .little);
        const s2 = std.mem.readInt(u64, seed[16..24], .little);
        const s3 = std.mem.readInt(u64, seed[24..32], .little);

        const max_u64_f: f64 = 18446744073709551615.0;
        const norm0 = @as(f64, @floatFromInt(s0)) / max_u64_f;
        const norm1 = @as(f64, @floatFromInt(s1)) / max_u64_f;
        const norm2 = @as(f64, @floatFromInt(s2)) / max_u64_f;
        const norm3 = @as(f64, @floatFromInt(s3)) / max_u64_f;

        const a = -3.0 + norm0 * 6.0;
        const b = -3.0 + norm1 * 6.0;
        const c = -3.0 + norm2 * 6.0;
        const d = -3.0 + norm3 * 6.0;

        const x0 = (norm0 - 0.5) * 2.0;
        const y0 = (norm1 - 0.5) * 2.0;

        return init(a, b, c, d, x0, y0);
    }

    /// Deterministically derive parameters from 32-byte hardware PUF seed
    /// mapped into rich, bounded strange attractor regimes.
    pub fn initFromSeed(seed: [32]u8) CliffordAttractor {
        // Known rich chaotic attractor parameter archetypes
        const Archetype = struct { a: f64, b: f64, c: f64, d: f64 };
        const archetypes = [_]Archetype{
            .{ .a = -1.4, .b = 1.6, .c = 1.0, .d = 0.7 },
            .{ .a = 1.5, .b = -1.8, .c = 1.6, .d = 0.9 },
            .{ .a = -1.7, .b = 1.3, .c = -0.1, .d = -1.2 },
            .{ .a = -1.4, .b = 1.5, .c = 2.1, .d = 1.6 },
            .{ .a = 1.7, .b = 1.7, .c = 0.6, .d = 1.2 },
            .{ .a = -1.9, .b = -1.9, .c = -1.9, .d = -1.9 },
            .{ .a = -2.0, .b = -2.0, .c = -1.2, .d = 2.0 },
            .{ .a = -1.3, .b = -1.3, .c = -1.8, .d = -1.2 },
        };

        const s0 = std.mem.readInt(u64, seed[0..8], .little);
        const s1 = std.mem.readInt(u64, seed[8..16], .little);
        const s2 = std.mem.readInt(u64, seed[16..24], .little);
        const s3 = std.mem.readInt(u64, seed[24..32], .little);

        const archetype_idx = s0 % archetypes.len;
        const base = archetypes[archetype_idx];

        const max_u64_f: f64 = 18446744073709551615.0;
        const delta_scale: f64 = 0.15; // Controlled perturbation to preserve chaotic topology

        const norm1 = (@as(f64, @floatFromInt(s1)) / max_u64_f) - 0.5;
        const norm2 = (@as(f64, @floatFromInt(s2)) / max_u64_f) - 0.5;
        const norm3 = (@as(f64, @floatFromInt(s3)) / max_u64_f) - 0.5;
        const norm0 = (@as(f64, @floatFromInt(s0)) / max_u64_f) - 0.5;

        const a = base.a + (norm0 * delta_scale);
        const b = base.b + (norm1 * delta_scale);
        const c = base.c + (norm2 * delta_scale);
        const d = base.d + (norm3 * delta_scale);

        const x0 = norm0 * 2.0;
        const y0 = norm1 * 2.0;

        return init(a, b, c, d, x0, y0);
    }

    /// Single deterministic step of Clifford dynamics
    pub fn step(self: *CliffordAttractor) struct { x: f64, y: f64, velocity: f64 } {
        const next_x = @sin(self.a * self.y) + self.c * @cos(self.a * self.x);
        const next_y = @sin(self.b * self.x) + self.d * @cos(self.b * self.y);

        const dx = next_x - self.x;
        const dy = next_y - self.y;
        const velocity = @sqrt(dx * dx + dy * dy);

        self.x = next_x;
        self.y = next_y;
        self.step_count += 1;

        return .{ .x = next_x, .y = next_y, .velocity = velocity };
    }

    /// Warm up the attractor by discarding transient initial orbits
    pub fn warmup(self: *CliffordAttractor, steps: usize) void {
        var i: usize = 0;
        while (i < steps) : (i += 1) {
            _ = self.step();
        }
    }

    /// Render attractor point cloud onto framebuffer with dynamic glowing manifold color mapping
    pub fn renderManifold(
        self: *CliffordAttractor,
        fb: gfx.Framebuffer,
        iterations: usize,
    ) struct { points_drawn: usize, min_v: f64, max_v: f64 } {
        // Discard initial 2000 steps to ensure we are settled on the strange attractor manifold
        self.warmup(2000);

        const center_x: f64 = @as(f64, @floatFromInt(fb.width)) * 0.5;
        const center_y: f64 = @as(f64, @floatFromInt(fb.height)) * 0.5;

        // Auto-scale to comfortably fill 75% of screen height
        const target_span = @as(f64, @floatFromInt(fb.height)) * 0.38;
        const max_extent = @max(1.0 + @abs(self.c), 1.0 + @abs(self.d));
        const scale: f64 = target_span / max_extent;

        var points_drawn: usize = 0;
        var min_v: f64 = 1000.0;
        var max_v: f64 = 0.0;

        var i: usize = 0;
        while (i < iterations) : (i += 1) {
            const pt = self.step();
            if (pt.velocity < min_v) min_v = pt.velocity;
            if (pt.velocity > max_v) max_v = pt.velocity;

            const px_f = center_x + (pt.x * scale);
            const py_f = center_y + (pt.y * scale);

            const px: i32 = @intFromFloat(px_f);
            const py: i32 = @intFromFloat(py_f);

            // Dynamic velocity / curvature color mapping:
            // Low velocity (< 1.2): Matrix Cyan (#00E5FF)
            // Mid velocity (1.2 .. 2.2): Neon Magenta / Violet (#FF00D4 / #9D00FF)
            // High velocity (> 2.2): Electric Amber / Blazing Gold (#FFB800)
            const v = pt.velocity;
            var r_inc: u8 = 0;
            var g_inc: u8 = 0;
            var b_inc: u8 = 0;

            if (v < 1.2) {
                // Matrix Cyan with blue undertones
                const t = @max(0.0, @min(1.0, v / 1.2));
                r_inc = @intFromFloat(10.0 * (1.0 - t));
                g_inc = @intFromFloat(28.0 * (1.0 - t) + 15.0 * t);
                b_inc = @intFromFloat(35.0);
            } else if (v < 2.2) {
                // Transition from Cyan to Neon Magenta / Violet
                const t = (v - 1.2) / 1.0;
                r_inc = @intFromFloat(32.0 * t);
                g_inc = @intFromFloat(15.0 * (1.0 - t));
                b_inc = @intFromFloat(35.0 * (1.0 - t) + 28.0 * t);
            } else {
                // High velocity Electric Amber / Blazing Flare
                const t = @min(1.0, (v - 2.2) / 1.2);
                r_inc = @intFromFloat(32.0 * (1.0 - t) + 40.0 * t);
                g_inc = @intFromFloat(28.0 * t);
                b_inc = @intFromFloat(28.0 * (1.0 - t));
            }

            // Saturating additive accumulation: creates luminous neon manifold folds
            fb.drawPixelAdd(px, py, r_inc, g_inc, b_inc);
            points_drawn += 1;
        }

        return .{
            .points_drawn = points_drawn,
            .min_v = min_v,
            .max_v = max_v,
        };
    }
};
