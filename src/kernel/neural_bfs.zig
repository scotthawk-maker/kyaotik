//! Neural ↔ BFS bridge ("BFS-as-Loom").
//!
//! Mirrors the in-kernel Synaptic Memory Loom (and a per-profile Laya observability snapshot) into
//! the KaOS-BFS attribute namespace under `/kos/neural/`, so dynamic neural state is queryable like
//! any file AND persists across cold reboots through the existing crash-consistent journal — with
//! NO custom binary serializer.
//!
//! Disk-consent safety: every BFS mutation funnels through `BlockDevice.writeSectors`, which refuses
//! unless the disk is KaOS-owned (carries a KaOS-BFS superblock, or was explicitly formatted by a
//! paired user). On a RAM-only node (e.g. the Minisforum, whose NVMe is GPT/Ubuntu and is left
//! 100% untouched) these calls mutate only the in-RAM inode table and never reach host media.
//!
//! `/kos/neural` is deliberately NOT a volatile journal root, so its inodes are replayed on boot.

const std = @import("std");
const builtin = @import("builtin");
const organic = @import("organic.zig");
const organic_invariants = @import("organic_invariants.zig");
const bfs_fs = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");
const tensor_engine = @import("../crypto/tensor_engine.zig");

pub const SYNAPSES_DIR = "/kos/neural/synapses";
pub const LAYA_DIR = "/kos/neural/laya";

/// True once the boot rehydration phase is complete: either the loom was rehydrated from a
/// KaOS-owned BFS disk, or there is no persisted tree to rehydrate from (RAM-only node). Gates the
/// ghost-unlink pass and BFS parity enforcement so a dream that fires before journal recovery can
/// never unlink persisted long-term pathways. Defaults to false in tests too, so tests exercise the
/// real boot default (Epoch 75 audit F1: an `is_test` default hid the RAM-only boot path).
pub var loom_rehydrated: bool = false;

/// Mark the boot rehydration phase complete. Boot calls this unconditionally after the storage
/// branch (disk present or not); rehydrateLoomFromBfs also implies it.
pub fn markRehydrationComplete() void {
    loom_rehydrated = true;
}

fn setInt(bfs: *bfs_fs.KaosBfs, id: u64, name: []const u8, value: u128) void {
    bfs.setAttribute(id, name, .{ .Int = value }) catch {};
}

fn setStr(bfs: *bfs_fs.KaosBfs, id: u64, name: []const u8, value: []const u8) void {
    bfs.setAttribute(id, name, bfs_types.AttrValue.makeString(value)) catch {};
}

fn setVec(bfs: *bfs_fs.KaosBfs, id: u64, name: []const u8, value: [16]f32) void {
    bfs.setAttribute(id, name, bfs_types.AttrValue.makeVector(value)) catch {};
}

fn readInt(child: *const bfs_types.Inode, name: []const u8, dflt: u128) u128 {
    if (child.getAttribute(name)) |a| {
        return switch (a) {
            .Int => |i| i,
            else => dflt,
        };
    }
    return dflt;
}

/// Parse the profile index from a `laya.profile_<d>.*` synapse tag, or null if the tag is not a
/// profile-keyed Laya pathway.
fn profileIndexFromTag(tag: []const u8) ?usize {
    const prefix = "laya.profile_";
    if (!std.mem.startsWith(u8, tag, prefix) or tag.len <= prefix.len) return null;
    const c = tag[prefix.len];
    if (c < '0' or c > '9') return null;
    const idx: usize = c - '0';
    if (idx >= tensor_engine.TensorEngine.PROFILE_COUNT) return null;
    return idx;
}

fn tokenHash(tok: []const u8) u32 {
    var h: u32 = 2166136261;
    for (tok) |b| {
        h = (h ^ b) *% 16777619;
    }
    return h;
}

pub fn normalizeVector(v: [16]f32) [16]f32 {
    var sum_sq: f32 = 0.0;
    for (v) |x| {
        sum_sq += x * x;
    }
    if (sum_sq <= 1e-9) return v;
    const inv_norm = 1.0 / @sqrt(sum_sq);
    var out: [16]f32 = undefined;
    for (v, 0..) |x, i| {
        out[i] = x * inv_norm;
    }
    return out;
}

