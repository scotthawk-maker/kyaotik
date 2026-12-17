const std = @import("std");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");
const query_mod = @import("../bfs/query.zig");
const types = @import("types.zig");

pub const READ_FILE_SCHEMA =
    \\{"type":"function","function":{"name":"kaos_read_file","description":"Read content of a file in KaOS-BFS","parameters":{"type":"object","properties":{"path":{"type":"string","description":"Absolute path to file in KaOS-BFS"}},"required":["path"]}}}
;

pub const WRITE_FILE_SCHEMA =
    \\{"type":"function","function":{"name":"kaos_write_file","description":"Write or create a file in KaOS-BFS","parameters":{"type":"object","properties":{"path":{"type":"string","description":"Absolute path to file"},"content":{"type":"string","description":"Content to write"}},"required":["path","content"]}}}
;

pub const QUERY_SCHEMA =
    \\{"type":"function","function":{"name":"kaos_bfs_attribute_query","description":"Query KaOS-BFS files by typed attribute expression","parameters":{"type":"object","properties":{"expr":{"type":"string","description":"Attribute expression query (e.g. alpha_score >= 80)"}},"required":["expr"]}}}
;

pub const EXEC_SCHEMA =
    \\{"type":"function","function":{"name":"kaos_exec","description":"Execute shell command in Kyaotik (ls, query, rm, mkdir)","parameters":{"type":"object","properties":{"command":{"type":"string","description":"Shell command line"}},"required":["command"]}}}
;

/// Returns the standard OpenAI tool schema JSON string for a given tool name.
pub fn getToolSchema(tool_name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, tool_name, "kaos_read_file")) return READ_FILE_SCHEMA;
    if (std.mem.eql(u8, tool_name, "kaos_write_file")) return WRITE_FILE_SCHEMA;
    if (std.mem.eql(u8, tool_name, "kaos_bfs_attribute_query") or std.mem.eql(u8, tool_name, "query")) return QUERY_SCHEMA;
    if (std.mem.eql(u8, tool_name, "kaos_exec")) return EXEC_SCHEMA;
    return null;
}

/// Serializes an array of tool schemas into a JSON array: [schema1, schema2, ...]
pub fn formatToolsArray(tools_list: []const []const u8, out_buf: []u8) !usize {
    if (out_buf.len < 2) return error.BufferTooSmall;
    var idx: usize = 0;
    out_buf[idx] = '[';
    idx += 1;
    var added: usize = 0;
    for (tools_list) |name| {
        if (getToolSchema(name)) |schema| {
            if (added > 0) {
                if (idx >= out_buf.len) return error.BufferTooSmall;
                out_buf[idx] = ',';
                idx += 1;
            }
            if (idx + schema.len > out_buf.len) return error.BufferTooSmall;
            @memcpy(out_buf[idx .. idx + schema.len], schema);
            idx += schema.len;
            added += 1;
        }
    }
    if (idx >= out_buf.len) return error.BufferTooSmall;
    out_buf[idx] = ']';
    idx += 1;
    return idx;
}

