const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;
const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;
const keystore = @import("keystore.zig");
const types = @import("../chain/types.zig");

/// WebAuthn / FIDO2 Passkey Biometric Verification Engine for Kyaotik.
/// Validates biometric signatures from Windows Hello, Apple Touch/Face ID,
/// Android Biometrics, and USB hardware authenticators.
pub const WebAuthn = struct {
    pub const RP_ID = "kaos.homelab";

    // AuthenticatorData flag masks
    pub const FLAG_USER_PRESENT: u8 = 0x01;
    pub const FLAG_USER_VERIFIED: u8 = 0x04; // Set when living biometric (fingerprint/face) was verified

    pub const Challenge = struct {
        bytes: [32]u8,
        created_at_ms: i64,

        pub fn generate() Challenge {
            return Challenge{
                .bytes = keystore.secureRandomSeed(),
                .created_at_ms = @intCast(@divTrunc(types.getMonotonicTimeNs(), 1_000_000)),
            };
        }
    };

    /// Parse an ASN.1 DER-encoded ECDSA signature into a canonical 64-byte [r: 32, s: 32] buffer
    pub fn parseDerSignature(der: []const u8, out_64: *[64]u8) !void {
        if (der.len < 8 or der[0] != 0x30) return error.InvalidDerSignature;

        // Sequence header
        var idx: usize = 2;
        if (der[1] & 0x80 != 0) {
            const len_bytes = der[1] & 0x7F;
            idx = 2 + len_bytes;
        }

        // r integer
        if (idx >= der.len or der[idx] != 0x02) return error.InvalidDerSignature;
        idx += 1;
        const r_len = der[idx];
        idx += 1;
        const r_bytes = der[idx .. idx + r_len];
        idx += r_len;

        // s integer
        if (idx >= der.len or der[idx] != 0x02) return error.InvalidDerSignature;
        idx += 1;
        const s_len = der[idx];
        idx += 1;
        const s_bytes = der[idx .. idx + s_len];

        // Format r into 32 bytes right-aligned
        @memset(out_64[0..32], 0);
        if (r_bytes.len > 32) {
            // Trim leading zero padding if 33 bytes (sign bit avoidance)
            const trim = r_bytes.len - 32;
            @memcpy(out_64[0..32], r_bytes[trim..]);
        } else {
            const pad = 32 - r_bytes.len;
            @memcpy(out_64[pad..32], r_bytes);
        }

        // Format s into 32 bytes right-aligned
        @memset(out_64[32..64], 0);
        if (s_bytes.len > 32) {
            const trim = s_bytes.len - 32;
            @memcpy(out_64[32..64], s_bytes[trim..]);
        } else {
            const pad = 64 - s_bytes.len;
            @memcpy(out_64[32 + pad .. 64], s_bytes);
        }
    }

    /// Verifies a WebAuthn getAssertion response against an enrolled P-256 public key.
    /// Ensures that User Verified (biometric) was performed by the hardware authenticator.
    pub fn verifyAssertion(
        authenticator_data: []const u8,
        client_data_json: []const u8,
        signature_der_or_raw: []const u8,
        enrolled_pubkey_sec1: []const u8,
        require_biometric: bool,
    ) !bool {
        // 1. AuthenticatorData must be at least 37 bytes (32-byte rpIdHash + 1-byte flags + 4-byte counter)
        if (authenticator_data.len < 37) return error.InvalidAuthenticatorData;

        // 2. Validate Flags: User Present (UP) and optionally User Verified (UV)
        const flags = authenticator_data[32];
        if ((flags & FLAG_USER_PRESENT) == 0) return error.UserNotPresent;

        if (require_biometric and (flags & FLAG_USER_VERIFIED) == 0) {
            return error.BiometricVerificationRequired;
        }

        // 3. Compute clientDataHash = SHA-256(clientDataJSON)
        var client_data_hash: [32]u8 = undefined;
        Sha256.hash(client_data_json, &client_data_hash, .{});

        // 4. Construct signed payload: authenticatorData || clientDataHash
        var signed_data: [1024]u8 = undefined;
        if (authenticator_data.len + 32 > signed_data.len) return error.PayloadTooLarge;

        @memcpy(signed_data[0..authenticator_data.len], authenticator_data);
        @memcpy(signed_data[authenticator_data.len .. authenticator_data.len + 32], &client_data_hash);
        const signed_len = authenticator_data.len + 32;

        // 5. Unpack signature (DER or raw 64 bytes)
        var sig_64: [64]u8 = undefined;
        if (signature_der_or_raw.len == 64) {
            @memcpy(&sig_64, signature_der_or_raw[0..64]);
        } else {
            try parseDerSignature(signature_der_or_raw, &sig_64);
        }

        const sig = EcdsaP256.Signature.fromBytes(sig_64);
        const pubkey = try EcdsaP256.PublicKey.fromSec1(enrolled_pubkey_sec1);

        // 6. Cryptographically verify signature over signed_data
        sig.verify(signed_data[0..signed_len], pubkey) catch {
            return false;
        };

        return true;
    }
};

test "WebAuthn: End-to-End Biometric Verification with P-256" {
    // 1. Generate synthetic P-256 authenticator keypair
    const kp = try EcdsaP256.KeyPair.generateDeterministic([_]u8{0x99} ** 32);
    const pub_sec1 = kp.public_key.toUncompressedSec1();

    // 2. Construct synthetic authenticatorData with User Present + User Verified (Biometric: 0x05)
    var auth_data: [37]u8 = undefined;
    @memset(auth_data[0..32], 0xAA); // Dummy rpIdHash
    auth_data[32] = WebAuthn.FLAG_USER_PRESENT | WebAuthn.FLAG_USER_VERIFIED; // 0x05 (Biometric verified!)
    std.mem.writeInt(u32, auth_data[33..37], 1, .big); // Counter = 1

    const client_json = "{\"type\":\"webauthn.get\",\"challenge\":\"KAOS_CHALLENGE_TEST\"}";

    // 3. Compute signed data
    var client_hash: [32]u8 = undefined;
    Sha256.hash(client_json, &client_hash, .{});

    var signed_payload: [37 + 32]u8 = undefined;
    @memcpy(signed_payload[0..37], &auth_data);
    @memcpy(signed_payload[37..69], &client_hash);

    // 4. Sign payload
    const sig = try kp.sign(&signed_payload, null);
    const sig_bytes = sig.toBytes();

    // 5. Verify through WebAuthn engine
    const valid = try WebAuthn.verifyAssertion(&auth_data, client_json, &sig_bytes, &pub_sec1, true);
    try std.testing.expect(valid);

    // 6. Verify that missing biometric flag fails when require_biometric is true
    auth_data[32] = WebAuthn.FLAG_USER_PRESENT; // Only UP, no UV
    const fail_res = WebAuthn.verifyAssertion(&auth_data, client_json, &sig_bytes, &pub_sec1, true);
    try std.testing.expectError(error.BiometricVerificationRequired, fail_res);
}
