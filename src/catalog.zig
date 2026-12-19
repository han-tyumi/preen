//! What preen says about its rules: the list of them, and each one explained.

const std = @import("std");

const Rule = @import("Rule.zig");

/// What a project's config makes of the rules.
pub const Configured = struct {
    /// Where the config is, from the working folder.
    path: []const u8,

    /// The rules that run.
    selected: []const *const Rule,
};

/// Prints the name and summary of every rule, first those that run with the config, or by default
/// when there's none.
pub fn list(
    writer: *std.Io.Writer,
    rules: []const *const Rule,
    configured: ?Configured,
) std.Io.Writer.Error!void {
    var name_width: usize = 0;
    for (rules) |rule| name_width = @max(name_width, rule.name.len);

    for ([_]bool{ true, false }) |are_running| {
        var is_empty = true;
        for (rules) |rule| {
            const is_running = if (configured) |config|
                std.mem.findScalar(*const Rule, config.selected, rule) != null
            else
                rule.is_default;
            if (is_running != are_running) continue;
            if (is_empty) try writeHeading(writer, are_running, configured);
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

fn writeHeading(
    writer: *std.Io.Writer,
    are_running: bool,
    configured: ?Configured,
) std.Io.Writer.Error!void {
    if (configured) |config| {
        if (are_running) {
            try writer.print("Rules that run here, as {s} says:\n", .{config.path});
        } else {
            try writer.writeAll("Rules that don't run here:\n");
        }
    } else {
        try writer.writeAll(if (are_running)
            "Rules that run by default:\n"
        else
            "Rules turned on with --rule=<name>:\n");
    }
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
    }, null);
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

test "with a config, rules are listed by whether they run, and the config is named" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    const order = exampleRule("order", false);
    const tabs = exampleRule("tabs", true);
    try list(
        &output.writer,
        &.{ &order, &tabs },
        .{ .path = "../preen.roc", .selected = &.{&order} },
    );
    try std.testing.expectStringStartsWith(output.written(),
        \\Rules that run here, as ../preen.roc says:
        \\  order  What it asks for
        \\
        \\Rules that don't run here:
        \\  tabs   What it asks for
        \\
        \\Run `preen explain
    );
}

test "a group with no rules isn't listed" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try list(&output.writer, &.{&exampleRule("order", false)}, null);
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
