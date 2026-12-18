//! Imports come in groups with a blank line between, the platform's first, each group sorted.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");
const Ast = parse.AST;

const Finding = @import("../Finding.zig");
const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const testing = @import("../testing.zig");

pub const rule: Rule = .{
    .name = "import-order",
    .summary = "Imports come in sorted groups: the platform's, other packages', then the project's",
    .explanation =
    \\Imports that follow one another come in groups with a blank line between: the platform's,
    \\other packages', then this project's modules and files. Each group is sorted by what it
    \\imports:
    \\
    \\    import pf.Stdout
    \\
    \\    import json.Parser
    \\
    \\    import Color
    \\    import Item
    \\    import "bag.json" as bag : Str
    \\
    \\Not `import Item` above `import Color`, or `import pf.Stdout` right above either. A blank line
    \\between the modules and the files is fine.
    \\
    \\The platform's are from the package that the file's header says is the platform, or from `pf`
    \\when the header doesn't say.
    ,
    .origin = "A project's own choice, which Roc's documents don't ask for",
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const ast = pass.source.ast;
    const file = ast.store.getFile();
    const platform: Platform = .of(ast, file);
    var run: std.ArrayList(Import) = .empty;
    for (ast.store.statementSlice(file.statements)) |index| {
        if (try Import.of(pass, ast.store.getStatement(index), platform)) |import| {
            try run.append(pass.arena, import);
        } else {
            try checkRun(pass, run.items, platform);
            run.clearRetainingCapacity();
        }
    }
    try checkRun(pass, run.items, platform);
}

/// Checks imports with no other statement between them. One edit lays all of them out, so only the
/// first finding has it.
fn checkRun(pass: *Rule.Pass, run: []const Import, platform: Platform) Allocator.Error!void {
    if (run.len == 0) return;
    var is_first = true;
    for (run[0 .. run.len - 1], run[1..]) |previous, import| {
        if (!platform.is_known and import.isFromOtherPackage(previous)) continue;
        const message = try messageFor(pass, previous, import) orelse continue;
        const edit = if (is_first) try laidOut(pass, run, platform) else null;
        is_first = false;
        try pass.report(import.target, message, .{
            .edits = if (edit) |whole_run| &.{whole_run} else &.{},
        });
    }
}

/// What's wrong with where `import` is, right after `previous`, if anything is.
fn messageFor(pass: *Rule.Pass, previous: Import, import: Import) Allocator.Error!?[]const u8 {
    const arena = pass.arena;
    const is_after_blank = isAfterBlank(pass.source, import);
    var message: ?[]const u8 = null;
    if (Import.isBefore({}, import, previous)) {
        message = if (import.group == previous.group) try arena.print(
            "`{s}` goes above `{s}`, as each group of imports is sorted",
            .{ import.key, previous.key },
        ) else try arena.print(
            "`{s}` goes above `{s}`, in the order platform, packages, modules, files",
            .{ import.key, previous.key },
        );
    } else if (import.group.isApartFrom(previous.group) and !is_after_blank) {
        message = try arena.print(
            "`{s}` starts another group of imports, so a blank line goes above it",
            .{import.key},
        );
    } else if (import.group == previous.group and is_after_blank) {
        message = try arena.print(
            "`{s}` is in the same group of imports as `{s}`, so no blank line goes between them",
            .{ import.key, previous.key },
        );
    }
    return message;
}

/// Whether there's a blank line between an import and the one before it, above a comment or not.
fn isAfterBlank(source: *const Source, import: Import) bool {
    if (source.blankLinesBefore(import.region) > 0) return true;
    for (source.commentsBefore(import.region)) |comment| {
        if (source.blankLinesBefore(comment.region) > 0) return true;
    }
    return false;
}

/// The platform's package, as this file calls it.
const Platform = struct {
    shorthand: ?[]const u8,

    /// Whether `shorthand` is all there is to know. Without a header that says, a file's platform
    /// could be any of the packages it imports from.
    is_known: bool,

    fn of(ast: *const Ast, file: Ast.File) Platform {
        switch (ast.store.getHeader(file.header)) {
            inline .app, .package => |project| {
                const entry = project.platform_idx orelse
                    return .{ .shorthand = null, .is_known = true };
                const name = ast.resolve(ast.store.getRecordField(entry).name);
                return .{ .shorthand = name, .is_known = true };
            },
            .platform => return .{ .shorthand = null, .is_known = true },
            .module, .hosted, .type_module, .default_app, .malformed => {},
        }
        for (ast.store.statementSlice(file.statements)) |index| {
            const import = switch (ast.store.getStatement(index)) {
                .import => |import| import,
                else => continue,
            };
            const qualifier = import.target.qualifier_tok orelse continue;
            if (std.mem.eql(u8, ast.resolve(qualifier), "pf")) {
                return .{ .shorthand = "pf", .is_known = true };
            }
        }
        return .{ .shorthand = null, .is_known = false };
    }

    fn isCalled(platform: Platform, package: []const u8) bool {
        return std.mem.eql(u8, package, platform.shorthand orelse return false);
    }
};

