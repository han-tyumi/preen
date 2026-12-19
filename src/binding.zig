//! What a name stands for where it's used, as far as its file says, and every use of what a file
//! defines. Scopes are read from the inside out, and a name the file leaves in doubt stands for
//! nothing, so a rule can trust what's found.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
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

    /// The name is a whole argument of a lambda.
    argument: Argument,

    pub const Argument = struct {
        /// The argument's type, if the lambda's definition says.
        annotation: ?Ast.TypeAnno.Idx,

        /// What the lambda gives, which is where the argument has its meaning.
        body: Ast.Expr.Idx,
    };

    /// The type the file gives the name.
    pub fn annotation(binding: Binding) ?Ast.TypeAnno.Idx {
        return switch (binding) {
            .definition => |definition| definition.annotation,
            .argument => |argument| argument.annotation,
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
                        return .{ .argument = .{
                            .annotation = argumentType(source, ancestor, position),
                            .body = lambda.body,
                        } };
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

/// A place where a file refers by name to a member: what it defines at its top level or in a type's
/// block.
pub const Reference = struct {
    region: base.Region,
    target: Member,
};

pub const Member = struct {
    /// The definition or the type, or the annotation when that's all the file has of the name.
    statement: Ast.Statement.Idx,

    /// The type whose block the member is in, or null at the top level.
    block: ?Ast.Statement.Idx,
};

/// Every reference to a member, in the order of the tree's nodes. `Type.name` is one to the type
/// and one to `name` in its block. A field, a method or a tag isn't one, whatever its name. Nor is
/// a name that something nearer binds, or one that its place defines twice.
pub fn references(
    arena: Allocator,
    source: *const Source,
) Allocator.Error![]const Reference {
    var names: Names = .{ .arena = arena, .source = source };
    for (source.tree.nodes) |node| try names.bindAllOf(node);
    for (source.tree.nodes) |node| try names.referToAllOf(node);
    return names.references.items;
}

/// Where a name has a meaning, and what it means there.
const Binder = struct {
    scope: base.Region,

    /// Where in its scope the name means something else. A member that isn't a function can't refer
    /// to itself, so in its own definition its name is another's.
    exception: ?base.Region = null,
    meaning: Meaning,

    const Meaning = union(enum) {
        member: Member,

        /// Bound inside a definition, as an argument is.
        local,

        /// Defined more than once in one place.
        unclear,
    };

    fn isSeenFrom(binder: Binder, region: base.Region) bool {
        if (binder.exception) |exception| if (isWithin(region, exception)) return false;
        return isWithin(region, binder.scope);
    }
};

const Names = struct {
    arena: Allocator,
    source: *const Source,
    binders: std.StringHashMapUnmanaged(std.ArrayList(Binder)) = .empty,
    references: std.ArrayList(Reference) = .empty,

    /// Binds the names that a node itself gives a meaning, and not those of the nodes in it.
    fn bindAllOf(names: *Names, node: Tree.Node) Allocator.Error!void {
        const ast = names.source.ast;
        switch (node.syntax) {
            .statement => |index| switch (ast.store.getStatement(index)) {
                .@"var" => |variable| try names.bind(variable.name, node),
                .type_decl, .type_anno => {
                    const name = names.source.tree.nameOf(ast.store.getStatement(index));
                    try names.bind(name orelse return, node);
                },
                else => {},
            },
            .pattern => |index| switch (ast.store.getPattern(index)) {
                inline .ident, .var_ident => |identifier| {
                    try names.bind(identifier.ident_tok, node);
                },
                .as => |named| try names.bind(named.name, node),
                .list_rest => |rest| try names.bind(rest.name orelse return, node),
                .record => |record| {
                    for (ast.store.patternRecordFieldSlice(record.fields)) |field_index| {
                        const field = ast.store.getPatternRecordField(field_index);
                        if (field.value != null) continue;
                        try names.bind(field.name orelse continue, node);
                    }
                },
                .string => |string| {
                    for (ast.store.patternStringPartSlice(string.parts)) |part| {
                        switch (ast.store.getPatternStringPart(part)) {
                            .text => {},
                            .capture => |capture| {
                                try names.bind(capture.name orelse continue, node);
                            },
                        }
                    }
                },
                else => {},
            },
            .expression, .type_annotation => {},
        }
    }

    fn bind(names: *Names, token: Ast.Token.Idx, node: Tree.Node) Allocator.Error!void {
        const binder = names.binderOf(node) orelse return;
        const entry = try names.binders.getOrPutValue(
            names.arena,
            names.source.ast.resolve(token),
            .empty,
        );
        if (binder.meaning == .member) {
            for (entry.value_ptr.items) |*other| {
                if (other.meaning == .local or !std.meta.eql(other.scope, binder.scope)) continue;
                if (names.isAnnotation(binder)) return;
                if (names.isAnnotation(other.*)) other.* = binder else other.meaning = .unclear;
                return;
            }
        }
        try entry.value_ptr.append(names.arena, binder);
    }

    /// What a pattern or a statement makes of the names it binds. Null for a local annotation,
    /// which only goes with the definition below it.
    fn binderOf(names: *const Names, node: Tree.Node) ?Binder {
        const tree = &names.source.tree;
        const store = &names.source.ast.store;
        var binding = node;
        while (binding.syntax == .pattern) binding = tree.parentOf(binding) orelse return null;
        switch (binding.syntax) {
            .statement => |index| {
                const statement = store.getStatement(index);
                switch (statement) {
                    .@"for" => |loop| return names.localIn(loop.body),
                    else => {},
                }
                const parent = tree.parentOf(binding);
                switch (binding.place) {
                    .top_level, .type_block => return .{
                        .scope = if (parent) |block| block.region else whole_file,
                        .exception = if (statement == .decl and
                            store.getExpr(statement.decl.body) != .lambda) binding.region else null,
                        .meaning = .{ .member = .{
                            .statement = index,
                            .block = if (parent) |block| block.syntax.statement else null,
                        } },
                    },
                    .header, .block, .function_body => {},
                }
                if (statement == .type_anno) return null;
                var scope = (parent orelse return null).region;

                // A local name has its meaning from its definition on.
                if (statement != .type_decl) scope.start = binding.region.start;
                return .{ .scope = scope, .meaning = .local };
            },
            .expression => |index| switch (store.getExpr(index)) {
                .for_expr => |loop| return names.localIn(loop.body),
                .match => |match| {
                    for (store.matchBranchSlice(match.branches)) |branch| {
                        const region = names.source.regionOf(store.getBranch(branch).region);
                        if (!isWithin(node.region, region)) continue;
                        return .{ .scope = region, .meaning = .local };
                    }
                    return null;
                },
                else => return .{ .scope = binding.region, .meaning = .local },
            },
            .pattern, .type_annotation => return null,
        }
    }

    fn localIn(names: *const Names, body: Ast.Expr.Idx) Binder {
        const region = names.source.ast.store.getExpr(body).to_tokenized_region();
        return .{ .scope = names.source.regionOf(region), .meaning = .local };
    }

    fn isAnnotation(names: *const Names, binder: Binder) bool {
        return switch (binder.meaning) {
            .member => |member| names.source.ast.store.getStatement(member.statement) == .type_anno,
            .local, .unclear => false,
        };
    }

    /// Adds what a node itself refers to, and not what the nodes in it do.
    fn referToAllOf(names: *Names, node: Tree.Node) Allocator.Error!void {
        const ast = names.source.ast;
        if (node.place == .header) return;
        switch (node.syntax) {
            .expression => |index| switch (ast.store.getExpr(index)) {
                .ident => |identifier| try names.refer(node, .{
                    .qualifiers = identifier.qualifiers,
                    .last = identifier.token,
                }),
                .tag => |tag| if (tag.qualifiers.span.len > 0) try names.refer(node, .{
                    .qualifiers = tag.qualifiers,
                    .last = tag.token,
                }),
                inline .nominal_record, .nominal_apply => |built| {
                    const mapper = ast.store.getExpr(built.mapper);

                    // One with qualifiers refers to its type by itself.
                    if (mapper != .tag or mapper.tag.qualifiers.span.len > 0) return;
                    try names.refer(node, .{
                        .qualifiers = mapper.tag.qualifiers,
                        .last = mapper.tag.token,
                    });
                },
                inline .record, .record_builder => |record| {
                    for (ast.store.recordFieldSlice(record.fields)) |field_index| {
                        const field = ast.store.getRecordField(field_index);
                        if (field.value != .punned) continue;
                        try names.refer(node, .{ .last = field.name });
                    }
                },
                else => {},
            },
            .pattern => |index| switch (ast.store.getPattern(index)) {
                .tag => |tag| if (tag.backing_value or tag.qualifiers.span.len > 0) {
                    try names.refer(node, .{ .qualifiers = tag.qualifiers, .last = tag.tag_tok });
                },
                else => {},
            },
            .type_annotation => |index| switch (ast.store.getTypeAnno(index)) {
                .ty => |named| try names.refer(node, .{
                    .qualifiers = named.qualifiers,
                    .last = named.token,
                }),
                else => {},
            },
            .statement => {},
        }
    }

    /// A name with the types, or the package, that it's reached through.
    const Path = struct {
        qualifiers: ?Ast.Token.Span = null,
        last: Ast.Token.Idx,
    };

    fn refer(names: *Names, node: Tree.Node, path: Path) Allocator.Error!void {
        const ast = names.source.ast;
        const qualifiers = if (path.qualifiers) |span| ast.store.tokenSlice(span) else &.{};
        const first = ast.resolve(if (qualifiers.len > 0) qualifiers[0] else path.last);

        // A lowercase one is a package, as in `json.Parser`.
        if (qualifiers.len > 0 and !std.ascii.isUpper(first[0])) return;
        var member = names.memberSeenFrom(node.region, first) orelse return;
        try names.references.append(names.arena, .{ .region = node.region, .target = member });
        for (1..qualifiers.len + 1) |position| {
            if (qualifiers.len == 0) break;
            const token = if (position < qualifiers.len) qualifiers[position] else path.last;
            const name = std.mem.trimStart(u8, ast.resolve(token), ".");
            member = names.memberOf(member.statement, name) orelse return;
            try names.references.append(names.arena, .{ .region = node.region, .target = member });
        }
    }

    fn memberSeenFrom(names: *const Names, region: base.Region, name: []const u8) ?Member {
        const binders = names.binders.get(name) orelse return null;
        var nearest: ?Binder = null;
        for (binders.items) |binder| {
            if (!binder.isSeenFrom(region)) continue;
            if (nearest) |other| if (!isWithin(binder.scope, other.scope)) continue;
            nearest = binder;
        }
        return switch ((nearest orelse return null).meaning) {
            .member => |member| member,
            .local, .unclear => null,
        };
    }

    /// What the block of a type calls `name`.
    fn memberOf(names: *const Names, block: Ast.Statement.Idx, name: []const u8) ?Member {
        const binders = names.binders.get(name) orelse return null;
        for (binders.items) |binder| switch (binder.meaning) {
            .member => |member| if (member.block == block) return member,
            .local, .unclear => {},
        };
        return null;
    }
};

const whole_file: base.Region = .from_raw_offsets(0, std.math.maxInt(u32));

fn isWithin(inner: base.Region, outer: base.Region) bool {
    return outer.start.offset <= inner.start.offset and inner.end.offset <= outer.end.offset;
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

test "an argument comes with the body of its own lambda" {
    const text =
        \\outer = |item| [|other| item]
        \\
    ;
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());

    const name = source.tree.nodes[source.tree.nodes.len - 1];
    const argument = (bindingOf(&source, name, "item") orelse
        return error.TestExpectedEqual).argument;
    const body = source.ast.store.getExpr(argument.body).to_tokenized_region();
    try std.testing.expectEqualStrings("[|other| item]", source.textOf(source.regionOf(body)));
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

/// Fails unless `text` refers to members as `expected` says: one `line: name -> line` for each, the
/// last being the line of the member.
fn expectReferences(text: []const u8, expected: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), "Example.roc", text);
    try std.testing.expect(!source.hasSyntaxErrors());

    var found: std.Io.Writer.Allocating = .init(arena.allocator());
    for (try references(arena.allocator(), &source)) |reference| {
        const statement = source.ast.store.getStatement(reference.target.statement);
        const target = source.regionOf(statement.to_tokenized_region());
        try found.writer.print("{d}: {s} -> {d}\n", .{
            source.positionOf(reference.region).line,
            source.textOf(reference.region),
            source.positionOf(target).line,
        });
    }
    try std.testing.expectEqualStrings(expected, found.written());
}

test "a name refers to the nearest member, and a local one to none" {
    try expectReferences(
        \\size = 1
        \\
        \\part = match size {
        \\    size => size
        \\    _ => size
        \\}
        \\
        \\each = |items| {
        \\    for size in [size] {
        \\        dbg size
        \\    }
        \\}
        \\
        \\local = || {
        \\    before = size
        \\    size = 2
        \\    size + before
        \\}
        \\
        \\Shop :: [].{
        \\    size = size * 2
        \\    run = |count| if (count == size) 0 else run(size)
        \\}
        \\
    ,
        \\3: size -> 1
        \\5: size -> 1
        \\9: size -> 1
        \\15: size -> 1
        \\21: size -> 1
        \\22: size -> 21
        \\22: run -> 22
        \\22: size -> 21
        \\
    );
}

test "a path refers to each type in it and to the member at its end" {
    try expectReferences(
        \\import json.Shop
        \\Shop :: [].{
        \\    Shelf := [Low].{
        \\        top : Shelf
        \\        top = Shop.Shelf.Low
        \\    }
        \\    best = Shop.Shelf.top
        \\    worst = Shelf.bottom
        \\    other : json.Shop.Shelf
        \\}
        \\
        \\twice = 1
        \\
        \\twice = 2
        \\
        \\twice = 3
        \\
        \\after = twice
        \\
    ,
        \\4: Shelf -> 3
        \\5: Shop.Shelf.Low -> 2
        \\5: Shop.Shelf.Low -> 3
        \\7: Shop.Shelf.top -> 2
        \\7: Shop.Shelf.top -> 3
        \\7: Shop.Shelf.top -> 5
        \\8: Shelf.bottom -> 3
        \\
    );
}
