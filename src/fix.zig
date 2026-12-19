//! Mends a file: makes the edits its findings have, and checks it again, until no finding has any.

const std = @import("std");
const Allocator = std.mem.Allocator;

const edits = @import("edits.zig");
const Finding = @import("Finding.zig");
const Rule = @import("Rule.zig");
const rules = @import("rules.zig");
const Source = @import("Source.zig");

/// More than any file should need, as each pass makes every edit that isn't in another's way.
pub const pass_limit = 10;

pub const Result = struct {
    /// The file as the last pass that went well left it.
    source: Source,

    /// What's still found in it, with edits only when there's a problem.
    findings: []const Finding,

    /// How many findings' edits were made, over every pass.
    fix_count: usize,
    problem: ?Problem,
};

/// Why a file wasn't mended to the end, which is always a bug in a rule.
pub const Problem = struct {
    kind: Kind,

    /// The rules it can be a bug in, by name.
    rules: []const *const Rule,

    pub const Kind = enum {
        /// An edit isn't of whole characters in the file, or overlaps another of its finding's.
        broken_edit,

        /// The edits of a pass left syntax errors.
        syntax_errors,

        /// There were still edits to make after the last pass.
        unsettled,
    };
};

/// Runs the selected rules over a file that has no syntax errors, and mends it.
pub fn run(
    arena: Allocator,
    original: Source,
    options: rules.Options,
) Allocator.Error!Result {
    var result: Result = .{
        .source = original,
        .findings = try rules.check(arena, &original, options),
        .fix_count = 0,
        .problem = null,
    };
    for (0..pass_limit) |_| {
        const edited = switch (try edits.apply(arena, result.source.text, result.findings)) {
            .edited => |edited| edited,
            .broken => |finding| {
                result.problem = try problemIn(arena, .broken_edit, &.{finding});
                return result;
            },
        };
        if (edited.applied.len == 0) return result;

        const source: Source = try .init(arena, original.path, edited.text);
        if (source.hasSyntaxErrors()) {
            result.problem = try problemIn(arena, .syntax_errors, edited.applied);
            return result;
        }
        result.source = source;
        result.findings = try rules.check(arena, &source, options);
        result.fix_count += edited.applied.len;
    }

    var unsettled: std.ArrayList(Finding) = .empty;
    for (result.findings) |finding| {
        if (finding.edits.len > 0) try unsettled.append(arena, finding);
    }
    if (unsettled.items.len > 0) {
        result.problem = try problemIn(arena, .unsettled, unsettled.items);
    }
    return result;
}

fn problemIn(
    arena: Allocator,
    kind: Problem.Kind,
    findings: []const Finding,
) Allocator.Error!Problem {
    var involved: std.ArrayList(*const Rule) = .empty;
    for (findings) |finding| {
        if (std.mem.findScalar(*const Rule, involved.items, finding.rule) == null) {
            try involved.append(arena, finding.rule);
        }
    }
    std.mem.sort(*const Rule, involved.items, {}, isNamedBefore);
    return .{ .kind = kind, .rules = involved.items };
}

fn isNamedBefore(_: void, first: *const Rule, second: *const Rule) bool {
    return std.mem.lessThan(u8, first.name, second.name);
}

/// A rule that finds the first `before` in a file, and replaces it.
fn replacing(
    comptime name: []const u8,
    comptime before: []const u8,
    comptime after: ?[]const u8,
) Rule {
    const Replacement = struct {
        fn check(pass: *Rule.Pass) Allocator.Error!void {
            const start = std.mem.find(u8, pass.source.text, before) orelse return;
            const region: @FieldType(Finding, "region") = .from_raw_offsets(
                @intCast(start),
                @intCast(start + before.len),
            );
            try pass.report(region, name, .{
                .edits = if (after) |text| &.{.{ .region = region, .replacement = text }} else &.{},
            });
        }
    };
    return .{
        .name = name,
        .summary = "",
        .explanation = "",
        .origin = "",
        .is_default = false,
        .check = Replacement.check,
    };
}

const one_to_two = replacing("one-to-two", "= 1", "= 2");
const two_to_three = replacing("two-to-three", "= 2", "= 3");
const growing = replacing("growing", "= ", "= 1 + ");
const breaking = replacing("breaking", "= 3", "= =");
const unfixable = replacing("unfixable", "first", null);

