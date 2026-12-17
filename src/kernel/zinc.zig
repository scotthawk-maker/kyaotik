//! ZINC AI Engine Kernel Exports for Kyaotik
//! Harvested from ZINC (Zig INferenCe Engine) for bare-metal execution.
//! Provides zero-OS GGUF parsing, MoE Top-K routing,
//! row-by-row dequantization, and Transformer forward kernels.

pub const gguf = @import("zinc/gguf.zig");
pub const dequant = @import("zinc/dequant.zig");
pub const matvec = @import("zinc/matvec.zig");
pub const moe_gate = @import("zinc/moe_gate_topk.zig");
pub const flash_attn = @import("zinc/flash_attn.zig");
pub const rms_norm = @import("zinc/rms_norm.zig");
pub const rope = @import("zinc/rope.zig");
pub const swiglu = @import("zinc/swiglu.zig");
pub const pm4 = @import("zinc/pm4.zig");
