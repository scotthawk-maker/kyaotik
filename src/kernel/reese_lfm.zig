//! Reese: The Living Bare-Metal AI Architecture for Kyaotik
//! Integrates Liquid Foundation Model (LFM2) continuous-time dynamical operators,
//! in-situ Ring-0 synaptic plasticity, and the Clifford Strange Attractor.

const std = @import("std");
const attractor_mod = @import("strange_attractor.zig");
const cpuid = @import("cpuid.zig");
const reson = @import("../simd/reson_kernels.zig");
const reson_mlp = @import("../simd/reson_mlp.zig");

pub const REESE_VERSION = "0.1.0-alpha";
pub const REESE_IDENTITY = "Reese (Liquid Dynamical Substrate)";
/// The one default system prompt. tier2 caches its prefill, so every /v1 copy must be this constant.
pub const DEFAULT_SYSTEM_PROMPT = "You are Reese, an articulate systems engineer running natively in KaOS Ring-0 bare-metal on AMD Ryzen 9 7945HX. Follow the ASD-STE100 (Simplified Technical English) specification: write in active voice with clear, complete sentences under 25 words each. State one technical fact per sentence. Do not use slang, sentence fragments, or comma splices. When a [Live Web Search Grounding] block is provided, cite its exact headlines, model names, dates, and facts.";

/// LFM2 1.2B Architectural Hyperparameters
pub const LfmConfig = struct {
    n_layer: usize = 16,
    n_embd: usize = 2048,
    n_ffn: usize = 8192,
    n_head: usize = 32,
    n_vocab: usize = 65536,
    l_cache: usize = 3,
    context_len: usize = 128000,
};

pub const DEFAULT_CONFIG = LfmConfig{};

/// Ultra-compact 3-step short convolution state buffer.
/// At 16 layers x 3 steps x 2048 dims x 4 bytes = 393,216 bytes (~384 KB).
/// Completely fits inside hardware CPU L2 cache, eliminating KV cache RAM bloat!
pub const ShortConvState = struct {
    ring: [16][3][2048]f32,
    pos: [16]usize,

    pub fn init() ShortConvState {
        return .{
            .ring = [_][3][2048]f32{[_][2048]f32{[_]f32{0.0} ** 2048} ** 3} ** 16,
            .pos = [_]usize{0} ** 16,
        };
    }

    pub fn reset(self: *ShortConvState) void {
        @memset(std.mem.asBytes(&self.ring), 0);
        @memset(&self.pos, 0);
    }

    /// Pushes a new hidden state slice into layer's 3-step circular buffer
    pub fn push(self: *ShortConvState, layer: usize, x: []const f32) void {
        if (layer >= 16) return;
        const cur_pos = self.pos[layer];
        const next_pos = (cur_pos + 1) % 3;
        const copy_len = @min(x.len, 2048);
        @memcpy(self.ring[layer][next_pos][0..copy_len], x[0..copy_len]);
        self.pos[layer] = next_pos;
    }

    /// Continuous dynamical 1D convolution over the 3-step history:
    /// y[t] = k0 * x[t] + k1 * x[t-1] + k2 * x[t-2]
    pub fn convolve(
        self: *const ShortConvState,
        layer: usize,
        kernel: [3]f32,
        out: []f32,
    ) void {
        if (layer >= 16) return;
        const p = self.pos[layer];
        const p0 = p;
        const p1 = (p + 2) % 3;
        const p2 = (p + 1) % 3;

        const limit = @min(out.len, 2048);
        for (0..limit) |i| {
            out[i] = kernel[0] * self.ring[layer][p0][i] +
                kernel[1] * self.ring[layer][p1][i] +
                kernel[2] * self.ring[layer][p2][i];
        }
    }
};

/// Router columns (persisted ABI). Teacher names are labels from the offline forge pack.
pub const N_EXPERTS: usize = 8;
/// Slot 4 `local` answers with a deterministic Kyaotik tool (no LLM). Slot 5 `liquid` routes to LFM2.5 on CMP 100-210.
/// Slots 6..7 are spare columns so a new expert needs no membrane format change.
pub const EXPERT_NAMES = [N_EXPERTS][]const u8{ "qwen", "deepseek", "smollm2", "llama", "local", "liquid", "expert6", "expert7" };
pub const LOCAL: usize = 4;
pub const LIQUID: usize = 5;
/// Router hash buckets. ROUTER_DIM x N_EXPERTS x 4 bytes = 32 KiB, unchanged from v2.
pub const ROUTER_DIM: usize = 1024;

pub const Route = struct { expert: usize, probs: [N_EXPERTS]f32 };

pub fn expertIndex(name: []const u8) ?usize {
    if (std.ascii.eqlIgnoreCase("expert5", name)) return 5;
    if (std.ascii.eqlIgnoreCase("lfm", name)) return LIQUID;
    if (std.ascii.eqlIgnoreCase("builtin", name)) return LOCAL;
    for (EXPERT_NAMES, 0..) |n, i| {
        if (std.ascii.eqlIgnoreCase(n, name)) return i;
    }
    return null;
}

