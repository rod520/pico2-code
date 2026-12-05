pub const pico_sram_bytes: comptime_int = 520 * 1024;
pub const pico_psram_bytes: comptime_int = 8 * 1024 * 1024;

pub const framebuffer_bytes: comptime_int = 320 * 240 * 2;
pub const key_state_bytes: comptime_int = 60;
pub const dirty_rect_bytes: comptime_int = 16;

/// Eigenmath allocates atoms in fixed blocks (BLOCKSIZE atoms each, at most
/// MAXBLOCKS blocks). The build passes these values to the C compiler; the
/// desktop atom is 24 bytes, a 32-bit target will be smaller.
pub const eigenmath_block_atoms: comptime_int = 10_000;
pub const eigenmath_max_blocks: comptime_int = 8;
pub const eigenmath_atom_bytes_host: comptime_int = 24;
pub const eigenmath_heap_bytes_host: comptime_int =
    eigenmath_block_atoms * eigenmath_max_blocks * eigenmath_atom_bytes_host;

/// REPL state (history ring, editor, variable list) and one rasterized
/// 14 px glyph atlas. The simulator keeps a second atlas for the keypad.
pub const repl_state_budget_bytes: comptime_int = 24 * 1024;
pub const glyph_atlas_budget_bytes: comptime_int = 24 * 1024;

pub const pico_sram_reserve_bytes: comptime_int =
    key_state_bytes + dirty_rect_bytes;

test "eigenmath heap fits PSRAM" {
    const std = @import("std");
    try std.testing.expect(eigenmath_heap_bytes_host <= pico_psram_bytes / 2);
}

test "framebuffer and small state fit Pico memory" {
    const std = @import("std");
    try std.testing.expect(framebuffer_bytes <= pico_psram_bytes);
    try std.testing.expect(pico_sram_reserve_bytes <= pico_sram_bytes);
}

test "display RGB565 framebuffer is exactly 150 KiB" {
    const std = @import("std");
    try std.testing.expectEqual(@as(comptime_int, 153600), framebuffer_bytes);
    try std.testing.expect(framebuffer_bytes < pico_sram_bytes);
}
