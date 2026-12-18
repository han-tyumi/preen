//! Runs the built `preen check --fix` over copies of the Roc in `tests/fixes/before`, which have to
//! become what's in `tests/fixes/after`.
//!
//! Takes the paths of preen, of a folder to write in and of `tests`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

const Runner = @import("Runner.zig");

const names = [_][]const u8{ "Bag.roc", "Gear.roc", "Level.roc", "Stash.roc" };

/// The one that has nothing to fix.
const clean_name = "Level.roc";

const arguments = [_][]const u8{
    "check",
    "--fix",
    "--rule=comment-blank-line",
    "--rule=import-order",
    "--rule=method-calls",
    "--rule=one-letter-names",
    "--rule=try-handler",
    ".",
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const paths = try init.minimal.args.toSlice(arena);
    var runner: Runner = try .init(arena, init.io, .{ paths[1], paths[2] });
    defer runner.deinit();
    const fixes = try std.Io.Dir.cwd().openDir(
        init.io,
        try std.Io.Dir.path.join(arena, &.{ paths[3], "fixes" }),
        .{},
    );
    defer fixes.close(init.io);

    const fixer: Fixer = .{ .runner = runner, .fixes = fixes };
    try fixer.expectFixedOnce(asItIs);
    try fixer.expectFixedOnce(withWindowsLinesAndNoLastOne);
    try fixer.expectReadOnlyFileKept();
}

fn asItIs(_: Allocator, text: []const u8) Allocator.Error![]const u8 {
    return text;
}

fn withWindowsLinesAndNoLastOne(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    return std.mem.replaceOwned(u8, arena, std.mem.trimEnd(u8, text, "\n"), "\n", "\r\n");
}

const Fixer = struct {
    runner: Runner,

    /// The folder `tests/fixes`.
    fixes: std.Io.Dir,

    const Layout = *const fn (arena: Allocator, text: []const u8) Allocator.Error![]const u8;

    /// Fixes every file, with its text laid out some way, and fixes them again.
    fn expectFixedOnce(fixer: Fixer, layout: Layout) !void {
        const runner = fixer.runner;
        for (names) |name| {
            try runner.folder.writeFile(runner.io, .{
                .sub_path = name,
                .data = try layout(runner.arena, try fixer.read("before", name)),
            });
        }

        const clean = try fixer.stampOf(clean_name);
        const reports = try fixer.read(".", "reports.txt");
        const first = try runner.run(&arguments);
        try std.testing.expectEqualStrings(try fixer.read(".", "output.txt"), first.stdout);
        try fixer.expectReports(reports, first.stderr);
        try std.testing.expectEqual(std.process.Child.Term{ .exited = 2 }, first.term);
        try std.testing.expectEqual(clean, try fixer.stampOf(clean_name));

        var stamps: [names.len]Stamp = undefined;
        for (names, &stamps) |name, *stamp| {
            const expected = try layout(runner.arena, try fixer.read("after", name));
            try std.testing.expectEqualStrings(expected, try fixer.readFixed(name));
            stamp.* = try fixer.stampOf(name);
        }

        const second = try runner.run(&arguments);
        try std.testing.expectEqualStrings("", second.stdout);
        try fixer.expectReports(reports, second.stderr);
        for (names, stamps) |name, stamp| {
            try std.testing.expectEqual(stamp, try fixer.stampOf(name));
        }
    }

    /// The compiler shows a line of a file with the `\r` it ends with.
    fn expectReports(fixer: Fixer, expected: []const u8, printed: []const u8) !void {
        const arena = fixer.runner.arena;
        const shown = try std.mem.replaceOwned(u8, arena, printed, "\r", "");
        try std.testing.expectEqualStrings(expected, shown);
    }

    fn expectReadOnlyFileKept(fixer: Fixer) !void {
        const runner = fixer.runner;
        const name = "Stash.roc";
        const text = try fixer.read("before", name);
        try runner.folder.writeFile(runner.io, .{ .sub_path = name, .data = text });
        const file = try runner.folder.openFile(runner.io, name, .{ .mode = .read_write });
        defer file.close(runner.io);
        try setReadOnly(runner.io, file, true);
        defer setReadOnly(runner.io, file, false) catch |err| @panic(@errorName(err));

        // The superuser writes to every file.
        if (runner.folder.openFile(runner.io, name, .{ .mode = .read_write })) |writable| {
            writable.close(runner.io);
            return;
        } else |_| {}

        const result = try runner.run(&.{ "check", "--fix", name });
        try std.testing.expectEqualStrings("", result.stdout);
        try std.testing.expectEqualStrings(
            try fixer.read(".", "read-only.txt"),
            result.stderr,
        );
        try std.testing.expectEqual(std.process.Child.Term{ .exited = 1 }, result.term);
        try std.testing.expectEqualStrings(text, try fixer.readFixed(name));
    }

    fn read(fixer: Fixer, folder: []const u8, name: []const u8) ![]const u8 {
        const arena = fixer.runner.arena;
        const path = try std.Io.Dir.path.join(arena, &.{ folder, name });
        return fixer.fixes.readFileAlloc(fixer.runner.io, path, arena, .unlimited);
    }

    fn readFixed(fixer: Fixer, name: []const u8) ![]const u8 {
        const runner = fixer.runner;
        return runner.folder.readFileAlloc(runner.io, name, runner.arena, .unlimited);
    }

    /// Which file has a name, and when it was last written. One that's replaced is another file.
    const Stamp = struct { inode: std.Io.File.INode, modified: std.Io.Timestamp };

    fn stampOf(fixer: Fixer, name: []const u8) !Stamp {
        const file = try fixer.runner.folder.openFile(fixer.runner.io, name, .{});
        defer file.close(fixer.runner.io);
        const stat = try file.stat(fixer.runner.io);
        return .{ .inode = stat.inode, .modified = stat.mtime };
    }
};

/// `File.setPermissions` with `Permissions.setReadOnly`, which doesn't compile for Windows in Zig
/// 0.17.1, where `File.stat` doesn't give a file's permissions either.
fn setReadOnly(io: std.Io, file: std.Io.File, is_read_only: bool) !void {
    if (builtin.os.tag != .windows) {
        const permissions = (try file.stat(io)).permissions;
        return file.setPermissions(io, permissions.setReadOnly(is_read_only));
    }
    const attributes: std.os.windows.FILE.ATTRIBUTE = .{
        .READONLY = is_read_only,
        .NORMAL = !is_read_only,
    };
    try file.setPermissions(io, @fromBackingInt(@bitCast(attributes)));
}
