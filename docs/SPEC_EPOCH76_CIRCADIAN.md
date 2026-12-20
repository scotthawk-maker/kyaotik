# SPEC — Epoch 76a: Circadian Pressure Engine

**Author:** Claude (Principal) · **Implementer:** Antigravity · **Date:** 2026-10-02
**Normative reference model:** [`tools/circadian_ref.py`](../tools/circadian_ref.py). It is integer-exact and deterministic; one `step()` equals one 1 Hz kernel tick. All 13 scenarios pass (`python tools/circadian_ref.py` → exit 0). Where this document and the model disagree, the model wins; report the discrepancy.
**Baseline it replaces:** `CircadianDreamEngine.samplePps` / `evaluateCircadianRhythm` (`organic.zig`), the gate in the `kyaotik_dream_cycle` handler (`http.zig:3442–3447`), and the dead `dream_pending` trigger (`http.zig:7478`).

---

> **Erratum (Epoch 76d, 2026-10-03):** every "88 °C idle" figure in this spec came from a broken
> sensor read. `readCpuTempAmdSmn` decoded constant bits of a per-CCD register (SMN 0x59954), so the
> Minisforum reported exactly 88 °C forever. Fixed in `eb9df28` (real Tctl at SMN 0x59800). On
> silicon the node idles at **38 °C**, rises to 39 °C under load, and 76a recalibrated by itself
> (t0 = 38.00 °C) with no constant changes. The `T0` clamp at `T_CRIT − 3` stays correct but is no
> longer tight on this machine; the legacy-equivalence notes below refer to the old, invalid reading.

## 0. Why: defects in the current engine (verified in code and on silicon)

| # | Defect | Evidence |
|---|---|---|
| E1 | **The observer is the load.** State is computed only when someone calls `kyaotik_dream_cycle`, from packets counted *between calls*. ~10 packets per MCP round-trip means a monitoring client that calls twice in quick succession vetoes its own dream. | Epoch 74 soak: REM, REM, then WAKING on the 3rd back-to-back call at a constant 88 °C |
| E2 | **The CPU class is inferred from the current temperature.** `if (cpu_temp >= 70) 92 else 50`: a hot Intel box gets Zen 4 limits, and a cold Zen 4 box gets Intel limits. | `organic.zig` `evaluateCircadianRhythm` |
| E3 | **The TSC frequency is hard-coded at 2.5 GHz** in `samplePps`, although `cpuid.tscHz()` is calibrated at boot against UEFI `Stall()`. Rates are wrong on every other CPU (OptiPlex). | `organic.zig` `samplePps` |
| E4 | **Management traffic counts as activity.** `packets_inspected` increments for every ingress IPv4 packet at the line-rate check (`http.zig:7051`, `:7266`), including the operator's own MCP traffic. | §0 E1 |
| E5 | **No hysteresis.** A reading oscillating across a threshold flips state on every evaluation. | `evaluateCircadianRhythm` has no history |
| E6 | **Broadcast and multicast LAN chatter counts as activity.** A chatty LAN (SSDP, mDNS, NetBIOS) can hold a node awake indefinitely. | Same counter as E4 |
| E7 | **Dead dream trigger.** Nothing sets `loom.dream_pending` since 75b, but the branch at `http.zig:7478` would run a dream bypassing circadian gating entirely if anything ever did. | `grep "dream_pending = true"` → no hits |

## 1. Architecture: the state is a signal, not a query

Circadian state becomes a continuously sampled signal, advanced by a **time-based 1 Hz tick** in the kernel main loop. `kyaotik_dream_cycle` **reads** the current state; it no longer computes it. This removes E1 by construction, not just by filtering.

```
main loop (both NIC loops, uefi_boot.zig ~491 / ~873)
  └─ every ~1 s of TSC time:  global_circadian.tick(now_tsc)
        ├─ sample: thermal (pollThermal), firewall class counters, work counter
        └─ step(Sample) -> State        ← pure, deterministic, unit-tested (Module 40)
kyaotik_dream_cycle:  state = global_circadian.state   (force:true still overrides)
```

