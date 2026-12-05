//! Simulator keypad: draws the 6 x 10 switch grid, relabelled for the active
//! modifier layer. Desktop-only; the native backend has no keypad.

const std = @import("std");
const surface = @import("../display/surface.zig");
const text = @import("text.zig");
const layout = @import("../input/layout.zig");
const modifiers = @import("../calc/modifiers.zig");
const keymap = @import("../calc/keymap.zig");
const frame = @import("frame.zig");

pub const width = 372;
pub const height = 240;
pub const key_pitch_x = 62;
pub const key_pitch_y = 24;
pub const key_width = 58;
pub const key_height = 20;

/// What the keypad needs to know to draw itself.
pub const View = struct {
    modifiers: modifiers.State = .{},
    /// Switch to flash as pressed (0 = none).
    pressed_sw: u8 = 0,

    pub fn eql(a: View, b: View) bool {
        return std.meta.eql(a, b);
    }
};

/// Published by the calculator each frame (modifiers) and by the simulator on
/// mouse presses (pressed_sw); the simulator redraws when it changes.
pub var shared: View = .{};

const background = surface.Color.rgb(12, 16, 24);
const key_fill = surface.Color.rgb(35, 40, 52);
const key_border = surface.Color.rgb(150, 150, 150);
const key_text = surface.Color.rgb(230, 230, 230);
const dim_text = surface.Color.rgb(95, 100, 112);
const pressed_border = surface.Color.rgb(255, 196, 64);

pub fn keyRect(button: layout.KeyButton) surface.Rect {
    return .{
        .origin = .{
            .x = @as(i32, button.column - 1) * key_pitch_x + 2,
            .y = @as(i32, button.row - 1) * key_pitch_y + 2,
        },
        .size = .{ .width = key_width, .height = key_height },
    };
}

/// Switch number at a keypad-local point, if any.
pub fn hitTest(x: f32, y: f32) ?u8 {
    if (x < 0 or y < 0) return null;
    const column: usize = @intFromFloat(x / key_pitch_x);
    const row: usize = @intFromFloat(y / key_pitch_y);
    if (column >= 6 or row >= 10) return null;
    for (layout.key_buttons) |button| {
        if (button.column == column + 1 and button.row == row + 1) return button.sw;
    }
    return null;
}

fn modifierColor(state: modifiers.State, layer: modifiers.Layer) surface.Color {
    if (layer & modifiers.layer_ctrl != 0) return frame.ctrl_color;
    if (layer & modifiers.layer_alpha != 0) return frame.alpha_color;
    if (layer & modifiers.layer_shift != 0) return frame.shift_color;
    _ = state;
    return key_text;
}

/// Border color for the modifier keys themselves, so an armed one is visible.
fn modifierKeyBorder(state: modifiers.State, sw: u8) ?surface.Color {
    return switch (sw) {
        7 => if (state.alpha != .off) frame.alpha_color else null,
        8 => if (state.shift != .off) frame.shift_color else null,
        9 => if (state.ctrl) frame.ctrl_color else null,
        else => null,
    };
}

pub fn draw(display: *surface.Surface, face: *const text.Face, view: View) void {
    display.clear(background);
    const layer = view.modifiers.layer();
    const label_color = modifierColor(view.modifiers, layer);

    for (layout.key_buttons) |button| {
        const rect = keyRect(button);
        const resolved = keymap.resolve(button.sw, layer);
        const is_modifier_key = button.sw >= 7 and button.sw <= 9;

        var border = key_border;
        if (modifierKeyBorder(view.modifiers, button.sw)) |color| border = color;
        if (button.sw == view.pressed_sw) border = pressed_border;
        display.drawBorderedRect(rect, 1, border, key_fill);

        const dim = layer != 0 and !resolved.specific and !is_modifier_key;
        const color = if (dim) dim_text else if (layer != 0 and resolved.specific) label_color else key_text;
        const legend = keymap.legend(button.sw, layer);
        const shown = if (legend.len > maxChars(face)) legend[0..maxChars(face)] else legend;
        const label_width = face.textWidth(shown);
        const baseline = rect.origin.y + @divTrunc(rect.size.height - (face.ascent + face.descent), 2) + face.ascent;
        face.drawText(
            display,
            .{ .x = rect.origin.x + @divTrunc(rect.size.width - label_width, 2), .y = baseline },
            shown,
            color,
        );
    }
}

fn maxChars(face: *const text.Face) usize {
    return @intCast(@divTrunc(key_width - 2, face.advance));
}

test "hit testing maps a point to the right switch" {
    try std.testing.expectEqual(@as(?u8, 1), hitTest(10, 10));
    try std.testing.expectEqual(@as(?u8, 60), hitTest(5 * key_pitch_x + 10, 9 * key_pitch_y + 10));
    try std.testing.expectEqual(@as(?u8, null), hitTest(-1, 5));
    try std.testing.expectEqual(@as(?u8, null), hitTest(width + 5, 5));
}

test "every legend on every layer fits inside its key" {
    const TrueType = @import("TrueType");
    const font = try TrueType.load(@import("iosevka_font").bytes);
    var face = try text.Face.init(std.testing.allocator, &font, 14);
    defer face.deinit(std.testing.allocator);
    var layer: modifiers.Layer = 0;
    while (true) : (layer += 1) {
        for (layout.key_buttons) |button| {
            const legend = keymap.legend(button.sw, layer);
            try std.testing.expect(legend.len <= maxChars(&face));
        }
        if (layer == std.math.maxInt(modifiers.Layer)) break;
    }
}

test "drawing relabels keys on the shift layer" {
    const TrueType = @import("TrueType");
    const font = try TrueType.load(@import("iosevka_font").bytes);
    var face = try text.Face.init(std.testing.allocator, &font, 14);
    defer face.deinit(std.testing.allocator);
    var pixels: [width * height]u16 = undefined;
    var display = surface.Surface.init(pixels[0..]);
    display.width = width;
    display.height = height;
    draw(&display, &face, .{});
    const before = pixels;
    var view: View = .{};
    view.modifiers.press(.shift);
    draw(&display, &face, view);
    try std.testing.expect(!std.mem.eql(u16, &before, &pixels));
}
