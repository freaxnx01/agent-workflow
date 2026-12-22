# classify-task plan-aware triage Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop `classify-task.sh` from picking Haiku for multi-task plans and Opus off plan keywords, and keep `ESCALATE_MODEL` when the agent was escalated (#516).

**Architecture:** `classify-agent.sh` exports `AGENT_ESCALATED=true|false` to `$GITHUB_ENV`. `classify-task.sh` reads that value after the label stage and before the heuristic. The keyword grep runs over a new `body_before_plan` query in `scripts/lib/plan-workflows.sh`, and a plan of 3 or more tasks (counted by `plan_task_count`) disables the Haiku branch.

**Tech Stack:** Bash 5, awk, Layer-1 bash tests.

**Spec:** `docs/superpowers/specs/2026-12-19-classify-task-plan-aware-design.md`

## Global Constraints

- **No edits under `.github/workflows/`.** The pipeline's App token cannot push them (#646).
- **Every script keeps `set -euo pipefail` and `IFS=$'\n\t'`.**
- **Pass `actionlint` and `shellcheck -x -e SC1091`.**
- **Precedence is fixed:** `model:*` label → `AGENT_ESCALATED=true` gives `ESCALATE_MODEL` → heuristic → attempt>1 cost guard. The label stage and the cost guard are unchanged.
- **Plan-size floor:** Haiku keywords apply only when `plan_task_count <= PLAN_SIZE_S_MAX_TASKS` (2). Count only when the body has a `^## Implementation Plan` heading.
- **Keyword greps use here-strings** (`grep -qiE … <<< "$text"`), never `printf | grep -q`, per `classify-turns.sh:110-117`.
- **`AGENT_ESCALATED` unset or empty means `false`.**
- **No `python3` in the classifier path.**

## Review Focus

- **A fenced `## Implementation Plan` line in the description** must not cut the pre-plan text. Covered in Task 1.
- **A lower-case or suffixed heading** such as `## Implementation plan (revised)` must still cut. This is the same contract as `plan_section`. Covered in Task 1.
- **A planless issue** must keep today's behaviour: the full body is grepped and the task count is 0. Covered in Task 4.
- **An `agent:claude` label on retry** gives `AGENT_ESCALATED=false`, so the heuristic still runs. Covered in Task 2.
- **A large body with a pre-plan keyword** must match every time. Covered in Task 4 by a 20-iteration loop.

---

### Task 1: `body_before_plan` query

**Files:** `scripts/lib/plan-workflows.sh`, `tests/run-plan-workflows-tests.sh`

**Interfaces:**
- Produces: `body_before_plan`, a filter from stdin to stdout. It prints every line before the first non-fenced line whose lowercase form matches `^## implementation plan`. It prints the whole input when no such line exists, and exits 0. It uses the existing `_FENCE_AWK` prelude, like `plan_section`.

- [ ] **Step 1: Write the failing tests.** Add a `section "body_before_plan"` block after the `plan_section` section:

```bash
section "body_before_plan"

printf 'Title\nrename a thing\n\n## Implementation Plan\n\n### Task 1: x\nrefactor\n## Spec\n' > "$WORK/bbp.md"
assert_eq "cuts at the plan heading and drops everything after it" \
  $'Title\nrename a thing\n' "$(body_before_plan < "$WORK/bbp.md")"

printf 'desc\n```\n## Implementation Plan\n```\nmore\n## Implementation plan (revised)\nplan\n' > "$WORK/bbp-fence.md"
assert_eq "a fenced heading does not cut; a suffixed lower-case heading does" \
  $'desc\n```\n## Implementation Plan\n```\nmore' "$(body_before_plan < "$WORK/bbp-fence.md")"

assert_eq "a planless body passes through unchanged" \
  $'just a description\n## Notes\nrefactor' \
  "$(printf 'just a description\n## Notes\nrefactor\n' | body_before_plan)"
```

- [ ] **Step 2: Run the tests to verify they fail.**
  - Run: `bash tests/run-plan-workflows-tests.sh`
  - Expected: FAIL with `body_before_plan: command not found`.
- [ ] **Step 3: Implement `body_before_plan`** in `scripts/lib/plan-workflows.sh`, directly below `plan_section`.
  - Use `awk "$_FENCE_AWK"'!skip && tolower($0) ~ /^## implementation plan/ { exit } { print }'`.
  - Add a header comment that names the end-to-end cut: an inlined plan carries its own `##` headings.
  - List it in the file's function index at the top.
- [ ] **Step 4: Run the tests to verify they pass.**
  - Run: `bash tests/run-plan-workflows-tests.sh`
  - Expected: `0 failed`.
- [ ] **Step 5: Commit.** `git commit -m "feat(plan-workflows): add body_before_plan query (#516)"`

