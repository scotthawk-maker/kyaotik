const std = @import("std");
const builtin = @import("builtin");
const uefi = std.os.uefi;
const pci_mod = @import("pci.zig");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");
const ghost_vault_mod = @import("ghost_vault.zig");
const journal_mod = @import("../bfs/journal.zig");
pub const exfat = @import("exfat.zig");
const watchdog_mod = @import("watchdog.zig");
const cpuid_mod = @import("cpuid.zig");

var bulk_io_bounce: [64 * 1024]u8 align(4096) = undefined;

/// Optional progress callback for large block device writes (done_bytes, total_bytes)
pub var progress_fn: ?*const fn (done: usize, total: usize) void = null;

// ============================================================================
// KaOS-BFS Physical Disk Superblock Specification (LBA 1)
// ============================================================================

pub const SUPERBLOCK_MAGIC: u64 = 0x4B414F535F424653; // "KAOS_BFS"
pub const SUPERBLOCK_VERSION: u32 = 1;
pub const SUPERBLOCK_LBA: u64 = 1; // Resides strictly at Sector 1 (preserving Sector 0 MBR/GPT)
/// Reserved: the retired multi-chain keystore slab (removed in Module 12). Never read or
/// written by this kernel, and must not be reused, so older builds can still recover it.
pub const KEYSTORE_SLAB_LBA: u64 = 4096;
pub const GHOST_VAULT_LBA: u64 = 8192; // 4MB offset: Persistent Sovereign Ghost Vault hardware seal

pub const Superblock = extern struct {
    magic: u64 = SUPERBLOCK_MAGIC,
    version: u32 = SUPERBLOCK_VERSION,
    block_size: u32 = 512,
    total_sectors: u64 = 0,
    epoch_height: u64 = 0,
    state_root: [32]u8 = [_]u8{0} ** 32,
    latest_block_hash: [32]u8 = [_]u8{0} ** 32,
    journal_start_lba: u64 = journal_mod.START_LBA,
    journal_sectors: u64 = 2 * journal_mod.HALF_SECTORS, // A/B halves
    state_start_lba: u64 = 4096, // 2MB offset
    state_sectors: u64 = 16384, // 8MB state slab
    checksum: u32 = 0,
    reserved: [380]u8 = [_]u8{0} ** 380, // Pads struct to exactly 512 bytes

    pub fn computeChecksum(self: *const Superblock) u32 {
        const bytes = std.mem.asBytes(self);
        // Compute checksum over first 128 bytes (excluding checksum and reserved fields)
        return @truncate(std.hash.Wyhash.hash(0, bytes[0..128]));
    }

    pub fn isValid(self: *const Superblock) bool {
        if (self.magic != SUPERBLOCK_MAGIC) return false;
        if (self.version != SUPERBLOCK_VERSION) return false;
        return self.checksum == self.computeChecksum();
    }
};

comptime {
    if (@sizeOf(Superblock) != 512) {
        @compileError("Superblock must be exactly 512 bytes");
    }
}

// ============================================================================
// Kyaotik NVMe Model Slots Specification (Fast Boot DMA Staging)
// ============================================================================

pub const MODEL_SLOT_MAGIC: u64 = 0x4D4F44454C534C54; // "MODELSLT"
pub const MODEL_SLOT_VERSION: u32 = 1;

pub const MODEL_SLOT_REFLEX_LBA: u64 = 131072; // Slot 0: 64 MB offset, 1 GB (2,097,152 sectors)
pub const MODEL_SLOT_TACTICAL_LBA: u64 = 2228224; // Slot 1: 1.064 GB offset, 1 GB (2,097,152 sectors)
pub const MODEL_SLOT_STRATEGIC_LBA: u64 = 4325376; // Slot 2: 2.064 GB offset, 32 GB (67,108,864 sectors)
pub const MODEL_SLOT_CODER_LBA: u64 = 71434240; // Slot 3: 34.064 GB offset, 32 GB (67,108,864 sectors)
pub const MODEL_SLOT_THINKER_LBA: u64 = 138543104; // Slot 4: 66.064 GB offset, 32 GB (67,108,864 sectors)
pub const MODEL_SLOT_SOVEREIGN_LBA: u64 = 205651968; // Slot 5: 98.064 GB offset, 32 GB (67,108,864 sectors)
pub const MODEL_SLOT_VISION_LBA: u64 = 272760832; // Slot 6: 130.064 GB offset, 32 GB (67,108,864 sectors)
pub const MODEL_SLOT_CUSTOM_LBA: u64 = 339869696; // Slot 7: 162.064 GB offset, 32 GB (67,108,864 sectors)
pub const MODEL_SLOT_SECTORS_1GB: u64 = 2097152;
pub const MODEL_SLOT_SECTORS_32GB: u64 = 67108864;

// Appliance media (kaos.img): MBR with a FAT32 ESP in the gap between the journal and slot 0,
// plus two 0xDA ("non-FS data") entries so disk tools never show the Kyaotik regions as free.
pub const ESP_LBA: u64 = journal_mod.START_LBA + 2 * journal_mod.HALF_SECTORS; // 36864
pub const ESP_SECTORS: u64 = MODEL_SLOT_REFLEX_LBA - ESP_LBA; // 94208 (46 MiB)
pub const MBR_TYPE_ESP: u8 = 0xEF;
pub const MBR_TYPE_KAOS: u8 = 0xDA;

comptime {
    if (ESP_LBA != 36864 or ESP_SECTORS != 94208) @compileError("appliance ESP must fill LBA 36864..131071");
}

const MbrPart = struct { kind: u8, start: u64, sectors: u64 };

fn applianceParts(total_sectors: u64) [3]MbrPart {
    return .{
        .{ .kind = MBR_TYPE_ESP, .start = ESP_LBA, .sectors = ESP_SECTORS },
        .{ .kind = MBR_TYPE_KAOS, .start = MODEL_SLOT_REFLEX_LBA, .sectors = total_sectors - MODEL_SLOT_REFLEX_LBA },
        .{ .kind = MBR_TYPE_KAOS, .start = 1, .sectors = ESP_LBA - 1 }, // superblock, WAL, journal
    };
}

/// Lays down the appliance MBR for an image of `total_sectors` (> MODEL_SLOT_REFLEX_LBA).
pub fn writeApplianceMbr(mbr: *[512]u8, total_sectors: u64) void {
    @memset(mbr, 0);
    for (applianceParts(total_sectors), 0..) |p, i| {
        const e = mbr[446 + 16 * i ..][0..16];
        e[0] = 0; // not "active": UEFI ignores it, and 0x80 invites a legacy/CSM boot of LBA 0
        e[1..4].* = .{ 0xFE, 0xFF, 0xFF }; // CHS "use LBA"
        e[4] = p.kind;
        e[5..8].* = .{ 0xFE, 0xFF, 0xFF };
        std.mem.writeInt(u32, e[8..12], @intCast(p.start), .little);
        // start + size must fit u32 (32-bit end-LBA math); disks > 2 TiB are capped here and
        // refused by the installer.
        std.mem.writeInt(u32, e[12..16], @intCast(@min(p.sectors, std.math.maxInt(u32) - p.start)), .little);
    }
    mbr[510] = 0x55;
    mbr[511] = 0xAA;
}

/// Largest disk the appliance MBR describes completely (u32 LBAs).
pub const MBR_MAX_SECTORS: u64 = std.math.maxInt(u32);

/// MBR disk signature (bytes 440..443). UEFI MEDIA_HARDDRIVE_DP uses it (SignatureType 0x01)
/// to find the ESP of a Boot#### entry on an MBR disk.
pub fn mbrDiskSignature(mbr: *const [512]u8) u32 {
    return std.mem.readInt(u32, mbr[440..444], .little);
}

pub fn setMbrDiskSignature(mbr: *[512]u8, sig: u32) void {
    std.mem.writeInt(u32, mbr[440..444], sig, .little);
}

