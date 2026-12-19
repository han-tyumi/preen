//! Every statement, expression, pattern and type annotation in a file, at any depth, so a rule can
//! ask for the ones it's about.
//!
//!     var expressions = pass.source.tree.every(.expression);
//!     while (expressions.next()) |expression| switch (expression.value) { … }

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");
const Ast = parse.AST;

const Source = @import("Source.zig");

const Tree = @This();

ast: *const Ast,

/// In the order of the file, each node before the nodes inside it.
nodes: []const Node,

pub const Kind = enum { statement, expression, pattern, type_annotation };

/// A node as the compiler's store names it.
pub const Syntax = union(Kind) {
    statement: Ast.Statement.Idx,
    expression: Ast.Expr.Idx,
    pattern: Ast.Pattern.Idx,
    type_annotation: Ast.TypeAnno.Idx,
};

/// What a node is in, taking the innermost of these.
pub const Place = enum {
    /// The `app`, `platform`, `package` or `module` header.
    header,

    /// The file itself, so a statement here is a top-level one.
    top_level,

    /// A type's `.{ }` block.
    type_block,

    /// A `{ }` block that isn't in a function, such as an `expect`'s or a constant's.
    block,

    /// What a lambda gives, at any depth. Its arguments are outside it.
    function_body,
};

pub const Node = struct {
    syntax: Syntax,
    region: base.Region,

    /// The node this one is in, or null for a top-level statement and a header's nodes. A match's
    /// branch, a record's field, a `where` clause and a type's name aren't nodes: what's in them
    /// is in the match, the record or the statement they're part of.
    parent: ?Index,

    /// How many nodes this one is in.
    depth: u32,
    place: Place,

    /// Where a node is in `Tree.nodes`.
    pub const Index = enum(u32) { _ };
};

/// What the compiler's store holds for a node of a kind.
pub fn Value(comptime kind: Kind) type {
    return switch (kind) {
        .statement => Ast.Statement,
        .expression => Ast.Expr,
        .pattern => Ast.Pattern,
        .type_annotation => Ast.TypeAnno,
    };
}

/// Goes through every node of one kind, in the order of the file.
pub fn Every(comptime kind: Kind) type {
    return struct {
        tree: *const Tree,
        position: usize = 0,

        const Self = @This();

        pub const Found = struct { node: Node, value: Value(kind) };

        pub fn next(every_node: *Self) ?Found {
            const tree = every_node.tree;
            while (every_node.position < tree.nodes.len) {
                const node = tree.nodes[every_node.position];
                every_node.position += 1;
                if (node.syntax != kind) continue;
                const index = @field(node.syntax, @tagName(kind));
                return .{ .node = node, .value = valueOf(tree.ast, kind, index) };
            }
            return null;
        }
    };
}

/// Goes from a node's parent up to the top-level statement it's in.
pub const Ancestors = struct {
    tree: *const Tree,
    node: Node,

    pub fn next(ancestors: *Ancestors) ?Node {
        ancestors.node = ancestors.tree.parentOf(ancestors.node) orelse return null;
        return ancestors.node;
    }
};

/// Goes through every function that has a type annotation at the top level or in a type's block.
pub const Signatures = struct {
    statements: Every(.statement),

    pub const Signature = struct {
        name: Ast.Token.Idx,
        arguments: []const Ast.TypeAnno.Idx,
    };

    pub fn next(remaining: *Signatures) ?Signature {
        const tree = remaining.statements.tree;
        while (remaining.statements.next()) |statement| {
            switch (statement.node.place) {
                .top_level, .type_block => {},
                .header, .block, .function_body => continue,
            }
            const annotation = switch (statement.value) {
                .type_anno => |annotation| annotation,
                else => continue,
            };
            switch (tree.typeWithoutParentheses(annotation.anno)) {
                .@"fn" => |function| return .{
                    .name = annotation.name,
                    .arguments = tree.ast.store.typeAnnoSlice(function.args),
                },
                else => {},
            }
        }
        return null;
    }
};

/// Reads the tree of a file, which must outlive this one. A file with syntax errors has a tree
/// too, with `malformed` nodes where the parser gave up.
pub fn init(allocator: Allocator, ast: *const Ast) Allocator.Error!Tree {
    var walk: Walk = .{ .allocator = allocator, .ast = ast };
    return .{ .ast = ast, .nodes = try walk.run() };
}

pub fn deinit(tree: *Tree, allocator: Allocator) void {
    allocator.free(tree.nodes);
    tree.* = undefined;
}

pub fn every(tree: *const Tree, comptime kind: Kind) Every(kind) {
    return .{ .tree = tree };
}

pub fn parentOf(tree: *const Tree, node: Node) ?Node {
    const parent = node.parent orelse return null;
    return tree.nodes[@backingInt(parent)];
}

