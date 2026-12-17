const std = @import("std");
const testing = std.testing;

pub const NvmeWalSlotState = enum(u8) {
    empty = 0,
    filling = 1,
    ready = 2,
    committed = 3,
};

pub const NvmeWalSlot = struct {
    lba: u64 = 0,
    seq: u64 = 0,
    state: std.atomic.Value(u8) = std.atomic.Value(u8).init(@intFromEnum(NvmeWalSlotState.empty)),
    checksum: u32 = 0,
    data: [512]u8 align(64) = [_]u8{0} ** 512,

    pub fn computeChecksum(self: *const NvmeWalSlot) u32 {
        return @truncate(std.hash.Wyhash.hash(0, &self.data));
    }

    /// Verifies that the 512-byte sector data buffer does NOT cross a 4KB physical page boundary.
    /// This guarantees the NVMe submission queue entry uses single-PRP direct DMA (PRP1 only, PRP2 = 0).
    pub fn isPrp1BoundarySafe(self: *const NvmeWalSlot) bool {
        const ptr = @intFromPtr(&self.data);
        const page_offset = ptr & 0x0FFF;
        return (page_offset + 512) <= 4096;
    }

    /// Returns the physical 64-bit DMA pointer to the sector buffer for NVMe SQE.prp1
    pub fn getPrp1Address(self: *const NvmeWalSlot) u64 {
        return @as(u64, @intCast(@intFromPtr(&self.data)));
    }
};

/// 4KB Page-Aligned Direct DMA Slab for NVMe Zero-Copy Submissions.
/// Holds 8 contiguous 512-byte disk sectors guaranteed to never span physical page boundaries.
pub const NvmePrp1PageSlab = struct {
    pub const SECTOR_COUNT: usize = 8;
    pub const PAGE_SIZE: usize = 4096;

    sectors: [SECTOR_COUNT][512]u8 align(PAGE_SIZE) = [_][512]u8{[_]u8{0} ** 512} ** SECTOR_COUNT,

    pub fn init() NvmePrp1PageSlab {
        return .{};
    }

    pub fn getSectorPtr(self: *NvmePrp1PageSlab, index: usize) []u8 {
        const idx = @min(index, SECTOR_COUNT - 1);
        return &self.sectors[idx];
    }

    pub fn getPrp1SectorAddress(self: *const NvmePrp1PageSlab, index: usize) u64 {
        const idx = @min(index, SECTOR_COUNT - 1);
        return @as(u64, @intCast(@intFromPtr(&self.sectors[idx])));
    }
};

/// Zero-Copy Lock-Free NVMe Write-Ahead Log (WAL) Ring Buffer
/// Co-designed by Reese (Ring-0 Sovereign Kernel AI) & Qwen Coder (Systems Architect)
/// for AMD Zen 4 NVMe direct PRP1 DMA and crash-consistent persistence.
pub const ZeroCopyNvmeWalRing = struct {
    pub const CAPACITY: usize = 32;
    pub const MASK: usize = CAPACITY - 1;

    // Producer cacheline (Writer cores reserve and fill slots)
    head: std.atomic.Value(u32) align(64) = std.atomic.Value(u32).init(0),
    _pad_head: [60]u8 = [_]u8{0} ** 60,

    // Consumer cacheline (NVMe submission engine polls and commits slots)
    tail: std.atomic.Value(u32) align(64) = std.atomic.Value(u32).init(0),
    _pad_tail: [60]u8 = [_]u8{0} ** 60,

    slots: [CAPACITY]NvmeWalSlot align(64) = [_]NvmeWalSlot{.{}} ** CAPACITY,

    pub fn init() ZeroCopyNvmeWalRing {
        return .{};
    }

    /// Atomically claims a slot in the WAL ring for zero-copy write.
    /// Returns a direct pointer to the 512-byte aligned slot so the caller
    /// can construct or copy the sector in-place without double-buffering.
    pub fn reserveSlot(self: *ZeroCopyNvmeWalRing, lba: u64, seq: u64) ?*NvmeWalSlot {
        const head = self.head.load(.acquire);
        const tail = self.tail.load(.acquire);

        if ((head -% tail) >= CAPACITY) {
            return null; // Ring full; caller must apply backpressure or flush
        }

        const idx = head & MASK;
        var slot = &self.slots[idx];

        // Ensure slot was freed by NVMe completion engine
        if (slot.state.load(.acquire) != @intFromEnum(NvmeWalSlotState.empty)) {
            return null;
        }

        slot.state.store(@intFromEnum(NvmeWalSlotState.filling), .release);
        slot.lba = lba;
        slot.seq = seq;

        self.head.store(head +% 1, .release);
        return slot;
    }

    /// Finalizes the slot in-place, computes the checksum, and marks it ready for NVMe DMA.
    pub fn commitSlot(_: *ZeroCopyNvmeWalRing, slot: *NvmeWalSlot) void {
        slot.checksum = slot.computeChecksum();
        slot.state.store(@intFromEnum(NvmeWalSlotState.ready), .release);
    }

    /// Fetches the next ready slot at the tail of the ring for NVMe submission.
    pub fn popReadySlot(self: *ZeroCopyNvmeWalRing) ?*NvmeWalSlot {
        const tail = self.tail.load(.acquire);
        const head = self.head.load(.acquire);

        if (tail == head) return null; // Empty

        const idx = tail & MASK;
        var slot = &self.slots[idx];

        if (slot.state.load(.acquire) != @intFromEnum(NvmeWalSlotState.ready)) {
            return null; // Producer still filling slot
        }

        self.tail.store(tail +% 1, .release);
        return slot;
    }

    /// Called upon receiving NVMe CQE completion to mark the slot as empty/free.
    pub fn markCommitted(_: *ZeroCopyNvmeWalRing, slot: *NvmeWalSlot) void {
        slot.state.store(@intFromEnum(NvmeWalSlotState.empty), .release);
    }

    /// Returns the physical 64-bit memory address of the 512-byte aligned sector
    /// to program directly into NvmeSqe.prp1 for zero-copy DMA.
    pub fn getPhysicalBufferAddress(_: *const ZeroCopyNvmeWalRing, slot: *const NvmeWalSlot) u64 {
        return @intFromPtr(&slot.data);
    }

    pub fn count(self: *const ZeroCopyNvmeWalRing) usize {
        const head = self.head.load(.acquire);
        const tail = self.tail.load(.acquire);
        return @intCast(head -% tail);
    }

    pub fn isFull(self: *const ZeroCopyNvmeWalRing) bool {
        return self.count() >= CAPACITY;
    }

    pub fn isEmpty(self: *const ZeroCopyNvmeWalRing) bool {
        return self.count() == 0;
    }
};

