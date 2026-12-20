//! Persistent AP worker pool. APs are launched ONCE (startupAllAPsNoWait) into an infinite loop
//! that parks on a generation counter via MONITOR/MWAIT (PAUSE fallback). Dispatch is then a single
//! atomic store + wake — no per-call UEFI firmware AP wake (the ~1ms × ~110/decision tax that
//! capped matvec at ~20% efficiency). Drop-in for llm.Pool.run.
//!
//! Ownership: once started, these APs belong to this pool forever. Other MP users (simd_mc,
//! llm_service.mpRun) must not run concurrently — they'd find the APs busy. Laya drives llm.pool
//! through here; the kaos_simd_multicore view is the only casualty and simply yields while active.
//!
//! Lost-wakeup safety: the park arms MONITOR on the counter, then re-reads it before MWAIT, so a
//! store landing in that window returns MWAIT immediately instead of sleeping forever.

const std = @import("std");
const mp_mod = @import("mp.zig");
const llm = @import("llm.zig");
const cpuid = @import("cpuid.zig");
const builtin = @import("builtin");

var g_started = false;
var g_stop = std.atomic.Value(bool).init(false); // set before kexec: every AP loop returns
var g_use_mwait = false;
pub var g_n_workers: usize = 0; // enabled APs (excludes the BSP)
var g_gen = std.atomic.Value(u64).init(0);
var g_done = std.atomic.Value(usize).init(0);
var g_job: ?*llm.MatvecJob = null;

fn cpuPause() void {
    asm volatile ("pause");
}

fn monitorArm(addr: *const anyopaque) void {
    asm volatile ("monitor"
        :
        : [a] "{rax}" (addr),
          [c] "{rcx}" (@as(u64, 0)),
          [d] "{rdx}" (@as(u64, 0)),
    );
}

fn mwaitEnter() void {
    asm volatile ("mwait"
        :
        : [a] "{rax}" (@as(u64, 0)), // hint 0, no interrupt-break needed (we wake on the store)
          [c] "{rcx}" (@as(u64, 0)),
    );
}

fn hasMonitor() bool {
    var eax: u32 = undefined;
    var ebx: u32 = undefined;
    var ecx: u32 = undefined;
    var edx: u32 = undefined;
    asm volatile ("cpuid"
        : [eax] "={eax}" (eax),
          [ebx] "={ebx}" (ebx),
          [ecx] "={ecx}" (ecx),
          [edx] "={edx}" (edx),
        : [leaf] "{eax}" (@as(u32, 1)),
          [sub] "{ecx}" (@as(u32, 0)),
    );
    return (ecx & (@as(u32, 1) << 3)) != 0; // CPUID.1:ECX.MONITOR[bit 3]
}

var g_has_dedicated_net_core = false;
/// AP 2 as a background-job core (long LAN downloads) so the BSP keeps serving HTTP. Only with
/// -Dnet-native-first: on the UEFI SNP path the NIC is BSP-only, so the core would sit idle.
var g_has_bg_core = false;
var g_ap_id_counter = std.atomic.Value(usize).init(1);
pub var g_ap_rsp: [64]usize = [_]usize{0} ** 64; // diagnostic: each AP stack pointer at entry
pub var g_core_state: [64]cpuid.CoreState = [_]cpuid.CoreState{.{}} ** 64; // each AP after its AVX setup
pub var g_bus_locks: [64]u64 = [_]u64{0} ** 64; // each AP's PMCx025 count after its last job

pub const NetPacket = struct {
    len: usize = 0,
    buf: [2048]u8 align(64) = undefined,
};

