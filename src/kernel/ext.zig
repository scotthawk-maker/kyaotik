//! Kyaotik extensions v1 (docs/EXTENSION_SPEC_v1_DRAFT.md): signed, capability-limited WebAssembly
//! packages that add tools to a node without touching the core.
//!
//! Package (.kext): a Wasm module with a `kaos.manifest` custom section (JSON) and, optionally, a
//! final `kaos.sig` custom section = 32-byte Ed25519 public key ++ 64-byte signature over every byte
//! before that section. Unsigned packages install as `"signed":false` (the owner's own node, D3);
//! a signed package must verify AND its key must be in the node's trust list.
//!
//! Runtime: up to MAX_EXT persistent instances, each in its own fixed arena (never the kernel's bump
//! heap), running on the same gate + wick engine as kaos_wasm_run, importing only the `kaos.*` ABI
//! below; every privileged import checks the manifest's capabilities first.
//!
//! ABI v1 imports (module "kaos"); pointers are offsets into the extension's memory, every
//! (ptr, len) is bounds-checked (outside memory = trap). Returns >= 0 success, else -1 not
//! permitted, -2 not found, -3 buffer too small, -4 invalid argument, -5 storage/quota/unavailable.
//!   log(ptr, len)                                   always
//!   time_ms() -> i64        monotonic ms            always
//!   wall_time() -> i64      unix seconds            always
//!   result(ptr, len)        sets the tool's JSON    always
//!   sys_read(view_ptr, view_len, out_ptr, out_cap) -> i32     sys.read:<view>
//!   fs_read(path_ptr, path_len, out_ptr, out_cap)  -> i32     fs.read:<subdir>
//!   fs_write(path_ptr, path_len, data_ptr, data_len) -> i32   fs.write:<subdir>
//!   random(out_ptr, len) -> i32                               random
//!   fan_set(channel, duty) -> i32   duty applied (core floor / hot override), act.fan:<channel>
//!   fan_release(channel) -> i32     hand the fan back to the core governor now, act.fan:<channel>
//! A fan_set holds the fan for thermal.LEASE_MS; refresh it (e.g. every tick) or it returns to the
//! governor by itself, so a crashed, disabled or removed extension can never leave a fan pinned.
//! fs paths are "<subdir>/<file>", stored under /kos/ext/<name>/<subdir>/<file>.
//! Exports: memory, kaos_tool_<tool>(args_ptr, args_len) -> i32 (0 = ok), optional
//! kaos_alloc(size) -> ptr (needed to receive non-empty args), kaos_init() -> i32, kaos_tick() -> i32.

const std = @import("std");
const wick = @import("wick");
const sandbox = @import("wasm_wick.zig");
const kexec_sign = @import("kexec_sign.zig");
const bfs_mod = @import("../bfs/fs.zig");
const cpuid = @import("cpuid.zig");
const time_mod = @import("time.zig");
const thermal = @import("thermal.zig");

pub const ABI_VERSION: u32 = 1;
pub const MAX_EXT = 4;
/// ponytail: a package is one BFS file (16 KiB); split into multiple files when an extension needs more.
pub const MAX_PACKAGE: usize = 16384;
const ARENA_BYTES = 2 * 1024 * 1024;
/// Node policy caps on what a manifest may request
pub const POLICY_MAX_PAGES: u32 = 16; // 1 MiB linear memory
pub const POLICY_MAX_FUEL: u64 = 50_000_000;
pub const POLICY_MAX_STORAGE_KB: u32 = 4096;
pub const MIN_TICK_MS: u32 = 100;
const EXT_ROOT = "/kos/ext";
const TRUST_FILE = "/kos/ext/trust";
const LOG_BYTES = 2048;
const RESULT_BYTES = 8192;
/// Failure policy: this many traps within TRAP_WINDOW_MS disables the extension
const TRAP_LIMIT = 5;
const TRAP_WINDOW_MS: u64 = 10 * 60 * 1000;

pub const Error = error{
    PackageTooLarge,
    NotWasm,
    NoManifest,
    BadSignatureSection,
    SignatureInvalid,
    UntrustedSigner,
    ManifestInvalid,
    BadName,
    UnsupportedAbi,
    UnknownCapability,
    MissingToolExport,
    ToolNameClash,
    NoFreeSlot,
    ModuleInvalid,
    InstantiateFailed,
    MemoryTooLarge,
    NotInstalled,
};

pub fn errorMessage(e: anyerror) []const u8 {
    return switch (e) {
        error.PackageTooLarge => "package exceeds 16384 bytes",
        error.NotWasm => "not a WebAssembly module",
        error.NoManifest => "no kaos.manifest custom section",
        error.BadSignatureSection => "kaos.sig must be the last section: 32-byte key + 64-byte signature",
        error.SignatureInvalid => "signature does not verify",
        error.UntrustedSigner => "signed by a key this node does not trust (kaos_ext trust_add)",
        error.ManifestInvalid => "manifest is not valid JSON for ABI v1 (unknown fields are rejected)",
        error.BadName => "name must be [a-z0-9_]{1,24}; tool names [a-z0-9_]{1,32}",
        error.UnsupportedAbi => "unsupported abi (this kernel supports abi 1)",
        error.UnknownCapability => "unknown or unavailable capability (v1: sys.read:<view>, fs.read:<dir>, fs.write:<dir>, random, tick:<ms>=100+, act.fan:<2-5>)",
        error.MissingToolExport => "a manifest tool has no kaos_tool_<name> export",
        error.ToolNameClash => "a tool name clashes with another installed extension",
        error.NoFreeSlot => "all extension slots are in use (remove one first)",
        error.ModuleInvalid => "module failed validation",
        error.InstantiateFailed => "module could not be instantiated (unknown import, or data out of range)",
        error.MemoryTooLarge => "module's initial memory exceeds its limit",
        error.NotInstalled => "no such extension",
        else => @errorName(e),
    };
}