/// Exact match of writeApplianceMbr's table (any image size). Every other MBR is a host disk.
pub fn isApplianceMbr(mbr: *const [512]u8) bool {
    if (mbr[510] != 0x55 or mbr[511] != 0xAA or mbr[446 + 48 + 4] != 0) return false;
    for (applianceParts(MODEL_SLOT_REFLEX_LBA + 1), 0..) |p, i| {
        const e = mbr[446 + 16 * i ..][0..16];
        if (e[4] != p.kind or std.mem.readInt(u32, e[8..12], .little) != p.start) return false;
        const n = std.mem.readInt(u32, e[12..16], .little);
        if (if (i == 1) n == 0 else n != p.sectors) return false;
    }
    return true;
}

/// Slot header for `data`, as writeModelSlot commits it (shared with the host image builder).
pub fn makeModelSlotHeader(model_name: []const u8, role: []const u8, arch: []const u8, quant: []const u8, data: []const u8) ModelSlotHeader {
    var hdr = ModelSlotHeader{
        .model_bytes = data.len,
        .payload_checksum = @truncate(std.hash.Wyhash.hash(0, data)),
    };
    const n_len = @min(model_name.len, 64);
    @memcpy(hdr.model_name[0..n_len], model_name[0..n_len]);
    const r_len = @min(role.len, 16);
    @memcpy(hdr.role[0..r_len], role[0..r_len]);
    const a_len = @min(arch.len, 16);
    @memcpy(hdr.arch[0..a_len], arch[0..a_len]);
    const q_len = @min(quant.len, 16);
    @memcpy(hdr.quant[0..q_len], quant[0..q_len]);
    hdr.header_checksum = hdr.computeHeaderChecksum();
    return hdr;
}

pub const ModelSlotHeader = extern struct {
    magic: u64 = MODEL_SLOT_MAGIC,
    version: u32 = MODEL_SLOT_VERSION,
    model_bytes: u64 = 0,
    model_name: [64]u8 = [_]u8{0} ** 64,
    role: [16]u8 = [_]u8{0} ** 16, // "reflex", "tactical", "strategic"
    arch: [16]u8 = [_]u8{0} ** 16, // "modernbert", "qwen2", "instella"
    quant: [16]u8 = [_]u8{0} ** 16, // "q8_0", "q4_k_m"
    payload_checksum: u32 = 0,
    header_checksum: u32 = 0,
    reserved: [368]u8 = [_]u8{0} ** 368, // Pads struct to exactly 512 bytes

    pub fn computeHeaderChecksum(self: *const ModelSlotHeader) u32 {
        const bytes = std.mem.asBytes(self);
        // Hash bytes 0..140 (everything up to header_checksum)
        return @truncate(std.hash.Wyhash.hash(0, bytes[0..140]));
    }

    pub fn isValid(self: *const ModelSlotHeader) bool {
        if (self.magic != MODEL_SLOT_MAGIC) return false;
        if (self.version != MODEL_SLOT_VERSION) return false;
        if (self.model_bytes == 0) return false;
        return self.header_checksum == self.computeHeaderChecksum();
    }

    pub fn getModelName(self: *const ModelSlotHeader) []const u8 {
        const len = std.mem.indexOfScalar(u8, &self.model_name, 0) orelse self.model_name.len;
        return self.model_name[0..len];
    }

    pub fn getRole(self: *const ModelSlotHeader) []const u8 {
        const len = std.mem.indexOfScalar(u8, &self.role, 0) orelse self.role.len;
        return self.role[0..len];
    }

    pub fn getArch(self: *const ModelSlotHeader) []const u8 {
        const len = std.mem.indexOfScalar(u8, &self.arch, 0) orelse self.arch.len;
        return self.arch[0..len];
    }

    pub fn getQuant(self: *const ModelSlotHeader) []const u8 {
        const len = std.mem.indexOfScalar(u8, &self.quant, 0) orelse self.quant.len;
        return self.quant[0..len];
    }
};

comptime {
    if (@sizeOf(ModelSlotHeader) != 512) {
        @compileError("ModelSlotHeader must be exactly 512 bytes");
    }
}

// ============================================================================
// Legacy (v1) Write-Ahead Log Ring
// ============================================================================
// The 16-record ring at LBA 2048..2063 is superseded by the path-keyed journal in
// bfs/journal.zig. It is only read once, at boot, to migrate its records.

pub const WAL_MAGIC: u64 = 0x4B414F535F57414C; // "KAOS_WAL"
pub const WAL_VERSION: u32 = 1;
pub const WAL_START_LBA: u64 = 2048; // legacy ring; never reused by the journal
pub const WAL_RING_SECTORS: u64 = 16; // 16 sectors (8KB circular ring buffer)

pub const WalOpType = enum(u8) {
    none = 0,
    set_attribute = 1,
    create_inode = 2,
    update_balance = 3,
    checkpoint = 4,
    delete_inode = 5,
    set_data = 6,
};

pub const WalRecord = extern struct {
    magic: u64 = WAL_MAGIC, // 0..8
    version: u32 = WAL_VERSION, // 8..12
    checksum: u32 = 0, // 12..16 (Wyhash over bytes 16..512)
    seq: u64 = 0, // 16..24
    epoch: u64 = 0, // 24..32
    inode_id: u64 = 0, // 32..40
    op_type: u8 = 0, // 40
    reserved_op: u8 = 0, // 41
    key_len: u16 = 0, // 42..44
    val_len: u16 = 0, // 44..46
    pad1: [2]u8 = [_]u8{0} ** 2, // 46..48
    key: [64]u8 = [_]u8{0} ** 64, // 48..112
    val: [384]u8 = [_]u8{0} ** 384, // 112..496
    reserved: [16]u8 = [_]u8{0} ** 16, // 496..512 -> exactly 512 bytes

    pub fn computeChecksum(self: *const WalRecord) u32 {
        const bytes = std.mem.asBytes(self);
        return @truncate(std.hash.Wyhash.hash(0, bytes[16..512]));
    }

    pub fn isValid(self: *const WalRecord) bool {
        if (self.magic != WAL_MAGIC) return false;
        if (self.version != WAL_VERSION) return false;
        return self.checksum == self.computeChecksum();
    }

    pub fn init(seq: u64, epoch: u64, inode_id: u64, op: WalOpType, key_str: []const u8, val_bytes: []const u8) WalRecord {
        var rec = WalRecord{
            .magic = WAL_MAGIC,
            .version = WAL_VERSION,
            .seq = seq,
            .epoch = epoch,
            .inode_id = inode_id,
            .op_type = @intFromEnum(op),
        };
        const k_len = @min(key_str.len, 64);
        @memcpy(rec.key[0..k_len], key_str[0..k_len]);
        rec.key_len = @intCast(k_len);

        const v_len = @min(val_bytes.len, 384);
        @memcpy(rec.val[0..v_len], val_bytes[0..v_len]);
        rec.val_len = @intCast(v_len);

        rec.checksum = rec.computeChecksum();
        return rec;
    }

    pub fn initDeleteInode(seq: u64, epoch: u64, inode_id: u64, dir_path: []const u8, name: []const u8) WalRecord {
        return init(seq, epoch, inode_id, .delete_inode, dir_path, name);
    }

    pub fn initSetData(seq: u64, epoch: u64, inode_id: u64, dir_path: []const u8, name: []const u8, data: []const u8) WalRecord {
        var packed_val: [384]u8 = [_]u8{0} ** 384;
        const n_len: u8 = @intCast(@min(name.len, 64));
        packed_val[0] = n_len;
        if (n_len > 0) {
            @memcpy(packed_val[1 .. 1 + n_len], name[0..n_len]);
        }
        const max_data = 384 - 1 - @as(usize, n_len);
        const d_len = @min(data.len, max_data);
        if (d_len > 0) {
            @memcpy(packed_val[1 + n_len .. 1 + n_len + d_len], data[0..d_len]);
        }
        return init(seq, epoch, inode_id, .set_data, dir_path, packed_val[0 .. 1 + n_len + d_len]);
    }

    pub fn unpackSetData(self: *const WalRecord) struct { name: []const u8, data: []const u8 } {
        const v = self.getVal();
        if (v.len == 0) return .{ .name = "", .data = "" };
        const name_len = @min(@as(usize, v[0]), if (v.len > 1) v.len - 1 else 0);
        const name = v[1 .. 1 + name_len];
        const data = v[1 + name_len ..];
        return .{ .name = name, .data = data };
    }

    pub fn getKey(self: *const WalRecord) []const u8 {
        const len = @min(@as(usize, self.key_len), 64);
        return self.key[0..len];
    }

    pub fn getVal(self: *const WalRecord) []const u8 {
        const len = @min(@as(usize, self.val_len), 384);
        return self.val[0..len];
    }
};

