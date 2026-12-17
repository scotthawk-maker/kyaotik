const std = @import("std");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");

// ============================================================================
// 1. I2C PIN & BUS PROTOCOL ABSTRACTION (DDC2B OVER DISPLAY PINS)
// ============================================================================

/// State of an I2C line (open-drain: Low = actively pulled to GND, High = floating / pulled up to 3.3V/5V)
pub const PinState = enum(u1) {
    Low = 0,
    High = 1,
};

/// Interface for physical or simulated I2C hardware pin manipulation
pub const I2cInterface = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        setScl: *const fn (ctx: *anyopaque, state: PinState) void,
        setSda: *const fn (ctx: *anyopaque, state: PinState) void,
        readSda: *const fn (ctx: *anyopaque) PinState,
        readScl: *const fn (ctx: *anyopaque) PinState,
        delayUs: *const fn (ctx: *anyopaque, us: u32) void,
    };

    pub inline fn setScl(self: I2cInterface, state: PinState) void {
        self.vtable.setScl(self.ptr, state);
    }

    pub inline fn setSda(self: I2cInterface, state: PinState) void {
        self.vtable.setSda(self.ptr, state);
    }

    pub inline fn readSda(self: I2cInterface) PinState {
        return self.vtable.readSda(self.ptr);
    }

    pub inline fn readScl(self: I2cInterface) PinState {
        return self.vtable.readScl(self.ptr);
    }

    pub inline fn delayUs(self: I2cInterface, us: u32) void {
        self.vtable.delayUs(self.ptr, us);
    }
};

/// Bit-Banging I2C Master Controller (DDC2B 100 kHz Standard Mode)
pub const I2cMaster = struct {
    io: I2cInterface,
    delay_us: u32,

    pub fn init(io: I2cInterface) I2cMaster {
        return .{
            .io = io,
            .delay_us = 5, // ~100 kHz I2C clock half-period
        };
    }

    /// Pulse clock line High, delay, then pull Low
    fn clockPulse(self: *I2cMaster) void {
        self.io.setScl(.High);
        self.io.delayUs(self.delay_us);
        self.io.setScl(.Low);
        self.io.delayUs(self.delay_us);
    }

    /// Generate I2C START condition (SDA goes High -> Low while SCL is High)
    pub fn start(self: *I2cMaster) void {
        self.io.setSda(.High);
        self.io.setScl(.High);
        self.io.delayUs(self.delay_us);
        self.io.setSda(.Low);
        self.io.delayUs(self.delay_us);
        self.io.setScl(.Low);
        self.io.delayUs(self.delay_us);
    }

    /// Generate I2C STOP condition (SDA goes Low -> High while SCL is High)
    pub fn stop(self: *I2cMaster) void {
        self.io.setSda(.Low);
        self.io.delayUs(self.delay_us);
        self.io.setScl(.High);
        self.io.delayUs(self.delay_us);
        self.io.setSda(.High);
        self.io.delayUs(self.delay_us);
    }

    /// Write 1 byte MSB first and read ACK bit from slave (returns true if ACK received: SDA == Low)
    pub fn writeByte(self: *I2cMaster, byte: u8) bool {
        var mask: u8 = 0x80;
        while (mask != 0) : (mask >>= 1) {
            if ((byte & mask) != 0) {
                self.io.setSda(.High);
            } else {
                self.io.setSda(.Low);
            }
            self.clockPulse();
        }

        // Release SDA line for slave ACK
        self.io.setSda(.High);
        self.io.setScl(.High);
        self.io.delayUs(self.delay_us);
        const ack = (self.io.readSda() == .Low);
        self.io.setScl(.Low);
        self.io.delayUs(self.delay_us);
        return ack;
    }

    /// Read 1 byte MSB first from slave and transmit Master ACK or NACK
    pub fn readByte(self: *I2cMaster, ack: bool) u8 {
        var byte: u8 = 0;
        self.io.setSda(.High); // Release SDA for slave to drive

        var i: u8 = 0;
        while (i < 8) : (i += 1) {
            self.io.setScl(.High);
            self.io.delayUs(self.delay_us);
            byte = (byte << 1) | @as(u8, @intFromEnum(self.io.readSda()));
            self.io.setScl(.Low);
            self.io.delayUs(self.delay_us);
        }

        // Drive Master ACK (Low) or NACK (High)
        if (ack) {
            self.io.setSda(.Low);
        } else {
            self.io.setSda(.High);
        }
        self.clockPulse();
        self.io.setSda(.High); // Release SDA
        return byte;
    }

    /// Read 128-byte VESA EDID block via standard DDC2B protocol (I2C 7-bit addr 0x50)
    pub fn readEdidBlock(self: *I2cMaster, block_offset: u8, dest: *[128]u8) !void {
        const DDC_ADDR: u8 = 0x50;
        const WRITE_CMD: u8 = (DDC_ADDR << 1) | 0; // 0xA0
        const READ_CMD: u8 = (DDC_ADDR << 1) | 1; // 0xA1

        // Phase 1: Set offset register
        self.start();
        if (!self.writeByte(WRITE_CMD)) {
            self.stop();
            return error.DdcSlaveNotResponding;
        }
        if (!self.writeByte(block_offset)) {
            self.stop();
            return error.DdcRegisterAddressNack;
        }

        // Phase 2: Repeated START and sequential read
        self.start();
        if (!self.writeByte(READ_CMD)) {
            self.stop();
            return error.DdcReadCommandNack;
        }

        var i: usize = 0;
        while (i < 128) : (i += 1) {
            const send_ack = (i < 127);
            dest[i] = self.readByte(send_ack);
        }
        self.stop();
    }
};

