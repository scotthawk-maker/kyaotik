//! Kyaotik Organic Invariant Checker (Unified Energy Model - Epoch 75b).
//!
//! Zero-heap, static verification of Synaptic Memory Loom structural invariants
//! and BFS parity under /kos/neural/synapses.

const std = @import("std");
const builtin = @import("builtin");
const organic = @import("organic.zig");
const bfs_fs = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");
const neural_bfs = @import("neural_bfs.zig");

pub const Violation = enum(u8) {
    none = 0,
    free_slot_dirty, // I1
    count_mismatch, // I2
    edge_overflow, // I3
    self_loop, // I4
    dangling_edge, // I5
    duplicate_edge, // I6
    stale_handle, // I7
    stale_last_active, // I8
    sub_epsilon_live, // I9
    tier_mismatch, // I10 (deleted in 75b, preserved in enum for wire compat)
    duplicate_tag, // I11
    pruned_tier_live, // I12
    mass_ceiling, // I13 (75b)
    bfs_ghost, // P1
    bfs_missing, // P1
    bfs_attr_mismatch, // P2
    bfs_stale_assoc, // P3
    bfs_assoc_count, // P4
};

pub const Report = struct {
    first: Violation = .none,
    slot: u8 = 0xFF,
    count: u16 = 0,
};

pub const Phase = enum { post_touch, post_dream };

fn recordViolation(report: *Report, v: Violation, slot: u8) void {
    report.count += 1;
    if (report.first == .none) {
        report.first = v;
        report.slot = slot;
    }
}

/// O(MAX_SYNAPSES + MAX_EDGES) (75b). No allocation.
pub fn checkLoom(loom: *const organic.SynapticLoom, phase: Phase) Report {
    var report = Report{};
    var live_count: usize = 0;
    var total_mass: u64 = 0;

    for (&loom.nodes, 0..) |*n, slot_idx| {
        const slot: u8 = @intCast(slot_idx);
        if (!n.isLive()) {
            // I1: Free slot (tag_len == 0) is fully zeroed except gen
            if (n.energy != 0 or n.stability != 0 or n.habituation != 0 or n.touches != 0 or n.last_touch_cycles != 0) {
                recordViolation(&report, .free_slot_dirty, slot);
            }
        } else {
            live_count += 1;
            total_mass += n.energy;

            if (phase == .post_dream) {
                // I9: Every live node has energy >= EPS (EPS = 128)
                if (n.energy < organic.EPS) {
                    recordViolation(&report, .sub_epsilon_live, slot);
                }

                // I12: No live node reports tier == .Pruned_Evicted
                if (n.tier() == .Pruned_Evicted) {
                    recordViolation(&report, .pruned_tier_live, slot);
                }
            }
        }
    }

    // I2: loom.node_count == #live
    if (loom.node_count != live_count) {
        recordViolation(&report, .count_mismatch, 0xFF);
    }

    // I8: last_active is null or resolves to a live node with matching gen
    if (loom.last_active) |la| {
        if (la.slot >= organic.MAX_SYNAPSES or !loom.nodes[la.slot].isLive() or loom.nodes[la.slot].gen != la.gen) {
            recordViolation(&report, .stale_last_active, 0xFF);
        }
    }

    // I11: Live tags are unique. Hash prefilter: O(n^2) u64 compares, byte compare only on a hash
    // match (75c: the plain O(n^2) memcmp dominated the checker's cost budget).
    var tag_hash: [organic.MAX_SYNAPSES]u64 = undefined;
    var tag_slot: [organic.MAX_SYNAPSES]u8 = undefined;
    var tag_n: usize = 0;
    for (&loom.nodes, 0..) |*n, i| {
        if (!n.isLive()) continue;
        tag_hash[tag_n] = std.hash.Wyhash.hash(0, n.getTag());
        tag_slot[tag_n] = @intCast(i);
        tag_n += 1;
    }
    for (0..tag_n) |i| {
        for (i + 1..tag_n) |j| {
            if (tag_hash[i] != tag_hash[j]) continue;
            if (std.mem.eql(u8, loom.nodes[tag_slot[i]].getTag(), loom.nodes[tag_slot[j]].getTag())) {
                recordViolation(&report, .duplicate_tag, tag_slot[j]);
            }
        }
    }

    // Edge table invariants
    var active_edges: usize = 0;
    // I6 via adjacency bitset over canonical pairs: O(E) instead of O(E^2) (75c).
    var seen: [organic.MAX_SYNAPSES]u64 = [_]u64{0} ** organic.MAX_SYNAPSES;
    for (&loom.edges, 0..) |*e, e_idx| {
        if (e.w == 0) continue;
        active_edges += 1;
        const e_slot: u8 = @intCast(e_idx);

        // I4: Canonical order and no self-loops: a.slot < b.slot
        if (e.a.slot >= e.b.slot) {
            recordViolation(&report, .self_loop, e_slot);
        } else {
            // I6: No duplicate edge (same canonical pair twice)
            const bit = @as(u64, 1) << e.b.slot;
            if (seen[e.a.slot] & bit != 0) {
                recordViolation(&report, .duplicate_edge, e_slot);
            } else {
                seen[e.a.slot] |= bit;
            }
        }

        // I5: Every edge endpoint resolves to a live node
        if (!loom.nodes[e.a.slot].isLive() or !loom.nodes[e.b.slot].isLive()) {
            recordViolation(&report, .dangling_edge, e_slot);
        }

        // I7: Generation check: every stored Handle.gen == nodes[slot].gen
        if (e.a.gen != loom.nodes[e.a.slot].gen or e.b.gen != loom.nodes[e.b.slot].gen) {
            recordViolation(&report, .stale_handle, e_slot);
        }
    }

    // I3: # non-empty edges <= MAX_EDGES
    if (active_edges > organic.MAX_EDGES) {
        recordViolation(&report, .edge_overflow, 0xFF);
    }

    // I13 (75b): post_dream mass ceiling
    if (phase == .post_dream and total_mass > organic.E_TOTAL_MAX) {
        recordViolation(&report, .mass_ceiling, 0xFF);
    }

    return report;
}

