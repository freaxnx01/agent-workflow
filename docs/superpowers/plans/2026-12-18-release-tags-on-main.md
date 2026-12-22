# Release Tags Only on `main`: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The repo's own release recipes can only tag, and push a tag for, a
commit that is already on `origin/main`. The three v1.x releases that never
reached `main` get their changelog sections back.

**Architecture:**

- A pure check script, `scripts/check-release-lineage.sh`. It makes no network
  calls and never tags or pushes.
- The justfile splits `release` into prepare (on a branch, no tag) and a new
  `tag-release` (on `main` after merge).
- `push-release` pushes only the tag.
- Both `tag-release` and `push-release` run the check first.

**Tech Stack:** Bash 5 (`set -euo pipefail`), git, just, Layer-1 tests
discovered by `tests/run-all.sh`.

**Spec:** [`docs/superpowers/specs/2026-12-18-release-tags-on-main-design.md`](../specs/2026-12-18-release-tags-on-main-design.md)

## Global Constraints

- Every new script starts with `#!/usr/bin/env bash`, `set -euo pipefail` and `IFS=$'\n\t'`, and passes `shellcheck -x -e SC1091`.
- Exit codes of `check-release-lineage.sh`:
  - `0`: ok
  - `2`: usage or unresolvable input
  - `64`: target not on `MAIN_REF`
  - `65`: `VERSION` at the target does not match
- The script never runs `git fetch`, `git tag` or `git push`.
- Do **not** edit `CLAUDE.md`, `SKILL.md`, `.ai/stacks/ci.md`, `.github/copilot-instructions.md` (regenerated upstream) or anything under `.github/workflows/`.
- Do **not** touch the tags `v1`, `v1.11.1`, `v1.12.0` or `v1.13.0`, and do not add a merge commit.
- Do **not** move or edit the `## [Unreleased]` block at `CHANGELOG.md:614`.

## Review Focus

- **`TARGET` is an annotated tag name** (the `push-release` case). The check must peel it to its commit (`"$TARGET^{commit}"`), not compare the tag object. Pinned by the `annotated tag as TARGET passes` case in Task 1.
- **The commit was rebase-merged.** The branch commit is not on `main` even though identical content is. The guard must reject the branch SHA. Pinned by the `rebased-away original commit gives 64` case in Task 1.
- **`tag-release` runs before the release PR merged**, so `main` still carries the old `VERSION`. The guard must give exit 65, not a tag. Pinned by the `VERSION mismatch gives 65` case in Task 1.
- **`VERSION` has a trailing newline or CRLF.** The comparison strips whitespace (`tr -d '[:space:]'`). Pinned by the `VERSION with CRLF still matches` case in Task 1.
- **`release` is run on `main` by habit.** It must refuse before writing anything. Pinned by the justfile contract case in Task 2.

---

### Task 1: `scripts/check-release-lineage.sh` and its Layer-1 tests

**Files:** `scripts/check-release-lineage.sh`, `tests/run-check-release-lineage-tests.sh`

**Interfaces:**

- Produces `scripts/check-release-lineage.sh`. It is invoked with env only, no
  arguments:
  - `RELEASE_VERSION=X.Y.Z` (required, no leading `v`)
  - `TARGET` (default `HEAD`; any commit-ish, including an annotated tag)
  - `MAIN_REF` (default `origin/main`)
- On exit 0 it prints exactly one line to stdout:
  `ok: <12-char sha> is on <MAIN_REF> and carries VERSION <X.Y.Z>`.
- On failure it prints one line to stderr starting with `error:`, and exits
  `2`, `64` or `65`.