/// Derive a canonical synaptic tag from a BFS file path (e.g. "/kos/research/quiet_star.md" -> "research.quiet_star")
pub fn deriveTagFromPath(path: []const u8, out_buf: []u8) []const u8 {
    var s = path;
    if (std.mem.startsWith(u8, s, "/kos/")) {
        s = s[5..];
    } else if (std.mem.startsWith(u8, s, "/")) {
        s = s[1..];
    }
    // Strip trailing file extension if present (e.g. .md, .txt)
    if (std.mem.lastIndexOfScalar(u8, s, '.')) |dot_idx| {
        const last_slash = std.mem.lastIndexOfScalar(u8, s, '/');
        if (last_slash == null or dot_idx > last_slash.?) {
            s = s[0..dot_idx];
        }
    }
    const len = @min(s.len, out_buf.len);
    for (s[0..len], 0..) |c, i| {
        out_buf[i] = if (c == '/') '.' else c;
    }
    return out_buf[0..len];
}

/// Deterministic 16-dimensional semantic latent projection for any tag or filename.
/// Dims 0..7 map primary semantic domains:
///   0: sys (hardware, execution)
///   1: mem (dram, buffers)
///   2: net (kaawp, network)
///   3: alpha (trading, momentum)
///   4: neural (synaptic, plasticity)
///   5: physics (quantum, entropy)
///   6: fringe (fringe algorithms, paradigms)
///   7: research (deep research, papers, reasoning)
/// Dims 8..15 map sub-token hash projections.
pub fn computeSemanticLatent(tag: []const u8) [16]f32 {
    var base: [16]f32 = [_]f32{0.0} ** 16;
    if (tag.len == 0) return base;

    var it = std.mem.tokenizeAny(u8, tag, "._/-");
    var token_index: usize = 0;
    while (it.next()) |tok| : (token_index += 1) {
        if (tok.len == 0) continue;
        if (token_index == 0) {
            if (std.mem.eql(u8, tok, "sys")) {
                base[0] = 1.0;
            } else if (std.mem.eql(u8, tok, "mem")) {
                base[1] = 1.0;
            } else if (std.mem.eql(u8, tok, "net")) {
                base[2] = 1.0;
            } else if (std.mem.eql(u8, tok, "alpha") or std.mem.eql(u8, tok, "trade")) {
                base[3] = 1.0;
            } else if (std.mem.eql(u8, tok, "neural") or std.mem.eql(u8, tok, "synapse")) {
                base[4] = 1.0;
            } else if (std.mem.eql(u8, tok, "physics") or std.mem.eql(u8, tok, "quantum")) {
                base[5] = 1.0;
            } else if (std.mem.eql(u8, tok, "fringe") or std.mem.eql(u8, tok, "chaos")) {
                base[6] = 1.0;
            } else if (std.mem.eql(u8, tok, "research") or std.mem.eql(u8, tok, "paper")) {
                base[7] = 1.0;
            } else {
                const h = tokenHash(tok);
                base[8 + (h % 8)] += 0.8;
            }
        } else {
            const h = tokenHash(tok);
            const sub_dim: usize = 8 + (h % 8);
            base[sub_dim] += 0.25;
        }
    }
    return normalizeVector(base);
}

/// Compute 16-dim latent vector with Hebbian graph diffusion:
/// v_A = normalize(v_A + sum(0.20 * v_neighbor))
pub fn computeSynapseLatentWithDiffusion(node: *const organic.SynapticNode, loom: *const organic.SynapticLoom) [16]f32 {
    var accum = computeSemanticLatent(node.getTag());
    const slot = loom.slotOf(node);
    for (&loom.edges) |*e| {
        if (e.w > 0 and (e.a.slot == slot or e.b.slot == slot)) {
            const neighbor_slot = if (e.a.slot == slot) e.b.slot else e.a.slot;
            if (loom.nodes[neighbor_slot].isLive()) {
                const assoc_latent = computeSemanticLatent(loom.nodes[neighbor_slot].getTag());
                for (0..16) |d| {
                    accum[d] += 0.20 * assoc_latent[d];
                }
            }
        }
    }
    return normalizeVector(accum);
}

