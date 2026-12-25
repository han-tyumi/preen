//! Prints what preen has to say, through the compiler's own reports, so that it reads as `roc
//! check` does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

const base = @import("base");
const reporting = @import("reporting");
const Report = reporting.Report;

const arguments = @import("arguments.zig");
const Config = @import("Config.zig");
const config_record = @import("config_record.zig");
const discovery = @import("discovery.zig");
const ErrorCommand = @import("ErrorCommand.zig");
const Finding = @import("Finding.zig");
const fix = @import("fix.zig");
const Rule = @import("Rule.zig");
const rules = @import("rules.zig");
const Source = @import("Source.zig");
const Tally = @import("Tally.zig");

const Printer = @This();

writer: *std.Io.Writer,

/// The width and colors to print with. Its `source_path_base` isn't read: paths are printed as
/// they're given.
config: reporting.ReportingConfig,

/// Where each finding, syntax error, config mistake and unreadable file or folder is also written
/// as a GitHub `::error` command. Null when that isn't asked for.
error_commands: ?*std.Io.Writer = null,

pub const Error = Allocator.Error || std.Io.Writer.Error;

/// Prints one thing a rule found, under the rule's name, so that the name can be copied into
/// `--no-rule=` or `preen explain`.
pub fn printFinding(
    printer: Printer,
    arena: Allocator,
    source: *const Source,
    finding: Finding,
) Error!void {
    var report: Report = try .init(arena, "Finding", "", .warning);

    // `init` takes only titles in Title Case, which a rule's name isn't.
    report.title = finding.rule.name;
    try addCodeText(&report.headline, finding.message);
    try report.headline.addReflowingText(".");
    try report.addSourceContext(
        source.env.calcRegionInfo(finding.region),
        source.path,
        source.text,
        source.env.line_starts.items(),
    );
    if (finding.edits.len > 0) {
        try report.document.addReflowingText(
            "`--fix` mends this, without changing what the code does.",
        );
    }
    try printer.printReport(&report, source.path);

    if (printer.error_commands) |commands| {
        const command: ErrorCommand = .{
            .path = source.path,
            .span = spanOf(source, finding.region),
            .title = finding.rule.name,
            .message = finding.message,
        };
        try command.write(commands);
    }
}

/// Prints the compiler's own reports of a file's syntax errors, and returns how many there are.
pub fn printSyntaxErrors(
    printer: Printer,
    arena: Allocator,
    source: *const Source,
) Error!usize {
    const ast = source.ast;
    for (ast.tokenize_diagnostics.items) |diagnostic| {
        var report = try ast.tokenizeDiagnosticToReport(diagnostic, arena, source.path);

        // Some of these have no place in the file, and would leave out which file it is.
        if (report.getRegionInfo() == null) try report.setFile(source.path);
        try printer.printReport(&report, source.path);

        // The tokenizer knows where the error is, though its report doesn't say.
        const span = spanOf(source, diagnostic.region);
        try printer.writeReportCommand(arena, &report, .{ .path = source.path, .span = span });
    }
    for (ast.parse_diagnostics.items) |diagnostic| {
        const report = try ast.parseDiagnosticToReport(
            source.env,
            diagnostic,
            arena,
            source.path,
        );
        try printer.printReport(&report, source.path);

        // A report on a line that isn't UTF-8 has no place. The compiler counts a report's
        // lines and columns from one.
        const span = if (report.getRegionInfo()) |region| inCodePoints(source, .{
            .start = .{ .line = region.start_line_idx, .column = region.start_col_idx },
            .end = .{ .line = region.end_line_idx, .column = region.end_col_idx },
        }) else null;
        try printer.writeReportCommand(arena, &report, .{ .path = source.path, .span = span });
    }
    return ast.tokenize_diagnostics.items.len + ast.parse_diagnostics.items.len;
}

/// Writes a report's title and headline as an error command, when one is asked for.
fn writeReportCommand(
    printer: Printer,
    arena: Allocator,
    report: *const Report,
    place: struct { path: []const u8, span: ?ErrorCommand.Span },
) Error!void {
    const commands = printer.error_commands orelse return;
    var headline: std.Io.Writer.Allocating = .init(arena);
    try reporting.renderDocument(&report.headline, &headline.writer, .language_server);
    const command: ErrorCommand = .{
        .path = place.path,
        .span = place.span,
        .title = report.title,
        .message = headline.written(),
    };
    try command.write(commands);
}

/// Where a region is, as an error command says it.
fn spanOf(source: *const Source, region: base.Region) ErrorCommand.Span {
    const info = source.env.calcRegionInfo(region);
    return inCodePoints(source, .{
        .start = .{ .line = info.start_line_idx + 1, .column = info.start_col_idx + 1 },
        .end = .{ .line = info.end_line_idx + 1, .column = info.end_col_idx + 1 },
    });
}

