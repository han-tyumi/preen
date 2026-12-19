//! Reads the `preen` record of a config, and says what's wrong with one it can't read. Everything
//! else in the file is left alone.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const Ast = @import("parse").AST;

const arguments = @import("arguments.zig");
const Misspelling = arguments.Misspelling;
const Rule = @import("Rule.zig");
const rules = @import("rules.zig");
const Source = @import("Source.zig");

pub const Contents = struct {
    choices: []const rules.Choice,

    /// In the order of the file. When there are any, the choices aren't all there.
    mistakes: []const Mistake,
};

pub const Mistake = struct {
    /// Null when what's wrong is that something isn't there.
    region: ?base.Region,
    kind: Kind,

    pub const Kind = union(enum) {
        missing_record,

        /// The name of what's there more than once.
        repeated: []const u8,
        not_a_record,
        unknown_field: Misspelling,
        not_a_list: Field,
        not_a_plain_string,
        unknown_rule: Misspelling,

        /// The name of a rule.
        on_and_off: []const u8,
    };
};

pub const Field = enum { on, off };

/// Assumes that `source` has no syntax errors.
pub fn read(
    arena: Allocator,
    source: *const Source,
    known_rules: []const *const Rule,
) Allocator.Error!Contents {
    var reader: Reader = .{ .arena = arena, .source = source, .known_rules = known_rules };
    try reader.readFile();
    return .{ .choices = reader.choices.items, .mistakes = reader.mistakes.items };
}

const Reader = struct {
    arena: Allocator,
    source: *const Source,
    known_rules: []const *const Rule,
    choices: std.ArrayList(rules.Choice) = .empty,
    mistakes: std.ArrayList(Mistake) = .empty,

    fn readFile(reader: *Reader) Allocator.Error!void {
        const store = &reader.source.ast.store;
        var is_found = false;
        for (store.statementSlice(store.getFile().statements)) |index| {
            const statement = store.getStatement(index);
            const definition = switch (statement) {
                .decl => |definition| definition,
                else => continue,
            };
            const name = reader.source.tree.nameOf(statement) orelse continue;
            if (!std.mem.eql(u8, reader.source.ast.resolve(name), "preen")) continue;
            if (is_found) {
                try reader.addMistake(
                    .{ .start = name, .end = name + 1 },
                    .{ .repeated = "preen" },
                );
            } else {
                try reader.readRecord(store.getExpr(definition.body));
            }
            is_found = true;
        }
        if (!is_found) try reader.mistakes.append(
            reader.arena,
            .{ .region = null, .kind = .missing_record },
        );
    }

    fn readRecord(reader: *Reader, value: Ast.Expr) Allocator.Error!void {
        const ast = reader.source.ast;
        const record = switch (value) {
            .record => |record| record,
            else => return reader.addMistake(value.to_tokenized_region(), .not_a_record),
        };
        if (record.ext) |other| {
            const region = ast.store.getExpr(other).to_tokenized_region();
            try reader.addMistake(region, .not_a_record);
        }
        var are_found: std.enums.EnumSet(Field) = .empty;
        for (ast.store.recordFieldSlice(record.fields)) |index| {
            const field = ast.store.getRecordField(index);
            const name_region: Ast.TokenizedRegion =
                .{ .start = field.name, .end = field.name + 1 };
            const written = ast.resolve(field.name);
            const name = std.meta.stringToEnum(Field, written) orelse {
                // `off` is first, as it's closest to a name with another letter for one of its own.
                const misspelling: Misspelling =
                    try .of(reader.arena, written, &.{ "off", "on" });
                try reader.addMistake(name_region, .{ .unknown_field = misspelling });
                continue;
            };
            if (are_found.contains(name)) {
                try reader.addMistake(name_region, .{ .repeated = written });
                continue;
            }
            are_found.insert(name);
            if (field.value.asSupplied()) |supplied| {
                try reader.readList(name, ast.store.getExpr(supplied));
            } else {
                try reader.addMistake(field.region, .{ .not_a_list = name });
            }
        }
    }

    fn readList(reader: *Reader, field: Field, value: Ast.Expr) Allocator.Error!void {
        const ast = reader.source.ast;
        const list = switch (value) {
            .list => |list| list,
            else => return reader.addMistake(
                value.to_tokenized_region(),
                .{ .not_a_list = field },
            ),
        };
        for (ast.store.exprSlice(list.items)) |item| {
            const region = ast.store.getExpr(item).to_tokenized_region();
            if (ast.store.singleStringPartToken(item)) |name| {
                try reader.addRule(field, .{ .name = ast.resolve(name), .region = region });
            } else {
                try reader.addMistake(region, .not_a_plain_string);
            }
        }
    }

    const WrittenRule = struct { name: []const u8, region: Ast.TokenizedRegion };

    fn addRule(reader: *Reader, field: Field, written: WrittenRule) Allocator.Error!void {
        const is_on = field == .on;
        const rule = switch (try arguments.ruleNamed(
            reader.arena,
            written.name,
            reader.known_rules,
        )) {
            .known => |rule| rule,
            .unknown => |misspelling| {
                return reader.addMistake(written.region, .{ .unknown_rule = misspelling });
            },
        };
        for (reader.choices.items) |choice| {
            if (choice.rule == rule and choice.is_on != is_on) {
                return reader.addMistake(written.region, .{ .on_and_off = rule.name });
            }
        }
        try reader.choices.append(reader.arena, .{ .rule = rule, .is_on = is_on });
    }

    fn addMistake(
        reader: *Reader,
        region: Ast.TokenizedRegion,
        kind: Mistake.Kind,
    ) Allocator.Error!void {
        try reader.mistakes.append(
            reader.arena,
            .{ .region = reader.source.regionOf(region), .kind = kind },
        );
    }
};

