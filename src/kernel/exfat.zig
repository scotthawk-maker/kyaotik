//! Pure Zig In-Kernel exFAT Filesystem Reader (Read-Only)
//!
//! Provides bare-metal parsing and high-throughput streaming of exFAT partitions
//! directly over UEFI Block I/O protocol and Kyaotik BlockDevice abstractions.
//! Eliminates FAT32 4 GiB single-file limitations for 16.87 GB+ LLM model weights.
//! Supports contiguous Stream Extension DMA (`NoFatChain`) for zero-FAT-lookup reads.

const std = @import("std");
const builtin = @import("builtin");
const uefi = std.os.uefi;

// ============================================================================
// On-Disk exFAT Specification Structures (ECMA-402 / Microsoft exFAT 1.00)
// ============================================================================

pub const EXFAT_MAGIC = "EXFAT   ";
pub const BOOT_SIGNATURE: u16 = 0xAA55;

pub const ENTRY_TYPE_END: u8 = 0x00;
pub const ENTRY_TYPE_FILE: u8 = 0x85;
pub const ENTRY_TYPE_STREAM: u8 = 0xC0;
pub const ENTRY_TYPE_NAME: u8 = 0xC1;

pub const FLAG_ALLOCATION_POSSIBLE: u8 = 0x01;
pub const FLAG_NO_FAT_CHAIN: u8 = 0x02;

pub const ATTR_READ_ONLY: u16 = 0x0001;
pub const ATTR_HIDDEN: u16 = 0x0002;
pub const ATTR_SYSTEM: u16 = 0x0004;
pub const ATTR_DIRECTORY: u16 = 0x0010;
pub const ATTR_ARCHIVE: u16 = 0x0020;

/// Main Volume Boot Record (Sector 0 of the exFAT partition - 512 bytes)
pub const Vbr = extern struct {
    jump_boot: [3]u8 = [_]u8{ 0xEB, 0x76, 0x90 },
    fs_name: [8]u8 = EXFAT_MAGIC.*,
    must_be_zero: [53]u8 = [_]u8{0} ** 53,
    partition_offset: u64 = 0, // In sectors from start of physical disk
    volume_length: u64 = 0, // In sectors
    fat_offset: u32 = 0, // In sectors from start of partition
    fat_length: u32 = 0, // In sectors
    cluster_heap_offset: u32 = 0, // In sectors from start of partition
    cluster_count: u32 = 0,
    root_dir_first_cluster: u32 = 0,
    volume_serial_number: u32 = 0,
    fs_revision: u16 = 0x0100,
    volume_flags: u16 = 0,
    bytes_per_sector_shift: u8 = 9, // 9 = 512 bytes, 12 = 4096 bytes
    sectors_per_cluster_shift: u8 = 6, // 6 = 64 sectors (32 KB per cluster at 512b)
    number_of_fats: u8 = 1,
    drive_select: u8 = 0x80,
    percent_in_use: u8 = 0,
    reserved: [7]u8 = [_]u8{0} ** 7,
    boot_code: [390]u8 = [_]u8{0} ** 390,
    boot_signature: u16 = BOOT_SIGNATURE,

    pub fn isValid(self: *const Vbr) bool {
        if (!std.mem.eql(u8, &self.fs_name, EXFAT_MAGIC)) return false;
        if (self.boot_signature != BOOT_SIGNATURE) return false;
        if (self.bytes_per_sector_shift < 9 or self.bytes_per_sector_shift > 12) return false;
        if (self.number_of_fats == 0) return false;
        if (self.cluster_heap_offset == 0 or self.cluster_count == 0) return false;
        if (self.root_dir_first_cluster < 2) return false;
        return true;
    }

    pub inline fn bytesPerSector(self: *const Vbr) u32 {
        return @as(u32, 1) << @truncate(self.bytes_per_sector_shift);
    }

    pub inline fn sectorsPerCluster(self: *const Vbr) u32 {
        return @as(u32, 1) << @truncate(self.sectors_per_cluster_shift);
    }

    pub inline fn bytesPerCluster(self: *const Vbr) u64 {
        return @as(u64, self.bytesPerSector()) * @as(u64, self.sectorsPerCluster());
    }

    /// Converts cluster index (>= 2) to partition-relative LBA
    pub inline fn clusterToLba(self: *const Vbr, cluster: u32) u64 {
        if (cluster < 2) return 0;
        const cluster_idx: u64 = cluster - 2;
        return @as(u64, self.cluster_heap_offset) + cluster_idx * @as(u64, self.sectorsPerCluster());
    }
};

