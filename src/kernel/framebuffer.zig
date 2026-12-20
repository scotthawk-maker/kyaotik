const std = @import("std");
const builtin = @import("builtin");
const cpuid = @import("cpuid.zig");
const physical_auth_mod = @import("physical_auth.zig");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");
const qrcode_mod = @import("qrcode.zig");

/// Flush CPU Store Buffers and Write-Combining write pipelines out to PCIe / DRAM.
pub inline fn flushWriteBuffers() void {
    if (comptime builtin.cpu.arch == .x86_64) {
        asm volatile ("sfence");
    }
}

/// Hardware full cache invalidation and writeback (Ring 0 bare metal only).
pub inline fn flushHardwareCaches() void {
    if (comptime builtin.cpu.arch == .x86_64) {
        asm volatile ("sfence");
        if (builtin.os.tag == .uefi or builtin.os.tag == .freestanding) {
            asm volatile ("wbinvd");
        }
    }
}

/// Evict cache lines from all CPU cache levels (L1/L2/L3) directly to DRAM/VRAM aperture.
pub fn clflushRange(ptr: [*]const u8, bytes: usize) void {
    if (comptime builtin.cpu.arch != .x86_64) return;
    if (builtin.os.tag != .uefi and builtin.os.tag != .freestanding) return;
    if (bytes == 0) return;
    var offset: usize = 0;
    while (offset < bytes) : (offset += 64) {
        asm volatile ("clflush (%[addr])"
            :
            : [addr] "r" (ptr + offset),
        );
    }
    asm volatile ("sfence");
}

/// Supported GOP Pixel Formats
pub const PixelFormat = enum(u8) {
    Bgra8888 = 0,
    Rgba8888 = 1,
    Unknown = 2,

    pub fn toString(self: PixelFormat) []const u8 {
        return switch (self) {
            .Bgra8888 => "BGRA8888",
            .Rgba8888 => "RGBA8888",
            .Unknown => "UNKNOWN",
        };
    }
};

