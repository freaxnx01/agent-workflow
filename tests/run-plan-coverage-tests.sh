#!/usr/bin/env bash
#
# run-plan-coverage-tests.sh — Layer-1 tests for scripts/check-plan-coverage.sh
# and scripts/plan-coverage-step.sh (#457). No network; gh is mocked.
#
# Usage: tests/run-plan-coverage-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK="$ROOT/scripts/check-plan-coverage.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0
FAIL=0
FAIL_NAMES=()

section() { printf '\n── %s ──\n' "$1"; }
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}
assert_eq() {
  if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1" "expected: $2 | actual: $3"; fi
}

# grade <body-file> <changed-file> → the script's three output lines
grade() { ISSUE_BODY_FILE="$1" CHANGED_FILES_FILE="$2" bash "$CHECK"; }
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

section "the #430 shape: 3 tasks planned, 1 landed"

cat > "$T/body-430.md" <<'EOF'
Some description.

## Implementation Plan

### Task 1: Parser

**Files:**
- Create: `scripts/parse.sh`
- Test: `tests/run-parse-tests.sh`

### Task 2: Workflow

**Files:**
- Modify: `.github/workflows/agent-implement.yml:120-140`

### Task 3: Docs

**Files:**
- Modify: `docs/DESIGN.md`

## Spec

[spec](docs/spec.md)
EOF
printf 'scripts/parse.sh\ntests/run-parse-tests.sh\n' > "$T/changed-430.txt"
out="$(grade "$T/body-430.md" "$T/changed-430.txt")"
assert_eq "#430 shape is partial" "partial" "$(field "$out" coverage)"
assert_eq "#430 shape names tasks 2 and 3" "2,3" "$(field "$out" missing-tasks)"
assert_eq "partial has no reason" "" "$(field "$out" reason)"
assert_eq "output is exactly four lines" "4" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"

section "the #167 shape: 8 tasks planned, 3 landed"

# game-rhyflitzer #167 ran before this grading existed (#473) and reported
# Outcome: success with tasks 4-8 missing. The pin keeps that run's shape —
# a long plan, a prefix of it landed — graded partial, with the rest named.
{
  printf 'Editor phase 2.\n\n## Implementation Plan\n\n'
  for n in 1 2 3 4 5 6 7 8; do
    # shellcheck disable=SC2016  # literal backticks, not a command substitution
    printf '### Task %s: step %s\n\n**Files:**\n- Create: `src/t%s.js`\n\n' "$n" "$n" "$n"
  done
} > "$T/body-167.md"
printf 'src/t1.js\nsrc/t2.js\nsrc/t3.js\n' > "$T/changed-167.txt"
out="$(grade "$T/body-167.md" "$T/changed-167.txt")"
assert_eq "#167 shape is partial" "partial" "$(field "$out" coverage)"
assert_eq "#167 shape names tasks 4-8" "4,5,6,7,8" "$(field "$out" missing-tasks)"

section "every task landed"

printf 'scripts/parse.sh\n.github/workflows/agent-implement.yml\ndocs/DESIGN.md\n' > "$T/changed-all.txt"
out="$(grade "$T/body-430.md" "$T/changed-all.txt")"
assert_eq "all tasks landed is complete" "complete" "$(field "$out" coverage)"
assert_eq "complete has no missing tasks" "" "$(field "$out" missing-tasks)"

section "a PR with no changed files"

: > "$T/changed-none.txt"
out="$(grade "$T/body-430.md" "$T/changed-none.txt")"
assert_eq "no changed files is partial, not unverifiable" "partial" "$(field "$out" coverage)"
assert_eq "no changed files names every task" "1,2,3" "$(field "$out" missing-tasks)"

section "a task whose only file is shared with a landed task"

cat > "$T/body-shared.md" <<'EOF'
## Implementation Plan

### Task 1: Code

**Files:**
- Modify: `scripts/a.sh`
- Test: `tests/run-a-tests.sh`

### Task 2: More tests

**Files:**
- Test: `tests/run-a-tests.sh`
EOF
printf 'scripts/a.sh\ntests/run-a-tests.sh\n' > "$T/changed-shared.txt"
out="$(grade "$T/body-shared.md" "$T/changed-shared.txt")"
assert_eq "a shared-file task counts as landed" "complete" "$(field "$out" coverage)"

