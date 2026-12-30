# Self-Fix Deadline Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The self-fix loop ends before the 30-minute step cap, with its outputs written and the reason on the PR.

**Architecture:** `self-fix-loop.sh` keeps a time budget from its own start. It hands the fix command an absolute deadline, limits the re-review to the time left, and starts no pass that cannot finish. `self-fix-pr.sh` bounds only the agent call.

**Tech Stack:** Bash, coreutils `timeout`, `gh` (mocked in tests).

**Spec:** `docs/superpowers/specs/2026-12-30-self-fix-deadline-design.md`

## Global Constraints

- Do not change any file under `.github/workflows/`. The pipeline cannot push such a change.
- Defaults: `SELF_FIX_DEADLINE_SECONDS` 1680 (0 when `FORGE=azdo`; 0 means no deadline), `SELF_FIX_REVIEW_RESERVE_SECONDS` 480, `SELF_FIX_MIN_FIX_SECONDS` 480.
- Fix-command variable: `FIX_AGENT_DEADLINE`, an epoch second, empty for no deadline. Exit code when time runs out: 124.
- With no deadline, both scripts behave exactly as today.
- The loop still exits 0 on every outcome and always writes `verdict`, `iterations-used`, `head-sha` and `unverifiable`.
- Existing assertions stay unchanged and pass. The `abort_iteration` texts are pinned.
- Tests use no network. `shellcheck -x -e SC1091` is clean on every file touched.
- Update each script's header comment for new variables and exit codes.

## Review Focus

- The fix agent finishes just in time, then commit and push run: the push is not cut off and the SHA is reported. Pinned in Task 1.
- The fix agent edited files before time ran out: nothing is committed or pushed. Pinned in Task 1.
- Posting the reason fails: outputs are still written and the exit code is 0. Pinned in Task 2.
- The push used up the remaining time: the re-review is skipped, never called with a budget of 0. Pinned in Task 2.
- The Azure DevOps path: no deadline and an unchanged review budget. Pinned in Task 2.

---

### Task 1: `self-fix-pr.sh` bounds the fix agent

**Files:** `scripts/self-fix-pr.sh`, `tests/mocks/self-fix-agent-slow`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: env `FIX_AGENT_DEADLINE=<epoch second>` (optional); exit code 124 when the fix agent ran out of time and nothing was pushed.

- [ ] **Step 1: Create the mock `tests/mocks/self-fix-agent-slow`** (executable). It edits first, so a test can prove the edit is dropped:

```bash
#!/usr/bin/env bash
#
# self-fix-agent-slow — self-fix-pr.sh FIX_AGENT_CMD mock for Layer-1 tests:
# edits a file, then runs past any short deadline (#1109).
set -euo pipefail
IFS=$'\n\t'
printf 'half done\n' >> file.txt
sleep 30
```

- [ ] **Step 2: Write the failing tests** in `tests/run-script-tests.sh`, after the "Fix agent crashes → exit 1" case:

```bash
# #1109: a fix agent that passes FIX_AGENT_DEADLINE is stopped, and its
# unfinished work is neither committed nor pushed.
REPO_DIR="$(make_self_fix_repo)"
before_sha="$(git -C "$REPO_DIR" rev-parse HEAD)"
ec="$(run_capture_ec env WORK_DIR="$REPO_DIR" SKIP_CLONE=1 SKIP_PUSH=1 \
        REPO=o/r HEAD_REF=fix-branch ITERATION=1 \
        FIX_AGENT_DEADLINE="$(( $(date +%s) + 2 ))" \
        FIX_AGENT_CMD="$MOCKS/self-fix-agent-slow" \
        bash "$SELF_FIX_PR" 99 "$CONCERNS")"
assert_equals "$ec" "124" "fix agent past its deadline → exit 124 (#1109)"
assert_equals "$(git -C "$REPO_DIR" rev-parse HEAD)" "$before_sha" \
  "timed-out fix → no commit from the partial work (#1109)"
rm -rf "$REPO_DIR"

# A deadline that has already passed: the agent is not started at all.
REPO_DIR="$(make_self_fix_repo)"
ec="$(run_capture_ec env WORK_DIR="$REPO_DIR" SKIP_CLONE=1 SKIP_PUSH=1 \
        REPO=o/r HEAD_REF=fix-branch ITERATION=1 FIX_AGENT_DEADLINE=1 \
        FIX_AGENT_CMD="$MOCKS/self-fix-agent" \
        bash "$SELF_FIX_PR" 99 "$CONCERNS")"
assert_equals "$ec" "124" "deadline already passed → exit 124 (#1109)"
assert_equals "$(cat "$REPO_DIR/file.txt")" "hello" "deadline already passed → agent never ran (#1109)"
rm -rf "$REPO_DIR"

# In time: commit, push and the SHA report run as without a deadline.
REPO_DIR="$(make_self_fix_repo)"
BARE_REMOTE="$(mktemp -d)"
git init --bare -q -b main "$BARE_REMOTE"
git -C "$REPO_DIR" remote add origin "$BARE_REMOTE"
git -C "$REPO_DIR" push --quiet origin main
SHA_FILE="$(mktemp)"
out="$(WORK_DIR="$REPO_DIR" SKIP_CLONE=1 \
       REPO=o/r HEAD_REF=main ITERATION=1 FIX_AGENT_DEADLINE="$(( $(date +%s) + 60 ))" \
       FIX_AGENT_CMD="$MOCKS/self-fix-agent" SELF_FIX_SHA_FILE="$SHA_FILE" \
       bash "$SELF_FIX_PR" 99 "$CONCERNS")"
assert_contains "$out" 'fixed=true' "fix within its deadline → fixed=true (#1109)"
assert_equals "$(cat "$SHA_FILE")" "$(git -C "$BARE_REMOTE" rev-parse main)" \
  "fix within its deadline → pushed SHA reported (#1109)"
rm -f "$SHA_FILE"; rm -rf "$REPO_DIR" "$BARE_REMOTE"

# A crash is still a crash, and a malformed deadline is a usage error.
REPO_DIR="$(make_self_fix_repo)"
ec="$(run_capture_ec env WORK_DIR="$REPO_DIR" SKIP_CLONE=1 SKIP_PUSH=1 \
        REPO=o/r HEAD_REF=fix-branch ITERATION=1 \
        FIX_AGENT_DEADLINE="$(( $(date +%s) + 60 ))" \
        FIX_AGENT_CMD="$MOCKS/self-fix-agent-fail" \
        bash "$SELF_FIX_PR" 99 "$CONCERNS")"
assert_equals "$ec" "1" "fix agent crash within its deadline → still exit 1 (#1109)"
ec="$(run_capture_ec env WORK_DIR="$REPO_DIR" SKIP_CLONE=1 SKIP_PUSH=1 \
        REPO=o/r HEAD_REF=fix-branch ITERATION=1 FIX_AGENT_DEADLINE=soon \
        FIX_AGENT_CMD="$MOCKS/self-fix-agent" \
        bash "$SELF_FIX_PR" 99 "$CONCERNS")"
assert_equals "$ec" "2" "non-numeric FIX_AGENT_DEADLINE → exit 2 (#1109)"
rm -rf "$REPO_DIR"
```

- [ ] **Step 3: Run and see them fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep '✗'`
Expected: the 124 and exit-2 assertions fail; the slow-agent case takes 30 s.

- [ ] **Step 4: Implement in `scripts/self-fix-pr.sh`**

  - Default `FIX_AGENT_DEADLINE` to empty and validate it next to the other inputs: it is empty or matches `^[0-9]+$`, otherwise an `error:` line and exit 2.
  - Add `run_fix_agent()` and replace the current `if ! ( cd "$WORK_DIR" && "$FIX_AGENT_CMD" "$PROMPT_FILE" )` block:

```bash
# #1109: only the agent is bounded. Commit and push run outside the timeout, so
# a push is never cut off before its SHA is reported.
run_fix_agent() {
  if [[ -z "$FIX_AGENT_DEADLINE" ]]; then
    "$FIX_AGENT_CMD" "$PROMPT_FILE"
    return
  fi
  local rc=0 budget
  budget=$(( FIX_AGENT_DEADLINE - $(date +%s) ))
  (( budget > 0 )) || return 124
  # -k: an agent that ignores SIGTERM is killed 30s later.
  timeout -k 30s "${budget}s" "$FIX_AGENT_CMD" "$PROMPT_FILE" || rc=$?
  # 137 is that SIGKILL; both mean the time ran out.
  if (( rc == 137 )); then rc=124; fi
  return "$rc"
}

fix_rc=0
( cd "$WORK_DIR" && run_fix_agent ) || fix_rc=$?
rm -f "$PROMPT_FILE"
if (( fix_rc == 124 )) && [[ -n "$FIX_AGENT_DEADLINE" ]]; then
  printf 'error: fix agent ran out of time -- nothing pushed\n' >&2
  exit 124
