//! How to print to the terminal preen runs in: with the colors, the width and the text encoding
//! that `roc` would choose.

const std = @import("std");
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

const CoreCtx = @import("ctx").CoreCtx;
const reporting = @import("reporting");

pub const Options = struct {
    /// Whether `--no-color` was given.
    forbids_color: bool,
    environment: *const std.process.Environ.Map,
};

/// How to print reports to `file`, which is standard output or standard error.
pub fn configFor(
    gpa: Allocator,
    io: std.Io,
    file: std.Io.File,
    options: Options,
) reporting.ReportingConfig {
    const supports_color = enablesColor(io, file);

    var config: reporting.ReportingConfig = .initColorTerminal();
    config.is_tty = supports_color;
    config.color_preference = colorPreference(supports_color, options);
    if (CoreCtx.default(gpa, gpa, io).terminalWidth()) |width| config.max_line_width = width;
    return config;
}

fn enablesColor(io: std.Io, file: std.Io.File) bool {
    // It fails for anything but a terminal that has colors.
    file.enableAnsiEscapeCodes(io) catch return false;
    return true;
}

fn colorPreference(supports_color: bool, options: Options) reporting.ColorPreference {
    const environment = options.environment;
    if (options.forbids_color or isSet(environment, "NO_COLOR")) return .never;
    if (!isSet(environment, "FORCE_COLOR")) {
        if (!supports_color or hasValue(environment, "TERM", "dumb")) return .never;
    }
    return if (hasValue(environment, "ROC_HIGH_CONTRAST", "1")) .high_contrast else .always;
}

fn isSet(environment: *const std.process.Environ.Map, name: []const u8) bool {
    return if (environment.get(name)) |value| value.len > 0 else false;
}

fn hasValue(
    environment: *const std.process.Environ.Map,
    name: []const u8,
    value: []const u8,
) bool {
    return std.mem.eql(u8, environment.get(name) orelse "", value);
}

/// `file`, which is standard output or standard error, to be written to in the way it was opened.
/// `std` takes both to have been opened for writes that end before they return. On Windows a pipe
/// may not have been, as Git Bash's aren't, and once such a pipe is full `std` crashes.
pub fn asOpened(file: std.Io.File) std.Io.File {
    if (builtin.os.tag != .windows) return file;
    const windows = std.os.windows;
    var opened = file;
    var status: windows.IO_STATUS_BLOCK = undefined;
    var information: windows.FILE.MODE.INFORMATION = undefined;
    if (windows.ntdll.NtQueryInformationFile(
        file.handle,
        &status,
        &information,
        @sizeOf(windows.FILE.MODE.INFORMATION),
        .Mode,
    ) == .SUCCESS) opened.flags.nonblocking = information.Mode.IO == .ASYNCHRONOUS;
    return opened;
}

/// Makes a Windows console read what's printed as UTF-8, until `restore`. Other systems do.
pub const Utf8Console = struct {
    previous_code_page: ?u32,

    const utf8_code_page = 65001;

    const kernel32 = struct {
        const Bool = std.os.windows.BOOL;
        extern "kernel32" fn GetConsoleOutputCP() callconv(.winapi) u32;
        extern "kernel32" fn SetConsoleOutputCP(code_page: u32) callconv(.winapi) Bool;
    };

    pub fn init() Utf8Console {
        if (builtin.os.tag != .windows) return .{ .previous_code_page = null };
        const code_page = kernel32.GetConsoleOutputCP();

        // Zero means there's no console.
        if (code_page == 0 or code_page == utf8_code_page) return .{ .previous_code_page = null };
        _ = kernel32.SetConsoleOutputCP(utf8_code_page);
        return .{ .previous_code_page = code_page };
    }

    pub fn restore(console: Utf8Console) void {
        if (builtin.os.tag != .windows) return;
        if (console.previous_code_page) |code_page| _ = kernel32.SetConsoleOutputCP(code_page);
    }
};

const Variable = struct { name: []const u8, value: []const u8 };

fn expectPreference(
    expected: reporting.ColorPreference,
    supports_color: bool,
    given: struct { forbids_color: bool = false, variables: []const Variable = &.{} },
) !void {
    var environment: std.process.Environ.Map = .init(std.testing.allocator);
    defer environment.deinit();
    for (given.variables) |variable| try environment.put(variable.name, variable.value);
    try std.testing.expectEqual(expected, colorPreference(supports_color, .{
        .forbids_color = given.forbids_color,
        .environment = &environment,
    }));
}

test "only a terminal gets color, unless it's forced" {
    const force: Variable = .{ .name = "FORCE_COLOR", .value = "1" };
    const dumb: Variable = .{ .name = "TERM", .value = "dumb" };
    try expectPreference(.always, true, .{});
    try expectPreference(.never, false, .{});
    try expectPreference(.never, true, .{ .variables = &.{dumb} });
    try expectPreference(.always, false, .{ .variables = &.{ force, dumb } });
}

test "--no-color and NO_COLOR win over everything, and an empty variable isn't set" {
    const force: Variable = .{ .name = "FORCE_COLOR", .value = "1" };
    const forbid: Variable = .{ .name = "NO_COLOR", .value = "1" };
    const empty: Variable = .{ .name = "NO_COLOR", .value = "" };
    try expectPreference(.never, true, .{ .forbids_color = true, .variables = &.{force} });
    try expectPreference(.never, true, .{ .variables = &.{ force, forbid } });
    try expectPreference(.always, true, .{ .variables = &.{empty} });
}

test "high contrast is for where there's color" {
    const contrast: Variable = .{ .name = "ROC_HIGH_CONTRAST", .value = "1" };
    try expectPreference(.high_contrast, true, .{ .variables = &.{contrast} });
    try expectPreference(.never, false, .{ .variables = &.{contrast} });
}
