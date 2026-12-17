const std = @import("std");
const builtin = @import("builtin");

// ============================================================================
// KYAOTIK PHYSICAL KEYBOARD DRIVER & LOCAL CONSOLE TTY (INTEL 8042 / USB HID)
// Ports 0x60 (Data) / 0x64 (Status), Scancode Decoder, and Local Terminal Input
// ============================================================================

pub const PS2_DATA_PORT: u16 = 0x60;
pub const PS2_STATUS_PORT: u16 = 0x64;

pub const KEY_BUFFER_CAPACITY: usize = 64;
pub const COMMAND_LINE_CAPACITY: usize = 128;

fn inb(port: u16) u8 {
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        return asm volatile ("inb %[port], %[val]"
            : [val] "={al}" (-> u8),
            : [port] "{dx}" (port),
        );
    }
    return 0;
}

pub const KeyEventType = enum {
    pressed,
    released,
};

pub const KeyEvent = struct {
    scancode: u8,
    ascii: u8, // 0 if non-printable
    event_type: KeyEventType,
    shift: bool,
    ctrl: bool,
    caps_lock: bool,
};

pub const KeyboardState = struct {
    shift_pressed: bool = false,
    ctrl_pressed: bool = false,
    alt_pressed: bool = false,
    caps_lock: bool = false,

    key_buffer: [KEY_BUFFER_CAPACITY]u8 = [_]u8{0} ** KEY_BUFFER_CAPACITY,
    buffer_head: usize = 0,
    buffer_tail: usize = 0,
    buffer_count: usize = 0,

    // Local command line accumulator for physical console
    current_line: [COMMAND_LINE_CAPACITY]u8 = [_]u8{0} ** COMMAND_LINE_CAPACITY,
    line_len: usize = 0,
    lines_submitted: u64 = 0,
    total_keystrokes: u64 = 0,

    /// Polls physical PS/2 or USB legacy hardware port (0x64 / 0x60)
    pub fn pollHardware(self: *KeyboardState) ?KeyEvent {
        const status = inb(PS2_STATUS_PORT);
        // Bit 0 = Output Buffer Full (byte ready to read)
        if ((status & 0x01) == 0) return null;

        const scancode = inb(PS2_DATA_PORT);
        return self.processScancode(scancode);
    }

    /// Processes a single raw 8-bit scancode (Set 1)
    pub fn processScancode(self: *KeyboardState, scancode: u8) ?KeyEvent {
        self.total_keystrokes += 1;

        const is_break = (scancode & 0x80) != 0;
        const make_code = scancode & 0x7F;

        // Modifier Tracking
        if (make_code == 0x2A or make_code == 0x36) { // Left / Right Shift
            self.shift_pressed = !is_break;
            return KeyEvent{
                .scancode = scancode,
                .ascii = 0,
                .event_type = if (is_break) .released else .pressed,
                .shift = self.shift_pressed,
                .ctrl = self.ctrl_pressed,
                .caps_lock = self.caps_lock,
            };
        }

        if (make_code == 0x1D) { // Control
            self.ctrl_pressed = !is_break;
            return KeyEvent{
                .scancode = scancode,
                .ascii = 0,
                .event_type = if (is_break) .released else .pressed,
                .shift = self.shift_pressed,
                .ctrl = self.ctrl_pressed,
                .caps_lock = self.caps_lock,
            };
        }

        if (!is_break and make_code == 0x3A) { // CapsLock toggle on press
            self.caps_lock = !self.caps_lock;
            return KeyEvent{
                .scancode = scancode,
                .ascii = 0,
                .event_type = .pressed,
                .shift = self.shift_pressed,
                .ctrl = self.ctrl_pressed,
                .caps_lock = self.caps_lock,
            };
        }

        if (is_break) {
            return KeyEvent{
                .scancode = scancode,
                .ascii = 0,
                .event_type = .released,
                .shift = self.shift_pressed,
                .ctrl = self.ctrl_pressed,
                .caps_lock = self.caps_lock,
            };
        }

        // Translate make code to ASCII
        const ascii = scancodeToAscii(make_code, self.shift_pressed, self.caps_lock);
        if (ascii != 0) {
            self.pushChar(ascii);
            self.handleChar(ascii);
        }

        return KeyEvent{
            .scancode = scancode,
            .ascii = ascii,
            .event_type = .pressed,
            .shift = self.shift_pressed,
            .ctrl = self.ctrl_pressed,
            .caps_lock = self.caps_lock,
        };
    }

    fn pushChar(self: *KeyboardState, ch: u8) void {
        if (self.buffer_count < KEY_BUFFER_CAPACITY) {
            self.key_buffer[self.buffer_head] = ch;
            self.buffer_head = (self.buffer_head + 1) % KEY_BUFFER_CAPACITY;
            self.buffer_count += 1;
        }
    }

    pub fn popChar(self: *KeyboardState) ?u8 {
        if (self.buffer_count == 0) return null;
        const ch = self.key_buffer[self.buffer_tail];
        self.buffer_tail = (self.buffer_tail + 1) % KEY_BUFFER_CAPACITY;
        self.buffer_count -= 1;
        return ch;
    }

    fn handleChar(self: *KeyboardState, ch: u8) void {
        if (ch == '\n' or ch == '\r') {
            // Line submitted
            self.lines_submitted += 1;
            self.line_len = 0;
        } else if (ch == 0x08) { // Backspace
            if (self.line_len > 0) {
                self.line_len -= 1;
            }
        } else if (self.line_len < COMMAND_LINE_CAPACITY - 1) {
            self.current_line[self.line_len] = ch;
            self.line_len += 1;
        }
    }

    pub fn getActiveCommandLine(self: *const KeyboardState) []const u8 {
        return self.current_line[0..self.line_len];
    }
};