const Import = struct {
    statement: Ast.Statement,
    region: base.Region,
    group: Group,

    /// The shorthand of the package it's from, if it isn't this project's.
    package: ?[]const u8,

    /// What's imported: a module's name, with its package and folders, or a file's path.
    key: []const u8,

    /// Where the key is.
    target: base.Region,

    /// In the order the groups come in.
    const Group = enum {
        platform,
        package,
        module,
        file,

        /// Whether a blank line has to go between two groups. Modules and files are both this
        /// project's, so it's up to the project there.
        fn isApartFrom(group: Group, other: Group) bool {
            return group != other and !(group.isProjects() and other.isProjects());
        }

        fn isProjects(group: Group) bool {
            return group == .module or group == .file;
        }
    };

    fn of(pass: *Rule.Pass, statement: Ast.Statement, platform: Platform) Allocator.Error!?Import {
        const source = pass.source;
        const ast = source.ast;
        const region = source.regionOf(statement.to_tokenized_region());
        const target = switch (statement) {
            .import => |import| import.target,
            .file_import => |file| return .{
                .statement = statement,
                .region = region,
                .group = .file,
                .package = null,
                .key = ast.resolve(file.path_tok),
                .target = ast.tokens.resolve(file.path_tok),
            },
            else => return null,
        };
        const package = if (target.qualifier_tok) |qualifier| ast.resolve(qualifier) else null;
        const group: Group = if (package) |shorthand|
            if (platform.isCalled(shorthand)) .platform else .package
        else
            .module;

        // There can be space between a target's tokens, which says nothing.
        var key: std.ArrayList(u8) = .empty;
        const end = target.lastToken() + 1;
        for (target.start_tok..end) |token| {
            try key.appendSlice(pass.arena, ast.resolve(@intCast(token)));
        }
        return .{
            .statement = statement,
            .region = region,
            .group = group,
            .package = package,
            .key = key.items,
            .target = source.regionOf(.{ .start = target.start_tok, .end = end }),
        };
    }

    fn isBefore(_: void, import: Import, other: Import) bool {
        if (import.group != other.group) {
            return @backingInt(import.group) < @backingInt(other.group);
        }
        return std.mem.lessThan(u8, import.key, other.key);
    }

    fn isFromOtherPackage(import: Import, other: Import) bool {
        const package = import.package orelse return false;
        return !std.mem.eql(u8, package, other.package orelse return false);
    }

    /// Adds the names the import gives things in this file to `names`. False if it can't tell them
    /// all, or if one is there already, which makes it matter which import comes first.
    fn addsNewNames(
        import: Import,
        arena: Allocator,
        options: struct { ast: *const Ast, names: *std.StringHashMapUnmanaged(void) },
    ) Allocator.Error!bool {
        const ast = options.ast;
        var tokens: std.ArrayList(Ast.Token.Idx) = .empty;
        switch (import.statement) {
            .file_import => |file| try tokens.append(arena, file.name_tok),
            .import => |module| {
                try tokens.append(arena, module.alias_tok orelse module.target.lastToken());
                for (ast.store.exposedItemSlice(module.exposes)) |item| {
                    switch (ast.store.getExposedItem(item)) {
                        inline .lower_ident, .upper_ident => |exposed| {
                            try tokens.append(arena, exposed.as orelse exposed.ident);
                        },
                        .upper_ident_star, .malformed => return false,
                    }
                }
            },
            else => return false,
        }
        for (tokens.items) |token| {
            const name = std.mem.trimStart(u8, ast.resolve(token), ".");
            if ((try options.names.getOrPut(arena, name)).found_existing) return false;
        }
        return true;
    }
};

