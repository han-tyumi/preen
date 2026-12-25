//! The command line, read: which command to run, or what's wrong with how it was written. Flags
//! are written and refused as `roc` does its own.

const std = @import("std");
const Allocator = std.mem.Allocator;

const suggestion = @import("reporting").suggestion;

const Rule = @import("Rule.zig");
const rules = @import("rules.zig");

pub const Invocation = struct {
    command: Command,

    /// Whether `--no-color` was given. It holds for a problem's report too, so it's apart from
    /// the command.
    forbids_color: bool,
};

pub const Command = union(enum) {
    check: Check,
    rules,
    explain: *const Rule,
    version,
    licenses,

    /// The text to print.
    help: []const u8,
    problem: Problem,
};

pub const Check = struct {
    /// Files and folders, as they were written. Never empty.
    paths: []const []const u8,

    /// What the flags turn on and off, in the order they were written.
    choices: []const rules.Choice = &.{},

    /// Whether `--fix` was given.
    fixes: bool = false,

    /// Whether `--github-annotations` was given.
    annotates: bool = false,
};

pub const Problem = union(enum) {
    unknown_command: Misspelling,
    unknown_flag: struct {
        /// Null for a flag that comes before any command.
        command: ?Name,
        flag: Misspelling,
    },
    unexpected_argument: struct { command: Name, argument: []const u8 },
    missing_rule_name,
    missing_flag_value: []const u8,
    unknown_rule: Misspelling,
};

/// A name that isn't one preen knows, and the one it's closest to, if any is close.
pub const Misspelling = struct {
    written: []const u8,
    closest: ?[]const u8,

    pub fn of(
        arena: Allocator,
        written: []const u8,
        candidates: []const []const u8,
    ) Allocator.Error!Misspelling {
        const index = try suggestion.closestCandidate(arena, written, candidates);
        return .{
            .written = written,
            .closest = if (index) |closest| candidates[closest] else null,
        };
    }
};

pub const NamedRule = union(enum) { known: *const Rule, unknown: Misspelling };

pub fn ruleNamed(
    arena: Allocator,
    name: []const u8,
    known_rules: []const *const Rule,
) Allocator.Error!NamedRule {
    const names = try arena.alloc([]const u8, known_rules.len);
    for (known_rules, names) |rule, *known_name| {
        if (std.mem.eql(u8, rule.name, name)) return .{ .known = rule };
        known_name.* = rule.name;
    }
    return .{ .unknown = try .of(arena, name, names) };
}

/// Every command, in the order help lists them.
pub const Name = enum { check, rules, explain, version, licenses, help };

const main_help =
    \\Check Roc code against a project's conventions
    \\
    \\Usage: preen [OPTIONS] <COMMAND>
    \\
    \\Commands:
    \\  check     Check .roc files, and the .roc files in folders
    \\  rules     List every rule, and whether it runs
    \\  explain   Explain what a rule asks for and where it comes from
    \\  version   Print preen's version, and the version of Roc it reads
    \\  licenses  Print the licenses of preen and of the code it's built with
    \\  help      Print this message, or the help of a command
    \\
    \\Options:
    \\      --no-color  Do not use ANSI escape codes in CLI output
    \\  -h, --help      Print help
    \\  -v, --version   Print preen's version, and the version of Roc it reads
    \\
;

const check_help =
    \\Check .roc files, and the .roc files in folders, against the rules that are turned on
    \\
    \\Usage: preen check [OPTIONS] [PATH]...
    \\
    \\Arguments:
    \\  [PATH]...  A file to check, or a folder to check every .roc file in [default: .]
    \\
    \\Options:
    \\      --fix                 Make the edits that findings have, then check what's left
    \\      --rule=<name>         Turn on a rule that doesn't run by default; repeatable
    \\      --no-rule=<name>      Turn off a rule that runs by default; repeatable
    \\      --github-annotations  Also print each finding as a GitHub `::error` command
    \\      --no-color            Do not use ANSI escape codes in CLI output
    \\      --                    Treat all remaining arguments as paths
    \\  -h, --help                Print help
    \\
    \\The exit code is 0 when nothing is found, 2 when something is, and 1 when a file can't be read
    \\or has syntax errors. With --fix, that's after fixing, and 1 when a file can't be fixed too.
    \\
    \\A project can choose its rules in a `preen.roc` too, which is read and never run:
    \\    preen = { on: ["<rule>"], off: ["<rule>"] }
    \\The one in this folder is read, or else the nearest above it. Flags given here win over it.
    \\It can also let names through, for a rule whose `preen explain <rule>` shows how.
    \\Run `preen rules` to see the rules, and which of them run.
    \\
    \\GitHub shows what --github-annotations prints on the lines of a pull request, for syntax
    \\errors and mistakes in preen.roc too, and on a file or folder that can't be read. It goes to
    \\standard output, after the report. Run preen at the top of the repository, as GitHub takes
    \\the paths to start there. A workflow step:
    \\    - run: preen check --github-annotations
    \\
