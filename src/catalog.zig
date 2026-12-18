//! What preen says about its rules: the list of them, and each one explained.

const std = @import("std");

const Rule = @import("Rule.zig");

/// Prints the name and summary of every rule, those that run by default first.
pub fn list(writer: *std.Io.Writer, rules: []const *const Rule) std.Io.Writer.Error!void {
    var name_width: usize = 0;
    for (rules) |rule| name_width = @max(name_width, rule.name.len);

    const groups = [_]struct { heading: []const u8, are_defaults: bool }{
        .{ .heading = "Rules that run by default:", .are_defaults = true },
        .{ .heading = "Rules turned on with --rule=<name>:", .are_defaults = false },
    };
    for (groups) |group| {
        var is_empty = true;
        for (rules) |rule| {
            if (rule.is_default != group.are_defaults) continue;
            if (is_empty) try writer.print("{s}\n", .{group.heading});
            is_empty = false;
            try writer.print("  {s}", .{rule.name});
            try writer.splatByteAll(' ', name_width - rule.name.len + 2);
            try writer.print("{s}\n", .{rule.summary});
        }
        if (!is_empty) try writer.writeByte('\n');
    }
    try writer.writeAll(
        "Run `preen explain <rule>` to see what a rule asks for and where it comes from.\n",
    );
}

pub fn explain(writer: *std.Io.Writer, rule: *const Rule) std.Io.Writer.Error!void {
    try writer.print("{s}: {s}\n\n{s}\n\nOrigin: {s}\n", .{
        rule.name,
        rule.summary,
        rule.explanation,
        rule.origin,
    });
    if (rule.is_default) {
        try writer.print("Runs by default. Turn it off with `--no-rule={s}`.\n", .{rule.name});
    } else {
        try writer.print("Doesn't run by default. Turn it on with `--rule={s}`.\n", .{rule.name});
    }
}

fn exampleRule(name: []const u8, is_default: bool) Rule {
    return .{
        .name = name,
        .summary = "What it asks for",
        .explanation = "Write this:\n\n    this",
        .origin = "Roc's langref",
        .is_default = is_default,
        .check = undefined,
    };
}

test "rules are listed by whether they run by default, with their summaries lined up" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try list(&output.writer, &.{
        &exampleRule("order", false),
        &exampleRule("tabs", true),
        &exampleRule("void-module", true),
    });
    try std.testing.expectEqualStrings(
        \\Rules that run by default:
        \\  tabs         What it asks for
        \\  void-module  What it asks for
        \\
        \\Rules turned on with --rule=<name>:
        \\  order        What it asks for
        \\
        \\Run `preen explain <rule>` to see what a rule asks for and where it comes from.
        \\
    , output.written());
}

test "a group with no rules isn't listed" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try list(&output.writer, &.{&exampleRule("order", false)});
    try std.testing.expect(std.mem.find(u8, output.written(), "by default:") == null);
}

test "a rule is explained with its origin and how to turn it on or off" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try explain(&output.writer, &exampleRule("order", false));
    try std.testing.expectEqualStrings(
        \\order: What it asks for
        \\
        \\Write this:
        \\
        \\    this
        \\
        \\Origin: Roc's langref
        \\Doesn't run by default. Turn it on with `--rule=order`.
        \\
    , output.written());

    output.clearRetainingCapacity();
    try explain(&output.writer, &exampleRule("tabs", true));
    try std.testing.expectStringEndsWith(
        output.written(),
        "Runs by default. Turn it off with `--no-rule=tabs`.\n",
    );
}
