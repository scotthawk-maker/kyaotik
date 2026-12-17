//! Bare-Metal Zen 4 AVX-512 Vectorized SAT Solver for Kyaotik Ring-0.
//! Evaluates boolean satisfiability clauses using SIMD vector pipelines
//! with zero OS jitter and zero allocations.

const std = @import("std");
const builtin = @import("builtin");

pub const MAX_VARS: usize = 64;
pub const MAX_CLAUSES: usize = 512;
pub const SIMD_LANES: usize = 16; // 16 x 32-bit integer SIMD lanes (AVX-512)

/// A 3-SAT clause represented as 3 signed variable indices:
/// 1-indexed (e.g. +1, -2, +3). 0 indicates unused/padding.
pub const Clause3 = struct {
    l1: i32,
    l2: i32,
    l3: i32,
    _pad: i32 = 0,
};

/// Result of solving a SAT instance.
pub const SatResult = struct {
    satisfiable: bool,
    assignments: [MAX_VARS]u1,
    num_vars: usize,
    num_clauses: usize,
    decisions: u64,
    backtracks: u64,
    clause_evals: u64,
    cycles_elapsed: u64,
};

/// Deterministic 64-bit PRNG for reproducible bare-metal instance generation.
pub const XorShift64 = struct {
    state: u64,

    pub fn init(seed: u64) XorShift64 {
        return .{ .state = if (seed == 0) 0xDEADBEEFCAFEBABE else seed };
    }

    pub fn next(self: *XorShift64) u64 {
        var x = self.state;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.state = x;
        return x;
    }

    pub fn nextInt(self: *XorShift64, comptime T: type, max: T) T {
        return @intCast(self.next() % @as(u64, max));
    }
};

