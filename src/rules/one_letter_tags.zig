//! A tag has a name longer than one letter, in a tag union's type and where a value is built.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Rule = @import("../Rule.zig");
const testing = @import("../testing.zig");
const expectFindings = testing.expectFindings;
const Tree = @import("../Tree.zig");
const isOneLetter = @import("one_letter_names.zig").isOneLetter;

pub const rule: Rule = .{
    .name = "one-letter-tags",
    .summary = "A tag says what it's for, so it's longer than one letter",
    .explanation =
    \\A tag is matched far from where it's built, where one letter doesn't say what it is:
    \\
    \\    Slot : [Helmet, Gloves]    # This
    \\    Slot : [H, G]              # Not this
    \\
    \\A tag is found wherever a type is written with it or a value is built with it, as `A` is in
    \\`A(1)`. It isn't found where a pattern has it.
    \\Where a type in the same file has the name too, only the type is found: rename it there, and
    \\the compiler points at each value.
    \\`one-letter-fields` finds fields, and `one-letter-names` every other name.
    \\
    \\`allow` in `preen.roc` is for a tag that something outside the project spells, such as its
    \\platform. A name in it isn't found anywhere:
    \\
    \\    preen = {
    \\        allow: [{ rule: "one-letter-tags", names: ["A", "B"] }],
    \\    }
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .could_find = isOneLetterTag,
    .check = check,
};

fn isOneLetterTag(name: []const u8) bool {
    return isOneLetter(name) and std.ascii.isUpper(name[0]);
}

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const ast = pass.source.ast;
    var names_in_types: std.StringHashMapUnmanaged(void) = .empty;
    var types = pass.source.tree.every(.type_annotation);
    while (types.next()) |written| {
        const tag_union = switch (written.value) {
            .tag_union => |tag_union| tag_union,
            else => continue,
        };
        for (ast.store.typeAnnoSlice(tag_union.tags)) |index| {
            const tag = nameOf(ast, index) orelse continue;
            const name = nameToFind(pass, tag) orelse continue;
            try names_in_types.put(pass.arena, name, {});
            try report(pass, tag, name);
        }
    }
    const tree = &pass.source.tree;
    var values = tree.every(.expression);
    while (values.next()) |written| {
        const tag = switch (written.value) {
            .tag => |tag| tag.token,
            else => continue,
        };
        if (namesType(tree, written.node)) continue;
        const name = nameToFind(pass, tag) orelse continue;
        if (!names_in_types.contains(name)) try report(pass, tag, name);
    }
}

/// The name of a tag, if it's one to find.
fn nameToFind(pass: *const Rule.Pass, tag: Ast.Token.Idx) ?[]const u8 {
    // The token of a tag after its type's name, as in `Side.Left`, has the dot too.
    const name = std.mem.trimStart(u8, pass.source.ast.resolve(tag), ".");
    return if (isOneLetterTag(name) and !pass.allows(name)) name else null;
}

fn report(pass: *Rule.Pass, tag: Ast.Token.Idx, name: []const u8) Allocator.Error!void {
    const end = pass.source.ast.tokens.resolve(tag).end.offset;
    try pass.report(
        .from_raw_offsets(end - @as(u32, @intCast(name.len)), end),
        try pass.arena.print("`{s}` is a one-letter tag, so name it for what it is", .{name}),
        .{},
    );
}

/// Whether what's written as a tag is the name of a type, such as the one `Type.{ }` builds.
fn namesType(tree: *const Tree, node: Tree.Node) bool {
    const parent = tree.parentOf(node) orelse return false;
    const outer = switch (parent.syntax) {
        .expression => |outer| outer,
        .statement, .pattern, .type_annotation => return false,
    };
    return switch (tree.ast.store.getExpr(outer)) {
        inline .nominal_record, .nominal_apply, .record_builder => |built| {
            return built.mapper == node.syntax.expression;
        },
        else => false,
    };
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
        \\        turned = Left
        \\        { next: turned }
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

test "a tag of one letter is found wherever a value is built with it" {
    try expectFindings(&rule,
        \\turn = |side| match side {
        \\    Left => A
        \\    Right if side == B => Both(C(1), [D])
        \\    _ => sides.map(E).first() ?? Side.F
        \\}
        \\
        \\moved = T.{ side: G }
        \\
        \\packed = T.(H)
        \\
        \\both = { left: I, right: first }.T
        \\
    ,
        \\2:10: `A` is a one-letter tag, so name it for what it is
        \\3:19: `B` is a one-letter tag, so name it for what it is
        \\3:29: `C` is a one-letter tag, so name it for what it is
        \\3:36: `D` is a one-letter tag, so name it for what it is
        \\4:17: `E` is a one-letter tag, so name it for what it is
        \\4:36: `F` is a one-letter tag, so name it for what it is
        \\7:19: `G` is a one-letter tag, so name it for what it is
        \\9:13: `H` is a one-letter tag, so name it for what it is
        \\11:16: `I` is a one-letter tag, so name it for what it is
        \\
    );
}

test "a tag of one letter that a type in the file has is only found there" {
    try expectFindings(&rule,
        \\sides = [A, B(1), Side.A]
        \\
        \\Side : [A, Both({ c : C })]
        \\
        \\turned = [Side.A, B(2), C]
        \\
    ,
        \\1:13: `B` is a one-letter tag, so name it for what it is
        \\3:9: `A` is a one-letter tag, so name it for what it is
        \\5:19: `B` is a one-letter tag, so name it for what it is
        \\5:25: `C` is a one-letter tag, so name it for what it is
        \\
    );
}

test "a tag that the project lets through isn't found, and any other is" {
    try testing.expectFindingsIn(&rule, .{
        .roc =
        \\Side : [A, B(U64), C]
        \\
        \\sides = [A, B(1), D]
        \\
        ,
        .allowed_names = &.{ "A", "B" },
    },
        \\1:20: `C` is a one-letter tag, so name it for what it is
        \\3:19: `D` is a one-letter tag, so name it for what it is
        \\
    );
}

test "a tag in a pattern, a longer one, and other names aren't found" {
    try expectFindings(&rule,
        \\T(a) : { x : a, side : [Left(T), Right(List(T)), ..a] }
        \\
        \\turn : T(Str) -> T(Str)
        \\turn = |side| match side {
        \\    A => T.made(Left)
        \\    B(X) | X => T.{ x: Right }
        \\}
        \\
    , "");
}