comptime {
    if (@sizeOf(Vbr) != 512) {
        @compileError("exFAT Vbr must be exactly 512 bytes");
    }
}

/// Primary Directory Entry: File Directory Entry (0x85)
pub const FileDirEntry = extern struct {
    entry_type: u8 = ENTRY_TYPE_FILE,
    secondary_count: u8 = 0,
    set_checksum: u16 = 0,
    file_attributes: u16 = 0,
    reserved1: u16 = 0,
    create_timestamp: u32 = 0,
    last_modified_timestamp: u32 = 0,
    last_accessed_timestamp: u32 = 0,
    create_10ms_increment: u8 = 0,
    last_modified_10ms_increment: u8 = 0,
    create_utc_offset: u8 = 0,
    last_modified_utc_offset: u8 = 0,
    last_accessed_utc_offset: u8 = 0,
    reserved2: [7]u8 = [_]u8{0} ** 7,

    pub inline fn isDirectory(self: *const FileDirEntry) bool {
        return (self.file_attributes & ATTR_DIRECTORY) != 0;
    }
};

/// Secondary Directory Entry: Stream Extension Entry (0xC0)
pub const StreamExtEntry = extern struct {
    entry_type: u8 = ENTRY_TYPE_STREAM,
    flags: u8 = 0, // bit 0: allocation_possible, bit 1: no_fat_chain
    reserved1: u8 = 0,
    name_length: u8 = 0,
    name_hash: u16 = 0,
    reserved2: u16 = 0,
    valid_data_length: u64 = 0,
    reserved3: u32 = 0,
    first_cluster: u32 = 0,
    data_length: u64 = 0,

    pub inline fn isContiguous(self: *const StreamExtEntry) bool {
        return (self.flags & FLAG_NO_FAT_CHAIN) != 0;
    }
};

/// Secondary Directory Entry: File Name Entry (0xC1)
pub const FileNameEntry = extern struct {
    entry_type: u8 = ENTRY_TYPE_NAME,
    flags: u8 = 0,
    file_name: [15]u16 = [_]u16{0} ** 15, // 15 UTF-16LE characters
};

comptime {
    if (@sizeOf(FileDirEntry) != 32) @compileError("FileDirEntry must be 32 bytes");
    if (@sizeOf(StreamExtEntry) != 32) @compileError("StreamExtEntry must be 32 bytes");
    if (@sizeOf(FileNameEntry) != 32) @compileError("FileNameEntry must be 32 bytes");
}

// ============================================================================
// Block Reader Abstraction
// ============================================================================

pub const BlockReader = struct {
    ctx: *anyopaque,
    read_sectors: *const fn (ctx: *anyopaque, lba: u64, buf: []u8) bool,
    read_bulk: ?*const fn (ctx: *anyopaque, lba: u64, buf: []u8) bool = null,

    pub fn readSector(self: BlockReader, lba: u64, buf: []u8) bool {
        return self.read_sectors(self.ctx, lba, buf);
    }

    pub fn readBulk(self: BlockReader, lba: u64, buf: []u8) bool {
        if (self.read_bulk) |bulk_fn| {
            return bulk_fn(self.ctx, lba, buf);
        }
        var off: usize = 0;
        var cur_lba = lba;
        while (off < buf.len) : ({
            off += 512;
            cur_lba += 1;
        }) {
            const chunk = @min(buf.len - off, 512);
            var sec: [512]u8 align(16) = undefined;
            if (!self.readSector(cur_lba, &sec)) return false;
            @memcpy(buf[off .. off + chunk], sec[0..chunk]);
        }
        return true;
    }
};

// ============================================================================
// File Search & Inspection Results
// ============================================================================

pub const FileInfo = struct {
    first_cluster: u32,
    file_size: u64,
    is_contiguous: bool,
    is_directory: bool,
};

/// Probes whether a sector buffer contains a valid exFAT VBR
pub fn isExfat(sector: []const u8) bool {
    if (sector.len < 512) return false;
    const vbr: *const Vbr = @ptrCast(@alignCast(sector.ptr));
    return vbr.isValid();
}

/// Reads and parses the exFAT VBR from LBA 0 of a partition
pub fn readVbr(reader: BlockReader) ?Vbr {
    var sec: [512]u8 align(4096) = undefined;
    if (!reader.readSector(0, &sec)) return null;
    const vbr: *const Vbr = @ptrCast(&sec);
    if (!vbr.isValid()) return null;
    return vbr.*;
}

