//! A line is at most 100 characters long.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");

const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const expectFindings = @import("../testing.zig").expectFindings;

pub const rule: Rule = .{
    .name = "line-length",
    .summary = "A line is at most 100 characters long, with a tab as four",
    .explanation =
    \\`roc fmt` doesn't wrap a long line, but it keeps the breaks you write. Break a call after `(`
    \\and end its last argument with a comma:
    \\
    \\    create_font(    # This
    \\        height,
    \\        weight,
    \\    )
    \\
    \\A platform's or an app's header can be longer, because `roc fmt` lays it out itself.
    ,
    .origin = "A project's own choice, which Roc's documents don't ask for",
    .is_default = false,
    .check = check,
};

const longest_line = 100;
const tab_width = 4;

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const header = headerOf(pass.source);
    var line_start: usize = 0;
    var lines = std.mem.splitScalar(u8, pass.source.text, '\n');
    while (lines.next()) |whole_line| {
        defer line_start += whole_line.len + 1;
        const line = std.mem.trimEnd(u8, whole_line, "\r");
        const line_end = line_start + line.len;
        const is_in_header = line_end > header.start.offset and line_start < header.end.offset;
        if (is_in_header) continue;
        const measured = measure(line);
        const excess = measured.excess orelse continue;
        try pass.report(
            .from_raw_offsets(@intCast(line_start + excess), @intCast(line_end)),
            try pass.arena.print(
                "the line is {d} characters long, with a tab as four, and 100 at most",
                .{measured.width},
            ),
            .{},
        );
    }
}

/// A platform's or an app's header, or an empty region.
fn headerOf(source: *const Source) base.Region {
    const store = source.ast.store;
    return switch (store.getHeader(store.getFile().header)) {
        inline .platform, .app => |header| source.regionOf(header.region),
        .module, .package, .hosted, .type_module, .default_app, .malformed => .zero(),
    };
}

const Measured = struct {
    /// In characters, which are Unicode code points, with a tab as four.
    width: usize,

    /// Where the first character that's too many starts, if there is one.
    excess: ?usize,
};

fn measure(line: []const u8) Measured {
    var measured: Measured = .{ .width = 0, .excess = null };
    for (line, 0..) |byte, index| {
        // The bytes of a character after its first aren't characters.
        if (byte & 0b1100_0000 == 0b1000_0000) continue;
        measured.width += if (byte == '\t') tab_width else 1;
        if (measured.width > longest_line and measured.excess == null) measured.excess = index;
    }
    return measured;
}

/// Ends a line of a test at a width, in letters that are one byte long or two.
const letters_60: [60]u8 = @splat('x');
const accented_60 = std.mem.asBytes(&@as([60][2]u8, @splat("é".*)));

test "a line is 100 characters at most, with a tab as four" {
    // The tab, the name, ` = ` and the quotes are 40 characters with the name's 31.
    const start = "Text :: [].{\n    a_name_of_thirty_one_characters = \"";
    try expectFindings(&rule, start ++ letters_60 ++ "\"\n}\n", "");
    try expectFindings(&rule, start ++ accented_60 ++ "\"\n}\n", "");
    try expectFindings(&rule, start ++ accented_60 ++ "é\"\n}\n",
        \\2:159: the line is 101 characters long, with a tab as four, and 100 at most
        \\
    );
}

test "comments, text and lines with Windows breaks are measured too" {
    const start = "# " ++ letters_60 ++ " a comment with thirty-eight characters";
    try expectFindings(&rule, start ++ "\r\ntotal = 1\r\n",
        \\1:101: the line is 101 characters long, with a tab as four, and 100 at most
        \\
    );
    try expectFindings(&rule, "text =\n    \\\\" ++ letters_60 ++ letters_60 ++ "\n",
        \\2:98: the line is 126 characters long, with a tab as four, and 100 at most
        \\
    );
}

test "a platform's and an app's header can be longer, and the lines around it can't" {
    const platform = "platform \"\"\n" ++
        "    requires {}\n    exposes []\n    packages {}\n    provides {}\n" ++
        "    targets: { x64win: { inputs: [\"" ++ letters_60 ++ letters_60 ++ "\"] } }\n";
    const long = "long = \"" ++ letters_60 ++ letters_60 ++ "\"\n";
    try expectFindings(&rule, platform ++ "\nimport Host\n\n" ++ long,
        \\10:101: the line is 129 characters long, with a tab as four, and 100 at most
        \\
    );
    const app = "app [main!] { pf: platform \"" ++ letters_60 ++ letters_60 ++ "\" }\n";
    try expectFindings(&rule, "# " ++ letters_60 ++ letters_60 ++ "\n" ++ app,
        \\1:101: the line is 122 characters long, with a tab as four, and 100 at most
        \\
    );
}
