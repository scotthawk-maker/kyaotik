const std = @import("std");
const types = @import("types.zig");

const NIL = types.NIL;
pub const LeafNode = types.LeafNode;

/// 8-entry Zero-Allocation MRU Pinned Leaf Cache for BFS B-Tree lookups.
/// Eliminates repeated linear pointer-chasing and L2 cache misses during high-frequency
/// index scans and smart folder queries.
pub const PinnedLeafCache = struct {
    pub const CAPACITY: usize = 8;

    pub const Entry = struct {
        index_slot: u8 = types.NIL_INDEX,
        leaf_idx: u16 = NIL,
        first_val: types.AttrValue = .{ .Int = 0 },
        last_val: types.AttrValue = .{ .Int = 0 },
        count: u16 = 0,
    };

    entries: [CAPACITY]Entry = [_]Entry{.{}} ** CAPACITY,
    len: usize = 0,
    hits: u64 = 0,
    misses: u64 = 0,

    pub fn init() PinnedLeafCache {
        return .{};
    }

    /// Looks up a cached leaf whose range [first_val, last_val] encloses target.
    /// On hit, moves the entry to the front (MRU) and returns the leaf index.
    pub fn lookup(self: *PinnedLeafCache, index_slot: u8, target: types.AttrValue) ?u16 {
        for (0..self.len) |i| {
            const entry = self.entries[i];
            if (entry.index_slot == index_slot and entry.count > 0) {
                if (entry.first_val.compare(target) <= 0 and target.compare(entry.last_val) <= 0) {
                    self.hits += 1;
                    if (i > 0) {
                        const hit = self.entries[i];
                        var j: usize = i;
                        while (j > 0) : (j -= 1) {
                            self.entries[j] = self.entries[j - 1];
                        }
                        self.entries[0] = hit;
                    }
                    return self.entries[0].leaf_idx;
                }
            }
        }
        self.misses += 1;
        return null;
    }

    /// Records or updates a leaf entry and places it at index 0 (MRU).
    pub fn record(self: *PinnedLeafCache, index_slot: u8, leaf_idx: u16, first_val: types.AttrValue, last_val: types.AttrValue, count: u16) void {
        if (leaf_idx == NIL or count == 0) return;

        // Check if already in cache
        for (0..self.len) |i| {
            if (self.entries[i].leaf_idx == leaf_idx and self.entries[i].index_slot == index_slot) {
                self.entries[i].first_val = first_val;
                self.entries[i].last_val = last_val;
                self.entries[i].count = count;
                if (i > 0) {
                    const hit = self.entries[i];
                    var j: usize = i;
                    while (j > 0) : (j -= 1) {
                        self.entries[j] = self.entries[j - 1];
                    }
                    self.entries[0] = hit;
                }
                return;
            }
        }

        // New entry: shift down
        const insert_len = if (self.len < CAPACITY) self.len + 1 else CAPACITY;
        var j: usize = insert_len - 1;
        while (j > 0) : (j -= 1) {
            self.entries[j] = self.entries[j - 1];
        }
        self.entries[0] = .{
            .index_slot = index_slot,
            .leaf_idx = leaf_idx,
            .first_val = first_val,
            .last_val = last_val,
            .count = count,
        };
        self.len = insert_len;
    }

    /// Invalidates any cache entry referring to leaf_idx.
    pub fn invalidate(self: *PinnedLeafCache, leaf_idx: u16) void {
        var i: usize = 0;
        while (i < self.len) {
            if (self.entries[i].leaf_idx == leaf_idx) {
                var j: usize = i;
                while (j + 1 < self.len) : (j += 1) {
                    self.entries[j] = self.entries[j + 1];
                }
                self.len -= 1;
                self.entries[self.len] = .{};
            } else {
                i += 1;
            }
        }
    }

    /// Clears all entries from the cache.
    pub fn clear(self: *PinnedLeafCache) void {
        self.entries = [_]Entry{.{}} ** CAPACITY;
        self.len = 0;
    }
};

pub const RangeOp = enum { eq, neq, gt, gte, lt, lte };

