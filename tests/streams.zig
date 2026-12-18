//! Runs the built preen with its output going where output can be lost: into one file that it
//! shares with another run and with its errors, and through a pipe that's full.
//!
//! Takes the path of preen, and of a folder to write in.

const std = @import("std");
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

/// Enough for their reports to overfill a pipe, which holds 64 KiB on most systems.
const finding_count = 2000;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    const runner: Runner = .{
        .arena = arena,
        .io = init.io,

        // It's run from another folder.
        .preen = try std.Io.Dir.cwd().realPathFileAlloc(init.io, arguments[1], arena),
        .folder = try std.Io.Dir.cwd().openDir(init.io, arguments[2], .{}),
    };
    defer runner.folder.close(init.io);
    try runner.expectSharedFileKeepsEverything();
    try runner.expectPipeKeepsEverything();
}

const Runner = struct {
    arena: Allocator,
    io: std.Io,
    preen: []const u8,
    folder: std.Io.Dir,

    fn expectSharedFileKeepsEverything(runner: Runner) !void {
        const version = try runner.run(&.{"version"});
        const problem = try runner.run(&.{"nope"});

        // A shell is what gives every run the same place in one file. `std.process.spawn` opens
        // the file again for each run on Windows.
        const is_windows = builtin.os.tag == .windows;
        const script = if (is_windows) ".\\shared.cmd" else "./shared.sh";
        const line = if (is_windows)
            "@(\"{0s}\" version & \"{0s}\" nope & \"{0s}\" version) > shared.txt 2>&1\n"
        else
            "(\"{0s}\" version; \"{0s}\" nope; \"{0s}\" version) > shared.txt 2>&1\n";
        try runner.folder.writeFile(runner.io, .{
            .sub_path = script,
            .data = try runner.arena.print(line, .{runner.preen}),
        });
        const shell = try std.process.run(runner.arena, runner.io, .{
            .argv = if (is_windows) &.{ "cmd.exe", "/c", script } else &.{ "sh", script },
            .cwd = .{ .dir = runner.folder },
        });
        try std.testing.expectEqualStrings("", shell.stderr);
        try std.testing.expectEqualStrings(
            try std.mem.concat(
                runner.arena,
                u8,
                &.{ version.stdout, problem.stderr, version.stdout },
            ),
            try runner.folder.readFileAlloc(runner.io, "shared.txt", runner.arena, .unlimited),
        );
    }

    fn expectPipeKeepsEverything(runner: Runner) !void {
        var code: std.Io.Writer.Allocating = .init(runner.arena);
        for (0..finding_count) |index| {
            try code.writer.print("name_{d} = |x| x\n", .{index});
        }
        try runner.folder.writeFile(
            runner.io,
            .{ .sub_path = "Long.roc", .data = code.written() },
        );
        const arguments = [_][]const u8{ "check", "--rule=one-letter-names", "Long.roc" };
        const result = try runner.run(&arguments);
        try expectEveryFinding(result.term, result.stderr);
        if (builtin.os.tag == .windows) try runner.expectOverlappedPipeKeepsEverything(&arguments);
    }

    /// Git Bash's pipes are opened on Windows for writes that end after they return, and the ones
    /// `std.process.run` makes aren't.
    fn expectOverlappedPipeKeepsEverything(
        runner: Runner,
        arguments: []const []const u8,
    ) !void {
        const windows = std.os.windows;
        var threaded: std.Io.Threaded = .init(runner.arena, .{});
        defer threaded.deinit();
        const read_end, const write_end = try threaded.windowsCreatePipe(.{
            .server = .{ .mode = .{ .IO = .SYNCHRONOUS_NONALERT } },
            .client = .{
                .attributes = .{ .INHERIT = true },
                .mode = .{ .IO = .ASYNCHRONOUS },
            },
            .inbound = true,
        });
        const reports: std.Io.File = .{
            .handle = read_end,
            .flags = .{ .nonblocking = false },
        };
        defer reports.close(runner.io);

        // `std.process.spawn` hands on this program's own standard error as it is, and opens any
        // other file again.
        const parameters = windows.peb().ProcessParameters;
        const own_errors = parameters.hStdError;
        parameters.hStdError = write_end;
        const spawned = std.process.spawn(runner.io, .{
            .argv = try runner.commandLine(arguments),
            .cwd = .{ .dir = runner.folder },
            .stdin = .ignore,
            .stdout = .ignore,
        });
        parameters.hStdError = own_errors;
        windows.CloseHandle(write_end);

        var child = try spawned;
        defer child.kill(runner.io);

        // Reading late leaves the pipe full, so that a write has to wait.
        try runner.io.sleep(.fromMilliseconds(200), .awake);
        var buffer: [4096]u8 = undefined;
        var reader = reports.readerStreaming(runner.io, &buffer);
        const printed = try reader.interface.allocRemaining(runner.arena, .unlimited);
        try expectEveryFinding(try child.wait(runner.io), printed);
    }

    fn expectEveryFinding(term: std.process.Child.Term, printed: []const u8) !void {
        try std.testing.expectEqual(std.process.Child.Term{ .exited = 2 }, term);
        try std.testing.expectEqual(finding_count, std.mem.count(u8, printed, "●"));
        const summary = std.fmt.comptimePrint("0 errors and {d} findings ", .{finding_count});
        try std.testing.expect(std.mem.find(u8, printed, summary) != null);
    }

    fn run(runner: Runner, arguments: []const []const u8) !std.process.RunResult {
        return std.process.run(runner.arena, runner.io, .{
            .argv = try runner.commandLine(arguments),
            .cwd = .{ .dir = runner.folder },
        });
    }

    fn commandLine(
        runner: Runner,
        arguments: []const []const u8,
    ) Allocator.Error![]const []const u8 {
        return std.mem.concat(runner.arena, []const u8, &.{ &.{runner.preen}, arguments });
    }
};
