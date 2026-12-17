//! KaOS-BFS durable journal (Module 12).
//!
//! An append-only, path-keyed log of variable-length records split into two A/B halves.
//! Each record is a 64-byte header followed by its payload (`path ++ name ++ data`), packed
//! into as many 512-byte sectors as it needs, so a full 16 KB file persists in one record.
//! Records name inodes by canonical path, never by inode id (ids are reassigned every boot).
//!
//! A half starts with `checkpoint_begin` and is only trusted once its `checkpoint_end` is on
//! disk: everything between them is a snapshot of the durable namespace, everything after is
//! the live log. When the active half fills, the current state is compacted into the other
//! half under a new generation and the halves swap; a crash mid-compaction leaves the old
//! half as the complete one. Continuation sectors are written before the header sector, and
//! every record carries a header checksum, a payload checksum, its generation and a
//! strictly increasing sequence number, so torn writes and stale sectors end the scan.
//!
//! Hardware telemetry that is rebuilt on every boot (`/kos/dev`, `/kos/sys`, `/kos/models`)
//! is never journaled.

const std = @import("std");
const types = @import("types.zig");
const fs_mod = @import("fs.zig");
const storage = @import("../kernel/storage.zig");

pub const MAGIC: u64 = 0x324E524A534F414B; // "KAOSJRN2"
pub const VERSION: u16 = 2;
/// Just past the superblock's state slab (LBA 4096..20479), which holds the reserved LBA 4096
/// keystore slab and the LBA 8192 Ghost Vault; neither is ever touched by the journal.
pub const START_LBA: u64 = 20480;
/// Sectors per half (4 MB); the journal spans LBA 20480..36863.
pub const HALF_SECTORS: u64 = 8192;
pub const MAX_PATH_LEN: usize = 512;

const SECTOR: usize = 512;
const HEADER_SIZE: usize = 64;
const INLINE: usize = SECTOR - HEADER_SIZE;
const SCRATCH_LEN: usize = MAX_PATH_LEN + types.MAX_NAME_LEN + types.MAX_DATA_LEN;
/// Replay buffer for one record (static: recovery runs once, single-threaded, at boot)
var recover_scratch: [SCRATCH_LEN]u8 = undefined;
const VOLATILE_ROOTS = [_][]const u8{ "/kos/dev", "/kos/sys", "/kos/models" };

pub const Op = enum(u8) {
    mkdir = 1,
    set_data = 2,
    smart_folder = 3,
    unlink = 4,
    set_attr = 5,
    checkpoint_begin = 6,
    checkpoint_end = 7,
    /// Attribute removal (Epoch 76c). Older kernels hit `else => return false` in apply() and skip
    /// it safely; compaction snapshots already omit removed attributes.
    remove_attr = 8,
    _,
};

pub const Header = extern struct {
    magic: u64,
    seq: u64,
    generation: u64,
    payload_checksum: u64,
    data_len: u32,
    version: u16,
    path_len: u16,
    name_len: u16,
    op: u8,
    pad: u8 = 0,
    reserved: [16]u8 = [_]u8{0} ** 16,
    header_checksum: u32 = 0,

    fn computeChecksum(self: *const Header) u32 {
        return @truncate(std.hash.Wyhash.hash(0, std.mem.asBytes(self)[0..60]));
    }
};

comptime {
    if (@sizeOf(Header) != HEADER_SIZE) @compileError("journal Header must be 64 bytes");
}

/// A record payload, the virtual concatenation of path, name and data.
const Payload = struct {
    parts: [3][]const u8,

    fn len(self: *const Payload) usize {
        return self.parts[0].len + self.parts[1].len + self.parts[2].len;
    }

    /// Fills `dst` with payload bytes starting at `offset`, zero-padding past the end.
    fn copy(self: *const Payload, offset: usize, dst: []u8) void {
        @memset(dst, 0);
        var skip = offset;
        var out: usize = 0;
        for (self.parts) |part| {
            if (out == dst.len) return;
            if (skip >= part.len) {
                skip -= part.len;
                continue;
            }
            const n = @min(part.len - skip, dst.len - out);
            @memcpy(dst[out..][0..n], part[skip..][0..n]);
            out += n;
            skip = 0;
        }
    }

    fn checksum(self: *const Payload) u64 {
        var h = std.hash.Wyhash.init(0);
        for (self.parts) |part| h.update(part);
        return h.final();
    }
};

