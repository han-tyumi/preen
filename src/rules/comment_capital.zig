//! A comment on a line of its own is a sentence, so it starts as one.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Comment = @import("../Comment.zig");
const prose = @import("../prose.zig");
const Rule = @import("../Rule.zig");
const expectFindings = @import("../testing.zig").expectFindings;

pub const rule: Rule = .{
    .name = "comment-capital",
    .summary = "A comment on a line of its own starts with a capital",
    .explanation =
    \\A comment on a line of its own is a sentence, so it starts with a capital, or with a name in
    \\backticks. One that goes on over more lines starts once, on the first that has words:
    \\
    \\    # The total is worked out again,    # This
    \\    # as the items may have changed.
    \\
    \\    # `total` is worked out again.      # This
    \\
    \\    # the total is worked out again.    # Not this
    \\
    \\Found is a first word of nothing but lower-case letters `a` to `z`, with or without
    \\punctuation after it. That takes in a name, such as a tool's or a value's: write it in
    \\backticks. A word with a capital, a digit, `_`, `.`, `/` or `:` inside it, such as `macOS`,
    \\`write_payloads` or an address, is left alone.
    \\
    \\A comment after code on its line is left alone, and so is a `###` header, a Markdown heading
    \\in a doc comment (`## # Usage`), a list item, code in a comment and a `#!` on a file's first
    \\line. Words alone are a sentence, also where they'd be Roc as well, as `# crash here` is.
    \\
    \\Code from inside a function is left alone too, when it has an `=`, a `|>`, a `{` that ends its
    \\line, an `else` that starts a line, or a call of a method or of an effect, and no two names
    \\or numbers side by side. So `# total |> double` is code, and `# total - as it was` and
    \\`# total + 1` are sentences.
    \\
    \\A comment that was commented out, such as `# # twice a number.`, still starts as a sentence.
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .check = check,
};

/// What can follow a word without being part of it.
const punctuation = ".,;:!?\"')]}*-";
const wide_punctuation = [_][]const u8{ "…", "—", "–", "’", "”" };

fn check(pass: *Rule.Pass) Allocator.Error!void {
    var runs: prose.Runs = .init(pass.source);
    while (runs.next()) |run| {
        const start = try lowercaseStart(pass.arena, run) orelse continue;
        try pass.report(start.line.region, try pass.arena.print(
            "`{s}` starts a comment, so it takes a capital, or backticks if it's a name",
            .{start.word},
        ), .{});
    }
}

const Start = struct { line: Comment, word: []const u8 };

/// The first line of a comment that has words, if the first of them is in lower case. A comment
/// that was commented out is asked for the start of its own.
fn lowercaseStart(arena: Allocator, comment: []const Comment) Allocator.Error!?Start {
    var run = withoutEmptyStart(comment);
    while (run.len > 0) : (run = withoutEmptyStart(try commentInside(arena, run))) {
        const first = run[0];
        if (prose.isHeader(first) or prose.isHeading(first) or prose.isIndentedCode(first)) break;
        if (prose.isCommentedOut(first)) continue;
        const word = lowercaseWord(first.words()) orelse break;
        return if (try startsInRoc(arena, run)) null else .{ .line = first, .word = word };
    }
    return null;
}

/// A comment from its first line that has words.
fn withoutEmptyStart(run: []const Comment) []const Comment {
    for (run, 0..) |comment, index| {
        if (!prose.isEmpty(comment)) return run[index..];
    }
    return &.{};
}

/// The comment that a comment's first lines have in them.
fn commentInside(arena: Allocator, run: []const Comment) Allocator.Error![]const Comment {
    var end: usize = 0;
    while (end < run.len and prose.isCommentedOut(run[end])) end += 1;
    return prose.uncommented(arena, run[0..end]);
}

/// The first word, without the punctuation after it, if it's nothing but letters `a` to `z`.
fn lowercaseWord(words: []const u8) ?[]const u8 {
    var parts = std.mem.tokenizeAny(u8, words, &std.ascii.whitespace);
    var word = std.mem.trimEnd(u8, parts.next() orelse return null, punctuation);
    while (cutWidePunctuation(word)) |shorter| word = std.mem.trimEnd(u8, shorter, punctuation);
    if (word.len == 0) return null;
    for (word) |byte| {
        if (!std.ascii.isLower(byte)) return null;
    }
    return word;
}

