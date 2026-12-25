//! Checks files: reads each one, runs the rules over it, mends it if asked to, and prints what they
//! find.

const std = @import("std");
const Allocator = std.mem.Allocator;

const discovery = @import("discovery.zig");
const files = @import("files.zig");
const Finding = @import("Finding.zig");
const fix = @import("fix.zig");
const Printer = @import("Printer.zig");
const Project = @import("Project.zig");
const Rule = @import("Rule.zig");
const rules = @import("rules.zig");
const Source = @import("Source.zig");
const Tally = @import("Tally.zig");

pub const Options = struct {
    rules: []const *const Rule,

    /// What the project lets through those rules.
    allowances: []const rules.Allowance = &.{},

    /// Whether to make the edits that findings have, and print only what's left.
    fixes: bool = false,
    printer: Printer,

    /// What the files' paths are relative to.
    working_folder: std.Io.Dir,
};

pub const Outcome = struct {
    /// What's left after any fixes.
    tally: Tally,

    /// The files that were written, in the order they were checked. The caller frees them.
    fixed: []const Printer.Fixed,
};

/// Prints a report for each finding, and for each error in a file that can't be read, parsed, fixed
/// or written. No rule runs over a file that can't be read or parsed. Returns how many of each
/// there were.
pub fn run(
    gpa: Allocator,
    io: std.Io,
    found: discovery.Found,
    options: Options,
) Printer.Error!Outcome {
    var file_arena: std.heap.ArenaAllocator = .init(gpa);
    defer file_arena.deinit();
    const arena = file_arena.allocator();

    var session: Session = .{ .io = io, .options = options };
    for (found.unreadable) |unreadable| {
        try options.printer.printUnreadable(arena, unreadable);
        session.tally.errors += 1;
    }

    var fixed: std.ArrayList(Printer.Fixed) = .empty;
    errdefer fixed.deinit(gpa);
    for (found.files) |path| {
        defer _ = file_arena.reset(.retain_capacity);
        const fix_count = try session.checkFile(arena, path);
        if (fix_count > 0) try fixed.append(gpa, .{ .path = path, .fix_count = fix_count });
    }
    return .{ .tally = session.tally, .fixed = try fixed.toOwnedSlice(gpa) };
}

const Session = struct {
    io: std.Io,
    options: Options,
    tally: Tally = .{},

    /// Returns how many fixes the file was written with.
    fn checkFile(session: *Session, arena: Allocator, path: []const u8) Printer.Error!usize {
        const printer = session.options.printer;
        const text = session.options.working_folder.readFileAlloc(
            session.io,
            path,
            arena,
            Source.largest_file,
        ) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => |reason| {
                const unreadable: discovery.Unreadable = .{
                    .path = path,
                    .kind = .file,
                    .reason = reason,
                };
                try printer.printUnreadable(arena, unreadable);
                session.tally.errors += 1;
                return 0;
            },
        };
        const source: Source = try .init(arena, path, text);
        if (source.hasSyntaxErrors()) {
            session.tally.errors += try printer.printSyntaxErrors(arena, &source);
            return 0;
        }
        var project: Project = .{ .arena = arena, .files = .{ .folder = .{
            .io = session.io,
            .working_folder = session.options.working_folder,
        } } };
        const options: rules.Options = .{
            .selected = session.options.rules,
            .allowances = session.options.allowances,
            .project = &project,
        };
        if (session.options.fixes) return session.fixFile(arena, source, options);

        try session.printFindings(arena, &source, try rules.check(arena, &source, options));
        return 0;
    }

    fn fixFile(
        session: *Session,
        arena: Allocator,
        original: Source,
        options: rules.Options,
    ) Printer.Error!usize {
        const printer = session.options.printer;
        const result = try fix.run(arena, original, options);
        const is_changed = !std.mem.eql(u8, original.text, result.source.text);
        if (is_changed) {
            files.replace(session.io, session.options.working_folder, .{
                .path = original.path,
                .text = result.source.text,
            }) catch |reason| {
                try printer.printUnwritable(arena, .{ .path = original.path, .reason = reason });
                session.tally.errors += 1;
                try session.printFindings(
                    arena,
                    &original,
                    try rules.check(arena, &original, options),
                );
                return 0;
            };
        }
        if (result.problem) |problem| {
            try printer.printUnfixable(arena, .{
                .path = original.path,
                .problem = problem,
                .is_changed = is_changed,
            });
            session.tally.errors += 1;
        }
        try session.printFindings(arena, &result.source, result.findings);
        return if (is_changed) result.fix_count else 0;
    }

    fn printFindings(
        session: *Session,
        arena: Allocator,
        source: *const Source,
        findings: []const Finding,
    ) Printer.Error!void {
        for (findings) |finding| {
            try session.options.printer.printFinding(arena, source, finding);
        }
        session.tally.findings += findings.len;
    }
};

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