comptime {
    if (@sizeOf(WalRecord) != 512) {
        @compileError("WalRecord must be exactly 512 bytes");
    }
}

pub const MockMemory = struct {
    const MAX_MOCK_SECTORS: usize = 512;
    lbas: [MAX_MOCK_SECTORS]u64 = [_]u64{std.math.maxInt(u64)} ** MAX_MOCK_SECTORS,
    data: [MAX_MOCK_SECTORS][512]u8 = undefined,
    count: usize = 0,

    pub fn init() MockMemory {
        return .{};
    }

    pub fn read(self: *MockMemory, lba: u64, buf: []u8) bool {
        for (self.lbas[0..self.count], 0..) |stored_lba, idx| {
            if (stored_lba == lba) {
                const to_copy = @min(buf.len, 512);
                @memcpy(buf[0..to_copy], self.data[idx][0..to_copy]);
                return true;
            }
        }
        // Never-written sectors read as zero, like a fresh disk.
        @memset(buf[0..@min(buf.len, 512)], 0);
        return true;
    }

    pub fn write(self: *MockMemory, lba: u64, buf: []const u8) bool {
        for (self.lbas[0..self.count], 0..) |stored_lba, idx| {
            if (stored_lba == lba) {
                const to_copy = @min(buf.len, 512);
                @memset(&self.data[idx], 0);
                @memcpy(self.data[idx][0..to_copy], buf[0..to_copy]);
                return true;
            }
        }
        if (self.count < MAX_MOCK_SECTORS) {
            const idx = self.count;
            self.lbas[idx] = lba;
            const to_copy = @min(buf.len, 512);
            @memset(&self.data[idx], 0);
            @memcpy(self.data[idx][0..to_copy], buf[0..to_copy]);
            self.count += 1;
            return true;
        }
        return false;
    }
};

// ============================================================================
// Storage Controller Classification
// ============================================================================

pub const StorageControllerType = enum(u8) {
    none = 0,
    nvme = 1,
    sata_ahci = 2,
    intel_raid = 3,
    scsi = 4,
    unknown_mass_storage = 5,

    pub fn asString(self: StorageControllerType) []const u8 {
        return switch (self) {
            .none => "None",
            .nvme => "Non-Volatile Memory (NVMe)",
            .sata_ahci => "Serial ATA (AHCI)",
            .intel_raid => "Intel Rapid Storage (RAID)",
            .scsi => "SCSI Storage Controller",
            .unknown_mass_storage => "Mass Storage Device",
        };
    }
};

pub const PartitionSignature = enum(u8) {
    none = 0,
    gpt = 1,
    mbr = 2,
    kaos_bfs = 3,
    exfat = 4,
    /// Not blank, but no table Kyaotik recognizes (raw LUKS/ZFS/LVM/ext4/Btrfs, superfloppy FAT/NTFS,
    /// backup-only GPT) or a read error: treated like a host disk, so formatting needs consent.
    unknown = 5,

    pub fn asString(self: PartitionSignature) []const u8 {
        return switch (self) {
            .none => "Unpartitioned Raw Media",
            .gpt => "GUID Partition Table (GPT)",
            .mbr => "Master Boot Record (MBR)",
            .kaos_bfs => "KaOS-BFS Superblock",
            .exfat => "exFAT Filesystem",
            .unknown => "Unrecognized Content or Read Error",
        };
    }
};

// ============================================================================
// Block Device Hardware Abstraction
// ============================================================================

