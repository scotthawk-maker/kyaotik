# Hardware

## Requirements

- x86-64 PC with **UEFI** firmware (no legacy BIOS boot).
- CPU with **x86-64-v3** (AVX2, FMA, BMI2). Older CPUs fault at boot. Kyaotik is developed on
  AMD Zen 4. Intel development is next.
- **Secure Boot disabled.** `BOOTX64.EFI` is not signed.
- **Wired Ethernet** and, ideally, a DHCP server. There is no Wi-Fi driver, by design:
  use a travel router or Wi-Fi bridge in client mode to get Ethernet, or a board whose
  firmware exposes Wi-Fi as a UEFI Simple Network device (untested).
- A display is optional. The image shows only a text boot console (IP address, pairing PIN).

## Tested machines

| Machine | CPU | NIC path | Notes |
|---|---|---|---|
| Minisforum BD795M (64 GB DDR5, 1 TB NVMe) | AMD Ryzen 9 7945HX | Native RTL8125BG driver (SNP fallback) | IT8613E fan governor active; NVIDIA CMP 100-210: bring-up only. |
| QEMU q35 + OVMF | Skylake-Client, EPYC-Genoa models | SNP (e1000) | Used for CI-style boot checks. |

Please report other machines (model, firmware, NIC, what worked).

## NIC support

1. **Native Realtek RTL8125/8126** is tried first (default `-Dnet-native-first=true`).
2. **UEFI Simple Network Protocol** is the fallback. If your firmware can PXE-boot from the
   NIC, Kyaotik can use it. `-Dnet-native-first=false` tries SNP first.

## GPUs

Inference runs on the CPU by default. An **experimental** NVIDIA RTX 2060 (Turing) path
boots the GPU's GSP and runs a GPU decoder for LFM2.5-8B-A1B only (`/api/nv/*`). The NVIDIA
CMP 100-210 (Volta) has bring-up code only, no decode.

## Disks

Kyaotik never writes to a disk that has a partition table or that it hasn't formatted
itself; see [ARCHITECTURE.md §5](ARCHITECTURE.md#5-storage-kyaotik-bfs-and-the-disk-consent-gate).
If you want persistence, give it a dedicated disk and format it for Kyaotik (Getting Started step 4b).

## Firmware notes

- Kyaotik keeps UEFI boot services running and uses its own 2 MiB stack, so firmware with a
  stack guard page (OVMF, AMI Aptio V) boots fine.
- Chassis-touch pairing is not available on AMD boards. Use the boot-console PIN or the cable
  pulse (`kyaotik_auth_pair` `initiate`, then unplug Ethernet for 3 s).
