# Kyaotik Releases

Kyaotik ships as a **homelab release**: one `BOOTX64.EFI` (~5.3 MB) for a machine on your trusted home LAN.
It boots open (no token needed) until you enroll one, answers only local and private addresses, keeps the stricter
firewall modes off, and every part
of the build is yours to change.

## v0.1.1 (2026-12-20)

Changes after `v0.1` (`ca4d2b5`):

- **kexec handover fix (`098d5aa`).** The parent kernel now stops its APs and frees model pages before `StartImage`, keeping full pool workers and decode speed across handovers. A live kexec update from `v0.1` is still slow (~6 tok/s, ~7 GB less free memory); do **one cold boot** into `v0.1.1` to restore full speed.
- **KSF version 2 (`5a05e86`) and merge overflow pool (`5a59bbf`).** BPE merges longer than 24 bytes are now stored in the token overflow pool and read via `MergeDesc.fullText`, preventing truncation of long merges.
- **BPE pre-tokenizer fix (`e238de8`).** `bpe.zig` now classifies non-ASCII code points by Unicode class (Unicode 16.0). On 27 mixed-script test lines, the node (kernel `e238de8`) gave 429 tokens with the KSF v1 Reese file and 408 with the KSF v2 file, which matches the reference tokenizer exactly. The full merges in KSF v2 and this fix together give the match.
- **LoRA adapter re-bind on hot-load (`4799d11`).** Moving slot-6 adapter autoload into `tier2.autoloadAdapterFromStorage` ensures both boot and Tier-2 hot-loads (`loadNvmeSlot`) re-bind the adapter automatically.
- **KSF bounds-check overflow fix (`9ccad31`).** `ksf.verify` now rejects a tensor or plastic-membrane extent whose end overflows 64 bits. Before, a crafted KSF header could wrap the sum in release builds and pass the bounds check. A new fuzz test found it (20,000 mutated KSF images, plus 50,000 mutated HTTP request heads and `udp_stage` bodies).
- **Prompt cache fixes (`2434f34`, `ede853c`).** The saved system-prompt state now also matches when a client sends its own system prompt, so agent requests skip about 90 prompt tokens: 26 tok/s end to end instead of 15 on a short request. The cache now refills after an adapter binds or unbinds. Before, it held state computed without the adapter, so a cache hit could change greedy output. A cache hit now gives the same output as a full prefill.
- **Breaking change:** kernels built before `5a05e86` (including `v0.1`) refuse KSF version 2 files. Upgrade the kernel before staging KSF v2 models.

## How we build a release

1. **Freeze the source.** Development happens on a private branch. A public export copies it, removes our
   internal notes and private (finance) code, scrubs personal details, and runs the test suite on the copy.
2. **Test.** `zig build test --summary all` must pass (856 of 870 in the public tree at v0.1; 14 tests skip
   by design: Debug-only checks and finance tests whose sources are not public).
3. **Build.** `zig build uefi -Doptimize=ReleaseSmall` with default flags. The image must stay under 6 MB.
4. **Validate on hardware.** We boot the image on our own nodes over PXE and work through
   [PRE_SHIP_CHECKLIST.md](PRE_SHIP_CHECKLIST.md): tests, a multi-day soak (a health check every minute, a chat and an MCP
   call every few minutes), thermals, watchdog, storage durability across reboots and the deploy path.
5. **Publish** the image with its SHA-256 checksum. Put `NOTICE` and `src/firmware/LICENCE.nvidia` next to every
   `BOOTX64.EFI` download: the image carries NVIDIA firmware, and its license requires that notice. Images are not signed and there is no CI yet. You can always build
   it yourself from source with the same command.

## Build it your way

Everything below is a `zig build uefi` flag. Defaults are what we ship.

