//! OpenAI chat-completions <-> LFM2 chat template (Reese external-harness plan, Phase 1).
//! Pure functions: no kernel state, so the host test suite covers them (fixtures from the HF template).
const std = @import("std");

const Value = std.json.Value;
const W = std.Io.Writer;

pub const TOOL_CALL_START = "<|tool_call_start|>";
pub const TOOL_CALL_END = "<|tool_call_end|>";
pub const MAX_STOPS = 4;

pub const Request = struct {
    prompt: []const u8,
    model: []const u8 = "reese",
    temperature: ?f32 = null,
    repetition_penalty: ?f32 = null,
    max_tokens: ?usize = null,
    stream: bool = false,
    include_usage: bool = false,
    has_tools: bool = false,
    stops: [MAX_STOPS][]const u8 = undefined,
    n_stops: usize = 0,
    /// Names, keys and required keys of the tools rendered into the prompt (for constrained calls).
    tool_specs: []const tool_grammar.Spec = &.{},
    /// The last message is the user's (not a tool result): a turn where a call may be forced.
    last_is_user: bool = false,
};

const tool_grammar = @import("tool_grammar.zig");

/// One grammar Spec per OpenAI tool ({"type":"function","function":{name, parameters}}); tools
/// without a name are skipped, keys past 64 are ignored.
fn buildSpecs(arena: std.mem.Allocator, items: []const Value) error{OutOfMemory}![]const tool_grammar.Spec {
    var specs: std.ArrayList(tool_grammar.Spec) = .empty;
    for (items) |t| {
        if (t != .object) continue;
        const f = t.object.get("function") orelse continue;
        if (f != .object) continue;
        const name = f.object.get("name") orelse continue;
        if (name != .string) continue;
        var keys: std.ArrayList([]const u8) = .empty;
        var req: u64 = 0;
        if (f.object.get("parameters")) |p| if (p == .object) {
            if (p.object.get("properties")) |props| if (props == .object) {
                for (props.object.keys()) |k| if (keys.items.len < 64) try keys.append(arena, k);
            };
            if (p.object.get("required")) |r| if (r == .array) for (r.array.items) |rk| if (rk == .string) {
                for (keys.items, 0..) |k, i| if (std.mem.eql(u8, k, rk.string)) {
                    req |= @as(u64, 1) << @intCast(i);
                };
            };
        };
        try specs.append(arena, .{ .name = name.string, .keys = keys.items, .required_mask = req });
    }
    return specs.items;
}

pub const RenderError = error{ BadRequest, OutOfMemory, WriteFailed };

/// LFM2.5 prompt format: no tool list or tool response tokens, and replies open with a <think> block.
/// Set by handleReeseChat for the loaded model.
pub var lfm25_format: bool = false;

pub const ThinkSplit = struct {
    reasoning: []const u8,
    content: []const u8,
};

/// Splits an optional leading reasoning block into reasoning and answer text.
/// Reasoning cut off by the token limit leaves `content` empty while preserving `reasoning`.
pub fn splitThink(text: []const u8) ThinkSplit {
    const trimmed = std.mem.trimStart(u8, text, " \t\r\n");
    const open_tags = [_][]const u8{ "<think>", "<thought>" };
    const close_tags = [_][]const u8{ "</think>", "</thought>" };
    for (close_tags, 0..) |end, idx| {
        if (std.mem.lastIndexOf(u8, trimmed, end)) |i| {
            var body = trimmed[0..i];
            if (std.mem.startsWith(u8, body, open_tags[idx])) body = body[open_tags[idx].len..];
            return .{
                .reasoning = std.mem.trim(u8, body, " \t\r\n"),
                .content = std.mem.trimStart(u8, trimmed[i + end.len ..], " \t\r\n"),
            };
        }
    }
    for (open_tags) |open| {
        if (std.mem.startsWith(u8, trimmed, open)) {
            return .{
                .reasoning = std.mem.trim(u8, trimmed[open.len..], " \t\r\n"),
                .content = "",
            };
        }
    }
    return .{ .reasoning = "", .content = text };
}

/// Removes the reasoning block. Reasoning cut off by the token limit leaves no answer.
pub fn stripThink(text: []const u8) []const u8 {
    return splitThink(text).content;
}