/// A word without the punctuation beyond ASCII at its end, if it has any.
fn cutWidePunctuation(word: []const u8) ?[]const u8 {
    for (wide_punctuation) |mark| return std.mem.cutSuffix(u8, word, mark) orelse continue;
    return null;
}

/// Whether a comment, or its first lines, is Roc that was commented out.
fn startsInRoc(arena: Allocator, run: []const Comment) Allocator.Error!bool {
    var code: []const u8 = "";
    for (run) |comment| {
        code = try arena.print("{s}{s}\n", .{ code, comment.words() });
        if (try prose.isRoc(arena, code)) return true;
    }
    return false;
}

test "a comment that starts in lower case is found on its first line only" {
    try expectFindings(&rule,
        \\# the total is worked out again,
        \\# as the items may have changed.
        \\total = 8
        \\
        \\## twice a number,
        \\## over two lines.
        \\double = |number| number * 2
        \\
        \\other = [
        \\    # a stash has four tabs
        \\    4,
        \\]
        \\
        \\#
        \\# after an empty line.
        \\third = 3
        \\
    ,
        \\1:1: `the` starts a comment, so it takes a capital, or backticks if it's a name
        \\5:1: `twice` starts a comment, so it takes a capital, or backticks if it's a name
        \\10:2: `a` starts a comment, so it takes a capital, or backticks if it's a name
        \\15:1: `after` starts a comment, so it takes a capital, or backticks if it's a name
        \\
    );
}

test "a comment that starts with a capital or a name in backticks is fine" {
    try expectFindings(&rule,
        \\# The total is worked out again.
        \\# as the items may have changed.
        \\other = 9
        \\
        \\# `total` is worked out again.
        \\third = 3
        \\
        \\## "quoted" words, and (these) too.
        \\fourth = 4 # after code on its line
        \\
    , "");
}

test "punctuation after the word doesn't hide it" {
    try expectFindings(&rule,
        \\# first, the total.
        \\first = 1
        \\
        \\# note: the total.
        \\second = 2
        \\
        \\# wait… the total.
        \\third = 3
        \\
        \\# roc: (a name) is found too.
        \\fourth = 4
        \\
        \\# however— the total.
        \\fifth = 5
        \\
        \\# then– the total.
        \\sixth = 6
        \\
        \\# the’ total.
        \\seventh = 7
        \\
        \\# last.” the total.
        \\eighth = 8
        \\
    ,
        \\1:1: `first` starts a comment, so it takes a capital, or backticks if it's a name
        \\4:1: `note` starts a comment, so it takes a capital, or backticks if it's a name
        \\7:1: `wait` starts a comment, so it takes a capital, or backticks if it's a name
        \\10:1: `roc` starts a comment, so it takes a capital, or backticks if it's a name
        \\13:1: `however` starts a comment, so it takes a capital, or backticks if it's a name
        \\16:1: `then` starts a comment, so it takes a capital, or backticks if it's a name
        \\19:1: `the` starts a comment, so it takes a capital, or backticks if it's a name
        \\22:1: `last` starts a comment, so it takes a capital, or backticks if it's a name
        \\
    );
}

test "a word that may be a name or an address is left alone" {
    try expectFindings(&rule,
        \\# macOS needs this.
        \\# sha256 is used here.
        \\first = 1
        \\
        \\# write_payloads does this.
        \\second = 2
        \\
        \\# https://www.roc-lang.org has more.
        \\third = 3
        \\
        \\# e.g. the total.
        \\fourth = 4
        \\
        \\# src/ has the rest.
        \\fifth = 5
        \\
        \\# spellchecker:off
        \\sixth = 6
        \\
        \\# can't be more.
        \\seventh = 7
        \\
    , "");
}

test "a title, a heading, a list item, code and a line for the shell are left alone" {
    try expectFindings(&rule,
        \\#!/usr/bin/env roc
        \\
        \\### totals
        \\
        \\## # usage
        \\first = 1
        \\
        \\# - one item
        \\second = 2
        \\
        \\# * another
        \\third = 3
        \\
        \\# 1. numbered
        \\fourth = 4
        \\
        \\## ```
        \\## expect double(2) == 4
        \\## ```
        \\fifth = 5
        \\
        \\##     halve the number
        \\sixth = 6
        \\
    , "");
}

