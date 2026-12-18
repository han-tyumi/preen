//! Checks files: reads each one, runs the rules over it and prints what they find.

const std = @import("std");
const Allocator = std.mem.Allocator;

const discovery = @import("discovery.zig");
const Printer = @import("Printer.zig");
const Rule = @import("Rule.zig");
const rules = @import("rules.zig");
const Source = @import("Source.zig");
const Tally = @import("Tally.zig");

pub const Options = struct {
    rules: []const *const Rule,
    printer: Printer,

    /// What the files' paths are relative to.
    working_folder: std.Io.Dir,
};

/// The compiler holds places in a file in 32 bits.
const largest_file: std.Io.Limit = .limited(std.math.maxInt(u32));

/// Prints a report for each finding, and for each error in a file that can't be read or parsed,
/// which no rule runs over. Returns how many of each there were.
pub fn run(
    gpa: Allocator,
    io: std.Io,
    found: discovery.Found,
    options: Options,
) Printer.Error!Tally {
    const printer = options.printer;
    var file_arena: std.heap.ArenaAllocator = .init(gpa);
    defer file_arena.deinit();
    const arena = file_arena.allocator();

    var tally: Tally = .{};
    for (found.unreadable) |unreadable| {
        try printer.printUnreadable(arena, unreadable);
        tally.errors += 1;
    }
    for (found.files) |path| {
        defer _ = file_arena.reset(.retain_capacity);
        const text = options.working_folder.readFileAlloc(
            io,
            path,
            arena,
            largest_file,
        ) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => |reason| {
                try printer.printUnreadable(
                    arena,
                    .{ .path = path, .kind = .file, .reason = reason },
                );
                tally.errors += 1;
                continue;
            },
        };
        const source: Source = try .init(arena, path, text);
        if (source.hasSyntaxErrors()) {
            tally.errors += try printer.printSyntaxErrors(arena, &source);
            continue;
        }
        const findings = try rules.check(arena, &source, options.rules);
        for (findings) |finding| try printer.printFinding(arena, &source, finding);
        tally.findings += findings.len;
    }
    return tally;
}

/// Finds the first line of every file.
const line_rule: Rule = .{
    .name = "line",
    .summary = "",
    .explanation = "",
    .origin = "",
    .is_default = false,
    .check = findFirstLine,
};

fn findFirstLine(pass: *Rule.Pass) Allocator.Error!void {
    try pass.report(.from_raw_offsets(0, 1), "a line", .{});
}

fn expectTally(expected: Tally, files: []const []const u8, rule: ?*const Rule) !void {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "a.roc", .data = "first = 1\n" });
    try temporary.dir.writeFile(io, .{ .sub_path = "b.roc", .data = "first = 1\n" });
    try temporary.dir.writeFile(io, .{ .sub_path = "broken.roc", .data = "first = = 1\n" });

    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    const tally = try run(std.testing.allocator, io, .{ .files = files, .unreadable = &.{} }, .{
        .rules = if (rule) |selected| &.{selected} else &.{},
        .printer = .{ .writer = &output.writer, .config = .initColorTerminal() },
        .working_folder = temporary.dir,
    });
    try std.testing.expectEqual(expected, tally);
    try std.testing.expectEqual(tally.isEmpty(), output.written().len == 0);
}

test "only the rules that are on are run, over every file" {
    try expectTally(.{ .findings = 2 }, &.{ "a.roc", "b.roc" }, &line_rule);
    try expectTally(.{}, &.{ "a.roc", "b.roc" }, null);
}

test "a file that's missing or broken isn't run over, and doesn't stop the rest" {
    try expectTally(
        .{ .errors = 3, .findings = 1 },
        &.{ "missing.roc", "broken.roc", "a.roc" },
        &line_rule,
    );
}

test "a folder that can't be read is an error" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    const unreadable: discovery.Unreadable = .{
        .path = "src",
        .kind = .folder,
        .reason = error.AccessDenied,
    };
    const found: discovery.Found = .{ .files = &.{}, .unreadable = &.{unreadable} };
    const tally = try run(std.testing.allocator, std.testing.io, found, .{
        .rules = &.{},
        .printer = .{ .writer = &output.writer, .config = .initColorTerminal() },
        .working_folder = .cwd(),
    });
    try std.testing.expectEqual(Tally{ .errors = 1 }, tally);
}
