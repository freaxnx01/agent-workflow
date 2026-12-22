# Closing-link merge gate (#385) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The AI-merge gate refuses to promote or arm auto-merge on a pipeline PR that has no closing-issue reference to its own issue in this repo. The refusal surfaces through the existing `ai:review-blocked` path.

**Architecture:** New ADR-002 **gate 8** in `scripts/check-merge-envelope.sh`. It reads `closingIssuesReferences` via `gh api graphql`, scoped to `owner/name`, with a bounded retry, and fails closed with a distinct reason when the read fails. It has a test seam `PR_CLOSING_REFS` that follows the envelope's empty-means-live convention. The workflow passes `ISSUE_NUMBER` plus a stub-mode seam value into both existing "Check merge envelope" steps (`agent-implement.yml` and `agent-review.yml`). A failed envelope already blocks promotion and reaches `post-auto-review-block.sh`, so no new `if:` wiring is needed.

**Tech Stack:** Bash 5, `gh`, `jq`, GitHub Actions YAML, `actionlint`, `shellcheck`.

**Spec:** `docs/superpowers/specs/2026-12-18-closing-link-merge-gate-design.md`

**Global Constraints:**

- **Cause (verified 2026-12-18):** GitHub forms no closing reference for a PR authored by `app/github-actions` (`GITHUB_TOKEN`). PRs authored by an App link reliably. Do not add any "re-edit the body" logic.
- **Repo scoping:** gate 8 passes only on a reference whose `number == ISSUE_NUMBER` **and** whose `repository.owner.login + "/" + repository.name == REPO`.
- **Seam `PR_CLOSING_REFS`:**
  - Empty or unset means a live query.
  - The literal `none` means zero references.
  - Anything else is a space-separated list of `owner/name#N` entries.
  - Never treat set-but-empty as "no refs". In YAML `${{ c && x || '' }}` always sets the var.
- **Live read:** up to `3` attempts. The sleep between attempts is `${LINK_RETRY_SLEEP_CMD:-sleep}` with base `2`s (2, 4). If every attempt fails, gate 8 fails with the reason `could not read closing references for PR #<pr>`.
- **Unlinked reason, exact text:** `PR #<pr> has no closing reference to #<issue> — merging would not close the issue (a PR authored by github-actions never gets one; set PIPELINE_APP_ID)`
- **Missing `ISSUE_NUMBER`:** the script exits `2`, the same as missing `PR_NUMBER`. Validate it after `REPO`.
- **Unchanged files:**
  - `find-pipeline-pr.sh`, including its body-keyword fallback for #249.
  - `post-auto-review-block.sh`.
  - The `ai_review_human_merge` job, which keeps its warning.
  - `check-issue-link.sh`'s behaviour. Only its header comment changes.
- **Script prelude and style:** keep the existing prelude, quote every expansion, functions ≤20 lines, no `eval`.

**Review Focus:**

- **Cross-repo reference.** A PR that closes `other/repo#42` but not `o/r#42` must fail gate 8 (Task 1 test "cross-repo only").
- **GraphQL error on every attempt.** It must fail closed with the *read* reason, not the *unlinked* reason, and must not exit non-zero (Task 1 test "unreadable").
- **Transient failure, then success.** The second attempt's answer wins (Task 1 test "retry recovers").
- **Existing `exit 2` tests.** These must still fail for their *own* reason, not merely for a missing `ISSUE_NUMBER`. Task 1 adds `ISSUE_NUMBER` and `PR_CLOSING_REFS` to every direct `bash "$ENVELOPE"` call.
- **The act approve path under `stub-review-verdict`.** It must stay `envelope=pass`. Task 2's seam value carries `<repo>#<issue>`.

---

### Task 1: Gate 8 in the merge envelope

**Files:** `scripts/check-merge-envelope.sh`, `tests/run-script-tests.sh`

**Interfaces:**

