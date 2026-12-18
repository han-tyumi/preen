//! A comment on a line of its own has a blank line above it, unless it starts a block.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");
const Token = parse.AST.Token;

const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const testing = @import("../testing.zig");

pub const rule: Rule = .{
    .name = "comment-blank-line",
    .summary = "A comment on a line of its own has a blank line above it, unless it starts a block",
    .explanation =
    \\A blank line above a comment shows that it's about the code below it, not the code above:
    \\
    \\    total = 8
    \\
    \\    # A stash has four tabs.    # This
    \\    tabs = 4
    \\
    \\    total = 8
    \\    # A stash has four tabs.    # Not this
    \\    tabs = 4
    \\
    \\The first line of a file, of a block and of a definition's value needs none, and neither does
    \\a comment right under another.
    ,
    .origin = "A project's own choice, which Roc's documents don't ask for",
    .is_default = false,
    .check = check,
};

/// Where each statement and each branch of a match starts in the file.
const Starts = std.AutoHashMapUnmanaged(u32, void);

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    const starts = try startsOf(pass.arena, source);
    for (source.comments) |comment| {
        if (!comment.has_own_line or source.blankLinesBefore(comment.region) > 0) continue;
        const above = source.commentsBefore(comment.region);
        if (above.len > 0 and above[above.len - 1].has_own_line) continue;
        const next = source.nextToken(comment.region);
        if (next == 0 or startsBlock(source, .{ .next = next, .starts = &starts })) continue;

        const start = comment.region.start.offset;
        const line_break = std.mem.findScalarLast(u8, source.text[0..start], '\n') orelse continue;
        const line_start: u32 = @intCast(line_break + 1);
        try pass.report(
            comment.region,
            "a blank line goes above a comment, unless it starts a block",
            .{ .edits = &.{.{
                .region = .from_raw_offsets(line_start, line_start),
                .replacement = "\n",
            }} },
        );
    }
}

fn startsOf(arena: Allocator, source: *const Source) Allocator.Error!Starts {
    const tree = source.tree;
    var starts: Starts = .empty;
    for (tree.nodes) |node| {
        const is_start = switch (node.syntax) {
            .statement => true,
            .pattern => if (tree.parentOf(node)) |parent| switch (parent.syntax) {
                .expression => |index| source.ast.store.getExpr(index) == .match,
                .statement, .pattern, .type_annotation => false,
            } else false,
            .expression, .type_annotation => false,
        };
        if (is_start) try starts.put(arena, node.region.start.offset, {});
    }
    return starts;
}

const Place = struct {
    /// The first token after the comment.
    next: Token.Idx,
    starts: *const Starts,
};

/// Whether a comment is the first line of what's in brackets, of a value, or of the lines that a
/// statement, a branch or an item goes on over.
fn startsBlock(source: *const Source, place: Place) bool {
    const tokens = source.ast.tokens;
    if (isFollowed(tokens.tokenTag(place.next - 1))) return true;
    const next_tag = tokens.tokenTag(place.next);
    if (next_tag == .EndOfFile or isClosing(next_tag)) return false;
    if (startsPart(source, place.next, place.starts)) return false;

    // The comment is inside a statement, a branch or an item. It's the first line under that when
    // no line before it starts there, other than in brackets and with the one that closes them.
    var token = place.next;
    var closed_brackets: usize = 0;
    while (token > 0) {
        token -= 1;
        const tag = tokens.tokenTag(token);
        if (isClosing(tag)) {
            closed_brackets += 1;
            continue;
        }
        if (isOpening(tag)) closed_brackets -|= 1;
        if (closed_brackets > 0) continue;
        if (startsPart(source, token, place.starts)) return true;
        if (startsLine(source, token)) return false;
    }
    return true;
}

/// Whether a token is the first of a statement, a branch or something between brackets and commas.
fn startsPart(source: *const Source, token: Token.Idx, starts: *const Starts) bool {
    if (token == 0) return true;
    const before = source.ast.tokens.tokenTag(token - 1);
    return before == .Comma or isOpening(before) or
        starts.contains(source.ast.tokens.resolve(token).start.offset);
}

fn startsLine(source: *const Source, token: Token.Idx) bool {
    const gap: base.Region = .{
        .start = source.ast.tokens.resolve(token - 1).end,
        .end = source.ast.tokens.resolve(token).start,
    };
    return std.mem.findScalar(u8, source.textOf(gap), '\n') != null;
}

/// Whether what comes after a token is a block or a value of its own.
fn isFollowed(tag: Token.Tag) bool {
    return isOpening(tag) or switch (tag) {
        .OpAssign,
        .OpBar,
        .OpColon,
        .OpColonEqual,
        .OpDoubleColon,
        .OpArrow,
        .OpFatArrow,
        .KwElse,
        => true,
        else => false,
    };
}

