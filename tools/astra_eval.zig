//! Host-side stepping-stone evaluator for the Forge Astra curriculum.
//!
//!   zig build astra-eval -- --tasks tasks.jsonl --out results.jsonl [--vm path/to/astra-zig]
//!
//! One task per line: {"task_id":"..","candidate":"..","reference":"..","inputs":[3,10,-1]}
//! or, for other signatures, one argument list per call (an integer or an integer array each):
//!   "args":[[12,18],[7,0]]        -> print(solve(12, 18)) ...   fn solve(a: i32, b: i32) -> i32
//!   "args":[[[1,2,3]],[[5,-4]]]   -> print(solve([1, 2, 3])) ... fn solve(xs: [i32]) -> i32
//! The candidate and the reference each define `fn solve(..)` and no `main`. The harness appends its
//! own main that prints solve(x) for every hidden input, so a program that prints constants cannot
//! pass: the inputs stay with the caller (the Forge archive) and should be re-drawn per round.
//!
//! A candidate passes when it compiles (astrac.wasm), runs in Wick (1 page, fuel-capped), prints
//! exactly what the reference prints, and (with --vm) Astra's own VM prints the same. A Wick/VM
//! disagreement fails the candidate: a search that rewards fuel would otherwise farm miscompilations.
//! fuel_used is reported for tie-breaking only; `bin` (constructs + size) is the archive cell.

const std = @import("std");
const kaos = @import("kaos");
const sb = kaos.wasm.sandbox;

pub const Task = struct {
    task_id: []const u8 = "",
    candidate: []const u8,
    reference: []const u8,
    inputs: []const i64 = &.{},
    /// Overrides `inputs` when non-empty: one argument list per call.
    args: []const []const std.json.Value = &.{},
};

pub const Result = struct {
    task_id: []const u8,
    pass: bool,
    reason: []const u8,
    compile_exit: i64 = -1,
    compile_fuel: u64 = 0,
    run_fuel: u64 = 0,
    wasm_bytes: usize = 0,
    output: []const u8 = "",
    expected: []const u8 = "",
    /// null = VM not run (no --vm, or the candidate failed earlier)
    vm_match: ?bool = null,
    constructs: []const []const u8 = &.{},
    lines: usize = 0,
    bin: []const u8 = "",
};

/// candidate + "fn main() { print(solve(<call>)) ... }". Null when the source defines main or no solve.
pub fn buildProgram(a: std.mem.Allocator, src: []const u8, calls: []const []const u8) !?[]u8 {
    if (std.mem.indexOf(u8, src, "fn main") != null or std.mem.indexOf(u8, src, "fn solve(") == null) return null;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, src);
    try out.appendSlice(a, "\nfn main() {\n");
    for (calls) |c| try out.print(a, "    print(solve({s}))\n", .{c});
    try out.appendSlice(a, "}\n");
    return try out.toOwnedSlice(a);
}

/// The argument text of every call: `inputs` as single integers, or each `args` list rendered as
/// Astra literals ("12, 18", "[1, 2, 3]"). error.UnsupportedArg for anything but an integer or a
/// non-empty integer array (an empty literal has no element type).
pub fn renderCalls(a: std.mem.Allocator, task: Task) ![]const []const u8 {
    var calls: std.ArrayList([]const u8) = .empty;
    if (task.args.len == 0) {
        for (task.inputs) |x| try calls.append(a, try std.fmt.allocPrint(a, "{d}", .{x}));
        return calls.toOwnedSlice(a);
    }
    for (task.args) |list| {
        var s: std.ArrayList(u8) = .empty;
        for (list, 0..) |v, k| {
            if (k > 0) try s.appendSlice(a, ", ");
            switch (v) {
                .integer => |x| try s.print(a, "{d}", .{x}),
                .array => |arr| {
                    if (arr.items.len == 0) return error.UnsupportedArg;
                    try s.append(a, '[');
                    for (arr.items, 0..) |e, j| {
                        if (e != .integer) return error.UnsupportedArg;
                        if (j > 0) try s.appendSlice(a, ", ");
                        try s.print(a, "{d}", .{e.integer});
                    }
                    try s.append(a, ']');
                },
                else => return error.UnsupportedArg,
            }
        }
        try calls.append(a, try s.toOwnedSlice(a));
    }
    return calls.toOwnedSlice(a);
}

const KEYWORDS = [_][]const u8{ "for", "while", "if", "match", "struct", "enum", "let mut" };