section "unverifiable plans"

printf 'Just a description, no plan.\n\n## Acceptance Criteria\n\n- [ ] works\n' > "$T/body-no-plan.md"
out="$(grade "$T/body-no-plan.md" "$T/changed-all.txt")"
assert_eq "no plan is unverifiable" "unverifiable" "$(field "$out" coverage)"
assert_eq "no plan reason" "no-plan" "$(field "$out" reason)"

printf '## Implementation Plan\n\nDo the thing in scripts/a.sh.\n' > "$T/body-no-tasks.md"
out="$(grade "$T/body-no-tasks.md" "$T/changed-all.txt")"
assert_eq "no task headings is unverifiable" "unverifiable" "$(field "$out" coverage)"
assert_eq "no task headings reason" "no-tasks" "$(field "$out" reason)"

cat > "$T/body-task-without-files.md" <<'EOF'
## Implementation Plan

### Task 1: Code

**Files:**
- Modify: `scripts/a.sh`

### Task 2: Think about it

Consider the options.
EOF
out="$(grade "$T/body-task-without-files.md" "$T/changed-shared.txt")"
assert_eq "a task with no files is unverifiable" "unverifiable" "$(field "$out" coverage)"
assert_eq "it names the task" "task-without-files:2" "$(field "$out" reason)"

section "format: h2 tasks, line ranges, fences, plan-level h2 headings"

cat > "$T/body-format.md" <<'EOF'
## Implementation Plan

# Some Feature Implementation Plan

## Global Constraints

- none

## Review Focus

1. fences

---

## Task 1: Edit b

**Files:**
- Modify: `scripts/b.sh:10-20` and `:30`

````markdown
```bash
echo inner fence
```
### Task 9: inside a fence, not a task
- Create: `scripts/ghost.sh`
````

```
[ full listing in the committed plan file — see the note at the top ]
```

### Task 2: Edit c

**Files:**
- Test: `tests/run-c-tests.sh:5`

## Spec

- Create: `docs/not-a-task-file.md`
EOF
printf 'scripts/b.sh\ntests/run-c-tests.sh\n' > "$T/changed-format.txt"
out="$(grade "$T/body-format.md" "$T/changed-format.txt")"
assert_eq "h2 tasks, line ranges and fences parse" "complete" "$(field "$out" coverage)"
printf 'scripts/b.sh\n' > "$T/changed-format-partial.txt"
out="$(grade "$T/body-format.md" "$T/changed-format-partial.txt")"
assert_eq "the fenced Task 9 is not counted" "2" "$(field "$out" missing-tasks)"

section "format: inline **Files:** line (game-rhyflitzer #454 plan)"

cat > "$T/body-inline.md" <<'EOF'
## Implementation Plan

## Global constraints

- Run one test at a time.

## Task 1: the failing test (the test is the spec)

**Files:** modify `tests/test_hideout.py` (add one test after `test_floor_lid_hall_and_lift`, which ends at line 110).

## Task 2: separate the disc from the strip

**Files:** modify `game.js` (line 1987, the `disc(...)` call in `hideoutBuild`).

## Task 3: CHANGELOG and commit

**Files:** Modify `CHANGELOG.md` and create `docs/notes/flicker.md` (under `## [Unreleased]`).

## Verification summary

Nothing here.
EOF
printf 'tests/test_hideout.py\ngame.js\nCHANGELOG.md\n' > "$T/changed-inline.txt"
out="$(grade "$T/body-inline.md" "$T/changed-inline.txt")"
assert_eq "inline Files lines grade complete" "complete" "$(field "$out" coverage)"
assert_eq "inline Files lines have no reason" "" "$(field "$out" reason)"
printf 'tests/test_hideout.py\ngame.js\n' > "$T/changed-inline-partial.txt"
out="$(grade "$T/body-inline.md" "$T/changed-inline-partial.txt")"
assert_eq "inline Files: a missing task is still caught" "partial" "$(field "$out" coverage)"
assert_eq "inline Files: names the missing task" "3" "$(field "$out" missing-tasks)"
printf 'docs/notes/flicker.md\ntests/test_hideout.py\ngame.js\n' > "$T/changed-inline-second.txt"
out="$(grade "$T/body-inline.md" "$T/changed-inline-second.txt")"
assert_eq "inline Files: every path on the line counts" "complete" "$(field "$out" coverage)"