/// Checks if a file name in an exFAT directory entry matches a target ASCII name (case-insensitive)
fn matchesName(target: []const u8, name_buf: []const u16, name_len: usize) bool {
    if (target.len != name_len) return false;
    for (target, 0..) |c, i| {
        const u16_val = name_buf[i];
        if (u16_val > 127) return false; // Non-ASCII
        const ascii_char: u8 = @truncate(u16_val);
        if (std.ascii.toLower(c) != std.ascii.toLower(ascii_char)) return false;
    }
    return true;
}

/// Scans a single directory (starting at `dir_cluster`) for `target_name`.
/// Supports contiguous and non-contiguous directories.
pub fn findInDirectory(reader: BlockReader, vbr: *const Vbr, dir_cluster: u32, dir_is_contiguous: bool, target_name: []const u8) ?FileInfo {
    var cur_cluster = dir_cluster;
    var cluster_buf: [4096]u8 align(4096) = undefined;
    const spc = vbr.sectorsPerCluster();
    const bps = vbr.bytesPerSector();

    while (cur_cluster >= 2 and cur_cluster < 0xFFFFFFF8) {
        const cluster_lba = vbr.clusterToLba(cur_cluster);

        // Read sectors in cluster
        var s: u32 = 0;
        while (s < spc) {
            const sectors_to_read = @min(spc - s, @as(u32, @intCast(cluster_buf.len / bps)));
            const bytes_to_read = sectors_to_read * bps;
            const lba = cluster_lba + s;

            if (!reader.readBulk(lba, cluster_buf[0..bytes_to_read])) return null;

            // Iterate 32-byte directory entries in the buffer
            var entry_idx: usize = 0;
            const max_entries = bytes_to_read / 32;

            while (entry_idx < max_entries) {
                const entry_offset = entry_idx * 32;
                const entry_type = cluster_buf[entry_offset];

                // 0x00 marks end of directory
                if (entry_type == ENTRY_TYPE_END) return null;

                // 0x85 marks a primary File Directory Entry
                if (entry_type == ENTRY_TYPE_FILE) {
                    const fde: *const FileDirEntry = @ptrCast(@alignCast(&cluster_buf[entry_offset]));
                    const secondary_count = fde.secondary_count;

                    if (secondary_count >= 2 and entry_idx + secondary_count < max_entries) {
                        // Entry 1 must be Stream Extension (0xC0)
                        const stream_offset = (entry_idx + 1) * 32;
                        if (cluster_buf[stream_offset] == ENTRY_TYPE_STREAM) {
                            const stream: *const StreamExtEntry = @ptrCast(@alignCast(&cluster_buf[stream_offset]));
                            const name_len = stream.name_length;

                            // Entries 2..N are File Name Entries (0xC1)
                            var full_name: [256]u16 = [_]u16{0} ** 256;
                            var chars_copied: usize = 0;

                            for (2..secondary_count + 1) |sec_idx| {
                                const name_offset = (entry_idx + sec_idx) * 32;
                                if (cluster_buf[name_offset] == ENTRY_TYPE_NAME) {
                                    const ne: *const FileNameEntry = @ptrCast(@alignCast(&cluster_buf[name_offset]));
                                    const to_copy = @min(name_len - chars_copied, 15);
                                    @memcpy(full_name[chars_copied .. chars_copied + to_copy], ne.file_name[0..to_copy]);
                                    chars_copied += to_copy;
                                }
                            }

                            if (matchesName(target_name, &full_name, name_len)) {
                                return FileInfo{
                                    .first_cluster = stream.first_cluster,
                                    .file_size = stream.valid_data_length,
                                    .is_contiguous = stream.isContiguous(),
                                    .is_directory = fde.isDirectory(),
                                };
                            }
                        }
                    }

                    // Advance past primary entry + its secondary entries
                    entry_idx += 1 + secondary_count;
                    continue;
                }

                entry_idx += 1;
            }

            s += sectors_to_read;
        }

        // Advance to next directory cluster
        if (dir_is_contiguous) {
            cur_cluster += 1;
        } else {
            // Read next cluster from FAT table
            const fat_sector = vbr.fat_offset + (cur_cluster * 4) / bps;
            const fat_offset = (cur_cluster * 4) % bps;
            var fat_sec: [512]u8 align(16) = undefined;
            if (!reader.readSector(fat_sector, &fat_sec)) return null;
            const next_c: *const u32 = @ptrCast(@alignCast(&fat_sec[fat_offset]));
            cur_cluster = next_c.*;
        }
    }

    return null;
}

