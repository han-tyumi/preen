//! One Roc file, read by the compiler's own parser.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");

const Source = @This();

path: []const u8,
text: []const u8,
env: *base.CommonEnv,
ast: *parse.AST,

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
    return .{ .path = path, .text = text, .env = env, .ast = try parse.file(allocator, env) };
}

pub fn deinit(source: *Source, allocator: Allocator) void {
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

test "a position counts lines and columns from one" {
    var source: Source = try .init(std.testing.allocator, "Example.roc", "first = 1\nsecond = 2\n");
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());

    const second = std.mem.find(u8, source.text, "second").?;
    const position = source.positionOf(.from_raw_offsets(@intCast(second), @intCast(second + 6)));
    try std.testing.expectEqual(Position{ .line = 2, .column = 1 }, position);
}

test "a file that isn't Roc has syntax errors" {
    var source: Source = try .init(std.testing.allocator, "Example.roc", "first = = 1\n");
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(source.hasSyntaxErrors());
}