/// Takes a span whose columns count bytes, as the compiler's do, to one whose columns count code
/// points.
fn inCodePoints(source: *const Source, span: ErrorCommand.Span) ErrorCommand.Span {
    return .{
        .start = positionInCodePoints(source, span.start),
        .end = positionInCodePoints(source, span.end),
    };
}

fn positionInCodePoints(source: *const Source, position: Source.Position) Source.Position {
    // An empty file has no lines to look up.
    if (position.column == 1) return position;

    const line_start = source.env.line_starts.items()[position.line - 1];
    var column: u32 = 1;
    for (source.text[line_start..][0 .. position.column - 1]) |byte| {
        // Every byte of a code point but its first starts with the bits `10`.
        if (byte & 0xC0 != 0x80) column += 1;
    }
    return .{ .line = position.line, .column = column };
}

/// Prints why a file or folder couldn't be read.
pub fn printUnreadable(
    printer: Printer,
    arena: Allocator,
    unreadable: discovery.Unreadable,
) Error!void {
    const is_missing = unreadable.reason == error.FileNotFound;
    const title, const headline = if (is_missing) .{
        "File Not Found",
        "I could not find the file ",
    } else switch (unreadable.kind) {
        .file => .{ "Could Not Read File", "I could not read the file " },
        .folder => .{ "Could Not Read Folder", "I could not read the folder " },
    };
    var report: Report = try .initWithPath(
        arena,
        title,
        headline,
        unreadable.path,
        ".",
        .fatal,
    );
    if (is_missing) {
        try report.document.addText(
            "Make sure the file exists and you do not have any typos in its name or path.",
        );
    } else {
        try report.document.addText("I did get the following error: ");
        try report.addErrorMessage(@errorName(unreadable.reason));
        try report.document.addText(
            try arena.print("Make sure the {t} can be read.", .{unreadable.kind}),
        );
    }
    try printer.printReport(&report, unreadable.path);
    try printer.writeReportCommand(arena, &report, .{ .path = unreadable.path, .span = null });
}

pub const Unwritable = struct { path: []const u8, reason: anyerror };

/// Prints why a file that was mended couldn't be written.
pub fn printUnwritable(
    printer: Printer,
    arena: Allocator,
    unwritable: Unwritable,
) Error!void {
    var report: Report = try .initWithPath(
        arena,
        "Could Not Write File",
        "I could not write the file ",
        unwritable.path,
        ".",
        .fatal,
    );
    try report.document.addText("I did get the following error: ");
    try report.addErrorMessage(@errorName(unwritable.reason));
    try report.document.addText("The file is as it was. Make sure it can be written.");
    try printer.printReport(&report, unwritable.path);
}

pub const Unfixable = struct {
    path: []const u8,
    problem: fix.Problem,

    /// Whether any fixes were made before the problem.
    is_changed: bool,
};

/// Prints which rules kept a file from being mended to the end, and what that leaves the file as.
pub fn printUnfixable(printer: Printer, arena: Allocator, unfixable: Unfixable) Error!void {
    var report: Report = try .initWithPath(
        arena,
        "Could Not Fix File",
        "I could not finish fixing the file ",
        unfixable.path,
        ".",
        .fatal,
    );
    try report.document.addReflowingText(switch (unfixable.problem.kind) {
        .broken_edit => "An edit isn't of whole characters in the file, or overlaps another. " ++
            "It's from the rule:",
        .syntax_errors => "It had syntax errors after the edits of:",
        .unsettled => std.fmt.comptimePrint(
            "After {d} passes, there were still edits to make from:",
            .{fix.pass_limit},
        ),
    });
    try report.document.addLineBreaks(2);
    for (unfixable.problem.rules) |rule| {
        try report.document.addText("    ");
        try report.document.addAnnotated(rule.name, .emphasized);
        try report.document.addLineBreak();
    }
    try report.document.addLineBreak();
    try report.document.addReflowingText(
        "This is a bug in preen, and not in your code. ",
    );
    try report.document.addReflowingText(if (unfixable.is_changed)
        "The file has the fixes that were made before it."
    else
        "The file is as it was.");
    try printer.printReport(&report, unfixable.path);
}