// ============================================================================
// 2. HIGH-FIDELITY DDC / I2C HARDWARE SIMULATOR
// ============================================================================

/// In-memory I2C slave simulator responding to DDC address 0x50 with an EDID payload
pub const DdcSimulator = struct {
    edid_rom: [128]u8,
    scl: PinState = .High,
    sda: PinState = .High,
    slave_sda: PinState = .High,

    state: State = .Idle,
    current_byte: u8 = 0,
    bit_index: u4 = 0,
    reg_offset: u8 = 0,
    is_reading: bool = false,
    master_ack_sampled: bool = false,

    const State = enum {
        Idle,
        ReceivingAddress,
        AddressAck,
        ReceivingOffset,
        OffsetAck,
        SendingData,
        AwaitingMasterAck,
    };

    pub fn init(rom_data: [128]u8) DdcSimulator {
        return .{
            .edid_rom = rom_data,
        };
    }

    pub fn interface(self: *DdcSimulator) I2cInterface {
        return .{
            .ptr = self,
            .vtable = &.{
                .setScl = setSclImpl,
                .setSda = setSdaImpl,
                .readSda = readSdaImpl,
                .readScl = readSclImpl,
                .delayUs = delayUsImpl,
            },
        };
    }

    fn setSclImpl(ctx: *anyopaque, state: PinState) void {
        const self: *DdcSimulator = @ptrCast(@alignCast(ctx));
        const prev = self.scl;
        self.scl = state;

        // Rising clock edge
        if (prev == .Low and state == .High) {
            self.onClockRising();
        }
        // Falling clock edge
        else if (prev == .High and state == .Low) {
            self.onClockFalling();
        }
    }

    fn setSdaImpl(ctx: *anyopaque, state: PinState) void {
        const self: *DdcSimulator = @ptrCast(@alignCast(ctx));
        const prev = self.sda;
        self.sda = state;

        // Check for START condition: SDA goes High -> Low while SCL is High
        if (self.scl == .High and prev == .High and state == .Low) {
            self.state = .ReceivingAddress;
            self.bit_index = 0;
            self.current_byte = 0;
            self.slave_sda = .High;
        }
        // Check for STOP condition: SDA goes Low -> High while SCL is High
        else if (self.scl == .High and prev == .Low and state == .High) {
            self.state = .Idle;
            self.slave_sda = .High;
        }
    }

    fn readSdaImpl(ctx: *anyopaque) PinState {
        const self: *DdcSimulator = @ptrCast(@alignCast(ctx));
        // Open-drain bus: either master or slave pulling low makes it low
        if (self.sda == .Low or self.slave_sda == .Low) {
            return .Low;
        }
        return .High;
    }

    fn readSclImpl(ctx: *anyopaque) PinState {
        const self: *DdcSimulator = @ptrCast(@alignCast(ctx));
        return self.scl;
    }

    fn delayUsImpl(_: *anyopaque, _: u32) void {
        // Zero-cost in simulator
    }

    fn onClockRising(self: *DdcSimulator) void {
        switch (self.state) {
            .ReceivingAddress => {
                self.current_byte = (self.current_byte << 1) | @intFromEnum(self.sda);
                self.bit_index += 1;
            },
            .ReceivingOffset => {
                self.current_byte = (self.current_byte << 1) | @intFromEnum(self.sda);
                self.bit_index += 1;
            },
            .AwaitingMasterAck => {
                // Master ACK is Low, NACK is High
                self.master_ack_sampled = (self.sda == .Low);
            },
            else => {},
        }
    }

    fn onClockFalling(self: *DdcSimulator) void {
        switch (self.state) {
            .ReceivingAddress => {
                if (self.bit_index == 8) {
                    const addr = self.current_byte >> 1;
                    self.is_reading = ((self.current_byte & 1) != 0);
                    if (addr == 0x50) {
                        self.slave_sda = .Low; // Drive ACK for clock 9
                        self.state = .AddressAck;
                    } else {
                        self.state = .Idle;
                    }
                }
            },
            .AddressAck => {
                // Falling edge of clock 9
                if (self.is_reading) {
                    self.state = .SendingData;
                    self.bit_index = 0;
                    const data_byte = self.edid_rom[self.reg_offset];
                    const bit0 = (data_byte >> 7) & 1;
                    self.slave_sda = if (bit0 == 1) .High else .Low;
                } else {
                    self.slave_sda = .High; // Release line
                    self.state = .ReceivingOffset;
                    self.bit_index = 0;
                    self.current_byte = 0;
                }
            },
            .ReceivingOffset => {
                if (self.bit_index == 8) {
                    self.reg_offset = self.current_byte;
                    self.slave_sda = .Low; // Drive ACK for clock 9
                    self.state = .OffsetAck;
                }
            },
            .OffsetAck => {
                // Falling edge of clock 9
                self.slave_sda = .High; // Release line
                self.state = .Idle; // Await repeated START
            },
            .SendingData => {
                self.bit_index += 1;
                if (self.bit_index < 8) {
                    const data_byte = self.edid_rom[self.reg_offset];
                    const shift: u3 = @truncate(7 - self.bit_index);
                    const bit_val = (data_byte >> shift) & 1;
                    self.slave_sda = if (bit_val == 1) .High else .Low;
                } else {
                    self.slave_sda = .High; // Release for master ACK
                    self.state = .AwaitingMasterAck;
                }
            },
            .AwaitingMasterAck => {
                if (self.master_ack_sampled) {
                    self.reg_offset = @truncate((@as(u16, self.reg_offset) + 1) % 128);
                    self.state = .SendingData;
                    self.bit_index = 0;
                    const data_byte = self.edid_rom[self.reg_offset];
                    const bit0 = (data_byte >> 7) & 1;
                    self.slave_sda = if (bit0 == 1) .High else .Low;
                } else {
                    self.state = .Idle;
                    self.slave_sda = .High;
                }
            },
            else => {
                self.slave_sda = .High;
            },
        }
    }
};

