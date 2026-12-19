//! A function takes at most two arguments before its options record.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Project = @import("../Project.zig");
const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const testing = @import("../testing.zig");
const expectFindings = testing.expectFindings;
const expectFindingsIn = testing.expectFindingsIn;
const Tree = @import("../Tree.zig");

const Import = @FieldType(Ast.Statement, "import");
const TypeDeclaration = @FieldType(Ast.Statement, "type_decl");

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
    \\Options are a closed record, or an alias of one, in the same file or in another module of the
    \\project. A record with `..` is a value that has at least those fields, so it counts as an
    \\argument, and so does any other type.
    \\
    \\A type that could be a closed record, as far as preen can see, doesn't count: an alias of
    \\another name, a type from a package, and one that isn't found.
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .check = check,
};

const most_arguments = 2;

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const ast = pass.source.ast;
    var signatures = pass.source.tree.signatures();
    while (signatures.next()) |signature| {
        if (signature.arguments.len <= most_arguments) continue;
        const last = signature.arguments[signature.arguments.len - 1];
        const options_count = @intFromBool(try couldBeOptions(pass, last));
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
fn couldBeOptions(pass: *Rule.Pass, annotation: Ast.TypeAnno.Idx) Allocator.Error!bool {
    const tree = &pass.source.tree;
    const store = &tree.ast.store;
    var named = tree.typeWithoutParentheses(annotation);
    if (named == .apply) {
        named = tree.typeWithoutParentheses(store.typeAnnoSlice(named.apply.args)[0]);
    }
    switch (named) {
        .record => |record| return record.ext == .closed,
        .ty => |name| {
            var names: std.ArrayList([]const u8) = .empty;
            for (store.tokenSlice(name.qualifiers)) |qualifier| {
                try names.append(pass.arena, nameAt(tree.ast, qualifier));
            }
            try names.append(pass.arena, nameAt(tree.ast, name.token));
            return couldBeAlias(pass, names.items);
        },
        else => return false,
    }
}

/// Whether a type's name, in its parts between dots, could be an alias of a record. One without
/// dots that's neither declared nor imported here is `Builtin`'s, which has no such alias.
fn couldBeAlias(pass: *Rule.Pass, names: []const []const u8) Allocator.Error!bool {
    const tree = &pass.source.tree;
    const has_dots = names.len > 1;
    var is_found = false;
    var statements = tree.every(.statement);
    while (statements.next()) |statement| switch (statement.value) {
        .type_decl => |declaration| {
            const declared = tree.nameOf(statement.value) orelse continue;
            if (!std.mem.eql(u8, tree.ast.resolve(declared), names[0])) continue;
            is_found = true;
            const named = declarationInside(pass.source, declaration, names[1..]) orelse
                return true;
            if (standsForOptions(tree, named)) return true;
        },
        .import => |import| {
            const path = try importedPath(pass, import, names) orelse continue;
            is_found = true;

            // The module's own type never is, as Roc doesn't let it be an alias.
            if (path.len == 0) continue;
            const module = try pass.module(import.target) orelse return true;
            const module_name = tree.ast.resolve(import.target.module_name_tok);
            const declaration = declarationIn(module, module_name, path) orelse return true;
            if (standsForOptions(&module.tree, declaration)) return true;
        },
        else => {},
    };
    return has_dots and !is_found;
}

/// Whether a type is an alias of a closed record, or of a name that could be one.
fn standsForOptions(tree: *const Tree, declaration: TypeDeclaration) bool {
    if (declaration.kind != .alias) return false;
    return switch (tree.typeWithoutParentheses(declaration.anno)) {
        .record => |record| record.ext == .closed,
        .ty, .apply => true,
        else => false,
    };
}

/// Where a type named here is inside the module that `import` names: the types to go through, from
/// the module's own, which isn't one of them. Null when the name isn't from this import.
fn importedPath(
    pass: *Rule.Pass,
    import: Import,
    names: []const []const u8,
) Allocator.Error!?[]const []const u8 {
    const ast = pass.source.ast;
    const target = import.target;
    var path: std.ArrayList([]const u8) = .empty;
    if (target.nested_start_tok) |start| {
        for (start..start + target.nested_len) |token| {
            try path.append(pass.arena, nameAt(ast, @intCast(token)));
        }
    }
    const imported = nameAt(ast, import.alias_tok orelse target.lastToken());
    if (!std.mem.eql(u8, imported, names[0])) {
        const exposed = exposedAs(ast, import, names[0]) orelse return null;
        try path.append(pass.arena, exposed);
    }
    try path.appendSlice(pass.arena, names[1..]);
    return path.items;
}

/// The name in its module of a type that `import` brings in as `name`.
fn exposedAs(ast: *const Ast, import: Import, name: []const u8) ?[]const u8 {
    for (ast.store.exposedItemSlice(import.exposes)) |index| {
        const exposed, const brought_in = switch (ast.store.getExposedItem(index)) {
            .upper_ident => |item| .{ item.ident, item.as orelse item.ident },
            .upper_ident_star => |item| .{ item.ident, item.ident },
            .lower_ident, .malformed => continue,
        };
        if (std.mem.eql(u8, nameAt(ast, brought_in), name)) return nameAt(ast, exposed);
    }
    return null;
}

/// The type that `path` leads to through the blocks of types, from the one named after the module.
/// Roc lets no other type out of a module.
fn declarationIn(
    module: *const Source,
    module_name: []const u8,
    path: []const []const u8,
) ?TypeDeclaration {
    const statements = module.ast.store.getFile().statements;
    const outermost = declarationNamed(module, statements, module_name) orelse return null;
    return declarationInside(module, outermost, path);
}

/// The type that `path` leads to from `outermost`, through the blocks of types.
fn declarationInside(
    source: *const Source,
    outermost: TypeDeclaration,
    path: []const []const u8,
) ?TypeDeclaration {
    var declaration = outermost;
    for (path) |name| {
        const associated = declaration.associated orelse return null;
        declaration = declarationNamed(source, associated.statements, name) orelse return null;
    }
    return declaration;
}

fn declarationNamed(
    source: *const Source,
    statements: Ast.Statement.Span,
    name: []const u8,
) ?TypeDeclaration {
    const store = &source.ast.store;
    for (store.statementSlice(statements)) |index| switch (store.getStatement(index)) {
        .type_decl => |declaration| {
            const declared = source.tree.nameOf(.{ .type_decl = declaration }) orelse continue;
            if (std.mem.eql(u8, source.ast.resolve(declared), name)) return declaration;
        },
        else => {},
    };
    return null;
}

/// A name without the dot before it, which the tokens of a path have.
fn nameAt(ast: *const Ast, token: Ast.Token.Idx) []const u8 {
    return std.mem.trimStart(u8, ast.resolve(token), ".");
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

const other_modules = [_]Project.Files.File{
    .{ .path = "Worn.roc", .text =
    \\Worn := { level : U64 }.{
    \\    Slot : [Shelf, Window]
    \\    Class := { level : U64 }
    \\    Options : { level : U64 }
    \\    Wrapped(item) : ({ level : item })
    \\    Same : Options
    \\    Open(others) : { level : U64, ..others }
    \\
    \\    Inner :: [].{
    \\        Kind : [Left, Right]
    \\        Options : [On, Off]
    \\    }
    \\}
    \\
    \\Outside : [Left, Right]
    \\
    },
    .{ .path = "shop/Verdict.roc", .text =
    \\Verdict :: [].{
    \\    Settings : { level : U64 }
    \\    Answer : (Bool, Bool)
    \\}
    \\
    },
    .{ .path = "Broken.roc", .text = "Broken :: [].{\n    Kind : [Left, Right]\n" },
};

test "a last argument that another module shows isn't options counts" {
    try expectFindingsIn(&rule, .{
        .others = &other_modules,
        .roc =
        \\import Worn exposing [Slot.*, Class as Rank, Inner]
        \\import Worn.Inner as Within exposing [Options]
        \\import shop/Verdict.Answer
        \\
        \\first : Item, Profile, Worn.Slot -> Verdict
        \\second : Item, Profile, (Worn.Class) -> Verdict
        \\third : Item, Profile, Worn.Inner.Kind -> Verdict
        \\fourth : Item, Profile, Slot -> Verdict
        \\fifth : Item, Profile, Rank -> Verdict
        \\sixth : Item, Profile, Inner.Kind -> Verdict
        \\seventh : Item, Profile, Within.Kind -> Verdict
        \\eighth : Item, Profile, Within -> Verdict
        \\ninth : Item, Profile, Options -> Verdict
        \\tenth : Item, Profile, Answer -> Verdict
        \\last : Item, Profile, Worn.Open({ name : Str }) -> Verdict
        \\
        ,
    },
        \\5:1: `first` takes 3 arguments before any options, so all but two go in a record, last
        \\6:1: `second` takes 3 arguments before any options, so all but two go in a record, last
        \\7:1: `third` takes 3 arguments before any options, so all but two go in a record, last
        \\8:1: `fourth` takes 3 arguments before any options, so all but two go in a record, last
        \\9:1: `fifth` takes 3 arguments before any options, so all but two go in a record, last
        \\10:1: `sixth` takes 3 arguments before any options, so all but two go in a record, last
        \\11:1: `seventh` takes 3 arguments before any options, so all but two go in a record, last
        \\12:1: `eighth` takes 3 arguments before any options, so all but two go in a record, last
        \\13:1: `ninth` takes 3 arguments before any options, so all but two go in a record, last
        \\14:1: `tenth` takes 3 arguments before any options, so all but two go in a record, last
        \\15:1: `last` takes 3 arguments before any options, so all but two go in a record, last
        \\
    );
}

test "a last argument that another module shows could be options is fine" {
    try expectFindingsIn(&rule, .{
        .others = &other_modules,
        .roc =
        \\import Worn exposing [Wrapped, Options as Choices]
        \\import shop/Verdict.Settings
        \\
        \\first : Item, Profile, Worn.Options -> Verdict
        \\second : Item, Profile, Wrapped(U64) -> Verdict
        \\third : Item, Profile, Worn.Same -> Verdict
        \\fourth : Item, Profile, Settings -> Verdict
        \\fifth : Item, Profile, Choices -> Verdict
        \\
        \\## Three before the options.
        \\sixth : Item, Profile, Worn.Slot, Worn.Options -> Verdict
        \\
        ,
    },
        \\11:1: `sixth` takes 3 arguments before any options, so all but two go in a record, last
        \\
    );
}

test "a last argument whose type isn't found could be options" {
    try expectFindingsIn(&rule, .{
        .others = &other_modules,
        .roc =
        \\import Worn exposing [Missing]
        \\import Gone exposing [Slot]
        \\import Broken exposing [Kind.*]
        \\import json.Worn as Json
        \\
        \\first : Item, Profile, Worn.Outside -> Verdict
        \\second : Item, Profile, Worn.Slot.Kind -> Verdict
        \\third : Item, Profile, Missing -> Verdict
        \\fourth : Item, Profile, Slot -> Verdict
        \\fifth : Item, Profile, Broken.Kind -> Verdict
        \\sixth : Item, Profile, Json.Slot -> Verdict
        \\seventh : Item, Profile, Str.Problem -> Verdict
        \\eighth : Item, Profile, Kind -> Verdict
        \\
        ,
    }, "");
}

test "a last argument with a name that this file also declares could be options" {
    try expectFindingsIn(&rule, .{
        .others = &other_modules,
        .roc =
        \\import Worn exposing [Slot]
        \\
        \\Module :: [].{
        \\    Slot : { level : U64 }
        \\
        \\    Worn :: [].{
        \\        Class : { level : U64 }
        \\    }
        \\
        \\    first : Item, Profile, Slot -> Verdict
        \\    second : Item, Profile, Worn.Class -> Verdict
        \\}
        \\
        ,
    }, "");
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

test "a type named with the file's own module is the one its bare name is" {
    try expectFindings(&rule,
        \\Example :: [].{
        \\    Side : [Left, Right]
        \\    Options : { level : U64 }
        \\
        \\    Inner :: [].{
        \\        Kind := { level : U64 }
        \\        Options : { level : U64 }
        \\
        \\        deep : Item, Profile, Example.Side -> Verdict
        \\        deep_options : Item, Profile, Example.Options -> Verdict
        \\    }
        \\
        \\    side : Item, Profile, Example.Side -> Verdict
        \\    kind : Item, Profile, Inner.Kind -> Verdict
        \\    options : Item, Profile, Example.Options -> Verdict
        \\}
        \\
        \\below : Item, Profile, Example.Side -> Verdict
        \\
        \\inner : Item, Profile, Example.Inner.Kind -> Verdict
        \\
        \\below_options : Item, Profile, Example.Options -> Verdict
        \\
        \\inner_options : Item, Profile, Example.Inner.Options -> Verdict
        \\
        \\missing : Item, Profile, Example.Inner.Side -> Verdict
        \\
        \\too_deep : Item, Profile, Example.Side.Kind -> Verdict
        \\
    ,
        \\9:3: `deep` takes 3 arguments before any options, so all but two go in a record, last
        \\13:2: `side` takes 3 arguments before any options, so all but two go in a record, last
        \\14:2: `kind` takes 3 arguments before any options, so all but two go in a record, last
        \\18:1: `below` takes 3 arguments before any options, so all but two go in a record, last
        \\20:1: `inner` takes 3 arguments before any options, so all but two go in a record, last
        \\
    );
}
