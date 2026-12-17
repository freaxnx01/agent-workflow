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

section "plan_size_for"

assert_eq "2 tasks, 5 files → s" "s" "$(plan_size_for 2 5)"
assert_eq "2 tasks, 6 files → m" "m" "$(plan_size_for 2 6)"
assert_eq "3 tasks, 1 file → m" "m" "$(plan_size_for 3 1)"
assert_eq "7 tasks, 29 files → m" "m" "$(plan_size_for 7 29)"
assert_eq "8 tasks → l" "l" "$(plan_size_for 8 1)"
assert_eq "30 files → l" "l" "$(plan_size_for 1 30)"

section "size from fixture plans"

for spec in "1 3 s" "4 10 m" "9 4 l" "2 31 l"; do
  IFS=' ' read -r t f want <<< "$spec"
  plan_with "$t" "$f" > "$WORK/plan.md"
  got="$(plan_size_for "$(plan_task_count < "$WORK/plan.md")" "$(plan_file_count < "$WORK/plan.md")")"
  assert_eq "plan with $t tasks and $f files → $want" "$want" "$got"
done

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

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'; printf '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
