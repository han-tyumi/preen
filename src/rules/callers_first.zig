//! A definition comes after the definitions that use it, at the top level and in a type's block.

const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");
const Ast = parse.AST;

const binding = @import("../binding.zig");
const Rule = @import("../Rule.zig");
const Source = @import("../Source.zig");
const expectFindings = @import("../testing.zig").expectFindings;
const tests_last = @import("tests_last.zig");

pub const rule: Rule = .{
    .name = "callers-first",
    .summary = "A definition comes after the ones that use it, in a file and in a type's block",
    .explanation =
    \\Roc reads a file's definitions in any order, and those in a type's block too. So what matters
    \\most can come first, with what it's made of below:
    \\
    \\    total = |prices| prices.map(with_tax).sum()   # This
    \\
    \\    with_tax = |price| price + price / tax_divisor
    \\
    \\    tax_divisor = 5
    \\
    \\Not `with_tax` above `total`, or `tax_divisor` above `with_tax`. Definitions that use each
    \\other can be in any order, and so can types.
    \\
    \\What only `expect`s use goes above the first one that needs it, so it's in order with the rest
    \\that's between the same two `expect`s. What the code above the first `expect` uses isn't sent
    \\below it, as `tests-last` asks.
    \\
    \\A method called on a value isn't seen as a use, as nothing says what type the value has.
    ,
    .origin = Rule.own_choice,
    .is_default = false,
    .check = check,
};

fn check(pass: *Rule.Pass) Allocator.Error!void {
    const store = &pass.source.ast.store;
    const references = try binding.references(pass.arena, pass.source);
    try checkScope(pass, references, .{ .statements = store.getFile().statements, .block = null });
    var statements = pass.source.tree.every(.statement);
    while (statements.next()) |statement| switch (statement.value) {
        .type_decl => |declaration| if (declaration.associated) |associated| {
            try checkScope(pass, references, .{
                .statements = associated.statements,
                .block = statement.node.syntax.statement,
            });
        },
        else => {},
    };
}

const Place = struct {
    statements: Ast.Statement.Span,

    /// The type whose block this is, or null for the top level.
    block: ?Ast.Statement.Idx,
};

fn checkScope(
    pass: *Rule.Pass,
    references: []const binding.Reference,
    place: Place,
) Allocator.Error!void {
    const ast = pass.source.ast;
    const scope: Scope = try .init(pass.arena, pass.source, .{
        .references = references,
        .place = place,
    });
    for (scope.units, 0..) |unit, index| {
        const name = unit.name orelse continue;
        if (unit.kind != .value) continue;
        const user = try scope.firstMisplacedUserOf(pass.arena, index) orelse continue;
        try pass.report(
            ast.tokens.resolve(name),
            try pass.arena.print("`{s}` goes below `{s}`, which uses it", .{
                ast.resolve(name),
                ast.resolve(scope.units[user].name.?),
            }),
            .{},
        );
    }
}