fn sectorsFor(payload_len: usize) u64 {
    return (HEADER_SIZE + payload_len + SECTOR - 1) / SECTOR;
}

fn lbaOf(dev: *const storage.BlockDevice, half: u1, pos: u64) u64 {
    return dev.journal_start_lba + @as(u64, half) * dev.journal_half_sectors + pos;
}

/// True if `path` is, or lies under, a boot-regenerated telemetry tree.
pub fn isVolatile(path: []const u8) bool {
    for (VOLATILE_ROOTS) |root| {
        if (std.mem.startsWith(u8, path, root) and (path.len == root.len or path[root.len] == '/')) return true;
    }
    return false;
}

/// True if the entry `name` inside directory `parent` is volatile.
pub fn isVolatileEntry(parent: []const u8, name: []const u8) bool {
    if (isVolatile(parent)) return true;
    var buf: [MAX_PATH_LEN + 1 + types.MAX_NAME_LEN]u8 = undefined;
    const full = joinPath(&buf, parent, name) orelse return false;
    return isVolatile(full);
}

fn joinPath(buf: []u8, parent: []const u8, name: []const u8) ?[]const u8 {
    const base = if (std.mem.eql(u8, parent, "/")) "" else parent;
    if (base.len + 1 + name.len > buf.len) return null;
    @memcpy(buf[0..base.len], base);
    buf[base.len] = '/';
    @memcpy(buf[base.len + 1 ..][0..name.len], name);
    return buf[0 .. base.len + 1 + name.len];
}

fn geometryFits(dev: *const storage.BlockDevice) bool {
    return dev.block_size == 512 and dev.journal_half_sectors >= 4 and
        dev.total_blocks >= dev.journal_start_lba + 2 * dev.journal_half_sectors;
}

/// True once a journal half is formatted or recovered and the device accepts writes.
pub fn isReady(dev: *const storage.BlockDevice) bool {
    return dev.present and !dev.is_read_only and dev.wal_enabled and dev.journal_generation != 0;
}

fn writeRecord(dev: *storage.BlockDevice, half: u1, pos: u64, gen: u64, seq: u64, op: Op, p: *const Payload) bool {
    const n = sectorsFor(p.len());
    if (pos + n > dev.journal_half_sectors) return false;
    var sec: [SECTOR]u8 = undefined;

    // Continuation sectors first: the header sector is the commit point.
    var k: u64 = 1;
    while (k < n) : (k += 1) {
        p.copy(INLINE + @as(usize, @intCast(k - 1)) * SECTOR, &sec);
        if (!dev.writeSectors(lbaOf(dev, half, pos + k), &sec)) return false;
    }

    var h = Header{
        .magic = MAGIC,
        .seq = seq,
        .generation = gen,
        .payload_checksum = p.checksum(),
        .data_len = @intCast(p.parts[2].len),
        .version = VERSION,
        .path_len = @intCast(p.parts[0].len),
        .name_len = @intCast(p.parts[1].len),
        .op = @intFromEnum(op),
    };
    h.header_checksum = h.computeChecksum();
    @memcpy(sec[0..HEADER_SIZE], std.mem.asBytes(&h));
    p.copy(0, sec[HEADER_SIZE..]);
    return dev.writeSectors(lbaOf(dev, half, pos), &sec);
}

pub const Record = struct {
    op: Op,
    seq: u64,
    generation: u64,
    sectors: u64,
    path: []const u8,
    name: []const u8,
    data: []const u8,
};

