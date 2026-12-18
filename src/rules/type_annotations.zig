//! A definition at the top level or in a type's block has its type annotation directly above it.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Rule = @import("../Rule.zig");
const expectFindings = @import("../testing.zig").expectFindings;

pub const rule: Rule = .{
    .name = "type-annotations",
    .summary = "A definition at the top level or in a type's block has a type annotation",
    .explanation =
    \\Roc infers every type, but one that's written down says what a definition is for, and keeps
    \\a mistake in it from showing up somewhere else. So each definition at the top level or in a
    \\type's block has its annotation directly above it:
    \\
    \\    is_empty : Bag -> Bool             # This
    \\    is_empty = |bag| bag.len() == 0
    \\
    \\    is_empty = |bag| bag.len() == 0    # Not this
    \\
    \\A definition in a function or an `expect` needs none, and neither does one that takes a
    \\value apart, as in `(left, right) = halves`, or whose name starts with `_`.
    ,
    .origin = "A project's own choice, which Roc's documents don't ask for",
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const ast = pass.source.ast;
    try checkDefinitions(pass, ast.store.getFile().statements);
    var statements = pass.source.tree.every(.statement);
    while (statements.next()) |statement| switch (statement.value) {
        .type_decl => |declaration| if (declaration.associated) |associated| {
            try checkDefinitions(pass, associated.statements);
        },
        else => {},
    };
}

fn checkDefinitions(pass: *Rule.Pass, statements: Ast.Statement.Span) Allocator.Error!void {
    const ast = pass.source.ast;
    var previous: ?Ast.Statement = null;
    for (ast.store.statementSlice(statements)) |index| {
        const statement = ast.store.getStatement(index);
        defer previous = statement;
        if (statement != .decl) continue;
        const token = pass.source.tree.nameOf(statement) orelse continue;
        const name = ast.resolve(token);
        if (name[0] == '_') continue;
        if (previous) |above| {
            if (pass.source.tree.isAnnotatedBy(statement, above)) continue;
        }
        try pass.report(
            ast.tokens.resolve(token),
            try pass.arena.print(
                "`{s}` has no type annotation, which goes directly above it as `{s} : …`",
                .{ name, name },
            ),
            .{},
        );
    }
}

test "a definition without an annotation directly above it is found" {
    try expectFindings(&rule,
        \\Module :: [].{
        \\    ## Says so.
        \\    is_level = |text| text == "level"
        \\}
        \\
        \\helper : Str
        \\other = "other"
        \\main! = |_| {}
        \\
    ,
        \\3:2: `is_level` has no type annotation, which goes directly above it as `is_level : …`
        \\7:1: `other` has no type annotation, which goes directly above it as `other : …`
        \\8:1: `main!` has no type annotation, which goes directly above it as `main! : …`
        \\
    );
}

test "an annotation further up, and a definition in a nested type, are found" {
    try expectFindings(&rule,
        \\first : U64
        \\
        \\second : U64
        \\second = 2
        \\first = 1
        \\
        \\Module :: [].{
        \\    Inner :: [].{
        \\        third = 3
        \\    }
        \\
        \\    fourth : U64
        \\    fourth = 4
        \\}
        \\fourth = 4
        \\
    ,
        \\5:1: `first` has no type annotation, which goes directly above it as `first : …`
        \\9:3: `third` has no type annotation, which goes directly above it as `third : …`
        \\15:1: `fourth` has no type annotation, which goes directly above it as `fourth : …`
        \\
    );
}

test "an annotated definition, and one in a function or an `expect`, are fine" {
    try expectFindings(&rule,
        \\Module :: [].{
        \\    ## Says so.
        \\    is_level : Str -> Bool
        \\    is_level = |text| {
        \\        inner = text
        \\        inner == "level"
        \\    }
        \\}
        \\
        \\Shape : {
        \\    level : U64,
        \\}
        \\
        \\multiline : { level : U64 }
        \\    -> Bool
        \\multiline = |shape| shape.level > 0
        \\
        \\spaced : Str
        \\
        \\# Not the type's business.
        \\spaced = "other = 1"
        \\
        \\expect {
        \\    level = "level"
        \\    Module.is_level(level)
        \\}
        \\
    , "");
}

test "what has no one name to annotate, or an unused one, is fine" {
    try expectFindings(&rule,
        \\(left, right) = (1, 2)
        \\{ level } = { level: 8 }
        \\_ = left
        \\_unused = right
        \\
    , "");
}
