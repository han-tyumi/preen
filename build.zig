//! Builds preen on the Roc compiler's own parser, and runs its tests.

const std = @import("std");

const package = @import("build.zig.zon");

/// The parts of the Roc compiler preen reads Roc and prints reports with.
const compiler_modules = [_][]const u8{ "base", "ctx", "parse", "reporting" };

/// The version of Roc that preen reads, which its release's file is named after.
const roc_version = version: {
    const file = std.Io.Dir.path.basenamePosix(package.dependencies.roc.url);
    const release = std.mem.cutPrefix(u8, file, "roc-source-").?;
    break :version std.mem.cutSuffix(u8, release, ".tar.gz").?;
};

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

    const versions = builder.addOptions();
    versions.addOption([]const u8, "preen", package.version);
    versions.addOption([]const u8, "roc", roc_version);
    root.addOptions("versions", versions);

    // Roc's standard library, which no default rule may find anything in.
    root.addAnonymousImport("Builtin.roc", .{
        .root_source_file = roc.path("src/build/roc/Builtin.roc"),
    });

    const executable = builder.addExecutable(.{ .name = "preen", .root_module = root });
    builder.installArtifact(executable);

    const run = builder.addRunArtifact(executable);
    run.addPassthruArgs();
    builder.step("run", "Run preen: zig build run -- check <path>...").dependOn(&run.step);

    const tests = builder.addTest(.{ .root_module = root });
    builder.step("test", "Run the tests").dependOn(&builder.addRunArtifact(tests).step);
}
