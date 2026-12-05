const std = @import("std");
const build_options = @import("build_options");
const surface = @import("display/surface.zig");
const input = @import("input/interface.zig");
const Repl = @import("calc/repl.zig").Repl;

pub fn main() void {
    const display_interface = if (comptime std.mem.eql(u8, build_options.mode, "sim"))
        @import("sim.zig").interface()
    else
        @import("native.zig").interface();
    var input_interface = if (comptime std.mem.eql(u8, build_options.mode, "sim"))
        @import("input/sim.zig").interface()
    else
        @import("input/native.zig").interface();

    app = Repl.init(std.heap.smp_allocator) catch |err|
        std.debug.panic("calculator failed to start: {s}", .{@errorName(err)});

    display_interface.run(&input_interface, runFrame);
}

var app: Repl = undefined;

fn runFrame(display: *surface.Surface, keys: *const input.Interface) void {
    app.update(keys);
    app.draw(display);
}
