//! Kyaotik v2 Hardware-Accelerated BFS DiskStream Engine
//! =======================================================
//! Provides high-throughput, zero-copy streaming I/O between NVMe DMA sectors
//! and the BFS filesystem. Co-designed with Reese (Ring-0) and Qwen 2.5 Coder.
//!
//! Guarantees:
//! - Freestanding Ring-0 execution (zero libc, zero heap allocation).
//! - 4KB Page Alignment: All ping-pong stream buffers are aligned to 4096 bytes,
//!   ensuring NVMe PRP1 direct DMA transfers never cross physical page boundaries.
//! - Ping-Pong Double Buffering: While the reader consumes Chunk N from Buffer A,
//!   Buffer B prefetches Chunk N+1 ahead of the read head, eliminating CPU wait stalls.
//! - Direct Zero-Copy Slicing: Returns memory slices directly to consumers without @memcpy.

const std = @import("std");

pub const PAGE_SIZE: usize = 4096;
pub const MAX_SESSIONS: usize = 4;
pub const SECTOR_SIZE: usize = 512;
pub const SECTORS_PER_PAGE: usize = PAGE_SIZE / SECTOR_SIZE; // 8 sectors per 4KB page

pub const BufferState = enum(u8) {
    empty = 0,
    staging = 1,
    ready = 2,
    consumed = 3,
};

pub const StreamBuffer = struct {
    data: [PAGE_SIZE]u8 align(PAGE_SIZE) = [_]u8{0} ** PAGE_SIZE,
    valid_bytes: usize = 0,
    lba_start: u64 = 0,
    state: BufferState = .empty,

    pub fn getPrp1Address(self: *const StreamBuffer) u64 {
        return @as(u64, @intCast(@intFromPtr(&self.data)));
    }

    pub fn reset(self: *StreamBuffer) void {
        @memset(&self.data, 0);
        self.valid_bytes = 0;
        self.lba_start = 0;
        self.state = .empty;
    }
};

pub const DiskStreamSession = struct {
    id: u8 = 0,
    active: bool = false,
    name_buf: [32]u8 = [_]u8{0} ** 32,
    name_len: u8 = 0,

    start_lba: u64 = 0,
    total_bytes: u64 = 0,
    streamed_bytes: u64 = 0,
    current_offset: u64 = 0,

    // Dual 4KB page-aligned ping-pong DMA buffers
    ping: StreamBuffer = .{},
    pong: StreamBuffer = .{},
    active_is_pong: bool = false, // false = ping active, true = pong active

    // Performance metrics
    flips_count: u32 = 0,
    prefetch_hits: u32 = 0,
    cache_misses: u32 = 0,

    pub fn name(self: *const DiskStreamSession) []const u8 {
        return self.name_buf[0..self.name_len];
    }

    pub fn setName(self: *DiskStreamSession, new_name: []const u8) void {
        const len = @min(new_name.len, 32);
        @memcpy(self.name_buf[0..len], new_name[0..len]);
        self.name_len = @intCast(len);
    }

    pub fn getActiveBuffer(self: *DiskStreamSession) *StreamBuffer {
        return if (self.active_is_pong) &self.pong else &self.ping;
    }

    pub fn getStandbyBuffer(self: *DiskStreamSession) *StreamBuffer {
        return if (self.active_is_pong) &self.ping else &self.pong;
    }

    pub fn flipBuffers(self: *DiskStreamSession) void {
        self.active_is_pong = !self.active_is_pong;
        self.flips_count +%= 1;
    }
};

// Static BSS session allocation — zero heap fragmentation
var sessions: [MAX_SESSIONS]DiskStreamSession = [_]DiskStreamSession{.{}} ** MAX_SESSIONS;
var initialized: bool = false;

pub const BlockReaderFn = *const fn (lba: u64, buf: []u8) bool;
pub var block_reader: ?BlockReaderFn = null;

/// Registers an NVMe / block device reader callback for autonomous hardware prefetching.
pub fn setBlockReader(reader: ?BlockReaderFn) void {
    block_reader = reader;
}