pub const BlockDevice = struct {
    present: bool = false,
    controller_type: StorageControllerType = .none,
    model: [64]u8 = [_]u8{0} ** 64,
    model_len: usize = 0,
    block_size: u32 = 512,
    total_blocks: u64 = 0,
    capacity_gb: u64 = 0,
    media_id: u32 = 0,
    is_read_only: bool = false,
    /// Disk-consent gate: Kyaotik writes only to a disk it owns, i.e. one that already carries a
    /// KaOS-BFS superblock (set at boot) or that a paired user explicitly formatted
    /// (`formatBfsDisk`). Every write path funnels through `writeSectors`, which refuses
    /// otherwise, so no subsystem (Ghost Vault seal, storage sync, journal) can touch a host disk.
    owned: bool = false,
    is_removable: bool = false,
    /// The whole disk this image booted from (its device path prefixes LoadedImage.device_handle's).
    /// formatBfsDisk and the installer refuse it, and any removable disk.
    is_boot_disk: bool = false,
    /// The probe could not tell whether this is the boot disk (no boot device path, e.g. after a
    /// kexec buffer load, or no/malformed device path on this disk). Format and install refuse it.
    boot_disk_unknown: bool = false,
    is_logical_partition: bool = false,
    io_align: u32 = 0,

    // Error telemetry
    last_error_len: usize = 0,
    last_error: [48]u8 = [_]u8{0} ** 48,

    // PCI Hardware Association
    pci_vendor_id: u16 = 0,
    pci_device_id: u16 = 0,
    pci_bus: u8 = 0,
    pci_slot: u5 = 0,
    pci_func: u3 = 0,
    pci_bar0: u64 = 0,

    // Active UEFI Block I/O Protocol Handle (Long Mode Ring 0)
    block_io_handle: ?*uefi.protocol.BlockIo = null,

    // Cached Superblock
    cached_superblock: Superblock = .{},
    superblock_valid: bool = false,

    // Optional in-memory sector storage (used for mock testing in host mode)
    mock_memory: ?*MockMemory = null,
    /// Host tests: a flat whole-disk image (sector N at byte N*512), for tests that touch more
    /// sectors than MockMemory holds (installer). Takes precedence over mock_memory.
    mock_disk: ?[]u8 = null,

    // Durable journal state (bfs/journal.zig). Geometry is per-device so tests can shrink it.
    wal_seq: u64 = 0,
    wal_records_committed: u64 = 0,
    wal_records_recovered: u64 = 0,
    wal_last_recovered_seq: u64 = 0,
    wal_enabled: bool = true,
    journal_start_lba: u64 = journal_mod.START_LBA,
    journal_half_sectors: u64 = journal_mod.HALF_SECTORS,
    journal_active_half: u1 = 0,
    journal_generation: u64 = 0, // 0 until a half is recovered or formatted
    journal_max_gen: u64 = 0,
    journal_write_pos: u64 = 0,
    journal_full: bool = false,
    journal_dropped: u64 = 0,
    /// Device cache flushes issued (journal commit barriers, format, reboot/handover). Epoch 76f.
    flush_count: u64 = 0,
    journal_compactions: u64 = 0,
    legacy_wal_migrated: u64 = 0,

    pub fn recordError(self: *BlockDevice, comptime fmt: []const u8, args: anytype) void {
        var buf: [128]u8 = undefined;
        if (std.fmt.bufPrint(&buf, fmt, args)) |s| {
            const len = @min(s.len, self.last_error.len);
            @memcpy(self.last_error[0..len], s[0..len]);
            self.last_error_len = len;
        } else |_| {}
    }

    pub fn getLastError(self: *const BlockDevice) []const u8 {
        if (self.last_error_len > 0) return self.last_error[0..self.last_error_len];
        return "None";
    }

    pub fn getModelString(self: *const BlockDevice) []const u8 {
        if (self.model_len > 0) {
            return self.model[0..self.model_len];
        }
        return switch (self.controller_type) {
            .nvme => "NVMe Solid-State Drive",
            .sata_ahci => "SATA Solid-State Drive",
            .intel_raid => "Intel RST Storage Volume",
            else => if (self.present) "Physical Solid-State Drive" else "No Storage Detected",
        };
    }

    /// Reads raw 512-byte sectors from physical disk using page-aligned buffer
    pub fn readSectors(self: *BlockDevice, lba: u64, buf: []u8) bool {
        if (!self.present) return false;
        // ponytail: multi-sector bounce reads route through readSectorsBulk (64 KiB DMA + watchdog kick)
        if (buf.len > 512 and buf.len % 512 == 0) return self.readSectorsBulk(lba, buf);
        if (builtin.os.tag == .uefi) {
            if (self.block_io_handle) |bio| {
                var aligned_buf: [512]u8 align(4096) = undefined;
                bio.readBlocks(bio.media.media_id, lba, &aligned_buf) catch |err| {
                    self.recordError("Read:{any}", .{err});
                    return false;
                };
                if (buf.len >= 512) {
                    @memcpy(buf[0..512], &aligned_buf);
                }
                return true;
            }
        } else {
            if (self.mock_disk) |d| {
                if (lba >= d.len / 512) return false;
                const n = @min(buf.len, 512);
                @memcpy(buf[0..n], d[lba * 512 ..][0..n]);
                return true;
            }
            if (self.mock_memory) |mock| {
                return mock.read(lba, buf);
            }
        }
        return false;
    }

    /// Reads `buf.len / 512` consecutive sectors, in one Block I/O call when `buf` meets the
    /// media's alignment (otherwise sector by sector).
    pub fn readSectorsBulk(self: *BlockDevice, lba: u64, buf: []u8) bool {
        if (!self.present or buf.len % 512 != 0) return false;
        if (builtin.os.tag == .uefi) {
            if (self.block_io_handle) |bio| {
                const bs = bio.media.block_size;
                if (bs == 512) {
                    const chunk_size: usize = 64 * 1024; // 64 KiB universally supported by NVMe MDTS
                    var offset: usize = 0;
                    var cur_lba = lba;
                    var last_cb_mb: usize = 0;

                    while (offset < buf.len) {
                        watchdog_mod.kick(cpuid_mod.CpuFeatures.getMonotonicMs());
                        const chunk_len = @min(buf.len - offset, chunk_size);
                        bio.readBlocks(bio.media.media_id, cur_lba, bulk_io_bounce[0..chunk_len]) catch |err| {
                            self.recordError("ReadBulk:{any}", .{err});
                            return false;
                        };
                        @memcpy(buf[offset .. offset + chunk_len], bulk_io_bounce[0..chunk_len]);

                        offset += chunk_len;
                        cur_lba += chunk_len / 512;

                        if (progress_fn) |cb| {
                            const cur_mb = offset / (1024 * 1024);
                            if (cur_mb >= last_cb_mb + 1024 or offset == buf.len) {
                                last_cb_mb = cur_mb;
                                cb(offset, buf.len);
                            }
                        }
                    }
                    return true;
                }
            }
        }
        var k: usize = 0;
        while (k < buf.len / 512) : (k += 1) {
            if (!self.readSectors(lba + k, buf[k * 512 ..][0..512])) return false;
        }
        return true;
    }

    /// Writes raw 512-byte sectors to physical disk with hardware flush
    pub fn writeSectors(self: *BlockDevice, lba: u64, buf: []const u8) bool {
        if (!self.present or self.is_read_only) {
            self.recordError("ReadOnlyOrNotPresent", .{});
            return false;
        }
        if (!self.owned) {
            self.recordError("NotOwned: disk-consent gate", .{});
            return false;
        }
        if (builtin.os.tag == .uefi) {
            if (self.block_io_handle) |bio| {
                var aligned_buf: [512]u8 align(4096) = undefined;
                const to_copy = @min(buf.len, 512);
                @memset(&aligned_buf, 0);
                @memcpy(aligned_buf[0..to_copy], buf[0..to_copy]);
                bio.writeBlocks(bio.media.media_id, lba, &aligned_buf) catch |err| {
                    self.recordError("Write:{any}", .{err});
                    return false;
                };
                _ = bio.flushBlocks() catch {};
                return true;
            }
        } else {
            if (self.mock_disk) |d| {
                if (lba >= d.len / 512) return false;
                const sec = d[lba * 512 ..][0..512];
                const n = @min(buf.len, 512);
                @memset(sec, 0);
                @memcpy(sec[0..n], buf[0..n]);
                return true;
            }
            if (self.mock_memory) |mock| {
                return mock.write(lba, buf);
            }
        }
        return false;
    }

    /// Writes `buf.len / 512` consecutive sectors to physical disk with 64KB DMA chunks
    pub fn writeSectorsBulk(self: *BlockDevice, lba: u64, buf: []const u8) bool {
        if (!self.present or self.is_read_only or buf.len % 512 != 0) return false;
        if (!self.owned) {
            self.recordError("NotOwned: disk-consent gate", .{});
            return false;
        }
        if (builtin.os.tag == .uefi) {
            if (self.block_io_handle) |bio| {
                const bs = bio.media.block_size;
                if (bs == 512) {
                    const chunk_size: usize = 64 * 1024; // 64 KiB universally supported by all NVMe MDTS
                    var offset: usize = 0;
                    var cur_lba = lba;
                    var last_cb_mb: usize = 0;

                    while (offset < buf.len) {
                        watchdog_mod.kick(cpuid_mod.CpuFeatures.getMonotonicMs());
                        const chunk_len = @min(buf.len - offset, chunk_size);
                        @memcpy(bulk_io_bounce[0..chunk_len], buf[offset .. offset + chunk_len]);
                        bio.writeBlocks(bio.media.media_id, cur_lba, bulk_io_bounce[0..chunk_len]) catch |err| {
                            self.recordError("WriteBulk:{any}", .{err});
                            return false;
                        };

                        offset += chunk_len;
                        cur_lba += chunk_len / 512;

                        if (progress_fn) |cb| {
                            const cur_mb = offset / (1024 * 1024);
                            if (cur_mb >= last_cb_mb + 1024 or offset == buf.len) {
                                last_cb_mb = cur_mb;
                                cb(offset, buf.len);
                            }
                        }
                    }
                    return true;
                }
            }
        } else {
            if (self.mock_memory) |mock| if (self.mock_disk == null) {
                var k: usize = 0;
                while (k < buf.len / 512) : (k += 1) {
                    if (!mock.write(lba + k, buf[k * 512 ..][0..512])) return false;
                }
                return true;
            };
        }
        var k: usize = 0;
        while (k < buf.len / 512) : (k += 1) {
            if (!self.writeSectors(lba + k, buf[k * 512 ..][0..512])) return false;
        }
        _ = self.flush();
        return true;
    }

    /// Resolves LBA offset for a given NVMe Model Slot
    pub fn getModelSlotLba(slot: u8) ?u64 {
        return switch (slot) {
            0 => MODEL_SLOT_REFLEX_LBA,
            1 => MODEL_SLOT_TACTICAL_LBA,
            2 => MODEL_SLOT_STRATEGIC_LBA,
            3 => MODEL_SLOT_CODER_LBA,
            4 => MODEL_SLOT_THINKER_LBA,
            5 => MODEL_SLOT_SOVEREIGN_LBA,
            6 => MODEL_SLOT_VISION_LBA,
            7 => MODEL_SLOT_CUSTOM_LBA,
            else => null,
        };
    }

    /// Returns max capacity (in sectors) of a given Model Slot
    pub fn getModelSlotMaxSectors(slot: u8) u64 {
        return switch (slot) {
            0, 1 => MODEL_SLOT_SECTORS_1GB,
            2, 3, 4, 5, 6, 7 => MODEL_SLOT_SECTORS_32GB,
            else => 0,
        };
    }

    /// Reads and validates the ModelSlotHeader for a slot
    pub fn readModelSlotHeader(self: *BlockDevice, slot: u8) ?ModelSlotHeader {
        if (!self.present) return null;
        const slot_lba = getModelSlotLba(slot) orelse return null;
        var aligned_buf: [512]u8 align(4096) = undefined;
        if (!self.readSectors(slot_lba, &aligned_buf)) return null;
        const hdr_ptr: *const ModelSlotHeader = @ptrCast(&aligned_buf);
        if (hdr_ptr.isValid()) return hdr_ptr.*;
        return null;
    }

    /// Direct DMA stream read of a model payload from NVMe slot into DRAM buffer
    pub fn readModelSlot(self: *BlockDevice, slot: u8, dest: []u8) ?ModelSlotHeader {
        if (!self.present) return null;
        const hdr = self.readModelSlotHeader(slot) orelse return null;
        if (dest.len < hdr.model_bytes) return null;
        const slot_lba = getModelSlotLba(slot) orelse return null;
        const data_lba = slot_lba + 1;

        const full_sectors = hdr.model_bytes / 512;
        if (full_sectors > 0) {
            if (!self.readSectorsBulk(data_lba, dest[0 .. full_sectors * 512])) return null;
        }
        const remainder = hdr.model_bytes % 512;
        if (remainder > 0) {
            var tail: [512]u8 align(4096) = undefined;
            if (!self.readSectors(data_lba + full_sectors, &tail)) return null;
            @memcpy(dest[full_sectors * 512 .. hdr.model_bytes], tail[0..remainder]);
        }

        return hdr;
    }

    /// Writes model payload and commits ModelSlotHeader into NVMe slot
    pub fn writeModelSlot(
        self: *BlockDevice,
        slot: u8,
        model_name: []const u8,
        role: []const u8,
        arch: []const u8,
        quant: []const u8,
        data: []const u8,
    ) bool {
        if (!self.present or self.is_read_only) return false;
        const slot_lba = getModelSlotLba(slot) orelse return false;
        const max_sectors = getModelSlotMaxSectors(slot);
        const sectors_needed = (data.len + 511) / 512;
        if (sectors_needed + 1 > max_sectors) return false;

        const hdr = makeModelSlotHeader(model_name, role, arch, quant, data);

        // 1. Write payload sectors starting at slot_lba + 1
        const data_lba = slot_lba + 1;
        const full_sectors = data.len / 512;
        if (full_sectors > 0) {
            if (!self.writeSectorsBulk(data_lba, data[0 .. full_sectors * 512])) return false;
        }
        const remainder = data.len % 512;
        if (remainder > 0) {
            var tail: [512]u8 align(4096) = [_]u8{0} ** 512;
            @memcpy(tail[0..remainder], data[full_sectors * 512 ..]);
            if (!self.writeSectors(data_lba + full_sectors, &tail)) return false;
        }

        // 2. Commit slot header
        var aligned_hdr: [512]u8 align(4096) = undefined;
        @memcpy(aligned_hdr[0..512], std.mem.asBytes(&hdr));
        if (!self.writeSectors(slot_lba, &aligned_hdr)) return false;
        _ = self.flush();
        return true;
    }

    /// Flushes all pending writes to physical hardware media
    pub fn flush(self: *BlockDevice) bool {
        self.flush_count +%= 1;
        if (builtin.os.tag == .uefi) {
            if (self.block_io_handle) |bio| {
                _ = bio.flushBlocks() catch return false;
                return true;
            }
        }
        return true;
    }

    /// Writes a record into the legacy v1 ring (kept only so tests can fabricate old disks).
    pub fn writeWalRecord(self: *BlockDevice, rec: *WalRecord) bool {
        if (!self.present or self.is_read_only) return false;
        rec.checksum = rec.computeChecksum();
        var aligned_buf: [512]u8 align(4096) = undefined;
        @memset(&aligned_buf, 0);
        @memcpy(aligned_buf[0..@sizeOf(WalRecord)], std.mem.asBytes(rec));
        return self.writeSectors(WAL_START_LBA + (rec.seq % WAL_RING_SECTORS), &aligned_buf);
    }

    /// One-time migration of the legacy v1 ring into the journal: replays its file creates,
    /// updates and deletes (in sequence order) through `bfs`, which journals them, then erases
    /// the ring so it is never replayed again. Its attribute records are dropped: they name
    /// inodes by boot-local id, so replaying them would hit whichever inode now has that id.
    /// The ring is left intact when the journal cannot accept the migrated records.
    pub fn migrateLegacyWal(self: *BlockDevice, bfs: *bfs_mod.KaosBfs) usize {
        if (!self.present) return 0;

        var records: [WAL_RING_SECTORS]WalRecord = undefined;
        var count: usize = 0;
        var max_seq: u64 = 0;
        var i: u64 = 0;
        while (i < WAL_RING_SECTORS) : (i += 1) {
            var aligned_buf: [512]u8 align(4096) = undefined;
            if (!self.readSectors(WAL_START_LBA + i, &aligned_buf)) continue;
            const rec_ptr: *const WalRecord = @ptrCast(&aligned_buf);
            if (!rec_ptr.isValid()) continue;
            records[count] = rec_ptr.*;
            max_seq = @max(max_seq, rec_ptr.seq);
            count += 1;
        }
        if (count == 0) return 0;

        // Drop stale records from earlier ring cycles, then sort by seq
        const min_seq = if (max_seq >= WAL_RING_SECTORS) max_seq - (WAL_RING_SECTORS - 1) else 0;
        var active: usize = 0;
        for (records[0..count]) |rec| {
            if (rec.seq >= min_seq) {
                records[active] = rec;
                active += 1;
            }
        }
        std.mem.sort(WalRecord, records[0..active], {}, struct {
            fn lt(_: void, a: WalRecord, b: WalRecord) bool {
                return a.seq < b.seq;
            }
        }.lt);

        var migrated: usize = 0;
        for (records[0..active]) |*rec| {
            switch (rec.op_type) {
                @intFromEnum(WalOpType.create_inode) => _ = bfs.createFile(rec.getKey(), rec.getVal(), "") catch continue,
                @intFromEnum(WalOpType.set_data) => {
                    const unpacked = rec.unpackSetData();
                    _ = bfs.createFile(rec.getKey(), unpacked.name, unpacked.data) catch continue;
                },
                @intFromEnum(WalOpType.delete_inode) => bfs.unlinkFile(rec.getKey(), rec.getVal()) catch continue,
                else => continue,
            }
            migrated += 1;
        }

        if (journal_mod.isReady(self) and bfs.storage_dev == self) {
            var zero: [512]u8 align(4096) = [_]u8{0} ** 512;
            i = 0;
            while (i < WAL_RING_SECTORS) : (i += 1) {
                _ = self.writeSectors(WAL_START_LBA + i, &zero);
            }
        }
        self.legacy_wal_migrated += migrated;
        return migrated;
    }

    /// Loads KaOS-BFS superblock from LBA 1
    pub fn readSuperblock(self: *BlockDevice) bool {
        var aligned_buf: [512]u8 align(4096) = undefined;
        if (!self.readSectors(SUPERBLOCK_LBA, &aligned_buf)) return false;

        const sb_ptr: *const Superblock = @ptrCast(&aligned_buf);
        if (sb_ptr.isValid()) {
            self.cached_superblock = sb_ptr.*;
            self.superblock_valid = true;
            return true;
        }
        return false;
    }

    /// Writes and commits KaOS-BFS superblock to LBA 1
    pub fn writeSuperblock(self: *BlockDevice, epoch: u64, state_root: [32]u8, block_hash: [32]u8) bool {
        var sb = Superblock{
            .magic = SUPERBLOCK_MAGIC,
            .version = SUPERBLOCK_VERSION,
            .block_size = self.block_size,
            .total_sectors = self.total_blocks,
            .epoch_height = epoch,
            .state_root = state_root,
            .latest_block_hash = block_hash,
            .journal_start_lba = self.journal_start_lba,
            .journal_sectors = 2 * self.journal_half_sectors,
            .state_start_lba = 4096,
            .state_sectors = 16384,
        };
        sb.checksum = sb.computeChecksum();

        var aligned_buf: [512]u8 align(4096) = undefined;
        @memset(&aligned_buf, 0);
        @memcpy(aligned_buf[0..@sizeOf(Superblock)], std.mem.asBytes(&sb));
        if (self.writeSectors(SUPERBLOCK_LBA, &aligned_buf)) {
            self.cached_superblock = sb;
            self.superblock_valid = true;
            return true;
        }
        return false;
    }

    /// Detects existing host partition tables (GPT / MBR) or KaOS-BFS superblock to prevent accidental data loss.
    pub fn detectPartitionType(self: *BlockDevice) PartitionSignature {
        if (!self.present) return .none;

        var buf: [512]u8 align(4096) = undefined;

        // 1. Check LBA 0 for exFAT signature ("EXFAT   " at offset 3). Fail closed: a read error
        //    is .unknown (needs consent), never "blank".
        if (!self.readSectors(0, &buf)) return .unknown;
        if (buf[510] == 0x55 and buf[511] == 0xAA) {
            if (std.mem.eql(u8, buf[3..11], "EXFAT   ")) {
                return .exfat;
            }
        }

        // 2. Check LBA 1 for GPT Header signature ("EFI PART")
        if (!self.readSectors(1, &buf)) return .unknown;
        if (std.mem.eql(u8, buf[0..8], "EFI PART")) {
            return .gpt;
        }

        // 3. Check LBA 0 for MBR signature (0x55, 0xAA)
        if (!self.readSectors(0, &buf)) return .unknown;
        {
            if (buf[510] == 0x55 and buf[511] == 0xAA) {
                // Check if any of the 4 MBR partition table entries has a non-zero partition type
                const p1_type = buf[446 + 4];
                const p2_type = buf[462 + 4];
                const p3_type = buf[478 + 4];
                const p4_type = buf[494 + 4];
                if (p1_type != 0 or p2_type != 0 or p3_type != 0 or p4_type != 0) {
                    if (p1_type == 0xEE) {
                        return .gpt; // Protective MBR for GPT
                    }
                    // kaos.img: the exact appliance table plus a valid superblock is Kyaotik's own disk
                    if (isApplianceMbr(&buf) and self.readSuperblock()) return .kaos_bfs;
                    return .mbr;
                }
            }
        }

        // 4. Only if no host partitions exist, check if KaOS-BFS superblock is present at LBA 1
        if (self.readSuperblock()) return .kaos_bfs;

        // 5. Blank only when the first 1 MiB (LBA 0..2047) and the last 33 sectors (backup GPT)
        //    read back all zero. Anything else (LUKS, ZFS, LVM, ext4, Btrfs at LBA 128,
        //    superfloppy FAT/NTFS, backup-only GPT) is .unknown.
        //    Multi-sector reads go through readSectorsBulk, which kicks the watchdog per chunk.
        var chunk: [16 * 512]u8 align(4096) = undefined;
        const head_end: u64 = if (self.total_blocks > 2048 + 33) 2048 else self.total_blocks;
        var lba: u64 = 0;
        while (lba < head_end) {
            const n: usize = @intCast(@min(16, head_end - lba));
            if (!self.readSectors(lba, chunk[0 .. n * 512])) return .unknown;
            if (!std.mem.allEqual(u8, chunk[0 .. n * 512], 0)) return .unknown;
            lba += n;
        }
        if (head_end == 2048) {
            const tail = chunk[0 .. 33 * 512 - 17 * 512];
            if (!self.readSectors(self.total_blocks - 33, tail) or !std.mem.allEqual(u8, tail, 0)) return .unknown;
            if (!self.readSectors(self.total_blocks - 17, chunk[0 .. 16 * 512]) or !std.mem.allEqual(u8, chunk[0 .. 16 * 512], 0)) return .unknown;
            if (!self.readSectors(self.total_blocks - 1, &buf) or !std.mem.allEqual(u8, &buf, 0)) return .unknown;
        }
        return .none;
    }

    /// True if formatting needs confirm_wipe_legacy: a host table (GPT, MBR, exFAT) or any
    /// unrecognized content / read error (.unknown).
    pub fn hasExistingHostPartitions(self: *BlockDevice) bool {
        return needsConsent(self.detectPartitionType());
    }

    pub fn needsConsent(sig: PartitionSignature) bool {
        return sig == .gpt or sig == .mbr or sig == .exfat or sig == .unknown;
    }

    /// Formats the physical block device with clean KaOS-BFS superblock, initializes journal, and snapshots BFS namespace
    pub fn formatBfsDisk(self: *BlockDevice, bfs: *bfs_mod.KaosBfs, epoch: u64, state_root: [32]u8, block_hash: [32]u8, clear_legacy_gpt: bool) bool {
        return self.formatBfsDiskAs(bfs, epoch, state_root, block_hash, clear_legacy_gpt, null);
    }

    /// formatBfsDisk with the caller's detectPartitionType() result (null: detect here), so the
    /// installer scans the disk once.
    pub fn formatBfsDiskAs(self: *BlockDevice, bfs: *bfs_mod.KaosBfs, epoch: u64, state_root: [32]u8, block_hash: [32]u8, clear_legacy_gpt: bool, known: ?PartitionSignature) bool {
        if (!self.present or self.is_read_only) return false;
        if (self.boot_disk_unknown) {
            self.recordError("BootDiskUnknown", .{});
            return false;
        }
        if (self.is_boot_disk or self.is_removable) {
            self.recordError("BootOrRemovableDisk", .{});
            return false;
        }
        if (self.is_logical_partition) {
            self.recordError("NotWholeDisk", .{});
            return false;
        }
        if (self.block_size != 512) {
            self.recordError("UnsupportedBlockSize", .{});
            return false;
        }

        // Safety gate: host partitions or unrecognized content need explicit wipe confirmation
        if (needsConsent(known orelse self.detectPartitionType()) and !clear_legacy_gpt) {
            self.recordError("ConsentRequiredToWipeHost", .{});
            return false;
        }

        // Writes need ownership; it stays only if every step below succeeds.
        const was_owned = self.owned;
        self.owned = true;
        if (!self.formatSteps(bfs, epoch, state_root, block_hash, clear_legacy_gpt)) {
            self.owned = was_owned;
            return false;
        }

        // Attach: from now on every BFS mutation is journaled. Previously only boot attached
        // storage, so an online format journaled nothing until the next reboot (Epoch 76c).
        bfs.attachStorage(self);
        return true;
    }

    fn formatSteps(self: *BlockDevice, bfs: *bfs_mod.KaosBfs, epoch: u64, state_root: [32]u8, block_hash: [32]u8, clear_legacy_gpt: bool) bool {
        var zero_sec: [512]u8 align(4096) = [_]u8{0} ** 512;
        // 1. LBA 0 (legacy/protective MBR) and LBA 2..33 (primary GPT entries) when wiping a host
        //    disk; the last 33 sectors (backup GPT) always. Leaving a backup GPT lets firmware
        //    "repair" the primary GPT over the superblock at LBA 1.
        if (clear_legacy_gpt) {
            if (!self.writeSectors(0, &zero_sec)) return false;
            var lba: u64 = 2;
            while (lba <= 33) : (lba += 1) {
                if (!self.writeSectors(lba, &zero_sec)) return false;
            }
        }
        if (self.total_blocks > 67) {
            var lba = self.total_blocks - 33;
            while (lba < self.total_blocks) : (lba += 1) {
                if (!self.writeSectors(lba, &zero_sec)) return false;
            }
        }

        // 2. Commit fresh KaOS-BFS Superblock at LBA 1
        if (!self.writeSuperblock(epoch, state_root, block_hash)) return false;

        // 3. Re-initialize the A/B double-buffered journal at LBA 20480
        if (!journal_mod.format(self)) return false;

        // 4. Snapshot current BFS hierarchy (directories, files, smart folders, indices) into the journal
        _ = journal_mod.compact(self, bfs);

        // 5. Hardware flush
        return self.flush();
    }

    /// Loads Ghost Vault hardware seal from LBA 8192 on physical SSD
    pub fn readGhostVault(self: *BlockDevice, vault: *ghost_vault_mod.GhostVault) bool {
        var aligned_buf: [512]u8 align(4096) = undefined;
        if (!self.readSectors(GHOST_VAULT_LBA, &aligned_buf)) return false;

        const candidate: *const ghost_vault_mod.GhostVault = @ptrCast(&aligned_buf);
        if (candidate.isValid()) {
            vault.* = candidate.*;
            return true;
        }
        return false;
    }

    /// Flushes Ghost Vault hardware seal to LBA 8192 on physical SSD
    pub fn writeGhostVault(self: *BlockDevice, vault: *const ghost_vault_mod.GhostVault) bool {
        var aligned_buf: [512]u8 align(4096) = undefined;
        @memset(&aligned_buf, 0);
        @memcpy(aligned_buf[0..@sizeOf(ghost_vault_mod.GhostVault)], std.mem.asBytes(vault));
        return self.writeSectors(GHOST_VAULT_LBA, &aligned_buf);
    }

    /// Registers the storage controller and block device as live Inodes in Kaos-BFS
    pub fn registerInBfs(self: *const BlockDevice, bfs: *bfs_mod.KaosBfs) !void {
        if (!self.present) return;

        _ = try bfs.createDirectory("/kos/dev", "storage");
        try bfs.createIndex("class");
        try bfs.createIndex("subclass");
        try bfs.createIndex("capacity_gb");

        const dev_inode = try bfs.createFile("/kos/dev/storage", "0", "Physical Solid-State Drive");
        try bfs.setAttribute(dev_inode.id, "class", bfs_types.AttrValue.makeString("storage"));
        try bfs.setAttribute(dev_inode.id, "subclass", bfs_types.AttrValue.makeString(self.controller_type.asString()));
        try bfs.setAttribute(dev_inode.id, "model", bfs_types.AttrValue.makeString(self.getModelString()));
        try bfs.setAttribute(dev_inode.id, "capacity_gb", .{ .Int = self.capacity_gb });
        try bfs.setAttribute(dev_inode.id, "block_size", .{ .Int = self.block_size });
        try bfs.setAttribute(dev_inode.id, "total_blocks", .{ .Int = self.total_blocks });
        try bfs.setAttribute(dev_inode.id, "media_id", .{ .Int = self.media_id });
        try bfs.setAttribute(dev_inode.id, "pci_vendor_id", .{ .Int = self.pci_vendor_id });
        try bfs.setAttribute(dev_inode.id, "pci_device_id", .{ .Int = self.pci_device_id });
        try bfs.setAttribute(dev_inode.id, "pci_bar0", .{ .Int = self.pci_bar0 });
        try bfs.setAttribute(dev_inode.id, "superblock_valid", .{ .Int = if (self.superblock_valid) 1 else 0 });
        try bfs.setAttribute(dev_inode.id, "wal_start_lba", .{ .Int = self.journal_start_lba });
        try bfs.setAttribute(dev_inode.id, "wal_capacity_sectors", .{ .Int = 2 * self.journal_half_sectors });
        try bfs.setAttribute(dev_inode.id, "wal_generation", .{ .Int = self.journal_generation });
        try bfs.setAttribute(dev_inode.id, "wal_dropped", .{ .Int = self.journal_dropped });
        try bfs.setAttribute(dev_inode.id, "wal_seq", .{ .Int = self.wal_seq });
        try bfs.setAttribute(dev_inode.id, "wal_committed", .{ .Int = self.wal_records_committed });
        try bfs.setAttribute(dev_inode.id, "wal_recovered", .{ .Int = self.wal_records_recovered });
        try bfs.setAttribute(dev_inode.id, "status", bfs_types.AttrValue.makeString("online"));
    }
};

