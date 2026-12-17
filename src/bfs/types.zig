const std = @import("std");

pub const AttrType = enum(u8) {
    Int = 1, // u128 / i64 integer
    String = 2, // UTF-8 string (up to 64 bytes)
    Bytes = 3, // Raw binary data
    Vector = 4, // 16-dimensional f32 latent embedding vector (64 bytes)
};

pub const AttrValue = union(AttrType) {
    Int: u128,
    String: [64]u8,
    Bytes: [32]u8,
    Vector: [16]f32,

    pub fn makeString(str: []const u8) AttrValue {
        var buf: [64]u8 = [_]u8{0} ** 64;
        const len = @min(str.len, 64);
        @memcpy(buf[0..len], str[0..len]);
        return .{ .String = buf };
    }

    pub fn makeVector(vec: [16]f32) AttrValue {
        return .{ .Vector = vec };
    }

    pub fn getString(self: *const AttrValue) []const u8 {
        switch (self.*) {
            .String => {
                const s = &self.String;
                const len = std.mem.indexOfScalar(u8, s, 0) orelse s.len;
                return s[0..len];
            },
            else => return "",
        }
    }

    /// AVX2-accelerated cosine similarity between two 16-dim latent vectors
    pub fn cosineSimilarity(self: AttrValue, other: AttrValue) f32 {
        if (self != .Vector or other != .Vector) return 0.0;
        const v1 = self.Vector;
        const v2 = other.Vector;

        const Vec8 = @Vector(8, f32);
        const a0: Vec8 = v1[0..8].*;
        const a1: Vec8 = v1[8..16].*;
        const b0: Vec8 = v2[0..8].*;
        const b1: Vec8 = v2[8..16].*;

        const dot = @reduce(.Add, (a0 * b0) + (a1 * b1));
        const norm1 = @reduce(.Add, (a0 * a0) + (a1 * a1));
        const norm2 = @reduce(.Add, (b0 * b0) + (b1 * b1));

        if (norm1 <= 0.0 or norm2 <= 0.0) return 0.0;
        return dot / (@sqrt(norm1) * @sqrt(norm2));
    }

    pub fn serialize(self: *const AttrValue, buf: []u8) usize {
        if (buf.len < 1) return 0;
        switch (self.*) {
            .Int => |i| {
                if (buf.len < 17) return 0;
                buf[0] = @intFromEnum(AttrType.Int);
                std.mem.writeInt(u128, buf[1..17], i, .little);
                return 17;
            },
            .String => {
                buf[0] = @intFromEnum(AttrType.String);
                const str = self.getString();
                const len = @min(str.len, if (buf.len > 1) buf.len - 1 else 0);
                @memcpy(buf[1 .. 1 + len], str[0..len]);
                return 1 + len;
            },
            .Bytes => |b| {
                if (buf.len < 33) return 0;
                buf[0] = @intFromEnum(AttrType.Bytes);
                @memcpy(buf[1..33], &b);
                return 33;
            },
            .Vector => |v| {
                if (buf.len < 65) return 0;
                buf[0] = @intFromEnum(AttrType.Vector);
                const b_slice = std.mem.sliceAsBytes(&v);
                @memcpy(buf[1..65], b_slice);
                return 65;
            },
        }
    }

    pub fn deserialize(bytes: []const u8) ?AttrValue {
        if (bytes.len < 1) return null;
        const tag: AttrType = switch (bytes[0]) {
            1 => .Int,
            2 => .String,
            3 => .Bytes,
            4 => .Vector,
            else => return null,
        };
        switch (tag) {
            .Int => {
                if (bytes.len < 17) return null;
                const i = std.mem.readInt(u128, bytes[1..17], .little);
                return .{ .Int = i };
            },
            .String => {
                const str_bytes = bytes[1..];
                return AttrValue.makeString(str_bytes);
            },
            .Bytes => {
                if (bytes.len < 33) return null;
                var b: [32]u8 = undefined;
                @memcpy(&b, bytes[1..33]);
                return .{ .Bytes = b };
            },
            .Vector => {
                if (bytes.len < 65) return null;
                var v: [16]f32 = undefined;
                @memcpy(std.mem.sliceAsBytes(&v), bytes[1..65]);
                return .{ .Vector = v };
            },
        }
    }

    pub fn compare(self: AttrValue, other: AttrValue) i32 {
        const tag_self = @intFromEnum(self);
        const tag_other = @intFromEnum(other);
        if (tag_self < tag_other) return -1;
        if (tag_self > tag_other) return 1;

        switch (self) {
            .Int => |a| {
                const b = other.Int;
                if (a < b) return -1;
                if (a > b) return 1;
                return 0;
            },
            .String => {
                const s1 = self.getString();
                const s2 = other.getString();
                const cmp = std.mem.order(u8, s1, s2);
                return switch (cmp) {
                    .lt => -1,
                    .eq => 0,
                    .gt => 1,
                };
            },
            .Bytes => |b1| {
                const b2 = other.Bytes;
                const cmp = std.mem.order(u8, &b1, &b2);
                return switch (cmp) {
                    .lt => -1,
                    .eq => 0,
                    .gt => 1,
                };
            },
            .Vector => |v1| {
                const v2 = other.Vector;
                for (v1, v2) |a, b| {
                    if (a < b) return -1;
                    if (a > b) return 1;
                }
                return 0;
            },
        }
    }
};

