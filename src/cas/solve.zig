//! `cas:solve(equation, x)`: Eigenmath has no solver, only `roots` (rational
//! roots of polynomials), so this builds one from Eigenmath's algebra.
//!
//! Strategy, for `f = lhs - rhs`:
//!  1. If `f` contains one kind of invertible call whose argument holds x
//!     (sin, cos, tan, exp, log, sqrt, ...), replace that call by a fresh
//!     symbol u, solve the polynomial in u, map each root through the inverse
//!     function, and solve `argument = inverse(root)` again (recursively).
//!  2. A polynomial is solved exactly up to degree 2 (the formula works with
//!     symbolic coefficients too). Even polynomials (x^4 - 5 x^2 + 4) are
//!     solved in x^2. Otherwise `roots` finds the rational roots, they are
//!     divided out, and the rest is solved exactly; when that is not possible
//!     `nroots` gives decimals.
//!  3. Equations the algebra cannot invert (cos(x) = x) fall back to a numeric
//!     scan for real roots in [-30, 30].
//!  4. Every candidate is checked by substituting it back into `f`, which
//!     drops extraneous roots such as sqrt(x) = -2 giving x = 4.
//! Trigonometric answers are principal values (sin and cos give both solutions
//! in one period), not the full periodic family.

const std = @import("std");
const eigenmath = @import("eigenmath.zig");

const max_solutions = 8;
const max_text = 160;
const max_depth = 3;

const Solutions = struct {
    items: [max_solutions][max_text]u8 = undefined,
    lens: [max_solutions]u8 = @splat(0),
    count: usize = 0,

    fn get(self: *const Solutions, i: usize) []const u8 {
        return self.items[i][0..self.lens[i]];
    }

    fn add(self: *Solutions, text: []const u8) void {
        for (0..self.count) |i| {
            if (std.mem.eql(u8, self.get(i), text)) return;
        }
        if (self.count == max_solutions or text.len > max_text) return;
        @memcpy(self.items[self.count][0..text.len], text);
        self.lens[self.count] = @intCast(text.len);
        self.count += 1;
    }

    fn addAll(self: *Solutions, other: *const Solutions) void {
        for (0..other.count) |i| self.add(other.get(i));
    }
};

const Failure = error{Unsolvable};

const Context = struct {
    message: [96]u8 = undefined,
    message_len: usize = 0,
    approximate: bool = false,
    identity: bool = false,

    fn fail(self: *Context, comptime fmt: []const u8, args: anytype) Failure {
        const written = std.fmt.bufPrint(&self.message, fmt, args) catch self.message[0..];
        self.message_len = written.len;
        return error.Unsolvable;
    }
};

/// Runs Eigenmath and copies the result text into `buffer`; null on error.
fn run(source: []const u8, buffer: []u8) ?[]const u8 {
    var result: eigenmath.Result = .{};
    eigenmath.run(source, &result);
    if (result.is_error or result.len == 0 or result.len > buffer.len) return null;
    @memcpy(buffer[0..result.len], result.text());
    return buffer[0..result.len];
}

fn format(buffer: []u8, comptime fmt: []const u8, args: anytype) ?[]const u8 {
    return std.fmt.bufPrint(buffer, fmt, args) catch null;
}

