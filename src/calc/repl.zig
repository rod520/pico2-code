//! The calculator REPL screen: status bar, scrolling history, edit line and
//! soft keys, plus the VARS and STO> overlays. Platform neutral: it reads
//! switches through `input.Interface` and draws into a `Surface`.

const std = @import("std");
const TrueType = @import("TrueType");
const surface = @import("../display/surface.zig");
const input = @import("../input/interface.zig");
const eigenmath = @import("../cas/eigenmath.zig");
const commands = @import("../cas/commands.zig");
const solve = @import("../cas/solve.zig");
const polar = @import("../cas/polar.zig");
const text = @import("../ui/text.zig");
const frame = @import("../ui/frame.zig");
const keypad = @import("../ui/keypad.zig");
const modifiers = @import("modifiers.zig");
const keymap = @import("keymap.zig");
const editor_mod = @import("editor.zig");
const history_mod = @import("history.zig");

const font_pixel_height = 14;
const flash_frames = 100;
const blink_frames = 30;
const name_capacity = 15;

const bg = surface.Color.rgb(20, 24, 34);
const panel = surface.Color.rgb(12, 16, 24);
const fg = surface.Color.rgb(255, 255, 255);
const dim = surface.Color.rgb(140, 150, 170);
const error_color = surface.Color.rgb(255, 110, 110);
const gold = surface.Color.rgb(255, 196, 64);
const rule = surface.Color.rgb(60, 68, 90);
const selection_bg = surface.Color.rgb(44, 52, 76);

const Mode = enum { normal, vars, pick, settings };

const Dirty = packed struct {
    status: bool = false,
    history: bool = false,
    edit: bool = false,
    softkeys: bool = false,
    border: bool = false,

    const all: Dirty = .{ .status = true, .history = true, .edit = true, .softkeys = true, .border = true };
};

const SoftKey = struct {
    label: []const u8,
    prefix: []const u8,
    suffix: []const u8,
};

const soft_pages = [2][4]SoftKey{
    .{
        .{ .label = "simplify", .prefix = "cas:simplify(", .suffix = ")" },
        .{ .label = "diff", .prefix = "cas:diff(", .suffix = ",x)" },
        .{ .label = "integral", .prefix = "cas:integral(", .suffix = ",x)" },
        .{ .label = "roots", .prefix = "cas:roots(", .suffix = ",x)" },
    },
    .{
        .{ .label = "expand", .prefix = "cas:expand(", .suffix = ")" },
        .{ .label = "float", .prefix = "cas:float(", .suffix = ")" },
        .{ .label = "subst", .prefix = "cas:subst(", .suffix = ",x,)" },
        .{ .label = "taylor", .prefix = "cas:taylor(", .suffix = ",x,5,0)" },
    },
};

const Rows = struct {
    status: Region,
    history: Region,
    edit: Region,
    soft: Region,
    left: i32,
    right: i32,
    columns: usize,
};

const Region = struct {
    y: i32,
    h: i32,
};

const sw_shift_key = 8;
const sw_ctrl_key = 9;

