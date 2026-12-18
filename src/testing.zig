//! What rules' tests share: running one rule over Roc text and comparing what it finds.

const std = @import("std");
const Allocator = std.mem.Allocator;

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
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = try withTabs(arena.allocator(), roc);
    const source: Source = try .init(arena.allocator(), "Example.roc", text);
    try std.testing.expect(!source.hasSyntaxErrors());

    var found: std.Io.Writer.Allocating = .init(arena.allocator());
    for (try rules.check(arena.allocator(), &source, &.{rule})) |finding| {
        const position = source.positionOf(finding.region);
        try found.writer.print("{d}:{d}: {s}\n", .{
            position.line,
            position.column,
            finding.message,
        });
    }
    try std.testing.expectEqualStrings(expected, found.written());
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