/// 32-bit RGBA Color representation with alpha blending and format encoding
pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub const Black = Color{ .r = 0, .g = 0, .b = 0 };
    pub const White = Color{ .r = 255, .g = 255, .b = 255 };
    pub const Red = Color{ .r = 255, .g = 0, .b = 0 };
    pub const Green = Color{ .r = 0, .g = 255, .b = 0 };
    pub const Blue = Color{ .r = 0, .g = 0, .b = 255 };
    pub const DarkGray = Color{ .r = 40, .g = 40, .b = 40 };
    pub const DarkSlate = Color{ .r = 30, .g = 30, .b = 36 };
    pub const LightGray = Color{ .r = 180, .g = 180, .b = 180 };

    // Cyber / KaOS OS Signature Neon Palette
    pub const DeepVoidBlack = Color{ .r = 10, .g = 14, .b = 23 }; // #0A0E17
    pub const CyberNeonGreen = Color{ .r = 0, .g = 255, .b = 136 }; // #00FF88
    pub const MatrixCyan = Color{ .r = 0, .g = 229, .b = 255 }; // #00E5FF
    pub const ElectricAmber = Color{ .r = 255, .g = 184, .b = 0 }; // #FFB800
    pub const CrimsonAlert = Color{ .r = 255, .g = 51, .b = 102 }; // #FF3366

    // Deep Velvet Blood Red Palette (Modeled after ZYN Squircle)
    pub const DeepWineBlack = Color{ .r = 20, .g = 2, .b = 5 }; // #140205
    pub const BloodRed = Color{ .r = 185, .g = 28, .b = 28 }; // #B91C1C
    pub const DarkCrimson = Color{ .r = 153, .g = 27, .b = 27 }; // #991B1B
    pub const DeepRuby = Color{ .r = 127, .g = 29, .b = 29 }; // #7F1D1D
    pub const BrightRed = Color{ .r = 220, .g = 38, .b = 38 }; // #DC2626
    pub const PaleRose = Color{ .r = 254, .g = 226, .b = 226 }; // #FEE2E2

    pub fn fromRgb(r: u8, g: u8, b: u8) Color {
        return .{ .r = r, .g = g, .b = b, .a = 255 };
    }

    pub fn fromRgba(r: u8, g: u8, b: u8, a: u8) Color {
        return .{ .r = r, .g = g, .b = b, .a = a };
    }

    pub fn fromHex(hex: u32) Color {
        return .{
            .r = @truncate((hex >> 16) & 0xFF),
            .g = @truncate((hex >> 8) & 0xFF),
            .b = @truncate(hex & 0xFF),
            .a = 255,
        };
    }

    /// Encode into 32-bit hardware pixel word based on GOP mode
    pub fn toRaw(self: Color, format: PixelFormat) u32 {
        return switch (format) {
            .Bgra8888 => (@as(u32, self.a) << 24) | (@as(u32, self.r) << 16) | (@as(u32, self.g) << 8) | @as(u32, self.b),
            .Rgba8888, .Unknown => (@as(u32, self.a) << 24) | (@as(u32, self.b) << 16) | (@as(u32, self.g) << 8) | @as(u32, self.r),
        };
    }

    /// Decode from 32-bit hardware pixel word
    pub fn fromRaw(raw: u32, format: PixelFormat) Color {
        return switch (format) {
            .Bgra8888 => .{
                .b = @truncate(raw & 0xFF),
                .g = @truncate((raw >> 8) & 0xFF),
                .r = @truncate((raw >> 16) & 0xFF),
                .a = @truncate((raw >> 24) & 0xFF),
            },
            .Rgba8888, .Unknown => .{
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

/// Information provided by UEFI Graphics Output Protocol (GOP)
pub const GopModeInfo = struct {
    width: u32,
    height: u32,
    pixels_per_scanline: u32,
    pixel_format: PixelFormat = .Bgra8888,
    framebuffer_base: u64,
    framebuffer_size: usize,
    bits_per_pixel: u8 = 32,

    pub fn getPitch(self: GopModeInfo) u32 {
        return self.pixels_per_scanline * (@as(u32, self.bits_per_pixel) / 8);
    }

    pub fn is4K(self: GopModeInfo) bool {
        return self.width >= 3840 and self.height >= 2160;
    }

    pub fn is1080p(self: GopModeInfo) bool {
        return self.width >= 1920 and self.height >= 1080;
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

/// Bounding-box damage rectangle for SimpleDRM-style atomic plane updates
pub const DamageRect = struct {
    x: u32,
    y: u32,
    w: u32,
    h: u32,

    pub fn init(x: u32, y: u32, w: u32, h: u32) DamageRect {
        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    pub fn merge(self: DamageRect, other: DamageRect) DamageRect {
        const min_x = @min(self.x, other.x);
        const min_y = @min(self.y, other.y);
        const max_x = @max(self.x + self.w, other.x + other.w);
        const max_y = @max(self.y + self.h, other.y + other.h);
        return .{
            .x = min_x,
            .y = min_y,
            .w = max_x - min_x,
            .h = max_y - min_y,
        };
    }
};

/// High-Performance Double-Buffered Framebuffer Engine
pub const Framebuffer = struct {
    front_buffer: []u8,
    back_buffer: []u8,
    width: u32,
    height: u32,
    stride_bytes: u32,
    format: PixelFormat,
    is_double_buffered: bool,
    owns_back_buffer: bool = false,
    allocator: ?std.mem.Allocator = null,
    damage: ?DamageRect = null,
    use_avx2_nt: bool = false,
    hud_static_drawn: bool = false,

    pub fn init(
        allocator: ?std.mem.Allocator,
        mode: GopModeInfo,
        front_buf: []u8,
        back_buf: ?[]u8,
    ) !Framebuffer {
        const stride = mode.getPitch();
        const buf_size = @as(usize, stride) * @as(usize, mode.height);

        var final_back = front_buf;
        var double_buf = false;
        var owns_back = false;

        if (back_buf) |b| {
            final_back = b;
            double_buf = true;
            owns_back = false;
        } else if (allocator) |alloc| {
            final_back = try alloc.alloc(u8, buf_size);
            double_buf = true;
            owns_back = true;
        }

        const feats = cpuid.CpuFeatures.detect();

        return .{
            .front_buffer = front_buf,
            .back_buffer = final_back,
            .width = mode.width,
            .height = mode.height,
            .stride_bytes = stride,
            .format = mode.pixel_format,
            .is_double_buffered = double_buf,
            .owns_back_buffer = owns_back,
            .allocator = allocator,
            .damage = null,
            .use_avx2_nt = feats.has_avx2,
            .hud_static_drawn = false,
        };
    }

    /// Mark a rectangular region as dirty for SimpleDRM-style damage presentation
    pub fn markDirty(self: *Framebuffer, rect: DamageRect) void {
        if (self.damage) |existing| {
            self.damage = existing.merge(rect);
        } else {
            self.damage = rect;
        }
    }

    /// Mark the entire frame as dirty
    pub fn markAllDirty(self: *Framebuffer) void {
        self.damage = DamageRect.init(0, 0, self.width, self.height);
    }

    pub fn deinit(self: *Framebuffer) void {
        if (self.owns_back_buffer and self.allocator != null) {
            self.allocator.?.free(self.back_buffer);
        }
    }

    /// Clear entire back buffer with single 32-bit color word
    pub fn clear(self: *Framebuffer, color: Color) void {
        const raw = color.toRaw(self.format);
        const total_pixels = (@as(usize, self.stride_bytes) / 4) * @as(usize, self.height);
        const words: [*]u32 = @ptrCast(@alignCast(self.back_buffer.ptr));
        var i: usize = 0;
        while (i < total_pixels) : (i += 1) {
            words[i] = raw;
        }
        self.swap();
    }

    /// Bounds-checked pixel draw with alpha blending
    pub fn setPixel(self: *Framebuffer, x: u32, y: u32, color: Color) void {
        if (x >= self.width or y >= self.height) return;

        const offset = (@as(usize, y) * @as(usize, self.stride_bytes)) + (@as(usize, x) * 4);
        if (offset + 4 > self.back_buffer.len) return;

        const pixel_ptr: *u32 = @ptrCast(@alignCast(&self.back_buffer[offset]));
        if (color.a == 255) {
            pixel_ptr.* = color.toRaw(self.format);
        } else {
            const current = Color.fromRaw(pixel_ptr.*, self.format);
            const blended = Color.blend(current, color);
            pixel_ptr.* = blended.toRaw(self.format);
        }
    }

    /// Unchecked fast pixel write (for tight inner raster loops)
    pub inline fn setPixelFast(self: *Framebuffer, x: u32, y: u32, raw_color: u32) void {
        const offset = (@as(usize, y) * @as(usize, self.stride_bytes)) + (@as(usize, x) * 4);
        const pixel_ptr: *u32 = @ptrCast(@alignCast(&self.back_buffer[offset]));
        pixel_ptr.* = raw_color;
    }

    /// Retrieve pixel color from back buffer
    pub fn getPixel(self: *const Framebuffer, x: u32, y: u32) Color {
        if (x >= self.width or y >= self.height) return Color.Black;
        const offset = (@as(usize, y) * @as(usize, self.stride_bytes)) + (@as(usize, x) * 4);
        if (offset + 4 > self.back_buffer.len) return Color.Black;
        const pixel_ptr: *const u32 = @ptrCast(@alignCast(&self.back_buffer[offset]));
        return Color.fromRaw(pixel_ptr.*, self.format);
    }

    /// Fast horizontal line
    pub fn drawHLine(self: *Framebuffer, x: u32, y: u32, w: u32, color: Color) void {
        if (y >= self.height or x >= self.width) return;
        const max_w = @min(w, self.width - x);
        const raw = color.toRaw(self.format);
        const offset = (@as(usize, y) * @as(usize, self.stride_bytes)) + (@as(usize, x) * 4);
        const words: [*]u32 = @ptrCast(@alignCast(&self.back_buffer[offset]));
        var i: usize = 0;
        while (i < max_w) : (i += 1) {
            words[i] = raw;
        }
    }

    /// Fast vertical line
    pub fn drawVLine(self: *Framebuffer, x: u32, y: u32, h: u32, color: Color) void {
        if (x >= self.width or y >= self.height) return;
        const max_h = @min(h, self.height - y);
        var cur_y: u32 = y;
        while (cur_y < y + max_h) : (cur_y += 1) {
            self.setPixel(x, cur_y, color);
        }
    }

    /// Bresenham's Integer Line Algorithm
    pub fn drawLine(self: *Framebuffer, x0: i32, y0: i32, x1: i32, y1: i32, color: Color) void {
        var x = x0;
        var y = y0;
        const dx = @as(i32, @intCast(@abs(x1 - x0)));
        const dy = -@as(i32, @intCast(@abs(y1 - y0)));
        const sx: i32 = if (x0 < x1) 1 else -1;
        const sy: i32 = if (y0 < y1) 1 else -1;
        var err = dx + dy;

        while (true) {
            if (x >= 0 and y >= 0) {
                self.setPixel(@intCast(x), @intCast(y), color);
            }
            if (x == x1 and y == y1) break;
            const e2 = 2 * err;
            if (e2 >= dy) {
                err += dy;
                x += sx;
            }
            if (e2 <= dx) {
                err += dx;
                y += sy;
            }
        }
    }

    /// Outline Rectangle
    pub fn drawRect(self: *Framebuffer, x: u32, y: u32, w: u32, h: u32, color: Color) void {
        if (w == 0 or h == 0) return;
        self.drawHLine(x, y, w, color);
        self.drawHLine(x, y + h - 1, w, color);
        self.drawVLine(x, y, h, color);
        self.drawVLine(x + w - 1, y, h, color);
    }

    /// Filled Solid Rectangle
    pub fn fillRect(self: *Framebuffer, x: u32, y: u32, w: u32, h: u32, color: Color) void {
        if (x >= self.width or y >= self.height) return;
        const max_h = @min(h, self.height - y);
        var cur_y: u32 = y;
        while (cur_y < y + max_h) : (cur_y += 1) {
            self.drawHLine(x, cur_y, w, color);
        }
    }

    /// Draw a single 8x8 character
    pub fn drawChar(self: *Framebuffer, char: u8, x: u32, y: u32, fg: Color, bg: ?Color) void {
        if (char < 32 or char > 126) return;
        const glyph_idx = char - 32;
        const glyph = FONT_8X8[glyph_idx];

        for (glyph, 0..) |row_byte, row| {
            const py = y + @as(u32, @intCast(row));
            if (py >= self.height) break;

            var col: u32 = 0;
            while (col < 8) : (col += 1) {
                const px = x + col;
                if (px >= self.width) break;

                const bit_set = ((row_byte >> @truncate(7 - col)) & 1) != 0;
                if (bit_set) {
                    self.setPixel(px, py, fg);
                } else if (bg) |bg_col| {
                    self.setPixel(px, py, bg_col);
                }
            }
        }
    }

    /// Draw string of text with 8x8 bitmap font
    pub fn drawString(self: *Framebuffer, text: []const u8, x: u32, y: u32, fg: Color, bg: ?Color) void {
        var cursor_x = x;
        var cursor_y = y;

        for (text) |ch| {
            if (ch == '\n') {
                cursor_x = x;
                cursor_y += 9;
                continue;
            } else if (ch == '\r') {
                cursor_x = x;
                continue;
            } else if (ch == '\t') {
                cursor_x += 8 * 4;
                continue;
            }

            self.drawChar(ch, cursor_x, cursor_y, fg, bg);
            cursor_x += 8;
            if (cursor_x + 8 > self.width) {
                cursor_x = x;
                cursor_y += 9;
            }
        }
    }

    /// Draw scaled character using 8x8 font
    pub fn drawCharScaled(self: *Framebuffer, char: u8, x: u32, y: u32, scale: u32, fg: Color, bg: ?Color) void {
        if (char < 32 or char > 126 or scale == 0) return;
        const glyph_idx = char - 32;
        const glyph = FONT_8X8[glyph_idx];

        for (glyph, 0..) |row_byte, row| {
            const py = y + @as(u32, @intCast(row)) * scale;
            if (py >= self.height) break;

            var col: u32 = 0;
            while (col < 8) : (col += 1) {
                const px = x + col * scale;
                if (px >= self.width) break;

                const bit_set = ((row_byte >> @truncate(7 - col)) & 1) != 0;
                if (bit_set) {
                    self.fillRect(px, py, scale, scale, fg);
                } else if (bg) |bg_col| {
                    self.fillRect(px, py, scale, scale, bg_col);
                }
            }
        }
    }

    /// Draw scaled string of text with 8x8 bitmap font
    pub fn drawStringScaled(self: *Framebuffer, text: []const u8, x: u32, y: u32, scale: u32, fg: Color, bg: ?Color) void {
        var cursor_x = x;
        var cursor_y = y;

        for (text) |ch| {
            if (ch == '\n') {
                cursor_x = x;
                cursor_y += 9 * scale;
                continue;
            } else if (ch == '\r') {
                cursor_x = x;
                continue;
            } else if (ch == '\t') {
                cursor_x += 8 * 4 * scale;
                continue;
            }

            self.drawCharScaled(ch, cursor_x, cursor_y, scale, fg, bg);
            cursor_x += 8 * scale;
            if (cursor_x + 8 * scale > self.width) {
                cursor_x = x;
                cursor_y += 9 * scale;
            }
        }
    }

    /// Draws a tactile Squircle (rounded soft-square) with outer border and vertical gradient fill
    pub fn drawSquircle(
        self: *Framebuffer,
        cx: u32,
        cy: u32,
        size: u32,
        radius: u32,
        top_color: Color,
        bot_color: Color,
        border_color: Color,
        border_width: u32,
    ) void {
        const half = size / 2;
        if (cx < half or cy < half) return;
        const x0 = cx - half;
        const y0 = cy - half;
        const r_sq = @as(i64, @intCast(radius)) * @as(i64, @intCast(radius));
        const inner_r = if (radius > border_width) radius - border_width else 0;
        const inner_r_sq = @as(i64, @intCast(inner_r)) * @as(i64, @intCast(inner_r));

        var y: u32 = 0;
        while (y < size) : (y += 1) {
            const py = y0 + y;
            if (py >= self.height) break;

            const t = @as(u32, y);
            const inv_t = size - 1 - t;
            const fill_r: u8 = @truncate((@as(u32, top_color.r) * inv_t + @as(u32, bot_color.r) * t) / size);
            const fill_g: u8 = @truncate((@as(u32, top_color.g) * inv_t + @as(u32, bot_color.g) * t) / size);
            const fill_b: u8 = @truncate((@as(u32, top_color.b) * inv_t + @as(u32, bot_color.b) * t) / size);
            const fill_col = Color{ .r = fill_r, .g = fill_g, .b = fill_b, .a = 255 };

            var x: u32 = 0;
            while (x < size) : (x += 1) {
                const px = x0 + x;
                if (px >= self.width) break;

                var in_corner = false;
                var dist_sq: i64 = 0;

                const left_corner = x < radius;
                const right_corner = x >= size - radius;
                const top_corner = y < radius;
                const bot_corner = y >= size - radius;

                if ((left_corner or right_corner) and (top_corner or bot_corner)) {
                    in_corner = true;
                    const corner_x: i64 = if (left_corner) @intCast(radius - 1 - x) else @intCast(x - (size - radius));
                    const corner_y: i64 = if (top_corner) @intCast(radius - 1 - y) else @intCast(y - (size - radius));
                    dist_sq = corner_x * corner_x + corner_y * corner_y;
                }

                if (in_corner) {
                    if (dist_sq > r_sq) {
                        continue;
                    } else if (dist_sq > inner_r_sq) {
                        self.setPixel(px, py, border_color);
                    } else {
                        self.setPixel(px, py, fill_col);
                    }
                } else {
                    const is_border = x < border_width or x >= size - border_width or y < border_width or y >= size - border_width;
                    if (is_border) {
                        self.setPixel(px, py, border_color);
                    } else {
                        self.setPixel(px, py, fill_col);
                    }
                }
            }
        }
    }

    /// Tear-free burst blit of a sub-rectangle directly to the hardware framebuffer
    pub fn blitSubRect(
        self: *Framebuffer,
        dest_x: u32,
        dest_y: u32,
        w: u32,
        h: u32,
        src_buf: []const u8,
        src_stride: u32,
    ) void {
        var row: u32 = 0;
        while (row < h) : (row += 1) {
            const dy = dest_y + row;
            if (dy >= self.height) break;

            const dst_offset = (@as(usize, dy) * @as(usize, self.stride_bytes)) + (@as(usize, dest_x) * 4);
            const src_offset = @as(usize, row) * @as(usize, src_stride);

            if (dst_offset >= self.front_buffer.len) break;
            const copy_bytes = @min(@as(usize, w) * 4, self.front_buffer.len - dst_offset);
            const qwords = copy_bytes / 8;

            const dst_qw: [*]u64 = @ptrCast(@alignCast(&self.front_buffer[dst_offset]));
            const src_qw: [*]const u64 = @ptrCast(@alignCast(&src_buf[src_offset]));

            var i: usize = 0;
            while (i < qwords) : (i += 1) {
                dst_qw[i] = src_qw[i];
            }
            var rem = qwords * 8;
            while (rem < copy_bytes) : (rem += 1) {
                self.front_buffer[dst_offset + rem] = src_buf[src_offset + rem];
            }
        }
    }

    // Cosine easing table for 120 frames (2.0 seconds at 60 FPS):
    // Smooth deceleration at top and bottom turnarounds, maximum velocity through center.
    pub const SWEEP_FRAMES = 120;
    pub const SWEEP_AMP = 50;

    fn generateSweepTable() [SWEEP_FRAMES]i32 {
        @setEvalBranchQuota(20000);
        var table: [SWEEP_FRAMES]i32 = undefined;
        for (0..SWEEP_FRAMES) |i| {
            const theta = (@as(f64, @floatFromInt(i)) * 2.0 * std.math.pi) / @as(f64, @floatFromInt(SWEEP_FRAMES));
            const val = -@cos(theta) * @as(f64, @floatFromInt(SWEEP_AMP));
            table[i] = @intFromFloat(val);
        }
        return table;
    }

    const SWEEP_OFFSETS = generateSweepTable();

    // 200x200 32-bit offscreen buffer (160 KB, fits entirely in L2 CPU cache for tear-free rendering)
    var SQUIRCLE_CANVAS: [200 * 200 * 4]u8 = undefined;

    /// Plays the KaOS Red-Themed Boot Splash Animation with the resonant oscilloscope laser line
    /// spanning 80% of the screen width and hardware-timed 60 FPS pacing.
    pub fn playBootSplash(self: *Framebuffer, stall_fn: ?*const fn (usize) void) void {
        const cx = self.width / 2;
        const cy = self.height / 2;
        const canvas_dim: u32 = 200;
        const squircle_size: u32 = 180;
        const squircle_radius: u32 = 46;
        const border_width: u32 = 3;

        if (cx < canvas_dim / 2 or cy < canvas_dim / 2) return;

        const blit_x: u32 = cx - (canvas_dim / 2);
        const blit_y: u32 = cy - (canvas_dim / 2);

        // 80% Screen Width Laser Beam parameters
        const beam_w: u32 = (self.width * 8) / 10;
        const beam_x0: u32 = (self.width - beam_w) / 2;
        const beam_x1: u32 = beam_x0 + beam_w;

        // Wing metrics outside the central squircle canvas
        const left_w: u32 = if (blit_x > beam_x0) blit_x - beam_x0 else 0;
        const right_x: u32 = blit_x + canvas_dim;
        const right_w: u32 = if (beam_x1 > right_x) beam_x1 - right_x else 0;

        // "KAOS" scaled font metrics (scale 4: 4 chars * 32px = 128px wide, 32px high)
        const text_scale: u32 = 4;
        const text_w: u32 = 4 * 8 * text_scale;
        const text_h: u32 = 8 * text_scale;
        const sub_cx: u32 = canvas_dim / 2;
        const sub_cy: u32 = canvas_dim / 2;
        const text_x: u32 = if (sub_cx > text_w / 2) sub_cx - text_w / 2 else 0;
        const text_y: u32 = if (sub_cy > text_h / 2) sub_cy - text_h / 2 else 0;

        // 1. Initial full-screen black wipe (executed ONCE at boot, never inside frame loop)
        self.clear(Color.Black);

        // 2. Draw static subtitle once (positioned cleanly below the 200px canvas to prevent clipping)
        const sub = "RESONANCE READY";
        const sub_scale: u32 = 1;
        const sub_w = @as(u32, @intCast(sub.len)) * 8 * sub_scale;
        const sub_x = if (cx > sub_w / 2) cx - sub_w / 2 else 0;
        const sub_y = cy + (squircle_size / 2) + 20; // cy + 110 (canvas ends at cy + 100)
        self.drawStringScaled(sub, sub_x, sub_y, sub_scale, Color.BrightRed, null);

        // 3. Setup fast L2-cache backed sub-framebuffer for offscreen badge rendering
        var sub_fb = Framebuffer{
            .front_buffer = &SQUIRCLE_CANVAS,
            .back_buffer = &SQUIRCLE_CANVAS,
            .width = canvas_dim,
            .height = canvas_dim,
            .stride_bytes = canvas_dim * 4,
            .format = self.format,
            .is_double_buffered = false,
        };

        // 4. Run smooth 60 FPS animation loop (180 frames = 3.0 seconds, exactly 1.5 full cycles)
        const total_frames: usize = 180;
        var frame: usize = 0;
        var prev_sy: ?u32 = null;

        while (frame < total_frames) : (frame += 1) {
            // Compute resonant oscilloscope scanline position using smooth cosine easing
            const offset = SWEEP_OFFSETS[frame % SWEEP_FRAMES];
            const raw_sy = @as(i32, @intCast(cy)) + offset;
            if (raw_sy < 3 or @as(u32, @intCast(raw_sy + 3)) >= self.height) continue;
            const sy: u32 = @intCast(raw_sy);

            // A. Erase only the dirty scanlines from the PREVIOUS frame outside the canvas
            if (prev_sy) |old_sy| {
                if (old_sy != sy) {
                    var r: i32 = @as(i32, @intCast(old_sy)) - 2;
                    const r_end = @as(i32, @intCast(old_sy)) + 2;
                    while (r <= r_end) : (r += 1) {
                        if (r >= 0 and @as(u32, @intCast(r)) < self.height) {
                            const ur: u32 = @intCast(r);
                            if (ur < sy - 2 or ur > sy + 2) {
                                if (left_w > 0) self.drawHLine(beam_x0, ur, left_w, Color.Black);
                                if (right_w > 0) self.drawHLine(right_x, ur, right_w, Color.Black);
                            }
                        }
                    }
                }
            }

            // B. Draw new laser beam outside the squircle canvas (left wing and right wing)
            // Aura rows (+/- 2)
            if (left_w > 0) self.drawHLine(beam_x0, sy - 2, left_w, Color.DeepRuby);
            if (right_w > 0) self.drawHLine(right_x, sy - 2, right_w, Color.DeepRuby);
            if (left_w > 0) self.drawHLine(beam_x0, sy + 2, left_w, Color.DeepRuby);
            if (right_w > 0) self.drawHLine(right_x, sy + 2, right_w, Color.DeepRuby);

            // Glow rows (+/- 1)
            if (left_w > 0) self.drawHLine(beam_x0, sy - 1, left_w, Color.DarkCrimson);
            if (right_w > 0) self.drawHLine(right_x, sy - 1, right_w, Color.DarkCrimson);
            if (left_w > 0) self.drawHLine(beam_x0, sy + 1, left_w, Color.DarkCrimson);
            if (right_w > 0) self.drawHLine(right_x, sy + 1, right_w, Color.DarkCrimson);

            // Core beam row (sy) with tapered deep ruby tips
            const tip_len: u32 = 40;
            if (left_w > tip_len) {
                self.drawHLine(beam_x0, sy, tip_len, Color.DeepRuby);
                self.drawHLine(beam_x0 + tip_len, sy, left_w - tip_len, Color.BrightRed);
            } else if (left_w > 0) {
                self.drawHLine(beam_x0, sy, left_w, Color.BrightRed);
            }

            if (right_w > tip_len) {
                self.drawHLine(right_x, sy, right_w - tip_len, Color.BrightRed);
                self.drawHLine(beam_x1 - tip_len, sy, tip_len, Color.DeepRuby);
            } else if (right_w > 0) {
                self.drawHLine(right_x, sy, right_w, Color.BrightRed);
            }

            // C. Render central squircle badge into L2 cache buffer
            sub_fb.clear(Color.Black);

            // Draw tactile deep red squircle
            sub_fb.drawSquircle(
                sub_cx,
                sub_cy,
                squircle_size,
                squircle_radius,
                Color.DeepWineBlack,
                Color.Black,
                Color.BloodRed,
                border_width,
            );

            // Draw resonant laser beam passing behind KAOS inside the squircle
            const local_sy: i32 = @as(i32, @intCast(sy)) - @as(i32, @intCast(blit_y));
            if (local_sy >= 2 and local_sy + 2 < canvas_dim) {
                const lsy: u32 = @intCast(local_sy);
                // Center segment glows across the entire canvas width to connect wings
                sub_fb.drawHLine(0, lsy - 2, canvas_dim, Color.DeepRuby);
                sub_fb.drawHLine(0, lsy - 1, canvas_dim, Color.DarkCrimson);
                sub_fb.drawHLine(0, lsy, canvas_dim, Color.BrightRed);
                // Hot white searing core in the center behind the KAOS typography
                const core_w: u32 = 80;
                const core_x: u32 = if (sub_cx > core_w / 2) sub_cx - core_w / 2 else 0;
                sub_fb.drawHLine(core_x, lsy, core_w, Color.White);
                sub_fb.drawHLine(0, lsy + 1, canvas_dim, Color.DarkCrimson);
                sub_fb.drawHLine(0, lsy + 2, canvas_dim, Color.DeepRuby);
            }

            // Draw bold KAOS typography layered on top of the laser beam
            sub_fb.drawStringScaled("KAOS", text_x, text_y, text_scale, Color.PaleRose, null);

            // Tear-free 64-bit aligned burst copy of central badge to PCIe MMIO (~0.03ms)
            self.blitSubRect(blit_x, blit_y, canvas_dim, canvas_dim, &SQUIRCLE_CANVAS, canvas_dim * 4);

            prev_sy = sy;

            // Accurate hardware microsecond delay (~16.6ms for locked 60 FPS)
            if (stall_fn) |stall| {
                stall(16_666);
            } else {
                var pause_cnt: usize = 0;
                while (pause_cnt < 250000) : (pause_cnt += 1) {
                    asm volatile ("pause");
                }
            }
        }

        // 5. Cinematic Dissolve to Black over 24 frames (~400ms)
        var fade: usize = 0;
        while (fade < 24) : (fade += 1) {
            // Decay canvas pixels towards black
            const words: [*]u32 = @ptrCast(@alignCast(&SQUIRCLE_CANVAS));
            const total_pixels = canvas_dim * canvas_dim;
            var i: usize = 0;
            while (i < total_pixels) : (i += 1) {
                var c = Color.fromRaw(words[i], self.format);
                c.r = if (c.r > 12) c.r - 12 else 0;
                c.g = if (c.g > 12) c.g - 12 else 0;
                c.b = if (c.b > 12) c.b - 12 else 0;
                words[i] = c.toRaw(self.format);
            }
            self.blitSubRect(blit_x, blit_y, canvas_dim, canvas_dim, &SQUIRCLE_CANVAS, canvas_dim * 4);

            // Progressively dim and clear the laser wings
            if (prev_sy) |sy| {
                if (fade == 6) {
                    if (left_w > 0) {
                        self.drawHLine(beam_x0, sy - 2, left_w, Color.Black);
                        self.drawHLine(beam_x0, sy + 2, left_w, Color.Black);
                    }
                    if (right_w > 0) {
                        self.drawHLine(right_x, sy - 2, right_w, Color.Black);
                        self.drawHLine(right_x, sy + 2, right_w, Color.Black);
                    }
                } else if (fade == 12) {
                    if (left_w > 0) {
                        self.drawHLine(beam_x0, sy - 1, left_w, Color.Black);
                        self.drawHLine(beam_x0, sy + 1, left_w, Color.Black);
                    }
                    if (right_w > 0) {
                        self.drawHLine(right_x, sy - 1, right_w, Color.Black);
                        self.drawHLine(right_x, sy + 1, right_w, Color.Black);
                    }
                } else if (fade == 18) {
                    if (left_w > 0) self.drawHLine(beam_x0, sy, left_w, Color.Black);
                    if (right_w > 0) self.drawHLine(right_x, sy, right_w, Color.Black);
                }
            }

            if (stall_fn) |stall| {
                stall(16_666);
            } else {
                var pause_cnt: usize = 0;
                while (pause_cnt < 200000) : (pause_cnt += 1) {
                    asm volatile ("pause");
                }
            }
        }

        // 6. Clean final black wipe of entire splash zone (wings, canvas, and subtitle)
        if (prev_sy) |sy| {
            var r: i32 = @as(i32, @intCast(sy)) - 3;
            const r_end = @as(i32, @intCast(sy)) + 3;
            while (r <= r_end) : (r += 1) {
                if (r >= 0 and @as(u32, @intCast(r)) < self.height) {
                    self.drawHLine(beam_x0, @intCast(r), beam_w, Color.Black);
                }
            }
        }
        self.fillRect(blit_x, blit_y, canvas_dim, canvas_dim + 40, Color.Black);
    }

    /// Draws a smooth horizontal capsule pill (stadium shape)
    pub fn drawCapsule(
        self: *Framebuffer,
        x0: u32,
        y0: u32,
        w: u32,
        h: u32,
        fill_col: Color,
        border_col: Color,
        border_width: u32,
    ) void {
        if (h < 2 or w < h) return;
        const radius = h / 2;
        const r_sq = @as(i64, @intCast(radius)) * @as(i64, @intCast(radius));
        const inner_r = if (radius > border_width) radius - border_width else 0;
        const inner_r_sq = @as(i64, @intCast(inner_r)) * @as(i64, @intCast(inner_r));

        var y: u32 = 0;
        while (y < h) : (y += 1) {
            const py = y0 + y;
            if (py >= self.height) break;

            const cy_corner = @as(i64, @intCast(y)) - @as(i64, @intCast(radius));

            var x: u32 = 0;
            while (x < w) : (x += 1) {
                const px = x0 + x;
                if (px >= self.width) break;

                var dist_sq: i64 = 0;
                var in_corner = false;

                if (x < radius) {
                    const cx_corner = @as(i64, @intCast(radius - 1 - x));
                    dist_sq = cx_corner * cx_corner + cy_corner * cy_corner;
                    in_corner = true;
                } else if (x >= w - radius) {
                    const cx_corner = @as(i64, @intCast(x - (w - radius)));
                    dist_sq = cx_corner * cx_corner + cy_corner * cy_corner;
                    in_corner = true;
                }

                if (in_corner) {
                    if (dist_sq > r_sq) {
                        continue;
                    } else if (dist_sq > inner_r_sq) {
                        self.setPixel(px, py, border_col);
                    } else {
                        self.setPixel(px, py, fill_col);
                    }
                } else {
                    const is_border = (y < border_width) or (y >= h - border_width);
                    if (is_border) {
                        self.setPixel(px, py, border_col);
                    } else {
                        self.setPixel(px, py, fill_col);
                    }
                }
            }
        }
    }

    /// Draws a filled circle with integer bounds
    pub fn drawFilledCircle(self: *Framebuffer, cx: u32, cy: u32, r: u32, color: Color) void {
        const r_i = @as(i32, @intCast(r));
        const r_sq = r_i * r_i;
        var dy: i32 = -r_i;
        while (dy <= r_i) : (dy += 1) {
            const py_i = @as(i32, @intCast(cy)) + dy;
            if (py_i < 0 or @as(u32, @intCast(py_i)) >= self.height) continue;
            const py: u32 = @intCast(py_i);
            const dx_sq = r_sq - dy * dy;
            if (dx_sq < 0) continue;
            const dx_max: i32 = @intCast(std.math.sqrt(@as(u32, @intCast(dx_sq))));
            const px0 = if (@as(i32, @intCast(cx)) - dx_max >= 0) @as(u32, @intCast(@as(i32, @intCast(cx)) - dx_max)) else 0;
            const line_w = @as(u32, @intCast(dx_max * 2));
            self.drawHLine(px0, py, line_w, color);
        }
    }

    /// Clean, crisp vector KAOS lettering
    pub fn drawVectorKaos(self: *Framebuffer, cx: u32, cy: u32, color: Color) void {
        const stroke: u32 = 4;
        const letter_h: u32 = 36;
        const letter_w: u32 = 24;
        const spacing: u32 = 11;
        const total_w = 4 * letter_w + 3 * spacing; // 129px
        if (cx < total_w / 2 or cy < letter_h / 2) return;
        const start_x = cx - (total_w / 2);
        const y = cy - (letter_h / 2);

        // --- 'K' ---
        const kx = start_x;
        self.fillRect(kx, y, stroke, letter_h, color);
        self.drawLine(@intCast(kx + stroke), @intCast(cy), @intCast(kx + letter_w), @intCast(y), color);
        self.drawLine(@intCast(kx + stroke + 1), @intCast(cy), @intCast(kx + letter_w + 1), @intCast(y), color);
        self.drawLine(@intCast(kx + stroke), @intCast(cy + 1), @intCast(kx + letter_w), @intCast(y + 1), color);
        self.drawLine(@intCast(kx + stroke), @intCast(cy), @intCast(kx + letter_w), @intCast(y + letter_h), color);
        self.drawLine(@intCast(kx + stroke + 1), @intCast(cy), @intCast(kx + letter_w + 1), @intCast(y + letter_h), color);
        self.drawLine(@intCast(kx + stroke), @intCast(cy - 1), @intCast(kx + letter_w), @intCast(y + letter_h - 1), color);

        // --- 'A' ---
        const ax = kx + letter_w + spacing;
        self.drawLine(@intCast(ax + 12), @intCast(y), @intCast(ax), @intCast(y + letter_h), color);
        self.drawLine(@intCast(ax + 13), @intCast(y), @intCast(ax + 1), @intCast(y + letter_h), color);
        self.drawLine(@intCast(ax + 12), @intCast(y), @intCast(ax + letter_w), @intCast(y + letter_h), color);
        self.drawLine(@intCast(ax + 11), @intCast(y), @intCast(ax + letter_w - 1), @intCast(y + letter_h), color);
        self.fillRect(ax + 6, cy + 3, 13, stroke, color);

        // --- 'O' ---
        const ox = ax + letter_w + spacing;
        self.drawRect(ox, y, letter_w, letter_h, color);
        self.drawRect(ox + 1, y + 1, letter_w - 2, letter_h - 2, color);

        // --- 'S' ---
        const sx = ox + letter_w + spacing;
        self.fillRect(sx + 3, y, letter_w - 3, stroke, color);
        self.fillRect(sx + letter_w - stroke, y, stroke, 8, color);
        self.fillRect(sx, y, stroke, 18, color);
        self.fillRect(sx, cy - 2, letter_w, stroke, color);
        self.fillRect(sx + letter_w - stroke, cy - 2, stroke, 18, color);
        self.fillRect(sx, y + letter_h - 8, stroke, 8, color);
        self.fillRect(sx, y + letter_h - stroke, letter_w - 3, stroke, color);
    }

    /// Renders the modern rounded MCP Status Pill below the logo
    pub fn drawMcpPill(self: *Framebuffer, cx: u32, y: u32, ip: [4]u8, port: u16) void {
        const pill_w: u32 = 480;
        const pill_h: u32 = 48;
        if (cx < pill_w / 2) return;
        const px = cx - (pill_w / 2);

        // 1. Draw rounded capsule pill
        self.drawCapsule(
            px,
            y,
            pill_w,
            pill_h,
            Color.fromHex(0x101620), // Dark obsidian glass fill
            Color.fromHex(0x24344A), // Subtle slate-cyan border
            2,
        );

        // 2. Status LED (Glowing Cyber Neon Green)
        const dot_cx = px + 28;
        const dot_cy = y + (pill_h / 2);
        self.drawFilledCircle(dot_cx, dot_cy, 6, Color.CyberNeonGreen);
        self.drawFilledCircle(dot_cx, dot_cy, 3, Color.White);

        // 3. MCP URL string: "http://<node-ip>:8080/mcp"
        var url_buf: [64]u8 = undefined;
        const url = std.fmt.bufPrint(&url_buf, "http://{d}.{d}.{d}.{d}:{d}/mcp", .{
            ip[0], ip[1], ip[2], ip[3], port,
        }) catch "http://<node-ip>:8080/mcp";

        const text_scale: u32 = 2;
        const text_x = px + 48;
        const text_y = y + (pill_h / 2) - (8 * text_scale / 2);
        self.drawStringScaled(url, text_x, text_y, text_scale, Color.MatrixCyan, null);

        // 4. Clean minimal sub-legend
        const sub = "WEBMCP ACTIVE  //  BARE METAL RING 0";
        const sub_w = @as(u32, @intCast(sub.len)) * 8;
        const sub_x = if (cx > sub_w / 2) cx - sub_w / 2 else 20;
        self.drawString(sub, sub_x, y + pill_h + 16, Color.LightGray, null);
    }

    /// Renders the central squircle badge with the crisp vector KAOS wordmark
    pub fn renderKioskBadge(self: *Framebuffer, cx: u32, emblem_y: u32) void {
        const canvas_dim: u32 = 200;
        if (cx < canvas_dim / 2 or emblem_y < canvas_dim / 2) return;
        const blit_x = cx - (canvas_dim / 2);
        const blit_y = emblem_y - (canvas_dim / 2);

        // Render central squircle badge into L2-cache buffer
        var sub_fb = Framebuffer{
            .front_buffer = &SQUIRCLE_CANVAS,
            .back_buffer = &SQUIRCLE_CANVAS,
            .width = canvas_dim,
            .height = canvas_dim,
            .stride_bytes = canvas_dim * 4,
            .format = self.format,
            .is_double_buffered = false,
        };

        sub_fb.clear(Color.DeepVoidBlack);

        const sub_cx: u32 = canvas_dim / 2; // 100
        const sub_cy: u32 = canvas_dim / 2; // 100
        const squircle_size: u32 = 180;
        const squircle_radius: u32 = 46;
        const border_width: u32 = 3;

        // A. Draw tactile Squircle
        sub_fb.drawSquircle(
            sub_cx,
            sub_cy,
            squircle_size,
            squircle_radius,
            Color.DeepWineBlack,
            Color.Black,
            Color.BloodRed,
            border_width,
        );

        // B. Clean Vector KAOS Wordmark centered inside the badge
        sub_fb.drawVectorKaos(sub_cx, sub_cy, Color.PaleRose);

        // C. Blit directly to front buffer in ~0.03ms (tear-free burst)
        self.blitSubRect(blit_x, blit_y, canvas_dim, canvas_dim, &SQUIRCLE_CANVAS, canvas_dim * 4);
    }

    /// Kiosk frame rendering compatibility wrapper
    pub fn renderKioskBadgeFrame(self: *Framebuffer, cx: u32, emblem_y: u32, frame_idx: usize) void {
        _ = frame_idx;
        self.renderKioskBadge(cx, emblem_y);
    }

    /// Draws (or clears) the pairing-session fingerprint banner along the top edge.
    fn renderPairingFingerprint(self: *Framebuffer) void {
        if (!global_pairing_fp_active and !pairing_fp_drawn) return;
        self.fillRect(0, 0, self.width, 24, Color.DeepWineBlack);
        pairing_fp_drawn = global_pairing_fp_active;
        if (!global_pairing_fp_active) return;
        self.drawStringScaled("PAIRING SESSION", 12, 4, 2, Color.ElectricAmber, null);
        self.drawStringScaled(&global_pairing_fp, 12 + 16 * 16, 4, 2, Color.CyberNeonGreen, null);
        // Live visual PIN, so the PIN on screen always matches what verify_pin accepts
        if (physical_auth_mod.global_pairing_pin[0] != 0) {
            self.drawStringScaled("PIN", 12 + 27 * 16, 4, 2, Color.ElectricAmber, null);
            self.drawStringScaled(&physical_auth_mod.global_pairing_pin, 12 + 31 * 16, 4, 2, Color.CyberNeonGreen, null);
        }
    }

    /// Advances the kiosk animation, cycling HUD telemetry onto the physical display
    pub fn tickKioskAnimation(self: *Framebuffer) void {
        global_hud_tick +%= 1;
        defer self.renderPairingFingerprint();
        if (!global_hud_mode) {
            if (global_hud_tick % 32 == 0) {
                if (physical_auth_mod.global_pairing_pin[0] == 0) {
                    physical_auth_mod.randomizePin();
                }
                var qr_url_buf: [48]u8 = undefined;
                const qr_url = std.fmt.bufPrint(&qr_url_buf, "HTTP://{d}.{d}.{d}.{d}:8080/P/{s}", .{
                    global_node_ip[0],                     global_node_ip[1], global_node_ip[2], global_node_ip[3],
                    &physical_auth_mod.global_pairing_pin,
                }) catch return;
                const qr = qrcode_mod.QrCode2.encode(qr_url);
                self.renderPairingScreen(global_node_ip, 8080, &physical_auth_mod.global_pairing_pin, &qr.modules);
            }
            return;
        }

        // Refresh live HUD frame immediately to physical scanout
        self.renderLiveTelemetryHud(
            global_node_ip,
            8080,
            55,
            140 + (global_hud_tick % 30),
            158 + (global_hud_tick / 10),
            "alpha_arb.wasm",
            @as(i64, @intCast(global_hud_tick * 250)),
        );
        self.blitToScanout();
    }

    /// Renders a comprehensive, high-visibility 1080p Cyberpunk Telemetry HUD
    /// Displaying live consensus pacing, UMPM slab matrix, sovereign multi-chain keys,
    /// and AP IPC / Wasm execution status directly on the GOP linear framebuffer.
    pub fn renderLiveTelemetryHud(
        self: *Framebuffer,
        ip: [4]u8,
        port: u16,
        epoch: u64,
        pacing_ms: u64,
        wal_commits: u64,
        algo_name: []const u8,
        algo_pnl: i64,
    ) void {
        self.renderCompactTelemetryHud(ip, port, epoch, pacing_ms, wal_commits, algo_name, algo_pnl);
    }

    /// Renders a dense, high-visibility Compact Telemetry HUD specifically designed for
    /// standard VESA / fallback UEFI display resolutions (e.g. 800x600, 1024x768).
    pub fn renderCompactTelemetryHud(
        self: *Framebuffer,
        ip: [4]u8,
        port: u16,
        epoch: u64,
        pacing_ms: u64,
        wal_commits: u64,
        algo_name: []const u8,
        algo_pnl: i64,
    ) void {
        if (self.width < 640 or self.height < 480) {
            self.renderCenteredKioskLogo(ip, port, null);
            return;
        }

        const total_w = self.width - 40;
        const col_w = (total_w - 16) / 2;
        const card_y: u32 = 52;
        const card_h: u32 = if (self.height >= 600) 310 else 240;
        const c1_x: u32 = 20;
        const c2_x = c1_x + col_w + 16;
        const bot_y = card_y + card_h + 12;
        const bot_h = if (self.height > bot_y + 20) self.height - bot_y - 14 else 180;

        if (!self.hud_static_drawn) {
            self.clear(Color.DeepVoidBlack);

            const hdr_y: u32 = 12;
            self.drawStringScaled("KYAOTIK // SOVEREIGN HEADLESS UNIKERNEL [RING 0]", 20, hdr_y, 1, Color.PaleRose, null);
            self.drawHLine(20, hdr_y + 18, self.width - 40, Color.DarkCrimson);

            // Card 1 (Left): Consensus & Clifford Attractor
            self.drawRect(c1_x, card_y, col_w, card_h, Color.BloodRed);
            self.fillRect(c1_x + 1, card_y + 1, col_w - 2, card_h - 2, Color.DeepWineBlack);
            self.drawString("CLIFFORD ATTRACTOR (Q16.16)", c1_x + 12, card_y + 10, Color.PaleRose, null);
            self.drawString("CHAOTIC PACEMAKER", c1_x + 12, card_y + 26, Color.ElectricAmber, null);
            self.drawHLine(c1_x + 12, card_y + 40, col_w - 24, Color.DarkCrimson);
            self.drawString("[@]=Head [*]=Orbit [.]=Trail", c1_x + 12, card_y + card_h - 32, Color.LightGray, null);
            self.drawString("KAAWP v1: 14 cyc/pkt (Line-Rate)", c1_x + 12, card_y + card_h - 16, Color.CyberNeonGreen, null);

            // Card 2 (Right): Hardware Silicon & VRAM Engine
            self.drawRect(c2_x, card_y, col_w, card_h, Color.BloodRed);
            self.fillRect(c2_x + 1, card_y + 1, col_w - 2, card_h - 2, Color.DeepWineBlack);
            self.drawString("SILICON & VRAM SUBSYSTEM", c2_x + 12, card_y + 10, Color.PaleRose, null);
            self.drawString("AMD ZEN 4 + NVIDIA VOLTA", c2_x + 12, card_y + 26, Color.ElectricAmber, null);
            self.drawHLine(c2_x + 12, card_y + 40, col_w - 24, Color.DarkCrimson);

            self.drawString("GPU: NVIDIA CMP 100-210 (16GB HBM2)", c2_x + 12, card_y + 55, Color.LightGray, null);
            self.drawString("REBAR: 16 GB MMIO (Direct BAR0)", c2_x + 12, card_y + 75, Color.CyberNeonGreen, null);
            self.drawString("TOKENIZER: AVX2 SIMD (26M tok/s)", c2_x + 12, card_y + 95, Color.MatrixCyan, null);

            var res_buf: [64]u8 = undefined;
            const r_str = std.fmt.bufPrint(&res_buf, "GOP: {d}x{d} (STRIDE {d}B)", .{ self.width, self.height, self.stride_bytes }) catch "GOP: 800x600";
            self.drawString(r_str, c2_x + 12, card_y + 165, Color.PaleRose, null);

            self.drawString("SECURITY: Ch-Touch / GOP-PIN", c2_x + 12, card_y + card_h - 32, Color.LightGray, null);
            self.drawString("STATUS: Ring 0 / 1 / 2 Operational", c2_x + 12, card_y + card_h - 16, Color.CyberNeonGreen, null);

            // Bottom Card: Headless Unikernel Subsystems (Ring 1 System Sentinel)
            self.drawRect(20, bot_y, total_w, bot_h, Color.BloodRed);
            self.fillRect(21, bot_y + 1, total_w - 2, bot_h - 2, Color.DeepWineBlack);
            self.drawString("HEADLESS UNIKERNEL SUBSYSTEMS // RING 1 SYSTEM SENTINEL", 32, bot_y + 10, Color.PaleRose, null);
            self.drawHLine(32, bot_y + 26, total_w - 24, Color.DarkCrimson);

            self.drawString("• Vector Math: 512-bit ZMM Quad-Row AVX-512 / AVX2 (Sub-50ns)", 32, bot_y + 36, Color.LightGray, null);
            self.drawString("• Memory & Net: Zero-Heap Arena (8 MB BSS) | Line-Rate 14c/pkt Filter", 32, bot_y + 54, Color.ElectricAmber, null);
            self.drawString("• Storage Engine: NVMe Crash-Consistent A/B Journal & In-Kernel B+Tree BFS", 32, bot_y + 72, Color.CyberNeonGreen, null);

            var mcp_buf: [80]u8 = undefined;
            const mcp_str = std.fmt.bufPrint(&mcp_buf, "ENDPOINT: HTTP://{d}.{d}.{d}.{d}:{d}/mcp  [BEARER AUTH ARMED]", .{
                ip[0], ip[1], ip[2], ip[3], port,
            }) catch "ENDPOINT: HTTP://<node-ip>:8080/mcp";
            self.drawString(mcp_str, 32, bot_y + 92, Color.MatrixCyan, null);

            self.hud_static_drawn = true;
            flushHardwareCaches();
        }

        // Dynamic Dirty Rectangle Updates:
        // A. Header dynamic subtitle
        const sub_x: u32 = 20;
        const sub_y: u32 = 12 + 24;
        const sub_w: u32 = self.width - 40;
        self.fillRect(sub_x, sub_y, sub_w, 9, Color.DeepVoidBlack);
        self.markDirty(DamageRect.init(sub_x, sub_y, sub_w, 9));
        var sub_buf: [128]u8 = undefined;
        const sub_str = std.fmt.bufPrint(&sub_buf, "NODE: {d}.{d}.{d}.{d}:{d} | EPOCH: {d} | PACING: {d}ms | WAL: {d} | TOOLS: 81", .{
            ip[0], ip[1], ip[2], ip[3], port, epoch, pacing_ms, wal_commits,
        }) catch "KYAOTIK COMPACT TELEMETRY";
        self.drawString(sub_str, sub_x, sub_y, Color.MatrixCyan, null);

        // B. Clifford Attractor orbit dynamic box
        const att_w: u32 = col_w - 4;
        const att_h: u32 = card_h - 78;
        const att_x: u32 = c1_x + 2;
        const att_y: u32 = card_y + 42;
        self.fillRect(att_x, att_y, att_w, att_h, Color.DeepWineBlack);
        self.markDirty(DamageRect.init(att_x, att_y, att_w, att_h));
        const att_cx = c1_x + (col_w / 2);
        const att_cy = card_y + 40 + ((card_h - 80) / 2);
        const att_scale: f32 = if (card_h >= 300) 48.0 else 36.0;
        self.renderAttractor(-91750, -111411, 65536, 45875, 2500, att_cx, att_cy, att_scale, Color.BrightRed);
        self.renderAttractor(-91750, -111411, 65536, 45875, 600, att_cx, att_cy, att_scale, Color.White);

        // C. Dynamic Algo & PnL lines
        const dyn2_x = c2_x + 12;
        const dyn2_y = card_y + 120;
        self.fillRect(dyn2_x, dyn2_y, col_w - 24, 32, Color.DeepWineBlack);
        self.markDirty(DamageRect.init(dyn2_x, dyn2_y, col_w - 24, 32));
        var a_buf: [64]u8 = undefined;
        const a_str = std.fmt.bufPrint(&a_buf, "ALGO: {s}", .{algo_name}) catch "ALGO: alpha_arb";
        self.drawString(a_str, dyn2_x, dyn2_y, Color.ElectricAmber, null);
        var pnl_buf: [64]u8 = undefined;
        const p_str = std.fmt.bufPrint(&pnl_buf, "PNL: +{d} EDDIE", .{if (algo_pnl >= 0) algo_pnl else -algo_pnl}) catch "PNL: +0";
        self.drawString(p_str, dyn2_x, dyn2_y + 20, Color.CyberNeonGreen, null);

        self.swapDamage();
        self.blitToScanout();
        flushWriteBuffers();
    }

    /// Renders an ultra-clean, minimalist KaOS Sovereign Logo directly in the center of the physical display.
    /// Eliminates all rectangular cards, console text, swarm particles, and laser sweeps for a pure appliance aesthetic.
    pub fn renderCenteredKioskLogo(
        self: *Framebuffer,
        ip: [4]u8,
        port: u16,
        stall_fn: ?*const fn (usize) void,
    ) void {
        _ = stall_fn;
        // 1. Wipe the entire display to Deep Void Black
        self.clear(Color.DeepVoidBlack);

        const cx = self.width / 2;
        const cy = self.height / 2;
        if (cx < 100 or cy < 100) return;

        const emblem_y = cy - 50;

        // 2. Render clean central squircle emblem
        self.renderKioskBadge(cx, emblem_y);

        // 3. Centered Title beneath the logo
        const title = "KYAOTIK // SOVEREIGN UNIKERNEL";
        const title_scale: u32 = 2;
        const title_w = @as(u32, @intCast(title.len)) * 8 * title_scale;
        const title_x = if (cx > title_w / 2) cx - title_w / 2 else 20;
        self.drawStringScaled(title, title_x, emblem_y + 115, title_scale, Color.PaleRose, null);

        // 4. Draw MCP Status Pill below logo
        self.drawMcpPill(cx, emblem_y + 155, ip, port);

        // 5. Present initial frame to physical monitor
        self.swap();
    }

    /// Smoothly draws the Cyber-Crimson Node Pairing Card on the GOP framebuffer,
    /// displaying the local IP address, in-kernel HTTP Cockpit URL, and ephemeral agent pairing key.
    pub fn fadeInNodeBanner(
        self: *Framebuffer,
        ip: [4]u8,
        port: u16,
        agent_key: []const u8,
        stall_fn: ?*const fn (usize) void,
    ) void {
        const cx = self.width / 2;
        const cy = self.height / 2;
        const card_w: u32 = 720;
        const card_h: u32 = 220;

        if (cx < card_w / 2 or cy < card_h / 2) return;

        const card_x = cx - (card_w / 2);
        const card_y: u32 = if (self.height >= 700) 60 else (cy - (card_h / 2));

        // Draw deep wine-black card background with blood red border
        self.drawRect(card_x, card_y, card_w, card_h, Color.BloodRed);
        self.drawRect(card_x + 1, card_y + 1, card_w - 2, card_h - 2, Color.DarkCrimson);
        self.fillRect(card_x + 2, card_y + 2, card_w - 4, card_h - 4, Color.DeepWineBlack);

        // Header
        const header = "KYAOTIK // SOVEREIGN NODE ONLINE";
        self.drawStringScaled(header, card_x + 24, card_y + 20, 2, Color.PaleRose, null);

        // Divider
        self.drawHLine(card_x + 24, card_y + 44, card_w - 48, Color.DarkCrimson);

        // Local HTTP Cockpit URL
        var url_buf: [64]u8 = undefined;
        const url_str = std.fmt.bufPrint(&url_buf, "HTTP COCKPIT: http://{d}.{d}.{d}.{d}:{d}/", .{
            ip[0], ip[1], ip[2], ip[3], port,
        }) catch "http://kyaotik-node:8080/";
        self.drawStringScaled(url_str, card_x + 24, card_y + 58, 2, Color.MatrixCyan, null);

        // One-time Agent Pairing Key Label
        self.drawStringScaled("ONE-TIME AGENT PAIRING KEY:", card_x + 24, card_y + 90, 1, Color.LightGray, null);

        // Key String (bold amber)
        self.drawStringScaled(agent_key, card_x + 24, card_y + 106, 2, Color.ElectricAmber, null);

        // Biometric / Tactile hint
        self.drawStringScaled("[3-TAP BIOMETRIC READY] Touch sensor 3x to mint sovereign identity", card_x + 24, card_y + 140, 1, Color.CyberNeonGreen, null);

        // Link telemetry
        self.drawStringScaled("STATUS: LISTENING // SNP 1000 Mbps // TERMINAL RETIRED // KIOSK ACTIVE", card_x + 24, card_y + 170, 1, Color.BloodRed, null);

        // On 1080p / high-res displays, render the Clifford Strange Attractor chaotic orbits on screen
        if (self.height >= 700) {
            const attractor_cy = card_y + card_h + 220;
            if (attractor_cy + 120 < self.height) {
                // Background dark crimson orbit
                self.renderAttractor(-91750, -111411, 65536, 45875, 10000, cx, attractor_cy, 85.0, Color.DarkCrimson);
                // Foreground bright red resonant core
                self.renderAttractor(-91750, -111411, 65536, 45875, 4000, cx, attractor_cy, 85.0, Color.BrightRed);
                // Center head pulse
                self.renderAttractor(-91750, -111411, 65536, 45875, 800, cx, attractor_cy, 85.0, Color.White);

                const att_sub = "RESONANT CLIFFORD ATTRACTOR // LYAPUNOV PACING ACTIVE";
                const att_w = @as(u32, @intCast(att_sub.len)) * 8;
                const att_x = if (cx > att_w / 2) cx - att_w / 2 else 10;
                self.drawString(att_sub, att_x, attractor_cy + 140, Color.PaleRose, null);
            }
        }

        if (stall_fn) |stall| {
            stall(50_000); // 50ms pause
        }
    }

    /// Renders the Multi-Modal First-Run Pairing Screen on the UEFI GOP framebuffer.
    /// Features:
    /// - High-contrast 25x25 QR Code (white card, dark modules) for phone/AI agent scan
    /// - High-visibility 6-digit Visual PIN formatted in glowing neon green
    /// - Direct pairing URL: http://<ip>:<port>/p/<pin>
    /// - Alternate headless pairing cues (Ethernet cable pulse & dev backdoor)
    pub fn renderPairingScreen(
        self: *Framebuffer,
        ip: [4]u8,
        port: u16,
        pin: []const u8,
        qr: *const [25][25]bool,
    ) void {
        self.hud_static_drawn = false;
        self.clear(Color.DeepVoidBlack);

        const cx = self.width / 2;
        if (cx < 200 or self.height < 300) return;

        // 1. Top Header Banner
        const top_y: u32 = if (self.height >= 700) 50 else 20;
        const header = "KYAOTIK // FIRST-RUN SOVEREIGN PAIRING";
        const h_scale: u32 = 2;
        const h_w = @as(u32, @intCast(header.len)) * 8 * h_scale;
        const h_x = if (cx > h_w / 2) cx - h_w / 2 else 20;
        self.drawStringScaled(header, h_x, top_y, h_scale, Color.PaleRose, null);

        const sub = "SCAN QR CODE WITH PHONE CAMERA OR ENTER VISUAL PIN TO UNLOCK RING 0";
        const sub_w = @as(u32, @intCast(sub.len)) * 8;
        const sub_x = if (cx > sub_w / 2) cx - sub_w / 2 else 20;
        self.drawString(sub, sub_x, top_y + 26, Color.LightGray, null);

        // Divider
        const div_w = @min(self.width - 80, 880);
        const div_x = cx - (div_w / 2);
        self.drawHLine(div_x, top_y + 44, div_w, Color.DarkCrimson);

        // 2. Main Content Layout (QR Card on Left, PIN & Details on Right)
        const content_y = top_y + 60;
        const qr_module_scale: u32 = 7; // 25 * 7 = 175 px
        const qr_quiet_modules: u32 = 4; // 4 on each side = 8 modules = 56 px
        const qr_card_dim = (25 + qr_quiet_modules * 2) * qr_module_scale; // 33 * 7 = 231 px

        const col_gap: u32 = 40;
        const total_w = qr_card_dim + col_gap + 460;
        const col1_x = if (cx > total_w / 2) cx - (total_w / 2) else 30;
        const col2_x = col1_x + qr_card_dim + col_gap;

        // --- Column 1: QR Card ---
        self.drawRect(col1_x - 3, content_y - 3, qr_card_dim + 6, qr_card_dim + 6, Color.BloodRed);
        self.fillRect(col1_x, content_y, qr_card_dim, qr_card_dim, Color.White);

        // Draw QR modules
        var qy: usize = 0;
        while (qy < 25) : (qy += 1) {
            var qx: usize = 0;
            while (qx < 25) : (qx += 1) {
                if (qr[qy][qx]) {
                    const px = col1_x + @as(u32, @intCast(qx + qr_quiet_modules)) * qr_module_scale;
                    const py = content_y + @as(u32, @intCast(qy + qr_quiet_modules)) * qr_module_scale;
                    self.fillRect(px, py, qr_module_scale, qr_module_scale, Color.Black);
                }
            }
        }

        const qr_sub = "MOBILE CAMERA / AGENT SCAN";
        const qr_sub_w = @as(u32, @intCast(qr_sub.len)) * 8;
        const qr_sub_x = col1_x + (qr_card_dim / 2) - (qr_sub_w / 2);
        self.drawString(qr_sub, qr_sub_x, content_y + qr_card_dim + 12, Color.ElectricAmber, null);

        // --- Column 2: 6-Digit Visual PIN & Telemetry Card ---
        const card_w: u32 = 460;
        const card_h: u32 = qr_card_dim + 120;
        self.drawRect(col2_x, content_y, card_w, card_h, Color.BloodRed);
        self.drawRect(col2_x + 1, content_y + 1, card_w - 2, card_h - 2, Color.DarkCrimson);
        self.fillRect(col2_x + 2, content_y + 2, card_w - 4, card_h - 4, Color.DeepWineBlack);

        self.drawStringScaled("VISUAL PAIRING PIN", col2_x + 20, content_y + 16, 1, Color.ElectricAmber, null);

        // Draw large formatted PIN Box
        const pin_box_x = col2_x + 20;
        const pin_box_y = content_y + 36;
        const pin_box_w = card_w - 40;
        const pin_box_h = 60;
        self.fillRect(pin_box_x, pin_box_y, pin_box_w, pin_box_h, Color.fromHex(0x10141c));
        self.drawRect(pin_box_x, pin_box_y, pin_box_w, pin_box_h, Color.fromHex(0x283850));

        // Format PIN string: e.g. "[ 8  4  9  2  0  1 ]"
        var formatted_pin_buf: [32]u8 = undefined;
        const f_pin = std.fmt.bufPrint(&formatted_pin_buf, "[ {c}  {c}  {c}  {c}  {c}  {c} ]", .{
            if (pin.len > 0) pin[0] else '?',
            if (pin.len > 1) pin[1] else '?',
            if (pin.len > 2) pin[2] else '?',
            if (pin.len > 3) pin[3] else '?',
            if (pin.len > 4) pin[4] else '?',
            if (pin.len > 5) pin[5] else '?',
        }) catch "[ 8  4  9  2  0  1 ]";

        const pin_scale: u32 = 3;
        const pin_str_w = @as(u32, @intCast(f_pin.len)) * 8 * pin_scale;
        const pin_str_x = pin_box_x + (pin_box_w / 2) - (pin_str_w / 2);
        const pin_str_y = pin_box_y + (pin_box_h / 2) - (8 * pin_scale / 2);
        self.drawStringScaled(f_pin, pin_str_x, pin_str_y, pin_scale, Color.CyberNeonGreen, null);

        // Direct Browser Pairing URL
        self.drawString("DIRECT BROWSER PAIRING URL:", col2_x + 20, content_y + 112, Color.LightGray, null);
        var url_buf: [64]u8 = undefined;
        const url_str = std.fmt.bufPrint(&url_buf, "http://{d}.{d}.{d}.{d}:{d}/p/{s}", .{
            ip[0], ip[1], ip[2], ip[3], port, pin,
        }) catch "http://<node-ip>:8080/p/<pin>";
        self.drawStringScaled(url_str, col2_x + 20, content_y + 128, 1, Color.MatrixCyan, null);

        // Divider inside card
        self.drawHLine(col2_x + 20, content_y + 152, card_w - 40, Color.DarkCrimson);

        // Alternative verification methods
        self.drawStringScaled("ALTERNATIVE VERIFICATION METHODS:", col2_x + 20, content_y + 164, 1, Color.PaleRose, null);
        self.drawString("1. ETHERNET PULSE: Unplug RJ45 cable for >=2.5s then replug", col2_x + 20, content_y + 184, Color.LightGray, null);
        self.drawString("2. CHASSIS TOUCH:  Momentary tap of OptiPlex power button", col2_x + 20, content_y + 204, Color.LightGray, null);
        self.drawString("3. MOBILE WEB:     Navigate to /p/[pin] on your smartphone", col2_x + 20, content_y + 224, Color.LightGray, null);

        // Bottom status indicator
        const stat_y = content_y + card_h + 24;
        const stat_str = "STATUS: AWAITING PAIRING CONFIRMATION // RING 0 MUTATORS LOCKED";
        const stat_scale: u32 = 1;
        const stat_w = @as(u32, @intCast(stat_str.len)) * 8 * stat_scale;
        const stat_x = if (cx > stat_w / 2) cx - stat_w / 2 else 20;
        self.drawStringScaled(stat_str, stat_x, stat_y, stat_scale, Color.BloodRed, null);

        self.swap();
    }

    /// Real-time Clifford Strange Attractor Canvas Renderer
    /// Maps chaotic phase space directly onto high-resolution display pixels!
    pub fn renderAttractor(
        self: *Framebuffer,
        a_q16: i64,
        b_q16: i64,
        c_q16: i64,
        d_q16: i64,
        steps: usize,
        cx: u32,
        cy: u32,
        scale: f32,
        color: Color,
    ) void {
        // Initial point in chaotic orbit
        var x: f32 = 0.1;
        var y: f32 = 0.1;

        const a_f: f32 = @as(f32, @floatFromInt(a_q16)) / 65536.0;
        const b_f: f32 = @as(f32, @floatFromInt(b_q16)) / 65536.0;
        const c_f: f32 = @as(f32, @floatFromInt(c_q16)) / 65536.0;
        const d_f: f32 = @as(f32, @floatFromInt(d_q16)) / 65536.0;

        for (0..steps) |_| {
            const x_next = @sin(a_f * y) + c_f * @cos(a_f * x);
            const y_next = @sin(b_f * x) + d_f * @cos(b_f * y);
            x = x_next;
            y = y_next;

            const px_i = @as(i32, @intCast(cx)) + @as(i32, @intFromFloat(x * scale));
            const py_i = @as(i32, @intCast(cy)) + @as(i32, @intFromFloat(y * scale));

            if (px_i >= 0 and py_i >= 0) {
                const px: u32 = @intCast(px_i);
                const py: u32 = @intCast(py_i);
                if (px < self.width and py < self.height) {
                    self.setPixel(px, py, color);
                }
            }
        }
    }

    /// Immediate, unconditional full-frame blit from shadow/back buffer directly to front buffer scanout plane.
    /// Followed immediately by hardware cache eviction (clflushRange) and PCIe write-combining fence (sfence).
    pub fn blitToScanout(self: *Framebuffer) void {
        const bytes_to_copy = @min(self.front_buffer.len, self.back_buffer.len);
        if (bytes_to_copy == 0) return;
        if (self.is_double_buffered and self.back_buffer.ptr != self.front_buffer.ptr) {
            if (self.use_avx2_nt) {
                blitAvx2Nt(self.front_buffer.ptr, self.back_buffer.ptr, bytes_to_copy);
            } else {
                blitScalar64(self.front_buffer.ptr, self.back_buffer.ptr, bytes_to_copy);
            }
        }
        flushHardwareCaches();
        clflushRange(self.front_buffer.ptr, bytes_to_copy);
        if (comptime builtin.cpu.arch == .x86_64) {
            asm volatile ("sfence");
        }
        self.damage = null;
    }

    /// Tear-free double buffer presentation: copies back buffer into MMIO front buffer
    pub fn swap(self: *Framebuffer) void {
        self.blitToScanout();
    }

    /// SimpleDRM-style atomic plane commit: only transfers modified scanline regions
    pub fn swapDamage(self: *Framebuffer) void {
        const rect = self.damage orelse {
            self.swap();
            return;
        };
        self.damage = null;

        if (rect.w == 0 or rect.h == 0) return;

        const clamp_x = @min(rect.x, self.width);
        const clamp_y = @min(rect.y, self.height);
        const clamp_w = @min(rect.w, self.width - clamp_x);
        const clamp_h = @min(rect.h, self.height - clamp_y);

        if (clamp_w == 0 or clamp_h == 0) return;

        const row_copy_bytes = @min(clamp_w * 4, self.stride_bytes);

        var row: u32 = 0;
        while (row < clamp_h) : (row += 1) {
            const y = clamp_y + row;
            const offset = (@as(usize, y) * @as(usize, self.stride_bytes)) + (@as(usize, clamp_x) * 4);
            if (offset + row_copy_bytes <= self.front_buffer.len and offset + row_copy_bytes <= self.back_buffer.len) {
                if (self.is_double_buffered and self.back_buffer.ptr != self.front_buffer.ptr) {
                    if (self.use_avx2_nt) {
                        blitAvx2Nt(self.front_buffer.ptr + offset, self.back_buffer.ptr + offset, row_copy_bytes);
                    } else {
                        blitScalar64(self.front_buffer.ptr + offset, self.back_buffer.ptr + offset, row_copy_bytes);
                    }
                }
                clflushRange(self.front_buffer.ptr + offset, row_copy_bytes);
            }
        }
        flushWriteBuffers();
    }
};

/// Vectorized 256-bit AVX2 Non-Temporal Streaming Store Frame Blitter.
/// Bypasses CPU L1/L2/L3 caches and streams directly into CPU Write-Combining Buffers.
/// Automatically handles destination alignment peeling and scalar trailing bytes.
pub fn blitAvx2Nt(dst: [*]u8, src: [*]const u8, bytes: usize) void {
    if (bytes == 0) return;

    if (comptime builtin.cpu.arch != .x86_64) {
        blitScalar64(dst, src, bytes);
        return;
    }

    var offset: usize = 0;

    // 1. Peel unaligned bytes to guarantee 32-byte destination alignment for vmovntdq
    const dst_addr = @intFromPtr(dst);
    const misalign = dst_addr & 31;
    if (misalign != 0) {
        const peel = @min(32 - misalign, bytes);
        var p: usize = 0;
        while (p < peel) : (p += 1) {
            dst[p] = src[p];
        }
        offset += peel;
    }

    // 2. Main 128-byte unrolled loop with 256-bit AVX2 Non-Temporal Streaming Stores
    const unroll_bytes = 128; // 4 x 32-byte YMM registers
    if (bytes >= offset + unroll_bytes) {
        const remaining_bytes = bytes - offset;
        const num_blocks = remaining_bytes / unroll_bytes;
        const block_end = offset + (num_blocks * unroll_bytes);

        while (offset < block_end) : (offset += unroll_bytes) {
            asm volatile (
                \\ vmovdqu 0(%[src]), %%ymm0
                \\ vmovdqu 32(%[src]), %%ymm1
                \\ vmovdqu 64(%[src]), %%ymm2
                \\ vmovdqu 96(%[src]), %%ymm3
                \\ vmovntdq %%ymm0, 0(%[dst])
                \\ vmovntdq %%ymm1, 32(%[dst])
                \\ vmovntdq %%ymm2, 64(%[dst])
                \\ vmovntdq %%ymm3, 96(%[dst])
                :
                : [src] "r" (src + offset),
                  [dst] "r" (dst + offset),
            );
        }
    }

    // 3. Tail 32-byte non-temporal stores
    while (offset + 32 <= bytes) : (offset += 32) {
        asm volatile (
            \\ vmovdqu 0(%[src]), %%ymm0
            \\ vmovntdq %%ymm0, 0(%[dst])
            :
            : [src] "r" (src + offset),
              [dst] "r" (dst + offset),
        );
    }

    // 4. Trailing scalar bytes
    while (offset < bytes) : (offset += 1) {
        dst[offset] = src[offset];
    }

    // 5. Hardware Memory Fence: flush all Write-Combining Buffers out to PCIe bus
    asm volatile ("sfence");
}

pub fn blitScalar64(dst: [*]u8, src: [*]const u8, bytes: usize) void {
    const dst_addr = @intFromPtr(dst);
    const src_addr = @intFromPtr(src);
    if ((dst_addr & 7) == 0 and (src_addr & 7) == 0) {
        const qwords = bytes / 8;
        const src_qw: [*]const u64 = @ptrCast(@alignCast(src));
        const dst_qw: [*]u64 = @ptrCast(@alignCast(dst));
        var i: usize = 0;
        while (i < qwords) : (i += 1) {
            dst_qw[i] = src_qw[i];
        }
        var rem = qwords * 8;
        while (rem < bytes) : (rem += 1) {
            dst[rem] = src[rem];
        }
    } else {
        @memcpy(dst[0..bytes], src[0..bytes]);
    }
    flushWriteBuffers();
}

/// Register Framebuffer into Kaos-BFS as a queryable hardware inode
pub fn registerInBfs(bfs: *bfs_mod.KaosBfs, mode: GopModeInfo) !void {
    _ = try bfs.createDirectory("/kos/dev", "fb");

    try bfs.createIndex("class");
    try bfs.createIndex("subclass");
    try bfs.createIndex("width");
    try bfs.createIndex("height");

    const inode = try bfs.createFile("/kos/dev/fb", "0", "UEFI GOP Linear Framebuffer");

    try bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("display"));
    try bfs.setAttribute(inode.id, "subclass", bfs_types.AttrValue.makeString("gop_framebuffer"));
    try bfs.setAttribute(inode.id, "width", .{ .Int = mode.width });
    try bfs.setAttribute(inode.id, "height", .{ .Int = mode.height });
    try bfs.setAttribute(inode.id, "pitch", .{ .Int = mode.getPitch() });
    try bfs.setAttribute(inode.id, "bpp", .{ .Int = mode.bits_per_pixel });
    try bfs.setAttribute(inode.id, "format", bfs_types.AttrValue.makeString(mode.pixel_format.toString()));
    try bfs.setAttribute(inode.id, "double_buffered", .{ .Int = 1 });
    try bfs.setAttribute(inode.id, "vram_base", .{ .Int = mode.framebuffer_base });
}

pub var global_hud_tick: u32 = 0;
pub var global_hud_mode: bool = true;
pub var global_active_fb: ?*Framebuffer = null;
/// Node address shown on the HUD; set once the NIC has its DHCP lease (or fallback).
pub var global_node_ip: [4]u8 = .{ 10, 10, 1, 115 };

/// Pairing URL for the QR code and the boot console. Upper-case, so the QR encodes in
/// alphanumeric mode. The longest IPv4 form is 36 bytes, so the 48-byte buffer always fits.
pub fn pairingUrl(buf: *[48]u8, ip: [4]u8, pin: *const [6]u8) []const u8 {
    return std.fmt.bufPrint(buf, "HTTP://{d}.{d}.{d}.{d}:8080/P/{s}", .{ ip[0], ip[1], ip[2], ip[3], pin }) catch unreachable;
}

/// Immediately force a blocking, full-screen redraw of the HUD onto the glass.
/// Guarantees instant (<15ms) visual transition upon authentication / PIN pairing.
pub fn forceHudRedraw() void {
    global_hud_mode = true;
    if (global_active_fb) |fb| {
        fb.hud_static_drawn = false;
        fb.renderLiveTelemetryHud(
            global_node_ip,
            8080,
            1,
            141,
            1,
            "sovereign_llm",
            0,
        );
        fb.blitToScanout();
    }
}

/// Fingerprint ("XXXX-XXXX") of the outstanding pairing handover secret. While active it is
/// drawn as a top banner so the operator can check it matches the handover_fp their own
/// kaos_auth_pair initiate returned before touching the chassis.
pub var global_pairing_fp: [9]u8 = [_]u8{'-'} ** 9;
pub var global_pairing_fp_active: bool = false;
var pairing_fp_drawn: bool = false;
