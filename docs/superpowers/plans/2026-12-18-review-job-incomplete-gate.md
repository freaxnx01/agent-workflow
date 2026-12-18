# Review job that does not finish still reaches its gate (#375) Implementation Plan

> **For agentic workers:** Implement task by task, TDD. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a review job (`ai_review_ai_merge` or `ai_review_human_merge`) ends as `failure` or `cancelled`, its gate job still runs. The gate resolves the verdict to `incomplete`, does not promote, and labels the issue `ai:review-blocked` with a reason that names the job result.

**Architecture:** One script change and one workflow change.
- `scripts/post-auto-review-block.sh` gets a new reason branch, driven by `REVIEW_JOB_RESULT` and `REVIEW_FIRST_VERDICT`.
- In `.github/workflows/agent-implement.yml`, both gate jobs change in three places: the job `if:` (`result != 'skipped'`, still `!cancelled()`), the "Resolve gated verdict" step (forces `incomplete`), and the "Mark issue blocked" env (passes the two new vars).

Tests are Layer-1 tests in `tests/run-script-tests.sh`: mock-driven script tests plus awk-on-workflow structural asserts.

**Tech Stack:** Bash 5, GitHub Actions YAML, `tests/mocks/gh`, `actionlint`, `shellcheck`.

**Global Constraints:**
- Keep `!cancelled()` on both gate jobs. Never use `always()` there (#571 N2: a superseded run must not label over the newer run).
- Do not change any `timeout-minutes:` value. The existing asserts at `tests/run-script-tests.sh:1940-1945` must stay green.
- Inline bash in a YAML step stays at 5 lines or fewer.
- Do not touch the review jobs themselves (`ai_review_ai_merge`, `ai_review_human_merge`), only the gate jobs.

---

### Task 1: Name an unfinished review job in the block reason

**Files:** `scripts/post-auto-review-block.sh`, `tests/run-script-tests.sh`

**Interfaces:** `post-auto-review-block.sh` gets two new optional env vars, `REVIEW_JOB_RESULT` and `REVIEW_FIRST_VERDICT`.

- [ ] **Step 1: Write the failing test**

In `tests/run-script-tests.sh`, insert directly after the `#474` self-fix-success block (the one ending `"self-fix success → no did-not-finish note (#474)"`):

```bash
# #375: a review job that ended failure/cancelled still reaches its gate; the
# block reason must name the job result and the first verdict, and the label
# stays ai:review-blocked (VERDICT=incomplete is not review_failed).
LOG="$(mktemp)"
PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" \
REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=100 FOUND=true \
VERDICT=incomplete REVIEW_JOB_RESULT=cancelled REVIEW_FIRST_VERDICT=request_changes \
MODE=human-merge \
  bash "$POST_BLOCK" >/dev/null
calls="$(cat "$LOG")"; rm -f "$LOG"
assert_contains "$calls" 'Review held: the review job did not finish (job result: cancelled; first review verdict: request_changes)' \
  "cancelled review job → reason names job result and first verdict (#375)"
assert_contains "$calls" 'issue edit 42 --repo o/r --add-label ai:review-blocked' \
  "cancelled review job → labels ai:review-blocked (#375)"

# Job died before find_pr: no PR, no verdict → issue comment, job reason wins.
LOG="$(mktemp)"
PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" \
REPO=o/r ISSUE_NUMBER=42 FOUND= VERDICT=incomplete REVIEW_JOB_RESULT=failure \
  bash "$POST_BLOCK" >/dev/null
calls="$(cat "$LOG")"; rm -f "$LOG"
assert_contains "$calls" 'issue comment 42 --repo o/r --body Auto-review held: the review job did not finish (job result: failure; first review verdict: <none>)' \
  "failed review job before find_pr → issue comment names it (#375)"

# A successful review job keeps today's reasons.
LOG="$(mktemp)"
PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" \
REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=100 FOUND=true \
VERDICT=request_changes REVIEW_JOB_RESULT=success \
  bash "$POST_BLOCK" >/dev/null
calls="$(cat "$LOG")"; rm -f "$LOG"
assert_not_contains "$calls" 'review job did not finish' "successful review job → no job-result reason (#375)"
assert_contains "$calls" 'agent review verdict: request_changes (gate 4)' \
  "successful review job → unchanged verdict reason (#375)"

# The self-mod guard still wins over an unfinished job.
LOG="$(mktemp)"
PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" \
REPO=o/r ISSUE_NUMBER=42 SELF_MOD_BLOCKED=true REVIEW_JOB_RESULT=cancelled \
  bash "$POST_BLOCK" >/dev/null
calls="$(cat "$LOG")"; rm -f "$LOG"
assert_contains "$calls" 'self-modification guard' "self-mod guard precedes the job-result reason (#375)"
```

- [ ] **Step 2: Run, confirm failure**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '#375|passed|failed'`
Expected: the `#375` asserts that name the job result fail. The two "successful review job" asserts and the self-mod one already pass.

- [ ] **Step 3: Implement**

In `scripts/post-auto-review-block.sh`:

1. In the header's "Optional environment variables" list, after `PLAN_COVERAGE`, add:

```bash
#   REVIEW_JOB_RESULT    needs.<review job>.result (#375). Anything but
#                        "success" (failure / cancelled) means the review job
#                        did not finish; the gate still runs and refuses.
#   REVIEW_FIRST_VERDICT The review job's first-verdict output, quoted in that
#                        reason so the operator sees what the review said.
```

   Also add `#   - the review job did not finish (job cap, lost runner, hard failure) (#375)` to the reason-chain list, as its second entry.

2. With the other defaults, add:

```bash
REVIEW_JOB_RESULT="${REVIEW_JOB_RESULT:-}"
REVIEW_FIRST_VERDICT="${REVIEW_FIRST_VERDICT:-}"
```

3. In the reason chain, insert a new branch between the `SELF_MOD_BLOCKED` branch and the `FOUND != true` branch:

```bash
elif [[ -n "$REVIEW_JOB_RESULT" && "$REVIEW_JOB_RESULT" != 'success' ]]; then
  reason="the review job did not finish (job result: ${REVIEW_JOB_RESULT}; first review verdict: ${REVIEW_FIRST_VERDICT:-<none>}) — the PR was not promoted; see the run"
```

- [ ] **Step 4: Run, confirm pass**

Run: `bash tests/run-script-tests.sh` and `shellcheck -x scripts/post-auto-review-block.sh`
Expected: all asserts pass, no shellcheck findings.

- [ ] **Step 5: Commit**

```bash
git add scripts/post-auto-review-block.sh tests/run-script-tests.sh
git commit -m "fix(pipeline): name an unfinished review job in the block reason (#375)"
```

### Task 2: Run both gates when the review job did not finish, and never promote then

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-script-tests.sh`

- Modify: `.github/workflows/agent-implement.yml`

**Interfaces:** gate job `if:`; the `Resolve gated verdict` step's new `REVIEW_JOB_RESULT` env, plus `value=incomplete`; the two new env vars on both `Mark issue blocked …` steps.

- [ ] **Step 1: Write the failing structural test**

In `tests/run-script-tests.sh`, insert directly after the `#474` wiring block (the one ending `"both gates' blocked steps receive the self-fix outcome (#474, #535)"`):

```bash
# #375: a review job that ended failure/cancelled must still reach its gate —
# but a superseded run must not (#571 N2), so !cancelled() stays and always()
# is never used. The gate then forces a non-approve verdict and labels.
for gate in ai_review_ai_merge_gate ai_review_human_merge_gate; do
  review="${gate%_gate}"
  gate_if="$(awk -v j="  $gate:" '$0==j{on=1;next} on&&/^    if:/{print;exit}' "$WF")"
  assert_contains "$gate_if" "!cancelled()" "$gate keeps !cancelled() (#375, #571 N2)"
  assert_contains "$gate_if" "needs.$review.result != 'skipped'" "$gate runs unless the review job was skipped (#375)"
  assert_not_contains "$gate_if" "needs.$review.result == 'success'" "$gate does not require a successful review job (#375)"
  assert_not_contains "$gate_if" "always()" "$gate never uses always() (#571 N2)"
done
verdict_blocks="$(awk '/^      - name: Resolve gated verdict$/{on=1;print;next} on&&/^      - name: /{on=0} on' "$WF")"
# shellcheck disable=SC2016  # literal GitHub Actions expression, not shell
assert_equals "$(printf '%s\n' "$verdict_blocks" | grep -c 'REVIEW_JOB_RESULT: ${{ needs.ai_review_.*\.result }}')" "2" \
  "both gates' verdict steps read the review job result (#375)"
assert_equals "$(printf '%s\n' "$verdict_blocks" | grep -c 'incomplete')" "2" \
  "both gates' verdict steps force 'incomplete' on an unfinished review job (#375)"
# shellcheck disable=SC2016  # literal GitHub Actions expression, not shell
assert_equals "$(grep -c 'REVIEW_JOB_RESULT: ${{ needs.ai_review_' "$WF")" "4" \
  "verdict + blocked steps in both gates receive the review job result (#375)"
# shellcheck disable=SC2016  # literal GitHub Actions expression, not shell
assert_equals "$(grep -c 'REVIEW_FIRST_VERDICT: ${{ needs.ai_review_' "$WF")" "2" \
  "both gates' blocked steps receive the first verdict (#375)"
```

- [ ] **Step 2: Run, confirm failure**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '#375|passed|failed'`
Expected: the new structural asserts fail.

- [ ] **Step 3: Implement in `.github/workflows/agent-implement.yml`**

1. `ai_review_ai_merge_gate` job `if:` (currently `${{ !cancelled() && needs.ai_review_ai_merge.result == 'success' }}`):

```yaml
    # #375: a review job that ended failure/cancelled (job cap, lost runner)
    # must still reach the gate so the issue gets labelled; skipped stays out.
    # !cancelled(), not always() (#571 N2): a superseded run must not label.
    if: ${{ !cancelled() && needs.ai_review_ai_merge.result != 'skipped' }}
```

2. `ai_review_human_merge_gate`: the same change, using `needs.ai_review_human_merge.result`.

3. In **both** gates' `Resolve gated verdict` step, add `REVIEW_JOB_RESULT: ${{ needs.<review>.result }}` to `env:` and replace the `run:` body. For the AI-merge gate:

```yaml
      - name: Resolve gated verdict
        # Without self-fix no bash agent ran, so the first verdict is trusted.
        # #375: an unfinished review job never yields a usable verdict.
        id: verdict
        env:
          VERDICT: ${{ needs.ai_review_ai_merge.outputs.self-fix-outcome == 'skipped' && needs.ai_review_ai_merge.outputs.first-verdict || needs.ai_review_ai_merge.outputs.verdict }}
          ITERATIONS: ${{ needs.ai_review_ai_merge.outputs.self-fix-iterations-used }}
          REVIEW_JOB_RESULT: ${{ needs.ai_review_ai_merge.result }}
        run: |
          [[ "$REVIEW_JOB_RESULT" == 'success' ]] || VERDICT=incomplete
          printf 'value=%s\n' "$VERDICT" >> "$GITHUB_OUTPUT"
          printf 'iterations-used=%s\n' "${ITERATIONS:-0}" >> "$GITHUB_OUTPUT"
```

   The human-merge gate gets the identical change, with `ai_review_human_merge`.

4. In **both** `Mark issue blocked …` steps, add these two lines to `env:`, right after `SELF_FIX_OUTCOME:` (AI-merge shown; human-merge uses `ai_review_human_merge`):

```yaml
          REVIEW_JOB_RESULT: ${{ needs.ai_review_ai_merge.result }}
          REVIEW_FIRST_VERDICT: ${{ needs.ai_review_ai_merge.outputs.first-verdict }}
```

   The blocked steps' `if:` is unchanged. `steps.verdict.outputs.value != 'approve'` already fires on `incomplete`.

5. Update the two review-job comments that mention "the silent failure #384/#474 fixed" (`:1738-1740`, `:2352-2354`). Append: `A job that still ends failure/cancelled reaches its gate, which labels it (#375).`

- [ ] **Step 4: Run, confirm pass**

Run: `bash tests/run-script-tests.sh && actionlint .github/workflows/agent-implement.yml && bash tests/run-all.sh`
Expected: all green. In particular, the `#474` asserts (`timeout-minutes: 45` count 2, `SELF_FIX_OUTCOME` count 2) and the `#490` `REVIEW_REASON` count 2 still pass.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/agent-implement.yml tests/run-script-tests.sh
git commit -m "fix(pipeline): run the review gates when the review job does not finish (#375)"
```

### Task 3: Changelog

**Files:** `CHANGELOG.md`

- [ ] **Step 1:** Under `[Unreleased]` → `Fixed`, add: `A review job that ends failed or cancelled (job cap, lost runner) now still reaches its gate, which leaves the PR draft and labels the issue ai:review-blocked instead of leaving no signal (#375).`
- [ ] **Step 2:** Commit: `docs(changelog): note the unfinished-review-job gate fix (#375)`