pub const SpscRxRing = SpscRing(256);
/// Single-producer (the network core) / single-consumer packet ring of `cap` slots.
pub fn SpscRing(comptime cap: usize) type {
    return struct {
    pub const CAPACITY: usize = cap;
    slots: [CAPACITY]NetPacket = [_]NetPacket{.{}} ** CAPACITY,
    write_idx: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    read_idx: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),

    pub fn push(self: *@This(), packet: []const u8) bool {
        const w = self.write_idx.load(.monotonic);
        if (w - self.read_idx.load(.acquire) >= CAPACITY) return false;
        const slot = &self.slots[w % CAPACITY];
        const copy_len = @min(packet.len, 2048);
        @memcpy(slot.buf[0..copy_len], packet[0..copy_len]);
        slot.len = copy_len;
        self.write_idx.store(w + 1, .release);
        return true;
    }

    /// Oldest packet, still owned by the ring: call release() once done with it (the producer may then reuse the slot).
    pub fn peek(self: *@This()) ?[]const u8 {
        const w = self.write_idx.load(.acquire);
        const r = self.read_idx.load(.monotonic);
        if (r >= w) return null;
        const slot = &self.slots[r % CAPACITY];
        return slot.buf[0..slot.len];
    }
    pub fn release(self: *@This()) void {
        _ = self.read_idx.fetchAdd(1, .release);
    }
    };
}

pub var global_rx_ring = SpscRxRing{};
/// ARP and TCP for the server: the BSP drains this ring first, so a UDP flood that fills
/// global_rx_ring cannot drop connection setup (a lost SYN costs the client a 1-3 s retransmit).
pub var global_rx_ring_prio = SpscRxRing{};

/// ARP, or TCP over IPv4/IPv6 (IPv6 without extension headers).
fn isPriority(f: []const u8) bool {
    if (f.len < 24) return false;
    return switch (rd16(f[12..14])) {
        0x0806 => true,
        0x0800 => f[23] == 6,
        0x86DD => f[20] == 6,
        else => false,
    };
}

// ---- One owner, software demux: the network core is the only reader of the NIC RX ring. The outbound HTTP
// client (http_client) gets its own ring instead of polling the NIC (which stole packets from the core and
// starved/wedged a LAN fetch, 2026-12-03).
pub var client_rx_ring = SpscRing(64){};
/// Local TCP port of the in-flight outbound connection (0 = none): its segments go to client_rx_ring.
pub var client_port = std.atomic.Value(u16).init(0);
/// While the client resolves a MAC, ARP replies are copied to both rings (the server answers ARP too).
pub var client_arp = std.atomic.Value(bool).init(false);
pub var g_net_client_packets = std.atomic.Value(u64).init(0);

fn rd16(b: []const u8) u16 {
    return (@as(u16, b[0]) << 8) | b[1];
}

/// Where a received frame goes: .client = only the client ring, .both = ARP reply wanted by both, .server.
fn classify(f: []const u8) enum { server, client, both } {
    if (f.len < 22) return .server;
    const et = rd16(f[12..14]);
    // While a client is armed (MAC resolve, udp_stage), it sees ARP too; the server keeps its copy and answers as usual.
    if (et == 0x0806) return if (client_arp.load(.acquire)) .both else .server;
    if (et != 0x0800 or f.len < 34 or (f[23] != 6 and f[23] != 17)) return .server; // IPv4 TCP or UDP (udp_stage binds its port)
    const ihl = @as(usize, f[14] & 0x0f) * 4;
    if (ihl < 20 or 14 + ihl + 4 > f.len) return .server;
    if ((rd16(f[20..22]) & 0x1FFF) != 0) return .server; // non-first fragment: no TCP header to read
    const cp = client_port.load(.acquire);
    return if (cp != 0 and rd16(f[14 + ihl + 2 ..][0..2]) == cp) .client else .server;
}

/// http_client transport hooks for the native NIC path.
pub fn clientPoll(dest: []u8) ?usize {
    const pkt = client_rx_ring.peek() orelse return null;
    defer client_rx_ring.release();
    const n = @min(pkt.len, dest.len);
    @memcpy(dest[0..n], pkt[0..n]);
    return n;
}
pub fn clientBindPort(port: u16) void {
    while (client_rx_ring.peek()) |_| client_rx_ring.release(); // drop leftovers of an earlier connection
    client_port.store(port, .release);
}
pub fn clientArpWatch(on: bool) void {
    client_arp.store(on, .release);
}
pub var g_net_worker_active = std.atomic.Value(bool).init(false);
pub var g_net_rx_packets = std.atomic.Value(u64).init(0);
pub var g_net_rx_bytes = std.atomic.Value(u64).init(0);
pub var g_net_rx_dropped = std.atomic.Value(u64).init(0);

