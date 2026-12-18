//! `?` takes a handler for the error it returns: `value ? handler`, not
//! `value.map_err(handler)?`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Call = @import("../Call.zig");
const Rule = @import("../Rule.zig");
const testing = @import("../testing.zig");

pub const rule: Rule = .{
    .name = "try-handler",
    .summary = "A handler for an error `?` returns is after it, not in a `map_err`",
    .explanation =
    \\To change an error before `?` returns it, such as to say which input was wrong, put the
    \\function after the `?`, with spaces around it:
    \\
    \\    level = U64.from_str(text) ? |_| NotLevelUp              # This
    \\    level = U64.from_str(text).map_err(|_| NotLevelUp)?      # Not this
    \\
    \\`map_err` without a `?` right after it stays, and so does one whose handler is worked out by
    \\a call, as `?` only does that when there's an error.
    ,
    .origin = "Roc's langref, operators.md, `?` with a Handler, and errors.md, " ++
        "Returning Errors Early",

    // A project's own type can have a `map_err` that gives a `Try`, and nothing in the syntax says
    // whose `map_err` a method call is.
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    for (source.tree.nodes) |node| {
        const call = Call.of(source, node) orelse continue;
        if (!call.isOf("Try", "map_err") and !call.isOf("Try", "map_err!")) continue;
        if (call.others.len != 1) continue;
        switch (source.ast.store.getExpr(call.others[0])) {
            .lambda, .ident, .field_access => {},
            else => continue,
        }
        const question = source.tree.parentOf(node) orelse continue;
        switch (question.syntax) {
            .expression => |index| switch (source.ast.store.getExpr(index)) {
                .suffix_single_question => {},
                else => continue,
            },
            else => continue,
        }

        const operation = try call.operation(pass.arena, source, .{
            .operator = "?",
            .whole = question,
        });
        const message = if (operation.text) |text|
            try pass.arena.print("`?` takes the handler itself, so it's `{s}`", .{text})
        else
            try pass.arena.print(
                "`?` takes the handler itself, so it goes after ` ? ` and not in `{s}`",
                .{call.name},
            );
        try pass.report(
            .{ .start = call.name_region.start, .end = question.region.end },
            message,
            .{ .edits = operation.edits },
        );
    }
}

test "a `map_err` right before `?` is found" {
    try testing.expectFindings(&rule,
        \\level_in = |text, wrap| {
        \\    level = U64.from_str(text).map_err(|_| NotLevelUp)?
        \\    other = U64.from_str(text).map_err(wrap)? + 1
        \\    Ok(level + other)
        \\}
        \\
    ,
        \\2:29: `?` takes the handler itself, so it's `U64.from_str(text) ? |_| NotLevelUp`
        \\3:29: `?` takes the handler itself, so it's `(U64.from_str(text) ? wrap)`
        \\
    );
}

test "a handler with parentheses, one over more lines, and every way to call are found" {
    try testing.expectFindings(&rule,
        \\level_in! = |text, wrap!| {
        \\    level = text.next().map_err(|error| Bad(error, text.len()))?
        \\    logged = U64.from_str(text).map_err!(|_| wrap!(text))?
        \\    named = Try.map_err(U64.from_str(text), Util.wrap)?
        \\    piped = U64.from_str(text) |> Try.map_err(|_| Wrong)?
        \\    long = text
        \\        .split_first(",")
        \\        .map_err(
        \\            |_| Wrong,
        \\        )?
        \\    Ok((level, logged, named, piped, long))
        \\}
        \\
    ,
        \\2:22: `?` takes the handler itself, so it's `text.next() ? |error| Bad(error, text.len())`
        \\3:30: `?` takes the handler itself, so it's `U64.from_str(text) ? |_| wrap!(text)`
        \\4:10: `?` takes the handler itself, so it's `U64.from_str(text) ? Util.wrap`
        \\5:32: `?` takes the handler itself, so it's `U64.from_str(text) ? |_| Wrong`
        \\8:4: `?` takes the handler itself, so it goes after ` ? ` and not in `map_err`
        \\
    );
}