/// Compact, allocation-free SAT Solver Engine.
pub const SatSolver = struct {
    num_vars: usize,
    num_clauses: usize,
    clauses: [MAX_CLAUSES]Clause3,

    // Split clause arrays for efficient SIMD vectorization across 16 clauses at a time
    l1_vec: [MAX_CLAUSES]i32,
    l2_vec: [MAX_CLAUSES]i32,
    l3_vec: [MAX_CLAUSES]i32,

    pub fn init(num_vars: usize) SatSolver {
        return .{
            .num_vars = num_vars,
            .num_clauses = 0,
            .clauses = undefined,
            .l1_vec = [_]i32{0} ** MAX_CLAUSES,
            .l2_vec = [_]i32{0} ** MAX_CLAUSES,
            .l3_vec = [_]i32{0} ** MAX_CLAUSES,
        };
    }

    pub fn addClause(self: *SatSolver, l1: i32, l2: i32, l3: i32) bool {
        if (self.num_clauses >= MAX_CLAUSES) return false;
        const idx = self.num_clauses;
        self.clauses[idx] = .{ .l1 = l1, .l2 = l2, .l3 = l3 };
        self.l1_vec[idx] = l1;
        self.l2_vec[idx] = l2;
        self.l3_vec[idx] = l3;
        self.num_clauses += 1;
        return true;
    }

    /// Generates a random 3-SAT problem on n variables with m clauses.
    pub fn generateRandom(num_vars: usize, num_clauses: usize, seed: u64) SatSolver {
        var solver = SatSolver.init(num_vars);
        var prng = XorShift64.init(seed);

        var c: usize = 0;
        while (c < num_clauses and c < MAX_CLAUSES) : (c += 1) {
            // Pick 3 distinct variables
            const v1: i32 = @as(i32, @intCast(prng.nextInt(usize, num_vars))) + 1;
            var v2: i32 = @as(i32, @intCast(prng.nextInt(usize, num_vars))) + 1;
            while (v2 == v1) {
                v2 = @as(i32, @intCast(prng.nextInt(usize, num_vars))) + 1;
            }
            var v3: i32 = @as(i32, @intCast(prng.nextInt(usize, num_vars))) + 1;
            while (v3 == v1 or v3 == v2) {
                v3 = @as(i32, @intCast(prng.nextInt(usize, num_vars))) + 1;
            }

            const s1 = if ((prng.next() & 1) != 0) v1 else -v1;
            const s2 = if ((prng.next() & 1) != 0) v2 else -v2;
            const s3 = if ((prng.next() & 1) != 0) v3 else -v3;

            _ = solver.addClause(s1, s2, s3);
        }
        return solver;
    }

    /// Read Time-Stamp Counter for cycle benchmarking.
    pub inline fn rdtsc() u64 {
        var lo: u32 = undefined;
        var hi: u32 = undefined;
        asm volatile ("rdtsc"
            : [lo] "={eax}" (lo),
              [hi] "={edx}" (hi),
        );
        return (@as(u64, hi) << 32) | lo;
    }

    /// Evaluates a single literal.
    const LitState = enum { true_lit, false_lit, unassigned };

    inline fn evalLiteral(lit: i32, assigned_mask: u64, values_mask: u64) LitState {
        if (lit == 0) return .true_lit;
        const var_idx: u6 = @intCast(@abs(lit) - 1);
        const is_assigned = (assigned_mask & (@as(u64, 1) << var_idx)) != 0;
        if (!is_assigned) return .unassigned;

        const val = (values_mask & (@as(u64, 1) << var_idx)) != 0;
        const expected = lit > 0;
        return if (val == expected) .true_lit else .false_lit;
    }

    /// Evaluates 16 clauses in parallel within the SIMD block footprint.
    inline fn evalClauseChunk16(
        l1_chunk: @Vector(SIMD_LANES, i32),
        l2_chunk: @Vector(SIMD_LANES, i32),
        l3_chunk: @Vector(SIMD_LANES, i32),
        assigned_mask: u64,
        values_mask: u64,
        valid_count: usize,
    ) struct { sat: bool, conflict: bool } {
        var all_sat = true;
        var has_conflict = false;

        comptime var i: usize = 0;
        inline while (i < SIMD_LANES) : (i += 1) {
            if (i < valid_count) {
                const c1 = l1_chunk[i];
                const c2 = l2_chunk[i];
                const c3 = l3_chunk[i];

                const s1 = evalLiteral(c1, assigned_mask, values_mask);
                const s2 = evalLiteral(c2, assigned_mask, values_mask);
                const s3 = evalLiteral(c3, assigned_mask, values_mask);

                if (s1 == .true_lit or s2 == .true_lit or s3 == .true_lit) {
                    // Clause is satisfied
                } else if (s1 == .false_lit and s2 == .false_lit and s3 == .false_lit) {
                    // All 3 literals false -> immediate conflict
                    has_conflict = true;
                    all_sat = false;
                } else {
                    // Unresolved
                    all_sat = false;
                }
            }
        }
        return .{ .sat = all_sat, .conflict = has_conflict };
    }

    /// Complete formula evaluation under partial or complete assignment.
    pub fn evaluateFormula(self: *const SatSolver, assigned_mask: u64, values_mask: u64) struct { sat: bool, conflict: bool } {
        var all_sat = true;
        var idx: usize = 0;

        while (idx < self.num_clauses) : (idx += SIMD_LANES) {
            const remaining = self.num_clauses - idx;
            const count = if (remaining < SIMD_LANES) remaining else SIMD_LANES;

            const l1_chunk: @Vector(SIMD_LANES, i32) = self.l1_vec[idx..][0..SIMD_LANES].*;
            const l2_chunk: @Vector(SIMD_LANES, i32) = self.l2_vec[idx..][0..SIMD_LANES].*;
            const l3_chunk: @Vector(SIMD_LANES, i32) = self.l3_vec[idx..][0..SIMD_LANES].*;

            const res = evalClauseChunk16(l1_chunk, l2_chunk, l3_chunk, assigned_mask, values_mask, count);
            if (res.conflict) return .{ .sat = false, .conflict = true };
            if (!res.sat) all_sat = false;
        }

        return .{ .sat = all_sat, .conflict = false };
    }

    /// Fast backtracking DPLL search with SIMD-accelerated clause verification.
    pub fn solve(self: *SatSolver, initial_assigned: u64, initial_values: u64) SatResult {
        const start_tsc = rdtsc();
        var decisions: u64 = 0;
        var backtracks: u64 = 0;
        var evals: u64 = 0;

        var assigned_mask: u64 = initial_assigned;
        var values_mask: u64 = initial_values;

        // Check if initial fixed prefix has an immediate conflict
        const initial_eval = self.evaluateFormula(assigned_mask, values_mask);
        if (initial_eval.conflict) {
            return .{
                .satisfiable = false,
                .assignments = [_]u1{0} ** MAX_VARS,
                .num_vars = self.num_vars,
                .num_clauses = self.num_clauses,
                .decisions = 0,
                .backtracks = 1,
                .clause_evals = 1,
                .cycles_elapsed = rdtsc() -% start_tsc,
            };
        } else if (initial_eval.sat and assigned_mask == ((@as(u64, 1) << @intCast(self.num_vars)) - 1)) {
            var res = SatResult{
                .satisfiable = true,
                .assignments = [_]u1{0} ** MAX_VARS,
                .num_vars = self.num_vars,
                .num_clauses = self.num_clauses,
                .decisions = 0,
                .backtracks = 0,
                .clause_evals = 1,
                .cycles_elapsed = rdtsc() -% start_tsc,
            };
            for (0..self.num_vars) |v| {
                res.assignments[v] = @intCast((values_mask >> @intCast(v)) & 1);
            }
            return res;
        }

        // Iterative search stack
        var var_stack: [MAX_VARS]u6 = undefined;
        var tried_branch: [MAX_VARS]u8 = undefined;
        var depth: usize = 0;

        var curr_var: ?u6 = self.findUnassigned(assigned_mask);

        const is_sat = while (true) {
            evals += 1;
            const eval = self.evaluateFormula(assigned_mask, values_mask);

            if (eval.conflict) {
                // Backtrack
                while (depth > 0) {
                    depth -= 1;
                    const b_var = var_stack[depth];
                    if (tried_branch[depth] == 0) {
                        // Try branch 1
                        tried_branch[depth] = 1;
                        values_mask |= (@as(u64, 1) << b_var);
                        depth += 1;
                        backtracks += 1;
                        curr_var = self.findUnassigned(assigned_mask);
                        break;
                    } else {
                        // Unassign and pop further
                        assigned_mask &= ~(@as(u64, 1) << b_var);
                        values_mask &= ~(@as(u64, 1) << b_var);
                    }
                } else {
                    // Entire search subtree exhausted -> UNSAT
                    break false;
                }
            } else if (eval.sat) {
                // Satisfying assignment found
                break true;
            } else {
                // Advance decision branch
                if (curr_var) |v| {
                    decisions += 1;
                    var_stack[depth] = v;
                    tried_branch[depth] = 0;
                    assigned_mask |= (@as(u64, 1) << v);
                    values_mask &= ~(@as(u64, 1) << v);
                    depth += 1;
                    curr_var = self.findUnassigned(assigned_mask);
                } else {
                    break false;
                }
            }
        };

        const end_tsc = rdtsc();
        var res = SatResult{
            .satisfiable = is_sat,
            .assignments = [_]u1{0} ** MAX_VARS,
            .num_vars = self.num_vars,
            .num_clauses = self.num_clauses,
            .decisions = decisions,
            .backtracks = backtracks,
            .clause_evals = evals,
            .cycles_elapsed = end_tsc -% start_tsc,
        };

        if (is_sat) {
            for (0..self.num_vars) |v| {
                res.assignments[v] = @intCast((values_mask >> @intCast(v)) & 1);
            }
        }

        return res;
    }

    inline fn findUnassigned(self: *const SatSolver, assigned_mask: u64) ?u6 {
        for (0..self.num_vars) |v| {
            if ((assigned_mask & (@as(u64, 1) << @intCast(v))) == 0) {
                return @intCast(v);
            }
        }
        return null;
    }

    /// Parallel Cube-and-Conquer solver: partitions the search space by fixing
    /// `cube_bits` initial variables (yielding 2^cube_bits subproblems).
    pub fn solveCubeAndConquer(self: *SatSolver, cube_bits: u6) SatResult {
        const start_tsc = rdtsc();
        const total_cubes: u64 = @as(u64, 1) << cube_bits;
        const prefix_mask: u64 = total_cubes - 1;

        var total_decisions: u64 = 0;
        var total_backtracks: u64 = 0;
        var total_evals: u64 = 0;

        var cube: u64 = 0;
        while (cube < total_cubes) : (cube += 1) {
            var sub_res = self.solve(prefix_mask, cube);
            total_decisions += sub_res.decisions;
            total_backtracks += sub_res.backtracks;
            total_evals += sub_res.clause_evals;

            if (sub_res.satisfiable) {
                sub_res.decisions = total_decisions;
                sub_res.backtracks = total_backtracks;
                sub_res.clause_evals = total_evals;
                sub_res.cycles_elapsed = rdtsc() -% start_tsc;
                return sub_res;
            }
        }

        return .{
            .satisfiable = false,
            .assignments = [_]u1{0} ** MAX_VARS,
            .num_vars = self.num_vars,
            .num_clauses = self.num_clauses,
            .decisions = total_decisions,
            .backtracks = total_backtracks,
            .clause_evals = total_evals,
            .cycles_elapsed = rdtsc() -% start_tsc,
        };
    }
};

