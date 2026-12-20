# Kyaotik Architecture

What the shipping `BOOTX64.EFI` actually does, from power-on to serving `/mcp`. Every
statement here is checked against `src/`; file references point at the code.

## 1. Shape of the system

Kyaotik is a single freestanding Zig binary (`x86_64-uefi`, ReleaseSmall, ~5.3 MB with the
default `full` profile; it needs an x86-64-v3 CPU: AVX2, FMA, BMI2). There is
no userland, no process model and no syscall boundary: every subsystem is a Zig module
linked into one image and running at CPL 0.

Kyaotik **never calls `ExitBootServices`**. The UEFI firmware stays resident and keeps owning
the page tables, the GDT/IDT, the timer interrupt, SMM and its own device drivers. Kyaotik
uses those drivers (Simple Network, Block I/O, GOP) where they exist and only reprograms
hardware it has its own driver for. This is what lets a single-file kernel boot on unfamiliar
machines, and it also bounds what Kyaotik can safely change (see §7).

```
 UEFI firmware (page tables, IDT, timer, SMM, SNP/BlockIo/GOP drivers)
 └─ BOOTX64.EFI  src/uefi_entry.zig      switch to private 2 MiB .bss stack
    └─ uefi_boot.main()                  src/kernel/uefi_boot.zig
       ├─ CPU / memory / PCI / storage probe
       ├─ ConsensusEngine (8 MiB static heap) + Kyaotik BFS (own static store)
       ├─ disk-consent gate → mount or RAM-only
       ├─ NIC: native Realtek → SNP fallback (Intel e1000 driver also present), then DHCP
       └─ poll loop: packets → HttpServer (HTTP, /mcp, SSE), timers
```

## 2. Boot sequence

1. **Private stack** (`src/uefi_entry.zig`). UEFI guarantees an image only 128 KiB of
   stack, and firmware with a guard page (OVMF, AMI Aptio V) turns an overflow into an
   instant triple-fault reset. Kyaotik switches to a 2 MiB `.bss` stack before `main`. The
   `HttpServer` (>4 MiB: 16 connections × 256 KiB `rx_buf`) is built in place in a static
   (`HttpServer.initInPlace`), never on
   the stack.
2. **CPU** (`cpuid.zig`). Feature detection, brand string, TSC calibration (`tscHz()`).
   AVX is enabled additively (XCR0 |= 0x7, firmware bits preserved). Intel-only MSRs are
   read only on `GenuineIntel`.
3. **Headless Display Invariant**: Kyaotik boots 100% headless with zero monitor or display
   drivers shipped by default. Framebuffer rendering is omitted from the core image; if
   display output or a custom HUD is desired, the user and their AI agent can author and
   attach a custom display driver dynamically via WebMCP or Wasm.
4. **PCI** (`pci.zig`). Mechanism-1 config-space scan of all buses; BARs sized; devices
   registered under `/kos/dev/pci`.
5. **Storage probe** (`storage.zig`). Picks the largest whole disk exposed through UEFI
   Block I/O. Nothing is written at this point (§5).
6. **Engine and filesystem.** `ConsensusEngine` (Clifford attractor pacer, Q16.16 fixed
   point) is initialised on the 8 MiB static kernel heap (`allocator.zig`). Kyaotik BFS uses
   its own fixed `.bss` store (`bfs/fs.zig`, `bfs/types.zig: Store`), not the heap.
7. **Disk-consent gate** (§5), then the Ghost Vault (a small key/epoch record in an
   `EfiRuntimeServicesData` page, sealed to disk only on an owned disk).
8. **Network** (§3), then the HTTP server and the main poll loop.

## 3. Networking

**NIC selection** (`uefi_boot.zig`): by default (`-Dnet-native-first=true`) Kyaotik first
drives a Realtek RTL8125/8126 (2.5G) itself. If that fails (no Realtek, no link or no DHCP),
it falls back to the firmware's Simple Network Protocol (anything the machine can PXE-boot
from works). An Intel e1000-family driver (82540, 82574, I210/I211, I225, I226) also exists.
`-Dnet-native-first=false` tries SNP first.

