# SPEC — Epoch 75: Loom Invariant Checker + Unified Energy Substrate

**Author:** Claude (Principal) · **Implementer:** Antigravity · **Date:** 2026-10-02
**Inputs:** [EPOCH74_SOAK_REPORT.md](EPOCH74_SOAK_REPORT.md) (defects D1–D5, observations O1–O3)
**Normative reference model:** [`tools/organic_energy_ref.py`](../tools/organic_energy_ref.py). It is integer-exact and deterministic, and its 9 acceptance scenarios pass today (`python tools/organic_energy_ref.py` → exit 0). Where this document and the model disagree, the model wins; report the discrepancy.

---

## 0. Landing plan (one epoch, two commits, checker first)

| Commit | Content | Gate |
|---|---|---|
| **75a** | §1 invariant checker + minimal D1–D5 patches on the **current** model (§1.6) | Checker green on all existing tests + new negative tests; 324+ pass |
| **75b** | §2 energy substrate replaces decay/hyperfocus/chaos/stash/EWC/prune | Checker still green, unchanged except §1.7 deltas; Zig ports of S1–S9 pass |

Why checker first: in 75a it proves it catches the five real bugs; in 75b it guards the rewrite. Do **not** squash.

Out of scope this epoch: circadian pressure function, BFS event journal, tool-table refactor, Ring-3 workload eviction (critique items §1/§3, later epochs).

---

## 1. Invariant checker

### 1.1 API (`src/kernel/organic_invariants.zig`, new file, zero-heap)

```zig
pub const Violation = enum(u8) {
    none = 0,
    free_slot_dirty,      // I1
    count_mismatch,       // I2
    edge_overflow,        // I3
    self_loop,            // I4
    dangling_edge,        // I5
    duplicate_edge,       // I6
    stale_handle,         // I7
    stale_last_active,    // I8
    sub_epsilon_live,     // I9
    tier_mismatch,        // I10
    duplicate_tag,        // I11
    pruned_tier_live,     // I12
    mass_ceiling,         // I13  (75b only)
    bfs_ghost,            // P1
    bfs_missing,          // P1
    bfs_attr_mismatch,    // P2
    bfs_stale_assoc,      // P3
    bfs_assoc_count,      // P4
};

pub const Report = struct {
    first: Violation = .none,
    slot: u8 = 0xFF,        // offending slot (or 0xFF if not slot-specific)
    count: u16 = 0,         // total violations found in this pass
};

pub const Phase = enum { post_touch, post_dream };

/// O(MAX_SYNAPSES * MAX_ASSOCIATIONS) (75a) / O(MAX_SYNAPSES + MAX_EDGES) (75b). No allocation.
pub fn checkLoom(loom: *const organic.SynapticLoom, phase: Phase) Report;

/// O(live + inodes in /kos/neural/synapses). Run only immediately after syncLoomToBfs.
pub fn checkBfsParity(bfs: *bfs_fs.KaosBfs, loom: *const organic.SynapticLoom) Report;
```

### 1.2 Loom invariants

Notation: *live* = `in_use` (75a) / `energy > 0` (75b). All checks iterate slots ascending.