/// Mirror every in-use synapse (and the last per-profile Laya snapshot) into BFS as attributed
/// inodes. Returns the number of synapses written. Safe to call on a RAM-only node (persists
/// nothing, clobbers nothing). Intended to run on a circadian dream cycle or an explicit sync.
pub fn syncLoomToBfs(bfs: *bfs_fs.KaosBfs, loom: *const organic.SynapticLoom) usize {
    var written: usize = 0;
    for (&loom.nodes, 0..) |*n, slot| {
        if (!n.isLive()) continue;
        const node = bfs.createFile(SYNAPSES_DIR, n.getTag(), "") catch continue;
        setInt(bfs, node.id, "weight", n.energy);
        setInt(bfs, node.id, "stability", n.stability);
        setInt(bfs, node.id, "maturity", n.stability); // deprecated alias
        setInt(bfs, node.id, "habituation", n.habituation);
        setInt(bfs, node.id, "access_count", n.touches);
        setInt(bfs, node.id, "tier", @intFromEnum(n.tier()));

        // Find incident edges, sorted by (w desc, tag asc), up to 8
        var inc_targets: [organic.MAX_EDGES]usize = undefined;
        var inc_weights: [organic.MAX_EDGES]u8 = undefined;
        var inc_count: usize = 0;
        for (&loom.edges) |*e| {
            if (e.w > 0 and (e.a.slot == slot or e.b.slot == slot)) {
                const target_slot = if (e.a.slot == slot) e.b.slot else e.a.slot;
                if (loom.nodes[target_slot].isLive()) {
                    inc_targets[inc_count] = target_slot;
                    inc_weights[inc_count] = e.w;
                    inc_count += 1;
                }
            }
        }

        // Sort by w desc, then tag asc
        for (0..inc_count) |i| {
            for (i + 1..inc_count) |j| {
                const swap = blk: {
                    if (inc_weights[j] > inc_weights[i]) break :blk true;
                    if (inc_weights[j] == inc_weights[i]) {
                        const tag_i = loom.nodes[inc_targets[i]].getTag();
                        const tag_j = loom.nodes[inc_targets[j]].getTag();
                        if (std.mem.order(u8, tag_j, tag_i) == .lt) break :blk true;
                    }
                    break :blk false;
                };
                if (swap) {
                    std.mem.swap(usize, &inc_targets[i], &inc_targets[j]);
                    std.mem.swap(u8, &inc_weights[i], &inc_weights[j]);
                }
            }
        }

        const export_count = @min(inc_count, 8);
        for (0..export_count) |j| {
            var nbuf: [16]u8 = undefined;
            const aname = std.fmt.bufPrint(&nbuf, "assoc{d}", .{j}) catch continue;
            setStr(bfs, node.id, aname, loom.nodes[inc_targets[j]].getTag());

            var wbuf: [16]u8 = undefined;
            const awname = std.fmt.bufPrint(&wbuf, "assoc{d}_w", .{j}) catch continue;
            setInt(bfs, node.id, awname, inc_weights[j]);
        }
        setInt(bfs, node.id, "associations", export_count);

        var rem_idx: usize = export_count;
        while (rem_idx < 8) : (rem_idx += 1) {
            var nbuf: [16]u8 = undefined;
            const aname = std.fmt.bufPrint(&nbuf, "assoc{d}", .{rem_idx}) catch continue;
            bfs.removeAttribute(node.id, aname);
            var wbuf: [16]u8 = undefined;
            const awname = std.fmt.bufPrint(&wbuf, "assoc{d}_w", .{rem_idx}) catch continue;
            bfs.removeAttribute(node.id, awname);
        }

        // Denser semantic corpus: tag each laya.profile_N.class_M synapse inode with that profile's
        // latest 16-dim latent, so the whole active synaptic graph is semantically indexable/clusterable.
        if (profileIndexFromTag(n.getTag())) |pidx| {
            const snap = tensor_engine.TensorEngine.global_laya_snapshot[pidx];
            if (snap.valid) setVec(bfs, node.id, "embedding", snap.latent);
        } else {
            // For all other synapses (e.g. research.*, fringe.*, sys.*),
            // compute their 16-dim semantic latent vector WITH Hebbian graph diffusion!
            const latent = computeSynapseLatentWithDiffusion(n, loom);
            setVec(bfs, node.id, "embedding", latent);
        }
        written += 1;
    }

    // D4: Unlink ghost synapses (only active after boot rehydration)
    if (loom_rehydrated) {
        if (bfs.lookup(SYNAPSES_DIR)) |dir| {
            while (true) {
                var ghost_names: [32][32]u8 = undefined;
                var ghost_lens: [32]u8 = undefined;
                var ghost_count: usize = 0;

                var it = bfs.childIterator(dir);
                while (it.next()) |child| {
                    const cname = child.getName();
                    const live = blk: {
                        if (loom.findNodeConst(cname)) |node| {
                            if (node.isLive()) break :blk true;
                        }
                        break :blk false;
                    };
                    if (!live) {
                        const copy_len = @min(cname.len, 32);
                        @memcpy(ghost_names[ghost_count][0..copy_len], cname[0..copy_len]);
                        ghost_lens[ghost_count] = @as(u8, @intCast(copy_len));
                        ghost_count += 1;
                        if (ghost_count == 32) break;
                    }
                }

                if (ghost_count == 0) break;

                // Guard against a Ring-0 livelock: if no ghost in this pass could be unlinked, the
                // next pass would find the same set forever. Stop; parity enforcement reports P1.
                var unlinked: usize = 0;
                for (0..ghost_count) |i| {
                    const gname = ghost_names[i][0..ghost_lens[i]];
                    bfs.unlinkFile(SYNAPSES_DIR, gname) catch continue;
                    unlinked += 1;
                }
                if (unlinked == 0) break;
            }
        }
    }

    // Per-profile Laya observability snapshot (non-authoritative; see TensorEngine.LayaSnapshot).
    for (&tensor_engine.TensorEngine.global_laya_snapshot, 0..) |*snap, i| {
        if (!snap.valid) continue;
        var name_buf: [16]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buf, "profile_{d}", .{i}) catch continue;
        const node = bfs.createFile(LAYA_DIR, name, "") catch continue;
        setInt(bfs, node.id, "last_class", snap.last_class);
        setInt(bfs, node.id, "armed", @as(u128, if (snap.armed) 1 else 0));
        var rm_buf: [24]u8 = undefined;
        if (std.fmt.bufPrint(&rm_buf, "{d}", .{snap.robust_margin})) |s| setStr(bfs, node.id, "robust_margin", s) else |_| {}
        var eps_buf: [24]u8 = undefined;
        if (std.fmt.bufPrint(&eps_buf, "{d}", .{snap.eps})) |s| setStr(bfs, node.id, "eps", s) else |_| {}
        // The 16-dim Laya latent as a Vector attribute: the basis for Neural Smart Folder
        // semantic search (`embedding ~ [..] within <threshold>` cosine kNN in kaos_bfs_query).
        setVec(bfs, node.id, "embedding", snap.latent);
    }

    organic_invariants.enforceBfsParity(bfs, loom);
    bfs.commitBarrier(); // one durability barrier per loom sync (Epoch 76f)
    return written;
}

