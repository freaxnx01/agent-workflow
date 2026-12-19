# Clear Review-Blocked on Approve Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a gate promotes a PR, remove `ai:review-blocked` and `ai:review-failed` from the PR's issue. This applies in `agent-review.yml` and `agent-implement.yml`, in both lanes.

**Architecture:** A new script `scripts/clear-review-blocked.sh` makes one unconditional `gh issue edit --remove-label` call, and on failure it warns and exits 0. Each of the four promote steps gets `id: promote`. A new step, `Clear stale review-block label`, follows it with `if: steps.promote.outcome == 'success'` and `GH_TOKEN: ${{ github.token }}`. `verify-gh-mock-merge.sh` reports a new test-only `cleared-labels` output, which the `agent-review.yml` act scenarios assert.

**Tech Stack:** Bash 5, gh CLI, GitHub Actions, fixture tests in `tests/run-script-tests.sh` with `tests/mocks/gh`, act tests in `.github/workflows/agent-review.test.yml`.

**Spec:** `docs/superpowers/specs/2026-12-19-clear-review-blocked-on-approve-design.md`

## Global Constraints

- No new `workflow_call` inputs. The only new workflow output is the test-only `cleared-labels` in `agent-review.yml`.
- Labels cleared, exactly: `ai:review-blocked` and `ai:review-failed`. Never `ai:runner-blocked`.
- The clear step uses `GH_TOKEN: ${{ github.token }}`, never the App token.
- The script never fails the job on a `gh` error. It exits 0 and prints `::warning::`. The only non-zero exit is 2, when `REPO` is unset.
- Script prelude `set -euo pipefail` + `IFS=$'\n\t'`. `shellcheck -x`, `actionlint` and `bash tests/run-all.sh` stay green.
- Do not change `post-auto-review-block.sh`.

## Review Focus

