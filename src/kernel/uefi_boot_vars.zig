//! uefi_boot_vars: registers an NVRAM Boot#### entry for the installed disk and prepends it to
//! BootOrder (UEFI 2.10 §3.1.3 EFI_LOAD_OPTION, §10.3.5 media device paths). Best effort only:
//! the installer also writes \EFI\BOOT\BOOTX64.EFI, so every failure here is reported, not fatal.
//! Kyaotik never calls ExitBootServices, so RuntimeServices is safe to call (see boot_stage.zig).
const std = @import("std");
const uefi = std.os.uefi;

pub const global_variable_guid = uefi.Guid{
    .time_low = 0x8BE4DF61,
    .time_mid = 0x93CA,
    .time_high_and_version = 0x11D2,
    .clock_seq_high_and_reserved = 0xAA,
    .clock_seq_low = 0x0D,
    .node = .{ 0x00, 0xE0, 0x98, 0x03, 0x2B, 0x8C },
};

const attrs = uefi.tables.RuntimeServices.VariableAttributes{ .non_volatile = true, .bootservice_access = true, .runtime_access = true };
const boot_order_name = std.unicode.utf8ToUtf16LeStringLiteral("BootOrder");

/// Writes an EFI_LOAD_OPTION (LOAD_OPTION_ACTIVE, HD(MBR) + FilePath + End, no optional data).
/// `description` and `file_path` are ASCII. Returns the byte length, or 0 if `buf` is too small.
pub fn encodeLoadOption(buf: []u8, description: []const u8, part_number: u32, part_start_lba: u64, part_size_lba: u64, mbr_signature: u32, file_path: []const u8) usize {
    const fp_len: usize = 4 + 2 * (file_path.len + 1);
    const list_len: usize = 42 + fp_len + 4;
    const total: usize = 6 + 2 * (description.len + 1) + list_len;
    if (buf.len < total or list_len > 0xFFFF) return 0;
    @memset(buf[0..total], 0);
    std.mem.writeInt(u32, buf[0..4], 1, .little); // LOAD_OPTION_ACTIVE
    std.mem.writeInt(u16, buf[4..6], @intCast(list_len), .little);
    var o: usize = 6;
    for (description) |c| {
        buf[o] = c;
        o += 2;
    }
    o += 2; // NUL
    // HARDDRIVE_MEDIA_DP
    buf[o..][0..4].* = .{ 0x04, 0x01, 42, 0 };
    std.mem.writeInt(u32, buf[o + 4 ..][0..4], part_number, .little);
    std.mem.writeInt(u64, buf[o + 8 ..][0..8], part_start_lba, .little);
    std.mem.writeInt(u64, buf[o + 16 ..][0..8], part_size_lba, .little);
    std.mem.writeInt(u32, buf[o + 24 ..][0..4], mbr_signature, .little); // rest of Signature[16] stays 0
    buf[o + 40] = 0x01; // MBRType: PC-AT MBR
    buf[o + 41] = 0x01; // SignatureType: 32-bit MBR signature
    o += 42;
    // FILEPATH_MEDIA_DP
    buf[o] = 0x04;
    buf[o + 1] = 0x04;
    std.mem.writeInt(u16, buf[o + 2 ..][0..2], @intCast(fp_len), .little);
    o += 4;
    for (file_path) |c| {
        buf[o] = c;
        o += 2;
    }
    o += 2; // NUL
    buf[o..][0..4].* = .{ 0x7F, 0xFF, 4, 0 }; // END_ENTIRE
    return o + 4;
}

pub const Result = struct {
    slot: ?u16 = null,
    already_present: bool = false,
    boot_order_updated: bool = false,
    err: ?[]const u8 = null,
};

fn bootName(slot: u16) [9:0]u16 {
    const hex = "0123456789ABCDEF";
    var n: [9:0]u16 = .{ 'B', 'o', 'o', 't', 0, 0, 0, 0, 0 };
    for (0..4) |i| n[4 + i] = hex[(slot >> @intCast(12 - 4 * i)) & 0xF];
    return n;
}

const SlotState = enum { free, same, same_inactive, other };

/// Identity of a load option: Description, HD() start/size/signature/types, first FilePath node.
/// Ignores OptionalData and extra nodes (firmware may expand paths or append vendor data).
const Key = struct { desc: []const u8, hd: []const u8, path: []const u8 };