fn isIdentChar(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

fn containsIdent(text: []const u8, name: []const u8) bool {
    var i: usize = 0;
    while (i < text.len) {
        if (std.ascii.isAlphabetic(text[i])) {
            var j = i;
            while (j < text.len and isIdentChar(text[j])) j += 1;
            if (std.mem.eql(u8, text[i..j], name)) return true;
            i = j;
        } else i += 1;
    }
    return false;
}

fn matchingParen(text: []const u8, open: usize) ?usize {
    var depth: usize = 0;
    for (text[open..], open..) |byte, i| {
        if (byte == '(') depth += 1;
        if (byte == ')') {
            depth -= 1;
            if (depth == 0) return i;
        }
    }
    return null;
}

/// Splits `(a,b,c)` into elements; anything else is one element.
fn parseList(text: []const u8, out: *Solutions) void {
    var body = std.mem.trim(u8, text, " ");
    if (body.len >= 2 and body[0] == '(' and matchingParen(body, 0) == body.len - 1) {
        var depth: usize = 0;
        var has_comma = false;
        for (body[1 .. body.len - 1]) |byte| {
            if (byte == '(') depth += 1;
            if (byte == ')') depth -= 1;
            if (byte == ',' and depth == 0) has_comma = true;
        }
        if (has_comma) body = body[1 .. body.len - 1];
    }
    var depth: usize = 0;
    var start: usize = 0;
    for (body, 0..) |byte, i| {
        if (byte == '(') depth += 1;
        if (byte == ')') depth -|= 1;
        if (byte == ',' and depth == 0) {
            out.add(std.mem.trim(u8, body[start..i], " "));
            start = i + 1;
        }
    }
    out.add(std.mem.trim(u8, body[start..], " "));
}

const Inverse = struct {
    name: []const u8,
    /// Printf-style templates for the values of the argument, `{s}` = root.
    values: []const []const u8,
};

const inverses = [_]Inverse{
    .{ .name = "sin", .values = &.{ "arcsin({s})", "pi-arcsin({s})" } },
    .{ .name = "cos", .values = &.{ "arccos({s})", "-arccos({s})" } },
    .{ .name = "tan", .values = &.{"arctan({s})"} },
    .{ .name = "sinh", .values = &.{"arcsinh({s})"} },
    .{ .name = "cosh", .values = &.{ "arccosh({s})", "-arccosh({s})" } },
    .{ .name = "tanh", .values = &.{"arctanh({s})"} },
    .{ .name = "exp", .values = &.{"log({s})"} },
    .{ .name = "log", .values = &.{"exp({s})"} },
    .{ .name = "sqrt", .values = &.{"({s})^2"} },
    .{ .name = "arcsin", .values = &.{"sin({s})"} },
    .{ .name = "arccos", .values = &.{"cos({s})"} },
    .{ .name = "arctan", .values = &.{"tan({s})"} },
};

fn findInverse(name: []const u8) ?Inverse {
    for (inverses) |inv| {
        if (std.mem.eql(u8, inv.name, name)) return inv;
    }
    return null;
}

const Call = struct {
    name: []const u8,
    arg: []const u8,
    /// Whole `name(arg)` text.
    text: []const u8,
};

const Scan = union(enum) {
    none,
    one: Call,
    /// Several different calls on x, or a function this solver cannot invert.
    many,
    unknown: []const u8,
};

/// Finds outermost function calls whose argument contains `v`.
fn scanCalls(f: []const u8, v: []const u8) Scan {
    var found: ?Call = null;
    var i: usize = 0;
    while (i < f.len) {
        if (!std.ascii.isAlphabetic(f[i])) {
            i += 1;
            continue;
        }
        var j = i;
        while (j < f.len and isIdentChar(f[j])) j += 1;
        const name = f[i..j];
        var open = j;
        while (open < f.len and f[open] == ' ') open += 1;
        if (open < f.len and f[open] == '(' and name.len > 1) {
            const close = matchingParen(f, open) orelse return .many;
            const arg = f[open + 1 .. close];
            if (containsIdent(arg, v)) {
                if (findInverse(name) == null) return .{ .unknown = name };
                const call: Call = .{ .name = name, .arg = arg, .text = f[i .. close + 1] };
                if (found) |existing| {
                    if (!std.mem.eql(u8, existing.text, call.text)) return .many;
                } else found = call;
            }
            i = close + 1;
            continue;
        }
        i = j;
    }
    return if (found) |call| .{ .one = call } else .none;
}

fn chooseTemp(f: []const u8, v: []const u8) []const u8 {
    const names = [_][]const u8{ "u", "w", "z", "s", "t", "p", "q" };
    for (names) |name| {
        if (std.mem.eql(u8, name, v) or containsIdent(f, name) or eigenmath.isBound(name)) continue;
        return name;
    }
    return "u";
}

fn replaceAll(buffer: []u8, text: []const u8, needle: []const u8, with: []const u8) ?[]const u8 {
    var len: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        if (std.mem.startsWith(u8, text[i..], needle)) {
            if (len + with.len > buffer.len) return null;
            @memcpy(buffer[len..][0..with.len], with);
            len += with.len;
            i += needle.len;
        } else {
            if (len + 1 > buffer.len) return null;
            buffer[len] = text[i];
            len += 1;
            i += 1;
        }
    }
    return buffer[0..len];
}

