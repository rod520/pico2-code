//! Translates calculator `cas:name(args)` commands into Eigenmath input.
//!
//! Anything that does not start with `cas:` is passed through unchanged, so
//! plain Eigenmath (`a=3`, `x^2+2*x+1`, `d(f,x)`) keeps working.
//!
//! Variable rule: the variable argument of a `cas:` command must be a CAS
//! symbol - a lowercase single letter, or a longer name that is not yet bound
//! to a value. Capital single letters are numeric registers (A..Z, default 0)
//! and bound names are values, so both are rejected here, before Eigenmath
//! would silently differentiate with respect to a number.

const std = @import("std");
const eigenmath = @import("eigenmath.zig");

pub const prefix = "cas:";
pub const max_output = eigenmath.max_input;

pub const Diagnostic = struct {
    buffer: [96]u8 = undefined,
    len: usize = 0,

    pub fn text(self: *const Diagnostic) []const u8 {
        return self.buffer[0..self.len];
    }

    fn set(self: *Diagnostic, comptime fmt: []const u8, args: anytype) error{Invalid} {
        const written = std.fmt.bufPrint(&self.buffer, fmt, args) catch self.buffer[0..self.buffer.len];
        self.len = written.len;
        return error.Invalid;
    }
};

pub const Error = error{Invalid};

const Kind = enum {
    /// One argument, passed through: simplify(e), float(e), ...
    f_only,
    /// f and an optional variable (default x): d(f,x), integral(f,x), roots(p,x)
    f_var,
    /// expr, variable, value -> eval(expr, variable, value)
    subst,
    /// f, optional x, n (default 5) and a (default 0): taylor(f,x,n,a)
    taylor,
    /// f, x, a, b: defint(f,x,a,b)
    defint,
    /// One argument evaluated and returned as is. Eigenmath expands
    /// polynomials automatically, so this is the "expand" command.
    evaluate,
};

const Command = struct {
    name: []const u8,
    eigenmath_name: []const u8,
    kind: Kind,
};

pub const commands = [_]Command{
    .{ .name = "simplify", .eigenmath_name = "simplify", .kind = .f_only },
    .{ .name = "diff", .eigenmath_name = "d", .kind = .f_var },
    .{ .name = "integral", .eigenmath_name = "integral", .kind = .f_var },
    .{ .name = "defint", .eigenmath_name = "defint", .kind = .defint },
    .{ .name = "roots", .eigenmath_name = "roots", .kind = .f_var },
    .{ .name = "nroots", .eigenmath_name = "nroots", .kind = .f_var },
    .{ .name = "taylor", .eigenmath_name = "taylor", .kind = .taylor },
    .{ .name = "expand", .eigenmath_name = "", .kind = .evaluate },
    .{ .name = "rationalize", .eigenmath_name = "rationalize", .kind = .f_only },
    .{ .name = "float", .eigenmath_name = "float", .kind = .f_only },
    .{ .name = "subst", .eigenmath_name = "eval", .kind = .subst },
};

/// Appends whatever closing brackets are missing, so `cas:diff(x^2,x` and
/// `sin(2*(3+4` run instead of failing. Surplus or mismatched closers are left
/// for Eigenmath to report. Falls back to the input if it would not fit.
pub fn closeBrackets(input: []const u8, out: []u8) []const u8 {
    var stack: [64]u8 = undefined;
    var depth: usize = 0;
    for (input) |byte| {
        switch (byte) {
            '(' => {
                if (depth < stack.len) stack[depth] = ')';
                depth += 1;
            },
            '[' => {
                if (depth < stack.len) stack[depth] = ']';
                depth += 1;
            },
            ')', ']' => if (depth > 0 and depth <= stack.len and stack[depth - 1] == byte) {
                depth -= 1;
            },
            else => {},
        }
    }
    if (depth == 0 or depth > stack.len or input.len + depth > out.len) return input;
    @memcpy(out[0..input.len], input);
    var i: usize = 0;
    while (i < depth) : (i += 1) out[input.len + i] = stack[depth - 1 - i];
    return out[0 .. input.len + depth];
}

pub fn isCasCommand(input: []const u8) bool {
    return std.mem.startsWith(u8, std.mem.trimStart(u8, input, " "), prefix);
}

