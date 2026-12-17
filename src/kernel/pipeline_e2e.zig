const std = @import("std");
const testing = std.testing;

const ingress = @import("../net/ingress_ring.zig");
const task_queue = @import("task_queue.zig");
const engine = @import("../chain/engine.zig");
const sector_cache = @import("sector_cache.zig");
const watchdog = @import("watchdog.zig");

pub const PipelineMetrics = struct {
    packets_processed: u64 = 0,
    tasks_dispatched: u64 = 0,
    consensus_updates: u64 = 0,
    sector_hits: u64 = 0,
    sector_misses: u64 = 0,
    watchdog_kicks: u64 = 0,
    initial_wdt_interval_ms: u64 = 0,
    peak_wdt_interval_ms: u64 = 0,
    quiescent_wdt_interval_ms: u64 = 0,
    lock_retries: u64 = 0,
};

/// High-throughput simulated worker pipeline executing the Reese & Qwen End-to-End Task.
/// Exercises all 5 newly co-engineered kernel subsystems in a unified operational loop:
/// IngressPacketRing -> LockFreeTaskQueue -> OptimisticSeqLock -> SectorCache -> AdaptiveWatchdogTimer.
pub fn runE2ETask(num_transactions: usize) PipelineMetrics {
    var metrics = PipelineMetrics{};

    var rx_ring = ingress.IngressPacketRing.init();
    var ap_queue = task_queue.LockFreeTaskQueue.init();
    var seq_lock = engine.OptimisticSeqLock{};
    var cache = sector_cache.SectorCache.init();
    var wdt = watchdog.AdaptiveWatchdogTimer.init();

    metrics.initial_wdt_interval_ms = wdt.adaptInterval(0); // Quiescent baseline: 150ms

    // Pre-populate state root sectors in cache (LBA 100..107)
    const dummy_sector = [_]u8{0xAA} ** 512;
    for (100..108) |lba| {
        _ = cache.insert(lba, &dummy_sector);
    }

    var remaining_tx: usize = num_transactions;
    var tx_id: u32 = 0;
    var now_sim_ms: u64 = 1000;

    var shared_block_height: u64 = 10_000;
    var shared_tx_count: u64 = 0;

    while (remaining_tx > 0 or !ap_queue.isEmpty() or !rx_ring.isEmpty()) {
        // Step 1: Ingress packet ring buffering
        while (remaining_tx > 0) {
            const enq_ok = rx_ring.enqueue(180, now_sim_ms * 1_000_000, 0, tx_id);
            if (!enq_ok) break; // Ring full (backpressure applied)
            remaining_tx -= 1;
            tx_id += 1;
        }

        // Step 2: Dynamic Watchdog scaling based on pending workload
        const pending_load: u32 = @intCast(ap_queue.count() + remaining_tx);
        const current_interval = wdt.adaptInterval(pending_load);
        if (metrics.peak_wdt_interval_ms == 0 or current_interval < metrics.peak_wdt_interval_ms) {
            metrics.peak_wdt_interval_ms = current_interval;
        }

        // Step 3: Dequeue ingress packets and dispatch to AP Core Task Queue (only if queue has space)
        while (!ap_queue.isFull()) {
            const slot = rx_ring.dequeue() orelse break;
            metrics.packets_processed += 1;
            const task = task_queue.TaskEntry{
                .task_id = slot.buffer_idx,
                .priority = 1,
                .entry_fn = null,
            };
            _ = ap_queue.push(task);
            metrics.tasks_dispatched += 1;
        }

        // Step 4: AP Worker executes tasks from LockFreeTaskQueue
        while (ap_queue.pop()) |task| {
            // Read consensus state under OptimisticSeqLock
            var seq = seq_lock.readBegin();
            var read_height = shared_block_height;
            var read_count = shared_tx_count;
            while (seq_lock.readRetry(seq)) {
                metrics.lock_retries += 1;
                seq = seq_lock.readBegin();
                read_height = shared_block_height;
                read_count = shared_tx_count;
            }

            // Verify read state consistency
            if (read_height < 10_000 or read_count > shared_tx_count) {
                metrics.lock_retries += 1;
            }

            // Commit state transition under SeqLock writer lock
            seq_lock.writeBegin();
            shared_tx_count += 1;
            if (shared_tx_count % 100 == 0) {
                shared_block_height += 1;
            }
            seq_lock.writeEnd();
            metrics.consensus_updates += 1;

            // Buffer block and state leaf writes to SectorCache
            const target_lba: u64 = 100 + (task.task_id % 16);
            if (cache.lookup(target_lba)) |line| {
                metrics.sector_hits += 1;
                line.data[0] = @truncate(task.task_id);
                cache.markDirty(target_lba);
            } else {
                metrics.sector_misses += 1;
                var new_data = [_]u8{0} ** 512;
                new_data[0] = @truncate(task.task_id);
                _ = cache.insert(target_lba, &new_data);
                cache.markDirty(target_lba);
            }

            // Advance simulation clock and kick watchdog
            now_sim_ms += 2;
            if (wdt.shouldKick(now_sim_ms)) {
                wdt.kick(now_sim_ms);
                metrics.watchdog_kicks += 1;
            }
        }
    }

    metrics.quiescent_wdt_interval_ms = wdt.adaptInterval(0);
    return metrics;
}

test "Reese and Qwen End-to-End Pipeline Task Verification" {
    const total_tx: usize = 1_000;
    const metrics = runE2ETask(total_tx);

    // Verify all transactions traversed the pipeline
    try testing.expectEqual(@as(u64, total_tx), metrics.packets_processed);
    try testing.expectEqual(@as(u64, total_tx), metrics.consensus_updates);

    // Verify SectorCache hit ratio under localized LBA access
    try testing.expect(metrics.sector_hits > 0);
    try testing.expect(metrics.sector_misses > 0);
    try testing.expect(metrics.sector_hits > metrics.sector_misses);

    // Verify AdaptiveWatchdog scaled from 150ms quiescent down to 50ms peak
    try testing.expectEqual(@as(u64, 150), metrics.initial_wdt_interval_ms);
    try testing.expectEqual(@as(u64, 50), metrics.peak_wdt_interval_ms);
    try testing.expectEqual(@as(u64, 150), metrics.quiescent_wdt_interval_ms);
    try testing.expect(metrics.watchdog_kicks > 0);
}
