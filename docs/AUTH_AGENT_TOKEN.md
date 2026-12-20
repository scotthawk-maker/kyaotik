# Agent-Token Auth: Operator Runbook (Epoch 76g)

Kyaotik boots **open** (development mode) until an agent token is enrolled. After enrollment it boots in **token mode** on every restart: every tool except a short read-only list requires `Authorization: Bearer <token>`.

The enrollment is stored as the token's **SHA-256** in `/kos/auth/agent_token_sha256` on the Kyaotik-owned NVMe (journaled, survives reboots). The token itself is never stored on the node.

## Check the mode (no token needed)
`kyaotik_auth_status` returns `{"mode":"open|agent_token","enrolled":…,"disk_persistent":…}`.

## Enroll (first time)
1. Make sure every MCP client config can be updated right away. Once enrolled, clients without the token are locked out.
2. Call `kyaotik_auth_enroll`. While open, this is trust-on-first-use, so do it on your LAN.
3. The response contains `agent_token` **once**. Put it straight into each client as `Authorization: Bearer <token>`:
   - your MCP client config (e.g. `.mcp.json` for Claude Code)
   - any bridge script you use (`tools/kyaotik_stdio_bridge.py` must send this header too)
   - your password manager
4. Do not paste the token into chats, logs or commits.
5. Reconnect the MCP clients and confirm `kyaotik_auth_status` reports `agent_token`.

## Rotate ("new token")
Call `kyaotik_auth_rotate` **with the current token**. A new token is returned once, and the old one stops working immediately. Update all clients. (`kyaotik_auth_rotate` refuses if nothing is enrolled, so it can never perform a first enrollment by accident.)

## Command names at a glance
| You want to… | Tool | Needs |
|---|---|---|
| check the mode | `kyaotik_auth_status` | nothing |
| enroll the first token | `kyaotik_auth_enroll` | open node + Kyaotik-owned disk |
| new token (rotate) | `kyaotik_auth_rotate` | current token |
| destroy the token, back to open | `kyaotik_auth_unenroll` | current token |
| end the physical-pairing session (legacy, RAM-only key) | `kyaotik_auth_revoke` | current token |
| re-pair physically (boot-console PIN, cable pulse, or the button on Intel PCH) | `kyaotik_auth_pair` | physical presence |

## Destroy the token (return to open mode)
`kyaotik_auth_unenroll` (requires the current token).

## Recovery (token lost)
The netboot server is the recovery key: only its admin can serve a different kernel.
1. Build the recovery image: `zig build uefi -Doptimize=ReleaseSmall -Dauth-reset=true`
2. Serve it in place of the node's normal EFI file on your netboot server (keep the normal one as `.prev`), then reboot the node. It clears the enrollment at boot and comes up open.
3. Re-deploy the normal image (`zig build uefi -Doptimize=ReleaseSmall`), reboot, and enroll a new token.

Never leave the recovery image deployed: it reopens the node on every boot.

## Token-free tools (read-only)
`kyaotik_status`, `kyaotik_sysinfo`, `kyaotik_net_status`, `kyaotik_boot_log`, `kyaotik_clock_status`, `kyaotik_thermal_status`, `kyaotik_model_list`, `kyaotik_laya_status`, `kyaotik_tier2_status`, `kyaotik_instella_status`, `kyaotik_reese_status`, `kyaotik_vram_inference_status`, `kyaotik_volta_probe`, `kyaotik_auth_status`, `kyaotik_auth_pair`, `kyaotik_auth_challenge` (plus `kyaotik_genomics_status` and `kyaotik_oncology_panel_list` when built with `-Dgenomics`). A tool appears only if its module is in the build.

## Known limits / next steps
- The token travels in plain HTTP on the LAN. Fine at home; TLS or request signing is a later step.
- Kernel handover is **signature-gated** (Epoch 76h, verified on silicon): `kyaotik_kexec_handover`, the stage tool's `execute_now` and `POST /api/kexec` only accept an image whose Ed25519 signature verifies against the key compiled into the running kernel (fingerprint `401d5c8090d48432`, from `src/keys/kexec_ed25519.pub`). Sign with `python tools/kyaotik_sign_kernel.py sign zig-out/bin/BOOTX64.efi` and pass the contents of the `.sig` file as `signature`. **Known bug:** the live staging buffer is 4 MiB, but the default release image is about 5.3 MB, so `kyaotik_stage_kernel` / `kyaotik_kexec_handover` cannot stage it yet (fix planned). Use PXE to deploy until then. The private key lives only in `~/.kyaotik/kexec_ed25519.key`: back it up; losing it means rotating the committed public key and redeploying by PXE.
- Images loaded by firmware at PXE boot are not checked by Kyaotik: protect the netboot host, or use UEFI Secure Boot later.
