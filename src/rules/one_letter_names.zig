//! A name is longer than one letter.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Rule = @import("../Rule.zig");
const expectFindings = @import("../testing.zig").expectFindings;
const Tree = @import("../Tree.zig");

pub const rule: Rule = .{
    .name = "one-letter-names",
    .summary = "A name says what it's for, so it's longer than one letter",
    .explanation =
    \\A name that says what a value is needs no comment, and one letter can't. That goes for an
    \\index and a lambda's argument too:
    \\
    \\    stashes.map(|stash| stash.gold)    # This
    \\    stashes.map(|s| s.gold)            # Not this
    \\
    \\It goes for type variables as well, as in `first : List(elem) -> Try(elem, [ListWasEmpty])`.
    \\A name is found where it's bound, and not where it's used. A field or a tag in a type isn't
    \\found, as it may be spelled as something outside the project has it. `one-letter-fields` and
    \\`one-letter-tags` find those.
    ,
    .origin = "A project's own choice, and for type variables Roc's langref, naming.md, Type " ++
        "Variables",
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const tree = pass.source.tree;
    var names: Names = .{ .pass = pass, .ast = pass.source.ast, .tree = tree };
    try names.visitHeader();
    for (tree.nodes, 0..) |node, position| {
        const index: Tree.Node.Index = @fromBackingInt(@intCast(position));
        switch (node.syntax) {
            .statement => |statement| try names.visitStatement(
                .{ .node = node, .index = index },
                names.ast.store.getStatement(statement),
            ),
            .pattern => |pattern| try names.visitPattern(node, names.ast.store.getPattern(pattern)),
            .type_annotation => |annotation| switch (names.ast.store.getTypeAnno(annotation)) {
                inline .ty_var, .underscore_type_var => |variable| {
                    try names.visitTypeVariable(node, variable.tok);
                },
                else => {},
            },
            .expression => {},
        }
    }
}