// ============================================================================
// 3. VESA EDID 128-BYTE BINARY DATA SPECIFICATION & PARSER
// ============================================================================

pub const EDID_MAGIC_HEADER: [8]u8 = [_]u8{ 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00 };

/// Detailed Timing Descriptor (18 bytes)
pub const DetailedTimingDescriptor = struct {
    pixel_clock_khz: u32,
    h_active: u16,
    h_blank: u16,
    v_active: u16,
    v_blank: u16,
    h_sync_offset: u16,
    h_sync_pulse: u16,
    v_sync_offset: u16,
    v_sync_pulse: u16,
    refresh_hz: u32,
    is_valid: bool,

    pub fn parse(raw: *const [18]u8) DetailedTimingDescriptor {
        const clk_raw = @as(u32, raw[0]) | (@as(u32, raw[1]) << 8);
        if (clk_raw == 0) {
            // Display descriptor, not a timing descriptor
            return .{
                .pixel_clock_khz = 0,
                .h_active = 0,
                .h_blank = 0,
                .v_active = 0,
                .v_blank = 0,
                .h_sync_offset = 0,
                .h_sync_pulse = 0,
                .v_sync_offset = 0,
                .v_sync_pulse = 0,
                .refresh_hz = 0,
                .is_valid = false,
            };
        }

        const pixel_clock_khz = clk_raw * 10;
        const h_active = @as(u16, raw[2]) | (@as(u16, raw[4] >> 4) << 8);
        const h_blank = @as(u16, raw[3]) | (@as(u16, raw[4] & 0x0F) << 8);
        const v_active = @as(u16, raw[5]) | (@as(u16, raw[7] >> 4) << 8);
        const v_blank = @as(u16, raw[6]) | (@as(u16, raw[7] & 0x0F) << 8);

        const h_sync_offset = @as(u16, raw[8]) | (@as(u16, (raw[11] >> 6) & 0x03) << 8);
        const h_sync_pulse = @as(u16, raw[9]) | (@as(u16, (raw[11] >> 4) & 0x03) << 8);
        const v_sync_offset = @as(u16, raw[10] >> 4) | (@as(u16, (raw[11] >> 2) & 0x03) << 4);
        const v_sync_pulse = @as(u16, raw[10] & 0x0F) | (@as(u16, raw[11] & 0x03) << 4);

        const h_total = @as(u64, h_active) + @as(u64, h_blank);
        const v_total = @as(u64, v_active) + @as(u64, v_blank);

        const refresh_hz: u32 = if (h_total > 0 and v_total > 0)
            @as(u32, @truncate((@as(u64, pixel_clock_khz) * 1000) / (h_total * v_total)))
        else
            0;

        return .{
            .pixel_clock_khz = pixel_clock_khz,
            .h_active = h_active,
            .h_blank = h_blank,
            .v_active = v_active,
            .v_blank = v_blank,
            .h_sync_offset = h_sync_offset,
            .h_sync_pulse = h_sync_pulse,
            .v_sync_offset = v_sync_offset,
            .v_sync_pulse = v_sync_pulse,
            .refresh_hz = refresh_hz,
            .is_valid = true,
        };
    }
};