// ---------------------------------------------------------------------------------------------
// Package format
// ---------------------------------------------------------------------------------------------

pub const Package = struct {
    manifest_json: []const u8,
    /// Bytes covered by the signature (everything before the kaos.sig section)
    signed_len: usize,
    key: ?[32]u8 = null,
    sig: [64]u8 = undefined,
};

fn readUleb(bytes: []const u8, pos: *usize) ?u32 {
    var result: u32 = 0;
    var shift: u5 = 0;
    while (pos.* < bytes.len) {
        const b = bytes[pos.*];
        pos.* += 1;
        result |= @as(u32, b & 0x7F) << shift;
        if (b & 0x80 == 0) return result;
        if (shift >= 28) return null;
        shift += 7;
    }
    return null;
}

pub fn parsePackage(bytes: []const u8) Error!Package {
    if (bytes.len > MAX_PACKAGE) return error.PackageTooLarge;
    if (bytes.len < 8 or !std.mem.eql(u8, bytes[0..4], "\x00asm")) return error.NotWasm;
    var pkg = Package{ .manifest_json = "", .signed_len = bytes.len };
    var found_manifest = false;
    var pos: usize = 8;
    while (pos < bytes.len) {
        const section_start = pos;
        const id = bytes[pos];
        pos += 1;
        const size = readUleb(bytes, &pos) orelse return error.NotWasm;
        if (size > bytes.len - pos) return error.NotWasm;
        const end = pos + size;
        if (id == 0) {
            var p = pos;
            const name_len = readUleb(bytes, &p) orelse return error.NotWasm;
            if (name_len > end - p) return error.NotWasm;
            const name = bytes[p .. p + name_len];
            const payload = bytes[p + name_len .. end];
            if (std.mem.eql(u8, name, "kaos.manifest")) {
                pkg.manifest_json = payload;
                found_manifest = true;
            } else if (std.mem.eql(u8, name, "kaos.sig")) {
                if (end != bytes.len or payload.len != 96) return error.BadSignatureSection;
                pkg.key = payload[0..32].*;
                pkg.sig = payload[32..96].*;
                pkg.signed_len = section_start;
            }
        }
        pos = end;
    }
    if (!found_manifest) return error.NoManifest;
    return pkg;
}

// ---------------------------------------------------------------------------------------------
// Manifest
// ---------------------------------------------------------------------------------------------

pub const Manifest = struct {
    name: []const u8,
    version: []const u8,
    abi: u32,
    description: []const u8 = "",
    author: []const u8 = "",
    license: []const u8 = "",
    capabilities: []const []const u8 = &.{},
    tools: []const Tool = &.{},
    limits: Limits = .{},

    pub const Tool = struct {
        name: []const u8,
        description: []const u8 = "",
        input_schema: std.json.Value = .null,
    };
    pub const Limits = struct {
        memory_kb: u32 = 64,
        fuel_per_call: u64 = 2_000_000,
        storage_kb: u32 = 1024,
    };
};

fn validIdent(s: []const u8, max: usize) bool {
    if (s.len == 0 or s.len > max) return false;
    for (s) |c| if (!(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '_')) return false;
    return true;
}

fn capArg(cap: []const u8, kind: []const u8) ?[]const u8 {
    if (cap.len <= kind.len or !std.mem.startsWith(u8, cap, kind) or cap[kind.len] != ':') return null;
    return cap[kind.len + 1 ..];
}

/// The tick period a capability set requests, 0 if none.
fn tickMs(caps: []const []const u8) u32 {
    for (caps) |c| if (capArg(c, "tick")) |a| return std.fmt.parseInt(u32, a, 10) catch 0;
    return 0;
}

/// "2".."5" -> the fan channel
fn fanChannel(a: []const u8) ?u8 {
    const ch = std.fmt.parseInt(u8, a, 10) catch return null;
    return if (ch >= 2 and ch <= 5) ch else null;
}

fn validateManifest(m: *const Manifest) Error!void {
    if (!validIdent(m.name, 24)) return error.BadName;
    if (m.abi != ABI_VERSION) return error.UnsupportedAbi;
    for (m.capabilities) |c| {
        const ok = std.mem.eql(u8, c, "random") or
            (if (capArg(c, "tick")) |a| (std.fmt.parseInt(u32, a, 10) catch 0) >= MIN_TICK_MS else false) or
            (if (capArg(c, "sys.read")) |a| sandbox.isValidLeafName(a) else false) or
            (if (capArg(c, "fs.read")) |a| sandbox.isValidLeafName(a) else false) or
            (if (capArg(c, "fs.write")) |a| sandbox.isValidLeafName(a) else false) or
            (if (capArg(c, "act.fan")) |a| fanChannel(a) != null else false);
        if (!ok) return error.UnknownCapability;
    }
    for (m.tools) |t| if (!validIdent(t.name, 32)) return error.BadName;
}

fn parseManifest(alloc: std.mem.Allocator, json: []const u8) Error!Manifest {
    const m = std.json.parseFromSliceLeaky(Manifest, alloc, json, .{}) catch return error.ManifestInvalid;
    try validateManifest(&m);
    return m;
}

