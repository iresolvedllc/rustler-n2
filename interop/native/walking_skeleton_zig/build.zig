const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const include_dir = b.option(
        []const u8,
        "nif-include-dir",
        "Directory containing erl_nif.h (defaults to the one reported by the erl executable)",
    ) orelse blk: {
        const stdout = b.run(&.{
            "erl", "-noshell", "-eval",
            "io:format(\"~s\", [filename:join([code:root_dir(), \"erts-\" ++ erlang:system_info(version), \"include\"])]), halt().",
        });
        break :blk std.mem.trim(u8, stdout, " \r\n");
    };

    const translate = b.addTranslateC(.{
        .root_source_file = b.path("src/nif.h"),
        .target = target,
        .optimize = optimize,
    });
    translate.addIncludePath(.{ .cwd_relative = include_dir });

    const runtime_module = b.createModule(.{
        .root_source_file = b.path("../zig_nif/src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    runtime_module.addImport("beam", translate.createModule());

    const manifest_module = b.createModule(.{
        .root_source_file = b.path("../../generated/walking_skeleton/zig/native/manifest.zig"),
        .target = target,
        .optimize = optimize,
    });
    manifest_module.addImport("zig_nif", runtime_module);

    const implementation_module = b.createModule(.{
        .root_source_file = b.path("src/implementation.zig"),
        .target = target,
        .optimize = optimize,
    });
    implementation_module.addImport("zig_nif", runtime_module);

    // The generated adapter owns the NIF table, entry point, and load-manifest
    // gate. The implementation module supplies only contract handlers.
    const adapter_module = b.createModule(.{
        .root_source_file = b.path("../../generated/walking_skeleton/zig/native/adapter.zig"),
        .target = target,
        .optimize = optimize,
    });
    adapter_module.addImport("zig_nif", runtime_module);
    adapter_module.addImport("contract_manifest", manifest_module);
    adapter_module.addImport("implementation", implementation_module);

    const library = b.addLibrary(.{
        .linkage = .dynamic,
        .name = "walking_skeleton_zig_nif",
        .root_module = adapter_module,
    });
    b.installArtifact(library);

    const logic_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/logic.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_logic_tests = b.addRunArtifact(logic_tests);

    // Unit tests of the runtime module itself (pure Zig, no BEAM needed).
    const runtime_test_module = b.createModule(.{
        .root_source_file = b.path("../zig_nif/src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    runtime_test_module.addImport("beam", translate.createModule());
    const runtime_tests = b.addTest(.{ .root_module = runtime_test_module });
    const run_runtime_tests = b.addRunArtifact(runtime_tests);

    const test_step = b.step("test", "Run Zig unit tests");
    test_step.dependOn(&run_logic_tests.step);
    test_step.dependOn(&run_runtime_tests.step);
}
