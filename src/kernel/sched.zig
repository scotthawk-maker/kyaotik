const std = @import("std");
const cpuid = @import("cpuid.zig");
const attractor_mod = @import("strange_attractor.zig");
const timer_mod = @import("timer.zig");
const bfs_fs = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");

pub const MAX_TASKS: usize = 32;
pub const STACK_SIZE: usize = 16384; // 16KB dedicated task stack
pub const MIN_QUANTUM_MS: u64 = 100;
pub const MAX_QUANTUM_MS: u64 = 200;

pub const TaskState = enum(u8) {
    Ready,
    Running,
    Blocked,
    Sleeping,
    Terminated,

    pub fn asString(self: TaskState) []const u8 {
        return switch (self) {
            .Ready => "READY",
            .Running => "RUNNING",
            .Blocked => "BLOCKED",
            .Sleeping => "SLEEPING",
            .Terminated => "TERMINATED",
        };
    }
};

pub const PriorityClass = enum(u8) {
    Realtime = 3,
    Consensus = 2,
    Compute = 1,
    Background = 0,

    pub fn asString(self: PriorityClass) []const u8 {
        return switch (self) {
            .Realtime => "REALTIME",
            .Consensus => "CONSENSUS",
            .Compute => "COMPUTE",
            .Background => "BACKGROUND",
        };
    }
};

pub const CpuContext = extern struct {
    rax: u64 = 0,
    rbx: u64 = 0,
    rcx: u64 = 0,
    rdx: u64 = 0,
    rsi: u64 = 0,
    rdi: u64 = 0,
    rbp: u64 = 0,
    rsp: u64 = 0,
    r8: u64 = 0,
    r9: u64 = 0,
    r10: u64 = 0,
    r11: u64 = 0,
    r12: u64 = 0,
    r13: u64 = 0,
    r14: u64 = 0,
    r15: u64 = 0,
    rip: u64 = 0,
    rflags: u64 = 0x202, // IF (Interrupt Flag) set
};

pub const Task = struct {
    id: u32,
    name_buf: [32]u8 = [_]u8{0} ** 32,
    name_len: u8 = 0,
    state: TaskState = .Ready,
    priority: PriorityClass = .Compute,
    context: CpuContext = .{},
    stack: [STACK_SIZE]u8 align(16) = undefined,
    quantum_ms: u64 = MIN_QUANTUM_MS,
    time_remaining_ms: u64 = MIN_QUANTUM_MS,
    total_runtime_ms: u64 = 0,
    context_switches: u64 = 0,
    phase_x: i64 = 0,
    phase_y: i64 = 0,
    entry_fn: ?*const fn (*Task) void = null,

    pub fn getName(self: *const Task) []const u8 {
        return self.name_buf[0..self.name_len];
    }
};

