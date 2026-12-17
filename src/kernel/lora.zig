//! Kyaotik Synaptic Fabric (KSF / KSA): Runtime LoRA Adapters for Tier-2
//! Computes y = W x + B (A x) in f32 for adapted tensors without modifying base weights W.

const std = @import("std");

pub const LoraPair = struct {
    a: []const f32, // [r, in]: r rows of in floats
    b: []const f32, // [out, r]: out rows of r floats (scale already folded into b)
    r: usize,
    in: usize,
    out: usize,
};

/// Computes for each of seq rows:
/// t = A x (r floats)
/// out += B t (out floats)
pub fn addLora(out: []f32, p: *const LoraPair, x: []const f32, seq: usize) void {
    if (p.r == 0 or p.in == 0 or p.out == 0) return;
    if (x.len < seq * p.in or out.len < seq * p.out) return;
    if (p.a.len < p.r * p.in or p.b.len < p.out * p.r) return;

    var t_buf: [512]f32 = undefined;
    if (p.r > t_buf.len) return;
    const t = t_buf[0..p.r];

    for (0..seq) |s| {
        const xs = x[s * p.in .. (s + 1) * p.in];
        const outs = out[s * p.out .. (s + 1) * p.out];

        // 1. t = A x (r floats)
        for (0..p.r) |i| {
            const row_a = p.a[i * p.in .. (i + 1) * p.in];
            var sum: f32 = 0.0;
            for (row_a, xs) |a_val, x_val| {
                sum += a_val * x_val;
            }
            t[i] = sum;
        }

        // 2. out += B t (out floats)
        for (0..p.out) |j| {
            const row_b = p.b[j * p.r .. (j + 1) * p.r];
            var sum: f32 = 0.0;
            for (row_b, t) |b_val, t_val| {
                sum += b_val * t_val;
            }
            outs[j] += sum;
        }
    }
}