// ---------------------------------------------------------------------------------------------
// Trust list: /kos/ext/trust, one 64-hex Ed25519 public key per line
// ---------------------------------------------------------------------------------------------

pub fn isTrusted(bfs: *bfs_mod.KaosBfs, key: [32]u8) bool {
    const hex = std.fmt.bytesToHex(key, .lower);
    const data = (bfs.lookup(TRUST_FILE) orelse return false).getData();
    var it = std.mem.tokenizeAny(u8, data, "\r\n");
    while (it.next()) |line| if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, line, " "), &hex)) return true;
    return false;
}

pub fn parseKeyHex(hex_in: []const u8) ?[32]u8 {
    const hex = std.mem.trim(u8, hex_in, " \r\n\t");
    if (hex.len != 64) return null;
    var key: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&key, hex) catch return null;
    return key;
}

/// Adds (`add` = true) or removes a key. Returns false if the list would overflow a BFS file.
pub fn setTrust(bfs: *bfs_mod.KaosBfs, key: [32]u8, add: bool) bool {
    const hex = std.fmt.bytesToHex(key, .lower);
    var buf: [4096]u8 = undefined;
    var n: usize = 0;
    if (bfs.lookup(TRUST_FILE)) |in| {
        var it = std.mem.tokenizeAny(u8, in.getData(), "\r\n");
        while (it.next()) |line| {
            const k = std.mem.trim(u8, line, " ");
            if (k.len == 0 or std.ascii.eqlIgnoreCase(k, &hex)) continue;
            if (n + k.len + 1 > buf.len) return false;
            @memcpy(buf[n .. n + k.len], k);
            buf[n + k.len] = '\n';
            n += k.len + 1;
        }
    }
    if (add) {
        if (n + hex.len + 1 > buf.len) return false;
        @memcpy(buf[n .. n + hex.len], &hex);
        buf[n + hex.len] = '\n';
        n += hex.len + 1;
    }
    _ = bfs.createFile(EXT_ROOT, "trust", buf[0..n]) catch return false;
    return true;
}

// ---------------------------------------------------------------------------------------------
// Runtime
// ---------------------------------------------------------------------------------------------

/// Reads a /kos/sys view's JSON into `out`, returning its length (null = no such view; a length
/// larger than out.len = buffer too small). Set by the HTTP server, which owns the views.
pub var sys_reader: ?*const fn (view: []const u8, out: []u8) ?usize = null;

pub const State = enum { running, disabled, failed };

pub const Slot = struct {
    used: bool = false,
    fba: std.heap.FixedBufferAllocator = undefined,
    package: []const u8 = "",
    manifest: Manifest = undefined,
    module: wick.Module = undefined,
    inst: wick.Instance = undefined,
    bfs: *bfs_mod.KaosBfs = undefined,
    signed: bool = false,
    signer: [16]u8 = undefined,
    state: State = .running,
    reason: []const u8 = "",
    tick_ms: u32 = 0,
    next_tick_ms: u64 = 0,
    // Accounting (visible in /kos/sys/ext)
    calls: u64 = 0,
    traps: u64 = 0,
    refusals: u64 = 0,
    ticks: u64 = 0,
    fuel_used: u64 = 0,
    fan_sets: u64 = 0,
    last_trap: []const u8 = "none",
    trap_times: [TRAP_LIMIT]u64 = [_]u64{0} ** TRAP_LIMIT,
    trap_idx: usize = 0,
    // Per-call output
    result: [RESULT_BYTES]u8 = undefined,
    result_len: usize = 0,
    log: [LOG_BYTES]u8 = undefined,
    log_len: usize = 0,

    pub fn name(self: *const Slot) []const u8 {
        return self.manifest.name;
    }

    fn hasCap(self: *const Slot, kind: []const u8, arg: []const u8) bool {
        for (self.manifest.capabilities) |c| {
            if (capArg(c, kind)) |a| if (std.mem.eql(u8, a, arg)) return true;
        }
        return false;
    }

    fn hasFlag(self: *const Slot, cap: []const u8) bool {
        for (self.manifest.capabilities) |c| if (std.mem.eql(u8, c, cap)) return true;
        return false;
    }

    fn appendLog(self: *Slot, s: []const u8) void {
        // Keep the newest LOG_BYTES: drop the oldest bytes when full
        if (s.len >= LOG_BYTES) {
            @memcpy(&self.log, s[s.len - LOG_BYTES ..]);
            self.log_len = LOG_BYTES;
            return;
        }
        if (self.log_len + s.len > LOG_BYTES) {
            const drop = self.log_len + s.len - LOG_BYTES;
            std.mem.copyForwards(u8, self.log[0 .. self.log_len - drop], self.log[drop..self.log_len]);
            self.log_len -= drop;
        }
        @memcpy(self.log[self.log_len .. self.log_len + s.len], s);
        self.log_len += s.len;
    }

    pub fn storageBytes(self: *Slot) usize {
        var dir_buf: [64]u8 = undefined;
        const dir_path = std.fmt.bufPrint(&dir_buf, EXT_ROOT ++ "/{s}", .{self.name()}) catch return 0;
        const dir = self.bfs.lookup(dir_path) orelse return 0;
        var total: usize = 0;
        var it = self.bfs.childIterator(dir);
        while (it.next()) |sub| {
            if (sub.node_type != .Directory) continue; // package.kext and flags are not user data
            var files = self.bfs.childIterator(sub);
            while (files.next()) |f| total += f.getData().len;
        }
        return total;
    }

    fn noteTrap(self: *Slot, trap: []const u8, now_ms: u64) void {
        self.traps += 1;
        self.last_trap = trap;
        self.trap_times[self.trap_idx] = now_ms;
        self.trap_idx = (self.trap_idx + 1) % TRAP_LIMIT;
        // The oldest of the last TRAP_LIMIT traps is the slot about to be overwritten
        const oldest = self.trap_times[self.trap_idx];
        if (self.traps >= TRAP_LIMIT and now_ms -| oldest <= TRAP_WINDOW_MS) {
            self.state = .disabled;
            self.reason = "disabled: 5 traps within 10 minutes (kaos_ext enable to retry)";
        }
    }
};

