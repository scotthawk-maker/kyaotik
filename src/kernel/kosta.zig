//! ============================================================================
//! 🛡️ KOSTA: Kyaotik Typed Standard Assembly (Prototype v0.1)
//! ============================================================================
//! Designed in collaboration with Reese (Kyaotik Ring-0 Sovereign Intelligence).
//!
//! Foundational Invariants:
//! 1. Direct Native Lowering: Transpiles to pure, idiomatic Zig 0.16 (zero VM/runtime).
//! 2. Strict Fixed-Width Determinism: Explicit integer widths, zero implicit casts, no floats.
//! 3. Zero Heap / No GC: All parsing and transpilation occurs in caller-supplied buffers.
//! ============================================================================

const std = @import("std");

pub const TokenTag = enum {
    // Keywords
    kw_struct,
    kw_fn,
    kw_let,
    kw_mut,
    kw_if,
    kw_else,
    kw_while,
    kw_return,
    kw_ref,

    // Types
    type_u8,
    type_u16,
    type_u32,
    type_u64,
    type_i8,
    type_i16,
    type_i32,
    type_i64,
    type_usize,
    type_bool,

    // Literals & Identifiers
    identifier,
    number,

    // Punctuation & Delimiters
    brace_open, // {
    brace_close, // }
    paren_open, // (
    paren_close, // )
    bracket_open, // [
    bracket_close, // ]
    semicolon, // ;
    colon, // :
    comma, // ,
    arrow, // ->
    dot, // .

    // Operators
    plus, // +
    minus, // -
    star, // *
    slash, // /
    percent, // %
    ampersand, // &
    pipe, // |
    caret, // ^
    shl, // <<
    shr, // >>
    eq, // =
    eq_eq, // ==
    bang_eq, // !=
    lt, // <
    lte, // <=
    gt, // >
    gte, // >=
    and_and, // &&
    or_or, // ||

    eof,
    invalid,
};

pub const Token = struct {
    tag: TokenTag,
    slice: []const u8,
    offset: usize,
};

pub const Tokenizer = struct {
    src: []const u8,
    pos: usize = 0,

    pub fn init(src: []const u8) Tokenizer {
        return .{ .src = src, .pos = 0 };
    }

    pub fn next(self: *Tokenizer) Token {
        self.skipWhitespaceAndComments();

        if (self.pos >= self.src.len) {
            return .{ .tag = .eof, .slice = "", .offset = self.pos };
        }

        const start = self.pos;
        const c = self.src[self.pos];

        // 1. Punctuation & Multi-char operators
        switch (c) {
            '{' => return self.single(.brace_open),
            '}' => return self.single(.brace_close),
            '(' => return self.single(.paren_open),
            ')' => return self.single(.paren_close),
            '[' => return self.single(.bracket_open),
            ']' => return self.single(.bracket_close),
            ';' => return self.single(.semicolon),
            ':' => return self.single(.colon),
            ',' => return self.single(.comma),
            '.' => return self.single(.dot),
            '+' => return self.single(.plus),
            '*' => return self.single(.star),
            '/' => return self.single(.slash),
            '%' => return self.single(.percent),
            '^' => return self.single(.caret),
            '-' => {
                if (self.matchChar('>')) return self.makeToken(.arrow, start);
                return self.single(.minus);
            },
            '=' => {
                if (self.matchChar('=')) return self.makeToken(.eq_eq, start);
                return self.single(.eq);
            },
            '!' => {
                if (self.matchChar('=')) return self.makeToken(.bang_eq, start);
                return self.single(.invalid);
            },
            '<' => {
                if (self.matchChar('=')) return self.makeToken(.lte, start);
                if (self.matchChar('<')) return self.makeToken(.shl, start);
                return self.single(.lt);
            },
            '>' => {
                if (self.matchChar('=')) return self.makeToken(.gte, start);
                if (self.matchChar('>')) return self.makeToken(.shr, start);
                return self.single(.gt);
            },
            '&' => {
                if (self.matchChar('&')) return self.makeToken(.and_and, start);
                return self.single(.ampersand);
            },
            '|' => {
                if (self.matchChar('|')) return self.makeToken(.or_or, start);
                return self.single(.pipe);
            },
            else => {},
        }

        // 2. Numbers (decimal and hex 0x...)
        if (std.ascii.isDigit(c)) {
            if (c == '0' and self.pos + 1 < self.src.len and (self.src[self.pos + 1] == 'x' or self.src[self.pos + 1] == 'X')) {
                self.pos += 2;
                while (self.pos < self.src.len and std.ascii.isHex(self.src[self.pos])) {
                    self.pos += 1;
                }
            } else {
                while (self.pos < self.src.len and (std.ascii.isDigit(self.src[self.pos]) or self.src[self.pos] == '_')) {
                    self.pos += 1;
                }
            }
            return self.makeToken(.number, start);
        }

        // 3. Identifiers & Keywords
        if (std.ascii.isAlphabetic(c) or c == '_') {
            while (self.pos < self.src.len and (std.ascii.isAlphanumeric(self.src[self.pos]) or self.src[self.pos] == '_')) {
                self.pos += 1;
            }
            const ident = self.src[start..self.pos];
            const tag = classifyIdentifier(ident);
            return .{ .tag = tag, .slice = ident, .offset = start };
        }

        self.pos += 1;
        return .{ .tag = .invalid, .slice = self.src[start..self.pos], .offset = start };
    }

    fn single(self: *Tokenizer, tag: TokenTag) Token {
        const start = self.pos;
        self.pos += 1;
        return .{ .tag = tag, .slice = self.src[start..self.pos], .offset = start };
    }

    fn matchChar(self: *Tokenizer, expected: u8) bool {
        if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == expected) {
            self.pos += 2;
            return true;
        }
        return false;
    }

    fn makeToken(self: *const Tokenizer, tag: TokenTag, start: usize) Token {
        return .{ .tag = tag, .slice = self.src[start..self.pos], .offset = start };
    }

    fn skipWhitespaceAndComments(self: *Tokenizer) void {
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if (std.ascii.isWhitespace(c)) {
                self.pos += 1;
            } else if (c == '/' and self.pos + 1 < self.src.len and self.src[self.pos + 1] == '/') {
                // Line comment
                self.pos += 2;
                while (self.pos < self.src.len and self.src[self.pos] != '\n') {
                    self.pos += 1;
                }
            } else {
                break;
            }
        }
    }
};

