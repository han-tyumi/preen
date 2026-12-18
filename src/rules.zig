//! Every rule preen has, and the running of them over a file.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Finding = @import("Finding.zig");
const Rule = @import("Rule.zig");
const argument_count = @import("rules/argument_count.zig");
const comment_blank_line = @import("rules/comment_blank_line.zig");
const comment_full_stop = @import("rules/comment_full_stop.zig");
const default_operator = @import("rules/default_operator.zig");
const doc_comments = @import("rules/doc_comments.zig");
const import_order = @import("rules/import_order.zig");
const line_length = @import("rules/line_length.zig");
const method_calls = @import("rules/method_calls.zig");
const not_parentheses = @import("rules/not_parentheses.zig");
const one_letter_names = @import("rules/one_letter_names.zig");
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
    &comment_blank_line.rule,
    &comment_full_stop.rule,
    &default_operator.rule,
    &doc_comments.rule,
    &import_order.rule,
    &line_length.rule,
    &method_calls.rule,
    &not_parentheses.rule,
    &one_letter_names.rule,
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

/// What `selected` rules find in a file, in the order of the file. The findings live in `arena`.
/// A file with syntax errors has no tree to trust, so check `source.hasSyntaxErrors` first.
pub fn check(
    arena: Allocator,
    source: *const Source,
    selected: []const *const Rule,
) Allocator.Error![]Finding {
    var findings: std.ArrayList(Finding) = .empty;
    for (selected) |rule| {
        var pass: Rule.Pass = .{
            .arena = arena,
            .source = source,
            .rule = rule,
            .findings = &findings,
        };
        try rule.check(&pass);
    }
    std.mem.sort(Finding, findings.items, {}, Finding.isBefore);
    return findings.items;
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
    }
}

test "no default rule finds anything in Roc's standard library" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), "Builtin.roc", @embedFile("Builtin.roc"));
    try std.testing.expect(!source.hasSyntaxErrors());

    var defaults: std.ArrayList(*const Rule) = .empty;
    for (all) |rule| {
        if (rule.is_default) try defaults.append(arena.allocator(), rule);
    }
    const findings = try check(arena.allocator(), &source, defaults.items);
    for (findings) |finding| {
        const position = source.positionOf(finding.region);
        std.debug.print("Builtin.roc:{d}:{d}: {s} ({s})\n", .{
            position.line,
            position.column,
            finding.message,
            finding.rule.name,
        });
    }
    try std.testing.expectEqual(0, findings.len);
}
