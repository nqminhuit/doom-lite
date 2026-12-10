# doom-lite code review

Reviewed at `master` @ `5573ab27c` (2026-12-10). Five reviewers each covered one aspect: functionality, code quality, performance, SOLID/DRY, and UI/UX. All work was read-only. I re-checked every high or medium finding against the cited lines. Items marked *plausible* are reasoned from the code but were not reproduced. Findings that came up under several aspects appear once, in the section where they fit best.

## Summary

Overall the codebase is in good shape for a hard fork. The bump/rollback/canary workflow mostly does what README.md says. Refusals name the blocking path and a next step. Every bound command resolves. `tests/run.sh` passes: 946 tests, 904 passed, 0 failed, 42 skipped. 40 of the skips are Evil tests that only run on CI.

The real problems are in four groups:

- **Release workflow edge cases.** The canary can report green on a broken pin. Rollback mishandles unpushed or hand-pushed bumps. A declined sync prompt can let an unsynced bump get pushed.
- **Personal-config collisions.** Core and personal code clash in a few places: a core hook function is overridden by name, vim marks are shadowed, the localleader is shadowed, and insert-state `C-r` is replaced everywhere.
- **Hot-path cost on ESC.** Every ESC restarts all flymake backends and can start a `git diff`.
- **Design debt in `lisp/doom-packages.el` and `gis/autoload.el`.** These are large, low-cohesion files with scanner and prompt code copy-pasted several times.