/// Archive metadata: which constructs the source uses and its size bucket.
/// ponytail: lexical scan (keywords inside strings or comments count); a parser-based scan is the upgrade.
pub fn constructs(a: std.mem.Allocator, src: []const u8) !struct { list: []const []const u8, lines: usize, bin: []const u8 } {
    var list: std.ArrayList([]const u8) = .empty;
    for (KEYWORDS) |kw| {
        if (hasWord(src, kw)) try list.append(a, kw);
    }
    if (std.mem.indexOfScalar(u8, src, '[') != null) try list.append(a, "array");
    if (std.mem.indexOfScalar(u8, src, '|') != null) try list.append(a, "closure");
    var n_fn: usize = 0;
    var recursive = false;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, src, i, "fn ")) |p| : (i = p + 3) {
        if (p > 0 and isIdent(src[p - 1])) continue;
        n_fn += 1;
        var e = p + 3;
        while (e < src.len and isIdent(src[e])) e += 1;
        const name = src[p + 3 .. e];
        const open = std.mem.indexOfScalarPos(u8, src, e, '{') orelse continue;
        var depth: usize = 0;
        var close = open;
        while (close < src.len) : (close += 1) {
            if (src[close] == '{') depth += 1;
            if (src[close] == '}') {
                depth -= 1;
                if (depth == 0) break;
            }
        }
        // A call to itself inside its own body: `name(` not preceded by an identifier character.
        var q = open;
        while (std.mem.indexOfPos(u8, src[0..@min(close, src.len)], q, name)) |c| : (q = c + 1) {
            const after = c + name.len;
            if ((c == 0 or !isIdent(src[c - 1])) and after < src.len and src[after] == '(') recursive = true;
        }
    }
    if (recursive) try list.append(a, "recursion");
    if (n_fn > 1) try list.append(a, "helper_fn");

    var lines: usize = 0;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| {
        if (std.mem.trim(u8, l, " \t\r").len > 0) lines += 1;
    }
    const size = if (lines <= 10) "s" else if (lines <= 20) "m" else if (lines <= 40) "l" else "xl";
    var bin: std.ArrayList(u8) = .empty;
    for (list.items, 0..) |c, k| {
        if (k > 0) try bin.append(a, '+');
        try bin.appendSlice(a, c);
    }
    try bin.print(a, "|{s}", .{size});
    return .{ .list = try list.toOwnedSlice(a), .lines = lines, .bin = try bin.toOwnedSlice(a) };
}

fn isIdent(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn hasWord(src: []const u8, w: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, src, i, w)) |p| : (i = p + 1) {
        const before_ok = p == 0 or !isIdent(src[p - 1]);
        const after_ok = p + w.len >= src.len or !isIdent(src[p + w.len]);
        if (before_ok and after_ok) return true;
    }
    return false;
}

/// Astra's reference VM as a subprocess (the differential half of the judge).
pub const Vm = struct {
    io: std.Io,
    path: []const u8,
    tmp_path: []const u8,

    fn run(self: Vm, a: std.mem.Allocator, program: []const u8) ![]const u8 {
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = self.tmp_path, .data = program });
        const r = try std.process.run(a, self.io, .{ .argv = &.{ self.path, self.tmp_path } });
        return switch (r.term) {
            .exited => |code| if (code == 0) r.stdout else error.VmFailed,
            else => error.VmFailed,
        };
    }
};

