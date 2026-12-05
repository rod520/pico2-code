//! Developer tool: replays a scripted session through the REPL and writes the
//! LCD and keypad as a binary PPM (692x240), so the UI can be checked without
//! opening the simulator window.
//!
//!   zig build snapshot -- out.ppm "line one" "line two" ... [--shift|--alpha|--ctrl|--lock-alpha|--vars|--sto]

const std = @import("std");
const surface = @import("display/surface.zig");
const Repl = @import("calc/repl.zig").Repl;
const keypad = @import("ui/keypad.zig");
const text = @import("ui/text.zig");
const TrueType = @import("TrueType");

pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.smp_allocator;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.skip();
    const out_path = args.next() orelse return error.MissingOutputPath;

    var repl = try Repl.init(allocator);
    defer repl.deinit(allocator);

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--shift")) {
            repl.press(8);
        } else if (std.mem.eql(u8, arg, "--alpha")) {
            repl.press(7);
        } else if (std.mem.eql(u8, arg, "--ctrl")) {
            repl.press(9);
        } else if (std.mem.eql(u8, arg, "--lock-alpha")) {
            repl.press(9);
            repl.press(7);
        } else if (std.mem.eql(u8, arg, "--vars")) {
            repl.press(23);
        } else if (std.mem.eql(u8, arg, "--sto")) {
            repl.press(15);
        } else if (std.mem.eql(u8, arg, "--up")) {
            repl.press(1);
        } else if (std.mem.eql(u8, arg, "--menu")) {
            repl.press(3);
        } else {
            for (arg) |c| repl.typeChar(c);
            if (std.mem.endsWith(u8, arg, ";")) {
                // trailing ';' means "do not press ENTER"
                repl.editor.backspace();
            } else {
                repl.press(56);
            }
        }
    }

    var lcd_pixels: [320 * 240]u16 = undefined;
    var lcd = surface.Surface.init(lcd_pixels[0..]);
    lcd.clear(surface.Color.rgb(20, 24, 34));
    repl.cursor_visible = true;
    repl.dirty = .{ .status = true, .history = true, .edit = true, .softkeys = true, .border = true };
    repl.draw(&lcd);

    const font = try TrueType.load(@import("iosevka_font").bytes);
    var face = try text.Face.init(allocator, &font, 14);
    defer face.deinit(allocator);
    var pad_pixels: [keypad.width * keypad.height]u16 = undefined;
    var pad = surface.Surface.init(pad_pixels[0..]);
    pad.width = keypad.width;
    pad.height = keypad.height;
    keypad.draw(&pad, &face, .{ .modifiers = repl.mods });

    const total_w = 320 + keypad.width;
    var rgb = try allocator.alloc(u8, total_w * 240 * 3);
    defer allocator.free(rgb);
    for (0..240) |y| {
        for (0..total_w) |x| {
            const value: u16 = if (x < 320) lcd_pixels[y * 320 + x] else pad_pixels[y * keypad.width + (x - 320)];
            const c = surface.Color.fromRgb565(value);
            const i = (y * total_w + x) * 3;
            rgb[i] = c.r;
            rgb[i + 1] = c.g;
            rgb[i + 2] = c.b;
        }
    }

    var header_buf: [32]u8 = undefined;
    const header = try std.fmt.bufPrint(&header_buf, "P6\n{d} 240\n255\n", .{total_w});
    const file = try std.Io.Dir.cwd().createFile(init.io, out_path, .{});
    defer file.close(init.io);
    var write_buffer: [4096]u8 = undefined;
    var writer = file.writer(init.io, &write_buffer);
    try writer.interface.writeAll(header);
    try writer.interface.writeAll(rgb);
    try writer.interface.flush();
}