fn keyOf(opt: []const u8) ?Key {
    if (opt.len < 6) return null;
    const list_len = std.mem.readInt(u16, opt[4..6], .little);
    var o: usize = 6;
    while (o + 1 < opt.len and (opt[o] | opt[o + 1]) != 0) o += 2;
    if (o + 2 + list_len > opt.len) return null;
    const desc = opt[6..o];
    const list = opt[o + 2 ..][0..list_len];
    var k = Key{ .desc = desc, .hd = &.{}, .path = &.{} };
    var p: usize = 0;
    while (p + 4 <= list.len and list[p] != 0x7F) {
        const n = std.mem.readInt(u16, list[p + 2 ..][0..2], .little);
        if (n < 4 or p + n > list.len) return null;
        if (list[p] == 0x04 and list[p + 1] == 0x01 and n == 42 and k.hd.len == 0) k.hd = list[p + 8 .. p + 42];
        if (list[p] == 0x04 and list[p + 1] == 0x04 and k.path.len == 0) k.path = list[p + 4 .. p + n];
        p += n;
    }
    return k;
}

fn sameKey(a: Key, b: Key) bool {
    return std.mem.eql(u8, a.desc, b.desc) and std.mem.eql(u8, a.hd, b.hd) and std.mem.eql(u8, a.path, b.path);
}

/// `free` only on NotFound, BufferTooSmall is taken, any other error aborts the caller.
fn slotState(rs: anytype, slot: u16, want: Key) error{ReadFailed}!SlotState {
    var name = bootName(slot);
    var buf: [2048]u8 = undefined;
    const r = (rs.getVariable(&name, &global_variable_guid, &buf) catch |e| switch (e) {
        error.BufferTooSmall => return .other,
        else => return error.ReadFailed,
    }) orelse return .free;
    const k = keyOf(r[0]) orelse return .other;
    if (!sameKey(k, want)) return .other;
    return if (r[0][0] & 1 != 0) .same else .same_inactive;
}

/// Creates (or reuses an identical) Boot#### for the ESP and puts it first in BootOrder.
/// `rs` is *RuntimeServices, or any pointer with matching getVariable/setVariable. Never panics.
pub fn registerBootEntry(rs: anytype, description: []const u8, part_number: u32, part_start_lba: u64, part_size_lba: u64, mbr_signature: u32, file_path: []const u8) Result {
    var res = Result{};
    var opt_buf: [1024]u8 = undefined;
    const opt_len = encodeLoadOption(&opt_buf, description, part_number, part_start_lba, part_size_lba, mbr_signature, file_path);
    if (opt_len == 0) return .{ .err = "load option too large" };
    const opt = opt_buf[0..opt_len];

    // ponytail: BootOrder capped at 256 entries; firmware lists are far shorter.
    var order_buf: [512]u8 align(2) = undefined;
    var order_len: usize = 0;
    if (rs.getVariable(boot_order_name, &global_variable_guid, &order_buf)) |r| {
        if (r) |v| order_len = v[0].len & ~@as(usize, 1);
    } else |_| return .{ .err = "BootOrder unreadable" };
    if (order_len + 2 > order_buf.len) return .{ .err = "BootOrder too long" };
    const order = std.mem.bytesAsSlice(u16, order_buf[0..order_len]);

    const want = keyOf(opt).?;
    var inactive = false;
    for (order) |s| {
        const st = slotState(rs, std.mem.littleToNative(u16, s), want) catch return .{ .err = "GetVariable Boot#### failed" };
        if (st == .same or st == .same_inactive) {
            res.slot = std.mem.littleToNative(u16, s);
            res.already_present = true;
            inactive = st == .same_inactive;
            break;
        }
    }
    if (res.slot == null) {
        // ponytail: scan capped at Boot0000..Boot00FF (each read can trap to SMM); widen if a box fills it.
        var slot: u16 = 0;
        while (true) : (slot += 1) {
            if (slot == 0x100) return .{ .err = "no free Boot#### slot in 0000..00FF" };
            switch (slotState(rs, slot, want) catch return .{ .err = "GetVariable Boot#### failed" }) {
                .same, .same_inactive => |st| {
                    res.slot = slot;
                    res.already_present = true;
                    inactive = st == .same_inactive;
                    break;
                },
                .free => break,
                .other => {},
            }
        }
        if (res.slot == null) {
            var name = bootName(slot);
            rs.setVariable(&name, &global_variable_guid, attrs, opt) catch return .{ .err = "SetVariable Boot#### failed" };
            res.slot = slot;
        }
    }

    const ours = res.slot.?;
    if (inactive) { // reactivate: rewrite with our (LOAD_OPTION_ACTIVE) encoding
        var name = bootName(ours);
        rs.setVariable(&name, &global_variable_guid, attrs, opt) catch return .{ .slot = ours, .already_present = true, .err = "SetVariable Boot#### (reactivate) failed" };
    }

    // New order: our slot first, existing entries after it minus any duplicate of our slot.
    var new_buf: [514]u8 = undefined;
    std.mem.writeInt(u16, new_buf[0..2], ours, .little);
    var n: usize = 2;
    for (order) |s| {
        if (std.mem.littleToNative(u16, s) == ours) continue;
        std.mem.writeInt(u16, new_buf[n..][0..2], std.mem.littleToNative(u16, s), .little);
        n += 2;
    }
    if (n == order_len and std.mem.eql(u8, new_buf[0..n], order_buf[0..n])) return res; // already first
    rs.setVariable(boot_order_name, &global_variable_guid, attrs, new_buf[0..n]) catch {
        res.err = "SetVariable BootOrder failed";
        return res;
    };
    res.boot_order_updated = true;
    return res;
}

