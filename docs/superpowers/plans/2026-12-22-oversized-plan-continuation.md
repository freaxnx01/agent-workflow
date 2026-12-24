# Turn-cap Continuation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A run that hits the turn cap with a pushed PR is graded `ai:partial`, continued once on that PR, and never reported as "retry" when the retry could not be dispatched.

**Architecture:** `retry-dispatch.sh` reports the dispatch outcome instead of the plan. The gate grades a turn-capped run like a timed-out one. On an automatic retry the implement job looks up the open pipeline PR and the prompt tells the agent to continue it. No new workflow input, no change to `retry-policy.sh`.

**Tech Stack:** Bash 5, jq, GitHub Actions YAML, Layer-1 bash tests with the mocks in `tests/mocks/`.

**Spec:** `docs/superpowers/specs/2026-12-19-oversized-plan-continuation-design.md`

## Global Constraints

- **No new `workflow_call` or `workflow_dispatch` input**, and no extra `-f` flag on `gh workflow run`. Existing consumer stubs would refuse it with a 422.
- **Do not edit** `scripts/lib/retry-policy.sh`, `scripts/implement-azdo.sh`, `scripts/onboard-consumer.sh` or `.github/workflows/agent.yml`. The stubs belong to #351.
- **Never write into the PR body from the pipeline** (operator decision B2).
- **Never check out the PR branch in a workflow step.** The agent does it, so its CLI starts from the default branch's settings and hooks.
- A turn-capped run **without** a PR keeps today's report byte for byte (`failed: error_max_turns`, `ai:failed`).
- Without continuation values the prompt stays byte-identical to today's.
- New scripts start with `set -euo pipefail` and `IFS=$'\n\t'`; the final check is `just lint` and `just test`.
- Find workflow edits by **step name**. Open PR #1006 edits the same workflow, so line numbers move.

## Review Focus