/// Reads and fully validates the record at `pos`; its payload is assembled in `scratch`.
fn readRecord(dev: *storage.BlockDevice, half: u1, pos: u64, scratch: []u8) ?Record {
    if (pos >= dev.journal_half_sectors) return null;
    var sec: [SECTOR]u8 = undefined;
    if (!dev.readSectors(lbaOf(dev, half, pos), &sec)) return null;

    const h = std.mem.bytesToValue(Header, sec[0..HEADER_SIZE]);
    if (h.magic != MAGIC or h.version != VERSION) return null;
    if (h.header_checksum != h.computeChecksum()) return null;
    if (h.path_len > MAX_PATH_LEN or h.name_len > types.MAX_NAME_LEN or h.data_len > types.MAX_DATA_LEN) return null;

    const path_len: usize = h.path_len;
    const name_len: usize = h.name_len;
    const total = path_len + name_len + @as(usize, h.data_len);
    const n = sectorsFor(total);
    if (pos + n > dev.journal_half_sectors) return null;

    var off: usize = @min(total, INLINE);
    @memcpy(scratch[0..off], sec[HEADER_SIZE..][0..off]);
    var k: u64 = 1;
    while (off < total) : (k += 1) {
        if (!dev.readSectors(lbaOf(dev, half, pos + k), &sec)) return null;
        const chunk = @min(total - off, SECTOR);
        @memcpy(scratch[off..][0..chunk], sec[0..chunk]);
        off += chunk;
    }
    if (std.hash.Wyhash.hash(0, scratch[0..total]) != h.payload_checksum) return null;

    return .{
        .op = @enumFromInt(h.op),
        .seq = h.seq,
        .generation = h.generation,
        .sectors = n,
        .path = scratch[0..path_len],
        .name = scratch[path_len..][0..name_len],
        .data = scratch[path_len + name_len .. total],
    };
}

const Scan = struct {
    generation: u64 = 0,
    last_seq: u64 = 0,
    end_pos: u64 = 0,
    complete: bool = false,
    applied: usize = 0,
};

/// Walks one half from its `checkpoint_begin` until the first invalid, stale or
/// non-increasing record, replaying each mutation into `bfs` when given.
fn scanHalf(dev: *storage.BlockDevice, half: u1, scratch: []u8, bfs: ?*fs_mod.KaosBfs) Scan {
    var s = Scan{};
    const first = readRecord(dev, half, 0, scratch) orelse return s;
    if (first.op != .checkpoint_begin) return s;
    s.generation = first.generation;
    s.last_seq = first.seq;
    var pos = first.sectors;

    while (readRecord(dev, half, pos, scratch)) |r| {
        if (r.generation != s.generation or r.seq <= s.last_seq or r.op == .checkpoint_begin) break;
        s.last_seq = r.seq;
        pos += r.sectors;
        if (r.op == .checkpoint_end) {
            s.complete = true;
        } else if (bfs) |b| {
            if (apply(b, &r)) s.applied += 1;
        }
    }
    s.end_pos = pos;
    return s;
}

fn apply(bfs: *fs_mod.KaosBfs, r: *const Record) bool {
    switch (r.op) {
        .mkdir => {
            _ = bfs.ensurePath(r.path) catch return false;
            _ = bfs.createDirectory(r.path, r.name) catch return false;
        },
        .set_data => _ = bfs.createFile(r.path, r.name, r.data) catch return false,
        .smart_folder => {
            _ = bfs.ensurePath(r.path) catch return false;
            _ = bfs.createSmartFolder(r.path, r.name, r.data) catch return false;
        },
        .unlink => bfs.unlinkFile(r.path, r.name) catch return false,
        .set_attr => {
            const inode = bfs.lookup(r.path) orelse return false;
            const val = types.AttrValue.deserialize(r.data) orelse return false;
            bfs.setAttribute(inode.id, r.name, val) catch return false;
        },
        .remove_attr => {
            const inode = bfs.lookup(r.path) orelse return false;
            bfs.removeAttribute(inode.id, r.name);
        },
        else => return false,
    }
    return true;
}