pub fn ancestorsOf(tree: *const Tree, node: Node) Ancestors {
    return .{ .tree = tree, .node = node };
}

pub fn signatures(tree: *const Tree) Signatures {
    return .{ .statements = tree.every(.statement) };
}

/// What a definition, a type or a type annotation names. Null for any other statement, and for a
/// definition that takes a value apart.
pub fn nameOf(tree: *const Tree, statement: Ast.Statement) ?Ast.Token.Idx {
    switch (statement) {
        .decl => |definition| return switch (tree.ast.store.getPattern(definition.pattern)) {
            .ident => |identifier| identifier.ident_tok,
            else => null,
        },
        .type_anno => |annotation| return annotation.name,
        .type_decl => |declaration| {
            if (tree.ast.store.getTypeHeader(declaration.header)) |header| {
                return header.name;
            } else |err| switch (err) {
                // The name didn't parse.
                error.MalformedNode => return null,
            }
        },
        else => return null,
    }
}

/// Whether `definition` is the value that `previous`, the statement before it, gives the type of.
pub fn isAnnotatedBy(tree: *const Tree, definition: Ast.Statement, previous: Ast.Statement) bool {
    if (definition != .decl or previous != .type_anno) return false;
    const name = tree.nameOf(definition) orelse return false;
    return std.mem.eql(u8, tree.ast.resolve(name), tree.ast.resolve(previous.type_anno.name));
}

/// The statement after another, in the same file or block.
pub fn statementAfter(tree: *const Tree, statement: Node.Index) ?Node {
    const position = @backingInt(statement);
    const depth = tree.nodes[position].depth;
    for (tree.nodes[position + 1 ..]) |node| {
        if (node.depth <= depth) return if (node.depth == depth) node else null;
    }
    return null;
}

/// A type with the parentheses around it, which only group it.
pub fn withParentheses(tree: *const Tree, annotation: Node) Node {
    var outer = annotation;
    while (tree.parentOf(outer)) |parent| {
        const is_group = switch (parent.syntax) {
            .type_annotation => |index| tree.ast.store.getTypeAnno(index) == .parens,
            .statement, .expression, .pattern => false,
        };
        if (!is_group) break;
        outer = parent;
    }
    return outer;
}

/// A type without the parentheses around it, which only group it.
pub fn typeWithoutParentheses(tree: *const Tree, annotation: Ast.TypeAnno.Idx) Ast.TypeAnno {
    var inner = tree.ast.store.getTypeAnno(annotation);
    while (inner == .parens) inner = tree.ast.store.getTypeAnno(inner.parens.anno);
    return inner;
}

fn valueOf(
    ast: *const Ast,
    comptime kind: Kind,
    index: @FieldType(Syntax, @tagName(kind)),
) Value(kind) {
    return switch (kind) {
        .statement => ast.store.getStatement(index),
        .expression => ast.store.getExpr(index),
        .pattern => ast.store.getPattern(index),
        .type_annotation => ast.store.getTypeAnno(index),
    };
}

