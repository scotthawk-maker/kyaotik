//! Boot breadcrumbs for the intermittent boot hang (L029): each milestone writes its stage number
//! to a UEFI non-volatile variable, which survives the 600 s FCH watchdog reset. The next boot
//! reads the old value first: 0xFF means the previous boot reached the packet loop, anything else
//! is the stage where it stopped. /health reports it as boot.prev_stage.
const std = @import("std");
const builtin = @import("builtin");
const uefi = std.os.uefi;

pub const Stage = enum(u8) {
    entry = 1,
    watchdog = 2,
    pcie = 3,
    storage = 4,
    gpu = 5,
    mp = 6,
    heap = 7,
    bfs = 8,
    idt = 9,
    nic = 10,
    laya = 11,
    tier2 = 12,
    sovereign = 13,
    serving = 0xFF,
};

/// Last stage written by the previous boot (null: no record, e.g. first boot or no NV store).
pub var prev: ?u8 = null;
pub var current: u8 = 0;
pub var write_errors: u32 = 0;

const var_name = std.unicode.utf8ToUtf16LeStringLiteral("KaosBootStage");
const var_guid = uefi.Guid{
    .time_low = 0x6b616f53,
    .time_mid = 0x4254,
    .time_high_and_version = 0x4753,
    .clock_seq_high_and_reserved = 0x8a,
    .clock_seq_low = 0x29,
    .node = .{ 0x4b, 0x61, 0x4f, 0x53, 0x10, 0x30 },
};

/// Reads the previous boot's last stage, then marks .entry. Call first thing in main.
pub fn begin() void {
    if (comptime builtin.os.tag != .uefi) return;
    const rs = uefi.system_table.runtime_services;
    var buf: [1]u8 = undefined;
    if (rs.getVariable(var_name, &var_guid, &buf) catch null) |r| {
        if (r[0].len == 1) prev = r[0][0];
    }
    mark(.entry);
}

/// Records that boot reached `s`. Cheap enough for ~15 writes per boot.
pub fn mark(s: Stage) void {
    current = @intFromEnum(s);
    if (comptime builtin.os.tag != .uefi) return;
    const rs = uefi.system_table.runtime_services;
    const attrs = uefi.tables.RuntimeServices.VariableAttributes{ .non_volatile = true, .bootservice_access = true, .runtime_access = true };
    rs.setVariable(var_name, &var_guid, attrs, &[1]u8{current}) catch {
        write_errors += 1;
    };
}