/// Prints what's wrong with the command line.
pub fn printProblem(
    printer: Printer,
    arena: Allocator,
    problem: arguments.Problem,
) Error!void {
    const title, const headline = switch (problem) {
        .unknown_command => |command| .{
            "Unknown Command",
            try arena.print("preen does not have a `{s}` command.", .{command.written}),
        },
        .unknown_flag => |unknown| .{
            "Unknown Flag",
            try arena.print("{s} does not have a `{s}` flag.", .{
                try programName(arena, unknown.command),
                unknown.flag.written,
            }),
        },
        .unexpected_argument => |unexpected| .{
            "Unexpected Argument",
            try arena.print("{s} received an unexpected argument: `{s}`.", .{
                try programName(arena, unexpected.command),
                unexpected.argument,
            }),
        },
        .missing_rule_name => .{ "Missing Rule", "preen explain needs the name of a rule." },
        .missing_flag_value => |flag| .{
            "Missing Flag Value",
            try arena.print("No value was supplied for the {s} flag.", .{flag}),
        },
        .unknown_rule => |rule| try unknownRule(arena, rule),
    };
    var report: Report = try .init(arena, title, headline, .fatal);

    const closest = switch (problem) {
        .unknown_command, .unknown_rule => |name| name.closest,
        .unknown_flag => |unknown| unknown.flag.closest,
        .unexpected_argument, .missing_rule_name, .missing_flag_value => null,
    };
    if (closest) |name| try addClosest(&report.document, name);

    const hints = try hintsFor(arena, problem);
    for (hints, 0..) |hint, index| {
        if (index > 0) try report.document.addLineBreak();
        try report.document.addSuggestion(hint);
    }
    try printer.printReport(&report, "");
}

/// Prints why the config can't be used, with a report for each thing that's wrong in it.
pub fn printConfigProblem(
    printer: Printer,
    arena: Allocator,
    problem: Config.Problem,
) Error!void {
    switch (problem) {
        .unreadable => |unreadable| try printer.printUnreadable(arena, unreadable),
        .broken => |source| _ = try printer.printSyntaxErrors(arena, source),
        .mistaken => |mistaken| for (mistaken.mistakes) |mistake| {
            try printer.printConfigMistake(arena, mistaken.source, mistake);
        },
    }
}

fn printConfigMistake(
    printer: Printer,
    arena: Allocator,
    source: *const Source,
    mistake: config_record.Mistake,
) Error!void {
    const title, const headline = switch (mistake.kind) {
        .missing_record => .{
            "Missing Config",
            try arena.print("{s} does not have a top-level `preen`.", .{source.path}),
        },
        .repeated => |name| .{
            "Repeated Name",
            try arena.print("`{s}` is in the config more than once.", .{name}),
        },
        .unexpected => |unexpected| .{
            "Unexpected Config",
            if (unexpected.name) |name|
                try arena.print("`{s}` is not a plain {t}.", .{ name, unexpected.wanted })
            else
                try arena.print("This is not a plain {t}.", .{unexpected.wanted}),
        },
        .unknown_field => |field| .{
            "Unknown Field",
            try arena.print("The config does not take a field named `{s}`.", .{field.written}),
        },
        .missing_field => |field| .{
            "Missing Field",
            try arena.print("This does not have a field named `{t}`.", .{field}),
        },
        .unknown_rule => |rule| try unknownRule(arena, rule),
        .on_and_off => |rule| .{
            "Conflicting Choices",
            try arena.print("`{s}` is in both `on` and `off`.", .{rule}),
        },
        .allowed_again => |rule| .{
            "Repeated Rule",
            try arena.print("`allow` already has names for `{s}`.", .{rule.name}),
        },
        .takes_no_names => |rule| .{
            "Unexpected Rule",
            try arena.print("`{s}` does not take names to let through.", .{rule.name}),
        },
        .never_found => |never| .{
            "Unexpected Name",
            try arena.print("`{s}` never finds a name like `{s}`.", .{
                never.rule.name,
                never.name,
            }),
        },
    };
    var report: Report = try .init(arena, title, headline, .fatal);
    if (mistake.region) |region| {
        try report.addSourceContext(
            source.env.calcRegionInfo(region),
            source.path,
            source.text,
            source.env.line_starts.items(),
        );
    } else {
        try report.setFile(source.path);
    }
    switch (mistake.kind) {
        .unknown_rule => |rule| {
            if (rule.closest) |name| try addClosest(&report.document, name);
            try report.document.addSuggestion(rules_hint);
        },
        .unknown_field => |field| {
            if (field.closest) |name| try addClosest(&report.document, name);
            try addConfigExample(&report.document);
        },
        .missing_record,
        .unexpected,
        .missing_field,
        => try addConfigExample(&report.document),
        .takes_no_names => {
            try report.document.addReflowingText(
                "A rule takes them only for names that something outside the project can spell:",
            );
            try report.document.addLineBreaks(2);
            for (rules.all) |rule| {
                if (rule.could_find == null) continue;
                try report.document.addText("    ");
                try report.document.addAnnotated(rule.name, .suggestion);
                try report.document.addLineBreak();
            }
        },
        .never_found => |never| try report.document.addSuggestion(try arena.print(
            "Run `preen explain {s}` to see what it finds.",
            .{never.rule.name},
        )),
        .repeated, .on_and_off, .allowed_again => {},
    }
    try printer.printReport(&report, source.path);
    try printer.writeReportCommand(arena, &report, .{
        .path = source.path,
        .span = if (mistake.region) |region| spanOf(source, region) else null,
    });
}