/// The one pass that fills a tree. It keeps the nodes still to visit in a list instead of calling
/// itself, so a deeply nested file can't run out of stack.
const Walk = struct {
    allocator: Allocator,
    ast: *const Ast,
    nodes: std.ArrayList(Node) = .empty,

    /// The nodes still to visit, the next one last. Their `region` isn't known yet.
    pending: std.ArrayList(Node) = .empty,

    /// What the nodes being added are in.
    parent: ?Node.Index = null,
    depth: u32 = 0,
    place: Place = .header,

    fn run(walk: *Walk) Allocator.Error![]const Node {
        defer walk.pending.deinit(walk.allocator);
        errdefer walk.nodes.deinit(walk.allocator);

        const file = walk.ast.store.getFile();
        try walk.addHeader(walk.ast.store.getHeader(file.header));
        walk.place = .top_level;
        try walk.addStatements(file.statements);
        std.mem.reverse(Node, walk.pending.items);

        while (walk.pending.pop()) |pending| {
            const first_child = walk.pending.items.len;
            walk.parent = @fromBackingInt(@intCast(walk.nodes.items.len));
            walk.depth = pending.depth + 1;
            walk.place = pending.place;
            const region = switch (pending.syntax) {
                .statement => |index| try walk.visitStatement(walk.ast.store.getStatement(index)),
                .expression => |index| try walk.visitExpression(walk.ast.store.getExpr(index)),
                .pattern => |index| try walk.visitPattern(walk.ast.store.getPattern(index)),
                .type_annotation => |index| try walk.visitType(walk.ast.store.getTypeAnno(index)),
            };
            std.mem.reverse(Node, walk.pending.items[first_child..]);

            var node = pending;
            node.region = walk.regionOf(region);
            try walk.nodes.append(walk.allocator, node);
        }
        return walk.nodes.toOwnedSlice(walk.allocator);
    }

    fn addHeader(walk: *Walk, header: Ast.Header) Allocator.Error!void {
        switch (header) {
            // `platform_idx` and `roc_version` are entries of `packages`, so they're in it already.
            inline .app, .package => |project| try walk.addPackages(project.packages),
            .platform => |platform| {
                for (walk.ast.store.requiresEntrySlice(platform.requires_entries)) |entry| {
                    try walk.add(.{
                        .type_annotation = walk.ast.store.getRequiresEntry(entry).type_anno,
                    });
                }
                try walk.addPackages(platform.packages);
            },
            .module, .hosted, .type_module, .default_app, .malformed => {},
        }
    }

    fn addPackages(walk: *Walk, packages: Ast.Collection.Idx) Allocator.Error!void {
        try walk.addFields(.{ .span = walk.ast.store.getCollection(packages).span });
    }

    fn visitStatement(
        walk: *Walk,
        statement: Ast.Statement,
    ) Allocator.Error!Ast.TokenizedRegion {
        switch (statement) {
            .decl => |definition| {
                try walk.add(.{ .pattern = definition.pattern });
                try walk.add(.{ .expression = definition.body });
            },
            .@"var" => |variable| {
                if (variable.body) |body| try walk.add(.{ .expression = body });
            },
            inline .expr, .crash, .dbg, .@"return" => |holder| {
                try walk.add(.{ .expression = holder.expr });
            },
            .expect => |expectation| try walk.add(.{ .expression = expectation.body }),
            .@"for" => |loop| {
                try walk.add(.{ .pattern = loop.patt });
                try walk.add(.{ .expression = loop.expr });
                try walk.add(.{ .expression = loop.body });
            },
            .@"while" => |loop| {
                try walk.add(.{ .expression = loop.cond });
                try walk.add(.{ .expression = loop.body });
            },
            .type_decl => |declaration| {
                // A where alias is `a.Name(b) : where […]`, with its type variable first.
                const is_where_alias = declaration.kind == .where_alias;
                if (is_where_alias) try walk.add(.{ .type_annotation = declaration.anno });
                if (walk.ast.store.getTypeHeader(declaration.header)) |header| {
                    try walk.addTypes(header.args);
                } else |err| switch (err) {
                    // The name didn't parse, so it has no type variables to visit.
                    error.MalformedNode => {},
                }
                if (!is_where_alias) try walk.add(.{ .type_annotation = declaration.anno });
                if (declaration.where) |where| try walk.addWhere(where);
                if (declaration.associated) |associated| {
                    walk.place = .type_block;
                    try walk.addStatements(associated.statements);
                }
            },
            .type_anno => |annotation| {
                try walk.add(.{ .type_annotation = annotation.anno });
                if (annotation.where) |where| try walk.addWhere(where);
            },
            .@"break", .import, .file_import, .malformed => {},
        }
        return statement.to_tokenized_region();
    }

    fn visitExpression(walk: *Walk, expression: Ast.Expr) Allocator.Error!Ast.TokenizedRegion {
        switch (expression) {
            inline .string,
            .multiline_string,
            .typed_string,
            .typed_multiline_string,
            => |string| try walk.addExpressions(string.parts),
            inline .list, .tuple => |collection| try walk.addExpressions(collection.items),
            .record => |record| {
                if (record.ext) |extended| try walk.add(.{ .expression = extended });
                try walk.addFields(record.fields);
            },
            .record_builder => |builder| {
                try walk.addFields(builder.fields);
                try walk.add(.{ .expression = builder.mapper });
            },
            .nominal_record => |record| {
                try walk.add(.{ .expression = record.mapper });
                try walk.add(.{ .expression = record.backing });
            },
            .nominal_apply => |apply| {
                try walk.add(.{ .expression = apply.mapper });
                try walk.addExpressions(apply.args);
            },
            .lambda => |lambda| {
                for (walk.ast.store.patternSlice(lambda.args)) |argument| {
                    try walk.add(.{ .pattern = argument });
                }
                walk.place = .function_body;
                try walk.add(.{ .expression = lambda.body });
            },
            .apply => |apply| {
                try walk.add(.{ .expression = apply.@"fn" });
                try walk.addExpressions(apply.args);
            },
            .field_access => |access| try walk.add(.{ .expression = access.receiver }),
            .method_call => |call| {
                try walk.add(.{ .expression = call.receiver });
                try walk.addExpressions(call.args);
            },
            inline .arrow_call, .bin_op => |operation| {
                try walk.add(.{ .expression = operation.left });
                try walk.add(.{ .expression = operation.right });
            },
            inline .tuple_access,
            .suffix_single_question,
            .unary_op,
            .dbg,
            .crash,
            .@"return",
            => |holder| try walk.add(.{ .expression = holder.expr }),
            .if_then_else => |branches| {
                try walk.add(.{ .expression = branches.condition });
                try walk.add(.{ .expression = branches.then });
                try walk.add(.{ .expression = branches.@"else" });
            },
            .if_without_else => |branch| {
                try walk.add(.{ .expression = branch.condition });
                try walk.add(.{ .expression = branch.then });
            },
            .match => |match| {
                try walk.add(.{ .expression = match.expr });
                for (walk.ast.store.matchBranchSlice(match.branches)) |branch_index| {
                    const branch = walk.ast.store.getBranch(branch_index);
                    try walk.add(.{ .pattern = branch.pattern });
                    if (branch.guard) |guard| try walk.add(.{ .expression = guard });
                    try walk.add(.{ .expression = branch.body });
                }
            },
            .block => |block| {
                if (walk.place != .function_body) walk.place = .block;
                try walk.addStatements(block.statements);
            },
            .for_expr => |loop| {
                try walk.add(.{ .pattern = loop.patt });
                try walk.add(.{ .expression = loop.expr });
                try walk.add(.{ .expression = loop.body });
            },
            .int,
            .frac,
            .typed_int,
            .typed_frac,
            .single_quote,
            .string_part,
            .tag,
            .record_updater,
            .ident,
            .ellipsis,
            .@"break",
            .malformed,
            => {},
        }
        return expression.to_tokenized_region();
    }

    fn visitPattern(walk: *Walk, pattern: Ast.Pattern) Allocator.Error!Ast.TokenizedRegion {
        switch (pattern) {
            .tag => |tag| try walk.addPatterns(tag.args),
            .record => |record| {
                for (walk.ast.store.patternRecordFieldSlice(record.fields)) |field| {
                    const value = walk.ast.store.getPatternRecordField(field).value orelse continue;
                    try walk.add(.{ .pattern = value });
                }
            },
            inline .list, .tuple, .alternatives => |collection| {
                try walk.addPatterns(collection.patterns);
            },
            .as => |named| try walk.add(.{ .pattern = named.pattern }),
            .ident,
            .var_ident,
            .int,
            .frac,
            .typed_int,
            .typed_frac,
            .string,
            .single_quote,
            .list_rest,
            .underscore,
            .malformed,
            => {},
        }
        return pattern.to_tokenized_region();
    }

    fn visitType(walk: *Walk, annotation: Ast.TypeAnno) Allocator.Error!Ast.TokenizedRegion {
        switch (annotation) {
            .apply => |apply| try walk.addTypes(apply.args),
            .tag_union => |tag_union| {
                try walk.addTypes(tag_union.tags);
                try walk.addExtension(tag_union.ext);
            },
            .tuple => |tuple| try walk.addTypes(tuple.annos),
            .record => |record| {
                for (walk.ast.store.annoRecordFieldSlice(record.fields)) |field_index| {
                    const field = walk.ast.store.getAnnoRecordField(field_index) catch |err| {
                        switch (err) {
                            // The field didn't parse, so it has no type to visit.
                            error.MalformedNode => continue,
                        }
                    };
                    try walk.add(.{ .type_annotation = field.ty });
                    if (field.default_value) |value| try walk.add(.{ .expression = value });
                }
                try walk.addExtension(record.ext);
            },
            .@"fn" => |function| {
                try walk.addTypes(function.args);
                try walk.add(.{ .type_annotation = function.ret });
            },
            .parens => |parentheses| try walk.add(.{ .type_annotation = parentheses.anno }),
            .ty_var, .underscore_type_var, .underscore, .ty, .malformed => {},
        }
        return annotation.to_tokenized_region();
    }

    fn addExtension(walk: *Walk, extension: Ast.TypeAnno.Ext) Allocator.Error!void {
        switch (extension) {
            .named => |named| try walk.add(.{ .type_annotation = named.anno }),
            .closed, .open => {},
        }
    }

    fn addWhere(walk: *Walk, where: Ast.Collection.Idx) Allocator.Error!void {
        const clauses: Ast.WhereClause.Span = .{ .span = walk.ast.store.getCollection(where).span };
        for (walk.ast.store.whereClauseSlice(clauses)) |clause| {
            switch (walk.ast.store.getWhereClause(clause)) {
                .mod_method => |method| try walk.add(.{ .type_annotation = method.anno }),
                .mod_alias => |constraint| try walk.add(.{ .type_annotation = constraint.alias }),
                .malformed => {},
            }
        }
    }

    fn addFields(walk: *Walk, fields: Ast.RecordField.Span) Allocator.Error!void {
        for (walk.ast.store.recordFieldSlice(fields)) |field| {
            switch (walk.ast.store.getRecordField(field).value) {
                .supplied => |value| try walk.add(.{ .expression = value }),
                .punned, .unset => {},
            }
        }
    }

    fn addStatements(walk: *Walk, statements: Ast.Statement.Span) Allocator.Error!void {
        for (walk.ast.store.statementSlice(statements)) |statement| {
            try walk.add(.{ .statement = statement });
        }
    }

    fn addExpressions(walk: *Walk, expressions: Ast.Expr.Span) Allocator.Error!void {
        for (walk.ast.store.exprSlice(expressions)) |expression| {
            try walk.add(.{ .expression = expression });
        }
    }

    fn addPatterns(walk: *Walk, patterns: Ast.Pattern.Span) Allocator.Error!void {
        for (walk.ast.store.patternSlice(patterns)) |pattern| try walk.add(.{ .pattern = pattern });
    }

    fn addTypes(walk: *Walk, annotations: Ast.TypeAnno.Span) Allocator.Error!void {
        for (walk.ast.store.typeAnnoSlice(annotations)) |annotation| {
            try walk.add(.{ .type_annotation = annotation });
        }
    }

    fn add(walk: *Walk, syntax: Syntax) Allocator.Error!void {
        try walk.pending.append(walk.allocator, .{
            .syntax = syntax,
            .region = undefined,
            .parent = walk.parent,
            .depth = walk.depth,
            .place = walk.place,
        });
    }

    fn regionOf(walk: *Walk, region: Ast.TokenizedRegion) base.Region {
        return @constCast(walk.ast).tokenizedRegionToRegion(region);
    }
};