/// Fully Parsed VESA EDID v1.3/v1.4 Record
pub const EdidInfo = struct {
    raw_data: [128]u8,
    manufacturer_id: [4]u8, // 3-letter PNP ID null-terminated
    product_code: u16,
    serial_number: u32,
    manufacture_week: u8,
    manufacture_year: u16,
    edid_version: u8,
    edid_revision: u8,
    is_digital: bool,
    color_bit_depth: u8,
    screen_width_cm: u8,
    screen_height_cm: u8,
    gamma_int: u16, // Gamma * 100 (e.g. 220 = 2.20)
    monitor_name: [16]u8,
    monitor_serial: [16]u8,
    preferred_timing: DetailedTimingDescriptor,
    checksum_valid: bool,

    /// Parse a 128-byte raw VESA EDID block
    pub fn parse(bytes: *const [128]u8) !EdidInfo {
        // 1. Verify Magic Header
        if (!std.mem.eql(u8, bytes[0..8], &EDID_MAGIC_HEADER)) {
            return error.InvalidEdidHeader;
        }

        // 2. Verify Modulo-256 Checksum
        var sum: u8 = 0;
        for (bytes) |b| {
            sum = sum +% b;
        }
        const checksum_valid = (sum == 0);

        // 3. Decompress PNP 3-character Manufacturer ID
        const mfg_raw = (@as(u16, bytes[8]) << 8) | @as(u16, bytes[9]);
        var mfg_id: [4]u8 = [_]u8{0} ** 4;
        mfg_id[0] = @as(u8, @truncate(((mfg_raw >> 10) & 0x1F) + '@'));
        mfg_id[1] = @as(u8, @truncate(((mfg_raw >> 5) & 0x1F) + '@'));
        mfg_id[2] = @as(u8, @truncate((mfg_raw & 0x1F) + '@'));
        mfg_id[3] = 0;

        // 4. Product Code & Serial Number
        const product_code = @as(u16, bytes[10]) | (@as(u16, bytes[11]) << 8);
        const serial_number = @as(u32, bytes[12]) |
            (@as(u32, bytes[13]) << 8) |
            (@as(u32, bytes[14]) << 16) |
            (@as(u32, bytes[15]) << 24);

        const mfg_week = bytes[16];
        const mfg_year = @as(u16, bytes[17]) + 1990;
        const edid_ver = bytes[18];
        const edid_rev = bytes[19];

        // 5. Video Input Definition
        const video_input = bytes[20];
        const is_digital = (video_input & 0x80) != 0;
        var color_depth: u8 = 8;
        if (is_digital) {
            const depth_code = (video_input >> 4) & 0x07;
            color_depth = switch (depth_code) {
                1 => 6,
                2 => 8,
                3 => 10,
                4 => 12,
                5 => 14,
                6 => 16,
                else => 8,
            };
        }

        const width_cm = bytes[21];
        const height_cm = bytes[22];
        const gamma_int: u16 = if (bytes[23] != 0xFF) @as(u16, bytes[23]) + 100 else 220;

        // 6. Detailed Timing Descriptors & Display Strings
        var pref_timing: DetailedTimingDescriptor = undefined;
        var monitor_name: [16]u8 = [_]u8{0} ** 16;
        var monitor_serial: [16]u8 = [_]u8{0} ** 16;

        // Descriptor 1: Preferred Timing (Bytes 54..71)
        const dtd1_slice = bytes[54..72];
        pref_timing = DetailedTimingDescriptor.parse(dtd1_slice[0..18]);

        // Inspect remaining descriptors (Bytes 72..125) for Display Name & Serial
        var desc_idx: usize = 0;
        while (desc_idx < 4) : (desc_idx += 1) {
            const offset = 54 + desc_idx * 18;
            const desc_bytes = bytes[offset .. offset + 18];
            const is_display_desc = (desc_bytes[0] == 0 and desc_bytes[1] == 0 and desc_bytes[2] == 0);

            if (is_display_desc) {
                const tag = desc_bytes[3];
                if (tag == 0xFC) {
                    // Monitor Name
                    extractAsciiString(desc_bytes[5..18], &monitor_name);
                } else if (tag == 0xFF) {
                    // Monitor Serial
                    extractAsciiString(desc_bytes[5..18], &monitor_serial);
                }
            }
        }

        return .{
            .raw_data = bytes.*,
            .manufacturer_id = mfg_id,
            .product_code = product_code,
            .serial_number = serial_number,
            .manufacture_week = mfg_week,
            .manufacture_year = mfg_year,
            .edid_version = edid_ver,
            .edid_revision = edid_rev,
            .is_digital = is_digital,
            .color_bit_depth = color_depth,
            .screen_width_cm = width_cm,
            .screen_height_cm = height_cm,
            .gamma_int = gamma_int,
            .monitor_name = monitor_name,
            .monitor_serial = monitor_serial,
            .preferred_timing = pref_timing,
            .checksum_valid = checksum_valid,
        };
    }

    fn extractAsciiString(src: []const u8, dest: *[16]u8) void {
        var len: usize = 0;
        for (src) |c| {
            if (c == '\n' or c == '\r' or c == 0) break;
            if (len < 15) {
                dest[len] = c;
                len += 1;
            }
        }
        dest[len] = 0;
    }

    pub fn getManufacturer(self: *const EdidInfo) []const u8 {
        return std.mem.sliceTo(&self.manufacturer_id, 0);
    }

    pub fn getModel(self: *const EdidInfo) []const u8 {
        const name_slice = std.mem.sliceTo(&self.monitor_name, 0);
        if (name_slice.len > 0) return name_slice;
        return "Generic Display";
    }

    pub fn getSerial(self: *const EdidInfo) []const u8 {
        const serial_slice = std.mem.sliceTo(&self.monitor_serial, 0);
        if (serial_slice.len > 0) return serial_slice;
        return "N/A";
    }

    pub fn getAspectRatio(self: *const EdidInfo) []const u8 {
        const w = self.preferred_timing.h_active;
        const h = self.preferred_timing.v_active;
        if (w == 3840 and h == 2160) return "16:9 (4K UHD)";
        if (w == 2560 and h == 1440) return "16:9 (QHD)";
        if (w == 1920 and h == 1080) return "16:9 (FHD)";
        if (w == 1920 and h == 1200) return "16:10 (WUXGA)";
        if (w == 3440 and h == 1440) return "21:9 (Ultrawide)";
        if (w == 1024 and h == 768) return "4:3 (XGA)";
        return "Custom";
    }
};

