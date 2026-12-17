//! In-kernel installer, appliance MBR layout ("Path 1", research 2026-12-05_installer_design.md C1):
//! FAT32 ESP into the existing gap LBA 36864..131071, then the appliance MBR at LBA 0.
//! On a disk KaOS already owns, nothing else is written: superblock, journal and model slots stay.
//! Crash order: ESP, flush, MBR, flush. Power loss before the MBR leaves the old LBA 0 in place.
const std = @import("std");
const builtin = @import("builtin");
const uefi = std.os.uefi;
const storage = @import("storage.zig");
const esp_fs = @import("fat32_esp.zig");
const bfs_mod = @import("../bfs/fs.zig");
const cpuid_mod = @import("cpuid.zig");

const SECTOR = 512;
pub const MAX_EFI_BYTES = 16 * 1024 * 1024;

pub const Options = struct {
    /// Same consent flag as kaos_storage_format: required to take over a host GPT/MBR/exFAT disk.
    confirm_wipe_legacy: bool = false,
    /// Blank or consented host disk only: formatBfsDisk lays down the superblock + journal first
    /// (this is the one path that writes LBA 1..36863). Not used on a disk KaOS already owns.
    bfs: ?*bfs_mod.KaosBfs = null,
    epoch: u64 = 0,
    state_root: [32]u8 = [_]u8{0} ** 32,
    block_hash: [32]u8 = [_]u8{0} ** 32,
    /// Fixed MBR disk signature (tests). Default: keep the current appliance signature, else RDRAND.
    disk_signature: ?u32 = null,
};

pub const Report = struct {
    efi_bytes: usize,
    esp_sectors_written: u64,
    esp_start_lba: u64 = storage.ESP_LBA,
    esp_sectors: u64 = storage.ESP_SECTORS,
    mbr_signature: u32,
    /// True when the disk was blank (or a consented host disk) and got a fresh superblock + journal.
    formatted: bool,
};

pub const Error = error{
    NoDisk,
    BootOrRemovableDisk,
    BootDiskUnknown,
    NotWholeDisk,
    EspLayoutUnknown,
    UnsupportedBlockSize,
    DiskTooLargeForMbr,
    EfiInvalid,
    DiskTooSmall,
    ConsentRequired,
    FormatNeedsBfs,
    FormatFailed,
    WriteFailed,
    FlushFailed,
    ReadBackFailed,
    VerifyFailed,
};

var io_buf: [64 * 1024]u8 align(4096) = undefined;

const EspDisk = struct {
    dev: *storage.BlockDevice,
    pub fn put(self: EspDisk, rel: u64, bytes: []const u8) Error!void {
        // The only LBAs the ESP stream may touch: ESP_LBA .. ESP_LBA + ESP_SECTORS - 1.
        if (rel + bytes.len / SECTOR > storage.ESP_SECTORS) return error.WriteFailed;
        if (!self.dev.writeSectorsBulk(storage.ESP_LBA + rel, bytes)) return error.WriteFailed;
    }
    pub fn get(self: EspDisk, rel: u64, out: *[SECTOR]u8) bool {
        return self.dev.readSectors(storage.ESP_LBA + rel, out);
    }
    pub fn flush(self: EspDisk) Error!void {
        if (!self.dev.flush()) return error.FlushFailed;
    }
};

/// `cur`: the LBA 0 read before install (null after a format). A re-install keeps the signature
/// so an existing Boot#### entry stays valid.
fn newSignature(cur: ?*const [SECTOR]u8, opts: Options) u32 {
    if (opts.disk_signature) |s| if (s != 0) return s;
    if (cur) |mbr| if (storage.isApplianceMbr(mbr)) {
        const s = storage.mbrDiskSignature(mbr);
        if (s != 0) return s;
    };
    const r: u32 = @truncate(cpuid_mod.CpuFeatures.rdrand64() orelse cpuid_mod.CpuFeatures.rdtsc() *% 0x9E3779B97F4A7C15);
    return if (r == 0) 0x4B414F53 else r;
}