- **Consumes:** the existing `FAILED_GATES` / `REASONS` arrays and the summarize block in `check-merge-envelope.sh`.
- **Produces:** the env contract used by Task 2.
  - Required: `ISSUE_NUMBER`.
  - Optional: `PR_CLOSING_REFS`, `LINK_RETRY_SLEEP_CMD`.
  - Output on failure: `failed-gates` contains `8`, and `reason` carries one of the two reasons from Global Constraints.

- [ ] **Step 1: Make the existing envelope tests pass `ISSUE_NUMBER` and a linked seam**

  In `tests/run-script-tests.sh`'s `check-merge-envelope` section:
  - Change `envelope_run` so it injects defaults the caller can override. `env` applies assignments left to right, so the caller's own args come after the defaults:

    ```bash
    GITHUB_OUTPUT="$go" "$1" ISSUE_NUMBER=42 PR_CLOSING_REFS='o/r#42' "${@:2}" bash "$ENVELOPE"
    ```

  - Add `ISSUE_NUMBER=42 PR_CLOSING_REFS='o/r#42'` to each direct `run_capture_ec env … bash "$ENVELOPE"` call that sets `PR_NUMBER`:
    - "invalid REQUIRED_CHECKS_PASS"
    - "invalid REPO_ALLOWS_AUTO_MERGE"
    - "missing REPO"
    - "invalid REQUIRED_CHECKS_STATUS"
  - Leave "missing PR_NUMBER" as it is.
  - The multi-gate assertion (`failed-gates=1,5,6,7`) stays unchanged. Its `envelope_run` default is a linked PR.

- [ ] **Step 2: Write the failing gate-8 tests**

  Append to the same section:

```bash
# Gate 8 (#385): the PR must carry a closing reference to its own issue.
g8() { envelope_run env PR_NUMBER=42 REPO=o/r PR_AUTHOR='github-actions[bot]' \
         PR_FILES='src/foo.ts' REQUIRED_CHECKS_STATUS=pass \
         REPO_ALLOWS_SQUASH=true REPO_ALLOWS_AUTO_MERGE=true "$@"; }

out="$(g8 PR_CLOSING_REFS='o/r#42')"
assert_contains "$out" 'envelope=pass' "gate 8: linked → pass"

out="$(g8 PR_CLOSING_REFS='o/r#41 o/r#42')"
assert_contains "$out" 'envelope=pass' "gate 8: linked among several → pass"

out="$(g8 PR_CLOSING_REFS=none)"
assert_contains "$out" 'failed-gates=8' "gate 8: no references → fail"
assert_contains "$out" 'has no closing reference to #42' "gate 8: names the missing link"
assert_contains "$out" 'PIPELINE_APP_ID' "gate 8: names the remedy"

out="$(g8 PR_CLOSING_REFS='other/repo#42')"
assert_contains "$out" 'failed-gates=8' "gate 8: cross-repo only → fail"

out="$(g8 PR_CLOSING_REFS='o/r#7')"
assert_contains "$out" 'failed-gates=8' "gate 8: other issue only → fail"

ec="$(run_capture_ec env PR_NUMBER=42 REPO=o/r PR_AUTHOR=bot PR_FILES=x \
        REQUIRED_CHECKS_STATUS=pass REPO_ALLOWS_SQUASH=true REPO_ALLOWS_AUTO_MERGE=true \
        bash "$ENVELOPE")"
assert_equals "$ec" "2" "gate 8: missing ISSUE_NUMBER → exit 2"

# Live path through the gh mock: graphql fails every time → fail closed, distinct reason.
g8_dir="$(mktemp -d)"
printf 'graphql\n' > "$g8_dir/failmap"
out="$(PATH="$MOCKS:$PATH" GH_MOCK_LOG="$g8_dir/gh.log" GH_MOCK_FAIL_MAP="$g8_dir/failmap" \
        g8 PR_CLOSING_REFS= LINK_RETRY_SLEEP_CMD=true)"
assert_contains "$out" 'failed-gates=8' "gate 8: unreadable → fail closed"
assert_contains "$out" 'could not read closing references for PR #42' "gate 8: unreadable has its own reason"
assert_equals "$(grep -c graphql "$g8_dir/gh.log")" "3" "gate 8: three read attempts"
```

  Also add a "retry recovers" case. Write a throwaway `gh` stub to `$g8_dir/bin/gh` and put that directory first on `PATH`. The stub:
  - increments a counter file on every call
  - exits 1 on the first call
  - on the second call prints `o/r#42`, which is the already `--jq`-formatted line the real `gh` would print

  Call `g8 PR_CLOSING_REFS= LINK_RETRY_SLEEP_CMD=true` and assert two things: `envelope=pass`, and the counter reads `2`. Do not add a fixture file. Clean up `$g8_dir` at the end of the section.

