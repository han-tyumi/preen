//! Two steps, or a step with a function that only passes values on, are one builtin when there is
//! one: `lists.join()`, not `lists.join_map(|list| list)`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");
const Ast = parse.AST;

const Call = @import("../Call.zig");
const Finding = @import("../Finding.zig");
const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const testing = @import("../testing.zig");

pub const rule: Rule = .{
    .name = "simpler-builtin",
    .summary = "The builtin that already does it is used, such as `join()` or `keep_oks(f)`",
    .explanation =
    \\Some steps on a list are one builtin's whole job:
    \\
    \\    lines.keep_oks(parse)              # Not lines.map(parse).keep_oks(|parsed| parsed)
    \\    lines.keep_errs(parse)             # Not lines.map(parse).keep_errs(|parsed| parsed)
    \\    groups.join()                      # Not groups.join_map(|group| group)
    \\    levels.max() ?? 0                  # Not levels.fold(0, U64.max)
    \\    items.find_first(is_ring)          # Not items.keep_if(is_ring).first()
    \\    items.find_last(is_ring)           # Not items.keep_if(is_ring).last()
    \\    items.sort_by_reversed(score)      # Not items.sort_by(|item| 20 - score(item))
    \\
    \\`Set` has a `join_map` and no `join`, and nothing in the syntax tells a set from a list.
    ,
    .origin = "A project's own choice, which Roc's documents don't ask for",
    .is_default = false,
    .check = check,
};

const unsigned_types = [_][]const u8{ "U8", "U16", "U32", "U64", "U128" };

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    for (source.tree.nodes) |node| {
        const call = Call.of(source, node) orelse continue;
        if (source.tree.parentOf(node)) |parent| {
            if (Call.of(source, parent)) |outer| try checkSteps(pass, call, outer);
        }

        const message = if (call.isOf("List", "join_map") and passesOn(source, call))
            "`join_map` with a function that gives back its argument is `join()`"
        else if (call.isOf("List", "fold") and findsLargest(source, call))
            try pass.arena.print("`fold` with `{s}` is `max() ?? 0`", .{
                source.textOf(Call.regionOf(source, call.others[1])),
            })
        else if (call.isOf("List", "sort_by") and turnsOrderAround(source, call))
            "`sort_by` with its order turned around is `sort_by_reversed`"
        else
            continue;
        try pass.report(call.regionFromName(), message, .{});
    }
}

/// Finds two calls in a row that one builtin does. `inner` is in `outer`, and can only be what
/// it's called on, as `outer` takes nothing more, or a lambda.
fn checkSteps(pass: *Rule.Pass, inner: Call, outer: Call) Allocator.Error!void {
    if (inner.others.len != 1) return;
    const region: base.Region = .{
        .start = inner.name_region.start,
        .end = outer.node.region.end,
    };
    if (inner.isOf("List", "map")) {
        for ([_][]const u8{ "keep_oks", "keep_errs" }) |name| {
            if (!outer.isOf("List", name) or !passesOn(pass.source, outer)) continue;
            try pass.report(
                region,
                try pass.arena.print(
                    "`map` before a `{s}` that only passes on is `{s}` with `map`'s function",
                    .{ name, name },
                ),
                .{ .edits = try asOneStep(pass, inner, outer) },
            );
        }
    } else if (inner.isOf("List", "keep_if") and outer.others.len == 0) {
        for ([_][]const u8{ "first", "last" }) |name| {
            if (!outer.isOf("List", name)) continue;
            try pass.report(
                region,
                try pass.arena.print(
                    "`keep_if` then `{s}` goes through every item, so it's `find_{s}`",
                    .{ name, name },
                ),
                .{},
            );
        }
    }
}

/// The edits that give `outer`'s name to `inner` and leave `outer` out.
fn asOneStep(pass: *Rule.Pass, inner: Call, outer: Call) Allocator.Error![]const Finding.Edit {
    if (inner.function != null or outer.function != null) return &.{};
    const edits = try pass.arena.dupe(Finding.Edit, &.{
        .{ .region = inner.name_region, .replacement = outer.name },
        .{
            .region = .{ .start = inner.node.region.end, .end = outer.node.region.end },
            .replacement = "",
        },
    });
    return if (Call.losesComment(pass.source, edits)) &.{} else edits;
}

/// Whether the one other argument is a function that gives back its argument.
fn passesOn(source: *const Source, call: Call) bool {
    const lambda = onlyLambda(source, call) orelse return false;
    const argument = switch (source.ast.store.getPattern(lambda.argument)) {
        .ident => |identifier| source.ast.resolve(identifier.ident_tok),
        else => return false,
    };
    return switch (source.ast.store.getExpr(lambda.body)) {
        .ident => |identifier| std.mem.eql(u8, source.ast.resolve(identifier.token), argument),
        else => false,
    };
}

/// Whether a fold starts at 0 and keeps the larger of two numbers that are never below it.
fn findsLargest(source: *const Source, call: Call) bool {
    if (call.others.len != 2) return false;
    switch (source.ast.store.getExpr(call.others[0])) {
        inline .int, .typed_int => |number| {
            if (!std.mem.eql(u8, source.ast.resolve(number.token), "0")) return false;
        },
        else => return false,
    }
    if (source.ast.store.getExpr(call.others[1]) != .ident) return false;
    const function = source.textOf(Call.regionOf(source, call.others[1]));
    const type_name = std.mem.cutSuffix(u8, function, ".max") orelse return false;
    return for (unsigned_types) |unsigned| {
        if (std.mem.eql(u8, type_name, unsigned)) break true;
    } else false;
}

