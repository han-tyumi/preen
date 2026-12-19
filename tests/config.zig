//! Runs the built preen with configs that a list of arguments isn't enough for: over files it
//! fixes, beside a module named `Preen`, and where it prints to both streams, can't read the config
//! or has none.
//!
//! Takes the paths of preen, of a folder to write in and of `tests`.

const std = @import("std");

const Runner = @import("Runner.zig");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const paths = try init.minimal.args.toSlice(arena);
    var runner: Runner = try .init(arena, init.io, .{ paths[1], paths[2] });
    defer runner.deinit();
    const tests = try std.Io.Dir.cwd().openDir(init.io, paths[3], .{});
    defer tests.close(init.io);

    try expectFixedByConfig(runner);
    try expectModuleNamedPreenChecked(runner);
    try expectRulesListedWithBrokenConfig(runner, tests);
    try expectDefaultsListedWithoutConfig(runner);

    const folder = runner.folder;
    const io = runner.io;
    try folder.writeFile(io, .{ .sub_path = "preen.roc", .data = "preen = { on: [ }\n" });
    try expectProblem(runner, try readExpected(runner, tests, "config-syntax-error.txt"));
    try folder.deleteFile(io, "preen.roc");
    try folder.createDirPath(io, "preen.roc");
    try expectProblem(runner, try readExpected(runner, tests, "config-unreadable.txt"));
    try folder.deleteDir(io, "preen.roc");
}

/// `Preen.roc` is a module, also where a system opens it by the name `preen.roc`. So it's checked,
/// as the config above it says.
fn expectModuleNamedPreenChecked(runner: Runner) !void {
    // An earlier run leaves what it wrote.
    try runner.folder.deleteTree(runner.io, "library");
    const folder = try runner.folder.createDirPathOpen(runner.io, "library", .{});
    defer folder.close(runner.io);
    var library = runner;
    library.folder = folder;
    try runner.folder.writeFile(runner.io, .{
        .sub_path = "preen.roc",
        .data = "preen = { on: [\"import-order\"], off: [\"void-module\"] }\n",
    });
    try folder.writeFile(runner.io, .{
        .sub_path = "Preen.roc",
        .data = "import Second\nimport First\n\nPreen := [].{}\n",
    });
    try expectFoundInModule(library, "import-order");

    // Where case tells names apart, the config can be beside the module.
    if (folder.access(runner.io, "preen.roc", .{})) |_| return else |err| switch (err) {
        error.FileNotFound => {},
        else => |other| return other,
    }
    try folder.writeFile(runner.io, .{ .sub_path = "preen.roc", .data = "preen = {}\n" });
    try expectFoundInModule(library, "void-module");
}

/// Fails unless one rule finds one thing, in `Preen.roc`.
fn expectFoundInModule(runner: Runner, rule: []const u8) !void {
    const result = try runner.run(&.{"check"});
    try std.testing.expectEqualStrings("", result.stdout);
    const heading = std.mem.sliceTo(result.stderr, '\n');
    try std.testing.expect(std.mem.find(u8, heading, rule) != null);
    try std.testing.expect(std.mem.find(u8, heading, " Preen.roc:") != null);
    try std.testing.expect(std.mem.find(u8, result.stderr, " 0 errors and 1 finding ") != null);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 2 }, result.term);
}

/// The config chooses what's fixed, and isn't fixed itself.
fn expectFixedByConfig(runner: Runner) !void {
    const config =
        \\import Second
        \\import First
        \\
        \\preen = { on: ["import-order"], off: ["void-module"] }
        \\
    ;
    try runner.folder.writeFile(runner.io, .{ .sub_path = "preen.roc", .data = config });
    try runner.folder.writeFile(runner.io, .{
        .sub_path = "Shop.roc",
        .data = "import Second\nimport First\n\nShop := [].{}\n",
    });
    const result = try runner.run(&.{ "check", "--fix", "preen.roc", "Shop.roc" });
    try std.testing.expectEqualStrings("", result.stderr);
    try std.testing.expectEqualStrings(
        "Made 1 fix in Shop.roc\nNo findings in 1 file\n",
        result.stdout,
    );
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
    try std.testing.expectEqualStrings(
        "import First\nimport Second\n\nShop := [].{}\n",
        try runner.folder.readFileAlloc(runner.io, "Shop.roc", runner.arena, .unlimited),
    );
    try std.testing.expectEqualStrings(
        config,
        try runner.folder.readFileAlloc(runner.io, "preen.roc", runner.arena, .unlimited),
    );
}

fn expectRulesListedWithBrokenConfig(runner: Runner, tests: std.Io.Dir) !void {
    const folder = try tests.openDir(runner.io, "fixtures/broken/configs/mistakes", .{});
    defer folder.close(runner.io);
    var elsewhere = runner;
    elsewhere.folder = folder;
    const result = try elsewhere.run(&.{"rules"});
    try std.testing.expectEqualStrings(
        try readExpected(runner, tests, "config-mistakes.txt"),
        result.stderr,
    );
    try std.testing.expectStringStartsWith(result.stdout, "Rules that run by default:\n");
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 1 }, result.term);
}

/// Runs where there's no folder above, as one may have a config.
fn expectDefaultsListedWithoutConfig(runner: Runner) !void {
    var root_path: []const u8 =
        try runner.folder.realPathFileAlloc(runner.io, ".", runner.arena);
    while (std.Io.Dir.path.dirname(root_path)) |above| root_path = above;
    const root = try std.Io.Dir.cwd().openDir(runner.io, root_path, .{});
    defer root.close(runner.io);
    if (root.access(runner.io, "preen.roc", .{})) |_| return else |err| switch (err) {
        error.FileNotFound => {},
        else => |other| return other,
    }

    var elsewhere = runner;
    elsewhere.folder = root;
    const result = try elsewhere.run(&.{"rules"});
    try std.testing.expectEqualStrings("", result.stderr);
    try std.testing.expectStringStartsWith(result.stdout, "Rules that run by default:\n");
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
}

/// Fails unless a file with something to find in it isn't checked, as the config can't be used.
fn expectProblem(runner: Runner, report: []const u8) !void {
    const result = try runner.run(&.{ "check", "Shop.roc" });
    try std.testing.expectEqualStrings("", result.stdout);
    try std.testing.expectEqualStrings(report, result.stderr);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 1 }, result.term);
}

fn readExpected(runner: Runner, tests: std.Io.Dir, name: []const u8) ![]const u8 {
    const path = try std.Io.Dir.path.join(runner.arena, &.{ "expected", name });
    return tests.readFileAlloc(runner.io, path, runner.arena, .unlimited);
}