fn classifyIdentifier(s: []const u8) TokenTag {
    if (std.mem.eql(u8, s, "struct")) return .kw_struct;
    if (std.mem.eql(u8, s, "fn")) return .kw_fn;
    if (std.mem.eql(u8, s, "let")) return .kw_let;
    if (std.mem.eql(u8, s, "mut")) return .kw_mut;
    if (std.mem.eql(u8, s, "if")) return .kw_if;
    if (std.mem.eql(u8, s, "else")) return .kw_else;
    if (std.mem.eql(u8, s, "while")) return .kw_while;
    if (std.mem.eql(u8, s, "return")) return .kw_return;
    if (std.mem.eql(u8, s, "ref")) return .kw_ref;

    // Fixed-width types (C/Rust/Zig aliases)
    if (std.mem.eql(u8, s, "u8")) return .type_u8;
    if (std.mem.eql(u8, s, "u16")) return .type_u16;
    if (std.mem.eql(u8, s, "u32") or std.mem.eql(u8, s, "uint32") or std.mem.eql(u8, s, "uint32_t")) return .type_u32;
    if (std.mem.eql(u8, s, "u64") or std.mem.eql(u8, s, "uint64") or std.mem.eql(u8, s, "uint64_t") or std.mem.eql(u8, s, "uint32_64")) return .type_u64;
    if (std.mem.eql(u8, s, "i8")) return .type_i8;
    if (std.mem.eql(u8, s, "i16")) return .type_i16;
    if (std.mem.eql(u8, s, "i32") or std.mem.eql(u8, s, "int32") or std.mem.eql(u8, s, "int32_t")) return .type_i32;
    if (std.mem.eql(u8, s, "i64") or std.mem.eql(u8, s, "int64") or std.mem.eql(u8, s, "int64_t")) return .type_i64;
    if (std.mem.eql(u8, s, "usize") or std.mem.eql(u8, s, "size_t")) return .type_usize;
    if (std.mem.eql(u8, s, "bool")) return .type_bool;

    return .identifier;
}

pub fn typeTagToZig(tag: TokenTag) []const u8 {
    return switch (tag) {
        .type_u8 => "u8",
        .type_u16 => "u16",
        .type_u32 => "u32",
        .type_u64 => "u64",
        .type_i8 => "i8",
        .type_i16 => "i16",
        .type_i32 => "i32",
        .type_i64 => "i64",
        .type_usize => "usize",
        .type_bool => "bool",
        else => "u64",
    };
}

