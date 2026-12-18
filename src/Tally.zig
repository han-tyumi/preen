//! How many errors and findings a check came to.

const std = @import("std");

const Tally = @This();

/// Reports of files that can't be read or have syntax errors.
errors: usize = 0,
findings: usize = 0,

pub fn isEmpty(tally: Tally) bool {
    return tally.errors == 0 and tally.findings == 0;
}

/// The exit code `roc check` would give, taking findings for its warnings.
pub fn exitCode(tally: Tally) u8 {
    if (tally.errors > 0) return 1;
    return if (tally.findings > 0) 2 else 0;
}

test "an error decides the exit code, whatever was found" {
    try std.testing.expectEqual(0, exitCode(.{}));
    try std.testing.expectEqual(2, exitCode(.{ .findings = 3 }));
    try std.testing.expectEqual(1, exitCode(.{ .errors = 1 }));
    try std.testing.expectEqual(1, exitCode(.{ .errors = 1, .findings = 3 }));
}