- **The retry dispatch is refused** (no trigger, no permission, a 502) → the job output and marker say `stop`. Pinned in Task 1.
- **The turn cap is reported with `is_error: false`** (the Claude CLI's shape) → outcome `failed`, no review job. Pinned in Task 4.
- **A task is half done but its file is on the PR**, so coverage reads `complete` → the run is still continued, and the prompt says the list is a hint. Pinned in Tasks 2 and 3.
- **An issue comment (the implementation contract) says "open the draft PR"** → the continuation instructions override it. Pinned in Task 3.
- **The PR lookup or coverage fails on the retry** → the run starts fresh, or continues without a task list; it never aborts. Pinned in Task 3.

---

### Task 1: Report the retry that happened

**Files:** `scripts/retry-dispatch.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/retry-dispatch.sh`
- Test: `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: `retry_policy <class> <attempt>` from `scripts/lib/retry-policy.sh` (unchanged).
- Produces: the same four output keys (`decision`, `class`, `attempt`, `delay-seconds`), each written exactly once. `decision=retry` now means "dispatched" (or `DRY_RUN=1`).

- [ ] **Step 1: Write the failing test**

In `tests/run-script-tests.sh`, section `retry-dispatch — policy decisions`, insert directly before the `rm -rf "$rd_dir"` that ends the 502 case:

```bash
# #619: `decision` states what happened. A refused dispatch is a stop, or the
# run marker claims a retry nobody will ever see.
assert_contains "$out" 'decision=stop'         "a refused dispatch reports decision=stop"
assert_not_contains "$out" 'decision=retry'    "a refused dispatch never reports decision=retry"
assert_contains "$out" 'delay-seconds=0'       "a refused dispatch reports no delay"
assert_not_contains "$out" 'workflow_dispatch' "a 502 is not blamed on the trigger"

for refusal in \
  "could not create workflow dispatch event: HTTP 422: Workflow does not have 'workflow_dispatch' trigger" \
  'could not create workflow dispatch event: HTTP 422: Unexpected inputs provided: ["attempt"]'; do
  printf 'workflow run\t%s\n' "$refusal" > "$rd_dir/failmap"
  : > "$rd_dir/gh.log"; : > "$rd_dir/output"
  set +e
  out="$(CLASS=task_failure ATTEMPT=1 ISSUE_NUMBER=42 REPO=o/r DRY_RUN=0 \
    DELAY_OVERRIDE_SEC=0 GITHUB_OUTPUT="$rd_dir/output" \
    GH_MOCK_LOG="$rd_dir/gh.log" GH_MOCK_FAIL_MAP="$rd_dir/failmap" \
    PATH="$MOCKS:$PATH" bash "$RETRY" 2>&1)"
  rc=$?
  set -e
  assert_equals "1" "$rc" "422 re-dispatch exits non-zero"
  assert_equals "decision=stop" "$(grep '^decision=' "$rd_dir/output")" "422: one decision in GITHUB_OUTPUT, and it is stop"
  assert_contains "$out" 'needs an "on: workflow_dispatch" trigger' "422 names the missing trigger"
  assert_contains "$out" 'issue-number and attempt' "422 names both inputs"
  assert_contains "$out" 'CONSUMER-SETUP'           "422 points at the fix"
done

# A dispatch that succeeds is the only real run that reports a retry.
: > "$rd_dir/gh.log"
out="$(CLASS=task_failure ATTEMPT=1 ISSUE_NUMBER=42 REPO=o/r DRY_RUN=0 \
  DELAY_OVERRIDE_SEC=0 GH_MOCK_LOG="$rd_dir/gh.log" PATH="$MOCKS:$PATH" bash "$RETRY" 2>&1)"
assert_contains "$out" 'decision=retry' "a dispatched retry reports decision=retry"
assert_contains "$(cat "$rd_dir/gh.log")" '-f attempt=2' "the retry is attempt 2"
```

- [ ] **Step 2: Run it to make sure it fails**

Run: `bash tests/run-script-tests.sh 2>&1 | grep '✗'`
Expected: FAIL lines including `a refused dispatch reports decision=stop` and `422 names the missing trigger`.

- [ ] **Step 3: Implement**

In `scripts/retry-dispatch.sh`:

1. Replace the four top-level `emit …` calls with a function `report_outcome <decision> <delay>` that emits `decision`, `class`, `attempt` and `delay-seconds` in that order.
2. Call it at each exit: `report_outcome stop "$delay"` when the policy says stop (keeps today's value under `DELAY_OVERRIDE_SEC`); `report_outcome retry "$delay"` before the `DRY_RUN` message; `report_outcome retry "$delay"` after a successful `gh workflow run`; `report_outcome stop 0` in its failure branch, before the hints and `exit 1`.
3. After the existing 403 hint add an `elif` on `"$err" == *"'workflow_dispatch' trigger"* || "$err" == *"Unexpected inputs"*` that prints to stderr:

```text
error: re-dispatch was refused. agent.yml needs an "on: workflow_dispatch" trigger
       with the inputs issue-number and attempt, and a job guard that lets a
       dispatch event through -- see "Automatic retries" in docs/CONSUMER-SETUP.md.
       Until it has them, no failed run is retried or continued.
```

Use `$CONSUMER_WORKFLOW` for the file name. Update the header: `decision` is written after the dispatch, and exit code `1` means "retry warranted but the dispatch failed (decision=stop)".

- [ ] **Step 4: Run the tests**

Run: `bash tests/run-script-tests.sh | tail -3 && bash tests/run-pipeline-alarm-tests.sh | tail -3 && bash tests/run-opencode-model-tests.sh | tail -3`
Expected: 0 failed in all three.

- [ ] **Step 5: Commit**

```bash
git add scripts/retry-dispatch.sh tests/run-script-tests.sh
git commit -m "fix(retry): report decision=stop when the re-dispatch fails (#619)"
```

---

### Task 2: Grade a turn-capped run with a PR as partial

**Files:** `scripts/post-run-report.sh`, `tests/run-run-report-golden-tests.sh`, `tests/fixtures/run-report-golden/max-turns-pr.txt`

- Modify: `scripts/post-run-report.sh`
- Create: `tests/fixtures/run-report-golden/max-turns-pr.txt`
- Test: `tests/run-run-report-golden-tests.sh`

**Interfaces:**
- Consumes: the existing env `PR_PRESENT`, `PLAN_COVERAGE`, `MISSING_TASKS`, `RETRY_DECISION`.
- Produces: `STATUS_LABEL=ai:partial` and an outcome starting `stopped at the turn cap (error_max_turns): `.

- [ ] **Step 1: Write the failing test**

In `tests/run-run-report-golden-tests.sh` add `max-turns-pr` to `CASES`, `[max-turns-pr]=result-max-turns.json` to `CASE_RESULT`, and to `CASE_ENV`:

```bash
  [max-turns-pr]='FAILURE_CLASS=task_failure
MODEL=claude-sonnet-5
AGENT=claude
MAX_TURNS=60
PR_PRESENT=true
PLAN_COVERAGE=partial
MISSING_TASKS=10,11
RETRY_DECISION=retry'
```

Create the golden by hand: copy `tests/fixtures/run-report-golden/failed-max-turns.txt` to `max-turns-pr.txt` and change exactly two lines to:

```text
**Outcome:** :warning: stopped at the turn cap (error_max_turns): plan task(s) 10, 11 have no file in the PR; a continuation run was dispatched
LABELS: ai:partial
```

After the `failed-max-turns` marker assertions add:

```bash
json="$(marker_json "$(render_case max-turns-pr ATTEMPT=1 PR_NUMBER=42)")"
assert_jq "$json" '.status == "ai:partial"'       "max-turns-pr — status"
assert_jq "$json" '.decision == "retry"'          "max-turns-pr — decision"
assert_jq "$json" '.subtype == "error_max_turns"' "max-turns-pr — subtype"
assert_jq "$json" '.counts == true and .attempt == 1' "max-turns-pr — still counts as an attempt"

# assert_outcome <expected-outcome-text> <name> [EXTRA=VALUE ...]
assert_outcome() {
  local want="$1" name="$2"; shift 2
  local got
  got="$(render_case max-turns-pr "$@" | sed -n 's/^\*\*Outcome:\*\* //p')"
  if [[ "$got" == "$want" ]]; then pass "$name"; else fail "$name" "got: $got"; fi
}
assert_outcome ':warning: stopped at the turn cap (error_max_turns): every plan task has a file in the PR, but the run did not finish; a continuation run was dispatched' \
  "max-turns-pr — complete coverage is still partial" PLAN_COVERAGE=complete
assert_outcome ':warning: stopped at the turn cap (error_max_turns): work was pushed to the PR; plan coverage unverifiable' \
  "max-turns-pr — unverifiable, no continuation claimed on stop" PLAN_COVERAGE=unverifiable RETRY_DECISION=stop
assert_outcome ':x: failed: error_max_turns' \
  "max-turns without a PR — unchanged" PR_PRESENT=false PLAN_COVERAGE= MISSING_TASKS=
```

- [ ] **Step 2: Run it to make sure it fails**

Run: `bash tests/run-run-report-golden-tests.sh 2>&1 | grep '✗'`
Expected: FAIL on `golden: max-turns-pr` and the new assertions; `max-turns without a PR — unchanged` passes.

- [ ] **Step 3: Implement**

In `scripts/post-run-report.sh`, directly before `elif [[ "$IS_ERROR" == "true" || "$SUBTYPE" == error_* ]]; then`, add an `elif` on `"$SUBTYPE" == "error_max_turns" && "${PR_PRESENT:-}" == "true"`. It sets `:warning:`, `ai:partial` and the text from the same three-way `PLAN_COVERAGE` `case` as the timeout branch, with the exact wording the tests pin. When `RETRY_DECISION` is `retry`, append `; a continuation run was dispatched`. Without a PR the generic branch keeps handling it. Extend the header: the `FAILURE_CLASS` notes get this rung (#619), and `RETRY_DECISION` is no longer "run marker only".

- [ ] **Step 4: Run the tests**

Run: `bash tests/run-run-report-golden-tests.sh | tail -3 && bash tests/run-script-tests.sh | tail -3`
Expected: 0 failed. `git status --short tests/fixtures/run-report-golden` shows only the new file.

- [ ] **Step 5: Commit**

```bash
git add scripts/post-run-report.sh tests/run-run-report-golden-tests.sh tests/fixtures/run-report-golden/max-turns-pr.txt
git commit -m "feat(report): grade a turn-capped run with a PR as partial (#619)"
```

---

### Task 3: Find the PR to continue, and tell the agent to continue it

**Files:** `scripts/find-continuation.sh`, `scripts/build-agent-prompt.sh`, `tests/run-continuation-tests.sh`, `tests/run-build-agent-prompt-tests.sh`

- Create: `scripts/find-continuation.sh`
- Create: `tests/run-continuation-tests.sh`
- Modify: `scripts/build-agent-prompt.sh`
- Test: `tests/run-build-agent-prompt-tests.sh`

**Interfaces:**
- Consumes: `find-pipeline-pr.sh` (writes `found`, `pr-number`, `head-ref` to `$GITHUB_OUTPUT`) and `plan-coverage-step.sh` (writes `missing-tasks`; needs `REPO`, `ISSUE_NUMBER`, `PR_NUMBER`).
- Produces: `scripts/find-continuation.sh`, env `ISSUE_NUMBER`, `REPO` (exit 2 when missing), `ATTEMPT` (default 1), `AUTHOR_ALLOWLIST`; prints and writes `continue-pr`, `continue-branch`, `continue-missing-tasks`; exit 0 otherwise.
- Produces: `build-agent-prompt.sh` reads `CONTINUE_PR`, `CONTINUE_BRANCH`, `CONTINUE_MISSING_TASKS`.

- [ ] **Step 1: Write the failing lookup test**

Create `tests/run-continuation-tests.sh` (mode 755). Take the prelude, `section`/`pass`/`fail`/`assert_eq`/`field` helpers and the closing summary from `tests/run-token-expiry-tests.sh`, then:

```bash
SCRIPT="$ROOT/scripts/find-continuation.sh"
export PATH="$ROOT/tests/mocks:$PATH" GH_MOCK_LOG="$T/gh.log" FIND_PR_RETRY_MAX=1
: > "$GH_MOCK_LOG"

prs() {  # <head-ref> — one pipeline draft PR #17 that closes issue 42 in o/r
  jq -nc --arg ref "$1" '[{number:17, isDraft:true, headRefOid:"deadbeef", headRefName:$ref,
    author:{login:"github-actions[bot]"},
    closingIssuesReferences:[{number:42, repository:{name:"r", owner:{login:"o"}}}]}]'
}
cat > "$T/body.md" <<'MD'
## Implementation Plan