fn solveFor(ctx: *Context, f: []const u8, v: []const u8, depth: usize, out: *Solutions) Failure!void {
    if (depth > max_depth) return ctx.fail("too deeply nested to solve", .{});
    switch (scanCalls(f, v)) {
        .none => try polySolve(ctx, f, v, out),
        .many => return ctx.fail("several different functions of {s}", .{v}),
        .unknown => |name| return ctx.fail("cannot invert {s}()", .{name}),
        .one => |call| {
            const inverse = findInverse(call.name).?;
            const temp = chooseTemp(f, v);
            var substituted_buf: [eigenmath.max_input]u8 = undefined;
            const substituted = replaceAll(&substituted_buf, f, call.text, temp) orelse
                return ctx.fail("expression too long", .{});
            if (containsIdent(substituted, v)) return ctx.fail("cannot isolate {s}", .{v});

            var roots: Solutions = .{};
            try polySolve(ctx, substituted, temp, &roots);
            for (0..roots.count) |r| {
                const root = roots.get(r);
                for (inverse.values) |template| {
                    var value_src: [eigenmath.max_input]u8 = undefined;
                    const src = expandTemplate(&value_src, template, root) orelse continue;
                    var value_buf: [max_text]u8 = undefined;
                    const value = run(src, &value_buf) orelse continue;
                    if (std.mem.eql(u8, call.arg, v)) {
                        out.add(value);
                        continue;
                    }
                    var equation_buf: [eigenmath.max_input]u8 = undefined;
                    const equation = format(&equation_buf, "({s})-({s})", .{ call.arg, value }) orelse continue;
                    try solveFor(ctx, equation, v, depth + 1, out);
                }
            }
        },
    }
}

fn expandTemplate(buffer: []u8, template: []const u8, root: []const u8) ?[]const u8 {
    var wrapped: [max_text + 2]u8 = undefined;
    const arg = format(&wrapped, "({s})", .{root}) orelse return null;
    const marker = "{s}";
    var len: usize = 0;
    var i: usize = 0;
    while (i < template.len) {
        if (std.mem.startsWith(u8, template[i..], marker)) {
            if (len + arg.len > buffer.len) return null;
            @memcpy(buffer[len..][0..arg.len], arg);
            len += arg.len;
            i += marker.len;
        } else {
            if (len + 1 > buffer.len) return null;
            buffer[len] = template[i];
            len += 1;
            i += 1;
        }
    }
    return buffer[0..len];
}

