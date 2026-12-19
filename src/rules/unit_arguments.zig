//! A function with no arguments is `||`, has the type `() -> T`, and is called as `name()`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");
const Ast = parse.AST;

const binding = @import("../binding.zig");
const Call = @import("../Call.zig");
const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const testing = @import("../testing.zig");
const Tree = @import("../Tree.zig");

pub const rule: Rule = .{
    .name = "unit-arguments",
    .summary = "A function with no arguments is `||` and `() -> T`, not `|{}|` and `{} -> T`",
    .explanation =
    \\A function can have no arguments, so it doesn't need an empty record as one:
    \\
    \\    new : () -> Counter    # This
    \\    new = || { value: 0 }
    \\
    \\    new : {} -> Counter    # Not this
    \\    new = |{}| { value: 0 }
    \\
    \\It's called as `new()`, not `new({})`. A type that has such a function in it says so too:
    \\
    \\    Shape : { run : () -> U64 }    # This
    \\
    \\    Shape : { run : {} -> U64 }    # Not this
    \\
    \\A function that's given to another one has the arguments that one gives it, so `|{}|` stays in
    \\`saved.map_ok(|{}| count)`, and in a function whose name is passed on like that. So does the
    \\`{} ->` of a function's argument, when the function passes it on instead of only calling it.
    \\
    \\A method that a `where` asks for is left out too, as its type may be from elsewhere. Every
    \\other type of a function with only `{}` as an argument is found, however the project uses its
    \\values. To give such a value to a function that calls it with `{}`, write `|{}| runner()`.
    \\
    \\Roc 0.1.0 still suggests `|{}|` for a value that's used at many types. `||` works there too.
    ,
    .origin = "A project's own choice. Roc's `Builtin` writes every function but one this way, " ++
        "and its langref writes both",
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    for (source.tree.nodes) |node| switch (node.syntax) {
        .statement => |index| switch (source.ast.store.getStatement(index)) {
            .decl => |definition| try checkDefinition(pass, definition.pattern, definition.body),
            else => {},
        },
        .expression => try checkCall(pass, Call.of(source, node) orelse continue),
        .type_annotation => |index| try checkType(pass, node, index),
        .pattern => {},
    };
}

fn checkType(
    pass: *Rule.Pass,
    node: Tree.Node,
    annotation: Ast.TypeAnno.Idx,
) Allocator.Error!void {
    const source = pass.source;
    const store = &source.ast.store;
    const function = switch (store.getTypeAnno(annotation)) {
        .@"fn" => |function| function,
        else => return,
    };
    if (!isUnitFunctionType(source, annotation)) return;
    const result = source.textOf(
        source.regionOf(store.getTypeAnno(function.ret).to_tokenized_region()),
    );
    const written = try pass.arena.print("() {s} {s}", .{
        if (function.effectful) "=>" else "->",
        if (Call.isOneLine(result)) result else "…",
    });
    const message = switch (subjectOf(source, node)) {
        .decided_elsewhere => return,
        .value => |name| try pass.arena.print(
            "`{s}` has no arguments, so its type is `{s}`",
            .{ Call.nameOf(source, name), written },
        ),
        .type => |name| try pass.arena.print(
            "`{s}` has no arguments, so it's `{s}`",
            .{ Call.nameOf(source, name), written },
        ),
        .unnamed => try pass.arena.print(
            "a function with no arguments has the type `{s}`",
            .{written},
        ),
    };
    try pass.report(source.regionOf(function.region), message, .{});
}

/// What a function type is the type of.
const Subject = union(enum) {
    /// A definition, an argument, a record's field, or what a platform asks for.
    value: Ast.Token.Idx,

    /// The type itself has a name.
    type: Ast.Token.Idx,
    unnamed,

    /// Something else may need the `{}`: a function this one is given to, or a type from elsewhere
    /// with the method that a `where` asks for.
    decided_elsewhere,
};

