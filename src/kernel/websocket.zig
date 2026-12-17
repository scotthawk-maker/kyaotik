const std = @import("std");
const Sha1 = std.crypto.hash.Sha1;

/// In-Kernel RFC 6455 Full-Duplex WebSocket Engine for Kyaotik.
/// Handles zero-allocation HTTP/1.1 Upgrade handshake, frame encoding/decoding,
/// and wire-speed streaming of Clifford attractor orbits and Sentinel telemetry.
pub const WebSocket = struct {
    pub const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

    pub const Opcode = enum(u4) {
        continuation = 0x0,
        text = 0x1,
        binary = 0x2,
        close = 0x8,
        ping = 0x9,
        pong = 0xA,
        _,
    };

    pub const DecodedFrame = struct {
        fin: bool,
        opcode: Opcode,
        payload_len: usize,
        is_masked: bool,
    };

    /// Computes RFC 6455 Sec-WebSocket-Accept token:
    /// Base64(SHA1(client_key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
    pub fn computeAcceptKey(client_key: []const u8, out_buf: *[28]u8) !void {
        var hasher = Sha1.init(.{});
        hasher.update(client_key);
        hasher.update(WS_GUID);
        var sha1_digest: [Sha1.digest_length]u8 = undefined;
        hasher.final(&sha1_digest);

        _ = std.base64.standard.Encoder.encode(out_buf, &sha1_digest);
    }

    /// Formats the complete HTTP/1.1 101 Switching Protocols response
    pub fn formatHandshakeResponse(client_key: []const u8, out_buf: []u8) !usize {
        var accept_key: [28]u8 = undefined;
        try computeAcceptKey(client_key, &accept_key);

        const resp = try std.fmt.bufPrint(
            out_buf,
            "HTTP/1.1 101 Switching Protocols\r\n" ++
                "Upgrade: websocket\r\n" ++
                "Connection: Upgrade\r\n" ++
                "Sec-WebSocket-Accept: {s}\r\n" ++
                "Server: KaOS-BareMetal-WebSocket/0.1\r\n\r\n",
            .{accept_key},
        );
        return resp.len;
    }

    /// Encodes a server-to-client unmasked text frame (Opcode 0x1, FIN=1)
    pub fn encodeTextFrame(payload: []const u8, out_buf: []u8) !usize {
        if (payload.len <= 125) {
            if (out_buf.len < payload.len + 2) return error.BufferTooSmall;
            out_buf[0] = 0x81; // FIN=1, Opcode=1 (text)
            out_buf[1] = @as(u8, @intCast(payload.len));
            @memcpy(out_buf[2 .. 2 + payload.len], payload);
            return payload.len + 2;
        } else if (payload.len <= 65535) {
            if (out_buf.len < payload.len + 4) return error.BufferTooSmall;
            out_buf[0] = 0x81;
            out_buf[1] = 126;
            std.mem.writeInt(u16, out_buf[2..4], @as(u16, @intCast(payload.len)), .big);
            @memcpy(out_buf[4 .. 4 + payload.len], payload);
            return payload.len + 4;
        } else {
            return error.PayloadTooLarge;
        }
    }

    /// Decodes an inbound client-to-server masked frame, unmasking in-place into payload_buf
    pub fn decodeClientFrame(frame_bytes: []const u8, payload_buf: []u8) !DecodedFrame {
        if (frame_bytes.len < 6) return error.IncompleteFrame;

        const b0 = frame_bytes[0];
        const fin = (b0 & 0x80) != 0;
        const opcode: Opcode = @enumFromInt(@as(u4, @truncate(b0 & 0x0F)));

        const b1 = frame_bytes[1];
        const is_masked = (b1 & 0x80) != 0;
        var raw_len: usize = b1 & 0x7F;

        var header_size: usize = 2;
        if (raw_len == 126) {
            if (frame_bytes.len < 4) return error.IncompleteFrame;
            raw_len = std.mem.readInt(u16, frame_bytes[2..4], .big);
            header_size = 4;
        } else if (raw_len == 127) {
            return error.PayloadTooLarge;
        }

        if (payload_buf.len < raw_len) return error.BufferTooSmall;

        if (is_masked) {
            if (frame_bytes.len < header_size + 4 + raw_len) return error.IncompleteFrame;
            const mask = frame_bytes[header_size .. header_size + 4];
            const data_start = header_size + 4;
            const data = frame_bytes[data_start .. data_start + raw_len];

            for (data, 0..) |b, i| {
                payload_buf[i] = b ^ mask[i % 4];
            }
        } else {
            if (frame_bytes.len < header_size + raw_len) return error.IncompleteFrame;
            @memcpy(payload_buf[0..raw_len], frame_bytes[header_size .. header_size + raw_len]);
        }

        return DecodedFrame{
            .fin = fin,
            .opcode = opcode,
            .payload_len = raw_len,
            .is_masked = is_masked,
        };
    }
};
