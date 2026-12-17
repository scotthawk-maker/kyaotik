const std = @import("std");
const builtin = @import("builtin");
const Wyhash = std.hash.Wyhash;
const kaos_z = @import("kaos_z.zig");

pub const GHOST_AUTH_PADDR: u64 = 0x7E000000;
pub const GHOST_AUTH_MAGIC: u64 = 0x4B414F535F415554; // "KAOS_AUT"

pub const FLAG_ACTIVE: u32 = 1 << 0;
pub const FLAG_ROOT_CLEARED: u32 = 1 << 1;

var mock_test_record: GhostAuthRecord = .{};

pub fn getRecordPtr() *volatile GhostAuthRecord {
    if (builtin.is_test) {
        return &mock_test_record;
    } else {
        return @ptrFromInt(GHOST_AUTH_PADDR);
    }
}

pub const GhostAuthRecord = extern struct {
    pub const required_ring: kaos_z.PrivilegeRing = .Ring0;

    magic: u64 = GHOST_AUTH_MAGIC, // "KAOS_AUT"
    token_bytes: [64]u8 = [_]u8{0} ** 64,
    token_len: u32 = 0,
    flags: u32 = 0, // bit 0: active, bit 1: root_cleared
    checksum: u64 = 0,

    pub fn computeChecksum(self: *const GhostAuthRecord) u64 {
        return Wyhash.hash(0, &self.token_bytes);
    }

    pub fn isValid(self: *const GhostAuthRecord) bool {
        if (self.magic != GHOST_AUTH_MAGIC) return false;
        if ((self.flags & FLAG_ACTIVE) == 0) return false;
        if (self.token_len == 0 or self.token_len > 64) return false;
        return self.checksum == self.computeChecksum();
    }

    pub fn sealToken(token: []const u8) void {
        comptime kaos_z.enforceRingGate(.Ring0, required_ring);
        const record_ptr = getRecordPtr();
        var rec = GhostAuthRecord{
            .magic = GHOST_AUTH_MAGIC,
            .token_bytes = [_]u8{0} ** 64,
            .token_len = @intCast(@min(token.len, 64)),
            .flags = FLAG_ACTIVE,
            .checksum = 0,
        };
        @memcpy(rec.token_bytes[0..rec.token_len], token[0..rec.token_len]);
        rec.checksum = rec.computeChecksum();
        record_ptr.* = rec;
    }

    pub fn readPersistedRecord() ?GhostAuthRecord {
        comptime kaos_z.enforceRingGate(.Ring0, required_ring);
        const record_ptr = getRecordPtr();
        const rec = record_ptr.*;
        if (rec.isValid()) {
            return rec;
        }
        return null;
    }

    pub fn readPersisted() ?[64]u8 {
        if (readPersistedRecord()) |rec| {
            return rec.token_bytes;
        }
        return null;
    }

    pub fn revoke() void {
        comptime kaos_z.enforceRingGate(.Ring0, required_ring);
        const record_ptr = getRecordPtr();
        record_ptr.* = std.mem.zeroes(GhostAuthRecord);
    }
};
