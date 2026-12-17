const std = @import("std");
const builtin = @import("builtin");
const net = @import("net.zig");
const cpuid = @import("cpuid.zig");
const watchdog = @import("watchdog.zig");

// ============================================================================
// KYAOTIK HIGH-SPEED ZERO-COPY UDP MODEL STREAM RECEIVER (Bare-Metal Ring 0)
// High-velocity direct-to-DRAM weight ingestion at wire speed (50-100+ MB/s)
// Eliminates lockstep TCP ACK penalties in UEFI Simple Network Protocol (SNP)
// ============================================================================

pub const STREAM_PORT: u16 = 9999;
pub const CHUNK_SIZE: usize = 1400;
pub const MAGIC: u32 = 0x4B414F53; // "KYAOTIK" in Little Endian

pub const Cmd = enum(u8) {
    ping = 0x01,
    pong = 0x02,
    start = 0x03,
    start_ack = 0x04,
    data = 0x10,
    epoch_end = 0x20,
    epoch_ack = 0x21,
    final_check = 0x30,
    all_done = 0x31,
    _,
};

pub const StartPacket = extern struct {
    magic: u32 = MAGIC,
    cmd: u8 = @intFromEnum(Cmd.start),
    flags: u8 = 0,
    chunk_size: u16 = 1400,
    total_chunks: u32,
    reserved: u32 = 0,
    file_size: u64,
};

pub const StartAckPacket = extern struct {
    magic: u32 = MAGIC,
    cmd: u8 = @intFromEnum(Cmd.start_ack),
    status: u8 = 0, // 0 = ready, 1 = error/insufficient memory
    flags: u16 = 0,
    max_chunk_size: u32 = 1400,
};

pub const DataHeader = extern struct {
    magic: u32 = MAGIC,
    cmd: u8 = @intFromEnum(Cmd.data),
    flags: u8 = 0,
    data_len: u16,
    chunk_idx: u32,
};

pub const EpochEndPacket = extern struct {
    magic: u32 = MAGIC,
    cmd: u8 = @intFromEnum(Cmd.epoch_end),
    flags: u8 = 0,
    reserved: u16 = 0,
    epoch_idx: u32,
    start_chunk: u32,
    end_chunk: u32,
};

pub const EpochAckPacket = extern struct {
    magic: u32 = MAGIC,
    cmd: u8 = @intFromEnum(Cmd.epoch_ack),
    flags: u8 = 0,
    missing_count: u16,
    epoch_idx: u32,
};

pub const AllDonePacket = extern struct {
    magic: u32 = MAGIC,
    cmd: u8 = @intFromEnum(Cmd.all_done),
    status: u8 = 0,
    reserved: u16 = 0,
    received_bytes: u64,
    checksum: u64,
};

/// Sends an arbitrary UDP response back to remote peer
fn sendUdpReply(
    nic: anytype,
    local_mac: [6]u8,
    remote_mac: [6]u8,
    local_ip: [4]u8,
    remote_ip: [4]u8,
    src_port: u16,
    dst_port: u16,
    payload: []const u8,
) void {
    var out_frame: [1514]u8 = undefined;
    const len = net.buildUdpIpv4Frame(
        local_mac,
        remote_mac,
        local_ip,
        remote_ip,
        src_port,
        dst_port,
        payload,
        &out_frame,
    ) catch return;
    nic.send(out_frame[0..len]);
}