// ============================================================================
// 4. REFERENCE VESA EDID GENERATORS (FOR TESTS & FREESTANDING SYSTEM)
// ============================================================================

/// Generates a valid 128-byte VESA EDID v1.4 binary block for a 4K UHD Dell Monitor
pub fn createDell4kEdid() [128]u8 {
    var b: [128]u8 = [_]u8{0} ** 128;

    // Header
    @memcpy(b[0..8], &EDID_MAGIC_HEADER);

    // Manufacturer ID: "DEL" -> 'D'=4, 'E'=5, 'L'=12 -> 0x10E4
    // (4 << 10) | (5 << 5) | 12 = 4096 + 160 + 12 = 4268 = 0x10AC
    const del_id: u16 = (4 << 10) | (5 << 5) | 12;
    b[8] = @truncate(del_id >> 8);
    b[9] = @truncate(del_id & 0xFF);

    // Product Code: 0x40A2 (U2720Q)
    b[10] = 0xA2;
    b[11] = 0x40;

    // Serial Number: 123456
    b[12] = 0x40;
    b[13] = 0xE2;
    b[14] = 0x01;
    b[15] = 0x00;

    // Week 12, Year 2021 (2021 - 1990 = 31)
    b[16] = 12;
    b[17] = 31;

    // Version 1.4
    b[18] = 1;
    b[19] = 4;

    // Digital DisplayPort, 8-bit depth (0xA5)
    b[20] = 0xA5;

    // Screen size: 60 cm x 34 cm (27 inch)
    b[21] = 60;
    b[22] = 34;

    // Gamma: 2.20 ((220 - 100) = 120 = 0x78)
    b[23] = 120;

    // Feature support (sRGB, Preferred Timing)
    b[24] = 0x02;

    // Detailed Timing Descriptor 1: 3840 x 2160 @ 60Hz (Pixel clock 594.00 MHz = 59400 in 10kHz units -> 0xE808)
    const clk: u16 = 59400;
    b[54] = @truncate(clk & 0xFF);
    b[55] = @truncate(clk >> 8);

    // H-Active: 3840 (0xF00), H-Blank: 560 (0x230)
    b[56] = 0x00; // Low 8 bits active
    b[57] = 0x30; // Low 8 bits blank
    b[58] = (0x0F << 4) | 0x02; // High bits active (0xF) & blank (0x2)

    // V-Active: 2160 (0x870), V-Blank: 90 (0x05A)
    b[59] = 0x70; // Low 8 bits active
    b[60] = 0x5A; // Low 8 bits blank
    b[61] = (0x08 << 4) | 0x00; // High bits active (0x8) & blank (0x0)

    // Descriptor 2: Monitor Name "DELL U2720Q" (tag 0xFC)
    b[72] = 0x00;
    b[73] = 0x00;
    b[74] = 0x00;
    b[75] = 0xFC;
    b[76] = 0x00;
    const name = "DELL U2720Q\n";
    @memcpy(b[77 .. 77 + name.len], name);

    // Descriptor 3: Monitor Serial "00001234" (tag 0xFF)
    b[90] = 0x00;
    b[91] = 0x00;
    b[92] = 0x00;
    b[93] = 0xFF;
    b[94] = 0x00;
    const sn = "00001234\n";
    @memcpy(b[95 .. 95 + sn.len], sn);

    // Extension flag
    b[126] = 1; // 1 CEA extension block

    // Calculate Checksum at byte 127
    var sum: u8 = 0;
    var i: usize = 0;
    while (i < 127) : (i += 1) {
        sum = sum +% b[i];
    }
    b[127] = (0 -% sum);

    return b;
}