/// Whether the field to sort by is a number with something taken away from it, or a negation.
fn turnsOrderAround(source: *const Source, call: Call) bool {
    const lambda = onlyLambda(source, call) orelse return false;
    const tokens = source.ast.tokens;
    return switch (source.ast.store.getExpr(lambda.body)) {
        .unary_op => |negation| tokens.tokenTag(negation.operator) == .OpUnaryMinus,
        .bin_op => |subtraction| tokens.tokenTag(subtraction.operator) == .OpBinaryMinus and
            switch (source.ast.store.getExpr(subtraction.left)) {
                .int, .frac, .typed_int, .typed_frac => true,
                else => false,
            },
        else => false,
    };
}

const Lambda = struct { argument: Ast.Pattern.Idx, body: Ast.Expr.Idx };

/// The call's one other argument, if it's a lambda with one argument.
fn onlyLambda(source: *const Source, call: Call) ?Lambda {
    if (call.others.len != 1) return null;
    const lambda = switch (source.ast.store.getExpr(call.others[0])) {
        .lambda => |lambda| lambda,
        else => return null,
    };
    const arguments = source.ast.store.patternSlice(lambda.args);
    if (arguments.len != 1) return null;
    return .{ .argument = arguments[0], .body = lambda.body };
}

test "steps that one builtin does are found" {
    try testing.expectFindings(&rule,
        \\join = |groups| groups.join_map(|group| group)
        \\parse = |lines| lines.map(Item.parse).keep_oks(|parsed| parsed)
        \\fail = |lines| lines.map(|line| line.parse()).keep_errs(|parsed| parsed)
        \\highest = |levels| levels.fold(0, U64.max)
        \\smallest = |levels| levels.fold(0.U8, U8.max)
        \\ring = |items| items.keep_if(is_ring).last()
        \\first_ring = |items| items.keep_if(|item| item.is_ring()).first()?
        \\best = |items| items.sort_by(|item| 20 - score(item))
        \\best_first = |items| items.sort_by(|item| -item.score)
        \\
    ,
        \\1:24: `join_map` with a function that gives back its argument is `join()`
        \\2:23: `map` before a `keep_oks` that only passes on is `keep_oks` with `map`'s function
        \\3:22: `map` before a `keep_errs` that only passes on is `keep_errs` with `map`'s function
        \\4:27: `fold` with `U64.max` is `max() ?? 0`
        \\5:28: `fold` with `U8.max` is `max() ?? 0`
        \\6:22: `keep_if` then `last` goes through every item, so it's `find_last`
        \\7:28: `keep_if` then `first` goes through every item, so it's `find_first`
        \\8:22: `sort_by` with its order turned around is `sort_by_reversed`
        \\9:28: `sort_by` with its order turned around is `sort_by_reversed`
        \\
    );
}

test "steps are found over lines, through pipes and by their type's name" {
    try testing.expectFindings(&rule,
        \\parse = |lines|
        \\    lines
        \\        .map(
        \\            |line| line.trim(),
        \\        )
        \\        .keep_oks(
        \\            |parsed| parsed,
        \\        )
        \\
        \\piped = |lines| lines |> List.map(Item.parse) |> List.keep_oks(|parsed| parsed)
        \\named = |groups| List.join_map(groups, |group| group)
        \\
    ,
        \\3:4: `map` before a `keep_oks` that only passes on is `keep_oks` with `map`'s function
        \\10:26: `map` before a `keep_oks` that only passes on is `keep_oks` with `map`'s function
        \\11:18: `join_map` with a function that gives back its argument is `join()`
        \\
    );
}

test "steps that do more than one builtin are fine" {
    try testing.expectFindings(&rule,
        \\joined = |groups| groups.join_map(|group| group.items)
        \\other = |groups, item| groups.join_map(|group| item)
        \\field = |groups| groups.join_map(|group| Util.group)
        \\pairs = |groups| groups.join_map(|group, key| group)
        \\parsed = |lines| lines.map(Item.parse).keep_oks(|parsed| parsed.next())
        \\kept = |lines| lines.keep_oks(|parsed| parsed)
        \\apart = |lines| lines.map(Item.parse).rev().keep_oks(|parsed| parsed)
        \\signed = |levels| levels.fold(0, I64.max)
        \\from_one = |levels| levels.fold(1, U64.max)
        \\least = |levels| levels.fold(0, U64.min)
        \\counted = |items| items.keep_if(is_ring).len()
        \\all = |items| items.keep_if(is_ring).rev()
        \\sorted = |items| items.sort_by(|item| item.score - 20)
        \\summed = |items| items.sort_by(|item| 20 + item.score)
        \\shown = "groups.join_map(|group| group)"
        \\
        \\# Not groups.join_map(|group| group).
        \\own = |groups| Tree.join_map(groups, |group| group)
        \\
    , "");
}

test "the edit leaves one `keep_oks` with `map`'s function" {
    try testing.expectEdited(&rule,
        \\parse = |lines|
        \\    lines
        \\        .map(|line| line.trim())
        \\        .keep_oks(|parsed| parsed)
        \\        .len()
        \\
        \\fail = |lines| lines.map(Item.parse).keep_errs(|parsed| parsed)
        \\
    ,
        \\parse = |lines|
        \\    lines
        \\        .keep_oks(|line| line.trim())
        \\        .len()
        \\
        \\fail = |lines| lines.keep_errs(Item.parse)
        \\
    );
    const kept =
        \\parse = |lines|
        \\    lines
        \\        .map(|line| line.trim())
        \\        # Only the good ones.
        \\        .keep_oks(|parsed| parsed)
        \\
        \\piped = |lines| lines |> List.map(Item.parse) |> List.keep_oks(|parsed| parsed)
        \\
    ;
    try testing.expectEdited(&rule, kept, kept);
}
