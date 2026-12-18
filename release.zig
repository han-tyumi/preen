//! Packs preen for each system as Roc packs its own releases: an archive for each, which holds one
//! folder with the program, its license and its notices. Their checksums go beside them.
//!
//! The same files always make the same archives, so anyone can build a release again and compare.
//!
//! Takes the folder to write in, the version, the license and the notices, and then the name of
//! each system with the path of its preen.

const std = @import("std");
const flate = std.compress.flate;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Allocator = std.mem.Allocator;

/// When every file says it was last changed: the start of 1980, the earliest that a zip can say.
const packed_at = struct {
    const seconds = 315532800;
    const zip_date = 1 << 5 | 1;
    const zip_time = 0;
};

const largest_file = 1 << 30;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    const working_folder: std.Io.Dir = .cwd();
    const output = try working_folder.openDir(init.io, arguments[1], .{});
    defer output.close(init.io);
    const version = arguments[2];
    const license = try readFile(arena, init.io, arguments[3]);
    const notices = try readFile(arena, init.io, arguments[4]);

    var checksums: std.Io.Writer.Allocating = .init(arena);
    var systems = std.mem.window([:0]const u8, arguments[5..], 2, 2);
    while (systems.next()) |system| {
        const program_path = system[1];
        const is_windows = isForWindows(program_path);
        const folder = try arena.print("preen-{s}-{s}", .{ system[0], version });
        const files = [_]File{
            .{ .name = "LICENSE", .contents = license },
            .{ .name = "legal_details", .contents = notices },
            .{
                .name = programName(program_path),
                .contents = try readFile(arena, init.io, program_path),
                .is_program = true,
            },
        };

        const extension = if (is_windows) ".zip" else ".tar.gz";
        const name = try std.mem.concat(arena, u8, &.{ folder, extension });
        const archive = if (is_windows)
            try zip(arena, folder, &files)
        else
            try tarGz(arena, folder, &files);
        try output.writeFile(init.io, .{ .sub_path = name, .data = archive });
        try writeChecksum(&checksums.writer, name, archive);
    }
    try output.writeFile(init.io, .{ .sub_path = "sha256sums.txt", .data = checksums.written() });
}

const File = struct {
    name: []const u8,
    contents: []const u8,
    is_program: bool = false,
};

/// What a program is called in its archive.
fn programName(program_path: []const u8) []const u8 {
    return if (isForWindows(program_path)) "preen.exe" else "preen";
}

/// Whether a program is the one for Windows, going by the path it was built at.
fn isForWindows(program_path: []const u8) bool {
    return std.mem.endsWith(u8, program_path, ".exe");
}

fn readFile(arena: Allocator, io: std.Io, path: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(largest_file));
}

/// Writes a line that `sha256sum --check` reads.
fn writeChecksum(writer: *std.Io.Writer, name: []const u8, archive: []const u8) !void {
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(archive, &digest, .{});
    try writer.print("{x}  {s}\n", .{ &digest, name });
}

fn tarGz(arena: Allocator, folder: []const u8, files: []const File) ![]const u8 {
    var unpacked: std.Io.Writer.Allocating = .init(arena);
    var tar: std.tar.Writer = .{ .underlying_writer = &unpacked.writer };
    try tar.writeDir(folder, .{ .mode = 0o755, .mtime = packed_at.seconds });
    tar.prefix = folder;
    for (files) |file| try tar.writeFileBytes(file.name, file.contents, .{
        .mode = if (file.is_program) 0o755 else 0o644,
        .mtime = packed_at.seconds,
    });

    // GNU tar warns about an archive without the blocks this ends it with.
    try tar.finishPedantically();
    return compress(arena, unpacked.written(), .gzip);
}

fn zip(arena: Allocator, folder: []const u8, files: []const File) ![]const u8 {
    var archive: std.Io.Writer.Allocating = .init(arena);
    const writer = &archive.writer;
    var directory: std.Io.Writer.Allocating = .init(arena);

    for (files) |file| {
        const path = try arena.print("{s}/{s}", .{ folder, file.name });
        const compressed = try compress(arena, file.contents, .raw);
        const offset = archive.written().len;
        const header: std.zip.LocalFileHeader = .{
            .signature = std.zip.local_file_header_sig,
            .version_needed_to_extract = zip_version,
            .flags = .{ .encrypted = false, ._ = 0 },
            .compression_method = .deflate,
            .last_modification_time = packed_at.zip_time,
            .last_modification_date = packed_at.zip_date,
            .crc32 = std.hash.Crc32.hash(file.contents),
            .compressed_size = @intCast(compressed.len),
            .uncompressed_size = @intCast(file.contents.len),
            .filename_len = @intCast(path.len),
            .extra_len = 0,
        };
        try writer.writeStruct(header, .little);
        try writer.writeAll(path);
        try writer.writeAll(compressed);

        try directory.writer.writeStruct(std.zip.CentralDirectoryFileHeader{
            .signature = std.zip.central_file_header_sig,
            .version_made_by = zip_version,
            .version_needed_to_extract = header.version_needed_to_extract,
            .flags = header.flags,
            .compression_method = header.compression_method,
            .last_modification_time = header.last_modification_time,
            .last_modification_date = header.last_modification_date,
            .crc32 = header.crc32,
            .compressed_size = header.compressed_size,
            .uncompressed_size = header.uncompressed_size,
            .filename_len = header.filename_len,
            .extra_len = 0,
            .comment_len = 0,
            .disk_number = 0,
            .internal_file_attributes = 0,
            .external_file_attributes = 0,
            .local_file_header_offset = @intCast(offset),
        }, .little);
        try directory.writer.writeAll(path);
    }

    const directory_offset = archive.written().len;
    try writer.writeAll(directory.written());
    try writer.writeStruct(std.zip.EndRecord{
        .signature = std.zip.end_record_sig,
        .disk_number = 0,
        .central_directory_disk_number = 0,
        .record_count_disk = @intCast(files.len),
        .record_count_total = @intCast(files.len),
        .central_directory_size = @intCast(directory.written().len),
        .central_directory_offset = @intCast(directory_offset),
        .comment_len = 0,
    }, .little);
    return archive.written();
}

