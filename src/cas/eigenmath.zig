//! Zig wrapper over the vendored Eigenmath core (`c/eigenmath_core.c`).
//!
//! Results are text for now (see docs/eigenmath-scripting.md): `Result` is an
//! opaque struct so a typed value handle can replace it later without touching
//! callers. Eigenmath is single-instance and not thread-safe; call only from
//! the thread that called `init`.

const std = @import("std");
const memory = @import("../memory.zig");

const c = struct {
    extern fn em_init() c_int;
    extern fn em_reset() c_int;
    extern fn em_run(input: [*:0]const u8, out: [*]u8, out_cap: usize, is_error: *c_int) c_int;
    extern fn em_is_bound(name: [*:0]const u8) c_int;
    extern fn em_binding_text(name: [*:0]const u8, out: [*]u8, out_cap: usize) c_int;
    extern fn em_each_bound_symbol(
        func: *const fn ([*:0]const u8, ?*anyopaque) callconv(.c) void,
        ctx: ?*anyopaque,
    ) void;
    extern fn em_heap_limit_bytes() usize;
    extern fn em_interrupt() void;
    extern fn em_set_time_limit_ms(ms: c_uint) void;
    extern fn em_set_angle_degrees(degrees: c_int) void;
};

pub const max_input = 255;
pub const max_result = 512;
pub const max_name = 16;

pub const Result = struct {
    buffer: [max_result]u8 = undefined,
    len: usize = 0,
    is_error: bool = false,

    pub fn text(self: *const Result) []const u8 {
        return self.buffer[0..self.len];
    }

    pub fn setText(self: *Result, message: []const u8, is_error: bool) void {
        const n = @min(message.len, self.buffer.len);
        @memcpy(self.buffer[0..n], message[0..n]);
        self.len = n;
        self.is_error = is_error;
    }
};

pub const InitError = error{EigenmathInitFailed};

pub fn init() InitError!void {
    if (c.em_init() != 0) return error.EigenmathInitFailed;
}

/// Forgets every user symbol and sets A..Z back to 0.
pub fn reset() void {
    _ = c.em_reset();
}

/// Runs one input line (possibly several statements). Never fails: Eigenmath
/// errors become a `Result` with `is_error` set.
pub fn run(input: []const u8, result: *Result) void {
    if (input.len > max_input) {
        result.setText("input too long", true);
        return;
    }
    var line: [max_input + 1:0]u8 = undefined;
    @memcpy(line[0..input.len], input);
    line[input.len] = 0;

    var is_error: c_int = 0;
    const n = c.em_run(&line, &result.buffer, result.buffer.len, &is_error);
    result.len = @intCast(@max(n, 0));
    result.is_error = is_error != 0;
}

fn nameZ(name: []const u8, buf: *[max_name:0]u8) ?[*:0]const u8 {
    if (name.len == 0 or name.len > max_name - 1) return null;
    @memcpy(buf[0..name.len], name);
    buf[name.len] = 0;
    return buf;
}

/// True when `name` currently holds a value (so it is not a free symbol).
pub fn isBound(name: []const u8) bool {
    var buf: [max_name:0]u8 = undefined;
    const z = nameZ(name, &buf) orelse return false;
    return c.em_is_bound(z) == 1;
}

/// Infix text of a variable's value, or null when it is unbound.
pub fn bindingText(name: []const u8, out: []u8) ?[]const u8 {
    var buf: [max_name:0]u8 = undefined;
    const z = nameZ(name, &buf) orelse return null;
    const n = c.em_binding_text(z, out.ptr, out.len);
    if (n < 0) return null;
    return out[0..@intCast(n)];
}

pub const SymbolList = struct {
    pub const capacity = 96;
    names: [capacity][max_name]u8 = undefined,
    lens: [capacity]u8 = @splat(0),
    count: usize = 0,

    pub fn get(self: *const SymbolList, index: usize) []const u8 {
        return self.names[index][0..self.lens[index]];
    }
};

