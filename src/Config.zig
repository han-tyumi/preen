//! A project's config: which rules it turns on and off and what it lets through them, in the
//! `preen.roc` nearest to the working folder. It's read as data, and never run.

const std = @import("std");
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

const config_record = @import("config_record.zig");
const discovery = @import("discovery.zig");
const Rule = @import("Rule.zig");
const rules = @import("rules.zig");
const Source = @import("Source.zig");

const Config = @This();

/// Where the config is, from the working folder. Null when there's none.
path: ?[]const u8 = null,
choices: []const rules.Choice = &.{},
allowances: []const rules.Allowance = &.{},

pub const file_name = "preen.roc";

pub const Found = union(enum) { config: Config, problem: Problem };

pub const Problem = union(enum) {
    unreadable: discovery.Unreadable,

    /// The config has syntax errors.
    broken: *const Source,
    mistaken: Mistaken,

    pub const Mistaken = struct {
        source: *const Source,

        /// Never empty.
        mistakes: []const config_record.Mistake,
    };
};

pub const Options = struct {
    known_rules: []const *const Rule,
    working_folder: std.Io.Dir,

    /// The absolute path of `working_folder`, which says how many folders are above it.
    working_path: []const u8,
};

/// Reads the config in the working folder, or else the one in the nearest folder above. One further
/// up isn't read.
pub fn find(arena: Allocator, io: std.Io, options: Options) Allocator.Error!Found {
    var path: []const u8 = file_name;
    var searched: ?[]const u8 = options.working_path;
    while (searched) |folder| : ({
        searched = std.Io.Dir.path.dirname(folder);
        path = try arena.print("../{s}", .{path});
    }) {
        const text = options.working_folder.readFileAlloc(
            io,
            path,
            arena,
            Source.largest_file,
        ) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileNotFound => continue,
            else => |reason| {
                // In a folder that can't be searched, nothing says that there is one.
                options.working_folder.access(io, path, .{}) catch continue;
                if (!isSpelledSo(io, options.working_folder, path)) continue;
                return .{ .problem = .{
                    .unreadable = .{ .path = path, .kind = .file, .reason = reason },
                } };
            },
        };
        if (!isSpelledSo(io, options.working_folder, path)) continue;
        const source = try arena.create(Source);
        source.* = try .init(arena, path, text);
        return read(arena, source, options.known_rules);
    }
    return .{ .config = .{} };
}

/// Whether the file that `path` opens is named as it ends. Where case makes no difference to a
/// name, it opens `Preen.roc` too, which is a module. A link is known by its own name, so this asks
/// the folder, and not for the file's real path.
fn isSpelledSo(io: std.Io, working_folder: std.Io.Dir, path: []const u8) bool {
    const folder_path = std.Io.Dir.path.dirnamePosix(path) orelse ".";

    // A folder that can't be listed doesn't say otherwise, and the file is there.
    const folder = working_folder.openDir(io, folder_path, .{ .iterate = true }) catch return true;
    defer folder.close(io);
    var entries = folder.iterate();
    while (entries.next(io) catch return true) |entry| {
        if (std.mem.eql(u8, entry.name, file_name)) return true;
    }
    return false;
}

fn read(
    arena: Allocator,
    source: *const Source,
    known_rules: []const *const Rule,
) Allocator.Error!Found {
    if (source.hasSyntaxErrors()) return .{ .problem = .{ .broken = source } };
    const contents = try config_record.read(arena, source, known_rules);
    if (contents.mistakes.len > 0) return .{ .problem = .{
        .mistaken = .{ .source = source, .mistakes = contents.mistakes },
    } };
    return .{ .config = .{
        .path = source.path,
        .choices = contents.choices,
        .allowances = contents.allowances,
    } };
}

const File = struct { path: []const u8, text: []const u8 };

/// Looks for the config from the folder `working` in a temporary folder that has `files`, which is
/// taken to be `depth` folders from the root.
fn findFrom(
    arena: Allocator,
    working: []const u8,
    given: struct { files: []const File, depth: usize = 3 },
) !Found {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    for (given.files) |file| {
        const folder = std.Io.Dir.path.dirnamePosix(file.path) orelse ".";
        try temporary.dir.createDirPath(io, folder);
        try temporary.dir.writeFile(io, .{ .sub_path = file.path, .data = file.text });
    }
    const working_folder = try temporary.dir.createDirPathOpen(io, working, .{});
    defer working_folder.close(io);

    const root = if (builtin.os.tag == .windows) "C:\\" else "/";
    const above = [_][]const u8{ "a", "b", "c", "d" };
    const path = try std.Io.Dir.path.join(arena, above[0..given.depth]);
    return find(arena, io, .{
        .known_rules = &rules.all,
        .working_folder = working_folder,
        .working_path = try std.mem.concat(arena, u8, &.{ root, path }),
    });
}

