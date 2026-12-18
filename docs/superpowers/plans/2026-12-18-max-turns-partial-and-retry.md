**error_max_turns: partial grade, PR-aware retry, retry turn bump — Implementation Plan**

**Goal:** A max-turns run whose work reached a PR is graded `ai:partial`, is not
cold-retried, and a retry that does happen gets one turn tier more (#250).

**Architecture:** Three script changes, each copying an existing precedent:
the `error_agent_timeout` report branch (#567), the `agent_timeout` stop
rationale in `lib/retry-policy.sh`, and the `ATTEMPT` input that
`classify-agent.sh` / `classify-task.sh` already read. Two one-line `env:`
additions in `agent-implement.yml` wire them up.

**Spec:** `docs/superpowers/specs/2026-12-18-max-turns-partial-and-retry-design.md`

### Global constraints

- Bash prelude, quoting and `[[ ]]` per `CLAUDE.md`; no new external CLI calls
  without a mock (`find-pipeline-pr.sh` already has the `PIPELINE_PRS_JSON` seam).
- TDD: add the failing assertions first, watch them fail, then implement.
- Never edit an existing assertion to make it pass. The two existing
  max-turns report assertions (`tests/run-script-tests.sh:137-144`) render
  with no `PR_PRESENT`, so they must keep passing unchanged.
- `ATTEMPT` unset or `1` must give byte-identical output to today.
- After each task: `bash tests/run-script-tests.sh`. At the end also
  `bash tests/run-implement-azdo-tests.sh` and `just lint`.

---

### Task 1 — Report: max-turns with a PR is `ai:partial`

**Files:** `scripts/post-run-report.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/post-run-report.sh`
- Modify: `tests/run-script-tests.sh`

**Step 1: Write the failing test.** Append to the `agent wall-clock timeout (#567)`
section of `tests/run-script-tests.sh` (after its last assertion):

```bash
section "max-turns with a PR is partial (#250)"

out="$(RESULT_FILE="$FIXTURES/result-max-turns-unflagged.json" ISSUE_NUMBER=42 \
        WORKFLOW_RUN_URL=https://example.test/run/1 RENDER_ONLY=1 MAX_TURNS=200 \
        PR_PRESENT=true SALVAGED=true PLAN_COVERAGE=partial MISSING_TASKS=3,4 \
        bash "$ROOT/scripts/post-run-report.sh")"
assert_contains "$out" ':warning: ran out of turns at the 200-turn cap: plan task(s) 3, 4 have no file in the PR' \
  "max-turns with a partial PR names the cap and the missing tasks"
assert_contains "$out" 'LABELS: ai:partial' "max-turns with a PR labels ai:partial"
assert_not_contains "$out" 'ai:failed' "max-turns with a PR is not ai:failed"

out="$(RESULT_FILE="$FIXTURES/result-max-turns-unflagged.json" ISSUE_NUMBER=42 \
        WORKFLOW_RUN_URL=https://example.test/run/1 RENDER_ONLY=1 MAX_TURNS=200 \
        PR_PRESENT=true PLAN_COVERAGE=complete \
        bash "$ROOT/scripts/post-run-report.sh")"
assert_contains "$out" 'ran out of turns at the 200-turn cap: every plan task has a file in the PR, but the run did not finish' \
  "max-turns with full coverage still says the run did not finish"
assert_contains "$out" 'LABELS: ai:partial' "max-turns with full coverage is ai:partial"

out="$(RESULT_FILE="$FIXTURES/result-max-turns.json" ISSUE_NUMBER=42 \
        WORKFLOW_RUN_URL=https://example.test/run/1 RENDER_ONLY=1 \
        PR_PRESENT=true \
        bash "$ROOT/scripts/post-run-report.sh")"
assert_contains "$out" 'ran out of turns: work was pushed to the PR; plan coverage unverifiable' \
  "max-turns with a PR and no cap known omits the cap"
assert_contains "$out" 'LABELS: ai:partial' "max-turns flagged is_error:true with a PR is ai:partial"

out="$(RESULT_FILE="$FIXTURES/result-max-turns-unflagged.json" ISSUE_NUMBER=42 \
        WORKFLOW_RUN_URL=https://example.test/run/1 RENDER_ONLY=1 \
        PR_PRESENT=false \
        bash "$ROOT/scripts/post-run-report.sh")"
assert_contains "$out" 'failed: error_max_turns' "max-turns without a PR is still a failure"
assert_contains "$out" 'LABELS: ai:failed'       "max-turns without a PR is still ai:failed"
```

**Step 2:** Run `bash tests/run-script-tests.sh` — the new partial assertions fail.

**Step 3: Implement.** In `scripts/post-run-report.sh`, insert a branch
immediately before `elif [[ "$IS_ERROR" == "true" || "$SUBTYPE" == error_* ]]; then`:

```bash
elif [[ "$SUBTYPE" == "error_max_turns" && "${PR_PRESENT:-}" == "true" ]]; then
  # #250: the turn budget ran out, but the work reached a PR — salvaged by
  # verify-or-recover-pr.sh or pushed by the agent. Graded like a timeout
  # with a PR (#567): partial, not failed. No PR falls through to ai:failed.
  cap_text='ran out of turns'
  [[ -n "$MAX_TURNS" ]] && cap_text="ran out of turns at the ${MAX_TURNS}-turn cap"
  STATUS_EMOJI=':warning:'
  STATUS_LABEL='ai:partial'
  case "$PLAN_COVERAGE" in
    partial)  STATUS_TEXT="${cap_text}: plan task(s) ${MISSING_TASKS//,/, } have no file in the PR" ;;
    complete) STATUS_TEXT="${cap_text}: every plan task has a file in the PR, but the run did not finish" ;;
    *)        STATUS_TEXT="${cap_text}: work was pushed to the PR; plan coverage unverifiable" ;;
  esac
```

Add one line to the header comment's label list explaining that a max-turns
run with a PR is `ai:partial`.

**Step 4:** Run `bash tests/run-script-tests.sh` — all green, including
`:137-144`.

**Step 5:** Commit `feat(report): grade a max-turns run with a PR as ai:partial (#250)`.

---

### Task 2 — Retry: max-turns with a pipeline PR is not retried

**Files:** `scripts/retry-dispatch.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/retry-dispatch.sh`
- Modify: `tests/run-script-tests.sh`

**Step 1: Write the failing test.** Append to the
`retry-dispatch — policy decisions` section, after the `agent_timeout`
assertions:

```bash
# #250: a task_failure whose work already reached a pipeline PR is not
# retried — a cold retry would start from the issue and open a second PR.
rd_pr='[{"number":17,"isDraft":true,"headRefOid":"deadbeef","headRefName":"salvage/issue-42","author":{"login":"github-actions[bot]"},"closingIssuesReferences":[{"number":42,"repository":{"name":"r","owner":{"login":"o"}}}]}]'
out="$(CLASS=task_failure ATTEMPT=1 ISSUE_NUMBER=42 REPO=o/r DRY_RUN=1 \
        PIPELINE_PRS_JSON="$rd_pr" bash "$RETRY" 2>&1)"
assert_contains "$out" 'decision=stop'      "task_failure with a pipeline PR → stop (#250)"
assert_contains "$out" 'reason=pr-present'  "  → reason names the PR"
assert_contains "$out" 'delay-seconds=0'    "  → no delay"

out="$(CLASS=task_failure ATTEMPT=1 ISSUE_NUMBER=42 REPO=o/r DRY_RUN=1 \
        PIPELINE_PRS_JSON='[]' bash "$RETRY" 2>&1)"
assert_contains "$out" 'decision=retry'     "task_failure without a PR → still retry"
assert_not_contains "$out" 'pr-present'     "  → no pr-present reason"

# Only task_failure looks the PR up: a transient retry with a PR still retries.
out="$(CLASS=transient ATTEMPT=1 ISSUE_NUMBER=42 REPO=o/r DRY_RUN=1 \
        PIPELINE_PRS_JSON="$rd_pr" bash "$RETRY" 2>&1)"
assert_contains "$out" 'decision=retry'     "transient with a PR → retry (no lookup)"
```

**Step 2:** Run the suite — the `pr-present` assertions fail.

**Step 3: Implement.** In `scripts/retry-dispatch.sh`:

- Document in the header: optional `AUTHOR_ALLOWLIST` and `PIPELINE_PRS_JSON`
  (passed through to `find-pipeline-pr.sh`), and the new output
  `reason=pr-present` (emitted only when a task_failure retry is suppressed).
- After `delay=...` is read from the policy and before the `emit` calls, add:

```bash
# pipeline_pr_exists — a pipeline PR for the issue already holds the run's
# work (#250). Any lookup failure reads as "no PR", keeping the pre-#250 retry.
pipeline_pr_exists() {
  local out
  out="$(ISSUE_NUMBER="$ISSUE_NUMBER" REPO="$REPO" GITHUB_OUTPUT='' \
    AUTHOR_ALLOWLIST="${AUTHOR_ALLOWLIST:-github-actions[bot]}" \
    PIPELINE_PRS_JSON="${PIPELINE_PRS_JSON:-}" \
    bash "$(dirname "${BASH_SOURCE[0]}")/find-pipeline-pr.sh" 2>/dev/null)" || return 1
  [[ "$out" == *"found=true"* ]]
}

reason=''
if [[ "$decision" == "retry" && "$CLASS" == "task_failure" ]] && pipeline_pr_exists; then
  # Same reasoning as agent_timeout's stop (lib/retry-policy.sh, #567): the
  # work is on the PR, and a cold retry would redo it from the issue.
  decision=stop
  delay=0
  reason=pr-present
fi
```

- After the existing four `emit` lines: `[[ -z "$reason" ]] || emit reason "$reason"`.

Check `find-pipeline-pr.sh`'s retry loop does not sleep on an empty
`PIPELINE_PRS_JSON='[]'` in tests; if it does, pass `FIND_PR_RETRY_MAX=1`
through from `pipeline_pr_exists`.

**Step 4:** Run the suite — green.

**Step 5:** Commit `feat(retry): do not cold-retry a max-turns run whose work is on a PR (#250)`.

---

### Task 3 — Turns: a retry gets one tier more

**Files:** `scripts/classify-turns.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/classify-turns.sh`
- Modify: `tests/run-script-tests.sh`

**Step 1: Write the failing test.** Append to the
`classify-turns — explicit override labels + task-count heuristic` section:

```bash
# #250: a retry gets one tier more than the heuristic would give attempt 1.
turns_retry() {
  ATTEMPT="$1" ISSUE_LABELS="${3:-ai-implement}" ISSUE_NUMBER=1 REPO=o/r \
    ISSUE_BODY="$(plan_body '##' "$2")" bash "$CLASSIFY_TURNS" 2>/dev/null
}
assert_contains "$(turns_retry 2 1)" 'chosen: 80'  "retry: 1 task 50 → 80"
assert_contains "$(turns_retry 2 2)" 'chosen: 120' "retry: 2 tasks 80 → 120"
assert_contains "$(turns_retry 2 4)" 'chosen: 160' "retry: 4 tasks 120 → 160"
assert_contains "$(turns_retry 2 6)" 'chosen: 160' "retry: 6 tasks 160 stays 160"
assert_contains "$(turns_retry 2 2)" '+1 tier on retry (attempt 2)' "retry: reason says so"
assert_contains "$(turns_retry 1 2)" 'chosen: 80'  "attempt 1: unchanged"
assert_not_contains "$(turns_retry 1 2)" 'retry' "attempt 1: reason unchanged"
assert_contains "$(turns_retry 2 2 'turns:50')" 'chosen: 50 (label turns:50)' \
  "retry: an explicit turns label is not bumped"
out="$(ATTEMPT=2 ISSUE_LABELS='ai-implement' ISSUE_NUMBER=1 REPO=o/r \
        ISSUE_BODY='no plan here' bash "$CLASSIFY_TURNS" 2>/dev/null)"
assert_contains "$out" 'chosen: 160' "retry: unplanned 120 → 160"
out="$(ATTEMPT=2 DEFAULT_MAX_TURNS=30 ISSUE_LABELS='ai-implement' ISSUE_NUMBER=1 REPO=o/r \
        ISSUE_BODY="$(plan_body '##' 1)" bash "$CLASSIFY_TURNS" 2>/dev/null)"
assert_contains "$out" 'chosen: 50' "retry: off-ladder default 30 → next ladder value 50"
```

**Step 2:** Run the suite — the retry assertions fail.

**Step 3: Implement.** In `scripts/classify-turns.sh`:

- Header: document optional `ATTEMPT` (1-based, default 1) and the bump rule.
- After the existing `ATTEMPT`-free setup, add `ATTEMPT="${ATTEMPT:-1}"`; a
  non-numeric value is treated as 1 (`[[ "$ATTEMPT" =~ ^[0-9]+$ ]] || ATTEMPT=1`).
- Record whether the label stage chose (`from_label=1` inside the `case`
  arms, or test `reason == label*`).
- Before the final `printf 'chosen: ...'`, add a helper and call it:

```bash
# next_tier <turns> — the next value on the 50/80/120/160 ladder above <turns>,
# capped at 160.
next_tier() {
  local tier
  for tier in 50 80 120 160; do
    (( tier > $1 )) && { printf '%s' "$tier"; return; }
  done
  printf '160'
}

# #250: a retry with an identical budget reproduces an identical max-turns
# failure. Labels are an operator's explicit choice and are not bumped.
if (( ATTEMPT > 1 )) && [[ "$reason" != label* ]]; then
  chosen="$(next_tier "$chosen")"
  reason="${reason}, +1 tier on retry (attempt ${ATTEMPT})"
fi
```

**Step 4:** Run `bash tests/run-script-tests.sh` and
`bash tests/run-implement-azdo-tests.sh` (the AzDO driver exports `ATTEMPT`
before calling `classify-turns.sh`, `scripts/implement-azdo.sh:351-366`). If an
AzDO test pins a retry attempt's budget, it computes the expected value by
calling `classify-turns.sh` itself (`tests/run-implement-azdo-tests.sh:1031-1040`)
— pass the same `ATTEMPT` there rather than changing the expectation by hand.

**Step 5:** Commit `feat(turns): give a retry one turn tier more (#250)`.

---

### Task 4 — Wire `ATTEMPT` and `AUTHOR_ALLOWLIST` in the workflow

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-script-tests.sh`

- Modify: `.github/workflows/agent-implement.yml`
- Modify: `tests/run-script-tests.sh`

**Step 1: Write the failing test.** Add near the other workflow-text
assertions (the `out751` block):

```bash
# #250: the retry turn bump and the PR-aware retry need their inputs.
wf250="$(cat "$ROOT/.github/workflows/agent-implement.yml")"
# shellcheck disable=SC2016  # literal GitHub Actions expression, not shell
assert_contains "$(awk '/- name: Triage turns/,/run: bash/' <<<"$wf250")" \
  'ATTEMPT: ${{ steps.attempt_cap.outputs.attempt || 1 }}' \
  "Triage turns receives ATTEMPT (#250)"
# shellcheck disable=SC2016
assert_contains "$(awk '/- name: Plan retry/,/run: bash/' <<<"$wf250")" \
  'AUTHOR_ALLOWLIST: ${{ inputs.pipeline-author-allowlist }}' \
  "Plan retry receives AUTHOR_ALLOWLIST (#250)"
```

**Step 2:** Run the suite — both fail.

**Step 3: Implement.** In `.github/workflows/agent-implement.yml`:

- Step `Triage turns` (`id: triage_turns`), `env:` — add after
  `DEFAULT_MAX_TURNS`:

  ```yaml
          # #250: a retry gets one turn tier more. Same counter as Triage model.
          ATTEMPT: ${{ steps.attempt_cap.outputs.attempt || 1 }}
  ```

- Step `Plan retry` (`id: retry`), `env:` — add after `GH_TOKEN`:

  ```yaml
          # #250: retry-dispatch.sh stops a task_failure retry when a pipeline PR
          # already holds the work; an App-authored PR must count as one.
          AUTHOR_ALLOWLIST: ${{ inputs.pipeline-author-allowlist }}
  ```

**Step 4:** Run `just lint` (actionlint + shellcheck) and the suite — green.

**Step 5:** Commit `ci(implement): pass ATTEMPT to turn triage and the allowlist to retry (#250)`.

---

### Task 5 — Changelog and full verification

**Files:** `CHANGELOG.md`

- Modify: `CHANGELOG.md`

**Step 1:** Under `[Unreleased]`, add a `Changed` entry: a max-turns run whose
work reached a PR is now `ai:partial` (was `ai:failed`), is not cold-retried,
and a retry that does run gets one turn tier more; an explicit `turns:<N>`
label is never bumped. Reference #250.

**Step 2:** Run `just lint`, `bash tests/run-script-tests.sh`,
`bash tests/run-implement-azdo-tests.sh` — all green.

**Step 3:** Commit `docs(changelog): note max-turns partial grade and retry bump (#250)`.