/// `scratch` must hold one astraRun (8 MiB); `a` owns the strings in the Result.
pub fn evaluate(a: std.mem.Allocator, scratch: []u8, task: Task, vm: ?Vm) !Result {
    var res = Result{ .task_id = task.task_id, .pass = false, .reason = "" };
    const meta = try constructs(a, task.candidate);
    res.constructs = meta.list;
    res.lines = meta.lines;
    res.bin = meta.bin;
    const calls = renderCalls(a, task) catch |e| {
        if (e != error.UnsupportedArg) return e;
        res.reason = "args must be integers or non-empty integer arrays";
        return res;
    };
    if (calls.len == 0) {
        res.reason = "no hidden inputs";
        return res;
    }
    const ref_prog = (try buildProgram(a, task.reference, calls)) orelse {
        res.reason = "reference must define fn solve and no main";
        return res;
    };
    const cand_prog = (try buildProgram(a, task.candidate, calls)) orelse {
        res.reason = "candidate must define fn solve and no main";
        return res;
    };

    var wasm_buf: [64 * 1024]u8 = undefined;
    var out: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(scratch);
    const ref = sb.astraRun(fba.allocator(), ref_prog, &wasm_buf, &out);
    const ref_ok = ref.program != null and std.mem.eql(u8, ref.program.?.status, "ok");
    if (!ref_ok) {
        res.reason = "reference failed to compile or run";
        // Diagnostics for the seed author: compiler messages, or the trap name.
        res.expected = try a.dupe(u8, if (ref.program) |rp| rp.trap else ref.compile.output);
        return res;
    }
    res.expected = try a.dupe(u8, ref.program.?.output);

    fba.reset();
    const c = sb.astraRun(fba.allocator(), cand_prog, &wasm_buf, &out);
    res.compile_exit = c.compile.value;
    res.compile_fuel = c.compile.fuel_used;
    res.wasm_bytes = c.compile.emitted;
    const p = c.program orelse {
        res.reason = "compile failed";
        res.output = try a.dupe(u8, c.compile.output);
        return res;
    };
    res.run_fuel = p.fuel_used;
    res.output = try a.dupe(u8, p.output);
    if (!std.mem.eql(u8, p.status, "ok")) {
        res.reason = p.trap;
        return res;
    }
    if (!std.mem.eql(u8, res.output, res.expected)) {
        res.reason = "output differs from reference";
        return res;
    }
    if (vm) |v| {
        const vm_out = v.run(a, cand_prog) catch {
            res.vm_match = false;
            res.reason = "astra VM failed on a program Wick accepted";
            return res;
        };
        res.vm_match = std.mem.eql(u8, vm_out, res.output);
        if (!res.vm_match.?) {
            res.reason = "Wick and Astra VM disagree";
            return res;
        }
    }
    res.pass = true;
    res.reason = "pass";
    return res;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var tasks_path: ?[]const u8 = null;
    var out_path: []const u8 = "astra_eval_results.jsonl";
    var vm_path: ?[]const u8 = null;
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        if (std.mem.eql(u8, args[i], "--tasks")) tasks_path = args[i + 1] else if (std.mem.eql(u8, args[i], "--out")) out_path = args[i + 1] else if (std.mem.eql(u8, args[i], "--vm")) vm_path = args[i + 1] else break;
    }
    if (i != args.len or tasks_path == null) {
        std.debug.print("usage: astra-eval --tasks tasks.jsonl [--out results.jsonl] [--vm astra-zig]\n", .{});
        std.process.exit(2);
    }
    const gpa = init.gpa;
    const cwd = std.Io.Dir.cwd();
    const tasks = try cwd.readFileAlloc(init.io, tasks_path.?, gpa, .limited(256 * 1024 * 1024));
    defer gpa.free(tasks);
    const scratch = try gpa.alloc(u8, 8 * 1024 * 1024);
    defer gpa.free(scratch);
    // The VM reads the program from a file; keep it next to the results, not in the cwd.
    const tmp_path = try std.fmt.allocPrint(gpa, "{s}.candidate.astra", .{out_path});
    defer gpa.free(tmp_path);
    const vm: ?Vm = if (vm_path) |vp| .{ .io = init.io, .path = vp, .tmp_path = tmp_path } else null;

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var passed: usize = 0;
    var total: usize = 0;
    var lines = std.mem.splitScalar(u8, tasks, '\n');
    while (lines.next()) |line| {
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        total += 1;
        const res = if (std.json.parseFromSliceLeaky(Task, a, line, .{ .ignore_unknown_fields = true })) |task|
            try evaluate(a, scratch, task, vm)
        else |_|
            Result{ .task_id = "", .pass = false, .reason = "malformed task JSON" };
        if (res.pass) passed += 1;
        try out.print(gpa, "{f}\n", .{std.json.fmt(res, .{})});
    }
    try cwd.writeFile(init.io, .{ .sub_path = out_path, .data = out.items });
    std.debug.print("astra-eval: {d}/{d} passed -> {s}\n", .{ passed, total, out_path });
}