- [ ] **Step 3: Run the tests and confirm the gate-8 cases fail**

  Run: `bash tests/run-script-tests.sh 2>&1 | grep -E 'gate 8|FAIL' | head -30`

  Expected: the gate-8 assertions FAIL, because the script has no gate 8 yet. All pre-existing envelope assertions still PASS.

- [ ] **Step 4: Implement gate 8 in `scripts/check-merge-envelope.sh`**

  - Header comment:
    - Add `8. PR closes its issue — closingIssuesReferences contains ISSUE_NUMBER in REPO` to "Gates enforced".
    - Document `ISSUE_NUMBER` under required env.
    - Document `PR_CLOSING_REFS` and `LINK_RETRY_SLEEP_CMD` under the optional seams.
  - After the `REPO` check, add `require_env ISSUE_NUMBER`.
  - Insert `# --- Gate 8: PR closes its issue ---` before `# --- summarize ---`, with these functions:
    - `read_closing_refs` → stdout is one `owner/name#N` per line, and it returns non-zero on failure. It runs `gh api graphql` with `closingIssuesReferences(first: 20) { nodes { number repository { name owner { login } } } }` and formats with `--jq '.data.repository.pullRequest.closingIssuesReferences.nodes[] | "\(.repository.owner.login)/\(.repository.name)#\(.number)"'`.
    - `closing_refs_with_retry` → 3 attempts, sleeping via `${LINK_RETRY_SLEEP_CMD:-sleep}` for `2`, then `4`. Returns non-zero after the third failure.
    - Seam handling: if `PR_CLOSING_REFS` is non-empty, use it (`none` → empty list) and skip the query.
  - Membership test: pass when any entry equals `"$REPO#$ISSUE_NUMBER"`. Split the seam on spaces under a local `IFS=$' \n\t'`, as `check-issue-link.sh` does.
  - On failure, append `8` to `FAILED_GATES` and one of the two exact reasons from Global Constraints to `REASONS`.

- [ ] **Step 5: Run the full suite and lint**

  Run: `bash tests/run-script-tests.sh && shellcheck -x -e SC1091 scripts/check-merge-envelope.sh`

  Expected: all assertions PASS and shellcheck prints nothing.

- [ ] **Step 6: Commit**

```bash
git add scripts/check-merge-envelope.sh tests/run-script-tests.sh
git commit -m "feat(envelope): block AI-merge on a PR that does not close its issue (#385)"
```

### Task 2: Wire gate 8 into both AI-merge envelope callers, and document it

**Files:** `.github/workflows/agent-implement.yml`, `.github/workflows/agent-review.yml`, `scripts/check-issue-link.sh`, `docs/DECISIONS.md`, `docs/CONSUMER-SETUP.md`, `tests/run-script-tests.sh`

- Modify: `.github/workflows/agent-implement.yml`
- Modify: `.github/workflows/agent-review.yml`

**Interfaces:**

- **Consumes:** Task 1's env contract (`ISSUE_NUMBER`, `PR_CLOSING_REFS`).
- **Produces:** nothing that later code depends on.

- [ ] **Step 1: Write the failing workflow-wiring test**

  In `tests/run-script-tests.sh`, next to the check-issue-link section, assert on the workflow text. Use whatever way neighbouring structural tests read `agent-implement.yml` (`$wf_exec` or similar). The "Check merge envelope" step's `env:` must contain both lines:

```bash
assert_contains "$wf" 'ISSUE_NUMBER: ${{ inputs.issue-number }}' "envelope step passes ISSUE_NUMBER (#385)"
assert_contains "$wf" "PR_CLOSING_REFS: \${{ inputs.stub-review-verdict != '' && format('{0}#{1}', github.repository, inputs.issue-number) || '' }}" \
  "envelope step stubs a linked PR only under stub-review-verdict (#385)"
```

  Scope `$wf` to the envelope step: the text between `- name: Check merge envelope` and the next `- name:`. `ISSUE_NUMBER:` occurs in other steps too.

  `check-merge-envelope.sh` has a **second caller**: the AI-merge lane of the review-only rerun, `.github/workflows/agent-review.yml`, "Check merge envelope" step at about line 632 (#739). It has no `inputs.issue-number`. The issue comes from that job's own PR lookup, `steps.find_pr.outputs.issue-number`, which `find-pipeline-pr.sh` emits in PR mode. Scope a second `$wf_review` the same way and assert:

```bash
assert_contains "$wf_review" 'ISSUE_NUMBER: ${{ steps.find_pr.outputs.issue-number }}' "review rerun envelope passes ISSUE_NUMBER (#385)"
assert_contains "$wf_review" "PR_CLOSING_REFS: \${{ inputs.stub-review-verdict != '' && format('{0}#{1}', github.repository, steps.find_pr.outputs.issue-number) || '' }}" \
  "review rerun envelope stubs a linked PR only under stub-review-verdict (#385)"
```

  Without this wiring, the envelope exits 2 on every AI-merge review rerun.

- [ ] **Step 2: Run it and confirm it fails**

  Run: `bash tests/run-script-tests.sh 2>&1 | grep '#385'`

  Expected: all four assertions FAIL.

- [ ] **Step 3: Add the two env lines to both "Check merge envelope" steps**

  - In `ai_review_ai_merge_gate`, `agent-implement.yml` around line 2247: add the two lines asserted for `$wf`.
  - In `agent-review.yml` around line 632: add the two lines asserted for `$wf_review`.

  In both, put the lines verbatim next to `PR_NUMBER:`, with a one-line comment: `# Gate 8 (#385): live runs query GitHub; the stub path is a linked PR.`

  The `agent-review.test.yml` AI-merge approve scenario (around line 112) then still reaches `envelope=pass`. Its `stub-pr-json` has `closingIssuesReferences: []`, but the envelope reads the seam, not that JSON.

- [ ] **Step 4: Update the docs**

  - `scripts/check-issue-link.sh` header: add one paragraph. This script stays a warning on every path. On the AI-merge path, the enforcing half is ADR-002 gate 8 in `check-merge-envelope.sh`.
  - `docs/DECISIONS.md` ADR-002 §2:
    - Add gate 8, "**PR closes its issue.** `closingIssuesReferences` must contain the originating issue in this repo. GitHub never forms one for a PR authored by `github-actions`, so without it a merge leaves the issue open with `ai:done` and outside every candidate query (#385)."
    - Update the "gates 1, 2, 3, 5, 6, 7" / "seven gates" mentions in that ADR to include 8.
  - `docs/CONSUMER-SETUP.md`, in the "Auto-merge requires a GitHub App or PAT" note (~line 312): add one sentence. A PR authored by `GITHUB_TOKEN` also gets no closing-issue link, so gate 8 refuses it.

- [ ] **Step 5: Verify**

  Run: `bash tests/run-script-tests.sh && actionlint .github/workflows/agent-implement.yml .github/workflows/agent-review.yml && shellcheck -x -e SC1091 scripts/check-issue-link.sh`

  Expected: all PASS, and both linters are silent.

- [ ] **Step 6: Commit**

```bash
git add .github/workflows/agent-implement.yml .github/workflows/agent-review.yml scripts/check-issue-link.sh docs/DECISIONS.md docs/CONSUMER-SETUP.md tests/run-script-tests.sh
git commit -m "feat(pipeline): enforce the closing-link gate in AI-merge (#385)"
```