const turns_off = "preen = { off: [\"void-module\"] }\n";
const turns_on = "preen = { on: [\"import-order\"] }\n";

fn expectConfig(
    working: []const u8,
    files: []const File,
    expected: struct { path: []const u8, rule: []const u8, is_on: bool },
) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try findFrom(arena.allocator(), working, .{ .files = files });
    try std.testing.expectEqualStrings(expected.path, found.config.path.?);
    try std.testing.expectEqual(1, found.config.choices.len);
    const choice = found.config.choices[0];
    try std.testing.expectEqualStrings(expected.rule, choice.rule.name);
    try std.testing.expectEqual(expected.is_on, choice.is_on);
}

test "the config in the working folder is read, and not one above it" {
    try expectConfig("shop", &.{
        .{ .path = "preen.roc", .text = turns_off },
        .{ .path = "shop/preen.roc", .text = turns_on },
    }, .{ .path = "preen.roc", .rule = "import-order", .is_on = true });
}

test "without one in the working folder, the nearest above is read, and not one further up" {
    try expectConfig("shop/till/drawer", &.{
        .{ .path = "preen.roc", .text = turns_on },
        .{ .path = "shop/preen.roc", .text = turns_off },
    }, .{ .path = "../../preen.roc", .rule = "void-module", .is_on = false });
}

test "a module named Preen isn't the config, and the search goes on above it" {
    // Where case tells names apart, nothing is found at the module's name in the first place.
    try expectConfig("shop", &.{
        .{ .path = "preen.roc", .text = turns_off },
        .{ .path = "shop/Preen.roc", .text = turns_on },
    }, .{ .path = "../preen.roc", .rule = "void-module", .is_on = false });
    try expectConfig("shop", &.{
        .{ .path = "preen.roc", .text = turns_off },
        .{ .path = "shop/Preen.roc/Other.roc", .text = "" },
    }, .{ .path = "../preen.roc", .rule = "void-module", .is_on = false });
}

test "a config can be a link to a file with another name" {
    // Making one on Windows takes a permission that few users have.
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "shared.roc", .data = turns_on });
    try temporary.dir.symLink(io, "shared.roc", "preen.roc", .{});
    const found = try find(arena.allocator(), io, .{
        .known_rules = &rules.all,
        .working_folder = temporary.dir,
        .working_path = "/",
    });
    try std.testing.expectEqualStrings("preen.roc", found.config.path.?);
}

test "the search takes in the root, and ends there" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const files = [_]File{.{ .path = "preen.roc", .text = turns_on }};
    const at_root = try findFrom(arena.allocator(), "shop/till", .{ .files = &files, .depth = 2 });
    try std.testing.expectEqualStrings("../../preen.roc", at_root.config.path.?);
    const nothing = try findFrom(arena.allocator(), "shop/till", .{ .files = &files, .depth = 1 });
    try std.testing.expectEqualDeep(Config{}, nothing.config);
}

test "a config that's there but can't be read is a problem, and ends the search" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try findFrom(arena.allocator(), "shop", .{ .files = &.{
        .{ .path = "preen.roc", .text = turns_on },
        .{ .path = "shop/preen.roc/Other.roc", .text = "" },
    } });
    try std.testing.expectEqualDeep(discovery.Unreadable{
        .path = "preen.roc",
        .kind = .file,
        .reason = error.IsDir,
    }, found.problem.unreadable);
}

test "a folder above that can't be searched is passed over" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const shop = try temporary.dir.createDirPathOpen(io, "locked/shop", .{});
    defer shop.close(io);
    const locked = try temporary.dir.openDir(io, "locked", .{});
    defer locked.close(io);
    try temporary.dir.writeFile(io, .{ .sub_path = "locked/preen.roc", .data = turns_on });
    try locked.setPermissions(io, .fromMode(0));
    defer locked.setPermissions(io, .fromMode(0o700)) catch |err| @panic(@errorName(err));

    // The superuser searches every folder.
    if (shop.access(io, "../preen.roc", .{})) |_| return error.SkipZigTest else |_| {}
    const found = try find(arena.allocator(), io, .{
        .known_rules = &rules.all,
        .working_folder = shop,
        .working_path = "/locked/shop",
    });
    try std.testing.expectEqualDeep(Config{}, found.config);
}

test "a config with syntax errors or mistakes is a problem" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const broken = try findFrom(arena.allocator(), ".", .{
        .files = &.{.{ .path = "preen.roc", .text = "preen = = {}\n" }},
    });
    try std.testing.expectEqualStrings("preen.roc", broken.problem.broken.path);
    const mistaken = try findFrom(arena.allocator(), ".", .{
        .files = &.{.{ .path = "preen.roc", .text = "preen = []\n" }},
    });
    try std.testing.expectEqual(1, mistaken.problem.mistaken.mistakes.len);
}
