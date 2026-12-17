//! WebAssembly function validation (the specification's validation algorithm, appendix 7.3), plus
//! the side tables the interpreter needs: for every block/loop/if, the position of its matching
//! `else` and `end`, so branches jump directly instead of scanning bytecode at run time.
//!
//! A module that validates can be executed without any type checks: every operand on the
//! interpreter's stack is known to have the type the instruction expects. This is the sandbox's
//! type-safety layer; memory and table bounds are still checked at run time.

const std = @import("std");
const p = @import("parser.zig");
const ValueType = p.ValueType;

pub const NONE: u32 = std.math.maxInt(u32);

pub const BlockTarget = struct {
    /// Position of the matching `end` opcode (index into the function's code)
    end: u32,
    /// Position of the `else` opcode for an `if` that has one, else NONE
    else_: u32 = NONE,
};

pub const FuncInfo = struct {
    /// Keyed by the position of the block/loop/if opcode
    targets: std.AutoHashMapUnmanaged(u32, BlockTarget) = .empty,
    /// Total locals including parameters
    num_locals: u32 = 0,
    /// Maximum operand stack height reached (not counting locals)
    max_stack: u32 = 0,
    /// Maximum nesting of blocks (labels)
    max_labels: u32 = 0,

    pub fn deinit(self: *FuncInfo, allocator: std.mem.Allocator) void {
        self.targets.deinit(allocator);
    }
};

pub const Error = error{
    InvalidModule,
    TypeMismatch,
    StackUnderflow,
    UnknownLabel,
    UnknownFunction,
    UnknownLocal,
    UnknownGlobal,
    ImmutableGlobal,
    UnknownType,
    UnknownTable,
    UnknownMemory,
    UnknownData,
    UnknownElem,
    InvalidAlignment,
    UnsupportedOpcode,
    OutOfMemory,
};

// Single-type slices for block types (the result slices must outlive the call)
const T_I32 = [_]ValueType{.i32};
const T_I64 = [_]ValueType{.i64};
const T_F32 = [_]ValueType{.f32};
const T_F64 = [_]ValueType{.f64};
const T_FUNCREF = [_]ValueType{.funcref};
const T_EXTERNREF = [_]ValueType{.externref};

pub fn single(t: ValueType) []const ValueType {
    return switch (t) {
        .i32 => &T_I32,
        .i64 => &T_I64,
        .f32 => &T_F32,
        .f64 => &T_F64,
        .funcref => &T_FUNCREF,
        .externref => &T_EXTERNREF,
        else => &.{},
    };
}

pub const BlockType = struct { params: []const ValueType, results: []const ValueType };

/// Decodes a block type at code[ip..]: 0x40 (empty), a value type (one result) or a type index.
pub fn readBlockType(m: *const p.Module, r: *p.Reader) Error!BlockType {
    if (r.pos >= r.data.len) return error.InvalidModule;
    const b = r.data[r.pos];
    if (b == 0x40) {
        r.pos += 1;
        return .{ .params = &.{}, .results = &.{} };
    }
    switch (b) {
        0x7F, 0x7E, 0x7D, 0x7C, 0x70, 0x6F => {
            r.pos += 1;
            return .{ .params = &.{}, .results = single(@enumFromInt(b)) };
        },
        else => {},
    }
    const idx = r.readSleb128(i64) catch return error.InvalidModule; // s33
    if (idx < 0 or idx >= m.types.len) return error.UnknownType;
    const ft = m.types[@intCast(idx)];
    return .{ .params = ft.params, .results = ft.results };
}

const Ctrl = struct {
    opcode: u8, // 0x02 block, 0x03 loop, 0x04 if, 0x05 else, 0xFF function
    start: []const ValueType,
    end: []const ValueType,
    height: usize,
    unreachable_: bool = false,
    /// Position of the block/loop/if opcode that opened this frame (for `else`, the `if`'s)
    pos: u32,
};

const V = ?ValueType; // null = unknown (after unreachable)