| Flag | Default | What it does |
|---|---|---|
| `-Doptimize=ReleaseSmall` | — | Size-optimized image; always pass it for real hardware |
| `-Dopen-core` | `true` | Boot open on the LAN until a token is enrolled. `false` = boot locked (the boot console prints the PIN as text, no QR: pair with it or the `kyaotik_auth_pair` cable pulse, then enroll a token) |
| `-Dprofile` | `full` | `core` = thin tool surface (adds the Wasm engine) |
| `-Dtier2` | `true` | Chat lane (`tier2.gguf`) |
| `-Dlaya` | `true` | Small decision model lane |
| `-Dinstella`, `-Dsovereign` | `true` | Extra generative lanes; turn off to save ~200 KB |
| `-Dembed` | `true` | Embeddings lane (`/v1/embeddings`) |
| `-Dwasm`, `-Dgfx`, `-Dasr`, `-Dtimesfm`, `-Dgenomics`, `-Dupstream` | `false` | Optional engines |
| `-Dnet-native-first` | `true` | Native Realtek 2.5 GbE driver with a dedicated network core and a background download core (LAN model loads ~216 MB/s). Falls back to the firmware network driver (UEFI SNP) for other NICs. `false` = always use SNP |
| `-Dauth-reset` | `false` | Recovery image: clears an enrolled token at boot |
| `-Dfinance` | `false` | Wallet CLI, trading flow guests and chain mining tools (private code, not in the public export) |
| `-Dhomelab` | `false` | **Our** lab's network defaults (fixed LAN addresses); leave it off |

Optional: set the `BRAVE_API_KEY` environment variable before you build to give web research a Brave Search
key. The key is compiled into the image. Without it, web research uses the other search stages. Published images
are built with it unset. Outbound HTTPS (web fetch and research) does not verify server certificates yet.

### Known issues in this release

- **Native Realtek 2.5 GbE link recovery.** After a link drop (cable replug, switch reboot) the node is back in
  about 5 s, but 802.3x flow control can come back on until the next boot. If your network drops out for longer or
  stalls under load, build with `-Dnet-native-first=false` (firmware network driver: slower model downloads,
  otherwise the same) and report your board and switch. A full RTL8125 init rework is planned for the next update.
- **Open by default.** Anyone on your LAN can use a new node until you enroll a token (`kyaotik_auth_enroll`). Enroll
  one right after first boot. Never expose port 8080 to the internet.
- **Locked builds** (`-Dopen-core=false`) show the pairing PIN as text on the boot console, not as a QR code; this
  path was checked once on the Minisforum (2026-12-09).
- **Live update by kexec from v0.1 is slow.** A v0.1 kernel keeps its CPU cores and model memory after a kexec
  handover, so the new kernel runs on one core (~6 tok/s) with ~7 GB less free memory. v0.1.1 fixes this: it
  releases both before the handover. Upgrade from v0.1 with **one cold boot**, not kexec. After that, kexec from
  v0.1.1 or later keeps full speed (~29 tok/s). If the cores stay held, the boot console prints `[AP-POOL] WARNING`
  and `/health` shows `"pool":{"workers":0,"started":false}`.
- **Persistence needs a disk formatted for Kyaotik** (Getting Started step 4b); otherwise files and tokens are lost
  at reboot.

The image needs an x86-64-v3 CPU (AVX2/FMA/BMI2). It is developed on AMD Zen 4; Intel development is next.
`zig build image -- --ksf <model.ksf>` packs the image and a KSF chat model (up to 1 GiB) into one bootable `kyaotik.img`.

## Highlights

- **Liquid AI's LFM models are the heart of the chat lane.** LFM2.5-8B-A1B, Liquid AI's 8B mixture-of-experts
  model with ~1B active parameters, is the default chat model: ~29 tok/s on the CPU alone, steady through the v0.1
  soak (24 h candidate + 8 h final), and 45-54 tok/s on the experimental RTX 2060 path. Only ~1B of its 8B parameters run per
  token, and 18 of its 24 layers are short convolutions instead of attention (no growing KV cache), which is
  why an 8B model feels quick on a homelab box. LFM3-1.7B also runs in the chat
  lane (~38 tok/s on the CPU). License: Liquid AI's LFM Open License v1.0 (`lfm1.0`); read it before use.
- **AMD's Instella on AMD silicon.** Instella-MoE-16B-A3B-Think, AMD's open reasoning model, runs bare-metal on
  an AMD Ryzen 9 7945HX at ~17-18 tok/s on the CPU, next to the chat model, with no operating system underneath.
  License: AMD ResearchRAIL (research use); read it before use.

Kyaotik ships no model weights: you download the models you want and accept their licenses yourself.

