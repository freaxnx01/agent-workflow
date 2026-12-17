#!/usr/bin/env bash
#
# run-wait-required-checks-tests.sh — Layer-1 tests for
# scripts/wait-required-checks.sh.
#
# Drives the script against the shared `gh` mock (tests/mocks/gh). The mock
# does not run jq, so each fixture is what the script's --jq would have
# printed: the base branch name, one required context per line, or the
# name<TAB>status<TAB>conclusion rollup lines. Every test pins POLL_INTERVAL=0,
# and all but the poll test pin WAIT_TIMEOUT=0 ("probe once"), so nothing sleeps.
#
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../scripts/wait-required-checks.sh"
MOCKS="$HERE/mocks"

unset GITHUB_REPOSITORY GITHUB_OUTPUT GITHUB_ACTIONS GITHUB_TOKEN

PASS=0; FAIL=0; FAIL_NAMES=()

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
  [[ -n "${2:-}" ]] && printf '    %s%s%s\n' "$C_DIM" "$2" "$C_OFF"
  return 0
}
assert_contains() {
  if [[ "$1" == *"$2"* ]]; then pass "$3"
  else fail "$3" "expected substring not found: $2"; fi
}
assert_not_contains() {
  if [[ "$1" != *"$2"* ]]; then pass "$3"
  else fail "$3" "unexpected substring found: $2"; fi
}
assert_equals() {
  if [[ "$1" == "$2" ]]; then pass "$3"
  else fail "$3" "expected '$2' got '$1'"; fi
}

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
FIX="$HERE/fixtures/wait-required-checks"
EMPTY="$tmp/empty.txt"; : > "$EMPTY"
# Usage: map_for <rules-fixture> <branch-fixture> <rollup-fixture[|later]>
# The rules line must precede the branch line: "rules/branches/main" also
# contains "branches/main", and the mock answers the first match. Each map is
# a fresh file: map_for runs in a subshell, and the mock keeps its "first|later"
# state next to the map.
map_for() {
  local map
  map="$(mktemp "$tmp/map-XXXXXX")"
  {
    printf 'baseRefName\t%s\n' "$FIX/base-main.txt"
    printf 'rules/branches/main\t%s\n' "$1"
    printf 'branches/main\t%s\n' "$2"
    printf 'statusCheckRollup\t%s\n' "$3"
  } > "$map"
  printf '%s' "$map"
}

# Usage: run_wait <map> [VAR=value ...] — stdout and stderr merged.
run_wait() {
  local map="$1"; shift
  : > "$tmp/gh.log"
  env PATH="$MOCKS:$PATH" GH_MOCK_LOG="$tmp/gh.log" GH_MOCK_STDOUT_MAP="$map" \
    PR_NUMBER=7 REPO=o/r POLL_INTERVAL=0 WAIT_TIMEOUT=0 \
    "$@" bash "$SCRIPT" 2>&1
}

section "required env"

ec=0
out="$(env PATH="$MOCKS:$PATH" GH_MOCK_LOG="$tmp/gh.log" REPO=o/r bash "$SCRIPT" 2>&1)" || ec=$?
assert_equals "$ec" "2"            "missing PR_NUMBER → exit 2"
assert_contains "$out" "PR_NUMBER" "missing PR_NUMBER → names PR_NUMBER"

ec=0
out="$(env PATH="$MOCKS:$PATH" GH_MOCK_LOG="$tmp/gh.log" PR_NUMBER=7 bash "$SCRIPT" 2>&1)" || ec=$?
assert_equals "$ec" "2"       "missing REPO → exit 2"
assert_contains "$out" "REPO" "missing REPO → names REPO"

section "nothing to wait for"

printf 'baseRefName\n' > "$tmp/fail-base.txt"
ec=0
out="$(run_wait "$(map_for "$EMPTY" "$EMPTY" "$EMPTY")" GH_MOCK_FAIL_MAP="$tmp/fail-base.txt")" || ec=$?
assert_equals "$ec" "0"                     "unreadable base → exit 0"
assert_contains "$out" "checks-wait=unknown" "unreadable base → unknown"