/// Hardware-aligned header for persistent Rank-4 plasticity storage
pub const PlasticDiskHeader = extern struct {
    magic: u32 = 0x504C4153, // "PLAS"
    version: u32 = 4, // v4: entity-span anchors; v1-v3 fact slots get cleared on load
    updates_count: u64 = 0,
    alpha: f32 = 0.05,
    checksum: u32 = 0,
    lyapunov_energy: u64 = 0,
    phase_x: i64 = 0,
    phase_y: i64 = 0,
    route_updates: u64 = 0,
    next_slot: u32 = 0, // FIFO eviction cursor over the RANK fact slots
    mu_count: u32 = 0, // positions averaged into `mu`; 0 = mu not set
    /// Per fact slot (RANK = 4): the question's entity as a contiguous token sequence (last 4 tokens,
    /// zero-terminated). A slot only fires when the prompt contains that exact sequence, so
    /// "X98" (X,9,8) does not open the "X99" (X,9,9) slot. All zero = no requirement.
    req_tokens: [4][4]u32 = [_][4]u32{[_]u32{0} ** 4} ** 4, // fills the header to 128 bytes
};

comptime {
    if (@sizeOf(PlasticDiskHeader) != 128) {
        @compileError(std.fmt.comptimePrint("PlasticDiskHeader must be exactly 128 bytes, got {d}", .{@sizeOf(PlasticDiskHeader)}));
    }
}

