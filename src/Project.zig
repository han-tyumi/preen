//! The other modules of the project a file is in, each read when a rule first asks for it.

const std = @import("std");
const Allocator = std.mem.Allocator;

const parse = @import("parse");
const Ast = parse.AST;

const Source = @import("Source.zig");

const Project = @This();

/// Holds every module that's read, so one must last as long as the project.
arena: Allocator,
files: Files,

/// By path, with null for a file that a rule can't read.
modules: std.array_hash_map.String(?*const Source) = .empty,

/// Where the paths of files lead.
pub const Files = union(enum) {
    folder: Folder,

    /// Every file there is, for tests.
    given: []const File,

    pub const Folder = struct { io: std.Io, working_folder: std.Io.Dir };
    pub const File = struct { path: []const u8, text: []const u8 };

    /// Null when the file can't be read, whatever the reason.
    fn read(files: Files, arena: Allocator, path: []const u8) Allocator.Error!?[]const u8 {
        switch (files) {
            .folder => |folder| return folder.working_folder.readFileAlloc(
                folder.io,
                path,
                arena,
                Source.largest_file,
            ) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,

                // Only files that are checked have their errors shown.
                else => return null,
            },
            .given => |given| {
                for (given) |file| {
                    if (std.mem.eql(u8, file.path, path)) return file.text;
                }
                return null;
            },
        }
    }

    fn has(files: Files, path: []const u8) bool {
        switch (files) {
            .folder => |folder| {
                // A file that can't be reached is no use to a rule.
                folder.working_folder.access(folder.io, path, .{}) catch return false;
                return true;
            },
            .given => |given| {
                for (given) |file| {
                    if (std.mem.eql(u8, file.path, path)) return true;
                }
                return false;
            },
        }
    }
};

/// The module that an import in `importer` names. Null when it's in a package or the platform, and
/// when its file can't be found or read, or has syntax errors.
pub fn module(
    project: *Project,
    importer: *const Source,
    target: Ast.ImportTarget,
) Allocator.Error!?*const Source {
    const path = try project.pathOf(importer, target) orelse return null;
    if (project.modules.get(path)) |read_before| return read_before;
    const read = try project.readModule(path);
    try project.modules.put(project.arena, path, read);
    return read;
}

/// Where Roc looks for a module: from the importer's folder, or for `/` the package's.
fn pathOf(
    project: *Project,
    importer: *const Source,
    target: Ast.ImportTarget,
) Allocator.Error!?[]const u8 {
    if (target.origin == .package) return null;
    const arena = project.arena;
    var parts: std.ArrayList([]const u8) = .empty;
    try parts.append(arena, switch (target.base) {
        .importer, .parent => std.Io.Dir.path.dirnamePosix(importer.path) orelse ".",
        .package_root => try project.packageFolder(importer.path) orelse return null,
    });
    try parts.appendNTimes(arena, "..", target.parent_count);
    for (target.path_start_tok..target.module_name_tok + 1) |token| {
        switch (importer.ast.tokens.tokenTag(@intCast(token))) {
            .UpperIdent, .LowerIdent => {
                try parts.append(arena, importer.ast.resolve(@intCast(token)));
            },
            else => {},
        }
    }
    const path = try std.Io.Dir.path.resolveAllocPosix(arena, parts.items);
    const with_extension = try arena.print("{s}.roc", .{path});
    return with_extension;
}

/// The folder of the nearest `main.roc`, from the file's own folder up to the working folder.
fn packageFolder(project: *Project, path: []const u8) Allocator.Error!?[]const u8 {
    var inner = path;
    while (std.Io.Dir.path.dirnamePosix(inner)) |folder| : (inner = folder) {
        const main = try std.Io.Dir.path.resolveAllocPosix(project.arena, &.{ folder, "main.roc" });
        if (project.files.has(main)) return folder;
    }
    const is_outside = std.Io.Dir.path.isAbsolute(path) or std.mem.startsWith(u8, path, "../");
    return if (!is_outside and project.files.has("main.roc")) "." else null;
}

fn readModule(project: *Project, path: []const u8) Allocator.Error!?*const Source {
    const text = try project.files.read(project.arena, path) orelse return null;
    const source = try project.arena.create(Source);
    source.* = try .init(project.arena, path, text);
    return if (source.hasSyntaxErrors()) null else source;
}