;

const rules_help =
    \\List every rule, and whether it runs
    \\
    \\Usage: preen rules [OPTIONS]
    \\
    \\Options:
    \\      --no-color  Do not use ANSI escape codes in CLI output
    \\  -h, --help      Print help
    \\
    \\With a `preen.roc` in this folder, or in one above it, the rules that run are the ones it
    \\leaves on. Without one, they're the defaults.
    \\
;

const explain_help =
    \\Explain what a rule asks for and where it comes from
    \\
    \\Usage: preen explain [OPTIONS] <RULE>
    \\
    \\Arguments:
    \\  <RULE>  The name of a rule, as `preen rules` lists it
    \\
    \\Options:
    \\      --no-color  Do not use ANSI escape codes in CLI output
    \\  -h, --help      Print help
    \\
;

const version_help =
    \\Print preen's version, and the version of Roc it reads
    \\
    \\Usage: preen version [OPTIONS]
    \\
    \\Options:
    \\      --no-color  Do not use ANSI escape codes in CLI output
    \\  -h, --help      Print help
    \\
;

const licenses_help =
    \\Print the licenses of preen and of the code it's built with
    \\
    \\Usage: preen licenses [OPTIONS]
    \\
    \\Options:
    \\      --no-color  Do not use ANSI escape codes in CLI output
    \\  -h, --help      Print help
    \\
;

const command_names = names: {
    const commands = std.enums.values(Name);
    var names: [commands.len][]const u8 = undefined;
    for (commands, &names) |command, *name| name.* = @tagName(command);
    break :names names;
};
const common_flags = [_][]const u8{ "--help", "--no-color" };
const main_flags = common_flags ++ [_][]const u8{"--version"};
const check_flags = common_flags ++
    [_][]const u8{ "--fix", "--rule", "--no-rule", "--github-annotations" };

/// Reads the arguments after the program's name. `known_rules` are the ones that can be named.
pub fn parse(
    arena: Allocator,
    arguments: []const [:0]const u8,
    known_rules: []const *const Rule,
) Allocator.Error!Invocation {
    var parser: Parser = .{ .arena = arena, .known_rules = known_rules };
    const command = try parser.parseCommand(arguments);
    return .{ .command = command, .forbids_color = parser.forbids_color };
}