fn addConfigExample(document: *reporting.Document) Allocator.Error!void {
    try document.addReflowingText(
        "preen reads its config without running it, so it takes only records, lists and strings " ++
            "that are written out in it.",
    );
    try document.addLineBreaks(2);
    try document.addText("For example:");
    try document.addLineBreak();
    inline for (.{
        "preen = {",
        "    on: [\"import-order\"],",
        "    off: [\"void-module\"],",
        "    allow: [{ rule: \"one-letter-fields\", names: [\"x\", \"y\"] }],",
        "}",
    }, 0..) |line, index| {
        if (index > 0) try document.addLineBreak();
        try document.addText("    " ++ line);
    }
}

fn addClosest(document: *reporting.Document, name: []const u8) Allocator.Error!void {
    try document.addText("Did you mean `");
    try document.addAnnotated(name, .suggestion);
    try document.addText("`?");
    try document.addLineBreaks(2);
}

const TitleAndHeadline = struct { []const u8, []const u8 };

fn unknownRule(
    arena: Allocator,
    rule: arguments.Misspelling,
) Allocator.Error!TitleAndHeadline {
    const headline = try arena.print("preen does not have a rule named `{s}`.", .{rule.written});
    return .{ "Unknown Rule", headline };
}

const rules_hint = "Run `preen rules` to see every rule.";

/// How every line across a report starts, as the compiler draws it.
const rule_start = "── ";
const rule_start_width = 3;

/// Prints how much was found, under the path that was checked when there's one to name.
pub fn printTally(printer: Printer, tally: Tally, path: ?[]const u8) Error!void {
    const palette = reporting.ColorUtils.getPaletteForConfig(printer.config);
    var counts_buffer: [2][32]u8 = undefined;
    const errors = countOf(&counts_buffer[0], tally.errors, "error");
    const findings = countOf(&counts_buffer[1], tally.findings, "finding");

    const counts_width = rule_start_width + errors.len + " and ".len + findings.len + " ".len;
    const path_width = if (path) |shown| 1 + reporting.source_region.displayWidth(shown) else 0;

    // The compiler's reports stop at 120 columns too, however wide the terminal is.
    const total_width = @min(printer.config.getMaxLineWidth(), 120);
    const line_width = @max(total_width -| counts_width -| path_width, 1);

    const writer = printer.writer;
    try writer.print("{s}" ++ rule_start ++ "{s}{s}{s} and {s}{s}{s} ", .{
        palette.secondary,
        palette.error_color,
        errors,
        palette.reset,
        palette.warning,
        findings,
        palette.secondary,
    });
    try writer.splatBytesAll("─", line_width);
    if (path) |shown| {
        try writer.print(" {s}", .{palette.primary});
        try base.bidi.writeVisible(writer, shown);
    }
    try writer.print("{s}\n\n", .{palette.reset});
}

pub const Fixed = struct { path: []const u8, fix_count: usize };

/// Prints how many fixes a file was written with.
pub fn printFixed(printer: Printer, fixed: Fixed) Error!void {
    const palette = reporting.ColorUtils.getPaletteForConfig(printer.config);
    var count_buffer: [32]u8 = undefined;
    const ending = if (fixed.fix_count == 1) "" else "es";
    const count = std.mem.print(&count_buffer, "{d} fix{s}", .{ fixed.fix_count, ending }) catch
        unreachable; // The longest number and the rest come to 26 bytes.
    try printer.writer.print("{s}Made {s}{s} in ", .{ palette.success, count, palette.reset });
    try base.bidi.writeVisible(printer.writer, fixed.path);
    try printer.writer.writeByte('\n');
}

/// Prints that nothing was found, and in how many files, so that a path with no Roc in it shows.
pub fn printNothingFound(printer: Printer, file_count: usize, path: ?[]const u8) Error!void {
    const palette = reporting.ColorUtils.getPaletteForConfig(printer.config);
    var count_buffer: [32]u8 = undefined;
    try printer.writer.print("{s}No findings{s} in {s}", .{
        palette.success,
        palette.reset,
        countOf(&count_buffer, file_count, "file"),
    });
    if (path) |shown| {
        try printer.writer.writeAll(" for ");
        try base.bidi.writeVisible(printer.writer, shown);
    }
    try printer.writer.writeByte('\n');
}

fn printReport(printer: Printer, report: *const Report, path: []const u8) Error!void {
    var config = printer.config;

    // With a base, the compiler prints a relative path as it is and makes an absolute one
    // relative. Without one, it prints an absolute path as it is.
    config.source_path_base = if (std.Io.Dir.path.isAbsolute(path)) null else "";
    const palette = reporting.ColorUtils.getPaletteForConfig(config);
    try reporting.renderReportToTerminal(report, printer.writer, palette, config);
}