/// Rank-4 In-Situ Synaptic Plasticity Membrane.
/// Holds live learnable residual deltas in Ring-0 DRAM without modifying frozen base weights:
/// Each rank is one fact slot: A[:,s] is a unit key in centered final-layer space, B[s] its value.
/// Delta = alpha * sum_s gate_s(x) * B[s], gate_s = relu(cos(x - mu, A[:,s]) - theta) / (1 - theta)
pub const PlasticMembrane = extern struct {
    pub const RANK: usize = 4;
    pub const DIM: usize = 2048;
    pub const TOTAL_BYTES: usize = 32 * 4096; // 128 KB = 32 sectors of 4096 bytes

    header: PlasticDiskHeader = .{},
    a: [DIM][RANK]f32,
    b: [RANK][DIM]f32,
    /// Fleet router: hashed byte-trigram buckets x expert logits. Lives in the former pad,
    /// so v1 images (zero pad) load as an untrained router.
    router: [ROUTER_DIM][N_EXPERTS]f32,
    /// Mean final-layer state of the probe prompts. Keys are centered on it. Tied to the weights.
    mu: [DIM]f32,
    pad: [TOTAL_BYTES - 128 - (3 * 32768) - DIM * 4]u8 = [_]u8{0} ** (TOTAL_BYTES - 128 - (3 * 32768) - DIM * 4),

    pub fn init() PlasticMembrane {
        var m: PlasticMembrane = undefined;
        m.header = .{};
        @memset(std.mem.asBytes(&m.a), 0);
        @memset(std.mem.asBytes(&m.b), 0);
        @memset(std.mem.asBytes(&m.router), 0);
        @memset(&m.mu, 0);
        @memset(&m.pad, 0);
        return m;
    }

    /// Drops fact slots and mu (v1/v2 byte-Hebbian a/b, or a weight swap). Keeps the router.
    pub fn clearFacts(self: *PlasticMembrane) void {
        @memset(std.mem.asBytes(&self.a), 0);
        @memset(std.mem.asBytes(&self.b), 0);
        @memset(&self.mu, 0);
        self.header.updates_count = 0;
        self.header.next_slot = 0;
        self.header.mu_count = 0;
        self.header.req_tokens = @splat(.{ 0, 0, 0, 0 });
        self.header.version = 4;
    }

    /// Gate of a single unit key against state x (see struct doc).
    pub fn gateOf(self: *const PlasticMembrane, key: []const f32, x: []const f32) f32 {
        var dot: f32 = 0;
        var nn: f32 = 0;
        for (0..DIM) |d| {
            const c = x[d] - self.mu[d];
            dot += c * key[d];
            nn += c * c;
        }
        if (nn == 0) return 0;
        return @max(0, dot / @sqrt(nn) - gate_theta) / (1 - gate_theta);
    }

    /// Picks the slot for key `k` (normalizes `k` first) and Gram-Schmidts `k` against the other live keys.
    /// A live key with |cos| > 0.5 AND the same entity `span` is the same fact and gets overwritten;
    /// else FIFO. Questions sharing a template ("Reply in one word: what is the ...") have close keys,
    /// so the key alone cannot tell two facts apart.
    pub fn pickSlot(self: *const PlasticMembrane, k: []f32, span: []const u32) usize {
        var n0: f32 = 0;
        for (k[0..DIM]) |v| n0 += v * v;
        const inv0 = if (n0 > 0) 1 / @sqrt(n0) else 0;
        for (k[0..DIM]) |*v| v.* *= inv0;
        var slot: usize = self.header.next_slot % RANK;
        var best: f32 = 0.5;
        for (0..RANK) |s| {
            if (!std.mem.eql(u32, self.spanOf(s), span)) continue;
            var ov: f32 = 0;
            for (0..DIM) |d| ov += k[d] * self.a[d][s];
            if (@abs(ov) > best) {
                best = @abs(ov);
                slot = s;
            }
        }
        for (0..RANK) |s| {
            if (s == slot) continue;
            var ov: f32 = 0;
            for (0..DIM) |d| ov += k[d] * self.a[d][s];
            for (0..DIM) |d| k[d] -= ov * self.a[d][s];
        }
        var nn: f32 = 0;
        for (k[0..DIM]) |v| nn += v * v;
        const inv = if (nn > 0) 1 / @sqrt(nn) else 0;
        for (k[0..DIM]) |*v| v.* *= inv;
        return slot;
    }

    /// Stores fact (key, delta) in `slot`. forwardAdd then adds gate * delta.
    pub fn setSlot(self: *PlasticMembrane, slot: usize, key: []const f32, delta: []const f32) void {
        const fifo = slot == self.header.next_slot % RANK;
        for (0..DIM) |d| {
            self.a[d][slot] = key[d];
            self.b[slot][d] = delta[d] / self.header.alpha;
        }
        if (fifo) self.header.next_slot +%= 1;
        self.header.updates_count += 1;
    }

    pub fn clearSlot(self: *PlasticMembrane, slot: usize) void {
        for (0..DIM) |d| {
            self.a[d][slot] = 0;
            self.b[slot][d] = 0;
        }
        self.header.req_tokens[slot] = .{ 0, 0, 0, 0 };
    }

    /// Directly updates the synaptic delta vector b[slot] with external values
    pub fn updateSlotDelta(self: *PlasticMembrane, slot: usize, delta: []const f32) bool {
        if (slot >= RANK) return false;
        const copy_dim = @min(delta.len, DIM);
        var max_abs: f32 = 0.0;
        for (delta[0..copy_dim]) |v| {
            if (std.math.isFinite(v)) max_abs = @max(max_abs, @abs(v));
        }
        const threshold: f32 = max_abs * 0.01;
        for (0..copy_dim) |d| {
            self.b[slot][d] = if (std.math.isFinite(delta[d]) and @abs(delta[d]) >= threshold) delta[d] else 0.0;
        }
        self.header.updates_count += 1;
        return true;
    }

    /// Reads synaptic delta vector b[slot] into output buffer
    pub fn readSlotDelta(self: *const PlasticMembrane, slot: usize, out: []f32) bool {
        if (slot >= RANK) return false;
        const copy_dim = @min(out.len, DIM);
        for (0..copy_dim) |d| {
            out[d] = self.b[slot][d];
        }
        return true;
    }

    /// The slot's entity token sequence (zero-terminated in req_tokens).
    pub fn spanOf(self: *const PlasticMembrane, s: usize) []const u32 {
        const r = &self.header.req_tokens[s];
        return r[0 .. std.mem.indexOfScalar(u32, r, 0) orelse r.len];
    }

    /// slot_mask for a prompt: bit s set when the prompt contains slot s's entity sequence contiguously
    /// (an empty sequence always matches).
    pub fn maskFor(self: *const PlasticMembrane, ids: []const u32) u8 {
        var mask: u8 = 0;
        for (0..RANK) |s| {
            const span = self.spanOf(s);
            if (span.len == 0 or std.mem.indexOf(u32, ids, span) != null) mask |= @as(u8, 1) << @intCast(s);
        }
        return mask;
    }

    fn bucket(p: []const u8, i: usize) usize {
        var h: u32 = 2166136261;
        for (p[i..][0..3]) |c| h = (h ^ std.ascii.toLower(c)) *% 16777619;
        return h % ROUTER_DIM;
    }

    /// Softmax over expert logits. O(len), zero allocation, 32 KiB table stays in L2.
    pub fn route(self: *const PlasticMembrane, prompt: []const u8) Route {
        var r = Route{ .expert = 0, .probs = [_]f32{0} ** N_EXPERTS };
        if (prompt.len >= 3) {
            for (0..prompt.len - 2) |i| {
                for (&r.probs, self.router[bucket(prompt, i)]) |*s, w| s.* += w;
            }
            const norm = 1.0 / @sqrt(@as(f32, @floatFromInt(prompt.len - 2)));
            for (&r.probs) |*s| s.* *= norm;
        }
        const mx = std.mem.max(f32, &r.probs);
        var sum: f32 = 0;
        for (&r.probs) |*s| {
            s.* = @exp(s.* - mx);
            sum += s.*;
        }
        for (&r.probs, 0..) |*s, e| {
            s.* /= sum;
            if (s.* > r.probs[r.expert]) r.expert = e;
        }
        return r;
    }

    /// One softmax cross-entropy SGD step toward `expert`. weight < 0 pushes away (failure penalty).
    pub fn routeLearn(self: *PlasticMembrane, prompt: []const u8, expert: usize, weight: f32) Route {
        const before = self.route(prompt);
        if (prompt.len < 3 or expert >= N_EXPERTS) return before;
        const lr = 0.5 * weight / @sqrt(@as(f32, @floatFromInt(prompt.len - 2)));
        for (0..prompt.len - 2) |i| {
            for (&self.router[bucket(prompt, i)], before.probs, 0..) |*w, p, e| {
                w.* += lr * ((if (e == expert) @as(f32, 1) else 0) - p);
            }
        }
        self.header.route_updates += 1;
        return before;
    }

    /// Cosine-gated keyed residual: out += alpha * sum_s gate_s(x) * B[s]. x may alias out.
    pub fn forwardAdd(self: *const PlasticMembrane, x: []const f32, out: []f32) void {
        if (self.header.updates_count == 0 or x.len < DIM or out.len < DIM) return;
        var dots = [_]f32{0} ** RANK;
        var nn: f32 = 0;
        for (0..DIM) |d| {
            const c = x[d] - self.mu[d];
            nn += c * c;
            for (0..RANK) |s| dots[s] += c * self.a[d][s];
        }
        if (nn == 0) return;
        const inv = 1 / @sqrt(nn);
        for (0..RANK) |s| {
            if (slot_mask & (@as(u8, 1) << @intCast(s)) == 0) continue;
            const g = @max(0, dots[s] * inv - gate_theta) / (1 - gate_theta);
            if (g == 0) continue;
            const k = g * self.header.alpha;
            for (0..DIM) |d| out[d] += k * self.b[s][d];
        }
    }
};