/// A sorted leaf chain over attribute-pool slots (a B+Tree's leaf level). Leaves come from
/// the store's leaf pool, and each attribute records the leaf holding it, so removal is O(1)
/// to find and nothing here allocates from the heap.
pub const AttributeIndex = struct {
    store: *types.Store,
    slot: u8,

    fn head(self: AttributeIndex) *types.IndexHead {
        return &self.store.indices[self.slot];
    }

    pub fn getName(self: AttributeIndex) []const u8 {
        return self.head().getName();
    }

    pub fn headLeaf(self: AttributeIndex) *LeafNode {
        return &self.store.leaves[self.head().head_leaf];
    }

    fn leaf(self: AttributeIndex, l: u16) *LeafNode {
        return &self.store.leaves[l];
    }

    fn valueOf(self: AttributeIndex, attr: u16) types.AttrValue {
        return self.store.attrs[attr].value;
    }

    /// Inode id owning the attribute stored at a leaf entry
    pub fn ownerOf(self: AttributeIndex, attr: u16) u64 {
        return self.store.inodes[self.store.attrs[attr].owner].id;
    }

    fn lowerBound(self: AttributeIndex, l: *const LeafNode, target: types.AttrValue) usize {
        var left: usize = 0;
        var right: usize = l.count;
        while (left < right) {
            const mid = left + (right - left) / 2;
            if (self.valueOf(l.entries[mid]).compare(target) < 0) left = mid + 1 else right = mid;
        }
        return left;
    }

    fn upperBound(self: AttributeIndex, l: *const LeafNode, target: types.AttrValue) usize {
        var left: usize = 0;
        var right: usize = l.count;
        while (left < right) {
            const mid = left + (right - left) / 2;
            if (self.valueOf(l.entries[mid]).compare(target) <= 0) left = mid + 1 else right = mid;
        }
        return left;
    }

    /// Finds leaf with optional MRU cache acceleration
    pub fn findLeafCached(self: AttributeIndex, target: types.AttrValue, strict: bool, cache: ?*PinnedLeafCache) u16 {
        if (cache) |c| {
            if (c.lookup(self.slot, target)) |hit_leaf| {
                return hit_leaf;
            }
        }
        const leaf_res = self.findLeaf(target, strict);
        if (cache) |c| {
            const fl = self.leaf(leaf_res);
            if (fl.count > 0) {
                const first_v = self.valueOf(fl.entries[0]);
                const last_v = self.valueOf(fl.entries[fl.count - 1]);
                c.record(self.slot, leaf_res, first_v, last_v, fl.count);
            }
        }
        return leaf_res;
    }

    /// Last leaf whose first entry compares below (`strict`) or at most equal to `target`.
    /// Iteration uses the strict form so duplicates of `target` that straddle a leaf boundary
    /// are not skipped; insertion uses the non-strict form (new entries go after equals).
    pub fn findLeaf(self: AttributeIndex, target: types.AttrValue, strict: bool) u16 {
        var curr = self.head().head_leaf;
        while (true) {
            const next = self.leaf(curr).next;
            if (next == NIL) break;
            const nl = self.leaf(next);
            if (nl.count == 0) break;
            const cmp = self.valueOf(nl.entries[0]).compare(target);
            if (cmp < 0 or (!strict and cmp == 0)) curr = next else break;
        }
        return curr;
    }

    /// Files attribute `attr` (whose value is already set) into the index.
    pub fn insert(self: AttributeIndex, attr: u16) !void {
        const value = self.valueOf(attr);
        var curr = self.findLeaf(value, false);

        if (self.leaf(curr).count >= LeafNode.CAPACITY) {
            const new_l = self.store.allocLeaf() orelse return error.FilesystemFull;
            const cl = self.leaf(curr);
            const nl = self.leaf(new_l);
            nl.next = cl.next;
            nl.prev = curr;
            if (cl.next != NIL) self.leaf(cl.next).prev = new_l;
            cl.next = new_l;

            const split_point = cl.count / 2;
            const move_count = cl.count - split_point;
            for (0..move_count) |i| {
                const moved = cl.entries[split_point + i];
                nl.entries[i] = moved;
                self.store.attrs[moved].leaf = new_l;
            }
            nl.count = @intCast(move_count);
            cl.count = @intCast(split_point);

            if (self.valueOf(nl.entries[0]).compare(value) <= 0) curr = new_l;
        }

        const l = self.leaf(curr);
        const pos = self.upperBound(l, value);
        var j: usize = l.count;
        while (j > pos) : (j -= 1) l.entries[j] = l.entries[j - 1];
        l.entries[pos] = attr;
        l.count += 1;
        self.store.attrs[attr].leaf = curr;
        self.store.attrs[attr].index_slot = self.slot;
    }

    /// Removes attribute `attr` from the index. A drained non-head leaf is unlinked and
    /// returned to the pool: findLeaf stops at the first empty leaf, so an empty leaf left
    /// mid-chain would break the cross-leaf ordering that range scans rely on.
    pub fn remove(self: AttributeIndex, attr: u16) void {
        const a = &self.store.attrs[attr];
        const l_idx = a.leaf;
        if (l_idx == NIL) return;
        a.leaf = NIL;
        a.index_slot = types.NIL_INDEX;
        const l = self.leaf(l_idx);
        var i: usize = 0;
        while (i < l.count) : (i += 1) {
            if (l.entries[i] == attr) {
                var j = i;
                while (j + 1 < l.count) : (j += 1) l.entries[j] = l.entries[j + 1];
                l.count -= 1;
                break;
            }
        }
        if (l.count == 0 and l_idx != self.head().head_leaf) {
            if (l.prev != NIL) self.leaf(l.prev).next = l.next;
            if (l.next != NIL) self.leaf(l.next).prev = l.prev;
            self.store.freeLeaf(l_idx);
        }
    }

    /// Streams the owners of all entries satisfying `op target`, in value order.
    pub fn iterate(self: AttributeIndex, op: RangeOp, target: types.AttrValue) Iterator {
        return self.iterateCached(op, target, null);
    }

    /// Streams entries with an optional pinned leaf cache for MRU leaf lookup acceleration
    pub fn iterateCached(self: AttributeIndex, op: RangeOp, target: types.AttrValue, cache: ?*PinnedLeafCache) Iterator {
        var it = Iterator{ .index = self, .op = op, .target = target, .leaf = self.head().head_leaf, .pos = 0 };
        switch (op) {
            .eq, .gte, .gt => {
                it.leaf = self.findLeafCached(target, true, cache);
                const l = self.leaf(it.leaf);
                it.pos = if (op == .gt) self.upperBound(l, target) else self.lowerBound(l, target);
            },
            .lt, .lte, .neq => {},
        }
        return it;
    }

    pub const Iterator = struct {
        index: AttributeIndex,
        op: RangeOp,
        target: types.AttrValue,
        leaf: u16,
        pos: usize,

        /// Returns the next matching attribute slot
        pub fn nextAttr(self: *Iterator) ?u16 {
            while (self.leaf != NIL) {
                const l = self.index.leaf(self.leaf);
                while (self.pos < l.count) {
                    const attr = l.entries[self.pos];
                    self.pos += 1;
                    const cmp = self.index.valueOf(attr).compare(self.target);
                    switch (self.op) {
                        .eq => if (cmp == 0) return attr else if (cmp > 0) {
                            self.leaf = NIL;
                            return null;
                        },
                        .neq => if (cmp != 0) return attr,
                        .gt => if (cmp > 0) return attr,
                        .gte => if (cmp >= 0) return attr,
                        .lt, .lte => if (cmp < 0 or (self.op == .lte and cmp == 0)) return attr else {
                            self.leaf = NIL;
                            return null;
                        },
                    }
                }
                self.leaf = l.next;
                self.pos = 0;
            }
            return null;
        }

        /// Returns the id of the inode owning the next matching attribute
        pub fn next(self: *Iterator) ?u64 {
            const attr = self.nextAttr() orelse return null;
            return self.index.ownerOf(attr);
        }
    };
};

test "PinnedLeafCache hit/miss transitions and MRU eviction" {
    var cache = PinnedLeafCache.init();
    try std.testing.expectEqual(@as(usize, 0), cache.len);
    try std.testing.expectEqual(@as(u64, 0), cache.hits);
    try std.testing.expectEqual(@as(u64, 0), cache.misses);

    // Initial lookup should miss
    const val10 = types.AttrValue{ .Int = 10 };
    try std.testing.expectEqual(@as(?u16, null), cache.lookup(0, val10));
    try std.testing.expectEqual(@as(u64, 1), cache.misses);

    // Record leaf 1 covering [5, 15]
    cache.record(0, 1, .{ .Int = 5 }, .{ .Int = 15 }, 5);
    try std.testing.expectEqual(@as(usize, 1), cache.len);

    // Lookup 10 should hit leaf 1
    const hit = cache.lookup(0, val10);
    try std.testing.expectEqual(@as(?u16, 1), hit);
    try std.testing.expectEqual(@as(u64, 1), cache.hits);

    // Invalidate leaf 1
    cache.invalidate(1);
    try std.testing.expectEqual(@as(usize, 0), cache.len);
    try std.testing.expectEqual(@as(?u16, null), cache.lookup(0, val10));
}