- **Tick cadence** comes from `cpuid.tscHz()` (E3): tick when `now − last ≥ tscHz`. `dt_ms = (now − last) · 1000 / tscHz`. If `tscHz() == 0`, tick on every main-loop pass that satisfies the existing `pulse_tick % 5_000_000` gate and assume `dt_ms = 1000`.
- **Missed ticks** (a long blocking MCP call stalls the loop) are handled by `dt_ms`. Rates use the real elapsed time and the EWMA takes a single step. Do not replay missed ticks.
- **Replace** the iteration-count gate `pulse_tick % 5_000_000 == 0 → pollThermal()` with the tick. `tick()` calls `pollThermal()`, so the fan governor keeps its cadence (≤ 1 Hz is ample).

## 2. Pressure formulation

### 2.1 State (zero-heap, static)

```zig
pub const CircadianEngine = struct {
    state: DreamState = .Waking_Active,
    // boot calibration
    cal: [CAL_TICKS]i16 = undefined, cal_n: u8 = 0, calibrated: bool = false,
    t0: i32 = 0,            // baseline, degC in Q16
    ts: i32 = 0,            // smoothed temperature, degC in Q16
    // channels
    r_act_q8: u32 = 0,      // EWMA activity packets/s, Q8
    r_work_q8: u32 = 0,     // EWMA work-ms/s, Q8
    quiet: u32 = 0,         // consecutive ticks with p_a == 0 and p_w == 0
    crit: bool = false,     // absolute thermal override latched
    // last outputs (observability)
    p: u16 = 256, p_t: u16 = 256, p_a: u16 = 0, p_w: u16 = 0,
    // tick bookkeeping
    last_tsc: u64 = 0, last_act: u64 = 0, last_work: u64 = 0,
};
pub const Sample = struct { temp_c: ?i16, act_pkts: u64, work_ms: u64, dt_ms: u32 };
pub fn step(self: *CircadianEngine, s: Sample) DreamState;   // pure: no globals, no rdtsc
pub fn tick(self: *CircadianEngine, now_tsc: u64) void;      // gathers a Sample, calls step
```

### 2.2 Parameters

| Const | Value | Meaning / why |
|---|---|---|
| `CAL_TICKS` | 8 | Boot baseline = **lower median** of the first 8 valid readings (8 s). Rejects POST spikes (C1). WAKING while calibrating |
| `SPAN_T` | 16 °C | Thermal pressure saturates at T0 + 16 °C |
| `T_CRIT` / `T_CRIT_RELEASE` | 95 / 92 °C | Absolute override on the **raw** reading: ≥ 95 latches WAKING, < 92 releases it. Reacts within one tick (C3b) |
| `T0` clamp | [20, `T_CRIT` − 3] | **The Minisforum idles at 88 °C, only 7 °C under `T_CRIT`.** A wider margin (−8) clipped the real baseline (found in the model, fixed) |
| `TS_SHIFT` | 2 | Smoothed temperature, τ ≈ 4 s. Absorbs ±1 °C sensor quantisation (C2: 361 → 1 transitions) |
| `QUIET_TICKS` | 60 | Baseline may drift **up** only after 60 s with p_a = 0 and p_w = 0… |
| (up-drift guard) | Ts − T0 < 1.5 °C | …and only while thermally near baseline: learns ambient creep (C6) but never absorbs a multi-degree step of unexplained heat |
| `T0_UP_SHIFT` | 10 | Upward drift τ ≈ 17 min. **Requires Q16:** in Q8, `(ΔT·256) >> 10` truncates to 0 for ΔT < 4 °C, so the baseline stalls (found in the model) |
| `T0_DOWN_SHIFT` | 3 | Downward tracking τ ≈ 8 s. Filtered, never snapped onto a noise dip (snapping caused chatter) |
| `R_WAKE` | 20 pkt/s | Full activity pressure. Legacy-compatible: 5 pkt/s → p = 64 |
| `W_WAKE` | 50 work-ms/s | Full work pressure (5 % sustained duty). REM needs < ~0.5 % duty |
| `EWMA_SHIFT` | 2 | Rate EWMA α = ¼ per tick |
| `UP_REM` / `DOWN_DROWSY` | 56 / 24 | REM→DROWSY at p ≥ 56 (+3.5 °C); DROWSY→REM at p < 24 (+1.5 °C) |
| `UP_DROWSY` / `DOWN_WAKING` | 152 / 120 | →WAKING at p ≥ 152 (+9.5 °C); WAKING→DROWSY at p < 120 (+7.5 °C) |

