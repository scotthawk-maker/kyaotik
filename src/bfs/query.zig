const std = @import("std");
const emb = @import("emb_table.zig");
const types = @import("types.zig");
const fs_mod = @import("fs.zig");
const btree = @import("btree.zig");

pub const QueryOp = enum {
    Eq,
    Neq,
    Gt,
    Gte,
    Lt,
    Lte,
    Similar, // '~=' Cosine similarity threshold match

    pub fn asString(self: QueryOp) []const u8 {
        return switch (self) {
            .Eq => "==",
            .Neq => "!=",
            .Gt => ">",
            .Gte => ">=",
            .Lt => "<",
            .Lte => "<=",
            .Similar => "~=",
        };
    }
};

pub const Query = struct {
    attr_name: []const u8,
    op: QueryOp,
    target_value: types.AttrValue,
    similarity_threshold: f32 = 0.70,

    /// Free-text probe for the embedding side table (attr "emb"): the raw text
    /// slice of `emb ~ "text" within <t>`, embedded once per query. A slice into
    /// the query string, so it lives exactly as long as `attr_name` does.
    probe_text: []const u8 = "",

    /// Quote-aware, single-pass query lexer and parser.
    /// Handles embedded operators inside quoted strings without false splits,
    /// preserves quoted numeric strings (e.g. "90210") without premature integer coercion,
    /// and parses vector literals [0.1, 0.2, ...] with the '~=' cosine similarity operator.
    pub fn parse(query_str: []const u8) !Query {
        var s = std.mem.trim(u8, query_str, " \t\r\n");
        if (s.len == 0) return error.InvalidQuerySyntax;

        // If the entire query was enclosed in matching quotes (e.g. "balance >= 1000"), strip them
        if (s.len >= 2 and ((s[0] == '"' and s[s.len - 1] == '"') or (s[0] == '\'' and s[s.len - 1] == '\''))) {
            var inner_pos: usize = 1;
            const q_char = s[0];
            while (inner_pos < s.len - 1 and s[inner_pos] != q_char) : (inner_pos += 1) {}
            if (inner_pos == s.len - 1) {
                s = std.mem.trim(u8, s[1 .. s.len - 1], " \t\r\n");
            }
        }

        // 1. Scan attribute name until whitespace or operator character
        var idx: usize = 0;
        while (idx < s.len) : (idx += 1) {
            const c = s[idx];
            if (c == ' ' or c == '\t' or c == '=' or c == '!' or c == '>' or c == '<' or c == '~') {
                break;
            }
        }
        const attr_name = s[0..idx];
        if (attr_name.len == 0) return error.InvalidQuerySyntax;

        // Skip whitespace between attribute name and operator
        while (idx < s.len and (s[idx] == ' ' or s[idx] == '\t')) : (idx += 1) {}
        if (idx >= s.len) return error.InvalidQuerySyntax;

        // 2. Parse relational operator (two-character operators checked first)
        var op: QueryOp = undefined;
        if (idx + 1 < s.len and s[idx] == '!' and s[idx + 1] == '=') {
            op = .Neq;
            idx += 2;
        } else if (idx + 1 < s.len and s[idx] == '>' and s[idx + 1] == '=') {
            op = .Gte;
            idx += 2;
        } else if (idx + 1 < s.len and s[idx] == '<' and s[idx + 1] == '=') {
            op = .Lte;
            idx += 2;
        } else if (idx + 1 < s.len and s[idx] == '=' and s[idx + 1] == '=') {
            op = .Eq;
            idx += 2;
        } else if (idx + 1 < s.len and s[idx] == '~' and s[idx + 1] == '=') {
            op = .Similar;
            idx += 2;
        } else if (s[idx] == '>') {
            op = .Gt;
            idx += 1;
        } else if (s[idx] == '<') {
            op = .Lt;
            idx += 1;
        } else if (s[idx] == '=') {
            op = .Eq;
            idx += 1;
        } else if (s[idx] == '~') {
            op = .Similar;
            idx += 1;
        } else {
            return error.InvalidQuerySyntax;
        }

        // Skip whitespace between operator and value
        while (idx < s.len and (s[idx] == ' ' or s[idx] == '\t')) : (idx += 1) {}
        if (idx >= s.len) return error.InvalidQuerySyntax;

        // 3. Parse value (cleanly stripping quotes and escape slashes)
        const raw_val = std.mem.trim(u8, s[idx..], " \t\r\n");
        var was_quoted = false;
        var val = raw_val;

        // Check for vector literal syntax: [0.1, 0.2, ...] optionally followed by a similarity
        // threshold, e.g. `embedding ~ [0.1, 0.2, ...] within 0.9` (or a bare `[...] 0.9`).
        if (val.len >= 2 and val[0] == '[') {
            const close = std.mem.indexOfScalar(u8, val, ']') orelse return error.InvalidQuerySyntax;
            var vec: [16]f32 = [_]f32{0.0} ** 16;
            var num_idx: usize = 0;
            var split_it = std.mem.splitScalar(u8, val[1..close], ',');
            while (split_it.next()) |item| {
                const trimmed = std.mem.trim(u8, item, " \t\r\n");
                if (trimmed.len > 0 and num_idx < 16) {
                    if (std.fmt.parseFloat(f32, trimmed)) |flt| {
                        vec[num_idx] = flt;
                        num_idx += 1;
                    } else |_| {}
                }
            }
            // Optional `within <threshold>` (or a bare float) suffix overrides the default 0.70.
            var threshold: f32 = 0.70;
            const suffix = std.mem.trim(u8, val[close + 1 ..], " \t\r\n");
            if (suffix.len > 0) {
                var tok = suffix;
                if (std.ascii.startsWithIgnoreCase(tok, "within")) {
                    tok = std.mem.trim(u8, tok[6..], " \t\r\n");
                }
                if (std.fmt.parseFloat(f32, tok)) |t| {
                    threshold = t;
                } else |_| {}
            }
            return Query{
                .attr_name = attr_name,
                .op = op,
                .target_value = types.AttrValue.makeVector(vec),
                .similarity_threshold = threshold,
            };
        }

        // Free-text semantic probe form: emb ~ "free text" within 0.5 (or a bare
        // float after the closing quote). The quotes bound the probe text; without
        // a suffix the default threshold of the vector form (0.70) applies. The
        // double-quote form also arrives transport-escaped (\"..\") through JSON
        // MCP args, which extractJsonField hands through raw.
        if (op == .Similar and val.len >= 2 and (val[0] == '"' or val[0] == '\'' or std.mem.startsWith(u8, val, "\\\""))) {
            var probe: []const u8 = undefined;
            var rest: usize = undefined;
            if (std.mem.startsWith(u8, val, "\\\"")) {
                const close = std.mem.indexOf(u8, val[2..], "\\\"") orelse return error.InvalidQuerySyntax;
                probe = val[2 .. 2 + close];
                rest = 2 + close + 2;
            } else {
                const q_char = val[0];
                const close = std.mem.indexOfScalar(u8, val[1..], q_char) orelse return error.InvalidQuerySyntax;
                probe = val[1 .. 1 + close];
                rest = 2 + close;
            }
            var threshold: f32 = 0.70;
            const suffix = std.mem.trim(u8, val[rest..], " \t\r\n");
            if (suffix.len > 0) {
                var tok = suffix;
                if (std.ascii.startsWithIgnoreCase(tok, "within")) tok = std.mem.trim(u8, tok[6..], " \t\r\n");
                threshold = std.fmt.parseFloat(f32, tok) catch return error.InvalidQuerySyntax;
            }
            if (probe.len == 0) return error.InvalidQuerySyntax;
            return Query{
                .attr_name = attr_name,
                .op = op,
                .target_value = types.AttrValue.makeString(probe),
                .probe_text = probe,
                .similarity_threshold = threshold,
            };
        }

        while (val.len >= 2) {
            if (std.mem.startsWith(u8, val, "\\\"")) {
                if (!std.mem.endsWith(u8, val, "\\\"") or val.len < 4) return error.InvalidQuerySyntax;
                val = val[2 .. val.len - 2];
                was_quoted = true;
            } else if (val[0] == '"') {
                if (val[val.len - 1] != '"') return error.InvalidQuerySyntax;
                val = val[1 .. val.len - 1];
                was_quoted = true;
            } else if (val[0] == '\'') {
                if (val[val.len - 1] != '\'') return error.InvalidQuerySyntax;
                val = val[1 .. val.len - 1];
                was_quoted = true;
            } else {
                break;
            }
        }
        if (val.len > 0 and (val[0] == '"' or val[0] == '\'' or std.mem.startsWith(u8, val, "\\\"") or std.mem.endsWith(u8, val, "\\\"") or val[val.len - 1] == '"' or val[val.len - 1] == '\'')) {
            return error.InvalidQuerySyntax;
        }
        val = std.mem.trim(u8, val, " \t\r\n");
        if (val.len == 0 and !was_quoted) return error.InvalidQuerySyntax;

        // If explicitly quoted, keep as String; otherwise try integer parse
        if (!was_quoted) {
            if (std.fmt.parseInt(u128, val, 10)) |num| {
                return Query{
                    .attr_name = attr_name,
                    .op = op,
                    .target_value = .{ .Int = num },
                };
            } else |_| {}
        }
        return Query{
            .attr_name = attr_name,
            .op = op,
            .target_value = types.AttrValue.makeString(val),
        };
    }

    pub fn matchesInode(self: *const Query, inode: *const types.Inode) bool {
        if (self.op == .Similar and self.target_value == .String) {
            // Free-text semantic probe: only the side-table attribute routes to the
            // table; any other attribute compares vectors (never strings).
            if (std.mem.eql(u8, self.attr_name, emb.ATTR_NAME))
                return emb.semanticMatch(inode.slot(), self.probe_text, self.similarity_threshold);
            return false;
        }
        const val = inode.getAttribute(self.attr_name) orelse return false;
        if (self.op == .Similar) {
            if (val != .Vector or self.target_value != .Vector) return false;
            const sim = val.cosineSimilarity(self.target_value);
            return sim >= self.similarity_threshold;
        }
        // Values only compare with their own type: compare() orders by type tag first, so
        // `x > 5` used to match every String x. `x != 5` now skips other types too.
        if (std.meta.activeTag(val) != std.meta.activeTag(self.target_value)) return false;
        const cmp = val.compare(self.target_value);
        return switch (self.op) {
            .Eq => cmp == 0,
            .Neq => cmp != 0,
            .Gt => cmp > 0,
            .Gte => cmp >= 0,
            .Lt => cmp < 0,
            .Lte => cmp <= 0,
            .Similar => false,
        };
    }

    /// Streams matching inodes without allocating: via the attribute's B+Tree index when one
    /// exists (value order), otherwise by scanning the inode table. The iterator must not be
    /// held across filesystem mutations. Free-text emb probes rank every table entry by
    /// cosine (best first) instead of scanning in inode order.
    pub fn iterator(self: *const Query, fs: *fs_mod.KaosBfs) Iterator {
        if (self.op == .Similar and self.target_value == .String and std.mem.eql(u8, self.attr_name, emb.ATTR_NAME)) {
            return .{ .query = self.*, .fs = fs, .source = .{ .emb = .{ .items = emb.rank(self.probe_text, self.similarity_threshold) } } };
        }
        if (self.op != .Similar) {
            if (fs.getIndex(self.attr_name)) |idx| {
                const op: btree.RangeOp = switch (self.op) {
                    .Eq => .eq,
                    .Neq => .neq,
                    .Gt => .gt,
                    .Gte => .gte,
                    .Lt => .lt,
                    .Lte => .lte,
                    .Similar => unreachable,
                };
                return .{ .query = self.*, .fs = fs, .source = .{ .index = idx.iterate(op, self.target_value) } };
            }
        }
        return .{ .query = self.*, .fs = fs, .source = .{ .scan = fs.inodeIterator() } };
    }

    /// Number of matching inodes
    pub fn count(self: *const Query, fs: *fs_mod.KaosBfs) usize {
        var it = self.iterator(fs);
        var n: usize = 0;
        while (it.next()) |_| n += 1;
        return n;
    }

    pub const Iterator = struct {
        query: Query,
        fs: *fs_mod.KaosBfs,
        source: union(enum) {
            index: btree.AttributeIndex.Iterator,
            scan: fs_mod.KaosBfs.InodeIterator,
            /// Ranked side-table hits: the slice borrows emb.rank's scratch buffer,
            /// so no other emb query may iterate while this one is active.
            emb: EmbRanked,
        },

        const EmbRanked = struct {
            items: []emb.Ranked,

            fn next(self: *EmbRanked, fs: *fs_mod.KaosBfs) ?*types.Inode {
                while (self.items.len > 0) {
                    const hit = self.items[0];
                    self.items = self.items[1..];
                    if (fs.getInode(hit.id)) |inode| return inode;
                }
                return null;
            }
        };

        pub fn next(self: *Iterator) ?*types.Inode {
            switch (self.source) {
                .index => |*it| {
                    while (it.next()) |id| {
                        // The index walks value order across type tags; keep only type-equal hits
                        if (self.fs.getInode(id)) |inode| if (self.query.matchesInode(inode)) return inode;
                    }
                },
                .scan => |*it| {
                    while (it.next()) |inode| {
                        if (self.query.matchesInode(inode)) return inode;
                    }
                },
                .emb => |*it| {
                    while (it.next(self.fs)) |inode| return inode;
                },
            }
            return null;
        }
    };
};
