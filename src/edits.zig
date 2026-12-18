//! Applies findings' edits to the text of a file.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Finding = @import("Finding.zig");
const Edit = Finding.Edit;
const Rule = @import("Rule.zig");

pub const Outcome = union(enum) {
    edited: Edited,

    /// A finding with an edit that can't be made, which is a bug in its rule.
    broken: Finding,
};

pub const Edited = struct {
    text: []const u8,

    /// The findings whose edits were made. One that isn't here has no edits, or has one in the way
    /// of a finding that is.
    applied: []const Finding,
};

/// The text with the edits of `findings`, which come in the order of the file. A finding's edits
/// are made all together or not at all, and where two findings get in each other's way the first
/// wins. Nothing is made when any edit is broken.
///
/// In a file whose lines all end in `\r\n`, the lines of a replacement do too.
pub fn apply(
    arena: Allocator,
    text: []const u8,
    findings: []const Finding,
) Allocator.Error!Outcome {
    var applied: std.ArrayList(Finding) = .empty;
    var accepted: std.ArrayList(Edit) = .empty;
    for (findings) |finding| {
        if (finding.edits.len == 0) continue;
        if (isBroken(text, finding.edits)) return .{ .broken = finding };
        if (isInTheWay(finding.edits, accepted.items)) continue;
        try applied.append(arena, finding);
        try accepted.appendSlice(arena, finding.edits);
    }

    // A stable sort, so a finding's insertions at one place stay in its order.
    std.mem.sort(Edit, accepted.items, {}, comesBefore);

    const has_windows_lines = endsEveryLineForWindows(text);
    var edited: std.ArrayList(u8) = .empty;
    var kept: usize = 0;
    for (accepted.items) |edit| {
        try edited.appendSlice(arena, text[kept..edit.region.start.offset]);
        if (has_windows_lines) {
            try appendWithWindowsLines(arena, &edited, edit.replacement);
        } else {
            try edited.appendSlice(arena, edit.replacement);
        }
        kept = edit.region.end.offset;
    }
    try edited.appendSlice(arena, text[kept..]);
    return .{ .edited = .{ .text = edited.items, .applied = applied.items } };
}

/// Whether an edit isn't of whole characters in the text, or two of a finding's own overlap.
fn isBroken(text: []const u8, edits: []const Edit) bool {
    for (edits, 0..) |edit, index| {
        const start = edit.region.start.offset;
        const end = edit.region.end.offset;
        if (start > end or end > text.len) return true;
        if (isInsideCharacter(text, start) or isInsideCharacter(text, end)) return true;
        for (edits[0..index]) |other| {
            if (overlap(edit, other)) return true;
        }
    }
    return false;
}

fn isInsideCharacter(text: []const u8, offset: usize) bool {
    const continuation_mark = 0b10;
    return offset < text.len and text[offset] >> 6 == continuation_mark;
}

/// Whether any edit shares text with one that's accepted, or is an insertion in the same place,
/// where it isn't clear which comes first or whether both are still needed.
fn isInTheWay(edits: []const Edit, accepted: []const Edit) bool {
    for (edits) |edit| {
        for (accepted) |other| {
            if (overlap(edit, other)) return true;
            if (isInsertion(edit) and isInsertion(other) and
                edit.region.start.offset == other.region.start.offset) return true;
        }
    }
    return false;
}

/// Edits that only touch don't overlap, and neither does an insertion where another edit starts or
/// ends.
fn overlap(first: Edit, second: Edit) bool {
    return first.region.start.offset < second.region.end.offset and
        second.region.start.offset < first.region.end.offset;
}

fn isInsertion(edit: Edit) bool {
    return edit.region.start.offset == edit.region.end.offset;
}

/// By place, with an insertion before an edit of the text that follows it.
fn comesBefore(_: void, first: Edit, second: Edit) bool {
    if (first.region.start.offset != second.region.start.offset) {
        return first.region.start.offset < second.region.start.offset;
    }
    return first.region.end.offset < second.region.end.offset;
}

fn endsEveryLineForWindows(text: []const u8) bool {
    const line_count = std.mem.countScalar(u8, text, '\n');
    return line_count > 0 and line_count == std.mem.count(u8, text, "\r\n");
}

fn appendWithWindowsLines(
    arena: Allocator,
    text: *std.ArrayList(u8),
    replacement: []const u8,
) Allocator.Error!void {
    for (replacement, 0..) |byte, index| {
        const is_bare = byte == '\n' and (index == 0 or replacement[index - 1] != '\r');
        if (is_bare) try text.append(arena, '\r');
        try text.append(arena, byte);
    }
}

const example_rule: Rule = .{
    .name = "example",
    .summary = "",
    .explanation = "",
    .origin = "",
    .is_default = false,
    .check = undefined,
};

/// A finding with edits, each a start, an end and the new text.
fn findingWith(comptime edits: []const struct { u32, u32, []const u8 }) Finding {
    const converted = comptime converted: {
        var converted: [edits.len]Edit = undefined;
        for (edits, &converted) |edit, *slot| {
            slot.* = .{
                .region = .{ .start = .{ .offset = edit[0] }, .end = .{ .offset = edit[1] } },
                .replacement = edit[2],
            };
        }
        break :converted converted;
    };
    return .{
        .rule = &example_rule,
        .region = .from_raw_offsets(0, 0),
        .message = "",
        .edits = &converted,
    };
}

const Expected = struct {
    text: []const u8,

    /// Which of the findings are applied, by index.
    applied: []const usize,
};

