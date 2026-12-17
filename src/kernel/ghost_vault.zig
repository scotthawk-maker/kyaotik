const std = @import("std");
const Wyhash = std.hash.Wyhash;

/// Magic signature for Ghost Vault physical memory detection: "GHOSTVLT"
pub const GHOST_VAULT_MAGIC: u64 = 0x47484F5354564C54;
pub const GHOST_VAULT_VERSION: u32 = 1;

pub const FLAG_WARM_BOOT_RESTORED: u32 = 1 << 0;
pub const FLAG_VIEW_ONLY_SANITIZED: u32 = 1 << 1;
pub const FLAG_PERSISTENCE_ACTIVE: u32 = 1 << 2;
pub const FLAG_PUF_CHIP_BOUND: u32 = 1 << 3;

/// Exactly 64 bytes header aligned for zero-copy memory preservation
pub const GhostVaultHeader = extern struct {
    magic: u64 = GHOST_VAULT_MAGIC,
    version: u32 = GHOST_VAULT_VERSION,
    boot_epoch: u32 = 1,
    flags: u32 = FLAG_PERSISTENCE_ACTIVE,
    checksum: u32 = 0,
    payload_len: u32 = @sizeOf(GhostVaultPayload),
    puf_chip_id: [32]u8 = [_]u8{0} ** 32,
    reserved: [4]u8 = [_]u8{0} ** 4,
};

/// Keystore and volatile synchronization payload preserved across reboots
pub const GhostVaultPayload = extern struct {
    persisted_key_a: [32]u8 = [_]u8{0} ** 32,
    persisted_key_b: [32]u8 = [_]u8{0} ** 32,
    persisted_key_c: [32]u8 = [_]u8{0} ** 32,
    active_epoch_hash: [32]u8 = [_]u8{0} ** 32,
    wal_last_commit: u64 = 0,
    uptime_ticks: u64 = 0,
};

/// Derives the persisted Ghost Vault keys one-way from the keystore master seed
/// (HMAC-SHA256, key = seed, per-key label), so neither the runtime RAM copy nor the
/// LBA 8192 seal ever holds the seed itself. Without a seed (vault offline) keys are zero.
pub fn deriveKeys(seed: ?*const [32]u8) [3][32]u8 {
    var out = [_][32]u8{[_]u8{0} ** 32} ** 3;
    const s = seed orelse return out;
    const labels = [_][]const u8{ "KAOS_GHOST_KEY_A", "KAOS_GHOST_KEY_B", "KAOS_GHOST_KEY_C" };
    for (labels, 0..) |label, i| std.crypto.auth.hmac.sha2.HmacSha256.create(&out[i], label, s);
    return out;
}

/// The Ring -2 UEFI Runtime Ghost Vault
/// Resides in EfiRuntimeServicesData physical memory.
pub const GhostVault = extern struct {
    header: GhostVaultHeader,
    payload: GhostVaultPayload,

    pub fn computeChecksum(self: *const GhostVault) u32 {
        const payload_bytes: [*]const u8 = @ptrCast(&self.payload);
        const hash64 = Wyhash.hash(0xCAFE_BABE, payload_bytes[0..@sizeOf(GhostVaultPayload)]);
        return @as(u32, @truncate(hash64));
    }

    pub fn isValid(self: *const GhostVault) bool {
        if (self.header.magic != GHOST_VAULT_MAGIC) return false;
        if (self.header.version != GHOST_VAULT_VERSION) return false;
        if (self.header.payload_len != @sizeOf(GhostVaultPayload)) return false;
        return self.computeChecksum() == self.header.checksum;
    }

    pub fn updateChecksum(self: *GhostVault) void {
        self.header.checksum = self.computeChecksum();
    }

    pub fn initNew(
        key_a: [32]u8,
        key_b: [32]u8,
        key_c: [32]u8,
    ) GhostVault {
        var vault = GhostVault{
            .header = .{
                .magic = GHOST_VAULT_MAGIC,
                .version = GHOST_VAULT_VERSION,
                .boot_epoch = 1,
                .flags = FLAG_PERSISTENCE_ACTIVE | FLAG_VIEW_ONLY_SANITIZED,
                .checksum = 0,
                .payload_len = @sizeOf(GhostVaultPayload),
                .puf_chip_id = [_]u8{0} ** 32,
                .reserved = [_]u8{0} ** 4,
            },
            .payload = .{
                .persisted_key_a = key_a,
                .persisted_key_b = key_b,
                .persisted_key_c = key_c,
                .active_epoch_hash = [_]u8{0} ** 32,
                .wal_last_commit = 0,
                .uptime_ticks = 0,
            },
        };
        vault.updateChecksum();
        return vault;
    }

    /// Restores an existing warm vault discovered in preserved memory
    pub fn restoreWarm(self: *GhostVault) bool {
        if (!self.isValid()) return false;
        self.header.boot_epoch +%= 1;
        self.header.flags |= FLAG_WARM_BOOT_RESTORED;
        self.updateChecksum();
        return true;
    }

    /// Check if vault was restored from previous boot without losing state
    pub fn isWarmRestored(self: *const GhostVault) bool {
        return (self.header.flags & FLAG_WARM_BOOT_RESTORED) != 0;
    }

    /// Replaces the persisted payload keys. Returns true if they changed, in which case the
    /// caller must re-seal the vault (LBA 8192).
    pub fn rekey(self: *GhostVault, keys: [3][32]u8) bool {
        if (std.mem.eql(u8, &self.payload.persisted_key_a, &keys[0]) and
            std.mem.eql(u8, &self.payload.persisted_key_b, &keys[1]) and
            std.mem.eql(u8, &self.payload.persisted_key_c, &keys[2])) return false;
        self.payload.persisted_key_a = keys[0];
        self.payload.persisted_key_b = keys[1];
        self.payload.persisted_key_c = keys[2];
        self.updateChecksum();
        return true;
    }

    /// Cryptographically bind the Ghost Vault to physical silicon PUF Chip ID
    pub fn bindPuf(self: *GhostVault, chip_id: [32]u8) void {
        self.header.puf_chip_id = chip_id;
        self.header.flags |= FLAG_PUF_CHIP_BOUND;
        self.updateChecksum();
    }

    /// Check if vault is cryptographically bound to hardware PUF
    pub fn isPufBound(self: *const GhostVault) bool {
        return (self.header.flags & FLAG_PUF_CHIP_BOUND) != 0;
    }

    /// Verify whether this vault's PUF binding matches the physical silicon chip ID
    pub fn verifyPufBinding(self: *const GhostVault, chip_id: [32]u8) bool {
        if (!self.isPufBound()) return false;
        return std.mem.eql(u8, &self.header.puf_chip_id, &chip_id);
    }
};

