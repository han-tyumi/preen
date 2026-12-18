//! A builtin's function is called on its value: `items.len()`, not `List.len(items)`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const binding = @import("../binding.zig");
const Call = @import("../Call.zig");
const Finding = @import("../Finding.zig");
const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const testing = @import("../testing.zig");

pub const rule: Rule = .{
    .name = "method-calls",
    .summary = "A function of `Str`, `List` or a number type is called on its value",
    .explanation =
    \\A function whose first argument is of the type it belongs to is called on that value:
    \\
    \\    items.len()        # This
    \\    List.len(items)    # Not this
    \\
    \\One whose first argument is something else keeps its type's name, as in
    \\`Str.join_with(lines, ", ")` and `U64.from_str(text)`.
    \\
    \\A number that could be of more than one type needs its type on it: `5.U64.to_str()`.
    ,
    .origin = "A project's own choice. Roc's langref, static-dispatch.md, Calling Methods, " ++
        "allows both, and its examples mostly use this one",
    .is_default = false,
    .check = check,
};

/// A builtin type, and the functions in its block that don't take a value of it first, or whose
/// annotation is `_` and so doesn't say. Every other one is a method.
const Builtin = struct { name: []const u8, apart: []const []const u8 };

const builtins = [_]Builtin{
    .{ .name = "Str", .apart = &str },
    .{ .name = "List", .apart = &list },
    .{ .name = "U8", .apart = &byte },
    .{ .name = "U16", .apart = &integer },
    .{ .name = "U32", .apart = &integer },
    .{ .name = "U64", .apart = &integer },
    .{ .name = "U128", .apart = &integer },
    .{ .name = "I8", .apart = &byte },
    .{ .name = "I16", .apart = &integer },
    .{ .name = "I32", .apart = &integer },
    .{ .name = "I64", .apart = &integer },
    .{ .name = "I128", .apart = &integer },
    .{ .name = "Dec", .apart = &decimal },
    .{ .name = "F32", .apart = &float },
    .{ .name = "F64", .apart = &float },
};

const str = [_][]const u8{
    "parser_for",
    "encoder_for",
    "with_capacity",
    "from_utf8_lossy",
    "from_utf8",
    "from_utf16_le",
    "from_utf16_le_lossy",
    "from_utf16_be",
    "from_utf16_be_lossy",
    "from_utf16_bom",
    "from_utf16_bom_lossy",
    "from_utf32_le",
    "from_utf32_le_lossy",
    "from_utf32_be",
    "from_utf32_be_lossy",
    "from_utf32_bom",
    "from_utf32_bom_lossy",
    "from_interpolation",
    "join_with",
    "inspect",
    "decode",
};

const list = [_][]const u8{
    "parser_for",
    "from_iter",
    "with_capacity",
    "single",
    "repeat",
    "encoder_for",
    "decode",
};

const byte = [_][]const u8{
    "parser_for",
    "encoder_for",
    "default",
    "from_int_digits",
} ++ parsed;

const integer = [_][]const u8{
    "parser_for",
    "encoder_for",
    "default",
    "from_le_bytes",
    "from_int_digits",
} ++ parsed;

const decimal = [_][]const u8{
    "parser_for",
    "encoder_for",
    "default",
    "from_attos",
    "atan2",
    "from_int_digits",
    "from_dec_digits",
} ++ parsed;

const float = [_][]const u8{
    "parser_for",
    "encoder_for",
    "default",
    "from_bits",
    "is_eq",
    "atan2",
    "from_int_digits",
    "from_dec_digits",
} ++ parsed;

const parsed = [_][]const u8{
    "from_numeral",
    "from_str",
    "from_str_prefix",
    "from_utf8_prefix",
    "decode",
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const source = pass.source;
    for (source.tree.nodes) |node| {
        const call = Call.of(source, node) orelse continue;
        const function = call.function orelse continue;
        const type_name = function.qualifier orelse continue;
        if (!isMethod(type_name, call.name)) continue;
        try pass.report(
            call.regionFromName(),
            try message(pass, call, type_name),
            .{ .edits = try asMethod(pass, call, type_name) },
        );
    }
}

fn isMethod(type_name: []const u8, name: []const u8) bool {
    const builtin = for (builtins) |builtin| {
        if (std.mem.eql(u8, builtin.name, type_name)) break builtin;
    } else return false;
    return for (builtin.apart) |apart| {
        if (std.mem.eql(u8, apart, name)) break false;
    } else true;
}

fn message(pass: *Rule.Pass, call: Call, type_name: []const u8) Allocator.Error![]const u8 {
    const source = pass.source;
    const text = source.textOf(Call.regionOf(source, call.value));
    if (!Call.isOneLine(text)) return pass.arena.print(
        "`{s}.{s}` is a method, so it's `.{s}` after its first argument",
        .{ type_name, call.name, call.name },
    );
    const value = if (needsSuffix(source, call.value))
        try pass.arena.print("{s}.{s}", .{ text, type_name })
    else if (!Call.bindsTightly(source, call.value))
        try pass.arena.print("({s})", .{text})
    else
        text;
    return pass.arena.print("`{s}.{s}` is a method, so it's `{s}.{s}({s})`", .{
        type_name,
        call.name,
        value,
        call.name,
        if (call.others.len > 0) "…" else "",
    });
}