section "format: inline **Files:** line without a verb (game-rhyflitzer #449/#147 plans)"

cat > "$T/body-bare.md" <<'EOF'
## Implementation Plan

### Task 1: String (TDD, node)

**Files:** `strings.js`, `tests/debug.test.mjs`

### Task 2: the main cut runs out too

**Files:** `game.js` (import on line 6; `makeCut`, `game.js:899`), `tests/test_underpass.py` (new test)

### Task 3: changelog

**Files:** `CHANGELOG.md`
EOF
printf 'strings.js\ngame.js\nCHANGELOG.md\n' > "$T/changed-bare.txt"
out="$(grade "$T/body-bare.md" "$T/changed-bare.txt")"
assert_eq "bare Files lines grade complete" "complete" "$(field "$out" coverage)"
printf 'strings.js\ngame.js\n' > "$T/changed-bare-partial.txt"
out="$(grade "$T/body-bare.md" "$T/changed-bare-partial.txt")"
assert_eq "bare Files: a missing task is still caught" "partial" "$(field "$out" coverage)"
assert_eq "bare Files: names the missing task" "3" "$(field "$out" missing-tasks)"
printf 'tests/test_underpass.py\nstrings.js\nCHANGELOG.md\n' > "$T/changed-bare-range.txt"
out="$(grade "$T/body-bare.md" "$T/changed-bare-range.txt")"
assert_eq "bare Files: a later path on the line counts" "complete" "$(field "$out" coverage)"

section "per-task grading (#457 review)"

cat > "$T/body-mixed.md" <<'EOF'
## Implementation Plan (revised)

### Task 1: Code

**Files:**
- Modify: `scripts/a.sh` — see `gates` for context

### Task 2: Rename

**Files:**
- Rename: `scripts/old.sh` → `scripts/new.sh`

### Task 3: Final sweep

**Files:** none created; fixes only if the sweep finds something.

### Task 4: Think

Consider the options.
EOF

printf 'scripts/a.sh\nscripts/new.sh\nscripts/old.sh\n' > "$T/changed-mixed-landed.txt"
out="$(grade "$T/body-mixed.md" "$T/changed-mixed-landed.txt")"
assert_eq "a heading with a suffix still opens the plan" "unverifiable" "$(field "$out" coverage)"
assert_eq "only the task with no Files block is unparsed" "4" "$(field "$out" unparsed-tasks)"
assert_eq "the unparsed task is the reason" "task-without-files:4" "$(field "$out" reason)"

printf 'scripts/new.sh\ngates\n' > "$T/changed-mixed-missing.txt"
out="$(grade "$T/body-mixed.md" "$T/changed-mixed-missing.txt")"
assert_eq "a missing task still grades partial next to an unparsed one" "partial" "$(field "$out" coverage)"
assert_eq "a prose token is not a planned file" "1" "$(field "$out" missing-tasks)"
assert_eq "partial still reports the unparsed task" "4" "$(field "$out" unparsed-tasks)"

cat > "$T/body-none.md" <<'EOF'
## Implementation Plan

### Task 1: Code

**Files:**
- Modify: `scripts/a.sh`

### Task 2: Final sweep

**Files:** none
EOF
out="$(grade "$T/body-none.md" "$T/changed-shared.txt")"
assert_eq "an explicit Files: none task is skipped, not unverifiable" "complete" "$(field "$out" coverage)"

printf '## Implementation Plan\n\n### Task 1: Sweep\n\n**Files:** none\n' > "$T/body-only-none.md"
out="$(grade "$T/body-only-none.md" "$T/changed-shared.txt")"
assert_eq "a plan of only Files: none tasks is unverifiable" "unverifiable" "$(field "$out" coverage)"
assert_eq "it says there was nothing to grade" "no-gradable-tasks" "$(field "$out" reason)"

