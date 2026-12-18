//! A file's tests come last: what the code above the first top-level `expect` uses isn't below it.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");
const Ast = parse.AST;

const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const expectFindings = @import("../testing.zig").expectFindings;
const Tree = @import("../Tree.zig");

pub const rule: Rule = .{
    .name = "tests-last",
    .summary = "What the code uses comes before the file's first top-level `expect`",
    .explanation =
    \\A file's tests are its top-level `expect`s, at its end, with what only they use. So the code
    \\can be read without them, and nothing it needs is among them:
    \\
    \\    double = |number| number * factor
    \\
    \\    factor = 2                         # This
    \\
    \\    expect double(sample) == 6
    \\
    \\    sample = 3
    \\
    \\Not `factor` below the `expect`, where `sample` is.
    ,
    .origin = "A project's own choice, which Roc's documents don't ask for",
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    const ast = source.ast;
    const statements = ast.store.statementSlice(ast.store.getFile().statements);
    const first_test = for (statements, 0..) |index, position| {
        if (ast.store.getStatement(index) == .expect) break position;
    } else return;

    const test_region = source.regionOf(
        ast.store.getStatement(statements[first_test]).to_tokenized_region(),
    );
    const code = nodesBefore(source.tree.nodes, test_region.start.offset);
    var previous = ast.store.getStatement(statements[first_test]);
    for (statements[first_test + 1 ..]) |index| {
        const statement = ast.store.getStatement(index);
        defer previous = statement;
        if (source.tree.isAnnotatedBy(statement, previous)) continue;
        const token = source.tree.nameOf(statement) orelse continue;
        const name = ast.resolve(token);
        if (!try isUsed(pass, name, code)) continue;
        try pass.report(
            ast.tokens.resolve(token),
            try pass.arena.print(
                "the code above the tests uses `{s}`, so it goes above them too",
                .{name},
            ),
            .{},
        );
    }
}

/// The nodes that start before `offset`.
fn nodesBefore(nodes: []const Tree.Node, offset: u32) []const Tree.Node {
    for (nodes, 0..) |node, index| {
        if (node.region.start.offset >= offset) return nodes[0..index];
    }
    return nodes;
}

/// Whether `code` uses the top-level definition or type called `name`. A name that the code around
/// a use also binds could mean either, so it doesn't count.
fn isUsed(pass: *Rule.Pass, name: []const u8, code: []const Tree.Node) Allocator.Error!bool {
    const tree = &pass.source.tree;
    var scopes: std.ArrayList(base.Region) = .empty;
    for (code) |node| {
        if (!binds(pass.source, node, name)) continue;
        const scope = scopeOf(tree, node) orelse return false;
        try scopes.append(pass.arena, scope);
    }
    for (code) |node| {
        if (node.place == .header or !uses(pass.source, node, name)) continue;
        const is_bound = for (scopes.items) |scope| {
            if (scope.start.offset <= node.region.start.offset and
                node.region.end.offset <= scope.end.offset) break true;
        } else false;
        if (!is_bound) return true;
    }
    return false;
}

/// Whether a node itself gives `name` a meaning, in a pattern or as a `var` or a type.
fn binds(source: *const Source, node: Tree.Node, name: []const u8) bool {
    const ast = source.ast;
    switch (node.syntax) {
        .statement => |index| switch (ast.store.getStatement(index)) {
            .@"var" => |variable| return isNamed(ast, variable.name, name),
            .type_decl => {
                const token = source.tree.nameOf(ast.store.getStatement(index)) orelse return false;
                return isNamed(ast, token, name);
            },
            else => return false,
        },
        .pattern => |index| switch (ast.store.getPattern(index)) {
            inline .ident, .var_ident => |identifier| {
                return isNamed(ast, identifier.ident_tok, name);
            },
            .as => |named| return isNamed(ast, named.name, name),
            .list_rest => |rest| return isNamed(ast, rest.name orelse return false, name),
            .record => |record| {
                for (ast.store.patternRecordFieldSlice(record.fields)) |field_index| {
                    const field = ast.store.getPatternRecordField(field_index);
                    if (field.value != null) continue;
                    if (isNamed(ast, field.name orelse continue, name)) return true;
                }
                return false;
            },
            .string => |string| {
                for (ast.store.patternStringPartSlice(string.parts)) |part| {
                    switch (ast.store.getPatternStringPart(part)) {
                        .text => {},
                        .capture => |capture| {
                            if (isNamed(ast, capture.name orelse continue, name)) return true;
                        },
                    }
                }
                return false;
            },
            else => return false,
        },
        .expression, .type_annotation => return false,
    }
}

