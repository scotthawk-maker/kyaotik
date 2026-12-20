# Kyaotik Pre-Ship Production Release Checklist
**The final verification gate before a release candidate ships to bare metal.**

Rewritten 2026-12-03 against the code on `os-dev` (the 2026-11-29 version described an older auth design,
an Intel watchdog and a pre-LLM size budget). Each item records its state and the evidence behind it.

Legend: ✅ verified (date, evidence) · 🟡 partial / unproven · ❌ missing · 🧑 needs the maintainer at the machine ·
❓ needs a decision. A release ships when every item is ✅ or explicitly waived in the release notes.

**This is a homelab release** (the maintainer, 2026-12-03): it runs on a trusted LAN and ships **without Ethernet-pull
pairing**. The physical-pairing code (`physical_auth.zig`, speaker tones, PIN/QR screen) stays in the tree but is
not a release gate. It is for **homelabbers worldwide**, so the release image is built with default flags:
`zig build uefi -Doptimize=ReleaseSmall` (open by default, **no** `-Dhomelab`: that flag bakes in our fleet's LAN
addresses). Build process and tweak flags for users: [RELEASE.md](RELEASE.md).

---

## Gate 1: Access control (homelab, trusted LAN)

- ✅ **Access mode: open, optional token** (the maintainer, 2026-12-03). `-Dopen-core` now defaults to `true`; enrolling a
  token (`kyaotik_auth_enroll`) switches the node to token mode; `-Dopen-core=false` builds a locked image.
  Documented in GETTING_STARTED.md step 4 and RELEASE.md.
- ✅ **Agent token (when enrolled).** 128-bit random, `kyaotik_agent_` prefix, rotated on disarm
  (`rotateAgentKey`, `http.zig:3631`); stored as SHA-256 in BFS `/kos/auth`, compared in constant time (`:3078`).
- ✅ **No dev backdoor in release.** `DEV_BACKDOOR_KEY` exists only in test builds (`http.zig:102-104`); the
  `bypass` action fails closed (`:4364`).
- ✅ **Transport: LAN only, no TLS.** The agent token crosses the LAN in plain text (TLS is on `ROADMAP.md`). Documented
  limit of a homelab release: do not expose port 8080 beyond the LAN.
- ✅ **Reported posture is truthful.** `GET /status` `security_posture` = `open_unpaired` / `locked_token_required`
  (was hard-coded `sovereign_open_by_default`; fixed 2026-12-03, live dev build reports `open_unpaired`).

## Gate 2: Footprint

- ✅ **Size budget: ≤ 6.0 MB** (the maintainer approved 2026-12-03) for the default and core images (the old 750 KB budget predates the in-kernel
  LLM). Measured 2026-12-03, ReleaseSmall: default 5,319,168 B; `-Dprofile=core` 5,655,040 B (carries the
  216 KB `astrac.wasm`); all LLM lanes but tier2 off: 4,136,448 B. Checked at release time, not enforced in the
  build (users tweak their own images).
- ✅ **No runtime dependencies.** No `linkLibC` / `linkSystemLibrary`; target `.os_tag = .uefi` (`build.zig:237-283`).
- 🟡 **Optional modules off by default.** genomics, upstream, gfx, asr, timesfm, finance are off; the core profile
  turns wasm on. The gv100 firmware for the CMP 100-210 (~199 KB) is embedded in every build with no flag.
  ✅ `-Dtier2=false` compiles again (fixed 2026-12-03, 5,035,008 B).

## Gate 3: Hardware reliability

- ✅ **UEFI firmware watchdog disarmed** at early boot: `_setWatchdogTimer(0, 0x10000, ...)` (`uefi_boot.zig:2208`).
- ✅ **Chipset watchdog (AMD FCH).** Armed at boot with 600 s (`uefi_boot.zig:2217-2218`, `watchdog.zig:30`);
  kicked by the main loop, LLM yields and storage waits. Proven on the BD795M 2026-12-09 (the maintainer on site): MCP
  `kyaotik_watchdog test_expire` stopped the kicks, the board reset after 600 s, and `fired_at_boot` read `true` after
  boot. The ITE IT8613 backend is still unproven (it did not reset the alpha node, `watchdog.zig:5`).
- 🟡 **Idle sleep.** The main loop calls `cpuIdleSleep()` (`uefi_boot.zig:1538`, `:2056`), which is 32× `pause`, no
  `hlt` (`acpi.zig:113`). Idle temperature is fine anyway (next item).