/// The edit that puts imports in order, each with the comment after it on its line. Null when that
/// could change more than where they are. A comment on a line of its own could be about one import
/// or all those below it, so imports with one stay.
fn laidOut(
    pass: *Rule.Pass,
    run: []const Import,
    platform: Platform,
) Allocator.Error!?Finding.Edit {
    const source = pass.source;
    const arena = pass.arena;
    var names: std.StringHashMapUnmanaged(void) = .empty;
    var package_import: ?Import = null;
    var are_files_apart = false;
    var end = run[0].region.start.offset;
    for (run, 0..) |import, index| {
        if (!try import.addsNewNames(arena, .{ .ast = source.ast, .names = &names })) return null;
        if (import.package != null) {
            if (package_import) |other| {
                if (!platform.is_known and import.isFromOtherPackage(other)) return null;
            }
            package_import = import;
        }
        if (index > 0) {
            const between = source.text[end..import.region.start.offset];
            if (std.mem.findScalar(u8, between, '\n') == null) return null;
            const previous = run[index - 1].group;
            const is_apart = previous == .module and import.group == .file and
                isAfterBlank(source, import);
            if (is_apart) are_files_apart = true;
        }
        if (index > 0 or source.blankLinesBefore(import.region) == 0) {
            for (source.commentsBefore(import.region)) |comment| {
                if (comment.has_own_line) return null;
            }
        }
        end = endWithComment(source, import.region);
    }
    const rest_of_line = std.mem.sliceTo(source.text[end..], '\n');
    if (std.mem.trim(u8, rest_of_line, &std.ascii.whitespace).len > 0) return null;

    const sorted = try arena.dupe(Import, run);
    std.mem.sort(Import, sorted, {}, Import.isBefore);
    const has_windows_lines = std.mem.find(u8, source.text, "\r\n") != null;
    const line_break = if (has_windows_lines) "\r\n" else "\n";
    var text: std.ArrayList(u8) = .empty;
    for (sorted, 0..) |import, index| {
        if (index > 0) {
            const previous = sorted[index - 1].group;
            try text.appendSlice(arena, line_break);
            const is_apart = import.group.isApartFrom(previous) or
                (are_files_apart and import.group != previous);
            if (is_apart) try text.appendSlice(arena, line_break);
        }
        const start = import.region.start.offset;
        try text.appendSlice(arena, source.text[start..endWithComment(source, import.region)]);
    }
    const start = run[0].region.start.offset;
    return .{ .region = .from_raw_offsets(start, end), .replacement = text.items };
}

/// Where an import ends, with the comment after it on its line if there's one.
fn endWithComment(source: *const Source, region: base.Region) u32 {
    const end = region.end.offset;
    for (source.comments) |comment| {
        const start = comment.region.start.offset;
        if (start < end) continue;
        const between = std.mem.trim(u8, source.text[end..start], " \t");
        return if (between.len == 0) comment.region.end.offset else end;
    }
    return end;
}

test "imports out of order, and groups without one blank line between them, are found" {
    try testing.expectFindings(&rule,
        \\import pf.Overlay
        \\import Item
        \\import Color
        \\
        \\import Kind
        \\import pf.Host
        \\
    ,
        \\2:8: `Item` starts another group of imports, so a blank line goes above it
        \\3:8: `Color` goes above `Item`, as each group of imports is sorted
        \\5:8: `Kind` is in the same group of imports as `Color`, so no blank line goes between them
        \\6:8: `pf.Host` goes above `Kind`, in the order platform, packages, modules, files
        \\
    );
}

test "each group, sorted and with a blank line between, is fine" {
    try testing.expectFindings(&rule,
        \\import pf.Overlay
        \\
        \\import Color
        \\import Item
        \\import "screens/bag.json" as bag_text : Str
        \\import "screens/belt.json" as belt_text : Str
        \\
    , "");
    try testing.expectFindings(&rule,
        \\import pf.Overlay
        \\
        \\import json.Parser # About `Parser`
        \\import json.Parser.ParseErr
        \\
        \\# This project's.
        \\import ../Shared/Codec
        \\import /Public/Api
        \\import Color as Tint exposing [
        \\    to_str,
        \\]
        \\
        \\import "bag.json" as bag_text : Str
        \\
        \\lines =
        \\    \\import Zebra
        \\    \\import Ape
        \\
    , "");
}

