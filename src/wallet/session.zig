const std = @import("std");
const types = @import("../chain/types.zig");
const keystore_mod = @import("keystore.zig");
const Ed25519 = std.crypto.sign.Ed25519;

/// Kernel-enforced policy defining strict authority bounds for an ephemeral agent session key.
/// Protects master accounts against LLM indirect prompt injection, velocity draining, and unconstrained transfers.
pub const SessionPolicy = struct {
    master_address: types.Address,
    master_pubkey: [32]u8,
    session_pubkey: [32]u8,
    max_amount_per_tx: u64, // Limit in Eddies (1 KOS = 10^9 Eddies)
    max_hourly_spend: u64, // Hourly velocity cap in Eddies
    expires_at_epoch: u64, // Consensus block height expiration
    allowed_receiver: types.Address, // All-zeros (0x00...00) denotes wildcard (any receiver allowed)
    master_signature: types.Signature,

    pub const WILDCARD_RECEIVER: types.Address = [_]u8{0} ** 20;

    /// Computes deterministic SHA-256 digest of policy parameters for master key signing
    pub fn computeDigest(self: *const SessionPolicy) types.Hash {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KOS_SESSION_POLICY_V1\x00\x00\x00");
        hasher.update(&self.master_address);
        hasher.update(&self.master_pubkey);
        hasher.update(&self.session_pubkey);

        var buf: [8]u8 = undefined;
        std.mem.writeInt(u64, &buf, self.max_amount_per_tx, .little);
        hasher.update(&buf);
        std.mem.writeInt(u64, &buf, self.max_hourly_spend, .little);
        hasher.update(&buf);
        std.mem.writeInt(u64, &buf, self.expires_at_epoch, .little);
        hasher.update(&buf);

        hasher.update(&self.allowed_receiver);

        var out: types.Hash = undefined;
        hasher.final(&out);
        return out;
    }

    /// Verifies master account ownership and cryptographic authorization
    pub fn verifyMasterSignature(self: *const SessionPolicy) bool {
        // 1. Verify master address corresponds to master public key
        const derived_addr = types.computeAddress(self.master_pubkey);
        if (!std.mem.eql(u8, &derived_addr, &self.master_address)) return false;

        // 2. Strict Ed25519 signature verification over policy digest
        const digest = self.computeDigest();
        const pk = Ed25519.PublicKey.fromBytes(self.master_pubkey) catch return false;
        const sig = Ed25519.Signature.fromBytes(self.master_signature);
        sig.verifyStrict(&digest, pk) catch return false;
        return true;
    }

    /// True if allowed_receiver is 0x00...00 (wildcard)
    pub fn isWildcardReceiver(self: *const SessionPolicy) bool {
        return std.mem.eql(u8, &self.allowed_receiver, &WILDCARD_RECEIVER);
    }
};

/// Helper to generate a cryptographically signed SessionPolicy using a master wallet account
pub fn createPolicy(
    master_wallet: *const keystore_mod.WalletAccount,
    session_pubkey: [32]u8,
    max_amount_per_tx: u64,
    max_hourly_spend: u64,
    expires_at_epoch: u64,
    allowed_receiver: types.Address,
) !SessionPolicy {
    var policy = SessionPolicy{
        .master_address = master_wallet.address,
        .master_pubkey = master_wallet.getPublicKey(),
        .session_pubkey = session_pubkey,
        .max_amount_per_tx = max_amount_per_tx,
        .max_hourly_spend = max_hourly_spend,
        .expires_at_epoch = expires_at_epoch,
        .allowed_receiver = allowed_receiver,
        .master_signature = undefined,
    };
    const digest = policy.computeDigest();
    const sig = try master_wallet.keypair.sign(&digest, null);
    policy.master_signature = sig.toBytes();
    return policy;
}

