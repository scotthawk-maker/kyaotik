//! On-disk key-block log for the archive node (docs/POW_V2_DESIGN.md, "Option 2").
//!
//! Four 512-byte sectors per height at START_LBA + 4 * height: the key-block and its body.
//! State is event-sourced: on boot the log is replayed through engine.applyKeyBlock, which
//! re-verifies every block and rebuilds accounts, supply, state root, difficulty window and
//! caches exactly. Writes go through BlockDevice.writeSectors, so they only ever land on a
//! disk Kyaotik owns (the Minisforum's NVMe is never touched).

const std = @import("std");
const engine_mod = @import("../chain/engine.zig");
const types = @import("../chain/types.zig");
const wire_mod = @import("../net/wire.zig");
const storage_mod = @import("storage.zig");

/// Past the last model slot (LBA 406978560, ~194 GiB). LBA 65536 overlapped the appliance ESP
/// and, beyond height 16384, model slots 0 and 1. A disk too small for this range simply
/// fails the sector I/O, so the log does not persist there.
pub const START_LBA: u64 = storage_mod.MODEL_SLOT_CUSTOM_LBA + storage_mod.MODEL_SLOT_SECTORS_32GB;
pub const SECTORS_PER_BLOCK: u64 = 4;
pub const CAPACITY: u64 = 1 << 20; // heights; 4 x 2^20 sectors = 2 GB, ~24 days of 2 s blocks
comptime {
    if (START_LBA < storage_mod.MODEL_SLOT_CUSTOM_LBA + storage_mod.MODEL_SLOT_SECTORS_32GB)
        @compileError("block_log must not overlap the model slots or the appliance ESP");
}
pub const MAGIC: u32 = 0x324C424B; // 'KBL2'
pub const RECORD_LEN: usize = 512 * SECTORS_PER_BLOCK;

const PKT_LEN = wire_mod.DUAL_CADENCE_PACKET_SIZE;
const TX_LEN = types.TX_WIRE_SIZE;
// Record layout: magic (4) | height (8) | key hash (32) | KaosKeyBlockPacket (216) |
//                tx_count x 180-byte txs | ... | CRC32 of everything before it (last 4 bytes)
const OFF_HEIGHT = 4;
const OFF_HASH = 12;
const OFF_PKT = 44;
const OFF_BODY = OFF_PKT + PKT_LEN;
const OFF_CRC = RECORD_LEN - 4;

comptime {
    if (OFF_BODY + types.MAX_BLOCK_TXS * TX_LEN > OFF_CRC) @compileError("block record overflow");
}

pub const Block = struct {
    header: types.KeyBlockHeader,
    body: engine_mod.BlockBody,
};

pub fn lbaFor(height: u64) ?u64 {
    return if (height < CAPACITY) START_LBA + height * SECTORS_PER_BLOCK else null;
}

pub fn encode(header: *const types.KeyBlockHeader, body: []const types.Transaction) [RECORD_LEN]u8 {
    var rec = [_]u8{0} ** RECORD_LEN;
    std.mem.writeInt(u32, rec[0..4], MAGIC, .little);
    std.mem.writeInt(u64, rec[OFF_HEIGHT..][0..8], header.epoch_height, .little);
    @memcpy(rec[OFF_HASH..][0..32], &header.computeHash());
    const pkt = wire_mod.KaosKeyBlockPacket.fromHeader(header);
    @memcpy(rec[OFF_PKT..][0..PKT_LEN], std.mem.asBytes(&pkt));
    for (body[0..@min(body.len, types.MAX_BLOCK_TXS)], 0..) |*tx, i| {
        @memcpy(rec[OFF_BODY + i * TX_LEN ..][0..TX_LEN], &tx.encodeWire());
    }
    std.mem.writeInt(u32, rec[OFF_CRC..][0..4], std.hash.Crc32.hash(rec[0..OFF_CRC]), .little);
    return rec;
}

