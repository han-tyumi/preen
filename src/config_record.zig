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
    allowances: []const rules.Allowance,

    /// In the order of the file. When there are any, the rest isn't all there.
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
        unexpected: Unexpected,
        unknown_field: Misspelling,

        /// What an entry of `allow` leaves out.
        missing_field: EntryField,
        unknown_rule: Misspelling,

        /// The name of a rule.
        on_and_off: []const u8,

        /// A rule that `allow` has an entry for already.
        allowed_again: *const Rule,

        /// A rule that finds no names something outside the project can spell.
        takes_no_names: *const Rule,
        never_found: struct { rule: *const Rule, name: []const u8 },
    };

    /// Something that isn't written out as what it has to be.
    pub const Unexpected = struct {
        /// The name of the field it's in, if it's all of it.
        name: ?[]const u8,
        wanted: enum { record, list, string },
    };
};

const Field = enum { on, off, allow };
const EntryField = enum { rule, names };

/// Assumes that `source` has no syntax errors.
pub fn read(
    arena: Allocator,
    source: *const Source,
    known_rules: []const *const Rule,
) Allocator.Error!Contents {
    var reader: Reader = .{ .arena = arena, .source = source, .known_rules = known_rules };
    try reader.readFile();

    // What's wrong with a record's fields is only known after reading all of them.
    std.mem.sort(Mistake, reader.mistakes.items, {}, isBefore);
    return .{
        .choices = reader.choices.items,
        .allowances = reader.allowances.items,
        .mistakes = reader.mistakes.items,
    };
}

fn isBefore(_: void, first: Mistake, second: Mistake) bool {
    const first_region = first.region orelse return second.region != null;
    const second_region = second.region orelse return false;
    return first_region.start.offset < second_region.start.offset;
}

