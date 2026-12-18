//! `!` applies to the whole call or method chain after it: `!items.is_empty()`, with no
//! parentheses.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");
const Ast = parse.AST;

const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const testing = @import("../testing.zig");

pub const rule: Rule = .{
    .name = "not-parentheses",
    .summary = "`!` before a call or a method chain has no parentheses around it",
    .explanation =
    \\`!` applies to the whole of the name, field, call or method chain after it, so parentheses
    \\around one say nothing:
    \\
    \\    !items.is_empty()      # This
    \\    !(items.is_empty())    # Not this
    \\
    \\They stay around anything with an operator, as in `!(level > 0 and is_known)`.
    ,
    .origin = "Roc's langref, operators.md, Precedence, as `Builtin` writes it",
    .is_default = true,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    const ast = source.ast;
    var expressions = source.tree.every(.expression);
    while (expressions.next()) |expression| {
        const negation = switch (expression.value) {
            .unary_op => |operation| operation,
            else => continue,
        };
        if (ast.tokens.tokenTag(negation.operator) != .OpBang) continue;
        const parentheses = switch (ast.store.getExpr(negation.expr)) {
            .tuple => |tuple| tuple,
            else => continue,
        };
        const items = ast.store.exprSlice(parentheses.items);
        if (items.len != 1 or !isNameOrChain(ast, items[0])) continue;

        const inner = source.regionOf(ast.store.getExpr(items[0]).to_tokenized_region());
        const outer = source.regionOf(parentheses.region);
        const text = source.textOf(inner);
        const message = if (std.mem.findScalar(u8, text, '\n') == null)
            try pass.arena.print("`!` applies to all of `{s}`, so it's `!{s}`", .{ text, text })
        else
            "`!` applies to the whole chain after it, so it needs no parentheses";
        try pass.report(outer, message, .{
            .edits = if (canRemove(source, .{ .outer = outer, .inner = inner })) &.{
                .{ .region = .{ .start = outer.start, .end = inner.start }, .replacement = "" },
                .{ .region = .{ .start = inner.end, .end = outer.end }, .replacement = "" },
            } else &.{},
        });
    }
}

/// Whether an expression is a name, or fields, calls and methods that follow one another from
/// something that can't be taken apart. `!` in front takes in all of it. A `?` in it is an
/// operator, so it doesn't count.
fn isNameOrChain(ast: *const Ast, expression: Ast.Expr.Idx) bool {
    var link = ast.store.getExpr(expression);
    var has_links = false;
    while (true) {
        const receiver = switch (link) {
            .field_access => |access| access.receiver,
            .tuple_access => |access| access.expr,
            .method_call => |call| call.receiver,
            .apply => |apply| apply.@"fn",
            .ident, .tag => return true,
            .string, .list, .tuple => return has_links,
            else => return false,
        };
        has_links = true;
        link = ast.store.getExpr(receiver);
    }
}

const Parentheses = struct { outer: base.Region, inner: base.Region };

/// Whether nothing is lost without the parentheses: no comment sits beside them, and what's inside
/// them doesn't run into a name or an operator right after.
fn canRemove(source: *const Source, parentheses: Parentheses) bool {
    const close: base.Region = .{ .start = parentheses.outer.end, .end = parentheses.outer.end };
    for (source.comments) |comment| {
        const start = comment.region.start.offset;
        if (start < parentheses.outer.start.offset) continue;
        if (start >= close.start.offset) break;
        const is_inside = start >= parentheses.inner.start.offset and
            start < parentheses.inner.end.offset;
        if (!is_inside) return false;
    }
    const after = source.text[close.start.offset..];
    if (after.len == 0) return true;
    return std.mem.findScalar(u8, &std.ascii.whitespace ++ ")]},", after[0]) != null;
}

test "parentheses around a name, a field, a call or a chain are found" {
    try testing.expectFindings(&rule,
        \\check = |items, is_known| {
        \\    if !(is_known) {
        \\        return !(items.is_empty())
        \\    }
        \\    !(is_set(items)) and !(items.first.is_set) and !("a".is_empty())
        \\}
        \\
    ,
        \\2:6: `!` applies to all of `is_known`, so it's `!is_known`
        \\3:11: `!` applies to all of `items.is_empty()`, so it's `!items.is_empty()`
        \\5:3: `!` applies to all of `is_set(items)`, so it's `!is_set(items)`
        \\5:24: `!` applies to all of `items.first.is_set`, so it's `!items.first.is_set`
        \\5:50: `!` applies to all of `"a".is_empty()`, so it's `!"a".is_empty()`
        \\
    );
    try testing.expectFindings(&rule,
        \\is_full = |items|
        \\    !(
        \\        items
        \\            .drop_last(1)
        \\            .is_empty(),
        \\    )
        \\
    ,
        \\2:3: `!` applies to the whole chain after it, so it needs no parentheses
        \\
    );
}

test "parentheses that hold an operator, or aren't all that `!` applies to, stay" {
    try testing.expectFindings(&rule,
        \\check = |level, is_known, items| {
        \\    both = !(level > 0 and is_known)
        \\    twice = !(!is_known)
        \\    doubled = !((level > 0 and is_known))
        \\    piped = !(items |> List.is_empty)
        \\    tried = !(items.first()?.is_known())
        \\    asked = !(is_set(items)?)
        \\    chosen = !(if is_known True else False)
        \\    matched = !(match level {
        \\        0 => True
        \\        _ => False
        \\    })
        \\    made = !({
        \\        both
        \\    })
        \\    chained = !(level > 0).is_eq(is_known)
        \\    called = check!(level)
        \\    negated = -(level)
        \\    !items.is_empty() and (is_known)
        \\}
        \\
    , "");
}

test "the edit removes the parentheses and the space inside them" {
    try testing.expectEdited(&rule,
        \\check = |items, is_known| {
        \\    if !(is_known) and !(holds(!(items.is_empty()))) {
        \\        return !((items.len() + 1).is_even())
        \\    }
        \\    !(
        \\        items
        \\            .drop_last(1) # All but one
        \\            .is_empty(),
        \\    )
        \\}
        \\
    ,
        \\check = |items, is_known| {
        \\    if !is_known and !holds(!items.is_empty()) {
        \\        return !(items.len() + 1).is_even()
        \\    }
        \\    !items
        \\            .drop_last(1) # All but one
        \\            .is_empty()
        \\}
        \\
    );
}

test "parentheses are found but not removed when a comment or a name is right beside them" {
    const commented =
        \\check = |is_known|
        \\    !(
        \\        # What the log says
        \\        is_known
        \\    )
        \\
    ;
    try testing.expectFindings(&rule, commented,
        \\2:3: `!` applies to all of `is_known`, so it's `!is_known`
        \\
    );
    try testing.expectEdited(&rule, commented, commented);

    const beside = "check = |is_known, is_set| !(is_known)and is_set\n";
    try testing.expectFindings(&rule, beside,
        \\1:29: `!` applies to all of `is_known`, so it's `!is_known`
        \\
    );
    try testing.expectEdited(&rule, beside, beside);
}
