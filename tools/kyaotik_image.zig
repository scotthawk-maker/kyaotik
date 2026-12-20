//! Appliance media builder: one raw disk image that boots KaOS with Reese already in slot 1.
//!   zig build image -- --ksf reese.ksf [--efi zig-out/bin/BOOTX64.efi] [--out kyaotik.img]
//!
//! Layout (512-byte sectors, every offset taken from storage.zig):
//!   LBA 0             appliance MBR (storage.writeApplianceMbr)
//!   LBA 1..36863      KaOS metadata: superblock, WAL, journal (written by formatBfsDisk)
//!   LBA 36864..131071 FAT32 ESP (kernel fat32_esp.zig, shared with the in-kernel installer):
//!                     EFI/BOOT/BOOTX64.EFI + EFI/KYAOTIK/BOOTX64.EFI, backup boot sector, FSInfo counts
//!   LBA 2228224       model slot 1 header, then the .ksf payload (auto-loaded by tier2 at boot)
const std = @import("std");
const kaos = @import("kaos");
const storage = kaos.kernel.storage;
const ksf = kaos.kernel.ksf;
const esp_fs = kaos.kernel.fat32_esp;

const SECTOR = 512;
const RESERVED = esp_fs.RESERVED;
const NUM_FATS = esp_fs.NUM_FATS;
const EOC: u32 = 0x0FFFFFFF;
const MEMBRANE_BYTES: u32 = @sizeOf(kaos.kernel.reese_lfm.PlasticMembrane);

/// Forwards ESP-relative sectors from fat32_esp.write to the image sink.
fn EspSink(comptime Sink: type) type {
    return struct {
        sink: Sink,
        pub fn put(self: @This(), rel: u64, bytes: []const u8) !void {
            try self.sink.put((storage.ESP_LBA + rel) * SECTOR, bytes);
        }
        pub fn flush(_: @This()) !void {}
    };
}

/// Writes the whole image through `sink.put(byte_offset, bytes)`. Returns the image size in sectors.
/// `model` must already have passed ksf.verify.
pub fn writeImage(gpa: std.mem.Allocator, efi: []const u8, model: ?[]const u8, sink: anytype) !u64 {
    const slot_lba = storage.MODEL_SLOT_TACTICAL_LBA;
    const end: u64 = if (model) |m| blk: {
        const sectors = (m.len + SECTOR - 1) / SECTOR;
        if (sectors + 1 > storage.MODEL_SLOT_SECTORS_1GB) return error.ModelTooLargeForSlot1;
        break :blk slot_lba + 1 + sectors;
    } else storage.MODEL_SLOT_REFLEX_LBA + 2048;
    const total = (end + 2047) / 2048 * 2048; // 1 MiB multiple

    var mbr: [SECTOR]u8 = undefined;
    storage.writeApplianceMbr(&mbr, total);
    // Non-zero disk signature (UEFI MEDIA_HARDDRIVE_DP needs one), stable for a given EFI image.
    storage.setMbrDiskSignature(&mbr, @as(u32, @truncate(std.hash.Wyhash.hash(0, efi))) | 1);
    try sink.put(0, &mbr);

    var esp_buf: [64 * SECTOR]u8 = undefined;
    _ = try esp_fs.write(efi, .{}, &esp_buf, EspSink(@TypeOf(sink)){ .sink = sink });

    // Superblock + journal from the kernel's own formatter, captured on a mock device.
    const mem = try gpa.create(storage.MockMemory);
    defer gpa.destroy(mem);
    mem.* = storage.MockMemory.init();
    var dev = storage.BlockDevice{ .present = true, .owned = true, .block_size = SECTOR, .total_blocks = total, .mock_memory = mem };
    var bfs = try kaos.bfs.fs.KaosBfs.init(gpa);
    defer bfs.deinit();
    if (!dev.formatBfsDisk(&bfs, 0, [_]u8{0} ** 32, [_]u8{0} ** 32, false)) return error.FormatFailed;
    for (mem.lbas[0..mem.count], 0..) |lba, i| {
        // The formatter always zeroes the backup-GPT tail; a fresh image is zero there already.
        if (lba >= storage.ESP_LBA and std.mem.allEqual(u8, &mem.data[i], 0)) continue;
        if (lba == 0 or lba >= storage.ESP_LBA) return error.FormatWroteOutsideMetadata;
        try sink.put(lba * SECTOR, &mem.data[i]);
    }

    if (model) |m| {
        const h = std.mem.bytesToValue(ksf.Header, m[0..ksf.SECTOR_SIZE]);
        const hdr = storage.makeModelSlotHeader(h.getName(), "tactical", h.getArch(), "ksf", m);
        try sink.put(slot_lba * SECTOR, std.mem.asBytes(&hdr));
        try sink.put((slot_lba + 1) * SECTOR, m);
    }
    return total;
}

