# Self-fix re-review stamped with a stale head SHA (#738) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The re-review after a self-fix iteration is stamped with the SHA that iteration pushed, never with an API read-back taken right after the push.

**Architecture:** The fix command reports the commit it pushed through a file (`SELF_FIX_SHA_FILE`); `self-fix-loop.sh` reads it, validates it, uses it as `head_sha`, and polls `forge_pr_head_sha` (bounded) only to confirm the PR shows that head before it reviews.

**Tech Stack:** Bash 5, fixture-driven Layer-1 bash tests, `docs/DECISIONS.md`.

**Spec:** `docs/superpowers/specs/2026-12-07-self-fix-stale-head-sha-design.md`

## Global Constraints

- The value passed to `review-pr.sh` as `HEAD_SHA` is the pushed SHA from `SELF_FIX_SHA_FILE`. It never comes from `forge_pr_head_sha`.
- The file is the channel, not stdout: nothing parses fix-command output.
- Valid SHA shape: `^([0-9a-f]{40}|[0-9a-f]{64})$`. Anything else aborts the iteration through the existing `abort_iteration` (message form `self-fix-loop: <what> (iteration N) -- stopping` plus the `::warning::` line).
- `self-fix-pr.sh` writes the file only after a real push (`SKIP_PUSH` not `1`).
- No change to `review-pr.sh`, the ai-review marker, the workflows, or any workflow input.
- `SELF_FIX_HEAD_WAIT_SECONDS` (default `30`) and `SELF_FIX_HEAD_POLL_SECONDS` (default `3`) are optional env vars; `0` for the wait means one look, no sleep.
- Scripts keep `set -euo pipefail`; `shellcheck -x` and `actionlint` stay clean.

## Review Focus

- The loop must not review when the SHA is missing, malformed, or the PR never shows it. Each is a test.
- `head-sha` output after an aborted iteration is the pushed SHA, not the stale read-back.
- `azdo-self-fix.sh` writes the file only after `push_branch` succeeded, and `self-fix-pr.sh` under `SKIP_PUSH=1` writes nothing (its `HEAD` is not the pushed commit in pipeline mode).
- The existing loop tests use the literal `newsha`; they must move to a 40-hex constant, not be loosened.

---

### Task 1: `self-fix-pr.sh` reports the pushed SHA

**Files:**
- Modify: `scripts/self-fix-pr.sh` (header env docs, the push block at the end)
- Test: `tests/run-script-tests.sh` (in the `self-fix-pr` section, after the happy-path case)

**Interfaces:**
- Consumes: new optional env `SELF_FIX_SHA_FILE`.
- Produces: after a successful `git push`, one line, the work directory's `HEAD` SHA, in that file. Nothing is written when `SKIP_PUSH=1` or the variable is unset.

- [ ] **Step 1: Write the failing tests**

In the `self-fix-pr` section add two cases. First, a real push to a local bare remote: build a repo with `make_self_fix_repo`, create `bare="$(mktemp -d)"` with `git init --bare -q -b main "$bare"`, `git -C "$REPO_DIR" remote add origin "$bare"`, push `main` once, then run `self-fix-pr.sh` with `WORK_DIR="$REPO_DIR" SKIP_CLONE=1 REPO=o/r HEAD_REF=main ITERATION=1 FIX_AGENT_CMD="$MOCKS/self-fix-agent" SELF_FIX_SHA_FILE="$sha_file"` (no `SKIP_PUSH`). Assert the file equals `git -C "$bare" rev-parse main` and also `git -C "$REPO_DIR" rev-parse HEAD`.

Second, the same run with `SKIP_PUSH=1` and a fresh `sha_file`: assert the file is empty (`assert_equals "$(wc -c < "$sha_file" | tr -d ' ')" 0`).

