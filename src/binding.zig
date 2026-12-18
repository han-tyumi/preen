//! What a name stands for where it's used, as far as its file says. Scopes are read from the
//! inside out, and a name the file leaves in doubt stands for nothing, so a rule can trust what's
//! found.

const std = @import("std");

const parse = @import("parse");
const Ast = parse.AST;

const Source = @import("Source.zig");
const Tree = @import("Tree.zig");

/// A `name = …`, and the `name : …` beside it if there is one.
pub const Definition = struct {
    body: Ast.Expr.Idx,
    annotation: ?Ast.TypeAnno.Idx,
};

/// What gives a name its value.
pub const Binding = union(enum) {
    definition: Definition,

    /// The name is a whole argument of a lambda. This is its type, if the lambda's definition says.
    argument: ?Ast.TypeAnno.Idx,

    /// The type the file gives the name.
    pub fn annotation(binding: Binding) ?Ast.TypeAnno.Idx {
        return switch (binding) {
            .definition => |definition| definition.annotation,
            .argument => |argument| argument,
        };
    }
};

/// What `name` stands for at `node`, or null when it isn't from this file, comes out of a pattern
/// that takes a value apart, or is defined more than once in one place.
pub fn bindingOf(source: *const Source, node: Tree.Node, name: []const u8) ?Binding {
    const store = &source.ast.store;
    var ancestors = source.tree.ancestorsOf(node);
    while (ancestors.next()) |ancestor| {
        switch (ancestor.syntax) {
            .expression => |index| switch (store.getExpr(index)) {
                .lambda => |lambda| {
                    for (store.patternSlice(lambda.args), 0..) |argument, position| {
                        if (!mentions(source, argument, name)) continue;
                        if (!isName(source, argument, name)) return null;
                        return .{ .argument = argumentType(source, ancestor, position) };
                    }
                },
                .block => |block| switch (definitionIn(source, block.statements, name)) {
                    .one => |one| return if (one.start <= node.region.start.offset)
                        .{ .definition = one.definition }
                    else
                        null,
                    .unclear => return null,
                    .none => {},
                },
                .match => |match| for (store.matchBranchSlice(match.branches)) |branch| {
                    if (mentions(source, store.getBranch(branch).pattern, name)) return null;
                },
                .for_expr => |loop| if (mentions(source, loop.patt, name)) return null,
                else => {},
            },
            .statement => |index| switch (store.getStatement(index)) {
                .@"for" => |loop| if (mentions(source, loop.patt, name)) return null,
                .type_decl => |declaration| if (declaration.associated) |associated| {
                    switch (definitionIn(source, associated.statements, name)) {
                        .one => |one| return .{ .definition = one.definition },
                        .unclear => return null,
                        .none => {},
                    }
                },
                else => {},
            },
            .pattern, .type_annotation => {},
        }
    }
    return switch (definitionIn(source, store.getFile().statements, name)) {
        .one => |one| .{ .definition = one.definition },
        .unclear, .none => null,
    };
}

/// What `Type.name` stands for, when the file declares one `Type`, at any depth, with `name` in its
/// block.
pub fn definitionInType(
    source: *const Source,
    type_name: []const u8,
    name: []const u8,
) ?Definition {
    const store = &source.ast.store;
    var declared: ?Ast.Statement.Span = null;
    var statements = source.tree.every(.statement);
    while (statements.next()) |statement| {
        const declaration = switch (statement.value) {
            .type_decl => |declaration| declaration,
            else => continue,
        };
        const header = store.getTypeHeader(declaration.header) catch |err| switch (err) {
            error.MalformedNode => continue,
        };
        if (!std.mem.eql(u8, source.ast.resolve(header.name), type_name)) continue;
        if (declared != null) return null;
        declared = (declaration.associated orelse return null).statements;
    }
    return switch (definitionIn(source, declared orelse return null, name)) {
        .one => |one| one.definition,
        .unclear, .none => null,
    };
}

const Search = union(enum) {
    none,

    /// The name is in a pattern that takes a value apart, or defined more than once.
    unclear,
    one: struct { definition: Definition, start: u32 },
};

fn definitionIn(source: *const Source, span: Ast.Statement.Span, name: []const u8) Search {
    const store = &source.ast.store;
    var search: Search = .none;
    var annotation: ?Ast.TypeAnno.Idx = null;
    for (store.statementSlice(span)) |statement| {
        switch (store.getStatement(statement)) {
            .type_anno => |annotated| {
                if (std.mem.eql(u8, source.ast.resolve(annotated.name), name)) {
                    annotation = annotated.anno;
                }
            },
            .decl => |definition| {
                if (!mentions(source, definition.pattern, name)) continue;
                if (search != .none or !isName(source, definition.pattern, name)) return .unclear;
                search = .{ .one = .{
                    .definition = .{ .body = definition.body, .annotation = annotation },
                    .start = source.regionOf(definition.region).start.offset,
                } };
            },
            else => {},
        }
    }
    return search;
}

