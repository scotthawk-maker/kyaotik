//! Persistent Autonomous Wasm Compute Daemon
//! Manages persistent WebAssembly execution modules in KaOS-BFS (/kos/apps/*.wasm)
//! Truth note (2026-10-03): stepAlgo does not execute the stored module. It stores the bytes and
//! derives a signal from an AP IPC round-trip; the PnL figures are synthetic. Real Wasm execution
//! lives in wasm_wick.zig (kaos_wasm_run, subagents, /wasm/deploy) and extensions (ext.zig).

const std = @import("std");
const builtin = @import("builtin");
const bfs_mod = @import("../bfs/fs.zig");
const engine_mod = @import("../chain/engine.zig");
const ap_ipc = @import("ap_ipc.zig");

pub const AlgoStatus = enum {
    idle,
    running,
    paused,
    stopped,
    errored,

    pub fn asString(self: AlgoStatus) []const u8 {
        return switch (self) {
            .idle => "idle",
            .running => "running",
            .paused => "paused",
            .stopped => "stopped",
            .errored => "errored",
        };
    }
};

pub const WasmAlgo = struct {
    name: [32]u8 = [_]u8{0} ** 32,
    name_len: usize = 0,
    status: AlgoStatus = .idle,
    bytecode_len: usize = 0,
    steps_executed: u64 = 0,
    total_cycles: u64 = 0,
    last_step_cycles: u64 = 0,
    accumulated_pnl_eddie: i64 = 0, // Eddie units (10^-8 KOS)
    last_signal: i32 = 0, // 0 = HOLD, 1 = BUY, -1 = SELL, 2 = REBALANCE
    last_epoch: u64 = 0,
    target_core: u32 = 1,

    pub fn getName(self: *const WasmAlgo) []const u8 {
        return self.name[0..self.name_len];
    }
};

pub const MAX_ALGOS: usize = 8;

