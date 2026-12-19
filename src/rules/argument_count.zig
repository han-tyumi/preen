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
    \\Options are a closed record, or a name that stands for one. preen follows an alias to its end,
    \\in the same file and through the other modules of the project, and judges the type it finds
    \\there. A record with `..` is a value that has at least those fields, so it counts as an
    \\argument, and so does any other type.
    \\
    \\A type that could be a closed record, as far as preen can see, doesn't count: one inside a
    \\package's module, such as `Json.Options`, one that isn't found, a type of the app's that a
    \\platform's header names, and an alias that ends at a type variable or at a record with one,
    \\such as `More(others) : { level : U64, ..others }`. Nor does a name that leads through more
    \\than 32 aliases.
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .check = check,
};

const most_arguments = 2;

/// How many aliases are followed from one name, so that a loop of them comes to an end.
const most_aliases = 32;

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
    const name = switch (pass.source.tree.typeWithoutParentheses(annotation)) {
        .record => |record| return record.ext == .closed,
        .ty, .apply => try Name.init(pass.arena, pass.source, annotation),
        else => return false,
    };
    if (isRequired(name)) return true;
    var aliased: std.ArrayList(Type) = .empty;
    try aliased.appendSlice(pass.arena, try aliasedBy(pass, name) orelse return true);
    var followed: usize = 0;
    while (aliased.pop()) |next| : (followed += 1) {
        if (followed == most_aliases) return true;
        switch (next.source.tree.typeWithoutParentheses(next.annotation)) {
            .ty, .apply => {
                const further: Name = try .init(pass.arena, next.source, next.annotation);
                if (isRequired(further)) return true;
                const types = try aliasedBy(pass, further) orelse return true;
                try aliased.appendSlice(pass.arena, types);
            },
            .tag_union, .tuple, .@"fn" => {},

            // Only a type variable leaves an alias's record open, and using the alias fills it in,
            // which can close the record.
            .record, .ty_var => return true,
            .underscore, .underscore_type_var, .malformed => return true,
            .parens => unreachable,
        }
    }
    return false;
}

/// A type, and the file it's written in.
const Type = struct { source: *const Source, annotation: Ast.TypeAnno.Idx };

/// A type's name, in its parts between dots, and the file it's written in.
const Name = struct {
    source: *const Source,
    parts: []const []const u8,

    /// Asserts that the type is a name, with or without arguments.
    fn init(
        arena: Allocator,
        source: *const Source,
        annotation: Ast.TypeAnno.Idx,
    ) Allocator.Error!Name {
        const store = &source.ast.store;
        const tree = &source.tree;
        const named = switch (tree.typeWithoutParentheses(annotation)) {
            .apply => |applied| tree.typeWithoutParentheses(store.typeAnnoSlice(applied.args)[0]),
            else => |named| named,
        };
        var parts: std.ArrayList([]const u8) = .empty;
        for (store.tokenSlice(named.ty.qualifiers)) |qualifier| {
            try parts.append(arena, nameAt(source.ast, qualifier));
        }
        try parts.append(arena, nameAt(source.ast, named.ty.token));
        return .{ .source = source, .parts = parts.items };
    }
};

/// What a name stands for, for each alias it could be the name of. Null when preen can't read what
/// it names. One without dots that's neither declared nor imported in its file is `Builtin`'s,
/// which has no alias of a record.
fn aliasedBy(pass: *Rule.Pass, name: Name) Allocator.Error!?[]const Type {
    const source = name.source;
    var aliased: std.ArrayList(Type) = .empty;
    var is_found = false;
    var statements = source.tree.every(.statement);
    while (statements.next()) |statement| {
        const module, const declaration = switch (statement.value) {
            .type_decl => |outer| declared: {
                const declared = source.tree.nameOf(statement.value) orelse continue;
                if (!std.mem.eql(u8, source.ast.resolve(declared), name.parts[0])) continue;
                is_found = true;
                break :declared .{
                    source,
                    declarationInside(source, outer, name.parts[1..]) orelse return null,
                };
            },
            .import => |import| imported: {
                const path = try importedPath(pass.arena, import, name) orelse continue;
                is_found = true;

                // The module's own type never is an alias, as Roc doesn't let it be one.
                if (path.len == 0) continue;
                const module = try pass.module(source, import.target) orelse return null;
                const module_name = source.ast.resolve(import.target.module_name_tok);
                break :imported .{
                    module,
                    declarationIn(module, module_name, path) orelse return null,
                };
            },
            else => continue,
        };
        if (declaration.kind != .alias) continue;
        try aliased.append(pass.arena, .{ .source = module, .annotation = declaration.anno });
    }
    const has_dots = name.parts.len > 1;
    return if (has_dots and !is_found) null else aliased.items;
}