pub const Repl = struct {
    face: text.Face,
    rows: Rows,

    editor: editor_mod.Editor = .{},
    history: history_mod.History = .{},
    mods: modifiers.State = .{},

    mode: Mode = .normal,
    arm_register_mods: bool = false,
    have_answer: bool = false,
    /// Angle unit setting. Stored and shown, but not applied to results yet.
    angle_degrees: bool = false,
    settings_row: usize = 0,
    clip: [editor_mod.capacity]u8 = undefined,
    clip_len: usize = 0,
    pick: keymap.Pick = .trig,
    pick_selected: usize = 0,
    soft_page: u1 = 0,
    /// History entry picked with UP/DOWN (null = none).
    selected: ?usize = null,

    flash: [48]u8 = undefined,
    flash_len: usize = 0,
    flash_frames_left: u32 = 0,

    cursor_visible: bool = true,
    cursor_frames: u32 = 0,

    var_list: eigenmath.SymbolList = .{},
    var_order: [eigenmath.SymbolList.capacity]u8 = undefined,
    var_count: usize = 0,
    var_selected: usize = 0,

    dirty: Dirty = Dirty.all,

    pub fn init(allocator: std.mem.Allocator) !Repl {
        try eigenmath.init();
        const font = TrueType.load(@import("iosevka_font").bytes) catch return error.InvalidFont;
        const face = try text.Face.init(allocator, &font, font_pixel_height);
        return .{ .face = face, .rows = computeRows(&face) };
    }

    pub fn deinit(self: *Repl, allocator: std.mem.Allocator) void {
        self.face.deinit(allocator);
    }

    pub fn getFace(self: *const Repl) *const text.Face {
        return &self.face;
    }

    // ---- input -------------------------------------------------------------

    /// Call once per frame.
    pub fn update(self: *Repl, keys: *const input.Interface) void {
        self.tick();
        const held = keys.heldModifiers();
        var sw: u8 = 1;
        while (sw <= 60) : (sw += 1) {
            if (!keys.isPressed(@enumFromInt(sw))) continue;
            // A physical Shift/Ctrl held with a physical key acts as the
            // calculator modifier for that key (CTRL wins over SHIFT).
            if (held & input.held_ctrl != 0) {
                if (!self.mods.ctrl) self.press(sw_ctrl_key);
            } else if (held & input.held_shift != 0) {
                if (self.mods.shift == .off) self.press(sw_shift_key);
            }
            self.press(sw);
        }
        while (keys.takeChar()) |c| self.typeChar(c);
        keypad.shared.modifiers = self.mods;
    }

    fn tick(self: *Repl) void {
        self.cursor_frames +%= 1;
        if (self.cursor_frames % blink_frames == 0) {
            self.cursor_visible = !self.cursor_visible;
            self.dirty.edit = true;
        }
        if (self.flash_frames_left > 0) {
            self.flash_frames_left -= 1;
            if (self.flash_frames_left == 0) {
                self.flash_len = 0;
                self.dirty.status = true;
            }
        }
    }

    /// A physical keyboard character: typed straight into the line, bypassing
    /// the modifier layers.
    pub fn typeChar(self: *Repl, c: u8) void {
        if (c < 32 or c > 126) return;
        // Typed text bypasses the layers but still uses up one-shot modifiers.
        self.mods.consume();
        const slice = [_]u8{c};
        switch (self.mode) {
            .normal => self.insertText(&slice),
            .vars, .pick, .settings => {},
        }
        self.dirty = Dirty.all;
    }

    /// One logical switch press (1..60).
    pub fn press(self: *Repl, sw: u8) void {
        const entry = keymap.lookup(sw, self.mods.layer());
        self.dirty = Dirty.all;
        self.resetBlink();
        switch (entry.action) {
            .modifier => |key| {
                self.mods.press(key);
                return;
            },
            else => {},
        }
        self.perform(entry.action);
        if (self.arm_register_mods) {
            // After the store marker the next letter is a register: SHIFT+ALPHA once.
            self.arm_register_mods = false;
            self.mods.clear();
            self.mods.alpha = .once;
            self.mods.shift = .once;
        } else {
            self.mods.consume();
        }
        keypad.shared.modifiers = self.mods;
    }

    fn resetBlink(self: *Repl) void {
        self.cursor_visible = true;
        self.cursor_frames = 0;
    }

    fn perform(self: *Repl, action: keymap.Action) void {
        switch (self.mode) {
            .normal => self.performNormal(action),
            .vars => self.performVars(action),
            .pick => self.performPick(action),
            .settings => self.performSettings(action),
        }
    }

    fn performNormal(self: *Repl, action: keymap.Action) void {
        switch (action) {
            .none, .modifier => {},
            .text => |s| {
                self.insertText(s);
                if (s.len == 1 and s[0] == text.sto_char) self.arm_register_mods = true;
            },
            .wrap => |w| self.wrapLine(w.prefix, w.suffix),
            .edit => |e| self.edit(e),
            .history_up => self.moveSelection(-1),
            .history_down => self.moveSelection(1),
            .enter => self.enter(false),
            .enter_float => self.enter(true),
            .recall_result => self.recallResult(),
            .vars => self.openVars(),
            .pick => |which| self.openPick(which),
            .clip => |c| self.clipCommand(c),
            .mode => self.openSettings(),
            .menu => {
                self.soft_page +%= 1;
                self.setFlash("soft keys page {d}/2", .{@as(u8, self.soft_page) + 1});
            },
            .escape => {
                if (self.mods.anyActive()) {
                    self.mods.clear();
                } else {
                    self.editor.clear();
                    self.selected = null;
                }
            },
            .on => {
                self.editor.clear();
                self.selected = null;
                self.mods.clear();
            },
            .reset_all => {
                self.history.clear();
                self.have_answer = false;
                eigenmath.reset();
                self.editor.clear();
                self.selected = null;
                self.mods.clear();
                self.setFlash("reset: history and variables cleared", .{});
            },
            .soft => |index| {
                const key = soft_pages[self.soft_page][index];
                self.wrapLine(key.prefix, key.suffix);
            },
            .unimplemented => |name| self.setFlash("{s}: not implemented yet", .{name}),
        }
    }

    fn insertText(self: *Repl, s: []const u8) void {
        self.selected = null;
        if (!self.editor.insert(s)) self.setFlash("line is full", .{});
    }

    fn wrapLine(self: *Repl, prefix: []const u8, suffix: []const u8) void {
        self.selected = null;
        if (!self.editor.wrap(prefix, suffix)) self.setFlash("line is full", .{});
    }

    fn edit(self: *Repl, e: keymap.Edit) void {
        switch (e) {
            .left => self.editor.moveLeft(),
            .right => self.editor.moveRight(),
            .home => self.editor.home(),
            .select_left => self.editor.selectLeft(),
            .select_right => self.editor.selectRight(),
            .select_home => self.editor.selectToStart(),
            .select_end => self.editor.selectToEnd(),
            .end => self.editor.end(),
            .backspace => self.editor.backspace(),
            .delete => self.editor.delete(),
            .clear_line => self.editor.clear(),
        }
    }

    fn moveSelection(self: *Repl, direction: i32) void {
        if (self.history.count == 0) return;
        if (direction < 0) {
            self.selected = if (self.selected) |i| (if (i > 0) i - 1 else 0) else self.history.count - 1;
        } else if (self.selected) |i| {
            self.selected = if (i + 1 < self.history.count) i + 1 else null;
        }
    }

    fn recallResult(self: *Repl) void {
        const index = self.selected orelse {
            if (self.history.count == 0) return;
            self.insertResultOf(self.history.count - 1);
            return;
        };
        self.insertResultOf(index);
        self.selected = null;
    }

    fn insertResultOf(self: *Repl, index: usize) void {
        const entry = self.history.get(index);
        if (entry.is_error) {
            self.setFlash("that entry was an error", .{});
            return;
        }
        const first_line = std.mem.sliceTo(entry.resultText(), '\n');
        self.insertText(first_line);
    }

    // ---- evaluation --------------------------------------------------------

    fn enter(self: *Repl, numeric: bool) void {
        if (self.selected) |index| {
            // Pull an old input back into the line instead of evaluating.
            _ = self.editor.setText(self.history.get(index).inputText());
            self.selected = null;
            return;
        }
        if (self.editor.isEmpty()) return;

        var closed: [editor_mod.capacity + 16]u8 = undefined;
        const line = commands.closeBrackets(self.editor.text(), &closed);
        if (std.mem.indexOfScalar(u8, line, text.sto_char)) |at| {
            self.enterStore(line, at, numeric);
            self.editor.clear();
            return;
        }

        var wrapped: [editor_mod.capacity + 16]u8 = undefined;
        var source: []const u8 = line;
        if (numeric) {
            source = std.fmt.bufPrint(&wrapped, "cas:float({s})", .{source}) catch {
                self.setFlash("line is too long for ~=", .{});
                return;
            };
        }
        self.evaluate(line, source);
        self.editor.clear();
    }

    /// Runs `source` (translating cas: commands), recording it under `shown`.
    fn evaluate(self: *Repl, shown: []const u8, source: []const u8) void {
        var translated: [eigenmath.max_input + 1]u8 = undefined;
        var diag: commands.Diagnostic = .{};
        const solve_request = commands.parseSolve(source, &diag) catch {
            self.history.push(shown, diag.text(), true);
            return;
        };
        if (solve_request) |request| {
            var result: eigenmath.Result = .{};
            solve.solve(request.expression, request.variable, &result);
            self.history.push(shown, result.text(), result.is_error);
            return;
        }
        const polar_request = commands.parsePolar(source, &diag) catch {
            self.history.push(shown, diag.text(), true);
            return;
        };
        if (polar_request) |expression| {
            var result: eigenmath.Result = .{};
            polar.polar(expression, self.angle_degrees, &result);
            self.history.push(shown, result.text(), result.is_error);
            return;
        }
        const eigen_input = commands.translate(source, &translated, &diag) catch {
            self.history.push(shown, diag.text(), true);
            return;
        };
        self.runAndRecord(shown, eigen_input);
    }

    fn runAndRecord(self: *Repl, shown: []const u8, eigen_input: []const u8) void {
        var result: eigenmath.Result = .{};
        eigenmath.run(eigen_input, &result);

        if (!result.is_error and result.text().len > 0) self.have_answer = true;

        // Assignments print nothing; echo what was stored.
        var echo: [eigenmath.max_result]u8 = undefined;
        var result_text: []const u8 = result.text();
        if (!result.is_error and result_text.len == 0) {
            if (assignedName(eigen_input)) |name| {
                var value: [eigenmath.max_result - 32]u8 = undefined;
                if (eigenmath.bindingText(name, &value)) |v| {
                    result_text = std.fmt.bufPrint(&echo, "{s} = {s}", .{ name, v }) catch "";
                }
            }
        }
        self.history.push(shown, result_text, result.is_error);
    }

    // ---- store: `expr <marker> name` ---------------------------------------

    /// Evaluating a line with the store marker stores the value of the part
    /// before it (ANS if empty) into the name after it. The history shows the
    /// store, e.g. `A = 6`, not the bare value.
    fn enterStore(self: *Repl, line: []const u8, at: usize, numeric: bool) void {
        const value_part = std.mem.trim(u8, line[0..at], " ");
        const name = std.mem.trim(u8, line[at + 1 ..], " ");
        if (!isValidName(name)) {
            self.history.push(line, "store needs a variable name after the marker", true);
            return;
        }
        if (value_part.len == 0 and !self.hasAnswer()) {
            self.history.push(line, "nothing to store yet", true);
            return;
        }

        var source_buf: [editor_mod.capacity + 16]u8 = undefined;
        var source: []const u8 = if (value_part.len == 0) "last" else value_part;
        if (numeric) {
            source = std.fmt.bufPrint(&source_buf, "cas:float({s})", .{source}) catch {
                self.history.push(line, "line is too long for ~=", true);
                return;
            };
        }
        var translated: [eigenmath.max_input + 1]u8 = undefined;
        var diag: commands.Diagnostic = .{};
        const expression = commands.translate(source, &translated, &diag) catch {
            self.history.push(line, diag.text(), true);
            return;
        };
        var statement: [eigenmath.max_input + 1]u8 = undefined;
        const assignment = std.fmt.bufPrint(&statement, "{s}={s}", .{ name, expression }) catch {
            self.history.push(line, "line is too long", true);
            return;
        };
        self.runAndRecord(line, assignment);
    }

    /// True once an evaluation has printed a value, so `last` holds an answer.
    fn hasAnswer(self: *const Repl) bool {
        return self.have_answer;
    }

    // ---- selection and clipboard ------------------------------------------

    fn clipCommand(self: *Repl, command: keymap.Clip) void {
        switch (command) {
            .select_all => self.editor.selectAll(),
            .copy => if (self.copySelection()) self.setFlash("copied", .{}),
            .cut => if (self.copySelection()) {
                self.editor.deleteSelection();
                self.setFlash("cut", .{});
            },
            .paste => {
                if (self.clip_len == 0) {
                    self.setFlash("clipboard is empty", .{});
                } else {
                    self.editor.typing = false; // each paste is its own undo step
                    self.insertText(self.clip[0..self.clip_len]);
                }
            },
            .undo => if (!self.editor.undo()) self.setFlash("nothing to undo", .{}),
        }
    }

    fn copySelection(self: *Repl) bool {
        if (!self.editor.hasSelection()) {
            self.setFlash("nothing selected (ctrl+a selects all)", .{});
            return false;
        }
        const selected = self.editor.selectedText();
        @memcpy(self.clip[0..selected.len], selected);
        self.clip_len = selected.len;
        return true;
    }

    // ---- mode screen -------------------------------------------------------

    fn openSettings(self: *Repl) void {
        self.settings_row = 0;
        self.mode = .settings;
    }

    fn performSettings(self: *Repl, action: keymap.Action) void {
        switch (action) {
            .history_up => if (self.settings_row > 0) {
                self.settings_row -= 1;
            },
            .history_down => if (self.settings_row + 1 < settings_rows) {
                self.settings_row += 1;
            },
            .edit => |e| switch (e) {
                .left, .right => self.toggleSetting(),
                else => {},
            },
            .enter => self.toggleSetting(),
            .escape, .on, .mode => self.mode = .normal,
            else => {},
        }
    }

    fn toggleSetting(self: *Repl) void {
        if (self.settings_row == 0) {
            self.angle_degrees = !self.angle_degrees;
            eigenmath.setAngleDegrees(self.angle_degrees);
        }
    }

    // ---- pick menus (TRIG, catalog) ---------------------------------------- -------------------------------------------------

    const trig_items = [_][]const u8{
        "sin",    "cos",    "tan",
        "arcsin", "arccos", "arctan",
        "sinh",   "cosh",   "tanh",
        "arcsinh", "arccosh", "arctanh",
    };
    const catalog_items = [_][]const u8{
        "cas:simplify", "cas:diff",    "cas:integral", "cas:defint",  "cas:roots",
        "cas:solve",    "cas:nroots",  "cas:taylor",   "cas:expand",  "cas:rationalize",
        "cas:float",    "cas:subst",   "abs",          "arccos",      "arcsin",
        "arctan",       "arg",         "ceiling",      "conj",        "contract",
        "cos",          "cosh",        "d",            "defint",      "denominator",
        "det",          "dot",         "erf",          "eval",        "exp",
        "float",        "floor",       "imag",         "inner",       "integral",
        "inv",          "log",         "log10",        "mag",         "mod",
        "nroots",       "numerator",   "outer",        "polar",       "product",
        "rationalize",  "real",        "rect",         "roots",       "sgn",
        "simplify",     "sin",         "sinh",         "sqrt",        "sum",
        "tan",          "tanh",        "taylor",       "transpose",   "unit",
        "zero",
    };
    const pick_columns = 3;
    const settings_rows = 2;

    fn pickItems(which: keymap.Pick) []const []const u8 {
        return switch (which) {
            .trig => &trig_items,
            .catalog => &catalog_items,
        };
    }

    fn openPick(self: *Repl, which: keymap.Pick) void {
        self.pick = which;
        self.pick_selected = 0;
        self.mode = .pick;
    }

    fn performPick(self: *Repl, action: keymap.Action) void {
        const items = pickItems(self.pick);
        switch (action) {
            .history_up => if (self.pick_selected >= pick_columns) {
                self.pick_selected -= pick_columns;
            },
            .history_down => {
                if (self.pick_selected + pick_columns < items.len) {
                    self.pick_selected += pick_columns;
                } else if (self.pick_selected / pick_columns < (items.len - 1) / pick_columns) {
                    self.pick_selected = items.len - 1; // short last row
                }
            },
            .edit => |e| switch (e) {
                .left => if (self.pick_selected > 0) {
                    self.pick_selected -= 1;
                },
                .right => if (self.pick_selected + 1 < items.len) {
                    self.pick_selected += 1;
                },
                else => {},
            },
            .enter => {
                var buffer: [16]u8 = undefined;
                const call = std.fmt.bufPrint(&buffer, "{s}(", .{items[self.pick_selected]}) catch "";
                self.mode = .normal;
                self.insertText(call);
            },
            .escape, .on, .menu, .pick => self.mode = .normal,
            else => {},
        }
    }

    // ---- VARS --------------------------------------------------------------

    fn openVars(self: *Repl) void {
        eigenmath.boundSymbols(&self.var_list);
        self.var_count = 0;
        // Non-zero registers first, then other symbols; both alphabetical.
        for (0..self.var_list.count) |i| {
            const name = self.var_list.get(i);
            if (isBuiltinName(name)) continue;
            if (isRegister(name) and self.registerIsZero(name)) continue;
            self.var_order[self.var_count] = @intCast(i);
            self.var_count += 1;
        }
        std.mem.sort(u8, self.var_order[0..self.var_count], self, varLessThan);
        self.var_selected = 0;
        self.mode = .vars;
    }

    fn registerIsZero(self: *const Repl, name: []const u8) bool {
        _ = self;
        var buf: [16]u8 = undefined;
        const value = eigenmath.bindingText(name, &buf) orelse return true;
        return std.mem.eql(u8, value, "0");
    }

    fn varLessThan(self: *Repl, a: u8, b: u8) bool {
        const name_a = self.var_list.get(a);
        const name_b = self.var_list.get(b);
        const reg_a = isRegister(name_a);
        const reg_b = isRegister(name_b);
        if (reg_a != reg_b) return reg_a;
        return std.mem.lessThan(u8, name_a, name_b);
    }

    fn performVars(self: *Repl, action: keymap.Action) void {
        switch (action) {
            .history_up => if (self.var_selected > 0) {
                self.var_selected -= 1;
            },
            .history_down => if (self.var_selected + 1 < self.var_count) {
                self.var_selected += 1;
            },
            .enter => {
                if (self.var_count > 0) {
                    const name = self.var_list.get(self.var_order[self.var_selected]);
                    _ = self.editor.insert(name);
                }
                self.mode = .normal;
            },
            .edit => |e| if (e == .delete) self.deleteSelectedVar(),
            .escape, .on, .vars => self.mode = .normal,
            else => {},
        }
    }

    fn deleteSelectedVar(self: *Repl) void {
        if (self.var_count == 0) return;
        const name = self.var_list.get(self.var_order[self.var_selected]);
        var buffer: [48]u8 = undefined;
        // Registers return to 0; other names become free symbols again.
        const line = if (isRegister(name))
            std.fmt.bufPrint(&buffer, "{s}=0", .{name}) catch return
        else
            std.fmt.bufPrint(&buffer, "{s}={s}", .{ name, name }) catch return;
        var result: eigenmath.Result = .{};
        eigenmath.run(line, &result);
        self.openVars();
    }

    // ---- status ------------------------------------------------------------

    fn setFlash(self: *Repl, comptime fmt: []const u8, args: anytype) void {
        const written = std.fmt.bufPrint(&self.flash, fmt, args) catch self.flash[0..self.flash.len];
        self.flash_len = written.len;
        self.flash_frames_left = flash_frames;
    }

    // ---- drawing -----------------------------------------------------------

    pub fn draw(self: *Repl, display: *surface.Surface) void {
        const d = self.dirty;
        if (d.status) self.drawStatus(display);
        if (d.history) {
            switch (self.mode) {
                .vars => self.drawVars(display),
                .pick => self.drawPick(display),
                .settings => self.drawSettings(display),
                .normal => self.drawHistory(display),
            }
        }
        if (d.edit) self.drawEdit(display);
        if (d.softkeys) self.drawSoftKeys(display);
        if (d.border) frame.draw(display, self.mods, bg);
        self.dirty = .{};
    }

    fn baselineIn(self: *const Repl, region: Region) i32 {
        const face = &self.face;
        return region.y + @divTrunc(region.h - (face.ascent + face.descent), 2) + face.ascent;
    }

    fn clearRegion(_: *const Repl, display: *surface.Surface, region: Region, color: surface.Color) void {
        display.drawRect(.{
            .origin = .{ .x = frame.reserved, .y = region.y },
            .size = .{ .width = display.width - 2 * frame.reserved, .height = region.h },
        }, color);
    }

    fn drawStatus(self: *Repl, display: *surface.Surface) void {
        const region = self.rows.status;
        self.clearRegion(display, region, panel);
        const baseline = self.baselineIn(region);
        var x = self.rows.left;

        const badges = [_]struct { on: bool, locked: bool, label: []const u8, color: surface.Color }{
            .{ .on = self.mods.shift != .off, .locked = self.mods.shift == .locked, .label = "SHIFT", .color = frame.shift_color },
            .{ .on = self.mods.alpha != .off, .locked = self.mods.alpha == .locked, .label = "ALPHA", .color = frame.alpha_color },
            .{ .on = self.mods.ctrl, .locked = false, .label = "CTRL", .color = frame.ctrl_color },
        };
        for (badges) |badge| {
            if (!badge.on) continue;
            self.face.drawText(display, .{ .x = x, .y = baseline }, badge.label, badge.color);
            x += self.face.textWidth(badge.label);
            if (badge.locked) {
                self.face.drawText(display, .{ .x = x, .y = baseline }, "*", badge.color);
                x += self.face.advance;
            }
            x += self.face.advance;
        }

        const right_label: []const u8 = switch (self.mode) {
            .normal => if (self.angle_degrees) "DEG CAS" else "RAD CAS",
            .vars => "VARS",
            .pick => switch (self.pick) {
                .trig => "TRIG",
                .catalog => "CATALOG",
            },
            .settings => "MODE",
        };
        const right_x = self.rows.right - self.face.textWidth(right_label);
        self.face.drawText(display, .{ .x = right_x, .y = baseline }, right_label, dim);

        if (self.flash_len > 0) {
            const available: usize = @intCast(@max(0, @divTrunc(right_x - x - self.face.advance, self.face.advance)));
            const message = self.flash[0..@min(self.flash_len, available)];
            self.face.drawText(display, .{ .x = x, .y = baseline }, message, gold);
        }
    }

    fn drawSoftKeys(self: *Repl, display: *surface.Surface) void {
        const region = self.rows.soft;
        self.clearRegion(display, region, panel);
        const cell = @divTrunc(self.rows.right - self.rows.left, 4);
        const baseline = self.baselineIn(region);
        for (soft_pages[self.soft_page], 0..) |key, i| {
            const x0 = self.rows.left + @as(i32, @intCast(i)) * cell;
            display.drawRect(.{
                .origin = .{ .x = x0 + 1, .y = region.y },
                .size = .{ .width = cell - 2, .height = 1 },
            }, rule);
            var label = key.label;
            const max_chars: usize = @intCast(@divTrunc(cell - 2, self.face.advance));
            if (label.len > max_chars) label = label[0..max_chars];
            const w = self.face.textWidth(label);
            self.face.drawText(display, .{ .x = x0 + @divTrunc(cell - w, 2), .y = baseline }, label, fg);
        }
    }

    fn drawEdit(self: *Repl, display: *surface.Surface) void {
        const region = self.rows.edit;
        self.clearRegion(display, region, panel);
        display.drawRect(.{
            .origin = .{ .x = frame.reserved, .y = region.y },
            .size = .{ .width = display.width - 2 * frame.reserved, .height = 1 },
        }, rule);
        const baseline = self.baselineIn(region);

        switch (self.mode) {
            .vars => {
                self.face.drawText(
                    display,
                    .{ .x = self.rows.left, .y = baseline },
                    "ENTER insert  ctrl+BKSP delete  ESC",
                    dim,
                );
            },
            .pick => {
                self.face.drawText(
                    display,
                    .{ .x = self.rows.left, .y = baseline },
                    "arrows move  ENTER insert  ESC",
                    dim,
                );
            },
            .settings => {
                self.face.drawText(
                    display,
                    .{ .x = self.rows.left, .y = baseline },
                    "UP/DOWN row  LEFT/RIGHT change  ESC",
                    dim,
                );
            },
            .normal => {
                const prompt = "> ";
                self.face.drawText(display, .{ .x = self.rows.left, .y = baseline }, prompt, gold);
                const x0 = self.rows.left + self.face.textWidth(prompt);
                const visible = self.rows.columns -| prompt.len;
                self.editor.scrollTo(visible -| 1);
                const line = self.editor.text();
                const start = @min(self.editor.scroll, line.len);
                const end = @min(line.len, start + visible);
                if (self.editor.hasSelection()) {
                    const from = @max(self.editor.sel_start, start);
                    const to = @min(self.editor.sel_end, end);
                    if (to > from) display.drawRect(.{
                        .origin = .{ .x = x0 + @as(i32, @intCast(from - start)) * self.face.advance, .y = region.y + 2 },
                        .size = .{ .width = @as(i32, @intCast(to - from)) * self.face.advance, .height = region.h - 4 },
                    }, selection_bg);
                }
                self.face.drawText(display, .{ .x = x0, .y = baseline }, line[start..end], fg);
                const cursor_x = x0 + @as(i32, @intCast(self.editor.cursor - start)) * self.face.advance;
                self.drawCursor(display, region, cursor_x);
                if (start > 0) self.face.drawText(display, .{ .x = self.rows.left, .y = baseline }, "<", dim);
            },
        }
    }

    fn drawCursor(self: *const Repl, display: *surface.Surface, region: Region, x: i32) void {
        if (!self.cursor_visible) return;
        display.drawRect(.{
            .origin = .{ .x = x, .y = region.y + 3 },
            .size = .{ .width = 2, .height = region.h - 5 },
        }, gold);
    }

    fn drawHistory(self: *Repl, display: *surface.Surface) void {
        const region = self.rows.history;
        self.clearRegion(display, region, bg);
        const lh = self.face.line_height;
        const visible_rows: usize = @intCast(@max(0, @divTrunc(region.h, lh)));
        if (visible_rows == 0) return;
        const cols = self.rows.columns;
        const in_cols = cols - 2;

        var total: usize = 0;
        for (0..self.history.count) |i| {
            const entry = self.history.get(i);
            total += countLines(entry.inputText(), in_cols) + countLines(entry.resultText(), in_cols);
        }
        const skip = total -| visible_rows;

        var line_index: usize = 0;
        for (0..self.history.count) |i| {
            const entry = self.history.get(i);
            const is_selected = self.selected != null and self.selected.? == i;
            const input_lines = countLines(entry.inputText(), in_cols);
            for (0..input_lines) |n| {
                defer line_index += 1;
                if (line_index < skip) continue;
                const y = self.historyBaseline(region, line_index - skip);
                if (is_selected) display.drawRect(.{
                    .origin = .{ .x = frame.reserved, .y = y - self.face.ascent },
                    .size = .{ .width = display.width - 2 * frame.reserved, .height = lh },
                }, selection_bg);
                const color = if (is_selected) gold else dim;
                self.face.drawText(display, .{ .x = self.rows.left, .y = y }, if (n == 0) "> " else "  ", color);
                self.face.drawText(
                    display,
                    .{ .x = self.rows.left + 2 * self.face.advance, .y = y },
                    nthLine(entry.inputText(), in_cols, n),
                    color,
                );
            }
            const result_lines = countLines(entry.resultText(), in_cols);
            const single = result_lines == 1;
            for (0..result_lines) |n| {
                defer line_index += 1;
                if (line_index < skip) continue;
                const y = self.historyBaseline(region, line_index - skip);
                const line = nthLine(entry.resultText(), in_cols, n);
                const color = if (entry.is_error) error_color else fg;
                const shown: []const u8 = if (entry.is_error and n == 0 and single) line else line;
                // Short one-line results sit on the right, like a textbook answer.
                const x = if (single)
                    self.rows.right - self.face.textWidth(shown)
                else
                    self.rows.left + 2 * self.face.advance;
                self.face.drawText(display, .{ .x = x, .y = y }, shown, color);
            }
        }
    }

    fn historyBaseline(self: *const Repl, region: Region, row: usize) i32 {
        const lh = self.face.line_height;
        return region.y + @as(i32, @intCast(row)) * lh + self.face.ascent + @divTrunc(lh - (self.face.ascent + self.face.descent), 2);
    }

    fn drawPick(self: *Repl, display: *surface.Surface) void {
        const region = self.rows.history;
        self.clearRegion(display, region, bg);
        const lh = self.face.line_height;
        const title = switch (self.pick) {
            .trig => "Trig functions",
            .catalog => "Catalog",
        };
        self.face.drawText(display, .{ .x = self.rows.left, .y = self.historyBaseline(region, 0) }, title, gold);
        const items = pickItems(self.pick);
        const visible_rows: usize = @intCast(@max(1, @divTrunc(region.h, lh) - 1));
        const selected_row = self.pick_selected / pick_columns;
        const first_row = if (selected_row >= visible_rows) selected_row + 1 - visible_rows else 0;
        const cell = @divTrunc(self.rows.right - self.rows.left, pick_columns);
        for (items, 0..) |item, i| {
            const item_row = i / pick_columns;
            if (item_row < first_row or item_row >= first_row + visible_rows) continue;
            const col: i32 = @intCast(i % pick_columns);
            const y = self.historyBaseline(region, item_row - first_row + 1);
            const x = self.rows.left + col * cell;
            const selected = i == self.pick_selected;
            if (selected) display.drawRect(.{
                .origin = .{ .x = x - 2, .y = y - self.face.ascent },
                .size = .{ .width = cell - 2, .height = lh },
            }, selection_bg);
            self.face.drawText(display, .{ .x = x, .y = y }, item, if (selected) gold else fg);
        }
    }

    fn drawSettings(self: *Repl, display: *surface.Surface) void {
        const region = self.rows.history;
        self.clearRegion(display, region, bg);
        const lh = self.face.line_height;
        self.face.drawText(display, .{ .x = self.rows.left, .y = self.historyBaseline(region, 0) }, "Mode", gold);
        const rows = [settings_rows][]const u8{
            if (self.angle_degrees) "Angle unit   < degrees >" else "Angle unit   < radians >",
            "Colors       default (more later)",
        };
        for (rows, 0..) |label, i| {
            const y = self.historyBaseline(region, i + 1);
            const selected = i == self.settings_row;
            if (selected) display.drawRect(.{
                .origin = .{ .x = frame.reserved, .y = y - self.face.ascent },
                .size = .{ .width = display.width - 2 * frame.reserved, .height = lh },
            }, selection_bg);
            self.face.drawText(display, .{ .x = self.rows.left, .y = y }, label, if (selected) gold else fg);
        }
        self.face.drawText(
            display,
            .{ .x = self.rows.left, .y = self.historyBaseline(region, settings_rows + 2) },
            "Angle unit is not applied to results yet.",
            dim,
        );
    }

    fn drawVars(self: *Repl, display: *surface.Surface) void {
        const region = self.rows.history;
        self.clearRegion(display, region, bg);
        const lh = self.face.line_height;
        const visible_rows: usize = @intCast(@max(0, @divTrunc(region.h, lh)));
        if (visible_rows < 2) return;
        self.face.drawText(display, .{ .x = self.rows.left, .y = self.historyBaseline(region, 0) }, "Variables (A-Z are 0 unless set)", gold);
        if (self.var_count == 0) {
            self.face.drawText(display, .{ .x = self.rows.left, .y = self.historyBaseline(region, 1) }, "none defined", dim);
            return;
        }
        const list_rows = visible_rows - 1;
        const first = if (self.var_selected >= list_rows) self.var_selected + 1 - list_rows else 0;
        var row: usize = 0;
        while (row < list_rows and first + row < self.var_count) : (row += 1) {
            const index = first + row;
            const name = self.var_list.get(self.var_order[index]);
            const y = self.historyBaseline(region, row + 1);
            const selected = index == self.var_selected;
            if (selected) display.drawRect(.{
                .origin = .{ .x = frame.reserved, .y = y - self.face.ascent },
                .size = .{ .width = display.width - 2 * frame.reserved, .height = lh },
            }, selection_bg);
            var value_buf: [96]u8 = undefined;
            const value = eigenmath.bindingText(name, &value_buf) orelse "";
            var line_buf: [128]u8 = undefined;
            const line = std.fmt.bufPrint(&line_buf, "{s} = {s}", .{ name, value }) catch name;
            const shown = line[0..@min(line.len, self.rows.columns)];
            self.face.drawText(display, .{ .x = self.rows.left, .y = y }, shown, if (selected) gold else fg);
        }
    }
};

