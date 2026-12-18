//! What a module exposes, which is each member of its own type, has a `##` doc comment.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const expectFindings = @import("../testing.zig").expectFindings;

pub const rule: Rule = .{
    .name = "doc-comments",
    .summary = "Each member of the module's own type has a `##` comment directly above it",
    .explanation =
    \\Other modules see only what's in the block of the module's own type, the one named after the
    \\file, and `roc docs` shows the `##` comment above each. So each has one, above its
    \\annotation:
    \\
    \\    Bag :: {}.{
    \\        ## How many items fit.
    \\        capacity : U64                  # This
    \\        capacity = 60
    \\
    \\        # How many items fit.
    \\        capacity : U64                  # Not this
    \\        capacity = 60
    \\    }
    \\
    \\A method that the language or the builtins call, such as `is_eq` for `==`, needs none, as the
    \\langref says what it does. Nor does a function that the platform's host implements.
    ,
    .origin = "A project's own choice, which Roc's documents don't ask for",
    .is_default = false,
    .check = check,
};

/// Every name in the langref's static-dispatch.md, Well-Known Methods.
const well_known_methods: std.StaticStringMap(void) = .initComptime(.{
    .{"to_inspect"},           .{"is_eq"},                .{"to_hash"},
    .{"plus"},                 .{"minus"},                .{"times"},
    .{"div_by"},               .{"div_trunc_by"},         .{"rem_by"},
    .{"is_lt"},                .{"is_lte"},               .{"is_gt"},
    .{"is_gte"},               .{"range_exclusive_to"},   .{"range_inclusive_to"},
    .{"range_exclusive_from"}, .{"range_inclusive_from"}, .{"range_iter"},
    .{"range_len_if_known"},   .{"negate"},               .{"from_numeral"},
    .{"from_quote"},           .{"from_interpolation"},   .{"iter"},
    .{"next"},                 .{"parser_for"},           .{"encoder_for"},
    .{"map"},                  .{"map!"},
});

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const ast = pass.source.ast;
    const module_name = std.Io.Dir.path.stem(pass.source.path);
    for (ast.store.statementSlice(ast.store.getFile().statements)) |index| {
        const statement = ast.store.getStatement(index);
        if (statement != .type_decl) continue;
        const name = pass.source.tree.nameOf(statement) orelse continue;
        if (!std.mem.eql(u8, ast.resolve(name), module_name)) continue;
        const associated = statement.type_decl.associated orelse continue;
        try checkMembers(pass, ast.store.statementSlice(associated.statements));
    }
}

fn checkMembers(pass: *Rule.Pass, members: []const Ast.Statement.Idx) Allocator.Error!void {
    const source = pass.source;
    var previous: ?Ast.Statement = null;
    for (members) |index| {
        const member = source.ast.store.getStatement(index);
        defer previous = member;
        const token = source.tree.nameOf(member) orelse continue;
        const name = source.ast.resolve(token);
        if (previous) |above| {
            if (source.tree.isAnnotatedBy(member, above)) continue;
        }
        if (well_known_methods.has(name) or isHosted(source, members, member)) continue;
        if (hasDocComment(source, member)) continue;
        try pass.report(
            source.ast.tokens.resolve(token),
            try pass.arena.print(
                "`{s}` is what the module exposes, so a `##` comment goes directly above it",
                .{name},
            ),
            .{},
        );
    }
}

/// Whether a member is a function the platform's host implements: an annotation that no definition
/// in the block goes with.
fn isHosted(source: *const Source, members: []const Ast.Statement.Idx, member: Ast.Statement) bool {
    if (member != .type_anno) return false;
    const name = source.ast.resolve(member.type_anno.name);
    for (members) |index| {
        const other = source.ast.store.getStatement(index);
        if (other != .decl) continue;
        const defined = source.tree.nameOf(other) orelse continue;
        if (std.mem.eql(u8, source.ast.resolve(defined), name)) return false;
    }
    return true;
}