// L2/L3 Kernel Cache-Locking: keeps the ~942 KB .text + ~487 KB hot .data pinned in Zen 4 L2/L3 cache
pub var g_kernel_image_base: usize = 0;
pub var g_kernel_image_bytes: usize = 1480704; // 1.41 MB active kernel span (.text + initialized .data)
pub var g_l3_cache_sweeps = std.atomic.Value(u64).init(0);

pub fn setKernelImageBounds(base: usize, bytes: usize) void {
    g_kernel_image_base = base;
    if (bytes > 0) g_kernel_image_bytes = bytes;
}

/// Touches 64 cache lines (4 KB page) per step with PREFETCHT0 (.locality = 3) so the kernel
/// stays permanently hot in L2 (1 MB/core) and L3 (64 MB) even during heavy LLM token generation.
inline fn stepKernelCacheWarm(cursor: *usize) void {
    const base = if (g_kernel_image_base != 0)
        g_kernel_image_base
    else
        (@intFromPtr(&apLoop) & ~@as(usize, 0xFFF));
    const span = if (g_kernel_image_base != 0) g_kernel_image_bytes else 512 * 1024;
    var off = cursor.*;
    var i: usize = 0;
    while (i < 64) : (i += 1) {
        if (off >= span) {
            off = 0;
            _ = g_l3_cache_sweeps.fetchAdd(1, .monotonic);
        }
        const ptr: [*]const u8 = @ptrFromInt(base + off);
        @prefetch(ptr, .{ .rw = .read, .locality = 3, .cache = .data });
        off += 64;
    }
    cursor.* = off;
}

pub var net_poll_rx_fn: ?*const fn (dest: []u8) ?usize = null;

fn netCoreLoop() void {
    g_net_worker_active.store(true, .release);
    var pkt_buf: [2048]u8 align(64) = undefined;
    var cache_cursor: usize = 0;
    var idle_ticks: u32 = 0;

    while (!g_stop.load(.monotonic)) {
        if (net_poll_rx_fn) |poll_fn| {
            if (poll_fn(&pkt_buf)) |rx_len| {
                if (rx_len > 0) {
                    const frame = pkt_buf[0..rx_len];
                    const dest = classify(frame);
                    _ = g_net_rx_packets.fetchAdd(1, .monotonic);
                    _ = g_net_rx_bytes.fetchAdd(rx_len, .monotonic);
                    if (dest != .server) {
                        if (client_rx_ring.push(frame)) {
                            _ = g_net_client_packets.fetchAdd(1, .monotonic);
                        } else _ = g_net_rx_dropped.fetchAdd(1, .monotonic);
                    }
                    if (dest != .client) {
                        const ring = if (isPriority(frame)) &global_rx_ring_prio else &global_rx_ring;
                        if (!ring.push(frame)) _ = g_net_rx_dropped.fetchAdd(1, .monotonic);
                    }
                }
            } else {
                idle_ticks +%= 1;
                if ((idle_ticks & 0xFF) == 0) {
                    stepKernelCacheWarm(&cache_cursor);
                }
                cpuPause();
            }
        } else {
            idle_ticks +%= 1;
            if ((idle_ticks & 0xFF) == 0) {
                stepKernelCacheWarm(&cache_cursor);
            }
            cpuPause();
        }
    }
}

/// Which pool APs take matvec work (benchmarking SMT vs physical cores). Skipped APs still
/// report done, so run() needs no change. The BSP always participates.
pub const WorkerFilter = enum(u8) { all, even, low_half };
pub var g_worker_filter: WorkerFilter = .all;

fn workerEnabled(ap_id: usize) bool {
    return switch (g_worker_filter) {
        .all => true,
        .even => ap_id % 2 == 0,
        .low_half => ap_id <= (g_n_workers + 1) / 2,
    };
}

