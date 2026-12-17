//! WebAssembly 1.0 binary parser (plus the sign-extension, saturating-conversion, bulk-memory and
//! multi-value extensions that Zig/Rust/C toolchains emit by default).
//!
//! Every count and length comes from untrusted bytes, so each is checked against the bytes left
//! before anything is allocated, and every rejected module frees what was allocated (fuzz-tested).
//! Parsing only checks structure; type safety is established by validate.zig before execution.

const std = @import("std");

pub const WASM_MAGIC = [4]u8{ 0x00, 0x61, 0x73, 0x6D };
pub const WASM_VERSION: u32 = 1;

/// Upper bounds that keep a hostile module from requesting unbounded parse-time work or memory
pub const MAX_FUNCTIONS: u32 = 100_000;
pub const MAX_LOCALS_PER_FUNCTION: u32 = 50_000;
pub const MAX_TABLE_SIZE: u32 = 100_000;

pub const ValueType = enum(u8) {
    i32 = 0x7F,
    i64 = 0x7E,
    f32 = 0x7D,
    f64 = 0x7C,
    v128 = 0x7B,
    funcref = 0x70,
    externref = 0x6F,
    _,

    pub fn isNum(self: ValueType) bool {
        return switch (self) {
            .i32, .i64, .f32, .f64 => true,
            else => false,
        };
    }
};

pub const SectionId = enum(u8) {
    custom = 0,
    type = 1,
    import = 2,
    function = 3,
    table = 4,
    memory = 5,
    global = 6,
    export_sec = 7,
    start = 8,
    element = 9,
    code = 10,
    data = 11,
    data_count = 12,
    _,
};

pub const FuncType = struct {
    params: []const ValueType,
    results: []const ValueType,

    pub fn eql(a: FuncType, b: FuncType) bool {
        return std.mem.eql(ValueType, a.params, b.params) and std.mem.eql(ValueType, a.results, b.results);
    }
};

pub const MemoryLimits = struct {
    min: u32,
    max: ?u32,
};

pub const TableType = struct {
    elem: ValueType,
    limits: MemoryLimits,
};

pub const GlobalType = struct {
    val: ValueType,
    mutable: bool,
};

pub const ImportDesc = union(enum) {
    func: u32, // type index
    table: TableType,
    memory: MemoryLimits,
    global: GlobalType,
};

pub const Import = struct {
    module_name: []const u8,
    field_name: []const u8,
    desc: ImportDesc,
};

pub const ExportDesc = enum(u8) {
    func = 0x00,
    table = 0x01,
    memory = 0x02,
    global = 0x03,
};

pub const Export = struct {
    name: []const u8,
    kind: ExportDesc,
    index: u32,
};

/// Constant expression (initialisers of globals, element and data offsets)
pub const ConstExpr = union(enum) {
    i32: i32,
    i64: i64,
    f32: u32,
    f64: u64,
    global_get: u32,
    ref_null: ValueType,
    ref_func: u32,
    /// Extended constant expression: a sequence with i32/i64 add/sub/mul (raw bytes, no final end)
    expr: []const u8,
};

pub const Global = struct {
    ty: GlobalType,
    init: ConstExpr,
};

pub const SegmentMode = enum { active, passive, declarative };

pub const Element = struct {
    mode: SegmentMode,
    table: u32,
    offset: ConstExpr,
    /// Function index per entry; null for ref.null entries
    funcs: []const ?u32,
};

pub const DataSegment = struct {
    memory_index: u32,
    mode: SegmentMode,
    offset_expr: ConstExpr,
    /// Offset for the common `i32.const` case (0 otherwise); kept for existing callers
    offset: u32,
    data: []const u8,
};

pub const LocalDecl = struct {
    count: u32,
    ty: ValueType,
};

pub const FunctionBody = struct {
    /// Declared locals (excluding parameters), total over all declarations
    local_count: u32,
    locals: []const LocalDecl,
    /// Expression bytes, ending with the function's final `end` (0x0B)
    code: []const u8,
};

pub const Custom = struct {
    name: []const u8,
    data: []const u8,
    /// Byte offset of the section (its id byte) within the module, e.g. for signatures over a prefix
    section_offset: usize,
};

