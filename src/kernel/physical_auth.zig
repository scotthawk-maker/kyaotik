const std = @import("std");
const speaker_mod = @import("speaker.zig");
const agent_mod = @import("agent.zig");
const keystore_mod = @import("../wallet/keystore.zig");
const cpuid = @import("cpuid.zig");

// ============================================================================
// KYAOTIK PHYSICAL PROOF-OF-PRESENCE & ETHERNET PULSE HANDSHAKE SUBSYSTEM
// Zero-SMM, Headless-Friendly Authentication via Physical RJ45 Cable Pulse
// ============================================================================

pub const PhysicalAuthMethod = enum {
    none,
    ethernet_pulse,
    dev_backdoor,
    mock_test,
    visual_pin,
    qr_scan,

    pub fn asString(self: PhysicalAuthMethod) []const u8 {
        return switch (self) {
            .none => "NONE",
            .ethernet_pulse => "ETHERNET_CABLE_PULSE",
            .dev_backdoor => "DEV_BACKDOOR_BYPASS",
            .mock_test => "MOCK_TEST",
            .visual_pin => "VISUAL_PIN_CONFIRMED",
            .qr_scan => "MOBILE_QR_PAIR_CONFIRMED",
        };
    }
};

pub const PhysicalAuthState = struct {
    pairing_window_active: bool = false,
    pairing_deadline_ms: u64 = 0,
    cable_down_at_ms: ?u64 = null,
    cable_down_seen: bool = false,
    auth_confirmed: bool = false,
    method: PhysicalAuthMethod = .none,

    // Mock hook for unit testing
    mock_trigger_confirmed: bool = false,
};

pub var global_physical_auth: PhysicalAuthState = .{};
/// Ephemeral 6-digit pairing PIN. All-zero means disarmed; it is armed only by
/// randomizePin() (at boot for the first-run pairing screen, or by initiatePairing).
pub var global_pairing_pin: [6]u8 = [_]u8{0} ** 6;
pub var global_pairing_attempts: u8 = 0;
pub const MAX_PAIRING_ATTEMPTS: u8 = 3;

pub const MIN_CABLE_DOWN_MS: u64 = 2500; // 2.5s minimum deliberate human unplug duration
pub const MAX_CABLE_DOWN_MS: u64 = 60_000; // 60s maximum reconnect window

/// Randomizes the 6-digit visual PIN from hardware entropy (RDRAND/CSPRNG)
pub fn randomizePin() void {
    const seed = keystore_mod.secureRandomSeed();
    const val = std.mem.readInt(u32, seed[0..4], .little) % 1_000_000;
    _ = std.fmt.bufPrint(&global_pairing_pin, "{d:0>6}", .{val}) catch {};
}

/// Arms the physical touch / Ethernet pulse pairing window
pub fn initiatePairing(now_ms: u64) void {
    global_physical_auth.pairing_window_active = true;
    global_physical_auth.pairing_deadline_ms = now_ms + 60_000;
    global_physical_auth.cable_down_at_ms = null;
    global_physical_auth.cable_down_seen = false;
    global_physical_auth.auth_confirmed = false;
    global_physical_auth.method = .none;

    // Keep the PIN the operator is looking at: the boot-time pairing screen shows it, and
    // silently replacing it here would make the displayed PIN fail. Only issue a fresh PIN
    // (with a fresh attempt budget) once the current one is used up or locked out; the new
    // PIN is shown in the pairing banner (framebuffer.renderPairingFingerprint).
    if (global_pairing_pin[0] == 0 or global_pairing_attempts >= MAX_PAIRING_ATTEMPTS) {
        randomizePin();
        global_pairing_attempts = 0;
    }

    // Play ready chime (150ms 880 Hz tone)
    speaker_mod.beepReadyToPair();
}