/// Files with every variant of `Statement`, `Expr`, `Pattern` and `TypeAnno` the parser makes, and
/// every header that has nodes in it.
const every_variant = [_][]const u8{
    \\import Json
    \\import "users.json" as data : Str
    \\
    \\a.Encodes(fmt) : where [a.encode : a, fmt -> fmt, fmt.finish : fmt -> Str]
    \\
    \\Wrapper(item) := [Wrapped(item), Empty, ..].{
    \\    unwrap : Wrapper(item), (_, _named) -> Try(item, [Missing, ..others]) where [item.Encodes]
    \\    unwrap = |wrapper, (_, _)| match wrapper {
    \\        Wrapped(item) if !item.is_known() and True => Ok(item)
    \\        Wrapper.Empty | Wrapped(_) => Err(Missing)
    \\    }
    \\}
    \\
    \\Config : { name : (Str), retries ?: U8 ?? 1 + 2, ..rest }
    \\
    \\classify = |value, var $count, [first, .. as others], { name, size: Big(size), .. }| {
    \\    var $total = 0x10
    \\    var $later : U64
    \\    for item in others { $total = $total + item }
    \\    while $total > 2.5 { break }
    \\    expect $total == 1
    \\    dbg $total
    \\    if value.is_empty() return crash "no ${name} in ${others.len().to_str()}"
    \\    _ = break
    \\    named = match value {
    \\        1 | 2.5 | 3.U64 | 4.5.F32 | 'a' => -1.U64
    \\        "a ${start} b" => 2.5.F32
    \\        (Wrapper.(inner) as whole) => { ..whole, inner, size: _, count: inner.0 }
    \\    }
    \\    looped = |items| for item in items { dbg item }
    \\    streamed! = |items| for! item in items { dbg item }
    \\    tried = named.width(value.?size, [2, 3])? ?? 'b'
    \\    piped = value |> Str.concat("a")
    \\    chained = value |> name.join(looped)
    \\    built = { left: streamed!(1), right: tried }.Pair
    \\    shown = dbg "typed".Label
    \\    ...
    \\    return tried
    \\    crash "done"
    \\}
    \\
    \\pair = Pair.{ left: if True "a" else "b", right: Wrapper.(1) }
    \\
    \\both = (1, 2)
    \\
    \\lines =
    \\    \\first ${pair.left}
    \\    \\second
    \\
    \\typed_lines =
    \\    \\third
    \\    .Label
    \\
    ,
    \\app [main!] { pf: platform "../platform/main.roc", roc: "0.1.0", json: "json.tar.zst" }
    \\
    \\main! = |_| Ok({})
    \\
    ,
    \\package [Json] { other: "other.tar.zst" }
    \\
    ,
    \\platform "host"
    \\    requires { [Model : model] for main : { init! : () => model, render : model -> Str } }
    \\    exposes [Json]
    \\    packages { json: "json.tar.zst" }
    \\    provides { "roc_main": main_for_host! }
    \\    hosted { "roc_line": Stdout.line! }
    \\    targets: { x64musl: { inputs: ["crt1.o", app], output: Exe } }
    \\
    \\main_for_host! : () => {}
    \\main_for_host! = || main.init!()
    \\
    ,
};

