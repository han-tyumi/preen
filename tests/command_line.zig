//! What the built preen is run with, from the folder `tests/fixtures`. What each case prints is
//! in `tests/expected`, in a file named after it, unless it only has to contain something.

pub const Case = struct {
    name: []const u8,
    arguments: []const []const u8,
    exit_code: u8 = 0,

    /// Where everything is printed. The other stream stays empty.
    prints_to: enum { output, errors } = .output,
    forces_color: bool = false,

    /// What standard output must contain, for a case whose output changes with every new rule.
    contains: ?[]const u8 = null,
};

/// The environment variables that choose colors.
pub const color_variables = [_][]const u8{
    "FORCE_COLOR",
    "NO_COLOR",
    "ROC_HIGH_CONTRAST",
};

/// The programs in `tests` that run preen where a case can't, such as over files it changes.
pub const programs = [_][]const u8{ "fixes", "streams" };

pub const cases = [_]Case{
    .{
        .name = "clean-file",
        .arguments = &.{ "check", "shop/Slot.roc" },
    },
    .{
        .name = "finding",
        .arguments = &.{ "check", "shop/Price.roc" },
        .exit_code = 2,
        .prints_to = .errors,
    },
    .{
        .name = "finding-in-color",
        .arguments = &.{ "check", "shop/Price.roc" },
        .exit_code = 2,
        .prints_to = .errors,
        .forces_color = true,
    },
    .{
        .name = "finding",
        .arguments = &.{ "check", "shop/Price.roc", "--no-color" },
        .exit_code = 2,
        .prints_to = .errors,
        .forces_color = true,
    },
    .{
        .name = "syntax-error",
        .arguments = &.{ "check", "broken/Receipt.roc" },
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "missing-file",
        .arguments = &.{ "check", "shop/Missing.roc" },
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "folder",
        .arguments = &.{ "check", "./shop/" },
        .exit_code = 2,
        .prints_to = .errors,
    },
    .{
        .name = "no-path",
        .arguments = &.{"check"},
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "several-paths",
        .arguments = &.{ "check", "shop/Missing.roc", "shop/Price.roc", "shop/Slot.roc" },
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "rule-turned-off",
        .arguments = &.{ "check", "--no-rule=void-module", "shop" },
    },
    .{
        .name = "rule-turned-on",
        .arguments = &.{ "check", "--rule=one-letter-names", "shop/Menu.roc" },
        .exit_code = 2,
        .prints_to = .errors,
    },
    .{
        .name = "type-in-another-module",
        .arguments = &.{ "check", "--rule=argument-count", "shop/Order.roc" },
        .exit_code = 2,
        .prints_to = .errors,
    },
    .{
        .name = "unknown-rule",
        .arguments = &.{ "check", "--no-rule=void-modules", "shop" },
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "unknown-flag",
        .arguments = &.{ "check", "--no-colour", "shop" },
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "unknown-command",
        .arguments = &.{"shop"},
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{ .name = "rules", .arguments = &.{"rules"}, .contains = "\n  void-module " },
    .{ .name = "explain", .arguments = &.{ "explain", "void-module" } },
    .{
        .name = "licenses",
        .arguments = &.{"licenses"},
        .contains = @embedFile("../legal_details"),
    },
    .{ .name = "help", .arguments = &.{} },
    .{ .name = "help", .arguments = &.{"--help"} },
    .{ .name = "help-check", .arguments = &.{ "check", "--help" } },
};
