//! A default for an error is `value ?? default`, not `value.ok_or(default)`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Call = @import("../Call.zig");
const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const testing = @import("../testing.zig");

pub const rule: Rule = .{
    .name = "default-operator",
    .summary = "A default for an error is `value ?? default`, not `value.ok_or(default)`",
    .explanation =
    \\`??` gives what's in `Ok`, or the default, and only works the default out when there's an
    \\error. `ok_or` always works it out, and hides that an error happened:
    \\
    \\    first = items.first() ?? 0         # This
    \\    first = items.first().ok_or(0)     # Not this
    \\
    \\`??` groups after arithmetic, so write `(count ?? 0) + 1`.
    \\
    \\Nothing in a file says what type a value has, so every `.ok_or(…)` is taken for `Try`'s.
    ,
    .origin = "Roc's langref, errors.md, Returning Errors Early, and `Builtin`'s doc comment on " ++
        "`ok_or`",
    .is_default = true,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    for (source.tree.nodes) |node| {
        const call = Call.of(source, node) orelse continue;
        if (!call.isOf("Try", "ok_or") or call.others.len != 1) continue;
        const operation = try call.operation(pass.arena, source, .{ .operator = "??" });
        const message = if (operation.text) |text|
            try pass.arena.print("`??` gives the default, so it's `{s}`", .{text})
        else
            "`??` gives the default, so it goes after ` ?? ` and not in `ok_or`";
        try pass.report(call.regionFromName(), message, .{
            .edits = if (isPlain(source, call.others[0])) operation.edits else &.{},
        });
    }
}

/// Whether working out a default does nothing but give a value, so it's the same whether it's
/// worked out or not. A call can crash, and a `?` in it returns.
fn isPlain(source: *const Source, default: Ast.Expr.Idx) bool {
    const region = Call.regionOf(source, default);
    for (source.tree.nodes) |node| {
        if (node.region.start.offset < region.start.offset) continue;
        if (node.region.start.offset >= region.end.offset) break;
        const index = switch (node.syntax) {
            .expression => |index| index,
            else => return false,
        };
        switch (source.ast.store.getExpr(index)) {
            .int,
            .frac,
            .typed_int,
            .typed_frac,
            .single_quote,
            .string,
            .string_part,
            .list,
            .tuple,
            .record,
            .tag,
            .ident,
            .field_access,
            .tuple_access,
            => {},
            .apply => |apply| if (source.ast.store.getExpr(apply.@"fn") != .tag) return false,
            else => return false,
        }
    }
    return true;
}

test "`ok_or` is found, however it's called" {
    try testing.expectFindings(&rule,
        \\first_of = |items| {
        \\    first = items.first().ok_or(0)
        \\    sum = items.last().ok_or(0) + 1
        \\    named = Try.ok_or(items.first(), first)
        \\    piped = items.first() |> Try.ok_or(first)
        \\    long = items
        \\        .first()
        \\        .ok_or(0)
        \\    (first, sum, named, piped, long)
        \\}
        \\
    ,
        \\2:24: `??` gives the default, so it's `items.first() ?? 0`
        \\3:21: `??` gives the default, so it's `(items.last() ?? 0)`
        \\4:10: `??` gives the default, so it's `items.first() ?? first`
        \\5:27: `??` gives the default, so it's `items.first() ?? first`
        \\8:4: `??` gives the default, so it goes after ` ?? ` and not in `ok_or`
        \\
    );
}

test "`ok_or` in text or a comment, and other functions, are fine" {
    try testing.expectFindings(&rule,
        \\first_of = |items| {
        \\    # Not items.first().ok_or(0).
        \\    shown = "items.first().ok_or(0)"
        \\    first = items.first() ?? 0
        \\    failed = items.first().err_or(0)
        \\    other = Option.ok_or(items, 0)
        \\    default = items.map(Try.ok_or)
        \\    field = items.ok_or
        \\    (shown, first, failed, other, default, field)
        \\}
        \\
    , "");
}

test "the edit writes `??`, in parentheses where something follows" {
    try testing.expectEdited(&rule,
        \\first_of = |items, default| {
        \\    first = items.first().ok_or(0)
        \\    sum = items.last().ok_or(default.count) + 1
        \\    both = items.first().ok_or(Empty) == Try.ok_or(items.last(), Full(1, "a"))
        \\    text = items.first().ok_or({ name: "", sizes: [] }).name
        \\    inner = items.first().ok_or(items.last().ok_or(0))
        \\    (first, sum, both, text, items.get(0).ok_or(('a', -1)), inner)
        \\}
        \\
    ,
        \\first_of = |items, default| {
        \\    first = items.first() ?? 0
        \\    sum = (items.last() ?? default.count) + 1
        \\    both = (items.first() ?? Empty) == (items.last() ?? Full(1, "a"))
        \\    text = (items.first() ?? { name: "", sizes: [] }).name
        \\    inner = items.first().ok_or(items.last() ?? 0)
        \\    (first, sum, both, text, items.get(0) ?? ('a', -1), inner)
        \\}
        \\
    );
}

test "there's no edit when the default does something, or a comment would go" {
    const kept =
        \\first_of! = |items, read!| {
        \\    made = items.first().ok_or(items.len())
        \\    tried = items.first().ok_or(made?)
        \\    effect = items.first().ok_or(read!(made))
        \\    summed = items.first().ok_or(made + 1)
        \\    filled = items.first().ok_or("${made.name()}")
        \\    noted = items.first().ok_or(
        \\        # None yet.
        \\        0,
        \\    )
        \\    (tried, effect, summed, filled, noted)
        \\}
        \\
    ;
    try testing.expectFindings(&rule, kept,
        \\2:23: `??` gives the default, so it's `items.first() ?? items.len()`
        \\3:24: `??` gives the default, so it's `items.first() ?? made?`
        \\4:25: `??` gives the default, so it's `items.first() ?? read!(made)`
        \\5:25: `??` gives the default, so it goes after ` ?? ` and not in `ok_or`
        \\6:25: `??` gives the default, so it's `items.first() ?? "${made.name()}"`
        \\7:24: `??` gives the default, so it's `items.first() ?? 0`
        \\
    );
    try testing.expectEdited(&rule, kept, kept);
}
