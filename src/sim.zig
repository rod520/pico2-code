const std = @import("std");
const sokol = @import("sokol");
const display = @import("display/surface.zig");
const spec = @import("display/spec.zig");

const sapp = sokol.app;
const sg = sokol.gfx;
const sgl = sokol.gl;
const sglue = sokol.glue;
const slog = sokol.log;
const display_interface = @import("display/interface.zig");
const input_interface = @import("input/interface.zig");
const input_sim = @import("input/sim.zig");
const layout = @import("input/layout.zig");
const text = @import("ui/text.zig");
const keypad = @import("ui/keypad.zig");
const keymap = @import("calc/keymap.zig");
const iosevka_font = @import("iosevka_font");
const TrueType = @import("TrueType");

const lcd_width: f32 = spec.width;
const lcd_height: f32 = spec.height;
const keyboard_width: f32 = keypad.width;
const simulator_width: f32 = lcd_width + keyboard_width;
const simulator_height: f32 = lcd_height;

const State = struct {
    pass_action: sg.PassAction = .{},
    pixels: []u16 = &.{},
    frameFn: *const fn (*display.Surface, *const input_interface.Interface) void = drawEmptyFrame,
    input: input_interface.Interface = input_sim.interface(),
    keyboard_pixels: [keypad.width * keypad.height]u16 = undefined,
    keypad_face: ?text.Face = null,
    /// What the keypad pixels currently show.
    keypad_drawn: ?keypad.View = null,
    pressed_frames: u32 = 0,
};

/// Frames a clicked key stays highlighted.
const pressed_flash_frames = 8;

fn drawEmptyFrame(surface: *display.Surface, keys: *const input_interface.Interface) void {
    _ = surface;
    _ = keys;
}

var state: State = .{};

export fn init() void {
    sg.setup(.{
        .environment = sglue.environment(),
        .logger = .{ .func = slog.func },
    });
    sgl.setup(.{
        .max_vertices = spec.width * spec.height * 4,
        .max_commands = spec.height * spec.width,
        .logger = .{ .func = slog.func },
    });

    state.pass_action.colors[0] = .{
        .load_action = .CLEAR,
        .clear_value = .{ .r = 0.055, .g = 0.065, .b = 0.085, .a = 1.0 },
    };

    const font = TrueType.load(iosevka_font.bytes) catch @panic("invalid Iosevka Fixed font");
    state.keypad_face = text.Face.init(std.heap.smp_allocator, &font, 14) catch @panic("cannot build keypad font");
}

/// Redraws the keypad pixels only when what they show has changed.
fn refreshKeypad() void {
    if (state.pressed_frames > 0) {
        state.pressed_frames -= 1;
        if (state.pressed_frames == 0) keypad.shared.pressed_sw = 0;
    }
    if (state.keypad_drawn) |drawn| {
        if (drawn.eql(keypad.shared)) return;
    }
    const face = &(state.keypad_face orelse return);
    var keyboard = display.Surface.init(state.keyboard_pixels[0..]);
    keyboard.width = keypad.width;
    keyboard.height = keypad.height;
    keypad.draw(&keyboard, face, keypad.shared);
    state.keypad_drawn = keypad.shared;
}

