const std = @import("std");
const builtin = @import("builtin");

/// Supported GOP/Framebuffer Pixel Formats
pub const PixelFormat = enum(u8) {
    bgra8888 = 0,
    rgba8888 = 1,

    pub fn toString(self: PixelFormat) []const u8 {
        return switch (self) {
            .bgra8888 => "BGRA8888",
            .rgba8888 => "RGBA8888",
        };
    }
};

/// 32-bit RGBA Color representation with alpha blending and format encoding
pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub const Black = Color{ .r = 0, .g = 0, .b = 0, .a = 255 };
    pub const White = Color{ .r = 255, .g = 255, .b = 255, .a = 255 };
    pub const Red = Color{ .r = 255, .g = 0, .b = 0, .a = 255 };
    pub const Green = Color{ .r = 0, .g = 255, .b = 0, .a = 255 };
    pub const Blue = Color{ .r = 0, .g = 0, .b = 255, .a = 255 };
    pub const DarkGray = Color{ .r = 40, .g = 40, .b = 40, .a = 255 };
    pub const DarkSlate = Color{ .r = 10, .g = 14, .b = 23, .a = 255 }; // #0A0E17 Kyaotik Deep Void Black
    pub const LightGray = Color{ .r = 180, .g = 180, .b = 180, .a = 255 };

    // Cyber / Kyaotik OS Signature Neon Palette
    pub const DeepVoidBlack = Color{ .r = 10, .g = 14, .b = 23, .a = 255 }; // #0A0E17
    pub const CyberNeonGreen = Color{ .r = 0, .g = 255, .b = 136, .a = 255 }; // #00FF88
    pub const MatrixCyan = Color{ .r = 0, .g = 229, .b = 255, .a = 255 }; // #00E5FF
    pub const ElectricAmber = Color{ .r = 255, .g = 184, .b = 0, .a = 255 }; // #FFB800
    pub const CrimsonAlert = Color{ .r = 255, .g = 51, .b = 102, .a = 255 }; // #FF3366
    pub const NeonMagenta = Color{ .r = 255, .g = 0, .b = 212, .a = 255 }; // #FF00D4
    pub const VioletGlow = Color{ .r = 157, .g = 0, .b = 255, .a = 255 }; // #9D00FF

    pub fn fromRgb(r: u8, g: u8, b: u8) Color {
        return .{ .r = r, .g = g, .b = b, .a = 255 };
    }

    pub fn fromRgba(r: u8, g: u8, b: u8, a: u8) Color {
        return .{ .r = r, .g = g, .b = b, .a = a };
    }

    pub fn fromHex(hex: u32) Color {
        const raw_a: u8 = @truncate((hex >> 24) & 0xFF);
        const a: u8 = if (raw_a == 0 and hex <= 0xFFFFFF) 255 else raw_a;
        return .{
            .r = @truncate((hex >> 16) & 0xFF),
            .g = @truncate((hex >> 8) & 0xFF),
            .b = @truncate(hex & 0xFF),
            .a = a,
        };
    }

    /// Encode into 32-bit hardware pixel word based on framebuffer format
    pub fn toRaw(self: Color, format: PixelFormat) u32 {
        return switch (format) {
            .bgra8888 => (@as(u32, self.a) << 24) | (@as(u32, self.r) << 16) | (@as(u32, self.g) << 8) | @as(u32, self.b),
            .rgba8888 => (@as(u32, self.a) << 24) | (@as(u32, self.b) << 16) | (@as(u32, self.g) << 8) | @as(u32, self.r),
        };
    }

    /// Decode from 32-bit hardware pixel word
    pub fn fromRaw(raw: u32, format: PixelFormat) Color {
        return switch (format) {
            .bgra8888 => .{
                .b = @truncate(raw & 0xFF),
                .g = @truncate((raw >> 8) & 0xFF),
                .r = @truncate((raw >> 16) & 0xFF),
                .a = @truncate((raw >> 24) & 0xFF),
            },
            .rgba8888 => .{
                .r = @truncate(raw & 0xFF),
                .g = @truncate((raw >> 8) & 0xFF),
                .b = @truncate((raw >> 16) & 0xFF),
                .a = @truncate((raw >> 24) & 0xFF),
            },
        };
    }

    /// Fast integer alpha blending: result = (fg * a + bg * (255 - a)) / 255
    pub fn blend(bg: Color, fg: Color) Color {
        if (fg.a == 255) return fg;
        if (fg.a == 0) return bg;

        const alpha: u32 = fg.a;
        const inv_alpha: u32 = 255 - alpha;

        const r: u8 = @truncate((@as(u32, fg.r) * alpha + @as(u32, bg.r) * inv_alpha) / 255);
        const g: u8 = @truncate((@as(u32, fg.g) * alpha + @as(u32, bg.g) * inv_alpha) / 255);
        const b: u8 = @truncate((@as(u32, fg.b) * alpha + @as(u32, bg.b) * inv_alpha) / 255);

        return .{ .r = r, .g = g, .b = b, .a = 255 };
    }
};