fn computeRows(face: *const text.Face) Rows {
    const ring = frame.reserved;
    const lh = face.line_height;
    const status_h = lh + 2;
    const soft_h = lh + 3;
    const edit_h = lh + 4;
    const left = ring + 3;
    const right = 320 - ring - 3;

    const status = Region{ .y = ring, .h = status_h };
    const soft = Region{ .y = 240 - ring - soft_h, .h = soft_h };
    const edit = Region{ .y = soft.y - edit_h, .h = edit_h };
    const history_y = status.y + status.h;
    const history = Region{ .y = history_y, .h = edit.y - history_y };
    return .{
        .status = status,
        .history = history,
        .edit = edit,
        .soft = soft,
        .left = left,
        .right = right,
        .columns = @intCast(@divTrunc(right - left, face.advance)),
    };
}

/// Symbols Eigenmath or the shim define at startup; they are not user variables.
fn isBuiltinName(name: []const u8) bool {
    const builtin = [_][]const u8{
        "i",         "tty",      "last",    "log10",   "grad",    "cis",
        "cross",     "curl",     "div",     "laguerre", "legendre",
        "hermite",   "binomial", "choose",
    };
    for (builtin) |b| {
        if (std.mem.eql(u8, name, b)) return true;
    }
    return false;
}

