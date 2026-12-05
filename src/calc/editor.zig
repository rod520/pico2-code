//! Single-line editor over a fixed buffer (no allocation).

const std = @import("std");

pub const capacity = 128;

pub const Editor = struct {
    buffer: [capacity]u8 = undefined,
    len: usize = 0,
    cursor: usize = 0,
    /// First visible character; maintained by `scrollTo`.
    scroll: usize = 0,

    pub fn text(self: *const Editor) []const u8 {
        return self.buffer[0..self.len];
    }

    pub fn isEmpty(self: *const Editor) bool {
        return self.len == 0;
    }

    /// Inserts at the cursor. Returns false (and changes nothing) if it does not fit.
    pub fn insert(self: *Editor, bytes: []const u8) bool {
        if (self.len + bytes.len > capacity) return false;
        std.mem.copyBackwards(
            u8,
            self.buffer[self.cursor + bytes.len .. self.len + bytes.len],
            self.buffer[self.cursor..self.len],
        );
        @memcpy(self.buffer[self.cursor..][0..bytes.len], bytes);
        self.len += bytes.len;
        self.cursor += bytes.len;
        return true;
    }

    pub fn backspace(self: *Editor) void {
        if (self.cursor == 0) return;
        self.removeAt(self.cursor - 1);
        self.cursor -= 1;
    }

    /// Deletes the character under the cursor.
    pub fn delete(self: *Editor) void {
        if (self.cursor >= self.len) return;
        self.removeAt(self.cursor);
    }

    fn removeAt(self: *Editor, index: usize) void {
        std.mem.copyForwards(u8, self.buffer[index .. self.len - 1], self.buffer[index + 1 .. self.len]);
        self.len -= 1;
    }

    pub fn moveLeft(self: *Editor) void {
        if (self.cursor > 0) self.cursor -= 1;
    }

    pub fn moveRight(self: *Editor) void {
        if (self.cursor < self.len) self.cursor += 1;
    }

    pub fn home(self: *Editor) void {
        self.cursor = 0;
    }

    pub fn end(self: *Editor) void {
        self.cursor = self.len;
    }

    pub fn clear(self: *Editor) void {
        self.len = 0;
        self.cursor = 0;
        self.scroll = 0;
    }

    /// Replaces the whole line; the cursor goes to the end.
    pub fn setText(self: *Editor, bytes: []const u8) bool {
        if (bytes.len > capacity) return false;
        @memcpy(self.buffer[0..bytes.len], bytes);
        self.len = bytes.len;
        self.cursor = bytes.len;
        return true;
    }

    /// Turns the line into prefix ++ line ++ suffix. With an empty line the
    /// cursor lands between prefix and suffix so the argument can be typed;
    /// otherwise it lands at the end, ready for ENTER.
    pub fn wrap(self: *Editor, prefix: []const u8, suffix: []const u8) bool {
        if (self.len + prefix.len + suffix.len > capacity) return false;
        const was_empty = self.len == 0;
        std.mem.copyBackwards(
            u8,
            self.buffer[prefix.len .. prefix.len + self.len],
            self.buffer[0..self.len],
        );
        @memcpy(self.buffer[0..prefix.len], prefix);
        @memcpy(self.buffer[prefix.len + self.len ..][0..suffix.len], suffix);
        self.len += prefix.len + suffix.len;
        self.cursor = if (was_empty) prefix.len else self.len;
        return true;
    }

    /// Keeps the cursor inside a window of `columns` characters.
    pub fn scrollTo(self: *Editor, columns: usize) void {
        if (columns == 0) return;
        if (self.cursor < self.scroll) self.scroll = self.cursor;
        if (self.cursor >= self.scroll + columns) self.scroll = self.cursor + 1 - columns;
    }
};

test "insert in the middle and at the end" {
    var e: Editor = .{};
    try std.testing.expect(e.insert("ac"));
    e.moveLeft();
    try std.testing.expect(e.insert("b"));
    try std.testing.expectEqualStrings("abc", e.text());
    try std.testing.expectEqual(@as(usize, 2), e.cursor);
}

test "moving left at column zero is safe" {
    var e: Editor = .{};
    e.moveLeft();
    e.backspace();
    try std.testing.expectEqual(@as(usize, 0), e.cursor);
    try std.testing.expect(e.insert("x"));
    e.home();
    e.moveLeft();
    try std.testing.expectEqual(@as(usize, 0), e.cursor);
}

test "backspace and delete" {
    var e: Editor = .{};
    _ = e.insert("abcd");
    e.backspace();
    try std.testing.expectEqualStrings("abc", e.text());
    e.home();
    e.delete();
    try std.testing.expectEqualStrings("bc", e.text());
    e.end();
    e.delete();
    try std.testing.expectEqualStrings("bc", e.text());
}

test "insert refuses overflow without changing the line" {
    var e: Editor = .{};
    var filler: [capacity]u8 = undefined;
    @memset(&filler, 'x');
    try std.testing.expect(e.insert(&filler));
    try std.testing.expect(!e.insert("y"));
    try std.testing.expectEqual(@as(usize, capacity), e.len);
}

test "wrap an existing line puts the cursor at the end" {
    var e: Editor = .{};
    _ = e.insert("x^2");
    try std.testing.expect(e.wrap("cas:diff(", ",x)"));
    try std.testing.expectEqualStrings("cas:diff(x^2,x)", e.text());
    try std.testing.expectEqual(e.len, e.cursor);
}

test "wrap an empty line leaves the cursor in the argument" {
    var e: Editor = .{};
    try std.testing.expect(e.wrap("cas:diff(", ",x)"));
    try std.testing.expectEqualStrings("cas:diff(,x)", e.text());
    try std.testing.expectEqual(@as(usize, 9), e.cursor);
}

test "scroll follows the cursor" {
    var e: Editor = .{};
    _ = e.insert("0123456789");
    e.scrollTo(4);
    try std.testing.expectEqual(@as(usize, 7), e.scroll);
    e.home();
    e.scrollTo(4);
    try std.testing.expectEqual(@as(usize, 0), e.scroll);
}
