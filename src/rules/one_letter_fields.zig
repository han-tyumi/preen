//! A field in a record's type has a name longer than one letter.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Rule = @import("../Rule.zig");
const testing = @import("../testing.zig");
const expectFindings = testing.expectFindings;
const isOneLetter = @import("one_letter_names.zig").isOneLetter;

pub const rule: Rule = .{
    .name = "one-letter-fields",
    .summary = "A field in a record's type says what it's for, so it's longer than one letter",
    .explanation =
    \\A field is read far from the type that has it, where one letter doesn't say what it is:
    \\
    \\    Stash : { tabs : U64, gold : U64 }    # This
    \\    Stash : { t : U64, g : U64 }          # Not this
    \\
    \\A field is found wherever a type is written with it, and not where a value or a pattern uses
    \\it. `one-letter-tags` finds tags, and `one-letter-names` every other name.
    \\
    \\`allow` in `preen.roc` is for a field that something outside the project spells, such as its
    \\platform. A name in it isn't found anywhere:
    \\
    \\    preen = {
    \\        allow: [{ rule: "one-letter-fields", names: ["x", "y"] }],
    \\    }
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .could_find = isOneLetterField,
    .check = check,
};

fn isOneLetterField(name: []const u8) bool {
    return isOneLetter(name) and !std.ascii.isUpper(name[0]);
}

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const ast = pass.source.ast;
    var types = pass.source.tree.every(.type_annotation);
    while (types.next()) |written| {
        const record = switch (written.value) {
            .record => |record| record,
            else => continue,
        };
        for (ast.store.annoRecordFieldSlice(record.fields)) |index| {
            const field = ast.store.getAnnoRecordField(index) catch |err| switch (err) {
                // The field didn't parse, so it has no name.
                error.MalformedNode => continue,
            };
            const name = ast.resolve(field.name);
            if (!isOneLetterField(name) or pass.allows(name)) continue;
            try pass.report(
                ast.tokens.resolve(field.name),
                try pass.arena.print(
                    "`{s}` is a one-letter field, so name it for what it is",
                    .{name},
                ),
                .{},
            );
        }
    }
}

test "a field of one letter is found wherever a type is written with it" {
    try expectFindings(&rule,
        \\Point : { x : U64, top : U64, y ?: U64 }
        \\
        \\Corner := { p : { z : U64 }, _q : U64, f! : Str => {} }.{
        \\    move : { x : U64, .. }, List({ d : U64 }) -> [Moved({ m : U64 })]
        \\    move = |corner, _| {
        \\        moved : { n : U64 }
        \\        moved = { n: corner.x }
        \\        Moved({ m: moved.n })
        \\    }
        \\}
        \\
    ,
        \\1:11: `x` is a one-letter field, so name it for what it is
        \\1:31: `y` is a one-letter field, so name it for what it is
        \\3:13: `p` is a one-letter field, so name it for what it is
        \\3:19: `z` is a one-letter field, so name it for what it is
        \\3:30: `_q` is a one-letter field, so name it for what it is
        \\3:40: `f!` is a one-letter field, so name it for what it is
        \\4:11: `x` is a one-letter field, so name it for what it is
        \\4:33: `d` is a one-letter field, so name it for what it is
        \\4:56: `m` is a one-letter field, so name it for what it is
        \\6:13: `n` is a one-letter field, so name it for what it is
        \\
    );
}

test "a field that the project lets through isn't found, and any other is" {
    try testing.expectFindingsIn(&rule, .{
        .roc =
        \\Point : { x : U64, y : U64, _x : U64, z : U64 }
        \\
        ,
        .allowed_names = &.{ "x", "y" },
    },
        \\1:29: `_x` is a one-letter field, so name it for what it is
        \\1:39: `z` is a one-letter field, so name it for what it is
        \\
    );
}

test "a field in a value or a pattern, a longer one, and other names aren't found" {
    try expectFindings(&rule,
        \\app [main!] { p: platform "main.roc" }
        \\
        \\T(a) : { left : a, top : [X, Y(a)] }
        \\
        \\Packed := { left : U64, _ : U32 }
        \\
        \\origin = { x: 0, y: 0 }
        \\
        \\left = |{ x: from_left, y, .. }| from_left + y + origin.x
        \\
        \\main! = |_| Ok({})
        \\
    , "");
}
