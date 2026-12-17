//! Streaming FAT32 writer for the appliance ESP (LBA 36864..131071, storage.ESP_*).
//! Every sector is a pure function of its index and the layout, so the 46 MiB volume is never
//! held in RAM. Holds \EFI\BOOT\BOOTX64.EFI (firmware fallback) and \EFI\KYAOTIK\BOOTX64.EFI
//! (the path the Boot#### entry names).
//!
//! Clusters (1 sector each): 2 = root, 3 = \EFI, 4 = \EFI\BOOT, 5 = \EFI\KYAOTIK.
//! Two file halves, A (clusters 6..46335) and B (46336..), each aligned to a FAT sector, so
//! a half's data and FAT entries never share a sector with the other half. In the final layout
//! KYAOTIK lives in half `x` and BOOT in the other half; a re-install alternates x.
//!
//! Re-install never writes a sector that a directory entry currently points through. write():
//!   0. BOOT dir -> the current KYAOTIK file (one sector), flush. Now nothing references half x.
//!   1. New image into half x (data, both FATs), flush.
//!   2. BOOT dir -> half x (new), flush.
//!   3. KYAOTIK dir -> half x (new) (one sector: the atomic switch), flush; then \EFI, root,
//!      reserved, flush. Both paths now reference half x; the other half is free.
//!   4. New image into the other half, flush. (No live KYAOTIK file, e.g. the legacy
//!      single-file layout: phase 4 runs before phase 3, so FAT[5] is EOC first.)
//!   5. BOOT dir -> the other half, flush.
//! At every cut both paths reference a complete file, old or new (single-sector writes are
//! atomic; flush orders the phases). The power-cut test in tests.zig checks every cut.
const std = @import("std");
const storage = @import("storage.zig");

pub const SECTOR = 512;
pub const RESERVED = 32;
pub const NUM_FATS = 2;
const ENTRIES_PER_SECTOR = SECTOR / 4;
const EOC: u32 = 0x0FFFFFFF;
const ATTR_DIR: u8 = 0x10;
const ATTR_ARCHIVE: u8 = 0x20;
const VOLUME_ID: u32 = 0x4B414F53;
const FAT_DATE: u16 = 0x5B85; // 2025-12-05

pub const Layout = struct { fat_sectors: u32, data_clusters: u32 };

/// One sector per cluster over exactly ESP_SECTORS: 92726 clusters, above FAT32's 65525 minimum.
pub fn layout() Layout {
    const avail = storage.ESP_SECTORS - RESERVED;
    const fat_sectors = (avail + 2 + 129) / 130; // smallest fs with fs*128 >= (avail - 2fs) + 2
    return .{ .fat_sectors = @intCast(fat_sectors), .data_clusters = @intCast(avail - NUM_FATS * fat_sectors) };
}

pub const Half = enum(u1) {
    a,
    b,
    pub fn other(h: Half) Half {
        return if (h == .a) .b else .a;
    }
};

pub const A_CLUSTER: u32 = 6;
/// Half B starts on a FAT sector boundary (362 * 128).
pub const B_CLUSTER: u32 = layout().data_clusters / 2 / ENTRIES_PER_SECTOR * ENTRIES_PER_SECTOR;
const B_FAT_SECTOR: u64 = B_CLUSTER / ENTRIES_PER_SECTOR;
/// Clusters per half (the smaller half, A): 46330 (~22.6 MiB).
pub const MAX_FILE_CLUSTERS: u32 = B_CLUSTER - A_CLUSTER;

comptime {
    if (layout().data_clusters + 2 - B_CLUSTER < MAX_FILE_CLUSTERS) @compileError("half B smaller than half A");
}

pub fn halfStart(h: Half) u32 {
    return if (h == .a) A_CLUSTER else B_CLUSTER;
}

pub fn dataStart() u64 {
    return RESERVED + NUM_FATS * @as(u64, layout().fat_sectors);
}

pub fn fileClusters(efi_len: usize) u32 {
    return @intCast((efi_len + SECTOR - 1) / SECTOR);
}

/// ESP-relative sector of cluster `c`.
pub fn clusterSector(c: u64) u64 {
    return dataStart() + c - 2;
}

pub fn check(efi_len: usize) error{ EfiEmpty, EfiTooLarge }!void {
    if (efi_len == 0) return error.EfiEmpty;
    if (efi_len > @as(usize, MAX_FILE_CLUSTERS) * SECTOR) return error.EfiTooLarge;
}

fn put16(b: []u8, off: usize, v: u16) void {
    std.mem.writeInt(u16, b[off..][0..2], v, .little);
}
fn put32(b: []u8, off: usize, v: u32) void {
    std.mem.writeInt(u32, b[off..][0..4], v, .little);
}

