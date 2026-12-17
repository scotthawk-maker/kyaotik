const std = @import("std");
const gfx = @import("gfx.zig");

/// Magic identifier for GCMD protocol: 'GCMD' in Little-Endian (0x444D4347)
pub const GCMD_MAGIC: u32 = 0x444D4347;

/// Header Flags
pub const FLAG_HAS_PRESENT: u8 = 0x01;
pub const FLAG_KEYFRAME: u8 = 0x02;

/// Maximum packets per frame supported by the bitmask reassembly
pub const MAX_PACKETS_PER_FRAME: u16 = 64;

/// Protocol Header (16 bytes packed)
pub const Header = extern struct {
    magic: u32 = GCMD_MAGIC,
    frame_id: u32,
    pkt_seq: u16,
    pkt_count: u16,
    flags: u8 = 0,
    reserved: [3]u8 = .{ 0, 0, 0 },

    pub const SIZE: usize = 16;

    pub fn decode(bytes: []const u8) ?Header {
        if (bytes.len < SIZE) return null;

        const magic = std.mem.readInt(u32, bytes[0..4], .little);
        if (magic != GCMD_MAGIC) return null;

        const frame_id = std.mem.readInt(u32, bytes[4..8], .little);
        const pkt_seq = std.mem.readInt(u16, bytes[8..10], .little);
        const pkt_count = std.mem.readInt(u16, bytes[10..12], .little);
        const flags = bytes[12];
        const res0 = bytes[13];
        const res1 = bytes[14];
        const res2 = bytes[15];

        if (pkt_count == 0 or pkt_count > MAX_PACKETS_PER_FRAME) return null;
        if (pkt_seq >= pkt_count) return null;

        return Header{
            .magic = magic,
            .frame_id = frame_id,
            .pkt_seq = pkt_seq,
            .pkt_count = pkt_count,
            .flags = flags,
            .reserved = .{ res0, res1, res2 },
        };
    }

    pub fn encode(self: Header, buf: []u8) !void {
        if (buf.len < SIZE) return error.BufferTooSmall;
        std.mem.writeInt(u32, buf[0..4], self.magic, .little);
        std.mem.writeInt(u32, buf[4..8], self.frame_id, .little);
        std.mem.writeInt(u16, buf[8..10], self.pkt_seq, .little);
        std.mem.writeInt(u16, buf[10..12], self.pkt_count, .little);
        buf[12] = self.flags;
        buf[13] = self.reserved[0];
        buf[14] = self.reserved[1];
        buf[15] = self.reserved[2];
    }
};

/// GCMD Opcodes
pub const Opcode = enum(u8) {
    op_clear = 0x01,
    op_fill_rect = 0x02,
    op_draw_rect = 0x03,
    op_line = 0x04,
    op_text = 0x05,
    op_blit_row = 0x06,
    op_present = 0x0F,
    _,
};

pub const ParseError = error{
    InvalidHeader,
    CorruptPayload,
    InvalidMagic,
    InvalidPacketSequence,
};

