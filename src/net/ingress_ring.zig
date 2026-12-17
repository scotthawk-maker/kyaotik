const std = @import("std");

/// Line-rate Zero-Copy Ingress Packet Ring co-designed by Reese & Qwen Coder
/// for AMD Zen 4 Ring-0 NIC drivers and UDP KAAWP network stacks.
/// Cacheline-isolated Producer (head) and Consumer (tail) with power-of-2 capacity.
pub const IngressPacketRing = struct {
    pub const CAPACITY: usize = 64;
    pub const MASK: usize = CAPACITY - 1;

    pub const Slot = struct {
        packet_len: u16,
        rx_timestamp_ns: u64,
        flags: u16,
        buffer_idx: u32,
    };

    // Producer cache line (Core / NIC writes)
    head: std.atomic.Value(u32) align(64) = std.atomic.Value(u32).init(0),
    _pad_head: [60]u8 = [_]u8{0} ** 60,

    // Consumer cache line (Worker core reads)
    tail: std.atomic.Value(u32) align(64) = std.atomic.Value(u32).init(0),
    _pad_tail: [60]u8 = [_]u8{0} ** 60,

    // Ring slots aligned to 64 bytes
    slots: [CAPACITY]Slot align(64) = [_]Slot{.{
        .packet_len = 0,
        .rx_timestamp_ns = 0,
        .flags = 0,
        .buffer_idx = 0,
    }} ** CAPACITY,

    pub fn init() IngressPacketRing {
        return .{};
    }

    pub fn enqueue(self: *IngressPacketRing, packet_len: u16, rx_timestamp_ns: u64, flags: u16, buffer_idx: u32) bool {
        const head = self.head.load(.acquire);
        const tail = self.tail.load(.acquire);
        if ((head -% tail) >= CAPACITY) {
            return false; // Ring full
        }

        const idx = head & MASK;
        self.slots[idx] = .{
            .packet_len = packet_len,
            .rx_timestamp_ns = rx_timestamp_ns,
            .flags = flags,
            .buffer_idx = buffer_idx,
        };

        self.head.store(head +% 1, .release);
        return true;
    }

    pub fn dequeue(self: *IngressPacketRing) ?Slot {
        const tail = self.tail.load(.acquire);
        const head = self.head.load(.acquire);
        if (tail == head) {
            return null; // Ring empty
        }

        const idx = tail & MASK;
        const slot = self.slots[idx];
        self.tail.store(tail +% 1, .release);
        return slot;
    }

    pub fn count(self: *const IngressPacketRing) usize {
        const head = self.head.load(.acquire);
        const tail = self.tail.load(.acquire);
        return @intCast(head -% tail);
    }

    pub fn isFull(self: *const IngressPacketRing) bool {
        return self.count() >= CAPACITY;
    }

    pub fn isEmpty(self: *const IngressPacketRing) bool {
        return self.count() == 0;
    }
};