### Task 1: a

**Files:** `a.sh`

### Task 2: b

**Files:** `b.sh`
MD
printf 'a.sh\n' > "$T/changed.txt"
printf 'issue view\t%s\npulls/17/files\t%s\n' "$T/body.md" "$T/changed.txt" > "$T/map.tsv"
export GH_MOCK_STDOUT_MAP="$T/map.tsv"

find_it() { env ISSUE_NUMBER=42 REPO=o/r "$@" bash "$SCRIPT" 2>/dev/null; }

section "a retry with an open pipeline PR continues it"
out="$(find_it ATTEMPT=2 PIPELINE_PRS_JSON="$(prs feat/42-thing)")"
assert_eq "continue-pr"            "17"            "$(field "$out" continue-pr)"
assert_eq "continue-branch"        "feat/42-thing" "$(field "$out" continue-branch)"
assert_eq "continue-missing-tasks" "2"             "$(field "$out" continue-missing-tasks)"

section "GITHUB_OUTPUT carries only this script's keys"
find_it ATTEMPT=2 GITHUB_OUTPUT="$T/out" PIPELINE_PRS_JSON="$(prs feat/42-thing)" >/dev/null
assert_eq "three keys, nothing from the inner scripts" \
  "continue-branch,continue-missing-tasks,continue-pr" "$(cut -d= -f1 "$T/out" | sort | paste -sd,)"

