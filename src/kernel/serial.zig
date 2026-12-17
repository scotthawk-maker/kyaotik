const std = @import("std");
const builtin = @import("builtin");

pub const COM1_PORT: u16 = 0x3F8;

pub const SerialPort = struct {
    port: u16 = COM1_PORT,

    pub fn init(port: u16) SerialPort {
        const s = SerialPort{ .port = port };
        if (builtin.os.tag == .freestanding and builtin.cpu.arch == .x86_64) {
            // Disable all interrupts
            outb(port + 1, 0x00);
            // Enable DLAB (set baud rate divisor)
            outb(port + 3, 0x80);
            // Set divisor to 1 (115200 baud)
            outb(port + 0, 0x01);
            outb(port + 1, 0x00);
            // 8 bits, no parity, one stop bit (8N1)
            outb(port + 3, 0x03);
            // Enable FIFO, clear with 14-byte threshold
            outb(port + 2, 0xC7);
            // IRQs enabled, RTS/DSR set
            outb(port + 4, 0x0B);
        }
        return s;
    }

    pub fn isTransmitEmpty(self: *const SerialPort) bool {
        if (builtin.os.tag == .freestanding and builtin.cpu.arch == .x86_64) {
            return (inb(self.port + 5) & 0x20) != 0;
        }
        return true;
    }

    pub fn putChar(self: *const SerialPort, c: u8) void {
        if (builtin.os.tag == .freestanding and builtin.cpu.arch == .x86_64) {
            var timeout: u32 = 0;
            while (!self.isTransmitEmpty() and timeout < 2000) : (timeout += 1) {
                std.atomic.spinLoopHint();
            }
            outb(self.port, c);
        } else {
            // Host emulator: no-op
        }
    }

    pub fn write(self: *const SerialPort, str: []const u8) void {
        for (str) |c| {
            self.putChar(c);
        }
    }

    pub fn print(self: *const SerialPort, comptime fmt: []const u8, args: anytype) void {
        var buf: [512]u8 = undefined;
        const out = std.fmt.bufPrint(&buf, fmt, args) catch return;
        self.write(out);
    }
};

// Raw x86_64 I/O Port Instructions
pub fn outb(port: u16, val: u8) void {
    if (builtin.cpu.arch == .x86_64) {
        asm volatile ("outb %[val], %[port]"
            :
            : [val] "{al}" (val),
              [port] "{dx}" (port),
        );
    }
}

pub fn inb(port: u16) u8 {
    if (builtin.cpu.arch == .x86_64) {
        return asm volatile ("inb %[port], %[ret]"
            : [ret] "={al}" (-> u8),
            : [port] "{dx}" (port),
        );
    }
    return 0;
}

pub fn writeSerialString(str: []const u8) void {
    const s = SerialPort{ .port = COM1_PORT };
    s.write(str);
}