fn dirEntry(out: []u8, name: *const [11]u8, attr: u8, cluster: u32, size: u32) void {
    out[0..11].* = name.*;
    out[11] = attr;
    put16(out, 16, FAT_DATE); // creation date
    put16(out, 18, FAT_DATE); // last access date
    put16(out, 20, @intCast(cluster >> 16));
    put16(out, 24, FAT_DATE); // write date
    put16(out, 26, @intCast(cluster & 0xFFFF));
    put32(out, 28, size);
}

/// Directory sector of cluster 4 (\EFI\BOOT) or 5 (\EFI\KYAOTIK) whose BOOTX64.EFI is the file
/// at `first` with `len` bytes.
pub fn dirSector(self_cluster: u32, first: u32, len: u32, out: *[SECTOR]u8) void {
    @memset(out, 0);
    dirEntry(out[0..], ".          ", ATTR_DIR, self_cluster, 0);
    dirEntry(out[32..], "..         ", ATTR_DIR, 3, 0);
    dirEntry(out[64..], "BOOTX64 EFI", ATTR_ARCHIVE, first, len);
}

fn fatEntry(c: u64, n: u32) u32 {
    if (c == 0) return 0x0FFFFFF8;
    if (c < A_CLUSTER) return EOC; // reserved entry 1 + the four directory clusters
    inline for (.{ A_CLUSTER, B_CLUSTER }) |first| {
        if (c >= first and c < first + n) return if (c == first + n - 1) EOC else @intCast(c + 1);
    }
    return 0;
}

/// Fills `out` with ESP-relative sector `idx` of the final layout: the image `efi` in both
/// halves, KYAOTIK in half `x`, BOOT in the other (call check(efi.len) first).
pub fn sector(idx: u64, efi: []const u8, x: Half, out: *[SECTOR]u8) void {
    @memset(out, 0);
    const L = layout();
    const n = fileClusters(efi.len);
    if (idx == 0 or idx == 6) {
        out[0..3].* = .{ 0xEB, 0x58, 0x90 };
        out[3..11].* = "KAOS.FAT".*;
        put16(out, 11, SECTOR);
        out[13] = 1; // sectors per cluster
        put16(out, 14, RESERVED);
        out[16] = NUM_FATS;
        out[21] = 0xF8; // fixed media
        put16(out, 24, 63); // sectors per track (CHS geometry, informational)
        put16(out, 26, 255); // heads
        put32(out, 28, @intCast(storage.ESP_LBA)); // hidden sectors = partition start
        put32(out, 32, @intCast(storage.ESP_SECTORS));
        put32(out, 36, L.fat_sectors);
        put32(out, 44, 2); // root cluster
        put16(out, 48, 1); // FSInfo sector
        put16(out, 50, 6); // backup boot sector
        out[64] = 0x80;
        out[66] = 0x29;
        put32(out, 67, VOLUME_ID);
        out[71..82].* = "KAOS ESP   ".*;
        out[82..90].* = "FAT32   ".*;
        out[510] = 0x55;
        out[511] = 0xAA;
    } else if (idx == 1 or idx == 7) {
        put32(out, 0, 0x41615252);
        put32(out, 484, 0x61417272);
        put32(out, 488, L.data_clusters - 4 - 2 * n); // free count
        put32(out, 492, 0xFFFFFFFF); // next free: unknown (valid; the halves leave gaps)
        out[510] = 0x55;
        out[511] = 0xAA;
    } else if (idx < RESERVED) {
        return;
    } else if (idx < dataStart()) {
        const s = (idx - RESERVED) % L.fat_sectors;
        for (0..ENTRIES_PER_SECTOR) |k| {
            const c = s * ENTRIES_PER_SECTOR + k;
            if (c >= L.data_clusters + 2) break;
            put32(out, k * 4, fatEntry(c, n));
        }
    } else {
        const c = idx - dataStart() + 2;
        switch (c) {
            2 => dirEntry(out[0..], "EFI        ", ATTR_DIR, 3, 0),
            3 => {
                dirEntry(out[0..], ".          ", ATTR_DIR, 3, 0);
                dirEntry(out[32..], "..         ", ATTR_DIR, 0, 0); // parent is root
                dirEntry(out[64..], "BOOT       ", ATTR_DIR, 4, 0);
                dirEntry(out[96..], "KYAOTIK    ", ATTR_DIR, 5, 0);
            },
            4 => dirSector(4, halfStart(x.other()), @intCast(efi.len), out),
            5 => dirSector(5, halfStart(x), @intCast(efi.len), out),
            else => {
                inline for (.{ A_CLUSTER, B_CLUSTER }) |first| {
                    if (c >= first and c < first + n) {
                        const off = (c - first) * SECTOR;
                        const len = @min(SECTOR, efi.len - off);
                        @memcpy(out[0..len], efi[off..][0..len]);
                    }
                }
            },
        }
    }
}

