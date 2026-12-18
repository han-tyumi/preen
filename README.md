# preen

Checks [Roc](https://www.roc-lang.org) code against a project's conventions, on the Roc compiler's
own parser. Just starting: one rule works, and nothing is released.

`roc check` finds mistakes and `roc fmt` lays code out. preen is for what neither holds: the
conventions a project has chosen. Each rule says where its convention comes from. The few that
Roc's own documents ask for run by default, and a project turns the rest on by name.

There are no comments that silence it and no config file, as Roc has neither.

See [CONTRIBUTING.md](CONTRIBUTING.md) to build it.

## License

[UPL-1.0](LICENSE), as Roc is. preen is built on the Roc compiler's parser, which is under the same
license.
