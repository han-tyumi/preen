//! Checks that mise installs the Roc whose parser preen is built on, that the built preen says the
//! same versions as `build.zig.zon`, and that the README installs that version of preen.
//!
//! Takes the path of preen, the path of `mise.toml`, the versions of preen and of Roc in
//! `build.zig.zon`, and the path of `README.md`.

const std = @import("std");

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    const mise_config = try std.Io.Dir.cwd()
        .readFileAlloc(init.io, arguments[2], arena, .limited(1 << 20));
    const preen_version = arguments[3];
    const roc_version = arguments[4];

    const installed_roc = toolVersion(mise_config, "roc") orelse "none";
    if (!std.mem.eql(u8, installed_roc, roc_version)) {
        std.debug.print(
            "mise.toml installs roc {s}, but build.zig.zon builds preen on roc {s}\n",
            .{ installed_roc, roc_version },
        );
        return 1;
    }

    const printed = try std.process.run(arena, init.io, .{
        .argv = &.{ arguments[1], "version" },
    });
    const expected = try arena.print(
        "preen {s}, for Roc {s}\n",
        .{ preen_version, roc_version },
    );
    if (!std.mem.eql(u8, printed.stdout, expected)) {
        std.debug.print(
            "`preen version` prints {s}but by build.zig.zon it's {s}",
            .{ printed.stdout, expected },
        );
        return 1;
    }

    const readme = try std.Io.Dir.cwd()
        .readFileAlloc(init.io, arguments[5], arena, .limited(1 << 20));
    const documented = toolVersion(readme, "\"github:han-tyumi/preen\"") orelse "none";
    if (!std.mem.eql(u8, documented, preen_version)) {
        std.debug.print(
            "README.md installs preen {s}, but by build.zig.zon it's {s}\n",
            .{ documented, preen_version },
        );
        return 1;
    }
    return 0;
}

/// The version of a tool in a `[tools]` table, as `mise.toml` has one. Other tables name tools too.
fn toolVersion(config: []const u8, tool: []const u8) ?[]const u8 {
    var is_in_tools = false;
    var lines = std.mem.tokenizeAny(u8, config, "\r\n");
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "[")) {
            is_in_tools = std.mem.eql(u8, line, "[tools]");
        } else if (is_in_tools) {
            const name, const value = std.mem.cut(u8, line, " = ") orelse continue;
            if (std.mem.eql(u8, name, tool)) return std.mem.trim(u8, value, "\"");
        }
    }
    return null;
}