/// Solves a polynomial (or rational function) in `v`.
fn polySolve(ctx: *Context, expression: []const u8, v: []const u8, out: *Solutions) Failure!void {
    var numerator_buf: [eigenmath.max_input]u8 = undefined;
    var cmd_buf: [eigenmath.max_input]u8 = undefined;
    const numerator = blk: {
        const cmd = format(&cmd_buf, "numerator({s})", .{expression}) orelse
            return ctx.fail("expression too long", .{});
        break :blk run(cmd, &numerator_buf) orelse expression;
    };

    // Successive derivatives; the first one that is 0 gives the degree.
    const max_degree = 6;
    var derivatives: [max_degree + 2][eigenmath.max_input]u8 = undefined;
    var derivative_lens: [max_degree + 2]usize = undefined;
    @memcpy(derivatives[0][0..numerator.len], numerator);
    derivative_lens[0] = numerator.len;
    var degree: usize = 0;
    var k: usize = 1;
    while (true) : (k += 1) {
        if (k == derivatives.len) return ctx.fail("not a polynomial in {s} (or degree above 6)", .{v});
        const cmd = format(&cmd_buf, "d({s},{s})", .{ derivatives[k - 1][0..derivative_lens[k - 1]], v }) orelse
            return ctx.fail("expression too long", .{});
        const text = run(cmd, &derivatives[k]) orelse return ctx.fail("not a polynomial in {s}", .{v});
        derivative_lens[k] = text.len;
        if (std.mem.eql(u8, text, "0")) {
            degree = k - 1;
            break;
        }
    }

    if (degree == 0) {
        if (std.mem.eql(u8, numerator, "0")) {
            ctx.identity = true;
            return ctx.fail("true for every {s}", .{v});
        }
        return; // a nonzero constant has no solutions
    }

    // Coefficients c_j = (j-th derivative at 0) / j!
    var coeff: [max_degree + 1][max_text]u8 = undefined;
    var coeff_len: [max_degree + 1]usize = undefined;
    var have_coeffs = true;
    const factorial = [_][]const u8{ "1", "1", "2", "6", "24", "120", "720" };
    for (0..degree + 1) |j| {
        const cmd = format(&cmd_buf, "eval({s},{s},0)/{s}", .{
            derivatives[j][0..derivative_lens[j]], v, factorial[j],
        }) orelse {
            have_coeffs = false;
            break;
        };
        const text = run(cmd, &coeff[j]) orelse {
            have_coeffs = false;
            break;
        };
        coeff_len[j] = text.len;
    }

    if (have_coeffs and degree <= 2) {
        const c0 = coeff[0][0..coeff_len[0]];
        const c1 = coeff[1][0..coeff_len[1]];
        var solution: [max_text]u8 = undefined;
        if (degree == 1) {
            const cmd = format(&cmd_buf, "-({s})/({s})", .{ c0, c1 }).?;
            if (run(cmd, &solution)) |text| {
                out.add(text);
                return;
            }
        } else {
            const c2 = coeff[2][0..coeff_len[2]];
            var done = true;
            for ([_][]const u8{ "+", "-" }) |sign| {
                const cmd = format(
                    &cmd_buf,
                    "simplify((-({s}){s}sqrt(({s})^2-4*({s})*({s})))/(2*({s})))",
                    .{ c1, sign, c1, c2, c0, c2 },
                ) orelse {
                    done = false;
                    break;
                };
                if (run(cmd, &solution)) |text| out.add(text) else done = false;
            }
            if (done) return;
        }
    }

    // Only even powers (x^4 - 5 x^2 + 4): solve in w = x^2, then x = +-sqrt(w).
    if (have_coeffs and degree >= 4 and degree % 2 == 0 and onlyEvenPowers(&coeff, &coeff_len, degree)) blk: {
        var reduced_buf: [eigenmath.max_input]u8 = undefined;
        const w = chooseTemp(numerator, v);
        var len: usize = 0;
        var j: usize = 0;
        while (j <= degree) : (j += 2) {
            const term = format(reduced_buf[len..], "{s}({s})*{s}^{d}", .{
                if (j == 0) "" else "+", coeff[j][0..coeff_len[j]], w, j / 2,
            }) orelse break :blk;
            len += term.len;
        }
        var w_roots: Solutions = .{};
        try polySolve(ctx, reduced_buf[0..len], w, &w_roots);
        for (0..w_roots.count) |r| {
            var sign_buf: [max_text]u8 = undefined;
            const cmd = format(&cmd_buf, "simplify(sqrt({s}))", .{w_roots.get(r)}) orelse continue;
            const root = run(cmd, &sign_buf) orelse continue;
            out.add(root);
            const neg = format(&cmd_buf, "simplify(-sqrt({s}))", .{w_roots.get(r)}) orelse continue;
            var neg_buf: [max_text]u8 = undefined;
            if (run(neg, &neg_buf)) |text| out.add(text);
        }
        return;
    }

    // Exact rational roots; divide them out and solve what is left exactly.
    var local: Solutions = .{};
    var roots_buf: [eigenmath.max_result]u8 = undefined;
    if (format(&cmd_buf, "roots({s},{s})", .{ numerator, v })) |cmd| {
        if (run(cmd, &roots_buf)) |text| parseList(text, &local);
    }
    if (have_coeffs and local.count > 0 and local.count < degree) deflate: {
        // Synthetic division by (v - root) for each root found.
        var cur = coeff;
        var cur_len = coeff_len;
        var m = degree;
        for (0..local.count) |r| {
            var next: [max_degree + 1][max_text]u8 = undefined;
            var next_len: [max_degree + 1]usize = undefined;
            @memcpy(next[m - 1][0..cur_len[m]], cur[m][0..cur_len[m]]);
            next_len[m - 1] = cur_len[m];
            var j = m - 1;
            while (j >= 1) : (j -= 1) {
                const cmd = format(&cmd_buf, "simplify(({s})+({s})*({s}))", .{
                    cur[j][0..cur_len[j]], local.get(r), next[j][0..next_len[j]],
                }) orelse break :deflate;
                const text = run(cmd, &next[j - 1]) orelse break :deflate;
                next_len[j - 1] = text.len;
            }
            cur = next;
            cur_len = next_len;
            m -= 1;
        }
        var rest: [eigenmath.max_input]u8 = undefined;
        var len: usize = 0;
        for (0..m + 1) |j| {
            const term = format(rest[len..], "{s}({s})*{s}^{d}", .{
                if (j == 0) "" else "+", cur[j][0..cur_len[j]], v, j,
            }) orelse break :deflate;
            len += term.len;
        }
        var remaining: Solutions = .{};
        try polySolve(ctx, rest[0..len], v, &remaining);
        local.addAll(&remaining);
    }
    if (local.count < degree) {
        // Not everything found exactly: decimals for all roots.
        if (format(&cmd_buf, "nroots({s},{s})", .{ numerator, v })) |cmd| {
            if (run(cmd, &roots_buf)) |text| {
                local = .{};
                parseList(text, &local);
                ctx.approximate = true;
            }
        }
    }
    out.addAll(&local);
}