**Cores and RX rings** (`ap_pool.zig`): with the native NIC and more than 3 logical CPUs,
AP 1 is the network core and the only NIC reader. It demuxes frames into SPSC rings:
`global_rx_ring_prio` (ARP and TCP), `global_rx_ring` (everything else) and
`client_rx_ring` (segments of the node's own outbound fetch). The BSP drains the priority
ring first, so a UDP flood cannot starve HTTP. AP 2 runs background downloads (e.g. the
async Instella load); APs 3..N are compute workers.

**Zero Wi-Fi by Design (Wired-Only Invariant)**: Kyaotik intentionally excludes wireless (802.11)
networking entirely. Wireless interfaces are detected and explicitly ignored during UEFI
enumeration. This deliberate exclusion serves four architectural and security imperatives:
1. *Deterministic Nanosecond Latency*: Eliminates RF packet collision, CSMA/CA channel contention,
   carrier-sense backoff jitter, and beacon polling, ensuring guaranteed microsecond wire delivery
   for high-throughput telemetry streaming and real-time inference.
2. *Air-Gap Physical Containment*: Completely eliminates omnidirectional over-the-air attack
   vectors (e.g. KRACK, FragAttacks, Broadpwn, rogue AP deauth). To communicate with Kyaotik, an
   operator or attacker must physically connect an RJ45 patch cable to the chassis.
3. *Physical Presence Attestation*: Enables the "Cable Pulse" physical pairing mechanism
   (`physical_auth.updateLinkState`), where disconnecting and reconnecting the physical copper
   Ethernet cable for ≥ 2.5 s proves human physical presence at the machine.
4. *Zero Firmware Bloat*: Avoids megabytes of opaque proprietary wireless microcode blobs and
   complex WPA2/WPA3 supplicant state machines, keeping the unikernel small.

**Addressing** (`dhcp.zig`, `performDhcpNegotiation`): RFC 2131 DISCOVER / OFFER /
REQUEST / ACK with a random `xid`, 4 attempts × 2 s. The lease's address, netmask and
router are used; without any DHCP answer the node falls back to the link-local
`169.254.1.115/16` (`192.168.1.115/24` only with the dev-only `-Dhomelab=true`).

**Stack** (`net.zig`, `http.zig`): Ethernet, ARP, ICMP echo, a small TCP, HTTP/1.1 and a
UDP path for the KAAWP wire format. The server has 16 TCP slots (`tcp_conn` +
`pool_conns[15]`). When all are busy a new SYN is dropped; a slot idle for 10 s is
reclaimed; a segment for no known connection gets an RST. No inbound TLS.

**Ingress firewall** (`HttpServer.isAuthorizedIngress`): default `shipping_lan` mode
accepts the node's own subnet and the RFC 1918 ranges; `sovereign_fleet` mode accepts only
a hard-coded list of the author's `192.168.1.x` lab hosts (no runtime setter selects this mode).

**Upstream inference client** (`upstream.zig`, only with `-Dupstream=true`, default off): one
non-blocking HTTP job at a time to an OpenAI-compatible server pinned at compile time
(`HOST_IP`/`HOST_PORT` in `upstream.zig`, `/v1/chat/completions`). The destination is not caller-controllable. Off-subnet, the job
goes through the DHCP gateway (`upstream.nextHop`).

## 4. Pairing and sessions

The default build (`-Dopen-core=true`) boots **open** on the LAN until an agent token is
enrolled with `kyaotik_auth_enroll` (see `AUTH_AGENT_TOKEN.md`). After enrollment, clients send
`Authorization: Bearer <token>` and only a short read-only tool list stays open.

A `-Dopen-core=false` build boots locked and needs physical pairing:

| Method | How |
|---|---|
| Visual PIN | `/p/<pin>` and the 6-digit PIN. The headless image draws no graphics, so there is no QR. A locked boot prints the PIN and URL as text on the UEFI boot console. |
| Cable pulse | Unplug the Ethernet cable for ≥ 2.5 s during a pairing window (`physical_auth.updateLinkState`). |

Sessions do not expire when idle (`SESSION_IDLE_TIMEOUT_MS = 0`); end one with
`kyaotik_auth_revoke` or rotate the token with `kyaotik_auth_rotate`. Privileged REST routes go
through `rejectUnauthorizedWrite` (token plus a JSON content type, as a CSRF guard); sensitive
reads through `rejectUnpaired`.

## 5. Storage: Kyaotik BFS and the disk-consent gate

**The gate** (`storage.zig: detectPartitionType`, `BlockDevice.owned`):

| At boot the disk has… | Result |
|---|---|
| GPT header at LBA 1, or an MBR at LBA 0 with partition entries (incl. `0xEE` protective) | Not owned. RAM-only. |
| Nothing recognisable | Not owned. RAM-only. |
| A Kyaotik BFS superblock and no partition table | Owned: mounted, journal replayed. |

The partition-table check runs *before* the superblock check, so a disk an older build
wrote a superblock onto, but whose partitions are intact, is still left alone.
`writeSectors` refuses every write to a disk that is not owned. A disk becomes owned
only through `kyaotik_storage_format` / `POST /api/storage/format` from a paired session.
A disk with a partition table additionally requires `confirm_wipe_legacy: true`, and is
then wiped: LBA 0, the primary GPT entries (LBA 2–33) and the backup GPT (last 33 sectors).

**On-disk layout of an owned disk**

| LBA | Contents |
|---|---|
| 1 | Superblock (512 B, checksummed) |
| 2048–2063 | Legacy v1 WAL ring: read once, migrated into the journal, erased |
| 4096 | Reserved (retired keystore slab, never read or written) |
| 8192 | Ghost Vault seal |
| 20480–36863 | Journal: two 4 MiB halves (A/B) |

**Journal** (`bfs/journal.zig`): an append-only, path-keyed log of variable-length
records. Each half starts with a checkpoint snapshot of the durable namespace; when the
active half fills, the state is compacted into the other half under a new generation.
Records carry header and payload checksums, a generation and a strictly increasing
sequence number, so torn or stale sectors end replay. `/kos/dev`, `/kos/sys` and
`/kos/models` are rebuilt every boot and never journaled.

**Filesystem** (`bfs/`): all state lives in RAM (a fixed pool of 4096 inodes). There is no
on-disk inode table or index: on an owned disk the journal is the only persistent store,
and replay rebuilds the RAM state and its indexes at boot. Queries such as
`balance >= 500000000` run in-kernel. "Smart folders" under `/kos/views` re-run their
query on each listing. No heap allocation for listings or queries. Details and limits: §10.

## 6. WebMCP and HTTP

- `POST /mcp`: JSON-RPC 2.0 (`initialize`, `tools/list`, `tools/call`). The tool count
  depends on the build (`-Dprofile=full` lists far more than `-Dprofile=core`). Once a token
  is enrolled, callers without it get only the read-only (`.open`) tools.
- `GET /mcp/sse`: event stream. `GET /ws` completes the WebSocket handshake, but the
  connection then closes: it is handshake-only, not a persistent stream yet.
- `GET /`: landing page with the MCP address; `/cockpit`, `/ai`: web dashboards.
- `/p/<pin>`, `POST /pair`: phone pairing.
- `/kos/state/…`, `/kos/views/…`, `/api/fs/*`: BFS access.

**Chat endpoints.** `/v1/chat/completions` runs the loaded model (full message history, streaming
and tool calls on the Tier-2 lane); `/v1/models` lists only models that can answer. The Ollama-style
`/api/chat` and `/api/generate` use only the last message. `/api/v1/benchmark/kv_cache` returns 501.

## 7. What runs where (privilege and isolation)

- Everything runs at **CPL 0** in the firmware's GDT. `gdt.zig` defines a 4-ring GDT, but
  it is not loaded on the UEFI path and there are no ring transitions. The boot line
  `[GDT] 4-Ring … online` reports the table, not an enforced boundary.
- The in-kernel IDT is built but not loaded (loading it would replace the firmware's timer
  and NIC vectors).
- **Wasm guests** (`wasm/`) run in an interpreter: software isolation, bounded memory.
- **PAT**: the kernel writes a PAT with WC in entries 2 and 6, but the firmware owns the
  page tables and no mapping selects those entries, so the framebuffer's memory type is
  whatever the firmware set.

## 8. Compute: what is and isn't in the kernel

| Component | Reality |
|---|---|
| `crypto/tensor_engine.zig` | 32→16→4 int8 MLP, procedurally generated weights, AVX2. Exposed as `kyaotik_tensor_infer` (~88 ns). Not in the packet path. |
| `kernel/llm.zig`, `bpe.zig` | **Real LLM inference on the CPU.** In-memory GGUF index (zero-copy), Qwen2 / Llama forward pass (RMSNorm, RoPE NEOX/normal, GQA, QKV bias, SwiGLU), K-quant dot products with int8-quantized activations (Q4_K, Q6_K) plus Q8_0/Q4_0/F16/F32, byte-level BPE tokenizer with the Qwen2 pre-tokenizer. Checked against llama.cpp on Qwen2.5-1.5B-Instruct Q4_K_M: identical tokenization and greedy output except at near-tied logits. |
| `kernel/llm_service.zig` | Loads the GGUF from the host's ext4 partition into RAM (UEFI pages) in ~40 ms slices, indexes it, and runs generation jobs one layer per main-loop tick. Matrix-vector products are split across all cores with UEFI MP services. |
| `kernel/transformer.zig` | Tiny synthetic-weight benchmark network; no longer reachable from the kernel's HTTP API. |
| Model lanes (`build.zig`) | `tier2` (LFM2.5 / LFM3, default chat), `laya` (ModernBERT decisions), `instella` (MoE), `sovereign` (large decoder), `embed` (Qwen3-Embedding): on by default. `asr` (Whisper) and `timesfm` (TimesFM 2.5 forecasts): off by default, enable with `-Dasr=true` / `-Dtimesfm=true`. |
| `kernel/nv_gspboot.zig` (`/api/nv/*`) | **Experimental** NVIDIA RTX 2060 (Turing) GSP boot and GPU decoder, LFM2.5-8B-A1B geometry only. Volta CMP 100-210: bring-up only, no decode. All other inference runs on the CPU from system RAM. |
| `kernel/upstream.zig` | Client for an external OpenAI-compatible server, for models too large for the CPU. |

## 9. Hardware-specific subsystems

- **Thermal governor** (`thermal.zig`): on an ITE IT8613E Super I/O (the Minisforum
  BD795M) Kyaotik reads temperatures and tachometers and drives fan PWM; the CPU temperature comes
  from AMD SMN on AMD hosts. Fan writes from the network require a paired session. On
  other boards the probe finds no IT8613E and nothing is driven.
- **ext4 inspector** (`ext4.zig`): read-only GPT + ext4 reader for migrating data off a
  Linux disk. Paired sessions only (it can read any host file).
- **Miner, wallet and trading tools**: not in the default image. Build with
  `-Dfinance=true` to include them.

## 10. Kyaotik BFS: BeOS-Inspired Filesystem & Smart Folders (`src/bfs/`)

Kyaotik BFS borrows the idea of Dominic Giampaolo's **BeOS File System (BFS)**: files carry
typed attributes, some attributes are indexed, and queries find files by attribute. It is
much smaller than BeOS BFS. It is an in-RAM store backed by a logical journal, not an
on-disk B+tree filesystem.

- **Static, zero-heap** (`fs.zig`, `types.zig`): inodes, attributes, index leaves and file
  data live in one fixed `.bss` store. Nothing allocates after init. A full pool returns
  `FilesystemFull`.
- **Attributes** (`types.zig`): four types: `Int` (unsigned, u128), `String` (≤ 64 B),
  `Bytes` (32 B), `Vector` (16 × f32). No float or negative-integer type.
- **Indexes** (`btree.zig`): 9 preset attributes are indexed (`balance`, `nonce`, `token`,
  `speed_mbps`, `class`, `desk`, `agent`, `status`, `pnl_cents`), at most 64 indexes. An
  index is a sorted chain of 32-entry leaves with no interior nodes. Queries on any other
  attribute scan every inode.
- **Queries** (`query.zig`): one predicate, `attr op value`, with `==` `!=` `>` `>=` `<` `<=`. A file matches only
  when its attribute has the same type as the value (`x != 5` skips string values).
  A bare number is an `Int`. A quoted value is a `String`. Similarity forms:
  `embedding ~ [0.1, 0.2, ...] within 0.9` (16-dim `Vector`, default threshold 0.70) and
  `emb ~ "free text" within 0.5`. The `emb` form uses a RAM-only 256-dim side table that
  `kyaotik_embed_index` fills with the embed model (`emb_table.zig`). It is lost at reboot.
  The 16-dim `embedding` attribute that file writes set is a keyword one-hot tag
  (`neural_bfs.zig: computeSemanticLatent`), not a learned embedding.
- **Smart folders**: a smart folder is a real directory node (`InodeType.SmartFolder`).
  Each listing or lookup re-runs its query (pull, not push). Create one with
  `kyaotik_exec` `mkquery <name> <query>` (default parent `/kos/views`).
  `kyaotik_bfs_attribute_query` is a one-shot, paginated query.
- **Journal** (`journal.zig`): records `mkdir`, `set_data`, `smart_folder`, `unlink`,
  `set_attr` and `remove_attr`, one operation per record (no multi-operation
  transactions). A write is durable after the commit barrier. Writes through the file
  tools flush before they reply. A write that cannot be journaled returns an error
  (`JOURNAL_FULL`). Indexes created at run time are not journaled.
- **Protected paths**: the file tools never write under `/kos/auth` (token hash). `/kos/config` (egress allowlist)
  is refused on an open node and writable by the owner once a token is enrolled.

What it does that BeOS BFS does not: vector attributes with cosine-similarity queries,
and smart folders that are real filesystem directories (in BeOS a query folder is a
Tracker file).

**Limits**

| Item | Limit |
|---|---|
| Persistence | Only on a Kyaotik-owned disk (§5). On a GPT/MBR disk everything is RAM-only and lost at reboot: files, attributes, smart folders and enrolled tokens. |
| Inodes | 4096 |
| File size | 16 KB max. 4 MB of file data in total, and only 48 files can be larger than 4 KB. |
| Names | File name ≤ 64 B, attribute name ≤ 32 B, 12288 attributes in total |
| Attribute types | Unsigned int, short string, 32 B bytes, 16-dim vector. No float, no negative numbers. |
| Queries | One predicate. No AND / OR / NOT, no wildcards. |
| Notifications | No live-query push, no node monitoring |

Planned, not shipped: see [ROADMAP.md](ROADMAP.md).

## 11. Physical Hardware Security & Attestation (`src/kernel/`)

- **Hardware fingerprint** (`puf.zig`): a stable per-machine ID, SHA-256 over public hardware identifiers (CPUID signature, brand string, core topology, NIC MAC, disk model and capacity) mixed through the Clifford attractor. Anyone who knows those identifiers can recompute it, so it is an identity, not a secret and not a physically unclonable function.
- **Ghost Vault** (`ghost_vault.zig`): a checksummed record in firmware-reserved UEFI runtime memory that survives warm reboots, tagged with the hardware fingerprint so a moved disk or a different machine is detected. It is not encryption with a hardware-held key.
- **Rowhammer canary** (`allocator.zig`): a few guard pages filled with a canary pattern, checked for bit flips. It detects; it does not change DRAM refresh or scrub memory.
- **Live Kexec Handover** (`live_evolution.zig`): in-RAM kernel upgrade via UEFI LoadImage/StartImage without a motherboard reboot. The staging buffer is 4 MiB (`global_kernel_staging`), so the default ~5.3 MB image does not fit; only builds under 4 MiB can be staged.