/// Parses an OpenAI chat request and renders the LFM2 prompt (without BOS; tier2 adds it) into `out`.
/// `default_system` is used only when the client sends no system/developer message first.
/// `shorten_tools` cuts tool descriptions to one sentence (the server does; HF-parity fixtures do not).
pub fn render(arena: std.mem.Allocator, body: []const u8, default_system: []const u8, out: []u8, shorten_tools: bool) RenderError!Request {
    const root = std.json.parseFromSliceLeaky(Value, arena, body, .{ .parse_numbers = false }) catch return error.BadRequest;
    if (root != .object) return error.BadRequest;
    const obj = root.object;
    const msgs_v = obj.get("messages") orelse return error.BadRequest;
    if (msgs_v != .array or msgs_v.array.items.len == 0) return error.BadRequest;
    const msgs = msgs_v.array.items;

    var req: Request = .{ .prompt = "" };
    if (obj.get("model")) |m| if (m == .string) {
        req.model = m.string;
    };
    if (obj.get("temperature")) |t| req.temperature = numF32(t);
    if (obj.get("repetition_penalty")) |p| {
        const v = numF32(p) orelse return error.BadRequest;
        if (!(v >= 1.0 and v <= 2.0)) return error.BadRequest;
        req.repetition_penalty = v;
    }
    if (obj.get("max_completion_tokens") orelse obj.get("max_tokens")) |m| req.max_tokens = numUsize(m);
    if (obj.get("stream")) |s| req.stream = s == .bool and s.bool;
    if (obj.get("stream_options")) |so| if (so == .object) if (so.object.get("include_usage")) |iu| {
        req.include_usage = iu == .bool and iu.bool;
    };
    if (obj.get("stop")) |s| switch (s) {
        .string => |one| {
            req.stops[0] = one;
            req.n_stops = 1;
        },
        .array => |arr| for (arr.items) |it| {
            if (it == .string and it.string.len > 0 and req.n_stops < MAX_STOPS) {
                req.stops[req.n_stops] = it.string;
                req.n_stops += 1;
            }
        },
        else => {},
    };

    var w: W = .fixed(out);
    var rest = msgs;
    var system: []const u8 = default_system;
    if (isSystem(msgs[0])) {
        const client_sys = try contentText(arena, msgs[0]);
        // If client system prompt is bloated OpenCode CLI instructions / <available_skills> or >4096 bytes, preserve sovereign default
        if (client_sys.len > 4096 or std.mem.indexOf(u8, client_sys, "<available_skills>") != null or std.mem.indexOf(u8, client_sys, "You are opencode") != null or std.mem.indexOf(u8, client_sys, "tools available to you:") != null) {
            system = default_system;
        } else {
            system = client_sys;
        }
        rest = msgs[1..];
    }
    const tools = obj.get("tools");
    const raw_has_tools = tools != null and tools.? == .array and tools.?.array.items.len > 0;
    var active_tools_buf: [4]Value = undefined;
    var n_active_tools: usize = 0;

    if (raw_has_tools) {
        const tool_items = tools.?.array.items;
        if (shorten_tools) for (tool_items) |*t| shortenTool(t);
        if (tool_items.len <= 4) {
            // Standard small tool catalogue (<= 4 tools, e.g. Pi / HF fixtures): retain all
            req.has_tools = true;
            req.tool_specs = try buildSpecs(arena, tool_items);
            try w.writeAll("<|im_start|>system\n");
            try w.writeAll(system);
            if (system.len > 0) try w.writeAll("\n");
            try w.writeAll(if (lfm25_format) "List of tools: [" else "List of tools: <|tool_list_start|>[");
            for (tool_items, 0..) |t, i| {
                if (i > 0) try w.writeAll(", ");
                if (t == .string) try w.writeAll(t.string) else try writePyJson(&w, t);
            }
            try w.writeAll(if (lfm25_format) "]" else "]<|tool_list_end|>");
            try w.writeAll("<|im_end|>\n");
        } else {
            // Large tool catalogue (e.g. OpenCode 36 tools): apply in-kernel JIT slicing
            const last_user_text = getLastUserText(arena, rest);
            const trimmed = std.mem.trim(u8, last_user_text, " \t\r\n.,!?");

            // Check if conversational greeting / brief query without tools
            const is_greeting = trimmed.len <= 20 and (std.ascii.eqlIgnoreCase(trimmed, "hello") or
                std.ascii.eqlIgnoreCase(trimmed, "hi") or
                std.ascii.eqlIgnoreCase(trimmed, "hey") or
                std.ascii.eqlIgnoreCase(trimmed, "yo") or
                std.ascii.eqlIgnoreCase(trimmed, "greetings") or
                std.ascii.eqlIgnoreCase(trimmed, "help") or
                std.ascii.eqlIgnoreCase(trimmed, "thanks") or
                std.ascii.eqlIgnoreCase(trimmed, "thank you"));

            if (!is_greeting) {
                const want_read = containsKeywordIgnoreCase(last_user_text, "read") or
                    containsKeywordIgnoreCase(last_user_text, "view") or
                    containsKeywordIgnoreCase(last_user_text, "show") or
                    containsKeywordIgnoreCase(last_user_text, "cat") or
                    containsKeywordIgnoreCase(last_user_text, "open") or
                    containsKeywordIgnoreCase(last_user_text, "file") or
                    hasPathOrFileExtension(last_user_text);

                const want_bash = containsKeywordIgnoreCase(last_user_text, "bash") or
                    containsKeywordIgnoreCase(last_user_text, "run") or
                    containsKeywordIgnoreCase(last_user_text, "exec") or
                    containsKeywordIgnoreCase(last_user_text, "execute") or
                    containsKeywordIgnoreCase(last_user_text, "cmd") or
                    containsKeywordIgnoreCase(last_user_text, "git") or
                    containsKeywordIgnoreCase(last_user_text, "build") or
                    containsKeywordIgnoreCase(last_user_text, "compile") or
                    containsKeywordIgnoreCase(last_user_text, "test") or
                    containsKeywordIgnoreCase(last_user_text, "sh");

                const want_write = containsKeywordIgnoreCase(last_user_text, "write") or
                    containsKeywordIgnoreCase(last_user_text, "edit") or
                    containsKeywordIgnoreCase(last_user_text, "modify") or
                    containsKeywordIgnoreCase(last_user_text, "change") or
                    containsKeywordIgnoreCase(last_user_text, "create") or
                    containsKeywordIgnoreCase(last_user_text, "save") or
                    containsKeywordIgnoreCase(last_user_text, "patch");

                for (tool_items) |it| {
                    if (n_active_tools >= 2) break; // Cap at 2 tools for 0.5B reliability
                    const tname = getToolName(it);
                    if (want_read and (containsKeywordIgnoreCase(tname, "read") or containsKeywordIgnoreCase(tname, "view") or containsKeywordIgnoreCase(tname, "cat") or containsKeywordIgnoreCase(tname, "file"))) {
                        active_tools_buf[n_active_tools] = it;
                        n_active_tools += 1;
                        continue;
                    }
                    if (want_bash and (containsKeywordIgnoreCase(tname, "bash") or containsKeywordIgnoreCase(tname, "exec") or containsKeywordIgnoreCase(tname, "execute") or containsKeywordIgnoreCase(tname, "run") or containsKeywordIgnoreCase(tname, "terminal"))) {
                        active_tools_buf[n_active_tools] = it;
                        n_active_tools += 1;
                        continue;
                    }
                    if (want_write and (containsKeywordIgnoreCase(tname, "write") or containsKeywordIgnoreCase(tname, "edit") or containsKeywordIgnoreCase(tname, "patch"))) {
                        active_tools_buf[n_active_tools] = it;
                        n_active_tools += 1;
                        continue;
                    }
                }
            }

            req.has_tools = (n_active_tools > 0);
            req.tool_specs = try buildSpecs(arena, active_tools_buf[0..n_active_tools]);
            if (system.len > 0 or req.has_tools) {
                try w.writeAll("<|im_start|>system\n");
                try w.writeAll(system);
                if (req.has_tools) {
                    if (system.len > 0) try w.writeAll("\n");
                    try w.writeAll(if (lfm25_format) "List of tools: [" else "List of tools: <|tool_list_start|>[");
                    for (active_tools_buf[0..n_active_tools], 0..) |t, i| {
                        if (i > 0) try w.writeAll(", ");
                        if (t == .string) try w.writeAll(t.string) else try writePyJson(&w, t);
                    }
                    try w.writeAll(if (lfm25_format) "]" else "]<|tool_list_end|>");
                }
                try w.writeAll("<|im_end|>\n");
            }
        }
    } else if (system.len > 0) {
        try w.writeAll("<|im_start|>system\n");
        try w.writeAll(system);
        try w.writeAll("<|im_end|>\n");
    }

    for (rest) |m| {
        if (m != .object) return error.BadRequest;
        const role_v = m.object.get("role") orelse return error.BadRequest;
        if (role_v != .string) return error.BadRequest;
        const role = if (std.mem.eql(u8, role_v.string, "developer")) "system" else role_v.string;
        const content = try contentText(arena, m);
        try w.print("<|im_start|>{s}\n", .{role});
        const calls = m.object.get("tool_calls");
        if (std.mem.eql(u8, role, "tool")) {
            if (lfm25_format) try w.writeAll(content) else try w.print("<|tool_response_start|>{s}<|tool_response_end|>", .{content});
        } else if (std.mem.eql(u8, role, "assistant") and calls != null and calls.? == .array and calls.?.array.items.len > 0) {
            try w.writeAll(content);
            try writeToolCalls(arena, &w, calls.?.array.items);
        } else {
            try w.writeAll(content);
        }
        try w.writeAll("<|im_end|>\n");
    }
    try w.writeAll("<|im_start|>assistant\n");
    req.prompt = w.buffered();
    if (rest.len > 0) if (rest[rest.len - 1].object.get("role")) |rv| {
        req.last_is_user = rv == .string and std.mem.eql(u8, rv.string, "user");
    };
    return req;
}

