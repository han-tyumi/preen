# Contributing

## Set up

[mise](https://mise.jdx.dev) installs every tool at the version this repository pins.

```
mise install
mise run setup
```

| Command            | What it does                                           |
| ------------------ | ------------------------------------------------------ |
| `mise run check`   | Runs the checks: formatting, spelling, lints and tests |
| `mise run format`  | Formats everything                                     |
| `mise run build`   | Builds `preen` into `zig-out/bin`                      |
| `mise run release` | Packs `preen` for every system into `zig-out/release`  |

`mise run setup` adds Git hooks that format what you commit, check its message, and run the checks
before a push.

The first build takes a few minutes: the Roc compiler's build fetches the libraries the compiler
links, though preen uses none of them. After that a build takes seconds.

## How it fits together

preen is a Zig program built on the Roc compiler's own parser, which `build.zig.zon` pins as the
`roc` package. `zig build` unpacks the compiler's source under `zig-pkg/`, where you can read it.

- `src/main.zig` runs a command, and `src/arguments.zig` reads which one was asked for.
- `src/Config.zig` finds a project's `preen.roc`, and `src/config_record.zig` reads the rules it
  chooses.
- `src/discovery.zig` finds the files to check, and `src/check.zig` runs the rules over them.
- `src/fix.zig` mends a file a pass at a time, `src/edits.zig` makes the edits of one pass, and
  `src/files.zig` writes what comes out.
- `src/Tally.zig` counts what a run found, for the summary and the exit code.
- `src/Printer.zig` prints findings, errors and the summary through the compiler's reports, and
  `src/terminal.zig` decides on colors and width. `src/catalog.zig` prints the rules themselves.
- `src/ErrorCommand.zig` is one `::error` line for GitHub, which `Printer` writes when it's asked
  to.
- `src/licenses.zig` has the notices preen owes for the code it's built with, from `legal_details`.
- `src/Source.zig` is one Roc file as the compiler's parser read it: its text, tokens and tree.
- `src/Tree.zig` is every statement, expression, pattern and type annotation in a file, at any
  depth, so a rule asks for the ones it's about.
- `src/Comment.zig` is one comment, which the tree and tokens leave out.
- `src/prose.zig` reads comments as prose, for the rules about how one is written.
- `src/Call.zig` is a call of a function by name, read the same whether it's written as a method, by
  its type's name or after `|>`.
- `src/binding.zig` finds what a name stands for where it's used, and the type its file gives it, and
  lists every use of what a file defines.
- `src/Project.zig` finds and reads the other modules of the project a file is in, where Roc looks
  for them, for a rule that needs what another file declares.
- `src/Scope.zig` is what a file or a type's block defines, in order: which of it uses which, and what
  is code and not only for tests.
- `src/Rule.zig` is what a rule is, and `Rule.Pass` is what its check reads and reports to.
- `src/Finding.zig` is one thing a rule found, with the edits that would mend it.
- `src/rules.zig` lists every rule and runs them over a file.
- `src/rules/` has one file for each rule, with its tests.
- `src/testing.zig` is what rules' tests share.
- `tests/command_line.zig` is what the built `preen` is run with in tests, over the Roc files in
  `tests/fixtures`. What each run must print is in `tests/expected`.
- `tests/config.zig` runs `preen` with configs that a list of arguments isn't enough for.
- `tests/fixes.zig` runs `preen check --fix` over copies of `tests/fixes/before`, which must become
  `tests/fixes/after`. `tests/Runner.zig` is what it and the ones beside it run `preen` with.
- `tests/streams.zig` runs the built `preen` where output can be lost: a shared file and a full pipe.
- `tests/versions.zig` checks that `mise.toml`, `build.zig.zon`, the README and `preen version` name
  the same versions.
- `release.zig` packs the archives of a release, and writes their checksums.

## Why it's built this way

- **It checks a project's conventions, not for bugs.** A mistake on every project belongs in
  `roc check`, where every project gets it. What's left is what projects differ on, so most rules
  are off until a project turns them on.
- **It reads Roc with the compiler's own parser.** No other parser is exact for a language this
  young. Roc documents and tests its compiler as a Zig package (`src/compile/README.md` in its
  source), so preen depends on that package and copies nothing.
- **One release reads one Roc.** The parser's tree is the compiler's own business and changes
  between releases, so each preen is built on one Roc release and says which.
- **No comments that silence it.** Roc has none for its own warnings, and elm-review's author
  wrote up [how they make such a tool worse](https://jfmengels.net/disable-comments/). So a rule has
  to be right every time, or stay quiet.
- **The config is a Roc file, read as data and never run.** The people who use preen read Roc, its
  parser is already here, and `roc fmt` lays the file out. TOML or JSON would be a second language,
  and another parser. `roc-policy` [reads its policy the same way](https://github.com/lukewilliamboswell/roc-automation/blob/main/docs/policy.adoc).
- **Reports are Roc's own.** preen prints through the compiler's `reporting` module and exits as
  `roc check` does, so it reads like the tool beside it.

## Moving to a new Roc

1. Change the `zig` version in `mise.toml` to the one the new Roc release needs, and
   `minimum_zig_version` in `build.zig.zon` with it.
2. Change the `roc` version there too, to the new release.
3. Run `zig fetch --save=roc <the release's roc-source tarball>`, which updates `build.zig.zon`.
4. Run `mise run check` and mend what the compiler's changes broke. Most of it will be in
   `src/Tree.zig`, `src/Source.zig` and rules that read a part of the tree that changed.
5. Update the versions in [STYLE.md](STYLE.md) › Sources, and where [AGENTS.md](AGENTS.md) and a
   rule's explanation name one.
6. Update `legal_details`, which names what's really in the program: Roc, Zig, the C libraries Zig
   links, and the projects that Zig's library says in its own source it was ported from. Tests hold
   it to the licenses that come with Roc and Zig, but not to a new third party.

## Releasing

A release is a tag, named as the version with no `v`, as Roc's are.

1. Change `version` in `build.zig.zon` and in the README's install lines, and write what the release
   changes for the people who use preen in `docs/releases/<version>.md`. Get them into `main` with
   its checks passing.
2. Run `mise run release`, and try the archive for your own system.
3. Tag that commit with the version and push the tag. `.github/workflows/release.yml` runs the
   checks, builds the archives, attests where they were built, and makes a draft release with those
   notes. Without the file, GitHub makes the notes from the commits.
4. Try the draft's archives on the systems you have, above all macOS and Linux on Arm, whose programs
   are built on another system and which no check runs.
5. Publish the draft.

The same commit gives the same archives wherever it's built, so `mise run release` and
`sha256sums.txt` show whether a release is what its tag says.

## Conventions

- If a rule can be a check, make it one instead of writing it here.
- Zig is the only language here. Simple commands are mise tasks.
- Use a good library or tool before writing your own. Check its license, upkeep, size and whether
  it works with our pinned versions, then pin it.
- A test should catch a mistake someone could really make.
- Write Zig, and rules, as [STYLE.md](STYLE.md) says, even where the code around it doesn't yet.

## Commits and versions

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org), and versions
follow [Semantic Versioning](https://semver.org). Until 1.0.0 a breaking change raises the middle
number and anything else the last.