fn subjectOf(source: *const Source, function: Tree.Node) Subject {
    if (isInWhere(source, function)) return .decided_elsewhere;
    const store = &source.ast.store;
    const whole = source.tree.withParentheses(function);
    const annotation = whole.syntax.type_annotation;
    const parent = source.tree.parentOf(whole) orelse return requiredSubject(source, annotation);
    switch (parent.syntax) {
        .statement => |index| {
            const statement = store.getStatement(index);
            const name = source.tree.nameOf(statement) orelse return .unnamed;
            if (statement == .type_decl) return .{ .type = name };
            return if (isPassedOn(source, source.ast.resolve(name), .{}))
                .decided_elsewhere
            else
                .{ .value = name };
        },
        .type_annotation => |index| switch (store.getTypeAnno(index)) {
            .record => |record| for (store.annoRecordFieldSlice(record.fields)) |field_index| {
                const field = store.getAnnoRecordField(field_index) catch |err| switch (err) {
                    // The field didn't parse, so it has no type.
                    error.MalformedNode => continue,
                };
                if (field.ty == annotation) return .{ .value = field.name };
            },
            .@"fn" => |taker| for (store.typeAnnoSlice(taker.args), 0..) |argument, position| {
                if (argument == annotation) return argumentSubject(source, parent, position);
            },
            else => {},
        },
        .expression, .pattern => {},
    }
    return .unnamed;
}

/// Whether a type is in a `where` clause, at any depth.
fn isInWhere(source: *const Source, annotation: Tree.Node) bool {
    var outermost = annotation;
    var ancestors = source.tree.ancestorsOf(annotation);
    while (ancestors.next()) |ancestor| switch (ancestor.syntax) {
        .type_annotation => outermost = ancestor,
        .statement => |index| return switch (source.ast.store.getStatement(index)) {
            inline .type_anno, .type_decl => |typed| {
                return typed.anno != outermost.syntax.type_annotation;
            },
            else => false,
        },
        .expression, .pattern => return false,
    };
    return false;
}

/// A function that a platform asks an app for.
fn requiredSubject(source: *const Source, annotation: Ast.TypeAnno.Idx) Subject {
    const store = &source.ast.store;
    switch (store.getHeader(store.getFile().header)) {
        .platform => |platform| {
            for (store.requiresEntrySlice(platform.requires_entries)) |index| {
                const entry = store.getRequiresEntry(index);
                if (entry.type_anno == annotation) return .{ .value = entry.entrypoint_name };
            }
        },
        else => {},
    }
    return .unnamed;
}

/// An argument of the function that `taker` is the type of. Only a definition's own type has the
/// argument's name below it, and what happens to the argument.
fn argumentSubject(source: *const Source, taker: Tree.Node, position: usize) Subject {
    const store = &source.ast.store;
    const signature = source.tree.withParentheses(taker);
    const statement = signature.parent orelse return .unnamed;
    const annotated = switch (source.tree.nodes[@backingInt(statement)].syntax) {
        .statement => |index| store.getStatement(index),
        else => return .unnamed,
    };
    if (annotated != .type_anno) return .unnamed;

    // The host implements a function that has no definition.
    const next = source.tree.statementAfter(statement) orelse return .unnamed;
    const definition = store.getStatement(next.syntax.statement);
    if (!source.tree.isAnnotatedBy(definition, annotated)) return .unnamed;

    // The arguments of anything but a lambda go on to a function that's written elsewhere.
    const lambda = switch (store.getExpr(definition.decl.body)) {
        .lambda => |lambda| lambda,
        else => return .decided_elsewhere,
    };
    const arguments = store.patternSlice(lambda.args);
    if (position >= arguments.len) return .decided_elsewhere;
    const name = switch (store.getPattern(arguments[position])) {
        .ident => |identifier| identifier.ident_tok,
        .underscore => return .unnamed,
        else => return .decided_elsewhere,
    };
    return if (isPassedOn(source, source.ast.resolve(name), .{ .body = lambda.body }))
        .decided_elsewhere
    else
        .{ .value = name };
}

fn checkDefinition(
    pass: *Rule.Pass,
    pattern: Ast.Pattern.Idx,
    body: Ast.Expr.Idx,
) Allocator.Error!void {
    const source = pass.source;
    const argument = unitArgument(source, body) orelse return;
    const name = switch (source.ast.store.getPattern(pattern)) {
        .ident => |identifier| source.ast.resolve(identifier.ident_tok),
        else => return,
    };
    if (isPassedOn(source, name, .{})) return;
    try pass.report(
        .{ .start = Call.regionOf(source, body).start, .end = argument.end },
        try pass.arena.print("`{s}` has no arguments, so it's `{s} = ||`", .{ name, name }),
        .{},
    );
}

