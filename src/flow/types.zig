const std = @import("std");
const cron = @import("cron.zig");

pub const MAX_TASKS_PER_FLOW: usize = 16;
pub const MAX_DEPS_PER_TASK: usize = 8;
pub const MAX_NAME_LEN: usize = 64;
pub const MAX_PATH_LEN: usize = 256;
pub const MAX_HEADER_LEN: usize = 256;
pub const MAX_BODY_LEN: usize = 2048;
pub const MAX_OUTPUT_LEN: usize = 2048;

pub const MAX_AGENT_TOOLS: usize = 8;
pub const MAX_AGENT_ENDPOINT_LEN: usize = 256;
pub const MAX_AGENT_MODEL_LEN: usize = 64;
pub const MAX_TASK_RETRIES: u8 = 3;

pub const TriggerType = enum(u8) {
    manual = 0,
    schedule = 1,
    chaotic = 2,
    cron = 3,

    pub fn asString(self: TriggerType) []const u8 {
        return switch (self) {
            .manual => "manual",
            .schedule => "schedule",
            .chaotic => "chaotic",
            .cron => "cron",
        };
    }
};

pub const MAX_CRON_LEN: usize = 64;

pub const TriggerDef = struct {
    trigger_type: TriggerType = .manual,
    interval_ms: u64 = 0,
    enabled: bool = true,
    last_trigger_ms: u64 = 0,
    next_trigger_ms: u64 = 0,
    trigger_count: u32 = 0,
    cron_buf: [MAX_CRON_LEN]u8 = [_]u8{0} ** MAX_CRON_LEN,
    cron_len: u8 = 0,
    tz_offset_min: i16 = cron.TZ_AMERICA_NEW_YORK,
    last_cron_minute: u64 = 0,

    pub fn getCron(self: *const TriggerDef) []const u8 {
        return self.cron_buf[0..self.cron_len];
    }

    pub fn setCron(self: *TriggerDef, expr: []const u8) !void {
        if (expr.len == 0 or expr.len > MAX_CRON_LEN) return error.CronTooLong;
        self.cron_len = @intCast(expr.len);
        @memcpy(self.cron_buf[0..expr.len], expr);
    }
};

pub const TaskType = enum(u8) {
    http_get = 0,
    http_post = 1,
    bfs_read = 2,
    bfs_write = 3,
    bfs_unlink = 4,
    wasm_run = 5,
    delay_ms = 6,
    ai_agent = 7,
    http_put = 8,
};

pub const AgentDef = struct {
    endpoint_buf: [MAX_AGENT_ENDPOINT_LEN]u8 = [_]u8{0} ** MAX_AGENT_ENDPOINT_LEN,
    endpoint_len: u16 = 0,

    model_buf: [MAX_AGENT_MODEL_LEN]u8 = [_]u8{0} ** MAX_AGENT_MODEL_LEN,
    model_len: u8 = 0,

    tools: [MAX_AGENT_TOOLS][MAX_NAME_LEN]u8 = [_][MAX_NAME_LEN]u8{[_]u8{0} ** MAX_NAME_LEN} ** MAX_AGENT_TOOLS,
    tool_lens: [MAX_AGENT_TOOLS]u8 = [_]u8{0} ** MAX_AGENT_TOOLS,
    tool_count: u8 = 0,

    max_steps: u8 = 3,
    temperature_q8: u8 = 51, // ~0.2 in fixed-point (51 / 255)

    pub fn getEndpoint(self: *const AgentDef) []const u8 {
        return self.endpoint_buf[0..self.endpoint_len];
    }

    pub fn setEndpoint(self: *AgentDef, ep: []const u8) !void {
        if (ep.len > MAX_AGENT_ENDPOINT_LEN) return error.EndpointTooLong;
        self.endpoint_len = @intCast(ep.len);
        @memcpy(self.endpoint_buf[0..ep.len], ep);
    }

    pub fn getModel(self: *const AgentDef) []const u8 {
        return self.model_buf[0..self.model_len];
    }

    pub fn setModel(self: *AgentDef, m: []const u8) !void {
        if (m.len > MAX_AGENT_MODEL_LEN) return error.ModelTooLong;
        self.model_len = @intCast(m.len);
        @memcpy(self.model_buf[0..m.len], m);
    }

    pub fn addTool(self: *AgentDef, tool_name: []const u8) !void {
        if (self.tool_count >= MAX_AGENT_TOOLS) return error.TooManyTools;
        if (tool_name.len == 0 or tool_name.len > MAX_NAME_LEN) return error.InvalidToolName;
        const idx = self.tool_count;
        @memcpy(self.tools[idx][0..tool_name.len], tool_name);
        self.tool_lens[idx] = @intCast(tool_name.len);
        self.tool_count += 1;
    }

    pub fn getTool(self: *const AgentDef, idx: usize) ?[]const u8 {
        if (idx >= self.tool_count) return null;
        return self.tools[idx][0..self.tool_lens[idx]];
    }
};

pub const TaskStatus = enum(u8) {
    pending = 0,
    ready = 1,
    running = 2,
    success = 3,
    failed = 4,
    skipped = 5,
};