/// 95-character printable ASCII (32..126) 8x8 bitmap font table.
/// Each character is represented by 8 bytes (each byte = 8 horizontal pixels, MSB = leftmost pixel).
pub const FONT_8X8 = [95][8]u8{
    [_]u8{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }, // ' ' 32
    [_]u8{ 0x18, 0x3C, 0x3C, 0x18, 0x18, 0x00, 0x18, 0x00 }, // '!' 33
    [_]u8{ 0x66, 0x66, 0x24, 0x00, 0x00, 0x00, 0x00, 0x00 }, // '"' 34
    [_]u8{ 0x6C, 0x6C, 0xFE, 0x6C, 0xFE, 0x6C, 0x6C, 0x00 }, // '#' 35
    [_]u8{ 0x18, 0x3E, 0x60, 0x3C, 0x06, 0x7C, 0x18, 0x00 }, // '$' 36
    [_]u8{ 0x00, 0x66, 0xA6, 0xD8, 0x1B, 0x65, 0x66, 0x00 }, // '%' 37
    [_]u8{ 0x38, 0x6C, 0x38, 0x76, 0xDC, 0xCC, 0x76, 0x00 }, // '&' 38
    [_]u8{ 0x18, 0x18, 0x30, 0x00, 0x00, 0x00, 0x00, 0x00 }, // '\'' 39
    [_]u8{ 0x0C, 0x18, 0x30, 0x30, 0x30, 0x18, 0x0C, 0x00 }, // '(' 40
    [_]u8{ 0x30, 0x18, 0x0C, 0x0C, 0x0C, 0x18, 0x30, 0x00 }, // ')' 41
    [_]u8{ 0x00, 0x66, 0x3C, 0xFF, 0x3C, 0x66, 0x00, 0x00 }, // '*' 42
    [_]u8{ 0x00, 0x18, 0x18, 0x7E, 0x18, 0x18, 0x00, 0x00 }, // '+' 43
    [_]u8{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x18, 0x18, 0x30 }, // ',' 44
    [_]u8{ 0x00, 0x00, 0x00, 0x7E, 0x00, 0x00, 0x00, 0x00 }, // '-' 45
    [_]u8{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x18, 0x18, 0x00 }, // '.' 46
    [_]u8{ 0x06, 0x0C, 0x18, 0x30, 0x60, 0xC0, 0x80, 0x00 }, // '/' 47
    [_]u8{ 0x3C, 0x66, 0x6E, 0x76, 0x66, 0x66, 0x3C, 0x00 }, // '0' 48
    [_]u8{ 0x18, 0x38, 0x18, 0x18, 0x18, 0x18, 0x7E, 0x00 }, // '1' 49
    [_]u8{ 0x3C, 0x66, 0x06, 0x0C, 0x18, 0x30, 0x7E, 0x00 }, // '2' 50
    [_]u8{ 0x3C, 0x66, 0x06, 0x1C, 0x06, 0x66, 0x3C, 0x00 }, // '3' 51
    [_]u8{ 0x0C, 0x1C, 0x3C, 0x6C, 0xFE, 0x0C, 0x0C, 0x00 }, // '4' 52
    [_]u8{ 0x7E, 0x60, 0x7C, 0x06, 0x06, 0x66, 0x3C, 0x00 }, // '5' 53
    [_]u8{ 0x1C, 0x30, 0x60, 0x7C, 0x66, 0x66, 0x3C, 0x00 }, // '6' 54
    [_]u8{ 0x7E, 0x06, 0x0C, 0x18, 0x30, 0x30, 0x30, 0x00 }, // '7' 55
    [_]u8{ 0x3C, 0x66, 0x66, 0x3C, 0x66, 0x66, 0x3C, 0x00 }, // '8' 56
    [_]u8{ 0x3C, 0x66, 0x66, 0x3E, 0x06, 0x0C, 0x38, 0x00 }, // '9' 57
    [_]u8{ 0x00, 0x18, 0x18, 0x00, 0x18, 0x18, 0x00, 0x00 }, // ':' 58
    [_]u8{ 0x00, 0x18, 0x18, 0x00, 0x18, 0x18, 0x30, 0x00 }, // ';' 59
    [_]u8{ 0x06, 0x0C, 0x18, 0x30, 0x18, 0x0C, 0x06, 0x00 }, // '<' 60
    [_]u8{ 0x00, 0x00, 0x7E, 0x00, 0x7E, 0x00, 0x00, 0x00 }, // '=' 61
    [_]u8{ 0x60, 0x30, 0x18, 0x0C, 0x18, 0x30, 0x60, 0x00 }, // '>' 62
    [_]u8{ 0x3C, 0x66, 0x0C, 0x18, 0x18, 0x00, 0x18, 0x00 }, // '?' 63
    [_]u8{ 0x3C, 0x66, 0x6E, 0x6A, 0x6E, 0x60, 0x3C, 0x00 }, // '@' 64
    [_]u8{ 0x18, 0x3C, 0x66, 0x7E, 0x66, 0x66, 0x66, 0x00 }, // 'A' 65
    [_]u8{ 0x7C, 0x66, 0x66, 0x7C, 0x66, 0x66, 0x7C, 0x00 }, // 'B' 66
    [_]u8{ 0x3C, 0x66, 0x60, 0x60, 0x60, 0x66, 0x3C, 0x00 }, // 'C' 67
    [_]u8{ 0x78, 0x6C, 0x66, 0x66, 0x66, 0x6C, 0x78, 0x00 }, // 'D' 68
    [_]u8{ 0x7E, 0x60, 0x60, 0x7C, 0x60, 0x60, 0x7E, 0x00 }, // 'E' 69
    [_]u8{ 0x7E, 0x60, 0x60, 0x7C, 0x60, 0x60, 0x60, 0x00 }, // 'F' 70
    [_]u8{ 0x3C, 0x66, 0x60, 0x6E, 0x66, 0x66, 0x3C, 0x00 }, // 'G' 71
    [_]u8{ 0x66, 0x66, 0x66, 0x7E, 0x66, 0x66, 0x66, 0x00 }, // 'H' 72
    [_]u8{ 0x3C, 0x18, 0x18, 0x18, 0x18, 0x18, 0x3C, 0x00 }, // 'I' 73
    [_]u8{ 0x1E, 0x0C, 0x0C, 0x0C, 0x0C, 0x6C, 0x38, 0x00 }, // 'J' 74
    [_]u8{ 0x66, 0x6C, 0x78, 0x70, 0x78, 0x6C, 0x66, 0x00 }, // 'K' 75
    [_]u8{ 0x60, 0x60, 0x60, 0x60, 0x60, 0x60, 0x7E, 0x00 }, // 'L' 76
    [_]u8{ 0x63, 0x77, 0x7F, 0x6B, 0x63, 0x63, 0x63, 0x00 }, // 'M' 77
    [_]u8{ 0x66, 0x76, 0x7E, 0x7E, 0x6E, 0x66, 0x66, 0x00 }, // 'N' 78
    [_]u8{ 0x3C, 0x66, 0x66, 0x66, 0x66, 0x66, 0x3C, 0x00 }, // 'O' 79
    [_]u8{ 0x7C, 0x66, 0x66, 0x7C, 0x60, 0x60, 0x60, 0x00 }, // 'P' 80
    [_]u8{ 0x3C, 0x66, 0x66, 0x66, 0x6A, 0x6C, 0x36, 0x00 }, // 'Q' 81
    [_]u8{ 0x7C, 0x66, 0x66, 0x7C, 0x6C, 0x66, 0x66, 0x00 }, // 'R' 82
    [_]u8{ 0x3C, 0x66, 0x60, 0x3C, 0x06, 0x66, 0x3C, 0x00 }, // 'S' 83
    [_]u8{ 0x7E, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x00 }, // 'T' 84
    [_]u8{ 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x3C, 0x00 }, // 'U' 85
    [_]u8{ 0x66, 0x66, 0x66, 0x66, 0x66, 0x3C, 0x18, 0x00 }, // 'V' 86
    [_]u8{ 0x63, 0x63, 0x63, 0x6B, 0x7F, 0x77, 0x63, 0x00 }, // 'W' 87
    [_]u8{ 0x66, 0x66, 0x3C, 0x18, 0x3C, 0x66, 0x66, 0x00 }, // 'X' 88
    [_]u8{ 0x66, 0x66, 0x66, 0x3C, 0x18, 0x18, 0x18, 0x00 }, // 'Y' 89
    [_]u8{ 0x7E, 0x06, 0x0C, 0x18, 0x30, 0x60, 0x7E, 0x00 }, // 'Z' 90
    [_]u8{ 0x3C, 0x30, 0x30, 0x30, 0x30, 0x30, 0x3C, 0x00 }, // '[' 91
    [_]u8{ 0xC0, 0x60, 0x30, 0x18, 0x0C, 0x06, 0x02, 0x00 }, // '\' 92
    [_]u8{ 0x3C, 0x0C, 0x0C, 0x0C, 0x0C, 0x0C, 0x3C, 0x00 }, // ']' 93
    [_]u8{ 0x18, 0x3C, 0x66, 0x00, 0x00, 0x00, 0x00, 0x00 }, // '^' 94
    [_]u8{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF }, // '_' 95
    [_]u8{ 0x30, 0x18, 0x0C, 0x00, 0x00, 0x00, 0x00, 0x00 }, // '`' 96
    [_]u8{ 0x00, 0x00, 0x3C, 0x06, 0x3E, 0x66, 0x3E, 0x00 }, // 'a' 97
    [_]u8{ 0x60, 0x60, 0x7C, 0x66, 0x66, 0x66, 0x7C, 0x00 }, // 'b' 98
    [_]u8{ 0x00, 0x00, 0x3C, 0x60, 0x60, 0x60, 0x3C, 0x00 }, // 'c' 99
    [_]u8{ 0x06, 0x06, 0x3E, 0x66, 0x66, 0x66, 0x3E, 0x00 }, // 'd' 100
    [_]u8{ 0x00, 0x00, 0x3C, 0x66, 0x7E, 0x60, 0x3C, 0x00 }, // 'e' 101
    [_]u8{ 0x1C, 0x30, 0x78, 0x30, 0x30, 0x30, 0x30, 0x00 }, // 'f' 102
    [_]u8{ 0x00, 0x00, 0x3E, 0x66, 0x66, 0x3E, 0x06, 0x3C }, // 'g' 103
    [_]u8{ 0x60, 0x60, 0x7C, 0x66, 0x66, 0x66, 0x66, 0x00 }, // 'h' 104
    [_]u8{ 0x18, 0x00, 0x38, 0x18, 0x18, 0x18, 0x3C, 0x00 }, // 'i' 105
    [_]u8{ 0x06, 0x00, 0x0E, 0x06, 0x06, 0x66, 0x3C, 0x00 }, // 'j' 106
    [_]u8{ 0x60, 0x60, 0x66, 0x6C, 0x78, 0x6C, 0x66, 0x00 }, // 'k' 107
    [_]u8{ 0x38, 0x18, 0x18, 0x18, 0x18, 0x18, 0x3C, 0x00 }, // 'l' 108
    [_]u8{ 0x00, 0x00, 0x66, 0x7F, 0x7F, 0x6B, 0x63, 0x00 }, // 'm' 109
    [_]u8{ 0x00, 0x00, 0x7C, 0x66, 0x66, 0x66, 0x66, 0x00 }, // 'n' 110
    [_]u8{ 0x00, 0x00, 0x3C, 0x66, 0x66, 0x66, 0x3C, 0x00 }, // 'o' 111
    [_]u8{ 0x00, 0x00, 0x7C, 0x66, 0x66, 0x7C, 0x60, 0x60 }, // 'p' 112
    [_]u8{ 0x00, 0x00, 0x3E, 0x66, 0x66, 0x3E, 0x06, 0x06 }, // 'q' 113
    [_]u8{ 0x00, 0x00, 0x7C, 0x66, 0x60, 0x60, 0x60, 0x00 }, // 'r' 114
    [_]u8{ 0x00, 0x00, 0x3E, 0x60, 0x3C, 0x06, 0x7C, 0x00 }, // 's' 115
    [_]u8{ 0x30, 0x30, 0x78, 0x30, 0x30, 0x34, 0x18, 0x00 }, // 't' 116
    [_]u8{ 0x00, 0x00, 0x66, 0x66, 0x66, 0x66, 0x3E, 0x00 }, // 'u' 117
    [_]u8{ 0x00, 0x00, 0x66, 0x66, 0x66, 0x3C, 0x18, 0x00 }, // 'v' 118
    [_]u8{ 0x00, 0x00, 0x63, 0x6B, 0x7F, 0x77, 0x63, 0x00 }, // 'w' 119
    [_]u8{ 0x00, 0x00, 0x66, 0x3C, 0x18, 0x3C, 0x66, 0x00 }, // 'x' 120
    [_]u8{ 0x00, 0x00, 0x66, 0x66, 0x66, 0x3E, 0x0C, 0x38 }, // 'y' 121
    [_]u8{ 0x00, 0x00, 0x7E, 0x0C, 0x18, 0x30, 0x7E, 0x00 }, // 'z' 122
    [_]u8{ 0x0E, 0x18, 0x18, 0x70, 0x18, 0x18, 0x0E, 0x00 }, // '{' 123
    [_]u8{ 0x18, 0x18, 0x18, 0x00, 0x18, 0x18, 0x18, 0x00 }, // '|' 124
    [_]u8{ 0x70, 0x18, 0x18, 0x0E, 0x18, 0x18, 0x70, 0x00 }, // '}' 125
    [_]u8{ 0x76, 0xDC, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }, // '~' 126
};