/// Adds text, with what's between backticks in the color of code. The backticks stay, so that
/// code stands out without color too.
fn addCodeText(document: *reporting.Document, text: []const u8) Allocator.Error!void {
    var parts = std.mem.splitScalar(u8, text, '`');
    try document.addReflowingText(parts.first());
    var is_code = true;
    while (parts.next()) |part| : (is_code = !is_code) {
        try document.addReflowingText("`");
        if (is_code) try document.addInlineCode(part) else try document.addReflowingText(part);
    }
}

fn hintsFor(
    arena: Allocator,
    problem: arguments.Problem,
) Allocator.Error![]const []const u8 {
    var hints: std.ArrayList([]const u8) = .empty;
    switch (problem) {
        .unknown_command => |command| {
            try hints.append(arena, try arena.print(
                "To check a file or folder named `{s}`, use: preen check {s}",
                .{ command.written, command.written },
            ));
            try hints.append(arena, "Run `preen --help` to see the commands it accepts.");
        },
        .unknown_flag => |unknown| {
            if (unknown.command == .check) try hints.append(arena, try arena.print(
                "To use a file named `{s}`, write it as `./{s}`.",
                .{ unknown.flag.written, unknown.flag.written },
            ));
            try hints.append(arena, try arena.print(
                "Run `{s} --help` to see the flags it accepts.",
                .{try programName(arena, unknown.command)},
            ));
        },
        .unexpected_argument => |unexpected| try hints.append(arena, try arena.print(
            "Run `{s} --help` to see the arguments it accepts.",
            .{try programName(arena, unexpected.command)},
        )),
        .missing_rule_name,
        .unknown_rule,
        => try hints.append(arena, rules_hint),
        .missing_flag_value => {},
    }
    return hints.items;
}

fn programName(arena: Allocator, command: ?arguments.Name) Allocator.Error![]const u8 {
    const name = command orelse return "preen";
    return arena.print("preen {t}", .{name});
}

/// A number and what it counts, which is in the plural unless there's one.
fn countOf(buffer: *[32]u8, count: usize, noun: []const u8) []const u8 {
    const ending = if (count == 1) "" else "s";
    return std.mem.print(buffer, "{d} {s}{s}", .{ count, noun, ending }) catch
        unreachable; // The longest number and noun here come to 28 bytes.
}

/// A printer to a file or a pipe, and what it has printed. Lines across are narrow enough to be
/// compared with text in a test.
const Recorder = struct {
    arena: std.heap.ArenaAllocator,
    output: std.Io.Writer.Allocating,

    fn init() Recorder {
        return .{
            .arena = .init(std.testing.allocator),
            .output = .init(std.testing.allocator),
        };
    }

    fn deinit(recorder: *Recorder) void {
        recorder.arena.deinit();
        recorder.output.deinit();
        recorder.* = undefined;
    }

    fn printer(recorder: *Recorder) Printer {
        var config: reporting.ReportingConfig = .initColorTerminal();
        config.color_preference = .never;
        config.max_line_width = 36;
        return .{ .writer = &recorder.output.writer, .config = config };
    }
};

const example_rule: Rule = .{
    .name = "void-module",
    .summary = "",
    .explanation = "",
    .origin = "",
    .is_default = true,
    .check = undefined,
};

/// Prints a finding about the `:=` in a file called `path`.
fn printExample(
    recorder: *Recorder,
    path: []const u8,
    edits: []const Finding.Edit,
) !void {
    const arena = recorder.arena.allocator();
    const source: Source = try .init(arena, path, "Util := [].{}\n");
    try recorder.printer().printFinding(arena, &source, .{
        .rule = &example_rule,
        .region = .from_raw_offsets(5, 7),
        .message = "`Util` is opaque, so it's `::`",
        .edits = edits,
    });
}

test "a finding is a warning under its rule's name, with the code it's about" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    try printExample(&recorder, "src/Util.roc", &.{});
    try std.testing.expectEqualStrings(
        \\── ● void-module ── src/Util.roc:1:6
        \\
        \\`Util` is opaque, so it's `::`.
        \\
        \\Util := [].{}
        \\     ^^
        \\
        \\
    , recorder.output.written());
}

test "a finding is also an error command, at its place, when one is asked for" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    const arena = recorder.arena.allocator();
    var commands: std.Io.Writer.Allocating = .init(arena);
    var printer = recorder.printer();
    printer.error_commands = &commands.writer;
    const source: Source = try .init(arena, "src/Util.roc", "Util := [].{\n}\n");
    for ([_]base.Region{ .from_raw_offsets(5, 7), .from_raw_offsets(5, 14) }) |region| {
        try printer.printFinding(arena, &source, .{
            .rule = &example_rule,
            .region = region,
            .message = "opaque",
        });
    }
    try std.testing.expectEqualStrings(
        \\::error file=src/Util.roc,line=1,col=6,endLine=1,endColumn=8,title=void-module::opaque
        \\::error file=src/Util.roc,line=1,endLine=2,title=void-module::opaque
        \\
    , commands.written());
}