/// AP body: AP 1 runs the dedicated network polling loop; APs 2..N park for matvec compute.
fn apLoop(_: ?*anyopaque) callconv(.c) void {
    _ = cpuid.enableAvx();
    const my_ap_id = g_ap_id_counter.fetchAdd(1, .monotonic);
    if (my_ap_id < g_ap_rsp.len) g_ap_rsp[my_ap_id] = asm volatile ("mov %%rsp, %[r]"
        : [r] "=r" (-> usize),
    );
    if (my_ap_id < g_core_state.len) g_core_state[my_ap_id] = cpuid.captureCoreState();
    cpuid.armBusLockCounter();

    // On multi-core systems (> 2 cores), AP 1 becomes the Dedicated Network Core!
    if (g_has_dedicated_net_core and my_ap_id == 1) {
        netCoreLoop();
        return;
    }
    if (g_has_bg_core and my_ap_id == 2) {
        bgCoreLoop();
        return;
    }

    var last: u64 = 0;
    var cache_cursor: usize = (my_ap_id * 65536) % g_kernel_image_bytes;
    while (true) {
        while (g_gen.load(.acquire) == last) {
            if (g_use_mwait) {
                monitorArm(&g_gen);
                if (g_gen.load(.acquire) == last) mwaitEnter(); // recheck after arm -> no lost wakeup
            } else {
                cpuPause();
            }
        }
        if (g_stop.load(.acquire)) return;
        last = g_gen.load(.acquire);
        if (g_job) |job| if (workerEnabled(my_ap_id)) llm.matvecWorker(job);
        stepKernelCacheWarm(&cache_cursor);
        if (my_ap_id < g_bus_locks.len) g_bus_locks[my_ap_id] = cpuid.busLockCount();
        _ = g_done.fetchAdd(1, .release);
    }
}

/// Launch the persistent APs. Safe to call once; no-op if MP services are unavailable.
pub fn start(mp: *const mp_mod.MpServices) void {
    if (g_started) return;
    const counts = mp.getProcessorsCount() catch return;
    if (counts.enabled <= 1) return; // no APs

    // On multi-core systems (like 32-thread BD795M), reserve AP 1 for 5.4 GHz dedicated network polling!
    if (counts.enabled > 3 and @import("build_options").net_native_first) {
        g_has_dedicated_net_core = true;
        g_has_bg_core = true;
        g_n_workers = counts.enabled - 3; // BSP, AP 1 net core, AP 2 background core, APs 3..N compute (29)
    } else if (counts.enabled > 2) {
        g_has_dedicated_net_core = true;
        g_n_workers = counts.enabled - 2; // Core 0: BSP, AP 1: Net Core, APs 2..N: compute pool (30 workers)
    } else {
        g_has_dedicated_net_core = false;
        g_n_workers = counts.enabled - 1;
    }

    g_use_mwait = hasMonitor();
    mp.startupAllAPsNoWait(cpuid.ApEntry(apLoop, "kaos_ap_loop").ptr, null) catch {
        g_n_workers = 0;
        return;
    };
    g_started = true;
}

/// Before kexec: make every AP return so firmware MP services mark them idle and the next
/// kernel can start its own pool. Waits up to `timeout_ms`; true when all APs returned.
pub fn stop(timeout_ms: u32) bool {
    if (!g_started) return true;
    g_stop.store(true, .release);
    _ = g_gen.fetchAdd(1, .release); // wake APs parked in mwait
    const bs = std.os.uefi.system_table.boot_services orelse return false;
    var waited: u32 = 0;
    while (!mp_mod.apsDone()) : (waited += 1) {
        if (waited >= timeout_ms) return false;
        bs.stall(1000) catch {};
    }
    g_started = false;
    g_n_workers = 0;
    g_net_worker_active.store(false, .release);
    return true;
}

pub fn started() bool {
    return g_started;
}
pub fn usingMwait() bool {
    return g_use_mwait;
}
/// One long job at a time on the background core. `run` executes there; `done` flips when it returns.
pub const BgJob = struct {
    run: *const fn (job: *BgJob) void,
    done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
};
var g_bg_job = std.atomic.Value(usize).init(0); // *BgJob or 0
var g_bg_ready = std.atomic.Value(bool).init(false);

