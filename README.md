# preen

Checks [Roc](https://www.roc-lang.org) code against a project's conventions, on the Roc compiler's
own parser. Nothing is released yet.

preen isn't part of Roc, and Roc's authors haven't endorsed it.

`roc check` finds mistakes and `roc fmt` lays code out. preen is for what neither holds: the
conventions a project has chosen. Each rule says where its convention comes from. The few that
Roc's own documents ask for run by default, and a project turns the rest on by name.

There are no comments that silence it and no config file, as Roc has neither.

```
preen check src                     # every .roc file in src, against the default rules
preen check --rule=<name> src       # and a rule that isn't a default
preen check --no-rule=<name> src    # without one of the defaults
preen check --fix src               # mend what can be, and show what's left
```

`preen rules` lists the rules, `preen explain <rule>` says why one is there, and `preen help` has the
rest. It prints and exits as `roc check` does:

```
── ● void-module ──────────────────────────────────────────── shop/Price.roc:1:7

`Price` has no data in it, so it's `Price :: [].{`.

Price := [].{
      ^^

`--fix` mends this, without changing what the code does.

── 0 errors and 1 finding ─────────────────────────────────────── shop/Price.roc
```

## Install

Nothing is released yet, so for now preen is built from source, as
[CONTRIBUTING.md](CONTRIBUTING.md) says. Once it's released, [mise](https://mise.jdx.dev) will install
it from these lines of a project's `mise.toml`:

```toml
[tools]
"github:han-tyumi/preen" = "0.1.0"
```

## License

[UPL-1.0](LICENSE), as Roc is. preen is built on the Roc compiler's parser, which is under the same
license. `preen licenses` prints the notices of everything it's built with.
