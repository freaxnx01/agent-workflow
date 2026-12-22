# Post-implement diff-size backstop Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An opt-in `max-diff-lines` budget, judged in `implement_gate`, that keeps an oversized PR draft, stamps `ai:partial`, and gives the run marker the additive class `diff_over_budget` so it is never retried.

**Architecture:** A new gate step (`scripts/check-diff-budget.sh`) reads the PR's additions + deletions through the gate's own PR lookup and writes `budget=off|within|over|unverifiable`. Both review jobs refuse `over` (AI-merge also refuses `unverifiable`). `post-run-report.sh` derives the status line and the marker class from the new env, the same way it handles `PRE_AGENT_STEP` (#597). Off by default; the default report stays byte-identical.

**Tech Stack:** Bash 5, jq, GitHub Actions YAML, Layer-1 fixture tests with `tests/mocks/gh`.

**Spec:** `docs/superpowers/specs/2026-12-19-diff-budget-backstop-design.md`

## Global Constraints

- Every new script starts `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`.
- Inline bash in YAML stays ≤5 lines. Logic lives in `scripts/`.
- `actionlint` and `shellcheck -x -e SC1091` are clean on every touched file.
- Names, used everywhere: input `max-diff-lines`, step id `diff_budget`, gate output `diff-budget`, step outputs `budget` / `lines` / `max`, report env `DIFF_BUDGET` / `DIFF_LINES` / `MAX_DIFF_LINES`, marker class `diff_over_budget`.
- Do **not** touch `scripts/check-merge-envelope.sh` (ADR-002) or `review-pr.sh`'s `MAX_DIFF_BYTES`.
- Existing golden files must not change. `UPDATE_GOLDEN=1` rewrites all of them, so after running it only the new `over-budget.txt` may differ.
- No CHANGELOG edit: git-cliff generates it.

## Review Focus

- With `DIFF_BUDGET` unset, `off` or `within`, the rendered report is byte-identical to today. Task 2 pins it.
- Both review `if:`s use a **negative** match (`!= 'over'`), so the dry-run act suite, where `find_pr` is skipped and the output is empty, still runs its review jobs. Task 3 pins it.
- The new step reads only `steps.find_pr.outputs.pr-number` and the gate's token, never a `needs.implement` evidence output (ADR-020). `tests/run-agent-isolation-tests.sh` must stay green.
- A fetch failure never grades `within`. Task 1 pins it.

---

### Task 1: `scripts/check-diff-budget.sh` grades the PR size

**Files:** `scripts/check-diff-budget.sh`, `tests/run-diff-budget-tests.sh`

- [ ] **Step 1: Write the failing test**

Create `tests/run-diff-budget-tests.sh` (executable). Task 2 and Task 3 append sections to it.

```bash
#!/usr/bin/env bash
#
# run-diff-budget-tests.sh — Layer-1 tests for the post-implement diff budget
# (#781): scripts/check-diff-budget.sh, its run-report rendering, and its
# workflow wiring. No network; gh is mocked.
#
# Usage: tests/run-diff-budget-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STEP="$ROOT/scripts/check-diff-budget.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0
FAIL=0
section() { printf '\n── %s ──\n' "$1"; }
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '      %s\n' "$2"; return 0; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "want '$2', got '$3'"; fi; }
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

export PATH="$ROOT/tests/mocks:$PATH"
export GH_MOCK_LOG="$T/gh.log"

# grade <name> <max> <pr> [mock-answer] [fail] — runs the step, prints its outputs.
grade() {
  local name="$1" max="$2" pr="$3" answer="${4:-}" failing="${5:-}"
  printf '%s\n' "$answer" > "$T/$name.answer"
  printf 'pr view\t%s\n' "$T/$name.answer" > "$T/$name.map"
  : > "$T/$name.fail"
  [[ -n "$failing" ]] && printf 'pr view\tHTTP 502: Bad Gateway\n' > "$T/$name.fail"
  : > "$T/$name.out"
  GH_MOCK_STDOUT_MAP="$T/$name.map" GH_MOCK_FAIL_MAP="$T/$name.fail" \
    GITHUB_OUTPUT="$T/$name.out" REPO=o/r PR_NUMBER="$pr" MAX_DIFF_LINES="$max" \
    bash "$STEP" >/dev/null 2>"$T/$name.err" || printf 'rc=%s\n' "$?" >> "$T/$name.out"
  cat "$T/$name.out"
}

section "check-diff-budget.sh grades"

out="$(grade off 0 7 1200)"
assert_eq "0 is off" "off" "$(field "$out" budget)"
assert_eq "off reads no size" "" "$(field "$out" lines)"
: > "$GH_MOCK_LOG"
grade off-empty '' 7 1200 >/dev/null
assert_eq "off makes no gh call" "" "$(cat "$GH_MOCK_LOG")"

out="$(grade within 800 7 640)"
assert_eq "under the budget is within" "within" "$(field "$out" budget)"
assert_eq "within reports the lines" "640" "$(field "$out" lines)"
assert_eq "within reports the max" "800" "$(field "$out" max)"

out="$(grade limit 800 7 800)"
assert_eq "exactly the budget is within" "within" "$(field "$out" budget)"

out="$(grade over 800 7 1200)"
assert_eq "over the budget is over" "over" "$(field "$out" budget)"
assert_eq "over reports the lines" "1200" "$(field "$out" lines)"

out="$(grade fetchfail 800 7 '' fail)"
assert_eq "a failed fetch is unverifiable, never within" "unverifiable" "$(field "$out" budget)"
assert_eq "a failed fetch still exits 0" "" "$(field "$out" rc)"
case "$(cat "$T/fetchfail.err")" in
  *"diff-budget: gh: HTTP 502"*) pass "a failed fetch logs gh's own error" ;;
  *) fail "a failed fetch logs gh's own error" "$(cat "$T/fetchfail.err")" ;;
esac

out="$(grade junk 800 7 'null')"
assert_eq "a non-numeric answer is unverifiable" "unverifiable" "$(field "$out" budget)"

out="$(grade nopr 800 '' 1200)"
assert_eq "an empty PR number is unverifiable" "unverifiable" "$(field "$out" budget)"

out="$(grade bad abc 7 1200)"
assert_eq "a non-integer budget is a usage error" "2" "$(field "$out" rc)"

: > "$GH_MOCK_LOG"
grade logged 800 7 10 >/dev/null
case "$(cat "$GH_MOCK_LOG")" in
  *"pr view 7 --repo o/r --json additions,deletions"*) pass "the size is read from the PR's additions and deletions" ;;
  *) fail "the size is read from the PR's additions and deletions" "$(cat "$GH_MOCK_LOG")" ;;
esac

# Later tasks append their sections above this line.

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
```

- [ ] **Step 2: Run it and watch it fail**

Run: `bash tests/run-diff-budget-tests.sh`
Expected: FAIL — `scripts/check-diff-budget.sh` does not exist.

- [ ] **Step 3: Write the script**

Create `scripts/check-diff-budget.sh` (executable):

```bash
#!/usr/bin/env bash
#
# check-diff-budget.sh — implement_gate's "Check diff budget" step (#781).
#
# Reads the PR's size (additions + deletions, as GitHub counts them) through
# the gate's own PR lookup and grades it against the consumer's
# `max-diff-lines` input. Over budget, the review jobs do not run, so the PR
# stays draft, and the run report stamps ai:partial with marker class
# `diff_over_budget`. A failed read is `unverifiable`, never `within`: a
# GitHub blip must not wave an oversized PR into AI-merge.
#
# Required env: MAX_DIFF_LINES (non-negative integer; 0 or empty = off).
# When the budget is on: REPO. PR_NUMBER empty grades unverifiable.
# Optional: GITHUB_OUTPUT (default stdout), GH_TOKEN / ambient gh auth.
#
# Outputs: budget=off|within|over|unverifiable, lines=<n or empty>, max=<n>.
#
# Exit codes:
#   0  graded (any grade, including unverifiable)
#   2  usage error: MAX_DIFF_LINES not an integer, or REPO unset
set -euo pipefail
IFS=$'\n\t'

OUT="${GITHUB_OUTPUT:-/dev/stdout}"
MAX="${MAX_DIFF_LINES:-0}"

[[ "$MAX" =~ ^[0-9]+$ ]] || { printf 'error: MAX_DIFF_LINES must be a non-negative integer, got %s\n' "$MAX" >&2; exit 2; }

emit() { printf 'budget=%s\nlines=%s\nmax=%s\n' "$1" "$2" "$MAX" >> "$OUT"; exit 0; }

(( MAX > 0 )) || emit off ''
[[ -n "${REPO:-}" ]] || { printf 'error: REPO must be set\n' >&2; exit 2; }
[[ -n "${PR_NUMBER:-}" ]] || emit unverifiable ''

err="$(mktemp)"
trap 'rm -f "$err"' EXIT
lines="$(gh pr view "$PR_NUMBER" --repo "$REPO" --json additions,deletions \
  --jq '.additions + .deletions' 2>"$err")" || {
  sed 's/^/diff-budget: gh: /' "$err" >&2
  emit unverifiable ''
}
[[ "$lines" =~ ^[0-9]+$ ]] || emit unverifiable ''

(( lines > MAX )) && emit over "$lines"
emit within "$lines"
```

- [ ] **Step 4: Run the tests**

Run: `bash tests/run-diff-budget-tests.sh && shellcheck -x -e SC1091 scripts/check-diff-budget.sh tests/run-diff-budget-tests.sh`
Expected: all pass, shellcheck silent.

- [ ] **Step 5: Commit**

```bash
git add scripts/check-diff-budget.sh tests/run-diff-budget-tests.sh
git commit -m "feat(gate): grade the PR size against a diff budget (#781)"
```

### Task 2: the run report renders an over-budget run

**Files:** `scripts/post-run-report.sh`, `tests/run-diff-budget-tests.sh`, `tests/run-run-report-golden-tests.sh`, `tests/fixtures/run-report-golden/over-budget.txt`

- [ ] **Step 1: Write the failing tests**

Append to `tests/run-diff-budget-tests.sh`, above the `# Later tasks append…` line:

```bash
section "post-run-report.sh renders the budget"

REPORT="$ROOT/scripts/post-run-report.sh"
FIX="$ROOT/tests/fixtures"
# render [KEY=VALUE ...] — the RENDER_ONLY report for a clean success with a PR.
render() {
  env -i PATH="$PATH" HOME="${HOME:-/tmp}" LC_ALL=C \
    RENDER_ONLY=1 ISSUE_NUMBER=42 WORKFLOW_RUN_URL=https://example/run/test \
    RESULT_FILE="$FIX/result-success-cheap.json" PR_PRESENT=true PR_NUMBER=7 \
    FAILURE_CLASS=success "$@" bash "$REPORT"
}
marker() { printf '%s\n' "$1" | sed -n 's/^<!-- ai-run: \(.*\) -->$/\1/p'; }

base="$(render)"
assert_eq "unset and off render the same bytes" "$base" "$(render DIFF_BUDGET=off MAX_DIFF_LINES=0)"
assert_eq "within renders the same bytes" "$base" "$(render DIFF_BUDGET=within DIFF_LINES=640 MAX_DIFF_LINES=800)"

over="$(render DIFF_BUDGET=over DIFF_LINES=1200 MAX_DIFF_LINES=800)"
case "$over" in
  *":warning: partial: diff is 1,200 lines, over this repo's max-diff-lines budget of 800 — PR left draft for a human"*)
    pass "over renders the partial outcome line" ;;
  *) fail "over renders the partial outcome line" "$over" ;;
esac
assert_eq "over stamps ai:partial" "ai:partial" "$(marker "$over" | jq -r .status)"
assert_eq "over carries class diff_over_budget" "diff_over_budget" "$(marker "$over" | jq -r .class)"
assert_eq "over carries no retry decision" "null" "$(marker "$over" | jq -r .decision)"
assert_eq "within keeps the classifier's class" "success" "$(marker "$(render DIFF_BUDGET=within DIFF_LINES=1 MAX_DIFF_LINES=800)" | jq -r .class)"

unv="$(render DIFF_BUDGET=unverifiable MAX_DIFF_LINES=800)"
case "$unv" in
  *"**Diff budget:** not checked — the PR's size could not be read"*) pass "unverifiable adds a not-checked line" ;;
  *) fail "unverifiable adds a not-checked line" "$unv" ;;
esac
assert_eq "unverifiable keeps the grade" "ai:done" "$(marker "$unv" | jq -r .status)"
```

In `tests/run-run-report-golden-tests.sh` add `over-budget` to `CASES`, and:

```bash
  [over-budget]=result-success-cheap.json
```

to `CASE_RESULT`, and:

```bash
  [over-budget]='DIFF_BUDGET=over
DIFF_LINES=1200
MAX_DIFF_LINES=800
PR_PRESENT=true'
```

to `CASE_ENV`.

- [ ] **Step 2: Run them and watch them fail**

Run: `bash tests/run-diff-budget-tests.sh; bash tests/run-run-report-golden-tests.sh`
Expected: the `post-run-report.sh renders the budget` assertions for `over` / `unverifiable` fail; the golden test fails on the missing `over-budget.txt`. Every existing golden still passes.

- [ ] **Step 3: Implement in `scripts/post-run-report.sh`**

1. Header comment: document `DIFF_BUDGET`, `DIFF_LINES`, `MAX_DIFF_LINES` next to `PLAN_COVERAGE` (from `check-diff-budget.sh`, #781; `over` grades ai:partial with class `diff_over_budget`; `unverifiable` adds a "Diff budget: not checked" line; anything else changes nothing).
2. Defaults next to `PLAN_COVERAGE_REASON=…`:

   ```bash
   DIFF_BUDGET="${DIFF_BUDGET:-}"        # check-diff-budget.sh grade (#781)
   DIFF_LINES="${DIFF_LINES:-}"          # the PR's additions + deletions
   MAX_DIFF_LINES="${MAX_DIFF_LINES:-}"  # the consumer's max-diff-lines input
   ```

3. Status: a new branch directly before `elif [[ "$PLAN_COVERAGE" == "partial" ]]; then`:

   ```bash
   elif [[ "$DIFF_BUDGET" == "over" ]]; then
     # #781: the PR is bigger than this consumer's max-diff-lines budget. The
     # review jobs refuse it, so it stays draft; ai:partial, like an incomplete
     # plan, because the work exists but must not be merged unattended.
     STATUS_EMOJI=':warning:'
     STATUS_TEXT="partial: diff is $(format_int "$DIFF_LINES") lines, over this repo's max-diff-lines budget of $(format_int "$MAX_DIFF_LINES") — PR left draft for a human"
     STATUS_LABEL='ai:partial'
   ```

4. Meta line, after the plan-coverage `unverifiable` block:

   ```bash
   if [[ "$DIFF_BUDGET" == "unverifiable" ]]; then
     META_LINES+=$'\n'"**Diff budget:** not checked — the PR's size could not be read"
   fi
   ```

5. `render_run_marker`, after `[[ -n "$PRE_AGENT_STEP" ]] && class='pre_agent'`:

   ```bash
   # #781: additive like pre_agent (ADR-023 item 4) — a consumer's retry model
   # reads an unknown class as "failed, not retryable by class".
   [[ "$DIFF_BUDGET" == "over" ]] && class='diff_over_budget'
   ```

   `format_int` is already defined (`post-run-report.sh:245`) before the status block (~`:450`).

- [ ] **Step 4: Write only the new golden file**

```bash
UPDATE_GOLDEN=1 bash tests/run-run-report-golden-tests.sh
git status --short tests/fixtures/run-report-golden/
```

`git status` must list only the new `over-budget.txt`. If any existing golden
file shows as modified, the default report is no longer byte-identical: do not
commit it — `git checkout` that file and fix `post-run-report.sh`. Open
`over-budget.txt` and check it reads `:warning: partial: diff is 1,200 lines, …`
and carries no marker line.

- [ ] **Step 5: Run the tests**

Run: `bash tests/run-diff-budget-tests.sh && bash tests/run-run-report-golden-tests.sh && bash tests/run-script-tests.sh && shellcheck -x -e SC1091 scripts/post-run-report.sh`
Expected: all pass.

- [ ] **Step 6: Commit**

```bash
git add scripts/post-run-report.sh tests/run-diff-budget-tests.sh tests/run-run-report-golden-tests.sh tests/fixtures/run-report-golden/over-budget.txt
git commit -m "feat(report): render an over-budget run as partial with class diff_over_budget (#781)"
```

### Task 3: wire the budget into the workflows

**Files:** `.github/workflows/agent-implement.yml`, `.github/workflows/claude-implement.yml`, `tests/run-diff-budget-tests.sh`

- [ ] **Step 1: Write the failing wiring tests**

Append to `tests/run-diff-budget-tests.sh`, above the `# Later tasks append…` line:

```bash
section "workflow wiring"

WF="$ROOT/.github/workflows/agent-implement.yml"
SHIM="$ROOT/.github/workflows/claude-implement.yml"
# wired <name> <fixed-string> [file]
wired() { if grep -qF -- "$2" "${3:-$WF}"; then pass "$1"; else fail "$1" "missing: $2"; fi; }

for f in "$WF" "$SHIM"; do
  got="$(python3 -c 'import sys,yaml; i=yaml.safe_load(open(sys.argv[1]))[True]["workflow_call"]["inputs"]["max-diff-lines"]; print(i["type"], i["default"])' "$f" 2>&1)"
  assert_eq "$(basename "$f") declares max-diff-lines, number, default 0" "number 0" "$got"
done
# shellcheck disable=SC2016  # ${{ }} is Actions syntax, searched for literally
wired "the shim forwards max-diff-lines" 'max-diff-lines: ${{ inputs.max-diff-lines }}' "$SHIM"

step="$(awk '/- name: Check diff budget/{on=1;print;next} on&&/^      - name: /{exit} on' "$WF")"
wired "the gate runs the budget step" 'run: bash .claude-pipeline/scripts/check-diff-budget.sh' <(printf '%s\n' "$step")
wired "the budget step can never fail the gate" 'continue-on-error: true' <(printf '%s\n' "$step")
# shellcheck disable=SC2016
wired "the budget step reads the gate's own PR lookup" 'PR_NUMBER: ${{ steps.find_pr.outputs.pr-number }}' <(printf '%s\n' "$step")
# shellcheck disable=SC2016
wired "the budget step reads the input" 'MAX_DIFF_LINES: ${{ inputs.max-diff-lines }}' <(printf '%s\n' "$step")
if grep -q 'needs\.implement\.outputs' <<< "$step"; then
  fail "the budget step reads no implement-job evidence (ADR-020)"
else
  pass "the budget step reads no implement-job evidence (ADR-020)"
fi
gate="$(awk '/^  implement_gate:/{on=1} on&&/^  ai_review_ai_merge:/{exit} on' "$WF")"
before_find="$(printf '%s\n' "$gate" | awk '/- name: Check diff budget/{exit} {print}')"
if grep -q -- '- name: Find pipeline-opened PR' <<< "$before_find"; then
  pass "the budget step runs after the gate's PR lookup"
else
  fail "the budget step runs after the gate's PR lookup"
fi

# shellcheck disable=SC2016
wired "the gate exports diff-budget" 'diff-budget:    ${{ steps.diff_budget.outputs.budget }}'
# shellcheck disable=SC2016
wired "failure-class reports diff_over_budget" "failure-class:  \${{ steps.diff_budget.outputs.budget == 'over' && 'diff_over_budget' || steps.classify_failure.outputs.class }}"
# shellcheck disable=SC2016
wired "the report receives the grade" 'DIFF_BUDGET: ${{ steps.diff_budget.outputs.budget }}'
# shellcheck disable=SC2016
wired "the report receives the lines" 'DIFF_LINES: ${{ steps.diff_budget.outputs.lines }}'
# shellcheck disable=SC2016
wired "the report receives the budget" 'MAX_DIFF_LINES: ${{ steps.diff_budget.outputs.max }}'

ai_merge_if="$(awk '/^  ai_review_ai_merge:/{on=1} on&&/runs-on:/{exit} on' "$WF")"
human_merge_if="$(awk '/^  ai_review_human_merge:/{on=1} on&&/runs-on:/{exit} on' "$WF")"
wired "AI-merge refuses an over-budget PR" "&& needs.implement_gate.outputs.diff-budget != 'over'" <(printf '%s\n' "$ai_merge_if")
wired "AI-merge refuses an unverifiable size" "&& needs.implement_gate.outputs.diff-budget != 'unverifiable'" <(printf '%s\n' "$ai_merge_if")
wired "human-merge refuses an over-budget PR" "&& needs.implement_gate.outputs.diff-budget != 'over'" <(printf '%s\n' "$human_merge_if")
if grep -q "diff-budget == " <<< "$ai_merge_if$human_merge_if"; then
  fail "review gates use negative matches only (dry-run leaves the output empty)"
else
  pass "review gates use negative matches only (dry-run leaves the output empty)"
fi
```

- [ ] **Step 2: Run them and watch them fail**

Run: `bash tests/run-diff-budget-tests.sh`
Expected: every `workflow wiring` assertion fails; Task 1/2 sections still pass.

- [ ] **Step 3: Add the input to both workflows**

In `.github/workflows/agent-implement.yml`, after the `max-turns:` input block (ends `default: 50`, ~line 118):

```yaml
      max-diff-lines:
        description: |
          Post-implement diff budget (#781): the PR's additions + deletions,
          as GitHub counts them. Over it, implement_gate leaves the PR draft
          (neither review job runs), stamps ai:partial, and the run marker
          carries class `diff_over_budget`, which is never retried. If the
          size cannot be read, AI-merge is refused but human-merge review
          still runs. 0 = off. Not part of the ADR-002 merge envelope.
        type: number
        default: 0
```

In `.github/workflows/claude-implement.yml`: the same block (description may be the one line `See agent-implement.yml.`, matching the shim's other inputs) after its `max-turns:` input, and `max-diff-lines: ${{ inputs.max-diff-lines }}` after `max-turns: ${{ inputs.max-turns }}` in the forwarding `with:`.

- [ ] **Step 4: Add the gate step, output, report env and review conditions**

In `implement_gate` `outputs:` change `failure-class` and add `diff-budget`:

```yaml
      failure-class:  ${{ steps.diff_budget.outputs.budget == 'over' && 'diff_over_budget' || steps.classify_failure.outputs.class }}
      retry-decision: ${{ steps.retry.outputs.decision }}
      plan-coverage:  ${{ steps.plan_coverage.outputs.coverage }}
      diff-budget:    ${{ steps.diff_budget.outputs.budget }}
```

New step directly after `Check plan coverage`:

```yaml
      - name: Check diff budget
        # #781: the post-implement backstop. Grades the PR's additions +
        # deletions against `max-diff-lines` (0 = off) from the gate's own PR
        # lookup — never from implement-job evidence (ADR-020). `over` keeps
        # both review jobs off the PR, so it stays draft; `unverifiable` keeps
        # only AI-merge off. Not part of the ADR-002 envelope. The script
        # exits 0 on every grade; continue-on-error guarantees it.
        id: diff_budget
        continue-on-error: true
        if: always() && !inputs.dry-run && steps.outputs.outputs.outcome == 'success' && steps.find_pr.outputs.found == 'true'
        env:
          REPO: ${{ github.repository }}
          PR_NUMBER: ${{ steps.find_pr.outputs.pr-number }}
          MAX_DIFF_LINES: ${{ inputs.max-diff-lines }}
          GH_TOKEN: ${{ steps.app_token.outputs.token || github.token }}
        run: bash .claude-pipeline/scripts/check-diff-budget.sh
```

In `Post run report` `env:`, after `PLAN_COVERAGE_REASON`:

```yaml
          # #781: the diff budget grade. `over` heads the report partial and
          # sets the marker class diff_over_budget.
          DIFF_BUDGET: ${{ steps.diff_budget.outputs.budget }}
          DIFF_LINES: ${{ steps.diff_budget.outputs.lines }}
          MAX_DIFF_LINES: ${{ steps.diff_budget.outputs.max }}
```

`ai_review_ai_merge` `if:` — append after the plan-coverage line:

```yaml
      && needs.implement_gate.outputs.diff-budget != 'over'
      && needs.implement_gate.outputs.diff-budget != 'unverifiable'
```

`ai_review_human_merge` `if:` — append after `ai-review-human-merge-enabled == 'true'`:

```yaml
      && needs.implement_gate.outputs.diff-budget != 'over'
```

Add one comment line above each new condition: `# #781: an over-budget PR stays draft; the review job would promote it.`

- [ ] **Step 5: Run the tests and linters**

Run: `bash tests/run-diff-budget-tests.sh && bash tests/run-agent-isolation-tests.sh && bash tests/run-plan-coverage-tests.sh && actionlint .github/workflows/agent-implement.yml .github/workflows/claude-implement.yml`
Expected: all pass, actionlint silent.

- [ ] **Step 6: Commit**

```bash
git add .github/workflows/agent-implement.yml .github/workflows/claude-implement.yml tests/run-diff-budget-tests.sh
git commit -m "feat(gate): keep an over-budget PR draft via max-diff-lines (#781)"
```

### Task 4: record the decision and document the input

**Files:** `docs/DECISIONS.md`, `docs/CONSUMER-SETUP.md`

- [ ] **Step 1: ADR-027**

Append to `docs/DECISIONS.md` (after ADR-026):

```markdown
## ADR-027 — An opt-in diff budget is judged in implement_gate (2026-12-19)

**Status:** accepted

**Context.** An oversized change was only caught by `review-pr.sh`'s
`MAX_DIFF_BYTES`, at review time, as `review_failed` — after the implement run
had spent its tokens, and with nothing a consumer's retry model could key on
(#781, split from #694).

**Decision.**

1. A `max-diff-lines` input on `agent-implement.yml` (default `0`, off). The
   gate step `Check diff budget` (`scripts/check-diff-budget.sh`) reads the PR's
   additions + deletions through the gate's own PR lookup (ADR-020) and grades
   `off`, `within`, `over` or `unverifiable`.
2. `over`: neither review job runs, so the PR stays draft; the report stamps
   `ai:partial`; the marker `class` is the new additive value
   `diff_over_budget`. Additive per ADR-023 item 4 — consumers already treat an
   unknown class as "failed, not retryable by class". `Plan retry` does not run,
   so `decision` is absent and nothing redispatches.
3. `unverifiable` (budget on, size unreadable): AI-merge does not run;
   human-merge review does. A blip must not wave an oversized PR into an
   unattended merge.
4. **Not** a gate of the ADR-002 merge envelope, whose check list is closed.
   `MAX_DIFF_BYTES` is unchanged.

**Rejected: classify the size in `classify-failure.sh`** — it runs before the PR
is known. **Rejected: fail the job red** — an incomplete plan is not red either;
the work exists and wants a human.
```

- [ ] **Step 2: Consumer docs**

In `docs/CONSUMER-SETUP.md`, next to where the other optional `with:` inputs of the caller stub are documented, add a short subsection:

```markdown
### Diff budget (`max-diff-lines`, optional)

`max-diff-lines: 800` makes `implement_gate` leave any PR with more than 800
added + deleted lines as a draft for a human: no review job runs, the issue gets
`ai:partial`, and the run marker carries class `diff_over_budget`, which is
never retried. Default `0` is off. Calibrate it from the `size:` labels
`/enrich` writes (#694). Independent of the review's own `MAX_DIFF_BYTES` cap
and not part of the ADR-002 merge envelope (ADR-027).
```

- [ ] **Step 3: Commit**

```bash
git add docs/DECISIONS.md docs/CONSUMER-SETUP.md
git commit -m "docs(gate): ADR-027 and consumer docs for max-diff-lines (#781)"
```

### Task 5: full verification

**Files:** none (verification only)

- [ ] **Step 1:** Run `bash tests/run-all.sh`. Expected: every suite passes, including `run-diff-budget-tests.sh`, `run-run-report-golden-tests.sh` and `run-agent-isolation-tests.sh`.
- [ ] **Step 2:** Run `actionlint` and `mapfile -t f < <(find scripts tests -type f -name '*.sh' | sort); shellcheck -x -e SC1091 "${f[@]}"`. Expected: silent.
- [ ] **Step 3:** `git diff origin/main --stat -- tests/fixtures/run-report-golden/` lists only `over-budget.txt`.
