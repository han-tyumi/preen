//! One Roc file, read by the compiler's own parser.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");

const Comment = @import("Comment.zig");
const Tree = @import("Tree.zig");

const Source = @This();

path: []const u8,
text: []const u8,
env: *base.CommonEnv,
ast: *parse.AST,

/// Every statement, expression, pattern and type annotation.
tree: Tree,

/// Every comment, in order.
comments: []const Comment,

/// The compiler holds places in a file in 32 bits.
pub const largest_file: std.Io.Limit = .limited(std.math.maxInt(u32));

/// A place in a file, counted from one as editors count.
pub const Position = struct { line: u32, column: u32 };

/// Parses `text`, which must outlive the source. A file with syntax errors still parses: ask
/// `hasSyntaxErrors` before trusting its tree.
pub fn init(allocator: Allocator, path: []const u8, text: []const u8) Allocator.Error!Source {
    const env = try allocator.create(base.CommonEnv);
    errdefer allocator.destroy(env);
    env.* = try .init(allocator, text);
    errdefer env.deinit(allocator);
    try env.calcLineStarts(allocator);
    const ast = try parse.file(allocator, env);
    errdefer ast.deinit();
    var tree: Tree = try .init(allocator, ast);
    errdefer tree.deinit(allocator);
    return .{
        .path = path,
        .text = text,
        .env = env,
        .ast = ast,
        .tree = tree,
        .comments = try Comment.all(allocator, text, ast),
    };
}

pub fn deinit(source: *Source, allocator: Allocator) void {
    allocator.free(source.comments);
    source.tree.deinit(allocator);
    source.ast.deinit();
    source.env.deinit(allocator);
    allocator.destroy(source.env);
    source.* = undefined;
}

pub fn hasSyntaxErrors(source: Source) bool {
    return source.ast.tokenize_had_errors or
        source.ast.tokenize_diagnostics.items.len > 0 or
        source.ast.parse_diagnostics.items.len > 0;
}

/// Where a region starts.
pub fn positionOf(source: Source, region: base.Region) Position {
    const info = source.env.calcRegionInfo(region);
    return .{ .line = info.start_line_idx + 1, .column = info.start_col_idx + 1 };
}

/// The text of the tokens from `region.start` up to `region.end`.
pub fn regionOf(source: Source, region: parse.AST.TokenizedRegion) base.Region {
    return source.ast.tokenizedRegionToRegion(region);
}

pub fn textOf(source: Source, region: base.Region) []const u8 {
    return source.text[region.start.offset..region.end.offset];
}

/// The comments before what starts at `region`, such as a node or another comment, with only space
/// in between. The first may follow the code before it on its line, so ask `has_own_line`.
pub fn commentsBefore(source: Source, region: base.Region) []const Comment {
    const end = std.sort.partitionPoint(Comment, source.comments, region.start.offset, endsBy);
    var start = end;
    var next_offset = region.start.offset;
    while (start > 0) : (start -= 1) {
        const comment = source.comments[start - 1].region;
        if (!isSpace(source.text[comment.end.offset..next_offset])) break;
        next_offset = comment.start.offset;
    }
    return source.comments[start..end];
}

/// The first token that starts at or after where `region` starts, which is the file's last token,
/// `EndOfFile`, when nothing else does. The one before it, if it isn't token zero, comes before.
pub fn nextToken(source: Source, region: base.Region) parse.AST.Token.Idx {
    const regions = source.ast.tokens.tokens.items(.region);
    const next = std.sort.partitionPoint(base.Region, regions, region.start.offset, startsBefore);
    return @intCast(@min(next, regions.len - 1));
}

/// How many blank lines are right above the line `region` starts on. None if something else comes
/// before it on that line.
pub fn blankLinesBefore(source: Source, region: base.Region) usize {
    var lines = std.mem.splitBackwardsScalar(u8, source.text[0..region.start.offset], '\n');
    if (!isSpace(lines.first())) return 0;
    var count: usize = 0;
    while (lines.next()) |line| : (count += 1) {
        if (!isSpace(line)) break;
    }
    return count;
}

fn endsBy(offset: u32, comment: Comment) bool {
    return comment.region.end.offset <= offset;
}

fn startsBefore(offset: u32, region: base.Region) bool {
    return region.start.offset < offset;
}

fn isSpace(text: []const u8) bool {
    return std.mem.trim(u8, text, &std.ascii.whitespace).len == 0;
}

test "a position counts lines and columns from one" {
    var source: Source = try .init(std.testing.allocator, "Example.roc", "first = 1\nsecond = 2\n");
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());

    const position = source.positionOf(regionOfText(source, "second"));
    try std.testing.expectEqual(Position{ .line = 2, .column = 1 }, position);
}

test "a file that isn't Roc has syntax errors" {
    var source: Source = try .init(std.testing.allocator, "Example.roc", "first = = 1\n");
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(source.hasSyntaxErrors());
}

test "the comments before a node are the ones with no code in between" {
    const text =
        \\## Apart
        \\first = 1 # After
        \\
        \\# Above
        \\
        \\## Doc
        \\second = [2]
        \\third = 3
        \\
    ;
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);

    const before_second = source.commentsBefore(regionOfText(source, "second"));
    try std.testing.expectEqual(3, before_second.len);
    try std.testing.expectEqualStrings("# After", before_second[0].text);
    try std.testing.expectEqualStrings("# Above", before_second[1].text);
    try std.testing.expectEqualStrings("## Doc", before_second[2].text);

    try std.testing.expectEqual(2, source.commentsBefore(before_second[2].region).len);
    try std.testing.expectEqual(1, source.commentsBefore(regionOfText(source, "first")).len);
    try std.testing.expectEqual(0, source.commentsBefore(regionOfText(source, "2]")).len);
    try std.testing.expectEqual(0, source.commentsBefore(regionOfText(source, "third")).len);
}

test "blank lines are counted right above a line, with or without space in them" {
    const text = "\n# First\n\n \t\r\n# Second\nthird = 3\n\nfourth = [4]\n";
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);

    try std.testing.expectEqual(1, source.blankLinesBefore(regionOfText(source, "# First")));
    try std.testing.expectEqual(2, source.blankLinesBefore(regionOfText(source, "# Second")));
    try std.testing.expectEqual(0, source.blankLinesBefore(regionOfText(source, "third")));
    try std.testing.expectEqual(1, source.blankLinesBefore(regionOfText(source, "fourth")));
    try std.testing.expectEqual(0, source.blankLinesBefore(regionOfText(source, "[4]")));
}

test "the next token is the one at a region, or the first after a comment" {
    const text = "# First\ntotal = 1\n# Last\n";
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);

    try std.testing.expectEqual(0, source.nextToken(source.comments[0].region));
    try std.testing.expectEqual(1, source.nextToken(regionOfText(source, "= 1")));
    try std.testing.expectEqual(2, source.nextToken(regionOfText(source, "1")));
    const last = source.nextToken(source.comments[1].region);
    try std.testing.expectEqual(.EndOfFile, source.ast.tokens.tokenTag(last));
}

fn regionOfText(source: Source, text: []const u8) base.Region {
    const start = std.mem.find(u8, source.text, text).?;
    return .from_raw_offsets(@intCast(start), @intCast(start + text.len));
}