/// What no file without syntax errors has.
fn isNeverMade(variant: []const u8) bool {
    // The parser has no syntax for `record_updater`, though the tree has a place for it.
    return std.mem.eql(u8, variant, "malformed") or std.mem.eql(u8, variant, "record_updater");
}

test "every variant the parser makes is in the tree" {
    var visited: [@typeInfo(Kind).@"enum".field_names.len]std.StringHashMapUnmanaged(void) =
        @splat(.empty);
    defer for (&visited) |*names| names.deinit(std.testing.allocator);
    for (every_variant) |text| {
        var source: Source = try .init(std.testing.allocator, "Example.roc", text);
        defer source.deinit(std.testing.allocator);
        try std.testing.expect(!source.hasSyntaxErrors());
        inline for (comptime std.enums.values(Kind)) |kind| {
            var nodes = source.tree.every(kind);
            while (nodes.next()) |found| {
                const names = &visited[@backingInt(kind)];
                try names.put(std.testing.allocator, @tagName(found.value), {});
            }
        }
    }
    inline for (comptime std.enums.values(Kind)) |kind| {
        inline for (@typeInfo(Value(kind)).@"union".field_names) |variant| {
            errdefer std.debug.print("no {s} is a `{s}`\n", .{ @tagName(kind), variant });
            const is_visited = visited[@backingInt(kind)].contains(variant);
            try std.testing.expectEqual(!isNeverMade(variant), is_visited);
        }
    }
}

