//! Kyaotik Multicore SMP Subsystem (UEFI MP Services Protocol)
//! Provides bare-metal multi-processor discovery and parallel execution for Intel Xeon E5.

const std = @import("std");
const uefi = std.os.uefi;

pub const PROCESSOR_AS_BSP_BIT: u32 = 0x00000001;
pub const PROCESSOR_ENABLED_BIT: u32 = 0x00000002;
pub const PROCESSOR_HEALTH_STATUS_BIT: u32 = 0x00000004;

pub const ProcessorLocation = extern struct {
    package: u32,
    core: u32,
    thread: u32,
};

pub const ProcessorLocation2 = extern struct {
    package: u32,
    module: u32,
    tile: u32,
    die: u32,
    core: u32,
    thread: u32,
};

pub const ExtendedProcessorInformation = extern struct {
    location2: ProcessorLocation2,
};

pub const ProcessorInfo = extern struct {
    processor_id: u64,
    status_flag: u32,
    location: ProcessorLocation,
    extended_information: ExtendedProcessorInformation,

    pub fn isBsp(self: *const ProcessorInfo) bool {
        return (self.status_flag & PROCESSOR_AS_BSP_BIT) != 0;
    }

    pub fn isEnabled(self: *const ProcessorInfo) bool {
        return (self.status_flag & PROCESSOR_ENABLED_BIT) != 0;
    }

    pub fn isHealthy(self: *const ProcessorInfo) bool {
        return (self.status_flag & PROCESSOR_HEALTH_STATUS_BIT) != 0;
    }
};

pub const MpServices = extern struct {
    pub const guid = uefi.Guid{
        // EFI_MP_SERVICES_PROTOCOL_GUID (PI spec, MdePkg Protocol/MpService.h). The previous
        // value was not a real GUID, so MP services were never found on any machine.
        .time_low = 0x3fdda605,
        .time_mid = 0xa76e,
        .time_high_and_version = 0x4f46,
        .clock_seq_high_and_reserved = 0xad,
        .clock_seq_low = 0x29,
        .node = [_]u8{ 0x12, 0xf4, 0x53, 0x1b, 0x3d, 0x08 },
    };

    _get_number_of_processors: *const fn (
        self: *const MpServices,
        number_of_processors: *usize,
        number_of_enabled_processors: *usize,
    ) callconv(.c) uefi.Status,

    _get_processor_info: *const fn (
        self: *const MpServices,
        processor_number: usize,
        processor_info_buffer: *ProcessorInfo,
    ) callconv(.c) uefi.Status,

    _startup_all_aps: *const fn (
        self: *const MpServices,
        procedure: *const fn (buffer: ?*anyopaque) callconv(.c) void,
        single_thread: u8,
        wait_event: ?uefi.Event,
        timeout_in_micro_seconds: usize,
        procedure_argument: ?*anyopaque,
        failed_cpu_list: ?*?*usize,
    ) callconv(.c) uefi.Status,

    _startup_this_ap: *const fn (
        self: *const MpServices,
        procedure: *const fn (buffer: ?*anyopaque) callconv(.c) void,
        processor_number: usize,
        wait_event: ?uefi.Event,
        timeout_in_micro_seconds: usize,
        procedure_argument: ?*anyopaque,
        finished: ?*u8,
    ) callconv(.c) uefi.Status,

    _switch_bsp: *const fn (
        self: *const MpServices,
        processor_number: usize,
        enable_old_bsp: u8,
    ) callconv(.c) uefi.Status,

    _enable_disable_ap: *const fn (
        self: *const MpServices,
        processor_number: usize,
        enable_ap: u8,
        health_flag: ?*u32,
    ) callconv(.c) uefi.Status,

    _who_am_i: *const fn (
        self: *const MpServices,
        processor_number: *usize,
    ) callconv(.c) uefi.Status,

    pub fn getProcessorsCount(self: *const MpServices) !struct { total: usize, enabled: usize } {
        var total: usize = 0;
        var enabled: usize = 0;
        const status = self._get_number_of_processors(self, &total, &enabled);
        if (status != .success) return error.UefiError;
        return .{ .total = total, .enabled = enabled };
    }

    pub fn getProcessorInfo(self: *const MpServices, index: usize) !ProcessorInfo {
        var info: ProcessorInfo = undefined;
        const status = self._get_processor_info(self, index, &info);
        if (status != .success) return error.UefiError;
        return info;
    }

    pub fn whoAmI(self: *const MpServices) !usize {
        var id: usize = 0;
        const status = self._who_am_i(self, &id);
        if (status != .success) return error.UefiError;
        return id;
    }

    pub fn startupAllAPs(
        self: *const MpServices,
        proc: *const fn (buffer: ?*anyopaque) callconv(.c) void,
        arg: ?*anyopaque,
        timeout_us: usize,
    ) !void {
        const status = self._startup_all_aps(self, proc, 0, null, timeout_us, arg, null);
        if (status != .success) return error.UefiError;
    }

    /// Non-blocking StartupAllAPs: passing a WaitEvent makes the call return as soon as the
    /// APs are dispatched, so the BSP can work in parallel. Completion must be tracked by the
    /// caller (the event is only signalled from the firmware timer and is not waited on).
    /// The event is created once and reused; it is never closed because the firmware may
    /// still signal it after the caller has observed completion.
    pub fn startupAllAPsNoWait(
        self: *const MpServices,
        proc: *const fn (buffer: ?*anyopaque) callconv(.c) void,
        arg: ?*anyopaque,
    ) !void {
        if (dispatch_event == null) {
            const bs = uefi.system_table.boot_services orelse return error.NoBootServices;
            dispatch_event = bs.createEvent(.{}, .{}) catch return error.UefiError;
        }
        // Per UEFI PI Spec: TimeoutInMicroSeconds = 0 means infinity for persistent AP pools.
        var status = self._startup_all_aps(self, proc, 0, dispatch_event, 0, arg, null);
        if (status == .invalid_parameter) {
            status = self._startup_all_aps(self, proc, 0, dispatch_event, 3_600_000_000, arg, null);
        }
        if (status != .success) return error.UefiError;
    }
};