var slots: [MAX_EXT]Slot = [_]Slot{.{}} ** MAX_EXT;
var arenas: [MAX_EXT][ARENA_BYTES]u8 align(16) = undefined;
var scratch_buf: [512 * 1024]u8 align(16) = undefined;

pub fn slotsInUse() []Slot {
    return &slots;
}

pub fn find(name: []const u8) ?*Slot {
    for (&slots) |*s| if (s.used and std.mem.eql(u8, s.name(), name)) return s;
    return null;
}

fn slotOf(instance: *wick.Instance) wick.Error!*Slot {
    return @ptrCast(@alignCast(instance.user_data orelse return error.Trap));
}

fn retI32(result: *u64, v: i32) void {
    result.* = @as(u32, @bitCast(v));
}

fn refuse(slot: *Slot, result: *u64) void {
    slot.refusals += 1;
    retI32(result, -1);
}

fn abiLog(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    result.* = 0;
    if (args.len < 2) return error.Trap;
    (try slotOf(instance)).appendLog(try sandbox.guestSlice(instance, args[0], args[1]));
}

fn abiResult(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    result.* = 0;
    if (args.len < 2) return error.Trap;
    const slot = try slotOf(instance);
    const s = try sandbox.guestSlice(instance, args[0], args[1]);
    const n = @min(s.len, slot.result.len);
    @memcpy(slot.result[0..n], s[0..n]);
    slot.result_len = n;
}

fn abiTimeMs(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    _ = instance;
    _ = args;
    result.* = cpuid.CpuFeatures.getMonotonicMs();
}

fn abiWallTime(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    _ = instance;
    _ = args;
    result.* = time_mod.global_clock.getUnixTimestamp();
}

fn abiSysRead(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 4) return error.Trap;
    const slot = try slotOf(instance);
    const view = try sandbox.guestSlice(instance, args[0], args[1]);
    const out = try sandbox.guestSlice(instance, args[2], args[3]);
    if (!slot.hasCap("sys.read", view)) return refuse(slot, result);
    const reader = sys_reader orelse return retI32(result, -5);
    const n = reader(view, out) orelse return retI32(result, -2);
    if (n > out.len) return retI32(result, -3);
    retI32(result, @intCast(n));
}

/// "<subdir>/<file>" -> the two leaf names, or null.
fn splitExtPath(path: []const u8) ?struct { dir: []const u8, file: []const u8 } {
    const slash = std.mem.indexOfScalar(u8, path, '/') orelse return null;
    const dir = path[0..slash];
    const file = path[slash + 1 ..];
    if (!sandbox.isValidLeafName(dir) or !sandbox.isValidLeafName(file)) return null;
    return .{ .dir = dir, .file = file };
}

fn abiFsRead(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 4) return error.Trap;
    const slot = try slotOf(instance);
    const path = try sandbox.guestSlice(instance, args[0], args[1]);
    const out = try sandbox.guestSlice(instance, args[2], args[3]);
    const p = splitExtPath(path) orelse return retI32(result, -4);
    if (!slot.hasCap("fs.read", p.dir) and !slot.hasCap("fs.write", p.dir)) return refuse(slot, result);
    var full_buf: [256]u8 = undefined;
    const full = std.fmt.bufPrint(&full_buf, EXT_ROOT ++ "/{s}/{s}/{s}", .{ slot.name(), p.dir, p.file }) catch return retI32(result, -4);
    const data = (slot.bfs.lookup(full) orelse return retI32(result, -2)).getData();
    if (data.len > out.len) return retI32(result, -3);
    @memcpy(out[0..data.len], data);
    retI32(result, @intCast(data.len));
}

fn abiFsWrite(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 4) return error.Trap;
    const slot = try slotOf(instance);
    const path = try sandbox.guestSlice(instance, args[0], args[1]);
    const data = try sandbox.guestSlice(instance, args[2], args[3]);
    const p = splitExtPath(path) orelse return retI32(result, -4);
    if (!slot.hasCap("fs.write", p.dir)) return refuse(slot, result);
    var dir_buf: [192]u8 = undefined;
    const dir = std.fmt.bufPrint(&dir_buf, EXT_ROOT ++ "/{s}/{s}", .{ slot.name(), p.dir }) catch return retI32(result, -4);
    // Quota: everything under the extension's data folders, counting this write's replacement
    var old_len: usize = 0;
    var full_buf: [256]u8 = undefined;
    if (std.fmt.bufPrint(&full_buf, "{s}/{s}", .{ dir, p.file })) |full| {
        if (slot.bfs.lookup(full)) |in| old_len = in.getData().len;
    } else |_| return retI32(result, -4);
    const quota = @as(usize, @min(slot.manifest.limits.storage_kb, POLICY_MAX_STORAGE_KB)) * 1024;
    if (slot.storageBytes() - old_len + data.len > quota) return retI32(result, -5);
    _ = slot.bfs.ensurePath(dir) catch return retI32(result, -5);
    _ = slot.bfs.createFile(dir, p.file, data) catch return retI32(result, -5);
    retI32(result, @intCast(data.len));
}