test "a syntax error is also an error command, though its report has no place" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    const arena = recorder.arena.allocator();
    var commands: std.Io.Writer.Allocating = .init(arena);
    var printer = recorder.printer();
    printer.error_commands = &commands.writer;
    const source: Source = try .init(arena, "Util.roc", "name = 01\n");
    try std.testing.expectEqual(1, try printer.printSyntaxErrors(arena, &source));
    try std.testing.expectEqualStrings(
        "::error file=Util.roc,line=1,col=9,endLine=1,endColumn=9," ++
            "title=Leading Zero::Numbers cannot have leading zeros.\n",
        commands.written(),
    );
}

test "a syntax error whose report has no place is an error command about all of its file" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    // The compiler leaves the place out when the line it would quote isn't UTF-8.
    const source: Source = try .init(arena.allocator(), "Util.roc", "a = ) # \xff\n");
    try expectCommands(
        .{ .syntax_errors = &source },
        "::error file=Util.roc,title=Unexpected Expression Syntax::I was parsing an " ++
            "expression, and this token cannot start an expression here.\n",
    );
}

/// Fails unless printing `printed` writes these error commands.
fn expectCommands(
    printed: union(enum) {
        config_problem: Config.Problem,
        syntax_errors: *const Source,
    },
    expected: []const u8,
) !void {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    const arena = recorder.arena.allocator();
    var commands: std.Io.Writer.Allocating = .init(arena);
    var printer = recorder.printer();
    printer.error_commands = &commands.writer;
    switch (printed) {
        .config_problem => |problem| try printer.printConfigProblem(arena, problem),
        .syntax_errors => |source| _ = try printer.printSyntaxErrors(arena, source),
    }
    try std.testing.expectEqualStrings(expected, commands.written());
}

test "a mistake in the config is an error command at its place, when it has one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), "preen.roc", "preen = { on: [] }\n");
    try expectCommands(
        .{ .config_problem = .{ .mistaken = .{ .source = &source, .mistakes = &.{
            .{ .region = .from_raw_offsets(10, 12), .kind = .{ .repeated = "on" } },
            .{ .region = null, .kind = .missing_record },
        } } } },
        "::error file=preen.roc,line=1,col=11,endLine=1,endColumn=13," ++
            "title=Repeated Name::`on` is in the config more than once.\n" ++
            "::error file=preen.roc,title=Missing Config::" ++
            "preen.roc does not have a top-level `preen`.\n",
    );
}

test "what can't be read is an error command about all of it" {
    try expectCommands(.{ .config_problem = .{ .unreadable = .{
        .path = "preen.roc",
        .kind = .file,
        .reason = error.AccessDenied,
    } } },
        \\::error file=preen.roc,title=Could Not Read File::I could not read the file preen.roc.
        \\
    );
}

test "an error command's columns count code points, where the compiler's count bytes" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    const arena = recorder.arena.allocator();
    var commands: std.Io.Writer.Allocating = .init(arena);
    var printer = recorder.printer();
    printer.error_commands = &commands.writer;

    // Each `é` is two bytes, and the `😀` four.
    const source: Source = try .init(arena, "Util.roc", "a = \"é😀\" # é\n");
    try printer.printFinding(arena, &source, .{
        .rule = &example_rule,
        .region = .from_raw_offsets(13, 17),
        .message = "found",
    });
    try std.testing.expectEqualStrings(
        "::error file=Util.roc,line=1,col=10,endLine=1,endColumn=13,title=void-module::found\n",
        commands.written(),
    );

    // One error that the tokenizer finds, and one that the parser does.
    const tokenized: Source = try .init(arena, "Util.roc", "a = (\"é\", 01)\n");
    try expectCommands(
        .{ .syntax_errors = &tokenized },
        "::error file=Util.roc,line=1,col=12,endLine=1,endColumn=12," ++
            "title=Leading Zero::Numbers cannot have leading zeros.\n",
    );
    const parsed: Source = try .init(arena, "Util.roc", "a = \"é\" )\n");
    try expectCommands(
        .{ .syntax_errors = &parsed },
        "::error file=Util.roc,line=1,col=9,endLine=1,endColumn=10," ++
            "title=Unexpected Statement::I was parsing a statement, and this token " ++
            "cannot start a statement here.\n",
    );
}

test "a finding that has edits says it can be fixed" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    try printExample(&recorder, "Util.roc", &.{
        .{ .region = .from_raw_offsets(5, 7), .replacement = "::" },
    });
    try std.testing.expectEqualStrings(
        \\── ● void-module ────── Util.roc:1:6
        \\
        \\`Util` is opaque, so it's `::`.
        \\
        \\Util := [].{}
        \\     ^^
        \\
        \\`--fix` mends this, without
        \\changing what the code does.
        \\
        \\
    , recorder.output.written());
}