/// Where a name that a node binds has its meaning, or null for the whole file. It's all of the
/// block, the function, the `match` or the loop, though a branch's names are only the branch's.
fn scopeOf(tree: *const Tree, node: Tree.Node) ?base.Region {
    var binder = node;
    while (binder.syntax == .pattern) binder = tree.parentOf(binder) orelse return null;
    const is_definition = switch (binder.syntax) {
        .statement => |index| switch (tree.ast.store.getStatement(index)) {
            .decl, .@"var", .type_decl => true,
            else => false,
        },
        else => false,
    };
    if (is_definition) binder = tree.parentOf(binder) orelse return null;
    return binder.region;
}

/// Whether a node itself refers to what `name` stands for, and not to a field, a method or a tag
/// with the same name.
fn uses(source: *const Source, node: Tree.Node, name: []const u8) bool {
    const ast = source.ast;
    const path: Path = switch (node.syntax) {
        .expression => |index| switch (ast.store.getExpr(index)) {
            .ident => |identifier| .{
                .qualifiers = identifier.qualifiers,
                .last = identifier.token,
            },
            .tag => |tag| if (tag.qualifiers.span.len > 0)
                .{ .qualifiers = tag.qualifiers, .last = tag.token }
            else
                return false,
            inline .nominal_record, .nominal_apply => |built| blk: {
                const mapper = ast.store.getExpr(built.mapper);
                if (mapper != .tag) return false;
                break :blk .{ .qualifiers = mapper.tag.qualifiers, .last = mapper.tag.token };
            },
            inline .record, .record_builder => |record| {
                for (ast.store.recordFieldSlice(record.fields)) |field_index| {
                    const field = ast.store.getRecordField(field_index);
                    if (field.value == .punned and isNamed(ast, field.name, name)) return true;
                }
                return false;
            },
            else => return false,
        },
        .pattern => |index| switch (ast.store.getPattern(index)) {
            .tag => |tag| if (tag.backing_value or tag.qualifiers.span.len > 0)
                .{ .qualifiers = tag.qualifiers, .last = tag.tag_tok }
            else
                return false,
            else => return false,
        },
        .type_annotation => |index| switch (ast.store.getTypeAnno(index)) {
            .ty => |named| .{ .qualifiers = named.qualifiers, .last = named.token },
            else => return false,
        },
        .statement => return false,
    };
    return path.startsWith(ast, name);
}

/// A name with the types, or the package, that it's reached through.
const Path = struct {
    qualifiers: Ast.Token.Span,
    last: Ast.Token.Idx,

    fn startsWith(path: Path, ast: *const Ast, name: []const u8) bool {
        const qualifiers = ast.store.tokenSlice(path.qualifiers);
        if (qualifiers.len == 0) return isNamed(ast, path.last, name);

        // A lowercase one is a package, as in `json.Parser`, and not a definition.
        return std.ascii.isUpper(name[0]) and isNamed(ast, qualifiers[0], name);
    }
};

fn isNamed(ast: *const Ast, token: Ast.Token.Idx, name: []const u8) bool {
    return std.mem.eql(u8, ast.resolve(token), name);
}

test "a definition below the tests that the code above them uses is found" {
    try expectFindings(&rule,
        \\Module :: [].{
        \\    ## Says so.
        \\    is_level : Str -> Bool
        \\    is_level = |text| text == "${helper}" or { ..defaults, size: 1 }.level
        \\}
        \\
        \\expect Module.is_level("level")
        \\
        \\helper : Str
        \\helper = "level"
        \\
        \\defaults : { level : Str }
        \\defaults = { level: "level" }
        \\
    ,
        \\9:1: the code above the tests uses `helper`, so it goes above them too
        \\12:1: the code above the tests uses `defaults`, so it goes above them too
        \\
    );
    try expectFindings(&rule,
        \\Module :: [].{
        \\    ## Says so.
        \\    is_level : Str -> Bool
        \\    is_level = |text| (text |> Str.trim()) == level
        \\}
        \\
        \\expect Module.is_level("level")
        \\
        \\level : Str
        \\level = "level"
        \\
    ,
        \\9:1: the code above the tests uses `level`, so it goes above them too
        \\
    );
}