/// Gate threshold on cos(x - mu, key). Calibration knob: raise if slots fire off-topic.
pub var gate_theta: f32 = 0.3;
/// Set by tier2 while it captures pre-membrane hidden states.
pub var bypass: bool = false;
/// Slots allowed to fire in the current generation (PlasticMembrane.maskFor of its prompt).
/// The final-layer state barely differs between "X98" and "X99", so the cosine gate alone
/// cannot separate near-miss entities; the required-token check does.
pub var slot_mask: u8 = 0xFF;

comptime {
    if (@sizeOf(PlasticMembrane) != 131072) {
        @compileError(std.fmt.comptimePrint("PlasticMembrane must be exactly 131072 bytes (32 4KB sectors), got {d}", .{@sizeOf(PlasticMembrane)}));
    }
}

/// Global Reese Engine State
pub const ReeseEngine = struct {
    cfg: LfmConfig = DEFAULT_CONFIG,
    attractor: attractor_mod.StrangeAttractor,
    attractor_origin: attractor_mod.StrangeAttractor, // restored per temperature-0 request (tier2.generate)
    conv_state: ShortConvState,
    plasticity: PlasticMembrane,

    ready: bool = false,
    status_msg: []const u8 = "uninitialized",
    model_bytes: usize = 0,
    tokens_generated: u64 = 0,
    reflexes_evaluated: u64 = 0,
    last_reflex_cycles: u64 = 0,
    last_reflex_class: u8 = 0,
    synaptic_updates: u64 = 0,
    last_phase_x: i64 = 0,
    last_phase_y: i64 = 0,
    last_phase_z: i64 = 0,
    last_rotor: attractor_mod.CliffordRotor3D = attractor_mod.CliffordRotor3D.identity(),
    last_lyapunov: u64 = 0,
    pacer: attractor_mod.AttractorPacer = .{},

    pub fn init() ReeseEngine {
        // Seed attractor with fixed initial phase or hardware entropy
        var initial_seed = [_]u8{0x42} ** 32;
        initial_seed[0] = 0x52; // 'R'
        initial_seed[1] = 0x65; // 'e'
        initial_seed[2] = 0x65; // 'e'
        initial_seed[3] = 0x73; // 's'
        initial_seed[4] = 0x65; // 'e'

        return .{
            .cfg = DEFAULT_CONFIG,
            .attractor = attractor_mod.StrangeAttractor.initFromSeed(initial_seed),
            .attractor_origin = attractor_mod.StrangeAttractor.initFromSeed(initial_seed),
            .conv_state = ShortConvState.init(),
            .plasticity = PlasticMembrane.init(),
            .ready = true,
            .status_msg = "ready (liquid-lfm dynamical engine online)",
            .last_phase_x = 0,
            .last_phase_y = 0,
            .last_phase_z = 0,
            .last_rotor = attractor_mod.CliffordRotor3D.identity(),
            .last_lyapunov = 0,
            .pacer = attractor_mod.AttractorPacer.init(),
        };
    }

    /// Steps the Clifford Strange Attractor and derives non-linear modulation factors:
    /// Returns: norm_x (-1.0..1.0), norm_y (-1.0..1.0), norm_z (-1.0..1.0), resonance scalar, and live rotor
    pub fn stepAttractor(self: *ReeseEngine) struct { x: f32, y: f32, z: f32, resonance: f32, rotor: attractor_mod.CliffordRotor3D } {
        self.attractor.step();
        self.last_phase_x = self.attractor.x;
        self.last_phase_y = self.attractor.y;
        self.last_phase_z = self.attractor.z;
        self.last_rotor = self.attractor.rotor;
        self.last_lyapunov = self.attractor.lyapunov_velocity;

        const fx = @as(f32, @floatFromInt(self.attractor.x)) / @as(f32, @floatFromInt(attractor_mod.FP_ONE));
        const fy = @as(f32, @floatFromInt(self.attractor.y)) / @as(f32, @floatFromInt(attractor_mod.FP_ONE));
        const fz = @as(f32, @floatFromInt(self.attractor.z)) / @as(f32, @floatFromInt(attractor_mod.FP_ONE));
        const resonance = 0.5 + 0.5 * (std.math.sin(fx * 3.14159) * std.math.cos(fy * 3.14159));

        return .{ .x = fx, .y = fy, .z = fz, .resonance = resonance, .rotor = self.attractor.rotor };
    }

    /// Explicitly step and return the geometric Clifford 3D rotor for spatial state-of-mind tracking
    pub fn stepAttractorRotor(self: *ReeseEngine) attractor_mod.CliffordRotor3D {
        const mod = self.stepAttractor();
        return mod.rotor;
    }

    /// Rotates a 3D mental embedding vector using Reese's current Clifford attractor orientation
    pub fn rotateMentalVector(self: *const ReeseEngine, vx: i32, vy: i32, vz: i32) [3]i32 {
        return self.attractor.rotateVector(vx, vy, vz);
    }

    /// Evaluates one token step through the continuous dynamical layer with Clifford modulation
    pub fn processStep(
        self: *ReeseEngine,
        layer: usize,
        input: []const f32,
        out: []f32,
    ) void {
        const mod = self.stepAttractor();

        // 1. Push input to 3-step short convolution circular buffer
        self.conv_state.push(layer, input);

        // 2. Modulate convolution filter kernel with Clifford attractor non-linear coordinates
        const kernel = [3]f32{
            0.50 + 0.10 * mod.x,
            0.35 + 0.05 * mod.y,
            0.15 + 0.05 * (mod.x * mod.y),
        };

        if (comptime @import("builtin").cpu.arch == .x86_64) {
            var mxcsr_save: u32 = 0;
            asm volatile ("stmxcsr (%[p])"
                :
                : [p] "r" (&mxcsr_save),
                : .{ .memory = true });
            var mxcsr_clean: u32 = mxcsr_save & ~@as(u32, 0x3F);
            asm volatile ("ldmxcsr (%[p])"
                :
                : [p] "r" (&mxcsr_clean),
                : .{ .memory = true });
        }

        // 3. Convolve over 3-step state history
        self.conv_state.convolve(layer, kernel, out);

        // 4. Inject in-situ plastic synaptic membrane delta
        self.plasticity.forwardAdd(input, out);

        if (comptime @import("builtin").cpu.arch == .x86_64) {
            var mxcsr_after: u32 = 0;
            asm volatile ("stmxcsr (%[p])"
                :
                : [p] "r" (&mxcsr_after),
                : .{ .memory = true });
            _ = mxcsr_after & 0x0D;
        }

        for (out) |*v| {
            if (!std.math.isFinite(v.*)) v.* = 0.0;
        }

        self.tokens_generated += 1;
    }

    pub fn updateSynapticSlot(self: *ReeseEngine, slot: usize, delta: []const f32) bool {
        const ok = self.plasticity.updateSlotDelta(slot, delta);
        if (ok) self.synaptic_updates = self.plasticity.header.updates_count;
        return ok;
    }

    pub fn readSynapticSlot(self: *const ReeseEngine, slot: usize, out: []f32) bool {
        return self.plasticity.readSlotDelta(slot, out);
    }

    /// Converts an incoming text stimulus into a 512-synapse ternary bitplane
    /// using high-velocity rolling character and n-gram hash projection.
    pub fn stimulusToBitplane512(prompt: []const u8) reson.Bitplane512 {
        var bp = reson.Bitplane512.initEmpty();
        if (prompt.len == 0) return bp;

        var h: u32 = 2166136261;
        for (prompt, 0..) |c, idx| {
            h = (h ^ @as(u32, c)) *% 16777619;
            const bit = @as(u9, @truncate(h % 512));
            const polarity: i2 = if ((idx % 2) == 0) 1 else -1;
            bp.set(bit, polarity);
        }

        // Rolling 3-gram hash injection
        if (prompt.len >= 3) {
            for (0..prompt.len - 2) |i| {
                var h3: u32 = 2166136261;
                for (prompt[i .. i + 3]) |c| h3 = (h3 ^ @as(u32, c)) *% 16777619;
                const bit = @as(u9, @truncate((h3 >> 5) % 512));
                bp.set(bit, 1);
            }
        }
        return bp;
    }

    pub const ReflexIntent = enum {
        instant_memory,
        tool_action,
        consensus_check,
        deep_think,
    };

    pub const ReflexResult = struct {
        best_class: u8,
        confidence: i32,
        intent: ReflexIntent,
        elapsed_cycles: u64,
        needs_research: bool = false,
        entity_len: u8 = 0,
        entity_buf: [48]u8 = [_]u8{0} ** 48,

        pub fn getEntity(self: *const ReflexResult) []const u8 {
            return self.entity_buf[0..self.entity_len];
        }
    };

    /// Detects whether the stimulus contains dynamic temporal cues or real-world entities
    /// that require autonomous online research rather than static offline parameters.
    pub fn probeEpistemicNeed(prompt: []const u8, out_entity: *[48]u8) ?u8 {
        if (prompt.len < 3) return null;

        var lower_buf: [2048]u8 = undefined;
        const start_scan = if (prompt.len > lower_buf.len) prompt.len - lower_buf.len else 0;
        const scan_slice = prompt[start_scan..];
        for (scan_slice, 0..) |c, i| {
            lower_buf[i] = std.ascii.toLower(c);
        }
        const scanned = lower_buf[0..scan_slice.len];

        // 1. Explicit Temporal / Live Research markers (excludes generic '?' and 'what is' so normal questions never block)
        const temporal_keywords = [_][]const u8{
            "current",
            "latest",
            "right now",
            "today",
            "tonight",
            "yesterday",
            "this morning",
            "this week",
            "this month",
            "recently",
            "newest",
            "any new ",
            "what's new",
            "whats new",
            "anything new",
            "new ai",
            "new model",
            "new llm",
            "new release",
            "new version",
            "in 2026",
            "price of",
            "status of",
            "news",
            "headline",
            "weather",
            "forecast",
            "happening",
            "score of",
            "who won",
            "check online",
            "go online",
            "search online",
            "search for",
            "look up",
            "research",
            "scrape",
            "http://",
            "https://",
            "subreddit",
            "reddit",
            "r/",
        };
        var has_temporal = false;
        for (temporal_keywords) |kw| {
            if (std.mem.indexOf(u8, scanned, kw) != null) {
                has_temporal = true;
                break;
            }
        }

        // Extract the specific topic/entity dynamically
        if (has_temporal) {
            var start: usize = 0;
            const prefixes = [_][]const u8{
                "ok have reese research the ",
                "ok have reese research ",
                "have reese research the ",
                "have reese research ",
                "research the subreddit ",
                "research the ",
                "research ",
                "check online for the ",
                "check online for ",
                "what is the latest status of ",
                "what is the latest on ",
                "what is the current price of ",
                "what is the price of ",
                "what happened with ",
                "what happened to ",
                "what are the ",
                "what is the ",
                "give give the ",
                "give me the ",
                "give the ",
                "tell me the ",
                "what is ",
                "what are ",
                "tell me about ",
                "who is ",
                "who won ",
                "status of ",
                "latest on ",
                "news on ",
                "news about ",
                "search for ",
                "look up ",
            };
            // First check if query references a subreddit (e.g. "r/zig", "r/localllama")
            if (std.mem.indexOf(u8, scanned, "r/")) |r_idx| {
                const sub_start = r_idx + 2;
                var sub_end = sub_start;
                while (sub_end < scanned.len and (std.ascii.isAlphanumeric(scanned[sub_end]) or scanned[sub_end] == '_' or scanned[sub_end] == '-')) {
                    sub_end += 1;
                }
                if (sub_end > sub_start) {
                    const sub_name = scanned[sub_start..sub_end];
                    var sub_query_buf: [128]u8 = undefined;
                    var extra_topic: []const u8 = "";
                    if (std.mem.indexOf(u8, scanned, "project") != null) {
                        extra_topic = " projects";
                    } else if (std.mem.indexOf(u8, scanned, "news") != null or std.mem.indexOf(u8, scanned, "update") != null) {
                        extra_topic = " news";
                    }
                    if (std.fmt.bufPrint(&sub_query_buf, "reddit {s}{s}", .{ sub_name, extra_topic }) catch null) |sq| {
                        const clen = @min(sq.len, out_entity.len);
                        @memcpy(out_entity[0..clen], sq[0..clen]);
                        return @as(u8, @intCast(clen));
                    }
                }
            }

            var matched_prefix = false;
            for (prefixes) |pfx| {
                if (std.mem.indexOf(u8, scanned, pfx)) |idx| {
                    start = idx + pfx.len;
                    matched_prefix = true;
                    break;
                }
            }
            if (matched_prefix) {
                var end = start;
                while (end < scan_slice.len) : (end += 1) {
                    const ch = scan_slice[end];
                    if (ch == '?' or ch == '!' or ch == '"' or ch == '}' or ch == ']' or ch == '\n' or ch == '\r') break;
                }
                while (end > start and (scan_slice[end - 1] == '.' or scan_slice[end - 1] == ' ' or scan_slice[end - 1] == '\t')) {
                    end -= 1;
                }
                var clean_topic = std.mem.trim(u8, scan_slice[start..end], " \t\r\n");
                if (std.mem.indexOf(u8, scanned[start..end], " and why ")) |and_idx| {
                    if (and_idx <= clean_topic.len) clean_topic = clean_topic[0..and_idx];
                } else if (std.mem.indexOf(u8, scanned[start..end], " and how ")) |and_idx| {
                    if (and_idx <= clean_topic.len) clean_topic = clean_topic[0..and_idx];
                }
                if (std.mem.endsWith(u8, clean_topic, " from today")) {
                    clean_topic = clean_topic[0 .. clean_topic.len - 11];
                } else if (std.mem.endsWith(u8, clean_topic, " today")) {
                    clean_topic = clean_topic[0 .. clean_topic.len - 6];
                } else if (std.mem.endsWith(u8, clean_topic, " right now")) {
                    clean_topic = clean_topic[0 .. clean_topic.len - 10];
                }
                clean_topic = std.mem.trim(u8, clean_topic, " \t\r\n");

                if (clean_topic.len > 0) {
                    const clen = @min(clean_topic.len, out_entity.len);
                    @memcpy(out_entity[0..clen], clean_topic[0..clen]);
                    return @as(u8, @intCast(clen));
                }
            }
            // Fallback: use the trimmed query itself if it's a direct question/sentence (not a raw JSON blob)
            if (scan_slice.len > 0 and scan_slice[0] != '{') {
                var end: usize = 0;
                while (end < scan_slice.len) : (end += 1) {
                    const ch = scan_slice[end];
                    if (ch == '?' or ch == '!' or ch == '"' or ch == '}' or ch == ']' or ch == '\n' or ch == '\r') break;
                }
                const direct_q = std.mem.trim(u8, scan_slice[0..end], " \t\r\n.");
                if (direct_q.len > 3) {
                    const clen = @min(direct_q.len, out_entity.len);
                    @memcpy(out_entity[0..clen], direct_q[0..clen]);
                    return @as(u8, @intCast(clen));
                }
            }
            const default_ent = "Live Research";
            const clen = @min(default_ent.len, out_entity.len);
            @memcpy(out_entity[0..clen], default_ent[0..clen]);
            return @as(u8, @intCast(clen));
        }

        return null;
    }

    /// Evaluates ResonMLP System-0 Reflex Gate in ~1.15 microseconds on AMD Zen 4 silicon
    pub fn evaluateReflex(self: *ReeseEngine, prompt: []const u8) ReflexResult {
        const t0 = cpuid.CpuFeatures.rdtsc();
        const bp = stimulusToBitplane512(prompt);

        const mlp = reson_mlp.ResonMLP.initDeterministic();
        const out = mlp.forward(bp, 16);

        var best_class: u8 = 0;
        var max_logit: i32 = -999999;
        var second_logit: i32 = -999999;

        for (out.logits, 0..) |logit, i| {
            if (logit > max_logit) {
                second_logit = max_logit;
                max_logit = logit;
                best_class = @as(u8, @truncate(i));
            } else if (logit > second_logit) {
                second_logit = logit;
            }
        }

        const t1 = cpuid.CpuFeatures.rdtsc();
        const cycles = if (t1 > t0) t1 - t0 else 0;

        self.reflexes_evaluated += 1;
        self.last_reflex_cycles = cycles;
        self.last_reflex_class = best_class;

        // Categorical intent map across the 64 output classes
        const intent: ReflexIntent = switch (best_class % 4) {
            0 => .instant_memory,
            1 => .tool_action,
            2 => .consensus_check,
            else => .deep_think,
        };

        var entity_buf: [48]u8 = [_]u8{0} ** 48;
        var entity_len: u8 = 0;
        var needs_research = false;

        if (probeEpistemicNeed(prompt, &entity_buf)) |elen| {
            entity_len = elen;
            needs_research = true;
        }

        return .{
            .best_class = best_class,
            .confidence = max_logit - second_logit,
            .intent = intent,
            .elapsed_cycles = cycles,
            .needs_research = needs_research,
            .entity_len = entity_len,
            .entity_buf = entity_buf,
        };
    }
};