/// Writes `::` for the first `:=`.
const operator_rule: Rule = .{
    .name = "operator",
    .summary = "",
    .explanation = "",
    .origin = "",
    .is_default = false,
    .check = mendOperator,
};

fn mendOperator(pass: *Rule.Pass) Allocator.Error!void {
    const operator = std.mem.find(u8, pass.source.text, ":=") orelse return;
    const start: u32 = @intCast(operator);
    try pass.report(.from_raw_offsets(start, start + 2), "`::`", .{
        .edits = &.{.{ .region = .from_raw_offsets(start, start + 2), .replacement = "::" }},
    });
}

/// Leaves text that isn't Roc.
const breaking_rule: Rule = .{
    .name = "breaking",
    .summary = "",
    .explanation = "",
    .origin = "",
    .is_default = false,
    .check = breakFirstLine,
};

fn breakFirstLine(pass: *Rule.Pass) Allocator.Error!void {
    try pass.report(.from_raw_offsets(0, 1), "a line", .{
        .edits = &.{.{ .region = .from_raw_offsets(0, 0), .replacement = "= " }},
    });
}

const File = struct { name: []const u8, text: []const u8 };

const Run = struct {
    files: []const File,
    paths: []const []const u8,
    rules: []const *const Rule = &.{},
    fixes: bool = false,
};

const Expected = struct {
    tally: Tally,
    fixed: []const Printer.Fixed = &.{},

    /// What some of the files are left as. Their reports have to be there when there's a tally.
    files: []const File = &.{},

    /// The GitHub commands, when they're what's compared.
    error_commands: ?[]const u8 = null,
};

fn expectRun(given: Run, expected: Expected) !void {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    for (given.files) |file| {
        try temporary.dir.writeFile(io, .{ .sub_path = file.name, .data = file.text });
    }

    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    var error_commands: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer error_commands.deinit();
    const found: discovery.Found = .{ .files = given.paths, .unreadable = &.{} };
    const outcome = try run(std.testing.allocator, io, found, .{
        .rules = given.rules,
        .fixes = given.fixes,
        .printer = .{
            .writer = &output.writer,
            .config = .initColorTerminal(),
            .error_commands = &error_commands.writer,
        },
        .working_folder = temporary.dir,
    });
    defer std.testing.allocator.free(outcome.fixed);
    try std.testing.expectEqual(expected.tally, outcome.tally);
    try std.testing.expectEqualDeep(expected.fixed, outcome.fixed);
    try std.testing.expectEqual(expected.tally.isEmpty(), output.written().len == 0);
    if (expected.error_commands) |commands| {
        try std.testing.expectEqualStrings(commands, error_commands.written());
    }
    for (expected.files) |file| {
        var buffer: [128]u8 = undefined;
        const text = try temporary.dir.readFile(io, file.name, &buffer);
        try std.testing.expectEqualStrings(file.text, text);
    }
}

const value_files = [_]File{
    .{ .name = "a.roc", .text = "first = 1\n" },
    .{ .name = "b.roc", .text = "first = 1\n" },
    .{ .name = "broken.roc", .text = "first = = 1\n" },
};