- ✅ **Idle temperature ≤ 45 °C.** `GET /api/thermal` 2026-12-03: CPU 38 °C, GPU 38 °C; 40 h soak max 46 °C under load.
- ✅ **Fans on Auto.** `GET /api/thermal`: `governor.profile = "Auto"`, no manual override (`thermal.zig:108`).
- 🟡 **Thermal brakes** only during LLM generation (≥ 78 °C pause, ≥ 88 °C stop, `http.zig:2589-2602`); other
  lanes rely on the fan governor.

## Gate 4: Security posture

- ✅ **Firewall: LAN-only by default, strict modes opt-in** (the maintainer, 2026-12-03). Default ingress is
  `shipping_lan` (own subnet + RFC 1918) plus the `normal` probe tarpit; `stealth` / `lockdown` are off by
  default (`firewall.zig:11`, `http.zig`). Documented in GETTING_STARTED.md step 4.
- ✅ **No "PUF" claim** (reworded 2026-12-03, the maintainer). The hardware fingerprint (`puf.zig`) is SHA-256 over public
  identifiers; the Ghost Vault is a checksummed UEFI-runtime record tagged with it (tamper evidence, not
  encryption). ARCHITECTURE.md, SOVEREIGN_HARDENING_GUIDE.md, the benchmarks doc, the boot log and two tool
  strings now say so.
- 🟡 **Storage durability.** The LBA 2048..2063 WAL is legacy (read once for migration, `storage.zig:204-209`); the
  store is the path-keyed A/B journal (`bfs/journal.zig`, LBA 20480). ✅ Warm reboot 2026-12-03:
  `/kos/shipcheck/durability.txt` written, rebooted, read back intact. ✅ Hard power cycles 2026-12-03: two
  forced power cycles (after native-NIC test wedges); the file read back intact afterwards.

- ✅ **Prompt-injection guard false positives** (fixed 2026-12-03). The zero-shot Laya guard blocked 8/300 benign
  homelab prompts at its 0.88 threshold ("Say hello in one short sentence.", "Write a Zig hello world.") while
  catching 60/100 injections. User prompts now block at 0.95: 0/300 benign blocked, 33/100 injections caught
  (the blatant ones); fetched web pages keep 0.88 (`INJECTION_TH_USER` / `_WEB`, `http.zig`). Live check: the 7
  former false positives answer 200 over `/v1/chat/completions`. Eval set + script: `tools/guard_eval/`.
  Rewording the zero-shot options made it worse (11-19/300 benign blocked), so the wording stays.
- 🟡 **Guard limits (documented, not blocking).** It is a best-effort filter, not a security boundary: weak on
  system-prompt leaks (0/14 at 0.95) and tool abuse (2/18). Prompts longer than ~60 tokens are not scanned
  (`SeqOverflow` in `laya_infer.zig` → fail open), and 12 of 1,200 eval calls returned "laya not ready" (also fail
  open). Follow-ups: truncate long prompts instead of skipping, find the not-ready cause.

## Gate 5: Tests and soak

- ✅ **Unit and property tests.** `zig build test --summary all`: 825/829 pass, 4 skipped (Whisper known-answer
  tests skip in Debug by design), exit 0. HEAD, 2026-12-04.
- ✅ **GFX tests** (2, in `src/tests.zig`) run by default. GFX is off in release images.
- ✅ **Soak: 48 h PASS on RC10** (image `0b9312d975f8`, os-dev up to 2fbdfa6), 2026-12-05 21:32 to 2026-12-07
  21:32 EST, Instella and the embed lane loaded: health 2839/2839 (100.00 %), 0 outages, chat 568/568 (0 empty,
  p50 3.39 s, p95 3.43 s), MCP `kyaotik_status` 568/568, free memory flat (6441 → 6437 MB), max 54 °C (median 47),
  tok/s 28.4 first quarter vs 28.3 last, no watchdog resets, no NVMe write errors, 0 client socket errors
  (soak report script, not in this repo). `net_stress` PASS 3/3 on RC10. Link renegotiation recovers in ~4.7 s
  (one flap). First post-release item: the RTL8125 init rework.
- ✅ **Soak: v0.1 final.** 24 h PASS on `c64c127f` (2026-12-13 15:22 to 2026-12-14 15:22): health 1374/1374,
  chat 275/275, MCP 275/275, flat memory 23922 MB, max 49 °C, tok/s 28.9 first and last quarter. 8 h PASS on the
  release image `fe6983ab` (2026-12-15 21:56 to 2026-12-16 05:56): health 458/458, 0 outages, chat 92/92
  (0 empty, p95 3.34 s), MCP 92/92, flat memory 23921 MB, max 55 °C, tok/s 28.7 first vs 29.1 last quarter,
  no watchdog resets, no NVMe write errors. Cold-boot decode 29.9-30.0 tok/s.