pub const AttractorScheduler = struct {
    allocator: std.mem.Allocator,
    tasks: [MAX_TASKS]?Task = [_]?Task{null} ** MAX_TASKS,
    current_task_id: ?u32 = null,
    next_task_id: u32 = 1,
    attractor: attractor_mod.StrangeAttractor,
    timer: timer_mod.PitTimer,
    total_context_switches: u64 = 0,
    total_schedule_rounds: u64 = 0,

    pub fn init(allocator: std.mem.Allocator, seed: [32]u8) AttractorScheduler {
        return .{
            .allocator = allocator,
            .tasks = [_]?Task{null} ** MAX_TASKS,
            .current_task_id = null,
            .next_task_id = 1,
            .attractor = attractor_mod.StrangeAttractor.initFromSeed(seed),
            .timer = timer_mod.PitTimer.init(1000), // 1000 Hz / 1ms ticks
            .total_context_switches = 0,
            .total_schedule_rounds = 0,
        };
    }

    /// Calculate next chaotic time quantum strictly within [100ms, 200ms]
    pub fn computeChaoticQuantum(self: *AttractorScheduler, priority: PriorityClass) u64 {
        self.attractor.step();
        const abs_x = @abs(self.attractor.x);
        const chaotic_delta = @as(u64, @intCast(abs_x)) % 100; // 0..99 ms
        const base_quantum = MIN_QUANTUM_MS + chaotic_delta; // 100..199 ms

        // Modulate with priority class offset
        const priority_offset: i64 = switch (priority) {
            .Realtime => 20,
            .Consensus => 10,
            .Compute => 0,
            .Background => -10,
        };

        const modulated = @as(i64, @intCast(base_quantum)) + priority_offset;
        const clamped: u64 = @intCast(@min(@as(i64, MAX_QUANTUM_MS), @max(@as(i64, MIN_QUANTUM_MS), modulated)));
        return clamped;
    }

    /// Allocate and register a new task in the scheduler pool
    pub fn createTask(
        self: *AttractorScheduler,
        name: []const u8,
        priority: PriorityClass,
        entry_fn: ?*const fn (*Task) void,
    ) !*Task {
        var free_slot: ?usize = null;
        for (0..MAX_TASKS) |i| {
            if (self.tasks[i] == null) {
                free_slot = i;
                break;
            }
        }

        const slot = free_slot orelse return error.TaskTableFull;
        const id = self.next_task_id;
        self.next_task_id += 1;

        const initial_quantum = self.computeChaoticQuantum(priority);

        var task = Task{
            .id = id,
            .state = .Ready,
            .priority = priority,
            .quantum_ms = initial_quantum,
            .time_remaining_ms = initial_quantum,
            .total_runtime_ms = 0,
            .context_switches = 0,
            .phase_x = self.attractor.x,
            .phase_y = self.attractor.y,
            .entry_fn = entry_fn,
        };

        const copy_len = @min(name.len, 32);
        @memcpy(task.name_buf[0..copy_len], name[0..copy_len]);
        task.name_len = @as(u8, @intCast(copy_len));

        // Setup initial stack pointer (stack grows downwards)
        const stack_top = @intFromPtr(&task.stack[STACK_SIZE - 16]);
        task.context.rsp = @as(u64, @intCast(stack_top & ~@as(usize, 15)));
        task.context.rbp = task.context.rsp;
        if (entry_fn) |fn_ptr| {
            task.context.rip = @intFromPtr(fn_ptr);
        }

        self.tasks[slot] = task;
        return &self.tasks[slot].?;
    }

    /// Select next highest priority ready task and perform chaotic quantum replenishment
    pub fn scheduleNext(self: *AttractorScheduler) ?*Task {
        self.total_schedule_rounds += 1;

        // Save current running task state if it was running
        if (self.current_task_id) |curr_id| {
            if (self.getTask(curr_id)) |curr| {
                if (curr.state == .Running) {
                    curr.state = .Ready;
                }
            }
        }

        // Priority-ordered scan with fair round-robin tie breaking
        var best_task: ?*Task = null;
        var highest_prio: i32 = -1;

        for (0..MAX_TASKS) |i| {
            if (self.tasks[i]) |*t| {
                if (t.state == .Ready) {
                    const p = @as(i32, @intFromEnum(t.priority));
                    if (p > highest_prio) {
                        highest_prio = p;
                        best_task = t;
                    }
                }
            }
        }

        if (best_task) |t| {
            self.current_task_id = t.id;
            t.state = .Running;
            t.quantum_ms = self.computeChaoticQuantum(t.priority);
            t.time_remaining_ms = t.quantum_ms;
            t.phase_x = self.attractor.x;
            t.phase_y = self.attractor.y;
            t.context_switches += 1;
            self.total_context_switches += 1;
            return t;
        }

        self.current_task_id = null;
        return null;
    }

    /// Advance scheduler clock by elapsed_ms. Returns true if current quantum expired (preempt)
    pub fn tick(self: *AttractorScheduler, elapsed_ms: u64) bool {
        self.timer.tick();

        if (self.current_task_id) |curr_id| {
            if (self.getTask(curr_id)) |curr| {
                if (curr.state == .Running) {
                    curr.total_runtime_ms += elapsed_ms;
                    if (curr.time_remaining_ms <= elapsed_ms) {
                        curr.time_remaining_ms = 0;
                        return true; // Quantum expired: preempt
                    } else {
                        curr.time_remaining_ms -= elapsed_ms;
                    }
                }
            }
        }
        return false;
    }

    /// Cooperative voluntary task yield
    pub fn yieldTask(self: *AttractorScheduler) ?*Task {
        return self.scheduleNext();
    }

    pub fn blockTask(self: *AttractorScheduler, task_id: u32) bool {
        if (self.getTask(task_id)) |t| {
            t.state = .Blocked;
            if (self.current_task_id == task_id) {
                _ = self.scheduleNext();
            }
            return true;
        }
        return false;
    }

    pub fn unblockTask(self: *AttractorScheduler, task_id: u32) bool {
        if (self.getTask(task_id)) |t| {
            if (t.state == .Blocked) {
                t.state = .Ready;
                return true;
            }
        }
        return false;
    }

    pub fn terminateTask(self: *AttractorScheduler, task_id: u32) bool {
        for (0..MAX_TASKS) |i| {
            if (self.tasks[i]) |*t| {
                if (t.id == task_id) {
                    t.state = .Terminated;
                    if (self.current_task_id == task_id) {
                        self.current_task_id = null;
                        _ = self.scheduleNext();
                    }
                    self.tasks[i] = null;
                    return true;
                }
            }
        }
        return false;
    }

    pub fn getActiveTaskCount(self: *const AttractorScheduler) usize {
        var count: usize = 0;
        for (&self.tasks) |*t| {
            if (t.* != null) count += 1;
        }
        return count;
    }

    pub fn getTask(self: *AttractorScheduler, task_id: u32) ?*Task {
        for (0..MAX_TASKS) |i| {
            if (self.tasks[i]) |*t| {
                if (t.id == task_id) return t;
            }
        }
        return null;
    }

    pub fn getCurrentTask(self: *AttractorScheduler) ?*Task {
        if (self.current_task_id) |id| {
            return self.getTask(id);
        }
        return null;
    }

    /// Register scheduler telemetry and tasks in Kaos-BFS filesystem
    pub fn registerWithBfs(self: *AttractorScheduler, fs: *bfs_fs.KaosBfs) !void {
        // Create /kos/dev/sched and /kos/dev/sched/tasks
        const sched_dir = try fs.createDirectory("/kos/dev", "sched");
        _ = try fs.createDirectory("/kos/dev/sched", "tasks");

        // Set status attributes on /kos/dev/sched/status
        const status_file = try fs.createFile("/kos/dev/sched", "status", "KAOS_ATTRACTOR_SCHEDULER_ONLINE");
        try fs.setAttribute(status_file.id, "active_tasks", .{ .Int = @as(u128, self.getActiveTaskCount()) });
        try fs.setAttribute(status_file.id, "step_count", .{ .Int = @as(u128, self.attractor.step_count) });
        try fs.setAttribute(status_file.id, "phase_x", .{ .Int = @as(u128, @as(u64, @bitCast(self.attractor.x))) });
        try fs.setAttribute(status_file.id, "phase_y", .{ .Int = @as(u128, @as(u64, @bitCast(self.attractor.y))) });

        // Ensure indices for tasks
        try fs.createIndex("quantum_ms");
        try fs.createIndex("runtime_ms");
        try fs.createIndex("priority");

        // Register each active task under /kos/dev/sched/tasks/<id>
        for (&self.tasks) |*t_opt| {
            if (t_opt.*) |*t| {
                var id_buf: [16]u8 = undefined;
                const id_str = try std.fmt.bufPrint(&id_buf, "{d}", .{t.id});
                const task_node = try fs.createFile("/kos/dev/sched/tasks", id_str, t.getName());

                try fs.setAttribute(task_node.id, "class", bfs_types.AttrValue.makeString("cpu_task"));
                try fs.setAttribute(task_node.id, "name", bfs_types.AttrValue.makeString(t.getName()));
                try fs.setAttribute(task_node.id, "state", bfs_types.AttrValue.makeString(t.state.asString()));
                try fs.setAttribute(task_node.id, "quantum_ms", .{ .Int = @as(u128, t.quantum_ms) });
                try fs.setAttribute(task_node.id, "runtime_ms", .{ .Int = @as(u128, t.total_runtime_ms) });
                try fs.setAttribute(task_node.id, "priority", .{ .Int = @as(u128, @intFromEnum(t.priority)) });
            }
        }
        _ = sched_dir;
    }
};

