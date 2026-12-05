const input = @import("interface.zig");

var pressed: [60]bool = @splat(false);

/// Typed characters waiting for the calculator, oldest first.
var chars: [32]u8 = undefined;
var char_head: usize = 0;
var char_len: usize = 0;

pub fn interface() input.Interface {
    return .{ .isPressedFn = isPressed, .takeCharFn = takeChar, .heldModifiersFn = heldModifiers };
}

fn isPressed(_: *const input.Interface, key: input.Key) bool {
    return pressed[@intFromEnum(key) - 1];
}

fn takeChar(_: *const input.Interface) ?u8 {
    if (char_len == 0) return null;
    const c = chars[char_head];
    char_head = (char_head + 1) % chars.len;
    char_len -= 1;
    return c;
}

var held: u8 = 0;

fn heldModifiers(_: *const input.Interface) u8 {
    return held;
}

pub fn setHeld(mask: u8) void {
    held = mask;
}

pub fn setKey(key: input.Key, down: bool) void {
    pressed[@intFromEnum(key) - 1] = down;
}

pub fn pushChar(c: u8) void {
    if (char_len == chars.len) return;
    chars[(char_head + char_len) % chars.len] = c;
    char_len += 1;
}

pub fn consumeFrame() void {
    @memset(pressed[0..], false);
    held = 0;
}
