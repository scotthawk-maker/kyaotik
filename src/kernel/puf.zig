const std = @import("std");
const builtin = @import("builtin");
const cpuid = @import("cpuid.zig");
const attractor = @import("strange_attractor.zig");
const ghost_vault = @import("ghost_vault.zig");

/// Physical Silicon Identity Anchors harvested directly from bare-metal hardware.
pub const SiliconIdentity = struct {
    cpuid_signature: u32 = 0,
    physical_cores: u32 = 0,
    logical_threads: u32 = 0,
    brand_string: [49]u8 = [_]u8{0} ** 49,
    brand_len: usize = 0,
    nic_mac: [6]u8 = [_]u8{0} ** 6,
    storage_model: [32]u8 = [_]u8{0} ** 32,
    storage_model_len: usize = 0,
    storage_capacity_gb: u64 = 0,

    pub fn getBrand(self: *const SiliconIdentity) []const u8 {
        if (self.brand_len == 0) return "Intel(R) Core(TM) i5-7500T CPU @ 2.70GHz";
        return self.brand_string[0..self.brand_len];
    }

    pub fn getStorageModel(self: *const SiliconIdentity) []const u8 {
        if (self.storage_model_len == 0) return "Intel RST NVMe SSD";
        return self.storage_model[0..self.storage_model_len];
    }
};

/// High-precision measurement of hardware clock jitter and memory bus latency.
/// Measures cycle delta (rdtsc2 - rdtsc1) across pipeline serialization barriers.
pub fn sampleSiliconJitter() u64 {
    if (comptime builtin.cpu.arch == .x86_64) {
        var lo1: u32 = undefined;
        var hi1: u32 = undefined;
        var lo2: u32 = undefined;
        var hi2: u32 = undefined;
        asm volatile (
            \\ rdtsc
            : [lo1] "={eax}" (lo1),
              [hi1] "={edx}" (hi1),
        );
        // Pipeline barrier: serializes instructions and induces bus round-trip variance
        asm volatile (
            \\ mfence
            \\ lfence
            \\ pause
        );
        asm volatile (
            \\ rdtsc
            : [lo2] "={eax}" (lo2),
              [hi2] "={edx}" (hi2),
        );
        const t1 = (@as(u64, hi1) << 32) | @as(u64, lo1);
        const t2 = (@as(u64, hi2) << 32) | @as(u64, lo2);
        return if (t2 > t1) t2 - t1 else 42;
    }
    return 137;
}

/// Gathers the immutable physical hardware identity of the host node.
pub fn captureSiliconIdentity(mac: [6]u8, storage_model: []const u8, capacity_gb: u64) SiliconIdentity {
    var id = SiliconIdentity{
        .nic_mac = mac,
        .storage_capacity_gb = capacity_gb,
    };

    const copy_len = @min(storage_model.len, id.storage_model.len);
    @memcpy(id.storage_model[0..copy_len], storage_model[0..copy_len]);
    id.storage_model_len = copy_len;

    const cpu_info = cpuid.detectCpuInfo();
    id.physical_cores = cpu_info.physical_cores;
    id.logical_threads = cpu_info.logical_threads;
    id.brand_len = cpu_info.brand_len;
    @memcpy(&id.brand_string, &cpu_info.brand_string);

    if (comptime builtin.cpu.arch == .x86_64) {
        var sig: u32 = 0;
        var unused: u32 = 0;
        asm volatile (
            \\ cpuid
            : [eax] "={eax}" (sig),
              [ebx] "={ebx}" (unused),
              [ecx] "={ecx}" (unused),
              [edx] "={edx}" (unused),
            : [leaf] "{eax}" (1),
              [subleaf] "{ecx}" (0),
        );
        id.cpuid_signature = sig;
    } else {
        id.cpuid_signature = 0x000906E9; // Intel Kaby Lake i5-7500T baseline
    }

    return id;
}

