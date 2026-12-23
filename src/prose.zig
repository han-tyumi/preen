//! A comment read as prose, for the rules that hold how one is written: which lines are one
//! comment, and which of them are a title, code or a comment that was commented out.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");

const Comment = @import("Comment.zig");
const Source = @import("Source.zig");

/// How many spaces Markdown indents code by, after the comment's own one.
const code_indent = "    ";

/// The comments on lines of their own, each one whole, in order.
pub const Runs = struct {
    source: *const Source,
    rest: []const Comment,

    pub fn init(source: *const Source) Runs {
        return .{ .source = source, .rest = source.comments };
    }

    pub fn next(runs: *Runs) ?[]const Comment {
        while (runs.rest.len > 0) {
            const run = runs.rest[0..runLength(runs.source, runs.rest)];
            runs.rest = runs.rest[run.len..];
            if (run[0].has_own_line) return run;
        }
        return null;
    }
};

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

/// Whether a line is nothing but `#`s and space.
pub fn isEmpty(comment: Comment) bool {
    return std.mem.trim(u8, comment.text, "#" ++ std.ascii.whitespace).len == 0;
}

/// Whether a line is a comment in a comment, as `# # Twice.` is.
pub fn isCommentedOut(comment: Comment) bool {
    return std.mem.startsWith(u8, comment.words(), "#");
}

/// The comments that lines of comments in comments have in them.
pub fn uncommented(arena: Allocator, lines: []const Comment) Allocator.Error![]const Comment {
    const inside = try arena.dupe(Comment, lines);
    for (inside) |*comment| {
        comment.text = comment.words();
        comment.is_doc = base.doc_comment.isDocCommentLine(comment.text);
    }
    return inside;
}

/// Whether a comment is a title or a file's `#!` line, which aren't sentences.
pub fn isHeader(comment: Comment) bool {
    return std.mem.startsWith(u8, comment.text, "###") or
        (comment.region.start.offset == 0 and std.mem.startsWith(u8, comment.text, "#!"));
}

/// Whether a line of a doc comment is a Markdown heading, as `## # Usage` is. Markdown has none of
/// more than six `#`s, but from three on a line is a header anyway.
pub fn isHeading(comment: Comment) bool {
    const after_level = std.mem.trimStart(u8, comment.words(), "#");
    return comment.is_doc and std.mem.startsWith(u8, after_level, " ");
}

/// Whether a line opens or closes a Markdown code block.
pub fn isFence(comment: Comment) bool {
    return std.mem.startsWith(u8, comment.words(), "```");
}

/// Whether a line is indented as Markdown's code is.
pub fn isIndentedCode(comment: Comment) bool {
    const content = std.mem.trimStart(u8, comment.text, "#");
    return std.mem.startsWith(u8, content, " " ++ code_indent) or
        std.mem.startsWith(u8, std.mem.trimStart(u8, content, " "), "\t");
}

/// Whether what a comment says is Roc that was commented out. Words alone are a sentence.
pub fn isRoc(arena: Allocator, code: []const u8) Allocator.Error!bool {
    const source: Source = try .init(arena, "", code);
    return !source.hasSyntaxErrors() and !isOnlyWords(source);
}

/// Whether Roc is nothing but names, keywords and numbers, as `crash here` is, with or without a
/// label before them, as in `Note: unused`. A sentence reads that way too, so it's taken for one.
fn isOnlyWords(source: Source) bool {
    const tokens = source.ast.tokens.tokens;
    for (tokens.items(.tag), tokens.items(.region), 0..) |tag, region, index| {
        if (tag == .OpColon and isAfterLabel(source, index)) continue;

        // An effectful name ends in `!`, as `look!` does. On its own, `!` is Roc's `not`.
        const text = source.textOf(region);
        const is_name = text.len > 0 and std.ascii.isAlphabetic(text[0]);
        const word = if (is_name) std.mem.trimEnd(u8, text, "!") else text;
        for (word) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
        }
    }
    return true;
}

/// Whether a colon is written as in words, right after one and with a space before the next.
/// `roc fmt` puts a space before an annotation's colon, and a line for a tool, such as
/// `spellchecker:off`, has none at all.
fn isAfterLabel(source: Source, colon: usize) bool {
    const regions = source.ast.tokens.tokens.items(.region);
    if (colon == 0 or colon + 1 == regions.len) return false;
    return regions[colon - 1].end.offset == regions[colon].start.offset and
        regions[colon].end.offset < regions[colon + 1].start.offset;
}
