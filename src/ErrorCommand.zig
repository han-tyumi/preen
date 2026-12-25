//! GitHub's `::error` workflow command, which puts an error on the lines of a pull request when a
//! workflow prints it.

const std = @import("std");
const builtin = @import("builtin");

const discovery = @import("discovery.zig");
const Source = @import("Source.zig");

const ErrorCommand = @This();

/// From the top of the repository, with `/` between folders.
path: []const u8,

/// Null when it's about all of a file or folder.
span: ?Span,
title: []const u8,
message: []const u8,

/// Where something starts, and the place one column after its last.
pub const Span = struct { start: Source.Position, end: Source.Position };

/// Writes the command on a line of its own.
pub fn write(command: ErrorCommand, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    try writer.writeAll("::error file=");
    try writeEscaped(writer, command.path, .{ .part = .property });
    if (command.span) |span| {
        try writer.print(",line={d}", .{span.start.line});

        // GitHub takes columns only for what's on one line.
        const is_one_line = span.start.line == span.end.line;
        if (is_one_line) try writer.print(",col={d}", .{span.start.column});
        try writer.print(",endLine={d}", .{span.end.line});
        if (is_one_line) try writer.print(",endColumn={d}", .{span.end.column});
    }
    try writer.writeAll(",title=");
    try writeEscaped(writer, command.title, .{ .part = .property });
    try writer.writeAll("::");
    try writeEscaped(writer, command.message, .{ .part = .message });
    try writer.writeByte('\n');
}

/// Writes text with what would end it, or be read as an escape, written as GitHub reads it back.
fn writeEscaped(
    writer: *std.Io.Writer,
    text: []const u8,
    options: struct { part: enum { property, message } },
) std.Io.Writer.Error!void {
    for (text) |byte| switch (byte) {
        '%' => try writer.writeAll("%25"),
        '\r' => try writer.writeAll("%0D"),
        '\n' => try writer.writeAll("%0A"),
        ':', ',' => if (options.part == .property)
            try writer.print("%{X:0>2}", .{byte})
        else
            try writer.writeByte(byte),
        else => try writer.writeByte(byte),
    };
}

fn expectLine(command: ErrorCommand, expected: []const u8) !void {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try command.write(&output.writer);
    try std.testing.expectEqualStrings(expected, output.written());
}

const example: ErrorCommand = .{
    .path = "shop/Price.roc",
    .span = .{ .start = .{ .line = 1, .column = 1 }, .end = .{ .line = 1, .column = 6 } },
    .title = "void-module",
    .message = "`Price` has no data in it, so it's `Price :: [].{`",
};

test "an error on one line has its columns" {
    try expectLine(example, "::error file=shop/Price.roc,line=1,col=1,endLine=1,endColumn=6," ++
        "title=void-module::`Price` has no data in it, so it's `Price :: [].{`\n");
}

test "an error over more than one line has no columns" {
    var command = example;
    command.span = .{ .start = .{ .line = 1, .column = 1 }, .end = .{ .line = 3, .column = 2 } };
    command.message = "long";
    try expectLine(
        command,
        "::error file=shop/Price.roc,line=1,endLine=3,title=void-module::long\n",
    );
}

test "an error about all of a file has neither lines nor columns" {
    var command = example;
    command.span = null;
    command.message = "unread";
    try expectLine(command, "::error file=shop/Price.roc,title=void-module::unread\n");
}

test "what would end a property or the message is escaped" {
    var command = example;
    command.path = "a%b\r\nc:d,e.roc";
    command.title = "1% a\r\nb: c, d";
    command.message = "1% a\r\nb: c, d %0A";
    try expectLine(command, "::error file=a%25b%0D%0Ac%3Ad%2Ce.roc,line=1,col=1,endLine=1," ++
        "endColumn=6,title=1%25 a%0D%0Ab%3A c%2C d::1%25 a%0D%0Ab: c, d %250A\n");
}

test "a path written with a backslash has a slash on Windows, where one is between folders" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const is_windows = builtin.os.tag == .windows;
    var command = example;
    command.path = try discovery.tidyPath(
        arena.allocator(),
        "shop\\Price.roc",
        if (is_windows) "C:\\work" else "/work",
    );
    command.message = "found";

    // Elsewhere the backslash is part of the file's name.
    const shown = if (is_windows) "shop/Price.roc" else "shop\\Price.roc";
    var expected_buffer: [128]u8 = undefined;
    try expectLine(command, try std.mem.print(
        &expected_buffer,
        "::error file={s},line=1,col=1,endLine=1,endColumn=6,title=void-module::found\n",
        .{shown},
    ));
}
