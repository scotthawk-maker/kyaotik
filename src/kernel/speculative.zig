//! Speculative: Zero-IPC, Zero-Copy speculative drafting engine for Kyaotik.
//! Couples Tier-2 (Slot 1, Qwen 0.5B Drafter @ 42.3 tok/s) with Sovereign (Slot 5)
//! in physical DDR5 DRAM to break through the single-token memory bandwidth wall.

const std = @import("std");
const build_options = @import("build_options");
const llm = @import("llm.zig");
const tier2 = if (build_options.tier2) @import("tier2.zig") else struct {
    pub var ready: bool = false;
};
const sovereign = @import("sovereign.zig");
const cpuid = @import("cpuid.zig");
const synergy = @import("synergy.zig");

pub var draft_total: usize = 0;
pub var draft_accepted: usize = 0;
pub var last_tokens: usize = 0;
pub var last_ms: u64 = 0;
pub var last_tps: f64 = 0.0;
pub var last_acceptance_rate: f32 = 0.0;

pub const DRAFT_K = 4; // 4 candidate tokens drafted per cycle (4-way Zen 4 AVX-512)

pub fn isAvailable() bool {
    if (!build_options.tier2) return false;
    if (!tier2.ready or !sovereign.ready or sovereign.is_dgemma) return false;
    if (!std.mem.eql(u8, tier2.model.arch, sovereign.model.arch)) return false;
    const diff = @abs(@as(i64, @intCast(tier2.model.cfg.vocab)) - @as(i64, @intCast(sovereign.model.cfg.vocab)));
    return diff <= 512;
}