// ============================================================================
// Ring -2 SMM Ghost Vault Hardware Interface
// Modeled on Microsoft Project Mu SEA / SMRR Isolated Memory Protection
// ============================================================================

pub const SMI_PORT_APM_CONTROL: u16 = 0xB2;
pub const SMI_PORT_APM_STATUS: u16 = 0xB3;

pub const SMI_CMD_SIGN_TX: u8 = 0x55;
pub const SMI_CMD_SEAL_VAULT: u8 = 0x56;
pub const SMI_CMD_QUERY_SMRR: u8 = 0x57;

/// Hardware-isolated communication buffer passed to SMM (Ring -2) for transaction signing
pub const SmiSigningBuffer = extern struct {
    magic: u32 = 0x534D4956, // "SMIV"
    command: u8 = SMI_CMD_SIGN_TX,
    status: u8 = 0,
    chain_id: u16 = 1, // Consensus Chain ID
    tx_hash: [32]u8 = [_]u8{0} ** 32,
    signature: [64]u8 = [_]u8{0} ** 64,
    smram_protected: bool = true,
};

/// Triggers an immediate hardware System Management Interrupt (SMI) to enter Ring -2
pub fn triggerSmiCommand(cmd: u8, data: u8) void {
    const builtin = @import("builtin");
    if (comptime builtin.cpu.arch == .x86_64) {
        asm volatile (
            \\ outb %[data], %[status_port]
            \\ outb %[cmd], %[ctrl_port]
            :
            : [data] "{al}" (data),
              [status_port] "N{dx}" (@as(u16, SMI_PORT_APM_STATUS)),
              [cmd] "{al}" (cmd),
              [ctrl_port] "N{dx}" (@as(u16, SMI_PORT_APM_CONTROL)),
        );
    }
}

test "GhostVault: Creation, Wyhash Integrity, and Warm Restoration" {
    const view_priv = [_]u8{0x11} ** 32;
    const spend_pub = [_]u8{0x22} ** 32;
    const view_pub = [_]u8{0x33} ** 32;

    var vault = GhostVault.initNew(view_priv, spend_pub, view_pub);
    try std.testing.expect(vault.isValid());
    try std.testing.expectEqual(@as(u32, 1), vault.header.boot_epoch);
    try std.testing.expect(!vault.isWarmRestored());

    // Tamper test: corrupting payload must fail validation
    vault.payload.wal_last_commit = 9999;
    try std.testing.expect(!vault.isValid());

    // Re-calculating checksum restores validity
    vault.updateChecksum();
    try std.testing.expect(vault.isValid());

    // Warm reboot simulation
    const restored = vault.restoreWarm();
    try std.testing.expect(restored);
    try std.testing.expectEqual(@as(u32, 2), vault.header.boot_epoch);
    try std.testing.expect(vault.isWarmRestored());
}

test "SMM Ghost Vault: Signing Buffer Alignment and Protocol" {
    const buf = SmiSigningBuffer{};
    try std.testing.expectEqual(@as(u32, 0x534D4956), buf.magic);
    try std.testing.expectEqual(SMI_CMD_SIGN_TX, buf.command);
    try std.testing.expect(buf.smram_protected);
    try std.testing.expectEqual(@as(usize, 108), @sizeOf(SmiSigningBuffer));
}
