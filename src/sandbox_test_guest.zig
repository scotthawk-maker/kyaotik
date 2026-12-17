//! Guest for the sandbox host-ABI tests (tests.zig Module 62): exercises kaos.print, get_epoch,
//! bfs_write and bfs_read from real compiled Wasm, including traversal attempts and a wild pointer.
//! Rebuild: zig build-exe src/sandbox_test_guest.zig -target wasm32-freestanding -fno-entry -rdynamic
//!          -O ReleaseSmall --stack 8192 --initial-memory=65536 --max-memory=65536
//!          -femit-bin=src/sandbox_test_guest.wasm

extern "kaos" fn print(ptr: [*]const u8, len: usize) void;
extern "kaos" fn get_epoch() i32;
extern "kaos" fn bfs_write(name: [*]const u8, name_len: usize, data: [*]const u8, data_len: usize) i32;
extern "kaos" fn bfs_read(name: [*]const u8, name_len: usize, out: [*]u8, out_cap: usize) i32;

fn write(name: []const u8, data: []const u8) i32 {
    return bfs_write(name.ptr, name.len, data.ptr, data.len);
}

export fn hello() void {
    const s = "Kyaotik WASM Online!";
    print(s.ptr, s.len);
}

export fn epoch() i32 {
    return get_epoch();
}

export fn write_note() i32 {
    return write("agent_note.txt", "hello from wasm sandbox");
}

export fn read_note() i32 {
    var buf: [64]u8 = undefined;
    const name = "agent_note.txt";
    const n = bfs_read(name.ptr, name.len, &buf, buf.len);
    if (n > 0) print(&buf, @intCast(n));
    return n;
}

export fn write_alpha() i32 {
    return write("result.txt", "SECRET_ALPHA_PAYLOAD");
}

export fn write_beta() i32 {
    return write("result.txt", "SECRET_BETA_PAYLOAD");
}

export fn read_result() i32 {
    var buf: [64]u8 = undefined;
    const name = "result.txt";
    const n = bfs_read(name.ptr, name.len, &buf, buf.len);
    if (n > 0) print(&buf, @intCast(n));
    return n;
}

/// Every traversal / malformed name must be refused with -4 by both write and read.
/// Returns how many of the 2 * 9 attempts were refused (18 = all).
export fn evil() i32 {
    const names = [_][]const u8{
        "../wallets/secret.key", "/kos/state/corrupt.bin", "/kos/wallets", "sub/dir.txt",
        "nested\\file.txt",      "..",                     ".",            "",
        "foo\x00bar.txt",
    };
    var refused: i32 = 0;
    var buf: [16]u8 = undefined;
    for (names) |n| {
        if (write(n, "x") == -4) refused += 1;
        if (bfs_read(n.ptr, n.len, &buf, buf.len) == -4) refused += 1;
    }
    return refused;
}

/// A pointer past linear memory must trap, never read kernel memory.
export fn wild_print() void {
    print(@ptrFromInt(65000), 4096);
}
