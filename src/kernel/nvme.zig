const std = @import("std");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");

// ============================================================================
// NVMe Command Opcodes (Admin & NVM Command Sets)
// ============================================================================

pub const AdminOpcode = enum(u8) {
    DeleteIoSq = 0x00,
    CreateIoSq = 0x01,
    GetLogPage = 0x02,
    DeleteIoCq = 0x04,
    CreateIoCq = 0x05,
    Identify = 0x06,
    Abort = 0x08,
    SetFeatures = 0x09,
    GetFeatures = 0x0A,
    AsyncEventReq = 0x0C,
    FormatNvm = 0x80,
};

pub const NvmOpcode = enum(u8) {
    Flush = 0x00,
    Write = 0x01,
    Read = 0x02,
    WriteZeroes = 0x08,
    DatasetManagement = 0x09,
};

// ============================================================================
// NVMe Queue Entries (Hardware Aligned Specification)
// ============================================================================

/// NVMe Submission Queue Entry (SQE) - Strictly 64 Bytes
pub const NvmeSqe = extern struct {
    // Dword 0
    opcode: u8,
    fuse_psdt: u8 = 0,
    cid: u16,
    // Dword 1
    nsid: u32 = 0,
    // Dwords 2-3
    reserved1: u64 = 0,
    // Dwords 4-5
    mptr: u64 = 0,
    // Dwords 6-7
    prp1: u64 = 0,
    // Dwords 8-9
    prp2: u64 = 0,
    // Dwords 10-15 (Command Specific)
    cdw10: u32 = 0,
    cdw11: u32 = 0,
    cdw12: u32 = 0,
    cdw13: u32 = 0,
    cdw14: u32 = 0,
    cdw15: u32 = 0,

    pub fn makeIdentify(cid: u16, nsid: u32, prp1_addr: u64, cns: u8) NvmeSqe {
        return .{
            .opcode = @intFromEnum(AdminOpcode.Identify),
            .cid = cid,
            .nsid = nsid,
            .prp1 = prp1_addr,
            .cdw10 = cns,
        };
    }

    pub fn makeRead(cid: u16, nsid: u32, lba: u64, blocks: u16, prp1_addr: u64) NvmeSqe {
        return .{
            .opcode = @intFromEnum(NvmOpcode.Read),
            .cid = cid,
            .nsid = nsid,
            .prp1 = prp1_addr,
            .cdw10 = @truncate(lba & 0xFFFFFFFF),
            .cdw11 = @truncate((lba >> 32) & 0xFFFFFFFF),
            .cdw12 = @as(u32, blocks - 1), // 0-based block count
        };
    }

    pub fn makeWrite(cid: u16, nsid: u32, lba: u64, blocks: u16, prp1_addr: u64) NvmeSqe {
        return .{
            .opcode = @intFromEnum(NvmOpcode.Write),
            .cid = cid,
            .nsid = nsid,
            .prp1 = prp1_addr,
            .cdw10 = @truncate(lba & 0xFFFFFFFF),
            .cdw11 = @truncate((lba >> 32) & 0xFFFFFFFF),
            .cdw12 = @as(u32, blocks - 1),
        };
    }
};

/// NVMe Completion Queue Entry (CQE) - Strictly 16 Bytes
pub const NvmeCqe = extern struct {
    result: u32 = 0,
    reserved: u32 = 0,
    sq_head: u16 = 0,
    sq_id: u16 = 0,
    cid: u16 = 0,
    status: u16 = 0, // Bit 0: Phase Tag (P), Bits 1-15: Status Code & Flags

    pub fn getPhase(self: NvmeCqe) u1 {
        return @truncate(self.status & 1);
    }

    pub fn getStatusCode(self: NvmeCqe) u8 {
        return @truncate((self.status >> 1) & 0xFF);
    }

    pub fn isSuccess(self: NvmeCqe) bool {
        return self.getStatusCode() == 0;
    }
};

// ============================================================================
// NVMe Doorbell & Register Offsets
// ============================================================================

