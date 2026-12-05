//! Single test root. Pure modules are listed here so `zig build test` covers
//! them with the Eigenmath C core and font linked; nothing here may import Sokol.
test {
    _ = @import("memory.zig");
    _ = @import("display/surface.zig");
    _ = @import("display/spec.zig");
    _ = @import("input/interface.zig");
    _ = @import("input/layout.zig");
    _ = @import("cas/eigenmath.zig");
    _ = @import("cas/commands.zig");
    _ = @import("cas/solve.zig");
    _ = @import("cas/polar.zig");
    _ = @import("ui/text.zig");
    _ = @import("ui/frame.zig");
    _ = @import("ui/keypad.zig");
    _ = @import("calc/modifiers.zig");
    _ = @import("calc/editor.zig");
    _ = @import("calc/history.zig");
    _ = @import("calc/keymap.zig");
    _ = @import("calc/repl.zig");
}