const Names = struct {
    pass: *Rule.Pass,
    ast: *const Ast,
    tree: Tree,

    /// The last annotation, for the definition after it.
    last_annotation: ?Annotation = null,

    /// The definitions that have an annotation, which bind no name of their own.
    annotated: std.ArrayList(Annotated) = .empty,

    /// The names that are bound more than once and were found the first time.
    found: std.ArrayList(Scoped) = .empty,

    const Annotation = struct { name: Ast.Token.Idx, statement: Placed };
    const Annotated = struct { definition: Tree.Node.Index, annotation: Tree.Node.Index };

    /// A name and what it has one meaning in, which is null for a header.
    const Scoped = struct { name: []const u8, scope: ?Tree.Node.Index };

    const Placed = struct { node: Tree.Node, index: Tree.Node.Index };

    fn visitHeader(names: *Names) Allocator.Error!void {
        const store = names.ast.store;
        switch (store.getHeader(store.getFile().header)) {
            inline .app, .package => |project| try names.visitPackages(project.packages),
            .platform => |platform| {
                for (store.requiresEntrySlice(platform.requires_entries)) |entry| {
                    const aliases = store.getRequiresEntry(entry).type_aliases;
                    for (store.forClauseTypeAliasSlice(aliases)) |alias| {
                        try names.visit(store.getForClauseTypeAlias(alias).alias_name);
                    }
                }
                try names.visitPackages(platform.packages);
            },
            .module, .hosted, .type_module, .default_app, .malformed => {},
        }
    }

    fn visitPackages(names: *Names, packages: Ast.Collection.Idx) Allocator.Error!void {
        const store = names.ast.store;
        const fields: Ast.RecordField.Span = .{ .span = store.getCollection(packages).span };
        for (store.recordFieldSlice(fields)) |field| {
            try names.visit(store.getRecordField(field).name);
        }
    }

    fn visitStatement(
        names: *Names,
        placed: Placed,
        statement: Ast.Statement,
    ) Allocator.Error!void {
        const store = names.ast.store;
        switch (statement) {
            .type_anno => |annotation| {
                names.last_annotation = .{ .name = annotation.name, .statement = placed };
                try names.visit(annotation.name);
            },
            .decl => |definition| switch (store.getPattern(definition.pattern)) {
                .ident => |identifier| if (!names.isAssigned(identifier.ident_tok)) {
                    try names.visitDefinition(placed, identifier.ident_tok);
                },
                else => {},
            },
            .@"var" => |variable| try names.visitDefinition(placed, variable.name),
            .type_decl => |declaration| {
                const header = store.getTypeHeader(declaration.header) catch |err| switch (err) {
                    // The name didn't parse.
                    error.MalformedNode => return,
                };
                try names.visit(header.name);
            },
            .import => |import| {
                if (import.alias_tok) |alias| try names.visit(alias);
                for (store.exposedItemSlice(import.exposes)) |item| {
                    switch (store.getExposedItem(item)) {
                        inline .lower_ident, .upper_ident => |exposed| {
                            if (exposed.as) |alias| try names.visit(alias);
                        },
                        .upper_ident_star, .malformed => {},
                    }
                }
            },
            .file_import => |import| try names.visit(import.name_tok),
            else => {},
        }
    }

    /// A definition's name, unless the annotation right above it has it already.
    fn visitDefinition(
        names: *Names,
        placed: Placed,
        name: Ast.Token.Idx,
    ) Allocator.Error!void {
        if (names.last_annotation) |annotation| {
            const is_annotated = annotation.statement.node.parent == placed.node.parent and
                std.mem.eql(u8, names.ast.resolve(annotation.name), names.ast.resolve(name));
            if (is_annotated) {
                try names.annotated.append(names.pass.arena, .{
                    .definition = placed.index,
                    .annotation = annotation.statement.index,
                });
                names.last_annotation = null;
                return;
            }
        }
        try names.visit(name);
    }

    fn visitPattern(
        names: *Names,
        node: Tree.Node,
        pattern: Ast.Pattern,
    ) Allocator.Error!void {
        const store = names.ast.store;
        switch (pattern) {
            .ident => |identifier| {
                // `visitDefinition` has a definition's own name.
                const parent = names.tree.parentOf(node) orelse return;
                const is_own_name = switch (parent.syntax) {
                    .statement => |statement| store.getStatement(statement) == .decl,
                    .expression, .pattern, .type_annotation => false,
                };
                if (is_own_name or names.isAssigned(identifier.ident_tok)) return;
                try names.visitBinding(node, identifier.ident_tok);
            },
            .var_ident => |identifier| try names.visitBinding(node, identifier.ident_tok),
            .as => |named| try names.visitBinding(node, named.name),
            .list_rest => |rest| if (rest.name) |name| try names.visitBinding(node, name),
            .record => |record| {
                for (store.patternRecordFieldSlice(record.fields)) |index| {
                    const field = store.getPatternRecordField(index);

                    // In `{ left: first }`, the name that's bound is `first`.
                    if (field.value != null) continue;
                    if (field.name) |name| try names.visitBinding(node, name);
                }
            },
            .string => |string| {
                for (store.patternStringPartSlice(string.parts)) |part| {
                    switch (store.getPatternStringPart(part)) {
                        .capture => |capture| {
                            if (capture.name) |name| try names.visitBinding(node, name);
                        },
                        .text => {},
                    }
                }
            },
            else => {},
        }
    }

    /// A name in a pattern. In `Ok(item) | Err(item)` it's one name, bound by either side.
    fn visitBinding(
        names: *Names,
        node: Tree.Node,
        name: Ast.Token.Idx,
    ) Allocator.Error!void {
        const ast = names.ast;
        var alternatives: ?Tree.Node.Index = null;
        var next = node.parent;
        while (next) |index| {
            const ancestor = names.tree.nodes[@backingInt(index)];
            switch (ancestor.syntax) {
                .pattern => |pattern| {
                    if (ast.store.getPattern(pattern) == .alternatives) alternatives = index;
                },
                .statement, .expression, .type_annotation => break,
            }
            next = ancestor.parent;
        }
        if (alternatives == null) return names.visit(name);
        try names.visitOnce(name, alternatives);
    }

    /// A type variable, which has one meaning in an annotation and in the definition it's for.
    fn visitTypeVariable(
        names: *Names,
        node: Tree.Node,
        name: Ast.Token.Idx,
    ) Allocator.Error!void {
        var own_annotation: ?Tree.Node.Index = null;
        var next = node.parent;
        while (next) |index| {
            const ancestor = names.tree.nodes[@backingInt(index)];
            if (ancestor.syntax == .statement) {
                if (own_annotation == null) own_annotation = index;
                for (names.annotated.items) |annotated| {
                    if (annotated.definition != index) continue;
                    if (names.isFound(.{
                        .name = names.ast.resolve(name),
                        .scope = annotated.annotation,
                    })) return;
                }
            }
            next = ancestor.parent;
        }
        try names.visitOnce(name, own_annotation);
    }

    fn visitOnce(
        names: *Names,
        name: Ast.Token.Idx,
        scope: ?Tree.Node.Index,
    ) Allocator.Error!void {
        const text = names.ast.resolve(name);
        if (!isOneLetter(text) or names.isFound(.{ .name = text, .scope = scope })) return;
        try names.found.append(names.pass.arena, .{ .name = text, .scope = scope });
        try names.visit(name);
    }

    fn isFound(names: *const Names, wanted: Scoped) bool {
        for (names.found.items) |found| {
            if (found.scope == wanted.scope and std.mem.eql(u8, found.name, wanted.name)) {
                return true;
            }
        }
        return false;
    }

    /// Whether a name without `var` is a `$name` that one bound before.
    fn isAssigned(names: *const Names, name: Ast.Token.Idx) bool {
        return std.mem.startsWith(u8, names.ast.resolve(name), "$");
    }

    fn visit(names: *Names, name: Ast.Token.Idx) Allocator.Error!void {
        const text = names.ast.resolve(name);
        if (!isOneLetter(text)) return;
        try names.pass.report(
            names.ast.tokens.resolve(name),
            try names.pass.arena.print(
                "`{s}` is a one-letter name, so name it for what it is",
                .{text},
            ),
            .{},
        );
    }
};

