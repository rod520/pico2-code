//! Sticky one-shot modifier state for the SHIFT, ALPHA and CTRL keys.
//!
//! - SHIFT and ALPHA are one-shot: tap once to arm them for the next key,
//!   tap again to cancel.
//! - CTRL is the lock key and is itself never locked. CTRL then SHIFT/ALPHA
//!   locks that modifier; tapping a locked modifier (or CTRL then it) unlocks.
//! - Any other key consumes every one-shot; locks persist.

pub const Mode = enum { off, once, locked };

pub const Key = enum { shift, alpha, ctrl };

/// Bit mask used to index keymap layers.
pub const Layer = u3;
pub const layer_shift: Layer = 1;
pub const layer_alpha: Layer = 2;
pub const layer_ctrl: Layer = 4;

pub const State = struct {
    shift: Mode = .off,
    alpha: Mode = .off,
    /// CTRL is armed for the next key; it can never be locked.
    ctrl: bool = false,

    pub fn press(self: *State, key: Key) void {
        switch (key) {
            .ctrl => self.ctrl = !self.ctrl,
            .shift => self.pressTwoState(&self.shift),
            .alpha => self.pressTwoState(&self.alpha),
        }
    }

    fn pressTwoState(self: *State, mode: *Mode) void {
        if (self.ctrl) {
            self.ctrl = false;
            mode.* = if (mode.* == .locked) .off else .locked;
            return;
        }
        mode.* = switch (mode.*) {
            .off => .once,
            .once, .locked => .off,
        };
    }

    /// Layer that applies to the next non-modifier key.
    pub fn layer(self: State) Layer {
        var result: Layer = 0;
        if (self.shift != .off) result |= layer_shift;
        if (self.alpha != .off) result |= layer_alpha;
        if (self.ctrl) result |= layer_ctrl;
        return result;
    }

    /// Call after a non-modifier key was handled: one-shots are used up.
    pub fn consume(self: *State) void {
        if (self.shift == .once) self.shift = .off;
        if (self.alpha == .once) self.alpha = .off;
        self.ctrl = false;
    }

    /// ESC / ON: drop everything including locks.
    pub fn clear(self: *State) void {
        self.* = .{};
    }

    pub fn anyActive(self: State) bool {
        return self.layer() != 0;
    }

    pub fn anyLocked(self: State) bool {
        return self.shift == .locked or self.alpha == .locked;
    }
};

const std = @import("std");

test "one-shot shift is consumed by the next key" {
    var m: State = .{};
    m.press(.shift);
    try std.testing.expectEqual(layer_shift, m.layer());
    m.consume();
    try std.testing.expectEqual(@as(Layer, 0), m.layer());
}

test "tapping a one-shot twice cancels it" {
    var m: State = .{};
    m.press(.alpha);
    m.press(.alpha);
    try std.testing.expect(!m.anyActive());
}

test "ctrl then alpha locks alpha and ctrl is consumed" {
    var m: State = .{};
    m.press(.ctrl);
    m.press(.alpha);
    try std.testing.expectEqual(Mode.locked, m.alpha);
    try std.testing.expect(!m.ctrl);
    m.consume();
    try std.testing.expectEqual(layer_alpha, m.layer());
}

test "ctrl then shift locks shift" {
    var m: State = .{};
    m.press(.ctrl);
    m.press(.shift);
    try std.testing.expectEqual(Mode.locked, m.shift);
    m.consume();
    try std.testing.expectEqual(layer_shift, m.layer());
}

test "ctrl itself never locks" {
    var m: State = .{};
    m.press(.ctrl);
    m.consume();
    try std.testing.expect(!m.ctrl);
    m.press(.ctrl);
    m.press(.ctrl);
    try std.testing.expect(!m.ctrl);
}

test "tapping a locked modifier unlocks it" {
    var m: State = .{};
    m.press(.ctrl);
    m.press(.alpha);
    m.press(.alpha);
    try std.testing.expectEqual(Mode.off, m.alpha);
}

test "ctrl then the locked modifier unlocks it" {
    var m: State = .{};
    m.press(.ctrl);
    m.press(.shift);
    m.press(.ctrl);
    m.press(.shift);
    try std.testing.expectEqual(Mode.off, m.shift);
}

test "a lock combines with a one-shot" {
    var m: State = .{};
    m.press(.ctrl);
    m.press(.alpha);
    m.press(.shift);
    try std.testing.expectEqual(layer_alpha | layer_shift, m.layer());
    m.consume();
    try std.testing.expectEqual(layer_alpha, m.layer());
}

test "ctrl armed over a lock shows both layers" {
    var m: State = .{};
    m.press(.ctrl);
    m.press(.alpha);
    m.press(.ctrl);
    try std.testing.expectEqual(layer_alpha | layer_ctrl, m.layer());
}

test "clear drops locks" {
    var m: State = .{};
    m.press(.ctrl);
    m.press(.alpha);
    m.clear();
    try std.testing.expect(!m.anyActive());
    try std.testing.expect(!m.anyLocked());
}
