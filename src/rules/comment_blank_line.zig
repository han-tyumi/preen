//! A comment on a line of its own has a blank line above it, unless it starts a block.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const testing = @import("../testing.zig");
const Tree = @import("../Tree.zig");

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
    \\a comment right under another. What's in brackets is a block, and so is what a function, a
    \\branch, a loop or an `expect` has in it. A comment between the lines of one expression needs a
    \\blank line too, as between the methods of a chain, the patterns of one branch or the lines of
    \\a text.
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    const parts = try partsOf(pass.arena, source.tree);
    for (source.comments) |comment| {
        if (!comment.has_own_line or source.blankLinesBefore(comment.region) > 0) continue;
        const above = source.commentsBefore(comment.region);
        if (above.len > 0 and above[above.len - 1].has_own_line) continue;
        const next = source.nextToken(comment.region);
        if (next == 0 or startsBlock(source, .{ .next = next, .parts = &parts })) continue;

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

/// What starts at an offset in the file, where the token before it doesn't tell.
const Parts = std.AutoHashMapUnmanaged(u32, Part);

const Part = enum {
    /// What a branch of an `if`, a loop or an `expect` has in it, which may have no bracket.
    body,

    /// A pattern after the first of a branch's. The `|` before it isn't a lambda's.
    later_alternative,
};

fn partsOf(arena: Allocator, tree: Tree) Allocator.Error!Parts {
    var parts: Parts = .empty;
    for (tree.nodes) |node| {
        const parent = tree.parentOf(node) orelse continue;
        const part: Part = switch (node.syntax) {
            .expression => |expression| if (bodyOf(tree.ast, parent) == expression)
                .body
            else
                continue,
            .pattern => if (isLaterAlternative(tree.ast, .{ .node = node, .parent = parent }))
                .later_alternative
            else
                continue,
            .statement, .type_annotation => continue,
        };
        try parts.put(arena, node.region.start.offset, part);
    }
    return parts;
}

/// What an `if`, a loop or an `expect` has in it. An `else` says by itself where its branch starts.
fn bodyOf(ast: *const Ast, node: Tree.Node) ?Ast.Expr.Idx {
    return switch (node.syntax) {
        .statement => |statement| switch (ast.store.getStatement(statement)) {
            inline .@"for", .@"while", .expect => |holder| holder.body,
            else => null,
        },
        .expression => |expression| switch (ast.store.getExpr(expression)) {
            inline .if_then_else, .if_without_else => |branches| branches.then,
            .for_expr => |loop| loop.body,
            else => null,
        },
        .pattern, .type_annotation => null,
    };
}

const Child = struct { node: Tree.Node, parent: Tree.Node };

fn isLaterAlternative(ast: *const Ast, child: Child) bool {
    return switch (child.parent.syntax) {
        .pattern => |pattern| ast.store.getPattern(pattern) == .alternatives and
            child.node.region.start.offset != child.parent.region.start.offset,
        .statement, .expression, .type_annotation => false,
    };
}

const Place = struct {
    /// The first token after the comment.
    next: Ast.Token.Idx,
    parts: *const Parts,
};

/// Whether a comment is the first line of what's in brackets, of a body or of a value.
fn startsBlock(source: *const Source, place: Place) bool {
    const tokens = source.ast.tokens;
    if (place.parts.get(tokens.resolve(place.next).start.offset)) |part| return switch (part) {
        .body => true,
        .later_alternative => false,
    };
    return switch (tokens.tokenTag(place.next - 1)) {
        .OpenRound,
        .NoSpaceOpenRound,
        .OpenSquare,
        .OpenCurly,
        .OpenStringInterpolation,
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
        \\    2,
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

test "a comment that starts a value or a body is fine after lines that lead up to it" {
    try testing.expectFindings(&rule,
        \\pick = |slot| match slot {
        \\    Helmet
        \\    | Gloves =>
        \\    # The branch's first line.
        \\        1
        \\}
        \\
        \\count : List(U64) ->
        \\    # The result's first line.
        \\    U64
        \\count = |
        \\    # The arguments' first line.
        \\    items,
        \\|
        \\    # The body's first line.
        \\    items.len()
        \\
        \\zero = ||
        \\    # The body's, with no arguments.
        \\    0
        \\
    , "");
}

test "a comment that starts a type, a field or what's in a bracket is fine" {
    try testing.expectFindings(&rule,
        \\Point :
        \\    # The alias's first line.
        \\    { left : U64, top : U64 }
        \\
        \\Mark :=
        \\    # The nominal type's.
        \\    [Cross, Nought]
        \\
        \\Hidden ::
        \\    # The opaque type's.
        \\    [Hidden]
        \\
        \\origin = {
        \\    left:
        \\    # The field's.
        \\    0,
        \\    top: (
        \\        # The bracket's.
        \\        0
        \\    ),
        \\}
        \\
    , "");
}

test "the first line of a body without brackets is fine however it's laid out" {
    try testing.expectFindings(&rule,
        \\choose = |is_known, is_new|
        \\    if (is_known)
        \\    # The first branch's.
        \\        1
        \\    else if (is_new)
        \\    # The second's.
        \\        (2 + 3)
        \\    else
        \\    # The last one's.
        \\        3
        \\
        \\main! = || {
        \\    if (is_known)
        \\    # The only branch's.
        \\        run!()
        \\    while is_known
        \\        # The loop's.
        \\        run!()
        \\    for item in items
        \\        # The other loop's.
        \\        run!(item)
        \\    run_all! = |items| for item in items
        \\    # The loop's that's a value.
        \\        run!(item)
        \\}
        \\
        \\expect
        \\    # The test's.
        \\    one == 1
        \\
    , "");
}

test "a comment above or below the keyword of a branch, and in its condition, is found" {
    try testing.expectFindings(&rule,
        \\choose = |is_known|
        \\    if
        \\    # In the condition.
        \\        (is_known)
        \\            1
        \\    # Above the keyword.
        \\    else
        \\        2
        \\
        \\pick = |slot| match slot {
        \\    Left
        \\    # Above the guard.
        \\    if is_known => 1
        \\    _ => 2
        \\}
        \\
    ,
        \\3:2: a blank line goes above a comment, unless it starts a block
        \\6:2: a blank line goes above a comment, unless it starts a block
        \\12:2: a blank line goes above a comment, unless it starts a block
        \\
    );
}

test "a comment between the patterns of one branch is found" {
    const roc =
        \\pick = |slot| match slot {
        \\    Left
        \\    # Above the second.
        \\    | Right
        \\    |
        \\        # Below the `|`.
        \\        Both(
        \\            # The bracket's first line.
        \\            Left | Right,
        \\        ) => 1
        \\}
        \\
    ;
    try testing.expectFindings(&rule, roc,
        \\3:2: a blank line goes above a comment, unless it starts a block
        \\6:3: a blank line goes above a comment, unless it starts a block
        \\
    );
    try testing.expectEdited(&rule, roc,
        \\pick = |slot| match slot {
        \\    Left
        \\
        \\    # Above the second.
        \\    | Right
        \\    |
        \\
        \\        # Below the `|`.
        \\        Both(
        \\            # The bracket's first line.
        \\            Left | Right,
        \\        ) => 1
        \\}
        \\
    );
}

test "a comment between the lines of a text is found, whatever the text is in" {
    const roc =
        \\lines =
        \\    # The value's first line.
        \\    \\First line
        \\    # In a value.
        \\    \\Second line
        \\
        \\count = Str.count_utf8_bytes(
        \\    # The argument's first line.
        \\    \\First line
        \\    # In an argument.
        \\    \\Second line
        \\)
        \\
    ;
    try testing.expectFindings(&rule, roc,
        \\4:2: a blank line goes above a comment, unless it starts a block
        \\10:2: a blank line goes above a comment, unless it starts a block
        \\
    );
    try testing.expectEdited(&rule, roc,
        \\lines =
        \\    # The value's first line.
        \\    \\First line
        \\
        \\    # In a value.
        \\    \\Second line
        \\
        \\count = Str.count_utf8_bytes(
        \\    # The argument's first line.
        \\    \\First line
        \\
        \\    # In an argument.
        \\    \\Second line
        \\)
        \\
    );
}

test "a comment in a chain is found above each of its methods and operators" {
    const roc =
        \\total = join(
        \\    first,
        \\    second,
        \\)
        \\    # The first method.
        \\    .map(double)
        \\    # A later one.
        \\    .map(
        \\        half
        \\            # In an argument.
        \\            .then(double),
        \\    )
        \\
        \\is_known = first
        \\    # Above an operator.
        \\    or second
        \\    or
        \\    # Below one.
        \\    third
        \\
    ;
    try testing.expectFindings(&rule, roc,
        \\5:2: a blank line goes above a comment, unless it starts a block
        \\7:2: a blank line goes above a comment, unless it starts a block
        \\10:4: a blank line goes above a comment, unless it starts a block
        \\15:2: a blank line goes above a comment, unless it starts a block
        \\18:2: a blank line goes above a comment, unless it starts a block
        \\
    );
    try testing.expectEdited(&rule, roc,
        \\total = join(
        \\    first,
        \\    second,
        \\)
        \\
        \\    # The first method.
        \\    .map(double)
        \\
        \\    # A later one.
        \\    .map(
        \\        half
        \\
        \\            # In an argument.
        \\            .then(double),
        \\    )
        \\
        \\is_known = first
        \\
        \\    # Above an operator.
        \\    or second
        \\    or
        \\
        \\    # Below one.
        \\    third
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
