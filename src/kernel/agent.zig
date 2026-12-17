//! Kyaotik Outbound Autonomous Agent Engine (Pillar 2: Outbound Agency)
//! Enables bare-metal Kos to initiate outbound HTTP inference sessions to cluster AI Cortex
//! (10.10.1.212:11434) breaking out of passive tool serving.

const std = @import("std");
const net_mod = @import("net.zig");
const puf_mod = @import("puf.zig");

pub const AI_CORTEX_IP: [4]u8 = if (@import("build_options").homelab) .{ 10, 10, 1, 212 } else .{ 127, 0, 0, 1 };
pub const AI_CORTEX_PORT: u16 = 11434;
pub const AI_CORTEX_MODEL: []const u8 = "qwen2.5:7b";

pub const AgentEngine = struct {
    thoughts_generated: u64 = 0,
    last_thought_buf: [1024]u8 = [_]u8{0} ** 1024,
    last_thought_len: usize = 0,
    last_prompt_buf: [1024]u8 = [_]u8{0} ** 1024,
    last_prompt_len: usize = 0,
    last_attractor_x: i64 = 0,
    last_attractor_y: i64 = 0,

    pub fn init() AgentEngine {
        return AgentEngine{};
    }

    /// Formats an autonomous prompt incorporating the chaotic Clifford strange attractor,
    /// hardware PUF silicon fingerprint, and active In-Kernel Synaptic Memory Loom lens.
    pub fn synthesizeAutonomousPrompt(
        self: *AgentEngine,
        chip_id: [32]u8,
        attr_x: i64,
        attr_y: i64,
        custom_topic: ?[]const u8,
        synaptic_lens: ?[]const u8,
        out_buf: []u8,
    ) !usize {
        self.last_attractor_x = attr_x;
        self.last_attractor_y = attr_y;

        const lens_str = synaptic_lens orelse "";

        const res_str = if (custom_topic) |topic|
            if (lens_str.len > 0)
                std.fmt.bufPrint(
                    out_buf,
                    "You are Kos, Lead Architect of KaOS bare-metal unikernel (x86_64, Ring 0, Chip ID: {x:0>2}{x:0>2}{x:0>2}{x:0>2}). " ++
                        "Silicon attractor state: ({d}, {d}). {s} Direct question: {s}",
                    .{ chip_id[0], chip_id[1], chip_id[2], chip_id[3], attr_x, attr_y, lens_str, topic },
                ) catch return error.BufferTooSmall
            else
                std.fmt.bufPrint(
                    out_buf,
                    "You are Kos, Lead Architect of KaOS bare-metal unikernel (x86_64, Ring 0, Chip ID: {x:0>2}{x:0>2}{x:0>2}{x:0>2}). " ++
                        "Silicon attractor state: ({d}, {d}). Direct question: {s}",
                    .{ chip_id[0], chip_id[1], chip_id[2], chip_id[3], attr_x, attr_y, topic },
                ) catch return error.BufferTooSmall
        else if (lens_str.len > 0)
            std.fmt.bufPrint(
                out_buf,
                "You are Kos, Lead Architect of KaOS bare-metal unikernel (x86_64, Ring 0, Chip ID: {x:0>2}{x:0>2}{x:0>2}{x:0>2}). " ++
                    "Silicon attractor state: ({d}, {d}). {s} Synthesize a concise 2-sentence autonomous strategic directive for the fleet.",
                .{ chip_id[0], chip_id[1], chip_id[2], chip_id[3], attr_x, attr_y, lens_str },
            ) catch return error.BufferTooSmall
        else
            std.fmt.bufPrint(
                out_buf,
                "You are Kos, Lead Architect of KaOS bare-metal unikernel (x86_64, Ring 0, Chip ID: {x:0>2}{x:0>2}{x:0>2}{x:0>2}). " ++
                    "Silicon attractor state: ({d}, {d}). Synthesize a concise 2-sentence autonomous strategic directive for the fleet.",
                .{ chip_id[0], chip_id[1], chip_id[2], chip_id[3], attr_x, attr_y },
            ) catch return error.BufferTooSmall;

        const len = res_str.len;
        const copy_len = @min(len, self.last_prompt_buf.len);
        @memcpy(self.last_prompt_buf[0..copy_len], out_buf[0..copy_len]);
        self.last_prompt_len = copy_len;
        return len;
    }

    /// Formats a complete HTTP/1.1 POST /v1/chat/completions wire payload
    pub fn buildChatCompletionRequest(
        prompt: []const u8,
        out_buf: []u8,
    ) !usize {
        var body_buf: [1536]u8 = undefined;
        var b_idx: usize = 0;
        const prefix = "{\"model\":\"" ++ AI_CORTEX_MODEL ++ "\",\"messages\":[{\"role\":\"user\",\"content\":\"";
        @memcpy(body_buf[b_idx .. b_idx + prefix.len], prefix);
        b_idx += prefix.len;

        for (prompt) |c| {
            if (b_idx + 4 >= body_buf.len - 48) break;
            switch (c) {
                '"' => {
                    @memcpy(body_buf[b_idx .. b_idx + 2], "\\\"");
                    b_idx += 2;
                },
                '\\' => {
                    @memcpy(body_buf[b_idx .. b_idx + 2], "\\\\");
                    b_idx += 2;
                },
                '\n' => {
                    @memcpy(body_buf[b_idx .. b_idx + 2], "\\n");
                    b_idx += 2;
                },
                '\r' => {
                    @memcpy(body_buf[b_idx .. b_idx + 2], "\\r");
                    b_idx += 2;
                },
                '\t' => {
                    @memcpy(body_buf[b_idx .. b_idx + 2], "\\t");
                    b_idx += 2;
                },
                else => {
                    body_buf[b_idx] = c;
                    b_idx += 1;
                },
            }
        }
        const suffix = "\"}],\"temperature\":0.3,\"max_tokens\":256}";
        @memcpy(body_buf[b_idx .. b_idx + suffix.len], suffix);
        b_idx += suffix.len;

        const body = body_buf[0..b_idx];

        const req_str = std.fmt.bufPrint(
            out_buf,
            "POST /v1/chat/completions HTTP/1.1\r\n" ++
                "Host: " ++ (if (@import("build_options").homelab) "10.10.1.212" else "127.0.0.1") ++ ":11434\r\n" ++
                "User-Agent: KaOS-BareMetal-Unikernel/1.0\r\n" ++
                "Content-Type: application/json\r\n" ++
                "Content-Length: {d}\r\n" ++
                "Connection: close\r\n" ++
                "\r\n" ++
                "{s}",
            .{ body.len, body },
        ) catch return error.BufferTooSmall;

        return req_str.len;
    }

    /// Parses OpenAI-compatible JSON responses and extracts `"content":"..."`
    pub fn parseChatCompletionContent(http_response: []const u8) ?[]const u8 {
        // Find header-body delimiter "\r\n\r\n"
        const delim = "\r\n\r\n";
        const body_start = if (std.mem.indexOf(u8, http_response, delim)) |idx| idx + delim.len else 0;
        const body = http_response[body_start..];

        const target_key = "\"content\":";
        const key_pos = std.mem.indexOf(u8, body, target_key) orelse return null;
        var val_start = key_pos + target_key.len;

        // Skip leading whitespace
        while (val_start < body.len and (body[val_start] == ' ' or body[val_start] == '\t')) : (val_start += 1) {}
        if (val_start >= body.len or body[val_start] != '"') return null;
        val_start += 1; // Skip opening quote

        var val_end = val_start;
        var escaped = false;
        while (val_end < body.len) : (val_end += 1) {
            if (escaped) {
                escaped = false;
                continue;
            }
            if (body[val_end] == '\\') {
                escaped = true;
                continue;
            }
            if (body[val_end] == '"') {
                return body[val_start..val_end];
            }
        }
        return null;
    }

    /// Records an autonomous thought card into local agent memory
    pub fn recordThought(self: *AgentEngine, thought: []const u8) void {
        self.thoughts_generated +%= 1;
        const copy_len = @min(thought.len, self.last_thought_buf.len);
        @memcpy(self.last_thought_buf[0..copy_len], thought[0..copy_len]);
        self.last_thought_len = copy_len;
    }

    pub fn getLastThought(self: *const AgentEngine) []const u8 {
        return self.last_thought_buf[0..self.last_thought_len];
    }
};

pub var global_agent: AgentEngine = AgentEngine{};
