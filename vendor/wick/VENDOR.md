# Vendored: wick — a pure-Zig WebAssembly interpreter

**Upstream:** https://github.com/ooyeku/wick
**Author:** Ola Yeku ([@ooyeku](https://github.com/ooyeku)) — © 2026, MIT License (see `LICENSE`)
**Vendored commit:** `de651fb03f3e2197b11a82541382250c4482397e` (v0.1.0)
**Vendored:** 2026-10-03

## Why Kyaotik uses wick
Kyaotik extensions run as sandboxed WebAssembly (see `docs/EXTENSION_SPEC_v1_DRAFT.md`). wick fits Kyaotik's
constraints almost exactly, which is rare:
- **Pure Zig, dependency-free** — needs only an `std.mem.Allocator`, so it runs in the bare-metal
  UEFI kernel (verified: `src/wick.zig` compiles clean for `x86_64-freestanding`).
- **Interpreter, not JIT** — no runtime code generation, so no writable-executable memory to manage
  in Ring 0.
- **Resource limits built in** — fuel metering, call-depth cap, value-stack cap and a memory-page
  ceiling (`instantiateWithLimits`, `Limits`). These are exactly the sandbox guards Kyaotik needs for
  untrusted extension code; building them ourselves was the hard, security-critical part.
- **Typed host functions** (`HostFn`, `bind`) with bounds-checked guest-memory access — the mechanism
  for the capability-checked `kaos.*` ABI.
- **Targets Zig 0.16.0** — Kyaotik's exact toolchain.
- **MIT licensed** — compatible with Kyaotik's open-core model.

## What is vendored
The engine only: `wick.zig`, `interpreter.zig`, `translate.zig`, `guest.zig`, `bindings.zig`.
`spec.zig` is the upstream WebAssembly spec-test harness (host-only; uses `std.debug.print`) kept so
Kyaotik can run the official test suite as its compliance gate. Upstream `bench.zig` and `fuzz.zig`
(host dev tools) are not vendored.

## Local changes
Every Kyaotik modification is listed here with the reason, and offered back upstream as a pull request
so the fix helps everyone — not kept as a private fork.

1. **Add `i64.clz`, `i64.ctz`, `i64.popcnt` (0x79-0x7B) and `i64.rotl`, `i64.rotr` (0x89-0x8A)**
   (2026-10-03). These WebAssembly 1.0 core instructions were missing from the translator's opcode
   table and the interpreter dispatch, so modules using them (e.g. Zig's `@popCount`/`@clz` on
   64-bit values) were refused with `error.UnsupportedOp` — loudly, never with a wrong answer, as
   wick promises. `i64Binop` already implemented rotl/rotr; the change adds the dispatch cases, the
   translate entries, and three `i64Clz/Ctz/Popcnt` helpers mirroring the i32 ones. Found by Kyaotik's
   differential test (`src/tests.zig` Module 60: the same functions compiled to wasm and run through
   wick vs run natively, 2,000 random inputs each, all equal after the fix). All 67 upstream unit
   tests still pass. Patch: `patches/0001-add-i64-clz-ctz-popcnt-rotl-rotr.patch`.
   **Upstream status:** not yet submitted (awaiting the Kyaotik owner's go-ahead to open the PR).

## Verification
We verify wick for Kyaotik's needs rather than assume it: Kyaotik's differential test (Module 60) and
silicon runs (Module 59), with the official WebAssembly spec test suite as the remaining gate
(needs `wast2json` from wabt to convert the suite).

## Credit
Kyaotik's extension VM stands on Ola Yeku's work. Thank you.