const Validator = struct {
    allocator: std.mem.Allocator,
    vals: std.ArrayListUnmanaged(V) = .empty,
    ctrls: std.ArrayListUnmanaged(Ctrl) = .empty,
    max_vals: usize = 0,
    max_ctrls: usize = 0,

    fn deinit(self: *Validator) void {
        self.vals.deinit(self.allocator);
        self.ctrls.deinit(self.allocator);
    }

    fn push(self: *Validator, t: V) Error!void {
        try self.vals.append(self.allocator, t);
        self.max_vals = @max(self.max_vals, self.vals.items.len);
    }

    fn pushAll(self: *Validator, ts: []const ValueType) Error!void {
        for (ts) |t| try self.push(t);
    }

    fn pop(self: *Validator) Error!V {
        const c = &self.ctrls.items[self.ctrls.items.len - 1];
        if (self.vals.items.len == c.height) {
            if (c.unreachable_) return null;
            return error.StackUnderflow;
        }
        return self.vals.pop().?;
    }

    fn popExpect(self: *Validator, expect: ValueType) Error!V {
        const actual = try self.pop();
        if (actual) |a| if (a != expect) return error.TypeMismatch;
        return expect;
    }

    fn popAll(self: *Validator, ts: []const ValueType) Error!void {
        var i = ts.len;
        while (i > 0) {
            i -= 1;
            _ = try self.popExpect(ts[i]);
        }
    }

    fn pushCtrl(self: *Validator, opcode: u8, start: []const ValueType, end: []const ValueType, pos: u32) Error!void {
        try self.ctrls.append(self.allocator, .{ .opcode = opcode, .start = start, .end = end, .height = self.vals.items.len, .pos = pos });
        self.max_ctrls = @max(self.max_ctrls, self.ctrls.items.len);
        try self.pushAll(start);
    }

    fn popCtrl(self: *Validator) Error!Ctrl {
        if (self.ctrls.items.len == 0) return error.InvalidModule;
        const c = self.ctrls.items[self.ctrls.items.len - 1];
        try self.popAll(c.end);
        if (self.vals.items.len != c.height) return error.TypeMismatch;
        _ = self.ctrls.pop();
        return c;
    }

    fn labelTypes(c: Ctrl) []const ValueType {
        return if (c.opcode == 0x03) c.start else c.end;
    }

    fn setUnreachable(self: *Validator) void {
        const c = &self.ctrls.items[self.ctrls.items.len - 1];
        self.vals.shrinkRetainingCapacity(c.height);
        c.unreachable_ = true;
    }

    fn label(self: *Validator, n: u32) Error!Ctrl {
        if (n >= self.ctrls.items.len) return error.UnknownLabel;
        return self.ctrls.items[self.ctrls.items.len - 1 - n];
    }

    /// Checks the top of the stack against `ts` without popping (for br_table targets)
    fn peekCompatible(self: *Validator, ts: []const ValueType) Error!void {
        const c = self.ctrls.items[self.ctrls.items.len - 1];
        const avail = self.vals.items.len - c.height;
        for (ts, 0..) |t, k| {
            const depth = ts.len - k; // 1-based from the top
            if (depth > avail) {
                if (c.unreachable_) continue;
                return error.StackUnderflow;
            }
            if (self.vals.items[self.vals.items.len - depth]) |a| if (a != t) return error.TypeMismatch;
        }
    }
};

fn unop(v: *Validator, in: ValueType, out: ValueType) Error!void {
    _ = try v.popExpect(in);
    try v.push(out);
}

fn binop(v: *Validator, in: ValueType, out: ValueType) Error!void {
    _ = try v.popExpect(in);
    _ = try v.popExpect(in);
    try v.push(out);
}

fn memarg(m: *const p.Module, r: *p.Reader, natural_log2: u32) Error!void {
    if (!m.hasAnyMemory()) return error.UnknownMemory;
    const align_log2 = r.readU32() catch return error.InvalidModule;
    _ = r.readU32() catch return error.InvalidModule; // offset
    if (align_log2 > natural_log2) return error.InvalidAlignment;
}

