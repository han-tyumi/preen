//! A call of a function by its name, with something to call it on. `value.name(other)`,
//! `Type.name(value, other)` and `value |> Type.name(other)` are all a call of `name` on `value`,
//! so a rule about a function reads them as one.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");
const Ast = parse.AST;

const Finding = @import("Finding.zig");
const Source = @import("Source.zig");
const Tree = @import("Tree.zig");

const Call = @This();

/// The whole call.
node: Tree.Node,

/// The function's name, without its type's.
name: []const u8,

/// The name as it's written: `name` in `value.name()`, and `Type.name` in `Type.name(value)`.
name_region: base.Region,

/// The function as an expression, or null for a method, whose name isn't one.
function: ?Function,

/// The first argument: what a method is called on, and what `|>` passes.
value: Ast.Expr.Idx,

/// The arguments after `value`.
others: []const Ast.Expr.Idx,

pub const Function = struct {
    expression: Ast.Expr.Idx,

    /// What's before the last dot, such as `List` in `List.len`, or null for a name on its own.
    qualifier: ?[]const u8,
};

/// The call an expression is, or null if it isn't one, has nothing to call its function on, or
/// calls something that isn't a name. What's right of `|>` isn't a call by itself: the whole is.
pub fn of(source: *const Source, node: Tree.Node) ?Call {
    const index = switch (node.syntax) {
        .expression => |index| index,
        else => return null,
    };
    if (isPipedTo(source, node)) return null;
    const store = &source.ast.store;
    return switch (store.getExpr(index)) {
        .method_call => |call| .{
            .node = node,
            .name = nameOf(source, call.method_token),
            .name_region = regionOfName(source, call.method_token),
            .function = null,
            .value = call.receiver,
            .others = store.exprSlice(call.args),
        },
        .apply => |apply| {
            const arguments = store.exprSlice(apply.args);
            if (arguments.len == 0) return null;
            return ofFunction(source, apply.@"fn", .{
                .node = node,
                .value = arguments[0],
                .others = arguments[1..],
            });
        },
        .arrow_call => |pipe| {
            const function, const others = switch (store.getExpr(pipe.right)) {
                .apply => |apply| .{ apply.@"fn", store.exprSlice(apply.args) },
                .ident => .{ pipe.right, &.{} },
                else => return null,
            };
            return ofFunction(source, function, .{
                .node = node,
                .value = pipe.left,
                .others = others,
            });
        },
        else => null,
    };
}

/// Whether this calls `name` of the builtin `type_name`, as far as syntax can say. A method is
/// taken for the builtin's by its name alone, as nothing says what type its value has.
pub fn isOf(call: Call, type_name: []const u8, name: []const u8) bool {
    if (!std.mem.eql(u8, call.name, name)) return false;
    const function = call.function orelse return true;
    return std.mem.eql(u8, function.qualifier orelse return false, type_name);
}

/// From the function's name to the end of the call, which is the part a finding is about when the
/// value before it is a long chain.
pub fn regionFromName(call: Call) base.Region {
    return .{ .start = call.name_region.start, .end = call.node.region.end };
}

/// How a call reads as an operator between its value and its other argument.
pub const Operation = struct {
    /// The whole on one line, or null when it takes more or its parts may need parentheses.
    text: ?[]const u8,

    /// What turns the call into the operator. Empty when a comment would be lost, and when there's
    /// no `text` because of the parts.
    edits: []const Finding.Edit,
};

pub const OperationOptions = struct {
    operator: []const u8,

    /// What the operator replaces, when that's more than the call, such as a `?` after it.
    whole: ?Tree.Node = null,
};