/// ============================================================================
/// 🚀 Zero-Heap KOSTA Transpiler to Pure Zig 0.16
/// ============================================================================
/// Directly maps KOSTA AST tokens into standard Zig 0.16.0 source code.
pub const Transpiler = struct {
    tok: Tokenizer,
    cur: Token,
    out: []u8,
    out_pos: usize = 0,
    indent_level: usize = 0,

    pub fn init(source: []const u8, out_buf: []u8) Transpiler {
        var t = Tokenizer.init(source);
        const first = t.next();
        return .{
            .tok = t,
            .cur = first,
            .out = out_buf,
            .out_pos = 0,
            .indent_level = 0,
        };
    }

    fn advance(self: *Transpiler) Token {
        const prev = self.cur;
        self.cur = self.tok.next();
        return prev;
    }

    fn eat(self: *Transpiler, tag: TokenTag) bool {
        if (self.cur.tag == tag) {
            _ = self.advance();
            return true;
        }
        return false;
    }

    fn expect(self: *Transpiler, tag: TokenTag) !Token {
        if (self.cur.tag == tag) {
            return self.advance();
        }
        return error.UnexpectedToken;
    }

    fn write(self: *Transpiler, bytes: []const u8) !void {
        if (self.out_pos + bytes.len > self.out.len) return error.BufferOverflow;
        @memcpy(self.out[self.out_pos .. self.out_pos + bytes.len], bytes);
        self.out_pos += bytes.len;
    }

    fn writeIndent(self: *Transpiler) !void {
        var i: usize = 0;
        while (i < self.indent_level) : (i += 1) {
            try self.write("    ");
        }
    }

    /// Transpile full KOSTA translation unit into output buffer
    pub fn transpile(self: *Transpiler) ![]const u8 {
        try self.write("//! Generated by KaOS KOSTA Bare-Metal Transpiler v0.1\n");
        try self.write("//! Target: Pure Freestanding Zig 0.16.0 (Ring 0, zero libc, zero GC)\n\n");

        while (self.cur.tag != .eof) {
            switch (self.cur.tag) {
                .kw_struct => try self.transpileStruct(),
                .kw_fn => try self.transpileFunction(),
                else => {
                    _ = self.advance();
                },
            }
        }

        return self.out[0..self.out_pos];
    }

    fn transpileStruct(self: *Transpiler) !void {
        _ = try self.expect(.kw_struct);
        const name_tok = try self.expect(.identifier);
        _ = try self.expect(.brace_open);

        try self.write("pub const ");
        // Capitalize struct name if lowercase for Zig convention
        if (name_tok.slice.len > 0 and std.ascii.isLower(name_tok.slice[0])) {
            const first_upper = [1]u8{std.ascii.toUpper(name_tok.slice[0])};
            try self.write(&first_upper);
            if (name_tok.slice.len > 1) {
                try self.write(name_tok.slice[1..]);
            }
        } else {
            try self.write(name_tok.slice);
        }
        try self.write(" = extern struct {\n");
        self.indent_level += 1;

        // Parse fields (supports both `type name;` and `name: type;`, with optional semicolons)
        while (self.cur.tag != .brace_close and self.cur.tag != .eof) {
            try self.writeIndent();
            if (self.isType(self.cur.tag)) {
                // C/KOSTA style: `uint32 src_pkgs;`
                const type_tok = self.advance();
                const field_tok = try self.expect(.identifier);
                _ = self.eat(.semicolon);

                try self.write(field_tok.slice);
                try self.write(": ");
                try self.write(typeTagToZig(type_tok.tag));
                try self.write(" = 0,\n");
            } else if (self.cur.tag == .identifier) {
                // Rust/Zig style: `src_pkgs: u32;`
                const field_tok = self.advance();
                if (self.eat(.colon)) {
                    const type_tok = self.advance();
                    _ = self.eat(.semicolon);
                    try self.write(field_tok.slice);
                    try self.write(": ");
                    try self.write(typeTagToZig(type_tok.tag));
                    try self.write(" = 0,\n");
                } else if (self.eat(.eq)) {
                    // Default value expression: skip to newline or semicolon
                    while (self.cur.tag != .semicolon and self.cur.tag != .brace_close and self.cur.tag != .eof) {
                        _ = self.advance();
                    }
                    _ = self.eat(.semicolon);
                } else {
                    _ = self.eat(.semicolon);
                }
            } else {
                _ = self.advance();
            }
        }

        _ = try self.expect(.brace_close);
        _ = self.eat(.semicolon);
        self.indent_level -= 1;
        try self.write("};\n\n");
    }

    fn transpileFunction(self: *Transpiler) !void {
        _ = try self.expect(.kw_fn);
        const name_tok = try self.expect(.identifier);
        _ = try self.expect(.paren_open);

        try self.write("pub fn ");
        try self.write(name_tok.slice);
        try self.write("(");

        var first_param = true;
        while (self.cur.tag != .paren_close and self.cur.tag != .eof) {
            if (!first_param) try self.write(", ");
            first_param = false;

            const is_ref = self.eat(.kw_ref);
            const is_mut = self.eat(.kw_mut);
            _ = is_ref;
            _ = is_mut;

            const p_name = try self.expect(.identifier);

            if (self.eat(.colon)) {
                // Type
                if (self.eat(.star)) {
                    // Pointer type: *const u8 or *mut u8
                    const is_const = self.eat(.identifier); // 'const' or 'mut'
                    _ = is_const;
                    const p_type = self.advance();
                    try self.write(p_name.slice);
                    try self.write(": [*]const ");
                    if (p_type.tag == .identifier) {
                        try self.write(p_type.slice);
                    } else {
                        try self.write(typeTagToZig(p_type.tag));
                    }
                } else {
                    const p_type = self.advance();
                    try self.write(p_name.slice);
                    try self.write(": ");
                    if (p_type.tag == .identifier) {
                        try self.write(p_type.slice);
                    } else {
                        try self.write(typeTagToZig(p_type.tag));
                    }
                }
            } else {
                try self.write(p_name.slice);
                try self.write(": anytype");
            }

            _ = self.eat(.comma);
        }

        _ = try self.expect(.paren_close);

        // Return type
        if (self.eat(.arrow)) {
            const ret_type = self.advance();
            try self.write(") ");
            try self.write(typeTagToZig(ret_type.tag));
            try self.write(" {\n");
        } else {
            try self.write(") void {\n");
        }

        self.indent_level += 1;
        try self.transpileBlock();
        self.indent_level -= 1;
        try self.write("}\n\n");
    }

    fn transpileBlock(self: *Transpiler) !void {
        _ = try self.expect(.brace_open);

        while (self.cur.tag != .brace_close and self.cur.tag != .eof) {
            try self.transpileStatement();
        }

        _ = try self.expect(.brace_close);
    }

    fn transpileStatement(self: *Transpiler) anyerror!void {
        switch (self.cur.tag) {
            .kw_let => {
                _ = self.advance();
                const is_mut = self.eat(.kw_mut);
                const var_name = try self.expect(.identifier);

                try self.writeIndent();
                if (is_mut) {
                    try self.write("var ");
                } else {
                    try self.write("const ");
                }
                try self.write(var_name.slice);

                if (self.eat(.colon)) {
                    const var_type = self.advance();
                    try self.write(": ");
                    try self.write(typeTagToZig(var_type.tag));
                }

                _ = try self.expect(.eq);
                try self.write(" = ");
                try self.transpileExpression();
                try self.write(";\n");
                _ = self.eat(.semicolon);
            },
            .kw_if => {
                _ = self.advance();
                try self.writeIndent();
                try self.write("if (");
                try self.transpileCondition();
                try self.write(") {\n");
                self.indent_level += 1;
                try self.transpileBlock();
                self.indent_level -= 1;
                try self.writeIndent();
                try self.write("}\n");

                if (self.eat(.kw_else)) {
                    try self.writeIndent();
                    try self.write("else {\n");
                    self.indent_level += 1;
                    try self.transpileBlock();
                    self.indent_level -= 1;
                    try self.writeIndent();
                    try self.write("}\n");
                }
            },
            .kw_while => {
                _ = self.advance();
                try self.writeIndent();
                try self.write("while (");
                try self.transpileCondition();
                try self.write(") {\n");
                self.indent_level += 1;
                try self.transpileBlock();
                self.indent_level -= 1;
                try self.writeIndent();
                try self.write("}\n");
            },
            .kw_return => {
                _ = self.advance();
                try self.writeIndent();
                try self.write("return");
                if (self.cur.tag != .semicolon and self.cur.tag != .brace_close) {
                    try self.write(" ");
                    try self.transpileExpression();
                }
                try self.write(";\n");
                _ = self.eat(.semicolon);
            },
            .identifier => {
                // Assignment or call statement
                const ident = self.advance();
                try self.writeIndent();
                try self.write(ident.slice);

                if (self.eat(.eq)) {
                    try self.write(" = ");
                    try self.transpileExpression();
                    try self.write(";\n");
                } else if (self.eat(.paren_open)) {
                    try self.write("(");
                    while (self.cur.tag != .paren_close and self.cur.tag != .eof) {
                        try self.write(self.cur.slice);
                        _ = self.advance();
                    }
                    _ = try self.expect(.paren_close);
                    try self.write(");\n");
                }
                _ = self.eat(.semicolon);
            },
            else => {
                _ = self.advance();
            },
        }
    }

    fn transpileCondition(self: *Transpiler) !void {
        var first = true;
        var prev_tag: ?TokenTag = null;
        while (self.cur.tag != .brace_open and self.cur.tag != .eof) {
            const no_space = first or
                self.cur.tag == .arrow or self.cur.tag == .dot or
                self.cur.tag == .paren_close or self.cur.tag == .bracket_close or
                prev_tag == .arrow or prev_tag == .dot or prev_tag == .paren_open or prev_tag == .bracket_open;

            if (!no_space) {
                try self.write(" ");
            }
            first = false;
            prev_tag = self.cur.tag;

            switch (self.cur.tag) {
                .arrow => {
                    try self.write(".");
                    _ = self.advance();
                },
                .and_and => {
                    try self.write("and");
                    _ = self.advance();
                },
                .or_or => {
                    try self.write("or");
                    _ = self.advance();
                },
                else => {
                    try self.write(self.cur.slice);
                    _ = self.advance();
                },
            }
        }
    }

    fn transpileExpression(self: *Transpiler) !void {
        var first = true;
        var prev_tag: ?TokenTag = null;
        while (self.cur.tag != .semicolon and self.cur.tag != .brace_close and self.cur.tag != .eof) {
            const no_space = first or
                self.cur.tag == .arrow or self.cur.tag == .dot or
                self.cur.tag == .paren_close or self.cur.tag == .bracket_close or self.cur.tag == .comma or
                prev_tag == .arrow or prev_tag == .dot or prev_tag == .paren_open or prev_tag == .bracket_open;

            if (!no_space) {
                try self.write(" ");
            }
            first = false;
            prev_tag = self.cur.tag;

            switch (self.cur.tag) {
                .arrow => {
                    try self.write(".");
                    _ = self.advance();
                },
                .slash => {
                    try self.write("/");
                    _ = self.advance();
                },
                .and_and => {
                    try self.write("and");
                    _ = self.advance();
                },
                .or_or => {
                    try self.write("or");
                    _ = self.advance();
                },
                else => {
                    try self.write(self.cur.slice);
                    _ = self.advance();
                },
            }
        }
    }

    fn isType(self: *const Transpiler, tag: TokenTag) bool {
        _ = self;
        return switch (tag) {
            .type_u8, .type_u16, .type_u32, .type_u64, .type_i8, .type_i16, .type_i32, .type_i64, .type_usize, .type_bool => true,
            else => false,
        };
    }
};

