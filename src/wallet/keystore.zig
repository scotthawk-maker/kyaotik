const std = @import("std");
const types = @import("../chain/types.zig");
const cpuid = @import("../kernel/cpuid.zig");
const Ed25519 = std.crypto.sign.Ed25519;

/// Obtains 32 bytes of cryptographic entropy by mixing hardware RDRAND / CSPRNG entropy,
/// RDTSC cycles, nanosecond monotonic timing, and stack pointer jitter through SHA-256.
/// Operates seamlessly on Windows, Linux, and Ring 0 bare-metal silicon.
pub fn secureRandomSeed() [32]u8 {
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update("KAOS_WALLET_SEED_ENTROPY\x00\x00\x00\x00");

    var hw_entropy: [32]u8 = undefined;
    defer std.crypto.secureZero(u8, &hw_entropy);
    cpuid.CpuFeatures.fillEntropy(&hw_entropy);
    hasher.update(&hw_entropy);

    const t = types.getMonotonicTimeNs();
    var t_buf: [16]u8 = undefined;
    std.mem.writeInt(i128, &t_buf, t, .little);
    hasher.update(&t_buf);

    const builtin = @import("builtin");
    if (builtin.cpu.arch == .x86_64) {
        var lo: u32 = undefined;
        var hi: u32 = undefined;
        asm volatile ("rdtsc"
            : [lo] "={eax}" (lo),
              [hi] "={edx}" (hi),
        );
        var rdtsc_buf: [8]u8 = undefined;
        std.mem.writeInt(u32, rdtsc_buf[0..4], lo, .little);
        std.mem.writeInt(u32, rdtsc_buf[4..8], hi, .little);
        hasher.update(&rdtsc_buf);
    }

    const stack_var: usize = 0x5056455F4B414F53;
    const stack_ptr: usize = @intFromPtr(&stack_var);
    var ptr_buf: [8]u8 = undefined;
    std.mem.writeInt(usize, &ptr_buf, stack_ptr, .little);
    hasher.update(&ptr_buf);

    var out: [32]u8 = undefined;
    hasher.final(&out);
    return out;
}

/// Sovereign Account Identity powered by Ed25519 and Kaos-BFS
pub const WalletAccount = struct {
    seed: [32]u8,
    keypair: Ed25519.KeyPair,
    address: types.Address,

    /// Generate new cryptographic wallet identity with high-entropy CSPRNG
    pub fn generate() !WalletAccount {
        const seed = secureRandomSeed();
        return fromSeed(seed);
    }

    /// Generate wallet identity through the 3-Tap Biometric Kinetic Entropy Ceremony.
    /// Combines human kinetic reaction jitter between taps, hardware CPU RDRAND,
    /// Clifford Attractor chaotic Lyapunov phase space, and hardware cycle counters.
    pub fn generateBiometricCeremony(tap_samples: [3]u64, additional_entropy: ?[]const u8) !WalletAccount {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KAOS_BIOMETRIC_3TAP_CEREMONY_V1\x00\x00");

        // 1. Hardware baseline entropy (RDRAND + RDTSC + stack)
        const base_seed = secureRandomSeed();
        hasher.update(&base_seed);

        // 2. Inter-tap kinetic reaction timing deltas (neurological human jitter)
        var tap_bytes: [24]u8 = undefined;
        for (0..3) |i| {
            std.mem.writeInt(u64, tap_bytes[i * 8 ..][0..8], tap_samples[i], .little);
        }
        hasher.update(&tap_bytes);

        // Micro-deltas between taps
        const delta1 = if (tap_samples[1] > tap_samples[0]) tap_samples[1] - tap_samples[0] else tap_samples[0] - tap_samples[1];
        const delta2 = if (tap_samples[2] > tap_samples[1]) tap_samples[2] - tap_samples[1] else tap_samples[1] - tap_samples[2];
        var delta_bytes: [16]u8 = undefined;
        std.mem.writeInt(u64, delta_bytes[0..8], delta1, .little);
        std.mem.writeInt(u64, delta_bytes[8..16], delta2, .little);
        hasher.update(&delta_bytes);

        // 3. Additional caller entropy (e.g. Clifford Attractor phase coordinates or client device entropy)
        if (additional_entropy) |extra| {
            hasher.update(extra);
        }

        var final_seed: [32]u8 = undefined;
        hasher.final(&final_seed);

        return fromSeed(final_seed);
    }

    /// Restore wallet identity deterministically from 32-byte entropy seed
    pub fn fromSeed(seed: [32]u8) !WalletAccount {
        const kp = try Ed25519.KeyPair.generateDeterministic(seed);
        const pubkey = kp.public_key.toBytes();
        const addr = types.computeAddress(pubkey);
        return WalletAccount{
            .seed = seed,
            .keypair = kp,
            .address = addr,
        };
    }

    pub fn getPublicKey(self: *const WalletAccount) [32]u8 {
        return self.keypair.public_key.toBytes();
    }

    pub fn getAddressHex(self: *const WalletAccount, buf: *[42]u8) []const u8 {
        buf[0] = '0';
        buf[1] = 'x';
        const hex = std.fmt.bytesToHex(self.address, .lower);
        @memcpy(buf[2..42], &hex);
        return buf[0..42];
    }

    /// Constructs, hashes, and signs a canonical transaction in a single atomic pass
    pub fn signTransaction(
        self: *const WalletAccount,
        chain_id: u64,
        receiver: types.Address,
        amount_eddies: u64,
        priority_fee: u64,
        nonce: u64,
    ) !types.Transaction {
        var tx = types.Transaction{
            .chain_id = chain_id,
            .tx_id = undefined,
            .sender_pubkey = self.getPublicKey(),
            .receiver = receiver,
            .amount = amount_eddies,
            .priority_fee = priority_fee,
            .nonce = nonce,
            .signature = undefined,
        };
        tx.tx_id = tx.computeDigest();
        const sig = try self.keypair.sign(&tx.tx_id, null);
        tx.signature = sig.toBytes();
        return tx;
    }
};

/// Parse 40-character hex address (with optional '0x' prefix) into 20-byte Address
pub fn parseAddress(hex_str: []const u8) ![20]u8 {
    const clean = if (std.mem.startsWith(u8, hex_str, "0x") or std.mem.startsWith(u8, hex_str, "0X"))
        hex_str[2..]
    else
        hex_str;

    if (clean.len != 40) return error.InvalidAddressLength;

    var addr: [20]u8 = undefined;
    _ = try std.fmt.hexToBytes(&addr, clean);
    return addr;
}

/// Format atomic Eddies into human-readable KOS decimal string
pub fn formatEddies(eddies: u128, buf: []u8) []const u8 {
    const whole = eddies / types.EDDIES_PER_KOS;
    const frac = eddies % types.EDDIES_PER_KOS;
    return std.fmt.bufPrint(buf, "{d}.{d:0>9} KOS ({d} eddies)", .{ whole, frac, eddies }) catch "ERR";
}
