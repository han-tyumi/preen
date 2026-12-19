//! Runs the built preen in a folder of its own, for the tests that a list of arguments and what's
//! printed isn't enough for.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Runner = @This();

arena: Allocator,
io: std.Io,

/// The absolute path of preen, as it's run from another folder.
preen: []const u8,

/// Where preen is run, and where a test can write.
folder: std.Io.Dir,

/// Takes the paths of preen and of the folder, which gets an empty config, so that none above it
/// is read.
pub fn init(arena: Allocator, io: std.Io, paths: [2][]const u8) !Runner {
    const folder = try std.Io.Dir.cwd().openDir(io, paths[1], .{});
    errdefer folder.close(io);
    try folder.writeFile(io, .{ .sub_path = "preen.roc", .data = "preen = {}\n" });
    return .{
        .arena = arena,
        .io = io,
        .preen = try std.Io.Dir.cwd().realPathFileAlloc(io, paths[0], arena),
        .folder = folder,
    };
}

pub fn deinit(runner: *Runner) void {
    runner.folder.close(runner.io);
    runner.* = undefined;
}

pub fn run(runner: Runner, arguments: []const []const u8) !std.process.RunResult {
    return std.process.run(runner.arena, runner.io, .{
        .argv = try runner.commandLine(arguments),
        .cwd = .{ .dir = runner.folder },
    });
}

pub fn commandLine(
    runner: Runner,
    arguments: []const []const u8,
) Allocator.Error![]const []const u8 {
    return std.mem.concat(runner.arena, []const u8, &.{ &.{runner.preen}, arguments });
}