/// High-level API: Transpiles a KOSTA snippet into pure Zig 0.16 source code.
pub fn transpile(source: []const u8, out_buf: []u8) ![]const u8 {
    var tr = Transpiler.init(source, out_buf);
    return tr.transpile();
}

// ============================================================================
// Unit Tests & Invariant Verification
// ============================================================================

test "kosta: tokenize basic tokens" {
    const src = "struct packet { uint32 src_pkgs; uint32 dst_pkgs; }";
    var tok = Tokenizer.init(src);

    const t1 = tok.next();
    try std.testing.expectEqual(TokenTag.kw_struct, t1.tag);

    const t2 = tok.next();
    try std.testing.expectEqual(TokenTag.identifier, t2.tag);
    try std.testing.expectEqualStrings("packet", t2.slice);

    const t3 = tok.next();
    try std.testing.expectEqual(TokenTag.brace_open, t3.tag);

    const t4 = tok.next();
    try std.testing.expectEqual(TokenTag.type_u32, t4.tag);
}

test "kosta: transpile reese packet struct" {
    const kosta_code =
        \\struct packet {
        \\    uint32 src_pkgs;
        \\    uint32 dst_pkgs;
        \\}
    ;

    var buf: [1024]u8 = undefined;
    const zig_code = try transpile(kosta_code, &buf);

    try std.testing.expect(std.mem.indexOf(u8, zig_code, "pub const Packet = extern struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "src_pkgs: u32 = 0,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "dst_pkgs: u32 = 0,") != null);
}

