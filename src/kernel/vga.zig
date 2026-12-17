const std = @import("std");
const builtin = @import("builtin");

pub const Color = enum(u8) {
    Black = 0,
    Blue = 1,
    Green = 2,
    Cyan = 3,
    Red = 4,
    Magenta = 5,
    Brown = 6,
    LightGray = 7,
    DarkGray = 8,
    LightBlue = 9,
    LightGreen = 10,
    LightCyan = 11,
    LightRed = 12,
    LightMagenta = 13,
    Yellow = 14,
    White = 15,
};

pub const WIDTH = 80;
pub const HEIGHT = 25;
pub const VGA_MEM_ADDR = 0xB8000;

pub fn makeColor(fg: Color, bg: Color) u8 {
    return @intFromEnum(fg) | (@intFromEnum(bg) << 4);
}

pub fn makeEntry(c: u8, color: u8) u16 {
    return @as(u16, c) | (@as(u16, color) << 8);
}

pub const VgaWriter = struct {
    row: usize = 0,
    column: usize = 0,
    color: u8 = makeColor(.LightGreen, .Black),
    // In host mode, we mirror to a local buffer so we don't segfault touching 0xB8000
    shadow_buffer: [HEIGHT][WIDTH]u16 = [_][WIDTH]u16{[_]u16{0} ** WIDTH} ** HEIGHT,

    pub fn init() VgaWriter {
        var w = VgaWriter{};
        w.clear();
        return w;
    }

    pub fn clear(self: *VgaWriter) void {
        const blank = makeEntry(' ', self.color);
        for (0..HEIGHT) |r| {
            for (0..WIDTH) |c| {
                self.setEntryAt(r, c, blank);
            }
        }
        self.row = 0;
        self.column = 0;
    }

    pub fn setEntryAt(self: *VgaWriter, r: usize, c: usize, val: u16) void {
        self.shadow_buffer[r][c] = val;
        if (builtin.os.tag == .freestanding) {
            const vga_ptr: [*]volatile u16 = @ptrFromInt(VGA_MEM_ADDR);
            vga_ptr[r * WIDTH + c] = val;
        }
    }

    pub fn setColor(self: *VgaWriter, color: u8) void {
        self.color = color;
    }

    pub fn putChar(self: *VgaWriter, c: u8) void {
        if (c == '\n') {
            self.column = 0;
            self.row += 1;
            if (self.row >= HEIGHT) {
                self.scroll();
            }
            return;
        }
        if (c == '\r') {
            self.column = 0;
            return;
        }

        self.setEntryAt(self.row, self.column, makeEntry(c, self.color));
        self.column += 1;
        if (self.column >= WIDTH) {
            self.column = 0;
            self.row += 1;
            if (self.row >= HEIGHT) {
                self.scroll();
            }
        }
    }

    pub fn scroll(self: *VgaWriter) void {
        // Move lines up by 1 reading strictly from fast RAM shadow buffer
        for (1..HEIGHT) |r| {
            for (0..WIDTH) |c| {
                const entry = self.shadow_buffer[r][c];
                self.setEntryAt(r - 1, c, entry);
            }
        }
        // Clear bottom line
        const blank = makeEntry(' ', self.color);
        for (0..WIDTH) |c| {
            self.setEntryAt(HEIGHT - 1, c, blank);
        }
        self.row = HEIGHT - 1;
    }

    pub fn write(self: *VgaWriter, str: []const u8) void {
        for (str) |c| {
            self.putChar(c);
        }
    }

    pub fn print(self: *VgaWriter, comptime fmt: []const u8, args: anytype) void {
        var buf: [512]u8 = undefined;
        const out = std.fmt.bufPrint(&buf, fmt, args) catch return;
        self.write(out);
    }
};
