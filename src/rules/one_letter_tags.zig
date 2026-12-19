//! A tag in a tag union's type has a name longer than one letter.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Rule = @import("../Rule.zig");
const expectFindings = @import("../testing.zig").expectFindings;
const isOneLetter = @import("one_letter_names.zig").isOneLetter;

pub const rule: Rule = .{
    .name = "one-letter-tags",
    .summary = "A tag in a tag union's type says what it's for, so it's longer than one letter",
    .explanation =
    \\A tag is matched far from the type that has it, where one letter doesn't say what it is:
    \\
    \\    Slot : [Helmet, Gloves]    # This
    \\    Slot : [H, G]              # Not this
    \\
    \\A tag is found wherever a type is written with it, and not where a value or a pattern uses it.
    \\Leave this rule off if a tag has to be spelled as something outside the project has it.
    \\`one-letter-fields` finds fields, and `one-letter-names` every other name.
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const ast = pass.source.ast;
    var types = pass.source.tree.every(.type_annotation);
    while (types.next()) |written| {
        const tag_union = switch (written.value) {
            .tag_union => |tag_union| tag_union,
            else => continue,
        };
        for (ast.store.typeAnnoSlice(tag_union.tags)) |tag| {
            const token = nameOf(ast, tag) orelse continue;
            const name = ast.resolve(token);
            if (!isOneLetter(name)) continue;
            try pass.report(
                ast.tokens.resolve(token),
                try pass.arena.print(
                    "`{s}` is a one-letter tag, so name it for what it is",
                    .{name},
                ),
                .{},
            );
        }
    }
}

/// The name of a tag, which comes first in one that holds values, such as `Both(Str, Str)`.
fn nameOf(ast: *const Ast, tag: Ast.TypeAnno.Idx) ?Ast.Token.Idx {
    const name = switch (ast.store.getTypeAnno(tag)) {
        .apply => |apply| ast.store.getTypeAnno(ast.store.typeAnnoSlice(apply.args)[0]),
        else => |name| name,
    };
    return switch (name) {
        .ty => |named| named.token,
        else => null,
    };
}

test "a tag of one letter is found wherever a type is written with it" {
    try expectFindings(&rule,
        \\Side : [A, Left, B(U64), Both(Str, Str)]
        \\
        \\Mark := [X, Other([O])].{
        \\    turn : [X, ..], List([N]) -> { next : [C, ..others] }
        \\    turn = |_, _| {
        \\        turned : [D]
        \\        turned = D
        \\        { next: C }
        \\    }
        \\}
        \\
    ,
        \\1:9: `A` is a one-letter tag, so name it for what it is
        \\1:18: `B` is a one-letter tag, so name it for what it is
        \\3:10: `X` is a one-letter tag, so name it for what it is
        \\3:20: `O` is a one-letter tag, so name it for what it is
        \\4:10: `X` is a one-letter tag, so name it for what it is
        \\4:24: `N` is a one-letter tag, so name it for what it is
        \\4:41: `C` is a one-letter tag, so name it for what it is
        \\6:13: `D` is a one-letter tag, so name it for what it is
        \\
    );
}

test "a tag in a value or a pattern, a longer one, and other names aren't found" {
    try expectFindings(&rule,
        \\T(a) : { x : a, side : [Left(T), Right(List(T)), ..a] }
        \\
        \\turn : T(Str) -> T(Str)
        \\turn = |side| match side {
        \\    A => B(X)
        \\    B(_) | X => A
        \\}
        \\
    , "");
}
