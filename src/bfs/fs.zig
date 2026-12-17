const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const btree = @import("btree.zig");
const query_mod = @import("query.zig");
const storage_mod = @import("../kernel/storage.zig");
const journal = @import("journal.zig");

const NIL = types.NIL;

/// The kernel's filesystem pools live in static memory (zero-initialized, so they cost no
/// image bytes); hosted builds and tests allocate one Store per instance instead.
const use_static_store = builtin.os.tag == .uefi or builtin.os.tag == .freestanding;
var static_store: types.Store = undefined;
var static_store_taken: bool = false;

/// KaOS-BFS: a zero-heap filesystem. All inodes, attributes, index leaves and file data
/// come from one fixed-capacity Store; directories, hash chains and free lists are intrusive
/// links inside it. After init nothing allocates, and a full pool returns error.FilesystemFull.
pub const KaosBfs = struct {
    allocator: std.mem.Allocator,
    store: *types.Store,
    root_inode_id: u64 = 1,
    storage_dev: ?*storage_mod.BlockDevice = null,
    wal_replaying: bool = false,
    /// Set by journal.append: the last failed compaction could not fit the snapshot in a half.
    journal_snapshot_too_large: bool = false,
    /// Records this store failed to journal (append dropped or path unkeyable). Unlike the
    /// device's journal_dropped it excludes compaction skips; persistMark/commitSince use it.
    append_drops: u64 = 0,
    /// Kernel-only: lets agent-token enrollment write /kos/auth (replay always may).
    allow_reserved: bool = false,

    /// Deepest directory level the journal can key (pathOf's limit).
    pub const MAX_DEPTH: usize = 64;

    pub fn init(allocator: std.mem.Allocator) !KaosBfs {
        const store: *types.Store = if (use_static_store and !static_store_taken) blk: {
            static_store_taken = true;
            break :blk &static_store;
        } else try allocator.create(types.Store);
        store.init();

        var fs = KaosBfs{ .allocator = allocator, .store = store };
        errdefer fs.deinit();

        // Initialize standard indices for BeOS-style live queries
        try fs.createIndex("balance");
        try fs.createIndex("nonce");
        try fs.createIndex("token");
        try fs.createIndex("speed_mbps");
        try fs.createIndex("class");
        try fs.createIndex("desk");
        try fs.createIndex("agent");
        try fs.createIndex("status");
        try fs.createIndex("pnl_cents");

        // Bootstrap Root Directory Structure
        const root_slot = store.allocInode() orelse return error.FilesystemFull;
        const root = &store.inodes[root_slot];
        root.node_type = .Directory;
        root.name_buf[0] = '/';
        root.name_len = 1;
        fs.root_inode_id = root.id;
        fs.linkName(root_slot);

        const kos = try fs.createDirInternal(root.id, "kos");
        const kos_id = kos.id;
        _ = try fs.createDirInternal(kos_id, "state");
        _ = try fs.createDirInternal(kos_id, "ledger");
        _ = try fs.createDirInternal(kos_id, "dev");
        _ = try fs.createDirInternal(kos_id, "policies");
        _ = try fs.createDirInternal(kos_id, "views");

        return fs;
    }

    pub fn deinit(self: *KaosBfs) void {
        if (use_static_store and self.store == &static_store) {
            static_store_taken = false;
        } else {
            self.allocator.destroy(self.store);
        }
    }

    pub fn getInode(self: *KaosBfs, id: u64) ?*types.Inode {
        return self.store.getInode(id);
    }

    pub fn inodeCount(self: *const KaosBfs) usize {
        return self.store.inode_fl.used;
    }

    pub fn stats(self: *const KaosBfs) types.PoolStats {
        return self.store.stats();
    }

    /// Validates a single path component: non-empty, at most MAX_NAME_LEN bytes, no '/'.
    /// Longer names used to be truncated on store while lookups hashed the full name, so the
    /// file could never be found again.
    /// New names must also be printable: no control bytes, quote or backslash (they broke JSON
    /// listings), and not "." or "..". Journal replay keeps the old rule so existing disks load.
    fn validateName(self: *const KaosBfs, name: []const u8) !void {
        if (name.len == 0 or name.len > types.MAX_NAME_LEN) return error.InvalidName;
        if (std.mem.indexOfScalar(u8, name, '/') != null) return error.InvalidName;
        if (self.wal_replaying) return;
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return error.InvalidName;
        for (name) |c| if (c < 0x20 or c == 0x7f or c == '"' or c == '\\') return error.InvalidName;
    }

    /// Refuses a new entry under `parent_id` when the journal could not key it (too deep or
    /// too long), instead of keeping it in RAM and dropping its record. `extra` is the length a
    /// new directory adds, since its own path keys its children. Replay keeps old entries.
    fn checkJournalable(self: *KaosBfs, parent_id: u64, extra: usize) !void {
        if (self.wal_replaying) return;
        var buf: [journal.MAX_PATH_LEN]u8 = undefined;
        const p = self.pathOf(parent_id, &buf) orelse return error.PathTooLong;
        if (p.len + extra > journal.MAX_PATH_LEN) return error.PathTooLong;
        // The new inode sits one level below the parent; pathOf keys at most MAX_DEPTH levels
        const parent_depth = if (p.len == 1) 0 else std.mem.count(u8, p, "/");
        if (parent_depth >= MAX_DEPTH) return error.PathTooDeep;
    }

    /// True when inode `id` is /kos/auth or below it, judged on the real parent chain (so a
    /// smart-folder alias or a "//kos/auth" spelling resolves to the same answer).
    pub fn isReserved(self: *KaosBfs, id: u64) bool {
        var cur = id;
        while (cur != self.root_inode_id) {
            const n = self.getInode(cur) orelse return false;
            const pid = n.parent_id orelse return false;
            if (self.isReservedEntry(pid, n.getName())) return true;
            cur = pid;
        }
        return false;
    }

    /// True for the entry `name` directly under `parent_id` when that is /kos/auth.
    fn isReservedEntry(self: *KaosBfs, parent_id: u64, name: []const u8) bool {
        if (!std.mem.eql(u8, name, "auth")) return false;
        const p = self.getInode(parent_id) orelse return false;
        return p.parent_id == self.root_inode_id and std.mem.eql(u8, p.getName(), "kos");
    }

    /// Refuses a mutation of /kos/auth or anything under it unless kernel code opted in.
    fn guardEntry(self: *KaosBfs, parent_id: u64, name: []const u8) !void {
        if (self.allow_reserved or self.wal_replaying) return;
        if (self.isReservedEntry(parent_id, name) or self.isReserved(parent_id)) return error.ReservedPath;
    }

    fn guardInode(self: *KaosBfs, id: u64) !void {
        if (self.allow_reserved or self.wal_replaying) return;
        if (self.isReserved(id)) return error.ReservedPath;
    }

    // ------------------------------------------------------------------
    // Attribute indices
    // ------------------------------------------------------------------

    /// Creates an attribute index (the name is copied). Idempotent.
    pub fn createIndex(self: *KaosBfs, attr_name: []const u8) !void {
        if (attr_name.len == 0 or attr_name.len > types.MAX_ATTR_NAME_LEN) return error.AttributeNameTooLong;
        if (self.getIndex(attr_name) != null) return;
        const st = self.store;
        if (st.index_count >= types.MAX_INDICES) return error.FilesystemFull;
        const leaf = st.allocLeaf() orelse return error.FilesystemFull;
        const head = &st.indices[st.index_count];
        head.* = .{ .name_len = @intCast(attr_name.len), .head_leaf = leaf };
        @memcpy(head.name_buf[0..attr_name.len], attr_name);
        st.index_count += 1;
    }

    pub fn getIndex(self: *KaosBfs, attr_name: []const u8) ?btree.AttributeIndex {
        for (self.store.indices[0..self.store.index_count], 0..) |*head, i| {
            if (std.mem.eql(u8, head.getName(), attr_name)) return .{ .store = self.store, .slot = @intCast(i) };
        }
        return null;
    }

    pub fn hasIndex(self: *KaosBfs, attr_name: []const u8) bool {
        return self.getIndex(attr_name) != null;
    }

    // ------------------------------------------------------------------
    // Intrusive directory links and hash chains
    // ------------------------------------------------------------------

    fn childBucket(parent_id: u64, name: []const u8) usize {
        return @intCast(std.hash.Wyhash.hash(parent_id, name) % types.HASH_BUCKETS);
    }

    fn nameBucket(name: []const u8) usize {
        return @intCast(std.hash.Wyhash.hash(0, name) % types.HASH_BUCKETS);
    }

    fn linkName(self: *KaosBfs, s: u16) void {
        const b = nameBucket(self.store.inodes[s].getName());
        self.store.inodes[s].next_same_name = self.store.name_buckets[b];
        self.store.name_buckets[b] = s;
    }

    fn unlinkFromChain(self: *KaosBfs, heads: []u16, b: usize, s: u16, comptime field: []const u8) void {
        const inodes = &self.store.inodes;
        var cur = &heads[b];
        while (cur.* != NIL) {
            if (cur.* == s) {
                cur.* = @field(inodes[s], field);
                return;
            }
            cur = &@field(inodes[cur.*], field);
        }
    }

    /// Links slot `s` (name already set) under `parent`: appended to the sibling list, so
    /// listings keep creation order, and pushed on the child and name hash chains.
    fn linkChild(self: *KaosBfs, parent: *types.Inode, s: u16) void {
        const st = self.store;
        const child = &st.inodes[s];
        child.parent_id = parent.id;
        child.prev_sibling = parent.last_child;
        child.next_sibling = NIL;
        if (parent.last_child != NIL) st.inodes[parent.last_child].next_sibling = s else parent.first_child = s;
        parent.last_child = s;
        parent.child_count += 1;

        const b = childBucket(parent.id, child.getName());
        child.next_in_bucket = st.child_buckets[b];
        st.child_buckets[b] = s;
        self.linkName(s);
    }

    fn unlinkChild(self: *KaosBfs, parent: *types.Inode, s: u16) void {
        const st = self.store;
        const child = &st.inodes[s];
        if (child.prev_sibling != NIL) st.inodes[child.prev_sibling].next_sibling = child.next_sibling else parent.first_child = child.next_sibling;
        if (child.next_sibling != NIL) st.inodes[child.next_sibling].prev_sibling = child.prev_sibling else parent.last_child = child.prev_sibling;
        parent.child_count -= 1;
        self.unlinkFromChain(&st.child_buckets, childBucket(parent.id, child.getName()), s, "next_in_bucket");
        self.unlinkFromChain(&st.name_buckets, nameBucket(child.getName()), s, "next_same_name");
    }

    /// Allocates and links a new inode. Contents are set before linking so a full data pool
    /// leaves nothing behind.
    fn newInode(self: *KaosBfs, parent: *types.Inode, name: []const u8, node_type: types.InodeType, data: []const u8) !*types.Inode {
        const st = self.store;
        const s = st.allocInode() orelse return error.FilesystemFull;
        const in = &st.inodes[s];
        in.node_type = node_type;
        @memcpy(in.name_buf[0..name.len], name);
        in.name_len = @intCast(name.len);
        st.setData(in, data) catch |err| {
            st.freeInode(s);
            return err;
        };
        self.linkChild(parent, s);
        return in;
    }

    fn createDirInternal(self: *KaosBfs, parent_id: u64, name: []const u8) !*types.Inode {
        const parent = self.getInode(parent_id) orelse return error.DirectoryNotFound;
        try self.checkJournalable(parent_id, 1 + name.len);
        const in = try self.newInode(parent, name, .Directory, "");
        self.journalEntry(.mkdir, parent_id, name, "");
        return in;
    }

    // ------------------------------------------------------------------
    // Journal hooks
    // ------------------------------------------------------------------

    /// Canonical absolute path of an inode ("/" for the root) written into `buf`, or null
    /// if it does not fit or the inode is detached.
    pub fn pathOf(self: *KaosBfs, inode_id: u64, buf: []u8) ?[]const u8 {
        if (inode_id == self.root_inode_id) {
            if (buf.len == 0) return null;
            buf[0] = '/';
            return buf[0..1];
        }
        var ids: [MAX_DEPTH]u64 = undefined;
        var depth: usize = 0;
        var cur = inode_id;
        while (cur != self.root_inode_id) {
            if (depth == ids.len) return null;
            ids[depth] = cur;
            depth += 1;
            const node = self.getInode(cur) orelse return null;
            cur = node.parent_id orelse return null;
        }
        var len: usize = 0;
        while (depth > 0) {
            depth -= 1;
            const name = self.getInode(ids[depth]).?.getName();
            if (len + 1 + name.len > buf.len) return null;
            buf[len] = '/';
            @memcpy(buf[len + 1 ..][0..name.len], name);
            len += 1 + name.len;
        }
        return buf[0..len];
    }

    /// Returns true if `inode` is a non-directory entry inside the `/kos/secrets/` write-only vault.
    pub fn isWriteOnlySecret(self: *KaosBfs, inode: *const types.Inode) bool {
        if (inode.node_type == .Directory) return false;
        var pbuf: [256]u8 = undefined;
        const p = self.pathOf(inode.id, &pbuf) orelse return true;
        return std.mem.startsWith(u8, p, "/kos/secrets/");
    }

    fn journalEnabled(self: *const KaosBfs) ?*storage_mod.BlockDevice {
        if (self.wal_replaying) return null;
        return self.storage_dev;
    }

    /// Journals a directory-entry mutation, keyed by the parent's canonical path.
    fn journalEntry(self: *KaosBfs, op: journal.Op, parent_id: u64, name: []const u8, data: []const u8) void {
        const sdev = self.journalEnabled() orelse return;
        var buf: [journal.MAX_PATH_LEN]u8 = undefined;
        const parent = self.pathOf(parent_id, &buf) orelse {
            sdev.journal_dropped += 1;
            self.append_drops += 1;
            return;
        };
        if (journal.isVolatileEntry(parent, name)) return;
        if (!journal.append(sdev, self, op, parent, name, data)) self.append_drops += 1;
    }

    fn journalAttr(self: *KaosBfs, inode_id: u64, attr_name: []const u8, val: types.AttrValue) void {
        const sdev = self.journalEnabled() orelse return;
        var buf: [journal.MAX_PATH_LEN]u8 = undefined;
        const path = self.pathOf(inode_id, &buf) orelse {
            sdev.journal_dropped += 1;
            self.append_drops += 1;
            return;
        };
        if (journal.isVolatile(path)) return;
        var vb: [80]u8 = undefined;
        const n = val.serialize(&vb);
        if (!journal.append(sdev, self, .set_attr, path, attr_name, vb[0..n])) self.append_drops += 1;
    }

    /// Journals an attribute removal (Epoch 76c: removals were RAM-only, so a removed attribute
    /// came back from the journal on every reboot until the next compaction).
    fn journalRemoveAttr(self: *KaosBfs, inode_id: u64, attr_name: []const u8) void {
        const sdev = self.journalEnabled() orelse return;
        var buf: [journal.MAX_PATH_LEN]u8 = undefined;
        const path = self.pathOf(inode_id, &buf) orelse {
            sdev.journal_dropped += 1;
            self.append_drops += 1;
            return;
        };
        if (journal.isVolatile(path)) return;
        if (!journal.append(sdev, self, .remove_attr, path, attr_name, "")) self.append_drops += 1;
    }

    // ------------------------------------------------------------------
    // Namespace operations
    // ------------------------------------------------------------------

    pub fn ensurePath(self: *KaosBfs, path: []const u8) !*types.Inode {
        var current_id: u64 = self.root_inode_id;
        var tokenizer = std.mem.tokenizeScalar(u8, path, '/');
        var depth: usize = 0;
        while (tokenizer.next()) |segment| {
            depth += 1;
            if (self.lookupChild(current_id, segment)) |child| {
                if (child.node_type != .Directory) return error.NotADirectory;
                current_id = child.id;
            } else {
                try self.validateName(segment);
                if (depth > MAX_DEPTH and !self.wal_replaying) return error.PathTooDeep;
                try self.guardEntry(current_id, segment);
                const new_dir = try self.createDirInternal(current_id, segment);
                current_id = new_dir.id;
            }
        }
        return self.getInode(current_id) orelse error.DirectoryNotFound;
    }

    pub fn createDirectory(self: *KaosBfs, dir_path: []const u8, name: []const u8) !*types.Inode {
        const parent = self.lookup(dir_path) orelse return error.DirectoryNotFound;
        if (parent.node_type != .Directory) return error.NotADirectory;
        try self.validateName(name);
        if (self.lookupChild(parent.id, name)) |existing| {
            return existing;
        }
        try self.guardEntry(parent.id, name);
        return try self.createDirInternal(parent.id, name);
    }

    /// Creates a file, or replaces an existing entry's contents.
    pub fn createFile(self: *KaosBfs, dir_path: []const u8, name: []const u8, data: []const u8) !*types.Inode {
        try self.validateName(name);
        if (data.len > types.MAX_DATA_LEN) return error.FileTooLarge;
        const parent = if (self.lookup(dir_path)) |p| p else self.ensurePath(dir_path) catch |e| switch (e) {
            error.PathTooDeep, error.PathTooLong, error.InvalidName => return e,
            else => return error.DirectoryNotFound,
        };
        if (parent.node_type != .Directory) return error.NotADirectory;
        const parent_id = parent.id;

        try self.guardEntry(parent_id, name);
        if (self.lookupChild(parent_id, name)) |existing| {
            try self.writeData(existing, data);
            return existing;
        }

        try self.checkJournalable(parent_id, 1 + name.len);
        const in = try self.newInode(parent, name, .File, data);
        self.journalEntry(.set_data, parent_id, name, data);
        return in;
    }

    /// Replaces the contents of an existing inode and journals the change. Rewriting
    /// identical contents (e.g. boot-time registration) is a no-op.
    /// Only regular files: a write must never replace a smart folder's query or a
    /// directory's or device's contents.
    pub fn writeData(self: *KaosBfs, inode: *types.Inode, data: []const u8) !void {
        if (inode.node_type != .File) return error.NotAFile;
        try self.guardInode(inode.id);
        return self.replaceData(inode, data);
    }

    fn replaceData(self: *KaosBfs, inode: *types.Inode, data: []const u8) !void {
        if (data.len > types.MAX_DATA_LEN) return error.FileTooLarge;
        if (std.mem.eql(u8, inode.getData(), data)) return;
        try self.store.setData(inode, data);
        const op: journal.Op = if (inode.node_type == .SmartFolder) .smart_folder else .set_data;
        if (inode.parent_id) |pid| self.journalEntry(op, pid, inode.getName(), data);
    }

    pub fn attachStorage(self: *KaosBfs, sdev: *storage_mod.BlockDevice) void {
        self.storage_dev = sdev;
    }

    /// Makes all journaled mutations so far durable (Epoch 76f). No-op without attached storage.
    pub fn commitBarrier(self: *KaosBfs) void {
        if (self.storage_dev) |sdev| _ = journal.commitBarrier(sdev);
    }

    /// Journal-drop counter to pass to `commitSince` after a batch of mutations.
    pub fn persistMark(self: *const KaosBfs) u64 {
        return self.append_drops;
    }

    /// Reports whether every mutation since `mark` was journaled, then makes them durable.
    /// The mutations stay in RAM either way. RAM-only stores (no storage) always succeed.
    pub fn commitSince(self: *KaosBfs, mark: u64) !void {
        const sdev = self.storage_dev orelse return;
        if (!journal.isReady(sdev)) return error.JournalFull;
        if (self.append_drops != mark) {
            // The flag is only current while the journal is still full (format and unlink reset it)
            return if (self.journal_snapshot_too_large and sdev.journal_full) error.JournalSnapshotTooLarge else error.JournalFull;
        }
        if (!journal.commitBarrier(sdev)) return error.BarrierFailed;
    }

    pub fn createSmartFolder(self: *KaosBfs, dir_path: []const u8, name: []const u8, query_expr: []const u8) !*types.Inode {
        try self.validateName(name);
        if (query_expr.len > types.MAX_DATA_LEN) return error.FileTooLarge;
        const parent = self.lookup(dir_path) orelse return error.DirectoryNotFound;
        // Children registered under a smart folder are unreachable (its lookups run the query)
        if (parent.node_type != .Directory) return error.NotADirectory;
        const parent_id = parent.id;
        try self.guardEntry(parent_id, name);

        if (self.lookupChild(parent_id, name)) |existing| {
            if (existing.node_type != .SmartFolder) return error.NotASmartFolder;
            try self.replaceData(existing, query_expr);
            return existing;
        }

        try self.checkJournalable(parent_id, 1 + name.len);
        const in = try self.newInode(parent, name, .SmartFolder, query_expr);
        self.journalEntry(.smart_folder, parent_id, name, query_expr);
        return in;
    }

    pub fn unlinkFile(self: *KaosBfs, dir_path: []const u8, name: []const u8) !void {
        const parent = self.lookup(dir_path) orelse return error.DirectoryNotFound;
        // A smart folder "child" is a query match that lives in some other directory;
        // unlinking through it would free the inode but leave that directory's entry dangling.
        if (parent.node_type != .Directory) return error.NotADirectory;
        const inode = self.lookupChild(parent.id, name) orelse return error.FileNotFound;
        try self.guardEntry(parent.id, name);
        // Removing a directory would orphan its children, so only empty ones may be unlinked
        if (inode.child_count > 0) return error.DirectoryNotEmpty;

        // Callers may pass the inode's own name buffer (reapSubagents does), which is
        // released below; keep a copy for the journal record.
        var name_buf: [types.MAX_NAME_LEN]u8 = undefined;
        const name_copy = name_buf[0..inode.name_len];
        @memcpy(name_copy, inode.getName());

        const st = self.store;
        var a = inode.first_attr;
        while (a != NIL) {
            const attr = &st.attrs[a];
            const next = attr.next;
            if (attr.index_slot != types.NIL_INDEX) {
                (btree.AttributeIndex{ .store = st, .slot = attr.index_slot }).remove(a);
            }
            st.freeAttr(a);
            a = next;
        }
        inode.first_attr = NIL;
        st.releaseData(inode);
        self.unlinkChild(parent, inode.slot());
        st.freeInode(inode.slot());

        // Journal after the removal, and let a full journal retry compaction: the snapshot
        // is now smaller, which is the only way a full journal recovers.
        if (self.journalEnabled()) |sdev| sdev.journal_full = false;
        self.journal_snapshot_too_large = false;
        self.journalEntry(.unlink, parent.id, name_copy, "");
    }

    pub fn setAttribute(self: *KaosBfs, inode_id: u64, attr_name: []const u8, val: types.AttrValue) !void {
        // Validate before any mutation so a rejected update is never persisted or replayed
        if (attr_name.len == 0 or attr_name.len > types.MAX_ATTR_NAME_LEN) return error.AttributeNameTooLong;
        const inode = self.getInode(inode_id) orelse return error.InodeNotFound;
        try self.guardInode(inode_id);
        const st = self.store;
        const index = self.getIndex(attr_name);
        // An index insert may split a leaf; refuse up front rather than leave it unindexed
        if (index != null and !st.hasFreeLeaf()) return error.FilesystemFull;

        if (inode.findAttr(attr_name)) |attr| {
            const slot: u16 = @intCast(attr - &st.attrs[0]);
            if (std.meta.eql(attr.value, val)) {
                // Unchanged; still file it if its index was created after it was set
                if (index) |idx| if (attr.leaf == NIL) try idx.insert(slot);
                return;
            }
            if (attr.index_slot != types.NIL_INDEX) {
                (btree.AttributeIndex{ .store = st, .slot = attr.index_slot }).remove(slot);
            }
            attr.value = val;
            if (index) |idx| try idx.insert(slot);
        } else {
            const slot = st.allocAttr() orelse return error.FilesystemFull;
            const attr = &st.attrs[slot];
            attr.* = .{ .value = val, .owner = inode.slot(), .name_len = @intCast(attr_name.len) };
            @memcpy(attr.name_buf[0..attr_name.len], attr_name);
            // Append, so attributes list in the order they were first set
            if (inode.first_attr == NIL) {
                inode.first_attr = slot;
            } else {
                var last = inode.first_attr;
                while (st.attrs[last].next != NIL) last = st.attrs[last].next;
                st.attrs[last].next = slot;
            }
            if (index) |idx| try idx.insert(slot);
        }
        self.journalAttr(inode_id, attr_name, val);
    }

    pub fn removeAttribute(self: *KaosBfs, inode_id: u64, attr_name: []const u8) void {
        const inode = self.getInode(inode_id) orelse return;
        self.guardInode(inode_id) catch return;
        const st = self.store;
        var prev: u16 = NIL;
        var cur = inode.first_attr;
        while (cur != NIL) {
            const attr = &st.attrs[cur];
            const next = attr.next;
            if (std.mem.eql(u8, attr.getName(), attr_name)) {
                if (prev == NIL) {
                    inode.first_attr = next;
                } else {
                    st.attrs[prev].next = next;
                }
                if (attr.index_slot != types.NIL_INDEX) {
                    (btree.AttributeIndex{ .store = st, .slot = attr.index_slot }).remove(cur);
                }
                st.freeAttr(cur);
                self.journalRemoveAttr(inode_id, attr_name);
                return;
            }
            prev = cur;
            cur = next;
        }
    }

    pub fn lookup(self: *KaosBfs, path: []const u8) ?*types.Inode {
        var current_id: u64 = self.root_inode_id;
        var tokenizer = std.mem.tokenizeScalar(u8, path, '/');
        while (tokenizer.next()) |segment| {
            const child = self.lookupChild(current_id, segment) orelse return null;
            current_id = child.id;
        }
        return self.getInode(current_id);
    }

    /// O(1) directory child lookup via the child hash chain, or name-chain query evaluation
    /// for Smart Folders
    pub fn lookupChild(self: *KaosBfs, parent_id: u64, name: []const u8) ?*types.Inode {
        const parent = self.getInode(parent_id) orelse return null;
        const st = self.store;
        if (parent.node_type == .SmartFolder) {
            const query_expr = parent.getQueryExpr();
            if (query_expr.len == 0) return null;
            const q = query_mod.Query.parse(query_expr) catch return null;
            var s = st.name_buckets[nameBucket(name)];
            while (s != NIL) : (s = st.inodes[s].next_same_name) {
                const in = &st.inodes[s];
                if (std.mem.eql(u8, in.getName(), name) and q.matchesInode(in)) return in;
            }
            return null;
        }

        var s = st.child_buckets[childBucket(parent_id, name)];
        while (s != NIL) : (s = st.inodes[s].next_in_bucket) {
            const in = &st.inodes[s];
            if (in.parent_id == parent_id and std.mem.eql(u8, in.getName(), name)) return in;
        }
        return null;
    }

    // ------------------------------------------------------------------
    // Allocation-free iteration. Iterators must not be held across mutations.
    // ------------------------------------------------------------------

    pub const ChildIterator = struct {
        store: *types.Store,
        cur: u16,

        pub fn next(self: *ChildIterator) ?*types.Inode {
            if (self.cur == NIL) return null;
            const in = &self.store.inodes[self.cur];
            self.cur = in.next_sibling;
            return in;
        }
    };

    /// Static children of a directory, in creation order
    pub fn childIterator(self: *KaosBfs, dir: *const types.Inode) ChildIterator {
        return .{ .store = self.store, .cur = dir.first_child };
    }

    pub const InodeIterator = struct {
        store: *types.Store,
        slot: usize = 0,

        pub fn next(self: *InodeIterator) ?*types.Inode {
            while (self.slot < self.store.inode_fl.hwm) {
                const in = &self.store.inodes[self.slot];
                self.slot += 1;
                if (in.in_use) return in;
            }
            return null;
        }
    };

    /// Every live inode, in slot order
    pub fn inodeIterator(self: *KaosBfs) InodeIterator {
        return .{ .store = self.store };
    }

    pub const DirIterator = union(enum) {
        static: ChildIterator,
        query: query_mod.Query.Iterator,
        empty,

        pub fn next(self: *DirIterator) ?*types.Inode {
            return switch (self.*) {
                .static => |*it| it.next(),
                .query => |*it| it.next(),
                .empty => null,
            };
        }

        pub fn count(self: DirIterator) usize {
            var it = self;
            var n: usize = 0;
            while (it.next()) |_| n += 1;
            return n;
        }
    };

    /// Directory listing: static children for a Directory, or live B-tree query results for
    /// a Smart Folder
    pub fn dirIterator(self: *KaosBfs, dir_path: []const u8) !DirIterator {
        const dir = self.lookup(dir_path) orelse return error.DirectoryNotFound;
        if (dir.node_type == .SmartFolder) {
            const query_expr = dir.getQueryExpr();
            if (query_expr.len == 0) return .empty;
            const q = query_mod.Query.parse(query_expr) catch return .empty;
            return .{ .query = q.iterator(self) };
        }
        return .{ .static = self.childIterator(dir) };
    }

    /// Unlinks completed or stale subagent sandbox inodes under /kos/subagents, keeping the
    /// newest `max_keep` matches
    pub fn reapSubagents(self: *KaosBfs, status_filter: []const u8, max_keep: usize) usize {
        const dir = self.lookup("/kos/subagents") orelse return 0;
        if (dir.child_count <= max_keep) return 0;

        var match_count: usize = 0;
        var it = self.childIterator(dir);
        while (it.next()) |child| {
            if (subagentMatches(child, status_filter)) match_count += 1;
        }
        if (match_count <= max_keep) return 0;
        var eligible = match_count - max_keep;

        var reaped: usize = 0;
        var cur = dir.first_child;
        while (cur != NIL and eligible > 0) {
            const child = &self.store.inodes[cur];
            cur = child.next_sibling; // unlinking frees `child`; step first
            if (!subagentMatches(child, status_filter)) continue;
            eligible -= 1;
            var name_buf: [types.MAX_NAME_LEN]u8 = undefined;
            const name = name_buf[0..child.name_len];
            @memcpy(name, child.getName());
            self.unlinkFile("/kos/subagents", name) catch continue;
            reaped += 1;
        }
        return reaped;
    }

    fn subagentMatches(child: *const types.Inode, status_filter: []const u8) bool {
        const status_val = child.getAttribute("status");
        const status = if (status_val) |*attr| attr.getString() else "";
        return std.mem.eql(u8, status_filter, "ALL") or std.ascii.eqlIgnoreCase(status, status_filter);
    }
};
