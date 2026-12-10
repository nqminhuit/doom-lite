# Handoff: CODE_REVIEW.md follow-ups

## Task
- **Name:** work through every item in `CODE_REVIEW.md` (repo root; its line numbers refer to commit 5573ab27c).
- **Status:** all items are resolved. One commit is still unpushed.
- **Owner:** minh. No ticket.
- **Repo:** /opt/minh/doom-lite (github.com/nqminhuit/doom-lite), base branch `master`.

## Done
Everything is merged into `master` with `--no-ff` and pushed, and CI is green, unless noted.
- **F\*, U\*, Q1–Q7, S1–S13, P1–P8:** merged earlier this session. See `git log --merges`.
- **Eglot leader leak:** `SPC c o` is now bound in `eglot-mode-map`'s state maps instead of the global leader (`8bb472990`).
- **P4:** magit refreshes now update the gutter through one path instead of two (`8bb472990`).
  - Frame switches still use the debounced `+vc-gutter-update-h`.
  - Magit refreshes force `diff-hl-update`, so staged changes show.
- **Q6:** `tests/compile-check.el` now also covers `config/modules/minh/` (`f82c8660e`). For config files, undefined functions and variables are only flagged when they use a repo prefix.
- **P9:** the Coverage job is skipped on pull requests, and `tests/run.sh` runs in parallel (`TEST_JOBS`, default `nproc`; serial under `COVERAGE=1`) (`9b121eb93`). The CI unit-test step dropped from 39 s to 13 s.
- **P10a, won't do:** measured GC pauses are about 30 ms, roughly once every 1.5 min with jdtls and magit. The note is in `CODE_REVIEW.md`, commit `e423dcb69`, **unpushed**.
- **P10b, no change:** measured in a tty magit with a 200k-char line, redisplay takes 0–9 ms. Turning `visual-line-mode` off made it worse (~76 ms). This is not recorded in `CODE_REVIEW.md`.

## Gaps
- The remote branch `ci/faster-tests` is merged but not deleted.
- `CODE_REVIEW.md` has no status markers except P10a. The audit of the other items lived only in this session.

## Context for continuing
- **Verification, run by the agent:**
  - `tests/run.sh`, which includes `tests/compile-check.sh`.
  - For larger changes, an isolated `doom sync` plus `tests/smoke.sh`: `EMACSDIR=<worktree>/ DOOMDIR=<worktree>/config/`, with `DOOMLOCALDIR` and `DOOMPROFILE` unset. Copy `~/.config/doom-lite/.local/etc/tree-sitter` into the worktree's `.local/etc/` for the Java/Go checks.
- **Evil-dependent tests** (keybinds, Evil integration) skip without Evil. To run them locally, symlink `~/.config/doom-lite/.local/packages/build-31.1` into the worktree's `.local/packages/`, then remove the symlink.
- **Compile check:** it must stay hermetic. CI's Emacs has no X, no native-comp and no packages. Add a `declare-function` or `defvar` for display- or native-comp-only symbols.
- **Coverage runs** (`COVERAGE=1`) compile code mid-run. Message-capturing tests must ignore " Warning: " lines.
- **Workflow:** the user's global CLAUDE.md applies: stacea writes production code, chacea writes unit tests. Worktrees go under `~/worktrees/doom-lite/`. The agent asks before each local merge; the user runs `git push` and `doom up`, and the agent then watches CI with `gh run watch`.

## Next steps
1. The user runs `git push`, which pushes `e423dcb69`.
2. Optionally delete the remote branch: `git push origin --delete ci/faster-tests`.
3. Optionally add the P10b measurement to `CODE_REVIEW.md` as "no change".
4. No review items remain. New work needs a new review or a user request.

## Watch out
- Never run `bin/doom sync|up|bump|rollback|install|upgrade|gc` against the live install (`~/.config/doom-lite`, `~/.config/emacs`). Only the user runs `doom up`.
- Never touch the user's Emacs (the `eterm` daemon or the GUI server socket `server`) except for read-only queries the user approved. Use private sockets for test daemons.
- Never run gis against the user's real repos, and never write `.elc` into the repo.
- The `gh` account (EMU) can't create PRs or dispatch workflows (403). Push branches; the user opens PRs. Use `--repo nqminhuit/doom-lite`.
- `bin/` and `*.eld` are globally gitignored. Use `git add -f`; `tests/compile-allow.eld` is un-ignored in `.gitignore`.
- `/tmp/minh` and the mixed function prefixes are deliberately left as they are.
