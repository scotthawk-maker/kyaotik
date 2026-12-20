//! Signed kexec handover (Epoch 76h).
//!
//! Kyaotik hands over to a live-staged kernel (kaos_stage_kernel + kaos_kexec_handover, the stage tool's
//! execute_now shortcut, or POST /api/kexec) only when an Ed25519 signature over the exact staged
//! bytes verifies against the public key compiled into the running kernel. The private key lives only
//! on the build machine (tools/kyaotik_sign_kernel.py, ~/.kyaotik/kexec_ed25519.key).
//!
//! Scope: this guards the live-swap path. Images loaded by firmware at PXE boot are outside Kyaotik's
//! control (that path is protected by the netboot host, or later UEFI Secure Boot).

const std = @import("std");
const builtin = @import("builtin");

const Ed25519 = std.crypto.sign.Ed25519;

/// Hex-encoded raw Ed25519 public key (64 hex chars + optional newline), committed to the repo.
const TRUSTED_PUBKEY_HEX = @embedFile("../keys/kexec_ed25519.pub");

/// Tests may substitute a generated key; the kernel build never sets this.
pub var test_key_override: ?[32]u8 = null;

pub fn trustedPublicKey() ?[32]u8 {
    if (builtin.is_test) {
        if (test_key_override) |k| return k;
    }
    const hex = std.mem.trim(u8, TRUSTED_PUBKEY_HEX, " \r\n\t");
    if (hex.len != 64) return null;
    var key: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&key, hex) catch return null;
    return key;
}

/// First 8 bytes of the trusted key, hex: shown in status so operators can confirm which key is live.
pub fn trustedKeyFingerprint() [16]u8 {
    const k = trustedPublicKey() orelse return "none-configured!".*;
    return std.fmt.bytesToHex(k[0..8].*, .lower);
}

pub fn parseSignature(hex_in: []const u8) ?[64]u8 {
    const hex = std.mem.trim(u8, hex_in, " \r\n\t");
    if (hex.len != 128) return null;
    var sig: [64]u8 = undefined;
    _ = std.fmt.hexToBytes(&sig, hex) catch return null;
    return sig;
}

/// True iff `sig` is a valid Ed25519 signature of `image` under `public_key`.
pub fn verifyWithKey(image: []const u8, sig: [64]u8, public_key: [32]u8) bool {
    const pk = Ed25519.PublicKey.fromBytes(public_key) catch return false;
    const s = Ed25519.Signature.fromBytes(sig);
    s.verify(image, pk) catch return false;
    return true;
}

/// Verifies a hex signature over `image` with the compiled-in trusted key. Fails closed.
pub fn verifyImage(image: []const u8, sig_hex: []const u8) bool {
    const key = trustedPublicKey() orelse return false;
    const sig = parseSignature(sig_hex) orelse return false;
    return verifyWithKey(image, sig, key);
}