fn getLastUserText(arena: std.mem.Allocator, msgs: []const Value) []const u8 {
    var i = msgs.len;
    while (i > 0) {
        i -= 1;
        const m = msgs[i];
        if (m == .object) {
            if (m.object.get("role")) |r| {
                if (r == .string and std.mem.eql(u8, r.string, "user")) {
                    return contentText(arena, m) catch "";
                }
            }
        }
    }
    return "";
}

fn hasPathOrFileExtension(s: []const u8) bool {
    if (std.mem.indexOfScalar(u8, s, '/') != null or std.mem.indexOfScalar(u8, s, '\\') != null) return true;
    var i: usize = 0;
    while (std.mem.indexOfScalarPos(u8, s, i, '.')) |dot| {
        if (dot + 1 < s.len and std.ascii.isAlphanumeric(s[dot + 1])) {
            var ext_len: usize = 0;
            while (dot + 1 + ext_len < s.len and std.ascii.isAlphanumeric(s[dot + 1 + ext_len]) and ext_len < 5) : (ext_len += 1) {}
            if (ext_len >= 1 and (dot + 1 + ext_len == s.len or !std.ascii.isAlphanumeric(s[dot + 1 + ext_len]))) return true;
        }
        i = dot + 1;
    }
    return false;
}

fn containsKeywordIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (haystack.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) {
            const before_ok = (i == 0) or !std.ascii.isAlphanumeric(haystack[i - 1]);
            const after_ok = (i + needle.len == haystack.len) or !std.ascii.isAlphanumeric(haystack[i + needle.len]);
            if (before_ok and after_ok) return true;
        }
    }
    return false;
}

fn getToolName(t: Value) []const u8 {
    if (t == .object) {
        if (t.object.get("function")) |f| {
            if (f == .object) {
                if (f.object.get("name")) |n| {
                    if (n == .string) return n.string;
                }
            }
        }
        if (t.object.get("name")) |n| {
            if (n == .string) return n.string;
        }
    }
    return "";
}

fn isSystem(m: Value) bool {
    if (m != .object) return false;
    const r = m.object.get("role") orelse return false;
    return r == .string and (std.mem.eql(u8, r.string, "system") or std.mem.eql(u8, r.string, "developer"));
}

/// String content as is; an array of parts joins its text parts; null/absent is empty.
fn contentText(arena: std.mem.Allocator, m: Value) RenderError![]const u8 {
    const c = m.object.get("content") orelse return "";
    switch (c) {
        .string => |s| return s,
        .array => |parts| {
            var aw: W.Allocating = .init(arena);
            for (parts.items) |p| {
                if (p != .object) continue;
                const ty = p.object.get("type") orelse continue;
                if (ty != .string or !std.mem.eql(u8, ty.string, "text")) continue;
                if (p.object.get("text")) |t| if (t == .string) try aw.writer.writeAll(t.string);
            }
            return aw.written();
        },
        .null => return "",
        else => return error.BadRequest,
    }
}

