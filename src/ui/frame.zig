//! Modifier border: a ring around the whole LCD that shows which of
//! SHIFT (orange), ALPHA (light blue) and CTRL (light green) are active.
//! Several active modifiers split the ring into equal clockwise segments
//! starting at the top-left, in the order shift, alpha, ctrl.

const std = @import("std");
const surface = @import("../display/surface.zig");
const modifiers = @import("../calc/modifiers.zig");

pub const shift_color = surface.Color.rgb(255, 150, 40);
pub const alpha_color = surface.Color.rgb(120, 200, 255);
pub const ctrl_color = surface.Color.rgb(130, 230, 140);

/// Pixels reserved for the ring; content is laid out inside it.
pub const reserved = 4;
/// Ring thickness for one-shot modifiers; locks use the full reserved width.
pub const normal_thickness = 3;

pub const Colors = struct {
    items: [3]surface.Color = undefined,
    count: usize = 0,

    fn add(self: *Colors, color: surface.Color) void {
        self.items[self.count] = color;
        self.count += 1;
    }
};

pub fn activeColors(state: modifiers.State) Colors {
    var colors: Colors = .{};
    if (state.shift != .off) colors.add(shift_color);
    if (state.alpha != .off) colors.add(alpha_color);
    if (state.ctrl) colors.add(ctrl_color);
    return colors;
}

pub fn thickness(state: modifiers.State) i32 {
    return if (state.anyLocked()) reserved else normal_thickness;
}

/// Color of the ring pixel at (x, y) on a width x height display.
pub fn ringColor(colors: Colors, x: i32, y: i32, width: i32, height: i32) surface.Color {
    // Distance along the perimeter, clockwise from the top-left corner,
    // measured on the nearest edge.
    const top_row = y;
    const bottom_row = height - 1 - y;
    const right_col = width - 1 - x;
    const min_edge = @min(@min(top_row, bottom_row), @min(x, right_col));
    const pos: i32 = if (min_edge == top_row)
        x
    else if (min_edge == right_col)
        width + y
    else if (min_edge == bottom_row)
        width + height + (width - 1 - x)
    else
        2 * width + height + (height - 1 - y);
    const perimeter = 2 * (width + height);
    const segment: usize = @intCast(@divTrunc(pos * @as(i32, @intCast(colors.count)), perimeter));
    return colors.items[@min(segment, colors.count - 1)];
}

pub fn draw(display: *surface.Surface, state: modifiers.State, background: surface.Color) void {
    const colors = activeColors(state);
    const ring = thickness(state);
    var y: i32 = 0;
    while (y < display.height) : (y += 1) {
        var x: i32 = 0;
        while (x < display.width) : (x += 1) {
            const edge = @min(@min(y, display.height - 1 - y), @min(x, display.width - 1 - x));
            if (edge >= reserved) {
                // Skip the interior quickly: jump to the right-hand ring.
                x = display.width - reserved - 1;
                continue;
            }
            const color = if (colors.count > 0 and edge < ring)
                ringColor(colors, x, y, display.width, display.height)
            else
                background;
            display.drawPixel(.{ .x = x, .y = y }, color);
        }
    }
}

fn testSurface(pixels: []u16) surface.Surface {
    var display = surface.Surface.init(pixels);
    display.width = 40;
    display.height = 30;
    return display;
}

test "one modifier paints the whole ring in its color" {
    var pixels: [40 * 30]u16 = undefined;
    var display = testSurface(&pixels);
    display.clear(surface.Color.rgb(0, 0, 0));
    var state: modifiers.State = .{};
    state.press(.shift);
    draw(&display, state, surface.Color.rgb(0, 0, 0));
    try std.testing.expectEqual(shift_color.rgb565(), display.pixel(.{ .x = 0, .y = 0 }).?);
    try std.testing.expectEqual(shift_color.rgb565(), display.pixel(.{ .x = 39, .y = 29 }).?);
    try std.testing.expectEqual(shift_color.rgb565(), display.pixel(.{ .x = 2, .y = 15 }).?);
    // inside the ring is untouched
    try std.testing.expectEqual(surface.Color.rgb(0, 0, 0).rgb565(), display.pixel(.{ .x = 10, .y = 10 }).?);
}

test "no modifier clears the ring" {
    var pixels: [40 * 30]u16 = undefined;
    var display = testSurface(&pixels);
    display.clear(surface.Color.rgb(9, 9, 9));
    draw(&display, .{}, surface.Color.rgb(1, 2, 3));
    try std.testing.expectEqual(surface.Color.rgb(1, 2, 3).rgb565(), display.pixel(.{ .x = 0, .y = 0 }).?);
}

test "two modifiers split the ring in order starting top-left" {
    var pixels: [40 * 30]u16 = undefined;
    var display = testSurface(&pixels);
    display.clear(surface.Color.rgb(0, 0, 0));
    var state: modifiers.State = .{};
    state.press(.shift);
    state.press(.alpha);
    draw(&display, state, surface.Color.rgb(0, 0, 0));
    try std.testing.expectEqual(shift_color.rgb565(), display.pixel(.{ .x = 1, .y = 0 }).?);
    try std.testing.expectEqual(alpha_color.rgb565(), display.pixel(.{ .x = 38, .y = 29 }).?);
}

test "three modifiers use thirds" {
    var colors: Colors = .{};
    colors.add(shift_color);
    colors.add(alpha_color);
    colors.add(ctrl_color);
    // perimeter = 140; top-left third ends at 46
    try std.testing.expectEqual(shift_color.rgb565(), ringColor(colors, 5, 0, 40, 30).rgb565());
    try std.testing.expectEqual(alpha_color.rgb565(), ringColor(colors, 39, 20, 40, 30).rgb565());
    try std.testing.expectEqual(ctrl_color.rgb565(), ringColor(colors, 0, 10, 40, 30).rgb565());
}

test "locks use a thicker ring" {
    var state: modifiers.State = .{};
    state.press(.shift);
    try std.testing.expectEqual(@as(i32, normal_thickness), thickness(state));
    state.clear();
    state.press(.ctrl);
    state.press(.alpha);
    try std.testing.expectEqual(@as(i32, reserved), thickness(state));
}
