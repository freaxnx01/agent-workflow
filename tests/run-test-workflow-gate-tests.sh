#!/usr/bin/env bash
#
# run-test-workflow-gate-tests.sh — Layer-1 tests for the completion gate of
# agent-implement.test.yml (#530).
#
# A cancelled call-* job leaves its verify-* job skipped, and a skipped job
# reads as a passing check. The gate turns that red; these tests pin the script
# that judges the results.
#
# Usage: tests/run-test-workflow-gate-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/check-needs-results.sh"
FX="$ROOT/tests/fixtures"

PASS=0
FAIL=0
FAIL_NAMES=()

if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
  C_GREEN=$'\033[32m'; C_RED=$'\033[31m'; C_DIM=$'\033[2m'; C_OFF=$'\033[0m'
else
  C_GREEN=''; C_RED=''; C_DIM=''; C_OFF=''
fi

section() { printf '\n%s── %s ──%s\n' "$C_DIM" "$1" "$C_OFF"; }
pass() { PASS=$((PASS + 1)); printf '  %s✓%s %s\n' "$C_GREEN" "$C_OFF" "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  %s✗%s %s\n' "$C_RED" "$C_OFF" "$1"
  [ $# -gt 1 ] && printf '      %s\n' "$2"
  return 0
}

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then pass "$name"
  else fail "$name" "expected: $expected | actual: $actual"; fi
}
assert_contains() {
  local haystack="$1" needle="$2" name="$3"
  if [[ "$haystack" == *"$needle"* ]]; then pass "$name"
  else fail "$name" "missing: $needle | actual: $haystack"; fi
}
assert_not_contains() {
  local haystack="$1" needle="$2" name="$3"
  if [[ "$haystack" != *"$needle"* ]]; then pass "$name"
  else fail "$name" "unexpectedly present: $needle"; fi
}

# Runs the script on a NEEDS_JSON value; leaves its exit code in RC, stdout in OUT.
run_gate() {
  RC=0
  OUT="$(NEEDS_JSON="$1" bash "$SCRIPT" 2>/dev/null)" || RC=$?
}

section "check-needs-results.sh (#530)"

run_gate "$(cat "$FX/needs-all-success.json")"
assert_eq "all succeeded → exit 0" 0 "$RC"
assert_contains "$OUT" 'all 2 jobs succeeded' "all succeeded → says how many"

run_gate "$(cat "$FX/needs-one-cancelled.json")"
assert_eq "one cancelled → exit 1" 1 "$RC"
assert_contains "$OUT" '::error::call-a result=cancelled' "names the cancelled call job"
assert_contains "$OUT" '::error::verify-a result=skipped' "names the verify job it skipped"

run_gate "$(cat "$FX/needs-one-skipped.json")"
assert_eq "one skipped → exit 1" 1 "$RC"
assert_contains "$OUT" '::error::verify-a result=skipped' "names the skipped job"
assert_not_contains "$OUT" 'call-a' "does not name the job that succeeded"

run_gate "$(cat "$FX/needs-mixed.json")"
assert_eq "several offenders → exit 1" 1 "$RC"
assert_eq "several offenders → one line each, sorted by job id" \
  $'::error::call-b result=failure\n::error::call-c result=cancelled\n::error::verify-b result=skipped' \
  "$OUT"

for bad in '{}' 'not json' '[]' ''; do
  run_gate "$bad"
  assert_eq "NEEDS_JSON='$bad' → exit 2" 2 "$RC"
done

RC=0
env -u NEEDS_JSON bash "$SCRIPT" >/dev/null 2>&1 || RC=$?
assert_eq "NEEDS_JSON unset → exit 2" 2 "$RC"

printf '\n%s─────%s\n' "$C_DIM" "$C_OFF"
printf '  %s%d passed%s' "$C_GREEN" "$PASS" "$C_OFF"
if [ "$FAIL" -gt 0 ]; then
  printf ', %s%d failed%s\n' "$C_RED" "$FAIL" "$C_OFF"
  printf '\nFailed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf '  - %s\n' "$n"; done
  exit 1
fi
printf '\n'
exit 0
