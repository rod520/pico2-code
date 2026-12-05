//! Fixed ring of past evaluations.

const std = @import("std");
const editor = @import("editor.zig");
const eigenmath = @import("../cas/eigenmath.zig");

pub const capacity = 24;
pub const input_capacity = editor.capacity;
pub const result_capacity = eigenmath.max_result;

pub const Entry = struct {
    input: [input_capacity]u8 = undefined,
    input_len: usize = 0,
    result: [result_capacity]u8 = undefined,
    result_len: usize = 0,
    is_error: bool = false,

    pub fn inputText(self: *const Entry) []const u8 {
        return self.input[0..self.input_len];
    }

    pub fn resultText(self: *const Entry) []const u8 {
        return self.result[0..self.result_len];
    }
};

pub const History = struct {
    entries: [capacity]Entry = undefined,
    /// Number of valid entries (<= capacity).
    count: usize = 0,
    /// Index of the oldest entry in `entries`.
    first: usize = 0,

    pub fn push(self: *History, input: []const u8, result: []const u8, is_error: bool) void {
        var slot: *Entry = undefined;
        if (self.count < capacity) {
            slot = &self.entries[(self.first + self.count) % capacity];
            self.count += 1;
        } else {
            slot = &self.entries[self.first];
            self.first = (self.first + 1) % capacity;
        }
        const in_len = @min(input.len, input_capacity);
        @memcpy(slot.input[0..in_len], input[0..in_len]);
        slot.input_len = in_len;
        const out_len = @min(result.len, result_capacity);
        @memcpy(slot.result[0..out_len], result[0..out_len]);
        slot.result_len = out_len;
        slot.is_error = is_error;
    }

    /// Entry `index` counted from the oldest (0) to the newest (count - 1).
    pub fn get(self: *const History, index: usize) *const Entry {
        std.debug.assert(index < self.count);
        return &self.entries[(self.first + index) % capacity];
    }

    pub fn clear(self: *History) void {
        self.count = 0;
        self.first = 0;
    }
};

test "push and read back in order" {
    var h: History = .{};
    h.push("1+1", "2", false);
    h.push("1/0", "divide by zero", true);
    try std.testing.expectEqual(@as(usize, 2), h.count);
    try std.testing.expectEqualStrings("1+1", h.get(0).inputText());
    try std.testing.expectEqualStrings("2", h.get(0).resultText());
    try std.testing.expect(h.get(1).is_error);
}

test "the ring drops the oldest entry when full" {
    var h: History = .{};
    var buf: [8]u8 = undefined;
    for (0..capacity + 3) |i| {
        const text = std.fmt.bufPrint(&buf, "{d}", .{i}) catch unreachable;
        h.push(text, text, false);
    }
    try std.testing.expectEqual(@as(usize, capacity), h.count);
    try std.testing.expectEqualStrings("3", h.get(0).inputText());
    try std.testing.expectEqualStrings("26", h.get(capacity - 1).inputText());
}

test "clear empties the history" {
    var h: History = .{};
    h.push("a", "b", false);
    h.clear();
    try std.testing.expectEqual(@as(usize, 0), h.count);
}