## Tested models

What we have actually run on Kyaotik, as of 2026-12-03. Hardware: a Minisforum BD795M (Ryzen 9 7945HX,
64 GB DDR5) unless noted. Speeds are decode tokens per second.

| Model | Format | What we saw |
|---|---|---|
| **LFM2.5-8B-A1B** (`lfm2moe`: 24 layers, 32 experts, top-4) | Q4_K / Q6_K, staged to NVMe as KSF | The main chat model. CPU: ~29 tok/s, unchanged through the v0.1 soak (24 h candidate + 8 h final). Also run with a rank-16 LoRA adapter. |
| LFM2.5-8B-A1B on the GPU (**experimental**) | same weights, uploaded to an NVIDIA RTX 2060 (TU106) | 53-54 tok/s base model, 45-46 tok/s with the LoRA adapter (vs 36-37 tok/s on the CPU with the same adapter); context up to 4096. Needs the NVIDIA GSP firmware served on your LAN; off by default. See [Experimental RTX 2060 path](#experimental-rtx-2060-path). |
| **Laya ModernBERT** | Q8_0 | Small decision model behind the prompt-injection guard and other System-1 choices; ~50 ms per decision. |
| **LLaDA-8B-Instruct** (diffusion LM) | Q8_0, Q4_K_M | Block-wise diffusion decoding; ~250 ms per denoising step (Q8_0). |
| **DiffusionGemma 26B-A4B** (diffusion, Gemma MoE) | Q8_0 (26.9 GB) | Loads in 28-54 s (unloads the chat lane); ~1.5 s per diffusion step; correct short answers in 3-10 steps, up to ~9 tok/s on long answers. |
| **Instella-MoE-16B-A3B-Think** (AMD; 64 experts, MLA attention) | Q8_0 (16.9 GB) | Runs next to the chat model on the CPU at ~17-18 tok/s; correct answers with a reasoning block. Loaded from a LAN URL into memory (`POST /api/v1/models/load {"model":"instella","url":"http://..."}`): ~79 s at ~216 MB/s on the native Realtek path. The load runs in the background (`202`; post the same request again to see progress) and the node keeps serving; other model loads and unloads return `409` until it finishes. On the UEFI SNP fallback it takes ~100 min and blocks the node. |
| **LFM3-1.7B** | Q4_K_M (1.1 GB) | Swapped into the chat lane in 3.7 s; coherent answers at ~38 tok/s on the CPU. |
| **Qwen3-Embedding-0.6B** | Q8_0 | `/v1/embeddings`: loads in 0.8 s, 1024-dim vectors in 100-160 ms; a paraphrase scores 0.82 cosine vs 0.30 for an unrelated sentence. |
| **Whisper large-v3-turbo** (`-Dasr=true`) | Q8_0 | `/v1/audio/transcriptions` (raw 16 kHz mono WAV body): word-perfect transcript with timestamps, 6.5 s for 5.7 s of speech. |
| **TimesFM 2.5** (`-Dtimesfm=true`) | Q8_0 | `kyaotik_forecast`: 24-step forecast of a trend + daily cycle with mean error 0.21 (last-value baseline 6.4), ~1 s per call. |
| **Qwen2.5-0.5B-Instruct** | Q8_0 | Runs in QEMU: boots to `/health` in ~12 s without KVM; chat needs KVM to be usable. |

The Sovereign lane is the large-model engine that runs DiffusionGemma above (and LLaDA); its original Qwen 27B
target was not run for this release. Whisper and TimesFM are optional build flags (`-Dasr`, `-Dtimesfm`); their
unit tests also match the reference implementations.

### Prefill vs decode

LFM2.5-8B-A1B with its rank-16 LoRA adapter, same prompts and settings on both paths (temperature 0, 128 new
tokens, prompt cache off), 2026-12-03. Prefill = reading the prompt, decode = writing the answer.

| Prompt | CPU prefill | CPU decode | GPU prefill (RTX 2060) | GPU decode (RTX 2060) |
|---|---|---|---|---|
| 11-12 tokens | 67 tok/s (164 ms) | 34.8 tok/s | 44 tok/s (270 ms) | 44.6 tok/s |
| ~100 tokens | 76 tok/s (1.3 s) | 34.2 tok/s | 44 tok/s (2.3 s) | 44.5 tok/s |
| ~540 tokens | 76 tok/s (7.1 s) | 29.4 tok/s | 44 tok/s (12.3 s) | 43.8 tok/s |
| ~1,100 tokens | 75 tok/s (14.9 s) | 23.9 tok/s | not measured | not measured |

The GPU decodes faster and stays flat as the context grows, but it reads prompts one token at a time, so its
prefill is slower than the CPU's batched prefill; batched GPU prefill is the obvious next step. Reproduce the CPU
column with `python -I tools/prefill_decode_bench.py <node-ip>`.

The chat lane also loads raw `qwen2`, `qwen3`, `llama`, `mistral`, `lfm2moe` and `lfm3` GGUF files (`tier2.gguf`); of those,
Qwen2.5-0.5B is in the table above. LFM models (LFM2.5-8B-A1B, LFM3-1.7B) also load as KSF: convert them with
`tools/gguf_to_ksf.py`, then copy the `.ksf` as `tier2.gguf` or stage it to NVMe with `POST /api/models/stage`
(recipe in [GETTING_STARTED.md](GETTING_STARTED.md#5-add-a-chat-model)). Tell us
what works for you.

## Use it from LM Studio-style and OpenAI-style clients

Point any client at `http://<node-ip>:8080`; no API key is needed on an open node (send
`Authorization: Bearer <token>` once you have enrolled one).

| API | Endpoints | Works with |
|---|---|---|
| OpenAI-compatible | `GET /v1/models`, `POST /v1/chat/completions` (`stream` sends tokens as they are generated; thinking models send the reply as one chunk), `POST /v1/embeddings` (`input` is a string or up to 32 strings) | Open WebUI, editor plugins, the OpenAI SDKs, anything with a "base URL" setting |
| LM Studio REST v1 | `GET /api/v1/models`, `POST /api/v1/models/load` / `unload`, `POST /api/v1/chat` | Tools written against LM Studio's native API: list the node's model slots, load/unload them, chat |
| LM Studio v0 / Ollama | `GET /api/v0/models`, `POST /api/v0/chat/completions`; `POST /api/chat`, `/api/generate` | Older LM Studio and Ollama clients |

`/api/v1/chat` takes `{"model", "input": "<text>", "max_output_tokens"}` and answers with `output` (a
`reasoning` item when the model thinks, then a `message` item) plus `stats`. Not yet supported there: `stream`
(use `/v1/chat/completions`), array-form `input`, `system_prompt`, `previous_response_id`, integrations.
Model `format` and `bits_per_weight` are reported as `null`. The LM Studio desktop app's own SDK talks to its
local server over a WebSocket protocol that Kyaotik does not implement; use the REST routes above.
Check a node with `python -I tools/lmstudio_check.py <node-ip>`.

## Security in one paragraph

Kyaotik trusts your LAN. There is no TLS, so never expose port 8080 to the internet. Enroll a token with
`kyaotik_auth_enroll` if other people share your network; turn on the firewall with `kyaotik_firewall_configure`
if you want it. `GET /status` always tells you which mode the node is in (`open_unpaired` or
`locked_token_required`). Once a token is enrolled, `/api/session`, `/api/bench/sat` and `/api/nv/*` need it too.
Every route refuses cross-site browser form posts (`415`) and requests with a foreign `Host` header (`421`).

A small built-in model screens chat prompts for obvious prompt-injection attempts and answers `403` when it is
confident. It is a best-effort filter tuned to let normal requests through, not a security boundary; recalibrate
it for your own prompts with `tools/guard_eval/`.

## Experimental RTX 2060 path

Off in normal use. On a node with an NVIDIA RTX 2060 (TU106), `POST /api/nv/generate` and `POST /api/nv/chat` run
LFM2.5-8B-A1B on the GPU (no other model fits this path yet). GPU bring-up routes under `/api/nv/` are POST only, and
all `/api/nv/*` routes need the token once one is enrolled. Public builds do not fetch the NVIDIA GSP
firmware: `POST /api/nv/gspfw` reports a failed fetch. Only `-Dhomelab` builds have a firmware server (`src/kernel/nv_gsp.zig`).