// ============================================================================
// Hardware Probing Engine
// ============================================================================

/// Byte length of a UEFI device path up to (not including) its end node; 0 if malformed or > 4 KiB.
pub fn devicePathLen(p: [*]const u8) usize {
    var i: usize = 0;
    while (i + 4 <= 4096) {
        if (p[i] == 0x7F) return i;
        const len = std.mem.readInt(u16, p[i + 2 ..][0..2], .little);
        if (len < 4) return 0;
        i += len;
    }
    return 0;
}

/// True when `disk` (a whole-disk path) is a node-aligned prefix of `boot` (a disk or partition).
pub fn devicePathIsPrefix(disk: [*]const u8, boot: [*]const u8) bool {
    const dl = devicePathLen(disk);
    const bl = devicePathLen(boot);
    return dl > 0 and dl <= bl and std.mem.eql(u8, disk[0..dl], boot[0..dl]);
}

/// True when any node of the path is a USB messaging node (USB, USB class, USB WWID).
pub fn devicePathHasUsb(p: [*]const u8) bool {
    const n = devicePathLen(p);
    var i: usize = 0;
    while (i < n) : (i += std.mem.readInt(u16, p[i + 2 ..][0..2], .little)) {
        if (p[i] == 0x03 and (p[i + 1] == 0x05 or p[i + 1] == 0x0F or p[i + 1] == 0x10)) return true;
    }
    return false;
}

