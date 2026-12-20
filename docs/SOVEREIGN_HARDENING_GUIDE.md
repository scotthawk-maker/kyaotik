# Kyaotik Sovereign Hardening Guide
**The Operator's Responsibility & Security Playbook**

> **"The OS empowers the operator. The operator protects the OS."**

---

## 1. The Sovereign Contract: Open-by-Default

Kyaotik is deliberately engineered as an **open-by-default, zero-friction sovereign appliance unikernel**. 

### Why It Boots Open
- **Instant Pair Programming:** When you boot Kyaotik on bare-metal hardware, you can query hardware, stream graphics, and dispatch WebMCP JSON-RPC tools instantly without fighting credential walls, expired certificates, or forgotten setup wizards.
- **Ring-0 Direct Hardware Authority:** There is no userland/kernel split (`Ring-3` vs `Ring-0`), no PAM authentication daemon, and no background systemd overhead.
- **Operator Sovereignty:** The OS does not attempt to babysit or nanny the operator. You own the silicon, you control the bus.

### The Security Reality
Because Kyaotik runs in Ring-0 with unauthenticated access upon first boot:
- **Port `:8080` (HTTP / WebMCP)** provides full hardware introspection, file operations, and execution authority.
- **Port `:9999` (UDP / GCMD)** provides direct blitting to the display. It exists only in builds made with `-Dgfx=true` (default off).
- **If this node is exposed to an untrusted network or public WAN, it represents total root-level remote control.**

**Hardening this node before production deployment is strictly the operator's responsibility.**

---

## 2. The 5-Step Operator Hardening Playbook

Follow this checklist to transition a development Kyaotik node into a hardened production appliance.

```
+-----------------------------------------------------------------------+
|                       OPERATOR HARDENING LADDER                       |
|                                                                       |
|  [5] Physical Enclosure & UEFI Password Locks                         |
|  [4] Ghost Vault + Hardware Fingerprint (kyaotik_ghost_seal)           |
|  [3] In-Kernel IP Access Control (kyaotik_firewall_configure)             |
|  [2] Agent Token Enrollment (kyaotik_auth_enroll)                       |
|  [1] Strict VLAN & Network Boundary Isolation (NEVER EXPOSE TO WAN)   |
+-----------------------------------------------------------------------+
```

---

### Step 1: Strict Network Boundary & VLAN Isolation (Critical)

**Rule #1: NEVER expose Kyaotik directly to the public internet (WAN).**

1. **Dedicated Management VLAN:**
   - Place the Kyaotik node (`<node-ip>`) on a segregated private management VLAN.
   - Do not bridge Kyaotik onto guest WiFi or untrusted general LAN segments.
2. **Router / Firewall Drop Rules (UniFi / pfSense / OPNsense):**
   - Configure your gateway firewall to block all inbound WAN traffic to port `:8080` (and `:9999` on `-Dgfx=true` builds).
   - Restrict inbound connections on port `:8080` solely to trusted control stations (`<admin-pc-ip>`, `<netboot-server-ip>`).
3. **No External Port Forwarding:**
   - If remote access is required outside the homelab, route strictly through WireGuard or Tailscale terminating on an edge gateway, never directly on Kyaotik.

---

### Step 2: Agent Token Enrollment

The homelab release boots open on your LAN. To require a token:

1. **Enroll a token:** call the MCP tool `kyaotik_auth_enroll`. The 128-bit token is shown **once**; store it
   safely. The node keeps only its SHA-256 hash and compares presented tokens in constant time.
2. **Use it:** send `Authorization: Bearer <token>` on every mutating request.
3. **Verify:** `GET /status` reports `"security_posture": "locked_token_required"` (an open node reports
   `open_unpaired`).

There is no TLS: the token crosses the LAN in plain text, which is why step 1 (network isolation) comes first.

---

### Step 3: In-Kernel IP Filtering & Firewalling

Kyaotik has two in-kernel filters (`src/kernel/http.zig`, `src/kernel/firewall.zig`). There is **no custom IP allowlist**; do per-host restriction on your router (step 1).

1. **Ingress subnet filter (always on):** accepts loopback, the node's own subnet and RFC 1918 ranges
   (`shipping_lan`). IPv6 is not implemented: IPv6 frames are dropped.
2. **`kyaotik_firewall_configure`** takes these arguments:
   - `mode`: `normal` (default: allow, tarpit known exploit-probe paths), `stealth` (drop all callers
     without an active SPA knock), or `lockdown` (drop everything outside loopback and the node's own subnet).
   - `ban_ip` / `unban_ip`: an IPv4 address to ban or unban.
   - `trusted_key`: a 64-hex-digit Ed25519 public key for SPA knocks.
   - **Caveat:** `lockdown` and the always-trusted range use the node's own subnet (its IP and
     netmask, or /24 if the netmask is unknown). Hosts on that subnet bypass bans and `stealth`.
3. **Audit Rules:**
   - Run `kyaotik_firewall_status` to inspect dropped packet counters and active ingress rules.

---

### Step 4: Ghost Vault and Hardware Fingerprint

Kyaotik tags its Ghost Vault with a hardware fingerprint and keeps its file system in a crash-consistent journal.

1. **Ghost Vault:**
   - `kyaotik_ghost_seal` keeps a checksummed record in firmware-reserved UEFI runtime memory that survives warm
     reboots. It is tagged with the hardware fingerprint (a hash of public hardware identifiers), so restoring
     it on different hardware is detected. This is tamper evidence, not encryption: anyone who knows those
     identifiers can recompute the fingerprint, so do not rely on it to protect secrets from someone holding
     the disk.
2. **Crash-Consistent Journal:**
   - The file system commits through an A/B journal on the NVMe drive (`bfs/journal.zig`). A file written
     before a reboot reads back intact.

---

### Step 5: Physical Hardware & UEFI BIOS Security

Because Kyaotik operates in Ring-0 flat memory, physical access equals total control.

1. **UEFI BIOS Password:**
   - Set an administrative password in the Dell OptiPlex / Minisforum BIOS to prevent unauthorized boot menu overrides.
2. **Disable Intel AMT / vPro Web Consoles:**
   - If Intel Active Management Technology (AMT) is present, change the default MEBx password or disable AMT web access if not monitored.
3. **Secure Boot & PXE Pinning:**
   - Restrict PXE booting to your own TFTP server (`<tftp-server>`).
   - Secure physical ethernet jacks in a locked homelab rack or cabinet.

---

## 3. Security Posture Verification

At any time, query the node's live security posture via HTTP:

```bash
curl -s http://<node-ip>:8080/status | jq .security_posture
```

- `"open_unpaired"`: No token enrolled. Accessible immediately. Enroll a token (step 2) before production.
- `"locked_token_required"`: Token enrolled (or a `-Dopen-core=false` build). Sensitive routes need the token.

---

**Summary**: Kyaotik gives you immediate, unconstrained access to raw hardware. Keep the initial boot frictionless, but enforce defense-in-depth at the network perimeter.