pub const ExecutionStatus = enum(u8) {
    created = 0,
    running = 1,
    success = 2,
    failed = 3,
    cancelled = 4,
};

pub const TaskDef = struct {
    id_buf: [MAX_NAME_LEN]u8 = [_]u8{0} ** MAX_NAME_LEN,
    id_len: u8 = 0,
    task_type: TaskType = .http_get,

    dep_ids: [MAX_DEPS_PER_TASK][MAX_NAME_LEN]u8 = [_][MAX_NAME_LEN]u8{[_]u8{0} ** MAX_NAME_LEN} ** MAX_DEPS_PER_TASK,
    dep_lens: [MAX_DEPS_PER_TASK]u8 = [_]u8{0} ** MAX_DEPS_PER_TASK,
    dep_count: u8 = 0,

    param_buf: [MAX_PATH_LEN]u8 = [_]u8{0} ** MAX_PATH_LEN,
    param_len: u16 = 0,

    headers_buf: [MAX_HEADER_LEN]u8 = [_]u8{0} ** MAX_HEADER_LEN,
    headers_len: u16 = 0,

    body_buf: [MAX_BODY_LEN]u8 = [_]u8{0} ** MAX_BODY_LEN,
    body_len: u16 = 0,

    timeout_ms: u32 = 10000,
    retries: u8 = 0,
    agent: ?AgentDef = null,

    pub fn init(id: []const u8, task_type: TaskType, param: []const u8) !TaskDef {
        if (id.len == 0 or id.len > MAX_NAME_LEN) return error.InvalidIdLength;
        if (param.len > MAX_PATH_LEN) return error.InvalidParamLength;

        var t = TaskDef{
            .task_type = task_type,
            .id_len = @intCast(id.len),
            .param_len = @intCast(param.len),
        };
        @memcpy(t.id_buf[0..id.len], id);
        if (param.len > 0) {
            @memcpy(t.param_buf[0..param.len], param);
        }
        return t;
    }

    pub fn getId(self: *const TaskDef) []const u8 {
        return self.id_buf[0..self.id_len];
    }

    pub fn getParam(self: *const TaskDef) []const u8 {
        return self.param_buf[0..self.param_len];
    }

    pub fn getHeaders(self: *const TaskDef) []const u8 {
        return self.headers_buf[0..self.headers_len];
    }

    pub fn setHeaders(self: *TaskDef, headers: []const u8) !void {
        if (headers.len > MAX_HEADER_LEN) return error.HeadersTooLong;
        self.headers_len = @intCast(headers.len);
        @memcpy(self.headers_buf[0..headers.len], headers);
    }

    pub fn getBody(self: *const TaskDef) []const u8 {
        return self.body_buf[0..self.body_len];
    }

    pub fn setBody(self: *TaskDef, body: []const u8) !void {
        if (body.len > MAX_BODY_LEN) return error.BodyTooLong;
        self.body_len = @intCast(body.len);
        @memcpy(self.body_buf[0..body.len], body);
    }

    pub fn addDependency(self: *TaskDef, dep_id: []const u8) !void {
        if (dep_id.len == 0 or dep_id.len > MAX_NAME_LEN) return error.InvalidDependencyId;
        if (self.dep_count >= MAX_DEPS_PER_TASK) return error.TooManyDependencies;

        const idx = self.dep_count;
        @memcpy(self.dep_ids[idx][0..dep_id.len], dep_id);
        self.dep_lens[idx] = @intCast(dep_id.len);
        self.dep_count += 1;
    }

    pub fn getDependency(self: *const TaskDef, idx: usize) ?[]const u8 {
        if (idx >= self.dep_count) return null;
        return self.dep_ids[idx][0..self.dep_lens[idx]];
    }
};

