const std = @import("std");

/// Direct-Mapped 64-Sector L1/L2 Fast-Path Cache co-designed by Reese & Qwen Coder
/// for Kyaotik WAL storage and BFS inode lookups.
/// Provides O(1) hit path with zero dynamic heap allocations and 64-byte alignment.
pub const SectorCache = struct {
    pub const CAPACITY: usize = 64;
    pub const MASK: usize = CAPACITY - 1;

    pub const Line = struct {
        lba: u64 = 0,
        valid: bool = false,
        dirty: bool = false,
        data: [512]u8 align(64) = [_]u8{0} ** 512,
    };

    lines: [CAPACITY]Line align(64) = [_]Line{.{}} ** CAPACITY,

    pub fn init() SectorCache {
        return .{};
    }

    pub fn lookup(self: *SectorCache, lba: u64) ?*Line {
        const index: usize = @intCast(lba & MASK);
        if (self.lines[index].valid and self.lines[index].lba == lba) {
            return &self.lines[index];
        }
        return null;
    }

    pub fn insert(self: *SectorCache, lba: u64, data: *const [512]u8) *Line {
        const index: usize = @intCast(lba & MASK);
        var line = &self.lines[index];
        line.lba = lba;
        @memcpy(&line.data, data);
        line.valid = true;
        line.dirty = false;
        return line;
    }

    pub fn markDirty(self: *SectorCache, lba: u64) void {
        const index: usize = @intCast(lba & MASK);
        if (self.lines[index].valid and self.lines[index].lba == lba) {
            self.lines[index].dirty = true;
        }
    }

    pub fn invalidate(self: *SectorCache, lba: u64) void {
        const index: usize = @intCast(lba & MASK);
        if (self.lines[index].valid and self.lines[index].lba == lba) {
            self.lines[index].valid = false;
            self.lines[index].dirty = false;
        }
    }
};