fn expectContents(
    text: []const u8,
    expected: struct { on: []const []const u8 = &.{}, off: []const []const u8 = &.{} },
) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), "preen.roc", text);
    try std.testing.expect(!source.hasSyntaxErrors());
    const contents = try read(arena.allocator(), &source, &rules.all);
    try std.testing.expectEqual(0, contents.mistakes.len);

    var names: std.enums.EnumArray(Field, std.ArrayList([]const u8)) = .initFill(.empty);
    for (contents.choices) |choice| {
        const field: Field = if (choice.is_on) .on else .off;
        try names.getPtr(field).append(arena.allocator(), choice.rule.name);
    }
    try std.testing.expectEqualDeep(expected.on, names.get(.on).items);
    try std.testing.expectEqualDeep(expected.off, names.get(.off).items);
}

const ExpectedMistake = struct {
    /// The code that's wrong, and the line it starts on. Null when something isn't there.
    place: ?struct { line: u32, text: []const u8 },
    kind: Mistake.Kind,
};

fn expectMistakes(text: []const u8, expected: []const ExpectedMistake) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), "preen.roc", text);
    try std.testing.expect(!source.hasSyntaxErrors());
    const contents = try read(arena.allocator(), &source, &rules.all);
    try std.testing.expectEqual(expected.len, contents.mistakes.len);
    for (expected, contents.mistakes) |wanted, mistake| {
        try std.testing.expectEqualDeep(wanted.kind, mistake.kind);
        try std.testing.expectEqual(wanted.place == null, mistake.region == null);
        const place = wanted.place orelse continue;
        try std.testing.expectEqualStrings(place.text, source.textOf(mistake.region.?));
        try std.testing.expectEqual(place.line, source.positionOf(mistake.region.?).line);
    }
}

test "on and off name rules, and either can be left out" {
    try expectContents(
        \\# What this project keeps.
        \\preen = {
        \\    on: [
        \\        # Every list is sorted.
        \\        "argument-count",
        \\        "callers-first", # And this.
        \\    ],
        \\    off: ["void-module"],
        \\}
        \\
    , .{ .on = &.{ "argument-count", "callers-first" }, .off = &.{"void-module"} });
    try expectContents(
        "preen = { off: [\"void-module\", \"try-handler\"] }\r\n",
        .{ .off = &.{ "void-module", "try-handler" } },
    );
    try expectContents("preen = { on: [\"tests-last\"] }\n", .{ .on = &.{"tests-last"} });
    try expectContents("preen = { on: [], off: [] }\n", .{});
    try expectContents("preen = {}\n", .{});
}

test "what else is in the file is left alone" {
    try expectContents(
        \\import Other
        \\
        \\other = { on: rules(1), of: 2 }
        \\{ preen } = other
        \\
        \\Kept :: [].{
        \\    preen = 3
        \\}
        \\
        \\preen : { on : List(Str) }
        \\preen = { on: ["tests-last"] }
        \\
        \\expect preen == other
        \\
    , .{ .on = &.{"tests-last"} });
}

