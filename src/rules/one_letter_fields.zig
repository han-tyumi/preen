//! A field of a record has a name longer than one letter, in a type and where a record is built.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Rule = @import("../Rule.zig");
const testing = @import("../testing.zig");
const expectFindings = testing.expectFindings;
const isOneLetter = @import("one_letter_names.zig").isOneLetter;

pub const rule: Rule = .{
    .name = "one-letter-fields",
    .summary = "A field of a record says what it's for, so it's longer than one letter",
    .explanation =
    \\A field is read far from where the record is built, where one letter doesn't say what it is:
    \\
    \\    Stash : { tabs : U64, gold : U64 }    # This
    \\    Stash : { t : U64, g : U64 }          # Not this
    \\
    \\A field is found wherever a type is written with it or a record is built with it, as `x` is in
    \\`{ x: 8 }` and `{ x, side }`. It isn't found where a field is read, or where a pattern has it.
    \\Where a type in the same file has the name too, only the type is found: rename it there, and
    \\the compiler points at each record.
    \\`one-letter-tags` finds tags, and `one-letter-names` every other name.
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
    var names_in_types: std.StringHashMapUnmanaged(void) = .empty;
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
            const name = nameToFind(pass, field.name) orelse continue;
            try names_in_types.put(pass.arena, name, {});
            try report(pass, field.name, name);
        }
    }
    var values = pass.source.tree.every(.expression);
    while (values.next()) |written| switch (written.value) {
        inline .record, .record_builder => |record| {
            for (ast.store.recordFieldSlice(record.fields)) |index| {
                const field = ast.store.getRecordField(index).name;
                const name = nameToFind(pass, field) orelse continue;
                if (!names_in_types.contains(name)) try report(pass, field, name);
            }
        },
        else => {},
    };
}

/// The name of a field, if it's one to find.
fn nameToFind(pass: *const Rule.Pass, field: Ast.Token.Idx) ?[]const u8 {
    const name = pass.source.ast.resolve(field);
    return if (isOneLetterField(name) and !pass.allows(name)) name else null;
}

fn report(pass: *Rule.Pass, field: Ast.Token.Idx, name: []const u8) Allocator.Error!void {
    try pass.report(
        pass.source.ast.tokens.resolve(field),
        try pass.arena.print("`{s}` is a one-letter field, so name it for what it is", .{name}),
        .{},
    );
}

test "a field of one letter is found wherever a type is written with it" {
    try expectFindings(&rule,
        \\Point : { x : U64, top : U64, y ?: U64 }
        \\
        \\Corner := { p : { z : U64 }, _q : U64, f! : Str => {} }.{
        \\    move : { x : U64, .. }, List({ d : U64 }) -> [Moved({ m : U64 })]
        \\    move = |corner, _| {
        \\        moved : { n : U64 }
        \\        moved = corner.x
        \\        Moved(moved.n)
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

test "a field of one letter is found wherever a record is built with it" {
    try expectFindings(&rule,
        \\third = || {
        \\    x = 8
        \\    made = { x, side: { y: 1 }, z: _, f!: print! }
        \\    moved = { ..made, x: made.x + 1 }
        \\    Corner.{ w: moved.x }
        \\}
        \\
        \\both = { p: first, q: second }.Both
        \\
    ,
        \\3:11: `x` is a one-letter field, so name it for what it is
        \\3:22: `y` is a one-letter field, so name it for what it is
        \\3:30: `z` is a one-letter field, so name it for what it is
        \\3:36: `f!` is a one-letter field, so name it for what it is
        \\4:20: `x` is a one-letter field, so name it for what it is
        \\5:11: `w` is a one-letter field, so name it for what it is
        \\8:10: `p` is a one-letter field, so name it for what it is
        \\8:20: `q` is a one-letter field, so name it for what it is
        \\
    );
}

test "a field of one letter that a type in the file has is only found there" {
    try expectFindings(&rule,
        \\made = { x: 8, y: 1 }
        \\
        \\Point : { x : U64, _z : U64 }
        \\
        \\moved = { ..made, x: 9, y: 2, z: 3 }
        \\
        \\turn = |x| [X, x]
        \\
    ,
        \\1:16: `y` is a one-letter field, so name it for what it is
        \\3:11: `x` is a one-letter field, so name it for what it is
        \\3:20: `_z` is a one-letter field, so name it for what it is
        \\5:25: `y` is a one-letter field, so name it for what it is
        \\5:31: `z` is a one-letter field, so name it for what it is
        \\
    );
}

test "a field that the project lets through isn't found, and any other is" {
    try testing.expectFindingsIn(&rule, .{
        .roc =
        \\Point : { x : U64, y : U64, _x : U64, z : U64 }
        \\
        \\origin = { x: 0, y, w: 0 }
        \\
        ,
        .allowed_names = &.{ "x", "y" },
    },
        \\1:29: `_x` is a one-letter field, so name it for what it is
        \\1:39: `z` is a one-letter field, so name it for what it is
        \\3:21: `w` is a one-letter field, so name it for what it is
        \\
    );
}

test "a field that's read or in a pattern, a longer one, and other names aren't found" {
    try expectFindings(&rule,
        \\app [main!] { p: platform "main.roc" }
        \\
        \\T(a) : { left : a, top : [X, Y(a)] }
        \\
        \\Packed := { left : U64, _ : U32 }
        \\
        \\origin = { ..z, left: X, top: y }
        \\
        \\left = |{ x: from_left, y, .. }| from_left + y + origin.x
        \\
        \\main! = |_| Ok({})
        \\
    , "");
}