section "the repo's realistic enriched body (tests/fixtures/issue-body-large-plan.md)"

out="$(grade "$ROOT/tests/fixtures/issue-body-large-plan.md" "$T/changed-none.txt")"
assert_eq "the large plan parses every task" "" "$(field "$out" unparsed-tasks)"
assert_eq "the large plan with nothing changed is partial" "partial" "$(field "$out" coverage)"
assert_eq "its Files: none sweep task is not counted missing" "1,2,3,4,5,6,7" "$(field "$out" missing-tasks)"

section "usage"

rc=0; ISSUE_BODY_FILE='' CHANGED_FILES_FILE="$T/changed-all.txt" bash "$CHECK" >/dev/null 2>&1 || rc=$?
assert_eq "unset ISSUE_BODY_FILE exits 2" "2" "$rc"
rc=0; ISSUE_BODY_FILE="$T/body-430.md" CHANGED_FILES_FILE="$T/nope.txt" bash "$CHECK" >/dev/null 2>&1 || rc=$?
assert_eq "unreadable CHANGED_FILES_FILE exits 2" "2" "$rc"

section "plan-coverage-step.sh (gh mocked)"

STEP="$ROOT/scripts/plan-coverage-step.sh"
export PATH="$ROOT/tests/mocks:$PATH"
export GH_MOCK_LOG="$T/gh.log"

# The mock ignores --jq and serves the fixture verbatim, so the files fixture is
# the post-jq shape: one path per line.
printf 'issue view\t%s\n' "$T/body-430.md" > "$T/step.map"
printf 'pulls/7/files\t%s\n' "$T/changed-430.txt" >> "$T/step.map"

: > "$GH_MOCK_LOG"
out="$(GH_MOCK_STDOUT_MAP="$T/step.map" GITHUB_OUTPUT="$T/out1" \
  REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=7 bash "$STEP"; cat "$T/out1")"
assert_eq "the step writes the grade" "partial" "$(field "$out" coverage)"
assert_eq "the step writes the missing tasks" "2,3" "$(field "$out" missing-tasks)"
case "$(cat "$GH_MOCK_LOG")" in
  *"api --paginate repos/o/r/pulls/7/files"*"previous_filename"*)
    pass "changed files are paginated and include rename sources" ;;
  *) fail "changed files are paginated and include rename sources" "$(cat "$GH_MOCK_LOG")" ;;
esac

printf 'pulls/7/files\n' > "$T/step-fail.map"
rc=0
out="$(GH_MOCK_STDOUT_MAP="$T/step.map" GH_MOCK_FAIL_MAP="$T/step-fail.map" GITHUB_OUTPUT="$T/out2" \
  REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=7 bash "$STEP")" || rc=$?
assert_eq "a failed fetch still exits 0" "0" "$rc"
out="$(cat "$T/out2")"
assert_eq "a failed fetch is unverifiable" "unverifiable" "$(field "$out" coverage)"
assert_eq "a failed fetch says why" "fetch-failed" "$(field "$out" reason)"

printf 'issue view\n' > "$T/step-fail-body.map"
out="$(GH_MOCK_STDOUT_MAP="$T/step.map" GH_MOCK_FAIL_MAP="$T/step-fail-body.map" GITHUB_OUTPUT="$T/out3" \
  REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=7 bash "$STEP"; cat "$T/out3")"
assert_eq "a failed body fetch is unverifiable, never complete" "unverifiable" "$(field "$out" coverage)"

# #457 review: verify-or-recover-pr.sh can report pr-present=true with an
# empty pr-number; that must grade, not fail the implement job.
rc=0
GH_MOCK_STDOUT_MAP="$T/step.map" GITHUB_OUTPUT="$T/out4" \
  REPO=o/r ISSUE_NUMBER=42 PR_NUMBER='' bash "$STEP" >/dev/null 2>&1 || rc=$?
assert_eq "an empty PR_NUMBER exits 0" "0" "$rc"
out="$(cat "$T/out4")"
assert_eq "an empty PR_NUMBER is unverifiable" "unverifiable" "$(field "$out" coverage)"
assert_eq "an empty PR_NUMBER says why" "no-pr-number" "$(field "$out" reason)"