### Task 2: `classify-agent.sh` exports `AGENT_ESCALATED`

**Files:** `scripts/classify-agent.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Produces: when `$GITHUB_ENV` is non-empty, `classify-agent.sh` appends exactly one line, `AGENT_ESCALATED=true` or `AGENT_ESCALATED=false`.
  - `true` iff the final reason came from stage 2 (retry escalation) or stage 4 (credential guard).
  - `false` for a label and for the workflow default.
  - The `agent=` and `reason=` lines in `$GITHUB_OUTPUT` and the stdout summary are unchanged.

- [ ] **Step 1: Add `GITHUB_ENV` and `AGENT_ESCALATED` to the top-of-file `unset` list** in `tests/run-script-tests.sh` (around line 33).
  - Extend the comment there: `classify-agent.sh` exports `AGENT_ESCALATED` job-wide (#516).
- [ ] **Step 2: Write the failing tests** at the end of the `classify-agent` section:

```bash
# AGENT_ESCALATED reaches classify-task through $GITHUB_ENV (#516).
genv="$(mktemp)"
ISSUE_NUMBER=1 REPO=o/r ISSUE_LABELS='' ATTEMPT=2 GITHUB_ENV="$genv" bash "$CLASSIFY_AGENT" >/dev/null
assert_equals "$(cat "$genv")" 'AGENT_ESCALATED=true' "retry escalation exports AGENT_ESCALATED=true"
: > "$genv"
ISSUE_NUMBER=1 REPO=o/r ISSUE_LABELS='' DEFAULT_AGENT=opencode HAS_OPENROUTER_KEY=false GITHUB_ENV="$genv" bash "$CLASSIFY_AGENT" >/dev/null
assert_equals "$(cat "$genv")" 'AGENT_ESCALATED=true' "credential guard exports AGENT_ESCALATED=true"
: > "$genv"
ISSUE_NUMBER=1 REPO=o/r ISSUE_LABELS='agent:claude' ATTEMPT=2 GITHUB_ENV="$genv" bash "$CLASSIFY_AGENT" >/dev/null
assert_equals "$(cat "$genv")" 'AGENT_ESCALATED=false' "an agent:claude label on retry is not an escalation"
: > "$genv"
ISSUE_NUMBER=1 REPO=o/r ISSUE_LABELS='' GITHUB_ENV="$genv" bash "$CLASSIFY_AGENT" >/dev/null
assert_equals "$(cat "$genv")" 'AGENT_ESCALATED=false' "the workflow default is not an escalation"
rm -f "$genv"
```

  Check the argument order of `assert_equals` at `tests/run-script-tests.sh:87`, and match it.
- [ ] **Step 3: Run the tests to verify they fail.**
  - Run: `bash tests/run-script-tests.sh 2>&1 | grep -E 'AGENT_ESCALATED|escalation'`
  - Expected: the four new assertions fail.
- [ ] **Step 4: Implement.**
  - Keep an `escalated=false` variable in `classify-agent.sh`.
  - Set it to `true` in the stage-2 block and in the credential-guard block.
  - After the `$GITHUB_OUTPUT` block, run `[[ -n "${GITHUB_ENV:-}" ]] && printf 'AGENT_ESCALATED=%s\n' "$escalated" >> "$GITHUB_ENV"`, written as an `if` so that `set -e` is safe.
  - Document the new output in the header's `# Output:` block, citing `export-issue-context.sh` as precedent.
- [ ] **Step 5: Run the tests to verify they pass.**
  - Run: `bash tests/run-script-tests.sh`
  - Expected: no failures.
- [ ] **Step 6: Commit.** `git commit -m "feat(classify-agent): export AGENT_ESCALATED for the model triage (#516)"`

### Task 3: `classify-task.sh` keeps `ESCALATE_MODEL` on an escalated agent

**Files:** `scripts/classify-task.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: the `AGENT_ESCALATED` env from Task 2.
- Produces: a new stage between the label loop and the heuristic.
  - When `chosen` is empty and `AGENT_ESCALATED == true`, set `chosen="$ESCALATE_MODEL"` and `reason='agent escalated: escalate model, heuristic skipped'`.
  - `ESCALATE_MODEL` is the already guard-checked value from line 96.

- [ ] **Step 1: Write the failing tests** in the classify-task section:

```bash
# #170 shape: retry escalated the agent; the plan mentions Store._migrate().
body170=$'fix the store\n\n## Implementation Plan\n\n### Task 1: x\nCall Store._migrate() on load.\n'
out="$(ISSUE_NUMBER=1 REPO=o/r AGENT=claude AGENT_ESCALATED=true DEFAULT_MODEL=z-ai/glm-5.2 \
       ISSUE_BODY="$body170" ISSUE_LABELS='ai-implement' bash "$CLASSIFY" 2>&1)"
