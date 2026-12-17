//! Turing GSP bring-up, day 4: fetch the GSP-RM firmware set over LAN and index it.
//! Files are linux-firmware nvidia/tu102/gsp/*-535.113.01.bin, served from the Cockpit PC (10.10.1.90:8000).

const std = @import("std");
const builtin = @import("builtin");
const http_client = @import("http_client.zig");

/// Lab firmware server (-Dhomelab). Public builds have none, so the experimental GSP fetch reports failure.
pub const BASE_URL = if (@import("build_options").homelab) "http://10.10.1.90:8000/tu102/gsp/" else "";
pub const VERSION = "535.113.01";

pub const Blob = struct { buf: []u8 = &.{}, data: []const u8 = &.{} };
pub var gsp_elf: Blob = .{};
pub var booter_load: Blob = .{};
pub var bootloader: Blob = .{};

fn allocPages(bytes: usize) ?[]u8 {
    if (builtin.os.tag != .uefi) return std.heap.page_allocator.alloc(u8, bytes) catch null;
    const bs = std.os.uefi.system_table.boot_services orelse return null;
    const pages = bs.allocatePages(.any, .loader_data, (bytes + 4095) / 4096) catch return null;
    const p: [*]u8 = @ptrCast(pages.ptr);
    return p[0..bytes];
}

fn fetch(blob: *Blob, name: []const u8, cap: usize) bool {
    if (blob.data.len != 0) return true;
    if (blob.buf.len == 0) blob.buf = allocPages(cap) orelse return false;
    var url_buf: [160]u8 = undefined;
    if (BASE_URL.len == 0) return false;
    const url = std.fmt.bufPrint(&url_buf, "{s}{s}-{s}.bin", .{ BASE_URL, name, VERSION }) catch return false;
    const r = http_client.fetchToBuffer(url, blob.buf);
    if (!r.ok or r.status_code != 200) return false;
    blob.data = r.body;
    return true;
}

pub const Section = struct { name: []const u8, data: []const u8 };

/// Finds an ELF64 section by name (GSP-RM: ".fwimage", ".fwsignature_tu10x", ".fwversion").
pub fn elfSection(elf: []const u8, want: []const u8) ?[]const u8 {
    if (elf.len < 64 or !std.mem.eql(u8, elf[0..4], "\x7fELF") or elf[4] != 2) return null;
    const shoff = std.mem.readInt(u64, elf[0x28..][0..8], .little);
    const shentsize = std.mem.readInt(u16, elf[0x3a..][0..2], .little);
    const shnum = std.mem.readInt(u16, elf[0x3c..][0..2], .little);
    const shstrndx = std.mem.readInt(u16, elf[0x3e..][0..2], .little);
    if (shoff + @as(u64, shnum) * shentsize > elf.len or shstrndx >= shnum) return null;
    const strsh = elf[shoff + @as(u64, shstrndx) * shentsize ..];
    const stroff = std.mem.readInt(u64, strsh[0x18..][0..8], .little);
    var i: u16 = 0;
    while (i < shnum) : (i += 1) {
        const sh = elf[shoff + @as(u64, i) * shentsize ..];
        const name_off = std.mem.readInt(u32, sh[0..4], .little);
        const off = std.mem.readInt(u64, sh[0x18..][0..8], .little);
        const size = std.mem.readInt(u64, sh[0x20..][0..8], .little);
        if (stroff + name_off >= elf.len or off + size > elf.len) continue;
        const name = std.mem.sliceTo(elf[stroff + name_off ..], 0);
        if (std.mem.eql(u8, name, want)) return elf[off..][0..size];
    }
    return null;
}

/// POST /api/nv/gspfw: fetch the three blobs (once) and report sizes plus the GSP-RM ELF sections we need.
pub fn fetchReport(w: anytype) !void {
    const ok_bl = fetch(&bootloader, "bootloader", 64 * 1024);
    const ok_booter = fetch(&booter_load, "booter_load", 256 * 1024);
    const ok_gsp = fetch(&gsp_elf, "gsp", 32 * 1024 * 1024);
    try w.print("{{\"bootloader\":{d},\"booter_load\":{d},\"gsp\":{d}", .{ bootloader.data.len, booter_load.data.len, gsp_elf.data.len });
    if (!(ok_bl and ok_booter and ok_gsp)) return w.writeAll(",\"status\":\"error\",\"message\":\"fetch failed\"}");
    var sum: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(gsp_elf.data, &sum, .{});
    try w.print(",\"gsp_sha256_8\":\"{x}\"", .{sum[0..8]});
    for ([_][]const u8{ ".fwimage", ".fwsignature_tu10x", ".fwversion" }) |s| {
        const sec = elfSection(gsp_elf.data, s);
        try w.print(",\"{s}\":{d}", .{ s, if (sec) |d| d.len else 0 });
    }
    const ver = elfSection(gsp_elf.data, ".fwversion") orelse "";
    try w.print(",\"fwversion\":\"{s}\",\"status\":\"ok\"}}", .{std.mem.sliceTo(ver, 0)});
}