test "kosta: transpile reese solve function" {
    const kosta_code =
        \\fn solve(x: i32, y: i32) -> i16 {
        \\    if x == 0 && y == 0 { return 1; }
        \\    let mut a = x / 128;
        \\    let mut b = y / 128;
        \\    while a > 0 || b > 0 {
        \\        a = a - 1;
        \\    }
        \\    return a;
        \\}
    ;

    var buf: [2048]u8 = undefined;
    const zig_code = try transpile(kosta_code, &buf);

    try std.testing.expect(std.mem.indexOf(u8, zig_code, "pub fn solve(x: i32, y: i32) i16 {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "if (x == 0 and y == 0) {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "var a = x / 128;") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "while (a > 0 or b > 0) {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "return a;") != null);
}

test "kosta: transpile checksum function with pointer ref" {
    const kosta_code =
        \\struct astra {
        \\    uint32 hash;
        \\    usize len;
        \\}
        \\
        \\fn compute_checksum(ref data: *const u8, ref len: usize) -> u32 {
        \\    let mut a = 5381;
        \\    let mut i = 0;
        \\    while i < len {
        \\        a = (a * 31) ^ data[i];
        \\        i = i + 1;
        \\    }
        \\    return a;
        \\}
    ;

    var buf: [2048]u8 = undefined;
    const zig_code = try transpile(kosta_code, &buf);

    try std.testing.expect(std.mem.indexOf(u8, zig_code, "pub const Astra = extern struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "pub fn compute_checksum(data: [*]const u8, len: usize) u32 {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "var a = 5381;") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "while (i < len) {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "return a;") != null);
}

test "kosta: transpile reese packet queue ring buffer" {
    const kosta_code =
        \\struct Packet {
        \\    src_port: uint32
        \\    dst_port: uint32
        \\    length: u32
        \\    checksum: u32
        \\}
        \\
        \\struct PacketQueue {
        \\    head: usize
        \\    tail: usize
        \\    capacity: usize
        \\}
        \\
        \\fn is_empty(ref q) -> bool {
        \\    let mut ptr = q->head;
        \\    return ptr == 0;
        \\}
        \\
        \\fn is_full(ref q, cap: usize) -> bool {
        \\    let mut ptr = q->tail;
        \\    return ptr + cap == q->capacity;
        \\}
    ;

    var buf: [2048]u8 = undefined;
    const zig_code = try transpile(kosta_code, &buf);

    try std.testing.expect(std.mem.indexOf(u8, zig_code, "pub const Packet = extern struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "pub const PacketQueue = extern struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "pub fn is_empty(q: anytype) bool {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "var ptr = q.head;") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "pub fn is_full(q: anytype, cap: usize) bool {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "return ptr + cap == q.capacity;") != null);
}

test "kosta: transpile reese wal validator" {
    const kosta_code =
        \\struct WalHeader {
        \\    magic: uint64
        \\    version: uint32
        \\    checksum: uint32
        \\    seq: uint64
        \\    epoch: uint64
        \\}
        \\
        \\fn is_valid_wal(ref h: *const WalHeader) -> bool {
        \\    if h->magic != 0x4B414F535F57414C || h->version != 1 {
        \\        return false;
        \\    }
        \\    return true;
        \\}
        \\
        \\fn is_wal_monotonic(ref h: *const WalHeader, expected_seq: uint64) -> bool {
        \\    if h->seq != expected_seq {
        \\        return false;
        \\    }
        \\    return true;
        \\}
    ;

    var buf: [2048]u8 = undefined;
    const zig_code = try transpile(kosta_code, &buf);

    try std.testing.expect(std.mem.indexOf(u8, zig_code, "pub const WalHeader = extern struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "magic: u64 = 0,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "pub fn is_valid_wal(h: [*]const WalHeader) bool {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "if (h.magic != 0x4B414F535F57414C or h.version != 1) {") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_code, "pub fn is_wal_monotonic(h: [*]const WalHeader, expected_seq: u64) bool {") != null);
}