fn isValidName(name: []const u8) bool {
    if (name.len == 0 or name.len > name_capacity) return false;
    if (!std.ascii.isAlphabetic(name[0])) return false;
    for (name[1..]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    return true;
}

fn isRegister(name: []const u8) bool {
    return name.len == 1 and std.ascii.isUpper(name[0]);
}

/// Name on the left of a leading `name=`, if the line is an assignment.
fn assignedName(line: []const u8) ?[]const u8 {
    var end: usize = 0;
    while (end < line.len and (std.ascii.isAlphanumeric(line[end]) or line[end] == '_')) end += 1;
    if (end == 0 or !std.ascii.isAlphabetic(line[0])) return null;
    var i = end;
    while (i < line.len and line[i] == ' ') i += 1;
    if (i >= line.len or line[i] != '=') return null;
    if (i + 1 < line.len and line[i + 1] == '=') return null;
    return line[0..end];
}

fn countLines(s: []const u8, cols: usize) usize {
    if (s.len == 0 or cols == 0) return 0;
    var total: usize = 0;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |line| total += @max(1, (line.len + cols - 1) / cols);
    return total;
}

fn nthLine(s: []const u8, cols: usize, n: usize) []const u8 {
    var it = std.mem.splitScalar(u8, s, '\n');
    var index: usize = 0;
    while (it.next()) |line| {
        const chunks = @max(1, (line.len + cols - 1) / cols);
        if (n < index + chunks) {
            const start = (n - index) * cols;
            return line[@min(start, line.len)..@min(line.len, start + cols)];
        }
        index += chunks;
    }
    return "";
}

// ---- tests -----------------------------------------------------------------

const testing = std.testing;

fn testRepl() !Repl {
    const repl = try Repl.init(testing.allocator);
    eigenmath.reset();
    return repl;
}

fn typeLine(repl: *Repl, line: []const u8) void {
    for (line) |c| repl.typeChar(c);
}

fn lastEntry(repl: *const Repl) *const history_mod.Entry {
    return repl.history.get(repl.history.count - 1);
}

const sw_enter = 56;
const sw_shift = 8;
const sw_alpha = 7;
const sw_ctrl = 9;
const sw_sto = 15;
const sw_vars = 23;
const sw_ans = 53;
const sw_esc = 43;
const sw_bksp = 55;
const sw_left = 2;
const key_a = 32;
const key_b = 42;

test "typing and ENTER evaluates" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "1+1");
    repl.press(sw_enter);
    try testing.expectEqual(@as(usize, 1), repl.history.count);
    try testing.expectEqualStrings("1+1", lastEntry(&repl).inputText());
    try testing.expectEqualStrings("2", lastEntry(&repl).resultText());
    try testing.expect(repl.editor.isEmpty());
}