test "a name bound somewhere else, a punned field, a piped call and an effect are uses" {
    try expectFindings(&rule,
        \\first = |helper| helper + 1
        \\
        \\second = |item| {
        \\    log!({ item, options })
        \\    item |> shown |> helper
        \\}
        \\
        \\expect first(1) == 2
        \\
        \\helper = |number| number
        \\options = 1
        \\shown = |item| item
        \\log! = |_| {}
        \\
    ,
        \\10:1: the code above the tests uses `helper`, so it goes above them too
        \\11:1: the code above the tests uses `options`, so it goes above them too
        \\12:1: the code above the tests uses `shown`, so it goes above them too
        \\13:1: the code above the tests uses `log!`, so it goes above them too
        \\
    );
}

test "a type below the tests that the code above them uses is found" {
    try expectFindings(&rule,
        \\first : List(Shape) -> U64
        \\first = |shapes| Counter.of(shapes)
        \\
        \\second = |Meters.(number)| Feet.(number)
        \\
        \\third = |color| match color {
        \\    Color.Red => Level.Low
        \\    _ => Point.{ left: 1 }
        \\}
        \\
        \\expect first([]) == 0
        \\
        \\Shape : { level : U64 }
        \\Counter :: [].{}
        \\Meters := U64
        \\Feet := U64
        \\Color := [Red, Blue]
        \\Level := [Low, High]
        \\Point := { left : U64 }
        \\
    ,
        \\13:1: the code above the tests uses `Shape`, so it goes above them too
        \\14:1: the code above the tests uses `Counter`, so it goes above them too
        \\15:1: the code above the tests uses `Meters`, so it goes above them too
        \\16:1: the code above the tests uses `Feet`, so it goes above them too
        \\17:1: the code above the tests uses `Color`, so it goes above them too
        \\18:1: the code above the tests uses `Level`, so it goes above them too
        \\19:1: the code above the tests uses `Point`, so it goes above them too
        \\
    );
}

test "what only the tests use, and a field, a method, a tag or text with its name, are fine" {
    try expectFindings(&rule,
        \\import json.Parser
        \\
        \\Module :: [].{
        \\    ## Says so.
        \\    is_level : Str -> json.Parser.Level
        \\    is_level = |text| text.header() == item.header or { header: text }.header == ""
        \\
        \\    # The header says so.
        \\    tag = Header
        \\
        \\    title = "header"
        \\}
        \\
        \\expect Module.is_level(header)
        \\
        \\header : Str
        \\header = "level"
        \\
        \\json = 1
        \\
        \\Header : U64
        \\
    , "");
    try expectFindings(&rule,
        \\double = |number| number * factor
        \\
        \\factor = 2
        \\
        \\expect double(factor) == 4
        \\
    , "");
    try expectFindings(&rule, "double = |number| number * factor\n\nfactor = 2\n", "");
}

test "a name that the code binds for itself is fine" {
    try expectFindings(&rule,
        \\Module :: [].{
        \\    ## Each binds the names for itself.
        \\    count : List(U64), Try(U64, [No]) -> U64
        \\    count = |items, first| {
        \\        helper = items.len()
        \\        other = items.map(|argument| argument + helper).sum()
        \\        for pattern in items {
        \\            dbg pattern
        \\        }
        \\        match first {
        \\            Ok(taken) => taken + other
        \\            Err(No) => 0
        \\        }
        \\    }
        \\
        \\    member = |{ field, size: renamed }, [head, .. as rest]| {
        \\        var $total = field + renamed + head
        \\        (_ as whole) = match rest {
        \\            ["a ${captured} b"] => captured
        \\            _ => ""
        \\        }
        \\        looped = |each| for item in each { dbg item }
        \\        looped(whole)
        \\        member(sibling)
        \\    }
        \\    sibling = 1
        \\    Inner : U64
        \\    nested : Inner
        \\}
        \\
        \\twice = 1
        \\once = twice
        \\
        \\expect Module.count([], Err(No)) == 0
        \\
        \\helper = 3
        \\argument = 3
        \\taken = 3
        \\pattern = 3
        \\field = 3
        \\renamed = 3
        \\head = 3
        \\rest = 3
        \\captured = 3
        \\whole = 3
        \\item = 3
        \\member = 3
        \\sibling = 3
        \\twice = 3
        \\Inner : Str
        \\
    , "");
}