pub const Module = struct {
    raw: []const u8,
    types: []const FuncType,
    imports: []const Import,
    /// Type index of each module-defined function (imports excluded)
    function_types: []const u32,
    tables: []const TableType,
    has_memory: bool,
    memory_limits: MemoryLimits,
    globals: []const Global,
    exports: []const Export,
    start_func_idx: ?u32,
    elements: []const Element,
    codes: []const FunctionBody,
    data_segments: []const DataSegment,
    data_count: ?u32,
    customs: []const Custom,
    num_imported_funcs: u32,
    num_imported_tables: u32,
    num_imported_memories: u32,
    num_imported_globals: u32,

    pub fn deinit(self: *Module, allocator: std.mem.Allocator) void {
        for (self.types) |t| {
            allocator.free(t.params);
            allocator.free(t.results);
        }
        allocator.free(self.types);
        allocator.free(self.imports);
        allocator.free(self.function_types);
        allocator.free(self.tables);
        allocator.free(self.globals);
        allocator.free(self.exports);
        for (self.elements) |e| allocator.free(e.funcs);
        allocator.free(self.elements);
        for (self.codes) |c| allocator.free(c.locals);
        allocator.free(self.codes);
        allocator.free(self.data_segments);
        allocator.free(self.customs);
    }

    pub fn findExport(self: *const Module, name: []const u8) ?Export {
        for (self.exports) |exp| {
            if (std.mem.eql(u8, exp.name, name)) return exp;
        }
        return null;
    }

    pub fn findCustom(self: *const Module, name: []const u8) ?Custom {
        for (self.customs) |c| {
            if (std.mem.eql(u8, c.name, name)) return c;
        }
        return null;
    }

    pub fn totalFuncs(self: *const Module) u32 {
        return self.num_imported_funcs + @as(u32, @intCast(self.function_types.len));
    }

    /// Type of function `idx` in the combined (imports first) function index space
    pub fn funcType(self: *const Module, idx: u32) ?FuncType {
        if (idx < self.num_imported_funcs) {
            var n: u32 = 0;
            for (self.imports) |imp| {
                switch (imp.desc) {
                    .func => |ti| {
                        if (n == idx) return if (ti < self.types.len) self.types[ti] else null;
                        n += 1;
                    },
                    else => {},
                }
            }
            return null;
        }
        const local = idx - self.num_imported_funcs;
        if (local >= self.function_types.len) return null;
        const ti = self.function_types[local];
        return if (ti < self.types.len) self.types[ti] else null;
    }

    /// Import record of imported function `idx`
    pub fn funcImport(self: *const Module, idx: u32) ?Import {
        var n: u32 = 0;
        for (self.imports) |imp| {
            if (imp.desc == .func) {
                if (n == idx) return imp;
                n += 1;
            }
        }
        return null;
    }

    pub fn totalGlobals(self: *const Module) u32 {
        return self.num_imported_globals + @as(u32, @intCast(self.globals.len));
    }

    pub fn globalType(self: *const Module, idx: u32) ?GlobalType {
        if (idx < self.num_imported_globals) {
            var n: u32 = 0;
            for (self.imports) |imp| {
                switch (imp.desc) {
                    .global => |g| {
                        if (n == idx) return g;
                        n += 1;
                    },
                    else => {},
                }
            }
            return null;
        }
        const local = idx - self.num_imported_globals;
        return if (local < self.globals.len) self.globals[local].ty else null;
    }

    pub fn totalTables(self: *const Module) u32 {
        return self.num_imported_tables + @as(u32, @intCast(self.tables.len));
    }

    pub fn hasAnyMemory(self: *const Module) bool {
        return self.has_memory or self.num_imported_memories > 0;
    }
};

pub const ParserError = error{
    InvalidMagic,
    InvalidVersion,
    UnexpectedEndOfBuffer,
    InvalidLeb128,
    InvalidSectionId,
    InvalidValueType,
    InvalidModule,
    OutOfMemory,
};