var dispatch_event: ?uefi.Event = null;

/// True once every AP started by startupAllAPsNoWait has returned (or none was started).
pub fn apsDone() bool {
    const ev = dispatch_event orelse return true;
    const bs = uefi.system_table.boot_services orelse return true;
    return bs.checkEvent(ev) catch true;
}

pub const ProcessorDetail = struct {
    index: usize = 0,
    apic_id: u64 = 0,
    package: u32 = 0,
    core: u32 = 0,
    thread: u32 = 0,
    is_bsp: bool = false,
    enabled: bool = false,
};

pub const CpuTopology = struct {
    total_cpus: usize = 1,
    enabled_cpus: usize = 1,
    bsp_index: usize = 0,
    details: [32]ProcessorDetail = [_]ProcessorDetail{.{}} ** 32,

    pub fn getActiveCount(self: *const CpuTopology) usize {
        return if (self.enabled_cpus > 0) self.enabled_cpus else 1;
    }
};

pub fn detectTopology(mp: *const MpServices) CpuTopology {
    var topo = CpuTopology{};
    const counts = mp.getProcessorsCount() catch return topo;
    topo.total_cpus = counts.total;
    topo.enabled_cpus = counts.enabled;

    const limit = @min(counts.total, 32);
    for (0..limit) |i| {
        if (mp.getProcessorInfo(i)) |info| {
            topo.details[i] = .{
                .index = i,
                .apic_id = info.processor_id,
                .package = info.location.package,
                .core = info.location.core,
                .thread = info.location.thread,
                .is_bsp = info.isBsp(),
                .enabled = info.isEnabled(),
            };
            if (info.isBsp()) {
                topo.bsp_index = i;
            }
        } else |_| {}
    }
    return topo;
}

pub fn locate(bs: *uefi.tables.BootServices) ?*const MpServices {
    var handles: [*]uefi.Handle = undefined;
    var num_handles: usize = 0;
    if (bs._locateHandleBuffer(.by_protocol, &MpServices.guid, null, &num_handles, &handles) == .success) {
        defer _ = bs._freePool(@ptrCast(handles));
        for (0..num_handles) |i| {
            var mp_ptr: ?*const MpServices = null;
            if (bs._handleProtocol(handles[i], &MpServices.guid, @ptrCast(&mp_ptr)) == .success) {
                if (mp_ptr) |mp| return mp;
            }
        }
    }
    return bs.locateProtocol(MpServices, null) catch null;
}
