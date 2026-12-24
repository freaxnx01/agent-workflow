# Review Job Unfinished Marker Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a review job (`ai_review_ai_merge` or `ai_review_human_merge`) ends `cancelled` or `failure` — its 45-minute cap, a lost runner, a failed setup step — the PR (or, if none is found, the issue) gets a comment naming that, and the issue gets `ai:review-blocked`. Today the gate job is skipped and nothing is marked.

**Architecture:** `post-auto-review-block.sh` gains an optional `REVIEW_JOB_RESULT` input that becomes the reason when it is `cancelled`/`failure`. A new non-agent job `ai_review_unfinished` in `agent-implement.yml` runs after either review job ends that way, re-finds the PR with `find-pipeline-pr.sh`, and calls the script.

**Tech Stack:** Bash 5 (`set -euo pipefail`), GitHub Actions YAML, Layer-1 bash tests with the `tests/mocks/` `gh` mock.

**Spec:** `docs/superpowers/specs/2026-12-18-review-job-unfinished-marker-design.md`

### Global Constraints

- `post-auto-review-block.sh` with `REVIEW_JOB_RESULT` unset or empty behaves exactly as today. Every existing assertion in `tests/run-script-tests.sh` stays green, unmodified.
- Reason strings, verbatim:
  - `cancelled` → `the review job did not finish (cancelled — most likely its timeout-minutes cap) — no verdict on the current head; see the run`
  - `failure` → `the review job did not finish (failed) — no verdict on the current head; see the run`