test "astra-eval: hidden-input driver rejects hardcoded answers and accepts a real equivalent" {
    const a = std.testing.allocator;
    const scratch = try std.heap.page_allocator.alloc(u8, 8 * 1024 * 1024);
    defer std.heap.page_allocator.free(scratch);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();

    const reference =
        \\fn solve(n: i32) -> i32 {
        \\    if n < 2 { return n }
        \\    return solve(n - 1) + solve(n - 2)
        \\}
    ;
    const iterative =
        \\fn solve(n: i32) -> i32 {
        \\    let mut a = 0
        \\    let mut b = 1
        \\    for i in 0..n {
        \\        let t = a + b
        \\        a = b
        \\        b = t
        \\    }
        \\    return a
        \\}
    ;
    const ok = try evaluate(aa, scratch, .{ .task_id = "fib", .candidate = iterative, .reference = reference, .inputs = &.{ 10, 1, 7 } }, null);
    try std.testing.expect(ok.pass);
    try std.testing.expectEqualStrings("55\n1\n13\n", ok.output);
    try std.testing.expect(ok.run_fuel > 0);
    try std.testing.expectEqualStrings("for+let mut|s", ok.bin);

    // Prints the answer for the one input a proposer might have seen: fails on the hidden ones.
    const hard = try evaluate(aa, scratch, .{ .candidate = "fn solve(n: i32) -> i32 { return 55 }", .reference = reference, .inputs = &.{ 10, 1, 7 } }, null);
    try std.testing.expect(!hard.pass);
    try std.testing.expectEqualStrings("output differs from reference", hard.reason);

    const own_main = try evaluate(aa, scratch, .{ .candidate = "fn solve(n: i32) -> i32 { return n }\nfn main() { print(55) }", .reference = reference, .inputs = &.{10} }, null);
    try std.testing.expectEqualStrings("candidate must define fn solve and no main", own_main.reason);

    const ref_meta = try constructs(aa, reference);
    try std.testing.expectEqualStrings("if+recursion|s", ref_meta.bin);
}

test "astra-eval: args drive two-argument and array signatures; cheats still fail" {
    const a = std.testing.allocator;
    const scratch = try std.heap.page_allocator.alloc(u8, 8 * 1024 * 1024);
    defer std.heap.page_allocator.free(scratch);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();

    const gcd_args = try std.json.parseFromSliceLeaky([]const []const std.json.Value, aa, "[[12, 18], [7, 0], [100, 75]]", .{});
    const gcd_ref =
        \\fn solve(a: i32, b: i32) -> i32 {
        \\    if b == 0 { return a }
        \\    return solve(b, a % b)
        \\}
    ;
    const gcd_iter =
        \\fn solve(a: i32, b: i32) -> i32 {
        \\    let mut x = a
        \\    let mut y = b
        \\    while y != 0 {
        \\        let t = x % y
        \\        x = y
        \\        y = t
        \\    }
        \\    return x
        \\}
    ;
    const g = try evaluate(aa, scratch, .{ .candidate = gcd_iter, .reference = gcd_ref, .args = gcd_args }, null);
    try std.testing.expect(g.pass);
    try std.testing.expectEqualStrings("6\n7\n25\n", g.output);
    const g_cheat = try evaluate(aa, scratch, .{ .candidate = "fn solve(a: i32, b: i32) -> i32 { return 6 }", .reference = gcd_ref, .args = gcd_args }, null);
    try std.testing.expectEqualStrings("output differs from reference", g_cheat.reason);

    const arr_args = try std.json.parseFromSliceLeaky([]const []const std.json.Value, aa, "[[[1, 2, 3]], [[5, -4]], [[9]]]", .{});
    const sum_ref =
        \\fn solve(xs: [i32]) -> i32 {
        \\    let mut s = 0
        \\    for x in xs {
        \\        s = s + x
        \\    }
        \\    return s
        \\}
    ;
    const sum_rec =
        \\fn total(xs: [i32], i: i32, n: i32) -> i32 {
        \\    if i == n { return 0 }
        \\    return xs[i] + total(xs, i + 1, n)
        \\}
        \\fn solve(xs: [i32]) -> i32 {
        \\    let mut n = 0
        \\    for x in xs {
        \\        n = n + 1
        \\    }
        \\    return total(xs, 0, n)
        \\}
    ;
    const s = try evaluate(aa, scratch, .{ .candidate = sum_rec, .reference = sum_ref, .args = arr_args }, null);
    try std.testing.expectEqualStrings("pass", s.reason);
    try std.testing.expectEqualStrings("6\n1\n9\n", s.output);
    try std.testing.expectEqualStrings("for+if+let mut+array+recursion+helper_fn|m", s.bin);

    const bad_args = try std.json.parseFromSliceLeaky([]const []const std.json.Value, aa, "[[[]]]", .{});
    const bad = try evaluate(aa, scratch, .{ .candidate = sum_ref, .reference = sum_ref, .args = bad_args }, null);
    try std.testing.expectEqualStrings("args must be integers or non-empty integer arrays", bad.reason);
}