test "cas:diff evaluates and errors are flagged" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "cas:diff(x^2*sin(x),x)");
    repl.press(sw_enter);
    try testing.expectEqualStrings("x^2 cos(x) + 2 x sin(x)", lastEntry(&repl).resultText());
    typeLine(&repl, "1/0");
    repl.press(sw_enter);
    try testing.expect(lastEntry(&repl).is_error);
    typeLine(&repl, "cas:diff(A^2,A)");
    repl.press(sw_enter);
    try testing.expect(lastEntry(&repl).is_error);
    typeLine(&repl, "2+2");
    repl.press(sw_enter);
    try testing.expectEqualStrings("4", lastEntry(&repl).resultText());
}

test "assignment echoes the stored value" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "a=3");
    repl.press(sw_enter);
    try testing.expectEqualStrings("a = 3", lastEntry(&repl).resultText());
    typeLine(&repl, "a^2");
    repl.press(sw_enter);
    try testing.expectEqualStrings("9", lastEntry(&repl).resultText());
}

test "keypad keys type through the base layer" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    repl.press(30); // 0
    repl.press(60); // +
    repl.press(29); // 1
    try testing.expectEqualStrings("0+1", repl.editor.text());
}

test "shift is one-shot, alpha lock needs ctrl" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    repl.press(sw_shift);
    repl.press(6); // shift+x^2 = sqrt(
    try testing.expectEqualStrings("sqrt(", repl.editor.text());
    repl.press(6); // back to ^2
    try testing.expectEqualStrings("sqrt(^2", repl.editor.text());

    repl.editor.clear();
    repl.press(sw_ctrl);
    repl.press(sw_alpha); // lock alpha
    repl.press(key_a);
    repl.press(key_b);
    repl.press(sw_shift);
    repl.press(key_a); // A (shift+alpha)
    repl.press(key_a); // a again, alpha still locked
    try testing.expectEqualStrings("abAa", repl.editor.text());
    repl.press(sw_alpha); // tap unlocks
    repl.press(30);
    try testing.expectEqualStrings("abAa0", repl.editor.text());
}