/// Translates `input` into Eigenmath text written to `out`. Returns the slice
/// of `out` to run. On `error.Invalid`, `diag` holds a one-line message.
pub fn translate(input: []const u8, out: []u8, diag: *Diagnostic) Error![]const u8 {
    const trimmed = std.mem.trim(u8, input, " ");
    if (!std.mem.startsWith(u8, trimmed, prefix)) {
        if (input.len > out.len) return diag.set("input too long", .{});
        @memcpy(out[0..input.len], input);
        return out[0..input.len];
    }

    const call = trimmed[prefix.len..];
    const open = std.mem.indexOfScalar(u8, call, '(') orelse
        return diag.set("expected cas:name(...)", .{});
    const name = std.mem.trim(u8, call[0..open], " ");
    if (call.len < open + 2 or call[call.len - 1] != ')')
        return diag.set("missing closing )", .{});
    const inside = call[open + 1 .. call.len - 1];

    if (std.mem.eql(u8, name, "solve") or std.mem.eql(u8, name, "polar"))
        return diag.set("cas:{s} must be the whole line", .{name});

    const command = for (commands) |candidate| {
        if (std.mem.eql(u8, candidate.name, name)) break candidate;
    } else return diag.set("unknown command cas:{s}", .{name});

    var args: [5][]const u8 = undefined;
    const count = try splitArgs(inside, &args, diag);

    var writer = std.Io.Writer.fixed(out);
    const ok = switch (command.kind) {
        .f_only => blk: {
            if (count != 1) return diag.set("cas:{s} takes 1 argument", .{name});
            break :blk writer.print("{s}({s})", .{ command.eigenmath_name, args[0] });
        },
        .evaluate => blk: {
            if (count != 1) return diag.set("cas:{s} takes 1 argument", .{name});
            break :blk writer.print("({s})", .{args[0]});
        },
        .f_var => blk: {
            if (count < 1 or count > 2) return diag.set("cas:{s}(f, x)", .{name});
            const variable = if (count == 2) args[1] else "x";
            try checkVariable(variable, diag);
            break :blk writer.print("{s}({s},{s})", .{ command.eigenmath_name, args[0], variable });
        },
        .subst => blk: {
            if (count != 3) return diag.set("cas:subst(expr, x, value)", .{});
            try checkVariable(args[1], diag);
            break :blk writer.print("eval({s},{s},{s})", .{ args[0], args[1], args[2] });
        },
        .taylor => blk: {
            if (count < 1 or count > 4) return diag.set("cas:taylor(f, x, n, a)", .{});
            const variable = if (count >= 2) args[1] else "x";
            try checkVariable(variable, diag);
            const order = if (count >= 3) args[2] else "5";
            const point = if (count == 4) args[3] else "0";
            break :blk writer.print("taylor({s},{s},{s},{s})", .{ args[0], variable, order, point });
        },
        .defint => blk: {
            if (count != 4) return diag.set("cas:defint(f, x, a, b)", .{});
            try checkVariable(args[1], diag);
            break :blk writer.print("defint({s},{s},{s},{s})", .{ args[0], args[1], args[2], args[3] });
        },
    };
    ok catch return diag.set("input too long", .{});
    return writer.buffered();
}

/// Recognizes `cas:polar(expr)`; returns the expression.
pub fn parsePolar(input: []const u8, diag: *Diagnostic) Error!?[]const u8 {
    const trimmed = std.mem.trim(u8, input, " ");
    if (!std.mem.startsWith(u8, trimmed, prefix)) return null;
    const call = trimmed[prefix.len..];
    const open = std.mem.indexOfScalar(u8, call, '(') orelse return null;
    if (!std.mem.eql(u8, std.mem.trim(u8, call[0..open], " "), "polar")) return null;
    if (call[call.len - 1] != ')') return diag.set("missing closing )", .{});
    var args: [5][]const u8 = undefined;
    const count = try splitArgs(call[open + 1 .. call.len - 1], &args, diag);
    if (count != 1) return diag.set("cas:polar(z)", .{});
    return args[0];
}

pub const SolveRequest = struct {
    /// An equation `a = b` or an expression taken to equal 0.
    expression: []const u8,
    variable: []const u8,
};