/// Whether a value is a literal that only the function's type makes a number of that type.
fn needsSuffix(source: *const Source, value: Ast.Expr.Idx) bool {
    return switch (source.ast.store.getExpr(value)) {
        .int, .frac => true,
        .single_quote => |quoted| quoted.type_suffix == null,
        else => false,
    };
}

/// The edits that call the function on its value. There are none unless the file says the value has
/// the type, as the function's name may be all that gives it one: `number.to_str()` is another
/// function's when nothing else makes `number` a `U64`.
fn asMethod(
    pass: *Rule.Pass,
    call: Call,
    type_name: []const u8,
) Allocator.Error![]const Finding.Edit {
    const source = pass.source;
    if (!hasType(source, call, type_name)) return &.{};
    const value = Call.regionOf(source, call.value);
    const edits = try pass.arena.dupe(Finding.Edit, &.{
        .{ .region = .{ .start = call.node.region.start, .end = value.start }, .replacement = "" },
        if (call.others.len > 0) others: {
            const next = Call.regionOf(source, call.others[0]).start;
            const until_next = source.text[value.end.offset..next.offset];

            // The next argument stays on a line of its own, as `roc fmt` lays out a call that
            // takes more than one line.
            const line_break = if (std.mem.findScalar(u8, until_next, '\n')) |newline|
                until_next[newline..]
            else
                "";
            break :others .{
                .region = .{ .start = value.end, .end = next },
                .replacement = try pass.arena.print(".{s}({s}", .{ call.name, line_break }),
            };
        } else .{
            .region = .{ .start = value.end, .end = call.node.region.end },
            .replacement = try pass.arena.print(".{s}()", .{call.name}),
        },
    });
    return if (Call.losesComment(source, edits)) &.{} else edits;
}

/// Whether the file says a call's value has a type: it's a literal of that type, or a name with
/// the type in its annotation.
fn hasType(source: *const Source, call: Call, type_name: []const u8) bool {
    return switch (source.ast.store.getExpr(call.value)) {
        .string => std.mem.eql(u8, type_name, "Str"),
        .list => std.mem.eql(u8, type_name, "List"),
        .typed_int, .typed_frac => true,
        .ident => |identifier| {
            const name = source.ast.resolve(identifier.token);
            const bound = binding.bindingOf(source, call.node, name) orelse return false;
            const annotated = typeNameOf(source, bound.annotation() orelse return false);
            return std.mem.eql(u8, annotated orelse return false, type_name);
        },
        else => false,
    };
}

/// `List` for `List(item)`, and `Str` for `Str`.
fn typeNameOf(source: *const Source, annotation: Ast.TypeAnno.Idx) ?[]const u8 {
    const store = &source.ast.store;
    return switch (store.getTypeAnno(annotation)) {
        .ty => |named| if (named.qualifiers.span.len > 0) null else source.ast.resolve(named.token),
        .apply => |apply| typeNameOf(source, store.typeAnnoSlice(apply.args)[0]),
        else => null,
    };
}

test "the functions that aren't methods are the ones `Builtin.roc` says" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), "Builtin.roc", @embedFile("Builtin.roc"));
    for (builtins) |builtin| {
        errdefer std.debug.print("in {s}\n", .{builtin.name});
        const apart = try functionsApart(arena.allocator(), &source, builtin.name);
        try std.testing.expectEqualStrings(
            try std.mem.join(arena.allocator(), " ", apart),
            try std.mem.join(arena.allocator(), " ", builtin.apart),
        );
    }
}

/// The functions in a builtin type's block whose annotation doesn't have that type first. A
/// constant isn't one: its annotation is a type's name.
fn functionsApart(
    arena: Allocator,
    source: *const Source,
    type_name: []const u8,
) ![]const []const u8 {
    const store = &source.ast.store;
    var statements = source.tree.every(.statement);
    const associated = while (statements.next()) |statement| {
        const declaration = switch (statement.value) {
            .type_decl => |declaration| declaration,
            else => continue,
        };
        const header = try store.getTypeHeader(declaration.header);
        if (std.mem.eql(u8, source.ast.resolve(header.name), type_name)) {
            break declaration.associated orelse return error.TypeWithoutFunctions;
        }
    } else return error.TypeNotInBuiltin;

    var apart: std.ArrayList([]const u8) = .empty;
    for (store.statementSlice(associated.statements)) |statement| {
        const annotated = switch (store.getStatement(statement)) {
            .type_anno => |annotated| annotated,
            else => continue,
        };
        switch (store.getTypeAnno(annotated.anno)) {
            .@"fn" => |function| {
                const arguments = store.typeAnnoSlice(function.args);
                const first = if (arguments.len > 0) typeNameOf(source, arguments[0]) else null;
                if (std.mem.eql(u8, first orelse "", type_name)) continue;
            },
            .ty => continue,
            else => {},
        }
        try apart.append(arena, source.ast.resolve(annotated.name));
    }
    return apart.items;
}