printf 'pulls/7/files\tHTTP 403: Resource not accessible by integration\n' > "$T/step-fail-403.map"
err="$(GH_MOCK_STDOUT_MAP="$T/step.map" GH_MOCK_FAIL_MAP="$T/step-fail-403.map" GITHUB_OUTPUT="$T/out5" \
  REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=7 bash "$STEP" 2>&1 >/dev/null)"
case "$err" in
  *"HTTP 403: Resource not accessible by integration"*) pass "a failed fetch logs gh's own error" ;;
  *) fail "a failed fetch logs gh's own error" "stderr was: $err" ;;
esac

section "plan-coverage-step.sh reads the PR body of a complete grade (#775)"

printf 'issue view\t%s\n' "$T/body-430.md" > "$T/step-body.map"
printf 'pulls/7/files\t%s\n' "$T/changed-all.txt" >> "$T/step-body.map"
printf 'pr view\t%s\n' "$T/pr-body.md" >> "$T/step-body.map"

# step_grade <name> [VAR=value ...] — the step's outputs for that PR body
step_grade() {
  local name="$1"; shift
  env GH_MOCK_STDOUT_MAP="$T/step-body.map" GITHUB_OUTPUT="$T/out-$name" \
    REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=7 "$@" bash "$STEP" >/dev/null 2>&1 || true
  cat "$T/out-$name"
}

printf -- '- [x] Task 1: parser\n- [ ] Task 2: workflow\n' > "$T/pr-body.md"
out="$(step_grade remaining)"
assert_eq "a remaining task downgrades complete to partial" "partial" "$(field "$out" coverage)"
assert_eq "it names the remaining task" "2" "$(field "$out" missing-tasks)"
assert_eq "it says where that came from" "pr-body-remaining" "$(field "$out" reason)"
assert_eq "still the four keys" "4" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"

printf -- '- [x] Task 1\n- [x] Task 2\n- [x] Task 3\n\nRemaining: none\n' > "$T/pr-body.md"
assert_eq "a finished body stays complete" "complete" "$(field "$(step_grade finished)" coverage)"
: > "$T/pr-body.md"
assert_eq "an empty body stays complete" "complete" "$(field "$(step_grade empty)" coverage)"

printf 'pr view\n' > "$T/step-fail-pr.map"
out="$(step_grade pr-fail GH_MOCK_FAIL_MAP="$T/step-fail-pr.map")"
assert_eq "a failed PR body fetch is unverifiable" "unverifiable" "$(field "$out" coverage)"
assert_eq "a failed PR body fetch says why" "fetch-failed" "$(field "$out" reason)"

# A grade that is already partial does not need the PR body, so a failed fetch
# must not soften it.
out="$(step_grade partial-fail GH_MOCK_STDOUT_MAP="$T/step.map" GH_MOCK_FAIL_MAP="$T/step-fail-pr.map")"
assert_eq "an already partial grade is left alone" "partial 2,3" \
  "$(field "$out" coverage) $(field "$out" missing-tasks)"

section "check-pr-remaining-tasks.sh (#775)"

REMAINING="$ROOT/scripts/check-pr-remaining-tasks.sh"
# remains <name> <expected> <body>
remains() {
  printf '%b' "$3" > "$T/pr.md"
  assert_eq "$1" "$2" "$(PR_BODY_FILE="$T/pr.md" bash "$REMAINING" 2>&1 || true)"
}
remains "an unchecked task box" "2" '- [x] Task 1: prompt\n- [ ] Task 2: detector\n'
remains "a bold task label" "2" '* [ ] **Task 2** — detector\n'
remains "list items under a Remaining heading" "2,3" \
  '## Remaining\n- Task 2 — wiring\n- Task 3\n## Testing\n- Task 1 tested\n'