const FileSink = struct {
    file: std.Io.File,
    io: std.Io,
    fn put(self: FileSink, off: u64, bytes: []const u8) !void {
        try self.file.writePositionalAll(self.io, bytes, off);
    }
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var efi_path: []const u8 = "zig-out/bin/BOOTX64.efi";
    var out_path: []const u8 = "kyaotik.img";
    var ksf_path: ?[]const u8 = null;
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        if (std.mem.eql(u8, args[i], "--efi")) efi_path = args[i + 1] else if (std.mem.eql(u8, args[i], "--out")) out_path = args[i + 1] else if (std.mem.eql(u8, args[i], "--ksf")) ksf_path = args[i + 1] else break;
    }
    if (i != args.len) {
        std.debug.print("usage: kyaotik-image --ksf reese.ksf [--efi BOOTX64.efi] [--out kyaotik.img]\n", .{});
        std.process.exit(2);
    }
    const gpa = init.gpa;
    const cwd = std.Io.Dir.cwd();
    const efi = try cwd.readFileAlloc(init.io, efi_path, gpa, .limited(64 * 1024 * 1024));
    defer gpa.free(efi);
    // ponytail: the model is read whole into RAM; stream it if images outgrow the forge box.
    const model: ?[]u8 = if (ksf_path) |p| try cwd.readFileAlloc(init.io, p, gpa, .unlimited) else null;
    defer if (model) |m| gpa.free(m);
    if (model) |m| {
        const h = ksf.verify(m, MEMBRANE_BYTES) catch |e| {
            std.debug.print("FAIL {s}: {s}\n", .{ ksf_path.?, @errorName(e) });
            std.process.exit(1);
        };
        if (std.mem.indexOf(u8, h.getArch(), "lfm") == null) {
            std.debug.print("FAIL {s}: arch \"{s}\" is not lfm\n", .{ ksf_path.?, h.getArch() });
            std.process.exit(1);
        }
    } else std.debug.print("note: no --ksf given, slot 1 stays empty (no brain on first boot)\n", .{});

    const file = try cwd.createFile(init.io, out_path, .{});
    defer file.close(init.io);
    const total = try writeImage(gpa, efi, model, FileSink{ .file = file, .io = init.io });
    try file.setLength(init.io, total * SECTOR);
    std.debug.print("OK {s}: {d} MiB, ESP LBA {d}+{d}, slot 1 {s}\n", .{
        out_path, total * SECTOR / (1024 * 1024), storage.ESP_LBA, storage.ESP_SECTORS, if (model != null) "loaded" else "empty",
    });
}

// ============================================================================
// Tests: run by `zig build test`
// ============================================================================

/// In-memory image of the first `cap` bytes (enough for MBR, metadata and ESP).
const MemSink = struct {
    buf: []u8,
    fn put(self: MemSink, off: u64, bytes: []const u8) !void {
        if (off + bytes.len > self.buf.len) return error.OutOfTestImage;
        @memcpy(self.buf[off..][0..bytes.len], bytes);
    }
};

fn fatNext(fat: []const u8, c: u32) u32 {
    return std.mem.readInt(u32, fat[c * 4 ..][0..4], .little) & 0x0FFFFFFF;
}

test "kyaotik-image: ESP layout is valid FAT32 inside the gap" {
    const L = esp_fs.layout();
    try std.testing.expect(L.data_clusters >= 65525);
    try std.testing.expect(@as(u64, L.fat_sectors) * 128 >= L.data_clusters + 2);
    try std.testing.expectEqual(storage.ESP_SECTORS, RESERVED + NUM_FATS * L.fat_sectors + L.data_clusters);
}