/// Version 2.0 of the format, the first with compression and folders.
const zip_version = 20;

fn compress(arena: Allocator, contents: []const u8, container: flate.Container) ![]const u8 {
    var compressed: std.Io.Writer.Allocating = try .initCapacity(arena, flate.max_window_len);
    const window = try arena.alloc(u8, flate.max_window_len);
    var compressor: flate.Compress = try .init(&compressed.writer, window, container, .best);
    try compressor.writer.writeAll(contents);
    try compressor.finish();
    return compressed.written();
}

const example_files = [_]File{
    .{ .name = "LICENSE", .contents = "Do as you like.\n" },

    // Longer than what the compressor looks back over.
    .{ .name = "preen", .contents = &@as([100_000]u8, @splat('p')), .is_program = true },
};

test "the program keeps .exe in its name for Windows, and has none elsewhere" {
    try std.testing.expectEqualStrings("preen.exe", programName("out/windows/preen.exe"));
    try std.testing.expectEqualStrings("preen", programName("out/linux.exe/preen"));
}

test "a tar.gz holds one folder with the files, and only the program can be run" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const archive = try tarGz(arena.allocator(), "preen-os", &example_files);
    var compressed: std.Io.Reader = .fixed(archive);
    var window: [flate.max_window_len]u8 = undefined;
    var decompressor: flate.Decompress = .init(&compressed, .gzip, &window);
    const tar = try decompressor.reader.allocRemaining(arena.allocator(), .unlimited);

    var reader: std.Io.Reader = .fixed(tar);
    var path_buffers: [2][std.fs.max_path_bytes]u8 = undefined;
    var entries: std.tar.Iterator = .init(&reader, .{
        .file_name_buffer = &path_buffers[0],
        .link_name_buffer = &path_buffers[1],
    });
    const folder = (try entries.next()).?;
    try std.testing.expectEqualStrings("preen-os", folder.name);
    try std.testing.expectEqual(.directory, folder.kind);
    for (
        example_files,
        [_][]const u8{ "preen-os/LICENSE", "preen-os/preen" },
        [_]u32{ 0o644, 0o755 },
    ) |file, path, mode| {
        const entry = (try entries.next()).?;
        try std.testing.expectEqualStrings(path, entry.name);
        try std.testing.expectEqual(mode, entry.mode);
        var contents: std.Io.Writer.Allocating = .init(arena.allocator());
        try entries.streamRemaining(entry, &contents.writer);
        try std.testing.expectEqualStrings(file.contents, contents.written());
    }
    try std.testing.expectEqual(null, try entries.next());
}

test "a zip holds one folder with the files" {
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const archive = try zip(arena.allocator(), "preen-os", &example_files);
    try temporary.dir.writeFile(io, .{ .sub_path = "preen.zip", .data = archive });

    const opened = try temporary.dir.openFile(io, "preen.zip", .{});
    defer opened.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = opened.reader(io, &buffer);
    try std.zip.extract(temporary.dir, &reader, .{});
    for (example_files, [_][]const u8{ "preen-os/LICENSE", "preen-os/preen" }) |file, path| {
        const contents = try temporary.dir.readFileAlloc(io, path, arena.allocator(), .unlimited);
        try std.testing.expectEqualStrings(file.contents, contents);
    }
}

test "nothing in an archive says when it was packed" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    // The compressor leaves the time in its own header at zero.
    const tar_gz = try tarGz(arena.allocator(), "preen-os", example_files[0..1]);
    try std.testing.expectEqualSlices(u8, &@as([4]u8, @splat(0)), tar_gz[4..8]);
    var compressed: std.Io.Reader = .fixed(tar_gz);
    var window: [flate.max_window_len]u8 = undefined;
    var decompressor: flate.Decompress = .init(&compressed, .gzip, &window);
    const tar = try decompressor.reader.allocRemaining(arena.allocator(), .unlimited);
    const header_size = @sizeOf(std.tar.Writer.Header);
    for ([_]usize{ 0, header_size }) |header| {
        try std.testing.expectEqualStrings("02263523000", tar[header + 136 ..][0..11]);
    }

    // The time, the date, and then the checksum of the file, which `std.zip` doesn't check.
    const zipped = try zip(arena.allocator(), "preen-os", example_files[0..1]);
    try std.testing.expectEqualSlices(u8, "\x00\x00\x21\x00\x2f\xd5\x7d\xcb", zipped[10..18]);
}

test "a checksum is written as sha256sum writes it" {
    var buffer: [128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try writeChecksum(&writer, "preen.zip", "abc");
    try std.testing.expectEqualStrings(
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  preen.zip\n",
        writer.buffered(),
    );
}