fn tableType(m: *const p.Module, idx: u32) Error!p.TableType {
    if (idx < m.num_imported_tables) {
        var n: u32 = 0;
        for (m.imports) |imp| switch (imp.desc) {
            .table => |t| {
                if (n == idx) return t;
                n += 1;
            },
            else => {},
        };
        return error.UnknownTable;
    }
    const local = idx - m.num_imported_tables;
    if (local >= m.tables.len) return error.UnknownTable;
    return m.tables[local];
}

fn u32Imm(r: *p.Reader) Error!u32 {
    return r.readU32() catch error.InvalidModule;
}

/// Validates function `local_idx` (module-defined index) and builds its side tables.
pub fn validateFunction(allocator: std.mem.Allocator, m: *const p.Module, local_idx: usize) Error!FuncInfo {
    const ft = m.funcType(m.num_imported_funcs + @as(u32, @intCast(local_idx))) orelse return error.UnknownType;
    const body = m.codes[local_idx];

    // Local types: parameters then declared locals
    const n_locals: usize = ft.params.len + body.local_count;
    const local_types = try allocator.alloc(ValueType, n_locals);
    defer allocator.free(local_types);
    @memcpy(local_types[0..ft.params.len], ft.params);
    var li: usize = ft.params.len;
    for (body.locals) |d| {
        @memset(local_types[li .. li + d.count], d.ty);
        li += d.count;
    }

    var info = FuncInfo{ .num_locals = @intCast(n_locals) };
    errdefer info.deinit(allocator);
    var v = Validator{ .allocator = allocator };
    defer v.deinit();
    try v.ctrls.append(allocator, .{ .opcode = 0xFF, .start = &.{}, .end = ft.results, .height = 0, .pos = NONE });

    const code = body.code;
    var r = p.Reader.init(code);
    while (r.hasMore()) {
        const pos: u32 = @intCast(r.pos);
        const op = r.readByte() catch return error.InvalidModule;
        switch (op) {
            0x00 => v.setUnreachable(),
            0x01 => {},
            0x02, 0x03 => {
                const bt = try readBlockType(m, &r);
                try v.popAll(bt.params);
                try v.pushCtrl(op, bt.params, bt.results, pos);
                try info.targets.put(allocator, pos, .{ .end = NONE });
            },
            0x04 => {
                const bt = try readBlockType(m, &r);
                _ = try v.popExpect(.i32);
                try v.popAll(bt.params);
                try v.pushCtrl(0x04, bt.params, bt.results, pos);
                try info.targets.put(allocator, pos, .{ .end = NONE });
            },
            0x05 => {
                const c = try v.popCtrl();
                if (c.opcode != 0x04) return error.InvalidModule;
                info.targets.getPtr(c.pos).?.else_ = pos;
                try v.pushCtrl(0x05, c.start, c.end, c.pos);
            },
            0x0B => {
                const c = try v.popCtrl();
                if (c.opcode == 0xFF) {
                    if (r.hasMore()) return error.InvalidModule; // function end must be the last byte
                    try v.pushAll(c.end);
                    break;
                }
                // An `if` without `else` behaves as if its else branch passed the params through
                if (c.opcode == 0x04 and !std.mem.eql(ValueType, c.start, c.end)) return error.TypeMismatch;
                info.targets.getPtr(c.pos).?.end = pos;
                try v.pushAll(c.end);
            },
            0x0C => {
                const l = try v.label(try u32Imm(&r));
                try v.popAll(Validator.labelTypes(l));
                v.setUnreachable();
            },
            0x0D => {
                const l = try v.label(try u32Imm(&r));
                _ = try v.popExpect(.i32);
                const lt = Validator.labelTypes(l);
                try v.popAll(lt);
                try v.pushAll(lt);
            },
            0x0E => {
                const n = r.readCount(1) catch return error.InvalidModule;
                _ = try v.popExpect(.i32);
                // Default label last: read the table first
                const table_start = r.pos;
                for (0..n) |_| _ = try u32Imm(&r);
                const default_l = try v.label(try u32Imm(&r));
                const dt = Validator.labelTypes(default_l);
                var tr = p.Reader.init(code);
                tr.pos = table_start;
                for (0..n) |_| {
                    const l = try v.label(try u32Imm(&tr));
                    const lt = Validator.labelTypes(l);
                    if (lt.len != dt.len) return error.TypeMismatch;
                    try v.peekCompatible(lt);
                }
                try v.popAll(dt);
                v.setUnreachable();
            },
            0x0F => {
                try v.popAll(ft.results);
                v.setUnreachable();
            },
            0x10 => {
                const f = try u32Imm(&r);
                const cft = m.funcType(f) orelse return error.UnknownFunction;
                try v.popAll(cft.params);
                try v.pushAll(cft.results);
            },
            0x11 => {
                const ti = try u32Imm(&r);
                const tbl = try u32Imm(&r);
                const tt = try tableType(m, tbl);
                if (tt.elem != .funcref) return error.TypeMismatch;
                if (ti >= m.types.len) return error.UnknownType;
                _ = try v.popExpect(.i32);
                try v.popAll(m.types[ti].params);
                try v.pushAll(m.types[ti].results);
            },
            0x1A => _ = try v.pop(),
            0x1B => {
                _ = try v.popExpect(.i32);
                const t1 = try v.pop();
                const t2 = try v.pop();
                if (t1) |a| if (!a.isNum()) return error.TypeMismatch;
                if (t2) |b| if (!b.isNum()) return error.TypeMismatch;
                if (t1 != null and t2 != null and t1.? != t2.?) return error.TypeMismatch;
                try v.push(t1 orelse t2);
            },
            0x1C => {
                const n = r.readU32() catch return error.InvalidModule;
                if (n != 1) return error.InvalidModule;
                const t: ValueType = @enumFromInt(r.readByte() catch return error.InvalidModule);
                if (single(t).len == 0) return error.TypeMismatch;
                _ = try v.popExpect(.i32);
                _ = try v.popExpect(t);
                _ = try v.popExpect(t);
                try v.push(t);
            },
            0x20, 0x21, 0x22 => {
                const i = try u32Imm(&r);
                if (i >= n_locals) return error.UnknownLocal;
                const t = local_types[i];
                switch (op) {
                    0x20 => try v.push(t),
                    0x21 => _ = try v.popExpect(t),
                    else => {
                        _ = try v.popExpect(t);
                        try v.push(t);
                    },
                }
            },
            0x23, 0x24 => {
                const g = m.globalType(try u32Imm(&r)) orelse return error.UnknownGlobal;
                if (op == 0x23) try v.push(g.val) else {
                    if (!g.mutable) return error.ImmutableGlobal;
                    _ = try v.popExpect(g.val);
                }
            },
            0x25, 0x26 => {
                const tt = try tableType(m, try u32Imm(&r));
                if (op == 0x25) {
                    _ = try v.popExpect(.i32);
                    try v.push(tt.elem);
                } else {
                    _ = try v.popExpect(tt.elem);
                    _ = try v.popExpect(.i32);
                }
            },
            // loads
            0x28 => {
                try memarg(m, &r, 2);
                try unop(&v, .i32, .i32);
            },
            0x29 => {
                try memarg(m, &r, 3);
                try unop(&v, .i32, .i64);
            },
            0x2A => {
                try memarg(m, &r, 2);
                try unop(&v, .i32, .f32);
            },
            0x2B => {
                try memarg(m, &r, 3);
                try unop(&v, .i32, .f64);
            },
            0x2C, 0x2D => {
                try memarg(m, &r, 0);
                try unop(&v, .i32, .i32);
            },
            0x2E, 0x2F => {
                try memarg(m, &r, 1);
                try unop(&v, .i32, .i32);
            },
            0x30, 0x31 => {
                try memarg(m, &r, 0);
                try unop(&v, .i32, .i64);
            },
            0x32, 0x33 => {
                try memarg(m, &r, 1);
                try unop(&v, .i32, .i64);
            },
            0x34, 0x35 => {
                try memarg(m, &r, 2);
                try unop(&v, .i32, .i64);
            },
            // stores
            0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E => {
                const info_s: struct { t: ValueType, a: u32 } = switch (op) {
                    0x36 => .{ .t = .i32, .a = 2 },
                    0x37 => .{ .t = .i64, .a = 3 },
                    0x38 => .{ .t = .f32, .a = 2 },
                    0x39 => .{ .t = .f64, .a = 3 },
                    0x3A => .{ .t = .i32, .a = 0 },
                    0x3B => .{ .t = .i32, .a = 1 },
                    0x3C => .{ .t = .i64, .a = 0 },
                    0x3D => .{ .t = .i64, .a = 1 },
                    else => .{ .t = .i64, .a = 2 },
                };
                try memarg(m, &r, info_s.a);
                _ = try v.popExpect(info_s.t);
                _ = try v.popExpect(.i32);
            },
            0x3F, 0x40 => {
                if (!m.hasAnyMemory()) return error.UnknownMemory;
                if ((r.readByte() catch return error.InvalidModule) != 0) return error.InvalidModule;
                if (op == 0x3F) try v.push(.i32) else try unop(&v, .i32, .i32);
            },
            0x41 => {
                _ = r.readSleb128(i32) catch return error.InvalidModule;
                try v.push(.i32);
            },
            0x42 => {
                _ = r.readSleb128(i64) catch return error.InvalidModule;
                try v.push(.i64);
            },
            0x43 => {
                _ = r.readBytes(4) catch return error.InvalidModule;
                try v.push(.f32);
            },
            0x44 => {
                _ = r.readBytes(8) catch return error.InvalidModule;
                try v.push(.f64);
            },
            0x45 => try unop(&v, .i32, .i32),
            0x46...0x4F => try binop(&v, .i32, .i32),
            0x50 => try unop(&v, .i64, .i32),
            0x51...0x5A => try binop(&v, .i64, .i32),
            0x5B...0x60 => try binop(&v, .f32, .i32),
            0x61...0x66 => try binop(&v, .f64, .i32),
            0x67...0x69 => try unop(&v, .i32, .i32),
            0x6A...0x78 => try binop(&v, .i32, .i32),
            0x79...0x7B => try unop(&v, .i64, .i64),
            0x7C...0x8A => try binop(&v, .i64, .i64),
            0x8B...0x91 => try unop(&v, .f32, .f32),
            0x92...0x98 => try binop(&v, .f32, .f32),
            0x99...0x9F => try unop(&v, .f64, .f64),
            0xA0...0xA6 => try binop(&v, .f64, .f64),
            0xA7 => try unop(&v, .i64, .i32),
            0xA8, 0xA9 => try unop(&v, .f32, .i32),
            0xAA, 0xAB => try unop(&v, .f64, .i32),
            0xAC, 0xAD => try unop(&v, .i32, .i64),
            0xAE, 0xAF => try unop(&v, .f32, .i64),
            0xB0, 0xB1 => try unop(&v, .f64, .i64),
            0xB2, 0xB3 => try unop(&v, .i32, .f32),
            0xB4, 0xB5 => try unop(&v, .i64, .f32),
            0xB6 => try unop(&v, .f64, .f32),
            0xB7, 0xB8 => try unop(&v, .i32, .f64),
            0xB9, 0xBA => try unop(&v, .i64, .f64),
            0xBB => try unop(&v, .f32, .f64),
            0xBC => try unop(&v, .f32, .i32),
            0xBD => try unop(&v, .f64, .i64),
            0xBE => try unop(&v, .i32, .f32),
            0xBF => try unop(&v, .i64, .f64),
            0xC0, 0xC1 => try unop(&v, .i32, .i32),
            0xC2, 0xC3, 0xC4 => try unop(&v, .i64, .i64),
            0xD0 => {
                const t: ValueType = @enumFromInt(r.readByte() catch return error.InvalidModule);
                if (t != .funcref and t != .externref) return error.TypeMismatch;
                try v.push(t);
            },
            0xD1 => {
                const t = try v.pop();
                if (t) |a| if (a != .funcref and a != .externref) return error.TypeMismatch;
                try v.push(.i32);
            },
            0xD2 => {
                const f = try u32Imm(&r);
                if (f >= m.totalFuncs()) return error.UnknownFunction;
                try v.push(.funcref);
            },
            0xFC => {
                const sub = try u32Imm(&r);
                switch (sub) {
                    0, 1 => try unop(&v, .f32, .i32),
                    2, 3 => try unop(&v, .f64, .i32),
                    4, 5 => try unop(&v, .f32, .i64),
                    6, 7 => try unop(&v, .f64, .i64),
                    8 => { // memory.init dataidx 0x00
                        const d = try u32Imm(&r);
                        if ((r.readByte() catch return error.InvalidModule) != 0) return error.InvalidModule;
                        if (!m.hasAnyMemory()) return error.UnknownMemory;
                        if (d >= m.data_segments.len) return error.UnknownData;
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(.i32);
                    },
                    9 => if (try u32Imm(&r) >= m.data_segments.len) return error.UnknownData,
                    10 => { // memory.copy 0x00 0x00
                        if ((r.readByte() catch return error.InvalidModule) != 0) return error.InvalidModule;
                        if ((r.readByte() catch return error.InvalidModule) != 0) return error.InvalidModule;
                        if (!m.hasAnyMemory()) return error.UnknownMemory;
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(.i32);
                    },
                    11 => { // memory.fill 0x00
                        if ((r.readByte() catch return error.InvalidModule) != 0) return error.InvalidModule;
                        if (!m.hasAnyMemory()) return error.UnknownMemory;
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(.i32);
                    },
                    12 => { // table.init elemidx tableidx
                        const e = try u32Imm(&r);
                        _ = try tableType(m, try u32Imm(&r));
                        if (e >= m.elements.len) return error.UnknownElem;
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(.i32);
                    },
                    13 => if (try u32Imm(&r) >= m.elements.len) return error.UnknownElem,
                    14 => { // table.copy dst src
                        const d = try tableType(m, try u32Imm(&r));
                        const s = try tableType(m, try u32Imm(&r));
                        if (d.elem != s.elem) return error.TypeMismatch;
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(.i32);
                    },
                    15 => { // table.grow
                        const tt = try tableType(m, try u32Imm(&r));
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(tt.elem);
                        try v.push(.i32);
                    },
                    16 => { // table.size
                        _ = try tableType(m, try u32Imm(&r));
                        try v.push(.i32);
                    },
                    17 => { // table.fill
                        const tt = try tableType(m, try u32Imm(&r));
                        _ = try v.popExpect(.i32);
                        _ = try v.popExpect(tt.elem);
                        _ = try v.popExpect(.i32);
                    },
                    else => return error.UnsupportedOpcode,
                }
            },
            else => return error.UnsupportedOpcode, // SIMD, atomics, tail calls, GC: not in v1
        }
    }
    if (v.ctrls.items.len != 0) return error.InvalidModule; // missing final `end`
    info.max_stack = @intCast(v.max_vals);
    info.max_labels = @intCast(v.max_ctrls);
    return info;
}