ec=0
out="$(run_wait "$(map_for "$EMPTY" "$EMPTY" "$FIX/rollup-tests-pending.txt")")" || ec=$?
assert_equals "$ec" "0"                  "no required checks → exit 0"
assert_contains "$out" "checks-wait=none" "no required checks → none"
assert_not_contains "$(cat "$tmp/gh.log")" "statusCheckRollup" \
  "no required checks → the rollup is never polled"

section "required check states (classic protection)"

out="$(run_wait "$(map_for "$EMPTY" "$FIX/contexts-tests.txt" "$FIX/rollup-tests-success.txt")")"
assert_contains "$out" "checks-wait=pass" "required check succeeded → pass"

out="$(run_wait "$(map_for "$EMPTY" "$FIX/contexts-tests.txt" "$FIX/rollup-tests-failure.txt")")"
assert_contains "$out" "checks-wait=fail" "required check failed → fail"

out="$(run_wait "$(map_for "$EMPTY" "$FIX/contexts-tests.txt" "$FIX/rollup-tests-pending.txt")")"
assert_contains "$out" "checks-wait=timeout" "required check in progress → timeout"

# The rhyflitzer shape: the shards run, the `tests` job that needs them has
# no check run yet. `gh pr checks --required --watch` saw nothing here.
out="$(run_wait "$(map_for "$EMPTY" "$FIX/contexts-tests.txt" "$FIX/rollup-shards-only.txt")")"
assert_contains "$out" "checks-wait=timeout" \
  "required check not reported yet → still waits (timeout), never pass"

out="$(run_wait "$(map_for "$EMPTY" "$FIX/contexts-tests.txt" "$FIX/rollup-tests-skipped.txt")")"
assert_contains "$out" "checks-wait=pass" "required check skipped → pass"

out="$(run_wait "$(map_for "$EMPTY" "$FIX/contexts-tests.txt" "$FIX/rollup-other-failed.txt")")"
assert_contains "$out" "checks-wait=pass" "a failing non-required check is ignored"

section "rulesets"

out="$(run_wait "$(map_for "$FIX/contexts-lint.txt" "$FIX/contexts-tests.txt" "$FIX/rollup-tests-success.txt")")"
assert_contains "$out" "checks-wait=timeout" \
  "ruleset context unreported → waits for the union, not just protection"

out="$(run_wait "$(map_for "$FIX/contexts-lint.txt" "$EMPTY" "$FIX/rollup-lint-success.txt")")"
assert_contains "$out" "checks-wait=pass" "ruleset-only required check succeeded → pass"

section "polling"

out="$(run_wait "$(map_for "$EMPTY" "$FIX/contexts-tests.txt" \
  "$FIX/rollup-shards-only.txt|$FIX/rollup-tests-success.txt")" WAIT_TIMEOUT=60)"
assert_contains "$out" "checks-wait=pass" "check appears and passes on a later poll → pass"
polls="$(grep -c -- '--json statusCheckRollup' "$tmp/gh.log" || true)"
assert_equals "$polls" "2" "polled exactly until the check finished"

out="$(run_wait "$(map_for "$EMPTY" "$FIX/contexts-tests.txt" \
  "$FIX/rollup-tests-pending.txt|$FIX/rollup-tests-failure.txt")" WAIT_TIMEOUT=60)"
assert_contains "$out" "checks-wait=fail" "check fails on a later poll → fail, returns at once"

section "GITHUB_OUTPUT"

out="$(run_wait "$(map_for "$EMPTY" "$FIX/contexts-tests.txt" "$FIX/rollup-tests-success.txt")" \
  GITHUB_OUTPUT="$tmp/out.txt")"
assert_equals "$(cat "$tmp/out.txt")" "checks-wait=pass" "result appended to GITHUB_OUTPUT"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed: %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