section "everything else starts fresh"
assert_fresh() {  # <name> <env...>
  local name="$1" rc=0 out; shift
  out="$(find_it "$@")" || rc=$?
  assert_eq "$name — exit 0" "0" "$rc"
  assert_eq "$name — no PR" "" "$(field "$out" continue-pr)"
  assert_eq "$name — no branch" "" "$(field "$out" continue-branch)"
}
assert_fresh "attempt 1"            ATTEMPT=1 PIPELINE_PRS_JSON="$(prs feat/42-thing)"
assert_fresh "attempt unset"        PIPELINE_PRS_JSON="$(prs feat/42-thing)"
assert_fresh "non-numeric attempt"  ATTEMPT=x PIPELINE_PRS_JSON="$(prs feat/42-thing)"
assert_fresh "no PR"                ATTEMPT=2 PIPELINE_PRS_JSON='[]'
assert_fresh "unparseable PR list"  ATTEMPT=2 PIPELINE_PRS_JSON='not json'
# shellcheck disable=SC2016  # a literal, hostile branch name
assert_fresh "unsafe branch name"   ATTEMPT=2 PIPELINE_PRS_JSON="$(prs 'x$(id)')"
assert_fresh "option-like branch"   ATTEMPT=2 PIPELINE_PRS_JSON="$(prs '--upload-pack=x')"

