//! Kyaotik's WebAssembly sandbox: the vendored wick interpreter (vendor/wick) behind the spec
//! validation gate (src/wasm/gate), plus the Kyaotik host functions a guest may import.
//!
//! One engine for every path that runs Wasm: kaos_wasm_run, kaos_subagent_spawn (wasm_hex),
//! POST /wasm/deploy, and extensions (ext.zig). wick provides the sandbox guards (fuel, call depth,
//! value stack, memory ceiling); the gate refuses invalid modules before wick sees them.
//!
//! Host imports for one-shot runs (module "kaos" or "env"):
//!   print(ptr, len)                                 append guest bytes to the captured output
//!   get_epoch() -> i32                              current chain height, or -5 when allow_epoch=false
//!   bfs_write(name_ptr, name_len, data_ptr, data_len) -> i32   bytes written, or -4 bad name / -5 failed / -6 over write_quota
//!   bfs_read(name_ptr, name_len, out_ptr, out_cap)  -> i32     bytes read, -2 not found, -4 bad name
//!   input_read(ptr, cap) -> i32                     next bytes of Host.input (0 at end)
//!   output_write(ptr, len) -> i32                   len appended to Host.output, -5 none / -6 full (nothing written)
//! Flow-only host imports (enabled ONLY when Host.allow_http == true; return -5 otherwise):
//!   http_fetch(m_ptr, m_len, u_ptr, u_len, b_ptr, b_len, out_ptr, out_cap) -> i32
//!   wall_time_sec() -> i64
//!   secret_read(name_ptr, name_len, out_ptr, out_cap) -> i32   reads /kos/secrets/<leaf> (-2 missing, -3 small, -4 bad name, -5 denied)
//! Forecast host import (enabled ONLY when Host.allow_forecast == true; return -5 otherwise):
//!   forecast(series_ptr, series_len, out_ptr, out_cap) -> i32   series_len is the f32 value count, the point forecast values land in out_ptr, -2 lane not loaded, -3 out too small, -4 bad series
//! bfs_* touch only /kos/sandbox/<scope>/<leaf>; a leaf is one path segment (no traversal).
//! A guest pointer outside its linear memory traps (TrapMemoryOutOfBounds).

const std = @import("std");
const wick = @import("wick");
const build_options = @import("build_options");
/// Spec validation gate (src/wasm/gate): wick does not validate, so every module is checked first.
pub const gate = @import("../wasm/gate/gate.zig");
const bfs_mod = @import("../bfs/fs.zig");
const http_client = @import("http_client.zig");
const timeseries_mod = if (build_options.timesfm) @import("timeseries.zig") else struct {};

/// 64 KiB linear-memory ceiling for one-shot runs (one page), matching the previous sandbox.
pub const MAX_PAGES: u32 = 1;
/// 512 KiB linear-memory ceiling for trusted KaOS-Flow WASM guests (8 pages).
pub const MAX_FLOW_PAGES: u32 = 8;
pub const FUEL: u64 = 10_000_000;
pub const FLOW_FUEL: u64 = 50_000_000;
pub const MAX_CALL_DEPTH: u32 = 512;
pub const VALUE_STACK_SLOTS: u32 = 16 * 1024;

var wasm_http_rx_buf: [8192]u8 = undefined;

/// A guest-supplied file or scope name: one path segment of 1..64 bytes, never "." or "..", no
/// separators, NUL, ':' or control characters.
pub fn isValidLeafName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64) return false;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    for (name) |c| {
        if (c == '/' or c == '\\' or c == ':' or c <= 0x1F or c == 0x7F) return false;
    }
    return true;
}

/// The guest bytes at (ptr, len), or OutOfBounds (a trap). Shared with the extension ABI.
pub fn guestSlice(instance: *wick.Instance, ptr_arg: u64, len_arg: u64) wick.Error![]u8 {
    const ptr: usize = @as(u32, @truncate(ptr_arg));
    const len: usize = @as(u32, @truncate(len_arg));
    if (ptr + len > instance.memory.len) return error.OutOfBounds;
    return instance.memory[ptr .. ptr + len];
}