test "every node the parser stored is in the tree once" {
    for (every_variant) |text| try expectEveryNodeOnce(text);
    try expectEveryNodeOnce(@embedFile("Builtin.roc"));
}

/// Compares the tree with the list the compiler's parser keeps every node it made in, which says
/// what kind each is but not where it's used. No file without syntax errors has a node of the
/// tree's kinds that its root doesn't lead to, so the two are exactly equal.
fn expectEveryNodeOnce(text: []const u8) !void {
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());

    const tags = source.ast.store.nodes.field(.tag);
    const visits = try std.testing.allocator.alloc(usize, tags.len);
    defer std.testing.allocator.free(visits);
    @memset(visits, 0);
    for (source.tree.nodes) |node| {
        const stored = switch (node.syntax) {
            inline else => |index| @backingInt(index),
        };
        try std.testing.expect(kindsOf(tags[stored]).contains(node.syntax));
        visits[stored] += 1;
    }
    for (tags, visits) |tag, count| {
        errdefer std.debug.print("a `{s}` is visited {d} times\n", .{ @tagName(tag), count });
        try std.testing.expect(tag != .malformed);
        try std.testing.expectEqual(@intFromBool(!kindsOf(tag).eql(.empty)), count);
    }
}

test "nodes are in the order of the file, each inside its parent" {
    for (every_variant) |text| try expectInOrder(text);
    try expectInOrder(@embedFile("Builtin.roc"));
}

fn expectInOrder(text: []const u8) !void {
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);

    // Where the last node at each depth ends, for the nodes the current one is next to or in.
    var ends: std.ArrayList(u32) = .empty;
    defer ends.deinit(std.testing.allocator);
    for (source.tree.nodes) |node| {
        errdefer std.debug.print("{s}\n", .{source.textOf(node.region)});
        if (node.depth < ends.items.len) {
            try std.testing.expect(ends.items[node.depth] <= node.region.start.offset);
            ends.shrinkRetainingCapacity(node.depth);
        }
        try std.testing.expectEqual(node.depth, ends.items.len);
        try ends.append(std.testing.allocator, node.region.end.offset);

        const parent = source.tree.parentOf(node) orelse {
            try std.testing.expectEqual(0, node.depth);
            continue;
        };
        try std.testing.expectEqual(parent.depth + 1, node.depth);
        try std.testing.expect(parent.region.start.offset <= node.region.start.offset);
        try std.testing.expect(node.region.end.offset <= parent.region.end.offset);
    }
}