/// Fails unless the import that `text` starts with, in the file at `path`, reads `expected`.
fn expectModule(path: []const u8, text: []const u8, expected: ?[]const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const importer: Source = try .init(arena.allocator(), path, text);
    try std.testing.expect(!importer.hasSyntaxErrors());
    var project: Project = .{ .arena = arena.allocator(), .files = .{ .given = &given_files } };

    var statements = importer.tree.every(.statement);
    const found = try project.module(&importer, statements.next().?.value.import.target);
    try std.testing.expectEqualDeep(expected, if (found) |source| source.path else null);
}

const given_files = given_files: {
    const paths = [_][]const u8{
        "main.roc",
        "Slot.roc",
        "Json.roc",
        "json.roc",
        "shop/Slot.roc",
        "shop/stock/Slot.roc",
        "shop/tea/Slot.roc",
        "tools/main.roc",
        "tools/Slot.roc",
        "../Slot.roc",
        "../other/Slot.roc",
    };
    var files: [paths.len + 1]Files.File = undefined;
    for (paths, files[0..paths.len]) |path, *file| {
        file.* = .{ .path = path, .text = "Slot := [Shelf]\n" };
    }
    files[paths.len] = .{ .path = "shop/Broken.roc", .text = "Broken := [\n" };
    break :given_files files;
};

test "a module is looked for from the folder of the file that imports it" {
    try expectModule("Example.roc", "import Slot\n", "Slot.roc");
    try expectModule("shop/Example.roc", "import Slot\n", "shop/Slot.roc");
    try expectModule("shop/Example.roc", "import ./Slot as Place\n", "shop/Slot.roc");
    try expectModule("shop/Example.roc", "import stock/Slot\n", "shop/stock/Slot.roc");
    try expectModule("Example.roc", "import shop/tea/Slot.Kind\n", "shop/tea/Slot.roc");
    try expectModule("shop/stock/Example.roc", "import ../Slot\n", "shop/Slot.roc");
    try expectModule("shop/stock/Example.roc", "import ../../Slot\n", "Slot.roc");
    try expectModule("../other/Example.roc", "import Slot\n", "../other/Slot.roc");
    try expectModule("../other/Example.roc", "import ../Slot\n", "../Slot.roc");
}

test "a path that starts with `/` is looked for from the folder of the nearest `main.roc`" {
    try expectModule("shop/stock/Example.roc", "import /Slot\n", "Slot.roc");
    try expectModule("shop/Example.roc", "import /shop/stock/Slot\n", "shop/stock/Slot.roc");
    try expectModule("tools/Example.roc", "import /Slot\n", "tools/Slot.roc");
    try expectModule("../other/Example.roc", "import /Slot\n", null);
}

test "a module of a package, one that's missing and one with syntax errors aren't read" {
    try expectModule("Example.roc", "import json.Json\n", null);
    try expectModule("shop/Example.roc", "import Json\n", null);
    try expectModule("shop/Example.roc", "import Broken\n", null);
}

test "a module is read once" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const importer: Source = try .init(arena.allocator(), "Example.roc", "import Slot\n");
    var project: Project = .{ .arena = arena.allocator(), .files = .{ .given = &given_files } };
    var statements = importer.tree.every(.statement);
    const target = statements.next().?.value.import.target;
    const first = try project.module(&importer, target);
    try std.testing.expect(first != null);
    try std.testing.expectEqual(first, try project.module(&importer, target));
}

test "files are read from the working folder, and one that isn't there is null" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(std.testing.io, "shop", .default_dir);
    const path = "shop/Slot.roc";
    try temporary.dir.writeFile(std.testing.io, .{ .sub_path = path, .data = "Slot := [Shelf]\n" });

    const files: Files = .{ .folder = .{
        .io = std.testing.io,
        .working_folder = temporary.dir,
    } };
    const text = try files.read(arena.allocator(), path);
    try std.testing.expectEqualStrings("Slot := [Shelf]\n", text orelse return error.NotRead);
    try std.testing.expect(files.has(path));
    try std.testing.expectEqual(null, try files.read(arena.allocator(), "Slot.roc"));
    try std.testing.expectEqual(null, try files.read(arena.allocator(), "shop"));
    try std.testing.expect(!files.has("Slot.roc"));
}