/// GcmdReceiver: Zero-allocation, streaming GCMD parser and reassembler
pub const GcmdReceiver = struct {
    gop_fb: gfx.Framebuffer,
    shadow_fb: gfx.Framebuffer,
    active_frame_id: u32 = 0,
    received_mask: u64 = 0,
    expected_pkt_count: u16 = 0,
    has_active_frame: bool = false,

    // Statistics
    frames_presented: u64 = 0,
    frames_dropped: u64 = 0,
    packets_processed: u64 = 0,
    packets_dropped: u64 = 0,

    pub fn init(gop_fb: gfx.Framebuffer, shadow_fb: gfx.Framebuffer) GcmdReceiver {
        return .{
            .gop_fb = gop_fb,
            .shadow_fb = shadow_fb,
        };
    }

    /// Blit from shadow buffer to GOP front buffer using AVX2 SIMD vector operations
    pub fn present(self: *GcmdReceiver) void {
        const height = @min(self.shadow_fb.height, self.gop_fb.height);
        const width = @min(self.shadow_fb.width, self.gop_fb.width);
        const bytes_to_copy = width * 4;

        var y: u32 = 0;
        while (y < height) : (y += 1) {
            const src_row = self.shadow_fb.rowPtr(y);
            const dst_row = self.gop_fb.rowPtr(y);

            var x: usize = 0;
            // 32-byte SIMD copy loop
            while (x + 32 <= bytes_to_copy) : (x += 32) {
                const src_vec: *align(1) const @Vector(8, u32) = @ptrCast(src_row + x);
                const dst_vec: *align(1) @Vector(8, u32) = @ptrCast(dst_row + x);
                dst_vec.* = src_vec.*;
            }

            // Scalar tail
            while (x < bytes_to_copy) : (x += 1) {
                dst_row[x] = src_row[x];
            }
        }
        self.frames_presented += 1;
    }

    /// Process a single incoming UDP GCMD packet.
    /// Returns true if this packet completed a full frame and triggered present().
    pub fn processPacket(self: *GcmdReceiver, packet: []const u8) !bool {
        if (packet.len < Header.SIZE) {
            self.packets_dropped += 1;
            return ParseError.InvalidHeader;
        }

        const header = Header.decode(packet) orelse {
            self.packets_dropped += 1;
            return ParseError.InvalidHeader;
        };

        self.packets_processed += 1;

        // Frame reassembly logic:
        // If a new frame_id is observed:
        if (!self.has_active_frame or header.frame_id != self.active_frame_id) {
            // If the old frame was never fully assembled, count as dropped
            if (self.has_active_frame) {
                const full_mask: u64 = if (self.expected_pkt_count == 64)
                    ~@as(u64, 0)
                else
                    (@as(u64, 1) << @as(u6, @intCast(self.expected_pkt_count))) - 1;

                if (self.received_mask != full_mask) {
                    self.frames_dropped += 1;
                }
            }

            self.active_frame_id = header.frame_id;
            self.expected_pkt_count = header.pkt_count;
            self.received_mask = 0;
            self.has_active_frame = true;
        }

        // Set packet bitmask bit
        const seq_bit = @as(u64, 1) << @as(u6, @intCast(header.pkt_seq));
        self.received_mask |= seq_bit;

        // Execute drawing ops into shadow_fb
        const payload = packet[Header.SIZE..];
        try self.executePayload(payload);

        // Check if all packets for the active frame have arrived
        const required_mask: u64 = if (self.expected_pkt_count == 64)
            ~@as(u64, 0)
        else
            (@as(u64, 1) << @as(u6, @intCast(self.expected_pkt_count))) - 1;

        if (self.received_mask == required_mask) {
            self.present();
            // Reset active frame state after presentation
            self.has_active_frame = false;
            self.received_mask = 0;
            return true;
        }

        return false;
    }

    /// Parse and execute byte-stream opcodes against shadow_fb
    fn executePayload(self: *GcmdReceiver, payload: []const u8) !void {
        var cursor: usize = 0;

        while (cursor < payload.len) {
            const op_raw = payload[cursor];
            cursor += 1;

            const opcode: Opcode = @enumFromInt(op_raw);

            switch (opcode) {
                .op_clear => {
                    if (cursor + 4 > payload.len) return ParseError.CorruptPayload;
                    const raw_color = std.mem.readInt(u32, payload[cursor..][0..4], .little);
                    cursor += 4;
                    const color = gfx.Color.fromRaw(raw_color, self.shadow_fb.format);
                    self.shadow_fb.clear(color);
                },

                .op_fill_rect => {
                    if (cursor + 12 > payload.len) return ParseError.CorruptPayload;
                    const x = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const y = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const w = std.mem.readInt(u16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const h = std.mem.readInt(u16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const raw_color = std.mem.readInt(u32, payload[cursor..][0..4], .little);
                    cursor += 4;

                    const color = gfx.Color.fromRaw(raw_color, self.shadow_fb.format);
                    self.shadow_fb.fillRect(x, y, w, h, color);
                },

                .op_draw_rect => {
                    if (cursor + 12 > payload.len) return ParseError.CorruptPayload;
                    const x = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const y = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const w = std.mem.readInt(u16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const h = std.mem.readInt(u16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const raw_color = std.mem.readInt(u32, payload[cursor..][0..4], .little);
                    cursor += 4;

                    const color = gfx.Color.fromRaw(raw_color, self.shadow_fb.format);
                    self.shadow_fb.drawRect(x, y, w, h, color);
                },

                .op_line => {
                    if (cursor + 12 > payload.len) return ParseError.CorruptPayload;
                    const x0 = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const y0 = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const x1 = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const y1 = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const raw_color = std.mem.readInt(u32, payload[cursor..][0..4], .little);
                    cursor += 4;

                    const color = gfx.Color.fromRaw(raw_color, self.shadow_fb.format);
                    self.shadow_fb.drawLine(x0, y0, x1, y1, color);
                },

                .op_text => {
                    if (cursor + 9 > payload.len) return ParseError.CorruptPayload;
                    const x = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const y = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const raw_color = std.mem.readInt(u32, payload[cursor..][0..4], .little);
                    cursor += 4;
                    const text_len = payload[cursor];
                    cursor += 1;

                    if (cursor + text_len > payload.len) return ParseError.CorruptPayload;
                    const text_slice = payload[cursor .. cursor + text_len];
                    cursor += text_len;

                    const color = gfx.Color.fromRaw(raw_color, self.shadow_fb.format);
                    self.shadow_fb.drawString(x, y, text_slice, color, null);
                },

                .op_blit_row => {
                    if (cursor + 6 > payload.len) return ParseError.CorruptPayload;
                    const x = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const y = std.mem.readInt(i16, payload[cursor..][0..2], .little);
                    cursor += 2;
                    const w = std.mem.readInt(u16, payload[cursor..][0..2], .little);
                    cursor += 2;

                    const data_bytes = @as(usize, w) * 4;
                    if (cursor + data_bytes > payload.len) return ParseError.CorruptPayload;
                    const blit_data = payload[cursor .. cursor + data_bytes];
                    cursor += data_bytes;

                    self.shadow_fb.blitRow(x, y, blit_data);
                },

                .op_present => {
                    // Explicit present opcode
                    self.present();
                },

                _ => {
                    // Unknown opcode encountered in payload
                    return ParseError.CorruptPayload;
                },
            }
        }
    }
};

/// Global singleton receiver for UDP packet processing
pub var global_receiver: ?GcmdReceiver = null;