/// Initializes the DiskStream subsystem and resets all session channels.
pub fn init() void {
    for (&sessions, 0..) |*s, idx| {
        s.id = @intCast(idx);
        s.active = false;
        s.name_len = 0;
        s.start_lba = 0;
        s.total_bytes = 0;
        s.streamed_bytes = 0;
        s.current_offset = 0;
        s.active_is_pong = false;
        s.flips_count = 0;
        s.prefetch_hits = 0;
        s.cache_misses = 0;
        s.ping.reset();
        s.pong.reset();
    }
    initialized = true;
}

/// Opens a new streaming session across contiguous disk LBAs.
pub fn openStream(session_id: usize, stream_name: []const u8, start_lba: u64, total_bytes: u64) !void {
    if (!initialized) init();
    if (session_id >= MAX_SESSIONS) return error.InvalidSessionId;
    var s = &sessions[session_id];
    if (s.active) return error.SessionAlreadyActive;

    s.active = true;
    s.setName(stream_name);
    s.start_lba = start_lba;
    s.total_bytes = total_bytes;
    s.streamed_bytes = 0;
    s.current_offset = 0;
    s.active_is_pong = false;
    s.flips_count = 0;
    s.prefetch_hits = 0;
    s.cache_misses = 0;

    s.ping.reset();
    s.pong.reset();

    // Initial stage: Prime Buffer A (Ping) with the first 4KB chunk
    const first_chunk = @min(total_bytes, PAGE_SIZE);
    s.ping.lba_start = start_lba;
    s.ping.valid_bytes = @intCast(first_chunk);
    s.ping.state = .ready;
    if (block_reader) |reader| {
        _ = reader(start_lba, s.ping.data[0..first_chunk]);
    }

    // Prefetch lookahead: If stream exceeds 4KB, prime Buffer B (Pong) with chunk 2
    if (total_bytes > PAGE_SIZE) {
        const second_chunk = @min(total_bytes - PAGE_SIZE, PAGE_SIZE);
        s.pong.lba_start = start_lba + SECTORS_PER_PAGE;
        s.pong.valid_bytes = @intCast(second_chunk);
        s.pong.state = .ready;
        if (block_reader) |reader| {
            _ = reader(start_lba + SECTORS_PER_PAGE, s.pong.data[0..second_chunk]);
        }
        s.prefetch_hits +%= 1;
    }
}

/// Stage data directly into a session's standby or active buffer (used by NVMe DMA handler or test feeder).
pub fn stageBufferData(session_id: usize, is_pong: bool, lba: u64, data: []const u8) !void {
    if (!initialized) init();
    if (session_id >= MAX_SESSIONS) return error.InvalidSessionId;
    var s = &sessions[session_id];
    if (!s.active) return error.SessionNotActive;

    var buf = if (is_pong) &s.pong else &s.ping;
    const copy_len = @min(data.len, PAGE_SIZE);
    @memcpy(buf.data[0..copy_len], data[0..copy_len]);
    buf.valid_bytes = copy_len;
    buf.lba_start = lba;
    buf.state = .ready;
}

/// Reads a zero-copy slice from the active stream buffer and triggers lookahead flip when exhausted.
pub fn readStreamSlice(session_id: usize, requested_len: usize) ![]const u8 {
    if (!initialized) init();
    if (session_id >= MAX_SESSIONS) return error.InvalidSessionId;
    var s = &sessions[session_id];
    if (!s.active) return error.SessionNotActive;

    if (s.streamed_bytes >= s.total_bytes) {
        return ""; // End of stream
    }

    var active_buf = s.getActiveBuffer();

    // If active buffer is consumed or empty, flip to standby buffer if ready
    if (s.current_offset >= active_buf.valid_bytes) {
        const standby = s.getStandbyBuffer();
        if (standby.state == .ready) {
            s.flipBuffers();
            s.current_offset = 0;
            active_buf = s.getActiveBuffer();
            s.prefetch_hits +%= 1;

            // Trigger lookahead prefetch into newly standby buffer if block reader is available
            if (block_reader) |reader| {
                const next_standby = s.getStandbyBuffer();
                const next_stream_offset = s.streamed_bytes + (active_buf.valid_bytes - s.current_offset);
                if (next_stream_offset < s.total_bytes) {
                    const chunk_len = @min(s.total_bytes - next_stream_offset, PAGE_SIZE);
                    const chunk_lba = s.start_lba + (next_stream_offset / SECTOR_SIZE);
                    if (reader(chunk_lba, next_standby.data[0..chunk_len])) {
                        next_standby.lba_start = chunk_lba;
                        next_standby.valid_bytes = @intCast(chunk_len);
                        next_standby.state = .ready;
                    }
                }
            }
        } else {
            s.cache_misses +%= 1;
            return error.StreamBufferStalled;
        }
    }

    const available = active_buf.valid_bytes - s.current_offset;
    const slice_len = @min(requested_len, available);
    const start = s.current_offset;
    const end = start + slice_len;

    s.current_offset += slice_len;
    s.streamed_bytes += slice_len;

    // Check if active buffer was fully consumed
    if (s.current_offset >= active_buf.valid_bytes) {
        active_buf.state = .consumed;
    }

    return active_buf.data[start..end];
}