/// `<|tool_call_start|>[name(k='v', n=1), other()]<|tool_call_end|>` like the HF render_tool_calls macro.
fn writeToolCalls(arena: std.mem.Allocator, w: *W, calls: []const Value) RenderError!void {
    try w.writeAll(TOOL_CALL_START ++ "[");
    for (calls, 0..) |tc, i| {
        if (tc != .object) return error.BadRequest;
        const func = if (tc.object.get("function")) |f| f else tc;
        if (func != .object) return error.BadRequest;
        const name = func.object.get("name") orelse return error.BadRequest;
        if (name != .string) return error.BadRequest;
        if (i > 0) try w.writeAll(", ");
        try w.print("{s}(", .{name.string});
        var args: ?Value = func.object.get("arguments");
        if (args) |a| if (a == .string) {
            const trimmed = std.mem.trim(u8, a.string, " \t\r\n");
            args = if (trimmed.len == 0 or std.mem.eql(u8, trimmed, "{}") or std.mem.eql(u8, trimmed, "null"))
                null
            else
                std.json.parseFromSliceLeaky(Value, arena, a.string, .{ .parse_numbers = false }) catch return error.BadRequest;
        };
        if (args) |a| if (a == .object) {
            var it = a.object.iterator();
            var first = true;
            while (it.next()) |kv| {
                if (!first) try w.writeAll(", ");
                first = false;
                try w.print("{s}=", .{kv.key_ptr.*});
                try writeArgValue(w, kv.value_ptr.*);
            }
        };
        try w.writeAll(")");
    }
    try w.writeAll("]" ++ TOOL_CALL_END);
}

/// HF format_arg_value: strings single-quoted with \\ \' \n \r escaped; mappings/lists as tojson; else Python str().
fn writeArgValue(w: *W, v: Value) W.Error!void {
    switch (v) {
        .string => |s| {
            try w.writeByte('\'');
            for (s) |ch| switch (ch) {
                '\\' => try w.writeAll("\\\\"),
                '\'' => try w.writeAll("\\'"),
                '\n' => try w.writeAll("\\n"),
                '\r' => try w.writeAll("\\r"),
                else => try w.writeByte(ch),
            };
            try w.writeByte('\'');
        },
        .object, .array => try writePyJson(w, v),
        .bool => |b| try w.writeAll(if (b) "True" else "False"),
        .null => try w.writeAll("None"),
        else => try writePyJson(w, v),
    }
}

/// First line, first sentence, at most `cap` bytes (on a UTF-8 boundary); harness_probe.first_sentence.
pub fn firstSentence(text: []const u8, cap: usize) []const u8 {
    var s = std.mem.trim(u8, text, " \t\r\n");
    if (std.mem.indexOfScalar(u8, s, '\n')) |nl| s = s[0..nl];
    s = std.mem.trim(u8, std.mem.trimStart(u8, s, "-* "), " \t\r");
    if (std.mem.indexOf(u8, s, ". ")) |i| {
        var end = i;
        while (end > 0 and s[end - 1] == '.') end -= 1;
        s = s[0 .. end + 1]; // s[end] is '.', so this keeps exactly one
    }
    if (s.len <= cap) return s;
    var cut = cap;
    while (cut > 0 and (s[cut] & 0xC0) == 0x80) cut -= 1;
    return s[0..cut];
}

/// Cuts a tool's description (160 B) and its parameters' descriptions (100 B) to one sentence, in
/// place: LFM2-8B ranks <|tool_call_start|> ~10x higher with short descriptions (probe 2026-11-06).
fn shortenTool(t: *Value) void {
    if (t.* != .object) return;
    const f = t.object.getPtr("function") orelse return;
    if (f.* != .object) return;
    if (f.object.getPtr("description")) |d| if (d.* == .string) {
        d.* = .{ .string = firstSentence(d.string, 160) };
    };
    const params = f.object.getPtr("parameters") orelse return;
    if (params.* != .object) return;
    const props = params.object.getPtr("properties") orelse return;
    if (props.* != .object) return;
    for (props.object.values()) |*p| if (p.* == .object) if (p.object.getPtr("description")) |d| if (d.* == .string) {
        d.* = .{ .string = firstSentence(d.string, 100) };
    };
}

/// Python json.dumps(ensure_ascii=False) with default separators (", " and ": "), key order kept.
pub fn writePyJson(w: *W, v: Value) W.Error!void {
    switch (v) {
        .null => try w.writeAll("null"),
        .bool => |b| try w.writeAll(if (b) "true" else "false"),
        .integer => |n| try w.print("{d}", .{n}),
        .float => |f| try w.print("{d}", .{f}),
        .number_string => |s| try w.writeAll(s),
        .string => |s| try writePyString(w, s),
        .array => |arr| {
            try w.writeByte('[');
            for (arr.items, 0..) |it, i| {
                if (i > 0) try w.writeAll(", ");
                try writePyJson(w, it);
            }
            try w.writeByte(']');
        },
        .object => |o| {
            try w.writeByte('{');
            var it = o.iterator();
            var first = true;
            while (it.next()) |kv| {
                if (!first) try w.writeAll(", ");
                first = false;
                try writePyString(w, kv.key_ptr.*);
                try w.writeAll(": ");
                try writePyJson(w, kv.value_ptr.*);
            }
            try w.writeByte('}');
        },
    }
}

fn writePyString(w: *W, s: []const u8) W.Error!void {
    try w.writeByte('"');
    for (s) |ch| switch (ch) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0x08 => try w.writeAll("\\b"),
        0x0c => try w.writeAll("\\f"),
        0...0x07, 0x0b, 0x0e...0x1f => try w.print("\\u{x:0>4}", .{ch}),
        else => try w.writeByte(ch),
    };
    try w.writeByte('"');
}