/// Zero-allocation JSON field extractor for scalar strings or JSON values.
pub fn extractJsonField(json: []const u8, key: []const u8) ?[]const u8 {
    var i: usize = 0;
    const len = json.len;

    while (i < len and json[i] != '{') : (i += 1) {}
    if (i >= len) return null;
    i += 1;

    while (i < len) {
        while (i < len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n' or json[i] == ',')) : (i += 1) {}
        if (i >= len or json[i] == '}') break;

        if (json[i] != '"') {
            i += 1;
            continue;
        }
        i += 1;
        const key_start = i;

        var key_escaped = false;
        while (i < len) : (i += 1) {
            if (key_escaped) {
                key_escaped = false;
                continue;
            }
            if (json[i] == '\\') {
                key_escaped = true;
                continue;
            }
            if (json[i] == '"') break;
        }
        if (i >= len) return null;
        const current_key = json[key_start..i];
        i += 1;

        while (i < len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n')) : (i += 1) {}
        if (i >= len or json[i] != ':') return null;
        i += 1;

        while (i < len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n')) : (i += 1) {}
        if (i >= len) return null;

        const is_target = std.mem.eql(u8, current_key, key);

        if (json[i] == '"') {
            i += 1;
            const val_start = i;
            var val_esc = false;
            while (i < len) : (i += 1) {
                if (val_esc) {
                    val_esc = false;
                    continue;
                }
                if (json[i] == '\\') {
                    val_esc = true;
                    continue;
                }
                if (json[i] == '"') break;
            }
            if (i >= len) return null;
            const str_val = json[val_start..i];
            i += 1;
            if (is_target) return str_val;
        } else if (json[i] == '{' or json[i] == '[') {
            const val_start = i;
            const open_ch = json[i];
            const close_ch: u8 = if (open_ch == '{') '}' else ']';
            var depth: usize = 0;
            var in_str = false;
            var esc = false;
            while (i < len) : (i += 1) {
                const c = json[i];
                if (esc) {
                    esc = false;
                    continue;
                }
                if (c == '\\' and in_str) {
                    esc = true;
                    continue;
                }
                if (c == '"') {
                    in_str = !in_str;
                    continue;
                }
                if (!in_str) {
                    if (c == open_ch) depth += 1;
                    if (c == close_ch) {
                        depth -= 1;
                        if (depth == 0) {
                            i += 1;
                            break;
                        }
                    }
                }
            }
            if (is_target) return json[val_start..i];
        } else {
            const val_start = i;
            while (i < len and json[i] != ',' and json[i] != '}' and json[i] != ' ' and json[i] != '\r' and json[i] != '\n') : (i += 1) {}
            if (is_target) return json[val_start..i];
        }
    }
    return null;
}

pub const ToolCall = struct {
    name: []const u8,
    arguments: []const u8,
};

/// Parses the first tool call from an OpenAI chat completion JSON response.
/// Unescapes the JSON string inside `arguments` into `args_buf` so dispatchTool can parse it.
pub fn parseToolCall(json: []const u8, args_buf: []u8) ?ToolCall {
    const tc_pos = std.mem.indexOf(u8, json, "\"tool_calls\"") orelse return null;
    const slice = json[tc_pos..];

    // Find "name"
    const name_pos = std.mem.indexOf(u8, slice, "\"name\"") orelse return null;
    var i = name_pos + "\"name\"".len;
    while (i < slice.len and (slice[i] == ' ' or slice[i] == '\t' or slice[i] == ':')) : (i += 1) {}
    if (i >= slice.len or slice[i] != '"') return null;
    i += 1;
    const name_start = i;
    while (i < slice.len and slice[i] != '"') : (i += 1) {}
    if (i >= slice.len) return null;
    const name = slice[name_start..i];
    i += 1;

    // Find "arguments"
    const args_pos = std.mem.indexOf(u8, slice, "\"arguments\"") orelse return null;
    var j = args_pos + "\"arguments\"".len;
    while (j < slice.len and (slice[j] == ' ' or slice[j] == '\t' or slice[j] == ':')) : (j += 1) {}
    if (j >= slice.len) return null;

    if (slice[j] == '"') {
        // String-encoded JSON (OpenAI standard)
        j += 1;
        const raw_args_start = j;
        var esc = false;
        while (j < slice.len) : (j += 1) {
            if (esc) {
                esc = false;
                continue;
            }
            if (slice[j] == '\\') {
                esc = true;
                continue;
            }
            if (slice[j] == '"') break;
        }
        if (j >= slice.len) return null;
        const raw_args = slice[raw_args_start..j];

        // Unescape \" -> ", \\ -> \, \n -> \n
        var out_idx: usize = 0;
        var s_idx: usize = 0;
        while (s_idx < raw_args.len and out_idx < args_buf.len) {
            if (raw_args[s_idx] == '\\' and s_idx + 1 < raw_args.len) {
                s_idx += 1;
                switch (raw_args[s_idx]) {
                    '"' => {
                        args_buf[out_idx] = '"';
                        out_idx += 1;
                    },
                    '\\' => {
                        args_buf[out_idx] = '\\';
                        out_idx += 1;
                    },
                    '/' => {
                        args_buf[out_idx] = '/';
                        out_idx += 1;
                    },
                    else => {
                        args_buf[out_idx] = '\\';
                        if (out_idx + 1 < args_buf.len) {
                            out_idx += 1;
                            args_buf[out_idx] = raw_args[s_idx];
                            out_idx += 1;
                        }
                    },
                }
            } else {
                args_buf[out_idx] = raw_args[s_idx];
                out_idx += 1;
            }
            s_idx += 1;
        }
        return ToolCall{
            .name = name,
            .arguments = args_buf[0..out_idx],
        };
    } else if (slice[j] == '{') {
        const obj_start = j;
        var depth: usize = 0;
        var in_str = false;
        var esc = false;
        while (j < slice.len) : (j += 1) {
            const c = slice[j];
            if (esc) {
                esc = false;
                continue;
            }
            if (c == '\\' and in_str) {
                esc = true;
                continue;
            }
            if (c == '"') {
                in_str = !in_str;
                continue;
            }
            if (!in_str) {
                if (c == '{') depth += 1;
                if (c == '}') {
                    depth -= 1;
                    if (depth == 0) {
                        j += 1;
                        break;
                    }
                }
            }
        }
        const obj = slice[obj_start..j];
        const copy_len = @min(obj.len, args_buf.len);
        @memcpy(args_buf[0..copy_len], obj[0..copy_len]);
        return ToolCall{
            .name = name,
            .arguments = args_buf[0..copy_len],
        };
    }

    return null;
}

/// Extracts a string or scalar value from inside choices[0].message in an OpenAI chat completion.
/// Handles both `"content"` and `"reasoning_content"`, returning null if value is null or absent.
pub fn extractOpenAiMessageField(json: []const u8, field: []const u8) ?[]const u8 {
    var needle_buf: [64]u8 = undefined;
    const needle = std.fmt.bufPrint(&needle_buf, "\"{s}\"", .{field}) catch return null;
    const pos = std.mem.indexOf(u8, json, needle) orelse return null;
    var i = pos + needle.len;

    while (i < json.len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n')) : (i += 1) {}
    if (i >= json.len or json[i] != ':') return null;
    i += 1;

    while (i < json.len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n')) : (i += 1) {}
    if (i >= json.len) return null;

    if (json[i] == '"') {
        i += 1;
        const val_start = i;
        var esc = false;
        while (i < json.len) : (i += 1) {
            if (esc) {
                esc = false;
                continue;
            }
            if (json[i] == '\\') {
                esc = true;
                continue;
            }
            if (json[i] == '"') break;
        }
        if (i >= json.len) return null;
        return json[val_start..i];
    } else {
        const val_start = i;
        while (i < json.len and json[i] != ',' and json[i] != '}' and json[i] != ']' and json[i] != ' ' and json[i] != '\r' and json[i] != '\n') : (i += 1) {}
        const val = json[val_start..i];
        if (std.mem.eql(u8, val, "null")) return null;
        return val;
    }
}

/// Executes an agent tool call internally in Ring 0 against KaOS-BFS with microsecond latency.
/// Returns the length of the tool output written to out_buf.
pub fn dispatchTool(bfs: *bfs_mod.KaosBfs, tool_name: []const u8, args_json: []const u8, out_buf: []u8) !usize {
    if (std.mem.eql(u8, tool_name, "kaos_read_file")) {
        const path = extractJsonField(args_json, "path") orelse {
            const err_msg = "{\"error\":\"Missing required parameter 'path'\"}";
            @memcpy(out_buf[0..err_msg.len], err_msg);
            return err_msg.len;
        };

        if (bfs.lookup(path)) |inode| {
            if (bfs.isWriteOnlySecret(inode)) {
                const err_msg = "{\"error\":\"WRITE_ONLY_SECRET: /kos/secrets/* entries are write-only\"}";
                @memcpy(out_buf[0..err_msg.len], err_msg);
                return err_msg.len;
            }
            const data = inode.getData();
            var idx: usize = 0;
            const prefix = try std.fmt.bufPrint(out_buf, "{{\"path\":\"{s}\",\"content\":\"", .{path});
            idx += prefix.len;
            for (data) |c| {
                if (idx + 4 >= out_buf.len) break;
                switch (c) {
                    '"' => {
                        out_buf[idx] = '\\';
                        out_buf[idx + 1] = '"';
                        idx += 2;
                    },
                    '\\' => {
                        out_buf[idx] = '\\';
                        out_buf[idx + 1] = '\\';
                        idx += 2;
                    },
                    '\n' => {
                        out_buf[idx] = '\\';
                        out_buf[idx + 1] = 'n';
                        idx += 2;
                    },
                    '\r' => {
                        out_buf[idx] = '\\';
                        out_buf[idx + 1] = 'r';
                        idx += 2;
                    },
                    '\t' => {
                        out_buf[idx] = '\\';
                        out_buf[idx + 1] = 't';
                        idx += 2;
                    },
                    else => {
                        out_buf[idx] = c;
                        idx += 1;
                    },
                }
            }
            if (idx + 2 <= out_buf.len) {
                out_buf[idx] = '"';
                out_buf[idx + 1] = '}';
                idx += 2;
            }
            return idx;
        } else {
            const res = try std.fmt.bufPrint(out_buf, "{{\"error\":\"File not found in KaOS-BFS: {s}\"}}", .{path});
            return res.len;
        }
    }

    if (std.mem.eql(u8, tool_name, "kaos_write_file")) {
        const path = extractJsonField(args_json, "path") orelse {
            const err_msg = "{\"error\":\"Missing required parameter 'path'\"}";
            @memcpy(out_buf[0..err_msg.len], err_msg);
            return err_msg.len;
        };
        const content = extractJsonField(args_json, "content") orelse "";

        var dir_path: []const u8 = "/";
        var filename: []const u8 = path;
        if (std.mem.lastIndexOfScalar(u8, path, '/')) |last_slash| {
            if (last_slash == 0) {
                dir_path = "/";
                filename = path[1..];
            } else {
                dir_path = path[0..last_slash];
                filename = path[last_slash + 1 ..];
            }
        }

        _ = bfs.ensurePath(dir_path) catch {};
        const inode = bfs.createFile(dir_path, filename, content) catch |err| {
            const err_str = try std.fmt.bufPrint(out_buf, "{{\"error\":\"Failed to create file: {s}\"}}", .{@errorName(err)});
            return err_str.len;
        };

        const res = try std.fmt.bufPrint(out_buf, "{{\"success\":true,\"path\":\"{s}\",\"bytes\":{d},\"inode\":{d}}}", .{ path, content.len, inode.id });
        return res.len;
    }

    if (std.mem.eql(u8, tool_name, "kaos_bfs_attribute_query") or std.mem.eql(u8, tool_name, "query")) {
        const expr = extractJsonField(args_json, "expr") orelse extractJsonField(args_json, "query") orelse {
            const err_msg = "{\"error\":\"Missing required parameter 'expr'\"}";
            @memcpy(out_buf[0..err_msg.len], err_msg);
            return err_msg.len;
        };

        const q = query_mod.Query.parse(expr) catch {
            const err_msg = "{\"error\":\"Invalid query syntax\"}";
            @memcpy(out_buf[0..err_msg.len], err_msg);
            return err_msg.len;
        };

        var q_it = q.iterator(bfs);
        var idx: usize = 0;
        const prefix = "{\"matches\":[";
        @memcpy(out_buf[0..prefix.len], prefix);
        idx += prefix.len;

        var matches: usize = 0;
        var pbuf: [256]u8 = undefined;
        while (q_it.next()) |inode| {
            if (bfs.pathOf(inode.id, &pbuf)) |p| {
                if (matches > 0 and idx < out_buf.len) {
                    out_buf[idx] = ',';
                    idx += 1;
                }
                const formatted = std.fmt.bufPrint(out_buf[idx..], "\"{s}\"", .{p}) catch break;
                idx += formatted.len;
                matches += 1;
                if (matches >= 20) break;
            }
        }
        const suffix = std.fmt.bufPrint(out_buf[idx..], "],\"count\":{d}}}", .{matches}) catch "";
        idx += suffix.len;
        return idx;
    }

    if (std.mem.eql(u8, tool_name, "kaos_exec")) {
        const cmd = extractJsonField(args_json, "command") orelse "";
        if (std.mem.startsWith(u8, cmd, "ls")) {
            var target = std.mem.trim(u8, cmd[2..], " ");
            if (target.len == 0) target = "/";
            if (bfs.lookup(target)) |inode| {
                if (inode.node_type == .Directory) {
                    var idx: usize = 0;
                    const hdr = std.fmt.bufPrint(out_buf, "{{\"stdout\":\"{s}: directory ({d} entries)\\n", .{ target, inode.child_count }) catch return 0;
                    idx += hdr.len;
                    var it = bfs.childIterator(inode);
                    var count: usize = 0;
                    while (it.next()) |child| {
                        if (count >= 30) break;
                        const line = std.fmt.bufPrint(out_buf[idx..], "  {s}\\n", .{child.getName()}) catch break;
                        idx += line.len;
                        count += 1;
                    }
                    const tail = std.fmt.bufPrint(out_buf[idx..], "\",\"exit_code\":0}}", .{}) catch return idx;
                    idx += tail.len;
                    return idx;
                } else {
                    const res = std.fmt.bufPrint(out_buf, "{{\"stdout\":\"{s}: file ({d} bytes)\\n\",\"exit_code\":0}}", .{ target, inode.getData().len }) catch return 0;
                    return res.len;
                }
            } else {
                const res = std.fmt.bufPrint(out_buf, "{{\"stderr\":\"ls: {s}: No such file or directory\\n\",\"exit_code\":1}}", .{target}) catch return 0;
                return res.len;
            }
        }

        const fallback = "{\"stderr\":\"kaos_exec: unsupported command in agent sandbox\\n\",\"exit_code\":127}";
        @memcpy(out_buf[0..fallback.len], fallback);
        return fallback.len;
    }

    const res = std.fmt.bufPrint(out_buf, "{{\"error\":\"Unknown tool: {s}\"}}", .{tool_name}) catch return 0;
    return res.len;
}