- An AI-merge approve that the envelope refuses. The clear step must not run, because the promote step was skipped. This is pinned by the `if: steps.promote.outcome == 'success'` wiring in Tasks 2 and 3. The request-changes act scenario asserts that `cleared-labels` is empty (Task 2).
- An empty `ISSUE_NUMBER` (the review job emitted none). The script must skip with exit 0 and make no `gh` call. Pinned in Task 1.
- A `gh issue edit` failure (network, missing permission). The script must exit 0 and warn. Pinned in Task 1.
- `ai:review-failed` set instead of `ai:review-blocked` (#490). Both are removed in one call. Pinned in Task 1.
- The human-merge promote step ends in `|| true` and always succeeds once it runs. The clear step then always runs after promotion, which is intended.

---

### Task 1: `clear-review-blocked.sh` and the `cleared-labels` mock report

**Files:** `scripts/clear-review-blocked.sh`, `scripts/verify-gh-mock-merge.sh`, `tests/run-script-tests.sh`

- Create: `scripts/clear-review-blocked.sh`
- Modify: `scripts/verify-gh-mock-merge.sh`
- Modify: `tests/run-script-tests.sh`

**Interfaces:**
- Produces: `scripts/clear-review-blocked.sh`. Env `REPO` (required, else exit 2), `ISSUE_NUMBER` (empty → print `clear-review-blocked: no issue number — skipping`, exit 0), `GH_TOKEN`. Exit codes: 0 always, 2 for missing `REPO`. Document the exit codes in the header comment.
- Produces: `verify-gh-mock-merge.sh` writes `cleared-labels=<comma-joined label names>` to stdout and `$GITHUB_OUTPUT`. The names come from every `--remove-label <name>` in `^issue edit ` lines of the mock log, in log order, deduplicated. The value is empty when there are none, or when the log is unreadable.

- [ ] **Step 1: Write the failing tests**

Add a `section "clear-review-blocked — remove stale outcome labels on promote (#846)"` near the `post-auto-review-block` section in `tests/run-script-tests.sh`. Set `CLEAR_BLOCK="$ROOT/scripts/clear-review-blocked.sh"`:

```bash
LOG="$(mktemp)"
PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" REPO=o/r ISSUE_NUMBER=42 bash "$CLEAR_BLOCK" >/dev/null
rc=$?; calls="$(cat "$LOG")"; rm -f "$LOG"
assert_contains "$calls" 'issue edit 42 --repo o/r --remove-label ai:review-blocked --remove-label ai:review-failed' \
  "promote → removes both outcome labels in one edit (#846)"
assert_not_contains "$calls" 'ai:runner-blocked' "promote → leaves ai:runner-blocked alone (#846)"
[[ "$rc" -eq 0 ]] && pass "clear → exit 0" || fail "clear → exit 0" "rc=$rc"

LOG="$(mktemp)"
out="$(PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" REPO=o/r ISSUE_NUMBER= bash "$CLEAR_BLOCK")"; rc=$?
calls="$(cat "$LOG")"; rm -f "$LOG"
assert_contains "$out" 'skipping' "empty ISSUE_NUMBER → skips (#846)"
[[ -z "$calls" && "$rc" -eq 0 ]] && pass "empty ISSUE_NUMBER → no gh call, exit 0" || fail "empty ISSUE_NUMBER → no gh call, exit 0" "rc=$rc calls=$calls"

LOG="$(mktemp)"; FM="$(mktemp)"; printf 'issue edit\tHTTP 403: Resource not accessible\n' > "$FM"
out="$(PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" GH_MOCK_FAIL_MAP="$FM" REPO=o/r ISSUE_NUMBER=42 bash "$CLEAR_BLOCK" 2>&1)"; rc=$?
rm -f "$LOG" "$FM"
assert_contains "$out" '::warning::' "gh failure → warns (#846)"
[[ "$rc" -eq 0 ]] && pass "gh failure → still exit 0" || fail "gh failure → still exit 0" "rc=$rc"

rc=0; REPO= ISSUE_NUMBER=42 bash "$CLEAR_BLOCK" >/dev/null 2>&1 || rc=$?
[[ "$rc" -eq 2 ]] && pass "missing REPO → exit 2" || fail "missing REPO → exit 2" "rc=$rc"
```

Add these to the existing verify-gh-mock section, next to the `outcome-label` cases:

```bash
LOG="$(mktemp)"; GO="$(mktemp)"
printf 'pr ready 9999 --repo o/r\nissue edit 42 --repo o/r --remove-label ai:review-blocked --remove-label ai:review-failed\n' > "$LOG"
GITHUB_OUTPUT="$GO" GH_MOCK_LOG="$LOG" bash "$VERIFY_MOCK" >/dev/null
out="$(cat "$GO")"; rm -f "$LOG" "$GO"
assert_contains "$out" 'cleared-labels=ai:review-blocked,ai:review-failed' "remove-label lines → cleared-labels (#846)"
assert_contains "$out" 'outcome-label=' "remove-label line is not an outcome label (#846)"
assert_not_contains "$out" 'outcome-label=ai:' "remove-label line does not set outcome-label (#846)"

LOG="$(mktemp)"; GO="$(mktemp)"
printf 'issue edit 42 --repo o/r --add-label ai:review-blocked\n' > "$LOG"
GITHUB_OUTPUT="$GO" GH_MOCK_LOG="$LOG" bash "$VERIFY_MOCK" >/dev/null
out="$(cat "$GO")"; rm -f "$LOG" "$GO"
grep -qx 'cleared-labels=' <<<"$out" && pass "block path → cleared-labels empty (#846)" || fail "block path → cleared-labels empty (#846)" "$out"
```

Use the file's existing `pass`/`fail` helpers. If the names differ, adapt them to whatever `run-script-tests.sh` defines. When `rc` is captured under `set -e`, use the `|| rc=$?` pattern the file already uses.

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '#846|FAIL' | head`
Expected: the new `#846` cases FAIL (script missing, `cleared-labels` absent).

- [ ] **Step 3: Implement `scripts/clear-review-blocked.sh`**

Make it executable. Use the stack prelude and `: "${REPO:?…}"`-style validation that exits 2. Call `gh issue edit "$ISSUE_NUMBER" --repo "$REPO" --remove-label ai:review-blocked --remove-label ai:review-failed`, capturing stderr. On failure, print `::warning::could not clear review-block labels on #$ISSUE_NUMBER: <stderr>` and exit 0. In the header comment, explain why the edit is unconditional: removing an absent label is a no-op, and `ensure-issue-labels.sh` creates both labels.

- [ ] **Step 4: Add `cleared-labels` to `scripts/verify-gh-mock-merge.sh`**

Add it after the `outcome-label` block. Parse the `^issue edit ` lines and collect each token that follows `--remove-label`. Join them with `,` and write `cleared-labels=…` to stdout and `$GITHUB_OUTPUT`. Add the output to the header's output list.

- [ ] **Step 5: Run the tests and confirm they pass**

Run: `bash tests/run-script-tests.sh && shellcheck -x scripts/clear-review-blocked.sh scripts/verify-gh-mock-merge.sh`
Expected: all PASS, and no shellcheck output.

- [ ] **Step 6: Commit**

```bash
git add scripts/clear-review-blocked.sh scripts/verify-gh-mock-merge.sh tests/run-script-tests.sh
git commit -m "feat(review): add clear-review-blocked.sh for the promote path (#846)"
```

### Task 2: Wire the clear step into `agent-review.yml` and assert it under act

**Files:** `.github/workflows/agent-review.yml`, `.github/workflows/agent-review.test.yml`

- Modify: `.github/workflows/agent-review.yml`
- Modify: `.github/workflows/agent-review.test.yml`

**Interfaces:**
- Consumes: `scripts/clear-review-blocked.sh` (Task 1) and the `cleared-labels` output of `verify-gh-mock-merge.sh` (Task 1).
- Produces: the `agent-review.yml` workflow output `cleared-labels` (test-only), value `${{ jobs.gate_human_merge.outputs.cleared-labels || jobs.gate_ai_merge.outputs.cleared-labels }}`.

- [ ] **Step 1: Write the failing act assertions in `agent-review.test.yml`**

- `verify-approve`: add env `CLEARED: ${{ needs.call-approve.outputs.cleared-labels }}` and the assertion `[[ "$CLEARED" == *ai:review-blocked* ]] || { echo "::error::cleared-labels=$CLEARED (want ai:review-blocked — #846)"; exit 1; }`.
- `verify-ai-merge-approve`: add the same with `needs.call-ai-merge-approve`.
- `verify-request-changes`: add `CLEARED` from `needs.call-request-changes` and the assertion `[[ -z "$CLEARED" ]] || { echo "::error::cleared-labels=$CLEARED (want empty — a refusal must not clear, #846)"; exit 1; }`.

- [ ] **Step 2: Run actionlint and confirm the outputs are undefined**

Run: `actionlint .github/workflows/agent-review.test.yml .github/workflows/agent-review.yml`
Expected: no error (outputs of a called workflow are not type-checked). Under act, without Step 3 `cleared-labels` is empty, so `verify-approve` fails. Running act is optional for the implementer and required in CI.

- [ ] **Step 3: Edit `agent-review.yml`**

- In both `gate_human_merge` and `gate_ai_merge`, add `id: promote` to the `Promote draft to ready…` step.
- Right after each promote step, add:

  ```yaml
      - name: Clear stale review-block label
        # #846: an approve that promotes supersedes an earlier refusal's label.
        if: steps.promote.outcome == 'success'
        env:
          GH_TOKEN: ${{ github.token }}
          REPO: ${{ github.repository }}
          ISSUE_NUMBER: ${{ needs.review.outputs.issue-number }}
        run: bash .claude-pipeline/scripts/clear-review-blocked.sh
  ```

- Add `cleared-labels: ${{ steps.verify_mock.outputs.cleared-labels }}` to both gate jobs' `outputs:`.
- Add the workflow output `cleared-labels` (description: `Test-only. Labels removed from the issue (gh mock log).`) next to `ready-attempted`, with the value from Interfaces.

- [ ] **Step 4: Lint**

Run: `actionlint .github/workflows/agent-review.yml .github/workflows/agent-review.test.yml && bash tests/run-all.sh`
Expected: clean, all PASS.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/agent-review.yml .github/workflows/agent-review.test.yml
git commit -m "feat(review): clear ai:review-blocked when a review-only run promotes (#846)"
```

### Task 3: Wire the clear step into `agent-implement.yml`

**Files:** `.github/workflows/agent-implement.yml`, `CHANGELOG.md`

- Modify: `.github/workflows/agent-implement.yml`
- Modify: `CHANGELOG.md`

**Interfaces:**
- Consumes: `scripts/clear-review-blocked.sh` (Task 1).

- [ ] **Step 1: Add `id: promote` to both promote steps**

The steps are `Promote draft to ready + enable auto-merge` in `ai_review_ai_merge_gate` and `Promote draft to ready (human-merge — no auto-merge)` in `ai_review_human_merge_gate`. Check first that neither job already uses the id `promote`.

- [ ] **Step 2: Add the clear step after each**

Use the same step block as Task 2, Step 3, except `ISSUE_NUMBER: ${{ inputs.issue-number }}`.

- [ ] **Step 3: Lint and run the suite**

Run: `actionlint .github/workflows/agent-implement.yml && bash tests/run-all.sh`
Expected: clean, all PASS. The existing `agent-implement.test.yml` assertions on `outcome-label` are unaffected, because `--remove-label` lines are not parsed as outcome labels (pinned in Task 1).

- [ ] **Step 4: Add a CHANGELOG entry and commit**

Add under `[Unreleased]` → `Fixed`: `**review:** an approve that promotes the PR now clears a stale \`ai:review-blocked\` / \`ai:review-failed\` label from the issue (#846).`

```bash
git add .github/workflows/agent-implement.yml CHANGELOG.md
git commit -m "feat(implement): clear ai:review-blocked when the gate promotes (#846)"
```
