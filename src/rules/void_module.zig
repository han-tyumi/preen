//! A type that only holds functions is opaque: `Name :: [].{`, not `Name := [].{`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Rule = @import("../Rule.zig");
const expectFindings = @import("../testing.zig").expectFindings;

pub const rule: Rule = .{
    .name = "void-module",
    .summary = "A type with nothing behind it that only holds functions is `::`, not `:=`",
    .explanation =
    \\A module that is only a collection of functions exposes a type with no data in it. Make
    \\that type opaque, so no other module can treat it as a value:
    \\
    \\    Util :: [].{    # This
    \\    Util := [].{    # Not this
    \\
    \\A type that declares hosted functions, which have a type and no implementation, keeps
    \\`:=`, as the langref writes it.
    ,
    .origin = "Roc's langref, modules.md, \"Void\" modules and Hosted type modules",
    .is_default = true,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const ast = pass.source.ast;
    const file = ast.store.getFile();
    for (ast.store.statementSlice(file.statements)) |statement_index| {
        const declaration = switch (ast.store.getStatement(statement_index)) {
            .type_decl => |type_declaration| type_declaration,
            else => continue,
        };
        const associated = declaration.associated orelse continue;
        if (declaration.kind != .nominal or declaresHostedFunction(ast, associated)) continue;
        const backing = switch (ast.store.getTypeAnno(declaration.anno)) {
            .tag_union => |tag_union| tag_union,
            else => continue,
        };
        if (backing.tags.span.len > 0 or backing.ext != .closed) continue;

        const header = ast.store.getTypeHeader(declaration.header) catch continue;
        const name = ast.resolve(header.name);
        const operator = for (header.region.end..backing.region.start + 1) |token| {
            if (std.mem.eql(u8, ast.resolve(@intCast(token)), ":=")) break token;
        } else continue;
        try pass.report(
            ast.tokens.resolve(operator),
            try pass.arena.print(
                "`{s}` only holds functions, so it's `{s} :: [].{{`",
                .{ name, name },
            ),
            .{ .edits = &.{.{ .region = ast.tokens.resolve(operator), .replacement = "::" }} },
        );
    }
}

/// Whether a type's block has a function the platform's host implements: one with a type
/// annotation and no implementation.
fn declaresHostedFunction(ast: *const Ast, associated: Ast.Associated) bool {
    const statements = ast.store.statementSlice(associated.statements);
    for (statements) |statement_index| {
        const annotated = switch (ast.store.getStatement(statement_index)) {
            .type_anno => |annotation| ast.resolve(annotation.name),
            else => continue,
        };
        const is_implemented = for (statements) |other_index| {
            const definition = switch (ast.store.getStatement(other_index)) {
                .decl => |definition| definition,
                else => continue,
            };
            const defined = switch (ast.store.getPattern(definition.pattern)) {
                .ident => |identifier| ast.resolve(identifier.ident_tok),
                else => continue,
            };
            if (std.mem.eql(u8, defined, annotated)) break true;
        } else false;
        if (!is_implemented) return true;
    }
    return false;
}

test "a nominal type with nothing behind it and a block is found" {
    try expectFindings(&rule,
        \\Util := [].{
        \\    double : U64 -> U64
        \\    double = |number| number * 2
        \\}
        \\
    ,
        \\1:6: `Util` only holds functions, so it's `Util :: [].{`
        \\
    );
}

test "an opaque void module, a type with tags and a type without a block are fine" {
    try expectFindings(&rule,
        \\Util :: [].{
        \\    double : U64 -> U64
        \\    double = |number| number * 2
        \\}
        \\
        \\Slot := [Helmet, Gloves].{
        \\    is_helmet : Slot -> Bool
        \\    is_helmet = |slot| slot == Helmet
        \\}
        \\
        \\Never := []
        \\
    , "");
}

test "a type that declares a hosted function keeps `:=`" {
    try expectFindings(&rule,
        \\Stdout := [].{
        \\    line! : Str => {}
        \\}
        \\
    , "");
}