/// Module-level checks: indices referenced outside function bodies, and constant expressions.
pub fn validateModule(m: *const p.Module) Error!void {
    for (m.imports) |imp| switch (imp.desc) {
        .func => |ti| if (ti >= m.types.len) return error.UnknownType,
        else => {},
    };
    for (m.function_types) |ti| if (ti >= m.types.len) return error.UnknownType;
    // A global's initialiser may read imported globals and module globals defined before it
    for (m.globals, 0..) |g, k| try checkConst(m, g.init, g.ty.val, m.num_imported_globals + @as(u32, @intCast(k)));
    // Export names must be unique
    for (m.exports, 0..) |e, i| {
        for (m.exports[0..i]) |prev| if (std.mem.eql(u8, prev.name, e.name)) return error.InvalidModule;
    }
    for (m.exports) |e| switch (e.kind) {
        .func => if (e.index >= m.totalFuncs()) return error.UnknownFunction,
        .global => if (e.index >= m.totalGlobals()) return error.UnknownGlobal,
        .memory => if (e.index != 0 or !m.hasAnyMemory()) return error.UnknownMemory,
        .table => if (e.index >= m.totalTables()) return error.UnknownTable,
    };
    if (m.start_func_idx) |s| {
        const ft = m.funcType(s) orelse return error.UnknownFunction;
        if (ft.params.len != 0 or ft.results.len != 0) return error.TypeMismatch;
    }
    for (m.elements) |e| {
        if (e.mode == .active) {
            _ = try tableType(m, e.table);
            try checkConst(m, e.offset, .i32, m.totalGlobals());
        }
        for (e.funcs) |f| if (f) |fi| if (fi >= m.totalFuncs()) return error.UnknownFunction;
    }
    for (m.data_segments) |d| {
        if (d.mode == .active) {
            if (d.memory_index != 0 or !m.hasAnyMemory()) return error.UnknownMemory;
            try checkConst(m, d.offset_expr, .i32, m.totalGlobals());
        }
    }
}