fn onlyEvenPowers(coeff: *const [7][max_text]u8, coeff_len: *const [7]usize, degree: usize) bool {
    var j: usize = 1;
    while (j < degree) : (j += 2) {
        if (!std.mem.eql(u8, coeff[j][0..coeff_len[j]], "0")) return false;
    }
    return true;
}

/// Parses Eigenmath's float output: `0.5`, `1.5e-7`, or `-8.47007 10^(-5)`.
fn parseNumber(text: []const u8) ?f64 {
    var mantissa = text;
    var exponent: f64 = 0;
    if (std.mem.indexOf(u8, text, "10^(")) |at| {
        if (text[text.len - 1] != ')') return null;
        mantissa = std.mem.trim(u8, text[0..at], " ");
        const power = std.fmt.parseFloat(f64, text[at + 4 .. text.len - 1]) catch return null;
        exponent = power;
    }
    const base = std.fmt.parseFloat(f64, mantissa) catch return null;
    const value = base * std.math.pow(f64, 10, exponent);
    return if (std.math.isFinite(value)) value else null;
}

/// f(v = x) as a number, or null (complex, undefined, symbolic).
fn sample(f: []const u8, v: []const u8, x: f64) ?f64 {
    var cmd_buf: [eigenmath.max_input]u8 = undefined;
    var out_buf: [64]u8 = undefined;
    const cmd = format(&cmd_buf, "float(eval({s},{s},{d}))", .{ f, v, x }) orelse return null;
    return parseNumber(run(cmd, &out_buf) orelse return null);
}

/// Last resort for equations the algebra cannot invert (cos(x) = x): looks for
/// sign changes of f over [-30, 30] and refines each by bisection. Finds real
/// roots only, and can miss roots that touch zero without crossing.
fn numericSolve(f: []const u8, v: []const u8, out: *Solutions) void {
    const lo: f64 = -30;
    const steps: usize = 240;
    const width: f64 = 60.0 / @as(f64, @floatFromInt(steps));
    var previous_x = lo;
    var previous = sample(f, v, lo);
    var i: usize = 1;
    while (i <= steps and out.count < max_solutions) : (i += 1) {
        const x = lo + width * @as(f64, @floatFromInt(i));
        const current = sample(f, v, x);
        defer {
            previous_x = x;
            previous = current;
        }
        const fa = previous orelse continue;
        const fb = current orelse continue;
        if (fa == 0) {
            addNumber(out, previous_x);
            continue;
        }
        if (fa * fb > 0) continue;
        var a = previous_x;
        var b = x;
        var fa_cur = fa;
        for (0..45) |_| {
            const mid = (a + b) / 2;
            const fm = sample(f, v, mid) orelse break;
            if ((fm < 0) == (fa_cur < 0)) {
                a = mid;
                fa_cur = fm;
            } else b = mid;
        }
        // A sign change across a pole (1/x) is not a root.
        const root = (a + b) / 2;
        if (sample(f, v, root)) |value| {
            if (@abs(value) < 1e-3) addNumber(out, root);
        }
    }
}

