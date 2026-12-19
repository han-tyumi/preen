//! Finds the files to check: the ones that were named, and the `.roc` files in folders that were,
//! as `roc fmt` finds them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

pub const Found = struct {
    /// Each file once, in the order their paths were given, and by name within a folder.
    files: []const []const u8,

    /// Folders that couldn't be searched.
    unreadable: []const Unreadable,
};

/// A file or folder that couldn't be read, and why.
pub const Unreadable = struct {
    path: []const u8,
    kind: enum { file, folder },
    reason: anyerror,
};

pub const Options = struct {
    working_folder: std.Io.Dir,

    /// The absolute path of `working_folder`.
    working_path: []const u8,

    /// The config, which isn't the project's code. Null when there's none.
    config_path: ?[]const u8 = null,
};

/// The files `paths` stand for. Every folder in a folder is searched, hidden ones too, but not
/// through links. A path that isn't a folder is taken to be a file, whatever it's called, so that
/// reading it says what's wrong with it.
pub fn find(
    arena: Allocator,
    io: std.Io,
    paths: []const []const u8,
    options: Options,
) Allocator.Error!Found {
    var search: Search = .{ .arena = arena, .io = io };
    for (paths) |written| {
        const path = try tidyPath(arena, written, options.working_path);
        if (options.working_folder.openDir(io, path, .{ .iterate = true })) |folder| {
            defer folder.close(io);
            try search.addFolder(path, folder);
        } else |err| switch (err) {
            error.AccessDenied, error.PermissionDenied => |reason| {
                try search.addUnreadable(path, reason);
            },

            // Whatever else is wrong with the path, reading it as a file says so.
            else => try search.files.put(arena, path, {}),
        }
    }
    if (options.config_path) |path| _ = search.files.orderedRemove(path);
    return .{ .files = search.files.keys(), .unreadable = search.unreadable.items };
}

/// A path as preen shows it, however it was written: relative to the working folder, as `roc`
/// shows it, and with `/` between folders on every system, so that output is the same on all of
/// them. Windows opens such a path too.
pub fn tidyPath(
    arena: Allocator,
    path: []const u8,
    working_path: []const u8,
) Allocator.Error![]const u8 {
    const relative = try std.Io.Dir.path.relativeAlloc(
        arena,
        working_path,
        null,
        working_path,
        path,
    );
    return if (relative.len > 0) withForwardSlashes(relative) else ".";
}

const Search = struct {
    arena: Allocator,
    io: std.Io,
    files: std.array_hash_map.String(void) = .empty,
    unreadable: std.ArrayList(Unreadable) = .empty,

    const Entry = struct {
        name: []const u8,
        is_folder: bool,

        fn isBefore(_: void, first: Entry, second: Entry) bool {
            return std.mem.lessThan(u8, first.name, second.name);
        }
    };

    /// Adds the Roc files in a folder, and in the folders in it, by name.
    fn addFolder(search: *Search, path: []const u8, folder: std.Io.Dir) Allocator.Error!void {
        const arena = search.arena;
        var entries: std.ArrayList(Entry) = .empty;
        var iterator = folder.iterate();
        while (iterator.next(search.io)) |next| {
            const entry = next orelse break;
            const is_folder = entry.kind == .directory;
            if (!is_folder and !(entry.kind == .file and isRocFile(entry.name))) continue;
            try entries.append(arena, .{
                .name = try arena.dupe(u8, entry.name),
                .is_folder = is_folder,
            });
        } else |reason| try search.addUnreadable(path, reason);

        std.mem.sort(Entry, entries.items, {}, Entry.isBefore);
        for (entries.items) |entry| {
            const entry_path = if (std.mem.eql(u8, path, "."))
                entry.name
            else
                withForwardSlashes(try std.Io.Dir.path.join(arena, &.{ path, entry.name }));
            if (!entry.is_folder) {
                try search.files.put(arena, entry_path, {});
            } else if (folder.openDir(search.io, entry.name, .{ .iterate = true })) |inner| {
                defer inner.close(search.io);
                try search.addFolder(entry_path, inner);
            } else |reason| {
                try search.addUnreadable(entry_path, reason);
            }
        }
    }

    fn addUnreadable(search: *Search, path: []const u8, reason: anyerror) Allocator.Error!void {
        try search.unreadable.append(
            search.arena,
            .{ .path = path, .kind = .folder, .reason = reason },
        );
    }
};

fn isRocFile(name: []const u8) bool {
    return std.mem.eql(u8, std.Io.Dir.path.extension(name), ".roc");
}

