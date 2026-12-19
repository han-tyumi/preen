//! The definitions, types and tests at a file's top level or in a type's block, in order, with
//! which of them use which, and what each is for.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");
const Ast = parse.AST;

const binding = @import("binding.zig");
const Source = @import("Source.zig");

units: []const Unit,

/// Sorted by what's used, then by what uses it.
uses: []const Use,

const Scope = @This();

/// A definition, a type or a test, with the annotation above it.
pub const Unit = struct {
    kind: Kind,

    /// Null for a test, and for a definition that takes a value apart.
    name: ?Ast.Token.Idx,
    region: base.Region,

    /// How many tests start above it, or with it.
    tests_above: usize,

    /// Whether something other than a test is known to use it.
    is_code: bool,

    const Kind = enum { value, type, @"test" };
};

/// One unit that refers to another, by where they are in `units`.
pub const Use = struct {
    used: usize,
    user: usize,

    fn isBefore(_: void, first: Use, second: Use) bool {
        if (first.used != second.used) return first.used < second.used;
        return first.user < second.user;
    }
};

pub const Place = struct {
    statements: Ast.Statement.Span,

    /// The type whose block this is, or null for the top level.
    block: ?Ast.Statement.Idx,
};

pub const InitOptions = struct { references: []const binding.Reference, place: Place };

/// Reads one place of a file. `references` are all of the file's, as `binding.references` gives.
pub fn init(
    arena: Allocator,
    source: *const Source,
    options: InitOptions,
) Allocator.Error!Scope {
    const ast = source.ast;
    var units: std.ArrayList(Unit) = .empty;
    var positions: std.AutoHashMapUnmanaged(Ast.Statement.Idx, usize) = .empty;
    var tests: usize = 0;
    var above: ?Ast.Statement = null;
    for (ast.store.statementSlice(options.place.statements)) |index| {
        const statement = ast.store.getStatement(index);
        defer above = statement;
        const kind: Unit.Kind = switch (statement) {
            .decl => .value,
            .type_decl => .type,
            .expect => .@"test",
            else => continue,
        };
        if (kind == .@"test") tests += 1;
        const annotation = if (above) |previous|
            if (source.tree.isAnnotatedBy(statement, previous)) previous else null
        else
            null;
        const start = annotation orelse statement;
        try positions.put(arena, index, units.items.len);
        try units.append(arena, .{
            .kind = kind,
            .name = source.tree.nameOf(start),
            .region = .{
                .start = source.regionOf(start.to_tokenized_region()).start,
                .end = source.regionOf(statement.to_tokenized_region()).end,
            },
            .tests_above = tests,
            .is_code = false,
        });
    }

    var uses: std.ArrayList(Use) = .empty;
    for (options.references) |reference| {
        if (reference.target.block != options.place.block) continue;
        const used = positions.get(reference.target.statement) orelse continue;
        const user = unitAt(units.items, reference.region) orelse continue;
        if (used != user) try uses.append(arena, .{ .used = used, .user = user });
    }
    std.mem.sort(Use, uses.items, {}, Use.isBefore);

    // What's in a type's block is for whoever uses the type, and not only for tests.
    const is_all_code = options.place.block != null or tests == 0;
    for (units.items) |*unit| unit.is_code = is_all_code or isEntry(source, unit.*);
    if (!is_all_code) markCode(units.items, uses.items);
    return .{ .units = units.items, .uses = uses.items };
}

pub fn usesOf(scope: Scope, index: usize) []const Use {
    const start = std.sort.partitionPoint(Use, scope.uses, index, isOfEarlier);
    const end = std.sort.partitionPoint(Use, scope.uses, index + 1, isOfEarlier);
    return scope.uses[start..end];
}

fn isOfEarlier(index: usize, use: Use) bool {
    return use.used < index;
}

/// Marks everything that code uses as code too.
fn markCode(units: []Unit, uses: []const Use) void {
    var has_changed = true;
    while (has_changed) {
        has_changed = false;
        for (uses) |use| {
            if (!units[use.user].is_code or units[use.used].is_code) continue;
            units[use.used].is_code = true;
            has_changed = true;
        }
    }
}

/// Whether other files or the platform can use a top-level definition or type: the type that's
/// named as the file is, `main!`, and what the file's header names.
fn isEntry(source: *const Source, unit: Unit) bool {
    const ast = source.ast;
    const name = ast.resolve(unit.name orelse return false);
    const module_name = std.Io.Dir.path.stem(source.path);
    if (unit.kind == .type and std.mem.eql(u8, name, module_name)) return true;
    if (std.mem.eql(u8, name, "main!")) return true;
    const header = ast.store.getHeader(ast.store.getFile().header);
    switch (header) {
        .app, .module, .package, .platform, .hosted => {},
        .type_module, .default_app, .malformed => return false,
    }
    const region = header.to_tokenized_region();
    for (region.start..region.end) |token| {
        if (std.mem.eql(u8, ast.resolve(@intCast(token)), name)) return true;
    }
    return false;
}

fn unitAt(units: []const Unit, region: base.Region) ?usize {
    const after = std.sort.partitionPoint(Unit, units, region.start.offset, startsBy);
    if (after == 0 or units[after - 1].region.end.offset < region.end.offset) return null;
    return after - 1;
}

fn startsBy(offset: u32, unit: Unit) bool {
    return unit.region.start.offset <= offset;
}
