//! Every rule preen has, and the running of them over a file.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Finding = @import("Finding.zig");
const Project = @import("Project.zig");
const Rule = @import("Rule.zig");
const argument_count = @import("rules/argument_count.zig");
const callers_first = @import("rules/callers_first.zig");
const comment_blank_line = @import("rules/comment_blank_line.zig");
const comment_capital = @import("rules/comment_capital.zig");
const comment_full_stop = @import("rules/comment_full_stop.zig");
const default_operator = @import("rules/default_operator.zig");
const doc_comments = @import("rules/doc_comments.zig");
const import_order = @import("rules/import_order.zig");
const line_length = @import("rules/line_length.zig");
const method_calls = @import("rules/method_calls.zig");
const not_parentheses = @import("rules/not_parentheses.zig");
const one_letter_fields = @import("rules/one_letter_fields.zig");
const one_letter_names = @import("rules/one_letter_names.zig");
const one_letter_tags = @import("rules/one_letter_tags.zig");
const options_last = @import("rules/options_last.zig");
const simpler_builtin = @import("rules/simpler_builtin.zig");
const tests_last = @import("rules/tests_last.zig");
const try_handler = @import("rules/try_handler.zig");
const type_annotations = @import("rules/type_annotations.zig");
const unit_arguments = @import("rules/unit_arguments.zig");
const void_module = @import("rules/void_module.zig");
const Source = @import("Source.zig");

/// Every rule, sorted by name.
pub const all = [_]*const Rule{
    &argument_count.rule,
    &callers_first.rule,
    &comment_blank_line.rule,
    &comment_capital.rule,
    &comment_full_stop.rule,
    &default_operator.rule,
    &doc_comments.rule,
    &import_order.rule,
    &line_length.rule,
    &method_calls.rule,
    &not_parentheses.rule,
    &one_letter_fields.rule,
    &one_letter_names.rule,
    &one_letter_tags.rule,
    &options_last.rule,
    &simpler_builtin.rule,
    &tests_last.rule,
    &try_handler.rule,
    &type_annotations.rule,
    &unit_arguments.rule,
    &void_module.rule,
};

pub fn named(name: []const u8) ?*const Rule {
    for (all) |rule| {
        if (std.mem.eql(u8, rule.name, name)) return rule;
    }
    return null;
}

/// A rule that a flag or the config turns on or off.
pub const Choice = struct { rule: *const Rule, is_on: bool };

/// The ones of `known_rules` that run: the defaults, but for a rule that's chosen, what the last
/// choice of it says.
pub fn select(
    arena: Allocator,
    known_rules: []const *const Rule,
    choices: []const Choice,
) Allocator.Error![]const *const Rule {
    var selected: std.ArrayList(*const Rule) = .empty;
    for (known_rules) |rule| {
        var is_on = rule.is_default;
        for (choices) |choice| {
            if (choice.rule == rule) is_on = choice.is_on;
        }
        if (is_on) try selected.append(arena, rule);
    }
    return selected.items;
}

/// The names that a project lets through a rule.
pub const Allowance = struct { rule: *const Rule, names: []const []const u8 };

pub const Options = struct {
    selected: []const *const Rule,

    /// At most one for each rule, whether or not it's selected.
    allowances: []const Allowance = &.{},

    /// Where the file's imports lead, or null for a file on its own.
    project: ?*Project = null,
};

/// What the selected rules find in a file, in its order. The findings live in `arena`.
/// A file with syntax errors has no tree to trust, so check `source.hasSyntaxErrors` first.
pub fn check(
    arena: Allocator,
    source: *const Source,
    options: Options,
) Allocator.Error![]Finding {
    var findings: std.ArrayList(Finding) = .empty;
    for (options.selected) |rule| {
        var pass: Rule.Pass = .{
            .arena = arena,
            .source = source,
            .project = options.project,
            .rule = rule,
            .allowed_names = for (options.allowances) |allowance| {
                if (allowance.rule == rule) break allowance.names;
            } else &.{},
            .findings = &findings,
        };
        try rule.check(&pass);
    }
    std.mem.sort(Finding, findings.items, {}, Finding.isBefore);
    return findings.items;
}