/// On other systems a backslash can be part of a file's name.
fn withForwardSlashes(path: []u8) []const u8 {
    if (builtin.os.tag == .windows) std.mem.replaceScalar(u8, path, '\\', '/');
    return path;
}

fn expectFiles(
    paths: []const []const u8,
    present: []const []const u8,
    expected: []const []const u8,
) !void {
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    for (present) |path| {
        if (std.Io.Dir.path.dirname(path)) |folder| try temporary.dir.createDirPath(io, folder);
        try temporary.dir.writeFile(io, .{ .sub_path = path, .data = "" });
    }

    const found = try find(arena.allocator(), io, paths, .{
        .working_folder = temporary.dir,
        .working_path = try temporary.dir.realPathFileAlloc(io, ".", arena.allocator()),
    });
    try std.testing.expectEqual(0, found.unreadable.len);
    try std.testing.expectEqual(expected.len, found.files.len);
    for (expected, found.files) |path, file| try std.testing.expectEqualStrings(path, file);
}

test "a folder stands for the Roc files anywhere in it, by name" {
    try expectFiles(
        &.{"src"},
        &.{
            "src/b.roc",
            "src/a/z.roc",
            "src/a.roc",
            "src/.hidden/c.roc",
            "src/notes.txt",
            "src/a.roc.bak",
            "src/.roc",
            "src/Z.roc",
            "other.roc",
        },
        &.{
            "src/.hidden/c.roc",
            "src/Z.roc",
            "src/a/z.roc",
            "src/a.roc",
            "src/b.roc",
        },
    );
    try expectFiles(&.{"."}, &.{ "b.roc", "a/z.roc" }, &.{ "a/z.roc", "b.roc" });
}

test "paths keep their order, and a file that's named twice is found once" {
    try expectFiles(
        &.{ "b.roc", "src", "./src/../b.roc", "src/a.roc" },
        &.{ "b.roc", "src/a.roc" },
        &.{ "b.roc", "src/a.roc" },
    );
}

test "a path that's named is a file to read, whatever it's called and even if it's missing" {
    try expectFiles(&.{ "missing.roc", "notes.txt" }, &.{"notes.txt"}, &.{
        "missing.roc",
        "notes.txt",
    });
}

test "a path is shown relative to the working folder" {
    var arena_allocator: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_allocator.deinit();
    const arena = arena_allocator.allocator();

    const is_windows = builtin.os.tag == .windows;
    const work = if (is_windows) "C:\\work" else "/work";
    const inside = if (is_windows) "C:\\work\\src\\a.roc" else "/work/src/a.roc";
    const written = if (is_windows) ".\\src\\a.roc" else "./src//a.roc";
    try std.testing.expectEqualStrings("src/a.roc", try tidyPath(arena, inside, work));
    try std.testing.expectEqualStrings("src/a.roc", try tidyPath(arena, written, work));
    try std.testing.expectEqualStrings("../a.roc", try tidyPath(arena, "../a.roc", work));
    try std.testing.expectEqualStrings(".", try tidyPath(arena, "src/..", work));
}

test "links in a folder aren't followed" {
    // Making one on Windows takes a permission that few users have.
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDirPath(io, "src");
    try temporary.dir.writeFile(io, .{ .sub_path = "src/a.roc", .data = "" });
    try temporary.dir.symLink(io, ".", "src/loop", .{ .is_directory = true });
    try temporary.dir.symLink(io, "a.roc", "src/b.roc", .{});

    const found = try find(arena.allocator(), io, &.{"src"}, .{
        .working_folder = temporary.dir,
        .working_path = "/work",
    });
    try std.testing.expectEqual(0, found.unreadable.len);
    try std.testing.expectEqual(1, found.files.len);
    try std.testing.expectEqualStrings("src/a.roc", found.files[0]);
}

test "a folder that can't be read is named, and the rest of its parent is still searched" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDirPath(io, "src");
    try temporary.dir.createDir(io, "src/locked", .fromMode(0));
    defer temporary.dir.deleteDir(io, "src/locked") catch |err| @panic(@errorName(err));
    try temporary.dir.writeFile(io, .{ .sub_path = "src/z.roc", .data = "" });

    const found = try find(arena.allocator(), io, &.{ "src", "src/locked" }, .{
        .working_folder = temporary.dir,
        .working_path = "/work",
    });

    // The superuser reads every folder.
    if (found.unreadable.len == 0) return error.SkipZigTest;
    try std.testing.expectEqual(2, found.unreadable.len);
    for (found.unreadable) |unreadable| {
        try std.testing.expectEqualStrings("src/locked", unreadable.path);
    }
    try std.testing.expectEqual(1, found.files.len);
    try std.testing.expectEqualStrings("src/z.roc", found.files[0]);
}
