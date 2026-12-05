//! `cas:polar(z)`: shows a complex value as `r <angle> theta`, with theta in
//! the calculator's angle unit (radians or degrees).

const std = @import("std");
const eigenmath = @import("eigenmath.zig");
const text = @import("../ui/text.zig");

fn evaluate(source: []const u8, out: *eigenmath.Result) bool {
    eigenmath.run(source, out);
    return !out.is_error and out.len > 0;
}

pub fn polar(expression: []const u8, degrees: bool, result: *eigenmath.Result) void {
    var cmd: [eigenmath.max_input]u8 = undefined;
    var magnitude: eigenmath.Result = .{};
    var angle: eigenmath.Result = .{};

    const abs_cmd = std.fmt.bufPrint(&cmd, "abs({s})", .{expression}) catch {
        result.setText("expression too long", true);
        return;
    };
    if (!evaluate(abs_cmd, &magnitude)) {
        result.* = magnitude;
        if (!result.is_error) result.setText("no value", true);
        return;
    }
    const arg_cmd = (if (degrees)
        std.fmt.bufPrint(&cmd, "simplify(arg({s})*180/pi)", .{expression})
    else
        std.fmt.bufPrint(&cmd, "arg({s})", .{expression})) catch {
        result.setText("expression too long", true);
        return;
    };
    if (!evaluate(arg_cmd, &angle)) {
        result.* = angle;
        if (!result.is_error) result.setText("no value", true);
        return;
    }
    // Eigenmath reports the arg of a negative real as -pi; use the usual +pi.
    var angle_text: []const u8 = angle.text();
    if (std.mem.eql(u8, angle_text, "-pi")) angle_text = "pi";
    if (std.mem.eql(u8, angle_text, "-180")) angle_text = "180";
    var out: [eigenmath.max_result]u8 = undefined;
    const joined = std.fmt.bufPrint(&out, "{s}{c}{s}", .{ magnitude.text(), text.angle_char, angle_text }) catch {
        result.setText("result too long", true);
        return;
    };
    result.setText(joined, false);
}

fn expectPolar(expression: []const u8, degrees: bool, expected: []const u8) !void {
    try eigenmath.init();
    eigenmath.reset();
    var result: eigenmath.Result = .{};
    polar(expression, degrees, &result);
    try std.testing.expect(!result.is_error);
    try std.testing.expectEqualStrings(expected, result.text());
}

test "polar form in radians and degrees" {
    try expectPolar("1+i", false, "2^(1/2)\x111/4 pi");
    try expectPolar("1+i", true, "2^(1/2)\x1145");
    try expectPolar("-3", true, "3\x11180");
}

test "cis follows the angle unit" {
    try eigenmath.init();
    eigenmath.reset();
    var result: eigenmath.Result = .{};
    eigenmath.setAngleDegrees(true);
    eigenmath.run("cis(90)", &result);
    try std.testing.expectEqualStrings("i", result.text());
    eigenmath.setAngleDegrees(false);
    eigenmath.run("cis(pi)", &result);
    try std.testing.expectEqualStrings("-1", result.text());
    eigenmath.run("cis(x)", &result);
    try std.testing.expectEqualStrings("exp(i x)", result.text());
}