export fn frame() void {
    var surface = display.Surface.init(state.pixels);
    state.frameFn(&surface, &state.input);
    input_sim.consumeFrame();
    refreshKeypad();

    sg.beginPass(.{
        .action = state.pass_action,
        .swapchain = sglue.swapchain(),
    });

    sgl.defaults();
    sgl.disableTexture();
    sgl.beginQuads();

    const window_width = @as(f32, @floatFromInt(sapp.width()));
    const window_height = @as(f32, @floatFromInt(sapp.height()));
    const scale = @min(window_width / simulator_width, window_height / simulator_height);
    const display_width = simulator_width * scale;
    const display_height = simulator_height * scale;
    const left = (window_width - display_width) * 0.5;
    const top = (window_height - display_height) * 0.5;

    var y: i32 = 0;
    while (y < spec.height) : (y += 1) {
        var x: i32 = 0;
        while (x < spec.width) {
            const index = @as(usize, @intCast(y * spec.width + x));
            const rgb565 = state.pixels[index];
            var end_x = x + 1;
            while (end_x < spec.width) : (end_x += 1) {
                const end_index = @as(usize, @intCast(y * spec.width + end_x));
                if (state.pixels[end_index] != rgb565) break;
            }

            const color = display.Color.fromRgb565(rgb565);
            const px = left + @as(f32, @floatFromInt(x)) * scale;
            const py = top + @as(f32, @floatFromInt(y)) * scale;
            const px2 = left + @as(f32, @floatFromInt(end_x)) * scale;
            const py2 = py + scale;

            const x1 = px / window_width * 2.0 - 1.0;
            const x2 = px2 / window_width * 2.0 - 1.0;
            const y1 = 1.0 - py / window_height * 2.0;
            const y2 = 1.0 - py2 / window_height * 2.0;
            sgl.v2fC3f(x1, y1, @as(f32, color.r) / 255.0, @as(f32, color.g) / 255.0, @as(f32, color.b) / 255.0);
            sgl.v2fC3f(x2, y1, @as(f32, color.r) / 255.0, @as(f32, color.g) / 255.0, @as(f32, color.b) / 255.0);
            sgl.v2fC3f(x2, y2, @as(f32, color.r) / 255.0, @as(f32, color.g) / 255.0, @as(f32, color.b) / 255.0);
            sgl.v2fC3f(x1, y2, @as(f32, color.r) / 255.0, @as(f32, color.g) / 255.0, @as(f32, color.b) / 255.0);

            x = end_x;
        }
    }

    y = 0;
    while (y < keypad.height) : (y += 1) {
        var x: i32 = 0;
        while (x < keypad.width) {
            const index = @as(usize, @intCast(y * keypad.width + x));
            const rgb565 = state.keyboard_pixels[index];
            var end_x = x + 1;
            while (end_x < keypad.width) : (end_x += 1) {
                const end_index = @as(usize, @intCast(y * keypad.width + end_x));
                if (state.keyboard_pixels[end_index] != rgb565) break;
            }

            const color = display.Color.fromRgb565(rgb565);
            const px = left + lcd_width * scale + @as(f32, @floatFromInt(x)) * scale;
            const py = top + @as(f32, @floatFromInt(y)) * scale;
            const px2 = left + lcd_width * scale + @as(f32, @floatFromInt(end_x)) * scale;
            const py2 = py + scale;

            const x1 = px / window_width * 2.0 - 1.0;
            const x2 = px2 / window_width * 2.0 - 1.0;
            const y1 = 1.0 - py / window_height * 2.0;
            const y2 = 1.0 - py2 / window_height * 2.0;
            sgl.v2fC3f(x1, y1, @as(f32, color.r) / 255.0, @as(f32, color.g) / 255.0, @as(f32, color.b) / 255.0);
            sgl.v2fC3f(x2, y1, @as(f32, color.r) / 255.0, @as(f32, color.g) / 255.0, @as(f32, color.b) / 255.0);
            sgl.v2fC3f(x2, y2, @as(f32, color.r) / 255.0, @as(f32, color.g) / 255.0, @as(f32, color.b) / 255.0);
            sgl.v2fC3f(x1, y2, @as(f32, color.r) / 255.0, @as(f32, color.g) / 255.0, @as(f32, color.b) / 255.0);

            x = end_x;
        }
    }

    sgl.end();
    sgl.draw();
    sg.endPass();
    sg.commit();
}

export fn cleanup() void {
    sgl.shutdown();
    sg.shutdown();
}