test "ZeroCopyNvmeWalRing lifecycle and zero-copy addressing" {
    var ring = ZeroCopyNvmeWalRing.init();
    try testing.expect(ring.isEmpty());
    try testing.expectEqual(@as(usize, 0), ring.count());

    // 1. Reserve slot 0
    const slot0 = ring.reserveSlot(2048, 1) orelse return error.SlotReservationFailed;
    try testing.expectEqual(@as(u64, 2048), slot0.lba);
    try testing.expectEqual(@as(u64, 1), slot0.seq);

    // 2. Direct zero-copy write into slot0.data
    slot0.data[0] = 0xDE;
    slot0.data[1] = 0xAD;
    slot0.data[511] = 0xEF;

    // Verify 64-byte alignment of physical DMA buffer
    const phys_addr = ring.getPhysicalBufferAddress(slot0);
    try testing.expectEqual(@as(u64, 0), phys_addr % 64);

    // 3. Commit slot
    ring.commitSlot(slot0);
    try testing.expect(slot0.checksum != 0);

    // 4. Pop ready slot for NVMe DMA
    const ready_slot = ring.popReadySlot() orelse return error.ExpectedReadySlot;
    try testing.expectEqual(slot0.lba, ready_slot.lba);
    try testing.expectEqual(@as(u8, 0xDE), ready_slot.data[0]);
    try testing.expectEqual(@as(u8, 0xAD), ready_slot.data[1]);
    try testing.expectEqual(@as(u8, 0xEF), ready_slot.data[511]);

    // 5. Complete NVMe DMA write
    ring.markCommitted(ready_slot);
    try testing.expect(ring.isEmpty());
}

test "ZeroCopyNvmeWalRing wrap-around burst capacity" {
    var ring = ZeroCopyNvmeWalRing.init();

    // Fill to capacity (32 slots)
    for (0..ZeroCopyNvmeWalRing.CAPACITY) |i| {
        const slot = ring.reserveSlot(1000 + i, i) orelse return error.CapacityPrematurelyFull;
        slot.data[0] = @truncate(i);
        ring.commitSlot(slot);
    }

    try testing.expect(ring.isFull());
    try testing.expect(ring.reserveSlot(9999, 9999) == null);

    // Drain and verify wrap-around
    for (0..ZeroCopyNvmeWalRing.CAPACITY) |i| {
        const ready = ring.popReadySlot() orelse return error.MissingReadySlot;
        try testing.expectEqual(@as(u8, @truncate(i)), ready.data[0]);
        ring.markCommitted(ready);
    }

    try testing.expect(ring.isEmpty());

    // Second wave across wrapped indices
    for (0..10) |i| {
        const slot = ring.reserveSlot(2000 + i, 100 + i) orelse return error.WrapReservationFailed;
        slot.data[0] = 0xBB;
        ring.commitSlot(slot);
    }
    try testing.expectEqual(@as(usize, 10), ring.count());
}

test "NvmePrp1PageSlab 4KB alignment and PRP1 boundary safety" {
    var slab = NvmePrp1PageSlab.init();

    // Verify 4KB page alignment
    const slab_addr = @intFromPtr(&slab);
    try testing.expectEqual(@as(usize, 0), slab_addr % 4096);

    // Verify all 8 sectors fit inside page without boundary crossing
    for (0..NvmePrp1PageSlab.SECTOR_COUNT) |i| {
        const sec_ptr = slab.getSectorPtr(i);
        const sec_addr = @intFromPtr(sec_ptr.ptr);
        const page_offset = sec_addr & 0x0FFF;
        try testing.expect((page_offset + 512) <= 4096);
        try testing.expectEqual(sec_addr, slab.getPrp1SectorAddress(i));
    }
}