/// What the guest may reach. No bfs = the bfs_* imports return -5 (unavailable).
pub const Host = struct {
    bfs: ?*bfs_mod.KaosBfs = null,
    /// Sandbox folder: /kos/sandbox/<scope>. Must pass isValidLeafName (run() checks).
    scope: []const u8 = "default",
    epoch: u64 = 0,
    /// false = get_epoch returns -5, so a run's result depends only on its input (reproducible).
    allow_epoch: bool = true,
    /// Flow-only capability: unlocks http_fetch, wall_time_sec, and secret_read (/kos/secrets/*).
    allow_http: bool = false,
    /// Flow-only capability: unlocks forecast (the TimesFM 2.5 lane).
    allow_forecast: bool = false,
    wall_time_sec: i64 = 0,
    http_hook: ?*const fn (method: []const u8, url: []const u8, body: []const u8, out: []u8) i32 = null,
    /// Max bytes bfs_write may store in one run.
    write_quota: usize = 256 * 1024,
    written: usize = 0,
    /// Bytes the guest pulls with input_read (e.g. source for astrac.wasm).
    input: []const u8 = "",
    input_pos: usize = 0,
    /// Caller buffer filled by output_write; Result.emitted is the length.
    output: []u8 = &.{},
    output_len: usize = 0,
    out: [4096]u8 = undefined,
    out_len: usize = 0,

    fn append(self: *Host, s: []const u8) void {
        const n = @min(s.len, self.out.len - self.out_len);
        @memcpy(self.out[self.out_len .. self.out_len + n], s[0..n]);
        self.out_len += n;
    }

    fn rootPath(self: *const Host, buf: []u8) ?[]const u8 {
        return std.fmt.bufPrint(buf, "/kos/sandbox/{s}", .{self.scope}) catch null;
    }
};

fn hostOf(instance: *wick.Instance) wick.Error!*Host {
    return @ptrCast(@alignCast(instance.user_data orelse return error.Trap));
}

fn ret(result: *u64, v: i32) void {
    result.* = @as(u32, @bitCast(v));
}

fn hostPrint(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    result.* = 0;
    if (args.len < 2) return error.Trap;
    (try hostOf(instance)).append(try guestSlice(instance, args[0], args[1]));
}

fn hostGetEpoch(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    _ = args;
    const host = try hostOf(instance);
    if (!host.allow_epoch) return ret(result, -5);
    ret(result, @truncate(@as(i64, @bitCast(host.epoch))));
}

fn hostInputRead(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 2) return error.Trap;
    const host = try hostOf(instance);
    const dst = try guestSlice(instance, args[0], args[1]);
    const n = @min(dst.len, host.input.len - host.input_pos);
    @memcpy(dst[0..n], host.input[host.input_pos..][0..n]);
    host.input_pos += n;
    ret(result, @intCast(n));
}

fn hostOutputWrite(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 2) return error.Trap;
    const host = try hostOf(instance);
    const src = try guestSlice(instance, args[0], args[1]);
    if (host.output.len == 0) return ret(result, -5);
    if (src.len > host.output.len - host.output_len) return ret(result, -6);
    @memcpy(host.output[host.output_len..][0..src.len], src);
    host.output_len += src.len;
    ret(result, @intCast(src.len));
}

fn hostBfsWrite(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 4) return error.Trap;
    const host = try hostOf(instance);
    const name = try guestSlice(instance, args[0], args[1]);
    const data = try guestSlice(instance, args[2], args[3]);
    if (!isValidLeafName(name)) return ret(result, -4);
    const bfs = host.bfs orelse return ret(result, -5);
    if (data.len > host.write_quota - host.written) return ret(result, -6);
    var root_buf: [96]u8 = undefined;
    const root = host.rootPath(&root_buf) orelse return ret(result, -4);
    _ = bfs.ensurePath(root) catch return ret(result, -5);
    _ = bfs.createFile(root, name, data) catch return ret(result, -5);
    host.written += data.len;
    ret(result, @intCast(data.len));
}

fn hostBfsRead(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 4) return error.Trap;
    const host = try hostOf(instance);
    const name = try guestSlice(instance, args[0], args[1]);
    const out = try guestSlice(instance, args[2], args[3]);
    if (!isValidLeafName(name)) return ret(result, -4);
    const bfs = host.bfs orelse return ret(result, -5);
    var root_buf: [96]u8 = undefined;
    const root = host.rootPath(&root_buf) orelse return ret(result, -4);
    var path_buf: [192]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ root, name }) catch return ret(result, -4);
    const inode = bfs.lookup(path) orelse return ret(result, -2);
    const data = inode.getData();
    const n = @min(data.len, out.len);
    @memcpy(out[0..n], data[0..n]);
    ret(result, @intCast(n));
}