const Parser = struct {
    arena: Allocator,
    known_rules: []const *const Rule,
    forbids_color: bool = false,

    fn parseCommand(parser: *Parser, arguments: []const [:0]const u8) Allocator.Error!Command {
        for (arguments, 1..) |argument, next| {
            if (parser.readsColorFlag(argument)) continue;
            if (isHelpFlag(argument)) return .{ .help = main_help };
            if (isAnyOf(argument, &.{ "--version", "-v" })) return .version;
            if (isFlag(argument)) return parser.unknownFlag(null, argument);
            const name = std.meta.stringToEnum(Name, argument) orelse
                return parser.unknownCommand(argument);
            return parser.parseRest(name, arguments[next..]);
        }
        return .{ .help = main_help };
    }

    fn parseRest(
        parser: *Parser,
        name: Name,
        arguments: []const [:0]const u8,
    ) Allocator.Error!Command {
        var operands: std.ArrayList([]const u8) = .empty;
        var choices: std.ArrayList(rules.Choice) = .empty;
        var has_flags_ended = false;
        var fixes = false;
        var annotates = false;
        for (arguments) |argument| {
            if (has_flags_ended or !isFlag(argument)) {
                try operands.append(parser.arena, argument);
            } else if (isHelpFlag(argument)) {
                return .{ .help = helpOf(name) };
            } else if (parser.readsColorFlag(argument)) {
                continue;
            } else if (name == .check and std.mem.eql(u8, argument, "--")) {
                has_flags_ended = true;
            } else if (name == .check and std.mem.eql(u8, argument, "--fix")) {
                fixes = true;
            } else if (name == .check and std.mem.eql(u8, argument, "--github-annotations")) {
                annotates = true;
            } else if (if (name == .check) RuleFlag.parse(argument) else null) |flag| {
                const rule_name = flag.rule_name orelse
                    return .{ .problem = .{ .missing_flag_value = flag.name } };
                switch (try ruleNamed(parser.arena, rule_name, parser.known_rules)) {
                    .known => |rule| try choices.append(
                        parser.arena,
                        .{ .rule = rule, .is_on = flag.turns_on },
                    ),
                    .unknown => |name_written| return .{
                        .problem = .{ .unknown_rule = name_written },
                    },
                }
            } else {
                return parser.unknownFlag(name, argument);
            }
        }
        return parser.commandOf(name, .{
            .operands = operands.items,
            .choices = choices.items,
            .fixes = fixes,
            .annotates = annotates,
        });
    }

    const Parts = struct {
        operands: []const []const u8,
        choices: []const rules.Choice,
        fixes: bool,
        annotates: bool,
    };

    fn commandOf(parser: *Parser, name: Name, parts: Parts) Allocator.Error!Command {
        const operand_limit: usize = switch (name) {
            .check => std.math.maxInt(usize),
            .explain, .help => 1,
            .rules, .version, .licenses => 0,
        };
        if (parts.operands.len > operand_limit) return .{ .problem = .{ .unexpected_argument = .{
            .command = name,
            .argument = parts.operands[operand_limit],
        } } };

        const operand = if (parts.operands.len > 0) parts.operands[0] else null;
        switch (name) {
            .check => return .{ .check = .{
                .paths = if (operand == null) &.{"."} else parts.operands,
                .choices = parts.choices,
                .fixes = parts.fixes,
                .annotates = parts.annotates,
            } },
            .rules => return .rules,
            .explain => {
                const rule_name = operand orelse return .{ .problem = .missing_rule_name };
                switch (try ruleNamed(parser.arena, rule_name, parser.known_rules)) {
                    .known => |rule| return .{ .explain = rule },
                    .unknown => |written| return .{ .problem = .{ .unknown_rule = written } },
                }
            },
            .version => return .version,
            .licenses => return .licenses,
            .help => {
                const written = operand orelse return .{ .help = main_help };
                const explained = std.meta.stringToEnum(Name, written) orelse
                    return parser.unknownCommand(written);
                return .{ .help = helpOf(explained) };
            },
        }
    }

    fn readsColorFlag(parser: *Parser, argument: []const u8) bool {
        const is_color_flag = std.mem.eql(u8, argument, "--no-color");
        if (is_color_flag) parser.forbids_color = true;
        return is_color_flag;
    }

    fn unknownCommand(parser: *Parser, written: []const u8) Allocator.Error!Command {
        return .{ .problem = .{
            .unknown_command = try .of(parser.arena, written, &command_names),
        } };
    }

    fn unknownFlag(parser: *Parser, command: ?Name, argument: []const u8) Allocator.Error!Command {
        const flags: []const []const u8 = if (command) |name| switch (name) {
            .check => &check_flags,
            .rules, .explain, .version, .licenses, .help => &common_flags,
        } else &main_flags;
        const written = std.mem.sliceTo(argument, '=');
        return .{ .problem = .{ .unknown_flag = .{
            .command = command,
            .flag = try .of(parser.arena, written, flags),
        } } };
    }
};

/// `--rule=<name>` or `--no-rule=<name>`.
const RuleFlag = struct {
    name: []const u8,
    turns_on: bool,

    /// Null when the flag has no value.
    rule_name: ?[]const u8,

    fn parse(argument: []const u8) ?RuleFlag {
        const name, const value = std.mem.cutScalar(u8, argument, '=') orelse .{ argument, "" };
        const turns_on = std.mem.eql(u8, name, "--rule");
        if (!turns_on and !std.mem.eql(u8, name, "--no-rule")) return null;
        return .{
            .name = name,
            .turns_on = turns_on,
            .rule_name = if (value.len > 0) value else null,
        };
    }
};