test "a path is printed as it's given, where the compiler would shorten it" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    try printExample(&recorder, "a/snapshots/Util.roc", &.{});
    try std.testing.expectStringStartsWith(
        recorder.output.written(),
        "── ● void-module ─ a/snapshots/Util.roc:1:6\n",
    );

    // As a file on another drive has on Windows.
    const absolute = if (builtin.os.tag == .windows) "D:/Util.roc" else "/Util.roc";
    recorder.output.clearRetainingCapacity();
    try printExample(&recorder, absolute, &.{});
    const heading = std.mem.sliceTo(recorder.output.written(), '\n');
    try std.testing.expectStringEndsWith(heading, " " ++ absolute ++ ":1:6");
}

test "code in a message is colored, and keeps its backticks" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    var document: reporting.Document = .init(recorder.arena.allocator());
    try addCodeText(&document, "`a` is `b`, not c");
    try reporting.renderDocument(&document, &recorder.output.writer, .color_terminal);
    try std.testing.expectEqualStrings(
        "`\x1b[36ma\x1b[0m` is `\x1b[36mb\x1b[0m`, not c",
        recorder.output.written(),
    );
}

test "syntax errors are the compiler's reports, and each one counts" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    const arena = recorder.arena.allocator();
    const source: Source = try .init(arena, "Util.roc", "name = 01\nother = )\n");
    try std.testing.expectEqual(2, try recorder.printer().printSyntaxErrors(arena, &source));
    try std.testing.expectStringStartsWith(recorder.output.written(),
        \\── ✗ leading zero ───────── Util.roc
        \\
        \\Numbers cannot have leading zeros.
        \\
    );
}

test "a file or folder that can't be read is named, with the reason" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    const arena = recorder.arena.allocator();
    const printer = recorder.printer();
    for ([_]discovery.Unreadable{
        .{ .path = "a.roc", .kind = .file, .reason = error.FileNotFound },
        .{ .path = "b.roc", .kind = .file, .reason = error.AccessDenied },
        .{ .path = "src", .kind = .folder, .reason = error.AccessDenied },
    }) |unreadable| try printer.printUnreadable(arena, unreadable);
    try std.testing.expectEqualStrings(
        \\── ✗ file not found ────────────────
        \\
        \\I could not find the file a.roc.
        \\
        \\Make sure the file exists and you
        \\do not have any typos in its name
        \\or path.
        \\
        \\── ✗ could not read file ───────────
        \\
        \\I could not read the file b.roc.
        \\
        \\I did get the following error:
        \\AccessDenied
        \\Make sure the file can be read.
        \\
        \\── ✗ could not read folder ─────────
        \\
        \\I could not read the folder src.
        \\
        \\I did get the following error:
        \\AccessDenied
        \\Make sure the folder can be read.
        \\
        \\
    , recorder.output.written());
}

test "a file that can't be written is named, with the reason" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    try recorder.printer().printUnwritable(
        recorder.arena.allocator(),
        .{ .path = "a.roc", .reason = error.NoSpaceLeft },
    );
    try std.testing.expectEqualStrings(
        \\── ✗ could not write file ──────────
        \\
        \\I could not write the file a.roc.
        \\
        \\I did get the following error:
        \\NoSpaceLeft
        \\The file is as it was. Make sure it
        \\can be written.
        \\
        \\
    , recorder.output.written());
}

fn expectUnfixable(unfixable: Unfixable, expected: []const u8) !void {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    try recorder.printer().printUnfixable(recorder.arena.allocator(), unfixable);
    try std.testing.expectEqualStrings(expected, recorder.output.written());
}

test "a file that can't be fixed is named, with the rules and what it's left as" {
    var other_rule = example_rule;
    other_rule.name = "import-order";
    const both = [_]*const Rule{ &other_rule, &example_rule };
    try expectUnfixable(.{
        .path = "a.roc",
        .problem = .{ .kind = .syntax_errors, .rules = &both },
        .is_changed = false,
    },
        \\── ✗ could not fix file ────────────
        \\
        \\I could not finish fixing the file
        \\a.roc.
        \\
        \\It had syntax errors after the
        \\edits of:
        \\
        \\    import-order
        \\    void-module
        \\
        \\This is a bug in preen, and not in
        \\your code. The file is as it was.
        \\
        \\
    );
    try expectUnfixable(.{
        .path = "a.roc",
        .problem = .{ .kind = .unsettled, .rules = both[0..1] },
        .is_changed = true,
    },
        \\── ✗ could not fix file ────────────
        \\
        \\I could not finish fixing the file
        \\a.roc.
        \\
        \\After 10 passes, there were still
        \\edits to make from:
        \\
        \\    import-order
        \\
        \\This is a bug in preen, and not in
        \\your code. The file has the fixes
        \\that were made before it.
        \\
        \\
    );
    try expectUnfixable(.{
        .path = "a.roc",
        .problem = .{ .kind = .broken_edit, .rules = both[0..1] },
        .is_changed = false,
    },
        \\── ✗ could not fix file ────────────
        \\
        \\I could not finish fixing the file
        \\a.roc.
        \\
        \\An edit isn't of whole characters
        \\in the file, or overlaps another.
        \\It's from the rule:
        \\
        \\    import-order
        \\
        \\This is a bug in preen, and not in
        \\your code. The file is as it was.
        \\
        \\
    );
}