- Label is `ai:review-blocked`. No new label.
- Do not change any existing `timeout-minutes` value, either gate job, or either review job.
- New job: `!cancelled()` (never `always()`, #571 N2), `permissions` exactly `contents: read`, `pull-requests: write`, `issues: write`, a `timeout-minutes`, actions pinned by the same full SHA the gate jobs use.
- `actionlint` and `shellcheck -x -e SC1091` pass; `bash tests/run-all.sh` green.

### Review Focus

- **Superseded run.** The run is cancelled by the concurrency group. Expect the new job skipped (`!cancelled()`), never a comment over a newer run. Pinned in Task 2's wiring grep.
- **Successful review job.** Expect the new job skipped, the gate job unchanged. Pinned in Task 2.
- **Review job outputs empty after cancel.** The new job must not read `needs.ai_review_*.outputs.pr-number`; it re-finds the PR. Pinned in Task 2.
- **`REVIEW_JOB_RESULT` wins over `FOUND=false`.** A review that did not finish must not be reported as "could not find a PR". Pinned in Task 1.

---

### Task 1: `post-auto-review-block.sh` — `REVIEW_JOB_RESULT` reason

**Files:** `scripts/post-auto-review-block.sh`, `tests/run-script-tests.sh`

- [ ] **Step 1: Write the failing tests**

In `tests/run-script-tests.sh`, in the section `post-auto-review-block — reason selection + PR-vs-issue addressing`, directly after the two #474 self-fix-outcome blocks (they end with `"self-fix success → no did-not-finish note (#474)"`), add:

```bash
# #446: a review JOB that ended cancelled (its timeout-minutes cap) or failed
# skips the gate job, so ai_review_unfinished reports it with this reason.
LOG="$(mktemp)"
PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" \
REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=100 FOUND=true \
REVIEW_JOB_RESULT=cancelled MODE=human-merge \
  bash "$POST_BLOCK" >/dev/null
calls="$(cat "$LOG")"; rm -f "$LOG"
assert_contains "$calls" 'pr comment 100 --repo o/r --body Review held: the review job did not finish (cancelled — most likely its timeout-minutes cap) — no verdict on the current head; see the run. PR stays draft for human review.' \
  "review job cancelled → PR comment names it (#446)"
assert_contains "$calls" 'issue edit 42 --repo o/r --add-label ai:review-blocked' \
  "review job cancelled → labels ai:review-blocked (#446)"

LOG="$(mktemp)"
PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" \
REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=100 FOUND=true \
REVIEW_JOB_RESULT=failure \
  bash "$POST_BLOCK" >/dev/null
calls="$(cat "$LOG")"; rm -f "$LOG"
assert_contains "$calls" 'Auto-merge held: the review job did not finish (failed) — no verdict on the current head; see the run.' \
  "review job failed → PR comment names it (#446)"

# Precedence: an unfinished review is the reason even when no PR was found —
# it must not read as "could not find a pipeline-opened draft PR".
LOG="$(mktemp)"
PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" \
REPO=o/r ISSUE_NUMBER=42 FOUND=false \
REVIEW_JOB_RESULT=cancelled MODE=human-merge \
  bash "$POST_BLOCK" >/dev/null
calls="$(cat "$LOG")"; rm -f "$LOG"
assert_contains "$calls" 'issue comment 42 --repo o/r --body Review held: the review job did not finish (cancelled' \
  "review job cancelled + no PR → issue comment names the unfinished review (#446)"
assert_not_contains "$calls" 'could not find a pipeline-opened draft PR' \
  "review job cancelled wins over FOUND=false (#446)"

# Empty REVIEW_JOB_RESULT → unchanged behaviour.
LOG="$(mktemp)"
PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" \
REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=100 FOUND=true VERDICT=request_changes \
REVIEW_JOB_RESULT='' \
  bash "$POST_BLOCK" >/dev/null
calls="$(cat "$LOG")"; rm -f "$LOG"
assert_not_contains "$calls" 'did not finish' "empty REVIEW_JOB_RESULT → no unfinished note (#446)"
assert_contains "$calls" 'agent review verdict: request_changes (gate 4)' \
  "empty REVIEW_JOB_RESULT → verdict reason as before (#446)"
```

Check the mock's log format first (`tests/mocks/gh`): the existing #474 assertions use `issue edit 42 --repo o/r --add-label ai:review-blocked` and the #490 one uses `--body Review held: ...`, so the log is the argv joined by spaces. Match that; do not change the mock.

- [ ] **Step 2: Run the tests and watch them fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '#446|FAIL' | head -20`
Expected: the new `#446` assertions fail (no such reason yet); the empty-result ones pass.

- [ ] **Step 3: Implement**

In `scripts/post-auto-review-block.sh`:

Header, under `# Optional environment variables`, after the `SELF_FIX_OUTCOME` entry:

```bash
#   REVIEW_JOB_RESULT The review job's result when it did not succeed (#446):
#                     "cancelled" (most often its timeout-minutes cap) or
#                     "failure". Set only by ai_review_unfinished; it is the
#                     reason, ahead of FOUND, because a review that did not
#                     finish says nothing about the PR or the verdict.
```

Defaults block, after `PLAN_COVERAGE=...`:

```bash
REVIEW_JOB_RESULT="${REVIEW_JOB_RESULT:-}"
```

Reason chain: insert between the `SELF_MOD_BLOCKED` branch and the `FOUND` branch:

```bash
elif [[ "$REVIEW_JOB_RESULT" == 'cancelled' ]]; then
  reason='the review job did not finish (cancelled — most likely its timeout-minutes cap) — no verdict on the current head; see the run'
elif [[ "$REVIEW_JOB_RESULT" == 'failure' ]]; then
  reason='the review job did not finish (failed) — no verdict on the current head; see the run'
```

Add the bullet `#   - the review job itself ended cancelled/failure (#446)` to the reason list in the header, after the self-modification line.

- [ ] **Step 4: Run the tests and watch them pass**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5` and `shellcheck -x -e SC1091 scripts/post-auto-review-block.sh`
Expected: all pass, 0 failures; shellcheck silent.

- [ ] **Step 5: Commit**

```bash
git add scripts/post-auto-review-block.sh tests/run-script-tests.sh
git commit -m "fix(review): name a review job that did not finish in the blocked comment (#446)"
```

### Task 2: `ai_review_unfinished` job

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-script-tests.sh`

- [ ] **Step 1: Write the failing wiring tests**

In `tests/run-script-tests.sh`, after the Task 1 blocks, add:

```bash
# #446: when a review job ends cancelled/failure the gate job is skipped
# (`result == 'success'`), so a dedicated non-agent job reports it.
WF="$ROOT/.github/workflows/agent-implement.yml"
unfinished="$(awk '/^  ai_review_unfinished:/{on=1;print;next} on&&/^  [a-z_]+:$/{on=0} on' "$WF")"
assert_contains "$unfinished" 'needs: [ai_review_ai_merge, ai_review_human_merge]' \
  "ai_review_unfinished needs both review jobs (#446)"
assert_contains "$unfinished" '!cancelled()' \
  "ai_review_unfinished never reports a superseded run (#446, #571 N2)"
assert_not_contains "$unfinished" 'always()' \
  "ai_review_unfinished does not use always() (#446, #571 N2)"
# shellcheck disable=SC2016  # literal GitHub Actions expression, not shell
assert_contains "$unfinished" "contains(fromJSON('[\"cancelled\",\"failure\"]'), needs.ai_review_ai_merge.result)" \
  "ai_review_unfinished fires on an unfinished AI-merge review (#446)"
# shellcheck disable=SC2016  # literal GitHub Actions expression, not shell
assert_contains "$unfinished" "contains(fromJSON('[\"cancelled\",\"failure\"]'), needs.ai_review_human_merge.result)" \
  "ai_review_unfinished fires on an unfinished human-merge review (#446)"
assert_contains "$unfinished" 'scripts/find-pipeline-pr.sh' \
  "ai_review_unfinished re-finds the PR on its own runner (#446)"
assert_not_contains "$unfinished" 'outputs.pr-number }}' \
  "ai_review_unfinished does not trust a cancelled job's outputs (#446)"
assert_contains "$unfinished" 'REVIEW_JOB_RESULT:' \
  "ai_review_unfinished passes the review job result (#446)"
assert_contains "$unfinished" 'scripts/post-auto-review-block.sh' \
  "ai_review_unfinished posts the blocked comment + label (#446)"
assert_contains "$unfinished" '    timeout-minutes: ' \
  "ai_review_unfinished has a job timeout (#446)"
assert_not_contains "$unfinished" 'contents: write' \
  "ai_review_unfinished stays read-only on contents (#446)"
```

- [ ] **Step 2: Run and watch them fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E 'ai_review_unfinished' | head`
Expected: FAIL (job does not exist; `$unfinished` is empty). The two `assert_not_contains` lines pass vacuously at this point — that is expected.

- [ ] **Step 3: Add the job**

Append at the end of `.github/workflows/agent-implement.yml` (after `ai_review_human_merge_gate`, same 2-space job indent):

```yaml
  ai_review_unfinished:
    # #446: a review job that ends `cancelled` (its 45-minute timeout-minutes
    # cap, which GitHub reports as cancelled) or `failure` (lost runner, failed
    # setup step) skips its gate job, whose `if:` requires `success` — and the
    # PR used to stay draft with no label and no reason. This job says so.
    # Never an agent; outputs of the unfinished job are not trusted (they may
    # be empty after a cancel), so the PR is re-found here.
    # !cancelled(), not always() (#571 N2): a run superseded through the
    # per-issue concurrency group must not report over the newer run.
    name: Report unfinished review — issue #${{ inputs.issue-number }}
    needs: [ai_review_ai_merge, ai_review_human_merge]
    if: |
      !cancelled()
      && (contains(fromJSON('["cancelled","failure"]'), needs.ai_review_ai_merge.result)
          || contains(fromJSON('["cancelled","failure"]'), needs.ai_review_human_merge.result))
    runs-on: ${{ fromJSON(inputs.gate-runner-labels != '' && inputs.gate-runner-labels || inputs.runner-labels) }}
    timeout-minutes: 10
    permissions:
      contents: read
      pull-requests: write
      issues: write
    steps:
      - name: Checkout consumer repo
        uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683  # v4.2.2
        with:
          persist-credentials: false

      - name: Checkout agent-workflow scripts
        if: ${{ !inputs.local-scripts }}
        uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683  # v4.2.2
        with:
          repository: ${{ inputs.pipeline-repo }}
          ref: ${{ inputs.pipeline-ref }}
          path: .claude-pipeline
          persist-credentials: false
          sparse-checkout: |
            scripts

      - name: Mirror local scripts to .claude-pipeline (self-test mode)
        if: ${{ inputs.local-scripts }}
        run: mkdir -p .claude-pipeline/scripts && cp -r scripts/. .claude-pipeline/scripts/

      - name: Find pipeline-opened PR
        id: find_pr
        env:
          GH_TOKEN: ${{ github.token }}
          REPO: ${{ github.repository }}
          ISSUE_NUMBER: ${{ inputs.issue-number }}
          AUTHOR_ALLOWLIST: ${{ inputs.pipeline-author-allowlist }}
        run: bash .claude-pipeline/scripts/find-pipeline-pr.sh

      - name: Mark issue blocked — review did not finish
        env:
          GH_TOKEN: ${{ github.token }}
          REPO: ${{ github.repository }}
          ISSUE_NUMBER: ${{ inputs.issue-number }}
          PR_NUMBER: ${{ steps.find_pr.outputs.pr-number }}
          FOUND: ${{ steps.find_pr.outputs.found }}
          REVIEW_JOB_RESULT: ${{ needs.ai_review_human_merge.result == 'skipped' && needs.ai_review_ai_merge.result || needs.ai_review_human_merge.result }}
          MODE: ${{ needs.ai_review_human_merge.result == 'skipped' && 'ai-merge' || 'human-merge' }}
        run: bash .claude-pipeline/scripts/post-auto-review-block.sh
```

Before pasting, confirm against the gate jobs in the same file: the checkout SHA, `inputs.gate-runner-labels`, `inputs.pipeline-author-allowlist`, and that `find-pipeline-pr.sh` writes `found` and `pr-number` to `$GITHUB_OUTPUT` (`scripts/find-pipeline-pr.sh` header). If any name differs, use the file's name. Re-run the Step 1 greps against what you wrote.

- [ ] **Step 4: Run tests and lint**

Run:

```bash
bash tests/run-script-tests.sh 2>&1 | tail -5
actionlint .github/workflows/agent-implement.yml
bash tests/run-caller-permissions-tests.sh 2>&1 | tail -3
```

Expected: all green. If `run-caller-permissions-tests.sh` complains that a job's permissions exceed a consumer stub ceiling, the new job's block must match the gate jobs' exactly — fix the job, not the test.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/agent-implement.yml tests/run-script-tests.sh
git commit -m "fix(pipeline): report a review job that ends cancelled or failed (#446)"
```

### Task 3: Full verification

**Files:** none (verification only)

`CHANGELOG.md` is generated by git-cliff at release time from the Conventional Commit subjects (`chore(release): ...` commits); do not edit it here.

- [ ] **Step 1: Full suite and lint**

Run:

```bash
bash tests/run-all.sh 2>&1 | tail -15
mapfile -t files < <(find scripts tests -type f -name '*.sh' | sort); shellcheck -x -e SC1091 "${files[@]}"
actionlint
```

Expected: all green, shellcheck and actionlint silent. Fix any failure in the code from Tasks 1–2, never by loosening a test.
