//! Fixed-width text rendering from a pre-rasterized glyph atlas.
//!
//! A `Face` rasterizes printable ASCII once at init, so drawing never touches
//! the TrueType rasterizer or an allocator. Iosevka Fixed is monospaced, so
//! kerning and per-glyph advances are replaced by one cell width.

const std = @import("std");
const TrueType = @import("TrueType");
const surface = @import("../display/surface.zig");

pub const first_char: u8 = 32;
pub const last_char: u8 = 126;

/// Store marker, drawn as a right arrow. It is not in the ASCII atlas;
/// `drawGlyph` paints it, and it occupies one character cell.
pub const sto_char: u8 = 0x10;
/// The angle sign in polar results (r angle theta), also drawn by hand.
pub const angle_char: u8 = 0x11;
const glyph_count = last_char - first_char + 1;

pub const Glyph = struct {
    width: u16 = 0,
    height: u16 = 0,
    off_x: i16 = 0,
    off_y: i16 = 0,
    offset: u32 = 0,
};

pub const Face = struct {
    glyphs: [glyph_count]Glyph,
    atlas: []u8,
    /// Width of one character cell in pixels.
    advance: i32,
    /// Pixels above the baseline.
    ascent: i32,
    /// Pixels below the baseline.
    descent: i32,
    /// Distance between baselines of consecutive lines.
    line_height: i32,

    pub fn init(allocator: std.mem.Allocator, font: *const TrueType, pixel_height: f32) !Face {
        const scale = font.scaleForPixelHeight(pixel_height);
        const vm = font.verticalMetrics();

        var atlas: std.ArrayList(u8) = .empty;
        errdefer atlas.deinit(allocator);

        var glyphs: [glyph_count]Glyph = @splat(.{});
        for (&glyphs, 0..) |*slot, i| {
            const index = font.codepointGlyphIndex(first_char + @as(u8, @intCast(i)));
            const start = atlas.items.len;
            const bitmap = try font.glyphBitmap(allocator, &atlas, index, scale, scale);
            slot.* = .{
                .width = bitmap.width,
                .height = bitmap.height,
                .off_x = bitmap.off_x,
                .off_y = bitmap.off_y,
                .offset = @intCast(start),
            };
        }

        const m_metrics = font.glyphHMetrics(font.codepointGlyphIndex('M'));
        const advance: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(m_metrics.advance_width)) * scale));
        const ascent: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(vm.ascent)) * scale));
        const descent: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(-vm.descent)) * scale));
        const gap: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(vm.line_gap)) * scale));

        return .{
            .glyphs = glyphs,
            .atlas = try atlas.toOwnedSlice(allocator),
            .advance = advance,
            .ascent = ascent,
            .descent = descent,
            .line_height = ascent + descent + gap,
        };
    }

    pub fn deinit(self: *Face, allocator: std.mem.Allocator) void {
        allocator.free(self.atlas);
        self.* = undefined;
    }

    pub fn glyphFor(self: *const Face, byte: u8) *const Glyph {
        const printable = if (byte >= first_char and byte <= last_char) byte else '?';
        return &self.glyphs[printable - first_char];
    }

    pub fn textWidth(self: *const Face, text: []const u8) i32 {
        return self.advance * @as(i32, @intCast(text.len));
    }

    /// Draws `text` with `origin` at the left end of the baseline.
    pub fn drawText(
        self: *const Face,
        display: *surface.Surface,
        origin: surface.Point,
        text: []const u8,
        color: surface.Color,
    ) void {
        var x = origin.x;
        for (text) |byte| {
            self.drawGlyph(display, .{ .x = x, .y = origin.y }, byte, color);
            x += self.advance;
        }
    }

    /// The store marker: a right arrow, drawn by hand.
    fn drawStoreMarker(self: *const Face, display: *surface.Surface, origin: surface.Point, color: surface.Color) void {
        const middle = origin.y - @divTrunc(self.ascent * 4, 10);
        const left = origin.x + 1;
        const right = origin.x + self.advance - 2;
        var x = left;
        while (x <= right) : (x += 1) display.drawPixel(.{ .x = x, .y = middle }, color);
        var k: i32 = 1;
        const head = @min(3, @divTrunc(self.advance, 2) - 1);
        while (k <= head) : (k += 1) {
            display.drawPixel(.{ .x = right - k, .y = middle - k }, color);
            display.drawPixel(.{ .x = right - k, .y = middle + k }, color);
        }
    }

    /// The angle sign: a base line with a rising slanted stroke.
    fn drawAngleMarker(self: *const Face, display: *surface.Surface, origin: surface.Point, color: surface.Color) void {
        const base = origin.y - 1;
        const left = origin.x + 1;
        const right = origin.x + self.advance - 2;
        var x = left;
        while (x <= right) : (x += 1) display.drawPixel(.{ .x = x, .y = base }, color);
        const height = @divTrunc(self.ascent * 8, 10);
        var k: i32 = 0;
        while (k <= height) : (k += 1) {
            const dx = @divTrunc(k * (right - left), @max(1, height));
            display.drawPixel(.{ .x = right - dx, .y = base - k }, color);
        }
    }

    pub fn drawGlyph(
        self: *const Face,
        display: *surface.Surface,
        origin: surface.Point,
        byte: u8,
        color: surface.Color,
    ) void {
        if (byte == sto_char) {
            self.drawStoreMarker(display, origin, color);
            return;
        }
        if (byte == angle_char) {
            self.drawAngleMarker(display, origin, color);
            return;
        }
        const glyph = self.glyphFor(byte);
        if (glyph.width == 0 or glyph.height == 0) return;
        const alpha = self.atlas[glyph.offset..][0 .. @as(usize, glyph.width) * glyph.height];
        var py: i32 = 0;
        while (py < glyph.height) : (py += 1) {
            var px: i32 = 0;
            while (px < glyph.width) : (px += 1) {
                const a = alpha[@as(usize, @intCast(py)) * glyph.width + @as(usize, @intCast(px))];
                display.drawPixelAlpha(.{
                    .x = origin.x + px + glyph.off_x,
                    .y = origin.y + py + glyph.off_y,
                }, color, a);
            }
        }
    }
};

