#!/usr/bin/env bash
#
# run-test-workflow-gate-tests.sh — Layer-1 tests for the completion gate of
# agent-implement.test.yml (#530).
#
# A cancelled call-* job leaves its verify-* job skipped, and a skipped job
# reads as a passing check. The gate turns that red; these tests pin the script
# that judges the results, and that the gate waits for every job in the workflow.
#
# Usage: tests/run-test-workflow-gate-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/check-needs-results.sh"
FX="$ROOT/tests/fixtures"
TEST_WF="$ROOT/.github/workflows/agent-implement.test.yml"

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

section "agent-implement.test.yml — completion gate covers every job (#530)"

# Prints one line per way the workflow's gate is miswired, or `ok`. An explicit
# `ok`, so a crash (no PyYAML, unparsable file) cannot pass as "no problems".
gate_problems() {
  # shellcheck disable=SC2016  # ${{ }} is GitHub expression syntax inside Python
  python3 -c '
import sys, yaml
GATE = "all-scenarios-completed"
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
problems = []
if GATE not in jobs:
    sys.exit(print(f"job {GATE} not found"))
gate = jobs[GATE]
if gate.get("if") not in ("always()", "${{ always() }}"):
    problems.append("if is not always(): " + str(gate.get("if")))
needs, others = gate.get("needs") or [], [j for j in jobs if j != GATE]
if sorted(needs) != sorted(others):
    problems.append(f"needs mismatch: missing {sorted(set(others) - set(needs))}"
                    f" extra {sorted(set(needs) - set(others))}")
if not any((s.get("env") or {}).get("NEEDS_JSON") == "${{ toJSON(needs) }}"
           and "scripts/check-needs-results.sh" in s.get("run", "")
           for s in gate.get("steps") or []):
    problems.append("no step runs scripts/check-needs-results.sh on toJSON(needs)")
print("\n".join(problems) or "ok")
' "$1"
}

assert_eq "the gate is wired to every job in the workflow" "ok" "$(gate_problems "$TEST_WF")"

# The check above only shows that a sound file passes. Break copies of the
# workflow in each way it must catch.
MUTANT="$(mktemp)"
trap 'rm -f "$MUTANT"' EXIT

sed '/^      - verify-success$/d' "$TEST_WF" > "$MUTANT"
assert_contains "$(gate_problems "$MUTANT")" "missing ['verify-success']" \
  "a job dropped from the gate's needs is reported"

{ cat "$TEST_WF"; printf '\n  call-new:\n    runs-on: ubuntu-latest\n'; } > "$MUTANT"
assert_contains "$(gate_problems "$MUTANT")" "missing ['call-new']" \
  "a new job the gate does not wait for is reported"

sed 's/^    if: always()$/    if: ${{ !cancelled() }}/' "$TEST_WF" > "$MUTANT"
# shellcheck disable=SC2016  # ${{ }} is GitHub expression syntax, matched literally
assert_contains "$(gate_problems "$MUTANT")" 'if is not always(): ${{ !cancelled() }}' \
  "a gate on !cancelled() is reported"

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