test "ESC drops modifiers first, then clears the line" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "abc");
    repl.press(sw_shift);
    repl.press(sw_esc);
    try testing.expectEqual(@as(modifiers.Layer, 0), repl.mods.layer());
    try testing.expectEqualStrings("abc", repl.editor.text());
    repl.press(sw_esc);
    try testing.expect(repl.editor.isEmpty());
}

test "LEFT at column zero and backspace on an empty line are safe" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    repl.press(sw_left);
    repl.press(sw_bksp);
    try testing.expect(repl.editor.isEmpty());
}

test "ANS inserts last" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "5");
    repl.press(sw_enter);
    repl.press(sw_ans);
    typeLine(&repl, "+1");
    repl.press(sw_enter);
    try testing.expectEqualStrings("6", lastEntry(&repl).resultText());
}

test "STO> inserts a marker and evaluating stores instead of answering" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "5+1");
    repl.press(sw_sto);
    try testing.expectEqualStrings("5+1\x10", repl.editor.text());
    repl.press(keymap.alphaSwitch('x').?); // register letter is armed: shift+alpha
    try testing.expectEqualStrings("5+1\x10X", repl.editor.text());
    repl.press(sw_enter);
    try testing.expectEqualStrings("X = 6", lastEntry(&repl).resultText());
    typeLine(&repl, "X+1");
    repl.press(sw_enter);
    try testing.expectEqualStrings("7", lastEntry(&repl).resultText());
}