test "a fixed file is named, with how many fixes it got" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    const printer = recorder.printer();
    try printer.printFixed(.{ .path = "a.roc", .fix_count = 1 });
    try printer.printFixed(.{ .path = "b\u{202E}.roc", .fix_count = 12 });
    try std.testing.expectStringStartsWith(
        recorder.output.written(),
        "Made 1 fix in a.roc\nMade 12 fixes in b",
    );
    try std.testing.expect(std.mem.find(u8, recorder.output.written(), "\u{202E}") == null);
}

fn expectProblem(problem: arguments.Problem, expected: []const u8) !void {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    try recorder.printer().printProblem(recorder.arena.allocator(), problem);
    try std.testing.expectEqualStrings(expected, recorder.output.written());
}

test "a problem says what's wrong, what's close to it and where to look" {
    try expectProblem(.{ .unknown_rule = .{ .written = "viod", .closest = "void" } },
        \\── ✗ unknown rule ──────────────────
        \\
        \\preen does not have a rule named
        \\`viod`.
        \\
        \\Did you mean `void`?
        \\
        \\Run `preen rules` to see every rule.
        \\
        \\
    );
    try expectProblem(.missing_rule_name,
        \\── ✗ missing rule ──────────────────
        \\
        \\preen explain needs the name of a
        \\rule.
        \\
        \\Run `preen rules` to see every rule.
        \\
        \\
    );
    try expectProblem(.{ .missing_flag_value = "--rule" },
        \\── ✗ missing flag value ────────────
        \\
        \\No value was supplied for the
        \\--rule flag.
        \\
        \\
    );
    try expectProblem(.{ .unexpected_argument = .{ .command = .rules, .argument = "x" } },
        \\── ✗ unexpected argument ───────────
        \\
        \\preen rules received an unexpected
        \\argument: `x`.
        \\
        \\Run `preen rules --help` to see the
        \\arguments it accepts.
        \\
        \\
    );
}

test "only check, which takes paths, says how to write a file that looks like a flag" {
    const flag: arguments.Misspelling = .{ .written = "-x", .closest = null };
    try expectProblem(.{ .unknown_flag = .{ .command = .check, .flag = flag } },
        \\── ✗ unknown flag ──────────────────
        \\
        \\preen check does not have a `-x`
        \\flag.
        \\
        \\To use a file named `-x`, write it
        \\as `./-x`.
        \\Run `preen check --help` to see the
        \\flags it accepts.
        \\
        \\
    );
    try expectProblem(.{ .unknown_flag = .{ .command = null, .flag = flag } },
        \\── ✗ unknown flag ──────────────────
        \\
        \\preen does not have a `-x` flag.
        \\
        \\Run `preen --help` to see the flags
        \\it accepts.
        \\
        \\
    );
}

test "the tally fills the line, and names a path when there's one" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    const printer = recorder.printer();
    try printer.printTally(.{ .errors = 1, .findings = 2 }, "a.roc");
    try printer.printTally(.{ .errors = 0, .findings = 1 }, null);
    try std.testing.expectEqualStrings(
        \\── 1 error and 2 findings ──── a.roc
        \\
        \\── 0 errors and 1 finding ──────────
        \\
        \\
    , recorder.output.written());
}

test "the tally is as wide as the compiler's reports, which stop at 120 columns" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    var printer = recorder.printer();
    printer.config.max_line_width = 200;
    try printer.printTally(.{ .findings = 1 }, "a.roc");
    const line = std.mem.sliceTo(recorder.output.written(), '\n');
    try std.testing.expectEqual(120, reporting.source_region.displayWidth(line));
}

test "a summary shows characters in a path that would change how it reads" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    const printer = recorder.printer();
    const path = "a\u{202E}cor";
    try printer.printTally(.{ .findings = 1 }, path);
    try printer.printNothingFound(1, path);
    try std.testing.expect(std.mem.find(u8, recorder.output.written(), "\u{202E}") == null);
    try std.testing.expectStringEndsWith(recorder.output.written(), "cor\n");
}

test "finding nothing says in how many files" {
    var recorder: Recorder = .init();
    defer recorder.deinit();
    const printer = recorder.printer();
    try printer.printNothingFound(1, "a.roc");
    try printer.printNothingFound(0, null);
    try std.testing.expectEqualStrings(
        \\No findings in 1 file for a.roc
        \\No findings in 0 files
        \\
    , recorder.output.written());
}
