//! A comment on a line of its own is a sentence, so it ends as one.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Comment = @import("../Comment.zig");
const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const expectFindings = @import("../testing.zig").expectFindings;

pub const rule: Rule = .{
    .name = "comment-full-stop",
    .summary = "A comment on a line of its own ends with a full stop",
    .explanation =
    \\A comment on a line of its own is a sentence, so it ends with a full stop, a question mark,
    \\an exclamation mark, a colon or `…`. One that goes on over more lines ends once, on the
    \\last:
    \\
    \\    # The total is worked out again,    # This
    \\    # as the items may have changed.
    \\
    \\    # Total worked out again            # Not this
    \\
    \\A comment after code on its line needs none, and neither does a `###` header, code in a
    \\comment or a `#!` on a file's first line. Words alone are a sentence, also where they'd be
    \\Roc as well, as `# crash here` is.
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .check = check,
};

/// What can close a sentence after the mark that ends it, such as a quote or Markdown's emphasis.
const closers = "\"'`)]*_";

const ends = [_][]const u8{ ".", "?", "!", ":", "…" };

/// How many spaces Markdown indents code by, after the comment's own one.
const code_indent = "    ";

fn check(pass: *Rule.Pass) Allocator.Error!void {
    var rest = pass.source.comments;
    while (rest.len > 0) {
        const run = rest[0..runLength(pass.source, rest)];
        rest = rest[run.len..];
        const last = run[run.len - 1];
        if (!last.has_own_line or isEnded(last.words())) continue;
        if (isHeader(last) or endsInCode(run) or try isRoc(pass.arena, run)) continue;
        try pass.report(
            last.region,
            "a comment on a line of its own is a sentence, so it ends with a full stop",
            .{},
        );
    }
}

/// How many comments from the first are one, line after line. A doc comment and an ordinary one
/// are apart.
fn runLength(source: *const Source, comments: []const Comment) usize {
    if (!comments[0].has_own_line) return 1;
    for (comments[1..], 1..) |comment, index| {
        const is_next_line = source.commentsBefore(comment.region).len > 0 and
            source.blankLinesBefore(comment.region) == 0;
        const is_alike = comment.has_own_line and comment.is_doc == comments[0].is_doc and
            isHeader(comment) == isHeader(comments[0]);
        if (!is_next_line or !is_alike) return index;
    }
    return comments.len;
}

fn isEnded(words: []const u8) bool {
    if (words.len == 0) return true;
    const sentence = std.mem.trimEnd(u8, words, closers);
    for (ends) |end| {
        if (std.mem.endsWith(u8, sentence, end)) return true;
    }
    return false;
}

/// Whether a comment is a title or a file's `#!` line, which aren't sentences.
fn isHeader(comment: Comment) bool {
    return std.mem.startsWith(u8, comment.text, "###") or
        (comment.region.start.offset == 0 and std.mem.startsWith(u8, comment.text, "#!"));
}

/// Whether the last line of a comment is in, or closes, a Markdown code block.
fn endsInCode(run: []const Comment) bool {
    var is_in_fence = false;
    for (run) |comment| {
        if (isFence(comment)) is_in_fence = !is_in_fence;
    }
    const last = run[run.len - 1];
    const content = std.mem.trimStart(u8, last.text, "#");
    return is_in_fence or isFence(last) or
        std.mem.startsWith(u8, content, " " ++ code_indent) or
        std.mem.startsWith(u8, std.mem.trimStart(u8, content, " "), "\t");
}

fn isFence(comment: Comment) bool {
    return std.mem.startsWith(u8, comment.words(), "```");
}

/// Whether a comment, or its last lines, is Roc that was commented out.
fn isRoc(arena: Allocator, run: []const Comment) Allocator.Error!bool {
    var code: []const u8 = "";
    var index = run.len;
    while (index > 0) {
        index -= 1;
        code = try arena.print("{s}\n{s}", .{ run[index].words(), code });
        const source: Source = try .init(arena, "", code);
        if (!source.hasSyntaxErrors() and !isOnlyWords(source)) return true;
    }
    return false;
}

/// Whether Roc is nothing but names, keywords and numbers, as `crash here` is. A sentence reads
/// that way too, so it's taken for one. A comment that was commented out has no words at all.
fn isOnlyWords(source: Source) bool {
    var has_words = false;
    for (source.ast.tokens.tokens.items(.region)) |token| {
        for (source.textOf(token)) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
            has_words = true;
        }
    }
    return has_words;
}

test "a comment that ends without a mark is found, once for all its lines" {
    try expectFindings(&rule,
        \\# A first line
        \\
        \\# Another, over
        \\# two lines
        \\## A doc comment, then a list:
        \\## - which ends without one
        \\total = [
        \\    # In a list (like this)
        \\    1,
        \\]
        \\
    ,
        \\1:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\4:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\6:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\8:2: a comment on a line of its own is a sentence, so it ends with a full stop
        \\
    );
}

test "a comment that ends as a sentence, or follows code on its line, is fine" {
    try expectFindings(&rule,
        \\# A first line,
        \\# and a last one.
        \\## A doc comment, such as "You have 2 to sell."
        \\total = 8 # Not a line of its own
        \\
        \\# Is this one?
        \\
        \\# Yes, it is!
        \\
        \\# (It really *is.*)
        \\
        \\# What comes next:
        \\other = 9
        \\
    , "");
}

test "words alone are a sentence, also where they'd be Roc as well" {
    try expectFindings(&rule,
        \\# crash here
        \\first = 1
        \\
        \\# expect nothing
        \\second = 2
        \\
        \\# The older way was to
        \\# return early
        \\third = 3
        \\
    ,
        \\1:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\4:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\8:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\
    );
    try expectFindings(&rule,
        \\# crash "Not here"
        \\first = 1
        \\
        \\# expect first == 1
        \\second = 2
        \\
        \\# total = 5
        \\# dbg total
        \\third = 3
        \\
        \\# # A comment that was commented out
        \\fourth = 4
        \\
    , "");
}

test "a header, a line for the shell and code aren't sentences" {
    try expectFindings(&rule,
        \\#!/usr/bin/env roc
        \\
        \\### Totals
        \\
        \\## Twice a number.
        \\##
        \\## ```
        \\## expect double(2) == 4
        \\## ```
        \\double = |number| number * 2
        \\
        \\## Half a number, as in:
        \\##
        \\##     half(4)
        \\half = |number| number / 2
        \\
        \\# An older way:
        \\# third = |number| {
        \\#     number / 3
        \\# }
        \\third = 3
        \\
    , "");
}
