//! A comment in a Roc file. The compiler's tokens and tree leave comments out, so they're found
//! where `roc fmt` finds them: in the text between two tokens. A `#` in a string is part of a
//! token, so it's never taken for one.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");
const Ast = parse.AST;

const Source = @import("Source.zig");

const Comment = @This();

/// From the `#` to the end of the line, without the line break.
region: base.Region,

/// The comment with its `#`s.
text: []const u8,

/// Whether it starts with `##` and not `###`, as the compiler tells a doc comment.
is_doc: bool,

/// Whether nothing but space comes before it on its line.
has_own_line: bool,

/// How many tabs its line starts with, which is how deep `roc fmt` indents it.
depth: usize,

/// Every comment in a file, in order. `text` must be what `ast` was parsed from.
pub fn all(allocator: Allocator, text: []const u8, ast: *const Ast) Allocator.Error![]Comment {
    var comments: std.ArrayList(Comment) = .empty;
    errdefer comments.deinit(allocator);
    var gap_start: usize = 0;
    for (ast.tokens.tokens.items(.region)) |token| {
        try appendFrom(&comments, allocator, .{
            .text = text,
            .start = gap_start,
            .end = token.start.offset,
        });
        gap_start = token.end.offset;
    }
    return comments.toOwnedSlice(allocator);
}

/// The text between two tokens, which is only space and comments.
const Gap = struct { text: []const u8, start: usize, end: usize };

fn appendFrom(
    comments: *std.ArrayList(Comment),
    allocator: Allocator,
    gap: Gap,
) Allocator.Error!void {
    var position = gap.start;
    while (std.mem.findScalarPos(u8, gap.text[0..gap.end], position, '#')) |start| {
        const end = std.mem.findAnyPos(u8, gap.text[0..gap.end], start, "\r\n") orelse gap.end;
        const text = gap.text[start..end];
        const line_start = if (std.mem.findScalarLast(u8, gap.text[0..start], '\n')) |line_break|
            line_break + 1
        else
            0;
        const before = gap.text[line_start..start];
        const after_tabs = std.mem.trimStart(u8, before, "\t");
        try comments.append(allocator, .{
            .region = .from_raw_offsets(@intCast(start), @intCast(end)),
            .text = text,
            .is_doc = base.doc_comment.isDocCommentLine(text),
            .has_own_line = std.mem.trim(u8, before, &std.ascii.whitespace).len == 0,
            .depth = before.len - after_tabs.len,
        });
        position = end;
    }
}

/// What the comment says, without its `#`s and the space around it.
pub fn words(comment: Comment) []const u8 {
    return std.mem.trim(u8, std.mem.trimStart(u8, comment.text, "#"), &std.ascii.whitespace);
}

fn expectComments(text: []const u8, expected: []const []const u8) !void {
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());
    try std.testing.expectEqual(expected.len, source.comments.len);
    for (expected, source.comments) |expected_text, comment| {
        try std.testing.expectEqualStrings(expected_text, comment.text);
        try std.testing.expectEqualStrings(
            expected_text,
            text[comment.region.start.offset..comment.region.end.offset],
        );
    }
}

test "comments come in order, wherever they are between tokens" {
    try expectComments(
        \\# First
        \\total = [ # in a list
        \\    1,
        \\    # on its own
        \\    2,
        \\] # after
        \\# last
    , &.{ "# First", "# in a list", "# on its own", "# after", "# last" });
}

test "a file of only comments, and one with Windows line breaks" {
    try expectComments("# Only\n#\n", &.{ "# Only", "#" });
    try expectComments("# First\r\ntotal = 1 # then\r\n", &.{ "# First", "# then" });
}

test "a `#` in text isn't a comment" {
    try expectComments(
        \\plain = "a # b"
        \\escaped = "\"# b"
        \\character = '#'
        \\lines =
        \\    \\# a
        \\    \\b # c ${"# d"} # e
        \\    # A comment after it
        \\filled = "# ${plain.concat("# a ${"#"} # b")} # c" # d
        \\
    , &.{ "# A comment after it", "# d" });
}

test "a comment in an interpolation is one, as the tokenizer skips it" {
    try expectComments(
        \\filled = "# ${
        \\    # About the name
        \\    plain
        \\} #"
        \\
    , &.{"# About the name"});
}

test "a comment knows its line, its depth and whether it's a doc comment" {
    const text =
        "### Header\n" ++
        "## Doc\n" ++
        "Util :: [].{\n" ++
        "\t#Own\n" ++
        "\tone = 1 ## After\n" ++
        "}\n";
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);

    const Expected = struct { words: []const u8, is_doc: bool, has_own_line: bool, depth: usize };
    const expected = [_]Expected{
        .{ .words = "Header", .is_doc = false, .has_own_line = true, .depth = 0 },
        .{ .words = "Doc", .is_doc = true, .has_own_line = true, .depth = 0 },
        .{ .words = "Own", .is_doc = false, .has_own_line = true, .depth = 1 },
        .{ .words = "After", .is_doc = true, .has_own_line = false, .depth = 1 },
    };
    try std.testing.expectEqual(expected.len, source.comments.len);
    for (expected, source.comments) |wanted, comment| {
        try std.testing.expectEqualStrings(wanted.words, comment.words());
        try std.testing.expectEqual(wanted.is_doc, comment.is_doc);
        try std.testing.expectEqual(wanted.has_own_line, comment.has_own_line);
        try std.testing.expectEqual(wanted.depth, comment.depth);
    }
}

test "between two tokens of Roc's standard library there's only space and comments" {
    const text = @embedFile("Builtin.roc");
    var source: Source = try .init(std.testing.allocator, "Builtin.roc", text);
    defer source.deinit(std.testing.allocator);

    var remaining = source.comments;
    var gap_start: usize = 0;
    for (source.ast.tokens.tokens.items(.region)) |token| {
        while (remaining.len > 0 and remaining[0].region.start.offset < token.start.offset) {
            const comment = remaining[0].region;
            try expectSpace(text[gap_start..comment.start.offset]);
            gap_start = comment.end.offset;
            remaining = remaining[1..];
        }
        try expectSpace(text[gap_start..token.start.offset]);
        gap_start = token.end.offset;
    }
    try std.testing.expectEqual(text.len, gap_start);
    try std.testing.expectEqual(0, remaining.len);
}

fn expectSpace(text: []const u8) !void {
    try std.testing.expectEqualStrings("", std.mem.trim(u8, text, &std.ascii.whitespace));
}
