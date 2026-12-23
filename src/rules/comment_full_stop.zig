//! A comment on a line of its own is a sentence, so it ends as one.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Comment = @import("../Comment.zig");
const prose = @import("../prose.zig");
const Rule = @import("../Rule.zig");
const expectFindings = @import("../testing.zig").expectFindings;

pub const rule: Rule = .{
    .name = "comment-full-stop",
    .summary = "A comment on a line of its own ends with a full stop",
    .explanation =
    \\A comment on a line of its own is a sentence, so it ends with a full stop, a question mark,
    \\an exclamation mark, a colon or `…`. One that goes on over more lines ends once, on the last
    \\that has words:
    \\
    \\    # The total is worked out again,    # This
    \\    # as the items may have changed.
    \\
    \\    # Total worked out again            # Not this
    \\
    \\A comment after code on its line needs none, and neither does a `###` header, a Markdown
    \\heading in a doc comment (`## # Usage`), code in a comment or a `#!` on a file's first line.
    \\Words alone are a sentence, also where they'd be Roc as well, as `# crash here`,
    \\`# Note: unused` and `# See: Item` are.
    \\
    \\Code from inside a function is left alone too, when it has an `=`, a `|>`, a `{` that ends its
    \\line, an `else` that starts a line, or a call of a method or of an effect, and no two names
    \\or numbers side by side. So `# total |> double` is code, and `# total - as it was` and
    \\`# total + 1` are sentences.
    \\
    \\Taken for code are `# empty : a`, as `roc fmt` writes an annotation with a space before its
    \\colon, and `# spellchecker:off`, which has none after it. A line in a doc comment that starts
    \\with `#` and a space is a heading, as it is in Markdown, also below other lines.
    \\
    \\A comment that was commented out, such as `# # Twice a number.`, still ends as a sentence.
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .check = check,
};

/// What can close a sentence after the mark that ends it, such as a quote or Markdown's emphasis.
const closers = "\"'`)]*_";

const ends = [_][]const u8{ ".", "?", "!", ":", "…" };

fn check(pass: *Rule.Pass) Allocator.Error!void {
    var runs: prose.Runs = .init(pass.source);
    while (runs.next()) |run| {
        const last = try unendedLine(pass.arena, run) orelse continue;
        try pass.report(
            last.region,
            "a comment on a line of its own is a sentence, so it ends with a full stop",
            .{},
        );
    }
}

/// The last line of a comment that has words, if it's a sentence that doesn't end. A comment that
/// was commented out is asked for the end of its own.
fn unendedLine(arena: Allocator, comment: []const Comment) Allocator.Error!?Comment {
    var run = withoutEmptyEnd(comment);
    if (run.len == 0) return null;
    while (true) : (run = try commentInside(arena, run)) {
        const last = run[run.len - 1];
        if (isEnded(last.words()) or prose.isHeader(last) or prose.isHeading(last)) return null;
        if (endsInCode(run)) return null;
        if (!prose.isCommentedOut(last)) return if (try endsInRoc(arena, run)) null else last;
    }
}

/// A comment up to its last line that has words.
fn withoutEmptyEnd(run: []const Comment) []const Comment {
    var length = run.len;
    while (length > 0 and prose.isEmpty(run[length - 1])) length -= 1;
    return run[0..length];
}

/// The comment that a comment's last lines have in them.
fn commentInside(arena: Allocator, run: []const Comment) Allocator.Error![]const Comment {
    var start = run.len;
    while (start > 0 and prose.isCommentedOut(run[start - 1])) start -= 1;
    return prose.uncommented(arena, run[start..]);
}

fn isEnded(words: []const u8) bool {
    const sentence = std.mem.trimEnd(u8, words, closers);
    for (ends) |end| {
        if (std.mem.endsWith(u8, sentence, end)) return true;
    }
    return false;
}

/// Whether the last line of a comment is in, or closes, a Markdown code block.
fn endsInCode(run: []const Comment) bool {
    var is_in_fence = false;
    for (run) |comment| {
        if (prose.isFence(comment)) is_in_fence = !is_in_fence;
    }
    const last = run[run.len - 1];
    return is_in_fence or prose.isFence(last) or prose.isIndentedCode(last);
}