test "a file with no preen at its top level is a mistake" {
    const missing = [_]ExpectedMistake{.{ .place = null, .kind = .missing_record }};
    try expectMistakes("", &missing);
    try expectMistakes("pren = { on: [] }\n", &missing);
    try expectMistakes("Kept :: [].{\n    preen = {}\n}\n", &missing);
}

test "preen is a record with its fields written in it" {
    for ([_][]const u8{ "[]", "other", "keep({})", "|| {}", "\"tests-last\"" }) |value| {
        var buffer: [64]u8 = undefined;
        try expectMistakes(
            try std.mem.print(&buffer, "\npreen = {s}\n", .{value}),
            &.{.{ .place = .{ .line = 2, .text = value }, .kind = .not_a_record }},
        );
    }
    try expectMistakes(
        "preen = { ..other, on: [] }\n",
        &.{.{ .place = .{ .line = 1, .text = "other" }, .kind = .not_a_record }},
    );
}

test "a field that's neither on nor off is a mistake that names the closest" {
    try expectMistakes(
        \\preen = {
        \\    one: ["tests-last"],
        \\    of: [],
        \\    rules: [],
        \\}
        \\
    , &.{
        .{
            .place = .{ .line = 2, .text = "one" },
            .kind = .{ .unknown_field = .{ .written = "one", .closest = "on" } },
        },
        .{
            .place = .{ .line = 3, .text = "of" },
            .kind = .{ .unknown_field = .{ .written = "of", .closest = "off" } },
        },
        .{
            .place = .{ .line = 4, .text = "rules" },
            .kind = .{ .unknown_field = .{ .written = "rules", .closest = null } },
        },
    });
}

test "preen or a field that's there twice is a mistake, where it's there again" {
    try expectMistakes(
        \\preen = {
        \\    on: [],
        \\    off: [],
        \\    on: ["tests-last"],
        \\}
        \\preen = {}
        \\
    , &.{
        .{ .place = .{ .line = 4, .text = "on" }, .kind = .{ .repeated = "on" } },
        .{ .place = .{ .line = 6, .text = "preen" }, .kind = .{ .repeated = "preen" } },
    });
}

test "a field is a list written in it" {
    try expectMistakes(
        \\preen = {
        \\    on: "tests-last",
        \\    off,
        \\}
        \\
    , &.{
        .{ .place = .{ .line = 2, .text = "\"tests-last\"" }, .kind = .{ .not_a_list = .on } },
        .{ .place = .{ .line = 3, .text = "off" }, .kind = .{ .not_a_list = .off } },
    });
}

test "a list has only plain strings in it" {
    try expectMistakes(
        \\preen = {
        \\    on: [
        \\        tests_last,
        \\        "tests-${last}",
        \\        "tests-last".Name,
        \\        ["tests-last"],
        \\        \\tests-last
        \\        ,
        \\    ],
        \\}
        \\
    , &.{
        .{ .place = .{ .line = 3, .text = "tests_last" }, .kind = .not_a_plain_string },
        .{ .place = .{ .line = 4, .text = "\"tests-${last}\"" }, .kind = .not_a_plain_string },
        .{ .place = .{ .line = 5, .text = "\"tests-last\".Name" }, .kind = .not_a_plain_string },
        .{ .place = .{ .line = 6, .text = "[\"tests-last\"]" }, .kind = .not_a_plain_string },
        .{ .place = .{ .line = 7, .text = "\\\\tests-last" }, .kind = .not_a_plain_string },
    });
}

test "a rule that isn't known is a mistake that names the closest one" {
    try expectMistakes("preen = { off: [\"void-modules\", \"\"] }\n", &.{
        .{
            .place = .{ .line = 1, .text = "\"void-modules\"" },
            .kind = .{ .unknown_rule = .{ .written = "void-modules", .closest = "void-module" } },
        },
        .{
            .place = .{ .line = 1, .text = "\"\"" },
            .kind = .{ .unknown_rule = .{ .written = "", .closest = null } },
        },
    });
}

test "a rule that's both on and off is a mistake, and one that's on twice isn't" {
    try expectMistakes(
        \\preen = {
        \\    off: ["tests-last"],
        \\    on: ["import-order", "import-order", "tests-last"],
        \\}
        \\
    , &.{.{
        .place = .{ .line = 3, .text = "\"tests-last\"" },
        .kind = .{ .on_and_off = "tests-last" },
    }});
}