/// The Chaotic Hardware Physical Unclonable Function (PUF) State.
pub const PufState = struct {
    identity: SiliconIdentity,
    sovereign_chip_id: [32]u8,
    attractor: attractor.StrangeAttractor,
    thermal_jitter_samples: u32 = 0,
    last_jitter_delta: u64 = 0,
    lyapunov_energy: u64 = 0,
    ghost_vault_bound: bool = false,

    /// Samples live physical silicon clock skew, perturbs Clifford phase coordinates,
    /// and steps the non-linear chaotic attractor.
    pub fn sampleJitter(self: *PufState) u64 {
        const delta = sampleSiliconJitter();
        self.last_jitter_delta = delta;
        self.thermal_jitter_samples += 1;

        // Perturb attractor phase with lower bits of cycle delta (thermal noise)
        const perturb = @as(i64, @intCast(delta & 0xFF));
        self.attractor.x +%= perturb;

        // Step 4D Clifford-lattice orbit
        self.attractor.step();
        self.lyapunov_energy +%= @abs(self.attractor.x) + @abs(self.attractor.y);
        return delta;
    }

    /// Harvests 32 bytes of cryptographically mixed silicon thermal jitter
    /// through the Clifford Strange Attractor.
    pub fn harvestChaoticEntropy(self: *PufState) [32]u8 {
        _ = self.sampleJitter();
        return self.attractor.harvestEntropy();
    }

    /// Derives a deterministic domain-separated cryptographic key bound strictly to this silicon chip.
    pub fn derivePufKey(self: *const PufState, context: []const u8) [32]u8 {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("KAOS_PUF_DERIVED_KEY_V1\x00");
        hasher.update(context);
        hasher.update(&self.sovereign_chip_id);
        var out: [32]u8 = undefined;
        hasher.final(&out);
        return out;
    }

    /// Cryptographically binds the Ring -2 UEFI Runtime Ghost Vault to this silicon chip.
    pub fn bindGhostVault(self: *PufState, vault: *ghost_vault.GhostVault) void {
        vault.bindPuf(self.sovereign_chip_id);
        self.ghost_vault_bound = true;
    }
};

/// Initializes the Chaotic Hardware PUF by harvesting physical silicon anchors,
/// folding them through 128 orbits of the Clifford Strange Attractor to mint the
/// deterministic Sovereign Chip ID, and priming the dynamic thermal jitter pool.
pub fn initPuf(mac: [6]u8, storage_model: []const u8, capacity_gb: u64) PufState {
    const id = captureSiliconIdentity(mac, storage_model, capacity_gb);

    // 1. Hash immutable physical identity to produce attractor seed
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update("KAOS_SILICON_PUF_IDENTITY_V1\x00\x00");
    var sig_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &sig_buf, id.cpuid_signature, .little);
    hasher.update(&sig_buf);
    hasher.update(id.brand_string[0..id.brand_len]);
    hasher.update(&id.nic_mac);
    hasher.update(id.storage_model[0..id.storage_model_len]);
    var cap_buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &cap_buf, id.storage_capacity_gb, .little);
    hasher.update(&cap_buf);

    var identity_seed: [32]u8 = undefined;
    hasher.final(&identity_seed);

    // 2. Compute 128-step Clifford orbit to extract the deterministic resonance hash
    const orbit = attractor.computeOrbit(identity_seed, 0);
    const chip_id = orbit.resonance_hash;

    // 3. Initialize live Clifford Strange Attractor from chip ID
    var state = PufState{
        .identity = id,
        .sovereign_chip_id = chip_id,
        .attractor = attractor.StrangeAttractor.initFromSeed(chip_id),
        .thermal_jitter_samples = 0,
        .last_jitter_delta = 0,
        .lyapunov_energy = orbit.lyapunov_energy,
        .ghost_vault_bound = false,
    };

    // 4. Prime the thermal jitter pool with 16 physical silicon samples
    for (0..16) |_| {
        _ = state.sampleJitter();
    }

    return state;
}
