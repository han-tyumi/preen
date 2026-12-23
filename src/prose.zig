//! A comment read as prose, for the rules that hold how one is written: which lines are one
//! comment, and which of them are a title, code or a comment that was commented out.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");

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

/// Whether what a comment says is Roc that was commented out, from the top of a file or from a
/// function's body. Words alone are a sentence.
pub fn isRoc(arena: Allocator, code: []const u8) Allocator.Error!bool {
    const source: Source = try .init(arena, "", code);
    if (!source.hasSyntaxErrors()) return !isOnlyWords(source);
    return isBodyRoc(arena, source);
}

/// Whether text that isn't Roc as a file was taken out of a function's body. Plain sentences parse
/// in a body too, as one expression after another, so the text must also be written as code is.
fn isBodyRoc(arena: Allocator, comment: Source) Allocator.Error!bool {
    if (!hasCodeMark(comment) or hasNamesSideBySide(comment)) return false;
    const function = try arena.print("body = || {{\n{s}\n}}\n", .{comment.text});
    const source: Source = try .init(arena, "", function);
    return !source.hasSyntaxErrors();
}

/// Whether Roc has an `=`, a `|>`, a `{` that ends its line, an `else` on a line of its own, or a
/// call of a method or of an effect. Sentences don't have these, as they do dashes, commas and
/// slashes.
fn hasCodeMark(source: Source) bool {
    const tokens = source.ast.tokens.tokens;
    const tags = tokens.items(.tag);
    const regions = tokens.items(.region);
    for (tags, 0..) |tag, index| {
        switch (tag) {
            .OpAssign, .OpPizza => return true,
            .OpenCurly => if (isLastOnLine(source, index)) return true,
            .KwElse => if (index > 0 and isLastOnLine(source, index - 1)) {
                if (isLastOnLine(source, index)) return true;
            },
            .NoSpaceOpenRound => {
                const is_method = tags[index - 1] == .NoSpaceDotLowerIdent;
                if (is_method or std.mem.endsWith(u8, source.textOf(regions[index - 1]), "!")) {
                    return true;
                }
            },
            else => {},
        }
    }
    return false;
}

/// Whether two names or numbers have only space between them on a line, as words do.
fn hasNamesSideBySide(source: Source) bool {
    const tags = source.ast.tokens.tokens.items(.tag);
    for (tags[1..], 1..) |tag, index| {
        if (isName(tags[index - 1]) and isName(tag) and !isLastOnLine(source, index - 1)) {
            return true;
        }
    }
    return false;
}

fn isName(tag: parse.tokenize.Token.Tag) bool {
    return switch (tag) {
        .LowerIdent, .UpperIdent, .Int, .Float => true,
        else => false,
    };
}

fn isLastOnLine(source: Source, token: usize) bool {
    const regions = source.ast.tokens.tokens.items(.region);
    if (token + 1 == regions.len) return true;
    const gap = source.text[regions[token].end.offset..regions[token + 1].start.offset];
    return std.mem.findScalar(u8, gap, '\n') != null;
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