/// Finds a file by path on an exFAT volume.
/// Supports both full path (e.g. "EFI/KAOS/instella.gguf" or "\EFI\KYAOTIK\instella.gguf")
/// and bare filename ("instella.gguf"), falling back to root directory and \EFI\KYAOTIK\.
pub fn findFile(reader: BlockReader, vbr: *const Vbr, path: []const u8) ?FileInfo {
    // Clean path of leading slashes
    var p = path;
    while (p.len > 0 and (p[0] == '/' or p[0] == '\\')) {
        p = p[1..];
    }
    if (p.len == 0) return null;

    // 1. Direct path traversal if delimiters exist
    if (std.mem.indexOfAny(u8, p, "/\\") != null) {
        var cur_cluster = vbr.root_dir_first_cluster;
        var cur_contiguous = false; // Root directory is often FAT-chained by default

        var it = std.mem.tokenizeAny(u8, p, "/\\");
        var next_token = it.next();

        while (next_token) |token| {
            const is_last = (it.peek() == null);
            const info = findInDirectory(reader, vbr, cur_cluster, cur_contiguous, token) orelse return null;

            if (is_last) {
                if (!info.is_directory) return info;
                return null;
            } else {
                if (!info.is_directory) return null;
                cur_cluster = info.first_cluster;
                cur_contiguous = info.is_contiguous;
            }
            next_token = it.next();
        }
    }

    // 2. Bare filename check: first try root directory
    if (findInDirectory(reader, vbr, vbr.root_dir_first_cluster, false, p)) |info| {
        if (!info.is_directory) return info;
    }

    // 3. Fallback: check \EFI\KYAOTIK\<name>
    if (findInDirectory(reader, vbr, vbr.root_dir_first_cluster, false, "EFI")) |efi_dir| {
        if (efi_dir.is_directory) {
            if (findInDirectory(reader, vbr, efi_dir.first_cluster, efi_dir.is_contiguous, "KYAOTIK")) |kaos_dir| {
                if (kaos_dir.is_directory) {
                    if (findInDirectory(reader, vbr, kaos_dir.first_cluster, kaos_dir.is_contiguous, p)) |info| {
                        if (!info.is_directory) return info;
                    }
                }
            }
        }
    }

    return null;
}

/// Reads the contents of `info` into `dest`.
/// Optimized for contiguous files (`NoFatChain`) using massive bulk DMA reads.
/// Falls back to cluster-by-cluster FAT traversal for fragmented files.
pub fn readFile(reader: BlockReader, vbr: *const Vbr, info: FileInfo, dest: []u8, progress_cb: ?*const fn (done: usize, total: usize) void) bool {
    const bytes_to_read = @min(dest.len, @as(usize, @intCast(info.file_size)));
    if (bytes_to_read == 0) return true;

    const bps = vbr.bytesPerSector();
    const bpc = vbr.bytesPerCluster();

    // Fast Path: Contiguous File (NoFatChain) - Direct bulk DMA
    if (info.is_contiguous) {
        const start_lba = vbr.clusterToLba(info.first_cluster);
        const max_chunk: usize = 2 * 1024 * 1024; // 2 MB chunks for optimal DMA throughput
        var done: usize = 0;
        var cur_lba = start_lba;

        while (done < bytes_to_read) {
            const chunk_len = @min(bytes_to_read - done, max_chunk);
            // Ensure chunk_len aligns to sector size unless it's the final tail
            const sector_aligned_len = ((chunk_len + bps - 1) / bps) * bps;

            if (done + sector_aligned_len <= dest.len) {
                if (!reader.readBulk(cur_lba, dest[done .. done + sector_aligned_len])) return false;
            } else {
                // Final tail boundary handling
                var tail_buf: [4096]u8 align(4096) = undefined;
                var tail_done: usize = 0;
                while (tail_done < chunk_len) {
                    const sec_chunk = @min(chunk_len - tail_done, bps);
                    if (!reader.readSector(cur_lba + tail_done / bps, &tail_buf)) return false;
                    @memcpy(dest[done + tail_done .. done + tail_done + sec_chunk], tail_buf[0..sec_chunk]);
                    tail_done += sec_chunk;
                }
            }

            done += chunk_len;
            cur_lba += (chunk_len + bps - 1) / bps;
            if (progress_cb) |cb| cb(done, bytes_to_read);
        }

        return true;
    }

    // Standard Path: Fragmented File - Traverse FAT table
    var cur_cluster = info.first_cluster;
    var done: usize = 0;

    while (done < bytes_to_read and cur_cluster >= 2 and cur_cluster < 0xFFFFFFF8) {
        const cluster_lba = vbr.clusterToLba(cur_cluster);
        const cluster_bytes = @min(bytes_to_read - done, @as(usize, @intCast(bpc)));

        var c_done: usize = 0;
        while (c_done < cluster_bytes) {
            const sec_chunk = @min(cluster_bytes - c_done, bps);
            var sec_buf: [4096]u8 align(4096) = undefined;
            const lba = cluster_lba + c_done / bps;

            if (!reader.readSector(lba, &sec_buf)) return false;
            @memcpy(dest[done + c_done .. done + c_done + sec_chunk], sec_buf[0..sec_chunk]);
            c_done += sec_chunk;
        }

        done += cluster_bytes;
        if (progress_cb) |cb| cb(done, bytes_to_read);

        // FAT table lookup for next cluster
        const fat_sector = vbr.fat_offset + (cur_cluster * 4) / bps;
        const fat_offset = (cur_cluster * 4) % bps;
        var fat_sec: [512]u8 align(16) = undefined;
        if (!reader.readSector(fat_sector, &fat_sec)) return false;
        const next_c: *const u32 = @ptrCast(@alignCast(&fat_sec[fat_offset]));
        cur_cluster = next_c.*;
    }

    return done == bytes_to_read;
}