/// An attribute record in the store's attribute pool, chained per inode through `next`.
pub const Attribute = struct {
    name_buf: [MAX_ATTR_NAME_LEN]u8 = [_]u8{0} ** MAX_ATTR_NAME_LEN,
    name_len: u8 = 0,
    /// Index slot this attribute is filed under, or NIL_INDEX when unindexed
    index_slot: u8 = NIL_INDEX,
    next: u16 = NIL,
    owner: u16 = NIL,
    /// Index leaf currently holding this attribute, or NIL
    leaf: u16 = NIL,
    value: AttrValue,

    pub fn getName(self: *const Attribute) []const u8 {
        return self.name_buf[0..self.name_len];
    }
};

pub const InodeType = enum(u8) {
    File = 1,
    Directory = 2,
    CharDevice = 3,
    SmartFolder = 4, // Live persistent B-tree query directory
};

/// Hard limits of the inode layout. The filesystem API rejects anything larger
/// instead of truncating it (truncation broke lookups and silently lost data).
pub const MAX_NAME_LEN: usize = 64;
pub const MAX_ATTR_NAME_LEN: usize = 32;
pub const MAX_DATA_LEN: usize = 16384;

// ============================================================================
// Fixed-capacity pools (Module 13). Every inode, attribute, index leaf and data
// block lives in one Store that is sized once and never grows, so the filesystem
// performs no heap allocation after init and a full pool is error.FilesystemFull.
// ============================================================================

pub const MAX_INODES: usize = 4096;
pub const MAX_ATTRS: usize = 12288;
pub const MAX_LEAVES: usize = 2048;
pub const MAX_INDICES: usize = 64;
pub const NIL: u16 = 0xFFFF;
pub const NIL_INDEX: u8 = 0xFF;
pub const HASH_BUCKETS: usize = 4096;

pub const DataClass = struct { size: usize, count: usize };
/// Size classes for file contents: 512 KB + 1 MB + 1 MB + 768 KB + 768 KB = 4 MB
pub const DATA_CLASSES = [_]DataClass{
    .{ .size = 64, .count = 8192 },
    .{ .size = 256, .count = 4096 },
    .{ .size = 1024, .count = 1024 },
    .{ .size = 4096, .count = 192 },
    .{ .size = 16384, .count = 48 },
};
pub const DATA_POOL_BYTES: usize = blk: {
    var total: usize = 0;
    for (DATA_CLASSES) |c| total += c.size * c.count;
    break :blk total;
};
const DATA_OFFSETS: [DATA_CLASSES.len]usize = blk: {
    var offs: [DATA_CLASSES.len]usize = undefined;
    var total: usize = 0;
    for (DATA_CLASSES, 0..) |c, i| {
        offs[i] = total;
        total += c.size * c.count;
    }
    break :blk offs;
};

