//! Discrete Masked Diffusion Sampler for Kyaotik Ring-0 Sovereign Unikernel.
//!
//! Provides bit-for-bit deterministic token denoising driven by the Clifford
//! Strange Attractor (Q16.16 fixed-point phase space), zero libc, and zero floats.
//! Supports AST-locked anchors for syntax-guaranteed WebMCP JSON-RPC completion.

const std = @import("std");
const strange_attractor = @import("strange_attractor.zig");

pub const FP_SHIFT: u6 = strange_attractor.FP_SHIFT;
pub const FP_ONE: i64 = strange_attractor.FP_ONE; // 65536

pub const DEFAULT_MASK_TOKEN_ID: u32 = 126336; // LLaDA discrete mask ID

/// Individual token slot on the diffusion canvas.
pub const CanvasToken = struct {
    token_id: u32,
    is_anchor: bool = false, // If true, fixed by prompt or AST schema; never re-masked
    is_masked: bool = true,
    confidence: i64 = 0, // Q16.16 confidence score
};

/// Fixed-point natural log approximation for x in (0, FP_ONE]
/// Returns Q16.16 value <= 0 (since ln(x) <= 0 for x <= 1).
pub fn fixedLn(x: i64) i64 {
    if (x <= 0) return -10 * FP_ONE; // Clamped floor
    if (x >= FP_ONE) return 0;

    // Fast polynomial / shift reduction: ln(x) = ln(m * 2^k) = ln(m) + k * ln(2)
    // ln(2) in Q16.16 is ~45426 (0.693147 * 65536)
    const FP_LN2: i64 = 45426;

    var val = x;
    var k: i64 = 0;
    while (val < (FP_ONE / 2)) {
        val <<= 1;
        k -= 1;
    }

    // Now val is in [FP_ONE/2, FP_ONE]. Use Chebyshev / polynomial:
    // For y = (val - FP_ONE) / (val + FP_ONE): ln((1+y)/(1-y)) ~ 2*(y + y^3/3)
    const num = val - FP_ONE;
    const den = val + FP_ONE;
    const y = @divTrunc(num * FP_ONE, den);
    const y2 = strange_attractor.fixedMul(y, y);
    const y3 = strange_attractor.fixedMul(y2, y);

    const term1 = 2 * y;
    const term2 = @divTrunc(2 * y3, 3);
    const ln_norm = term1 + term2;

    return ln_norm + (k * FP_LN2);
}

/// Computes deterministic Q16.16 Gumbel noise from a uniform pseudo-random u64 seed:
/// G = -ln(-ln(U)) where U in (0, 1)
pub fn deterministicGumbel(uniform_u64: u64) i64 {
    // Map u64 to (0, FP_ONE): clamp away from 0 and 1
    const raw = @as(i64, @intCast((uniform_u64 % 65534) + 1));
    const inner_ln = fixedLn(raw); // <= 0
    const neg_inner = -inner_ln; // >= 0

    // ln(neg_inner / FP_ONE)
    if (neg_inner <= 0) return 0;
    if (neg_inner < FP_ONE) {
        return -fixedLn(neg_inner);
    } else {
        // If neg_inner > FP_ONE, scale down
        const div = @divTrunc(neg_inner, FP_ONE);
        const rem = @mod(neg_inner, FP_ONE);
        const frac = FP_ONE + @divTrunc(rem, @max(div, 1));
        return -(-fixedLn(@divTrunc(FP_ONE * FP_ONE, frac)));
    }
}

