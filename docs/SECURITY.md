# Kyaotik Security Model

Kyaotik is small and has no userland, no shell, no SSH and no package manager, which removes
whole classes of attack. It is **not** "unhackable": everything runs in one Ring 0 address
space, so a memory-safety bug in any network-facing parser is a full compromise. This
page says what is protected, how, and what isn't.

## Trust boundaries

| Boundary | Protection |
|---|---|
| LAN → node (read) | Ingress filter: loopback, the node's own subnet and RFC 1918 ranges (`shipping_lan`, the default). IPv6 frames are dropped. Without a token, callers get read-only status tools. |
| LAN → node (write / sensitive read) | Once a token is enrolled: `Authorization: Bearer <token>`. Sessions do not expire on idle (`SESSION_IDLE_TIMEOUT_MS = 0`); rotate with `kyaotik_auth_rotate` or remove with `kyaotik_auth_unenroll`. |
| Browser attacks | A non-GET request from a foreign `Origin` without a JSON body gets `415` (CSRF guard, all routes). A `Host` header that is not the node's IP, `localhost` or its mDNS name gets `421` (DNS rebinding guard). CORS headers go only to `http://localhost`, `http://127.0.0.1` and `http://` IPv4 origins on the node's own subnet (`isAllowedCorsOrigin`), so a browser UI off that subnet cannot read responses cross-origin. |
| Becoming paired | Network enrollment: on an open node, `kyaotik_auth_enroll` issues a token (trust on first use, see [AUTH_AGENT_TOKEN.md](AUTH_AGENT_TOKEN.md)). Physical options (Ethernet cable pulse, chassis button on Intel PCH) exist for `-Dopen-core=false` builds. See [PHYSICAL_PAIRING_SECURITY_BLUEPRINT.md](PHYSICAL_PAIRING_SECURITY_BLUEPRINT.md) for the developer reference. |
| Node → host disks | Disk-consent gate: writes only to a disk Kyaotik owns; a partitioned disk is wiped only with explicit, paired `confirm_wipe_legacy: true`. |
| Node → network (egress) | Upstream inference client pinned at compile time to one host:port. Web fetches follow the allowlist in `/kos/config/egress` (default: `example.com` only, no POST, 16 KiB body cap). |
| Guest code | Wasm interpreter (software isolation). |

## Known gaps

- **No TLS.** The agent key and all traffic are plaintext on the LAN. Anyone who can sniff
  the segment can replay the key until you rotate it. Use a trusted, wired LAN.
- **Outbound HTTPS does not check certificates** (`http_client.zig`, `.ca = .no_verification`).
  A machine in the path can impersonate any upstream server.
- **No hardware privilege separation.** Everything is CPL 0; the 4-ring GDT is not loaded.
- **Firmware stays resident.** Kyaotik runs on top of UEFI boot services and SMM; a
  compromised firmware owns Kyaotik.
- **Open by default.** A default build boots **open** on the LAN until you enroll a token
  with `kyaotik_auth_enroll`. `GET /status` reports `"security_posture": "open_unpaired"` until then,
  and `"locked_token_required"` after. Enroll right after first boot.
- **After enrollment**, these return `401` without the token: file, exec, chat and generate
  routes (`/api/fs/*`, `/api/exec`, `/v1/chat/completions`, `/api/chat`, `/kos/state/…`), model
  load/stage/clear, `/api/session`, `/api/bench/sat`, `/sysinfo`, `/storage`, `/pci`, reboot and
  power routes, `/api/kexec`, and all `/api/nv/*` and `/api/volta/*` GPU routes (bring-up routes
  are POST only). `/`, `/status`, `/health`, the model-list routes and the token-free MCP tools
  stay open.
- **`-Dopen-core=false` boots locked.** The node prints the 6-digit PIN and the `/P/<pin>` URL
  as text on the UEFI boot console (monitor, or serial if the BIOS redirects it). The graphical
  QR screen does not draw (the image is headless). Without a screen, use the cable pulse
  (`kyaotik_auth_pair` `initiate`, then unplug Ethernet for 3 s). Not yet tested on hardware.
- **Optional features stay out of the image.** The wallet CLI, chain mining tools and trading
  flow guests compile only with `-Dfinance=true`.

## Hardening history

- Disk writes gated at `BlockDevice.writeSectors` (ownership), plus backup-GPT wipe on
  consented format. Before this, a boot on a partitioned disk wrote LBA 8192 (the Ghost
  Vault seal), and early builds formatted the largest disk unconditionally.
- ext4 inspector (host files) moved behind pairing on both MCP and REST.
- Fan PWM control moved behind pairing.
- Intel-only MSR and PCH port accesses gated on `GenuineIntel`.

## Reporting

Open a private security advisory on the repository.