fn collectSymbol(name: [*:0]const u8, ctx: ?*anyopaque) callconv(.c) void {
    const list: *SymbolList = @ptrCast(@alignCast(ctx.?));
    if (list.count >= SymbolList.capacity) return;
    const slice = std.mem.span(name);
    if (slice.len == 0 or slice.len >= max_name) return;
    @memcpy(list.names[list.count][0..slice.len], slice);
    list.lens[list.count] = @intCast(slice.len);
    list.count += 1;
}

/// Fills `list` with every user symbol that currently holds a value.
pub fn boundSymbols(list: *SymbolList) void {
    list.count = 0;
    c.em_each_bound_symbol(collectSymbol, list);
}

pub fn heapLimitBytes() usize {
    return c.em_heap_limit_bytes();
}

/// Angle unit of `cis(x)` (and of polar results): radians or degrees.
pub fn setAngleDegrees(degrees: bool) void {
    c.em_set_angle_degrees(@intFromBool(degrees));
}

/// Longest one `run` may take (0 = unlimited). Checked between evaluation
/// steps, so one huge integer operation can still overrun it.
pub fn setTimeLimitMs(ms: u32) void {
    c.em_set_time_limit_ms(ms);
}

/// Asks a running evaluation to stop; meant to be called from a timeout thread.
pub fn interrupt() void {
    c.em_interrupt();
}

// ---- tests ---------------------------------------------------------------

/// Tests share one global Eigenmath instance, so each starts from a clean slate.
fn fresh() !void {
    try init();
    reset();
}

fn expectRun(input: []const u8, expected: []const u8) !void {
    var result: Result = .{};
    run(input, &result);
    try std.testing.expect(!result.is_error);
    try std.testing.expectEqualStrings(expected, result.text());
}

test "eigenmath evaluates arithmetic and derivatives in 1D" {
    try fresh();
    try expectRun("1+1", "2");
    try expectRun("d(x^2,x)", "2 x");
    try expectRun("simplify(sin(x)^2+cos(x)^2)", "1");
}

test "variables persist and registers A-Z default to zero" {
    try fresh();
    try expectRun("A+1", "1");
    var result: Result = .{};
    run("a=3", &result);
    try std.testing.expect(!result.is_error);
    try expectRun("a^2", "9");
    try std.testing.expect(isBound("a"));
    try std.testing.expect(isBound("Z"));
    try std.testing.expect(!isBound("zzz"));
    reset();
    try std.testing.expect(!isBound("a"));
    try expectRun("A+1", "1");
}

test "errors come back as results without crashing" {
    try fresh();
    var result: Result = .{};
    run("1/0", &result);
    try std.testing.expect(result.is_error);
    try std.testing.expect(result.text().len > 0);
    run("(((", &result);
    try std.testing.expect(result.is_error);
    // the engine keeps working after an error
    try expectRun("2+2", "4");
}

test "bound symbols can be listed and read" {
    try fresh();
    var result: Result = .{};
    run("rate=5/2", &result);
    var list: SymbolList = .{};
    boundSymbols(&list);
    var seen = false;
    for (0..list.count) |i| {
        if (std.mem.eql(u8, list.get(i), "rate")) seen = true;
    }
    try std.testing.expect(seen);
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("5/2", bindingText("rate", &buf).?);
    try std.testing.expect(bindingText("nothing", &buf) == null);
}

test "heap limit matches the memory budget" {
    try std.testing.expectEqual(memory.eigenmath_heap_bytes_host, heapLimitBytes());
}

test "runaway evaluation stops at the time limit" {
    try fresh();
    setTimeLimitMs(300);
    defer setTimeLimitMs(5000);
    var result: Result = .{};
    run("sum(k,1,100000000,k)", &result);
    try std.testing.expect(result.is_error);
    try std.testing.expect(std.mem.indexOf(u8, result.text(), "took longer") != null);
    run("1+1", &result);
    try std.testing.expectEqualStrings("2", result.text());
}