section "a failed coverage read still continues"
printf 'pulls/17/files\n' > "$T/fail.map"
out="$(find_it ATTEMPT=2 GH_MOCK_FAIL_MAP="$T/fail.map" PIPELINE_PRS_JSON="$(prs feat/42-thing)")"
assert_eq "PR kept"        "17" "$(field "$out" continue-pr)"
assert_eq "no task list"   ""   "$(field "$out" continue-missing-tasks)"

section "usage"
rc=0; env -u ISSUE_NUMBER REPO=o/r bash "$SCRIPT" >/dev/null 2>&1 || rc=$?
assert_eq "missing ISSUE_NUMBER exits 2" "2" "$rc"
```

- [ ] **Step 2: Write the failing prompt test**

In `tests/run-build-agent-prompt-tests.sh`, before the final summary `printf`:

```bash
section "continuation of an open pipeline PR (#619)"

continue_prompt() {  # <env...>
  env ISSUE_JSON="$(cat "$tmp/issue.json")" ISSUE_NUMBER=42 REPO=o/r \
    PROMPT_FILE="$tmp/continue.md" "$@" bash "$SCRIPT" >/dev/null 2>&1
  cat "$tmp/continue.md"
}
fresh="$(continue_prompt)"
cont="$(continue_prompt CONTINUE_PR=17 CONTINUE_BRANCH=feat/42-thing CONTINUE_MISSING_TASKS=10,11)"

assert_contains "$cont" 'Continue pull request #17'            "names the PR"
assert_contains "$cont" 'git fetch origin feat/42-thing'       "fetches the head branch"
assert_contains "$cont" 'git checkout -B feat/42-thing FETCH_HEAD' "checks it out without writing git config"
assert_contains "$cont" 'git push origin HEAD:feat/42-thing'   "pushes to the same branch"
assert_contains "$cont" 'gh pr diff 17'                        "looks at what is already done"
assert_contains "$cont" 'no file in the PR yet: 10, 11'        "lists the missing tasks"
assert_contains "$cont" 'only a hint'                          "says the list is not the truth"
assert_contains "$cont" 'Do NOT open another pull request'     "forbids a second PR"
assert_contains "$cont" 'overrides any issue comment'          "outranks the contract comment"
assert_contains "$cont" 'PIPELINE-TOKEN-EXPIRED'               "keeps the token-expiry rule"
assert_not_contains "$cont" 'on a new branch and open a DRAFT' "drops the fresh-start instruction"
assert_contains "$fresh" 'on a new branch and open a DRAFT'    "a normal run still starts fresh"

no_list="$(continue_prompt CONTINUE_PR=17 CONTINUE_BRANCH=feat/42-thing)"
assert_contains "$no_list" 'Continue pull request #17'     "continues without a task list"
assert_not_contains "$no_list" 'no file in the PR yet'     "no empty task list is printed"

assert_equals "$(continue_prompt CONTINUE_PR= CONTINUE_BRANCH= CONTINUE_MISSING_TASKS=)" "$fresh" "empty values → byte-identical prompt"
assert_equals "$(continue_prompt CONTINUE_PR=17)" "$fresh" "a PR without a branch → fresh start"
assert_equals "$(continue_prompt PROMPT_FORGE=azdo CONTINUE_PR=17 CONTINUE_BRANCH=x)" \
  "$(continue_prompt PROMPT_FORGE=azdo)" "azdo ignores the continuation"