| ID | Invariant | Phase | Catches |
|---|---|---|---|
| I1 | Free slot is fully zeroed: `weight==0, tag_len==0, association_count==0, maturity==0, access_count==0` (75b: whole node `== .{ .gen = gen }`) | both | D3 |
| I2 | `loom.node_count == #live` | both | — |
| I3 | `association_count <= MAX_ASSOCIATIONS` (75b: #non-empty edges `<= MAX_EDGES`) | both | — |
| I4 | No edge from a node to itself | both | **D2** |
| I5 | Every edge endpoint resolves to a live node | both | D3 |
| I6 | No duplicate edge (same pair twice) | both | — |
| I7 | 75a: live ids are unique and `id == slot+1`. 75b: every stored `Handle.gen == nodes[slot].gen` | both | D3 / ABA |
| I8 | `last_active` is null or resolves to a live node | both | **D2** |
| I9 | Every live node has `weight >= EPS` (`EPS = 128`) | post_dream | **D1** |
| I10 | `tier == tierOf(weight)` for every live node (75b: tier is derived, so this check is a no-op and is deleted) | post_dream | Epoch 73 class |
| I11 | Live tags are unique | both | — |
| I12 | No live node reports `tier == .Pruned_Evicted` | post_dream | **D1** (the live "PRUNED but in_use" signature) |
| I13 | `Σ energy <= E_TOTAL_MAX` | post_dream (75b) | O1 |

### 1.3 BFS parity invariants (`/kos/neural/synapses`)

| ID | Invariant | Catches |
|---|---|---|
| P1 | Set of inode names == set of live tags (no ghosts, none missing) | **D4** |
| P2 | Per live node: attrs `weight`, `maturity` (75b: `stability`), `tier` equal loom values | stale sync |
| P3 | `assoc{j}` exists **iff** `j < associations`; each names a live tag | **D5** |
| P4 | `associations` attr == number of `assoc{j}` actually written | D5 (current sync writes `association_count` even when `findNodeById` fails) |

### 1.4 When it runs, and failure policy

- `checkLoom(.post_dream)` at the end of every dream (all modes, forced or not); `checkLoom(.post_touch)` at the end of `touch`.
- `checkBfsParity` at the end of every `syncLoomToBfs`.
- **Debug and test builds:** `std.debug.panic("loom invariant {s} slot {d}", ...)`. Tests fail loudly.
- **Release (on silicon):** never panic Ring 0 over a bookkeeping invariant. Increment `global_dream.invariant_violations: u32`, latch `last_violation: Violation` and `last_violation_slot`, and continue.
- Expose `invariant_violations`, `last_violation`, `last_violation_slot` in **`kyaotik_synaptic_status`** and in the **`kyaotik_dream_cycle`** response. The next live soak asserts `invariant_violations == 0`.
- Cost budget: `checkLoom` < 2 µs at 64 slots. Assert it in a test as min-of-8 `rdtsc` delta < 5000 cycles, Release mode only. *(Amended in 75c: the original 1 µs / 2500-cycle figure was never exercised; the O(E²)/O(n²) 75b checker measured ~27.8k cycles. With bitset I6 + hash-prefiltered I11 it measures ~3.8k.)*

### 1.5 Tests (Module 37 in `src/tests.zig`)

**37a — negative tests, one per invariant.** Build a valid loom, corrupt exactly one field by hand, and assert `checkLoom(...).first == <expected>`. One test each for I1–I12 (I13 and P1–P4 in 37c). A checker that cannot fail is not a checker.

**37b — regressions, the five soak defects verbatim.** Each must FAIL on `fb8fe19` and PASS after 75a.

| Test | Script | Assert |
|---|---|---|
| D1 | touch X ×2 → dream(240) → (X maturity ≥16) → dream(128) ×15 | I9 & I12 hold every dream; X freed once weight < EPS |
| D2 | touch A (last_active=A) → force-prune A (Sterile, decay 0) → touch B (reuses A's slot) | no self-loop (I4), I8 holds |
| D3a | prune a node with maturity 15, then allocate in its slot | new node maturity 0, access 1 (I1 before alloc) |
| D3b | fill pool to 64, mature node M = min-weight, touch 65th tag | recycled node maturity 0; no other node's edge list contains the recycled id unless created by this touch's Hebbian link (I5/I7) |
| D4 | touch Z (weight 8192, maturity 0) → sync → dream(decay 0) prunes Z → sync | P1: Z inode gone; `rehydrateLoomFromBfs` on a fresh loom does **not** restore Z |
| D5 | node with 4 edges → sync → prune 1 neighbour → sync | P3: no `assoc3`; P4 holds |

**37c — randomised property test.** xorshift64* seed `0xC0FFEE`, 10 000 ops. Each op is one of: touch(random tag from 200-tag vocab, 60%), dream(random decay 0..256, random mode, 35%), sync+parity (5%). Run `checkLoom` after every op and `checkBfsParity` after every sync. Zero violations. This is the test that would have caught D1–D5 before silicon.

### 1.6 Minimal 75a patches to the current model (to make the checker green)

1. **D1** (`organic.zig:1018`): death becomes unconditional below the floor. `if (n.weight < PRUNE_THRESHOLD / 4) → free` regardless of maturity. Maturity also decays: `if (n.weight < NVME_COLD_THRESHOLD) n.maturity -|= 32`. Keep the stash branch for `[PRUNE/4, PRUNE)` as today.
2. **D2/D3:** introduce `fn freeNode(loom, idx)` as the only removal path, used by prune **and** recycle:
   - `const id = n.id; n.* = .{}; n.id = id;`
   - strip all inbound edges (move the existing loop at `:1037–1047` into it)
   - `if (loom.last_active_id == id) loom.last_active_id = null;`
   - `loom.node_count -|= 1`

   The new-slot allocation path resets `maturity = 0` (covered by `n.* = .{}` on free) and gets the `prev_id != n.id` guard at `:219`. The pool-full recycle path calls `freeNode(weakest)` and then allocates through the normal new-slot path, so there is a single allocation codepath.
3. **D4** (`neural_bfs.syncLoomToBfs`): after writing live nodes, iterate `/kos/neural/synapses` children and `unlinkFile` every name that is not a live tag. Collect up to 32 names per pass into a fixed `[32][32]u8` buffer, then unlink, and loop until a pass finds none; this avoids mutating during iteration. `rehydrateLoomFromBfs` is unchanged; with ghosts gone it is correct.
4. **D5** (sync): write `assoc{j}` only for resolved targets with a running index `w`, set `associations = w`, then remove `assoc{w..MAX_ASSOCIATIONS-1}`. This needs a new `pub fn removeAttribute(self: *KaosBfs, inode_id: u64, name: []const u8) void` in `src/bfs/fs.zig`, delegating to the existing `AttributeIndex.remove`.
5. **Tier floor (erratum, required for I12):** after patch 1, a node with `maturity ≥ 16` and `weight ∈ [128, 512)` legally survives a dream, but `refreshTier()` labels it `Pruned_Evicted`, so I12 would fire on correct code. In 75a, change `refreshTier`'s cold floor from `PRUNE_THRESHOLD` (512) to `PRUNE_THRESHOLD / 4` (128 = ε), the same move 75b makes in `tierOf`. Module 26b/26c tier assertions may shift; update them explicitly and list each changed assertion in the handoff.
6. **Ghost-unlink ordering guard:** the D4 unlink pass must run only after `rehydrateLoomFromBfs` has completed for this boot (`loom_rehydrated: bool`). Otherwise a dream that fires before journal recovery would unlink persisted long-term pathways as "ghosts".

### 1.7 Checker deltas for 75b

I7 switches to the generation check. I10 is deleted (tier derived). I13 is enabled. P2 reads `stability` instead of `maturity`. P3 bounds `assoc{j}` by `min(degree, ASSOC_EXPORT=8)`. Everything else is unchanged; that is the point.

---

## 2. Unified energy substrate (75b)

### 2.1 State (zero-heap, static BSS)

```zig
pub const Handle = packed struct(u16) { slot: u6, gen: u10 };

pub const SynapticNode = struct {
    tag: [32]u8 = [_]u8{0} ** 32,
    tag_len: u8 = 0,
    energy: u16 = 0,        // E. Live <=> energy > 0 (no separate in_use flag)
    stability: u8 = 0,      // s, Q8 (s/256). Successor of `maturity`
    habituation: u8 = 0,    // h, Q8. Recent attention; drives novelty
    gen: u10 = 0,           // bumped on every free; never reset
    // telemetry only — NO rule may read these:
    touches: u32 = 0,
    last_touch_cycles: u64 = 0,
};

pub const Edge = struct { a: Handle, b: Handle, w: u8 = 0 }; // w==0 => empty; canonical a.slot < b.slot

pub const SynapticLoom = struct {
    nodes: [MAX_SYNAPSES]SynapticNode,
    edges: [MAX_EDGES]Edge,          // MAX_EDGES = 128, undirected, weighted, decaying
    last_active: ?Handle = null,
    node_count: u8 = 0,              // kept for O(1) status; I2 enforces
};
```

**Deleted:** `id`, `in_use`, `tier` (stored), `access_count` (as a rule input), `associated_ids[4]`, `association_count`, `PRUNE_THRESHOLD`, `PRUNE/2`, `PRUNE/4`, `REHYDRATE_MIN_MATURITY`, the hyperfocus constants (2048/1024), the chaos constant, the creative stash branch, the `isCreativeStashTag` stash logic, and the maturity `+16` / `access >= 2` rule.

### 2.2 Parameters

| Symbol | Const | Value | Meaning / why this value |
|---|---|---|---|
| λ | `LAMBDA_DEFAULT` | 16 (Q8 = 6.25%/dream) | Node decay. API compatibility: `λ = 256 − decay_factor`, so default 240 → 16 and 256 → 0 (identity) are preserved |
| κ | `K_STAB` | 192 (Q8 = 75%) | Max fraction of decay stability can cancel. Mature nodes still decay at ≥ λ/4, which closes **O1 hub pin** |
| λₑ | `LAMBDA_E` | 16, rounded **up** | Edge decay. Every edge strictly decays, which closes **saturation deadlock** |
| B | `ATTN_BUDGET` | 4096 | Attention injected per dream (= one touch) |
| H↑ | `H_UP` | 128 | Habituation added to the winner |
| H↓ | `H_DECAY_SHIFT` | 2 | Others relax `h -= h >> 2` per dream |
| C | `SAL_CAP` | 8192 (= θ_hot) | Salience energy cap: all hot nodes compete on novelty. Closes the rotating-oligarchy lock-in found in simulation |
| α | `ALPHA` | 16 | Stability gain/dream while `E > θ_hot` |
| β | `BETA` | 32 | Stability loss/dream while `E < θ_cold`. Two-sided; closes **D1** by construction |
| ε | `EPS` | 128 | Death: `E < ε` ⇒ freed. **No exemptions** |
| θ_hot | `TH_HOT` | 8192 | Tier L1_HOT; stability-gain threshold; salience cap |
| θ_cold | `TH_COLD` | 2048 | Tier DRAM_WARM floor; resurfacing band floor; leap eligibility; rehydrate floor |
| M | `E_TOTAL_MAX` | 262 144 | Mass ceiling = 4·B·256/λ_default, the analytic steady-state maximum (§2.5), so normalisation is a backstop and rarely binds |
| R | `RESURF_PULSE` | 1024 | Resurfacing pulse |
| k | `K_RESURF` | 1 | Resurfacing draws per Divergent dream |
| L | `MAX_LEAPS_PER_DREAM` | 3 | Unchanged |
| — | `CREATIVE_TICKETS` | 2 | Creative-domain tags (`research./physics./neural./fringe.`) get 2 lottery tickets in resurfacing. This keeps the creative-stash capability as a bias, never an exemption |
| — | `E_NEW` / `E_TOUCH` / `W_HEBB` / `W_LEAP` | 8192 / 4096 / 128 / 64 | New node / touch boost / co-activation edge / leap edge |

That is 7 behavioural parameters (λ, κ, B, α, β, ε, k·R) plus thresholds, replacing about 20 magic numbers.

### 2.3 Dream pipeline: `dream(loom, params, seed) -> DreamResult`

All arithmetic is unsigned integer with stated widths; iteration is by ascending slot; ties go to the lowest slot. State depends only on `(loom, params, seed)`. `rdtsc` is used for `duration_ns` only.

**Seed:** `seed = u64_le(prev_digest[0..8]) ^ total_dreams`; if 0, use `0x9E3779B97F4A7C15`. PRNG: xorshift64* (`x ^= x>>12; x ^= x<<25; x ^= x>>27; return x *% 0x2545F4914F6CDD1D`). One stream per dream, consumed in order: leap draws, then resurfacing draws.

```
(1) DECAY          for each live i:
                     λ_eff = (λ · (256 − ((s_i · κ) >> 8))) >> 8                      [u32]
                     E_i  −= (E_i · λ_eff) >> 8                                       [u32]
                   for each edge e:  w_e −= (w_e · λₑ + 255) >> 8;  if w_e == 0 → empty

(2) ATTENTION      σ_i = min(E_i, C) · (255 − h_i)                                   [u32]
                   win = argmax σ (ties → lowest slot)
                   for each neighbour j of win (edges ascending (a,b)):
                     g_j = ((B/2) · w_(win,j)) / Σw ;  E_j = sat16(E_j + g_j)
                   E_win = sat16(E_win + B − Σ g_j)            (all of B if no neighbours)
                   h_win = min(255, h_win + H↑);  for i ≠ win: h_i −= h_i >> H↓

(3) LATERAL LEAPS  [Divergent only] candidates = pairs (a<b) of live slots, ascending, with
                   domain(a) ≠ domain(b) ∧ no edge(a,b) ∧ E_a ≥ θ_cold ∧ E_b ≥ θ_cold
                   repeat L times: pick candidates[rng % len], remove it, edgeAdd(a,b,W_LEAP)
                   (zero-heap: fixed [2016]u16 packed (a<<6|b) buffer)

(4) RESURFACING    [Divergent only] repeat k times:
                   band = live i with θ_cold ≤ E_i < θ_hot, creative tags listed CREATIVE_TICKETS×
                   pick band[rng % len];  E = sat16(E + R)
                   (band floor is θ_cold, NOT ε: resurfacing delays death but cannot prevent it.
                    Simulation showed a band down to ε makes every node immortal, recreating O2.)

(5) NORMALISE      S = Σ E_i [u64];  if S > M: E_i = (E_i · M) / S   [u64]
                   (must be the LAST energy write, so I13 holds exactly post-dream)

(6) STABILITY      E_i > θ_hot  → s_i = min(255, s_i + α)
                   E_i < θ_cold → s_i = s_i −| β

(7) DEATH          every live i with E_i < ε → freeNode(i)
```

**Sterile mode** = steps 1, 2, 5, 6, 7 (no leaps, no resurfacing).

### 2.4 Touch, edges, free, tiers

- **touch(tag):**
  - Existing node: `E = sat16(E + E_TOUCH·(255−s)/255)`.
  - New node: lowest empty slot. If the pool is full, `freeNode(argmin E, ties → lowest slot)` first, then allocate.
  - Allocation sets `{tag, energy=E_NEW, s=0, h=0}` with gen untouched (already bumped by the free).
  - If `last_active` resolves and ≠ this node, `edgeAdd(last, this, W_HEBB)`. Set `last_active = handle(this)`.
- **edgeAdd(a, b, dw):**
  - Existing pair: `w = min(255, w + dw)`.
  - Otherwise use an empty slot. If the table is full, find the weakest edge (min `(w, a.slot, b.slot)`) and replace it only if `weakest.w < dw`; else drop.
- **freeNode(i)** is the **only** removal path, used by death, eviction and tests:
  - `const g = gen +% 1; node.* = .{}; node.gen = g;`
  - empty every edge touching slot i
  - `if (last_active.slot == i) last_active = null`
  - `node_count -= 1`
- **tierOf(E)** is pure: `E ≥ θ_hot` → L1_HOT, `E ≥ θ_cold` → DRAM_WARM, otherwise NVME_COLD. Live implies `E ≥ ε`, so a live node never reports PRUNED (I12). Note that the NVME_COLD floor moves from 512 to ε=128.

### 2.5 Guaranteed properties (with evidence)

| Property | Argument | Reference-model evidence |
|---|---|---|
| **No zombies** | Death rule has no exemptions; stability only scales decay | S2, S8; I9 asserted every dream across S1–S9 |
| **Mass bounded** | Step 5 is the last energy write | I13 every dream; S1 mass 262 136 ≤ 262 144 |
| **λ controls idle core size** | Steady state Σ E ≈ B·256/λ̄, spread by attention | Idle live count 12 / 8 / 3 / 2 at λ = 16 / 32 / 64 / 128 (S3) |
| **No hub pin / no lock-in** (N ≥ 2 competitors) | Salience capped at C; habituation forces rotation | 0 pinned dreams, max win-streak ≤ 2 in S1–S6; trickle 42 distinct winners, pressure 186 |
| **Liveness** | Unattended node: λ_eff ≥ λ/4 while hot, s drains at β while cold | Worst case (E=65535, s=255) dies in **269** dreams; fresh node in **66** (S7). Holds for λ ≥ 2 (`decay_factor ≤ 254`); λ ≤ 1 is "decay disabled" by the operator |
| **No edge deadlock** | Edges decay strictly; full table replaces weakest | S5: 128/128 edges with continued leap formation |
| **Bounded pool under pressure** | Evict-min through freeNode | S5: 64/64 live, invariants hold every op |
| **Determinism** | No `rdtsc` in state; seeded PRNG; fixed iteration order | Replaying identical inputs gives an identical digest (add a Zig test: two looms, same script, same digests every dream) |

**Known degenerate case:** a loom with a single live node wins every dream and saturates at 65 535. This is harmless (one memory, no competitor) and is excluded from the pin criterion.

### 2.6 BFS mapping and rehydration

- **Sync** writes `weight`(=E), `stability`, `maturity` (= stability; deprecated alias for one epoch), `habituation`, `tier` (derived), `associations` (= min(degree, 8)), and `assoc{j}` / `assoc{j}_w` for the 8 strongest incident edges, sorted by `(w desc, tag asc)`. Ghost unlink and stale-attr removal work as in 75a.
- **Rehydrate** restores iff `E ≥ θ_cold`, with E and s from the attributes and `h = 0`. Edges are relinked by tag with their stored `_w`. This replaces the `maturity ≥ 16 ∨ weight ≥ 8192` rule.

### 2.7 MCP surface (compatible for one epoch)

- `kyaotik_dream_cycle` input: publish `mode` (`"adhd"|"sterile"`) in the tool schema. Today the handler accepts it but `tools/list` omits it (O-drift). `decay_factor` maps `λ = 256 − f`.
- Output keeps:
  - `hyperfocus_pathway` (= attention winner)
  - `lateral_leaps`
  - `chaos_resurfaced` (= resurfacing count)
  - `synapses_pruned` (= deaths)
  - `creative_stash_saved` (always 0, **deprecated**, remove in 76)

  It adds `mass`, `invariant_violations`, `last_violation`.
- `kyaotik_synaptic_status` per synapse adds `stability`, `habituation`, `degree`; keeps `access_count` (= telemetry `touches`) and `tier` (derived).

---

## 3. Acceptance

1. **75a:** `zig build test` with Module 37a/b/c green; D1–D5 regressions fail on `fb8fe19` and pass on 75a (include both runs in the handoff).
2. **75b:**
   - Zig ports of reference scenarios S1–S9 assert the same bounds as `tools/organic_energy_ref.py`.
   - Bit-exact digests versus the model are **not** required (different hash), but per-dream `(live, Σ E, winner)` triples for S1's first 50 dreams **should** match the model. Treat any mismatch as a spec-ambiguity bug and report which step diverges.
   - The determinism test passes.
3. **Silicon (Claude soak, Epoch 75):** repeat the Epoch 74 soak plus 200-touch pressure. Pass criteria:
   - `invariant_violations == 0` throughout
   - 0 live nodes with E < 128
   - hub < 65 535 whenever ≥ 2 hot nodes exist
   - ≥ 3 distinct attention winners per 20 dreams with ≥ 3 hot nodes
   - latency bounded
   - idle core shrinks when the soak is re-run at `decay_factor` 224 vs 240
4. Boundary rules unchanged: no storage format, no autonomous reboot or reflash, commits local on `os-dev`.

## 4. Deferred (next epochs, from the architecture critique)

Circadian pressure function with boot-calibrated thermal baseline and management-port exclusion from `samplePps` (O3); BFS event journal replacing full resync; comptime tool table generating both `tools/list` and dispatch; moving mining/LLM/web/blackboard workloads to cells.