pub fn install(dev: *storage.BlockDevice, efi: []const u8, opts: Options) Error!Report {
    if (!dev.present or dev.is_read_only) return error.NoDisk;
    // Never the disk this image booted from (it would overwrite the running install medium),
    // never a removable one.
    if (dev.boot_disk_unknown) return error.BootDiskUnknown;
    if (dev.is_boot_disk or dev.is_removable) return error.BootOrRemovableDisk;
    if (dev.is_logical_partition) return error.NotWholeDisk;
    if (dev.block_size != SECTOR) return error.UnsupportedBlockSize;
    if (dev.total_blocks > storage.MBR_MAX_SECTORS) return error.DiskTooLargeForMbr;
    if (efi.len < 2 or efi.len > MAX_EFI_BYTES or efi[0] != 'M' or efi[1] != 'Z') return error.EfiInvalid;
    esp_fs.check(efi.len) catch return error.EfiInvalid;
    if (dev.total_blocks <= storage.MODEL_SLOT_REFLEX_LBA) return error.DiskTooSmall;

    // 1. Consent gate (formatBfsDisk's own gate for anything that is not already KaOS-BFS).
    var formatted = false;
    switch (dev.detectPartitionType()) {
        .kaos_bfs => dev.owned = true,
        .none, .gpt, .mbr, .exfat, .unknown => |sig| {
            if (sig != .none and !opts.confirm_wipe_legacy) return error.ConsentRequired;
            const bfs = opts.bfs orelse return error.FormatNeedsBfs;
            if (!dev.formatBfsDiskAs(bfs, opts.epoch, opts.state_root, opts.block_hash, opts.confirm_wipe_legacy, sig)) return error.FormatFailed;
            formatted = true;
        },
    }
    // LBA 0 is read once; a read error on a disk that may already boot stops the install.
    var cur: [SECTOR]u8 align(4096) = undefined;
    if (!formatted and !dev.readSectors(0, &cur)) return error.ReadBackFailed;
    const sig = newSignature(if (formatted) null else &cur, opts);

    // 2. ESP first. On a disk that already boots (appliance MBR), plan() reads the live ESP and
    //    picks the half no directory entry references; write() then switches each path with one
    //    directory-sector write per phase (see fat32_esp.zig), so both \EFI\KYAOTIK and
    //    \EFI\BOOT stay complete (old or new) at any power cut.
    var p: esp_fs.Plan = .{};
    if (!formatted and storage.isApplianceMbr(&cur)) {
        p = esp_fs.plan(EspDisk{ .dev = dev }) catch |e| return switch (e) {
            error.EspReadFailed => error.ReadBackFailed,
            error.EspNoFreeHalf => error.EspLayoutUnknown,
        };
    }
    const written = esp_fs.write(efi, p, &io_buf, EspDisk{ .dev = dev }) catch |e| return switch (e) {
        error.FlushFailed => error.FlushFailed,
        else => error.WriteFailed,
    };

    // 3. MBR last: one sector, LBA 0.
    var mbr: [SECTOR]u8 align(4096) = undefined;
    storage.writeApplianceMbr(&mbr, dev.total_blocks);
    storage.setMbrDiskSignature(&mbr, sig);
    if (!dev.writeSectors(0, &mbr)) return error.WriteFailed;
    if (!dev.flush()) return error.FlushFailed;

    // 4. Read back: LBA 0 byte-exact, every ESP sector written (FATs, dirs, both file copies).
    var back: [SECTOR]u8 align(4096) = undefined;
    if (!dev.readSectors(0, &back)) return error.ReadBackFailed;
    if (!std.mem.eql(u8, &back, &mbr) or !storage.isApplianceMbr(&back)) return error.VerifyFailed;
    for (esp_fs.finalRanges(efi.len)) |r| {
        var idx = r.start;
        while (idx < r.end) {
            const k: usize = @intCast(@min(io_buf.len / SECTOR, r.end - idx));
            if (!dev.readSectors(storage.ESP_LBA + idx, io_buf[0 .. k * SECTOR])) return error.ReadBackFailed;
            for (0..k) |j| {
                esp_fs.sector(idx + j, efi, p.x, &back);
                if (!std.mem.eql(u8, &back, io_buf[j * SECTOR ..][0..SECTOR])) return error.VerifyFailed;
            }
            idx += k;
        }
    }
    if (dev.detectPartitionType() != .kaos_bfs) return error.VerifyFailed;

    return .{ .efi_bytes = efi.len, .esp_sectors_written = written, .mbr_signature = sig, .formatted = formatted };
}