const Reader = struct {
    arena: Allocator,
    source: *const Source,
    known_rules: []const *const Rule,
    choices: std.ArrayList(rules.Choice) = .empty,
    allowances: std.ArrayList(rules.Allowance) = .empty,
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
                try reader.readConfig(definition.body);
            }
            is_found = true;
        }
        if (!is_found) try reader.mistakes.append(
            reader.arena,
            .{ .region = null, .kind = .missing_record },
        );
    }

    fn readConfig(reader: *Reader, value: Ast.Expr.Idx) Allocator.Error!void {
        const fields = try reader.fieldsOf(value, "preen") orelse return;
        var are_found: std.enums.EnumSet(Field) = .empty;
        for (fields) |index| {
            const field = reader.source.ast.store.getRecordField(index);
            const name = try reader.nameOf(Field, field, &are_found) orelse continue;
            const items = try reader.itemsOf(field) orelse continue;
            for (items) |item| switch (name) {
                .on, .off => if (try reader.stringIn(item, null)) |written| {
                    try reader.addRule(name, written);
                },
                .allow => try reader.readEntry(item),
            };
        }
    }

    /// Reads one entry of `allow`.
    fn readEntry(reader: *Reader, entry: Ast.Expr.Idx) Allocator.Error!void {
        const fields = try reader.fieldsOf(entry, null) orelse return;
        const mistakes_before = reader.mistakes.items.len;
        var are_found: std.enums.EnumSet(EntryField) = .empty;
        var rule: ?*const Rule = null;
        var items: []const Ast.Expr.Idx = &.{};
        for (fields) |index| {
            const field = reader.source.ast.store.getRecordField(index);
            switch (try reader.nameOf(EntryField, field, &are_found) orelse continue) {
                .rule => if (try reader.stringOf(field)) |written| {
                    rule = try reader.ruleToAllowIn(written);
                },
                .names => items = try reader.itemsOf(field) orelse &.{},
            }
        }
        for (std.enums.values(EntryField)) |name| {
            const is_misspelt = for (reader.mistakes.items[mistakes_before..]) |mistake| {
                if (mistake.kind != .unknown_field) continue;
                const closest = mistake.kind.unknown_field.closest orelse continue;
                if (std.mem.eql(u8, closest, @tagName(name))) break true;
            } else false;
            if (!are_found.contains(name) and !is_misspelt) {
                try reader.addMistake(reader.regionOf(entry), .{ .missing_field = name });
            }
        }

        var names: std.ArrayList([]const u8) = .empty;
        for (items) |item| {
            const written = try reader.stringIn(item, null) orelse continue;
            try names.append(reader.arena, written.text);
            const allowing = rule orelse continue;
            if (!allowing.could_find.?(written.text)) try reader.addMistake(
                written.region,
                .{ .never_found = .{ .rule = allowing, .name = written.text } },
            );
        }
        if (rule) |allowing| try reader.allowances.append(
            reader.arena,
            .{ .rule = allowing, .names = names.items },
        );
    }

    /// The rule that an entry of `allow` names, which takes names. Null when it can't be used.
    fn ruleToAllowIn(reader: *Reader, written: Written) Allocator.Error!?*const Rule {
        const rule = try reader.ruleNamed(written) orelse return null;
        if (rule.could_find == null) {
            try reader.addMistake(written.region, .{ .takes_no_names = rule });
            return null;
        }
        for (reader.allowances.items) |allowance| {
            if (allowance.rule != rule) continue;
            try reader.addMistake(written.region, .{ .allowed_again = rule });
            break;
        }
        return rule;
    }

    /// The fields of a record that's written out. `name` is what the record is called, if anything.
    fn fieldsOf(
        reader: *Reader,
        value: Ast.Expr.Idx,
        name: ?[]const u8,
    ) Allocator.Error!?[]const Ast.RecordField.Idx {
        const unexpected: Mistake.Kind = .{ .unexpected = .{ .name = name, .wanted = .record } };
        const store = &reader.source.ast.store;
        const record = switch (store.getExpr(value)) {
            .record => |record| record,
            else => {
                try reader.addMistake(reader.regionOf(value), unexpected);
                return null;
            },
        };
        if (record.ext) |other| try reader.addMistake(reader.regionOf(other), unexpected);
        return store.recordFieldSlice(record.fields);
    }

    /// Which of the fields it can be a field is. Null for another, and for one that's already in
    /// `are_found`.
    fn nameOf(
        reader: *Reader,
        comptime Name: type,
        field: Ast.RecordField,
        are_found: *std.enums.EnumSet(Name),
    ) Allocator.Error!?Name {
        const region: Ast.TokenizedRegion = .{ .start = field.name, .end = field.name + 1 };
        const written = reader.source.ast.resolve(field.name);
        const name = std.meta.stringToEnum(Name, written) orelse {
            const misspelling: Misspelling = try .of(reader.arena, written, switch (Name) {
                // `off` is first, as it's closest to a name with another letter for one of its own.
                Field => &.{ "off", "on", "allow" },
                EntryField => &.{ "rule", "names" },
                else => comptime unreachable,
            });
            try reader.addMistake(region, .{ .unknown_field = misspelling });
            return null;
        };
        if (are_found.contains(name)) {
            try reader.addMistake(region, .{ .repeated = written });
            return null;
        }
        are_found.insert(name);
        return name;
    }

    /// What's in a field that's a list. Null when it isn't one.
    fn itemsOf(
        reader: *Reader,
        field: Ast.RecordField,
    ) Allocator.Error!?[]const Ast.Expr.Idx {
        const store = &reader.source.ast.store;
        const unexpected: Mistake.Kind = .{ .unexpected = .{
            .name = reader.source.ast.resolve(field.name),
            .wanted = .list,
        } };
        const value = field.value.asSupplied() orelse {
            try reader.addMistake(field.region, unexpected);
            return null;
        };
        switch (store.getExpr(value)) {
            .list => |list| return store.exprSlice(list.items),
            else => {
                try reader.addMistake(reader.regionOf(value), unexpected);
                return null;
            },
        }
    }

    const Written = struct { text: []const u8, region: Ast.TokenizedRegion };

    /// The text of a field that's a string. Null when it isn't one.
    fn stringOf(reader: *Reader, field: Ast.RecordField) Allocator.Error!?Written {
        const name = reader.source.ast.resolve(field.name);
        if (field.value.asSupplied()) |value| {
            const written = try reader.stringIn(value, name);
            return written;
        }
        try reader.addMistake(
            field.region,
            .{ .unexpected = .{ .name = name, .wanted = .string } },
        );
        return null;
    }

    /// The text of a string on one line, with nothing to work out in it. Null for anything else.
    fn stringIn(
        reader: *Reader,
        value: Ast.Expr.Idx,
        name: ?[]const u8,
    ) Allocator.Error!?Written {
        const ast = reader.source.ast;
        const region = reader.regionOf(value);
        if (ast.store.singleStringPartToken(value)) |token| {
            return .{ .text = ast.resolve(token), .region = region };
        }
        try reader.addMistake(region, .{ .unexpected = .{ .name = name, .wanted = .string } });
        return null;
    }

    fn addRule(reader: *Reader, field: Field, written: Written) Allocator.Error!void {
        const is_on = field == .on;
        const rule = try reader.ruleNamed(written) orelse return;
        for (reader.choices.items) |choice| {
            if (choice.rule == rule and choice.is_on != is_on) {
                return reader.addMistake(written.region, .{ .on_and_off = rule.name });
            }
        }
        try reader.choices.append(reader.arena, .{ .rule = rule, .is_on = is_on });
    }

    fn ruleNamed(reader: *Reader, written: Written) Allocator.Error!?*const Rule {
        switch (try arguments.ruleNamed(reader.arena, written.text, reader.known_rules)) {
            .known => |rule| return rule,
            .unknown => |misspelling| {
                try reader.addMistake(written.region, .{ .unknown_rule = misspelling });
                return null;
            },
        }
    }

    fn regionOf(reader: *const Reader, value: Ast.Expr.Idx) Ast.TokenizedRegion {
        return reader.source.ast.store.getExpr(value).to_tokenized_region();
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

const preen_record: Mistake.Kind = .{ .unexpected = .{ .name = "preen", .wanted = .record } };
const plain_string: Mistake.Kind = .{ .unexpected = .{ .name = null, .wanted = .string } };

test "preen is a record with its fields written in it" {
    for ([_][]const u8{ "[]", "other", "keep({})", "|| {}", "\"tests-last\"" }) |value| {
        var buffer: [64]u8 = undefined;
        try expectMistakes(
            try std.mem.print(&buffer, "\npreen = {s}\n", .{value}),
            &.{.{ .place = .{ .line = 2, .text = value }, .kind = preen_record }},
        );
    }
    try expectMistakes(
        "preen = { ..other, on: [] }\n",
        &.{.{ .place = .{ .line = 1, .text = "other" }, .kind = preen_record }},
    );
}

test "a field that isn't known is a mistake that names the closest" {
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
        .{
            .place = .{ .line = 2, .text = "\"tests-last\"" },
            .kind = .{ .unexpected = .{ .name = "on", .wanted = .list } },
        },
        .{
            .place = .{ .line = 3, .text = "off" },
            .kind = .{ .unexpected = .{ .name = "off", .wanted = .list } },
        },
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
        .{ .place = .{ .line = 3, .text = "tests_last" }, .kind = plain_string },
        .{ .place = .{ .line = 4, .text = "\"tests-${last}\"" }, .kind = plain_string },
        .{ .place = .{ .line = 5, .text = "\"tests-last\".Name" }, .kind = plain_string },
        .{ .place = .{ .line = 6, .text = "[\"tests-last\"]" }, .kind = plain_string },
        .{ .place = .{ .line = 7, .text = "\\\\tests-last" }, .kind = plain_string },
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

const fields_rule = rules.named("one-letter-fields").?;
const tags_rule = rules.named("one-letter-tags").?;

test "allow names what's let through a rule, whether or not it's on" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), "preen.roc",
        \\preen = {
        \\    on: ["one-letter-fields"],
        \\    allow: [
        \\        { rule: "one-letter-fields", names: ["x", "y", "x", "f!", "_z"] },
        \\        { names: ["A"], rule: "one-letter-tags" },
        \\    ],
        \\}
        \\
    );
    const contents = try read(arena.allocator(), &source, &rules.all);
    try std.testing.expectEqual(0, contents.mistakes.len);
    try std.testing.expectEqualDeep(&[_]rules.Allowance{
        .{ .rule = fields_rule, .names = &.{ "x", "y", "x", "f!", "_z" } },
        .{ .rule = tags_rule, .names = &.{"A"} },
    }, contents.allowances);
    try expectContents("preen = { allow: [] }\n", .{});
}