test "only the rules that are on are run, over every file" {
    const paths = [_][]const u8{ "a.roc", "b.roc" };
    try expectRun(
        .{ .files = &value_files, .paths = &paths, .rules = &.{&line_rule} },
        .{ .tally = .{ .findings = 2 } },
    );
    try expectRun(.{ .files = &value_files, .paths = &paths }, .{ .tally = .{} });
}

test "a rule reads the modules a file imports, which don't have to be checked themselves" {
    const files_of_two = [_]File{
        .{ .name = "Item.roc", .text = "Item :: [].{ Kind : [Left, Right] }\n" },
        .{
            .name = "Shop.roc",
            .text =
            \\import Item
            \\
            \\buy : U64, U64, Item.Kind -> U64
            \\sell : U64, U64, Gone.Kind -> U64
            \\
            ,
        },
    };
    for ([_]bool{ false, true }) |fixes| {
        try expectRun(.{
            .files = &files_of_two,
            .paths = &.{"Shop.roc"},
            .rules = &.{rules.named("argument-count").?},
            .fixes = fixes,
        }, .{ .tally = .{ .findings = 1 } });
    }
}

test "a file that's missing or broken isn't run over, and doesn't stop the rest" {
    for ([_]bool{ false, true }) |fixes| {
        try expectRun(.{
            .files = &value_files,
            .paths = &.{ "missing.roc", "broken.roc", "a.roc" },
            .rules = &.{&line_rule},
            .fixes = fixes,
        }, .{ .tally = .{ .errors = 3, .findings = 1 }, .files = &value_files });
    }
}

const type_file: File = .{ .name = "Util.roc", .text = "Util := [].{}\n" };
const mended_type_file: File = .{ .name = "Util.roc", .text = "Util :: [].{}\n" };

test "a file is only written when it's asked to be fixed, and what's left is found" {
    const selected = [_]*const Rule{ &line_rule, &operator_rule };
    try expectRun(
        .{ .files = &.{type_file}, .paths = &.{"Util.roc"}, .rules = &selected },
        .{ .tally = .{ .findings = 2 }, .files = &.{type_file} },
    );
    try expectRun(.{
        .files = &(.{type_file} ++ value_files),
        .paths = &.{ "a.roc", "Util.roc" },
        .rules = &selected,
        .fixes = true,
    }, .{
        .tally = .{ .findings = 2 },
        .fixed = &.{.{ .path = "Util.roc", .fix_count = 1 }},
        .files = &.{ mended_type_file, value_files[0] },
    });
}

test "with fixes, only what's left is an error command" {
    try expectRun(.{
        .files = &.{type_file},
        .paths = &.{"Util.roc"},
        .rules = &.{ &line_rule, &operator_rule },
        .fixes = true,
    }, .{
        .tally = .{ .findings = 1 },
        .fixed = &.{.{ .path = "Util.roc", .fix_count = 1 }},
        .error_commands = "::error file=Util.roc,line=1,col=1,endLine=1,endColumn=2," ++
            "title=line::a line\n",
    });
}

test "a file that can't be fixed is an error, and keeps the fixes made before it" {
    try expectRun(.{
        .files = &.{value_files[0]},
        .paths = &.{"a.roc"},
        .rules = &.{&breaking_rule},
        .fixes = true,
    }, .{ .tally = .{ .errors = 1, .findings = 1 }, .files = &.{value_files[0]} });
}

test "a byte-order mark is a syntax error, so the file isn't fixed" {
    const marked: File = .{ .name = "Util.roc", .text = "\xEF\xBB\xBFUtil := [].{}\n" };
    try expectRun(.{
        .files = &.{marked},
        .paths = &.{"Util.roc"},
        .rules = &.{&operator_rule},
        .fixes = true,
    }, .{ .tally = .{ .errors = 1 }, .files = &.{marked} });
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
    const outcome = try run(std.testing.allocator, std.testing.io, found, .{
        .rules = &.{},
        .printer = .{ .writer = &output.writer, .config = .initColorTerminal() },
        .working_folder = .cwd(),
    });
    try std.testing.expectEqual(Tally{ .errors = 1 }, outcome.tally);
}
