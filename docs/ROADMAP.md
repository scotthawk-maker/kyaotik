# Roadmap

Nothing on this page ships today. What ships is described in
[ARCHITECTURE.md](ARCHITECTURE.md).

## Core appliance

- **Release pipeline**: CI that builds `BOOTX64.EFI`, runs the tests, publishes a
  checksummed release and generates the size/test badges.
- **TLS** (or at least an authenticated, encrypted session) for pairing and the agent key.
- **Hardware rings**: load the Kyaotik GDT/TSS once Kyaotik owns the platform (after
  `ExitBootServices` with its own NIC/disk drivers), then run Wasm guests at CPL 3.
- **Configurable upstream**: choose the inference host at pairing time instead of the
  compile-time host in `upstream.zig`.
- **Kyaotik BFS, closer to BeOS BFS**: live queries with push notifications, AND/OR/NOT
  queries, node monitoring (file and attribute change events), indexes on modification
  time, name and size, signed and float attribute types, and files larger than 16 KB.
- **v0.1.1 binaries**: release the fixes already on `main` (LFM3 sliding-window KV ring,
  circadian work input, e1000 fallback MAC) as a signed, soak-tested image.
- **Chained kexec keeps the boot disk**: a kernel started by kexec from another kexec'd
  kernel loses track of its boot disk and comes up without Kyaotik BFS or model slots. A kexec
  from a firmware-booted kernel works. Hand the boot disk across every handover.
- **Astra compiler on the node**: run the Astra compiler itself as a Wasm guest, so an agent
  can write, compile and run Astra code on the node with no PC. Builds on Astra's
  freestanding Wasm backend and its self-hosting work (Astra Phase 3).

## Model lanes

- **Laya on an LFM2.5 encoder**: evaluate Liquid AI's LFM2.5-Encoder-350M (bidirectional
  LFM2, 8K context) as Laya's decision model in place of ModernBERT-large. Start with the
  fine-tuned `LFM2.5-Encoder-350M-Policy-Linter` (guardrail decisions) and `-Prompt-Router`
  (task routing) on `tools/guard_eval` on a PC. Port only if it matches ModernBERT: the kernel
  already runs the LFM2 layers, and the port adds centered short-conv padding, the classifier
  head and its loader. Check the model license before shipping weights.
  **Result (2026-12-18): parked.** On the 400-prompt guard set (300 benign, 100 injection) at 8 false
  positives, ModernBERT catches 60 injections. The Prompt-Router catches 37 (AUROC 0.866) and the
  Policy-Linter catches 26 (AUROC 0.860). At 0 false positives ModernBERT catches 33, and both encoders
  catch 0 to 2. Both run at ~110 ms per prompt on a PC CPU. Their one gain: they scan long prompts, and
  ModernBERT on the node skips prompts over ~60 tokens. Scripts: `tools/guard_eval/linter_eval.py` and
  `tools/guard_eval/router_eval.py`. Revisit after a fine-tune on guard data.

## Fringe drivers (ideas, FringeForge)

Exploratory hardware integrations, each exposed as BFS inodes and queries:

- **SDR**: RTL-SDR / HackRF IQ streams into `/dev/rf/…`.
- **Physical entropy**: avalanche-noise or Geiger sources feeding the attractor seed.
- **BCI / EMG**: OpenBCI Cyton channels with in-kernel FFT band attributes.
- **FPGA**: PCIe accelerators for hashing / proof verification.
- **Optical / ultrasonic links**: KAAWP frames over light or sound for air-gapped nodes.
- **Bus sniffer**: SPI / I²C / UART / JTAG capture indexed into BFS.