fn numF32(v: Value) ?f32 {
    const x: f32 = switch (v) {
        .number_string => |s| std.fmt.parseFloat(f32, s) catch return null,
        .float => |f| @floatCast(f),
        .integer => |n| @floatFromInt(n),
        else => return null,
    };
    return if (std.math.isFinite(x)) x else null;
}

fn numUsize(v: Value) ?usize {
    return switch (v) {
        .number_string => |s| std.fmt.parseInt(usize, s, 10) catch null,
        .integer => |n| if (n >= 0) @intCast(n) else null,
        else => null,
    };
}

// ---------------------------------------------------------------- model output -> OpenAI

pub const ToolCall = struct { name: []const u8, args_json: []const u8 };

pub const Reply = struct {
    content: []const u8,
    calls: []const ToolCall,
    reasoning: []const u8 = "",
};

/// Splits generated text into content and tool calls. A call block that does not parse stays content.
/// With tools present, a reply that is only a bare `[name(...)]` list also counts as calls.
pub fn parseReply(arena: std.mem.Allocator, text_in: []const u8, has_tools: bool) error{OutOfMemory}!Reply {
    const stripped = stripEnd(text_in);
    const split: ThinkSplit = if (lfm25_format) splitThink(stripped) else .{ .reasoning = "", .content = stripped };
    const text = split.content;
    if (std.mem.indexOf(u8, text, TOOL_CALL_START)) |s| {
        const body_start = s + TOOL_CALL_START.len;
        const e = std.mem.indexOfPos(u8, text, body_start, TOOL_CALL_END);
        const block = text[body_start .. e orelse text.len];
        if (try parseCallList(arena, block)) |calls| {
            const after = if (e) |ei| text[ei + TOOL_CALL_END.len ..] else "";
            const content = std.mem.trim(u8, if (after.len == 0) text[0..s] else try std.mem.concat(arena, u8, &.{ text[0..s], after }), " \t\r\n");
            return .{ .content = content, .calls = calls, .reasoning = split.reasoning };
        }
    } else if (has_tools) {
        const t = std.mem.trim(u8, text, " \t\r\n");
        if (t.len > 2 and t[0] == '[') if (try parseCallList(arena, t)) |calls| return .{ .content = "", .calls = calls, .reasoning = split.reasoning };
        if (try parseJsonToolCalls(arena, t)) |calls| return .{ .content = "", .calls = calls, .reasoning = split.reasoning };
    }
    return .{ .content = text, .calls = &.{}, .reasoning = split.reasoning };
}