test "encodeLoadOption golden bytes" {
    const expected = [_]u8{
        0x01, 0x00, 0x00, 0x00, // Attributes = LOAD_OPTION_ACTIVE
        0x40, 0x00, // FilePathListLength = 42 + 18 + 4
        'K', 0, 'Y', 0, 0, 0, // Description "KY"
        0x04, 0x01, 0x2A, 0x00, // HD media DP, len 42
        0x01, 0x00, 0x00, 0x00, // PartitionNumber 1
        0x00, 0x90, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // PartitionStart 36864
        0x00, 0x70, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, // PartitionSize 94208
        0x78, 0x56, 0x34, 0x12, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // Signature
        0x01, 0x01, // MBRType PC-AT, SignatureType MBR
        0x04, 0x04, 0x12, 0x00, // FilePath DP, len 18
        '\\', 0, 'K', 0, '.', 0, 'E', 0, 'F', 0, 'I', 0, 0, 0,
        0x7F, 0xFF, 0x04, 0x00, // End entire
    };
    var buf: [128]u8 = undefined;
    const n = encodeLoadOption(&buf, "KY", 1, 36864, 94208, 0x12345678, "\\K.EFI");
    try std.testing.expectEqualSlices(u8, &expected, buf[0..n]);
    try std.testing.expectEqual(@as(usize, 0), encodeLoadOption(buf[0..75], "KY", 1, 36864, 94208, 0x12345678, "\\K.EFI"));
}

const FakeRs = struct {
    names: [16][16]u16 = undefined,
    data: [16][1024]u8 = undefined,
    lens: [16]usize = undefined,
    count: usize = 0,
    fail_set: bool = false,
    fail_get_boot: bool = false,
    gets: usize = 0,

    fn find(self: *FakeRs, name: [*:0]const u16) ?usize {
        const n = std.mem.span(name);
        for (0..self.count) |i| if (std.mem.eql(u16, std.mem.sliceTo(&self.names[i], 0), n)) return i;
        return null;
    }
    pub fn getVariable(self: *FakeRs, name: [*:0]const u16, _: *const uefi.Guid, buf: []u8) error{ BufferTooSmall, DeviceError }!?struct { []u8, uefi.tables.RuntimeServices.VariableAttributes } {
        self.gets += 1;
        if (self.fail_get_boot and std.mem.span(name).len == 8) return error.DeviceError;
        const i = self.find(name) orelse return null;
        if (buf.len < self.lens[i]) return error.BufferTooSmall;
        @memcpy(buf[0..self.lens[i]], self.data[i][0..self.lens[i]]);
        return .{ buf[0..self.lens[i]], attrs };
    }
    pub fn setVariable(self: *FakeRs, name: [*:0]const u16, _: *const uefi.Guid, _: uefi.tables.RuntimeServices.VariableAttributes, d: []const u8) error{DeviceError}!void {
        if (self.fail_set) return error.DeviceError;
        const i = self.find(name) orelse blk: {
            const n = std.mem.span(name);
            self.names[self.count] = std.mem.zeroes([16]u16);
            @memcpy(self.names[self.count][0..n.len], n);
            self.count += 1;
            break :blk self.count - 1;
        };
        @memcpy(self.data[i][0..d.len], d);
        self.lens[i] = d.len;
    }
    fn put(self: *FakeRs, name: [*:0]const u16, d: []const u8) void {
        self.setVariable(name, &global_variable_guid, attrs, d) catch unreachable;
    }
    fn order(self: *FakeRs) []const u8 {
        return self.data[self.find(boot_order_name).?][0..self.lens[self.find(boot_order_name).?]];
    }
};

const test_args = .{ "Kyaotik", @as(u32, 1), @as(u64, 36864), @as(u64, 94208), @as(u32, 0xCAFE0001), "\\EFI\\KYAOTIK\\BOOTX64.EFI" };

fn reg(rs: *FakeRs) Result {
    return @call(.auto, registerBootEntry, .{rs} ++ test_args);
}

test "registerBootEntry: fresh NVRAM" {
    var rs = FakeRs{};
    const r = reg(&rs);
    try std.testing.expectEqual(@as(?[]const u8, null), r.err);
    try std.testing.expectEqual(@as(?u16, 0), r.slot);
    try std.testing.expect(!r.already_present and r.boot_order_updated);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0 }, rs.order());
    try std.testing.expect(rs.find(&bootName(0)) != null);
}