fn hostHttpFetch(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 8) return error.Trap;
    const host = try hostOf(instance);
    const method = try guestSlice(instance, args[0], args[1]);
    const url = try guestSlice(instance, args[2], args[3]);
    const body = try guestSlice(instance, args[4], args[5]);
    const out = try guestSlice(instance, args[6], args[7]);
    if (!host.allow_http) return ret(result, -5);
    if (!std.mem.eql(u8, method, "GET") and !std.mem.eql(u8, method, "POST") and !std.mem.eql(u8, method, "PUT")) {
        return ret(result, -4);
    }
    if (url.len == 0 or url.len > 512) return ret(result, -4);
    if (host.http_hook) |hook| {
        return ret(result, hook(method, url, body, out));
    }
    const fres = http_client.fetchUrlWithHeaders(url, method, "", body, &wasm_http_rx_buf);
    const n = @min(fres.body_len, out.len);
    if (n > 0) @memcpy(out[0..n], wasm_http_rx_buf[0..n]);
    if (fres.status_code >= 200 and fres.status_code < 400) return ret(result, @intCast(n));
    if (fres.status_code > 0) return ret(result, -@as(i32, fres.status_code));
    ret(result, -1);
}

fn hostWallTimeSec(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    _ = args;
    const host = try hostOf(instance);
    if (!host.allow_http) {
        result.* = @bitCast(@as(i64, -5));
        return;
    }
    result.* = @bitCast(host.wall_time_sec);
}

fn hostSecretRead(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 4) return error.Trap;
    const host = try hostOf(instance);
    const name = try guestSlice(instance, args[0], args[1]);
    const out = try guestSlice(instance, args[2], args[3]);
    if (!host.allow_http) return ret(result, -5);
    if (!isValidLeafName(name)) return ret(result, -4);
    const bfs = host.bfs orelse return ret(result, -5);
    var path_buf: [128]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "/kos/secrets/{s}", .{name}) catch return ret(result, -4);
    const inode = bfs.lookup(path) orelse return ret(result, -2);
    if (inode.node_type != .File) return ret(result, -2);
    const sval = std.mem.trimEnd(u8, inode.getData(), "\r\n");
    if (sval.len > out.len) return ret(result, -3);
    @memcpy(out[0..sval.len], sval);
    ret(result, @intCast(sval.len));
}

/// Runs the TimesFM 2.5 lane for a guest and copies the point forecast into the guest memory.
fn forecastLane(instance: *wick.Instance, args: []const u64) i32 {
    const count = args[1];
    if (count == 0 or count > timeseries_mod.MAX_SERIES) return -4;
    const bytes = std.math.mul(usize, count, 4) catch return -4;
    const series_bytes = guestSlice(instance, args[0], bytes) catch return -4;
    const out = guestSlice(instance, args[2], args[3]) catch return -4;
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const bits = std.mem.readInt(u32, @ptrCast(series_bytes[i * 4 ..][0..4]), .little);
        timeseries_mod.series_buf[i] = @bitCast(bits);
    }
    if (!timeseries_mod.ready) return -2;
    const h = timeseries_mod.forecastSeries(timeseries_mod.series_buf[0..count], 0) catch return -1;
    if (out.len < h * 4) return -3;
    for (timeseries_mod.point_buf[0..h], 0..) |v, j| {
        std.mem.writeInt(u32, @ptrCast(out[j * 4 ..][0..4]), @bitCast(v), .little);
    }
    return @intCast(h);
}

fn hostForecast(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 4) return error.Trap;
    const host = try hostOf(instance);
    if (!host.allow_forecast) return ret(result, -5);
    var code: i32 = -5;
    if (build_options.timesfm) {
        code = forecastLane(instance, args);
    }
    ret(result, code);
}

const HOST_IMPORTS = blk: {
    const fns = [_]struct { []const u8, wick.HostFn }{
        .{ "print", hostPrint },
        .{ "get_epoch", hostGetEpoch },
        .{ "bfs_write", hostBfsWrite },
        .{ "bfs_read", hostBfsRead },
        .{ "input_read", hostInputRead },
        .{ "output_write", hostOutputWrite },
        .{ "http_fetch", hostHttpFetch },
        .{ "wall_time_sec", hostWallTimeSec },
        .{ "secret_read", hostSecretRead },
        .{ "forecast", hostForecast },
    };
    var out: [fns.len * 2]wick.HostImport = undefined;
    for (fns, 0..) |f, i| {
        out[2 * i] = .{ .module_name = "kaos", .field_name = f[0], .func = f[1] };
        out[2 * i + 1] = .{ .module_name = "env", .field_name = f[0], .func = f[1] };
    }
    break :blk out;
};

