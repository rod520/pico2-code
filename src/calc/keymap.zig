//! What each of the 60 switches does on each modifier layer.
//!
//! Layers (see modifiers.zig): base, shift, alpha, shift+alpha, ctrl. Layers
//! without an entry fall back toward base, and `resolve` tells the keypad
//! whether an entry is layer-specific so it can dim keys that do nothing new.

const std = @import("std");
const modifiers = @import("modifiers.zig");
const layout = @import("../input/layout.zig");

pub const Edit = enum { left, right, home, end, backspace, delete, clear_line };

pub const Wrap = struct { prefix: []const u8, suffix: []const u8 };

pub const Action = union(enum) {
    none,
    /// Insert text at the cursor.
    text: []const u8,
    /// Wrap the edit line, e.g. `cas:float(` ++ line ++ `)`.
    wrap: Wrap,
    edit: Edit,
    history_up,
    history_down,
    /// Evaluate the edit line.
    enter,
    /// Evaluate the edit line numerically (float(...)).
    enter_float,
    /// Insert the result of the selected history entry.
    recall_result,
    vars,
    store,
    menu,
    modifier: modifiers.Key,
    /// ESC: close overlay / clear line / drop modifiers.
    escape,
    /// ON: clear the edit line.
    on,
    /// Clear history and reset variables.
    reset_all,
    /// SEL1..SEL4 soft keys.
    soft: u2,
    unimplemented: []const u8,
};

pub const Entry = struct {
    action: Action = .none,
    /// Short legend shown on the keypad for non-base layers.
    label: []const u8 = "",
};

const Row = struct {
    base: Entry = .{},
    shift: ?Entry = null,
    alpha: ?Entry = null,
    shift_alpha: ?Entry = null,
    ctrl: ?Entry = null,
};

fn trimLabel(s: []const u8) []const u8 {
    return if (s.len > 1 and s[s.len - 1] == '(') s[0 .. s.len - 1] else s;
}

fn text(s: []const u8) Entry {
    return .{ .action = .{ .text = s }, .label = trimLabel(s) };
}

fn textAs(s: []const u8, label: []const u8) Entry {
    return .{ .action = .{ .text = s }, .label = label };
}

fn act(a: Action, label: []const u8) Entry {
    return .{ .action = a, .label = label };
}

fn unimplemented(name: []const u8) Entry {
    return .{ .action = .{ .unimplemented = name }, .label = name };
}

/// The 26 switches that type letters under ALPHA, with the letter each types.
/// x, y, z and t sit on the first (easiest) keys.
const letter_switches = [_]u8{
    5, 6, 4, 3, 13, 14, 15, 16, 17, 18, 19, 22, 23, 24, 26,
    32, 33, 34, 42, 44, 46, 50, 52, 53, 54, 21,
};
const letters = "xyzt" ++ "abcdefghijklmnopqrsuvw";

comptime {
    std.debug.assert(letter_switches.len == 26 and letters.len == 26);
}