pub var global_reese: ReeseEngine = undefined;
pub var reese_initialized: bool = false;

pub fn ensureInit() void {
    if (!reese_initialized) {
        global_reese = ReeseEngine.init();
        reese_initialized = true;
    }
}

pub fn writeStatus(w: *std.Io.Writer) void {
    ensureInit();
    const r = &global_reese;
    w.print("{{\"ready\":{},\"model\":\"{s}\",\"version\":\"{s}\",\"arch\":\"lfm2-continuous\",\"status\":\"{s}\",\"clifford\":{{\"phase_x\":{d},\"phase_y\":{d},\"phase_z\":{d},\"rotor\":{{\"s\":{d},\"b12\":{d},\"b23\":{d},\"b31\":{d}}},\"lyapunov_energy\":{d}}},\"short_conv\":{{\"layers\":{d},\"l_cache\":{d},\"state_bytes\":{d}}},\"plasticity\":{{\"rank\":4,\"membrane_bytes\":{d},\"synaptic_updates\":{d}}},\"reson_reflex\":{{\"evaluated\":{d},\"last_cycles\":{d},\"last_class\":{d}}},\"tokens_generated\":{d}}}", .{
        r.ready,
        REESE_IDENTITY,
        REESE_VERSION,
        r.status_msg,
        r.last_phase_x,
        r.last_phase_y,
        r.last_phase_z,
        r.last_rotor.s,
        r.last_rotor.b12,
        r.last_rotor.b23,
        r.last_rotor.b31,
        r.last_lyapunov,
        r.cfg.n_layer,
        r.cfg.l_cache,
        r.cfg.n_layer * r.cfg.l_cache * r.cfg.n_embd * @sizeOf(f32),
        @sizeOf(PlasticMembrane),
        r.synaptic_updates,
        r.reflexes_evaluated,
        r.last_reflex_cycles,
        r.last_reflex_class,
        r.tokens_generated,
    }) catch {};
}