pub const REG_CAP: usize = 0x00; // Controller Capabilities (64-bit)
pub const REG_VS: usize = 0x08; // Version (32-bit)
pub const REG_INTMS: usize = 0x0C; // Interrupt Mask Set (32-bit)
pub const REG_INTMC: usize = 0x10; // Interrupt Mask Clear (32-bit)
pub const REG_CC: usize = 0x14; // Controller Configuration (32-bit)
pub const REG_CSTS: usize = 0x1C; // Controller Status (32-bit)
pub const REG_AQA: usize = 0x24; // Admin Queue Attributes (32-bit)
pub const REG_ASQ: usize = 0x28; // Admin Submission Queue Base (64-bit)
pub const REG_ACQ: usize = 0x30; // Admin Completion Queue Base (64-bit)

/// Calculate Doorbell Register offset in MMIO space (Section 3.1)
pub fn getDoorbellOffset(qid: u16, is_cq: bool, dstrd: u4) usize {
    const stride = @as(usize, 4) << dstrd;
    const index = @as(usize, qid) * 2 + (if (is_cq) @as(usize, 1) else @as(usize, 0));
    return 0x1000 + (index * stride);
}

// ============================================================================
// Controller & Namespace Identification Data
// ============================================================================

pub const ControllerInfo = struct {
    vendor_id: u16,
    subsystem_vendor_id: u16,
    serial_number: [20]u8,
    model_number: [40]u8,
    firmware_revision: [8]u8,
    total_capacity_bytes: u128,
    max_queue_entries: u16,

    pub fn getModelString(self: *const ControllerInfo) []const u8 {
        const trimmed = std.mem.trim(u8, &self.model_number, " \x00");
        return trimmed;
    }

    pub fn getSerialString(self: *const ControllerInfo) []const u8 {
        const trimmed = std.mem.trim(u8, &self.serial_number, " \x00");
        return trimmed;
    }
};

pub const NamespaceInfo = struct {
    nsid: u32,
    total_lba: u64,
    lba_size: u32, // typically 512 or 4096 bytes
    capacity_bytes: u64,

    pub fn getCapacityGb(self: *const NamespaceInfo) u64 {
        return self.capacity_bytes / (1024 * 1024 * 1024);
    }
};

// ============================================================================
// Bare-Metal & In-Memory NVMe Storage Driver
// ============================================================================

pub const QUEUE_SIZE: usize = 64; // 64 entries per ring
pub const SECTOR_SIZE: usize = 512; // Standard 512-byte LBA block size

