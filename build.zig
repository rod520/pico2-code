const std = @import("std");

const eigenmath_flags = [_][]const u8{
    "-std=gnu11",
    "-O2",
    "-DMAXBLOCKS=8", // keep in sync with eigenmath_max_blocks in src/memory.zig
    "-DBLOCKSIZE=10000",
    "-Wno-everything",
};

/// Compiles the vendored Eigenmath core and its host shim into `module`.
fn addEigenmath(b: *std.Build, module: *std.Build.Module) void {
    module.link_libc = true;
    module.addIncludePath(b.path("src/cas/c"));
    module.addCSourceFiles(.{
        .root = b.path("src/cas/c"),
        .files = &.{"em_shim.c"},
        .flags = &eigenmath_flags,
    });
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const sokol_dep = b.dependency("sokol", .{
        .target = target,
        .optimize = optimize,
    });
    const truetype_dep = b.dependency("truetype", .{
        .target = target,
        .optimize = optimize,
    });
    const iosevka_module = b.createModule(.{
        .root_source_file = b.path("assets/iosevka_font.zig"),
        .target = target,
        .optimize = optimize,
    });

    const sim_options = b.addOptions();
    sim_options.addOption([]const u8, "mode", "sim");
    const sim_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    sim_module.addImport("build_options", sim_options.createModule());
    sim_module.addImport("sokol", sokol_dep.module("sokol"));
    sim_module.addImport("TrueType", truetype_dep.module("TrueType"));
    sim_module.addImport("iosevka_font", iosevka_module);
    addEigenmath(b, sim_module);
    const sim_exe = b.addExecutable(.{
        .name = "calculator-sim",
        .root_module = sim_module,
    });

    const native_options = b.addOptions();
    native_options.addOption([]const u8, "mode", "native");
    const native_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    native_module.addImport("build_options", native_options.createModule());
    native_module.addImport("TrueType", truetype_dep.module("TrueType"));
    native_module.addImport("iosevka_font", iosevka_module);
    addEigenmath(b, native_module);
    const native_exe = b.addExecutable(.{
        .name = "calculator-native",
        .root_module = native_module,
    });

    const sim_step = b.step("sim", "Build the desktop simulator");
    const sim_install = b.addInstallArtifact(sim_exe, .{});
    sim_step.dependOn(&sim_install.step);
    b.getInstallStep().dependOn(&sim_install.step);

    const native_step = b.step("native", "Build the native calculator executable");
    const native_install = b.addInstallArtifact(native_exe, .{});
    native_step.dependOn(&native_install.step);

    const run_sim = b.addRunArtifact(sim_exe);
    run_sim.step.dependOn(&sim_install.step);
    run_sim.addPassthruArgs();
    const run_sim_step = b.step("run-sim", "Build and run the desktop simulator");
    run_sim_step.dependOn(&run_sim.step);

    const run_native = b.addRunArtifact(native_exe);
    run_native.step.dependOn(&native_install.step);
    run_native.addPassthruArgs();
    const run_native_step = b.step("run-native", "Build and run the native calculator");
    run_native_step.dependOn(&run_native.step);

    const run_step = b.step("run", "Build and run the desktop simulator");
    run_step.dependOn(&run_sim.step);

    // Developer tool: render a scripted session to a PPM (see src/snapshot.zig).
    const snapshot_module = b.createModule(.{
        .root_source_file = b.path("src/snapshot.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "TrueType", .module = truetype_dep.module("TrueType") },
            .{ .name = "iosevka_font", .module = iosevka_module },
        },
    });
    addEigenmath(b, snapshot_module);
    const snapshot_exe = b.addExecutable(.{ .name = "calculator-snapshot", .root_module = snapshot_module });
    const run_snapshot = b.addRunArtifact(snapshot_exe);
    run_snapshot.addPassthruArgs();
    const snapshot_step = b.step("snapshot", "Render a scripted REPL session to a PPM image");
    snapshot_step.dependOn(&run_snapshot.step);

    // One test root for everything: it needs the Eigenmath C core, the font
    // and TrueType, and nothing in it may import Sokol.
    const test_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "TrueType", .module = truetype_dep.module("TrueType") },
            .{ .name = "iosevka_font", .module = iosevka_module },
        },
    });
    addEigenmath(b, test_module);
    const tests = b.addTest(.{ .root_module = test_module });
    const test_step = b.step("test", "Run all unit tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