/// Receives a large model blob (e.g. 16.87 GB Instella-MoE) via paced UDP stream into `sink`.
/// `sink` must be pre-allocated in DDR5 DRAM.
/// `alloc_pages_fn` allocates the temporary bitmask buffer (~2 MB).
pub fn receiveModelBlob(
    sink: []u8,
    local_mac: [6]u8,
    local_ip: [4]u8,
    nic: anytype,
    alloc_pages_fn: *const fn (bytes: usize) ?[]u8,
    print_fn: anytype,
) ?[]u8 {
    // 1. Allocate bitmask for tracking chunk arrivals (up to 16M chunks = 2 MB bitmask)
    const bitmask = alloc_pages_fn(2 * 1024 * 1024) orelse {
        print_fn("[UDP-STREAM] Failed to allocate 2 MB bitmask buffer\n", .{});
        return null;
    };
    @memset(bitmask, 0);
    defer {
        if (builtin.os.tag == .uefi) {
            if (std.os.uefi.system_table.boot_services) |bs| {
                const p: [*]align(4096) std.os.uefi.Page = @ptrCast(@alignCast(bitmask.ptr));
                bs.freePages(p[0 .. (bitmask.len + 4095) / 4096]) catch {};
            }
        }
    }

    print_fn("[UDP-STREAM] High-Speed UDP Sync listening on {d}.{d}.{d}.{d}:{d}...\n", .{
        local_ip[0], local_ip[1], local_ip[2], local_ip[3], STREAM_PORT,
    });
    print_fn("[UDP-STREAM] DRAM Sink: {d} MB ready. Waiting for Cockpit streamer (25s timeout)...\n", .{
        sink.len / (1024 * 1024),
    });

    var rx_buf: [2048]u8 = undefined;
    var remote_mac: [6]u8 = [_]u8{0} ** 6;
    var remote_ip: [4]u8 = [_]u8{0} ** 4;
    var remote_port: u16 = 0;

    var file_size: u64 = 0;
    var total_chunks: u32 = 0;
    var received_chunks: u32 = 0;
    var received_bytes: u64 = 0;

    // Phase 1: Wait for handshake with 25-second timeout
    const connect_deadline = cpuid.CpuFeatures.getMonotonicMs() + 25_000;
    var connected = false;

    while (cpuid.CpuFeatures.getMonotonicMs() < connect_deadline) {
        watchdog.kick(cpuid.CpuFeatures.getMonotonicMs());
        if (nic.receivePacket(&rx_buf) catch null) |pkt_len| {
            if (pkt_len < 14) continue;
            if (net.handleArpPacket(rx_buf[0..pkt_len], local_mac, local_ip)) |rep| {
                nic.send(&rep);
                continue;
            }
            if (pkt_len < 14 + 20 + 8) continue;
            const dgram = net.parseUdpIpv4Frame(rx_buf[0..pkt_len]) orelse continue;
            if (dgram.dst_port != STREAM_PORT) continue;
            if (dgram.payload.len < 6) continue;

            const magic = std.mem.readInt(u32, dgram.payload[0..4], .little);
            if (magic != MAGIC) continue;

            const cmd = dgram.payload[4];
            if (cmd == @intFromEnum(Cmd.ping)) {
                // Reply with pong
                const pong = [_]u8{ 'K', 'A', 'O', 'S', @intFromEnum(Cmd.pong), 0 };
                sendUdpReply(nic, local_mac, rx_buf[6..12].*, local_ip, dgram.src_ip, STREAM_PORT, dgram.src_port, &pong);
                continue;
            }

            if (cmd == @intFromEnum(Cmd.start) and dgram.payload.len >= @sizeOf(StartPacket)) {
                const sp: *align(1) const StartPacket = @ptrCast(dgram.payload.ptr);
                file_size = sp.file_size;
                total_chunks = sp.total_chunks;
                const chunk_sz = sp.chunk_size;

                if (file_size > sink.len or chunk_sz != CHUNK_SIZE or total_chunks == 0) {
                    print_fn("[UDP-STREAM] Invalid START params: size={d}, chunks={d}, chunk_sz={d}\n", .{
                        file_size, total_chunks, chunk_sz,
                    });
                    var err_ack = StartAckPacket{ .status = 1 };
                    sendUdpReply(nic, local_mac, rx_buf[6..12].*, local_ip, dgram.src_ip, STREAM_PORT, dgram.src_port, std.mem.asBytes(&err_ack));
                    return null;
                }

                @memcpy(&remote_mac, rx_buf[6..12]);
                remote_ip = dgram.src_ip;
                remote_port = dgram.src_port;

                // Clear bitmask for the required number of chunks
                const mask_bytes = (total_chunks + 7) / 8;
                if (mask_bytes <= bitmask.len) {
                    @memset(bitmask[0..mask_bytes], 0);
                }

                // Send StartAck
                var ack = StartAckPacket{ .status = 0, .max_chunk_size = CHUNK_SIZE };
                sendUdpReply(nic, local_mac, remote_mac, local_ip, remote_ip, STREAM_PORT, remote_port, std.mem.asBytes(&ack));

                print_fn("[UDP-STREAM] Linked with {d}.{d}.{d}.{d}:{d}! Streaming {d} MB ({d} chunks)...\n", .{
                    remote_ip[0],              remote_ip[1], remote_ip[2], remote_ip[3], remote_port,
                    file_size / (1024 * 1024), total_chunks,
                });
                connected = true;
                break;
            }
        }
    }

    if (!connected) {
        print_fn("[UDP-STREAM] Streamer connection timed out (no stream on port {d}). Bypassing LAN pull.\n", .{STREAM_PORT});
        return null;
    }

    // Phase 2: High-Velocity Stream Ingestion
    var last_progress_ms = cpuid.CpuFeatures.getMonotonicMs();
    var last_rx_ms = cpuid.CpuFeatures.getMonotonicMs();
    const stream_timeout_ms = 120_000; // 120 seconds of dead silence aborts

    while (received_chunks < total_chunks) {
        const now = cpuid.CpuFeatures.getMonotonicMs();
        watchdog.kick(now);

        if (now - last_rx_ms > stream_timeout_ms) {
            print_fn("\n[UDP-STREAM] Stalled: no packets received for 120s. Aborting.\n", .{});
            return null;
        }

        // Drain available packets from NIC FIFO in deep bursts to prevent hardware ring overflow
        var drained: usize = 0;
        while (drained < 512) : (drained += 1) {
            const pkt_len = (nic.receivePacket(&rx_buf) catch null) orelse break;
            if (pkt_len < 14) continue;
            if (net.handleArpPacket(rx_buf[0..pkt_len], local_mac, local_ip)) |rep| {
                nic.send(&rep);
                continue;
            }
            if (pkt_len < 14 + 20 + 8) continue;
            const dgram = net.parseUdpIpv4Frame(rx_buf[0..pkt_len]) orelse continue;
            if (dgram.dst_port != STREAM_PORT) continue;
            if (dgram.payload.len < 6) continue;

            const magic = std.mem.readInt(u32, dgram.payload[0..4], .little);
            if (magic != MAGIC) continue;

            last_rx_ms = now;
            const cmd = dgram.payload[4];

            if (cmd == @intFromEnum(Cmd.data) and dgram.payload.len >= @sizeOf(DataHeader)) {
                const hdr: *align(1) const DataHeader = @ptrCast(dgram.payload.ptr);
                const chunk_idx = hdr.chunk_idx;
                const dlen: usize = hdr.data_len;

                if (chunk_idx < total_chunks and dlen <= CHUNK_SIZE) {
                    const byte_idx = chunk_idx / 8;
                    const bit_pos: u3 = @truncate(chunk_idx % 8);
                    const bit_mask = @as(u8, 1) << bit_pos;

                    if ((bitmask[byte_idx] & bit_mask) == 0) {
                        bitmask[byte_idx] |= bit_mask;
                        received_chunks += 1;
                        received_bytes += dlen;

                        const dest_offset = @as(usize, chunk_idx) * CHUNK_SIZE;
                        const src_payload = dgram.payload[@sizeOf(DataHeader) .. @sizeOf(DataHeader) + dlen];
                        if (dest_offset + dlen <= sink.len) {
                            @memcpy(sink[dest_offset .. dest_offset + dlen], src_payload);
                        }
                    }
                }
            } else if (cmd == @intFromEnum(Cmd.epoch_end) and dgram.payload.len >= @sizeOf(EpochEndPacket)) {
                const ee: *align(1) const EpochEndPacket = @ptrCast(dgram.payload.ptr);
                const ep_idx = ee.epoch_idx;
                const s_chunk = ee.start_chunk;
                const e_chunk = @min(ee.end_chunk, total_chunks);

                // Check missing chunks in this epoch window
                var ack_payload: [1200]u8 = undefined;
                var missing_count: u16 = 0;
                var ch = s_chunk;

                // Collect up to 250 missing chunk indices
                while (ch < e_chunk and missing_count < 250) : (ch += 1) {
                    const b_idx = ch / 8;
                    const b_pos: u3 = @truncate(ch % 8);
                    const b_mask = @as(u8, 1) << b_pos;
                    if ((bitmask[b_idx] & b_mask) == 0) {
                        const out_off = @sizeOf(EpochAckPacket) + (@as(usize, missing_count) * 4);
                        std.mem.writeInt(u32, ack_payload[out_off .. out_off + 4][0..4], ch, .little);
                        missing_count += 1;
                    }
                }

                const ack_hdr: *align(1) EpochAckPacket = @ptrCast(ack_payload[0..@sizeOf(EpochAckPacket)].ptr);
                ack_hdr.* = .{
                    .magic = MAGIC,
                    .cmd = @intFromEnum(Cmd.epoch_ack),
                    .flags = 0,
                    .missing_count = missing_count,
                    .epoch_idx = ep_idx,
                };

                const total_ack_len = @sizeOf(EpochAckPacket) + (@as(usize, missing_count) * 4);
                sendUdpReply(nic, local_mac, remote_mac, local_ip, remote_ip, STREAM_PORT, remote_port, ack_payload[0..total_ack_len]);

                // Update screen progress every 500ms
                if (now - last_progress_ms >= 500 or received_chunks == total_chunks) {
                    const mb_done = received_bytes / (1024 * 1024);
                    const mb_tot = file_size / (1024 * 1024);
                    const pct = if (file_size > 0) (received_bytes * 100) / file_size else 0;
                    print_fn("[UDP-STREAM] Ingested {d} / {d} MB ({d}%) [Epoch {d} | Drops: {d}]\r", .{
                        mb_done, mb_tot, pct, ep_idx, missing_count,
                    });
                    last_progress_ms = now;
                }
            } else if (cmd == @intFromEnum(Cmd.final_check)) {
                // Final sweep of the whole file
                var ack_payload: [1200]u8 = undefined;
                var missing_count: u16 = 0;
                var ch: u32 = 0;
                while (ch < total_chunks and missing_count < 250) : (ch += 1) {
                    const b_idx = ch / 8;
                    const b_pos: u3 = @truncate(ch % 8);
                    const b_mask = @as(u8, 1) << b_pos;
                    if ((bitmask[b_idx] & b_mask) == 0) {
                        const out_off = @sizeOf(EpochAckPacket) + (@as(usize, missing_count) * 4);
                        std.mem.writeInt(u32, ack_payload[out_off .. out_off + 4][0..4], ch, .little);
                        missing_count += 1;
                    }
                }

                if (missing_count == 0 and received_chunks == total_chunks) {
                    // 100% complete!
                    var done_pkt = AllDonePacket{
                        .received_bytes = received_bytes,
                        .checksum = 0,
                    };
                    sendUdpReply(nic, local_mac, remote_mac, local_ip, remote_ip, STREAM_PORT, remote_port, std.mem.asBytes(&done_pkt));
                    break;
                } else {
                    const ack_hdr: *align(1) EpochAckPacket = @ptrCast(ack_payload[0..@sizeOf(EpochAckPacket)].ptr);
                    ack_hdr.* = .{
                        .magic = MAGIC,
                        .cmd = @intFromEnum(Cmd.epoch_ack),
                        .flags = 0,
                        .missing_count = missing_count,
                        .epoch_idx = 0xFFFFFFFF,
                    };
                    const total_ack_len = @sizeOf(EpochAckPacket) + (@as(usize, missing_count) * 4);
                    sendUdpReply(nic, local_mac, remote_mac, local_ip, remote_ip, STREAM_PORT, remote_port, ack_payload[0..total_ack_len]);
                }
            }
        }
    }

    // Phase 3: Final Handshake Confirmation
    // Send 3 redundant ALL_DONE packets to ensure Cockpit streamer cleanly exits
    var done_pkt = AllDonePacket{
        .received_bytes = received_bytes,
        .checksum = 0,
    };
    var i: usize = 0;
    while (i < 3) : (i += 1) {
        sendUdpReply(nic, local_mac, remote_mac, local_ip, remote_ip, STREAM_PORT, remote_port, std.mem.asBytes(&done_pkt));
    }

    print_fn("\n[UDP-STREAM] 100% Ingest Complete! {d} MB ({d} bytes) safely residing in DDR5 DRAM.\n", .{
        received_bytes / (1024 * 1024), received_bytes,
    });

    return sink[0..received_bytes];
}