/// How a call with one other argument reads as `value operator other`, in parentheses where the
/// place needs them.
pub fn operation(
    call: Call,
    arena: Allocator,
    source: *const Source,
    options: OperationOptions,
) Allocator.Error!Operation {
    const whole = options.whole orelse call.node;
    const other = call.others[0];
    if (!bindsTightly(source, call.value) or !(bindsTightly(source, other) or
        source.ast.store.getExpr(other) == .lambda)) return .{ .text = null, .edits = &.{} };

    const value_region = regionOf(source, call.value);
    const other_region = regionOf(source, other);
    const open, const close = if (needsParentheses(source, whole)) .{ "(", ")" } else .{ "", "" };
    const text = try arena.print("{s}{s} {s} {s}{s}", .{
        open,
        source.textOf(value_region),
        options.operator,
        source.textOf(other_region),
        close,
    });
    const edits = try arena.dupe(Finding.Edit, &.{
        .{
            .region = .{ .start = whole.region.start, .end = value_region.start },
            .replacement = open,
        },
        .{
            .region = .{ .start = value_region.end, .end = other_region.start },
            .replacement = try arena.print(" {s} ", .{options.operator}),
        },
        .{
            .region = .{ .start = other_region.end, .end = whole.region.end },
            .replacement = close,
        },
    });
    return .{
        .text = if (isOneLine(text)) text else null,
        .edits = if (losesComment(source, edits)) &.{} else edits,
    };
}

pub fn isOneLine(text: []const u8) bool {
    return std.mem.findScalar(u8, text, '\n') == null;
}

/// Whether applying edits would drop a comment.
pub fn losesComment(source: *const Source, edits: []const Finding.Edit) bool {
    for (edits) |edit| {
        for (source.comments) |comment| {
            const start = comment.region.start.offset;
            if (edit.region.start.offset <= start and start < edit.region.end.offset) return true;
        }
    }
    return false;
}

/// Whether an expression stays whole with a method call or an operator after it, as names, calls
/// and what's in brackets do.
pub fn bindsTightly(source: *const Source, expression: Ast.Expr.Idx) bool {
    return switch (source.ast.store.getExpr(expression)) {
        .ident,
        .tag,
        .int,
        .frac,
        .typed_int,
        .typed_frac,
        .single_quote,
        .string,
        .typed_string,
        .list,
        .tuple,
        .record,
        .nominal_record,
        .nominal_apply,
        .apply,
        .method_call,
        .field_access,
        .tuple_access,
        .suffix_single_question,
        => true,
        else => false,
    };
}

pub fn regionOf(source: *const Source, expression: Ast.Expr.Idx) base.Region {
    return source.regionOf(source.ast.store.getExpr(expression).to_tokenized_region());
}

/// A name without the dot the tokenizer keeps in front of it.
pub fn nameOf(source: *const Source, token: Ast.Token.Idx) []const u8 {
    return std.mem.trimStart(u8, source.ast.resolve(token), ".");
}

fn regionOfName(source: *const Source, token: Ast.Token.Idx) base.Region {
    const end = source.ast.tokens.resolve(token).end;
    const length: u32 = @intCast(nameOf(source, token).len);
    return .{ .start = .{ .offset = end.offset - length }, .end = end };
}

fn isPipedTo(source: *const Source, node: Tree.Node) bool {
    const parent = source.tree.parentOf(node) orelse return false;
    const pipe = switch (parent.syntax) {
        .expression => |index| switch (source.ast.store.getExpr(index)) {
            .arrow_call => |pipe| pipe,
            else => return false,
        },
        else => return false,
    };
    return pipe.right == node.syntax.expression;
}

const Arguments = struct {
    node: Tree.Node,
    value: Ast.Expr.Idx,
    others: []const Ast.Expr.Idx,
};

