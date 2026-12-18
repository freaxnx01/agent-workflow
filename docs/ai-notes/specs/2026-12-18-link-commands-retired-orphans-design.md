# link-commands: retire pre-manifest orphans — design (#315)

## Intent

`setup/link-commands.sh` prunes only paths listed in
`~/.claude/.agent-workflow-commands-manifest`. The manifest arrived in #220
(`e17b967`, 2026-08-01). Any command installed before then and removed from
`commands/` since (the 20 `gh/*` + `fj/*` files merged away in #215, plus
`advisor.md` and `process-feedback.md`) is invisible to the prune forever, and
stays invocable with stale behaviour.

Goal: retire those orphans on the next install, without ever touching a file
this installer did not place (`capture-todo.md` is a concrete hand-authored
file in the same directory).

## Goals / non-goals / anti-goals

- **Goal:** a re-run of `link-commands.sh` removes every installer-placed copy
  or dangling link of a retired command, and prints one line per removal.
- **Goal:** a same-path file whose content was edited locally survives, with a
  one-line "kept" notice.
- **Non-goal:** widening the manifest prune to "any `*.md` under `$DEST_DIR`".
- **Non-goal:** a generator script or CI job that keeps the retired list
  current. Every removal after #220 is already caught by the manifest.
- **Anti-goal:** deleting a file that is not byte-identical to a revision this
  repo shipped at that path.

## Approaches

1. **Frozen blob list in the repo (chosen).** `setup/retired-commands.txt`
   holds `<git-blob-sha1> <rel-path>` for every blob any retired path ever had
   (65 lines, 26 paths, computed from full history on 2026-12-18). The
   installer hashes the installed file with `git hash-object` (works without a
   repo) and deletes it only on a match for that path.
2. **Runtime history lookup.** Run `git log --raw` over `$REPO_DIR` at install
   time. Rejected: needs full history at install time; CI checkouts and the
   pipeline's checkout (`agent-implement.yml:567`, no `fetch-depth`) are
   shallow, so tests and some installs would silently match nothing.
3. **Path-only list.** Delete any file at a listed path. Rejected: a user who
   edited an old command by hand would lose it; the issue's manual cleanup was
   safe precisely because it checked content.

## Design

- **Data:** `setup/retired-commands.txt`. `#` lines are comments; the header
  carries the regeneration one-liner. Data lines: 40-hex blob sha, one space,
  path relative to `commands/`. No `README.md` paths (the installer never
  installs them).
- **Location seam:** `RETIRED_COMMANDS_LIST` env var, default
  `$REPO_DIR/setup/retired-commands.txt`, mirroring the existing `REPO_DIR`
  test seam. Missing file → the pass is skipped silently (old checkouts).
- **New step 3c in `link-commands.sh`**, after the manifest prune, as a
  function `retire_pre_manifest_orphans`. For each distinct listed path not in
  the current source set:
  - absent → nothing.
  - symlink, target exactly `$SRC_DIR/<rel>` and dangling → `rm`, print
    `  removed <rel> (pre-manifest link orphan)`.
  - other symlink → left alone, no output.
  - regular file whose `git hash-object` is one of the path's listed blobs →
    `rm`, print `  removed <rel> (pre-manifest orphan, matches a shipped revision)`.
  - regular file, no match → kept, print
    `  kept    <rel> (once shipped by agent-workflow, but locally modified — delete by hand if unwanted)`.
  - `git` not on `PATH` → regular files are skipped (kept), symlinks still
    handled.
- Never fails the install: any per-file hash error counts as "no match".
- Idempotent: a second run finds nothing to remove and prints nothing for
  removed paths.

## Tests (`tests/run-script-tests.sh`, `setup/link-commands.sh` section)

Scratch-HOME pattern already used there, plus a scratch list via
`RETIRED_COMMANDS_LIST` whose sha comes from `git hash-object --stdin`:

- matching copy orphan removed, output says so;
- same path, edited content → survives, output has `kept`;
- dangling symlink into `$SRC_DIR` on a listed path → removed;
- dangling symlink elsewhere on a listed path → survives;
- unlisted hand-authored file → survives;
- second run → no `pre-manifest` line;
- missing list file → install still exits 0;
- the real `setup/retired-commands.txt` is well formed and lists no path that
  exists in `commands/` today.

## Left to the builder

Exact function decomposition and variable names; keep the script's existing
style (`set -euo pipefail`, no `IFS` change, `echo` lines as the rest).
