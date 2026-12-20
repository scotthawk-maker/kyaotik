# Kyaotik Zero-Trust Physical Presence & Ephemeral Pairing Architecture

> **Historical document (written October 2026).** It does not describe the current release.
> Out of date: bearer tokens do cross the LAN in plaintext HTTP headers (`Authorization: Bearer`, and once on `kyaotik_auth_enroll`), the graphical PIN/QR screen does not draw in the current image (`uefi_boot.zig` never assigns `global_fb`), so a locked boot prints the PIN and `/P/<pin>` URL as text on the UEFI boot console instead, the default build (`-Dopen-core=true`) boots open until an agent token is enrolled, and `rejectUnpaired` now checks enrolled token hashes too.
> Current docs: [README](../README.md), [ARCHITECTURE](ARCHITECTURE.md), [SECURITY](SECURITY.md).

## Developer Reference Specification & Implementation Blueprint

---

## 1. Executive Philosophy: Core vs. Extension

Kyaotik adheres to a strict foundational design principle:
> **The Core Must Remain Pristine, Sovereign, and Unencumbered.**

* **The Core (`OPEN_SOVEREIGN_CORE`)**:
  * Zero mandatory PIN friction.
  * Direct, immediate boot into live telemetry and WebMCP servicing.
  * Unencumbered access for local development, rapid prototyping, and private air-gapped homelabs.
  * The fundamental bare-metal foundation given freely to the world.

* **The Extension ("The Physical-Presence Shield")**:
  * An optional, highly defensible security posture for high-value deployments (clinical oncology analyzers, cryptographic custody vaults, autonomous high-frequency desks).
  * Enforces **Physical Zero-Trust**: No network agent—no matter how privileged on the LAN—can execute mutators, reboots, or memory modifications without physical human presence at the chassis.

---

## 2. Threat Model & Design Invariants

Standard software OS authentication relies on passwords, SSH keys, or TLS certificates stored in filesystem files. In bare-metal Ring 0 unikernels, these credentials introduce credential-leak and cold-boot vulnerability vectors.

The Physical-Presence Shield enforces four immutable hardware invariants:

```
+-------------------------------------------------------------------------+
|                        OUT-OF-BAND AIR GAP                              |
|                                                                         |
|  [ Physical Screen (GOP) ]         [ Human Physical Senses ]           |
|   Visual PIN: [ 8 4 9 2 0 1 ]  ---> Eyes read screen                    |
|   QR Code: URL + Challenge    ---> Phone camera scans                   |
+-------------------------------------------------------------------------+
                                         |
                                         v
+------------------------+      +-------------+
| Physical Hardware NIC  |      | LAN Network |
| RJ45 Unplug (>= 2.5s)  |  OR  | Phone / CLI |
| & Reconnect Pulse      |      | Submits PIN |
+------------------------+      +-------------+
                                         |
                                         v
+-------------------------------------------------------------------------+
|                        IN-KERNEL VALIDATION                             |
|                                                                         |
| 1. Constant-Time Verification: std.crypto.timing_safe.compare           |
| 2. Ephemeral Self-Destruct:   @memset(&global_pairing_pin, 0)           |
| 3. Ring 0 Token Generation:   128-bit RDRAND -> "kyaotik_agent_<32 hex>"   |
| 4. Quarantine Unlock:         Unlocks Mutators, Reboots & State Writes  |
+-------------------------------------------------------------------------+
```

### Invariant 1: Out-of-Band Optical Handshake
Authentication tokens are never transmitted across the network in plaintext. Instead, hardware entropy (`RDRAND` / `CSPRNG`) generates an ephemeral 6-digit visual PIN and renders it directly onto the UEFI Linear Framebuffer (`UEFI_GRAPHICS_OUTPUT_PROTOCOL`). Only someone with physical sight of the monitor can perceive it.

### Invariant 2: Ephemeral Self-Destruction (Burn-After-Reading)
The pairing credentials exist strictly in volatile DRAM for a limited lifecycle:
* **Single-Use Redemption**: The instant a valid PIN is submitted, `@memset(&global_pairing_pin, 0)` zeros out the memory buffer. Replay attacks are mathematically impossible.
* **Lockout Budget**: Rate-limited to exactly 3 attempts (`MAX_PAIRING_ATTEMPTS = 3`). Invalid attempts exhaust the budget and lock the node into quarantine until physically reset.