/// Recognizes `cas:solve(equation[, x])`. Solving needs several Eigenmath
/// runs, so it is not translated to one input line; see solve.zig.
pub fn parseSolve(input: []const u8, diag: *Diagnostic) Error!?SolveRequest {
    const trimmed = std.mem.trim(u8, input, " ");
    if (!std.mem.startsWith(u8, trimmed, prefix)) return null;
    const call = trimmed[prefix.len..];
    const open = std.mem.indexOfScalar(u8, call, '(') orelse return null;
    if (!std.mem.eql(u8, std.mem.trim(u8, call[0..open], " "), "solve")) return null;
    if (call[call.len - 1] != ')') return diag.set("missing closing )", .{});
    var args: [5][]const u8 = undefined;
    const count = try splitArgs(call[open + 1 .. call.len - 1], &args, diag);
    if (count > 2) return diag.set("cas:solve(equation, x)", .{});
    const variable = if (count == 2) args[1] else "x";
    try checkVariable(variable, diag);
    return .{ .expression = args[0], .variable = variable };
}

/// Splits on top-level commas (not inside parentheses or brackets).
fn splitArgs(text: []const u8, args: *[5][]const u8, diag: *Diagnostic) Error!usize {
    var count: usize = 0;
    var depth: i32 = 0;
    var start: usize = 0;
    for (text, 0..) |byte, i| {
        switch (byte) {
            '(', '[' => depth += 1,
            ')', ']' => {
                depth -= 1;
                if (depth < 0) return diag.set("unbalanced )", .{});
            },
            ',' => if (depth == 0) {
                if (count == args.len) return diag.set("too many arguments", .{});
                args[count] = std.mem.trim(u8, text[start..i], " ");
                count += 1;
                start = i + 1;
            },
            else => {},
        }
    }
    if (depth != 0) return diag.set("unbalanced (", .{});
    if (count == args.len) return diag.set("too many arguments", .{});
    args[count] = std.mem.trim(u8, text[start..], " ");
    count += 1;
    for (args[0..count]) |arg| {
        if (arg.len == 0) return diag.set("empty argument", .{});
    }
    return count;
}

fn isIdentifier(text: []const u8) bool {
    if (text.len == 0 or !std.ascii.isAlphabetic(text[0])) return false;
    for (text[1..]) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
    }
    return true;
}

pub fn checkVariable(variable: []const u8, diag: *Diagnostic) Error!void {
    if (!isIdentifier(variable))
        return diag.set("'{s}' is not a variable name", .{variable});
    if (variable.len == 1) {
        if (std.ascii.isUpper(variable[0]))
            return diag.set("{s} is a value register; use a lowercase symbol", .{variable});
        if (eigenmath.isBound(variable))
            return diag.set("{s} holds a value; clear it first", .{variable});
        return;
    }
    if (eigenmath.isBound(variable))
        return diag.set("{s} holds a value; clear it first", .{variable});
}

// ---- tests ---------------------------------------------------------------

fn expectTranslation(input: []const u8, expected: []const u8) !void {
    var out: [eigenmath.max_input + 1]u8 = undefined;
    var diag: Diagnostic = .{};
    const got = try translate(input, &out, &diag);
    try std.testing.expectEqualStrings(expected, got);
}

fn expectInvalid(input: []const u8, message_part: []const u8) !void {
    var out: [eigenmath.max_input + 1]u8 = undefined;
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.Invalid, translate(input, &out, &diag));
    try std.testing.expect(std.mem.indexOf(u8, diag.text(), message_part) != null);
}

fn freshEngine() !void {
    try eigenmath.init();
    eigenmath.reset();
}

test "non-cas input passes through" {
    try freshEngine();
    try expectTranslation("a=3", "a=3");
    try expectTranslation("x^2+2*x+1", "x^2+2*x+1");
}