fn helpOf(name: Name) []const u8 {
    return switch (name) {
        .check => check_help,
        .rules => rules_help,
        .explain => explain_help,
        .version => version_help,
        .licenses => licenses_help,
        .help => main_help,
    };
}

fn isFlag(argument: []const u8) bool {
    return std.mem.startsWith(u8, argument, "-");
}

fn isHelpFlag(argument: []const u8) bool {
    return isAnyOf(argument, &.{ "--help", "-h" });
}

fn isAnyOf(argument: []const u8, spellings: []const []const u8) bool {
    for (spellings) |spelling| {
        if (std.mem.eql(u8, argument, spelling)) return true;
    }
    return false;
}

const example_rules = [_]*const Rule{
    &exampleRule("import-order", false),
    &exampleRule("void-module", true),
};

fn exampleRule(name: []const u8, is_default: bool) Rule {
    return .{
        .name = name,
        .summary = "A summary",
        .explanation = "An explanation",
        .origin = "An origin",
        .is_default = is_default,
        .check = undefined,
    };
}

fn expectCommand(expected: Command, arguments: []const [:0]const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const invocation = try parse(arena.allocator(), arguments, &example_rules);
    try std.testing.expectEqualDeep(expected, invocation.command);
}

fn expectProblem(expected: Problem, arguments: []const [:0]const u8) !void {
    try expectCommand(.{ .problem = expected }, arguments);
}

test "check takes files and folders, and the current folder without any" {
    try expectCommand(
        .{ .check = .{ .paths = &.{ "a.roc", "src" } } },
        &.{ "check", "a.roc", "src" },
    );
    try expectCommand(
        .{ .check = .{ .paths = &.{"."} } },
        &.{"check"},
    );
}

test "rules are turned on and off by name, in the order they're written" {
    try expectCommand(
        .{ .check = .{ .paths = &.{ "a.roc", "src" }, .choices = &.{
            .{ .rule = example_rules[1], .is_on = false },
            .{ .rule = example_rules[0], .is_on = true },
            .{ .rule = example_rules[1], .is_on = true },
        } } },
        &.{
            "check",
            "a.roc",
            "--no-rule=void-module",
            "--rule=import-order",
            "src",
            "--rule=void-module",
        },
    );
}

test "only check fixes, and only when it's asked to" {
    try expectCommand(
        .{ .check = .{ .paths = &.{"src"}, .fixes = true } },
        &.{ "check", "--fix", "src" },
    );
    try expectCommand(
        .{ .check = .{ .paths = &.{"--fix"}, .fixes = false } },
        &.{ "check", "--", "--fix" },
    );
    try expectProblem(
        .{ .unknown_flag = .{
            .command = .rules,
            .flag = .{ .written = "--fix", .closest = null },
        } },
        &.{ "rules", "--fix" },
    );
    try expectProblem(
        .{ .unknown_flag = .{
            .command = .check,
            .flag = .{ .written = "--fixes", .closest = "--fix" },
        } },
        &.{ "check", "--fixes" },
    );
}

test "check prints GitHub's commands only when it's asked to" {
    try expectCommand(
        .{ .check = .{ .paths = &.{"src"}, .annotates = true } },
        &.{ "check", "src", "--github-annotations" },
    );
    try expectProblem(
        .{ .unknown_flag = .{
            .command = .check,
            .flag = .{ .written = "--github-annotation", .closest = "--github-annotations" },
        } },
        &.{ "check", "--github-annotation" },
    );
}

test "everything after -- is a path" {
    try expectCommand(
        .{ .check = .{ .paths = &.{ "a.roc", "--rule", "--" } } },
        &.{ "check", "a.roc", "--", "--rule", "--" },
    );
}

test "a rule that isn't known is a problem that names the closest one" {
    try expectProblem(
        .{ .unknown_rule = .{ .written = "void_module", .closest = "void-module" } },
        &.{ "check", "--rule=void_module" },
    );
    try expectProblem(
        .{ .unknown_rule = .{ .written = "imports-order", .closest = "import-order" } },
        &.{ "explain", "imports-order" },
    );
    try expectProblem(
        .{ .unknown_rule = .{ .written = "tabs", .closest = null } },
        &.{ "check", "--no-rule=tabs" },
    );
}

