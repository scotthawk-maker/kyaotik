//! Test extension for the Kyaotik extension ABI v1 (tests.zig Module 63). Manifest capabilities used by
//! the tests: sys.read:clock, fs.write:data, tick:100 (and deliberately NOT sys.read:auth, fs.*:other,
//! random), so every granted call succeeds and every ungranted one must return -1.
//! Rebuild: zig build-exe src/ext_test_guest.zig -target wasm32-freestanding -fno-entry -rdynamic
//!          -O ReleaseSmall --stack 16384 --initial-memory=131072 --max-memory=131072
//!          -femit-bin=src/ext_test_guest.wasm

const std = @import("std");

extern "kaos" fn log(ptr: [*]const u8, len: usize) void;
extern "kaos" fn result(ptr: [*]const u8, len: usize) void;
extern "kaos" fn time_ms() i64;
extern "kaos" fn sys_read(view: [*]const u8, view_len: usize, out: [*]u8, out_cap: usize) i32;
extern "kaos" fn fs_read(path: [*]const u8, path_len: usize, out: [*]u8, out_cap: usize) i32;
extern "kaos" fn fs_write(path: [*]const u8, path_len: usize, data: [*]const u8, data_len: usize) i32;
extern "kaos" fn random(out: [*]u8, len: usize) i32;

var args_buf: [4096]u8 = undefined;
var out_buf: [8192]u8 = undefined;
var ticks: u32 = 0;

fn s(str: []const u8) struct { [*]const u8, usize } {
    return .{ str.ptr, str.len };
}

fn reply(comptime fmt: []const u8, args: anytype) i32 {
    const r = std.fmt.bufPrint(&out_buf, fmt, args) catch return 1;
    result(r.ptr, r.len);
    return 0;
}

/// One argument buffer, reused per call (the core copies args here before each tool call)
export fn kaos_alloc(size: usize) [*]u8 {
    _ = size;
    return &args_buf;
}

export fn kaos_init() i32 {
    const m = "init ok";
    log(m.ptr, m.len);
    return 0;
}

export fn kaos_tick() i32 {
    ticks += 1;
    return 0;
}

/// Returns its arguments unchanged (proves args in, result out)
export fn kaos_tool_echo(ptr: [*]const u8, len: usize) i32 {
    result(ptr, len);
    return 0;
}

export fn kaos_tool_ticks(ptr: [*]const u8, len: usize) i32 {
    _ = ptr;
    _ = len;
    return reply("{{\"ticks\":{d},\"time_ms_positive\":{}}}", .{ ticks, time_ms() >= 0 });
}

export fn kaos_tool_files(ptr: [*]const u8, len: usize) i32 {
    _ = ptr;
    _ = len;
    const w = fs_write(s("data/note.txt")[0], 13, "hello".ptr, 5);
    const denied = fs_write(s("other/x.txt")[0], 11, "x".ptr, 1);
    const traversal = fs_write(s("../escape.txt")[0], 13, "x".ptr, 1);
    var buf: [32]u8 = undefined;
    const r = fs_read(s("data/note.txt")[0], 13, &buf, buf.len);
    const ok = r == 5 and std.mem.eql(u8, buf[0..5], "hello");
    return reply("{{\"write\":{d},\"denied\":{d},\"traversal\":{d},\"read\":{d},\"read_ok\":{}}}", .{ w, denied, traversal, r, ok });
}

export fn kaos_tool_sys(ptr: [*]const u8, len: usize) i32 {
    _ = ptr;
    _ = len;
    var buf: [4096]u8 = undefined;
    const clock = sys_read("clock".ptr, 5, &buf, buf.len);
    const starts_json = clock > 0 and buf[0] == '{';
    const auth = sys_read("auth".ptr, 4, &buf, buf.len);
    var r: [16]u8 = undefined;
    const rnd = random(&r, r.len);
    return reply("{{\"clock_len_positive\":{},\"clock_is_json\":{},\"auth\":{d},\"random\":{d}}}", .{ clock > 0, starts_json, auth, rnd });
}

/// Fills the 64 KiB data quota boundary: writes `n` KiB files until refused
export fn kaos_tool_fill(ptr: [*]const u8, len: usize) i32 {
    _ = ptr;
    _ = len;
    var name_buf: [32]u8 = undefined;
    const chunk = [_]u8{'z'} ** 4096;
    var written: u32 = 0;
    var last: i32 = 0;
    var i: u32 = 0;
    while (i < 64) : (i += 1) {
        const name = std.fmt.bufPrint(&name_buf, "data/f{d}.bin", .{i}) catch return 1;
        last = fs_write(name.ptr, name.len, &chunk, chunk.len);
        if (last < 0) break;
        written += 1;
    }
    return reply("{{\"files\":{d},\"refused_with\":{d}}}", .{ written, last });
}

export fn kaos_tool_crash(ptr: [*]const u8, len: usize) i32 {
    _ = ptr;
    _ = len;
    @trap();
}

export fn kaos_tool_fail(ptr: [*]const u8, len: usize) i32 {
    _ = ptr;
    _ = len;
    return 7;
}
