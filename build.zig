//! Builds preen on the Roc compiler's own parser, and runs its tests.

const std = @import("std");

const package = @import("build.zig.zon");

const command_line = @import("tests/command_line.zig");

/// The parts of the Roc compiler preen reads Roc and prints reports with.
const compiler_modules = [_][]const u8{ "base", "ctx", "parse", "reporting" };

/// The version of Roc that preen reads, which its release's file is named after.
const roc_version = version: {
    const file = std.Io.Dir.path.basenamePosix(package.dependencies.roc.url);
    const release = std.mem.cutPrefix(u8, file, "roc-source-").?;
    break :version std.mem.cutSuffix(u8, release, ".tar.gz").?;
};

/// The systems a release is for, named as Roc names its own.
const release_systems = [_]struct { name: []const u8, target: std.Target.Query }{
    .{
        .name = "linux_arm64",
        .target = .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .musl },
    },
    .{
        .name = "linux_x86_64",
        .target = .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .musl },
    },
    .{
        .name = "macos_apple_silicon",
        .target = .{ .cpu_arch = .aarch64, .os_tag = .macos },
    },
    .{
        .name = "macos_x86_64",
        .target = .{ .cpu_arch = .x86_64, .os_tag = .macos },
    },
    .{
        .name = "windows_x86_64",
        .target = .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu },
    },
};

pub fn build(builder: *std.Build) void {
    const target = builder.standardTargetOptions(.{});
    const optimize = builder.standardOptimizeOption(.{});
    const roc = builder.dependency("roc", .{ .target = target, .optimize = optimize });

    const root = createRoot(builder, roc, .{ .target = target, .optimize = optimize });
    const executable = builder.addExecutable(.{ .name = "preen", .root_module = root });
    builder.installArtifact(executable);

    const run = builder.addRunArtifact(executable);
    run.addPassthruArgs();
    builder.step("run", "Run preen: zig build run -- check <path>...").dependOn(&run.step);

    const tests = builder.addTest(.{ .root_module = root });
    const test_step = builder.step("test", "Run the tests");
    test_step.dependOn(&builder.addRunArtifact(tests).step);
    for (command_line.cases) |case| test_step.dependOn(addCase(builder, executable, case));
    for (command_line.programs) |program| {
        test_step.dependOn(addProgram(builder, executable, program));
    }
    test_step.dependOn(addVersionsTest(builder, executable));

    const packer = createTool(builder, "release.zig");
    const packer_tests = builder.addTest(.{ .name = "release", .root_module = packer });
    test_step.dependOn(&builder.addRunArtifact(packer_tests).step);

    const release_step = builder.step("release", "Pack preen for every system");
    const tag = builder.option([]const u8, "tag", "The tag to release, which must be the version");
    if (tag) |name| if (!std.mem.eql(u8, name, package.version)) {
        release_step.dependOn(&builder.addFail(builder.fmt(
            "the tag is {s}, but the version in build.zig.zon is {s}",
            .{ name, package.version },
        )).step);
        return;
    };
    release_step.dependOn(addRelease(builder, roc, packer));
}

/// Creates the module that preen's program and its tests are built from.
fn createRoot(
    builder: *std.Build,
    roc: *std.Build.Dependency,
    options: struct {
        target: std.Build.ResolvedTarget,
        optimize: std.lang.Optimize,
        strip: ?bool = null,
    },
) *std.Build.Module {
    // The compiler's modules need libc. They're built for the target of the module that imports
    // them, whichever one their package was asked for.
    const root = builder.createModule(.{
        .root_source_file = builder.path("src/main.zig"),
        .target = options.target,
        .optimize = options.optimize,
        .strip = options.strip,
        .link_libc = true,
    });
    for (compiler_modules) |name| root.addImport(name, roc.module(name));

    const versions = builder.addOptions();
    versions.addOption([]const u8, "preen", package.version);
    versions.addOption([]const u8, "roc", roc_version);
    root.addOptions("versions", versions);

    const zig_lib: std.Build.LazyPath = .zig_lib;
    for ([_]struct { []const u8, std.Build.LazyPath }{
        .{ "legal_details", builder.path("legal_details") },

        // Only tests read the rest: Roc's standard library, which no default rule may find
        // anything in, and the licenses that `legal_details` must have.
        .{ "Builtin.roc", roc.path("src/build/roc/Builtin.roc") },
        .{ "Roc's LICENSE", roc.path("LICENSE") },
        .{ "Zig's LICENSE", zig_lib.path(builder, "../LICENSE") },
        .{ "musl's COPYRIGHT", zig_lib.path(builder, "libc/musl/COPYRIGHT") },
        .{ "mingw-w64's COPYING", zig_lib.path(builder, "libc/mingw/COPYING") },
    }) |embedded| {
        const name, const file = embedded;
        root.addAnonymousImport(name, .{ .root_source_file = file });
    }
    return root;
}

/// Creates the module of a program that only the build runs.
fn createTool(builder: *std.Build, path: []const u8) *std.Build.Module {
    return builder.createModule(.{
        .root_source_file = builder.path(path),
        .target = builder.graph.host,
    });
}

