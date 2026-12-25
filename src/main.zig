//! preen checks Roc files against a project's conventions. This is its command line, which runs,
//! prints and exits as `roc`'s own does.

const std = @import("std");
const Allocator = std.mem.Allocator;

const versions = @import("versions");

const arguments = @import("arguments.zig");
const catalog = @import("catalog.zig");
const check = @import("check.zig");
const Config = @import("Config.zig");
const discovery = @import("discovery.zig");
const licenses = @import("licenses.zig");
const Printer = @import("Printer.zig");
const rules = @import("rules.zig");
const terminal = @import("terminal.zig");

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const invocation = try arguments.parse(
        arena,
        (try init.minimal.args.toSlice(arena))[1..],
        &rules.all,
    );

    const console: terminal.Utf8Console = .init();
    defer console.restore();
    const options: terminal.Options = .{
        .forbids_color = invocation.forbids_color,
        .environment = init.environ_map,
    };

    // Streaming, so that runs that share a file don't write over each other.
    var output_buffer: [4096]u8 = undefined;
    var output = terminal.asOpened(.stdout()).writerStreaming(io, &output_buffer);
    const output_config = terminal.configFor(arena, io, .stdout(), options);
    var report_buffer: [4096]u8 = undefined;
    var reports = terminal.asOpened(.stderr()).writerStreaming(io, &report_buffer);
    const report_config = terminal.configFor(arena, io, .stderr(), options);

    const exit_code = try run(init, invocation.command, .{
        .output = .{ .writer = &output.interface, .config = output_config },
        .reports = .{ .writer = &reports.interface, .config = report_config },
    });
    try output.interface.flush();
    try reports.interface.flush();
    return exit_code;
}

/// Where to print: what was asked for goes to `output`, and what's wrong to `reports`.
const Printers = struct { output: Printer, reports: Printer };

fn run(init: std.process.Init, command: arguments.Command, printers: Printers) !u8 {
    const arena = init.arena.allocator();
    const output = printers.output.writer;
    switch (command) {
        .check => |requested| return check_command: {
            var error_commands: std.Io.Writer.Allocating = .init(arena);
            var check_printers = printers;
            if (requested.annotates) check_printers.reports.error_commands = &error_commands.writer;
            const exit_code = try checkPaths(init, requested, check_printers);

            // After the whole report, so that it reads the same with them.
            try printers.reports.writer.flush();
            try output.writeAll(error_commands.written());
            break :check_command exit_code;
        },
        .rules => return listRules(init, printers),
        .explain => |rule| try catalog.explain(output, rule),
        .version => try output.print("preen {s}, for Roc {s}\n", .{ versions.preen, versions.roc }),
        .licenses => try output.writeAll(licenses.notices),
        .help => |text| try output.writeAll(text),
        .problem => |problem| {
            try printers.reports.printProblem(arena, problem);
            return 1;
        },
    }
    return 0;
}

fn listRules(init: std.process.Init, printers: Printers) !u8 {
    const arena = init.arena.allocator();
    const output = printers.output.writer;
    const config = switch (try Config.find(arena, init.io, .{
        .known_rules = &rules.all,
        .working_folder = .cwd(),
        .working_path = try std.process.currentPathAlloc(init.io, arena),
    })) {
        .config => |config| config,
        .problem => |problem| {
            try printers.reports.printConfigProblem(arena, problem);

            // Its report can send people to this list, so they get it all the same.
            try printers.reports.writer.flush();
            try catalog.list(output, &rules.all, null);
            return 1;
        },
    };
    try catalog.list(output, &rules.all, if (config.path) |path| .{
        .path = path,
        .selected = try rules.select(arena, &rules.all, config.choices),
    } else null);
    return 0;
}

fn checkPaths(init: std.process.Init, requested: arguments.Check, printers: Printers) !u8 {
    const arena = init.arena.allocator();
    const working_path = try std.process.currentPathAlloc(init.io, arena);
    const config = switch (try Config.find(arena, init.io, .{
        .known_rules = &rules.all,
        .working_folder = .cwd(),
        .working_path = working_path,
    })) {
        .config => |config| config,
        .problem => |problem| {
            try printers.reports.printConfigProblem(arena, problem);
            return 1;
        },
    };
    const found = try discovery.find(arena, init.io, requested.paths, .{
        .working_folder = .cwd(),
        .working_path = working_path,
        .config_path = config.path,
    });

    // The last choice of a rule decides, so the command line's are last.
    const choices = try std.mem.concat(
        arena,
        rules.Choice,
        &.{ config.choices, requested.choices },
    );
    const outcome = try check.run(init.gpa, init.io, found, .{
        .rules = try rules.select(arena, &rules.all, choices),
        .allowances = config.allowances,
        .fixes = requested.fixes,
        .printer = printers.reports,
        .working_folder = .cwd(),
    });
    defer init.gpa.free(outcome.fixed);

    // Both can be shown in one terminal, where fixes are part of the summary.
    try printers.reports.writer.flush();
    for (outcome.fixed) |fixed| try printers.output.printFixed(fixed);
    try printers.output.writer.flush();

    const tally = outcome.tally;
    const only_path = try onlyPath(arena, requested.paths, working_path);
    if (tally.isEmpty()) {
        try printers.output.printNothingFound(found.files.len, only_path);
    } else {
        try printers.reports.printTally(tally, only_path);
    }
    return tally.exitCode();
}

/// The path that was asked for, for the summary to name, unless it's the working folder or one of
/// several.
fn onlyPath(
    arena: Allocator,
    paths: []const []const u8,
    working_path: []const u8,
) Allocator.Error!?[]const u8 {
    if (paths.len != 1) return null;
    const path = try discovery.tidyPath(arena, paths[0], working_path);
    return if (std.mem.eql(u8, path, ".")) null else path;
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("testing.zig");
}
