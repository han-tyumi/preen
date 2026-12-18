# For AI agents

Read [CONTRIBUTING.md](CONTRIBUTING.md) first. It covers the commands, the layout and the rules, and
all of it applies to you.

- Run `mise run check` before saying something works.
- Write code as [STYLE.md](STYLE.md) says, not as the code next to it does.
- Roc changed a lot before 0.1.0, so older examples are often wrong. Trust the compiler's source
  under `zig-pkg/roc-*/`: its `src/build/roc/Builtin.roc`, and for the tree a rule reads,
  `src/parse/AST.zig`. The langref isn't in the package: read it at
  <https://github.com/roc-lang/roc/tree/0.1.0/docs/langref>.
- Zig 0.17 changed a lot too. Trust the standard library in `mise where zig`, under `lib/std/`.
- A rule that finds something in Roc's own `Builtin.roc` is wrong, or isn't a default, unless
  `src/rules.zig` lists the place with a reason: see [STYLE.md](STYLE.md) › Rules.
- Nothing is published from here without the owner's say: no pushes, issues or posts.