pub const Reader = struct {
    data: []const u8,
    pos: usize = 0,

    pub fn init(data: []const u8) Reader {
        return .{ .data = data, .pos = 0 };
    }

    pub fn hasMore(self: *const Reader) bool {
        return self.pos < self.data.len;
    }

    pub fn remaining(self: *const Reader) usize {
        return self.data.len - self.pos;
    }

    pub fn readByte(self: *Reader) ParserError!u8 {
        if (self.pos >= self.data.len) return error.UnexpectedEndOfBuffer;
        const b = self.data[self.pos];
        self.pos += 1;
        return b;
    }

    pub fn readBytes(self: *Reader, len: usize) ParserError![]const u8 {
        if (len > self.remaining()) return error.UnexpectedEndOfBuffer;
        const slice = self.data[self.pos .. self.pos + len];
        self.pos += len;
        return slice;
    }

    pub fn readU32(self: *Reader) ParserError!u32 {
        return self.readUleb128(u32);
    }

    pub fn readUleb128(self: *Reader, comptime T: type) ParserError!T {
        var result: T = 0;
        var shift: u7 = 0;
        const max_bits = @typeInfo(T).int.bits;
        const ShiftType = std.math.Log2Int(T);
        while (true) {
            const byte = try self.readByte();
            const val: T = @intCast(byte & 0x7F);
            if (shift < max_bits) {
                const s: ShiftType = @truncate(shift);
                result |= val << s;
            }
            if ((byte & 0x80) == 0) break;
            shift += 7;
            if (shift >= max_bits and (byte & 0x80) != 0) return error.InvalidLeb128;
        }
        return result;
    }

    pub fn readSleb128(self: *Reader, comptime T: type) ParserError!T {
        const U = std.meta.Int(.unsigned, @typeInfo(T).int.bits);
        const bits = @typeInfo(T).int.bits;
        var result: U = 0;
        var shift: u32 = 0;
        var byte: u8 = 0;
        while (true) {
            byte = try self.readByte();
            if (shift < bits) result |= @as(U, byte & 0x7F) << @intCast(shift);
            shift += 7;
            if ((byte & 0x80) == 0) break;
            if (shift >= bits + 7) return error.InvalidLeb128;
        }
        if (shift < bits and (byte & 0x40) != 0) result |= ~@as(U, 0) << @intCast(shift);
        return @bitCast(result);
    }

    pub fn readName(self: *Reader) ParserError![]const u8 {
        const len = try self.readU32();
        const name = try self.readBytes(len);
        // Names (imports, exports, custom sections) must be valid UTF-8
        if (!std.unicode.utf8ValidateSlice(name)) return error.InvalidModule;
        return name;
    }

    /// A vector count, checked against the bytes left (each element is at least `min_elem` bytes)
    pub fn readCount(self: *Reader, min_elem: usize) ParserError!u32 {
        const n = try self.readU32();
        if (@as(usize, n) * min_elem > self.remaining()) return error.UnexpectedEndOfBuffer;
        return n;
    }
};

fn readValType(r: *Reader) ParserError!ValueType {
    const b = try r.readByte();
    return switch (b) {
        0x7F, 0x7E, 0x7D, 0x7C, 0x70, 0x6F => @enumFromInt(b),
        else => error.InvalidValueType,
    };
}

fn readLimits(r: *Reader) ParserError!MemoryLimits {
    const flags = try r.readByte();
    if (flags > 1) return error.InvalidModule;
    const min = try r.readU32();
    const max: ?u32 = if (flags == 1) try r.readU32() else null;
    if (max) |m| if (m < min) return error.InvalidModule;
    return .{ .min = min, .max = max };
}

fn readTableType(r: *Reader) ParserError!TableType {
    const elem = try readValType(r);
    if (elem != .funcref and elem != .externref) return error.InvalidValueType;
    const limits = try readLimits(r);
    if (limits.min > MAX_TABLE_SIZE) return error.InvalidModule;
    return .{ .elem = elem, .limits = limits };
}

fn readGlobalType(r: *Reader) ParserError!GlobalType {
    const val = try readValType(r);
    const m = try r.readByte();
    if (m > 1) return error.InvalidModule;
    return .{ .val = val, .mutable = m == 1 };
}