/// Whether a name is one letter without the `$` of a `var`, the `_` of an unused name and the `!`
/// of an effectful function.
pub fn isOneLetter(name: []const u8) bool {
    const letters = std.mem.trimEnd(u8, std.mem.trimStart(u8, name, "$_"), "!");
    return letters.len == 1 and std.ascii.isAlphabetic(letters[0]);
}

fn expectNames(roc: []const u8, comptime expected: []const []const u8) !void {
    comptime var message_lines: []const u8 = "";
    inline for (expected) |found| {
        const space = comptime std.mem.findScalar(u8, found, ' ').?;
        message_lines = message_lines ++ found[0..space] ++ ": `" ++ found[space + 1 ..] ++
            "` is a one-letter name, so name it for what it is\n";
    }
    try expectFindings(&rule, roc, message_lines);
}

test "one letter is found where a value gets its name, and not where it's used" {
    try expectNames(
        \\total = stashes.map(|s| s.gold).sum()
        \\text = "${x}"
        \\i = 0
        \\f! = |_| {}
        \\
        \\count = |items, (a, _b), { c, left: d, width: _, ..e }, [g, .. as h], var $j| {
        \\    var $k = 0
        \\    $k = $k + 1
        \\    for m in items {
        \\        dbg m
        \\    }
        \\    (n, name) = items.first()
        \\    match items {
        \\        Pair(p as q, "a ${r} b") => p + q
        \\        Left(t) | Right((t, 1)) => t
        \\        Both(t) => t
        \\    }
        \\}
        \\
    , &.{
        "1:22 s", "3:1 i",  "4:1 f!", "6:18 a",  "6:21 _b", "6:28 c",
        "6:37 d", "6:52 e", "6:58 g", "6:67 h",  "6:75 $j", "7:6 $k",
        "9:6 m",  "12:3 n", "14:8 p", "14:13 q", "14:21 r", "15:8 t",
        "16:8 t",
    });
}

test "longer names, `_`, text, numbers, fields and tags aren't found" {
    try expectNames(
        \\# a
        \\total = stashes.map(|stash, _| stash.gold).sum()
        \\text = "a ${name} x ${"y"} b" # z
        \\digit = 'a' + 0x1f + 1e3
        \\lines =
        \\    \\ a
        \\    \\b = |c| c
        \\
        \\Point : { x : F64, y : F64 }
        \\
        \\Mark := [X, O]
        \\
        \\origin = { x: 0, y: 0 }
        \\corner = origin.x + List.first(a, X)
        \\left = |{ x: from_left, .. }| from_left
        \\
    , &.{});
}

test "a name that has an annotation is found once, on the annotation" {
    try expectNames(
        \\f : U64 -> U64
        \\f = |count| {
        \\    var $n : U64
        \\    $n = 1
        \\    g : U64
        \\    g = 2
        \\    g + $n + count
        \\}
        \\
        \\Host := [].{
        \\    h! : Str => {}
        \\}
        \\
        \\h! = |_| {}
        \\
    , &.{ "1:1 f", "3:6 $n", "5:2 g", "11:2 h!", "14:1 h!" });
}

test "a type variable is found once in an annotation and the definition it's for" {
    try expectNames(
        \\first : List(a), _b -> Try(a, [Missing]) where [a.to_str : a -> Str]
        \\first = |items, _| {
        \\    found : Try(a, [Missing])
        \\    found = items.first()
        \\    other : List(c)
        \\    other = []
        \\    found
        \\}
        \\
        \\last : List(a) -> a
        \\last = |items| items.last()
        \\
        \\Pair(k, value) : { key : k, value : value }
        \\
    , &.{ "1:14 a", "1:18 _b", "5:15 c", "10:13 a", "13:6 k" });
}

test "the names of types, imports and packages are names too" {
    try expectNames(
        \\app [main!] { p: platform "main.roc", json: "json.tar.zst" }
        \\
        \\import p.Stdout as S
        \\import json.Json exposing [decode as d, X]
        \\import "items.txt" as t : Str
        \\
        \\T : U64
        \\
        \\main! = |_| S.line!(t)
        \\
    , &.{ "1:15 p", "3:20 S", "4:38 d", "5:23 t", "7:1 T" });
    try expectNames(
        \\platform ""
        \\    requires { [M : m] for main : m -> m }
        \\    exposes []
        \\    packages {}
        \\    provides { "roc_main": main_for_host! }
        \\
        \\main_for_host! = || main
        \\
    , &.{ "2:14 M", "2:32 m" });
}