fn ofFunction(source: *const Source, function: Ast.Expr.Idx, arguments: Arguments) ?Call {
    const identifier = switch (source.ast.store.getExpr(function)) {
        .ident => |identifier| identifier,
        else => return null,
    };
    const qualifiers = source.ast.store.tokenSlice(identifier.qualifiers);
    const name_region = regionOf(source, function);
    return .{
        .node = arguments.node,
        .name = nameOf(source, identifier.token),
        .name_region = name_region,
        .function = .{
            .expression = function,
            .qualifier = if (qualifiers.len == 0) null else source.textOf(.{
                .start = name_region.start,
                .end = source.ast.tokens.resolve(qualifiers[qualifiers.len - 1]).end,
            }),
        },
        .value = arguments.value,
        .others = arguments.others,
    };
}

/// Whether an operator with a lambda or a name after it has to be in parentheses to take the place
/// of `node`. It stands by itself where the place ends it, as a comma or a line break does.
fn needsParentheses(source: *const Source, node: Tree.Node) bool {
    const parent = source.tree.parentOf(node) orelse return true;
    const store = &source.ast.store;
    return switch (parent.syntax) {
        .statement => |index| switch (store.getStatement(index)) {
            .decl, .@"var", .expr, .@"return" => false,
            else => true,
        },
        .expression => |index| switch (store.getExpr(index)) {
            .lambda, .list, .tuple => false,
            .apply => |apply| apply.@"fn" == node.syntax.expression,
            .method_call => |call| call.receiver == node.syntax.expression,
            .record => |record| if (record.ext) |extended|
                extended == node.syntax.expression
            else
                false,
            .if_then_else => |branches| branches.condition == node.syntax.expression,
            .match => |match| for (store.matchBranchSlice(match.branches)) |branch| {
                if (store.getBranch(branch).body == node.syntax.expression) break false;
            } else true,
            else => true,
        },
        else => true,
    };
}

/// Writes every call in `text` as `qualifier name value others…`, one to a line.
fn expectCalls(text: []const u8, expected: []const u8) !void {
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    try std.testing.expect(!source.hasSyntaxErrors());

    var found: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer found.deinit();
    for (source.tree.nodes) |node| {
        const call = of(&source, node) orelse continue;
        const qualifier = if (call.function) |function| function.qualifier orelse "-" else ".";
        try found.writer.print("{s} {s} {s}", .{
            qualifier,
            call.name,
            source.textOf(regionOf(&source, call.value)),
        });
        for (call.others) |other| {
            try found.writer.print(" {s}", .{source.textOf(regionOf(&source, other))});
        }
        try found.writer.writeByte('\n');
    }
    try std.testing.expectEqualStrings(expected, found.written());
}

test "a method, a function and a pipe are a call of a name on a value" {
    try expectCalls(
        \\method = items.map(next).len()
        \\function = List.map(items, next)
        \\own = double(item)
        \\deep = Other.List.map(items, next)
        \\piped = items |> List.map(next) |> List.len
        \\
    ,
        \\. len items.map(next)
        \\. map items next
        \\List map items next
        \\- double item
        \\Other.List map items next
        \\List len items |> List.map(next)
        \\List map items next
        \\
    );
}

test "what has no name or no value isn't a call of one on the other" {
    try expectCalls(
        \\made = new()
        \\tagged = Ok(item)
        \\held = (item.run)(item)
        \\reference = List.len
        \\reversed = item |> other.join(last)
        \\
    , "");
}

test "a name starts after its dot, and after its type's name" {
    const text = "method = items.len()\nfunction = List.len(items)\n";
    var source: Source = try .init(std.testing.allocator, "Example.roc", text);
    defer source.deinit(std.testing.allocator);
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(std.testing.allocator);
    for (source.tree.nodes) |node| {
        const call = of(&source, node) orelse continue;
        try names.append(std.testing.allocator, source.textOf(call.name_region));
        try names.append(std.testing.allocator, source.textOf(call.regionFromName()));
    }
    const expected = [_][]const u8{ "len", "len()", "List.len", "List.len(items)" };
    for (expected, names.items) |wanted, name| try std.testing.expectEqualStrings(wanted, name);
    try std.testing.expectEqual(expected.len, names.items.len);
}