fn abiRandom(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 2) return error.Trap;
    const slot = try slotOf(instance);
    const out = try sandbox.guestSlice(instance, args[0], args[1]);
    if (!slot.hasFlag("random")) return refuse(slot, result);
    var i: usize = 0;
    while (i < out.len) {
        const r = cpuid.CpuFeatures.rdrand64() orelse return retI32(result, -5);
        const n = @min(8, out.len - i);
        @memcpy(out[i .. i + n], std.mem.asBytes(&r)[0..n]);
        i += n;
    }
    retI32(result, @intCast(out.len));
}

fn fanArg(slot: *Slot, ch_arg: u64) ?u8 {
    const ch: u8 = if (ch_arg >= 2 and ch_arg <= 5) @intCast(ch_arg) else return null;
    var buf: [2]u8 = .{ '0' + ch, 0 };
    return if (slot.hasCap("act.fan", buf[0..1])) ch else null;
}

fn abiFanSet(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 2) return error.Trap;
    const slot = try slotOf(instance);
    const ch_raw = @as(u32, @truncate(args[0]));
    if (ch_raw < 2 or ch_raw > 5) return retI32(result, -4);
    const ch = fanArg(slot, ch_raw) orelse return refuse(slot, result);
    const duty = @as(u32, @truncate(args[1]));
    if (duty > 255) return retI32(result, -4);
    slot.fan_sets += 1;
    retI32(result, thermal.leaseFan(ch, @intCast(duty), cpuid.CpuFeatures.getMonotonicMs()));
}

fn abiFanRelease(instance: *wick.Instance, args: []const u64, result: *u64) wick.Error!void {
    if (args.len < 1) return error.Trap;
    const slot = try slotOf(instance);
    const ch_raw = @as(u32, @truncate(args[0]));
    if (ch_raw < 2 or ch_raw > 5) return retI32(result, -4);
    const ch = fanArg(slot, ch_raw) orelse return refuse(slot, result);
    thermal.releaseFan(ch);
    retI32(result, 0);
}

const ABI_IMPORTS = [_]wick.HostImport{
    .{ .module_name = "kaos", .field_name = "fan_set", .func = abiFanSet },
    .{ .module_name = "kaos", .field_name = "fan_release", .func = abiFanRelease },
    .{ .module_name = "kaos", .field_name = "log", .func = abiLog },
    .{ .module_name = "kaos", .field_name = "result", .func = abiResult },
    .{ .module_name = "kaos", .field_name = "time_ms", .func = abiTimeMs },
    .{ .module_name = "kaos", .field_name = "wall_time", .func = abiWallTime },
    .{ .module_name = "kaos", .field_name = "sys_read", .func = abiSysRead },
    .{ .module_name = "kaos", .field_name = "fs_read", .func = abiFsRead },
    .{ .module_name = "kaos", .field_name = "fs_write", .func = abiFsWrite },
    .{ .module_name = "kaos", .field_name = "random", .func = abiRandom },
};

fn toolExportName(buf: []u8, tool: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "kaos_tool_{s}", .{tool}) catch "";
}

pub const Installed = struct { slot: *Slot, upgraded: bool };