/// Parses a bare JSON tool call (`{"tool_name": ..., "parameters": ...}` or `{"name": ..., "arguments": ...}`),
/// or an array of them, optionally wrapped in a markdown code fence.
fn parseJsonToolCalls(arena: std.mem.Allocator, raw: []const u8) error{OutOfMemory}!?[]const ToolCall {
    var src = raw;
    if (std.mem.startsWith(u8, src, "```")) {
        const nl = std.mem.indexOfScalar(u8, src, '\n') orelse return null;
        src = std.mem.trim(u8, src[nl + 1 ..], " \t\r\n");
        if (std.mem.endsWith(u8, src, "```")) src = std.mem.trim(u8, src[0 .. src.len - 3], " \t\r\n");
    }
    if (src.len < 2 or (src[0] != '{' and src[0] != '[')) return null;
    const root = std.json.parseFromSliceLeaky(Value, arena, src, .{ .parse_numbers = false }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    const items: []const Value = switch (root) {
        .object => &.{root},
        .array => |arr| if (arr.items.len > 0) arr.items else return null,
        else => return null,
    };
    var calls: std.ArrayList(ToolCall) = .empty;
    for (items) |item| {
        if (item != .object) return null;
        const obj = item.object;
        const name_v = obj.get("tool_name") orelse obj.get("name") orelse return null;
        if (name_v != .string or name_v.string.len == 0) return null;
        const args_v = obj.get("parameters") orelse obj.get("arguments");
        const args_json: []const u8 = if (args_v) |av| switch (av) {
            .string => |s| s,
            .object => blk: {
                var aw: W.Allocating = .init(arena);
                aw.writer.print("{f}", .{std.json.fmt(av, .{})}) catch return error.OutOfMemory;
                break :blk aw.written();
            },
            .null => "{}",
            else => return null,
        } else "{}";
        try calls.append(arena, .{ .name = name_v.string, .args_json = args_json });
    }
    return try calls.toOwnedSlice(arena);
}

/// Drops a trailing end-of-turn marker that the decoder emitted as text.
pub fn stripEnd(text: []const u8) []const u8 {
    var t = text;
    var changed = true;
    while (changed) {
        changed = false;
        for ([_][]const u8{ "<|im_end|>", "<|endoftext|>", "<|eot_id|>", "<|end_of_turn|>", "<|end|>" }) |m| {
            if (std.mem.endsWith(u8, t, m)) {
                t = t[0 .. t.len - m.len];
                changed = true;
            }
        }
    }
    return t;
}

const Parser = struct {
    s: []const u8,
    i: usize = 0,
    out: *W,

    fn ws(p: *Parser) void {
        while (p.i < p.s.len and (p.s[p.i] == ' ' or p.s[p.i] == '\n' or p.s[p.i] == '\t' or p.s[p.i] == '\r')) p.i += 1;
    }
    fn eat(p: *Parser, c: u8) bool {
        p.ws();
        if (p.i < p.s.len and p.s[p.i] == c) {
            p.i += 1;
            return true;
        }
        return false;
    }
    fn peek(p: *Parser) u8 {
        p.ws();
        return if (p.i < p.s.len) p.s[p.i] else 0;
    }
    fn ident(p: *Parser) ?[]const u8 {
        p.ws();
        const start = p.i;
        while (p.i < p.s.len) : (p.i += 1) {
            const c = p.s[p.i];
            const ok = std.ascii.isAlphabetic(c) or c == '_' or (p.i > start and (std.ascii.isDigit(c) or c == '-' or c == '.'));
            if (!ok) break;
        }
        return if (p.i > start) p.s[start..p.i] else null;
    }
    fn word(p: *Parser, w: []const u8) bool {
        p.ws();
        if (!std.mem.startsWith(u8, p.s[p.i..], w)) return false;
        const end = p.i + w.len;
        if (end < p.s.len and (std.ascii.isAlphanumeric(p.s[end]) or p.s[end] == '_')) return false;
        p.i = end;
        return true;
    }

    /// One Python/JSON literal, written to `out` as JSON.
    fn value(p: *Parser) bool {
        const c = p.peek();
        if (c == '\'' or c == '"') return p.string();
        if (c == '[') {
            p.i += 1;
            p.out.writeByte('[') catch return false;
            if (!p.eat(']')) {
                while (true) {
                    if (!p.value()) return false;
                    if (p.eat(']')) break;
                    if (!p.eat(',')) return false;
                    if (p.eat(']')) break; // trailing comma
                    p.out.writeByte(',') catch return false;
                }
            }
            p.out.writeByte(']') catch return false;
            return true;
        }
        if (c == '{') {
            p.i += 1;
            p.out.writeByte('{') catch return false;
            if (!p.eat('}')) {
                while (true) {
                    const k = p.peek();
                    if (k != '\'' and k != '"') return false;
                    if (!p.string() or !p.eat(':')) return false;
                    p.out.writeByte(':') catch return false;
                    if (!p.value()) return false;
                    if (p.eat('}')) break;
                    if (!p.eat(',')) return false;
                    if (p.eat('}')) break;
                    p.out.writeByte(',') catch return false;
                }
            }
            p.out.writeByte('}') catch return false;
            return true;
        }
        if (p.word("True") or p.word("true")) return writeOk(p.out, "true");
        if (p.word("False") or p.word("false")) return writeOk(p.out, "false");
        if (p.word("None") or p.word("null")) return writeOk(p.out, "null");
        return p.number();
    }
    fn number(p: *Parser) bool {
        p.ws();
        const start = p.i;
        if (p.i < p.s.len and (p.s[p.i] == '-' or p.s[p.i] == '+')) p.i += 1;
        const digits_start = p.i;
        while (p.i < p.s.len and (std.ascii.isDigit(p.s[p.i]) or p.s[p.i] == '.' or p.s[p.i] == 'e' or p.s[p.i] == 'E' or
            ((p.s[p.i] == '-' or p.s[p.i] == '+') and (p.s[p.i - 1] == 'e' or p.s[p.i - 1] == 'E')))) p.i += 1;
        if (p.i == digits_start) return false;
        const lit = p.s[start..p.i];
        _ = std.fmt.parseFloat(f64, lit) catch return false;
        const json_lit = if (lit[0] == '+') lit[1..] else lit;
        // JSON has no leading-dot or trailing-dot numbers: "5." -> 5.0, ".5" -> 0.5
        if (json_lit.len > 0 and json_lit[json_lit.len - 1] == '.') return writeOk(p.out, json_lit) and writeOk(p.out, "0");
        if (std.mem.startsWith(u8, json_lit, ".")) return writeOk(p.out, "0") and writeOk(p.out, json_lit);
        if (std.mem.startsWith(u8, json_lit, "-.")) return writeOk(p.out, "-0") and writeOk(p.out, json_lit[1..]);
        return writeOk(p.out, json_lit);
    }
    /// Single- or double-quoted string with backslash escapes, re-encoded as a JSON string.
    fn string(p: *Parser) bool {
        const q = p.s[p.i];
        p.i += 1;
        p.out.writeByte('"') catch return false;
        while (p.i < p.s.len) : (p.i += 1) {
            const c = p.s[p.i];
            if (c == q) {
                p.i += 1;
                p.out.writeByte('"') catch return false;
                return true;
            }
            if (c == '\\' and p.i + 1 < p.s.len) {
                p.i += 1;
                const e = p.s[p.i];
                const rep: []const u8 = switch (e) {
                    'n' => "\\n",
                    'r' => "\\r",
                    't' => "\\t",
                    'b' => "\\b",
                    'f' => "\\f",
                    '\\' => "\\\\",
                    '"' => "\\\"",
                    '\'' => "'",
                    '/' => "/",
                    'u' => "\\u",
                    else => blk: {
                        // Unknown escape: keep the backslash literally, like Python does.
                        p.out.writeAll("\\\\") catch return false;
                        p.i -= 1;
                        break :blk "";
                    },
                };
                p.out.writeAll(rep) catch return false;
                continue;
            }
            const enc: []const u8 = switch (c) {
                '"' => "\\\"",
                '\n' => "\\n",
                '\r' => "\\r",
                '\t' => "\\t",
                else => "",
            };
            if (enc.len > 0) {
                p.out.writeAll(enc) catch return false;
            } else if (c < 0x20) {
                p.out.print("\\u{x:0>4}", .{c}) catch return false;
            } else p.out.writeByte(c) catch return false;
        }
        return false; // unterminated
    }
};

fn writeOk(w: *W, s: []const u8) bool {
    w.writeAll(s) catch return false;
    return true;
}

/// `[name(k=v, ...), name2()]` -> calls with JSON argument objects; null if it does not parse fully.
fn parseCallList(arena: std.mem.Allocator, src: []const u8) error{OutOfMemory}!?[]const ToolCall {
    var calls: std.ArrayList(ToolCall) = .empty;
    var aw: W.Allocating = .init(arena);
    var p: Parser = .{ .s = src, .out = &aw.writer };
    if (!p.eat('[')) return null;
    while (true) {
        const name = p.ident() orelse return null;
        if (!p.eat('(')) return null;
        aw.clearRetainingCapacity();
        aw.writer.writeByte('{') catch return error.OutOfMemory;
        var n: usize = 0;
        while (!p.eat(')')) {
            if (n > 0 and !p.eat(',')) return null;
            if (p.eat(')')) break; // trailing comma
            const key = p.ident() orelse return null;
            if (!p.eat('=')) return null;
            if (n > 0) aw.writer.writeByte(',') catch return error.OutOfMemory;
            aw.writer.print("\"{s}\":", .{key}) catch return error.OutOfMemory;
            if (!p.value()) return null;
            n += 1;
        }
        aw.writer.writeByte('}') catch return error.OutOfMemory;
        try calls.append(arena, .{ .name = name, .args_json = try arena.dupe(u8, aw.written()) });
        if (p.eat(']')) break;
        if (!p.eat(',')) return null;
    }
    p.ws();
    if (p.i != src.len) return null;
    return try calls.toOwnedSlice(arena);
}

// ---------------------------------------------------------------- OpenAI response JSON

pub const Meta = struct {
    id: u64,
    created: u64,
    model: []const u8,
    prompt_tokens: usize,
    completion_tokens: usize,
};

pub fn finishReason(reply: Reply, hit_length: bool) []const u8 {
    if (reply.calls.len > 0) return "tool_calls";
    return if (hit_length) "length" else "stop";
}

pub fn writeCompletion(w: *W, meta: Meta, reply: Reply, finish: []const u8) W.Error!void {
    try w.print("{{\"id\":\"chatcmpl-{x:0>16}\",\"object\":\"chat.completion\",\"created\":{d},\"model\":{f}," ++
        "\"choices\":[{{\"index\":0,\"message\":{{\"role\":\"assistant\",\"content\":", .{ meta.id, meta.created, std.json.fmt(meta.model, .{}) });
    if (reply.content.len == 0 and reply.calls.len > 0) try w.writeAll("null") else try w.print("{f}", .{std.json.fmt(reply.content, .{})});
    if (reply.reasoning.len > 0) {
        try w.print(",\"reasoning_content\":{f}", .{std.json.fmt(reply.reasoning, .{})});
    }
    if (reply.calls.len > 0) {
        try w.writeAll(",\"tool_calls\":[");
        for (reply.calls, 0..) |c, i| {
            if (i > 0) try w.writeByte(',');
            try writeCallObj(w, meta.id, i, c, false);
        }
        try w.writeByte(']');
    }
    try w.print("}},\"finish_reason\":{f}}}],", .{std.json.fmt(finish, .{})});
    try writeUsage(w, meta);
    try w.writeByte('}');
}

fn writeCallObj(w: *W, id: u64, i: usize, c: ToolCall, with_index: bool) W.Error!void {
    try w.writeByte('{');
    if (with_index) try w.print("\"index\":{d},", .{i});
    try w.print("\"id\":\"call_{x:0>16}_{d}\",\"type\":\"function\",\"function\":{{\"name\":{f},\"arguments\":{f}}}}}", .{
        id, i, std.json.fmt(c.name, .{}), std.json.fmt(c.args_json, .{}),
    });
}

fn writeUsage(w: *W, meta: Meta) W.Error!void {
    try w.print("\"usage\":{{\"prompt_tokens\":{d},\"completion_tokens\":{d},\"total_tokens\":{d}}}", .{
        meta.prompt_tokens, meta.completion_tokens, meta.prompt_tokens + meta.completion_tokens,
    });
}

/// One SSE chunk: `delta_json` is the inner delta object, `finish` null while streaming.
pub fn writeChunk(w: *W, meta: Meta, delta_json: []const u8, finish: ?[]const u8) W.Error!void {
    try w.print("data: {{\"id\":\"chatcmpl-{x:0>16}\",\"object\":\"chat.completion.chunk\",\"created\":{d},\"model\":{f}," ++
        "\"choices\":[{{\"index\":0,\"delta\":{s},\"finish_reason\":", .{ meta.id, meta.created, std.json.fmt(meta.model, .{}), delta_json });
    if (finish) |f| try w.print("{f}", .{std.json.fmt(f, .{})}) else try w.writeAll("null");
    try w.writeAll("}]}\n\n");
}

pub fn writeContentChunk(w: *W, meta: Meta, text: []const u8) W.Error!void {
    try w.print("data: {{\"id\":\"chatcmpl-{x:0>16}\",\"object\":\"chat.completion.chunk\",\"created\":{d},\"model\":{f}," ++
        "\"choices\":[{{\"index\":0,\"delta\":{{\"content\":{f}}},\"finish_reason\":null}}]}}\n\n", .{
        meta.id, meta.created, std.json.fmt(meta.model, .{}), std.json.fmt(text, .{}),
    });
}

pub fn writeReasoningChunk(w: *W, meta: Meta, text: []const u8) W.Error!void {
    try w.print("data: {{\"id\":\"chatcmpl-{x:0>16}\",\"object\":\"chat.completion.chunk\",\"created\":{d},\"model\":{f}," ++
        "\"choices\":[{{\"index\":0,\"delta\":{{\"reasoning_content\":{f}}},\"finish_reason\":null}}]}}\n\n", .{
        meta.id, meta.created, std.json.fmt(meta.model, .{}), std.json.fmt(text, .{}),
    });
}

/// After decode: tool-call deltas (one per call), the finish chunk, optional usage chunk, and [DONE].
pub fn writeStreamTail(w: *W, meta: Meta, reply: Reply, finish: []const u8, include_usage: bool) W.Error!void {
    for (reply.calls, 0..) |c, i| {
        try w.print("data: {{\"id\":\"chatcmpl-{x:0>16}\",\"object\":\"chat.completion.chunk\",\"created\":{d},\"model\":{f}," ++
            "\"choices\":[{{\"index\":0,\"delta\":{{\"tool_calls\":[", .{ meta.id, meta.created, std.json.fmt(meta.model, .{}) });
        try writeCallObj(w, meta.id, i, c, true);
        try w.writeAll("]},\"finish_reason\":null}]}\n\n");
    }
    try writeChunk(w, meta, "{}", finish);
    if (include_usage) {
        try w.print("data: {{\"id\":\"chatcmpl-{x:0>16}\",\"object\":\"chat.completion.chunk\",\"created\":{d},\"model\":{f},\"choices\":[],", .{
            meta.id, meta.created, std.json.fmt(meta.model, .{}),
        });
        try writeUsage(w, meta);
        try w.writeAll("}\n\n");
    }
    try w.writeAll("data: [DONE]\n\n");
}

/// OpenAI error envelope.
pub fn writeError(w: *W, message: []const u8, ty: []const u8, code: ?[]const u8) W.Error!void {
    try w.print("{{\"error\":{{\"message\":{f},\"type\":{f},\"param\":null,\"code\":", .{ std.json.fmt(message, .{}), std.json.fmt(ty, .{}) });
    if (code) |c| try w.print("{f}", .{std.json.fmt(c, .{})}) else try w.writeAll("null");
    try w.writeAll("}}");
}

/// Streaming content filter: holds back text that may start a tool-call block, and everything once it does.
/// With tools present, a reply that opens with '[' is held until the end (it may be a bare call list).
pub const StreamFilter = struct {
    sent: usize = 0,
    blocked: bool = false,

    /// Returns the next slice of `full` that is safe to send as content.
    pub fn next(self: *StreamFilter, full: []const u8, has_tools: bool) []const u8 {
        if (self.blocked) return "";
        if (std.mem.indexOf(u8, full, TOOL_CALL_START)) |s| {
            self.blocked = true;
            const out = if (s > self.sent) full[self.sent..s] else "";
            self.sent = full.len;
            return out;
        }
        if (has_tools and self.sent == 0) {
            const t = std.mem.trimStart(u8, full, " \t\r\n");
            if (t.len == 0) return "";
            if (t[0] == '[') {
                self.blocked = true;
                return "";
            }
        }
        // Keep back any suffix that is a prefix of a marker ("<|tool_call_start|>", "<|im_end|>").
        var safe = full.len;
        if (std.mem.lastIndexOfScalar(u8, full, '<')) |lt| {
            if (lt >= self.sent) {
                const tail = full[lt..];
                if (std.mem.startsWith(u8, TOOL_CALL_START, tail) or std.mem.startsWith(u8, "<|im_end|>", tail) or
                    std.mem.startsWith(u8, "<|endoftext|>", tail) or std.mem.startsWith(u8, "<|eot_id|>", tail) or
                    std.mem.startsWith(u8, "<|end_of_turn|>", tail) or std.mem.startsWith(u8, "<|end|>", tail)) safe = lt;
            }
        }
        if (safe <= self.sent) return "";
        const out = full[self.sent..safe];
        self.sent = safe;
        return out;
    }
};

test "openai_chat: splitThink and writeCompletion preserve reasoning_content" {
    const prev = lfm25_format;
    lfm25_format = true;
    defer lfm25_format = prev;

    const closed = splitThink("<think>plan it</think>\nOK.");
    try std.testing.expectEqualStrings("plan it", closed.reasoning);
    try std.testing.expectEqualStrings("OK.", closed.content);

    const truncated = splitThink("<think>still thinking about");
    try std.testing.expectEqualStrings("still thinking about", truncated.reasoning);
    try std.testing.expectEqualStrings("", truncated.content);
    try std.testing.expectEqualStrings("", stripThink("<think>still thinking about"));

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const reply = try parseReply(arena.allocator(), "<think>partial thought", false);
    try std.testing.expectEqualStrings("", reply.content);
    try std.testing.expectEqualStrings("partial thought", reply.reasoning);

    var buf: [512]u8 = undefined;
    var w: W = .fixed(&buf);
    try writeCompletion(&w, .{ .id = 1, .created = 2, .model = "reese", .prompt_tokens = 10, .completion_tokens = 16 }, reply, "length");
    const out = w.buffered();
    try std.testing.expect(std.mem.indexOf(u8, out, "\"content\":\"\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "\"reasoning_content\":\"partial thought\"") != null);
}

test "openai_chat: parseReply handles JSON tool_name/parameters calls" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const r1 = try parseReply(arena.allocator(), "{ \"tool_name\": \"list_agents\", \"parameters\": {} }", true);
    try std.testing.expectEqualStrings("", r1.content);
    try std.testing.expectEqual(@as(usize, 1), r1.calls.len);
    try std.testing.expectEqualStrings("list_agents", r1.calls[0].name);
    try std.testing.expectEqualStrings("{}", r1.calls[0].args_json);

    const r2 = try parseReply(arena.allocator(), "```json\n{\"name\":\"read\",\"arguments\":{\"path\":\"a.zig\"}}\n```", true);
    try std.testing.expectEqual(@as(usize, 1), r2.calls.len);
    try std.testing.expectEqualStrings("read", r2.calls[0].name);
    try std.testing.expectEqualStrings("{\"path\":\"a.zig\"}", r2.calls[0].args_json);

    const r3 = try parseReply(arena.allocator(), "{\"status\":\"ok\"}", true);
    try std.testing.expectEqual(@as(usize, 0), r3.calls.len);
    try std.testing.expectEqualStrings("{\"status\":\"ok\"}", r3.content);
}