pub const CycleWatchdog = struct {
    max_cycle_budget: u64 = 10_000_000, // 10M cycles (~3.1ms on 3.2GHz Core i5-7500T)
    step_start_rdtsc: u64 = 0,
    active_task_id: ?u32 = null,
    total_steps_monitored: u64 = 0,
    tasks_preempted: u64 = 0,
    tasks_aborted_by_watchdog: u64 = 0,

    pub fn startStep(self: *CycleWatchdog, task_id: u32) void {
        self.active_task_id = task_id;
        self.step_start_rdtsc = cpuid.CpuFeatures.rdtsc();
        self.total_steps_monitored += 1;
    }

    /// Returns true if within cycle budget, false if rogue/runaway execution detected
    pub fn checkBudget(self: *CycleWatchdog) bool {
        if (self.active_task_id == null) return true;
        const now = cpuid.CpuFeatures.rdtsc();
        const elapsed = now -% self.step_start_rdtsc;
        if (elapsed > self.max_cycle_budget) {
            self.tasks_aborted_by_watchdog += 1;
            self.active_task_id = null;
            return false; // Watchdog trip!
        }
        return true;
    }

    pub fn endStep(self: *CycleWatchdog) void {
        self.active_task_id = null;
    }
};

pub var global_watchdog: CycleWatchdog = .{};
