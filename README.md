# 🌪️ Kyaotik — Bare-Metal Agentic Unikernel in Pure Zig

*Formerly KaOS (renamed 2026-11: the KaOS name belongs to an existing Linux distribution). Tools are listed as `kyaotik_*`; the old `kaos_*` names still work. Paths keep `/kos/`.*

> **No Linux. No libc.** Kyaotik is a ~5.3 MB UEFI unikernel in Zig 0.16 that runs LLM inference on the CPU and
> serves it over an OpenAI-style API and an MCP server on port 8080. It is for people who want a private LLM
> box on a spare PC on their home network.

<p align="center">
  <img src="https://img.shields.io/badge/BOOTX64.EFI-~5.3_MB-blue?style=for-the-badge" alt="~5.3 MB">
  <img src="https://img.shields.io/badge/Tests-856_passing-brightgreen?style=for-the-badge" alt="856 tests">
  <img src="https://img.shields.io/badge/Zig-0.16.0-F7A41D?style=for-the-badge&logo=zig&logoColor=white" alt="Zig 0.16.0">
  <img src="https://img.shields.io/badge/Silicon-AMD_Zen_4-blueviolet?style=for-the-badge" alt="AMD Zen 4">
  <img src="https://img.shields.io/badge/API-MCP_JSON--RPC_2.0-orange?style=for-the-badge" alt="MCP">
</p>

This project did not start out as an OS. It started out as a blockchain. I'd been working on blockchains for a few months, just getting into it: learning, messing with things, trying out languages like Rust and Zig. Somewhere in all that learning and experimenting, I realized one day that I was actually working on an OS. Not in the traditional sense, but in a different way.

So, after months of development with my coding agent, I present **Kyaotik**. I'd actually call Kyaotik more of an inference appliance, if you know what I mean. As of this release you can run a lot of different models on it. Along the way I even built my own model, **Reese**, and taught Kyaotik to run it on bare metal. Reese isn't public yet.

This project isn't finished. I'll probably be working on it for the rest of my life, but it's worth it. It's fun, and with your help, maybe we can make it into something even more special than it is right now.

## 🚀 Quick Start
New here? Follow [docs/GETTING_STARTED.md](docs/GETTING_STARTED.md): build, boot, add a model, chat. No spare PC? Try it in a VM with [docs/QEMU.md](docs/QEMU.md).

---

*From here on, I'll let my coding agent give you the technical side of the project.*

## 🖥️ Hardware

Kyaotik was developed and tested on one machine:

| Part | What I used |
|---|---|
| Board | Minisforum BD795M |
| CPU | AMD Ryzen 9 7945HX (16 cores / 32 threads, Zen 4, AVX-512) |
| RAM | 64 GB DDR5 |
| Disk | 1 TB NVMe |
| Network | Realtek RTL8125BG 2.5 GbE (native driver) |

You need a UEFI PC with an x86-64-v3 CPU (AVX2/FMA/BMI2), wired Ethernet and Secure Boot off. **Intel
development is next.** Details: [docs/HARDWARE.md](docs/HARDWARE.md).

---

## 🔌 Connecting Your AI Agent (MCP First)

