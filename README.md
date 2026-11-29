# doom-lite

A personal hard fork of Doom Emacs for Emacs 31. Only the modules I use are vendored under `modules/`, and the upstream tie is cut: updates come from this fork's git remote (see [Updating](#updating)).

## Requirements

- Emacs 31.
- Git and internet access to download packages.
- A linux-config checkout containing `configs/dotfiles/emacs/doom-lite/`. The examples below assume it lives at `/opt/minh/linux-config`.
- External tools required by your enabled modules. Run `doom doctor` after installation to check for missing dependencies; `ripgrep` and `fd` are recommended for searching.

The core lives in this repository; the personal configuration lives in linux-config, not here. Only the vendored modules under `modules/` are available.

## Install as your default Emacs

Use the installer in linux-config:

```bash
cd /opt/minh/linux-config

# Install both upstream Doom and Doom Lite, including their packages.
./lazarus.sh doom

# Select Doom Lite as the active installation.
./lazarus.sh doom-use lite
```

The installer places Doom Lite in `~/.config/doom-lite`. Selecting it points these symlinks at the matching core and configuration:

```text
~/.config/emacs -> ~/.config/doom-lite
~/.config/doom  -> /opt/minh/linux-config/configs/dotfiles/emacs/doom-lite
```

Switching stops the running `eterm` Emacs daemon, if present; it does not restart it. Save your work first. If the switch refuses because an existing configuration path is a real directory rather than a symlink, back it up and move it aside before retrying.

Check the installation and launch Emacs:

```bash
~/.config/emacs/bin/doom doctor
emacs
```

To switch back to upstream Doom:

```bash
cd /opt/minh/linux-config
./lazarus.sh doom-use doom
```

## Run a checkout without changing your default

Use explicit paths to try this repository or a worktree without switching `~/.config/emacs` or `~/.config/doom`:

```bash
git clone https://github.com/nqminhuit/doom-lite.git /opt/minh/doom-lite
cd /opt/minh/doom-lite

export EMACSDIR="$PWD/"
export DOOMDIR="/opt/minh/linux-config/configs/dotfiles/emacs/doom-lite/"

bin/doom sync --env
bin/doom doctor
emacs --init-directory "$EMACSDIR"
```

Skip the clone if you already have a checkout, and adjust both paths as needed. Keep the exported variables set when running Doom commands or launching this checkout. This uses the existing linux-config configuration; edits to that configuration are shared with any other installation using it.

## Configure

Edit the files in your configuration directory (`~/.config/doom/` for the active installation, or `$DOOMDIR` when using explicit paths):

- `init.el`: enable or disable modules.
- `config.el`: settings and keybindings.
- `packages.el`: additional packages.

After changing module declarations or package declarations, run `doom sync` using the matching installation and restart Emacs:

```bash
~/.config/emacs/bin/doom sync
```

For an explicit checkout, use `bin/doom sync` with `EMACSDIR` and `DOOMDIR` set as above.

Every sync also rewrites the envvars file Emacs loads at startup from the environment of the shell running it, so run Doom commands from your own terminal. Claude Code session variables (`CLAUDECODE`, `CLAUDE_CODE_*`, `CLAUDE_PID`, `CLAUDE_EFFORT`) are always left out.

## Updating

Three commands, run from a terminal with Doom Lite selected (`~/.config/emacs/bin/doom`, or `bin/doom` with explicit paths for a separate checkout):

| Command | What it does |
|---|---|
| `doom up` | Pulls doom-lite (`git pull --ff-only`), then syncs if anything was pulled. |
| `doom bump [PACKAGE...]` | Moves package pins to their upstream head, commits, syncs, runs the smoke test, then pushes. |
| `doom rollback` | Undoes whichever of the two ran last, then syncs. |

`doom bump` and `doom rollback` show what they will change and ask first; `-!` skips the question (needed when there is no terminal to answer it, e.g. from a script). Restart Emacs after anything that synced. Configuration updates are managed separately in linux-config.

### doom up

- With nothing new to pull it prints `Nothing new; skipping sync` and stops.
- Otherwise it records the pull for `doom rollback`, then syncs.
- Refuses if the checkout has uncommitted changes or can't fast-forward.

### doom bump

- Checks each pinned package's upstream (the recipe's `:branch`, if set) and lists the repos that moved, with a compare link each. Pass package names to check only those; packages sharing a repo move together.
- On `y` it rewrites the `:pin`s, commits only those `packages.el` files (one commit per repo), then runs `doom sync` and `tests/smoke.sh` and pushes doom-lite only if both pass; otherwise the bump stays a local commit (fix it or `doom rollback`). `--no-smoke` skips the smoke test; `--push-pending` just pushes the last bump's commit. Pins in `$DOOMDIR` are committed in that repo but never pushed.
- With every pin current it prints `All pins are current` and stops, without syncing.
- Refuses if a `packages.el` it would edit has uncommitted changes.
- Pushing needs write access to the remote (the installed checkout uses SSH). If the push fails it warns and keeps the commit local; push it yourself later or rerun `doom bump --push-pending`.
- A trailing version comment on the pin line (for example `; 4.7.1`) is dropped, since it goes stale.

#### Canary

`tests/canary.sh` is a daily dry run of a bump: in a scratch worktree (`$DOOM_CANARY_DIR`, default `~/worktrees/doom-lite/doom-lite-canary`, reset to `origin/master` each run) it runs `doom bump --canary` (in-tree pins only, nothing asked), then `doom sync`, `tests/smoke.sh` and `tests/run.sh`, and exits non-zero if any step fails (2 if it refused to run).

It writes `~/.local/state/doom-lite-canary/<date>.log` (newest 30 kept) and a one-line `last-status` (`ok`, `no-updates` or `fail <step> <log>`) next to it for a notifier to read; it never commits or pushes, and leaves `~/.config/doom-lite`, this checkout and your config repo alone. The canary skips the exact-layout fixture test (`DOOM_LAYOUT_FIXTURE_SKIP=1`) since a bump can change package file lists; after a real bump regenerate it with `emacs --batch -Q -l tests/unit/packages-layout-tests.el -f pl-test-write-fixture`.

### doom rollback

- Only the last `doom bump` or `doom up` is remembered (`rollback.eld` under the Doom state dir); with nothing recorded it prints `Nothing to roll back`.
- After a bump it `git revert`s the bump commit(s) and pushes the revert if the bump was pushed. If a revert conflicts with a later commit, it undoes everything and stops.
- After `doom up` it resets the checkout to where it was before the pull. The next `doom up` pulls those commits again until they are reverted on `master`.
- Refuses if the commits left the history, the checkout moved on, or the files have uncommitted changes.

## Tests

- `tests/run.sh`: smoke-test guards and unit tests. CI runs exactly this on every pull request and push to `master`, on Emacs 31.1.
- `COVERAGE=1 tests/run.sh`: the same run under undercover.el, merging line coverage into `.coverage/resultset.json`; needs undercover, dash and shut-up cloned under `$UNDERCOVER_DEPS`. Then `tests/coverage-report.py` prints the table. CI shows it in the run summary of the `coverage` job (informational, not a merge gate).
- `tests/smoke.sh`: starts a daemon on the socket `doom-smoke` and checks startup, keybindings, and Java/Go modes. Local only: CI does not run it.

Both need a linux-config checkout, located through `$DOOM_LITE_CONFIG` (default `/opt/minh/linux-config/configs/dotfiles/emacs/doom-lite`); locally the config tests fail when it is missing.

CI has no such checkout, so with `CI` set the tests that read it skip instead of failing. They only run on your machine.

Licensed under the terms in `LICENSE`.