elif (( fix_rc != 0 )); then
  printf 'error: fix agent invocation failed\n' >&2
  exit 1
fi
```

  - Header: document `FIX_AGENT_DEADLINE` and exit code 124.

- [ ] **Step 5: Run the tests**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5 && bash tests/run-self-fix-plan-tests.sh | tail -3 && shellcheck -x -e SC1091 scripts/self-fix-pr.sh tests/mocks/self-fix-agent-slow tests/run-script-tests.sh`
Expected: all pass, shellcheck prints nothing.

- [ ] **Step 6: Commit**

```bash
git add scripts/self-fix-pr.sh tests/mocks/self-fix-agent-slow tests/run-script-tests.sh
git commit -m "fix(self-fix): stop the fix agent at a deadline (#1109)"
```

### Task 2: `self-fix-loop.sh` keeps a time budget and reports a time stop

**Files:** `scripts/self-fix-loop.sh`, `tests/mocks/clock/date`, `tests/mocks/self-fix-loop-fix-stub`, `tests/mocks/self-fix-loop-review-stub`, `tests/run-script-tests.sh`, `tests/run-azdo-review-tests.sh`

**Interfaces:**
- Consumes: from Task 1, `FIX_AGENT_DEADLINE` and exit code 124 of the fix command.
- Produces: env `SELF_FIX_DEADLINE_SECONDS`, `SELF_FIX_REVIEW_RESERVE_SECONDS`, `SELF_FIX_MIN_FIX_SECONDS`; one PR comment starting `Self-fix stopped:` on a time stop.

- [ ] **Step 1: Add a fake clock.** `tests/mocks/clock/date` (executable), in its own directory so that only tests which put it on PATH see it:

```bash
#!/usr/bin/env bash
#
# date — fake clock for the self-fix deadline tests (#1109). `date +%s` prints
# the number in $CLOCK_FILE; the loop stubs move it forward. Anything else goes
# to the real date.
set -euo pipefail
if [[ "$*" == "+%s" ]]; then
  cat "${CLOCK_FILE:?CLOCK_FILE must be set}"
else
  command -p date "$@"
fi
```

- [ ] **Step 2: Extend both loop stubs.** All new variables are optional, and unset means today's behaviour. Document them in the stub headers.

  - Fix stub: `FIX_TAKES` is a comma-separated list of seconds. Entry `$ITERATION` is added to the number in `$CLOCK_FILE`. `FIX_DEADLINE_LOG` gets one line `iteration=<n> deadline=<FIX_AGENT_DEADLINE>`. `FIX_EXIT=<n>` exits with that code after logging, without writing a SHA.
  - Review stub: `REVIEW_TAKES` works like `FIX_TAKES`. `REVIEW_BUDGET_LOG` gets one line `iteration=<n> budget=<AGENT_TIMEOUT_SECONDS>`.

- [ ] **Step 3: Write the failing tests** in `tests/run-script-tests.sh`, before the loop section's "Error paths":