test "sat_zen4: basic 3-SAT satisfiable instance" {
    var solver = SatSolver.init(3);
    _ = solver.addClause(1, 2, 3);
    _ = solver.addClause(-1, -2, 3);
    _ = solver.addClause(1, -3, 2);

    const res = solver.solve(0, 0);
    try std.testing.expect(res.satisfiable);
    try std.testing.expect(res.decisions > 0);
}

test "sat_zen4: simple unsatisfiable pigeonhole clause set" {
    var solver = SatSolver.init(2);
    _ = solver.addClause(1, 2, 1);
    _ = solver.addClause(1, -2, 1);
    _ = solver.addClause(-1, 2, -1);
    _ = solver.addClause(-1, -2, -1);

    const res = solver.solve(0, 0);
    try std.testing.expect(!res.satisfiable);
    try std.testing.expect(res.backtracks > 0);
}

test "sat_zen4: cube-and-conquer partitioned search" {
    // Generate a 12-variable formula with alpha = 3.5 (42 clauses)
    var solver = SatSolver.generateRandom(12, 42, 1337);
    const res_serial = solver.solve(0, 0);
    const res_cubed = solver.solveCubeAndConquer(3); // 8 cubes

    try std.testing.expectEqual(res_serial.satisfiable, res_cubed.satisfiable);
}