/// Whether a name is what a platform calls a type of the app's, as `[Model : model]` in its
/// `requires` does. Each app has its own, which can be a record.
fn isRequired(name: Name) bool {
    const ast = name.source.ast;
    const store = &ast.store;
    const platform = switch (store.getHeader(store.getFile().header)) {
        .platform => |platform| platform,
        else => return false,
    };
    for (store.requiresEntrySlice(platform.requires_entries)) |entry| {
        for (store.forClauseTypeAliasSlice(store.getRequiresEntry(entry).type_aliases)) |index| {
            const required = ast.resolve(store.getForClauseTypeAlias(index).alias_name);
            if (std.mem.eql(u8, required, name.parts[0])) return true;
        }
    }
    return false;
}

/// Where a type named here is inside the module that `import` names: the types to go through, from
/// the module's own, which isn't one of them. Null when the name isn't from this import.
fn importedPath(
    arena: Allocator,
    import: Import,
    name: Name,
) Allocator.Error!?[]const []const u8 {
    const ast = name.source.ast;
    const target = import.target;
    var path: std.ArrayList([]const u8) = .empty;
    if (target.nested_start_tok) |start| {
        for (start..start + target.nested_len) |token| {
            try path.append(arena, nameAt(ast, @intCast(token)));
        }
    }
    const imported = nameAt(ast, import.alias_tok orelse target.lastToken());
    if (!std.mem.eql(u8, imported, name.parts[0])) {
        const exposed = exposedAs(ast, import, name.parts[0]) orelse return null;
        try path.append(arena, exposed);
    }
    try path.appendSlice(arena, name.parts[1..]);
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
        \\opened : Item, Profile, Worn.Open({ name : Str }) -> Verdict
        \\
        \\## Three before the options.
        \\sixth : Item, Profile, Worn.Slot, Worn.Options -> Verdict
        \\
        ,
    },
        \\12:1: `sixth` takes 3 arguments before any options, so all but two go in a record, last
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

test "an alias that ends at what isn't a record counts" {
    try expectFindings(&rule,
        \\import Worn
        \\
        \\Number : U64
        \\
        \\Same : (Number)
        \\
        \\Sides : List([Left, Right])
        \\
        \\Pair : (U64, U64)
        \\
        \\Keep : U64 -> Bool
        \\
        \\Side : [Left, Right]
        \\
        \\Open(others) : [Left, Right, ..others]
        \\
        \\Nominal := { level : U64 }
        \\
        \\Opaque :: { level : U64 }
        \\
        \\Saved : Nominal
        \\
        \\Hidden : Opaque
        \\
        \\Clothes : Worn
        \\
        \\Boxed(item) : Box(item)
        \\
        \\number : Item, Profile, Number -> Verdict
        \\
        \\same : Item, Profile, Same -> Verdict
        \\
        \\sides : Item, Profile, Sides -> Verdict
        \\
        \\pair : Item, Profile, Pair -> Verdict
        \\
        \\keep : Item, Profile, Keep -> Verdict
        \\
        \\side : Item, Profile, Side -> Verdict
        \\
        \\open : Item, Profile, Open([Top]) -> Verdict
        \\
        \\saved : Item, Profile, Saved -> Verdict
        \\
        \\hidden : Item, Profile, Hidden -> Verdict
        \\
        \\clothes : Item, Profile, Clothes -> Verdict
        \\
        \\boxed : Item, Profile, Boxed({ level : U64 }) -> Verdict
        \\
    ,
        \\29:1: `number` takes 3 arguments before any options, so all but two go in a record, last
        \\31:1: `same` takes 3 arguments before any options, so all but two go in a record, last
        \\33:1: `sides` takes 3 arguments before any options, so all but two go in a record, last
        \\35:1: `pair` takes 3 arguments before any options, so all but two go in a record, last
        \\37:1: `keep` takes 3 arguments before any options, so all but two go in a record, last
        \\39:1: `side` takes 3 arguments before any options, so all but two go in a record, last
        \\41:1: `open` takes 3 arguments before any options, so all but two go in a record, last
        \\43:1: `saved` takes 3 arguments before any options, so all but two go in a record, last
        \\45:1: `hidden` takes 3 arguments before any options, so all but two go in a record, last
        \\47:1: `clothes` takes 3 arguments before any options, so all but two go in a record, last
        \\49:1: `boxed` takes 3 arguments before any options, so all but two go in a record, last
        \\
    );
}