pub const Result = struct {
    /// "ok" (ran to completion), "trapped", or "error" (refused before running; see load_error)
    status: []const u8,
    /// Kyaotik trap string, or "none"
    trap: []const u8 = "none",
    entry_buf: [64]u8 = undefined,
    entry_len: usize = 0,
    /// The entry's first result (0 when it returns nothing or trapped)
    value: i64 = 0,
    has_value: bool = false,
    output: []const u8 = "",
    fuel_used: u64 = 0,
    memory_bytes: usize = 0,
    /// Bytes output_write placed in Options.host.output
    emitted: usize = 0,
    load_error: ?[]const u8 = null,

    pub fn entry(self: *const Result) []const u8 {
        return self.entry_buf[0..self.entry_len];
    }

    fn refused(msg: []const u8) Result {
        return .{ .status = "error", .load_error = msg };
    }
};

/// Maps a wick error to a stable Kyaotik trap string (the names the original VM used).
pub fn trapName(e: wick.Error) []const u8 {
    return switch (e) {
        error.OutOfFuel => "TrapOutOfFuel",
        error.CallDepthExceeded => "TrapCallStackExceeded",
        error.OutOfBounds => "TrapMemoryOutOfBounds",
        error.DivideByZero => "TrapDivideByZero",
        error.IntegerOverflow => "TrapIntegerOverflow",
        error.StackUnderflow => "TrapStackUnderflow",
        error.Trap => "TrapUnreachable",
        else => "Trap",
    };
}

pub fn validationMessage(e: anyerror) []const u8 {
    return switch (e) {
        error.TypeMismatch => "module failed validation: type mismatch",
        error.StackUnderflow => "module failed validation: operand stack underflow",
        error.UnknownLabel, error.UnknownFunction, error.UnknownLocal, error.UnknownGlobal, error.UnknownType, error.UnknownTable, error.UnknownMemory, error.UnknownData, error.UnknownElem => "module failed validation: reference to something that does not exist",
        error.ImmutableGlobal => "module failed validation: write to an immutable global",
        error.InvalidAlignment => "module failed validation: invalid memory alignment",
        error.UnsupportedOpcode => "module uses an instruction outside WebAssembly 1.0 + supported extensions",
        else => "module failed validation: malformed or invalid WebAssembly",
    };
}

/// Maps a decode/instantiate error to a human message (status "error").
pub fn loadErrorName(e: anyerror) []const u8 {
    return switch (e) {
        error.OutOfBounds => "MemoryLimitExceeded or DataSegmentOutOfBounds",
        error.UnknownImport => "module imports a function Kyaotik does not provide",
        error.InvalidModule, error.InvalidSection => "invalid or malformed WebAssembly module",
        error.UnsupportedOp => "module uses an unsupported instruction",
        error.OutOfMemory => "out of memory decoding the module",
        else => @errorName(e),
    };
}

pub const Entry = union(enum) {
    /// `main`, else `_start` (kaos_wasm_run, subagents)
    main_or_start,
    /// `_start`, else `main`, else the first exported function (POST /wasm/deploy)
    start_main_or_first,
    /// exactly this export
    named: []const u8,
};

pub const Options = struct {
    host: Host = .{},
    entry: Entry = .main_or_start,
    fuel: u64 = FUEL,
    /// Linear-memory ceiling. Only trusted built-ins (astrac.wasm) raise it; never from a request.
    max_pages: u32 = MAX_PAGES,
};

fn findEntry(module: *const wick.Module, policy: Entry) ?struct { idx: u32, name: []const u8 } {
    const order: []const []const u8 = switch (policy) {
        .main_or_start => &.{ "main", "_start" },
        .start_main_or_first => &.{ "_start", "main" },
        .named => |n| &.{n},
    };
    for (order) |n| if (module.findExport(n, .func)) |i| return .{ .idx = i, .name = n };
    if (policy == .start_main_or_first) {
        for (module.exports) |e| if (e.kind == .func) return .{ .idx = e.index, .name = e.name };
    }
    return null;
}