export fn event(ev: [*c]const sapp.Event) void {
    switch (ev.*.type) {
        .MOUSE_DOWN => {
            if (ev.*.mouse_button != .LEFT) return;
            const window_width = @as(f32, @floatFromInt(sapp.width()));
            const window_height = @as(f32, @floatFromInt(sapp.height()));
            const scale = @min(window_width / simulator_width, window_height / simulator_height);
            const left = (window_width - simulator_width * scale) * 0.5;
            const top = (window_height - simulator_height * scale) * 0.5;
            const panel_x = (ev.*.mouse_x - left - lcd_width * scale) / scale;
            const panel_y = (ev.*.mouse_y - top) / scale;
            if (keypad.hitTest(panel_x, panel_y)) |sw| pressSwitch(sw);
        },
        .CHAR => {
            const code = ev.*.char_code;
            if (code >= 32 and code <= 126) input_sim.pushChar(@intCast(code));
        },
        .KEY_DOWN => {
            const repeatable = switch (ev.*.key_code) {
                .BACKSPACE, .LEFT, .RIGHT, .UP, .DOWN => true,
                else => false,
            };
            if (ev.*.key_repeat and !repeatable) return;
            // Physical keys that map to switches. Printable characters arrive
            // as CHAR events and are typed straight into the line.
            // Ctrl+letter on a physical keyboard presses that letter's key with CTRL.
            const key_value: i32 = @intFromEnum(ev.*.key_code);
            if (ev.*.modifiers & sapp.modifier_ctrl != 0 and key_value >= 'A' and key_value <= 'Z') {
                if (keymap.alphaSwitch(std.ascii.toLower(@intCast(key_value)))) |letter_sw| {
                    input_sim.setHeld(input_interface.held_ctrl);
                    pressSwitch(letter_sw);
                }
                return;
            }
            const sw: u8 = switch (ev.*.key_code) {
                .ENTER, .KP_ENTER => 56,
                .BACKSPACE => 55,
                .ESCAPE => 43,
                .HOME => 22,
                .LEFT => 2,
                .RIGHT => 11,
                .UP => 1,
                .DOWN => 12,
                .F1 => 21,
                .F2 => 31,
                .F3 => 41,
                .F4 => 51,
                .F5 => 8, // SHIFT
                .F6 => 7, // ALPHA
                .F7 => 9, // CTRL
                .F8 => 3, // MENU
                .F9 => 23, // VARS
                .F10 => 15, // STO>
                else => return,
            };
            var held: u8 = 0;
            if (ev.*.modifiers & sapp.modifier_shift != 0) held |= input_interface.held_shift;
            if (ev.*.modifiers & sapp.modifier_ctrl != 0) held |= input_interface.held_ctrl;
            input_sim.setHeld(held);
            pressSwitch(sw);
        },
        else => {},
    }
}

fn pressSwitch(sw: u8) void {
    input_sim.setKey(layout.swToKey(sw), true);
    keypad.shared.pressed_sw = sw;
    state.pressed_frames = pressed_flash_frames;
}

pub fn interface() display_interface.Interface {
    return .{ .runFn = run };
}

fn run(
    input: *const input_interface.Interface,
    frameFn: *const fn (*display.Surface, *const input_interface.Interface) void,
) void {
    var pixels: [spec.width * spec.height]u16 = undefined;
    state.pixels = pixels[0..];
    state.input = input.*;
    state.frameFn = frameFn;
    sapp.run(.{
        .init_cb = init,
        .frame_cb = frame,
        .cleanup_cb = cleanup,
        .event_cb = event,
        .width = @as(i32, @intFromFloat(simulator_width)) * 2,
        .height = 240 * 2,
        .window_title = "Calculator Simulator — 320 × 240 + Keyboard",
        .high_dpi = false,
        .icon = .{ .sokol_default = true },
        .depth_format = .NONE,
        .logger = .{ .func = slog.func },
        .win32 = .{ .console_attach = true },
    });
}