test "a node knows its text, its place and what it's in" {
    const text =
        \\app [main!] { pf: platform "header_text" }
        \\
        \\top = at_top
        \\
        \\expect {
        \\    constant = in_block
        \\    constant == top
        \\}
        \\
        \\Util := [].{
        \\    member = in_type
        \\    run = |argument| {
        \\        Inner := [].{ nested = in_inner_type }
        \\        result = [in_function]
        \\        result
        \\    }
        \\}
        \\
    ;
    const Expected = struct { text: []const u8, place: Place, ancestors: []const u8 };
    const expected = [_]Expected{
        .{ .text = "header_text", .place = .header, .ancestors = "string " },
        .{ .text = "top", .place = .top_level, .ancestors = "decl " },
        .{ .text = "at_top", .place = .top_level, .ancestors = "decl " },
        .{ .text = "in_block", .place = .block, .ancestors = "decl block expect " },
        .{ .text = "in_type", .place = .type_block, .ancestors = "decl type_decl " },
        .{ .text = "argument", .place = .type_block, .ancestors = "lambda decl type_decl " },
        .{
            .text = "in_inner_type",
            .place = .type_block,
            .ancestors = "decl type_decl block lambda decl type_decl ",
        },
        .{
            .text = "in_function",
            .place = .function_body,
            .ancestors = "list decl block lambda decl type_decl ",
        },
    };
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());

    for (expected) |wanted| {
        errdefer std.debug.print("for `{s}`\n", .{wanted.text});
        const node = for (source.tree.nodes) |node| {
            if (std.mem.eql(u8, source.textOf(node.region), wanted.text)) break node;
        } else return error.TestExpectedEqual;
        try std.testing.expectEqual(wanted.place, node.place);

        var found: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer found.deinit();
        var ancestors = source.tree.ancestorsOf(node);
        while (ancestors.next()) |ancestor| {
            const name = switch (ancestor.syntax) {
                inline else => |index, kind| @tagName(valueOf(source.ast, kind, index)),
            };
            try found.writer.print("{s} ", .{name});
        }
        try std.testing.expectEqualStrings(wanted.ancestors, found.written());
    }
}

test "a statement's name, and the annotation right before a definition" {
    const text =
        \\import Json
        \\
        \\Shape(item) : { level : item }
        \\
        \\first! : () => U64
        \\first! = || 1
        \\
        \\second : U64
        \\third = 3
        \\
        \\(left, right) = (1, 2)
        \\
        \\expect third == 3
        \\
    ;
    const Expected = struct { name: []const u8, is_annotated: bool = false };
    const expected = [_]Expected{
        .{ .name = "nothing" },
        .{ .name = "Shape" },
        .{ .name = "first!" },
        .{ .name = "first!", .is_annotated = true },
        .{ .name = "second" },
        .{ .name = "third" },
        .{ .name = "nothing" },
        .{ .name = "nothing" },
    };
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());

    const statements = source.ast.store.statementSlice(source.ast.store.getFile().statements);
    try std.testing.expectEqual(expected.len, statements.len);
    for (expected, statements, 0..) |wanted, index, position| {
        const statement = source.ast.store.getStatement(index);
        const name = source.tree.nameOf(statement);
        try std.testing.expectEqualStrings(
            wanted.name,
            if (name) |token| source.ast.resolve(token) else "nothing",
        );
        if (position == 0) continue;
        const previous = source.ast.store.getStatement(statements[position - 1]);
        const is_annotated = source.tree.isAnnotatedBy(statement, previous);
        try std.testing.expectEqual(wanted.is_annotated, is_annotated);
    }
}

test "the statement after another is in the same file or block" {
    const text =
        \\first : U64
        \\first = {
        \\    inner = 1
        \\    inner
        \\}
        \\
        \\Second := [].{
        \\    member : U64
        \\}
        \\
        \\third = 3
        \\
    ;
    const expected = [_]?[]const u8{
        "first = {",
        "Second := [].{",
        "inner",
        null,
        "third = 3",
        null,
        null,
    };
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());

    var count: usize = 0;
    for (source.tree.nodes, 0..) |node, position| {
        if (node.syntax != .statement) continue;
        errdefer std.debug.print("after {s}\n", .{source.textOf(node.region)});
        const next = source.tree.statementAfter(@fromBackingInt(@intCast(position)));
        if (expected[count]) |start| {
            const after = next orelse return error.TestExpectedEqual;
            try std.testing.expectStringStartsWith(source.textOf(after.region), start);
        } else try std.testing.expectEqual(null, next);
        count += 1;
    }
    try std.testing.expectEqual(expected.len, count);
}

test "a type with the parentheses around it" {
    const text =
        \\run : (((U64)) -> Str)
        \\
    ;
    const expected = [_][]const u8{
        "(((U64)) -> Str)", "(((U64)) -> Str)", "((U64))", "((U64))", "((U64))", "Str",
    };
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());

    var annotations = source.tree.every(.type_annotation);
    for (expected) |wanted| {
        const outer = source.tree.withParentheses(annotations.next().?.node);
        try std.testing.expectEqualStrings(wanted, source.textOf(outer.region));
    }
    try std.testing.expectEqual(null, annotations.next());
}

