//! Single-line editor over a fixed buffer (no allocation).

const std = @import("std");

pub const capacity = 128;

pub const undo_depth = 6;

const Snapshot = struct {
    buffer: [capacity]u8 = undefined,
    len: usize = 0,
    cursor: usize = 0,
};

pub const Editor = struct {
    buffer: [capacity]u8 = undefined,
    len: usize = 0,
    cursor: usize = 0,
    /// First visible character; maintained by `scrollTo`.
    scroll: usize = 0,
    /// Selected range [sel_start, sel_end); empty when equal.
    sel_start: usize = 0,
    sel_end: usize = 0,
    /// The fixed end of a selection being extended with SHIFT+arrows.
    anchor: usize = 0,

    undo_stack: [undo_depth]Snapshot = undefined,
    undo_len: usize = 0,
    /// True while consecutive typing is being coalesced into one undo step.
    typing: bool = false,

    pub fn text(self: *const Editor) []const u8 {
        return self.buffer[0..self.len];
    }

    pub fn isEmpty(self: *const Editor) bool {
        return self.len == 0;
    }

    // ---- selection ---------------------------------------------------------

    pub fn hasSelection(self: *const Editor) bool {
        return self.sel_end > self.sel_start;
    }

    pub fn selectedText(self: *const Editor) []const u8 {
        return self.buffer[self.sel_start..self.sel_end];
    }

    pub fn selectAll(self: *Editor) void {
        self.typing = false;
        self.anchor = 0;
        self.sel_start = 0;
        self.sel_end = self.len;
        self.cursor = self.len;
    }

    /// Moves the cursor to `target`, growing or shrinking the selection from
    /// where it started.
    fn extendTo(self: *Editor, target: usize) void {
        self.typing = false;
        if (!self.hasSelection()) self.anchor = self.cursor;
        self.cursor = target;
        self.sel_start = @min(self.anchor, target);
        self.sel_end = @max(self.anchor, target);
    }

    pub fn selectLeft(self: *Editor) void {
        self.extendTo(self.cursor -| 1);
    }

    pub fn selectRight(self: *Editor) void {
        self.extendTo(@min(self.cursor + 1, self.len));
    }

    pub fn selectToStart(self: *Editor) void {
        self.extendTo(0);
    }

    pub fn selectToEnd(self: *Editor) void {
        self.extendTo(self.len);
    }

    pub fn clearSelection(self: *Editor) void {
        self.sel_start = 0;
        self.sel_end = 0;
    }

    /// Removes the selected text and puts the cursor where it was.
    pub fn deleteSelection(self: *Editor) void {
        if (!self.hasSelection()) return;
        self.checkpoint();
        const start = self.sel_start;
        const count = self.sel_end - self.sel_start;
        std.mem.copyForwards(u8, self.buffer[start .. self.len - count], self.buffer[start + count .. self.len]);
        self.len -= count;
        self.cursor = start;
        self.clearSelection();
    }

    // ---- undo --------------------------------------------------------------

    /// Records the current line as an undo step (unless typing is coalescing).
    fn checkpoint(self: *Editor) void {
        if (self.typing) return;
        if (self.undo_len == undo_depth) {
            std.mem.copyForwards(Snapshot, self.undo_stack[0 .. undo_depth - 1], self.undo_stack[1..undo_depth]);
            self.undo_len -= 1;
        }
        const slot = &self.undo_stack[self.undo_len];
        @memcpy(slot.buffer[0..self.len], self.buffer[0..self.len]);
        slot.len = self.len;
        slot.cursor = self.cursor;
        self.undo_len += 1;
    }

    /// Restores the previous line. Returns false when there is nothing to undo.
    pub fn undo(self: *Editor) bool {
        self.typing = false;
        if (self.undo_len == 0) return false;
        self.undo_len -= 1;
        const slot = &self.undo_stack[self.undo_len];
        @memcpy(self.buffer[0..slot.len], slot.buffer[0..slot.len]);
        self.len = slot.len;
        self.cursor = slot.cursor;
        self.clearSelection();
        return true;
    }

    // ---- editing -----------------------------------------------------------

    /// Inserts at the cursor, replacing any selection. Returns false (and
    /// changes nothing) if it does not fit.
    pub fn insert(self: *Editor, bytes: []const u8) bool {
        const replaced = if (self.hasSelection()) self.sel_end - self.sel_start else 0;
        if (self.len - replaced + bytes.len > capacity) return false;
        if (self.hasSelection()) {
            self.typing = false;
            self.deleteSelection();
        } else {
            self.checkpoint();
        }
        self.typing = true;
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
        self.typing = false;
        if (self.hasSelection()) return self.deleteSelection();
        if (self.cursor == 0) return;
        self.checkpoint();
        self.removeAt(self.cursor - 1);
        self.cursor -= 1;
    }

    /// Deletes the character under the cursor (or the selection).
    pub fn delete(self: *Editor) void {
        self.typing = false;
        if (self.hasSelection()) return self.deleteSelection();
        if (self.cursor >= self.len) return;
        self.checkpoint();
        self.removeAt(self.cursor);
    }

    fn removeAt(self: *Editor, index: usize) void {
        std.mem.copyForwards(u8, self.buffer[index .. self.len - 1], self.buffer[index + 1 .. self.len]);
        self.len -= 1;
    }

    fn moved(self: *Editor) void {
        self.typing = false;
        self.clearSelection();
    }

    pub fn moveLeft(self: *Editor) void {
        self.moved();
        if (self.cursor > 0) self.cursor -= 1;
    }

    pub fn moveRight(self: *Editor) void {
        self.moved();
        if (self.cursor < self.len) self.cursor += 1;
    }

    pub fn home(self: *Editor) void {
        self.moved();
        self.cursor = 0;
    }

    pub fn end(self: *Editor) void {
        self.moved();
        self.cursor = self.len;
    }

    /// Empties the line. An empty line is not an undo step of its own; the
    /// previous content stays recoverable with undo.
    pub fn clear(self: *Editor) void {
        self.typing = false;
        if (self.len > 0) self.checkpoint();
        self.len = 0;
        self.cursor = 0;
        self.scroll = 0;
        self.clearSelection();
    }

    /// Replaces the whole line; the cursor goes to the end.
    pub fn setText(self: *Editor, bytes: []const u8) bool {
        if (bytes.len > capacity) return false;
        self.typing = false;
        self.checkpoint();
        @memcpy(self.buffer[0..bytes.len], bytes);
        self.len = bytes.len;
        self.cursor = bytes.len;
        self.clearSelection();
        return true;
    }

    /// Turns the line into prefix ++ line ++ suffix. With an empty line the
    /// cursor lands between prefix and suffix so the argument can be typed;
    /// otherwise it lands at the end, ready for ENTER.
    pub fn wrap(self: *Editor, prefix: []const u8, suffix: []const u8) bool {
        if (self.len + prefix.len + suffix.len > capacity) return false;
        self.typing = false;
        self.clearSelection();
        self.checkpoint();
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

test "select all then typing replaces the line" {
    var e: Editor = .{};
    _ = e.insert("abc");
    e.selectAll();
    try std.testing.expect(e.hasSelection());
    try std.testing.expectEqualStrings("abc", e.selectedText());
    try std.testing.expect(e.insert("x"));
    try std.testing.expectEqualStrings("x", e.text());
    try std.testing.expect(!e.hasSelection());
}

test "backspace removes a selection and moving clears it" {
    var e: Editor = .{};
    _ = e.insert("hello");
    e.selectAll();
    e.backspace();
    try std.testing.expect(e.isEmpty());
    _ = e.insert("ab");
    e.selectAll();
    e.moveLeft();
    try std.testing.expect(!e.hasSelection());
    try std.testing.expectEqualStrings("ab", e.text());
}

test "undo restores edits and coalesces typing" {
    var e: Editor = .{};
    _ = e.insert("a");
    _ = e.insert("b");
    _ = e.insert("c");
    try std.testing.expect(e.undo()); // one step undoes the whole run of typing
    try std.testing.expect(e.isEmpty());
    try std.testing.expect(!e.undo());

    _ = e.insert("xyz");
    e.backspace();
    try std.testing.expectEqualStrings("xy", e.text());
    try std.testing.expect(e.undo());
    try std.testing.expectEqualStrings("xyz", e.text());
}

test "undo brings back a cleared line" {
    var e: Editor = .{};
    _ = e.insert("1+1");
    e.clear();
    try std.testing.expect(e.undo());
    try std.testing.expectEqualStrings("1+1", e.text());
}

test "undo history is bounded" {
    var e: Editor = .{};
    for (0..undo_depth + 4) |_| {
        _ = e.insert("a");
        e.backspace();
    }
    var steps: usize = 0;
    while (e.undo()) steps += 1;
    try std.testing.expectEqual(@as(usize, undo_depth), steps);
}

test "shift-style selection extends and shrinks from the anchor" {
    var e: Editor = .{};
    _ = e.insert("abcdef");
    e.selectLeft();
    e.selectLeft();
    try std.testing.expectEqualStrings("ef", e.selectedText());
    e.selectRight();
    try std.testing.expectEqualStrings("f", e.selectedText());
    e.selectToStart();
    try std.testing.expectEqualStrings("abcdef", e.selectedText());
    e.selectToEnd();
    try std.testing.expectEqualStrings("", e.selectedText());
    e.home();
    e.selectToEnd();
    try std.testing.expectEqualStrings("abcdef", e.selectedText());
    e.selectRight(); // already at the end
    try std.testing.expectEqualStrings("abcdef", e.selectedText());
}