- [ ] **Step 1: Write the failing test runner**

  Copy the harness from `tests/run-game-release-tests.sh:16-79`: the
  pass/fail counters, `assert_eq`, `assert_contains`, the `mktemp -d` +
  `trap`, the hermetic `GIT_CONFIG_GLOBAL=/dev/null` identity, and a
  `commit` helper. Each case builds a fresh repo with `git init -q -b main`,
  writes `VERSION`, commits, and runs the script with `MAIN_REF=main`.
  Capture `rc` with `|| rc=$?`. The cases and their assertions:

  | Case | Setup | Expect |
  |---|---|---|
  | `on main passes` | VERSION `2.12.0` committed on `main`, `TARGET=HEAD` | rc `0`, stdout contains `is on main and carries VERSION 2.12.0` |
  | `off-main branch commit gives 64` | `git checkout -b chore/release`, commit VERSION `2.12.0`, `TARGET=HEAD` | rc `64`, stderr contains `not on main` |
  | `rebased-away original commit gives 64` | branch commit X with VERSION `2.12.0`; on `main` `git cherry-pick X` (new SHA); `TARGET=X` | rc `64` |
  | `rebased copy on main passes` | same repo, `TARGET=main` | rc `0` |
  | `VERSION mismatch gives 65` | `main` VERSION `2.11.0`, `RELEASE_VERSION=2.12.0` | rc `65`, stderr contains `2.11.0` |
  | `VERSION with CRLF still matches` | VERSION written as `2.12.0\r\n` | rc `0` |
  | `annotated tag as TARGET passes` | `git tag -a v2.12.0 -m v2.12.0` on `main`, `TARGET=v2.12.0` | rc `0` |
  | `missing RELEASE_VERSION gives 2` | unset | rc `2` |
  | `malformed RELEASE_VERSION gives 2` | `v2.12.0` and `2.12` | rc `2` each |
  | `unknown TARGET gives 2` | `TARGET=nope` | rc `2` |
  | `unknown MAIN_REF gives 2` | `MAIN_REF=origin/main` in a repo without a remote | rc `2` |

  End with the summary and `exit 1` on any failure, as the game-release
  runner does.

- [ ] **Step 2: Run it and see it fail**

  Run: `bash tests/run-check-release-lineage-tests.sh`

  Expected: FAIL. The script does not exist, so every case fails.

- [ ] **Step 3: Implement `scripts/check-release-lineage.sh`**

  Start with a header comment naming #300, the env, and the exit codes
  above. Then four guard clauses, in the spec's order:

  1. `RELEASE_VERSION` matches `^[0-9]+\.[0-9]+\.[0-9]+$`.
  2. `git rev-parse -q --verify "$TARGET^{commit}"` and
     `git rev-parse -q --verify "$MAIN_REF^{commit}"`.
  3. `git merge-base --is-ancestor`. The 64 message is
     `error: <sha> is not on <MAIN_REF> — merge the release PR, then tag the merged commit on main (#300)`.
  4. `git show "$sha:VERSION" | tr -d '[:space:]'` compared to
     `RELEASE_VERSION`. A missing `VERSION` at the target is also exit 65.

  Then the `ok:` line. Keep each function at 20 lines or fewer.

- [ ] **Step 4: Run the tests and see them pass**

  Run: `bash tests/run-check-release-lineage-tests.sh && shellcheck -x -e SC1091 scripts/check-release-lineage.sh tests/run-check-release-lineage-tests.sh`

  Expected: all cases pass, and shellcheck prints nothing.

- [ ] **Step 5: Commit**

  ```bash
  git add scripts/check-release-lineage.sh tests/run-check-release-lineage-tests.sh
  git commit -m "feat(release): add a lineage check that a release commit is on main (#300)"
  ```

### Task 2: Split the justfile release recipes

**Files:** `justfile`, `tests/run-check-release-lineage-tests.sh`

**Interfaces:**

- Consumes `scripts/check-release-lineage.sh` from Task 1 (env
  `RELEASE_VERSION`, `TARGET`).
- Produces the recipes `release`, `tag-release` and `push-release`, with the
  behaviour from the spec's table.

- [ ] **Step 1: Add failing justfile contract cases**

  Add these to `tests/run-check-release-lineage-tests.sh`. Extract each
  recipe body from `$ROOT/justfile` with `awk`, from `^<name>:` up to the
  next line that is not indented. Do not require `just` to be installed.

  - `push-release does not push main`: the body does not contain `push origin main`.
  - `push-release pushes only the tag`: the body contains `git push origin "v$v"`.
  - `release does not tag`: the body does not contain `git tag`.
  - `release refuses on main`: the body contains `rev-parse --abbrev-ref HEAD` and `main`.
  - `tag-release exists and checks lineage`: the body contains `check-release-lineage.sh` and `git tag -a "v$v"`.
  - `push-release checks lineage of the tag`: the body contains `check-release-lineage.sh` and `TARGET="v$v"`.