test "kyaotik-image: image boots from the ESP and Kyaotik owns the disk" {
    const gpa = std.testing.allocator;
    const buf = try gpa.alloc(u8, (storage.MODEL_SLOT_REFLEX_LBA + 2048) * SECTOR);
    defer gpa.free(buf);
    @memset(buf, 0);
    var efi: [5000]u8 = undefined; // spans 10 clusters
    for (&efi, 0..) |*b, k| b.* = @truncate(k *% 31 +% 7);

    const total = try writeImage(gpa, &efi, null, MemSink{ .buf = buf });
    try std.testing.expectEqual(storage.MODEL_SLOT_REFLEX_LBA + 2048, total);
    try std.testing.expect(storage.isApplianceMbr(buf[0..SECTOR]));

    // Walk the FAT32 ESP exactly as firmware would: BPB -> root -> EFI -> BOOT -> BOOTX64.EFI.
    const esp = buf[storage.ESP_LBA * SECTOR ..][0 .. storage.ESP_SECTORS * SECTOR];
    try std.testing.expectEqualSlices(u8, "FAT32   ", esp[82..90]);
    const fs = std.mem.readInt(u32, esp[36..40], .little);
    const fat = esp[RESERVED * SECTOR ..][0 .. fs * SECTOR];
    const data = esp[(RESERVED + NUM_FATS * fs) * SECTOR ..];
    const root = data[0..SECTOR];
    try std.testing.expectEqualSlices(u8, "EFI        ", root[0..11]);
    const efi_dir = data[(std.mem.readInt(u16, root[26..28], .little) - 2) * SECTOR ..][0..SECTOR];
    try std.testing.expectEqualSlices(u8, "BOOT       ", efi_dir[64..75]);
    const boot_dir = data[(std.mem.readInt(u16, efi_dir[64 + 26 ..][0..2], .little) - 2) * SECTOR ..][0..SECTOR];
    try std.testing.expectEqualSlices(u8, "BOOTX64 EFI", boot_dir[64..75]);
    try std.testing.expectEqual(@as(u32, efi.len), std.mem.readInt(u32, boot_dir[64 + 28 ..][0..4], .little));
    var got: [efi.len]u8 = undefined;
    var c: u32 = std.mem.readInt(u16, boot_dir[64 + 26 ..][0..2], .little);
    var off: usize = 0;
    while (off < efi.len) : (c = fatNext(fat, c)) {
        const n = @min(SECTOR, efi.len - off);
        @memcpy(got[off..][0..n], data[(c - 2) * SECTOR ..][0..n]);
        off += n;
    }
    try std.testing.expectEqual(EOC, c);
    try std.testing.expectEqualSlices(u8, &efi, &got);
    // Both FAT copies identical.
    try std.testing.expectEqualSlices(u8, fat, esp[(RESERVED + fs) * SECTOR ..][0 .. fs * SECTOR]);

    // The kernel's consent gate claims this disk.
    const mem = try gpa.create(storage.MockMemory);
    defer gpa.destroy(mem);
    mem.* = storage.MockMemory.init();
    _ = mem.write(0, buf[0..SECTOR]);
    _ = mem.write(1, buf[SECTOR .. 2 * SECTOR]);
    var dev = storage.BlockDevice{ .present = true, .owned = false, .block_size = SECTOR, .total_blocks = total, .mock_memory = mem };
    try std.testing.expectEqual(storage.PartitionSignature.kaos_bfs, dev.detectPartitionType());
}

/// Keeps only writes at or past model slot 1, so a model test needs no 1 GiB buffer.
const SlotSink = struct {
    buf: []u8,
    fn put(self: SlotSink, off: u64, bytes: []const u8) !void {
        const base = storage.MODEL_SLOT_TACTICAL_LBA * SECTOR;
        if (off < base) return;
        @memcpy(self.buf[off - base ..][0..bytes.len], bytes);
    }
};

test "kyaotik-image: model lands in slot 1 with a header tier2 accepts" {
    const gpa = std.testing.allocator;
    var model: [3 * ksf.SECTOR_SIZE + 100]u8 = undefined; // odd tail exercises the partial last sector
    for (&model, 0..) |*b, k| b.* = @truncate(k *% 13);
    var h = ksf.Header{};
    @memcpy(h.model_name[0..5], "Reese");
    @memcpy(h.architecture[0..4], "lfm2");
    @memcpy(model[0..ksf.SECTOR_SIZE], std.mem.asBytes(&h));
    const buf = try gpa.alloc(u8, SECTOR + model.len);
    defer gpa.free(buf);
    const efi = [_]u8{0xC3} ** 600;
    const total = try writeImage(gpa, &efi, &model, SlotSink{ .buf = buf });
    try std.testing.expectEqual(@as(u64, 0), total % 2048);
    try std.testing.expect(total * SECTOR >= (storage.MODEL_SLOT_TACTICAL_LBA + 1) * SECTOR + model.len);
    const hdr = std.mem.bytesToValue(storage.ModelSlotHeader, buf[0..SECTOR]);
    try std.testing.expect(hdr.isValid());
    try std.testing.expectEqual(@as(u64, model.len), hdr.model_bytes);
    try std.testing.expectEqualStrings("Reese", hdr.getModelName());
    try std.testing.expectEqualSlices(u8, &model, buf[SECTOR..]);
    try std.testing.expectEqualStrings("lfm2", hdr.getArch());
    try std.testing.expectEqual(@as(u32, @truncate(std.hash.Wyhash.hash(0, &model))), hdr.payload_checksum);
}