fn addNumber(out: *Solutions, value: f64) void {
    var buf: [48]u8 = undefined;
    const rounded = @round(value * 1e6) / 1e6;
    const text = format(&buf, "{d}", .{if (rounded == 0) 0 else rounded}) orelse return;
    out.add(text);
}

/// Index of a top-level `=` that is not part of ==, <=, >=, !=.
fn findEquals(text: []const u8) ?usize {
    var depth: usize = 0;
    for (text, 0..) |byte, i| {
        switch (byte) {
            '(', '[' => depth += 1,
            ')', ']' => depth -|= 1,
            '=' => if (depth == 0) {
                const before: u8 = if (i > 0) text[i - 1] else ' ';
                const after: u8 = if (i + 1 < text.len) text[i + 1] else ' ';
                if (before != '=' and before != '<' and before != '>' and before != '!' and after != '=') return i;
            },
            else => {},
        }
    }
    return null;
}

/// Solves `expression` (an equation `a = b`, or an expression equal to 0) for
/// `variable`. The result is a single value or an Eigenmath-style vector
/// `(a,b,...)`.
pub fn solve(expression: []const u8, variable: []const u8, result: *eigenmath.Result) void {
    var ctx: Context = .{};
    var f_buf: [eigenmath.max_input]u8 = undefined;
    const f = blk: {
        if (findEquals(expression)) |at| {
            break :blk format(&f_buf, "({s})-({s})", .{
                std.mem.trim(u8, expression[0..at], " "),
                std.mem.trim(u8, expression[at + 1 ..], " "),
            }) orelse {
                result.setText("expression too long", true);
                return;
            };
        }
        break :blk expression;
    };

    if (!containsIdent(f, variable)) {
        var message: [64]u8 = undefined;
        result.setText(format(&message, "no {s} in the equation", .{variable}) orelse "no variable", true);
        return;
    }

    var candidates: Solutions = .{};
    solveFor(&ctx, f, variable, 0, &candidates) catch {
        if (!ctx.identity) {
            // The algebra cannot do it: look for real roots numerically.
            numericSolve(f, variable, &candidates);
            ctx.approximate = true;
        }
        if (candidates.count == 0) {
            result.setText(ctx.message[0..ctx.message_len], true);
            return;
        }
    };

    // Keep only candidates that satisfy the equation.
    var kept: Solutions = .{};
    const tolerance: f64 = if (ctx.approximate) 1e-3 else 1e-6;
    for (0..candidates.count) |i| {
        const candidate = candidates.get(i);
        var cmd_buf: [eigenmath.max_input]u8 = undefined;
        var residual_buf: [64]u8 = undefined;
        const cmd = format(&cmd_buf, "float(abs(eval({s},{s},{s})))", .{ f, variable, candidate }) orelse {
            kept.add(candidate); // too long to check
            continue;
        };
        const residual = run(cmd, &residual_buf) orelse continue; // evaluation failed: not a solution
        const value = parseNumber(residual) orelse {
            kept.add(candidate); // symbolic parameters: cannot check numerically
            continue;
        };
        if (value <= tolerance) kept.add(candidate);
    }

    var len: usize = 0;
    const buffer = &result.buffer;
    if (kept.count == 0) {
        result.setText("no solutions found", false);
        return;
    }
    const wrap = kept.count > 1;
    if (wrap) {
        buffer[0] = '(';
        len = 1;
    }
    for (0..kept.count) |i| {
        const text = kept.get(i);
        const need = text.len + 2;
        if (len + need > buffer.len) break;
        if (i > 0) {
            buffer[len] = ',';
            len += 1;
        }
        @memcpy(buffer[len..][0..text.len], text);
        len += text.len;
    }
    if (wrap) {
        buffer[len] = ')';
        len += 1;
    }
    result.len = len;
    result.is_error = false;
}

