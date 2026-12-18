//! preen checks Roc files against a project's conventions.
//!
//! `preen <file>...` prints `file:line:column: message (rule)` for each finding.

const std = @import("std");

const Rule = @import("Rule.zig");
const rules = @import("rules.zig");
const Source = @import("Source.zig");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;

    var defaults: std.ArrayList(*const Rule) = .empty;
    for (rules.all) |rule| {
        if (rule.is_default) try defaults.append(arena, rule);
    }

    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &buffer);
    const output = &stdout.interface;
    var finding_count: usize = 0;
    for ((try init.minimal.args.toSlice(arena))[1..]) |path| {
        const text = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
        const source: Source = try .init(arena, path, text);
        if (source.hasSyntaxErrors()) {
            try output.print("{s}: this isn't Roc that `roc check` accepts\n", .{path});
            try output.flush();
            std.process.exit(1);
        }
        for (try rules.check(arena, &source, defaults.items)) |finding| {
            const position = source.positionOf(finding.region);
            try output.print("{s}:{d}:{d}: {s} ({s})\n", .{
                path,
                position.line,
                position.column,
                finding.message,
                finding.rule.name,
            });
            finding_count += 1;
        }
    }
    try output.flush();
    if (finding_count > 0) std.process.exit(2);
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("arguments.zig");
    _ = @import("discovery.zig");
    _ = @import("Tally.zig");
    _ = @import("Printer.zig");
    _ = @import("terminal.zig");
    _ = @import("testing.zig");
}
