//! A function takes at most two arguments before its options record.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Rule = @import("../Rule.zig");
const expectFindings = @import("../testing.zig").expectFindings;
const Tree = @import("../Tree.zig");

pub const rule: Rule = .{
    .name = "argument-count",
    .summary = "A function takes at most two arguments before its options record",
    .explanation =
    \\A function takes at most two arguments, then a record of options, so that three or more values
    \\are each named where the function is called:
    \\
    \\    decide : Item, { profile : Profile, worn : List(Item), level : U64 } -> Verdict    # This
    \\    decide : Item, Profile, List(Item), U64 -> Verdict    # Not this
    \\
    \\Options are a closed record. One with `..` is a value that has at least those fields, so it
    \\counts as an argument. A last argument whose type is an alias, or comes from inside another
    \\module, could be a record, so it doesn't count.
    ,
    .origin = "A project's own choice, which Roc's documents don't ask for",
    .is_default = false,
    .check = check,
};

const most_arguments = 2;

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const ast = pass.source.ast;
    const tree = &pass.source.tree;
    var signatures = tree.signatures();
    while (signatures.next()) |signature| {
        if (signature.arguments.len <= most_arguments) continue;
        const last = signature.arguments[signature.arguments.len - 1];
        const options_count = @intFromBool(couldBeOptions(tree, last));
        const argument_count = signature.arguments.len - options_count;
        if (argument_count <= most_arguments) continue;
        try pass.report(
            ast.tokens.resolve(signature.name),
            try pass.arena.print(
                "`{s}` takes {d} arguments before any options, so all but two go in a record, last",
                .{ ast.resolve(signature.name), argument_count },
            ),
            .{},
        );
    }
}

/// Whether a type is a closed record, or a name that could stand for one.
fn couldBeOptions(tree: *const Tree, annotation: Ast.TypeAnno.Idx) bool {
    var named = tree.typeWithoutParentheses(annotation);
    if (named == .apply) {
        const parts = tree.ast.store.typeAnnoSlice(named.apply.args);
        named = tree.typeWithoutParentheses(parts[0]);
    }
    return switch (named) {
        .record => |record| record.ext == .closed,
        .ty => |name| name.qualifiers.span.len > 0 or
            couldBeAlias(tree, tree.ast.resolve(name.token)),
        else => false,
    };
}

/// Whether a type's name could be an alias of a record: one this file has, or a type from inside
/// another module. The module's own type never is, as Roc doesn't let it be an alias.
fn couldBeAlias(tree: *const Tree, name: []const u8) bool {
    var statements = tree.every(.statement);
    while (statements.next()) |statement| switch (statement.value) {
        .type_decl => |declaration| {
            if (declaration.kind != .alias) continue;
            const declared = tree.nameOf(statement.value) orelse continue;
            if (!std.mem.eql(u8, tree.ast.resolve(declared), name)) continue;
            switch (tree.typeWithoutParentheses(declaration.anno)) {
                .record => |record| if (record.ext == .closed) return true,
                .ty, .apply => return true,
                else => {},
            }
        },
        .import => |import| {
            const inside = import.target.nested_start_tok orelse
                (import.alias_tok orelse import.target.module_name_tok) + 1;
            for (inside..import.region.end) |token| {
                const imported = std.mem.trimStart(u8, tree.ast.resolve(@intCast(token)), ".");
                if (std.mem.eql(u8, imported, name)) return true;
            }
        },
        else => {},
    };
    return false;
}

test "more than two arguments before the options record are found" {
    try expectFindings(&rule,
        \\decide : Item, Profile, List(Item), U64 -> Verdict
        \\decide = |item, profile, worn, level| verdict
        \\
        \\bought : Item, { price : U64 }, Profile, Player -> Verdict
        \\
        \\is_far : Item, Profile, { left : U32, .. } -> Bool
        \\
        \\Module :: [].{
        \\    Inner :: [].{
        \\        ## Over some lines.
        \\        spread! :
        \\            Item,
        \\            Profile,
        \\            (U64, U64),
        \\            { left : U32 }
        \\                => {}
        \\    }
        \\}
        \\
    ,
        \\1:1: `decide` takes 4 arguments before any options, so all but two go in a record, last
        \\4:1: `bought` takes 4 arguments before any options, so all but two go in a record, last
        \\6:1: `is_far` takes 3 arguments before any options, so all but two go in a record, last
        \\11:3: `spread!` takes 3 arguments before any options, so all but two go in a record, last
        \\
    );
}

test "a last argument that a name shows isn't options counts" {
    try expectFindings(&rule,
        \\import Worn exposing [Slot]
        \\
        \\Choice : [Left, Right]
        \\Saved := { level : U64 }
        \\
        \\first : Item, Profile, U64 -> Verdict
        \\second : Item, Profile, List({ level : U64 }) -> Verdict
        \\third : Item, Profile, Choice -> Verdict
        \\fourth : Item, Profile, Saved -> Verdict
        \\fifth : Item, Profile, Worn -> Verdict
        \\sixth : Item, Profile, item -> Verdict
        \\
    ,
        \\6:1: `first` takes 3 arguments before any options, so all but two go in a record, last
        \\7:1: `second` takes 3 arguments before any options, so all but two go in a record, last
        \\8:1: `third` takes 3 arguments before any options, so all but two go in a record, last
        \\9:1: `fourth` takes 3 arguments before any options, so all but two go in a record, last
        \\10:1: `fifth` takes 3 arguments before any options, so all but two go in a record, last
        \\11:1: `sixth` takes 3 arguments before any options, so all but two go in a record, last
        \\
    );
}

test "two arguments and options, in parentheses or not, are fine" {
    try expectFindings(&rule,
        \\decide : Item, Profile, { worn : List(Item), level : U64 } -> Verdict
        \\decide = |item, profile, { worn, level }| verdict
        \\
        \\apply : List(item), (item -> Bool), ({ from : U64 }) -> List(item)
        \\apply = |items, keep, { from }| items
        \\
        \\none : () -> U64
        \\none = || 0
        \\
        \\fold : List(item), (item, item, item, item -> item) -> (item, item, item -> item)
        \\
        \\triple : (U64, U64, U64) -> { left : U64, right : U64, top : U64 }
        \\
        \\is_gold : { text : Str, left : U32, .. }, U32 -> Bool
        \\is_gold = |line, side| line.left > side
        \\
        \\Module :: [].{
        \\    ## A record that's the value.
        \\    show! : { lines : List(Str), seconds : U32 } => {}
        \\}
        \\
    , "");
}

test "a last argument whose name could stand for a record of options is fine" {
    try expectFindings(&rule,
        \\import Worn exposing [Slot]
        \\import Verdict.Settings
        \\
        \\Options(item) : { level : item }
        \\Same : Options(U64)
        \\
        \\first : Item, Profile, Options(U64) -> Verdict
        \\second : Item, Profile, Same -> Verdict
        \\third : Item, Profile, Worn.Options -> Verdict
        \\fourth : Item, Profile, Slot -> Verdict
        \\fifth : Item, Profile, Settings -> Verdict
        \\
    , "");
}
