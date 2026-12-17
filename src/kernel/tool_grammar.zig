//! Character-level grammar for one LFM2 tool call body: `[name(key=value, ...)]`, the text between
//! <|tool_call_start|> and <|tool_call_end|>. Names and keys come from the request's tool schemas;
//! `)` is refused until every required key is set. Pure: tier2 masks each decode step with `accepts`.
//! ponytail: one call per turn and scalar values only (strings, numbers, True/False/None); JSON
//! list/object arguments and parallel calls are the upgrade if a harness needs them.
const std = @import("std");

pub const Spec = struct {
    name: []const u8,
    keys: []const []const u8,
    required_mask: u64 = 0, // bit i = keys[i] is required
};

const State = enum { open, name, args, key, value, str, str_esc, num, word, after_value, after_comma, close, done };
const WORDS = [_][]const u8{ "True", "False", "None", "true", "false", "null" };

pub const Grammar = struct {
    specs: []const Spec,
    state: State = .open,
    buf: [64]u8 = undefined,
    len: usize = 0,
    tool: usize = 0,
    used: u64 = 0,
    quote: u8 = 0,
    spaced: bool = false,

    pub fn init(specs: []const Spec) Grammar {
        return .{ .specs = specs };
    }

    pub fn done(g: *const Grammar) bool {
        return g.state == .done;
    }

    /// True when every byte of `text` keeps the call valid (`text` empty is refused: no progress).
    pub fn accepts(g: *const Grammar, text: []const u8) bool {
        if (text.len == 0) return false;
        var c = g.*;
        for (text) |ch| if (!c.feed(ch)) return false;
        return true;
    }

    pub fn feedAll(g: *Grammar, text: []const u8) bool {
        for (text) |ch| if (!g.feed(ch)) return false;
        return true;
    }

    fn word(g: *const Grammar) []const u8 {
        return g.buf[0..g.len];
    }

    fn push(g: *Grammar, ch: u8) bool {
        if (g.len == g.buf.len) return false;
        g.buf[g.len] = ch;
        g.len += 1;
        return true;
    }

    fn isIdent(ch: u8) bool {
        return std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-' or ch == '.';
    }

    /// Index of a free key of the chosen tool equal to (exact) or starting with the buffer.
    fn keyMatch(g: *const Grammar, exact: bool) ?usize {
        for (g.specs[g.tool].keys, 0..) |k, i| {
            if (g.used & (@as(u64, 1) << @intCast(i)) != 0) continue;
            if (if (exact) std.mem.eql(u8, k, g.word()) else std.mem.startsWith(u8, k, g.word())) return i;
        }
        return null;
    }

    fn closeOk(g: *const Grammar) bool {
        const req = g.specs[g.tool].required_mask;
        return g.used & req == req;
    }

    fn startKey(g: *Grammar, ch: u8) bool {
        g.len = 0;
        if (!(std.ascii.isAlphabetic(ch) or ch == '_') or !g.push(ch) or g.keyMatch(false) == null) return false;
        g.state = .key;
        return true;
    }

    fn endValue(g: *Grammar, ch: u8) bool {
        if (ch == ',') {
            g.state = .after_comma;
            g.spaced = false;
            return true;
        }
        if (ch == ')' and g.closeOk()) {
            g.state = .close;
            return true;
        }
        return false;
    }

    pub fn feed(g: *Grammar, ch: u8) bool {
        switch (g.state) {
            .open => {
                if (ch != '[') return false;
                g.state = .name;
                g.len = 0;
            },
            .name => {
                if (ch == '(') {
                    for (g.specs, 0..) |s, i| if (std.mem.eql(u8, s.name, g.word())) {
                        g.tool = i;
                        g.used = 0;
                        g.state = .args;
                        return true;
                    };
                    return false;
                }
                const ok = if (g.len == 0) (std.ascii.isAlphabetic(ch) or ch == '_') else isIdent(ch);
                if (!ok or !g.push(ch)) return false;
                for (g.specs) |s| if (std.mem.startsWith(u8, s.name, g.word())) return true;
                return false;
            },
            .args => {
                if (ch == ')') {
                    if (!g.closeOk()) return false;
                    g.state = .close;
                    return true;
                }
                return g.startKey(ch);
            },
            .key => {
                if (ch == '=') {
                    const i = g.keyMatch(true) orelse return false;
                    g.used |= @as(u64, 1) << @intCast(i);
                    g.state = .value;
                    return true;
                }
                if (!isIdent(ch) or !g.push(ch)) return false;
                return g.keyMatch(false) != null;
            },
            .value => {
                if (ch == '\'' or ch == '"') {
                    g.quote = ch;
                    g.state = .str;
                } else if (std.ascii.isDigit(ch) or ch == '-') {
                    g.state = .num;
                } else {
                    g.len = 0;
                    _ = g.push(ch);
                    for (WORDS) |wd| if (std.mem.startsWith(u8, wd, g.word())) {
                        g.state = .word;
                        return true;
                    };
                    return false;
                }
            },
            .str => {
                if (ch == '\\') {
                    g.state = .str_esc;
                } else if (ch == g.quote) {
                    g.state = .after_value;
                } else if (ch == '\n' or ch == '\r') return false; // a Python literal needs the escape
            },
            .str_esc => g.state = .str,
            .num => {
                if (std.ascii.isDigit(ch) or ch == '.' or ch == 'e' or ch == 'E' or ch == '+' or ch == '-') return true;
                return g.endValue(ch);
            },
            .word => {
                for (WORDS) |wd| if (std.mem.eql(u8, wd, g.word())) if (g.endValue(ch)) return true;
                if (!g.push(ch)) return false;
                for (WORDS) |wd| if (std.mem.startsWith(u8, wd, g.word())) return true;
                return false;
            },
            .after_value => return g.endValue(ch),
            .after_comma => {
                if (ch == ' ' and !g.spaced) {
                    g.spaced = true;
                    return true;
                }
                return g.startKey(ch);
            },
            .close => {
                if (ch != ']') return false;
                g.state = .done;
            },
            .done => return false,
        }
        return true;
    }
};