// ---- tests ---------------------------------------------------------------

fn fresh() !void {
    try eigenmath.init();
    eigenmath.reset();
}

fn expectSolve(expression: []const u8, variable: []const u8, expected: []const u8) !void {
    try fresh();
    var result: eigenmath.Result = .{};
    solve(expression, variable, &result);
    try std.testing.expectEqualStrings(expected, result.text());
    try std.testing.expect(!result.is_error);
}

test "solves polynomials exactly" {
    try expectSolve("x^2-4", "x", "(2,-2)");
    try expectSolve("2*x+3=0", "x", "-3/2");
    try expectSolve("x^2=y", "x", "(y^(1/2),-y^(1/2))");
}

test "solves irrational and complex roots exactly" {
    try fresh();
    var result: eigenmath.Result = .{};
    solve("x^2-2", "x", &result);
    try std.testing.expect(!result.is_error);
    try std.testing.expect(std.mem.indexOf(u8, result.text(), "2^(1/2)") != null);
    solve("x^2+1", "x", &result);
    try std.testing.expect(std.mem.indexOf(u8, result.text(), "i") != null);
}

test "symbolic quadratic gives the formula" {
    try fresh();
    var result: eigenmath.Result = .{};
    solve("a*x^2+b*x+c", "x", &result);
    try std.testing.expect(!result.is_error);
    try std.testing.expect(std.mem.indexOf(u8, result.text(), "b^2") != null);
}

test "solves non-polynomial equations" {
    try fresh();
    var result: eigenmath.Result = .{};
    solve("cos(x)=1/2", "x", &result);
    try std.testing.expect(!result.is_error);
    try std.testing.expect(std.mem.indexOf(u8, result.text(), "pi") != null);
    solve("exp(x)=2", "x", &result);
    try std.testing.expectEqualStrings("log(2)", result.text());
    solve("sqrt(x)-2", "x", &result);
    try std.testing.expectEqualStrings("4", result.text());
    solve("1/x=2", "x", &result);
    try std.testing.expectEqualStrings("1/2", result.text());
    solve("2*sin(x)^2-1", "x", &result);
    try std.testing.expect(!result.is_error);
}

test "drops extraneous roots" {
    try expectSolve("sqrt(x)=-2", "x", "no solutions found");
}

test "reports what it cannot do" {
    try fresh();
    var result: eigenmath.Result = .{};
    solve("x+1", "y", &result);
    try std.testing.expect(result.is_error);
}

test "solves for one variable in terms of another" {
    try expectSolve("y=2*x+1", "x", "1/2 y - 1/2");
    try expectSolve("x^2=y", "x", "(y^(1/2),-y^(1/2))");
    try expectSolve("exp(x)=y", "x", "log(y)");
}

test "cubics deflate to exact roots" {
    try fresh();
    var result: eigenmath.Result = .{};
    solve("x^3-8", "x", &result);
    try std.testing.expect(!result.is_error);
    try std.testing.expect(std.mem.startsWith(u8, result.text(), "(2,"));
    try std.testing.expect(std.mem.indexOf(u8, result.text(), "i") != null);
}

test "even polynomials solve in x squared" {
    try fresh();
    var result: eigenmath.Result = .{};
    solve("x^4-5*x^2+4", "x", &result);
    try std.testing.expect(!result.is_error);
    try std.testing.expectEqualStrings("(2,-2,1,-1)", result.text());
}

test "numeric fallback finds cos(x) = x" {
    try fresh();
    var result: eigenmath.Result = .{};
    solve("cos(x)=x", "x", &result);
    try std.testing.expect(!result.is_error);
    try std.testing.expectEqualStrings("0.739085", result.text());
    solve("sin(x)+cos(x)", "x", &result);
    try std.testing.expect(!result.is_error);
}