comptime {
    if (MAX_INODES >= NIL or MAX_ATTRS >= NIL or MAX_LEAVES >= NIL or MAX_INDICES >= NIL_INDEX) @compileError("pool index overflow");
    if (DATA_CLASSES[DATA_CLASSES.len - 1].size != MAX_DATA_LEN) @compileError("largest data class must hold MAX_DATA_LEN");
    for (DATA_CLASSES) |c| {
        if (c.count >= NIL) @compileError("data class too large");
    }
}

pub const Inode = struct {
    /// slot + 1 + reuse_count * MAX_INODES: a stale id never resolves to a reused slot
    id: u64,
    parent_id: ?u64 = null,
    store: *Store,
    name_buf: [MAX_NAME_LEN]u8 = [_]u8{0} ** MAX_NAME_LEN,
    name_len: u8 = 0,
    node_type: InodeType,
    in_use: bool = false,
    data_class: u8 = 0,
    data_len: u16 = 0,
    data_block: u16 = NIL,
    first_attr: u16 = NIL,
    first_child: u16 = NIL,
    last_child: u16 = NIL,
    next_sibling: u16 = NIL,
    prev_sibling: u16 = NIL,
    child_count: u16 = 0,
    next_in_bucket: u16 = NIL,
    next_same_name: u16 = NIL,

    pub fn slot(self: *const Inode) u16 {
        return @intCast((self.id - 1) % MAX_INODES);
    }

    pub fn getName(self: *const Inode) []const u8 {
        return self.name_buf[0..@min(self.name_len, self.name_buf.len)];
    }

    pub fn getData(self: *const Inode) []const u8 {
        if (self.data_block == NIL) return "";
        return self.store.blockSlice(self.data_class, self.data_block)[0..self.data_len];
    }

    pub fn isSmartFolder(self: *const Inode) bool {
        return self.node_type == .SmartFolder;
    }

    pub fn getQueryExpr(self: *const Inode) []const u8 {
        if (self.node_type == .SmartFolder) {
            return self.getData();
        }
        return "";
    }

    pub fn findAttr(self: *const Inode, name: []const u8) ?*Attribute {
        var it = self.attrIterator();
        while (it.next()) |attr| {
            if (std.mem.eql(u8, attr.getName(), name)) return attr;
        }
        return null;
    }

    pub fn getAttribute(self: *const Inode, name: []const u8) ?AttrValue {
        const attr = self.findAttr(name) orelse return null;
        return attr.value;
    }

    pub fn attrIterator(self: *const Inode) AttrIterator {
        return .{ .store = self.store, .cur = self.first_attr };
    }

    pub fn attrCount(self: *const Inode) usize {
        var n: usize = 0;
        var it = self.attrIterator();
        while (it.next()) |_| n += 1;
        return n;
    }
};

pub const AttrIterator = struct {
    store: *Store,
    cur: u16,

    pub fn next(self: *AttrIterator) ?*Attribute {
        if (self.cur == NIL) return null;
        const attr = &self.store.attrs[self.cur];
        self.cur = attr.next;
        return attr;
    }
};

/// Leaf of an attribute index: attribute-pool slots kept sorted by attribute value.
pub const LeafNode = struct {
    pub const CAPACITY: usize = 32;
    entries: [CAPACITY]u16 = undefined,
    count: u8 = 0,
    next: u16 = NIL,
    prev: u16 = NIL,
};