/// Finds a call with `{}` of a function this file defines, or of an argument it gives the type of.
/// One from elsewhere may take any value, as `Str.inspect` does.
fn checkCall(pass: *Rule.Pass, call: Call) Allocator.Error!void {
    const source = pass.source;
    const function = call.function orelse return;
    if (call.others.len > 0 or !isEmptyRecord(source, call.value)) return;
    const bound: binding.Binding = if (function.qualifier) |type_name|
        .{ .definition = binding.definitionInType(source, type_name, call.name) orelse return }
    else
        binding.bindingOf(source, call.node, call.name) orelse return;
    const is_defined_with_unit = switch (bound) {
        .definition => |definition| unitArgument(source, definition.body) != null,
        .argument => false,
    };
    const is_unit_function = is_defined_with_unit or
        if (bound.annotation()) |annotation| isUnitFunctionType(source, annotation) else false;
    if (!is_unit_function) return;
    if (isPassedOn(source, call.name, .{ .body = switch (bound) {
        .definition => null,
        .argument => |argument| argument.body,
    } })) return;
    const name = source.textOf(call.name_region);
    try pass.report(
        call.node.region,
        try pass.arena.print("`{s}` has no arguments, so the call is `{s}()`", .{ name, name }),
        .{},
    );
}

/// Where the `{}` is in a lambda with only that as an argument.
fn unitArgument(source: *const Source, body: Ast.Expr.Idx) ?base.Region {
    const store = &source.ast.store;
    const lambda = switch (store.getExpr(body)) {
        .lambda => |lambda| lambda,
        else => return null,
    };
    const arguments = store.patternSlice(lambda.args);
    if (arguments.len != 1) return null;
    return switch (store.getPattern(arguments[0])) {
        .record => |record| if (record.fields.span.len > 0)
            null
        else
            source.regionOf(record.region),
        else => null,
    };
}

fn isUnitFunctionType(source: *const Source, annotation: Ast.TypeAnno.Idx) bool {
    const store = &source.ast.store;
    const function = switch (source.tree.typeWithoutParentheses(annotation)) {
        .@"fn" => |function| function,
        else => return false,
    };
    const arguments = store.typeAnnoSlice(function.args);
    if (arguments.len != 1) return false;
    return switch (source.tree.typeWithoutParentheses(arguments[0])) {
        .record => |record| record.fields.span.len == 0 and record.ext == .closed,
        else => false,
    };
}

fn isEmptyRecord(source: *const Source, expression: Ast.Expr.Idx) bool {
    return switch (source.ast.store.getExpr(expression)) {
        .record => |record| record.fields.span.len == 0 and record.ext == null,
        else => false,
    };
}

const PassedOnOptions = struct {
    /// Where to look for uses of the name, when that isn't the whole file.
    body: ?Ast.Expr.Idx = null,
};

/// Whether a function's name is used for anything but calling it. Then what it's given to may call
/// it with a `{}`, and no syntax says so.
fn isPassedOn(source: *const Source, name: []const u8, options: PassedOnOptions) bool {
    const store = &source.ast.store;
    const scope = if (options.body) |body| Call.regionOf(source, body) else null;
    for (source.tree.nodes) |node| {
        if (scope) |region| {
            if (node.region.start.offset < region.start.offset) continue;
            if (node.region.start.offset >= region.end.offset) break;
        }
        const index = switch (node.syntax) {
            .expression => |index| index,
            else => continue,
        };
        switch (store.getExpr(index)) {
            .ident => |identifier| {
                if (!std.mem.eql(u8, Call.nameOf(source, identifier.token), name)) continue;
                const parent = source.tree.parentOf(node) orelse return true;
                if (!isCalledBy(source, index, parent)) return true;
            },

            // `{ new }` is short for `{ new: new }`, and has no node for the name.
            inline .record, .record_builder => |record| {
                for (store.recordFieldSlice(record.fields)) |field_index| {
                    const field = store.getRecordField(field_index);
                    if (field.value != .punned) continue;
                    if (std.mem.eql(u8, source.ast.resolve(field.name), name)) return true;
                }
            },
            else => {},
        }
    }
    return false;
}

fn isCalledBy(source: *const Source, function: Ast.Expr.Idx, parent: Tree.Node) bool {
    const index = switch (parent.syntax) {
        .expression => |index| index,
        else => return false,
    };
    return switch (source.ast.store.getExpr(index)) {
        .apply => |apply| apply.@"fn" == function,
        .arrow_call => |pipe| pipe.right == function,
        else => false,
    };
}