```

- [ ] **Step 3: Run both to make sure they fail**

Run: `bash tests/run-continuation-tests.sh; bash tests/run-build-agent-prompt-tests.sh 2>&1 | grep '✗'`
Expected: the first fails because the script does not exist; the second fails on the continuation lines.

- [ ] **Step 4: Implement `scripts/find-continuation.sh`**

- Start fresh (print the reason on stderr, emit the three keys empty, exit 0) unless `ATTEMPT` matches `^[0-9]+$` and is greater than 1.
- Call each inner script with `GITHUB_OUTPUT` pointed at a file in a `mktemp -d` directory (removed by an `EXIT` trap) and read the keys from there. Unset `PR_NUMBER` for `find-pipeline-pr.sh`: it would switch that script to PR mode.
- A non-zero exit of the lookup, `found` other than `true`, or a branch not matching `^[A-Za-z0-9][A-Za-z0-9._/-]*$` is a fresh start.
- A failed coverage call leaves `continue-missing-tasks` empty and still continues.
- Header comment: purpose, env, outputs, exit codes, and why the retry class is not checked (spec A3).

- [ ] **Step 5: Implement the prompt branch**

In `scripts/build-agent-prompt.sh`, in the GitHub `else` branch, wrap the "Implement the change on a new branch …" and "Push with …" blocks in a condition. When `CONTINUE_PR` and `CONTINUE_BRANCH` are both non-empty, call a new function `print_continuation_instructions` instead. The token-expiry block below stays shared. The function prints exactly:

```text
Continue pull request #<PR>. An earlier run of this issue ended before the
plan was finished, and its work is on that PR's branch. This overrides any issue comment
that asks for a new branch or a new draft PR.

1. Switch to the branch:
   `git fetch origin <branch>` then
   `git checkout -B <branch> FETCH_HEAD`
2. Compare the PR with the plan: `gh pr view <PR> --json commits,body` and
   `gh pr diff <PR>`.
   Plan tasks with no file in the PR yet: <10, 11>.
   That list is only a hint: a task can have a file in the PR and still be
   unfinished, so check every task before you skip it.
3. Do only the remaining work. Do not redo or rewrite finished tasks.
4. Commit and push after every task with
   `git push origin HEAD:<branch>`.

Do NOT open another pull request, and keep #<PR> a draft. Its body must keep
"Closes #<issue>" on its own line. git config may be read-only in this
sandbox, so do not use `git push -u`, `git branch --set-upstream-to`,
`git remote add` or `git config`.
```

Print the three hint lines of step 2 only when `CONTINUE_MISSING_TASKS` is non-empty, with `,` rendered as `, `. When it is empty print `   Check every task before you skip it.` instead. Document the three variables in the header.

- [ ] **Step 6: Run the tests**

Run: `bash tests/run-continuation-tests.sh | tail -3 && bash tests/run-build-agent-prompt-tests.sh | tail -3`
Expected: 0 failed in both.

- [ ] **Step 7: Commit**

```bash
git add scripts/find-continuation.sh scripts/build-agent-prompt.sh tests/run-continuation-tests.sh tests/run-build-agent-prompt-tests.sh
git commit -m "feat(prompt): continue an open pipeline PR on a retry (#619)"
```

---

### Task 4: Wire it into the implement workflow

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-continuation-tests.sh`

- Modify: `.github/workflows/agent-implement.yml`
- Test: `tests/run-continuation-tests.sh`

**Interfaces:**
- Consumes: `find-continuation.sh` outputs and the `CONTINUE_*` variables (Task 3); `RETRY_DECISION` in the report (Task 2).
- Produces: step output `steps.outputs.outputs.max-turns-hit` (`true`/`false`) in `implement_gate`. No new job or workflow output.

- [ ] **Step 1: Write the failing test**

In `tests/run-continuation-tests.sh`, before the summary:

```bash
section "workflow wiring"

WF="$ROOT/.github/workflows/agent-implement.yml"
wiring="$(python3 - "$WF" <<'PY'
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
def steps(job): return jobs[job]["steps"]
def at(job, name): return next((i for i, s in enumerate(steps(job)) if s.get("name") == name), None)
def check(name, ok): print(("ok" if ok else "bad") + "\t" + name)

look, fetch = at("implement", "Find a PR to continue"), at("implement", "Fetch issue context")
check("the lookup runs before the prompt is built", look is not None and look < fetch)
s = steps("implement")[look] if look is not None else {}
check("the lookup can never fail the run", s.get("continue-on-error") is True)
check("the lookup only runs on a retry", "inputs.attempt > 1" in str(s.get("if")) and "!inputs.stub-claude" in str(s.get("if")))
check("the lookup accepts App-authored PRs", (s.get("env") or {}).get("AUTHOR_ALLOWLIST") == "${{ inputs.pipeline-author-allowlist }}")
env = steps("implement")[fetch].get("env") or {}
for var, key in (("CONTINUE_PR", "continue-pr"), ("CONTINUE_BRANCH", "continue-branch"), ("CONTINUE_MISSING_TASKS", "continue-missing-tasks")):
    check(f"the prompt receives {var}", env.get(var) == "${{ steps.continuation.outputs." + key + " }}")

g = "implement_gate"
retry, report = at(g, "Plan retry"), at(g, "Post run report")
check("Plan retry is the last step before the report", retry is not None and retry + 1 == report)
check("the PR lookup and coverage run before Plan retry",
      at(g, "Find pipeline-opened PR") < retry and at(g, "Check plan coverage") < retry)
check("the PR lookup runs on a turn cap",
      "steps.outputs.outputs.max-turns-hit == 'true'" in str(steps(g)[at(g, "Find pipeline-opened PR")]["if"]))
PY
)"
while IFS=$'\t' read -r verdict name; do
  if [[ "$verdict" == ok ]]; then pass "$name"; else fail "$name"; fi
done <<< "$wiring"

section "the gate reads a turn cap as a failed run"

python3 - "$WF" > "$T/extract.sh" <<'PY'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["implement_gate"]["steps"]
print(next(s for s in steps if s.get("id") == "outputs")["run"])
PY
gate_outputs() {  # <fixture>
  : > "$T/gate.out"
  RESULT_FILE="$ROOT/tests/fixtures/$1" GITHUB_OUTPUT="$T/gate.out" bash "$T/extract.sh"
  cat "$T/gate.out"
}
for fixture in result-max-turns.json result-max-turns-unflagged.json; do
  out="$(gate_outputs "$fixture")"
  assert_eq "$fixture — outcome"       "failed" "$(field "$out" outcome)"
  assert_eq "$fixture — max-turns-hit" "true"   "$(field "$out" max-turns-hit)"
done
out="$(gate_outputs result-success-cheap.json)"
assert_eq "success — outcome"       "success" "$(field "$out" outcome)"
assert_eq "success — max-turns-hit" "false"   "$(field "$out" max-turns-hit)"
```

- [ ] **Step 2: Run it to make sure it fails**

Run: `bash tests/run-continuation-tests.sh 2>&1 | grep '✗'`
Expected: FAIL on the lookup, `CONTINUE_*`, step order, `max-turns-hit`, and on `result-max-turns-unflagged.json — outcome`.

- [ ] **Step 3: Edit the `implement` job**

Directly before the step `Fetch issue context`, add:

```yaml
      - name: Find a PR to continue
        # #619: an automatic retry continues the PR the earlier run left behind
        # instead of redoing its work. Only names the branch: the agent checks it
        # out itself, so its CLI starts from the default branch's settings.
        id: continuation
        if: ${{ !inputs.stub-claude && inputs.attempt > 1 }}
        continue-on-error: true
        env:
          GH_TOKEN: ${{ steps.app_token.outputs.token || github.token }}
          REPO: ${{ github.repository }}
          ISSUE_NUMBER: ${{ inputs.issue-number }}
          ATTEMPT: ${{ inputs.attempt }}
          AUTHOR_ALLOWLIST: ${{ inputs.pipeline-author-allowlist }}
        run: bash .claude-pipeline/scripts/find-continuation.sh
```

Add to the `env:` of `Fetch issue context`:

```yaml
          CONTINUE_PR: ${{ steps.continuation.outputs.continue-pr }}
          CONTINUE_BRANCH: ${{ steps.continuation.outputs.continue-branch }}
          CONTINUE_MISSING_TASKS: ${{ steps.continuation.outputs.continue-missing-tasks }}
```

- [ ] **Step 4: Edit the `implement_gate` job**

1. In `Extract job outputs from result.json`, replace the `outcome=` line and add one below it:

```yaml
            "outcome="   + (if (.is_error or ((.subtype // "") | startswith("error_"))) then "failed" else "success" end),
            "max-turns-hit=" + (if .subtype == "error_max_turns" then "true" else "false" end),
```

   Say why in a step comment: the Claude CLI reports the turn cap with `is_error: false`, and the classifier and the report already treat `error_*` as authoritative.