pub fn readConstExpr(r: *Reader) ParserError!ConstExpr {
    const start = r.pos;
    const op = try r.readByte();
    const e: ConstExpr = switch (op) {
        0x41 => .{ .i32 = try r.readSleb128(i32) },
        0x42 => .{ .i64 = try r.readSleb128(i64) },
        0x43 => .{ .f32 = std.mem.readInt(u32, (try r.readBytes(4))[0..4], .little) },
        0x44 => .{ .f64 = std.mem.readInt(u64, (try r.readBytes(8))[0..8], .little) },
        0x23 => .{ .global_get = try r.readU32() },
        0xD0 => .{ .ref_null = try readValType(r) },
        0xD2 => .{ .ref_func = try r.readU32() },
        else => return error.InvalidModule,
    };
    if (r.pos < r.data.len and r.data[r.pos] == 0x0B) {
        r.pos += 1;
        return e;
    }
    // Extended constant expression: keep scanning allowed instructions until `end`
    while (true) {
        const b = try r.readByte();
        switch (b) {
            0x0B => return .{ .expr = r.data[start .. r.pos - 1] },
            0x41 => _ = try r.readSleb128(i32),
            0x42 => _ = try r.readSleb128(i64),
            0x43 => _ = try r.readBytes(4),
            0x44 => _ = try r.readBytes(8),
            0x23, 0xD2 => _ = try r.readU32(),
            0xD0 => _ = try r.readByte(),
            0x6A, 0x6B, 0x6C, 0x7C, 0x7D, 0x7E => {},
            else => return error.InvalidModule,
        }
    }
}

