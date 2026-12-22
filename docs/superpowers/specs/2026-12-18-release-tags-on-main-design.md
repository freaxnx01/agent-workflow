# Release tags only on `main` — design (#300)

## Problem

Issue #300 found that `v1.11.1`, `v1.12.0` and `v1.13.0` are not ancestors of
`main`. Three fixes and three `chore(release):` commits existed only on that
release line.

The state of the repo on 2026-12-18:

- **Every v2.x tag is an ancestor of `origin/main`.** The fork is historical.
  Only `v1.11.1`, `v1.12.0`, `v1.13.0` and the moving `v1` tag are off `main`.
- **`main` is protected**, and the repo merges by rebase or squash, never by a
  merge commit (`CLAUDE.md` → Branching Strategy).
- **Recent releases follow a hand-run flow that the recipes do not encode.**
  PR #829 (`chore/release-v2.11.0`) says: "After merge: annotated tag `v2.11.0`
  on the merge commit, tag-only push".
- **The recipes still encode the flow that produced the fork.**
  - `just release` (`justfile:114-125`) commits and tags in one step. On a
    release branch the tag lands on the branch commit. A rebase or squash merge
    gives that commit a new SHA, so the tag stays off `main`.
  - `just push-release` (`justfile:128-132`) runs `git push origin main "v$v"`,
    a direct push to a protected branch.
- **`CHANGELOG.md` on `main` has no `1.11.1`, `1.12.0` or `1.13.0` sections.**
  `CHANGELOG.md:1226` jumps from the 2.x line straight to `1.11.0`. The
  sections exist only at `v1.13.0:CHANGELOG.md:8-25`.

## Goal

A release tag can only be created on, and pushed from, a commit that is
already on `origin/main`, using the repo's own recipes. The shipped v1.x
history is visible on `main` again.

## Design

### 1. Split preparing a release from tagging it

| Recipe | Runs on | Does |
|---|---|---|
| `release` | a release branch, never `main` | regenerates the changelog, commits `chore(release): vX.Y.Z`, **no tag** |
| `tag-release` (new) | `main`, after the release PR merged | fetches `origin`, runs the lineage check on `HEAD`, creates annotated tag `vX.Y.Z` |
| `push-release` | anywhere | fetches `origin`, runs the lineage check on the tag, pushes **only the tag** |

The flow becomes: bump, then `just release` on a branch, then a PR and its
merge, then `git checkout main && git pull`, then `just tag-release && just
push-release`. That is the hand-run flow PR #829 describes, encoded.

`release` refuses to run on `main`. A release commit made there cannot reach
the protected `main` except through a PR, whose merge rewrites the SHA. That is
the same off-main trap again.

### 2. `scripts/check-release-lineage.sh`: the guard, kept out of the justfile

The stack overlay limits inline bash in YAML and recipes. The decision logic
therefore lives in a script with a Layer-1 test.

Env:

- `RELEASE_VERSION` (required): `X.Y.Z`, without the `v`.
- `TARGET` (default `HEAD`): the commit-ish to check. This is the commit about
  to be tagged, or an existing tag about to be pushed.
- `MAIN_REF` (default `origin/main`): the test seam, and the ref that defines
  "on main".

Checks, in order, each one a guard clause:

1. `RELEASE_VERSION` is set and matches `^[0-9]+\.[0-9]+\.[0-9]+$`, otherwise
   exit 2.
2. `TARGET` resolves to a commit and `MAIN_REF` resolves, otherwise exit 2.
3. `TARGET` is an ancestor of `MAIN_REF`, otherwise exit 64. The message names
   the commit, says it is not on `MAIN_REF`, and says to tag the merged commit
   on `main`.
4. `VERSION` at `TARGET` equals `RELEASE_VERSION`, otherwise exit 65. This
   catches tagging `main` before the release PR merged, or with a stale
   `VERSION`.

Exit 0 prints a single line `ok: <sha> is on <MAIN_REF> and carries VERSION
<v>`. The script never tags, pushes or fetches. Fetching stays in the
recipes, so the test needs no network.

### 3. Reconcile the v1.x history, in the only reversible way

Copy the three missing sections verbatim from `v1.13.0:CHANGELOG.md:8-25` into
`CHANGELOG.md`, directly above `## [1.11.0]`.

## Non-goals

- **No retagging, deleting or re-creating** `v1.11.1`, `v1.12.0`, `v1.13.0`
  or `v1`. Published tags are a public interface, and moving them is a one-way
  door.
- **No merge (e.g. `-s ours`) to make the old tags ancestors.** That is a
  merge commit on `main`, which `CLAUDE.md` forbids. The fixes themselves are
  already on `main` in evolved form (verified in #300).
- **No change to `.github/workflows/release.yml`.** A CI-side lineage check on
  tag push would also be useful. But the implement run's App token cannot push
  workflow files (#469), and the recipe guard covers the documented flow.
- **No edits to `CLAUDE.md`, `SKILL.md`, `.ai/stacks/ci.md` or
  `.github/copilot-instructions.md`.** They are regenerated from upstream
  ai-instructions.
- **No change to the stranded `## [Unreleased]` block at `CHANGELOG.md:614`.**
  It holds live hand-written entries. Moving it is a separate decision.

## Testing

`tests/run-check-release-lineage-tests.sh` builds a throwaway repo in
`mktemp -d`, with hermetic git config as in `tests/run-game-release-tests.sh`,
and uses `MAIN_REF=main`. It is discovered by `tests/run-all.sh`
automatically. It covers:

- pass on `main`
- off-main branch commit gives 64
- original commit of a rebased branch gives 64
- `VERSION` mismatch gives 65
- missing or malformed `RELEASE_VERSION` gives 2
- unknown `TARGET` gives 2
- unknown `MAIN_REF` gives 2
- an annotated tag as `TARGET` passes

A justfile contract case asserts:

- `push-release` no longer contains `push origin main`
- `release` no longer contains `git tag`
- `tag-release` and `push-release` call the script