/// Controller kind from the disk's own device path (NVMe, SATA, SCSI, USB messaging nodes).
pub fn devicePathController(p: [*]const u8) StorageControllerType {
    const n = devicePathLen(p);
    var kind: StorageControllerType = .unknown_mass_storage;
    var i: usize = 0;
    while (i < n) : (i += std.mem.readInt(u16, p[i + 2 ..][0..2], .little)) {
        if (p[i] != 0x03) continue;
        switch (p[i + 1]) {
            0x17 => kind = .nvme,
            0x12 => kind = .sata_ahci,
            0x02 => kind = .scsi,
            0x05, 0x0F, 0x10 => return .unknown_mass_storage, // USB wins over what it bridges
            else => {},
        }
    }
    return kind;
}

pub const ProbeCandidate = struct {
    logical: bool,
    removable: bool, // BlockIo media.removable_media
    usb: bool, // a USB node in the device path (enclosures often report removable_media = 0)
    boot: bool, // device path prefixes the boot volume's
    /// No boot device path (kexec buffer load) or no/malformed path on this disk: cannot rule
    /// out that it is the boot disk. Ranked as today; format and install refuse it.
    boot_unknown: bool = false,
    block_size: u32,
    total_sectors: u64,
    kaos: bool = false, // valid KaOS superblock at LBA 1

    pub fn fixed(c: ProbeCandidate) bool {
        return !c.logical and !c.removable and !c.usb and c.block_size == 512;
    }
};