/// Parses a WebAssembly binary into a Module. The Module borrows names, code and data from `bytes`.
pub fn parseModule(allocator: std.mem.Allocator, bytes: []const u8) !Module {
    if (bytes.len < 8) return error.UnexpectedEndOfBuffer;
    if (!std.mem.eql(u8, bytes[0..4], &WASM_MAGIC)) return error.InvalidMagic;
    if (std.mem.readInt(u32, bytes[4..8], .little) != WASM_VERSION) return error.InvalidVersion;

    var types: std.ArrayList(FuncType) = .empty;
    defer types.deinit(allocator);
    errdefer for (types.items) |t| {
        allocator.free(t.params);
        allocator.free(t.results);
    };
    var imports: std.ArrayList(Import) = .empty;
    defer imports.deinit(allocator);
    var func_types: std.ArrayList(u32) = .empty;
    defer func_types.deinit(allocator);
    var tables: std.ArrayList(TableType) = .empty;
    defer tables.deinit(allocator);
    var globals: std.ArrayList(Global) = .empty;
    defer globals.deinit(allocator);
    var exports: std.ArrayList(Export) = .empty;
    defer exports.deinit(allocator);
    var elements: std.ArrayList(Element) = .empty;
    defer elements.deinit(allocator);
    errdefer for (elements.items) |e| allocator.free(e.funcs);
    var codes: std.ArrayList(FunctionBody) = .empty;
    defer codes.deinit(allocator);
    errdefer for (codes.items) |c| allocator.free(c.locals);
    var datas: std.ArrayList(DataSegment) = .empty;
    defer datas.deinit(allocator);
    var customs: std.ArrayList(Custom) = .empty;
    defer customs.deinit(allocator);

    var has_memory = false;
    var mem_limits = MemoryLimits{ .min = 0, .max = null };
    var start_func: ?u32 = null;
    var data_count: ?u32 = null;
    var n_imp_funcs: u32 = 0;
    var n_imp_tables: u32 = 0;
    var n_imp_mems: u32 = 0;
    var n_imp_globals: u32 = 0;
    var last_id: u8 = 0;

    var reader = Reader.init(bytes);
    reader.pos = 8;
    while (reader.hasMore()) {
        const section_offset = reader.pos;
        const id_byte = try reader.readByte();
        const len = try reader.readU32();
        const sec = try reader.readBytes(len);
        var r = Reader.init(sec);

        // Non-custom sections appear at most once and in order (data_count sits before code)
        if (id_byte != 0) {
            const order: u8 = switch (id_byte) {
                1...9 => id_byte,
                12 => 10, // data_count
                10 => 11,
                11 => 12,
                else => return error.InvalidSectionId,
            };
            if (order <= last_id) return error.InvalidModule;
            last_id = order;
        }

        switch (@as(SectionId, @enumFromInt(id_byte))) {
            .custom => {
                const name = try r.readName();
                try customs.append(allocator, .{ .name = name, .data = sec[r.pos..], .section_offset = section_offset });
                continue;
            },
            .type => {
                const n = try r.readCount(3);
                for (0..n) |_| {
                    if (try r.readByte() != 0x60) return error.InvalidValueType;
                    const np = try r.readCount(1);
                    const params = try allocator.alloc(ValueType, np);
                    errdefer allocator.free(params);
                    for (params) |*p| p.* = try readValType(&r);
                    const nr = try r.readCount(1);
                    const results = try allocator.alloc(ValueType, nr);
                    errdefer allocator.free(results);
                    for (results) |*p| p.* = try readValType(&r);
                    try types.append(allocator, .{ .params = params, .results = results });
                }
            },
            .import => {
                const n = try r.readCount(4);
                for (0..n) |_| {
                    const mod_name = try r.readName();
                    const field = try r.readName();
                    const desc: ImportDesc = switch (try r.readByte()) {
                        0x00 => blk: {
                            n_imp_funcs += 1;
                            break :blk .{ .func = try r.readU32() };
                        },
                        0x01 => blk: {
                            n_imp_tables += 1;
                            break :blk .{ .table = try readTableType(&r) };
                        },
                        0x02 => blk: {
                            n_imp_mems += 1;
                            break :blk .{ .memory = try readLimits(&r) };
                        },
                        0x03 => blk: {
                            n_imp_globals += 1;
                            break :blk .{ .global = try readGlobalType(&r) };
                        },
                        else => return error.InvalidModule,
                    };
                    try imports.append(allocator, .{ .module_name = mod_name, .field_name = field, .desc = desc });
                }
            },
            .function => {
                const n = try r.readCount(1);
                if (n > MAX_FUNCTIONS) return error.InvalidModule;
                for (0..n) |_| try func_types.append(allocator, try r.readU32());
            },
            .table => {
                const n = try r.readCount(3);
                for (0..n) |_| try tables.append(allocator, try readTableType(&r));
            },
            .memory => {
                const n = try r.readCount(2);
                if (n + n_imp_mems > 1) return error.InvalidModule; // one memory in WebAssembly 1.0
                if (n == 1) {
                    mem_limits = try readLimits(&r);
                    if (mem_limits.min > 65536) return error.InvalidModule;
                    if (mem_limits.max) |mx| if (mx > 65536) return error.InvalidModule;
                    has_memory = true;
                }
            },
            .global => {
                const n = try r.readCount(4);
                for (0..n) |_| {
                    const ty = try readGlobalType(&r);
                    try globals.append(allocator, .{ .ty = ty, .init = try readConstExpr(&r) });
                }
            },
            .export_sec => {
                const n = try r.readCount(3);
                for (0..n) |_| {
                    const name = try r.readName();
                    const kind_byte = try r.readByte();
                    if (kind_byte > @intFromEnum(ExportDesc.global)) return error.InvalidModule;
                    try exports.append(allocator, .{ .name = name, .kind = @enumFromInt(kind_byte), .index = try r.readU32() });
                }
            },
            .start => start_func = try r.readU32(),
            .element => {
                const n = try r.readCount(2);
                for (0..n) |_| {
                    const flags = try r.readU32();
                    if (flags > 7) return error.InvalidModule;
                    var mode: SegmentMode = .active;
                    var table: u32 = 0;
                    var offset: ConstExpr = .{ .i32 = 0 };
                    if (flags & 1 == 0) {
                        if (flags & 2 != 0) table = try r.readU32();
                        offset = try readConstExpr(&r);
                    } else {
                        mode = if (flags & 2 != 0) .declarative else .passive;
                    }
                    const uses_exprs = flags & 4 != 0;
                    if (flags & 3 != 0) {
                        // elemkind (0x00 = funcref) or reftype
                        const k = try r.readByte();
                        if (!uses_exprs and k != 0x00) return error.InvalidModule;
                        if (uses_exprs and k != 0x70 and k != 0x6F) return error.InvalidModule;
                    }
                    const cnt = try r.readCount(1);
                    const funcs = try allocator.alloc(?u32, cnt);
                    errdefer allocator.free(funcs);
                    for (funcs) |*f| {
                        if (uses_exprs) {
                            f.* = switch (try readConstExpr(&r)) {
                                .ref_func => |fi| fi,
                                .ref_null, .global_get, .expr => null,
                                else => return error.InvalidModule,
                            };
                        } else f.* = try r.readU32();
                    }
                    try elements.append(allocator, .{ .mode = mode, .table = table, .offset = offset, .funcs = funcs });
                }
            },
            .data_count => data_count = try r.readU32(),
            .code => {
                const n = try r.readCount(1);
                if (n != func_types.items.len) return error.InvalidModule;
                for (0..n) |_| {
                    const size = try r.readU32();
                    const body = try r.readBytes(size);
                    var br = Reader.init(body);
                    const ndecl = try br.readCount(2);
                    const locals = try allocator.alloc(LocalDecl, ndecl);
                    errdefer allocator.free(locals);
                    var total: u64 = 0;
                    for (locals) |*l| {
                        l.count = try br.readU32();
                        l.ty = try readValType(&br);
                        total += l.count;
                        if (total > MAX_LOCALS_PER_FUNCTION) return error.InvalidModule;
                    }
                    const code = body[br.pos..];
                    if (code.len == 0 or code[code.len - 1] != 0x0B) return error.InvalidModule;
                    try codes.append(allocator, .{ .local_count = @intCast(total), .locals = locals, .code = code });
                }
            },
            .data => {
                const n = try r.readCount(1);
                if (data_count) |dc| if (dc != n) return error.InvalidModule;
                for (0..n) |_| {
                    const flags = try r.readU32();
                    var mode: SegmentMode = .active;
                    var mem_idx: u32 = 0;
                    var expr: ConstExpr = .{ .i32 = 0 };
                    switch (flags) {
                        0 => expr = try readConstExpr(&r),
                        1 => mode = .passive,
                        2 => {
                            mem_idx = try r.readU32();
                            expr = try readConstExpr(&r);
                        },
                        else => return error.InvalidModule,
                    }
                    const dlen = try r.readU32();
                    const payload = try r.readBytes(dlen);
                    const off: u32 = switch (expr) {
                        .i32 => |v| @bitCast(v),
                        else => 0,
                    };
                    try datas.append(allocator, .{ .memory_index = mem_idx, .mode = mode, .offset_expr = expr, .offset = off, .data = payload });
                }
            },
            _ => return error.InvalidSectionId,
        }
        if (r.hasMore()) return error.InvalidModule; // section length must match its contents
    }
    if (func_types.items.len != codes.items.len) return error.InvalidModule;

    var m = Module{
        .raw = bytes,
        .types = &.{},
        .imports = &.{},
        .function_types = &.{},
        .tables = &.{},
        .has_memory = has_memory,
        .memory_limits = mem_limits,
        .globals = &.{},
        .exports = &.{},
        .start_func_idx = start_func,
        .elements = &.{},
        .codes = &.{},
        .data_segments = &.{},
        .data_count = data_count,
        .customs = &.{},
        .num_imported_funcs = n_imp_funcs,
        .num_imported_tables = n_imp_tables,
        .num_imported_memories = n_imp_mems,
        .num_imported_globals = n_imp_globals,
    };
    // Hand ownership over one list at a time; on failure free what was already transferred
    errdefer m.deinit(allocator);
    m.customs = try customs.toOwnedSlice(allocator);
    m.data_segments = try datas.toOwnedSlice(allocator);
    m.codes = try codes.toOwnedSlice(allocator);
    m.elements = try elements.toOwnedSlice(allocator);
    m.exports = try exports.toOwnedSlice(allocator);
    m.globals = try globals.toOwnedSlice(allocator);
    m.tables = try tables.toOwnedSlice(allocator);
    m.function_types = try func_types.toOwnedSlice(allocator);
    m.imports = try imports.toOwnedSlice(allocator);
    m.types = try types.toOwnedSlice(allocator);
    return m;
}
