# Getting started with Kyaotik

Kyaotik is a small operating system that boots a PC straight into a local AI server. There is no Linux
and no shell. You talk to it over HTTP: an OpenAI-style chat API for apps, and MCP for AI agents.

This guide takes you from source to a working chat in four steps: build, boot, add a model, chat.

## 1. What you need

- An x86-64 PC with UEFI firmware and an x86-64-v3 CPU (AVX2/FMA/BMI2). Kyaotik is developed on AMD Zen 4; Intel development is next.
  Turn **Secure Boot off** (the image is not signed).
- A supported network card. Kyaotik tries its own Realtek 2.5 GbE driver first (fast LAN model loads) and
  falls back to the firmware's network driver (UEFI SNP) for other cards. See [HARDWARE.md](HARDWARE.md).
- RAM for your model plus a few GB. Models run on the CPU, so more memory bandwidth means more tokens/s.
- A wired network with DHCP.
- A build machine with [Zig 0.16](https://ziglang.org/download/).

No spare PC? Try it in a virtual machine first: [QEMU.md](QEMU.md).

## 2. Build the image

```sh
zig build uefi -Doptimize=ReleaseSmall
```

The result is `zig-out/bin/BOOTX64.efi`, a single file of about 5.3 MB.

## 3. Boot it

### From a USB stick

1. Format a USB stick as FAT32.
2. Copy the image to `EFI/BOOT/BOOTX64.EFI` on the stick.
3. Optional: copy a chat model to `EFI/KYAOTIK/tier2.gguf` (see step 5).
4. Boot the PC from the stick (use the firmware's boot menu).

`python tools/kyaotik_mkimg.py` can also write a ready-made FAT32 disk image (`kyaotik.img`, boot file only) for tools
such as Rufus or `dd`. `zig build image -- --ksf <model.ksf>` builds a `kyaotik.img` that also carries a KSF chat model
(up to 1 GiB) in model slot 1.

**Install to the internal disk.** After a USB boot, Kyaotik can copy itself to an internal NVMe disk, so the
PC boots without the stick. Run `python tools/kyaotik_setup.py` and answer yes to the install step, or call
`POST /api/storage/install` with `{"source":"boot"}`. It writes only the MBR (LBA 0) and an EFI partition at
LBA 36864–131071, and adds a firmware boot entry. A disk Kyaotik already formatted keeps its
Kyaotik BFS data. A blank disk is formatted, and a disk with other data is wiped only if you confirm. It refuses the disk it booted from,
removable disks, and boots over PXE. Then remove the stick and reboot.

### Over the network (PXE)

Serve `BOOTX64.efi` from your TFTP or HTTP boot server and chain to it from iPXE, for example:

```
#!ipxe
chain tftp://<boot-server>/BOOTX64.EFI
```

## 4. Access and (optional) token

Kyaotik is built for a **trusted home LAN**. A new node boots **open**: any machine on your network can call it
without a token (`GET /status` shows `"security_posture": "open_unpaired"`). There is no TLS, so never expose
port 8080 to the internet.

To require a token, enroll one with the MCP tool `kyaotik_auth_enroll`. The token is shown **once**; store it
safely (the node keeps only its SHA-256 hash). From then on, send it on every mutating request as
`Authorization: Bearer <token>`, and `/status` reports `locked_token_required`.

Want a node that boots locked instead? Build with `-Dopen-core=false`. The node prints a 6-digit PIN and a
`/P/<pin>` URL as text on the boot console (no QR code). Open that URL or call `kyaotik_auth_pair` `verify_pin`.
Without a screen, call `kyaotik_auth_pair` `initiate`, then unplug the Ethernet cable for ~3 s within 60 s (any NIC).
Then call `kyaotik_auth_enroll`. This path was checked once on real hardware.

By default the node answers only local and private (RFC 1918) addresses and tarpits obvious probes. The stricter
firewall modes (`kyaotik_firewall_configure`: `stealth` / `lockdown`) are off until you turn them on.

## 4b. Give Kyaotik a disk (Kyaotik BFS, optional but recommended)

Kyaotik's filesystem, Kyaotik BFS, is modelled on the BeOS file system: files carry typed attributes you can query,
and smart folders list query results. It runs in RAM and keeps a journal on disk, but **only on a disk that
Kyaotik owns**. Without one, all of this is lost at every reboot:

- files and attributes you write (`kyaotik_write_file`), smart folders, notes, agent state;
- an enrolled token (the node boots open again);
- models staged into NVMe slots (step 5, path B).

Formatting is a one-time step. **It erases the whole disk.** Use a spare or blank SSD, never one with data you
want to keep.

**Easiest: the setup script.** From the repository, on any PC on the same network (Python 3.8+, no packages):

```sh
python tools/kyaotik_setup.py              # finds kyaotik.local; or: python tools/kyaotik_setup.py <node-ip>
python tools/kyaotik_setup.py --check      # look only, change nothing
```

It shows which disk Kyaotik picked, asks you to type that disk's size before it formats anything, asks again
(type `ERASE`) if the disk has a partition table, checks that a file survives, then offers to enroll a token and
to stage a chat model. The manual steps below do the same by hand.

1. **See which disk Kyaotik picked.** It uses the **largest whole disk** the firmware reports, and that can be a
   USB drive. Check before you format:

   ```sh
   curl http://<node-ip>:8080/storage
   ```

   (Add `-H 'Authorization: Bearer <token>'` if you enrolled a token.) Read `model`, `capacity_gb` and
   `controller_type`. If that is not the disk you mean to give away, stop: remove the other disk and check again.

2. **Format it.** Add `-H 'Authorization: Bearer <token>'` if you enrolled a token.

   ```sh
   # A blank disk (no partition table):
   curl -X POST http://<node-ip>:8080/mcp -H 'Content-Type: application/json' \
     -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"kyaotik_storage_format","arguments":{}}}'
   ```

   A disk with a GPT or MBR partition table (it held Windows, Linux, anything) is refused with
   `Disk-Consent Gate: Host GPT/MBR partition detected`. To erase it anyway, pass
   `"arguments":{"confirm_wipe_legacy":true}`. That zeroes the partition tables (both GPT copies), and the disk
   then belongs to Kyaotik. On builds with the Laya safety model, Laya may block this wipe as high-risk; add
   `"sovereign_override":true` only if you are sure it is the right disk.

   A good reply says `"status":"FORMATTED_ONLINE"`. If Laya or the Tier-2 model was loaded from the boot drive,
   it is copied into NVMe slot 0 / slot 1 at the same time.

3. **Check that it sticks.** Reboot the node. The boot console shows
   `[BFS] Valid Kyaotik BFS Superblock detected on physical SSD`. Then write a file, reboot again and read it back:

   ```sh
   curl -X POST http://<node-ip>:8080/mcp -H 'Content-Type: application/json' \
     -d '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"kyaotik_write_file","arguments":{"path":"/kos/notes/hello.txt","content":"hi"}}}'
   # after the reboot:
   curl -X POST http://<node-ip>:8080/mcp -H 'Content-Type: application/json' \
     -d '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"kyaotik_read_file","arguments":{"path":"/kos/notes/hello.txt"}}}'
   ```

What the disk holds: one superblock at LBA 1, the filesystem journal at LBA 20480..36863 (8 MiB) and the model
slots. Other operating systems cannot read it. To use the disk elsewhere again, repartition it with that OS's
tools (this erases the Kyaotik data).

Limits worth knowing: 4096 files and directories, 16 KB per file, 4 MB of file data in total. Attributes are
integers, strings (up to 64 bytes), 32-byte values or 16-number vectors. A write that cannot be journaled
returns `JOURNAL_FULL` instead of success. Details: [ARCHITECTURE.md §10](ARCHITECTURE.md).

## 5. Add a chat model

At boot the chat lane (Tier-2) tries NVMe model slots 3, 7 and 1 (on a Kyaotik-owned disk), then
`\EFI\KYAOTIK\tier2.gguf` on any FAT32 or exFAT volume. It accepts a GGUF or a KSF file: it checks the file's
magic bytes, not its name.

**Raw GGUF** works for these architectures: `qwen2`, `qwen2.5`, `qwen3`, `qwen35`, `qwen3.8`, `llama`,
`mistral`, `spark2_5`, `llada`, `lfm2`, `lfm2moe` and `lfm3`. A good first model is
[Qwen2.5-0.5B-Instruct](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF) (`q8_0`, 676 MB): copy it as
`EFI/KYAOTIK/tier2.gguf`.

**LFM models (LFM2.5-8B-A1B, LFM3-1.7B)** load as raw GGUF (`lfm2moe`, `lfm3`) or as KSF; both give the same
logits. The NVMe staging recipe below uses KSF, so convert for that path. The converter accepts F32, F16, BF16, Q4_0, Q4_1, Q5_0, Q8_0,
Q2_K, Q4_K, Q5_K, Q6_K and NVFP4 tensors (Q4_K_M, Q6_K and Q8_0 GGUFs are fine; Q3_K and IQ* are not).

1. Convert on your PC:

   ```sh
   python tools/gguf_to_ksf.py LFM2.5-8B-A1B-Q4_K_M.gguf -o lfm25-8b-a1b.ksf
   python tools/gguf_to_ksf.py LFM3-1.7B-Q4_K_M.gguf -o lfm3-1.7b.ksf
   ```

2. Put the `.ksf` on the node in **one** of two ways.

   **A. Boot drive (no NVMe needed).** Copy the `.ksf` as `EFI/KYAOTIK/tier2.gguf`. FAT32 limits one file to
   4 GiB minus 1 byte. A bigger model (LFM2.5-8B-A1B Q4_K_M is over 4 GiB) needs either an exFAT volume (one
   file, no 4 GiB limit) or FAT32 parts `tier2.gguf.part0` ... `tier2.gguf.part15` (at most 16 parts, each
   under 4 GiB, joined in order), for example `split -b 3G -d -a 1 lfm25-8b-a1b.ksf tier2.gguf.part`.
   The node reads the whole file into RAM at every boot. A model in NVMe slot 3, 7 or 1 wins over the boot drive.

   **B. NVMe slot over HTTP (persistent).** This needs a disk that Kyaotik owns: do
   [step 4b](#4b-give-kyaotik-a-disk-kyaotik-bfs-optional-but-recommended) first (it erases the disk).

   Serve the `.ksf` over plain HTTP (no HTTPS) from a PC on the node's /24 subnet (or one it can reach through
   its gateway), then stage and load it. Slots 2-7 hold 32 GiB each, slots 0-1 hold 1 GiB.

   ```sh
   python -m http.server 8000          # run in the folder that holds the .ksf
   curl -X POST http://<node-ip>:8080/api/models/stage -H 'Content-Type: application/json' \
     -d '{"slot":"3","url":"http://<pc-ip>:8000/lfm25-8b-a1b.ksf","name":"LFM2.5-8B-A1B","role":"tactical","arch":"lfm2moe","quant":"Q4_K_M"}'
   curl -X POST http://<node-ip>:8080/api/v1/models/load -H 'Content-Type: application/json' -d '{"slot":"3"}'
   ```

   For LFM3-1.7B use slot 7, `"arch":"lfm3"` and `lfm3-1.7b.ksf`. The stage call returns when the copy is done.
   After a reboot the node loads slot 3 (then 7, then 1) by itself. With an enrolled token, add
   `-H 'Authorization: Bearer <token>'` to each call.

   `tools/stage_ksf_udp.py` (UDP staging over port 9999) is an alternative to the HTTP staging above.

`zig build image -- --ksf` (step 3) holds at most 1 GiB in slot 1, too small for both LFM models.
The models we have tested, with speeds, are listed in [RELEASE.md](RELEASE.md#tested-models).

Check that it loaded:

```sh
curl http://<node-ip>:8080/v1/models
```

The list shows only models that can answer right now (for example `reese`, the Tier-2 lane).

## 6. Chat

Kyaotik speaks the OpenAI Chat Completions API, so most clients work if you point them at
`http://<node-ip>:8080/v1` (or `http://kyaotik.local:8080/v1`; the node announces itself over mDNS). Give them your
token as the API key only if you enrolled one. For a quick test in a browser, open `http://<node-ip>:8080/chat`.
Tools written for LM Studio's REST API (`/api/v1/...`) and older LM Studio or Ollama clients work too; see
[RELEASE.md](RELEASE.md#use-it-from-lm-studio-style-and-openai-style-clients).

```sh
curl http://<node-ip>:8080/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"reese","messages":[{"role":"user","content":"Hello!"}]}'
```

- Full conversation history, system prompts, streaming (`"stream": true`) and tool calls are supported
  on this endpoint.
- The Ollama-style `/api/chat` and `/api/generate` endpoints exist too, but they use only the last message.
  Prefer `/v1/chat/completions`.

## 7. Connect an AI agent (MCP)

The node is an MCP server at `http://<node-ip>:8080/mcp` (JSON-RPC 2.0 over HTTP; SSE at `/mcp/sse`).
List its tools:

```sh
curl http://<node-ip>:8080/mcp -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}'
```

Add `-H "Authorization: Bearer <token>"` to these examples only if you enrolled a token.

Tools cover files on the node's own file system, the flow engine, model status, the watchdog, and auth.
Running Wasm needs a `-Dprofile=core` or `-Dwasm=true` build.

## Useful endpoints

| Endpoint | What it does | Token (once enrolled) |
|---|---|---|
| `GET /health` | Status of every subsystem | No |
| `GET /v1/models` | Models that can answer now | No |
| `POST /v1/chat/completions` | OpenAI-style chat | Yes |
| `POST /mcp` | MCP tools | Yes (except read-only status tools) |
| `GET /cockpit`, `/ui` | Browser dashboard | No (page only) |
| `GET /chat` | Browser chat page | No (page only) |
| `POST /v1/forecast` | Time series forecast (`-Dtimesfm=true` builds) | Yes |
| `/api/tier2/adapter` | Load (`begin`/`chunk`/`commit`), show or remove a LoRA adapter | Yes |

Once a token is enrolled, `/api/session`, `/api/bench/sat` and `/api/nv/*` also need it. Every route refuses
cross-site browser form posts (`415`) and requests with a foreign `Host` header (`421`).

## Troubleshooting

- **Nothing at all after boot:** check that the CPU is x86-64-v3 (AVX2). Older CPUs cannot run the image.
- **Nothing on the network:** check that your NIC is supported ([HARDWARE.md](HARDWARE.md)) and that a DHCP
  server answers. Without DHCP the node uses the link-local address `169.254.1.115`.
- **Network drops out or stalls on a Realtek 2.5 GbE card:** after a link blip (cable replug, switch reboot) the
  native driver needs about 5 s to come back. If yours stays offline longer, or stalls under load, rebuild with
  `-Dnet-native-first=false` to use the firmware network driver instead (slower model downloads, otherwise the
  same), and tell us your board and switch.
- **Every call returns 401:** a token is enrolled. Send it as `Authorization: Bearer <token>` (step 4).
- **`/v1/models` is empty:** no model loaded. Check the file name (`tier2.gguf`) and the architecture.
- **Slow answers:** inference runs on the CPU and is limited by memory bandwidth. Smaller or more
  quantized models answer faster.