pub fn stimulate(prompt: []const u8) struct { phase_x: i64, phase_y: i64, resonance: f32, tokens: u64, lyapunov: u64, dyn_temp: f32 } {
    ensureInit();
    var input = [_]f32{0.0} ** 2048;
    const len = @min(prompt.len, 2048);
    for (0..len) |i| {
        input[i] = @as(f32, @floatFromInt(prompt[i])) / 255.0;
    }
    var out: [2048]f32 = undefined;
    global_reese.processStep(0, &input, &out);
    const mod = global_reese.stepAttractor();
    const dyn_temp = attractor_mod.AttractorPacer.computeDynamicTemperature(global_reese.last_lyapunov, 0.70);
    return .{
        .phase_x = global_reese.last_phase_x,
        .phase_y = global_reese.last_phase_y,
        .resonance = mod.resonance,
        .tokens = global_reese.tokens_generated,
        .lyapunov = global_reese.last_lyapunov,
        .dyn_temp = dyn_temp,
    };
}

/// Evaluates Phase-Space Chaining & Clifford Attractor Token Energy Gating over a logit vector
pub fn sampleAttractor(
    logits: []f32,
    tokens: []const u32,
    base_temp: f32,
) struct {
    chosen_token: u32,
    dynamic_temp: f32,
    lyapunov_energy: u64,
    phase_x: i64,
    phase_y: i64,
    resonance: f32,
} {
    ensureInit();
    const mod = global_reese.stepAttractor();
    const dyn_temp = global_reese.pacer.applyPacing(
        logits,
        tokens,
        global_reese.last_phase_x,
        global_reese.last_lyapunov,
        base_temp,
    );

    // Argmax selection over paced logits
    var best_tok: u32 = 0;
    var best_score: f32 = -1e9;
    for (logits, 0..) |score, idx| {
        if (score > best_score) {
            best_score = score;
            best_tok = @as(u32, @intCast(idx));
        }
    }

    global_reese.pacer.recordToken(best_tok, global_reese.last_phase_x);

    return .{
        .chosen_token = best_tok,
        .dynamic_temp = dyn_temp,
        .lyapunov_energy = global_reese.last_lyapunov,
        .phase_x = global_reese.last_phase_x,
        .phase_y = global_reese.last_phase_y,
        .resonance = mod.resonance,
    };
}