test "a function called by its type's name is found when its value comes first" {
    try testing.expectFindings(&rule,
        \\sizes = |items, text, count, rate| {
        \\    size = List.len(items)
        \\    both = List.map2(items, text.to_utf8(), |item, byte| (item, byte))
        \\    named = Str.concat("a", text)
        \\    digits = U64.to_str(count + 1)
        \\    number = U8.to_u64(5)
        \\    letter = U8.to_u64('a')
        \\    half = F64.div_by(rate, 2)
        \\    piped = items |> List.map(Str.trim) |> List.len
        \\    long = List.keep_if(
        \\        items.map(
        \\            Str.trim,
        \\        ),
        \\        Str.is_empty,
        \\    )
        \\    (size, both, named, digits, number, letter, half, piped, long)
        \\}
        \\
    ,
        \\2:9: `List.len` is a method, so it's `items.len()`
        \\3:9: `List.map2` is a method, so it's `items.map2(…)`
        \\4:10: `Str.concat` is a method, so it's `"a".concat(…)`
        \\5:11: `U64.to_str` is a method, so it's `(count + 1).to_str()`
        \\6:11: `U8.to_u64` is a method, so it's `5.U8.to_u64()`
        \\7:11: `U8.to_u64` is a method, so it's `'a'.U8.to_u64()`
        \\8:9: `F64.div_by` is a method, so it's `rate.div_by(…)`
        \\9:19: `List.map` is a method, so it's `items.map(…)`
        \\9:41: `List.len` is a method, so it's `(items |> List.map(Str.trim)).len()`
        \\10:9: `List.keep_if` is a method, so it's `.keep_if` after its first argument
        \\
    );
}

test "a function that takes something else first, or isn't called, keeps its type's name" {
    try testing.expectFindings(&rule,
        \\sizes = |items, text, bytes| {
        \\    made = [Str.join_with(items, ", "), Str.from_utf8_lossy(bytes), Str.inspect(bytes)]
        \\    lists = [List.repeat(0, 5), List.single(1), List.from_iter(items.iter())]
        \\    empty = List.with_capacity(5)
        \\    level = U64.from_str(text)?
        \\    angle = F64.atan2({ y: 1, x: 2 })
        \\    given = items.map(Str.trim).map(U64.to_str)
        \\    sized = items.len()
        \\    other = Dict.len(items)
        \\    own = Item.len(items)
        \\    shown = "List.len(items)"
        \\
        \\    # Not List.len(items).
        \\    (made, lists, empty, level, angle, given, sized, other, own, shown)
        \\}
        \\
    , "");
}

test "the edit calls the function on a value whose type the file says" {
    try testing.expectEdited(&rule,
        \\sizes : List(Str), Str, U64 -> List(Str)
        \\sizes = |items, text, count| {
        \\    wide : U8
        \\    wide = 5
        \\    size = [List.len(items), List.len([1, 2]), U64.max(count, 2), U8.to_u64( wide )]
        \\    texts = [Str.concat("a", text), Str.trim("a ${text}"), U64.to_str(5.U64)]
        \\    piped = items |> List.map(|item| Str.concat(text, item))
        \\    counted = items |> List.len
        \\    List.map2(
        \\        items,
        \\        texts,
        \\        |item, other| item.concat(other),
        \\    ).concat(piped).take_first(size.len() + counted)
        \\}
        \\
    ,
        \\sizes : List(Str), Str, U64 -> List(Str)
        \\sizes = |items, text, count| {
        \\    wide : U8
        \\    wide = 5
        \\    size = [items.len(), [1, 2].len(), count.max(2), wide.to_u64()]
        \\    texts = ["a".concat(text), "a ${text}".trim(), 5.U64.to_str()]
        \\    piped = items.map(|item| text.concat(item))
        \\    counted = items.len()
        \\    items.map2(
        \\        texts,
        \\        |item, other| item.concat(other),
        \\    ).concat(piped).take_first(size.len() + counted)
        \\}
        \\
    );
}

test "there's no edit when the type isn't said, or a comment would go" {
    const kept =
        \\shown : U64, Count, { size : U64 } -> Str
        \\shown = |count, other, { size }| {
        \\    by_size = |number| U64.to_str(number)
        \\    one = U64.to_str(5)
        \\    sum = U64.to_str(count + 1)
        \\    total = U64.to_str(other)
        \\    field = U64.to_str(size)
        \\    from_list = List.len(count.items)
        \\    elsewhere = U64.to_str(Util.count)
        \\    noted = U64.to_str(
        \\        # How many there are.
        \\        count,
        \\    )
        \\    [by_size(5), one, sum, total, field, from_list, elsewhere, noted].concat([])
        \\}
        \\
    ;
    try testing.expectEdited(&rule, kept, kept);
}
