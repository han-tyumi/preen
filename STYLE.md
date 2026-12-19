# Writing preen

How the code in this repository is written, so that it reads the way Zig's own authors write Zig,
and so that every rule preen has is one a Roc project can trust. Each rule here gives what to write,
what not to, and where it comes from. Rules marked **Checked** are held by `mise run check`. The
rest are for writing and review. Code that doesn't meet a rule yet is no reason to copy it.

## Sources

A rule follows what the language's own documents recommend, for the versions this repository pins.
Where they don't say, it follows what most of the language's authors' code does. Only where both
are silent or split is a rule the owner's choice, marked **Ours** with the reason.

- **Zig 0.17.1.** `langref` is `doc/langref.html` in `mise where zig`, which is
  [the language reference](https://ziglang.org/documentation/0.17.1/). Its Style Guide section is
  the one the Zig project points to. `std` is `lib/std/`, also
  [online](https://codeberg.org/ziglang/zig/src/tag/0.17.1/lib/std).
- **Roc 0.1.0.** The compiler is the `roc` package that `build.zig.zon` pins, which is
  [roc-lang/roc at 0.1.0](https://github.com/roc-lang/roc/tree/0.1.0). `zig build` unpacks its
  `src/` under `zig-pkg/`, where `Builtin` is `src/build/roc/Builtin.roc`, the standard library in
  Roc. Its `langref` is [`docs/langref/`](https://github.com/roc-lang/roc/tree/0.1.0/docs/langref),
  which the package leaves out. Roc changed a lot before 0.1.0, so older examples and guides are often
  wrong.

## Rules

### A rule checks one convention, and says where it comes from

A rule has a name, one line saying what it asks for, an explanation with an example of what to
write and what not to, and its origin: the section of Roc's langref or the place in `Builtin`
that asks for it. A rule that Roc doesn't ask for says that it's a project's own choice.

A mistake on every project isn't a rule either. It belongs in `roc check`, so propose it to Roc.

Source: **Ours**. `roc check` reaches every project, and a linter only the ones that run it.
**Checked** for a summary, an explanation and an origin on each rule.

### A rule is named for what it's about

A rule's name is the thing it has a view on, in `kebab-case`, as a noun: `void-module`,
`import-order`, `comment-full-stop`. It isn't named for the mistake, and has no `no-` or `use-` in
front, so the name reads the same whether the rule is being turned on, turned off or explained.

```
--rule=import-order   This
--rule=no-unsorted-imports   Not this
```

Source: **Ours**. Flags in `kebab-case` are as the `roc` command line has them.
**Checked** for `kebab-case`.

### A default rule is one Roc's own documents ask for

A rule runs by default only when Roc's langref asks for what it checks. Everything else is turned
on by name, by the project that wants it.

Roc is young, and has more than one way to write some things. Where it added a form for a job that
a function did before, as `??` for `ok_or`, the langref's section on that job shows which to
write, and the rule follows it. Where the langref writes both, as it does for calling a method and
for a function with no arguments, the rule isn't a default.

A default rule finds nothing in `Builtin.roc`, apart from the places that `src/rules.zig` lists,
each with its reason.

Source: **Ours**. A default has to be right for every project,
and the standard library is the most Roc there is by Roc's own authors. **Checked** against
`Builtin.roc`.

### A rule has no levels, and no settings but names to let through

A rule is on or off, and a finding is a finding: there are no warnings to leave for later. What a
rule asks for isn't a setting either. A convention that needs a number has it in its name or its
explanation.

The one thing a rule may take is names to let through, with `could_find`, and only when something
outside the project can spell them, as a platform spells the fields of its records. The rule says
which names it could find, so that a project can't list one that would do nothing.

Source: **Ours**. A finding that doesn't fail a build is one nobody has to mend, and a setting makes
two rules of one. A name that isn't the project's to change is neither, and without this it would
turn the whole rule off. **Checked** that such a rule's explanation names `allow`.

### A rule says nothing when it can't be sure

There are no comments that silence preen, and there never will be. So a rule must be right every
time it speaks. Where the tree can't tell it enough, such as the type of a value, it stays quiet.

The one thing a rule may take on trust is a method's name, and it says so in its explanation. A
default rule does it only for a name that one type in `Builtin` has, as `ok_or` is only `Try`'s.

Source: Roc has no comment that silences a warning of its own. Go's `vet`, in
[its README](https://go.dev/src/cmd/vet/README): "A check that is too noisy will be ignored".

### Read Roc through the compiler's tree

A rule reads the tree and tokens the compiler's parser gives, not the text. Text is only for what
the tree doesn't keep: comments and blank lines, which sit between tokens.

```zig
switch (ast.store.getStatement(statement)) {   // This
    .type_decl => |declaration| …
}

if (std.mem.startsWith(u8, line, "import ")) …   // Not this
```

Source: **Ours**. It's why preen exists: matching lines only works on formatted code, and breaks
on a string that looks like code.

### A message says what to write

A finding's message names the thing in backticks and says what it is and what to write, in one
line, with no full stop. It doesn't say "should", "please" or "consider".

```
`Util` has no data in it, so it's `Util :: [].{`   This
Util should be an opaque type.   Not this
```

Source: **Ours**, after how `roc check` words its reports: it says what it found, then what to do.

### An edit never changes what the code does

A finding carries edits only when applying them gives the same program, written as the rule asks.
An edit that might not is left out, and the message says what to do instead.

Source: ESLint's and Biome's rules for a safe fix.

### A rule's tests show it finding and not finding

Each rule has a test where it finds something and one where it finds nothing in code that's close
to what it looks for. The Roc in a test is written as `roc fmt` would lay it out, and must parse.

```zig
try expectFindings(&rule,
    \\Util := [].{
    \\    double : U64 -> U64
    \\}
    \\
,
    \\1:6: `Util` has no data in it, so it's `Util :: [].{`
    \\
);
```

Source: Clippy's and Biome's valid and invalid cases. **Checked** that the Roc in a test parses.

## Zig

[ziglint](https://github.com/baskingspot/ziglint) runs in `mise run check` with the rules
`.ziglint.zon` turns on: the ones below, and its other defaults, which the code meets.
`ziglint --explain Z013` says what a rule wants.

### Formatted, and laid out as `zig fmt` does

Run `mise run format`. A trailing comma makes `zig fmt` put each item on its own line, which is how
to break a long call or a list longer than two.

Source: langref › Style Guide › Whitespace. **Checked** by `zig fmt --check --ast-check`.

### Names follow the language

`camelCase` for functions, `TitleCase` for types and for functions that return a type, `snake_case`
for everything else, including a file with no top-level fields. Acronyms are words: `XmlParser`.
An error set's name ends in `Error`. A name of the Roc compiler's is used as the compiler spells it, and a
name of ours for it follows Zig: `const Ast = parse.AST`.

```zig
fn positionOf(source: Source, region: base.Region) Position   // This
fn position_of(source: Source, region: base.Region) Position   // Not this
```

Source: langref › Style Guide › Names, and error sets as `std` names them. **Checked** by ziglint,
apart from error sets.

### Names explain the code

Name a value for what it is, so it needs no comment. No one-letter names, not even for an index or
a capture. A `bool`, or a function that gives one, reads as a statement that's true or false.

```zig
for (statements) |statement| …   // This
for (statements) |s| …   // Not this

fn hasSyntaxErrors(source: Source) bool   // This, for a bool
```

Source: Bools as `std` names them. No one-letter names at all is **Ours**, to keep the rule simple.

### No redundant names, no underscore prefixes

Leave out words that fit every type, like `Data`, `Manager`, `State`, `Context` or `utils`, and the
name of the namespace a declaration is already in. Don't start a name with `_` to mean private.

```zig
Rule.Pass   // This
Rule.RuleContext   // Not this
```

Source: langref › Style Guide › Avoid Redundancy in Names, and Refrain from Underscore Prefixes.
**Checked** by ziglint, apart from namespaces.

### Two arguments, then an options struct

A function takes at most two arguments, then a struct of options, last, so that three or more
values are each named where the function is called. The value a method is called on, an
`Allocator` and an `Io` come first and aren't counted: the call already says what they are.

```zig
pass.report(region, message, .{ .edits = edits })   // This
pass.report(region, message, edits, true)   // Not this
```

Source: options last, and an `Allocator` and `Io` first, as `std` takes them. The limit is
**Ours**, after Deno's style guide.

### Comments say what the code can't

A comment explains why, or what the names can't say, about the code as it is now. It never tells
the history of the code or names a process. It starts with a capital and ends with a full stop. A
blank line goes above it, unless it's the first line of a block.

```zig
// The compiler's modules need libc.
```

Not `// Was a hand-written list before.`

Source: langref › Style Guide › Doc Comment Guidance. The full stop is **Ours**.

### Doc comments

`///` documents a declaration and `//!` a file, and every file starts with one. Leave out what the
name already says. Write "assume" for what isn't checked, and "assert" for what is.

Source: langref › Doc Comments, and Style Guide › Doc Comment Guidance. A `//!` on every file is as
the Roc compiler's own source has it.

### Lines of at most 100 characters

`zig fmt` doesn't wrap a long line, but it keeps the breaks you write: break a call after `(` and
end its last argument with a comma. Text with line breaks is a multiline string, each line starting
with `\\`.

Source: langref › Style Guide › Whitespace. **Checked** by ziglint.

### A file reads from the top down

A file is its `//!` doc comment, its imports, its fields, its other declarations, then its tests. A
function comes before the functions it calls.

Source: fields and tests as `std` orders them. Callers first is **Ours**: `std` goes both ways.

### Imports in groups

Imports come first, in groups with a blank line between: the standard library, the Roc compiler's
modules, then this project's files. Each group is sorted by what it imports, as `ziglint --fix`
sorts them.

```zig
const std = @import("std");
const Allocator = std.mem.Allocator;

const base = @import("base");
const parse = @import("parse");

const Rule = @import("Rule.zig");
```

Source: `std` first, as `std` writes it. The rest is **Ours**, as ziglint's Z039 has it.
**Checked** by ziglint.

### Handle errors where they can be told apart

Pass errors on with `try`. To handle some, `switch` on them, so a name that isn't in the error set
fails to compile. Free partial work with `errdefer`. A `catch` that drops an error needs a reason
in a comment.

```zig
const file = folder.openFile(io, path, .{}) catch |err| switch (err) {   // This
    error.FileNotFound => return null,
    else => |other| return other,
};

if (err == error.FileNotFound) return null;   // Not this
```

Source: langref › `errdefer`, `catch`, `switch`.

### `orelse` where null can happen

`.?` says null is a bug. Where a value can be null, handle it with `orelse` or `if (value)
|unwrapped|`.

Source: langref › Optionals, `orelse`.

### Convert without a cast where nothing is lost

When every value fits the new type, let it coerce, or use `@as`. `@intCast` is for a value that
might not fit, and checks that it does.

Source: langref › `@as`: "the preferred way to convert between types, whenever possible".

### Use the standard library as it is now

A `std` declaration marked "Deprecated" in its doc comment will go. Use what the comment names
instead.

Source: the doc comments in `std`. **Checked** by ziglint.

### Allocators and `Io` are passed in

A function that allocates takes an `Allocator`, and one that does I/O takes an `Io`. Start lists
with `.empty`. Tests use `std.testing.allocator`, which fails a test that leaks.

Source: langref › Choosing an Allocator, and `std` `array_list.zig`.

### One test root that reaches every file

The test step builds `src/main.zig`, whose `test` block references every file, so a new file's
tests run once and none are missed.

Source: as `std.zig` does it.