pub const probe_reject: u8 = 255;

/// Lower is better. 0: the installed system disk (boot, fixed, KaOS). 1: a fixed non-boot KaOS
/// disk (beats a larger host disk). 2: a fixed non-boot disk the MBR installer can take
/// (<= 2 TiB). 3: a larger fixed non-boot disk (format only). 4: last resort (boot, removable,
/// USB or 4Kn; format and install refuse it). Logical partitions are never chosen.
pub fn probeRank(c: ProbeCandidate) u8 {
    if (c.logical or c.total_sectors == 0) return probe_reject;
    if (!c.fixed()) return 4;
    if (c.boot) return if (c.kaos) 0 else 4;
    if (c.kaos) return 1;
    return if (c.total_sectors <= MBR_MAX_SECTORS) 2 else 3;
}

/// KaOS owns a disk with this LBA 0 and LBA 1 only as detectPartitionType would decide: a valid
/// superblock and no host table at LBA 0 (exFAT, or an MBR other than the appliance one). A host
/// OS installed over an old KaOS disk leaves a stale superblock at LBA 1.
pub fn kaosOwnedSectors(lba0: *const [512]u8, lba1: *const [512]u8) bool {
    const sb: *const Superblock = @ptrCast(@alignCast(lba1));
    if (!sb.isValid()) return false;
    if (lba0[510] != 0x55 or lba0[511] != 0xAA) return true;
    if (std.mem.eql(u8, lba0[3..11], "EXFAT   ")) return false;
    for (0..4) |i| if (lba0[446 + 16 * i + 4] != 0) return isApplianceMbr(lba0);
    return true;
}

