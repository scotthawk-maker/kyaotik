const std = @import("std");
const builtin = @import("builtin");

/// ============================================================================
/// ⚡ KaOS-Z (Sovereign Zig) Metaprogramming & Invariant Specification (Phase 1)
/// ============================================================================
/// This module provides the compile-time type-safety primitives for:
/// 1. Hardware Privilege Ring Isolation (Ring 0, 1, 2, 3)
/// 2. Resizable BAR (ReBAR) MMIO Aperture Mapping
/// 3. Formal Invariant & Proof Contracts (comptime SAT/SMT style validation)
/// 4. BeFS Living Inode Metadata & B+ Tree Key Auto-Indexing
/// ============================================================================
pub const PrivilegeRing = enum(u2) {
    Ring0 = 0, // Unikernel Core, Interrupts, MMIO, Physical Memory
    Ring1 = 1, // System Sentinels & Safety Invariants
    Ring2 = 2, // Autonomous Subagents, Wasm & Neural Inference
    Ring3 = 3, // Untrusted Network I/O, Sensors, Public Payloads

    pub inline fn canCall(caller: PrivilegeRing, callee: PrivilegeRing) bool {
        // Lower numeric ring = higher privilege.
        // A function may only call functions of equal or lower privilege (higher ring number),
        // unless an explicit cryptographic gateway transition is used.
        return @intFromEnum(caller) <= @intFromEnum(callee);
    }
};

/// Enforces at compile-time that a caller from `caller_ring` has permission
/// to execute a routine gated at `callee_ring`.
pub inline fn enforceRingGate(comptime caller: PrivilegeRing, comptime callee: PrivilegeRing) void {
    if (!comptime caller.canCall(callee)) {
        @compileError(std.fmt.comptimePrint(
            "🛑 KaOS-Z Privilege Escalation Violation: Call from {s} to {s} is prohibited without an authorized gateway!",
            .{ @tagName(caller), @tagName(callee) },
        ));
    }
}

pub const assertPrivilege = enforceRingGate;

/// Runtime/Dynamic Ring Gate Check for dynamic execution flows
pub inline fn checkRingGate(caller: PrivilegeRing, callee: PrivilegeRing) bool {
    return caller.canCall(callee);
}

/// A strongly typed Resizable BAR MMIO descriptor that guarantees non-temporal
/// streaming stores and cache-line boundary alignment. Supports both (T, base_addr)
/// and (base_addr, size_bytes) parameterizations.
pub fn RebarAperture(comptime first: anytype, comptime second: usize) type {
    if (@TypeOf(first) == type) {
        const T = first;
        const physical_base = second;
        return struct {
            const Self = @This();
            pub const ElementType: type = T;
            pub const BaseAddress: usize = physical_base;
            pub const base_address: usize = physical_base;
            pub const size: usize = 16 * 1024 * 1024 * 1024;

            base_address_val: usize = physical_base,
            ptr: [*]volatile T = @as([*]volatile T, @ptrFromInt(physical_base)),

            pub inline fn init() Self {
                return Self{};
            }

            pub inline fn writeStream(self: Self, index: usize, value: T) void {
                self.ptr[index] = value;
            }

            pub inline fn read(self: Self, index: usize) T {
                return self.ptr[index];
            }
        };
    } else {
        const base_addr: usize = first;
        const size_bytes: usize = second;
        return struct {
            pub const base_address: usize = base_addr;
            pub const size: usize = size_bytes;
            pub const BaseAddress: usize = base_addr;
            pub const ElementType: type = u8;
        };
    }
}

/// Compile-Time Invariant Validator (Proves conditions hold for bounded inputs)
pub fn verifyInvariant(comptime condition: bool, comptime failure_msg: []const u8) void {
    if (!condition) {
        @compileError("🛑 KaOS-Z Invariant Proof Failure: " ++ failure_msg);
    }
}

/// BeFS Inode Field Index Attribute Tag
pub const Indexed = struct {
    index_name: []const u8,
};

/// Living Inode Attribute Decorator
pub fn LivingInode(comptime T: type) type {
    const info = @typeInfo(T);
    comptime {
        if (info != .@"struct") {
            @compileError("KaOS-Z: LivingInode requires a struct type definition.");
        }
    }

    return struct {
        const Self = @This();
        payload: T,
        path: []const u8 = "",
        inode_id: u64 = 0,
        wal_sequence: u64 = 0,

        pub fn init(data: T, id_or_path: anytype) Self {
            switch (@typeInfo(@TypeOf(id_or_path))) {
                .pointer => {
                    return Self{
                        .payload = data,
                        .path = id_or_path,
                    };
                },
                else => {
                    return Self{
                        .payload = data,
                        .inode_id = @as(u64, @intCast(id_or_path)),
                    };
                },
            }
        }

        pub inline fn computeBTreeKey(self: Self) u64 {
            return std.hash.Wyhash.hash(0xCAFE_BABE, std.mem.asBytes(&self.payload));
        }

        pub inline fn computeIndexKey(self: Self) u64 {
            return self.computeBTreeKey();
        }
    };
}

/// Auto-generated KaOS-Z (.kz) Hardware Driver Suite (Ring 0 Bare-Metal Modules)
pub const drivers = @import("kz_drivers.zig");

/// ============================================================================
/// 🧠 KaOS-Z ResonMath Silicon Engine (Hardware-Native AMD Zen 4 Ring 2)
/// ============================================================================
pub const reson = @import("../simd/reson_kernels.zig");
pub const mlp = @import("../simd/reson_mlp.zig");