test "signatures are the annotated functions at the top level and in types' blocks" {
    const text =
        \\count : U64
        \\count = 1
        \\
        \\none : () -> U64
        \\
        \\grouped : ((U64, (U64, U64) => U64))
        \\
        \\Module :: [].{
        \\    Inner :: [].{
        \\        member : U64 -> (U64, U64 -> U64)
        \\        member = |number| {
        \\            local : U64 -> U64
        \\            local = |other| other + number
        \\            local
        \\        }
        \\    }
        \\}
        \\
    ;
    const Expected = struct { name: []const u8, argument_count: usize };
    const expected = [_]Expected{
        .{ .name = "none", .argument_count = 0 },
        .{ .name = "grouped", .argument_count = 2 },
        .{ .name = "member", .argument_count = 1 },
    };
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());

    var found = source.tree.signatures();
    for (expected) |wanted| {
        const signature = found.next().?;
        try std.testing.expectEqualStrings(wanted.name, source.ast.resolve(signature.name));
        try std.testing.expectEqual(wanted.argument_count, signature.arguments.len);
    }
    try std.testing.expectEqual(null, found.next());
}

test "a file with syntax errors has a tree too" {
    const broken = "Pair(:= [\nfirst = |a, { match (b {\n    { x: , ..\n} where [";
    var source: Source = try .init(std.testing.allocator, "Example.roc", broken);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(source.hasSyntaxErrors());
    try std.testing.expect(source.tree.nodes.len > 0);
}

test "a deeply nested file doesn't run out of stack" {
    const depth = 100_000;
    const opening: [depth]u8 = @splat('(');
    const closing: [depth]u8 = @splat(')');
    const text = "value = " ++ opening ++ "1" ++ closing ++ "\n";
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());
    try std.testing.expectEqual(depth + 1, source.tree.nodes[source.tree.nodes.len - 1].depth);
}

/// Which kinds of node a tag in the compiler's store is for: none for the parts between nodes, and
/// for `malformed`, which any part can be.
fn kindsOf(tag: parse.Node.Tag) std.EnumSet(Kind) {
    return switch (tag) {
        .statement,
        .decl,
        .@"var",
        .expr,
        .expect,
        .@"for",
        .for_bang,
        .@"while",
        .@"break",
        .@"return",
        .import,
        .file_import,
        .type_decl,
        .type_decl_nominal,
        .type_decl_opaque,
        .type_decl_where_alias,
        .type_anno,
        => .initOne(.statement),

        .crash, .dbg => .initMany(&.{ .statement, .expression }),

        .ty_apply,
        .ty_var,
        .ty_underscore_var,
        .ty_ty,
        .ty_record,
        .ty_tuple,
        .ty_union,
        .ty_fn,
        .ty_underscore,
        .ty_parens,
        => .initOne(.type_annotation),

        .ident_patt,
        .var_ident_patt,
        .tag_patt,
        .int_patt,
        .frac_patt,
        .typed_int_patt,
        .typed_frac_patt,
        .string_patt,
        .single_quote_patt,
        .record_patt,
        .list_patt,
        .list_rest_patt,
        .tuple_patt,
        .underscore_patt,
        .alternatives_patt,
        .as_patt,
        => .initOne(.pattern),

        .int,
        .frac,
        .typed_int,
        .typed_frac,
        .single_quote,
        .string_part,
        .string,
        .multiline_string,
        .typed_string,
        .typed_multiline_string,
        .list,
        .tuple,
        .record,
        .tag,
        .lambda,
        .apply,
        .record_update,
        .field_access,
        .method_call,
        .tuple_access,
        .arrow_call,
        .arrow_method_call,
        .bin_op,
        .suffix_single_question,
        .unary_op,
        .if_then_else,
        .if_without_else,
        .match,
        .ident,
        .record_builder,
        .nominal_record,
        .nominal_apply,
        .block,
        .for_expr,
        .for_bang_expr,
        .break_expr,
        .return_expr,
        .ellipsis,
        => .initOne(.expression),

        .malformed,
        .root,
        .app_header,
        .module_header,
        .hosted_header,
        .package_header,
        .platform_header,
        .type_module_header,
        .default_app_header,
        .exposed_item_lower,
        .exposed_item_upper,
        .exposed_item_upper_star,
        .ty_record_field,
        .ty_record_field_defaulted,
        .where_mod_alias,
        .where_mod_method,
        .ty_header,
        .record_field_patt,
        .record_field,
        .branch,
        .collection_exposed,
        .collection_packages,
        .collection_where_clause,
        .targets_section,
        .target_entry,
        .symbol_map_entry,
        .target_file_string,
        .target_file_ident,
        .target_config,
        .target_config_entry,
        .target_config_value,
        .for_clause_type_alias,
        .requires_entry,
        => .empty,
    };
}
