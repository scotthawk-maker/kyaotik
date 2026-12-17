//! Differential-test guest: the same functions are run natively (imported into the test) and as
//! WebAssembly through wick, and the results are compared across many inputs (tests.zig Module 60).
//! Each function exercises a WebAssembly feature the extension SDK needs and the old hand-rolled VM
//! lacked. Pure functions only (compiles for both the host and wasm32-freestanding).

/// br_table (Zig `switch` over a range lowers to br_table)
pub export fn brtab(x: i32) callconv(.c) i64 {
    return switch (@mod(x, 6)) {
        0 => 10,
        1 => 20,
        2 => 30,
        3 => 40,
        4 => 50,
        else => 60,
    };
}

const Fn = *const fn (i64) callconv(.c) i64;
fn addOne(a: i64) callconv(.c) i64 {
    return a +% 1;
}
fn dbl(a: i64) callconv(.c) i64 {
    return a *% 2;
}
fn neg(a: i64) callconv(.c) i64 {
    return 0 -% a;
}
const TABLE = [_]Fn{ addOne, dbl, neg };

/// call_indirect (dispatch through a function-pointer table)
pub export fn indirect(sel: i32, v: i64) callconv(.c) i64 {
    const i: usize = @intCast(@mod(sel, 3));
    return TABLE[i](v);
}

/// linear memory load/store (fill a buffer with a PRNG, fold it back)
pub export fn memfold(seed: i64) callconv(.c) i64 {
    var b: [256]u8 = undefined;
    var s: u64 = @bitCast(seed);
    for (&b) |*p| {
        s = s *% 6364136223846793005 +% 1;
        p.* = @truncate(s >> 33);
    }
    var acc: i64 = 0;
    for (b) |p| acc = acc *% 31 +% @as(i64, p);
    return acc;
}

/// 64-bit integer ops: mul, shift, clz, ctz, popcount, rotl
pub export fn i64ops(a: i64, b: i64) callconv(.c) i64 {
    const ua: u64 = @bitCast(a);
    const ub: u64 = @bitCast(b);
    const sh: u6 = @truncate(ub);
    const rot = std_math_rotl(ua, @as(u64, sh));
    const r = (a *% b) ^ @as(i64, @bitCast(ua << sh)) ^ @as(i64, @clz(ua)) ^ @as(i64, @ctz(ub | 1)) ^ @as(i64, @popCount(ub)) ^ @as(i64, @bitCast(rot));
    return r;
}

fn std_math_rotl(x: u64, r: u64) u64 {
    const s: u6 = @truncate(r);
    if (s == 0) return x;
    return (x << s) | (x >> @truncate(64 - @as(u7, s)));
}

/// f64 ops: mul, add, div, sqrt (returned as raw bits so the test can pass i64)
pub export fn f64ops(abits: i64, bbits: i64) callconv(.c) i64 {
    const a: f64 = @bitCast(abits);
    const b: f64 = @bitCast(bbits);
    var r: f64 = a;
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        r = @sqrt(r * r + b * b) / 1.5 + a;
    }
    return @bitCast(r);
}

/// nested loops + accumulation (br/br_if/loop)
pub export fn loops(n: i32) callconv(.c) i64 {
    var acc: i64 = 0;
    var i: i32 = 0;
    while (i < n) : (i += 1) {
        var j: i32 = 0;
        while (j <= i) : (j += 1) acc = acc +% @as(i64, i) *% @as(i64, j);
    }
    return acc;
}
