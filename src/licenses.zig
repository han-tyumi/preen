//! The notices that preen owes for the code it's built with. `legal_details` holds them, and is
//! named and laid out as the one in Roc's own releases.

const std = @import("std");

pub const notices = @embedFile("legal_details");

test "the notices hold each license as the version that preen is built with has it" {
    for ([_][]const u8{
        @embedFile("Roc's LICENSE"),
        @embedFile("Zig's LICENSE"),
        @embedFile("musl's COPYRIGHT"),
        @embedFile("mingw-w64's COPYING"),
    }) |license| {
        try std.testing.expect(license.len > 0);
        try std.testing.expect(std.mem.find(u8, notices, license) != null);
    }
}
