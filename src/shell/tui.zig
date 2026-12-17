const std = @import("std");
const engine_mod = @import("../chain/engine.zig");
const attractor_mod = @import("../kernel/strange_attractor.zig");
const types = @import("../chain/types.zig");

pub const GRID_ROWS: usize = 15;
pub const GRID_COLS: usize = 41;
pub const ORBIT_HISTORY_CAP: usize = 64;

/// Maps Q16.16 attractor coordinates to 2D ASCII phase-space grid
pub const PhaseSpaceCanvas = struct {
    grid: [GRID_ROWS][GRID_COLS]u8,

    pub fn init() PhaseSpaceCanvas {
        var c: PhaseSpaceCanvas = undefined;
        c.clear();
        return c;
    }

    pub fn clear(self: *PhaseSpaceCanvas) void {
        for (0..GRID_ROWS) |r| {
            for (0..GRID_COLS) |col| {
                if (r == GRID_ROWS / 2 and col == GRID_COLS / 2) {
                    self.grid[r][col] = '+'; // Origin
                } else if (r == GRID_ROWS / 2) {
                    self.grid[r][col] = '-'; // X axis
                } else if (col == GRID_COLS / 2) {
                    self.grid[r][col] = '|'; // Y axis
                } else {
                    self.grid[r][col] = ' ';
                }
            }
        }
    }

    /// Projects Q16.16 (x, y) into (col, row) coordinates
    pub fn project(x: i64, y: i64) struct { row: usize, col: usize } {
        // Attractor coordinate envelope: roughly [-165000, +165000]
        const min_val: i64 = -165000;
        const max_val: i64 = 165000;
        const range: i64 = max_val - min_val;

        const clamped_x = std.math.clamp(x, min_val, max_val);
        const clamped_y = std.math.clamp(y, min_val, max_val);

        const col_i = @divTrunc((clamped_x - min_val) * @as(i64, @intCast(GRID_COLS - 1)), range);
        // Invert Y so positive Y is towards top of screen
        const row_i = @divTrunc((max_val - clamped_y) * @as(i64, @intCast(GRID_ROWS - 1)), range);

        const col = @as(usize, @intCast(std.math.clamp(col_i, 0, @as(i64, @intCast(GRID_COLS - 1)))));
        const row = @as(usize, @intCast(std.math.clamp(row_i, 0, @as(i64, @intCast(GRID_ROWS - 1)))));

        return .{ .row = row, .col = col };
    }

    pub fn plot(self: *PhaseSpaceCanvas, x: i64, y: i64, ch: u8) void {
        const pt = project(x, y);
        self.grid[pt.row][pt.col] = ch;
    }

    /// Renders live attractor trajectory including recent historical trail
    pub fn plotAttractor(self: *PhaseSpaceCanvas, attractor: *const attractor_mod.StrangeAttractor) void {
        self.clear();

        // Sample shadow orbit points for trajectory trail
        var shadow = attractor.*;
        var trail_x: [ORBIT_HISTORY_CAP]i64 = undefined;
        var trail_y: [ORBIT_HISTORY_CAP]i64 = undefined;

        for (0..ORBIT_HISTORY_CAP) |i| {
            trail_x[i] = shadow.x;
            trail_y[i] = shadow.y;
            _ = shadow.step();
        }

        // Plot older trail points with faint dots
        for (0..ORBIT_HISTORY_CAP) |i| {
            const ch: u8 = if (i < ORBIT_HISTORY_CAP / 2) '.' else '*';
            self.plot(trail_x[i], trail_y[i], ch);
        }

        // Plot live current attractor head position prominently
        self.plot(attractor.x, attractor.y, '@');
    }
};

/// Renders complete split-screen dashboard to standard debug / serial stream
pub fn renderDashboard(engine: *engine_mod.ConsensusEngine) void {
    var canvas = PhaseSpaceCanvas.init();
    canvas.plotAttractor(&engine.attractor);

    const root = engine.active_state.state_root;
    const root_hex = std.fmt.bytesToHex(root, .lower);
    const blk_hex = std.fmt.bytesToHex(engine.latest_block_hash, .lower);
    var att_copy = engine.attractor;
    const delay_ms = att_copy.getChaoticDelayMs();
    var vrf_buf: [32]u8 = undefined;
    const vrf = att_copy.harvestEntropy();
    @memcpy(&vrf_buf, &vrf);
    const vrf_hex = std.fmt.bytesToHex(vrf_buf, .lower);

    std.debug.print("\n", .{});
    std.debug.print("╔══════════════════════════════════════════════╦═══════════════════════════════════════════╗\n", .{});
    std.debug.print("║  🌪️ CLIFFORD ATTRACTOR PHASE SPACE (Q16.16)   ║  📊 KYAOTIK OS REAL-TIME TELEMETRY           ║\n", .{});
    std.debug.print("╠══════════════════════════════════════════════╬═══════════════════════════════════════════╣\n", .{});

    for (0..GRID_ROWS) |r| {
        std.debug.print("║ {s} ║ ", .{canvas.grid[r]});
        switch (r) {
            0 => std.debug.print("• Epoch Height:    {d:<23} ║\n", .{engine.current_height}),
            1 => std.debug.print("• Chaotic Pacing:  {d}ms (Lyapunov slot)   ║\n", .{delay_ms}),
            2 => std.debug.print("• State Root:      0x{s}... ║\n", .{root_hex[0..16]}),
            3 => std.debug.print("• Latest Block:    0x{s}... ║\n", .{blk_hex[0..16]}),
            4 => std.debug.print("• VRF Beacon:      0x{s}... ║\n", .{vrf_hex[0..16]}),
            5 => std.debug.print("• Phase (X, Y):    X={d:<7} Y={d:<7} ║\n", .{ engine.attractor.x, engine.attractor.y }),
            6 => std.debug.print("• Attractor Steps: {d:<23} ║\n", .{engine.attractor.step_count}),
            7 => std.debug.print("• BFS State Dir:   {d} account inodes       ║\n", .{engine.accounts.count()}),
            8 => std.debug.print("• Mempool Queue:   {d} pending txs          ║\n", .{engine.mempool.count()}),
            9 => std.debug.print("• Agent Protocol:  KAAWP v1 (UDP :1337)    ║\n", .{}),
            10 => std.debug.print("• Active Sessions: {d} registered           ║\n", .{engine.session_trackers.count()}),
            11 => std.debug.print("• SMT Memory Slab: {d} nodes allocated      ║\n", .{engine.smt_slab.nodes.items.len}),
            12 => std.debug.print("• Heap Protection: 8MB Static BSS Heap     ║\n", .{}),
            13 => std.debug.print("• Legend: [@]=Live Head [*]=Orbit [.]=Trail║\n", .{}),
            14 => std.debug.print("• P2P Gossip Net:  UDP :1338 ({d} peers)   ║\n", .{engine.peer_table.getActiveCount()}),
            else => std.debug.print("                                           ║\n", .{}),
        }
    }

    std.debug.print("╚══════════════════════════════════════════════╩═══════════════════════════════════════════╝\n\n", .{});
}