fn hasKaosSuperblock(bio: *uefi.protocol.BlockIo) bool {
    var lba0: [512]u8 align(4096) = undefined;
    var lba1: [512]u8 align(4096) = undefined;
    bio.readBlocks(bio.media.media_id, 0, &lba0) catch return false;
    bio.readBlocks(bio.media.media_id, SUPERBLOCK_LBA, &lba1) catch return false;
    return kaosOwnedSectors(&lba0, &lba1);
}

/// (device, function) of the last PCI node of a device path: the disk's controller.
pub const PciAt = struct { dev: u8, func: u8 };

pub fn devicePathLastPci(p: [*]const u8) ?PciAt {
    const n = devicePathLen(p);
    var found: ?PciAt = null;
    var i: usize = 0;
    while (i < n) : (i += std.mem.readInt(u16, p[i + 2 ..][0..2], .little)) {
        if (p[i] == 0x01 and p[i + 1] == 0x01 and std.mem.readInt(u16, p[i + 2 ..][0..2], .little) >= 6) found = .{ .func = p[i + 4], .dev = p[i + 5] };
    }
    return found;
}

pub fn probeStorage(bs_opt: ?*uefi.tables.BootServices, pci_devs: []const pci_mod.PciDevice) BlockDevice {
    var dev = BlockDevice{};

    // 1. Correlate PCI Mass Storage Controller
    for (pci_devs) |pdev| {
        if (pdev.class_code == 0x01) { // Mass Storage
            dev.pci_vendor_id = pdev.vendor_id;
            dev.pci_device_id = pdev.device_id;
            dev.pci_bus = pdev.addr.bus;
            dev.pci_slot = pdev.addr.device;
            dev.pci_func = pdev.addr.function;
            dev.pci_bar0 = pdev.bars[0].base_address;

            switch (pdev.subclass) {
                0x08 => dev.controller_type = .nvme,
                0x06 => dev.controller_type = .sata_ahci,
                0x04 => dev.controller_type = .intel_raid,
                0x00 => dev.controller_type = .scsi,
                else => dev.controller_type = .unknown_mass_storage,
            }
            break;
        }
    }

    // 2. Query UEFI EFI_BLOCK_IO_PROTOCOL
    if (builtin.os.tag == .uefi) {
        if (bs_opt) |bs| {
            var handles: [*]uefi.Handle = undefined;
            var num_handles: usize = 0;
            if (bs._locateHandleBuffer(.by_protocol, &uefi.protocol.BlockIo.guid, null, &num_handles, &handles) == .success) {
                defer _ = bs._freePool(@ptrCast(handles));

                // Device path of the volume this image booted from: a whole disk whose path is a
                // prefix of it is the boot disk (installer/format must never write it).
                var boot_path: ?[*]const u8 = null;
                var li_ptr: ?*uefi.protocol.LoadedImage = null;
                if (bs._handleProtocol(uefi.handle, &uefi.protocol.LoadedImage.guid, @ptrCast(&li_ptr)) == .success) {
                    if (li_ptr) |li| if (li.device_handle) |bdev| {
                        var bp: ?[*]const u8 = null;
                        if (bs._handleProtocol(bdev, &uefi.protocol.DevicePath.guid, @ptrCast(&bp)) == .success) boot_path = bp;
                    };
                }

                // One pass: every whole-disk handle gets a rank (probeRank); the best rank wins,
                // ties go to the larger disk. Logical partitions are never chosen.
                var best: u8 = probe_reject;
                var chosen_path: ?[*]const u8 = null;
                for (0..num_handles) |i| {
                    var block_io_ptr: ?*uefi.protocol.BlockIo = null;
                    if (bs._handleProtocol(handles[i], &uefi.protocol.BlockIo.guid, @ptrCast(&block_io_ptr)) != .success) continue;
                    const bio = block_io_ptr orelse continue;
                    const m = bio.media;
                    if (!m.media_present or m.block_size == 0 or m.last_block == 0) continue;
                    var dp: ?[*]const u8 = null;
                    if (bs._handleProtocol(handles[i], &uefi.protocol.DevicePath.guid, @ptrCast(&dp)) != .success) dp = null;
                    var c = ProbeCandidate{
                        .logical = m.logical_partition,
                        .removable = m.removable_media,
                        .usb = if (dp) |p| devicePathHasUsb(p) else false,
                        .boot = if (dp != null and boot_path != null) devicePathIsPrefix(dp.?, boot_path.?) else false,
                        .boot_unknown = boot_path == null or dp == null or devicePathLen(dp.?) == 0,
                        .block_size = m.block_size,
                        .total_sectors = m.last_block + 1,
                    };
                    if (c.fixed()) c.kaos = hasKaosSuperblock(bio);
                    const rank = probeRank(c);
                    if (rank == probe_reject) continue;
                    if (rank > best or (rank == best and c.total_sectors <= dev.total_blocks)) continue;
                    best = rank;
                    chosen_path = dp;
                    dev.present = true;
                    dev.block_io_handle = bio;
                    dev.media_id = m.media_id;
                    dev.block_size = m.block_size;
                    dev.total_blocks = c.total_sectors;
                    dev.capacity_gb = c.total_sectors * m.block_size / (1024 * 1024 * 1024);
                    dev.is_read_only = m.read_only;
                    dev.is_removable = c.removable or c.usb;
                    dev.is_boot_disk = c.boot;
                    dev.boot_disk_unknown = c.boot_unknown;
                    dev.is_logical_partition = false;
                    dev.io_align = m.io_align;
                }
                // Describe the chosen disk, not the first PCI storage controller: the kind comes
                // from its device path; PCI fields only from the one mass-storage controller whose
                // device/function match the path's last PCI node (cleared when none or several).
                if (dev.present) {
                    dev.controller_type = if (chosen_path) |p| devicePathController(p) else .unknown_mass_storage;
                    dev.pci_vendor_id = 0;
                    dev.pci_device_id = 0;
                    dev.pci_bus = 0;
                    dev.pci_slot = 0;
                    dev.pci_func = 0;
                    dev.pci_bar0 = 0;
                    if (if (chosen_path) |p| devicePathLastPci(p) else null) |at| {
                        var match: ?pci_mod.PciDevice = null;
                        var count: usize = 0;
                        for (pci_devs) |pdev| {
                            if (pdev.class_code == 0x01 and pdev.addr.device == at.dev and pdev.addr.function == at.func) {
                                match = pdev;
                                count += 1;
                            }
                        }
                        if (count == 1) {
                            const pdev = match.?;
                            dev.pci_vendor_id = pdev.vendor_id;
                            dev.pci_device_id = pdev.device_id;
                            dev.pci_bus = pdev.addr.bus;
                            dev.pci_slot = pdev.addr.device;
                            dev.pci_func = pdev.addr.function;
                            dev.pci_bar0 = pdev.bars[0].base_address;
                        }
                    }
                }
            }
        }
    } else {
        // Host emulator mock block device (256 GB simulated SSD)
        if (dev.controller_type != .none) {
            dev.present = true;
            dev.block_size = 512;
            dev.total_blocks = 500118192; // ~256GB
            dev.capacity_gb = 238;
            dev.media_id = 1;
            dev.owned = true; // simulated disk: nothing to protect
        }
    }

    // 3. Populate default model string based on controller and capacity
    if (dev.present and dev.model_len == 0) {
        var m_buf: [64]u8 = undefined;
        const type_name = switch (dev.controller_type) {
            .nvme => "NVMe SSD",
            .sata_ahci => "SATA SSD",
            .intel_raid => "Intel RST SSD",
            else => "Solid-State Drive",
        };
        const s = std.fmt.bufPrint(&m_buf, "{s} ({d} GB)", .{ type_name, dev.capacity_gb }) catch "Solid-State Drive";
        @memcpy(dev.model[0..s.len], s);
        dev.model_len = s.len;
    }

    return dev;
}