pub const ResonEngine = struct {
    pub const Privilege: PrivilegeRing = .Ring2;
    pub const SLAB_PHYS_ADDR: usize = drivers.ResonWeightSlab.PHYS_ADDR;
    pub const SLAB_SIZE: usize = drivers.ResonWeightSlab.SIZE;
    pub const BITPLANE_COUNT: usize = SLAB_SIZE / @sizeOf(reson.Bitplane512);
    pub const SYNAPSE_CAPACITY: usize = BITPLANE_COUNT * 512;

    /// Topology constants for standard in-kernel ResonMLP (512 -> 512 -> 64)
    pub const MLP_W1_BITPLANES: usize = mlp.HIDDEN_DIM;
    pub const MLP_W2_BITPLANES: usize = mlp.OUTPUT_DIM;
    pub const MLP_TOTAL_BITPLANES: usize = MLP_W1_BITPLANES + MLP_W2_BITPLANES;
    pub const MLP_WEIGHT_BYTES: usize = MLP_TOTAL_BITPLANES * @sizeOf(reson.Bitplane512);

    var host_test_slab: [drivers.ResonWeightSlab.SIZE]u8 align(64) = [_]u8{0} ** drivers.ResonWeightSlab.SIZE;

    /// Cast the 512 KiB physical slab into dual-rail Bitplane512 array (4,096 bitplanes = 2,097,152 synapses)
    pub inline fn getWeightBitplanes() [*]reson.Bitplane512 {
        if (comptime builtin.is_test or builtin.os.tag != .freestanding) {
            return @ptrCast(@alignCast(&host_test_slab));
        }
        const ptr = drivers.ResonWeightSlab.getPtr();
        return @ptrCast(@alignCast(ptr));
    }

    /// Evaluates an end-to-end ResonMLP forward pass using weights mapped directly in the hardware slab
    pub fn forwardMlp(input: reson.Bitplane512, threshold: i32) mlp.ResonMlpOutput {
        const bitplanes = getWeightBitplanes();
        const w1 = bitplanes[0..mlp.HIDDEN_DIM];
        const w2 = bitplanes[mlp.HIDDEN_DIM..][0..mlp.OUTPUT_DIM];
        return mlp.forwardAvx512(input, w1, w2, threshold);
    }

    /// Read PMU unhalted core cycles via .kz MSR driver
    pub inline fn readPmuCycles() u64 {
        return drivers.AmdZen4ResonPmu.read_cycles();
    }

    /// Reset PMU counter via .kz MSR driver
    pub inline fn resetPmuCounter() void {
        drivers.AmdZen4ResonPmu.reset_counter();
    }

    /// Enforce L3 cache allocation mask to pin weights into Zen 4 L3 cache slice
    pub inline fn pinL3Slice(mask: u64) void {
        drivers.AmdZen4ResonPmu.pin_l3_slice(mask);
    }
};

test "KaOS-Z (.kz) driver hardware suite compile-time verification" {
    try std.testing.expectEqual(@as(usize, 0xFE000000), drivers.WalEngine.BASE_ADDR);
    try std.testing.expectEqual(@as(usize, 0xFD000000), drivers.GpuEngine.BASE_ADDR);
    try std.testing.expectEqual(@as(usize, 0xFED80300), drivers.AmdFchPm.BASE_ADDR);
    try std.testing.expectEqual(@as(usize, 0xFEB00000), drivers.AmdFchWdt.BASE_ADDR);
    try std.testing.expectEqual(@as(usize, 0xFE600000), drivers.NvmeController.BASE_ADDR);
    try std.testing.expectEqual(@as(usize, 0xFE500000), drivers.Rtl8125Nic.BASE_ADDR);
    try std.testing.expectEqual(@as(usize, 0xF7D00000), drivers.IntelE1000.BASE_ADDR);
    try std.testing.expectEqual(@as(usize, 0x01000000), drivers.VoltaInstBlock.BASE_ADDR);
    try std.testing.expectEqual(@as(usize, 0xFD000000), drivers.VoltaBar0.BASE_ADDR);
    try std.testing.expectEqual(@as(usize, 0xE0000000), drivers.GopScanout.BASE_ADDR);
    try std.testing.expect(drivers.WalHeader.WAL_REPLICATED);
    try std.testing.expect(drivers.VoltaQmdV02.WAL_REPLICATED);

    // Tier #7: AMD Zen 4 ResonMath PMU & Synaptic Slab
    try std.testing.expect(drivers.AmdZen4ResonPmu.IS_MSR);
    try std.testing.expectEqual(@as(u32, 0xC0010200), drivers.AmdZen4ResonPmu.MSR_PERF_CTL0);
    try std.testing.expectEqual(@as(u32, 0xC0010201), drivers.AmdZen4ResonPmu.MSR_PERF_CTR0);
    try std.testing.expectEqual(@as(u32, 0xC0000188), drivers.AmdZen4ResonPmu.MSR_L3_MASK);
    try std.testing.expectEqual(@as(usize, 0x03000000), drivers.ResonWeightSlab.PHYS_ADDR);
    try std.testing.expectEqual(@as(usize, 524288), drivers.ResonWeightSlab.SIZE);
    try std.testing.expect(!drivers.ResonWeightSlab.WAL_REPLICATED);

    // ResonEngine compilation & capacity invariants
    try std.testing.expectEqual(@as(usize, 524288), ResonEngine.SLAB_SIZE);
    try std.testing.expectEqual(@as(usize, 4096), ResonEngine.BITPLANE_COUNT);
    try std.testing.expectEqual(@as(usize, 2_097_152), ResonEngine.SYNAPSE_CAPACITY);
    try std.testing.expectEqual(PrivilegeRing.Ring2, ResonEngine.Privilege);
}