Kyaotik has no shell or SSH. You manage it over HTTP, and the easiest way is to connect an AI agent through the
[Model Context Protocol (MCP)](https://modelcontextprotocol.io/).

### 1. Add Kyaotik to Your Agent Configuration (`.mcp.json` or Claude Desktop)

```json
{
  "mcpServers": {
    "kyaotik": {
      "type": "http",
      "url": "http://<node-ip>:8080/mcp",
      "headers": { "Authorization": "Bearer <your-token>" }
    }
  }
}
```

*(For stdio-only clients like Claude Desktop, run `tools/kyaotik_stdio_bridge.py`. It uses `KYAOTIK_URL` (default `http://kyaotik.local:8080/mcp`) and `KYAOTIK_TOKEN` (only if you enrolled a token).)*

### 2. Native Agent Tool Invocation

Once connected, your agent uses the node's MCP tools, for example:

* **Inspect Live Hardware Thermals**:  
  `kyaotik_read_file(path: "/kos/sys/thermal")` → live CPU temp, board sensors, fan RPMs, PWM duties.
* **Audit Kernel Health & Memory**:  
  `kyaotik_read_file(path: "/kos/sys/health")` → heap state, WAL records, crash consistency, BFS inodes.
* **Query Structured Inode Attributes**:  
  `kyaotik_exec(command: "query status == \"running\"")` → single-predicate attribute search across BFS.
* **Run Sandboxed Software**:  
  `kyaotik_wasm_run(wasm_hex: "...")` → bounds-checked Wasm on the `wick` engine (Wasm builds only).

*(For manual terminal debugging or scripts, the HTTP endpoint `POST http://<node-ip>:8080/mcp` accepts standard JSON-RPC 2.0).*

### 3. Use It from Chat Apps (OpenAI and LM Studio APIs)

Point any OpenAI-compatible client at `http://<node-ip>:8080/v1`. No API key is needed until you enroll a token;
then send it as the API key. Kyaotik also speaks LM Studio's REST API, so tools written for LM Studio can list,
load and unload the node's models and chat with them:

| API | Endpoints |
|---|---|
| OpenAI-compatible | `GET /v1/models`, `POST /v1/chat/completions` (streaming), `POST /v1/embeddings` |
| LM Studio REST v1 | `GET /api/v1/models`, `POST /api/v1/models/load` / `unload`, `POST /api/v1/chat` |
| LM Studio v0 / Ollama | `GET /api/v0/models`, `POST /api/v0/chat/completions`, `POST /api/chat`, `/api/generate` |

Check a node with `python -I tools/lmstudio_check.py <node-ip>` (14 checks). The LM Studio desktop app's own SDK
uses a WebSocket protocol that Kyaotik does not implement; use the REST routes. Details:
[docs/RELEASE.md](docs/RELEASE.md#use-it-from-lm-studio-style-and-openai-style-clients).

---

## 🔧 Under the hood

Kyaotik is one UEFI executable, `BOOTX64.EFI`, about 5.3 MB, written in Zig 0.16 with no libc and no Linux
underneath. The firmware loads it and it runs on every core; it keeps UEFI boot services alive so it can fall back to
the firmware's network driver.

**What runs on the metal**
- **Inference engine, in the kernel.** It loads GGUF files directly (Qwen, Llama, Mistral, LFM2, LFM2-MoE, LFM3)
  or our own KSF format, and runs them on the CPU with AVX2/AVX-512 kernels across all cores.
- **Several model lanes at once:** a chat lane, a small decision model (Laya), an embeddings lane, and optional
  lanes for speech (Whisper), time series (TimesFM) and more. Each one is a build flag.
- **Its own network stack:** Ethernet, ARP, IPv4/IPv6, DHCP, DNS, TCP, HTTP/1.1 and a TLS 1.3 client (it does not verify server certificates yet). A native
  Realtek RTL8125 2.5 GbE driver runs on a dedicated core and pulls models over the LAN at ~216 MB/s. The UEFI
  network driver is the fallback.
- **Its own storage layer:** it reads and writes disks through the firmware's Block I/O and runs Kyaotik BFS, an attribute file system with a crash-safe journal.
  Models live in fixed slots on disk and load at every boot.
- **An in-kernel installer** copies the running image from a USB stick to the internal disk and adds a firmware
  boot entry. On a disk Kyaotik already formatted it keeps your files, tokens and models. A blank disk is
  formatted, and a disk with other data is wiped only if you confirm.
- **A hardware watchdog** (AMD FCH) resets a hung node.

**Models we have run on Kyaotik** (Ryzen 9 7945HX, CPU decode unless noted; full notes in
[docs/RELEASE.md](docs/RELEASE.md#tested-models)):

| Model | What we saw |
|---|---|
| LFM2.5-8B-A1B (Liquid AI, MoE) | Main chat model, ~29 tok/s; 53-54 tok/s on an RTX 2060 (experimental) |
| LFM3-1.7B (Liquid AI) | ~38 tok/s |
| Instella-MoE-16B-A3B-Think (AMD) | ~17-18 tok/s, next to the chat model |
| DiffusionGemma 26B-A4B (diffusion) | ~1.5 s per step, up to ~9 tok/s |
| LLaDA-8B-Instruct (diffusion) | ~250 ms per step |
| Qwen3-Embedding-0.6B | 1024-dim embeddings in 100-160 ms |
| Whisper large-v3-turbo | 5.7 s of speech transcribed in 6.5 s |
| TimesFM 2.5 | 24-step forecast in ~1 s |
| Laya ModernBERT | ~50 ms per decision (prompt-injection guard) |
| Qwen2.5-0.5B-Instruct | Runs in QEMU |

**Inference in video card RAM (work in progress).** We have also been running models straight out of GPU memory,
with no NVIDIA driver and no CUDA: Kyaotik brings the card up itself, copies the weights into VRAM and runs its
own GPU decoder.
- **NVIDIA RTX 2060 (Turing):** LFM2.5-8B-A1B decodes at 53-54 tok/s on the GPU, about twice the CPU speed.
  Experimental. In v0.1 it works only in our lab builds, because public builds do not fetch the GPU firmware yet.
- **NVIDIA CMP 100-210 (Volta):** bring-up code only. GPU decode on this card is the next step.

**How you talk to it**
- `POST /v1/chat/completions` and `/v1/embeddings`: OpenAI-style, so most chat clients just work.
- `POST /mcp`: a Model Context Protocol server, so an AI agent such as Claude can use the node's tools directly.
- `/kos/sys/*`: read-only status views (for example `storage`, `net`, `clock`, `boot`) through the file API.

**Security model:** open on your LAN until you enroll a token, then every tool that changes the node needs it.
Read-only status tools stay open. Locked builds start
closed and pair with a PIN shown on the boot console. A DNS-rebinding guard, an ingress firewall and an
egress filter sit in the network path. Never expose port 8080 to the internet.

**How we test it:** 856 unit, property and fuzz tests run on the host (`zig build test`). Every release
image is soaked on real hardware: the v0.1 candidate ran 24 hours and the final image 8 hours, with 100% health,
no memory growth and steady decode speed. The build is reproducible: the same source gives the same SHA-256.

---

## ⚡ The Architecture at a Glance

One image runs in ring 0 on every core. Drivers, network stack, file system, inference engine and API server are all
in that image; there is no userspace.

```mermaid
flowchart TD
    subgraph Silicon ["Physical Silicon (Bare Metal)"]
        CPU["AMD Ryzen 9 7945HX (16c/32t, Zen 4)"]
        NIC["Ethernet (native Realtek RTL8125, else UEFI SNP)"]
        NVME["NVMe"]
        AVX["AVX2 / AVX-512 SIMD"]
    end

    subgraph Kernel ["Kyaotik Core Ring-0 Unikernel (~5.3 MB)"]
        INF["Inference engine (GGUF / KSF)"]
        NET["TCP/IP, DHCP, DNS, HTTP/1.1, TLS 1.3 client"]
                BFS["Kyaotik BFS Attribute FS & A/B Journal"]
        MCP["HTTP :8080 (/v1 chat API, /mcp tools, /kos/sys views)"]
    end

    subgraph Agents ["Clients"]
        AGY["Chat apps, scripts, AI agents (Claude, ...)"]
    end

    Silicon <--> Kernel
    Kernel <-->|"HTTP :8080"| Agents
```

---

## 💎 Core Subsystems & Capabilities

### 1. In-Kernel MCP Server & `/kos/sys` Virtual Filesystem
Kyaotik communicates with AI agents over standard JSON-RPC 2.0 using the Unix/Plan 9 philosophy: **"Everything is a File"**:
* **Two tool surfaces**: the default `full` build lists every tool. Build with `-Dprofile=core` for a short core list (names without the `kyaotik_` prefix, for example `read_file`, `write_file`, `edit_file`, `exec`, `storage_format`, `bfs_attribute_query`, `wasm_run`, `watchdog`, `reboot`, `stage_kernel`, `kexec_handover`, `auth_*`, flow and web-fetch tools) that keeps agent context small. See Building & Testing below.
* **Virtual State Filesystem (`/kos/sys/*`)**: Hardware telemetry, system health, and runtime state are read as virtual files via `kyaotik_read_file`:
  * `/kos/sys/thermal`: Live Super I/O EC readings (CPU temp, fan RPMs, PWM duties).
  * `/kos/sys/health`: Heap allocations, WAL record count, crash-consistent status, BFS inode usage.
  * `/kos/sys/watchdog`: AMD FCH chipset watchdog status and expiry telemetry.
  * `/kos/sys/rings`: Real hardware execution level (Ring 0 / CPL 0) and Wasm sandbox state.
  * `/kos/sys/info`, `/kos/sys/cpu`, `/kos/sys/power`, `/kos/sys/firewall`, `/kos/sys/memory`, etc.
* **Extensions v1 (`.kext`, Wasm builds only: `-Dprofile=core` or `-Dwasm=true`)**: Users can add domain-specific tools dynamically via signed Wasm packages running on the vendored `wick` engine with capability-checked `kaos.*` ABI imports, without touching or recompiling the Ring-0 core.

### 2. Access Control
There is no login screen. Access goes over the network:
* **Open until you enroll**: The default build boots open on your trusted LAN. Enroll a token with `kyaotik_auth_enroll` and the node requires it from then on (see [GETTING_STARTED.md](docs/GETTING_STARTED.md#4-access-and-optional-token)).
* **Locked builds (`-Dopen-core=false`)**: The boot console prints a 6-digit PIN and a `/P/<pin>` URL as text (no QR code). Pair with that PIN, or with `kyaotik_auth_pair` (`initiate`, then unplug the Ethernet cable for ~3 s within 60 s), then enroll a token. This path was checked once on real hardware.

### 3. Kyaotik BFS: The Database Filesystem
Kyaotik BFS is inspired by BeOS BFS. Files carry typed attributes (unsigned int, string, bytes, 16-dim vector), and you find files by querying those attributes. All state lives in a fixed in-RAM store with no heap allocation.
* **Queries**: one predicate per query, e.g. `kyaotik_exec(command: "query balance >= 500000000")` or `status == "running"`. Nine preset attributes are indexed; others are scanned. Vector attributes add cosine-similarity queries (`embedding ~ [0.1, ...] within 0.9`), which BeOS BFS never had.
* **Smart Folders (`/kos/views/*`)**: real directories that re-run their query each time you list them (`kyaotik_exec(command: "mkquery running status == \"running\"")`). No push notifications.
* **Journal**: path-keyed A/B journal at LBA 20480..36863 (`src/bfs/journal.zig`) plus one 512 B superblock at LBA 1. Replayed into RAM at boot. **Only on a Kyaotik-owned disk**: on a GPT/MBR disk, files, attributes, smart folders and enrolled tokens are lost at reboot.
* **Limits**: files ≤ 16 KB (4 MB of file data in total), 4096 inodes, names ≤ 64 B, no float or negative attribute values, no AND/OR queries. Full list: [ARCHITECTURE.md §10](docs/ARCHITECTURE.md). Live queries, AND/OR, node monitoring, more indexes, float/signed attributes and larger files are on the [roadmap](docs/ROADMAP.md), not shipped.
* **Strict Non-Destructive Invariant**: Kyaotik will **never mount existing partitions** (Windows, Linux, Proxmox), and it writes to such a disk only after
you confirm a wipe. An unformatted drive runs in RAM-only mode unless you format a disk for Kyaotik with `kyaotik_storage_format` (erases that disk): see [Getting Started step 4b](docs/GETTING_STARTED.md#4b-give-kyaotik-a-disk-kyaotik-bfs-optional-but-recommended).

### 4. Circadian Pressure Engine
A small, deterministic, integer-only state machine (`src/kernel/circadian.zig`). It turns network activity, busy
time and CPU temperature into a "pressure" value and moves the node between wake and idle (dream) states.
Spec: [SPEC_EPOCH76_CIRCADIAN.md](docs/SPEC_EPOCH76_CIRCADIAN.md).

### 5. Network Boot (PXE)
Besides a USB stick, Kyaotik boots from any UEFI PXE/iPXE + TFTP or HTTP server: serve `BOOTX64.EFI` as the boot
file. See [GETTING_STARTED.md](docs/GETTING_STARTED.md#over-the-network-pxe).

---

## 📊 Empirical Benchmarks

Measured on a Minisforum BD795M (Ryzen 9 7945HX) unless noted:

| Subsystem / Benchmark | Latency / Throughput | Silicon / Environment |
|---|---|---|
| **Chat decode, LFM2.5-8B-A1B Q4_K_M** | **~29 tok/s** (CPU only) | v0.1 soak (24 h candidate + 8 h final) |
| **Whole OS Binary Size** | **~5.3 MB** (with in-kernel LLM inference) | `zig build uefi -Doptimize=ReleaseSmall` |
| **Test suite** | **856 / 870 passing, 14 skipped** | Unit, property, and fuzz suite |
| **SIMD Vector Speedup** | **2.6x-3.5x vs scalar** | AVX-512 kernels ([SIMD lab](docs/SIMD_LAB_2026-10-03.md); the old 90x figure was a compiler artifact) |
| **Stateless UDP packet filter** | **14 cycles / packet** | Cache-hot UDP (port 1337) filter |

---

## 🛠️ Building & Testing

Requires [Zig 0.16.0](https://ziglang.org/download/). The image needs an x86-64-v3 CPU (AVX2/FMA/BMI2). It is developed on AMD Zen 4; Intel development is next.

```bash
# Run unit tests, property checks, and Wasm fuzzers
zig build test --summary all

# Build the bare-metal UEFI image (outputs zig-out/bin/BOOTX64.efi)
zig build uefi -Doptimize=ReleaseSmall

# Run the host emulator (simulates BFS, circadian ticks, and network engine)
zig build run
```

| Build | MCP tools | Wasm / `.kext` extensions |
|---|---|---|
| `full` (default) | Every tool | Off (add `-Dwasm=true`) |
| `-Dprofile=core` | Short core list, status via `/kos/sys` | On |

All build flags: [docs/RELEASE.md](docs/RELEASE.md#build-it-your-way).

---

## 📁 Repository & Documentation Sitemap

* **Core Architecture**:
  * [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md): Boot flow, Ring-0 memory layout, and system architecture.
  * [`docs/RELEASE.md`](docs/RELEASE.md): Build flags, tested models, client APIs, and security summary.
* **Specs**:
  * [`docs/SPEC_EPOCH76_CIRCADIAN.md`](docs/SPEC_EPOCH76_CIRCADIAN.md): Circadian Pressure Engine specification.
  * [`docs/SPEC_EPOCH75_INVARIANTS_ENERGY.md`](docs/SPEC_EPOCH75_INVARIANTS_ENERGY.md): Runtime invariant checks.
* **Storage & Security**:
  * [`docs/SECURITY.md`](docs/SECURITY.md): Trust model, tokens, and network protections.
  * [`docs/SOVEREIGN_HARDENING_GUIDE.md`](docs/SOVEREIGN_HARDENING_GUIDE.md): Memory protection, zeroheap invariants, and crash-consistent WAL format.

---

## 🙏 Credits

Kyaotik stands on other people's work.

- **Coding agents:** Claude (Anthropic) and Antigravity (Google) wrote most of the code with me.
- **Zig** and its standard library, including the TLS 1.3 client and the crypto Kyaotik uses.
- **[wick](vendor/wick)** by Ola Yeku (MIT): the WebAssembly engine.
- **[Astra](https://github.com/AsterrZep/Astra)** by the Astra contributors (MIT): the programming language whose
  compiler runs inside Kyaotik as a sandboxed Wasm guest (`kyaotik_astra_run`).
- **Microsoft:** Project Mu, whose MM Supervisor and memory-isolation designs we modeled the ring-0 call gate and
  protected memory on, and Microsoft Research's BitNet b1.58 idea behind the 1.58-bit ternary weight type.
- **NVIDIA** GPU firmware from linux-firmware, and the **Nouveau** project, whose open driver documents the
  GPU registers and boot sequences we followed.
- **ggml / llama.cpp:** the GGUF file format and quantization formats that Kyaotik reads.
- **BeOS BFS**, the model for Kyaotik BFS attributes and queries.
- **The model makers:** Liquid AI (LFM2, LFM2.5, LFM3), AMD (Instella), the Qwen team at Alibaba (Qwen2.5,
  Qwen3-Embedding), OpenAI (Whisper), Google (TimesFM, Gemma), GSAI-ML (LLaDA), and Answer.AI and LightOn
  (ModernBERT, the base of Laya).

---

## ⚖️ License
Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). Third-party parts keep their own licenses
(NVIDIA firmware, MIT wick, MIT Astra): see NOTICE.
