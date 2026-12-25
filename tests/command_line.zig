//! What the built preen is run with, from a folder in `tests/fixtures`. What each case prints is
//! in `tests/expected`, in a file named after it, unless it only has to contain something.

pub const Case = struct {
    name: []const u8,
    arguments: []const []const u8,

    /// Where it's run, in `tests/fixtures`. A folder with no config uses the nearest above, and
    /// `tests/fixtures` has an empty one, so that none from outside the repository is read.
    folder: []const u8 = ".",
    exit_code: u8 = 0,

    /// Where everything is printed. The other stream stays empty.
    prints_to: enum { output, errors } = .output,
    forces_color: bool = false,

    /// What standard output must be, for a case that prints a report to the errors too. It's named
    /// as the files in `tests/expected` are.
    output_name: ?[]const u8 = null,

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
pub const programs = [_][]const u8{ "config", "fixes", "streams" };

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
        .name = "finding",
        .arguments = &.{ "check", "--github-annotations", "shop/Price.roc" },
        .exit_code = 2,
        .prints_to = .errors,
        .output_name = "finding-annotations",
    },
    .{
        .name = "syntax-error",
        .arguments = &.{ "check", "--github-annotations", "broken/Receipt.roc" },
        .exit_code = 1,
        .prints_to = .errors,
        .output_name = "syntax-error-annotations",
    },
    .{
        .name = "missing-file",
        .arguments = &.{ "check", "shop/Missing.roc" },
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "missing-file",
        .arguments = &.{ "check", "--github-annotations", "shop/Missing.roc" },
        .exit_code = 1,
        .prints_to = .errors,
        .output_name = "missing-file-annotations",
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
    .{
        .name = "config",
        .folder = "shop",
        .arguments = &.{"check"},
        .exit_code = 2,
        .prints_to = .errors,
    },
    .{
        .name = "config-turns-rule-off",
        .folder = "shop",
        .arguments = &.{ "check", "Price.roc" },
    },
    .{
        .name = "config-and-flags",
        .folder = "shop",
        .arguments = &.{
            "check",
            "--no-rule=one-letter-names",
            "--rule=void-module",
            "Menu.roc",
            "Price.roc",
        },
        .exit_code = 2,
        .prints_to = .errors,
    },
    .{
        .name = "config-in-folder-above",
        .folder = "shop/discounts",
        .arguments = &.{ "check", ".." },
        .exit_code = 2,
        .prints_to = .errors,
    },
    .{
        .name = "config-nearest",
        .folder = "shop/till",
        .arguments = &.{ "check", "../Menu.roc", "../Order.roc", "../Price.roc" },
        .exit_code = 2,
        .prints_to = .errors,
    },
    .{
        .name = "config-mistakes",
        .folder = "broken/configs/mistakes",
        .arguments = &.{ "check", "../../../shop" },
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "config-mistakes",
        .folder = "broken/configs/mistakes",
        .arguments = &.{ "check", "--github-annotations", "../../../shop" },
        .exit_code = 1,
        .prints_to = .errors,
        .output_name = "config-mistakes-annotations",
    },
    .{
        .name = "config-not-lists",
        .folder = "broken/configs/not-lists",
        .arguments = &.{ "check", "../../../shop" },
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "config-not-a-record",
        .folder = "broken/configs/not-a-record",
        .arguments = &.{ "check", "../../../shop" },
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "config-missing-record",
        .folder = "broken/configs/missing-record",
        .arguments = &.{ "check", "../../../shop" },
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "config-allow",
        .folder = "shop/window",
        .arguments = &.{ "check", "--rule=one-letter-fields" },
        .exit_code = 2,
        .prints_to = .errors,
    },
    .{
        .name = "config-allow-mistakes",
        .folder = "broken/configs/allow",
        .arguments = &.{ "check", "../../../shop" },
        .exit_code = 1,
        .prints_to = .errors,
    },
    .{
        .name = "rules-with-config",
        .folder = "shop/discounts",
        .arguments = &.{"rules"},
        .contains = @embedFile("expected/rules-with-config.txt"),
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
    .{ .name = "help-rules", .arguments = &.{ "help", "rules" } },
};