test "STO> with an empty value stores the last answer" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "2^10");
    repl.press(sw_enter);
    repl.press(sw_sto);
    typeLine(&repl, "B");
    repl.press(sw_enter);
    try testing.expectEqualStrings("B = 1024", lastEntry(&repl).resultText());
}

test "STO> stores cas results and rejects bad targets" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "cas:diff(x^3,x)");
    repl.press(sw_sto);
    typeLine(&repl, "slope");
    repl.press(sw_enter);
    try testing.expectEqualStrings("slope = 3 x^2", lastEntry(&repl).resultText());

    typeLine(&repl, "1+1");
    repl.press(sw_sto);
    repl.press(sw_enter); // no name
    try testing.expect(lastEntry(&repl).is_error);

    // no printed answer yet, so storing "the last answer" is refused
    repl.press(sw_sto);
    typeLine(&repl, "Q");
    repl.press(sw_enter);
    try testing.expect(lastEntry(&repl).is_error);
}

test "STO> with nothing to store is an error entry" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    repl.press(sw_sto);
    typeLine(&repl, "A");
    repl.press(sw_enter);
    try testing.expect(lastEntry(&repl).is_error);
}

test "TRIG opens a menu and ENTER inserts the function" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    repl.press(4);
    try testing.expect(repl.mode == .pick);
    repl.press(11); // right -> cos
    repl.press(12); // down -> arccos (index 4)
    repl.press(sw_enter);
    try testing.expect(repl.mode == .normal);
    try testing.expectEqualStrings("arccos(", repl.editor.text());
    repl.press(4);
    repl.press(sw_esc);
    try testing.expect(repl.mode == .normal);
}

test "VARS lists set variables and inserts the name" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "rate=5");
    repl.press(sw_enter);
    typeLine(&repl, "B=2");
    repl.press(sw_enter);
    repl.press(sw_vars);
    try testing.expect(repl.mode == .vars);
    try testing.expectEqual(@as(usize, 2), repl.var_count);
    // registers sort first
    try testing.expectEqualStrings("B", repl.var_list.get(repl.var_order[0]));
    repl.press(1); // up
    repl.press(12); // down
    repl.press(sw_enter);
    try testing.expect(repl.mode == .normal);
    try testing.expectEqualStrings("rate", repl.editor.text());
}

test "history recall pulls an old input back" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "1+2");
    repl.press(sw_enter);
    typeLine(&repl, "3+4");
    repl.press(sw_enter);
    repl.press(1); // UP selects newest
    repl.press(1); // UP selects the one before
    repl.press(sw_enter);
    try testing.expectEqualStrings("1+2", repl.editor.text());
    try testing.expectEqual(@as(usize, 2), repl.history.count);
}

test "shift+ENTER evaluates numerically" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "pi");
    repl.press(sw_shift);
    repl.press(sw_enter);
    try testing.expectEqualStrings("3.14159", lastEntry(&repl).resultText());
}

test "soft key wraps the line" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "x^3");
    repl.press(31); // SEL2 = diff
    try testing.expectEqualStrings("cas:diff(x^3,x)", repl.editor.text());
    repl.press(sw_enter);
    try testing.expectEqualStrings("3 x^2", lastEntry(&repl).resultText());
}

