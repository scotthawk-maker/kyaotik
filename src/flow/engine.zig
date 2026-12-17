const std = @import("std");
const build_options = @import("build_options");
const types = @import("types.zig");
const cron_mod = @import("cron.zig");
const dag = @import("dag.zig");
const parser = @import("parser.zig");
const tools_mod = @import("tools.zig");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");
const http_client_mod = @import("../kernel/http_client.zig");
const strange_attractor = @import("../kernel/strange_attractor.zig");
const cpuid = @import("../kernel/cpuid.zig");
const wasm_wick = if (build_options.wasm) @import("../kernel/wasm_wick.zig") else struct {};
const reese_mod = if (build_options.tier2) @import("../kernel/reese_lfm.zig") else struct {};
// Homelab model hosts (-Dhomelab). Public builds have no default: a flow agent must set its endpoint.
const lab_ollama = if (build_options.homelab) "http://10.10.1.212:11434/v1/chat/completions" else "";
const lab_liquid = if (build_options.homelab) "http://10.10.1.212:11438/v1/chat/completions" else "";

pub const MAX_SCHEDULED_FLOWS: usize = 48;

/// Monotonic microseconds from the TSC; falls back to the millisecond clock when the TSC rate is unknown.
fn monoUs() u64 {
    const hz = cpuid.CpuFeatures.tscHz();
    if (hz == 0) return cpuid.CpuFeatures.getMonotonicMs() * 1000;
    return @intCast(@as(u128, cpuid.CpuFeatures.rdtsc()) * 1_000_000 / hz);
}

pub var mock_agent_response: ?[]const u8 = null;

/// Renders a virtual /kos/sys view (thermal, cpu, ...) into `out` and returns its full length.
/// Bound by the HTTP server at boot; null in builds without it.
pub var sys_read_fn: ?*const fn (view: []const u8, out: []u8) ?usize = null;

pub const MockHttpResult = struct {
    status_code: u16,
    body: []const u8 = "",
};

pub var mock_http_fn: ?*const fn (
    method: []const u8,
    url: []const u8,
    headers: []const u8,
    body: []const u8,
) MockHttpResult = null;

var flow_http_rx_buf: [8192]u8 = undefined;
var flow_interp_param_buf: [512]u8 = undefined;
var flow_interp_hdr_buf: [512]u8 = undefined;
var flow_interp_body_buf: [4096]u8 = undefined;
var flow_wasm_out_copy: [4096]u8 = undefined;
var flow_wasm_emitted_buf: [16384]u8 = undefined;
var flow_wasm_scratch_buf: [1536 * 1024]u8 align(16) = undefined;
var flow_wasm_scratch_fba: std.heap.FixedBufferAllocator = undefined;

fn flowWasmScratch() std.mem.Allocator {
    flow_wasm_scratch_fba = std.heap.FixedBufferAllocator.init(&flow_wasm_scratch_buf);
    return flow_wasm_scratch_fba.allocator();
}

fn flowWasmHttpHook(method: []const u8, url: []const u8, body: []const u8, out: []u8) i32 {
    if (mock_http_fn) |mfn| {
        const mres = mfn(method, url, "", body);
        const n = @min(mres.body.len, out.len);
        if (n > 0) @memcpy(out[0..n], mres.body[0..n]);
        if (mres.status_code >= 200 and mres.status_code < 400) return @intCast(n);
        if (mres.status_code > 0) return -@as(i32, mres.status_code);
        return -1;
    }
    const fres = http_client_mod.fetchUrlWithHeaders(url, method, "", body, &flow_http_rx_buf);
    const n = @min(fres.body_len, out.len);
    if (n > 0) @memcpy(out[0..n], flow_http_rx_buf[0..n]);
    if (fres.status_code >= 200 and fres.status_code < 400) return @intCast(n);
    if (fres.status_code > 0) return -@as(i32, fres.status_code);
    return -1;
}

fn hasTokenBoundary(rest: []const u8, tok_len: usize) bool {
    if (tok_len >= rest.len) return true;
    const ch = rest[tok_len];
    return !(std.ascii.isAlphanumeric(ch) or ch == '_');
}

fn appendJsonEscaped(out_buf: []u8, cursor: *usize, raw: []const u8) !void {
    for (raw) |c| {
        switch (c) {
            '"' => {
                if (cursor.* + 2 > out_buf.len) return error.BufferTooSmall;
                out_buf[cursor.*] = '\\';
                out_buf[cursor.* + 1] = '"';
                cursor.* += 2;
            },
            '\\' => {
                if (cursor.* + 2 > out_buf.len) return error.BufferTooSmall;
                out_buf[cursor.*] = '\\';
                out_buf[cursor.* + 1] = '\\';
                cursor.* += 2;
            },
            '\n' => {
                if (cursor.* + 2 > out_buf.len) return error.BufferTooSmall;
                out_buf[cursor.*] = '\\';
                out_buf[cursor.* + 1] = 'n';
                cursor.* += 2;
            },
            '\r' => {
                if (cursor.* + 2 > out_buf.len) return error.BufferTooSmall;
                out_buf[cursor.*] = '\\';
                out_buf[cursor.* + 1] = 'r';
                cursor.* += 2;
            },
            '\t' => {
                if (cursor.* + 2 > out_buf.len) return error.BufferTooSmall;
                out_buf[cursor.*] = '\\';
                out_buf[cursor.* + 1] = 't';
                cursor.* += 2;
            },
            else => {
                if (c < 0x20) {
                    if (cursor.* + 6 > out_buf.len) return error.BufferTooSmall;
                    const s = std.fmt.bufPrint(out_buf[cursor.* .. cursor.* + 6], "\\u00{x:0>2}", .{c}) catch return error.BufferTooSmall;
                    cursor.* += s.len;
                } else {
                    if (cursor.* + 1 > out_buf.len) return error.BufferTooSmall;
                    out_buf[cursor.*] = c;
                    cursor.* += 1;
                }
            },
        }
    }
}

pub const ScheduledFlowEntry = struct {
    namespace_buf: [types.MAX_NAME_LEN]u8 = [_]u8{0} ** types.MAX_NAME_LEN,
    namespace_len: u8 = 0,
    id_buf: [types.MAX_NAME_LEN]u8 = [_]u8{0} ** types.MAX_NAME_LEN,
    id_len: u8 = 0,
    trigger: types.TriggerDef = .{},
    execution_count: u32 = 0,
    last_exec_status: types.ExecutionStatus = .created,

    pub fn getNamespace(self: *const ScheduledFlowEntry) []const u8 {
        return self.namespace_buf[0..self.namespace_len];
    }

    pub fn getId(self: *const ScheduledFlowEntry) []const u8 {
        return self.id_buf[0..self.id_len];
    }
};