/// Boot-time recovery: replays the newest complete half into `bfs` (with journaling
/// suppressed) and positions the append cursor after its last record. Formats a fresh
/// journal when none is found. Returns the number of mutations replayed.
pub fn recover(dev: *storage.BlockDevice, bfs: *fs_mod.KaosBfs) usize {
    if (!dev.present) return 0;
    if (!geometryFits(dev)) {
        dev.recordError("JournalRegionTooSmall", .{});
        return 0;
    }
    const scratch: []u8 = &recover_scratch;

    const a = scanHalf(dev, 0, scratch, null);
    const b = scanHalf(dev, 1, scratch, null);
    // Never reuse a generation seen on disk, even from an aborted half. Sequence numbers
    // skip ahead by more than a half can hold: stale records behind a torn write (each at
    // most last_seq + half_sectors) can then never pass for the successors of new appends.
    dev.journal_max_gen = @max(dev.journal_max_gen, @max(a.generation, b.generation));
    dev.wal_seq = @max(dev.wal_seq, @max(a.last_seq, b.last_seq)) + dev.journal_half_sectors;

    const chosen: ?u1 = if (a.complete and (!b.complete or a.generation >= b.generation))
        0
    else if (b.complete)
        1
    else
        null;

    const half = chosen orelse {
        _ = format(dev);
        return 0;
    };

    const was_replaying = bfs.wal_replaying;
    bfs.wal_replaying = true;
    const s = scanHalf(dev, half, scratch, bfs);
    bfs.wal_replaying = was_replaying;

    dev.journal_active_half = half;
    dev.journal_generation = s.generation;
    dev.journal_write_pos = s.end_pos;
    dev.journal_full = false;
    dev.wal_records_recovered += s.applied;
    dev.wal_last_recovered_seq = s.last_seq;
    return s.applied;
}

/// Starts an empty journal in half 0 under a fresh generation.
pub fn format(dev: *storage.BlockDevice) bool {
    if (dev.is_read_only or !dev.wal_enabled) return false;
    var c = Cursor{ .dev = dev, .half = 0, .gen = dev.journal_max_gen + 1 };
    dev.journal_max_gen = c.gen;
    if (!c.emit(.checkpoint_begin, "", "", "") or !c.emit(.checkpoint_end, "", "", "")) return false;
    dev.journal_active_half = 0;
    dev.journal_generation = c.gen;
    dev.journal_write_pos = c.pos;
    dev.journal_full = false;
    return true;
}

const Cursor = struct {
    dev: *storage.BlockDevice,
    half: u1,
    gen: u64,
    pos: u64 = 0,
    /// Set when a record did not fit the half (as opposed to a write error).
    overflow: bool = false,

    fn emit(self: *Cursor, op: Op, path: []const u8, name: []const u8, data: []const u8) bool {
        const p = Payload{ .parts = .{ path, name, data } };
        if (self.pos + sectorsFor(p.len()) > self.dev.journal_half_sectors) self.overflow = true;
        const seq = self.dev.wal_seq + 1;
        if (!writeRecord(self.dev, self.half, self.pos, self.gen, seq, op, &p)) return false;
        self.dev.wal_seq = seq;
        self.pos += sectorsFor(p.len());
        return true;
    }

    fn emitAttrs(self: *Cursor, inode: *const types.Inode, path: []const u8) bool {
        var it = inode.attrIterator();
        while (it.next()) |attr| {
            var vb: [80]u8 = undefined;
            const n = attr.value.serialize(&vb);
            if (n == 0) continue;
            if (!self.emit(.set_attr, path, attr.getName(), vb[0..n])) return false;
        }
        return true;
    }
};

/// Commit barrier (Epoch 76f): makes every record appended so far durable. Appends go through
/// UEFI Block I/O, whose writes may sit in a volatile device cache; checksums keep the journal
/// consistent across power loss, but without a barrier the newest records could be lost. Called
/// once per batch (e.g. per loom sync), not per record.
pub fn commitBarrier(dev: *storage.BlockDevice) bool {
    if (!isReady(dev)) return true;
    return dev.flush();
}

