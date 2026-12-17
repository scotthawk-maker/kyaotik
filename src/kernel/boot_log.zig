const std = @import("std");
const bfs_mod = @import("../bfs/fs.zig");

pub const MAX_RECORDS: usize = 32;

pub const BootRecord = struct {
    boot: u64,
    time: [32]u8 = [_]u8{0} ** 32,
    time_len: u8 = 0,
    wall_time: bool = false,
    prev_stage: ?u8 = null,
    watchdog_reset: bool = false,
    planned: bool = false,

    pub fn getTime(self: *const BootRecord) []const u8 {
        return self.time[0..self.time_len];
    }

    pub fn setTime(self: *BootRecord, s: []const u8) void {
        const len = @min(s.len, self.time.len);
        @memcpy(self.time[0..len], s[0..len]);
        self.time_len = @intCast(len);
    }
};

pub const BootLogRing = struct {
    records: [MAX_RECORDS]BootRecord = [_]BootRecord{.{ .boot = 0 }} ** MAX_RECORDS,
    count: usize = 0,
    head: usize = 0, // points to next write slot

    pub fn append(self: *BootLogRing, rec: BootRecord) void {
        self.records[self.head] = rec;
        self.head = (self.head + 1) % MAX_RECORDS;
        if (self.count < MAX_RECORDS) {
            self.count += 1;
        }
    }

    /// Returns records newest first.
    pub fn getNewestFirst(self: *const BootLogRing, out: []BootRecord) usize {
        const n = @min(self.count, out.len);
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const idx = (self.head + MAX_RECORDS - 1 - i) % MAX_RECORDS;
            out[i] = self.records[idx];
        }
        return n;
    }

    /// Writes all records newest first formatted as a JSON array.
    pub fn writeJsonNewestFirst(self: *const BootLogRing, writer: anytype) !void {
        try writer.writeAll("[");
        var i: usize = 0;
        while (i < self.count) : (i += 1) {
            if (i > 0) try writer.writeAll(",");
            const idx = (self.head + MAX_RECORDS - 1 - i) % MAX_RECORDS;
            const r = &self.records[idx];
            try writer.print(
                \\{{"boot":{d},"time":"{s}","wall_time":{},"prev_stage":{?d},"watchdog_reset":{},"planned":{}}}
            , .{
                r.boot,
                r.getTime(),
                r.wall_time,
                r.prev_stage,
                r.watchdog_reset,
                r.planned,
            });
        }
        try writer.writeAll("]");
    }
};

pub var global_ring: BootLogRing = .{};

pub const REBOOT_PLANNED_PATH = "/kos/log/reboot_planned";
pub const BOOTS_LOG_DIR = "/kos/log";
pub const BOOTS_LOG_FILE = "boots.bin";
/// Binary ring snapshot tag: the struct size is part of it, so a build with a different
/// BootLogRing layout starts a fresh log instead of misreading the old one.
const SNAP_MAGIC: u32 = 0x4B424C00 ^ @as(u32, @sizeOf(BootLogRing));

/// Loads the previous boots' ring from /kos/log/boots.bin (no-op if absent or another layout).
pub fn loadRing(bfs: *bfs_mod.KaosBfs) void {
    const inode = bfs.lookup(BOOTS_LOG_DIR ++ "/" ++ BOOTS_LOG_FILE) orelse return;
    const data = inode.getData();
    if (data.len != 4 + @sizeOf(BootLogRing)) return;
    if (std.mem.readInt(u32, data[0..4], .little) != SNAP_MAGIC) return;
    @memcpy(std.mem.asBytes(&global_ring), data[4..]);
    if (global_ring.count > MAX_RECORDS or global_ring.head >= MAX_RECORDS) global_ring = .{};
}

/// Records this boot session into BFS file /kos/log/boots.bin and updates global_ring.
pub fn recordBoot(
    bfs: *bfs_mod.KaosBfs,
    wall_time_str: ?[]const u8,
    monotonic_ms: u64,
    prev_stage: ?u8,
    watchdog_reset: bool,
) void {
    loadRing(bfs);
    // 1. Check and consume planned marker
    var planned = false;
    if (bfs.lookup(REBOOT_PLANNED_PATH) != null) {
        planned = true;
        _ = bfs.unlinkFile(BOOTS_LOG_DIR, "reboot_planned") catch {};
    }

    // 2. Next boot count
    const next_boot = if (global_ring.count > 0)
        global_ring.records[(global_ring.head + MAX_RECORDS - 1) % MAX_RECORDS].boot + 1
    else
        1;

    // 3. Construct record
    var rec = BootRecord{
        .boot = next_boot,
        .prev_stage = prev_stage,
        .watchdog_reset = watchdog_reset,
        .planned = planned,
    };

    if (wall_time_str) |wt| {
        rec.setTime(wt);
        rec.wall_time = true;
    } else {
        var mono_buf: [32]u8 = undefined;
        const mono_str = std.fmt.bufPrint(&mono_buf, "{d}ms", .{monotonic_ms}) catch "0ms";
        rec.setTime(mono_str);
        rec.wall_time = false;
    }

    // 4. Append to ring
    global_ring.append(rec);

    // 5. Persist the ring to BFS /kos/log/boots.bin (magic + raw ring; the view renders JSON)
    var buf: [4 + @sizeOf(BootLogRing)]u8 = undefined;
    std.mem.writeInt(u32, buf[0..4], SNAP_MAGIC, .little);
    @memcpy(buf[4..], std.mem.asBytes(&global_ring));
    _ = bfs.createFile(BOOTS_LOG_DIR, BOOTS_LOG_FILE, &buf) catch {};
}