fn isOpening(tag: Token.Tag) bool {
    return switch (tag) {
        .OpenRound, .NoSpaceOpenRound, .OpenSquare, .OpenCurly, .OpenStringInterpolation => true,
        else => false,
    };
}

fn isClosing(tag: Token.Tag) bool {
    return switch (tag) {
        .CloseRound, .CloseSquare, .CloseCurly, .CloseStringInterpolation => true,
        else => false,
    };
}

test "a comment right under code is found, and a blank line goes above it" {
    const roc =
        \\Module :: [].{
        \\    is_level = |text|
        \\        text == "level"
        \\    # Right under the code.
        \\}
        \\expect Module.is_level("level")
        \\## Right under a test.
        \\helper = 8 # After code
        \\# Right under that.
        \\
    ;
    try testing.expectFindings(&rule, roc,
        \\4:2: a blank line goes above a comment, unless it starts a block
        \\7:1: a blank line goes above a comment, unless it starts a block
        \\9:1: a blank line goes above a comment, unless it starts a block
        \\
    );
    try testing.expectEdited(&rule, roc,
        \\Module :: [].{
        \\    is_level = |text|
        \\        text == "level"
        \\
        \\    # Right under the code.
        \\}
        \\expect Module.is_level("level")
        \\
        \\## Right under a test.
        \\helper = 8 # After code
        \\
        \\# Right under that.
        \\
    );
}

test "a comment after a blank line, another comment or the start of a block is fine" {
    try testing.expectFindings(&rule,
        \\# The first line.
        \\Module :: [].{
        \\    # The block's first line.
        \\    ## Says so.
        \\    is_level : Str -> Bool
        \\    is_level = |text|
        \\        # The body's first line.
        \\        text == "level"
        \\}
        \\
        \\# After a blank line,
        \\# and the next line of it.
        \\expect Module.is_level("level")
        \\
        \\levels = [ # One for each slot.
        \\    # The list's first line.
        \\    1,
        \\    sum(
        \\        # The call's first line.
        \\        2,
        \\    ),
        \\]
        \\
        \\text = "a ${
        \\    # The name's own.
        \\    name
        \\} b"
        \\
    , "");
}

test "a comment between items, fields, branches and statements is found" {
    try testing.expectFindings(&rule,
        \\counts = [
        \\    1,
        \\    # Between items.
        \\    2
        \\    # After the last.
        \\]
        \\
        \\Point : {
        \\    left : U64,
        \\    # Between fields.
        \\    top : U64,
        \\}
        \\
        \\pick = |slot| match slot {
        \\    Helmet => {
        \\        found = 1
        \\        # Between statements.
        \\        found
        \\    }
        \\    # Between branches.
        \\    Gloves =>
        \\    # The branch's first line.
        \\        2
        \\}
        \\
    ,
        \\3:2: a blank line goes above a comment, unless it starts a block
        \\5:2: a blank line goes above a comment, unless it starts a block
        \\10:2: a blank line goes above a comment, unless it starts a block
        \\17:3: a blank line goes above a comment, unless it starts a block
        \\20:2: a blank line goes above a comment, unless it starts a block
        \\
    );
}

test "a comment that starts a value is fine after lines that lead up to it" {
    try testing.expectFindings(&rule,
        \\pick = |slot| match slot {
        \\    Helmet
        \\    | Gloves =>
        \\    # The branch's first line.
        \\        1
        \\}
        \\
        \\choose = |is_known|
        \\    if is_known
        \\        1
        \\    else
        \\        # The other's first line.
        \\        2
        \\
    , "");
}

test "a comment in a chain is fine above its first line, and found above others" {
    const roc =
        \\total = join(
        \\    first,
        \\    second,
        \\)
        \\    # The chain's first line.
        \\    .map(double)
        \\    # A later line.
        \\    .map(
        \\        half
        \\            # The item's own.
        \\            .then(double),
        \\    )
        \\
    ;
    try testing.expectFindings(&rule, roc,
        \\7:2: a blank line goes above a comment, unless it starts a block
        \\
    );
    try testing.expectEdited(&rule, roc,
        \\total = join(
        \\    first,
        \\    second,
        \\)
        \\    # The chain's first line.
        \\    .map(double)
        \\
        \\    # A later line.
        \\    .map(
        \\        half
        \\            # The item's own.
        \\            .then(double),
        \\    )
        \\
    );
}

test "where a comment is doesn't depend on how the code is indented" {
    const roc = "Module :: [].{\n# First.\none = 1\n\t\t# Second.\ntwo = 2\n}\n";
    try testing.expectFindings(&rule, roc,
        \\4:3: a blank line goes above a comment, unless it starts a block
        \\
    );
}

test "a `#` in text on a line of its own isn't a comment" {
    try testing.expectFindings(&rule,
        \\text =
        \\    \\ first
        \\    \\# second
        \\
    , "");
}
