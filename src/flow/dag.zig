const std = @import("std");
const types = @import("types.zig");
const FlowDef = types.FlowDef;
const MAX_TASKS_PER_FLOW = types.MAX_TASKS_PER_FLOW;

pub const DagValidator = struct {
    /// Validates that a FlowDef forms a valid, non-empty, cycle-free Directed Acyclic Graph (DAG)
    /// where every dependency targets an existing task within the flow.
    pub fn validate(flow: *const FlowDef) !void {
        if (flow.task_count == 0) return error.EmptyFlow;

        // 1. Verify all dependencies exist and build adjacency / in-degrees
        var in_degree: [MAX_TASKS_PER_FLOW]usize = [_]usize{0} ** MAX_TASKS_PER_FLOW;

        for (flow.tasks[0..flow.task_count], 0..) |*task, i| {
            for (0..task.dep_count) |d| {
                const dep_id = task.getDependency(d) orelse continue;
                // Self-dependency is an immediate cycle
                if (std.mem.eql(u8, dep_id, task.getId())) {
                    return error.SelfDependency;
                }
                const dep_idx = flow.findTaskIndex(dep_id) orelse {
                    return error.MissingDependency;
                };
                _ = dep_idx;
                in_degree[i] += 1;
            }
        }

        // 2. Kahn's Algorithm for Topological Sort & Cycle Detection
        var queue: [MAX_TASKS_PER_FLOW]usize = [_]usize{0} ** MAX_TASKS_PER_FLOW;
        var q_head: usize = 0;
        var q_tail: usize = 0;

        for (0..flow.task_count) |i| {
            if (in_degree[i] == 0) {
                queue[q_tail] = i;
                q_tail += 1;
            }
        }

        var visited_count: usize = 0;

        while (q_head < q_tail) {
            const u = queue[q_head];
            q_head += 1;
            visited_count += 1;

            const u_id = flow.tasks[u].getId();

            // Find all tasks v that depend on u
            for (flow.tasks[0..flow.task_count], 0..) |*v_task, v| {
                for (0..v_task.dep_count) |d| {
                    const dep_id = v_task.getDependency(d) orelse continue;
                    if (std.mem.eql(u8, dep_id, u_id)) {
                        in_degree[v] -= 1;
                        if (in_degree[v] == 0) {
                            queue[q_tail] = v;
                            q_tail += 1;
                        }
                    }
                }
            }
        }

        if (visited_count != flow.task_count) {
            return error.CyclicDependency;
        }
    }

    /// Computes the topological execution order for the flow tasks.
    /// order_out must have length >= flow.task_count.
    /// Returns the number of tasks in order_out.
    pub fn getTopologicalOrder(flow: *const FlowDef, order_out: []usize) !usize {
        try validate(flow);
        if (order_out.len < flow.task_count) return error.BufferTooSmall;

        var in_degree: [MAX_TASKS_PER_FLOW]usize = [_]usize{0} ** MAX_TASKS_PER_FLOW;

        for (flow.tasks[0..flow.task_count], 0..) |*task, i| {
            for (0..task.dep_count) |d| {
                const dep_id = task.getDependency(d) orelse continue;
                _ = flow.findTaskIndex(dep_id) orelse return error.MissingDependency;
                in_degree[i] += 1;
            }
        }

        var queue: [MAX_TASKS_PER_FLOW]usize = [_]usize{0} ** MAX_TASKS_PER_FLOW;
        var q_head: usize = 0;
        var q_tail: usize = 0;

        for (0..flow.task_count) |i| {
            if (in_degree[i] == 0) {
                queue[q_tail] = i;
                q_tail += 1;
            }
        }

        var count: usize = 0;

        while (q_head < q_tail) {
            const u = queue[q_head];
            q_head += 1;
            order_out[count] = u;
            count += 1;

            const u_id = flow.tasks[u].getId();

            for (flow.tasks[0..flow.task_count], 0..) |*v_task, v| {
                for (0..v_task.dep_count) |d| {
                    const dep_id = v_task.getDependency(d) orelse continue;
                    if (std.mem.eql(u8, dep_id, u_id)) {
                        in_degree[v] -= 1;
                        if (in_degree[v] == 0) {
                            queue[q_tail] = v;
                            q_tail += 1;
                        }
                    }
                }
            }
        }

        return count;
    }

    /// Evaluates which tasks are ready to run given the bitmask of completed tasks.
    /// Bit `i` of completed_mask is 1 if task `i` is completed successfully.
    /// Bit `i` of running_mask is 1 if task `i` is currently running or previously processed.
    /// Returns the number of ready task indices written to ready_out.
    pub fn getReadyTasks(
        flow: *const FlowDef,
        completed_mask: u32,
        running_or_done_mask: u32,
        ready_out: []usize,
    ) usize {
        var ready_count: usize = 0;

        for (flow.tasks[0..flow.task_count], 0..) |*task, i| {
            const task_bit = @as(u32, 1) << @intCast(i);

            // If already running or finished, skip
            if ((running_or_done_mask & task_bit) != 0) continue;

            // Check if all dependencies are satisfied in completed_mask
            var all_deps_met: bool = true;
            for (0..task.dep_count) |d| {
                const dep_id = task.getDependency(d) orelse continue;
                if (flow.findTaskIndex(dep_id)) |dep_idx| {
                    const dep_bit = @as(u32, 1) << @intCast(dep_idx);
                    if ((completed_mask & dep_bit) == 0) {
                        all_deps_met = false;
                        break;
                    }
                } else {
                    all_deps_met = false;
                    break;
                }
            }

            if (all_deps_met) {
                if (ready_count < ready_out.len) {
                    ready_out[ready_count] = i;
                    ready_count += 1;
                }
            }
        }

        return ready_count;
    }
};