/// Verifies, validates and instantiates `bytes`, replacing an installed extension of the same name.
/// Nothing about an existing install changes unless every check passes. `persist` saves the package
/// to /kos/ext/<name>/package.kext (false when re-loading at boot).
pub fn install(bfs: *bfs_mod.KaosBfs, bytes: []const u8, persist: bool) Error!Installed {
    const pkg = try parsePackage(bytes);
    if (pkg.key) |key| {
        if (!kexec_sign.verifyWithKey(bytes[0..pkg.signed_len], pkg.sig, key)) return error.SignatureInvalid;
        if (!isTrusted(bfs, key)) return error.UntrustedSigner;
    }

    // Dry run in scratch: manifest, spec validation, exports, tool-name clashes
    var scratch = std.heap.FixedBufferAllocator.init(&scratch_buf);
    const sa = scratch.allocator();
    const m = try parseManifest(sa, pkg.manifest_json);
    sandbox.gate.check(sa, bytes) catch return error.ModuleInvalid;
    {
        var mod = wick.decode(sa, bytes) catch return error.ModuleInvalid;
        defer mod.deinit();
        var nb: [64]u8 = undefined;
        for (m.tools) |t| {
            if (mod.findExport(toolExportName(&nb, t.name), .func) == null) return error.MissingToolExport;
        }
        if (mod.memory) |md| if (md.min_pages > pagesFor(&m)) return error.MemoryTooLarge;
    }
    for (&slots) |*s| {
        if (!s.used or std.mem.eql(u8, s.name(), m.name)) continue;
        for (m.tools) |t| for (s.manifest.tools) |u| {
            var a: [96]u8 = undefined;
            var b: [96]u8 = undefined;
            const fa = std.fmt.bufPrint(&a, "{s}_{s}", .{ m.name, t.name }) catch "";
            const fb = std.fmt.bufPrint(&b, "{s}_{s}", .{ s.name(), u.name }) catch "";
            if (std.mem.eql(u8, fa, fb)) return error.ToolNameClash;
        };
    }

    const existing = find(m.name);
    const slot = existing orelse for (&slots) |*s| {
        if (!s.used) break s;
    } else return error.NoFreeSlot;
    const idx = (@intFromPtr(slot) - @intFromPtr(&slots)) / @sizeOf(Slot);

    // Commit: tear down the old instance, rebuild in the slot's arena
    if (existing != null) {
        slot.inst.deinit();
        slot.module.deinit();
    }
    slot.* = .{ .used = true, .bfs = bfs };
    slot.fba = std.heap.FixedBufferAllocator.init(&arenas[idx]);
    const a = slot.fba.allocator();
    errdefer slot.used = false;
    slot.package = a.dupe(u8, bytes) catch return error.InstantiateFailed;
    const pkg2 = parsePackage(slot.package) catch unreachable;
    slot.manifest = parseManifest(a, pkg2.manifest_json) catch unreachable;
    slot.signed = pkg.key != null;
    if (pkg.key) |k| slot.signer = std.fmt.bytesToHex(k[0..8].*, .lower);
    slot.tick_ms = tickMs(slot.manifest.capabilities);
    slot.module = wick.decode(a, slot.package) catch return error.ModuleInvalid;
    errdefer slot.module.deinit();
    slot.inst = wick.instantiateWithLimits(a, &slot.module, &ABI_IMPORTS, slot, .{
        .fuel = @min(slot.manifest.limits.fuel_per_call, POLICY_MAX_FUEL),
        .max_call_depth = sandbox.MAX_CALL_DEPTH,
        .max_value_stack = sandbox.VALUE_STACK_SLOTS,
        .max_memory_pages = pagesFor(&slot.manifest),
    }) catch return error.InstantiateFailed;

    if (persist) savePackage(bfs, slot.name(), bytes);
    if (isDisabledOnDisk(bfs, slot.name())) {
        slot.state = .disabled;
        slot.reason = "disabled by the owner";
    } else if (slot.module.findExport("kaos_init", .func)) |fi| {
        var r: [1]u64 = .{0};
        const has_result = if (slot.module.funcTypeOf(fi)) |ft| ft.results.len > 0 else false;
        if (wick.invoke(&slot.inst, fi, &.{}, if (has_result) r[0..1] else r[0..0])) |_| {
            if (has_result and @as(u32, @truncate(r[0])) != 0) {
                slot.state = .failed;
                slot.reason = "kaos_init returned non-zero";
            }
        } else |e| {
            slot.state = .failed;
            slot.reason = "kaos_init trapped";
            slot.last_trap = sandbox.trapName(e);
        }
    }
    return .{ .slot = slot, .upgraded = existing != null };
}

fn pagesFor(m: *const Manifest) u32 {
    const pages = (m.limits.memory_kb + 63) / 64;
    return @max(1, @min(pages, POLICY_MAX_PAGES));
}

fn savePackage(bfs: *bfs_mod.KaosBfs, name: []const u8, bytes: []const u8) void {
    var dir_buf: [64]u8 = undefined;
    const dir = std.fmt.bufPrint(&dir_buf, EXT_ROOT ++ "/{s}", .{name}) catch return;
    _ = bfs.ensurePath(dir) catch return;
    _ = bfs.createFile(dir, "package.kext", bytes) catch {};
    bfs.commitBarrier();
}

fn isDisabledOnDisk(bfs: *bfs_mod.KaosBfs, name: []const u8) bool {
    var buf: [80]u8 = undefined;
    const p = std.fmt.bufPrint(&buf, EXT_ROOT ++ "/{s}/disabled", .{name}) catch return false;
    return bfs.lookup(p) != null;
}

/// Enables or disables an extension; the choice persists across reboots.
pub fn setEnabled(name: []const u8, enabled: bool) Error!*Slot {
    const slot = find(name) orelse return error.NotInstalled;
    var dir_buf: [64]u8 = undefined;
    const dir = std.fmt.bufPrint(&dir_buf, EXT_ROOT ++ "/{s}", .{name}) catch return error.BadName;
    if (enabled) {
        slot.bfs.unlinkFile(dir, "disabled") catch {};
        slot.state = .running;
        slot.reason = "";
        slot.trap_times = [_]u64{0} ** TRAP_LIMIT;
        slot.traps = 0;
    } else {
        _ = slot.bfs.createFile(dir, "disabled", "1") catch {};
        slot.state = .disabled;
        slot.reason = "disabled by the owner";
    }
    slot.bfs.commitBarrier();
    return slot;
}

/// Uninstalls: frees the slot and deletes /kos/ext/<name>/ (package, flags and data).
pub fn remove(name: []const u8) Error!void {
    const slot = find(name) orelse return error.NotInstalled;
    slot.inst.deinit();
    slot.module.deinit();
    var dir_buf: [64]u8 = undefined;
    const dir = std.fmt.bufPrint(&dir_buf, EXT_ROOT ++ "/{s}", .{name}) catch return error.BadName;
    const bfs = slot.bfs;
    if (bfs.lookup(dir)) |d| {
        // Delete data files, then data folders, then top-level files, then the folder
        var name_buf: [64][64]u8 = undefined;
        var names: [64][]const u8 = undefined;
        var subs = bfs.childIterator(d);
        while (subs.next()) |sub| {
            if (sub.node_type != .Directory) continue;
            var sub_path_buf: [128]u8 = undefined;
            const sub_path = std.fmt.bufPrint(&sub_path_buf, "{s}/{s}", .{ dir, sub.getName() }) catch continue;
            var n: usize = 0;
            var files = bfs.childIterator(sub);
            while (files.next()) |f| : (n += 1) {
                if (n == names.len) break;
                const fname = f.getName();
                @memcpy(name_buf[n][0..fname.len], fname);
                names[n] = name_buf[n][0..fname.len];
            }
            for (names[0..n]) |fname| bfs.unlinkFile(sub_path, fname) catch {};
        }
        var n: usize = 0;
        var top = bfs.childIterator(d);
        while (top.next()) |f| : (n += 1) {
            if (n == names.len) break;
            const fname = f.getName();
            @memcpy(name_buf[n][0..fname.len], fname);
            names[n] = name_buf[n][0..fname.len];
        }
        for (names[0..n]) |fname| bfs.unlinkFile(dir, fname) catch {};
        bfs.unlinkFile(EXT_ROOT, name) catch {};
        bfs.commitBarrier();
    }
    slot.* = .{};
}