pub const FlowDef = struct {
    id_buf: [MAX_NAME_LEN]u8 = [_]u8{0} ** MAX_NAME_LEN,
    id_len: u8 = 0,

    namespace_buf: [MAX_NAME_LEN]u8 = [_]u8{0} ** MAX_NAME_LEN,
    namespace_len: u8 = 0,

    description_buf: [128]u8 = [_]u8{0} ** 128,
    description_len: u8 = 0,

    trigger: TriggerDef = .{},
    notify_on_failure: bool = false,

    tasks: [MAX_TASKS_PER_FLOW]TaskDef = [_]TaskDef{.{}} ** MAX_TASKS_PER_FLOW,
    task_count: usize = 0,

    pub fn init(namespace: []const u8, id: []const u8, description: []const u8) !FlowDef {
        if (id.len == 0 or id.len > MAX_NAME_LEN) return error.InvalidIdLength;
        if (namespace.len == 0 or namespace.len > MAX_NAME_LEN) return error.InvalidNamespaceLength;

        var f = FlowDef{
            .id_len = @intCast(id.len),
            .namespace_len = @intCast(namespace.len),
            .description_len = @intCast(@min(description.len, 128)),
        };
        @memcpy(f.id_buf[0..id.len], id);
        @memcpy(f.namespace_buf[0..namespace.len], namespace);
        if (f.description_len > 0) {
            @memcpy(f.description_buf[0..f.description_len], description[0..f.description_len]);
        }
        return f;
    }

    pub fn getId(self: *const FlowDef) []const u8 {
        return self.id_buf[0..self.id_len];
    }

    pub fn getNamespace(self: *const FlowDef) []const u8 {
        return self.namespace_buf[0..self.namespace_len];
    }

    pub fn getDescription(self: *const FlowDef) []const u8 {
        return self.description_buf[0..self.description_len];
    }

    pub fn addTask(self: *FlowDef, task: TaskDef) !void {
        if (self.task_count >= MAX_TASKS_PER_FLOW) return error.TooManyTasks;
        // Verify unique ID
        const task_id = task.getId();
        for (self.tasks[0..self.task_count]) |*existing| {
            if (std.mem.eql(u8, existing.getId(), task_id)) {
                return error.DuplicateTaskId;
            }
        }
        self.tasks[self.task_count] = task;
        self.task_count += 1;
    }

    pub fn findTaskIndex(self: *const FlowDef, id: []const u8) ?usize {
        for (self.tasks[0..self.task_count], 0..) |*t, i| {
            if (std.mem.eql(u8, t.getId(), id)) return i;
        }
        return null;
    }

    pub fn findTask(self: *const FlowDef, id: []const u8) ?*const TaskDef {
        if (self.findTaskIndex(id)) |idx| {
            return &self.tasks[idx];
        }
        return null;
    }
};

pub const TaskRun = struct {
    id_buf: [MAX_NAME_LEN]u8 = [_]u8{0} ** MAX_NAME_LEN,
    id_len: u8 = 0,
    status: TaskStatus = .pending,
    start_ms: u64 = 0,
    duration_us: u64 = 0,
    error_code: u32 = 0,
    attempts: u8 = 0,
    output_bytes: u32 = 0,
    output_buf: [MAX_OUTPUT_LEN]u8 = [_]u8{0} ** MAX_OUTPUT_LEN,
    output_len: u16 = 0,
    /// The task produced more than MAX_OUTPUT_LEN bytes and the rest was dropped.
    truncated: bool = false,

    pub fn getId(self: *const TaskRun) []const u8 {
        return self.id_buf[0..self.id_len];
    }

    pub fn getOutput(self: *const TaskRun) []const u8 {
        return self.output_buf[0..self.output_len];
    }

    pub fn setOutput(self: *TaskRun, data: []const u8) void {
        const copy_len = @min(data.len, MAX_OUTPUT_LEN);
        if (copy_len > 0) {
            @memcpy(self.output_buf[0..copy_len], data[0..copy_len]);
        }
        self.output_len = @intCast(copy_len);
        self.output_bytes = @intCast(copy_len);
        self.truncated = data.len > MAX_OUTPUT_LEN;
    }
};

pub const Execution = struct {
    id_buf: [MAX_NAME_LEN]u8 = [_]u8{0} ** MAX_NAME_LEN,
    id_len: u8 = 0,

    flow_id_buf: [MAX_NAME_LEN]u8 = [_]u8{0} ** MAX_NAME_LEN,
    flow_id_len: u8 = 0,

    namespace_buf: [MAX_NAME_LEN]u8 = [_]u8{0} ** MAX_NAME_LEN,
    namespace_len: u8 = 0,

    status: ExecutionStatus = .created,
    start_epoch: u64 = 0,
    start_ms: u64 = 0,
    duration_us: u64 = 0,

    task_runs: [MAX_TASKS_PER_FLOW]TaskRun = [_]TaskRun{.{}} ** MAX_TASKS_PER_FLOW,
    task_count: usize = 0,

    pub fn init(flow: *const FlowDef, exec_id: []const u8, epoch: u64, now_ms: u64) !Execution {
        if (exec_id.len == 0 or exec_id.len > MAX_NAME_LEN) return error.InvalidIdLength;

        var exec = Execution{
            .id_len = @intCast(exec_id.len),
            .flow_id_len = flow.id_len,
            .namespace_len = flow.namespace_len,
            .status = .created,
            .start_epoch = epoch,
            .start_ms = now_ms,
            .task_count = flow.task_count,
        };
        @memcpy(exec.id_buf[0..exec_id.len], exec_id);
        @memcpy(exec.flow_id_buf[0..flow.id_len], flow.getId());
        @memcpy(exec.namespace_buf[0..flow.namespace_len], flow.getNamespace());

        for (flow.tasks[0..flow.task_count], 0..) |*t, i| {
            exec.task_runs[i] = TaskRun{
                .id_len = t.id_len,
                .status = .pending,
            };
            @memcpy(exec.task_runs[i].id_buf[0..t.id_len], t.getId());
        }

        return exec;
    }

    pub fn getId(self: *const Execution) []const u8 {
        return self.id_buf[0..self.id_len];
    }

    pub fn getFlowId(self: *const Execution) []const u8 {
        return self.flow_id_buf[0..self.flow_id_len];
    }

    pub fn getNamespace(self: *const Execution) []const u8 {
        return self.namespace_buf[0..self.namespace_len];
    }
};