/// Discrete Masked Diffusion Sampler.
/// Operates statically on bounded canvases up to MAX_CANVAS tokens.
pub fn DiscreteDiffusionSampler(comptime MAX_CANVAS: usize) type {
    return struct {
        const Self = @This();

        canvas: [MAX_CANVAS]CanvasToken = undefined,
        canvas_len: usize = 0,
        prompt_len: usize = 0,
        gen_len: usize = 0,

        steps_total: u16 = 16,
        step_current: u16 = 0,
        mask_token_id: u32 = DEFAULT_MASK_TOKEN_ID,
        temperature: i64 = 0, // Q16.16 (0 = greedy/deterministic, > 0 = chaotic perturbed)
        block_len: usize = 0, // 0 = whole canvas; else LLaDA semi-autoregressive blocks, left to right

        attractor: strange_attractor.StrangeAttractor,

        pub fn init(seed: [32]u8, mask_token_id: u32, steps: u16) Self {
            return .{
                .attractor = strange_attractor.StrangeAttractor.initFromSeed(seed),
                .mask_token_id = mask_token_id,
                .steps_total = if (steps == 0) 1 else steps,
                .step_current = 0,
                .canvas_len = 0,
                .prompt_len = 0,
                .gen_len = 0,
                .temperature = 0,
            };
        }

        /// Set immutable prompt tokens at the start of canvas
        pub fn setPrompt(self: *Self, prompt: []const u32) !void {
            if (prompt.len > MAX_CANVAS) return error.CanvasOverflow;
            for (prompt, 0..) |tok, i| {
                self.canvas[i] = .{
                    .token_id = tok,
                    .is_anchor = true,
                    .is_masked = false,
                    .confidence = FP_ONE,
                };
            }
            self.prompt_len = prompt.len;
            self.canvas_len = prompt.len;
        }

        /// Append masked generation slots to canvas
        pub fn setGenLength(self: *Self, gen_len: usize) !void {
            if (self.prompt_len + gen_len > MAX_CANVAS) return error.CanvasOverflow;
            const start = self.prompt_len;
            const end = start + gen_len;
            for (start..end) |i| {
                self.canvas[i] = .{
                    .token_id = self.mask_token_id,
                    .is_anchor = false,
                    .is_masked = true,
                    .confidence = 0,
                };
            }
            self.gen_len = gen_len;
            self.canvas_len = end;
        }

        /// LLaDA reference (generate.py): unmask left to right in blocks, steps split evenly per block.
        /// Call after setGenLength. Skipped when there are fewer steps than blocks.
        pub fn setBlockLen(self: *Self, bl: usize) void {
            if (bl == 0 or bl >= self.gen_len) return;
            const nb = (self.gen_len + bl - 1) / bl;
            if (self.steps_total < nb) return;
            self.block_len = bl;
            self.steps_total = @intCast((self.steps_total / nb) * nb);
        }

        /// Selection range: the block holding the first masked slot, or the whole canvas.
        fn activeRange(self: *const Self) [2]usize {
            if (self.block_len == 0) return .{ self.prompt_len, self.canvas_len };
            var p = self.prompt_len;
            while (p < self.canvas_len and !self.canvas[p].is_masked) p += 1;
            const lo = self.prompt_len + (p - self.prompt_len) / self.block_len * self.block_len;
            return .{ lo, @min(lo + self.block_len, self.canvas_len) };
        }

        /// Lock an AST schema anchor token into the generation canvas
        /// (e.g. JSON delimiters, commas, quotes).
        pub fn lockAnchor(self: *Self, rel_pos: usize, token_id: u32) !void {
            const abs_pos = self.prompt_len + rel_pos;
            if (abs_pos >= self.canvas_len) return error.OutOfBounds;
            self.canvas[abs_pos] = .{
                .token_id = token_id,
                .is_anchor = true,
                .is_masked = false,
                .confidence = FP_ONE,
            };
        }

        /// Returns number of tokens to transition at step `step_idx`
        pub fn numTransferTokens(self: *const Self, step_idx: u16) usize {
            if (step_idx >= self.steps_total) return 0;

            // Count currently remaining masked tokens
            const r = self.activeRange();
            var masked_count: usize = 0;
            for (self.canvas[r[0]..r[1]]) |tok| {
                if (tok.is_masked) masked_count += 1;
            }

            const remaining_steps = if (self.block_len == 0) self.steps_total - step_idx else blk: {
                const spb = self.steps_total / @as(u16, @intCast((self.gen_len + self.block_len - 1) / self.block_len));
                break :blk spb - step_idx % spb;
            };
            if (remaining_steps == 1) return masked_count; // Last step cleans up all remaining

            const base = masked_count / remaining_steps;
            const rem = masked_count % remaining_steps;
            return if (rem > 0) base + 1 else base;
        }

        /// Performs one diffusion denoising step.
        /// Given candidate predictions and confidence scores for each position,
        /// selects the top-K highest confidence masked tokens to unmask.
        pub fn step(
            self: *Self,
            predictions: []const u32,
            confidence_scores: []const i64,
        ) !usize {
            if (self.step_current >= self.steps_total) return 0;
            if (predictions.len < self.canvas_len or confidence_scores.len < self.canvas_len) {
                return error.InputLengthMismatch;
            }

            const k = self.numTransferTokens(self.step_current);
            if (k == 0) {
                self.step_current += 1;
                return 0;
            }

            // Step the Clifford Strange Attractor to harvest deterministic entropy
            self.attractor.step();
            const entropy = self.attractor.harvestEntropy();
            const entropy_u64 = std.mem.readInt(u64, entropy[0..8], .little);

            // Candidate ranking array for masked generation positions
            const Candidate = struct {
                abs_pos: usize,
                effective_score: i64,
                pred_token: u32,
            };

            var candidates: [MAX_CANVAS]Candidate = undefined;
            var num_candidates: usize = 0;

            const range = self.activeRange();
            for (range[0]..range[1]) |pos| {
                const tok = self.canvas[pos];
                if (tok.is_masked and !tok.is_anchor) {
                    var score = confidence_scores[pos];

                    // If temperature > 0, apply deterministic Clifford Gumbel perturbation
                    if (self.temperature > 0) {
                        const gumbel = deterministicGumbel(entropy_u64 ^ @as(u64, pos));
                        const perturbation = strange_attractor.fixedMul(self.temperature, gumbel);
                        score += perturbation;
                    }

                    candidates[num_candidates] = .{
                        .abs_pos = pos,
                        .effective_score = score,
                        .pred_token = predictions[pos],
                    };
                    num_candidates += 1;
                }
            }

            // Sort candidates by effective score descending (simple insertion sort for small K)
            var i: usize = 1;
            while (i < num_candidates) : (i += 1) {
                const cur = candidates[i];
                var j: usize = i;
                while (j > 0 and candidates[j - 1].effective_score < cur.effective_score) : (j -= 1) {
                    candidates[j] = candidates[j - 1];
                }
                candidates[j] = cur;
            }

            // Unmask the top-K highest confidence tokens
            const unmask_count = @min(k, num_candidates);
            for (0..unmask_count) |idx| {
                const cand = candidates[idx];
                self.canvas[cand.abs_pos].token_id = cand.pred_token;
                self.canvas[cand.abs_pos].is_masked = false;
                self.canvas[cand.abs_pos].confidence = cand.effective_score;
            }

            self.step_current += 1;
            return unmask_count;
        }

        pub fn isFinished(self: *const Self) bool {
            if (self.step_current >= self.steps_total) return true;
            for (self.canvas[self.prompt_len..self.canvas_len]) |tok| {
                if (tok.is_masked) return false;
            }
            return true;
        }

        /// Copies current canvas tokens into output slice
        pub fn getTokens(self: *const Self, out: []u32) usize {
            const count = @min(out.len, self.canvas_len);
            for (0..count) |i| {
                out[i] = self.canvas[i].token_id;
            }
            return count;
        }

        /// Count of unmasked tokens in the generation region
        pub fn unmaskedGenCount(self: *const Self) usize {
            var count: usize = 0;
            for (self.canvas[self.prompt_len..self.canvas_len]) |tok| {
                if (!tok.is_masked) count += 1;
            }
            return count;
        }
    };
}