/// Concatenates every MEDIA_FILEPATH_DP (0x04/0x04) node of a device path, up to the end node
/// (0x7F), into `out` (UTF-16, no terminator), inserting '\' between segments. Returns the length.
/// Malformed paths (node length < 4) and paths over 4 KiB stop the walk.
pub fn filePathFromDevicePath(dp: [*]const u8, out: []u16) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i + 4 <= 4096 and dp[i] != 0x7F) {
        const len = std.mem.readInt(u16, dp[i + 2 ..][0..2], .little);
        if (len < 4 or i + len > 4096) break;
        if (dp[i] == 0x04 and dp[i + 1] == 0x04) {
            var seg_n = (len - 4) / 2;
            while (seg_n > 0 and std.mem.readInt(u16, dp[i + 4 + 2 * (seg_n - 1) ..][0..2], .little) == 0) seg_n -= 1;
            if (seg_n > 0) {
                const first = std.mem.readInt(u16, dp[i + 4 ..][0..2], .little);
                if (n > 0 and out[n - 1] != '\\' and first != '\\' and n < out.len) {
                    out[n] = '\\';
                    n += 1;
                }
                for (0..seg_n) |k| {
                    if (n >= out.len) break;
                    out[n] = std.mem.readInt(u16, dp[i + 4 + 2 * k ..][0..2], .little);
                    n += 1;
                }
            }
        }
        i += len;
    }
    return n;
}

fn openRegular(root: *uefi.protocol.File, path: [*:0]const u16) ?*uefi.protocol.File {
    const f = root.open(path, .read, .{}) catch return null;
    var info_buf: [512]u8 align(8) = undefined;
    const info = f.getInfo(.file, &info_buf) catch {
        f.close() catch {};
        return null;
    };
    if (info.attribute.directory) {
        f.close() catch {};
        return null;
    }
    return f;
}

/// Raw BOOTX64.EFI from the volume this image booted from (LoadedImage.device_handle ->
/// SimpleFileSystem). The in-memory image is relocated, so it is never copied. Tries
/// LoadedImage.file_path, then \EFI\BOOT\BOOTX64.EFI. Returns pages the caller frees with
/// freeBootEfi. Null on a PXE boot (no file volume): use the staged kexec buffer instead.
pub fn readBootEfi() ?[]u8 {
    if (builtin.os.tag != .uefi) return null;
    const bs = uefi.system_table.boot_services orelse return null;
    const li = bs.handleProtocol(uefi.protocol.LoadedImage, uefi.handle) catch return null;
    const li_ptr = li orelse return null;
    const dev = li_ptr.device_handle orelse return null;
    const sfs = (bs.handleProtocol(uefi.protocol.SimpleFileSystem, dev) catch return null) orelse return null;
    const root = sfs.openVolume() catch return null;
    defer root.close() catch {};

    var own: [256:0]u16 = undefined;
    own[0] = 0;
    // file_path is declared non-null but a chainloader may pass null: read it as an optional.
    const fp: ?[*]const u8 = @as(*const ?[*]const u8, @ptrCast(&li_ptr.file_path)).*;
    if (fp) |p| own[filePathFromDevicePath(p, own[0 .. own.len - 1])] = 0;
    const fallback = std.unicode.utf8ToUtf16LeStringLiteral("\\EFI\\BOOT\\BOOTX64.EFI");
    const file = (if (own[0] != 0) openRegular(root, &own) else null) orelse openRegular(root, fallback) orelse return null;
    defer file.close() catch {};

    var info_buf: [512]u8 align(8) = undefined;
    const info = file.getInfo(.file, &info_buf) catch return null;
    const size: usize = @intCast(info.file_size);
    if (size == 0 or size > MAX_EFI_BYTES) return null;
    const pages = bs.allocatePages(.any, .loader_data, (size + 4095) / 4096) catch return null;
    const p: [*]u8 = @ptrCast(pages.ptr);
    const blob = p[0..size];
    var done: usize = 0;
    while (done < size) {
        const n = file.read(blob[done..]) catch break;
        if (n == 0) break;
        done += n;
    }
    if (done != size) {
        freeBootEfi(blob);
        return null;
    }
    return blob;
}

pub fn freeBootEfi(blob: []u8) void {
    if (builtin.os.tag != .uefi) return;
    const bs = uefi.system_table.boot_services orelse return;
    const p: [*]align(4096) uefi.Page = @ptrCast(@alignCast(blob.ptr));
    bs.freePages(p[0 .. (blob.len + 4095) / 4096]) catch {};
}