remains "a bold heading" "4" '**Not yet done:**\n- Task 4\n'
remains "a Remaining tasks heading" "4" '### Remaining tasks\n\n1. Task 4\n'
remains "a status after the label" "2" 'Task 2: not started\n'
remains "statuses after the titles" "3,4" 'Task 3 (docs) — not started\nTask 4 — wiring: pending\n'
remains "a status table" "2" '| Task | Status |\n|---|---|\n| Task 1 | done |\n| Task 2 | not started |\n'
remains "an inline Remaining label" "2,3" '**Remaining:** Task 2, Task 3\n'
remains "a plural list" "2,3" 'Remaining: Tasks 2 and 3\n'
remains "numbers are sorted and unique" "2,10" '- [ ] Task 10\n- [ ] Task 2\n- [ ] Task 2\n'
remains "CRLF line ends" "2" '## Remaining\r\n- Task 2\r\n'

# shellcheck disable=SC2016  # Markdown backticks, not command substitutions
{
remains "Remaining: none" "" 'Remaining: none\n- [x] Task 1\n- [x] Task 2\n'
remains "an unchecked testing item without a task" "" '## Testing\n- [ ] manual playtest owed\n'
remains "a testing item that mentions a task" "" '- [ ] play the level from Task 3 on a phone\n'
remains "Remaining risks" "" '## Remaining risks\nNone.\n- Task 2 changes a public input\n'
remains "a checked task under Remaining" "" '## Remaining\n- [x] Task 2\n'
remains "None. under a Remaining heading" "" '## Remaining tasks\n\nNone.\n\n- Task 1: parser\n- Task 2: workflow\n'
remains "a None item under a Remaining heading" "" '**Remaining:**\n- none\n\nDone:\n- Task 1\n'
remains "an HTML comment" "" '<!-- - [ ] Task 2 -->\n- [x] Task 1\n'
remains "a multi-line HTML comment" "3" '<!--\n- [ ] Task 2\n-->\n- [ ] Task 3\n'
remains "a done table row" "" '| Task 2 | done |\n'
remains "an example in a code fence" "" '```\n- [ ] Task 2\n```\n'
# Lines from real, finished pipeline PRs.
remains "a title that contains pending" "" '- [x] Task 2 — retry-pending guard, `EvaluateRetry`, `Redispatch` label swap\n'
remains "an unboxed title that contains pending" "" '- Task 2 — retry-pending guard\n- Task 3 — retry-pending\n'
remains "a test name that contains Pending" "" "**RED** (Task 2) — \`go test -run 'Redispatch|RetryPending'\`\n"
remains "a TODO.md in the title" "" '- **Task 3 — documentation.** `docs/cockpit.md`, `CHANGELOG.md`, `TODO.md`.\n'
remains "an empty body" "" ''
}
rc=0; PR_BODY_FILE='' bash "$REMAINING" >/dev/null 2>&1 || rc=$?
assert_eq "unset PR_BODY_FILE exits 2" "2" "$rc"

section "workflow wiring"

WF="$ROOT/.github/workflows/agent-implement.yml"
coverage_step="$(awk '/- name: Check plan coverage/{on=1;print;next} on&&/^      - name: /{exit} on' "$WF")"
if grep -q 'continue-on-error: true' <<< "$coverage_step"; then
  pass "the coverage step can never fail the implement job"
else
  fail "the coverage step can never fail the implement job"
fi
if grep -q 'run: bash .claude-pipeline/scripts/plan-coverage-step.sh' "$WF"; then
  pass "the implement job runs the coverage step"
else
  fail "the implement job runs the coverage step"
fi
if grep -qE '^ +plan-coverage: +\$\{\{ steps\.plan_coverage\.outputs\.coverage \}\}' "$WF"; then
  pass "the implement gate exports plan-coverage"
else
  fail "the implement gate exports plan-coverage"
fi
if grep -qF "&& (inputs.dry-run || needs.implement_gate.outputs.plan-coverage == 'complete')" "$WF"; then
  pass "AI-merge requires complete coverage outside dry-run"
else
  fail "AI-merge requires complete coverage outside dry-run"
fi
# shellcheck disable=SC2016  # the ${{ }} is GitHub Actions expression syntax
# being searched for literally in the workflow, not a shell expansion.
if grep -qF 'PLAN_COVERAGE: ${{ steps.plan_coverage.outputs.coverage }}' "$WF"; then
  pass "the run report receives the coverage grade"
else
  fail "the run report receives the coverage grade"
fi

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