test "an alias that ends at a record, or could, is fine" {
    try expectFindings(&rule,
        \\import Worn
        \\import json.Settings as Json
        \\
        \\Shape : Inner
        \\
        \\Inner : (Options(U64))
        \\
        \\Options(item) : { level : item }
        \\
        \\Itself(item) : item
        \\
        \\More(others) : { level : U64, ..others }
        \\
        \\Problem : Str.Problem
        \\
        \\Far : Json.Options
        \\
        \\Unread : Worn.Options
        \\
        \\Missing : Example.Options
        \\
        \\shape : Item, Profile, Shape -> Verdict
        \\
        \\itself : Item, Profile, Itself({ level : U64 }) -> Verdict
        \\
        \\more : Item, Profile, More({ name : Str }) -> Verdict
        \\
        \\problem : Item, Profile, Problem -> Verdict
        \\
        \\far : Item, Profile, Far -> Verdict
        \\
        \\unread : Item, Profile, Unread -> Verdict
        \\
        \\missing : Item, Profile, Missing -> Verdict
        \\
    , "");
}

test "an alias that leads back to itself is fine" {
    try expectFindings(&rule,
        \\Same : Same
        \\
        \\First : Second
        \\
        \\Second : Third
        \\
        \\Third : First
        \\
        \\same : Item, Profile, Same -> Verdict
        \\
        \\first : Item, Profile, First -> Verdict
        \\
    , "");
}

test "an alias with a name that the file declares twice is fine if either could be options" {
    try expectFindings(&rule,
        \\First : Kind
        \\
        \\Last : Level
        \\
        \\Outer :: [].{
        \\    Kind : { level : U64 }
        \\    Level : U64
        \\}
        \\
        \\Other :: [].{
        \\    Kind : U64
        \\    Level : { level : U64 }
        \\    Both : U64
        \\}
        \\
        \\Another :: [].{
        \\    Both : [Left, Right]
        \\
        \\    both : Item, Profile, Both -> Verdict
        \\}
        \\
        \\first : Item, Profile, First -> Verdict
        \\
        \\last : Item, Profile, Last -> Verdict
        \\
    ,
        \\19:2: `both` takes 3 arguments before any options, so all but two go in a record, last
        \\
    );
}

test "a type that a platform's header names could be options, and so could an alias of it" {
    try expectFindings(&rule,
        \\platform ""
        \\    requires {
        \\        [Model : model, Msg : msg] for main : { init : model, update : msg }
        \\    }
        \\    exposes []
        \\    packages {}
        \\    provides { "roc_main": main_for_host }
        \\
        \\State : Model
        \\
        \\Event : Msg
        \\
        \\Number : U64
        \\
        \\state : Item, Profile, State -> Verdict
        \\
        \\event : Item, Profile, Event -> Verdict
        \\
        \\number : Item, Profile, Number -> Verdict
        \\
        \\direct : Item, Profile, Model -> Verdict
        \\
    ,
        \\19:1: `number` takes 3 arguments before any options, so all but two go in a record, last
        \\
    );
}

