//! A file's tests come last: what the code above the first top-level `expect` uses isn't below it.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const binding = @import("../binding.zig");
const Rule = @import("../Rule.zig");
const expectFindings = @import("../testing.zig").expectFindings;

pub const rule: Rule = .{
    .name = "tests-last",
    .summary = "What the code uses comes before the file's first top-level `expect`",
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
    \\Not `factor` below the `expect`, where `sample` is.
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    const ast = source.ast;
    const statements = ast.store.statementSlice(ast.store.getFile().statements);
    const first_test = for (statements, 0..) |index, position| {
        if (ast.store.getStatement(index) == .expect) break position;
    } else return;

    const test_region = source.regionOf(
        ast.store.getStatement(statements[first_test]).to_tokenized_region(),
    );
    var used: std.AutoHashMapUnmanaged(Ast.Statement.Idx, void) = .empty;
    for (try binding.references(pass.arena, source)) |reference| {
        if (reference.region.start.offset >= test_region.start.offset) continue;
        try used.put(pass.arena, reference.target.statement, {});
    }

    const below = statements[first_test + 1 ..];
    for (below, 0..) |index, position| {
        const statement = ast.store.getStatement(index);
        if (position > 0) {
            const previous = ast.store.getStatement(below[position - 1]);
            if (source.tree.isAnnotatedBy(statement, previous)) continue;
        }
        const is_annotation = position + 1 < below.len and
            source.tree.isAnnotatedBy(ast.store.getStatement(below[position + 1]), statement);
        if (!used.contains(if (is_annotation) below[position + 1] else index)) continue;
        const token = source.tree.nameOf(statement) orelse continue;
        try pass.report(
            ast.tokens.resolve(token),
            try pass.arena.print(
                "the code above the tests uses `{s}`, so it goes above them too",
                .{ast.resolve(token)},
            ),
            .{},
        );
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