2. In `Find pipeline-opened PR`, add `|| steps.outputs.outputs.max-turns-hit == 'true'` inside the parentheses of its `if:`, and a `#619` line to its comment.
3. Move the whole `Plan retry` step, unchanged, to directly before `Post run report`. Comment: the dispatched run cancels this one through the shared concurrency group, so the PR lookup must be finished first.

- [ ] **Step 5: Run the tests and linters**

Run: `bash tests/run-continuation-tests.sh | tail -3 && bash tests/run-agent-isolation-tests.sh | tail -3 && bash tests/run-plan-coverage-tests.sh | tail -3 && just lint`
Expected: 0 failed, and lint (actionlint included) is clean.

- [ ] **Step 6: Commit**

```bash
git add .github/workflows/agent-implement.yml tests/run-continuation-tests.sh
git commit -m "feat(pipeline): continue a turn-capped run on its PR (#619)"
```

---

### Task 5: Document it

**Files:** `docs/DECISIONS.md`, `docs/DESIGN.md`, `docs/CONSUMER-SETUP.md`, `CHANGELOG.md`

- Modify: `docs/DECISIONS.md`
- Modify: `docs/DESIGN.md`
- Modify: `docs/CONSUMER-SETUP.md`
- Modify: `CHANGELOG.md`

**Interfaces:**
- Consumes: the behaviour of Tasks 1–4. The hint in `retry-dispatch.sh` points at a section titled "Automatic retries".
- Produces: nothing for other tasks.

- [ ] **Step 1: `docs/DECISIONS.md`**

- Append an ADR with the next free number (027 on 2026-12-22; check first), "An automatic retry continues the open pipeline PR", in ADR-026's layout. Record the decision, the three rejected alternatives from the spec's Approaches and A3, the bound (one retry for `task_failure`), and the consequences from the spec. Name the operator decisions B1 and B2.
- In ADR-021, replace the consequence starting `decision: "retry"` means the *policy* chose to retry with: since #619 `decision` is written after the re-dispatch call, so `retry` means a run was dispatched and a refused dispatch reads `stop`.

- [ ] **Step 2: `docs/DESIGN.md`**

- In "Retry / rate-limit handling", replace the "Task failure" bullet: one retry; with an open pipeline draft PR it continues on that branch, otherwise it starts fresh; a turn-capped run with a PR is `ai:partial`.
- In the stamped-labels line, extend the `ai:partial` note: plan tasks missing from the PR (#457), or a run cut short after pushing a PR.

- [ ] **Step 3: `docs/CONSUMER-SETUP.md`**

Add `### Automatic retries` directly before `### Isolation inputs (#592)`. Say that retries and continuations re-dispatch `agent.yml`, that a label-only stub refuses this with HTTP 422 and the report then says `stop`, and that `onboard-consumer.sh` does not generate this yet (#351). Give the stub changes:

```yaml
on:
  issues:
    types: [labeled]
  workflow_dispatch:
    inputs:
      issue-number:
        description: Issue number to implement.
        required: true
      attempt:
        description: 1-based retry attempt counter.
        required: false
        default: '1'

jobs:
  claude:
    if: github.event_name == 'workflow_dispatch' || github.event.label.name == 'ai-implement'
    with:
      # Dispatch inputs are always strings; the reusable workflow wants numbers.
      issue-number: ${{ fromJSON(inputs.issue-number || github.event.issue.number) }}
      attempt: ${{ fromJSON(inputs.attempt || '1') }}
```

- [ ] **Step 4: `CHANGELOG.md`**

Under a `## [Unreleased]` section above the newest release (create it if absent; leave the old stranded one near the v2.0.0 history alone):

- `Added`: a retry continues the open pipeline PR instead of starting over; a turn-capped run with a PR is `ai:partial` and names the missing tasks (#619).
- `Fixed`: a retry whose dispatch is refused reports `stop` and names the missing `workflow_dispatch` trigger; a turn cap the CLI reports without an error flag no longer counts as `outcome=success`, so no review starts on the unfinished PR (#619).

- [ ] **Step 5: Verify everything**

Run: `just lint && just test`
Expected: lint clean, `failed: 0`.

- [ ] **Step 6: Commit**

```bash
git add docs/DECISIONS.md docs/DESIGN.md docs/CONSUMER-SETUP.md CHANGELOG.md
git commit -m "docs(pipeline): record turn-cap continuation and retry setup (#619)"
```
