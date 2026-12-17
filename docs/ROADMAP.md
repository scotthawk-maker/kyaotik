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
- **KaOS-BFS, closer to BeOS BFS**: live queries with push notifications, AND/OR/NOT
  queries, node monitoring (file and attribute change events), indexes on modification
  time, name and size, signed and float attribute types, and files larger than 16 KB.

## Fringe drivers (ideas, FringeForge)

Exploratory hardware integrations, each exposed as BFS inodes and queries:

- **SDR**: RTL-SDR / HackRF IQ streams into `/dev/rf/…`.
- **Physical entropy**: avalanche-noise or Geiger sources feeding the attractor seed.
- **BCI / EMG**: OpenBCI Cyton channels with in-kernel FFT band attributes.
- **FPGA**: PCIe accelerators for hashing / proof verification.
- **Optical / ultrasonic links**: KAAWP frames over light or sound for air-gapped nodes.
- **Bus sniffer**: SPI / I²C / UART / JTAG capture indexed into BFS.
