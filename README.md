# doom-lite

A personal hard fork of Doom Emacs for Emacs 31. Only the modules I use are vendored under `modules/`, and the upstream tie is cut: updates come from this fork's git remote (see [Updating](#updating)).

## Requirements

- Emacs 31.
- Git and internet access to download packages.
- External tools required by your enabled modules. Run `doom doctor` after installation to check for missing dependencies; `ripgrep` is required and `fd` is needed by `SPC SPC`.

The core and the personal configuration both live in this repository: the configuration (`$DOOMDIR`) is `config/`, and its own modules are under `config/modules/minh/`. Only the vendored modules under `modules/` are available to it. `config/custom.el`, where Emacs stores customizations, is local to your machine and untracked.

## Install as your default Emacs

Use the installer in linux-config (its `lazarus.sh doom` is being updated separately to point at `config/` as described below):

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
~/.config/doom  -> ~/.config/doom-lite/config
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

Use explicit paths to try this repository or a worktree without switching `~/.config/emacs` or `~/.config/doom`; the configuration is the `config/` directory of the checkout:

```bash
git clone https://github.com/nqminhuit/doom-lite.git /opt/minh/doom-lite
cd /opt/minh/doom-lite

export EMACSDIR="$PWD/"
export DOOMDIR="$PWD/config/"

bin/doom sync --env
bin/doom doctor
emacs --init-directory "$EMACSDIR"
```

Skip the clone if you already have a checkout, and adjust the path as needed. Keep the exported variables set when running Doom commands or launching this checkout. Each checkout has its own `config/`, so edits are not shared with other installations.

## Configure

Edit the files in `config/` (reached as `~/.config/doom/` for the active installation, or as `$DOOMDIR` when using explicit paths):

- `init.el`: enable or disable modules.
- `config.el`: settings and keybindings.
- `packages.el`: additional packages.
- `modules/minh/`: the personal modules.

Some settings point at files that live outside this repository (the eclipse formatter profile and fd ignore file in linux-config, jars under `~/.m2`, the local ecoin/gemit servers and `~/.llama-key`). Each is optional: when the file or server is absent the option is skipped, or the command fails with a message naming the missing file.

After changing module declarations or package declarations, run `doom sync` using the matching installation and restart Emacs:

```bash
~/.config/emacs/bin/doom sync
```

For an explicit checkout, use `bin/doom sync` with `EMACSDIR` and `DOOMDIR` set as above.

Every sync also rewrites the envvars file Emacs loads at startup from the environment of the shell running it, so run Doom commands from your own terminal. `doom/reload` inside Emacs keeps the existing file. Claude Code session variables (`CLAUDECODE`, `CLAUDE_CODE_*`, `CLAUDE_PID`, `CLAUDE_EFFORT`) are always left out.

## Updating

Three commands, run from a terminal with Doom Lite selected (`~/.config/emacs/bin/doom`, or `bin/doom` with explicit paths for a separate checkout):

| Command | What it does |
|---|---|
| `doom up` | Pulls doom-lite (`git pull --ff-only`), then syncs if anything was pulled. |
| `doom bump [PACKAGE...]` | Moves package pins to their upstream head, commits, syncs, runs the smoke test, then pushes. |
| `doom rollback` | Undoes whichever of the two ran last, then syncs. |

`doom bump` and `doom rollback` show what they will change and ask first; `-!` skips the question (needed when there is no terminal to answer it, e.g. from a script). Declining the sync rebuild prompt (after an Emacs or system change) exits non-zero; `-!` rebuilds without asking. Restart Emacs after anything that synced. The configuration is part of this repository, so `doom up` updates it too.

### doom up

- With nothing new to pull it prints `Nothing new; skipping sync` and stops.
- Otherwise it records the pull for `doom rollback`, then syncs.
- Refuses if the checkout has uncommitted changes or can't fast-forward.

### doom bump

- Checks each pinned package's upstream (the recipe's `:branch`, if set) and lists the repos that moved, with a compare link each. Pass package names to check only those; packages sharing a repo move together.
- On `y` it rewrites the `:pin`s, commits only those `packages.el` files (one commit per repo), then runs `doom sync` and `tests/smoke.sh` and pushes doom-lite only if both pass; otherwise the bump stays a local commit (fix it or `doom rollback`). `--no-smoke` skips the smoke test; `--push-pending` just pushes the last bump's commit. Pins in `config/packages.el` are part of this repository, so they are committed and pushed with the rest.
- With every pin current it prints `All pins are current` and stops, without syncing. If nothing moved but some repos could not be checked, it says how many and fails.
- Refuses if a `packages.el` it would edit has uncommitted changes.
- Pushing needs write access to the remote (the installed checkout uses SSH). If the push fails it warns and keeps the commit local; push it yourself later or rerun `doom bump --push-pending`.
- A trailing version comment on the pin line (for example `; 4.7.1`) is dropped, since it goes stale.