fn hasDocComment(source: *const Source, member: Ast.Statement) bool {
    const region = source.regionOf(member.to_tokenized_region());
    const comments = source.commentsBefore(region);
    if (comments.len == 0 or source.blankLinesBefore(region) > 0) return false;
    const last = comments[comments.len - 1];
    return last.is_doc and last.has_own_line;
}

test "a member without a `##` comment directly above it is found" {
    try expectFindings(&rule,
        \\Example :: {
        \\    ## A field.
        \\    level : U64,
        \\}.{
        \\    is_level : Str -> Bool
        \\    is_level = |text| text == "level"
        \\
        \\    # Not a doc comment.
        \\    Shape : { level : U64 }
        \\    unannotated = 8
        \\}
        \\
    ,
        \\5:2: `is_level` is what the module exposes, so a `##` comment goes directly above it
        \\9:2: `Shape` is what the module exposes, so a `##` comment goes directly above it
        \\10:2: `unannotated` is what the module exposes, so a `##` comment goes directly above it
        \\
    );
    try expectFindings(&rule,
        \\Example(a) := [Fine(a), Broken(Str)].{
        \\    is_fine : Example(a) -> Bool
        \\    is_fine = |example| example.is_ok()
        \\}
        \\
    ,
        \\2:2: `is_fine` is what the module exposes, so a `##` comment goes directly above it
        \\
    );
}

test "a `##` comment that isn't directly above the member is found" {
    try expectFindings(&rule,
        \\Example :: [].{
        \\    ## A blank line below.
        \\
        \\    first : U64
        \\    first = 1 ## After it
        \\    fourth : U64
        \\    fourth = 4
        \\
        \\    ### A title
        \\    second : U64
        \\
        \\    ## Above the value.
        \\    second = 2
        \\
        \\    ## Then another kind.
        \\    # Like this.
        \\    third : U64
        \\    third = 3
        \\    ## In the block, after the last.
        \\}
        \\
    ,
        \\4:2: `first` is what the module exposes, so a `##` comment goes directly above it
        \\6:2: `fourth` is what the module exposes, so a `##` comment goes directly above it
        \\10:2: `second` is what the module exposes, so a `##` comment goes directly above it
        \\17:2: `third` is what the module exposes, so a `##` comment goes directly above it
        \\
    );
}

test "a documented member, and a definition the module doesn't expose, are fine" {
    try expectFindings(&rule,
        \\## A module.
        \\Example :: [].{
        \\
        \\    ## Says so,
        \\    ## over two lines.
        \\    is_level : Str -> Bool
        \\    is_level = |text| {
        \\        inner : Str
        \\        inner = text
        \\        inner == "level"
        \\    }
        \\
        \\    ## A shape.
        \\    Shape : { level : U64 }
        \\
        \\    expect Example.is_level("level")
        \\}
        \\
        \\helper : Str
        \\helper = "helper"
        \\
        \\Saved := { level : U64 }.{
        \\    is_saved : Saved -> Bool
        \\    is_saved = |saved| saved.level > 0
        \\}
        \\
    , "");
}

test "a method the language calls itself needs no comment" {
    try expectFindings(&rule,
        \\Example :: { level : U64 }.{
        \\    is_eq : _
        \\    parser_for : encoding -> Str
        \\    parser_for = |encoding| "parsed"
        \\    iter : Example -> Iter(U64)
        \\    iter = |example| [example.level].iter()
        \\    map! : _
        \\}
        \\
    , "");
}

test "a hosted function needs no comment, but one beside it that Roc implements does" {
    try expectFindings(&rule,
        \\## The host's calls.
        \\Example := [].{
        \\    log! : Str => {}
        \\    log_all! : List(Str) => {}
        \\    log_all! = |lines| lines.for_each!(log!)
        \\}
        \\
    ,
        \\4:2: `log_all!` is what the module exposes, so a `##` comment goes directly above it
        \\
    );
}
