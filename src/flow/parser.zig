const std = @import("std");
const types = @import("types.zig");
const cron_mod = @import("cron.zig");
const dag = @import("dag.zig");
const FlowDef = types.FlowDef;
const TaskDef = types.TaskDef;
const TaskType = types.TaskType;
const DagValidator = dag.DagValidator;

var flow_parse_scratch_buf: [128 * 1024]u8 align(16) = undefined;

pub const FlowParser = struct {
    pub fn parseTaskType(type_str: []const u8) ?TaskType {
        if (std.mem.eql(u8, type_str, "http_get")) return .http_get;
        if (std.mem.eql(u8, type_str, "http_post")) return .http_post;
        if (std.mem.eql(u8, type_str, "http_put")) return .http_put;
        if (std.mem.eql(u8, type_str, "bfs_read")) return .bfs_read;
        if (std.mem.eql(u8, type_str, "bfs_write")) return .bfs_write;
        if (std.mem.eql(u8, type_str, "bfs_unlink")) return .bfs_unlink;
        if (std.mem.eql(u8, type_str, "wasm_run")) return .wasm_run;
        if (std.mem.eql(u8, type_str, "delay_ms")) return .delay_ms;
        if (std.mem.eql(u8, type_str, "ai_agent")) return .ai_agent;
        return null;
    }

    /// Parses a JSON flow definition into a validated FlowDef DAG.
    pub fn parseJson(allocator: std.mem.Allocator, json_bytes: []const u8) !FlowDef {
        var fba = std.heap.FixedBufferAllocator.init(&flow_parse_scratch_buf);
        var parsed = std.json.parseFromSlice(std.json.Value, fba.allocator(), json_bytes, .{}) catch {
            var fallback = std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{}) catch {
                return error.InvalidJson;
            };
            defer fallback.deinit();
            return parseRootValue(fallback.value);
        };
        defer parsed.deinit();

        return parseRootValue(parsed.value);
    }

    pub fn parseRootValue(root: std.json.Value) !FlowDef {
        if (root != .object) return error.RootNotObject;

        const id_val = root.object.get("id") orelse return error.MissingId;
        if (id_val != .string) return error.InvalidIdType;

        const ns_val = root.object.get("namespace") orelse return error.MissingNamespace;
        if (ns_val != .string) return error.InvalidNamespaceType;

        const desc = if (root.object.get("description")) |d| (if (d == .string) d.string else "") else "";

        var flow = try FlowDef.init(ns_val.string, id_val.string, desc);

        if (root.object.get("notify_on_failure")) |nof| {
            if (nof != .bool) return error.InvalidNotifyOnFailure;
            flow.notify_on_failure = nof.bool;
        }

        if (root.object.get("trigger")) |trig_val| {
            if (trig_val == .object) {
                if (trig_val.object.get("type")) |t_type| {
                    if (t_type == .string) {
                        if (std.mem.eql(u8, t_type.string, "schedule")) {
                            flow.trigger.trigger_type = .schedule;
                        } else if (std.mem.eql(u8, t_type.string, "chaotic")) {
                            flow.trigger.trigger_type = .chaotic;
                        } else if (std.mem.eql(u8, t_type.string, "cron")) {
                            flow.trigger.trigger_type = .cron;
                        } else {
                            flow.trigger.trigger_type = .manual;
                        }
                    }
                }
                if (trig_val.object.get("interval_ms")) |t_int| {
                    if (t_int == .integer and t_int.integer > 0) {
                        flow.trigger.interval_ms = @intCast(t_int.integer);
                    }
                }
                if (trig_val.object.get("cron") orelse trig_val.object.get("expr")) |t_cron| {
                    if (t_cron != .string) return error.InvalidCronExpression;
                    _ = try cron_mod.CronSpec.parse(t_cron.string);
                    try flow.trigger.setCron(t_cron.string);
                    if (flow.trigger.trigger_type != .chaotic and flow.trigger.interval_ms == 0) {
                        flow.trigger.trigger_type = .cron;
                    }
                }
                if (trig_val.object.get("timezone") orelse trig_val.object.get("tz")) |t_tz| {
                    if (t_tz != .string) return error.InvalidTimezone;
                    flow.trigger.tz_offset_min = try cron_mod.parseTimezoneOffset(t_tz.string);
                }
                if (flow.trigger.trigger_type == .cron and flow.trigger.cron_len == 0) {
                    return error.InvalidCronExpression;
                }
                if (trig_val.object.get("enabled")) |t_en| {
                    if (t_en == .bool) {
                        flow.trigger.enabled = t_en.bool;
                    }
                }
            }
        }

        const tasks_val = root.object.get("tasks") orelse return error.MissingTasks;
        if (tasks_val != .array) return error.InvalidTasksType;

        for (tasks_val.array.items) |t_item| {
            if (t_item != .object) return error.InvalidTaskItem;

            const t_id_val = t_item.object.get("id") orelse return error.MissingTaskId;
            if (t_id_val != .string) return error.InvalidTaskIdType;

            const t_type_val = t_item.object.get("type") orelse return error.MissingTaskType;
            if (t_type_val != .string) return error.InvalidTaskTypeFormat;

            const t_type = parseTaskType(t_type_val.string) orelse return error.UnknownTaskType;

            const p_val = t_item.object.get("param") orelse t_item.object.get("path") orelse t_item.object.get("url");
            const param_str = if (p_val) |p| (if (p == .string) p.string else "") else "";

            var task = try TaskDef.init(t_id_val.string, t_type, param_str);

            if (t_item.object.get("headers")) |h| {
                switch (h) {
                    .string => |hs| {
                        var it = std.mem.splitScalar(u8, hs, '\n');
                        while (it.next()) |raw_line| {
                            const line = std.mem.trim(u8, raw_line, " \t\r");
                            if (line.len == 0) continue;
                            if (std.mem.indexOfScalar(u8, line, ':') == null or std.mem.indexOfScalar(u8, line, '\r') != null) {
                                return error.InvalidHeaderValue;
                            }
                        }
                        try task.setHeaders(hs);
                    },
                    .object => |ho| {
                        var hdr_buf: [types.MAX_HEADER_LEN]u8 = undefined;
                        var hdr_len: usize = 0;
                        var it = ho.iterator();
                        while (it.next()) |entry| {
                            const k = entry.key_ptr.*;
                            if (k.len == 0 or std.mem.indexOfAny(u8, k, ":\r\n") != null) return error.InvalidHeaderValue;
                            if (entry.value_ptr.* != .string) return error.InvalidHeaderValue;
                            const v = entry.value_ptr.*.string;
                            if (std.mem.indexOfAny(u8, v, "\r\n") != null) return error.InvalidHeaderValue;
                            const line = std.fmt.bufPrint(hdr_buf[hdr_len..], "{s}: {s}\n", .{ k, v }) catch return error.HeadersTooLong;
                            hdr_len += line.len;
                        }
                        try task.setHeaders(hdr_buf[0..hdr_len]);
                    },
                    .null => {},
                    else => return error.InvalidHeaderValue,
                }
            }

            if (t_item.object.get("body")) |b| {
                if (b == .string) {
                    try task.setBody(b.string);
                }
            }

            if (t_item.object.get("timeout_ms")) |tms| {
                if (tms == .integer and tms.integer > 0) {
                    task.timeout_ms = std.math.cast(u32, tms.integer) orelse return error.InvalidTimeout;
                }
            }

            if (t_item.object.get("retries")) |ret_val| {
                if (ret_val != .integer or ret_val.integer < 0 or ret_val.integer > types.MAX_TASK_RETRIES) {
                    return error.InvalidRetries;
                }
                task.retries = @intCast(ret_val.integer);
            }

            if (t_item.object.get("depends_on")) |deps| {
                if (deps == .array) {
                    for (deps.array.items) |dep| {
                        if (dep == .string) {
                            try task.addDependency(dep.string);
                        }
                    }
                }
            }

            if (t_item.object.get("agent")) |ag_val| {
                if (ag_val == .object) {
                    var agent_def = types.AgentDef{};
                    if (ag_val.object.get("endpoint")) |ep| {
                        if (ep == .string) {
                            try agent_def.setEndpoint(ep.string);
                        }
                    }
                    if (agent_def.endpoint_len == 0 and param_str.len > 0) {
                        try agent_def.setEndpoint(param_str);
                    }
                    if (ag_val.object.get("model")) |m| {
                        if (m == .string) {
                            try agent_def.setModel(m.string);
                        }
                    }
                    if (ag_val.object.get("prompt")) |p| {
                        if (p == .string and task.body_len == 0) {
                            try task.setBody(p.string);
                        }
                    }
                    if (ag_val.object.get("max_steps")) |ms| {
                        if (ms == .integer and ms.integer > 0 and ms.integer <= 16) {
                            agent_def.max_steps = @intCast(ms.integer);
                        }
                    }
                    if (ag_val.object.get("tools")) |t_arr| {
                        if (t_arr == .array) {
                            for (t_arr.array.items) |tool_item| {
                                if (tool_item == .string) {
                                    try agent_def.addTool(tool_item.string);
                                }
                            }
                        }
                    }
                    task.agent = agent_def;
                }
            }

            try flow.addTask(task);
        }

        // Validate DAG structure and cycle-freedom
        try DagValidator.validate(&flow);

        return flow;
    }
};