test "face metrics are monospaced and positive" {
    const font = try TrueType.load(@import("iosevka_font").bytes);
    var face = try Face.init(std.testing.allocator, &font, 14);
    defer face.deinit(std.testing.allocator);
    try std.testing.expect(face.advance > 0);
    try std.testing.expect(face.ascent > 0);
    try std.testing.expect(face.line_height >= face.ascent + face.descent);
    try std.testing.expectEqual(face.advance * 3, face.textWidth("abc"));
}

test "drawing a glyph paints pixels and unprintable bytes use a placeholder" {
    const font = try TrueType.load(@import("iosevka_font").bytes);
    var face = try Face.init(std.testing.allocator, &font, 14);
    defer face.deinit(std.testing.allocator);

    var pixels: [32 * 32]u16 = undefined;
    var display = surface.Surface.init(pixels[0..]);
    display.width = 32;
    display.height = 32;
    const background = surface.Color.rgb(0, 0, 0);
    display.clear(background);
    face.drawText(&display, .{ .x = 4, .y = 20 }, "M", surface.Color.rgb(255, 255, 255));

    var painted: usize = 0;
    for (pixels) |p| {
        if (p != background.rgb565()) painted += 1;
    }
    try std.testing.expect(painted > 5);
    try std.testing.expectEqual(face.glyphFor('?'), face.glyphFor(0x07));
}

test "store marker draws and is one cell wide" {
    const font = try TrueType.load(@import("iosevka_font").bytes);
    var face = try Face.init(std.testing.allocator, &font, 14);
    defer face.deinit(std.testing.allocator);
    try std.testing.expectEqual(face.advance, face.textWidth(&[_]u8{sto_char}));
    var pixels: [32 * 32]u16 = undefined;
    var display = surface.Surface.init(pixels[0..]);
    display.width = 32;
    display.height = 32;
    display.clear(surface.Color.rgb(0, 0, 0));
    face.drawText(&display, .{ .x = 4, .y = 20 }, &[_]u8{sto_char}, surface.Color.rgb(255, 255, 255));
    var painted: usize = 0;
    for (pixels) |p| {
        if (p != 0) painted += 1;
    }
    try std.testing.expect(painted >= 8);
}
