//! Host check for a .ksf image before it goes onto appliance media.
//!   zig build ksf-verify -- path/to/reese.ksf
//! Exits non-zero on any structural defect. LFM2 arch and the 128 KiB plasticity extent are required.
//! Reads only the header and descriptor tables (a few MB), so 26 GB images verify without loading them.
const std = @import("std");
const ksf = @import("ksf");

const MEMBRANE_BYTES: u32 = 32 * 4096; // reese_lfm.PlasticMembrane.TOTAL_BYTES

fn fail(path: []const u8, why: []const u8) noreturn {
    std.debug.print("FAIL {s}: {s}\n", .{ path, why });
    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) {
        std.debug.print("usage: ksf-verify <file.ksf>\n", .{});
        std.process.exit(2);
    }
    const path = args[1];
    const file = try std.Io.Dir.cwd().openFile(init.io, path, .{});
    defer file.close(init.io);
    const file_len = try file.length(init.io);

    var sector0: [ksf.SECTOR_SIZE]u8 = undefined;
    if (try file.readPositionalAll(init.io, &sector0, 0) != sector0.len) fail(path, "TooSmall");
    // tablesEndBytes trusts header fields; cap it by the file length so a corrupt header cannot force a huge read.
    const want = @min(ksf.tablesEndBytes(std.mem.bytesToValue(ksf.Header, &sector0)), file_len);
    const head = try init.gpa.alloc(u8, @intCast(want));
    defer init.gpa.free(head);
    if (try file.readPositionalAll(init.io, head, 0) != head.len) fail(path, "ShortRead");

    const h = ksf.verifyPrefix(head, file_len, MEMBRANE_BYTES) catch |e| fail(path, @errorName(e));
    const arch = h.getArch();
    const ok_arch = std.mem.indexOf(u8, arch, "lfm") != null or
        std.mem.eql(u8, arch, "inkling2") or
        std.mem.eql(u8, arch, "inkling2_loop");
    if (!ok_arch) {
        std.debug.print("FAIL {s}: unsupported arch \"{s}\"\n", .{ path, arch });
        std.process.exit(1);
    }
    std.debug.print("OK {s}: {s} arch={s} tensors={d} layers={d} sectors={d} membrane_lba={d} read={d} KB\n", .{
        path, h.getName(), h.getArch(), h.tensor_count, h.n_layer, h.total_lba_sectors, h.plastic_membrane_lba, head.len / 1024,
    });
}
