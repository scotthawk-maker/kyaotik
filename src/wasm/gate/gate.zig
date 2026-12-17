//! Validation gate in front of the wick interpreter: structural parse + the WebAssembly spec's
//! validation algorithm (type checking of every function, module-level index/const checks).
//! wick itself does not validate; the official spec suite showed it accepts 1,204 malformed or
//! invalid core-test modules. Untrusted extension code must be validated before it runs.

const std = @import("std");
pub const parser = @import("parser.zig");
pub const validate = @import("validate.zig");

pub const GateError = anyerror;

/// Rejects the module unless it parses and validates. Allocations are freed before returning.
pub fn check(allocator: std.mem.Allocator, bytes: []const u8) GateError!void {
    var m = try parser.parseModule(allocator, bytes);
    defer m.deinit(allocator);
    try validate.validateModule(&m);
    for (0..m.codes.len) |i| {
        var info = try validate.validateFunction(allocator, &m, i);
        info.deinit(allocator);
    }
}