- [ ] **Step 2: Run them and see them fail**

  Run: `bash tests/run-check-release-lineage-tests.sh`

  Expected: the six new cases fail and the Task 1 cases still pass.

- [ ] **Step 3: Rewrite the three recipes**

  Rewrite them at `justfile:114-132` and update the flow comment at
  `justfile:73-75`.

  - **Flow comment:** `just bump-minor && just release` (on a branch), then a
    PR and its merge, then `git checkout main && git pull && just tag-release
    && just push-release`. Add a line that tags are cut only on commits
    already on `origin/main` (#300).
  - **`release`:**
    - Add a guard first: on branch `main`, print
      `release prepares a commit for a PR — run it on a release branch, e.g. git checkout -b chore/release-v$v`
      and exit 1.
    - Keep the existing tag-exists guard, `git-cliff --prepend` and the commit.
    - Drop `git tag`.
    - Finish by printing `committed chore(release): v$v — open a PR; after it merges: git checkout main && git pull && just tag-release && just push-release`.
  - **`tag-release`** (new, documented with a leading `#` comment):
    - read `v`
    - `git fetch -q origin main --tags`
    - refuse if the tag `v$v` already exists, with the same message as `release`
    - `RELEASE_VERSION="$v" TARGET=HEAD scripts/check-release-lineage.sh`
    - `git tag -a "v$v" -m "v$v"`
    - echo `tagged v$v (not pushed) — run 'just push-release'`
  - **`push-release`:**
    - read `v`
    - `git fetch -q origin main`
    - `RELEASE_VERSION="$v" TARGET="v$v" scripts/check-release-lineage.sh`
    - `git push origin "v$v"`
    - Update its `#` comment to say it pushes only the tag, and that
      `release.yml` publishes the release and moves the major tag.

- [ ] **Step 4: Run the tests and lint, and see them pass**

  Run: `bash tests/run-check-release-lineage-tests.sh && bash tests/run-all.sh`

  Expected: all pass. If `just` is installed, also run `just --list` and
  check that `tag-release` appears with its description.

- [ ] **Step 5: Commit**

  ```bash
  git add justfile tests/run-check-release-lineage-tests.sh
  git commit -m "fix(release): tag only merged commits on main and push the tag alone (#300)"
  ```

### Task 3: Restore the v1.11.1 / v1.12.0 / v1.13.0 changelog sections

**Files:** `CHANGELOG.md`

**Interfaces:** none. This is a docs-only change.

- [ ] **Step 1: Insert the sections**

  Insert the output of `git show v1.13.0:CHANGELOG.md | sed -n 8,25p`
  verbatim, followed by one blank line, directly above the line
  `## [1.11.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v1.11.0) - 2026-07-27`
  (currently `CHANGELOG.md:1226`). Run `git fetch origin --tags` first if
  the tag is missing locally. The inserted block starts with
  `## [1.13.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v1.13.0) - 2026-08-25`
  and ends with `- **classify-task:** Don't escalate to claude-* models for non-claude agents`.
  Change nothing else in the file.

- [ ] **Step 2: Verify**

  Run: `grep -n '^## \[1\.1[1-3]' CHANGELOG.md && git diff --stat CHANGELOG.md`

  Expected:

  - `1.13.0`, `1.12.0`, `1.11.1` and `1.11.0` headings, in that order and on consecutive section positions
  - the diff is insertions only (about 19 lines, 0 deletions)
  - the repo's markdown lint, if configured in `just lint`, passes

- [ ] **Step 3: Commit**

  ```bash
  git add CHANGELOG.md
  git commit -m "docs(changelog): restore the v1.11.1–v1.13.0 sections cut off-main (#300)"
  ```

### Task 4: Full verification

**Files:** none (verification only)

- [ ] **Step 1: Run the whole suite and the linters**

  Run: `bash tests/run-all.sh && just lint`

  Expected: both exit 0. If `just` is unavailable, run
  `shellcheck -x -e SC1091` on the two new files instead.