test "an entry of allow is a record of a rule and names, and nothing else" {
    try expectMistakes(
        \\preen = {
        \\    allow: [
        \\        "one-letter-fields",
        \\        { rule: "one-letter-fields" },
        \\        { names: ["x"] },
        \\        { ..tags, rul: "one-letter-tags", names: "A", rule },
        \\        { rule: name, names: [], names: ["A"], on: [] },
        \\        { rule: "one-letter-tags", names: [letter] },
        \\        { name: ["x"] },
        \\    ],
        \\}
        \\
    , &.{
        .{
            .place = .{ .line = 3, .text = "\"one-letter-fields\"" },
            .kind = .{ .unexpected = .{ .name = null, .wanted = .record } },
        },
        .{
            .place = .{ .line = 4, .text = "{ rule: \"one-letter-fields\" }" },
            .kind = .{ .missing_field = .names },
        },
        .{
            .place = .{ .line = 5, .text = "{ names: [\"x\"] }" },
            .kind = .{ .missing_field = .rule },
        },
        .{
            .place = .{ .line = 6, .text = "tags" },
            .kind = .{ .unexpected = .{ .name = null, .wanted = .record } },
        },
        .{
            .place = .{ .line = 6, .text = "rul" },
            .kind = .{ .unknown_field = .{ .written = "rul", .closest = "rule" } },
        },
        .{
            .place = .{ .line = 6, .text = "\"A\"" },
            .kind = .{ .unexpected = .{ .name = "names", .wanted = .list } },
        },
        .{
            .place = .{ .line = 6, .text = "rule" },
            .kind = .{ .unexpected = .{ .name = "rule", .wanted = .string } },
        },
        .{
            .place = .{ .line = 7, .text = "name" },
            .kind = .{ .unexpected = .{ .name = "rule", .wanted = .string } },
        },
        .{ .place = .{ .line = 7, .text = "names" }, .kind = .{ .repeated = "names" } },
        .{
            .place = .{ .line = 7, .text = "on" },
            .kind = .{ .unknown_field = .{ .written = "on", .closest = null } },
        },
        .{ .place = .{ .line = 8, .text = "letter" }, .kind = plain_string },
        .{
            .place = .{ .line = 9, .text = "{ name: [\"x\"] }" },
            .kind = .{ .missing_field = .rule },
        },
        .{
            .place = .{ .line = 9, .text = "name" },
            .kind = .{ .unknown_field = .{ .written = "name", .closest = "names" } },
        },
    });
}