pub const Range = struct { start: u64, end: u64 };

/// Data and both FAT copies' sectors of half `h` for an image of `efi_len` bytes.
pub fn halfRanges(h: Half, efi_len: usize) [3]Range {
    const fs: u64 = layout().fat_sectors;
    const d = clusterSector(halfStart(h));
    const f0: u64 = if (h == .a) 0 else B_FAT_SECTOR;
    const f1: u64 = if (h == .a) B_FAT_SECTOR else fs;
    return .{
        .{ .start = d, .end = d + fileClusters(efi_len) },
        .{ .start = RESERVED + f0, .end = RESERVED + f1 },
        .{ .start = RESERVED + fs + f0, .end = RESERVED + fs + f1 },
    };
}

/// Every sector the final layout defines (what install() reads back).
pub fn finalRanges(efi_len: usize) [8]Range {
    const a = halfRanges(.a, efi_len);
    const b = halfRanges(.b, efi_len);
    return .{ .{ .start = 0, .end = RESERVED }, a[0], a[1], a[2], b[0], b[1], b[2], .{ .start = clusterSector(2), .end = clusterSector(6) } };
}

pub const FileRef = struct { first: u32, len: u32 };

/// Where a re-install goes, from the ESP currently on disk (see plan()).
pub const Plan = struct {
    /// Half that receives KYAOTIK (written while nothing references it).
    x: Half = .b,
    /// The current \EFI\KYAOTIK\BOOTX64.EFI: BOOT is pointed at it first (phase 0).
    cur_k: ?FileRef = null,
};

fn parseBootx64(dir: *const [SECTOR]u8, self_cluster: u32) ?FileRef {
    var ref: [SECTOR]u8 = undefined;
    const first = (@as(u32, std.mem.readInt(u16, dir[64 + 20 ..][0..2], .little)) << 16) | std.mem.readInt(u16, dir[64 + 26 ..][0..2], .little);
    const len = std.mem.readInt(u32, dir[64 + 28 ..][0..4], .little);
    dirSector(self_cluster, first, len, &ref);
    // Only our own directory layout counts ("." , "..", BOOTX64.EFI, nothing else).
    if (!std.mem.eql(u8, dir[0..11], ref[0..11]) or !std.mem.eql(u8, dir[32..43], ref[32..43]) or !std.mem.eql(u8, dir[64..76], ref[64..76])) return null;
    if (dir[96] != 0 or len == 0 or first < 2) return null;
    return .{ .first = first, .len = len };
}

fn overlapsHalf(r: FileRef, h: Half) bool {
    const lo = halfStart(h);
    const hi: u64 = if (h == .a) B_CLUSTER else layout().data_clusters + 2;
    const end = @as(u64, r.first) + fileClusters(r.len);
    return r.first < hi and end > lo;
}

/// Reads the current ESP through `reader.get(esp_rel_sector, *[512]u8) bool` and picks the half
/// for KYAOTIK so that no live file is overwritten. Unrecognized ESP (blank, foreign, or an old
/// single-file layout): BOOT is taken as found in \EFI\BOOT. Error when no half is free.
pub fn plan(reader: anytype) error{ EspReadFailed, EspNoFreeHalf }!Plan {
    var s: [SECTOR]u8 = undefined;
    var ours: [SECTOR]u8 = undefined;
    if (!reader.get(0, &s)) return error.EspReadFailed;
    sector(0, "M", .b, &ours);
    // A different BPB means our cluster numbers mean nothing there: nothing is ours to keep.
    // (CHS fields 24..27 skipped: the first kaos_image ESP left them zero.)
    if (!std.mem.eql(u8, s[11..24], ours[11..24]) or !std.mem.eql(u8, s[28..48], ours[28..48])) return .{};
    if (!reader.get(clusterSector(3), &s)) return error.EspReadFailed;
    const has_k = std.mem.eql(u8, s[96..107], "KYAOTIK    ") and std.mem.readInt(u16, s[96 + 26 ..][0..2], .little) == 5;
    var k: ?FileRef = null;
    if (has_k) {
        if (!reader.get(clusterSector(5), &s)) return error.EspReadFailed;
        k = parseBootx64(&s, 5);
    }
    // After phase 0 only the KYAOTIK file is live; without one, the current BOOT file is.
    const live: ?FileRef = k orelse blk: {
        if (!reader.get(clusterSector(4), &s)) return error.EspReadFailed;
        break :blk parseBootx64(&s, 4);
    };
    const r = live orelse return .{};
    if (!overlapsHalf(r, .b)) return .{ .x = .b, .cur_k = k };
    if (!overlapsHalf(r, .a)) return .{ .x = .a, .cur_k = k };
    return error.EspNoFreeHalf;
}

