# homefiles

A two-script, bash-only framework for managing plain configuration files:
`apply.sh` deploys a content directory into a target root (default `$HOME`),
`sync.sh` pulls the files back after programs change them. Files are **copied,
never symlinked**: some programs save their configuration by renaming a
temporary file onto the target path — an operation that replaces whatever
symlink a farm-style manager planted there, while an in-place write would
merely follow the link and update the source. Plain files survive both,
and `sync.sh` pulls back whatever the program changed.

Extracted from a private cross-distro Linux setup (Ubuntu / Arch / NixOS),
stripped of all personal content: the framework ships **no configuration of
its own**, only the engine. What to manage is entirely yours.

## The round trip

```sh
./apply.sh --content ~/myconfig        # deploy managed files into $HOME
… use your machine; programs edit their configs …
./sync.sh  --content ~/myconfig --dry-run
./sync.sh  --content ~/myconfig        # record the live state; then git add/commit
```

A drop-in layout works too: copy `apply.sh`, `sync.sh` and `lib/` into your
dotfiles repository next to a `home/` directory; no flags needed then.

## What gets managed

Both directions use **exactly the same file set**, so nothing can be deployed
that sync will not pull back, and vice versa:

| content directory is…                    | managed set                                       |
|------------------------------------------|---------------------------------------------------|
| inside a Git worktree                    | only Git-tracked entries under it — untracked drafts stay undeployed |
| a plain directory                        | every plain file and symlink it contains          |

Entry types are plain files and symlinks (tracked symlinks deploy as links,
dangling links included; the link itself, not its target). Modes are
preserved. Nothing is ever deleted in either direction.

## Semantics

* **apply** — idempotent. An existing target file that differs is first
  backed up to `<root>/.local/state/homefiles/backup/<run>/<original path>`;
  one fresh `<run>` directory per invocation, so same-second runs never
  clobber older backups. A missing target is a plain install (no backup).
* **sync** — overwrites the content copy. Inside a Git worktree that history
  is your safety net; in a plain content dir it warns once, first. A managed
  file missing from the target is **reported and kept**.
* **Escapes** — before any write, on either side, the parent directory chain
  is checked: a symlinked parent that resolves outside the root (a
  `~/.config -> /etc` style link) refuses the single file with a warning.
* **Failures** — per-file problems (type conflicts, missing entries,
  refused escapes) are reported and skipped; the exit code is non-zero so
  scripts can notice, one bad file never blocks the rest.
* **`--dry-run`** — prints the plan and writes nothing, not even backup
  directories. Every write in the codebase goes through one `run()` helper.
* **`--root DIR`** — operate on a sandbox instead of `$HOME` (this is how
  the tests run).

## Deliberately out of scope

No templating, no sudo/`/etc` installs, no package lists, no distro
detection, no secrets handling, no delete/`sync add`/commit plumbing — use
plain `git`. Those layers live in the private system-config repositories this
was extracted from; extract them only when a second real consumer exists.

## Example

See [example/](example/) — a fictional config including a program that
**saves its state by renaming a temporary file onto the config path** on
every run (the pattern that replaces symlinks planted by farm-style
managers), exercising both directions.

## Tests

```sh
bash tests/run.sh     # pure bash + coreutils + git, all in tmpdirs; 48 checks
```

## License

MIT — see [LICENSE](LICENSE). Provenance was reviewed before publishing:
the code is original to this framework, or extracted and adapted from the
author's own private dotfiles repository; that repository's complete
history was reviewed for third-party code and license markers, and none
was found. The `hypr-omarchy` desktop tool from the same archive is a
separate project.