fn readBfsInt(child: *const bfs_types.Inode, name: []const u8, dflt: u128) u128 {
    if (child.getAttribute(name)) |a| {
        return switch (a) {
            .Int => |i| i,
            else => dflt,
        };
    }
    return dflt;
}

/// O(live + inodes in /kos/neural/synapses). Run only immediately after syncLoomToBfs.
pub fn checkBfsParity(bfs: *bfs_fs.KaosBfs, loom: *const organic.SynapticLoom) Report {
    var report = Report{};

    const dir = bfs.lookup(neural_bfs.SYNAPSES_DIR);
    if (dir == null) {
        if (loom.node_count > 0) {
            recordViolation(&report, .bfs_missing, 0xFF);
        }
        return report;
    }

    // P1: Check for ghost inodes in BFS that are not live tags in loom
    var it = bfs.childIterator(dir.?);
    while (it.next()) |child| {
        const cname = child.getName();
        const live = blk: {
            if (loom.findNodeConst(cname)) |node| {
                if (node.isLive()) break :blk true;
            }
            break :blk false;
        };
        if (!live) {
            recordViolation(&report, .bfs_ghost, 0xFF);
        }
    }

    // Check each live slot in loom
    for (&loom.nodes, 0..) |*n, slot_idx| {
        const slot: u8 = @intCast(slot_idx);
        if (!n.isLive()) continue;

        const child = bfs.lookupChild(dir.?.id, n.getTag());
        if (child == null) {
            recordViolation(&report, .bfs_missing, slot);
            continue;
        }

        // P2: Per live node: attrs weight (energy), stability, tier equal loom values
        const bfs_weight = readBfsInt(child.?, "weight", std.math.maxInt(u128));
        const bfs_stability = readBfsInt(child.?, "stability", std.math.maxInt(u128));
        const bfs_tier = readBfsInt(child.?, "tier", std.math.maxInt(u128));

        if (bfs_weight != n.energy or bfs_stability != n.stability or bfs_tier != @intFromEnum(n.tier())) {
            recordViolation(&report, .bfs_attr_mismatch, slot);
        }

        // P4 & P3: associations count & assoc{j}
        const bfs_assocs = @as(usize, @truncate(readBfsInt(child.?, "associations", 0)));
        var actual_assoc_count: usize = 0;

        for (0..8) |j| {
            var nbuf: [16]u8 = undefined;
            const aname = std.fmt.bufPrint(&nbuf, "assoc{d}", .{j}) catch break;
            const attr_opt = child.?.getAttribute(aname);

            if (j < bfs_assocs) {
                if (attr_opt) |attr| {
                    actual_assoc_count += 1;
                    const atag = attr.getString();
                    const target_live = blk: {
                        if (atag.len > 0) {
                            if (loom.findNodeConst(atag)) |tnode| {
                                if (tnode.isLive()) break :blk true;
                            }
                        }
                        break :blk false;
                    };
                    if (!target_live) {
                        recordViolation(&report, .bfs_stale_assoc, slot);
                    }
                } else {
                    recordViolation(&report, .bfs_stale_assoc, slot);
                }
            } else {
                if (attr_opt != null) {
                    recordViolation(&report, .bfs_stale_assoc, slot);
                }
            }
        }

        if (actual_assoc_count != bfs_assocs) {
            recordViolation(&report, .bfs_assoc_count, slot);
        }
    }

    return report;
}

/// Release-mode accounting of a failed check: accumulate the violation count and record the MOST
/// RECENT violation (Epoch 75 audit F5: previously latched the first violation forever).
pub fn latchReport(report: Report) void {
    if (report.first == .none) return;
    organic.global_dream.invariant_violations +%= report.count;
    organic.global_dream.last_violation = report.first;
    organic.global_dream.last_violation_slot = report.slot;
}

pub fn enforceLoom(loom: *const organic.SynapticLoom, phase: Phase) void {
    const report = checkLoom(loom, phase);
    if (report.first != .none) {
        if (builtin.is_test) {
            std.debug.panic("loom invariant {s} slot {d}", .{ @tagName(report.first), report.slot });
        } else {
            latchReport(report);
        }
    }
}

pub fn enforceBfsParity(bfs: *bfs_fs.KaosBfs, loom: *const organic.SynapticLoom) void {
    if (!neural_bfs.loom_rehydrated) return;
    const report = checkBfsParity(bfs, loom);
    if (report.first != .none) {
        if (builtin.is_test) {
            std.debug.panic("bfs parity invariant {s} slot {d}", .{ @tagName(report.first), report.slot });
        } else {
            latchReport(report);
        }
    }
}
