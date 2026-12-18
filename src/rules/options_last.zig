//! A function takes its options, a closed record, as its last argument.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Rule = @import("../Rule.zig");
const expectFindings = @import("../testing.zig").expectFindings;

pub const rule: Rule = .{
    .name = "options-last",
    .summary = "A function takes its options record as its last argument",
    .explanation =
    \\A function takes the values it's about first, then its options, which are a record, last. So
    \\no closed record comes before another argument in a function's annotation:
    \\
    \\    padded : Str, { width : U64, with : U8 } -> Str    # This
    \\    padded : { width : U64, with : U8 }, Str -> Str    # Not this
    \\
    \\A record with `..` is a value with at least those fields, not options, so it can come
    \\anywhere. So can a record with a name, such as a `Point`.
    ,
    .origin = "A project's own choice, which Roc's documents don't ask for",
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    var signatures = source.tree.signatures();
    while (signatures.next()) |signature| {
        if (signature.arguments.len == 0) continue;
        for (signature.arguments[0 .. signature.arguments.len - 1]) |argument| {
            const record = switch (source.tree.typeWithoutParentheses(argument)) {
                .record => |record| record,
                else => continue,
            };
            if (record.ext != .closed) continue;
            try pass.report(
                source.regionOf(record.region),
                try pass.arena.print(
                    "`{s}` takes this record before its last argument, where options go",
                    .{source.ast.resolve(signature.name)},
                ),
                .{},
            );
        }
    }
}

test "a closed record before the last argument is found" {
    try expectFindings(&rule,
        \\Module :: [].{
        \\    ## Options first.
        \\    placed! : { left : U32 }, Str => {}
        \\}
        \\
        \\between : Str, ({ left : U32, top : U32 }), U64 -> Str
        \\
        \\long :
        \\    Str,
        \\    { left : { top : U32, .. } },
        \\    {},
        \\    { width : U32 }
        \\        -> Str
        \\
    ,
        \\3:12: `placed!` takes this record before its last argument, where options go
        \\6:17: `between` takes this record before its last argument, where options go
        \\10:2: `long` takes this record before its last argument, where options go
        \\11:2: `long` takes this record before its last argument, where options go
        \\
    );
}

test "a record that's last, open, named or inside another type is fine" {
    try expectFindings(&rule,
        \\Point : { left : U32, top : U32 }
        \\
        \\decide : Item, Profile, { worn : List(Item), level : U64 } -> Verdict
        \\decide = |item, profile, { worn, level }| verdict
        \\
        \\none : () -> U64
        \\none = || 0
        \\
        \\is_gold : { text : Str, left : U32, .. }, U32 -> Bool
        \\is_gold = |line, side| line.left > side
        \\
        \\is_silver : { left : U32, ..others }, U32 -> Bool
        \\
        \\distance : Point, Point -> F64
        \\
        \\all : List({ left : U32 }), ({ left : U32 }, U32 -> Bool), U32 -> Bool
        \\
        \\pair : ({ left : U32 }, U32)
        \\
        \\Module :: [].{
        \\    ## A record that's the value.
        \\    show! : { lines : List(Str), seconds : U32 } => {}
        \\}
        \\
    , "");
}