pub const FlowEngine = struct {
    pub const MAX_EXECUTION_RETENTION: usize = 64;

    bfs: *bfs_mod.KaosBfs,
    allocator: std.mem.Allocator,
    next_exec_id: u64 = 1,
    scheduled_flows: [MAX_SCHEDULED_FLOWS]ScheduledFlowEntry = [_]ScheduledFlowEntry{.{}} ** MAX_SCHEDULED_FLOWS,
    scheduled_count: usize = 0,
    last_wall_unix_sec: u64 = 0,
    attractor: strange_attractor.StrangeAttractor = strange_attractor.StrangeAttractor.initFromSeed([_]u8{42} ** 32),

    pub fn init(allocator: std.mem.Allocator, bfs: *bfs_mod.KaosBfs) FlowEngine {
        var engine = FlowEngine{
            .allocator = allocator,
            .bfs = bfs,
            .attractor = strange_attractor.StrangeAttractor.initFromSeed([_]u8{42} ** 32),
        };
        engine.initStandardViews() catch {};
        engine.autoloadFlows();
        return engine;
    }

    pub fn initStandardViews(self: *FlowEngine) !void {
        // Ensure standard indices exist for queries
        _ = self.bfs.createIndex("flow_id") catch {};
        _ = self.bfs.createIndex("duration_us") catch {};
        _ = self.bfs.createIndex("trigger_type") catch {};
        _ = self.bfs.createIndex("phase_x") catch {};

        // Ensure directories exist
        _ = self.bfs.ensurePath("/flows") catch {};
        _ = self.bfs.ensurePath("/executions") catch {};
        _ = self.bfs.ensurePath("/kos/views") catch {};
        _ = self.bfs.ensurePath("/kos/secrets") catch {};

        // Pre-register smart folders for zero-overhead flow observability
        _ = self.bfs.createSmartFolder("/kos/views", "flow_running", "status == \"running\"") catch {};
        _ = self.bfs.createSmartFolder("/kos/views", "flow_failed", "status == \"failed\"") catch {};
        _ = self.bfs.createSmartFolder("/kos/views", "flow_success", "status == \"success\"") catch {};
        _ = self.bfs.createSmartFolder("/kos/views", "flow_chaotic", "trigger_type == \"chaotic\"") catch {};
        _ = self.bfs.createSmartFolder("/kos/views", "flow_cron", "trigger_type == \"cron\"") catch {};
    }

    /// Scans /flows on boot and restores active scheduled and chaotic flows into memory
    pub fn autoloadFlows(self: *FlowEngine) void {
        const flows_dir = self.bfs.lookup("/flows") orelse return;
        var ns_it = self.bfs.childIterator(flows_dir);
        while (ns_it.next()) |ns_inode| {
            if (ns_inode.node_type != .Directory) continue;
            var file_it = self.bfs.childIterator(ns_inode);
            while (file_it.next()) |file_inode| {
                if (file_inode.node_type != .File) continue;
                const flow = parser.FlowParser.parseJson(self.allocator, file_inode.getData()) catch continue;
                if (flow.trigger.trigger_type != .manual and flow.trigger.enabled and (flow.trigger.interval_ms > 0 or flow.trigger.trigger_type == .chaotic or flow.trigger.trigger_type == .cron)) {
                    self.trackScheduledFlow(&flow);
                }
            }
        }
        _ = self.reapExecutions(MAX_EXECUTION_RETENTION);
    }

    /// Reaps old completed execution files under /executions, keeping at most `max_keep` files
    fn isChaoticRecord(inode: anytype) bool {
        const val = inode.getAttribute("trigger_type");
        const kind = if (val) |*attr| attr.getString() else "";
        return std.mem.eql(u8, kind, "chaotic");
    }

    pub fn reapExecutions(self: *FlowEngine, max_keep: usize) usize {
        const dir = self.bfs.lookup("/executions") orelse return 0;
        if (dir.child_count <= max_keep) return 0;

        var to_reap = dir.child_count - max_keep;
        var reaped: usize = 0;
        // Chaotic flows fire several times a second. Reap them first while they hold more than half the
        // log, so cron, schedule and webhook history is not evicted by them.
        var chaotic: usize = 0;
        var cur = dir.first_child;
        while (cur != bfs_types.NIL) : (cur = self.bfs.store.inodes[cur].next_sibling) {
            if (isChaoticRecord(&self.bfs.store.inodes[cur])) chaotic += 1;
        }
        for ([_]bool{ true, false }) |chaotic_only| {
            cur = dir.first_child;
            while (cur != bfs_types.NIL and to_reap > 0) {
                const child = &self.bfs.store.inodes[cur];
                cur = child.next_sibling; // unlinking frees child; step first
                const status_val = child.getAttribute("status");
                const status = if (status_val) |*attr| attr.getString() else "";
                if (std.mem.eql(u8, status, "running")) continue;
                const is_chaotic = isChaoticRecord(child);
                if (chaotic_only and (!is_chaotic or chaotic <= max_keep / 2)) continue;
                var name_buf: [bfs_types.MAX_NAME_LEN]u8 = undefined;
                const name = name_buf[0..child.name_len];
                @memcpy(name, child.getName());
                self.bfs.unlinkFile("/executions", name) catch continue;
                if (is_chaotic) chaotic -= 1;
                to_reap -= 1;
                reaped += 1;
            }
        }
        return reaped;
    }

    /// Registers a flow from JSON, validates the DAG structure, and writes to KaOS-BFS at /flows/{namespace}/{id}.json
    pub fn registerFlow(self: *FlowEngine, json_bytes: []const u8) !types.FlowDef {
        const flow = try parser.FlowParser.parseJson(self.allocator, json_bytes);

        for ([_][]const u8{ flow.getNamespace(), flow.getId() }) |seg| {
            if (std.mem.indexOfAny(u8, seg, "/\\") != null or std.mem.indexOf(u8, seg, "..") != null) return error.InvalidFlowPath;
            for (seg) |ch| if (ch < 0x20 or ch == 0x7f) return error.InvalidFlowPath;
        }

        // Build target directory: /flows/{namespace}
        var dir_buf: [128]u8 = undefined;
        const dir_path = try std.fmt.bufPrint(&dir_buf, "/flows/{s}", .{flow.getNamespace()});
        _ = try self.bfs.ensurePath(dir_path);

        // File name: {id}.json
        var name_buf: [types.MAX_NAME_LEN + 8]u8 = undefined;
        const file_name = try std.fmt.bufPrint(&name_buf, "{s}.json", .{flow.getId()});

        // Write flow definition into BFS
        const inode = try self.bfs.createFile(dir_path, file_name, json_bytes);

        // Tag with typed attributes
        try self.bfs.setAttribute(inode.id, "flow_id", bfs_types.AttrValue.makeString(flow.getId()));
        try self.bfs.setAttribute(inode.id, "status", bfs_types.AttrValue.makeString("registered"));

        // If flow has an autonomous trigger or interval, track in scheduled flows
        if (flow.trigger.trigger_type != .manual and (flow.trigger.interval_ms > 0 or flow.trigger.trigger_type == .chaotic or flow.trigger.trigger_type == .cron)) {
            self.trackScheduledFlow(&flow);
        }

        return flow;
    }

    pub fn trackScheduledFlow(self: *FlowEngine, flow: *const types.FlowDef) void {
        const ns = flow.getNamespace();
        const fid = flow.getId();
        for (self.scheduled_flows[0..self.scheduled_count]) |*entry| {
            if (std.mem.eql(u8, entry.getNamespace(), ns) and std.mem.eql(u8, entry.getId(), fid)) {
                entry.trigger = flow.trigger;
                return;
            }
        }
        if (self.scheduled_count < MAX_SCHEDULED_FLOWS) {
            var entry = &self.scheduled_flows[self.scheduled_count];
            @memcpy(entry.namespace_buf[0..ns.len], ns);
            entry.namespace_len = @intCast(ns.len);
            @memcpy(entry.id_buf[0..fid.len], fid);
            entry.id_len = @intCast(fid.len);
            entry.trigger = flow.trigger;
            if (flow.trigger.trigger_type == .chaotic and entry.trigger.interval_ms == 0) {
                entry.trigger.interval_ms = self.attractor.getChaoticDelayMs();
            }
            entry.execution_count = 0;
            entry.last_exec_status = .created;
            self.scheduled_count += 1;
        }
    }

    pub fn findScheduledFlow(self: *FlowEngine, namespace: []const u8, flow_id: []const u8) ?*ScheduledFlowEntry {
        for (self.scheduled_flows[0..self.scheduled_count]) |*entry| {
            if (std.mem.eql(u8, entry.getNamespace(), namespace) and std.mem.eql(u8, entry.getId(), flow_id)) {
                return entry;
            }
        }
        return null;
    }

    pub fn pauseFlow(self: *FlowEngine, namespace: []const u8, flow_id: []const u8) !void {
        const entry = self.findScheduledFlow(namespace, flow_id) orelse return error.FlowNotScheduled;
        entry.trigger.enabled = false;
    }

    pub fn resumeFlow(self: *FlowEngine, namespace: []const u8, flow_id: []const u8, now_ms: u64) !void {
        const entry = self.findScheduledFlow(namespace, flow_id) orelse return error.FlowNotScheduled;
        entry.trigger.enabled = true;
        entry.trigger.next_trigger_ms = now_ms + entry.trigger.interval_ms;
    }

    pub fn deleteFlow(self: *FlowEngine, namespace: []const u8, flow_id: []const u8) !void {
        for ([_][]const u8{ namespace, flow_id }) |seg| {
            if (seg.len == 0 or std.mem.indexOfAny(u8, seg, "/\\") != null or std.mem.indexOf(u8, seg, "..") != null) return error.InvalidFlowPath;
            for (seg) |ch| if (ch < 0x20 or ch == 0x7f) return error.InvalidFlowPath;
        }

        var i: usize = 0;
        while (i < self.scheduled_count) {
            const entry = &self.scheduled_flows[i];
            if (std.mem.eql(u8, entry.getNamespace(), namespace) and std.mem.eql(u8, entry.getId(), flow_id)) {
                if (i + 1 < self.scheduled_count) {
                    var j = i;
                    while (j + 1 < self.scheduled_count) : (j += 1) {
                        self.scheduled_flows[j] = self.scheduled_flows[j + 1];
                    }
                }
                self.scheduled_count -= 1;
                break;
            }
            i += 1;
        }

        var dir_buf: [128]u8 = undefined;
        const dir_path = std.fmt.bufPrint(&dir_buf, "/flows/{s}", .{namespace}) catch return error.BufferTooSmall;
        var file_buf: [128]u8 = undefined;
        const file_name = std.fmt.bufPrint(&file_buf, "{s}.json", .{flow_id}) catch return error.BufferTooSmall;
        try self.bfs.unlinkFile(dir_path, file_name);
    }

    /// Autonomous scheduling tick (monotonic ms only; cron triggers require wall-clock `tickAtUnix`).
    pub fn tick(self: *FlowEngine, now_ms: u64) !u32 {
        return self.tickAtUnix(now_ms, 0);
    }

    /// Evaluates interval, chaotic, and 5-field calendar cron schedules (`now_unix_sec` in UTC seconds).
    pub fn tickAtUnix(self: *FlowEngine, now_ms: u64, now_unix_sec: u64) !u32 {
        if (now_unix_sec > 0) self.last_wall_unix_sec = now_unix_sec;
        var triggered: u32 = 0;
        for (self.scheduled_flows[0..self.scheduled_count]) |*entry| {
            if (!entry.trigger.enabled) continue;
            if (entry.trigger.trigger_type == .manual) continue;

            if (entry.trigger.trigger_type == .cron) {
                if (now_unix_sec < 1_700_000_000) continue;
                const cur_min = now_unix_sec / 60;
                if (entry.trigger.last_cron_minute == cur_min) continue;
                const spec = cron_mod.CronSpec.parse(entry.trigger.getCron()) catch continue;
                if (!spec.matchesUnix(now_unix_sec, entry.trigger.tz_offset_min)) continue;

                entry.trigger.last_cron_minute = cur_min;
                const flow = self.getFlow(entry.getNamespace(), entry.getId()) catch continue;
                var exec_id_buf: [32]u8 = undefined;
                const exec_id = std.fmt.bufPrint(&exec_id_buf, "exec_{d}", .{self.next_exec_id}) catch "exec_auto";
                self.next_exec_id += 1;

                const exec = self.executeFlow(&flow, exec_id, 0, now_ms) catch continue;
                entry.trigger.last_trigger_ms = now_ms;
                entry.trigger.trigger_count += 1;
                entry.execution_count += 1;
                entry.last_exec_status = exec.status;
                triggered += 1;
                continue;
            }

            if (entry.trigger.trigger_type == .schedule and entry.trigger.interval_ms == 0) continue;

            const is_chaotic = (entry.trigger.trigger_type == .chaotic);

            if (entry.trigger.next_trigger_ms == 0 or now_ms >= entry.trigger.next_trigger_ms) {
                const flow = self.getFlow(entry.getNamespace(), entry.getId()) catch continue;
                var exec_id_buf: [32]u8 = undefined;
                const exec_id = std.fmt.bufPrint(&exec_id_buf, "exec_{d}", .{self.next_exec_id}) catch "exec_auto";
                self.next_exec_id += 1;

                const exec = self.executeFlow(&flow, exec_id, 0, now_ms) catch continue;

                entry.trigger.last_trigger_ms = now_ms;

                if (is_chaotic) {
                    self.attractor.step();
                    const delay = self.attractor.getChaoticDelayMs();
                    entry.trigger.interval_ms = delay;
                    entry.trigger.next_trigger_ms = now_ms + delay;
                } else {
                    entry.trigger.next_trigger_ms = now_ms + entry.trigger.interval_ms;
                }

                entry.trigger.trigger_count += 1;
                entry.execution_count += 1;
                entry.last_exec_status = exec.status;
                triggered += 1;
            }
        }
        return triggered;
    }

    /// Loads and parses a flow definition from BFS at /flows/{namespace}/{id}.json
    pub fn getFlow(self: *FlowEngine, namespace: []const u8, flow_id: []const u8) !types.FlowDef {
        var path_buf: [256]u8 = undefined;
        const file_path = try std.fmt.bufPrint(&path_buf, "/flows/{s}/{s}.json", .{ namespace, flow_id });

        const inode = self.bfs.lookup(file_path) orelse return error.FlowNotFound;
        const data = inode.getData();

        return try parser.FlowParser.parseJson(self.allocator, data);
    }

    /// Executes a flow by resolving ready tasks in topological order, dispatching in-kernel workers,
    /// and updating BFS execution records and Smart Folder attributes.
    pub fn executeFlow(
        self: *FlowEngine,
        flow: *const types.FlowDef,
        exec_id: []const u8,
        epoch: u64,
        now_ms: u64,
    ) !types.Execution {
        return self.executeFlowWithInput(flow, exec_id, epoch, now_ms, "");
    }

    /// Executes a flow with an initial input payload bound to root tasks (e.g. from an inbound webhook).
    pub fn executeFlowWithInput(
        self: *FlowEngine,
        flow: *const types.FlowDef,
        exec_id: []const u8,
        epoch: u64,
        now_ms: u64,
        initial_input: []const u8,
    ) !types.Execution {
        var exec = try types.Execution.init(flow, exec_id, epoch, now_ms);
        exec.status = .running;

        // 1. Prune stale completed executions, then create /executions/{exec_id}.json
        _ = self.reapExecutions(MAX_EXECUTION_RETENTION - 1);
        var exec_name_buf: [types.MAX_NAME_LEN + 8]u8 = undefined;
        const exec_file_name = try std.fmt.bufPrint(&exec_name_buf, "{s}.json", .{exec_id});
        _ = try self.bfs.ensurePath("/executions");
        const exec_inode = try self.bfs.createFile("/executions", exec_file_name, "{\"status\":\"running\"}");

        // Tag initial "running" status -> immediately visible in /kos/views/flow_running
        try self.bfs.setAttribute(exec_inode.id, "flow_id", bfs_types.AttrValue.makeString(flow.getId()));
        try self.bfs.setAttribute(exec_inode.id, "status", bfs_types.AttrValue.makeString("running"));
        if (flow.trigger.trigger_type == .chaotic) {
            try self.bfs.setAttribute(exec_inode.id, "trigger_type", bfs_types.AttrValue.makeString("chaotic"));
            try self.bfs.setAttribute(exec_inode.id, "phase_x", .{ .Int = @as(u128, @bitCast(@as(i128, self.attractor.x))) });
            try self.bfs.setAttribute(exec_inode.id, "phase_y", .{ .Int = @as(u128, @bitCast(@as(i128, self.attractor.y))) });
        } else if (initial_input.len > 0) {
            try self.bfs.setAttribute(exec_inode.id, "trigger_type", bfs_types.AttrValue.makeString("webhook"));
        } else if (flow.trigger.trigger_type == .schedule) {
            try self.bfs.setAttribute(exec_inode.id, "trigger_type", bfs_types.AttrValue.makeString("schedule"));
        } else if (flow.trigger.trigger_type == .cron) {
            try self.bfs.setAttribute(exec_inode.id, "trigger_type", bfs_types.AttrValue.makeString("cron"));
        }

        var completed_mask: u32 = 0;
        var running_or_done_mask: u32 = 0;
        var completed_count: usize = 0;
        var has_failure: bool = false;
        var failed_task_idx: ?usize = null;

        const start_us = monoUs();

        // 2. Execution State Machine Loop
        while (completed_count < flow.task_count and !has_failure) {
            var ready_indices: [types.MAX_TASKS_PER_FLOW]usize = undefined;
            const ready_n = dag.DagValidator.getReadyTasks(flow, completed_mask, running_or_done_mask, &ready_indices);

            if (ready_n == 0) {
                // If tasks remain but none are ready, and we haven't failed, it's blocked or done
                break;
            }

            for (ready_indices[0..ready_n]) |task_idx| {
                const task = &flow.tasks[task_idx];
                const task_bit = @as(u32, 1) << @intCast(task_idx);
                running_or_done_mask |= task_bit;

                exec.task_runs[task_idx].status = .running;
                exec.task_runs[task_idx].start_ms = now_ms;

                // Resolve input payload from upstream dependencies or initial input
                var input_payload: []const u8 = "";
                if (task.dep_count > 0) {
                    if (task.getDependency(0)) |dep_id| {
                        if (flow.findTaskIndex(dep_id)) |dep_idx| {
                            if (exec.task_runs[dep_idx].status == .success) {
                                input_payload = exec.task_runs[dep_idx].getOutput();
                            }
                        }
                    }
                } else {
                    input_payload = initial_input;
                }

                // Dispatch task with bounded retry loop (1 .. retries + 1 attempts)
                const task_run = &exec.task_runs[task_idx];
                const max_attempts: usize = @as(usize, task.retries) + 1;
                var attempt: usize = 0;
                var succeeded = false;
                var final_bytes: u32 = 0;
                const task_start_us = monoUs();
                while (attempt < max_attempts) : (attempt += 1) {
                    task_run.attempts = @intCast(attempt + 1);
                    if (self.dispatchTask(task, input_payload, initial_input, task_run)) |output_bytes| {
                        succeeded = true;
                        final_bytes = output_bytes;
                        break;
                    } else |_| {}
                }
                if (succeeded) {
                    task_run.status = .success;
                    task_run.error_code = 0;
                    task_run.duration_us = monoUs() -| task_start_us;
                    task_run.output_bytes = final_bytes;
                    completed_mask |= task_bit;
                    completed_count += 1;
                } else {
                    task_run.status = .failed;
                    task_run.error_code = 1;
                    has_failure = true;
                    failed_task_idx = task_idx;
                    break;
                }
            }
        }

        // Mark remaining pending tasks as skipped if failure occurred
        if (has_failure) {
            exec.status = .failed;
            for (0..flow.task_count) |i| {
                if (exec.task_runs[i].status == .pending) {
                    exec.task_runs[i].status = .skipped;
                }
            }
            if (flow.notify_on_failure) {
                self.dispatchFailureNotification(flow, exec_id, failed_task_idx, &exec);
            }
        } else {
            exec.status = .success;
        }

        exec.duration_us = monoUs() -| start_us;

        for (exec.task_runs[0..flow.task_count]) |*run| {
            if (!run.truncated) continue;
            try self.bfs.setAttribute(exec_inode.id, "truncated", .{ .Int = 1 });
            break;
        }

        // Update final status attribute in BFS -> automatically re-indexes into smart folders
        const final_status_str = if (exec.status == .success) "success" else "failed";
        try self.bfs.setAttribute(exec_inode.id, "status", bfs_types.AttrValue.makeString(final_status_str));
        try self.bfs.setAttribute(exec_inode.id, "duration_us", .{ .Int = exec.duration_us });

        // Update execution file record with summary
        var exec_summary_buf: [256]u8 = undefined;
        const exec_summary = std.fmt.bufPrint(&exec_summary_buf,
            \\{{"id":{f},"flow_id":{f},"status":"{s}","tasks":{d},"duration_us":{d}}}
        , .{ std.json.fmt(exec_id, .{}), std.json.fmt(flow.getId(), .{}), final_status_str, flow.task_count, exec.duration_us }) catch "{\"status\":\"completed\"}";
        _ = self.bfs.createFile("/executions", exec_file_name, exec_summary) catch {};

        return exec;
    }

    fn dispatchFailureNotification(
        self: *FlowEngine,
        flow: *const types.FlowDef,
        exec_id: []const u8,
        failed_idx: ?usize,
        exec: *const types.Execution,
    ) void {
        const wh_inode = self.bfs.lookup("/kos/secrets/discord_webhook") orelse return;
        if (wh_inode.node_type != .File) return;
        const wh_url = std.mem.trimEnd(u8, wh_inode.getData(), "\r\n");
        if (wh_url.len == 0) return;

        var task_id: []const u8 = "unknown";
        var attempts: u8 = 1;
        var diag: []const u8 = "task failed";
        if (failed_idx) |idx| {
            task_id = exec.task_runs[idx].getId();
            attempts = exec.task_runs[idx].attempts;
            const out = exec.task_runs[idx].getOutput();
            if (out.len > 0) diag = out[0..@min(out.len, 160)];
        }

        var cursor: usize = 0;
        const head = std.fmt.bufPrint(
            &flow_interp_body_buf,
            "{{\"content\":\"⚠️ **KaOS-Flow Failed** | `{s}/{s}` (`{s}`) | task `{s}` failed after {d} attempt(s): ",
            .{ flow.getNamespace(), flow.getId(), exec_id, task_id, attempts },
        ) catch return;
        cursor = head.len;
        appendJsonEscaped(&flow_interp_body_buf, &cursor, diag) catch return;
        if (cursor + 2 > flow_interp_body_buf.len) return;
        flow_interp_body_buf[cursor] = '"';
        flow_interp_body_buf[cursor + 1] = '}';
        cursor += 2;

        const payload = flow_interp_body_buf[0..cursor];
        if (mock_http_fn) |mfn| {
            _ = mfn("POST", wh_url, "", payload);
        } else {
            _ = http_client_mod.fetchUrlWithHeaders(wh_url, "POST", "", payload, &flow_http_rx_buf);
        }
    }

    pub fn interpolateFlowString(
        self: *FlowEngine,
        raw: []const u8,
        prev_out: []const u8,
        initial_in: []const u8,
        out_buf: []u8,
    ) ![]const u8 {
        const eff_in = if (initial_in.len > 0) initial_in else prev_out;
        var cursor: usize = 0;
        var i: usize = 0;
        while (i < raw.len) {
            if (raw[i] != '$') {
                if (cursor >= out_buf.len) return error.BufferTooSmall;
                out_buf[cursor] = raw[i];
                cursor += 1;
                i += 1;
                continue;
            }

            const rest = raw[i..];
            if (std.mem.startsWith(u8, rest, "$SECRET:")) {
                var nlen: usize = 0;
                while (8 + nlen < rest.len) {
                    const ch = rest[8 + nlen];
                    if (std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-' or ch == '.') {
                        nlen += 1;
                    } else break;
                }
                const name = rest[8 .. 8 + nlen];
                if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) {
                    return error.InvalidSecretName;
                }
                if (8 + nlen < rest.len and (rest[8 + nlen] == '/' or rest[8 + nlen] == '\\')) {
                    return error.InvalidSecretName;
                }
                var sbuf: [128]u8 = undefined;
                const spath = std.fmt.bufPrint(&sbuf, "/kos/secrets/{s}", .{name}) catch return error.InvalidSecretName;
                const sinode = self.bfs.lookup(spath) orelse return error.SecretNotFound;
                if (sinode.node_type != .File) return error.SecretNotFound;
                const sval = std.mem.trimEnd(u8, sinode.getData(), "\r\n");
                if (cursor + sval.len > out_buf.len) return error.BufferTooSmall;
                @memcpy(out_buf[cursor .. cursor + sval.len], sval);
                cursor += sval.len;
                i += 8 + nlen;
            } else if (std.mem.startsWith(u8, rest, "$PREV_JSON") and hasTokenBoundary(rest, "$PREV_JSON".len)) {
                try appendJsonEscaped(out_buf, &cursor, prev_out);
                i += "$PREV_JSON".len;
            } else if (std.mem.startsWith(u8, rest, "$OUTPUT_JSON") and hasTokenBoundary(rest, "$OUTPUT_JSON".len)) {
                try appendJsonEscaped(out_buf, &cursor, prev_out);
                i += "$OUTPUT_JSON".len;
            } else if (std.mem.startsWith(u8, rest, "$INPUT_JSON") and hasTokenBoundary(rest, "$INPUT_JSON".len)) {
                try appendJsonEscaped(out_buf, &cursor, eff_in);
                i += "$INPUT_JSON".len;
            } else if (std.mem.startsWith(u8, rest, "$PREV") and hasTokenBoundary(rest, "$PREV".len)) {
                if (cursor + prev_out.len > out_buf.len) return error.BufferTooSmall;
                @memcpy(out_buf[cursor .. cursor + prev_out.len], prev_out);
                cursor += prev_out.len;
                i += "$PREV".len;
            } else if (std.mem.startsWith(u8, rest, "$OUTPUT") and hasTokenBoundary(rest, "$OUTPUT".len)) {
                if (cursor + prev_out.len > out_buf.len) return error.BufferTooSmall;
                @memcpy(out_buf[cursor .. cursor + prev_out.len], prev_out);
                cursor += prev_out.len;
                i += "$OUTPUT".len;
            } else if (std.mem.startsWith(u8, rest, "$INPUT") and hasTokenBoundary(rest, "$INPUT".len)) {
                if (cursor + eff_in.len > out_buf.len) return error.BufferTooSmall;
                @memcpy(out_buf[cursor .. cursor + eff_in.len], eff_in);
                cursor += eff_in.len;
                i += "$INPUT".len;
            } else {
                if (cursor >= out_buf.len) return error.BufferTooSmall;
                out_buf[cursor] = '$';
                cursor += 1;
                i += 1;
            }
        }
        return out_buf[0..cursor];
    }

    fn dispatchTask(
        self: *FlowEngine,
        task: *const types.TaskDef,
        input_payload: []const u8,
        initial_input: []const u8,
        task_run: *types.TaskRun,
    ) !u32 {
        switch (task.task_type) {
            .bfs_write => {
                const path = try self.interpolateFlowString(task.getParam(), input_payload, initial_input, &flow_interp_param_buf);
                if (path.len == 0) return error.EmptyPath;

                var dir_path: []const u8 = "/";
                var filename: []const u8 = path;
                if (std.mem.lastIndexOfScalar(u8, path, '/')) |last_slash| {
                    if (last_slash == 0) {
                        dir_path = "/";
                        filename = path[1..];
                    } else {
                        dir_path = path[0..last_slash];
                        filename = path[last_slash + 1 ..];
                    }
                }

                const content_to_write = if (task.getBody().len == 0)
                    input_payload
                else
                    try self.interpolateFlowString(task.getBody(), input_payload, initial_input, &flow_interp_body_buf);

                _ = try self.bfs.ensurePath(dir_path);
                _ = try self.bfs.createFile(dir_path, filename, content_to_write);
                task_run.setOutput(content_to_write);
                return @intCast(content_to_write.len);
            },
            .bfs_read => {
                const path = try self.interpolateFlowString(task.getParam(), input_payload, initial_input, &flow_interp_param_buf);
                const inode = self.bfs.lookup(path) orelse {
                    // /kos/sys views are generated on read and have no inode.
                    const sys_prefix = "/kos/sys/";
                    if (!std.mem.startsWith(u8, path, sys_prefix)) return error.FileNotFound;
                    const reader = sys_read_fn orelse return error.FileNotFound;
                    const n = reader(path[sys_prefix.len..], &flow_http_rx_buf) orelse return error.FileNotFound;
                    if (n > flow_http_rx_buf.len) return error.BufferTooSmall; // the reader copies nothing then
                    task_run.setOutput(flow_http_rx_buf[0..n]);
                    return task_run.output_bytes;
                };
                if (self.bfs.isWriteOnlySecret(inode)) return error.WriteOnlySecret;
                const data = inode.getData();
                task_run.setOutput(data);
                return @intCast(data.len);
            },
            .bfs_unlink => {
                const path = try self.interpolateFlowString(task.getParam(), input_payload, initial_input, &flow_interp_param_buf);
                var dir_path: []const u8 = "/";
                var filename: []const u8 = path;
                if (std.mem.lastIndexOfScalar(u8, path, '/')) |last_slash| {
                    if (last_slash == 0) {
                        dir_path = "/";
                        filename = path[1..];
                    } else {
                        dir_path = path[0..last_slash];
                        filename = path[last_slash + 1 ..];
                    }
                }
                try self.bfs.unlinkFile(dir_path, filename);
                return 0;
            },
            .delay_ms => {
                if (input_payload.len > 0) {
                    task_run.setOutput(input_payload);
                }
                return 0;
            },
            .ai_agent => {
                return self.executeAgentTask(task, input_payload, initial_input, task_run);
            },
            .wasm_run => {
                return self.executeWasmTask(task, input_payload, initial_input, task_run);
            },
            .http_get, .http_post, .http_put => {
                return self.executeHttpTask(task, input_payload, initial_input, task_run);
            },
        }
    }

    fn executeHttpTask(
        self: *FlowEngine,
        task: *const types.TaskDef,
        input_payload: []const u8,
        initial_input: []const u8,
        task_run: *types.TaskRun,
    ) !u32 {
        const url = try self.interpolateFlowString(task.getParam(), input_payload, initial_input, &flow_interp_param_buf);
        if (url.len == 0) return error.EmptyUrl;

        const method: []const u8 = switch (task.task_type) {
            .http_get => "GET",
            .http_post => "POST",
            .http_put => "PUT",
            else => return error.InvalidHttpMethod,
        };

        const raw_body = task.getBody();
        const req_body: []const u8 = if (task.task_type == .http_get)
            ""
        else if (raw_body.len == 0)
            input_payload
        else
            try self.interpolateFlowString(raw_body, input_payload, initial_input, &flow_interp_body_buf);

        const headers: []const u8 = if (task.getHeaders().len > 0) blk: {
            const h = try self.interpolateFlowString(task.getHeaders(), input_payload, initial_input, &flow_interp_hdr_buf);
            var it = std.mem.splitScalar(u8, h, '\n');
            while (it.next()) |raw_line| {
                const line = std.mem.trim(u8, raw_line, " \t\r");
                if (line.len == 0) continue;
                if (std.mem.indexOfScalar(u8, line, ':') == null or std.mem.indexOfScalar(u8, line, '\r') != null) {
                    return error.InvalidHeaderValue;
                }
            }
            break :blk h;
        } else "";

        var status_code: u16 = 0;
        var resp_body: []const u8 = "";
        if (mock_http_fn) |mfn| {
            const mres = mfn(method, url, headers, req_body);
            status_code = mres.status_code;
            resp_body = mres.body;
        } else {
            const fres = http_client_mod.fetchUrlWithHeaders(url, method, headers, req_body, &flow_http_rx_buf);
            status_code = fres.status_code;
            resp_body = flow_http_rx_buf[0..fres.body_len];
        }

        if (status_code < 200 or status_code >= 400) {
            if (resp_body.len > 0) {
                task_run.setOutput(resp_body);
            } else {
                var err_buf: [128]u8 = undefined;
                const msg = std.fmt.bufPrint(&err_buf, "HTTP {s} failed (status={d})", .{ method, status_code }) catch "HTTP failed";
                task_run.setOutput(msg);
            }
            return error.HttpRequestFailed;
        }

        task_run.setOutput(resp_body);
        return @intCast(task_run.output_len);
    }

    fn executeWasmTask(
        self: *FlowEngine,
        task: *const types.TaskDef,
        input_payload: []const u8,
        initial_input: []const u8,
        task_run: *types.TaskRun,
    ) !u32 {
        if (!build_options.wasm) {
            const body = if (task.getBody().len > 0) task.getBody() else input_payload;
            task_run.setOutput(body);
            return @intCast(body.len);
        }

        // 1. Resolve WASM bytecode from BFS path (param) or inline body
        var wasm_bytes: []const u8 = &.{};
        const path = task.getParam();
        if (path.len > 0) {
            if (self.bfs.lookup(path)) |inode| {
                if (self.bfs.isWriteOnlySecret(inode)) return error.WriteOnlySecret;
                wasm_bytes = inode.getData();
            } else {
                return error.FileNotFound;
            }
        } else if (task.getBody().len > 0 and !std.mem.eql(u8, task.getBody(), "$OUTPUT") and !std.mem.eql(u8, task.getBody(), "$PREV") and !std.mem.eql(u8, task.getBody(), "$INPUT")) {
            wasm_bytes = task.getBody();
        } else {
            return error.EmptyWasmPayload;
        }

        if (wasm_bytes.len == 0) return error.EmptyWasmPayload;

        // 2. Set up wasm_wick execution with flow-scoped capabilities (8 pages, HTTP/secret/wall-clock)
        var host_input = if (path.len > 0 and task.getBody().len > 0 and
            !std.mem.eql(u8, task.getBody(), "$OUTPUT") and
            !std.mem.eql(u8, task.getBody(), "$PREV") and
            !std.mem.eql(u8, task.getBody(), "$INPUT"))
            try self.interpolateFlowString(task.getBody(), input_payload, initial_input, &flow_interp_body_buf)
        else
            input_payload;
        if (std.mem.eql(u8, host_input, "$INPUT") or std.mem.eql(u8, host_input, "$PREV")) {
            host_input = "";
        }
        const wall_sec: i64 = if (self.last_wall_unix_sec > 0)
            @intCast(self.last_wall_unix_sec)
        else
            @intCast(task_run.start_ms / 1000);

        const res = wasm_wick.run(flowWasmScratch(), wasm_bytes, &flow_wasm_out_copy, .{
            .max_pages = wasm_wick.MAX_FLOW_PAGES,
            .fuel = wasm_wick.FLOW_FUEL,
            .host = .{
                .bfs = self.bfs,
                .scope = "flow",
                .input = host_input,
                .output = &flow_wasm_emitted_buf,
                .allow_epoch = true,
                .allow_http = true,
                .allow_forecast = build_options.timesfm,
                .wall_time_sec = wall_sec,
                .http_hook = if (mock_http_fn != null) flowWasmHttpHook else null,
            },
        });

        if (std.mem.eql(u8, res.status, "ok")) {
            if (res.emitted > 0) {
                task_run.setOutput(flow_wasm_emitted_buf[0..res.emitted]);
                return task_run.output_bytes;
            } else if (res.output.len > 0) {
                task_run.setOutput(res.output);
                return task_run.output_bytes;
            } else if (res.has_value) {
                var val_buf: [32]u8 = undefined;
                const val_str = std.fmt.bufPrint(&val_buf, "{d}", .{res.value}) catch "0";
                task_run.setOutput(val_str);
                return @intCast(val_str.len);
            } else {
                task_run.setOutput("");
                return 0;
            }
        } else {
            if (res.load_error) |err_msg| {
                task_run.setOutput(err_msg);
            } else {
                task_run.setOutput(res.trap);
            }
            return error.WasmExecutionFailed;
        }
    }

    fn executeAgentTask(
        self: *FlowEngine,
        task: *const types.TaskDef,
        input_payload: []const u8,
        initial_input: []const u8,
        task_run: *types.TaskRun,
    ) !u32 {
        const agent = &(task.agent orelse types.AgentDef{});
        const prompt = if (task.getBody().len == 0)
            input_payload
        else
            try self.interpolateFlowString(task.getBody(), input_payload, initial_input, &flow_interp_body_buf);

        var endpoint: []const u8 = if (agent.getEndpoint().len > 0)
            try self.interpolateFlowString(agent.getEndpoint(), input_payload, initial_input, &flow_interp_param_buf)
        else
            lab_liquid;
        var model: []const u8 = if (agent.getModel().len > 0) agent.getModel() else "liquid-1.2b";

        // Dynamic Reese Routing: If model is "reese" or "auto", route the prompt dynamically
        if (build_options.tier2 and (std.mem.eql(u8, model, "reese") or std.mem.eql(u8, model, "auto"))) {
            reese_mod.ensureInit();
            const r = reese_mod.global_reese.plasticity.route(prompt);
            switch (r.expert) {
                0 => {
                    if (agent.getEndpoint().len == 0) endpoint = lab_ollama;
                    model = "qwen2.5:7b";
                },
                1 => {
                    if (agent.getEndpoint().len == 0) endpoint = lab_ollama;
                    model = "deepseek-r1:1.5b";
                },
                2 => {
                    if (agent.getEndpoint().len == 0) endpoint = lab_ollama;
                    model = "smollm2:1.7b";
                },
                3 => {
                    if (agent.getEndpoint().len == 0) endpoint = lab_ollama;
                    model = "llama3.2:1b";
                },
                4 => {
                    if (agent.getEndpoint().len == 0) endpoint = "http://127.0.0.1:8080/v1/chat/completions";
                    model = "lfm";
                },
                else => {
                    if (agent.getEndpoint().len == 0) endpoint = lab_liquid;
                    model = "liquid-1.2b";
                },
            }
        }

        if (endpoint.len == 0) return error.AgentEndpointRequired;

        // Build tools JSON array
        var tools_json_buf: [2048]u8 = undefined;
        var tool_names: [types.MAX_AGENT_TOOLS][]const u8 = undefined;
        for (0..agent.tool_count) |i| {
            tool_names[i] = agent.getTool(i) orelse "";
        }
        const tools_len = tools_mod.formatToolsArray(tool_names[0..agent.tool_count], &tools_json_buf) catch 0;
        const tools_json = tools_json_buf[0..tools_len];

        const max_steps = if (agent.max_steps > 0) @min(agent.max_steps, 8) else 3;
        var step: u8 = 0;

        // Bounded conversation buffers
        var req_payload_buf: [4096]u8 = undefined;
        var res_body_buf: [4096]u8 = undefined;
        var tool_out_buf: [2048]u8 = undefined;

        var current_prompt_buf: [2048]u8 = undefined;
        const p_len = @min(prompt.len, current_prompt_buf.len);
        @memcpy(current_prompt_buf[0..p_len], prompt[0..p_len]);
        var current_prompt = current_prompt_buf[0..p_len];

        while (step < max_steps) : (step += 1) {
            // Format OpenAI /v1/chat/completions wire payload
            var req_idx: usize = 0;
            const prefix = try std.fmt.bufPrint(req_payload_buf[req_idx..],
                \\{{"model":"{s}","messages":[{{"role":"user","content":"
            , .{model});
            req_idx += prefix.len;

            // Escape current_prompt
            for (current_prompt) |c| {
                if (req_idx + 4 >= req_payload_buf.len - (tools_len + 128)) break;
                switch (c) {
                    '"' => {
                        req_payload_buf[req_idx] = '\\';
                        req_payload_buf[req_idx + 1] = '"';
                        req_idx += 2;
                    },
                    '\\' => {
                        req_payload_buf[req_idx] = '\\';
                        req_payload_buf[req_idx + 1] = '\\';
                        req_idx += 2;
                    },
                    '\n' => {
                        req_payload_buf[req_idx] = '\\';
                        req_payload_buf[req_idx + 1] = 'n';
                        req_idx += 2;
                    },
                    '\r' => {
                        req_payload_buf[req_idx] = '\\';
                        req_payload_buf[req_idx + 1] = 'r';
                        req_idx += 2;
                    },
                    else => {
                        req_payload_buf[req_idx] = c;
                        req_idx += 1;
                    },
                }
            }

            if (tools_len > 2) {
                const tools_part = try std.fmt.bufPrint(req_payload_buf[req_idx..],
                    \\"}}],"tools":{s},"temperature":0.2}}
                , .{tools_json});
                req_idx += tools_part.len;
            } else {
                const close_part = try std.fmt.bufPrint(req_payload_buf[req_idx..],
                    \\"}}],"temperature":0.2}}
                , .{});
                req_idx += close_part.len;
            }

            const req_body = req_payload_buf[0..req_idx];

            // Execute HTTP request or mock
            var raw_response: []const u8 = "";
            if (mock_agent_response) |mock| {
                raw_response = mock;
            } else {
                const fetch_res = http_client_mod.fetchUrl(endpoint, "POST", req_body, &res_body_buf);
                if (!fetch_res.success or fetch_res.body_len == 0) {
                    const diag = try std.fmt.bufPrint(&tool_out_buf, "Agent offline ({s}); prompt processed ({d} bytes)", .{ endpoint, prompt.len });
                    task_run.setOutput(diag);
                    return @intCast(diag.len);
                }
                raw_response = res_body_buf[0..fetch_res.body_len];
            }

            // Check if response contains tool_calls
            var args_unesc_buf: [1024]u8 = undefined;
            if (tools_mod.parseToolCall(raw_response, &args_unesc_buf)) |tc| {
                // Execute tool in Ring 0
                const tool_res_len = try tools_mod.dispatchTool(self.bfs, tc.name, tc.arguments, &tool_out_buf);
                const tool_res = tool_out_buf[0..tool_res_len];
                task_run.setOutput(tool_res);

                if (mock_agent_response != null) {
                    const final_msg = try std.fmt.bufPrint(&current_prompt_buf, "Tool {s} executed: {s}", .{ tc.name, tool_res });
                    task_run.setOutput(final_msg);
                    return @intCast(final_msg.len);
                }

                const next_p = std.fmt.bufPrint(&current_prompt_buf, "Observation from tool {s}: {s}\nContinue task.", .{ tc.name, tool_res }) catch break;
                current_prompt = next_p;
                continue;
            }

            // If no tool_calls, extract content from response, with fallback to reasoning_content for thinking models
            if (tools_mod.extractOpenAiMessageField(raw_response, "content")) |c| {
                if (c.len > 0) {
                    task_run.setOutput(c);
                    return @intCast(c.len);
                }
            }
            if (tools_mod.extractOpenAiMessageField(raw_response, "reasoning_content")) |rc| {
                if (rc.len > 0) {
                    task_run.setOutput(rc);
                    return @intCast(rc.len);
                }
            }
            task_run.setOutput(raw_response);
            return task_run.output_bytes;
        }

        const out = task_run.getOutput();
        return @intCast(out.len);
    }
};
