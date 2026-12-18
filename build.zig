//! Builds preen on the Roc compiler's own parser, and runs its tests.

const std = @import("std");

/// The parts of the Roc compiler preen reads Roc and prints reports with.
const compiler_modules = [_][]const u8{ "base", "ctx", "parse", "reporting" };

pub fn build(builder: *std.Build) void {
    const target = builder.standardTargetOptions(.{});
    const optimize = builder.standardOptimizeOption(.{});
    const roc = builder.dependency("roc", .{ .target = target, .optimize = optimize });

    // The compiler's modules need libc.
    const root = builder.createModule(.{
        .root_source_file = builder.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    for (compiler_modules) |name| root.addImport(name, roc.module(name));

    // Roc's standard library, which no default rule may find anything in.
    root.addAnonymousImport("Builtin.roc", .{
        .root_source_file = roc.path("src/build/roc/Builtin.roc"),
    });

    const executable = builder.addExecutable(.{ .name = "preen", .root_module = root });
    builder.installArtifact(executable);

    const run = builder.addRunArtifact(executable);
    run.addPassthruArgs();
    builder.step("run", "Run preen: zig build run -- <path>...").dependOn(&run.step);

    const tests = builder.addTest(.{ .root_module = root });
    builder.step("test", "Run the tests").dependOn(&builder.addRunArtifact(tests).step);
}