/// Called inside the hardware NIC polling loop with live PHY link state.
/// State transition:
/// 1. Window active and link drops (cable unplugged) -> records cable_down_at_ms
/// 2. Link recovers after >= MIN_CABLE_DOWN_MS (2.5s) -> AUTHENTICATED!
/// 3. Sub-second link bounce (<2.5s) -> treated as PHY flap/noise, ignored.
/// 4. now_ms >= pairing_deadline_ms -> window expires, pairing disarmed.
pub fn updateLinkState(is_link_up: bool, now_ms: u64) bool {
    if (global_physical_auth.mock_trigger_confirmed) {
        global_physical_auth.mock_trigger_confirmed = false;
        global_physical_auth.pairing_window_active = false;
        global_physical_auth.auth_confirmed = true;
        global_physical_auth.method = .mock_test;
        speaker_mod.beepPairingConfirmed();
        return true;
    }

    if (!global_physical_auth.pairing_window_active or global_physical_auth.auth_confirmed) {
        return false;
    }

    // Check pairing deadline expiration
    if (now_ms >= global_physical_auth.pairing_deadline_ms) {
        global_physical_auth.pairing_window_active = false;
        global_physical_auth.cable_down_at_ms = null;
        global_physical_auth.cable_down_seen = false;
        return false;
    }

    if (!is_link_up) {
        // Physical disconnect detected: record timestamp of drop
        if (global_physical_auth.cable_down_at_ms == null) {
            global_physical_auth.cable_down_at_ms = now_ms;
            global_physical_auth.cable_down_seen = true;
        }
    } else if (global_physical_auth.cable_down_at_ms) |down_at| {
        const down_duration = now_ms -| down_at;
        if (down_duration >= MIN_CABLE_DOWN_MS and down_duration <= MAX_CABLE_DOWN_MS) {
            // Human plugged the RJ45 cable back in after >=2.5s: Physical Presence Verified!
            global_physical_auth.pairing_window_active = false;
            global_physical_auth.auth_confirmed = true;
            global_physical_auth.method = .ethernet_pulse;
            global_physical_auth.cable_down_at_ms = null;
            global_physical_auth.cable_down_seen = false;

            speaker_mod.beepPairingConfirmed();
            agent_mod.global_agent.recordThought("Physical Ethernet Cable Pulse Verified. Agent Paired.");
            return true;
        } else {
            // Sub-second noise, PHY flap, or renegotiation (<2500ms): ignore & reset
            global_physical_auth.cable_down_at_ms = null;
            global_physical_auth.cable_down_seen = false;
        }
    }

    return false;
}

/// Allows dev backdoor bypass
pub fn triggerDevBackdoor() void {
    global_physical_auth.pairing_window_active = false;
    global_physical_auth.auth_confirmed = true;
    global_physical_auth.method = .dev_backdoor;
    speaker_mod.beepPairingConfirmed();
}

pub fn constantTimeEql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    return std.crypto.timing_safe.compare(u8, a, b, .little) == .eq;
}

/// Verifies 6-digit visual/QR PIN. Rate limited to MAX_PAIRING_ATTEMPTS.
pub fn verifyPin(candidate: []const u8, is_qr: bool) bool {
    if (global_pairing_attempts >= MAX_PAIRING_ATTEMPTS) {
        return false;
    }

    // Disarmed PIN (never randomized, or self-destructed after use) accepts nothing
    if (global_pairing_pin[0] == 0) return false;

    // Malformed candidates cannot match and do not consume the attempt budget,
    // so a remote caller cannot lock out the physical PIN flow with junk requests.
    if (candidate.len != 6) return false;
    for (candidate) |ch| {
        if (!std.ascii.isDigit(ch)) return false;
    }

    if (constantTimeEql(candidate, &global_pairing_pin)) {
        global_physical_auth.pairing_window_active = false;
        global_physical_auth.auth_confirmed = true;
        global_physical_auth.method = if (is_qr) .qr_scan else .visual_pin;
        speaker_mod.beepPairingConfirmed();
        agent_mod.global_agent.recordThought(if (is_qr) "Mobile QR Code Pair Verified. Agent Paired." else "Visual 6-Digit PIN Verified. Agent Paired.");
        // Zero out ephemeral PIN (self-destruct after successful pairing)
        @memset(&global_pairing_pin, 0);
        return true;
    }

    global_pairing_attempts += 1;
    return false;
}
