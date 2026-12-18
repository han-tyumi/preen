//! One place where a Roc file doesn't follow a rule, and how to mend it when preen can.

const std = @import("std");

const base = @import("base");

const Rule = @import("Rule.zig");

const Finding = @This();

rule: *const Rule,
region: base.Region,
message: []const u8,

/// What to change so the rule holds, without changing what the code does. Empty when preen can't.
edits: []const Edit = &.{},

/// New text for a region of the file.
pub const Edit = struct { region: base.Region, replacement: []const u8 };

/// The order findings are shown in: by place in the file, then by rule.
pub fn isBefore(_: void, first: Finding, second: Finding) bool {
    if (first.region.start.offset != second.region.start.offset) {
        return first.region.start.offset < second.region.start.offset;
    }
    return std.mem.lessThan(u8, first.rule.name, second.rule.name);
}