- [ ] **Step 2: Run, expect failure**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E "FAIL|pushed" | head`
Expected: the push case fails (file empty).

- [ ] **Step 3: Implement**

Document `SELF_FIX_SHA_FILE` in the header's optional-env list: "File that receives the pushed commit SHA after a successful push. Not written with SKIP_PUSH=1, because HEAD is then not the pushed commit. Used by self-fix-loop.sh as the SHA to re-review (#738)."

Replace the push block (currently `git push --quiet origin "HEAD:$HEAD_REF"` inside `if SKIP_PUSH != 1`) with:

```bash
if [[ "${SKIP_PUSH:-0}" != "1" ]]; then
  ( cd "$WORK_DIR" && git push --quiet origin "HEAD:$HEAD_REF" )
  if [[ -n "${SELF_FIX_SHA_FILE:-}" ]]; then
    ( cd "$WORK_DIR" && git rev-parse HEAD ) > "$SELF_FIX_SHA_FILE"
  fi
fi
```

- [ ] **Step 4: Run tests, expect pass**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5`
Expected: no failures.

- [ ] **Step 5: Commit**

```bash
git add scripts/self-fix-pr.sh tests/run-script-tests.sh
git commit -m "fix(self-fix): self-fix-pr.sh reports the SHA it pushed (#738)"
```

### Task 2: `azdo-self-fix.sh` reports the pushed SHA

**Files:**
- Modify: `scripts/azdo-self-fix.sh` (header env docs, `main`)
- Test: `tests/run-azdo-review-tests.sh` (section `azdo self-fix command`, in the successful-push case)

**Interfaces:**
- Consumes: new optional env `SELF_FIX_SHA_FILE`, read with the other inputs before `source implement-azdo.sh`.
- Produces: after `push_branch` succeeds, `git rev-parse HEAD` in that file.

- [ ] **Step 1: Write the failing test**

Find the existing case in the `azdo self-fix command` section that runs `azdo-self-fix.sh` to a successful push (the one that asserts the remote branch moved). Pass `SELF_FIX_SHA_FILE="$T/sha"` in its env and assert `$(cat "$T/sha")` equals `$(git -C "$B" rev-parse agent/x)`. In a refusal case (guard exit 3) assert the file stays empty.

- [ ] **Step 2: Run, expect failure**

Run: `bash tests/run-azdo-review-tests.sh 2>&1 | tail -15`
Expected: the new assertion fails.

- [ ] **Step 3: Implement**

Add `SELF_FIX_SHA_FILE` to the header's optional variables ("receives the pushed commit SHA after push_branch succeeds (#738)"). Next to the `SF_STOP_FILE=` line add `SF_SHA_FILE="${SELF_FIX_SHA_FILE:-}"`. In `main`, after the push line:

```bash
  push_branch "$SF_HEAD_REF" || stop 4 "self-fix stopped: could not push the fix to $SF_HEAD_REF"
  [[ -z "$SF_SHA_FILE" ]] || git rev-parse HEAD > "$SF_SHA_FILE"
```

- [ ] **Step 4: Run tests, expect pass**

Run: `bash tests/run-azdo-review-tests.sh 2>&1 | tail -5`
Expected: no failures.

- [ ] **Step 5: Commit**

```bash
git add scripts/azdo-self-fix.sh tests/run-azdo-review-tests.sh
git commit -m "fix(self-fix): azdo-self-fix.sh reports the SHA it pushed (#738)"
```

### Task 3: The loop reviews the pushed SHA and waits for the PR to show it

**Files:**
- Modify: `scripts/self-fix-loop.sh` (header docs, the `else` branch of the main `if`)
- Modify: `tests/mocks/self-fix-loop-fix-stub` (emit the SHA file), `tests/mocks/self-fix-loop-review-stub` (log `HEAD_SHA`)
- Test: `tests/run-script-tests.sh` (section `self-fix-loop`), `tests/run-azdo-review-tests.sh` (section `self-fix-loop.sh on azdo`)

**Interfaces:**
- Consumes: `SELF_FIX_SHA_FILE` written by `FIX_CMD` (Tasks 1 and 2); optional `SELF_FIX_HEAD_WAIT_SECONDS`, `SELF_FIX_HEAD_POLL_SECONDS`.
- Produces: `HEAD_SHA` to `REVIEW_SCRIPT` equal to the pushed SHA; output `head-sha` equal to the last pushed SHA.

- [ ] **Step 1: Extend the stubs**

`self-fix-loop-fix-stub`: after the existing `printf ... >> "$FIX_LOG"`, add