/// Updates the rank-4 synaptic delta vector for the specified slot
pub fn updateSynapticSlot(slot: usize, delta: []const f32) bool {
    ensureInit();
    return global_reese.updateSynapticSlot(slot, delta);
}

/// Reads the rank-4 synaptic delta vector for the specified slot
pub fn readSynapticSlot(slot: usize, out: []f32) bool {
    ensureInit();
    return global_reese.readSynapticSlot(slot, out);
}

// ============================================================================
// Unit Tests: Verification of Reese Liquid ShortConv & Clifford Attractor Coupling
// ============================================================================

test "Reese ShortConvState 3-Step Circular Buffer & Convolve" {
    var state = ShortConvState.init();
    const x0 = [_]f32{ 1.0, 2.0, 3.0 };
    const x1 = [_]f32{ 4.0, 5.0, 6.0 };
    const x2 = [_]f32{ 7.0, 8.0, 9.0 };

    state.push(0, &x0);
    state.push(0, &x1);
    state.push(0, &x2);

    var out: [3]f32 = undefined;
    const kernel = [3]f32{ 1.0, 0.5, 0.25 };
    state.convolve(0, kernel, &out);

    // out[0] = 1.0*7.0 + 0.5*4.0 + 0.25*1.0 = 7.0 + 2.0 + 0.25 = 9.25
    try std.testing.expectApproxEqAbs(@as(f32, 9.25), out[0], 0.01);
}