pub fn generate(
    prompt: []const u8,
    max_new: usize,
    temperature: f32,
    seed: u64,
    emit: *const fn ([]const u8) void,
    yield: *const fn () void,
) !void {
    if (!build_options.tier2) return error.NotLoaded; // comptime: the rest needs the real tier2 module
    if (!isAvailable()) return error.NotLoaded;
    const t0 = cpuid.CpuFeatures.getMonotonicMs();

    tier2.sess.reset();
    sovereign.sess.reset();

    var ids: [2048]u32 = undefined;
    var n: usize = 0;

    const add_bos_meta = if (sovereign.model.gguf) |g| g.getInt("tokenizer.ggml.add_bos_token") else null;
    const should_add_bos = if (add_bos_meta) |v| v == 1 else blk: {
        if (sovereign.model.cfg.is_qwen35) break :blk false;
        break :blk sovereign.model.cfg.rope_neox and sovereign.model.tokenizer.bos != null;
    };
    if (sovereign.model.tokenizer.bos != null and should_add_bos and !std.mem.startsWith(u8, prompt, "<|im_start|>") and !std.mem.startsWith(u8, prompt, "<|endoftext|>")) {
        ids[0] = sovereign.model.tokenizer.bos.?;
        n = 1;
    }
    n += sovereign.model.tokenizer.encode(prompt, ids[n..]);
    if (n == 0) return;

    llm.stop_requested = false;

    // Prefill: run prompt tokens on BOTH models
    for (ids[0..n], 0..) |tok, i| {
        if (llm.stop_requested) return;
        const want_logits = (i == n - 1);
        try tier2.runPass(tok, want_logits, yield);
        try sovereign.runPass(tok, want_logits, yield);
    }

    var rng = seed ^ 0x9E3779B97F4A7C15;
    var produced: usize = 0;
    var round_draft_total: usize = 0;
    var round_draft_accepted: usize = 0;

    while (produced < max_new) {
        if (llm.stop_requested) break;

        // 1. DRAFT PHASE: Generate K candidate tokens via Tier-2 (0.5B @ 42 tok/s)
        var draft_tokens: [DRAFT_K]u32 = undefined;
        var draft_count: usize = 0;

        for (0..DRAFT_K) |k| {
            if (llm.stop_requested) break;
            const dtok = llm.sample(tier2.sess.logits, temperature, &rng);
            draft_tokens[k] = dtok;
            draft_count += 1;
            if (tier2.model.tokenizer.isEndOfGeneration(dtok)) break;
            tier2.runPass(dtok, true, yield) catch break;
        }

        if (draft_count == 0) break;
        round_draft_total += draft_count;

        // 2. VERIFY PHASE: Sovereign verifies draft tokens via Batched GEMM (Single DRAM Pass)
        var diverged: bool = false;
        const target0 = llm.sample(sovereign.sess.logits, temperature, &rng);
        const dtok0 = draft_tokens[0];

        if (dtok0 != target0) {
            // Diverged on token 0: emit target0 and sync models
            diverged = true;
            produced += 1;

            var tb: [256]u8 = undefined;
            const w = sovereign.model.tokenizer.decodeToken(target0, &tb);
            if (w > 0) emit(tb[0..w]);

            if (sovereign.model.tokenizer.isEndOfGeneration(target0) or produced >= max_new) {
                last_tokens = produced;
                last_ms = cpuid.CpuFeatures.getMonotonicMs() -% t0;
                last_tps = if (last_ms > 0) @as(f64, @floatFromInt(produced)) * 1000.0 / @as(f64, @floatFromInt(last_ms)) else 0;
                draft_total += round_draft_total;
                draft_accepted += round_draft_accepted;
                last_acceptance_rate = if (round_draft_total > 0) @as(f32, @floatFromInt(round_draft_accepted)) / @as(f32, @floatFromInt(round_draft_total)) else 0;
                return;
            }

            sovereign.runPass(target0, true, yield) catch break;
            tier2.sess.pos = sovereign.sess.pos - 1;
            tier2.sess.phase = .idle;
            if (target0 < tier2.model.cfg.vocab) {
                tier2.runPass(target0, true, yield) catch break;
            } else {
                break;
            }
        } else {
            // Token 0 MATCHES! Emit it immediately
            round_draft_accepted += 1;
            produced += 1;

            var tb0: [256]u8 = undefined;
            const w0 = sovereign.model.tokenizer.decodeToken(dtok0, &tb0);
            if (w0 > 0) emit(tb0[0..w0]);

            if (sovereign.model.tokenizer.isEndOfGeneration(dtok0) or produced >= max_new) {
                last_tokens = produced;
                last_ms = cpuid.CpuFeatures.getMonotonicMs() -% t0;
                last_tps = if (last_ms > 0) @as(f64, @floatFromInt(produced)) * 1000.0 / @as(f64, @floatFromInt(last_ms)) else 0;
                draft_total += round_draft_total;
                draft_accepted += round_draft_accepted;
                last_acceptance_rate = if (round_draft_total > 0) @as(f32, @floatFromInt(round_draft_accepted)) / @as(f32, @floatFromInt(round_draft_total)) else 0;
                return;
            }

            if (draft_count == 1) {
                // Only 1 token was drafted
                sovereign.runPass(dtok0, true, yield) catch break;
            } else {
                // BATCHED VERIFICATION: Run all draft_count tokens in a SINGLE DRAM pass!
                const base_pos = sovereign.sess.pos;
                sovereign.runBatch(draft_tokens[0..draft_count], true, yield) catch break;
                const vocab = sovereign.model.cfg.vocab;

                var k: usize = 1;
                while (k < draft_count) : (k += 1) {
                    if (llm.stop_requested) break;
                    const cand_logits = sovereign.sess.batch_logits[(k - 1) * vocab .. k * vocab];
                    const target_k = llm.sample(cand_logits, temperature, &rng);
                    const dtok_k = draft_tokens[k];

                    if (dtok_k == target_k) {
                        // Match!
                        round_draft_accepted += 1;
                        produced += 1;

                        var tb: [256]u8 = undefined;
                        const w = sovereign.model.tokenizer.decodeToken(dtok_k, &tb);
                        if (w > 0) emit(tb[0..w]);

                        if (sovereign.model.tokenizer.isEndOfGeneration(dtok_k) or produced >= max_new) {
                            sovereign.sess.pos = base_pos + k + 1;
                            last_tokens = produced;
                            last_ms = cpuid.CpuFeatures.getMonotonicMs() -% t0;
                            last_tps = if (last_ms > 0) @as(f64, @floatFromInt(produced)) * 1000.0 / @as(f64, @floatFromInt(last_ms)) else 0;
                            draft_total += round_draft_total;
                            draft_accepted += round_draft_accepted;
                            last_acceptance_rate = if (round_draft_total > 0) @as(f32, @floatFromInt(round_draft_accepted)) / @as(f32, @floatFromInt(round_draft_total)) else 0;
                            return;
                        }
                    } else {
                        // Divergence at index k!
                        diverged = true;
                        produced += 1;

                        var tb: [256]u8 = undefined;
                        const w = sovereign.model.tokenizer.decodeToken(target_k, &tb);
                        if (w > 0) emit(tb[0..w]);

                        // Rewind Sovereign to base_pos + k (contains up to token k-1)
                        sovereign.sess.pos = base_pos + k;
                        if (sovereign.model.tokenizer.isEndOfGeneration(target_k) or produced >= max_new) {
                            last_tokens = produced;
                            last_ms = cpuid.CpuFeatures.getMonotonicMs() -% t0;
                            last_tps = if (last_ms > 0) @as(f64, @floatFromInt(produced)) * 1000.0 / @as(f64, @floatFromInt(last_ms)) else 0;
                            draft_total += round_draft_total;
                            draft_accepted += round_draft_accepted;
                            last_acceptance_rate = if (round_draft_total > 0) @as(f32, @floatFromInt(round_draft_accepted)) / @as(f32, @floatFromInt(round_draft_total)) else 0;
                            return;
                        }

                        sovereign.runPass(target_k, true, yield) catch break;
                        tier2.sess.pos = sovereign.sess.pos - 1;
                        tier2.sess.phase = .idle;
                        if (target_k < tier2.model.cfg.vocab) {
                            tier2.runPass(target_k, true, yield) catch break;
                        } else {
                            break;
                        }
                        break;
                    }
                }

                // BONUS TOKEN: If all draft tokens matched without divergence, sample free bonus token!
                if (!diverged and produced < max_new) {
                    const bonus_logits = sovereign.sess.batch_logits[(draft_count - 1) * vocab .. draft_count * vocab];
                    const bonus_tok = llm.sample(bonus_logits, temperature, &rng);
                    produced += 1;

                    var tb: [256]u8 = undefined;
                    const w = sovereign.model.tokenizer.decodeToken(bonus_tok, &tb);
                    if (w > 0) emit(tb[0..w]);

                    if (sovereign.model.tokenizer.isEndOfGeneration(bonus_tok) or produced >= max_new) {
                        last_tokens = produced;
                        last_ms = cpuid.CpuFeatures.getMonotonicMs() -% t0;
                        last_tps = if (last_ms > 0) @as(f64, @floatFromInt(produced)) * 1000.0 / @as(f64, @floatFromInt(last_ms)) else 0;
                        draft_total += round_draft_total;
                        draft_accepted += round_draft_accepted;
                        last_acceptance_rate = if (round_draft_total > 0) @as(f32, @floatFromInt(round_draft_accepted)) / @as(f32, @floatFromInt(round_draft_total)) else 0;
                        return;
                    }

                    sovereign.runPass(bonus_tok, true, yield) catch break;
                    if (bonus_tok < tier2.model.cfg.vocab) {
                        tier2.runPass(bonus_tok, true, yield) catch break;
                    } else {
                        break;
                    }
                }
            }
        }
    }

    last_tokens = produced;
    last_ms = cpuid.CpuFeatures.getMonotonicMs() -% t0;
    last_tps = if (last_ms > 0) @as(f64, @floatFromInt(produced)) * 1000.0 / @as(f64, @floatFromInt(last_ms)) else 0;
    draft_total += round_draft_total;
    draft_accepted += round_draft_accepted;
    last_acceptance_rate = if (round_draft_total > 0) @as(f32, @floatFromInt(round_draft_accepted)) / @as(f32, @floatFromInt(round_draft_total)) else 0;
}
