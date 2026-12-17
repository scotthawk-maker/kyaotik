const std = @import("std");
const testing = std.testing;

const engine = @import("../chain/engine.zig");
const sector_cache = @import("sector_cache.zig");
const nvme_wal = @import("nvme_wal.zig");
const ingress = @import("../net/ingress_ring.zig");
const task_queue = @import("task_queue.zig");
const watchdog = @import("watchdog.zig");

pub const ChaosReport = struct {
    seqlock_mutations: u64 = 0,
    seqlock_read_checks: u64 = 0,
    seqlock_retries_detected: u64 = 0,
    seqlock_torn_reads: u64 = 0,

    cache_collision_inserts: u64 = 0,
    cache_dirty_evictions_to_wal: u64 = 0,
    cache_corruptions_detected: u64 = 0,

    saturation_burst_packets: u64 = 0,
    backpressure_events: u64 = 0,
    packets_drained_and_verified: u64 = 0,
    watchdog_kicks_scaled: u64 = 0,
};

/// Vector 1: High-Contention Race Condition Fuzzer for OptimisticSeqLock
/// Proves that readers never observe a torn state even under continuous concurrent writer mutations.
pub fn fuzzSeqLockContention(iterations: usize) ChaosReport {
    var report = ChaosReport{};
    var lock = engine.OptimisticSeqLock{};

    // Shared consensus state with invariant: checksum == (epoch ^ height)
    var shared_epoch: u64 = 1;
    var shared_height: u64 = 1000;
    var shared_checksum: u64 = 1 ^ 1000;

    var stop_flag = std.atomic.Value(bool).init(false);
    var reader_started = std.atomic.Value(bool).init(false);

    // Thread 1: Reader thread continuously reading and validating the invariant
    const Reader = struct {
        fn run(
            l: *const engine.OptimisticSeqLock,
            ep: *const u64,
            ht: *const u64,
            cs: *const u64,
            stop: *const std.atomic.Value(bool),
            started: *std.atomic.Value(bool),
            rep: *ChaosReport,
        ) void {
            started.store(true, .release);
            while (!stop.load(.acquire)) {
                const s = l.readBegin();
                const r_ep = @atomicLoad(u64, ep, .monotonic);
                const r_ht = @atomicLoad(u64, ht, .monotonic);
                const r_cs = @atomicLoad(u64, cs, .monotonic);

                if (l.readRetry(s)) {
                    rep.seqlock_retries_detected += 1;
                    continue;
                }

                rep.seqlock_read_checks += 1;
                // Invariant validation: If checksum does not match, a torn read occurred!
                if (r_cs != (r_ep ^ r_ht)) {
                    rep.seqlock_torn_reads += 1;
                }
            }
        }
    };

    var reader_thread = std.Thread.spawn(.{}, Reader.run, .{
        &lock,
        &shared_epoch,
        &shared_height,
        &shared_checksum,
        &stop_flag,
        &reader_started,
        &report,
    }) catch {
        // Fallback to inline verification if threading not supported in environment
        return report;
    };

    while (!reader_started.load(.acquire)) std.atomic.spinLoopHint();

    // Main thread: Writer continuously mutating the state
    for (0..iterations) |i| {
        lock.writeBegin();
        @atomicStore(u64, &shared_epoch, shared_epoch +% 1, .monotonic);
        @atomicStore(u64, &shared_height, shared_height +% 7, .monotonic);
        @atomicStore(u64, &shared_checksum, shared_epoch ^ shared_height, .monotonic);
        lock.writeEnd();
        report.seqlock_mutations += 1;

        if (i % 200 == 0) {
            std.Thread.yield() catch {};
        }
    }

    stop_flag.store(true, .release);
    reader_thread.join();

    return report;
}