/// Snapshots the durable namespace into the inactive half and swaps halves. Returns false,
/// leaving the active half in place, if the snapshot does not fit or a write fails.
pub fn compact(dev: *storage.BlockDevice, bfs: *fs_mod.KaosBfs) bool {
    if (!isReady(dev)) return false;
    dev.journal_max_gen += 1;
    var c = Cursor{ .dev = dev, .half = dev.journal_active_half ^ 1, .gen = dev.journal_max_gen };
    defer bfs.journal_snapshot_too_large = c.overflow;
    if (!c.emit(.checkpoint_begin, "", "", "")) return false;
    const root = bfs.getInode(bfs.root_inode_id) orelse return false;
    if (!c.emitAttrs(root, "/")) return false;
    var path_buf: [MAX_PATH_LEN]u8 = undefined;
    if (!snapshotDir(&c, bfs, bfs.root_inode_id, &path_buf, 0)) return false;
    // Epoch 76f ordering barrier: the snapshot body must be durable before checkpoint_end can be,
    // otherwise a write-back cache may persist the end marker first. Recovery trusts a half only
    // once checkpoint_end is on disk, and the old half stays intact until then.
    if (!dev.flush()) return false;
    if (!c.emit(.checkpoint_end, "", "", "")) return false;
    if (!dev.flush()) return false;

    dev.journal_active_half = c.half;
    dev.journal_generation = c.gen;
    dev.journal_write_pos = c.pos;
    dev.journal_compactions += 1;
    return true;
}

fn snapshotDir(c: *Cursor, bfs: *fs_mod.KaosBfs, dir_id: u64, buf: []u8, len: usize) bool {
    const dir = bfs.getInode(dir_id) orelse return true;
    const parent: []const u8 = if (len == 0) "/" else buf[0..len];
    var kids = bfs.childIterator(dir);
    while (kids.next()) |child| {
        const cid = child.id;
        const name = child.getName();
        if (len + 1 + name.len > buf.len) {
            c.dev.journal_dropped += 1;
            continue;
        }
        buf[len] = '/';
        @memcpy(buf[len + 1 ..][0..name.len], name);
        const full_len = len + 1 + name.len;
        const full = buf[0..full_len];
        if (isVolatile(full)) continue;

        const ok = switch (child.node_type) {
            .Directory => c.emit(.mkdir, parent, name, "") and c.emitAttrs(child, full) and
                snapshotDir(c, bfs, cid, buf, full_len),
            .File => c.emit(.set_data, parent, name, child.getData()) and c.emitAttrs(child, full),
            .SmartFolder => c.emit(.smart_folder, parent, name, child.getData()) and c.emitAttrs(child, full),
            .CharDevice => true,
        };
        if (!ok) return false;
    }
    return true;
}

/// Appends one mutation, compacting first when the active half is full. Best effort: a
/// mutation that cannot be persisted is counted in `journal_dropped`.
pub fn append(dev: *storage.BlockDevice, bfs: *fs_mod.KaosBfs, op: Op, path: []const u8, name: []const u8, data: []const u8) bool {
    if (!isReady(dev)) return false;
    if (path.len > MAX_PATH_LEN or name.len > types.MAX_NAME_LEN or data.len > types.MAX_DATA_LEN) {
        dev.journal_dropped += 1;
        return false;
    }
    const n = sectorsFor(path.len + name.len + data.len);
    if (dev.journal_write_pos + n > dev.journal_half_sectors) {
        // Compacted but this record still does not fit: the snapshot is too large too
        if (!dev.journal_full and compact(dev, bfs) and dev.journal_write_pos + n > dev.journal_half_sectors)
            bfs.journal_snapshot_too_large = true;
        if (dev.journal_write_pos + n > dev.journal_half_sectors) {
            dev.journal_full = true;
            dev.journal_dropped += 1;
            return false;
        }
    }
    var c = Cursor{ .dev = dev, .half = dev.journal_active_half, .gen = dev.journal_generation, .pos = dev.journal_write_pos };
    if (!c.emit(op, path, name, data)) {
        dev.journal_dropped += 1;
        return false;
    }
    dev.journal_write_pos = c.pos;
    dev.wal_records_committed += 1;
    return true;
}