assert_contains "$out" 'chosen: claude-sonnet-5 (agent escalated' "escalated agent runs ESCALATE_MODEL, not the heuristic"
assert_not_contains "$out" 'claude-opus-5' "escalated agent never reaches the opus keywords"

out="$(ISSUE_NUMBER=1 REPO=o/r AGENT=claude AGENT_ESCALATED=true ESCALATE_MODEL=claude-opus-5 \
       ISSUE_BODY='typo fix' ISSUE_LABELS='' bash "$CLASSIFY" 2>&1)"
assert_contains "$out" 'chosen: claude-opus-5 (agent escalated' "the escalated model follows ESCALATE_MODEL"

out="$(ISSUE_NUMBER=1 REPO=o/r AGENT=claude AGENT_ESCALATED=true \
       ISSUE_BODY='x' ISSUE_LABELS='model:opus' bash "$CLASSIFY" 2>&1)"
assert_contains "$out" 'chosen: claude-opus-5 (label model:opus)' "a model label still wins over escalation"

out="$(ISSUE_NUMBER=1 REPO=o/r AGENT=claude AGENT_ESCALATED=false \
       ISSUE_BODY='fix a typo' ISSUE_LABELS='agent:claude' bash "$CLASSIFY" 2>&1)"
assert_contains "$out" 'chosen: claude-haiku-4-5 (heuristic: trivial-edit keywords)' "no escalation keeps the heuristic"
```

- [ ] **Step 2: Run the tests to verify they fail.**
  - Run: `bash tests/run-script-tests.sh 2>&1 | grep -i escalat`
  - Expected: the first three assertions fail.
- [ ] **Step 3: Implement the stage.**
  - Read `AGENT_ESCALATED="${AGENT_ESCALATED:-false}"` next to `ATTEMPT`.
  - Add a stage-1.5 block that runs only when `chosen` is empty.
  - Update the stage list in the header comment, and document `AGENT_ESCALATED` under the optional env vars.
- [ ] **Step 4: Run the tests to verify they pass.**
  - Run: `bash tests/run-script-tests.sh`
  - Expected: no failures.
- [ ] **Step 5: Commit.** `git commit -m "fix(classify-task): keep ESCALATE_MODEL when the agent was escalated (#516)"`

### Task 4: Plan-aware, SIGPIPE-safe keyword heuristic

**Files:** `scripts/classify-task.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes:
  - `body_before_plan` (Task 1).
  - `plan_task_count` and `PLAN_SIZE_S_MAX_TASKS` from `scripts/lib/plan-size.sh`. Source it with the same `# shellcheck source=… disable=SC1091` style as `blocked-models.sh`. It already sources `plan-workflows.sh`.
- Produces heuristic reasons:
  - Unchanged: `heuristic: refactor/architecture keywords`, `heuristic: trivial-edit keywords` and `heuristic: default`.
  - New: `heuristic: default (<N> plan tasks, trivial-edit keywords ignored)`, used when a trivial keyword matched but `N > PLAN_SIZE_S_MAX_TASKS`.

- [ ] **Step 1: Write the failing tests:**