test "a `map_err` that `?` isn't right after, and one that isn't `Try`'s, are fine" {
    try testing.expectFindings(&rule,
        \\level_in = |text, wraps| {
        \\    # It was .map_err(wrap)? before.
        \\    shown = ".map_err(wrap)?"
        \\    tried = U64.from_str(text).map_err(|_| Wrong)
        \\    nested = U64.from_str(text).map_err(|error| wraps.get(error)?)
        \\    other = Parser.map_err(text, wraps)?
        \\    own = map_err(text, wraps)?
        \\    after = U64.from_str(text) ? |_| Wrong
        \\    made = U64.from_str(text).map_err(wraps.get(0)?)?
        \\    kept = U64.from_str(text).map_ok(|level| level + 1)?
        \\    passed = wraps.keep(U64.from_str(text).map_err(|_| Wrong))
        \\    chained = U64.from_str(text).map_err(|_| Wrong).is_ok()
        \\    Ok((shown, tried, nested, other, own, after, made, kept, passed, chained))
        \\}
        \\
    , "");
}

test "the edit puts the handler after `?`, in parentheses where something follows" {
    try testing.expectEdited(&rule,
        \\level_in! = |text, is_set, wrap!| {
        \\    level = U64.from_str(text).map_err(|_| Wrong)?
        \\    sum = 1 + U64.from_str(text).map_err(|_| Wrong)?
        \\    chained = text.first().map_err(|_| Empty)?.next().map_err(|_| Last)?
        \\    chosen = if is_set Try.map_err(level.first(), Util.wrap)? else 2
        \\    tested = if text.is_set().map_err(|_| Wrong)? 1 else 2
        \\    matched = match text.first().map_err(|_| Wrong)? {
        \\        1 => text.next().map_err(|_| Wrong)?
        \\        _ => 2
        \\    }
        \\    shown = "${text.name().map_err(|_| Wrong)?} and"
        \\    piped = text.first() |> Try.map_err(|_| Wrong)?
        \\    long = text
        \\        .split_first(",")
        \\        .map_err!(
        \\            |error| wrap!(error),
        \\        )?
        \\    items = [text.first().map_err(|_| Wrong)?, -text.last().map_err(|_| Wrong)?]
        \\    update = { ..text.all().map_err(|_| Wrong)?, count: text.len().map_err(|_| Wrong)? }
        \\    Ok((sum, chained, chosen, tested, matched, shown, piped, long, items, update))
        \\}
        \\
    ,
        \\level_in! = |text, is_set, wrap!| {
        \\    level = U64.from_str(text) ? |_| Wrong
        \\    sum = 1 + (U64.from_str(text) ? |_| Wrong)
        \\    chained = (text.first() ? |_| Empty).next() ? |_| Last
        \\    chosen = if is_set level.first() ? Util.wrap else 2
        \\    tested = if (text.is_set() ? |_| Wrong) 1 else 2
        \\    matched = match (text.first() ? |_| Wrong) {
        \\        1 => text.next() ? |_| Wrong
        \\        _ => 2
        \\    }
        \\    shown = "${(text.name() ? |_| Wrong)} and"
        \\    piped = text.first() ? |_| Wrong
        \\    long = text
        \\        .split_first(",") ? |error| wrap!(error)
        \\    items = [text.first() ? |_| Wrong, -(text.last() ? |_| Wrong)]
        \\    update = { ..(text.all() ? |_| Wrong), count: text.len() ? |_| Wrong }
        \\    Ok((sum, chained, chosen, tested, matched, shown, piped, long, items, update))
        \\}
        \\
    );
}

test "there's no edit when a comment would go, or the value needs parentheses" {
    const commented =
        \\level_in = |text| {
        \\    level = text
        \\        .first()
        \\        # Only letters.
        \\        .map_err(|_| Wrong)?
        \\    sum = Try.map_err(level |> next, |_| Wrong)?
        \\    Ok(sum)
        \\}
        \\
    ;
    try testing.expectFindings(&rule, commented,
        \\5:4: `?` takes the handler itself, so it goes after ` ? ` and not in `map_err`
        \\6:8: `?` takes the handler itself, so it goes after ` ? ` and not in `map_err`
        \\
    );
    try testing.expectEdited(&rule, commented, commented);
}
