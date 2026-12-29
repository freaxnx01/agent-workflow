#!/usr/bin/env bash
#
# run-dispatch-number-inputs-tests.sh — Layer-1 tests for
# scripts/check-dispatch-number-inputs.sh, plus the invariant it exists for:
# every shipped or documented review stub forwards its dispatched `pr-number`
# through `fromJSON(...)` (#851).
#
# A `gh workflow run review.yml -f pr-number=850` dispatch delivers the number
# as the string '850'. Forwarding it raw into agent-review.yml's `type: number`
# input makes GitHub refuse the run at `startup_failure` — zero jobs, no logs,
# `Unexpected value '850'`. That shipped once already, in all three copies of
# the stub at once.
#
# Usage: tests/run-dispatch-number-inputs-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
# shellcheck disable=SC2016  # `${{ }}` is Actions expression syntax, not shell
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK="$ROOT/scripts/check-dispatch-number-inputs.sh"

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

# check — caller on stdin; sets OUT and RC. Feed it with `< <(...)`, never a
# pipe: a piped call runs in a subshell and OUT/RC never reach us.
check() {
  RC=0
  OUT="$(bash "$CHECK" - 2>&1)" || RC=$?
}
assert_clean() {  # <name>
  if [[ "$RC" -eq 0 && -z "$OUT" ]]; then pass "$1"; else fail "$1" "rc=$RC out=$OUT"; fi
}
assert_gap() {  # <expected substring> <name>
  if [[ "$RC" -eq 1 && "$OUT" == *"$1"* ]]; then pass "$2"; else fail "$2" "rc=$RC out=$OUT"; fi
}

# A caller declaring one number, one string and one boolean dispatch input, up
# to the `with:` block the cases below complete.
DISPATCH=$'on:\n  workflow_dispatch:\n    inputs:\n      pr-number:\n        description: Pipeline PR to review again\n        required: true\n        type: number\n      note:\n        type: string\n      dry:\n        type: boolean\n\njobs:\n  review:\n    uses: ./.github/workflows/agent-review.yml\n    with:\n'

# --- the checker --------------------------------------------------------

section "checker — semantics"

check < <(printf '%s      pr-number: ${{ inputs.pr-number }}\n' "$DISPATCH")
assert_gap "pr-number: forwards number input 'pr-number' as a string — wrap it in fromJSON()" \
  "a raw number input is reported (the #851 shape)"

check < <(printf '%s      pr-number: ${{ github.event.inputs.pr-number }}\n' "$DISPATCH")
assert_gap "forwards number input 'pr-number'" "github.event.inputs is reported too"

check < <(printf '%s      pr-number: ${{ inputs.pr-number || 1 }}\n' "$DISPATCH")
assert_gap "forwards number input 'pr-number'" "a raw reference inside a larger expression is reported"

check < <(printf '%s      pr-number: ${{ fromJSON(inputs.pr-number) }}\n' "$DISPATCH")
assert_clean "a fromJSON-wrapped number input passes"

check < <(printf '%s      note: ${{ inputs.note }}\n      dry: ${{ inputs.dry }}\n' "$DISPATCH")
assert_clean "string and boolean inputs are not reported"

# Whole-name match: a longer input name that merely starts with a number
# input's name is a different input.
check < <(printf '%s      other: ${{ inputs.pr-number-suffix }}\n' "$DISPATCH")
assert_clean "a different input whose name extends a number input is not reported"

# Some repos quote the trigger key — `"on":` — to dodge YAML 1.1 truthiness.
# The quoted form must still reach the `on` subtree, or the checker passes a
# genuinely broken caller.
check < <(printf '%s      pr-number: ${{ inputs.pr-number }}\n' "${DISPATCH/#on:/\"on\":}")
assert_gap "forwards number input 'pr-number'" "a quoted \"on\": key is read like the bare one"

check < <(printf 'on:\n  issues:\n    types: [labeled]\n\njobs:\n  claude:\n    uses: ./a.yml\n    with:\n      issue-number: ${{ github.event.issue.number }}\n')
assert_clean "a caller without workflow_dispatch is clean"

RC=0; bash "$CHECK" >/dev/null 2>&1 || RC=$?
if [[ "$RC" -eq 2 ]]; then pass "missing arguments exit 2"; else fail "missing arguments exit 2" "rc=$RC"; fi

RC=0; bash "$CHECK" /nonexistent.yml >/dev/null 2>&1 || RC=$?
if [[ "$RC" -eq 2 ]]; then pass "an unreadable file exits 2"; else fail "an unreadable file exits 2" "rc=$RC"; fi

# yaml_fences <md> <uses-pattern> — every complete stub (a fence with both an
# `on:` trigger and a `uses:` of the pattern) in a doc, NUL-separated.
yaml_fences() {
  awk -v pat="$2" '
    /^```yaml/ { inside = 1; buf = ""; next }
    /^```/     { if (inside && buf ~ pat && buf ~ /(^|\n)on:/) printf "%s%c", buf, 0; inside = 0; next }
    inside     { buf = buf $0 "\n" }' "$1"
}

# onboard_stub <function> — what onboard-consumer.sh generates, extracted from
# the shipped script so the test cannot drift from it.
onboard_stub() {
  # shellcheck disable=SC2034
  (
    AGENT=claude MODEL=claude-sonnet-5 REF=v2 RUNNER_LABELS='["ubuntu-latest"]'
    PIPELINE_REPO=freaxnx01/agent-workflow AI_MERGE=false HUMAN_MERGE=true
    # shellcheck disable=SC1090
    source <(sed -n "/^$1()/,/^}/p" "$ROOT/scripts/onboard-consumer.sh")
    "$1"
  )
}

# --- the invariant ------------------------------------------------------

section "invariant — every shipped review stub wraps pr-number in fromJSON"

check < "$ROOT/.github/workflows/review.yml"
assert_clean "this repo's review.yml forwards pr-number via fromJSON"

STUB="$(onboard_stub build_review_yml)"
if [[ "$STUB" == *"agent-review.yml@"* ]]; then
  pass "extracted the onboard-consumer.sh review stub"
else
  fail "extracted the onboard-consumer.sh review stub" "build_review_yml produced no agent-review.yml@ call"
fi
check < <(printf '%s\n' "$STUB")
assert_clean "onboard-consumer.sh review stub forwards pr-number via fromJSON"

n=0
while IFS= read -r -d '' stub; do
  n=$((n + 1))
  check < <(printf '%s' "$stub")
  assert_clean "CONSUMER-SETUP.md review stub #$n forwards pr-number via fromJSON"
done < <(yaml_fences "$ROOT/docs/CONSUMER-SETUP.md" 'agent-review[.]yml@')
# A vacuous pass is the failure mode to fear here: rename the fence and the
# loop above silently checks nothing.
if (( n >= 1 )); then pass "found the documented review stub"; else fail "found the documented review stub" "no fence matched"; fi

# --- summary ------------------------------------------------------------

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'; printf '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