const Expected = struct {
    text: []const u8,
    fix_count: usize,
    finding_count: usize = 0,
    problem: ?Problem = null,
};

fn expectResult(text: []const u8, selected: []const *const Rule, expected: Expected) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), "Example.roc", text);
    try std.testing.expect(!source.hasSyntaxErrors());

    const result = try run(arena.allocator(), source, .{ .selected = selected });
    try std.testing.expectEqualStrings(expected.text, result.source.text);
    try std.testing.expectEqual(expected.fix_count, result.fix_count);
    try std.testing.expectEqual(expected.finding_count, result.findings.len);
    try std.testing.expectEqualDeep(expected.problem, result.problem);
}

test "a file is checked again until no edits are left" {
    try expectResult("first = 1\nnext = 1\n", &.{ &one_to_two, &two_to_three }, .{
        .text = "first = 3\nnext = 3\n",
        .fix_count = 4,
    });
}

test "a problem names each rule once, by name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var findings: [3]Finding = undefined;
    for (&findings, [_]*const Rule{ &two_to_three, &breaking, &two_to_three }) |*finding, rule| {
        finding.* = .{ .rule = rule, .region = .from_raw_offsets(0, 0), .message = "" };
    }
    const problem = try problemIn(arena.allocator(), .syntax_errors, &findings);
    try std.testing.expectEqualSlices(
        *const Rule,
        &.{ &breaking, &two_to_three },
        problem.rules,
    );
}

test "findings without edits are what's left" {
    try expectResult("first = 1\n", &.{ &one_to_two, &unfixable }, .{
        .text = "first = 2\n",
        .fix_count = 1,
        .finding_count = 1,
    });
}

/// Once for every pass.
fn repeated(comptime text: []const u8) []const u8 {
    var all: []const u8 = "";
    for (0..pass_limit) |_| all = all ++ text;
    return all;
}

test "a rule that never settles is stopped, and the last pass is kept" {
    try expectResult("first = 1\n", &.{ &growing, &unfixable }, .{
        .text = "first = " ++ comptime repeated("1 + ") ++ "1\n",
        .fix_count = pass_limit,
        .finding_count = 2,
        .problem = .{ .kind = .unsettled, .rules = &.{&growing} },
    });
}

test "a file that needs every pass, and no more, is settled" {
    try expectResult(comptime repeated("first = 1\n"), &.{&one_to_two}, .{
        .text = comptime repeated("first = 2\n"),
        .fix_count = pass_limit,
    });
}

test "a pass that leaves syntax errors isn't kept, and the ones before it are" {
    try expectResult("first = 3\n", &.{&breaking}, .{
        .text = "first = 3\n",
        .fix_count = 0,
        .finding_count = 1,
        .problem = .{ .kind = .syntax_errors, .rules = &.{&breaking} },
    });
    const selected = [_]*const Rule{ &two_to_three, &breaking };
    try expectResult("first = 2\n", &selected, .{
        .text = "first = 3\n",
        .fix_count = 1,
        .finding_count = 1,
        .problem = .{ .kind = .syntax_errors, .rules = &.{&breaking} },
    });

    // Either rule can be to blame for what both left.
    try expectResult("first = 3\nnext = 2\n", &selected, .{
        .text = "first = 3\nnext = 2\n",
        .fix_count = 0,
        .finding_count = 2,
        .problem = .{ .kind = .syntax_errors, .rules = &.{ &breaking, &two_to_three } },
    });
}

/// Edits text after the end of the file.
const out_of_bounds: Rule = .{
    .name = "out-of-bounds",
    .summary = "",
    .explanation = "",
    .origin = "",
    .is_default = false,
    .check = editPastTheEnd,
};

fn editPastTheEnd(pass: *Rule.Pass) Allocator.Error!void {
    const length: u32 = @intCast(pass.source.text.len);
    try pass.report(.from_raw_offsets(0, 1), "", .{
        .edits = &.{.{ .region = .from_raw_offsets(length, length + 1), .replacement = "" }},
    });
}

test "an edit that can't be made stops the file where it was" {
    try expectResult("first = 1\n", &.{ &one_to_two, &out_of_bounds }, .{
        .text = "first = 1\n",
        .fix_count = 0,
        .finding_count = 2,
        .problem = .{ .kind = .broken_edit, .rules = &.{&out_of_bounds} },
    });
}