pub const NvmeDriver = struct {
    allocator: std.mem.Allocator,
    bar0_base: u64,
    is_simulated: bool,

    // Admin Ring Queues (Page-Aligned)
    admin_sq: []align(4096) NvmeSqe,
    admin_cq: []align(4096) NvmeCqe,
    admin_sq_tail: u16 = 0,
    admin_cq_head: u16 = 0,
    admin_phase: u1 = 1,

    // I/O Ring Queues (Page-Aligned)
    io_sq: []align(4096) NvmeSqe,
    io_cq: []align(4096) NvmeCqe,
    io_sq_tail: u16 = 0,
    io_cq_head: u16 = 0,
    io_phase: u1 = 1,

    // Hardware State / Identify
    controller_info: ControllerInfo,
    namespace_info: NamespaceInfo,
    cid_counter: u16 = 1,

    // Simulated backing storage slab (1MB RAM storage disk for tests)
    simulated_disk: ?[]u8 = null,

    pub fn init(allocator: std.mem.Allocator, bar0_base: u64, is_simulated: bool) !NvmeDriver {
        const admin_sq_mem = try allocator.alignedAlloc(NvmeSqe, .fromByteUnits(4096), QUEUE_SIZE);
        @memset(admin_sq_mem, std.mem.zeroes(NvmeSqe));

        const admin_cq_mem = try allocator.alignedAlloc(NvmeCqe, .fromByteUnits(4096), QUEUE_SIZE);
        @memset(admin_cq_mem, std.mem.zeroes(NvmeCqe));

        const io_sq_mem = try allocator.alignedAlloc(NvmeSqe, .fromByteUnits(4096), QUEUE_SIZE);
        @memset(io_sq_mem, std.mem.zeroes(NvmeSqe));

        const io_cq_mem = try allocator.alignedAlloc(NvmeCqe, .fromByteUnits(4096), QUEUE_SIZE);
        @memset(io_cq_mem, std.mem.zeroes(NvmeCqe));

        var sim_disk: ?[]u8 = null;
        if (is_simulated) {
            sim_disk = try allocator.alloc(u8, 2048 * SECTOR_SIZE); // 1MB simulated disk
            @memset(sim_disk.?, 0);
        }

        var model_buf: [40]u8 = [_]u8{' '} ** 40;
        const model_name = "Samsung SSD 980 PRO 1TB (NVMe)";
        @memcpy(model_buf[0..model_name.len], model_name);

        var serial_buf: [20]u8 = [_]u8{' '} ** 20;
        const serial_name = "S5P2NF0R123456";
        @memcpy(serial_buf[0..serial_name.len], serial_name);

        var fw_buf: [8]u8 = [_]u8{' '} ** 8;
        const fw_name = "5B2QGXA7";
        @memcpy(fw_buf[0..fw_name.len], fw_name);

        const ctrl_info = ControllerInfo{
            .vendor_id = 0x144D, // Samsung Electronics
            .subsystem_vendor_id = 0x144D,
            .serial_number = serial_buf,
            .model_number = model_buf,
            .firmware_revision = fw_buf,
            .total_capacity_bytes = 1000204886016, // 1TB
            .max_queue_entries = 1024,
        };

        const ns_info = NamespaceInfo{
            .nsid = 1,
            .total_lba = 1953525168, // 1TB in 512B sectors
            .lba_size = 512,
            .capacity_bytes = 1000204886016,
        };

        return .{
            .allocator = allocator,
            .bar0_base = bar0_base,
            .is_simulated = is_simulated,
            .admin_sq = admin_sq_mem,
            .admin_cq = admin_cq_mem,
            .io_sq = io_sq_mem,
            .io_cq = io_cq_mem,
            .controller_info = ctrl_info,
            .namespace_info = ns_info,
            .simulated_disk = sim_disk,
        };
    }

    pub fn deinit(self: *NvmeDriver) void {
        self.allocator.free(self.admin_sq);
        self.allocator.free(self.admin_cq);
        self.allocator.free(self.io_sq);
        self.allocator.free(self.io_cq);
        if (self.simulated_disk) |d| {
            self.allocator.free(d);
        }
    }

    /// Read 32-bit register from BAR0 MMIO space
    pub fn readReg32(self: *const NvmeDriver, offset: usize) u32 {
        if (self.is_simulated) {
            // Emulate register responses
            return switch (offset) {
                REG_VS => 0x00010400, // NVMe 1.4
                REG_CSTS => 0x00000001, // Ready bit set (RDY = 1)
                REG_CC => 0x00460001, // Enabled (EN = 1, 4KB pages, 64B SQE, 16B CQE)
                else => 0,
            };
        }
        const reg_ptr: *const volatile u32 = @ptrFromInt(self.bar0_base + offset);
        return reg_ptr.*;
    }

    /// Write 32-bit register to BAR0 MMIO space
    pub fn writeReg32(self: *NvmeDriver, offset: usize, value: u32) void {
        if (self.is_simulated) return;
        const reg_ptr: *volatile u32 = @ptrFromInt(self.bar0_base + offset);
        reg_ptr.* = value;
    }

    /// Ring Doorbell register for SQ/CQ
    pub fn ringDoorbell(self: *NvmeDriver, qid: u16, is_cq: bool, new_index: u16) void {
        const offset = getDoorbellOffset(qid, is_cq, 0);
        // Under x86 TSO, hardware orders WB DRAM stores before UC MMIO stores, but LLVM
        // can legally reorder plain memory stores past a volatile store without a compiler barrier.
        // For Submission Queue doorbells (!is_cq), prevent LLVM from sinking SQE stores past MMIO:
        if (!is_cq) {
            asm volatile ("" ::: .{ .memory = true });
        }
        self.writeReg32(offset, new_index);
    }

    /// Submit an Admin command and wait for completion
    pub fn submitAdminCommand(self: *NvmeDriver, sqe: NvmeSqe) !NvmeCqe {
        const cur_slot = self.admin_sq_tail;
        self.admin_sq[cur_slot] = sqe;

        self.admin_sq_tail = (self.admin_sq_tail + 1) % @as(u16, @intCast(self.admin_sq.len));
        self.ringDoorbell(0, false, self.admin_sq_tail);

        if (self.is_simulated) {
            // Emulate immediate hardware completion
            const cqe = NvmeCqe{
                .result = 0,
                .sq_head = self.admin_sq_tail,
                .sq_id = 0,
                .cid = sqe.cid,
                .status = @as(u16, self.admin_phase), // status code = 0 (Success), phase bit = active
            };
            self.admin_cq[self.admin_cq_head] = cqe;
            self.admin_cq_head = (self.admin_cq_head + 1) % @as(u16, @intCast(self.admin_cq.len));
            return cqe;
        }

        // Live hardware polling loop
        var timeout: usize = 1_000_000;
        while (timeout > 0) : (timeout -= 1) {
            const cqe = self.admin_cq[self.admin_cq_head];
            if (cqe.getPhase() == self.admin_phase) {
                // Compiler barrier: prevent LLVM from caching stale CQE fields before hardware phase update
                asm volatile ("" ::: .{ .memory = true });
                self.admin_cq_head = (self.admin_cq_head + 1) % @as(u16, @intCast(self.admin_cq.len));
                if (self.admin_cq_head == 0) {
                    self.admin_phase ^= 1;
                }
                self.ringDoorbell(0, true, self.admin_cq_head);
                if (!cqe.isSuccess()) return error.NvmeCommandFailed;
                return cqe;
            }
        }
        return error.NvmeTimeout;
    }

    /// Write single 512-byte sector to storage
    pub fn writeSector(self: *NvmeDriver, nsid: u32, lba: u64, data: []const u8) !void {
        if (data.len < SECTOR_SIZE) return error.BufferTooSmall;

        if (self.is_simulated and self.simulated_disk != null) {
            const byte_offset = lba * SECTOR_SIZE;
            if (byte_offset + SECTOR_SIZE <= self.simulated_disk.?.len) {
                @memcpy(self.simulated_disk.?[byte_offset .. byte_offset + SECTOR_SIZE], data[0..SECTOR_SIZE]);
                return;
            } else {
                return error.LbaOutOfBounds;
            }
        }

        const cid = self.nextCid();
        const prp1 = @intFromPtr(data.ptr);
        const sqe = NvmeSqe.makeWrite(cid, nsid, lba, 1, prp1);

        const cur_slot = self.io_sq_tail;
        self.io_sq[cur_slot] = sqe;
        self.io_sq_tail = (self.io_sq_tail + 1) % @as(u16, @intCast(self.io_sq.len));
        self.ringDoorbell(1, false, self.io_sq_tail);

        // Poll for completion
        var timeout: usize = 1_000_000;
        while (timeout > 0) : (timeout -= 1) {
            const cqe = self.io_cq[self.io_cq_head];
            if (cqe.getPhase() == self.io_phase) {
                // Compiler barrier: prevent LLVM from caching stale CQE fields before hardware phase update
                asm volatile ("" ::: .{ .memory = true });
                self.io_cq_head = (self.io_cq_head + 1) % @as(u16, @intCast(self.io_cq.len));
                if (self.io_cq_head == 0) self.io_phase ^= 1;
                self.ringDoorbell(1, true, self.io_cq_head);
                if (!cqe.isSuccess()) return error.NvmeWriteFailed;
                return;
            }
        }
        return error.NvmeTimeout;
    }

    /// Read single 512-byte sector from storage
    pub fn readSector(self: *NvmeDriver, nsid: u32, lba: u64, buf: []u8) !void {
        if (buf.len < SECTOR_SIZE) return error.BufferTooSmall;

        if (self.is_simulated and self.simulated_disk != null) {
            const byte_offset = lba * SECTOR_SIZE;
            if (byte_offset + SECTOR_SIZE <= self.simulated_disk.?.len) {
                @memcpy(buf[0..SECTOR_SIZE], self.simulated_disk.?[byte_offset .. byte_offset + SECTOR_SIZE]);
                return;
            } else {
                return error.LbaOutOfBounds;
            }
        }

        const cid = self.nextCid();
        const prp1 = @intFromPtr(buf.ptr);
        const sqe = NvmeSqe.makeRead(cid, nsid, lba, 1, prp1);

        const cur_slot = self.io_sq_tail;
        self.io_sq[cur_slot] = sqe;
        self.io_sq_tail = (self.io_sq_tail + 1) % @as(u16, @intCast(self.io_sq.len));
        self.ringDoorbell(1, false, self.io_sq_tail);

        var timeout: usize = 1_000_000;
        while (timeout > 0) : (timeout -= 1) {
            const cqe = self.io_cq[self.io_cq_head];
            if (cqe.getPhase() == self.io_phase) {
                // Compiler barrier: prevent LLVM from caching stale CQE fields before hardware phase update
                asm volatile ("" ::: .{ .memory = true });
                self.io_cq_head = (self.io_cq_head + 1) % @as(u16, @intCast(self.io_cq.len));
                if (self.io_cq_head == 0) self.io_phase ^= 1;
                self.ringDoorbell(1, true, self.io_cq_head);
                if (!cqe.isSuccess()) return error.NvmeReadFailed;
                return;
            }
        }
        return error.NvmeTimeout;
    }

    fn nextCid(self: *NvmeDriver) u16 {
        const id = self.cid_counter;
        self.cid_counter = (self.cid_counter +% 1) | 1;
        return id;
    }

    /// Register NVMe controller and namespace as live inodes in Kaos-BFS
    pub fn registerInBfs(self: *const NvmeDriver, bfs: *bfs_mod.KaosBfs) !void {
        _ = try bfs.createDirectory("/kos/dev", "nvme");

        try bfs.createIndex("class");
        try bfs.createIndex("subclass");
        try bfs.createIndex("capacity_gb");
        try bfs.createIndex("nsid");

        // 1. Controller Inode (/kos/dev/nvme/0)
        const ctrl_inode = try bfs.createFile("/kos/dev/nvme", "0", "NVMe Host Controller");
        try bfs.setAttribute(ctrl_inode.id, "class", bfs_types.AttrValue.makeString("storage"));
        try bfs.setAttribute(ctrl_inode.id, "subclass", bfs_types.AttrValue.makeString("nvme_controller"));
        try bfs.setAttribute(ctrl_inode.id, "model", bfs_types.AttrValue.makeString(self.controller_info.getModelString()));
        try bfs.setAttribute(ctrl_inode.id, "serial", bfs_types.AttrValue.makeString(self.controller_info.getSerialString()));
        try bfs.setAttribute(ctrl_inode.id, "bar0", .{ .Int = self.bar0_base });
        try bfs.setAttribute(ctrl_inode.id, "max_queues", .{ .Int = self.controller_info.max_queue_entries });

        // 2. Namespace 1 Block Inode (/kos/dev/nvme/0n1)
        const ns_inode = try bfs.createFile("/kos/dev/nvme", "0n1", "NVMe Namespace Block Device");
        try bfs.setAttribute(ns_inode.id, "class", bfs_types.AttrValue.makeString("storage_block"));
        try bfs.setAttribute(ns_inode.id, "subclass", bfs_types.AttrValue.makeString("nvme_namespace"));
        try bfs.setAttribute(ns_inode.id, "nsid", .{ .Int = self.namespace_info.nsid });
        try bfs.setAttribute(ns_inode.id, "lba_size", .{ .Int = self.namespace_info.lba_size });
        try bfs.setAttribute(ns_inode.id, "total_lba", .{ .Int = self.namespace_info.total_lba });
        try bfs.setAttribute(ns_inode.id, "capacity_gb", .{ .Int = self.namespace_info.getCapacityGb() });
    }
};