```bash
if [[ -n "${SELF_FIX_SHA_FILE:-}" && -n "${FIX_PUSHED_SHA:-}" ]]; then
  # FIX_PUSHED_SHA_<iteration> wins, so a test can give each iteration its own commit.
  per_iter="FIX_PUSHED_SHA_${ITERATION:-1}"
  printf '%s\n' "${!per_iter:-$FIX_PUSHED_SHA}" > "$SELF_FIX_SHA_FILE"
fi
```

`self-fix-loop-review-stub`: when `$REVIEW_HEAD_LOG` is set, append `iteration=$ITERATION head_sha=${HEAD_SHA:-}` to it.

- [ ] **Step 2: Write the failing tests**

In `tests/run-script-tests.sh`, define near `loop_run`: `OLD_SHA=1111111111111111111111111111111111111111`, `NEW1_SHA=2222222222222222222222222222222222222222`, `NEW2_SHA=3333333333333333333333333333333333333333`. Replace every `newsha` / `NEW_HEAD_SHA=newsha` in this section so that the stub fix emits a valid pushed SHA (`FIX_PUSHED_SHA="$NEW1_SHA"`) and `NEW_HEAD_SHA="$NEW1_SHA"` (the read-back stand-in) agree. Do not weaken any existing assertion.

Add the new cases, each running the loop with `FIX_CMD="$FIX_STUB"`, `REVIEW_SCRIPT="$REVIEW_STUB"`, `REVIEW_HEAD_LOG`, and `SELF_FIX_HEAD_WAIT_SECONDS=2 SELF_FIX_HEAD_POLL_SECONDS=0`:

1. **Stale read-back does not change the reviewed SHA.** Put a fake `gh` first on `PATH` (a temp dir; the script reads a counter file and prints `$OLD_SHA` for the first two calls, then `$NEW1_SHA`; it must exit 0 and ignore its arguments). Do not set `NEW_HEAD_SHA`. `FIX_PUSHED_SHA="$NEW1_SHA"`, `REVIEW_VERDICTS=approve`, `HEAD_SHA="$OLD_SHA"`. Assert the review log line is `iteration=1 head_sha=$NEW1_SHA` and the output has `head-sha=$NEW1_SHA`.
2. **Two iterations, two SHAs.** `FIX_PUSHED_SHA_1="$NEW1_SHA" FIX_PUSHED_SHA_2="$NEW2_SHA"`, `NEW_HEAD_SHA` unset, and a fake `gh` with a counter-based sequence `NEW1_SHA` then `NEW2_SHA`. Assert the review log is exactly `iteration=1 head_sha=$NEW1_SHA` then `iteration=2 head_sha=$NEW2_SHA`, and `head-sha=$NEW2_SHA`.
3. **Read-back never catches up.** Fake `gh` always prints `$OLD_SHA`. Assert: review log empty (review stub never called), `iterations-used=1`, `verdict=request_changes`, `head-sha=$NEW1_SHA`, and the loop stdout contains `::warning::self-fix-loop: aborted due to a failed fix/review attempt (iteration 1)`.
4. **Fix reports no SHA** (`FIX_PUSHED_SHA` unset) and **a malformed one** (`FIX_PUSHED_SHA=newsha`): review log empty, `head-sha=$OLD_SHA` (unchanged), the warning line present, `iterations-used=1`.

In `tests/run-azdo-review-tests.sh`, `azdo_loop_head_sha_from_git`: pass `FIX_PUSHED_SHA="$(git -C "$R" rev-parse HEAD)"` so the fix stub reports the checkout HEAD; the existing `head-sha=$(git rev-parse HEAD)` assertion stays.