test "a function with only `{}` as an argument is found where it's typed, defined and called" {
    try testing.expectFindings(&rule,
        \\Counter := { value : I64 }.{
        \\    new : {} -> Counter
        \\    new = |{}| { value: 0 }
        \\    pair = (new({}), Counter.new({}))
        \\    others = (new({ value: 1 }), new({ ..nothing, }))
        \\}
        \\
        \\read! : {} => Try(Str, [Closed])
        \\read! = |{}| Ok("")
        \\
        \\main! = || {
        \\    reset = |{}| read!({})
        \\    {} |> reset
        \\}
        \\
    ,
        \\2:8: `new` has no arguments, so its type is `() -> Counter`
        \\3:8: `new` has no arguments, so it's `new = ||`
        \\4:10: `new` has no arguments, so the call is `new()`
        \\4:19: `Counter.new` has no arguments, so the call is `Counter.new()`
        \\8:9: `read!` has no arguments, so its type is `() => Try(Str, [Closed])`
        \\9:9: `read!` has no arguments, so it's `read! = ||`
        \\12:10: `reset` has no arguments, so it's `reset = ||`
        \\12:15: `read!` has no arguments, so the call is `read!()`
        \\13:2: `reset` has no arguments, so the call is `reset()`
        \\
    );
}

test "a function the host implements or a platform asks for is found" {
    try testing.expectFindings(&rule,
        \\Host := [].{
        \\    line! : {} => {
        \\        text : Str,
        \\    }
        \\}
        \\
    ,
        \\2:10: `line!` has no arguments, so its type is `() => …`
        \\
    );
    try testing.expectFindings(&rule,
        \\platform "host"
        \\    requires {} { main! : {} => Str }
        \\    exposes []
        \\    packages {}
        \\    provides { "roc_main": main_for_host! }
        \\    targets: { x64musl: { inputs: ["crt1.o", app], output: Exe } }
        \\
        \\main_for_host! : () => Str
        \\main_for_host! = || main!()
        \\
    ,
        \\2:24: `main!` has no arguments, so its type is `() => Str`
        \\
    );
}

test "a function that's given to another one keeps its `{}`" {
    try testing.expectFindings(&rule,
        \\after : Try({}, [Bad]), ({} -> U64) -> Try(U64, [Bad])
        \\after = |saved, next| saved.map_ok(next).map_ok(|{}| 5)
        \\
        \\one : {} -> U64
        \\one = |{}| 1
        \\ones = (after(Ok({}), one), one({}))
        \\
        \\two = |{}| 2
        \\twos = { two, count: 2 }
        \\
        \\handlers = { start: |{}| 3 }
        \\tried = |saved| saved ? |{}| Failed
        \\
    , "");
}

test "a `{}` that's a value, one argument of more, or not a record of nothing is fine" {
    try testing.expectFindings(&rule,
        \\new : () -> Counter
        \\new = || { value: 0 }
        \\
        \\both : Str, {} -> {}
        \\both = |text, {}| {}
        \\
        \\first : {}, Str -> {}
        \\first = |{}, text| {}
        \\
        \\any : { .. } -> {}
        \\any = |{ .. }| {}
        \\
        \\keep : item -> item
        \\keep = |item| item
        \\
        \\values = [Ok({}), keep({}), Str.inspect({}), Other.new({}), both("", {}), any({})]
        \\added = values.append({})
        \\called = |next| next({})
        \\shown = "new({}) |{}| {} -> {}"
        \\
        \\# Not new({}), and not |{}|.
        \\Handler : { run : () -> Str, nothing : {}, both : (Str, {} -> {}) }
        \\
    , "");
}