/// Rehydrate consolidated long-term pathways from BFS into the DRAM loom on cold boot. MUST be
/// called AFTER the BFS journal has been recovered (so the `/kos/neural/synapses` inodes exist).
/// Returns the number of pathways restored; 0 when the tree is absent (RAM-only node that never
/// persisted). Spec §2.6: restored iff E >= TH_COLD (2048), with E and s from attributes and h=0.
pub fn rehydrateLoomFromBfs(bfs: *bfs_fs.KaosBfs, loom: *organic.SynapticLoom) usize {
    loom_rehydrated = true;
    const dir = bfs.lookup(SYNAPSES_DIR) orelse return 0;
    var restored: usize = 0;
    var it = bfs.childIterator(dir);
    while (it.next()) |child| {
        const energy: u16 = @truncate(readInt(child, "weight", 0));
        if (energy < organic.TH_COLD) continue;
        const stability: u8 = @truncate(readInt(child, "stability", readInt(child, "maturity", 0)));
        const touches: u32 = @truncate(readInt(child, "access_count", 0));
        loom.restoreNode(child.getName(), energy, stability, touches);
        restored += 1;
    }

    // Pass 2: re-wire associative edges between restored pathways with stored _w weights.
    var it2 = bfs.childIterator(dir);
    while (it2.next()) |child| {
        const assoc_count: usize = @intCast(readInt(child, "associations", 0) & 0xFF);
        if (assoc_count == 0) continue;
        const src = child.getName();
        if (loom.findNode(src) == null) continue;
        var j: usize = 0;
        while (j < assoc_count and j < 8) : (j += 1) {
            var nbuf: [16]u8 = undefined;
            const aname = std.fmt.bufPrint(&nbuf, "assoc{d}", .{j}) catch break;
            const av = child.getAttribute(aname) orelse continue;
            const atag = av.getString();
            if (atag.len == 0) continue;

            var wbuf: [16]u8 = undefined;
            const awname = std.fmt.bufPrint(&wbuf, "assoc{d}_w", .{j}) catch break;
            const w: u8 = @truncate(readInt(child, awname, 128));

            loom.relinkByTagWithWeight(src, atag, w);
        }
    }
    return restored;
}
