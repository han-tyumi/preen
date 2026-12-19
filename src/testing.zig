//! What rules' tests share: running one rule over Roc text, comparing what it finds, and comparing
//! the text its edits leave.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Finding = @import("Finding.zig");
const Project = @import("Project.zig");
const Rule = @import("Rule.zig");
const rules = @import("rules.zig");
const Source = @import("Source.zig");

const spaces_for_a_tab = "    ";

/// Fails unless `rule` finds exactly `expected` in `roc`, one `line:column: message` per finding.
/// The Roc text must parse: a test of text with syntax errors tests nothing.
///
/// Every four spaces a line of `roc` starts with stand for a tab, which is how `roc fmt` indents
/// and which Zig's multiline strings can't hold.
pub fn expectFindings(rule: *const Rule, roc: []const u8, expected: []const u8) !void {
    try expectFindingsIn(rule, .{ .roc = roc }, expected);
}

/// A file to run a rule over, `Example.roc`, and the project's other files.
pub const Example = struct {
    roc: []const u8,
    others: []const Project.Files.File = &.{},

    /// What the project lets through the rule.
    allowed_names: []const []const u8 = &.{},
};

/// `expectFindings` for a rule that reads other modules or what the project lets through. Every
/// file has tabs as it says.
pub fn expectFindingsIn(rule: *const Rule, example: Example, expected: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source = try parsed(arena.allocator(), example.roc);
    const others = try arena.allocator().dupe(Project.Files.File, example.others);
    for (others) |*file| file.text = try withTabs(arena.allocator(), file.text);
    var project: Project = .{ .arena = arena.allocator(), .files = .{ .given = others } };

    var found: std.Io.Writer.Allocating = .init(arena.allocator());
    for (try rules.check(arena.allocator(), &source, .{
        .selected = &.{rule},
        .allowances = &.{.{ .rule = rule, .names = example.allowed_names }},
        .project = &project,
    })) |finding| {
        const position = source.positionOf(finding.region);
        try found.writer.print("{d}:{d}: {s}\n", .{
            position.line,
            position.column,
            finding.message,
        });
    }
    try std.testing.expectEqualStrings(expected, found.written());
}

/// Fails unless the edits of everything `rule` finds in `roc` turn it into `expected`, where the
/// rule finds nothing it can edit. Both must parse, and both have tabs as `expectFindings` says.
pub fn expectEdited(rule: *const Rule, roc: []const u8, expected: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const before = try parsed(arena.allocator(), roc);
    const edited = try withEdits(arena.allocator(), &before, rule);
    try std.testing.expectEqualStrings(try withTabs(arena.allocator(), expected), edited);

    const after = try parsed(arena.allocator(), expected);
    try std.testing.expectEqualStrings(edited, try withEdits(arena.allocator(), &after, rule));
}

/// Parses text whose leading spaces stand for tabs, and fails if it has syntax errors.
fn parsed(arena: Allocator, roc: []const u8) !Source {
    const source: Source = try .init(arena, "Example.roc", try withTabs(arena, roc));
    try std.testing.expect(!source.hasSyntaxErrors());
    return source;
}

/// The text of a file after every edit `rule` has for it. Edits that overlap fail the test.
fn withEdits(arena: Allocator, source: *const Source, rule: *const Rule) ![]const u8 {
    var edits: std.ArrayList(Finding.Edit) = .empty;
    for (try rules.check(arena, source, .{ .selected = &.{rule} })) |finding| {
        try edits.appendSlice(arena, finding.edits);
    }
    std.mem.sort(Finding.Edit, edits.items, {}, startsBefore);

    var text: std.ArrayList(u8) = .empty;
    var kept: usize = 0;
    for (edits.items) |edit| {
        try std.testing.expect(kept <= edit.region.start.offset);
        try text.appendSlice(arena, source.text[kept..edit.region.start.offset]);
        try text.appendSlice(arena, edit.replacement);
        kept = edit.region.end.offset;
    }
    try text.appendSlice(arena, source.text[kept..]);
    return text.items;
}

fn startsBefore(_: void, first: Finding.Edit, second: Finding.Edit) bool {
    return first.region.start.offset < second.region.start.offset;
}

fn withTabs(allocator: Allocator, roc: []const u8) Allocator.Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, roc, '\n');
    var is_first = true;
    while (lines.next()) |line| {
        if (!is_first) try text.append(allocator, '\n');
        is_first = false;
        var rest = line;
        while (std.mem.startsWith(u8, rest, spaces_for_a_tab)) {
            try text.append(allocator, '\t');
            rest = rest[spaces_for_a_tab.len..];
        }
        try text.appendSlice(allocator, rest);
    }
    return text.items;
}

test "four spaces at the start of a line become a tab, and others stay" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(
        "a\n\tb    c\n\t\td\n",
        try withTabs(arena.allocator(), "a\n    b    c\n        d\n"),
    );
}
