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

/// A definition with the annotation above it, a type, a test, or an annotation with no definition.
pub const Unit = struct {
    kind: Kind,

    /// Null for a test, and for a definition that takes a value apart.
    name: ?Ast.Token.Idx,
    region: base.Region,

    /// How many tests start above it, or with it.
    tests_above: usize,

    role: Role,

    const Kind = enum { value, type, annotation, @"test" };
};

/// What a unit is for.
pub const Role = enum {
    /// Other files or the platform can use it.
    exposed,

    /// What's exposed uses it, by itself or through others.
    internal,

    /// It's a test, or tests use it, by themselves or through others, and nothing else does.
    for_tests,

    /// Nothing is known to use it, or what does is unknown itself.
    unknown,

    pub fn isCode(role: Role) bool {
        return switch (role) {
            .exposed, .internal => true,
            .for_tests, .unknown => false,
        };
    }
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
    var annotation: ?Ast.Statement = null;
    const statements = ast.store.statementSlice(options.place.statements);
    for (statements, 1..) |index, next| {
        const statement = ast.store.getStatement(index);
        const start = annotation orelse statement;
        annotation = null;
        const kind: Unit.Kind = switch (statement) {
            .decl => .value,
            .type_decl => .type,
            .type_anno => .annotation,
            .expect => .@"test",
            else => continue,
        };
        if (next < statements.len) {
            const below = ast.store.getStatement(statements[next]);
            if (source.tree.isAnnotatedBy(below, statement)) {
                annotation = statement;
                continue;
            }
        }
        if (kind == .@"test") tests += 1;
        try positions.put(arena, index, units.items.len);
        try units.append(arena, .{
            .kind = kind,
            .name = source.tree.nameOf(start),
            .region = .{
                .start = source.regionOf(start.to_tokenized_region()).start,
                .end = source.regionOf(statement.to_tokenized_region()).end,
            },
            .tests_above = tests,
            .role = if (kind == .@"test") .for_tests else .unknown,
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
    for (units.items) |*unit| {
        if (is_all_code or isExposed(source, unit.*)) unit.role = .exposed;
    }
    spread(units.items, uses.items, .internal);
    spread(units.items, uses.items, .for_tests);
    spread(units.items, uses.items, .unknown);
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

/// Gives a role to what the units that pass it on use, and to what that uses. Code goes first, then
/// tests. What may or may not be code goes last: what it uses isn't known to be only for tests.
fn spread(units: []Unit, uses: []const Use, role: Role) void {
    var has_changed = true;
    while (has_changed) {
        has_changed = false;
        for (uses) |use| {
            const user = units[use.user].role;
            const used = units[use.used].role;
            const is_passed_on = switch (role) {
                .exposed, .internal => user.isCode() and used == .unknown,
                .for_tests => user == .for_tests and used == .unknown,
                .unknown => user == .unknown and used == .for_tests,
            };
            if (!is_passed_on) continue;
            units[use.used].role = role;
            has_changed = true;
        }
    }
}

/// Whether other files or the platform can use a top-level definition or type. A file with no
/// header is a type module or an app: it exposes the type that has its name, or its `main!`.
fn isExposed(source: *const Source, unit: Unit) bool {
    const ast = source.ast;
    const store = &ast.store;
    const name = ast.resolve(unit.name orelse return false);
    switch (store.getHeader(store.getFile().header)) {
        .type_module, .default_app, .malformed => {
            if (std.mem.eql(u8, name, "main!")) return true;
            const module_name = std.Io.Dir.path.stem(source.path);
            return unit.kind == .type and std.mem.eql(u8, name, module_name);
        },
        .app => |app| return isNamedIn(ast, store.getCollection(app.provides).region, name),
        inline .module, .package, .hosted => |header| {
            return isNamedIn(ast, store.getCollection(header.exposes).region, name);
        },
        .platform => |platform| {
            for ([_]Ast.SymbolMapEntry.Span{ platform.provides, platform.hosted }) |span| {
                for (store.symbolMapEntrySlice(span)) |index| {
                    const entry = store.getSymbolMapEntry(index);
                    const token = entry.module orelse entry.func;
                    if (std.mem.eql(u8, ast.resolve(token), name)) return true;
                }
            }

            // What the app has to provide is the app's, but its type can be one of this file's.
            if (unit.kind != .type) return false;
            for (store.requiresEntrySlice(platform.requires_entries)) |index| {
                const required = store.getTypeAnno(store.getRequiresEntry(index).type_anno);
                if (isNamedIn(ast, required.to_tokenized_region(), name)) return true;
            }
            return isNamedIn(ast, store.getCollection(platform.exposes).region, name);
        },
    }
}

fn isNamedIn(ast: *const Ast, region: Ast.TokenizedRegion, name: []const u8) bool {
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

/// Fails unless the units at the top level of `roc` are what `expected` says, one `name: role` for
/// each that has a name.
fn expectRoles(path: []const u8, roc: []const u8, expected: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source: Source = try .init(arena.allocator(), path, roc);
    try std.testing.expect(!source.hasSyntaxErrors());
    const scope: Scope = try .init(arena.allocator(), &source, .{
        .references = try binding.references(arena.allocator(), &source),
        .place = .{ .statements = source.ast.store.getFile().statements, .block = null },
    });

    var found: std.Io.Writer.Allocating = .init(arena.allocator());
    for (scope.units) |unit| try found.writer.print("{s}: {t}\n", .{
        source.ast.resolve(unit.name orelse continue),
        unit.role,
    });
    try std.testing.expectEqualStrings(expected, found.written());
}

test "a type module exposes only the type with its name, and an app with no header its `main!`" {
    const roc =
        \\Shop :: [].{
        \\    count = size
        \\}
        \\
        \\Shelf :: [].{
        \\    count = 1
        \\}
        \\
        \\size = 2
        \\
        \\shelf = 3
        \\
        \\main! = |_| {}
        \\
        \\expect size == 2
        \\
    ;
    try expectRoles("folder/Shop.roc", roc,
        \\Shop: exposed
        \\Shelf: unknown
        \\size: internal
        \\shelf: unknown
        \\main!: exposed
        \\
    );
    try expectRoles("shelf.roc", roc,
        \\Shop: unknown
        \\Shelf: unknown
        \\size: unknown
        \\shelf: unknown
        \\main!: exposed
        \\
    );
}

test "a file with a header exposes what that lists, and not a package or a field it names" {
    try expectRoles("Shop.roc",
        \\app [Model, update] { json: "json.roc", pf: platform "main.roc" }
        \\
        \\Model : Shelf
        \\
        \\Shelf : U64
        \\
        \\Shop :: [].{}
        \\
        \\json = 1
        \\
        \\update = |model| model
        \\
        \\main! = |_| {}
        \\
        \\expect json == 1
        \\
    ,
        \\Model: exposed
        \\Shelf: internal
        \\Shop: unknown
        \\json: for_tests
        \\update: exposed
        \\main!: unknown
        \\
    );
    try expectRoles("main.roc",
        \\platform ""
        \\    requires {
        \\        [Model : model] for program : { size : Size, init : model }
        \\    }
        \\    exposes [Shown]
        \\    packages { json: "json.roc" }
        \\    provides { "roc_main": run! }
        \\    hosted { "roc_line": Host.line!, "roc_stop": stop! }
        \\
        \\Size : U64
        \\
        \\Shown :: [].{}
        \\
        \\Host :: [].{
        \\    line! : Str => {}
        \\}
        \\
        \\run! = || helper
        \\
        \\helper = {}
        \\
        \\stop! : Reason => {}
        \\
        \\Reason : Str
        \\
        \\init = 1
        \\
        \\json = 1
        \\
        \\expect json == init
        \\
    ,
        \\Size: exposed
        \\Shown: exposed
        \\Host: exposed
        \\run!: exposed
        \\helper: internal
        \\stop!: exposed
        \\Reason: internal
        \\init: for_tests
        \\json: for_tests
        \\
    );
    try expectRoles("main.roc",
        \\package [Shop] { json: "json.roc" }
        \\
        \\Shop :: [].{}
        \\
        \\json = 1
        \\
        \\expect json == 1
        \\
    ,
        \\Shop: exposed
        \\json: for_tests
        \\
    );
}