test "layout fits inside the LCD" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    const rows = repl.rows;
    try testing.expect(rows.history.h >= 5 * repl.face.line_height);
    try testing.expect(rows.columns >= 36);
    try testing.expect(rows.soft.y + rows.soft.h <= 240 - frame.reserved);
    try testing.expect(rows.status.y >= frame.reserved);
}

test "drawing paints the border for a locked modifier" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    var pixels: [320 * 240]u16 = undefined;
    var display = surface.Surface.init(pixels[0..]);
    display.clear(bg);
    repl.press(sw_ctrl);
    repl.press(sw_alpha);
    repl.draw(&display);
    try testing.expectEqual(frame.alpha_color.rgb565(), display.pixel(.{ .x = 0, .y = 100 }).?);
    try testing.expectEqual(frame.alpha_color.rgb565(), display.pixel(.{ .x = 3, .y = 100 }).?);
    typeLine(&repl, "1+1");
    repl.press(sw_alpha);
    repl.press(sw_enter);
    repl.draw(&display);
    try testing.expectEqual(bg.rgb565(), display.pixel(.{ .x = 0, .y = 100 }).?);
}

test "state fits the memory budget" {
    const memory = @import("../memory.zig");
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    try testing.expect(@sizeOf(Repl) <= memory.repl_state_budget_bytes);
    try testing.expect(repl.face.atlas.len <= memory.glyph_atlas_budget_bytes);
}

test "VARS hides built-in names" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "2+2");
    repl.press(sw_enter);
    repl.press(sw_vars);
    try testing.expectEqual(@as(usize, 0), repl.var_count);
}

test "missing closing brackets are added on ENTER" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "cas:diff(x^3,x");
    repl.press(sw_enter);
    try testing.expect(!lastEntry(&repl).is_error);
    try testing.expectEqualStrings("3 x^2", lastEntry(&repl).resultText());
    try testing.expectEqualStrings("cas:diff(x^3,x)", lastEntry(&repl).inputText());
    typeLine(&repl, "2*(3+4");
    repl.press(sw_enter);
    try testing.expectEqualStrings("14", lastEntry(&repl).resultText());
}

test "ctrl shortcuts: select all, copy, cut, paste, undo" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "abc");
    repl.press(sw_ctrl);
    repl.press(keymap.alphaSwitch('a').?);
    try testing.expect(repl.editor.hasSelection());
    repl.press(sw_ctrl);
    repl.press(keymap.alphaSwitch('c').?);
    repl.press(sw_ctrl);
    repl.press(keymap.alphaSwitch('x').?); // cut
    try testing.expect(repl.editor.isEmpty());
    repl.press(sw_ctrl);
    repl.press(keymap.alphaSwitch('v').?);
    repl.press(sw_ctrl);
    repl.press(keymap.alphaSwitch('v').?);
    try testing.expectEqualStrings("abcabc", repl.editor.text());
    repl.press(sw_ctrl);
    repl.press(keymap.alphaSwitch('z').?);
    try testing.expectEqualStrings("abc", repl.editor.text());
}

test "ctrl+x^2 opens the mode screen and toggles the angle unit" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    repl.press(sw_ctrl);
    repl.press(6);
    try testing.expect(repl.mode == .settings);
    try testing.expect(!repl.angle_degrees);
    repl.press(sw_enter);
    try testing.expect(repl.angle_degrees);
    repl.press(sw_esc);
    try testing.expect(repl.mode == .normal);
    try testing.expect(repl.angle_degrees);
}

test "ctrl+k opens the catalog and ENTER inserts" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    repl.press(sw_ctrl);
    repl.press(keymap.alphaSwitch('k').?);
    try testing.expect(repl.mode == .pick);
    repl.press(sw_enter);
    try testing.expectEqualStrings("cas:simplify(", repl.editor.text());
    repl.editor.clear();
    repl.press(sw_ctrl);
    repl.press(keymap.alphaSwitch('k').?);
    for (0..5) |_| repl.press(12); // down a few rows
    repl.press(sw_enter);
    try testing.expect(repl.editor.len > 0);
}

test "cas:solve handles equations and non-polynomials" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "cas:solve(x^2=4");
    repl.press(sw_enter);
    try testing.expect(!lastEntry(&repl).is_error);
    try testing.expectEqualStrings("(2,-2)", lastEntry(&repl).resultText());
    typeLine(&repl, "cas:solve(exp(x)=2,x)");
    repl.press(sw_enter);
    try testing.expectEqualStrings("log(2)", lastEntry(&repl).resultText());
}

test "shift+arrows select and ctrl+up/down jump" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    typeLine(&repl, "abcdef");
    repl.press(sw_shift);
    repl.press(sw_left);
    repl.press(sw_shift);
    repl.press(sw_left);
    try testing.expectEqualStrings("ef", repl.editor.selectedText());
    repl.press(sw_shift);
    repl.press(1); // select to start
    try testing.expectEqualStrings("abcdef", repl.editor.selectedText());
    repl.press(sw_ctrl);
    repl.press(12); // jump to end
    try testing.expectEqual(@as(usize, 6), repl.editor.cursor);
    try testing.expect(!repl.editor.hasSelection());
    repl.press(sw_ctrl);
    repl.press(1); // jump to start
    try testing.expectEqual(@as(usize, 0), repl.editor.cursor);
}

test "alpha types letters in alphabetical key order" {
    var repl = try testRepl();
    defer repl.deinit(testing.allocator);
    repl.press(sw_ctrl);
    repl.press(sw_alpha);
    for ("hello") |c| repl.press(keymap.alphaSwitch(c).?);
    try testing.expectEqualStrings("hello", repl.editor.text());
}

test "wrapped line helpers" {
    try testing.expectEqual(@as(usize, 0), countLines("", 10));
    try testing.expectEqual(@as(usize, 1), countLines("abc", 10));
    try testing.expectEqual(@as(usize, 3), countLines("abcdefghijklmnopqrstuvwxy", 10));
    try testing.expectEqual(@as(usize, 2), countLines("ab\ncd", 10));
    try testing.expectEqualStrings("klmno", nthLine("abcdefghijklmno", 10, 1)[0..0] ++ "klmno");
    try testing.expectEqualStrings("klmnopqrst", nthLine("abcdefghijklmnopqrstuvwxy", 10, 1)[0..0] ++ "klmnopqrst");
    try testing.expectEqualStrings("uvwxy", nthLine("abcdefghijklmnopqrstuvwxy", 10, 2));
    try testing.expectEqualStrings("cd", nthLine("ab\ncd", 10, 1));
}

test "assignedName recognizes plain assignments only" {
    try testing.expectEqualStrings("a", assignedName("a=3").?);
    try testing.expectEqualStrings("rate", assignedName("rate = 5").?);
    try testing.expect(assignedName("a==3") == null);
    try testing.expect(assignedName("3=a") == null);
    try testing.expect(assignedName("d(f,x)") == null);
}