/// Reads bulk bytes from stream into a destination buffer across 4KB page boundaries.
pub fn readStreamBulk(session_id: usize, dest: []u8) !usize {
    if (!initialized) init();
    if (session_id >= MAX_SESSIONS) return error.InvalidSessionId;
    const s = &sessions[session_id];
    if (!s.active) return error.SessionNotActive;

    var total_read: usize = 0;
    while (total_read < dest.len) {
        const remaining = dest.len - total_read;
        const slice = try readStreamSlice(session_id, remaining);
        if (slice.len == 0) break;
        @memcpy(dest[total_read .. total_read + slice.len], slice);
        total_read += slice.len;
    }
    return total_read;
}

/// Closes an active streaming session and returns buffers to the free pool.
pub fn closeStream(session_id: usize) !void {
    if (!initialized) init();
    if (session_id >= MAX_SESSIONS) return error.InvalidSessionId;
    var s = &sessions[session_id];
    if (!s.active) return;

    s.ping.reset();
    s.pong.reset();
    s.active = false;
    s.name_len = 0;
    s.start_lba = 0;
    s.total_bytes = 0;
    s.streamed_bytes = 0;
    s.current_offset = 0;
    s.flips_count = 0;
    s.prefetch_hits = 0;
    s.cache_misses = 0;
}

/// Returns a pointer to a session by ID
pub fn getSession(session_id: usize) ?*const DiskStreamSession {
    if (!initialized) init();
    if (session_id >= MAX_SESSIONS) return null;
    if (!sessions[session_id].active) return null;
    return &sessions[session_id];
}

/// Writes live JSON telemetry of all active streaming channels for WebMCP and KaOS-Inspector.
pub fn formatStatusJson(buf: []u8) ![]const u8 {
    if (!initialized) init();
    var idx_pos: usize = 0;
    const header = "{\"diskstream\":{\"sessions\":[";
    if (buf.len < header.len) return error.NoSpaceLeft;
    @memcpy(buf[0..header.len], header);
    idx_pos += header.len;

    var first = true;
    for (&sessions, 0..) |*s, idx| {
        if (!s.active) continue;
        if (!first) {
            if (idx_pos >= buf.len) return error.NoSpaceLeft;
            buf[idx_pos] = ',';
            idx_pos += 1;
        }
        first = false;
        const entry = std.fmt.bufPrint(buf[idx_pos..], "{{\"id\":{d},\"name\":\"{s}\",\"lba\":{d},\"total_bytes\":{d},\"streamed_bytes\":{d},\"flips\":{d},\"hits\":{d},\"misses\":{d}}}", .{
            idx,
            s.name(),
            s.start_lba,
            s.total_bytes,
            s.streamed_bytes,
            s.flips_count,
            s.prefetch_hits,
            s.cache_misses,
        }) catch return error.NoSpaceLeft;
        idx_pos += entry.len;
    }
    const footer = "]}}";
    if (idx_pos + footer.len > buf.len) return error.NoSpaceLeft;
    @memcpy(buf[idx_pos .. idx_pos + footer.len], footer);
    idx_pos += footer.len;
    return buf[0..idx_pos];
}