/// Runs the six phases in the file comment through `sink.put(esp_rel_sector, bytes) !void`
/// (at most `buf.len / 512` sectors per call) and `sink.flush() !void`. Returns sectors written.
pub fn write(efi: []const u8, p: Plan, buf: []u8, sink: anytype) !u64 {
    try check(efi.len);
    if (buf.len < SECTOR) return error.BufferTooSmall;
    const len: u32 = @intCast(efi.len);
    var total: u64 = 0;
    const one: *[SECTOR]u8 = buf[0..SECTOR];

    if (p.cur_k) |k| {
        dirSector(4, k.first, k.len, one);
        try sink.put(clusterSector(4), one);
        try sink.flush();
        total += 1;
    }
    for (halfRanges(p.x, efi.len)) |r| total += try putRange(r, efi, p.x, buf, sink);
    try sink.flush();
    dirSector(4, halfStart(p.x), len, one);
    try sink.put(clusterSector(4), one);
    try sink.flush();
    total += 1;
    // Without a live KYAOTIK file nothing references the other half now (a legacy BOOT file at
    // cluster 5 was just released): write it first, so FAT[5] is EOC before cluster 5 becomes
    // a directory.
    if (p.cur_k == null) {
        for (halfRanges(p.x.other(), efi.len)) |r| total += try putRange(r, efi, p.x, buf, sink);
        try sink.flush();
    }
    // The KYAOTIK directory is durable before \EFI names it.
    total += try putRange(.{ .start = clusterSector(5), .end = clusterSector(6) }, efi, p.x, buf, sink);
    try sink.flush();
    total += try putRange(.{ .start = clusterSector(2), .end = clusterSector(4) }, efi, p.x, buf, sink);
    total += try putRange(.{ .start = 0, .end = RESERVED }, efi, p.x, buf, sink);
    try sink.flush();
    if (p.cur_k != null) {
        for (halfRanges(p.x.other(), efi.len)) |r| total += try putRange(r, efi, p.x, buf, sink);
        try sink.flush();
    }
    total += try putRange(.{ .start = clusterSector(4), .end = clusterSector(5) }, efi, p.x, buf, sink);
    try sink.flush();
    return total;
}

fn putRange(r: Range, efi: []const u8, x: Half, buf: []u8, sink: anytype) !u64 {
    const per = buf.len / SECTOR;
    var idx = r.start;
    while (idx < r.end) {
        const k: usize = @intCast(@min(per, r.end - idx));
        for (0..k) |j| sector(idx + j, efi, x, buf[j * SECTOR ..][0..SECTOR]);
        try sink.put(idx, buf[0 .. k * SECTOR]);
        idx += k;
    }
    return r.end - r.start;
}

test "fat32_esp: geometry is valid FAT32 inside the gap; halves are FAT-sector disjoint" {
    const L = layout();
    try std.testing.expect(L.data_clusters >= 65525);
    try std.testing.expect(@as(u64, L.fat_sectors) * 128 >= L.data_clusters + 2);
    try std.testing.expectEqual(storage.ESP_SECTORS, RESERVED + NUM_FATS * L.fat_sectors + L.data_clusters);
    try std.testing.expectEqual(@as(u64, 0), B_CLUSTER % ENTRIES_PER_SECTOR);
    try std.testing.expectError(error.EfiEmpty, check(0));
    try std.testing.expectError(error.EfiTooLarge, check(@as(usize, MAX_FILE_CLUSTERS) * SECTOR + 1));
    // The largest legal file in half A ends before half B's first FAT sector.
    try std.testing.expect(A_CLUSTER + MAX_FILE_CLUSTERS <= B_FAT_SECTOR * ENTRIES_PER_SECTOR);
    const r = finalRanges(@as(usize, MAX_FILE_CLUSTERS) * SECTOR);
    for (r, 0..) |a, i| {
        try std.testing.expect(a.start < a.end and a.end <= storage.ESP_SECTORS);
        for (r[i + 1 ..]) |b| try std.testing.expect(a.end <= b.start or b.end <= a.start);
    }
}