/// Dynamic spend velocity and policy tracking state maintained by the consensus engine
pub const SessionTracker = struct {
    pub const EPOCHS_PER_HOUR: u64 = 24_000; // 24,000 * 150ms attractor pacing = 3,600 seconds = 1 hour

    policy: SessionPolicy,
    spent_in_window: u64 = 0,
    window_start_epoch: u64 = 0,
    tx_count: u64 = 0,

    pub fn init(policy: SessionPolicy, current_epoch: u64) SessionTracker {
        return .{
            .policy = policy,
            .spent_in_window = 0,
            .window_start_epoch = current_epoch,
            .tx_count = 0,
        };
    }

    /// Evaluates requested spend (amount + priority fee) against policy invariants and spend velocity
    pub fn validateSpend(
        self: *SessionTracker,
        amount: u64,
        priority_fee: u64,
        receiver: types.Address,
        current_epoch: u64,
    ) !void {
        // 1. Check expiration height
        if (current_epoch > self.policy.expires_at_epoch) {
            return error.SessionExpired;
        }

        // Prevent addition overflow attack
        const total_spend_res = @addWithOverflow(amount, priority_fee);
        if (total_spend_res[1] != 0) return error.ExceedsPerTxLimit;
        const total_spend = total_spend_res[0];

        // 2. Check per-transaction spend ceiling (including miner tip fee)
        if (total_spend > self.policy.max_amount_per_tx) {
            return error.ExceedsPerTxLimit;
        }

        // 3. Check allowed recipient whitelist (if not wildcard)
        if (!self.policy.isWildcardReceiver()) {
            if (!std.mem.eql(u8, &receiver, &self.policy.allowed_receiver)) {
                return error.UnauthorizedReceiver;
            }
        }

        // 4. Rolling hourly velocity window check
        if (current_epoch >= self.window_start_epoch + EPOCHS_PER_HOUR) {
            self.spent_in_window = 0;
            self.window_start_epoch = current_epoch;
        }

        if (self.spent_in_window + total_spend > self.policy.max_hourly_spend) {
            return error.ExceedsHourlySpendLimit;
        }
    }

    /// Records confirmed spend (amount + priority fee) into velocity ledger
    pub fn recordSpend(self: *SessionTracker, total_spent: u64, current_epoch: u64) void {
        if (current_epoch >= self.window_start_epoch + EPOCHS_PER_HOUR) {
            self.spent_in_window = 0;
            self.window_start_epoch = current_epoch;
        }
        self.spent_in_window += total_spent;
        self.tx_count += 1;
    }
};

/// Autonomous Agent Session Identity: Ephemeral Ed25519 keypair and signed session policy
pub const AgentSession = struct {
    seed: [32]u8,
    keypair: Ed25519.KeyPair,
    policy: SessionPolicy,

    /// Generate new ephemeral agent identity and bind it to a policy template signed by master
    pub fn generate(
        master_wallet: *const keystore_mod.WalletAccount,
        max_amount_per_tx: u64,
        max_hourly_spend: u64,
        expires_at_epoch: u64,
        allowed_receiver: types.Address,
    ) !AgentSession {
        const seed = keystore_mod.secureRandomSeed();
        return fromSeed(seed, master_wallet, max_amount_per_tx, max_hourly_spend, expires_at_epoch, allowed_receiver);
    }

    pub fn fromSeed(
        seed: [32]u8,
        master_wallet: *const keystore_mod.WalletAccount,
        max_amount_per_tx: u64,
        max_hourly_spend: u64,
        expires_at_epoch: u64,
        allowed_receiver: types.Address,
    ) !AgentSession {
        const kp = try Ed25519.KeyPair.generateDeterministic(seed);
        const session_pub = kp.public_key.toBytes();
        const policy = try createPolicy(
            master_wallet,
            session_pub,
            max_amount_per_tx,
            max_hourly_spend,
            expires_at_epoch,
            allowed_receiver,
        );
        return AgentSession{
            .seed = seed,
            .keypair = kp,
            .policy = policy,
        };
    }

    pub fn getSessionPubkey(self: *const AgentSession) [32]u8 {
        return self.keypair.public_key.toBytes();
    }

    /// Signs an authorized transaction using the ephemeral session key
    pub fn signTransaction(
        self: *const AgentSession,
        chain_id: u64,
        receiver: types.Address,
        amount_eddies: u64,
        priority_fee: u64,
        nonce: u64,
    ) !types.Transaction {
        var tx = types.Transaction{
            .chain_id = chain_id,
            .tx_id = undefined,
            .sender_pubkey = self.getSessionPubkey(),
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
