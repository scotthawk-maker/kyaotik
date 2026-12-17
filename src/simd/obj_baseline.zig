//! SIMD lab kernels compiled for the baseline tier (CPU model set in build.zig).
const k = @import("lab_kernels.zig");
comptime {
    @export(&k.matvecC, .{ .name = "kaos_simd_matvec_baseline" });
    @export(&k.matvecFastC, .{ .name = "kaos_simd_matvec_fast_baseline" });
    @export(&k.mixC, .{ .name = "kaos_simd_mix_baseline" });
    @export(&k.q8RowDot, .{ .name = "kaos_simd_q8rowdot_baseline" });
    @export(&k.q8Gemm, .{ .name = "kaos_simd_q8gemm_baseline" });
    @export(&k.q4kMatvecRange, .{ .name = "kaos_simd_q4k_matvec_baseline" });
    @export(&k.q6kMatvecRange, .{ .name = "kaos_simd_q6k_matvec_baseline" });
    @export(&k.q8RpGemm, .{ .name = "kaos_simd_q8rp_gemm_baseline" });
}