/// Validates, instantiates and runs `bytes` once. The caller owns `alloc`; everything allocated
/// here is freed before returning (output is copied into `out_copy`).
pub fn run(alloc: std.mem.Allocator, bytes: []const u8, out_copy: []u8, opts: Options) Result {
    var host = opts.host;
    host.out_len = 0;
    host.written = 0;
    host.input_pos = 0;
    host.output_len = 0;
    if (!isValidLeafName(host.scope)) return Result.refused("invalid sandbox scope: leaf name required");

    // Untrusted code: structural parse + the spec's type validation before the interpreter sees it.
    // Official suite (core 1.0 + extensions): invalid modules accepted 628 -> 0, malformed 576 -> 4.
    gate.check(alloc, bytes) catch |e| return Result.refused(validationMessage(e));
    var module = wick.decode(alloc, bytes) catch |e| return Result.refused(loadErrorName(e));
    defer module.deinit();

    // Refused before instantiation, so the instantiate-time OutOfBounds below is unambiguously an
    // out-of-range data segment.
    if (module.memory) |md| {
        if (md.min_pages > opts.max_pages) return Result.refused("MemoryLimitExceeded");
    }

    const limits = wick.Limits{
        .fuel = opts.fuel,
        .max_call_depth = MAX_CALL_DEPTH,
        .max_value_stack = VALUE_STACK_SLOTS,
        .max_memory_pages = opts.max_pages,
    };
    var inst = wick.instantiateWithLimits(alloc, &module, &HOST_IMPORTS, &host, limits) catch |e| {
        return Result.refused(if (e == error.OutOfBounds) "DataSegmentOutOfBounds" else loadErrorName(e));
    };
    defer inst.deinit();

    const ent = findEntry(&module, opts.entry) orelse return Result.refused("no exported 'main' or '_start' function");
    var res = Result{ .status = "ok", .memory_bytes = inst.memory.len };
    res.entry_len = @min(ent.name.len, res.entry_buf.len);
    @memcpy(res.entry_buf[0..res.entry_len], ent.name[0..res.entry_len]);

    var results: [8]u64 = undefined;
    const n_results: usize = if (module.funcTypeOf(ent.idx)) |ft| ft.results.len else 0;
    const rc = @min(n_results, results.len);
    if (wick.invoke(&inst, ent.idx, &.{}, results[0..rc])) |_| {
        if (rc > 0) {
            const ft = module.funcTypeOf(ent.idx).?;
            res.has_value = true;
            res.value = switch (ft.results[0]) {
                .i32 => @as(i32, @bitCast(@as(u32, @truncate(results[0])))),
                else => @bitCast(results[0]),
            };
        }
    } else |e| {
        res.status = "trapped";
        res.trap = trapName(e);
    }
    if (inst.limits.fuel) |f| res.fuel_used = f - (inst.fuel_remaining orelse f);
    res.emitted = host.output_len;

    const n = @min(host.out_len, out_copy.len);
    @memcpy(out_copy[0..n], host.out[0..n]);
    res.output = out_copy[0..n];
    return res;
}

/// The Astra compiler (astra/zig src/wasm_main.zig) as a Wasm guest. main() reads source with
/// input_read, writes the module with output_write, returns 0 ok / 1 empty / 2 parse / 3 OOM /
/// 4 type error / 5 unsupported by the Wasm emitter. Its panics are Wasm traps here, never kernel panics.
pub const astrac = @embedFile("../wasm/astrac.wasm");
pub const ASTRAC_PAGES: u32 = 32;
pub const ASTRAC_FUEL: u64 = 20_000_000;
/// astrac's source buffer; longer input would be silently truncated, so it is refused.
pub const ASTRA_MAX_SOURCE: usize = 64 * 1024;

pub const AstraResult = struct {
    /// Compiler run. value = exit code; output = diagnostics (valid only when `program` is null).
    compile: Result,
    /// The emitted program's run, or null when compilation failed.
    program: ?Result = null,
};

/// Compiles `source` with astrac.wasm (32 pages), then runs the emitted module as an untrusted
/// guest: gate check, 1 page, no epoch, no bfs. `wasm_buf` receives the module.
pub fn astraRun(alloc: std.mem.Allocator, source: []const u8, wasm_buf: []u8, out_copy: []u8) AstraResult {
    if (source.len > ASTRA_MAX_SOURCE) return .{ .compile = Result.refused("source exceeds 64 KiB") };
    const c = run(alloc, astrac, out_copy, .{
        .max_pages = ASTRAC_PAGES,
        .fuel = ASTRAC_FUEL,
        .host = .{ .input = source, .output = wasm_buf, .allow_epoch = false },
    });
    if (!std.mem.eql(u8, c.status, "ok") or c.value != 0) return .{ .compile = c };
    return .{ .compile = c, .program = run(alloc, wasm_buf[0..c.emitted], out_copy, .{ .host = .{ .allow_epoch = false } }) };
}