test "a flag that isn't known is a problem that names the closest one its command takes" {
    try expectProblem(
        .{ .unknown_flag = .{
            .command = .check,
            .flag = .{ .written = "--rules", .closest = "--rule" },
        } },
        &.{ "check", "--rules=void-module" },
    );
    try expectProblem(
        .{ .unknown_flag = .{
            .command = .rules,
            .flag = .{ .written = "--rule", .closest = null },
        } },
        &.{ "rules", "--rule=void-module" },
    );
    try expectProblem(
        .{ .unknown_flag = .{
            .command = null,
            .flag = .{ .written = "--versions", .closest = "--version" },
        } },
        &.{ "--versions", "check" },
    );
}

test "a command that isn't known is a problem that names the closest one" {
    try expectProblem(
        .{ .unknown_command = .{ .written = "checks", .closest = "check" } },
        &.{"checks"},
    );
    try expectProblem(
        .{ .unknown_command = .{ .written = "src", .closest = null } },
        &.{ "help", "src" },
    );
}

test "a rule's flag needs a value, and explain needs a rule" {
    try expectProblem(.{ .missing_flag_value = "--rule" }, &.{ "check", "--rule", "a.roc" });
    try expectProblem(.{ .missing_flag_value = "--no-rule" }, &.{ "check", "--no-rule=" });
    try expectProblem(.missing_rule_name, &.{"explain"});
}

test "an argument a command doesn't take is a problem" {
    try expectProblem(
        .{ .unexpected_argument = .{ .command = .licenses, .argument = "roc" } },
        &.{ "licenses", "roc" },
    );
    try expectProblem(
        .{ .unexpected_argument = .{ .command = .rules, .argument = "src" } },
        &.{ "rules", "src" },
    );
    try expectProblem(
        .{ .unexpected_argument = .{ .command = .explain, .argument = "b" } },
        &.{ "explain", "a", "b" },
    );
}

test "explain, rules, licenses and version" {
    try expectCommand(.{ .explain = example_rules[0] }, &.{ "explain", "import-order" });
    try expectCommand(.rules, &.{"rules"});
    try expectCommand(.licenses, &.{"licenses"});
    for ([_][:0]const u8{ "version", "--version", "-v" }) |written| {
        try expectCommand(.version, &.{written});
    }
}

test "help is for preen or for one command, and wins over what comes after it" {
    try expectCommand(.{ .help = main_help }, &.{});
    try expectCommand(.{ .help = main_help }, &.{"help"});
    try expectCommand(.{ .help = main_help }, &.{ "-h", "--nope" });
    try expectCommand(.{ .help = check_help }, &.{ "help", "check" });
    try expectCommand(.{ .help = check_help }, &.{ "check", "src", "--help", "--nope" });
    try expectCommand(.{ .help = explain_help }, &.{ "explain", "-h" });
}

test "--no-color holds wherever it's written, but not as a path" {
    const cases = [_]struct { is_forbidden: bool, arguments: []const [:0]const u8 }{
        .{ .is_forbidden = false, .arguments = &.{"check"} },
        .{ .is_forbidden = true, .arguments = &.{ "--no-color", "check" } },
        .{ .is_forbidden = true, .arguments = &.{ "check", "src", "--no-color" } },
        .{ .is_forbidden = true, .arguments = &.{ "--no-color", "check", "--nope" } },
        .{ .is_forbidden = false, .arguments = &.{ "check", "--", "--no-color" } },
    };
    for (cases) |case| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const invocation = try parse(arena.allocator(), case.arguments, &example_rules);
        try std.testing.expectEqual(case.is_forbidden, invocation.forbids_color);
    }
}

test "help names every command, and every flag that's taken" {
    for (command_names) |name| {
        try std.testing.expect(std.mem.find(u8, main_help, name) != null);
    }
    for (std.enums.values(Name)) |name| {
        for (common_flags) |flag| {
            try std.testing.expect(std.mem.find(u8, helpOf(name), flag) != null);
        }
    }
    for (check_flags) |flag| {
        try std.testing.expect(std.mem.find(u8, check_help, flag) != null);
    }
    for (main_flags) |flag| {
        try std.testing.expect(std.mem.find(u8, main_help, flag) != null);
    }
}