// ============================================================================
// 5. KAOS-BFS LIVE HARDWARE INODE REGISTRATION (/kos/dev/display/edid0)
// ============================================================================

/// Registers discovered display EDID block as a live queryable Inode in Kaos-BFS
pub fn registerInBfs(bfs: *bfs_mod.KaosBfs, info: *const EdidInfo) !void {
    _ = try bfs.createDirectory("/kos/dev", "display");

    try bfs.createIndex("class");
    try bfs.createIndex("subclass");
    try bfs.createIndex("manufacturer");
    try bfs.createIndex("width");
    try bfs.createIndex("height");
    try bfs.createIndex("refresh_hz");

    const inode = try bfs.createFile("/kos/dev/display", "edid0", "VESA EDID Display Monitor");

    try bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("display_edid"));
    try bfs.setAttribute(inode.id, "subclass", bfs_types.AttrValue.makeString("vesa_edid"));
    try bfs.setAttribute(inode.id, "manufacturer", bfs_types.AttrValue.makeString(info.getManufacturer()));
    try bfs.setAttribute(inode.id, "model", bfs_types.AttrValue.makeString(info.getModel()));
    try bfs.setAttribute(inode.id, "serial", bfs_types.AttrValue.makeString(info.getSerial()));
    try bfs.setAttribute(inode.id, "width", .{ .Int = info.preferred_timing.h_active });
    try bfs.setAttribute(inode.id, "height", .{ .Int = info.preferred_timing.v_active });
    try bfs.setAttribute(inode.id, "refresh_hz", .{ .Int = info.preferred_timing.refresh_hz });
    try bfs.setAttribute(inode.id, "pixel_clock_khz", .{ .Int = info.preferred_timing.pixel_clock_khz });
    try bfs.setAttribute(inode.id, "digital", .{ .Int = if (info.is_digital) 1 else 0 });
    try bfs.setAttribute(inode.id, "gamma", .{ .Int = info.gamma_int });
    try bfs.setAttribute(inode.id, "aspect_ratio", bfs_types.AttrValue.makeString(info.getAspectRatio()));
    try bfs.setAttribute(inode.id, "checksum_valid", .{ .Int = if (info.checksum_valid) 1 else 0 });
}