pub var global_keyboard: KeyboardState = .{};

// US QWERTY Scancode Set 1 Translation Table
pub fn scancodeToAscii(make_code: u8, shift: bool, caps: bool) u8 {
    const is_upper = (shift and !caps) or (!shift and caps);

    return switch (make_code) {
        0x01 => 0x1B, // Esc
        0x02 => if (shift) '!' else '1',
        0x03 => if (shift) '@' else '2',
        0x04 => if (shift) '#' else '3',
        0x05 => if (shift) '$' else '4',
        0x06 => if (shift) '%' else '5',
        0x07 => if (shift) '^' else '6',
        0x08 => if (shift) '&' else '7',
        0x09 => if (shift) '*' else '8',
        0x0A => if (shift) '(' else '9',
        0x0B => if (shift) ')' else '0',
        0x0C => if (shift) '_' else '-',
        0x0D => if (shift) '+' else '=',
        0x0E => 0x08, // Backspace
        0x0F => '\t', // Tab
        0x10 => if (is_upper) 'Q' else 'q',
        0x11 => if (is_upper) 'W' else 'w',
        0x12 => if (is_upper) 'E' else 'e',
        0x13 => if (is_upper) 'R' else 'r',
        0x14 => if (is_upper) 'T' else 't',
        0x15 => if (is_upper) 'Y' else 'y',
        0x16 => if (is_upper) 'U' else 'u',
        0x17 => if (is_upper) 'I' else 'i',
        0x18 => if (is_upper) 'O' else 'o',
        0x19 => if (is_upper) 'P' else 'p',
        0x1A => if (shift) '{' else '[',
        0x1B => if (shift) '}' else ']',
        0x1C => '\n', // Enter
        0x1E => if (is_upper) 'A' else 'a',
        0x1F => if (is_upper) 'S' else 's',
        0x20 => if (is_upper) 'D' else 'd',
        0x21 => if (is_upper) 'F' else 'f',
        0x22 => if (is_upper) 'G' else 'g',
        0x23 => if (is_upper) 'H' else 'h',
        0x24 => if (is_upper) 'J' else 'j',
        0x25 => if (is_upper) 'K' else 'k',
        0x26 => if (is_upper) 'L' else 'l',
        0x27 => if (shift) ':' else ';',
        0x28 => if (shift) '"' else '\'',
        0x29 => if (shift) '~' else '`',
        0x2B => if (shift) '|' else '\\',
        0x2C => if (is_upper) 'Z' else 'z',
        0x2D => if (is_upper) 'X' else 'x',
        0x2E => if (is_upper) 'C' else 'c',
        0x2F => if (is_upper) 'V' else 'v',
        0x30 => if (is_upper) 'B' else 'b',
        0x31 => if (is_upper) 'N' else 'n',
        0x32 => if (is_upper) 'M' else 'm',
        0x33 => if (shift) '<' else ',',
        0x34 => if (shift) '>' else '.',
        0x35 => if (shift) '?' else '/',
        0x39 => ' ', // Space
        else => 0,
    };
}