/// Zero-driver, bare-metal SIMD Framebuffer
pub const Framebuffer = struct {
    base: [*]u8,
    width: u32,
    height: u32,
    pitch: u32, // bytes per scanline, pitch >= width * 4
    format: PixelFormat = .bgra8888,

    pub const SIMD_WIDTH: usize = 8; // 8 x 32-bit words = 256 bits (32 bytes)
    pub const SimdVec = @Vector(SIMD_WIDTH, u32);

    /// Get raw pointer to a row in the framebuffer
    pub inline fn rowPtr(self: Framebuffer, y: u32) [*]u8 {
        return self.base + (@as(usize, y) * self.pitch);
    }

    /// Get pointer to specific pixel as u32
    pub inline fn pixelPtr(self: Framebuffer, x: u32, y: u32) *u32 {
        const row = self.rowPtr(y);
        const ptr: *u32 = @ptrCast(@alignCast(row + (@as(usize, x) * 4)));
        return ptr;
    }

    /// Get color at pixel (x, y)
    pub fn getPixel(self: Framebuffer, x: u32, y: u32) Color {
        if (x >= self.width or y >= self.height) return Color.Black;
        const raw = self.pixelPtr(x, y).*;
        return Color.fromRaw(raw, self.format);
    }

    /// Checked pixel plot with clipping
    pub inline fn drawPixel(self: Framebuffer, x: i32, y: i32, color: Color) void {
        if (x < 0 or y < 0) return;
        const ux: u32 = @intCast(x);
        const uy: u32 = @intCast(y);
        if (ux >= self.width or uy >= self.height) return;

        const raw = color.toRaw(self.format);
        self.pixelPtr(ux, uy).* = raw;
    }

    /// Direct raw pixel plot with clipping
    pub inline fn drawPixelRaw(self: Framebuffer, x: i32, y: i32, raw_color: u32) void {
        if (x < 0 or y < 0) return;
        const ux: u32 = @intCast(x);
        const uy: u32 = @intCast(y);
        if (ux >= self.width or uy >= self.height) return;

        self.pixelPtr(ux, uy).* = raw_color;
    }

    /// Alpha blended pixel plot with clipping
    pub inline fn drawPixelBlend(self: Framebuffer, x: i32, y: i32, color: Color) void {
        if (x < 0 or y < 0) return;
        const ux: u32 = @intCast(x);
        const uy: u32 = @intCast(y);
        if (ux >= self.width or uy >= self.height) return;
        if (color.a == 0) return;

        const target = self.pixelPtr(ux, uy);
        if (color.a == 255) {
            target.* = color.toRaw(self.format);
            return;
        }

        const bg = Color.fromRaw(target.*, self.format);
        const blended = Color.blend(bg, color);
        target.* = blended.toRaw(self.format);
    }

    /// Saturating additive color accumulation for glowing manifold / particle points
    pub inline fn drawPixelAdd(self: Framebuffer, x: i32, y: i32, r: u8, g: u8, b: u8) void {
        if (x < 0 or y < 0) return;
        const ux: u32 = @intCast(x);
        const uy: u32 = @intCast(y);
        if (ux >= self.width or uy >= self.height) return;

        const target = self.pixelPtr(ux, uy);
        const curr = Color.fromRaw(target.*, self.format);

        const nr: u8 = @intCast(@min(255, @as(u16, curr.r) + r));
        const ng: u8 = @intCast(@min(255, @as(u16, curr.g) + g));
        const nb: u8 = @intCast(@min(255, @as(u16, curr.b) + b));

        const new_color = Color{ .r = nr, .g = ng, .b = nb, .a = 255 };
        target.* = new_color.toRaw(self.format);
    }

    /// Clears entire framebuffer row-by-row respecting pitch with 32-byte SIMD vector stores.
    pub fn clear(self: Framebuffer, color: Color) void {
        const raw = color.toRaw(self.format);
        const vec: SimdVec = @splat(raw);

        var y: u32 = 0;
        while (y < self.height) : (y += 1) {
            const row_bytes = self.rowPtr(y);
            var x: usize = 0;

            // Aligned SIMD loop for width
            while (x + SIMD_WIDTH <= self.width) : (x += SIMD_WIDTH) {
                const dst: *align(1) SimdVec = @ptrCast(row_bytes + (x * 4));
                dst.* = vec;
            }

            // Scalar tail
            while (x < self.width) : (x += 1) {
                const dst: *u32 = @ptrCast(@alignCast(row_bytes + (x * 4)));
                dst.* = raw;
            }
        }
    }

    /// Fills a rectangle with strict coordinate clipping.
    /// Uses aligned 32-byte vector stores for the interior, scalar writes for head and tail.
    pub fn fillRect(self: Framebuffer, x: i32, y: i32, w: i32, h: i32, color: Color) void {
        if (w <= 0 or h <= 0) return;

        // Clip rectangle to [0, width) x [0, height)
        const x0: usize = @intCast(@max(0, x));
        const y0: usize = @intCast(@max(0, y));
        const x1_clamped = @max(0, @min(@as(i64, self.width), @as(i64, x) + w));
        const y1_clamped = @max(0, @min(@as(i64, self.height), @as(i64, y) + h));
        const x1: usize = @intCast(x1_clamped);
        const y1: usize = @intCast(y1_clamped);

        if (x0 >= x1 or y0 >= y1) return;

        const count = x1 - x0;
        const raw = color.toRaw(self.format);
        const vec: SimdVec = @splat(raw);

        var row_idx = y0;
        while (row_idx < y1) : (row_idx += 1) {
            const row_start = self.rowPtr(@intCast(row_idx));
            var col_idx = x0;

            // Head: scalar until 32-byte aligned address
            while (col_idx < x1 and ((@intFromPtr(row_start + (col_idx * 4)) & 31) != 0)) : (col_idx += 1) {
                const dst: *u32 = @ptrCast(@alignCast(row_start + (col_idx * 4)));
                dst.* = raw;
            }

            // SIMD Body: 32-byte aligned stores
            if (col_idx < x1) {
                while (col_idx + SIMD_WIDTH <= x1) : (col_idx += SIMD_WIDTH) {
                    const dst: *align(32) SimdVec = @ptrCast(@alignCast(row_start + (col_idx * 4)));
                    dst.* = vec;
                }
            }

            // Tail: remaining scalar pixels
            while (col_idx < x1) : (col_idx += 1) {
                const dst: *u32 = @ptrCast(@alignCast(row_start + (col_idx * 4)));
                dst.* = raw;
            }
        }
        _ = count;
    }

    /// Copies scanline data (BLIT) with strict clipping
    pub fn blitRow(self: Framebuffer, x: i32, y: i32, data: []const u8) void {
        if (y < 0 or y >= self.height) return;
        const uy: u32 = @intCast(y);

        // Each pixel is 4 bytes
        const total_pixels: usize = data.len / 4;
        if (total_pixels == 0) return;

        const src_x0: i32 = if (x < 0) -x else 0;
        if (src_x0 >= total_pixels) return;

        const dst_x0: usize = @intCast(@max(0, x));
        if (dst_x0 >= self.width) return;

        const copy_pixels = @min(total_pixels - @as(usize, @intCast(src_x0)), self.width - dst_x0);
        if (copy_pixels == 0) return;

        const dst_ptr = self.rowPtr(uy) + (dst_x0 * 4);
        const src_ptr = data.ptr + (@as(usize, @intCast(src_x0)) * 4);
        @memcpy(dst_ptr[0 .. copy_pixels * 4], src_ptr[0 .. copy_pixels * 4]);
    }

    /// Fast horizontal line rasterizer with clipping
    pub fn drawHLine(self: Framebuffer, x0: i32, x1: i32, y: i32, color: Color) void {
        if (y < 0 or y >= self.height) return;
        const min_x = @min(x0, x1);
        const max_x = @max(x0, x1);
        self.fillRect(min_x, y, max_x - min_x + 1, 1, color);
    }

    /// Fast vertical line rasterizer with clipping
    pub fn drawVLine(self: Framebuffer, x: i32, y0: i32, y1: i32, color: Color) void {
        if (x < 0 or x >= self.width) return;
        const min_y = @min(y0, y1);
        const max_y = @max(y0, y1);
        self.fillRect(x, min_y, 1, max_y - min_y + 1, color);
    }

    /// Wireframe rectangle outline
    pub fn drawRect(self: Framebuffer, x: i32, y: i32, w: i32, h: i32, color: Color) void {
        if (w <= 0 or h <= 0) return;
        self.drawHLine(x, x + w - 1, y, color);
        self.drawHLine(x, x + w - 1, y + h - 1, color);
        self.drawVLine(x, y, y + h - 1, color);
        self.drawVLine(x + w - 1, y, y + h - 1, color);
    }

    /// Bresenham line algorithm with strict bounds clipping
    pub fn drawLine(self: Framebuffer, x0_in: i32, y0_in: i32, x1_in: i32, y1_in: i32, color: Color) void {
        var x0 = x0_in;
        var y0 = y0_in;
        const x1 = x1_in;
        const y1 = y1_in;

        const dx = @abs(x1 - x0);
        const sx: i32 = if (x0 < x1) 1 else -1;
        const dy = -@as(i64, @intCast(@abs(y1 - y0)));
        const sy: i32 = if (y0 < y1) 1 else -1;
        var err: i64 = @as(i64, @intCast(dx)) + dy;

        while (true) {
            self.drawPixel(x0, y0, color);
            if (x0 == x1 and y0 == y1) break;
            const e2 = 2 * err;
            if (e2 >= dy) {
                err += dy;
                x0 += sx;
            }
            if (e2 <= @as(i64, @intCast(dx))) {
                err += @as(i64, @intCast(dx));
                y0 += sy;
            }
        }
    }

    /// Render single 8x8 ASCII character
    pub fn drawChar(self: Framebuffer, x: i32, y: i32, char: u8, fg: Color, bg: ?Color) void {
        if (char < 32 or char > 126) return;
        const glyph = FONT_8X8[char - 32];

        var row: i32 = 0;
        while (row < 8) : (row += 1) {
            const bits = glyph[@intCast(row)];
            var col: i32 = 0;
            while (col < 8) : (col += 1) {
                const bit_set = (bits & (@as(u8, 0x80) >> @intCast(col))) != 0;
                if (bit_set) {
                    self.drawPixel(x + col, y + row, fg);
                } else if (bg) |bg_color| {
                    self.drawPixel(x + col, y + row, bg_color);
                }
            }
        }
    }

    /// Render text string using 8x8 font
    pub fn drawString(self: Framebuffer, x: i32, y: i32, text: []const u8, fg: Color, bg: ?Color) void {
        var cur_x = x;
        for (text) |ch| {
            if (ch == '\n') {
                cur_x = x;
                continue;
            }
            self.drawChar(cur_x, y, ch, fg, bg);
            cur_x += 8;
        }
    }
};
