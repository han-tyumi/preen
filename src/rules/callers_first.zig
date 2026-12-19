//! A definition comes after the definitions that use it, at the top level and in a type's block.

const std = @import("std");
const Allocator = std.mem.Allocator;

const binding = @import("../binding.zig");
const Rule = @import("../Rule.zig");
const Scope = @import("../Scope.zig");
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
    \\below it, as `tests-last` asks. That rule, and not this one, finds what only `expect`s use
    \\when it's above the code.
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

fn checkScope(
    pass: *Rule.Pass,
    references: []const binding.Reference,
    place: Scope.Place,
) Allocator.Error!void {
    const ast = pass.source.ast;
    const scope: Scope = try .init(pass.arena, pass.source, .{
        .references = references,
        .place = place,
    });
    for (scope.units, 0..) |unit, index| {
        const name = unit.name orelse continue;
        if (unit.kind != .value) continue;
        const user = try firstMisplacedUserOf(pass.arena, scope, index) orelse continue;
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

/// The first unit below a definition that the definition has to be below instead. One with no
/// name isn't one: a test comes after what it tests, and a message can't name the rest.
fn firstMisplacedUserOf(
    arena: Allocator,
    scope: Scope,
    index: usize,
) Allocator.Error!?usize {
    for (scope.usesOf(index)) |use| {
        const user = scope.units[use.user];
        if (use.user < index or user.name == null) continue;
        if (!isPlacedBy(scope, use)) continue;
        if (!try isMutual(arena, scope, use)) return use.user;
    }
    return null;
}

/// Whether the place of what's used depends on where its user is. What only tests use goes above
/// the first test that needs it, which is below the code and the other tests' part of the file.
fn isPlacedBy(scope: Scope, use: Scope.Use) bool {
    const definition = scope.units[use.used];
    const other = scope.units[use.user];
    if (!other.role.isCode()) {
        return !definition.role.isCode() and definition.tests_above == other.tests_above;
    }
    if (definition.tests_above > 0 or other.tests_above == 0) return true;

    // Below the tests is no place for what the code above them uses, so it's the user that moves.
    return for (scope.usesOf(use.used)) |any| {
        if (scope.units[any.user].tests_above == 0) break false;
    } else true;
}

/// Whether what's used also uses its user, by itself or through others, so that no order has every
/// one of them below what uses it.
fn isMutual(arena: Allocator, scope: Scope, use: Scope.Use) Allocator.Error!bool {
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

/// Fails unless this rule and `tests-last` find exactly what's expected of each in one file.
fn expectBoth(
    roc: []const u8,
    expected: struct { callers_first: []const u8 = "", tests_last: []const u8 = "" },
) !void {
    try expectFindings(&rule, roc, expected.callers_first);
    try expectFindings(&tests_last.rule, roc, expected.tests_last);
}

test "a file that's right for tests-last can be right for this rule, and the other way around" {
    try expectBoth(
        \\Example :: [].{
        \\    total = |prices| prices.map(with_fee).sum()
        \\}
        \\
        \\with_fee = |price| price + fee
        \\
        \\fee = 2
        \\
        \\cart = |count| List.repeat(price_of_one, count)
        \\
        \\price_of_one = fee * 2
        \\
        \\expect Example.total(cart(1)) == 6
        \\
        \\full_cart = cart(9)
        \\
        \\expect Example.total(full_cart) == 54
        \\
    , .{});

    // What only tests use is out of place for both, each for its own reason.
    try expectBoth(
        \\price_of_one = fee * 2
        \\
        \\cart = |count| List.repeat(price_of_one, count)
        \\
        \\Example :: [].{
        \\    total = |prices| prices.map(with_fee).sum()
        \\}
        \\
        \\with_fee = |price| price + fee
        \\
        \\fee = 2
        \\
        \\expect Example.total(cart(1)) == 6
        \\
    , .{
        .callers_first =
        \\1:1: `price_of_one` goes below `cart`, which uses it
        \\
        ,
        .tests_last =
        \\1:1: only the tests use `price_of_one`, so it goes below the code
        \\3:1: only the tests use `cart`, so it goes below the code
        \\
        ,
    });

    // The code is out of place, and goes above both the tests and what it uses.
    try expectBoth(
        \\fee = 2
        \\
        \\expect with_fee(1) == 3
        \\
        \\with_fee = |price| price + fee
        \\
        \\Example :: [].{
        \\    total = |prices| prices.map(with_fee).sum()
        \\}
        \\
    , .{
        .callers_first =
        \\1:1: `fee` goes below `with_fee`, which uses it
        \\5:1: `with_fee` goes below `Example`, which uses it
        \\
        ,
        .tests_last =
        \\5:1: what the file exposes uses `with_fee`, so it goes above the tests too
        \\7:1: the file exposes `Example`, so it goes above the tests
        \\
        ,
    });
}

test "what the code above the tests uses isn't sent below them, where tests-last finds it" {
    try expectBoth(
        \\app [first_price, main!] { pf: platform "main.roc" }
        \\
        \\first_price = || fee
        \\
        \\fee = 2
        \\
        \\expect first_price() == 2
        \\
        \\main! = |_| fee
        \\
    , .{
        .tests_last =
        \\9:1: the file exposes `main!`, so it goes above the tests
        \\
        ,
    });
    try expectBoth(
        \\app [first_price, main!] { pf: platform "main.roc" }
        \\
        \\first_price = || fee
        \\
        \\expect first_price() == 2
        \\
        \\main! = |_| fee
        \\
        \\fee = 2
        \\
    , .{
        .tests_last =
        \\7:1: the file exposes `main!`, so it goes above the tests
        \\9:1: the code above the tests uses `fee`, so it goes above them too
        \\
        ,
    });
    try expectBoth(
        \\app [first_price, main!] { pf: platform "main.roc" }
        \\
        \\first_price = || fee
        \\
        \\main! = |_| fee
        \\
        \\fee = 2
        \\
        \\expect first_price() == 2
        \\
    , .{});
}