// ============================================================================
// UEFI BlockIo Protocol Adapter
// ============================================================================

pub const BlockIoContext = struct {
    bio: *uefi.protocol.BlockIo,
    media_id: u32,
    block_size: u32,
};

fn blockIoReadSector(ctx: *anyopaque, lba: u64, buf: []u8) bool {
    const c: *BlockIoContext = @ptrCast(@alignCast(ctx));
    var aligned: [4096]u8 align(4096) = undefined;
    const bs = c.block_size;
    c.bio.readBlocks(c.media_id, lba, aligned[0..bs]) catch return false;
    const to_copy = @min(buf.len, bs);
    @memcpy(buf[0..to_copy], aligned[0..to_copy]);
    return true;
}

fn blockIoReadBulk(ctx: *anyopaque, lba: u64, buf: []u8) bool {
    const c: *BlockIoContext = @ptrCast(@alignCast(ctx));
    const bs = c.block_size;
    if (buf.len % bs != 0) return false;

    // Split large DMA transfers into 2 MB chunks
    const max_chunk: usize = 2 * 1024 * 1024;
    var offset: usize = 0;
    var cur_lba = lba;

    while (offset < buf.len) {
        const chunk_len = @min(buf.len - offset, max_chunk);
        c.bio.readBlocks(c.media_id, cur_lba, buf[offset .. offset + chunk_len]) catch return false;
        offset += chunk_len;
        cur_lba += chunk_len / bs;
    }
    return true;
}

pub fn makeBlockIoReader(c: *BlockIoContext) BlockReader {
    return BlockReader{
        .ctx = c,
        .read_sectors = blockIoReadSector,
        .read_bulk = blockIoReadBulk,
    };
}

/// Probes a UEFI BlockIo handle for an exFAT partition, searches for `path`,
/// allocates DRAM via `alloc_fn`, and streams file contents with optional progress reporting.
pub fn probeAndReadFile(
    bio: *uefi.protocol.BlockIo,
    path: []const u8,
    alloc_fn: *const fn (size: usize) ?[]u8,
    progress_cb: ?*const fn (done: usize, total: usize) void,
) ?[]u8 {
    var ctx = BlockIoContext{
        .bio = bio,
        .media_id = bio.media.media_id,
        .block_size = bio.media.block_size,
    };
    const reader = makeBlockIoReader(&ctx);
    const vbr = readVbr(reader) orelse return null;
    const info = findFile(reader, &vbr, path) orelse return null;

    const size: usize = @intCast(info.file_size);
    if (size == 0) return null;

    const blob = alloc_fn(size) orelse return null;
    if (!readFile(reader, &vbr, info, blob, progress_cb)) return null;
    return blob;
}