/// Re-verifies and re-loads every package under /kos/ext (boot). Returns how many loaded.
pub fn loadAll(bfs: *bfs_mod.KaosBfs) usize {
    const root = bfs.lookup(EXT_ROOT) orelse return 0;
    var paths: [16][96]u8 = undefined;
    var lens: [16]usize = undefined;
    var n: usize = 0;
    var it = bfs.childIterator(root);
    while (it.next()) |d| {
        if (d.node_type != .Directory or n == paths.len) continue;
        const p = std.fmt.bufPrint(&paths[n], EXT_ROOT ++ "/{s}/package.kext", .{d.getName()}) catch continue;
        lens[n] = p.len;
        n += 1;
    }
    var loaded: usize = 0;
    for (0..n) |i| {
        const in = bfs.lookup(paths[i][0..lens[i]]) orelse continue;
        if (install(bfs, in.getData(), false)) |_| loaded += 1 else |_| {}
    }
    return loaded;
}

pub const CallResult = struct {
    ok: bool,
    /// The tool's JSON (via kaos.result), or the error/trap message
    text: []const u8,
    code: i32 = 0,
    fuel_used: u64 = 0,
};

fn invokeTracked(slot: *Slot, fi: u32, args: []const u64, now_ms: u64) union(enum) { value: i32, trap: []const u8 } {
    var r: [1]u64 = .{0};
    const has_result = if (slot.module.funcTypeOf(fi)) |ft| ft.results.len > 0 else false;
    const res = wick.invoke(&slot.inst, fi, args, if (has_result) r[0..1] else r[0..0]);
    if (slot.inst.limits.fuel) |f| slot.fuel_used += f - (slot.inst.fuel_remaining orelse f);
    if (res) |_| {
        return .{ .value = if (has_result) @bitCast(@as(u32, @truncate(r[0]))) else 0 };
    } else |e| {
        const t = sandbox.trapName(e);
        slot.noteTrap(t, now_ms);
        return .{ .trap = t };
    }
}

/// Calls tool `tool` of extension `slot` with `args_json` (passed via kaos_alloc).
pub fn callTool(slot: *Slot, tool: []const u8, args_json: []const u8, now_ms: u64) CallResult {
    if (slot.state != .running) return .{ .ok = false, .text = slot.reason };
    var nb: [64]u8 = undefined;
    const fi = slot.module.findExport(toolExportName(&nb, tool), .func) orelse return .{ .ok = false, .text = "no such tool" };
    slot.calls += 1;
    slot.result_len = 0;
    const fuel_before = slot.fuel_used;

    var ptr: u64 = 0;
    if (args_json.len > 0) {
        const alloc_fi = slot.module.findExport("kaos_alloc", .func) orelse return .{ .ok = false, .text = "extension takes no arguments (no kaos_alloc export)" };
        switch (invokeTracked(slot, alloc_fi, &.{args_json.len}, now_ms)) {
            .value => |p| ptr = @as(u32, @bitCast(p)),
            .trap => |t| return .{ .ok = false, .text = t },
        }
        const dst = sandbox.guestSlice(&slot.inst, ptr, args_json.len) catch return .{ .ok = false, .text = "kaos_alloc returned memory outside the extension" };
        @memcpy(dst, args_json);
    }
    return switch (invokeTracked(slot, fi, &.{ ptr, args_json.len }, now_ms)) {
        .value => |code| .{
            .ok = code == 0,
            .code = code,
            .text = if (code == 0) slot.result[0..slot.result_len] else "tool returned an error code",
            .fuel_used = slot.fuel_used - fuel_before,
        },
        .trap => |t| .{ .ok = false, .text = t, .fuel_used = slot.fuel_used - fuel_before },
    };
}

/// Runs kaos_tick on every running extension whose period has elapsed (main loop).
pub fn tick(now_ms: u64) void {
    for (&slots) |*s| {
        if (!s.used or s.state != .running or s.tick_ms == 0 or now_ms < s.next_tick_ms) continue;
        s.next_tick_ms = now_ms + s.tick_ms;
        const fi = s.module.findExport("kaos_tick", .func) orelse continue;
        s.ticks += 1;
        _ = invokeTracked(s, fi, &.{}, now_ms);
    }
}

/// An `ext_<name>_<tool>` MCP tool name, resolved to an installed extension's tool.
pub const ToolRef = struct { slot: *Slot, tool: []const u8 };

pub fn resolveTool(full: []const u8) ?ToolRef {
    if (!std.mem.startsWith(u8, full, "ext_")) return null;
    const rest = full[4..];
    for (&slots) |*s| {
        if (!s.used or !std.mem.startsWith(u8, rest, s.name()) or rest.len <= s.name().len + 1) continue;
        if (rest[s.name().len] != '_') continue;
        const tool = rest[s.name().len + 1 ..];
        for (s.manifest.tools) |t| if (std.mem.eql(u8, t.name, tool)) return .{ .slot = s, .tool = t.name };
    }
    return null;
}

