//! Writes files so that nothing can leave half of one.

const std = @import("std");
const builtin = @import("builtin");

pub const Replacement = struct { path: []const u8, text: []const u8 };

pub const ReplaceError = std.Io.Dir.RealPathFileError || std.Io.File.OpenError ||
    std.Io.File.StatError || std.Io.File.SetPermissionsError ||
    std.Io.Dir.CreateFileAtomicError || std.Io.File.Writer.Error ||
    std.Io.File.SyncError || std.Io.File.Atomic.ReplaceError;

/// Gives a file in `folder` new text. Another file is written in full and takes its place, with
/// the same permissions. Where `path` is a link, it's the file it leads to that's replaced.
pub fn replace(
    io: std.Io,
    folder: std.Io.Dir,
    replacement: Replacement,
) ReplaceError!void {
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_length = try folder.realPathFile(io, replacement.path, &path_buffer);
    const path = path_buffer[0..path_length];

    // Taking the place of a file that's read-only would work, so this asks to write to it first.
    const permissions = permissions: {
        const current = try folder.openFile(io, path, .{ .mode = .read_write });
        defer current.close(io);
        break :permissions (try current.stat(io)).permissions;
    };

    var new = try folder.createFileAtomic(io, path, .{
        .permissions = permissions,
        .replace = true,
    });
    defer new.deinit(io);

    // The user's `umask` takes permissions away from a new file. Windows has none.
    if (builtin.os.tag != .windows) try new.file.setPermissions(io, permissions);
    try new.file.writeStreamingAll(io, replacement.text);
    try new.file.sync(io);
    try new.replace(io);
}

fn expectOnlyFile(folder: std.Io.Dir, name: []const u8, text: []const u8) !void {
    const io = std.testing.io;
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings(text, try folder.readFile(io, name, &buffer));
    var iterator = folder.iterate();
    var entry_count: usize = 0;
    while (try iterator.next(io)) |_| entry_count += 1;
    try std.testing.expectEqual(1, entry_count);
}

test "a file gets new text, and nothing else is left in its folder" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{ .iterate = true });
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "a.roc", .data = "a longer text" });
    try replace(io, temporary.dir, .{ .path = "a.roc", .text = "new" });
    try expectOnlyFile(temporary.dir, "a.roc", "new");
}

test "the old file isn't written to, so stopping partway leaves it whole" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "a.roc", .data = "old" });
    const old_file = try temporary.dir.openFile(io, "a.roc", .{});
    defer old_file.close(io);
    try replace(io, temporary.dir, .{ .path = "a.roc", .text = "new" });
    var buffer: [64]u8 = undefined;
    const length = try old_file.readPositionalAll(io, &buffer, 0);
    try std.testing.expectEqualStrings("old", buffer[0..length]);
}

test "a file keeps its permissions, and one that's reached by a link stays linked" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "a.roc", .data = "old" });
    try temporary.dir.symLink(io, "a.roc", "link.roc", .{});
    const everyones: std.Io.File.Permissions = .fromMode(0o666);
    {
        const file = try temporary.dir.openFile(io, "a.roc", .{ .mode = .read_write });
        defer file.close(io);
        try file.setPermissions(io, everyones);
    }

    try replace(io, temporary.dir, .{ .path = "link.roc", .text = "new" });
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("new", try temporary.dir.readFile(io, "a.roc", &buffer));
    const file = try temporary.dir.openFile(io, "a.roc", .{});
    defer file.close(io);
    const mode = (try file.stat(io)).permissions.toMode();
    try std.testing.expectEqual(everyones.toMode(), mode & 0o777);
}

/// `File.setPermissions` with `Permissions.setReadOnly`, which doesn't compile for Windows in Zig
/// 0.17.1, where `File.stat` doesn't give a file's permissions either.
fn setReadOnly(io: std.Io, file: std.Io.File, is_read_only: bool) !void {
    if (builtin.os.tag != .windows) {
        const permissions = (try file.stat(io)).permissions;
        return file.setPermissions(io, permissions.setReadOnly(is_read_only));
    }
    const attributes: std.os.windows.FILE.ATTRIBUTE = .{
        .READONLY = is_read_only,
        .NORMAL = !is_read_only,
    };
    try file.setPermissions(io, @fromBackingInt(@bitCast(attributes)));
}

test "a read-only file keeps its text" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{ .iterate = true });
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "a.roc", .data = "old" });
    const file = try temporary.dir.openFile(io, "a.roc", .{ .mode = .read_write });
    defer file.close(io);
    try setReadOnly(io, file, true);
    defer setReadOnly(io, file, false) catch |err| @panic(@errorName(err));

    if (replace(io, temporary.dir, .{ .path = "a.roc", .text = "new" })) {
        // The superuser writes to every file.
        return error.SkipZigTest;
    } else |err| try std.testing.expectEqual(error.AccessDenied, err);
    try expectOnlyFile(temporary.dir, "a.roc", "old");
}