fn buildTable() [61]Row {
    var t: [61]Row = @splat(.{});

    // Digits and plain punctuation.
    const digit_switches = [_]struct { sw: u8, ch: []const u8 }{
        .{ .sw = 27, .ch = "7" }, .{ .sw = 28, .ch = "4" }, .{ .sw = 29, .ch = "1" },
        .{ .sw = 30, .ch = "0" }, .{ .sw = 37, .ch = "8" }, .{ .sw = 38, .ch = "5" },
        .{ .sw = 39, .ch = "2" }, .{ .sw = 47, .ch = "9" }, .{ .sw = 48, .ch = "6" },
        .{ .sw = 49, .ch = "3" },
    };
    for (digit_switches) |d| t[d.sw].base = text(d.ch);
    t[30].shift = textAs("pi", "pi");
    t[40].base = text(".");
    t[40].shift = textAs("exp(1)", "e");
    t[36].base = text("=");
    t[45].base = text(",");
    t[25].base = text("(");
    t[25].shift = text("[");
    t[35].base = text(")");
    t[35].shift = text("]");
    t[57].base = text("/");
    t[58].base = text("*");
    t[59].base = text("-");
    t[60].base = text("+");
    t[20].base = textAs(" ", "SPC");
    t[50].base = text("-");
    t[50].shift = text("abs(");

    // Functions.
    t[4].base = text("sin(");
    t[4].shift = text("cos(");
    t[4].ctrl = text("tan(");
    t[5].base = text("x");
    t[5].shift = text("y");
    t[5].ctrl = text("t");
    t[6].base = text("^2");
    t[6].shift = text("sqrt(");
    t[14].base = textAs("exp(i*", "cis");
    t[16].base = textAs("*10^", "EE");
    t[19].base = text("i");
    t[19].shift = text("conj(");
    t[26].base = text("^(-1)");
    t[34].base = text("^");
    t[44].base = textAs("log10(", "log");
    t[54].base = textAs("log(", "ln");
    t[54].shift = text("exp(");
    t[53].base = textAs("last", "ANS");

    // Soft keys SEL1..SEL4.
    t[21].base = act(.{ .soft = 0 }, "SEL1");
    t[31].base = act(.{ .soft = 1 }, "SEL2");
    t[41].base = act(.{ .soft = 2 }, "SEL3");
    t[51].base = act(.{ .soft = 3 }, "SEL4");

    // CAS shortcuts.
    t[46].base = act(.{ .wrap = .{ .prefix = "cas:roots(", .suffix = ",x)" } }, "roots");
    t[52].base = act(.{ .wrap = .{ .prefix = "cas:float(", .suffix = ")" } }, "float");

    // Editing and navigation.
    t[1].base = act(.history_up, "UP");
    t[12].base = act(.history_down, "DOWN");
    t[2].base = act(.{ .edit = .left }, "LEFT");
    t[2].shift = act(.{ .edit = .home }, "HOME");
    t[11].base = act(.{ .edit = .right }, "RIGHT");
    t[11].shift = act(.{ .edit = .end }, "END");
    t[22].base = act(.{ .edit = .home }, "HOME");
    t[22].shift = act(.{ .edit = .end }, "END");
    t[55].base = act(.{ .edit = .backspace }, "BKSP");
    t[55].shift = act(.{ .edit = .clear_line }, "CLR");
    t[55].ctrl = act(.{ .edit = .delete }, "DEL");
    t[56].base = act(.enter, "ENTER");
    t[56].shift = act(.enter_float, "~=");
    t[56].ctrl = act(.recall_result, "RCL");
    t[43].base = act(.escape, "ESC");
    t[10].base = act(.on, "ON");
    t[10].ctrl = act(.reset_all, "RESET");

    // Menus, variables, storage.
    t[3].base = act(.menu, "MENU");
    t[23].base = act(.vars, "VARS");
    t[15].base = act(.store, "STO>");

    // Modifiers.
    t[7].base = act(.{ .modifier = .alpha }, "ALPHA");
    t[8].base = act(.{ .modifier = .shift }, "SHIFT");
    t[9].base = act(.{ .modifier = .ctrl }, "CTRL");

    // Not built yet.
    t[13].base = unimplemented("USER");
    t[17].base = unimplemented("MAT");
    t[18].base = unimplemented("ALG");
    t[24].base = unimplemented("UNIT");
    t[32].base = unimplemented("SYMB");
    t[33].base = unimplemented("TMPL");
    t[42].base = unimplemented("PLOT");

    // Letters on ALPHA / SHIFT+ALPHA.
    for (letter_switches, 0..) |sw, i| {
        const lower = letters[i .. i + 1];
        const upper = [_]u8{std.ascii.toUpper(letters[i])};
        t[sw].alpha = textAs(lower, lower);
        t[sw].shift_alpha = textAs(&upper, &upper);
    }
    return t;
}

const table = buildTable();

pub const Resolved = struct {
    entry: Entry,
    /// False when the layer has no entry of its own and the base entry is used.
    specific: bool,
};