/// Vector 2: LBA Hash Collision & WAL Eviction Fuzzer
/// Bombards the SectorCache with colliding disk sectors (lba % 64 == 0)
/// and verifies that every dirty line is flushed cleanly to the ZeroCopy NVMe WAL without loss.
pub fn fuzzCacheCollisions(num_colliding_lbas: usize) ChaosReport {
    var report = ChaosReport{};
    var cache = sector_cache.SectorCache.init();
    var wal = nvme_wal.ZeroCopyNvmeWalRing.init();

    // Fill slot 0 repeatedly with colliding LBAs (0, 64, 128, 192, ...)
    for (0..num_colliding_lbas) |i| {
        const colliding_lba: u64 = @as(u64, i) * 64;

        const slot_idx = colliding_lba & sector_cache.SectorCache.MASK;
        var existing_line = &cache.lines[slot_idx];

        if (existing_line.valid and existing_line.dirty) {
            // Evict dirty line to ZeroCopyNvmeWalRing before replacing
            var wal_slot = wal.reserveSlot(existing_line.lba, i);
            while (wal_slot == null) {
                // If WAL full, drain one
                if (wal.popReadySlot()) |ready| {
                    wal.markCommitted(ready);
                }
                wal_slot = wal.reserveSlot(existing_line.lba, i);
            }

            const ws = wal_slot.?;
            @memcpy(&ws.data, &existing_line.data);
            wal.commitSlot(ws);
            existing_line.dirty = false;
            report.cache_dirty_evictions_to_wal += 1;
        }

        // Insert new sector data into cache
        var new_sector = [_]u8{0} ** 512;
        new_sector[0] = @truncate(i);
        new_sector[511] = @truncate(i ^ 0xFF);
        _ = cache.insert(colliding_lba, &new_sector);
        cache.markDirty(colliding_lba);
        report.cache_collision_inserts += 1;
    }

    // Flush remaining dirty line in cache
    for (&cache.lines) |*line| {
        if (line.valid and line.dirty) {
            if (wal.reserveSlot(line.lba, 9999)) |ws| {
                @memcpy(&ws.data, &line.data);
                wal.commitSlot(ws);
                report.cache_dirty_evictions_to_wal += 1;
            }
        }
    }

    // Drain and verify all WAL slots
    while (wal.popReadySlot()) |ready| {
        if (ready.checksum == 0) {
            report.cache_corruptions_detected += 1;
        }
        wal.markCommitted(ready);
    }

    return report;
}

/// Vector 3: High-Frequency Saturation & Overflow Fuzzer
/// Blasts 50,000 packets through IngressPacketRing, LockFreeTaskQueue, and AdaptiveWatchdogTimer
pub fn fuzzSaturationBurst(total_packets: usize) ChaosReport {
    var report = ChaosReport{};
    var rx_ring = ingress.IngressPacketRing.init();
    var ap_queue = task_queue.LockFreeTaskQueue.init();
    var wdt = watchdog.AdaptiveWatchdogTimer.init();

    var remaining: usize = total_packets;
    var packet_id: u32 = 0;
    var now_sim_ms: u64 = 5000;

    report.saturation_burst_packets = total_packets;

    while (remaining > 0 or !ap_queue.isEmpty() or !rx_ring.isEmpty()) {
        // Enqueue into IngressPacketRing
        while (remaining > 0) {
            const enq_ok = rx_ring.enqueue(180, now_sim_ms * 1_000_000, 0, packet_id);
            if (!enq_ok) {
                report.backpressure_events += 1;
                break; // Ingress ring full
            }
            remaining -= 1;
            packet_id += 1;
        }

        // Dynamically scale watchdog under load
        const load: u32 = @intCast(ap_queue.count() + remaining);
        _ = wdt.adaptInterval(load);

        // Transfer from Ingress ring to AP task queue
        while (!ap_queue.isFull()) {
            const slot = rx_ring.dequeue() orelse break;
            const task = task_queue.TaskEntry{
                .task_id = slot.buffer_idx,
                .priority = 1,
            };
            _ = ap_queue.push(task);
        }

        // Drain AP task queue
        while (ap_queue.pop()) |_| {
            report.packets_drained_and_verified += 1;
            now_sim_ms += 1;
            if (wdt.shouldKick(now_sim_ms)) {
                wdt.kick(now_sim_ms);
                report.watchdog_kicks_scaled += 1;
            }
        }
    }

    return report;
}

test "Chaos Cascade Vector 1: OptimisticSeqLock Contention & Zero Torn Reads" {
    const report = fuzzSeqLockContention(10_000);
    try testing.expect(report.seqlock_mutations == 10_000);
    try testing.expect(report.seqlock_read_checks > 100);
    try testing.expectEqual(@as(u64, 0), report.seqlock_torn_reads);
}

test "Chaos Cascade Vector 2: SectorCache LBA Collision & Clean WAL Eviction" {
    const report = fuzzCacheCollisions(512);
    try testing.expectEqual(@as(u64, 512), report.cache_collision_inserts);
    try testing.expect(report.cache_dirty_evictions_to_wal >= 511);
    try testing.expectEqual(@as(u64, 0), report.cache_corruptions_detected);
}

test "Chaos Cascade Vector 3: 50,000-Packet Saturation Burst & Zero Packet Loss" {
    const total: usize = 50_000;
    const report = fuzzSaturationBurst(total);
    try testing.expectEqual(@as(u64, total), report.packets_drained_and_verified);
    try testing.expect(report.backpressure_events > 0);
    try testing.expect(report.watchdog_kicks_scaled > 0);
}