test "cas commands translate to eigenmath" {
    try freshEngine();
    try expectTranslation("cas:simplify(x^2+x^2)", "simplify(x^2+x^2)");
    try expectTranslation("cas:diff(x^2*sin(x),x)", "d(x^2*sin(x),x)");
    try expectTranslation("cas:diff(f(a,b),y)", "d(f(a,b),y)");
    try expectTranslation("cas:integral(x^2)", "integral(x^2,x)");
    try expectTranslation("cas:expand((x+1)^3)", "((x+1)^3)");
    try expectTranslation("cas:subst(x^2, x, 3)", "eval(x^2,x,3)");
    try expectTranslation("cas:taylor(sin(x))", "taylor(sin(x),x,5,0)");
    try expectTranslation("cas:taylor(exp(t),t,3,1)", "taylor(exp(t),t,3,1)");
    try expectTranslation("cas:defint(x^2,x,0,1)", "defint(x^2,x,0,1)");
    var diag: Diagnostic = .{};
    const request = (try parseSolve("cas:solve(x^2=4)", &diag)).?;
    try std.testing.expectEqualStrings("x^2=4", request.expression);
    try std.testing.expectEqualStrings("x", request.variable);
    try expectInvalid("cas:solve(x^2-4)", "whole line");
    try expectTranslation("cas:float(pi)", "float(pi)");
}

test "variable rule: registers and bound names are rejected" {
    try freshEngine();
    try expectInvalid("cas:diff(A^2,A)", "value register");
    try expectInvalid("cas:diff(x^2,2)", "not a variable");
    var result: eigenmath.Result = .{};
    eigenmath.run("rate=5", &result);
    try expectInvalid("cas:diff(t*rate,rate)", "holds a value");
    eigenmath.run("x=3", &result);
    try expectInvalid("cas:integral(x^2,x)", "holds a value");
    try expectTranslation("cas:diff(t^2,newvar)", "d(t^2,newvar)");
    eigenmath.reset();
    try expectTranslation("cas:integral(x^2,x)", "integral(x^2,x)");
}

test "malformed commands give messages" {
    try freshEngine();
    try expectInvalid("cas:nothing(x)", "unknown command");
    try expectInvalid("cas:diff(x^2,x", "missing closing");
    try expectInvalid("cas:diff()", "empty argument");
    try expectInvalid("cas:simplify(a,b)", "1 argument");
    try expectInvalid("cas:diff((x,x)", "unbalanced");
}

test "translated commands evaluate" {
    try freshEngine();
    var out: [eigenmath.max_input + 1]u8 = undefined;
    var diag: Diagnostic = .{};
    var result: eigenmath.Result = .{};
    eigenmath.run(try translate("cas:diff(x^2*sin(x),x)", &out, &diag), &result);
    try std.testing.expectEqualStrings("x^2 cos(x) + 2 x sin(x)", result.text());
    eigenmath.run(try translate("cas:integral(x^2)", &out, &diag), &result);
    try std.testing.expectEqualStrings("1/3 x^3", result.text());
    eigenmath.run(try translate("cas:subst(x^2+1, x, 3)", &out, &diag), &result);
    try std.testing.expectEqualStrings("10", result.text());
    eigenmath.run(try translate("cas:expand((x+1)^3)", &out, &diag), &result);
    try std.testing.expectEqualStrings("x^3 + 3 x^2 + 3 x + 1", result.text());
    eigenmath.run(try translate("cas:roots(x^2-4)", &out, &diag), &result);
    try std.testing.expectEqualStrings("(-2,2)", result.text());
    eigenmath.run(try translate("cas:defint(x^2,x,0,1)", &out, &diag), &result);
    try std.testing.expectEqualStrings("1/3", result.text());
}

test "missing closing brackets are added" {
    var out: [64]u8 = undefined;
    try std.testing.expectEqualStrings("cas:diff(x^2,x)", closeBrackets("cas:diff(x^2,x", &out));
    try std.testing.expectEqualStrings("sin(2*(3+4))", closeBrackets("sin(2*(3+4", &out));
    try std.testing.expectEqualStrings("a[1]", closeBrackets("a[1", &out));
    try std.testing.expectEqualStrings("f([1,(2)])", closeBrackets("f([1,(2", &out));
    // balanced, empty and surplus closers are left alone
    try std.testing.expectEqualStrings("(1+2)", closeBrackets("(1+2)", &out));
    try std.testing.expectEqualStrings("", closeBrackets("", &out));
    try std.testing.expectEqualStrings("1+2)", closeBrackets("1+2)", &out));
}