fn constGlobal(m: *const p.Module, g: u32, limit: u32) Error!ValueType {
    if (g >= limit) return error.UnknownGlobal;
    const gt = m.globalType(g) orelse return error.UnknownGlobal;
    if (gt.mutable) return error.ImmutableGlobal;
    return gt.val;
}

/// Type-checks an extended constant expression with a small operand stack.
fn checkConstExpr(m: *const p.Module, bytes: []const u8, want: ValueType, limit: u32) Error!void {
    var stack: [64]ValueType = undefined;
    var sp: usize = 0;
    var r = p.Reader.init(bytes);
    while (r.hasMore()) {
        const op = r.readByte() catch return error.InvalidModule;
        const push: ?ValueType = switch (op) {
            0x41 => blk: {
                _ = r.readSleb128(i32) catch return error.InvalidModule;
                break :blk .i32;
            },
            0x42 => blk: {
                _ = r.readSleb128(i64) catch return error.InvalidModule;
                break :blk .i64;
            },
            0x43 => blk: {
                _ = r.readBytes(4) catch return error.InvalidModule;
                break :blk .f32;
            },
            0x44 => blk: {
                _ = r.readBytes(8) catch return error.InvalidModule;
                break :blk .f64;
            },
            0x23 => try constGlobal(m, r.readU32() catch return error.InvalidModule, limit),
            0xD0 => blk: {
                const t: ValueType = @enumFromInt(r.readByte() catch return error.InvalidModule);
                break :blk t;
            },
            0xD2 => blk: {
                if ((r.readU32() catch return error.InvalidModule) >= m.totalFuncs()) return error.UnknownFunction;
                break :blk .funcref;
            },
            0x6A, 0x6B, 0x6C, 0x7C, 0x7D, 0x7E => blk: {
                const t: ValueType = if (op < 0x7C) .i32 else .i64;
                if (sp < 2 or stack[sp - 1] != t or stack[sp - 2] != t) return error.TypeMismatch;
                sp -= 2;
                break :blk t;
            },
            else => return error.InvalidModule,
        };
        if (push) |t| {
            if (sp == stack.len) return error.InvalidModule;
            stack[sp] = t;
            sp += 1;
        }
    }
    if (sp != 1 or stack[0] != want) return error.TypeMismatch;
}

fn checkConst(m: *const p.Module, e: p.ConstExpr, want: ValueType, limit: u32) Error!void {
    if (e == .expr) return checkConstExpr(m, e.expr, want, limit);
    const t: ValueType = switch (e) {
        .i32 => .i32,
        .i64 => .i64,
        .f32 => .f32,
        .f64 => .f64,
        .ref_null => |rt| rt,
        .ref_func => |f| blk: {
            if (f >= m.totalFuncs()) return error.UnknownFunction;
            break :blk .funcref;
        },
        .global_get => |g| try constGlobal(m, g, limit),
        .expr => unreachable,
    };
    if (t != want) return error.TypeMismatch;
}