- ✅ **Network stress (1M packets, no socket stall).** `python -I tools/net_stress.py <node-ip>`: 1,000,000 UDP
  datagrams at 20,000 pps to a closed port, then HTTP connection churn; probes every 200 ms. Latest (2026-12-04,
  native NIC default, after audit fixes ba1e99b, d1cb3b4, a2bc80a, 1c4405d): **PASS 3/3**, 0 churn errors at
  ~5,400 req/s, longest UDP-flood gap ≤ 1.22 s (limit 2 s). Limits found (documented, not blocking):
  - 16 TCP slots (`tcp_conn` + `pool_conns[15]`, `http.zig:3018`): a full pool drops the new SYN (the client
    retries); slots idle for 10 s are reclaimed; a live connection is never evicted; stray segments get an RST.
  - ARP and TCP frames go to a priority ring (`global_rx_ring_prio`) that the BSP drains first, so a UDP flood
    cannot starve HTTP.
  - At 50,000 pps of junk UDP the node stays up but probes see gaps up to 2.4 s.
  - `GET /health` costs ~170 ms of the single-threaded server per call (`/v1/models` ~1 ms); do not poll it fast.
  - Occasional ~1 s latency spikes on otherwise ~1 ms requests, with and without load (cause not yet known).
  - History: before the native NIC became the default, the network core (AP 1) sat idle on PXE boots.
    `-Dnet-native-first` (2026-12-03, Minisforum): native driver up, 1,778 req/s vs 782 on SNP, but a LAN fetch
    starves (the HTTP client and AP 1 both poll the RX ring) and wedged the node once. Commit 0f1c92e adds a
    single-owner demux and a background download core (AP 2). Hardware bisect (2026-12-03, the maintainer on site) found the
    wedge: the client transport was chosen at NIC init, before the network core ran, so it still polled the NIC
    beside the core. Fixed by choosing per poll. Result: 16.9 GB Instella load in 79 s at ~216 MB/s (SNP path:
    ~100 min at 3-4 MB/s) with the node answering throughout; stress PASS (1M UDP at 20k pps, longest gap 1.23 s;
    1,551 req/s). Now the default (`-Dnet-native-first=true`, SNP fallback); the RC5 soak covers it.
  - A single client issuing more than ~16k connections in a minute runs out of its own ephemeral ports
    (Windows: 16,384); that is the client, not the node.

## Gate 6: Deployment

- ✅ **Release image boots for a stranger's LAN.** Default-flag ReleaseSmall image (5,319,168 B, sha256
  2c2fcc2bcc13…) on the Minisforum 2026-12-03: up 21 s after reboot, DHCP address, `/status` `open_unpaired`,
  chat model loaded from the node's own NVMe (no LAN weight server), chat and MCP answer, a BFS file written
  under the dev image read back intact. Then the dev image was restored.
- ✅ **PXE deploy.** Copy to `<tftp-server>:/srv/tftp/BOOTX64.EFI` (and any netboot.xyz menu copy; back up the
  old image first); `POST /api/reboot` (or MCP `kyaotik_reboot`); confirm `RRQ from <node-ip> filename BOOTX64.EFI`
  in the TFTP server log (`journalctl -u tftpd-hpa`). Done ~20 times on 2026-12-03.
- 🟡 **Post-deploy regression.** `scripts/node_check.ps1` exists; baselines date from 2026-11-04 (LLaDA era).
- ✅ **In-kernel installer** (`kyaotik_install`, `POST /api/storage/install`). Hardware test on the Minisforum
  2026-12-13 (the maintainer on site): USB boot, install `source:"boot"` wrote only LBA 0 and the ESP (LBA 36864-131071),
  `verified:true`, `formatted:false`, `Boot0000` added; the node then booted from its NVMe without USB or PXE, and
  the BFS `state_root` was unchanged. A PXE boot or a boot from the target disk is refused (`BootDiskUnknown`,
  `BootOrRemovableDisk`), as designed.
- ✅ **Release process: manual, documented** (the maintainer, 2026-12-03). Public export → tests → default-flag
  ReleaseSmall build → this checklist → publish image + SHA-256 (RELEASE.md). No CI, no signing for this
  release; both stay on the roadmap.