/// tools/list entries for installed, running extensions (each preceded by ",\n").
pub fn writeToolEntries(w: anytype) !void {
    for (&slots) |*s| {
        if (!s.used or s.state != .running) continue;
        for (s.manifest.tools) |t| {
            var desc_buf: [512]u8 = undefined;
            const desc = std.fmt.bufPrint(&desc_buf, "[extension {s} {s}{s}] {s}", .{
                s.name(), s.manifest.version, if (s.signed) "" else ", unsigned", t.description,
            }) catch t.description;
            try w.print(",\n{{\"name\":\"ext_{s}_{s}\",\"description\":{f},\"inputSchema\":", .{ s.name(), t.name, std.json.fmt(desc, .{}) });
            if (t.input_schema == .object) {
                try w.print("{f}}}", .{std.json.fmt(t.input_schema, .{})});
            } else {
                try w.writeAll("{\"type\":\"object\",\"properties\":{}}}");
            }
        }
    }
}

/// One extension as JSON (for list/info and /kos/sys/ext).
pub fn writeSlotJson(w: *std.Io.Writer, s: *Slot) !void {
    try w.print("{{\"name\":{f},\"version\":{f},\"description\":{f},\"author\":{f},\"state\":\"{s}\",\"reason\":{f},\"signed\":{},\"signer\":", .{
        std.json.fmt(s.name(), .{}),               std.json.fmt(s.manifest.version, .{}),
        std.json.fmt(s.manifest.description, .{}), std.json.fmt(s.manifest.author, .{}),
        @tagName(s.state),                         std.json.fmt(s.reason, .{}),
        s.signed,
    });
    if (s.signed) try w.print("\"{s}\"", .{&s.signer}) else try w.writeAll("null");
    try w.print(",\"capabilities\":{f},\"tools\":[", .{std.json.fmt(s.manifest.capabilities, .{})});
    for (s.manifest.tools, 0..) |t, i| {
        try w.print("{s}\"ext_{s}_{s}\"", .{ if (i == 0) "" else ",", s.name(), t.name });
    }
    try w.print("],\"limits\":{{\"memory_kb\":{d},\"fuel_per_call\":{d},\"storage_kb\":{d}}},\"tick_ms\":{d},\"calls\":{d},\"ticks\":{d},\"traps\":{d},\"last_trap\":\"{s}\",\"refusals\":{d},\"fan_sets\":{d},\"fuel_used\":{d},\"memory_bytes\":{d},\"storage_bytes\":{d},\"package_bytes\":{d}}}", .{
        pagesFor(&s.manifest) * 64,
        @min(s.manifest.limits.fuel_per_call, POLICY_MAX_FUEL),
        @min(s.manifest.limits.storage_kb, POLICY_MAX_STORAGE_KB),
        s.tick_ms,
        s.calls,
        s.ticks,
        s.traps,
        s.last_trap,
        s.refusals,
        s.fan_sets,
        s.fuel_used,
        s.inst.memory.len,
        s.storageBytes(),
        s.package.len,
    });
}

/// /kos/sys/ext: every installed extension plus the node's extension policy.
pub fn writeStatusJson(w: *std.Io.Writer, bfs: *bfs_mod.KaosBfs) !void {
    var installed: usize = 0;
    for (&slots) |*s| installed += @intFromBool(s.used);
    var trusted: usize = 0;
    if (bfs.lookup(TRUST_FILE)) |in| {
        var it = std.mem.tokenizeAny(u8, in.getData(), "\r\n");
        while (it.next()) |_| trusted += 1;
    }
    try w.print("{{\"abi\":[{d}],\"engine\":\"wick + validation gate\",\"slots\":{d},\"installed\":{d},\"trusted_keys\":{d},\"policy\":{{\"max_package_bytes\":{d},\"max_memory_kb\":{d},\"max_fuel_per_call\":{d},\"max_storage_kb\":{d},\"min_tick_ms\":{d},\"disable_after\":\"5 traps in 10 minutes\"}},\"extensions\":[", .{
        ABI_VERSION, MAX_EXT, installed, trusted, MAX_PACKAGE, POLICY_MAX_PAGES * 64, POLICY_MAX_FUEL, POLICY_MAX_STORAGE_KB, MIN_TICK_MS,
    });
    var first = true;
    for (&slots) |*s| {
        if (!s.used) continue;
        if (!first) try w.writeAll(",");
        first = false;
        try writeSlotJson(w, s);
    }
    try w.writeAll("]}");
}

/// Chunked upload: offset 0 starts a new package; each chunk must continue where the last ended.
var staging: [MAX_PACKAGE]u8 = undefined;
var staged_len: usize = 0;

pub fn stageChunk(offset: usize, hex: []const u8) error{ BadOffset, BadHex, PackageTooLarge }!usize {
    if (offset == 0) staged_len = 0;
    if (offset != staged_len) return error.BadOffset;
    if (hex.len % 2 != 0) return error.BadHex;
    const n = hex.len / 2;
    if (staged_len + n > MAX_PACKAGE) return error.PackageTooLarge;
    _ = std.fmt.hexToBytes(staging[staged_len .. staged_len + n], hex) catch return error.BadHex;
    staged_len += n;
    return staged_len;
}

pub fn staged() []const u8 {
    return staging[0..staged_len];
}

/// Test hook: drop every slot without touching BFS.
pub fn resetForTest() void {
    for (&slots) |*s| {
        if (s.used) {
            s.inst.deinit();
            s.module.deinit();
        }
        s.* = .{};
    }
}