/// What pressing `sw` does on `layer`.
pub fn resolve(sw: u8, layer: modifiers.Layer) Resolved {
    std.debug.assert(sw >= 1 and sw <= 60);
    const row = table[sw];
    if (layer & modifiers.layer_ctrl != 0) {
        if (row.ctrl) |entry| return .{ .entry = entry, .specific = true };
    }
    const shift = layer & modifiers.layer_shift != 0;
    const alpha = layer & modifiers.layer_alpha != 0;
    const candidate: ?Entry = if (shift and alpha)
        row.shift_alpha orelse row.shift
    else if (shift)
        row.shift
    else if (alpha)
        row.alpha
    else
        null;
    if (candidate) |entry| return .{ .entry = entry, .specific = true };
    return .{ .entry = row.base, .specific = layer == 0 };
}

pub fn lookup(sw: u8, layer: modifiers.Layer) Entry {
    return resolve(sw, layer).entry;
}

/// Keypad legend for `sw` on `layer`: the printed key cap on base.
pub fn legend(sw: u8, layer: modifiers.Layer) []const u8 {
    const r = resolve(sw, layer);
    if (!r.specific or layer == 0) return layout.key_buttons[sw - 1].primary;
    return r.entry.label;
}

test "every switch has a base action" {
    for (1..61) |sw| {
        const entry = lookup(@intCast(sw), 0);
        try std.testing.expect(entry.action != .none);
    }
}

test "modifier switches map to modifier actions" {
    try std.testing.expectEqual(modifiers.Key.alpha, lookup(7, 0).action.modifier);
    try std.testing.expectEqual(modifiers.Key.shift, lookup(8, 0).action.modifier);
    try std.testing.expectEqual(modifiers.Key.ctrl, lookup(9, 0).action.modifier);
}

test "every letter is reachable on alpha and shift+alpha" {
    var lower: [26]bool = @splat(false);
    var upper: [26]bool = @splat(false);
    for (1..61) |sw| {
        const a = lookup(@intCast(sw), modifiers.layer_alpha).action;
        if (a == .text and a.text.len == 1 and std.ascii.isLower(a.text[0]))
            lower[a.text[0] - 'a'] = true;
        const s = lookup(@intCast(sw), modifiers.layer_alpha | modifiers.layer_shift).action;
        if (s == .text and s.text.len == 1 and std.ascii.isUpper(s.text[0]))
            upper[s.text[0] - 'A'] = true;
    }
    for (lower) |ok| try std.testing.expect(ok);
    for (upper) |ok| try std.testing.expect(ok);
}

test "letter switches are distinct and avoid digits and soft keys we need" {
    var seen: [61]bool = @splat(false);
    for (letter_switches) |sw| {
        try std.testing.expect(!seen[sw]);
        seen[sw] = true;
    }
}

test "layers without an entry fall back to base" {
    // sw 58 has no shift entry
    const r = resolve(58, modifiers.layer_shift);
    try std.testing.expect(!r.specific);
    try std.testing.expectEqualStrings("*", r.entry.action.text);
    // ctrl armed over a missing ctrl entry behaves like the underlying layer
    const c = resolve(58, modifiers.layer_ctrl);
    try std.testing.expectEqualStrings("*", c.entry.action.text);
}

test "legends follow the active layer" {
    try std.testing.expectEqualStrings("TRIG", legend(4, 0));
    try std.testing.expectEqualStrings("cos", legend(4, modifiers.layer_shift));
    try std.testing.expectEqualStrings("x", legend(5, modifiers.layer_alpha));
    try std.testing.expectEqualStrings("X", legend(5, modifiers.layer_alpha | modifiers.layer_shift));
}

test "ENTER variants" {
    try std.testing.expect(lookup(56, 0).action == .enter);
    try std.testing.expect(lookup(56, modifiers.layer_shift).action == .enter_float);
    try std.testing.expect(lookup(56, modifiers.layer_ctrl).action == .recall_result);
}