/// Whether a comment, or its last lines, is Roc that was commented out.
fn endsInRoc(arena: Allocator, run: []const Comment) Allocator.Error!bool {
    var code: []const u8 = "";
    var index = run.len;
    while (index > 0) {
        index -= 1;
        code = try arena.print("{s}\n{s}", .{ run[index].words(), code });
        if (try prose.isRoc(arena, code)) return true;
    }
    return false;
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
        \\# # A comment that was commented out.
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

test "a label and one word are a sentence, and an annotation is code" {
    try expectFindings(&rule,
        \\# Note: unused
        \\first = 1
        \\
        \\# This one has no end
        \\# todo: later
        \\second = 2
        \\
        \\# Note: Unused
        \\third = 3
        \\
        \\# look!: unused
        \\fourth = 4
        \\
    ,
        \\1:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\5:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\8:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\11:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\
    );
    try expectFindings(&rule,
        \\# spellchecker:off
        \\first = 1
        \\
        \\# empty : a
        \\second = 2
        \\
        \\# five : U64
        \\third = 3
        \\
        \\# Level : U64
        \\fourth = 4
        \\
        \\# Level: List(U64)
        \\levels = []
        \\
        \\# note:unused
        \\note = 0
        \\
        \\# expect !done
        \\done = Bool.false
        \\
        \\# Shape : { level : U64 }
        \\fifth = 5
        \\
        \\# Note: unused.
        \\sixth = 6
        \\
    , "");
}

test "empty last lines don't hide that the words above them have no end" {
    try expectFindings(&rule,
        \\# No end
        \\#
        \\first = 1
        \\
        \\## Nor here,
        \\## over two lines
        \\##
        \\##
        \\second = 2
        \\
    ,
        \\1:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\6:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\
    );
    try expectFindings(&rule,
        \\# An end.
        \\#
        \\first = 1
        \\
        \\#
        \\second = 2
        \\
        \\# third = 3
        \\#
        \\third = 3
        \\
        \\## Half a number, as in:
        \\##
        \\##     half(4)
        \\##
        \\half = |number| number / 2
        \\
        \\### Totals
        \\###
        \\
    , "");
}

test "a comment in a comment ends as a sentence too" {
    try expectFindings(&rule,
        \\# The text is
        \\# # to # Damage
        \\first = 1
        \\
        \\# # Twice a number
        \\# #
        \\# # # and once more
        \\# #
        \\second = 2
        \\
        \\# total =
        \\# # Damage
        \\third = 3
        \\
    ,
        \\2:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\7:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\12:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\
    );
    try expectFindings(&rule,
        \\# # Twice a number.
        \\# #
        \\first = 1
        \\
        \\# # As in:
        \\# #
        \\# # ```
        \\# # double(2)
        \\# # ```
        \\second = 2
        \\
        \\# # third = [
        \\# #     3,
        \\# # ]
        \\third = 3
        \\
        \\# # ### Totals
        \\fourth = 4
        \\
        \\# ```
        \\# # Twice a number
        \\# double(2)
        \\# # Not a sentence, as the code goes on
        \\
    , "");
}

test "a heading in a doc comment is one, and in a plain comment it's a comment in it" {
    try expectFindings(&rule,
        \\## Twice a number.
        \\##
        \\## # Usage
        \\first = 1
        \\
        \\## This one goes on without an end
        \\## ###### The smallest heading
        \\##
        \\second = 2
        \\
        \\# ## # Usage
        \\third = 3
        \\
    , "");
    try expectFindings(&rule,
        \\# # Twice a number
        \\first = 1
        \\
        \\## # Usage
        \\##
        \\## Give it a number
        \\second = 2
        \\
        \\## The text is
        \\## #5
        \\third = 3
        \\
    ,
        \\1:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\6:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\10:1: a comment on a line of its own is a sentence, so it ends with a full stop
        \\
    );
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
        \\    # sold/kept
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
        \\3:2: a comment on a line of its own is a sentence, so it ends with a full stop
        \\6:2: a comment on a line of its own is a sentence, so it ends with a full stop
        \\9:2: a comment on a line of its own is a sentence, so it ends with a full stop
        \\12:2: a comment on a line of its own is a sentence, so it ends with a full stop
        \\15:2: a comment on a line of its own is a sentence, so it ends with a full stop
        \\18:2: a comment on a line of its own is a sentence, so it ends with a full stop
        \\21:2: a comment on a line of its own is a sentence, so it ends with a full stop
        \\24:2: a comment on a line of its own is a sentence, so it ends with a full stop
        \\
    );
}
