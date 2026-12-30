#!/usr/bin/env bash
#
# run-plan-size-tests.sh — Layer-1 tests for scripts/lib/plan-size.sh and the
# command text that uses it (#694): /enrich Step 5.6 sizes the plan, Step 6
# writes exactly one size label, headless mode escalates size:l, and
# ensure-issue-labels.sh creates the three labels.
#
# Fixture plans are built with printf and a "$h" heading prefix, never as
# literal heading lines: classify-turns.sh counts task headings anywhere in an
# issue body, and this file's content is quoted in #694's plan.
#
# Usage: tests/run-plan-size-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
# shellcheck disable=SC2016  # backticks and $vars in single quotes are literal text
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/plan-size.sh"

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
assert_has() {
  if [[ "$3" == *"$2"* ]]; then pass "$1"; else fail "$1" "missing: $2 | in: $3"; fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# shellcheck source=../scripts/lib/plan-size.sh
source "$LIB"

h='###'
h2='##'

# plan_with <tasks> <files> — a plan with N task headings and M distinct files.
plan_with() {
  local tasks="$1" files="$2" i
  printf '# Plan\n\n'
  for (( i = 1; i <= tasks; i++ )); do
    printf '%s Task %d: step %d\n\n**Files:**\n' "$h" "$i" "$i"
    if (( i == 1 )); then
      local j
      for (( j = 1; j <= files; j++ )); do
        printf -- '- Modify: `scripts/f%d.sh`\n' "$j"
      done
    fi
    printf '\n'
  done
}

section "plan_task_count"

assert_eq "counts h3 task headings" "3" "$(plan_with 3 1 | plan_task_count)"
assert_eq "counts h2 task headings too" "2" "$(printf '%s Task 1: a\n%s Task 2: b\n' "$h2" "$h2" | plan_task_count)"
assert_eq "an empty plan has 0 tasks" "0" "$(plan_task_count < /dev/null)"
assert_eq "a task heading inside a fence is not counted" "1" \
  "$(printf '%s Task 1: real\n```markdown\n%s Task 2: example\n```\n' "$h" "$h" | plan_task_count)"
assert_eq "h4 and un-numbered headings are not tasks" "0" \
  "$(printf '####%s Task 1: deep\n%s Task list\n' '' "$h" | plan_task_count)"

section "plan_file_count"

assert_eq "counts distinct files" "4" "$(plan_with 1 4 | plan_file_count)"
assert_eq "Create, Modify, Delete, Rename and Test lines all count" "6" "$(printf '%s\n' \
  '- Create: `a/one.sh`' '- Modify: `a/two.sh`' '- Delete: `a/three.sh`' \
  '- Rename: `a/four.sh` → `a/five.sh`' '- Test: `tests/six.sh`' | plan_file_count)"
assert_eq "the same file on two lines counts once, line suffixes stripped" "1" "$(printf '%s\n' \
  '- Modify: `scripts/x.sh:10-30`' '- Modify: `scripts/x.sh` (header)' | plan_file_count)"
assert_eq "trailing commentary and non-path tokens do not count" "1" "$(printf '%s\n' \
  '- Modify: `scripts/x.sh` (after `HAS_PLAN=`) — see `docs/other.md`' | plan_file_count)"
assert_eq "a file line inside a fence does not count" "1" "$(printf '%s\n' \
  '- Create: `real.sh`' '```markdown' '- Create: `example.sh`' '```' | plan_file_count)"
assert_eq "a file line without backticks is read whole" "1" \
  "$(printf '%s\n' '- Create: scripts/plain.sh' | plan_file_count)"
assert_eq "an empty plan has 0 files" "0" "$(plan_file_count < /dev/null)"

# files_in <want> <label> <line>... — the plan made of these lines counts <want> files.
files_in() {
  local want="$1" label="$2"
  shift 2
  assert_eq "$label" "$want" "$(printf '%s\n' "$@" | plan_file_count)"
}

files_in 3 "bare bullets under a Files line count" \
  '**Files:**' '- `a/one.sh`' '- `a/two.sh:3-9` (new)' '- a/three.sh'
files_in 2 "a blank line between the Files line and its list is fine" \
  '**Files:**' '' '- `a/one.sh`' '- `a/two.sh`'
files_in 2 "backticked paths on the Files line count, other tokens do not" \
  '**Files:** `a/one.sh` (`some_function`), `two.md`'
files_in 1 "a Files label with a parenthetical counts" '**Files (per concept):** `a/one.sh`'
files_in 0 "a none line that mentions a path counts 0" '**Files:** none (see `a/one.sh`)'
files_in 1 "the block ends at a blank line after the list" \
  '**Files:**' '- `a/one.sh`' '' '- `not/listed.sh`'
files_in 1 "the block ends at a heading" \
  '**Files:**' '- `a/one.sh`' "$h Notes" '- `not/listed.sh`'
files_in 1 "the block ends at a checkbox step" \
  '**Files:**' '- `a/one.sh`' '- [ ] `not/listed.sh`' '- `not/either.sh`'
files_in 1 "steps after a one-line Files entry do not count" \
  '**Files:** `a/one.sh`' '' '- [ ] **Step 1:** run `tests/x.sh`' '- `not/listed.sh`'
files_in 2 "read-only and prose bullets are skipped without ending the block" \
  '**Files:**' '- `a/one.sh`' '- Read: `r/no.sh`' '- **Do not modify:** `n/no.sh`' \
  '- source `lib/no.sh` first' '- `a/two.sh`'
files_in 1 "a write verb with a parenthetical counts inside the block" \
  '**Files:**' '- Modify (docs only): `a/one.md`'
files_in 1 "the same path in a Files list and on a Modify line counts once" \
  '**Files:** `a/one.sh`' '' '- Modify: `a/one.sh:10`'
files_in 1 "a Files block inside a fence does not count" \
  '**Files:** `a/one.sh`' '```markdown' '**Files:**' '- `b/two.sh`' '```'
files_in 1 "an unquoted path on the Files line counts" '**Files:** a/one.sh'
files_in 1 "paths nested under a Read bullet do not count" \
  '**Files:**' '- Read:' '  - `r/no.sh`' '- `a/one.sh`'

section "plan_size_for"

assert_eq "2 tasks, 5 files → s" "s" "$(plan_size_for 2 5)"
assert_eq "2 tasks, 6 files → m" "m" "$(plan_size_for 2 6)"
assert_eq "3 tasks, 1 file → m" "m" "$(plan_size_for 3 1)"
assert_eq "7 tasks, 29 files → m" "m" "$(plan_size_for 7 29)"
assert_eq "8 tasks → l" "l" "$(plan_size_for 8 1)"
assert_eq "30 files → l" "l" "$(plan_size_for 1 30)"

# An empty count is the fail-open case: bash arithmetic reads it as 0, which
# satisfies the s rule, so an unmeasured plan would be labelled size:s.
refuses_counts() {
  local label="$1" out
  if out="$(plan_size_for "$2" "$3" 2>&1)"; then
    fail "$label" "got: $out"
  else
    pass "$label"
  fi
}
refuses_counts "an empty task count is refused, not read as 0" "" "3"
refuses_counts "an empty file count is refused, not read as 0" "4" ""
refuses_counts "two empty counts are refused" "" ""
refuses_counts "a non-numeric count is refused" "x" "3"
if out="$(plan_size_for 2>&1)"; then
  fail "a call with no counts is refused" "got: $out"
else
  pass "a call with no counts is refused"
fi

section "size from fixture plans"

for spec in "1 3 s" "4 10 m" "9 4 l" "2 31 l"; do
  IFS=' ' read -r t f want <<< "$spec"
  plan_with "$t" "$f" > "$WORK/plan.md"
  got="$(plan_size_for "$(plan_task_count < "$WORK/plan.md")" "$(plan_file_count < "$WORK/plan.md")")"
  assert_eq "plan with $t tasks and $f files → $want" "$want" "$got"
done

{
  printf '%s Task 1: a\n\n**Files:**\n' "$h"
  for (( i = 1; i <= 30; i++ )); do printf -- '- `scripts/f%d.sh`\n' "$i"; done
  printf '\n%s Task 2: b\n\n**Files:** none (verification only)\n' "$h"
} > "$WORK/plan.md"
assert_eq "2 tasks with 30 paths under a Files line → l" "l" \
  "$(plan_size_for "$(plan_task_count < "$WORK/plan.md")" "$(plan_file_count < "$WORK/plan.md")")"

section "label colours and descriptions"

for s in s m l; do
  if [[ "$(size_label_color "$s")" =~ ^[0-9A-F]{6}$ ]]; then
    pass "size:$s has a hex colour"
  else
    fail "size:$s has a hex colour" "$(size_label_color "$s")"
  fi
  assert_has "size:$s description names /enrich" "(set by /enrich)" "$(size_label_desc "$s")"
done
if size_label_color xl >/dev/null 2>&1; then
  fail "an unknown size is refused"
else
  pass "an unknown size is refused"
fi

# --- ensure-issue-labels.sh -------------------------------------------------

LABELS="$ROOT/scripts/ensure-issue-labels.sh"

section "ensure-issue-labels creates the size labels"

d="$WORK/labels"; mkdir -p "$d"
env PATH="$ROOT/tests/mocks:$PATH" GH_MOCK_LOG="$d/gh" REPO=owner/repo \
  bash "$LABELS" >/dev/null 2>&1 || true
for s in s m l; do
  line="$(grep "label create size:$s " "$d/gh" || true)"
  assert_has "size:$s is created" "label create size:$s" "$line"
  assert_has "size:$s uses the library colour" "--color $(size_label_color "$s")" "$line"
  assert_has "size:$s uses the library description" "$(size_label_desc "$s")" "$line"
done

# --- the /enrich fences -----------------------------------------------------

WORKFLOWS_LIB="$ROOT/scripts/lib/plan-workflows.sh"
ENRICH="$ROOT/commands/enrich.md"

# first_fence <file> <heading> — the first ```bash fence under the heading whose
# text starts with <heading> (any level), up to the next heading of the same or
# higher level.
first_fence() {
  awk -v want="$2" '
    /^##+ / {
      level = match($0, /[^#]/) - 1
      if (on && level <= onlevel) exit
      if (index($0, substr($0, 1, level) " " want) == 1) { on = 1; onlevel = level }
    }
    on && /^```bash$/ { code = 1; next }
    code && /^```$/ { exit }
    code && on { print }
  ' "$1"
}

mkdir -p "$WORK/home/.claude/scripts/lib"
cp "$LIB" "$WORK/home/.claude/scripts/lib/plan-size.sh"
cp "$WORKFLOWS_LIB" "$WORK/home/.claude/scripts/lib/plan-workflows.sh"
cp "$ROOT/scripts/lib/gh-retry.sh" "$WORK/home/.claude/scripts/lib/gh-retry.sh"

# run_fence <fence> <dir> [<plan-file>] — run a doc fence the way /enrich does,
# with `gh` replaced by the logging mock.
run_fence() {
  local fence="$1" dir="$2" plan="${3:-}"
  ( cd "$dir" \
    && env HOME="$WORK/home" PATH="$ROOT/tests/mocks:$PATH" GH_MOCK_LOG="$dir/gh.log" ISSUE=694 \
      bash -c "$(printf '%s\n' "$fence" | sed "s#<plan-file>#$plan#g")" 2>&1 )
}

section "/enrich Step 5.6 measures the plan"

measure="$(first_fence "$ENRICH" "Step 5.6")"
assert_has "Step 5.6 has a bash fence that sources plan-size.sh" 'plan-size.sh' "$measure"
for spec in "1 3 s" "4 10 m" "9 4 l"; do
  IFS=' ' read -r t f want <<< "$spec"
  dir="$WORK/measure-$want"; mkdir -p "$dir"
  plan_with "$t" "$f" > "$dir/plan.md"
  run_fence "$measure" "$dir" "$dir/plan.md" >/dev/null
  assert_eq "Step 5.6 writes plan-size.txt for a $want plan" \
    "size=$want tasks=$t files=$f" "$(cat "$dir/plan-size.txt" 2>/dev/null || true)"
done

# The fail-open case the guard exists for: with no plan to read, empty counts
# must not become `size=s`, which is the one size that never triggers a split.
dir="$WORK/measure-missing"; mkdir -p "$dir"
if run_fence "$measure" "$dir" "$dir/nonexistent-plan.md" >/dev/null; then
  fail "Step 5.6 stops when the plan file is missing"
else
  pass "Step 5.6 stops when the plan file is missing"
fi
assert_eq "a missing plan file writes no plan-size.txt" "" \
  "$(cat "$dir/plan-size.txt" 2>/dev/null || true)"

dir="$WORK/measure-empty"; mkdir -p "$dir"
: > "$dir/plan.md"
if run_fence "$measure" "$dir" "$dir/plan.md" >/dev/null; then
  fail "Step 5.6 stops on a plan measuring 0 tasks and 0 files"
else
  pass "Step 5.6 stops on a plan measuring 0 tasks and 0 files"
fi
assert_eq "an unmeasurable plan writes no plan-size.txt" "" \
  "$(cat "$dir/plan-size.txt" 2>/dev/null || true)"

# File lines but no task headings: the headings are in a format the counter
# does not read, so the 0 is a broken measurement, not a tiny plan.
dir="$WORK/measure-no-tasks"; mkdir -p "$dir"
printf '%s\n' '# Plan' '' '- Modify: `scripts/a.sh`' '- Modify: `scripts/b.sh`' > "$dir/plan.md"
if run_fence "$measure" "$dir" "$dir/plan.md" >/dev/null; then
  fail "Step 5.6 stops on a plan measuring 0 tasks"
else
  pass "Step 5.6 stops on a plan measuring 0 tasks"
fi
assert_eq "a plan with 0 tasks writes no plan-size.txt" "" \
  "$(cat "$dir/plan-size.txt" 2>/dev/null || true)"

section "/enrich Step 6 writes exactly one size label"

write_label="$(first_fence "$ENRICH" "Write the size label")"
dir="$WORK/label-m"; mkdir -p "$dir"
printf 'size=m tasks=4 files=10\n' > "$dir/plan-size.txt"
run_fence "$write_label" "$dir" >/dev/null || true
log="$(cat "$dir/gh.log" 2>/dev/null || true)"
assert_has "the edit adds size:m and removes the other two" \
  'issue edit 694 --add-label size:m --remove-label size:s,size:l' "$log"
create_l="$(grep -n 'label create size:l' "$dir/gh.log" | cut -d: -f1 || true)"
edit_n="$(grep -n 'issue edit' "$dir/gh.log" | cut -d: -f1 || true)"
if [[ -n "$create_l" && -n "$edit_n" ]] && (( create_l < edit_n )); then
  pass "the labels are created before the edit"
else
  fail "the labels are created before the edit" "create=$create_l edit=$edit_n"
fi

dir="$WORK/label-none"; mkdir -p "$dir"
if run_fence "$write_label" "$dir" >/dev/null; then
  fail "a missing plan-size.txt stops the label write"
else
  pass "a missing plan-size.txt stops the label write"
fi
assert_eq "a missing plan-size.txt makes no gh call" "" "$(cat "$dir/gh.log" 2>/dev/null || true)"

section "/enrich headless size:l posts the reason"

reason="$(first_fence "$ENRICH" '`size:l` under')"
dir="$WORK/reason"; mkdir -p "$dir"
printf 'size=l tasks=9 files=4\n' > "$dir/plan-size.txt"
run_fence "$reason" "$dir" >/dev/null || true
assert_has "the comment names the size and the counts" \
  'issue comment 694 --body ⚠️ size:l (9 tasks, 4 files)' "$(cat "$dir/gh.log" 2>/dev/null || true)"

dir="$WORK/reason-none"; mkdir -p "$dir"
if run_fence "$reason" "$dir" >/dev/null; then
  fail "a missing plan-size.txt stops the escalation comment"
else
  pass "a missing plan-size.txt stops the escalation comment"
fi
assert_eq "a missing plan-size.txt posts no comment" "" "$(cat "$dir/gh.log" 2>/dev/null || true)"

dir="$WORK/reason-malformed"; mkdir -p "$dir"
printf 'size=l tasks=nine files=4\n' > "$dir/plan-size.txt"
if run_fence "$reason" "$dir" >/dev/null; then
  fail "a malformed plan-size.txt stops the escalation comment"
else
  pass "a malformed plan-size.txt stops the escalation comment"
fi
assert_eq "a malformed plan-size.txt posts no comment" "" "$(cat "$dir/gh.log" 2>/dev/null || true)"

section "/enrich command text"

doc="$(cat "$ENRICH")"
headless="$(awk '/^## Headless mode$/{on=1; print; next} on && /^## /{exit} on{print}' "$ENRICH")"
policy="$(awk '/^### Accept-low policy$/{on=1; print; next} on && /^### /{exit} on{print}' <<< "$headless")"
assert_has "headless mode lists size:l as a trigger" '- **a `size:l` plan**' "$headless"
assert_has "the accept-low policy keeps size:l escalating" '`size:l` plan** (Step 5.6) still escalates' "$policy"
assert_has "a human-present size:l run proposes a split" 'Split into sub-issues (Recommended)' "$doc"
assert_has "split parts are chained with ADR-003 markers" '`Blocked by: #<number of part k-1>`' "$doc"
assert_has "split parts get their own enrichment" '--label needs-enrichment --body-file part-<k>.md' "$doc"
assert_has "the split captures each part's issue number" 'part_number=${url##*/}' "$doc"
assert_has "the split parent is labelled undispatchable" 'also label it `needs-human`' "$doc"
assert_has "quick mode lists the size:l split question as an exception" \
  '**A `size:l` plan**' "$(awk '/^## Quick mode$/{on=1; next} on && /^## /{exit} on{print}' "$ENRICH")"
assert_has "Step 5.6 documents the l threshold" '| `size:l` | 8 or more tasks, **or** 30 or more files |' "$doc"
assert_has "Step 5.6 documents the s threshold" '| `size:s` | at most 2 tasks **and** at most 5 files |' "$doc"
if [[ "$PLAN_SIZE_L_MIN_TASKS/$PLAN_SIZE_L_MIN_FILES/$PLAN_SIZE_S_MAX_TASKS/$PLAN_SIZE_S_MAX_FILES" == "8/30/2/5" ]]; then
  pass "the documented thresholds match the library"
else
  fail "the documented thresholds match the library"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'; printf '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