test "Reese Clifford Attractor Phase Step & Modulation" {
    var engine = ReeseEngine.init();
    const mod1 = engine.stepAttractor();
    const mod2 = engine.stepAttractor();

    // Verify non-zero chaotic trajectory coordinates
    try std.testing.expect(mod1.x != 0.0 or mod1.y != 0.0);
    try std.testing.expect(mod2.x != mod1.x or mod2.y != mod1.y);
    try std.testing.expect(mod1.resonance >= 0.0 and mod1.resonance <= 1.0);

    // Verify 3D Clifford rotor evolution & norm preservation
    const rotor = engine.stepAttractorRotor();
    try std.testing.expect(rotor.s != 0 or rotor.b12 != 0);
    const norm = rotor.normSquared();
    // In Q16.16, 1.0 is 65536
    try std.testing.expect(norm > 60000 and norm < 71000);

    // Test 3D mental embedding vector rotation
    const rot_v = engine.rotateMentalVector(1000, 0, 0);
    try std.testing.expect(rot_v[0] != 0 or rot_v[1] != 0 or rot_v[2] != 0);

    // Test ResonMLP System-0 Reflex Gate
    const reflex = engine.evaluateReflex("Check consensus and attestation");
    try std.testing.expect(reflex.best_class < 64);
    try std.testing.expectEqual(@as(u64, 1), engine.reflexes_evaluated);
    try std.testing.expect(!reflex.needs_research);

    // Test Epistemic Uncertainty & Autonomous Research Detector
    const reflex_starship = engine.evaluateReflex("What is the latest status of Starship Flight 7?");
    try std.testing.expect(reflex_starship.needs_research);
    try std.testing.expectEqualStrings("Starship Flight 7", reflex_starship.getEntity());

    // Subreddit research
    const reflex_reddit = engine.evaluateReflex("Research the subreddit r/zig");
    try std.testing.expect(reflex_reddit.needs_research);
    try std.testing.expectEqualStrings("reddit zig", reflex_reddit.getEntity());

    // Online search trigger
    const reflex_online = engine.evaluateReflex("Check online for the latest release of Zig");
    try std.testing.expect(reflex_online.needs_research);
    try std.testing.expectEqualStrings("latest release of Zig", reflex_online.getEntity());

    // Delimiter safety: raw JSON envelope must never leak into extracted search entity
    const reflex_json = engine.evaluateReflex("{\"model\":\"reese\",\"messages\":[{\"role\":\"user\",\"content\":\"What is the latest status of Starship Flight 7?\"}],\"max_tokens\":60}");
    try std.testing.expect(reflex_json.needs_research);
    try std.testing.expectEqualStrings("Starship Flight 7", reflex_json.getEntity());

    // Math query should NOT trigger research
    const reflex_math = engine.evaluateReflex("What is 123 * 456?");
    try std.testing.expect(!reflex_math.needs_research);

    // Identity query should NOT trigger research
    const reflex_id = engine.evaluateReflex("Who are you?");
    try std.testing.expect(!reflex_id.needs_research);

    // Coding task should NOT trigger research
    const reflex_code = engine.evaluateReflex("Write a function to reverse a string in Zig");
    try std.testing.expect(!reflex_code.needs_research);

    // Follow-up new AI models query MUST trigger research
    const reflex_models = engine.evaluateReflex("Any new AI models of interest");
    try std.testing.expect(reflex_models.needs_research);
    try std.testing.expectEqualStrings("Any new AI models of interest", reflex_models.getEntity());

    // Conversational prefix + latest news query MUST preserve "latest news on AI"
    const reflex_chat_news = engine.evaluateReflex("Interesting stuff. So let's see what is the latest news on AI");
    try std.testing.expect(reflex_chat_news.needs_research);
    try std.testing.expectEqualStrings("latest news on AI", reflex_chat_news.getEntity());
}
