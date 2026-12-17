// ============================================================================
// KYAOTIK FREESTANDING QR CODE GENERATOR (VERSION 2: 25x25, EC LEVEL L)
// Zero Memory Allocation, Pure Zig Implementation for UEFI GOP Framebuffer
// Capacity: 47 alphanumeric chars (upper-case URLs such as "HTTP://192.168.100.200:8080/P/849201")
// or 32 bytes in 8-bit Byte Mode.
// ============================================================================

const std = @import("std");

pub const QrCode2 = struct {
    pub const SIZE: usize = 25;
    pub const DATA_CODEWORDS: usize = 34;
    pub const EC_CODEWORDS: usize = 10;
    pub const TOTAL_CODEWORDS: usize = DATA_CODEWORDS + EC_CODEWORDS; // 44

    modules: [SIZE][SIZE]bool = [_][SIZE]bool{[_]bool{false} ** SIZE} ** SIZE,
    is_function: [SIZE][SIZE]bool = [_][SIZE]bool{[_]bool{false} ** SIZE} ** SIZE,

    // GF(256) tables (generated at compile-time / init)
    var exp_table: [512]u8 = undefined;
    var log_table: [256]u8 = undefined;
    var gf_initialized: bool = false;

    pub fn initGf() void {
        if (gf_initialized) return;
        var val: u16 = 1;
        var i: usize = 0;
        while (i < 255) : (i += 1) {
            exp_table[i] = @truncate(val);
            exp_table[i + 255] = @truncate(val);
            log_table[val] = @truncate(i);
            val <<= 1;
            if ((val & 0x100) != 0) val ^= 0x11D;
        }
        log_table[0] = 0;
        gf_initialized = true;
    }

    fn gfMul(x: u8, y: u8) u8 {
        if (x == 0 or y == 0) return 0;
        const sum = @as(usize, log_table[x]) + @as(usize, log_table[y]);
        return exp_table[sum];
    }

    // Generator polynomial for 10 EC codewords:
    // (x - a^0)(x - a^1)...(x - a^9)
    const GEN_POLY_10 = [_]u8{
        1, 216, 194, 159, 111, 199, 94, 95, 113, 157, 193,
    };

    const ALNUM_CHARSET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:";

    fn alnumValue(c: u8) u8 {
        return @intCast(std.mem.indexOfScalar(u8, ALNUM_CHARSET, c).?);
    }

    fn isAlphanumeric(text: []const u8) bool {
        for (text) |c| if (std.mem.indexOfScalar(u8, ALNUM_CHARSET, c) == null) return false;
        return true;
    }

    fn appendBits(bits: []u1, bit_len: *usize, value: usize, count: usize) void {
        var b = count;
        while (b > 0) {
            b -= 1;
            bits[bit_len.*] = @truncate(value >> @intCast(b));
            bit_len.* += 1;
        }
    }

    pub fn encode(text: []const u8) QrCode2 {
        initGf();
        var qr = QrCode2{};

        // 1. Data Bit Stream
        var bits: [TOTAL_CODEWORDS * 8]u1 = [_]u1{0} ** (TOTAL_CODEWORDS * 8);
        var bit_len: usize = 0;

        if (isAlphanumeric(text)) {
            // Alphanumeric Mode (0010), 9-bit count, 11 bits per character pair: V2-L fits 47
            // characters, so an upper-case pairing URL fits for every IPv4 address:
            // "HTTP://255.255.255.255:8080/P/123456" is 36.
            const n = @min(text.len, 47);
            appendBits(&bits, &bit_len, 0b0010, 4);
            appendBits(&bits, &bit_len, n, 9);
            var k: usize = 0;
            while (k + 1 < n) : (k += 2) {
                appendBits(&bits, &bit_len, @as(usize, alnumValue(text[k])) * 45 + alnumValue(text[k + 1]), 11);
            }
            if (k < n) appendBits(&bits, &bit_len, alnumValue(text[k]), 6);
        } else {
            // Byte Mode (0100), 8-bit count: max 32 bytes
            const n = @min(text.len, 32);
            appendBits(&bits, &bit_len, 0b0100, 4);
            appendBits(&bits, &bit_len, n, 8);
            for (text[0..n]) |c| appendBits(&bits, &bit_len, c, 8);
        }

        // Terminator: up to 4 zeros
        const term_len = @min(4, (DATA_CODEWORDS * 8) - bit_len);
        var t_i: usize = 0;
        while (t_i < term_len) : (t_i += 1) {
            bits[bit_len] = 0;
            bit_len += 1;
        }

        // Pad to byte boundary
        while (bit_len % 8 != 0) {
            bits[bit_len] = 0;
            bit_len += 1;
        }

        // Pad Codewords: 0xEC, 0x11 alternating
        var codewords: [TOTAL_CODEWORDS]u8 = [_]u8{0} ** TOTAL_CODEWORDS;
        const data_bytes_count = bit_len / 8;
        var byte_idx: usize = 0;
        while (byte_idx < data_bytes_count) : (byte_idx += 1) {
            var byte_val: u8 = 0;
            var bit_pos: usize = 0;
            while (bit_pos < 8) : (bit_pos += 1) {
                byte_val = (byte_val << 1) | @as(u8, bits[byte_idx * 8 + bit_pos]);
            }
            codewords[byte_idx] = byte_val;
        }

        var pad_idx: usize = data_bytes_count;
        var pad_toggle = false;
        while (pad_idx < DATA_CODEWORDS) : (pad_idx += 1) {
            codewords[pad_idx] = if (!pad_toggle) 0xEC else 0x11;
            pad_toggle = !pad_toggle;
        }

        // 2. Reed-Solomon Error Correction Codewords (10 bytes)
        var rem: [EC_CODEWORDS]u8 = [_]u8{0} ** EC_CODEWORDS;
        var cw_i: usize = 0;
        while (cw_i < DATA_CODEWORDS) : (cw_i += 1) {
            const factor = codewords[cw_i] ^ rem[0];
            var j: usize = 0;
            while (j < EC_CODEWORDS - 1) : (j += 1) {
                rem[j] = rem[j + 1] ^ gfMul(GEN_POLY_10[j + 1], factor);
            }
            rem[EC_CODEWORDS - 1] = gfMul(GEN_POLY_10[EC_CODEWORDS], factor);
        }
        var ec_i: usize = 0;
        while (ec_i < EC_CODEWORDS) : (ec_i += 1) {
            codewords[DATA_CODEWORDS + ec_i] = rem[ec_i];
        }

        // 3. Place Function Patterns
        qr.placeFinder(0, 0);
        qr.placeFinder(SIZE - 7, 0);
        qr.placeFinder(0, SIZE - 7);

        // Alignment Pattern at (18, 18) for Version 2
        qr.placeAlignment(18, 18);

        // Timing Patterns at Row 6 and Column 6
        var tp_pos: usize = 8;
        while (tp_pos < SIZE - 8) : (tp_pos += 1) {
            const val = (tp_pos % 2) == 0;
            qr.setFunction(tp_pos, 6, val);
            qr.setFunction(6, tp_pos, val);
        }

        // Dark Module at (8, SIZE - 8) = (8, 17)
        qr.setFunction(8, SIZE - 8, true);

        // Reserve Format Information areas around finders
        var fi_pos: usize = 0;
        while (fi_pos < 9) : (fi_pos += 1) {
            qr.is_function[fi_pos][8] = true;
            qr.is_function[8][fi_pos] = true;
        }
        fi_pos = 0;
        while (fi_pos < 8) : (fi_pos += 1) {
            qr.is_function[SIZE - 1 - fi_pos][8] = true;
            qr.is_function[8][SIZE - 1 - fi_pos] = true;
        }

        // 4. Place Data Codewords (Zig-Zag upward/downward scan)
        var all_bits: [TOTAL_CODEWORDS * 8]u1 = undefined;
        var acw_idx: usize = 0;
        while (acw_idx < TOTAL_CODEWORDS) : (acw_idx += 1) {
            var ab_idx: usize = 0;
            while (ab_idx < 8) : (ab_idx += 1) {
                all_bits[acw_idx * 8 + ab_idx] = @truncate((codewords[acw_idx] >> @intCast(7 - ab_idx)) & 1);
            }
        }

        var bit_cursor: usize = 0;
        var right: usize = SIZE - 1;
        var going_up = true;

        while (right > 0) {
            if (right == 6) right -= 1; // Skip vertical timing column

            var row_step: usize = 0;
            while (row_step < SIZE) : (row_step += 1) {
                const y = if (going_up) (SIZE - 1 - row_step) else row_step;
                var col_offset: usize = 0;
                while (col_offset < 2) : (col_offset += 1) {
                    const x = right - col_offset;
                    if (!qr.is_function[y][x]) {
                        var bit_val: bool = false;
                        if (bit_cursor < all_bits.len) {
                            bit_val = all_bits[bit_cursor] == 1;
                            bit_cursor += 1;
                        }
                        // Mask Pattern 0: (row + col) % 2 == 0
                        const mask = ((y + x) % 2) == 0;
                        qr.modules[y][x] = bit_val != mask;
                    }
                }
            }
            if (right < 2) break;
            right -= 2;
            going_up = !going_up;
        }

        // 5. Place Format Information: EC Level L (01), Mask 0 (000)
        // Format bits with BCH(15, 5) code and XOR mask 0x5412: 0x77C4
        const format_bits: u15 = 0x77C4;

        // Vertical format bits (along column 8)
        var vf_idx: usize = 0;
        while (vf_idx < 15) : (vf_idx += 1) {
            const bit = ((format_bits >> @intCast(vf_idx)) & 1) == 1;
            if (vf_idx < 6) {
                qr.modules[vf_idx][8] = bit;
            } else if (vf_idx < 8) {
                qr.modules[vf_idx + 1][8] = bit;
            } else {
                qr.modules[SIZE - 15 + vf_idx][8] = bit;
            }
        }

        // Horizontal format bits (along row 8)
        var hf_idx: usize = 0;
        while (hf_idx < 15) : (hf_idx += 1) {
            const bit = ((format_bits >> @intCast(hf_idx)) & 1) == 1;
            if (hf_idx < 8) {
                qr.modules[8][SIZE - hf_idx - 1] = bit;
            } else if (hf_idx < 9) {
                qr.modules[8][15 - hf_idx] = bit;
            } else {
                qr.modules[8][15 - hf_idx - 1] = bit;
            }
        }

        // Dark module at (8, SIZE - 8)
        qr.modules[SIZE - 8][8] = true;

        return qr;
    }

    fn setFunction(self: *QrCode2, x: usize, y: usize, val: bool) void {
        self.modules[y][x] = val;
        self.is_function[y][x] = true;
    }

    fn placeFinder(self: *QrCode2, start_x: usize, start_y: usize) void {
        // 7x7 Finder Pattern with 1-module white separator
        var dy: usize = 0;
        while (dy < 7) : (dy += 1) {
            var dx: usize = 0;
            while (dx < 7) : (dx += 1) {
                const is_border = dx == 0 or dx == 6 or dy == 0 or dy == 6;
                const is_center = dx >= 2 and dx <= 4 and dy >= 2 and dy <= 4;
                self.setFunction(start_x + dx, start_y + dy, is_border or is_center);
            }
        }
        // Horizontal & Vertical Separators
        if (start_x + 7 < SIZE) {
            dy = 0;
            while (dy < 8) : (dy += 1) {
                if (start_y + dy < SIZE) self.setFunction(start_x + 7, start_y + dy, false);
            }
        }
        if (start_x > 0) {
            dy = 0;
            while (dy < 8) : (dy += 1) {
                if (start_y + dy < SIZE) self.setFunction(start_x - 1, start_y + dy, false);
            }
        }
        if (start_y + 7 < SIZE) {
            var dx: usize = 0;
            while (dx < 8) : (dx += 1) {
                if (start_x + dx < SIZE) self.setFunction(start_x + dx, start_y + 7, false);
            }
        }
        if (start_y > 0) {
            var dx: usize = 0;
            while (dx < 8) : (dx += 1) {
                if (start_x + dx < SIZE) self.setFunction(start_x + dx, start_y - 1, false);
            }
        }
    }

    fn placeAlignment(self: *QrCode2, cx: usize, cy: usize) void {
        const start_x = cx - 2;
        const start_y = cy - 2;
        var dy: usize = 0;
        while (dy < 5) : (dy += 1) {
            var dx: usize = 0;
            while (dx < 5) : (dx += 1) {
                const is_border = dx == 0 or dx == 4 or dy == 0 or dy == 4;
                const is_center = dx == 2 and dy == 2;
                self.setFunction(start_x + dx, start_y + dy, is_border or is_center);
            }
        }
    }
};