test "registerBootEntry: existing entries, then idempotent" {
    var rs = FakeRs{};
    for (0..3) |i| rs.put(&bootName(@intCast(i)), "other");
    rs.put(boot_order_name, &.{ 1, 0, 2, 0 });
    const r = reg(&rs);
    try std.testing.expectEqual(@as(?u16, 3), r.slot);
    try std.testing.expect(!r.already_present and r.boot_order_updated and r.err == null);
    try std.testing.expectEqualSlices(u8, &.{ 3, 0, 1, 0, 2, 0 }, rs.order());

    const r2 = reg(&rs);
    try std.testing.expectEqual(@as(?u16, 3), r2.slot);
    try std.testing.expect(r2.already_present and !r2.boot_order_updated and r2.err == null);
    try std.testing.expectEqualSlices(u8, &.{ 3, 0, 1, 0, 2, 0 }, rs.order());

    // Entry present but not first: moved to the front, no duplicate.
    rs.put(boot_order_name, &.{ 1, 0, 3, 0, 2, 0 });
    const r3 = reg(&rs);
    try std.testing.expect(r3.already_present and r3.boot_order_updated);
    try std.testing.expectEqualSlices(u8, &.{ 3, 0, 1, 0, 2, 0 }, rs.order());
}

test "registerBootEntry: GetVariable DeviceError aborts without scanning" {
    var rs = FakeRs{ .fail_get_boot = true };
    const r = reg(&rs);
    try std.testing.expect(r.err != null and r.slot == null and rs.count == 0);
    try std.testing.expectEqual(@as(usize, 2), rs.gets); // BootOrder + Boot0000
}

test "registerBootEntry: firmware-expanded entry is reused" {
    var rs = FakeRs{};
    var mine: [1024]u8 = undefined;
    const n = @call(.auto, encodeLoadOption, .{@as([]u8, &mine)} ++ test_args);
    // Firmware form: PciRoot-ish node before HD(), and vendor OptionalData after the list.
    var fw: [1024]u8 = undefined;
    const extra = [_]u8{ 0x02, 0x01, 0x0C, 0x00, 0xD0, 0x41, 0x03, 0x0A, 0, 0, 0, 0 };
    const desc_end = n - (std.mem.readInt(u16, mine[4..6], .little));
    @memcpy(fw[0..desc_end], mine[0..desc_end]);
    std.mem.writeInt(u16, fw[4..6], @intCast(n - desc_end + extra.len), .little);
    @memcpy(fw[desc_end..][0..extra.len], &extra);
    @memcpy(fw[desc_end + extra.len ..][0 .. n - desc_end], mine[desc_end..n]);
    const fw_len = n + extra.len + 3;
    fw[fw_len - 3 ..][0..3].* = .{ 0xAA, 0xBB, 0xCC };
    rs.put(&bootName(5), fw[0..fw_len]);
    rs.put(boot_order_name, &.{ 5, 0 });
    const r = reg(&rs);
    try std.testing.expect(r.already_present and !r.boot_order_updated and r.err == null);
    try std.testing.expectEqual(@as(?u16, 5), r.slot);
    try std.testing.expectEqual(@as(usize, 2), rs.count);
}

test "registerBootEntry: inactive matching entry is reactivated" {
    var rs = FakeRs{};
    var mine: [1024]u8 = undefined;
    const n = @call(.auto, encodeLoadOption, .{@as([]u8, &mine)} ++ test_args);
    mine[0] = 0; // LOAD_OPTION_ACTIVE clear
    rs.put(&bootName(2), mine[0..n]);
    rs.put(boot_order_name, &.{ 2, 0 });
    const r = reg(&rs);
    try std.testing.expect(r.already_present and r.err == null);
    try std.testing.expectEqual(@as(?u16, 2), r.slot);
    try std.testing.expectEqual(@as(u8, 1), rs.data[rs.find(&bootName(2)).?][0]);
}

test "encodeLoadOption: FilePathList over 0xFFFF bytes is refused" {
    var big: [70000]u8 = undefined;
    const path = [_]u8{'A'} ** 32740; // list_len 65532: still fits u16
    try std.testing.expect(encodeLoadOption(&big, "K", 1, 0, 0, 0, &path) != 0);
    const path2 = [_]u8{'A'} ** 32750; // fp_len 65506 < 0xFFFF, list_len 65552 > 0xFFFF
    try std.testing.expectEqual(@as(usize, 0), encodeLoadOption(&big, "K", 1, 0, 0, 0, &path2));
}

test "registerBootEntry: setVariable failure is non-fatal" {
    var rs = FakeRs{ .fail_set = true };
    const r = reg(&rs);
    try std.testing.expect(r.err != null and r.slot == null and !r.boot_order_updated);
}