#### Canary

`tests/canary.sh` is a dry run of a bump (scheduled daily on GitHub, see below; nothing is scheduled on your machine): in a scratch worktree (`$DOOM_CANARY_DIR`, default `~/worktrees/doom-lite/doom-lite-canary`, reset to `origin/master` each run) it runs `doom bump --canary` (in-tree pins only, nothing asked; it reports through the file `$DOOM_CANARY_RESULT`, which the script reads with `tests/canary-result.sh`), then `doom sync`, `tests/smoke.sh` and `tests/run.sh`, and exits non-zero if any step fails (2 if it refused to run). The steps run even when no pin moved, so a day with nothing to bump still catches config and environment breakage; `last-status` then says `no-updates` on success. `$DOOM_CANARY_GRAMMARS` (default `~/.config/doom-lite/.local/etc/tree-sitter`) is where it copies the tree-sitter grammars from.

A pinned repo that cannot be resolved (e.g. a forge outage) fails the run at `bump`, since a fresh install would fail too.

It writes `~/.local/state/doom-lite-canary/<date>.log` (newest 30 kept) a copy of that result as `last-result` and a one-line `last-status` (`ok <date> <n> updated`, `no-updates <date>` or `fail <date> <step> <log>`) next to it; it never commits or pushes, and leaves `~/.config/doom-lite` and this checkout alone. The canary skips the exact-layout fixture test (`DOOM_LAYOUT_FIXTURE_SKIP=1`) since a bump can change package file lists; after a real bump regenerate it with `emacs --batch -Q -l tests/unit/packages-layout-tests.el -f pl-test-write-fixture`.

#### Daily canary on GitHub

`.github/workflows/canary.yml` runs the canary every day at 01:00 UTC (08:00 in Ho Chi Minh City) on a clean Ubuntu runner with Emacs 31.1, against `origin/master` and its `config/`. It installs the tree-sitter grammars at the pins in `modules/tools/tree-sitter/config.el` (`tests/install-grammars.el`), then runs `tests/canary.sh`: `doom bump --canary` then sync, smoke and the unit tests, whether or not a pin moved. It never commits or pushes, and package builds are cached by the hash of every `packages.el`, which only speeds it up.

Results: a failed run emails the user who last edited the cron line (GitHub's failed scheduled-run email), the run summary shows the status and the pin changes (`repo old -> new`, from `last-result`), and the canary log is uploaded as the `canary-log` artifact. Trigger it by hand with `gh workflow run canary.yml` (add `-f ref=origin/<branch>` to test another branch).

### doom rollback

- Only the last `doom bump` or `doom up` is remembered (`rollback.eld` under the Doom state dir); with nothing recorded it prints `Nothing to roll back`.
- After a bump, pushed-ness is checked against the upstream at rollback time. An unpushed bump commit that is still `HEAD` is dropped (`git reset --keep`); otherwise it is `git revert`ed, and the revert of a pushed bump is pushed. If a revert conflicts with a later commit, it undoes everything and stops.
- After `doom up` it resets the checkout to where it was before the pull. The next `doom up` pulls those commits again until they are reverted on `master`.
- Refuses if the commits left the history, the checkout moved on, the files have uncommitted changes, a git operation (merge, rebase, revert or cherry-pick) is unfinished, unrelated changes are staged while a revert is needed, or undoing a `doom up` would overwrite an untracked file.

## Tests

- `tests/run.sh`: the unit tests, the guard tests of the smoke and canary scripts, and the byte-compile check of `lisp/` and `config/modules/minh/` (`tests/compile-check.sh`). It runs one check per core at a time; set `TEST_JOBS` to change that. CI runs it on every pull request and push to `master`, on Emacs 31.1, and then requires the Evil tests not to be skipped.
- `COVERAGE=1 tests/run.sh`: the same run under undercover.el, merging line coverage into `.coverage/resultset.json`; needs undercover, dash and shut-up cloned under `$UNDERCOVER_DEPS`. Then `tests/coverage-report.py` prints the table. CI shows it in the run summary of the `coverage` job (informational, not a merge gate).
- `tests/smoke.sh`: starts a daemon on the socket `doom-smoke` and checks startup, keybindings, and Java/Go modes. Local only: CI does not run it. It needs a prior `EMACSDIR=$PWD/ DOOMDIR=$PWD/config/ bin/doom sync`.

The tests that read the configuration use `config/` in this checkout; set `$DOOM_LITE_CONFIG` to point them (and `tests/smoke.sh` and `tests/canary.sh`) at another config directory; the canary defaults to the `config/` of its own worktree, so core and config come from the same ref. A missing config is always an error, on CI too.

Licensed under the terms in `LICENSE`.