fn bgCoreLoop() void {
    g_bg_ready.store(true, .release);
    while (!g_stop.load(.monotonic)) {
        const p = g_bg_job.load(.acquire);
        if (p == 0) {
            cpuPause();
            continue;
        }
        const job: *BgJob = @ptrFromInt(p);
        job.run(job);
        job.done.store(true, .release);
        g_bg_job.store(0, .release);
    }
}

/// True when a background core exists and is idle.
pub fn bgAvailable() bool {
    return g_bg_ready.load(.acquire) and g_bg_job.load(.acquire) == 0;
}

/// Hand `job` to the background core; false when there is none or it is busy.
pub fn bgSubmit(job: *BgJob) bool {
    if (!g_bg_ready.load(.acquire)) return false;
    job.done.store(false, .release);
    return g_bg_job.cmpxchgStrong(0, @intFromPtr(job), .acq_rel, .acquire) == null;
}

pub fn isNetCoreActive() bool {
    return g_net_worker_active.load(.acquire);
}
pub fn getNetStats() struct { rx_packets: u64, rx_bytes: u64, dropped: u64, l3_cache_sweeps: u64 } {
    return .{
        .rx_packets = g_net_rx_packets.load(.monotonic),
        .rx_bytes = g_net_rx_bytes.load(.monotonic),
        .dropped = g_net_rx_dropped.load(.monotonic),
        .l3_cache_sweeps = g_l3_cache_sweeps.load(.monotonic),
    };
}

/// llm.Pool.run: dispatch `job` across the persistent APs and the BSP, block until all finish.
pub fn run(ctx: ?*anyopaque, job: *llm.MatvecJob) void {
    _ = ctx;
    if (!g_started or g_n_workers == 0) {
        llm.matvecWorker(job);
        return;
    }
    g_done.store(0, .release);
    g_job = job;
    _ = g_gen.fetchAdd(1, .release); // wakes parked APs (store to the monitored line)
    llm.matvecWorker(job); // BSP takes its share of the row grabs
    while (g_done.load(.acquire) < g_n_workers) cpuPause();
}

test "net core demux: client TCP port and ARP replies reach the client ring" {
    var tcp = [_]u8{0} ** 64;
    tcp[12] = 0x08; // IPv4
    tcp[14] = 0x45; // IHL 5
    tcp[23] = 6; // TCP
    tcp[36] = 0xC0; // dst port 0xC001 (14 + 20 + 2)
    tcp[37] = 0x01;
    var arp = [_]u8{0} ** 42;
    arp[12] = 0x08;
    arp[13] = 0x06;
    arp[21] = 2; // reply

    client_port.store(0, .release);
    client_arp.store(false, .release);
    try std.testing.expect(classify(&tcp) == .server); // no outbound connection: everything to the server
    try std.testing.expect(classify(&arp) == .server);

    clientBindPort(0xC001);
    try std.testing.expect(classify(&tcp) == .client);
    var udp_bound = tcp;
    udp_bound[23] = 17; // udp_stage binds its UDP port the same way
    try std.testing.expect(classify(&udp_bound) == .client);
    tcp[37] = 0x02; // another port (e.g. an inbound :8080 client) stays with the server
    try std.testing.expect(classify(&tcp) == .server);
    clientArpWatch(true);
    try std.testing.expect(classify(&arp) == .both);
    arp[21] = 1; // requests too: udp_stage blocks the BSP, so the stager answers them itself
    try std.testing.expect(classify(&arp) == .both);
    clientArpWatch(false);
    client_port.store(0, .release);

    // Server-side priority: ARP and TCP (v4, v6) skip the bulk ring; UDP does not
    try std.testing.expect(isPriority(&tcp) and isPriority(&arp));
    var udp = tcp;
    udp[23] = 17;
    try std.testing.expect(!isPriority(&udp));
    var tcp6 = [_]u8{0} ** 64;
    tcp6[12] = 0x86;
    tcp6[13] = 0xDD;
    tcp6[20] = 6;
    try std.testing.expect(isPriority(&tcp6));

    try std.testing.expect(client_rx_ring.push(&tcp));
    var out: [2048]u8 = undefined;
    try std.testing.expectEqual(@as(?usize, tcp.len), clientPoll(&out));
    try std.testing.expectEqual(@as(?usize, null), clientPoll(&out));
}
