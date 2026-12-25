# preen

Checks [Roc](https://www.roc-lang.org) code against a project's conventions, on the Roc compiler's
own parser. It reads Roc 0.1.0.

preen isn't part of Roc, and Roc's authors haven't endorsed it.

`roc check` finds mistakes and `roc fmt` lays code out. preen is for what neither holds: the
conventions a project has chosen. Each rule says where its convention comes from. The few that
Roc's own documents ask for run by default, and a project turns the rest on by name.

There are no comments that silence it, as Roc has none.

```
preen check src                     # every .roc file in src, against the default rules
preen check --rule=<name> src       # and a rule that isn't a default
preen check --no-rule=<name> src    # without one of the defaults
preen check --fix src               # mend what can be, and show what's left
preen check --github-annotations    # also mark what's found on a pull request's lines
```

A project writes its choice in a file named `preen.roc`:

```roc
# The conventions this project keeps, beyond preen's defaults.
preen = {
	on: ["argument-count", "callers-first"],
	off: ["void-module"],
}
```

preen reads it as data and never runs it. It takes the one in the folder it's run in, or else the
nearest above, and flags win over it. A rule about names that something outside the project can
spell, such as its platform, also takes the ones to let through, as `preen explain one-letter-fields`
shows.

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

## On a pull request

`--github-annotations` also prints each finding, each syntax error and each mistake in `preen.roc` as
a [workflow command](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-commands),
which GitHub shows on the lines of the pull request. A file or folder that can't be read gets one
too, with no line. The report is the same, and so is the exit code. In a workflow, after the
repository is checked out:

```yaml
- uses: jdx/mise-action@v5
- run: preen check --github-annotations
```

Run it at the top of the repository, as GitHub takes the paths to start there. GitHub shows only the
first 10 errors of a step this way, and the log has them all.

## Install

[mise](https://mise.jdx.dev) installs it from these lines of a project's `mise.toml`:

```toml
[tools]
"github:han-tyumi/preen" = "0.3.1"
```

Or download the archive for your system from the
[releases](https://github.com/han-tyumi/preen/releases), and put the `preen` in it on your `PATH`.
The macOS programs need macOS 15 or later and aren't notarized, so macOS may block one that a
browser downloaded.

Each release reads one release of Roc, and `preen version` says which.

## License

[UPL-1.0](LICENSE), as Roc is. preen is built on the Roc compiler's parser, which is under the same
license. `preen licenses` prints the notices of everything it's built with.