/// Builds preen for every system, and packs an archive for each into `zig-out/release`.
fn addRelease(
    builder: *std.Build,
    roc: *std.Build.Dependency,
    packer: *std.Build.Module,
) *std.Build.Step {
    const pack = builder.addRunArtifact(builder.addExecutable(.{
        .name = "release",
        .root_module = packer,
    }));
    const archives = pack.addOutputDirectoryArg("release");
    pack.addArg(package.version);
    pack.addFileArg(builder.path("LICENSE"));
    pack.addFileArg(builder.path("legal_details"));

    // The compiler's own check that nothing of the machine it's built on is in a program.
    const path_checker = builder.addExecutable(.{
        .name = "build_path_check",
        .root_module = builder.createModule(.{
            .root_source_file = roc.path("src/build/build_path_check.zig"),
            .target = builder.graph.host,
        }),
    });
    for (release_systems) |system| {
        const executable = builder.addExecutable(.{
            .name = "preen",
            .root_module = createRoot(builder, roc, .{
                .target = builder.resolveTargetQuery(system.target),
                .optimize = .safe,
                .strip = true,
            }),
        });
        pack.addArg(system.name);
        pack.addArtifactArg(executable);

        const path_check = builder.addRunArtifact(path_checker);
        path_check.setName(builder.fmt("build paths: {s}", .{system.name}));
        _ = path_check.addOutputFileArg("checked");
        path_check.addArtifactArg(executable);
        path_check.addDirectoryArg(builder.path("."));
        path_check.addArg(builder.graph.zig_exe);
        pack.step.dependOn(&path_check.step);
    }
    return &builder.addInstallDirectory(.{
        .source_dir = archives,
        .install_dir = .prefix,
        .install_subdir = "release",
    }).step;
}

/// Runs the built preen, and compares its exit code and everything it prints.
fn addCase(
    builder: *std.Build,
    executable: *std.Build.Step.Compile,
    case: command_line.Case,
) *std.Build.Step {
    const run = builder.addRunArtifact(executable);
    run.setName(builder.fmt("preen: {s}", .{case.name}));
    run.addArgs(case.arguments);
    run.setCwd(builder.path(builder.fmt("tests/fixtures/{s}", .{case.folder})));

    // The colors a developer has chosen must not reach what's compared.
    run.color = .manual;
    for (command_line.color_variables) |name| run.removeEnvironmentVariable(name);
    if (case.forces_color) run.setEnvironmentVariable("FORCE_COLOR", "1");

    const printed = builder.path(builder.fmt("tests/expected/{s}.txt", .{case.name}));
    switch (case.prints_to) {
        .output => {
            run.addCheck(if (case.contains) |text|
                .{ .expect_stdout_match = text }
            else
                .{ .expect_stdout_snapshot = printed });
            run.expectStdErrEqual("");
        },
        .errors => {
            run.addCheck(.{ .expect_stderr_snapshot = printed });
            if (case.output_name) |name| {
                const expected = builder.path(builder.fmt("tests/expected/{s}.txt", .{name}));
                run.addCheck(.{ .expect_stdout_snapshot = expected });
            } else {
                run.expectStdOutEqual("");
            }
        },
    }
    run.expectExitCode(case.exit_code);

    // The fixtures it reads aren't known to the build, so it can't tell when to run again.
    run.has_side_effects = true;
    return &run.step;
}

/// Runs a program in `tests` on the built preen, giving it a folder to write in, and `tests`
/// to read from.
fn addProgram(
    builder: *std.Build,
    executable: *std.Build.Step.Compile,
    name: []const u8,
) *std.Build.Step {
    const program = builder.addExecutable(.{
        .name = name,
        .root_module = builder.createModule(.{
            .root_source_file = builder.path(builder.fmt("tests/{s}.zig", .{name})),
            .target = executable.root_module.resolved_target,
            .optimize = executable.root_module.optimize,
        }),
    });
    const run = builder.addRunArtifact(program);
    run.setName(builder.fmt("preen: {s}", .{name}));
    run.addArtifactArg(executable);
    _ = run.addOutputDirectoryArg(name);
    run.addDirectoryArg(builder.path("tests"));
    run.color = .manual;
    for (command_line.color_variables) |variable| run.removeEnvironmentVariable(variable);
    run.expectExitCode(0);
    run.has_side_effects = true;
    return &run.step;
}

/// Runs `tests/versions.zig` on the built preen.
fn addVersionsTest(builder: *std.Build, executable: *std.Build.Step.Compile) *std.Build.Step {
    const run = builder.addRunArtifact(builder.addExecutable(.{
        .name = "versions",
        .root_module = createTool(builder, "tests/versions.zig"),
    }));
    run.setName("preen: versions");
    run.addArtifactArg(executable);
    run.addFileArg(builder.path("mise.toml"));
    run.addArgs(&.{ package.version, roc_version });
    run.addFileArg(builder.path("README.md"));
    run.expectExitCode(0);
    return &run.step;
}
