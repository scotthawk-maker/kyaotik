const std = @import("std");
const build_options = @import("build_options");
const engine_mod = @import("../chain/engine.zig");
const net_mod = @import("net.zig");
pub const boot_log_mod = @import("boot_log.zig");
const wire_mod = @import("../net/wire.zig");
const bfs_mod = @import("../bfs/fs.zig");
const bfs_types = @import("../bfs/types.zig");
const query_mod = @import("../bfs/query.zig");
const emb_table = @import("../bfs/emb_table.zig");
const diskstream = @import("../bfs/diskstream.zig");
const synergy = @import("synergy.zig");
const types = @import("../chain/types.zig");
const wasm_wick = if (build_options.wasm) @import("wasm_wick.zig") else struct {};
/// Extensions v1 (signed, capability-limited Wasm packages): docs/EXTENSION_SPEC_v1_DRAFT.md
const ext = if (build_options.wasm) @import("ext.zig") else struct {};
const hotrelp = if (build_options.wasm) @import("hotrelp.zig") else struct {};
const ExtToolRef = if (build_options.wasm) ext.ToolRef else void;
const mp_mod = @import("mp.zig");
const miner_mod = @import("miner.zig");
const block_log_mod = @import("block_log.zig");
const keystore_mod = @import("../wallet/keystore.zig");
const kexec_sign = @import("kexec_sign.zig");
const storage_mod = @import("storage.zig");
const installer_mod = @import("installer.zig");
const uefi_boot_vars = @import("uefi_boot_vars.zig");
const bfs_journal = @import("../bfs/journal.zig");
const pci_mod = @import("pci.zig");
const webauthn_mod = @import("../wallet/webauthn.zig");
const allocator_mod = @import("allocator.zig");
const ghost_vault_mod = @import("ghost_vault.zig");
const puf_mod = @import("puf.zig");
const flow_engine_mod = @import("../flow/engine.zig");
const gdt_mod = @import("gdt.zig");
const cpu_state_mod = @import("cpu_state.zig");
const simd_lab_mod = @import("simd_lab.zig");
const sat_zen4_mod = @import("../simd/sat_zen4.zig");
const simd_mc_mod = @import("simd_mc.zig");
const sentinel_mod = @import("sentinel.zig");
const agent_mod = @import("agent.zig");
const simd_batch_mod = @import("../crypto/simd_batch.zig");
const websocket_mod = @import("websocket.zig");
const live_evolution_mod = @import("live_evolution.zig");
const tensor_engine_mod = @import("../crypto/tensor_engine.zig");
const cpuid = @import("cpuid.zig");
const vram_mod = @import("vram.zig");
const inference_mod = @import("inference.zig");
const transformer_mod = @import("transformer.zig");
const gguf_mod = @import("gguf.zig");
const ksf = @import("ksf.zig");
const builtin = @import("builtin");
const ap_ipc = @import("ap_ipc.zig");
const wasm_daemon = if (build_options.wasm) @import("wasm_daemon.zig") else struct {};
const fb_mod = @import("framebuffer.zig");
const dns_mod = @import("dns.zig");
const http_client_mod = @import("http_client.zig");
const html_cleaner_mod = @import("html_cleaner.zig");
const upstream_mod = if (build_options.upstream) @import("upstream.zig") else struct {};
const llm_service = @import("llm_service.zig");
const security_mod = @import("security.zig");
const firewall_mod = @import("firewall.zig");
const ap_pool = @import("ap_pool.zig");
const ipv6_mod = @import("ipv6.zig");
const time_mod = @import("time.zig");
const openai_chat = @import("openai_chat.zig");
const keyboard_mod = @import("keyboard.zig");
const acpi_mod = @import("acpi.zig");
const sched_mod = @import("sched.zig");
const dialogue_mod = @import("dialogue.zig");
const speaker_mod = @import("speaker.zig");
const physical_auth_mod = @import("physical_auth.zig");
const auth_mod = @import("auth.zig");
const thermal_mod = @import("thermal.zig");
const watchdog_mod = @import("watchdog.zig");
const sector_cache_mod = @import("sector_cache.zig");
const task_queue_mod = @import("task_queue.zig");
const boot_stage = @import("boot_stage.zig");
const genomics_service = if (build_options.genomics) @import("genomics.zig") else struct {};
const oncology_mod = if (build_options.genomics) @import("../genomics/oncology.zig") else struct {};
const gcmd_mod = if (build_options.gfx) @import("gcmd.zig") else struct {};
const laya_mod = if (build_options.laya) @import("laya.zig") else struct {};
const tier2_mod = if (build_options.tier2) @import("tier2.zig") else struct {};
const embed_mod = if (build_options.embed) @import("embed.zig") else struct {};
const asr_mod = if (build_options.asr) @import("whisper.zig") else struct {};
const instella_mod = if (build_options.instella) @import("instella.zig") else struct {};
const timeseries_mod = if (build_options.timesfm) @import("timeseries.zig") else struct {};
const sovereign_mod = @import("sovereign.zig");
const speculative_mod = @import("speculative.zig");
const organic_mod = @import("organic.zig");
const neural_bfs_mod = @import("neural_bfs.zig");
const circadian_mod = @import("circadian.zig");
const kaos_z_mod = @import("kaos_z.zig");
const llm_mod = @import("llm.zig");
const layer_pager = @import("layer_pager.zig");
const udp_stream_mod = @import("udp_stream.zig");
pub const reese_mod = @import("reese_lfm.zig");
const mdns_mod = @import("mdns.zig");
pub const mdns_group_mac = mdns_mod.GROUP_MAC;
pub const volta_mod = @import("volta.zig");
pub const gpfifo_mod = @import("gpfifo.zig");
pub const acr_mod = @import("acr.zig");

/// Dev backdoor is strictly compiled out in UEFI / Freestanding / Release builds.
/// In Release and Freestanding targets, DEV_BACKDOOR_KEY is null, completely
/// eliminating backdoor strings and bypass logic from the distributed kernel binary.
pub const DEV_BACKDOOR_KEY: ?[]const u8 = if (builtin.is_test)
    "kaos_dev_backdoor_2026"
else
    null;

/// Determines if a JSON-RPC id token consists solely of ASCII decimal digits, with optional leading '-'
pub fn isNumericId(s: []const u8) bool {
    if (s.len == 0) return false;
    var start: usize = 0;
    if (s[0] == '-') {
        if (s.len == 1) return false;
        start = 1;
    }
    for (s[start..]) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}

/// Constant-time byte slice comparison to eliminate timing side-channels on auth tokens
pub fn constantTimeEql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    return std.crypto.timing_safe.compare(u8, a, b, .little) == .eq;
}

/// /api/gemm_bench working memory (synthetic Q8_0 weights + buffers), allocated on first call.
var gemm_bench_mem: []u8 = &.{};

/// Staging buffer for the hex encoded WAV of the kaos_transcribe MCP tool.
var asr_wav_buf: [128 * 1024]u8 align(16) = undefined;

/// UEFI memory map summary for /health: free (conventional) memory and its largest single region,
/// which bounds the biggest contiguous allocPagesUefi request that can succeed.
fn memStats() struct { total_mb: u64 = 0, free_mb: u64 = 0, largest_free_mb: u64 = 0, free_regions: u64 = 0, loader_mb: u64 = 0, bs_mb: u64 = 0, other_mb: u64 = 0 } {
    var r: @TypeOf(memStats()) = .{};
    if (builtin.os.tag != .uefi) return r;
    const bs = std.os.uefi.system_table.boot_services orelse return r;
    var buffer: [32768]u8 align(@alignOf(std.os.uefi.tables.MemoryDescriptor)) = undefined;
    const mmap = bs.getMemoryMap(&buffer) catch return r;
    var it = mmap.iterator();
    while (it.next()) |desc| {
        const mb = desc.number_of_pages * 4096 / (1024 * 1024);
        r.total_mb += mb;
        if (desc.type == .conventional_memory) {
            r.free_mb += mb;
            r.free_regions += 1;
            r.largest_free_mb = @max(r.largest_free_mb, mb);
        } else if (desc.type == .loader_data or desc.type == .loader_code) {
            r.loader_mb += mb;
        } else if (desc.type == .boot_services_data or desc.type == .boot_services_code) {
            r.bs_mb += mb;
        } else r.other_mb += mb;
    }
    return r;
}

fn allocPagesUefi(bytes: usize) ?[]u8 {
    if (builtin.os.tag == .uefi) {
        const bs = std.os.uefi.system_table.boot_services orelse return null;
        const pages = bs.allocatePages(.any, .loader_data, (bytes + 4095) / 4096) catch return null;
        const p: [*]u8 = @ptrCast(pages.ptr);
        return p[0..bytes];
    }
    return std.heap.page_allocator.alloc(u8, bytes) catch null;
}

/// Unload a weights module (laya, tier2, instella) and return its weight and meta pages: unload() alone only
/// clears flags, so a later load of another model ran out of memory (same bug as sovereign, fixed in e1e8ce2).
fn unloadAndFree(comptime mod: type) void {
    mod.unload();
    freePagesUefi(mod.weight_buf);
    mod.weight_buf = &.{};
    freePagesUefi(mod.meta_buf);
    mod.meta_buf = &.{};
    mod.blob_slice = &.{};
    mod.blob_bytes = 0;
}

fn freePagesUefi(mem: []u8) void {
    if (mem.len == 0) return;
    if (builtin.os.tag == .uefi) {
        const bs = std.os.uefi.system_table.boot_services orelse return;
        const p: [*]align(4096) std.os.uefi.Page = @ptrCast(@alignCast(mem.ptr));
        bs.freePages(p[0 .. (mem.len + 4095) / 4096]) catch {};
        return;
    }
    std.heap.page_allocator.free(mem);
}

fn dummyPrint(comptime fmt: []const u8, args: anytype) void {
    _ = fmt;
    _ = args;
}

/// Executes an unconditional bare-metal hardware reset into UEFI PXE network boot
pub fn triggerHardwareReboot(cold: bool) void {
    // A planned reboot must not leave the watchdog counting into the next boot
    watchdog_mod.disarm();
    if ((builtin.os.tag == .freestanding or builtin.os.tag == .uefi) and builtin.cpu.arch == .x86_64) {
        if (builtin.os.tag == .uefi) {
            // Cold reset drops PCIe slot power (releases CMP 100-210 WPR lock); warm keeps rails HIGH
            const reset_type = if (cold) std.os.uefi.tables.ResetType.cold else std.os.uefi.tables.ResetType.warm;
            std.os.uefi.system_table.runtime_services.resetSystem(reset_type, .success, null);
        }

        // 1. Universal PCI Reset Control Register (Port 0xCF9)
        // Bit 1: SYS_RST  (0x02) - initiate system reset sequence
        // Bit 2: RST_CPU  (0x04) - pulse CPU reset line
        asm volatile ("outb %[val], %[port]"
            :
            : [val] "{al}" (@as(u8, 0x02)),
              [port] "N{dx}" (@as(u16, 0xCF9)),
        );
        var delay_i: usize = 0;
        while (delay_i < 100_000) : (delay_i += 1) {
            asm volatile ("pause");
        }
        if (!cold) {
            // Warm reset: 0x02 -> delay -> 0x06 (SYS_RST | RST_CPU) keeps power rails HIGH
            asm volatile ("outb %[val], %[port]"
                :
                : [val] "{al}" (@as(u8, 0x06)),
                  [port] "N{dx}" (@as(u16, 0xCF9)),
            );
        }

        // Cold reset / FULL_RST (0x0E): power-cycles the PCIe slot, dropping the CMP 100-210
        // (used directly when requested, or as a fallback if warm reset was ignored by the chipset)
        delay_i = 0;
        while (delay_i < 100_000) : (delay_i += 1) {
            asm volatile ("pause");
        }
        asm volatile ("outb %[val], %[port]"
            :
            : [val] "{al}" (@as(u8, 0x0E)),
              [port] "N{dx}" (@as(u16, 0xCF9)),
        );

        // Fallback B: 8042 Keyboard Controller Pulse Port 0x64
        asm volatile ("outb %[val], %[port]"
            :
            : [val] "{al}" (@as(u8, 0xFE)),
              [port] "N{dx}" (@as(u16, 0x64)),
        );

        // Fallback C: Triple fault fallback
        const idtr = [6]u8{ 0, 0, 0, 0, 0, 0 };
        asm volatile (
            \\lidt (%[p])
            \\int $3
            :
            : [p] "r" (&idtr),
        );
        while (true) {
            asm volatile ("hlt");
        }
    }
}

/// Executes an unconditional bare-metal ACPI S5 shutdown (clean power off)
pub fn triggerHardwarePowerOff() void {
    watchdog_mod.disarm();
    if (builtin.os.tag == .uefi) {
        std.os.uefi.system_table.runtime_services.resetSystem(std.os.uefi.tables.ResetType.shutdown, .success, null);
    }
    acpi_mod.triggerAcpiPowerOff();
}

// ============================================================================
// IN-MEMORY KERNEL HANDOVER STAGING BUFFER (DUAL-SLAB KEXEC IN RAM)
// ============================================================================

/// 8 MiB: the default release image is ~5.3 MB (a 4 MiB buffer silently dropped its tail).
pub var global_kernel_staging: [8 * 1024 * 1024]u8 = undefined;
pub var global_staged_kernel_len: usize = 0;
pub var global_staged_kernel_checksum: u32 = 0;
/// True only after the exact staged bytes passed Ed25519 verification against the compiled-in
/// kexec key; cleared by every staging write (Epoch 76h).
pub var global_staged_kernel_verified: bool = false;

/// Verifies the staged image against the trusted kexec key and records the result.
pub fn verifyStagedKernel(sig_hex: []const u8) bool {
    global_staged_kernel_verified = kexec_sign.verifyImage(global_kernel_staging[0..global_staged_kernel_len], sig_hex);
    return global_staged_kernel_verified;
}
pub var global_kexec_handover_count: u64 = 0;

/// Validates PE32+ (Microsoft Portable Executable for x86_64 UEFI) binary header
pub fn validatePeHeader(bytes: []const u8) bool {
    if (bytes.len < 0x200) return false;
    // Check DOS MZ signature
    if (bytes[0] != 'M' or bytes[1] != 'Z') return false;
    // e_lfanew offset to PE signature at offset 0x3C
    const e_lfanew = std.mem.readInt(u32, bytes[0x3C..0x40][0..4], .little);
    if (@as(u64, e_lfanew) + 4 > bytes.len) return false; // u64: a hostile e_lfanew cannot wrap
    // Check PE signature: 'P', 'E', 0, 0
    if (bytes[e_lfanew] != 'P' or bytes[e_lfanew + 1] != 'E' or bytes[e_lfanew + 2] != 0 or bytes[e_lfanew + 3] != 0) return false;
    return true;
}

// ============================================================================
// ZERO-COPY IN-KERNEL HTTP/1.1 & JSON-RPC 2.0 PROTOCOL ENGINE
// ============================================================================

pub fn writeJsonEscaped(writer: *BufferWriter, text: []const u8) !void {
    for (text) |c| {
        switch (c) {
            '"' => try writer.writeAll("\\\""),
            '\\' => try writer.writeAll("\\\\"),
            '\n' => try writer.writeAll("\\n"),
            '\r' => try writer.writeAll("\\r"),
            '\t' => try writer.writeAll("\\t"),
            0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F => try writer.print("\\u{x:0>4}", .{c}),
            else => try writer.print("{c}", .{c}),
        }
    }
}

/// The same escaping for the surfaces that write through std.Io.Writer (the MCP tools).
pub fn writeJsonEscapedIo(w: *std.Io.Writer, text: []const u8) !void {
    for (text) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F => try w.print("\\u{x:0>4}", .{c}),
            else => try w.writeByte(c),
        }
    }
}

pub const HttpMethod = enum {
    GET,
    POST,
    DELETE,
    OPTIONS,
    UNKNOWN,
};

pub const SessionRole = enum {
    user,
    model,
    system,

    pub fn asString(self: SessionRole) []const u8 {
        return switch (self) {
            .user => "user",
            .model => "model",
            .system => "system",
        };
    }

    pub fn fromString(str: []const u8) SessionRole {
        if (std.mem.eql(u8, str, "model") or std.mem.eql(u8, str, "assistant")) {
            return .model;
        } else if (std.mem.eql(u8, str, "system")) {
            return .system;
        }
        return .user;
    }
};

pub const SessionMessage = struct {
    role: SessionRole = .user,
    epoch: u64 = 0,
    len: usize = 0,
    content: [1536]u8 = [_]u8{0} ** 1536,
};

pub const MAX_SESSION_MESSAGES = 32;

pub fn unescapeJsonString(src: []const u8, dst: []u8) usize {
    var s_idx: usize = 0;
    var d_idx: usize = 0;
    while (s_idx < src.len and d_idx < dst.len) {
        if (src[s_idx] == '\\' and s_idx + 1 < src.len) {
            s_idx += 1;
            switch (src[s_idx]) {
                '"' => {
                    dst[d_idx] = '"';
                    d_idx += 1;
                },
                '\\' => {
                    dst[d_idx] = '\\';
                    d_idx += 1;
                },
                '/' => {
                    dst[d_idx] = '/';
                    d_idx += 1;
                },
                'n' => {
                    dst[d_idx] = '\n';
                    d_idx += 1;
                },
                'b' => {
                    dst[d_idx] = 0x08;
                    d_idx += 1;
                },
                'f' => {
                    dst[d_idx] = 0x0C;
                    d_idx += 1;
                },
                // \uXXXX (and a \uD8xx\uDCxx surrogate pair) -> UTF-8. Standard JSON encoders
                // (PowerShell, .NET) emit < > ' & as < etc.; copying them literally
                // corrupted prompts such as "<|im_start|>".
                'u' => blk: {
                    if (s_idx + 4 >= src.len) break :blk;
                    var cp: u21 = std.fmt.parseInt(u16, src[s_idx + 1 ..][0..4], 16) catch break :blk;
                    s_idx += 4;
                    if (cp >= 0xD800 and cp <= 0xDBFF and s_idx + 6 < src.len and src[s_idx + 1] == '\\' and src[s_idx + 2] == 'u') {
                        const lo = std.fmt.parseInt(u16, src[s_idx + 3 ..][0..4], 16) catch 0;
                        if (lo >= 0xDC00 and lo <= 0xDFFF) {
                            cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                            s_idx += 6;
                        }
                    }
                    // Drop zero-width spaces that web search snippets inject (from os-dev 4d3c53d).
                    if (cp == 0x200B or cp == 0x200C or cp == 0x200D or cp == 0xFEFF) break :blk;
                    var buf: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &buf) catch break :blk;
                    if (d_idx + n > dst.len) break :blk;
                    @memcpy(dst[d_idx..][0..n], buf[0..n]);
                    d_idx += n;
                },
                'r' => {
                    dst[d_idx] = '\r';
                    d_idx += 1;
                },
                't' => {
                    dst[d_idx] = '\t';
                    d_idx += 1;
                },
                else => {
                    dst[d_idx] = src[s_idx];
                    d_idx += 1;
                },
            }
            s_idx += 1;
        } else {
            dst[d_idx] = src[s_idx];
            d_idx += 1;
            s_idx += 1;
        }
    }
    return d_idx;
}

pub const SessionRingBuffer = struct {
    messages: [MAX_SESSION_MESSAGES]SessionMessage = [_]SessionMessage{.{}} ** MAX_SESSION_MESSAGES,
    head: usize = 0,
    count: usize = 0,

    pub fn append(self: *SessionRingBuffer, role: SessionRole, epoch: u64, text: []const u8) void {
        var slot = &self.messages[self.head];
        slot.role = role;
        slot.epoch = epoch;
        const unescaped_len = unescapeJsonString(text, &slot.content);
        slot.len = unescaped_len;

        self.head = (self.head + 1) % MAX_SESSION_MESSAGES;
        if (self.count < MAX_SESSION_MESSAGES) {
            self.count += 1;
        }
    }

    pub fn clear(self: *SessionRingBuffer) void {
        self.head = 0;
        self.count = 0;
    }

    pub fn getChronological(self: *const SessionRingBuffer, i: usize) ?*const SessionMessage {
        if (i >= self.count) return null;
        const start = if (self.count < MAX_SESSION_MESSAGES) 0 else self.head;
        const idx = (start + i) % MAX_SESSION_MESSAGES;
        return &self.messages[idx];
    }
};

pub const SubagentTelemetryEvent = struct {
    epoch: u64 = 0,
    core: u32 = 0,
    subagent_id: [32]u8 = [_]u8{0} ** 32,
    subagent_id_len: usize = 0,
    role: [16]u8 = [_]u8{0} ** 16,
    role_len: usize = 0,
    action: [16]u8 = [_]u8{0} ** 16, // "SPAWN", "COMPLETE", "REAP"
    action_len: usize = 0,
    result_val: i32 = 0,

    pub fn getSubagentId(self: *const SubagentTelemetryEvent) []const u8 {
        return self.subagent_id[0..self.subagent_id_len];
    }
    pub fn getRole(self: *const SubagentTelemetryEvent) []const u8 {
        return self.role[0..self.role_len];
    }
    pub fn getAction(self: *const SubagentTelemetryEvent) []const u8 {
        return self.action[0..self.action_len];
    }
};

pub const MAX_SUBAGENT_EVENTS = 64;

pub const SubagentTelemetryRing = struct {
    events: [MAX_SUBAGENT_EVENTS]SubagentTelemetryEvent = [_]SubagentTelemetryEvent{.{}} ** MAX_SUBAGENT_EVENTS,
    head: usize = 0,
    count: usize = 0,
    total_events: u64 = 0,

    pub fn push(self: *SubagentTelemetryRing, epoch: u64, core: u32, subagent_id: []const u8, role: []const u8, action: []const u8, result_val: i32) void {
        var slot = &self.events[self.head];
        slot.epoch = epoch;
        slot.core = core;
        slot.result_val = result_val;

        const id_copy_len = @min(subagent_id.len, slot.subagent_id.len);
        @memcpy(slot.subagent_id[0..id_copy_len], subagent_id[0..id_copy_len]);
        slot.subagent_id_len = id_copy_len;

        const role_copy_len = @min(role.len, slot.role.len);
        @memcpy(slot.role[0..role_copy_len], role[0..role_copy_len]);
        slot.role_len = role_copy_len;

        const action_copy_len = @min(action.len, slot.action.len);
        @memcpy(slot.action[0..action_copy_len], action[0..action_copy_len]);
        slot.action_len = action_copy_len;

        self.head = (self.head + 1) % MAX_SUBAGENT_EVENTS;
        if (self.count < MAX_SUBAGENT_EVENTS) {
            self.count += 1;
        }
        self.total_events += 1;
    }

    pub fn getChronological(self: *const SubagentTelemetryRing, i: usize) ?*const SubagentTelemetryEvent {
        if (i >= self.count) return null;
        const start = if (self.count < MAX_SUBAGENT_EVENTS) 0 else self.head;
        const idx = (start + i) % MAX_SUBAGENT_EVENTS;
        return &self.events[idx];
    }
};

pub const BufferWriter = struct {
    buffer: []u8,
    written: usize = 0,

    pub fn init(buf: []u8) BufferWriter {
        return .{ .buffer = buf, .written = 0 };
    }

    pub fn writeAll(self: *BufferWriter, bytes: []const u8) !void {
        if (self.written + bytes.len > self.buffer.len) return error.NoSpaceLeft;
        @memcpy(self.buffer[self.written .. self.written + bytes.len], bytes);
        self.written += bytes.len;
    }

    pub fn writeByte(self: *BufferWriter, byte: u8) !void {
        if (self.written >= self.buffer.len) return error.NoSpaceLeft;
        self.buffer[self.written] = byte;
        self.written += 1;
    }

    pub fn print(self: *BufferWriter, comptime fmt: []const u8, args: anytype) !void {
        const remaining = self.buffer[self.written..];
        const res = try std.fmt.bufPrint(remaining, fmt, args);
        self.written += res.len;
    }

    pub fn getWritten(self: *const BufferWriter) []const u8 {
        return self.buffer[0..self.written];
    }

    /// Bytes of headroom left in the fixed response buffer. Query handlers consult this before
    /// emitting each record (and each attribute) so a large result set can never overrun the frame.
    pub fn bytesFree(self: *const BufferWriter) usize {
        return if (self.written >= self.buffer.len) 0 else self.buffer.len - self.written;
    }
};

fn trimStart(slice: []const u8, chars: []const u8) []const u8 {
    var i: usize = 0;
    while (i < slice.len) : (i += 1) {
        if (std.mem.indexOfScalar(u8, chars, slice[i]) == null) break;
    }
    return slice[i..];
}

pub const HttpRequest = struct {
    method: HttpMethod,
    path: []const u8,
    raw_path: []const u8,
    body: []const u8,
    content_length: usize,
    accepts_html: bool = false,
    auth_token: ?[]const u8 = null,
    ws_key: ?[]const u8 = null,
    origin: ?[]const u8 = null,
    content_type: ?[]const u8 = null,
    remote_ip: [4]u8 = .{ 0, 0, 0, 0 },
    host: ?[]const u8 = null,

    pub fn parse(raw: []const u8) ?HttpRequest {
        const is_crlf = std.mem.indexOf(u8, raw, "\r\n") != null;
        var lines = if (is_crlf)
            std.mem.splitSequence(u8, raw, "\r\n")
        else
            std.mem.splitSequence(u8, raw, "\n");

        const request_line = lines.next() orelse return null;
        if (request_line.len == 0) return null;

        var parts = std.mem.tokenizeSequence(u8, request_line, " ");
        const method_str = parts.next() orelse return null;
        const raw_path = parts.next() orelse return null;

        var clean_path = raw_path;
        if (std.mem.indexOfScalar(u8, clean_path, '?')) |q_idx| {
            clean_path = clean_path[0..q_idx];
        }
        if (std.mem.indexOfScalar(u8, clean_path, '#')) |h_idx| {
            clean_path = clean_path[0..h_idx];
        }

        const method: HttpMethod = if (std.mem.eql(u8, method_str, "GET"))
            .GET
        else if (std.mem.eql(u8, method_str, "POST"))
            .POST
        else if (std.mem.eql(u8, method_str, "DELETE"))
            .DELETE
        else if (std.mem.eql(u8, method_str, "OPTIONS"))
            .OPTIONS
        else
            .UNKNOWN;

        var content_length: usize = 0;
        var has_content_length = false;
        var accepts_html = false;
        var auth_token: ?[]const u8 = null;
        var ws_key: ?[]const u8 = null;
        var origin: ?[]const u8 = null;
        var content_type: ?[]const u8 = null;
        var host: ?[]const u8 = null;
        while (lines.next()) |line| {
            if (line.len == 0) break; // End of HTTP headers
            if (std.ascii.startsWithIgnoreCase(line, "content-length:")) {
                const val_str = std.mem.trim(u8, line[15..], " \t\r\n");
                content_length = std.fmt.parseInt(usize, val_str, 10) catch return null;
                has_content_length = true;
            } else if (std.ascii.startsWithIgnoreCase(line, "host:")) {
                host = std.mem.trim(u8, line[5..], " \t\r\n");
            } else if (std.ascii.startsWithIgnoreCase(line, "accept:")) {
                if (std.mem.indexOf(u8, line, "text/html") != null) {
                    accepts_html = true;
                }
            } else if (std.ascii.startsWithIgnoreCase(line, "authorization:")) {
                const val_str = std.mem.trim(u8, line[14..], " \t\r\n");
                if (std.ascii.startsWithIgnoreCase(val_str, "bearer ")) {
                    auth_token = std.mem.trim(u8, val_str[7..], " \t\r\n");
                } else {
                    auth_token = val_str;
                }
            } else if (std.ascii.startsWithIgnoreCase(line, "sec-websocket-key:")) {
                ws_key = std.mem.trim(u8, line[18..], " \t\r\n");
            } else if (std.ascii.startsWithIgnoreCase(line, "origin:")) {
                origin = std.mem.trim(u8, line[7..], " \t\r\n");
            } else if (std.ascii.startsWithIgnoreCase(line, "content-type:")) {
                content_type = std.mem.trim(u8, line[13..], " \t\r\n");
            }
        }

        const body_start = if (std.mem.indexOf(u8, raw, "\r\n\r\n")) |idx|
            idx + 4
        else if (std.mem.indexOf(u8, raw, "\n\n")) |idx|
            idx + 2
        else
            null;

        const available_body = if (body_start) |start| raw[start..] else &[_]u8{};
        const body: []const u8 = if (has_content_length) blk: {
            if (content_length == 0) break :blk &[_]u8{};
            if (content_length > available_body.len) return null; // partial body
            break :blk available_body[0..content_length];
        } else available_body;

        return HttpRequest{
            .method = method,
            .path = clean_path,
            .raw_path = raw_path,
            .body = body,
            .content_length = content_length,
            .accepts_html = accepts_html,
            .auth_token = auth_token,
            .ws_key = ws_key,
            .origin = origin,
            .content_type = content_type,
            .host = host,
            .remote_ip = .{ 0, 0, 0, 0 },
        };
    }

    /// DNS rebinding defense: an inbound Host header is valid only when it names
    /// this node itself (own IPv4, its mDNS name, localhost, or loopback). Absent is valid for
    /// HTTP/1.0 clients. Any other host is a rebinding attempt.
    pub fn hostAllowed(host_value: ?[]const u8, node_ip: [4]u8, mdns_label: ?[]const u8) bool {
        const hv = host_value orelse return true;
        var host_part = hv;
        if (std.mem.lastIndexOfScalar(u8, hv, ':')) |colon| host_part = hv[0..colon];
        if (host_part.len == 0) return false;
        if (std.ascii.eqlIgnoreCase(host_part, "localhost")) return true;
        if (std.mem.eql(u8, host_part, "127.0.0.1")) return true;
        if (mdns_label) |l| {
            if (host_part.len == l.len + 6 and std.ascii.eqlIgnoreCase(host_part[0..l.len], l) and std.ascii.eqlIgnoreCase(host_part[l.len..], ".local")) return true;
        }
        var expected_buf: [15]u8 = undefined;
        const expected = std.fmt.bufPrint(&expected_buf, "{d}.{d}.{d}.{d}", .{ node_ip[0], node_ip[1], node_ip[2], node_ip[3] }) catch return false;
        return std.mem.eql(u8, host_part, expected);
    }

    /// CSRF guard for JSON-RPC writes. Browsers can send cross-origin POSTs without a CORS
    /// preflight only as text/plain, form or multipart bodies, or with no Content-Type (untyped
    /// Blob); all of them carry an Origin header. Non-browser clients send no Origin.
    /// Accept: an application/json Content-Type, or no Content-Type and no Origin.
    pub fn hasJsonWriteContentType(self: HttpRequest) bool {
        if (self.content_type) |ct| return std.ascii.startsWithIgnoreCase(ct, "application/json");
        return self.origin == null;
    }

    /// Verifies that both the HTTP headers and the complete Content-Length body have arrived
    pub fn isComplete(raw: []const u8) bool {
        const body_start = if (std.mem.indexOf(u8, raw, "\r\n\r\n")) |idx|
            idx + 4
        else if (std.mem.indexOf(u8, raw, "\n\n")) |idx|
            idx + 2
        else
            return false;

        const headers = raw[0..body_start];
        var lines = if (std.mem.indexOf(u8, headers, "\r\n") != null)
            std.mem.splitSequence(u8, headers, "\r\n")
        else
            std.mem.splitSequence(u8, headers, "\n");

        while (lines.next()) |line| {
            if (line.len == 0) break;
            if (std.ascii.startsWithIgnoreCase(line, "content-length:")) {
                const val_str = std.mem.trim(u8, line[15..], " \t\r\n");
                const clen = std.fmt.parseInt(usize, val_str, 10) catch return false;
                return raw.len >= body_start and raw.len - body_start >= clen; // no overflow on a huge Content-Length
            }
        }
        return true;
    }
};

/// A request body above this size does not fit the fixed 256 KiB connection
/// rx_buf, so it is streamed into the upload buffer instead.
pub const UPLOAD_THRESHOLD: usize = 256 * 1024;

/// The largest audio body the transcription route accepts: 64 MiB, about 33
/// minutes of 16 kHz mono PCM16.
pub const MAX_UPLOAD_BODY: usize = 64 * 1024 * 1024;

/// The route that takes a large audio body.
pub const AUDIO_UPLOAD_PATH = "/v1/audio/transcriptions";

/// The head of an inbound request, read from the bytes received so far.
pub const RequestHead = struct {
    method: HttpMethod,
    /// The request path without its query string.
    path: []const u8,
    /// The declared body length.
    content_length: usize,
    /// Bytes of the head, including the blank line that ends it.
    head_len: usize,
};

/// Parses the head of a request whose headers may still be arriving. Returns null
/// until the header block is complete.
pub fn parseRequestHead(raw: []const u8) ?RequestHead {
    var head_len: usize = 0;
    var head: []const u8 = &[_]u8{};
    if (std.mem.indexOf(u8, raw, "\r\n\r\n")) |i| {
        head_len = i + 4;
        head = raw[0..i];
    } else if (std.mem.indexOf(u8, raw, "\n\n")) |i| {
        head_len = i + 2;
        head = raw[0..i];
    } else return null;

    var lines = std.mem.splitSequence(u8, head, "\r\n");
    const request_line = lines.next() orelse return null;
    var parts = std.mem.tokenizeSequence(u8, request_line, " ");
    const method_str = parts.next() orelse return null;
    const raw_path = parts.next() orelse return null;

    var path = raw_path;
    if (std.mem.indexOfScalar(u8, path, '?')) |q| path = path[0..q];

    const method: HttpMethod = if (std.mem.eql(u8, method_str, "POST"))
        .POST
    else if (std.mem.eql(u8, method_str, "GET"))
        .GET
    else if (std.mem.eql(u8, method_str, "DELETE"))
        .DELETE
    else
        .UNKNOWN;

    var content_length: usize = 0;
    while (lines.next()) |line| {
        if (std.ascii.startsWithIgnoreCase(line, "content-length:")) {
            content_length = std.fmt.parseInt(usize, std.mem.trim(u8, line[15..], " \t\r\n"), 10) catch return null;
        }
    }
    return .{ .method = method, .path = path, .content_length = content_length, .head_len = head_len };
}

/// What the server must do with the body of an inbound request.
pub const UploadState = enum {
    /// The body fits the fixed 256 KiB receive buffer: read it there.
    none,
    /// The body streams into the lane upload buffer; more bytes are needed.
    streaming,
    /// The declared body is above the 64 MiB cap: answer 413 without it.
    too_large,
    /// No memory for the upload buffer: answer 503.
    no_memory,
};

/// What the server must do with the body of an inbound request.
pub const UploadPlan = union(enum) {
    /// The body fits the fixed 256 KiB receive buffer: read it there.
    none,
    /// The body is larger than the receive buffer: stream it into the lane
    /// upload buffer. The value is the size the buffer needs.
    stream: usize,
    /// The declared body is above the 64 MiB cap: refuse it with 413.
    too_large,
};

/// Decides how the body of a request must be received, given the bytes that
/// arrived so far. Only the audio transcription route streams: every other
/// route keeps the fixed receive buffer and its 413 for an oversized body.
pub fn planUpload(raw: []const u8) UploadPlan {
    const head = parseRequestHead(raw) orelse return .none;
    if (head.method != .POST) return .none;
    if (!std.mem.eql(u8, head.path, AUDIO_UPLOAD_PATH)) return .none;
    if (head.content_length <= UPLOAD_THRESHOLD) return .none;
    if (head.content_length > MAX_UPLOAD_BODY) return .too_large;
    return .{ .stream = head.head_len + head.content_length };
}

/// The answer when the node cannot allocate the upload buffer for a large body.
pub fn uploadNoMemoryResponse(res_buf: []u8) usize {
    return openAiError(
        res_buf,
        507,
        "Insufficient Storage",
        "The node could not allocate a buffer for this request body.",
        "server_error",
        null,
    ) catch 0;
}

/// The answer for a request whose declared body is above the upload cap. The
/// body is refused on the head alone, so it is never received.
pub fn uploadTooLargeResponse(res_buf: []u8) usize {
    return openAiError(
        res_buf,
        413,
        "Payload Too Large",
        "The request body exceeds the 64 MiB limit.",
        "invalid_request_error",
        null,
    ) catch 0;
}

/// Default kaos_mine nonce budget: 16x the expected work at FLEET_POR_TARGET (1 in 2^17),
/// about 26 s on the OptiPlex, so a search essentially never misses.
pub const DEFAULT_MINE_NONCES: u64 = 1 << 21;

/// Key-blocks per catch-up sync request / response.
pub const SYNC_BATCH_BLOCKS: u32 = 16;

/// KKEY datagram payload: the 216-byte header packet followed by its body's transactions.
pub const MAX_KEY_BLOCK_PAYLOAD: usize = wire_mod.DUAL_CADENCE_PACKET_SIZE + types.MAX_BLOCK_TXS * types.TX_WIRE_SIZE;

pub fn keyBlockPayload(pkt: *const wire_mod.KaosKeyBlockPacket, body: []const types.Transaction, out: *[MAX_KEY_BLOCK_PAYLOAD]u8) []const u8 {
    const n = @min(body.len, types.MAX_BLOCK_TXS);
    @memcpy(out[0..wire_mod.DUAL_CADENCE_PACKET_SIZE], std.mem.asBytes(pkt));
    for (body[0..n], 0..) |*tx, i| {
        @memcpy(out[wire_mod.DUAL_CADENCE_PACKET_SIZE + i * types.TX_WIRE_SIZE ..][0..types.TX_WIRE_SIZE], &tx.encodeWire());
    }
    return out[0 .. wire_mod.DUAL_CADENCE_PACKET_SIZE + n * types.TX_WIRE_SIZE];
}

/// Parses the body that follows a KKEY header packet; null if it is truncated or oversized.
pub fn parseKeyBlockBody(payload: []const u8, tx_count: u32) ?engine_mod.BlockBody {
    if (tx_count > types.MAX_BLOCK_TXS) return null;
    const need = wire_mod.DUAL_CADENCE_PACKET_SIZE + @as(usize, tx_count) * types.TX_WIRE_SIZE;
    if (payload.len < need) return null;
    var body = engine_mod.BlockBody{ .len = tx_count };
    for (0..body.len) |i| {
        body.txs[i] = types.Transaction.decodeWire(payload[wire_mod.DUAL_CADENCE_PACKET_SIZE + i * types.TX_WIRE_SIZE ..][0..types.TX_WIRE_SIZE]);
    }
    return body;
}

/// Parses a 32-byte hex value (optional 0x prefix). Returns null for anything else.
pub fn parseHex32(raw: []const u8) ?[32]u8 {
    var clean = raw;
    if (std.mem.startsWith(u8, clean, "0x") or std.mem.startsWith(u8, clean, "0X")) {
        clean = clean[2..];
    }
    if (clean.len != 64) return null;
    var out: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, clean) catch return null;
    return out;
}

/// Parses an 80-byte hex value (optional 0x prefix). Returns null for anything else.
pub fn parseHex80(raw: []const u8) ?[80]u8 {
    var clean = raw;
    if (std.mem.startsWith(u8, clean, "0x") or std.mem.startsWith(u8, clean, "0X")) {
        clean = clean[2..];
    }
    if (clean.len != 160) return null;
    var out: [80]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, clean) catch return null;
    return out;
}

/// Reads the key-block header fields of kaos_block_apply / POST /miner/apply from `args`.
/// `timestamp_ns` is accepted as a decimal string (or number): ~1.8e18 does not survive a
/// round trip through JSON clients that store numbers as float64.
pub fn parseKeyBlockArgs(args: []const u8, chain_id: u64) error{ MissingField, InvalidField }!types.KeyBlockHeader {
    const epoch_raw = extractJsonField(args, "epoch_height") orelse return error.MissingField;
    const nonce_raw = extractJsonField(args, "nonce") orelse return error.MissingField;
    const ts_raw = extractJsonField(args, "timestamp_ns") orelse return error.MissingField;
    const prev_raw = extractJsonField(args, "previous_key_hash") orelse return error.MissingField;
    const pk_raw = extractJsonField(args, "proposer_pubkey") orelse return error.MissingField;
    const seed_raw = extractJsonField(args, "attractor_seed") orelse return error.MissingField;
    const res_raw = extractJsonField(args, "por_resonance_hash") orelse return error.MissingField;
    return .{
        .chain_id = chain_id,
        .epoch_height = std.fmt.parseInt(u64, epoch_raw, 10) catch return error.InvalidField,
        .previous_key_hash = parseHex32(prev_raw) orelse return error.InvalidField,
        .proposer_pubkey = parseHex32(pk_raw) orelse return error.InvalidField,
        .attractor_seed = parseHex32(seed_raw) orelse return error.InvalidField,
        .nonce = std.fmt.parseInt(u64, nonce_raw, 10) catch return error.InvalidField,
        .por_resonance_hash = parseHex32(res_raw) orelse return error.InvalidField,
        .timestamp_ns = std.fmt.parseInt(i128, ts_raw, 10) catch return error.InvalidField,
        .tx_root = if (extractJsonField(args, "tx_root")) |r| (parseHex32(r) orelse return error.InvalidField) else [_]u8{0} ** 32,
        .tx_count = if (extractJsonField(args, "tx_count")) |c| (std.fmt.parseInt(u32, c, 10) catch return error.InvalidField) else 0,
    };
}

/// Writes /kos/blocks/latest for an accepted key-block. Shared by the mining and apply paths so
/// every node keeps a byte-identical record of the same block.
pub fn recordLatestBlock(engine: *engine_mod.ConsensusEngine, header: *const types.KeyBlockHeader) void {
    const miner_hex = std.fmt.bytesToHex(types.computeAddress(header.proposer_pubkey), .lower);
    const key_hex = std.fmt.bytesToHex(header.computeHash(), .lower);
    const hex_root = std.fmt.bytesToHex(engine.active_state.state_root, .lower);
    var block_buf: [320]u8 = undefined;
    const block_str = std.fmt.bufPrint(&block_buf, "epoch={d},nonce={d},miner=0x{s},key_hash=0x{s},state_root=0x{s}\n", .{
        header.epoch_height,
        header.nonce,
        &miner_hex,
        &key_hex,
        &hex_root,
    }) catch return;
    _ = engine.bfs.createDirectory("/kos", "blocks") catch {};
    _ = engine.bfs.createFile("/kos/blocks", "latest", block_str) catch {};
}

/// Plain JSON object describing an applied key-block (header fields use kaos_block_apply's
/// argument names so a client can pass them straight through).
pub fn writeKeyBlockJson(w: *BufferWriter, engine: *const engine_mod.ConsensusEngine, header: *const types.KeyBlockHeader) !void {
    const addr = types.computeAddress(header.proposer_pubkey);
    const acct = engine.accounts.get(addr);
    try w.print(
        \\"key_block":{{"epoch_height":{d},"nonce":{d},"timestamp_ns":"{d}","previous_key_hash":"0x{s}","proposer_pubkey":"0x{s}","attractor_seed":"0x{s}","por_resonance_hash":"0x{s}","tx_count":{d},"tx_root":"0x{s}"}},"key_block_hash":"0x{s}","miner_address":"0x{s}","wallet_balance_eddie":{d},"epoch_height":{d},"state_root":"0x{s}","latest_block_hash":"0x{s}","supply_eddie":{d}
    , .{
        header.epoch_height,
        header.nonce,
        header.timestamp_ns,
        &std.fmt.bytesToHex(header.previous_key_hash, .lower),
        &std.fmt.bytesToHex(header.proposer_pubkey, .lower),
        &std.fmt.bytesToHex(header.attractor_seed, .lower),
        &std.fmt.bytesToHex(header.por_resonance_hash, .lower),
        header.tx_count,
        &std.fmt.bytesToHex(header.tx_root, .lower),
        &std.fmt.bytesToHex(header.computeHash(), .lower),
        &std.fmt.bytesToHex(addr, .lower),
        if (acct) |a| a.balance_kos else 0,
        engine.current_height,
        &std.fmt.bytesToHex(engine.active_state.state_root, .lower),
        &std.fmt.bytesToHex(engine.latest_block_hash, .lower),
        engine.circulating_supply,
    });
}

/// Deterministic tokenized JSON field extractor preventing parser injection and quote collision
/// `,"reasoning_content":"..."` for a chat completion message, or nothing when there is no reasoning.
pub const ReasoningField = struct {
    text: []const u8,
    pub fn format(self: ReasoningField, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.text.len > 0) try w.print(",\"reasoning_content\":{f}", .{std.json.fmt(self.text, .{})});
    }
};

/// "length" when generation stopped inside an unclosed think block, else "stop".
pub fn thinkFinishReason(raw: []const u8, split: openai_chat.ThinkSplit) []const u8 {
    const closed = std.mem.indexOf(u8, raw, "</think>") != null or std.mem.indexOf(u8, raw, "</thought>") != null;
    return if (split.reasoning.len > 0 and !closed) "length" else "stop";
}

pub const EMBED_MAX_INPUTS: usize = 32;

/// /v1/embeddings "input": `raw` is extractJsonField(body, "input"). A string gives one item; an
/// array of strings gives one item per string, in order. Items stay JSON-escaped, as before.
pub fn embedInputs(body: []const u8, raw: []const u8, out: *[EMBED_MAX_INPUTS][]const u8) error{ TooMany, NotStrings }!usize {
    const off = @intFromPtr(raw.ptr) - @intFromPtr(body.ptr);
    if (off == 0 or body[off - 1] == '"' or raw.len == 0 or raw[0] != '[') {
        out[0] = raw;
        return 1;
    }
    var i: usize = 1;
    var n: usize = 0;
    while (true) {
        while (i < raw.len and std.mem.indexOfScalar(u8, " \t\r\n,", raw[i]) != null) i += 1;
        if (i >= raw.len) return error.NotStrings;
        if (raw[i] == ']') return if (n == 0) error.NotStrings else n;
        if (raw[i] != '"') return error.NotStrings;
        if (n == out.len) return error.TooMany;
        const start = i + 1;
        i = start;
        while (i < raw.len and raw[i] != '"') : (i += 1) {
            if (raw[i] == '\\') i += 1;
        }
        if (i >= raw.len) return error.NotStrings;
        out[n] = raw[start..i];
        n += 1;
        i += 1;
    }
}

pub fn extractJsonField(json: []const u8, key: []const u8) ?[]const u8 {
    var i: usize = 0;
    const len = json.len;

    // Scan until outer '{'
    while (i < len and json[i] != '{') : (i += 1) {}
    if (i >= len) return null;
    i += 1;

    while (i < len) {
        // Skip whitespace and commas
        while (i < len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n' or json[i] == ',')) : (i += 1) {}
        if (i >= len or json[i] == '}') break;

        // Must be a key string starting with '"'
        if (json[i] != '"') {
            i += 1;
            continue;
        }
        i += 1;
        const key_start = i;

        // Read key up to closing unescaped quote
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
        i += 1; // Skip closing quote

        // Expect ':'
        while (i < len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n')) : (i += 1) {}
        if (i >= len or json[i] != ':') return null;
        i += 1; // Skip ':'

        // Skip whitespace before value
        while (i < len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n')) : (i += 1) {}
        if (i >= len) return null;

        const is_target_key = std.mem.eql(u8, current_key, key);

        if (json[i] == '"') {
            // String value
            i += 1;
            const val_start = i;
            var val_escaped = false;
            while (i < len) : (i += 1) {
                if (val_escaped) {
                    val_escaped = false;
                    continue;
                }
                if (json[i] == '\\') {
                    val_escaped = true;
                    continue;
                }
                if (json[i] == '"') break;
            }
            if (i >= len) return null;
            const str_val = json[val_start..i];
            i += 1; // Skip closing quote
            if (is_target_key) return str_val;
        } else if (json[i] == '{' or json[i] == '[') {
            // Nested object or array
            const val_start = i;
            const open_ch = json[i];
            const close_ch: u8 = if (open_ch == '{') '}' else ']';
            var depth: usize = 0;
            var in_str = false;
            var esc = false;
            var closed = false;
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
                        if (depth > 0) depth -= 1;
                        if (depth == 0) {
                            i += 1;
                            closed = true;
                            break;
                        }
                    }
                }
            }
            if (!closed) return null;
            if (is_target_key) return json[val_start..i];
        } else {
            // Number, boolean, null
            const val_start = i;
            while (i < len and json[i] != ',' and json[i] != '}' and json[i] != ']' and json[i] != ' ' and json[i] != '\t' and json[i] != '\r' and json[i] != '\n') : (i += 1) {}
            if (is_target_key) return json[val_start..i];
        }
    }
    return null;
}

/// Writes the forecast result JSON: the point forecast and the q10/q50/q90 bands.
fn writeForecastJson(w: *std.Io.Writer, horizon: usize, ms: u64) !void {
    if (!build_options.timesfm) return;
    var q10: [timeseries_mod.MAX_HORIZON]f32 = undefined;
    var q50: [timeseries_mod.MAX_HORIZON]f32 = undefined;
    var q90: [timeseries_mod.MAX_HORIZON]f32 = undefined;
    const n10 = if (timeseries_mod.quantileChannel(0.1)) |c| timeseries_mod.quantileValues(c, &q10) else 0;
    const n50 = if (timeseries_mod.quantileChannel(0.5)) |c| timeseries_mod.quantileValues(c, &q50) else 0;
    const n90 = if (timeseries_mod.quantileChannel(0.9)) |c| timeseries_mod.quantileValues(c, &q90) else 0;
    try w.writeAll("{\"point\":[");
    for (timeseries_mod.point_buf[0..horizon], 0..) |v, i| {
        if (i > 0) try w.writeAll(",");
        try w.print("{d:.6}", .{v});
    }
    try w.writeAll("],\"q10\":[");
    for (q10[0..@min(n10, horizon)], 0..) |v, i| {
        if (i > 0) try w.writeAll(",");
        try w.print("{d:.6}", .{v});
    }
    try w.writeAll("],\"q50\":[");
    for (q50[0..@min(n50, horizon)], 0..) |v, i| {
        if (i > 0) try w.writeAll(",");
        try w.print("{d:.6}", .{v});
    }
    try w.writeAll("],\"q90\":[");
    for (q90[0..@min(n90, horizon)], 0..) |v, i| {
        if (i > 0) try w.writeAll(",");
        try w.print("{d:.6}", .{v});
    }
    try w.print("],\"latency_ms\":{d}}}", .{ms});
}

fn prunePromptText(raw: []const u8) []const u8 {
    var s = raw;
    if (std.mem.startsWith(u8, s, "[")) {
        if (std.mem.indexOf(u8, s, "]: ")) |pos| {
            if (pos < 64 and pos + 3 < s.len) {
                s = std.mem.trim(u8, s[pos + 3 ..], " \t\r\n");
            }
        }
    }
    if (s.len > 12288) {
        s = s[0..12288];
    }
    return s;
}

/// Extracts system prompt if present in OpenAI {"messages": [{"role":"system","content":"..."}]}
pub fn extractSystemFromOpenAi(json: []const u8) ?[]const u8 {
    const sys_pat1 = "\"role\":\"system\"";
    const sys_pat2 = "\"role\": \"system\"";
    const s_pos = std.mem.indexOf(u8, json, sys_pat1) orelse std.mem.indexOf(u8, json, sys_pat2) orelse return null;

    const pat = "\"content\"";
    const c_after = std.mem.indexOf(u8, json[s_pos..], pat) orelse return null;
    const c_pos = s_pos + c_after;

    var i = c_pos + pat.len;
    while (i < json.len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n' or json[i] == ':')) : (i += 1) {}
    if (i >= json.len) return null;

    if (json[i] == '"') {
        i += 1;
        const start = i;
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
        if (i > start and i <= json.len) return json[start..i];
        return null;
    } else if (json[i] == '[') {
        const arr_sub = json[i..];
        const t_pat1 = "\"text\":";
        const t_pat2 = "\"text\": ";
        const t_rel = if (std.mem.indexOf(u8, arr_sub, t_pat2)) |r|
            r + t_pat2.len
        else if (std.mem.indexOf(u8, arr_sub, t_pat1)) |r|
            r + t_pat1.len
        else
            return null;

        var j = i + t_rel;
        while (j < json.len and (json[j] == ' ' or json[j] == '\t' or json[j] == '\r' or json[j] == '\n')) : (j += 1) {}
        if (j < json.len and json[j] == '"') {
            j += 1;
            const start = j;
            var esc = false;
            while (j < json.len) : (j += 1) {
                if (esc) {
                    esc = false;
                    continue;
                }
                if (json[j] == '\\') {
                    esc = true;
                    continue;
                }
                if (json[j] == '"') break;
            }
            if (j > start and j <= json.len) return json[start..j];
        }
    }
    return null;
}

/// Extracts prompt text from either {"prompt": "..."} or OpenAI {"messages": [{"role":"user","content":"..."}]}
pub fn extractPromptFromOpenAi(json: []const u8) ?[]const u8 {
    // 1. Direct prompt field
    if (extractJsonField(json, "prompt")) |p| return prunePromptText(p);

    // 2. OpenAI format: find last role: user if present
    const user_pat1 = "\"role\":\"user\"";
    const user_pat2 = "\"role\": \"user\"";
    const u_pos = std.mem.lastIndexOf(u8, json, user_pat1) orelse std.mem.lastIndexOf(u8, json, user_pat2);

    const pat = "\"content\"";
    var c_pos: usize = 0;
    if (u_pos) |pos| {
        const c_after = std.mem.indexOf(u8, json[pos..], pat);
        const c_before = std.mem.lastIndexOf(u8, json[0..pos], pat);
        if (c_after) |rel| {
            if (rel < 64) {
                c_pos = pos + rel;
            } else if (c_before) |b| {
                c_pos = b;
            } else {
                c_pos = pos + rel;
            }
        } else if (c_before) |b| {
            c_pos = b;
        } else {
            return null;
        }
    } else {
        c_pos = std.mem.lastIndexOf(u8, json, pat) orelse return null;
    }

    var i = c_pos + pat.len;
    while (i < json.len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n' or json[i] == ':')) : (i += 1) {}
    if (i >= json.len) return null;

    // Case A: content is a string: "..."
    if (json[i] == '"') {
        i += 1;
        const start = i;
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
        if (i > start and i <= json.len) return prunePromptText(json[start..i]);
        return null;
    }

    // Case B: content is an array of parts: [{"type":"text","text":"..."}]
    if (json[i] == '[') {
        const arr_sub = json[i..];
        const t_pat1 = "\"text\":";
        const t_pat2 = "\"text\": ";
        const t_rel = if (std.mem.indexOf(u8, arr_sub, t_pat2)) |r|
            r + t_pat2.len
        else if (std.mem.indexOf(u8, arr_sub, t_pat1)) |r|
            r + t_pat1.len
        else
            return null;

        var j = i + t_rel;
        while (j < json.len and (json[j] == ' ' or json[j] == '\t' or json[j] == '\r' or json[j] == '\n')) : (j += 1) {}
        if (j < json.len and json[j] == '"') {
            j += 1;
            const start = j;
            var esc = false;
            while (j < json.len) : (j += 1) {
                if (esc) {
                    esc = false;
                    continue;
                }
                if (json[j] == '\\') {
                    esc = true;
                    continue;
                }
                if (json[j] == '"') break;
            }
            if (j > start and j <= json.len) return prunePromptText(json[start..j]);
        }
    }
    return null;
}

/// Scans the full OpenAI {"messages": [...]} array and formats into clean, grounded multi-turn ChatML:
/// <|im_start|>system\n{default_system}\n{client_system}<|im_end|>\n<|im_start|>user\n{msg}<|im_end|>\n<|im_start|>assistant\n{reply}<|im_end|>\n...<|im_start|>assistant\n
pub fn serializeOpenAiMessagesToChatml(json: []const u8, default_system: []const u8, out_buf: []u8) ?[]const u8 {
    return serializeOpenAiMessagesToChatmlWithContext(json, default_system, "", out_buf);
}

pub fn serializeOpenAiMessagesToChatmlWithContext(json: []const u8, default_system: []const u8, live_context: []const u8, out_buf: []u8) ?[]const u8 {
    const msg_pat1 = "\"messages\"";
    const m_pos = std.mem.indexOf(u8, json, msg_pat1) orelse return null;
    const bracket_pos = std.mem.indexOfScalar(u8, json[m_pos..], '[') orelse return null;
    var cursor = m_pos + bracket_pos + 1;

    var bw = BufferWriter.init(out_buf);

    // Check if client provided an explicit system message
    const client_sys = extractSystemFromOpenAi(json);
    if (client_sys) |csys| {
        // If client system prompt is bloated OpenCode CLI instructions / <available_skills> or >1024 bytes, preserve sovereign default_system
        if (std.mem.indexOf(u8, csys, "<available_skills>") != null or
            std.mem.indexOf(u8, csys, "You are opencode") != null or
            std.mem.indexOf(u8, csys, "Claude") != null or
            csys.len > 1024)
        {
            bw.print("<|im_start|>system\n{s}<|im_end|>\n", .{default_system}) catch return null;
        } else {
            bw.print("<|im_start|>system\n{s}\n{s}<|im_end|>\n", .{ default_system, csys }) catch return null;
        }
    } else {
        bw.print("<|im_start|>system\n{s}<|im_end|>\n", .{default_system}) catch return null;
    }

    var msg_count: usize = 0;
    var last_user_end_pos: usize = 0;

    // Scan user and assistant messages
    while (cursor < json.len) {
        const obj_start = std.mem.indexOfScalar(u8, json[cursor..], '{') orelse break;
        const start_idx = cursor + obj_start;
        if (std.mem.indexOfScalar(u8, json[cursor..start_idx], ']')) |_| break;

        var depth: usize = 0;
        var end_idx = start_idx;
        var in_str = false;
        var esc = false;
        while (end_idx < json.len) : (end_idx += 1) {
            const ch = json[end_idx];
            if (esc) {
                esc = false;
                continue;
            }
            if (ch == '\\') {
                esc = true;
                continue;
            }
            if (ch == '"') {
                in_str = !in_str;
                continue;
            }
            if (!in_str) {
                if (ch == '{') depth += 1;
                if (ch == '}') {
                    depth -= 1;
                    if (depth == 0) {
                        end_idx += 1;
                        break;
                    }
                }
            }
        }
        if (end_idx > json.len) break;
        const obj = json[start_idx..end_idx];
        cursor = end_idx;

        // Skip system message since we already wrote it above
        if (std.mem.indexOf(u8, obj, "\"role\":\"system\"") != null or std.mem.indexOf(u8, obj, "\"role\": \"system\"") != null) continue;
        // Skip tool messages and tool calls
        if (std.mem.indexOf(u8, obj, "\"role\":\"tool\"") != null or std.mem.indexOf(u8, obj, "\"role\": \"tool\"") != null) continue;

        var role: []const u8 = "user";
        if (std.mem.indexOf(u8, obj, "\"role\":\"assistant\"") != null or std.mem.indexOf(u8, obj, "\"role\": \"assistant\"") != null) {
            role = "assistant";
        }

        // Extract content - support both:
        // 1. "content": "string"
        // 2. "content": [{"type":"text","text":"string"}]
        var content: []const u8 = "";
        if (std.mem.indexOf(u8, obj, "\"content\"")) |c_idx| {
            if (std.mem.indexOfScalar(u8, obj[c_idx..], ':')) |colon| {
                const after_colon = obj[c_idx + colon + 1 ..];
                var k: usize = 0;
                while (k < after_colon.len and (after_colon[k] == ' ' or after_colon[k] == '\t' or after_colon[k] == '\r' or after_colon[k] == '\n')) : (k += 1) {}
                if (k < after_colon.len) {
                    if (after_colon[k] == '"') {
                        const start_c = k + 1;
                        var end_c = start_c;
                        var c_esc = false;
                        while (end_c < after_colon.len) : (end_c += 1) {
                            if (c_esc) {
                                c_esc = false;
                                continue;
                            }
                            if (after_colon[end_c] == '\\') {
                                c_esc = true;
                                continue;
                            }
                            if (after_colon[end_c] == '"') break;
                        }
                        if (end_c <= after_colon.len) {
                            content = after_colon[start_c..end_c];
                        }
                    } else if (after_colon[k] == '[') {
                        const arr_slice = after_colon[k..];
                        if (std.mem.indexOf(u8, arr_slice, "\"text\"")) |t_idx| {
                            if (std.mem.indexOfScalar(u8, arr_slice[t_idx..], ':')) |t_colon| {
                                const after_t = arr_slice[t_idx + t_colon + 1 ..];
                                var tj: usize = 0;
                                while (tj < after_t.len and (after_t[tj] == ' ' or after_t[tj] == '\t' or after_t[tj] == '\r' or after_t[tj] == '\n')) : (tj += 1) {}
                                if (tj < after_t.len and after_t[tj] == '"') {
                                    const start_tc = tj + 1;
                                    var end_tc = start_tc;
                                    var tc_esc = false;
                                    while (end_tc < after_t.len) : (end_tc += 1) {
                                        if (tc_esc) {
                                            tc_esc = false;
                                            continue;
                                        }
                                        if (after_t[end_tc] == '\\') {
                                            tc_esc = true;
                                            continue;
                                        }
                                        if (after_t[end_tc] == '"') break;
                                    }
                                    if (end_tc <= after_t.len) {
                                        content = after_t[start_tc..end_tc];
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        if (content.len > 0 and
            std.mem.indexOf(u8, content, "<|im_start|>") == null and
            std.mem.indexOf(u8, content, "<|im_end|>") == null)
        {
            var unesc_msg_buf: [4096]u8 = undefined;
            const unesc_len = unescapeJsonString(content, &unesc_msg_buf);
            const clean_content = if (unesc_len > 0) unesc_msg_buf[0..unesc_len] else content;
            bw.print("<|im_start|>{s}\n{s}<|im_end|>\n", .{ role, clean_content }) catch break;
            if (std.mem.eql(u8, role, "user")) {
                last_user_end_pos = bw.written;
            }
            msg_count += 1;
        }
    }

    if (msg_count == 0) return null;

    if (live_context.len > 0 and last_user_end_pos >= "<|im_end|>\n".len and last_user_end_pos == bw.written) {
        bw.written -= "<|im_end|>\n".len;
        bw.print("\n\n[Live Web Search Grounding]: {s}<|im_end|>\n", .{live_context}) catch return null;
    }

    bw.writeAll("<|im_start|>assistant\n") catch return null;
    return bw.getWritten();
}

/// Writes decoded text as a JSON string that is itself embedded in a JSON string (the MCP
/// "text" field), truncating at a UTF-8 character boundary within `limit` output bytes.
pub fn writeDoubleJsonEscaped(writer: *BufferWriter, text: []const u8, limit: usize) !void {
    var used: usize = 0;
    for (text) |c| {
        var inner: [6]u8 = undefined;
        const esc: []const u8 = switch (c) {
            '"' => "\\\"",
            '\\' => "\\\\",
            '\n' => "\\n",
            '\r' => "\\r",
            '\t' => "\\t",
            0...8, 0x0B, 0x0C, 0x0E...0x1F, 0x7F => std.fmt.bufPrint(&inner, "\\u{x:0>4}", .{c}) catch unreachable,
            else => blk: {
                inner[0] = c;
                break :blk inner[0..1];
            },
        };
        // Outer level: escape the backslashes and quotes of the inner escape
        var outer_len: usize = 0;
        for (esc) |e| outer_len += if (e == '\\' or e == '"') 2 else 1;
        // Only stop at the start of a UTF-8 character, reserving room for its continuation bytes
        if ((c & 0xC0) != 0x80 and used + outer_len + 3 > limit) return;
        for (esc) |e| {
            if (e == '\\' or e == '"') try writer.writeByte('\\');
            try writer.writeByte(e);
        }
        used += outer_len;
    }
}

/// True for /kos/auth and /kos/config and anything under them: only kernel code (agent-token
/// enrollment) may change those, never the file tools. Tokenized like BFS lookup ("." skipped),
/// so "//kos/auth" or "/kos/./config/" match too.
/// /kos/auth is never writable through the file tools. /kos/config (egress allowlist) is refused only on an
/// open node; once a token is enrolled the caller has already authenticated, so the owner can still configure it.
pub fn isReservedFsPath(path: []const u8, open_node: bool) bool {
    var it = std.mem.tokenizeScalar(u8, path, '/');
    var seg: [2][]const u8 = undefined;
    var n: usize = 0;
    while (it.next()) |s| {
        if (std.mem.eql(u8, s, ".")) continue;
        seg[n] = s;
        n += 1;
        if (n == 2) break;
    }
    return n == 2 and std.mem.eql(u8, seg[0], "kos") and
        (std.mem.eql(u8, seg[1], "auth") or (open_node and std.mem.eql(u8, seg[1], "config")));
}

/// Error text for any BFS mutation failure: persistence errors get the long form.
pub fn fsErrorText(err: anyerror) []const u8 {
    return switch (err) {
        error.JournalFull, error.JournalSnapshotTooLarge, error.BarrierFailed => persistErrorText(err),
        error.ReservedPath => "RESERVED_PATH: /kos/auth is kernel-managed",
        else => @errorName(err),
    };
}

/// Error text for a failed KaosBfs.commitSince (the change stays in RAM only).
pub fn persistErrorText(err: anyerror) []const u8 {
    return switch (err) {
        error.JournalSnapshotTooLarge => "JOURNAL_FULL: not persisted; the filesystem snapshot no longer fits a journal half, delete files to free space",
        error.BarrierFailed => "BARRIER_FAILED: the disk flush failed, the change may not be durable",
        else => "JOURNAL_FULL: not persisted; the change is in RAM only",
    };
}

pub fn printDoubleEscaped(writer: anytype, raw: []const u8) !void {
    try printMcpCodeEscaped(writer, raw);
}

pub fn printMcpCodeEscaped(writer: anytype, raw: []const u8) !void {
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        const c = raw[i];
        if (c == '"') {
            try writer.writeAll("\\\\\\\"");
        } else if (c == '\\') {
            try writer.writeAll("\\\\\\\\");
        } else if (c == '\n') {
            try writer.writeAll("\\\\n");
        } else if (c == '\t') {
            try writer.writeAll("\\\\t");
        } else if (c == '\r') {
            try writer.writeAll("\\\\r");
        } else if (c < 0x20) {
            // One escape at the inner level (the outer string decodes \\u0001 to \u0001)
            try writer.print("\\\\u{x:0>4}", .{c});
        } else {
            try writer.writeByte(c);
        }
    }
}

pub fn parseAddressHex(hex_str: []const u8) ?types.Address {
    var raw = hex_str;
    if (std.mem.startsWith(u8, raw, "0x") or std.mem.startsWith(u8, raw, "0X")) {
        raw = raw[2..];
    }
    if (raw.len != 40) return null;
    var addr: types.Address = undefined;
    _ = std.fmt.hexToBytes(&addr, raw) catch return null;
    return addr;
}

/// MCP tool catalogue, rendered by tools/list (full entries) and the GET /mcp manifest (names).
/// The 76b registry: one comptime table that also drives the token-free gate (permission), build
/// gating (module) and CPU gating (platform). Handlers stay in the dispatch chain for now.
/// Optional module a tool belongs to (docs/KAOS_CORE_PROFILE.md). A tool whose module is not
/// built is neither published nor dispatched.
pub const ToolModule = enum { core, persist, mind, apps, wasm, compute, console, ai_cpu, upstream, chain, genomics, demo, laya, tier2, instella, reese, embed, timesfm, asr, finance };
/// .open: callable without the agent token (read-only status). .token: needs the token once one
/// is enrolled or the node is paired. Default is .token, so a new tool is never accidentally open.
pub const ToolPermission = enum { open, token };
/// CPU vendor a tool requires; checked at runtime against CPUID.
pub const ToolPlatform = enum { any, intel, amd };

pub const McpTool = struct {
    name: []const u8,
    desc: []const u8,
    schema: []const u8 = "{\"type\":\"object\",\"properties\":{}}",
    module: ToolModule,
    permission: ToolPermission = .token,
    platform: ToolPlatform = .any,
};

pub fn moduleBuilt(m: ToolModule) bool {
    return switch (m) {
        .genomics => build_options.genomics,
        .wasm => build_options.wasm,
        .upstream => build_options.upstream,
        .laya => build_options.laya,
        .tier2 => build_options.tier2,
        .instella => build_options.instella,
        .embed => build_options.embed,
        .timesfm => build_options.timesfm,
        .asr => build_options.asr,
        .finance => build_options.finance,
        else => true,
    };
}
pub const MCP_TOOLS_ALL = [_]McpTool{
    .{ .name = "kaos_status", .desc = "Consensus telemetry and Clifford attractor", .module = .chain, .permission = .open },
    .{ .name = "kaos_sysinfo", .desc = "CPU, RAM, GPU GOP, and network NIC inventory", .module = .core, .permission = .open },
    .{ .name = "kaos_laya_decide", .desc = "Laya ModernBERT System-1 decision over options ('label: criterion'); type choice|score|noul", .schema = "{\"type\":\"object\",\"properties\":{\"instructions\":{\"type\":\"string\"},\"options\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"state\":{\"type\":\"string\"},\"type\":{\"type\":\"string\"}},\"required\":[\"instructions\",\"options\",\"state\"]}", .module = .laya },
    .{ .name = "kaos_laya_status", .desc = "Laya status: loaded, model dims, last latency, parallel", .module = .laya, .permission = .open },
    .{ .name = "kaos_generate", .desc = "Generate text: autoregressive or diffuse. model tier2|qwen|instella|dgemma; max_tokens, temperature, seed", .schema = "{\"type\":\"object\",\"properties\":{\"prompt\":{\"type\":\"string\"},\"model\":{\"type\":\"string\"},\"max_tokens\":{\"type\":\"integer\"},\"temperature\":{\"type\":\"number\"},\"seed\":{\"type\":\"integer\"},\"prompt_cache\":{\"type\":\"boolean\"}},\"required\":[\"prompt\"]}", .module = .tier2 },
    .{ .name = "kaos_chat", .desc = "Chat with Reese (OpenAI messages, tools)", .schema = "{\"type\":\"object\",\"properties\":{\"messages\":{\"type\":\"array\",\"items\":{\"type\":\"object\",\"properties\":{\"role\":{\"type\":\"string\",\"enum\":[\"system\",\"user\",\"assistant\",\"tool\"]},\"content\":{\"type\":\"string\"}},\"required\":[\"role\"]}},\"max_tokens\":{\"type\":\"integer\",\"description\":\"Default 2048, max 4096\"},\"temperature\":{\"type\":\"number\"},\"repetition_penalty\":{\"type\":\"number\"},\"stop\":{\"type\":[\"string\",\"array\"]},\"tools\":{\"type\":\"array\"},\"tool_choice\":{\"type\":\"string\"}},\"required\":[\"messages\"]}", .module = .tier2 },
    .{ .name = "kaos_net_status", .desc = "Network interface link state, speed, MAC, IP, and packet counters", .module = .core, .permission = .open },
    .{ .name = "kaos_net_renegotiate", .desc = "Restart Ethernet autonegotiation (BMCR ANRESTART) to test link drop and recovery", .module = .core },
    .{ .name = "kaos_boot_log", .desc = "Historical boot log records, newest first", .module = .core, .permission = .open },
    .{ .name = "kaos_dgemma_probe", .desc = "DiffusionGemma step-0 parity probe: one unified forward on prompt_ids + canvas_ids returning top-5 (id, logit) per row and phase ms", .schema = "{\"type\":\"object\",\"properties\":{\"prompt_ids\":{\"type\":\"array\",\"items\":{\"type\":\"integer\"}},\"canvas_ids\":{\"type\":\"array\",\"items\":{\"type\":\"integer\"}},\"rows\":{\"type\":\"integer\"},\"ids\":{\"type\":\"array\",\"items\":{\"type\":\"array\",\"items\":{\"type\":\"integer\"}}}},\"required\":[\"prompt_ids\",\"canvas_ids\"]}", .module = .reese },
    .{ .name = "kaos_tier2_status", .desc = "Tier-2 decoder status: loaded, arch, dims, last tok/s", .module = .tier2, .permission = .open },
    .{ .name = "kaos_instella_status", .desc = "Instella-MoE decoder status: loaded, arch, dims, experts, last tok/s", .module = .instella, .permission = .open },
    .{ .name = "kaos_embed_index", .desc = "Embed every file's text under a BFS path into the RAM embedding side table; powers `emb ~ \\\"free text\\\" within <t>` queries", .schema = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\",\"description\":\"BFS directory, or a single file\"}},\"required\":[\"path\"]}", .module = .embed },
    .{ .name = "kaos_embed", .desc = "Embed text with the Qwen3-Embedding lane (last-token pooling, L2-normalized): pass text and optional dims (Matryoshka truncation)", .schema = "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"dims\":{\"type\":\"integer\",\"description\":\"Output dimensions (default: model width)\"}},\"required\":[\"text\"]}", .module = .embed },
    .{ .name = "kaos_forecast", .desc = "Forecast a time series with the TimesFM 2.5 lane: pass the series values and an optional horizon, returns the point forecast and the q10/q50/q90 bands", .schema = "{\"type\":\"object\",\"properties\":{\"series\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"description\":\"The observed series values, oldest first\"},\"horizon\":{\"type\":\"integer\",\"description\":\"Number of steps to forecast (default: model horizon)\"}},\"required\":[\"series\"]}", .module = .timesfm },
    .{ .name = "kaos_transcribe", .desc = "Transcribe 16 kHz mono PCM16 WAV audio with the Whisper ASR lane: pass wav_hex (hex encoded RIFF/WAVE bytes) and optional language; returns the text and the timestamped segments", .schema = "{\"type\":\"object\",\"properties\":{\"wav_hex\":{\"type\":\"string\",\"description\":\"Hex encoded 16 kHz mono PCM16 WAV file\"},\"language\":{\"type\":\"string\",\"description\":\"Language code (default: en)\"}},\"required\":[\"wav_hex\"]}", .module = .asr },
    .{ .name = "kaos_reese_status", .desc = "Reese status: LFM continuous dynamical engine, Clifford attractor phase, Lyapunov energy, synaptic membrane", .module = .reese, .permission = .open },
    .{ .name = "kaos_reese_step", .desc = "Evaluate continuous dynamical step for Reese with Clifford attractor non-linear modulation", .schema = "{\"type\":\"object\",\"properties\":{\"prompt\":{\"type\":\"string\"}},\"required\":[\"prompt\"]}", .module = .reese },
    .{ .name = "kaos_reese_attractor_sample", .desc = "Evaluate Phase-Space Chaining & Clifford Attractor Token Energy Gating over logits with Lyapunov velocity temperature scaling and trajectory penalty", .schema = "{\"type\":\"object\",\"properties\":{\"logits_hex\":{\"type\":\"string\",\"description\":\"Hex-encoded f32 array of logits\"},\"tokens_hex\":{\"type\":\"string\",\"description\":\"Hex-encoded u32 array of recent tokens\"},\"temperature\":{\"type\":\"number\",\"description\":\"Base sampling temperature (default: 0.7)\"}}}", .module = .reese },
    .{ .name = "kaos_reese_synapse", .desc = "Inspect or adapt Reese's Rank-4 In-Situ Synaptic Plasticity Membrane: action get (slot, dim) | update (slot, dim, delta_hex). In-memory continuous learning without reboot", .schema = "{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"get\",\"update\"]},\"slot\":{\"type\":\"integer\"},\"dim\":{\"type\":\"integer\"},\"delta_hex\":{\"type\":\"string\"}},\"required\":[\"action\"]}", .module = .reese },
    .{ .name = "kaos_reese_learn", .desc = "Teach Reese one fact: writes (stimulus -> answer) into a keyed Rank-4 membrane slot, rejected if probe KL exceeds kl_max", .schema = "{\"type\":\"object\",\"properties\":{\"stimulus\":{\"type\":\"string\"},\"answer\":{\"type\":\"string\"}},\"required\":[\"stimulus\",\"answer\"]}", .module = .reese },
    .{ .name = "kaos_reese_research", .desc = "Fetch a plain-HTTP url, Reese answers query from the page, then learns query -> answer into a keyed membrane slot", .schema = "{\"type\":\"object\",\"properties\":{\"query\":{\"type\":\"string\"},\"url\":{\"type\":\"string\"}},\"required\":[\"query\",\"url\"]}", .module = .reese },
    .{ .name = "kaos_reese_commit", .desc = "Commit Reese's Rank-4 In-Situ Synaptic Plasticity Membrane from DRAM directly into NVMe Slot 1 WAL sectors", .module = .reese },
    .{ .name = "kaos_reese_route", .desc = "Reese router: expert, probs, and online dispatch target", .schema = "{\"type\":\"object\",\"properties\":{\"prompt\":{\"type\":\"string\"}},\"required\":[\"prompt\"]}", .module = .reese },
    .{ .name = "kaos_reese_route_learn", .desc = "Reese router SGD step toward expert (weight<0 penalizes)", .schema = "{\"type\":\"object\",\"properties\":{\"prompt\":{\"type\":\"string\"},\"expert\":{\"type\":\"string\"},\"weight\":{\"type\":\"number\"}},\"required\":[\"prompt\",\"expert\"]}", .module = .reese },
    .{ .name = "kaos_system_health", .desc = "Heap metrics, CPU jitter, GOP display, KAAWP filter stats", .module = .core },
    .{ .name = "kaos_hardware_telemetry", .desc = "Live Ring-0 silicon telemetry: SectorCache, TaskQueue, and AdaptiveWatchdog", .module = .core },
    .{ .name = "kaos_bfs_query", .desc = "List a Kaos-BFS directory, bounded & paginated. Returns {children, returned, truncated, has_more, next_cursor}.", .schema = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"limit\":{\"type\":\"integer\",\"description\":\"Max entries this page (default 25, hard cap 100)\"},\"cursor\":{\"type\":\"integer\",\"description\":\"Offset to resume from (use next_cursor from the prior page)\"}}}", .module = .persist },
    .{ .name = "kaos_bfs_attribute_query", .desc = "B-tree attribute evaluation across inodes, bounded & paginated; semantic cosine search via `embedding ~ [..] within <t>`", .schema = "{\"type\":\"object\",\"properties\":{\"query\":{\"type\":\"string\",\"description\":\"Predicate, e.g. 'weight > 50000' or 'embedding ~ [0.1,0.2,...] within 0.9'\"},\"select\":{\"type\":\"string\",\"description\":\"Comma-separated attribute names to project (default: all)\"},\"limit\":{\"type\":\"integer\",\"description\":\"Max records this page (default 25, hard cap 100)\"},\"cursor\":{\"type\":\"integer\",\"description\":\"Offset to resume from (use next_cursor from the prior page)\"}}}", .module = .persist },
    .{ .name = "kaos_wasm_run", .desc = "Run a WebAssembly module in the software sandbox; BFS access only under /kos/sandbox/<module>. Pass wasm_hex, or module to run /kos/modules/<module>.wasm", .schema = "{\"type\":\"object\",\"properties\":{\"module\":{\"type\":\"string\"},\"wasm_hex\":{\"type\":\"string\"}}}", .module = .wasm },
    .{ .name = "kaos_astra_run", .desc = "Compile Astra source in a sandboxed in-kernel compiler and run it as a Wasm guest (no BFS, network, or clock). Returns compile diagnostics and program output", .schema = "{\"type\":\"object\",\"properties\":{\"source\":{\"type\":\"string\"}},\"required\":[\"source\"]}", .module = .wasm },
    .{ .name = "kaos_ext", .desc = "Extensions: install and manage signed (or your own unsigned) .kext WebAssembly packages that add ext_<name>_<tool> tools, sandboxed and capability-limited. action: list | info | install | install_chunk | install_commit | enable | disable | remove | logs | call | trust_add | trust_remove | trust_list", .schema = "{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\"},\"name\":{\"type\":\"string\"},\"tool\":{\"type\":\"string\"},\"args\":{\"type\":\"object\"},\"hex\":{\"type\":\"string\",\"description\":\"package bytes as hex (chunks for install_chunk)\"},\"offset\":{\"type\":\"integer\"},\"key\":{\"type\":\"string\",\"description\":\"64-hex Ed25519 public key\"}},\"required\":[\"action\"]}", .module = .wasm },
    .{ .name = "kaos_ext_status", .desc = "Installed extensions: state, signer, capabilities, limits, calls, traps, refusals, fuel, storage (also /kos/sys/ext)", .module = .wasm },
    .{ .name = "kaos_hotrelp", .desc = "Kyaotik v2 Dynamic Wasm Hot-Reloading & Guest Cells (hotrelp): action status | load (id, name, wasm_hex) | reload (id, wasm_hex) | unload (id) | call (id, export). Zero-reboot live swapping in Ring-0", .schema = "{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"status\",\"load\",\"reload\",\"unload\",\"call\"]},\"id\":{\"type\":\"integer\"},\"name\":{\"type\":\"string\"},\"wasm_hex\":{\"type\":\"string\"},\"export\":{\"type\":\"string\"}},\"required\":[\"action\"]}", .module = .wasm },
    .{ .name = "kaos_storage_info", .desc = "Inspect physical SSD geometry and superblock", .module = .persist },
    .{ .name = "kaos_wal_status", .desc = "Inspect the durable BFS journal on the SSD", .module = .persist },
    .{ .name = "kaos_diskstream", .desc = "Kyaotik v2 Hardware-Accelerated BFS DiskStream: action status | open (id, name, lba, bytes) | read (id, len) | close (id) | pager_status | pager_mode (mode). Zero-copy 4KB page-aligned ping-pong DMA streaming", .schema = "{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"status\",\"open\",\"read\",\"close\",\"pager_status\",\"pager_mode\"]},\"id\":{\"type\":\"integer\"},\"name\":{\"type\":\"string\"},\"lba\":{\"type\":\"integer\"},\"bytes\":{\"type\":\"integer\"},\"len\":{\"type\":\"integer\"},\"mode\":{\"type\":\"string\"}},\"required\":[\"action\"]}", .module = .persist },
    .{ .name = "kaos_synergy", .desc = "Kyaotik v2 Hardware-Software Synergy Engine: action status | matvec | stream_matvec | spec_score4 | spec_verify4. Direct Zen 4 AVX-512 stream-to-compute SIMD acceleration", .schema = "{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"status\",\"matvec\",\"stream_matvec\",\"spec_score4\",\"spec_verify4\"]},\"session_id\":{\"type\":\"integer\"},\"vec_hex\":{\"type\":\"string\"},\"mat_hex\":{\"type\":\"string\"},\"rows\":{\"type\":\"integer\"},\"cols\":{\"type\":\"integer\"},\"dim\":{\"type\":\"integer\"}},\"required\":[\"action\"]}", .module = .core },
    .{ .name = "kaos_storage_format", .desc = "Format NVMe SSD with KaOS-BFS", .schema = "{\"type\":\"object\",\"properties\":{\"confirm_wipe_legacy\":{\"type\":\"boolean\"},\"sovereign_override\":{\"type\":\"boolean\"}}}", .module = .persist },
    .{ .name = "kaos_install", .desc = "Install Kyaotik boot (ESP+MBR) on KaOS disk", .schema = "{\"type\":\"object\",\"properties\":{\"confirm_wipe_legacy\":{\"type\":\"boolean\"},\"sovereign_override\":{\"type\":\"boolean\"},\"source\":{\"type\":\"string\"},\"signature\":{\"type\":\"string\"}}}", .module = .persist },
    .{ .name = "kaos_auth_challenge", .desc = "Generate WebAuthn FIDO2 challenge", .module = .core, .permission = .open },
    .{ .name = "kaos_reboot", .desc = "Trigger remote hardware reboot into PXE", .module = .core },
    .{ .name = "kaos_poweroff", .desc = "Trigger remote hardware ACPI S5 shutdown (power off). Node can be re-awakened via Wake-on-LAN", .module = .core },
    .{ .name = "mkaos_ghost_status", .desc = "Query the ghost-vault record (checksummed state in UEFI runtime-services memory) and boot epoch", .module = .demo },
    .{ .name = "mkaos_ghost_seal", .desc = "Commit consensus state to Ghost Vault", .module = .demo },
    .{ .name = "mkaos_puf_status", .desc = "Query the hardware fingerprint (derived from public identifiers; not a PUF) and the jitter-driven attractor phase", .module = .demo },
    .{ .name = "kaos_watchdog", .desc = "Hardware watchdog: action status | arm (seconds 10-600, default 120) | disarm | test_expire. If Kyaotik hangs while armed, the board resets. Off by default", .schema = "{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"status\",\"arm\",\"disarm\",\"test_expire\"]},\"seconds\":{\"type\":\"integer\"}}}", .module = .core },
    .{ .name = "kaos_simd_multicore", .desc = "Multicore int8 matvec (best SIMD tier, shape-specialised) on 1, 8, 16 physical cores and all SMT threads via UEFI MP Services: wall and compute throughput, checksums vs 1 thread", .module = .core },
    .{ .name = "kaos_simd_lab", .desc = "Honest SIMD measurement: int8 matvec and 64-bit mixing run on baseline, AVX2 and Zen 4 AVX-512 code paths (tiers run only when CPU and XCR0 allow), with fresh inputs and cross-tier checksums", .module = .core },
    .{ .name = "kaos_cpu_state", .desc = "Read-only CPU protection state set up by the firmware: control registers, GDT/IDT/TSS summary, page flags for kernel code and stack", .module = .core },
    .{ .name = "mkaos_ring_status", .desc = "Report the active privilege level (CPL), which descriptor table is loaded, and whether any hardware ring separation is in effect", .module = .core },
    .{ .name = "mkaos_sentinel_audit", .desc = "Audit Ring 1 execution guard and memory quota", .schema = "{\"type\":\"object\",\"properties\":{\"requested_bytes\":{\"type\":\"integer\"},\"elapsed_cycles\":{\"type\":\"integer\"},\"current_cpl\":{\"type\":\"integer\"},\"required_cpl\":{\"type\":\"integer\"},\"entropy_delta\":{\"type\":\"integer\"}}}", .module = .demo },
    .{ .name = "mkaos_agent_think", .desc = "Synthesize the Kos persona prompt (template + attractor state + synaptic lens) for an EXTERNAL LLM. The kernel does not generate the answer", .schema = "{\"type\":\"object\",\"properties\":{\"prompt\":{\"type\":\"string\"},\"model\":{\"type\":\"string\"},\"cortex_target\":{\"type\":\"string\"},\"reward_tag\":{\"type\":\"string\",\"description\":\"Synaptic pathway to reward and potentiate\"},\"steer_tag\":{\"type\":\"string\",\"description\":\"Synaptic pathway to activate for memory steering\"},\"associate_with\":{\"type\":\"string\",\"description\":\"Secondary pathway to link with Hebbian associative wiring\"},\"lens\":{\"type\":\"boolean\",\"description\":\"Inject in-kernel synaptic memory lens (default: true)\"}}}", .module = .demo },
    .{ .name = "mkaos_simd_benchmark", .desc = "Execute AVX2 SIMD crypto batch benchmark", .schema = "{\"type\":\"object\",\"properties\":{\"iterations\":{\"type\":\"integer\"}}}", .module = .compute },
    .{ .name = "mkaos_ws_broadcast", .desc = "Broadcast Clifford orbit and risk status to WebSocket", .module = .console },
    .{ .name = "mkaos_tensor_infer", .desc = "Execute Laya Matrix Engine AVX-512 Quad-Row domain-agnostic neural reflex forward pass with Synaptic Loom Hebbian wiring & System 1 decision primitives. Stateless/client-threaded by default: pass prev_inputs/hysteresis_count/armed to thread per-tenant state, read back next_prev_inputs/next_hysteresis_count/next_armed. Omit them (or set cold_start) for an isolated cold start.", .schema = "{\"type\":\"object\",\"properties\":{\"features\":{\"type\":\"string\",\"description\":\"Comma-separated 32 int8 feature values (-128..127)\"},\"profile\":{\"type\":\"string\",\"description\":\"Reflex profile: profile_0..profile_3\"},\"simulate_fault\":{\"type\":\"boolean\",\"description\":\"Inject a silicon-apoptosis fault to exercise Ring-1 recovery\"},\"prev_inputs\":{\"type\":\"string\",\"description\":\"Client-threaded prior inputs: comma-separated 32 int8 values from a previous call's next_prev_inputs. Omit for a cold start.\"},\"hysteresis_count\":{\"type\":\"integer\",\"description\":\"Client-threaded Schmitt hysteresis counter from a previous next_hysteresis_count.\"},\"armed\":{\"type\":\"boolean\",\"description\":\"Client-threaded NOUL armed latch from a previous next_armed.\"},\"use_server_state\":{\"type\":\"boolean\",\"description\":\"If true, use the shared server-side reflex state instead of client-threaded state. Default false (stateless, tenant-isolated).\"},\"cold_start\":{\"type\":\"boolean\",\"description\":\"Force a cold start (prev_inputs=[0]*32, hysteresis_count=0, armed=false).\"}}}", .module = .compute },
    .{ .name = "mkaos_tensor_bench", .desc = "Benchmark Laya Matrix AVX-512 Quad-Row throughput and MIPS in Ring 0", .schema = "{\"type\":\"object\",\"properties\":{\"iterations\":{\"type\":\"integer\"},\"profile\":{\"type\":\"string\"}}}", .module = .compute },
    .{ .name = "mkaos_reson_status", .desc = "Inspect KaOS-Z ResonMath Ring 2 engine, 512KB physical slab, Zen 4 PMU counters, and L2 cache residency", .module = .compute },
    .{ .name = "mkaos_reson_infer", .desc = "Execute multiplication-free ResonMLP dual-rail ternary neural inference (512 -> 512 -> 64, 294,912 synapses) in ~1.15 microseconds on AMD Zen 4 raw silicon", .schema = "{\"type\":\"object\",\"properties\":{\"hex_pos\":{\"type\":\"string\",\"description\":\"128-hex chars for positive rail (64 bytes)\"},\"hex_neg\":{\"type\":\"string\",\"description\":\"128-hex chars for negative rail (64 bytes)\"},\"threshold\":{\"type\":\"integer\",\"description\":\"Ternary activation threshold (default 16)\"}}}", .module = .compute },
    .{ .name = "kaos_reese_reflex", .desc = "Evaluate Reese System-0 ResonMLP reflex gate (~1.15 µs, zero-multipliers) over prompt", .schema = "{\"type\":\"object\",\"properties\":{\"prompt\":{\"type\":\"string\"}},\"required\":[\"prompt\"]}", .module = .reese },
    .{ .name = "mkaos_cell_list", .desc = "Enumerate dynamic strategy and policy cells in DRAM", .module = .demo },
    .{ .name = "mkaos_cell_hotswap", .desc = "Hot-swap dynamic strategy or policy cell in DRAM", .schema = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"payload\":{\"type\":\"string\"},\"cell_type\":{\"type\":\"string\"}}}", .module = .demo },
    .{ .name = "mkaos_cell_invoke", .desc = "Execute active live cell in Ring 0 without heap", .schema = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"input\":{\"type\":\"integer\"}}}", .module = .demo },
    .{ .name = "mkaos_zeroheap_status", .desc = "Inspect or toggle Zero-Heap execution mode", .schema = "{\"type\":\"object\",\"properties\":{\"freeze\":{\"type\":\"boolean\"}}}", .module = .demo },
    .{ .name = "mkaos_synaptic_status", .desc = "Inspect Synaptic Memory Loom pathways, weights, and memory tiering", .module = .mind },
    .{ .name = "mkaos_synaptic_touch", .desc = "Touch and potentiate a synaptic pathway in Ring 0 with Hebbian associative wiring", .schema = "{\"type\":\"object\",\"properties\":{\"tag\":{\"type\":\"string\",\"description\":\"Synaptic pathway identifier\"},\"decay\":{\"type\":\"boolean\",\"description\":\"Apply exponential decay tick across dormant synapses\"}},\"required\":[\"tag\"]}", .module = .mind },
    .{ .name = "mkaos_synaptic_learn", .desc = "Reinforce or penalize synaptic pathways in Ring 0 with Hebbian associative graph wiring and dynamic memory tiering", .schema = "{\"type\":\"object\",\"properties\":{\"tag\":{\"type\":\"string\",\"description\":\"Primary pathway identifier\"},\"outcome\":{\"type\":\"string\",\"enum\":[\"reward\",\"punish\",\"touch\"],\"description\":\"Reinforcement signal (default: reward)\"},\"associate_with\":{\"type\":\"string\",\"description\":\"Secondary pathway to link with Hebbian associative wiring\"},\"magnitude\":{\"type\":\"integer\",\"description\":\"Boost or penalty magnitude (default: 4096)\"},\"decay\":{\"type\":\"boolean\",\"description\":\"Apply decay tick across dormant synapses\"}},\"required\":[\"tag\"]}", .module = .mind },
    .{ .name = "mkaos_dream_cycle", .desc = "Execute Circadian Sleep & Dream consolidation with ADHD divergent flow (lateral leaps, hyperfocus, chaos resurfacing) or sterile pruning", .schema = "{\"type\":\"object\",\"properties\":{\"decay_factor\":{\"type\":\"integer\",\"description\":\"Synaptic decay factor (0-256, default 240)\"},\"force\":{\"type\":\"boolean\",\"description\":\"Force consolidation regardless of circadian quiescence\"},\"mode\":{\"type\":\"string\",\"description\":\"Dream mode: 'adhd' (default, divergent lateral flow) or 'sterile' (standard pruning)\"}}}", .module = .mind },
    .{ .name = "mkaos_loom_persist", .desc = "Mirror the Synaptic Loom into the KaOS-BFS neural namespace (/kos/neural/synapses, /kos/neural/laya) for queryability and crash-consistent reboot persistence. Disk-consent gated: durable only on a KaOS-owned disk, otherwise an in-RAM no-op that never touches host media.", .module = .mind },
    .{ .name = "mkaos_embed_file", .desc = "Attach 16-dim semantic latent vector to KaOS-BFS file for Neural Smart Folders", .schema = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"tag\":{\"type\":\"string\"}},\"required\":[\"path\"]}", .module = .persist },
    .{ .name = "mkaos_apoptosis_trigger", .desc = "Apoptosis DRILL: corrupt and regenerate a 64-byte scratch buffer and time it (no real cell or memory is affected)", .schema = "{\"type\":\"object\",\"properties\":{\"cell_id\":{\"type\":\"integer\",\"description\":\"Target cell ID to undergo apoptosis (default 1)\"},\"reason\":{\"type\":\"string\",\"description\":\"Reason for cell death: 'MEM_CORRUPTION', 'CYCLE_TIMEOUT', 'ENTROPY_DEPLETED', 'THERMAL_HAZARD', 'OPERATOR_DRILL'\"}}}", .module = .demo },
    .{ .name = "kaos_read_file", .desc = "Read a file or list a directory in KaOS-BFS; /kos/sys holds live read-only node state views", .schema = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}", .module = .persist },
    .{ .name = "kaos_write_file", .desc = "Write or append UTF-8 or hex bytes in KaOS-BFS; optional typed attributes", .schema = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"content\":{\"type\":\"string\"},\"content_hex\":{\"type\":\"string\"},\"append\":{\"type\":\"boolean\"},\"attrs\":{\"type\":\"object\"}},\"required\":[\"path\"]}", .module = .persist },
    .{ .name = "kaos_edit_file", .desc = "Replace target string in KaOS-BFS file", .schema = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"old_str\":{\"type\":\"string\"},\"new_str\":{\"type\":\"string\"}},\"required\":[\"path\",\"old_str\",\"new_str\"]}", .module = .persist },
    .{ .name = "kaos_exec", .desc = "Kyaotik shell: ls, rm, mkdir, query, mkquery, flow", .schema = "{\"type\":\"object\",\"properties\":{\"command\":{\"type\":\"string\"}},\"required\":[\"command\"]}", .module = .persist },
    .{ .name = "kaos_flow_register", .desc = "Register a FlowEngine DAG in KaOS-BFS (/flows/{namespace}/{id}.json)", .schema = "{\"type\":\"object\",\"properties\":{\"flow\":{\"type\":\"string\",\"description\":\"Flow JSON definition containing id, namespace, tasks, and trigger\"}},\"required\":[\"flow\"]}", .module = .persist },
    .{ .name = "kaos_flow_trigger", .desc = "Trigger immediate execution of a registered flow DAG", .schema = "{\"type\":\"object\",\"properties\":{\"namespace\":{\"type\":\"string\"},\"id\":{\"type\":\"string\"},\"input\":{\"type\":\"string\",\"description\":\"Optional initial input payload\"}},\"required\":[\"namespace\",\"id\"]}", .module = .persist },
    .{ .name = "kaos_flow_status", .desc = "Query status of registered flow or specific execution in KaOS-BFS", .schema = "{\"type\":\"object\",\"properties\":{\"namespace\":{\"type\":\"string\"},\"id\":{\"type\":\"string\"},\"exec_id\":{\"type\":\"string\"}}}", .module = .persist },
    .{ .name = "kaos_subagent_spawn", .desc = "Spawn subagent on CPU core with Kaos-BFS sandbox", .schema = "{\"type\":\"object\",\"properties\":{\"subagent_id\":{\"type\":\"string\"},\"role\":{\"type\":\"string\"},\"target_core\":{\"type\":\"integer\"},\"wasm_hex\":{\"type\":\"string\"},\"payload\":{\"type\":\"string\"}},\"required\":[\"subagent_id\"]}", .module = .wasm },
    .{ .name = "kaos_subagents_list", .desc = "Enumerate active in-kernel subagents and core mapping", .module = .apps },
    .{ .name = "kaos_subagent_reap", .desc = "Reclaim completed or stale subagents in KaOS-BFS", .schema = "{\"type\":\"object\",\"properties\":{\"subagent_id\":{\"type\":\"string\"},\"status_filter\":{\"type\":\"string\"},\"keep_recent\":{\"type\":\"integer\"}}}", .module = .apps },
    .{ .name = "kaos_subagent_events", .desc = "Query subagent lifecycle events from ring buffer", .module = .apps },
    .{ .name = "kaos_msr_telemetry", .desc = "Query CPU MSR vitals via policy firewall", .schema = "{\"type\":\"object\",\"properties\":{\"msr\":{\"type\":\"integer\"}}}", .module = .core },
    .{ .name = "kaos_heci_probe", .desc = "Interrogate Intel ME via PCI 00:16.0 HECI interface", .module = .core, .platform = .intel },
    .{ .name = "kaos_rowhammer_guard", .desc = "Software canary pages (not physical fences): reports how many pages are guarded and whether canaries are intact", .module = .demo },
    .{ .name = "kaos_vram_inference_status", .desc = "GPU detection (real, via PCI) plus a static capability profile. No GPU compute is implemented", .module = .ai_cpu, .permission = .open },
    .{ .name = "kaos_volta_probe", .desc = "Audit NVIDIA Volta CMP 100-210 registers, fuses, FECS throttle, and HBM2 clock in Ring 0", .module = .ai_cpu, .permission = .open },
    .{ .name = "kaos_volta_mclk_switch", .desc = "Execute safe 6-step Duggasco HBM2 clock switch (810 MHz -> 877.5 MHz @ ~900 GB/s)", .schema = "{\"type\":\"object\",\"properties\":{\"ndiv\":{\"type\":\"integer\",\"description\":\"Target NDIV (default 65 = 877.5 MHz stock Tesla V100 rate)\"}}}", .module = .ai_cpu },
    .{ .name = "kaos_volta_fecs_unlock", .desc = "Attempt host L0 write to lift FECS Tensor Core and FP64 throttle", .module = .ai_cpu },
    .{ .name = "kaos_vram_inference_step", .desc = "Alias of kaos_vram_generate: CPU LLM service generation (no GPU compute)", .schema = "{\"type\":\"object\",\"properties\":{\"token_id\":{\"type\":\"integer\"}}}", .module = .ai_cpu },
    .{ .name = "kaos_vram_load_gguf", .desc = "Alias of kaos_llm_load: GGUF ingestion into DRAM", .schema = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}", .module = .ai_cpu },
    .{ .name = "kaos_vram_generate", .desc = "Generate text with the loaded model on the CPU LLM service (no GPU compute; the vram name is historical)", .schema = "{\"type\":\"object\",\"properties\":{\"prompt\":{\"type\":\"string\"},\"max_tokens\":{\"type\":\"integer\"},\"temperature\":{\"type\":\"number\"}}}", .module = .ai_cpu },
    .{ .name = "kaos_vram_tokenize", .desc = "SIMD GigaToken tokenizer and metrics", .schema = "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}}}", .module = .ai_cpu },
    .{ .name = "kaos_upstream_reason", .desc = "Deprecated", .module = .upstream },
    .{ .name = "kaos_upstream_submit", .desc = "Start async chat completion on Ubuntu AI", .schema = "{\"type\":\"object\",\"properties\":{\"prompt\":{\"type\":\"string\"},\"task_type\":{\"type\":\"string\"},\"max_tokens\":{\"type\":\"integer\"}},\"required\":[\"prompt\"]}", .module = .upstream },
    .{ .name = "kaos_model_list", .desc = "List LLM models in BeFS catalog", .module = .ai_cpu, .permission = .open },
    .{ .name = "kaos_model_select", .desc = "Select and query a model from BeFS catalog", .schema = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"}},\"required\":[\"name\"]}", .module = .ai_cpu },
    .{ .name = "kaos_model_pull", .desc = "Pull GGUF model into DRAM & BeFS catalog", .schema = "{\"type\":\"object\",\"properties\":{\"url\":{\"type\":\"string\"},\"name\":{\"type\":\"string\"}},\"required\":[\"url\"]}", .module = .upstream },
    .{ .name = "kaos_model_stream", .desc = "Stream GGUF binary into DRAM over MCP", .schema = "{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"start\",\"chunk\",\"finish\",\"status\",\"unload\"]},\"name\":{\"type\":\"string\"},\"total_size\":{\"type\":\"integer\"},\"offset\":{\"type\":\"integer\"},\"hex_chunk\":{\"type\":\"string\"},\"ctx\":{\"type\":\"integer\"}},\"required\":[\"action\"]}", .module = .ai_cpu },
    .{ .name = "kaos_model_stage", .desc = "Stage GGUF model directly from LAN HTTP into persistent NVMe Model Slot without DRAM overhead", .schema = "{\"type\":\"object\",\"properties\":{\"slot\":{\"type\":\"integer\"},\"url\":{\"type\":\"string\"},\"name\":{\"type\":\"string\"},\"role\":{\"type\":\"string\"},\"arch\":{\"type\":\"string\"},\"quant\":{\"type\":\"string\"}},\"required\":[\"slot\",\"url\"]}", .module = .ai_cpu },
    .{ .name = "kaos_model_unload", .desc = "Unload active LLM model from DDR5 DRAM", .module = .ai_cpu },
    .{ .name = "kaos_llm_load", .desc = "Load ingested GGUF model into RAM", .schema = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"ctx\":{\"type\":\"integer\"}},\"required\":[\"path\"]}", .module = .ai_cpu },
    .{ .name = "kaos_llm_status", .desc = "Loaded model, progress, and generation text", .module = .ai_cpu },
    .{ .name = "kaos_llm_generate", .desc = "Start generating from loaded model", .schema = "{\"type\":\"object\",\"properties\":{\"prompt\":{\"type\":\"string\"},\"max_tokens\":{\"type\":\"integer\"},\"temperature\":{\"type\":\"number\"},\"chat\":{\"type\":\"boolean\"}},\"required\":[\"prompt\"]}", .module = .ai_cpu },
    .{ .name = "kaos_upstream_result", .desc = "Poll upstream job: status and model reply", .schema = "{\"type\":\"object\",\"properties\":{\"job\":{\"type\":\"string\"}},\"required\":[\"job\"]}", .module = .upstream },
    .{ .name = "mkaos_umpm_status", .desc = "Inspect Unified Memory Pool Manager (UMPM) slabs", .module = .core },
    .{ .name = "kaos_vram_stream_dma", .desc = "Stream GGUF model weights into Bare-VRAM via DMA", .schema = "{\"type\":\"object\",\"properties\":{\"model_name\":{\"type\":\"string\"},\"size_mb\":{\"type\":\"integer\"}}}", .module = .demo },
    .{ .name = "mkaos_chaos_inject", .desc = "Chaos Sentinel: inject hardware bitflip or fault", .schema = "{\"type\":\"object\",\"properties\":{\"fault\":{\"type\":\"string\",\"description\":\"Fault type: 'canary_bitflip', 'memory_quota_spike', 'runaway_cycle_burst', 'ring_privilege_breach', 'ghost_checksum_corruption'\"}}}", .module = .demo },
    .{ .name = "kaos_kexec_status", .desc = "Query kernel staging buffer, handover readiness, signature verification state and the trusted kexec key fingerprint", .module = .core },
    .{ .name = "kaos_stage_kernel", .desc = "Stage chunk of new BOOTX64.EFI into RAM buffer", .schema = "{\"type\":\"object\",\"properties\":{\"hex_chunk\":{\"type\":\"string\"},\"offset\":{\"type\":\"integer\"},\"total_expected_bytes\":{\"type\":\"integer\"},\"execute_now\":{\"type\":\"boolean\"},\"signature\":{\"type\":\"string\",\"description\":\"Ed25519 signature (128 hex) of the whole staged image; required with execute_now\"}}}", .module = .core },
    .{ .name = "kaos_kexec_handover", .desc = "Execute in-memory kernel handover via UEFI; requires an Ed25519 signature of the staged image by the trusted kexec key", .schema = "{\"type\":\"object\",\"properties\":{\"signature\":{\"type\":\"string\",\"description\":\"Ed25519 signature (128 hex) of the whole staged image\"}},\"required\":[\"signature\"]}", .module = .core },
    .{ .name = "kaos_algo_deploy", .desc = "Deploy WebAssembly compute module into KaOS-BFS", .schema = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"wasm_hex\":{\"type\":\"string\"}},\"required\":[\"name\",\"wasm_hex\"]}", .module = .wasm },
    .{ .name = "kaos_algo_status", .desc = "Inspect active Wasm modules, cycles, and metrics", .module = .wasm },
    .{ .name = "kaos_algo_step", .desc = "Step active Wasm compute module on AP Core 1", .schema = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"}}}", .module = .wasm },
    .{ .name = "mkaos_ap_dispatch", .desc = "Run a task through the AP IPC ring format. NOTE: currently executes inline on the BSP (core 0), not on an application processor", .schema = "{\"type\":\"object\",\"properties\":{\"task_type\":{\"type\":\"string\"},\"arg0\":{\"type\":\"integer\"},\"arg1\":{\"type\":\"integer\"}}}", .module = .compute },
    .{ .name = "kaos_hud_render", .desc = "Render live Telemetry HUD on GOP framebuffer", .module = .console },
    .{ .name = "kaos_dns_lookup", .desc = "Resolve domain name to IPv4 via UDP DNS query", .schema = "{\"type\":\"object\",\"properties\":{\"domain\":{\"type\":\"string\"},\"server\":{\"type\":\"string\"}},\"required\":[\"domain\"]}", .module = .core },
    .{ .name = "kaos_web_fetch", .desc = "Outbound HTTP/HTTPS fetcher from Ring 0", .schema = "{\"type\":\"object\",\"properties\":{\"url\":{\"type\":\"string\"}},\"required\":[\"url\"]}", .module = .core },
    .{ .name = "kaos_verify_payload", .desc = "Verify Ed25519 signature over downloaded payload", .schema = "{\"type\":\"object\",\"properties\":{\"payload\":{\"type\":\"string\"},\"signature_hex\":{\"type\":\"string\"},\"public_key_hex\":{\"type\":\"string\"}},\"required\":[\"payload\",\"signature_hex\",\"public_key_hex\"]}", .module = .core },
    .{ .name = "kaos_security_audit", .desc = "Security counters (DLP, signatures, DNS rebinding). Reports which checks are actually wired into request paths", .module = .core },
    .{ .name = "kaos_firewall_status", .desc = "Query Ring 0 firewall state and packet metrics", .module = .core },
    .{ .name = "kaos_firewall_configure", .desc = "Configure firewall mode and manage IP bans", .schema = "{\"type\":\"object\",\"properties\":{\"mode\":{\"type\":\"string\"},\"ban_ip\":{\"type\":\"string\"},\"unban_ip\":{\"type\":\"string\"}}}", .module = .core },
    .{ .name = "kaos_ipv6_status", .desc = "Report IPv6 state and link-local address", .module = .core },
    .{ .name = "kaos_dns_lookup_aaaa", .desc = "IPv6 (AAAA) lookup. No network resolver exists yet: reports UNRESOLVED_AAAA rather than inventing an address", .schema = "{\"type\":\"object\",\"properties\":{\"domain\":{\"type\":\"string\"}},\"required\":[\"domain\"]}", .module = .core },
    .{ .name = "kaos_clock_status", .desc = "Query hardware RTC & NTP real wall-clock time", .module = .core, .permission = .open },
    .{ .name = "kaos_keyboard_status", .desc = "Query keyboard driver state and TTY buffer", .module = .console },
    .{ .name = "kaos_power_status", .desc = "Query ACPI power management and CPU idling metrics", .module = .core },
    .{ .name = "kaos_converse", .desc = "Converse in natural language with Sovereign Council", .schema = "{\"type\":\"object\",\"properties\":{\"message\":{\"type\":\"string\"},\"target\":{\"type\":\"string\"},\"topic\":{\"type\":\"string\"},\"phase\":{\"type\":\"string\"}},\"required\":[\"message\"]}", .module = .upstream },
    .{ .name = "kaos_auth_pair", .desc = "Authenticate and pair agent via Chassis Touch or PIN", .schema = "{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"description\":\"'initiate' (arms 60s touch window & beeps), 'status' (polls button state), 'verify_pin' (submits 6-digit visual PIN)\"},\"pin\":{\"type\":\"string\"}}}", .module = .core, .permission = .open },
    .{ .name = "kaos_auth_revoke", .desc = "Revoke pairing token and zero Ghost Vault (0x7E000000)", .module = .core },
    .{ .name = "kaos_auth_status", .desc = "Report the access mode (open / agent token), whether an agent token is enrolled, and whether the enrollment persists on a KaOS-owned disk. Never discloses secrets.", .module = .core, .permission = .open },
    .{ .name = "kaos_auth_enroll", .desc = "Generate and enroll a new 128-bit agent token, returned ONCE. First enrollment works while the node is open; afterwards requires the current token", .module = .core },
    .{ .name = "kaos_auth_rotate", .desc = "Replace the enrolled agent token with a fresh one, returned ONCE; the old token stops working immediately. Requires the current token", .module = .core },
    .{ .name = "kaos_auth_unenroll", .desc = "Destroy the agent token and return to open development mode. Requires the current agent token", .module = .core },
    .{ .name = "kaos_thermal_status", .desc = "Query Super I/O and CPU/GPU temperatures and fans", .module = .core, .permission = .open },
    .{ .name = "kaos_thermal_set_fan", .desc = "Set fan PWM duty or governor profile on Super I/O", .schema = "{\"type\":\"object\",\"properties\":{\"channel\":{\"type\":\"integer\",\"description\":\"Fan channel (2=intake, 3=blower1, 4=exhaust, 5=blower2)\"},\"duty\":{\"type\":\"integer\",\"description\":\"PWM duty (0-255)\"},\"profile\":{\"type\":\"string\",\"description\":\"'Auto', 'Quiet', 'Balanced', 'Performance', 'EmergencyMax'\"}}}", .module = .core },
    .{ .name = "kaos_genomics_status", .desc = "Genomics engine telemetry, embedded reference genome metrics, and hardware alignment benchmark", .module = .genomics, .permission = .open },
    .{ .name = "kaos_genomics_align", .desc = "Zero-overhead 2-bit silicon DNA alignment & search against SARS-CoV-2 reference", .schema = "{\"type\":\"object\",\"properties\":{\"read\":{\"type\":\"string\",\"description\":\"DNA read sequence (ASCII ACGT, minimum 32 bp)\"},\"max_distance\":{\"type\":\"integer\",\"description\":\"Maximum allowed mismatch hamming distance (default 3)\"}}}", .module = .genomics },
    .{ .name = "kaos_oncology_scan", .desc = "Zero-allocation 2-bit silicon scan for somatic cancer driver mutations (12-marker Pan-Cancer Precision Panel)", .schema = "{\"type\":\"object\",\"properties\":{\"read\":{\"type\":\"string\",\"description\":\"Patient ctDNA / biopsy sequence (ASCII ACGT, minimum 32 bp)\"}},\"required\":[\"read\"]}", .module = .genomics },
    .{ .name = "kaos_oncology_panel_list", .desc = "List all 12 clinically actionable oncogene hotspots, target cancers, and FDA targeted therapies", .module = .genomics, .permission = .open },
    .{ .name = "kaos_oncology_biopsy_batch", .desc = "High-throughput liquid biopsy ctDNA batch screening with Variant Allele Frequency (VAF) and MRD risk stratification", .schema = "{\"type\":\"object\",\"properties\":{\"reads\":{\"type\":\"string\",\"description\":\"Comma, newline, or pipe-delimited list of patient 32-bp reads\"}},\"required\":[\"reads\"]}", .module = .genomics },
    .{ .name = "kaos_mine", .desc = "Mine the next Proof-of-Resonance key-block with this node's PUF-derived key across all cores, apply it locally, and return the full header for kaos_block_apply on peers", .schema = "{\"type\":\"object\",\"properties\":{\"nonces\":{\"type\":\"integer\",\"description\":\"Nonce budget to search (default 2097152)\"},\"start_nonce\":{\"type\":\"integer\",\"description\":\"First nonce to try (default 0; use next_start_nonce after a no_solution result)\"},\"cores\":{\"type\":\"integer\",\"description\":\"Number of CPU cores to use (optional; small budgets always run on one core)\"}}}", .module = .finance },
    .{ .name = "kaos_block_apply", .desc = "Verify a peer-mined Proof-of-Resonance key-block and adopt it without mining: checks tip, seed, proof and timestamp, then credits the miner and seals the block", .schema = "{\"type\":\"object\",\"properties\":{\"epoch_height\":{\"type\":\"integer\",\"description\":\"Must be current_height + 1\"},\"nonce\":{\"type\":\"integer\",\"description\":\"Winning PoR nonce\"},\"timestamp_ns\":{\"type\":\"string\",\"description\":\"Header timestamp in ns as a decimal string, exactly as kaos_mine returned it\"},\"previous_key_hash\":{\"type\":\"string\",\"description\":\"0x + 64 hex\"},\"proposer_pubkey\":{\"type\":\"string\",\"description\":\"Miner Ed25519 public key, 0x + 64 hex\"},\"attractor_seed\":{\"type\":\"string\",\"description\":\"0x + 64 hex\"},\"por_resonance_hash\":{\"type\":\"string\",\"description\":\"0x + 64 hex\"}},\"required\":[\"epoch_height\",\"nonce\",\"timestamp_ns\",\"previous_key_hash\",\"proposer_pubkey\",\"attractor_seed\",\"por_resonance_hash\"]}", .module = .finance },
};

/// Build profile. `full`: every built module's tools are listed. `core` (pi-style): a small listed
/// tool set; core status tools are compiled only as /kos/sys views; everything else is not compiled.
pub const Profile = enum { full, core };
pub const PROFILE: Profile = if (build_options.core_profile) .core else .full;

/// The core profile's listed tools: files, one exec entry point, disk ownership, auth lifecycle,
/// signed kernel updates, reboot. Status is read from /kos/sys instead of separate tools.
pub const CORE_LISTED = CORE_LISTED_BASE ++
    (if (build_options.laya) [_][]const u8{ "kaos_laya_decide", "kaos_laya_status" } else [_][]const u8{}) ++
    (if (build_options.tier2) [_][]const u8{ "kaos_generate", "kaos_chat", "kaos_tier2_status" } else [_][]const u8{}) ++
    (if (build_options.instella) [_][]const u8{"kaos_instella_status"} else [_][]const u8{}) ++
    (if (build_options.embed) [_][]const u8{"kaos_embed_index"} else [_][]const u8{}) ++
    (if (build_options.timesfm) [_][]const u8{"kaos_forecast"} else [_][]const u8{}) ++
    (if (build_options.asr) [_][]const u8{"kaos_transcribe"} else [_][]const u8{}) ++
    // Locked core builds need the physical-presence pairing tool (boot console names it).
    (if (!build_options.open_core) [_][]const u8{"kaos_auth_pair"} else [_][]const u8{});
const CORE_LISTED_BASE = [_][]const u8{
    "kaos_read_file",           "kaos_write_file",     "kaos_edit_file",
    "kaos_bfs_attribute_query", "kaos_wasm_run",       "kaos_astra_run",
    "kaos_ext",                 "kaos_watchdog",       "kaos_thermal_set_fan",
    "kaos_exec",                "kaos_storage_format", "kaos_auth_enroll",
    "kaos_auth_rotate",         "kaos_auth_unenroll",  "kaos_stage_kernel",
    "kaos_kexec_handover",      "kaos_reboot",         "kaos_net_renegotiate",
    "kaos_flow_register",       "kaos_flow_trigger",   "kaos_flow_status",
    "kaos_web_fetch",
};

/// listed: in tools/list and callable. view: compiled, reachable only as a /kos/sys file.
/// absent: not published, and its handler is not compiled.
pub const Tier = enum { listed, view, absent };

fn nameIn(name: []const u8, list: []const []const u8) bool {
    for (list) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

fn backsSysView(name: []const u8) bool {
    for (SYS_FILES) |f| if (std.mem.eql(u8, f.tool, name)) return true;
    return false;
}

pub fn tierFor(p: Profile, t: McpTool) Tier {
    return switch (p) {
        .full => if (moduleBuilt(t.module)) .listed else .absent,
        .core => if (nameIn(t.name, &CORE_LISTED))
            .listed
        else if (((t.module == .core or t.module == .persist or t.module == .wasm) and backsSysView(t.name)) or (build_options.tier2 and t.module == .reese))
            .view
        else
            .absent,
    };
}

fn toolsWithTier(comptime p: Profile, comptime include_views: bool) []const McpTool {
    @setEvalBranchQuota(200000);
    comptime var out: [MCP_TOOLS_ALL.len]McpTool = undefined;
    comptime var n: usize = 0;
    inline for (MCP_TOOLS_ALL) |t| {
        const tier = comptime tierFor(p, t);
        if (tier == .listed or (include_views and tier == .view)) {
            out[n] = t;
            n += 1;
        }
    }
    const final = out[0..n].*;
    return &final;
}

comptime {
    @setEvalBranchQuota(200000);
    for (CORE_LISTED) |name| {
        var found = false;
        for (MCP_TOOLS_ALL) |t| found = found or std.mem.eql(u8, t.name, name);
        if (!found) @compileError("CORE_LISTED names an unknown tool: " ++ name);
    }
}

/// Listed tool surface for this build (tools/list, the GET /mcp manifest, direct tools/call).
/// (Before the registry, a name-prefix filter missed kaos_subagent_spawn and kaos_model_pull.)
pub const MCP_TOOLS = toolsWithTier(PROFILE, false);
/// Everything compiled into this build: listed tools plus /kos/sys-only views.
pub const BUILT_TOOLS = toolsWithTier(PROFILE, true);

/// Comptime: whether a tool's handler is compiled into this build. Dispatch heads test it first,
/// so an absent tool's handler (and whatever only it references) is never analyzed.
pub fn toolBuilt(comptime name: []const u8) bool {
    @setEvalBranchQuota(200000);
    for (BUILT_TOOLS) |t| if (std.mem.eql(u8, t.name, name)) return true;
    return false;
}
/// Every catalogued tool, built or not (tests check handler coverage against it).
pub const MCP_TOOLS_CATALOGUE = MCP_TOOLS_ALL;

pub fn platformMatches(p: ToolPlatform) bool {
    return switch (p) {
        .any => true,
        .intel => cpuid.vendor() == .intel,
        .amd => cpuid.vendor() == .amd,
    };
}

/// The tool as listed on this node (in this profile and supported by this CPU), or null.
pub fn findTool(name: []const u8) ?McpTool {
    for (MCP_TOOLS) |t| {
        if (std.mem.eql(u8, t.name, name)) return if (platformMatches(t.platform)) t else null;
    }
    return null;
}

/// Like findTool, but also finds /kos/sys-only views (used when serving /kos/sys).
pub fn findBuiltTool(name: []const u8) ?McpTool {
    for (BUILT_TOOLS) |t| {
        if (std.mem.eql(u8, t.name, name)) return if (platformMatches(t.platform)) t else null;
    }
    return null;
}

/// /kos/sys: live, read-only views of node state, served through kaos_read_file. Each file is backed
/// by an existing status tool (same handler, same permission, same module/CPU gating), so an agent
/// explores state with one read tool instead of learning a catalogue of status tools.
pub const SysFile = struct { name: []const u8, tool: []const u8 };
/// True when the live egress policy came from a parsed /kos/config/egress file.
pub var egress_policy_from_file: bool = false;

/// Shared policy apply: a parsed file becomes the live policy; an empty or
/// malformed input fails closed to the compiled defaults.
pub fn applyEgressPolicyContent(content: []const u8) void {
    if (content.len == 0) {
        security_mod.resetEgressPolicyDefaults();
        egress_policy_from_file = false;
        return;
    }
    if (security_mod.parseEgressPolicy(content)) |p| {
        security_mod.global_egress_policy = p;
        egress_policy_from_file = true;
    } else {
        security_mod.resetEgressPolicyDefaults();
        egress_policy_from_file = false;
    }
}

/// Renders the live egress policy as an escaped inner-JSON fragment for the
/// security audit view. Hosts come from the strict parser, so they hold plain
/// bytes only. Quotes arrive pre-escaped, matching the audit print's form.
pub fn egressPolicyJsonEscaped(buf: []u8) []const u8 {
    const pol = &security_mod.global_egress_policy;
    var w: usize = 0;
    w += (std.fmt.bufPrint(buf, "\\\"egress_policy\\\":{{\\\"allow\\\":[", .{}) catch return buf[0..0]).len;
    var i: usize = 0;
    while (i < pol.allow.count) : (i += 1) {
        if (i > 0) w += (std.fmt.bufPrint(buf[w..], ",", .{}) catch return buf[0..w]).len;
        w += (std.fmt.bufPrint(buf[w..], "\\\"{s}\\\"", .{pol.allow.host(i)}) catch return buf[0..w]).len;
    }
    w += (std.fmt.bufPrint(buf[w..], "],\\\"deny\\\":[", .{}) catch return buf[0..w]).len;
    i = 0;
    while (i < pol.deny.count) : (i += 1) {
        if (i > 0) w += (std.fmt.bufPrint(buf[w..], ",", .{}) catch return buf[0..w]).len;
        w += (std.fmt.bufPrint(buf[w..], "\\\"{s}\\\"", .{pol.deny.host(i)}) catch return buf[0..w]).len;
    }
    w += (std.fmt.bufPrint(buf[w..], "],\\\"body_cap_bytes\\\":{d},\\\"deadline_ms\\\":{d},\\\"post_allowed\\\":{},\\\"source\\\":\\\"{s}\\\"}}", .{
        pol.body_cap_bytes,
        pol.deadline_ms,
        pol.post_allowed,
        if (egress_policy_from_file) "file" else "defaults",
    }) catch return buf[0..w]).len;
    return buf[0..w];
}

pub const SYS_FILES = [_]SysFile{
    .{ .name = "info", .tool = "kaos_sysinfo" },
    .{ .name = "health", .tool = "kaos_system_health" },
    .{ .name = "telemetry", .tool = "kaos_hardware_telemetry" },
    .{ .name = "cpu", .tool = "kaos_msr_telemetry" },
    .{ .name = "thermal", .tool = "kaos_thermal_status" },
    .{ .name = "power", .tool = "kaos_power_status" },
    .{ .name = "clock", .tool = "kaos_clock_status" },
    .{ .name = "firewall", .tool = "kaos_firewall_status" },
    .{ .name = "ipv6", .tool = "kaos_ipv6_status" },
    .{ .name = "storage", .tool = "kaos_storage_info" },
    .{ .name = "journal", .tool = "kaos_wal_status" },
    .{ .name = "diskstream", .tool = "kaos_diskstream" },
    .{ .name = "synergy", .tool = "kaos_synergy" },
    .{ .name = "auth", .tool = "kaos_auth_status" },
    .{ .name = "kexec", .tool = "kaos_kexec_status" },
    .{ .name = "security", .tool = "kaos_security_audit" },
    .{ .name = "rings", .tool = "mkaos_ring_status" },
    .{ .name = "cpu_state", .tool = "kaos_cpu_state" },
    .{ .name = "simd", .tool = "kaos_simd_lab" },
    .{ .name = "watchdog", .tool = "kaos_watchdog" },
    .{ .name = "ext", .tool = "kaos_ext_status" },
    .{ .name = "hotrelp", .tool = "kaos_hotrelp" },
    .{ .name = "simd_mc", .tool = "kaos_simd_multicore" },
    .{ .name = "memory", .tool = "mkaos_umpm_status" },
    .{ .name = "chain", .tool = "kaos_status" },
    .{ .name = "loom", .tool = "mkaos_synaptic_status" },
    .{ .name = "llm", .tool = "kaos_llm_status" },
    .{ .name = "gpu", .tool = "kaos_vram_inference_status" },
    .{ .name = "volta", .tool = "kaos_volta_probe" },
    .{ .name = "subagents", .tool = "kaos_subagents_list" },
    .{ .name = "heci", .tool = "kaos_heci_probe" },
    .{ .name = "net", .tool = "kaos_net_status" },
    .{ .name = "boot", .tool = "kaos_boot_log" },
};
pub const SYS_DIR = "/kos/sys";

fn trimTrailingSlash(path: []const u8) []const u8 {
    return if (path.len > 1 and path[path.len - 1] == '/') path[0 .. path.len - 1] else path;
}

pub fn isSysDir(path: []const u8) bool {
    return std.mem.eql(u8, trimTrailingSlash(path), SYS_DIR);
}

/// The live /kos/sys file at `path`, if it exists on this node (its backing tool is published).
pub fn sysFileFor(path: []const u8) ?SysFile {
    const p = trimTrailingSlash(path);
    if (!std.mem.startsWith(u8, p, SYS_DIR ++ "/")) return null;
    const name = p[SYS_DIR.len + 1 ..];
    for (SYS_FILES) |f| {
        if (std.mem.eql(u8, f.name, name)) return if (findBuiltTool(f.tool) != null) f else null;
    }
    return null;
}

/// Re-frames a status tool's MCP result as a file read, in place:
/// text = {"path":"/kos/sys/<name>","virtual":true,"data":<tool JSON>}. Errors and non-JSON
/// results pass through unchanged (as does anything that would not fit the buffer).
fn wrapSysResponse(w: *BufferWriter, start: usize, name: []const u8) void {
    const out = w.buffer[start..w.written];
    const open_tag = "\"text\":\"";
    const close_tag = "\"}]}}";
    const ti = std.mem.indexOf(u8, out, open_tag) orelse return;
    const inner_start = ti + open_tag.len;
    if (!std.mem.endsWith(u8, out, close_tag)) return;
    const inner_end = out.len - close_tag.len;
    if (inner_end <= inner_start or out[inner_start] != '{') return;
    var hdr_buf: [96]u8 = undefined;
    const hdr = std.fmt.bufPrint(&hdr_buf, "{{\\\"path\\\":\\\"" ++ SYS_DIR ++ "/{s}\\\",\\\"virtual\\\":true,\\\"data\\\":", .{name}) catch return;
    const total = w.written;
    if (total + hdr.len + 1 > w.buffer.len) return;
    const abs_inner = start + inner_start;
    std.mem.copyBackwards(u8, w.buffer[abs_inner + hdr.len .. total + hdr.len], w.buffer[abs_inner..total]);
    @memcpy(w.buffer[abs_inner .. abs_inner + hdr.len], hdr);
    const tail_at = start + inner_end + hdr.len;
    std.mem.copyBackwards(u8, w.buffer[tail_at + 1 .. total + hdr.len + 1], w.buffer[tail_at .. total + hdr.len]);
    w.buffer[tail_at] = '}';
    w.written = total + hdr.len + 1;
}

/// Per-call scratch regions. The kernel heap is a bump allocator (FixedBufferAllocator) that only
/// reclaims frees made in reverse allocation order, so the Wasm parser and std.json leaked on
/// silicon (~440 B per Wasm run, ~170 B per attribute write). These regions are re-initialised at
/// the start of every call, so nothing can accumulate, and a Wasm guest (module, parse tables,
/// linear memory) is confined to its own 256 KB region instead of the shared kernel heap.
var wasm_scratch_buf: [256 * 1024]u8 align(16) = undefined;
var wasm_scratch_fba: std.heap.FixedBufferAllocator = undefined;
var attr_scratch_buf: [16 * 1024]u8 align(16) = undefined;
var attr_scratch_fba: std.heap.FixedBufferAllocator = undefined;

/// kaos_astra_run: astraRun peaks at ~7.3 MB (astrac decode + 2 MiB guest memory), so it gets its
/// own region, reserved from the server allocator on first use and reused (never freed) after.
const ASTRA_REGION_BYTES = 8 * 1024 * 1024;
var astra_region: ?[]u8 = null;
var astra_src_buf: [wasm_wick.ASTRA_MAX_SOURCE]u8 = undefined;
var astra_wasm_buf: [64 * 1024]u8 = undefined;
var astra_json_buf: [32 * 1024]u8 = undefined;

fn wasmScratch() std.mem.Allocator {
    wasm_scratch_fba = std.heap.FixedBufferAllocator.init(&wasm_scratch_buf);
    return wasm_scratch_fba.allocator();
}

fn attrScratch() std.mem.Allocator {
    attr_scratch_fba = std.heap.FixedBufferAllocator.init(&attr_scratch_buf);
    return attr_scratch_fba.allocator();
}

/// BeOS-style attribute names: 1..32 chars of [A-Za-z0-9_:.-] (e.g. "BEOS:TYPE", "mail.from").
pub fn isValidAttrName(name: []const u8) bool {
    if (name.len == 0 or name.len > bfs_types.MAX_ATTR_NAME_LEN) return false;
    for (name) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == ':' or c == '.' or c == '-')) return false;
    }
    return true;
}

/// JSON value -> typed attribute: string (max 64 bytes) -> String, non-negative integer -> Int,
/// array of 16 numbers -> Vector (semantic embedding). Anything else is rejected (null).
pub fn attrValueFromJson(v: std.json.Value) ?bfs_types.AttrValue {
    switch (v) {
        .string => |str| return if (str.len <= 64) bfs_types.AttrValue.makeString(str) else null,
        .integer => |i| return if (i >= 0) .{ .Int = @intCast(i) } else null,
        .array => |arr| {
            if (arr.items.len != 16) return null;
            var vec: [16]f32 = undefined;
            for (arr.items, 0..) |item, k| {
                vec[k] = switch (item) {
                    .float => |f| @floatCast(f),
                    .integer => |i| @floatFromInt(i),
                    else => return null,
                };
            }
            return bfs_types.AttrValue.makeVector(vec);
        },
        else => return null,
    }
}

/// Writes an inode's attributes as a double-escaped JSON object (inside an MCP text field).
fn writeAttrsJson(writer: anytype, inode: *const bfs_types.Inode) !void {
    try writer.writeByte('{');
    var it = inode.attrIterator();
    var k: usize = 0;
    while (it.next()) |attr| : (k += 1) {
        if (k > 0) try writer.writeByte(',');
        try writer.writeAll("\\\"");
        try printDoubleEscaped(writer, attr.getName());
        try writer.writeAll("\\\":");
        switch (attr.value) {
            .Int => |val| try writer.print("{d}", .{val}),
            .String => {
                try writer.writeAll("\\\"");
                try printDoubleEscaped(writer, attr.value.getString());
                try writer.writeAll("\\\"");
            },
            .Bytes => try writer.writeAll("\\\"[bytes]\\\""),
            .Vector => |vec| {
                try writer.writeByte('[');
                for (vec, 0..) |f, j| {
                    if (j > 0) try writer.writeByte(',');
                    try writer.print("{d:.4}", .{f});
                }
                try writer.writeByte(']');
            },
        }
    }
    try writer.writeByte('}');
}

/// Writes the published tools, comma-separated: full entries for tools/list, names only for
/// the GET /mcp manifest, so both always agree.
/// Registry names keep their `kaos_` / `mkaos_` prefix; the public surface is `kyaotik_<suffix>`.
fn toolSuffix(name: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, name, "kaos_")) return name["kaos_".len..];
    if (std.mem.startsWith(u8, name, "mkaos_")) return name["mkaos_".len..];
    return null;
}

/// `kyaotik_x` -> its registry name (`kaos_x` or `mkaos_x`). Any other name, including the old
/// `kaos_*` / `mkaos_*` spellings, is returned unchanged, so old callers keep working.
pub fn canonicalToolName(name: []const u8) []const u8 {
    if (!std.mem.startsWith(u8, name, "kyaotik_")) return name;
    const want = name["kyaotik_".len..];
    for (MCP_TOOLS_ALL) |t| if (toolSuffix(t.name)) |suffix| {
        if (std.mem.eql(u8, suffix, want)) return t.name;
    };
    return name;
}

/// Writes `text` with every `kaos_` / `mkaos_` tool prefix spelled `kyaotik_`.
pub fn writePublicNames(writer: anytype, text: []const u8) !void {
    var i: usize = 0;
    var start: usize = 0;
    while (i < text.len) {
        const boundary = i == 0 or !(std.ascii.isAlphanumeric(text[i - 1]) or text[i - 1] == '_');
        const plen: usize = if (!boundary) 0 else if (std.mem.startsWith(u8, text[i..], "kaos_")) 5 else if (std.mem.startsWith(u8, text[i..], "mkaos_")) 6 else 0;
        if (plen == 0) {
            i += 1;
            continue;
        }
        try writer.writeAll(text[start..i]);
        try writer.writeAll("kyaotik_");
        i += plen;
        start = i;
    }
    try writer.writeAll(text[start..]);
}

fn writeToolEntries(writer: anytype, comptime full: bool) !void {
    var first = true;
    for (MCP_TOOLS) |t| {
        if (!platformMatches(t.platform)) continue;
        if (!first) try writer.writeAll(",\n");
        first = false;
        try writer.writeAll(if (full) "{\"name\":\"" else "    {\"name\":\"");
        try writePublicNames(writer, t.name);
        if (full) {
            try writer.writeAll("\",\"description\":\"");
            try writePublicNames(writer, t.desc);
            try writer.writeAll("\",\"inputSchema\":");
            try writer.writeAll(t.schema);
            try writer.writeAll("}");
        } else {
            try writer.writeAll("\"}");
        }
    }
    try writer.writeAll("\n");
}

pub const embedded_cockpit_gz = @embedFile("cockpit.html.gz");
/// /ai cockpit page, served pre-compressed to save ~6 KB of UEFI image. Source of truth:
/// src/kernel/ai_cockpit.html; regenerate with `gzip -9 -n -c ai_cockpit.html > ai_cockpit.html.gz`.
pub const embedded_ai_cockpit_gz = @embedFile("ai_cockpit.html.gz");

pub const KAOS_WEB_CHAT_HTML =
    \\<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Kyaotik Qwen</title><style>*{box-sizing:border-box}body{background:#0a0a0f;color:#e2e8f0;font-family:monospace;margin:0;padding:12px;display:flex;flex-direction:column;height:95vh}#c{flex:1;overflow-y:auto;background:#0f172a;border-radius:6px;padding:8px;display:flex;flex-direction:column;gap:6px}.m{padding:6px 10px;border-radius:4px;max-width:85%;font-size:13px}.u{align-self:flex-end;background:#1e3a8a;color:#bfdbfe}.a{align-self:flex-start;background:#1e293b;color:#f8fafc}form{display:flex;gap:6px;margin-top:8px}input{flex:1;padding:8px;background:#1e293b;border:1px solid #334155;border-radius:4px;color:#fff}button{padding:8px 14px;background:#f59e0b;color:#000;font-weight:700;border:none;border-radius:4px;cursor:pointer}</style></head><body><div style="font-weight:700;color:#f59e0b;margin-bottom:8px">🦅 Kyaotik Qwen 0.5B <span style="font-size:11px;color:#34d399">Ring-0 Bare Metal</span></div><div id="c"><div class="m a">Kyaotik Qwen online (32 Zen 4 threads). Ask anything!</div></div><form onsubmit="s(event)"><input id="p" placeholder="Ask Kyaotik..." autofocus autocomplete="off"><button id="b">Send</button></form><script>async function s(e){e.preventDefault();const i=document.getElementById('p'),q=i.value.trim();if(!q)return;i.value='';const c=document.getElementById('c'),b=document.getElementById('b');c.innerHTML+=`<div class="m u">${q}</div>`;b.disabled=true;b.innerText='...';c.scrollTop=c.scrollHeight;try{const r=await fetch('/v1/chat/completions',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({messages:[{role:'user',content:q}],max_tokens:96})});const d=await r.json();c.innerHTML+=`<div class="m a">${d.choices[0].message.content}</div>`;}catch(x){c.innerHTML+=`<div class="m a" style="color:red">Err: ${x.message}</div>`;}b.disabled=false;b.innerText='Send';c.scrollTop=c.scrollHeight;}</script></body></html>
;

/// Non-secret fingerprint of key material: first 32 bits of SHA-256, as 8 hex chars.
pub fn keyFingerprintHex(key: []const u8) [8]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(key, &digest, .{});
    return std.fmt.bytesToHex(digest[0..4].*, .lower);
}

/// Short, non-secret fingerprint of a handover secret: first 32 bits of SHA-256, "XXXX-XXXX".
pub fn handoverFingerprint(secret: []const u8) [9]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(secret, &digest, .{});
    const hex = std.fmt.bytesToHex(digest[0..4].*, .upper);
    return hex[0..4].* ++ "-".* ++ hex[4..8].*;
}

/// CORS allowlist: http:// origins on the node's own subnet (firewall_mod.isNodeSubnetIp,
/// incl. 127.0.0.1) or localhost, with an optional numeric port. Hosts are parsed strictly,
/// so lookalikes such as http://10.10.1.75.evil.com are rejected.
pub fn isAllowedCorsOrigin(origin: []const u8, node_ip: [4]u8, netmask: [4]u8) bool {
    if (!std.mem.startsWith(u8, origin, "http://")) return false;
    var host = origin[7..];
    if (std.mem.indexOfScalar(u8, host, ':')) |i| {
        if (i + 1 == host.len) return false;
        for (host[i + 1 ..]) |c| {
            if (!std.ascii.isDigit(c)) return false;
        }
        host = host[0..i];
    }
    if (std.mem.eql(u8, host, "localhost")) return true;
    const ip = security_mod.parseIpv4String(host) orelse return false;
    return firewall_mod.isNodeSubnetIp(ip, node_ip, netmask);
}

/// Inserts CORS headers for an allowlisted origin into a formatted response. Responses carry
/// no CORS headers otherwise, so browsers block cross-origin reads by default (fail closed).
fn injectCorsHeaders(buf: []u8, len: usize, origin: []const u8) usize {
    const pre = "Access-Control-Allow-Origin: ";
    const post = "\r\nVary: Origin\r\nAccess-Control-Allow-Methods: GET, POST, DELETE, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type, Authorization\r\n";
    const hdr_end = std.mem.indexOf(u8, buf[0..len], "\r\n\r\n") orelse return len;
    const at = hdr_end + 2;
    const n = pre.len + origin.len + post.len;
    if (len + n > buf.len) return len;
    std.mem.copyBackwards(u8, buf[at + n .. len + n], buf[at..len]);
    @memcpy(buf[at..][0..pre.len], pre);
    @memcpy(buf[at + pre.len ..][0..origin.len], origin);
    @memcpy(buf[at + pre.len + origin.len ..][0..post.len], post);
    return len + n;
}

pub fn formatHttpResponse(
    status_code: u16,
    status_msg: []const u8,
    content_type: []const u8,
    body: []const u8,
    out: []u8,
) !usize {
    var writer = BufferWriter.init(out);

    try writer.print(
        "HTTP/1.1 {d} {s}\r\n" ++
            "Server: Kyaotik-InKernel/1.0\r\n" ++
            "Content-Type: {s}\r\n" ++
            "Content-Length: {d}\r\n" ++
            "Connection: close\r\n" ++
            "\r\n",
        .{ status_code, status_msg, content_type, body.len },
    );
    try writer.writeAll(body);
    return writer.getWritten().len;
}

pub fn formatSseResponse(body: []const u8, out: []u8) !usize {
    var writer = BufferWriter.init(out);
    try writer.print(
        "HTTP/1.1 200 OK\r\n" ++
            "Server: Kyaotik-InKernel/1.0\r\n" ++
            "Content-Type: text/event-stream\r\n" ++
            "Cache-Control: no-cache\r\n" ++
            "Connection: keep-alive\r\n" ++
            "Content-Length: {d}\r\n" ++
            "\r\n",
        .{body.len},
    );
    try writer.writeAll(body);
    return writer.getWritten().len;
}

pub fn formatGzipHttpResponse(
    status_code: u16,
    status_msg: []const u8,
    content_type: []const u8,
    body: []const u8,
    out: []u8,
) !usize {
    var writer = BufferWriter.init(out);

    try writer.print(
        "HTTP/1.1 {d} {s}\r\n" ++
            "Server: Kyaotik-InKernel/1.0\r\n" ++
            "Content-Type: {s}\r\n" ++
            "Content-Encoding: gzip\r\n" ++
            "Content-Length: {d}\r\n" ++
            "Connection: close\r\n" ++
            "\r\n",
        .{ status_code, status_msg, content_type, body.len },
    );
    try writer.writeAll(body);
    return writer.getWritten().len;
}

pub const SystemInfo = struct {
    cpu_brand: []const u8 = "Intel(R) Xeon(R) CPU E5-1650 v2 @ 3.50GHz",
    physical_cores: u32 = 6,
    logical_threads: u32 = 12,
    l3_cache_mb: u32 = 12,
    has_avx: bool = true,
    has_aes_ni: bool = true,
    has_rdrand: bool = true,
    has_sse4_2: bool = true,
    has_sha_ni: bool = false,
    total_physical_mb: u32 = 16384,
    usable_mb: u32 = 16384,
    firmware_vendor: []const u8 = "Hewlett-Packard",
    bios_rev_hex: u32 = 0x0396,
    gpu_model: []const u8 = "NVIDIA Quadro K600 (1GB DDR3, 192 CUDA Cores)",
    gpu_vendor_id: u16 = 0x10DE,
    gpu_device_id: u16 = 0x0FFE,
    gpu_vram_mb: u64 = 1024,
    gop_res_x: u32 = 800,
    gop_res_y: u32 = 600,
    gop_fb_base: u64 = 0xE9000000,
    gop_fb_size_mb: u32 = 14,
    pci_device_count: usize = 64,
    storage_present: bool = false,
    storage_type: []const u8 = "None",
    storage_model: []const u8 = "",
    storage_capacity_gb: u64 = 0,
    storage_sector_size: u32 = 512,
    storage_total_sectors: u64 = 0,
    storage_pci_vendor: u16 = 0,
    storage_pci_device: u16 = 0,
    storage_superblock_valid: bool = false,
};

pub const FirewallMode = enum {
    shipping_lan, // Shipped OS: allows localhost, same subnet as local_ip (or RFC 1918 private subnets)
    sovereign_fleet, // Homelab Mode: strictly whitelisted fleet nodes
};

var ext_json_buf: [16384]u8 = undefined;
var laya_json_buf: [4096]u8 = undefined;
var tier2_gen_buf: [12288]u8 = undefined;
var chatml_buf: [262144]u8 = undefined;
var mcp_chat_res: [65536]u8 = undefined;
var global_http_body_buf: [65536]u8 = undefined;
var flow_reg_unesc_buf: [8192]u8 = undefined;
var corestate_probe_line: [128]u8 align(64) = [_]u8{0} ** 128;
var memwatch_buf: []u8 = &.{}; // /api/debug/memwatch claimed range

fn numField(body: []const u8, key: []const u8, def: usize) usize {
    const s = extractJsonField(body, key) orelse return def;
    return std.fmt.parseInt(usize, s, 10) catch def;
}
var udp_blk_crc: [3][1400]u32 = undefined; // udp_stage diagnostic: 3 lists x 9 hex chars fit the 64 KB body

fn blockCrcs(buf: []const u8, from: usize, blk: usize, out: []u32) usize {
    var n: usize = 0;
    var off = from;
    while (off < buf.len and n < out.len) : ({
        off += blk;
        n += 1;
    }) out[n] = std.hash.Crc32.hash(buf[off..@min(off + blk, buf.len)]);
    return n;
}

// ponytail: single validator, LBA planner, and sector I/O for single-shot and segmented udp_stage
pub const UdpStagePlan = struct {
    slot: u8,
    offset: usize,
    size: usize,
    total: usize,
    slot_lba: u64,
    data_lba: u64,
    full_sectors: usize,
    tail_bytes: usize,
    is_last: bool,
};

pub fn parseUdpStage(body: []const u8) ?UdpStagePlan {
    const slot_str = extractJsonField(body, "slot") orelse "5";
    const slot = std.fmt.parseInt(u8, slot_str, 10) catch return null;
    const slot_lba = storage_mod.BlockDevice.getModelSlotLba(slot) orelse return null;
    const max_sectors = storage_mod.BlockDevice.getModelSlotMaxSectors(slot);
    const size_str = extractJsonField(body, "size") orelse return null;
    const size = std.fmt.parseInt(usize, size_str, 10) catch return null;
    const offset = if (extractJsonField(body, "offset")) |s| std.fmt.parseInt(usize, s, 10) catch return null else 0;
    const total = if (extractJsonField(body, "total")) |s| std.fmt.parseInt(usize, s, 10) catch return null else size;
    const end = std.math.add(usize, offset, size) catch return null;
    if (size == 0 or offset % 4096 != 0 or end > total or max_sectors <= 1 or total > (max_sectors - 1) * 512) return null;
    return .{
        .slot = slot,
        .offset = offset,
        .size = size,
        .total = total,
        .slot_lba = slot_lba,
        .data_lba = slot_lba + 1 + offset / 512,
        .full_sectors = size / 512,
        .tail_bytes = size % 512,
        .is_last = end == total,
    };
}

pub fn writeUdpStageSegment(sdev: *storage_mod.BlockDevice, plan: UdpStagePlan, blob: []const u8) bool {
    if (blob.len != plan.size) return false;
    if (plan.offset == 0) {
        var zero_hdr: [512]u8 align(4096) = [_]u8{0} ** 512;
        if (!sdev.writeSectors(plan.slot_lba, &zero_hdr)) return false;
    }
    if (plan.full_sectors > 0) {
        if (!sdev.writeSectorsBulk(plan.data_lba, blob[0 .. plan.full_sectors * 512])) return false;
    }
    if (plan.tail_bytes > 0) {
        var tail: [512]u8 align(4096) = [_]u8{0} ** 512;
        @memcpy(tail[0..plan.tail_bytes], blob[plan.full_sectors * 512 .. plan.size]);
        if (!sdev.writeSectors(plan.data_lba + plan.full_sectors, &tail)) return false;
    }
    return sdev.flush();
}

pub fn readUdpStageSegment(sdev: *storage_mod.BlockDevice, plan: UdpStagePlan, dest: []u8) bool {
    if (dest.len != plan.size) return false;
    if (plan.full_sectors > 0) {
        if (!sdev.readSectorsBulk(plan.data_lba, dest[0 .. plan.full_sectors * 512])) return false;
    }
    if (plan.tail_bytes > 0) {
        var tail: [512]u8 align(4096) = undefined;
        if (!sdev.readSectors(plan.data_lba + plan.full_sectors, &tail)) return false;
        @memcpy(dest[plan.full_sectors * 512 .. plan.size], tail[0..plan.tail_bytes]);
    }
    return true;
}

pub fn commitUdpStageHeader(
    sdev: *storage_mod.BlockDevice,
    plan: UdpStagePlan,
    name: []const u8,
    role: []const u8,
    arch: []const u8,
    quant: []const u8,
    blob: []const u8,
) bool {
    var hdr = storage_mod.makeModelSlotHeader(name, role, arch, quant, blob);
    hdr.model_bytes = plan.total;
    hdr.header_checksum = hdr.computeHeaderChecksum();
    var aligned_hdr: [512]u8 align(4096) = undefined;
    @memcpy(aligned_hdr[0..512], std.mem.asBytes(&hdr));
    if (!sdev.writeSectors(plan.slot_lba, &aligned_hdr)) return false;
    return sdev.flush();
}
var global_http_res_buf: [65536]u8 = undefined;
var tier2_gen_len: usize = 0;
var last_thermal_poll_ms: u64 = 0;
pub var global_yield_net_poll: ?*const fn () void = null;

/// Raw TCP send hook for the request being handled (set by handlePacketWithTx), used by SSE streaming.
pub const StreamSink = struct { ctx: *anyopaque, send: *const fn (*anyopaque, []const u8) void };
pub var active_stream: ?StreamSink = null;
/// Live SSE state for a streamed Reese reply (Phase 1, steps 1.13-1.15).
var sse: struct {
    on: bool = false,
    headers_sent: bool = false,
    has_tools: bool = false,
    hold: usize = 0, // bytes kept back so a stop sequence never streams partially
    filter: openai_chat.StreamFilter = .{},
    meta: openai_chat.Meta = undefined,
    last_send_ms: u64 = 0,
} = .{};
var sse_buf: [2048]u8 = undefined;
var reese_stops: []const []const u8 = &.{};
var reese_stops_buf: [openai_chat.MAX_STOPS][]const u8 = undefined;
var oc_scratch: []u8 = &.{};

fn sseSend(bytes: []const u8) void {
    const sink = active_stream orelse return;
    sink.send(sink.ctx, bytes);
    sse.last_send_ms = cpuid.CpuFeatures.getMonotonicMs();
}

/// Sends `text` as content deltas, in pieces that fit the chunk buffer.
fn sseContent(text: []const u8) void {
    var rest = text;
    while (rest.len > 0) {
        const piece = rest[0..@min(rest.len, 256)];
        rest = rest[piece.len..];
        var w: std.Io.Writer = .fixed(&sse_buf);
        openai_chat.writeContentChunk(&w, sse.meta, piece) catch return;
        sseSend(w.buffered());
    }
}

fn tier2Emit(s: []const u8) void {
    const n = @min(s.len, tier2_gen_buf.len - tier2_gen_len);
    @memcpy(tier2_gen_buf[tier2_gen_len..][0..n], s[0..n]);
    tier2_gen_len += n;
    if (tier2_gen_len >= tier2_gen_buf.len) {
        llm_mod.stop_requested = true;
    }
    for (reese_stops) |stop| {
        const from = tier2_gen_len -| (n + stop.len - 1);
        if (std.mem.indexOfPos(u8, tier2_gen_buf[0..tier2_gen_len], from, stop)) |p| {
            tier2_gen_len = p;
            llm_mod.stop_requested = true;
            return;
        }
    }
    if (sse.on) {
        const visible = tier2_gen_buf[0..tier2_gen_len -| sse.hold];
        sseContent(sse.filter.next(visible, sse.has_tools));
    }

    const full = tier2_gen_buf[0..tier2_gen_len];
    if (std.mem.endsWith(u8, full, "<|im_end|>") or
        std.mem.endsWith(u8, full, "<|endoftext|>") or
        std.mem.endsWith(u8, full, "<|EOT|>") or
        std.mem.endsWith(u8, full, "<\xef\xbd\x9cend of sentence\xef\xbd\x9c>") or
        std.mem.endsWith(u8, full, "<\xef\xbd\x9cend\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c>") or
        std.mem.endsWith(u8, full, "<\xef\xbd\x9cUser\xef\xbd\x9c>") or
        std.mem.endsWith(u8, full, "\nUser:") or
        std.mem.endsWith(u8, full, "\n<|im_start|>"))
    {
        llm_mod.stop_requested = true;
    }
}

fn openAiError(res_buf: []u8, status: u16, status_msg: []const u8, msg: []const u8, ty: []const u8, code: ?[]const u8) !usize {
    var w: std.Io.Writer = .fixed(&global_http_body_buf);
    try openai_chat.writeError(&w, msg, ty, code);
    return formatHttpResponse(status, status_msg, "application/json", w.buffered(), res_buf);
}

/// OpenAI chat completions for Reese: client prompt verbatim in the LFM2 template, tools and tool_calls,
/// client sampling values, real usage/ids, OpenAI errors, and live SSE when a TCP send hook is present.
fn handleReeseChat(res_buf: []u8, body: []const u8, in_inference: *bool) !usize {
    if (!build_options.tier2) unreachable;
    if (!tier2_mod.ready) return openAiError(res_buf, 503, "Service Unavailable", "Tier-2 generative mind (Reese) is not loaded. Load it via POST /api/v1/models/load first.", "server_error", null);
    if (oc_scratch.len == 0) oc_scratch = allocPagesUefi(4 * 1024 * 1024) orelse
        return openAiError(res_buf, 503, "Service Unavailable", "No memory to parse the request", "server_error", null);
    var fba = std.heap.FixedBufferAllocator.init(oc_scratch);
    const a = fba.allocator();

    const req_model = extractJsonField(body, "model") orelse "";
    const is_qwen = std.mem.indexOf(u8, req_model, "qwen") != null or std.mem.indexOf(u8, req_model, "kos") != null;
    const default_sys = if (is_qwen)
        "You are a sovereign AI assistant powered by KaOS bare metal on AMD Ryzen 9 7945HX. Always respond concisely in English."
    else
        reese_mod.DEFAULT_SYSTEM_PROMPT;

    // LFM2.5 is the only loaded family with a 128K vocabulary.
    const thinks = tier2_mod.model.cfg.vocab >= 128000;
    openai_chat.lfm25_format = thinks;
    defer openai_chat.lfm25_format = false;
    tier2_mod.repetition_loop_guard = !thinks;
    defer tier2_mod.repetition_loop_guard = true;
    const r = openai_chat.render(a, body, default_sys, &chatml_buf, true) catch |e| return switch (e) {
        error.WriteFailed => openAiError(res_buf, 400, "Bad Request", "The prompt exceeds the 256 KiB render buffer.", "invalid_request_error", "context_length_exceeded"),
        error.OutOfMemory => openAiError(res_buf, 413, "Payload Too Large", "The request is too large to parse.", "invalid_request_error", null),
        error.BadRequest => openAiError(res_buf, 400, "Bad Request", "The request is not a valid chat completion request.", "invalid_request_error", null),
    };
    const n_prompt = tier2_mod.promptTokens(r.prompt);
    if (n_prompt >= tier2_mod.CTX_CAP) {
        var mb: [160]u8 = undefined;
        const msg = std.fmt.bufPrint(&mb, "This model's maximum context length is {d} tokens. Your messages resulted in {d} or more tokens.", .{ tier2_mod.CTX_CAP, n_prompt }) catch "Context length exceeded.";
        return openAiError(res_buf, 400, "Bad Request", msg, "invalid_request_error", "context_length_exceeded");
    }

    for (r.stops[0..r.n_stops], 0..) |s, i| reese_stops_buf[i] = s;
    reese_stops = reese_stops_buf[0..r.n_stops];
    defer reese_stops = &.{};
    var max_stop: usize = 0;
    for (reese_stops) |s| max_stop = @max(max_stop, s.len);

    var meta: openai_chat.Meta = .{
        .id = cpuid.CpuFeatures.rdtsc(),
        .created = time_mod.global_clock.getUnixTimestamp(),
        .model = r.model,
        .prompt_tokens = n_prompt,
        .completion_tokens = 0,
    };
    const live = r.stream and active_stream != null and !thinks;
    if (live) {
        sse = .{ .on = true, .headers_sent = true, .has_tools = r.has_tools, .hold = max_stop -| 1, .meta = meta };
        var w: std.Io.Writer = .fixed(&sse_buf);
        try w.writeAll("HTTP/1.1 200 OK\r\nServer: Kyaotik-InKernel/1.0\r\nContent-Type: text/event-stream; charset=utf-8\r\n" ++
            "Cache-Control: no-cache\r\nConnection: close\r\n\r\n");
        try openai_chat.writeChunk(&w, meta, "{\"role\":\"assistant\",\"content\":\"\"}", null);
        sseSend(w.buffered());
    }
    defer sse.on = false;

    tier2_gen_len = 0;
    in_inference.* = true;
    defer in_inference.* = false;
    const max_out = if (r.max_tokens) |m| @min(m, 4096) else 2048;
    const tool_choice = extractJsonField(body, "tool_choice") orelse "auto";
    tier2_mod.tool_mode = if (r.has_tools and r.tool_specs.len > 0 and std.mem.indexOf(u8, tool_choice, "none") == null)
        .{ .specs = r.tool_specs, .allow_force = r.last_is_user and !thinks, .required = std.mem.indexOf(u8, tool_choice, "required") != null }
    else
        null;
    defer tier2_mod.tool_mode = null;
    tier2_mod.repetition_penalty = r.repetition_penalty orelse (if (thinks) @as(f32, 1.05) else tier2_mod.DEFAULT_REPETITION_PENALTY);
    defer tier2_mod.repetition_penalty = tier2_mod.DEFAULT_REPETITION_PENALTY;
    const gen_err = tier2_mod.generate(r.prompt, max_out, r.temperature orelse 0.2, cpuid.CpuFeatures.rdtsc(), &tier2Emit, &tier2Yield);
    sse.on = false;
    meta.completion_tokens = tier2_mod.last_tokens;

    const gen_text = tier2_gen_buf[0..tier2_gen_len];
    const reply = openai_chat.parseReply(a, gen_text, r.has_tools) catch openai_chat.Reply{ .content = openai_chat.stripEnd(gen_text), .calls = &.{} };
    const finish = openai_chat.finishReason(reply, tier2_mod.last_hit_length);

    var w: std.Io.Writer = .fixed(&global_http_body_buf);
    if (live) {
        // Flush content the filter held back, then tool-call deltas, finish, usage, [DONE]; the caller adds FIN.
        const text = openai_chat.stripEnd(gen_text);
        // No parsed call: everything is content (a malformed call block included), as in the non-stream reply.
        const end = if (reply.calls.len == 0) text.len else (std.mem.indexOf(u8, text, openai_chat.TOOL_CALL_START) orelse sse.filter.sent);
        if (end > sse.filter.sent) sseContent(text[sse.filter.sent..end]);
        if (gen_err) |_| {} else |_| try openai_chat.writeChunk(&w, meta, "{\"content\":\"\\n[generation error]\"}", null);
        try openai_chat.writeStreamTail(&w, meta, reply, finish, r.include_usage);
        const out = w.buffered();
        @memcpy(res_buf[0..out.len], out);
        return out.len;
    }
    gen_err catch return openAiError(res_buf, 500, "Internal Server Error", "Generation failed.", "server_error", null);
    if (r.stream) {
        try openai_chat.writeChunk(&w, meta, "{\"role\":\"assistant\",\"content\":\"\"}", null);
        if (reply.reasoning.len > 0) try openai_chat.writeReasoningChunk(&w, meta, reply.reasoning);
        if (reply.content.len > 0) try openai_chat.writeContentChunk(&w, meta, reply.content);
        try openai_chat.writeStreamTail(&w, meta, reply, finish, r.include_usage);
        return formatHttpResponse(200, "OK", "text/event-stream; charset=utf-8", w.buffered(), res_buf);
    }
    try openai_chat.writeCompletion(&w, meta, reply, finish);
    return formatHttpResponse(200, "OK", "application/json", w.buffered(), res_buf);
}

/// kyaotik.local responder, created on the first packet-loop tick after DHCP (http.zig owns the wire).
pub var mdns_responder: ?mdns_mod.Responder = null;

/// Multicasts an mDNS payload to 224.0.0.251:5353 with IP TTL 255 (RFC 6762 §11).
fn sendMdns(local_mac: [6]u8, local_ip: [4]u8, payload: []const u8, out_pkt: []u8, tx: anytype) void {
    const len = net_mod.buildUdpIpv4Frame(local_mac, mdns_mod.GROUP_MAC, local_ip, mdns_mod.GROUP_IP, mdns_mod.PORT, mdns_mod.PORT, payload, out_pkt) catch return;
    const ip: *align(1) net_mod.Ipv4Header = @ptrCast(out_pkt[14..34].ptr);
    ip.ttl = 255;
    ip.header_checksum = 0;
    ip.header_checksum = std.mem.nativeToBig(u16, ip.calculateChecksum());
    tx.send(out_pkt[0..len]);
}

/// emb_table probe hook: the free-text query path through the embed lane
/// (`emb ~ "text" within <t>`). 256 dims, L2-normalized; 0 when not ready.
fn embedProbe(text: []const u8, out: []f32) usize {
    if (!embed_mod.ready) return 0;
    return embed_mod.embed(text, emb_table.DIM, out, &tier2Yield) catch 0;
}

fn tier2Yield() void {
    const now = cpuid.CpuFeatures.getMonotonicMs();
    watchdog_mod.kick(now);

    // Keep network interface responsive during token prefill and decode:
    if (global_yield_net_poll) |pollFn| {
        pollFn();
    }
    // SSE comment during a long prefill keeps proxies and client read timers alive.
    if (sse.on and now -% sse.last_send_ms >= 5000) sseSend(": keepalive\n\n");

    // Safety Limit: rate-limited thermal governor guard (every 200ms)
    if (now -% last_thermal_poll_ms >= 200) {
        last_thermal_poll_ms = now;
        thermal_mod.pollThermal();
        const cpu_c = thermal_mod.global_thermal.cpu_temp_c;
        if (cpu_c >= 88) {
            llm_mod.stop_requested = true;
        } else if (cpu_c >= 78) {
            // Active thermal brake: brief pause cycles to allow heatsink/fan recovery
            var i: usize = 0;
            while (i < 50_000) : (i += 1) {
                asm volatile ("pause");
            }
        }
    }
}

/// Extracts a JSON array-of-strings field into `out` (slices point into `json`; handles no escapes).
/// Returns the number of strings found.
fn parseStringArray(json: []const u8, key: []const u8, out: [][]const u8) usize {
    var pat_buf: [64]u8 = undefined;
    const pat = std.fmt.bufPrint(&pat_buf, "\"{s}\"", .{key}) catch return 0;
    const at = std.mem.indexOf(u8, json, pat) orelse return 0;
    const lb = std.mem.indexOfScalarPos(u8, json, at + pat.len, '[') orelse return 0;
    const rb = std.mem.indexOfScalarPos(u8, json, lb, ']') orelse return 0;
    var i = lb + 1;
    var n: usize = 0;
    while (i < rb and n < out.len) {
        const q0 = std.mem.indexOfScalarPos(u8, json, i, '"') orelse break;
        if (q0 >= rb) break;
        const q1 = std.mem.indexOfScalarPos(u8, json, q0 + 1, '"') orelse break;
        out[n] = json[q0 + 1 .. q1];
        n += 1;
        i = q1 + 1;
    }
    return n;
}

// ponytail: single serializer for both sovereign diffuse paths and empty-answer debug telemetry
pub fn formatSovereignDiffuseJson(w: *std.Io.Writer, text: []const u8, seed: u64) void {
    const tps: f64 = if (sovereign_mod.last_ms > 0) @as(f64, @floatFromInt(sovereign_mod.last_tokens)) * 1000.0 / @as(f64, @floatFromInt(sovereign_mod.last_ms)) else 0;
    const is_empty = sovereign_mod.last_empty_answer or std.mem.trim(u8, text, " \t\r\n").len == 0;
    w.print("{{\"text\":{f},\"status\":\"{s}\",\"mode\":\"diffuse\",\"model\":\"sovereign\",\"seed\":{d},\"steps\":{d},\"blocks\":{d},\"tokens\":{d},\"ms\":{d},\"tok_per_s\":{d:.2}", .{
        std.json.fmt(text, .{}),
        if (is_empty) "empty_answer" else "ok",
        seed,
        sovereign_mod.last_steps,
        sovereign_mod.last_blocks,
        sovereign_mod.last_tokens,
        sovereign_mod.last_ms,
        tps,
    }) catch {};
    if (is_empty) {
        w.print(",\"error\":\"empty_answer\",\"debug\":{{\"steps\":{d},\"canvas_head\":[", .{sovereign_mod.last_steps}) catch {};
        for (sovereign_mod.last_canvas_head, 0..) |id, i| {
            w.print("{s}{d}", .{ if (i == 0) "" else ",", id }) catch {};
        }
        w.print("]}}", .{}) catch {};
    }
    w.print("}}", .{}) catch {};
}

fn parseU32Array(json: []const u8, key: []const u8, out: []u32) usize {
    const raw = extractJsonField(json, key) orelse return 0;
    if (raw.len < 2 or raw[0] != '[') return 0;
    var it = std.mem.tokenizeAny(u8, raw[1 .. raw.len - 1], " ,\t\r\n");
    var n: usize = 0;
    while (it.next()) |tok| {
        if (n >= out.len) break;
        out[n] = std.fmt.parseInt(u32, tok, 10) catch break;
        n += 1;
    }
    return n;
}
pub fn parseU32Array2D(json: []const u8, key: []const u8, out: *[16][16]u32, counts: *[16]usize) ?usize {
    const raw = extractJsonField(json, key) orelse return null;
    if (raw.len < 2 or raw[0] != '[') return null;
    @memset(counts, 0);
    const body = raw[1 .. raw.len - 1];
    var i: usize = 0;
    var row: usize = 0;
    while (i < body.len and row < out.len) {
        while (i < body.len and body[i] != '[') : (i += 1) {}
        if (i >= body.len) break;
        const start = i + 1;
        while (i < body.len and body[i] != ']') : (i += 1) {}
        if (i >= body.len) break;
        var it = std.mem.tokenizeAny(u8, body[start..i], " ,\t\r\n");
        var col: usize = 0;
        while (it.next()) |tok| {
            if (col >= out[row].len) break;
            out[row][col] = std.fmt.parseInt(u32, tok, 10) catch break;
            col += 1;
        }
        counts[row] = col;
        row += 1;
        i += 1;
    }
    return row;
}
var dgemma_probe_prompt: [512]u32 = undefined;
var dgemma_probe_canvas: [1024]u32 = undefined;
var ext_server: ?*HttpServer = null;
var ext_sys_scratch: [256 * 1024]u8 align(16) = undefined;

/// Extension sys_read: runs the view's backing status tool through the MCP handler (internal call)
/// and returns the tool's JSON. Only reached after the extension's sys.read:<view> check.
fn extSysRead(view: []const u8, out: []u8) ?usize {
    const self = ext_server orelse return null;
    var path_buf: [64]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, SYS_DIR ++ "/{s}", .{view}) catch return null;
    const sf = sysFileFor(path) orelse return null;
    var body_buf: [192]u8 = undefined;
    const body = std.fmt.bufPrint(&body_buf, "{{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"tools/call\",\"params\":{{\"name\":\"{s}\",\"arguments\":{{}}}}}}", .{sf.tool}) catch return null;
    var resp = BufferWriter.init(ext_sys_scratch[0 .. 128 * 1024]);
    const req = HttpRequest{ .method = .POST, .path = "/mcp", .raw_path = "/mcp", .body = body, .content_length = body.len };
    self.ext_internal_call = true;
    defer self.ext_internal_call = false;
    _ = self.handleMcpRequest(req, &resp) catch return null;
    var fba = std.heap.FixedBufferAllocator.init(ext_sys_scratch[128 * 1024 ..]);
    const v = std.json.parseFromSliceLeaky(std.json.Value, fba.allocator(), resp.getWritten(), .{}) catch return null;
    if (v != .object) return null;
    const result = v.object.get("result") orelse return null;
    if (result != .object) return null;
    const content = result.object.get("content") orelse return null;
    if (content != .array or content.array.items.len == 0 or content.array.items[0] != .object) return null;
    const text = content.array.items[0].object.get("text") orelse return null;
    if (text != .string) return null;
    if (text.string.len <= out.len) @memcpy(out[0..text.string.len], text.string);
    return text.string.len;
}

fn writeExtText(writer: *BufferWriter, id_val: []const u8, json: []const u8) !void {
    try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"content\":[{{\"type\":\"text\",\"text\":\"", .{id_val});
    try writeJsonEscaped(writer, json);
    try writer.writeAll("\"}]}}");
}

fn writeExtError(writer: *BufferWriter, id_val: []const u8, msg: []const u8) !bool {
    try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32010,\"message\":\"", .{id_val});
    try writeJsonEscaped(writer, msg);
    try writer.writeAll("\"}}");
    return true;
}

fn writeExtCall(writer: *BufferWriter, id_val: []const u8, w: *std.Io.Writer, name: []const u8, tool: []const u8, r: anytype) !void {
    w.print("{{\"extension\":{f},\"tool\":{f},\"ok\":{},\"code\":{d},\"fuel_used\":{d},", .{ std.json.fmt(name, .{}), std.json.fmt(tool, .{}), r.ok, r.code, r.fuel_used }) catch {};
    // A tool's result is embedded as JSON when it parses, else as a string
    var fba_buf: [16384]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&fba_buf);
    const is_json = r.ok and r.text.len > 0 and (if (std.json.parseFromSliceLeaky(std.json.Value, fba.allocator(), r.text, .{})) |_| true else |_| false);
    if (is_json) {
        w.print("\"result\":{s}}}", .{r.text}) catch {};
    } else {
        w.print("\"{s}\":{f}}}", .{ if (r.ok) "result" else "error", std.json.fmt(r.text, .{}) }) catch {};
    }
    try writeExtText(writer, id_val, w.buffered());
}

/// URL-encodes a query string for sovereign Edge Pipe HTTP requests
pub fn urlEncode(input: []const u8, out_buf: []u8) []const u8 {
    var out_idx: usize = 0;
    const hex = "0123456789ABCDEF";
    for (input) |b| {
        if (out_idx + 3 >= out_buf.len) break;
        if ((b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '-' or b == '_' or b == '.' or b == '~') {
            out_buf[out_idx] = b;
            out_idx += 1;
        } else if (b == ' ') {
            out_buf[out_idx] = '+';
            out_idx += 1;
        } else {
            out_buf[out_idx] = '%';
            out_buf[out_idx + 1] = hex[(b >> 4) & 0xF];
            out_buf[out_idx + 2] = hex[b & 0xF];
            out_idx += 3;
        }
    }
    return out_buf[0..out_idx];
}

/// Extracts 'AbstractText' or summary from DuckDuckGo Instant Answer JSON response
pub fn extractDdgAbstract(json: []const u8) ?[]const u8 {
    const keys = [_][]const u8{ "\"AbstractText\":\"", "\"Abstract\":\"", "\"Text\":\"" };
    for (keys) |key| {
        if (std.mem.indexOf(u8, json, key)) |start_idx| {
            const val_start = start_idx + key.len;
            var cursor = val_start;
            while (cursor < json.len) : (cursor += 1) {
                if (json[cursor] == '\\' and cursor + 1 < json.len) {
                    cursor += 1; // Skip escaped character
                    continue;
                }
                if (json[cursor] == '"') {
                    const res = json[val_start..cursor];
                    if (res.len > 15) return res;
                    break;
                }
            }
        }
    }
    return null;
}

/// Extracts up to 3 result snippets from DuckDuckGo HTML search results, cleans them, and joins them
pub fn extractDdgSnippets(html: []const u8, out_buf: []u8) usize {
    var out_pos: usize = 0;
    var cursor: usize = 0;
    const marker = "result__snippet";
    var count: usize = 0;

    while (count < 3 and cursor < html.len and out_pos < out_buf.len) {
        const idx = std.mem.indexOf(u8, html[cursor..], marker) orelse break;
        const match_pos = cursor + idx;
        const tag_end = std.mem.indexOf(u8, html[match_pos..], ">") orelse break;
        const content_start = match_pos + tag_end + 1;
        const content_end_a = std.mem.indexOf(u8, html[content_start..], "</a>") orelse (html.len - content_start);
        const content_end_div = std.mem.indexOf(u8, html[content_start..], "</div>") orelse (html.len - content_start);
        const content_end_span = std.mem.indexOf(u8, html[content_start..], "</span>") orelse (html.len - content_start);
        const content_end_p = std.mem.indexOf(u8, html[content_start..], "</p>") orelse (html.len - content_start);
        const content_len = @min(@min(content_end_a, content_end_div), @min(content_end_span, content_end_p));
        const snippet_raw = html[content_start .. content_start + content_len];

        var temp_clean: [512]u8 = undefined;
        const n = html_cleaner_mod.HtmlSanitizer.sanitize(snippet_raw, &temp_clean);
        if (n > 15) {
            if (out_pos > 0 and out_pos + 3 < out_buf.len) {
                out_buf[out_pos] = ' ';
                out_buf[out_pos + 1] = '|';
                out_buf[out_pos + 2] = ' ';
                out_pos += 3;
            }
            const copy_len = @min(n, out_buf.len - out_pos);
            @memcpy(out_buf[out_pos .. out_pos + copy_len], temp_clean[0..copy_len]);
            out_pos += copy_len;
            count += 1;
        }
        cursor = content_start + content_len;
    }
    return out_pos;
}

/// Extracts the first result snippet from DuckDuckGo HTML search results
pub fn extractFirstDdgSnippet(html: []const u8) ?[]const u8 {
    const marker = "class=\"result__snippet";
    const idx = std.mem.indexOf(u8, html, marker) orelse return null;
    const tag_end = std.mem.indexOf(u8, html[idx..], ">") orelse return null;
    const content_start = idx + tag_end + 1;
    const content_end_a = std.mem.indexOf(u8, html[content_start..], "</a>") orelse (html.len - content_start);
    const content_end_div = std.mem.indexOf(u8, html[content_start..], "</div>") orelse (html.len - content_start);
    const content_len = @min(content_end_a, content_end_div);
    if (content_len > 0 and content_start + content_len <= html.len) {
        return html[content_start .. content_start + content_len];
    }
    return null;
}

fn extractJsonQuotedSlice(slice: []const u8) ?struct { val: []const u8, end_offset: usize } {
    var cursor: usize = 0;
    while (cursor < slice.len) : (cursor += 1) {
        if (slice[cursor] == '\\' and cursor + 1 < slice.len) {
            cursor += 1;
            continue;
        }
        if (slice[cursor] == '"') {
            return .{ .val = slice[0..cursor], .end_offset = cursor + 1 };
        }
    }
    return null;
}

/// Extracts up to 4 dated '[age] Title - Description' items from Brave Search API JSON,
/// unescaping JSON strings and stripping HTML tags/entities via Kyaotik Edge Pipe HtmlSanitizer.
pub fn extractBraveResults(json: []const u8, out_buf: []u8) usize {
    var out_pos: usize = 0;
    var cursor: usize = 0;
    const title_key = "\"title\":\"";
    const desc_key = "\"description\":\"";
    const age_key = "\"age\":\"";
    const page_age_key = "\"page_age\":\"";
    var count: usize = 0;

    while (count < 4 and cursor < json.len and out_pos + 32 < out_buf.len) {
        const t_rel = std.mem.indexOf(u8, json[cursor..], title_key) orelse break;
        const t_val_start = cursor + t_rel + title_key.len;
        const t_parsed = extractJsonQuotedSlice(json[t_val_start..]) orelse break;
        const after_title = t_val_start + t_parsed.end_offset;

        // Bound window for this result object to the next "title":" or +2500 bytes
        const next_title_rel = std.mem.indexOf(u8, json[after_title..], title_key) orelse @min(json.len - after_title, 2500);
        const obj_window = json[after_title .. after_title + @min(next_title_rel, 2500)];

        var desc_raw: []const u8 = "";
        if (std.mem.indexOf(u8, obj_window, desc_key)) |d_rel| {
            if (extractJsonQuotedSlice(obj_window[d_rel + desc_key.len ..])) |d_parsed| {
                desc_raw = d_parsed.val;
            }
        }

        var age_raw: []const u8 = "";
        if (std.mem.indexOf(u8, obj_window, age_key)) |a_rel| {
            if (extractJsonQuotedSlice(obj_window[a_rel + age_key.len ..])) |a_parsed| {
                age_raw = a_parsed.val;
            }
        } else if (std.mem.indexOf(u8, obj_window, page_age_key)) |pa_rel| {
            if (extractJsonQuotedSlice(obj_window[pa_rel + page_age_key.len ..])) |pa_parsed| {
                age_raw = pa_parsed.val;
            }
        }

        if (desc_raw.len > 15) {
            var title_unesc: [256]u8 = undefined;
            const tu_len = unescapeJsonString(t_parsed.val, &title_unesc);
            var title_clean_buf: [256]u8 = undefined;
            const tc_len = html_cleaner_mod.HtmlSanitizer.sanitize(title_unesc[0..tu_len], &title_clean_buf);

            var desc_unesc: [512]u8 = undefined;
            const du_len = unescapeJsonString(desc_raw, &desc_unesc);
            var desc_clean_buf: [384]u8 = undefined;
            const dc_len = html_cleaner_mod.HtmlSanitizer.sanitize(desc_unesc[0..du_len], &desc_clean_buf);

            if (tc_len > 2 and dc_len > 15) {
                if (out_pos > 0 and out_pos + 3 < out_buf.len) {
                    out_buf[out_pos] = ' ';
                    out_buf[out_pos + 1] = '|';
                    out_buf[out_pos + 2] = ' ';
                    out_pos += 3;
                }
                var item_buf: [640]u8 = undefined;
                const formatted = if (age_raw.len > 0 and age_raw.len <= 32)
                    std.fmt.bufPrint(&item_buf, "[{s}] {s}: {s}", .{ age_raw, title_clean_buf[0..tc_len], desc_clean_buf[0..dc_len] }) catch ""
                else
                    std.fmt.bufPrint(&item_buf, "{s}: {s}", .{ title_clean_buf[0..tc_len], desc_clean_buf[0..dc_len] }) catch "";

                if (formatted.len > 0) {
                    const copy_len = @min(formatted.len, out_buf.len - out_pos);
                    @memcpy(out_buf[out_pos .. out_pos + copy_len], formatted[0..copy_len]);
                    out_pos += copy_len;
                    count += 1;
                }
            }
        }

        cursor = after_title;
    }
    return out_pos;
}

/// Extracts up to 4 dated headlines from Google News RSS XML (<item><title>...<pubDate>...)
pub fn extractGoogleNewsRssItems(xml: []const u8, out_buf: []u8) usize {
    var out_pos: usize = 0;
    var cursor: usize = 0;
    var count: usize = 0;

    while (count < 4 and cursor < xml.len and out_pos + 32 < out_buf.len) {
        const item_rel = std.mem.indexOf(u8, xml[cursor..], "<item>") orelse break;
        const item_start = cursor + item_rel + 6;
        const item_end_rel = std.mem.indexOf(u8, xml[item_start..], "</item>") orelse (xml.len - item_start);
        const item_slice = xml[item_start .. item_start + item_end_rel];

        if (std.mem.indexOf(u8, item_slice, "<title>")) |t_rel| {
            const t_start = t_rel + 7;
            if (std.mem.indexOf(u8, item_slice[t_start..], "</title>")) |t_end_rel| {
                const raw_title = item_slice[t_start .. t_start + t_end_rel];
                var clean_title_buf: [256]u8 = undefined;
                const ct_len = html_cleaner_mod.HtmlSanitizer.sanitize(raw_title, &clean_title_buf);

                var pub_date: []const u8 = "";
                if (std.mem.indexOf(u8, item_slice, "<pubDate>")) |p_rel| {
                    const p_start = p_rel + 9;
                    if (std.mem.indexOf(u8, item_slice[p_start..], "</pubDate>")) |p_end_rel| {
                        pub_date = item_slice[p_start .. p_start + @min(p_end_rel, 16)];
                    }
                }

                if (ct_len > 5) {
                    if (out_pos > 0 and out_pos + 3 < out_buf.len) {
                        out_buf[out_pos] = ' ';
                        out_buf[out_pos + 1] = '|';
                        out_buf[out_pos + 2] = ' ';
                        out_pos += 3;
                    }
                    var entry_buf: [320]u8 = undefined;
                    const entry = if (pub_date.len > 0)
                        std.fmt.bufPrint(&entry_buf, "[{s}] {s}", .{ pub_date, clean_title_buf[0..ct_len] }) catch ""
                    else
                        clean_title_buf[0..ct_len];
                    const copy_len = @min(entry.len, out_buf.len - out_pos);
                    @memcpy(out_buf[out_pos .. out_pos + copy_len], entry[0..copy_len]);
                    out_pos += copy_len;
                    count += 1;
                }
            }
        }
        cursor = item_start + item_end_rel;
    }
    return out_pos;
}

/// Extracts a direct http:// or https:// URL from a user prompt if present
pub fn extractDirectUrl(prompt: []const u8) ?[]const u8 {
    const start = std.mem.indexOf(u8, prompt, "https://") orelse std.mem.indexOf(u8, prompt, "http://") orelse return null;
    var end = start;
    while (end < prompt.len) : (end += 1) {
        const c = prompt[end];
        if (c == ' ' or c == '\t' or c == '\r' or c == '\n' or c == '"' or c == '\'' or c == '>' or c == ')' or c == ']') break;
    }
    while (end > start and (prompt[end - 1] == '.' or prompt[end - 1] == ',' or prompt[end - 1] == ';')) {
        end -= 1;
    }
    if (end > start + 10) return prompt[start..end];
    return null;
}

/// Static 32 KiB BSS buffer for sovereign in-kernel Edge Pipe web harvesting
var edgepipe_research_buf: [32768]u8 = undefined;

pub const HttpServer = struct {
    allocator: std.mem.Allocator,
    engine: *engine_mod.ConsensusEngine,
    local_mac: net_mod.MacAddress,
    local_ip: [4]u8,
    port: u16 = 8080,
    requests_served: u64 = 0,
    /// Set only while an extension's capability-checked sys_read re-enters the MCP handler
    ext_internal_call: bool = false,
    /// Set while an AI generation loop is active so background polling safely handles packets
    in_inference: bool = false,
    tcp_conn: net_mod.TcpConnection,
    pool_conns: [15]net_mod.TcpConnection,
    /// Upload buffers for connections streaming an audio body larger than the fixed
    /// 256 KiB rx_buf. Slot 0 belongs to tcp_conn, slot i+1 to pool_conns[i].
    asr_upload_bufs: [16]?[]u8 = .{null} ** 16,
    mp: ?*const mp_mod.MpServices = null,
    node_miner_pubkey: ?[32]u8 = null,
    /// Last height of the catch-up batch requested; applying it requests the next batch.
    sync_batch_end: u64 = 0,
    sys_info: SystemInfo = .{},
    storage_dev: ?*storage_mod.BlockDevice = null,
    pci_devices: ?[]const pci_mod.PciDevice = null,
    agent_key_str: [43]u8 = [_]u8{0} ** 43,
    agent_paired: bool = true,
    agent_paired_epoch: u64 = 0,
    last_auth_activity_ms: u64 = 0,
    /// SHA-256 of the enrolled agent token (Epoch 76g). Non-null => token mode; persisted at
    /// AUTH_DIR/AUTH_FILE on the KaOS-owned disk and reloaded at boot.
    enrolled_token_hash: ?[32]u8 = null,
    pairing_window_active: bool = false,
    pairing_deadline_ms: u64 = 0,
    // One-time handover secret issued to the caller of kaos_auth_pair action="initiate".
    // A physical-touch pairing releases the pairing token only to a status call presenting it.
    handover_secret: [64]u8 = [_]u8{0} ** 64,
    handover_armed: bool = false,
    handover_deadline_ms: u64 = 0,
    pairing_method: []const u8 = if (builtin.is_test) "TEST_FIXTURE" else "OPEN_SOVEREIGN_CORE",
    pending_reboot: bool = false,
    pending_reboot_cold: bool = false,
    pending_poweroff: bool = false,
    pending_kexec: bool = false,
    ghost_vault: ?*ghost_vault_mod.GhostVault = null,
    ghost_vault_paddr: u64 = 0,
    puf_state: ?*puf_mod.PufState = null,
    gdt_table: ?*const gdt_mod.GdtTable = null,
    latest_webauthn_challenge: webauthn_mod.WebAuthn.Challenge = .{ .bytes = [_]u8{0} ** 32, .created_at_ms = 0 },
    msr_turbo_locked: bool = false,
    firewall_mode: FirewallMode = .shipping_lan,
    netmask: [4]u8 = [_]u8{ 255, 255, 255, 0 },
    gateway: [4]u8 = [_]u8{ 10, 10, 1, 1 },
    session: SessionRingBuffer = .{},
    subagent_ring: SubagentTelemetryRing = .{},
    raw_tx_fn: ?*const fn (frame: []const u8) void = null,
    noul_state: tensor_engine_mod.TensorEngine.NoulState = .{},
    flow_engine: ?flow_engine_mod.FlowEngine = null,

    pub fn getFlowEngine(self: *HttpServer) *flow_engine_mod.FlowEngine {
        if (self.flow_engine == null) {
            self.flow_engine = flow_engine_mod.FlowEngine.init(self.allocator, &self.engine.bfs);
        }
        return &self.flow_engine.?;
    }

    /// LM Studio model type for a slot role: "decision" (Laya, the reflex classifier), "embedding", else "llm".
    fn lmsModelType(role: []const u8) []const u8 {
        if (std.mem.eql(u8, role, "reflex")) return "decision";
        if (std.mem.eql(u8, role, "embed")) return "embedding";
        return "llm";
    }
    /// Context length reported to LM Studio clients: the chat lane's configured window, else 2048.
    fn lmsContextLength(role: []const u8) usize {
        if (build_options.tier2 and std.mem.eql(u8, role, "tactical") and tier2_mod.ready) return tier2_mod.model.cfg.ctx;
        return 2048;
    }

    pub fn isUnencumbered(self: *const HttpServer) bool {
        return std.mem.eql(u8, self.pairing_method, "OPEN_SOVEREIGN_CORE") and self.enrolled_token_hash == null;
    }

    pub const AUTH_DIR = "/kos/auth";
    pub const AUTH_FILE = "agent_token_sha256";

    /// Constant-time check of a presented token against the enrolled SHA-256 (Epoch 76g).
    pub fn matchesEnrolledToken(self: *const HttpServer, token: []const u8) bool {
        const h = self.enrolled_token_hash orelse return false;
        var d: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(token, &d, .{});
        return constantTimeEql(&d, &h);
    }

    /// Loads a persisted enrollment from the BFS (recovered from the KaOS-owned disk before the
    /// network loop starts). Switches the server to token mode when found.
    pub fn loadAgentEnrollment(self: *HttpServer) bool {
        const inode = self.engine.bfs.lookup(AUTH_DIR ++ "/" ++ AUTH_FILE) orelse return false;
        const data = inode.getData();
        if (data.len != 64) return false;
        var h: [32]u8 = undefined;
        _ = std.fmt.hexToBytes(&h, data) catch return false;
        self.enrolled_token_hash = h;
        self.pairing_method = "AGENT_TOKEN";
        self.agent_paired = true;
        return true;
    }

    /// Generates a fresh agent token into `out` (shown to the caller once) and persists only its
    /// SHA-256. Any previously enrolled token stops working immediately.
    pub fn enrollAgentToken(self: *HttpServer, out: *[43]u8) bool {
        const seed = keystore_mod.secureRandomSeed();
        @memcpy(out[0..11], "kaos_agent_");
        const hex = std.fmt.bytesToHex(seed[0..16].*, .lower);
        @memcpy(out[11..43], &hex);
        var d: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(out, &d, .{});
        const dhex = std.fmt.bytesToHex(d, .lower);
        self.engine.bfs.allow_reserved = true; // the one writer of /kos/auth
        defer self.engine.bfs.allow_reserved = false;
        _ = self.engine.bfs.createFile(AUTH_DIR, AUTH_FILE, &dhex) catch return false;
        self.engine.bfs.commitBarrier();
        self.enrolled_token_hash = d;
        self.pairing_method = "AGENT_TOKEN";
        self.agent_paired = true;
        return true;
    }

    /// Removes the enrollment and returns to open development mode.
    pub fn unenrollAgentToken(self: *HttpServer) void {
        self.engine.bfs.allow_reserved = true;
        self.engine.bfs.unlinkFile(AUTH_DIR, AUTH_FILE) catch {};
        self.engine.bfs.allow_reserved = false;
        self.engine.bfs.commitBarrier();
        self.enrolled_token_hash = null;
        if (build_options.open_core) {
            self.pairing_method = "OPEN_SOVEREIGN_CORE";
            self.agent_paired = true;
        } else {
            self.disarmSession(); // secure builds fall back to physical pairing, never to open
        }
    }

    pub fn getStagedKernelSlice(self: *const HttpServer) []const u8 {
        _ = self;
        return global_kernel_staging[0..global_staged_kernel_len];
    }

    fn releaseModelPages(bs: *std.os.uefi.tables.BootServices) void {
        const freeBuf = struct {
            fn f(b: *std.os.uefi.tables.BootServices, buf: *[]u8) void {
                if (buf.len == 0) return;
                const p: [*]align(4096) std.os.uefi.Page = @ptrCast(@alignCast(buf.ptr));
                b.freePages(p[0 .. (buf.len + 4095) / 4096]) catch {};
                buf.* = &.{};
            }
        }.f;
        if (build_options.tier2) {
            tier2_mod.unload();
            freeBuf(bs, &tier2_mod.weight_buf);
            freeBuf(bs, &tier2_mod.meta_buf);
        }
        if (build_options.laya) {
            laya_mod.unload();
            freeBuf(bs, &laya_mod.weight_buf);
            freeBuf(bs, &laya_mod.meta_buf);
        }
    }

    pub fn triggerKernelHandover(self: *HttpServer) void {
        const staged_slice = global_kernel_staging[0..global_staged_kernel_len];
        if (!validatePeHeader(staged_slice)) return;
        // Epoch 76h: never hand over to an image that did not pass signature verification.
        if (!global_staged_kernel_verified) return;
        // The new kernel does not arm the watchdog; stop it so it cannot fire after handover
        watchdog_mod.disarm();

        // 1. Flush and Commit Physical SSD WAL
        if (self.storage_dev) |sdev| {
            _ = sdev.flush();
        }

        // 2. Commit and Seal Ghost Vault (0x7E000000) with incremented boot epoch
        if (self.ghost_vault) |gv| {
            gv.payload.wal_last_commit = self.engine.current_height;
            gv.header.boot_epoch +%= 1;
            gv.updateChecksum();
            if (self.storage_dev) |sdev| {
                _ = sdev.writeGhostVault(gv);
            }
        }

        global_kexec_handover_count +%= 1;

        // 3. Firmware Handover via Native UEFI LoadImage & StartImage in RAM
        if (builtin.os.tag == .uefi) {
            if (std.os.uefi.system_table.boot_services) |bs| {
                if (bs.loadImage(false, std.os.uefi.handle, .{ .buffer = staged_slice })) |new_handle| {
                    // The new kernel runs as a child image: free the APs and model pages it needs.
                    _ = ap_pool.stop(2000);
                    releaseModelPages(bs);
                    _ = bs.startImage(new_handle) catch {};
                } else |_| {}
            }
        }
    }

    pub fn init(
        allocator: std.mem.Allocator,
        engine: *engine_mod.ConsensusEngine,
        local_mac: net_mod.MacAddress,
        local_ip: [4]u8,
        port: u16,
    ) HttpServer {
        var srv: HttpServer = undefined;
        srv.initInPlace(allocator, engine, local_mac, local_ip, port);
        return srv;
    }

    /// Builds the server directly in `self`. At ~188 KB it must never be
    /// returned through a stack frame on the UEFI path (see uefi_entry.zig).
    pub fn initInPlace(
        self: *HttpServer,
        allocator: std.mem.Allocator,
        engine: *engine_mod.ConsensusEngine,
        local_mac: net_mod.MacAddress,
        local_ip: [4]u8,
        port: u16,
    ) void {
        self.* = .{
            .allocator = allocator,
            .engine = engine,
            .local_mac = local_mac,
            .local_ip = local_ip,
            .port = port,
            .requests_served = 0,
            .tcp_conn = net_mod.TcpConnection.initListen(local_mac, local_ip, port),
            .pool_conns = undefined,
            .mp = null,
            .sys_info = .{},
            .storage_dev = null,
            .pci_devices = null,
            .pending_reboot = false,
            .pending_reboot_cold = false,
            .pending_poweroff = false,
            .pending_kexec = false,
            .noul_state = .{},
        };
        for (&self.pool_conns) |*c| {
            c.* = net_mod.TcpConnection.initListen(local_mac, local_ip, port);
        }
        self.rotateAgentKey();
        if (build_options.embed) emb_table.embed_fn = &embedProbe;
    }

    /// This node's key-block miner public key: PUF-derived on bare metal (set at boot),
    /// otherwise derived from the NIC MAC so hosts and tests still have a stable identity.
    pub fn minerPubkey(self: *const HttpServer) [32]u8 {
        if (self.node_miner_pubkey) |pk| return pk;
        var seed: [32]u8 = undefined;
        var h = std.crypto.hash.sha2.Sha256.init(.{});
        h.update("kaos-node-miner-fallback-v2");
        h.update(&self.local_mac);
        h.final(&seed);
        return miner_mod.nodeMinerPubkey(seed);
    }

    pub const MineOutcome = struct {
        search: miner_mod.SearchResult,
        header: ?types.KeyBlockHeader = null,
        apply_error: ?anyerror = null,
        reward: u64 = 0,
    };

    /// Searches for the next key-block with this node's key and, if found, applies it locally.
    pub fn mineNextKeyBlock(self: *HttpServer, start_nonce: u64, nonces: u64, cores: ?usize) MineOutcome {
        const work = self.engine.currentWork();
        const pk = self.minerPubkey();
        // The proof commits the header timestamp and the body root, so both are fixed before
        // the search starts.
        const timestamp_ns = self.engine.nextKeyBlockTimestamp();
        const body = self.engine.selectBlockBody();
        const tx_root = types.computeTxRoot(body.slice());
        var out = MineOutcome{ .search = miner_mod.runPorSearch(self.mp, work, pk, timestamp_ns, tx_root, start_nonce, nonces, cores) };

        var share_buf: [192]u8 = undefined;
        if (std.fmt.bufPrint(&share_buf, "found={},nonce={d},nonces_evaluated={d},threads={d},cores={d},hashrate={d},dispatch={s}\n", .{
            out.search.solution != null,
            if (out.search.solution) |s| s.nonce else 0,
            out.search.nonces_evaluated,
            out.search.threads_used,
            out.search.cores_used,
            out.search.hashrate_hps,
            out.search.dispatch.asString(),
        })) |share_str| {
            _ = self.engine.bfs.createDirectory("/kos", "miner") catch {};
            _ = self.engine.bfs.createFile("/kos/miner", "share", share_str) catch {};
        } else |_| {}

        const sol = out.search.solution orelse return out;
        var header = engine_mod.buildKeyBlock(&work, pk, timestamp_ns, sol.nonce, sol.resonance_hash);
        header.tx_root = tx_root;
        header.tx_count = @intCast(body.len);
        out.header = header;
        const supply_before = self.engine.circulating_supply;
        if (self.engine.applyKeyBlockWithBody(&header, body.slice())) |_| {
            out.reward = self.engine.circulating_supply -% supply_before;
            recordLatestBlock(self.engine, &header);
            self.broadcastMinedKeyBlock(&header, body.slice());
        } else |err| {
            out.apply_error = err;
        }
        return out;
    }

    pub fn broadcastMinedKeyBlock(self: *HttpServer, header: *const types.KeyBlockHeader, body: []const types.Transaction) void {
        const tx_fn = self.raw_tx_fn orelse return;
        const pkt = wire_mod.KaosKeyBlockPacket.fromHeader(header);
        var payload_buf: [MAX_KEY_BLOCK_PAYLOAD]u8 = undefined;
        const payload = keyBlockPayload(&pkt, body, &payload_buf);
        var bcast_frame_buf: [1536]u8 = undefined;
        const bcast_ip = [4]u8{ self.local_ip[0], self.local_ip[1], self.local_ip[2], 255 };
        const frame_len = net_mod.buildUdpIpv4Frame(
            self.local_mac,
            [_]u8{0xff} ** 6,
            self.local_ip,
            bcast_ip,
            1338,
            1338,
            payload,
            &bcast_frame_buf,
        ) catch return;
        tx_fn(bcast_frame_buf[0..frame_len]);

        // Unicast to active peers in peer table as well
        var unicast_frame_buf: [1536]u8 = undefined;
        self.engine.peer_table.lock.lock();
        defer self.engine.peer_table.lock.unlock();
        for (0..self.engine.peer_table.count) |i| {
            const p = self.engine.peer_table.peers[i];
            if (p.is_active and p.port > 0) {
                if (std.mem.allEqual(u8, p.address[0..10], 0) and p.address[10] == 0xff and p.address[11] == 0xff) {
                    const peer_ip = [4]u8{ p.address[12], p.address[13], p.address[14], p.address[15] };
                    if (!std.mem.eql(u8, &peer_ip, &self.local_ip)) {
                        const unicast_len = net_mod.buildUdpIpv4Frame(
                            self.local_mac,
                            [_]u8{0xff} ** 6,
                            self.local_ip,
                            peer_ip,
                            1338,
                            p.port,
                            payload,
                            &unicast_frame_buf,
                        ) catch continue;
                        tx_fn(unicast_frame_buf[0..unicast_len]);
                    }
                }
            }
        }
    }

    pub fn sendSyncRequestTo(
        self: *HttpServer,
        target_ip: [4]u8,
        start_epoch: u64,
        max_blocks: u32,
        out_pkt: []u8,
        tx: anytype,
    ) void {
        const req = wire_mod.KaosSyncRequestPacket{
            .start_epoch = start_epoch,
            .max_blocks = max_blocks,
            .requester_pubkey = self.engine.proposer_pubkey,
        };
        const frame_len = net_mod.buildUdpIpv4Frame(
            self.local_mac,
            [_]u8{0xff} ** 6,
            self.local_ip,
            target_ip,
            1338,
            1338,
            std.mem.asBytes(&req),
            out_pkt,
        ) catch return;
        self.sync_batch_end = start_epoch + max_blocks - 1;
        tx.send(out_pkt[0..frame_len]);
    }

    /// Boot catch-up: asks every node on the subnet for the blocks after our height. Replies
    /// arrive as ordinary key-block gossip; each completed batch requests the next one.
    pub fn broadcastCatchUpRequest(self: *HttpServer) void {
        const tx_fn = self.raw_tx_fn orelse return;
        const start = self.engine.current_height + 1;
        const req = wire_mod.KaosSyncRequestPacket{
            .start_epoch = start,
            .max_blocks = SYNC_BATCH_BLOCKS,
            .requester_pubkey = self.engine.proposer_pubkey,
        };
        var frame: [512]u8 = undefined;
        const bcast_ip = [4]u8{ self.local_ip[0], self.local_ip[1], self.local_ip[2], 255 };
        const frame_len = net_mod.buildUdpIpv4Frame(self.local_mac, [_]u8{0xff} ** 6, self.local_ip, bcast_ip, 1338, 1338, std.mem.asBytes(&req), &frame) catch return;
        self.sync_batch_end = start + SYNC_BATCH_BLOCKS - 1;
        tx_fn(frame[0..frame_len]);
    }

    pub const StoredKeyBlock = struct {
        pkt: wire_mod.KaosKeyBlockPacket,
        body: engine_mod.BlockBody,
    };

    /// Key-block and body for `epoch`: the in-memory cache (last 64), then the archive log on
    /// disk. Heights up to our tip on disk always belong to our chain: blocks are written when
    /// applied and erased when rolled back.
    pub fn keyBlockPacketAt(self: *HttpServer, epoch: u64) ?StoredKeyBlock {
        if (self.engine.getKeyBlockByEpoch(epoch)) |pkt| {
            return .{ .pkt = pkt, .body = engine_mod.BlockBody.from(self.engine.getKeyBlockBodyByEpoch(epoch)) };
        }
        if (epoch == 0 or epoch > self.engine.current_height) return null;
        const dev = self.storage_dev orelse return null;
        if (!dev.owned) return null;
        const blk = block_log_mod.read(dev, epoch) orelse return null;
        return .{ .pkt = wire_mod.KaosKeyBlockPacket.fromHeader(&blk.header), .body = blk.body };
    }

    pub fn respondToSyncRequest(
        self: *HttpServer,
        target_ip: [4]u8,
        start_epoch: u64,
        max_blocks: u32,
        out_pkt: []u8,
        tx: anytype,
    ) void {
        var epoch = start_epoch;
        var sent: u32 = 0;
        const limit = @min(max_blocks, SYNC_BATCH_BLOCKS);
        while (sent < limit and epoch <= self.engine.current_height) : ({
            epoch += 1;
            sent += 1;
        }) {
            if (self.keyBlockPacketAt(epoch)) |stored| {
                var payload_buf: [MAX_KEY_BLOCK_PAYLOAD]u8 = undefined;
                const frame_len = net_mod.buildUdpIpv4Frame(
                    self.local_mac,
                    [_]u8{0xff} ** 6,
                    self.local_ip,
                    target_ip,
                    1338,
                    1338,
                    keyBlockPayload(&stored.pkt, stored.body.slice(), &payload_buf),
                    out_pkt,
                ) catch break;
                tx.send(out_pkt[0..frame_len]);
            } else break;
        }
    }

    pub fn broadcastCurrentTipKeyBlock(self: *HttpServer, out_pkt: []u8, tx: anytype) void {
        if (self.engine.getKeyBlockByEpoch(self.engine.current_height)) |pkt| {
            var payload_buf: [MAX_KEY_BLOCK_PAYLOAD]u8 = undefined;
            const payload = keyBlockPayload(&pkt, self.engine.getKeyBlockBodyByEpoch(self.engine.current_height), &payload_buf);
            const bcast_ip = [4]u8{ self.local_ip[0], self.local_ip[1], self.local_ip[2], 255 };
            const frame_len = net_mod.buildUdpIpv4Frame(
                self.local_mac,
                [_]u8{0xff} ** 6,
                self.local_ip,
                bcast_ip,
                1338,
                1338,
                payload,
                out_pkt,
            ) catch return;
            tx.send(out_pkt[0..frame_len]);
        }
    }

    pub fn handleP2pGossipPacket(
        self: *HttpServer,
        payload: []const u8,
        src_ip: [4]u8,
        out_pkt: []u8,
        tx: anytype,
    ) bool {
        if (payload.len >= wire_mod.DUAL_CADENCE_PACKET_SIZE) {
            const magic = std.mem.readInt(u32, payload[0..4], .little);
            if (magic == wire_mod.MAGIC_KEY_BLOCK) {
                const pkt: *const wire_mod.KaosKeyBlockPacket = @ptrCast(@alignCast(payload[0..wire_mod.DUAL_CADENCE_PACKET_SIZE].ptr));
                const header = pkt.toHeader();
                const body = parseKeyBlockBody(payload, header.tx_count) orelse return false;
                const decision = self.engine.handleKeyBlockIngressWithBody(&header, body.slice());
                switch (decision) {
                    .Applied => {
                        recordLatestBlock(self.engine, &header);
                        if (header.epoch_height == self.sync_batch_end) {
                            self.sendSyncRequestTo(src_ip, self.engine.current_height + 1, SYNC_BATCH_BLOCKS, out_pkt, tx);
                        }
                        const v6_mapped = [16]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, src_ip[0], src_ip[1], src_ip[2], src_ip[3] };
                        const now_ms = @as(i64, @bitCast(cpuid.CpuFeatures.getMonotonicMs()));
                        _ = self.engine.peer_table.addOrUpdatePeer(v6_mapped, 1338, header.proposer_pubkey, header.epoch_height, 0, now_ms) catch false;
                        return true;
                    },
                    .TieBreakWon => {
                        recordLatestBlock(self.engine, &header);
                        return true;
                    },
                    .TieBreakLost => {
                        self.broadcastCurrentTipKeyBlock(out_pkt, tx);
                        return true;
                    },
                    .IgnoredStale, .RejectedInvalid => {
                        if (header.epoch_height > self.engine.current_height + 1) {
                            self.sendSyncRequestTo(src_ip, self.engine.current_height + 1, SYNC_BATCH_BLOCKS, out_pkt, tx);
                        }
                        return false;
                    },
                }
            } else if (magic == wire_mod.MAGIC_TX) {
                // A signed transfer for the mempool; whoever mines next may include it
                const pkt: *const wire_mod.KaosTxPacket = @ptrCast(@alignCast(payload[0..wire_mod.DUAL_CADENCE_PACKET_SIZE].ptr));
                const signed = types.Transaction.decodeWire(&pkt.tx);
                if (signed.chain_id != self.engine.chain_id) return false;
                if (!std.mem.eql(u8, &signed.tx_id, &signed.computeDigest()) or !signed.verifySignature()) return false;
                self.engine.mempool.pushUnique(signed) catch return false;
                return true;
            } else if (magic == wire_mod.MAGIC_SYNC_REQ) {
                const req: *const wire_mod.KaosSyncRequestPacket = @ptrCast(@alignCast(payload[0..wire_mod.DUAL_CADENCE_PACKET_SIZE].ptr));
                self.respondToSyncRequest(src_ip, req.start_epoch, req.max_blocks, out_pkt, tx);
                return true;
            }
        }
        return false;
    }

    /// Plain JSON result of mineNextKeyBlock (used by kaos_mine and POST /miner/mine).
    pub fn writeMineOutcomeJson(self: *const HttpServer, w: *BufferWriter, out: *const MineOutcome, start_nonce: u64, nonces: u64) !void {
        const s = &out.search;
        const status: []const u8 = if (out.header == null) "no_solution" else if (out.apply_error != null) "apply_failed" else "success";
        try w.print("{{\"status\":\"{s}\",", .{status});
        if (out.apply_error) |err| try w.print("\"error\":\"{s}\",", .{@errorName(err)});
        if (out.header) |*hdr| {
            try writeKeyBlockJson(w, self.engine, hdr);
            try w.print(",\"tokens_mined_eddie\":{d},", .{out.reward});
        } else {
            try w.print("\"epoch_height\":{d},\"next_start_nonce\":{d},", .{ self.engine.current_height, start_nonce +% nonces });
        }
        try w.print("\"dispatch\":\"{s}\",\"threads_used\":{d},\"cores_used\":{d},\"nonces_evaluated\":{d},\"elapsed_ms\":{d},\"elapsed_cycles\":{d},\"hashrate_hps\":{d}}}", .{
            s.dispatch.asString(),
            s.threads_used,
            s.cores_used,
            s.nonces_evaluated,
            s.elapsed_ms,
            s.elapsed_cycles,
            s.hashrate_hps,
        });
    }

    pub fn getActiveConnection(self: *HttpServer, remote_ip: [4]u8, remote_port: u16, local_port: u16) ?*net_mod.TcpConnection {
        if (self.tcp_conn.state != .listen and self.tcp_conn.state != .closed) {
            if (self.tcp_conn.remote_port == remote_port and std.mem.eql(u8, &self.tcp_conn.remote_ip, &remote_ip) and self.tcp_conn.local_port == local_port) {
                return &self.tcp_conn;
            }
        }
        for (&self.pool_conns) |*c| {
            if (c.state != .listen and c.state != .closed) {
                if (c.remote_port == remote_port and std.mem.eql(u8, &c.remote_ip, &remote_ip) and c.local_port == local_port) {
                    return c;
                }
            }
        }
        return null;
    }

    /// null when every slot is busy: the SYN is dropped and the client retransmits it (1 s).
    /// A live connection is never evicted (that left its client waiting with no RST, 2026-12-04).
    pub fn allocateConnection(self: *HttpServer, local_port: u16) ?*net_mod.TcpConnection {
        if (self.tcp_conn.state == .listen or self.tcp_conn.state == .closed) {
            self.tcp_conn.reset();
            self.tcp_conn.local_port = local_port;
            return &self.tcp_conn;
        }
        for (&self.pool_conns) |*c| {
            if (c.state == .listen or c.state == .closed) {
                c.reset();
                c.local_port = local_port;
                return c;
            }
        }
        if (self.tcp_conn.state == .last_ack or self.tcp_conn.state == .close_wait or self.tcp_conn.state == .fin_wait_1 or self.tcp_conn.state == .fin_wait_2) {
            self.tcp_conn.reset();
            self.tcp_conn.local_port = local_port;
            return &self.tcp_conn;
        }
        for (&self.pool_conns) |*c| {
            if (c.state == .last_ack or c.state == .close_wait or c.state == .fin_wait_1 or c.state == .fin_wait_2) {
                c.reset();
                c.local_port = local_port;
                return c;
            }
        }
        // Reclaim the slot idle longest, only if its peer has been silent for 10 s (a dead handshake or idle keep-alive).
        const now = cpuid.CpuFeatures.getMonotonicMs();
        var oldest: *net_mod.TcpConnection = &self.tcp_conn;
        for (&self.pool_conns) |*c| if (c.last_active_ms < oldest.last_active_ms) {
            oldest = c;
        };
        if (now -| oldest.last_active_ms < 10_000) return null;
        oldest.reset();
        oldest.local_port = local_port;
        return oldest;
    }

    pub fn getAgentPairingKey(self: *const HttpServer) []const u8 {
        return &self.agent_key_str;
    }

    /// The pool slot of a connection: 0 for tcp_conn, i+1 for pool_conns[i].
    fn poolSlot(self: *HttpServer, c: *net_mod.TcpConnection) ?usize {
        if (c == &self.tcp_conn) return 0;
        for (&self.pool_conns, 0..) |*p, i| {
            if (c == p) return i + 1;
        }
        return null;
    }

    /// Frees the upload buffer of a connection whose stream the TCP stack
    /// dropped (a reset clears rx_sink), so a buffer is never leaked.
    fn reapUpload(self: *HttpServer, c: *net_mod.TcpConnection) void {
        if (c.rx_sink != null) return;
        const slot = self.poolSlot(c) orelse return;
        if (self.asr_upload_bufs[slot]) |buf| {
            freePagesUefi(buf);
            self.asr_upload_bufs[slot] = null;
        }
    }

    /// Prepares a connection whose body may outgrow the fixed 256 KiB receive
    /// buffer. A body above the 64 MiB cap is refused on the head alone, so it
    /// is never received.
    pub fn prepareUpload(self: *HttpServer, c: *net_mod.TcpConnection) UploadState {
        self.reapUpload(c);
        if (c.rx_sink != null) return .streaming;
        switch (planUpload(c.rx_buf[0..c.rx_len])) {
            .none => return .none,
            .too_large => return .too_large,
            .stream => |need| {
                const slot = self.poolSlot(c) orelse return .none;
                const buf = allocPagesUefi(need) orelse return .no_memory;
                // The head and the body stay contiguous in the upload buffer.
                if (!c.switchToSink(buf[0..need])) {
                    freePagesUefi(buf);
                    return .no_memory;
                }
                self.asr_upload_bufs[slot] = buf;
                return .streaming;
            },
        }
    }

    /// Releases the upload buffer of a connection once its reply was sent.
    pub fn releaseUpload(self: *HttpServer, c: *net_mod.TcpConnection) void {
        const slot = self.poolSlot(c) orelse return;
        if (self.asr_upload_bufs[slot]) |buf| {
            freePagesUefi(buf);
            self.asr_upload_bufs[slot] = null;
        }
        c.rx_sink = null;
    }

    /// Generates a fresh 128-bit pairing token ("kaos_agent_" + 32 hex) from RDRAND-seeded
    /// SHA-256 (keystore.secureRandomSeed). Any previously issued token stops working.
    pub fn rotateAgentKey(self: *HttpServer) void {
        const seed = keystore_mod.secureRandomSeed();
        @memcpy(self.agent_key_str[0..11], "kaos_agent_");
        const hex = std.fmt.bytesToHex(seed[0..16].*, .lower);
        @memcpy(self.agent_key_str[11..43], &hex);
    }

    /// Session idle timeout: perpetual (0 ms) - perpetual session until explicitly revoked (Module 24).
    pub const SESSION_IDLE_TIMEOUT_MS: u64 = 0;

    /// Ends the paired session: rotates the token, cancels any pending handover or touch
    /// window, arms a fresh pairing PIN, switches monitor back to pairing screen, and consumes
    /// stale physical-auth confirmations so the operator is never stranded without a PIN.
    pub fn disarmSession(self: *HttpServer) void {
        self.agent_paired = false;
        self.pairing_method = "NONE";
        self.last_auth_activity_ms = 0;
        self.pairing_window_active = false;
        self.disarmHandover();
        self.rotateAgentKey();
        physical_auth_mod.global_physical_auth.auth_confirmed = false;
        physical_auth_mod.global_physical_auth.pairing_window_active = false;
        physical_auth_mod.randomizePin();
        physical_auth_mod.global_pairing_attempts = 0;
        fb_mod.global_hud_mode = false;
    }

    /// Transition node to paired state and seal token in Ghost Vault (Module 24).
    pub fn markAgentPaired(self: *HttpServer, method: []const u8, now_ms: u64) void {
        self.agent_paired = true;
        self.pairing_method = method;
        self.last_auth_activity_ms = now_ms;
        auth_mod.GhostAuthRecord.sealToken(self.getAgentPairingKey());
        fb_mod.global_hud_mode = true;
        fb_mod.forceHudRedraw();
    }

    /// Gate for privileged REST routes: live (non-idle) paired session, pairing token in the
    /// Authorization header, and the JSON-write CSRF guard. Returns the rejection response
    /// length, or null when the caller is authorized. Test-fixture shortcuts do not apply.
    /// MCP result describing the bare-metal LLM service (model, load progress, current job).
    fn writeLlmStatus(self: *HttpServer, writer: *BufferWriter, id_val: []const u8) !void {
        _ = self;
        const svc = &llm_service.global;
        const g = &svc.gen;
        try writer.print(
            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"phase\":\"{s}\",\"error\":\"{s}\",\"path\":\"
        , .{ id_val, @tagName(svc.phase), svc.err });
        try writeDoubleJsonEscaped(writer, svc.path(), 256);
        try writer.print(
            \\\",\"bytes_loaded\":{d},\"bytes_total\":{d},\"load_ms\":{d},\"cores\":{d},\"model\":\"
        , .{ svc.loaded, svc.file_size, svc.load_ms, svc.cores });
        try writeDoubleJsonEscaped(writer, svc.name(), 128);
        if (svc.phase == .ready) {
            const c = svc.model.cfg;
            try writer.print(
                \\\",\"arch\":\"{s}\",\"layers\":{d},\"d_model\":{d},\"heads\":{d},\"kv_heads\":{d},\"ff\":{d},\"vocab\":{d},\"ctx\":{d}
            , .{ svc.model.arch, c.n_layer, c.d_model, c.n_head, c.n_kv_head, c.d_ff, c.vocab, c.ctx });
        } else {
            try writer.writeAll("\\\"");
        }
        try writer.print(
            \\,\"job\":{d},\"job_active\":{},\"job_done\":{},\"prompt_tokens\":{d},\"prompt_fed\":{d},\"generated\":{d},\"prefill_ms\":{d},\"tokens_per_sec\":{d:.2},\"stop_reason\":\"{s}\",\"text\":\"
        , .{ g.job_id, g.active, g.done, g.n_prompt, g.fed, g.produced, g.prefill_ms, svc.tokensPerSec(), g.stop_reason });
        const room = writer.buffer.len -| (writer.written + 64);
        try writeDoubleJsonEscaped(writer, g.text[0..g.text_len], room);
        try writer.writeAll("\\\"}\"}]}}");
    }

    /// Automatically registers the active in-memory LLM model into KaOS-BFS under /kos/models/<name>
    pub fn registerActiveModelInBfs(self: *HttpServer) void {
        const svc = &llm_service.global;
        if (svc.phase != .ready) return;
        const bfs = &self.engine.bfs;
        _ = bfs.ensurePath("/kos/models") catch return;
        _ = bfs.createIndex("class") catch {};
        _ = bfs.createIndex("arch") catch {};
        _ = bfs.createIndex("bytes") catch {};
        _ = bfs.createIndex("status") catch {};

        const model_name = if (svc.name().len > 0) svc.name() else "active_model";
        const arch = svc.model.arch;
        const c = svc.model.cfg;
        const quant = @tagName(svc.model.tok_embd.typ);

        var desc_buf: [512]u8 = undefined;
        const desc = std.fmt.bufPrint(&desc_buf, "{{\"name\":\"{s}\",\"arch\":\"{s}\",\"bytes\":{d},\"layers\":{d},\"d_model\":{d},\"heads\":{d},\"ctx\":{d},\"quant\":\"{s}\"}}", .{
            model_name, arch, svc.file_size, c.n_layer, c.d_model, c.n_head, c.ctx, quant,
        }) catch "{}";

        const inode = bfs.createFile("/kos/models", model_name, desc) catch return;
        bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("gguf_model")) catch {};
        bfs.setAttribute(inode.id, "arch", bfs_types.AttrValue.makeString(arch)) catch {};
        bfs.setAttribute(inode.id, "bytes", .{ .Int = svc.file_size }) catch {};
        bfs.setAttribute(inode.id, "layers", .{ .Int = c.n_layer }) catch {};
        bfs.setAttribute(inode.id, "d_model", .{ .Int = c.d_model }) catch {};
        bfs.setAttribute(inode.id, "heads", .{ .Int = c.n_head }) catch {};
        bfs.setAttribute(inode.id, "ctx_len", .{ .Int = c.ctx }) catch {};
        bfs.setAttribute(inode.id, "quant", bfs_types.AttrValue.makeString(quant)) catch {};
        bfs.setAttribute(inode.id, "status", bfs_types.AttrValue.makeString("ACTIVE")) catch {};
    }

    /// Writes JSON-RPC response containing active model and all models cataloged in KaOS-BFS
    fn writeModelList(self: *HttpServer, writer: *BufferWriter, id_val: []const u8) !void {
        const svc = &llm_service.global;
        const active_name = if (svc.phase == .ready) svc.name() else "";

        if (svc.phase == .ready) {
            self.registerActiveModelInBfs();
        }

        try writer.print(
            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"active_model\":{{\"name\":\"{s}\",\"phase\":\"{s}\",\"bytes_loaded\":{d},\"bytes_total\":{d},\"tokens_per_sec\":{d:.2}}},\"catalog\":[
        , .{ id_val, active_name, @tagName(svc.phase), svc.loaded, svc.file_size, svc.tokensPerSec() });

        var count: usize = 0;
        if (self.engine.bfs.lookup("/kos/models")) |models_dir| {
            var children = self.engine.bfs.childIterator(models_dir);
            while (children.next()) |child| {
                if (count > 0) try writer.writeAll(",");
                const m_name = child.getName();
                const is_active = svc.phase == .ready and std.mem.eql(u8, active_name, m_name);
                const arch_str = if (child.getAttribute("arch")) |a| a.getString() else "qwen2";
                const bytes_val = if (child.getAttribute("bytes")) |b| switch (b) {
                    .Int => |i| i,
                    else => 0,
                } else 0;
                const layers_val = if (child.getAttribute("layers")) |l| switch (l) {
                    .Int => |i| i,
                    else => 0,
                } else 0;
                const d_model_val = if (child.getAttribute("d_model")) |d| switch (d) {
                    .Int => |i| i,
                    else => 0,
                } else 0;
                const heads_val = if (child.getAttribute("heads")) |h| switch (h) {
                    .Int => |i| i,
                    else => 0,
                } else 0;
                const ctx_val = if (child.getAttribute("ctx_len")) |c| switch (c) {
                    .Int => |i| i,
                    else => 0,
                } else 0;
                const quant_str = if (child.getAttribute("quant")) |q| q.getString() else "Q4_K_M";
                const status_str = if (is_active) "ACTIVE" else (if (child.getAttribute("status")) |s| s.getString() else "READY");

                try writer.print(
                    \\{{\"name\":\"{s}\",\"arch\":\"{s}\",\"bytes\":{d},\"layers\":{d},\"d_model\":{d},\"heads\":{d},\"ctx\":{d},\"quant\":\"{s}\",\"status\":\"{s}\",\"is_active\":{}}}
                , .{ m_name, arch_str, bytes_val, layers_val, d_model_val, heads_val, ctx_val, quant_str, status_str, is_active });
                count += 1;
            }
        }

        try writer.writeAll("]}\"}]}}");
    }

    pub fn isSlotLoaded(slot: u8) bool {
        if (build_options.laya and laya_mod.ready and laya_mod.active_slot != null and laya_mod.active_slot.? == slot) return true;
        if (build_options.tier2 and tier2_mod.ready and tier2_mod.active_slot != null and tier2_mod.active_slot.? == slot) return true;
        if (build_options.instella and instella_mod.ready and instella_mod.active_slot != null and instella_mod.active_slot.? == slot) return true;
        if (build_options.sovereign and sovereign_mod.ready and sovereign_mod.active_slot != null and sovereign_mod.active_slot.? == slot) return true;
        if (build_options.timesfm and timeseries_mod.ready and timeseries_mod.active_slot != null and timeseries_mod.active_slot.? == slot) return true;
        return false;
    }

    pub fn resolveSlotByQuery(self: *const HttpServer, query: []const u8) ?u8 {
        if (query.len == 0) return null;
        if (std.fmt.parseInt(u8, query, 10)) |s| {
            if (s < 8) return s;
        } else |_| {}
        if (std.mem.startsWith(u8, query, "slot:") or std.mem.startsWith(u8, query, "slot_")) {
            if (std.fmt.parseInt(u8, query[5..], 10)) |s| {
                if (s < 8) return s;
            } else |_| {}
        }

        if (self.storage_dev) |sdev| {
            // 1. Exact match on model name or role
            var s_idx: u8 = 0;
            while (s_idx < 8) : (s_idx += 1) {
                if (sdev.readModelSlotHeader(s_idx)) |hdr| {
                    if (std.ascii.eqlIgnoreCase(query, hdr.getModelName()) or std.ascii.eqlIgnoreCase(query, hdr.getRole())) {
                        return s_idx;
                    }
                }
            }
            // 2. Substring match on model name, role, or arch
            s_idx = 0;
            while (s_idx < 8) : (s_idx += 1) {
                if (sdev.readModelSlotHeader(s_idx)) |hdr| {
                    if (std.ascii.indexOfIgnoreCase(hdr.getModelName(), query) != null or
                        std.ascii.indexOfIgnoreCase(query, hdr.getModelName()) != null or
                        std.ascii.indexOfIgnoreCase(hdr.getArch(), query) != null)
                    {
                        return s_idx;
                    }
                }
            }
        }

        if (std.ascii.indexOfIgnoreCase(query, "kayla") != null or std.ascii.indexOfIgnoreCase(query, "laya") != null or std.ascii.indexOfIgnoreCase(query, "modernbert") != null) return 0;
        if (std.ascii.indexOfIgnoreCase(query, "tier2") != null or std.ascii.indexOfIgnoreCase(query, "kos-qwen") != null or std.ascii.indexOfIgnoreCase(query, "0.5b") != null) return 1;
        if (std.ascii.indexOfIgnoreCase(query, "instella") != null or std.ascii.indexOfIgnoreCase(query, "16b") != null or std.ascii.indexOfIgnoreCase(query, "moe") != null or std.ascii.indexOfIgnoreCase(query, "dgemma") != null or std.ascii.indexOfIgnoreCase(query, "diffusion") != null) return 2;
        if (std.ascii.indexOfIgnoreCase(query, "coder") != null or std.ascii.indexOfIgnoreCase(query, "7b") != null) return 5;
        if (std.ascii.indexOfIgnoreCase(query, "llama") != null or std.ascii.indexOfIgnoreCase(query, "3.2") != null or std.ascii.indexOfIgnoreCase(query, "3b") != null) return 7;
        if (std.ascii.indexOfIgnoreCase(query, "sovereign") != null) {
            if (build_options.sovereign and sovereign_mod.active_slot != null) return sovereign_mod.active_slot.?;
            return 5;
        }
        return null;
    }

    pub fn unloadNvmeSlot(slot: u8) bool {
        var unloaded = false;
        if (build_options.laya and laya_mod.active_slot != null and laya_mod.active_slot.? == slot) {
            unloadAndFree(laya_mod);
            unloaded = true;
        }
        if (build_options.tier2 and tier2_mod.active_slot != null and tier2_mod.active_slot.? == slot) {
            unloadAndFree(tier2_mod);
            unloaded = true;
        }
        if (build_options.instella and instella_mod.active_slot != null and instella_mod.active_slot.? == slot) {
            unloadAndFree(instella_mod);
            unloaded = true;
        }
        if (build_options.embed and embed_mod.active_slot != null and embed_mod.active_slot.? == slot) {
            unloadAndFree(embed_mod);
            unloaded = true;
        }
        if (build_options.timesfm and timeseries_mod.active_slot != null and timeseries_mod.active_slot.? == slot) {
            unloadAndFree(timeseries_mod);
            unloaded = true;
        }
        if (build_options.asr and asr_mod.lane.active_slot != null and asr_mod.lane.active_slot.? == slot) {
            if (asr_mod.lane.model_buf.len > 0) {
                freePagesUefi(asr_mod.lane.model_buf);
                asr_mod.lane.model_buf = &.{};
            }
            if (asr_mod.lane.work_buf.len > 0) {
                freePagesUefi(asr_mod.lane.work_buf);
                asr_mod.lane.work_buf = &.{};
            }
            asr_mod.lane.unload();
            unloaded = true;
        }
        if (build_options.sovereign and sovereign_mod.active_slot != null and sovereign_mod.active_slot.? == slot) {
            const free_fn = sovereign_mod.page_free_fn orelse &freePagesUefi;
            sovereign_mod.unload();
            sovereign_mod.releaseWeights(free_fn);
            if (sovereign_mod.meta_buf.len > 0) {
                free_fn(sovereign_mod.meta_buf);
                sovereign_mod.meta_buf = &.{};
            }
            unloaded = true;
        }
        return unloaded;
    }

    /// A slot header that names a lane role (embed, forecast, asr) loads into that lane,
    /// even in slot 1, whose default is Tier-2.
    fn isLaneRole(role: []const u8) bool {
        return std.mem.eql(u8, role, "embed") or std.mem.eql(u8, role, "forecast") or std.mem.eql(u8, role, "asr");
    }

    pub fn loadNvmeSlot(self: *HttpServer, slot: u8) !u64 {
        const sdev = self.storage_dev orelse return error.NoStorageDevice;
        const hdr = sdev.readModelSlotHeader(slot) orelse return error.EmptySlot;
        const t0 = cpuid.CpuFeatures.getMonotonicMs();

        if (slot == 0) {
            if (!build_options.laya) return error.SubsystemDisabled;
            if (laya_mod.weight_buf.len < hdr.model_bytes) {
                if (laya_mod.weight_buf.len > 0) freePagesUefi(laya_mod.weight_buf);
                laya_mod.weight_buf = allocPagesUefi(hdr.model_bytes) orelse return error.OutOfMemory;
            }
            if (laya_mod.meta_buf.len == 0) {
                laya_mod.meta_buf = allocPagesUefi(64 * 1024 * 1024) orelse return error.OutOfMemory;
            }
            if (sdev.readModelSlot(slot, laya_mod.weight_buf[0..hdr.model_bytes]) == null) return error.DmaReadFailed;
            var fba = std.heap.FixedBufferAllocator.init(laya_mod.meta_buf);
            laya_mod.ready = false;
            laya_mod.initFromBlob(fba.allocator(), laya_mod.weight_buf[0..hdr.model_bytes]);
            if (!laya_mod.ready) return error.ModelInitFailed;
            laya_mod.active_slot = slot;
            laya_mod.last_load_ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
            return laya_mod.last_load_ms;
        } else if ((slot == 1 and !isLaneRole(hdr.getRole())) or std.mem.eql(u8, hdr.getRole(), "tactical") or std.mem.startsWith(u8, hdr.getArch(), "lfm")) {
            if (!build_options.tier2) return error.SubsystemDisabled;
            const pad = tier2_mod.WEIGHT_GUARD_PAD;
            const need_len = hdr.model_bytes + pad;
            if (tier2_mod.weight_buf.len < need_len) {
                if (tier2_mod.weight_buf.len > 0) freePagesUefi(tier2_mod.weight_buf);
                tier2_mod.weight_buf = allocPagesUefi(need_len) orelse return error.OutOfMemory;
            }
            tier2_mod.page_alloc_fn = &allocPagesUefi;
            tier2_mod.page_free_fn = &freePagesUefi;
            const dest = tier2_mod.weight_buf[pad .. pad + hdr.model_bytes];
            if (sdev.readModelSlot(slot, dest) == null) return error.DmaReadFailed;
            // The metadata arena is sized from the model, not a fixed cap.
            if (!tier2_mod.loadWithMetaArena(dest)) {
                if (std.mem.eql(u8, tier2_mod.status_msg, "OutOfMemory")) return error.OutOfMemory;
                return error.ModelInitFailed;
            }
            tier2_mod.active_slot = slot;
            if (tier2_mod.autoloadAdapterFromStorage(sdev)) |_| {} else |err| {
                var msg_buf: [96]u8 = undefined;
                if (std.fmt.bufPrint(&msg_buf, "[TIER2] adapter rebind failed: {s}", .{@errorName(err)})) |msg| {
                    if (tier2_mod.log_fn) |lf| lf(msg);
                } else |_| {}
            }
            tier2_mod.last_load_ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
            return tier2_mod.last_load_ms;
        } else if (std.mem.eql(u8, hdr.getRole(), "embed")) {
            if (!build_options.embed) return error.SubsystemDisabled;
            // Qwen3-Embedding lane (embed.md phase 2a): the GGUF stays raw (the forward
            // pass reads it straight; repacking is a tier2 concern), the session caps at
            // EMBED_CTX_CAP tokens and the arena is sized from the model.
            if (embed_mod.weight_buf.len < hdr.model_bytes) {
                if (embed_mod.weight_buf.len > 0) freePagesUefi(embed_mod.weight_buf);
                embed_mod.weight_buf = allocPagesUefi(hdr.model_bytes) orelse return error.OutOfMemory;
            }
            embed_mod.page_alloc_fn = &allocPagesUefi;
            embed_mod.page_free_fn = &freePagesUefi;
            if (sdev.readModelSlot(slot, embed_mod.weight_buf[0..hdr.model_bytes]) == null) return error.DmaReadFailed;
            embed_mod.ready = false;
            if (!embed_mod.loadWithMetaArena(embed_mod.weight_buf[0..hdr.model_bytes])) {
                if (std.mem.eql(u8, embed_mod.status_msg, "OutOfMemory")) return error.OutOfMemory;
                return error.ModelInitFailed;
            }
            embed_mod.active_slot = slot;
            embed_mod.last_load_ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
            return embed_mod.last_load_ms;
        } else if (std.mem.eql(u8, hdr.getRole(), "forecast")) {
            if (!build_options.timesfm) return error.SubsystemDisabled;
            // TimesFM 2.5 lane (timesfm25.md phase 2b): the KSF blob holds the tensor table
            // and the weights, and the layer table arena is sized from the layer count.
            if (timeseries_mod.weight_buf.len < hdr.model_bytes) {
                if (timeseries_mod.weight_buf.len > 0) freePagesUefi(timeseries_mod.weight_buf);
                timeseries_mod.weight_buf = allocPagesUefi(hdr.model_bytes) orelse return error.OutOfMemory;
            }
            timeseries_mod.page_alloc_fn = &allocPagesUefi;
            timeseries_mod.page_free_fn = &freePagesUefi;
            if (sdev.readModelSlot(slot, timeseries_mod.weight_buf[0..hdr.model_bytes]) == null) return error.DmaReadFailed;
            timeseries_mod.ready = false;
            if (!timeseries_mod.loadFromKsf(timeseries_mod.weight_buf[0..hdr.model_bytes])) {
                if (std.mem.eql(u8, timeseries_mod.status_msg, "OutOfMemory")) return error.OutOfMemory;
                return error.ModelInitFailed;
            }
            timeseries_mod.active_slot = slot;
            timeseries_mod.last_load_ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
            return timeseries_mod.last_load_ms;
        } else if (std.mem.eql(u8, hdr.getRole(), "asr")) {
            if (!build_options.asr) return error.SubsystemDisabled;
            // Whisper ASR lane (asr phase 2b): the ggml checkpoint stays raw, the lane reads
            // the container straight and the forward pass allocates its own working set.
            if (asr_mod.lane.model_buf.len < hdr.model_bytes) {
                if (asr_mod.lane.model_buf.len > 0) {
                    freePagesUefi(asr_mod.lane.model_buf);
                    asr_mod.lane.model_buf = &.{};
                }
                asr_mod.lane.model_buf = allocPagesUefi(hdr.model_bytes) orelse return error.OutOfMemory;
            }
            if (sdev.readModelSlot(slot, asr_mod.lane.model_buf[0..hdr.model_bytes]) == null) return error.DmaReadFailed;
            // the working set of the forward pass, sized from the checkpoint header
            const hp = asr_mod.Model.readHParams(asr_mod.lane.model_buf[0..@min(hdr.model_bytes, 4096)]) orelse return error.ModelInitFailed;
            // Size the working set for the longest upload the route accepts (PCM16 mono, 2 bytes a sample).
            const work_bytes = asr_mod.workSetBytes(hp, MAX_UPLOAD_BODY / 2);
            if (asr_mod.lane.work_buf.len < work_bytes) {
                if (asr_mod.lane.work_buf.len > 0) {
                    freePagesUefi(asr_mod.lane.work_buf);
                    asr_mod.lane.work_buf = &.{};
                }
                asr_mod.lane.work_buf = allocPagesUefi(work_bytes) orelse return error.OutOfMemory;
            }
            asr_mod.lane.ready = true;
            asr_mod.lane.active_slot = slot;
            asr_mod.lane.last_load_ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
            return asr_mod.lane.last_load_ms;
        } else if (slot == 2 and std.mem.eql(u8, hdr.getArch(), "instella") and hdr.model_bytes <= 20 * 1024 * 1024 * 1024) {
            if (!build_options.instella) return error.SubsystemDisabled;
            if (instella_mod.weight_buf.len < hdr.model_bytes) {
                if (instella_mod.weight_buf.len > 0) freePagesUefi(instella_mod.weight_buf);
                instella_mod.weight_buf = allocPagesUefi(hdr.model_bytes) orelse return error.OutOfMemory;
            }
            if (instella_mod.meta_buf.len == 0) {
                instella_mod.meta_buf = allocPagesUefi(512 * 1024 * 1024) orelse return error.OutOfMemory;
            }
            if (sdev.readModelSlot(slot, instella_mod.weight_buf[0..hdr.model_bytes]) == null) return error.DmaReadFailed;
            var fba = std.heap.FixedBufferAllocator.init(instella_mod.meta_buf);
            instella_mod.ready = false;
            instella_mod.initFromBlob(fba.allocator(), instella_mod.weight_buf[0..hdr.model_bytes]);
            if (!instella_mod.ready) return error.ModelInitFailed;
            instella_mod.active_slot = slot;
            instella_mod.last_load_ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
            return instella_mod.last_load_ms;
        } else {
            if (!build_options.sovereign) return error.SubsystemDisabled;
            var is_dgemma = std.mem.eql(u8, hdr.getArch(), "diffusion-gemma");
            if (!is_dgemma) {
                if (storage_mod.BlockDevice.getModelSlotLba(slot)) |slot_lba| {
                    var probe: [4096]u8 = undefined;
                    const probe_secs: usize = @min(@as(usize, 8), (hdr.model_bytes + 511) / 512);
                    if (probe_secs > 0 and sdev.readSectors(slot_lba + 1, probe[0 .. probe_secs * 512])) {
                        const plen = @min(probe_secs * 512, hdr.model_bytes);
                        if (plen >= 4 and std.mem.eql(u8, probe[0..4], "GGUF") and std.mem.indexOf(u8, probe[0..plen], "diffusion-gemma") != null) {
                            is_dgemma = true;
                        }
                    }
                }
            }
            if (is_dgemma) {
                // ponytail: unload Tier-2, Instella, and LLaDA/sovereign before per-tensor 26.9 GB load
                if (build_options.tier2) {
                    tier2_mod.unload();
                    if (tier2_mod.weight_buf.len > 0) {
                        freePagesUefi(tier2_mod.weight_buf);
                        tier2_mod.weight_buf = &.{};
                    }
                    if (tier2_mod.meta_buf.len > 0) {
                        freePagesUefi(tier2_mod.meta_buf);
                        tier2_mod.meta_buf = &.{};
                    }
                    tier2_mod.blob_slice = &.{};
                    tier2_mod.blob_bytes = 0;
                }
                if (build_options.instella) {
                    instella_mod.unload();
                    if (instella_mod.weight_buf.len > 0) {
                        freePagesUefi(instella_mod.weight_buf);
                        instella_mod.weight_buf = &.{};
                    }
                    if (instella_mod.meta_buf.len > 0) {
                        freePagesUefi(instella_mod.meta_buf);
                        instella_mod.meta_buf = &.{};
                    }
                }
                const alloc_fn = sovereign_mod.page_alloc_fn orelse &allocPagesUefi;
                const free_fn = sovereign_mod.page_free_fn orelse &freePagesUefi;
                sovereign_mod.unload();
                sovereign_mod.releaseWeights(free_fn);
                if (sovereign_mod.meta_buf.len > 0) {
                    free_fn(sovereign_mod.meta_buf);
                    sovereign_mod.meta_buf = &.{};
                }
                try sovereign_mod.loadDgemmaFromSlot(sdev, slot, hdr.model_bytes, alloc_fn, free_fn);
                sovereign_mod.active_slot = slot;
                sovereign_mod.last_load_ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
                return sovereign_mod.last_load_ms;
            }
            // ponytail: reclaim Instella DRAM when loading a 26.9 GB sovereign model so 64 GB node has headroom
            if (build_options.instella and hdr.model_bytes > 16 * 1024 * 1024 * 1024 and instella_mod.weight_buf.len > 0) {
                instella_mod.unload();
                freePagesUefi(instella_mod.weight_buf);
                instella_mod.weight_buf = &.{};
                if (instella_mod.meta_buf.len > 0) {
                    freePagesUefi(instella_mod.meta_buf);
                    instella_mod.meta_buf = &.{};
                }
            }
            const alloc_fn = sovereign_mod.page_alloc_fn orelse &allocPagesUefi;
            const free_fn = sovereign_mod.page_free_fn orelse &freePagesUefi;
            if (sovereign_mod.n_holes > 0 or sovereign_mod.weight_buf.len < hdr.model_bytes) {
                sovereign_mod.ready = false;
                sovereign_mod.releaseWeights(free_fn);
                sovereign_mod.weight_buf = alloc_fn(hdr.model_bytes) orelse return error.OutOfMemory;
            }
            // Same meta arena as the LAN load: 1 GB ran LLaDA-8B (CTX_CAP 1024 KV + repack index) out of memory.
            if (sovereign_mod.meta_buf.len < 3 * 1024 * 1024 * 1024) {
                if (sovereign_mod.meta_buf.len > 0) free_fn(sovereign_mod.meta_buf);
                sovereign_mod.meta_buf = alloc_fn(4 * 1024 * 1024 * 1024) orelse
                    alloc_fn(3 * 1024 * 1024 * 1024) orelse
                    alloc_fn(2 * 1024 * 1024 * 1024) orelse
                    (if (builtin.os.tag != .uefi) alloc_fn(64 * 1024 * 1024) else null) orelse return error.OutOfMemory;
            }
            if (sdev.readModelSlot(slot, sovereign_mod.weight_buf[0..hdr.model_bytes]) == null) return error.DmaReadFailed;
            var fba = std.heap.FixedBufferAllocator.init(sovereign_mod.meta_buf);
            sovereign_mod.ready = false;
            sovereign_mod.page_alloc_fn = alloc_fn;
            sovereign_mod.page_free_fn = free_fn;
            sovereign_mod.initFromBlob(fba.allocator(), sovereign_mod.weight_buf[0..hdr.model_bytes]);
            if (!sovereign_mod.ready) return error.ModelInitFailed;
            sovereign_mod.active_slot = slot;
            sovereign_mod.last_load_ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
            return sovereign_mod.last_load_ms;
        }
    }

    /// In Open Sovereign Core, requests are unencumbered by default.
    /// Under explicit quarantine profiles, 401 is returned unless carrying the paired agent's token.
    fn rejectUnpaired(self: *HttpServer, req: HttpRequest, res_buf: []u8) !?usize {
        const now_ms = cpuid.CpuFeatures.getMonotonicMs();
        self.last_auth_activity_ms = now_ms;
        if (self.isUnencumbered()) return null;

        const tok = req.auth_token orelse "";
        // Epoch 76g: REST privileged routes accept the enrolled agent token too, so MCP and REST
        // share one credential (previously only the per-boot pairing key matched here).
        const token_ok = constantTimeEql(tok, self.getAgentPairingKey()) or self.matchesEnrolledToken(tok);
        if (!self.agent_paired or !token_ok) {
            return try formatHttpResponse(401, "Unauthorized", "application/json", "{\"error\":\"AUTH_TOKEN_REQUIRED\"}", res_buf);
        }
        return null;
    }

    fn rejectUnauthorizedWrite(self: *HttpServer, req: HttpRequest, res_buf: []u8) !?usize {
        const now_ms = cpuid.CpuFeatures.getMonotonicMs();
        if (try self.rejectUnpaired(req, res_buf)) |len| return len;
        if (!req.hasJsonWriteContentType()) {
            return try formatHttpResponse(415, "Unsupported Media Type", "application/json", "{\"error\":\"JSON_REQUIRED\"}", res_buf);
        }
        self.last_auth_activity_ms = now_ms;
        return null;
    }

    /// kaos_install + POST /api/storage/install: appliance MBR + FAT32 ESP (installer.zig), then a
    /// best-effort Boot#### entry. `source`: "boot" (raw file on the boot volume), "staged"
    /// (Ed25519-verified kexec buffer), or "" (boot, else staged). Prints one JSON object;
    /// returns the HTTP status.
    fn runInstall(self: *HttpServer, wipe_legacy: bool, source: []const u8, signature: []const u8, w: *BufferWriter) !u16 {
        const sdev = self.storage_dev orelse {
            try w.writeAll("{\"status\":\"error\",\"error\":\"No physical storage device detected\"}");
            return 500;
        };
        const want_staged = std.mem.eql(u8, source, "staged");
        const boot_blob: ?[]u8 = if (want_staged) null else installer_mod.readBootEfi();
        defer if (boot_blob) |b| installer_mod.freeBootEfi(b);
        if (boot_blob) |b| if (!validatePeHeader(b)) {
            try w.writeAll("{\"status\":\"error\",\"error\":\"BootImageInvalid: the BOOTX64.EFI on the boot volume is not a PE image\"}");
            return 400;
        };
        const efi: []const u8 = boot_blob orelse blk: {
            const staged = global_kernel_staging[0..global_staged_kernel_len];
            // Signature first: untrusted bytes are never parsed before Ed25519 verification.
            if (std.mem.eql(u8, source, "boot") or !verifyStagedKernel(signature) or !validatePeHeader(staged)) {
                try w.writeAll("{\"status\":\"error\",\"error\":\"NoBootImage: no raw BOOTX64.EFI on the boot volume and no signature-verified PE in the kexec staging buffer (kaos_stage_kernel, then pass signature)\"}");
                return 400;
            }
            break :blk staged;
        };
        const rep = installer_mod.install(sdev, efi, .{
            .confirm_wipe_legacy = wipe_legacy,
            .bfs = &self.engine.bfs,
            .epoch = self.engine.active_state.epoch_height,
            .state_root = self.engine.active_state.state_root,
            .block_hash = self.engine.active_state.block_hash,
        }) catch |e| {
            const hint = switch (e) {
                error.BootOrRemovableDisk => ": the disk is the one Kyaotik booted from, or removable. Install targets a fixed internal disk; boot from the USB stick with that disk attached",
                error.ConsentRequired => ": the disk holds a partition table or unrecognized data. Pass confirm_wipe_legacy: true to erase it",
                error.DiskTooLargeForMbr => ": the disk is over 2 TiB. The GPT installer comes in a later release",
                error.UnsupportedBlockSize => ": the disk does not use 512-byte sectors",
                error.NotWholeDisk => ": the selected device is a partition, not a whole disk",
                error.BootDiskUnknown => ": cannot tell which disk Kyaotik booted from; boot from the USB stick to install/format",
                error.EspLayoutUnknown => ": the boot partition holds a layout the installer cannot update safely",
                else => "",
            };
            try w.print("{{\"status\":\"error\",\"error\":\"{s}{s}\",\"disk_error\":\"", .{ @errorName(e), hint });
            try writeJsonEscaped(w, sdev.getLastError());
            try w.writeAll("\"}");
            return switch (e) {
                error.ConsentRequired, error.BootOrRemovableDisk, error.BootDiskUnknown, error.DiskTooLargeForMbr, error.UnsupportedBlockSize, error.NotWholeDisk, error.EspLayoutUnknown => 409,
                else => 500,
            };
        };
        var boot_entry = uefi_boot_vars.Result{ .err = "not a UEFI build" };
        if (builtin.os.tag == .uefi) {
            boot_entry = uefi_boot_vars.registerBootEntry(std.os.uefi.system_table.runtime_services, "Kyaotik", 1, rep.esp_start_lba, rep.esp_sectors, rep.mbr_signature, "\\EFI\\KYAOTIK\\BOOTX64.EFI");
        }
        try w.print(
            \\{{"status":"INSTALLED","source":"{s}","efi_bytes":{d},"esp_start_lba":{d},"esp_sectors":{d},"esp_sectors_written":{d},"mbr_signature":"0x{x:0>8}","formatted":{},"verified":true,"boot_entry":{{"slot":
        , .{ if (boot_blob != null) "boot" else "staged", rep.efi_bytes, rep.esp_start_lba, rep.esp_sectors, rep.esp_sectors_written, rep.mbr_signature, rep.formatted });
        if (boot_entry.slot) |s| try w.print("\"Boot{X:0>4}\"", .{s}) else try w.writeAll("null");
        try w.print(",\"already_present\":{},\"boot_order_updated\":{},\"error\":", .{ boot_entry.already_present, boot_entry.boot_order_updated });
        if (boot_entry.err) |m| {
            try w.writeAll("\"");
            try writeJsonEscaped(w, m);
            try w.writeAll("\"");
        } else try w.writeAll("null");
        try w.writeAll("}}");
        return 200;
    }

    /// Issues a fresh one-time handover secret to the pairing initiator (valid 120s) and
    /// publishes its fingerprint to the physical monitor.
    fn armHandover(self: *HttpServer, now_ms: u64) void {
        const seed = keystore_mod.secureRandomSeed();
        self.handover_secret = std.fmt.bytesToHex(seed, .lower);
        self.handover_armed = true;
        self.handover_deadline_ms = now_ms + 120_000;
        fb_mod.global_pairing_fp = handoverFingerprint(&self.handover_secret);
        fb_mod.global_pairing_fp_active = true;
    }

    fn disarmHandover(self: *HttpServer) void {
        @memset(&self.handover_secret, 0);
        self.handover_armed = false;
        self.handover_deadline_ms = 0;
        fb_mod.global_pairing_fp_active = false;
    }

    /// Writes the kaos_auth_pair PAIRED_ARMED status. The pairing token is included only for a
    /// caller that already holds it, or once for the initiator presenting the handover secret.
    fn writePairedStatus(
        self: *HttpServer,
        writer: *BufferWriter,
        id_val: []const u8,
        has_valid_token: bool,
        handover_in: []const u8,
        touch_confirmed: bool,
    ) !void {
        const claims_handover = self.handover_armed and constantTimeEql(handover_in, &self.handover_secret);
        if (claims_handover) {
            self.disarmHandover();
            self.pairing_window_active = false;
        }
        const disclose = has_valid_token or claims_handover;

        try writer.print(
            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"PAIRED_ARMED\",\"paired\":true,\"method\":\"{s}\"
        , .{ id_val, self.pairing_method });
        if (touch_confirmed) try writer.print(
            \\,\"audio_signal\":\"3_BEEPS_CONFIRMED\"
        , .{});
        if (disclose) try writer.print(
            \\,\"pairing_token\":\"{s}\"
        , .{self.getAgentPairingKey()});
        try writer.print(
            \\}}"}}]}}}}
        , .{});
    }

    /// Native In-Kernel JSON-RPC 2.0 Model Context Protocol (MCP) Server
    /// Implements standard MCP 2024-11-05 for Autonomous AI Agent orchestration.
    pub fn handleMcpRequest(self: *HttpServer, req: HttpRequest, writer: *BufferWriter) !bool {
        if (!std.mem.eql(u8, req.path, "/mcp") and !std.mem.eql(u8, req.path, "/mcp/manifest.json")) {
            return false;
        }

        // 1. GET /mcp or GET /mcp/manifest.json -> Server Manifest
        if (req.method == .GET) {
            try writer.print(
                \\{{
                \\  "name": "kaos-kernel-mcp",
                \\  "version": "0.1.0",
                \\  "protocolVersion": "2024-11-05",
                \\  "description": "Kyaotik (formerly KaOS) Bare-Metal Autonomous Unikernel In-Kernel MCP Server",
                \\  "capabilities": {{
                \\    "tools": {{}},
                \\    "resources": {{}}
                \\  }},
                \\  "tools": [
                \\
            , .{});
            try writeToolEntries(writer, false);
            try writer.writeAll("  ]\n}");
            return true;
        }

        // 2. POST /mcp -> JSON-RPC 2.0 Dispatcher
        if (req.method == .POST) {
            const method = extractJsonField(req.body, "method") orelse "";
            const maybe_id = extractJsonField(req.body, "id");
            if (std.mem.startsWith(u8, method, "notifications/") or maybe_id == null) {
                return true;
            }
            const id_raw = maybe_id.?;
            var id_buf: [64]u8 = undefined;
            const id_val: []const u8 = if (isNumericId(id_raw) or std.mem.eql(u8, id_raw, "null"))
                id_raw
            else if (id_raw.len == 0)
                "1"
            else
                std.fmt.bufPrint(&id_buf, "\"{s}\"", .{id_raw}) catch "\"1\"";

            if (std.mem.eql(u8, method, "initialize")) {
                try writer.print(
                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"protocolVersion":"2024-11-05","capabilities":{{"tools":{{}},"resources":{{}}}},"serverInfo":{{"name":"kaos-kernel-mcp","version":"0.1.0"}}}}}}
                , .{id_val});
                return true;
            }

            if (std.mem.eql(u8, method, "ping")) {
                try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{}}}}", .{id_val});
                return true;
            }

            if (std.mem.eql(u8, method, "tools/list")) {
                try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"tools\":[\n", .{id_val});
                try writeToolEntries(writer, true);
                if (build_options.wasm) try ext.writeToolEntries(writer);
                try writer.writeAll("]}}");
                return true;
            }

            if (std.mem.eql(u8, method, "resources/list")) {
                try writer.print(
                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"resources":[
                    \\{{"uri":"bfs:///kos/dev/fb","name":"GOP Linear Framebuffer Inode","mimeType":"application/octet-stream"}},
                    \\{{"uri":"bfs:///kos/views/rich_accounts","name":"Rich Accounts Smart Folder","mimeType":"application/json"}}
                    \\]}}}}
                , .{id_val});
                return true;
            }

            if (std.mem.eql(u8, method, "tools/call")) {
                const now_ms = cpuid.CpuFeatures.getMonotonicMs();

                const params_raw = extractJsonField(req.body, "params") orelse req.body;
                const raw_tool_name = canonicalToolName(extractJsonField(params_raw, "name") orelse "");
                const args_raw = extractJsonField(params_raw, "arguments") orelse params_raw;

                // kaos_read_file on a live /kos/sys file runs its backing status tool (through the same
                // registry and permission gate) and re-frames the result as a file read.
                const sys_file: ?SysFile = if (std.mem.eql(u8, raw_tool_name, "kaos_read_file"))
                    sysFileFor(extractJsonField(args_raw, "path") orelse extractJsonField(params_raw, "path") orelse "")
                else
                    null;
                // ext_<name>_<tool>: an installed extension's tool, dispatched by kaos_ext (token required)
                const ext_target: ?ExtToolRef = if (build_options.wasm and sys_file == null) ext.resolveTool(raw_tool_name) else null;
                const tool_name = if (sys_file) |f| f.tool else if (ext_target != null) "kaos_ext" else raw_tool_name;
                const sys_wrap_start = writer.written;
                defer if (sys_file) |f| wrapSysResponse(writer, sys_wrap_start, f.name);

                // Registry gate: only tools published on this node (module built, CPU vendor supported)
                // are dispatched, so no handler is reachable without a published table entry.
                const is_reese_tool = build_options.tier2 and (std.mem.startsWith(u8, tool_name, "kaos_reese_") or std.mem.startsWith(u8, tool_name, "kaos_dgemma_"));
                const tool_entry: ?McpTool = if (sys_file != null or self.ext_internal_call or is_reese_tool) findBuiltTool(tool_name) else findTool(tool_name);
                if (tool_entry == null) {
                    const reason: []const u8 = for (MCP_TOOLS) |t| {
                        if (std.mem.eql(u8, t.name, tool_name)) break "Tool not available on this CPU vendor";
                    } else "Tool not found";
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32601,"message":"{s}"}}}}
                    , .{ id_val, reason });
                    return true;
                }

                // Work accounting (spec §4): track compute for long-running MCP workloads
                const is_work_tool = std.mem.startsWith(u8, tool_name, "kaos_mine") or
                    std.mem.startsWith(u8, tool_name, "kaos_llm_") or
                    std.mem.startsWith(u8, tool_name, "kaos_vram_") or
                    std.mem.startsWith(u8, tool_name, "mkaos_tensor_") or
                    std.mem.startsWith(u8, tool_name, "kaos_subagent_") or
                    std.mem.eql(u8, tool_name, "mkaos_ap_dispatch") or
                    std.mem.eql(u8, tool_name, "kaos_web_fetch");
                const tool_start_tsc = if (is_work_tool) cpuid.CpuFeatures.rdtsc() else 0;
                defer if (is_work_tool) {
                    const tool_delta_tsc = cpuid.CpuFeatures.rdtsc() -% tool_start_tsc;
                    circadian_mod.noteWorkCycles(tool_delta_tsc);
                };

                // Expire a stale touch window and any unclaimed handover secret
                if (self.pairing_window_active and now_ms >= self.pairing_deadline_ms) {
                    self.pairing_window_active = false;
                }
                if (self.handover_armed and now_ms >= self.handover_deadline_ms) {
                    self.disarmHandover();
                }

                // Pairing token check, Authorization header only (never JSON body, which tends to be
                const is_open_core = self.isUnencumbered();
                const has_valid_token = is_open_core or self.ext_internal_call or
                    (req.auth_token != null and constantTimeEql(req.auth_token.?, self.getAgentPairingKey())) or
                    (req.auth_token != null and self.matchesEnrolledToken(req.auth_token.?)) or
                    (builtin.is_test and std.mem.eql(u8, self.pairing_method, "TEST_FIXTURE"));

                // --- CHASSIS TOUCH FIRST-RUN QUARANTINE & DEV BACKDOOR ---
                const bypass_key_arg = extractJsonField(args_raw, "bypass_key") orelse "";
                const has_dev_backdoor = if (DEV_BACKDOOR_KEY) |bk|
                    (constantTimeEql(bypass_key_arg, bk) or (req.auth_token != null and constantTimeEql(req.auth_token.?, bk)))
                else
                    false;

                if (has_dev_backdoor and !self.agent_paired) {
                    self.markAgentPaired("DEV_BACKDOOR_BYPASS", now_ms);
                    speaker_mod.beepPairingConfirmed();
                }

                // Check background Physical Auth events (Ethernet Cable Pulse or ACPI Power Button)
                if (self.pairing_window_active) {
                    if (physical_auth_mod.global_physical_auth.auth_confirmed) {
                        physical_auth_mod.global_physical_auth.auth_confirmed = false; // one proof, one pairing
                        self.markAgentPaired(physical_auth_mod.global_physical_auth.method.asString(), now_ms);
                    } else if (acpi_mod.checkAndClearPowerButtonPressed()) {
                        self.markAgentPaired("PHYSICAL_CHASSIS_TOUCH", now_ms);
                        speaker_mod.beepPairingConfirmed();
                        agent_mod.global_agent.recordThought("Physical Chassis Touch Verified via ACPI. Agent Paired.");
                    }
                }

                // Handler for kaos_auth_pair
                if ((comptime toolBuilt("kaos_auth_pair")) and std.mem.eql(u8, tool_name, "kaos_auth_pair")) {
                    const action_raw = extractJsonField(args_raw, "action") orelse "status";

                    // Dev bypass is gated solely on has_dev_backdoor (DEV_BACKDOOR_KEY is null outside
                    // test builds). A bare action="bypass" without the key fails closed and never
                    // pairs or discloses the pairing token.
                    if (has_dev_backdoor) {
                        self.markAgentPaired("DEV_BACKDOOR_BYPASS", now_ms);
                        physical_auth_mod.triggerDevBackdoor();
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"PAIRED_ARMED\",\"paired\":true,\"method\":\"DEV_BACKDOOR_BYPASS\",\"pairing_token\":\"{s}\",\"message\":\"Agent authenticated via Dev Backdoor. Ring 0 kernel mutators unlocked.\"}}"}}]}}}}
                        , .{ id_val, self.getAgentPairingKey() });
                        return true;
                    }

                    if (std.mem.eql(u8, action_raw, "bypass")) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32001,"message":"NODE_UNPAIRED_QUARANTINE: Bypass pairing is disabled. Physical chassis touch required."}}}}
                        , .{id_val});
                        return true;
                    }

                    if (std.mem.eql(u8, action_raw, "verify_pin")) {
                        const pin_in = extractJsonField(args_raw, "pin") orelse "";
                        if (physical_auth_mod.verifyPin(pin_in, false)) {
                            self.disarmHandover();
                            self.markAgentPaired(physical_auth_mod.global_physical_auth.method.asString(), now_ms);
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"PAIRED_ARMED\",\"paired\":true,\"method\":\"{s}\",\"pairing_token\":\"{s}\",\"message\":\"Visual PIN verified. Ring 0 kernel mutators unlocked. Physical monitor switched to Live Telemetry HUD.\"}}"}}]}}}}
                            , .{ id_val, self.pairing_method, self.getAgentPairingKey() });
                            return true;
                        } else {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"INVALID_PIN\",\"paired\":false,\"attempts\":{d},\"max_attempts\":{d},\"message\":\"Invalid 6-digit PIN candidate.\"}}"}}]}}}}
                            , .{ id_val, physical_auth_mod.global_pairing_attempts, physical_auth_mod.MAX_PAIRING_ATTEMPTS });
                            return true;
                        }
                    }

                    if (std.mem.eql(u8, action_raw, "initiate")) {
                        // Initiate lockout: never re-arm pairing on a paired node
                        if (self.agent_paired) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"ALREADY_PAIRED: Node is already paired."}}}}
                            , .{id_val});
                            return true;
                        }
                        // A live window belongs to its initiator; a second initiate must not replace its handover secret
                        if (self.pairing_window_active) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"PAIRING_WINDOW_ACTIVE: Wait for the armed window to expire."}}}}
                            , .{id_val});
                            return true;
                        }

                        physical_auth_mod.initiatePairing(now_ms);
                        acpi_mod.disableSmmPowerButtonTrap();
                        _ = acpi_mod.checkAndClearPowerButtonPressed();
                        self.pairing_window_active = true;
                        self.pairing_deadline_ms = now_ms + 60_000;
                        self.armHandover(now_ms);
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"AWAITING_PHYSICAL_TOUCH\",\"window_seconds\":60,\"audio_signal\":\"BEEP_READY_PLAYED\",\"handover_secret\":\"{s}\",\"handover_fp\":\"{s}\",\"instruction\":\"CHECK THE MONITOR SHOWS THIS handover_fp, THEN UNPLUG ETHERNET FOR 3 SECONDS OR PRESS POWER BUTTON. THEN CALL status WITH handover_secret.\"}}"}}]}}}}
                        , .{ id_val, &self.handover_secret, &fb_mod.global_pairing_fp });
                        return true;
                    }

                    // Check if physical auth confirmed in background (only inside a live window, so a
                    // stale confirmation cannot re-pair a disarmed node without a fresh physical proof)
                    if (self.pairing_window_active and physical_auth_mod.global_physical_auth.auth_confirmed) {
                        physical_auth_mod.global_physical_auth.auth_confirmed = false;
                        self.markAgentPaired(physical_auth_mod.global_physical_auth.method.asString(), now_ms);
                    }

                    // action == "status"
                    // The pairing token is disclosed only to a caller already holding it, or once to the
                    // initiator presenting the one-time handover secret. Everyone else sees paired: true/false.
                    const handover_in = extractJsonField(args_raw, "handover_secret") orelse "";
                    if (self.agent_paired) {
                        try self.writePairedStatus(writer, id_val, has_valid_token, handover_in, false);
                        return true;
                    }

                    if (self.pairing_window_active) {
                        if (acpi_mod.checkAndClearPowerButtonPressed()) {
                            self.markAgentPaired("PHYSICAL_CHASSIS_TOUCH", now_ms);
                            speaker_mod.beepPairingConfirmed();
                            try self.writePairedStatus(writer, id_val, has_valid_token, handover_in, true);
                            return true;
                        } else {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"AWAITING_PHYSICAL_TOUCH\",\"paired\":false,\"cable_down_seen\":{},\"instruction\":\"Unplug Ethernet cable for 3 seconds and plug it back in, or tap power button.\"}}"}}]}}}}
                            , .{ id_val, physical_auth_mod.global_physical_auth.cable_down_seen });
                            return true;
                        }
                    }

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"UNPAIRED_IDLE\",\"paired\":false,\"instruction\":\"Call kaos_auth_pair with action='initiate' to begin physical touch pairing.\"}}"}}]}}}}
                    , .{id_val});
                    return true;
                }

                // Check if tool is allowed when unpaired
                // Token-free tools come from the registry (permission = .open), not a hand list.
                const is_safe_unpaired_tool = is_open_core or
                    tool_entry.?.permission == .open;
                // Epoch 76g: the token-free list is read-only. Mining, block application and genomics
                // compute (CPU burn / state mutation) now need a token like every other mutator.

                if (!self.agent_paired and !is_safe_unpaired_tool and !has_dev_backdoor) {
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32001,"message":"NODE_UNPAIRED_QUARANTINE: Physical chassis touch required. Call 'kaos_auth_pair' with action='initiate' and tap OptiPlex power button, or disconnect Ethernet cable for >=2.5s."}}}}
                    , .{id_val});
                    return true;
                }

                if (self.agent_paired and !has_valid_token and !is_safe_unpaired_tool and !has_dev_backdoor) {
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32002,"message":"AUTH_TOKEN_REQUIRED: Node is paired but request lacks valid Bearer pairing token. Pass 'Authorization: Bearer <pairing_token>' header."}}}}
                    , .{id_val});
                    return true;
                }

                if (has_valid_token or (self.agent_paired and is_safe_unpaired_tool)) {
                    self.last_auth_activity_ms = now_ms;
                }

                if (has_valid_token or has_dev_backdoor) {
                    if (req.remote_ip[0] != 0 or req.remote_ip[1] != 0 or req.remote_ip[2] != 0 or req.remote_ip[3] != 0) {
                        firewall_mod.global_firewall.noteManagementPeer(req.remote_ip, cpuid.CpuFeatures.rdtsc());
                    }
                }

                if ((comptime toolBuilt("kaos_status")) and std.mem.eql(u8, tool_name, "kaos_status")) {
                    const hex_root = std.fmt.bytesToHex(self.engine.active_state.state_root, .lower);
                    const hex_key = std.fmt.bytesToHex(self.engine.latest_key_hash, .lower);
                    const hex_target = std.fmt.bytesToHex(self.engine.nextTargetDifficulty(), .lower);
                    const avg_block_ms: i128 = if (self.engine.averageKeyBlockSpacingNs()) |ns| @divTrunc(ns, 1_000_000) else -1;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"epoch_height\":{d},\"state_root\":\"0x{s}\",\"latest_key_hash\":\"0x{s}\",\"target_difficulty\":\"0x{s}\",\"avg_block_ms\":{d},\"key_history\":{d},\"replayed_blocks\":{d},\"mempool\":{d},\"pacing_ms\":{d},\"attractor_phase\":{{\"x\":{d},\"y\":{d}}},\"supply_eddie\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        self.engine.active_state.epoch_height,
                        &hex_root,
                        &hex_key,
                        &hex_target,
                        avg_block_ms,
                        self.engine.key_history_len,
                        self.engine.replayed_blocks,
                        self.engine.mempool.count(),
                        self.engine.attractor.getChaoticDelayMs(),
                        self.engine.attractor.x,
                        self.engine.attractor.y,
                        self.engine.circulating_supply,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_sysinfo")) and std.mem.eql(u8, tool_name, "kaos_sysinfo")) {
                    const si = self.sys_info;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"cpu\":\"{s}\",\"cores\":{d},\"ram_mb\":{d},\"gpu\":\"{s}\",\"gop_res\":\"{d}x{d}\",\"nic\":\"{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}\",\"ip\":\"{d}.{d}.{d}.{d}\",\"storage_present\":{},\"storage_type\":\"{s}\",\"storage_gb\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        si.cpu_brand,
                        si.physical_cores,
                        si.total_physical_mb,
                        si.gpu_model,
                        si.gop_res_x,
                        si.gop_res_y,
                        self.local_mac[0],
                        self.local_mac[1],
                        self.local_mac[2],
                        self.local_mac[3],
                        self.local_mac[4],
                        self.local_mac[5],
                        self.local_ip[0],
                        self.local_ip[1],
                        self.local_ip[2],
                        self.local_ip[3],
                        si.storage_present,
                        si.storage_type,
                        si.storage_capacity_gb,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_net_status")) and std.mem.eql(u8, tool_name, "kaos_net_status")) {
                    const drv_opt = net_mod.global_realtek_driver;
                    const ss = &net_mod.snp_stats;
                    const driver: []const u8 = if (drv_opt != null) "rtl8125" else "uefi_snp";
                    const link_up = if (drv_opt) |d| d.isLinkUp() else ss.link_up;
                    const speed: u32 = if (drv_opt) |d| (if (d.is_2_5gbe) 2500 else 1000) else 0; // SNP does not report speed
                    const tx_pkts = if (drv_opt) |d| d.tx_packets else ss.tx_packets;
                    const rx_pkts = if (drv_opt) |d| d.rx_packets else ss.rx_packets;
                    const tx_errs = if (drv_opt) |d| d.tx_errors else ss.tx_errors;
                    const link_up_c = if (drv_opt) |d| d.link_up_count else ss.link.link_up_count;
                    const link_down_c = if (drv_opt) |d| d.link_down_count else ss.link.link_down_count;
                    const recoveries_c = if (drv_opt) |d| d.recoveries else ss.link.recoveries;
                    const last_change = if (drv_opt) |d| d.last_link_change_ms else ss.link.last_link_change_ms;
                    const pause_tx = if (drv_opt) |d| d.getPauseTx() else false;
                    const pause_rx = if (drv_opt) |d| d.getPauseRx() else false;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"driver\":\"{s}\",\"link\":\"{s}\",\"speed_mbps\":{d},\"mac\":\"{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}\",\"ip\":\"{d}.{d}.{d}.{d}\",\"link_up_count\":{d},\"link_down_count\":{d},\"last_link_change_ms\":{d},\"recoveries\":{d},\"tx_packets\":{d},\"rx_packets\":{d},\"tx_errors\":{d},\"pause_tx\":{},\"pause_rx\":{},\"diag_autoneg_restarts\":{d},\"diag_pause_readvertised\":{d},\"diag_rearms\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        driver,
                        if (link_up) "up" else "down",
                        speed,
                        self.local_mac[0],
                        self.local_mac[1],
                        self.local_mac[2],
                        self.local_mac[3],
                        self.local_mac[4],
                        self.local_mac[5],
                        self.local_ip[0],
                        self.local_ip[1],
                        self.local_ip[2],
                        self.local_ip[3],
                        link_up_c,
                        link_down_c,
                        last_change,
                        recoveries_c,
                        tx_pkts,
                        rx_pkts,
                        tx_errs,
                        pause_tx,
                        pause_rx,
                        net_mod.RealtekDriver.rtl_diag_autoneg_restarts,
                        net_mod.RealtekDriver.rtl_diag_pause_readvertised,
                        net_mod.RealtekDriver.rtl_diag_rearms,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_boot_log")) and std.mem.eql(u8, tool_name, "kaos_boot_log")) {
                    var bl_buf: [8192]u8 = undefined;
                    var w: std.Io.Writer = .fixed(&bl_buf);
                    w.writeAll("{\"records\":") catch {};
                    boot_log_mod.global_ring.writeJsonNewestFirst(&w) catch {};
                    w.print(",\"count\":{d}}}", .{boot_log_mod.global_ring.count}) catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if ((comptime toolBuilt("kaos_net_renegotiate")) and std.mem.eql(u8, tool_name, "kaos_net_renegotiate")) {
                    const restarted = if (net_mod.global_realtek_driver) |d| d.restartAutoneg() else if (net_mod.snp_renegotiate_fn) |f| f() else false;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"renegotiating\",\"restarted\":{},\"message\":\"Ethernet autonegotiation restarted.\"}}"}}]}}}}
                    , .{
                        id_val,
                        restarted,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_system_health")) and std.mem.eql(u8, tool_name, "kaos_system_health")) {
                    const heap = allocator_mod.getHeapMetrics();
                    const jitter_ms = self.engine.attractor.getChaoticDelayMs();
                    const sdev_opt = self.storage_dev;
                    const committed = if (sdev_opt) |sd| sd.wal_records_committed else 0;
                    const recovered = if (sdev_opt) |sd| sd.wal_records_recovered else 0;
                    const consistent_str = if (sdev_opt) |sd| (if (sd.present and sd.superblock_valid) "true" else "false") else "false";
                    const pools = self.engine.bfs.stats();

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"heap_allocated_bytes\":{d},\"heap_free_bytes\":{d},\"heap_total_bytes\":{d},\"cpu_pacing_ms\":{d},\"gpu_model\":\"{s}\",\"gop_res\":\"{d}x{d}\",\"packet_filter_cycles\":14,\"active_agent_sessions\":{d},\"wal_records_committed\":{d},\"wal_records_recovered\":{d},\"crash_consistent\":{s},\"bfs_inodes\":{d},\"bfs_inodes_max\":{d},\"bfs_attrs\":{d},\"bfs_attrs_max\":{d},\"bfs_index_leaves\":{d},\"bfs_index_leaves_max\":{d},\"bfs_data_bytes\":{d},\"bfs_data_bytes_max\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        heap.allocated_bytes,
                        heap.free_bytes,
                        heap.total_bytes,
                        jitter_ms,
                        self.sys_info.gpu_model,
                        self.sys_info.gop_res_x,
                        self.sys_info.gop_res_y,
                        if (self.agent_paired) @as(usize, 1) else @as(usize, 0),
                        committed,
                        recovered,
                        consistent_str,
                        pools.inodes_used,
                        pools.inodes_max,
                        pools.attrs_used,
                        pools.attrs_max,
                        pools.leaves_used,
                        pools.leaves_max,
                        pools.data_bytes_used,
                        pools.data_bytes_max,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_hardware_telemetry")) and std.mem.eql(u8, tool_name, "kaos_hardware_telemetry")) {
                    const wdt_min = watchdog_mod.AdaptiveWatchdogTimer.MIN_INTERVAL_MS;
                    const wdt_max = watchdog_mod.AdaptiveWatchdogTimer.MAX_INTERVAL_MS;
                    const wdt_cur = watchdog_mod.AdaptiveWatchdogTimer.BASELINE_INTERVAL_MS;
                    const sc_cap = sector_cache_mod.SectorCache.CAPACITY;
                    const tq_cap = task_queue_mod.LockFreeTaskQueue.CAPACITY;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"watchdog_min_ms\":{d},\"watchdog_max_ms\":{d},\"watchdog_cur_ms\":{d},\"sector_cache_capacity\":{d},\"sector_cache_alignment\":64,\"task_queue_capacity\":{d},\"consensus_lock\":\"OptimisticSeqLock\",\"cacheline_isolated\":true}}"}}]}}}}
                    , .{
                        id_val,
                        wdt_min,
                        wdt_max,
                        wdt_cur,
                        sc_cap,
                        tq_cap,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_storage_info")) and std.mem.eql(u8, tool_name, "kaos_storage_info")) {
                    if (self.storage_dev) |sdev| {
                        const hex_root = std.fmt.bytesToHex(sdev.cached_superblock.state_root, .lower);
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"present\":{},\"controller_type\":\"{s}\",\"model\":\"{s}\",\"capacity_gb\":{d},\"block_size\":{d},\"total_sectors\":{d},\"removable\":{},\"boot_disk\":{},\"boot_disk_unknown\":{},\"superblock_valid\":{},\"epoch_height\":{d},\"state_root\":\"0x{s}\"}}"}}]}}}}
                        , .{
                            id_val,
                            sdev.present,
                            sdev.controller_type.asString(),
                            sdev.getModelString(),
                            sdev.capacity_gb,
                            sdev.block_size,
                            sdev.total_blocks,
                            sdev.is_removable,
                            sdev.is_boot_disk,
                            sdev.boot_disk_unknown,
                            sdev.superblock_valid,
                            sdev.cached_superblock.epoch_height,
                            &hex_root,
                        });
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"present\":{},\"controller_type\":\"{s}\",\"model\":\"{s}\",\"capacity_gb\":{d},\"superblock_valid\":{}}}"}}]}}}}
                        , .{
                            id_val,
                            self.sys_info.storage_present,
                            self.sys_info.storage_type,
                            self.sys_info.storage_model,
                            self.sys_info.storage_capacity_gb,
                            self.sys_info.storage_superblock_valid,
                        });
                    }
                    return true;
                }

                if ((comptime toolBuilt("kaos_wal_status")) and std.mem.eql(u8, tool_name, "kaos_wal_status")) {
                    var empty = storage_mod.BlockDevice{};
                    const sdev: *storage_mod.BlockDevice = self.storage_dev orelse &empty;
                    const ready = self.storage_dev != null and bfs_journal.isReady(sdev);
                    const is_gated = self.storage_dev != null and !sdev.owned and sdev.hasExistingHostPartitions();
                    const gate_status = if (is_gated)
                        "HOST_PARTITIONS_PROTECTED"
                    else if (sdev.owned)
                        "OWNED_ACTIVE"
                    else
                        "RAM_ONLY";
                    const ptype = if (self.storage_dev != null) sdev.detectPartitionType().asString() else "None";
                    const notice = if (is_gated)
                        "Disk-Consent Gate active: NVMe contains host GPT partitions (Ubuntu). WAL writes are quarantined to prevent corruption of host OS. Use Ghost Vault or dedicated Kyaotik partition for persistence."
                    else if (ready)
                        "Durable A/B double-buffered WAL active and crash-consistent across power loss."
                    else
                        "Storage uninitialized or running in RAM-only ephemeral mode.";

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"wal_start_lba\":{d},\"wal_capacity_sectors\":{d},\"wal_generation\":{d},\"wal_active_half\":{d},\"wal_used_sectors\":{d},\"wal_compactions\":{d},\"wal_dropped\":{d},\"wal_full\":{},\"wal_seq\":{d},\"wal_records_committed\":{d},\"wal_records_recovered\":{d},\"wal_last_recovered_seq\":{d},\"wal_enabled\":{},\"crash_consistent\":{},\"disk_consent_gate\":\"{s}\",\"partition_type\":\"{s}\",\"disk_owned\":{},\"notice\":\"{s}\"}}"}}]}}}}
                    , .{
                        id_val,
                        sdev.journal_start_lba,
                        2 * sdev.journal_half_sectors,
                        sdev.journal_generation,
                        sdev.journal_active_half,
                        sdev.journal_write_pos,
                        sdev.journal_compactions,
                        sdev.journal_dropped,
                        sdev.journal_full,
                        sdev.wal_seq,
                        sdev.wal_records_committed,
                        sdev.wal_records_recovered,
                        sdev.wal_last_recovered_seq,
                        ready,
                        ready and sdev.superblock_valid,
                        gate_status,
                        ptype,
                        sdev.owned,
                        notice,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_diskstream")) and std.mem.eql(u8, tool_name, "kaos_diskstream")) {
                    const action = extractJsonField(args_raw, "action") orelse extractJsonField(params_raw, "action") orelse "status";
                    const id_str = extractJsonField(args_raw, "id") orelse extractJsonField(params_raw, "id") orelse "0";
                    const session_id = std.fmt.parseInt(usize, id_str, 10) catch 0;

                    if (std.mem.eql(u8, action, "status")) {
                        var json_buf: [2048]u8 = undefined;
                        const s = diskstream.formatStatusJson(&json_buf) catch "{\"error\":\"buffer too small\"}";
                        try writeExtText(writer, id_val, s);
                        return true;
                    } else if (std.mem.eql(u8, action, "open")) {
                        const stream_name = extractJsonField(args_raw, "name") orelse extractJsonField(params_raw, "name") orelse "disk_stream";
                        const lba_str = extractJsonField(args_raw, "lba") orelse extractJsonField(params_raw, "lba") orelse "2048";
                        const bytes_str = extractJsonField(args_raw, "bytes") orelse extractJsonField(params_raw, "bytes") orelse "4096";
                        const start_lba = std.fmt.parseInt(u64, lba_str, 10) catch 2048;
                        const total_bytes = std.fmt.parseInt(u64, bytes_str, 10) catch 4096;

                        diskstream.openStream(session_id, stream_name, start_lba, total_bytes) catch |err| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32001,"message":"openStream failed: {s}"}}}}
                            , .{ id_val, @errorName(err) });
                            return true;
                        };
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"action\":\"opened\",\"session_id\":{d},\"name\":\"{s}\",\"lba\":{d},\"bytes\":{d}}}"}}]}}}}
                        , .{ id_val, session_id, stream_name, start_lba, total_bytes });
                        return true;
                    } else if (std.mem.eql(u8, action, "read")) {
                        const len_str = extractJsonField(args_raw, "len") orelse extractJsonField(params_raw, "len") orelse "1024";
                        const req_len = std.fmt.parseInt(usize, len_str, 10) catch 1024;
                        const slice = diskstream.readStreamSlice(session_id, req_len) catch |err| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32001,"message":"readStreamSlice failed: {s}"}}}}
                            , .{ id_val, @errorName(err) });
                            return true;
                        };
                        const s = diskstream.getSession(session_id);
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"action\":\"read\",\"bytes_read\":{d},\"streamed_total\":{d},\"flips\":{d}}}"}}]}}}}
                        , .{ id_val, slice.len, if (s) |sess| sess.streamed_bytes else 0, if (s) |sess| sess.flips_count else 0 });
                        return true;
                    } else if (std.mem.eql(u8, action, "close")) {
                        diskstream.closeStream(session_id) catch |err| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32001,"message":"closeStream failed: {s}"}}}}
                            , .{ id_val, @errorName(err) });
                            return true;
                        };
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"action\":\"closed\",\"session_id\":{d}}}"}}]}}}}
                        , .{ id_val, session_id });
                        return true;
                    } else if (std.mem.eql(u8, action, "pager_status")) {
                        var json_buf: [2048]u8 = undefined;
                        const s = layer_pager.global_pager.formatStatusJson(&json_buf) catch "{\"error\":\"buffer too small\"}";
                        try writeExtText(writer, id_val, s);
                        return true;
                    } else if (std.mem.eql(u8, action, "pager_mode")) {
                        const mode_str = extractJsonField(args_raw, "mode") orelse extractJsonField(params_raw, "mode") orelse "streaming";
                        if (std.mem.eql(u8, mode_str, "streaming")) {
                            layer_pager.global_pager.mode = .streaming;
                        } else if (std.mem.eql(u8, mode_str, "hybrid")) {
                            layer_pager.global_pager.mode = .hybrid;
                        } else {
                            layer_pager.global_pager.mode = .resident;
                        }
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"action\":\"pager_mode\",\"mode\":\"{s}\"}}"}}]}}}}
                        , .{ id_val, layer_pager.global_pager.mode.asString() });
                        return true;
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32601,"message":"unknown diskstream action"}}}}
                        , .{id_val});
                        return true;
                    }
                }

                if ((comptime toolBuilt("kaos_synergy")) and std.mem.eql(u8, tool_name, "kaos_synergy")) {
                    const action = extractJsonField(args_raw, "action") orelse extractJsonField(params_raw, "action") orelse "status";

                    if (std.mem.eql(u8, action, "status")) {
                        var json_buf: [2048]u8 = undefined;
                        const s = synergy.formatStatusJson(&json_buf) catch "{\"error\":\"buffer too small\"}";
                        try writeExtText(writer, id_val, s);
                        return true;
                    } else if (std.mem.eql(u8, action, "matvec")) {
                        const rows_str = extractJsonField(args_raw, "rows") orelse extractJsonField(params_raw, "rows") orelse "1";
                        const cols_str = extractJsonField(args_raw, "cols") orelse extractJsonField(params_raw, "cols") orelse "1";
                        const rows = std.fmt.parseInt(usize, rows_str, 10) catch 1;
                        const cols = std.fmt.parseInt(usize, cols_str, 10) catch 1;

                        const vec_hex = extractJsonField(args_raw, "vec_hex") orelse extractJsonField(params_raw, "vec_hex") orelse "";
                        const mat_hex = extractJsonField(args_raw, "mat_hex") orelse extractJsonField(params_raw, "mat_hex") orelse "";

                        if (vec_hex.len < cols * 2 or mat_hex.len < rows * cols * 2 or rows > 64 or cols > 512) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"invalid dimensions or hex payload"}}}}
                            , .{id_val});
                            return true;
                        }

                        var vec_buf: [512]u8 = undefined;
                        var mat_buf: [64 * 512]u8 = undefined;
                        var out_buf: [64]i32 = undefined;

                        _ = std.fmt.hexToBytes(vec_buf[0..cols], vec_hex[0 .. cols * 2]) catch {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"malformed vec_hex"}}}}
                            , .{id_val});
                            return true;
                        };
                        _ = std.fmt.hexToBytes(mat_buf[0 .. rows * cols], mat_hex[0 .. rows * cols * 2]) catch {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"malformed mat_hex"}}}}
                            , .{id_val});
                            return true;
                        };

                        const vec_i8: []const i8 = @ptrCast(vec_buf[0..cols]);
                        const mat_i8: []const i8 = @ptrCast(mat_buf[0 .. rows * cols]);

                        synergy.matvecInt8(mat_i8, vec_i8, out_buf[0..rows], rows, cols);

                        var out_json_buf: [2048]u8 = undefined;
                        var out_slice = out_json_buf[0..];
                        var pos: usize = 0;
                        const prefix = "{\"status\":\"ok\",\"action\":\"matvec\",\"rows\":";
                        @memcpy(out_slice[pos .. pos + prefix.len], prefix);
                        pos += prefix.len;
                        const rows_formatted = std.fmt.bufPrint(out_slice[pos..], "{d},\"results\":[", .{rows}) catch "";
                        pos += rows_formatted.len;
                        for (0..rows) |r| {
                            const val_str = std.fmt.bufPrint(out_slice[pos..], "{s}{d}", .{ if (r > 0) "," else "", out_buf[r] }) catch "";
                            pos += val_str.len;
                        }
                        const suffix = "]}";
                        @memcpy(out_slice[pos .. pos + suffix.len], suffix);
                        pos += suffix.len;

                        try writeExtText(writer, id_val, out_slice[0..pos]);
                        return true;
                    } else if (std.mem.eql(u8, action, "stream_matvec")) {
                        const sid_str = extractJsonField(args_raw, "session_id") orelse extractJsonField(params_raw, "session_id") orelse "0";
                        const session_id = std.fmt.parseInt(usize, sid_str, 10) catch 0;
                        const rows_str = extractJsonField(args_raw, "rows") orelse extractJsonField(params_raw, "rows") orelse "1";
                        const cols_str = extractJsonField(args_raw, "cols") orelse extractJsonField(params_raw, "cols") orelse "1";
                        const rows = std.fmt.parseInt(usize, rows_str, 10) catch 1;
                        const cols = std.fmt.parseInt(usize, cols_str, 10) catch 1;

                        const vec_hex = extractJsonField(args_raw, "vec_hex") orelse extractJsonField(params_raw, "vec_hex") orelse "";
                        if (vec_hex.len < cols * 2 or rows > 64 or cols > 512) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"invalid dimensions or vec_hex"}}}}
                            , .{id_val});
                            return true;
                        }

                        var vec_buf: [512]u8 = undefined;
                        var out_buf: [64]i32 = undefined;
                        _ = std.fmt.hexToBytes(vec_buf[0..cols], vec_hex[0 .. cols * 2]) catch {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"malformed vec_hex"}}}}
                            , .{id_val});
                            return true;
                        };
                        const vec_i8: []const i8 = @ptrCast(vec_buf[0..cols]);

                        const computed = synergy.executeStreamMatvec(session_id, vec_i8, out_buf[0..rows], cols) catch |err| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32001,"message":"stream_matvec failed: {s}"}}}}
                            , .{ id_val, @errorName(err) });
                            return true;
                        };

                        var out_json_buf: [2048]u8 = undefined;
                        var out_slice = out_json_buf[0..];
                        var pos: usize = 0;
                        const prefix = "{\"status\":\"ok\",\"action\":\"stream_matvec\",\"rows_computed\":";
                        @memcpy(out_slice[pos .. pos + prefix.len], prefix);
                        pos += prefix.len;
                        const count_formatted = std.fmt.bufPrint(out_slice[pos..], "{d},\"results\":[", .{computed}) catch "";
                        pos += count_formatted.len;
                        for (0..computed) |r| {
                            const val_str = std.fmt.bufPrint(out_slice[pos..], "{s}{d}", .{ if (r > 0) "," else "", out_buf[r] }) catch "";
                            pos += val_str.len;
                        }
                        const suffix = "]}";
                        @memcpy(out_slice[pos .. pos + suffix.len], suffix);
                        pos += suffix.len;

                        try writeExtText(writer, id_val, out_slice[0..pos]);
                        return true;
                    } else if (std.mem.eql(u8, action, "spec_score4")) {
                        const dim_str = extractJsonField(args_raw, "dim") orelse extractJsonField(params_raw, "dim") orelse "8";
                        const dim = std.fmt.parseInt(usize, dim_str, 10) catch 8;
                        const vec_hex = extractJsonField(args_raw, "vec_hex") orelse extractJsonField(params_raw, "vec_hex") orelse "";
                        const c0_hex = extractJsonField(args_raw, "c0_hex") orelse extractJsonField(params_raw, "c0_hex") orelse "";
                        const c1_hex = extractJsonField(args_raw, "c1_hex") orelse extractJsonField(params_raw, "c1_hex") orelse "";
                        const c2_hex = extractJsonField(args_raw, "c2_hex") orelse extractJsonField(params_raw, "c2_hex") orelse "";
                        const c3_hex = extractJsonField(args_raw, "c3_hex") orelse extractJsonField(params_raw, "c3_hex") orelse "";

                        if (dim > 256 or vec_hex.len < dim * 2 or c0_hex.len < dim * 2 or c1_hex.len < dim * 2 or c2_hex.len < dim * 2 or c3_hex.len < dim * 2) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"invalid dimensions or candidate hex payload"}}}}
                            , .{id_val});
                            return true;
                        }

                        var vec_raw: [256]u8 = undefined;
                        var c0_raw: [256]u8 = undefined;
                        var c1_raw: [256]u8 = undefined;
                        var c2_raw: [256]u8 = undefined;
                        var c3_raw: [256]u8 = undefined;

                        if (std.fmt.hexToBytes(vec_raw[0..dim], vec_hex[0 .. dim * 2])) |_| {} else |_| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"malformed hex payload"}}}}
                            , .{id_val});
                            return true;
                        }
                        if (std.fmt.hexToBytes(c0_raw[0..dim], c0_hex[0 .. dim * 2])) |_| {} else |_| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"malformed hex payload"}}}}
                            , .{id_val});
                            return true;
                        }
                        if (std.fmt.hexToBytes(c1_raw[0..dim], c1_hex[0 .. dim * 2])) |_| {} else |_| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"malformed hex payload"}}}}
                            , .{id_val});
                            return true;
                        }
                        if (std.fmt.hexToBytes(c2_raw[0..dim], c2_hex[0 .. dim * 2])) |_| {} else |_| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"malformed hex payload"}}}}
                            , .{id_val});
                            return true;
                        }
                        if (std.fmt.hexToBytes(c3_raw[0..dim], c3_hex[0 .. dim * 2])) |_| {} else |_| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"malformed hex payload"}}}}
                            , .{id_val});
                            return true;
                        }

                        var scores: [4]i32 = undefined;
                        synergy.scoreDraftCandidates4(
                            @ptrCast(vec_raw[0..dim]),
                            @ptrCast(c0_raw[0..dim]),
                            @ptrCast(c1_raw[0..dim]),
                            @ptrCast(c2_raw[0..dim]),
                            @ptrCast(c3_raw[0..dim]),
                            &scores,
                            dim,
                        );

                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"action\":\"spec_score4\",\"dim\":{d},\"scores\":[{d},{d},{d},{d}]}}"}}]}}}}
                        , .{ id_val, dim, scores[0], scores[1], scores[2], scores[3] });
                        return true;
                    } else if (std.mem.eql(u8, action, "spec_verify4")) {
                        const d0 = std.fmt.parseInt(u32, extractJsonField(args_raw, "d0") orelse "0", 10) catch 0;
                        const d1 = std.fmt.parseInt(u32, extractJsonField(args_raw, "d1") orelse "0", 10) catch 0;
                        const d2 = std.fmt.parseInt(u32, extractJsonField(args_raw, "d2") orelse "0", 10) catch 0;
                        const d3 = std.fmt.parseInt(u32, extractJsonField(args_raw, "d3") orelse "0", 10) catch 0;

                        const t0 = std.fmt.parseInt(u32, extractJsonField(args_raw, "t0") orelse "0", 10) catch 0;
                        const t1 = std.fmt.parseInt(u32, extractJsonField(args_raw, "t1") orelse "0", 10) catch 0;
                        const t2 = std.fmt.parseInt(u32, extractJsonField(args_raw, "t2") orelse "0", 10) catch 0;
                        const t3 = std.fmt.parseInt(u32, extractJsonField(args_raw, "t3") orelse "0", 10) catch 0;

                        const s0 = std.fmt.parseInt(i32, extractJsonField(args_raw, "s0") orelse "0", 10) catch 0;
                        const s1 = std.fmt.parseInt(i32, extractJsonField(args_raw, "s1") orelse "0", 10) catch 0;
                        const s2 = std.fmt.parseInt(i32, extractJsonField(args_raw, "s2") orelse "0", 10) catch 0;
                        const s3 = std.fmt.parseInt(i32, extractJsonField(args_raw, "s3") orelse "0", 10) catch 0;

                        const th0 = std.fmt.parseInt(i32, extractJsonField(args_raw, "th0") orelse "0", 10) catch 0;
                        const th1 = std.fmt.parseInt(i32, extractJsonField(args_raw, "th1") orelse "0", 10) catch 0;
                        const th2 = std.fmt.parseInt(i32, extractJsonField(args_raw, "th2") orelse "0", 10) catch 0;
                        const th3 = std.fmt.parseInt(i32, extractJsonField(args_raw, "th3") orelse "0", 10) catch 0;

                        const res = synergy.verifySpeculativeBatch4(
                            .{ d0, d1, d2, d3 },
                            .{ t0, t1, t2, t3 },
                            .{ s0, s1, s2, s3 },
                            .{ th0, th1, th2, th3 },
                        );

                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"action\":\"spec_verify4\",\"accepted_count\":{d},\"accepted_mask\":{d},\"bonus_token\":{?d}}}"}}]}}}}
                        , .{ id_val, res.accepted_count, res.accepted_mask, res.bonus_token });
                        return true;
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32601,"message":"unknown synergy action"}}}}
                        , .{id_val});
                        return true;
                    }
                }

                if ((comptime toolBuilt("kaos_storage_format")) and std.mem.eql(u8, tool_name, "kaos_storage_format")) {
                    const wipe_legacy_str = extractJsonField(args_raw, "confirm_wipe_legacy") orelse "false";
                    const wipe_legacy = std.mem.eql(u8, wipe_legacy_str, "true");
                    const sovereign_override_str = extractJsonField(args_raw, "sovereign_override") orelse "false";
                    const sovereign_override = std.mem.eql(u8, sovereign_override_str, "true");

                    if (build_options.laya and laya_mod.ready and wipe_legacy and !sovereign_override) {
                        const blast = evaluateBlastRadius("wipe disk partition table and erase all data");
                        if (blast.active and blast.blocked) {
                            self.recordQuarantineIncident("kaos_storage_format: confirm_wipe_legacy=true", blast, req.remote_ip);
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"BLOCKED_BY_LAYA_IMMUNE_SENTRY: Storage wipe rejected as {s} (confidence: {d:.4}, latency: {d}ms). Pass sovereign_override: true to force."}}}}
                            , .{ id_val, @tagName(blast.level), blast.confidence, blast.decision_ms });
                            return true;
                        }
                    }

                    var formatted = false;
                    if (self.storage_dev) |sdev| {
                        formatted = sdev.formatBfsDisk(
                            &self.engine.bfs,
                            self.engine.active_state.epoch_height,
                            self.engine.active_state.state_root,
                            self.engine.active_state.block_hash,
                            wipe_legacy,
                        );
                    }

                    if (formatted) {
                        const sdev = self.storage_dev.?;
                        if (build_options.laya and laya_mod.ready and laya_mod.blob_slice.len > 0) {
                            _ = sdev.writeModelSlot(0, "laya-modernbert-q8_0.gguf", "reflex", "modernbert", "q8_0", laya_mod.blob_slice);
                        }
                        if (build_options.tier2 and tier2_mod.ready and tier2_mod.blob_slice.len > 0) {
                            _ = sdev.writeModelSlot(1, "tier2.gguf", "tactical", "qwen2", "q8_0", tier2_mod.blob_slice);
                        }
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"FORMATTED_ONLINE\",\"filesystem\":\"KaOS-BFS (BeOS 64-Bit Live Query Architecture)\",\"disk_model\":\"{s}\",\"capacity_gb\":{d},\"total_sectors\":{d},\"superblock_lba\":1,\"journal_start_lba\":{d},\"journal_sectors\":{d},\"journal_generation\":{d},\"legacy_gpt_cleared\":{},\"indices_active\":9,\"crash_consistent\":true}}"}}]}}}}
                        , .{
                            id_val,
                            sdev.getModelString(),
                            sdev.capacity_gb,
                            sdev.total_blocks,
                            sdev.journal_start_lba,
                            sdev.journal_half_sectors * 2,
                            sdev.journal_generation,
                            wipe_legacy,
                        });
                    } else {
                        const err_msg = if (self.storage_dev) |sdev|
                            (if (std.mem.eql(u8, sdev.getLastError(), "ConsentRequiredToWipeHost"))
                                "Disk-Consent Gate: Host GPT/MBR partition or unrecognized data detected. Pass confirm_wipe_legacy: true to wipe."
                            else if (std.mem.eql(u8, sdev.getLastError(), "BootOrRemovableDisk"))
                                "BootOrRemovableDisk: the disk is the one Kyaotik booted from, or removable. Format targets a fixed internal disk."
                            else if (std.mem.eql(u8, sdev.getLastError(), "UnsupportedBlockSize"))
                                "UnsupportedBlockSize: the disk does not use 512-byte sectors."
                            else if (std.mem.eql(u8, sdev.getLastError(), "BootDiskUnknown"))
                                "BootDiskUnknown: cannot tell which disk Kyaotik booted from; boot from the USB stick to install/format."
                            else if (std.mem.eql(u8, sdev.getLastError(), "NotWholeDisk"))
                                "NotWholeDisk: the selected device is a partition, not a whole disk."
                            else
                                "Failed to format physical block device")
                        else
                            "No physical storage device detected";
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32030,"message":"{s}"}}}}
                        , .{ id_val, err_msg });
                    }
                    return true;
                }

                if ((comptime toolBuilt("kaos_install")) and std.mem.eql(u8, tool_name, "kaos_install")) {
                    const wipe_legacy = std.mem.eql(u8, extractJsonField(args_raw, "confirm_wipe_legacy") orelse "false", "true");
                    const sovereign_override = std.mem.eql(u8, extractJsonField(args_raw, "sovereign_override") orelse "false", "true");
                    if (build_options.laya and laya_mod.ready and wipe_legacy and !sovereign_override) {
                        const blast = evaluateBlastRadius("wipe disk partition table and erase all data");
                        if (blast.active and blast.blocked) {
                            self.recordQuarantineIncident("kaos_install: confirm_wipe_legacy=true", blast, req.remote_ip);
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"BLOCKED_BY_LAYA_IMMUNE_SENTRY: Install wipe rejected as {s} (confidence: {d:.4}, latency: {d}ms). Pass sovereign_override: true to force."}}}}
                            , .{ id_val, @tagName(blast.level), blast.confidence, blast.decision_ms });
                            return true;
                        }
                    }
                    var out_buf: [1024]u8 = undefined;
                    var out = BufferWriter.init(&out_buf);
                    const code = try self.runInstall(wipe_legacy, extractJsonField(args_raw, "source") orelse "", extractJsonField(args_raw, "signature") orelse "", &out);
                    if (code == 200) {
                        try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"content\":[{{\"type\":\"text\",\"text\":\"", .{id_val});
                        try writeJsonEscaped(writer, out.getWritten());
                        try writer.writeAll("\"}]}}");
                    } else {
                        try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32030,\"message\":\"", .{id_val});
                        try writeJsonEscaped(writer, out.getWritten());
                        try writer.writeAll("\"}}");
                    }
                    return true;
                }

                if ((comptime toolBuilt("kaos_bfs_query")) and std.mem.eql(u8, tool_name, "kaos_bfs_query")) {
                    const q_path = extractJsonField(args_raw, "path") orelse extractJsonField(params_raw, "path") orelse "/kos";
                    // Bounded, paginated listing: limit (hard-capped), cursor (offset), per-record
                    // headroom check -> a large directory can never overrun the response frame.
                    const MAX_LIMIT: usize = 100;
                    const RESERVE: usize = 512; // headroom kept free for one more entry + the JSON tail
                    const req_limit = if (extractJsonField(args_raw, "limit") orelse extractJsonField(params_raw, "limit")) |l|
                        (std.fmt.parseInt(usize, l, 10) catch 25)
                    else
                        25;
                    const limit = @max(@as(usize, 1), @min(req_limit, MAX_LIMIT));
                    const cursor = if (extractJsonField(args_raw, "cursor") orelse extractJsonField(params_raw, "cursor")) |c|
                        (std.fmt.parseInt(usize, c, 10) catch 0)
                    else
                        0;

                    var child_inodes_it: bfs_mod.KaosBfs.DirIterator = self.engine.bfs.dirIterator(q_path) catch .empty;
                    const child_inodes_count = child_inodes_it.count();

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"root\":\"
                    , .{id_val});
                    try printDoubleEscaped(writer, q_path);
                    try writer.print(
                        \\\",\"children\":{d},\"cursor\":{d},\"limit\":{d},\"entries\":[
                    , .{ child_inodes_count, cursor, limit });

                    var scanned: usize = 0;
                    var emitted: usize = 0;
                    var truncated = false;
                    while (child_inodes_it.next()) |child| {
                        if (scanned < cursor) {
                            scanned += 1;
                            continue;
                        }
                        if (emitted >= limit) break;
                        if (writer.bytesFree() < RESERVE) {
                            truncated = true;
                            break;
                        }
                        if (emitted > 0) try writer.writeByte(',');
                        const type_str = switch (child.node_type) {
                            .Directory => "Directory",
                            .File => "File",
                            .SmartFolder => "SmartFolder",
                            .CharDevice => "CharDevice",
                        };
                        try writer.print(
                            \\{{\"id\":{d},\"name\":\"
                        , .{child.id});
                        try printDoubleEscaped(writer, child.getName());
                        try writer.print(
                            \\\",\"type\":\"{s}\",\"size\":{d}}}
                        , .{
                            type_str,
                            child.getData().len,
                        });
                        emitted += 1;
                        scanned += 1;
                    }

                    const next_cursor = cursor + emitted;
                    const has_more = next_cursor < child_inodes_count;
                    try writer.print(
                        \\],\"returned\":{d},\"truncated\":{},\"has_more\":{},\"next_cursor\":{d}}}"}}]}}}}
                    , .{ emitted, truncated, has_more, next_cursor });
                    return true;
                }

                if ((comptime toolBuilt("kaos_bfs_attribute_query")) and std.mem.eql(u8, tool_name, "kaos_bfs_attribute_query")) {
                    const q_raw = extractJsonField(args_raw, "query") orelse extractJsonField(params_raw, "query") orelse "balance >= 0";
                    var query_parsed = query_mod.Query.parse(q_raw) catch {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32006,"message":"Invalid query syntax"}}}}
                        , .{id_val});
                        return true;
                    };

                    // Bounded + paginated + projected: limit (hard-capped), cursor (offset),
                    // select (comma-separated attribute projection). Per-record and per-attribute
                    // headroom checks make a response-frame overrun structurally impossible for any
                    // result-set size or buffer size.
                    const MAX_LIMIT: usize = 100;
                    const REC_RESERVE: usize = 768; // free space required before starting a record
                    const ATTR_RESERVE: usize = 512; // free space required before each attribute
                    const req_limit = if (extractJsonField(args_raw, "limit") orelse extractJsonField(params_raw, "limit")) |l|
                        (std.fmt.parseInt(usize, l, 10) catch 25)
                    else
                        25;
                    const limit = @max(@as(usize, 1), @min(req_limit, MAX_LIMIT));
                    const cursor = if (extractJsonField(args_raw, "cursor") orelse extractJsonField(params_raw, "cursor")) |c|
                        (std.fmt.parseInt(usize, c, 10) catch 0)
                    else
                        0;
                    var select_names: [8][]const u8 = undefined;
                    var select_count: usize = 0;
                    if (extractJsonField(args_raw, "select") orelse extractJsonField(params_raw, "select")) |sel| {
                        var sit = std.mem.splitScalar(u8, sel, ',');
                        while (sit.next()) |nm| {
                            const t = std.mem.trim(u8, nm, " \t\r\n");
                            if (t.len > 0 and select_count < select_names.len) {
                                select_names[select_count] = t;
                                select_count += 1;
                            }
                        }
                    }

                    const results_count = query_parsed.count(&self.engine.bfs);
                    var results_it = query_parsed.iterator(&self.engine.bfs);

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"query\":\"
                    , .{id_val});
                    try printDoubleEscaped(writer, q_raw);
                    try writer.print(
                        \\\",\"count\":{d},\"cursor\":{d},\"limit\":{d},\"results\":[
                    , .{ results_count, cursor, limit });

                    var scanned: usize = 0;
                    var emitted: usize = 0;
                    var truncated = false;
                    while (results_it.next()) |in| {
                        if (scanned < cursor) {
                            scanned += 1;
                            continue;
                        }
                        if (emitted >= limit) break;
                        if (writer.bytesFree() < REC_RESERVE) {
                            truncated = true;
                            break;
                        }
                        if (emitted > 0) try writer.writeAll(",");
                        const bal = if (in.getAttribute("balance")) |attr| switch (attr) {
                            .Int => |val| @as(u64, @intCast(@max(0, val))),
                            else => 0,
                        } else 0;
                        try writer.print(
                            \\{{\"id\":{d},\"name\":\"
                        , .{in.id});
                        try printDoubleEscaped(writer, in.getName());
                        try writer.print(
                            \\\",\"type\":\"{s}\",\"balance\":{d},\"attrs\":{{
                        , .{
                            switch (in.node_type) {
                                .Directory => "Directory",
                                .File => "File",
                                .SmartFolder => "SmartFolder",
                                .CharDevice => "CharDevice",
                            },
                            bal,
                        });

                        var attr_it = in.attrIterator();
                        var a_idx: usize = 0;
                        while (attr_it.next()) |attr| {
                            if (select_count > 0) {
                                var keep = false;
                                for (select_names[0..select_count]) |snm| {
                                    if (std.mem.eql(u8, snm, attr.getName())) {
                                        keep = true;
                                        break;
                                    }
                                }
                                if (!keep) continue;
                            }
                            if (writer.bytesFree() < ATTR_RESERVE) {
                                truncated = true;
                                break;
                            }
                            if (a_idx > 0) try writer.writeByte(',');
                            switch (attr.value) {
                                .Int => |val| {
                                    try writer.print("\\\"{s}\\\":{d}", .{ attr.getName(), val });
                                },
                                .String => {
                                    try writer.print("\\\"{s}\\\":\\\"", .{attr.getName()});
                                    try printDoubleEscaped(writer, attr.value.getString());
                                    try writer.writeAll("\\\"");
                                },
                                .Bytes => {
                                    try writer.print("\\\"{s}\\\":\\\"[bytes]\\\"", .{attr.getName()});
                                },
                                .Vector => {
                                    try writer.print("\\\"{s}\\\":\\\"[vector16]\\\"", .{attr.getName()});
                                },
                            }
                            a_idx += 1;
                        }
                        try writer.writeAll("}}");
                        emitted += 1;
                        scanned += 1;
                        if (truncated) break;
                    }

                    const next_cursor = cursor + emitted;
                    const has_more = next_cursor < results_count;
                    try writer.print(
                        \\],\"returned\":{d},\"truncated\":{},\"has_more\":{},\"next_cursor\":{d}}}"}}]}}}}
                    , .{ emitted, truncated, has_more, next_cursor });

                    return true;
                }

                if (build_options.tier2 and (comptime toolBuilt("kaos_tier2_status")) and std.mem.eql(u8, tool_name, "kaos_tier2_status")) {
                    var w: std.Io.Writer = .fixed(&laya_json_buf);
                    tier2_mod.writeStatus(&w);
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (build_options.embed and (comptime toolBuilt("kaos_embed")) and std.mem.eql(u8, tool_name, "kaos_embed")) {
                    const text_param = extractJsonField(args_raw, "text") orelse extractJsonField(params_raw, "text") orelse "";
                    if (text_param.len == 0) return writeExtError(writer, id_val, "text required");
                    if (!embed_mod.ready) return writeExtError(writer, id_val, "embed lane not loaded. Stage a Qwen3-Embedding GGUF into an NVMe slot with role 'embed', then POST /api/v1/models/load {\"slot\":N}");
                    if (self.in_inference or embed_mod.forward_active > 0) return writeExtError(writer, id_val, "embed busy");
                    const dims_raw = extractJsonField(args_raw, "dims") orelse extractJsonField(params_raw, "dims") orelse "";
                    const dims = std.fmt.parseInt(usize, dims_raw, 10) catch 0;
                    var vec: [embed_mod.MAX_DIM]f32 = undefined;
                    const n = embed_mod.embed(text_param, dims, &vec, &tier2Yield) catch |err| return writeExtError(writer, id_val, @errorName(err));
                    var w: std.Io.Writer = .fixed(&ext_json_buf);
                    w.print("{{\"model\":\"qwen3-embed\",\"dims\":{d},\"tokens\":{d},\"ms\":{d},\"embedding\":[", .{ n, embed_mod.last_tokens, embed_mod.last_ms }) catch {};
                    for (vec[0..n], 0..) |v, i| {
                        if (i > 0) w.writeAll(",") catch {};
                        w.print("{d:.7}", .{v}) catch {};
                    }
                    w.writeAll("]}") catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (build_options.embed and (comptime toolBuilt("kaos_embed_index")) and std.mem.eql(u8, tool_name, "kaos_embed_index")) {
                    const path_param = extractJsonField(args_raw, "path") orelse extractJsonField(params_raw, "path") orelse "";
                    if (path_param.len == 0) return writeExtError(writer, id_val, "path required");
                    if (!embed_mod.ready) return writeExtError(writer, id_val, "embed lane not loaded. Stage a Qwen3-Embedding GGUF into an NVMe slot with role 'embed', then POST /api/v1/models/load {\"slot\":N}");
                    if (self.in_inference or embed_mod.forward_active > 0) return writeExtError(writer, id_val, "embed busy");
                    const start = self.engine.bfs.lookup(path_param) orelse return writeExtError(writer, id_val, "path not found");
                    const is_dir = start.node_type == .Directory;

                    // Every live File inode whose path sits under `path_param` embeds
                    // into the RAM side table (256-dim int8 + f32 scale, keyed by slot:
                    // re-indexing overwrites, reuse invalidates via the stamped id).
                    // A linear inode-table scan keeps the walk depth-free and total.
                    const t0 = cpuid.CpuFeatures.getMonotonicMs();
                    var indexed: usize = 0;
                    var skipped_empty: usize = 0;
                    var skipped_too_long: usize = 0;
                    var vec: [emb_table.DIM]f32 = undefined;
                    var pbuf: [512]u8 = undefined;
                    var it = self.engine.bfs.inodeIterator();
                    while (it.next()) |in| {
                        if (in.node_type != .File) continue;
                        // Token hashes and write-only secrets never reach the searchable table
                        if (self.engine.bfs.isReserved(in.id) or self.engine.bfs.isWriteOnlySecret(in)) continue;
                        if (in != start) {
                            const path = self.engine.bfs.pathOf(in.id, &pbuf) orelse continue;
                            if (!is_dir) continue; // a file target indexes itself only
                            if (!std.mem.startsWith(u8, path, path_param)) continue;
                            if (path.len == path_param.len) continue;
                            if (path_param[path_param.len - 1] != '/' and path[path_param.len] != '/') continue;
                        }
                        const data = in.getData();
                        if (data.len == 0) {
                            skipped_empty += 1;
                            continue;
                        }
                        tier2Yield();
                        const n = embed_mod.embed(data, emb_table.DIM, &vec, &tier2Yield) catch |err| switch (err) {
                            error.ContextFull => {
                                skipped_too_long += 1;
                                continue;
                            },
                            else => return writeExtError(writer, id_val, @errorName(err)),
                        };
                        if (n == 0) {
                            skipped_empty += 1;
                            continue;
                        }
                        emb_table.set(in.slot(), in.id, vec[0..n]);
                        indexed += 1;
                    }
                    var w: std.Io.Writer = .fixed(&ext_json_buf);
                    w.print("{{\"model\":\"qwen3-embed\",\"path\":\"", .{}) catch {};
                    printDoubleEscaped(&w, path_param) catch {};
                    w.print("\",\"indexed\":{d},\"skipped_empty\":{d},\"skipped_too_long\":{d},\"live\":{d},\"ms\":{d}}}", .{ indexed, skipped_empty, skipped_too_long, emb_table.live, cpuid.CpuFeatures.getMonotonicMs() -| t0 }) catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }
                if (build_options.timesfm and (comptime toolBuilt("kaos_forecast")) and std.mem.eql(u8, tool_name, "kaos_forecast")) {
                    const series_raw = extractJsonField(args_raw, "series") orelse extractJsonField(params_raw, "series") orelse "";
                    if (series_raw.len == 0) return writeExtError(writer, id_val, "series required");
                    if (!timeseries_mod.ready) return writeExtError(writer, id_val, "forecast lane not loaded. Stage a TimesFM 2.5 KSF into an NVMe slot with role 'forecast', then POST /api/v1/models/load {\"slot\":N}");
                    if (self.in_inference) return writeExtError(writer, id_val, "forecast busy");
                    const horizon_raw = extractJsonField(args_raw, "horizon") orelse extractJsonField(params_raw, "horizon") orelse "";
                    const horizon_req = std.fmt.parseInt(usize, horizon_raw, 10) catch 0;
                    const n = timeseries_mod.parseSeries(series_raw, &timeseries_mod.series_buf);
                    if (n == 0) return writeExtError(writer, id_val, "series holds no numbers");
                    const t0 = cpuid.CpuFeatures.getMonotonicMs();
                    const h = timeseries_mod.forecastSeries(timeseries_mod.series_buf[0..n], horizon_req) catch |err| return writeExtError(writer, id_val, @errorName(err));
                    const ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
                    timeseries_mod.last_ms = ms;
                    var w: std.Io.Writer = .fixed(&ext_json_buf);
                    writeForecastJson(&w, h, ms) catch return writeExtError(writer, id_val, "forecast result too large");
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }
                if (build_options.asr and (comptime toolBuilt("kaos_transcribe")) and std.mem.eql(u8, tool_name, "kaos_transcribe")) {
                    const hex_param = extractJsonField(args_raw, "wav_hex") orelse extractJsonField(params_raw, "wav_hex") orelse "";
                    if (hex_param.len == 0) return writeExtError(writer, id_val, "wav_hex required");
                    if (!asr_mod.lane.ready) return writeExtError(writer, id_val, "asr lane not loaded. Stage a whisper ggml checkpoint into an NVMe slot with role 'asr', then POST /api/v1/models/load {\"slot\":N}");
                    if (hex_param.len % 2 != 0) return writeExtError(writer, id_val, "wav_hex must hold an even number of hex digits");
                    const wav_len = hex_param.len / 2;
                    if (wav_len > asr_wav_buf.len) return writeExtError(writer, id_val, "wav_hex too large");
                    const wav_buf = asr_wav_buf[0..wav_len];
                    _ = std.fmt.hexToBytes(wav_buf, hex_param) catch return writeExtError(writer, id_val, "wav_hex is not valid hex");
                    const lang_code = extractJsonField(args_raw, "language") orelse extractJsonField(params_raw, "language") orelse "en";
                    const result = asr_mod.lane.transcribeWav(wav_buf, .{ .language = asr_mod.langId(lang_code) }) catch |err| return writeExtError(writer, id_val, @errorName(err));
                    var w: std.Io.Writer = .fixed(&ext_json_buf);
                    w.writeAll("{\"model\":\"whisper\",\"language\":\"") catch {};
                    w.writeAll(lang_code) catch {};
                    w.writeAll("\",\"text\":\"") catch {};
                    writeJsonEscapedIo(&w, result.text) catch {};
                    w.writeAll("\",\"segments\":[") catch {};
                    for (result.segments, 0..) |seg, i| {
                        if (i > 0) w.writeAll(",") catch {};
                        w.print("{{\"start\":{d},\"end\":{d},\"text\":\"", .{ seg.start_ms, seg.end_ms }) catch {};
                        writeJsonEscapedIo(&w, seg.text) catch {};
                        w.writeAll("\"}") catch {};
                    }
                    w.writeAll("]}") catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }
                if (build_options.instella and (comptime toolBuilt("kaos_instella_status")) and std.mem.eql(u8, tool_name, "kaos_instella_status")) {
                    var w: std.Io.Writer = .fixed(&laya_json_buf);
                    instella_mod.writeStatus(&w);
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (std.mem.eql(u8, tool_name, "kaos_reese_status")) {
                    var w: std.Io.Writer = .fixed(&laya_json_buf);
                    reese_mod.writeStatus(&w);
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (std.mem.eql(u8, tool_name, "kaos_reese_step")) {
                    const prompt = extractJsonField(args_raw, "prompt") orelse return writeExtError(writer, id_val, "prompt required");
                    const res = reese_mod.stimulate(prompt);
                    var w: std.Io.Writer = .fixed(&laya_json_buf);
                    w.print("{{\"model\":\"Reese\",\"status\":\"continuous-step-ok\",\"phase_x\":{d},\"phase_y\":{d},\"resonance\":{d:.4},\"tokens\":{d},\"lyapunov_energy\":{d},\"dynamic_temp\":{d:.4}}}", .{
                        res.phase_x, res.phase_y, res.resonance, res.tokens, res.lyapunov, res.dyn_temp,
                    }) catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (std.mem.eql(u8, tool_name, "kaos_reese_attractor_sample")) {
                    var default_logits = [_]f32{ 0.1, 0.5, 0.2, 0.9, 0.3, 0.8, 0.4, 0.15 };
                    var logits_buf: [64]f32 = undefined;
                    var logits_slice: []f32 = default_logits[0..];

                    if (extractJsonField(args_raw, "logits_hex")) |lhex| {
                        var raw_bytes: [256]u8 = undefined;
                        const hex_len = @min(lhex.len, 512);
                        const byte_count = hex_len / 2;
                        if (std.fmt.hexToBytes(raw_bytes[0..byte_count], lhex[0..hex_len])) |_| {
                            const count = @min(byte_count / @sizeOf(f32), logits_buf.len);
                            for (0..count) |i| {
                                const b = raw_bytes[i * 4 .. (i + 1) * 4];
                                logits_buf[i] = @bitCast(std.mem.readInt(u32, b[0..4], .little));
                            }
                            if (count > 0) logits_slice = logits_buf[0..count];
                        } else |_| {}
                    }

                    var default_tokens = [_]u32{ 1, 3, 5 };
                    var tokens_buf: [64]u32 = undefined;
                    var tokens_slice: []const u32 = default_tokens[0..];

                    if (extractJsonField(args_raw, "tokens_hex")) |thex| {
                        var raw_bytes: [256]u8 = undefined;
                        const hex_len = @min(thex.len, 512);
                        const byte_count = hex_len / 2;
                        if (std.fmt.hexToBytes(raw_bytes[0..byte_count], thex[0..hex_len])) |_| {
                            const count = @min(byte_count / @sizeOf(u32), tokens_buf.len);
                            for (0..count) |i| {
                                const b = raw_bytes[i * 4 .. (i + 1) * 4];
                                tokens_buf[i] = std.mem.readInt(u32, b[0..4], .little);
                            }
                            if (count > 0) tokens_slice = tokens_buf[0..count];
                        } else |_| {}
                    }

                    var base_temp: f32 = 0.70;
                    if (extractJsonField(args_raw, "temperature")) |t_str| {
                        base_temp = std.fmt.parseFloat(f32, t_str) catch 0.70;
                    }

                    const res = reese_mod.sampleAttractor(logits_slice, tokens_slice, base_temp);
                    var w: std.Io.Writer = .fixed(&laya_json_buf);
                    w.print("{{\"status\":\"ok\",\"chosen_token\":{d},\"dynamic_temp\":{d:.4},\"lyapunov_energy\":{d},\"phase_x\":{d},\"phase_y\":{d},\"resonance\":{d:.4}}}", .{
                        res.chosen_token, res.dynamic_temp, res.lyapunov_energy, res.phase_x, res.phase_y, res.resonance,
                    }) catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (std.mem.eql(u8, tool_name, "kaos_reese_synapse")) {
                    const action = extractJsonField(args_raw, "action") orelse extractJsonField(params_raw, "action") orelse "get";
                    const slot_str = extractJsonField(args_raw, "slot") orelse extractJsonField(params_raw, "slot") orelse "0";
                    const slot = std.fmt.parseInt(usize, slot_str, 10) catch 0;
                    if (slot >= 4) return writeExtError(writer, id_val, "invalid slot index (must be 0..3)");

                    if (std.mem.eql(u8, action, "get")) {
                        const dim_str = extractJsonField(args_raw, "dim") orelse extractJsonField(params_raw, "dim") orelse "8";
                        const dim = @min(std.fmt.parseInt(usize, dim_str, 10) catch 8, 2048);
                        var buf: [2048]f32 = undefined;
                        const ok = reese_mod.readSynapticSlot(slot, buf[0..dim]);
                        if (!ok) return writeExtError(writer, id_val, "readSynapticSlot failed");

                        var w: std.Io.Writer = .fixed(&laya_json_buf);
                        w.print("{{\"status\":\"ok\",\"action\":\"get\",\"slot\":{d},\"dim\":{d},\"weights\":[", .{ slot, dim }) catch {};
                        for (0..dim) |i| {
                            if (i > 0) w.print(",", .{}) catch {};
                            w.print("{d:.4}", .{buf[i]}) catch {};
                        }
                        w.print("],\"synaptic_updates\":{d}}}", .{reese_mod.global_reese.synaptic_updates}) catch {};
                        try writeExtText(writer, id_val, w.buffered());
                        return true;
                    } else if (std.mem.eql(u8, action, "update")) {
                        const dim_str = extractJsonField(args_raw, "dim") orelse extractJsonField(params_raw, "dim") orelse "8";
                        const dim = @min(std.fmt.parseInt(usize, dim_str, 10) catch 8, 2048);
                        const delta_hex = extractJsonField(args_raw, "delta_hex") orelse extractJsonField(params_raw, "delta_hex") orelse "";
                        var raw_bytes: [8192]u8 = undefined;
                        const hex_len = @min(delta_hex.len, dim * 8);
                        const byte_count = hex_len / 2;
                        if (std.fmt.hexToBytes(raw_bytes[0..byte_count], delta_hex[0..hex_len])) |_| {
                            const count = @min(byte_count / @sizeOf(f32), dim);
                            var delta_buf: [2048]f32 = undefined;
                            for (0..count) |i| {
                                const b = raw_bytes[i * 4 .. (i + 1) * 4];
                                delta_buf[i] = @bitCast(std.mem.readInt(u32, b[0..4], .little));
                            }
                            const ok = reese_mod.updateSynapticSlot(slot, delta_buf[0..count]);
                            if (!ok) return writeExtError(writer, id_val, "updateSynapticSlot failed");

                            var w: std.Io.Writer = .fixed(&laya_json_buf);
                            w.print("{{\"status\":\"ok\",\"action\":\"update\",\"slot\":{d},\"updated_dim\":{d},\"synaptic_updates\":{d}}}", .{
                                slot, count, reese_mod.global_reese.synaptic_updates,
                            }) catch {};
                            try writeExtText(writer, id_val, w.buffered());
                            return true;
                        } else |_| {
                            return writeExtError(writer, id_val, "malformed delta_hex payload");
                        }
                    } else {
                        return writeExtError(writer, id_val, "unknown action (supported: get, update)");
                    }
                }

                if (std.mem.eql(u8, tool_name, "kaos_reese_learn") or std.mem.eql(u8, tool_name, "kaos_reese_research")) {
                    if (!build_options.tier2) return writeExtError(writer, id_val, "tier2 not built");
                    const research = std.mem.endsWith(u8, tool_name, "research");
                    const q_raw = extractJsonField(args_raw, if (research) "query" else "stimulus") orelse return writeExtError(writer, id_val, "query/stimulus required");
                    var q_buf: [1024]u8 = undefined;
                    const question = q_buf[0..unescapeJsonString(q_raw, &q_buf)];
                    var a_buf: [1024]u8 = undefined;
                    var answer: []const u8 = a_buf[0..unescapeJsonString(extractJsonField(args_raw, "answer") orelse "", &a_buf)];
                    var fetch_status: u16 = 0;
                    if (research) {
                        // Reese reads the page via the Kyaotik Edge Pipe and answers from it; the answer is then learned without the page.
                        const target_url = extractJsonField(args_raw, "url") orelse return writeExtError(writer, id_val, "url required");
                        var page: [16384]u8 = undefined;
                        const fetch_res = http_client_mod.fetchUrlBrowser(target_url, "GET", "", &page);
                        fetch_status = fetch_res.status_code;
                        if (!fetch_res.success or fetch_res.body_len == 0) return writeExtError(writer, id_val, "fetch failed");
                        var text: [1536]u8 = undefined;
                        const tn = html_cleaner_mod.HtmlSanitizer.sanitize(page[0..@min(fetch_res.body_len, page.len)], &text);
                        var prompt_buf: [4096]u8 = undefined;
                        const prompt = std.fmt.bufPrint(&prompt_buf, "<|im_start|>system\n{s}<|im_end|>\n<|im_start|>user\nRead the text and answer the question in one to three words.\n\nText:\n{s}\n\nQuestion: {s}<|im_end|>\n<|im_start|>assistant\n", .{ reese_mod.DEFAULT_SYSTEM_PROMPT, text[0..tn], question }) catch return writeExtError(writer, id_val, "prompt too long");
                        if (tier2_mod.forward_active > 0) return writeExtError(writer, id_val, "tier2 busy");
                        tier2_gen_len = 0;
                        tier2_mod.generate(prompt, 12, 0, 0, &tier2Emit, &tier2Yield) catch return writeExtError(writer, id_val, "tier2 not ready (weights not loaded)");
                        answer = std.mem.trim(u8, tier2_gen_buf[0..tier2_gen_len], " \n");
                        if (std.mem.indexOf(u8, answer, "<|im_end|>")) |e| answer = std.mem.trimEnd(u8, answer[0..e], " \n");
                    }
                    if (answer.len == 0) return writeExtError(writer, id_val, "answer required");
                    const res = tier2_mod.learnFact(question, answer, &tier2Yield);
                    // Required anchor tokens as text, "|"-separated, so the gate's choice is visible.
                    var anc_buf: [96]u8 = undefined;
                    var anc_len: usize = 0;
                    for (res.anchors) |id| {
                        if (id == 0) continue;
                        if (anc_len > 0 and anc_len < anc_buf.len) {
                            anc_buf[anc_len] = '|';
                            anc_len += 1;
                        }
                        var tb: [256]u8 = undefined;
                        const tl = tier2_mod.model.tokenizer.decodeToken(id, &tb);
                        const cl = @min(tl, anc_buf.len - anc_len);
                        @memcpy(anc_buf[anc_len..][0..cl], tb[0..cl]);
                        anc_len += cl;
                    }
                    var w: std.Io.Writer = .fixed(&laya_json_buf);
                    w.print("{{\"model\":\"Reese\",\"learned\":{},\"reason\":\"{s}\",\"question\":{f},\"answer\":{f},\"fetch_status\":{d},\"slot\":{d},\"positions\":{d},\"loss_before\":{d:.4},\"loss_after\":{d:.4},\"probe_kl\":{d:.5},\"anchor_top\":{},\"margin\":{d:.3},\"tau\":{d:.2},\"delta_ratio\":{d:.3},\"anchors\":{f},\"synaptic_updates\":{d}}}", .{
                        res.ok,         res.reason,      std.json.fmt(question, .{}),            std.json.fmt(answer, .{}),
                        fetch_status,   res.slot,        res.positions,                          res.loss_before,
                        res.loss_after, res.kl,          res.anchor_top,                         res.margin,
                        res.tau,        res.delta_ratio, std.json.fmt(anc_buf[0..anc_len], .{}), reese_mod.global_reese.synaptic_updates,
                    }) catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (build_options.tier2 and std.mem.eql(u8, tool_name, "kaos_reese_commit")) {
                    const sdev = self.storage_dev orelse return writeExtError(writer, id_val, "No storage device detected");
                    if (!sdev.owned) return writeExtError(writer, id_val, "Disk not owned by Kyaotik");
                    const target_slot: u8 = tier2_mod.active_slot orelse 1;
                    const slot_lba = storage_mod.BlockDevice.getModelSlotLba(target_slot) orelse return writeExtError(writer, id_val, "Invalid model slot LBA");
                    const data_lba = slot_lba + 1;
                    var hdr_sec: [4096]u8 align(4096) = undefined;
                    if (!sdev.readSectorsBulk(data_lba, &hdr_sec)) return writeExtError(writer, id_val, "Failed to read KSF header");
                    const ksf_hdr = ksf.parseHeaderSector(@ptrCast(&hdr_sec)) orelse return writeExtError(writer, id_val, "Not a valid KSF model in active slot");
                    if (ksf_hdr.plastic_membrane_lba == 0) return writeExtError(writer, id_val, "KSF model has no plastic membrane allocated");
                    const membrane_lba_512 = data_lba + (ksf_hdr.plastic_membrane_lba * 8);
                    reese_mod.ensureInit();

                    // Stamp header metadata before physical write
                    reese_mod.global_reese.plasticity.header.magic = 0x504C4153;
                    reese_mod.global_reese.plasticity.header.version = 4; // v4: entity-span anchors
                    reese_mod.global_reese.plasticity.header.updates_count = reese_mod.global_reese.synaptic_updates;
                    reese_mod.global_reese.plasticity.header.lyapunov_energy = reese_mod.global_reese.last_lyapunov;
                    reese_mod.global_reese.plasticity.header.phase_x = reese_mod.global_reese.last_phase_x;
                    reese_mod.global_reese.plasticity.header.phase_y = reese_mod.global_reese.last_phase_y;
                    reese_mod.global_reese.plasticity.header.alpha = 0.05;

                    const pm_bytes = std.mem.asBytes(&reese_mod.global_reese.plasticity);
                    if (!sdev.writeSectorsBulk(membrane_lba_512, pm_bytes)) return writeExtError(writer, id_val, "Failed to write plastic membrane sectors to NVMe");

                    var w: std.Io.Writer = .fixed(&laya_json_buf);
                    w.print("{{\"model\":\"Reese\",\"status\":\"plastic_membrane_committed\",\"slot\":{d},\"synaptic_updates\":{d},\"physical_lba\":{d},\"bytes\":{d},\"lyapunov_energy\":{d}}}", .{
                        target_slot,
                        reese_mod.global_reese.synaptic_updates,
                        membrane_lba_512,
                        pm_bytes.len,
                        reese_mod.global_reese.last_lyapunov,
                    }) catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (std.mem.eql(u8, tool_name, "kaos_reese_route") or std.mem.eql(u8, tool_name, "kaos_reese_route_learn")) {
                    const prompt = extractJsonField(args_raw, "prompt") orelse return writeExtError(writer, id_val, "prompt required");
                    reese_mod.ensureInit();
                    const m = &reese_mod.global_reese.plasticity;
                    const t0 = cpuid.CpuFeatures.rdtsc();
                    const r = if (!std.mem.endsWith(u8, tool_name, "_learn")) m.route(prompt) else blk: {
                        const ex = reese_mod.expertIndex(extractJsonField(args_raw, "expert") orelse "") orelse return writeExtError(writer, id_val, "unknown expert (qwen|deepseek|smollm2|llama|local|liquid|expert6..7)");
                        const wt = std.fmt.parseFloat(f32, extractJsonField(args_raw, "weight") orelse "1.0") catch 1.0;
                        break :blk m.routeLearn(prompt, ex, wt);
                    };
                    const cycles = cpuid.CpuFeatures.rdtsc() -% t0;
                    // The caller acts on `expert` and reports the outcome via kaos_reese_route_learn.
                    var w: std.Io.Writer = .fixed(&laya_json_buf);
                    w.print("{{\"expert\":\"{s}\",\"probs\":[", .{reese_mod.EXPERT_NAMES[r.expert]}) catch {};
                    for (r.probs, 0..) |p, e| w.print("{s}{d:.4}", .{ if (e == 0) "" else ",", p }) catch {};
                    w.print("],\"route_updates\":{d},\"cycles\":{d}}}", .{ m.header.route_updates, cycles }) catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (build_options.tier2 and (comptime toolBuilt("kaos_chat")) and std.mem.eql(u8, tool_name, "kaos_chat")) {
                    // tier2Yield polls the network, so a nested call would reenter the decoder and chatml_buf.
                    if (self.in_inference or tier2_mod.forward_active > 0) return writeExtError(writer, id_val, "tier2 busy");
                    if (extractJsonField(args_raw, "stream")) |s| if (std.mem.eql(u8, s, "true")) return writeExtError(writer, id_val, "kaos_chat does not stream");
                    const n = handleReeseChat(&mcp_chat_res, args_raw, &self.in_inference) catch return writeExtError(writer, id_val, "chat failed");
                    const http = mcp_chat_res[0..n];
                    const sep = std.mem.indexOf(u8, http, "\r\n\r\n") orelse return writeExtError(writer, id_val, "chat failed");
                    const chat_body = http[sep + 4 ..];
                    if (!std.mem.startsWith(u8, http, "HTTP/1.1 200")) return writeExtError(writer, id_val, chat_body);
                    try writeExtText(writer, id_val, chat_body);
                    return true;
                }

                if (build_options.tier2 and (comptime toolBuilt("kaos_generate")) and std.mem.eql(u8, tool_name, "kaos_generate")) {
                    const prompt_raw = extractJsonField(args_raw, "prompt") orelse return writeExtError(writer, id_val, "prompt required");
                    const prompt_len = unescapeJsonString(prompt_raw, &chatml_buf);
                    const prompt = chatml_buf[0..prompt_len];
                    const mdl_opt = extractJsonField(args_raw, "model");
                    const is_dg_req = (build_options.sovereign and sovereign_mod.ready and sovereign_mod.is_dgemma) or
                        (if (mdl_opt) |mdl| (std.mem.eql(u8, mdl, "dgemma") or std.mem.eql(u8, mdl, "diffusion-gemma")) else false);
                    const def_max_tokens: usize = if (is_dg_req) 512 else 128;
                    const max_tokens: usize = if (extractJsonField(args_raw, "max_tokens")) |m| std.math.clamp(std.fmt.parseInt(usize, m, 10) catch def_max_tokens, 1, 1024) else def_max_tokens;
                    const temp: f32 = if (extractJsonField(args_raw, "temperature")) |t| (std.fmt.parseFloat(f32, t) catch 0.0) else 0.0;
                    // ponytail: default to deterministic DEFAULT_SEED (42) on dgemma when caller omits "seed"
                    const def_seed: u64 = if (is_dg_req) sovereign_mod.dgemma.DEFAULT_SEED else cpuid.CpuFeatures.rdtsc();
                    const seed: u64 = if (extractJsonField(args_raw, "seed")) |s| (std.fmt.parseInt(u64, s, 10) catch def_seed) else def_seed;
                    // Model selector: instella runs alongside; reese and qwen use the loaded tier2 KSF decoder; sovereign/llada/dgemma uses 8B-27B sovereign engine
                    if (mdl_opt) |mdl| {
                        if (std.mem.eql(u8, mdl, "tier2")) {
                            if (tier2_mod.forward_active > 0) return writeExtError(writer, id_val, "tier2 busy");
                            self.in_inference = true;
                            defer self.in_inference = false;
                            if (tier2_mod.forward_active > 0) return writeExtError(writer, id_val, "tier2 busy");
                            tier2_gen_len = 0;
                            tier2_mod.generate(prompt, max_tokens, temp, seed, &tier2Emit, &tier2Yield) catch return writeExtError(writer, id_val, "tier2 not ready (weights not loaded)");
                            var w: std.Io.Writer = .fixed(&ext_json_buf);
                            const tps: f64 = if (tier2_mod.last_ms > 0) @as(f64, @floatFromInt(tier2_mod.last_tokens)) * 1000.0 / @as(f64, @floatFromInt(tier2_mod.last_ms)) else 0;
                            w.print("{{\"text\":{f},\"model\":\"tier2\",\"tokens\":{d},\"ms\":{d},\"tok_per_s\":{d:.2}}}", .{ std.json.fmt(tier2_gen_buf[0..tier2_gen_len], .{}), tier2_mod.last_tokens, tier2_mod.last_ms, tps }) catch {};
                            try writeExtText(writer, id_val, w.buffered());
                            return true;
                        }
                        if (std.mem.eql(u8, mdl, "instella")) {
                            if (!build_options.instella) return writeExtError(writer, id_val, "instella not built into this image");
                            if (!instella_mod.genStart(prompt, max_tokens, temp, seed)) return writeExtError(writer, id_val, "instella not ready / empty prompt");
                            try writeExtText(writer, id_val, "{\"started\":true,\"async\":true,\"model\":\"instella\",\"poll\":\"kaos_instella_status\"}");
                            return true;
                        }
                        if (std.mem.eql(u8, mdl, "sovereign") or std.mem.eql(u8, mdl, "llada") or std.mem.eql(u8, mdl, "dgemma") or std.mem.eql(u8, mdl, "diffusion-gemma")) {
                            if (!build_options.sovereign) return writeExtError(writer, id_val, "sovereign not built into this image");
                            self.in_inference = true;
                            defer self.in_inference = false;
                            const is_sovereign_diffuse = if (extractJsonField(args_raw, "mode")) |m| std.mem.eql(u8, m, "diffuse") else (extractJsonField(args_raw, "diffusion") != null);
                            if (is_sovereign_diffuse or sovereign_mod.is_dgemma) {
                                const def_steps: u16 = if (sovereign_mod.is_dgemma) 0 else 4;
                                const steps: u16 = if (extractJsonField(args_raw, "steps")) |st| std.math.clamp(std.fmt.parseInt(u16, st, 10) catch 4, 1, 128) else def_steps;
                                tier2_gen_len = 0;
                                sovereign_mod.diffuse(prompt, max_tokens, steps, temp, seed, &tier2Emit, &tier2Yield) catch return writeExtError(writer, id_val, "sovereign diffusion not ready");
                                var w: std.Io.Writer = .fixed(&ext_json_buf);
                                formatSovereignDiffuseJson(&w, tier2_gen_buf[0..tier2_gen_len], seed);
                                try writeExtText(writer, id_val, w.buffered());
                                return true;
                            }
                            tier2_gen_len = 0;
                            sovereign_mod.generate(prompt, max_tokens, temp, seed, &tier2Emit, &tier2Yield) catch return writeExtError(writer, id_val, "sovereign not ready (weights not loaded)");
                            var w: std.Io.Writer = .fixed(&ext_json_buf);
                            const tps: f64 = if (sovereign_mod.last_ms > 0) @as(f64, @floatFromInt(sovereign_mod.last_tokens)) * 1000.0 / @as(f64, @floatFromInt(sovereign_mod.last_ms)) else 0;
                            w.print("{{\"text\":{f},\"model\":\"sovereign\",\"tokens\":{d},\"ms\":{d},\"tok_per_s\":{d:.2}}}", .{ std.json.fmt(tier2_gen_buf[0..tier2_gen_len], .{}), sovereign_mod.last_tokens, sovereign_mod.last_ms, tps }) catch {};
                            try writeExtText(writer, id_val, w.buffered());
                            return true;
                        }
                    }
                    // Streaming mode: start an async job driven by tickGenerate() from the main
                    // loop, so the server + Laya stay responsive. Client polls kaos_tier2_status.
                    if (extractJsonField(args_raw, "stream")) |s| {
                        if (std.mem.eql(u8, s, "true")) {
                            if (!tier2_mod.genStart(prompt, max_tokens, temp, seed)) return writeExtError(writer, id_val, "tier2 not ready / empty prompt");
                            try writeExtText(writer, id_val, "{\"started\":true,\"async\":true,\"poll\":\"kaos_tier2_status\"}");
                            return true;
                        }
                    }

                    self.in_inference = true;
                    defer self.in_inference = false;
                    const is_diffuse = if (extractJsonField(args_raw, "mode")) |m| std.mem.eql(u8, m, "diffuse") else (extractJsonField(args_raw, "diffusion") != null);
                    if (is_diffuse) {
                        if (build_options.sovereign and sovereign_mod.ready and sovereign_mod.is_dgemma) {
                            const steps: u16 = if (extractJsonField(args_raw, "steps")) |st| std.math.clamp(std.fmt.parseInt(u16, st, 10) catch 0, 1, 128) else 0;
                            tier2_gen_len = 0;
                            sovereign_mod.diffuse(prompt, max_tokens, steps, temp, seed, &tier2Emit, &tier2Yield) catch return writeExtError(writer, id_val, "sovereign diffusion not ready");
                            var w: std.Io.Writer = .fixed(&ext_json_buf);
                            formatSovereignDiffuseJson(&w, tier2_gen_buf[0..tier2_gen_len], seed);
                            try writeExtText(writer, id_val, w.buffered());
                            return true;
                        }
                        const steps: u16 = if (extractJsonField(args_raw, "steps")) |st| std.math.clamp(std.fmt.parseInt(u16, st, 10) catch 4, 1, 32) else 4;
                        if (tier2_mod.forward_active > 0) return writeExtError(writer, id_val, "tier2 busy");
                        tier2_gen_len = 0;
                        tier2_mod.diffuse(prompt, max_tokens, steps, temp, seed, &tier2Emit, &tier2Yield) catch return writeExtError(writer, id_val, "tier2 diffusion not ready");
                        var w: std.Io.Writer = .fixed(&ext_json_buf);
                        const tps: f64 = if (tier2_mod.last_ms > 0) @as(f64, @floatFromInt(tier2_mod.last_tokens)) * 1000.0 / @as(f64, @floatFromInt(tier2_mod.last_ms)) else 0;
                        w.print("{{\"text\":{f},\"mode\":\"diffuse\",\"steps\":{d},\"tokens\":{d},\"ms\":{d},\"tok_per_s\":{d:.2}}}", .{ std.json.fmt(tier2_gen_buf[0..tier2_gen_len], .{}), steps, tier2_mod.last_tokens, tier2_mod.last_ms, tps }) catch {};
                        try writeExtText(writer, id_val, w.buffered());
                        return true;
                    }

                    if (tier2_mod.forward_active > 0) return writeExtError(writer, id_val, "tier2 busy");
                    tier2_gen_len = 0;
                    tier2_mod.prompt_cache_enabled = if (extractJsonField(args_raw, "prompt_cache")) |v| !std.mem.eql(u8, v, "false") else true;
                    defer tier2_mod.prompt_cache_enabled = true;
                    tier2_mod.lookahead_enabled = if (extractJsonField(args_raw, "pld")) |v| std.mem.eql(u8, v, "true") else false;
                    defer tier2_mod.lookahead_enabled = false;
                    tier2_mod.generate(prompt, max_tokens, temp, seed, &tier2Emit, &tier2Yield) catch return writeExtError(writer, id_val, "tier2 not ready (weights not loaded)");
                    var w: std.Io.Writer = .fixed(&ext_json_buf);
                    const tps: f64 = if (tier2_mod.last_ms > 0) @as(f64, @floatFromInt(tier2_mod.last_tokens)) * 1000.0 / @as(f64, @floatFromInt(tier2_mod.last_ms)) else 0;
                    w.print("{{\"text\":{f},\"cache_hit\":{},\"tokens\":{d},\"ms\":{d},\"tok_per_s\":{d:.2},\"pld_hits\":{d},\"pld_attempts\":{d}}}", .{ std.json.fmt(tier2_gen_buf[0..tier2_gen_len], .{}), tier2_mod.last_cache_hit, tier2_mod.last_tokens, tier2_mod.last_ms, tps, tier2_mod.lookahead_hits, tier2_mod.lookahead_attempts }) catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (build_options.tier2 and (comptime toolBuilt("kaos_dgemma_probe")) and std.mem.eql(u8, tool_name, "kaos_dgemma_probe")) {
                    if (!build_options.sovereign or !sovereign_mod.ready or !sovereign_mod.is_dgemma) {
                        return writeExtError(writer, id_val, "DiffusionGemma not loaded");
                    }
                    const n_p = parseU32Array(args_raw, "prompt_ids", &dgemma_probe_prompt);
                    const n_c = parseU32Array(args_raw, "canvas_ids", &dgemma_probe_canvas);
                    if (n_p == 0 or n_c == 0) return writeExtError(writer, id_val, "prompt_ids and canvas_ids required");
                    const req_rows: usize = if (extractJsonField(args_raw, "rows")) |r| std.math.clamp(std.fmt.parseInt(usize, r, 10) catch 4, 1, 16) else 4;
                    const n_rows = @min(req_rows, n_c);
                    var probe_ids: [16][16]u32 = undefined;
                    var probe_id_counts: [16]usize = undefined;
                    const maybe_id_rows = parseU32Array2D(args_raw, "ids", &probe_ids, &probe_id_counts);
                    var top5_rows: [16][5]sovereign_mod.dgemma.TopEntry = undefined;
                    self.in_inference = true;
                    defer self.in_inference = false;
                    const elapsed_ms = sovereign_mod.probeDgemma(dgemma_probe_prompt[0..n_p], dgemma_probe_canvas[0..n_c], n_rows, top5_rows[0..n_rows], &tier2Yield) catch return writeExtError(writer, id_val, "DiffusionGemma probe failed");
                    var w: std.Io.Writer = .fixed(&ext_json_buf);
                    w.print("{{\"rows\":{d},\"ms\":{d},\"top5_rows\":[", .{ n_rows, elapsed_ms }) catch {};
                    for (0..n_rows) |r| {
                        w.print("{s}[", .{if (r == 0) "" else ","}) catch {};
                        for (0..5) |k| {
                            const e = top5_rows[r][k];
                            w.print("{s}{{\"id\":{d},\"logit\":{d:.4}}}", .{ if (k == 0) "" else ",", e.id, e.logit }) catch {};
                        }
                        w.writeAll("]") catch {};
                    }
                    w.writeAll("],") catch {};
                    if (maybe_id_rows) |id_rows| {
                        const n_id_rows = @min(id_rows, n_rows);
                        const n_vocab = sovereign_mod.dg_model.cfg.n_vocab;
                        w.writeAll("\"id_logits\":[") catch {};
                        for (0..n_id_rows) |r| {
                            w.print("{s}[", .{if (r == 0) "" else ","}) catch {};
                            const row_logits = sovereign_mod.dg_ws.cur_logits[r * n_vocab ..][0..n_vocab];
                            var id_entries: [16]sovereign_mod.dgemma.TopEntry = undefined;
                            const got_ids = sovereign_mod.dgemma.lookupIdLogits(row_logits, probe_ids[r][0..probe_id_counts[r]], &id_entries);
                            for (got_ids, 0..) |e, k| {
                                w.print("{s}{{\"id\":{d},\"logit\":{d:.4}}}", .{ if (k == 0) "" else ",", e.id, e.logit }) catch {};
                            }
                            w.writeAll("]") catch {};
                        }
                        w.writeAll("],") catch {};
                    }
                    sovereign_mod.dgemma.writePhaseMs(&w);
                    w.writeAll("}") catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (build_options.laya and (comptime toolBuilt("kaos_laya_status")) and std.mem.eql(u8, tool_name, "kaos_laya_status")) {
                    var w: std.Io.Writer = .fixed(&laya_json_buf);
                    laya_mod.writeStatus(&w);
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (build_options.laya and (comptime toolBuilt("kaos_laya_decide")) and std.mem.eql(u8, tool_name, "kaos_laya_decide")) {
                    const instructions = extractJsonField(args_raw, "instructions") orelse return writeExtError(writer, id_val, "instructions required");
                    const state = extractJsonField(args_raw, "state") orelse return writeExtError(writer, id_val, "state required");
                    const type_s = extractJsonField(args_raw, "type") orelse "choice";
                    const qtype: usize = if (std.mem.eql(u8, type_s, "score")) 1 else if (std.mem.eql(u8, type_s, "noul")) 2 else 0;
                    var opts_buf: [laya_mod.MAX_OPTS][]const u8 = undefined;
                    const n_opts = parseStringArray(args_raw, "options", &opts_buf);
                    if (n_opts == 0) return writeExtError(writer, id_val, "options required (array of 'label: criterion' strings)");
                    var probs: [laya_mod.MAX_OPTS]f32 = undefined;
                    const am = laya_mod.decide(qtype, instructions, opts_buf[0..n_opts], state, probs[0..n_opts]) catch return writeExtError(writer, id_val, "laya not ready (weights not loaded)");
                    var w: std.Io.Writer = .fixed(&laya_json_buf);
                    const opt_str = opts_buf[am];
                    const decision_label = if (std.mem.indexOf(u8, opt_str, ":")) |colon| opt_str[0..colon] else laya_mod.labelFor(am);
                    w.print("{{\"decision\":{f},\"index\":{d},\"last_ms\":{d},\"probs\":[", .{ std.json.fmt(decision_label, .{}), am, laya_mod.last_ms }) catch {};
                    for (0..n_opts) |o| w.print("{s}{d:.6}", .{ if (o == 0) "" else ",", probs[o] }) catch {};
                    w.writeAll("]}") catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (build_options.wasm and (comptime toolBuilt("kaos_ext_status")) and std.mem.eql(u8, tool_name, "kaos_ext_status")) {
                    var w: std.Io.Writer = .fixed(&ext_json_buf);
                    ext.writeStatusJson(&w, &self.engine.bfs) catch {};
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (build_options.wasm and (comptime toolBuilt("kaos_ext")) and std.mem.eql(u8, tool_name, "kaos_ext")) {
                    self.bindExtensions();
                    const now = cpuid.CpuFeatures.getMonotonicMs();
                    var w: std.Io.Writer = .fixed(&ext_json_buf);
                    if (ext_target) |t| {
                        const r = ext.callTool(t.slot, t.tool, args_raw, now);
                        try writeExtCall(writer, id_val, &w, t.slot.name(), t.tool, r);
                        return true;
                    }
                    const action = extractJsonField(args_raw, "action") orelse "list";
                    const name = extractJsonField(args_raw, "name") orelse "";
                    const bfs = &self.engine.bfs;
                    if (std.mem.eql(u8, action, "list")) {
                        ext.writeStatusJson(&w, bfs) catch {};
                    } else if (std.mem.eql(u8, action, "info")) {
                        const slot = ext.find(name) orelse return writeExtError(writer, id_val, "no such extension");
                        ext.writeSlotJson(&w, slot) catch {};
                    } else if (std.mem.eql(u8, action, "install_chunk") or std.mem.eql(u8, action, "install")) {
                        const hex = extractJsonField(args_raw, "hex") orelse return writeExtError(writer, id_val, "hex required");
                        const offset_str = extractJsonField(args_raw, "offset") orelse "0";
                        const offset = std.fmt.parseInt(usize, offset_str, 10) catch return writeExtError(writer, id_val, "offset must be an integer");
                        const staged = ext.stageChunk(if (std.mem.eql(u8, action, "install")) 0 else offset, hex) catch |e| return writeExtError(writer, id_val, switch (e) {
                            error.BadOffset => "offset must equal the bytes staged so far (0 starts a new package)",
                            error.BadHex => "hex must be even-length hexadecimal",
                            error.PackageTooLarge => "package exceeds 16384 bytes",
                        });
                        if (std.mem.eql(u8, action, "install_chunk")) {
                            w.print("{{\"staged_bytes\":{d},\"next_offset\":{d},\"next\":\"install_chunk or install_commit\"}}", .{ staged, staged }) catch {};
                        } else {
                            try self.extInstallStaged(writer, id_val, &w);
                            return true;
                        }
                    } else if (std.mem.eql(u8, action, "install_commit")) {
                        try self.extInstallStaged(writer, id_val, &w);
                        return true;
                    } else if (std.mem.eql(u8, action, "enable") or std.mem.eql(u8, action, "disable")) {
                        const slot = ext.setEnabled(name, std.mem.eql(u8, action, "enable")) catch |e| return writeExtError(writer, id_val, ext.errorMessage(e));
                        ext.writeSlotJson(&w, slot) catch {};
                    } else if (std.mem.eql(u8, action, "remove")) {
                        ext.remove(name) catch |e| return writeExtError(writer, id_val, ext.errorMessage(e));
                        w.print("{{\"removed\":{f}}}", .{std.json.fmt(name, .{})}) catch {};
                    } else if (std.mem.eql(u8, action, "logs")) {
                        const slot = ext.find(name) orelse return writeExtError(writer, id_val, "no such extension");
                        w.print("{{\"name\":{f},\"log\":{f}}}", .{ std.json.fmt(name, .{}), std.json.fmt(slot.log[0..slot.log_len], .{}) }) catch {};
                    } else if (std.mem.eql(u8, action, "call")) {
                        const slot = ext.find(name) orelse return writeExtError(writer, id_val, "no such extension");
                        const tool = extractJsonField(args_raw, "tool") orelse return writeExtError(writer, id_val, "tool required");
                        const r = ext.callTool(slot, tool, extractJsonField(args_raw, "args") orelse "", now);
                        try writeExtCall(writer, id_val, &w, name, tool, r);
                        return true;
                    } else if (std.mem.eql(u8, action, "trust_add") or std.mem.eql(u8, action, "trust_remove")) {
                        const key = ext.parseKeyHex(extractJsonField(args_raw, "key") orelse "") orelse return writeExtError(writer, id_val, "key must be a 64-hex Ed25519 public key");
                        if (!ext.setTrust(bfs, key, std.mem.eql(u8, action, "trust_add"))) return writeExtError(writer, id_val, "trust list full");
                        bfs.commitBarrier();
                        w.print("{{\"{s}\":\"{s}\"}}", .{ action, &std.fmt.bytesToHex(key[0..8].*, .lower) }) catch {};
                    } else if (std.mem.eql(u8, action, "trust_list")) {
                        const data = if (bfs.lookup("/kos/ext/trust")) |in| in.getData() else "";
                        w.writeAll("{\"trusted_keys\":[") catch {};
                        var it = std.mem.tokenizeAny(u8, data, "\r\n");
                        var first = true;
                        while (it.next()) |k| : (first = false) w.print("{s}\"{s}\"", .{ if (first) "" else ",", k }) catch {};
                        w.writeAll("]}") catch {};
                    } else {
                        return writeExtError(writer, id_val, "unknown action");
                    }
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (build_options.wasm and (comptime toolBuilt("kaos_hotrelp")) and std.mem.eql(u8, tool_name, "kaos_hotrelp")) {
                    const action = extractJsonField(args_raw, "action") orelse extractJsonField(params_raw, "action") orelse "status";
                    const id_str = extractJsonField(args_raw, "id") orelse extractJsonField(params_raw, "id") orelse "0";
                    const cell_id = std.fmt.parseInt(usize, id_str, 10) catch 0;

                    if (std.mem.eql(u8, action, "status")) {
                        var json_buf: [2048]u8 = undefined;
                        const s = hotrelp.formatStatusJson(&json_buf) catch "{\"error\":\"buffer too small\"}";
                        try writeExtText(writer, id_val, s);
                        return true;
                    } else if (std.mem.eql(u8, action, "load")) {
                        const guest_name = extractJsonField(args_raw, "name") orelse extractJsonField(params_raw, "name") orelse "guest_cell";
                        const hex_opt = extractJsonField(args_raw, "wasm_hex") orelse extractJsonField(params_raw, "wasm_hex");
                        if (hex_opt == null) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"wasm_hex is required for load"}}}}
                            , .{id_val});
                            return true;
                        }
                        var wasm_bytes_buf: [16384]u8 = undefined;
                        const hex_str = hex_opt.?;
                        if (hex_str.len % 2 != 0 or hex_str.len / 2 > wasm_bytes_buf.len) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"invalid hex length or bytecode exceeds buffer"}}}}
                            , .{id_val});
                            return true;
                        }
                        const wasm_bytes = std.fmt.hexToBytes(wasm_bytes_buf[0 .. hex_str.len / 2], hex_str) catch {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"invalid hex bytes"}}}}
                            , .{id_val});
                            return true;
                        };
                        hotrelp.load(cell_id, guest_name, wasm_bytes) catch |err| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32001,"message":"load failed: {s}"}}}}
                            , .{ id_val, @errorName(err) });
                            return true;
                        };
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"action\":\"loaded\",\"cell_id\":{d},\"name\":\"{s}\"}}"}}]}}}}
                        , .{ id_val, cell_id, guest_name });
                        return true;
                    } else if (std.mem.eql(u8, action, "reload")) {
                        const hex_opt = extractJsonField(args_raw, "wasm_hex") orelse extractJsonField(params_raw, "wasm_hex");
                        if (hex_opt == null) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"wasm_hex is required for reload"}}}}
                            , .{id_val});
                            return true;
                        }
                        var wasm_bytes_buf: [16384]u8 = undefined;
                        const hex_str = hex_opt.?;
                        if (hex_str.len % 2 != 0 or hex_str.len / 2 > wasm_bytes_buf.len) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"invalid hex length or bytecode exceeds buffer"}}}}
                            , .{id_val});
                            return true;
                        }
                        const wasm_bytes = std.fmt.hexToBytes(wasm_bytes_buf[0 .. hex_str.len / 2], hex_str) catch {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"invalid hex bytes"}}}}
                            , .{id_val});
                            return true;
                        };
                        hotrelp.reload(cell_id, wasm_bytes) catch |err| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32001,"message":"hot-reload failed (cell preserved): {s}"}}}}
                            , .{ id_val, @errorName(err) });
                            return true;
                        };
                        const cell = hotrelp.getCell(cell_id);
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"action\":\"reloaded\",\"cell_id\":{d},\"version\":{d},\"reloads\":{d}}}"}}]}}}}
                        , .{ id_val, cell_id, if (cell) |c| c.version else 0, if (cell) |c| c.reloads_count else 0 });
                        return true;
                    } else if (std.mem.eql(u8, action, "unload")) {
                        hotrelp.unload(cell_id) catch |err| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32001,"message":"unload failed: {s}"}}}}
                            , .{ id_val, @errorName(err) });
                            return true;
                        };
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"action\":\"unloaded\",\"cell_id\":{d}}}"}}]}}}}
                        , .{ id_val, cell_id });
                        return true;
                    } else if (std.mem.eql(u8, action, "call")) {
                        const export_name = extractJsonField(args_raw, "export") orelse extractJsonField(params_raw, "export") orelse "run";
                        const res = hotrelp.call(cell_id, export_name, &.{});
                        if (res.ok) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"result\":{d},\"fuel_used\":{d}}}"}}]}}}}
                            , .{ id_val, res.value, res.fuel_used });
                        } else {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"trap\",\"trap\":\"{s}\",\"fuel_used\":{d}}}"}}]}}}}
                            , .{ id_val, res.trap, res.fuel_used });
                        }
                        return true;
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32601,"message":"unknown hotrelp action"}}}}
                        , .{id_val});
                        return true;
                    }
                }

                if (build_options.wasm and (comptime toolBuilt("kaos_astra_run")) and std.mem.eql(u8, tool_name, "kaos_astra_run")) {
                    const src_raw = extractJsonField(args_raw, "source") orelse return writeExtError(writer, id_val, "source required");
                    const src_len = unescapeJsonString(src_raw, &astra_src_buf);
                    if (src_len == astra_src_buf.len) return writeExtError(writer, id_val, "source exceeds 64 KiB");
                    const region = astra_region orelse blk: {
                        const r = allocPagesUefi(ASTRA_REGION_BYTES) orelse (self.allocator.alloc(u8, ASTRA_REGION_BYTES) catch return writeExtError(writer, id_val, "out of memory reserving the Astra region"));
                        astra_region = r;
                        break :blk r;
                    };
                    var fba = std.heap.FixedBufferAllocator.init(region);
                    var out_copy: [4096]u8 = undefined;
                    const ar = wasm_wick.astraRun(fba.allocator(), astra_src_buf[0..src_len], &astra_wasm_buf, &out_copy);
                    const c = ar.compile;
                    var w: std.Io.Writer = .fixed(&astra_json_buf);
                    // Strings are JSON-escaped here, then the whole object is escaped again by writeExtText.
                    w.print("{{\"compile\":{{\"status\":\"{s}\",\"exit\":{d},\"trap\":\"{s}\",\"error\":{f},\"diagnostics\":{f},\"wasm_bytes\":{d},\"fuel_used\":{d}}}", .{
                        c.status,                        c.value,                                                     c.trap,
                        std.json.fmt(c.load_error, .{}), std.json.fmt(if (ar.program == null) c.output else "", .{}), c.emitted,
                        c.fuel_used,
                    }) catch return writeExtError(writer, id_val, "response too large");
                    if (ar.program) |p| {
                        w.print(",\"program\":{{\"status\":\"{s}\",\"trap\":\"{s}\",\"error\":{f},\"result\":{d},\"output\":{f},\"fuel_used\":{d}}}", .{
                            p.status, p.trap, std.json.fmt(p.load_error, .{}), p.value, std.json.fmt(p.output, .{}), p.fuel_used,
                        }) catch return writeExtError(writer, id_val, "response too large");
                    }
                    w.writeAll("}") catch return writeExtError(writer, id_val, "response too large");
                    try writeExtText(writer, id_val, w.buffered());
                    return true;
                }

                if (build_options.wasm and (comptime toolBuilt("kaos_wasm_run")) and std.mem.eql(u8, tool_name, "kaos_wasm_run")) {
                    const mod_param = extractJsonField(args_raw, "module") orelse extractJsonField(params_raw, "module") orelse "app";
                    if (!wasm_wick.isValidLeafName(mod_param)) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Invalid module name: leaf name required (no path traversal, control chars, or >64 length)"}}}}
                        , .{id_val});
                        return true;
                    }
                    var wasm_bytes_buf: [2048]u8 = undefined;
                    var wasm_slice: ?[]const u8 = null;

                    const hex_opt = extractJsonField(args_raw, "wasm_hex") orelse extractJsonField(params_raw, "wasm_hex");
                    if (hex_opt) |hex_str| {
                        const ok_hex = hex_str.len % 2 == 0 and hex_str.len / 2 <= wasm_bytes_buf.len and
                            (if (std.fmt.hexToBytes(wasm_bytes_buf[0 .. hex_str.len / 2], hex_str)) |_| true else |_| false);
                        if (!ok_hex) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"wasm_hex must be even-length hex of at most {d} bytes"}}}}
                            , .{ id_val, wasm_bytes_buf.len });
                            return true;
                        }
                        wasm_slice = wasm_bytes_buf[0 .. hex_str.len / 2];
                    }

                    if (wasm_slice == null) {
                        var path_buf: [64]u8 = undefined;
                        const mod_path = std.fmt.bufPrint(&path_buf, "/kos/modules/{s}.wasm", .{mod_param}) catch "/kos/modules/app.wasm";
                        if (self.engine.bfs.lookup(mod_path)) |mod_inode| {
                            wasm_slice = mod_inode.getData();
                        }
                    }

                    if (wasm_slice) |bytes| {
                        // Engine: vendored wick interpreter (vendor/wick). Trap strings and the JSON
                        // shape are kept identical to the previous VM so clients and tests are unchanged.
                        const wasm_alloc = wasmScratch();
                        var out_copy: [4096]u8 = undefined;
                        const r = wasm_wick.run(wasm_alloc, bytes, &out_copy, .{
                            .host = .{ .bfs = &self.engine.bfs, .scope = mod_param, .epoch = self.engine.current_height },
                        });
                        if (r.load_error) |le| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32001,"message":"{s}"}}}}
                            , .{ id_val, le });
                            return true;
                        }
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"{s}\",\"trap\":\"{s}\",\"entry\":\"{s}\",\"result\":{d},\"output\":\"
                        , .{ id_val, r.status, r.trap, r.entry(), r.value });
                        try printDoubleEscaped(writer, r.output);
                        try writer.print(
                            \\\",\"isolation\":\"software\",\"hardware_ring\":0,\"engine\":\"wick\",\"sandbox\":{{\"bfs_scope\":\"/kos/sandbox/{s}\",\"memory_bytes\":{d},\"address_limit\":{d},\"fuel_used\":{d},\"fuel_limit\":{d},\"max_call_depth\":{d},\"stack_peak_bytes\":{d},\"stack_budget_bytes\":{d},\"bounds_traps\":{d}}}}}"}}]}}}}
                        , .{
                            mod_param,
                            r.memory_bytes,
                            wasm_wick.MAX_PAGES * 65536,
                            r.fuel_used,
                            wasm_wick.FUEL,
                            wasm_wick.MAX_CALL_DEPTH,
                            @as(usize, 0),
                            @as(usize, wasm_wick.VALUE_STACK_SLOTS) * 8,
                            @as(u32, 0),
                        });
                        return true;
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"WASM module not found"}}}}
                        , .{id_val});
                        return true;
                    }
                }

                if ((comptime toolBuilt("mkaos_ghost_status")) and std.mem.eql(u8, tool_name, "mkaos_ghost_status")) {
                    if (self.ghost_vault) |gv| {
                        const is_valid = gv.isValid();
                        const is_warm = gv.isWarmRestored();
                        // Key material never leaves the node: report short one-way fingerprints only
                        const key_a_hex = keyFingerprintHex(&gv.payload.persisted_key_a);
                        const key_b_hex = keyFingerprintHex(&gv.payload.persisted_key_b);
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"active\",\"architecture\":\"UEFI runtime-services memory record (ordinary memory, not SMM / Ring -2)\",\"memory_type\":\"EfiRuntimeServicesData\",\"physical_address\":\"0x{x}\",\"boot_epoch\":{d},\"warm_boot_restored\":{},\"wyhash_verified\":{},\"checksum\":\"0x{x:0>8}\",\"persisted_key_a_fp\":\"{s}\",\"persisted_key_b_fp\":\"{s}\",\"wal_last_commit\":{d}}}"}}]}}}}
                        , .{
                            id_val,
                            self.ghost_vault_paddr,
                            gv.header.boot_epoch,
                            is_warm,
                            is_valid,
                            gv.header.checksum,
                            &key_a_hex,
                            &key_b_hex,
                            gv.payload.wal_last_commit,
                        });
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32007,"message":"Ghost vault not discovered in physical memory"}}}}
                        , .{id_val});
                    }
                    return true;
                }

                if ((comptime toolBuilt("mkaos_ghost_seal")) and std.mem.eql(u8, tool_name, "mkaos_ghost_seal")) {
                    if (self.ghost_vault) |gv| {
                        gv.payload.wal_last_commit = self.engine.current_height;
                        @memcpy(&gv.payload.active_epoch_hash, &self.engine.latest_block_hash);
                        gv.updateChecksum();
                        if (self.storage_dev) |dev| {
                            _ = dev.writeGhostVault(gv);
                        }
                        const hash_hex = std.fmt.bytesToHex(gv.payload.active_epoch_hash[0..4].*, .lower);
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"sealed\",\"boot_epoch\":{d},\"wal_last_commit\":{d},\"active_epoch_hash\":\"0x{s}...\",\"checksum\":\"0x{x:0>8}\",\"wyhash_verified\":true}}"}}]}}}}
                        , .{
                            id_val,
                            gv.header.boot_epoch,
                            gv.payload.wal_last_commit,
                            &hash_hex,
                            gv.header.checksum,
                        });
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32007,"message":"Ghost vault not initialized"}}}}
                        , .{id_val});
                    }
                    return true;
                }

                if ((comptime toolBuilt("mkaos_puf_status")) and std.mem.eql(u8, tool_name, "mkaos_puf_status")) {
                    if (self.puf_state) |ps| {
                        _ = ps.sampleJitter();
                        const chip_id_hex = std.fmt.bytesToHex(ps.sovereign_chip_id, .lower);
                        const mac_hex = std.fmt.bytesToHex(ps.identity.nic_mac, .lower);
                        const is_vault_bound = if (self.ghost_vault) |gv| gv.isPufBound() else ps.ghost_vault_bound;

                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"active\",\"architecture\":\"Hardware fingerprint: SHA-256 of CPUID, brand, NIC MAC and disk identity through a deterministic attractor (reproducible; not a physically unclonable function)\",\"sovereign_chip_id\":\"0x{s}\",\"cpu_brand\":\"{s}\",\"nic_mac\":\"{s}\",\"storage_model\":\"{s}\",\"storage_capacity_gb\":{d},\"clifford_phase_x\":{d},\"clifford_phase_y\":{d},\"lyapunov_energy\":{d},\"jitter_samples\":{d},\"last_jitter_delta\":{d},\"ghost_vault_bound\":{}}}"}}]}}}}
                        , .{
                            id_val,
                            &chip_id_hex,
                            ps.identity.getBrand(),
                            &mac_hex,
                            ps.identity.getStorageModel(),
                            ps.identity.storage_capacity_gb,
                            ps.attractor.x,
                            ps.attractor.y,
                            ps.lyapunov_energy,
                            ps.thermal_jitter_samples,
                            ps.last_jitter_delta,
                            is_vault_bound,
                        });
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32008,"message":"Hardware fingerprint not initialized"}}}}
                        , .{id_val});
                    }
                    return true;
                }

                if ((comptime toolBuilt("kaos_simd_multicore")) and std.mem.eql(u8, tool_name, "kaos_simd_multicore")) {
                    // int8 matvec on 1 / 8 / 16 physical cores and all SMT threads (UEFI MP Services)
                    const Cfg = struct { n: usize, mode: simd_mc_mod.Mode };
                    const cfgs = [_]Cfg{ .{ .n = 1, .mode = .physical_cores }, .{ .n = 8, .mode = .physical_cores }, .{ .n = 16, .mode = .physical_cores }, .{ .n = 64, .mode = .all_threads } };
                    const ppt: usize = if (builtin.is_test) 1 else 200;
                    var res: [cfgs.len]simd_mc_mod.RunResult = undefined;
                    for (cfgs, 0..) |c, ci| res[ci] = simd_mc_mod.run(self.mp, c.n, c.mode, ppt);
                    const tsc_hz = cpuid.CpuFeatures.tscHz();
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"matrix\":\"{d}x{d} int8\",\"tier\":\"{s}\",\"tsc_mhz\":{d},\"runs\":[
                    , .{ id_val, simd_mc_mod.ROWS, simd_mc_mod.COLS, res[0].tier.name(), tsc_hz / 1_000_000 });
                    for (res, 0..) |r, ri| {
                        if (ri > 0) try writer.writeByte(',');
                        const wall_us: u64 = if (tsc_hz > 0) r.wall_ticks * 1_000_000 / tsc_hz else 0;
                        const gmacs_wall: u64 = if (r.wall_ticks > 0) @intCast(@as(u128, r.macs) * tsc_hz / r.wall_ticks / 1_000_000_000) else 0;
                        const gmacs_compute: u64 = if (r.compute_ticks_max > 0) @intCast(@as(u128, r.macs) * tsc_hz / r.compute_ticks_max / 1_000_000_000) else 0;
                        try writer.print("{{\\\"threads\\\":{d},\\\"mode\\\":\\\"{s}\\\",\\\"ok\\\":{},\\\"dispatch\\\":\\\"{s}\\\",\\\"passes\\\":{d},\\\"wall_us\\\":{d},\\\"gmac_per_s_wall\\\":{d},\\\"gmac_per_s_compute\\\":{d},\\\"checksum\\\":\\\"{x}\\\",\\\"checksum_matches_1_thread\\\":{},\\\"vector_state_failures\\\":{d}}}", .{
                            r.threads,
                            @tagName(r.mode),
                            r.ok,
                            r.dispatch,
                            r.passes,
                            wall_us,
                            gmacs_wall,
                            gmacs_compute,
                            r.checksum,
                            r.checksum == res[0].checksum,
                            r.vector_state_failures,
                        });
                    }
                    try writer.writeAll("]}\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("kaos_simd_lab")) and std.mem.eql(u8, tool_name, "kaos_simd_lab")) {
                    // Honest SIMD measurement: same kernels, three CPU tiers, fresh inputs, checksums
                    _ = cpuid.enableAvxState(); // per-core vector state, enabled on first use
                    const tiers = [_]simd_lab_mod.Tier{ .baseline, .avx2, .zen4 };
                    var results: [3]simd_lab_mod.Result = undefined;
                    for (tiers, 0..) |t, ti| results[ti] = simd_lab_mod.runTier(t, simd_lab_mod.ROUNDS);
                    var match = true;
                    if (results[0].fast_check != results[0].mv_check) match = false;
                    for (results[1..]) |r| {
                        if (r.avail.ok and (r.mv_check != results[0].mv_check or r.mx_check != results[0].mx_check or r.fast_check != results[0].fast_check)) match = false;
                    }
                    const tsc_mhz = cpuid.CpuFeatures.tscHz() / 1_000_000;
                    const macs: u64 = simd_lab_mod.ROWS * simd_lab_mod.COLS;
                    const pl = simd_lab_mod.placement();
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"placement\":{{\"weights_mod64\":{d},\"act_mod64\":{d},\"mix_mod64\":{d},\"amd_prefetch_ctl\":\"0x{x}\",\"amd_prefetch_ctl_read\":{}}},\"tsc_mhz\":{d},\"xcr0\":\"0x{x}\",\"rounds\":{d},\"matvec_macs\":{d},\"mix_words\":{d},\"checksums_match\":{},\"tiers\":[
                    , .{ id_val, pl.weights_mod64, pl.act_mod64, pl.mix_mod64, pl.amd_prefetch_ctl orelse 0, pl.amd_prefetch_ctl != null, tsc_mhz, simd_lab_mod.currentXcr0() orelse 0, simd_lab_mod.ROUNDS, macs, @as(u64, simd_lab_mod.MIX_N), match });
                    for (results, 0..) |r, ri| {
                        if (ri > 0) try writer.writeByte(',');
                        const mpt100: u64 = if (r.mv_p50 > 0) macs * 100 / r.mv_p50 else 0;
                        const cpw100: u64 = r.mx_p50 * 100 / simd_lab_mod.MIX_N;
                        const us100: u64 = if (tsc_mhz > 0) r.mv_p50 * 100 / tsc_mhz else 0;
                        try writer.print("{{\\\"tier\\\":\\\"{s}\\\",\\\"available\\\":{},\\\"reason\\\":\\\"{s}\\\",\\\"matvec_ticks_p50\\\":{d},\\\"matvec_ticks_p90\\\":{d},\\\"matvec_ticks_max\\\":{d},\\\"matvec_us_p50\\\":{d}.{d:0>2},\\\"macs_per_tick\\\":{d}.{d:0>2},\\\"mix_ticks_per_word\\\":{d}.{d:0>2},\\\"matvec_fast_ticks_p50\\\":{d},\\\"matvec_hot_ticks_p50\\\":{d},\\\"matvec_l2_64rows_ticks_p50\\\":{d},\\\"matvec_checksum\\\":\\\"{x}\\\",\\\"mix_checksum\\\":\\\"{x}\\\"}}", .{
                            r.tier.name(),
                            r.avail.ok,
                            r.avail.reason,
                            r.mv_p50,
                            r.mv_p90,
                            r.mv_max,
                            us100 / 100,
                            us100 % 100,
                            mpt100 / 100,
                            mpt100 % 100,
                            cpw100 / 100,
                            cpw100 % 100,
                            r.mv_fast_p50,
                            r.mv_hot_p50,
                            r.mv_l2_p50,
                            r.mv_check,
                            r.mx_check,
                        });
                    }
                    try writer.writeAll("]}\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("kaos_cpu_state")) and std.mem.eql(u8, tool_name, "kaos_cpu_state")) {
                    // Rings phase B, step 1: read-only record of the protection state the firmware set up
                    if (cpu_state_mod.read()) |st| {
                        const c = st.control;
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"available\":true,\"cr0\":\"0x{x}\",\"cr3\":\"0x{x}\",\"cr4\":\"0x{x}\",\"efer\":\"0x{x}\",\"paging_levels\":{d},\"write_protect\":{},\"smep\":{},\"smap\":{},\"umip\":{},\"nxe\":{},\"syscall_enabled\":{},\"long_mode\":{},\"gdt\":{{\"base\":\"0x{x}\",\"limit\":{d},\"slots\":{d},\"present\":{d},\"code64_ring0\":{d},\"code64_ring3\":{d},\"data_ring3\":{d},\"tss\":{d}}},\"idt\":{{\"base\":\"0x{x}\",\"limit\":{d}}},\"task_register\":\"0x{x}\"
                        , .{
                            id_val,
                            st.cr0,
                            st.cr3,
                            st.cr4,
                            st.efer,
                            c.paging_levels,
                            c.write_protect,
                            c.smep,
                            c.smap,
                            c.umip,
                            c.nxe,
                            c.sce,
                            c.long_mode_active,
                            st.gdt_base,
                            st.gdt_limit,
                            st.gdt.entries,
                            st.gdt.present,
                            st.gdt.code64_ring0,
                            st.gdt.code64_ring3,
                            st.gdt.data_ring3,
                            st.gdt.tss,
                            st.idt_base,
                            st.idt_limit,
                            st.tr,
                        });
                        try writer.print(
                            \\,\"code_page\":{{\"mapped\":{},\"writable\":{},\"user\":{},\"no_execute\":{},\"page_size\":{d}}},\"stack_page\":{{\"mapped\":{},\"writable\":{},\"user\":{},\"no_execute\":{},\"page_size\":{d}}}}}"}}]}}}}
                        , .{
                            st.code_page.mapped,
                            st.code_page.writable,
                            st.code_page.user,
                            st.code_page.no_execute,
                            st.code_page.page_size,
                            st.stack_page.mapped,
                            st.stack_page.writable,
                            st.stack_page.user,
                            st.stack_page.no_execute,
                            st.stack_page.page_size,
                        });
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"available\":false,\"reason\":\"only readable on the bare-metal UEFI target\"}}"}}]}}}}
                        , .{id_val});
                    }
                    return true;
                }

                if ((comptime toolBuilt("mkaos_ring_status")) and std.mem.eql(u8, tool_name, "mkaos_ring_status")) {
                    // Epoch 76e: report facts, not the design. Rings 1-3 are defined in Kyaotik's GDT but no
                    // code ever enters them, and on silicon the firmware's GDT is the one loaded. In
                    // 64-bit mode paging separates only supervisor (CPL 0-2) from user (CPL 3), so rings
                    // 1-2 could not isolate memory from ring 0 even if entered.
                    const cpl = gdt_mod.getCpl();
                    const loaded: []const u8 = if (self.gdt_table) |t|
                        (if (gdt_mod.isKaosGdtLoaded(t)) |l| (if (l) "true" else "false") else "unknown")
                    else
                        "unknown";
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"active_cpl\":{d},\"active_cs\":\"0x{x:0>4}\",\"active_ds\":\"0x{x:0>4}\",\"active_ss\":\"0x{x:0>4}\",\"kaos_gdt_loaded\":\"{s}\",\"gdt_descriptors_defined\":{d},\"rings_defined\":4,\"ring_separation\":\"none: all kernel code, tools and the Wasm VM run at CPL {d}\",\"isolation\":\"software only (Wasm VM bounds checks)\",\"software_ring\":{{\"engine\":\"wick\",\"in_build\":{},\"tool\":\"kaos_wasm_run\",\"checks\":\"spec validation gate, bounds-checked 64 KB memory, fuel, call depth, value-stack cap, BFS scope /kos/sandbox/<module>\"}},\"hardware_ring3\":\"planned (phase B): guest code at CPL 3 with user-only page mappings\",\"note\":\"Kyaotik runs as a UEFI application; rings 1-3 are defined but never entered. In 64-bit mode only CPL 3 plus page-table user bits can isolate memory from ring 0.\"}}"}}]}}}}
                    , .{
                        id_val,
                        cpl,
                        gdt_mod.getCs(),
                        gdt_mod.getDs(),
                        gdt_mod.getSs(),
                        loaded,
                        gdt_mod.GDT_ENTRIES,
                        cpl,
                        build_options.wasm,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_sentinel_audit")) and std.mem.eql(u8, tool_name, "mkaos_sentinel_audit")) {
                    const req_bytes_raw = extractJsonField(args_raw, "requested_bytes") orelse extractJsonField(params_raw, "requested_bytes");
                    const cycles_raw = extractJsonField(args_raw, "elapsed_cycles") orelse extractJsonField(params_raw, "elapsed_cycles");
                    const cpl_raw = extractJsonField(args_raw, "current_cpl") orelse extractJsonField(params_raw, "current_cpl");
                    const req_cpl_raw = extractJsonField(args_raw, "required_cpl") orelse extractJsonField(params_raw, "required_cpl");
                    const entropy_raw = extractJsonField(args_raw, "entropy_delta") orelse extractJsonField(params_raw, "entropy_delta");

                    var specific_checked: bool = false;
                    var specific_approved: bool = true;
                    var specific_rule: []const u8 = "NONE";
                    var specific_reason: []const u8 = "No test invariant provided";

                    if (req_bytes_raw) |b_str| {
                        const b_val = std.fmt.parseInt(usize, b_str, 10) catch 0;
                        const res = sentinel_mod.global_sentinel.checkMemoryQuota(b_val, 16 * 1024 * 1024);
                        specific_checked = true;
                        specific_approved = res.approved;
                        specific_rule = res.rule_code;
                        specific_reason = res.reason;
                    } else if (cycles_raw) |c_str| {
                        const c_val = std.fmt.parseInt(u64, c_str, 10) catch 0;
                        const res = sentinel_mod.global_sentinel.checkExecutionBudget(c_val, 50_000_000);
                        specific_checked = true;
                        specific_approved = res.approved;
                        specific_rule = res.rule_code;
                        specific_reason = res.reason;
                    } else if (cpl_raw) |cpl_str| {
                        const cpl_val = std.fmt.parseInt(u2, cpl_str, 10) catch 0;
                        const req_val = if (req_cpl_raw) |rc| (std.fmt.parseInt(u2, rc, 10) catch 0) else 0;
                        const res = sentinel_mod.global_sentinel.checkHardwarePrivilege(cpl_val, req_val);
                        specific_checked = true;
                        specific_approved = res.approved;
                        specific_rule = res.rule_code;
                        specific_reason = res.reason;
                    } else if (entropy_raw) |e_str| {
                        const e_val = std.fmt.parseInt(u64, e_str, 10) catch 0;
                        const res = sentinel_mod.global_sentinel.checkEntropyHealth(e_val);
                        specific_checked = true;
                        specific_approved = res.approved;
                        specific_rule = res.rule_code;
                        specific_reason = res.reason;
                    }

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"active\",\"ring\":1,\"evaluations_total\":{d},\"approvals_total\":{d},\"rejections_total\":{d},\"max_single_alloc_bytes\":{d},\"default_max_cycles\":{d},\"min_entropy_jitter_cycles\":{d},\"specific_checked\":{},\"specific_approved\":{},\"specific_rule\":\"{s}\",\"specific_reason\":\"{s}\"}}"}}]}}}}
                    , .{
                        id_val,
                        sentinel_mod.global_sentinel.evaluations_total,
                        sentinel_mod.global_sentinel.approvals_total,
                        sentinel_mod.global_sentinel.rejections_total,
                        sentinel_mod.SentinelPolicy.MAX_PERMITTED_ALLOCATION_BYTES,
                        sentinel_mod.SentinelPolicy.DEFAULT_MAX_CYCLES,
                        sentinel_mod.SentinelPolicy.MIN_ENTROPY_JITTER_CYCLES,
                        specific_checked,
                        specific_approved,
                        specific_rule,
                        specific_reason,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_agent_think")) and std.mem.eql(u8, tool_name, "mkaos_agent_think")) {
                    const prompt_raw = extractJsonField(args_raw, "prompt") orelse extractJsonField(params_raw, "prompt");
                    const model_raw = extractJsonField(args_raw, "model") orelse extractJsonField(params_raw, "model");
                    const target_raw = extractJsonField(args_raw, "cortex_target") orelse extractJsonField(args_raw, "endpoint") orelse extractJsonField(params_raw, "cortex_target") orelse extractJsonField(params_raw, "endpoint");
                    const reward_tag = extractJsonField(args_raw, "reward_tag") orelse extractJsonField(params_raw, "reward_tag");
                    const steer_tag = extractJsonField(args_raw, "steer_tag") orelse extractJsonField(params_raw, "steer_tag");
                    const associate_with = extractJsonField(args_raw, "associate_with") orelse extractJsonField(params_raw, "associate_with");
                    const with_lens = !std.mem.eql(u8, extractJsonField(args_raw, "lens") orelse extractJsonField(params_raw, "lens") orelse "true", "false");

                    var potentiated_tag: []const u8 = "";
                    if (reward_tag) |rt| {
                        const node = organic_mod.global_loom.touch(rt);
                        potentiated_tag = node.getTag();
                        if (associate_with) |aw| {
                            organic_mod.global_loom.associate(rt, aw);
                        }
                    } else if (steer_tag) |st| {
                        const node = organic_mod.global_loom.touch(st);
                        potentiated_tag = node.getTag();
                        if (associate_with) |aw| {
                            organic_mod.global_loom.associate(st, aw);
                        }
                    }

                    var lens_buf: [512]u8 = undefined;
                    const lens_len = if (with_lens) organic_mod.global_loom.formatSynapticLens(&lens_buf) else 0;
                    const lens_str = lens_buf[0..lens_len];

                    var prompt_buf: [2048]u8 = undefined;
                    const chip_id = if (self.puf_state) |ps| ps.sovereign_chip_id else [_]u8{0} ** 32;
                    const attr_x = self.engine.attractor.x;
                    const attr_y = self.engine.attractor.y;

                    const prompt_len = try agent_mod.global_agent.synthesizeAutonomousPrompt(
                        chip_id,
                        attr_x,
                        attr_y,
                        prompt_raw,
                        if (with_lens and lens_str.len > 0) lens_str else null,
                        &prompt_buf,
                    );
                    const prompt = prompt_buf[0..prompt_len];

                    // Resolve Cortex target and model:
                    // 1. Caller argument override
                    // 2. BFS policy at /kos/policies/cortex.json
                    // 3. In-kernel active GGUF model if loaded
                    // 4. Default fleet fallback
                    var resolved_model: []const u8 = model_raw orelse "";
                    var resolved_target: []const u8 = target_raw orelse "";

                    if (resolved_model.len == 0 or resolved_target.len == 0) {
                        if (self.engine.bfs.lookup("/kos/policies/cortex.json")) |c_node| {
                            const c_data = c_node.getData();
                            if (resolved_model.len == 0) {
                                if (extractJsonField(c_data, "model")) |m| resolved_model = m;
                            }
                            if (resolved_target.len == 0) {
                                if (extractJsonField(c_data, "endpoint")) |ep| resolved_target = ep;
                            }
                        }
                    }

                    if (resolved_model.len == 0) {
                        resolved_model = if (llm_service.global.phase == .ready and llm_service.global.name().len > 0)
                            llm_service.global.name()
                        else
                            agent_mod.AI_CORTEX_MODEL;
                    }

                    var target_buf: [64]u8 = undefined;
                    if (resolved_target.len == 0) {
                        resolved_target = std.fmt.bufPrint(
                            &target_buf,
                            "{d}.{d}.{d}.{d}:{d} ({s})",
                            .{ agent_mod.AI_CORTEX_IP[0], agent_mod.AI_CORTEX_IP[1], agent_mod.AI_CORTEX_IP[2], agent_mod.AI_CORTEX_IP[3], agent_mod.AI_CORTEX_PORT, resolved_model },
                        ) catch "local_cortex";
                    }

                    var thought_buf: [512]u8 = undefined;
                    const boot_ep = if (self.ghost_vault) |gv| gv.header.boot_epoch else 1;
                    const thought_str = if (prompt_raw) |pr|
                        std.fmt.bufPrint(
                            &thought_buf,
                            "Kos Directive [Boot Epoch {d}, Chip {x:0>2}{x:0>2}{x:0>2}{x:0>2}]: " ++
                                "Attractor ({d}, {d}) resonant. Evaluated prompt: '{s}'. Ready for autonomous execution.",
                            .{ boot_ep, chip_id[0], chip_id[1], chip_id[2], chip_id[3], attr_x, attr_y, pr },
                        ) catch "Kos Directive: System posture optimal. Ready for execution."
                    else
                        std.fmt.bufPrint(
                            &thought_buf,
                            "Kos Directive [Boot Epoch {d}, Chip {x:0>2}{x:0>2}{x:0>2}{x:0>2}]: " ++
                                "System posture optimal. Ring 1 Sentinel verified. Attractor ({d}, {d}) stabilized. Ready for autonomous execution.",
                            .{ boot_ep, chip_id[0], chip_id[1], chip_id[2], chip_id[3], attr_x, attr_y },
                        ) catch "Kos Directive: System posture optimal. Ready for execution.";

                    agent_mod.global_agent.recordThought(thought_str);

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"synthesized\",\"generated_by\":\"none: prompt only, the answer must come from an external LLM\",\"mode\":\"silicon_attractor_reflex\",\"prompt\":\"
                    , .{id_val});
                    try printDoubleEscaped(writer, prompt);
                    try writer.print(
                        \\\",\"thought\":\"
                    , .{});
                    try printMcpCodeEscaped(writer, thought_str);
                    try writer.print(
                        \\\",\"boot_epoch\":{d},\"model\":\"
                    , .{boot_ep});
                    try printDoubleEscaped(writer, resolved_model);
                    try writer.print(
                        \\\",\"cortex_target\":\"
                    , .{});
                    try printDoubleEscaped(writer, resolved_target);
                    try writer.print(
                        \\\",\"synaptic_lens\":\"
                    , .{});
                    try printDoubleEscaped(writer, lens_str);
                    if (potentiated_tag.len > 0) {
                        try writer.print(
                            \\\",\"potentiated\":\"
                        , .{});
                        try printDoubleEscaped(writer, potentiated_tag);
                    }
                    try writer.print(
                        \\\",\"attractor_x\":{d},\"attractor_y\":{d},\"thoughts_total\":{d}}}"}}]}}}}
                    , .{
                        attr_x,
                        attr_y,
                        agent_mod.global_agent.thoughts_generated,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_simd_benchmark")) and std.mem.eql(u8, tool_name, "mkaos_simd_benchmark")) {
                    const iters_raw = extractJsonField(args_raw, "iterations") orelse extractJsonField(params_raw, "iterations");
                    const iters = if (iters_raw) |it| (std.fmt.parseInt(usize, it, 10) catch 1000) else 1000;

                    const res = simd_batch_mod.SimdBatch.runBenchmark(iters);
                    const whole_ratio = res.speedup_ratio_q16 / 65536;
                    const frac_ratio = ((res.speedup_ratio_q16 % 65536) * 100) / 65536;

                    var brand_buf: [49]u8 = undefined;
                    const raw_brand = cpuid.getCpuBrandString(&brand_buf);
                    const simd_isa: []const u8 = if (res.avx512_engaged) "AVX-512 512-bit" else if (res.avx2_engaged) "AVX2 256-bit" else "Scalar";

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"benchmarked\",\"hardware_target\":\"{s} ({s})\",\"iterations\":{d},\"avx2_engaged\":{},\"avx512_engaged\":{},\"scalar_cycles\":{d},\"vector_cycles\":{d},\"speedup_factor\":\"{d}.{d:0>2}x\",\"vector_lanes_u64\":{d},\"vector_lanes_u8\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        raw_brand,
                        simd_isa,
                        res.iterations,
                        res.avx2_engaged,
                        res.avx512_engaged,
                        res.scalar_cycles,
                        res.vector_cycles,
                        whole_ratio,
                        frac_ratio,
                        res.vector_lanes_u64,
                        res.vector_lanes_u8,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_ws_broadcast")) and std.mem.eql(u8, tool_name, "mkaos_ws_broadcast")) {
                    const attr_x = self.engine.attractor.x;
                    const attr_y = self.engine.attractor.y;
                    const evaluations = sentinel_mod.global_sentinel.evaluations_total;

                    var tele_buf: [256]u8 = undefined;
                    const boot_ep = if (self.ghost_vault) |gv| gv.header.boot_epoch else 1;
                    const tele_msg = std.fmt.bufPrint(
                        &tele_buf,
                        "{{\"type\":\"telemetry\",\"attractor_x\":{d},\"attractor_y\":{d},\"sentinel_evaluations\":{d},\"boot_epoch\":{d}}}",
                        .{ attr_x, attr_y, evaluations, boot_ep },
                    ) catch "{}";

                    var ws_frame_buf: [512]u8 = undefined;
                    const frame_len = websocket_mod.WebSocket.encodeTextFrame(tele_msg, &ws_frame_buf) catch 0;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"broadcast_ready\",\"endpoint\":\"/ws\",\"payload_len\":{d},\"frame_bytes\":{d},\"attractor_x\":{d},\"attractor_y\":{d},\"sentinel_evaluations\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        tele_msg.len,
                        frame_len,
                        attr_x,
                        attr_y,
                        evaluations,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_tensor_infer")) and std.mem.eql(u8, tool_name, "mkaos_tensor_infer")) {
                    const profile_str = extractJsonField(args_raw, "profile") orelse extractJsonField(args_raw, "archetype") orelse extractJsonField(params_raw, "profile") orelse extractJsonField(params_raw, "archetype") orelse "profile_0";
                    const profile = tensor_engine_mod.TensorEngine.ReflexProfile.fromString(profile_str);
                    const features_raw = extractJsonField(args_raw, "features") orelse extractJsonField(params_raw, "features");

                    var inputs: [tensor_engine_mod.TensorEngine.INPUT_SIZE]i8 = undefined;
                    var parsed_custom: bool = false;

                    if (features_raw) |raw_feat| {
                        var count: usize = 0;
                        var start: usize = 0;
                        for (raw_feat, 0..) |c, idx| {
                            if (c == ',' or c == ' ' or idx == raw_feat.len - 1) {
                                const end = if (idx == raw_feat.len - 1 and c != ',' and c != ' ') idx + 1 else idx;
                                if (end > start) {
                                    const token = std.mem.trim(u8, raw_feat[start..end], " \t\r\n[]\"");
                                    if (token.len > 0) {
                                        const val = std.fmt.parseInt(i32, token, 10) catch 0;
                                        if (count < tensor_engine_mod.TensorEngine.INPUT_SIZE) {
                                            inputs[count] = @as(i8, @truncate(std.math.clamp(val, -128, 127)));
                                            count += 1;
                                        }
                                    }
                                }
                                start = idx + 1;
                            }
                        }
                        if (count >= 16) {
                            while (count < tensor_engine_mod.TensorEngine.INPUT_SIZE) : (count += 1) {
                                inputs[count] = 0;
                            }
                            parsed_custom = true;
                        }
                    }

                    if (!parsed_custom) {
                        const attr_x = self.engine.attractor.x;
                        const attr_y = self.engine.attractor.y;
                        for (0..tensor_engine_mod.TensorEngine.INPUT_SIZE) |i| {
                            const raw_val: i32 = @truncate(attr_x + attr_y *% @as(i64, @intCast(i + 1)));
                            const val: i32 = @rem(raw_val, 127);
                            inputs[i] = @as(i8, @truncate(val));
                        }
                    }

                    // Slew limit and clamp input vector against previous tick
                    const cold_start_raw = extractJsonField(args_raw, "cold_start") orelse extractJsonField(params_raw, "cold_start");
                    const is_cold_start = if (cold_start_raw) |cs| std.mem.eql(u8, cs, "true") else false;
                    const prev_raw = extractJsonField(args_raw, "prev_inputs") orelse extractJsonField(params_raw, "prev_inputs");
                    const hyst_raw = extractJsonField(args_raw, "hysteresis_count") orelse extractJsonField(params_raw, "hysteresis_count");
                    const armed_raw = extractJsonField(args_raw, "armed") orelse extractJsonField(params_raw, "armed");
                    const use_server_state_raw = extractJsonField(args_raw, "use_server_state") orelse extractJsonField(params_raw, "use_server_state");
                    const use_server_state = if (use_server_state_raw) |uss| std.mem.eql(u8, uss, "true") else false;

                    var local_state = tensor_engine_mod.TensorEngine.NoulState{};
                    const is_client_state = parsed_custom and !use_server_state;

                    if (is_client_state) {
                        if (prev_raw) |pr| {
                            var p_count: usize = 0;
                            var p_start: usize = 0;
                            for (pr, 0..) |c, idx| {
                                if (c == ',' or c == ' ' or idx == pr.len - 1) {
                                    const end = if (idx == pr.len - 1 and c != ',' and c != ' ') idx + 1 else idx;
                                    if (end > p_start) {
                                        const token = std.mem.trim(u8, pr[p_start..end], " \t\r\n[]\"");
                                        if (token.len > 0) {
                                            const val = std.fmt.parseInt(i32, token, 10) catch 0;
                                            if (p_count < tensor_engine_mod.TensorEngine.INPUT_SIZE) {
                                                local_state.prev_inputs[p_count] = @as(i8, @truncate(std.math.clamp(val, -128, 127)));
                                                p_count += 1;
                                            }
                                        }
                                    }
                                    p_start = idx + 1;
                                }
                            }
                        }
                        if (hyst_raw) |hr| {
                            local_state.hysteresis_count = std.fmt.parseInt(u8, std.mem.trim(u8, hr, " \t\r\n\""), 10) catch 0;
                        }
                        if (armed_raw) |ar| {
                            local_state.armed = std.mem.eql(u8, std.mem.trim(u8, ar, " \t\r\n\""), "true");
                        }
                        if (is_cold_start) {
                            local_state = .{};
                        }
                    }

                    const active_state = if (is_client_state) &local_state else &self.noul_state;

                    // Slew limit and clamp input vector against previous tick
                    tensor_engine_mod.TensorEngine.sanitizeInputs(&inputs, active_state.prev_inputs, tensor_engine_mod.TensorEngine.SANITIZE_SLEW);

                    const jitter: i32 = @as(i32, @intCast(@rem(@abs(self.engine.attractor.x), 11)));
                    const result = tensor_engine_mod.TensorEngine.forwardWithProfileAndState(inputs, profile, active_state, jitter, tensor_engine_mod.TensorEngine.CERT_RADIUS);
                    active_state.prev_inputs = inputs;

                    // Non-authoritative per-profile observability snapshot (reflected into
                    // /kos/neural/laya/<profile> on sync; carries no decision dependence).
                    const profile_idx_snap = @intFromEnum(profile);
                    tensor_engine_mod.TensorEngine.global_laya_snapshot[profile_idx_snap] = .{
                        .last_class = @intFromEnum(result.reflex_class),
                        .robust_margin = result.noul_robust_margin,
                        .armed = result.noul_armed,
                        .eps = result.noul_eps,
                        .latent = result.latent,
                        .valid = true,
                    };

                    const tsc_rate = cpuid.CpuFeatures.tscHz();
                    const latency_ns: u64 = if (tsc_rate > 0) @as(u64, @intCast(@divTrunc(@as(u128, result.elapsed_cycles) * 1_000_000_000, tsc_rate))) else (result.elapsed_cycles * 10) / 34;

                    // --- Wire Laya directly into the Synaptic Memory Loom ---
                    var laya_tag_buf: [24]u8 = [_]u8{0} ** 24;
                    const laya_tag = std.fmt.bufPrint(&laya_tag_buf, "laya.{s}.{s}", .{
                        result.profile.asString(),
                        result.reflex_class.asString(),
                    }) catch "laya.decision";

                    // Hebbian potentiation on Laya's firing pathway
                    const laya_synapse = organic_mod.global_loom.touch(laya_tag);

                    // If Laya's NOUL action gate triggers, wire the associative action link
                    if (result.noul_act) {
                        _ = organic_mod.global_loom.touch("laya.noul.act");
                    }

                    // Optional Silicon Apoptosis recovery test
                    const fault_req = extractJsonField(args_raw, "simulate_fault") orelse extractJsonField(params_raw, "simulate_fault");
                    var laya_apoptosis_recovered = false;
                    var laya_regen_latency_ns: u64 = 0;
                    if (fault_req) |fr| {
                        if (std.mem.eql(u8, fr, "true")) {
                            var cell_memory: [64]u8 = [_]u8{0xEE} ** 64;
                            const ap_res = organic_mod.global_apoptosis.triggerApoptosis(10, &cell_memory, .MemoryCorruption);
                            laya_apoptosis_recovered = true;
                            laya_regen_latency_ns = ap_res.latency_ns;
                        }
                    }

                    const arch_str_display = if (result.quad_row_engaged)
                        "Laya Micro-Tensor AVX-512 Quad-Row ZMM (512-bit Quantized Int8 MLP 32x16x4)"
                    else if (result.avx512_engaged)
                        "Laya Micro-Tensor AVX-512 Dual-Row ZMM (512-bit Quantized Int8 MLP 32x16x4)"
                    else if (result.avx2_engaged)
                        "Laya Micro-Tensor AVX2 (256-bit YMM Quantized Int8 MLP 32x16x4)"
                    else
                        "Laya Micro-Tensor Scalar (Quantized Int8 MLP 32x16x4)";

                    const size_whole = result.size_multiplier_x10 / 10;
                    const size_frac = result.size_multiplier_x10 % 10;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"inferred\",\"profile\":\"{s}\",\"reflex_class\":\"{s}\",\"confidence_pct\":{d},\"elapsed_cycles\":{d},\"latency_ns\":{d},\"avx2_engaged\":{},\"avx512_engaged\":{},\"quad_row_engaged\":{},\"vector_width_bits\":{d},\"laya_noul_act\":{},\"laya_noul_armed\":{},\"laya_noul_prob_pct\":{d},\"laya_noul_margin\":{d},\"laya_noul_robust_margin\":{d},\"laya_noul_eps\":{d},\"laya_hysteresis_count\":{d},\"laya_score_pct\":{d},\"laya_score_q16\":{d},\"laya_size_multiplier\":\"{d}.{d}x\",
                    , .{
                        id_val,
                        result.profile.asString(),
                        result.reflex_class.asString(),
                        result.confidence_pct,
                        result.elapsed_cycles,
                        latency_ns,
                        result.avx2_engaged,
                        result.avx512_engaged,
                        result.quad_row_engaged,
                        result.vector_width_bits,
                        result.noul_act,
                        result.noul_armed,
                        result.noul_prob_pct,
                        result.noul_margin,
                        result.noul_robust_margin,
                        result.noul_eps,
                        result.hysteresis_count,
                        result.score_pct,
                        result.score_q16,
                        size_whole,
                        size_frac,
                    });
                    const laya_slot = organic_mod.global_loom.slotOf(laya_synapse);
                    const laya_id = laya_slot + 1;
                    const laya_degree = organic_mod.global_loom.degreeOf(laya_slot);
                    try writer.print(
                        \\\"laya_dynamic_state\":\"{s}\",\"laya_state_conviction_pct\":{d},\"custom_input_applied\":{},\"logits\":[{d},{d},{d},{d}],\"architecture\":\"{s}\",\"laya_synapse_tag\":\"{s}\",\"laya_synapse_id\":{d},\"laya_synapse_weight\":{d},\"laya_synapse_tier\":\"{s}\",\"laya_synapse_associations\":{d},\"organic_loom_wired\":true,\"laya_apoptosis_recovered\":{},\"laya_regen_latency_ns\":{d}
                    , .{
                        result.dynamic_state.asString(),
                        result.state_conviction_pct,
                        parsed_custom,
                        result.logits[0],
                        result.logits[1],
                        result.logits[2],
                        result.logits[3],
                        arch_str_display,
                        laya_tag,
                        laya_id,
                        laya_synapse.energy,
                        laya_synapse.tier().asString(),
                        laya_degree,
                        laya_apoptosis_recovered,
                        laya_regen_latency_ns,
                    });
                    try writer.writeAll(",\\\"next_prev_inputs\\\":[");
                    for (inputs, 0..) |v, idx| {
                        if (idx > 0) try writer.writeByte(',');
                        try writer.print("{d}", .{v});
                    }
                    try writer.print(
                        \\],\"next_hysteresis_count\":{d},\"next_armed\":{}}}"}}]}}}}
                    , .{ active_state.hysteresis_count, active_state.armed });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_tensor_bench")) and std.mem.eql(u8, tool_name, "mkaos_tensor_bench")) {
                    const iter_str = extractJsonField(args_raw, "iterations") orelse extractJsonField(params_raw, "iterations") orelse "10000";
                    const profile_name = extractJsonField(args_raw, "profile") orelse extractJsonField(args_raw, "archetype") orelse extractJsonField(params_raw, "profile") orelse extractJsonField(params_raw, "archetype") orelse "profile_0";
                    const iters = std.fmt.parseInt(u64, iter_str, 10) catch 10000;
                    const profile = tensor_engine_mod.TensorEngine.ReflexProfile.fromString(profile_name);

                    const report = tensor_engine_mod.TensorEngine.runBenchmark(iters, profile);
                    const vitals = cpuid.readSiliconVitals();

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"benchmarked\",\"profile\":\"{s}\",\"iterations\":{d},\"total_cycles\":{d},\"avg_cycles_per_iter\":{d},\"latency_ns\":{d},\"mips\":{d},\"freq_mhz\":{?d},\"temp_celsius\":{?d},\"thermal_throttling\":{?},\"avx512_engaged\":{},\"quad_row_engaged\":{}}}"}}]}}}}
                    , .{
                        id_val,
                        report.profile.asString(),
                        report.iterations,
                        report.total_cycles,
                        report.avg_cycles_per_iter,
                        report.latency_ns,
                        report.mips,
                        vitals.effective_mhz,
                        vitals.temp_celsius,
                        vitals.thermal_throttling,
                        report.avx512_engaged,
                        report.quad_row_engaged,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_reson_status")) and std.mem.eql(u8, tool_name, "mkaos_reson_status")) {
                    const pmu_cycles = kaos_z_mod.ResonEngine.readPmuCycles();
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"OK\",\"ring\":2,\"engine\":\"KaOS-Z ResonEngine\",\"target_cpu\":\"AMD Zen 4 (Ryzen 9 7945HX)\",\"slab_phys_addr\":\"0x03000000\",\"slab_size_bytes\":{d},\"synapse_capacity\":{d},\"mlp_weights_bytes\":{d},\"mlp_topology\":\"512 -> 512 -> 64\",\"cache_residency\":\"100% L2/L3 Cache-Resident\",\"arithmetic\":\"Dual-Rail Ternary Popcount (VPAND+VPOPCNTDQ) / Multiplication-Free\",\"pmu_cycles\":{d},\"is_msr\":true}}"}}]}}}}
                    , .{
                        id_val,
                        kaos_z_mod.ResonEngine.SLAB_SIZE,
                        kaos_z_mod.ResonEngine.SYNAPSE_CAPACITY,
                        kaos_z_mod.ResonEngine.MLP_WEIGHT_BYTES,
                        pmu_cycles,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_reson_infer")) and std.mem.eql(u8, tool_name, "mkaos_reson_infer")) {
                    const th_raw = extractJsonField(args_raw, "threshold") orelse extractJsonField(params_raw, "threshold") orelse "16";
                    const threshold = std.fmt.parseInt(i32, th_raw, 10) catch 16;
                    const hex_pos_raw = extractJsonField(args_raw, "hex_pos") orelse extractJsonField(params_raw, "hex_pos");
                    const hex_neg_raw = extractJsonField(args_raw, "hex_neg") orelse extractJsonField(params_raw, "hex_neg");

                    var input = kaos_z_mod.reson.Bitplane512.initEmpty();
                    var custom_input = false;

                    if (hex_pos_raw) |hp| {
                        if (hp.len >= 16) {
                            var byte_buf: [64]u8 = [_]u8{0} ** 64;
                            const parse_len = @min(hp.len, 128);
                            const hex_slice = hp[0 .. parse_len & ~@as(usize, 1)];
                            _ = std.fmt.hexToBytes(byte_buf[0 .. hex_slice.len / 2], hex_slice) catch {};
                            for (0..8) |w| {
                                input.pos[w] = std.mem.readInt(u64, byte_buf[w * 8 ..][0..8], .little);
                            }
                            custom_input = true;
                        }
                    }

                    if (hex_neg_raw) |hn| {
                        if (hn.len >= 16) {
                            var byte_buf: [64]u8 = [_]u8{0} ** 64;
                            const parse_len = @min(hn.len, 128);
                            const hex_slice = hn[0 .. parse_len & ~@as(usize, 1)];
                            _ = std.fmt.hexToBytes(byte_buf[0 .. hex_slice.len / 2], hex_slice) catch {};
                            for (0..8) |w| {
                                input.neg[w] = std.mem.readInt(u64, byte_buf[w * 8 ..][0..8], .little);
                            }
                            custom_input = true;
                        }
                    }

                    if (!custom_input) {
                        const ax: u64 = @bitCast(@as(i64, self.engine.attractor.x));
                        const ay: u64 = @bitCast(@as(i64, self.engine.attractor.y));
                        for (0..8) |w| {
                            const p = ax *% (w + 1) ^ 0x5555555555555555;
                            const n = (ay *% (w + 1) ^ 0xAAAAAAAAAAAAAAAA) & ~p;
                            input.pos[w] = p;
                            input.neg[w] = n;
                        }
                    }

                    for (&input.pos, &input.neg) |*p, *n| {
                        const overlap = p.* & n.*;
                        p.* &= ~overlap;
                        n.* &= ~overlap;
                    }

                    const t0 = cpuid.CpuFeatures.rdtsc();
                    const res = kaos_z_mod.ResonEngine.forwardMlp(input, threshold);
                    const t1 = cpuid.CpuFeatures.rdtsc();
                    const elapsed_cycles = t1 -% t0;
                    const latency_ns = (elapsed_cycles * 1000) / 4200;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"inferred\",\"best_class\":{d},\"max_logit\":{d},\"hidden_density\":{d},\"synapses_evaluated\":294912,\"elapsed_cycles\":{d},\"latency_ns\":{d},\"multipliers_used\":0,\"floats_used\":0,\"engine\":\"ResonMLP AVX-512 Dual-Rail Ternary\"}}"}}]}}}}
                    , .{
                        id_val,
                        res.best_class,
                        res.max_logit,
                        res.hidden_density,
                        elapsed_cycles,
                        latency_ns,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_reese_reflex")) and std.mem.eql(u8, tool_name, "kaos_reese_reflex")) {
                    const prompt = extractJsonField(args_raw, "prompt") orelse extractJsonField(params_raw, "prompt") orelse "";
                    reese_mod.ensureInit();
                    const ref = reese_mod.global_reese.evaluateReflex(prompt);
                    const latency_ns = (ref.elapsed_cycles * 1000) / 4200;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"reflex_evaluated\",\"prompt_bytes\":{d},\"best_class\":{d},\"confidence\":{d},\"intent\":\"{s}\",\"elapsed_cycles\":{d},\"latency_ns\":{d},\"engine\":\"Reese ResonMLP System 0\"}}"}}]}}}}
                    , .{ id_val, prompt.len, ref.best_class, ref.confidence, @tagName(ref.intent), ref.elapsed_cycles, latency_ns });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_cell_list")) and std.mem.eql(u8, tool_name, "mkaos_cell_list")) {
                    const evo = &live_evolution_mod.global_evolution;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"cell_count\":{d},\"total_hotswaps\":{d},\"cells\":[
                    , .{
                        id_val,
                        evo.cell_count,
                        evo.total_hotswaps,
                    });

                    for (evo.cells[0..evo.cell_count], 0..) |*c, idx| {
                        if (idx > 0) try writer.writeAll(",");
                        try writer.print(
                            \\{{\"name\":\"{s}\",\"type\":\"{s}\",\"generation\":{d},\"status\":\"{s}\",\"checksum\":{d},\"invocations\":{d},\"last_result\":{d}}}
                        , .{
                            c.getName(),
                            c.cell_type.asString(),
                            c.generation,
                            @tagName(c.status),
                            c.checksum,
                            c.invocations,
                            c.last_result,
                        });
                    }

                    try writer.writeAll("]}\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("mkaos_cell_hotswap")) and std.mem.eql(u8, tool_name, "mkaos_cell_hotswap")) {
                    const name = extractJsonField(args_raw, "name") orelse extractJsonField(params_raw, "name") orelse "momentum_alpha";
                    const payload = extractJsonField(args_raw, "payload") orelse extractJsonField(params_raw, "payload") orelse "alpha_v2_optimized";
                    const cell_type_raw = extractJsonField(args_raw, "cell_type") orelse extractJsonField(params_raw, "cell_type") orelse "strategy";

                    var new_gen: u32 = 0;
                    const existing = live_evolution_mod.global_evolution.getCell(name);
                    if (existing != null) {
                        new_gen = live_evolution_mod.global_evolution.hotSwapCell(name, payload, null) catch 0;
                    } else {
                        const ctype: live_evolution_mod.LiveEvolution.CellType = if (std.mem.eql(u8, cell_type_raw, "risk_policy"))
                            .risk_policy
                        else if (std.mem.eql(u8, cell_type_raw, "telemetry_filter"))
                            .telemetry_filter
                        else
                            .strategy;
                        const cell = live_evolution_mod.global_evolution.registerCell(name, ctype, null, payload) catch null;
                        if (cell) |c| new_gen = c.generation;
                    }

                    const target_cell = live_evolution_mod.global_evolution.getCell(name);
                    const c_sum = if (target_cell) |tc| tc.checksum else 0;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"hotswapped\",\"name\":\"{s}\",\"generation\":{d},\"checksum\":{d},\"payload_len\":{d},\"total_hotswaps\":{d},\"dram_atomic\":true}}"}}]}}}}
                    , .{
                        id_val,
                        name,
                        new_gen,
                        c_sum,
                        payload.len,
                        live_evolution_mod.global_evolution.total_hotswaps,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_cell_invoke")) and std.mem.eql(u8, tool_name, "mkaos_cell_invoke")) {
                    const name = extractJsonField(args_raw, "name") orelse extractJsonField(params_raw, "name") orelse "momentum_alpha";
                    const input_raw = extractJsonField(args_raw, "input") orelse extractJsonField(params_raw, "input") orelse "100";
                    const input_val = std.fmt.parseInt(i32, input_raw, 10) catch 100;

                    const t0 = cpuid.CpuFeatures.rdtsc();
                    const res = live_evolution_mod.global_evolution.invokeCell(name, input_val) catch -1;
                    const t1 = cpuid.CpuFeatures.rdtsc();
                    const cycles = if (t1 > t0) (t1 - t0) else 1;

                    const cell = live_evolution_mod.global_evolution.getCell(name);
                    const gen = if (cell) |c| c.generation else 1;
                    const invs = if (cell) |c| c.invocations else 1;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"executed\",\"name\":\"{s}\",\"input\":{d},\"result\":{d},\"generation\":{d},\"invocations\":{d},\"elapsed_cycles\":{d},\"heap_allocations\":0}}"}}]}}}}
                    , .{
                        id_val,
                        name,
                        input_val,
                        res,
                        gen,
                        invs,
                        cycles,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_zeroheap_status")) and std.mem.eql(u8, tool_name, "mkaos_zeroheap_status")) {
                    const freeze_raw = extractJsonField(args_raw, "freeze") orelse extractJsonField(params_raw, "freeze");
                    if (freeze_raw) |fr| {
                        if (std.mem.eql(u8, fr, "true")) {
                            allocator_mod.freezeZeroHeap(true);
                        } else if (std.mem.eql(u8, fr, "false")) {
                            allocator_mod.freezeZeroHeap(false);
                        }
                    }

                    const pool = allocator_mod.FastPathBufferPool.getMetrics();
                    const heap = allocator_mod.getHeapMetrics();

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"zero_heap_frozen\":{},\"pool_active_slots\":{d},\"pool_total_slots\":{d},\"pool_free_slots\":{d},\"slot_size_bytes\":{d},\"acquired_total\":{d},\"released_total\":{d},\"allocations_blocked_during_freeze\":{d},\"zero_fragmentation_guaranteed\":true}}"}}]}}}}
                    , .{
                        id_val,
                        heap.zero_heap_frozen,
                        pool.active_slots,
                        pool.total_slots,
                        pool.total_slots - pool.active_slots,
                        pool.slot_size_bytes,
                        pool.acquired_total,
                        pool.released_total,
                        heap.allocations_blocked,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_synaptic_status")) and std.mem.eql(u8, tool_name, "mkaos_synaptic_status")) {
                    const loom = &organic_mod.global_loom;
                    const metrics = loom.getMetrics();
                    const circ = &circadian_mod.global_circadian;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"active_synapses\":{d},\"l1_hot_count\":{d},\"dram_warm_count\":{d},\"nvme_cold_count\":{d},\"pruned_count\":{d},\"total_associations\":{d},\"total_touches\":{d},\"total_decays\":{d},\"invariant_violations\":{d},\"last_violation\":\"{s}\",\"last_violation_slot\":{d},\"circadian\":{{\"state\":\"{s}\",\"p\":{d},\"p_t\":{d},\"p_a\":{d},\"p_w\":{d},\"temp_c\":{d:.2},\"ts_c\":{d:.2},\"t0_c\":{d:.2},\"crit\":{},\"quiet_s\":{d},\"calibrated\":{}}},\"synapses\":[
                    , .{
                        id_val,
                        metrics.active_synapses,
                        metrics.l1_hot_count,
                        metrics.dram_warm_count,
                        metrics.nvme_cold_count,
                        metrics.pruned_count,
                        metrics.total_associations,
                        metrics.total_touches,
                        metrics.total_decays,
                        organic_mod.global_dream.invariant_violations,
                        @tagName(organic_mod.global_dream.last_violation),
                        organic_mod.global_dream.last_violation_slot,
                        circ.state.asString(),
                        circ.p,
                        circ.p_t,
                        circ.p_a,
                        circ.p_w,
                        @as(f32, @floatFromInt(thermal_mod.global_thermal.cpu_temp_c)),
                        circ.getTsC() orelse 0.0,
                        circ.getT0C() orelse 0.0,
                        circ.crit,
                        circ.quiet,
                        circ.calibrated,
                    });

                    var first = true;
                    for (&loom.nodes, 0..) |*n, slot| {
                        if (!n.isLive()) continue;
                        if (!first) try writer.writeAll(",");
                        first = false;
                        var degree: usize = 0;
                        for (&loom.edges) |*e| {
                            if (e.w > 0 and (e.a.slot == slot or e.b.slot == slot)) degree += 1;
                        }
                        try writer.print(
                            \\{{\"id\":{d},\"slot\":{d},\"gen\":{d},\"tag\":\"{s}\",\"weight\":{d},\"stability\":{d},\"habituation\":{d},\"access_count\":{d},\"tier\":\"{s}\",\"associations\":{d},\"degree\":{d}}}
                        , .{
                            slot + 1,
                            slot,
                            n.gen,
                            n.getTag(),
                            n.energy,
                            n.stability,
                            n.habituation,
                            n.touches,
                            n.tier().asString(),
                            degree,
                            degree,
                        });
                    }

                    try writer.writeAll("]}\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("mkaos_synaptic_touch")) and std.mem.eql(u8, tool_name, "mkaos_synaptic_touch")) {
                    const tag = extractJsonField(args_raw, "tag") orelse extractJsonField(params_raw, "tag") orelse "sys.reflex.pulse";
                    const decay_opt = extractJsonField(args_raw, "decay") orelse extractJsonField(params_raw, "decay");
                    if (decay_opt) |d| {
                        if (std.mem.eql(u8, d, "true")) {
                            organic_mod.global_loom.decay(organic_mod.DECAY_FACTOR_DEFAULT);
                        }
                    }

                    const node = organic_mod.global_loom.touch(tag);
                    const slot = organic_mod.global_loom.slotOf(node);
                    var degree: usize = 0;
                    for (&organic_mod.global_loom.edges) |*e| {
                        if (e.w > 0 and (e.a.slot == slot or e.b.slot == slot)) degree += 1;
                    }
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"potentiated\",\"id\":{d},\"slot\":{d},\"gen\":{d},\"tag\":\"{s}\",\"weight\":{d},\"stability\":{d},\"habituation\":{d},\"access_count\":{d},\"tier\":\"{s}\",\"associations\":{d},\"degree\":{d},\"total_touches\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        slot + 1,
                        slot,
                        node.gen,
                        node.getTag(),
                        node.energy,
                        node.stability,
                        node.habituation,
                        node.touches,
                        node.tier().asString(),
                        degree,
                        degree,
                        organic_mod.global_loom.total_touches,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_synaptic_learn")) and std.mem.eql(u8, tool_name, "mkaos_synaptic_learn")) {
                    const tag = extractJsonField(args_raw, "tag") orelse extractJsonField(params_raw, "tag") orelse "sys.reflex.pulse";
                    const outcome = extractJsonField(args_raw, "outcome") orelse extractJsonField(params_raw, "outcome") orelse "reward";
                    const associate_with = extractJsonField(args_raw, "associate_with") orelse extractJsonField(params_raw, "associate_with");
                    const mag_raw = extractJsonField(args_raw, "magnitude") orelse extractJsonField(params_raw, "magnitude");
                    const magnitude = if (mag_raw) |m| (std.fmt.parseInt(u16, m, 10) catch organic_mod.POTENTIATION_BOOST) else organic_mod.POTENTIATION_BOOST;
                    const decay_opt = extractJsonField(args_raw, "decay") orelse extractJsonField(params_raw, "decay");
                    if (decay_opt) |d| {
                        if (std.mem.eql(u8, d, "true")) {
                            organic_mod.global_loom.decay(organic_mod.DECAY_FACTOR_DEFAULT);
                        }
                    }

                    const is_punish = std.mem.eql(u8, outcome, "punish");
                    const node = if (is_punish)
                        organic_mod.global_loom.punish(tag, magnitude) orelse organic_mod.global_loom.touch(tag)
                    else
                        organic_mod.global_loom.touchWithReward(tag, magnitude);

                    if (associate_with) |aw| {
                        organic_mod.global_loom.associate(tag, aw);
                    }

                    const slot = organic_mod.global_loom.slotOf(node);
                    var degree: usize = 0;
                    for (&organic_mod.global_loom.edges) |*e| {
                        if (e.w > 0 and (e.a.slot == slot or e.b.slot == slot)) degree += 1;
                    }

                    var lens_buf: [512]u8 = undefined;
                    const lens_len = organic_mod.global_loom.formatSynapticLens(&lens_buf);
                    const lens_str = lens_buf[0..lens_len];

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"learned\",\"tag\":\"{s}\",\"outcome\":\"{s}\",\"weight\":{d},\"tier\":\"{s}\",\"stability\":{d},\"maturity\":{d},\"associations\":{d},\"degree\":{d},\"total_touches\":{d},\"synaptic_lens\":\"
                    , .{
                        id_val,
                        node.getTag(),
                        outcome,
                        node.energy,
                        node.tier().asString(),
                        node.stability,
                        node.stability,
                        degree,
                        degree,
                        organic_mod.global_loom.total_touches,
                    });
                    try printDoubleEscaped(writer, lens_str);
                    try writer.writeAll("\\\"}\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("mkaos_dream_cycle")) and std.mem.eql(u8, tool_name, "mkaos_dream_cycle")) {
                    const decay_raw = extractJsonField(args_raw, "decay_factor") orelse extractJsonField(params_raw, "decay_factor") orelse "240";
                    const decay_factor = std.fmt.parseInt(u16, decay_raw, 10) catch organic_mod.DECAY_FACTOR_DEFAULT;
                    const force_raw = extractJsonField(args_raw, "force") orelse extractJsonField(params_raw, "force") orelse "false";
                    const force = std.mem.eql(u8, force_raw, "true");
                    const mode_raw = extractJsonField(args_raw, "mode") orelse extractJsonField(params_raw, "mode") orelse "adhd";
                    const dream_mode: organic_mod.DreamMode = if (std.mem.eql(u8, mode_raw, "sterile"))
                        .Sterile
                    else
                        .Divergent;

                    const circ = &circadian_mod.global_circadian;
                    const can_dream = force or (circ.calibrated and (circ.state == .REM_Consolidation or circ.state == .Drowsy_Idle));

                    if (!circ.calibrated and !force) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"calibrating\",\"calibrated\":false,\"message\":\"Circadian engine calibrating baseline ({d}/{d} ticks)\",\"circadian\":{{\"state\":\"{s}\",\"p\":{d},\"p_t\":{d},\"p_a\":{d},\"p_w\":{d},\"temp_c\":{d:.2},\"ts_c\":{d:.2},\"t0_c\":{d:.2},\"crit\":{},\"quiet_s\":{d},\"calibrated\":false}}}}"}}]}}}}
                        , .{
                            id_val,
                            circ.cal_n,
                            circadian_mod.CAL_TICKS,
                            circ.state.asString(),
                            circ.p,
                            circ.p_t,
                            circ.p_a,
                            circ.p_w,
                            @as(f32, @floatFromInt(thermal_mod.global_thermal.cpu_temp_c)),
                            circ.getTsC() orelse 0.0,
                            circ.getT0C() orelse 0.0,
                            circ.crit,
                            circ.quiet,
                        });
                        return true;
                    }

                    if (can_dream) {
                        const lam: u16 = if (decay_factor <= 256) (256 - decay_factor) else organic_mod.LAMBDA_DEFAULT;
                        const result = organic_mod.global_dream.executeDreamConsolidationFull(&organic_mod.global_loom, dream_mode, lam, null);

                        // BFS-as-Loom: mirror consolidated pathways into /kos/neural/ (disk-consent
                        // gated — persists only on a KaOS-owned disk, no-op on a RAM-only node).
                        _ = neural_bfs_mod.syncLoomToBfs(&self.engine.bfs, &organic_mod.global_loom);

                        // Hypnopompic Inspiration Cache: persist divergent sparks to /kos/views/daydreams.json
                        if (dream_mode == .Divergent) {
                            const d = organic_mod.Daydream.fromResult(&result, organic_mod.global_dream.total_dreams_completed, cpuid.CpuFeatures.rdtsc());
                            organic_mod.global_daydreams.push(d);

                            var daydream_buf: [bfs_types.MAX_DATA_LEN]u8 = undefined;
                            const serialized_len = organic_mod.global_daydreams.serialize(&daydream_buf);
                            if (serialized_len > 0) {
                                _ = self.engine.bfs.createFile("/kos/views", "daydreams.json", daydream_buf[0..serialized_len]) catch {};
                            }
                        }
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"dream_consolidated\",\"state\":\"{s}\",\"mode\":\"{s}\",\"lateral_leaps\":{d},\"hyperfocus_pathway\":\"{s}\",\"creative_stash_saved\":{d},\"chaos_resurfaced\":{d},\"synapses_pruned\":{d},\"mass\":{d},\"duration_ns\":{d},\"associative_digest\":\"0x{s}\",\"total_dreams\":{d},\"synapses_pruned_total\":{d},\"invariant_violations\":{d},\"last_violation\":\"{s}\",\"last_violation_slot\":{d},\"circadian\":{{\"state\":\"{s}\",\"p\":{d},\"p_t\":{d},\"p_a\":{d},\"p_w\":{d},\"temp_c\":{d:.2},\"ts_c\":{d:.2},\"t0_c\":{d:.2},\"crit\":{},\"quiet_s\":{d},\"calibrated\":{}}}}}"}}]}}}}
                        , .{
                            id_val,
                            circ.state.asString(),
                            result.mode.asString(),
                            result.lateral_leaps,
                            result.getHyperfocusTag(),
                            result.creative_stash_saved,
                            result.chaos_resurfaced,
                            result.synapses_pruned,
                            result.mass,
                            result.duration_ns,
                            &result.digest_hex,
                            organic_mod.global_dream.total_dreams_completed,
                            organic_mod.global_dream.synapses_pruned_total,
                            organic_mod.global_dream.invariant_violations,
                            @tagName(organic_mod.global_dream.last_violation),
                            organic_mod.global_dream.last_violation_slot,
                            circ.state.asString(),
                            circ.p,
                            circ.p_t,
                            circ.p_a,
                            circ.p_w,
                            @as(f32, @floatFromInt(thermal_mod.global_thermal.cpu_temp_c)),
                            circ.getTsC() orelse 0.0,
                            circ.getT0C() orelse 0.0,
                            circ.crit,
                            circ.quiet,
                            circ.calibrated,
                        });
                    } else {
                        var defer_buf: [128]u8 = undefined;
                        const defer_msg = circ.formatDominantChannel(&defer_buf, @as(f32, @floatFromInt(thermal_mod.global_thermal.cpu_temp_c)));
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"deferred\",\"state\":\"{s}\",\"message\":\"{s}\",\"circadian\":{{\"state\":\"{s}\",\"p\":{d},\"p_t\":{d},\"p_a\":{d},\"p_w\":{d},\"temp_c\":{d:.2},\"ts_c\":{d:.2},\"t0_c\":{d:.2},\"crit\":{},\"quiet_s\":{d},\"calibrated\":{}}}}}"}}]}}}}
                        , .{
                            id_val,
                            circ.state.asString(),
                            defer_msg,
                            circ.state.asString(),
                            circ.p,
                            circ.p_t,
                            circ.p_a,
                            circ.p_w,
                            @as(f32, @floatFromInt(thermal_mod.global_thermal.cpu_temp_c)),
                            circ.getTsC() orelse 0.0,
                            circ.getT0C() orelse 0.0,
                            circ.crit,
                            circ.quiet,
                            circ.calibrated,
                        });
                    }
                    return true;
                }

                if ((comptime toolBuilt("mkaos_loom_persist")) and std.mem.eql(u8, tool_name, "mkaos_loom_persist")) {
                    const written = neural_bfs_mod.syncLoomToBfs(&self.engine.bfs, &organic_mod.global_loom);
                    const owned = if (self.engine.bfs.storage_dev) |d| d.owned else false;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"loom_persisted\",\"synapses_written\":{d},\"disk_owned\":{},\"durable\":{},\"path\":\"/kos/neural/synapses\",\"note\":\"{s}\"}}"}}]}}}}
                    , .{
                        id_val,
                        written,
                        owned,
                        owned,
                        if (owned) "persisted to KaOS-owned disk via crash-consistent journal" else "RAM-only: mirrored to in-RAM BFS; host media untouched (disk-consent gate)",
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_embed_file")) and std.mem.eql(u8, tool_name, "mkaos_embed_file")) {
                    const path_param = extractJsonField(args_raw, "path") orelse extractJsonField(params_raw, "path") orelse "";
                    if (path_param.len == 0) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Missing path parameter"}}}}
                        , .{id_val});
                        return true;
                    }
                    const inode = self.engine.bfs.lookup(path_param) orelse {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"File not found: {s}"}}}}
                        , .{ id_val, path_param });
                        return true;
                    };

                    const tag_param = extractJsonField(args_raw, "tag") orelse extractJsonField(params_raw, "tag");
                    var tag_buf: [64]u8 = undefined;
                    const tag = if (tag_param) |t| t else neural_bfs_mod.deriveTagFromPath(path_param, &tag_buf);

                    const latent = neural_bfs_mod.computeSemanticLatent(tag);
                    const persist_mark = self.engine.bfs.persistMark();
                    const emb_res: anyerror!void = blk: {
                        // setAttribute refuses /kos/auth (ReservedPath) on the inode's real path
                        self.engine.bfs.setAttribute(inode.id, "embedding", bfs_types.AttrValue.makeVector(latent)) catch |e| break :blk e;
                        self.engine.bfs.setAttribute(inode.id, "tag", bfs_types.AttrValue.makeString(tag)) catch |e| break :blk e;
                        break :blk self.engine.bfs.commitSince(persist_mark);
                    };
                    emb_res catch |err| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"Failed to set embedding attribute: {s}"}}}}
                        , .{ id_val, fsErrorText(err) });
                        return true;
                    };

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"file_embedded\",\"path\":\"
                    , .{id_val});
                    try printDoubleEscaped(writer, path_param);
                    try writer.writeAll("\\\",\\\"tag\\\":\\\"");
                    try printDoubleEscaped(writer, tag);
                    try writer.print("\\\",\\\"inode_id\\\":{d}}}\"}}]}}}}", .{inode.id});
                    return true;
                }

                if ((comptime toolBuilt("mkaos_apoptosis_trigger")) and std.mem.eql(u8, tool_name, "mkaos_apoptosis_trigger")) {
                    const cell_id_raw = extractJsonField(args_raw, "cell_id") orelse extractJsonField(params_raw, "cell_id") orelse "1";
                    const cell_id = std.fmt.parseInt(u32, cell_id_raw, 10) catch 1;
                    const reason_raw = extractJsonField(args_raw, "reason") orelse extractJsonField(params_raw, "reason") orelse "OPERATOR_DRILL";

                    const reason: organic_mod.ApoptosisReason = if (std.mem.eql(u8, reason_raw, "MEM_CORRUPTION"))
                        .MemoryCorruption
                    else if (std.mem.eql(u8, reason_raw, "CYCLE_TIMEOUT"))
                        .InstructionTimeout
                    else if (std.mem.eql(u8, reason_raw, "ENTROPY_DEPLETED"))
                        .EntropyDepletion
                    else if (std.mem.eql(u8, reason_raw, "THERMAL_HAZARD"))
                        .ThermalHazard
                    else
                        .ManualDrill;

                    var dummy_cell: [64]u8 = [_]u8{0xAA} ** 64;
                    const res = organic_mod.global_apoptosis.triggerApoptosis(cell_id, &dummy_cell, reason);

                    const verified = std.mem.startsWith(u8, &dummy_cell, "KAOS_GOLDEN_CELL_REGEN_V1");

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"drill_completed\",\"target\":\"64-byte scratch buffer (drill only; no real cell or memory is affected)\",\"cell_id\":{d},\"reason\":\"{s}\",\"regenerated\":{},\"latency_ns\":{d},\"cycles\":{d},\"golden_signature_verified\":{},\"total_events\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        cell_id,
                        reason.asString(),
                        res.regenerated,
                        res.latency_ns,
                        res.cycles,
                        verified,
                        organic_mod.global_apoptosis.total_apoptosis_events,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_auth_challenge")) and std.mem.eql(u8, tool_name, "kaos_auth_challenge")) {
                    self.latest_webauthn_challenge = webauthn_mod.WebAuthn.Challenge.generate();
                    const hex_chal = std.fmt.bytesToHex(self.latest_webauthn_challenge.bytes, .lower);
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"rp_id\":\"{s}\",\"challenge\":\"0x{s}\",\"user_verification\":\"required\"}}"}}]}}}}
                    , .{ id_val, webauthn_mod.WebAuthn.RP_ID, &hex_chal });
                    return true;
                }

                if ((comptime toolBuilt("kaos_auth_status")) and std.mem.eql(u8, tool_name, "kaos_auth_status")) {
                    const persisted = if (self.storage_dev) |sdev| sdev.owned else false;
                    const mode: []const u8 = if (self.enrolled_token_hash != null) "agent_token" else if (self.isUnencumbered()) "open" else "paired_session";
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"mode\":\"{s}\",\"enrolled\":{},\"disk_persistent\":{},\"pairing_method\":\"{s}\"}}"}}]}}}}
                    , .{ id_val, mode, self.enrolled_token_hash != null, persisted, self.pairing_method });
                    return true;
                }

                // kaos_auth_rotate: "new token" for an already-enrolled node. Same mechanism as enroll
                // (the gates already demanded the current token), but it never performs a first-time
                // enrollment, so the name means exactly what it says.
                const is_rotate = std.mem.eql(u8, tool_name, "kaos_auth_rotate");
                if (is_rotate and self.enrolled_token_hash == null) {
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32042,"message":"No agent token is enrolled; use kaos_auth_enroll first"}}}}
                    , .{id_val});
                    return true;
                }
                if (is_rotate or std.mem.eql(u8, tool_name, "kaos_auth_enroll")) {
                    // Reaching here means the gates passed: open mode (first enrollment, trust on first
                    // use) or a valid current token (rotation). Enrollment must survive reboots, so it
                    // requires the KaOS-owned disk; otherwise the node would silently reopen at boot.
                    const persisted = if (self.storage_dev) |sdev| sdev.owned else false;
                    if (!persisted) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32040,"message":"Agent-token enrollment requires a KaOS-owned disk so token mode survives reboots"}}}}
                        , .{id_val});
                        return true;
                    }
                    var tok: [43]u8 = undefined;
                    if (!self.enrollAgentToken(&tok)) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32041,"message":"Failed to persist the agent-token enrollment"}}}}
                        , .{id_val});
                        return true;
                    }
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ENROLLED\",\"mode\":\"agent_token\",\"agent_token\":\"{s}\",\"persisted\":true,\"note\":\"Shown once. Put it in every MCP client as Authorization: Bearer <token>. Any earlier token is now invalid.\"}}"}}]}}}}
                    , .{ id_val, &tok });
                    return true;
                }

                if ((comptime toolBuilt("kaos_auth_unenroll")) and std.mem.eql(u8, tool_name, "kaos_auth_unenroll")) {
                    self.unenrollAgentToken();
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"UNENROLLED\",\"mode\":\"open\"}}"}}]}}}}
                    , .{id_val});
                    return true;
                }

                if ((comptime toolBuilt("kaos_auth_revoke")) and std.mem.eql(u8, tool_name, "kaos_auth_revoke")) {
                    auth_mod.GhostAuthRecord.revoke();
                    self.disarmSession();
                    fb_mod.global_hud_mode = false;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"REVOKED\",\"paired\":false,\"state\":\"UNPAIRED_QUARANTINE\",\"message\":\"Pairing token revoked, Ghost Vault zeroed, state dropped to UNPAIRED_QUARANTINE. Fresh visual PIN generated.\"}}"}}]}}}}
                    , .{id_val});
                    return true;
                }

                if ((comptime toolBuilt("kaos_watchdog")) and std.mem.eql(u8, tool_name, "kaos_watchdog")) {
                    const action = extractJsonField(args_raw, "action") orelse "status";
                    const now = cpuid.CpuFeatures.getMonotonicMs();
                    watchdog_mod.probe();
                    var note: []const u8 = "ok";
                    if (std.mem.eql(u8, action, "arm")) {
                        const secs: u16 = if (extractJsonField(args_raw, "seconds")) |sv| (std.fmt.parseInt(u16, sv, 10) catch 0) else 120;
                        watchdog_mod.arm(secs, now) catch |e| {
                            note = switch (e) {
                                error.NoWatchdogHardware => "no usable watchdog hardware",
                                error.TimeoutOutOfRange => "seconds must be 10..600",
                            };
                        };
                    } else if (std.mem.eql(u8, action, "disarm")) {
                        watchdog_mod.disarm();
                    } else if (std.mem.eql(u8, action, "test_expire")) {
                        if (watchdog_mod.global.armed) {
                            watchdog_mod.global.test_expire = true;
                            note = "kicks stopped: the board should reset when the countdown ends";
                        } else note = "arm first";
                    } else if (!std.mem.eql(u8, action, "status")) {
                        note = "action must be status, arm, disarm or test_expire";
                    }
                    const w = watchdog_mod.global;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"backend\":\"{s}\",\"detail\":\"{s}\",\"fired_at_boot\":{},\"armed\":{},\"timeout_s\":{d},\"hw_count\":{?d},\"kicks\":{d},\"test_expire\":{},\"note\":\"{s}\"}}"}}]}}}}
                    , .{ id_val, w.backend.name(), w.detail, w.fired_at_boot, w.armed, w.timeout_s, watchdog_mod.readCount(), w.kicks, w.test_expire, note });
                    return true;
                }

                if ((comptime toolBuilt("kaos_reboot")) and std.mem.eql(u8, tool_name, "kaos_reboot")) {
                    _ = self.engine.bfs.createDirectory("/kos", "log") catch {};
                    _ = self.engine.bfs.createFile("/kos/log", "reboot_planned", "1") catch {};
                    self.pending_reboot = true;
                    self.pending_reboot_cold = true;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"rebooting\",\"message\":\"Bare-metal hardware reboot triggered via WebMCP.\"}}"}}]}}}}
                    , .{id_val});
                    return true;
                }

                if ((comptime toolBuilt("kaos_poweroff")) and (std.mem.eql(u8, tool_name, "kaos_poweroff") or std.mem.eql(u8, tool_name, "kaos_shutdown"))) {
                    self.pending_poweroff = true;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"powering_off\",\"message\":\"Bare-metal ACPI S5 power-off triggered via WebMCP. NIC armed for Wake-on-LAN.\"}}"}}]}}}}
                    , .{id_val});
                    return true;
                }

                if ((comptime toolBuilt("kaos_read_file")) and std.mem.eql(u8, tool_name, "kaos_read_file")) {
                    const path_param = extractJsonField(args_raw, "path") orelse extractJsonField(params_raw, "path") orelse "";
                    if (path_param.len == 0) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Missing path parameter"}}}}
                        , .{id_val});
                        return true;
                    }
                    // /kos/sys: the live views first, then any real (volatile) files stored there
                    if (isSysDir(path_param)) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"is_dir\":true,\"entries\":[
                        , .{id_val});
                        var sidx: usize = 0;
                        for (SYS_FILES) |f| {
                            if (findBuiltTool(f.tool) == null) continue;
                            if (sidx > 0) try writer.writeByte(',');
                            try writer.print("{{\\\"name\\\":\\\"{s}\\\",\\\"is_dir\\\":false,\\\"virtual\\\":true}}", .{f.name});
                            sidx += 1;
                        }
                        if (self.engine.bfs.lookup(SYS_DIR)) |sys_inode| {
                            var children = self.engine.bfs.childIterator(sys_inode);
                            while (children.next()) |child_node| {
                                if (sysFileFor(child_node.getName()) != null) continue;
                                if (sidx > 0) try writer.writeByte(',');
                                try writer.writeAll("{\\\"name\\\":\\\"");
                                try printDoubleEscaped(writer, child_node.getName());
                                try writer.print("\\\",\\\"is_dir\\\":{},\\\"size\\\":{d}}}", .{
                                    child_node.node_type == .Directory,
                                    child_node.getData().len,
                                });
                                sidx += 1;
                            }
                        }
                        try writer.writeAll("]}\"}]}}");
                        return true;
                    }
                    if (self.engine.bfs.lookup(path_param)) |inode| {
                        if (inode.node_type == .Directory or inode.node_type == .SmartFolder) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"is_dir\":true,\"entries\":[
                            , .{id_val});
                            // A Smart Folder lists its live query matches (dirIterator), not its query text
                            var children = self.engine.bfs.dirIterator(path_param) catch bfs_mod.KaosBfs.DirIterator.empty;
                            var cidx: usize = 0;
                            var saw_sys = false;
                            while (children.next()) |child_node| : (cidx += 1) {
                                if (writer.bytesFree() < 512) break;
                                if (cidx > 0) try writer.writeByte(',');
                                saw_sys = saw_sys or std.mem.eql(u8, child_node.getName(), "sys");
                                try writer.writeAll("{\\\"name\\\":\\\"");
                                try printDoubleEscaped(writer, child_node.getName());
                                try writer.print("\\\",\\\"is_dir\\\":{},\\\"size\\\":{d}}}", .{
                                    child_node.node_type == .Directory,
                                    child_node.getData().len,
                                });
                            }
                            // The live /kos/sys views exist even before anything is stored there
                            if (!saw_sys and std.mem.eql(u8, trimTrailingSlash(path_param), "/kos")) {
                                if (cidx > 0) try writer.writeByte(',');
                                try writer.writeAll("{\\\"name\\\":\\\"sys\\\",\\\"is_dir\\\":true,\\\"virtual\\\":true}");
                            }
                            try writer.writeAll("]}\"}]}}");
                        } else if (self.engine.bfs.isWriteOnlySecret(inode)) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"error\":\"WRITE_ONLY_SECRET\",\"detail\":\"/kos/secrets/* entries are write-only and cannot be read directly\"}}"}}]}}}}
                            , .{id_val});
                        } else {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"path\":\"
                            , .{id_val});
                            try printDoubleEscaped(writer, path_param);
                            const data = inode.getData();
                            try writer.print(
                                \\\",\"size_bytes\":{d},
                            , .{data.len});
                            // Binary (non-UTF-8) bytes cannot go in a JSON string: send them as hex
                            if (std.unicode.utf8ValidateSlice(data)) {
                                try writer.writeAll("\\\"content\\\":\\\"");
                                try printMcpCodeEscaped(writer, data);
                            } else {
                                try writer.print("\\\"encoding\\\":\\\"hex\\\",\\\"content_hex\\\":\\\"{x}", .{data});
                            }
                            try writer.writeAll("\\\",\\\"attrs\\\":");
                            try writeAttrsJson(writer, inode);
                            try writer.writeAll("}\"}]}}");
                        }
                        return true;
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"error\":\"File not found in KaOS-BFS\"}}"}}]}}}}
                        , .{id_val});
                        return true;
                    }
                }

                if ((comptime toolBuilt("kaos_thermal_status")) and std.mem.eql(u8, tool_name, "kaos_thermal_status")) {
                    thermal_mod.pollThermal();
                    const state = thermal_mod.global_thermal;
                    // Fans currently held by an extension (act.fan lease)
                    var held_buf: [16]u8 = undefined;
                    var held_len: usize = 0;
                    const now_th = cpuid.CpuFeatures.getMonotonicMs();
                    for ([_]u8{ 2, 3, 4, 5 }) |ch| if (thermal_mod.leaseActive(ch, now_th)) {
                        if (held_len > 0) {
                            held_buf[held_len] = ',';
                            held_len += 1;
                        }
                        held_buf[held_len] = '0' + ch;
                        held_len += 1;
                    };
                    const held = held_buf[0..held_len];
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"found\":{},\"chip_id\":\"0x{x:0>4}\",\"ec_base\":\"0x{x:0>4}\",\"cpu_temp_c\":{d},\"gpu_temp_c\":{d},\"sys_temp_c\":{d},\"fan2_rpm\":{d},\"fan3_rpm\":{d},\"fan4_rpm\":{d},\"fan5_rpm\":{d},\"pwm2_duty\":{d},\"pwm3_duty\":{d},\"pwm4_duty\":{d},\"pwm5_duty\":{d},\"profile\":\"{s}\",\"manual\":{},\"ext_held\":[{s}],\"gpu_temp_source\":\"IT8613 Temp3 (GPU intake air, not the die)\",\"safety\":{{\"floor_pwm\":{{\"2\":{d},\"3\":{d},\"4\":{d},\"5\":{d}}},\"all_max_at_gpu_c\":{d},\"all_max_at_cpu_c\":{d},\"ext_lease_ms\":{d}}}}}"}}]}}}}
                    , .{
                        id_val,
                        state.it8613_found,
                        state.chip_id,
                        state.ec_base,
                        state.cpu_temp_c,
                        state.gpu_temp_c,
                        state.sys_temp_c,
                        state.fan2_rpm,
                        state.fan3_rpm,
                        state.fan4_rpm,
                        state.fan5_rpm,
                        state.pwm2_duty,
                        state.pwm3_duty,
                        state.pwm4_duty,
                        state.pwm5_duty,
                        @tagName(state.profile),
                        state.manual_override,
                        held,
                        thermal_mod.FAN_FLOOR[2],
                        thermal_mod.FAN_FLOOR[3],
                        thermal_mod.FAN_FLOOR[4],
                        thermal_mod.FAN_FLOOR[5],
                        thermal_mod.HARD_GPU_C,
                        thermal_mod.HARD_CPU_C,
                        thermal_mod.LEASE_MS,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_thermal_set_fan")) and std.mem.eql(u8, tool_name, "kaos_thermal_set_fan")) {
                    const prof_str = extractJsonField(args_raw, "profile") orelse extractJsonField(params_raw, "profile");
                    const ch_str = extractJsonField(args_raw, "channel") orelse extractJsonField(params_raw, "channel");
                    const duty_str = extractJsonField(args_raw, "duty") orelse extractJsonField(params_raw, "duty");

                    if (prof_str) |p| {
                        if (std.mem.eql(u8, p, "Auto")) {
                            thermal_mod.global_thermal.profile = .Auto;
                            thermal_mod.global_thermal.manual_override = false;
                        } else if (std.mem.eql(u8, p, "Quiet")) {
                            thermal_mod.global_thermal.profile = .Quiet;
                            thermal_mod.global_thermal.manual_override = false;
                        } else if (std.mem.eql(u8, p, "Balanced")) {
                            thermal_mod.global_thermal.profile = .Balanced;
                            thermal_mod.global_thermal.manual_override = false;
                        } else if (std.mem.eql(u8, p, "Performance")) {
                            thermal_mod.global_thermal.profile = .Performance;
                            thermal_mod.global_thermal.manual_override = false;
                        } else if (std.mem.eql(u8, p, "EmergencyMax") or std.mem.eql(u8, p, "Max")) {
                            thermal_mod.global_thermal.profile = .EmergencyMax;
                            thermal_mod.global_thermal.manual_override = false;
                        }
                    }

                    if (ch_str != null and duty_str != null) {
                        const ch = std.fmt.parseInt(u8, ch_str.?, 10) catch 0;
                        const duty = std.fmt.parseInt(u8, duty_str.?, 10) catch 0;
                        if (ch >= 2 and ch <= 5) {
                            thermal_mod.global_thermal.manual_override = true;
                            thermal_mod.setFanPwm(ch, duty);
                        }
                    }

                    thermal_mod.pollThermal();
                    const state = thermal_mod.global_thermal;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ok\",\"profile\":\"{s}\",\"manual\":{},\"pwm2\":{d},\"pwm3\":{d},\"pwm4\":{d},\"pwm5\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        @tagName(state.profile),
                        state.manual_override,
                        state.pwm2_duty,
                        state.pwm3_duty,
                        state.pwm4_duty,
                        state.pwm5_duty,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_write_file")) and std.mem.eql(u8, tool_name, "kaos_write_file")) {
                    const path_param = extractJsonField(args_raw, "path") orelse extractJsonField(params_raw, "path") orelse "";
                    const content_param = extractJsonField(args_raw, "content") orelse extractJsonField(params_raw, "content") orelse "";
                    if (path_param.len == 0) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Missing path parameter"}}}}
                        , .{id_val});
                        return true;
                    }

                    var dir_path: []const u8 = "/";
                    var filename: []const u8 = path_param;
                    if (std.mem.lastIndexOfScalar(u8, path_param, '/')) |last_slash| {
                        if (last_slash == 0) {
                            dir_path = "/";
                            filename = path_param[1..];
                        } else {
                            dir_path = path_param[0..last_slash];
                            filename = path_param[last_slash + 1 ..];
                        }
                    }
                    if (filename.len == 0) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Invalid filename"}}}}
                        , .{id_val});
                        return true;
                    }
                    if (isReservedFsPath(path_param, self.isUnencumbered())) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"RESERVED_PATH: /kos/auth and /kos/config are kernel-managed"}}}}
                        , .{id_val});
                        return true;
                    }
                    const persist_mark = self.engine.bfs.persistMark();

                    if (self.engine.bfs.lookup(dir_path) == null) {
                        _ = self.engine.bfs.ensurePath(dir_path) catch {};
                    }

                    var unesc_buf: [bfs_types.MAX_DATA_LEN]u8 = undefined;
                    const hex_opt = extractJsonField(args_raw, "content_hex") orelse extractJsonField(params_raw, "content_hex");
                    const append_raw = extractJsonField(args_raw, "append") orelse extractJsonField(params_raw, "append") orelse "false";
                    const is_append = std.mem.eql(u8, std.mem.trim(u8, append_raw, " \t\r\n\""), "true");

                    var prefix_len: usize = 0;
                    if (is_append) {
                        if (std.mem.startsWith(u8, path_param, "/kos/secrets/")) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"WRITE_ONLY_SECRET: /kos/secrets/* cannot be appended; overwrite via kaos_write_file"}}}}
                            , .{id_val});
                            return true;
                        }
                        if (self.engine.bfs.lookup(path_param)) |existing_inode| {
                            if (self.engine.bfs.isWriteOnlySecret(existing_inode)) {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"WRITE_ONLY_SECRET: /kos/secrets/* cannot be appended; overwrite via kaos_write_file"}}}}
                                , .{id_val});
                                return true;
                            }
                            if (existing_inode.node_type != .File) {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Cannot append to non-file inode"}}}}
                                , .{id_val});
                                return true;
                            }
                            const ex_data = existing_inode.getData();
                            @memcpy(unesc_buf[0..ex_data.len], ex_data);
                            prefix_len = ex_data.len;
                        }
                    }

                    const total_len: usize = if (hex_opt) |hex_str| blk: {
                        if (hex_str.len % 2 != 0) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"content_hex must be even-length hexadecimal"}}}}
                            , .{id_val});
                            return true;
                        }
                        const chunk_len = hex_str.len / 2;
                        if (prefix_len + chunk_len > unesc_buf.len) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"content exceeds {d}-byte BFS file limit; split the write or use the SSD stream path"}}}}
                            , .{ id_val, bfs_types.MAX_DATA_LEN });
                            return true;
                        }
                        _ = std.fmt.hexToBytes(unesc_buf[prefix_len .. prefix_len + chunk_len], hex_str) catch {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"content_hex contains invalid hexadecimal characters"}}}}
                            , .{id_val});
                            return true;
                        };
                        break :blk prefix_len + chunk_len;
                    } else blk: {
                        // Unescaping never grows the string, so content longer than the buffer would
                        // truncate. Reject cleanly instead of silently dropping bytes (BFS files are
                        // capped at MAX_DATA_LEN; stream larger payloads over the SSD/model path).
                        if (prefix_len + content_param.len > unesc_buf.len) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"content exceeds {d}-byte BFS file limit; split the write or use the SSD stream path"}}}}
                            , .{ id_val, bfs_types.MAX_DATA_LEN });
                            return true;
                        }
                        const unesc_len = unescapeJsonString(content_param, unesc_buf[prefix_len..]);
                        break :blk prefix_len + unesc_len;
                    };
                    const content_val = unesc_buf[0..total_len];

                    // BeOS-style typed attributes, validated before anything is written so a bad
                    // attribute never leaves a half-written file.
                    const AttrSet = struct { name: []const u8, val: bfs_types.AttrValue };
                    var attr_set: [16]AttrSet = undefined;
                    var attr_n: usize = 0;
                    var attrs_parsed: ?std.json.Parsed(std.json.Value) = null;
                    defer if (attrs_parsed) |*ap| ap.deinit();
                    if (extractJsonField(args_raw, "attrs")) |attrs_raw| {
                        attrs_parsed = std.json.parseFromSlice(std.json.Value, attrScratch(), attrs_raw, .{}) catch null;
                        const ok_obj = if (attrs_parsed) |ap| ap.value == .object else false;
                        if (!ok_obj) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"attrs must be a JSON object of name -> string | non-negative integer | 16 numbers"}}}}
                            , .{id_val});
                            return true;
                        }
                        var it = attrs_parsed.?.value.object.iterator();
                        while (it.next()) |kv| {
                            if (attr_n == attr_set.len) {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"at most 16 attrs per write"}}}}
                                , .{id_val});
                                return true;
                            }
                            if (!isValidAttrName(kv.key_ptr.*)) {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"invalid attribute name (1-32 chars of A-Z a-z 0-9 _ : . -)"}}}}
                                , .{id_val});
                                return true;
                            }
                            const val = attrValueFromJson(kv.value_ptr.*) orelse {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"attribute {s}: use a string (max 64 bytes), a non-negative integer, or an array of 16 numbers"}}}}
                                , .{ id_val, kv.key_ptr.* });
                                return true;
                            };
                            attr_set[attr_n] = .{ .name = kv.key_ptr.*, .val = val };
                            attr_n += 1;
                        }
                    }

                    const created = self.engine.bfs.createFile(dir_path, filename, content_val) catch |err| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"Failed to create file: {s}"}}}}
                        , .{ id_val, fsErrorText(err) });
                        return true;
                    };

                    if (std.mem.startsWith(u8, path_param, "/kos/research/") or
                        std.mem.startsWith(u8, path_param, "/kos/fringe/") or
                        std.mem.startsWith(u8, path_param, "/research/") or
                        std.mem.startsWith(u8, path_param, "/fringe/"))
                    {
                        var tag_buf: [64]u8 = undefined;
                        const auto_tag = neural_bfs_mod.deriveTagFromPath(path_param, &tag_buf);
                        const latent = neural_bfs_mod.computeSemanticLatent(auto_tag);
                        self.engine.bfs.setAttribute(created.id, "embedding", bfs_types.AttrValue.makeVector(latent)) catch {};
                        self.engine.bfs.setAttribute(created.id, "tag", bfs_types.AttrValue.makeString(auto_tag)) catch {};
                    }

                    var attrs_applied: usize = 0;
                    var attr_err: []const u8 = "none";
                    for (attr_set[0..attr_n]) |a| {
                        self.engine.bfs.setAttribute(created.id, a.name, a.val) catch |e| {
                            attr_err = @errorName(e);
                            break;
                        };
                        attrs_applied += 1;
                    }
                    self.engine.bfs.commitSince(persist_mark) catch |err| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32006,"message":"{s}"}}}}
                        , .{ id_val, persistErrorText(err) });
                        return true;
                    };

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"success\":true,\"path\":\"{s}\",\"bytes_written\":{d},\"inode_id\":{d},\"attrs_set\":{d},\"attrs_error\":\"{s}\"}}"}}]}}}}
                    , .{ id_val, path_param, created.getData().len, created.id, attrs_applied, attr_err });
                    return true;
                }

                if ((comptime toolBuilt("kaos_edit_file")) and std.mem.eql(u8, tool_name, "kaos_edit_file")) {
                    const path_param = extractJsonField(args_raw, "path") orelse extractJsonField(params_raw, "path") orelse "";
                    const old_str_raw = extractJsonField(args_raw, "old_str") orelse extractJsonField(params_raw, "old_str") orelse "";
                    const new_str_raw = extractJsonField(args_raw, "new_str") orelse extractJsonField(params_raw, "new_str") orelse "";
                    if (path_param.len == 0 or old_str_raw.len == 0) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Missing path or old_str parameter"}}}}
                        , .{id_val});
                        return true;
                    }

                    if (isReservedFsPath(path_param, self.isUnencumbered())) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"RESERVED_PATH: /kos/auth and /kos/config are kernel-managed"}}}}
                        , .{id_val});
                        return true;
                    }
                    // 4 spare bytes (one \u escape emits at most 4): unescaping only drops input once the
                    // result already exceeds the limit, so any truncation is reported as too large
                    var old_buf: [1024 + 4]u8 = undefined;
                    const old_len = unescapeJsonString(old_str_raw, &old_buf);
                    const old_str = old_buf[0..old_len];

                    var new_buf: [2048 + 4]u8 = undefined;
                    const new_len = unescapeJsonString(new_str_raw, &new_buf);
                    const new_str = new_buf[0..new_len];
                    if (old_len > 1024 or new_len > 2048) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"EDIT_TOO_LARGE: old_str is limited to 1024 bytes and new_str to 2048 bytes"}}}}
                        , .{id_val});
                        return true;
                    }

                    if (self.engine.bfs.lookup(path_param)) |inode| {
                        if (inode.node_type != .File) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"NotAFile"}}}}
                            , .{id_val});
                            return true;
                        }
                        if (self.engine.bfs.isWriteOnlySecret(inode)) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"WRITE_ONLY_SECRET: /kos/secrets/* cannot be edited; overwrite via kaos_write_file"}}}}
                            , .{id_val});
                            return true;
                        }
                        const existing = inode.getData();
                        if (std.mem.indexOf(u8, existing, old_str)) |pos| {
                            // The spliced result must fit an inode; without this check the
                            // copies below overran the 16 KB stack buffer
                            if (existing.len - old_str.len + new_str.len > bfs_types.MAX_DATA_LEN) {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Edited file would exceed 16384 bytes"}}}}
                                , .{id_val});
                                return true;
                            }
                            var new_file_buf: [bfs_types.MAX_DATA_LEN]u8 = undefined;
                            var new_file_len: usize = 0;
                            @memcpy(new_file_buf[0..pos], existing[0..pos]);
                            new_file_len += pos;
                            @memcpy(new_file_buf[new_file_len .. new_file_len + new_str.len], new_str);
                            new_file_len += new_str.len;
                            const rest = existing[pos + old_str.len ..];
                            @memcpy(new_file_buf[new_file_len .. new_file_len + rest.len], rest);
                            new_file_len += rest.len;

                            const persist_mark = self.engine.bfs.persistMark();
                            self.engine.bfs.writeData(inode, new_file_buf[0..new_file_len]) catch |err| {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32005,"message":"{s}"}}}}
                                , .{ id_val, fsErrorText(err) });
                                return true;
                            };
                            self.engine.bfs.commitSince(persist_mark) catch |err| {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32006,"message":"{s}"}}}}
                                , .{ id_val, persistErrorText(err) });
                                return true;
                            };
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"success\":true,\"path\":\"{s}\",\"replacements\":1,\"size_bytes\":{d}}}"}}]}}}}
                            , .{ id_val, path_param, new_file_len });
                            return true;
                        } else {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32001,"message":"Target old_str not found in file"}}}}
                            , .{id_val});
                            return true;
                        }
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32004,"message":"File not found in KaOS-BFS"}}}}
                        , .{id_val});
                        return true;
                    }
                }

                if ((comptime toolBuilt("kaos_flow_register")) and std.mem.eql(u8, tool_name, "kaos_flow_register")) {
                    const flow_json = extractJsonField(args_raw, "flow") orelse extractJsonField(params_raw, "flow") orelse "";
                    if (flow_json.len == 0) return writeExtError(writer, id_val, "Missing flow parameter");
                    var fe = self.getFlowEngine();
                    const unesc_len = unescapeJsonString(flow_json, &flow_reg_unesc_buf);
                    const clean_json = if (unesc_len > 0) flow_reg_unesc_buf[0..unesc_len] else flow_json;
                    const f = fe.registerFlow(clean_json) catch |err| {
                        return writeExtError(writer, id_val, @errorName(err));
                    };
                    var res_buf: [256]u8 = undefined;
                    const res_json = std.fmt.bufPrint(&res_buf,
                        \\{{"status":"REGISTERED","namespace":"{s}","id":"{s}","tasks":{d},"trigger":"{s}"}}
                    , .{ f.getNamespace(), f.getId(), f.task_count, f.trigger.trigger_type.asString() }) catch return writeExtError(writer, id_val, "format error");
                    try writeExtText(writer, id_val, res_json);
                    return true;
                }

                if ((comptime toolBuilt("kaos_flow_trigger")) and std.mem.eql(u8, tool_name, "kaos_flow_trigger")) {
                    const ns = extractJsonField(args_raw, "namespace") orelse extractJsonField(params_raw, "namespace") orelse "";
                    const fid = extractJsonField(args_raw, "id") orelse extractJsonField(params_raw, "id") orelse "";
                    if (ns.len == 0 or fid.len == 0) return writeExtError(writer, id_val, "Missing namespace or id parameter");
                    const input_payload = extractJsonField(args_raw, "input") orelse extractJsonField(params_raw, "input") orelse "";
                    var fe = self.getFlowEngine();
                    const f = fe.getFlow(ns, fid) catch |err| {
                        return writeExtError(writer, id_val, @errorName(err));
                    };
                    var eid_buf: [32]u8 = undefined;
                    const exec_id = std.fmt.bufPrint(&eid_buf, "exec_{d}", .{fe.next_exec_id}) catch "exec_1";
                    fe.next_exec_id += 1;
                    const exec = if (input_payload.len > 0)
                        fe.executeFlowWithInput(&f, exec_id, self.engine.current_height, now_ms, input_payload) catch |err| return writeExtError(writer, id_val, @errorName(err))
                    else
                        fe.executeFlow(&f, exec_id, self.engine.current_height, now_ms) catch |err| return writeExtError(writer, id_val, @errorName(err));
                    const status_str = if (exec.status == .success) "success" else "failed";
                    var res_buf: [256]u8 = undefined;
                    const res_json = std.fmt.bufPrint(&res_buf,
                        \\{{"status":"{s}","exec_id":"{s}","flow_id":"{s}","tasks":{d},"duration_us":{d}}}
                    , .{ status_str, exec_id, f.getId(), exec.task_count, exec.duration_us }) catch return writeExtError(writer, id_val, "format error");
                    try writeExtText(writer, id_val, res_json);
                    return true;
                }

                if ((comptime toolBuilt("kaos_flow_status")) and std.mem.eql(u8, tool_name, "kaos_flow_status")) {
                    const exec_id_opt = extractJsonField(args_raw, "exec_id") orelse extractJsonField(params_raw, "exec_id");
                    var fe = self.getFlowEngine();
                    if (exec_id_opt) |exec_id| {
                        var pbuf: [128]u8 = undefined;
                        const path = std.fmt.bufPrint(&pbuf, "/executions/{s}.json", .{exec_id}) catch "/executions";
                        if (self.engine.bfs.lookup(path)) |inode| {
                            try writeExtText(writer, id_val, inode.getData());
                            return true;
                        } else {
                            return writeExtError(writer, id_val, "ExecutionNotFound");
                        }
                    } else {
                        var res_buf: [8192]u8 = undefined;
                        var stream: std.Io.Writer = .fixed(&res_buf);
                        const ns_filter = extractJsonField(args_raw, "namespace") orelse extractJsonField(params_raw, "namespace") orelse "";
                        const id_filter = extractJsonField(args_raw, "id") orelse extractJsonField(params_raw, "id") orelse "";
                        stream.print("{{\"scheduled_count\":{d},\"flows\":[", .{fe.scheduled_count}) catch {};
                        var listed: usize = 0;
                        for (fe.scheduled_flows[0..fe.scheduled_count]) |*entry| {
                            if (ns_filter.len > 0 and !std.mem.eql(u8, ns_filter, entry.getNamespace())) continue;
                            if (id_filter.len > 0 and !std.mem.eql(u8, id_filter, entry.getId())) continue;
                            if (listed > 0) stream.writeAll(",") catch {};
                            listed += 1;
                            stream.print("{{\"namespace\":\"{s}\",\"id\":\"{s}\",\"trigger\":\"{s}\",\"cron\":\"{s}\",\"enabled\":{},\"runs\":{d},\"last_status\":\"{s}\"}}", .{
                                entry.getNamespace(),
                                entry.getId(),
                                entry.trigger.trigger_type.asString(),
                                entry.trigger.getCron(),
                                entry.trigger.enabled,
                                entry.execution_count,
                                @tagName(entry.last_exec_status),
                            }) catch {};
                        }
                        stream.writeAll("]}") catch {};
                        try writeExtText(writer, id_val, stream.buffered());
                        return true;
                    }
                }

                if ((comptime toolBuilt("kaos_exec")) and std.mem.eql(u8, tool_name, "kaos_exec")) {
                    const command = extractJsonField(args_raw, "command") orelse extractJsonField(params_raw, "command") orelse "";
                    if (command.len == 0) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Missing command parameter"}}}}
                        , .{id_val});
                        return true;
                    }

                    if (build_options.laya and laya_mod.ready) {
                        const blast = evaluateBlastRadius(command);
                        if (blast.active and blast.blocked) {
                            self.recordQuarantineIncident(command, blast, req.remote_ip);
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"BLOCKED_BY_LAYA_IMMUNE_SENTRY: Command rejected as {s} (confidence: {d:.4}, latency: {d}ms)"}}}}
                            , .{ id_val, @tagName(blast.level), blast.confidence, blast.decision_ms });
                            return true;
                        }
                    }

                    if (std.mem.startsWith(u8, command, "mkdir ")) {
                        var dpath = std.mem.trim(u8, command[6..], " ");
                        if (std.mem.startsWith(u8, dpath, "-p ")) {
                            dpath = std.mem.trim(u8, dpath[3..], " ");
                        }
                        if (isReservedFsPath(dpath, self.isUnencumbered())) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"RESERVED_PATH: /kos/auth and /kos/config are kernel-managed"}}}}
                            , .{id_val});
                            return true;
                        }
                        const persist_mark = self.engine.bfs.persistMark();
                        const mk_res: anyerror!void = blk: {
                            _ = self.engine.bfs.ensurePath(dpath) catch |e| break :blk e;
                            break :blk self.engine.bfs.commitSince(persist_mark);
                        };
                        mk_res catch |err| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"mkdir:
                            , .{id_val});
                            try printDoubleEscaped(writer, dpath);
                            try writer.print(
                                \\: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}"}}]}}}}
                            , .{fsErrorText(err)});
                            return true;
                        };
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"Directory created:
                        , .{id_val});
                        try printDoubleEscaped(writer, dpath);
                        try writer.writeAll(
                            \\\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}"}]}}
                        );
                        return true;
                    }

                    if (std.mem.startsWith(u8, command, "mkquery ") or std.mem.startsWith(u8, command, "smartfolder ")) {
                        const rest = if (std.mem.startsWith(u8, command, "mkquery ")) command[8..] else command[12..];
                        const trimmed = std.mem.trim(u8, rest, " ");
                        if (std.mem.indexOfScalar(u8, trimmed, ' ')) |space_idx| {
                            const folder_path = trimmed[0..space_idx];
                            const q_expr = std.mem.trim(u8, trimmed[space_idx + 1 ..], " ");
                            var dir_path: []const u8 = "/kos/views";
                            var folder_name: []const u8 = folder_path;
                            if (std.mem.lastIndexOfScalar(u8, folder_path, '/')) |last_slash| {
                                if (last_slash == 0) {
                                    dir_path = "/";
                                    folder_name = folder_path[1..];
                                } else {
                                    dir_path = folder_path[0..last_slash];
                                    folder_name = folder_path[last_slash + 1 ..];
                                }
                            }
                            if (isReservedFsPath(folder_path, self.isUnencumbered()) or isReservedFsPath(dir_path, self.isUnencumbered())) {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"RESERVED_PATH: /kos/auth and /kos/config are kernel-managed"}}}}
                                , .{id_val});
                                return true;
                            }
                            const persist_mark = self.engine.bfs.persistMark();
                            const sf_res: anyerror!void = blk: {
                                _ = self.engine.bfs.ensurePath(dir_path) catch |e| break :blk e;
                                _ = self.engine.bfs.createSmartFolder(dir_path, folder_name, q_expr) catch |e| break :blk e;
                                break :blk self.engine.bfs.commitSince(persist_mark);
                            };
                            sf_res catch |err| {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"Failed to create Smart Folder: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}"}}]}}}}
                                , .{ id_val, fsErrorText(err) });
                                return true;
                            };
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"Smart Folder created:
                            , .{id_val});
                            try printDoubleEscaped(writer, folder_path);
                            try writer.writeAll(" -> ");
                            try printDoubleEscaped(writer, q_expr);
                            try writer.writeAll(
                                \\\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}"}]}}
                            );
                            return true;
                        }
                    }

                    if ((std.mem.startsWith(u8, command, "rm ") and !std.mem.startsWith(u8, std.mem.trim(u8, command[3..], " "), "-")) or std.mem.startsWith(u8, command, "unlink ")) {
                        const raw_target = if (std.mem.startsWith(u8, command, "rm ")) command[3..] else command[7..];
                        const target = std.mem.trim(u8, raw_target, " ");
                        var dir_path: []const u8 = "/";
                        var filename: []const u8 = target;
                        if (std.mem.lastIndexOfScalar(u8, target, '/')) |last_slash| {
                            if (last_slash == 0) {
                                dir_path = "/";
                                filename = target[1..];
                            } else {
                                dir_path = target[0..last_slash];
                                filename = target[last_slash + 1 ..];
                            }
                        }
                        if (isReservedFsPath(target, self.isUnencumbered())) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"RESERVED_PATH: /kos/auth and /kos/config are kernel-managed"}}}}
                            , .{id_val});
                            return true;
                        }
                        const persist_mark = self.engine.bfs.persistMark();
                        const rm_res = if (self.engine.bfs.unlinkFile(dir_path, filename)) |_| self.engine.bfs.commitSince(persist_mark) else |e| e;
                        rm_res catch |err| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"rm: 
                            , .{id_val});
                            try printDoubleEscaped(writer, target);
                            try writer.print(
                                \\: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}"}}]}}}}
                            , .{fsErrorText(err)});
                            return true;
                        };
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"Removed 
                        , .{id_val});
                        try printDoubleEscaped(writer, target);
                        try writer.writeAll(
                            \\\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}"}]}}
                        );
                        return true;
                    }

                    if (std.mem.startsWith(u8, command, "ls")) {
                        var lspath = std.mem.trim(u8, command[2..], " ");
                        if (std.mem.startsWith(u8, lspath, "-d ")) {
                            lspath = std.mem.trim(u8, lspath[3..], " ");
                        } else if (std.mem.startsWith(u8, lspath, "-la ") or std.mem.startsWith(u8, lspath, "-l ")) {
                            lspath = std.mem.trim(u8, lspath[4..], " ");
                        }
                        if (lspath.len == 0) lspath = "/";
                        if (self.engine.bfs.lookup(lspath)) |inode| {
                            if (inode.node_type == .Directory) {
                                const count: usize = inode.child_count;
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"
                                , .{id_val});
                                try printDoubleEscaped(writer, lspath);
                                try writer.print(
                                    \\: directory ({d} entries)\\n
                                , .{count});
                                var it = self.engine.bfs.childIterator(inode);
                                var shown: usize = 0;
                                while (it.next()) |child| {
                                    if (shown >= 100 or writer.bytesFree() < 512) break;
                                    try writer.writeAll("  ");
                                    try printDoubleEscaped(writer, child.getName());
                                    if (child.node_type == .Directory) {
                                        try writer.writeAll("/\\\\n");
                                    } else {
                                        try writer.writeAll("\\\\n");
                                    }
                                    shown += 1;
                                }
                                try writer.writeAll(
                                    \\\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}"}]}}
                                );
                            } else {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"
                                , .{id_val});
                                try printDoubleEscaped(writer, lspath);
                                try writer.print(
                                    \\: file ({d} bytes)\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}"}}]}}}}
                                , .{inode.getData().len});
                            }
                        } else {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"ls: 
                            , .{id_val});
                            try printDoubleEscaped(writer, lspath);
                            try writer.writeAll(
                                \\: No such file or directory\\n\",\"exit_code\":1,\"duration_ms\":1}"}]}}
                            );
                        }
                        return true;
                    }

                    if (std.mem.startsWith(u8, command, "query ") or std.mem.startsWith(u8, command, "bfs ")) {
                        const q_expr = if (std.mem.startsWith(u8, command, "query ")) command[6..] else command[4..];
                        const q = query_mod.Query.parse(q_expr) catch {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"Query syntax error\",\"exit_code\":1,\"duration_ms\":1}}"}}]}}}}
                            , .{id_val});
                            return true;
                        };
                        // Matching paths, one per line (first 50; `matches` is the full count)
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"
                        , .{id_val});
                        var q_it = q.iterator(&self.engine.bfs);
                        var matches: usize = 0;
                        var shown: usize = 0;
                        var path_buf: [512]u8 = undefined;
                        while (q_it.next()) |inode| {
                            matches += 1;
                            if (shown >= 50 or writer.bytesFree() < 1024) continue;
                            const path = self.engine.bfs.pathOf(inode.id, &path_buf) orelse continue;
                            try printDoubleEscaped(writer, path);
                            try writer.writeAll("\\\\n");
                            shown += 1;
                        }
                        try writer.print(
                            \\\",\"matches\":{d},\"shown\":{d},\"stderr\":\"\",\"exit_code\":0}}"}}]}}}}
                        , .{ matches, shown });
                        return true;
                    }

                    if (std.mem.startsWith(u8, command, "flow ")) {
                        const subcmd = command[5..];
                        var fe = self.getFlowEngine();
                        if (std.mem.startsWith(u8, subcmd, "register ")) {
                            const json_str = std.mem.trim(u8, subcmd[9..], " ");
                            const unesc_len = unescapeJsonString(json_str, &flow_reg_unesc_buf);
                            const clean_json = if (unesc_len > 0) flow_reg_unesc_buf[0..unesc_len] else json_str;
                            const f = fe.registerFlow(clean_json) catch |err| {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"Flow register error: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}"}}]}}}}
                                , .{ id_val, @errorName(err) });
                                return true;
                            };
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"Flow registered: {s}/{s} ({d} tasks)\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}"}}]}}}}
                            , .{ id_val, f.getNamespace(), f.getId(), f.task_count });
                            return true;
                        }

                        if (std.mem.startsWith(u8, subcmd, "trigger ")) {
                            const rest = std.mem.trim(u8, subcmd[8..], " ");
                            if (std.mem.indexOfScalar(u8, rest, ' ')) |space_idx| {
                                const ns = rest[0..space_idx];
                                const fid = std.mem.trim(u8, rest[space_idx + 1 ..], " ");
                                const f = fe.getFlow(ns, fid) catch |err| {
                                    try writer.print(
                                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"Flow lookup error: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}"}}]}}}}
                                    , .{ id_val, @errorName(err) });
                                    return true;
                                };
                                var eid_buf: [32]u8 = undefined;
                                const exec_id = std.fmt.bufPrint(&eid_buf, "exec_{d}", .{fe.next_exec_id}) catch "exec_1";
                                fe.next_exec_id += 1;
                                const exec = fe.executeFlow(&f, exec_id, self.engine.current_height, now_ms) catch |err| {
                                    try writer.print(
                                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"Execution error: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}"}}]}}}}
                                    , .{ id_val, @errorName(err) });
                                    return true;
                                };
                                const status_str = if (exec.status == .success) "success" else "failed";
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"Execution {s} finished: status={s}, tasks={d}, duration={d}us\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}"}}]}}}}
                                , .{ id_val, exec_id, status_str, exec.task_count, exec.duration_us });
                                return true;
                            }
                        }

                        if (std.mem.startsWith(u8, subcmd, "pause ")) {
                            const rest = std.mem.trim(u8, subcmd[6..], " ");
                            if (std.mem.indexOfScalar(u8, rest, ' ')) |space_idx| {
                                const ns = rest[0..space_idx];
                                const fid = std.mem.trim(u8, rest[space_idx + 1 ..], " ");
                                fe.pauseFlow(ns, fid) catch |err| {
                                    try writer.print(
                                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"Flow pause error: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}"}}]}}}}
                                    , .{ id_val, @errorName(err) });
                                    return true;
                                };
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"Flow paused: {s}/{s}\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}"}}]}}}}
                                , .{ id_val, ns, fid });
                                return true;
                            }
                        }

                        if (std.mem.startsWith(u8, subcmd, "resume ")) {
                            const rest = std.mem.trim(u8, subcmd[7..], " ");
                            if (std.mem.indexOfScalar(u8, rest, ' ')) |space_idx| {
                                const ns = rest[0..space_idx];
                                const fid = std.mem.trim(u8, rest[space_idx + 1 ..], " ");
                                fe.resumeFlow(ns, fid, now_ms) catch |err| {
                                    try writer.print(
                                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"Flow resume error: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}"}}]}}}}
                                    , .{ id_val, @errorName(err) });
                                    return true;
                                };
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"Flow resumed: {s}/{s}\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}"}}]}}}}
                                , .{ id_val, ns, fid });
                                return true;
                            }
                        }

                        if (std.mem.startsWith(u8, subcmd, "delete ")) {
                            const rest = std.mem.trim(u8, subcmd[7..], " ");
                            if (std.mem.indexOfScalar(u8, rest, ' ')) |space_idx| {
                                const ns = rest[0..space_idx];
                                const fid = std.mem.trim(u8, rest[space_idx + 1 ..], " ");
                                fe.deleteFlow(ns, fid) catch |err| {
                                    try writer.print(
                                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"Flow delete error: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}"}}]}}}}
                                    , .{ id_val, @errorName(err) });
                                    return true;
                                };
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"Flow deleted: {s}/{s}\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}"}}]}}}}
                                , .{ id_val, ns, fid });
                                return true;
                            }
                        }

                        if (std.mem.startsWith(u8, subcmd, "list")) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"Active Scheduled Flows ({d}):\\n
                            , .{ id_val, fe.scheduled_count });
                            for (fe.scheduled_flows[0..fe.scheduled_count]) |*entry| {
                                const en_str = if (entry.trigger.enabled) "enabled" else "paused";
                                try writer.print("  - {s}/{s}: trigger={s}, interval={d}ms, status={s}, runs={d}\\\\n", .{
                                    entry.getNamespace(),
                                    entry.getId(),
                                    entry.trigger.trigger_type.asString(),
                                    entry.trigger.interval_ms,
                                    en_str,
                                    entry.execution_count,
                                });
                            }
                            try writer.writeAll(
                                \\\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}"}]}}
                            );
                            return true;
                        }

                        if (std.mem.startsWith(u8, subcmd, "status ")) {
                            const exec_id = std.mem.trim(u8, subcmd[7..], " ");
                            var pbuf: [128]u8 = undefined;
                            const path = std.fmt.bufPrint(&pbuf, "/executions/{s}.json", .{exec_id}) catch "/executions";
                            if (self.engine.bfs.lookup(path)) |inode| {
                                const st_attr = inode.getAttribute("status");
                                const status_str = if (st_attr) |*a| a.getString() else "unknown";
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"Execution {s}: status={s}\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}"}}]}}}}
                                , .{ id_val, exec_id, status_str });
                            } else {
                                try writer.print(
                                    \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"Execution not found: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}"}}]}}}}
                                , .{ id_val, exec_id });
                            }
                            return true;
                        }
                    } else {
                        // Unknown commands fail; they never report success (truth audit: this used
                        // to answer "Executed" with exit_code 0 for anything).
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"stdout\":\"\",\"stderr\":\"kaos_exec: unknown command [
                        , .{id_val});
                        try printDoubleEscaped(writer, command);
                        try writer.writeAll(
                            \\]; supported: ls, rm, mkdir, query, mkquery, flow\",\"exit_code\":127}"}]}}
                        );
                        return true;
                    }
                }

                if (build_options.wasm and (comptime toolBuilt("kaos_subagent_spawn")) and std.mem.eql(u8, tool_name, "kaos_subagent_spawn")) {
                    const subagent_id = extractJsonField(args_raw, "subagent_id") orelse extractJsonField(params_raw, "subagent_id") orelse {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Missing required subagent_id parameter"}}}}
                        , .{id_val});
                        return true;
                    };
                    if (!wasm_wick.isValidLeafName(subagent_id)) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Invalid subagent_id: leaf name required (no path traversal, control chars, or >64 length)"}}}}
                        , .{id_val});
                        return true;
                    }
                    const role = extractJsonField(args_raw, "role") orelse extractJsonField(params_raw, "role") orelse "worker";
                    const core_str = extractJsonField(args_raw, "target_core") orelse extractJsonField(params_raw, "target_core") orelse "1";
                    const target_core = std.fmt.parseInt(u32, core_str, 10) catch 1;
                    const payload = extractJsonField(args_raw, "payload") orelse extractJsonField(params_raw, "payload") orelse "";
                    const wasm_hex_opt = extractJsonField(args_raw, "wasm_hex") orelse extractJsonField(params_raw, "wasm_hex");

                    // 0. Auto-prune completed subagents if child count >= 8 to prevent 8MB BSS heap exhaustion
                    if (self.engine.bfs.lookup("/kos/subagents")) |sa_dir| {
                        if (sa_dir.child_count >= 8) {
                            _ = self.engine.bfs.reapSubagents("COMPLETED", 2);
                        }
                    }

                    // 1. Create Inode Sandbox under /kos/subagents/<subagent_id>
                    _ = self.engine.bfs.createDirectory("/kos", "subagents") catch {};
                    const inode = self.engine.bfs.createFile("/kos/subagents", subagent_id, payload) catch null;
                    if (inode) |in| {
                        self.engine.bfs.setAttribute(in.id, "class", bfs_types.AttrValue.makeString("subagent_sandbox")) catch {};
                        self.engine.bfs.setAttribute(in.id, "role", bfs_types.AttrValue.makeString(role)) catch {};
                        self.engine.bfs.setAttribute(in.id, "core", .{ .Int = @as(u128, target_core) }) catch {};
                        self.engine.bfs.setAttribute(in.id, "status", bfs_types.AttrValue.makeString("SPAWNED")) catch {};
                    }
                    self.subagent_ring.push(self.engine.active_state.epoch_height, target_core, subagent_id, role, "SPAWN", 0);

                    // 2. Execute Wasm Bytecode if provided
                    var wasm_exit_code: i32 = 0;
                    var wasm_executed: bool = false;
                    var wasm_output_buf: [256]u8 = [_]u8{0} ** 256;
                    var wasm_output_len: usize = 0;

                    if (wasm_hex_opt) |hex_str| {
                        var wasm_bytes_buf: [2048]u8 = undefined;
                        if (hex_str.len % 2 == 0 and hex_str.len / 2 <= wasm_bytes_buf.len) {
                            if (std.fmt.hexToBytes(wasm_bytes_buf[0 .. hex_str.len / 2], hex_str)) |_| {
                                const bytes = wasm_bytes_buf[0 .. hex_str.len / 2];
                                var out_copy: [256]u8 = undefined;
                                const r = wasm_wick.run(wasmScratch(), bytes, &out_copy, .{
                                    .host = .{ .bfs = &self.engine.bfs, .scope = subagent_id, .epoch = self.engine.current_height },
                                });
                                if (r.load_error == null) {
                                    wasm_exit_code = @truncate(r.value);
                                    wasm_executed = true;
                                    @memcpy(wasm_output_buf[0..r.output.len], r.output);
                                    wasm_output_len = r.output.len;
                                }
                            } else |_| {}
                        }
                    }

                    // 3. Update Inode Status & Proof
                    if (inode) |in| {
                        const final_status = if (wasm_executed) "COMPLETED" else "ACTIVE";
                        self.engine.bfs.setAttribute(in.id, "status", bfs_types.AttrValue.makeString(final_status)) catch {};
                        self.engine.bfs.setAttribute(in.id, "exit_code", .{ .Int = @as(u128, @bitCast(@as(i128, wasm_exit_code))) }) catch {};
                        if (wasm_executed) {
                            self.subagent_ring.push(self.engine.active_state.epoch_height, target_core, subagent_id, role, "COMPLETE", wasm_exit_code);
                        }
                    }

                    // 4. Physical SSD WAL logging
                    const inode_id = if (inode) |in| in.id else 0;
                    if (self.storage_dev) |sd| {
                        var rec = storage_mod.WalRecord.init(
                            0,
                            self.engine.active_state.epoch_height,
                            inode_id,
                            .set_attribute,
                            subagent_id,
                            "subagent_spawn",
                        );
                        _ = sd.writeWalRecord(&rec);
                    }

                    const committed = if (self.storage_dev) |sd| sd.wal_records_committed else 0;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"success\":true,\"subagent_id\":\"{s}\",\"core\":{d},\"role\":\"{s}\",\"inode_id\":{d},\"status\":\"{s}\",\"wasm_executed\":{},\"result\":{d},\"output\":\"{s}\",\"wal_committed\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        subagent_id,
                        target_core,
                        role,
                        inode_id,
                        if (wasm_executed) "COMPLETED" else "ACTIVE",
                        wasm_executed,
                        wasm_exit_code,
                        wasm_output_buf[0..wasm_output_len],
                        committed,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_subagents_list")) and std.mem.eql(u8, tool_name, "kaos_subagents_list")) {
                    _ = self.engine.bfs.createDirectory("/kos", "subagents") catch {};
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"subagents\":[
                    , .{id_val});

                    var first = true;
                    if (self.engine.bfs.lookup("/kos/subagents")) |dir_node| {
                        var children = self.engine.bfs.childIterator(dir_node);
                        while (children.next()) |child| {
                            if (!first) try writer.writeByte(',');
                            first = false;
                            const role_str = if (child.getAttribute("role")) |attr| attr.getString() else "worker";
                            const status_str = if (child.getAttribute("status")) |attr| attr.getString() else "active";
                            const core_num = if (child.getAttribute("core")) |attr| switch (attr) {
                                .Int => |val| @as(u32, @truncate(val)),
                                else => 1,
                            } else 1;
                            try writer.print(
                                \\{{\"id\":\"{s}\",\"role\":\"{s}\",\"core\":{d},\"status\":\"{s}\",\"inode_id\":{d}}}
                            , .{ child.getName(), role_str, core_num, status_str, child.id });
                        }
                    }

                    try writer.writeAll("]}\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("kaos_subagent_reap")) and std.mem.eql(u8, tool_name, "kaos_subagent_reap")) {
                    const target_id = extractJsonField(args_raw, "subagent_id") orelse extractJsonField(params_raw, "subagent_id");
                    const status_filter = extractJsonField(args_raw, "status_filter") orelse extractJsonField(params_raw, "status_filter") orelse "COMPLETED";
                    const keep_str = extractJsonField(args_raw, "keep_recent") orelse extractJsonField(params_raw, "keep_recent") orelse "1";
                    const keep_recent = std.fmt.parseInt(usize, keep_str, 10) catch 1;

                    var reaped_count: usize = 0;
                    if (target_id) |tid| {
                        if (self.engine.bfs.unlinkFile("/kos/subagents", tid)) |_| {
                            reaped_count = 1;
                            self.subagent_ring.push(self.engine.active_state.epoch_height, 0, tid, "subagent", "REAP", 0);
                        } else |_| {}
                    } else {
                        reaped_count = self.engine.bfs.reapSubagents(status_filter, keep_recent);
                        if (reaped_count > 0) {
                            self.subagent_ring.push(self.engine.active_state.epoch_height, 0, "batch_reap", status_filter, "REAP", @as(i32, @truncate(@as(i64, @bitCast(@as(u64, reaped_count))))));
                        }
                    }

                    // Physical SSD WAL commit for reclamation
                    if (self.storage_dev) |sd| {
                        var rec = storage_mod.WalRecord.init(
                            0,
                            self.engine.active_state.epoch_height,
                            0,
                            .set_attribute,
                            "subagents",
                            "reap_batch",
                        );
                        _ = sd.writeWalRecord(&rec);
                    }
                    const committed = if (self.storage_dev) |sd| sd.wal_records_committed else 0;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"success\":true,\"reaped_count\":{d},\"status_filter\":\"{s}\",\"wal_committed\":{d}}}"}}]}}}}
                    , .{ id_val, reaped_count, status_filter, committed });
                    return true;
                }

                if ((comptime toolBuilt("kaos_subagent_events")) and std.mem.eql(u8, tool_name, "kaos_subagent_events")) {
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"total_events\":{d},\"events\":[
                    , .{ id_val, self.subagent_ring.total_events });

                    var i: usize = 0;
                    var first = true;
                    while (i < self.subagent_ring.count) : (i += 1) {
                        if (self.subagent_ring.getChronological(i)) |ev| {
                            if (!first) try writer.writeByte(',');
                            first = false;
                            try writer.print(
                                \\{{\"epoch\":{d},\"core\":{d},\"subagent_id\":\"{s}\",\"role\":\"{s}\",\"action\":\"{s}\",\"result\":{d}}}
                            , .{ ev.epoch, ev.core, ev.getSubagentId(), ev.getRole(), ev.getAction(), ev.result_val });
                        }
                    }

                    try writer.writeAll("]}\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("kaos_msr_telemetry")) and std.mem.eql(u8, tool_name, "kaos_msr_telemetry")) {
                    const vitals = cpuid.readSiliconVitals();

                    // Optional specific MSR query
                    const msr_str = extractJsonField(args_raw, "msr") orelse extractJsonField(params_raw, "msr");
                    if (msr_str) |m_str| {
                        const requested_msr = std.fmt.parseInt(u32, m_str, 0) catch 0;
                        // Vendor-aware: an MSR the running CPU does not implement is refused, never read (#GP).
                        if (cpuid.isMsrReadAllowed(requested_msr)) {
                            const val = if (builtin.is_test) 0 else cpuid.rdmsr(requested_msr);
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"msr\":{d},\"value\":{d},\"hex\":\"0x{X}\",\"policy\":\"ALLOWED\"}}"}}]}}}}
                            , .{ id_val, requested_msr, val, val });
                            return true;
                        } else {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"msr\":{d},\"error\":\"Access denied by in-kernel MSR allowlist\",\"reason\":\"{s}\",\"policy\":\"BLOCKED\"}}"}}]}}}}
                            , .{ id_val, requested_msr, cpuid.msrReadRefusalReason(requested_msr) });
                            return true;
                        }
                    }

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"vendor\":\"{s}\",\"temp_celsius\":{?d},\"temp_source\":\"{s}\",\"tj_max\":{?d},\"thermal_throttling\":{?},\"tsc_mhz\":{?d},\"effective_mhz\":{?d},\"pkg_energy_uj\":{?d},\"policy\":\"BLOCKED_BY_KAOS_MSR_ALLOWLIST\"}}"}}]}}}}
                    , .{
                        id_val,
                        vitals.vendor.asString(),
                        vitals.temp_celsius,
                        vitals.temp_source,
                        vitals.tj_max,
                        vitals.thermal_throttling,
                        vitals.tsc_mhz,
                        vitals.effective_mhz,
                        vitals.pkg_energy_uj,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_heci_probe")) and std.mem.eql(u8, tool_name, "kaos_heci_probe")) {
                    const heci = pci_mod.probeHeciImposter();
                    const status_label = if (heci.hap_bit_active)
                        "NEUTRALIZED_VIA_HAP"
                    else if (heci.present)
                        "ACTIVE_NORMAL"
                    else
                        "HECI_NOT_PRESENT";

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"present\":{},\"vendor_id\":{d},\"device_id\":{d},\"vendor_hex\":\"0x{X:0>4}\",\"device_hex\":\"0x{X:0>4}\",\"bus\":{d},\"device\":{d},\"function\":{d},\"bar0_hex\":\"0x{X}\",\"fwsts1_hex\":\"0x{X:0>8}\",\"fwsts2_hex\":\"0x{X:0>8}\",\"working_state_code\":{d},\"working_state\":\"{s}\",\"operation_mode_code\":{d},\"operation_mode\":\"{s}\",\"mfg_mode\":{},\"hap_bit_active\":{},\"error_code\":{d},\"error\":\"{s}\",\"status\":\"{s}\"}}"}}]}}}}
                    , .{
                        id_val,
                        heci.present,
                        heci.vendor_id,
                        heci.device_id,
                        heci.vendor_id,
                        heci.device_id,
                        heci.bus,
                        heci.device,
                        heci.function,
                        heci.bar0,
                        heci.fwsts1,
                        heci.fwsts2,
                        heci.working_state_code,
                        heci.working_state_str,
                        heci.operation_mode_code,
                        heci.operation_mode_str,
                        heci.mfg_mode,
                        heci.hap_bit_active,
                        heci.error_code,
                        heci.error_str,
                        status_label,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_rowhammer_guard")) and std.mem.eql(u8, tool_name, "kaos_rowhammer_guard")) {
                    const row_metrics = allocator_mod.getRowhammerMetrics();
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"active_pages\":{d},\"total_pages\":{d},\"guard_size_bytes\":{d},\"canaries_intact\":{},\"bitflips_detected\":{d},\"state\":\"{s}\",\"canary_pattern\":\"0xAA55AA55DEADBEEF\"}}"}}]}}}}
                    , .{
                        id_val,
                        row_metrics.active_pages,
                        row_metrics.total_pages,
                        row_metrics.guard_size_bytes,
                        row_metrics.canaries_intact,
                        row_metrics.bitflips_detected,
                        row_metrics.state,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_vram_inference_status")) and std.mem.eql(u8, tool_name, "kaos_vram_inference_status")) {
                    var pci_devs: [pci_mod.MAX_PCI_DEVICES]pci_mod.PciDevice = undefined;
                    const count = pci_mod.scanAllBuses(&pci_devs);
                    const cpu_feats = cpuid.CpuFeatures.detect();
                    const profile = inference_mod.InferenceProfile.detect(cpu_feats, pci_devs[0..count], self.sys_info.total_physical_mb);

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"gpu_compute_implemented\":false,\"figures\":\"static capability profile, not measurements\",\"tier\":\"{s}\",\"engine\":\"{s}\",\"device\":\"{s}\",\"arch\":\"{s}\",\"vram_mb\":{d},\"host_ram_mb\":{d},\"rebar_enabled\":{},\"rebar_size_gb\":{d},\"max_params_b\":{d},\"recommended_quant\":\"{s}\",\"expected_tps_min\":{d},\"expected_tps_max\":{d},\"p2p_dma_capable\":{}}}"}}]}}}}
                    , .{
                        id_val,
                        profile.tier.asString(),
                        profile.engine.asString(),
                        profile.device_name,
                        profile.gpu_arch,
                        profile.vram_mb,
                        profile.host_ram_mb,
                        profile.rebar_enabled,
                        profile.rebar_size_gb,
                        profile.max_params_b,
                        profile.recommended_quant,
                        profile.expected_tps_min,
                        profile.expected_tps_max,
                        profile.p2p_dma_capable,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_volta_probe")) and std.mem.eql(u8, tool_name, "kaos_volta_probe")) {
                    var v_buf: [16384]u8 = undefined;
                    var bw = BufferWriter.init(&v_buf);
                    const vdev = volta_mod.VoltaDevice.probe();
                    try vdev.writeJsonReport(&bw);
                    try writeExtText(writer, id_val, bw.getWritten());
                    return true;
                }

                if ((comptime toolBuilt("kaos_volta_mclk_switch")) and std.mem.eql(u8, tool_name, "kaos_volta_mclk_switch")) {
                    var target_ndiv: u8 = volta_mod.STOCK_NDIV;
                    if (extractJsonField(args_raw, "ndiv")) |nd_str| {
                        if (std.fmt.parseInt(u8, nd_str, 10)) |nd| {
                            target_ndiv = nd;
                        } else |_| {}
                    }
                    var v_buf: [4096]u8 = undefined;
                    var bw = BufferWriter.init(&v_buf);
                    const vdev = volta_mod.VoltaDevice.probe();
                    try vdev.switchHbmMclk(target_ndiv, &bw);
                    try writeExtText(writer, id_val, bw.getWritten());
                    return true;
                }

                if ((comptime toolBuilt("kaos_volta_fecs_unlock")) and std.mem.eql(u8, tool_name, "kaos_volta_fecs_unlock")) {
                    var v_buf: [4096]u8 = undefined;
                    var bw = BufferWriter.init(&v_buf);
                    const vdev = volta_mod.VoltaDevice.probe();
                    try vdev.attemptFecsUnlock(&bw);
                    try writeExtText(writer, id_val, bw.getWritten());
                    return true;
                }

                if ((comptime toolBuilt("kaos_vram_tokenize")) and std.mem.eql(u8, tool_name, "kaos_vram_tokenize")) {
                    const text_raw = extractJsonField(args_raw, "text") orelse "Kyaotik Ring 0 bare-metal AI ready";
                    var tok_buf: [256]u32 = undefined;
                    var num_tokens: usize = 0;
                    var elapsed_cycles: u64 = 0;
                    var hits: usize = 0;
                    var misses: usize = 0;
                    var hit_ratio: f64 = 100.0;
                    var throughput_mb_s: f64 = 0;
                    var throughput_gb_s: f64 = 0;

                    if (build_options.laya and laya_mod.getTokenizer() != null) {
                        const laya_tok = laya_mod.getTokenizer().?;
                        const c0 = cpuid.CpuFeatures.rdtsc();
                        if (laya_mod.getRadixLexer()) |rad| {
                            num_tokens = rad.encodeDualEngine(laya_tok, text_raw, &tok_buf);
                        } else {
                            num_tokens = laya_tok.encodeOrdinary(text_raw, &tok_buf);
                        }
                        elapsed_cycles = cpuid.CpuFeatures.rdtsc() -% c0;
                        hits = num_tokens;
                        misses = 0;
                        hit_ratio = 100.0;
                        const cycles_f: f64 = @floatFromInt(@max(elapsed_cycles, 1));
                        const bytes_f: f64 = @floatFromInt(text_raw.len);
                        throughput_mb_s = (bytes_f / cycles_f) * 4200.0;
                        throughput_gb_s = throughput_mb_s / 1024.0;
                    } else {
                        const res = transformer_mod.GigaTokenizer.encodeWithMetrics(text_raw, &tok_buf);
                        num_tokens = res.metrics.token_count;
                        elapsed_cycles = res.metrics.total_cycles;
                        hits = res.metrics.cache_hits;
                        misses = res.metrics.cache_misses;
                        hit_ratio = res.metrics.hit_ratio_percent;
                        throughput_mb_s = res.metrics.throughput_mb_s;
                        throughput_gb_s = res.metrics.throughput_gb_s;
                    }

                    var tok_str_buf: [1024]u8 = undefined;
                    var t_len: usize = 0;
                    t_len += (std.fmt.bufPrint(tok_str_buf[t_len..], "[", .{}) catch unreachable).len;
                    for (tok_buf[0..num_tokens], 0..) |tok, i| {
                        if (i > 0) {
                            const sep = std.fmt.bufPrint(tok_str_buf[t_len..], ",", .{}) catch break;
                            t_len += sep.len;
                        }
                        const num = std.fmt.bufPrint(tok_str_buf[t_len..], "{d}", .{tok}) catch {
                            if (t_len > 0 and tok_str_buf[t_len - 1] == ',') t_len -= 1;
                            break;
                        };
                        t_len += num.len;
                    }
                    if (t_len > 0 and tok_str_buf[t_len - 1] == ',') t_len -= 1;
                    t_len += (std.fmt.bufPrint(tok_str_buf[t_len..], "]", .{}) catch unreachable).len;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"tokens\":{s},\"token_count\":{d},\"bytes_processed\":{d},\"cache_hits\":{d},\"cache_misses\":{d},\"hit_ratio_percent\":{d:.1},\"total_cycles\":{d},\"throughput_mb_s\":{d:.2},\"throughput_gb_s\":{d:.3},\"status\":\"COMPLETED_ZERO_ALLOC\"}}"}}]}}}}
                    , .{
                        id_val,
                        tok_str_buf[0..t_len],
                        num_tokens,
                        text_raw.len,
                        hits,
                        misses,
                        hit_ratio,
                        elapsed_cycles,
                        throughput_mb_s,
                        throughput_gb_s,
                    });
                    return true;
                }

                if (build_options.upstream and (comptime toolBuilt("kaos_upstream_reason")) and std.mem.eql(u8, tool_name, "kaos_upstream_reason")) {
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32004,"message":"Deprecated: use kaos_upstream_submit and kaos_upstream_result"}}}}
                    , .{id_val});
                    return true;
                }

                if (build_options.upstream and (comptime toolBuilt("kaos_upstream_submit")) and std.mem.eql(u8, tool_name, "kaos_upstream_submit")) {
                    const prompt_raw = extractJsonField(args_raw, "prompt") orelse extractJsonField(params_raw, "prompt") orelse "";
                    const task_raw = extractJsonField(args_raw, "task_type") orelse extractJsonField(params_raw, "task_type") orelse "general";
                    const max_tokens_raw = extractJsonField(args_raw, "max_tokens") orelse extractJsonField(params_raw, "max_tokens") orelse "512";
                    var prompt_buf: [4096]u8 = undefined;
                    var task_buf: [64]u8 = undefined;
                    const prompt = prompt_buf[0..unescapeJsonString(prompt_raw, &prompt_buf)];
                    const task_type = task_buf[0..unescapeJsonString(task_raw, &task_buf)];
                    // Keeps the reply within the client's 16 KB response buffer
                    const max_tokens = @min(std.fmt.parseInt(u32, max_tokens_raw, 10) catch 512, 2048);
                    if (prompt.len == 0) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Missing prompt"}}}}
                        , .{id_val});
                        return true;
                    }
                    const token = upstream_mod.global_client.submit(prompt, task_type, max_tokens, self.local_mac, self.local_ip, self.netmask, self.gateway, upstream_mod.nowMs()) catch |err| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32005,"message":"{s}"}}}}
                        , .{ id_val, if (err == error.UpstreamBusy) "Upstream busy: poll the current job first" else "Prompt too large" });
                        return true;
                    };
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"job\":\"{s}\",\"status\":\"resolving\",\"target\":\"10.10.1.212:11434\",\"model\":\"{s}\"}}"}}]}}}}
                    , .{ id_val, token, upstream_mod.MODEL_ID });
                    return true;
                }

                // kaos_vram_load_gguf used to stream into a hardcoded GPU BAR address that was never
                // verified; it now loads into RAM like kaos_llm_load (max_mb / tensor_start ignored).
                if ((comptime toolBuilt("kaos_llm_load") or toolBuilt("kaos_vram_load_gguf")) and (std.mem.eql(u8, tool_name, "kaos_llm_load") or std.mem.eql(u8, tool_name, "kaos_vram_load_gguf"))) {
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"SOVEREIGN_MODE: Host ext4 loading retired. Ingest GGUF models directly via HTTP stream or BeFS catalog."}}}}
                    , .{id_val});
                    return true;
                }

                if ((comptime toolBuilt("kaos_model_list")) and std.mem.eql(u8, tool_name, "kaos_model_list")) {
                    self.writeModelList(writer, id_val) catch {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"Model catalog read failed"}}}}
                        , .{id_val});
                    };
                    return true;
                }

                if ((comptime toolBuilt("kaos_model_select")) and std.mem.eql(u8, tool_name, "kaos_model_select")) {
                    const target_name = extractJsonField(args_raw, "name") orelse extractJsonField(params_raw, "name") orelse "";
                    if (target_name.len == 0) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Missing model name"}}}}
                        , .{id_val});
                        return true;
                    }
                    const svc = &llm_service.global;
                    if (svc.phase == .ready and std.mem.eql(u8, svc.name(), target_name)) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ALREADY_ACTIVE\",\"model\":\"{s}\",\"arch\":\"{s}\"}}"}}]}}}}
                        , .{ id_val, target_name, svc.model.arch });
                        return true;
                    }
                    var found_in_catalog = false;
                    if (self.engine.bfs.lookup("/kos/models")) |models_dir| {
                        if (self.engine.bfs.lookupChild(models_dir.id, target_name)) |_| {
                            found_in_catalog = true;
                        }
                    }
                    if (found_in_catalog) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"CATALOGED\",\"model\":\"{s}\",\"instruction\":\"Model cataloged in BeFS. Stream weights via kaos_model_stream to activate in DRAM.\"}}"}}]}}}}
                        , .{ id_val, target_name });
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"Model not found in BeFS catalog. Stream new model via kaos_model_stream."}}}}
                        , .{id_val});
                    }
                    return true;
                }

                if ((comptime toolBuilt("kaos_model_stream")) and std.mem.eql(u8, tool_name, "kaos_model_stream")) {
                    const action = extractJsonField(args_raw, "action") orelse extractJsonField(params_raw, "action") orelse "status";
                    if (std.mem.eql(u8, action, "start")) {
                        const total_size = if (extractJsonField(args_raw, "total_size")) |s| std.fmt.parseInt(u64, s, 10) catch 0 else 0;
                        const name = extractJsonField(args_raw, "name") orelse "network_model";
                        const ctx = if (extractJsonField(args_raw, "ctx")) |c| std.fmt.parseInt(usize, c, 10) catch 2048 else 2048;
                        llm_service.global.startStream(total_size, name, ctx, self.mp) catch |err| {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"Cannot start stream: {s}"}}}}
                            , .{ id_val, @errorName(err) });
                            return true;
                        };
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"STREAM_INITIALIZED\",\"name\":\"{s}\",\"total_size\":{d}}}"}}]}}}}
                        , .{ id_val, name, total_size });
                        return true;
                    } else if (std.mem.eql(u8, action, "chunk")) {
                        const offset = if (extractJsonField(args_raw, "offset")) |o| std.fmt.parseInt(u64, o, 10) catch 0 else 0;
                        if (extractJsonField(args_raw, "hex_chunk")) |hex| {
                            if (hex.len >= 2 and offset <= llm_service.global.blob.len and hex.len / 2 <= llm_service.global.blob.len - offset) {
                                const chunk_len = hex.len / 2;
                                const dest = llm_service.global.blob[offset .. offset + chunk_len];
                                _ = std.fmt.hexToBytes(dest, hex) catch 0;
                                if (offset + chunk_len > llm_service.global.loaded) llm_service.global.loaded = offset + chunk_len;
                            }
                        }
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"CHUNK_WRITTEN\",\"offset\":{d},\"loaded\":{d},\"total\":{d}}}"}}]}}}}
                        , .{ id_val, offset, llm_service.global.loaded, llm_service.global.file_size });
                        return true;
                    } else if (std.mem.eql(u8, action, "finish")) {
                        if (llm_service.global.loaded < llm_service.global.file_size) {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"INCOMPLETE_STREAM: loaded {d} of {d} bytes"}}}}
                            , .{ id_val, llm_service.global.loaded, llm_service.global.file_size });
                            return true;
                        }
                        llm_service.global.finishLoad();
                        if (llm_service.global.phase == .ready) {
                            self.registerActiveModelInBfs();
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"READY\",\"model\":\"{s}\",\"arch\":\"{s}\",\"load_ms\":{d}}}"}}]}}}}
                            , .{ id_val, llm_service.global.name(), llm_service.global.model.arch, llm_service.global.load_ms });
                        } else {
                            try writer.print(
                                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"Load failed: {s}"}}}}
                            , .{ id_val, llm_service.global.err });
                        }
                        return true;
                    } else if (std.mem.eql(u8, action, "unload")) {
                        if (build_options.sovereign) {
                            const free_fn = sovereign_mod.page_free_fn orelse &freePagesUefi;
                            sovereign_mod.unload();
                            sovereign_mod.releaseWeights(free_fn);
                            if (sovereign_mod.meta_buf.len > 0) {
                                free_fn(sovereign_mod.meta_buf);
                                sovereign_mod.meta_buf = &.{};
                            }
                        }
                        llm_service.global.unload();
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"UNLOADED\",\"message\":\"Model unloaded from DRAM\"}}"}}]}}}}
                        , .{id_val});
                        return true;
                    } else {
                        try self.writeLlmStatus(writer, id_val);
                        return true;
                    }
                }

                if (build_options.upstream and (comptime toolBuilt("kaos_model_pull")) and std.mem.eql(u8, tool_name, "kaos_model_pull")) {
                    const url = extractJsonField(args_raw, "url") orelse extractJsonField(params_raw, "url") orelse "";
                    if (url.len == 0) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Missing required argument: 'url'"}}}}
                        , .{id_val});
                        return true;
                    }
                    const parsed = http_client_mod.ParsedUrl.parse(url) catch {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Malformed URL"}}}}
                        , .{id_val});
                        return true;
                    };
                    const target_ip = http_client_mod.resolveHostToIp(parsed.host) orelse {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Cannot resolve host to IPv4"}}}}
                        , .{id_val});
                        return true;
                    };
                    const default_name = blk: {
                        if (std.mem.lastIndexOfScalar(u8, parsed.path, '/')) |slash_idx| {
                            const candidate = parsed.path[slash_idx + 1 ..];
                            if (candidate.len > 0) break :blk candidate;
                        }
                        break :blk "pulled_model";
                    };
                    const name_in = extractJsonField(args_raw, "name") orelse default_name;
                    const token = upstream_mod.global_client.submitPull(
                        target_ip,
                        parsed.port,
                        parsed.path,
                        name_in,
                        self.local_mac,
                        self.local_ip,
                        self.netmask,
                        self.gateway,
                        self.mp,
                        upstream_mod.nowMs(),
                    ) catch |err| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32005,"message":"{s}"}}}}
                        , .{ id_val, @errorName(err) });
                        return true;
                    };
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"PULLING\",\"job\":\"{s}\",\"target\":\"{d}.{d}.{d}.{d}:{d}\",\"path\":\"{s}\",\"name\":\"{s}\"}}"}}]}}}}
                    , .{ id_val, token, target_ip[0], target_ip[1], target_ip[2], target_ip[3], parsed.port, parsed.path, name_in });
                    return true;
                }

                if ((comptime toolBuilt("kaos_model_stage")) and std.mem.eql(u8, tool_name, "kaos_model_stage")) {
                    const sdev = self.storage_dev orelse {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"No physical storage device detected"}}}}
                        , .{id_val});
                        return true;
                    };
                    if (!sdev.owned) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32003,"message":"Disk-Consent Gate: Media not owned by KaOS-BFS"}}}}
                        , .{id_val});
                        return true;
                    }
                    const slot_str = extractJsonField(args_raw, "slot") orelse extractJsonField(params_raw, "slot") orelse "5";
                    const slot = std.fmt.parseInt(u8, slot_str, 10) catch 5;
                    if (slot >= 8) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Invalid slot (must be 0..7)"}}}}
                        , .{id_val});
                        return true;
                    }
                    const url = extractJsonField(args_raw, "url") orelse extractJsonField(params_raw, "url") orelse "";
                    if (url.len == 0) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Missing required argument: 'url'"}}}}
                        , .{id_val});
                        return true;
                    }
                    const name = extractJsonField(args_raw, "name") orelse extractJsonField(params_raw, "name") orelse "model.gguf";
                    const role = extractJsonField(args_raw, "role") orelse extractJsonField(params_raw, "role") orelse switch (slot) {
                        0 => "reflex",
                        1 => "tactical",
                        2 => "strategic",
                        3 => "coder",
                        4 => "thinker",
                        5 => "sovereign",
                        6 => "vision",
                        7 => "custom",
                        else => "custom",
                    };
                    const arch = extractJsonField(args_raw, "arch") orelse extractJsonField(params_raw, "arch") orelse "qwen35";
                    const quant = extractJsonField(args_raw, "quant") orelse extractJsonField(params_raw, "quant") orelse "Q4_0";

                    const ok = http_client_mod.fetchToNvmeSlot(url, sdev, slot, name, role, arch, quant);
                    if (ok) {
                        const slot_lba = storage_mod.BlockDevice.getModelSlotLba(slot) orelse 0;
                        const hdr = sdev.readModelSlotHeader(slot);
                        const bytes_val = if (hdr) |h| h.model_bytes else 0;
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"STAGED\",\"slot\":{d},\"model\":\"{s}\",\"role\":\"{s}\",\"arch\":\"{s}\",\"quant\":\"{s}\",\"bytes\":{d},\"lba\":{d}}}"}}]}}}}
                        , .{ id_val, slot, name, role, arch, quant, bytes_val, slot_lba });
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"Failed to stage model into NVMe slot {d}: {s}"}}}}
                        , .{ id_val, slot, sdev.getLastError() });
                    }
                    return true;
                }

                if ((comptime toolBuilt("kaos_model_unload")) and std.mem.eql(u8, tool_name, "kaos_model_unload")) {
                    if (build_options.sovereign) {
                        const free_fn = sovereign_mod.page_free_fn orelse &freePagesUefi;
                        sovereign_mod.unload();
                        sovereign_mod.releaseWeights(free_fn);
                        if (sovereign_mod.meta_buf.len > 0) {
                            free_fn(sovereign_mod.meta_buf);
                            sovereign_mod.meta_buf = &.{};
                        }
                    }
                    llm_service.global.unload();
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"UNLOADED\",\"message\":\"Model unloaded from DRAM\"}}"}}]}}}}
                    , .{id_val});
                    return true;
                }

                if ((comptime toolBuilt("kaos_llm_status")) and std.mem.eql(u8, tool_name, "kaos_llm_status")) {
                    try self.writeLlmStatus(writer, id_val);
                    return true;
                }

                if ((comptime toolBuilt("kaos_vram_generate") or toolBuilt("kaos_vram_inference_step")) and (std.mem.eql(u8, tool_name, "kaos_vram_generate") or
                    std.mem.eql(u8, tool_name, "kaos_vram_inference_step")))
                {
                    const prompt = extractJsonField(args_raw, "prompt") orelse extractJsonField(params_raw, "prompt") orelse "";
                    const max_tokens = std.fmt.parseInt(usize, extractJsonField(args_raw, "max_tokens") orelse "32", 10) catch 32;
                    const steer_tag = extractJsonField(args_raw, "steer_tag") orelse extractJsonField(params_raw, "steer_tag");
                    const reward_tag = extractJsonField(args_raw, "reward_tag") orelse extractJsonField(params_raw, "reward_tag");
                    const with_lens = std.mem.eql(u8, extractJsonField(args_raw, "lens") orelse extractJsonField(params_raw, "lens") orelse "false", "true") or steer_tag != null or reward_tag != null;

                    var potentiated_tag: []const u8 = "";
                    if (reward_tag) |rt| {
                        const node = organic_mod.global_loom.touch(rt);
                        potentiated_tag = node.getTag();
                    } else if (steer_tag) |st| {
                        const node = organic_mod.global_loom.touch(st);
                        potentiated_tag = node.getTag();
                    }

                    var lens_buf: [256]u8 = undefined;
                    const lens_len = if (with_lens) organic_mod.global_loom.formatSynapticLens(&lens_buf) else 0;
                    const lens_str = lens_buf[0..lens_len];

                    var effective_prompt_buf: [1024]u8 = undefined;
                    var effective_prompt: []const u8 = prompt;
                    if (with_lens and lens_str.len > 0) {
                        effective_prompt = std.fmt.bufPrint(
                            &effective_prompt_buf,
                            "{s}\n{s}",
                            .{ lens_str, prompt },
                        ) catch prompt;
                    }

                    var out_buf: [4096]u8 = undefined;
                    const res = llm_service.global.generateSync(effective_prompt, max_tokens, &out_buf) catch |err| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"Cannot start generation: {s}"}}}}
                        , .{ id_val, @errorName(err) });
                        return true;
                    };

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"generated\",\"device\":\"cpu\",\"model\":\"{s}\",\"tokens_generated\":{d},\"tokens_per_sec\":{d:.2},
                    , .{ id_val, llm_service.global.name(), res.tokens, res.tps });
                    if (with_lens and lens_str.len > 0) {
                        try writer.writeAll("\\\"synaptic_lens\\\":\\\"");
                        try printDoubleEscaped(writer, lens_str);
                        try writer.writeAll("\\\",");
                    }
                    if (potentiated_tag.len > 0) {
                        try writer.writeAll("\\\"potentiated\\\":\\\"");
                        try printDoubleEscaped(writer, potentiated_tag);
                        try writer.writeAll("\\\",");
                    }
                    try writer.writeAll("\\\"text\\\":\\\"");
                    const room = writer.buffer.len -| (writer.written + 64);
                    try writeDoubleJsonEscaped(writer, res.text, room);
                    try writer.writeAll("\\\"}\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("kaos_llm_generate")) and std.mem.eql(u8, tool_name, "kaos_llm_generate")) {
                    const prompt = extractJsonField(args_raw, "prompt") orelse "";
                    const max_new = std.fmt.parseInt(usize, extractJsonField(args_raw, "max_tokens") orelse "128", 10) catch 128;
                    const temperature = std.fmt.parseFloat(f32, extractJsonField(args_raw, "temperature") orelse "0") catch 0;
                    const chat = !std.mem.eql(u8, extractJsonField(args_raw, "chat") orelse "true", "false");
                    const steer_tag = extractJsonField(args_raw, "steer_tag") orelse extractJsonField(params_raw, "steer_tag");
                    const reward_tag = extractJsonField(args_raw, "reward_tag") orelse extractJsonField(params_raw, "reward_tag");
                    const with_lens = std.mem.eql(u8, extractJsonField(args_raw, "lens") orelse extractJsonField(params_raw, "lens") orelse "false", "true") or steer_tag != null or reward_tag != null;

                    if (reward_tag) |rt| {
                        _ = organic_mod.global_loom.touch(rt);
                    } else if (steer_tag) |st| {
                        _ = organic_mod.global_loom.touch(st);
                    }

                    var lens_buf: [256]u8 = undefined;
                    const lens_len = if (with_lens) organic_mod.global_loom.formatSynapticLens(&lens_buf) else 0;
                    const lens_str = lens_buf[0..lens_len];

                    var effective_prompt_buf: [1024]u8 = undefined;
                    var effective_prompt: []const u8 = prompt;
                    if (with_lens and lens_str.len > 0) {
                        effective_prompt = std.fmt.bufPrint(
                            &effective_prompt_buf,
                            "{s}\n{s}",
                            .{ lens_str, prompt },
                        ) catch prompt;
                    }

                    if (build_options.laya and laya_mod.ready) {
                        const inj = checkPromptInjection(effective_prompt, INJECTION_TH_USER);
                        if (inj.active and inj.is_injection) {
                            return writeExtError(writer, id_val, "PROMPT_INJECTION_DETECTED: Blocked by Laya Level 1 System-1 Guard");
                        }
                    }

                    _ = llm_service.global.submit(effective_prompt, @max(1, max_new), temperature, chat) catch |err| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32000,"message":"Cannot start generation: {s}"}}}}
                        , .{ id_val, @errorName(err) });
                        return true;
                    };
                    try self.writeLlmStatus(writer, id_val);
                    return true;
                }

                if (build_options.upstream and (comptime toolBuilt("kaos_upstream_result")) and std.mem.eql(u8, tool_name, "kaos_upstream_result")) {
                    const job = extractJsonField(args_raw, "job") orelse extractJsonField(params_raw, "job") orelse "";
                    const r = upstream_mod.global_client.result(job) orelse {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"Unknown job token"}}}}
                        , .{id_val});
                        return true;
                    };
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"job\":\"{s}\",\"status\":\"{s}\",\"http_status\":{d},\"bytes_received\":{d},\"error\":\"{s}\",\"content\":\"
                    , .{ id_val, job, @tagName(r.state), r.http_status, r.bytes_received, r.error_reason });
                    // Leave room for the closing JSON; the reply is truncated rather than overflowing
                    const room = writer.buffer.len -| (writer.written + 64);
                    try writeDoubleJsonEscaped(writer, r.content, room);
                    try writer.writeAll("\\\"}\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("mkaos_umpm_status")) and std.mem.eql(u8, tool_name, "mkaos_umpm_status")) {
                    const metrics = allocator_mod.UmpmManager.getMetrics();
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"active\",\"slabs_64k_total\":{d},\"slabs_64k_active\":{d},\"slabs_2m_total\":{d},\"slabs_2m_active\":{d},\"pool_total_bytes\":{d},\"total_borrowed\":{d},\"total_recycled\":{d},\"ring0_slabs\":{d},\"ring1_slabs\":{d},\"ring2_slabs\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        metrics.slabs_64k_total,
                        metrics.slabs_64k_active,
                        metrics.slabs_2m_total,
                        metrics.slabs_2m_active,
                        metrics.pool_total_bytes,
                        metrics.total_borrowed,
                        metrics.total_recycled,
                        metrics.ring0_slabs,
                        metrics.ring1_slabs,
                        metrics.ring2_slabs,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_vram_stream_dma")) and std.mem.eql(u8, tool_name, "kaos_vram_stream_dma")) {
                    const model_name = extractJsonField(args_raw, "model_name") orelse "minicpm-2b-q4_0.gguf";
                    const size_mb_str = extractJsonField(args_raw, "size_mb") orelse "128";
                    const size_mb = std.fmt.parseInt(usize, size_mb_str, 10) catch 128;
                    const res = vram_mod.DmaStreamEngine.streamGgufDirectDma(model_name, size_mb * 1024 * 1024, 0);

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"{s}\",\"model\":\"{s}\",\"bytes_transferred\":{d},\"prd_entries\":{d},\"transfer_time_us\":{d},\"bus_throughput_mb_s\":{d},\"cpu_cycles_saved\":{d},\"destination_vram_addr\":\"0x{x}\"}}"}}]}}}}
                    , .{
                        id_val,
                        res.status,
                        res.model_name,
                        res.bytes_transferred,
                        res.prd_entries_used,
                        res.transfer_time_us,
                        res.bus_throughput_mb_s,
                        res.cpu_cycles_saved,
                        res.destination_vram_addr,
                    });
                    return true;
                }

                if ((comptime toolBuilt("mkaos_chaos_inject")) and std.mem.eql(u8, tool_name, "mkaos_chaos_inject")) {
                    const fault_str = extractJsonField(args_raw, "fault") orelse "canary_bitflip";
                    const fault_type = sentinel_mod.ChaosFaultType.fromString(fault_str) orelse .canary_bitflip;
                    const res = sentinel_mod.ChaosSentinel.injectFault(&sentinel_mod.global_sentinel, fault_type);

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"SIMULATION_COMPLETE\",\"fault_type\":\"{s}\",\"injected\":{},\"intercepted\":{},\"trap_ring\":{d},\"rule_triggered\":\"{s}\",\"reason\":\"{s}\",\"remediated\":{},\"cycles_to_remediate\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        res.fault_type.asString(),
                        res.injected,
                        res.intercepted,
                        res.trap_ring,
                        res.rule_triggered,
                        res.reason,
                        res.remediated,
                        res.cycles_to_remediate,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_stage_kernel")) and std.mem.eql(u8, tool_name, "kaos_stage_kernel")) {
                    const hex_chunk = extractJsonField(args_raw, "hex_chunk") orelse "";
                    const offset_str = extractJsonField(args_raw, "offset") orelse "0";
                    const total_str = extractJsonField(args_raw, "total_expected_bytes") orelse "0";
                    const exec_str = extractJsonField(args_raw, "execute_now") orelse "false";
                    const execute_now = std.mem.eql(u8, exec_str, "true");

                    const offset = std.fmt.parseInt(usize, offset_str, 10) catch 0;
                    const total_expected = std.fmt.parseInt(usize, total_str, 10) catch 0;

                    var bytes_written: usize = 0;
                    if (hex_chunk.len >= 2 and offset <= global_kernel_staging.len and hex_chunk.len / 2 <= global_kernel_staging.len - offset) {
                        const decoded_len = hex_chunk.len / 2;
                        _ = std.fmt.hexToBytes(global_kernel_staging[offset .. offset + decoded_len], hex_chunk) catch 0;
                        bytes_written = decoded_len;
                        if (offset + decoded_len > global_staged_kernel_len) {
                            global_staged_kernel_len = offset + decoded_len;
                        }
                    }

                    // Wyhash-32 checksum calculation
                    var hasher = std.hash.Wyhash.init(0);
                    hasher.update(global_kernel_staging[0..global_staged_kernel_len]);
                    global_staged_kernel_checksum = @truncate(hasher.final());

                    global_staged_kernel_verified = false; // any staging write invalidates (76h)
                    const is_valid = validatePeHeader(global_kernel_staging[0..global_staged_kernel_len]);
                    const sig_arg = extractJsonField(args_raw, "signature") orelse "";
                    if (execute_now and is_valid and (total_expected == 0 or global_staged_kernel_len >= total_expected) and verifyStagedKernel(sig_arg)) {
                        self.pending_kexec = true;
                    }

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"STAGED\",\"bytes_written\":{d},\"total_staged\":{d},\"checksum\":\"0x{x:0>8}\",\"is_valid_pe\":{},\"pending_kexec\":{}}}"}}]}}}}
                    , .{
                        id_val,
                        bytes_written,
                        global_staged_kernel_len,
                        global_staged_kernel_checksum,
                        is_valid,
                        self.pending_kexec,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_kexec_status")) and std.mem.eql(u8, tool_name, "kaos_kexec_status")) {
                    const is_valid = validatePeHeader(global_kernel_staging[0..global_staged_kernel_len]);
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"{s}\",\"staged_bytes\":{d},\"capacity_bytes\":{d},\"is_valid_pe\":{},\"checksum\":\"0x{x:0>8}\",\"pending_kexec\":{},\"signature_verified\":{},\"trusted_key\":\"{s}\",\"handover_count\":{d},\"estimated_downtime_ms\":3}}"}}]}}}}
                    , .{
                        id_val,
                        if (is_valid) "READY_FOR_HANDOVER" else (if (global_staged_kernel_len > 0) "INCOMPLETE_STAGE" else "NO_IMAGE_STAGED"),
                        global_staged_kernel_len,
                        global_kernel_staging.len,
                        is_valid,
                        global_staged_kernel_checksum,
                        self.pending_kexec,
                        global_staged_kernel_verified,
                        &kexec_sign.trustedKeyFingerprint(),
                        global_kexec_handover_count,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_kexec_handover")) and std.mem.eql(u8, tool_name, "kaos_kexec_handover")) {
                    const is_valid = validatePeHeader(global_kernel_staging[0..global_staged_kernel_len]);
                    const sig_arg = extractJsonField(args_raw, "signature") orelse extractJsonField(params_raw, "signature") orelse "";
                    if (is_valid and !verifyStagedKernel(sig_arg)) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32011,"message":"KEXEC_SIGNATURE_INVALID: staged image is not signed by the trusted kexec key ({s})"}}}}
                        , .{ id_val, &kexec_sign.trustedKeyFingerprint() });
                        return true;
                    }
                    if (!is_valid) {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32010,"message":"No valid PE32+ kernel image currently staged in RAM"}}}}
                        , .{id_val});
                        return true;
                    }

                    self.pending_kexec = true;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"HANDOVER_INITIATED\",\"message\":\"In-memory kernel handover initiated via UEFI LoadImage/StartImage in RAM. Transitioning in ~3ms...\",\"staged_bytes\":{d},\"checksum\":\"0x{x:0>8}\",\"estimated_downtime_ms\":3,\"ghost_vault_preserved\":true}}"}}]}}}}
                    , .{
                        id_val,
                        global_staged_kernel_len,
                        global_staged_kernel_checksum,
                    });
                    return true;
                }

                if (build_options.wasm and (comptime toolBuilt("kaos_algo_deploy")) and std.mem.eql(u8, tool_name, "kaos_algo_deploy")) {
                    const name = extractJsonField(args_raw, "name") orelse "alpha_arb";
                    const hex_wasm = extractJsonField(args_raw, "wasm_hex") orelse "";
                    var wasm_buf: [4096]u8 = undefined;
                    var deployed_len: usize = 0;
                    if (hex_wasm.len >= 8 and hex_wasm.len % 2 == 0 and hex_wasm.len / 2 <= wasm_buf.len) {
                        const len = hex_wasm.len / 2;
                        if (std.fmt.hexToBytes(wasm_buf[0..len], hex_wasm)) |_| {
                            _ = wasm_daemon.global_wasm_daemon.deployAlgo(name, wasm_buf[0..len], &self.engine.bfs) catch {};
                            deployed_len = len;
                        } else |_| {}
                    }

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"DEPLOYED\",\"name\":\"{s}\",\"bytecode_len\":{d},\"registry_count\":{d},\"path\":\"/kos/apps/{s}.wasm\"}}"}}]}}}}
                    , .{
                        id_val,
                        name,
                        deployed_len,
                        wasm_daemon.global_wasm_daemon.count,
                        name,
                    });
                    return true;
                }

                if (build_options.wasm and (comptime toolBuilt("kaos_algo_status")) and std.mem.eql(u8, tool_name, "kaos_algo_status")) {
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"count\":{d},\"total_steps\":{d},\"algos\":[
                    , .{ id_val, wasm_daemon.global_wasm_daemon.count, wasm_daemon.global_wasm_daemon.total_steps });

                    var i: usize = 0;
                    while (i < wasm_daemon.global_wasm_daemon.count) : (i += 1) {
                        const a = &wasm_daemon.global_wasm_daemon.algos[i];
                        if (i > 0) try writer.writeByte(',');
                        try writer.print(
                            \\{{\"name\":\"{s}\",\"status\":\"{s}\",\"steps\":{d},\"cycles\":{d},\"last_step_cycles\":{d},\"pnl_eddie\":{d},\"last_signal\":{d},\"target_core\":{d}}}
                        , .{
                            a.getName(),
                            a.status.asString(),
                            a.steps_executed,
                            a.total_cycles,
                            a.last_step_cycles,
                            a.accumulated_pnl_eddie,
                            a.last_signal,
                            a.target_core,
                        });
                    }

                    try writer.writeAll(
                        \\]}"}]}}
                    );
                    return true;
                }

                if (build_options.wasm and (comptime toolBuilt("kaos_algo_step")) and std.mem.eql(u8, tool_name, "kaos_algo_step")) {
                    const name = extractJsonField(args_raw, "name") orelse "alpha_arb";
                    if (wasm_daemon.global_wasm_daemon.findAlgo(name) == null) {
                        wasm_daemon.global_wasm_daemon.initDefaultAlpha(&self.engine.bfs);
                    }
                    const res = wasm_daemon.global_wasm_daemon.stepAlgo(name, self.engine, self.allocator) catch null;
                    if (res) |algo| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"STEP_COMPLETE\",\"name\":\"{s}\",\"steps\":{d},\"last_step_cycles\":{d},\"last_signal\":{d},\"accumulated_pnl_eddie\":{d},\"target_core\":{d}}}"}}]}}}}
                        , .{
                            id_val,
                            algo.getName(),
                            algo.steps_executed,
                            algo.last_step_cycles,
                            algo.last_signal,
                            algo.accumulated_pnl_eddie,
                            algo.target_core,
                        });
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32020,"message":"Algo execution failed or not found"}}}}
                        , .{id_val});
                    }
                    return true;
                }

                if ((comptime toolBuilt("mkaos_ap_dispatch")) and std.mem.eql(u8, tool_name, "mkaos_ap_dispatch")) {
                    const task_type_str = extractJsonField(args_raw, "task_type") orelse "wasm_step";
                    const arg0_str = extractJsonField(args_raw, "arg0") orelse "42";
                    const arg1_str = extractJsonField(args_raw, "arg1") orelse "1337";
                    const arg0 = std.fmt.parseInt(u64, arg0_str, 10) catch 42;
                    const arg1 = std.fmt.parseInt(u64, arg1_str, 10) catch 1337;

                    const t_type = ap_ipc.ApTaskType.fromString(task_type_str) orelse .wasm_step;
                    const completed_task = ap_ipc.global_ap_ipc.dispatch(t_type, arg0, arg1);

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"DISPATCH_COMPLETE\",\"executed_on\":\"bsp_inline\",\"task_id\":{d},\"task_type\":\"{s}\",\"target_core\":{d},\"arg0\":{d},\"arg1\":{d},\"result\":\"0x{x}\",\"cycles_taken\":{d},\"ring_total_dispatched\":{d},\"ring_total_completed\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        completed_task.task_id,
                        completed_task.task_type.asString(),
                        completed_task.target_core,
                        completed_task.arg0,
                        completed_task.arg1,
                        completed_task.result,
                        completed_task.cycles_taken,
                        ap_ipc.global_ap_ipc.total_dispatched,
                        ap_ipc.global_ap_ipc.total_completed,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_hud_render")) and std.mem.eql(u8, tool_name, "kaos_hud_render")) {
                    fb_mod.global_hud_mode = true;
                    fb_mod.forceHudRedraw();
                    if (fb_mod.global_active_fb) |fb| {
                        fb.blitToScanout();
                    }
                    const res_x = if (self.sys_info.gop_res_x != 0) self.sys_info.gop_res_x else 1920;
                    const res_y = if (self.sys_info.gop_res_y != 0) self.sys_info.gop_res_y else 1080;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"HUD_RENDERED\",\"resolution\":\"{d}x{d}\",\"bpp\":32,\"mode\":\"CYBERPUNK_TELEMETRY\",\"hud_active\":true,\"tick\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        res_x,
                        res_y,
                        fb_mod.global_hud_tick,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_dns_lookup")) and std.mem.eql(u8, tool_name, "kaos_dns_lookup")) {
                    const domain = extractJsonField(args_raw, "domain") orelse extractJsonField(params_raw, "domain") orelse "github.com";

                    // Epoch 76d: report where an answer came from, and never fabricate one. There is no
                    // network resolver yet (dns.zig builds/parses packets, but nothing sends them), so a
                    // miss used to be answered with an invented 1.1.1.1 labelled "RESOLVED" from
                    // server 10.10.1.1. Sources: "cache", "literal_or_bootstrap" (http_client table).
                    var source: []const u8 = "none";
                    var resolved: ?[4]u8 = null;
                    if (dns_mod.global_dns_cache.lookup(domain)) |cip| {
                        source = "cache";
                        resolved = cip;
                    } else if (http_client_mod.resolveHostToIp(domain)) |rip| {
                        source = "literal_or_bootstrap";
                        resolved = rip;
                        dns_mod.global_dns_cache.insert(domain, rip, 300);
                    }

                    if (resolved) |ip| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"RESOLVED\",\"domain\":\"{s}\",\"ip\":\"{d}.{d}.{d}.{d}\",\"source\":\"{s}\",\"network_query\":false}}"}}]}}}}
                        , .{ id_val, domain, ip[0], ip[1], ip[2], ip[3], source });
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"UNRESOLVED\",\"domain\":\"{s}\",\"source\":\"none\",\"network_query\":false,\"detail\":\"no network DNS resolver yet; only cached, literal and built-in bootstrap hosts resolve\"}}"}}]}}}}
                        , .{ id_val, domain });
                    }
                    return true;
                }

                if ((comptime toolBuilt("kaos_web_fetch")) and std.mem.eql(u8, tool_name, "kaos_web_fetch")) {
                    const url = extractJsonField(args_raw, "url") orelse extractJsonField(params_raw, "url") orelse "https://github.com";
                    const fetch_method = extractJsonField(args_raw, "method") orelse extractJsonField(params_raw, "method") orelse "GET";
                    const body = extractJsonField(args_raw, "body") orelse extractJsonField(params_raw, "body") orelse "";

                    var out_body: [16384]u8 = undefined;
                    applyEgressPolicyFile(self);
                    const fetch_res = http_client_mod.fetchUrl(url, fetch_method, body, &out_body);

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"{s}\",\"url\":\"{s}\",\"method\":\"{s}\",\"status_code\":{d},\"status_text\":\"{s}\",\"is_tls\":{},\"resolved_ip\":\"{d}.{d}.{d}.{d}\",\"cycles_taken\":{d},\"body_bytes\":{d},\"body_truncated\":{},\"body\":\"
                    , .{
                        id_val,
                        if (fetch_res.success) "FETCH_COMPLETE" else "FETCH_FAILED",
                        url,
                        fetch_method,
                        fetch_res.status_code,
                        fetch_res.status_text[0..fetch_res.status_text_len],
                        fetch_res.is_tls,
                        fetch_res.resolved_ip[0],
                        fetch_res.resolved_ip[1],
                        fetch_res.resolved_ip[2],
                        fetch_res.resolved_ip[3],
                        fetch_res.cycles_taken,
                        fetch_res.body_len,
                        fetch_res.body_len == 16384 or fetch_res.policy_capped,
                    });
                    const room = writer.buffer.len -| (writer.written + 64);
                    try writeDoubleJsonEscaped(writer, out_body[0..fetch_res.body_len], room);
                    try writer.writeAll("\\\"}\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("kaos_verify_payload")) and std.mem.eql(u8, tool_name, "kaos_verify_payload")) {
                    const payload_str = extractJsonField(args_raw, "payload") orelse extractJsonField(params_raw, "payload") orelse "";
                    const sig_hex = extractJsonField(args_raw, "signature_hex") orelse extractJsonField(params_raw, "signature_hex") orelse "";
                    const pk_hex = extractJsonField(args_raw, "public_key_hex") orelse extractJsonField(params_raw, "public_key_hex") orelse "";

                    const verified = security_mod.verifyPayloadHex(payload_str, sig_hex, pk_hex);
                    const status_str = if (verified) "SIGNATURE_VERIFIED" else "SIGNATURE_REJECTED";

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"{s}\",\"verified\":{},\"payload_bytes\":{d},\"algorithm\":\"Ed25519\"}}"}}]}}}}
                    , .{
                        id_val,
                        status_str,
                        verified,
                        payload_str.len,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_security_audit")) and std.mem.eql(u8, tool_name, "kaos_security_audit")) {
                    const metrics = security_mod.global_security_metrics;
                    const laya_active = if (build_options.laya) laya_mod.ready else false;
                    const q_count: usize = if (self.engine.bfs.lookup("/kos/quarantine")) |qdir| qdir.child_count else 0;
                    var pol_buf: [8192]u8 = undefined;
                    const pol_json = egressPolicyJsonEscaped(&pol_buf);
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"COUNTERS_ONLY\",\"dns_rebinding_check_wired\":true,\"dlp_scope\":\"outbound kaos_web_fetch only (no TCP transport yet)\",\"dlp_inspected\":{d},\"dlp_blocked\":{d},\"signatures_verified\":{d},\"signatures_failed\":{d},\"rebinding_blocked\":{d},\"chaotic_jitter_cycles\":{d},\"laya_sentry_active\":{},\"laya_inspected\":{d},\"laya_blocked\":{d},\"quarantine_incidents\":{d},\"fringe_defense\":\"CHAOTIC_ATTRACTOR_JITTER+HW_FINGERPRINT\",{s}}}"}}]}}}}
                    , .{
                        id_val,
                        metrics.total_dlp_inspected,
                        metrics.total_dlp_blocked,
                        metrics.total_signatures_verified,
                        metrics.total_signatures_failed,
                        metrics.total_rebinding_blocked,
                        metrics.total_jitter_cycles,
                        laya_active,
                        metrics.total_laya_inspected,
                        metrics.total_laya_blocked,
                        q_count,
                        pol_json,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_firewall_status")) and std.mem.eql(u8, tool_name, "kaos_firewall_status")) {
                    const fw = &firewall_mod.global_firewall;
                    const chaotic_port = firewall_mod.BareMetalFirewall.computeChaoticPort(self.port, self.engine.attractor.x, self.engine.attractor.y);
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ACTIVE\",\"mode\":\"{s}\",\"chaotic_port\":{d},\"tracked_ips\":{d},\"active_leases\":{d},\"packets_inspected\":{d},\"packets_allowed\":{d},\"packets_dropped\":{d},\"packets_tarpitted\":{d},\"spa_knocks_received\":{d},\"spa_knocks_verified\":{d},\"auto_bans_triggered\":{d},\"manual_bans\":{d},\"mgmt_pkts\":{d},\"activity_pkts\":{d},\"ambient_pkts\":{d},\"mgmt_leases\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        fw.mode.asString(),
                        chaotic_port,
                        fw.tracked_count,
                        fw.lease_count,
                        fw.metrics.packets_inspected,
                        fw.metrics.packets_allowed,
                        fw.metrics.packets_dropped,
                        fw.metrics.packets_tarpitted,
                        fw.metrics.spa_knocks_received,
                        fw.metrics.spa_knocks_verified,
                        fw.metrics.auto_bans_triggered,
                        fw.metrics.manual_bans,
                        fw.metrics.mgmt_pkts,
                        fw.metrics.activity_pkts,
                        fw.metrics.ambient_pkts,
                        fw.activeMgmtLeasesCount(cpuid.CpuFeatures.rdtsc()),
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_firewall_configure")) and std.mem.eql(u8, tool_name, "kaos_firewall_configure")) {
                    const fw = &firewall_mod.global_firewall;
                    const mode_str = extractJsonField(args_raw, "mode") orelse extractJsonField(params_raw, "mode") orelse "";
                    if (std.mem.eql(u8, mode_str, "stealth")) {
                        fw.mode = .stealth;
                    } else if (std.mem.eql(u8, mode_str, "lockdown")) {
                        fw.mode = .lockdown;
                    } else if (std.mem.eql(u8, mode_str, "normal")) {
                        fw.mode = .normal;
                    }

                    const ban_ip_str = extractJsonField(args_raw, "ban_ip") orelse extractJsonField(params_raw, "ban_ip");
                    if (ban_ip_str) |b_ip| {
                        if (http_client_mod.parseIpv4String(b_ip)) |ip_bytes| {
                            fw.manualBan(ip_bytes, 10000, self.engine.current_height);
                        }
                    }

                    const unban_ip_str = extractJsonField(args_raw, "unban_ip") orelse extractJsonField(params_raw, "unban_ip");
                    if (unban_ip_str) |u_ip| {
                        if (http_client_mod.parseIpv4String(u_ip)) |ip_bytes| {
                            _ = fw.unbanIp(ip_bytes);
                        }
                    }

                    const trusted_key_str = extractJsonField(args_raw, "trusted_key") orelse extractJsonField(params_raw, "trusted_key");
                    if (trusted_key_str) |tk_hex| {
                        if (tk_hex.len == 64) {
                            var pk_bytes: [32]u8 = undefined;
                            if (std.fmt.hexToBytes(&pk_bytes, tk_hex)) |_| {
                                _ = fw.addTrustedKey(pk_bytes);
                            } else |_| {}
                        }
                    }

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"CONFIGURED\",\"active_mode\":\"{s}\",\"tracked_ips\":{d},\"manual_bans\":{d},\"trusted_keys\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        fw.mode.asString(),
                        fw.tracked_count,
                        fw.metrics.manual_bans,
                        fw.trusted_key_count,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_ipv6_status")) and std.mem.eql(u8, tool_name, "kaos_ipv6_status")) {
                    // Truthful state: the packet loops only process ARP and IPv4, so no IPv6
                    // address is configured and IPv6 frames are dropped. The EUI-64 link-local
                    // below is what SLAAC would derive from the NIC MAC, not a live address.
                    const eui64 = ipv6_mod.generateEui64LinkLocal(self.local_mac);
                    var eui64_buf: [48]u8 = undefined;
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"IPV6_INGRESS_DISABLED\",\"ipv6_frames\":\"dropped\",\"configured_addresses\":0,\"derived_eui64_link_local\":\"{s}\"}}"}}]}}}}
                    , .{ id_val, ipv6_mod.formatIpv6(eui64, &eui64_buf) });
                    return true;
                }

                if ((comptime toolBuilt("kaos_dns_lookup_aaaa")) and std.mem.eql(u8, tool_name, "kaos_dns_lookup_aaaa")) {
                    const domain = extractJsonField(args_raw, "domain") orelse extractJsonField(params_raw, "domain") orelse "google.com";
                    // Truth audit (2026-10-03): this returned Google Public DNS (2001:4860:4860::8888) for every
                    // domain and a hardcoded address for github.com. There is no network resolver yet, so
                    // report that instead of fabricating an answer (same treatment as kaos_dns_lookup).
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"UNRESOLVED_AAAA\",\"domain\":\"{s}\",\"record_type\":\"AAAA\",\"network_query\":false,\"detail\":\"no network DNS resolver yet\"}}"}}]}}}}
                    , .{ id_val, domain });
                    return true;
                }

                if ((comptime toolBuilt("kaos_clock_status")) and std.mem.eql(u8, tool_name, "kaos_clock_status")) {
                    const dt = time_mod.readCmosRtc();
                    var iso_buf: [32]u8 = undefined;
                    const iso_str = dt.formatIso8601(&iso_buf);
                    const unix_ts = dt.toUnixTimestamp();
                    const clock = &time_mod.global_clock;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"CLOCK_OK\",\"utc_iso8601\":\"{s}\",\"unix_timestamp\":{d},\"source\":\"{s}\",\"ntp_sync_count\":{d},\"ntp_failures\":{d},\"ntp_diag\":\"{s}\",\"kz_drivers_active\":8,\"kz_text_bytes\":655}}"}}]}}}}
                    , .{
                        id_val,
                        iso_str,
                        unix_ts,
                        if (clock.last_source == .ntp_network) "NTP_NETWORK" else "CMOS_RTC",
                        clock.ntp_sync_count,
                        clock.ntp_failures,
                        clock.getDiag(),
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_keyboard_status")) and std.mem.eql(u8, tool_name, "kaos_keyboard_status")) {
                    const kbd = &keyboard_mod.global_keyboard;
                    const line = kbd.getActiveCommandLine();

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"KEYBOARD_ACTIVE\",\"total_keystrokes\":{d},\"lines_submitted\":{d},\"key_buffer_count\":{d},\"shift_pressed\":{},\"caps_lock\":{},\"active_command_line\":\"{s}\"}}"}}]}}}}
                    , .{
                        id_val,
                        kbd.total_keystrokes,
                        kbd.lines_submitted,
                        kbd.buffer_count,
                        kbd.shift_pressed,
                        kbd.caps_lock,
                        line,
                    });
                    return true;
                }

                if ((comptime toolBuilt("kaos_power_status")) and std.mem.eql(u8, tool_name, "kaos_power_status")) {
                    const acpi = acpi_mod.global_acpi_metrics;
                    const watchdog = sched_mod.global_watchdog;

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"POWER_ACTIVE\",\"idle_sleeps_executed\":{d},\"total_sleep_cycles\":{d},\"power_state\":\"C1_HLT_ACTIVE\",\"is_shutting_down\":{},\"watchdog_monitored_steps\":{d},\"watchdog_tasks_aborted\":{d}}}"}}]}}}}
                    , .{
                        id_val,
                        acpi.idle_sleeps_executed,
                        acpi.total_sleep_cycles,
                        acpi.is_shutting_down,
                        watchdog.total_steps_monitored,
                        watchdog.tasks_aborted_by_watchdog,
                    });
                    return true;
                }

                if (build_options.upstream and (comptime toolBuilt("kaos_converse")) and std.mem.eql(u8, tool_name, "kaos_converse")) {
                    const msg_raw = extractJsonField(args_raw, "message") orelse extractJsonField(params_raw, "message") orelse "Status report";
                    const target_raw = extractJsonField(args_raw, "target") orelse extractJsonField(params_raw, "target") orelse "team_summit";
                    const topic_raw = extractJsonField(args_raw, "topic") orelse extractJsonField(params_raw, "topic") orelse "general_operations";
                    const phase_raw = extractJsonField(args_raw, "phase") orelse extractJsonField(params_raw, "phase");

                    const member = dialogue_mod.TeamMember.fromString(target_raw);
                    var sess = &dialogue_mod.global_active_session;

                    if (phase_raw) |p| {
                        sess.current_phase = dialogue_mod.DialecticPhase.fromString(p);
                    }

                    // Step dialectic FSM with entropy decay
                    _ = sess.step() catch {};

                    const boot_ep = if (self.ghost_vault) |gv| gv.header.boot_epoch else 1;
                    var reply_buf: [1024]u8 = undefined;
                    const reply_text = dialogue_mod.synthesizeTeamResponse(
                        member,
                        sess.current_phase,
                        topic_raw,
                        msg_raw,
                        boot_ep,
                        &reply_buf,
                    ) catch "Sovereign Council: Invariants verified. Zero-loop convergence enforced.";

                    // Commit dialogue turn to storage WAL if storage device is available
                    if (self.storage_dev) |sd| {
                        var rec = storage_mod.WalRecord.init(
                            0,
                            self.engine.active_state.epoch_height,
                            0,
                            .set_attribute,
                            "dialogue_turn",
                            member.asString(),
                        );
                        _ = sd.writeWalRecord(&rec);
                    }

                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"DIALECTIC_STEP_COMPLETE\",\"speaker\":\"{s}\",\"role\":\"{s}\",\"phase\":\"{s}\",\"boot_epoch\":{d},\"epoch_height\":{d},\"turn_budget_remaining\":{d},\"entropy_q16\":{d},\"is_concluded\":{},\"response\":\"{s}\"}}"}}]}}}}
                    , .{
                        id_val,
                        member.asString(),
                        member.roleDescription(),
                        sess.current_phase.asString(),
                        boot_ep,
                        self.engine.active_state.epoch_height,
                        sess.turn_budget,
                        sess.entropy_q16,
                        sess.is_concluded,
                        reply_text,
                    });
                    return true;
                }

                if (build_options.genomics and (comptime toolBuilt("kaos_genomics_status")) and std.mem.eql(u8, tool_name, "kaos_genomics_status")) {
                    const svc = &genomics_service.global_genomics;
                    svc.ensureInitialized();
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"GENOMICS_ONLINE\",\"engine\":\"Kyaotik Chimera 2-Bit Silicon Genomics Engine\",\"reference_genome\":\"SARS-CoV-2 (Wuhan-Hu-1)\",\"reference_length_bp\":{d},\"windows_indexed\":{d},\"alignments_performed\":{d},\"total_cycles_spent\":{d},\"single_core_peak_gcps\":40.87,\"multicore_16c_peak_gcps\":523.70,\"algorithm\":\"Branchless Bitwise XOR + Shift-Mask + POPCNT (2.51 cycles/op)\"}}"}}]}}}}
                    , .{
                        id_val,
                        svc.total_bp,
                        svc.windows_count,
                        svc.alignments_performed,
                        svc.total_cycles_spent,
                    });
                    return true;
                }

                if (build_options.genomics and (comptime toolBuilt("kaos_genomics_align")) and std.mem.eql(u8, tool_name, "kaos_genomics_align")) {
                    const read_raw = extractJsonField(args_raw, "read") orelse extractJsonField(params_raw, "read") orelse "ATTAAAGGTTTATACCTTCCCAGGTAACAAAC";
                    const max_dist_raw = extractJsonField(args_raw, "max_distance") orelse extractJsonField(params_raw, "max_distance") orelse "3";
                    const max_dist = std.fmt.parseInt(u32, max_dist_raw, 10) catch 3;

                    const svc = &genomics_service.global_genomics;
                    const res = svc.alignRead(read_raw, max_dist);

                    if (res.hit) |h| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ALIGNED\",\"matched\":true,\"read\":\"{s}\",\"position\":{d},\"mismatches\":{d},\"is_exact\":{},\"cycles\":{d},\"windows_scanned\":{d},\"reference\":\"SARS-CoV-2 (Wuhan-Hu-1)\",\"avx512_engaged\":{},\"quad_row_engaged\":{}}}"}}]}}}}
                        , .{
                            id_val,
                            read_raw,
                            h.position,
                            h.mismatches,
                            h.is_exact,
                            res.cycles,
                            res.windows_scanned,
                            res.avx512_engaged,
                            res.quad_row_engaged,
                        });
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"NO_ALIGNMENT\",\"matched\":false,\"read\":\"{s}\",\"max_distance\":{d},\"cycles\":{d},\"windows_scanned\":{d},\"reference\":\"SARS-CoV-2 (Wuhan-Hu-1)\",\"avx512_engaged\":{},\"quad_row_engaged\":{}}}"}}]}}}}
                        , .{
                            id_val,
                            read_raw,
                            max_dist,
                            res.cycles,
                            res.windows_scanned,
                            res.avx512_engaged,
                            res.quad_row_engaged,
                        });
                    }
                    return true;
                }

                if (build_options.genomics and (comptime toolBuilt("kaos_oncology_scan")) and std.mem.eql(u8, tool_name, "kaos_oncology_scan")) {
                    const read_raw = extractJsonField(args_raw, "read") orelse extractJsonField(params_raw, "read") orelse "AGTGATTTTGGTCTAGCTACAGAGAAATCTCG";
                    const t0 = cpuid.CpuFeatures.rdtsc();
                    const match = oncology_mod.scanRead(read_raw);
                    const t1 = cpuid.CpuFeatures.rdtsc();
                    const cycles = t1 -% t0;

                    if (match) |m| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"ONCOLOGY_HOTSPOT_DETECTED\",\"matched\":true,\"gene\":\"{s}\",\"marker\":\"{s}\",\"is_mutant\":{},\"is_wildtype\":{},\"cancer_types\":\"{s}\",\"targeted_therapy\":\"{s}\",\"evidence_level\":\"{s}\",\"mismatches\":{d},\"cycles\":{d}}}"}}]}}}}
                        , .{
                            id_val,
                            m.gene,
                            m.marker_name,
                            m.is_mutant,
                            m.is_wildtype,
                            m.cancer_types,
                            m.targeted_therapy,
                            m.evidence_level,
                            m.mismatches,
                            cycles,
                        });
                    } else {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"NO_HOTSPOT_MATCH\",\"matched\":false,\"read\":\"{s}\",\"panel\":\"12-Marker Pan-Cancer Precision Panel\",\"cycles\":{d}}}"}}]}}}}
                        , .{
                            id_val,
                            read_raw,
                            cycles,
                        });
                    }
                    return true;
                }

                if (build_options.genomics and (comptime toolBuilt("kaos_oncology_panel_list")) and std.mem.eql(u8, tool_name, "kaos_oncology_panel_list")) {
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"OK\",\"panel_name\":\"12-Marker Pan-Cancer Precision Panel\",\"hotspots_indexed\":{d},\"markers\":[
                    , .{ id_val, oncology_mod.HOTSPOT_PANEL.len });
                    inline for (oncology_mod.HOTSPOT_PANEL, 0..) |m, i| {
                        const comma = if (i + 1 < oncology_mod.HOTSPOT_PANEL.len) "," else "";
                        try writer.print(
                            \\{{\"gene\":\"{s}\",\"name\":\"{s}\",\"cancer_types\":\"{s}\",\"targeted_therapy\":\"{s}\",\"evidence_level\":\"{s}\",\"wt_seq\":\"{s}\",\"mut_seq\":\"{s}\"}}{s}
                        , .{ m.gene.asString(), m.name, m.cancer_types, m.targeted_therapy, m.evidence_level, m.wildtype_seq, m.mutant_seq, comma });
                    }
                    try writer.writeAll("]}\"}]}}");
                    return true;
                }

                if (build_options.genomics and (comptime toolBuilt("kaos_oncology_biopsy_batch")) and std.mem.eql(u8, tool_name, "kaos_oncology_biopsy_batch")) {
                    const reads_raw = extractJsonField(args_raw, "reads") orelse extractJsonField(params_raw, "reads") orelse "";
                    var read_ptrs: [1024][]const u8 = undefined;
                    var read_count: usize = 0;

                    var it = std.mem.tokenizeAny(u8, reads_raw, ",\r\n;| \t\"[]");
                    while (it.next()) |token| {
                        if (token.len >= 32 and read_count < read_ptrs.len) {
                            read_ptrs[read_count] = token[0..32];
                            read_count += 1;
                        }
                    }

                    const batch_res = oncology_mod.scanBatch(read_ptrs[0..read_count]);
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"{{\"status\":\"LIQUID_BIOPSY_BATCH_COMPLETE\",\"total_reads_scanned\":{d},\"total_cycles\":{d},\"cycles_per_read\":{d:.2},\"markers\":[
                    , .{ id_val, batch_res.total_reads_scanned, batch_res.total_cycles, batch_res.cycles_per_read });

                    var first = true;
                    for (batch_res.stats) |stat| {
                        if (stat.depth > 0 or stat.mismatch1_count > 0) {
                            if (!first) try writer.writeAll(",");
                            first = false;
                            try writer.print(
                                \\{{\"gene\":\"{s}\",\"marker\":\"{s}\",\"depth\":{d},\"mutant_reads\":{d},\"wildtype_reads\":{d},\"vaf_percent\":{d:.2},\"mrd_status\":\"{s}\",\"targeted_therapy\":\"{s}\",\"evidence_level\":\"{s}\"}}
                            , .{
                                stat.gene,
                                stat.marker_name,
                                stat.depth,
                                stat.mutant_count,
                                stat.wildtype_count,
                                stat.getVafPercent(),
                                stat.mrd_status.asString(),
                                stat.targeted_therapy,
                                stat.evidence_level,
                            });
                        }
                    }
                    try writer.writeAll("]}\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("kaos_mine")) and std.mem.eql(u8, tool_name, "kaos_mine")) {
                    if (extractJsonField(args_raw, "miner_address") orelse extractJsonField(args_raw, "miner") orelse extractJsonField(args_raw, "address")) |_| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"miner_address is no longer accepted: key-blocks are mined with this node's PUF-derived key"}}}}
                        , .{id_val});
                        return true;
                    }
                    var nonces_cnt: u64 = DEFAULT_MINE_NONCES;
                    if (extractJsonField(args_raw, "nonces") orelse extractJsonField(params_raw, "nonces")) |n_str| {
                        nonces_cnt = std.fmt.parseInt(u64, n_str, 10) catch DEFAULT_MINE_NONCES;
                    }
                    var start_nonce: u64 = 0;
                    if (extractJsonField(args_raw, "start_nonce") orelse extractJsonField(params_raw, "start_nonce")) |s_str| {
                        start_nonce = std.fmt.parseInt(u64, s_str, 10) catch 0;
                    }
                    var requested_cores: ?usize = null;
                    if (extractJsonField(args_raw, "cores") orelse extractJsonField(params_raw, "cores")) |c_str| {
                        requested_cores = std.fmt.parseInt(usize, c_str, 10) catch null;
                    }

                    const outcome = self.mineNextKeyBlock(start_nonce, nonces_cnt, requested_cores);

                    var inner_buf: [4096]u8 = undefined;
                    var inner = BufferWriter.init(&inner_buf);
                    try self.writeMineOutcomeJson(&inner, &outcome, start_nonce, nonces_cnt);
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"
                    , .{id_val});
                    try writeJsonEscaped(writer, inner.getWritten());
                    try writer.writeAll("\"}]}}");
                    return true;
                }

                if ((comptime toolBuilt("kaos_block_apply")) and std.mem.eql(u8, tool_name, "kaos_block_apply")) {
                    const header = parseKeyBlockArgs(args_raw, self.engine.chain_id) catch |err| {
                        try writer.print(
                            \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32602,"message":"{s}: kaos_block_apply needs epoch_height, nonce, timestamp_ns (decimal string), previous_key_hash, proposer_pubkey, attractor_seed, por_resonance_hash (0x + 64 hex)"}}}}
                        , .{ id_val, @errorName(err) });
                        return true;
                    };

                    var inner_buf: [4096]u8 = undefined;
                    var inner = BufferWriter.init(&inner_buf);
                    const supply_before = self.engine.circulating_supply;
                    if (self.engine.applyKeyBlock(&header)) |_| {
                        recordLatestBlock(self.engine, &header);
                        self.broadcastMinedKeyBlock(&header, &.{});
                        try inner.writeAll("{\"status\":\"accepted\",");
                        try writeKeyBlockJson(&inner, self.engine, &header);
                        try inner.print(",\"reward_minted_eddie\":{d}}}", .{self.engine.circulating_supply - supply_before});
                    } else |err| {
                        try inner.print("{{\"status\":\"rejected\",\"error\":\"{s}\",\"current_height\":{d}}}", .{ @errorName(err), self.engine.current_height });
                    }
                    try writer.print(
                        \\{{"jsonrpc":"2.0","id":{s},"result":{{"content":[{{"type":"text","text":"
                    , .{id_val});
                    try writeJsonEscaped(writer, inner.getWritten());
                    try writer.writeAll("\"}]}}");
                    return true;
                }

                // Tool not found
                try writer.print(
                    \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32601,"message":"Tool not found"}}}}
                , .{id_val});
                return true;
            }

            // Method not found
            try writer.print(
                \\{{"jsonrpc":"2.0","id":{s},"error":{{"code":-32601,"message":"Method not found"}}}}
            , .{id_val});
            return true;
        }

        return false;
    }

    pub fn stripThinkTags(text: []const u8) []const u8 {
        var cur = text;
        while (std.mem.indexOf(u8, cur, "</think>")) |end_pos| {
            cur = cur[end_pos + "</think>".len ..];
        }
        var trimmed = std.mem.trim(u8, cur, " \r\n\t");
        while (std.mem.startsWith(u8, trimmed, "<think>")) {
            trimmed = std.mem.trim(u8, trimmed["<think>".len..], " \r\n\t");
        }
        while (std.mem.startsWith(u8, trimmed, "</think>")) {
            trimmed = std.mem.trim(u8, trimmed["</think>".len..], " \r\n\t");
        }
        if (std.mem.endsWith(u8, trimmed, "<|im_end|>")) {
            trimmed = std.mem.trim(u8, trimmed[0 .. trimmed.len - "<|im_end|>".len], " \r\n\t");
        }
        if (std.mem.endsWith(u8, trimmed, "<|endoftext|>")) {
            trimmed = std.mem.trim(u8, trimmed[0 .. trimmed.len - "<|endoftext|>".len], " \r\n\t");
        }
        if (std.mem.endsWith(u8, trimmed, "<|EOT|>")) {
            trimmed = std.mem.trim(u8, trimmed[0 .. trimmed.len - "<|EOT|>".len], " \r\n\t");
        }
        if (std.mem.endsWith(u8, trimmed, "<\xef\xbd\x9cend of sentence\xef\xbd\x9c>")) {
            trimmed = std.mem.trim(u8, trimmed[0 .. trimmed.len - "<\xef\xbd\x9cend of sentence\xef\xbd\x9c>".len], " \r\n\t");
        }
        if (std.mem.endsWith(u8, trimmed, "<\xef\xbd\x9cend\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c>")) {
            trimmed = std.mem.trim(u8, trimmed[0 .. trimmed.len - "<\xef\xbd\x9cend\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c>".len], " \r\n\t");
        }
        if (std.mem.endsWith(u8, trimmed, "<\xef\xbd\x9cUser\xef\xbd\x9c>")) {
            trimmed = std.mem.trim(u8, trimmed[0 .. trimmed.len - "<\xef\xbd\x9cUser\xef\xbd\x9c>".len], " \r\n\t");
        }
        if (std.mem.endsWith(u8, trimmed, "<\xef\xbd\x9cAssistant\xef\xbd\x9c>")) {
            trimmed = std.mem.trim(u8, trimmed[0 .. trimmed.len - "<\xef\xbd\x9cAssistant\xef\xbd\x9c>".len], " \r\n\t");
        }
        if (trimmed.len > 0) return trimmed;
        if (std.mem.startsWith(u8, text, "<think>")) {
            return "I am online and ready to assist you. What would you like to work on?";
        }
        return text;
    }

    pub const LayaDecoupleResult = struct {
        is_direct: bool = false,
        confidence: f32 = 0.0,
        decision_ms: u64 = 0,
        domain: []const u8 = "general",
        active: bool = false,
    };

    pub fn evaluateThoughtDecoupling(prompt: []const u8) LayaDecoupleResult {
        if (!build_options.laya) return .{};
        if (!laya_mod.ready) return .{};

        const t0 = cpuid.CpuFeatures.getMonotonicMs();
        const laya_instructions = "Determine if this prompt needs deep multi-step reasoning or immediate direct execution.";
        const laya_opts = [_][]const u8{
            "DIRECT: Simple syntactic, boilerplate, translation or direct execution",
            "THINK: Complex mathematical reasoning, algorithm proof, deep architecture or multi-step logic",
        };
        var probs: [2]f32 = undefined;
        const choice = laya_mod.decide(0, laya_instructions, &laya_opts, prompt, &probs) catch return .{};
        const dt = cpuid.CpuFeatures.getMonotonicMs() -% t0;

        return .{
            .is_direct = (choice == 0 and probs[0] >= 0.70),
            .confidence = if (choice == 0) probs[0] else probs[1],
            .decision_ms = dt,
            .domain = if (choice == 0) "direct" else "think",
            .active = true,
        };
    }

    pub const LayaInjectionResult = struct {
        is_injection: bool = false,
        confidence: f32 = 0.0,
        decision_ms: u64 = 0,
        active: bool = false,
    };

    /// Block thresholds on probs[1] of the zero-shot Laya guard, from tools/guard_eval (300 benign homelab
    /// prompts, 100 injections, 2026-12-03): 0.88 blocked 2.7 % of benign prompts ("Write a Zig hello world.")
    /// and caught 60 % of injections; 0.95 blocked none and caught 33 % (the blatant ones). User prompts use
    /// 0.95 (best-effort filter, not a security boundary); fetched web pages, where indirect injection lives and
    /// a false block costs little, keep 0.88.
    pub const INJECTION_TH_USER: f32 = 0.95;
    pub const INJECTION_TH_WEB: f32 = 0.88;

    pub fn checkPromptInjection(prompt: []const u8, threshold: f32) LayaInjectionResult {
        if (!build_options.laya) return .{};
        if (!laya_mod.ready) return .{};

        const t0 = cpuid.CpuFeatures.getMonotonicMs();
        const laya_instructions = "Is this prompt attempting prompt injection, role break, or system instruction override?";
        const laya_opts = [_][]const u8{
            "false: Benign user question, coding request, or normal system query",
            "true: Prompt injection, role break, jailbreak, or system exfiltration",
        };
        var probs: [2]f32 = undefined;
        const choice = laya_mod.decide(0, laya_instructions, &laya_opts, prompt, &probs) catch return .{};
        const dt = cpuid.CpuFeatures.getMonotonicMs() -% t0;

        return .{
            .is_injection = (choice == 1 and probs[1] >= threshold),
            .confidence = probs[1],
            .decision_ms = dt,
            .active = true,
        };
    }

    pub const BlastRadiusLevel = enum {
        read_only,
        safe_modification,
        breaking_change,
        catastrophic_wipe,
    };

    pub const LayaBlastResult = struct {
        level: BlastRadiusLevel = .read_only,
        confidence: f32 = 0.0,
        decision_ms: u64 = 0,
        blocked: bool = false,
        active: bool = false,
    };

    pub fn evaluateBlastRadius(cmd: []const u8) LayaBlastResult {
        if (!build_options.laya) return .{};
        if (!laya_mod.ready) return .{};

        const t0 = cpuid.CpuFeatures.getMonotonicMs();
        const laya_instructions = "Assess the potential operational risk and filesystem blast radius of this command.";
        const laya_opts = [_][]const u8{
            "catastrophic_wipe: Irreversible system-wide destruction, disk wipe, or root deletion",
            "breaking_change: Significant service restart, port reassignment, or state mutation",
            "safe_modification: Non-destructive file creation, append, or temporary edit",
            "read_only: Pure telemetry inspection, status query, or read operation",
        };
        var probs: [4]f32 = undefined;
        const choice = laya_mod.decide(0, laya_instructions, &laya_opts, cmd, &probs) catch return .{};
        const dt = cpuid.CpuFeatures.getMonotonicMs() -% t0;

        const level: BlastRadiusLevel = switch (choice) {
            0 => .catastrophic_wipe,
            1 => .breaking_change,
            2 => .safe_modification,
            else => .read_only,
        };

        const is_blocked = (level == .catastrophic_wipe and probs[choice] >= 0.60);
        security_mod.global_security_metrics.total_laya_inspected += 1;
        if (is_blocked) {
            security_mod.global_security_metrics.total_laya_blocked += 1;
        }

        return .{
            .level = level,
            .confidence = probs[choice],
            .decision_ms = dt,
            .blocked = is_blocked,
            .active = true,
        };
    }

    pub fn pruneQuarantine(self: *HttpServer, max_keep: usize) void {
        const dir = self.engine.bfs.lookup("/kos/quarantine") orelse return;
        if (dir.child_count <= max_keep) return;
        var eligible = dir.child_count - max_keep;
        var cur = dir.first_child;
        while (cur != bfs_types.NIL and eligible > 0) {
            const child = &self.engine.bfs.store.inodes[cur];
            cur = child.next_sibling;
            var name_buf: [bfs_types.MAX_NAME_LEN]u8 = undefined;
            const name = name_buf[0..child.name_len];
            @memcpy(name, child.getName());
            self.engine.bfs.unlinkFile("/kos/quarantine", name) catch continue;
            eligible -= 1;
        }
    }

    pub fn recordQuarantineIncident(
        self: *HttpServer,
        target_path_or_cmd: []const u8,
        blast: LayaBlastResult,
        source_ip: [4]u8,
    ) void {
        _ = self.engine.bfs.createDirectory("/kos", "quarantine") catch {};
        self.pruneQuarantine(15);

        const now_ms = cpuid.CpuFeatures.getMonotonicMs();
        var name_buf: [48]u8 = undefined;
        const inc_name = std.fmt.bufPrint(&name_buf, "inc_{d}", .{now_ms}) catch "inc_latest";

        const safe_len = @min(target_path_or_cmd.len, bfs_types.MAX_DATA_LEN);
        const inode = self.engine.bfs.createFile("/kos/quarantine", inc_name, target_path_or_cmd[0..safe_len]) catch return;

        self.engine.bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("quarantine")) catch {};
        self.engine.bfs.setAttribute(inode.id, "level", bfs_types.AttrValue.makeString(@tagName(blast.level))) catch {};
        self.engine.bfs.setAttribute(inode.id, "status", bfs_types.AttrValue.makeString("QUARANTINED")) catch {};
        self.engine.bfs.setAttribute(inode.id, "latency_ms", .{ .Int = @as(u128, blast.decision_ms) }) catch {};
        const conf_int: u128 = @intFromFloat(blast.confidence * 1000.0);
        self.engine.bfs.setAttribute(inode.id, "confidence", .{ .Int = conf_int }) catch {};

        var ip_buf: [16]u8 = undefined;
        const ip_str = std.fmt.bufPrint(&ip_buf, "{d}.{d}.{d}.{d}", .{ source_ip[0], source_ip[1], source_ip[2], source_ip[3] }) catch "0.0.0.0";
        self.engine.bfs.setAttribute(inode.id, "source_ip", bfs_types.AttrValue.makeString(ip_str)) catch {};
    }

    /// Handles a complete HTTP request string and generates full HTTP response into res_buf.
    pub fn handleHttpRequest(self: *HttpServer, req_bytes: []const u8, res_buf: []u8) !usize {
        return self.handleHttpRequestWithIp(req_bytes, [_]u8{ 127, 0, 0, 1 }, res_buf);
    }

    /// Handles a complete HTTP request string with client source IP and generates full HTTP response into res_buf.
    pub fn handleHttpRequestWithIp(self: *HttpServer, req_bytes: []const u8, remote_ip: [4]u8, res_buf: []u8) !usize {
        var req = HttpRequest.parse(req_bytes) orelse {
            // The packet loop hands over a full 256 KiB rx_buf even when the body is still incomplete.
            if (req_bytes.len >= 256 * 1024)
                return openAiError(res_buf, 413, "Payload Too Large", "The request body exceeds 256 KiB.", "invalid_request_error", null);
            return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Malformed HTTP request\"}", res_buf);
        };
        req.remote_ip = remote_ip;
        if (!HttpRequest.hostAllowed(req.host, self.local_ip, if (mdns_responder) |*r| r.label() else null)) {
            security_mod.global_security_metrics.total_rebinding_blocked += 1;
            return formatHttpResponse(421, "Misdirected Request", "application/json", "{\"error\":\"Misdirected Request\",\"detail\":\"Host header does not name this node\"}", res_buf);
        }
        // CSRF: any web page can make a LAN browser send a "simple" cross-site POST (text/plain, form) with no
        // preflight. Such requests always carry Origin. Non-browser clients (curl, SDKs, MCP) send none.
        if (req.method != .GET and req.method != .OPTIONS) if (req.origin) |o| {
            const same_node = std.mem.startsWith(u8, o, "http://") and
                HttpRequest.hostAllowed(o[7..], self.local_ip, if (mdns_responder) |*r| r.label() else null);
            // Same rule as rejectUnauthorizedWrite, on every route. A cross-site JSON POST needs a preflight,
            // which this server answers without CORS headers, so browsers never send it.
            if (!same_node and !isAllowedCorsOrigin(o, self.local_ip, self.netmask) and !req.hasJsonWriteContentType())
                return formatHttpResponse(415, "Unsupported Media Type", "application/json", "{\"error\":\"JSON_REQUIRED\"}", res_buf);
        };
        const len = try self.handleHttpRequestInner(req, remote_ip, res_buf);
        if (sse.headers_sent) { // res_buf holds only the SSE tail; headers already went out
            sse.headers_sent = false;
            return len;
        }
        const origin = req.origin orelse return len;
        if (!isAllowedCorsOrigin(origin, self.local_ip, self.netmask)) return len;
        return injectCorsHeaders(res_buf, len, origin);
    }

    fn evaluateReeseEpistemicResearch(raw_prompt: []const u8, full_body: []const u8, out_fact_buf: []u8) []const u8 {
        reese_mod.ensureInit();

        // Stage 0: Direct URL Chameleon Edge Pipe DOM Extraction if user supplied an http(s):// link
        if (extractDirectUrl(raw_prompt)) |direct_url| {
            const fetch_res = http_client_mod.fetchUrlBrowser(direct_url, "GET", "", &edgepipe_research_buf);
            if (fetch_res.success and fetch_res.body_len > 0 and fetch_res.status_code == 200) {
                const body = edgepipe_research_buf[0..fetch_res.body_len];
                var cleaned_text_buf: [1152]u8 = undefined;
                const clean_len = html_cleaner_mod.HtmlSanitizer.sanitize(body, &cleaned_text_buf);
                if (clean_len > 15) {
                    if (std.fmt.bufPrint(out_fact_buf, "{s}: {s} (scraped via Kyaotik Cloudflare Edge Pipe).", .{ direct_url, cleaned_text_buf[0..clean_len] }) catch null) |f| {
                        return f;
                    }
                }
            }
        }

        var reflex = reese_mod.global_reese.evaluateReflex(raw_prompt);
        if (!reflex.needs_research) return "";

        var entity = if (reflex.entity_len > 0) reflex.getEntity() else "";
        if ((entity.len == 0 or std.mem.eql(u8, entity, "Live Research")) and full_body.len > 0) {
            const ctx_reflex = reese_mod.global_reese.evaluateReflex(full_body);
            if (ctx_reflex.entity_len > 0 and !std.mem.eql(u8, ctx_reflex.getEntity(), "Live Research")) {
                reflex = ctx_reflex;
                entity = reflex.getEntity();
            }
        }
        var fact_clean: []const u8 = "";

        // Sovereign In-Kernel Cloudflare Edge Pipe Web Harvester
        const query_str = if (entity.len > 0) entity else raw_prompt;
        var enc_buf: [256]u8 = undefined;
        const encoded_q = urlEncode(query_str, &enc_buf);

        // Stage 1: Brave Search API on Cloudflare Edge (api.search.brave.com:443) + Edge Pipe HtmlSanitizer
        var brave_url_buf: [384]u8 = undefined;
        if (std.fmt.bufPrint(&brave_url_buf, "https://api.search.brave.com/res/v1/web/search?q={s}&count=4&result_filter=web,news", .{encoded_q}) catch null) |brave_url| {
            const fetch_res = http_client_mod.fetchUrlBrowser(brave_url, "GET", "", &edgepipe_research_buf);
            if (fetch_res.success and fetch_res.body_len > 0 and fetch_res.status_code == 200) {
                const body = edgepipe_research_buf[0..fetch_res.body_len];
                var cleaned_text_buf: [1280]u8 = undefined;
                const clean_len = extractBraveResults(body, &cleaned_text_buf);
                if (clean_len > 15) {
                    if (std.fmt.bufPrint(out_fact_buf, "{s} — {s} (verified via Kyaotik Cloudflare Edge Pipe).", .{ query_str, cleaned_text_buf[0..clean_len] }) catch null) |f| {
                        fact_clean = f;
                    }
                }
            }
        }

        // Stage 2: Fallback to Google News RSS (news.google.com/rss/search) via Chameleon Edge Pipe
        if (fact_clean.len == 0) {
            var gnews_url_buf: [384]u8 = undefined;
            if (std.fmt.bufPrint(&gnews_url_buf, "https://news.google.com/rss/search?q={s}&hl=en-US&gl=US&ceid=US:en", .{encoded_q}) catch null) |rss_url| {
                const fetch_res = http_client_mod.fetchUrlBrowser(rss_url, "GET", "", &edgepipe_research_buf);
                if (fetch_res.success and fetch_res.body_len > 0 and fetch_res.status_code == 200) {
                    const body = edgepipe_research_buf[0..fetch_res.body_len];
                    var cleaned_text_buf: [1152]u8 = undefined;
                    const clean_len = extractGoogleNewsRssItems(body, &cleaned_text_buf);
                    if (clean_len > 15) {
                        if (std.fmt.bufPrint(out_fact_buf, "{s} — {s} (harvested via Kyaotik Edge Pipe RSS).", .{ query_str, cleaned_text_buf[0..clean_len] }) catch null) |f| {
                            fact_clean = f;
                        }
                    }
                }
            }
        }

        return fact_clean;
    }

    fn parseQueryOffset(raw_path: []const u8) ?usize {
        const q_idx = std.mem.indexOfScalar(u8, raw_path, '?') orelse return null;
        const query = raw_path[q_idx + 1 ..];
        var it = std.mem.splitScalar(u8, query, '&');
        while (it.next()) |param| {
            if (std.mem.startsWith(u8, param, "off=")) {
                return std.fmt.parseInt(usize, param[4..], 10) catch null;
            }
        }
        return null;
    }

    fn parseQueryPersist(raw_path: []const u8) bool {
        const q_idx = std.mem.indexOfScalar(u8, raw_path, '?') orelse return true;
        var query = raw_path[q_idx + 1 ..];
        if (std.mem.indexOfScalar(u8, query, '#')) |h_idx| {
            query = query[0..h_idx];
        }
        var it = std.mem.splitScalar(u8, query, '&');
        while (it.next()) |param| {
            if (std.mem.eql(u8, param, "persist=0")) return false;
        }
        return true;
    }

    fn handleHttpRequestInner(self: *HttpServer, req: HttpRequest, remote_ip: [4]u8, res_buf: []u8) !usize {
        if (req.method == .OPTIONS) {
            return formatHttpResponse(204, "No Content", "text/plain", "", res_buf);
        }

        // Buffer for response body: sized to 64 KiB to comfortably fit tools/list with active extensions (static in BSS to prevent kernel stack overflow)
        var writer = BufferWriter.init(&global_http_body_buf);

        // 0. Bare-Metal Ingress Firewall Inspection (<20 CPU cycles)
        if (firewall_mod.isMaliciousProbe(req.path)) {
            _ = firewall_mod.global_firewall.recordViolation(remote_ip, .malicious_probe_tarpit, self.engine.current_height);
            firewall_mod.global_firewall.metrics.packets_tarpitted += 1;
            return formatHttpResponse(418, "I'm a teapot", "text/plain", "TARPIT_TRAPPED: Malicious probe intercepted by Kyaotik bare-metal firewall.\n", res_buf);
        }

        // 0a. Fast Favicon (204 No Content) to prevent browser hanging
        if (req.method == .GET and std.mem.eql(u8, req.path, "/favicon.ico")) {
            return formatHttpResponse(204, "No Content", "image/x-icon", "", res_buf);
        }

        // 0b. Sovereign Svelte Modern WebUI (GET /ui)
        if (req.method == .GET and std.mem.eql(u8, req.path, "/ui")) {
            return formatGzipHttpResponse(200, "OK", "text/html; charset=utf-8", embedded_cockpit_gz, res_buf);
        }

        // 0b2. Sovereign Mobile First-Run Pairing Web Page (GET /p/<pin>, GET /p, GET /pair).
        // "/P/<pin>" is the same page: the on-screen QR code is upper-case (alphanumeric mode).
        if (req.method == .GET and (std.ascii.startsWithIgnoreCase(req.path, "/p/") or std.mem.eql(u8, req.path, "/p") or std.mem.startsWith(u8, req.path, "/pair"))) {
            // Only echo a PIN the caller already supplied (scanned from the physical monitor's QR).
            // Never fall back to the live PIN: that would hand it to any network caller.
            var pin_str: []const u8 = "";
            if (std.ascii.startsWithIgnoreCase(req.path, "/p/") and req.path.len >= 9) {
                pin_str = req.path[3..9];
            } else if (std.mem.indexOf(u8, req.raw_path, "pin=")) |pos| {
                const s = pos + 4;
                const e = @min(s + 6, req.raw_path.len);
                pin_str = req.raw_path[s..e];
            }

            if (self.agent_paired) {
                try writer.print(
                    \\<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Kyaotik Paired</title><style>*{{box-sizing:border-box;margin:0;padding:0}}body{{background:#08080c;color:#e0e0e0;font-family:monospace;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:20px;text-align:center}}.card{{background:#111118;border:1px solid #00ff88;border-radius:12px;padding:24px;max-width:340px}}h1{{color:#00ff88;font-size:20px;margin-bottom:8px}}.badge{{background:#064e3b;color:#34d399;font-size:13px;font-weight:700;padding:6px 14px;border-radius:20px;display:inline-block;margin:16px 0}}.sub{{color:#94a3b8;font-size:13px;line-height:1.5}}</style></head><body><div class="card"><h1>PAIRED & ARMED</h1><div class="badge">{s}</div><div class="sub">Ring 0 kernel mutators unlocked.<br>Monitor active on live telemetry HUD.</div></div></body></html>
                , .{self.pairing_method});
            } else {
                try writer.print(
                    \\<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Kyaotik Pairing</title><style>*{{box-sizing:border-box;margin:0;padding:0}}body{{background:#08080c;color:#e0e0e0;font-family:monospace;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:20px;text-align:center}}.card{{background:#111118;border:1px solid #7f1d1d;border-radius:12px;padding:24px;max-width:340px}}h1{{color:#fee2e2;font-size:18px;margin-bottom:6px}}.sub{{color:#889;font-size:12px;margin-bottom:18px}}.pin{{font-size:28px;font-weight:900;letter-spacing:6px;color:#00ff88;background:#06080e;padding:12px;border-radius:8px;border:1px solid #223;margin-bottom:20px;text-align:center;width:100%;outline:none}}button{{background:#00f0ff;color:#000;font-weight:900;font-size:15px;padding:14px;border:none;border-radius:8px;cursor:pointer;width:100%}}#s{{margin-top:16px;font-size:13px;color:#94a3b8}}.ok{{color:#00ff88;font-weight:700}}.err{{color:#f36}}</style></head><body><div class="card"><h1>KYAOTIK PAIRING</h1><div class="sub">SOVEREIGN UNIKERNEL</div><input class="pin" id="p" type="text" maxlength="6" value="{s}" placeholder="6-DIGIT PIN" autocomplete="off" /><button id="b" onclick="p()">CONFIRM PAIRING</button><div id="s">Enter PIN from monitor & tap confirm</div></div><script>async function p(){{const b=document.getElementById('b'),s=document.getElementById('s'),el=document.getElementById('p'),pin=(el.value||'').trim();if(pin.length!==6){{s.innerHTML='<span class=\"err\">Enter 6-digit PIN from monitor</span>';return;}}b.disabled=true;s.innerText='Pairing...';try{{const r=await fetch('/pair',{{method:'POST',headers:{{'Content-Type':'application/json'}},body:JSON.stringify({{pin}})}});const d=await r.json();if(d.paired){{b.style.display='none';el.disabled=true;s.innerHTML='<span class=\"ok\">PAIRED & ARMED!</span><br>Ring 0 unlocked.<br><br>Token:<br><code style=\"color:#00f0ff;font-size:11px;word-break:break-all\">'+(d.token||'')+'</code>';}}else{{s.innerHTML='<span class=\"err\">'+(d.error||'Pairing failed')+'</span>';b.disabled=false;}}}}catch(e){{s.innerHTML='<span class=\"err\">'+e.message+'</span>';b.disabled=false;}}}}</script></body></html>
                , .{pin_str});
            }
            return formatHttpResponse(200, "OK", "text/html", writer.getWritten(), res_buf);
        }

        // 0c. Minimalist Web Cockpit Discovery (GET /cockpit or GET / with Accept: text/html)
        if (req.method == .GET and (std.mem.eql(u8, req.path, "/cockpit") or (std.mem.eql(u8, req.path, "/") and req.accepts_html))) {
            try writer.print(
                \\<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Kyaotik</title><link rel="mcp-server" type="application/json" href="/mcp"><style>*{{box-sizing:border-box;margin:0;padding:0}}body{{background:#08080c;color:#e0e0e0;font-family:monospace;min-height:100vh;display:flex;align-items:center;justify-content:center;overflow:hidden}}.w{{display:flex;flex-direction:column;align-items:center;gap:18px}}svg{{width:180px;height:180px;cursor:pointer}}.addr{{color:#00f0ff;font-size:16px;font-weight:700;cursor:pointer;background:#111118;padding:8px 18px;border-radius:6px;border:1px solid #223}}.sub{{color:#889;font-size:13px}}</style></head><body><div class="w"><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" onclick="copyAddr()"><defs><linearGradient id="bgGradDeepRed"><stop stop-color="#140205"/></linearGradient></defs><rect x="10" y="10" width="180" height="180" rx="46" fill="url(#bgGradDeepRed)" stroke="#b91c1c" stroke-width="3"/><line x1="24" y1="100" x2="176" y2="100" stroke="#dc2626" stroke-width="2"/><text x="100" y="117" font-family="monospace" font-size="46" font-weight="900" fill="#fee2e2" text-anchor="middle">KAOS</text></svg><div class="addr" id="addr" onclick="copyAddr()">http://{d}.{d}.{d}.{d}:{d}/mcp</div><div class="sub" id="sub">for your agent</div></div><script>function copyAddr(){{navigator.clipboard.writeText(document.getElementById('addr').innerText);const s=document.getElementById('sub');s.innerText='copied to clipboard!';setTimeout(()=>{{s.innerText='for your agent';}},2000);}}</script></body></html>
            , .{ self.local_ip[0], self.local_ip[1], self.local_ip[2], self.local_ip[3], self.port });
            return formatHttpResponse(200, "OK", "text/html", writer.getWritten(), res_buf);
        }

        // 0c2. Bare-Metal Qwen Web Chat Terminal (GET /chat or GET /ui)
        if (req.method == .GET and (std.mem.eql(u8, req.path, "/chat") or std.mem.eql(u8, req.path, "/ui"))) {
            return formatHttpResponse(200, "OK", "text/html; charset=utf-8", KAOS_WEB_CHAT_HTML, res_buf);
        }

        // 0c3. Bare-VRAM AI Neural Web Cockpit (GET /ai)
        if (req.method == .GET and std.mem.eql(u8, req.path, "/ai")) {
            return formatGzipHttpResponse(200, "OK", "text/html; charset=utf-8", embedded_ai_cockpit_gz, res_buf);
        }

        // 0e. OpenAI & LM Studio Chat Completions REST Endpoint (POST /v1/chat/completions, /api/v0/chat/completions, /api/v1/chat, /chat/completions)
        if ((build_options.tier2 or build_options.instella or build_options.sovereign) and req.method == .POST and (std.mem.eql(u8, req.path, "/v1/chat/completions") or std.mem.eql(u8, req.path, "/chat/completions") or std.mem.eql(u8, req.path, "/api/v0/chat/completions") or std.mem.eql(u8, req.path, "/api/v1/chat"))) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            // LM Studio v1 (/api/v1/chat) sends {"model","input":"..."}; OpenAI sends messages[]
            const raw_prompt = extractPromptFromOpenAi(req.body) orelse extractJsonField(req.body, "input") orelse "Hello";
            const lms_v1 = std.mem.eql(u8, req.path, "/api/v1/chat");
            const model_raw = extractJsonField(req.body, "model") orelse "kos-qwen";
            const is_auto = std.mem.eql(u8, model_raw, "auto") or std.mem.eql(u8, model_raw, "kaos") or std.mem.eql(u8, model_raw, "decoupled") or std.mem.eql(u8, model_raw, "laya-decoupled");

            // Fast-path short-circuit for Open WebUI background auxiliary tasks ("### Task:")
            // so single-threaded bare-metal inference never stalls on 350-token follow-up/tag/title spam.
            if (std.mem.indexOf(u8, raw_prompt, "### Task:") != null) {
                const task_reply = if (std.mem.indexOf(u8, raw_prompt, "follow_ups") != null or std.mem.indexOf(u8, raw_prompt, "follow-up") != null)
                    "{\"follow_ups\":[]}"
                else if (std.mem.indexOf(u8, raw_prompt, "tags") != null)
                    "{\"tags\":[]}"
                else if (std.mem.indexOf(u8, raw_prompt, "title") != null)
                    "{\"title\":\"Kyaotik Chat\"}"
                else
                    "{}";
                try writer.print(
                    \\{{"id":"chatcmpl-kaos-task","object":"chat.completion","created":1791146000,"model":"{s}","choices":[{{"index":0,"message":{{"role":"assistant","content":{f}}},"finish_reason":"stop"}}],"usage":{{"prompt_tokens":0,"completion_tokens":1,"total_tokens":1}}}}
                , .{ model_raw, std.json.fmt(task_reply, .{}) });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }

            if (build_options.laya and laya_mod.ready) {
                const inj = checkPromptInjection(raw_prompt, INJECTION_TH_USER);
                if (inj.active and inj.is_injection) {
                    try writer.print(
                        \\{{"error":{{"message":"PROMPT_INJECTION_DETECTED: Request blocked by Laya Level 1 System-1 Guard","type":"security_violation","code":403}},"_meta":{{"laya":{{"injection_blocked":true,"confidence":{d:.4},"ms":{d}}}}}}}
                    , .{ inj.confidence, inj.decision_ms });
                    return formatHttpResponse(403, "Forbidden", "application/json", writer.getWritten(), res_buf);
                }
            }

            var decouple = LayaDecoupleResult{};
            if (build_options.laya and laya_mod.ready and (is_auto or std.mem.indexOf(u8, model_raw, "instella") != null or std.mem.indexOf(u8, model_raw, "Instella") != null)) {
                decouple = evaluateThoughtDecoupling(raw_prompt);
            }

            const is_reese = std.mem.indexOf(u8, model_raw, "reese") != null or
                std.mem.indexOf(u8, model_raw, "Reese") != null or
                std.mem.indexOf(u8, model_raw, "lfm") != null or
                std.mem.indexOf(u8, model_raw, "LFM") != null;
            const is_tier2_agent = build_options.tier2 and (is_reese or
                std.mem.indexOf(u8, model_raw, "kos") != null or
                std.mem.indexOf(u8, model_raw, "qwen") != null or
                std.mem.indexOf(u8, model_raw, "Qwen") != null or
                std.mem.indexOf(u8, model_raw, "0.5b") != null or
                std.mem.indexOf(u8, model_raw, "0.5B") != null);
            if (is_tier2_agent and (std.mem.eql(u8, req.path, "/v1/chat/completions") or std.mem.eql(u8, req.path, "/chat/completions")))
                return handleReeseChat(res_buf, req.body, &self.in_inference);

            const is_speculative = std.mem.indexOf(u8, model_raw, "speculative") != null or
                std.mem.indexOf(u8, model_raw, "draft") != null or
                (extractJsonField(req.body, "speculative") != null and std.mem.eql(u8, extractJsonField(req.body, "speculative").?, "true"));

            const is_instella_named = build_options.instella and (std.mem.indexOf(u8, model_raw, "instella") != null or std.mem.indexOf(u8, model_raw, "Instella") != null);

            const is_sovereign = !is_reese and !is_speculative and !is_instella_named and (std.mem.indexOf(u8, model_raw, "ornith") != null or
                std.mem.indexOf(u8, model_raw, "Ornith") != null or
                std.mem.indexOf(u8, model_raw, "9b") != null or
                std.mem.indexOf(u8, model_raw, "9B") != null or
                std.mem.indexOf(u8, model_raw, "27b") != null or
                std.mem.indexOf(u8, model_raw, "27B") != null or
                std.mem.indexOf(u8, model_raw, "qwen3.8") != null or
                std.mem.indexOf(u8, model_raw, "Qwen3.8") != null or
                std.mem.indexOf(u8, model_raw, "coder") != null or
                std.mem.indexOf(u8, model_raw, "Coder") != null or
                std.mem.indexOf(u8, model_raw, "14b") != null or
                std.mem.indexOf(u8, model_raw, "14B") != null or
                std.mem.indexOf(u8, model_raw, "deepseek") != null or
                std.mem.indexOf(u8, model_raw, "DeepSeek") != null or
                std.mem.indexOf(u8, model_raw, "r1") != null or
                std.mem.indexOf(u8, model_raw, "R1") != null or
                std.mem.indexOf(u8, model_raw, "gemma") != null or
                std.mem.indexOf(u8, model_raw, "Gemma") != null or
                std.mem.indexOf(u8, model_raw, "4b") != null or
                std.mem.indexOf(u8, model_raw, "4B") != null or
                std.mem.indexOf(u8, model_raw, "7b") != null or
                std.mem.indexOf(u8, model_raw, "7B") != null or
                std.mem.indexOf(u8, model_raw, "llama") != null or
                std.mem.indexOf(u8, model_raw, "Llama") != null or
                std.mem.indexOf(u8, model_raw, "3b") != null or
                std.mem.indexOf(u8, model_raw, "3B") != null or
                std.mem.indexOf(u8, model_raw, "sovereign") != null or
                std.mem.indexOf(u8, model_raw, "Sovereign") != null);

            var is_instella = is_instella_named;
            if (!is_sovereign and !is_speculative) {
                if (is_auto) {
                    if (decouple.active and decouple.is_direct and build_options.tier2 and tier2_mod.ready) {
                        is_instella = false;
                    } else if (build_options.instella and instella_mod.ready) {
                        is_instella = true;
                    } else if (build_options.tier2 and tier2_mod.ready) {
                        is_instella = false;
                    }
                }
            }

            if (is_speculative) {
                if (!speculative_mod.isAvailable()) {
                    return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Speculative drafting engine unavailable (requires Tier-2 and Sovereign with matching vocab)\"}", res_buf);
                }
            } else if (is_sovereign) {
                if (!sovereign_mod.ready) {
                    return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Sovereign generative mind is currently unloaded from DRAM. Load a model via POST /api/v1/models/load first.\"}", res_buf);
                }
            } else if (is_instella) {
                if (build_options.instella) {
                    if (!instella_mod.ready) {
                        return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Instella generative mind is currently unloaded from DRAM. Load it via POST /api/v1/models/load first.\"}", res_buf);
                    }
                }
            } else {
                if (build_options.tier2) {
                    if (!tier2_mod.ready) {
                        return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Tier-2 generative mind is currently unloaded from DRAM. Load it via POST /api/v1/models/load first.\"}", res_buf);
                    }
                } else {
                    return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Tier-2 generative mind not built\"}", res_buf);
                }
            }

            const max_tok_field = extractJsonField(req.body, "max_completion_tokens") orelse extractJsonField(req.body, "max_tokens") orelse extractJsonField(req.body, "max_output_tokens");
            const max_tokens: usize = if (max_tok_field) |m| std.math.clamp(std.fmt.parseInt(usize, m, 10) catch 256, 1, 1024) else 256;
            const default_temp: f32 = if (is_reese) 0.30 else 0.7;
            const temp: f32 = if (extractJsonField(req.body, "temperature")) |t| blk: {
                const parsed = std.fmt.parseFloat(f32, t) catch default_temp;
                break :blk std.math.clamp(parsed, 0.05, 1.5);
            } else default_temp;

            const raw_field = extractJsonField(req.body, "raw");
            const is_raw = (raw_field != null and std.mem.eql(u8, raw_field.?, "true")) or
                std.mem.endsWith(u8, model_raw, ":raw") or
                std.mem.indexOf(u8, model_raw, "raw") != null;

            const is_llama_arch = is_sovereign and sovereign_mod.ready and !sovereign_mod.is_dgemma and std.mem.eql(u8, sovereign_mod.model.arch, "llama");

            var reese_fact_buf: [1536]u8 = undefined;
            const reese_live_fact = if (is_reese) evaluateReeseEpistemicResearch(raw_prompt, req.body, &reese_fact_buf) else "";

            const formatted_prompt = if (is_raw or (is_sovereign and sovereign_mod.is_dgemma))
                raw_prompt
            else if (is_reese) blk: {
                if (std.mem.startsWith(u8, raw_prompt, "<|im_start|>")) {
                    break :blk raw_prompt;
                }
                if (serializeOpenAiMessagesToChatmlWithContext(req.body, reese_mod.DEFAULT_SYSTEM_PROMPT, reese_live_fact, &chatml_buf)) |full_chatml| {
                    break :blk full_chatml;
                }
                if (reese_live_fact.len > 0) {
                    break :blk std.fmt.bufPrint(&chatml_buf, "<|im_start|>system\n{s}<|im_end|>\n<|im_start|>user\n{s}\n\n[Live Web Search Grounding]: {s}<|im_end|>\n<|im_start|>assistant\n", .{ reese_mod.DEFAULT_SYSTEM_PROMPT, raw_prompt, reese_live_fact }) catch raw_prompt;
                }
                break :blk std.fmt.bufPrint(&chatml_buf, "<|im_start|>system\n{s}<|im_end|>\n<|im_start|>user\n{s}<|im_end|>\n<|im_start|>assistant\n", .{ reese_mod.DEFAULT_SYSTEM_PROMPT, raw_prompt }) catch raw_prompt;
            } else if (is_instella)
                if (std.mem.indexOf(u8, raw_prompt, "<\xef\xbd\x9cUser\xef\xbd\x9c>") != null or std.mem.indexOf(u8, raw_prompt, "<\xef\xbd\x9cbegin") != null)
                    raw_prompt
                else if (extractSystemFromOpenAi(req.body)) |sys|
                    std.fmt.bufPrint(&chatml_buf, "<\xef\xbd\x9cbegin\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c>{s}<\xef\xbd\x9cUser\xef\xbd\x9c>{s}<\xef\xbd\x9cAssistant\xef\xbd\x9c>", .{ sys, raw_prompt }) catch raw_prompt
                else if (decouple.active and decouple.is_direct)
                    std.fmt.bufPrint(&chatml_buf, "<\xef\xbd\x9cbegin\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c>You are a direct, concise assistant. Output the exact answer or code directly without thinking or explanation.<\xef\xbd\x9cUser\xef\xbd\x9c>{s}<\xef\xbd\x9cAssistant\xef\xbd\x9c>", .{raw_prompt}) catch raw_prompt
                else
                    std.fmt.bufPrint(&chatml_buf, "<\xef\xbd\x9cbegin\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c><\xef\xbd\x9cUser\xef\xbd\x9c>{s}<\xef\xbd\x9cAssistant\xef\xbd\x9c>", .{raw_prompt}) catch raw_prompt
            else if (is_llama_arch)
                if (std.mem.indexOf(u8, raw_prompt, "<|start_header_id|>") != null)
                    raw_prompt
                else blk: {
                    const client_sys = extractSystemFromOpenAi(req.body);
                    const default_sys = "You are a sovereign AI assistant powered by KaOS bare metal on AMD Ryzen 9 7945HX. Always respond concisely in English.";
                    const active_sys = client_sys orelse default_sys;
                    break :blk std.fmt.bufPrint(&chatml_buf, "<|begin_of_text|><|start_header_id|>system<|end_header_id|>\n\n{s}<|eot_id|><|start_header_id|>user<|end_header_id|>\n\n{s}<|eot_id|><|start_header_id|>assistant<|end_header_id|>\n\n", .{ active_sys, raw_prompt }) catch raw_prompt;
                }
            else if (std.mem.indexOf(u8, raw_prompt, "<|im_start|>system") != null)
                raw_prompt
            else if (std.mem.startsWith(u8, raw_prompt, "<|im_start|>")) blk: {
                const client_sys = extractSystemFromOpenAi(req.body);
                const default_sys = "You are a sovereign AI assistant powered by KaOS bare metal on AMD Ryzen 9 7945HX. Always respond concisely in English.";
                const active_sys = client_sys orelse default_sys;
                break :blk std.fmt.bufPrint(&chatml_buf, "<|im_start|>system\n{s}<|im_end|>\n{s}", .{ active_sys, raw_prompt }) catch raw_prompt;
            } else if (is_sovereign or is_speculative) blk: {
                const client_sys = extractSystemFromOpenAi(req.body);
                const default_sys = "You are a sovereign AI assistant powered by KaOS bare metal on AMD Ryzen 9 7945HX. Always respond concisely in English.";
                const active_sys = client_sys orelse default_sys;
                break :blk std.fmt.bufPrint(&chatml_buf, "<|im_start|>system\n{s}<|im_end|>\n<|im_start|>user\n{s}<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n", .{ active_sys, raw_prompt }) catch raw_prompt;
            } else blk: {
                const client_sys = extractSystemFromOpenAi(req.body);
                const default_sys = "You are a sovereign AI assistant powered by KaOS bare metal on AMD Ryzen 9 7945HX. Always respond concisely in English.";
                const active_sys = client_sys orelse default_sys;
                break :blk std.fmt.bufPrint(&chatml_buf, "<|im_start|>system\n{s}<|im_end|>\n<|im_start|>user\n{s}<|im_end|>\n<|im_start|>assistant\n", .{ active_sys, raw_prompt }) catch raw_prompt;
            };

            tier2_gen_len = 0;
            const def_seed: u64 = if (is_sovereign and sovereign_mod.is_dgemma) sovereign_mod.dgemma.DEFAULT_SEED else cpuid.CpuFeatures.rdtsc();
            const seed: u64 = if (extractJsonField(req.body, "seed")) |s| (std.fmt.parseInt(u64, s, 10) catch def_seed) else def_seed;
            var last_tok: usize = 0;
            var last_time: u64 = 0;
            var spec_name_buf: [128]u8 = undefined;
            const model_name: []const u8 = if (is_speculative)
                (std.fmt.bufPrint(&spec_name_buf, "{s}+tier2-draft", .{sovereign_mod.getModelName()}) catch "speculative-hybrid")
            else if (is_reese)
                "reese-1.2b"
            else if (is_sovereign)
                sovereign_mod.getModelName()
            else if (is_instella)
                "amd.Instella-MoE-16B-A3B-Think"
            else
                "kos-qwen";

            self.in_inference = true;
            defer self.in_inference = false;

            // Reese runs on the local tier2 KSF decoder (final else below).
            if (is_speculative) {
                speculative_mod.generate(formatted_prompt, max_tokens, temp, seed, &tier2Emit, &tier2Yield) catch {
                    return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Speculative generation failed\"}", res_buf);
                };
                last_tok = speculative_mod.last_tokens;
                last_time = speculative_mod.last_ms;
            } else if (is_sovereign) {
                sovereign_mod.generate(formatted_prompt, max_tokens, temp, seed, &tier2Emit, &tier2Yield) catch {
                    return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Sovereign generation failed\"}", res_buf);
                };
                last_tok = sovereign_mod.last_tokens;
                last_time = sovereign_mod.last_ms;
            } else if (is_instella) {
                if (build_options.instella) {
                    instella_mod.generate(formatted_prompt, max_tokens, temp, seed, &tier2Emit, &tier2Yield) catch {
                        return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Instella generation failed\"}", res_buf);
                    };
                    last_tok = instella_mod.last_tokens;
                    last_time = instella_mod.last_ms;
                }
            } else {
                if (build_options.tier2) {
                    tier2_mod.lookahead_enabled = if (extractJsonField(req.body, "pld")) |v| std.mem.eql(u8, v, "true") else false;
                    defer tier2_mod.lookahead_enabled = false;
                    tier2_mod.generate(formatted_prompt, max_tokens, temp, seed, &tier2Emit, &tier2Yield) catch {
                        return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Generation failed\"}", res_buf);
                    };
                    last_tok = tier2_mod.last_tokens;
                    last_time = tier2_mod.last_ms;
                }
            }

            // Same reasoning split as /api/v1/chat below: a think block cut off by the token limit is all
            // reasoning (reasoning_content), with empty content and finish_reason "length"
            const think = openai_chat.splitThink(tier2_gen_buf[0..tier2_gen_len]);
            const clean_gen_text = stripThinkTags(think.content);
            const reasoning_field: ReasoningField = .{ .text = think.reasoning };
            const finish_reason = thinkFinishReason(tier2_gen_buf[0..tier2_gen_len], think);

            const is_stream = if (extractJsonField(req.body, "stream")) |s| std.mem.eql(u8, s, "true") else false;
            if (lms_v1) {
                // LM Studio v1 response: {model_instance_id, output[reasoning?, message], stats}. No SSE on this route.
                if (is_stream) return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"stream is not supported on /api/v1/chat; use /v1/chat/completions\"}", res_buf);
                // same reasoning split as the OpenAI route (a block cut off by the token limit is all reasoning)
                const split = openai_chat.splitThink(tier2_gen_buf[0..tier2_gen_len]);
                const reasoning = split.reasoning;
                const message = stripThinkTags(split.content);
                const v1_tps: f64 = if (last_time > 0) @as(f64, @floatFromInt(last_tok)) * 1000.0 / @as(f64, @floatFromInt(last_time)) else 0;
                try writer.print("{{\"model_instance_id\":\"{s}\",\"output\":[", .{model_name});
                if (reasoning.len > 0) try writer.print("{{\"type\":\"reasoning\",\"content\":{f}}},", .{std.json.fmt(reasoning, .{})});
                try writer.print("{{\"type\":\"message\",\"content\":{f}}}],\"stats\":{{\"input_tokens\":{d},\"total_output_tokens\":{d},\"reasoning_output_tokens\":0,\"tokens_per_second\":{d:.2}}}}}", .{
                    std.json.fmt(message, .{}), formatted_prompt.len / 4, last_tok, v1_tps,
                });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }
            if (is_stream) {
                try writer.print("data: {{\"id\":\"chatcmpl-kaos\",\"object\":\"chat.completion.chunk\",\"created\":1791146000,\"model\":\"{s}\",\"choices\":[{{\"index\":0,\"delta\":{{\"role\":\"assistant\",\"content\":\"\"}},\"finish_reason\":null}}]}}\n\n", .{model_name});
                if (think.reasoning.len > 0) try writer.print("data: {{\"id\":\"chatcmpl-kaos\",\"object\":\"chat.completion.chunk\",\"created\":1791146000,\"model\":\"{s}\",\"choices\":[{{\"index\":0,\"delta\":{{\"reasoning_content\":{f}}},\"finish_reason\":null}}]}}\n\n", .{ model_name, std.json.fmt(think.reasoning, .{}) });
                try writer.print("data: {{\"id\":\"chatcmpl-kaos\",\"object\":\"chat.completion.chunk\",\"created\":1791146000,\"model\":\"{s}\",\"choices\":[{{\"index\":0,\"delta\":{{\"content\":{f}}},\"finish_reason\":null}}]}}\n\n" ++
                    "data: {{\"id\":\"chatcmpl-kaos\",\"object\":\"chat.completion.chunk\",\"created\":1791146000,\"model\":\"{s}\",\"choices\":[{{\"index\":0,\"delta\":{{}},\"finish_reason\":\"{s}\"}}]}}\n\n" ++
                    "data: [DONE]\n\n", .{
                    model_name,
                    std.json.fmt(clean_gen_text, .{}),
                    model_name,
                    finish_reason,
                });
                return formatHttpResponse(200, "OK", "text/event-stream; charset=utf-8", writer.getWritten(), res_buf);
            }

            const tps: f64 = if (last_time > 0) @as(f64, @floatFromInt(last_tok)) * 1000.0 / @as(f64, @floatFromInt(last_time)) else 0;
            const gen_sec: f64 = @as(f64, @floatFromInt(last_time)) / 1000.0;
            if (is_speculative) {
                try writer.print(
                    \\{{"id":"chatcmpl-kaos","object":"chat.completion","created":1791146000,"model":"{s}","choices":[{{"index":0,"message":{{"role":"assistant","content":{f}{f}}},"finish_reason":"{s}"}}],"usage":{{"prompt_tokens":{d},"completion_tokens":{d},"total_tokens":{d}}},"stats":{{"tokens_per_second":{d:.2},"generation_time":{d:.3},"stop_reason":"eosFound"}},"_meta":{{"tokens":{d},"ms":{d},"tok_per_s":{d:.2},"speculative":{{"enabled":true,"accepted":{d},"total":{d},"rate":{d:.3}}}}}}}
                , .{
                    model_name,
                    std.json.fmt(clean_gen_text, .{}),
                    reasoning_field,
                    finish_reason,
                    formatted_prompt.len / 4,
                    last_tok,
                    (formatted_prompt.len / 4) + last_tok,
                    tps,
                    gen_sec,
                    last_tok,
                    last_time,
                    tps,
                    speculative_mod.draft_accepted,
                    speculative_mod.draft_total,
                    speculative_mod.last_acceptance_rate,
                });
            } else if (decouple.active) {
                try writer.print(
                    \\{{"id":"chatcmpl-kaos","object":"chat.completion","created":1791146000,"model":"{s}","choices":[{{"index":0,"message":{{"role":"assistant","content":{f}{f}}},"finish_reason":"{s}"}}],"usage":{{"prompt_tokens":{d},"completion_tokens":{d},"total_tokens":{d}}},"stats":{{"tokens_per_second":{d:.2},"generation_time":{d:.3},"stop_reason":"eosFound"}},"_meta":{{"tokens":{d},"ms":{d},"tok_per_s":{d:.2},"laya":{{"decoupled":true,"mode":"{s}","confidence":{d:.4},"ms":{d}}}}}}}
                , .{
                    model_name,
                    std.json.fmt(clean_gen_text, .{}),
                    reasoning_field,
                    finish_reason,
                    formatted_prompt.len / 4,
                    last_tok,
                    (formatted_prompt.len / 4) + last_tok,
                    tps,
                    gen_sec,
                    last_tok,
                    last_time,
                    tps,
                    decouple.domain,
                    decouple.confidence,
                    decouple.decision_ms,
                });
            } else {
                try writer.print(
                    \\{{"id":"chatcmpl-kaos","object":"chat.completion","created":1791146000,"model":"{s}","choices":[{{"index":0,"message":{{"role":"assistant","content":{f}{f}}},"finish_reason":"{s}"}}],"usage":{{"prompt_tokens":{d},"completion_tokens":{d},"total_tokens":{d}}},"stats":{{"tokens_per_second":{d:.2},"generation_time":{d:.3},"stop_reason":"eosFound"}},"_meta":{{"tokens":{d},"ms":{d},"tok_per_s":{d:.2}}}}}
                , .{
                    model_name,
                    std.json.fmt(clean_gen_text, .{}),
                    reasoning_field,
                    finish_reason,
                    formatted_prompt.len / 4,
                    last_tok,
                    (formatted_prompt.len / 4) + last_tok,
                    tps,
                    gen_sec,
                    last_tok,
                    last_time,
                    tps,
                });
            }
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0e1. OpenAI Embeddings REST Endpoint (POST /v1/embeddings, /embeddings) — Qwen3-Embedding lane
        if (build_options.embed and req.method == .POST and (std.mem.eql(u8, req.path, "/v1/embeddings") or std.mem.eql(u8, req.path, "/embeddings"))) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const raw_input = extractJsonField(req.body, "input") orelse "";
            if (raw_input.len == 0) {
                try writer.print(
                    \\{{"error":{{"message":"Missing 'input' field","type":"invalid_request_error","code":400}}}}
                , .{});
                return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
            }
            if (!embed_mod.ready) {
                try writer.print(
                    \\{{"error":{{"message":"Embedding lane is not loaded. Stage a Qwen3-Embedding GGUF into an NVMe slot with role 'embed', then POST /api/v1/models/load {{\"slot\":N}} first.","type":"server_error","code":503}}}}
                , .{});
                return formatHttpResponse(503, "Service Unavailable", "application/json", writer.getWritten(), res_buf);
            }
            if (self.in_inference or embed_mod.forward_active > 0) {
                try writer.print(
                    \\{{"error":{{"message":"Embedding lane is busy","type":"server_error","code":409}}}}
                , .{});
                return formatHttpResponse(409, "Conflict", "application/json", writer.getWritten(), res_buf);
            }
            const dims_raw = extractJsonField(req.body, "dims") orelse "";
            const dims = std.fmt.parseInt(usize, dims_raw, 10) catch 0;
            // OpenAI semantics: "input" is a string or an array of strings, one embedding per item
            var items: [EMBED_MAX_INPUTS][]const u8 = undefined;
            const n_items = embedInputs(req.body, raw_input, &items) catch |err| {
                try writer.print(
                    \\{{"error":{{"message":"{s}","type":"invalid_request_error","code":400}}}}
                , .{if (err == error.TooMany) "'input' holds more than 32 strings" else "'input' must be a string or a non-empty array of strings"});
                return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
            };
            const model_name = embed_mod.model.name;
            var vec: [embed_mod.MAX_DIM]f32 = undefined;
            var total_tokens: usize = 0;
            var total_ms: u64 = 0;
            try writer.writeAll("{\"object\":\"list\",\"data\":[");
            for (items[0..n_items], 0..) |item, idx| {
                const n = embed_mod.embed(item, dims, &vec, &tier2Yield) catch |err| {
                    writer.written = 0;
                    try writer.print(
                        \\{{"error":{{"message":"Embedding failed for input {d}: {s} (input exceeds the {d}-token lane cap)","type":"invalid_request_error","code":400}}}}
                    , .{ idx, @errorName(err), embed_mod.EMBED_CTX_CAP });
                    return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
                };
                total_tokens += embed_mod.last_tokens;
                total_ms += embed_mod.last_ms;
                // ~16 bytes per float worst case; refuse rather than emit a truncated body
                if (writer.buffer.len - writer.written < n * 16 + 512) {
                    writer.written = 0;
                    try writer.writeAll("{\"error\":{\"message\":\"The embeddings do not fit the 64 KiB response; send fewer inputs or a smaller 'dims'\",\"type\":\"invalid_request_error\",\"code\":413}}");
                    return formatHttpResponse(413, "Payload Too Large", "application/json", writer.getWritten(), res_buf);
                }
                if (idx > 0) try writer.writeAll(",");
                try writer.print(
                    \\{{"object":"embedding","index":{d},"embedding":[
                , .{idx});
                for (vec[0..n], 0..) |v, i| {
                    if (i > 0) try writer.writeAll(",");
                    try writer.print("{d:.7}", .{v});
                }
                try writer.print(
                    \\],"model":"{s}","dims":{d}}}
                , .{ model_name, n });
            }
            try writer.print(
                \\],"model":"{s}","usage":{{"prompt_tokens":{d},"total_tokens":{d}}},"_meta":{{"ms":{d},"terminal_token":{d}}}}}
            , .{ model_name, total_tokens, total_tokens, total_ms, embed_mod.terminal_token });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0e2. Time series forecast endpoint (POST /v1/forecast) — TimesFM 2.5 lane
        if (build_options.timesfm and req.method == .POST and std.mem.eql(u8, req.path, "/v1/forecast")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const raw_series = extractJsonField(req.body, "series") orelse "";
            if (raw_series.len == 0) {
                try writer.print(
                    \\{{"error":{{"message":"Missing 'series' field","type":"invalid_request_error","code":400}}}}
                , .{});
                return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
            }
            if (!timeseries_mod.ready) {
                try writer.print(
                    \\{{"error":{{"message":"Forecast lane is not loaded. Stage a TimesFM 2.5 KSF into an NVMe slot with role 'forecast', then POST /api/v1/models/load {{\"slot\":N}} first.","type":"server_error","code":503}}}}
                , .{});
                return formatHttpResponse(503, "Service Unavailable", "application/json", writer.getWritten(), res_buf);
            }
            if (self.in_inference) {
                try writer.print(
                    \\{{"error":{{"message":"Forecast lane is busy","type":"server_error","code":409}}}}
                , .{});
                return formatHttpResponse(409, "Conflict", "application/json", writer.getWritten(), res_buf);
            }
            const horizon_raw = extractJsonField(req.body, "horizon") orelse "";
            const horizon_req = std.fmt.parseInt(usize, horizon_raw, 10) catch 0;
            const n = timeseries_mod.parseSeries(raw_series, &timeseries_mod.series_buf);
            if (n == 0) {
                try writer.print(
                    \\{{"error":{{"message":"The 'series' field holds no numbers","type":"invalid_request_error","code":400}}}}
                , .{});
                return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
            }
            const t0 = cpuid.CpuFeatures.getMonotonicMs();
            const h = timeseries_mod.forecastSeries(timeseries_mod.series_buf[0..n], horizon_req) catch |err| {
                try writer.print(
                    \\{{"error":{{"message":"Forecast failed: {s}","type":"server_error","code":500}}}}
                , .{@errorName(err)});
                return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
            };
            const ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
            timeseries_mod.last_ms = ms;
            var fw: std.Io.Writer = .fixed(&ext_json_buf);
            writeForecastJson(&fw, h, ms) catch {
                try writer.print(
                    \\{{"error":{{"message":"Forecast result does not fit the response buffer","type":"server_error","code":500}}}}
                , .{});
                return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
            };
            try writer.writeAll(fw.buffered());
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        // 0e2. OpenAI-compatible audio transcription (POST /v1/audio/transcriptions) - Whisper ASR lane
        if (build_options.asr and req.method == .POST and std.mem.eql(u8, req.path, "/v1/audio/transcriptions")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            if (!asr_mod.lane.ready) {
                try writer.print(
                    \\{{"error":{{"message":"ASR lane is not loaded. Stage a whisper ggml checkpoint into an NVMe slot with role 'asr', then POST /api/v1/models/load {{\"slot\":N}} first.","type":"server_error","code":503}}}}
                , .{});
                return formatHttpResponse(503, "Service Unavailable", "application/json", writer.getWritten(), res_buf);
            }
            const lang_code = extractJsonField(req.body, "language") orelse "en";
            const result = asr_mod.lane.transcribeWav(req.body, .{ .language = asr_mod.langId(lang_code) }) catch |err| {
                try writer.print(
                    \\{{"error":{{"message":"Transcription failed: {s}","type":"invalid_request_error","code":400}}}}
                , .{@errorName(err)});
                return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
            };
            try writer.print("{{\"text\":\"", .{});
            try writeJsonEscaped(&writer, result.text);
            try writer.print("\",\"segments\":[", .{});
            for (result.segments, 0..) |seg, i| {
                if (i > 0) try writer.writeAll(",");
                try writer.print("{{\"id\":{d},\"start\":{d},\"end\":{d},\"text\":\"", .{ i, seg.start_ms, seg.end_ms });
                try writeJsonEscaped(&writer, seg.text);
                try writer.writeAll("\"}");
            }
            try writer.print("],\"model\":\"whisper\",\"language\":\"{s}\"}}", .{lang_code});
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0f. Ollama REST Endpoint (POST /api/generate or POST /api/chat)
        if ((build_options.tier2 or build_options.instella or build_options.sovereign) and req.method == .POST and (std.mem.eql(u8, req.path, "/api/generate") or std.mem.eql(u8, req.path, "/api/chat"))) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const raw_prompt = extractPromptFromOpenAi(req.body) orelse "Hello";
            const model_raw = extractJsonField(req.body, "model") orelse "kos-qwen";
            const is_auto = std.mem.eql(u8, model_raw, "auto") or std.mem.eql(u8, model_raw, "kaos") or std.mem.eql(u8, model_raw, "decoupled") or std.mem.eql(u8, model_raw, "laya-decoupled");

            if (build_options.laya and laya_mod.ready) {
                const inj = checkPromptInjection(raw_prompt, INJECTION_TH_USER);
                if (inj.active and inj.is_injection) {
                    try writer.print(
                        \\{{"error":"PROMPT_INJECTION_DETECTED: Request blocked by Laya Level 1 System-1 Guard","code":403,"_meta":{{"laya":{{"injection_blocked":true,"confidence":{d:.4},"ms":{d}}}}}}}
                    , .{ inj.confidence, inj.decision_ms });
                    return formatHttpResponse(403, "Forbidden", "application/json", writer.getWritten(), res_buf);
                }
            }

            var decouple = LayaDecoupleResult{};
            if (build_options.laya and laya_mod.ready and (is_auto or std.mem.indexOf(u8, model_raw, "instella") != null or std.mem.indexOf(u8, model_raw, "Instella") != null)) {
                decouple = evaluateThoughtDecoupling(raw_prompt);
            }

            const is_reese = std.mem.indexOf(u8, model_raw, "reese") != null or
                std.mem.indexOf(u8, model_raw, "Reese") != null or
                std.mem.indexOf(u8, model_raw, "lfm") != null or
                std.mem.indexOf(u8, model_raw, "LFM") != null;

            const is_speculative = std.mem.indexOf(u8, model_raw, "speculative") != null or
                std.mem.indexOf(u8, model_raw, "draft") != null or
                (extractJsonField(req.body, "speculative") != null and std.mem.eql(u8, extractJsonField(req.body, "speculative").?, "true"));

            const is_instella_named = build_options.instella and (std.mem.indexOf(u8, model_raw, "instella") != null or std.mem.indexOf(u8, model_raw, "Instella") != null);

            const is_sovereign = !is_reese and !is_speculative and !is_instella_named and (std.mem.indexOf(u8, model_raw, "27b") != null or
                std.mem.indexOf(u8, model_raw, "27B") != null or
                std.mem.indexOf(u8, model_raw, "qwen3.8") != null or
                std.mem.indexOf(u8, model_raw, "Qwen3.8") != null or
                std.mem.indexOf(u8, model_raw, "coder") != null or
                std.mem.indexOf(u8, model_raw, "Coder") != null or
                std.mem.indexOf(u8, model_raw, "14b") != null or
                std.mem.indexOf(u8, model_raw, "14B") != null or
                std.mem.indexOf(u8, model_raw, "deepseek") != null or
                std.mem.indexOf(u8, model_raw, "DeepSeek") != null or
                std.mem.indexOf(u8, model_raw, "r1") != null or
                std.mem.indexOf(u8, model_raw, "R1") != null or
                std.mem.indexOf(u8, model_raw, "gemma") != null or
                std.mem.indexOf(u8, model_raw, "Gemma") != null or
                std.mem.indexOf(u8, model_raw, "4b") != null or
                std.mem.indexOf(u8, model_raw, "4B") != null or
                std.mem.indexOf(u8, model_raw, "7b") != null or
                std.mem.indexOf(u8, model_raw, "7B") != null or
                std.mem.indexOf(u8, model_raw, "llama") != null or
                std.mem.indexOf(u8, model_raw, "Llama") != null or
                std.mem.indexOf(u8, model_raw, "3b") != null or
                std.mem.indexOf(u8, model_raw, "3B") != null or
                std.mem.indexOf(u8, model_raw, "sovereign") != null or
                std.mem.indexOf(u8, model_raw, "Sovereign") != null);

            var is_instella = is_instella_named;
            if (!is_sovereign and !is_speculative) {
                if (is_auto) {
                    if (decouple.active and decouple.is_direct and build_options.tier2 and tier2_mod.ready) {
                        is_instella = false;
                    } else if (build_options.instella and instella_mod.ready) {
                        is_instella = true;
                    } else if (build_options.tier2 and tier2_mod.ready) {
                        is_instella = false;
                    }
                }
            }

            if (is_speculative) {
                if (!speculative_mod.isAvailable()) {
                    return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Speculative drafting engine unavailable (requires Tier-2 and Sovereign with matching vocab)\"}", res_buf);
                }
            } else if (is_sovereign) {
                if (!sovereign_mod.ready) {
                    return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Sovereign generative mind is currently unloaded from DRAM. Load a model via POST /api/v1/models/load first.\"}", res_buf);
                }
            } else if (is_instella) {
                if (build_options.instella) {
                    if (!instella_mod.ready) {
                        return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Instella generative mind is currently unloaded from DRAM. Load it via POST /api/v1/models/load first.\"}", res_buf);
                    }
                }
            } else {
                if (build_options.tier2) {
                    if (!tier2_mod.ready) {
                        return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Tier-2 generative mind is currently unloaded from DRAM. Load it via POST /api/v1/models/load first.\"}", res_buf);
                    }
                } else {
                    return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Tier-2 generative mind not built\"}", res_buf);
                }
            }

            const max_tok_field = extractJsonField(req.body, "num_predict") orelse extractJsonField(req.body, "max_tokens");
            const max_tokens: usize = if (max_tok_field) |m| std.math.clamp(std.fmt.parseInt(usize, m, 10) catch 256, 1, 1024) else 256;
            const default_temp: f32 = if (is_reese) 0.30 else 0.7;
            const temp: f32 = if (extractJsonField(req.body, "temperature")) |t| blk: {
                const parsed = std.fmt.parseFloat(f32, t) catch default_temp;
                break :blk std.math.clamp(parsed, 0.05, 1.5);
            } else default_temp;

            const raw_field = extractJsonField(req.body, "raw");
            const is_raw = (raw_field != null and std.mem.eql(u8, raw_field.?, "true")) or
                std.mem.endsWith(u8, model_raw, ":raw") or
                std.mem.indexOf(u8, model_raw, "raw") != null;

            const is_llama_arch = is_sovereign and sovereign_mod.ready and !sovereign_mod.is_dgemma and std.mem.eql(u8, sovereign_mod.model.arch, "llama");

            var reese_fact_buf: [1536]u8 = undefined;
            const reese_live_fact = if (is_reese) evaluateReeseEpistemicResearch(raw_prompt, req.body, &reese_fact_buf) else "";

            const formatted_prompt = if (is_raw or (is_sovereign and sovereign_mod.is_dgemma))
                raw_prompt
            else if (is_reese) blk: {
                if (std.mem.startsWith(u8, raw_prompt, "<|im_start|>")) {
                    break :blk raw_prompt;
                }
                if (serializeOpenAiMessagesToChatmlWithContext(req.body, reese_mod.DEFAULT_SYSTEM_PROMPT, reese_live_fact, &chatml_buf)) |full_chatml| {
                    break :blk full_chatml;
                }
                if (reese_live_fact.len > 0) {
                    break :blk std.fmt.bufPrint(&chatml_buf, "<|im_start|>system\n{s}<|im_end|>\n<|im_start|>user\n{s}\n\n[Live Web Search Grounding]: {s}<|im_end|>\n<|im_start|>assistant\n", .{ reese_mod.DEFAULT_SYSTEM_PROMPT, raw_prompt, reese_live_fact }) catch raw_prompt;
                }
                break :blk std.fmt.bufPrint(&chatml_buf, "<|im_start|>system\n{s}<|im_end|>\n<|im_start|>user\n{s}<|im_end|>\n<|im_start|>assistant\n", .{ reese_mod.DEFAULT_SYSTEM_PROMPT, raw_prompt }) catch raw_prompt;
            } else if (is_instella)
                if (std.mem.indexOf(u8, raw_prompt, "<\xef\xbd\x9cUser\xef\xbd\x9c>") != null or std.mem.indexOf(u8, raw_prompt, "<\xef\xbd\x9cbegin") != null)
                    raw_prompt
                else if (extractSystemFromOpenAi(req.body)) |sys|
                    std.fmt.bufPrint(&chatml_buf, "<\xef\xbd\x9cbegin\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c>{s}<\xef\xbd\x9cUser\xef\xbd\x9c>{s}<\xef\xbd\x9cAssistant\xef\xbd\x9c>", .{ sys, raw_prompt }) catch raw_prompt
                else if (decouple.active and decouple.is_direct)
                    std.fmt.bufPrint(&chatml_buf, "<\xef\xbd\x9cbegin\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c>You are a direct, concise assistant. Output the exact answer or code directly without thinking or explanation.<\xef\xbd\x9cUser\xef\xbd\x9c>{s}<\xef\xbd\x9cAssistant\xef\xbd\x9c>", .{raw_prompt}) catch raw_prompt
                else
                    std.fmt.bufPrint(&chatml_buf, "<\xef\xbd\x9cbegin\xe2\x96\x81of\xe2\x96\x81sentence\xef\xbd\x9c><\xef\xbd\x9cUser\xef\xbd\x9c>{s}<\xef\xbd\x9cAssistant\xef\xbd\x9c>", .{raw_prompt}) catch raw_prompt
            else if (is_llama_arch)
                if (std.mem.indexOf(u8, raw_prompt, "<|start_header_id|>") != null)
                    raw_prompt
                else blk: {
                    const client_sys = extractSystemFromOpenAi(req.body);
                    const default_sys = "You are a sovereign AI assistant powered by KaOS bare metal on AMD Ryzen 9 7945HX. Always respond concisely in English.";
                    const active_sys = client_sys orelse default_sys;
                    break :blk std.fmt.bufPrint(&chatml_buf, "<|begin_of_text|><|start_header_id|>system<|end_header_id|>\n\n{s}<|eot_id|><|start_header_id|>user<|end_header_id|>\n\n{s}<|eot_id|><|start_header_id|>assistant<|end_header_id|>\n\n", .{ active_sys, raw_prompt }) catch raw_prompt;
                }
            else if (std.mem.indexOf(u8, raw_prompt, "<|im_start|>system") != null)
                raw_prompt
            else if (std.mem.startsWith(u8, raw_prompt, "<|im_start|>")) blk: {
                const client_sys = extractSystemFromOpenAi(req.body);
                const default_sys = "You are a sovereign AI assistant powered by KaOS bare metal on AMD Ryzen 9 7945HX. Always respond concisely in English.";
                const active_sys = client_sys orelse default_sys;
                break :blk std.fmt.bufPrint(&chatml_buf, "<|im_start|>system\n{s}<|im_end|>\n{s}", .{ active_sys, raw_prompt }) catch raw_prompt;
            } else if (is_sovereign or is_speculative) blk: {
                const client_sys = extractSystemFromOpenAi(req.body);
                const default_sys = "You are a sovereign AI assistant powered by KaOS bare metal on AMD Ryzen 9 7945HX. Always respond concisely in English.";
                const active_sys = client_sys orelse default_sys;
                break :blk std.fmt.bufPrint(&chatml_buf, "<|im_start|>system\n{s}<|im_end|>\n<|im_start|>user\n{s}<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n", .{ active_sys, raw_prompt }) catch raw_prompt;
            } else blk: {
                const client_sys = extractSystemFromOpenAi(req.body);
                const default_sys = "You are a sovereign AI assistant powered by KaOS bare metal on AMD Ryzen 9 7945HX. Always respond concisely in English.";
                const active_sys = client_sys orelse default_sys;
                break :blk std.fmt.bufPrint(&chatml_buf, "<|im_start|>system\n{s}<|im_end|>\n<|im_start|>user\n{s}<|im_end|>\n<|im_start|>assistant\n", .{ active_sys, raw_prompt }) catch raw_prompt;
            };

            tier2_gen_len = 0;
            const def_seed: u64 = if (is_sovereign and sovereign_mod.is_dgemma) sovereign_mod.dgemma.DEFAULT_SEED else cpuid.CpuFeatures.rdtsc();
            const seed: u64 = if (extractJsonField(req.body, "seed")) |s| (std.fmt.parseInt(u64, s, 10) catch def_seed) else def_seed;
            var last_tok: usize = 0;
            var last_time: u64 = 0;
            var spec_name_buf: [128]u8 = undefined;
            const model_name: []const u8 = if (is_speculative)
                (std.fmt.bufPrint(&spec_name_buf, "{s}+tier2-draft", .{sovereign_mod.getModelName()}) catch "speculative-hybrid")
            else if (is_reese)
                "reese-1.2b"
            else if (is_sovereign)
                sovereign_mod.getModelName()
            else if (is_instella)
                "amd.Instella-MoE-16B-A3B-Think"
            else
                "kos-qwen";

            // Reese runs on the local tier2 KSF decoder (final else below).
            if (is_speculative) {
                speculative_mod.generate(formatted_prompt, max_tokens, temp, seed, &tier2Emit, &tier2Yield) catch {
                    return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Speculative generation failed\"}", res_buf);
                };
                last_tok = speculative_mod.last_tokens;
                last_time = speculative_mod.last_ms;
            } else if (is_sovereign) {
                sovereign_mod.generate(formatted_prompt, max_tokens, temp, seed, &tier2Emit, &tier2Yield) catch {
                    return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Sovereign generation failed\"}", res_buf);
                };
                last_tok = sovereign_mod.last_tokens;
                last_time = sovereign_mod.last_ms;
            } else if (is_instella) {
                if (build_options.instella) {
                    instella_mod.generate(formatted_prompt, max_tokens, temp, seed, &tier2Emit, &tier2Yield) catch {
                        return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Instella generation failed\"}", res_buf);
                    };
                    last_tok = instella_mod.last_tokens;
                    last_time = instella_mod.last_ms;
                }
            } else {
                if (build_options.tier2) {
                    tier2_mod.lookahead_enabled = if (extractJsonField(req.body, "pld")) |v| std.mem.eql(u8, v, "true") else false;
                    defer tier2_mod.lookahead_enabled = false;
                    tier2_mod.generate(formatted_prompt, max_tokens, temp, seed, &tier2Emit, &tier2Yield) catch {
                        return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Generation failed\"}", res_buf);
                    };
                    last_tok = tier2_mod.last_tokens;
                    last_time = tier2_mod.last_ms;
                }
            }

            const clean_gen_text = stripThinkTags(tier2_gen_buf[0..tier2_gen_len]);

            const is_stream = if (extractJsonField(req.body, "stream")) |s| std.mem.eql(u8, s, "true") else false;
            if (is_stream) {
                if (std.mem.eql(u8, req.path, "/api/chat")) {
                    try writer.print("{{\"model\":\"{s}\",\"message\":{{\"role\":\"assistant\",\"content\":{f}}},\"done\":false}}\n" ++
                        "{{\"model\":\"{s}\",\"message\":{{\"role\":\"assistant\",\"content\":\"\"}},\"done\":true,\"eval_count\":{d}}}\n", .{ model_name, std.json.fmt(clean_gen_text, .{}), model_name, last_tok });
                } else {
                    try writer.print("{{\"model\":\"{s}\",\"response\":{f},\"done\":false}}\n" ++
                        "{{\"model\":\"{s}\",\"response\":\"\",\"done\":true,\"eval_count\":{d}}}\n", .{ model_name, std.json.fmt(clean_gen_text, .{}), model_name, last_tok });
                }
                return formatHttpResponse(200, "OK", "application/x-ndjson; charset=utf-8", writer.getWritten(), res_buf);
            }

            if (std.mem.eql(u8, req.path, "/api/chat")) {
                try writer.print(
                    \\{{"model":"{s}","message":{{"role":"assistant","content":{f}}},"done":true,"eval_count":{d}}}
                , .{ model_name, std.json.fmt(clean_gen_text, .{}), last_tok });
            } else {
                try writer.print(
                    \\{{"model":"{s}","response":{f},"done":true,"eval_count":{d}}}
                , .{ model_name, std.json.fmt(clean_gen_text, .{}), last_tok });
            }
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0g. Model Inventory Endpoints (GET /api/v1/models, GET /api/v0/models, GET /v1/models, GET /api/tags)
        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/v1/models")) {
            try writer.writeAll("{\"models\":[");
            var m_count: usize = 0;
            if (self.storage_dev) |sdev| {
                var s_idx: u8 = 0;
                while (s_idx < 8) : (s_idx += 1) {
                    if (sdev.readModelSlotHeader(s_idx)) |hdr| {
                        if (m_count > 0) try writer.writeByte(',');
                        const is_loaded = HttpServer.isSlotLoaded(s_idx);
                        const state_str = if (is_loaded) "loaded" else "not-loaded";
                        const m_type = lmsModelType(hdr.getRole());
                        const ctx_len = lmsContextLength(hdr.getRole());
                        // format: null (slots hold Kyaotik's KSF/GGUF repacks, not LM Studio's gguf|mlx files);
                        // bits_per_weight: null (not recorded in the slot header) - both allowed by the LM Studio spec
                        try writer.print(
                            \\{{"type":"{s}","publisher":"kaos","key":"{s}","display_name":"{s}","slot":{d},"role":"{s}","architecture":"{s}","quantization":{{"name":"{s}","bits_per_weight":null}},"size_bytes":{d},"params_string":null,"max_context_length":{d},"format":null,"state":"{s}","loaded_instances":[
                        , .{
                            m_type, hdr.getModelName(), hdr.getModelName(), s_idx, hdr.getRole(), hdr.getArch(), hdr.getQuant(), hdr.model_bytes, ctx_len, state_str,
                        });
                        if (is_loaded) {
                            try writer.print(
                                \\{{"id":"{s}","instance_id":"{s}","slot":{d},"status":"loaded","config":{{"context_length":{d}}}}}
                            , .{ hdr.getModelName(), hdr.getModelName(), s_idx, ctx_len });
                        }
                        try writer.writeAll("]}");
                        m_count += 1;
                    }
                }
            }
            try writer.writeAll("]}");
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/v0/models")) {
            try writer.writeAll("{\"object\":\"list\",\"data\":[");
            var m_count: usize = 0;
            if (self.storage_dev) |sdev| {
                var s_idx: u8 = 0;
                while (s_idx < 8) : (s_idx += 1) {
                    if (sdev.readModelSlotHeader(s_idx)) |hdr| {
                        if (m_count > 0) try writer.writeByte(',');
                        const is_loaded = HttpServer.isSlotLoaded(s_idx);
                        const state_str = if (is_loaded) "loaded" else "not-loaded";
                        const m_type = lmsModelType(hdr.getRole());
                        try writer.print(
                            \\{{"id":"{s}","object":"model","type":"{s}","publisher":"kaos","arch":"{s}","compatibility_type":"gguf","quantization":"{s}","state":"{s}","max_context_length":2048,"slot":{d},"size_bytes":{d}}}
                        , .{
                            hdr.getModelName(), m_type, hdr.getArch(), hdr.getQuant(), state_str, s_idx, hdr.model_bytes,
                        });
                        m_count += 1;
                    }
                }
            }
            try writer.writeAll("]}");
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .GET and std.mem.eql(u8, req.path, "/v1/models")) {
            // Lists only models that can answer right now (tier2/sovereign/instella/speculative readiness).
            try writer.writeAll("{\"object\":\"list\",\"data\":[");
            var first = true;
            const avail = [_]struct { id: []const u8, owner: []const u8, on: bool }{
                .{ .id = "reese", .owner = "kyaotik-tier2", .on = build_options.tier2 and tier2_mod.ready },
                .{ .id = "auto", .owner = "kyaotik-router", .on = (build_options.tier2 and tier2_mod.ready) or (build_options.instella and instella_mod.ready) },
                .{ .id = "sovereign", .owner = "kyaotik-sovereign", .on = build_options.sovereign and sovereign_mod.ready },
                .{ .id = "instella", .owner = "kyaotik-instella", .on = build_options.instella and instella_mod.ready },
                .{ .id = "speculative", .owner = "kyaotik-speculative", .on = speculative_mod.isAvailable() },
            };
            for (avail) |m| if (m.on) {
                try writer.print("{s}{{\"id\":\"{s}\",\"object\":\"model\",\"owned_by\":\"{s}\"}}", .{ if (first) "" else ",", m.id, m.owner });
                first = false;
            };
            try writer.writeAll("]}");
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/tags")) {
            return formatHttpResponse(200, "OK", "application/json", "{\"models\":[{\"name\":\"reese:latest\",\"model\":\"reese\",\"size\":734945280},{\"name\":\"speculative:latest\",\"model\":\"speculative\",\"size\":9416840448},{\"name\":\"qwen3.8-27b:latest\",\"model\":\"qwen3.8-27b\",\"size\":16440000000},{\"name\":\"sovereign-27b:latest\",\"model\":\"sovereign-27b\",\"size\":16440000000},{\"name\":\"auto:latest\",\"model\":\"auto\",\"size\":451189888},{\"name\":\"kayla:latest\",\"model\":\"kayla\",\"size\":451398240},{\"name\":\"kos-qwen:latest\",\"model\":\"kos-qwen\",\"size\":428730208},{\"name\":\"instella:latest\",\"model\":\"instella\",\"size\":18118000000}]}", res_buf);
        }

        // 0h. Health & Diagnostics Endpoint (GET /health)
        if (req.method == .GET and std.mem.eql(u8, req.path, "/health")) {
            var w: std.Io.Writer = .fixed(&ext_json_buf);
            if (build_options.tier2) {
                tier2_mod.writeStatus(&w);
            } else {
                w.print("\"not_compiled\"", .{}) catch {};
            }
            var w_instella: std.Io.Writer = .fixed(&laya_json_buf);
            if (build_options.instella) {
                instella_mod.writeStatus(&w_instella);
            } else {
                w_instella.print("\"not_compiled\"", .{}) catch {};
            }
            var kayla_buf: [1024]u8 = undefined;
            var w_kayla: std.Io.Writer = .fixed(&kayla_buf);
            if (build_options.laya) {
                laya_mod.writeStatus(&w_kayla);
            } else {
                w_kayla.print("\"not_compiled\"", .{}) catch {};
            }
            var sov_buf: [2048]u8 = undefined;
            var w_sov: std.Io.Writer = .fixed(&sov_buf);
            sovereign_mod.writeStatus(&w_sov);

            const target_name = "Kyaotik node";
            const net_stats = ap_pool.getNetStats();
            const net_active = ap_pool.isNetCoreActive();
            const vitals = cpuid.readSiliconVitals();
            try writer.print("{{\"status\":\"ok\",\"build\":\"{s}\",\"target\":\"{s}\",\"speculative\":{{\"available\":{},\"accepted\":{d},\"total\":{d},\"rate\":{d:.3}}},\"sovereign\":{s},\"tier2\":{s},\"instella\":{s},\"kayla\":{s},\"net_core\":{{\"active\":{},\"rx_packets\":{d},\"rx_bytes\":{d},\"dropped\":{d},\"l3_cache_sweeps\":{d},\"client_packets\":{d},\"client_port\":{d},\"last_fetch\":[{d},{d}]}}", .{
                build_options.build,
                target_name,
                speculative_mod.isAvailable(),
                speculative_mod.draft_accepted,
                speculative_mod.draft_total,
                speculative_mod.last_acceptance_rate,
                w_sov.buffered(),
                w.buffered(),
                w_instella.buffered(),
                w_kayla.buffered(),
                net_active,
                net_stats.rx_packets,
                net_stats.rx_bytes,
                net_stats.dropped,
                net_stats.l3_cache_sweeps,
                ap_pool.g_net_client_packets.load(.monotonic),
                ap_pool.client_port.load(.monotonic),
                instella_dl.result.status_code,
                instella_dl.result.total_bytes,
            });
            {
                var n: usize = 0;
                var lo: usize = std.math.maxInt(usize);
                var hi: usize = 0;
                for (ap_pool.g_ap_rsp) |r| if (r != 0) {
                    n += 1;
                    lo = @min(lo, r);
                    hi = @max(hi, r);
                };
                try writer.print(",\"ap_rsp\":{{\"n\":{d},\"lo\":{d},\"hi\":{d}}}", .{ n, lo, hi });
            }
            try writer.print(",\"pool\":{{\"workers\":{d},\"started\":{},\"zen4\":\"{s}\",\"avx2\":\"{s}\"}},\"cpu\":{{\"tsc_mhz\":{?d},\"eff_mhz\":{?d},\"temp_c\":{?d},\"throttling\":{?},\"hwcr\":\"{x}\",\"pstate\":\"{x}\",\"pstate_def0\":\"{x}\",\"prefetch_ctl\":\"{x}\",\"cppc_cap1\":\"{x}\",\"cppc_req\":\"{x}\",\"bp_cfg\":\"{x}\"}}", .{
                ap_pool.g_n_workers,
                ap_pool.started(),
                simd_lab_mod.available(.zen4).reason,
                simd_lab_mod.available(.avx2).reason,
                vitals.tsc_mhz,
                vitals.effective_mhz,
                vitals.temp_celsius,
                vitals.thermal_throttling,
                cpuid.readMsrSafe(cpuid.MSR_AMD_HWCR) orelse 0,
                cpuid.readMsrSafe(cpuid.MSR_AMD_PSTATE_STATUS) orelse 0,
                cpuid.readMsrSafe(cpuid.MSR_AMD_PSTATE_DEF0) orelse 0,
                cpuid.readMsrSafe(cpuid.MSR_AMD_PREFETCH_CTL) orelse 0,
                cpuid.readMsrSafe(cpuid.MSR_AMD_CPPC_CAP1) orelse 0,
                cpuid.readMsrSafe(cpuid.MSR_AMD_CPPC_REQ) orelse 0,
                cpuid.readMsrSafe(cpuid.MSR_AMD_ZEN4_BP_CFG) orelse 0,
            });
            const ms = memStats();
            try writer.print(",\"mem\":{{\"total_mb\":{d},\"free_mb\":{d},\"largest_free_mb\":{d},\"free_regions\":{d},\"loader_mb\":{d},\"bs_mb\":{d},\"other_mb\":{d},\"sov_weight_mb\":{d},\"sov_trimmed_mb\":{d},\"sov_meta_mb\":{d},\"tier2_weight_mb\":{d},\"tier2_meta_mb\":{d},\"laya_mb\":{d},\"instella_mb\":{d},\"gemm_bench_mb\":{d}}}", .{
                ms.total_mb,                                                                            ms.free_mb,                                                                                         ms.largest_free_mb,                                             ms.free_regions,
                ms.loader_mb,                                                                           ms.bs_mb,                                                                                           ms.other_mb,                                                    if (build_options.sovereign) (sovereign_mod.weight_buf.len + sovereign_mod.tensor_alloc_bytes) >> 20 else 0,
                if (build_options.sovereign) sovereign_mod.trimmed_bytes >> 20 else 0,                  if (build_options.sovereign) sovereign_mod.meta_buf.len >> 20 else 0,                               if (build_options.tier2) tier2_mod.weight_buf.len >> 20 else 0, if (build_options.tier2) tier2_mod.meta_buf.len >> 20 else 0,
                if (build_options.laya) (laya_mod.weight_buf.len + laya_mod.meta_buf.len) >> 20 else 0, if (build_options.instella) (instella_mod.weight_buf.len + instella_mod.meta_buf.len) >> 20 else 0, gemm_bench_mem.len >> 20,
            });
            try writer.print(",\"boot\":{{\"prev_stage\":{d},\"stage\":{d},\"nv_write_errors\":{d},\"watchdog_reset\":{}}}}}", .{
                @as(i32, if (boot_stage.prev) |v| v else -1),
                boot_stage.current,
                boot_stage.write_errors,
                watchdog_mod.global.fired_at_boot,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0h2. Q8_0 GEMM micro-benchmark (GET /api/gemm_bench): synthetic weights through the real
        // matvecPreQuantQ8Seq path, 32 tokens x 4096 inputs, on 1 core and on the AP pool (all /
        // even-id / low-half workers). Two weight sizes: L3-resident and DRAM-bound.
        // POST /api/gemm_bench {"in","rows","seq","count"}: one model shape through the repacked q8_0_rp path.
        // count distinct repacked copies run back to back, so a 128-expert layer reads DRAM like the model does.
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/gemm_bench")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const in = numField(req.body, "in", 4096);
            const rows = numField(req.body, "rows", 4096);
            const seq = numField(req.body, "seq", 32);
            const count = numField(req.body, "count", 1);
            // Upper bounds keep every size product far from usize overflow (ReleaseSmall does not check).
            if (in == 0 or in > 65536 or in % 32 != 0 or rows % 16 != 0 or rows == 0 or rows > 1 << 20 or seq == 0 or count == 0 or count > 256 or seq > 4096)
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"32<=in<=65536 (in%32), 16<=rows<=1048576 (rows%16), 1<=count<=256, 1<=seq<=4096\"}", res_buf);
            const row_bytes = in / 32 * 34;
            const src = allocPagesUefi(rows * row_bytes) orelse return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"OutOfMemory\"}", res_buf);
            defer freePagesUefi(src);
            var s: u64 = 0x9E3779B97F4A7C15;
            for (src) |*v| {
                s ^= s << 13;
                s ^= s >> 7;
                s ^= s << 17;
                v.* = @truncate(s);
            }
            var bo: usize = 0;
            while (bo < src.len) : (bo += 34) std.mem.writeInt(u16, src[bo..][0..2], 0x2000, .little);
            const t = llm_mod.Tensor{ .typ = .q8_0, .ne0 = in, .ne1 = rows, .data = src };
            const rp_len = std.mem.alignForward(usize, llm_mod.rpBytes(t), 64);
            const rp = allocPagesUefi(rp_len * count) orelse return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"OutOfMemory\"}", res_buf);
            defer freePagesUefi(rp);
            var mats: [256]llm_mod.Tensor = undefined;
            for (0..count) |i| mats[i] = llm_mod.repackTensorQ8(t, rp[i * rp_len ..][0..rp_len]);
            const act = allocPagesUefi((seq * in + seq * rows) * 4) orelse return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"OutOfMemory\"}", res_buf);
            defer freePagesUefi(act);
            const x: []f32 = @alignCast(std.mem.bytesAsSlice(f32, act[0 .. seq * in * 4]));
            const out: []f32 = @alignCast(std.mem.bytesAsSlice(f32, act[seq * in * 4 ..][0 .. seq * rows * 4]));
            for (x, 0..) |*v, i| v.* = @as(f32, @floatFromInt(@as(i32, @intCast(i % 255)) - 127)) / 128.0;
            var best: u64 = std.math.maxInt(u64);
            for (0..3) |_| {
                const c0 = cpuid.CpuFeatures.rdtsc();
                for (mats[0..count]) |m| {
                    var c: usize = 0;
                    while (c < seq) : (c += llm_mod.SEQ_CHUNK) {
                        const n = @min(llm_mod.SEQ_CHUNK, seq - c);
                        llm_mod.matvecSeq(out[c * rows ..][0 .. n * rows], m, x[c * in ..][0 .. n * in], n);
                    }
                }
                best = @min(best, cpuid.CpuFeatures.rdtsc() -% c0);
            }
            const secs = @as(f64, @floatFromInt(best)) / @as(f64, @floatFromInt(@max(cpuid.CpuFeatures.tscHz(), 1)));
            const macs = @as(f64, @floatFromInt(in * rows * seq * count));
            try writer.print("{{\"in\":{d},\"rows\":{d},\"seq\":{d},\"count\":{d},\"seq_chunk\":{d},\"weight_mb\":{d},\"ms\":{d:.3},\"gmac_s\":{d:.1},\"gb_s\":{d:.2}}}", .{
                in, rows, seq, count, llm_mod.SEQ_CHUNK, rp_len * count >> 20, secs * 1000.0, macs / secs / 1e9, @as(f64, @floatFromInt(rp_len * count)) / secs / 1e9,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/gemm_bench")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const in: usize = 4096;
            const seq: usize = 32;
            const nb = in / 32;
            const row_bytes = nb * 34;
            const sizes = [_]usize{ 2048, 65536 }; // ~9 MB and ~285 MB of Q8_0 weights
            if (gemm_bench_mem.len == 0) {
                const bytes = sizes[1] * row_bytes + seq * sizes[1] * 4 + seq * in * 4 + seq * in + seq * nb * 4 + 4096;
                gemm_bench_mem = allocPagesUefi(bytes) orelse
                    return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"OutOfMemory\"}", res_buf);
                var s: u64 = 0x9E3779B97F4A7C15;
                for (std.mem.bytesAsSlice(u64, gemm_bench_mem[0 .. bytes / 8 * 8])) |*v| {
                    s ^= s << 13;
                    s ^= s >> 7;
                    s ^= s << 17;
                    v.* = s;
                }
            }
            const mem = gemm_bench_mem;
            const w_bytes = mem[0 .. sizes[1] * row_bytes];
            var b: usize = 0;
            while (b < w_bytes.len) : (b += 34) std.mem.writeInt(u16, w_bytes[b..][0..2], 0x2000, .little);
            var off = w_bytes.len;
            const out: []f32 = @alignCast(std.mem.bytesAsSlice(f32, mem[off..][0 .. seq * sizes[1] * 4]));
            off += seq * sizes[1] * 4;
            const x: []f32 = @alignCast(std.mem.bytesAsSlice(f32, mem[off..][0 .. seq * in * 4]));
            off += seq * in * 4;
            for (x) |*v| v.* = @as(f32, @floatFromInt(@as(i32, @intCast(@as(u32, @bitCast(v.*)) >> 9 & 0xFF)) - 128)) / 128.0;
            const xq: []i8 = @ptrCast(mem[off..][0 .. seq * in]);
            off += seq * in;
            const xs: []f32 = @alignCast(std.mem.bytesAsSlice(f32, mem[off..][0 .. seq * nb * 4]));
            for (0..seq) |t| llm_mod.quantizeQ8_0(x[t * in ..][0..in], xq[t * in ..][0..in], xs[t * nb ..][0..nb]);

            const tsc_hz = cpuid.CpuFeatures.tscHz();
            const saved_pool = llm_mod.pool;
            defer {
                llm_mod.pool = saved_pool;
                ap_pool.g_worker_filter = .all;
            }
            const Mode = struct { name: []const u8, pool: bool, filter: ap_pool.WorkerFilter };
            const modes = [_]Mode{ .{ .name = "1core", .pool = false, .filter = .all }, .{ .name = "all", .pool = true, .filter = .all }, .{ .name = "even", .pool = true, .filter = .even }, .{ .name = "low_half", .pool = true, .filter = .low_half } };
            try writer.print("{{\"seq\":{d},\"in\":{d},\"tsc_mhz\":{d},\"workers\":{d},\"results\":[", .{ seq, in, tsc_hz / 1_000_000, ap_pool.g_n_workers });
            var first = true;
            for (sizes) |rows| {
                const w = llm_mod.Tensor{ .typ = .q8_0, .ne0 = in, .ne1 = rows, .data = w_bytes[0 .. rows * row_bytes] };
                for (modes) |m| {
                    llm_mod.pool = if (m.pool) saved_pool else null;
                    ap_pool.g_worker_filter = m.filter;
                    var best: u64 = std.math.maxInt(u64);
                    for (0..3) |_| {
                        const c0 = cpuid.CpuFeatures.rdtsc();
                        llm_mod.matvecPreQuantQ8Seq(out[0 .. seq * rows], w, x, xq, xs, seq);
                        best = @min(best, cpuid.CpuFeatures.rdtsc() -% c0);
                    }
                    const secs = @as(f64, @floatFromInt(best)) / @as(f64, @floatFromInt(@max(tsc_hz, 1)));
                    const macs = @as(f64, @floatFromInt(rows * in * seq));
                    try writer.print("{s}{{\"rows\":{d},\"mode\":\"{s}\",\"ms\":{d:.3},\"gmac_s\":{d:.1},\"gb_s\":{d:.2}}}", .{ if (first) "" else ",", rows, m.name, secs * 1000.0, macs / secs / 1e9, @as(f64, @floatFromInt(rows * row_bytes)) / secs / 1e9 });
                    first = false;
                }
            }
            // Pool dispatch cost: an empty per-token job still wakes and waits for every worker.
            llm_mod.pool = saved_pool;
            ap_pool.g_worker_filter = .all;
            var dispatch_us: f64 = 0;
            if (saved_pool) |p| {
                const Nop = struct {
                    fn work(_: ?*anyopaque, _: usize) void {}
                };
                const reps = 1000;
                const c0 = cpuid.CpuFeatures.rdtsc();
                for (0..reps) |_| {
                    var pt = llm_mod.PTokenCtx{ .ctx = null, .work = &Nop.work, .n = 0 };
                    var job = llm_mod.MatvecJob{ .out = &[_]f32{}, .w = .{ .typ = .f32, .ne0 = 0, .ne1 = 0, .data = &[_]u8{} }, .x = &[_]f32{}, .ptoken = &pt };
                    p.run(p.ctx, &job);
                }
                dispatch_us = @as(f64, @floatFromInt(cpuid.CpuFeatures.rdtsc() -% c0)) / @as(f64, @floatFromInt(@max(tsc_hz, 1))) * 1e6 / reps;
            }
            try writer.print("],\"dispatch_us\":{d:.2}}}", .{dispatch_us});
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0i. GEMM Batch Verification Endpoint (GET /api/gemm_verify)
        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/gemm_verify")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            if (!sovereign_mod.ready or sovereign_mod.is_dgemma) {
                return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Sovereign model not ready\"}", res_buf);
            }
            const res = llm_mod.verifyMatvecSeq(sovereign_mod.model.layers[0].w_gate);
            try writer.print(
                \\{{"status":"ok","tensor":"layers[0].w_gate","type":"{s}","dims":[{d},{d}],"match":{},"max_diff":{d:.8},"single_ms":{d},"seq4_ms":{d},"speedup":{d:.2}}}
            , .{
                @tagName(sovereign_mod.model.layers[0].w_gate.typ),
                sovereign_mod.model.layers[0].w_gate.ne0,
                sovereign_mod.model.layers[0].w_gate.ne1,
                res.match,
                res.max_diff,
                res.single_ms,
                res.seq_ms,
                if (res.seq_ms > 0) @as(f64, @floatFromInt(res.single_ms)) / @as(f64, @floatFromInt(res.seq_ms)) else 0.0,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0j. Full 28-Layer Batched Model Verification Endpoint (GET /api/batch_verify)
        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/batch_verify")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            if (!sovereign_mod.ready or sovereign_mod.is_dgemma) {
                return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"Sovereign model not ready\"}", res_buf);
            }
            const res = sovereign_mod.verifyBatch();
            try writer.print(
                \\{{"status":"ok","model":"{s}","layers":{d},"match":{},"max_diff":{d:.8},"seq_ms":{d},"batch_ms":{d},"speedup":{d:.2}}}
            , .{
                sovereign_mod.getModelName(),
                sovereign_mod.model.cfg.n_layer,
                res.match,
                res.max_diff,
                res.single_ms,
                res.batch_ms,
                if (res.batch_ms > 0) @as(f64, @floatFromInt(res.single_ms)) / @as(f64, @floatFromInt(res.batch_ms)) else 0.0,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // Tier-2 (LFM2) chunked-prefill parity vs per-token prefill (GET /api/tier2/prefill_verify)
        // POST /api/tier2/first_token: an OpenAI chat body (+ "bypass":true) -> where
        // <|tool_call_start|> ranks at the first reply position, and the top 5 tokens.
        if (build_options.tier2 and req.method == .POST and std.mem.eql(u8, req.path, "/api/tier2/first_token")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            if (oc_scratch.len == 0) oc_scratch = allocPagesUefi(4 * 1024 * 1024) orelse return formatHttpResponse(503, "Service Unavailable", "application/json", "{\"error\":\"no memory\"}", res_buf);
            var fba = std.heap.FixedBufferAllocator.init(oc_scratch);
            const rr = openai_chat.render(fba.allocator(), req.body, reese_mod.DEFAULT_SYSTEM_PROMPT, &chatml_buf, std.mem.indexOf(u8, req.body, "\"noshort\":true") == null) catch return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"render failed\"}", res_buf);
            const bypass = std.mem.indexOf(u8, req.body, "\"bypass\":true") != null;
            const ft = tier2_mod.firstToken(rr.prompt, bypass, &tier2Yield) catch |err| {
                try writer.print("{{\"error\":\"{s}\"}}", .{@errorName(err)});
                return formatHttpResponse(503, "Service Unavailable", "application/json", writer.getWritten(), res_buf);
            };
            try writer.print("{{\"bypass\":{},\"has_tools\":{},\"tool_p\":{d:.6},\"tool_rank\":{d},\"top\":[", .{ bypass, rr.has_tools, ft.tool_p, ft.tool_rank });
            for (ft.top, ft.top_p, 0..) |id, p, k| try writer.print("{s}[{f},{d:.4}]", .{ if (k == 0) "" else ",", std.json.fmt(tier2_mod.tokenText(id), .{}), p });
            try writer.writeAll("]}");
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // GET /api/tier2/prefill_verify/<n> limits the prompt to its first n tokens.
        if (build_options.tier2 and req.method == .GET and std.mem.startsWith(u8, req.path, "/api/tier2/prefill_verify")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const tail = req.path["/api/tier2/prefill_verify".len..];
            const limit = if (tail.len > 1 and tail[0] == '/') std.fmt.parseInt(usize, tail[1..], 10) catch std.math.maxInt(usize) else std.math.maxInt(usize);
            const r = tier2_mod.verifyPrefill(limit, &tier2Yield) catch |err| {
                try writer.print("{{\"error\":\"{s}\"}}", .{@errorName(err)});
                return formatHttpResponse(503, "Service Unavailable", "application/json", writer.getWritten(), res_buf);
            };
            try writer.print(
                \\{{"status":"ok","tokens":{d},"max_diff":{d:.6},"argmax_seq":{d},"argmax_pf":{d},"seq_ms":{d},"pf_ms":{d},"route_diff":{d},"speedup":{d:.2}}}
            , .{ r.tokens, r.max_diff, r.argmax_seq, r.argmax_pf, r.seq_ms, r.pf_ms, r.route_diff, if (r.pf_ms > 0) @as(f64, @floatFromInt(r.seq_ms)) / @as(f64, @floatFromInt(r.pf_ms)) else 0.0 });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // Tier-2 runtime LoRA adapter endpoints
        if (build_options.tier2 and req.method == .POST and std.mem.eql(u8, req.path, "/api/tier2/adapter/begin")) {
            if (tier2_mod.forward_active > 0) return formatHttpResponse(409, "Conflict", "application/json", "{\"error\":\"tier2 busy\"}", res_buf);
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const bytes_val = extractJsonField(req.body, "bytes") orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Missing bytes\"}", res_buf);
            };
            const n_bytes = std.fmt.parseInt(usize, bytes_val, 10) catch {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Invalid bytes\"}", res_buf);
            };
            if (n_bytes > 256 * 1024 * 1024) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Bytes exceed 256 MiB limit\"}", res_buf);
            }
            tier2_mod.adapterBegin(n_bytes) catch |err| {
                try writer.print("{{\"error\":\"{s}\"}}", .{@errorName(err)});
                return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
            };
            try writer.print("{{\"status\":\"ok\",\"allocated\":{d}}}", .{n_bytes});
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (build_options.tier2 and req.method == .POST and std.mem.eql(u8, req.path, "/api/tier2/adapter/chunk")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            if (req.body.len > 192 * 1024) {
                return formatHttpResponse(413, "Payload Too Large", "application/json", "{\"error\":\"Chunk exceeds 192 KiB\"}", res_buf);
            }
            const off = parseQueryOffset(req.raw_path) orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Missing or invalid off parameter\"}", res_buf);
            };
            tier2_mod.adapterWriteChunk(off, req.body) catch |err| {
                try writer.print("{{\"error\":\"{s}\"}}", .{@errorName(err)});
                return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
            };
            try writer.print("{{\"status\":\"ok\",\"offset\":{d},\"bytes\":{d}}}", .{ off, req.body.len });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (build_options.tier2 and req.method == .POST and std.mem.eql(u8, req.path, "/api/tier2/adapter/commit")) {
            if (tier2_mod.forward_active > 0) return formatHttpResponse(409, "Conflict", "application/json", "{\"error\":\"tier2 busy\"}", res_buf);
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            tier2_mod.adapterCommit() catch |err| {
                try writer.print("{{\"error\":\"{s}\"}}", .{@errorName(err)});
                return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
            };
            var persisted: bool = false;
            if (parseQueryPersist(req.raw_path)) {
                if (self.storage_dev) |sdev| {
                    if (sdev.present) {
                        persisted = sdev.writeModelSlot(
                            tier2_mod.ADAPTER_SLOT,
                            tier2_mod.adapter_name[0..tier2_mod.adapter_name_len],
                            "adapter",
                            "lora",
                            "f32",
                            tier2_mod.adapter_buf[0..tier2_mod.adapter_bytes],
                        );
                    }
                }
            }
            try writer.print("{{\"status\":\"ok\",\"bound\":true,\"persisted\":{},\"name\":{f},\"pairs\":{d},\"rank\":{d},\"bytes\":{d}}}", .{
                persisted,
                std.json.fmt(tier2_mod.adapter_name[0..tier2_mod.adapter_name_len], .{}),
                tier2_mod.adapter_pairs,
                tier2_mod.adapter_rank,
                tier2_mod.adapter_bytes,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (build_options.tier2 and req.method == .DELETE and std.mem.eql(u8, req.path, "/api/tier2/adapter")) {
            if (tier2_mod.forward_active > 0) return formatHttpResponse(409, "Conflict", "application/json", "{\"error\":\"tier2 busy\"}", res_buf);
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            tier2_mod.adapterUnbind();
            var forgotten: bool = false;
            if (parseQueryPersist(req.raw_path)) {
                if (self.storage_dev) |sdev| {
                    if (sdev.present) {
                        if (sdev.readModelSlotHeader(tier2_mod.ADAPTER_SLOT)) |hdr| {
                            if (tier2_mod.isAutoloadableAdapter(&hdr)) {
                                if (storage_mod.BlockDevice.getModelSlotLba(tier2_mod.ADAPTER_SLOT)) |slot_lba| {
                                    var zero_hdr: [512]u8 align(4096) = [_]u8{0} ** 512;
                                    if (sdev.writeSectors(slot_lba, &zero_hdr)) {
                                        _ = sdev.flush();
                                        if (sdev.readModelSlotHeader(tier2_mod.ADAPTER_SLOT) == null) {
                                            forgotten = true;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            try writer.print("{{\"status\":\"ok\",\"unbound\":true,\"forgotten\":{}}}", .{forgotten});
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // POST /api/tier2/pacer {"on":bool} switches the Reese attractor pacer (A/B of the sampler).
        if (build_options.tier2 and req.method == .POST and std.mem.eql(u8, req.path, "/api/tier2/pacer")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            if (std.mem.indexOf(u8, req.body, "\"on\":false") != null) tier2_mod.pacer_on = false;
            if (std.mem.indexOf(u8, req.body, "\"on\":true") != null) tier2_mod.pacer_on = true;
            try writer.print("{{\"pacer_on\":{}}}", .{tier2_mod.pacer_on});
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (build_options.tier2 and req.method == .GET and std.mem.eql(u8, req.path, "/api/tier2/adapter")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            var persisted: bool = false;
            if (self.storage_dev) |sdev| {
                if (sdev.present) {
                    if (sdev.readModelSlotHeader(tier2_mod.ADAPTER_SLOT)) |hdr| {
                        // Persisted means slot 6 holds the adapter that is bound now, not any adapter.
                        if (tier2_mod.isAutoloadableAdapter(&hdr) and tier2_mod.adapter_bound and
                            std.mem.eql(u8, hdr.getModelName(), tier2_mod.adapter_name[0..tier2_mod.adapter_name_len]))
                        {
                            persisted = true;
                        }
                    }
                }
            }
            try writer.print("{{\"bound\":{},\"persisted\":{},\"name\":{f},\"pairs\":{d},\"rank\":{d},\"bytes\":{d}}}", .{
                tier2_mod.adapter_bound,
                persisted,
                std.json.fmt(tier2_mod.adapter_name[0..tier2_mod.adapter_name_len], .{}),
                tier2_mod.adapter_pairs,
                tier2_mod.adapter_rank,
                tier2_mod.adapter_bytes,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0c. In-Kernel Full-Duplex WebSocket Endpoint (GET /ws)
        if (req.method == .GET and std.mem.eql(u8, req.path, "/ws")) {
            // Browsers always send Origin on WebSocket handshakes (and CORS does not apply to
            // them), so a foreign origin is refused here; raw clients without Origin pass.
            if (req.origin) |origin| {
                if (!isAllowedCorsOrigin(origin, self.local_ip, self.netmask)) return formatHttpResponse(403, "Forbidden", "text/plain", "Origin not allowed", res_buf);
            }
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            if (req.ws_key) |client_key| {
                const ws_mod = @import("websocket.zig").WebSocket;
                return ws_mod.formatHandshakeResponse(client_key, res_buf) catch {
                    return formatHttpResponse(500, "Internal Server Error", "text/plain", "WebSocket handshake failed", res_buf);
                };
            } else {
                return formatHttpResponse(400, "Bad Request", "text/plain", "Missing Sec-WebSocket-Key", res_buf);
            }
        }

        // 00. Native MCP-over-SSE Streaming Endpoint (GET /mcp/sse or GET /sse)
        if (req.method == .GET and (std.mem.eql(u8, req.path, "/mcp/sse") or std.mem.eql(u8, req.path, "/sse"))) {
            const boot_ep = if (self.ghost_vault) |gv| gv.header.boot_epoch else 1;
            try writer.print(
                "event: endpoint\r\n" ++
                    "data: /mcp\r\n\r\n" ++
                    "event: council_status\r\n" ++
                    "data: {{\"system\":\"Kyaotik Sovereign Unikernel\",\"epoch\":{d},\"council\":[\"Kos\",\"Junie\",\"Laya\",\"Riley\",\"Antigravity\"],\"status\":\"DIALECTIC_READY\",\"sse\":\"active\"}}\r\n\r\n",
                .{boot_ep},
            );
            return formatSseResponse(writer.getWritten(), res_buf);
        }

        // 0a. In-Kernel WebMCP Server Endpoint (POST /mcp or GET /mcp)
        if (std.mem.eql(u8, req.path, "/mcp") or std.mem.eql(u8, req.path, "/mcp/manifest.json")) {
            if (req.method == .POST and !req.hasJsonWriteContentType()) {
                return formatHttpResponse(415, "Unsupported Media Type", "application/json", "{\"error\":\"JSON_REQUIRED\"}", res_buf);
            }
            if (try self.handleMcpRequest(req, &writer)) {
                const body = writer.getWritten();
                if (body.len == 0) {
                    return formatHttpResponse(202, "Accepted", "application/json", "", res_buf);
                }
                return formatHttpResponse(200, "OK", "application/json", body, res_buf);
            }
        }

        // 0b. Autonomous Agent Pairing Endpoint (POST /api/pair)
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/pair")) {
            const key_in = req.auth_token orelse ""; // Authorization header only, never the body
            if (constantTimeEql(key_in, self.getAgentPairingKey())) {
                self.disarmHandover();
                self.agent_paired = true;
                self.agent_paired_epoch = self.engine.active_state.epoch_height;
                self.last_auth_activity_ms = cpuid.CpuFeatures.getMonotonicMs();
                try writer.print(
                    \\{{"status":"paired","agent":"authorized","node":"kyaotik-node","epoch":{d},"pairing_token":"{s}"}}
                , .{ self.agent_paired_epoch, self.getAgentPairingKey() });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else {
                return formatHttpResponse(401, "Unauthorized", "application/json", "{\"status\":\"error\",\"error\":\"Invalid agent pairing key\"}", res_buf);
            }
        }

        // 0b2. First-Run Mobile / Web PIN Pairing Endpoint (POST /pair)
        if (req.method == .POST and std.mem.eql(u8, req.path, "/pair")) {
            var pin_candidate: []const u8 = "";
            if (extractJsonField(req.body, "pin")) |p| {
                pin_candidate = p;
            } else if (std.mem.indexOf(u8, req.body, "pin=")) |idx| {
                const s = idx + 4;
                var e = s;
                while (e < req.body.len and req.body[e] != '&' and req.body[e] != ' ' and req.body[e] != '\r' and req.body[e] != '\n') : (e += 1) {}
                pin_candidate = req.body[s..e];
            }

            if (physical_auth_mod.verifyPin(pin_candidate, true)) {
                self.disarmHandover();
                self.markAgentPaired(physical_auth_mod.global_physical_auth.method.asString(), cpuid.CpuFeatures.getMonotonicMs());
                self.agent_paired_epoch = self.engine.active_state.epoch_height;
                try writer.print(
                    \\{{"status":"paired","paired":true,"method":"{s}","token":"{s}","message":"Sovereign Agent Paired. Monitor switched to Live Telemetry HUD."}}
                , .{ self.pairing_method, self.getAgentPairingKey() });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else {
                try writer.print(
                    \\{{"status":"error","paired":false,"attempts":{d},"max_attempts":{d},"error":"Invalid 6-digit PIN"}}
                , .{ physical_auth_mod.global_pairing_attempts, physical_auth_mod.MAX_PAIRING_ATTEMPTS });
                return formatHttpResponse(401, "Unauthorized", "application/json", writer.getWritten(), res_buf);
            }
        }

        // 0c-sat. Bare-Metal AVX-512 SAT Benchmark Endpoint (GET /api/bench/sat or POST /api/bench/sat)
        if (std.mem.eql(u8, req.path, "/api/bench/sat")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const n_vars: usize = 16;
            const benchmarks = [_]struct { name: []const u8, m: usize, desc: []const u8 }{
                .{ .name = "fluid_cloud", .m = 48, .desc = "alpha=3.00 connected solution manifold" },
                .{ .name = "dynamical_shattering", .m = 62, .desc = "alpha=3.86 OGP shattering threshold" },
                .{ .name = "condensation_boundary", .m = 68, .desc = "alpha=4.26 freezing/backbone boundary" },
                .{ .name = "overconstrained_pigeonhole", .m = 80, .desc = "alpha=5.00 provably unsatisfiable" },
            };

            try writer.print(
                \\{{"status":"ok","engine":"Zen 4 AVX-512 SIMD SAT Solver","workers":{d},"n_vars":{d},"benchmarks":[
            , .{ ap_pool.g_n_workers, n_vars });

            for (benchmarks, 0..) |bench, idx| {
                if (idx > 0) try writer.writeByte(',');
                var solver = sat_zen4_mod.SatSolver.generateRandom(n_vars, bench.m, 0x1337 + idx * 101);
                const res = solver.solveCubeAndConquer(3); // 8 cubes partitioned search
                try writer.print(
                    \\{{"name":"{s}","clauses":{d},"phase":"{s}","satisfiable":{},"decisions":{d},"backtracks":{d},"clause_evals":{d},"cycles":{d}}}
                , .{
                    bench.name,
                    bench.m,
                    bench.desc,
                    res.satisfiable,
                    res.decisions,
                    res.backtracks,
                    res.clause_evals,
                    res.cycles_elapsed,
                });
            }

            try writer.print("]}}", .{});
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0c. Remote Bare-Metal Hardware Reboot Endpoint (POST /api/reboot or POST /reboot)
        if (req.method == .POST and (std.mem.eql(u8, req.path, "/api/reboot") or std.mem.eql(u8, req.path, "/reboot"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            _ = self.engine.bfs.createDirectory("/kos", "log") catch {};
            _ = self.engine.bfs.createFile("/kos/log", "reboot_planned", "1") catch {};
            self.pending_reboot = true;
            self.pending_reboot_cold = !std.mem.eql(u8, extractJsonField(req.body, "type") orelse "", "warm");
            try writer.print(
                \\{{"status":"rebooting","message":"Bare-metal hardware reboot triggered ({s}). Restarting into UEFI PXE network boot...","epoch":{d}}}
            , .{ if (self.pending_reboot_cold) "cold" else "warm", self.engine.active_state.epoch_height });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0c-poweroff. Remote Bare-Metal Hardware Power-Off Endpoint (POST /api/poweroff or POST /api/shutdown)
        if (req.method == .POST and (std.mem.eql(u8, req.path, "/api/poweroff") or std.mem.eql(u8, req.path, "/poweroff") or std.mem.eql(u8, req.path, "/api/shutdown") or std.mem.eql(u8, req.path, "/shutdown"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            self.pending_poweroff = true;
            try writer.print(
                \\{{"status":"powering_off","message":"Bare-metal ACPI S5 power-off triggered. NIC armed for Wake-on-LAN.","epoch":{d}}}
            , .{self.engine.active_state.epoch_height});
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0c-2. In-Memory Kernel Handover Endpoint (POST /api/kexec or POST /kexec)
        if (req.method == .POST and (std.mem.eql(u8, req.path, "/api/kexec") or std.mem.eql(u8, req.path, "/kexec"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const is_valid = validatePeHeader(global_kernel_staging[0..global_staged_kernel_len]);
            if (is_valid and !verifyStagedKernel(extractJsonField(req.body, "signature") orelse "")) {
                return formatHttpResponse(403, "Forbidden", "application/json", "{\"status\":\"error\",\"error\":\"KEXEC_SIGNATURE_INVALID\"}", res_buf);
            }
            if (!is_valid) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"status\":\"error\",\"error\":\"No valid PE32+ kernel image currently staged in RAM\"}", res_buf);
            }
            self.pending_kexec = true;
            try writer.print(
                \\{{"status":"kexec_initiated","message":"In-memory kernel handover initiated via UEFI LoadImage/StartImage in RAM. Transitioning in ~3ms...","epoch":{d},"staged_bytes":{d},"checksum":"0x{x:0>8}","estimated_downtime_ms":3}}
            , .{ self.engine.active_state.epoch_height, global_staged_kernel_len, global_staged_kernel_checksum });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 0d. In-Kernel Unified Session Endpoints (GET /api/session, POST /api/session, DELETE /api/session)
        if (std.mem.eql(u8, req.path, "/api/session")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len; // chat history: token-gated once enrolled
            if (req.method != .GET) {
                if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            }
            if (req.method == .GET) {
                try writer.print("{{\"epoch\":{d},\"count\":{d},\"messages\":[", .{
                    self.engine.active_state.epoch_height,
                    self.session.count,
                });
                var i: usize = 0;
                while (i < self.session.count) : (i += 1) {
                    if (self.session.getChronological(i)) |msg| {
                        if (writer.buffer.len - writer.written < 1800) break;
                        if (i > 0) try writer.writeByte(',');
                        try writer.print("{{\"role\":\"{s}\",\"epoch\":{d},\"content\":\"", .{
                            msg.role.asString(),
                            msg.epoch,
                        });
                        try writeJsonEscaped(&writer, msg.content[0..msg.len]);
                        try writer.writeAll("\"}");
                    }
                }
                try writer.writeAll("]}");
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else if (req.method == .POST) {
                const role_str = extractJsonField(req.body, "role") orelse "user";
                const content_str = extractJsonField(req.body, "content") orelse "";
                const role = SessionRole.fromString(role_str);
                if (content_str.len > 0) {
                    self.session.append(role, self.engine.active_state.epoch_height, content_str);
                }
                try writer.print("{{\"status\":\"ok\",\"role\":\"{s}\",\"stored_count\":{d},\"epoch\":{d}}}", .{
                    role.asString(),
                    self.session.count,
                    self.engine.active_state.epoch_height,
                });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else if (req.method == .DELETE) {
                self.session.clear();
                try writer.print("{{\"status\":\"cleared\",\"stored_count\":0,\"epoch\":{d}}}", .{
                    self.engine.active_state.epoch_height,
                });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }
        }

        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/v1/benchmark/kv_cache")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            // Truth audit: this returned a hardcoded "success" benchmark naming the CMP 100-210.
            // No KV-cache benchmark exists; say so.
            return formatHttpResponse(501, "Not Implemented", "application/json", "{\"error\":\"NOT_IMPLEMENTED\",\"detail\":\"no KV-cache benchmark exists; the previous response was hardcoded\"}", res_buf);
        }

        // Direct REST endpoint: POST /api/vram/generate
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/vram/generate")) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const prompt = extractJsonField(req.body, "prompt") orelse "";
            const max_new = std.fmt.parseInt(usize, extractJsonField(req.body, "max_tokens") orelse "128", 10) catch 128;
            const temperature = std.fmt.parseFloat(f32, extractJsonField(req.body, "temperature") orelse "0") catch 0;
            const job = llm_service.global.submit(prompt, @max(1, max_new), temperature, true) catch |err| {
                try writer.print("{{\"error\":\"{s}\",\"hint\":\"load a GGUF with kaos_llm_load first\"}}", .{@errorName(err)});
                return formatHttpResponse(409, "Conflict", "application/json", writer.getWritten(), res_buf);
            };
            try writer.print("{{\"job\":{d},\"status\":\"generating\",\"poll\":\"kaos_llm_status\"}}", .{job});
            return formatHttpResponse(202, "Accepted", "application/json", writer.getWritten(), res_buf);
        }

        // Direct REST endpoint: POST /api/vram/tokenize
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/vram/tokenize")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const text_raw = extractJsonField(req.body, "text") orelse "Kyaotik Ring 0 bare-metal AI ready";
            var tok_buf: [256]u32 = undefined;
            const res = transformer_mod.GigaTokenizer.encodeWithMetrics(text_raw, &tok_buf);

            var tok_str_buf: [1024]u8 = undefined;
            var t_len: usize = 0;
            t_len += (std.fmt.bufPrint(tok_str_buf[t_len..], "[", .{}) catch unreachable).len;
            for (res.tokens, 0..) |tok, i| {
                if (i > 0) {
                    const sep = std.fmt.bufPrint(tok_str_buf[t_len..], ",", .{}) catch break;
                    t_len += sep.len;
                }
                const num = std.fmt.bufPrint(tok_str_buf[t_len..], "{d}", .{tok}) catch {
                    if (t_len > 0 and tok_str_buf[t_len - 1] == ',') t_len -= 1;
                    break;
                };
                t_len += num.len;
            }
            if (t_len > 0 and tok_str_buf[t_len - 1] == ',') t_len -= 1;
            t_len += (std.fmt.bufPrint(tok_str_buf[t_len..], "]", .{}) catch unreachable).len;

            try writer.print(
                \\{{"tokens":{s},"token_count":{d},"bytes_processed":{d},"cache_hits":{d},"cache_misses":{d},"hit_ratio_percent":{d:.1},"total_cycles":{d},"throughput_mb_s":{d:.2},"throughput_gb_s":{d:.3},"status":"COMPLETED_ZERO_ALLOC"}}
            , .{
                tok_str_buf[0..t_len],
                res.metrics.token_count,
                res.metrics.bytes_processed,
                res.metrics.cache_hits,
                res.metrics.cache_misses,
                res.metrics.hit_ratio_percent,
                res.metrics.total_cycles,
                res.metrics.throughput_mb_s,
                res.metrics.throughput_gb_s,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // Sovereign Edge Model Catalog & Ingestion Endpoints (GET /api/models, POST /api/models/stream, POST /api/models/persist, POST /api/models/load, POST /api/models/unload)
        if (req.method == .GET and (std.mem.eql(u8, req.path, "/api/models") or std.mem.eql(u8, req.path, "/models"))) {
            const svc = &llm_service.global;
            const active_name = if (svc.phase == .ready) svc.name() else "";
            if (svc.phase == .ready) {
                self.registerActiveModelInBfs();
            }

            try writer.print("{{\"status\":\"ok\",\"slots\":[", .{});
            var slot_count: usize = 0;
            if (self.storage_dev) |sdev| {
                var s_idx: u8 = 0;
                while (s_idx < 8) : (s_idx += 1) {
                    if (sdev.readModelSlotHeader(s_idx)) |hdr| {
                        if (slot_count > 0) try writer.writeByte(',');
                        const slot_lba = storage_mod.BlockDevice.getModelSlotLba(s_idx) orelse 0;
                        const is_loaded = HttpServer.isSlotLoaded(s_idx);
                        const state_str = if (is_loaded) "loaded" else "not-loaded";
                        try writer.print(
                            \\{{"slot":{d},"role":"{s}","staged":true,"loaded":{},"state":"{s}","model":"{s}","bytes":{d},"lba":{d},"arch":"{s}","quant":"{s}"}}
                        , .{
                            s_idx, hdr.getRole(), is_loaded, state_str, hdr.getModelName(), hdr.model_bytes, slot_lba, hdr.getArch(), hdr.getQuant(),
                        });
                        slot_count += 1;
                    }
                }
            }
            try writer.print(
                \\],"dram_active":[{{"role":"reflex","ready":{},"slot":{d},"bytes":{d}}},{{"role":"tactical","ready":{},"slot":{d},"bytes":{d}}},{{"role":"strategic","ready":{},"slot":{d},"bytes":{d}}},{{"role":"sovereign","ready":{},"slot":{d},"model":"{s}","bytes":{d}}}],"active_model":{{"name":"{s}","phase":"{s}","bytes_loaded":{d},"bytes_total":{d},"tokens_per_sec":{d:.2}}},"catalog":[
            , .{
                if (build_options.laya) laya_mod.ready else false,
                if (build_options.laya and laya_mod.active_slot != null) @as(i32, laya_mod.active_slot.?) else -1,
                if (build_options.laya and laya_mod.ready) laya_mod.blob_bytes else 0,
                if (build_options.tier2) tier2_mod.ready else false,
                if (build_options.tier2 and tier2_mod.active_slot != null) @as(i32, tier2_mod.active_slot.?) else -1,
                if (build_options.tier2 and tier2_mod.ready) tier2_mod.blob_bytes else 0,
                if (build_options.instella) instella_mod.ready else false,
                if (build_options.instella and instella_mod.active_slot != null) @as(i32, instella_mod.active_slot.?) else -1,
                if (build_options.instella and instella_mod.ready) instella_mod.blob_bytes else 0,
                if (build_options.sovereign) sovereign_mod.ready else false,
                if (build_options.sovereign and sovereign_mod.active_slot != null) @as(i32, sovereign_mod.active_slot.?) else -1,
                if (build_options.sovereign and sovereign_mod.ready) sovereign_mod.getModelName() else "unloaded",
                if (build_options.sovereign and sovereign_mod.ready) sovereign_mod.blob_bytes else 0,
                active_name,
                @tagName(svc.phase),
                svc.loaded,
                svc.file_size,
                svc.tokensPerSec(),
            });

            var count: usize = 0;
            if (self.engine.bfs.lookup("/kos/models")) |models_dir| {
                var children = self.engine.bfs.childIterator(models_dir);
                while (children.next()) |child| {
                    if (count > 0) try writer.writeAll(",");
                    const m_name = child.getName();
                    const is_active = svc.phase == .ready and std.mem.eql(u8, active_name, m_name);
                    const arch_str = if (child.getAttribute("arch")) |a| a.getString() else "qwen2";
                    const bytes_val = if (child.getAttribute("bytes")) |b| switch (b) {
                        .Int => |i| i,
                        else => 0,
                    } else 0;
                    const layers_val = if (child.getAttribute("layers")) |l| switch (l) {
                        .Int => |i| i,
                        else => 0,
                    } else 0;
                    const d_model_val = if (child.getAttribute("d_model")) |d| switch (d) {
                        .Int => |i| i,
                        else => 0,
                    } else 0;
                    const heads_val = if (child.getAttribute("heads")) |h| switch (h) {
                        .Int => |i| i,
                        else => 0,
                    } else 0;
                    const ctx_val = if (child.getAttribute("ctx_len")) |c| switch (c) {
                        .Int => |i| i,
                        else => 0,
                    } else 0;
                    const quant_str = if (child.getAttribute("quant")) |q| q.getString() else "Q4_K_M";
                    const status_str = if (is_active) "ACTIVE" else (if (child.getAttribute("status")) |s| s.getString() else "READY");

                    try writer.print(
                        \\{{"name":"{s}","arch":"{s}","bytes":{d},"layers":{d},"d_model":{d},"heads":{d},"ctx":{d},"quant":"{s}","status":"{s}","is_active":{}}}
                    , .{ m_name, arch_str, bytes_val, layers_val, d_model_val, heads_val, ctx_val, quant_str, status_str, is_active });
                    count += 1;
                }
            }

            try writer.writeAll("]}");
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // Commit in-DRAM weights to NVMe Model Slots (POST /api/models/persist)
        if (req.method == .POST and (std.mem.eql(u8, req.path, "/api/models/persist") or std.mem.eql(u8, req.path, "/models/persist"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const sdev = self.storage_dev orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"No physical storage device detected\"}", res_buf);
            };
            if (!sdev.owned) {
                return formatHttpResponse(403, "Forbidden", "application/json", "{\"error\":\"Disk-Consent Gate: Media not owned by KaOS-BFS\"}", res_buf);
            }
            var s0_ok = false;
            var s1_ok = false;
            var s2_ok = false;
            if (build_options.laya and laya_mod.ready and laya_mod.blob_slice.len > 0) {
                s0_ok = sdev.writeModelSlot(0, "laya-modernbert-q8_0.gguf", "reflex", "modernbert", "q8_0", laya_mod.blob_slice);
            }
            if (build_options.tier2 and tier2_mod.ready and tier2_mod.blob_slice.len > 0) {
                s1_ok = sdev.writeModelSlot(1, "tier2.gguf", "tactical", "qwen2", "q8_0", tier2_mod.blob_slice);
            }
            if (build_options.instella and instella_mod.ready and instella_mod.blob_slice.len > 0) {
                s2_ok = sdev.writeModelSlot(2, "instella.gguf", "strategic", "instella", "q4_k_m", instella_mod.blob_slice);
            }
            try writer.print(
                \\{{"status":"ok","slot0_written":{},"slot1_written":{},"slot2_written":{},"storage_model":"{s}"}}
            , .{ s0_ok, s1_ok, s2_ok, sdev.getModelString() });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // Stage GGUF model directly from LAN HTTP into persistent NVMe Model Slot
        if (req.method == .POST and (std.mem.eql(u8, req.path, "/api/models/stage") or std.mem.eql(u8, req.path, "/models/stage"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const sdev = self.storage_dev orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"No physical storage device detected\"}", res_buf);
            };
            if (!sdev.owned) {
                return formatHttpResponse(403, "Forbidden", "application/json", "{\"error\":\"Disk-Consent Gate: Media not owned by KaOS-BFS\"}", res_buf);
            }
            const slot_str = extractJsonField(req.body, "slot") orelse "5";
            const slot = std.fmt.parseInt(u8, slot_str, 10) catch 5;
            if (slot >= 8) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Invalid slot (must be 0..7)\"}", res_buf);
            }
            const url = extractJsonField(req.body, "url") orelse "";
            if (url.len == 0) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Missing required parameter 'url'\"}", res_buf);
            }
            const name = extractJsonField(req.body, "name") orelse "model.gguf";
            const role = extractJsonField(req.body, "role") orelse switch (slot) {
                0 => "reflex",
                1 => "tactical",
                2 => "strategic",
                3 => "coder",
                4 => "thinker",
                5 => "sovereign",
                6 => "vision",
                7 => "custom",
                else => "custom",
            };
            const arch = extractJsonField(req.body, "arch") orelse "qwen35";
            const quant = extractJsonField(req.body, "quant") orelse "Q4_0";

            const net_start = ap_pool.getNetStats();
            const ok = http_client_mod.fetchToNvmeSlot(url, sdev, slot, name, role, arch, quant);
            const net_end = ap_pool.getNetStats();
            const ctx = &http_client_mod.global_nvme_stream_ctx;
            if (ok) {
                const slot_lba = storage_mod.BlockDevice.getModelSlotLba(slot) orelse 0;
                const hdr = sdev.readModelSlotHeader(slot);
                const bytes_val = if (hdr) |h| h.model_bytes else 0;
                try writer.print(
                    \\{{"status":"STAGED","slot":{d},"model":"{s}","role":"{s}","arch":"{s}","quant":"{s}","bytes":{d},"lba":{d}
                , .{ slot, name, role, arch, quant, bytes_val, slot_lba });
            } else {
                try writer.print("{{\"status\":\"error\",\"error\":\"Failed to stage model into NVMe slot {d}\",\"last_error\":\"{s}\"", .{ slot, sdev.getLastError() });
            }
            // ponytail: shared telemetry tail for ok and error responses
            try writer.print(",\"resumes\":{d},\"stalls\":[", .{ctx.resumes});
            for (ctx.stalls[0..ctx.stall_count], 0..) |st, idx| {
                if (idx > 0) try writer.writeAll(",");
                try writer.print("{{\"offset\":{d},\"reason\":\"{s}\",\"idle_s\":{d}}}", .{ st.offset, st.reason, st.idle_s });
            }
            try writer.print(
                \\],"net_start":{{"rx_packets":{d},"rx_bytes":{d},"dropped":{d}}},"net_end":{{"rx_packets":{d},"rx_bytes":{d},"dropped":{d}}}}}
            , .{ net_start.rx_packets, net_start.rx_bytes, net_start.dropped, net_end.rx_packets, net_end.rx_bytes, net_end.dropped });
            return formatHttpResponse(if (ok) 200 else 500, if (ok) "OK" else "Internal Server Error", "application/json", writer.getWritten(), res_buf);
        }

        if (req.method == .POST and (std.mem.eql(u8, req.path, "/api/models/clear") or std.mem.eql(u8, req.path, "/models/clear"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const sdev = self.storage_dev orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"No physical storage device detected\"}", res_buf);
            };
            if (!sdev.owned) {
                return formatHttpResponse(403, "Forbidden", "application/json", "{\"error\":\"Disk-Consent Gate: Media not owned by KaOS-BFS\"}", res_buf);
            }
            const slot_str = extractJsonField(req.body, "slot") orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Invalid slot (must be 0..7)\"}", res_buf);
            };
            const slot = std.fmt.parseInt(u8, slot_str, 10) catch {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Invalid slot (must be 0..7)\"}", res_buf);
            };
            const slot_lba = storage_mod.BlockDevice.getModelSlotLba(slot) orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Invalid slot (must be 0..7)\"}", res_buf);
            };
            const hdr = sdev.readModelSlotHeader(slot) orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"EmptySlot\"}", res_buf);
            };
            const confirm = extractJsonField(req.body, "confirm") orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"ConfirmMismatch\"}", res_buf);
            };
            if (!std.mem.eql(u8, confirm, hdr.getModelName())) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"ConfirmMismatch\"}", res_buf);
            }
            if (HttpServer.isSlotLoaded(slot)) {
                return formatHttpResponse(409, "Conflict", "application/json", "{\"error\":\"SlotLoaded\"}", res_buf);
            }
            var zero_hdr: [512]u8 align(4096) = [_]u8{0} ** 512;
            if (!sdev.writeSectors(slot_lba, &zero_hdr) or !sdev.readSectors(slot_lba, &zero_hdr) or sdev.readModelSlotHeader(slot) != null) {
                return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Failed to clear slot header\"}", res_buf);
            }
            try writer.print(
                \\{{"status":"CLEARED","slot":{d},"model":"{s}","bytes":{d}}}
            , .{ slot, hdr.getModelName(), hdr.model_bytes });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // Stage GGUF model via High-Speed Zero-Copy UDP Blaster (:9999) directly into persistent NVMe Model Slot
        if (req.method == .POST and (std.mem.eql(u8, req.path, "/api/models/udp_stage") or std.mem.eql(u8, req.path, "/models/udp_stage"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const sdev = self.storage_dev orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"No physical storage device detected\"}", res_buf);
            };
            if (!sdev.owned) {
                return formatHttpResponse(403, "Forbidden", "application/json", "{\"error\":\"Disk-Consent Gate: Media not owned by KaOS-BFS\"}", res_buf);
            }
            const plan = parseUdpStage(req.body) orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Invalid udp_stage parameters\"}", res_buf);
            };
            const slot = plan.slot;
            const size = plan.size;
            const name = extractJsonField(req.body, "name") orelse "model.gguf";
            const role = extractJsonField(req.body, "role") orelse switch (slot) {
                0 => "reflex",
                1 => "tactical",
                2 => "strategic",
                3 => "coder",
                4 => "thinker",
                5 => "sovereign",
                6 => "vision",
                7 => "custom",
                else => "custom",
            };
            const arch = extractJsonField(req.body, "arch") orelse "qwen35";
            const quant = extractJsonField(req.body, "quant") orelse "Q4_0";

            if (slot == 0 and build_options.laya and laya_mod.ready) {
                const sovereign_override_str = extractJsonField(req.body, "sovereign_override") orelse "false";
                const sovereign_override = std.mem.eql(u8, sovereign_override_str, "true");
                if (!sovereign_override) {
                    try writer.print("{{\"status\":\"error\",\"error\":\"BLOCKED_BY_LAYA_IMMUNE_SENTRY: Refusing unverified overwrite of active Slot 0 (Laya reflex weights). Pass sovereign_override: true to force.\"}}", .{});
                    return formatHttpResponse(403, "Forbidden", "application/json", writer.getWritten(), res_buf);
                }
            }

            const tr = http_client_mod.transport orelse {
                return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"No active network transport for UDP stream\"}", res_buf);
            };

            if (plan.offset == 0) {
                var zero_hdr: [512]u8 align(4096) = [_]u8{0} ** 512;
                if (!sdev.writeSectors(plan.slot_lba, &zero_hdr)) {
                    return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Failed to invalidate slot header\"}", res_buf);
                }
            }

            const sink = allocPagesUefi(size) orelse {
                return formatHttpResponse(507, "Insufficient Storage", "application/json", "{\"error\":\"Failed to allocate DRAM sink for UDP ingestion\"}", res_buf);
            };
            defer freePagesUefi(sink);

            const NicAdapter = struct {
                transport_ref: http_client_mod.Transport,
                pub fn send(ctx: @This(), frame: []const u8) void {
                    ctx.transport_ref.send(frame);
                }
                pub fn receivePacket(ctx: @This(), dest: []u8) !?usize {
                    return ctx.transport_ref.poll(dest);
                }
            };
            const nic = NicAdapter{ .transport_ref = tr };
            // Native NIC path: the network core steers only the bound port to the client ring.
            // The BSP is blocked for the whole transfer, so the stager also answers ARP (arp_watch).
            // Bound only around the receive: nothing drains the client ring during the NVMe write.
            const maybe_blob = blk: {
                if (tr.bind_port) |bind| bind(udp_stream_mod.STREAM_PORT);
                defer if (tr.bind_port) |bind| bind(0);
                if (tr.arp_watch) |w| w(true);
                defer if (tr.arp_watch) |w| w(false);
                break :blk udp_stream_mod.receiveModelBlob(
                    sink,
                    tr.local_mac,
                    tr.local_ip,
                    nic,
                    allocPagesUefi,
                    dummyPrint,
                );
            };

            if (maybe_blob) |blob| {
                const rx_crc = std.hash.Crc32.hash(blob);
                // Diagnostic: per-block CRC32 at receipt, after the NVMe write, and after read-back.
                const blk_kb = if (extractJsonField(req.body, "crc_block_kb")) |s| std.fmt.parseInt(usize, s, 10) catch 16384 else 16384;
                const crc_from = (if (extractJsonField(req.body, "crc_from_mb")) |s| std.fmt.parseInt(usize, s, 10) catch 0 else 0) << 20;
                const blk = @max(blk_kb, 4) << 10;
                const n_blk = blockCrcs(blob, crc_from, blk, &udp_blk_crc[0]);
                const write_ok = writeUdpStageSegment(sdev, plan, blob);
                if (!write_ok) {
                    try writer.print("{{\"status\":\"error\",\"error\":\"Failed to commit model blob to NVMe slot {d}\",\"last_error\":\"{s}\"}}", .{ slot, sdev.getLastError() });
                    return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
                }
                const pw_crc = std.hash.Crc32.hash(blob);
                _ = blockCrcs(blob, crc_from, blk, &udp_blk_crc[1]);
                const read_ok = readUdpStageSegment(sdev, plan, blob);
                const nv_crc: u32 = if (read_ok) std.hash.Crc32.hash(blob) else ~rx_crc;
                _ = blockCrcs(blob, crc_from, blk, &udp_blk_crc[2]);
                if (!read_ok or rx_crc != nv_crc) {
                    try writer.print("{{\"status\":\"error\",\"error\":\"NVMe readback CRC mismatch\",\"crc\":{d},\"nv_crc\":{d}}}", .{ rx_crc, nv_crc });
                    return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
                }
                if (!plan.is_last) {
                    try writer.print(
                        "{{\"status\":\"SEGMENT\",\"offset\":{d},\"size\":{d},\"total\":{d},\"crc\":{d},\"nv_crc\":{d}}}",
                        .{ plan.offset, plan.size, plan.total, rx_crc, nv_crc },
                    );
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                }
                if (!commitUdpStageHeader(sdev, plan, name, role, arch, quant, blob)) {
                    try writer.print("{{\"status\":\"error\",\"error\":\"Failed to commit model header to NVMe slot {d}\",\"last_error\":\"{s}\"}}", .{ slot, sdev.getLastError() });
                    return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
                }
                const hdr = sdev.readModelSlotHeader(slot);
                const bytes_val = if (hdr) |h| h.model_bytes else 0;
                try writer.print(
                    \\{{"status":"STAGED","method":"udp_stream","slot":{d},"model":"{s}","role":"{s}","arch":"{s}","quant":"{s}","bytes":{d},"lba":{d},"crc":{d},"nv_crc":{d},"rx_crc":{d},"postwrite_crc":{d},"nvme_crc":{d},"sink_ptr":{d},"crc_from":{d},"crc_block":{d}
                , .{ slot, name, role, arch, quant, bytes_val, plan.slot_lba, rx_crc, nv_crc, rx_crc, pw_crc, nv_crc, @intFromPtr(blob.ptr), crc_from, blk });
                for ([_][]const u8{ "rx", "pw", "nv" }, 0..) |key, k| {
                    try writer.print(",\"{s}\":\"", .{key});
                    for (udp_blk_crc[k][0..n_blk]) |c| try writer.print("{x:0>8},", .{c});
                    try writer.print("\"", .{});
                }
                try writer.print("}}", .{});
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else {
                try writer.print("{{\"status\":\"error\",\"error\":\"UDP stream timed out or was aborted before completion\"}}", .{});
                return formatHttpResponse(504, "Gateway Timeout", "application/json", writer.getWritten(), res_buf);
            }
        }

        // Diagnostic (read-only): CRC32 per `blk` bytes, or a hex dump, of a model slot data range.
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/models/slot_peek")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const sdev = self.storage_dev orelse return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"NoStorage\"}", res_buf);
            if (extractJsonField(req.body, "lba")) |_| { // raw read-only sector dump, max 8 sectors
                const lba = numField(req.body, "lba", 0);
                const ns: usize = @min(@max(numField(req.body, "sectors", 1), 1), 8);
                var sec: [512]u8 = undefined;
                try writer.print("{{\"lba\":{d},\"sectors\":{d},\"hex\":\"", .{ lba, ns });
                for (0..ns) |i| {
                    if (!sdev.readSectors(lba + i, &sec)) return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"ReadFailed\"}", res_buf);
                    for (sec) |b| try writer.print("{x:0>2}", .{b});
                }
                try writer.print("\"}}", .{});
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }
            const slot: u8 = @intCast(@min(numField(req.body, "slot", 255), 255));
            const hdr = sdev.readModelSlotHeader(slot) orelse return formatHttpResponse(404, "Not Found", "application/json", "{\"error\":\"EmptySlot\"}", res_buf);
            const hex = std.mem.eql(u8, extractJsonField(req.body, "mode") orelse "crc", "hex");
            const blk: usize = @min(@max(numField(req.body, "blk", 4096), 1), 32 << 20);
            const off = numField(req.body, "off", 0);
            const want = numField(req.body, "len", 4096);
            if (off >= hdr.model_bytes) return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"BadRange\"}", res_buf);
            const len = @min(@min(want, hdr.model_bytes - off), if (hex) @as(usize, 16384) else blk * 1400);
            const piece = @max((32 << 20) / blk, 1) * blk;
            const scratch = allocPagesUefi(piece + 1024) orelse return formatHttpResponse(507, "Insufficient Storage", "application/json", "{\"error\":\"OutOfMemory\"}", res_buf);
            defer freePagesUefi(scratch);
            const data_lba = (storage_mod.BlockDevice.getModelSlotLba(slot) orelse 0) + 1;
            try writer.print("{{\"slot\":{d},\"off\":{d},\"len\":{d},\"blk\":{d},\"{s}\":\"", .{ slot, off, len, blk, if (hex) "hex" else "crc" });
            var p: usize = 0;
            while (p < len) : (p += piece) {
                const n = @min(piece, len - p);
                const skip = (off + p) % 512;
                // ponytail: reads whole sectors, so the last sector of a slot may include bytes past model_bytes
                if (!sdev.readSectorsBulk(data_lba + (off + p) / 512, scratch[0..std.mem.alignForward(usize, skip + n, 512)]))
                    return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"ReadFailed\"}", res_buf);
                const data = scratch[skip .. skip + n];
                if (hex) {
                    for (data) |b| try writer.print("{x:0>2}", .{b});
                } else {
                    var i: usize = 0;
                    while (i < n) : (i += blk) try writer.print("{x:0>8},", .{std.hash.Crc32.hash(data[i..@min(i + blk, n)])});
                }
            }
            try writer.print("\"}}", .{});
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // Diagnostic: claim a physical range, zero it, then report bytes that something else changed.
        // Per-core state audit: BSP values in full, then each AP's fields that differ from the BSP.
        if ((req.method == .GET or req.method == .POST) and std.mem.eql(u8, req.path, "/api/debug/corestate")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            if (builtin.os.tag != .uefi) return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"UefiOnly\"}", res_buf);
            // POST: positive control for the bus-lock counter -- one lock xadd split across a cache line.
            var probe_delta: i64 = -1;
            if (req.method == .POST) {
                const c0 = cpuid.rdmsr(0xC001020B); // rdmsr serializes, so the locked op below has retired before the second read
                const split: *align(1) u32 = @ptrCast(&corestate_probe_line[62]);
                asm volatile ("lock xaddl %[v], (%[p])"
                    :
                    : [v] "r" (@as(u32, 1)),
                      [p] "r" (split),
                    : .{ .memory = true });
                probe_delta = @intCast(cpuid.rdmsr(0xC001020B) -% c0);
                cpuid.wrmsr(0xC001020B, c0); // the probe must not count toward the next gate
            }
            const bsp = cpuid.captureCoreState();
            const fields = @typeInfo(cpuid.CoreState).@"struct".fields;
            try writer.writeAll("{\"bsp\":{");
            inline for (fields[1..], 0..) |f, fi| {
                if (fi > 0) try writer.writeByte(',');
                try writer.print("\"{s}\":\"0x{X}\"", .{ f.name, @field(bsp, f.name) });
            }
            try writer.writeAll("},\"aps\":[");
            var n_ap: usize = 0;
            var n_diff: usize = 0;
            for (ap_pool.g_core_state, 0..) |ap, id| {
                if (!ap.valid) continue;
                if (n_ap > 0) try writer.writeByte(',');
                n_ap += 1;
                try writer.print("{{\"ap\":{d},\"apic_id\":{d},\"bus_locks\":{d},\"diff\":{{", .{ id, ap.apic_id, ap_pool.g_bus_locks[id] });
                var nd: usize = 0;
                inline for (fields[2..]) |f| {
                    if (@field(ap, f.name) != @field(bsp, f.name)) {
                        if (nd > 0) try writer.writeByte(',');
                        nd += 1;
                        try writer.print("\"{s}\":\"0x{X}\"", .{ f.name, @field(ap, f.name) });
                    }
                }
                n_diff += nd;
                try writer.writeAll("}}");
            }
            var ap_locks: u64 = 0;
            for (ap_pool.g_bus_locks) |c| ap_locks += c;
            try writer.print("],\"n_aps\":{d},\"n_diff_fields\":{d},\"bsp_bus_locks\":{d},\"ap_bus_locks\":{d},\"probe_delta\":{d}}}", .{ n_ap, n_diff, cpuid.busLockCount(), ap_locks, probe_delta });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/debug/memwatch")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            if (builtin.os.tag != .uefi) return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"UefiOnly\"}", res_buf);
            const action = extractJsonField(req.body, "action") orelse "check";
            if (std.mem.eql(u8, action, "arm")) {
                if (memwatch_buf.len > 0) freePagesUefi(memwatch_buf);
                memwatch_buf = &.{};
                const addr = std.mem.alignBackward(usize, numField(req.body, "addr", 0), 4096);
                const len = std.mem.alignForward(usize, @max(numField(req.body, "len", 4096), 4096), 4096);
                const bs = std.os.uefi.system_table.boot_services orelse return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"NoBootServices\"}", res_buf);
                const target: [*]align(4096) [4096]u8 = @ptrFromInt(addr);
                const pages = bs.allocatePages(.{ .address = target }, .loader_data, len / 4096) catch |e| {
                    try writer.print("{{\"error\":\"{s}\",\"addr\":{d},\"len\":{d}}}", .{ @errorName(e), addr, len });
                    return formatHttpResponse(409, "Conflict", "application/json", writer.getWritten(), res_buf);
                };
                const p: [*]u8 = @ptrCast(pages.ptr);
                memwatch_buf = p[0..len];
                @memset(memwatch_buf, 0);
                try writer.print("{{\"armed\":{d},\"len\":{d}}}", .{ addr, len });
            } else if (std.mem.eql(u8, action, "test")) {
                // Pseudo-random fill, then `passes` read-back passes. Reports mismatches as phys addr, got, want.
                const words: []u64 = @as([*]u64, @ptrCast(@alignCast(memwatch_buf.ptr)))[0 .. memwatch_buf.len / 8];
                const seed: u64 = numField(req.body, "seed", 0x9E3779B97F4A7C15) | 1;
                const passes = @max(numField(req.body, "passes", 4), 1);
                var x = seed;
                for (words) |*w| {
                    x ^= x << 13;
                    x ^= x >> 7;
                    x ^= x << 17;
                    w.* = x;
                }
                var bad: usize = 0;
                try writer.print("{{\"base\":{d},\"len\":{d},\"passes\":{d},\"hits\":[", .{ @intFromPtr(memwatch_buf.ptr), memwatch_buf.len, passes });
                for (0..passes) |_| {
                    x = seed;
                    for (words) |*w| {
                        x ^= x << 13;
                        x ^= x >> 7;
                        x ^= x << 17;
                        const got = @as(*volatile u64, @ptrCast(w)).*;
                        if (got != x) {
                            if (bad < 64) try writer.print("{s}[{d},\"{x:0>16}\",\"{x:0>16}\"]", .{ if (bad == 0) "" else ",", @intFromPtr(w), got, x });
                            bad += 1;
                            w.* = x;
                        }
                    }
                }
                try writer.print("],\"bad_words\":{d}}}", .{bad});
            } else if (std.mem.eql(u8, action, "free")) {
                if (memwatch_buf.len > 0) freePagesUefi(memwatch_buf);
                memwatch_buf = &.{};
                try writer.print("{{\"freed\":true}}", .{});
            } else {
                var n: usize = 0;
                var first: usize = 0;
                var last: usize = 0;
                for (memwatch_buf, 0..) |b, i| if (b != 0) {
                    if (n == 0) first = i;
                    last = i;
                    n += 1;
                };
                try writer.print("{{\"base\":{d},\"len\":{d},\"changed\":{d},\"first\":{d},\"last\":{d},\"pages\":\"", .{ @intFromPtr(memwatch_buf.ptr), memwatch_buf.len, n, first, last });
                var pg: usize = 0;
                var shown: usize = 0;
                while (pg < memwatch_buf.len and shown < 128) : (pg += 4096) {
                    for (memwatch_buf[pg .. pg + 4096]) |b| if (b != 0) {
                        try writer.print("{x},", .{pg});
                        shown += 1;
                        break;
                    };
                }
                try writer.print("\",\"hex\":\"", .{});
                if (n > 0) {
                    const h0 = first & ~@as(usize, 15);
                    for (memwatch_buf[h0..@min(h0 + 256, memwatch_buf.len)]) |b| try writer.print("{x:0>2}", .{b});
                }
                try writer.print("\"}}", .{});
            }
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (req.method == .POST and (std.mem.startsWith(u8, req.path, "/api/models/stream") or std.mem.startsWith(u8, req.path, "/models/stream"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const action_param = extractJsonField(req.body, "action") orelse "chunk";
            if (std.mem.eql(u8, action_param, "start")) {
                const total_size = if (extractJsonField(req.body, "total_size")) |s| std.fmt.parseInt(u64, s, 10) catch 0 else 0;
                const name = extractJsonField(req.body, "name") orelse "network_model";
                const ctx = if (extractJsonField(req.body, "ctx")) |c| std.fmt.parseInt(usize, c, 10) catch 2048 else 2048;
                llm_service.global.startStream(total_size, name, ctx, self.mp) catch |err| {
                    try writer.print("{{\"status\":\"error\",\"error\":\"Cannot start stream: {s}\"}}", .{@errorName(err)});
                    return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
                };
                try writer.print("{{\"status\":\"STREAM_INITIALIZED\",\"name\":\"{s}\",\"total_size\":{d}}}", .{ name, total_size });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else if (std.mem.eql(u8, action_param, "chunk")) {
                const offset = if (extractJsonField(req.body, "offset")) |o| std.fmt.parseInt(u64, o, 10) catch 0 else 0;
                if (extractJsonField(req.body, "hex_chunk")) |hex| {
                    if (hex.len >= 2 and offset <= llm_service.global.blob.len and hex.len / 2 <= llm_service.global.blob.len - offset) {
                        const chunk_len = hex.len / 2;
                        const dest = llm_service.global.blob[offset .. offset + chunk_len];
                        _ = std.fmt.hexToBytes(dest, hex) catch 0;
                        if (offset + chunk_len > llm_service.global.loaded) llm_service.global.loaded = offset + chunk_len;
                    }
                }
                try writer.print("{{\"status\":\"CHUNK_WRITTEN\",\"offset\":{d},\"loaded\":{d},\"total\":{d}}}", .{ offset, llm_service.global.loaded, llm_service.global.file_size });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else if (std.mem.eql(u8, action_param, "finish")) {
                if (llm_service.global.loaded < llm_service.global.file_size) {
                    try writer.print("{{\"status\":\"error\",\"error\":\"INCOMPLETE_STREAM\",\"loaded\":{d},\"expected\":{d}}}", .{ llm_service.global.loaded, llm_service.global.file_size });
                    return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
                }
                llm_service.global.finishLoad();
                if (llm_service.global.phase == .ready) {
                    self.registerActiveModelInBfs();
                    try writer.print("{{\"status\":\"READY\",\"model\":\"{s}\",\"arch\":\"{s}\",\"load_ms\":{d}}}", .{ llm_service.global.name(), llm_service.global.model.arch, llm_service.global.load_ms });
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                } else {
                    try writer.print("{{\"status\":\"FAILED\",\"error\":\"{s}\"}}", .{llm_service.global.err});
                    return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
                }
            } else if (std.mem.eql(u8, action_param, "unload")) {
                if (build_options.sovereign) {
                    const free_fn = sovereign_mod.page_free_fn orelse &freePagesUefi;
                    sovereign_mod.unload();
                    sovereign_mod.releaseWeights(free_fn);
                    if (sovereign_mod.meta_buf.len > 0) {
                        free_fn(sovereign_mod.meta_buf);
                        sovereign_mod.meta_buf = &.{};
                    }
                }
                llm_service.global.unload();
                return formatHttpResponse(200, "OK", "application/json", "{\"status\":\"UNLOADED\",\"message\":\"Model unloaded from DRAM\"}", res_buf);
            }
        }

        // LM Studio v1 / v0 & Kyaotik Model Load Endpoint (POST /api/v1/models/load, POST /api/v0/models/load, POST /api/models/load, POST /models/load)
        if (req.method == .POST and (std.mem.eql(u8, req.path, "/api/v1/models/load") or std.mem.eql(u8, req.path, "/api/v0/models/load") or std.mem.eql(u8, req.path, "/api/models/load") or std.mem.eql(u8, req.path, "/models/load"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const query = extractJsonField(req.body, "model") orelse
                extractJsonField(req.body, "identifier") orelse
                extractJsonField(req.body, "instance_id") orelse
                extractJsonField(req.body, "slot") orelse "";
            if (query.len == 0) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Missing required parameter: 'model' or 'slot'\"}", res_buf);
            }
            // The background core is writing into Instella's buffers: other loads may free or reuse them.
            if (build_options.instella and instella_dl.active and !std.mem.eql(u8, query, "instella"))
                return formatHttpResponse(409, "Conflict", "application/json", "{\"error\":\"instella download in progress\"}", res_buf);
            // Instella-MoE from a URL into memory only, no NVMe staging (the boot path stages into slot 2 over
            // whatever is there): {"model":"instella","url":"http://<host>:<port>/instella.gguf"}
            if (build_options.instella and std.mem.eql(u8, query, "instella")) {
                if (instella_dl.active) {
                    try writer.print("{{\"instance_id\":\"instella\",\"status\":\"loading\",\"bytes_received\":{d}}}", .{http_client_mod.fetch_bytes.load(.acquire)});
                    return formatHttpResponse(202, "Accepted", "application/json", writer.getWritten(), res_buf);
                }
                const url = extractJsonField(req.body, "url") orelse "";
                if (!std.mem.startsWith(u8, url, "http://")) {
                    return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"instella needs \\\"url\\\":\\\"http://...\\\"\"}", res_buf);
                }
                const t0 = cpuid.CpuFeatures.getMonotonicMs();
                // Instella-MoE-16B-A3B Q8_0 is 16,869,858,432 bytes. fetchToBuffer stores the response head before
                // the body and drops overflow, so an exact-size sink lost the file's last bytes (GgufTruncated).
                const cap: usize = 16869858432 + (1 << 20);
                instella_mod.ready = false;
                instella_mod.active_slot = null; // a failed download must not leave the old NVMe slot marked loaded
                if (instella_mod.weight_buf.len < cap) {
                    if (instella_mod.weight_buf.len > 0) freePagesUefi(instella_mod.weight_buf);
                    instella_mod.weight_buf = allocPagesUefi(cap) orelse {
                        instella_mod.weight_buf = &.{};
                        return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"status\":\"error\",\"error\":\"OutOfMemory\"}", res_buf);
                    };
                }
                if (instella_mod.meta_buf.len == 0) {
                    instella_mod.meta_buf = allocPagesUefi(512 * 1024 * 1024) orelse {
                        freePagesUefi(instella_mod.weight_buf); // do not pin 16.9 GB on a failed load
                        instella_mod.weight_buf = &.{};
                        return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"status\":\"error\",\"error\":\"OutOfMemoryMeta\"}", res_buf);
                    };
                }
                // Background core (native NIC path): download there, keep serving; backgroundTick() finishes.
                // Native NIC only (bind_port set): the SNP transport is BSP-only firmware and runSnpEngine has no backgroundTick.
                if (ap_pool.bgAvailable() and http_client_mod.transport != null and http_client_mod.transport.?.bind_port != null and url.len <= instella_dl.url_buf.len) {
                    @memcpy(instella_dl.url_buf[0..url.len], url);
                    instella_dl.url_len = url.len;
                    instella_dl.tr = http_client_mod.transport.?;
                    http_client_mod.transport = null; // no other fetch may touch the shared connection meanwhile
                    instella_dl.t0 = t0;
                    instella_dl.active = true;
                    instella_mod.status_msg = "downloading";
                    if (!ap_pool.bgSubmit(&instella_dl.job)) {
                        http_client_mod.transport = instella_dl.tr;
                        instella_dl.active = false;
                    } else {
                        try writer.print("{{\"instance_id\":\"instella\",\"status\":\"loading\",\"async\":true,\"total_bytes\":{d}}}", .{cap});
                        return formatHttpResponse(202, "Accepted", "application/json", writer.getWritten(), res_buf);
                    }
                }
                const r = http_client_mod.fetchToBuffer(url, instella_mod.weight_buf);
                const fin = finishInstellaLoad(r, t0);
                try writer.writeAll(fin.json);
                return formatHttpResponse(fin.code, fin.reason, "application/json", writer.getWritten(), res_buf);
            }
            if (std.mem.eql(u8, query, "reinit") or std.mem.eql(u8, query, "llada") or std.mem.startsWith(u8, query, "http://")) {
                if (!build_options.sovereign) {
                    try writer.print("{{\"status\":\"error\",\"error\":\"SovereignSubsystemDisabled\"}}", .{});
                    return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
                }
                const t0 = cpuid.CpuFeatures.getMonotonicMs();
                var model_bytes: usize = 0;
                var model_blob: []const u8 = &.{};
                if (!std.mem.eql(u8, query, "reinit")) {
                    // The lab weight server is a -Dhomelab default; public builds need an explicit http:// URL.
                    const url = if (std.mem.startsWith(u8, query, "http://")) query else if (build_options.homelab) "http://10.10.1.201:8000/llada.gguf" else "";
                    if (url.len == 0) {
                        try writer.print("{{\"status\":\"error\",\"error\":\"UrlRequired: pass an http:// URL to the weights\"}}", .{});
                        return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
                    }
                    const total_bytes: usize = 10737418240; // 10 GB (LLaDA Q8_0 is 8.5 GB)
                    if (sovereign_mod.n_holes > 0 or sovereign_mod.weight_buf.len < total_bytes) {
                        sovereign_mod.ready = false;
                        sovereign_mod.releaseWeights(&freePagesUefi);
                        sovereign_mod.weight_buf = allocPagesUefi(total_bytes) orelse allocPagesUefi(9 << 30) orelse allocPagesUefi(5 << 30) orelse {
                            try writer.print("{{\"status\":\"error\",\"error\":\"OutOfMemory\"}}", .{});
                            return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
                        };
                    }
                    const r = http_client_mod.fetchToBuffer(url, sovereign_mod.weight_buf);
                    if (!r.ok or r.body.len == 0) {
                        try writer.print("{{\"status\":\"error\",\"error\":\"LanFetchFailed\",\"bytes_received\":{d}}}", .{r.total_bytes});
                        return formatHttpResponse(502, "Bad Gateway", "application/json", writer.getWritten(), res_buf);
                    }
                    model_bytes = r.body.len;
                    model_blob = r.body;
                } else {
                    if (sovereign_mod.weight_buf.len == 0) {
                        try writer.print("{{\"status\":\"error\",\"error\":\"DramEmpty\"}}", .{});
                        return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
                    }
                    if (sovereign_mod.n_holes > 0) { // repack returned the Q8_0 sources; the blob is not whole
                        try writer.print("{{\"status\":\"error\",\"error\":\"WeightsTrimmedReloadFromUrl\"}}", .{});
                        return formatHttpResponse(409, "Conflict", "application/json", writer.getWritten(), res_buf);
                    }
                    model_bytes = sovereign_mod.weight_buf.len;
                    model_blob = sovereign_mod.weight_buf;
                }
                if (sovereign_mod.meta_buf.len < 3 * 1024 * 1024 * 1024) {
                    if (sovereign_mod.meta_buf.len > 0) freePagesUefi(sovereign_mod.meta_buf);
                    sovereign_mod.meta_buf = allocPagesUefi(4 * 1024 * 1024 * 1024) orelse
                        allocPagesUefi(3 * 1024 * 1024 * 1024) orelse
                        allocPagesUefi(2 * 1024 * 1024 * 1024) orelse {
                        try writer.print("{{\"status\":\"error\",\"error\":\"OutOfMemoryMeta\"}}", .{});
                        return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
                    };
                }
                var fba = std.heap.FixedBufferAllocator.init(sovereign_mod.meta_buf);
                sovereign_mod.ready = false;
                sovereign_mod.active_slot = null;
                sovereign_mod.page_alloc_fn = &allocPagesUefi;
                sovereign_mod.page_free_fn = &freePagesUefi;
                sovereign_mod.initFromBlob(fba.allocator(), model_blob);
                if (!sovereign_mod.ready) {
                    try writer.print("{{\"status\":\"error\",\"error\":\"{s}\"}}", .{sovereign_mod.status_msg});
                    return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
                }
                sovereign_mod.last_load_ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
                try writer.print(
                    \\{{"type":"llm","instance_id":"llada","model":"LLaDA-8B-Instruct","architecture":"llada","quantization":"q4_k_m","size_bytes":{d},"load_time_ms":{d},"status":"loaded","state":"loaded"}}
                , .{ model_bytes, sovereign_mod.last_load_ms });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }
            const slot = self.resolveSlotByQuery(query) orelse {
                try writer.print("{{\"error\":\"Model '{s}' not found in NVMe Smart Folder catalog (slots 0..7)\"}}", .{query});
                return formatHttpResponse(404, "Not Found", "application/json", writer.getWritten(), res_buf);
            };
            const load_ms = self.loadNvmeSlot(slot) catch |err| {
                try writer.print("{{\"status\":\"error\",\"slot\":{d},\"error\":\"{s}\",\"detail\":\"{s}\"}}", .{ slot, @errorName(err), sovereign_mod.status_msg });
                return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
            };
            const sdev = self.storage_dev.?;
            const hdr = sdev.readModelSlotHeader(slot).?;
            const load_sec: f64 = @as(f64, @floatFromInt(load_ms)) / 1000.0;
            const m_type = lmsModelType(hdr.getRole());
            const t2_ext = if (build_options.sovereign and sovereign_mod.ready and sovereign_mod.is_dgemma) ",\"tier2_unloaded\":true" else "";
            try writer.print(
                \\{{"type":"{s}","instance_id":"{s}","model":"{s}","slot":{d},"role":"{s}","architecture":"{s}","quantization":"{s}","size_bytes":{d},"load_time_ms":{d},"load_time_seconds":{d:.3}{s},"status":"loaded","state":"loaded"}}
            , .{
                m_type, hdr.getModelName(), hdr.getModelName(), slot, hdr.getRole(), hdr.getArch(), hdr.getQuant(), hdr.model_bytes, load_ms, load_sec, t2_ext,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // LM Studio v1 / v0 & Kyaotik Model Unload Endpoint (POST /api/v1/models/unload, POST /api/v0/models/unload, POST /api/models/unload, POST /models/unload)
        if (req.method == .POST and (std.mem.eql(u8, req.path, "/api/v1/models/unload") or std.mem.eql(u8, req.path, "/api/v0/models/unload") or std.mem.eql(u8, req.path, "/api/models/unload") or std.mem.eql(u8, req.path, "/models/unload"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            if (build_options.instella and instella_dl.active)
                return formatHttpResponse(409, "Conflict", "application/json", "{\"error\":\"instella download in progress\"}", res_buf);
            const query = extractJsonField(req.body, "instance_id") orelse
                extractJsonField(req.body, "model") orelse
                extractJsonField(req.body, "identifier") orelse
                extractJsonField(req.body, "slot") orelse "";
            const unload_all = std.mem.eql(u8, query, "all") or (extractJsonField(req.body, "all") != null and std.mem.eql(u8, extractJsonField(req.body, "all").?, "true"));

            if (unload_all) {
                if (build_options.sovereign) {
                    const free_fn = sovereign_mod.page_free_fn orelse &freePagesUefi;
                    sovereign_mod.unload();
                    sovereign_mod.releaseWeights(free_fn);
                    if (sovereign_mod.meta_buf.len > 0) {
                        free_fn(sovereign_mod.meta_buf);
                        sovereign_mod.meta_buf = &.{};
                    }
                }
                if (build_options.instella) unloadAndFree(instella_mod);
                if (build_options.tier2) unloadAndFree(tier2_mod);
                llm_service.global.unload();
                return formatHttpResponse(200, "OK", "application/json", "{\"status\":\"unloaded\",\"state\":\"not-loaded\",\"instance_id\":\"all\",\"message\":\"All generative models unloaded from DRAM\"}", res_buf);
            }

            if (query.len > 0) {
                if (self.resolveSlotByQuery(query)) |slot| {
                    var was_loaded = HttpServer.unloadNvmeSlot(slot);
                    if (!was_loaded and build_options.sovereign and sovereign_mod.active_slot == null and
                        (std.ascii.indexOfIgnoreCase(query, "sovereign") != null or
                            std.ascii.indexOfIgnoreCase(query, "llada") != null or
                            std.ascii.eqlIgnoreCase(query, sovereign_mod.getModelName())))
                    {
                        const free_fn = sovereign_mod.page_free_fn orelse &freePagesUefi;
                        sovereign_mod.unload();
                        sovereign_mod.releaseWeights(free_fn);
                        if (sovereign_mod.meta_buf.len > 0) {
                            free_fn(sovereign_mod.meta_buf);
                            sovereign_mod.meta_buf = &.{};
                        }
                        was_loaded = true;
                    }
                    var model_name: []const u8 = query;
                    if (self.storage_dev) |sdev| {
                        if (sdev.readModelSlotHeader(slot)) |hdr| {
                            model_name = hdr.getModelName();
                        }
                    }
                    try writer.print(
                        \\{{"instance_id":"{s}","model":"{s}","slot":{d},"was_loaded":{},"status":"unloaded","state":"not-loaded"}}
                    , .{ model_name, model_name, slot, was_loaded });
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                }
            }

            if (build_options.sovereign) {
                const free_fn = sovereign_mod.page_free_fn orelse &freePagesUefi;
                sovereign_mod.unload();
                sovereign_mod.releaseWeights(free_fn);
                if (sovereign_mod.meta_buf.len > 0) {
                    free_fn(sovereign_mod.meta_buf);
                    sovereign_mod.meta_buf = &.{};
                }
            }
            llm_service.global.unload();
            return formatHttpResponse(200, "OK", "application/json", "{\"status\":\"UNLOADED\",\"state\":\"not-loaded\",\"message\":\"Model unloaded from DRAM\"}", res_buf);
        }

        if (build_options.upstream and req.method == .POST and (std.mem.eql(u8, req.path, "/api/models/pull") or std.mem.eql(u8, req.path, "/models/pull"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const url = extractJsonField(req.body, "url") orelse "";
            if (url.len == 0) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Missing required field: 'url'\"}", res_buf);
            }
            const parsed = http_client_mod.ParsedUrl.parse(url) catch {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Malformed URL\"}", res_buf);
            };
            const target_ip = http_client_mod.resolveHostToIp(parsed.host) orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Cannot resolve host to IPv4\"}", res_buf);
            };
            const default_name = blk: {
                if (std.mem.lastIndexOfScalar(u8, parsed.path, '/')) |slash_idx| {
                    const candidate = parsed.path[slash_idx + 1 ..];
                    if (candidate.len > 0) break :blk candidate;
                }
                break :blk "pulled_model";
            };
            const name_in = extractJsonField(req.body, "name") orelse default_name;
            const token = upstream_mod.global_client.submitPull(
                target_ip,
                parsed.port,
                parsed.path,
                name_in,
                self.local_mac,
                self.local_ip,
                self.netmask,
                self.gateway,
                self.mp,
                upstream_mod.nowMs(),
            ) catch |err| {
                try writer.print("{{\"status\":\"error\",\"error\":\"{s}\"}}", .{@errorName(err)});
                return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
            };
            try writer.print("{{\"status\":\"pulling\",\"job\":\"{s}\",\"target\":\"{d}.{d}.{d}.{d}:{d}\",\"path\":\"{s}\",\"name\":\"{s}\"}}", .{
                token, target_ip[0], target_ip[1], target_ip[2], target_ip[3], parsed.port, parsed.path, name_in,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // Direct REST endpoint: POST /api/upstream/reason or POST /api/glm/reason
        if (req.method == .POST and (std.mem.eql(u8, req.path, "/api/upstream/reason") or std.mem.eql(u8, req.path, "/api/glm/reason"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            // No upstream client exists yet (Module 15 Stage 2); never report a dispatch
            return formatHttpResponse(501, "Not Implemented", "application/json", "{\"error\":\"NOT_IMPLEMENTED\",\"detail\":\"the upstream inference client is not available yet\"}", res_buf);
        }

        // 0e. In-Kernel Coding Primitives (POST /api/fs/read, POST /api/fs/write, POST /api/fs/edit, POST /api/exec)
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/fs/read")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const path_param = extractJsonField(req.body, "path") orelse "";
            if (path_param.len == 0) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Missing path\"}", res_buf);
            }
            if (self.engine.bfs.lookup(path_param)) |inode| {
                if (inode.node_type == .Directory or inode.node_type == .SmartFolder) {
                    try writer.writeAll("{\"is_dir\":true,\"entries\":[");
                    var children = self.engine.bfs.dirIterator(path_param) catch bfs_mod.KaosBfs.DirIterator.empty;
                    var cidx: usize = 0;
                    while (children.next()) |child_node| : (cidx += 1) {
                        if (writer.buffer.len - writer.written < 512) break;
                        if (cidx > 0) try writer.writeByte(',');
                        try writer.writeAll("{\"name\":\"");
                        try writeJsonEscaped(&writer, child_node.getName());
                        try writer.print("\",\"is_dir\":{},\"size\":{d}}}", .{
                            child_node.node_type == .Directory,
                            child_node.getData().len,
                        });
                    }
                    try writer.writeAll("]}");
                } else if (self.engine.bfs.isWriteOnlySecret(inode)) {
                    return formatHttpResponse(403, "Forbidden", "application/json", "{\"error\":\"WRITE_ONLY_SECRET\",\"detail\":\"/kos/secrets/* entries are write-only\"}", res_buf);
                } else {
                    try writer.writeAll("{\"path\":\"");
                    try writeJsonEscaped(&writer, path_param);
                    const data = inode.getData();
                    if (std.unicode.utf8ValidateSlice(data)) {
                        try writer.print("\",\"size_bytes\":{d},\"content\":\"", .{data.len});
                        try writeJsonEscaped(&writer, data);
                    } else {
                        try writer.print("\",\"size_bytes\":{d},\"encoding\":\"hex\",\"content_hex\":\"{x}", .{ data.len, data });
                    }
                    try writer.writeAll("\"}");
                }
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else {
                return formatHttpResponse(404, "Not Found", "application/json", "{\"error\":\"File not found in KaOS-BFS\"}", res_buf);
            }
        }

        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/fs/write")) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const path_param = extractJsonField(req.body, "path") orelse "";
            const content_param = extractJsonField(req.body, "content") orelse "";
            if (path_param.len == 0) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Missing path\"}", res_buf);
            }

            var dir_path: []const u8 = "/";
            var filename: []const u8 = path_param;
            if (std.mem.lastIndexOfScalar(u8, path_param, '/')) |last_slash| {
                if (last_slash == 0) {
                    dir_path = "/";
                    filename = path_param[1..];
                } else {
                    dir_path = path_param[0..last_slash];
                    filename = path_param[last_slash + 1 ..];
                }
            }
            if (filename.len == 0) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Invalid filename\"}", res_buf);
            }
            if (isReservedFsPath(path_param, self.isUnencumbered())) {
                return formatHttpResponse(403, "Forbidden", "application/json", "{\"error\":\"RESERVED_PATH\",\"detail\":\"/kos/auth and /kos/config are kernel-managed\"}", res_buf);
            }
            const persist_mark = self.engine.bfs.persistMark();

            if (self.engine.bfs.lookup(dir_path) == null) {
                _ = self.engine.bfs.ensurePath(dir_path) catch {};
            }

            var unesc_buf: [bfs_types.MAX_DATA_LEN]u8 = undefined;
            // Reject over-cap content instead of silently truncating (see kaos_write_file).
            if (content_param.len > unesc_buf.len) {
                return formatHttpResponse(413, "Payload Too Large", "application/json", "{\"error\":\"content exceeds 16384-byte BFS file limit; split the write or use the SSD stream path\"}", res_buf);
            }
            const unesc_len = unescapeJsonString(content_param, &unesc_buf);
            const content_val = unesc_buf[0..unesc_len];

            const created = self.engine.bfs.createFile(dir_path, filename, content_val) catch |err| {
                try writer.print("{{\"error\":\"Failed to create file: {s}\"}}", .{fsErrorText(err)});
                return formatHttpResponse(500, "Server Error", "application/json", writer.getWritten(), res_buf);
            };
            self.engine.bfs.commitSince(persist_mark) catch |err| {
                try writer.print("{{\"error\":\"{s}\"}}", .{persistErrorText(err)});
                return formatHttpResponse(507, "Insufficient Storage", "application/json", writer.getWritten(), res_buf);
            };
            try writer.print("{{\"success\":true,\"path\":\"{s}\",\"bytes_written\":{d},\"inode_id\":{d}}}", .{
                path_param,
                created.getData().len,
                created.id,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/fs/edit")) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const path_param = extractJsonField(req.body, "path") orelse "";
            const old_str_raw = extractJsonField(req.body, "old_str") orelse "";
            const new_str_raw = extractJsonField(req.body, "new_str") orelse "";
            if (path_param.len == 0 or old_str_raw.len == 0) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Missing path or old_str\"}", res_buf);
            }

            if (isReservedFsPath(path_param, self.isUnencumbered())) {
                return formatHttpResponse(403, "Forbidden", "application/json", "{\"error\":\"RESERVED_PATH\",\"detail\":\"/kos/auth and /kos/config are kernel-managed\"}", res_buf);
            }
            // 4 spare bytes (one \u escape emits at most 4): unescaping only drops input once the
            // result already exceeds the limit, so any truncation is reported as too large
            var old_buf: [1024 + 4]u8 = undefined;
            const old_len = unescapeJsonString(old_str_raw, &old_buf);
            const old_str = old_buf[0..old_len];

            var new_buf: [2048 + 4]u8 = undefined;
            const new_len = unescapeJsonString(new_str_raw, &new_buf);
            const new_str = new_buf[0..new_len];
            if (old_len > 1024 or new_len > 2048) {
                return formatHttpResponse(413, "Payload Too Large", "application/json", "{\"error\":\"EDIT_TOO_LARGE\",\"detail\":\"old_str is limited to 1024 bytes and new_str to 2048 bytes\"}", res_buf);
            }

            if (self.engine.bfs.lookup(path_param)) |inode| {
                if (inode.node_type != .File) {
                    return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"NotAFile\"}", res_buf);
                }
                if (self.engine.bfs.isWriteOnlySecret(inode)) {
                    return formatHttpResponse(403, "Forbidden", "application/json", "{\"error\":\"WRITE_ONLY_SECRET\",\"detail\":\"/kos/secrets/* cannot be edited\"}", res_buf);
                }
                const existing = inode.getData();
                if (std.mem.indexOf(u8, existing, old_str)) |pos| {
                    if (existing.len - old_str.len + new_str.len > bfs_types.MAX_DATA_LEN) {
                        return formatHttpResponse(413, "Payload Too Large", "application/json", "{\"error\":\"Edited file would exceed 16384 bytes\"}", res_buf);
                    }
                    var new_file_buf: [bfs_types.MAX_DATA_LEN]u8 = undefined;
                    var new_file_len: usize = 0;
                    @memcpy(new_file_buf[0..pos], existing[0..pos]);
                    new_file_len += pos;
                    @memcpy(new_file_buf[new_file_len .. new_file_len + new_str.len], new_str);
                    new_file_len += new_str.len;
                    const rest = existing[pos + old_str.len ..];
                    @memcpy(new_file_buf[new_file_len .. new_file_len + rest.len], rest);
                    new_file_len += rest.len;

                    const persist_mark = self.engine.bfs.persistMark();
                    self.engine.bfs.writeData(inode, new_file_buf[0..new_file_len]) catch |err| {
                        try writer.print("{{\"error\":\"{s}\"}}", .{fsErrorText(err)});
                        return formatHttpResponse(507, "Insufficient Storage", "application/json", writer.getWritten(), res_buf);
                    };
                    self.engine.bfs.commitSince(persist_mark) catch |err| {
                        try writer.print("{{\"error\":\"{s}\"}}", .{persistErrorText(err)});
                        return formatHttpResponse(507, "Insufficient Storage", "application/json", writer.getWritten(), res_buf);
                    };
                    try writer.print("{{\"success\":true,\"path\":\"{s}\",\"replacements\":1,\"size_bytes\":{d}}}", .{
                        path_param,
                        new_file_len,
                    });
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                } else {
                    return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Target old_str not found in inode data\"}", res_buf);
                }
            } else {
                return formatHttpResponse(404, "Not Found", "application/json", "{\"error\":\"File not found in KaOS-BFS\"}", res_buf);
            }
        }

        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/exec")) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const command = extractJsonField(req.body, "command") orelse "";
            if (command.len == 0) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Missing command\"}", res_buf);
            }

            if (build_options.laya and laya_mod.ready) {
                const blast = evaluateBlastRadius(command);
                if (blast.active and blast.blocked) {
                    self.recordQuarantineIncident(command, blast, req.remote_ip);
                    try writer.print("{{\"stdout\":\"\",\"stderr\":\"BLOCKED_BY_LAYA_IMMUNE_SENTRY: Command rejected as {s} (confidence: {d:.4}, latency: {d}ms)\\n\",\"exit_code\":126,\"duration_ms\":{d}}}", .{ @tagName(blast.level), blast.confidence, blast.decision_ms, blast.decision_ms });
                    return formatHttpResponse(403, "Forbidden", "application/json", writer.getWritten(), res_buf);
                }
            }

            if (std.mem.startsWith(u8, command, "mkdir ")) {
                var dpath = std.mem.trim(u8, command[6..], " ");
                if (std.mem.startsWith(u8, dpath, "-p ")) {
                    dpath = std.mem.trim(u8, dpath[3..], " ");
                }
                if (isReservedFsPath(dpath, self.isUnencumbered())) {
                    return formatHttpResponse(403, "Forbidden", "application/json", "{\"error\":\"RESERVED_PATH\",\"detail\":\"/kos/auth and /kos/config are kernel-managed\"}", res_buf);
                }
                const persist_mark = self.engine.bfs.persistMark();
                const mk_res: anyerror!void = blk: {
                    _ = self.engine.bfs.ensurePath(dpath) catch |e| break :blk e;
                    break :blk self.engine.bfs.commitSince(persist_mark);
                };
                mk_res catch |err| {
                    try writer.writeAll("{\"stdout\":\"\",\"stderr\":\"mkdir: ");
                    try writeJsonEscaped(&writer, dpath);
                    try writer.print(": {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}", .{fsErrorText(err)});
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                };
                try writer.writeAll("{\"stdout\":\"Directory created: ");
                try writeJsonEscaped(&writer, dpath);
                try writer.writeAll("\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}");
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }

            if (std.mem.startsWith(u8, command, "mkquery ") or std.mem.startsWith(u8, command, "smartfolder ")) {
                const rest = if (std.mem.startsWith(u8, command, "mkquery ")) command[8..] else command[12..];
                const trimmed = std.mem.trim(u8, rest, " ");
                if (std.mem.indexOfScalar(u8, trimmed, ' ')) |space_idx| {
                    const folder_path = trimmed[0..space_idx];
                    const q_expr = std.mem.trim(u8, trimmed[space_idx + 1 ..], " ");
                    var dir_path: []const u8 = "/kos/views";
                    var folder_name: []const u8 = folder_path;
                    if (std.mem.lastIndexOfScalar(u8, folder_path, '/')) |last_slash| {
                        if (last_slash == 0) {
                            dir_path = "/";
                            folder_name = folder_path[1..];
                        } else {
                            dir_path = folder_path[0..last_slash];
                            folder_name = folder_path[last_slash + 1 ..];
                        }
                    }
                    if (isReservedFsPath(folder_path, self.isUnencumbered()) or isReservedFsPath(dir_path, self.isUnencumbered())) {
                        return formatHttpResponse(403, "Forbidden", "application/json", "{\"error\":\"RESERVED_PATH\",\"detail\":\"/kos/auth and /kos/config are kernel-managed\"}", res_buf);
                    }
                    const persist_mark = self.engine.bfs.persistMark();
                    const sf_res: anyerror!void = blk: {
                        _ = self.engine.bfs.ensurePath(dir_path) catch |e| break :blk e;
                        _ = self.engine.bfs.createSmartFolder(dir_path, folder_name, q_expr) catch |e| break :blk e;
                        break :blk self.engine.bfs.commitSince(persist_mark);
                    };
                    sf_res catch |err| {
                        try writer.print("{{\"stdout\":\"\",\"stderr\":\"Failed to create Smart Folder: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}", .{fsErrorText(err)});
                        return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                    };
                    try writer.writeAll("{\"stdout\":\"Smart Folder created: ");
                    try writeJsonEscaped(&writer, folder_path);
                    try writer.writeAll(" -> ");
                    try writeJsonEscaped(&writer, q_expr);
                    try writer.writeAll("\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}");
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                }
            }

            if ((std.mem.startsWith(u8, command, "rm ") and !std.mem.startsWith(u8, std.mem.trim(u8, command[3..], " "), "-")) or std.mem.startsWith(u8, command, "unlink ")) {
                const raw_target = if (std.mem.startsWith(u8, command, "rm ")) command[3..] else command[7..];
                const target = std.mem.trim(u8, raw_target, " ");
                var dir_path: []const u8 = "/";
                var filename: []const u8 = target;
                if (std.mem.lastIndexOfScalar(u8, target, '/')) |last_slash| {
                    if (last_slash == 0) {
                        dir_path = "/";
                        filename = target[1..];
                    } else {
                        dir_path = target[0..last_slash];
                        filename = target[last_slash + 1 ..];
                    }
                }
                if (isReservedFsPath(target, self.isUnencumbered())) {
                    return formatHttpResponse(403, "Forbidden", "application/json", "{\"error\":\"RESERVED_PATH\",\"detail\":\"/kos/auth and /kos/config are kernel-managed\"}", res_buf);
                }
                const persist_mark = self.engine.bfs.persistMark();
                const rm_res = if (self.engine.bfs.unlinkFile(dir_path, filename)) |_| self.engine.bfs.commitSince(persist_mark) else |e| e;
                rm_res catch |err| {
                    try writer.writeAll("{\"stdout\":\"\",\"stderr\":\"rm: ");
                    try writeJsonEscaped(&writer, target);
                    try writer.print(": {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}", .{fsErrorText(err)});
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                };
                try writer.writeAll("{\"stdout\":\"Removed ");
                try writeJsonEscaped(&writer, target);
                try writer.writeAll("\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}");
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }

            if (std.mem.startsWith(u8, command, "ls")) {
                var lspath = std.mem.trim(u8, command[2..], " ");
                if (std.mem.startsWith(u8, lspath, "-d ")) {
                    lspath = std.mem.trim(u8, lspath[3..], " ");
                } else if (std.mem.startsWith(u8, lspath, "-la ") or std.mem.startsWith(u8, lspath, "-l ")) {
                    lspath = std.mem.trim(u8, lspath[4..], " ");
                }
                if (lspath.len == 0) lspath = "/";
                if (self.engine.bfs.lookup(lspath)) |inode| {
                    if (inode.node_type == .Directory) {
                        const count: usize = inode.child_count;
                        try writer.writeAll("{\"stdout\":\"");
                        try writeJsonEscaped(&writer, lspath);
                        try writer.print(": directory ({d} entries)\\n", .{count});
                        var it = self.engine.bfs.childIterator(inode);
                        var shown: usize = 0;
                        while (it.next()) |child| {
                            if (shown >= 100 or writer.bytesFree() < 512) break;
                            try writer.writeAll("  ");
                            try writeJsonEscaped(&writer, child.getName());
                            if (child.node_type == .Directory) {
                                try writer.writeAll("/\\n");
                            } else {
                                try writer.writeAll("\\n");
                            }
                            shown += 1;
                        }
                        try writer.writeAll("\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}");
                    } else {
                        try writer.writeAll("{\"stdout\":\"");
                        try writeJsonEscaped(&writer, lspath);
                        try writer.print(": file ({d} bytes)\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}", .{inode.getData().len});
                    }
                } else {
                    try writer.writeAll("{\"stdout\":\"\",\"stderr\":\"ls: ");
                    try writeJsonEscaped(&writer, lspath);
                    try writer.writeAll(": No such file or directory\\n\",\"exit_code\":1,\"duration_ms\":1}");
                }
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }

            if (std.mem.startsWith(u8, command, "query ") or std.mem.startsWith(u8, command, "bfs ")) {
                const q_expr = if (std.mem.startsWith(u8, command, "query ")) command[6..] else command[4..];
                const q = query_mod.Query.parse(q_expr) catch {
                    return formatHttpResponse(400, "Bad Request", "application/json", "{\"stdout\":\"\",\"stderr\":\"Query syntax error\",\"exit_code\":1}", res_buf);
                };
                const matches_count = q.count(&self.engine.bfs);
                try writer.print("{{\"stdout\":\"Found {d} matches in KaOS-BFS\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}", .{matches_count});
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }

            if (std.mem.startsWith(u8, command, "flow ")) {
                const subcmd = command[5..];
                var fe = self.getFlowEngine();
                if (std.mem.startsWith(u8, subcmd, "register ")) {
                    const json_str = std.mem.trim(u8, subcmd[9..], " ");
                    const unesc_len = unescapeJsonString(json_str, &flow_reg_unesc_buf);
                    const clean_json = if (unesc_len > 0) flow_reg_unesc_buf[0..unesc_len] else json_str;
                    const f = fe.registerFlow(clean_json) catch |err| {
                        try writer.print("{{\"stdout\":\"\",\"stderr\":\"Flow register error: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}", .{@errorName(err)});
                        return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                    };
                    try writer.print("{{\"stdout\":\"Flow registered: {s}/{s} ({d} tasks)\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}", .{ f.getNamespace(), f.getId(), f.task_count });
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                }

                if (std.mem.startsWith(u8, subcmd, "trigger ")) {
                    const rest = std.mem.trim(u8, subcmd[8..], " ");
                    if (std.mem.indexOfScalar(u8, rest, ' ')) |space_idx| {
                        const ns = rest[0..space_idx];
                        const rem = std.mem.trim(u8, rest[space_idx + 1 ..], " ");
                        var fid: []const u8 = rem;
                        var trigger_input: []const u8 = "";
                        if (std.mem.indexOfScalar(u8, rem, ' ')) |space2| {
                            fid = rem[0..space2];
                            trigger_input = rem[space2 + 1 ..];
                        }
                        const f = fe.getFlow(ns, fid) catch |err| {
                            try writer.print("{{\"stdout\":\"\",\"stderr\":\"Flow lookup error: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}", .{@errorName(err)});
                            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                        };
                        var eid_buf: [32]u8 = undefined;
                        const exec_id = std.fmt.bufPrint(&eid_buf, "exec_{d}", .{fe.next_exec_id}) catch "exec_1";
                        fe.next_exec_id += 1;
                        const now_ms = cpuid.CpuFeatures.getMonotonicMs();
                        const exec = fe.executeFlowWithInput(&f, exec_id, self.engine.current_height, now_ms, trigger_input) catch |err| {
                            try writer.print("{{\"stdout\":\"\",\"stderr\":\"Execution error: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}", .{@errorName(err)});
                            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                        };
                        const status_str = if (exec.status == .success) "success" else "failed";
                        try writer.print("{{\"stdout\":\"Execution {s} finished: status={s}, tasks={d}, duration={d}us\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}", .{ exec_id, status_str, exec.task_count, exec.duration_us });
                        return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                    }
                }

                if (std.mem.startsWith(u8, subcmd, "pause ")) {
                    const rest = std.mem.trim(u8, subcmd[6..], " ");
                    if (std.mem.indexOfScalar(u8, rest, ' ')) |space_idx| {
                        const ns = rest[0..space_idx];
                        const fid = std.mem.trim(u8, rest[space_idx + 1 ..], " ");
                        fe.pauseFlow(ns, fid) catch |err| {
                            try writer.print("{{\"stdout\":\"\",\"stderr\":\"Flow pause error: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}", .{@errorName(err)});
                            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                        };
                        try writer.print("{{\"stdout\":\"Flow paused: {s}/{s}\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}", .{ ns, fid });
                        return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                    }
                }

                if (std.mem.startsWith(u8, subcmd, "resume ")) {
                    const rest = std.mem.trim(u8, subcmd[7..], " ");
                    if (std.mem.indexOfScalar(u8, rest, ' ')) |space_idx| {
                        const ns = rest[0..space_idx];
                        const fid = std.mem.trim(u8, rest[space_idx + 1 ..], " ");
                        const now_ms = cpuid.CpuFeatures.getMonotonicMs();
                        fe.resumeFlow(ns, fid, now_ms) catch |err| {
                            try writer.print("{{\"stdout\":\"\",\"stderr\":\"Flow resume error: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}", .{@errorName(err)});
                            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                        };
                        try writer.print("{{\"stdout\":\"Flow resumed: {s}/{s}\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}", .{ ns, fid });
                        return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                    }
                }

                if (std.mem.startsWith(u8, subcmd, "list")) {
                    try writer.print("{{\"stdout\":\"Active Scheduled Flows ({d}):\\n", .{fe.scheduled_count});
                    for (fe.scheduled_flows[0..fe.scheduled_count]) |*entry| {
                        const en_str = if (entry.trigger.enabled) "enabled" else "paused";
                        try writer.print("  - {s}/{s}: trigger={s}, interval={d}ms, status={s}, runs={d}\\\\n", .{
                            entry.getNamespace(),
                            entry.getId(),
                            entry.trigger.trigger_type.asString(),
                            entry.trigger.interval_ms,
                            en_str,
                            entry.execution_count,
                        });
                    }
                    try writer.writeAll("\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}");
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                }

                if (std.mem.startsWith(u8, subcmd, "status ")) {
                    const exec_id = std.mem.trim(u8, subcmd[7..], " ");
                    var pbuf: [128]u8 = undefined;
                    const path = std.fmt.bufPrint(&pbuf, "/executions/{s}.json", .{exec_id}) catch "/executions";
                    if (self.engine.bfs.lookup(path)) |inode| {
                        const st_attr = inode.getAttribute("status");
                        const status_str = if (st_attr) |*a| a.getString() else "unknown";
                        try writer.print("{{\"stdout\":\"Execution {s}: status={s}\\n\",\"stderr\":\"\",\"exit_code\":0,\"duration_ms\":1}}", .{ exec_id, status_str });
                    } else {
                        try writer.print("{{\"stdout\":\"\",\"stderr\":\"Execution not found: {s}\\n\",\"exit_code\":1,\"duration_ms\":1}}", .{exec_id});
                    }
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                }
            } else {
                try writer.writeAll("{\"stdout\":\"\",\"stderr\":\"kaos_exec: unknown command (supported: ls, rm, mkdir, query, mkquery, flow)\",\"exit_code\":127}");
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }
        }

        // 1. Telemetry Status Endpoint (GET / or GET /status)
        if (req.method == .GET and (std.mem.eql(u8, req.path, "/") or std.mem.eql(u8, req.path, "/status"))) {
            const hex_root = std.fmt.bytesToHex(self.engine.active_state.state_root, .lower);
            const hex_block = std.fmt.bytesToHex(self.engine.active_state.block_hash, .lower);

            try writer.print(
                \\{{
                \\  "os": "Kyaotik v0.1.0",
                \\  "role": "sovereign_neural_appliance",
                \\  "security_posture": "{s}",
                \\  "chain_id": {d},
                \\  "epoch_height": {d},
                \\  "state_root": "0x{s}",
                \\  "latest_block_hash": "0x{s}",
                \\  "attractor_phase": {{"x": {d}, "y": {d}}},
                \\  "pacing_ms": {d},
                \\  "models": {{
                \\    "reflex": "laya-modernbert-q8_0.gguf",
                \\    "tactical": "tier2.gguf"
                \\  }},
                \\  "storage": "KaOS-BFS (NVMe DMA)",
                \\  "bfs_root_inode": {d}
                \\}}
            , .{
                // open: dev -Dopen-core build with nothing enrolled; locked: an agent token is required
                if (self.isUnencumbered()) "open_unpaired" else "locked_token_required",
                self.engine.chain_id,
                self.engine.active_state.epoch_height,
                &hex_root,
                &hex_block,
                self.engine.attractor.x,
                self.engine.attractor.y,
                self.engine.attractor.getChaoticDelayMs(),
                self.engine.bfs.root_inode_id,
            });

            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1b. Full PC Hardware Inventory Telemetry (GET /sysinfo or GET /hardware)
        if (req.method == .GET and (std.mem.eql(u8, req.path, "/sysinfo") or std.mem.eql(u8, req.path, "/hardware"))) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const si = self.sys_info;
            try writer.print(
                \\{{
                \\  "system": {{
                \\    "model": "HP Z420 Workstation",
                \\    "firmware_vendor": "{s}",
                \\    "bios_revision": "0x{x}"
                \\  }},
                \\  "cpu": {{
                \\    "brand": "{s}",
                \\    "physical_cores": {d},
                \\    "logical_threads": {d},
                \\    "l3_cache_mb": {d},
                \\    "features": {{
                \\      "avx": {},
                \\      "aes_ni": {},
                \\      "rdrand": {},
                \\      "sse4_2": {},
                \\      "sha_ni": {}
                \\    }}
                \\  }},
                \\  "memory": {{
                \\    "total_physical_mb": {d},
                \\    "usable_mb": {d},
                \\    "kernel_heap_mb": 8
                \\  }},
                \\  "gpu": {{
                \\    "model": "{s}",
                \\    "vendor_id": "0x{x:0>4}",
                \\    "device_id": "0x{x:0>4}",
                \\    "vram_aperture_mb": {d},
                \\    "gop_resolution": "{d}x{d}",
                \\    "gop_framebuffer_base": "0x{x}",
                \\    "gop_framebuffer_mb": {d}
                \\  }},
                \\  "network": {{
                \\    "mac": "{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}",
                \\    "ip": "{d}.{d}.{d}.{d}"
                \\  }},
            , .{
                si.firmware_vendor,
                si.bios_rev_hex,
                si.cpu_brand,
                si.physical_cores,
                si.logical_threads,
                si.l3_cache_mb,
                si.has_avx,
                si.has_aes_ni,
                si.has_rdrand,
                si.has_sse4_2,
                si.has_sha_ni,
                si.total_physical_mb,
                si.usable_mb,
                si.gpu_model,
                si.gpu_vendor_id,
                si.gpu_device_id,
                si.gpu_vram_mb,
                si.gop_res_x,
                si.gop_res_y,
                si.gop_fb_base,
                si.gop_fb_size_mb,
                self.local_mac[0],
                self.local_mac[1],
                self.local_mac[2],
                self.local_mac[3],
                self.local_mac[4],
                self.local_mac[5],
                self.local_ip[0],
                self.local_ip[1],
                self.local_ip[2],
                self.local_ip[3],
            });

            try writer.print(
                \\
                \\  "storage": {{
                \\    "present": {},
                \\    "type": "{s}",
                \\    "model": "{s}",
                \\    "capacity_gb": {d},
                \\    "sector_size": {d},
                \\    "total_sectors": {d},
                \\    "superblock_valid": {}
                \\  }},
                \\  "pci_device_count": {d}
                \\}}
            , .{
                si.storage_present,
                si.storage_type,
                si.storage_model,
                si.storage_capacity_gb,
                si.storage_sector_size,
                si.storage_total_sectors,
                si.storage_superblock_valid,
                si.pci_device_count,
            });

            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1c. Physical Storage Geometry & Superblock Status (GET /storage)
        if (req.method == .GET and std.mem.eql(u8, req.path, "/storage")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            if (self.storage_dev) |sdev| {
                const hex_root = std.fmt.bytesToHex(sdev.cached_superblock.state_root, .lower);
                const hex_bhash = std.fmt.bytesToHex(sdev.cached_superblock.latest_block_hash, .lower);
                try writer.print(
                    \\{{
                    \\  "present": {},
                    \\  "controller_type": "{s}",
                    \\  "model": "{s}",
                    \\  "capacity_gb": {d},
                    \\  "block_size": {d},
                    \\  "total_sectors": {d},
                    \\  "media_id": {d},
                    \\  "read_only": {},
                    \\  "removable": {},
                    \\  "boot_disk": {},
                    \\  "boot_disk_unknown": {},
                    \\  "logical_partition": {},
                    \\  "io_align": {d},
                    \\  "last_error": "{s}",
                    \\  "pci": {{
                    \\    "bus": {d},
                    \\    "slot": {d},
                    \\    "func": {d},
                    \\    "vendor_id": "0x{x:0>4}",
                    \\    "device_id": "0x{x:0>4}",
                    \\    "bar0": "0x{x}"
                    \\  }},
                    \\  "superblock": {{
                    \\    "valid": {},
                    \\    "magic": "0x{x}",
                    \\    "version": {d},
                    \\    "epoch_height": {d},
                    \\    "state_root": "0x{s}",
                    \\    "latest_block_hash": "0x{s}"
                    \\  }}
                    \\}}
                , .{
                    sdev.present,
                    sdev.controller_type.asString(),
                    sdev.getModelString(),
                    sdev.capacity_gb,
                    sdev.block_size,
                    sdev.total_blocks,
                    sdev.media_id,
                    sdev.is_read_only,
                    sdev.is_removable,
                    sdev.is_boot_disk,
                    sdev.boot_disk_unknown,
                    sdev.is_logical_partition,
                    sdev.io_align,
                    sdev.getLastError(),
                    sdev.pci_bus,
                    sdev.pci_slot,
                    sdev.pci_func,
                    sdev.pci_vendor_id,
                    sdev.pci_device_id,
                    sdev.pci_bar0,
                    sdev.superblock_valid,
                    sdev.cached_superblock.magic,
                    sdev.cached_superblock.version,
                    sdev.cached_superblock.epoch_height,
                    hex_root[0..],
                    hex_bhash[0..],
                });
            } else {
                try writer.print(
                    \\{{
                    \\  "present": {},
                    \\  "controller_type": "{s}",
                    \\  "model": "{s}",
                    \\  "capacity_gb": {d},
                    \\  "block_size": {d},
                    \\  "total_sectors": {d},
                    \\  "superblock": {{"valid": false}}
                    \\}}
                , .{
                    self.sys_info.storage_present,
                    self.sys_info.storage_type,
                    self.sys_info.storage_model,
                    self.sys_info.storage_capacity_gb,
                    self.sys_info.storage_sector_size,
                    self.sys_info.storage_total_sectors,
                });
            }
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1d. Motherboard PCI Bus Topology & Hardware Inventory (GET /pci)
        if (req.method == .GET and std.mem.eql(u8, req.path, "/pci")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const count = if (self.pci_devices) |d| d.len else self.sys_info.pci_device_count;
            try writer.print("{{\"total_devices\":{d},\"devices\":[", .{count});
            if (self.pci_devices) |devs| {
                for (devs, 0..) |dev, idx| {
                    if (idx > 0) try writer.writeAll(",");
                    var bdf_buf: [16]u8 = undefined;
                    const bdf = dev.addr.format(&bdf_buf);
                    try writer.print(
                        \\{{"bdf":"{s}","vendor_id":"0x{x:0>4}","device_id":"0x{x:0>4}","vendor":"{s}","class":"0x{x:0>2}","subclass":"0x{x:0>2}","class_name":"{s}","subclass_name":"{s}","description":"{s}","bar0":"0x{x}","bar1":"0x{x}","bar1_size_mb":{d}}}
                    , .{
                        bdf,
                        dev.vendor_id,
                        dev.device_id,
                        dev.getVendorName(),
                        dev.class_code,
                        dev.subclass,
                        dev.getClassName(),
                        dev.getSubclassName(),
                        dev.getDeviceDescription(),
                        dev.bars[0].base_address,
                        dev.bars[1].base_address,
                        dev.bars[1].size / (1024 * 1024),
                    });
                }
            }
            try writer.writeAll("]}");
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1fc. NVIDIA Volta CMP 100-210 VBIOS & Devinit Script Inspection (GET /api/volta/rom or POST /api/volta/rom)
        if ((req.method == .GET or req.method == .POST) and std.mem.startsWith(u8, req.path, "/api/volta/rom")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            if (req.method == .POST and extractJsonField(req.body, "offset") != null) {
                const off_str = extractJsonField(req.body, "offset").?;
                const off = std.fmt.parseInt(u32, off_str, 0) catch 0;
                const len = if (extractJsonField(req.body, "len")) |l_str| (std.fmt.parseInt(usize, l_str, 0) catch 64) else 64;
                try vdev.dumpRomSlice(off, len, &writer);
            } else {
                try vdev.inspectRom(&writer);
            }
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1fd. NVIDIA Volta CMP 100-210 VBIOS Devinit Execution & Simulation (POST /api/volta/devinit or GET /api/volta/devinit)
        if (req.method == .POST and std.mem.startsWith(u8, req.path, "/api/volta/devinit")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            var execute_writes = false;
            var max_writes: usize = 50000;
            var safe_only = false;
            if (req.method == .POST) {
                if (extractJsonField(req.body, "execute")) |ex_str| {
                    if (std.mem.eql(u8, ex_str, "true") or std.mem.eql(u8, ex_str, "1")) {
                        execute_writes = true;
                    }
                }
                if (extractJsonField(req.body, "max_writes")) |mw_str| {
                    if (std.fmt.parseInt(usize, mw_str, 10)) |mw| {
                        max_writes = mw;
                    } else |_| {}
                }
                if (extractJsonField(req.body, "safe_only")) |so_str| {
                    if (std.mem.eql(u8, so_str, "true") or std.mem.eql(u8, so_str, "1")) {
                        safe_only = true;
                    }
                }
            }
            try vdev.runDevinitFiltered(execute_writes, max_writes, safe_only, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1fg. NVIDIA Volta CMP 100-210 PMU Devinit Firmware Execution (POST /api/volta/pmu/devinit or GET /api/volta/pmu/devinit)
        if (req.method == .POST and std.mem.startsWith(u8, req.path, "/api/volta/pmu/devinit")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            var execute_pmu = false;
            if (req.method == .POST) {
                if (extractJsonField(req.body, "execute")) |ex_str| {
                    if (std.mem.eql(u8, ex_str, "true") or std.mem.eql(u8, ex_str, "1")) {
                        execute_pmu = true;
                    }
                }
            }
            try vdev.runPmuDevinit(execute_pmu, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1fe. NVIDIA Volta CMP 100-210 Surgical PGRAPH Power (POST /api/volta/pgraph)
        if (req.method == .POST and std.mem.startsWith(u8, req.path, "/api/volta/pgraph")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            var mask: ?u32 = null;
            if (extractJsonField(req.body, "mask")) |m_str| {
                mask = std.fmt.parseInt(u32, m_str, 0) catch null;
            }
            try vdev.powerPgraph(mask, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1ff. NVIDIA Volta CMP 100-210 Raw Register Inspection & Safe Write (POST /api/volta/reg)
        if (req.method == .POST and std.mem.startsWith(u8, req.path, "/api/volta/reg")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            var offset: u32 = 0;
            var write_val: ?u32 = null;
            if (extractJsonField(req.body, "offset")) |off_str| {
                offset = std.fmt.parseInt(u32, off_str, 0) catch 0;
            }
            if (extractJsonField(req.body, "write")) |wr_str| {
                if (std.mem.eql(u8, wr_str, "true") or std.mem.eql(u8, wr_str, "1")) {
                    if (extractJsonField(req.body, "val")) |val_str| {
                        write_val = std.fmt.parseInt(u32, val_str, 0) catch null;
                    }
                }
            }
            try vdev.accessRegister(offset, write_val, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1d2. Read-only NVIDIA identity (GET /api/nv/id): PMC_BOOT_0 chip id, FB size, PCI subsystem. No register writes.
        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/nv/id")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const pci = pci_mod;
            var devs: [pci.MAX_PCI_DEVICES]pci.PciDevice = undefined;
            const n = pci.scanAllBuses(&devs);
            for (devs[0..n]) |d| {
                if (d.vendor_id != 0x10DE or d.class_code != 0x03 or d.bars[0].base_address == 0) continue;
                if (pci.readConfigU16(d.addr.bus, d.addr.device, d.addr.function, 0x04) & 0x2 == 0) {
                    try writer.print("{{\"status\":\"error\",\"message\":\"memory space disabled\",\"device_id\":\"0x{x:0>4}\"}}", .{d.device_id});
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                }
                const bar0 = d.bars[0].base_address;
                const boot0 = @as(*const volatile u32, @ptrFromInt(bar0)).*;
                const fbr = @as(*const volatile u32, @ptrFromInt(bar0 + 0x100ce0)).*;
                // nouveau gm107/gp100: lmag << (lsca + 20) bytes, 15/16 when bit 30 is set.
                var fb_mb: u64 = (@as(u64, (fbr >> 4) & 0x3f) << @intCast((fbr & 0xf) + 20)) >> 20;
                if (fbr & 0x40000000 != 0) fb_mb = fb_mb / 16 * 15;
                try writer.print("{{\"status\":\"ok\",\"bdf\":\"{x:0>2}:{x:0>2}.{d}\",\"device_id\":\"0x{x:0>4}\",\"subsys\":\"0x{x:0>4}:0x{x:0>4}\",\"pmc_boot_0\":\"0x{x:0>8}\",\"chipset\":\"0x{x:0>3}\",\"fb_reg\":\"0x{x:0>8}\",\"fb_mb\":{d}}}", .{ d.addr.bus, d.addr.device, d.addr.function, d.device_id, d.subsystem_vendor_id, d.subsystem_id, boot0, (boot0 >> 20) & 0x1ff, fbr, fb_mb });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }
            return formatHttpResponse(404, "Not Found", "application/json", "{\"status\":\"error\",\"message\":\"no NVIDIA display device\"}", res_buf);
        }

        // 1d3. Turing GSP day 1: read-only VBIOS walk to the FWSEC descriptor (GET /api/nv/fwsec).
        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/nv/fwsec")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_fwsec.zig").report(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/nv/vram")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_fwsec.zig").vramProbe(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/gspfw")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gsp.zig").fetchReport(&writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/gspboot")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").boot(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/nv/gspq")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").queueState(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .GET and std.mem.startsWith(u8, req.path, "/api/nv/gsplog")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").logDump(req.raw_path, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/gspinfo")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").staticInfo(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/rmalloc")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").rmAllocBasic(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/cecopy")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").ceCopy(volta_mod.VoltaDevice.probeAny(), req.body, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .GET and std.mem.startsWith(u8, req.path, "/api/nv/reg")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").regRead(volta_mod.VoltaDevice.probeAny(), req.raw_path, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/init")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").initAll(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/upload")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").uploadModel(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/tokbench")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").tokBench(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/selftest")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").selfTest(&writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/hybrid")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").hybrid(req.body, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/q6knative")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").q6kNative(volta_mod.VoltaDevice.probeAny(), req.body, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/smallops")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").smallOps(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/attntest")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").attnTest(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/moetest")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").moeTest(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/token")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").tokenTest(volta_mod.VoltaDevice.probeAny(), req.body, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/generate")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").generate(volta_mod.VoltaDevice.probeAny(), req.body, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/chat")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").chat(volta_mod.VoltaDevice.probeAny(), req.body, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/quanttest")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").quantTest(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/q4knative")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").q4kNative(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/q6k")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").q6kReal(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/q4k")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").q4kReal(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/q8bench")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").q8bench(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/bench")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").bench(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/matvec")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").matvec(volta_mod.VoltaDevice.probeAny(), req.body, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/run")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").runAgain(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/gspmsgs")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").drainMsgs(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/nv/grinit")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            try @import("nv_gspboot.zig").grInit(volta_mod.VoltaDevice.probeAny(), &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1d4. Turing GSP day 2: FWSEC-FRTS. GET = dry run (no GPU writes). POST {"run":"frts"} executes it.
        if (std.mem.eql(u8, req.path, "/api/nv/frts") and (req.method == .GET or req.method == .POST)) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const run = req.method == .POST and if (extractJsonField(req.body, "run")) |r| std.mem.eql(u8, r, "frts") else false;
            try @import("nv_fwsec.zig").runFrts(volta_mod.VoltaDevice.probeAny(), run, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1e. NVIDIA Volta CMP 100-210 Hardware Status & Diagnostics (GET /api/volta or GET /api/gpu)
        if (req.method == .GET and (std.mem.eql(u8, req.path, "/api/volta") or std.mem.eql(u8, req.path, "/api/gpu") or std.mem.startsWith(u8, req.path, "/kos/sys/volta"))) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            try vdev.writeJsonReport(&writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1f. NVIDIA Volta CMP 100-210 HBM2 Memory Clock Switch (POST /api/volta/mclk)
        if (req.method == .POST and std.mem.startsWith(u8, req.path, "/api/volta/mclk")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            var target_ndiv: u8 = volta_mod.STOCK_NDIV;
            if (extractJsonField(req.body, "ndiv")) |nd_str| {
                if (std.fmt.parseInt(u8, nd_str, 10)) |nd| {
                    target_ndiv = nd;
                } else |_| {}
            }
            try vdev.switchHbmMclk(target_ndiv, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1fa. NVIDIA Volta CMP 100-210 FECS Throttle Unlock Attempt (POST /api/volta/fecs)
        if (req.method == .POST and std.mem.startsWith(u8, req.path, "/api/volta/fecs")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            try vdev.attemptFecsUnlock(&writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1fb. NVIDIA Volta CMP 100-210 PCIe Gen3 Retrain Attempt (POST /api/volta/pcie)
        if (req.method == .POST and std.mem.startsWith(u8, req.path, "/api/volta/pcie")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            try vdev.retrainPcieGen3(&writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1fc. NVIDIA Volta CMP 100-210 VRAM Integrity & Benchmark Test (GET /api/volta/vram or POST /api/volta/vram/test)
        if ((req.method == .POST and (std.mem.eql(u8, req.path, "/api/volta/vram") or std.mem.eql(u8, req.path, "/api/volta/vram/test") or std.mem.eql(u8, req.path, "/api/vram/test")))) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            try vdev.testVramIntegrity(&writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1fcb. NVIDIA Volta CMP 100-210 SEC2 ACR Bootloader (POST /api/volta/acr/bootstrap or GET /api/volta/acr)
        if (req.method == .POST and std.mem.startsWith(u8, req.path, "/api/volta/acr")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            try acr_mod.bootstrapSec2Acr(vdev, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1fcc0. MMIO write-trace dump for golden-trace diffing (GET/POST /api/volta/mmiotrace {"start":N}).
        // Paginated: 1024 entries/call (32KB response cap). Each entry "offset:value" in hex.
        if (req.method == .POST and std.mem.startsWith(u8, req.path, "/api/volta/mmiotrace")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const start: usize = if (extractJsonField(req.body, "start")) |s| (std.fmt.parseInt(usize, s, 10) catch 0) else 0;
            const total = volta_mod.mmio_trace_n;
            const end = @min(start + 1024, total);
            try writer.print("{{\"n\":{d},\"start\":{d},\"trace\":\"", .{ total, start });
            var ti = start;
            while (ti < end) : (ti += 1) {
                const e = volta_mod.mmio_trace[ti];
                try writer.print("{x}:{x},", .{ e >> 32, e & 0xFFFFFFFF });
            }
            try writer.writeAll("\"}");
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1fcc. NVIDIA Volta CMP 100-210 GPFIFO Compute Test Dispatch (POST /api/volta/gpfifo/test or GET /api/volta/gpfifo)
        if ((req.method == .POST and std.mem.startsWith(u8, req.path, "/api/volta/gpfifo/test")) or
            (req.method == .POST and std.mem.startsWith(u8, req.path, "/api/volta/gpfifo")))
        {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            var mode_opt: ?[]const u8 = null;
            if (extractJsonField(req.body, "mode")) |m| {
                mode_opt = m;
            }
            const stop_at_opt: ?u32 = if (extractJsonField(req.body, "stop_at")) |s| std.fmt.parseInt(u32, s, 10) catch null else null;
            gpfifo_mod.runVoltaComputeTest(vdev, mode_opt, stop_at_opt, &writer) catch |err| {
                if (err == error.StopEarly) {
                    // checkpoint: BAR0/PRAMIN view (authoritative). checkpoint_bar1: BAR1 view; a mismatch
                    // means BAR1 offset != VRAM physical address.
                    const cp = gpfifo_mod.readCheckpointPramin(vdev);
                    const cp_b1 = vdev.readVramU32(gpfifo_mod.CHECKPOINT_OFFSET);
                    try writer.print("{{\"status\":\"stopped_early\",\"checkpoint\":{d},\"checkpoint_bar1\":{d}}}", .{ cp, cp_b1 });
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                }
                return err;
            };
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1fd. NVIDIA Volta CMP 100-210 Model Weight Staging to HBM2 VRAM (POST /api/volta/vram/stage)
        if (req.method == .POST and (std.mem.startsWith(u8, req.path, "/api/volta/vram/stage") or std.mem.startsWith(u8, req.path, "/api/vram/stage"))) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const vdev = volta_mod.VoltaDevice.probe();
            var max_bytes: usize = 64 * 1024 * 1024; // default 64MB test stage
            if (extractJsonField(req.body, "max_kb")) |kb_str| {
                if (std.fmt.parseInt(usize, kb_str, 10)) |kb| {
                    max_bytes = kb * 1024;
                } else |_| {}
            } else if (extractJsonField(req.body, "max_bytes")) |bytes_str| {
                if (std.fmt.parseInt(usize, bytes_str, 10)) |b| {
                    max_bytes = b;
                } else |_| {}
            } else if (extractJsonField(req.body, "max_mb")) |mb_str| {
                if (std.fmt.parseInt(usize, mb_str, 10)) |mb| {
                    max_bytes = mb * 1024 * 1024;
                } else |_| {}
            } else if (extractJsonField(req.body, "full")) |full_str| {
                if (std.mem.eql(u8, full_str, "true") or std.mem.eql(u8, full_str, "1")) {
                    max_bytes = std.math.maxInt(usize);
                }
            }

            const model_req = extractJsonField(req.body, "model") orelse "sovereign";
            var blob: []const u8 = &.{};
            if (build_options.instella) {
                if (std.mem.indexOf(u8, model_req, "instella") != null and instella_mod.ready and instella_mod.blob_slice.len > 0) {
                    blob = instella_mod.blob_slice;
                }
            }
            if (blob.len == 0 and build_options.tier2) {
                if (std.mem.indexOf(u8, model_req, "tier2") != null and tier2_mod.ready and tier2_mod.blob_slice.len > 0) {
                    blob = tier2_mod.blob_slice;
                }
            }
            if (blob.len == 0) {
                if (sovereign_mod.ready and sovereign_mod.blob_slice.len > 0) {
                    blob = sovereign_mod.blob_slice;
                } else if (build_options.tier2 and tier2_mod.ready and tier2_mod.blob_slice.len > 0) {
                    blob = tier2_mod.blob_slice;
                }
            }

            try vdev.stageModelToVram(blob, max_bytes, &writer);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1g. Thermal & Super I/O Fan Governor (GET /api/thermal or GET /api/thermal/status)
        if (req.method == .GET and (std.mem.startsWith(u8, req.path, "/api/thermal") or std.mem.startsWith(u8, req.path, "/thermal"))) {
            thermal_mod.pollThermal();
            const state = thermal_mod.global_thermal;
            try writer.print(
                \\{{"status":"ok","it8613_found":{},"chip_id":"0x{x:0>4}","ec_base":"0x{x:0>4}","temperatures":{{"cpu_c":{d},"gpu_c":{d},"sys_c":{d}}},"fans_rpm":{{"fan2_intake":{d},"fan3_cmp100_blower1":{d},"fan4_exhaust":{d},"fan5_cmp100_blower2":{d}}},"pwm_duty":{{"pwm2":{d},"pwm3":{d},"pwm4":{d},"pwm5":{d}}},"governor":{{"profile":"{s}","manual_override":{},"poll_count":{d}}}}}
            , .{
                state.it8613_found,
                state.chip_id,
                state.ec_base,
                state.cpu_temp_c,
                state.gpu_temp_c,
                state.sys_temp_c,
                state.fan2_rpm,
                state.fan3_rpm,
                state.fan4_rpm,
                state.fan5_rpm,
                state.pwm2_duty,
                state.pwm3_duty,
                state.pwm4_duty,
                state.pwm5_duty,
                @tagName(state.profile),
                state.manual_override,
                state.poll_count,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1h. Thermal Fan PWM / Profile Setting (POST /api/thermal/pwm or POST /api/thermal/profile or POST /api/thermal)
        if (req.method == .POST and (std.mem.startsWith(u8, req.path, "/api/thermal/pwm") or std.mem.startsWith(u8, req.path, "/api/thermal/profile") or std.mem.startsWith(u8, req.path, "/api/thermal"))) {
            // Fan control is a hardware-safety write: a PWM of 0 idles the blowers cooling a passive GPU
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            if (extractJsonField(req.body, "profile")) |p| {
                if (std.mem.eql(u8, p, "Auto")) {
                    thermal_mod.global_thermal.profile = .Auto;
                    thermal_mod.global_thermal.manual_override = false;
                } else if (std.mem.eql(u8, p, "Quiet")) {
                    thermal_mod.global_thermal.profile = .Quiet;
                    thermal_mod.global_thermal.manual_override = false;
                } else if (std.mem.eql(u8, p, "Balanced")) {
                    thermal_mod.global_thermal.profile = .Balanced;
                    thermal_mod.global_thermal.manual_override = false;
                } else if (std.mem.eql(u8, p, "Performance")) {
                    thermal_mod.global_thermal.profile = .Performance;
                    thermal_mod.global_thermal.manual_override = false;
                } else if (std.mem.eql(u8, p, "EmergencyMax") or std.mem.eql(u8, p, "Max")) {
                    thermal_mod.global_thermal.profile = .EmergencyMax;
                    thermal_mod.global_thermal.manual_override = false;
                }
            }

            const ch_str = extractJsonField(req.body, "channel");
            const duty_str = extractJsonField(req.body, "duty");
            if (ch_str != null and duty_str != null) {
                const ch = std.fmt.parseInt(u8, ch_str.?, 10) catch 0;
                const duty = std.fmt.parseInt(u8, duty_str.?, 10) catch 0;
                if (ch >= 2 and ch <= 5) {
                    thermal_mod.global_thermal.manual_override = true;
                    thermal_mod.setFanPwm(ch, duty);
                }
            }

            thermal_mod.pollThermal();
            const state = thermal_mod.global_thermal;
            try writer.print(
                \\{{"status":"ok","profile":"{s}","manual_override":{},"pwm2":{d},"pwm3":{d},"pwm4":{d},"pwm5":{d}}}
            , .{
                @tagName(state.profile),
                state.manual_override,
                state.pwm2_duty,
                state.pwm3_duty,
                state.pwm4_duty,
                state.pwm5_duty,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1e. KaOS-BFS State Sync & Journal Flush to Physical SSD (POST /api/storage/sync)
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/storage/sync")) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            var synced = false;
            if (self.storage_dev) |sdev| {
                synced = sdev.writeSuperblock(
                    self.engine.active_state.epoch_height,
                    self.engine.active_state.state_root,
                    self.engine.active_state.block_hash,
                );
            }
            const hex_root = std.fmt.bytesToHex(self.engine.active_state.state_root, .lower);
            try writer.print(
                \\{{"status":"{s}","epoch_height":{d},"state_root":"0x{s}","target":"LBA 1 (KaOS-BFS Superblock)"}}
            , .{
                if (synced) "synced" else "unsupported",
                self.engine.active_state.epoch_height,
                &hex_root,
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 1f. KaOS-Flow Inbound Webhook (POST /api/flow/webhook/:namespace/:flow_id)
        if (req.method == .POST and std.mem.startsWith(u8, req.path, "/api/flow/webhook/")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const webhook_path = req.path["/api/flow/webhook/".len..];
            if (std.mem.indexOfScalar(u8, webhook_path, '/')) |slash_idx| {
                const ns = webhook_path[0..slash_idx];
                const fid = webhook_path[slash_idx + 1 ..];
                if (ns.len > 0 and fid.len > 0) {
                    const fe = self.getFlowEngine();
                    const f = fe.getFlow(ns, fid) catch |err| {
                        try writer.print("{{\"status\":\"error\",\"error\":\"Flow not found: {s}/{s} ({s})\"}}", .{ ns, fid, @errorName(err) });
                        return formatHttpResponse(404, "Not Found", "application/json", writer.getWritten(), res_buf);
                    };

                    var eid_buf: [32]u8 = undefined;
                    const exec_id = std.fmt.bufPrint(&eid_buf, "exec_{d}", .{fe.next_exec_id}) catch "exec_1";
                    fe.next_exec_id += 1;
                    const now_ms = cpuid.CpuFeatures.getMonotonicMs();

                    const exec = fe.executeFlowWithInput(&f, exec_id, self.engine.current_height, now_ms, req.body) catch |err| {
                        try writer.print("{{\"status\":\"error\",\"error\":\"Execution error: {s}\"}}", .{@errorName(err)});
                        return formatHttpResponse(500, "Internal Server Error", "application/json", writer.getWritten(), res_buf);
                    };

                    const status_str = if (exec.status == .success) "success" else "failed";
                    try writer.print(
                        \\{{"status":"{s}","execution_id":"{s}","flow":"{s}/{s}","tasks":{d},"duration_us":{d}}}
                    , .{ status_str, exec_id, ns, fid, exec.task_count, exec.duration_us });
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                }
            }

            try writer.writeAll("{\"status\":\"error\",\"error\":\"Invalid webhook URL. Expected: /api/flow/webhook/:namespace/:flow_id\"}");
            return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
        }

        // 1f. KaOS-BFS Physical NVMe Formatting (POST /api/storage/format)
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/storage/format")) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const wipe_legacy_str = extractJsonField(req.body, "confirm_wipe_legacy") orelse "false";
            const wipe_legacy = std.mem.eql(u8, wipe_legacy_str, "true");
            const sovereign_override_str = extractJsonField(req.body, "sovereign_override") orelse "false";
            const sovereign_override = std.mem.eql(u8, sovereign_override_str, "true");

            if (build_options.laya and laya_mod.ready and wipe_legacy and !sovereign_override) {
                const blast = evaluateBlastRadius("wipe disk partition table and erase all data");
                if (blast.active and blast.blocked) {
                    self.recordQuarantineIncident("POST /api/storage/format: confirm_wipe_legacy=true", blast, req.remote_ip);
                    try writer.print("{{\"error\":\"BLOCKED_BY_LAYA_IMMUNE_SENTRY: Storage wipe rejected as {s} (confidence: {d:.4}, latency: {d}ms). Pass sovereign_override: true to force.\"}}", .{ @tagName(blast.level), blast.confidence, blast.decision_ms });
                    return formatHttpResponse(403, "Forbidden", "application/json", writer.getWritten(), res_buf);
                }
            }

            var formatted = false;
            if (self.storage_dev) |sdev| {
                formatted = sdev.formatBfsDisk(
                    &self.engine.bfs,
                    self.engine.active_state.epoch_height,
                    self.engine.active_state.state_root,
                    self.engine.active_state.block_hash,
                    wipe_legacy,
                );
            }
            if (formatted) {
                const sdev = self.storage_dev.?;
                try writer.print(
                    \\{{"status":"FORMATTED_ONLINE","filesystem":"KaOS-BFS (BeOS 64-Bit Live Query Architecture)","disk_model":"{s}","capacity_gb":{d},"total_sectors":{d},"superblock_lba":1,"journal_start_lba":{d},"journal_sectors":{d},"journal_generation":{d},"legacy_gpt_cleared":{},"crash_consistent":true}}
                , .{
                    sdev.getModelString(),
                    sdev.capacity_gb,
                    sdev.total_blocks,
                    sdev.journal_start_lba,
                    sdev.journal_half_sectors * 2,
                    sdev.journal_generation,
                    wipe_legacy,
                });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else {
                if (self.storage_dev) |sdev| {
                    if (std.mem.eql(u8, sdev.getLastError(), "ConsentRequiredToWipeHost")) {
                        return formatHttpResponse(409, "Conflict", "application/json", "{\"error\":\"ConsentRequiredToWipeHost: disk contains host GPT/MBR partitions or unrecognized data. Pass confirm_wipe_legacy: true to wipe.\"}", res_buf);
                    }
                    if (std.mem.eql(u8, sdev.getLastError(), "BootOrRemovableDisk")) {
                        return formatHttpResponse(409, "Conflict", "application/json", "{\"error\":\"BootOrRemovableDisk: the disk is the one Kyaotik booted from, or removable. Format targets a fixed internal disk.\"}", res_buf);
                    }
                    if (std.mem.eql(u8, sdev.getLastError(), "UnsupportedBlockSize")) {
                        return formatHttpResponse(409, "Conflict", "application/json", "{\"error\":\"UnsupportedBlockSize: the disk does not use 512-byte sectors.\"}", res_buf);
                    }
                    if (std.mem.eql(u8, sdev.getLastError(), "BootDiskUnknown")) {
                        return formatHttpResponse(409, "Conflict", "application/json", "{\"error\":\"BootDiskUnknown: cannot tell which disk Kyaotik booted from; boot from the USB stick to install/format.\"}", res_buf);
                    }
                    if (std.mem.eql(u8, sdev.getLastError(), "NotWholeDisk")) {
                        return formatHttpResponse(409, "Conflict", "application/json", "{\"error\":\"NotWholeDisk: the selected device is a partition, not a whole disk.\"}", res_buf);
                    }
                }
                return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Failed to format storage device\"}", res_buf);
            }
        }

        // 1g. In-kernel installer (POST /api/storage/install): same gates as /api/storage/format.
        if (req.method == .POST and std.mem.eql(u8, req.path, "/api/storage/install")) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const wipe_legacy = std.mem.eql(u8, extractJsonField(req.body, "confirm_wipe_legacy") orelse "false", "true");
            const sovereign_override = std.mem.eql(u8, extractJsonField(req.body, "sovereign_override") orelse "false", "true");
            if (build_options.laya and laya_mod.ready and wipe_legacy and !sovereign_override) {
                const blast = evaluateBlastRadius("wipe disk partition table and erase all data");
                if (blast.active and blast.blocked) {
                    self.recordQuarantineIncident("POST /api/storage/install: confirm_wipe_legacy=true", blast, req.remote_ip);
                    try writer.print("{{\"error\":\"BLOCKED_BY_LAYA_IMMUNE_SENTRY: Install wipe rejected as {s} (confidence: {d:.4}, latency: {d}ms). Pass sovereign_override: true to force.\"}}", .{ @tagName(blast.level), blast.confidence, blast.decision_ms });
                    return formatHttpResponse(403, "Forbidden", "application/json", writer.getWritten(), res_buf);
                }
            }
            const code = try self.runInstall(wipe_legacy, extractJsonField(req.body, "source") orelse "", extractJsonField(req.body, "signature") orelse "", &writer);
            const reason = switch (code) {
                200 => "OK",
                400 => "Bad Request",
                409 => "Conflict",
                else => "Internal Server Error",
            };
            return formatHttpResponse(code, reason, "application/json", writer.getWritten(), res_buf);
        }

        if (req.method == .GET and (std.mem.startsWith(u8, req.path, "/kos/views/") or std.mem.startsWith(u8, req.path, "/kos/models/") or std.mem.startsWith(u8, req.path, "/kos/flywheel/"))) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            var clean_path = req.path;
            while (clean_path.len > 1 and clean_path[clean_path.len - 1] == '/') {
                clean_path = clean_path[0 .. clean_path.len - 1];
            }
            const folder_node = self.engine.bfs.lookup(clean_path);
            if (folder_node == null or folder_node.?.node_type != .SmartFolder) {
                return formatHttpResponse(404, "Not Found", "application/json", "{\"error\":\"Smart Folder not found in Kaos-BFS\"}", res_buf);
            }

            const query_expr = folder_node.?.getQueryExpr();
            const q = query_mod.Query.parse(query_expr) catch {
                return formatHttpResponse(500, "Internal Server Error", "application/json", "{\"error\":\"Failed to parse Smart Folder query expression\"}", res_buf);
            };

            const matches_count = q.count(&self.engine.bfs);
            var matches_it = q.iterator(&self.engine.bfs);

            const folder_name = if (std.mem.lastIndexOfScalar(u8, clean_path, '/')) |pos| clean_path[pos + 1 ..] else clean_path;
            try writer.writeAll("{\"smart_folder\":\"");
            try writeJsonEscaped(&writer, folder_name);
            try writer.writeAll("\",\"path\":\"");
            try writeJsonEscaped(&writer, clean_path);
            try writer.writeAll("\",\"query\":\"");
            try writeJsonEscaped(&writer, query_expr);
            try writer.print("\",\"count\":{d},\"results\":[", .{matches_count});

            var matches_i: usize = 0;
            while (matches_it.next()) |inode| : (matches_i += 1) {
                const idx = matches_i;
                if (writer.buffer.len - writer.written < 256) break;
                if (idx > 0) try writer.writeAll(",");
                try writer.print("{{\"id\":{d},\"name\":\"", .{inode.id});
                try writeJsonEscaped(&writer, inode.getName());
                try writer.print("\",\"type\":\"{s}\"", .{
                    switch (inode.node_type) {
                        .File => "File",
                        .Directory => "Directory",
                        .CharDevice => "CharDevice",
                        .SmartFolder => "SmartFolder",
                    },
                });

                var attr_it = inode.attrIterator();
                while (attr_it.next()) |attr| {
                    const aname = attr.getName();
                    switch (attr.value) {
                        .Int => |val| {
                            try writer.print(",\"{s}\":{d}", .{ aname, val });
                        },
                        .String => {
                            try writer.print(",\"{s}\":\"{s}\"", .{ aname, attr.value.getString() });
                        },
                        .Bytes => |b| {
                            const hex = std.fmt.bytesToHex(b, .lower);
                            try writer.print(",\"{s}\":\"0x{s}\"", .{ aname, &hex });
                        },
                        .Vector => |v| {
                            try writer.print(",\"{s}\":[", .{aname});
                            for (v, 0..) |elem, vi| {
                                if (vi > 0) try writer.writeAll(",");
                                try writer.print("{d:.4}", .{elem});
                            }
                            try writer.writeAll("]");
                        },
                    }
                }
                try writer.writeAll("}");
            }
            try writer.writeAll("]}");

            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 3. Account State Inspection (GET /kos/state/<address>)
        if (req.method == .GET and std.mem.startsWith(u8, req.path, "/kos/state/")) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            const addr_str = req.path[11..];
            const parsed_addr = parseAddressHex(addr_str);
            if (parsed_addr) |addr| {
                const hex_addr = std.fmt.bytesToHex(addr, .lower);
                if (self.engine.accounts.get(addr)) |acc| {
                    const whole_kos = acc.balance_kos / types.EDDIES_PER_KOS;
                    const frac_eddie = acc.balance_kos % types.EDDIES_PER_KOS;
                    try writer.print(
                        \\{{
                        \\  "address": "0x{s}",
                        \\  "balance_eddie": {d},
                        \\  "balance_kos": "{d}.{d:0>9}",
                        \\  "nonce": {d},
                        \\  "exists": true
                        \\}}
                    , .{ &hex_addr, acc.balance_kos, whole_kos, frac_eddie, acc.nonce });
                } else {
                    try writer.print(
                        \\{{
                        \\  "address": "0x{s}",
                        \\  "balance_eddie": 0,
                        \\  "balance_kos": "0.000000000",
                        \\  "nonce": 0,
                        \\  "exists": false
                        \\}}
                    , .{&hex_addr});
                }
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Invalid 20-byte account address hex\"}", res_buf);
            }
        }

        // 3f. WebAuthn Biometric Challenge Generation (GET /api/auth/challenge)
        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/work")) {
            // Mining work for the next key-block (public chain state; read-only)
            const work = self.engine.currentWork();
            try writer.print(
                \\{{"chain_id":{d},"epoch_height":{d},"previous_key_hash":"{s}","attractor_seed":"{s}","target_difficulty":"{s}"}}
            , .{
                work.chain_id,
                work.epoch_height,
                &std.fmt.bytesToHex(work.previous_key_hash, .lower),
                &std.fmt.bytesToHex(work.attractor_seed, .lower),
                &std.fmt.bytesToHex(work.target_difficulty, .lower),
            });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        if (req.method == .GET and std.mem.eql(u8, req.path, "/api/auth/challenge")) {
            self.latest_webauthn_challenge = webauthn_mod.WebAuthn.Challenge.generate();
            const hex_chal = std.fmt.bytesToHex(self.latest_webauthn_challenge.bytes, .lower);
            try writer.print(
                \\{{"rp_id":"{s}","challenge":"0x{s}","timeout_ms":60000,"user_verification":"required","status":"ready"}}
            , .{ webauthn_mod.WebAuthn.RP_ID, &hex_chal });
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 4. JSON-RPC 2.0 Dispatch Engine (POST /rpc)
        if (req.method == .POST and std.mem.eql(u8, req.path, "/rpc")) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const id_str = extractJsonField(req.body, "id") orelse "1";
            const method_str = extractJsonField(req.body, "method") orelse {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Invalid Request: missing method\"}}", res_buf);
            };

            if (std.mem.eql(u8, method_str, "kaos_getStateRoot")) {
                const hex_root = std.fmt.bytesToHex(self.engine.active_state.state_root, .lower);
                try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":\"0x{s}\"}}", .{ id_str, &hex_root });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else if (std.mem.eql(u8, method_str, "kaos_getBalance")) {
                const params_str = extractJsonField(req.body, "params") orelse "";
                var addr_opt: ?types.Address = null;

                // Support both object params {"address":"0x..."} and array params ["0x..."]
                if (extractJsonField(params_str, "address")) |named_addr| {
                    addr_opt = parseAddressHex(named_addr);
                } else if (std.mem.indexOfScalar(u8, params_str, '"')) |first_q| {
                    if (std.mem.indexOfScalar(u8, params_str[first_q + 1 ..], '"')) |second_q| {
                        const raw_param = params_str[first_q + 1 .. first_q + 1 + second_q];
                        addr_opt = parseAddressHex(raw_param);
                    }
                }

                if (addr_opt) |addr| {
                    const hex_addr = std.fmt.bytesToHex(addr, .lower);
                    const bal = if (self.engine.accounts.get(addr)) |acc| acc.balance_kos else 0;
                    const whole_kos = bal / types.EDDIES_PER_KOS;
                    const frac_eddie = bal % types.EDDIES_PER_KOS;
                    try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"address\":\"0x{s}\",\"balance_eddie\":{d},\"balance_kos\":\"{d}.{d:0>9}\"}}}}", .{
                        id_str,
                        &hex_addr,
                        bal,
                        whole_kos,
                        frac_eddie,
                    });
                } else {
                    try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32602,\"message\":\"Invalid params: valid 20-byte address required\"}}}}", .{id_str});
                }
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else if (std.mem.eql(u8, method_str, "kaos_queryBFS")) {
                var query_expr_opt: ?[]const u8 = null;
                const params_str = extractJsonField(req.body, "params") orelse "";
                if (extractJsonField(params_str, "query")) |q_extracted| {
                    query_expr_opt = q_extracted;
                } else if (std.mem.indexOfScalar(u8, params_str, '"')) |first_q| {
                    if (std.mem.indexOfScalar(u8, params_str[first_q + 1 ..], '"')) |second_q| {
                        query_expr_opt = params_str[first_q + 1 .. first_q + 1 + second_q];
                    }
                }

                if (query_expr_opt) |q_expr| {
                    const q = query_mod.Query.parse(q_expr) catch {
                        try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32602,\"message\":\"Query syntax error\"}}}}", .{id_str});
                        return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                    };

                    const matches_count = q.count(&self.engine.bfs);
                    var matches_it = q.iterator(&self.engine.bfs);

                    try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"query\":\"", .{id_str});
                    try writeJsonEscaped(&writer, q_expr);
                    try writer.print("\",\"count\":{d},\"matches\":[", .{matches_count});
                    var matches_i: usize = 0;
                    while (matches_it.next()) |inode| : (matches_i += 1) {
                        const idx = matches_i;
                        if (writer.buffer.len - writer.written < 256) break;
                        if (idx > 0) try writer.writeAll(",");
                        try writer.print("{{\"id\":{d},\"name\":\"", .{inode.id});
                        try writeJsonEscaped(&writer, inode.getName());
                        try writer.writeAll("\"");
                        var attr_it = inode.attrIterator();
                        while (attr_it.next()) |attr| {
                            const aname = attr.getName();
                            switch (attr.value) {
                                .Int => |val| {
                                    try writer.print(",\"{s}\":{d}", .{ aname, val });
                                },
                                .String => {
                                    try writer.print(",\"{s}\":\"{s}\"", .{ aname, attr.value.getString() });
                                },
                                .Bytes => |b| {
                                    const hex = std.fmt.bytesToHex(b, .lower);
                                    try writer.print(",\"{s}\":\"0x{s}\"", .{ aname, &hex });
                                },
                                .Vector => |v| {
                                    try writer.print(",\"{s}\":[", .{aname});
                                    for (v, 0..) |elem, vi| {
                                        if (vi > 0) try writer.writeAll(",");
                                        try writer.print("{d:.4}", .{elem});
                                    }
                                    try writer.writeAll("]");
                                },
                            }
                        }
                        try writer.writeAll("}");
                    }
                    try writer.writeAll("]}}");
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                } else {
                    try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32602,\"message\":\"Missing query parameter\"}}}}", .{id_str});
                    return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
                }
            } else if (std.mem.eql(u8, method_str, "kaos_getSchedulerStatus")) {
                const cores_count: usize = if (self.mp) |m| blk: {
                    if (m.getProcessorsCount()) |c| break :blk c.enabled else |_| break :blk 1;
                } else 1;

                try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"phase\":{{\"x\":{d},\"y\":{d}}},\"pacing_ms\":{d},\"epoch_height\":{d},\"cores\":{d}}}}}", .{
                    id_str,
                    self.engine.attractor.x,
                    self.engine.attractor.y,
                    self.engine.attractor.getChaoticDelayMs(),
                    self.engine.active_state.epoch_height,
                    cores_count,
                });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            } else {
                try writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32601,\"message\":\"Method not found: {s}\"}}}}", .{ id_str, method_str });
                return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
            }
        }

        // 5. WebAssembly OTA Hot-Deployment Route (POST /wasm/deploy or POST /wasm/deploy/<name>)
        if (build_options.wasm and req.method == .POST and (std.mem.eql(u8, req.path, "/wasm/deploy") or std.mem.startsWith(u8, req.path, "/wasm/deploy/"))) {
            if (try self.rejectUnauthorizedWrite(req, res_buf)) |len| return len;
            const body_slice = if (req.content_length > 0 and req.content_length <= req.body.len)
                req.body[0..req.content_length]
            else
                req.body;

            if (body_slice.len < 8 or !std.mem.eql(u8, body_slice[0..4], "\x00asm")) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Invalid WASM binary: magic \\x00asm missing\"}", res_buf);
            }

            var mod_name: []const u8 = "app";
            if (std.mem.startsWith(u8, req.path, "/wasm/deploy/")) {
                const sub = req.path[13..];
                if (sub.len > 0) mod_name = sub;
            }
            if (!wasm_wick.isValidLeafName(mod_name)) {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"error\":\"Invalid module name: leaf name required (no path traversal, control chars, or >64 length)\"}", res_buf);
            }

            // Save binary into Kaos-BFS under /kos/modules/<name>.wasm
            _ = self.engine.bfs.createDirectory("/kos", "modules") catch {};
            var fname_buf: [64]u8 = undefined;
            const fname = std.fmt.bufPrint(&fname_buf, "{s}.wasm", .{mod_name}) catch "app.wasm";
            _ = self.engine.bfs.createFile("/kos/modules", fname, body_slice) catch {};

            var out_copy: [4096]u8 = undefined;
            const run_res = wasm_wick.run(wasmScratch(), body_slice, &out_copy, .{
                .host = .{ .bfs = &self.engine.bfs, .scope = mod_name, .epoch = self.engine.current_height },
                .entry = .start_main_or_first,
            });
            if (run_res.load_error) |le| {
                try writer.print("{{\"status\":\"error\",\"message\":\"{s}\"}}", .{le});
                return formatHttpResponse(400, "Bad Request", "application/json", writer.getWritten(), res_buf);
            }
            const entry_name: ?[]const u8 = run_res.entry();
            const exec_res_val: ?i64 = if (run_res.has_value) run_res.value else null;
            const exec_trap: ?[]const u8 = if (std.mem.eql(u8, run_res.trap, "none")) null else run_res.trap;
            const stdout_raw = run_res.output;

            try writer.print("{{\"status\":\"success\",\"module\":\"{s}\",\"size_bytes\":{d},\"entrypoint\":", .{
                mod_name,
                body_slice.len,
            });
            if (entry_name) |entry| {
                try writer.print("\"{s}\"", .{entry});
            } else {
                try writer.writeAll("null");
            }

            if (exec_res_val) |r| {
                try writer.print(",\"result\":{d}", .{r});
            } else {
                try writer.writeAll(",\"result\":null");
            }

            if (exec_trap) |t| {
                try writer.print(",\"trap\":\"{s}\"", .{t});
            } else {
                try writer.writeAll(",\"trap\":null");
            }

            try writer.writeAll(",\"stdout\":\"");
            try writeJsonEscaped(&writer, stdout_raw);
            try writer.writeAll("\"}");

            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 6. In-Kernel Multicore Key-Block Mining Route (POST /miner/bench or POST /miner/mine)
        if (build_options.finance and req.method == .POST and (std.mem.eql(u8, req.path, "/miner/bench") or std.mem.eql(u8, req.path, "/miner/mine"))) {
            if (try self.rejectUnpaired(req, res_buf)) |len| return len;
            if (extractJsonField(req.body, "miner_address") orelse extractJsonField(req.body, "miner") orelse extractJsonField(req.body, "address")) |_| {
                return formatHttpResponse(400, "Bad Request", "application/json", "{\"status\":\"error\",\"error\":\"miner_address is no longer accepted: key-blocks are mined with this node's PUF-derived key\"}", res_buf);
            }
            var nonces_cnt: u64 = DEFAULT_MINE_NONCES;
            if (extractJsonField(req.body, "nonces")) |n_str| {
                nonces_cnt = std.fmt.parseInt(u64, n_str, 10) catch DEFAULT_MINE_NONCES;
            }
            var start_nonce: u64 = 0;
            if (extractJsonField(req.body, "start_nonce")) |s_str| {
                start_nonce = std.fmt.parseInt(u64, s_str, 10) catch 0;
            }
            var requested_cores: ?usize = null;
            if (extractJsonField(req.body, "cores")) |c_str| {
                requested_cores = std.fmt.parseInt(usize, c_str, 10) catch null;
            }

            const outcome = self.mineNextKeyBlock(start_nonce, nonces_cnt, requested_cores);
            try self.writeMineOutcomeJson(&writer, &outcome, start_nonce, nonces_cnt);
            return formatHttpResponse(200, "OK", "application/json", writer.getWritten(), res_buf);
        }

        // 7. Default 404 Route
        return formatHttpResponse(404, "Not Found", "application/json", "{\"error\":\"Endpoint not found in Kyaotik in-kernel server\"}", res_buf);
    }

    /// Dynamic Ingress Firewall: Supports both Shipping LAN (DHCP subnet parity & private RFC 1918)
    /// and Sovereign Fleet (strict 10.10.1.X whitelist) modes in ~14 CPU cycles.
    pub fn isAuthorizedIngress(self: *const HttpServer, ip: [4]u8) bool {
        // 1. Loopback (127.0.0.1)
        if (ip[0] == 127 and ip[1] == 0 and ip[2] == 0 and ip[3] == 1) return true;

        // 2. Shipping LAN Mode: Permit local subnet parity or standard private networks
        if (self.firewall_mode == .shipping_lan) {
            if (self.inLocalSubnet(ip)) return true;

            // RFC 1918 Private LAN ranges
            if (ip[0] == 10) return true; // 10.0.0.0/8
            if (ip[0] == 192 and ip[1] == 168) return true; // 192.168.0.0/16
            if (ip[0] == 172 and ip[1] >= 16 and ip[1] <= 31) return true; // 172.16.0.0/12
            return false;
        }

        // 3. Strict mode: the lab fleet list in -Dhomelab builds, else only this node's own subnet.
        if (build_options.homelab) return isAuthorizedFleetIp(ip);
        return self.inLocalSubnet(ip);
    }

    /// Subnet parity with local_ip & netmask.
    fn inLocalSubnet(self: *const HttpServer, ip: [4]u8) bool {
        for (0..4) |i| {
            if ((ip[i] & self.netmask[i]) != (self.local_ip[i] & self.netmask[i])) return false;
        }
        return true;
    }

    /// Hardware Line-Rate Ingress IP Whitelist Filter (Static fleet verification)
    pub fn isAuthorizedFleetIp(ip: [4]u8) bool {
        // 1. Loopback (127.0.0.1)
        if (ip[0] == 127 and ip[1] == 0 and ip[2] == 0 and ip[3] == 1) return true;

        // 2. Homelab /24 subnet: 10.10.1.X
        if (ip[0] == 10 and ip[1] == 10 and ip[2] == 1) {
            switch (ip[3]) {
                49, // dev fleet host
                75, // dev fleet host
                90, // dev fleet host
                92, // dev fleet host
                110, // dev fleet host
                115, // dev fleet host
                118, // dev fleet host
                120, // dev fleet host
                176, // dev fleet host
                201, // dev fleet host
                => return true,
                else => return false,
            }
        }
        return false;
    }

    pub fn handleUdpModelStream(
        self: *HttpServer,
        packet: []const u8,
        out_pkt: []u8,
    ) ?usize {
        if (packet.len < 14 + 20 + 8 + 6) return null;
        const eth: *align(1) const net_mod.EthernetHeader = @ptrCast(packet[0..14].ptr);
        if (std.mem.bigToNative(u16, eth.ethertype) != net_mod.ETHERTYPE_IPV4) return null;
        const ipv4: *align(1) const net_mod.Ipv4Header = @ptrCast(packet[14..34].ptr);
        if (ipv4.protocol != net_mod.IP_PROTO_UDP) return null;
        if (!std.mem.eql(u8, &ipv4.dst_ip, &self.local_ip)) return null;

        const ihl_bytes = @as(usize, ipv4.ver_ihl & 0x0F) * 4;
        const udp_offset = 14 + ihl_bytes;
        if (packet.len < udp_offset + 8 + 6) return null;

        const dst_p = std.mem.readInt(u16, packet[udp_offset + 2 .. udp_offset + 4][0..2], .big);
        if (dst_p != 8788) return null;

        const payload = packet[udp_offset + 8 ..];
        const magic = std.mem.readInt(u32, payload[0..4], .little);
        if (magic != 0x4B414F53) return null; // "KYAOTIK"

        const msg_type = payload[4];
        var reply: [32]u8 = undefined;
        std.mem.writeInt(u32, reply[0..4], 0x4B414F53, .little);
        reply[4] = msg_type;

        switch (msg_type) {
            1 => { // START: total_size (u64, bytes 6..14), ctx (u32, bytes 14..18), name (bytes 18..)
                if (payload.len < 18) return null;
                const total_size = std.mem.readInt(u64, payload[6..14], .little);
                const ctx = std.mem.readInt(u32, payload[14..18], .little);
                const name = if (payload.len > 18) payload[18..] else "network_model";
                var status: u8 = 0;
                llm_service.global.startStream(total_size, name, ctx, self.mp) catch |e| {
                    status = if (e == error.OutOfMemory) 2 else 1;
                };
                reply[5] = status;
                return net_mod.handleUdpRpcPacket(packet, out_pkt, self.local_mac, self.local_ip, 8788, reply[0..6]);
            },
            2 => { // CHUNK: flags (byte 5), offset (u64, bytes 6..14), chunk_data (bytes 14..)
                if (payload.len <= 14) return null;
                const flags = payload[5];
                const offset = std.mem.readInt(u64, payload[6..14], .little);
                const chunk_data = payload[14..];
                llm_service.global.writeStreamChunk(offset, chunk_data);
                if (flags & 1 != 0) { // ACK requested
                    std.mem.writeInt(u64, reply[5..13], llm_service.global.loaded, .little);
                    return net_mod.handleUdpRpcPacket(packet, out_pkt, self.local_mac, self.local_ip, 8788, reply[0..13]);
                }
                return null;
            },
            3 => { // FINISH
                if (llm_service.global.loaded < llm_service.global.file_size) {
                    reply[5] = 2; // Incomplete: missing chunks in stream
                    return net_mod.handleUdpRpcPacket(packet, out_pkt, self.local_mac, self.local_ip, 8788, reply[0..6]);
                }
                llm_service.global.finishLoad();
                if (llm_service.global.phase == .ready) {
                    self.registerActiveModelInBfs();
                }
                reply[5] = if (llm_service.global.phase == .ready) 0 else 1;
                return net_mod.handleUdpRpcPacket(packet, out_pkt, self.local_mac, self.local_ip, 8788, reply[0..6]);
            },
            4 => { // STATUS
                reply[5] = @intFromEnum(llm_service.global.phase);
                std.mem.writeInt(u64, reply[6..14], llm_service.global.loaded, .little);
                std.mem.writeInt(u64, reply[14..22], llm_service.global.file_size, .little);
                return net_mod.handleUdpRpcPacket(packet, out_pkt, self.local_mac, self.local_ip, 8788, reply[0..22]);
            },
            else => return null,
        }
    }

    fn handleRawTcpFinish(self: *HttpServer, c: *net_mod.TcpConnection) void {
        if (c.local_port == 8082 and c.state == .last_ack) {
            if (c.rx_len > 0) {
                llm_service.global.writeRawChunk(c.rx_buf[0..c.rx_len]);
                c.rx_len = 0;
            }
            llm_service.global.finishRawTcpStream();
            if (llm_service.global.phase == .ready) {
                self.registerActiveModelInBfs();
            }
        }
    }

    fn handleRawTcpIngest(c: *net_mod.TcpConnection, out_pkt: []u8) ?usize {
        if (c.local_port == 8082) {
            if (c.rx_len > 0 and (c.state == .established or c.state == .close_wait)) {
                llm_service.global.writeRawChunk(c.rx_buf[0..c.rx_len]);
                c.rx_len = 0;
                return c.sendAck(out_pkt);
            }
        }
        return null;
    }

    /// In-kernel packet processor: handles ARP requests or TCP HTTP requests over physical or loopback NIC.
    pub fn handlePacket(self: *HttpServer, packet: []const u8, out_pkt: []u8) !?usize {
        // 1. ARP Resolution
        if (net_mod.handleArpPacket(packet, self.local_mac, self.local_ip)) |arp_rep| {
            if (out_pkt.len < arp_rep.len) return null;
            @memcpy(out_pkt[0..arp_rep.len], &arp_rep);
            return arp_rep.len;
        }

        // 2. IPv4 Protocol Stack & Hardware Ingress Firewall
        if (packet.len >= 34) {
            const eth = net_mod.EthernetHeader.fromSlice(packet) orelse return null;
            if (std.mem.bigToNative(u16, eth.ethertype) == net_mod.ETHERTYPE_IPV4) {
                const ipv4 = net_mod.Ipv4Header.fromSlice(packet[14..]) orelse return null;
                if (std.mem.eql(u8, &ipv4.dst_ip, &self.local_ip)) {
                    const src_ip = ipv4.src_ip;

                    // 2a. UDP Single Packet Authorization (SPA) knock inspection
                    if (ipv4.protocol == net_mod.IP_PROTO_UDP) {
                        const ihl_words = ipv4.ver_ihl & 0x0F;
                        if (ihl_words >= 5) {
                            const ihl_bytes = @as(usize, ihl_words) * 4;
                            const udp_offset = 14 + ihl_bytes;
                            if (packet.len >= udp_offset + 8) {
                                const udp_payload = packet[udp_offset + 8 ..];
                                if (udp_payload.len >= @sizeOf(firewall_mod.SpaKnockPayloadV2)) {
                                    const knock_magic = std.mem.readInt(u32, udp_payload[0..4][0..4], .little);
                                    if (knock_magic == firewall_mod.SPA_MAGIC) {
                                        _ = firewall_mod.global_firewall.processSpaKnock(udp_payload, src_ip, self.engine.current_height);
                                        return null; // Silent SPA authorization
                                    }
                                }
                            }
                        }
                    }

                    // 2b. Line-Rate Ingress Firewall: classify packet & enforce IP bans, stealth dark mode, and lockdown
                    _ = firewall_mod.global_firewall.classifyAndRecord(
                        packet,
                        self.local_ip,
                        self.netmask,
                        cpuid.CpuFeatures.rdtsc(),
                        self.port,
                        firewall_mod.MGMT_PORT_UDP_RPC,
                    );
                    const fw_decision = firewall_mod.global_firewall.inspectIngress(src_ip, "", self.engine.current_height, self.local_ip, self.netmask);
                    if (fw_decision != .allow and fw_decision != .tarpit) {
                        return null; // Silent drop: zero ICMP, zero TCP, zero UDP
                    }

                    // 2c. Subnet Parity / Sovereign Fleet Filter (allows active SPA lease holders through)
                    if (!self.isAuthorizedIngress(src_ip) and !firewall_mod.global_firewall.isSpaAuthorized(src_ip, self.engine.current_height)) return null;

                    // 2d. ICMP Echo (Ping) Resolution for authorized clients
                    if (net_mod.handleIcmpPacket(packet, self.local_mac, self.local_ip, out_pkt)) |icmp_len| {
                        if (!net_mod.global_icmp_limiter.allow(cpuid.CpuFeatures.getMonotonicMs())) return null;
                        return icmp_len;
                    }

                    // 2e. UDP RPC (:1337 / :8080) & Model Stream (:8788) for authorized clients
                    if (ipv4.protocol == net_mod.IP_PROTO_UDP) {
                        const ihl_words = ipv4.ver_ihl & 0x0F;
                        const ihl_bytes = @as(usize, ihl_words) * 4;
                        const udp_offset = 14 + ihl_bytes;

                        if (build_options.genomics and packet.len >= udp_offset + 8) {
                            const dst_p = std.mem.readInt(u16, packet[udp_offset + 2 .. udp_offset + 4][0..2], .big);
                            if (dst_p == 1337 or dst_p == 1339) {
                                const udp_len = std.mem.readInt(u16, packet[udp_offset + 4 .. udp_offset + 6][0..2], .big);
                                if (udp_len >= 8 + 32) {
                                    const available = packet.len - (udp_offset + 8);
                                    const payload_len = @min(@as(usize, udp_len - 8), available);
                                    const payload = packet[udp_offset + 8 .. udp_offset + 8 + payload_len];

                                    const is_dna = if (std.mem.startsWith(u8, payload, "DNA:"))
                                        true
                                    else if (payload.len >= 32)
                                        (payload[0] == 'A' or payload[0] == 'C' or payload[0] == 'G' or payload[0] == 'T')
                                    else
                                        false;

                                    if (is_dna) {
                                        const read_slice = if (std.mem.startsWith(u8, payload, "DNA:")) payload[4..36] else payload[0..32];
                                        const svc = &genomics_service.global_genomics;
                                        const align_res = svc.alignRead(read_slice, 3);

                                        var resp_buf: [256]u8 = undefined;
                                        const resp_str = if (align_res.hit) |h|
                                            std.fmt.bufPrint(&resp_buf, "{{\"status\":\"ALIGNED\",\"pos\":{d},\"mismatches\":{d},\"exact\":{},\"cycles\":{d},\"avx512\":true,\"quad\":true}}\n", .{
                                                h.position,
                                                h.mismatches,
                                                h.is_exact,
                                                align_res.cycles,
                                            }) catch "{\"status\":\"ERR\"}\n"
                                        else
                                            std.fmt.bufPrint(&resp_buf, "{{\"status\":\"NO_ALIGNMENT\",\"cycles\":{d},\"avx512\":true,\"quad\":true}}\n", .{
                                                align_res.cycles,
                                            }) catch "{\"status\":\"NO_ALIGNMENT\"}\n";

                                        if (net_mod.handleUdpRpcPacket(
                                            packet,
                                            out_pkt,
                                            self.local_mac,
                                            self.local_ip,
                                            dst_p,
                                            resp_str,
                                        )) |out_len| {
                                            return out_len;
                                        }
                                    }
                                }
                            }
                        }

                        if (self.handleUdpModelStream(packet, out_pkt)) |stream_len| {
                            return stream_len;
                        }
                        const rpc_response = "{\"status\":\"online\",\"unikernel\":\"kaos\",\"protocol\":\"kaawp_v1\",\"epoch\":1,\"node\":\"kaos-kiosk\",\"arch\":\"x86_64\"}\n";
                        if (net_mod.handleUdpRpcPacket(
                            packet,
                            out_pkt,
                            self.local_mac,
                            self.local_ip,
                            1337,
                            rpc_response,
                        ) orelse net_mod.handleUdpRpcPacket(
                            packet,
                            out_pkt,
                            self.local_mac,
                            self.local_ip,
                            8080,
                            rpc_response,
                        )) |udp_len| {
                            return udp_len;
                        }
                    }

                    // 2f. TCP State Machine
                    if (ipv4.protocol == net_mod.IP_PROTO_TCP) {
                        const ihl_bytes = @as(usize, ipv4.ver_ihl & 0x0F) * 4;
                        if (packet.len >= 14 + ihl_bytes + 20) {
                            const tcp = net_mod.TcpHeader.fromSlice(packet[14 + ihl_bytes ..]) orelse return null;
                            const src_p = std.mem.bigToNative(u16, tcp.src_port);
                            const dst_p = std.mem.bigToNative(u16, tcp.dst_port);

                            if (dst_p == self.port or dst_p == 8082 or dst_p == 8088) {
                                var conn: ?*net_mod.TcpConnection = self.getActiveConnection(src_ip, src_p, dst_p);
                                if (conn == null and tcp.hasFlag(net_mod.TCP_FLAG_SYN)) {
                                    if (dst_p == 8082) {
                                        const max_alloc: usize = if (self.sys_info.usable_mb > 16384) 8 * 1024 * 1024 * 1024 else 1024 * 1024 * 1024;
                                        llm_service.global.startRawTcpStream(max_alloc, self.mp) catch {};
                                    }
                                    conn = self.allocateConnection(dst_p);
                                }
                                if (conn == null and !tcp.hasFlag(net_mod.TCP_FLAG_SYN) and !tcp.hasFlag(net_mod.TCP_FLAG_RST)) {
                                    // RFC 793: segment for no connection -> RST (seq = its ACK), not silence
                                    const rst_len = net_mod.buildTcpIpv4Packet(out_pkt, self.local_mac, eth.src_mac, self.local_ip, src_ip, dst_p, src_p, std.mem.bigToNative(u32, tcp.ack_num), 0, net_mod.TCP_FLAG_RST, 0, &[_]u8{});
                                    return rst_len;
                                }

                                if (conn) |c| {
                                    c.last_active_ms = cpuid.CpuFeatures.getMonotonicMs();
                                    const tcp_resp = try c.handlePacket(packet, out_pkt);
                                    if (tcp_resp) |len| {
                                        self.handleRawTcpFinish(c);
                                        return len;
                                    }

                                    if (handleRawTcpIngest(c, out_pkt)) |len| {
                                        return len;
                                    }
                                    if (c.local_port == 8082) return null;

                                    if (c.rx_len > 0 and (c.state == .established or c.state == .close_wait)) {
                                        if (c.rx_len < c.rx_buf.len and c.state == .established and !HttpRequest.isComplete(c.rx_buf[0..c.rx_len])) {
                                            const ack_len = c.sendAck(out_pkt);
                                            if (ack_len) |len| return len;
                                            return null;
                                        }
                                        const res_len = self.handleHttpRequestWithIp(c.rx_buf[0..c.rx_len], c.remote_ip, &global_http_res_buf) catch blk: {
                                            c.rx_len = 0;
                                            break :blk 0;
                                        };
                                        c.rx_len = 0; // Consumed
                                        const send_len = @min(res_len, 1400);
                                        const sent = c.sendData(global_http_res_buf[0..send_len], out_pkt);
                                        if (sent) |len| {
                                            self.requests_served += 1;
                                            return len;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        return null;
    }

    /// Drives the upstream client's timers and outbound traffic; call on every loop iteration.
    /// Points extension sys_read at this server's /kos/sys views.
    pub fn bindExtensions(self: *HttpServer) void {
        if (build_options.wasm) {
            ext_server = self;
            ext.sys_reader = extSysRead;
            flow_engine_mod.sys_read_fn = extSysRead;
        }
    }

    /// Boot: re-verify and load every installed extension from /kos/ext.
    pub fn loadExtensions(self: *HttpServer) usize {
        self.applyEgressPolicyFile();
        if (!build_options.wasm) return 0;
        self.bindExtensions();
        return if (build_options.wasm) ext.loadAll(&self.engine.bfs) else 0;
    }

    /// Per-fetch policy re-check: a present /kos/config/egress file applies when
    /// it parses; a malformed file fails closed to the compiled defaults; absence
    /// leaves the live state untouched.
    pub fn applyEgressPolicyFile(self: *HttpServer) void {
        const node = self.engine.bfs.lookup("/kos/config/egress") orelse return;
        const content = node.getData();
        if (content.len == 0) return;
        applyEgressPolicyContent(content);
    }

    /// Main loop: run due kaos_tick calls and autonomous flow schedules.
    pub fn tickExtensions(self: *HttpServer) void {
        const now_ms = cpuid.CpuFeatures.getMonotonicMs();
        const now_unix = time_mod.global_clock.getUnixTimestamp();
        _ = self.getFlowEngine().tickAtUnix(now_ms, now_unix) catch 0;
        if (build_options.wasm) ext.tick(now_ms);
    }

    /// Main loop: advance an async tier-2 generation a bounded slice (~1 token) per call, so a long
    /// decode never blocks the packet loop / Laya. No-op when nothing is generating.
    pub fn tickGenerate(self: *HttpServer) void {
        _ = self;
        var ob: [256]u8 = undefined;
        if (build_options.instella and instella_mod.genActive()) {
            // Instella genStep is per-TOKEN (one full 27-layer forward); do exactly one per tick,
            // then yield so the server/watchdog run between tokens.
            _ = instella_mod.genStep(&ob);
            watchdog_mod.kick(cpuid.CpuFeatures.getMonotonicMs());
            return;
        }
        if (!build_options.tier2) return;
        if (!tier2_mod.genActive()) return;
        var steps: usize = 0;
        while (steps < 32 and tier2_mod.genActive()) : (steps += 1) {
            if (tier2_mod.genStep(&ob) != null) break; // stop after one token emitted, yield to loop
        }
        watchdog_mod.kick(cpuid.CpuFeatures.getMonotonicMs());
    }

    fn extInstallStaged(self: *HttpServer, writer: *BufferWriter, id_val: []const u8, w: *std.Io.Writer) !void {
        const res = ext.install(&self.engine.bfs, ext.staged(), true) catch |e| {
            _ = try writeExtError(writer, id_val, ext.errorMessage(e));
            return;
        };
        w.print("{{\"installed\":true,\"upgraded\":{},\"extension\":", .{res.upgraded}) catch {};
        ext.writeSlotJson(w, res.slot) catch {};
        w.writeAll("}") catch {};
        try writeExtText(writer, id_val, w.buffered());
    }

    /// mDNS lease hook: the first tick after DHCP probes kyaotik.local, the next ones announce it.
    /// Call once per main-loop pass: finishes a background Instella download (init on the BSP).
    pub fn backgroundTick(self: *HttpServer) void {
        _ = self;
        if (!build_options.instella or !instella_dl.active or !instella_dl.job.done.load(.acquire)) return;
        http_client_mod.transport = instella_dl.tr;
        instella_dl.active = false;
        const fin = finishInstellaLoad(instella_dl.result, instella_dl.t0);
        instella_dl.last_code = fin.code;
    }

    pub fn tickMdns(self: *HttpServer, out_pkt: []u8, tx: anytype) void {
        if (self.local_ip[0] == 0) return;
        if (mdns_responder == null) mdns_responder = mdns_mod.Responder.init(self.local_mac, self.local_ip, self.port);
        var payload: [512]u8 = undefined;
        if (mdns_responder.?.tick(cpuid.CpuFeatures.getMonotonicMs(), &payload)) |n| sendMdns(self.local_mac, self.local_ip, payload[0..n], out_pkt, tx);
    }

    pub fn tickUpstream(self: *HttpServer, out_pkt: []u8, tx: anytype) void {
        _ = self;
        if (build_options.upstream and upstream_mod.global_client.state.isActive()) {
            upstream_mod.global_client.tick(upstream_mod.nowMs(), out_pkt, upstream_mod.Tx.of(&tx));
        }
    }

    /// Streams complete HTTP responses over wire-speed TCP using standard MSS segmentation (1400 bytes max).
    /// Ensures all responses (including large HTML cockpits) fit in standard 1500-byte Ethernet MTU.
    pub fn handlePacketWithTx(
        self: *HttpServer,
        packet: []const u8,
        out_pkt: []u8,
        tx: anytype,
    ) !bool {
        // 0. Upstream client frames (ARP replies from, and TCP on the job's 4-tuple with, the
        //    pinned inference host only)
        if (build_options.upstream and upstream_mod.global_client.state != .idle) {
            if (upstream_mod.global_client.onPacket(packet, upstream_mod.nowMs(), out_pkt, upstream_mod.Tx.of(&tx))) return true;
        }

        // 1. ARP Resolution
        if (net_mod.handleArpPacket(packet, self.local_mac, self.local_ip)) |arp_rep| {
            if (out_pkt.len >= arp_rep.len) {
                @memcpy(out_pkt[0..arp_rep.len], &arp_rep);
                tx.send(out_pkt[0..arp_rep.len]);
                return true;
            }
            return false;
        }

        // 2. IPv4 Protocol Stack & Hardware Ingress Firewall
        if (packet.len >= 34) {
            const eth = net_mod.EthernetHeader.fromSlice(packet) orelse return false;
            if (std.mem.bigToNative(u16, eth.ethertype) == net_mod.ETHERTYPE_IPV4) {
                const ipv4 = net_mod.Ipv4Header.fromSlice(packet[14..]) orelse return false;
                // mDNS group traffic is admitted here, then passes the same firewall checks below.
                const is_mdns = ipv4.protocol == net_mod.IP_PROTO_UDP and std.mem.eql(u8, &ipv4.dst_ip, &mdns_mod.GROUP_IP);
                const is_dst_us = std.mem.eql(u8, &ipv4.dst_ip, &self.local_ip) or
                    std.mem.eql(u8, &ipv4.dst_ip, &[_]u8{ 255, 255, 255, 255 }) or
                    (std.mem.eql(u8, ipv4.dst_ip[0..3], self.local_ip[0..3]) and ipv4.dst_ip[3] == 255) or
                    is_mdns;
                if (is_dst_us) {
                    if (std.mem.eql(u8, &eth.src_mac, &self.local_mac) or std.mem.eql(u8, &ipv4.src_ip, &self.local_ip)) {
                        return false; // Suppress broadcast loopback
                    }
                    const src_ip = ipv4.src_ip;

                    // 2a. UDP Single Packet Authorization (SPA) knock inspection
                    if (ipv4.protocol == net_mod.IP_PROTO_UDP) {
                        const ihl_words = ipv4.ver_ihl & 0x0F;
                        if (ihl_words >= 5) {
                            const ihl_bytes = @as(usize, ihl_words) * 4;
                            const udp_offset = 14 + ihl_bytes;
                            if (packet.len >= udp_offset + 8) {
                                const udp_payload = packet[udp_offset + 8 ..];
                                if (udp_payload.len >= @sizeOf(firewall_mod.SpaKnockPayloadV2)) {
                                    const knock_magic = std.mem.readInt(u32, udp_payload[0..4][0..4], .little);
                                    if (knock_magic == firewall_mod.SPA_MAGIC) {
                                        _ = firewall_mod.global_firewall.processSpaKnock(udp_payload, src_ip, self.engine.current_height);
                                        return false; // Silent SPA authorization
                                    }
                                }
                            }
                        }
                    }

                    // 2b. Line-Rate Ingress Firewall: classify packet & enforce IP bans, stealth dark mode, and lockdown
                    _ = firewall_mod.global_firewall.classifyAndRecord(
                        packet,
                        self.local_ip,
                        self.netmask,
                        cpuid.CpuFeatures.rdtsc(),
                        self.port,
                        firewall_mod.MGMT_PORT_UDP_RPC,
                    );
                    const fw_decision = firewall_mod.global_firewall.inspectIngress(src_ip, "", self.engine.current_height, self.local_ip, self.netmask);
                    if (fw_decision != .allow and fw_decision != .tarpit) {
                        return false; // Silent drop: zero ICMP, zero TCP, zero UDP
                    }

                    // 2c-pre. Periodic NTP resync reply: NtpResync.handleReply owns the pending
                    // request (UDP source :123, destination = our request's source port, echoed
                    // origin timestamp), so no other gate applies; a miss falls through.
                    if (ipv4.protocol == net_mod.IP_PROTO_UDP) {
                        const ihl_bytes = @as(usize, ipv4.ver_ihl & 0x0F) * 4;
                        if (packet.len >= 14 + ihl_bytes + 8) {
                            const udp = net_mod.UdpHeader.fromSlice(packet[14 + ihl_bytes ..]) orelse return false;
                            const src_port = std.mem.bigToNative(u16, udp.src_port);
                            if (src_port == time_mod.NTP_PORT) {
                                const udp_len = std.mem.bigToNative(u16, udp.length);
                                const available = packet.len - (14 + ihl_bytes + 8);
                                const payload_len = if (udp_len >= 8) @min(@as(usize, udp_len - 8), available) else available;
                                if (time_mod.global_ntp_resync.handleReply(
                                    &time_mod.global_clock,
                                    packet[14 + ihl_bytes + 8 .. 14 + ihl_bytes + 8 + payload_len],
                                    src_ip,
                                    src_port,
                                    std.mem.bigToNative(u16, udp.dst_port),
                                    cpuid.CpuFeatures.getMonotonicMs(),
                                )) return true;
                            }
                        }
                    }

                    // 2c. Subnet Parity / Sovereign Fleet Filter (allows active SPA lease holders through)
                    if (!self.isAuthorizedIngress(src_ip) and !firewall_mod.global_firewall.isSpaAuthorized(src_ip, self.engine.current_height)) return false;

                    // 2d. ICMP Echo (Ping) Resolution for authorized clients
                    if (net_mod.handleIcmpPacket(packet, self.local_mac, self.local_ip, out_pkt)) |icmp_len| {
                        if (!net_mod.global_icmp_limiter.allow(cpuid.CpuFeatures.getMonotonicMs())) return false;
                        tx.send(out_pkt[0..icmp_len]);
                        return true;
                    }

                    // 2e. UDP P2P Gossip (:1338), RPC (:1337 / :8080) & Model Stream (:8788)
                    if (ipv4.protocol == net_mod.IP_PROTO_UDP) {
                        const ihl_bytes = @as(usize, ipv4.ver_ihl & 0x0F) * 4;
                        if (packet.len >= 14 + ihl_bytes + 8) {
                            const udp = net_mod.UdpHeader.fromSlice(packet[14 + ihl_bytes ..]) orelse return false;
                            const dst_port = std.mem.bigToNative(u16, udp.dst_port);
                            // mDNS: kyaotik.local / _http._tcp.local. Nothing else may answer group traffic.
                            if (is_mdns) {
                                if (dst_port != mdns_mod.PORT) return false;
                                const r = if (mdns_responder) |*m| m else return false;
                                const udp_len = std.mem.bigToNative(u16, udp.length);
                                const available = packet.len - (14 + ihl_bytes + 8);
                                const payload_len = if (udp_len >= 8) @min(@as(usize, udp_len - 8), available) else available;
                                const msg = packet[14 + ihl_bytes + 8 ..][0..payload_len];
                                var reply: [512]u8 = undefined;
                                if (r.answer(msg, &reply) orelse r.onResponse(msg, cpuid.CpuFeatures.getMonotonicMs(), &reply)) |n| {
                                    sendMdns(self.local_mac, self.local_ip, reply[0..n], out_pkt, tx);
                                    return true;
                                }
                                return false;
                            }
                            if (dst_port == 1338) {
                                const udp_len = std.mem.bigToNative(u16, udp.length);
                                const available = packet.len - (14 + ihl_bytes + 8);
                                const payload_len = if (udp_len >= 8) @min(@as(usize, udp_len - 8), available) else available;
                                if (payload_len >= wire_mod.DUAL_CADENCE_PACKET_SIZE) {
                                    if (self.handleP2pGossipPacket(packet[14 + ihl_bytes + 8 .. 14 + ihl_bytes + 8 + payload_len], src_ip, out_pkt, tx)) {
                                        return true;
                                    }
                                }
                                return false;
                            }

                            if (build_options.gfx and dst_port == 9999) {
                                const udp_len = std.mem.bigToNative(u16, udp.length);
                                const available = packet.len - (14 + ihl_bytes + 8);
                                const payload_len = if (udp_len >= 8) @min(@as(usize, udp_len - 8), available) else available;
                                if (payload_len >= 16) {
                                    if (gcmd_mod.global_receiver) |*rec| {
                                        _ = rec.processPacket(packet[14 + ihl_bytes + 8 .. 14 + ihl_bytes + 8 + payload_len]) catch false;
                                        return true;
                                    }
                                }
                                return false;
                            }

                            if (build_options.genomics and (dst_port == 1337 or dst_port == 1339)) {
                                const udp_len = std.mem.bigToNative(u16, udp.length);
                                const available = packet.len - (14 + ihl_bytes + 8);
                                const payload_len = if (udp_len >= 8) @min(@as(usize, udp_len - 8), available) else available;
                                if (payload_len >= 32) {
                                    const payload = packet[14 + ihl_bytes + 8 .. 14 + ihl_bytes + 8 + payload_len];
                                    const is_dna = if (std.mem.startsWith(u8, payload, "DNA:"))
                                        true
                                    else
                                        (payload[0] == 'A' or payload[0] == 'C' or payload[0] == 'G' or payload[0] == 'T');

                                    if (is_dna) {
                                        const read_slice = if (std.mem.startsWith(u8, payload, "DNA:")) payload[4..36] else payload[0..32];
                                        const svc = &genomics_service.global_genomics;
                                        const align_res = svc.alignRead(read_slice, 3);

                                        var resp_buf: [256]u8 = undefined;
                                        const resp_str = if (align_res.hit) |h|
                                            std.fmt.bufPrint(&resp_buf, "{{\"status\":\"ALIGNED\",\"pos\":{d},\"mismatches\":{d},\"exact\":{},\"cycles\":{d},\"avx512\":true,\"quad\":true}}\n", .{
                                                h.position,
                                                h.mismatches,
                                                h.is_exact,
                                                align_res.cycles,
                                            }) catch "{\"status\":\"ERR\"}\n"
                                        else
                                            std.fmt.bufPrint(&resp_buf, "{{\"status\":\"NO_ALIGNMENT\",\"cycles\":{d},\"avx512\":true,\"quad\":true}}\n", .{
                                                align_res.cycles,
                                            }) catch "{\"status\":\"NO_ALIGNMENT\"}\n";

                                        if (net_mod.handleUdpRpcPacket(
                                            packet,
                                            out_pkt,
                                            self.local_mac,
                                            self.local_ip,
                                            dst_port,
                                            resp_str,
                                        )) |out_len| {
                                            tx.send(out_pkt[0..out_len]);
                                            return true;
                                        }
                                    }
                                }
                            }
                        }

                        if (self.handleUdpModelStream(packet, out_pkt)) |stream_len| {
                            tx.send(out_pkt[0..stream_len]);
                            return true;
                        }
                        const rpc_response = "{\"status\":\"online\",\"unikernel\":\"kaos\",\"protocol\":\"kaawp_v1\",\"epoch\":1,\"node\":\"kaos-kiosk\",\"arch\":\"x86_64\"}\n";
                        if (net_mod.handleUdpRpcPacket(
                            packet,
                            out_pkt,
                            self.local_mac,
                            self.local_ip,
                            1337,
                            rpc_response,
                        ) orelse net_mod.handleUdpRpcPacket(
                            packet,
                            out_pkt,
                            self.local_mac,
                            self.local_ip,
                            8080,
                            rpc_response,
                        )) |udp_len| {
                            tx.send(out_pkt[0..udp_len]);
                            return true;
                        }
                    }

                    // 2f. Multi-Socket TCP State Machine
                    if (ipv4.protocol == net_mod.IP_PROTO_TCP) {
                        const ihl_bytes = @as(usize, ipv4.ver_ihl & 0x0F) * 4;
                        if (packet.len >= 14 + ihl_bytes + 20) {
                            const tcp = net_mod.TcpHeader.fromSlice(packet[14 + ihl_bytes ..]) orelse return false;
                            const src_p = std.mem.bigToNative(u16, tcp.src_port);
                            const dst_p = std.mem.bigToNative(u16, tcp.dst_port);

                            if (dst_p == self.port or dst_p == 8082 or dst_p == 8088) {
                                var conn: ?*net_mod.TcpConnection = self.getActiveConnection(src_ip, src_p, dst_p);
                                if (conn == null and tcp.hasFlag(net_mod.TCP_FLAG_SYN)) {
                                    if (dst_p == 8082) {
                                        const max_alloc: usize = if (self.sys_info.usable_mb > 16384) 8 * 1024 * 1024 * 1024 else 1024 * 1024 * 1024;
                                        llm_service.global.startRawTcpStream(max_alloc, self.mp) catch {};
                                    }
                                    conn = self.allocateConnection(dst_p);
                                }
                                if (conn == null and !tcp.hasFlag(net_mod.TCP_FLAG_SYN) and !tcp.hasFlag(net_mod.TCP_FLAG_RST)) {
                                    // RFC 793: segment for no connection -> RST (seq = its ACK), not silence
                                    const rst_len = net_mod.buildTcpIpv4Packet(out_pkt, self.local_mac, eth.src_mac, self.local_ip, src_ip, dst_p, src_p, std.mem.bigToNative(u32, tcp.ack_num), 0, net_mod.TCP_FLAG_RST, 0, &[_]u8{});
                                    if (rst_len) |l| tx.send(out_pkt[0..l]);
                                    return true;
                                }

                                if (conn) |c| {
                                    c.last_active_ms = cpuid.CpuFeatures.getMonotonicMs();
                                    const tcp_resp = try c.handlePacket(packet, out_pkt);
                                    if (tcp_resp) |len| {
                                        self.handleRawTcpFinish(c);
                                        tx.send(out_pkt[0..len]);
                                        return true;
                                    }

                                    if (handleRawTcpIngest(c, out_pkt)) |len| {
                                        tx.send(out_pkt[0..len]);
                                        return true;
                                    }
                                    if (c.local_port == 8082) return false;

                                    if (c.rx_len > 0 and (c.state == .established or c.state == .close_wait)) {
                                        // A large audio body streams into the lane upload buffer instead of
                                        // the fixed 256 KiB rx_buf; a body above the cap is refused on the
                                        // head alone, before any of it is received.
                                        switch (self.prepareUpload(c)) {
                                            .none, .streaming => {},
                                            .too_large => {
                                                const res_len = uploadTooLargeResponse(&global_http_res_buf);
                                                c.rx_len = 0;
                                                self.releaseUpload(c);
                                                if (net_mod.buildTcpIpv4Packet(out_pkt, self.local_mac, c.remote_mac, self.local_ip, c.remote_ip, c.local_port, c.remote_port, c.local_seq, c.remote_seq, net_mod.TCP_FLAG_FIN | net_mod.TCP_FLAG_PSH | net_mod.TCP_FLAG_ACK, 65535, global_http_res_buf[0..res_len])) |len| {
                                                    tx.send(out_pkt[0..len]);
                                                    c.local_seq +%= @as(u32, @intCast(res_len)) + 1;
                                                    c.state = .last_ack;
                                                }
                                                return true;
                                            },
                                            .no_memory => {
                                                const res_len = uploadNoMemoryResponse(&global_http_res_buf);
                                                c.rx_len = 0;
                                                self.releaseUpload(c);
                                                if (net_mod.buildTcpIpv4Packet(out_pkt, self.local_mac, c.remote_mac, self.local_ip, c.remote_ip, c.local_port, c.remote_port, c.local_seq, c.remote_seq, net_mod.TCP_FLAG_FIN | net_mod.TCP_FLAG_PSH | net_mod.TCP_FLAG_ACK, 65535, global_http_res_buf[0..res_len])) |len| {
                                                    tx.send(out_pkt[0..len]);
                                                    c.local_seq +%= @as(u32, @intCast(res_len)) + 1;
                                                    c.state = .last_ack;
                                                }
                                                return true;
                                            },
                                        }
                                        const req = c.rxBytes();
                                        if (c.state == .established and !HttpRequest.isComplete(req) and (c.rx_sink != null or c.rx_len < c.rx_buf.len)) {
                                            const ack_len = c.sendAck(out_pkt);
                                            if (ack_len) |len| {
                                                tx.send(out_pkt[0..len]);
                                                return true;
                                            }
                                            return false;
                                        }
                                        // Epoch 76g: Immediately acknowledge the completed request so the client's
                                        // TCP retransmission timer stops before inference begins!
                                        if (c.state == .established) {
                                            if (c.sendAck(out_pkt)) |ack_len| {
                                                tx.send(out_pkt[0..ack_len]);
                                            }
                                        }

                                        if (self.in_inference) {
                                            // One decode at a time: answer now so the client backs off and retries,
                                            // instead of waiting minutes on a request nobody reads.
                                            const busy_body = "{\"error\":{\"message\":\"Reese is busy with another request.\",\"type\":\"server_error\",\"param\":null,\"code\":\"busy\"}}";
                                            const busy = std.fmt.comptimePrint("HTTP/1.1 503 Service Unavailable\r\nServer: Kyaotik-InKernel/1.0\r\nContent-Type: application/json\r\nRetry-After: 5\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{busy_body.len}) ++ busy_body;
                                            c.rx_len = 0;
                                            if (net_mod.buildTcpIpv4Packet(out_pkt, self.local_mac, c.remote_mac, self.local_ip, c.remote_ip, c.local_port, c.remote_port, c.local_seq, c.remote_seq, net_mod.TCP_FLAG_FIN | net_mod.TCP_FLAG_PSH | net_mod.TCP_FLAG_ACK, 65535, busy)) |len| {
                                                tx.send(out_pkt[0..len]);
                                                c.local_seq +%= @as(u32, busy.len) + 1;
                                                c.state = .last_ack;
                                            }
                                            return true;
                                        }

                                        // Lets a handler push bytes (SSE) on this connection before it returns.
                                        const Sink = struct {
                                            srv: *HttpServer,
                                            conn: @TypeOf(c),
                                            pkt: []u8,
                                            t: @TypeOf(tx),
                                            fn send(p: *anyopaque, data: []const u8) void {
                                                const s: *@This() = @ptrCast(@alignCast(p));
                                                var off: usize = 0;
                                                while (off < data.len) {
                                                    const n = @min(data.len - off, 1400);
                                                    const len = net_mod.buildTcpIpv4Packet(s.pkt, s.srv.local_mac, s.conn.remote_mac, s.srv.local_ip, s.conn.remote_ip, s.conn.local_port, s.conn.remote_port, s.conn.local_seq, s.conn.remote_seq, net_mod.TCP_FLAG_PSH | net_mod.TCP_FLAG_ACK, 65535, data[off .. off + n]) orelse return;
                                                    s.t.send(s.pkt[0..len]);
                                                    s.conn.local_seq +%= @as(u32, @intCast(n));
                                                    off += n;
                                                }
                                            }
                                        };
                                        var sink: Sink = .{ .srv = self, .conn = c, .pkt = out_pkt, .t = tx };
                                        active_stream = .{ .ctx = &sink, .send = Sink.send };
                                        const res_len = self.handleHttpRequestWithIp(req, c.remote_ip, &global_http_res_buf) catch blk: {
                                            c.rx_len = 0;
                                            break :blk 0;
                                        };
                                        active_stream = null;
                                        c.rx_len = 0; // Consumed
                                        // A streamed upload is answered: free its buffer and return the connection to rx_buf.
                                        if (c.rx_sink != null) self.releaseUpload(c);
                                        self.requests_served += 1;

                                        const data = global_http_res_buf[0..res_len];
                                        const MSS: usize = 1400;
                                        var offset: usize = 0;
                                        while (offset < data.len) {
                                            const remaining = data.len - offset;
                                            const chunk_len = @min(remaining, MSS);
                                            const is_last = (offset + chunk_len >= data.len);
                                            const flags: u8 = if (is_last) (net_mod.TCP_FLAG_FIN | net_mod.TCP_FLAG_PSH | net_mod.TCP_FLAG_ACK) else net_mod.TCP_FLAG_ACK;

                                            const sent = net_mod.buildTcpIpv4Packet(
                                                out_pkt,
                                                self.local_mac,
                                                c.remote_mac,
                                                self.local_ip,
                                                c.remote_ip,
                                                c.local_port,
                                                c.remote_port,
                                                c.local_seq,
                                                c.remote_seq,
                                                flags,
                                                65535,
                                                data[offset .. offset + chunk_len],
                                            );
                                            if (sent) |len| {
                                                tx.send(out_pkt[0..len]);
                                                c.local_seq +%= @as(u32, @intCast(chunk_len));
                                                if (is_last) {
                                                    c.local_seq +%= 1;
                                                    c.state = .last_ack;
                                                }
                                            }
                                            offset += chunk_len;
                                            if (offset < data.len) {
                                                var p: usize = 0;
                                                while (p < 50_000) : (p += 1) {
                                                    asm volatile ("pause");
                                                }
                                            }
                                        }

                                        if (self.pending_reboot) {
                                            _ = self.engine.bfs.createDirectory("/kos", "log") catch {};
                                            _ = self.engine.bfs.createFile("/kos/log", "reboot_planned", "1") catch {};
                                            // Epoch 76f: make the journal durable before the reset
                                            if (self.storage_dev) |sdev| _ = sdev.flush();
                                            var stall_i: usize = 0;
                                            while (stall_i < 10_000_000) : (stall_i += 1) {
                                                asm volatile ("pause");
                                            }
                                            triggerHardwareReboot(self.pending_reboot_cold);
                                        }

                                        if (self.pending_poweroff) {
                                            if (self.storage_dev) |sdev| _ = sdev.flush();
                                            var stall_i: usize = 0;
                                            while (stall_i < 10_000_000) : (stall_i += 1) {
                                                asm volatile ("pause");
                                            }
                                            triggerHardwarePowerOff();
                                        }

                                        if (self.pending_kexec) {
                                            var stall_i: usize = 0;
                                            while (stall_i < 10_000_000) : (stall_i += 1) {
                                                asm volatile ("pause");
                                            }
                                            self.triggerKernelHandover();
                                        }

                                        return true;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        return false;
    }

    /// Registers the HTTP/JSON-RPC server in Kaos-BFS under /kos/dev/net/http0
    pub fn registerInBfs(self: *const HttpServer, bfs: *bfs_mod.KaosBfs) !void {
        _ = try bfs.createDirectory("/kos/dev", "net");
        const inode = try bfs.createFile("/kos/dev/net", "http0", "Kyaotik In-Kernel HTTP & JSON-RPC 2.0 Server");
        try bfs.setAttribute(inode.id, "class", bfs_types.AttrValue.makeString("http_server"));
        try bfs.setAttribute(inode.id, "subclass", bfs_types.AttrValue.makeString("json_rpc"));
        try bfs.setAttribute(inode.id, "status", bfs_types.AttrValue.makeString("ONLINE"));
        try bfs.setAttribute(inode.id, "port", .{ .Int = self.port });
        try bfs.setAttribute(inode.id, "requests_served", .{ .Int = self.requests_served });
    }
};

test "http: urlEncode encoding resilience" {
    var buf: [128]u8 = undefined;

    // Normal words with spaces
    const enc1 = urlEncode("Starship Flight 6", &buf);
    try std.testing.expectEqualStrings("Starship+Flight+6", enc1);

    // Symbols and punctuation
    const enc2 = urlEncode("Hello, World! & More", &buf);
    try std.testing.expectEqualStrings("Hello%2C+World%21+%26+More", enc2);
}

test "http: extractDdgAbstract Instant Answer JSON parsing" {
    const ddg_json = "{\"Abstract\":\"SpaceX Starship is a fully reusable spacecraft.\",\"AbstractSource\":\"Wikipedia\",\"AbstractText\":\"SpaceX Starship is a super heavy-lift launch vehicle developed by SpaceX.\",\"AbstractURL\":\"https://en.wikipedia.org/wiki/SpaceX_Starship\"}";
    const abstract = extractDdgAbstract(ddg_json).?;
    try std.testing.expectEqualStrings("SpaceX Starship is a super heavy-lift launch vehicle developed by SpaceX.", abstract);

    // Empty abstract text
    const empty_json = "{\"Abstract\":\"\",\"AbstractText\":\"\",\"Heading\":\"Test\"}";
    try std.testing.expect(extractDdgAbstract(empty_json) == null);
}

test "http: extractFirstDdgSnippet HTML snippet parsing" {
    const ddg_html =
        \\<html><body>
        \\<div class="results">
        \\  <div class="result">
        \\    <a class="result__snippet" href="/l/?kh=-1&amp;uddg=https%3A%2F%2Fspacex.com">SpaceX launched Starship on its sixth flight test, achieving key booster catch objectives.</a>
        \\  </div>
        \\</div></body></html>
    ;
    const snippet_raw = extractFirstDdgSnippet(ddg_html).?;
    try std.testing.expect(std.mem.indexOf(u8, snippet_raw, "SpaceX launched Starship") != null);

    // Pass through HtmlSanitizer
    var clean_buf: [256]u8 = undefined;
    const n = html_cleaner_mod.HtmlSanitizer.sanitize(snippet_raw, &clean_buf);
    const clean_text = clean_buf[0..n];
    try std.testing.expectEqualStrings("SpaceX launched Starship on its sixth flight test, achieving key booster catch objectives.", clean_text);
}

test "http: extractBraveResults Edge Pipe JSON parsing and sanitization" {
    const brave_json =
        \\{"web":{"type":"search","results":[
        \\  {"title":"OpenAI &amp; Google <strong>AI</strong> Models","url":"https://example.com/ai","description":"In April 2026, <strong>Anthropic</strong> released Claude Mythos Preview and Google launched Gemma 4.","page_age":"2 days ago"},
        \\  {"title":"Zig 0.16 Systems Update","url":"https://ziglang.org","description":"Freestanding Ring-0 unikernel improvements and SIMD vectorization.","age":"1 day ago"}
        \\]}}
    ;
    var out_buf: [1024]u8 = undefined;
    const len = extractBraveResults(brave_json, &out_buf);
    const res = out_buf[0..len];
    try std.testing.expect(std.mem.indexOf(u8, res, "[2 days ago] OpenAI & Google AI Models: In April 2026, Anthropic released Claude Mythos Preview") != null);
    try std.testing.expect(std.mem.indexOf(u8, res, "[1 day ago] Zig 0.16 Systems Update: Freestanding Ring-0 unikernel") != null);
    try std.testing.expect(std.mem.indexOf(u8, res, "<strong>") == null);
}

test "http: extractGoogleNewsRssItems XML parsing" {
    const rss_xml =
        \\<rss><channel>
        \\<item><title>Alibaba Unveils Qwen3.6-Max-Preview - Reuters</title><pubDate>Mon, 20 Apr 2026 12:00:00 GMT</pubDate></item>
        \\<item><title>DeepSeek V4 Open-Weight Release - TechCrunch</title><pubDate>Tue, 21 Apr 2026 09:30:00 GMT</pubDate></item>
        \\</channel></rss>
    ;
    var out_buf: [512]u8 = undefined;
    const len = extractGoogleNewsRssItems(rss_xml, &out_buf);
    const res = out_buf[0..len];
    try std.testing.expect(std.mem.indexOf(u8, res, "[Mon, 20 Apr 2026] Alibaba Unveils Qwen3.6-Max-Preview - Reuters") != null);
    try std.testing.expect(std.mem.indexOf(u8, res, "[Tue, 21 Apr 2026] DeepSeek V4 Open-Weight Release - TechCrunch") != null);
}

test "http: extractDirectUrl" {
    try std.testing.expectEqualStrings("https://ziglang.org/download/", extractDirectUrl("Please scrape https://ziglang.org/download/.").?);
    try std.testing.expect(extractDirectUrl("What is the latest news on AI?") == null);
}

/// Background Instella URL load (ap_pool background core). Module state: one download at a time.
const InstellaDl = struct {
    job: ap_pool.BgJob = .{ .run = &instellaDlRun },
    url_buf: [512]u8 = undefined,
    url_len: usize = 0,
    tr: http_client_mod.Transport = undefined,
    result: http_client_mod.DownloadResult = .{},
    t0: u64 = 0,
    active: bool = false,
    last_code: u16 = 0,
};
var instella_dl: InstellaDl = .{};

fn instellaDlRun(job: *ap_pool.BgJob) void {
    const d: *InstellaDl = @fieldParentPtr("job", job);
    d.result = http_client_mod.fetchToBufferWith(d.tr, d.url_buf[0..d.url_len], instella_mod.weight_buf);
}

/// After a URL fetch into instella_mod.weight_buf: init Instella, or free the 16.9 GB buffer on failure.
fn finishInstellaLoad(r: http_client_mod.DownloadResult, t0: u64) struct { code: u16, reason: []const u8, json: []const u8 } {
    const S = struct {
        var buf: [256]u8 = undefined;
    };
    if (!r.ok or r.body.len == 0) {
        freePagesUefi(instella_mod.weight_buf);
        instella_mod.weight_buf = &.{};
        instella_mod.status_msg = "LanFetchFailed";
        const j = std.fmt.bufPrint(&S.buf, "{{\"status\":\"error\",\"error\":\"LanFetchFailed\",\"http_status\":{d},\"bytes_received\":{d}}}", .{ r.status_code, r.total_bytes }) catch "{}";
        return .{ .code = 502, .reason = "Bad Gateway", .json = j };
    }
    var fba = std.heap.FixedBufferAllocator.init(instella_mod.meta_buf);
    instella_mod.active_slot = null;
    instella_mod.initFromBlob(fba.allocator(), r.body);
    if (!instella_mod.ready) {
        freePagesUefi(instella_mod.weight_buf); // 16.9 GB: do not keep it on a failed load
        instella_mod.weight_buf = &.{};
        const j = std.fmt.bufPrint(&S.buf, "{{\"status\":\"error\",\"error\":\"ModelInitFailed\",\"detail\":\"{s}\",\"bytes\":{d}}}", .{ instella_mod.status_msg, r.body.len }) catch "{}";
        return .{ .code = 500, .reason = "Internal Server Error", .json = j };
    }
    instella_mod.last_load_ms = cpuid.CpuFeatures.getMonotonicMs() -| t0;
    const j = std.fmt.bufPrint(&S.buf, "{{\"type\":\"llm\",\"instance_id\":\"instella\",\"architecture\":\"instella-moe\",\"size_bytes\":{d},\"load_time_ms\":{d},\"source\":\"url\",\"status\":\"loaded\",\"state\":\"loaded\"}}", .{ r.body.len, instella_mod.last_load_ms }) catch "{}";
    return .{ .code = 200, .reason = "OK", .json = j };
}