test "a module in a lowercase folder is the project's, and a target is sorted without its space" {
    try testing.expectFindings(&rule,
        \\import json.Parser
        \\
        \\import Item
        \\import internal/Color
        \\import Layout /Path
        \\import Layout/Area
        \\
    ,
        \\5:8: `Layout/Path` goes above `internal/Color`, as each group of imports is sorted
        \\6:8: `Layout/Area` goes above `Layout/Path`, as each group of imports is sorted
        \\
    );
}

test "a definition between imports starts over" {
    try testing.expectFindings(&rule,
        \\import Item
        \\
        \\first = 1
        \\import Color
        \\
        \\second = 2
        \\
    , "");
}

test "the platform's imports are the ones from the package a header says is the platform" {
    try testing.expectFindings(&rule,
        \\app [main!] { cli: platform "cli.roc", ansi: "ansi.tar.zst", pf: "path.tar.zst" }
        \\
        \\import ansi.Color
        \\import cli.Stdout
        \\import pf.Path
        \\
        \\main! = |_| {}
        \\
    ,
        \\4:8: `cli.Stdout` goes above `ansi.Color`, in the order platform, packages, modules, files
        \\5:8: `pf.Path` starts another group of imports, so a blank line goes above it
        \\
    );
}

test "packages that could be the platform are fine in any order, with a blank line or not" {
    try testing.expectFindings(&rule,
        \\import cli.Stdout
        \\
        \\import ansi.Color
        \\import json.Parser
        \\
        \\import Color
        \\
    , "");
    try testing.expectFindings(&rule,
        \\import cli.Stdout
        \\import cli.Stdin
        \\
    ,
        \\2:8: `cli.Stdin` goes above `cli.Stdout`, as each group of imports is sorted
        \\
    );
}

test "the edit puts each import in its place, with the comment after it" {
    try testing.expectEdited(&rule,
        \\## What's remembered.
        \\
        \\import pf.Overlay
        \\import Item # The item
        \\import Color exposing [
        \\    # What the cards use
        \\    to_str,
        \\]
        \\
        \\import "bag.json" as bag_text : Str
        \\import json.Parser as Reader
        \\import Kind
        \\import pf.Host
        \\
        \\first = 1
        \\import Zebra
        \\import Ape # Last
        \\
    ,
        \\## What's remembered.
        \\
        \\import pf.Host
        \\import pf.Overlay
        \\
        \\import json.Parser as Reader
        \\
        \\import Color exposing [
        \\    # What the cards use
        \\    to_str,
        \\]
        \\import Item # The item
        \\import Kind
        \\
        \\import "bag.json" as bag_text : Str
        \\
        \\first = 1
        \\import Ape # Last
        \\import Zebra
        \\
    );
}

test "the edit keeps the blank line between modules and files" {
    try testing.expectEdited(&rule,
        \\import Item
        \\import Color
        \\
        \\import "bag.json" as bag_text : Str
        \\
    ,
        \\import Color
        \\import Item
        \\
        \\import "bag.json" as bag_text : Str
        \\
    );
}

test "the edit keeps Windows line breaks" {
    try testing.expectEdited(
        &rule,
        "import Item # Why\r\nimport Color\r\nimport pf.Host",
        "import pf.Host\r\n\r\nimport Color\r\nimport Item # Why",
    );
}

test "imports stay when a comment, a name or a line could depend on where they are" {
    const cases = [_][]const u8{
        "import Item\n# Both of these.\nimport Color\nimport Kind\n",
        "# The item's own.\nimport Item\nimport Color\n",
        "import Item\nimport Color as Item\n",
        "import Item exposing [all]\nimport Color exposing [each as all]\n",
        "import Item\nimport Color exposing [text]\nimport \"text\" as text : Str\n",
        "import Item exposing [Kind.*]\nimport Color\n",
        "import Item import Color\n",
        "import Item # Why\nimport Color first = 1\n",
        "import Item\nimport Color\n\nimport cli.Stdout\nimport ansi.Style\n",
    };
    for (cases) |roc| {
        errdefer std.debug.print("in `{s}`\n", .{roc});
        try testing.expectEdited(&rule, roc, roc);
        try std.testing.expect(try hasFindings(roc));
    }
}

fn hasFindings(roc: []const u8) !bool {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), "Example.roc", roc);
    var findings: std.ArrayList(Finding) = .empty;
    var pass: Rule.Pass = .{
        .arena = arena.allocator(),
        .source = &source,
        .rule = &rule,
        .findings = &findings,
    };
    try check(&pass);
    return findings.items.len > 0;
}