/// The key-block and body stored for `height`, or null for an empty, corrupt or mismatched
/// record (including a body that does not match the header's tx_root).
pub fn decode(rec: *const [RECORD_LEN]u8, height: u64) ?Block {
    if (std.mem.readInt(u32, rec[0..4], .little) != MAGIC) return null;
    if (std.mem.readInt(u32, rec[OFF_CRC..][0..4], .little) != std.hash.Crc32.hash(rec[0..OFF_CRC])) return null;
    if (std.mem.readInt(u64, rec[OFF_HEIGHT..][0..8], .little) != height) return null;
    var pkt: wire_mod.KaosKeyBlockPacket = undefined;
    @memcpy(std.mem.asBytes(&pkt), rec[OFF_PKT..][0..PKT_LEN]);
    const header = pkt.toHeader();
    if (header.epoch_height != height or header.tx_count > types.MAX_BLOCK_TXS) return null;
    if (!std.mem.eql(u8, &header.computeHash(), rec[OFF_HASH..][0..32])) return null;
    var body = engine_mod.BlockBody{ .len = header.tx_count };
    for (0..body.len) |i| body.txs[i] = types.Transaction.decodeWire(rec[OFF_BODY + i * TX_LEN ..][0..TX_LEN]);
    if (!std.mem.eql(u8, &types.computeTxRoot(body.slice()), &header.tx_root)) return null;
    return .{ .header = header, .body = body };
}

pub fn read(dev: *storage_mod.BlockDevice, height: u64) ?Block {
    const lba = lbaFor(height) orelse return null;
    var rec: [RECORD_LEN]u8 = undefined;
    for (0..SECTORS_PER_BLOCK) |i| {
        if (!dev.readSectors(lba + i, rec[i * 512 ..][0..512])) return null;
    }
    return decode(&rec, height);
}

fn store(ctx: *anyopaque, header: *const types.KeyBlockHeader, body: []const types.Transaction) void {
    const dev: *storage_mod.BlockDevice = @ptrCast(@alignCast(ctx));
    const lba = lbaFor(header.epoch_height) orelse return;
    const rec = encode(header, body);
    // Header sector last: a torn write leaves a record that fails its CRC
    var i: usize = SECTORS_PER_BLOCK;
    while (i > 0) {
        i -= 1;
        _ = dev.writeSectors(lba + i, rec[i * 512 ..][0..512]);
    }
}

fn erase(ctx: *anyopaque, height: u64) void {
    const dev: *storage_mod.BlockDevice = @ptrCast(@alignCast(ctx));
    const lba = lbaFor(height) orelse return;
    const zero = [_]u8{0} ** 512;
    _ = dev.writeSectors(lba, &zero); // the magic lives in the first sector
}

/// Persists every key-block the engine accepts from now on (and erases rolled-back ones).
pub fn attach(engine: *engine_mod.ConsensusEngine, dev: *storage_mod.BlockDevice) void {
    engine.key_block_log = .{ .ctx = dev, .store = store, .erase = erase };
}

/// Replays the log from the engine's next height until the first empty, corrupt, or
/// non-linking sector (e.g. a previous chain's leftovers). Returns the blocks applied.
/// Nothing is written back, and the future-drift check is skipped: these blocks passed it
/// when first accepted, and the RTC may not be NTP-synced yet at this point of boot.
pub fn replay(engine: *engine_mod.ConsensusEngine, dev: *storage_mod.BlockDevice) u64 {
    const saved_log = engine.key_block_log;
    const saved_clock = engine.wall_clock_ns;
    engine.key_block_log = null;
    engine.wall_clock_ns = null;
    defer {
        engine.key_block_log = saved_log;
        engine.wall_clock_ns = saved_clock;
    }

    var applied: u64 = 0;
    while (read(dev, engine.current_height + 1)) |blk| {
        engine.applyKeyBlockWithBody(&blk.header, blk.body.slice()) catch break;
        applied += 1;
    }
    engine.replayed_blocks = applied;
    return applied;
}