test "Roc that was commented out is left alone, and words alone are a sentence" {
    try expectFindings(&rule,
        \\# total = 5
        \\# dbg total
        \\first = 1
        \\
        \\# expect first == 1
        \\second = 2
        \\
        \\# third = |number| {
        \\#     number / 3
        \\# }
        \\# was the older way.
        \\third = 3
        \\
    , "");
    try expectFindings(&rule,
        \\# crash here
        \\first = 1
        \\
        \\# expect nothing
        \\second = 2
        \\
    ,
        \\1:1: `crash` starts a comment, so it takes a capital, or backticks if it's a name
        \\4:1: `expect` starts a comment, so it takes a capital, or backticks if it's a name
        \\
    );
}

test "a comment in a comment starts as a sentence too" {
    try expectFindings(&rule,
        \\# # twice a number.
        \\# # and more.
        \\first = 1
        \\
        \\# # # once more.
        \\second = 2
        \\
    ,
        \\1:1: `twice` starts a comment, so it takes a capital, or backticks if it's a name
        \\5:1: `once` starts a comment, so it takes a capital, or backticks if it's a name
        \\
    );
    try expectFindings(&rule,
        \\# # Twice a number.
        \\first = 1
        \\
        \\# # total = 5
        \\second = 2
        \\
        \\# ## # usage
        \\third = 3
        \\
        \\# #     halve the number
        \\fourth = 4
        \\
    , "");
}

test "code commented out of a function's body is left alone" {
    try expectFindings(&rule,
        \\main! = |_| {
        \\    # var $count = 0
        \\    first = 1
        \\
        \\    # $count = $count + 1
        \\    second = 2
        \\
        \\    # total |> double
        \\    third = 3
        \\
        \\    # items.map(double)
        \\    fourth = 4
        \\
        \\    # log!("Sold.")
        \\    fifth = 5
        \\
        \\    # if total > 5 {
        \\    #     total
        \\    # } else {
        \\    #     0
        \\    # }
        \\    sixth = 6
        \\
        \\    # match total {
        \\    #     Ok(value) => value
        \\    #     Err(_) => 0
        \\    # }
        \\    seventh = 7
        \\
        \\    # if (total > 5)
        \\    #     total
        \\    # else
        \\    #     0
        \\    eighth = 8
        \\
        \\    # if (total > 5)
        \\    # total
        \\    # else
        \\    # 0
        \\    ninth = 9
        \\
        \\    # if (total > 5)
        \\    #     total
        \\    # else 0
        \\    tenth = 10
        \\
        \\    # for item in items {
        \\    #     log!(item)
        \\    # }
        \\    Ok({})
        \\}
        \\
    , "");
}

test "words in a function's body are a sentence, also with marks between them" {
    try expectFindings(&rule,
        \\main! = |_| {
        \\    # the total is kept
        \\    # total - as it was
        \\    first = 1
        \\
        \\    # total - the rest
        \\    second = 2
        \\
        \\    # sold / kept
        \\    third = 3
        \\
        \\    # sold, kept
        \\    fourth = 4
        \\
        \\    # total - rest
        \\    fifth = 5
        \\
        \\    # total + 1
        \\    sixth = 6
        \\
        \\    # set total = what it was
        \\    seventh = 7
        \\
        \\    # fill in the {name}
        \\    Ok({})
        \\}
        \\
    ,
        \\2:2: `the` starts a comment, so it takes a capital, or backticks if it's a name
        \\6:2: `total` starts a comment, so it takes a capital, or backticks if it's a name
        \\9:2: `sold` starts a comment, so it takes a capital, or backticks if it's a name
        \\12:2: `sold` starts a comment, so it takes a capital, or backticks if it's a name
        \\15:2: `total` starts a comment, so it takes a capital, or backticks if it's a name
        \\18:2: `total` starts a comment, so it takes a capital, or backticks if it's a name
        \\21:2: `set` starts a comment, so it takes a capital, or backticks if it's a name
        \\24:2: `fill` starts a comment, so it takes a capital, or backticks if it's a name
        \\
    );
}