- [ ] **Step 3: Run, expect failure**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E "FAIL" | head -20`
Expected: the new cases fail (the loop still reads `forge_pr_head_sha`).

- [ ] **Step 4: Implement the loop**

In the `else` branch, before the `for` loop, add:

```bash
  sha_file="$(mktemp)"
  trap 'rm -f "$sha_file"' EXIT

  # The reviewed SHA is the one the fix pushed, reported by FIX_CMD through
  # SELF_FIX_SHA_FILE. forge_pr_head_sha only confirms the PR shows it: on GitHub
  # the API can still return the pre-push head right after a push (#738).
  pushed_sha() {
    local sha; sha="$(head -n1 "$sha_file" 2>/dev/null || true)"
    [[ "$sha" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || return 1
    printf '%s' "$sha"
  }

  pr_shows_head() {
    local want="$1" waited=0
    local limit="${SELF_FIX_HEAD_WAIT_SECONDS:-30}" step="${SELF_FIX_HEAD_POLL_SECONDS:-3}" seen
    while :; do
      if [[ -n "${NEW_HEAD_SHA:-}" ]]; then
        seen="$NEW_HEAD_SHA"
      else
        seen="$(forge_pr_head_sha "$PR_NUMBER" 2>/dev/null || true)"
      fi
      [[ "$seen" == "$want" ]] && return 0
      (( waited < limit )) || return 1
      sleep "$step"
      waited=$(( waited + step ))
    done
  }
```

The fix call gains `: > "$sha_file"` on the line before it and `SELF_FIX_SHA_FILE="$sha_file"` in its env assignments. Replace the `NEW_HEAD_SHA` / `forge_pr_head_sha` block (currently lines 166-171) with:

```bash
    if ! head_sha="$(pushed_sha)"; then
      abort_iteration "pushed SHA unknown after fix" "$i"
      break
    fi
    if ! pr_shows_head "$head_sha"; then
      abort_iteration "PR head did not reach the pushed commit" "$i"
      break
    fi
```

`head_sha` is assigned before the wait, so an abort leaves the output at the pushed SHA. When `pushed_sha` fails the assignment leaves `head_sha` empty: save the previous value first (`prev_head_sha="$head_sha"` before the call) and restore it in the failing branch so the output never goes empty.

Update the header: replace the `NEW_HEAD_SHA` entry with "Test seam: stands in for the forge read-back that confirms the PR shows the pushed head; it is never the SHA that gets reviewed", document `SELF_FIX_HEAD_WAIT_SECONDS` / `SELF_FIX_HEAD_POLL_SECONDS`, and add to the `FIX_CMD` contract: "writes the pushed commit SHA to `$SELF_FIX_SHA_FILE`".

- [ ] **Step 5: Run the full suite and linters**

Run: `bash tests/run-all.sh 2>&1 | tail -15`
Then: `shellcheck -x -e SC1091 scripts/self-fix-loop.sh scripts/self-fix-pr.sh scripts/azdo-self-fix.sh tests/mocks/self-fix-loop-fix-stub tests/mocks/self-fix-loop-review-stub`
Expected: all green, shellcheck silent.

- [ ] **Step 6: Commit**

```bash
git add scripts/self-fix-loop.sh tests/mocks/self-fix-loop-fix-stub tests/mocks/self-fix-loop-review-stub tests/run-script-tests.sh tests/run-azdo-review-tests.sh
git commit -m "fix(self-fix): re-review the pushed SHA, not an API read-back (#738)"
```

### Task 4: Document the rule

**Files:**
- Modify: `docs/DECISIONS.md` (new addendum under ADR-004, after the last ADR-004 addendum and before the next `## ADR-` heading)

- [ ] **Step 1: Write the addendum**

Add `### Addendum — The re-review is stamped with the pushed SHA (2026-12-07)`, with `**Tracking:** [#738](https://github.com/freaxnx01/agent-workflow/issues/738)`, stating: the SHA given to a self-fix re-review is the one the fix pushed, reported by the fix command through `SELF_FIX_SHA_FILE`; `forge_pr_head_sha` is only a bounded confirmation (`SELF_FIX_HEAD_WAIT_SECONDS`, default 30) that the forge shows that head, because GitHub's PR head and diff lag a push (measured on #635: a read one second after the push returned the previous head, so the approving verdict was stamped `b6c797c` while the head was `4b9849f`); a missing or malformed SHA, or a PR that never shows it, aborts the iteration (`abort_iteration`) and nothing is reviewed. Source: `docs/superpowers/specs/2026-12-07-self-fix-stale-head-sha-design.md`.

- [ ] **Step 2: Run the lint hooks**

Run: `git add docs/DECISIONS.md && pre-commit run --files docs/DECISIONS.md`
Expected: passes.

- [ ] **Step 3: Commit**

```bash
git commit -m "docs(adr): the self-fix re-review is stamped with the pushed SHA (#738)"
```