```bash
# --- #1109: the loop's own deadline ---
# loop_run_timed <name=value>... — loop_run on a fake clock starting at 1000,
# with gh mocked. Leaves the outputs in $out and the logs in $TD.
loop_run_timed() {
  TD="$(mktemp -d)"
  printf '1000\n' > "$TD/clock"
  : > "$TD/fix"; : > "$TD/gh"; : > "$TD/body"; : > "$TD/deadline"; : > "$TD/budget"
  out="$(loop_run "$TD/fix" 'request_changes,approve' \
    env PATH="$MOCKS/clock:$MOCKS:$PATH" CLOCK_FILE="$TD/clock" \
        GH_MOCK_LOG="$TD/gh" GH_MOCK_BODY_LOG="$TD/body" \
        FIX_DEADLINE_LOG="$TD/deadline" REVIEW_BUDGET_LOG="$TD/budget" \
        MAX_ITERATIONS=2 AGENT_TIMEOUT_SECONDS=1200 "$@")"
}

# PR #1089's times: fix and re-review complete, no second fix is started.
loop_run_timed FIX_TAKES=1064 REVIEW_TAKES=415
assert_equals "$(wc -l < "$TD/fix" | tr -d ' ')" "1" "too little time left → no second fix (#1109)"
assert_contains "$out" 'verdict=request_changes' "no second fix → last verdict reported (#1109)"
assert_contains "$out" 'iterations-used=1' "no second fix → one iteration reported (#1109)"
assert_equals "$(cat "$TD/deadline")" 'iteration=1 deadline=2200' \
  "fix deadline = start + 1680 - 480 (#1109)"
assert_equals "$(cat "$TD/budget")" 'iteration=1 budget=616' \
  "re-review is limited to the time left (#1109)"
assert_contains "$(cat "$TD/body")" 'Self-fix stopped: too little time is left for fix pass 2' \
  "the PR comment says why no second fix ran (#1109)"
rm -rf "$TD"

# Two short passes fit, and the inherited review budget is never raised.
loop_run_timed FIX_TAKES=300,300 REVIEW_TAKES=60,60
assert_contains "$out" 'verdict=approve' "two short passes still run (#1109)"
assert_equals "$(sed -n 1p "$TD/budget")" 'iteration=1 budget=1200' \
  "enough time left → inherited review budget kept (#1109)"
assert_equals "$(wc -c < "$TD/body" | tr -d ' ')" "0" "no time stop → no comment (#1109)"
rm -rf "$TD"

# Exactly 960s left starts a pass, 959s does not.
loop_run_timed FIX_TAKES=700 REVIEW_TAKES=20
assert_contains "$out" 'iterations-used=2' "960s left → second pass starts (#1109)"
rm -rf "$TD"
loop_run_timed FIX_TAKES=700 REVIEW_TAKES=21
assert_contains "$out" 'iterations-used=1' "959s left → second pass not started (#1109)"
rm -rf "$TD"

# The fix command reports a timeout.
loop_run_timed FIX_EXIT=124
assert_contains "$out" 'verdict=request_changes' "fix timed out → verdict unchanged (#1109)"
assert_contains "$out" 'iterations-used=0' "fix timed out → not counted (#1109)"
assert_contains "$out" "head-sha=$OLD_SHA" "fix timed out → head unchanged (#1109)"
assert_equals "$(wc -c < "$TD/budget" | tr -d ' ')" "0" "fix timed out → no re-review (#1109)"
assert_contains "$(cat "$TD/body")" 'Self-fix stopped: the time budget ran out during fix pass 1' \
  "the PR comment names the timed-out fix (#1109)"
rm -rf "$TD"

# The push used up the rest of the time.
loop_run_timed FIX_TAKES=1680
assert_equals "$(wc -c < "$TD/budget" | tr -d ' ')" "0" "no time left → re-review skipped (#1109)"
assert_contains "$out" "head-sha=$NEW1_SHA" "re-review skipped → head-sha is the pushed SHA (#1109)"
assert_contains "$(cat "$TD/body")" "${NEW1_SHA:0:7}" "the PR comment names the unreviewed commit (#1109)"
assert_contains "$(cat "$TD/body")" 'has not been reviewed' "the PR comment says it was not reviewed (#1109)"
rm -rf "$TD"

# The re-review itself ran into the deadline.
loop_run_timed FIX_TAKES=1200 REVIEW_TAKES=480 REVIEW_VERDICTS=review_failed
assert_contains "$out" 'verdict=review_failed' "re-review cut off → review_failed (#1109)"
assert_contains "$(cat "$TD/body")" 'Self-fix stopped: the time budget ran out during the re-review of fix pass 1' \
  "the PR comment names the cut-off re-review (#1109)"
rm -rf "$TD"

# review_failed with time to spare is not a time stop.
loop_run_timed FIX_TAKES=60 REVIEW_TAKES=60 REVIEW_VERDICTS=review_failed
assert_equals "$(wc -c < "$TD/body" | tr -d ' ')" "0" "early review_failed → no time comment (#1109)"
rm -rf "$TD"

# A failed comment costs nothing but the comment.
FAILMAP="$(mktemp)"; printf 'pr comment\n' > "$FAILMAP"
loop_run_timed FIX_EXIT=124 GH_MOCK_FAIL_MAP="$FAILMAP"
assert_contains "$out" 'verdict=request_changes' "comment fails → outputs still written (#1109)"
rm -rf "$TD"; rm -f "$FAILMAP"

# 0 switches the deadline off.
loop_run_timed SELF_FIX_DEADLINE_SECONDS=0 FIX_TAKES=5000 REVIEW_TAKES=5000
assert_contains "$out" 'iterations-used=2' "deadline 0 → passes are not limited (#1109)"
assert_equals "$(sed -n 1p "$TD/deadline")" 'iteration=1 deadline=' "deadline 0 → no fix deadline (#1109)"
assert_equals "$(sed -n 1p "$TD/budget")" 'iteration=1 budget=1200' "deadline 0 → review budget untouched (#1109)"
rm -rf "$TD"

ec="$(run_capture_ec env PR_NUMBER=1 REPO=o/r HEAD_SHA=x HEAD_REF=y INITIAL_VERDICT=request_changes \
  CONCERNS_FILE="$LOOP_CONCERNS" MAX_ITERATIONS=1 SELF_FIX_DEADLINE_SECONDS=abc bash "$SELF_FIX_LOOP")"
assert_equals "$ec" "2" "non-numeric SELF_FIX_DEADLINE_SECONDS → exit 2 (#1109)"

# The default has to stay at least 2 minutes below the workflow's step cap.
step_cap="$(printf '%s\n' "$self_fix_blocks" | awk '/^        timeout-minutes:/{print $2; exit}')"
default_deadline="$(sed -n 's/^DEFAULT_DEADLINE_SECONDS=\([0-9]*\)$/\1/p' "$SELF_FIX_LOOP")"
if (( default_deadline > 0 && default_deadline + 120 <= step_cap * 60 )); then
  pass "default deadline leaves 2 minutes below the step cap (#1109)"
else
  fail "default deadline leaves 2 minutes below the step cap (#1109)" "deadline=$default_deadline cap=${step_cap}m"
fi
```

  In `tests/run-azdo-review-tests.sh`, section "self-fix-loop.sh on azdo", add `FIX_DEADLINE_LOG="$T/deadline.log"`, `REVIEW_BUDGET_LOG="$T/budget.log"` and `AGENT_TIMEOUT_SECONDS=1200` to the existing loop call, and after its assertions:

```bash
assert_contains "azdo loop: the fix gets no deadline (#1109)" "$(printf 'iteration=1 deadline=\niteration=2')" "$(cat "$T/deadline.log")"
assert_contains "azdo loop: the review budget is untouched (#1109)" "iteration=1 budget=1200" "$(cat "$T/budget.log")"
```

- [ ] **Step 4: Run and see them fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep '✗'`
Expected: the `#1109` loop assertions fail; nothing else does.

- [ ] **Step 5: Implement in `scripts/self-fix-loop.sh`**

  - Near the top, on a line of its own (the last test reads it): `DEFAULT_DEADLINE_SECONDS=1680`. A comment says why: 2 minutes below the 30-minute step cap in `agent-implement.yml`, for the 30 s kill grace and posting.
  - Take the start time with `date +%s` before the first iteration. Resolve the three variables from Global Constraints; with `FORGE=azdo` the deadline defaults to 0. Each must match `^[0-9]+$`, otherwise an `error:` line and exit 2.
  - `time_left()` prints the seconds until the deadline and may be negative. Call it only when a deadline is set.
  - `review_budget()` prints the smaller of `${AGENT_TIMEOUT_SECONDS:-600}` and the time left. An inherited value that does not match `^[1-9][0-9]*$` is passed through as is, so `review-pr.sh` still rejects it.
  - `stop_for_time <text>` prints the text to stderr and as `::warning::self-fix-loop: <text>`, writes `Self-fix stopped: <text>` to a temp file, posts it with `forge_pr_comment "$PR_NUMBER" "$file" >/dev/null`, and turns a posting failure into a `::warning::`. It never fails and never exits. Add its temp file to the existing EXIT trap.
  - Loop changes, all skipped when there is no deadline:
    1. Before the fix: `time_left` below minimum fix + reserve → `stop_for_time`, `break`.
    2. Pass `FIX_AGENT_DEADLINE` (start + deadline − reserve, or empty) to `FIX_CMD`. Capture its exit code with `|| fix_rc=$?`. 124 → `stop_for_time`, `break`. Any other non-zero code → the existing `abort_iteration` path.
    3. After `pr_shows_head`: `time_left` ≤ 0 → `stop_for_time`, `break`. Otherwise run the review with `AGENT_TIMEOUT_SECONDS` set to `review_budget`. Without a deadline, do not set the variable.
    4. After reading the verdict: `review_failed` and `time_left` ≤ 0 → `stop_for_time`. The existing `break` follows.
  - Texts, with `<n>` the pass and `<sha>` the first 7 characters of the pushed SHA:

```text
too little time is left for fix pass <n> and its re-review. The last review of this PR still applies.
the time budget ran out during fix pass <n>, so its unfinished changes were not pushed. The last review of this PR still applies.
fix pass <n> was pushed as <sha>, but no time is left to re-review it. That commit has not been reviewed.
the time budget ran out during the re-review of fix pass <n> (<sha>). There is no verdict on that commit.
```

  - Header: document the three variables, `FIX_AGENT_DEADLINE` in the `FIX_CMD` contract, and exit code 124 of the fix command.

- [ ] **Step 6: Run the tests**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5 && bash tests/run-azdo-review-tests.sh | tail -3 && bash tests/run-self-fix-plan-tests.sh | tail -3 && shellcheck -x -e SC1091 scripts/self-fix-loop.sh tests/mocks/clock/date tests/mocks/self-fix-loop-fix-stub tests/mocks/self-fix-loop-review-stub tests/run-script-tests.sh tests/run-azdo-review-tests.sh`
Expected: all pass, shellcheck prints nothing.

- [ ] **Step 7: Commit**

```bash
git add scripts/self-fix-loop.sh tests
git commit -m "fix(self-fix): end the loop on its own deadline (#1109)"
```

### Task 3: Hold comment wording and documentation

**Files:** `scripts/post-auto-review-block.sh`, `tests/run-script-tests.sh`, `docs/DECISIONS.md`, `docs/CONSUMER-SETUP.md`, `CHANGELOG.md`

**Interfaces:**
- Consumes: the behaviour from Tasks 1 and 2.
- Produces: nothing later tasks use.

- [ ] **Step 1: Write the failing test** after the "self-fix exhausted → distinct wording" case:

```bash
# #1109: fewer passes than the cap is a stop, not an exhausted cap.
LOG="$(mktemp)"
PATH="$MOCKS:$PATH" GH_MOCK_LOG="$LOG" \
REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=100 FOUND=true \
VERDICT=request_changes MODE=human-merge \
SELF_FIX_ITERATIONS=1 SELF_FIX_MAX=2 \
  bash "$POST_BLOCK" >/dev/null
calls="$(cat "$LOG")"; rm -f "$LOG"
assert_contains "$calls" 'self-fix stopped after 1/2 iteration(s) — last verdict: request_changes' \
  "self-fix below its cap → stopped, not exhausted (#1109)"
```

- [ ] **Step 2: Run and see it fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep '✗'`
Expected: only the new assertion fails.

- [ ] **Step 3: Implement in `scripts/post-auto-review-block.sh`.** Say `stopped` instead of `exhausted` when both `SELF_FIX_ITERATIONS` and `SELF_FIX_MAX` are plain numbers and the first is smaller. The rest of the sentence stays the same. Update the header's `SELF_FIX_MAX` entry.

- [ ] **Step 4: Update the docs**

  - `docs/DECISIONS.md`: under ADR-004, after the addendum "The re-review is stamped with the pushed SHA", add `### Addendum — The self-fix loop has its own deadline (2026-12-30)` with a `**Tracking:**` link to #1109. Cover the three defaults and where they come from (the spec's table), why the default lives in the script, that a timed-out fix is dropped, and that Azure DevOps has no deadline. End with `Source:` and the spec path.
  - `docs/CONSUMER-SETUP.md`, flow 3 (line 7), after the `self-fix-max-iterations` mention: the pass ends itself after 28 minutes, a second iteration starts only with at least 16 minutes left, and a time stop is explained in a PR comment.
  - `CHANGELOG.md`, `[Unreleased]` → `### Fixed`:

```markdown
- **self-fix:** the self-fix loop ends itself after 28 minutes instead of being
  killed by the 30-minute step cap. It stops a fix that would leave no time for a
  re-review, starts no pass that cannot finish, limits the re-review to the time
  left, and says on the PR why it stopped. Azure DevOps is unchanged (#1109).
```

- [ ] **Step 5: Run the full suite**

Run: `bash tests/run-all.sh 2>&1 | tail -5 && shellcheck -x -e SC1091 scripts/post-auto-review-block.sh tests/run-script-tests.sh && git diff --name-only origin/main -- .github/workflows`
Expected: `failed: 0`, and nothing from the last two commands.

- [ ] **Step 6: Commit**

```bash
git add scripts/post-auto-review-block.sh tests/run-script-tests.sh docs/DECISIONS.md docs/CONSUMER-SETUP.md CHANGELOG.md
git commit -m "docs(self-fix): document the loop deadline and fix the hold wording (#1109)"
```