test "a type inside another one is found wherever it's written" {
    try testing.expectFindings(&rule,
        \\Units :: [].{
        \\    Shape : { run : {} -> U64, stop! ?: ({} => {}) }
        \\    Runner : {} -> U64
        \\    Timer := ({} -> U64)
        \\    Step := [Done, Next({} -> Step)]
        \\
        \\    all : List({} -> U64), (Str, {} -> U64) -> ({} -> U64)
        \\    all = |_, _| || 1
        \\
        \\    nested : {} -> ({} -> U64)
        \\    nested = || || 1
        \\
        \\    later : U64 -> ((({}) -> U64) -> U64)
        \\    later = |count| |make| count + make()
        \\
        \\    sized : a -> ({} -> U64) where [a.size : a -> U64]
        \\    sized = |item| || item.size()
        \\}
        \\
        \\main! = || {
        \\    shape : { run : {} -> U64 }
        \\    shape = { run: || 1 }
        \\    (shape.run)()
        \\}
        \\
        \\Taker : ({} -> U64) -> U64
        \\
    ,
        \\2:18: `run` has no arguments, so its type is `() -> U64`
        \\2:39: `stop!` has no arguments, so its type is `() => {}`
        \\3:11: `Runner` has no arguments, so it's `() -> U64`
        \\4:12: `Timer` has no arguments, so it's `() -> U64`
        \\5:22: a function with no arguments has the type `() -> Step`
        \\7:13: a function with no arguments has the type `() -> U64`
        \\7:46: a function with no arguments has the type `() -> U64`
        \\10:11: `nested` has no arguments, so its type is `() -> ({} -> U64)`
        \\10:18: a function with no arguments has the type `() -> U64`
        \\13:19: a function with no arguments has the type `() -> U64`
        \\16:16: a function with no arguments has the type `() -> U64`
        \\21:18: `run` has no arguments, so its type is `() -> U64`
        \\26:10: a function with no arguments has the type `() -> U64`
        \\
    );
}

test "an argument that's only called is found where it's typed and called" {
    try testing.expectFindings(&rule,
        \\Units :: [].{
        \\    run : ({} -> U64) -> U64
        \\    run = |make| make({})
        \\
        \\    twice! : U64, (({} => U64)) => U64
        \\    twice! = |count, make!| {
        \\        again! = || make!({})
        \\        {} |> make!
        \\        |make!| make!({})
        \\        count + again!()
        \\    }
        \\
        \\    unused : ({} -> U64), ({} -> U64) -> U64
        \\    unused = |_, _make| 1
        \\
        \\    on! : ({} => U64) => U64
        \\
        \\    after = |next!| Ok({}).map_ok(next!)
        \\}
        \\
        \\make = 1
        \\
        \\made = [make]
        \\
        \\last : ({} -> U64) -> U64
        \\last = |make| make({})
        \\
    ,
        \\2:9: `make` has no arguments, so its type is `() -> U64`
        \\3:15: `make` has no arguments, so the call is `make()`
        \\5:18: `make!` has no arguments, so its type is `() => U64`
        \\7:15: `make!` has no arguments, so the call is `make!()`
        \\8:3: `make!` has no arguments, so the call is `make!()`
        \\13:12: a function with no arguments has the type `() -> U64`
        \\13:25: `_make` has no arguments, so its type is `() -> U64`
        \\16:9: a function with no arguments has the type `() => U64`
        \\25:9: `make` has no arguments, so its type is `() -> U64`
        \\26:15: `make` has no arguments, so the call is `make()`
        \\
    );
}

test "an argument that's passed on keeps its `{}`" {
    try testing.expectFindings(&rule,
        \\after : Try({}, [Bad]), ({} -> U64) -> Try(U64, [Bad])
        \\after = |saved, next| saved.map_ok(next)
        \\
        \\tried : ({} -> U64) -> U64
        \\tried = |next| next({}) + count(next)
        \\
        \\held : ({} -> U64) -> Held
        \\held = |next| { next, other: 1 }
        \\
        \\built : ({} -> U64) -> Builder
        \\built = |next| { next, other: 1 }.Builder
        \\
        \\renamed : ({} -> U64) -> U64
        \\renamed = |next as first| after(Ok({}), first)
        \\
        \\elsewhere : ({} -> U64) -> U64
        \\elsewhere = Other.run
        \\
        \\grouped : (({} -> U64) -> U64)
        \\grouped = |next| after(Ok({}), next)
        \\
        \\short : U64, ({} -> U64) -> U64
        \\short = |count| count
        \\
        \\main! = || {
        \\    local : ({} -> U64) -> U64
        \\    local = |next| after(Ok({}), next)
        \\    local(|{}| 1)
        \\}
        \\
    , "");
}

test "a method that a `where` asks for keeps its `{}`" {
    try testing.expectFindings(&rule,
        \\a.Counts : where [a.count : {} -> U64, a.each : ({} -> U64) -> a]
        \\
        \\build : a -> U64 where [a.count : ({} -> U64), a.each : { run : {} -> U64 } -> a]
        \\build = |item| item.count()
        \\
    , "");
}