**Half-degree thresholds are deliberate.** With integer-°C sensors, a threshold on an exact degree flips on a 0.01 °C baseline drift. Hysteresis bands are 2 °C, wider than the ±1 °C quantisation.

### 2.3 `step()`: integer-exact, in order

All temperatures are **i32 Q16** (°C · 65536); `>>` on signed is arithmetic (floors), the same in Zig and Python.

```
approach(x, target, k) = x + ( d > 0 ? (d + 2^k − 1) >> k : d >> k ),   d = target − x
   // EWMA that rounds TOWARD the target, so it converges exactly. A plain floor shift settles one
   // unit below an upward target (49 °C → 48.99998), and exact thresholds are never crossed.

(1) RATES   r_act  = act_pkts · 256 · 1000 / dt_ms ;  r_work = work_ms · 256 · 1000 / dt_ms
            r_act_q8  = approach(r_act_q8,  r_act,  EWMA_SHIFT)   (same for work)
            if r_act == 0 and r_act_q8 < 256: r_act_q8 = 0        (snap residue → "quiet" reachable)
            p_a = min(256, r_act_q8 / R_WAKE) ;  p_w = min(256, r_work_q8 / W_WAKE)

(2) CALIBRATE (until calibrated)
            if temp valid: cal[cal_n++] = temp
            if cal_n < CAL_TICKS: state = WAKING; return
            med = sort(cal)[(CAL_TICKS−1)/2] ;  t0 = clamp(med, 20, T_CRIT−3) << 16 ;  ts = med << 16

(3) THERMAL (skip if temp == null → p_t = 0; activity and work still gate)
            ts = approach(ts, temp << 16, TS_SHIFT)
            quiet = (p_a == 0 and p_w == 0) ? quiet + 1 : 0
            if ts < t0:                                   t0 = approach(t0, ts, T0_DOWN_SHIFT)
            elif quiet ≥ QUIET_TICKS and ts − t0 < 1.5°C: t0 = approach(t0, ts, T0_UP_SHIFT)
            t0 = clamp(t0, 20<<16, (T_CRIT−3)<<16)
            p_t = min(256, (max(0, ts − t0) >> 8) / SPAN_T)
            if temp ≥ T_CRIT: crit = true  elif temp < T_CRIT_RELEASE: crit = false

(4) COMBINE p = crit ? 256 : max(p_t, p_a, p_w)
            Schmitt:  REM    → WAKING if p ≥ 152, → DROWSY if p ≥ 56
                      DROWSY → WAKING if p ≥ 152, → REM    if p < 24
                      WAKING → REM    if p < 24,  → DROWSY if p < 120
```

**Legacy equivalence on the Minisforum (T0 = 88):** DROWSY at 92, WAKING at 95 (`T_CRIT`), back to DROWSY at 91, REM at 89, matching the old 92/94 limits (C3). **On an Intel-class box (T0 = 45):** REM 45–48, DROWSY from 49, WAKING from 55 (C10). This comes from calibration, with no CPU-class branch (E2 eliminated).

### 2.4 The three channels

| Channel | Source | Meaning |
|---|---|---|
| **Thermal** p_t | `thermal.global_thermal.cpu_temp_c` (AMD SMN Tctl / Super I/O fallback), relative to the calibrated baseline | Unmeasured or physical load |
| **Activity** p_a | Firewall `activity_pkts` (§3): ingress addressed to us that is **not** management | The outside world wants something |
| **Work** p_w | `work_ms` counter (§4): kernel compute attributed to workloads | The node is busy on someone's behalf, including work requested over management calls |

The **work channel** is what makes management exclusion safe. A management client running inference for an hour generates no activity (excluded) but does generate work: the node stays awake, and the baseline cannot learn the load heat (C7).

## 3. Ingress classification (E4, E6)

At both line-rate ingress sites (`http.zig:7051` and `:7266`, after the SPA handling and **before** the firewall decision, so floods from banned IPs still count as activity), classify every IPv4 packet into exactly one class:

| Class | Rule (first match wins) | Counter |
|---|---|---|
| `ambient` | dst ∈ {255.255.255.255, our subnet broadcast `ip | ~mask` (when known), 224.0.0.0/4} | `metrics.ambient_pkts` |
| `mgmt` | (TCP ∧ dst_port == HTTP listen port 8080) ∨ (UDP ∧ dst_port == UDP-RPC port), **and** src_ip holds an active management lease | `metrics.mgmt_pkts` |
| `activity` | everything else | `metrics.activity_pkts` |

`packets_inspected` stays as the sum of the three. Parse `dst_port` from the TCP/UDP header (bounds-checked; malformed → `activity`).

**Management leases.** `firewall.noteManagementPeer(src_ip, now_tsc)` is called on every **successfully authenticated** JSON-RPC request: valid Bearer token, or an authorized fleet IP where the server accepts unpaired requests. It uses a zero-heap table `[8]{ip, until_tsc}` with a lease of 120 s, refreshed on each call. When the table is full, replace the entry with the earliest `until`.
- Lease is per IP, so any traffic from a leased peer to a management port is `mgmt`, including unauthenticated requests. This is a documented trade-off: the operator host is trusted for circadian accounting only, and **nothing else changes** (auth, firewall and bans are untouched).
- The first ~3 packets of a session (SYN, before the first auth) count as `activity`. That is ≤ 3 packets per 120 s lease, which is negligible against R_WAKE.
- Traffic from a leased peer to **other** ports is `activity`.

## 4. Work accounting

`pub fn noteWork(ms: u32)` adds to a global `work_ms` counter (atomic is not required; the kernel is single-threaded on the BSP). Hook sites:

| Site | Units |
|---|---|
| LLM service tick (`llm_service.global.tick()` in the RX loop) | Return TSC cycles spent when it did a unit of loading or inference; convert to ms via `tscHz` |
| Long-running MCP handlers (mining, `kyaotik_llm_generate`, `kyaotik_vram_*`, `kyaotik_tensor_*`, `kyaotik_web_fetch`) | Measure the handler's TSC delta; call `noteWork` if > 1 ms |
| Subagent execution, AP dispatch | TSC delta per scheduled unit |

Dream consolidation itself does **not** count (~30 µs, and it would make sleep self-defeating).

## 5. Integration and cleanup

1. `global_circadian: CircadianEngine` lives in `organic.zig` (or a new `circadian.zig`). `CircadianDreamEngine.state` becomes a read of it.
2. `kyaotik_dream_cycle`: drop the inline `pollThermal`/`samplePps`/`evaluateCircadianRhythm`. Dream iff `force ∨ state ∈ {REM, DROWSY}`.
   - If the engine is still calibrating, the response is `"status":"calibrating"`, with no dream unless forced.
   - The **deferral message names the dominant channel**, e.g. `"deferred: activity p_a=203 (41 pkt/s)"`.
3. **Delete** `samplePps`, `evaluateCircadianRhythm`, `last_pps_cycles`, `last_packets_inspected`, `cached_pps`, `loom.dream_pending` and the `http.zig:7478` branch (E7). Migrate Module 26's circadian asserts (`tests.zig:13486–13495`) to `step()` equivalents.
4. **Observability:**
   - The dream response, and a new `circadian` object in `kyaotik_synaptic_status`, carry `{state, p, p_t, p_a, p_w, temp_c, ts_c, t0_c, crit, quiet_s, calibrated}`. Temperatures are reported to 0.01 °C.
   - `kyaotik_firewall_status` adds `mgmt_pkts`, `activity_pkts`, `ambient_pkts`, `mgmt_leases`.

## 6. Test matrix: Module 40 (`src/tests.zig`)

**40a–40m: Zig ports of reference scenarios C1–C10,** driving `step()` with synthetic `Sample`s, `dt_ms = 1000`. Same inputs, same assertions as `tools/circadian_ref.py`:

| Test | Scenario | Assertion |
|---|---|---|
| 40a | C1 calibration `[97,88,88,89,87,88,96,88]` | WAKING ×7, t0 = 88.00, then REM |
| 40b | C2 ±1 °C jitter at 91/92/93 × 600 | ≤ 2 transitions |
| 40c | C3 slow ramp 88→100→88, 10 ticks/°C | DROWSY at 92, WAKING at 95, DROWSY back at 91, REM back at 89 |
| 40d | C3b spike 88→97 | WAKING on the same tick |
| 40e | C4 120 ticks, act = 0 (mgmt excluded upstream) | REM throughout |
| 40f | C4b 10 pkt/s activity | DROWSY |
| 40g | C5 flood 1000 pkt/s | WAKING ≤ 2 ticks; REM again ≤ 30 ticks after it stops |
| 40h | C6 idle drift +6 °C / 2 h | \|t0 − min(94, cap 92)\| ≤ 2; REM ≥ 90 % |
| 40i | C7 hot + work 60 ms/s for 2 h | t0 ≤ 88.5; never REM |
| 40j | C8 cooler reading | t0 < 88, filtered |
| 40k | C9 sensor null | WAKING forever, never calibrates |
| 40l | C10 Intel T0 = 45 | REM, REM, DROWSY, WAKING, WAKING |
| 40m | `approach()` | Converges **exactly** to the target from both sides for k ∈ {2, 3, 10}; never overshoots |

**40n–40s: new kernel-side tests.**

| Test | What | Assertion |
|---|---|---|
| 40n | Classifier | 255.255.255.255, subnet broadcast, 224.0.0.251 → ambient. TCP:8080 from a leased IP → mgmt; same from an unleased IP → activity; leased IP to UDP:53 → activity; truncated TCP header → activity |
| 40o | Lease table | Refresh extends; expiry after 120 s of TSC; 9th peer evicts the earliest; zero-heap |
| 40p | Tick cadence | Synthetic `tscHz`: 10 calls inside 1 s → 1 step; a 5 s stall → one step with `dt_ms = 5000` and correct rates |
| 40q | Dream handler gate | Inject the state: REM → dreams; WAKING → `deferred` naming the dominant channel; calibrating → `calibrating`; `force` overrides all |
| 40r | **Observer-effect regression** | Leased peer issues 50 JSON-RPC calls with ~10 packets each over 5 s → state stays REM (75b behaviour: WAKING by call 3) |
| 40s | Determinism | Two engines, same Sample stream (10 000 random ticks, seed 0xC0FFEE) → identical state and p every tick |

The cost budget for `step()` is < 500 cycles (min of 8, Release only). It is O(1) apart from the 8-element sort at calibration.

## 7. Silicon acceptance (Claude soak, Epoch 76a)

Run on the Minisforum through the MCP bridge (management traffic):

1. After boot: `calibrated = true` within 10 s; `t0_c` within 88 ± 1.5.
2. **Observer effect gone:** 20 back-to-back `kyaotik_dream_cycle force:false` calls all dream in REM (Epoch 74/75: WAKING from the 3rd call). `mgmt_pkts` grows and `activity_pkts` stays flat.
3. **Real activity still wakes:** `kyaotik_web_fetch` of a large page (reply packets classify as activity) → p_a rises; state reaches DROWSY or WAKING during the transfer, then returns to REM within 30 s.
4. **Work channel:** `kyaotik_tensor_bench` / `kyaotik_mine` for ≥ 10 s → p_w > 0, not REM during the run; `t0_c` unchanged afterwards (±0.25).
5. No chatter: over 30 min idle, ≤ 2 transitions.
6. Every Epoch 75 invariant still holds: `invariant_violations == 0`, BFS parity, dream latency ~32 µs at full pool.
7. Overnight soak (`tools/soak_driver.py`, 5-min non-forced cadence): ≥ 95 % of cycles in REM/DROWSY while idle, plus a live trace of `t0_c` drift across the night.

Boundary rules are unchanged: no storage format, no autonomous reboot or reflash, commits local on `os-dev`.

## 8. Out of scope

76b comptime tool registry (which will make `kyaotik_circadian_status` a one-line registration); Ring-0 workload decoupling (Epoch 77); the BFS event journal; DEEP_C_STATE (the enum value stays, unused); per-core thermal; fan-curve coupling.