pub const IndexHead = struct {
    name_buf: [MAX_ATTR_NAME_LEN]u8 = undefined,
    name_len: u8 = 0,
    head_leaf: u16 = NIL,

    pub fn getName(self: *const IndexHead) []const u8 {
        return self.name_buf[0..self.name_len];
    }
};

/// Per-pool usage, for telemetry.
pub const PoolStats = struct {
    inodes_used: usize,
    inodes_max: usize,
    attrs_used: usize,
    attrs_max: usize,
    leaves_used: usize,
    leaves_max: usize,
    indices_used: usize,
    indices_max: usize,
    data_bytes_used: usize,
    data_bytes_max: usize,
    data_blocks_used: [DATA_CLASSES.len]usize,
};

/// A free list over a fixed array: never-used slots are handed out from a high-water mark
/// (so a fresh store needs no initialization pass), freed slots are reused LIFO.
const FreeList = struct {
    hwm: u16 = 0,
    head: u16 = NIL,
    used: u16 = 0,
};

pub const Store = struct {
    inodes: [MAX_INODES]Inode,
    attrs: [MAX_ATTRS]Attribute,
    leaves: [MAX_LEAVES]LeafNode,
    indices: [MAX_INDICES]IndexHead,
    index_count: u8,
    data: [DATA_POOL_BYTES]u8,
    inode_fl: FreeList,
    attr_fl: FreeList,
    leaf_fl: FreeList,
    data_fl: [DATA_CLASSES.len]FreeList,
    child_buckets: [HASH_BUCKETS]u16,
    name_buckets: [HASH_BUCKETS]u16,

    /// Resets bookkeeping only; the large arrays are populated lazily.
    pub fn init(self: *Store) void {
        self.index_count = 0;
        self.inode_fl = .{};
        self.attr_fl = .{};
        self.leaf_fl = .{};
        for (&self.data_fl) |*fl| fl.* = .{};
        @memset(&self.child_buckets, NIL);
        @memset(&self.name_buckets, NIL);
    }

    // --- inodes ---

    pub fn allocInode(self: *Store) ?u16 {
        const fl = &self.inode_fl;
        var s: u16 = undefined;
        var id: u64 = undefined;
        if (fl.head != NIL) {
            s = fl.head;
            fl.head = self.inodes[s].next_sibling;
            id = self.inodes[s].id + MAX_INODES;
        } else if (fl.hwm < MAX_INODES) {
            s = fl.hwm;
            fl.hwm += 1;
            id = @as(u64, s) + 1;
        } else return null;
        fl.used += 1;
        self.inodes[s] = .{ .id = id, .store = self, .node_type = .File, .in_use = true };
        return s;
    }

    pub fn freeInode(self: *Store, s: u16) void {
        const in = &self.inodes[s];
        in.in_use = false;
        in.next_sibling = self.inode_fl.head;
        self.inode_fl.head = s;
        self.inode_fl.used -= 1;
    }

    pub fn getInode(self: *Store, id: u64) ?*Inode {
        if (id == 0) return null;
        const s = (id - 1) % MAX_INODES;
        if (s >= self.inode_fl.hwm) return null;
        const in = &self.inodes[s];
        if (!in.in_use or in.id != id) return null;
        return in;
    }

    // --- attributes ---

    pub fn allocAttr(self: *Store) ?u16 {
        const fl = &self.attr_fl;
        var s: u16 = undefined;
        if (fl.head != NIL) {
            s = fl.head;
            fl.head = self.attrs[s].next;
        } else if (fl.hwm < MAX_ATTRS) {
            s = fl.hwm;
            fl.hwm += 1;
        } else return null;
        fl.used += 1;
        return s;
    }

    pub fn freeAttr(self: *Store, s: u16) void {
        self.attrs[s].next = self.attr_fl.head;
        self.attr_fl.head = s;
        self.attr_fl.used -= 1;
    }

    // --- index leaves ---

    pub fn allocLeaf(self: *Store) ?u16 {
        const fl = &self.leaf_fl;
        var s: u16 = undefined;
        if (fl.head != NIL) {
            s = fl.head;
            fl.head = self.leaves[s].next;
        } else if (fl.hwm < MAX_LEAVES) {
            s = fl.hwm;
            fl.hwm += 1;
        } else return null;
        fl.used += 1;
        self.leaves[s] = .{};
        return s;
    }

    pub fn freeLeaf(self: *Store, s: u16) void {
        self.leaves[s].next = self.leaf_fl.head;
        self.leaf_fl.head = s;
        self.leaf_fl.used -= 1;
    }

    pub fn hasFreeLeaf(self: *const Store) bool {
        return self.leaf_fl.head != NIL or self.leaf_fl.hwm < MAX_LEAVES;
    }

    // --- data blocks ---

    pub fn blockSlice(self: *Store, class: u8, block: u16) []u8 {
        const c = DATA_CLASSES[class];
        return self.data[DATA_OFFSETS[class] + @as(usize, block) * c.size ..][0..c.size];
    }

    fn allocBlock(self: *Store, class: u8) ?u16 {
        const fl = &self.data_fl[class];
        var b: u16 = undefined;
        if (fl.head != NIL) {
            b = fl.head;
            fl.head = std.mem.readInt(u16, self.blockSlice(class, b)[0..2], .little);
        } else if (fl.hwm < DATA_CLASSES[class].count) {
            b = fl.hwm;
            fl.hwm += 1;
        } else return null;
        fl.used += 1;
        return b;
    }

    fn freeBlock(self: *Store, class: u8, b: u16) void {
        const fl = &self.data_fl[class];
        std.mem.writeInt(u16, self.blockSlice(class, b)[0..2], fl.head, .little);
        fl.head = b;
        fl.used -= 1;
    }

    /// Replaces an inode's contents. On error.FilesystemFull the old contents are kept.
    pub fn setData(self: *Store, in: *Inode, bytes: []const u8) !void {
        if (bytes.len > MAX_DATA_LEN) return error.FileTooLarge;
        if (bytes.len == 0) {
            self.releaseData(in);
            return;
        }
        var class: u8 = 0;
        while (DATA_CLASSES[class].size < bytes.len) class += 1;

        if (in.data_block != NIL and in.data_class == class) {
            // Same class: overwrite in place (copyForwards tolerates overlapping sources)
            std.mem.copyForwards(u8, self.blockSlice(class, in.data_block), bytes);
        } else {
            const b = self.allocBlock(class) orelse return error.FilesystemFull;
            @memcpy(self.blockSlice(class, b)[0..bytes.len], bytes);
            self.releaseData(in);
            in.data_class = class;
            in.data_block = b;
        }
        in.data_len = @intCast(bytes.len);
    }

    pub fn releaseData(self: *Store, in: *Inode) void {
        if (in.data_block != NIL) self.freeBlock(in.data_class, in.data_block);
        in.data_block = NIL;
        in.data_len = 0;
    }

    pub fn stats(self: *const Store) PoolStats {
        var st = PoolStats{
            .inodes_used = self.inode_fl.used,
            .inodes_max = MAX_INODES,
            .attrs_used = self.attr_fl.used,
            .attrs_max = MAX_ATTRS,
            .leaves_used = self.leaf_fl.used,
            .leaves_max = MAX_LEAVES,
            .indices_used = self.index_count,
            .indices_max = MAX_INDICES,
            .data_bytes_used = 0,
            .data_bytes_max = DATA_POOL_BYTES,
            .data_blocks_used = undefined,
        };
        for (DATA_CLASSES, 0..) |c, i| {
            st.data_blocks_used[i] = self.data_fl[i].used;
            st.data_bytes_used += self.data_fl[i].used * c.size;
        }
        return st;
    }
};