const linked_modules = [_]Project.Files.File{
    .{ .path = "Worn.roc", .text =
    \\import shop/Price
    \\import Gone
    \\import json.Settings as Json
    \\
    \\Worn := { level : U64 }.{
    \\    Level : Number
    \\    Cost : Price.Cost
    \\    Own : Worn
    \\    Options : Shape
    \\    Terms : Worn.Inner.Terms
    \\    Lost : Gone.Cost
    \\    Far : Json.Cost
    \\
    \\    Inner :: [].{
    \\        Terms : Price.Terms
    \\    }
    \\}
    \\
    \\Number : U64
    \\
    \\Shape : { level : U64 }
    \\
    },
    .{ .path = "shop/Price.roc", .text =
    \\import Coin exposing [Change]
    \\
    \\Price :: [].{
    \\    Cost : List(Coin)
    \\    Terms : Change
    \\}
    \\
    },
    .{ .path = "shop/Coin.roc", .text =
    \\Coin := [Gold, Silver].{
    \\    Change : { coins : U64 }
    \\}
    \\
    },
    .{ .path = "Coin.roc", .text =
    \\Coin := [Copper].{
    \\    Change : U64
    \\}
    \\
    },
};

test "an alias is followed through other modules to what isn't a record" {
    try expectFindingsIn(&rule, .{
        .others = &linked_modules,
        .roc =
        \\import Worn exposing [Level]
        \\
        \\Size : Worn.Level
        \\
        \\Number : { level : U64 }
        \\
        \\level : Item, Profile, Level -> Verdict
        \\
        \\size : Item, Profile, Size -> Verdict
        \\
        \\cost : Item, Profile, Worn.Cost -> Verdict
        \\
        \\own : Item, Profile, Worn.Own -> Verdict
        \\
        ,
    },
        \\7:1: `level` takes 3 arguments before any options, so all but two go in a record, last
        \\9:1: `size` takes 3 arguments before any options, so all but two go in a record, last
        \\11:1: `cost` takes 3 arguments before any options, so all but two go in a record, last
        \\13:1: `own` takes 3 arguments before any options, so all but two go in a record, last
        \\
    );
}

test "an alias is followed through other modules to a record, or to what can't be read" {
    try expectFindingsIn(&rule, .{
        .others = &linked_modules,
        .roc =
        \\import Worn exposing [Options]
        \\
        \\Agreed : Worn.Terms
        \\
        \\Shape : U64
        \\
        \\options : Item, Profile, Options -> Verdict
        \\
        \\terms : Item, Profile, Worn.Terms -> Verdict
        \\
        \\agreed : Item, Profile, Agreed -> Verdict
        \\
        \\lost : Item, Profile, Worn.Lost -> Verdict
        \\
        \\far : Item, Profile, Worn.Far -> Verdict
        \\
        ,
    }, "");
}

test "aliases are followed up to a number of them" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var roc: std.ArrayList(u8) = .empty;
    try roc.appendSlice(arena.allocator(), "first : Item, Profile, Alias1 -> Verdict\n");
    for (1..most_aliases) |position| {
        const alias = "\nAlias{d} : Alias{d}\n";
        try roc.print(arena.allocator(), alias, .{ position, position + 1 });
    }
    const followed = try arena.allocator().print("{s}\nAlias{d} : U64\n", .{
        roc.items,
        most_aliases,
    });
    try expectFindings(&rule, followed,
        \\1:1: `first` takes 3 arguments before any options, so all but two go in a record, last
        \\
    );
    const too_long = try arena.allocator().print("{s}\nAlias{d} : Last\n\nLast : U64\n", .{
        roc.items,
        most_aliases,
    });
    try expectFindings(&rule, too_long, "");
}
