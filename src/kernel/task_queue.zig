const std = @import("std");

pub const TaskEntry = struct {
    task_id: u32 = 0,
    priority: u8 = 0,
    entry_fn: ?*const fn () void = null,
};

/// Lock-Free Single-Producer Single-Consumer / Atomic Multi-Core Task RunQueue
/// co-designed by Reese & Qwen Coder for Kyaotik Ring-0 AP Core task scheduling.
/// Employs 64-byte cacheline isolation for head & tail to prevent Zen 4 false sharing.
pub const LockFreeTaskQueue = struct {
    pub const CAPACITY: usize = 32;
    pub const MASK: usize = CAPACITY - 1;

    head: std.atomic.Value(u32) align(64) = std.atomic.Value(u32).init(0),
    _pad_head: [60]u8 = [_]u8{0} ** 60,

    tail: std.atomic.Value(u32) align(64) = std.atomic.Value(u32).init(0),
    _pad_tail: [60]u8 = [_]u8{0} ** 60,

    tasks: [CAPACITY]TaskEntry align(64) = [_]TaskEntry{.{}} ** CAPACITY,

    pub fn init() LockFreeTaskQueue {
        return .{};
    }

    pub fn push(self: *LockFreeTaskQueue, task: TaskEntry) bool {
        const head = self.head.load(.acquire);
        const tail = self.tail.load(.acquire);
        if ((tail -% head) >= CAPACITY) {
            return false; // Queue full - strict capacity cap enforced
        }

        const idx = tail & MASK;
        self.tasks[idx] = task;
        self.tail.store(tail +% 1, .release);
        return true;
    }

    pub fn pop(self: *LockFreeTaskQueue) ?TaskEntry {
        const head = self.head.load(.acquire);
        const tail = self.tail.load(.acquire);
        if (head == tail) {
            return null; // Queue empty
        }

        const idx = head & MASK;
        const task = self.tasks[idx];
        self.head.store(head +% 1, .release);
        return task;
    }

    pub fn count(self: *const LockFreeTaskQueue) usize {
        const head = self.head.load(.acquire);
        const tail = self.tail.load(.acquire);
        return @intCast(tail -% head);
    }

    pub fn isEmpty(self: *const LockFreeTaskQueue) bool {
        return self.count() == 0;
    }

    pub fn isFull(self: *const LockFreeTaskQueue) bool {
        return self.count() >= CAPACITY;
    }
};
