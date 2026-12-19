//! A convention preen can check: its name, what it asks for, where it comes from, and the check.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");

const Finding = @import("Finding.zig");
const Project = @import("Project.zig");
const Source = @import("Source.zig");

const Rule = @This();

/// What the rule is called on the command line, in `kebab-case`.
name: []const u8,

/// One line saying what the rule asks for.
summary: []const u8,

/// What to write and what not to, with an example, for `preen explain`.
explanation: []const u8,

/// Where the convention comes from, such as a section of Roc's langref, or `own_choice`.
origin: []const u8,

/// Whether the rule runs unless it's turned off. Only a rule that Roc's own documents or code ask
/// for is a default.
is_default: bool,

/// Whether the rule could find `name`, for a rule whose names something outside a project can
/// spell. A project can let some of those through. Null for every other rule.
could_find: ?*const fn (name: []const u8) bool = null,

check: *const fn (pass: *Pass) Allocator.Error!void,

/// The origin of a rule that Roc has no view on.
pub const own_choice = "A project's own choice, which Roc's documents don't ask for";

/// One run of a rule over one file: what its check reads and reports to.
pub const Pass = struct {
    /// Freed when the whole check is over, so a message needs no `free`.
    arena: Allocator,
    source: *const Source,

    /// Where this file's imports lead, or null for a file on its own.
    project: ?*Project = null,
    rule: *const Rule,

    /// What the project lets through. A rule asks `allows`.
    allowed_names: []const []const u8 = &.{},
    findings: *std.ArrayList(Finding),

    pub const ReportOptions = struct { edits: []const Finding.Edit = &.{} };

    pub fn report(
        pass: *Pass,
        region: base.Region,
        message: []const u8,
        options: ReportOptions,
    ) Allocator.Error!void {
        try pass.findings.append(pass.arena, .{
            .rule = pass.rule,
            .region = region,
            .message = message,
            .edits = try pass.arena.dupe(Finding.Edit, options.edits),
        });
    }

    /// Whether the project lets this name through, so that the rule doesn't find it anywhere.
    pub fn allows(pass: *const Pass, name: []const u8) bool {
        for (pass.allowed_names) |allowed| {
            if (std.mem.eql(u8, allowed, name)) return true;
        }
        return false;
    }

    /// The module that an import names, read from its own file. The import is in `importer`: this
    /// file, or a module read before it. Null when a rule can't know what's in the module: it's
    /// from a package or the platform, or it can't be found or read.
    pub fn module(
        pass: *Pass,
        importer: *const Source,
        target: parse.AST.ImportTarget,
    ) Allocator.Error!?*const Source {
        const project = pass.project orelse return null;
        return project.module(importer, target);
    }
};
