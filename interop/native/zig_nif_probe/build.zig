const std = @import("std");

// Test-only NIF library that exercises the zig_nif runtime surface directly
// through the real BEAM. It is not contract-driven: there is no manifest gate.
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

    const probe_module = b.createModule(.{
        .root_source_file = b.path("src/probe.zig"),
        .target = target,
        .optimize = optimize,
    });
    probe_module.addImport("zig_nif", runtime_module);

    const library = b.addLibrary(.{
        .linkage = .dynamic,
        .name = "zig_nif_probe",
        .root_module = probe_module,
    });
    b.installArtifact(library);
}