Test baseline (run locally): `tests/run.sh` exits 0 and both guard scripts pass. One thing to know: the 27 bump tests run twice on every run (see [S10](#s10-test-bootstrap-duplicated-bump-tests-run-twice-medium)).

## Top priorities

| # | Severity | Finding | Where |
|---|---|---|---|
| 1 | High | Config redefines core's `doom-disable-hl-line-h`, so after magit loads, hl-line turns back on in buffers where it was off. | `config/config.el:85-88` |
| 2 | Medium | Canary reports `ok`/`no-updates` when a pinned repo can't be resolved. | `lisp/doom-packages.el:1175-1177`, `bin/doom-bump:33-36` |
| 3 | Medium | Declining the sync rebuild prompt exits 0, so `doom bump` goes on to smoke-test and push a bump that was never synced. | `bin/doom-sync:105-110` |
| 4 | Medium | Rolling back an unpushed bump adds a second local commit. A hand-pushed bump is treated as local. | `lisp/doom-packages.el:1455-1464`, `:1066` |
| 5 | Medium | Normal-state `mhh`/`mhu` make `m` a prefix, so vim marks can't be set in any buffer. | `config/modules/minh/keybindings/config.el:13-14` |
| 6 | Medium | The personal `SPC m` group collides with the localleader (`SPC m`), which shadows smerge and Go local bindings. | `keybindings/config.el:86-93` |
| 7 | Medium | Insert-state `C-r` becomes `consult-history` in every buffer once eshell loads. | `keybindings/config.el:29` |
| 8 | Medium | `gis/autoload.el` uses transient macros but never requires transient, so `gis/status` fails if run before magit's idle load. | `config/modules/minh/gis/autoload.el:3-8,975` |
| 9 | Medium | `gis/delete-branch` pipes `yes \|` into a delete across all modules after a single non-strict pick, with no confirmation. | `gis/autoload.el:873-882` |
| 10 | Medium | Every ESC or C-g restarts all flymake backends: checkdoc runs synchronously and the byte-compile child process is respawned. | `modules/checkers/syntax/config.el:3-8` |
| 11 | Medium | The env file, which holds the whole shell environment including tokens, is written with the default umask. | `bin/doom-env:145` |
| 12 | Medium | RET in sh buffers runs the *previous* `###` block when point is at column 0 of a header. | `config/modules/minh/utils/autoload.el:289-291` |
| 13 | Medium | The dired `:leader` block binds a global `SPC y` and unbinds `SPC C-t` instead of dired's `C-t`. | `keybindings/config.el:63-71` |
| 14 | Medium | `doom doctor` prints about 11 problems with `print!` instead of counting them, so it can end with "Everything seems fine". | `bin/doom-doctor` (multiple lines) |

---

## 1. Functionality and correctness

### F1. Personal config overrides a core hook function by name (High)
- Where: `config/config.el:85-88`.
  ```elisp
  (add-hook! magit-section-mode
    (defun doom-disable-hl-line-h ()
      (hl-line-mode -1)
      (setq-local doom--hl-line-mode t)))
  ```
  Core defines the same symbol at `lisp/doom-emacs.el:1449-1452` as the global `activate-mark-hook` handler, with a `(when hl-line-mode ...)` guard. It is the only symbol defined in both core and config.
- Failure: once magit loads, the config version replaces core's everywhere. Any mark activation then sets `doom--hl-line-mode t`, and `doom-enable-hl-line-maybe-h` turns hl-line **on** when the mark is deactivated. That includes ghostel buffers, where `config.el` deliberately disables it, and the magit buffers this hook was meant to keep clear. It also writes core's private `doom--hl-line-mode`.
- Fix: rename the hook (e.g. `+minh-magit-no-hl-line-h`), keep only `(hl-line-mode -1)`, and don't touch `doom--hl-line-mode`.

### F2. Canary goes green when a pinned repo can't be resolved (Medium)
- Where: `lisp/doom-packages.el:1175-1177` runs `(print! (warn "Could not resolve %s, skipping: %s") repo msg)` and carries on to `All pins are current`. `bin/doom-bump:33-36` then runs the steps regardless.
- Failure: say an upstream repo is deleted or renamed, or its `:branch` is removed. Sync, smoke and the tests then run against the cached clones (cached in CI too). `tests/canary.sh` writes `no-updates`/`ok` and exits 0, so no failure email is sent, yet a fresh install would break. This also contradicts `tests/canary.sh:81`, which says a missing marker means "resolve … failed", and the guard-test stub, which exits 1 on a resolve failure.
- Fix: in canary mode, signal an error, or exit non-zero after the steps, when `failed` is non-empty. A normal `doom bump` can keep warning and skipping.

### F3. A declined sync rebuild prompt exits 0, which can push an unsynced bump (Medium)
- Where: `bin/doom-sync:105-110`.
  ```elisp
  ((y-or-n-p ... "Installed packages must be rebuilt. Do so now?") (setq rebuild? t))
  ((exit! 0))
  ```
- Failure A: `doom bump` runs `doom sync && smoke && doom bump --push-pending`. Answering `n` makes sync "succeed" without doing anything, so smoke runs against the old builds and the bump is pushed untested.
- Failure B: a local canary keeps `.local` between runs, so after an Emacs upgrade `bin/doom sync` reaches `y-or-n-p` with stdin `/dev/null`. That was verified to signal `end-of-file` and exit 255. The sync-file is only rewritten on a rebuild (`:122-125`), so every later run fails at sync.
- Also: the prompt is stale after the fork's per-version `build-<emacs-version>/` dirs. An Emacs change already forces a rebuild through `doom-packages--needs-build-p`, so `-B` cannot prevent it. With `-!`, the "Emacs version has changed" warning repeats on every sync.
- Fix: exit 1 when declined and print "rerun with `-b` to rebuild or `-B` to skip". Have the canary call `bin/doom -! sync`. Refresh the sync-file whenever `doom-packages-ensure` rebuilt.

### F4. Rollback of unpushed or hand-pushed bumps (Medium)
- Where: `lisp/doom-packages.el:1455-1464`, with `:1066`, `:1134` and `:1417`. `:pushed` is set only by `doom-packages-push-bump`.
- Failure (unpushed): the bump's smoke test fails, so the commit stays local, and `doom rollback` then `git revert`s it. Master is now 2 commits ahead of origin, and the record is deleted. Once origin/master moves (PR merges), `doom up` refuses because `--ff-only` can't fast-forward, and nothing warned about this.
- Failure (hand-pushed): the README says to "push it yourself later" when the push fails. After that, the record still says `:pushed nil`, so rollback prints "(local)" and does not push the revert. Origin stays bumped while local is reverted.
- Fix: decide pushed-ness at rollback time with `git merge-base --is-ancestor SHA @{u}` instead of storing it. If the commit isn't upstream and is still HEAD, use `git reset --keep SHA^` instead of reverting.

### F5. Rollback's undo path ignores its own failures (Medium)
- Where: `lisp/doom-packages.el:1448-1453`. The results of `revert --abort` and `reset --keep HEAD~1` are not checked, and the code then raises "…nothing was changed".
- Failure: if `reset --keep` fails (overlapping dirty files), one repo keeps the revert commit while the user is told nothing changed.
- Fix: collect the failures and name them in the error ("revert of X left in Y; reset it by hand").

### F6. `m/run-sh-paragraph` runs the previous block from a header line (Medium)
- Where: `config/modules/minh/utils/autoload.el:290`, `(unless (re-search-backward "^###" nil t) ...)`.
- Failure (verified): with point at column 0 of `### b`, the backward search skips the match at point. `outline-mark-subtree` then marks `### a` and sends the wrong commands to `compile`. RET on a header is the natural way to use it.
- Fix: `(end-of-line)` before the search, or check `(looking-at-p "^###")` first.

### F7. `m/quick-calc-region` destroys the old result on a parse error (Low)
- Where: `utils/autoload.el:395-404`. The old ` = result` is deleted before `calc-eval` runs. On error `calc-eval` returns a list, e.g. `(2 "Expected a number")`, so `(insert " = " result)` signals `wrong-type-argument`.
- Fix: evaluate first; if `(consp result)`, raise `(user-error "calc: %s" (cadr result))`; only then delete and insert.

### F8. `m--drag-1-line` (M-J/M-K) merges lines at end of buffer (Low)
- Where: `utils/autoload.el:249-261`. Verified: in `"a\nb\nc"`, dragging `b` down gives `"a\ncb\n"`.
- Fix: make sure the moved text ends in a newline, then trim the extra one at EOB.

### F9. Unanchored `auto-mode-alist` patterns (Low)
- Where: `config/config.el:116-126` uses `"\\(Docker\\|Container\\)file"`, `"Caddyfile"` and `".dir-locals.el"`.
- Failure: these match anywhere in the path, so `~/src/Dockerfiles/build.sh` opens in `containerfile-mode`.
- Fix: anchor them, e.g. `"/\\(Docker\\|Container\\)file\\(\\.[^/]*\\)?\\'"`, `"/Caddyfile\\'"`, `"/\\.dir-locals\\.el\\'"`.

### F10. "CLAUDE\* variables are always left out" is not strictly true (Low)
- Where: `bin/doom-env:125-129`, where an allow rule overrides a deny rule. Once `;;;###allow (".")` is present (e.g. from `--allow-all`), every later sync writes `CLAUDE_CODE_*` into the envvars file.
- Fix: apply the Claude patterns as a hard deny before the allow list is checked.

### F11. Smaller correctness items (Low)
- `tests/canary.sh:55,87,89` write `fail <date> <step> <log>` / `ok <date> <n> updated`, but the README documents `fail <step> <log>`. Update the README; the guard test pins the code's format.
- `lisp/doom-packages.el:884-893`: the `ls-remote` wait loop has no deadline, so one stalled HTTPS connection hangs bump, and the canary dies at the 90-minute job timeout (*plausible*). Add `-c http.lowSpeedLimit=1 -c http.lowSpeedTime=30` or a kill deadline.
- `gis/autoload.el:958-972`: `gis/find-modified-files` can reach `(find-file nil)` when the input is not a candidate. Pass `:require-match t` or raise a `user-error` on nil.
- `m/uuid`, `m--drag-line` and `m--open-lines` are used from abbrev and keybindings but have no `;;;###autoload` cookie. They work only because the mode line has already loaded `utils/autoload.el` (*plausible* failure early in startup).
- `lisp/doom.el:79-80` checks `(< emacs-major-version 31)` while the message says ">=31.1", so 31.0.x prerelease builds pass.
- `lisp/doom-packages.el:651-652`: `(user-error (error-message-string e))` uses the message as a format string, so a `%` in a path garbles it. Use `"%s"`.

---

## 2. Code quality

### Q1. The gis module never requires transient (Medium)
- Where: `config/modules/minh/gis/autoload.el:3-8` requires ansi-color, cl-lib, subr-x and vtable, then uses `transient-define-suffix`/`-prefix` at the top level from line 975. In Emacs 31 `-Q`, `transient-define-suffix` is not `fboundp` and not autoloaded (verified).
- Impact: `gis/status` (`SPC m G`) fails with `void-function` until magit's `:defer-incrementally` list has loaded transient on idle. `tests/unit/minh-modules-tests.el:8` requires transient first, which hides the problem.
- Fix: add `(require 'transient)` to the file, and remove the pre-require from the test.

### Q2. Env file holds secrets but uses the default umask (Medium)
- Where: `bin/doom-env:145` writes with a plain `(write-region nil nil output-file)`. The envvars files were observed at mode 664/640. They contain the whole shell environment (`*_TOKEN`, `*_API_KEY`, `AWS_SECRET_*`). CLI logs, by contrast, use `with-file-modes #o600` (`lisp/doom-cli.el:1016,1079`).
- Impact: a checkout outside `$HOME` (README "Run a checkout", e.g. `/opt/minh/doom-lite`) writes it world-readable.
- Fix: wrap the write in `(with-file-modes #o600 ...)`. Optionally also deny `TOKEN|SECRET|PASSWORD|API_KEY` names by default.

### Q3. Module autoloads use the obsolete `autoload` library (Medium, inherited)
- Where: `lisp/cli/loaddefs.el:115-116` has `;; FIXME: Conditionally use loaddefs in Emacs 30+` followed by `(quiet! (require 'autoload))`. In 31.1 this loads `lisp/obsolete/autoload.elc`, and its deprecation warning is silenced.
- Impact: CLI and module autoload generation depends on a library scheduled for removal, so Emacs 32 can break `doom sync`. Package autoloads already use `loaddefs-gen` (`doom-packages.el:482-492`).
- Fix: port `doom-loaddefs--scan-file` to `loaddefs-generate--parse-file`.

### Q4. Test quality (Medium)
- **Source-grep tests.** `core-trims-tests.el`, `lookup-lsp-tests.el`, `cli-commands-tests.el`, `emacs-floor-tests.el`, `no-spellcheck-tests.el` and `modulep-targets-tests.el` assert that strings are absent from source files, and they miss variants. For example, `emacs-floor-tests.el:20` misses the dead `find-sibling-file` backport at `lisp/lib/files.el:569-601` and the `(fboundp 'buffer-line-statistics)` branch at `lisp/doom-cli.el:1361`. A CI byte-compile step that fails on "not known to be defined" and obsolete warnings would cover this category properly.
- **Untested paths.** The gis command layer (`gis--run-command`, the progress filter, `gis--call-gis-shell`), `m/quick-calc-region`, `m/run-sh-paragraph`, `doom-env` file generation, `bin/doom-sync` orchestration (the F3 bug), and the canary's resolve-failure path (F2).
- **Skips look like passes.** `run.sh` prints "all tests passed" with 42 skips. `pl-test-installed-layout-matches-fixture` never runs in automation: CI doesn't sync, and the canary sets `DOOM_LAYOUT_FIXTURE_SKIP=1`. Print the skip total, and fail on skips where a skip means missing setup.

### Q5. Leftovers from trimming upstream (Low)
- `lisp/doom-projects.el:47-142`: `def-project-mode!` and `doom-project-hook` have no callers (about 95 dead lines).
- `lisp/lib/files.el:569-601`: the `find-sibling-file` backport is dead under the Emacs 31 floor. Other stale "Emacs < 29" notes: `doom-lib.el:395,437`, `doom-cli.el:1203`, `lib/files.el:504`, `cli/loaddefs.el:124`.
- `lisp/doom.el:415-420` uses `native-comp-deferred-compilation-deny-list`, which has been obsolete since 29.1.
- `config/init.el` has about 130 commented-out modules that aren't vendored (company, helm, ivy, vterm, …), so uncommenting any of them fails. Trim it to the vendored set.
- No `package!` for solaire or yasnippet exists, yet `modules/term/ghostel/config.el:17-21` hooks `solaire-global-mode-hook` (and `ghostel-tests.el` tests that path), and `config/config.el:240` suppresses yasnippet warnings.
- `bin/doom-doctor:298` checks the `:local-repo` recipe key, which no longer exists. `:168-179` warns about global `insteadOf`, which can't apply because package git runs with `GIT_CONFIG_GLOBAL=/dev/null`. `:243` suggests `vterm-shell`, but ghostel is used.
- Stale docstrings: `bin/doom:118` ("byte-compilation"), `bin/doom:136` ("cloned doomemacs/core"), `doom-packages.el:14-15` ("wizard … private config"), `bin/doom-sync:37-38` ("then recompile").
- `bin/doom:295` `defcli-alias! doc doctor` duplicates the alias that `bin/doom-doctor:42` already defines.
- `lisp/doom-packages.el:761-778`: the straight.el migration runs on every sync. It is harmless, but it is permanent transition code; give it a removal date.

### Q6. Byte-compile warnings (Low)
- Obsolete in 31.1: `when-let` at `utils/autoload.el:206` and `lisp/lib/help.el:294`; `if-let` at `utils/autoload.el:240`.
- Let-bindings of variables that are not yet special would become lexical if the files were compiled: `doom-packages.el:489` (`autoload-compute-prefixes`), `doom-cli.el:1399` (`doom-cli--loading`, defvar'd at `:1861`) and `doom-cli.el:996` (`inhibit-trace`). Move the defvars up.
- Unused bindings: `doom-cli.el:594,1472,2175`, `doom-modules.el:370`, `java/config.el:55,89,92,98`, `lib/themes.el:9`.

### Q7. Shell and CI robustness (Low)
- `tests/canary.sh:59`: the result of `cp --update=none "$GRAMMARS"/* … 2>/dev/null` is ignored. A failed copy later shows up as a misleading tree-sitter failure in smoke.
- `tests/smoke.sh:42` starts `emacs --daemon` with no `timeout`, and the prompt-to-error advice is installed only after startup, so an init-time prompt hangs until the 90-minute job timeout. The EXIT trap's `emacsclient` (`:23`) also has no timeout. `bc` (`:44`) is never checked for.
- `.github/workflows/ci.yml:16,69` and `canary.yml:44` use `purcell/setup-emacs@master`, the only action not pinned to a commit SHA. Pin it.
- `ci.yml:52`: the comment says "cloned by the next step", but the clone is the previous step.

### Q8. Naming and comments in personal modules (Low)
- Prefixes are mixed: `m-`, `m--`, `mm--`, `mtime/`, `my-`, `my/`, `prot-`, and `+java/` for constants. The globals `jdtls-command-contact` and `jdtls-initialization-options` (`java/config.el:55,73`) are unprefixed and could collide with a jdtls package.
- `gis/autoload.el:928-930` has a copy-pasted docstring ("Run `git remote prune origin'…" on a function that runs `gis prune BRANCH`). It also uses camelCase locals (`branchName`).
- `utils/autoload.el:1`: the header names `minh/minh-utils/`, but the file lives in `minh/utils/`.
- Many comments narrate history ("used to…", timings) rather than intent, against the 1–2-line comment rule. Examples: `gis/autoload.el:137-147,241-253,270-276,640-646`, `utils/autoload.el:10-28`, the 12-line defvar docstring at `gis/config.el:18-30`, and `config/config.el:65-75`. That history belongs in commit messages.
- `utils/autoload.el:43`: `my-tmp-dir "/tmp/minh/"` is a predictable shared-/tmp path that is wiped on reboot. Prefer a directory under `doom-cache-dir`.

---

## 3. Performance

No high-severity issues. Timings were measured in `emacs --batch -Q`, so treat them as upper bounds.

### P1. Every ESC or C-g restarts all flymake backends (Medium)
- Where: `modules/checkers/syntax/config.el:3-8`, `(add-hook! 'doom-escape-hook :append (defun +syntax-check-buffer-h () ... (flymake-start t)))`. The docstring says "in normal mode", but the evil state is never checked.
- Impact: in elisp buffers checkdoc runs synchronously: 61 ms on `lisp/doom-cli.el` and 24 ms on `lisp/doom-packages.el`. The byte-compile backend kills and respawns a child `emacs --batch` each time, and eglot buffers republish every diagnostic. Flymake already re-checks after edits and on save.
- Fix: drop the hook, or only restart when `buffer-chars-modified-tick` has moved since the last check.

### P2. Sync, install and upgrade fetch repos one at a time (Medium)
- Where: `lisp/doom-packages.el:741-747` (via `:241-277`) runs one blocking `git fetch --depth 1` plus a checkout per repo.
- Impact: a fresh install clones about 38 repos in series, an estimated 30–60 s. The 8-job pool in `doom-packages--ls-remote-all` (`:856-894`) already exists for bump.
- Fix: reuse that pool for fetch+checkout, then verify and print in a fixed order once all jobs finish.

### P3. vc-gutter debounce includes `(point)` (Low-Medium)
- Where: `modules/ui/vc-gutter/config.el:112-127`. Because the key includes `(point)`, any cursor move followed by ESC or a window switch starts a `git diff`. Flydiff (`:72`) and the insert-exit hook (`:143-147`) already cover this, and it stacks on top of P1 for the same ESC.
- Fix: key on `buffer-modified-tick` plus the vc props.

### P4. Each magit refresh repeats vc/diff-hl work (Low-Medium, *plausible*)
- Where: `modules/tools/magit/autoload.el:126-157` and `vc-gutter/config.el:129`. Each visible file buffer gets a synchronous `vc-refresh-state` plus up to two `diff-hl-update`s per stage, unstage or commit.
- Fix: keep only one of `+vc-gutter-update-h` and `diff-hl-magit-post-refresh`, and defer `vc-refresh-state` to idle.

### P5. LSP optimisation mode turns off when any one server shuts down (Low-Medium)
- Where: `modules/tools/lsp/+eglot.el:41,47` call `(+lsp-optimization-mode -1)` unconditionally. For example, when gopls shuts down, jdtls is left on 64 KiB reads and the lower GC threshold.
- Fix: only disable it when no live servers remain in `eglot--servers-by-project`.

### P6. Flymake modeline segment scans all overlays on every redisplay (Low)
- Where: `config/modules/minh/modeline/config.el:8-40`. `(flymake-diagnostics)` walks every overlay each time. Measured: 0.07 ms at 100 diagnostics, 0.54 ms at 1000, 1.5 ms at 3000.
- Fix: cache the counts and recompute them when flymake reports.

### P7. Eager startup loads (Low)
- `config/config.el:3,128,129` enable `global-ecoin-mode`, `pulsar-global-mode` and `editorconfig-mode` at the top level, and `dashboard/config.el:35` does `(require 'calendar)` on every startup. Together that is about 15–17 ms.
- Fix: move them to `doom-first-buffer-hook`, `doom-first-input-hook` and `doom-first-file-hook`, and compute the date without `calendar`.

### P8. Serial byte-compilation in sync (Low)
- Where: `lisp/doom-packages.el:436-455` compiles with one child Emacs per package, in series (magit alone is 0.66 s). Full rebuilds take roughly 10–20 s.
- Fix: compile independent packages at the same toposort depth in parallel.

### P9. CI (Low)
- The `coverage` job re-runs the whole suite on every push and PR. Limit it to pushes to master, or run it nightly.
- `tests/run.sh` runs its 52 files one after another (20.9 s), and the bump tests run twice (S10). Run the files in parallel with `xargs -P`.
- `canary.yml:76-81`: an exact cache-key hit never re-saves, so every daily run restores the same stale `.local/packages` and the rebuild work grows each day. Add `-${{ github.run_id }}` to the key and keep the `restore-keys` prefix.

### P10. Plausible, unmeasured
- `lisp/doom.el:467-470`: there is no idle-time GC after startup, so with large heaps (jdtls plus magit) GC pauses can land while typing. Measure with `garbage-collection-messages` first.
  - Won't do (2026-12-10): measured in a live session with jdtls, 3 Java buffers and magit: about 1 GC every 1.5 min, averaging 28–30 ms per pause (32 MB threshold while LSP runs). That is below the ~50 ms bar where idle GC would pay off. Revisit if typing stutters appear.
- `modules/tools/magit/config.el:165` disables `long-line-threshold` in magit status, while `config/config.el:131-140` turns on `visual-line-mode` in magit buffers. Expanding a minified diff line may stall redisplay.

---

## 4. SOLID and DRY

SOLID is read here as cohesion, coupling, module boundaries and open/closed. Mostly-unchanged upstream internals (`doom-cli.el`, `defcli!`) are deliberately out of scope, since refactoring them would make upstream diffs harder.

### S1. The bump/canary/CI contract is scraped human text (Medium)
- Producer: `lisp/doom-packages.el:1185` "All pins are current", `:1195` "%d of %d repos have updates", `:1189` the item format, and `:1226` the canary marker.
- Consumers with their own copies: `tests/canary.sh:17,84,86`, `.github/workflows/canary.yml:103`, `tests/canary-guard-test.sh:30-34` (a stub repeating the strings) and `packages-bump-tests.el:44,168,401`.
- Risk: rewording one `print!` turns every no-update canary into "FAILED at step bump", or empties the CI summary. No test catches it, because the guard test runs against a stub instead of the real producer.
- Fix: have `bump --canary` write a machine-readable result (e.g. a `DOOM_CANARY_RESULT` file with `updated=N`, `failed=N`, `step=X`), or use distinct exit codes. At minimum, add one test that feeds the real `doom-packages-bump` output to canary.sh's parser.

### S2. Core depends on the test tree; `canary?` flag argument (Medium)
- Where: `lisp/doom-packages.el:1230-1253` hardcodes `tests/smoke.sh`, `tests/run.sh`, `DOOM_LITE_CONFIG`, `DOOM_LAYOUT_FIXTURE_SKIP=1` and the marker protocol. `doom-packages-bump` (`:1166-1224`) branches on `canary?` at 4 points.
- Fix: keep the post-steps in a data table built by `bin/doom-bump` or a `tests/` driver. Split `doom-packages-bump-canary` out, with both calling a shared `--apply-bump`.

### S3. `doom-packages.el` mixes the package backend with the release workflow (Medium)
- Where: about 650 of the file's 1581 lines (`:849-1495`) are the bump/push/rollback workflow: ls-remote fan-out, pin rewriting, user-identity commits and pushes, patch-id relocation, and the rollback store. These have different git configs and different callers (only 3 bin scripts).
- Fix: move them to `lisp/doom-packages-bump.el`, required only by `bin/doom-bump`, `doom-rollback` and `doom-upgrade`. Behaviour stays the same.

### S4. Four `package!` form scanners (Medium)
- Where: `lisp/doom-packages.el:627-650`, `:903-921` and `:1363-1382`, plus a grep/sed extraction in `ci.yml:34-36,88-90`. They already disagree on read-error recovery (none, `(1+ beg)` and `(1+ (point))`), and the CI copy only works if `:repo` and `:pin` sit within 3 lines of the head.
- Fix: write one `doom-packages--map-package-forms (fn &optional file)` and build the three callers on it. CI can then use a 3-line `emacs --batch` that reuses it.

### S5. Pin lookup and pin rewrite are copy-pasted (Medium)
- Where: `lisp/doom-packages.el:923-943` (`--rewrite-pin`) vs `:945-955` (`--check-pin-form`). Their error messages have drifted, and only the rewrite binds `utf-8-unix` and the elisp syntax table, so the check and the write can read the file differently.
- Fix: one `doom-packages--locate-pin (package old)` returning (FILE BEG END MATCH-BEG MATCH-END), used by both.

### S6. Host mapping hardcoded beside its data table (Medium, open/closed)
- Where: `doom-packages-host-urls` (`:49-52`) exists, yet `doom-package-homepage` (`:699-703`) and `--bump-plan` (`:998-999`) hardcode `codeberg.org`/`github.com`. The default host is repeated at `:133,156,176`.
- Fix: one plist per host (`:clone`, `:web`, `:compare`), plus `doom-packages--recipe-host` and `doom-packages--web-url` helpers.

### S7. Rollback record is an untyped plist switched on in 4 places (Medium)
- Where: constructors at `:1218-1220`, `:1305-1309` and `:1322-1324`, each repeating `:time (format-time-string "%FT%T%z")`. `pcase` dispatch happens in `--relocate-bump-commits`, `--rollback-preflight`, `--rollback-describe` and `--rollback-apply`. The two `bump` shapes are told apart only by whether `:commits` is present. The `up` record is written by `bin/doom-upgrade:34`, but its lifecycle lives in core.
- Fix: write one `--make-record` that stamps the time, and a handler alist (or `cl-defmethod`) per type. Give the legacy files-only variant a name of its own (`'bump-files`).

### S8. bin scripts reach into private `doom-packages--` internals (Medium)
- Where: `bin/doom-upgrade:21,25,30` repeats the dirty check (also at `doom-packages.el:1029,1336,1359`) and calls `--checkout-head`. `bin/doom-gc:18-33,53` uses `--eln-output-path` and `--check-built`. The bin scripts can't be byte-compiled, so a rename silently breaks them.
- Fix: add public `doom-packages-upgrade (dir)` and `doom-packages-gc-eln` functions, and keep the bin scripts to argument parsing and output.

### S9. `gis/autoload.el`: 1073 lines, six responsibilities, copy-pasted prompts (Medium)
- The branch-picker prelude is copied 5 times (`:873,885,929` with `consult--read`; `:986,1015` with `completing-read`), so prompts behave differently depending on the command. `"--progress"` is appended by hand at 8 call sites.
- The file mixes config parsing, a process runner, status buffer management, parsing, vtable rendering and transients.
- 6 transient suffixes only wrap existing commands. `gis--parse-modules` (`:113-131`) has two branches that differ only by file name and regex.
- Fix: add `gis--read-branch (prompt)` (with `:require-match`), and let `gis--call-gis-function` add `--progress` by default. Split the file into an `autoload/` directory (`run`, `status`, `render`, `commands`) plus `+transient.el`. Have transient prefixes name the commands directly.

### S10. Test bootstrap duplicated; bump tests run twice (Medium)
- 48 of 52 unit files define their own root path, 31 load `doom-lib.el` by hand, and the three package suites each rebuild temp dirs, print stubs, a git identity and commit helpers (`packages-api-tests.el:8-26`, `packages-backend-tests.el:8-60`, `packages-bump-tests.el:8-72`). The print stubs have already drifted.
- `packages-rollback-tests.el:5` `load`s `packages-bump-tests.el`, and `run.sh` runs each file with selector `t`, so all 27 git-heavy bump tests run twice on every run, locally and in both CI jobs.
- Fix: add `tests/test-helper.el` (root, core loader, temp dirs, git env, recording print stubs), and move the bump harness into `tests/packages-harness.el` without `ert-deftest`s.

### S11. Personal-module boundaries (Medium)
- `config/config.el` does work for existing modules:
  - `:116-126` adds `auto-mode-alist` entries for modes defined in `minh/majormodes`, so disabling majormodes leaves those entries pointing at undefined modes;
  - `:128` enables `pulsar-global-mode` apart from `minh/pulsar`;
  - `:17-24` binds evil `c`, while `minh/keybindings` claims to hold every `map!`;
  - the flymake "!" suppression is split between `config.el:76-79` and `eglot/config.el:21-22`.
- Modules call each other's private `--` helpers without declaring the dependency: gis uses `mm--get-file-names` and `prot-common-crm-exclude-selected-p`, modeline uses `m--truncate-my-project-path`, and keybindings uses `m--open-lines` and `m--drag-line`.
- Fix: move each piece into its owning module, and give the shared utils helpers public names.

### S12. CI layout knowledge duplicated (Medium)
- The "Install Evil at the pinned commits" step is copied in `ci.yml:28-42` and `:83-96`. `'31.1'` and `build-31.1` are hardcoded at `ci.yml:26,32,54,81,86` and in `packages-layout-tests.el:13`, while `canary.yml` already uses `env.EMACS_VERSION` and `tests/packages-paths.el` claims to be "the only place that knows the packages layout".
- Fix: set a workflow-level `EMACS_VERSION`, use a `tests/ci-install-pinned.sh` script, and have the layout test call `tpp-build-dir`.

### S13. Smaller duplication (Low)
- The gis key table is listed twice (`keybindings/config.el:125-137` and `:140-151`); keep one alist and loop it into both maps.
- `(setq-local doom-real-buffer-p t)` is added as an anonymous lambda 4 times (`keybindings/config.el:199,200,208`, `gis/config.el:9`). Use one named hook function, which can also be removed later.
- In `doom-packages.el`: the `delete-dups … :files` expression appears 3× (`:1053,1187,1197`, two of them computing the same value), `mapconcat … :packages` 4×, and the push-then-warn block 2× (`:1132-1140`, `:1461-1464`). Near-twins: `--git` vs `--user-git`, and `--head` vs `--checkout-head`.
- `SOCK=doom-smoke`, the live-daemon probe and the env scrub are duplicated between `smoke.sh` and `canary.sh`; share them through a `tests/lib.sh`.
- `pulsar/config.el:13-21` lists `+workspace/switch-to-0..8` and `keybindings/config.el:46-56` unbinds `M-1..M-0` key by key; generate both with `dotimes`. `smoke.sh:70` `MINH_CMDS` is a hand-kept copy of the bound commands.
- Personal code depends on the internals of built-in and third-party packages: `eglot--languages` and `eglot--servers-by-project` (`java/config.el:99,102`), advice on `xref--show-xrefs`, `flymake--severity`, and `vc-git--symbolic-ref`. Collect these in one place, or cover each with a smoke check, so a point release fails loudly.

---

## 5. UI and UX

### Keybindings

#### U1. `m` (set marker) no longer works in normal state (Medium)
- Where: `keybindings/config.el:13-14`, `:map global-map :n "mhh" #'highlight-regexp :n "mhu" ...`. That makes `m` a prefix in global-map's normal-state auxiliary map, which outranks `evil-set-marker`. Verified in batch: `ma` resolves to nil.
- Fix: the same commands already exist at `SPC m h h/u` (`:88-90`), so delete lines 13-14. If a non-leader key is wanted, use `g'h`.

#### U2. The personal `SPC m` group shadows the localleader (Medium)
- Where: `doom-localleader-key` is `"SPC m"` (`modules/doom/compat/+keybinds.el:20`), and `keybindings/config.el:86-93` binds `SPC m x/h/p/G/g`. A complete command in the leader map shadows a longer localleader sequence, as the reviewer verified with a batch precedence test.
- Impact: in smerge buffers `SPC m p` opens podel instead of `smerge-prev`, and in Go buffers `SPC m g f/d/a` can't be reached because `SPC m g` runs `gis/find-modified-files`. The group also has no which-key label.
- Fix: move the personal group to a free prefix (e.g. `SPC k`), or set the localleader to `,`, and add a `:desc`.

#### U3. Insert-state `C-r` replaced globally once eshell loads (Medium)
- Where: `keybindings/config.el:29`, `(:after eshell :map evil-insert-state-map "C-r" #'consult-history)`.
- Impact: `evil-paste-from-register` (`C-r "`, `C-r 0`) is lost in every buffer partway through a session, and outside comint/eshell the key just errors ("No history configured").
- Fix: `(:after eshell :map eshell-mode-map :i "C-r" #'consult-history)`.

#### U4. Dired `:leader` block leaks globally (Medium)
- Where: `keybindings/config.el:63-71`. `:leader` drops `:map` and `:states` (`+keybinds.el:226-239`), and macro-expansion confirms this.
- Impact: `SPC y` is bound in every buffer once dired has loaded, and outside dired it fails with "No file on this line". Dired's `C-t` stays bound, while a meaningless `SPC C-t` is unbound instead.
- Fix: use `:localleader` or a plain `:n` key on `dired-mode-map`, and move `"C-t" nil` into a separate `(:map dired-mode-map ...)` without `:leader`.

#### U5. `gis/delete-branch` has no confirmation (Medium)
- Where: `gis/autoload.el:873-882`. A single non-strict `consult--read` is followed by `(format "yes | %s rm %s" ...)` across all modules. With vertico, a partial name plus RET picks the top candidate.
- Fix: `:require-match t` plus `(yes-or-no-p (format "Delete branch %s in all modules? " ...))`.

#### U6. Wrong which-key labels (Low-Medium)
- `keybindings/config.el:103` labels calc "Switch terminal buffer", and it also silently overrides the default `SPC t c` fill-column toggle (`+evil-bindings.el:393`).
- `:92-93` labels both `SPC m G` and `SPC m g` "gis status", but `g` runs `gis/find-modified-files`.
- `:85` labels `SPC .` "Project Find my temp files", but it runs `m/find-file-in-project-root`.

#### U7. `]e`/`[e` pair broken (Low)
- `keybindings/config.el:30` rebinds `]e` to `consult-flymake` (a picker), while `[e` is still `previous-error`, and `next-error` in compilation/grep buffers loses its key. Put the picker on a leader key or on `]E`.

### CLI

#### U8. `doom bump --canary` is labelled "Dry run" but modifies the live install (Medium)
- Where: `bin/doom-bump:11`. Run in the installed checkout, it rewrites pins and runs `doom sync` with no rollback record (`doom-packages.el:1206`). Afterwards `doom up` refuses (dirty tree) and `doom rollback` says "Nothing to roll back".
- Fix: relabel it ("modifies the working tree; meant for a scratch worktree"), refuse when run in the active install unless `-!` is given, and print the undo command.

#### U9. Documented exit codes are never produced (Low-Medium)
- Where: `bin/doom:147-158` documents codes 1/3/4/5/6. `lisp/doom-cli.el:1913-1915` returns a fixed `2` for every `user-error`/`doom-cli-error` and discards the handler's value, and `bin/doom-doctor:334` always exits 0.
- Fix: return the handler's code, and make doctor exit 1 when it found errors.

#### U10. Wrong or vague next-step messages (Low-Medium)
- `utils/autoload.el:199` says "`fd' not found … run `doom env'", but `doom env` without an argument fails. The real fixes are to install fd, or to run `doom sync --env` from a shell where fd is on PATH and restart. This is `SPC SPC`, the first command a new machine will hit.
- `bin/doom-upgrade:28` says "git pull failed; resolve it …, then run doom sync". A manual pull then leaves no rollback record. Suggest "then rerun `doom up`".
- `lisp/doom-packages.el:1196` asks `"Bump them?"`, but `y` commits, syncs, smoke-tests and **pushes**. Say so in the prompt. The "Restart Emacs and test" hint (`:1223`) is printed before sync, so it scrolls away; print it after a successful push.

### doctor and onboarding

#### U11. Doctor problems are not counted (Medium)
- `bin/doom-doctor` uses `(print! (warn|error ...))` instead of `warn!`/`error!` at lines 84, 94, 119, 122, 139, 147, 155, 228, 234, 259 and 263. So "Your temporary file directory is not writable!" can appear right above "Everything seems fine, happy Emacs'ing!".
- Fix: use `warn!`/`error!` throughout.

#### U12. Doctor gives backwards advice in the README's explicit-checkout workflow (Medium)
- `bin/doom-doctor:130-150`: with `DOOMDIR=$PWD/config/` exported and `~/.config/doom` present, it says the `$DOOMDIR` directory "will be ignored". In fact `$DOOMDIR` wins (`lisp/doom.el:143-144`). The same run also warns about a "non-standard location" (`:84`) and "another Emacs config" (`:94`), both of which are expected in that workflow.
- Fix: skip these checks when `DOOMDIR`/`EMACSDIR` are set explicitly.

#### U13. Missing `~/.llama-key` is not reported (Medium-Low)
- `config/config.el:5,11` set the API key options to the path `"~/.llama-key"`. When that file is unreadable, ecoin and gemit fall back to using the string itself as the bearer token, so the user sees "API key rejected" with no file named. That contradicts README.md:77.
- Fix: set the key only when `(file-readable-p "~/.llama-key")`, and otherwise show a `display-warning` that names the file.

#### U14. Docs and hints that don't match reality (Low)
- README.md:9 says rg and fd are "recommended", but doctor makes a missing rg an error, and `SPC SPC` refuses to run without fd. State the real requirements.
- Module doctors only check gopls, while `minh/eglot` starts jdtls, pyright/pylsp and typescript-language-server too. Add `executable-find` checks with install hints. `modules/lang/java/doctor.el:5` still says "Emacs 29.1+".
- `static/QUICKSTART_INTRO:11-12` says `SPC h d m` opens the module README, but it opens dired and no README ships; it also says `doom upgrade`, while the README teaches `doom up`.
- `config/init.el:6-14` mentions `SPC h d h` and `C-c c k/d`, which are not bound.
- `config/packages.el:5` says to "edit its `:pin`", but the documented workflow is `doom bump [PACKAGE]`.

### Visual and accessibility

#### U15. Comment face fails contrast on the configured theme (Medium)
- `config/modules/minh/faces/config.el:10` sets `font-lock-comment-face` to `"DarkGray"` on `modus-operandi` (white), about 2.35:1, well under WCAG AA's 4.5:1. The face is reused for `SPC SPC` directory columns, the dashboard, and workspace messages.
- Fix: drop the override (modus is built to meet AA), or use `#595959` or `:inherit shadow`.

#### U16. diff-hl colours are nearly invisible and lost on theme switch (Medium)
- `faces/config.el:26-28` runs `set-face-foreground` with `"green"`/`"red"`/`"blue"` once, after diff-hl loads. `vc-gutter/config.el:44-50` strips the backgrounds, so pure green on modus's `#f2f2f2` fringe is about 1.2:1. `load-theme` resets these colours (verified in batch), so after `SPC h t` the marks lose their colour.
- Fix: use `custom-set-faces!` with `:inherit success/warning/error`, or with theme-appropriate hex colours.

#### U17. Emoji-only indicators (Low)
- `modeline/config.el:63,111-118` ("🌿📁📄✱🔒") and `dashboard/config.el:38,51` ("🕒", and "🗓️" with VS16) render as tofu under `-nw` or with fonts that lack emoji. They are the only branch, file and read-only indicators, and the dashboard centring miscounts VS16.
- Fix: choose glyph vs text with `char-displayable-p`.

---

## Checked and fine

- Every `#'command` in `map!`/`define-key!` resolves: 877 symbols checked.
- `doom up`/`bump`/`rollback` refusals, dirty checks, per-repo commits, pin-comment dropping, the push-only-after-sync-and-smoke chain, patch-id relocation and the revert-conflict undo all match the README.
- The canary's exit codes (2 refused, 1 failed step), log retention (30), worktree reset with `.local` kept, and flock all match the README.
- Optional-file handling for the Eclipse profile, java-debug jar, Lombok jar, fd ignore file and `m-catcmd-file` matches the README; `~/.llama-key` is the exception (U13).
- `doom bump` already resolves upstream with 8 parallel `ls-remote` jobs. gis runs its processes asynchronously. Startup core load costs about 10 ms, with nothing significant to gain there.

## Not reviewed in depth

- Inherited upstream internals: `lisp/doom-cli.el`, most of `doom-lib.el` and `doom-emacs.el`, and most of `+evil-bindings.el`.
- The vertico/corfu module configs, popup rules beyond two, and the rendered `doom help` output.
- `early-init.el`, `bin/doom-info`, `bin/doomscript`, and the coverage tooling.
- Pulsar's `ansi-color-blue` face before `ansi-color` loads (worth a quick GUI check).