/// A definition, a type or a test, with the annotation above it.
const Unit = struct {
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

/// One unit that refers to another, by where they are in `Scope.units`.
const Use = struct {
    used: usize,
    user: usize,

    fn isBefore(_: void, first: Use, second: Use) bool {
        if (first.used != second.used) return first.used < second.used;
        return first.user < second.user;
    }
};

/// What's at the top level or in one type's block, in the order of the file.
const Scope = struct {
    units: []const Unit,

    /// Sorted by what's used, then by what uses it.
    uses: []const Use,

    const InitOptions = struct { references: []const binding.Reference, place: Place };

    fn init(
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

    /// The first unit below a definition that the definition has to be below instead. One with no
    /// name isn't one: a test comes after what it tests, and a message can't name the rest.
    fn firstMisplacedUserOf(
        scope: Scope,
        arena: Allocator,
        index: usize,
    ) Allocator.Error!?usize {
        for (scope.usesOf(index)) |use| {
            const user = scope.units[use.user];
            if (use.user < index or user.name == null) continue;
            if (!scope.isPlacedBy(index, use.user)) continue;
            if (!try scope.isMutual(arena, use)) return use.user;
        }
        return null;
    }

    /// Whether a definition's place depends on where `user` is. What only tests use goes above the
    /// first test that needs it, which is below the code and the other tests' part of the file.
    fn isPlacedBy(scope: Scope, index: usize, user: usize) bool {
        const definition = scope.units[index];
        const other = scope.units[user];
        if (!other.is_code) {
            return !definition.is_code and definition.tests_above == other.tests_above;
        }
        if (definition.tests_above > 0 or other.tests_above == 0) return true;

        // Below the tests is no place for what the code above them uses, so it's `user` that moves.
        return for (scope.usesOf(index)) |use| {
            if (scope.units[use.user].tests_above == 0) break false;
        } else true;
    }

    /// Whether what `use.used` is also uses `use.user`, by itself or through others, so that no
    /// order has every one of them below what uses it.
    fn isMutual(scope: Scope, arena: Allocator, use: Use) Allocator.Error!bool {
        const is_seen = try arena.alloc(bool, scope.units.len);
        @memset(is_seen, false);
        var pending: std.ArrayList(usize) = .empty;
        try pending.append(arena, use.user);
        while (pending.pop()) |index| {
            if (index == use.used) return true;

            // A type can be anywhere, so it isn't a part of what has an order.
            if (is_seen[index] or scope.units[index].kind == .type) continue;
            is_seen[index] = true;
            for (scope.usesOf(index)) |above| try pending.append(arena, above.user);
        }
        return false;
    }

    fn usesOf(scope: Scope, index: usize) []const Use {
        const start = std.sort.partitionPoint(Use, scope.uses, index, isOfEarlier);
        const end = std.sort.partitionPoint(Use, scope.uses, index + 1, isOfEarlier);
        return scope.uses[start..end];
    }

    fn isOfEarlier(index: usize, use: Use) bool {
        return use.used < index;
    }
};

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

test "a definition above one that uses it is found, with the first that does" {
    try expectFindings(&rule,
        \\tax_divisor = 5
        \\
        \\## The price that's paid.
        \\with_tax : U64 -> U64
        \\with_tax = |price| price + price / tax_divisor
        \\
        \\total : List(U64) -> U64
        \\total = |prices| prices.map(with_tax).sum()
        \\
        \\receipt! : List(U64) => {}
        \\receipt! = |prices| show!("Sum: ${total(prices).to_str()}, less ${with_tax(0).to_str()}")
        \\
        \\show! : Str => {}
        \\show! = |_| {}
        \\
    ,
        \\1:1: `tax_divisor` goes below `with_tax`, which uses it
        \\4:1: `with_tax` goes below `total`, which uses it
        \\7:1: `total` goes below `receipt!`, which uses it
        \\
    );
    try expectFindings(&rule,
        \\show! = |_| {}
        \\
        \\currency = "kr"
        \\
        \\shown = |price| price
        \\
        \\(cheap, dear) = (shown(1), shown(9))
        \\
        \\receipt! = |price| show!({ currency, price: price |> shown })
        \\
    ,
        \\1:1: `show!` goes below `receipt!`, which uses it
        \\3:1: `currency` goes below `receipt!`, which uses it
        \\5:1: `shown` goes below `receipt!`, which uses it
        \\
    );
}

test "a type's block is in order too, by plain names and by the type's" {
    try expectFindings(&rule,
        \\shelf_size = 8
        \\
        \\Example := { items : List(Str) }.{
        \\    count : Example -> U64
        \\    count = |shop| shop.items.len()
        \\
        \\    room : Example -> U64
        \\    room = |shop| shelf_size - Example.count(shop)
        \\
        \\    is_full = |shop| room(shop) == 0
        \\
        \\    Shelf := [Low, High].{
        \\        height = |_| top
        \\        top = 3
        \\        widest = Shelf.width
        \\        width = Example.Shelf.height(Low)
        \\        tallest = Example.Shelf.width
        \\    }
        \\
        \\    tallest = top
        \\    top = Shelf.width
        \\}
        \\
    ,
        \\1:1: `shelf_size` goes below `Example`, which uses it
        \\4:2: `count` goes below `room`, which uses it
        \\7:2: `room` goes below `is_full`, which uses it
        \\13:3: `height` goes below `width`, which uses it
        \\16:3: `width` goes below `tallest`, which uses it
        \\
    );
}

test "a test in a type's block leaves what's around it in order" {
    try expectFindings(&rule,
        \\Example :: [].{
        \\    with_tax = |price| price + 1
        \\
        \\    expect with_tax(1) == 2
        \\
        \\    total = |prices| prices.map(with_tax).sum()
        \\
        \\    rounded = |price| price
        \\
        \\    expect rounded(1) == 1
        \\}
        \\
    ,
        \\2:2: `with_tax` goes below `total`, which uses it
        \\
    );
}

test "definitions below what uses them, types, and lone annotations are fine" {
    try expectFindings(&rule,
        \\Price : U64
        \\
        \\Example :: [].{
        \\    Cart := List(Price)
        \\
        \\    total : Cart -> Price
        \\    total = |Cart.(prices)| prices.map(Example.with_tax).sum()
        \\
        \\    with_tax : Price -> Price
        \\    with_tax = |price| price + price / tax_divisor
        \\
        \\    print! : Str => {}
        \\    greeting = "Hi"
        \\    print_all! = |lines| lines.for_each!(print!)
        \\}
        \\
        \\tax_divisor : Price
        \\tax_divisor = 5
        \\
    , "");
}

test "definitions that use each other, straight or through others, are fine" {
    try expectFindings(&rule,
        \\is_even = |count| if (count == 0) True else is_odd(count - 1)
        \\
        \\is_odd = |count| if (count == 0) False else is_even(count - 1)
        \\
        \\first = |count| second(count)
        \\
        \\second = |count| third(count)
        \\
        \\third = |count| if (count == 0) 0 else first(count - 1)
        \\
    , "");

    // A type can be anywhere, so what it uses goes below it even if that uses the type back.
    try expectFindings(&rule,
        \\empty = Example.{ items: [] }
        \\
        \\Example := { items : List(Str) }.{
        \\    cleared = |_| empty
        \\}
        \\
    ,
        \\1:1: `empty` goes below `Example`, which uses it
        \\
    );
}

test "a field, a method, a tag or text with a definition's name isn't a use" {
    try expectFindings(&rule,
        \\count = |items| items.len()
        \\
        \\label = "a"
        \\
        \\Example := { label : Str }.{
        \\    size = |shop| shop.count() + shop.parts.count
        \\    named = |shop| { label: shop.label, text: "label" }
        \\    describe = |shop| shop.size()
        \\}
        \\
    , "");
}

test "a name that the code binds for itself isn't a use" {
    try expectFindings(&rule,
        \\price = 1
        \\
        \\limit = 10
        \\
        \\doubled = |price| price * 2
        \\
        \\cheapest = |prices| match prices {
        \\    [price, ..] => price
        \\    [] => 0
        \\}
        \\
        \\largest = |prices| {
        \\    limit = prices.len()
        \\    limit
        \\}
        \\
        \\Example :: [].{
        \\    limit = 3
        \\    half = limit / 2
        \\}
        \\
    ,
        \\18:2: `limit` goes below `half`, which uses it
        \\
    );
}

test "what only tests use is in order with the rest before the same test" {
    try expectFindings(&rule,
        \\Example :: [].{
        \\    total = |prices| prices.map(with_tax).sum()
        \\}
        \\
        \\with_tax = |price| price + fee
        \\
        \\fee = 2
        \\
        \\## Only tests use this, so it's below the code and what that uses.
        \\cart = |count| List.repeat(fee, count)
        \\
        \\expect Example.total(cart(1)) == 4
        \\
        \\full_cart = cart(9)
        \\
        \\expect Example.total(full_cart) == 36
        \\
    , "");
    try expectFindings(&rule,
        \\Example :: [].{
        \\    total = |prices| prices.sum()
        \\}
        \\
        \\fee = 2
        \\
        \\cart = |count| List.repeat(fee, count)
        \\
        \\expect Example.total(cart(1)) == 2
        \\
        \\Sample :: [].{
        \\    sizes = [cart(1), cart(2)]
        \\}
        \\
        \\expect Sample.sizes.map(Example.total) == [2, 4]
        \\
    ,
        \\5:1: `fee` goes below `cart`, which uses it
        \\
    );
}

test "code below a test still comes before what it uses" {
    try expectFindings(&rule,
        \\fee = 2
        \\
        \\expect fee == 2
        \\
        \\main! = |_| show!(fee)
        \\
        \\show! = |_| {}
        \\
    ,
        \\1:1: `fee` goes below `main!`, which uses it
        \\
    );
    try expectFindings(&rule,
        \\app [Model, update] { pf: platform "main.roc" }
        \\
        \\fee = 2
        \\
        \\expect fee == 2
        \\
        \\update = |_| with_fee(1)
        \\
        \\with_fee = |price| price + fee
        \\
    ,
        \\3:1: `fee` goes below `with_fee`, which uses it
        \\
    );
}

test "what the code above the tests uses isn't sent below them, where tests-last finds it" {
    const above =
        \\first_price = || fee
        \\
        \\fee = 2
        \\
        \\expect first_price() == 2
        \\
        \\main! = |_| fee
        \\
    ;
    const below =
        \\first_price = || fee
        \\
        \\expect first_price() == 2
        \\
        \\main! = |_| fee
        \\
        \\fee = 2
        \\
    ;
    try expectFindings(&rule, above, "");
    try expectFindings(&tests_last.rule, above, "");
    try expectFindings(&rule, below, "");
    try expectFindings(
        &tests_last.rule,
        below,
        "7:1: the code above the tests uses `fee`, so it goes above them too\n",
    );
}