```bash
# #167 shape: a trivial keyword in the description, an 8-task plan.
plan8=$'\n## Implementation Plan\n'
for n in 1 2 3 4 5 6 7 8; do plan8+=$'\n### Task '"$n"$': step\n\n**Files:** `a.js`\n'; done
out="$(ISSUE_NUMBER=1 REPO=o/r AGENT=claude ISSUE_LABELS='' \
       ISSUE_BODY=$'editor phase 2: rename the tool buttons\n'"$plan8" bash "$CLASSIFY" 2>&1)"
assert_not_contains "$out" 'claude-haiku-4-5' "#167: an 8-task plan never resolves to haiku via keywords"
assert_contains "$out" 'chosen: claude-sonnet-5 (heuristic: default (8 plan tasks, trivial-edit keywords ignored))' \
  "#167: plan size dominates the trivial-edit keywords"

plan2=$'\n## Implementation Plan\n\n### Task 1: a\n\n### Task 2: b\n'
out="$(ISSUE_NUMBER=1 REPO=o/r AGENT=claude ISSUE_LABELS='' ISSUE_BODY=$'fix a typo\n'"$plan2" bash "$CLASSIFY" 2>&1)"
assert_contains "$out" 'chosen: claude-haiku-4-5 (heuristic: trivial-edit keywords)' "a 2-task plan may still use haiku"

out="$(ISSUE_NUMBER=1 REPO=o/r AGENT=claude ISSUE_LABELS='' \
       ISSUE_BODY=$'add a button\n\n## Implementation Plan\n\n### Task 1: x\nrefactor the migrate() helper\n' bash "$CLASSIFY" 2>&1)"
assert_contains "$out" 'chosen: claude-sonnet-5 (heuristic: default)' "keywords inside the plan are ignored"

out="$(ISSUE_NUMBER=1 REPO=o/r AGENT=claude ISSUE_LABELS='' \
       ISSUE_BODY=$'cross-cutting refactor of the store\n\n## Implementation Plan\n\n### Task 1: x\n' bash "$CLASSIFY" 2>&1)"
assert_contains "$out" 'chosen: claude-opus-5 (heuristic: refactor/architecture keywords)' "keywords in the description still escalate"

out="$(ISSUE_NUMBER=1 REPO=o/r AGENT=claude ISSUE_LABELS='' ISSUE_BODY='please refactor the parser' bash "$CLASSIFY" 2>&1)"
assert_contains "$out" 'chosen: claude-opus-5' "a planless body is grepped whole, as before"

# SIGPIPE: a keyword before a large plan must match every time (#280 shape).
big=$'architecture overhaul\n'"$(cat "$ROOT/tests/fixtures/issue-body-large-plan.md")"
misses=0
for _ in $(seq 20); do
  o="$(ISSUE_NUMBER=1 REPO=o/r AGENT=claude ISSUE_LABELS='' ISSUE_BODY="$big" bash "$CLASSIFY" 2>/dev/null)"
  [[ "$o" == *'refactor/architecture keywords'* ]] || misses=$((misses + 1))
done
assert_equals "$misses" '0' "a pre-plan keyword on a large body matches 20 of 20 runs"
```

  Before relying on the fixture, check that `tests/fixtures/issue-body-large-plan.md` contains an `## Implementation Plan` heading. Match the argument order of `assert_equals`.
- [ ] **Step 2: Run the tests to verify they fail.**
  - Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '#167|plan|keywords|SIGPIPE|large body'`
  - Expected: the #167, plan-keyword, and 2-task lines fail. The 2-task line may already pass.
- [ ] **Step 3: Implement in the `AGENT == claude` branch of stage 2.**
  - Compute `keyword_text="$(body_before_plan <<< "$ISSUE_BODY")"`.
  - Compute `task_count`: the result of `plan_task_count <<< "$ISSUE_BODY"` when `grep -qi '^## Implementation Plan' <<< "$ISSUE_BODY"`, otherwise `0`.
  - Run both greps as `grep -qiE '…' <<< "$keyword_text"`, with the keyword lists unchanged.
  - When the trivial grep matches and `task_count > PLAN_SIZE_S_MAX_TASKS`, choose `DEFAULT_MODEL` with the new reason.
  - Add one comment citing #516 for the plan cut and `classify-turns.sh` for the here-strings.
  - Update the heuristic paragraph in the header.
- [ ] **Step 4: Run the tests and lint.**
  - Run: `bash tests/run-script-tests.sh && shellcheck -x -e SC1091 scripts/classify-task.sh scripts/classify-agent.sh scripts/lib/plan-workflows.sh`
  - Expected: no failures and no shellcheck output.
- [ ] **Step 5: Commit.** `git commit -m "fix(classify-task): grade keywords on the description and let plan size veto haiku (#516)"`

### Task 5: #167 regression for plan-coverage grading, and the full suite

**Files:** `tests/run-plan-coverage-tests.sh`

**Interfaces:**
- Consumes: the existing `grade` and `field` helpers in `tests/run-plan-coverage-tests.sh`. There is no production change: AC2 is already met by #473, through `scripts/check-plan-coverage.sh` and `scripts/post-run-report.sh:505-511`.

- [ ] **Step 1: Add the test.** Add a `section "the #167 shape: 8 tasks planned, 3 landed"` block after the #430 section.
  - Build a body with `## Implementation Plan`, then `### Task 1` to `### Task 8`, each with `**Files:**` and `- Create: \`src/t<N>.js\``.
  - Use a changed list of `src/t1.js`, `src/t2.js` and `src/t3.js`.
  - Assert:
    - `assert_eq "#167 shape is partial" "partial" "$(field "$out" coverage)"`
    - `assert_eq "#167 shape names tasks 4-8" "4,5,6,7,8" "$(field "$out" missing-tasks)"`
- [ ] **Step 2: Run the test.**
  - Run: `bash tests/run-plan-coverage-tests.sh`
  - Expected: `0 failed`. The test passes immediately, because it is a regression pin and not new behaviour.
- [ ] **Step 3: Run the whole Layer-1 suite and lint.**
  - Run: `bash tests/run-all.sh && actionlint`
  - Expected: no failures.
- [ ] **Step 4: Commit.** `git commit -m "test(plan-coverage): pin the #167 shape as partial (#516)"`