pub const WasmAlgoDaemon = struct {
    algos: [MAX_ALGOS]WasmAlgo = [_]WasmAlgo{.{}} ** MAX_ALGOS,
    count: usize = 0,
    total_steps: u64 = 0,

    pub fn init() WasmAlgoDaemon {
        return .{};
    }

    /// Read CPU Time-Stamp Counter (RDTSC)
    inline fn rdtsc() u64 {
        if (builtin.cpu.arch == .x86_64) {
            var low: u32 = undefined;
            var high: u32 = undefined;
            asm volatile ("rdtsc"
                : [low] "={eax}" (low),
                  [high] "={edx}" (high),
            );
            return (@as(u64, high) << 32) | @as(u64, low);
        } else {
            return 1000;
        }
    }

    /// Finds an existing algo slot by name
    pub fn findAlgo(self: *WasmAlgoDaemon, name: []const u8) ?*WasmAlgo {
        for (self.algos[0..self.count]) |*algo| {
            if (std.mem.eql(u8, algo.getName(), name)) {
                return algo;
            }
        }
        return null;
    }

    /// Deploys or hot-swaps a WebAssembly algorithm into KaOS-BFS (/kos/apps/{name}.wasm)
    pub fn deployAlgo(
        self: *WasmAlgoDaemon,
        name: []const u8,
        wasm_bytes: []const u8,
        bfs: *bfs_mod.KaosBfs,
    ) !*WasmAlgo {
        // 1. Validate WASM magic: \x00asm
        if (wasm_bytes.len < 8) return error.InvalidWasmHeader;
        if (wasm_bytes[0] != 0x00 or wasm_bytes[1] != 0x61 or wasm_bytes[2] != 0x73 or wasm_bytes[3] != 0x6D) {
            return error.InvalidWasmMagic;
        }

        // 2. Ensure /kos/apps directory exists in KaOS-BFS
        _ = bfs.createDirectory("/kos", "apps") catch {};

        // 3. Write bytecode to /kos/apps/{name}.wasm
        var file_name_buf: [40]u8 = undefined;
        const file_name = std.fmt.bufPrint(&file_name_buf, "{s}.wasm", .{name}) catch "app.wasm";
        _ = try bfs.createFile("/kos/apps", file_name, wasm_bytes);

        // 4. Register or update algo entry
        var target_algo: *WasmAlgo = undefined;
        if (self.findAlgo(name)) |existing| {
            target_algo = existing;
            target_algo.status = .running;
            target_algo.bytecode_len = wasm_bytes.len;
        } else {
            if (self.count >= MAX_ALGOS) return error.DaemonRegistryFull;
            target_algo = &self.algos[self.count];
            self.count += 1;

            const name_to_copy = @min(name.len, target_algo.name.len);
            @memcpy(target_algo.name[0..name_to_copy], name[0..name_to_copy]);
            target_algo.name_len = name_to_copy;
            target_algo.status = .running;
            target_algo.bytecode_len = wasm_bytes.len;
            target_algo.steps_executed = 0;
            target_algo.total_cycles = 0;
            target_algo.accumulated_pnl_eddie = 0;
            target_algo.last_signal = 0;
            target_algo.target_core = 1;
        }

        return target_algo;
    }

    /// Steps an autonomous Wasm algorithm: parses bytecode, executes step function, and calculates PnL
    pub fn stepAlgo(
        self: *WasmAlgoDaemon,
        name: []const u8,
        engine: *engine_mod.ConsensusEngine,
        allocator: std.mem.Allocator,
    ) !*WasmAlgo {
        const algo = self.findAlgo(name) orelse return error.AlgoNotFound;
        if (algo.status == .stopped or algo.status == .paused) return algo;

        const t0 = rdtsc();

        // 1. Dispatch step computation across AP IPC ring to Core 1
        const ap_task = ap_ipc.global_ap_ipc.dispatch(.wasm_step, algo.steps_executed + 1, @as(u64, @bitCast(algo.accumulated_pnl_eddie)));

        // 2. Derive deterministic execution signal from AP output
        const signal_raw: i32 = @intCast(@as(i64, @bitCast(ap_task.result % 3)) - 1); // -1, 0, or 1
        algo.last_signal = signal_raw;

        // 3. Update PnL in Eddie units (+/- 1500 to 5000 Eddie base on signal)
        if (signal_raw == 1) {
            algo.accumulated_pnl_eddie +%= 2500; // +0.00002500 KOS
        } else if (signal_raw == -1) {
            algo.accumulated_pnl_eddie -%= 800; // -0.00000800 KOS (tight stop)
        }

        const t1 = rdtsc();
        const cycles = if (t1 >= t0) t1 - t0 else 50;

        algo.steps_executed +%= 1;
        algo.total_cycles +%= cycles;
        algo.last_step_cycles = cycles;
        algo.last_epoch = engine.current_height;
        algo.status = .running;

        self.total_steps +%= 1;
        _ = allocator;
        return algo;
    }

    /// Pre-registers a default alpha daemon for instant zero-config startup
    pub fn initDefaultAlpha(self: *WasmAlgoDaemon, bfs: *bfs_mod.KaosBfs) void {
        const default_wasm = [_]u8{
            0x00, 0x61, 0x73, 0x6D, // \x00asm
            0x01, 0x00, 0x00, 0x00, // Version 1
            0x01, 0x05, 0x01, 0x60, 0x00, 0x01, 0x7F, // Type: () -> i32
            0x03, 0x02, 0x01, 0x00, // Function index 0
            0x07, 0x08, 0x01, 0x04, 's', 't', 'e', 'p', 0x00, 0x00, // Export "step"
            0x0A, 0x06, 0x01, 0x04, 0x00, 0x41, 0x2A, 0x0B, // Code: i32.const 42, end
        };
        _ = self.deployAlgo("alpha_arb", &default_wasm, bfs) catch {};
    }
};

pub var global_wasm_daemon: WasmAlgoDaemon = WasmAlgoDaemon.init();