test "only a rule that takes names has an entry in allow, and only one" {
    try expectMistakes(
        \\preen = {
        \\    allow: [
        \\        { names: ["x"], rule: "one-letter-names" },
        \\        { rule: "one-letter-field", names: ["x"] },
        \\        { rule: "one-letter-fields", names: ["x"] },
        \\        { rule: "one-letter-fields", names: ["y"] },
        \\    ],
        \\}
        \\
    , &.{
        .{
            .place = .{ .line = 3, .text = "\"one-letter-names\"" },
            .kind = .{ .takes_no_names = rules.named("one-letter-names").? },
        },
        .{
            .place = .{ .line = 4, .text = "\"one-letter-field\"" },
            .kind = .{ .unknown_rule = .{
                .written = "one-letter-field",
                .closest = "one-letter-fields",
            } },
        },
        .{
            .place = .{ .line = 6, .text = "\"one-letter-fields\"" },
            .kind = .{ .allowed_again = fields_rule },
        },
    });
}

test "a name that the rule could never find is a mistake" {
    try expectMistakes(
        \\preen = {
        \\    allow: [
        \\        { rule: "one-letter-fields", names: ["xy", "x", "X"] },
        \\        { names: ["x", "A", ""], rule: "one-letter-tags" },
        \\    ],
        \\}
        \\
    , &.{
        .{
            .place = .{ .line = 3, .text = "\"xy\"" },
            .kind = .{ .never_found = .{ .rule = fields_rule, .name = "xy" } },
        },
        .{
            .place = .{ .line = 3, .text = "\"X\"" },
            .kind = .{ .never_found = .{ .rule = fields_rule, .name = "X" } },
        },
        .{
            .place = .{ .line = 4, .text = "\"x\"" },
            .kind = .{ .never_found = .{ .rule = tags_rule, .name = "x" } },
        },
        .{
            .place = .{ .line = 4, .text = "\"\"" },
            .kind = .{ .never_found = .{ .rule = tags_rule, .name = "" } },
        },
    });
}
