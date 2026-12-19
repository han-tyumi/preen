//! A file's tests come last: none of its code is below the first top-level `expect`, and nothing
//! that only tests use is above the code.

const std = @import("std");
const Allocator = std.mem.Allocator;

const binding = @import("../binding.zig");
const Rule = @import("../Rule.zig");
const Scope = @import("../Scope.zig");
const expectFindings = @import("../testing.zig").expectFindings;

pub const rule: Rule = .{
    .name = "tests-last",
    .summary = "A file's top-level `expect`s come after its code, with what only they use",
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
    \\Not `factor` below the `expect`, where `sample` is, or `sample` above `double`. It can be on
    \\either side of the `expect`.
    \\
    \\What a file exposes is code, and so is everything it uses. A file with a header exposes what
    \\that lists. One without exposes the type that has the file's name, or its `main!`. So `main!`
    \\isn't below an `expect`, though nothing in the file uses it.
    \\
    \\What nothing uses is left alone, and so is what it uses, unless code does too. In a file that
    \\exposes nothing, the rule finds only what's below the first `expect` and used above it.
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const ast = pass.source.ast;
    const scope: Scope = try .init(pass.arena, pass.source, .{
        .references = try binding.references(pass.arena, pass.source),
        .place = .{ .statements = ast.store.getFile().statements, .block = null },
    });
    const first_test = for (scope.units, 0..) |unit, index| {
        if (unit.kind == .@"test") break index;
    } else return;

    var code_end: usize = 0;
    for (scope.units[0..first_test], 1..) |unit, next| {
        if (unit.role.isCode()) code_end = next;
    }
    for (scope.units[0..code_end]) |unit| {
        const token = unit.name orelse continue;
        if (unit.role != .for_tests) continue;
        try pass.report(
            ast.tokens.resolve(token),
            try pass.arena.print(
                "only the tests use `{s}`, so it goes below the code",
                .{ast.resolve(token)},
            ),
            .{},
        );
    }

    for (scope.units[first_test..], first_test..) |unit, index| {
        const token = unit.name orelse continue;
        const name = ast.resolve(token);
        const is_used_above = for (scope.usesOf(index)) |use| {
            if (use.user < first_test) break true;
        } else false;
        const message = if (is_used_above)
            try pass.arena.print(
                "the code above the tests uses `{s}`, so it goes above them too",
                .{name},
            )
        else switch (unit.role) {
            .exposed => try pass.arena.print(
                "the file exposes `{s}`, so it goes above the tests",
                .{name},
            ),
            .internal => try pass.arena.print(
                "what the file exposes uses `{s}`, so it goes above the tests too",
                .{name},
            ),
            .for_tests, .unknown => continue,
        };
        try pass.report(ast.tokens.resolve(token), message, .{});
    }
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

test "what the file exposes below the tests is found, with what that uses" {
    try expectFindings(&rule,
        \\app [main!] { pf: platform "platform/main.roc" }
        \\
        \\Level :: [].{
        \\    first : () -> U64
        \\    first = || 1
        \\}
        \\
        \\expect Level.first() == 1
        \\
        \\main! : List(Str) => Try({}, [Exit(I32)])
        \\main! = |_arguments| finish()
        \\
        \\finish = || Ok(done)
        \\
        \\expect finish() == Ok({})
        \\
        \\done : Nothing
        \\done = {}
        \\
        \\Nothing : {}
        \\
    ,
        \\10:1: the file exposes `main!`, so it goes above the tests
        \\13:1: what the file exposes uses `finish`, so it goes above the tests too
        \\17:1: what the file exposes uses `done`, so it goes above the tests too
        \\20:1: what the file exposes uses `Nothing`, so it goes above the tests too
        \\
    );
    try expectFindings(&rule,
        \\size = 2
        \\
        \\expect size == 2
        \\
        \\## Sizes.
        \\Example :: [].{
        \\    double = size * 2
        \\}
        \\
    ,
        \\6:1: the file exposes `Example`, so it goes above the tests
        \\
    );
}

test "what only the tests use above the code is found" {
    try expectFindings(&rule,
        \\helper : U64
        \\helper = 2
        \\
        \\Example :: [].{
        \\    first : () -> U64
        \\    first = || 1
        \\}
        \\
        \\expect Example.first() + helper == 3
        \\
    ,
        \\1:1: only the tests use `helper`, so it goes below the code
        \\
    );

    // The code uses these too.
    try expectFindings(&rule,
        \\Amount : U64
        \\
        \\size : Amount
        \\size = 2
        \\
        \\Example :: [].{
        \\    first : () -> U64
        \\    first = || size
        \\}
        \\
        \\expect Example.first() == 2
        \\
    , "");
    try expectFindings(&rule,
        \\app [main!] { pf: platform "platform/main.roc" }
        \\
        \\Sample : { prices : List(U64) }
        \\
        \\prices = [1, 2]
        \\
        \\main! = |_arguments| Ok(total([]))
        \\
        \\sample : Sample
        \\sample = {
        \\    prices
        \\}
        \\
        \\total = |list| list.sum()
        \\
        \\expected = 3
        \\
        \\expect total([]) == 0
        \\
        \\expect total(sample.prices) == expected
        \\
    ,
        \\3:1: only the tests use `Sample`, so it goes below the code
        \\5:1: only the tests use `prices`, so it goes below the code
        \\9:1: only the tests use `sample`, so it goes below the code
        \\
    );
}

test "above the code, what nothing uses, what that uses, and the code itself are fine" {
    try expectFindings(&rule,
        \\size = 2
        \\
        \\unused = || part
        \\
        \\part = || detail
        \\
        \\detail = 1
        \\
        \\Example :: [].{
        \\    first : () -> U64
        \\    first = || size
        \\}
        \\
        \\expect Example.first() + size == 4
        \\
        \\expect part() == detail
        \\
    , "");
    try expectFindings(&rule,
        \\helper = 2
        \\
        \\Shelf :: [].{
        \\    first = || 1
        \\}
        \\
        \\expect Shelf.first() + helper == 3
        \\
    , "");
    try expectFindings(&rule,
        \\Example :: [].{
        \\    first = || 1
        \\}
        \\
        \\helper = 2
        \\
        \\unused = 3
        \\
        \\expect Example.first() + helper == 3
        \\
    , "");
}

test "below the tests, what nothing uses and what isn't known to be exposed are fine" {
    try expectFindings(&rule,
        \\app [main!] { json: "json.roc", pf: platform "platform/main.roc" }
        \\
        \\main! = |_arguments| Ok({})
        \\
        \\expect main!([]) == Ok(json)
        \\
        \\json = {}
        \\
        \\Example :: [].{
        \\    unused = other
        \\}
        \\
        \\other = 1
        \\
    , "");
    try expectFindings(&rule,
        \\size = 2
        \\
        \\expect size == 2
        \\
        \\Shelf :: [].{
        \\    double = size * half
        \\}
        \\
        \\half = 1
        \\
    , "");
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