fn expectEdited(text: []const u8, findings: []const Finding, expected: Expected) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const edited = (try apply(arena.allocator(), text, findings)).edited;
    try std.testing.expectEqualStrings(expected.text, edited.text);
    try std.testing.expectEqual(expected.applied.len, edited.applied.len);
    for (expected.applied, edited.applied) |index, finding| {
        try std.testing.expectEqual(findings[index].edits.ptr, finding.edits.ptr);
    }
}

fn expectBroken(text: []const u8, findings: []const Finding, index: usize) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const outcome = try apply(arena.allocator(), text, findings);
    try std.testing.expectEqual(findings[index].edits.ptr, outcome.broken.edits.ptr);
}

test "edits are made at the start, in the middle and at the end" {
    try expectEdited("one two six", &.{
        findingWith(&.{.{ 0, 3, "1" }}),
        findingWith(&.{.{ 4, 7, "2" }}),
        findingWith(&.{.{ 8, 11, "6" }}),
    }, .{ .text = "1 2 6", .applied = &.{ 0, 1, 2 } });
    try expectEdited("b", &.{
        findingWith(&.{ .{ 1, 1, "c" }, .{ 0, 0, "a" } }),
    }, .{ .text = "abc", .applied = &.{0} });
    try expectEdited("", &.{findingWith(&.{.{ 0, 0, "a" }})}, .{ .text = "a", .applied = &.{0} });
}

test "a finding without edits isn't applied, and without any the text stays" {
    const text = "\xEF\xBB\xBFone\r\ntwo\nthree";
    try expectEdited(text, &.{findingWith(&.{})}, .{ .text = text, .applied = &.{} });
}

test "an empty replacement removes the text" {
    try expectEdited("!(a)", &.{
        findingWith(&.{ .{ 1, 2, "" }, .{ 3, 4, "" } }),
    }, .{ .text = "!a", .applied = &.{0} });
}

test "where two findings' edits overlap, only the first's are made" {
    try expectEdited("abcdef", &.{
        findingWith(&.{.{ 0, 3, "1" }}),
        findingWith(&.{.{ 2, 4, "2" }}),
        findingWith(&.{.{ 1, 2, "3" }}),
        findingWith(&.{.{ 4, 6, "4" }}),
    }, .{ .text = "1d4", .applied = &.{ 0, 3 } });
    try expectEdited("abcdef", &.{
        findingWith(&.{.{ 1, 4, "1" }}),
        findingWith(&.{.{ 2, 2, "2" }}),
    }, .{ .text = "a1ef", .applied = &.{0} });
}

test "a finding with one edit in the way has none made" {
    try expectEdited("abcdef", &.{
        findingWith(&.{.{ 3, 5, "1" }}),
        findingWith(&.{ .{ 0, 1, "2" }, .{ 4, 6, "3" } }),
        findingWith(&.{.{ 0, 1, "4" }}),
    }, .{ .text = "4bc1f", .applied = &.{ 0, 2 } });
}

test "edits that only touch are all made" {
    try expectEdited("abcd", &.{
        findingWith(&.{.{ 0, 2, "1" }}),
        findingWith(&.{.{ 2, 4, "2" }}),
    }, .{ .text = "12", .applied = &.{ 0, 1 } });
    try expectEdited("abcd", &.{
        findingWith(&.{.{ 1, 3, "-" }}),
        findingWith(&.{.{ 3, 3, ">" }}),
        findingWith(&.{.{ 1, 1, "<" }}),
    }, .{ .text = "a<->d", .applied = &.{ 0, 1, 2 } });
}

test "of two findings' insertions in one place the first is made, and one finding's stay in order" {
    try expectEdited("ab", &.{
        findingWith(&.{ .{ 1, 1, "1" }, .{ 1, 1, "2" } }),
        findingWith(&.{.{ 1, 1, "3" }}),
    }, .{ .text = "a12b", .applied = &.{0} });
}

test "an edit that can't be made breaks the rest" {
    const fine = findingWith(&.{.{ 0, 1, "1" }});
    try expectBroken("abc", &.{ fine, findingWith(&.{.{ 2, 4, "" }}) }, 1);
    try expectBroken("abc", &.{ fine, findingWith(&.{.{ 4, 4, "" }}) }, 1);
    try expectBroken("abc", &.{ fine, findingWith(&.{.{ 2, 1, "" }}) }, 1);
    try expectBroken("aéb", &.{ fine, findingWith(&.{.{ 2, 3, "" }}) }, 1);
    try expectBroken("aéb", &.{ fine, findingWith(&.{.{ 1, 2, "" }}) }, 1);
    try expectBroken("abc", &.{ findingWith(&.{ .{ 0, 2, "" }, .{ 1, 3, "" } }), fine }, 0);
}

test "whole characters of many bytes can be edited" {
    try expectEdited("aéb", &.{
        findingWith(&.{.{ 1, 3, "ü" }}),
    }, .{ .text = "aüb", .applied = &.{0} });
}

test "new lines end as every line in the file does" {
    const insertion = findingWith(&.{.{ 3, 3, "x\ny\r\n" }});
    try expectEdited("a\r\nb\r\n", &.{insertion}, .{
        .text = "a\r\nx\r\ny\r\nb\r\n",
        .applied = &.{0},
    });
    try expectEdited("a\r\nb\n", &.{insertion}, .{
        .text = "a\r\nx\ny\r\nb\n",
        .applied = &.{0},
    });
}
