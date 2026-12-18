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
    \\It's called as `new()`, not `new({})`.
    \\
    \\A function that's given to another one has the arguments that one gives it, so `|{}|` stays in
    \\`saved.map_ok(|{}| count)`, and in a function whose name is passed on like that.
    \\
    \\Roc 0.1.0 still suggests `|{}|` for a value that's used at many types. `||` works there too.
    ,
    .origin = "Roc's `Builtin`, in every function but one, and Roc's own tests, which its " ++
        "authors moved to this form in December 2026",
    .is_default = true,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    try checkHeader(pass);
    for (source.tree.nodes) |node| switch (node.syntax) {
        .statement => |index| switch (source.ast.store.getStatement(index)) {
            .type_anno => |annotated| try checkType(pass, annotated.name, annotated.anno),
            .decl => |definition| try checkDefinition(pass, definition.pattern, definition.body),
            else => {},
        },
        .expression => try checkCall(pass, Call.of(source, node) orelse continue),
        .pattern, .type_annotation => {},
    };
}

/// Finds the functions a platform asks an app for.
fn checkHeader(pass: *Rule.Pass) Allocator.Error!void {
    const store = &pass.source.ast.store;
    switch (store.getHeader(store.getFile().header)) {
        .platform => |platform| {
            for (store.requiresEntrySlice(platform.requires_entries)) |index| {
                const entry = store.getRequiresEntry(index);
                try checkType(pass, entry.entrypoint_name, entry.type_anno);
            }
        },
        else => {},
    }
}

fn checkType(
    pass: *Rule.Pass,
    name_token: Ast.Token.Idx,
    annotation: Ast.TypeAnno.Idx,
) Allocator.Error!void {
    const source = pass.source;
    if (!isUnitFunctionType(source, annotation)) return;
    const name = source.ast.resolve(name_token);
    if (isPassedOn(source, name)) return;
    const store = &source.ast.store;
    const function = store.getTypeAnno(annotation).@"fn";
    const result = source.textOf(
        source.regionOf(store.getTypeAnno(function.ret).to_tokenized_region()),
    );
    try pass.report(
        source.regionOf(function.region),
        try pass.arena.print("`{s}` has no arguments, so its type is `() {s} {s}`", .{
            name,
            if (function.effectful) "=>" else "->",
            if (Call.isOneLine(result)) result else "…",
        }),
        .{},
    );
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
    if (isPassedOn(source, name)) return;
    try pass.report(
        .{ .start = Call.regionOf(source, body).start, .end = argument.end },
        try pass.arena.print("`{s}` has no arguments, so it's `{s} = ||`", .{ name, name }),
        .{},
    );
}

/// Finds a call with `{}` of a function this file defines. One from elsewhere may take any value,
/// as `Str.inspect` does.
fn checkCall(pass: *Rule.Pass, call: Call) Allocator.Error!void {
    const source = pass.source;
    const function = call.function orelse return;
    if (call.others.len > 0 or !isEmptyRecord(source, call.value)) return;
    const definition = if (function.qualifier) |type_name|
        binding.definitionInType(source, type_name, call.name) orelse return
    else switch (binding.bindingOf(source, call.node, call.name) orelse return) {
        .definition => |definition| definition,
        .argument => return,
    };
    const is_unit_function = unitArgument(source, definition.body) != null or
        if (definition.annotation) |annotation| isUnitFunctionType(source, annotation) else false;
    if (!is_unit_function or isPassedOn(source, call.name)) return;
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
    const function = switch (store.getTypeAnno(annotation)) {
        .@"fn" => |function| function,
        else => return false,
    };
    const arguments = store.typeAnnoSlice(function.args);
    if (arguments.len != 1) return false;
    return switch (store.getTypeAnno(arguments[0])) {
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

/// Whether a function's name is used for anything but calling it. Then what it's given to may call
/// it with a `{}`, and no syntax says so.
fn isPassedOn(source: *const Source, name: []const u8) bool {
    const store = &source.ast.store;
    for (source.tree.nodes) |node| {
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
            .record => |record| for (store.recordFieldSlice(record.fields)) |field_index| {
                const field = store.getRecordField(field_index);
                if (field.value != .punned) continue;
                if (std.mem.eql(u8, source.ast.resolve(field.name), name)) return true;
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
        \\Handler : { run : {} -> Str }
        \\
    , "");
}