### Invariant 3: Constant-Time Validation
All token and PIN comparisons utilize constant-time primitives:
```zig
pub fn constantTimeEql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    return std.crypto.timing_safe.compare(u8, a, b, .little) == .eq;
}
```
This guarantees zero timing side-channel leakage across LAN switches and Wi-Fi hops.

### Invariant 4: Proof-of-Physical-Presence (Air-Gap Verification)
For completely headless setups without monitors, the kernel verifies physical access via the **Ethernet Cable Pulse**:
- The operator unplugs the copper RJ45 cable for $\ge 2.5\text{ seconds}$ and reconnects. The kernel PHY driver observes the physical carrier drop and recovery, proving physical access to the chassis.

---

## 3. Reference Implementation Recipe

For developers building high-security appliances on top of Kyaotik, the modular pairing system requires three architectural hooks:

### Step 1: Define the Quarantine Guard (`http.zig`)
Split endpoints into safe read-only observers and guarded mutators:
```zig
fn rejectUnpaired(self: *HttpServer, req: HttpRequest, res_buf: []u8) !?usize {
    // 1. Bypass if running under Open Sovereign Core
    if (self.isUnencumbered()) return null;

    // 2. Enforce Bearer Token on Protected Mutators
    const tok = req.auth_token orelse "";
    if (!self.agent_paired or !constantTimeEql(tok, self.getAgentPairingKey())) {
        return try formatHttpResponse(401, "Unauthorized", "application/json", 
            "{\"error\":\"AUTH_TOKEN_REQUIRED\"}", res_buf);
    }
    return null;
}
```

### Step 2: Implement Ephemeral Verification & Self-Destruct (`physical_auth.zig`)
```zig
pub fn verifyPin(candidate: []const u8) bool {
    if (global_pairing_attempts >= MAX_PAIRING_ATTEMPTS) return false;
    if (global_pairing_pin[0] == 0) return false; // Already zeroed

    if (constantTimeEql(candidate, &global_pairing_pin)) {
        // Human Verified: Unlock Node & Zero Secret
        speaker_mod.beepPairingConfirmed();
        @memset(&global_pairing_pin, 0); // Self-Destruct
        return true;
    }

    global_pairing_attempts += 1;
    return false;
}
```

### Step 3: Zero-Backdoor Compile-Time Gate
Ensure backdoors cannot be preserved in production binaries:
```zig
pub const DEV_BACKDOOR_KEY: ?[]const u8 = if (builtin.is_test)
    "kaos_dev_backdoor_2026"
else
    null; // Stripped completely by LLVM dead-code elimination
```

---

## 4. Verification & Audit Trail

| Test Scenario | Input / Vector | Expected Response | Observed Silicon Result |
|---|---|---|---|
| **Passive Telemetry** | `GET /sysinfo` | `200 OK` (Hardware Specs) | ✅ Allowed |
| **Simulated Token Guess** | `POST /mcp` + Random Bearer | `401 Unauthorized` | ✅ Blocked |
| **Replay Old PIN** | `POST /pair` + Used PIN | `Invalid 6-digit PIN` | ✅ Blocked (Self-Destructed) |
| **Remote Reboot Exploit** | `POST /api/reboot` (No Token) | `AUTH_TOKEN_REQUIRED` | ✅ Blocked |
| **Dev Backdoor in Prod** | `bypass_key="kaos_dev..."` | `AUTH_TOKEN_REQUIRED` | ✅ Blocked (Stripped) |

---

## 5. Summary

By keeping the **Core unencumbered** and providing this **Physical-Presence Shield as a modular pattern**, developers get the best of both worlds:
1. **Pristine Bare-Metal Hackability**: Anyone can flash Kyaotik, connect an agent, and build custom tools in seconds.
2. **Hardened Clinical & Enterprise Defense**: When shipping regulated medical, defense, or high-stakes financial appliances, teams can enable the Physical-Presence Shield for military-grade hardware zero-trust.