test "the defaults run, and the last choice of a rule decides" {
    const module = named("void-module").?;
    const order = named("import-order").?;
    const known_rules = [_]*const Rule{ order, module };
    const cases = [_]struct { choices: []const Choice, selected: []const *const Rule }{
        .{ .choices = &.{}, .selected = &.{module} },
        .{ .choices = &.{.{ .rule = order, .is_on = true }}, .selected = &known_rules },
        .{ .choices = &.{.{ .rule = module, .is_on = false }}, .selected = &.{} },
        .{
            .choices = &.{
                .{ .rule = module, .is_on = false },
                .{ .rule = order, .is_on = true },
                .{ .rule = order, .is_on = false },
                .{ .rule = module, .is_on = true },
            },
            .selected = &.{module},
        },
    };
    for (cases) |case| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const selected = try select(arena.allocator(), &known_rules, case.choices);
        try std.testing.expectEqualSlices(*const Rule, case.selected, selected);
    }
}

test "the names let through one rule aren't let through another" {
    const fields = named("one-letter-fields").?;
    const tags = named("one-letter-tags").?;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), "Point.roc", "Point : { x : U64 }\n");
    for ([_]struct { rule: *const Rule, count: usize }{
        .{ .rule = fields, .count = 0 },
        .{ .rule = tags, .count = 1 },
    }) |allowed| {
        const findings = try check(arena.allocator(), &source, .{
            .selected = &.{ fields, tags },
            .allowances = &.{.{ .rule = allowed.rule, .names = &.{"x"} }},
        });
        try std.testing.expectEqual(allowed.count, findings.len);
    }
}

test "rules are sorted by name, and each says what it asks and where that comes from" {
    for (all, 0..) |rule, index| {
        if (index > 0) try std.testing.expect(std.mem.lessThan(u8, all[index - 1].name, rule.name));
        try std.testing.expect(rule.summary.len > 0);
        try std.testing.expect(rule.explanation.len > 0);
        try std.testing.expect(rule.origin.len > 0);
        for (rule.name) |character| {
            try std.testing.expect(std.ascii.isLower(character) or character == '-');
        }
        const says_how_to_allow = std.mem.find(u8, rule.explanation, "`allow`") != null;
        try std.testing.expectEqual(rule.could_find != null, says_how_to_allow);
    }
}

/// A place where `Builtin.roc` writes a form that a default rule finds.
const Straggler = struct {
    rule: []const u8,

    /// What the line of each such finding has in it.
    line_has: []const u8,
    reason: []const u8,
};

const stragglers = [_]Straggler{.{
    .rule = "default-operator",
    .line_has = ".ok_or(\"\")",
    .reason = "`Builtin` has no `??` anywhere, while Roc's langref gives a default with `??`.",
}};

fn stragglerFor(source: *const Source, finding: Finding) ?usize {
    const text = source.text;
    const offset = finding.region.start.offset;
    const line_start = if (std.mem.findScalarLast(u8, text[0..offset], '\n')) |newline|
        newline + 1
    else
        0;
    const line_end = std.mem.findScalarPos(u8, text, offset, '\n') orelse text.len;
    const line = text[line_start..line_end];
    for (stragglers, 0..) |straggler, index| {
        if (!std.mem.eql(u8, straggler.rule, finding.rule.name)) continue;
        if (std.mem.find(u8, line, straggler.line_has) != null) return index;
    }
    return null;
}

test "a default rule finds only the listed places in Roc's standard library" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), "Builtin.roc", @embedFile("Builtin.roc"));
    try std.testing.expect(!source.hasSyntaxErrors());

    var defaults: std.ArrayList(*const Rule) = .empty;
    for (all) |rule| {
        if (rule.is_default) try defaults.append(arena.allocator(), rule);
    }
    const findings = try check(arena.allocator(), &source, .{ .selected = defaults.items });
    var is_found: [stragglers.len]bool = @splat(false);
    var unexpected: usize = 0;
    for (findings) |finding| {
        if (stragglerFor(&source, finding)) |index| {
            is_found[index] = true;
            continue;
        }
        unexpected += 1;
        const position = source.positionOf(finding.region);
        std.debug.print("Builtin.roc:{d}:{d}: {s} ({s})\n", .{
            position.line,
            position.column,
            finding.message,
            finding.rule.name,
        });
    }
    try std.testing.expectEqual(0, unexpected);
    for (stragglers, is_found) |straggler, was_found| {
        if (!was_found) std.debug.print("{s} no longer finds: {s}\n", .{
            straggler.rule,
            straggler.reason,
        });
        try std.testing.expect(was_found);
    }
}