/// The type of a lambda's argument, when the lambda is all of a definition with an annotation.
fn argumentType(source: *const Source, lambda: Tree.Node, position: usize) ?Ast.TypeAnno.Idx {
    const store = &source.ast.store;
    const parent = source.tree.parentOf(lambda) orelse return null;
    const pattern = switch (parent.syntax) {
        .statement => |index| switch (store.getStatement(index)) {
            .decl => |definition| definition.pattern,
            else => return null,
        },
        else => return null,
    };
    const name = switch (store.getPattern(pattern)) {
        .ident => |identifier| source.ast.resolve(identifier.ident_tok),
        else => return null,
    };
    const binding = bindingOf(source, lambda, name) orelse return null;
    const function = switch (store.getTypeAnno(binding.annotation() orelse return null)) {
        .@"fn" => |function| function,
        else => return null,
    };
    const arguments = store.typeAnnoSlice(function.args);
    return if (position < arguments.len) arguments[position] else null;
}

fn isName(source: *const Source, pattern: Ast.Pattern.Idx, name: []const u8) bool {
    return switch (source.ast.store.getPattern(pattern)) {
        .ident => |identifier| std.mem.eql(u8, source.ast.resolve(identifier.ident_tok), name),
        else => false,
    };
}

/// Whether a pattern has the name anywhere in it, even where it only names a field.
fn mentions(source: *const Source, pattern: Ast.Pattern.Idx, name: []const u8) bool {
    const region = source.ast.store.getPattern(pattern).to_tokenized_region();
    for (region.start..region.end) |token| {
        if (std.mem.eql(u8, source.ast.resolve(@intCast(token)), name)) return true;
    }
    return false;
}

/// Fails unless each `show(name)` in `text`, in order, finds what `expected` says: the type the
/// file gives the name, `definition` or `argument` when it gives none, or `unknown`.
fn expectBindings(text: []const u8, expected: []const u8) !void {
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());

    var found: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer found.deinit();
    const store = &source.ast.store;
    for (source.tree.nodes) |node| {
        const parent = source.tree.parentOf(node) orelse continue;
        if (node.syntax != .expression or parent.syntax != .expression) continue;
        const apply = switch (store.getExpr(parent.syntax.expression)) {
            .apply => |apply| apply,
            else => continue,
        };
        const function = source.regionOf(store.getExpr(apply.@"fn").to_tokenized_region());
        if (!std.mem.eql(u8, source.textOf(function), "show")) continue;
        if (apply.@"fn" == node.syntax.expression) continue;

        const name = source.textOf(node.region);
        const description = if (bindingOf(&source, node, name)) |binding|
            if (binding.annotation()) |annotation|
                source.textOf(source.regionOf(store.getTypeAnno(annotation).to_tokenized_region()))
            else
                @tagName(binding)
        else
            "unknown";
        try found.writer.print("{s}: {s}\n", .{ name, description });
    }
    try std.testing.expectEqualStrings(expected, found.written());
}

test "a name is its definition or a lambda's argument, with the type beside it" {
    try expectBindings(
        \\top : U64
        \\top = 1
        \\
        \\Util :: [].{
        \\    member : Str
        \\    member = "a"
        \\    run : List(U8), Str -> Str
        \\    run = |items, text| {
        \\        local : I8
        \\        local = 1
        \\        inner = |plain| show(items)
        \\        _ = show(plain)
        \\        show(local).concat(show(text)).concat(show(member)).concat(show(top))
        \\    }
        \\    bare = |item| show(item)
        \\}
        \\
        \\after = show(bare_one)
        \\bare_one = 2
        \\
    ,
        \\items: List(U8)
        \\plain: unknown
        \\local: I8
        \\text: Str
        \\member: Str
        \\top: U64
        \\item: argument
        \\bare_one: definition
        \\
    );
}

test "the innermost name wins, and one that's taken out of a value is unknown" {
    try expectBindings(
        \\item : Str
        \\item = "a"
        \\
        \\inner = |item| show(item)
        \\taken = |{ item }| show(item)
        \\whole = |[first, .. as item]| show(item)
        \\matched = match 1 { item => show(item) }
        \\looped = { for item in [1] { show(item) } }
        \\part = match "ab" { "a${item}" => show(item) }
        \\local = {
        \\    (item, _) = (1, 2)
        \\    show(item)
        \\}
        \\later = {
        \\    _ = show(item)
        \\    item = 2
        \\    item
        \\}
        \\twice = {
        \\    item = 1
        \\    item = 2
        \\    show(item)
        \\}
        \\from_afar = show(imported)
        \\itself = show(item)
        \\
    ,
        \\item: argument
        \\item: unknown
        \\item: unknown
        \\item: unknown
        \\item: unknown
        \\item: unknown
        \\item: unknown
        \\item: unknown
        \\item: unknown
        \\imported: unknown
        \\item: Str
        \\
    );
}

test "a name is found in a type's block by the type's name" {
    const text =
        \\Start := { value : I64 }.{
        \\    new : {} -> Start
        \\    new = |{}| { value: 0 }
        \\}
        \\
        \\Empty := []
        \\
        \\Outer := [].{
        \\    Inner := [].{ depth = 2 }
        \\    Twice := [].{ other = 2 }
        \\}
        \\
        \\Twice := [].{ twice = 2 }
        \\
    ;
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    const definition = definitionInType(&source, "Start", "new") orelse
        return error.TestExpectedEqual;
    try std.testing.expect(definition.annotation != null);
    try std.testing.expect(definitionInType(&source, "Inner", "depth") != null);
    try std.testing.expectEqual(null, definitionInType(&source, "Start", "next"));
    try std.testing.expectEqual(null, definitionInType(&source, "Twice", "twice"));
    try std.testing.expectEqual(null, definitionInType(&source, "Empty", "new"));
    try std.testing.expectEqual(null, definitionInType(&source, "Other", "new"));
}
