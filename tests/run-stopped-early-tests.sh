#!/usr/bin/env bash
#
# run-stopped-early-tests.sh — Layer-1 tests for scripts/detect-stopped-early.sh
# (#775). No network, no gh.
#
# Usage: tests/run-stopped-early-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'
unset GITHUB_OUTPUT

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DETECT="$ROOT/scripts/detect-stopped-early.sh"
FIXTURES="$ROOT/tests/fixtures"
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
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

detect() { RESULT_FILE="$1" bash "$DETECT" 2>/dev/null || true; }

# verdict <result-text> — true|false for a clean run ending on that message
verdict() {
  jq --arg r "$1" '.result = $r' "$FIXTURES/result-success-cheap.json" > "$T/case.json"
  field "$(detect "$T/case.json")" stopped-early
}
stops() { assert_eq "stopped: $1" "true" "$(verdict "${2:-$1}")"; }
stays() { assert_eq "finished: $1" "false" "$(verdict "${2:-$1}")"; }

section "run 47140222910's final message is a run that stopped early"
cp "$FIXTURES/result-stopped-early.json" "$T/r1.json"
out="$(detect "$T/r1.json")"
assert_eq "stopped-early=true" "true" "$(field "$out" stopped-early)"
assert_eq "subtype rewritten" "error_agent_stopped_early" "$(jq -r .subtype "$T/r1.json")"
assert_eq "now an error" "true" "$(jq -r .is_error "$T/r1.json")"
assert_eq "original subtype kept" "success" "$(jq -r .original_subtype "$T/r1.json")"
assert_eq "turns kept" "78" "$(jq -r .num_turns "$T/r1.json")"
assert_eq "cost kept" "4.75" "$(jq -r .total_cost_usd "$T/r1.json")"
assert_eq "text kept" "$(jq -r .result "$FIXTURES/result-stopped-early.json")" "$(jq -r .result "$T/r1.json")"
case "$out" in
  *'::warning title=Agent stopped early::'*) pass "a warning lands on the run" ;;
  *) fail "a warning lands on the run" "$out" ;;
esac

section "announcements of waiting or resuming"
# shellcheck disable=SC2016  # Markdown backticks, not command substitutions
{
# Run 52731349350, graded success with Task 2 uncommitted and no PR yet.
stops "run 52731349350" 'I'\''ve finished Task 1 and Task 2'\''s code changes for issue #192 and am waiting on the full `tests/run-all.sh` suite (running in background) before committing Task 2 and opening the PR.'
stops "Tests are running. I will continue once they finish."
stops "Waiting for the background test job to complete."
# shellcheck disable=SC1112  # the typographic apostrophe is the case
stops "a typographic apostrophe" 'I’ll resume when the suite is done.'
stops "I'm still waiting on tests/run-all.sh and the other runners."
stops "I'll wait for the test suite to finish."
stops "I'll be notified when the background command completes."
stops "I'll check back shortly."
stops "Once the suite finishes, I'll commit Task 2 and open the PR."
stops "a backticked command as the object" 'I am waiting for `bash tests/run-all.sh` to finish.'
stops "the announcement before a status list" $'I\'m waiting for the full suite to finish.\n\nSo far:\n- Task 1 pushed'
stops "the announcement after a status list" $'Task 1 is pushed.\n\n- 41 runners green\n\nI\'ll resume when the suite reports.'
}

section "finished runs stay a success"
cp "$FIXTURES/result-success-cheap.json" "$T/r2.json"
assert_eq "the success fixture" "false" "$(field "$(detect "$T/r2.json")" stopped-early)"
if cmp -s "$FIXTURES/result-success-cheap.json" "$T/r2.json"; then
  pass "a finished run's file is untouched"
else
  fail "a finished run's file is untouched"
fi
# shellcheck disable=SC2016  # Markdown backticks, not command substitutions
{
stays "Waited for the full suite in the foreground; 71/71 pass. PR opened."
stays "All tasks done. The CI suite will continue to run on the PR."
stays "The prompt now tells the agent never to end its turn to wait for a background command."
stays "The gate will wait for the review job before it promotes."
stays "The PR is waiting for the reviewer to run the tests."
stays "Waiting for the manual test by the operator."
stays "All pushed; I'm waiting for CI to run the tests."
stays "All tasks are complete and pushed. I'm waiting on the PR checks (lint, tests) to go green."
stays "PR #5 is ready. Waiting for the GitHub Actions test jobs to complete."
stays "Everything is pushed; I'm waiting for the required test job to pass."
stays "Everything is pushed; I'm waiting for the tests to pass in CI."
stays "a gerund subject in a list" $'Behaviour:\n- Waiting for a job times out after 30 s'
stays "Waiting for a job blocks the test suite."
stays "Say the word and I'll follow up in a separate issue."
stays "If you prefer the other option, I'll proceed with it once you confirm."
stays "I'll pick this up after #123 lands."
stays "The API will continue when the job finishes."
stays "a quoted announcement" 'Detects endings like "I'\''ll resume when the background waiter reports the suite summary."'
stays "an announcement in a code span" 'The fixture says `I'\''ll resume when the suite is done.` and is graded incomplete.'
stays "an announcement in a code fence" $'Fixture:\n```\nI\'ll resume when the suite is done.\n```\nAll tasks pushed.'
stays "an announcement in a blockquote" $'All tasks pushed. The old run ended with\n> I\'ll resume when the suite is done.'
stays "an announcement in the middle of a report" $'Done.\n\nThe run said: I\'ll resume when the suite is done.\n\nPR opened.'
stays "an empty message" ''
}

section "a result that already failed keeps its cause"
jq --slurpfile s "$FIXTURES/result-stopped-early.json" '.result = $s[0].result' \
  "$FIXTURES/result-max-turns-unflagged.json" > "$T/max.json"
cp "$T/max.json" "$T/max-before.json"
assert_eq "error_max_turns is not rewritten" "false" "$(field "$(detect "$T/max.json")" stopped-early)"
if cmp -s "$T/max.json" "$T/max-before.json"; then pass "its file is untouched"; else fail "its file is untouched"; fi
jq '.is_error = true' "$FIXTURES/result-stopped-early.json" > "$T/err.json"
assert_eq "is_error=true is not rewritten" "false" "$(field "$(detect "$T/err.json")" stopped-early)"

section "GITHUB_OUTPUT and exit codes"
cp "$FIXTURES/result-stopped-early.json" "$T/r3.json"
GITHUB_OUTPUT="$T/out" RESULT_FILE="$T/r3.json" bash "$DETECT" >/dev/null 2>&1 || true
assert_eq "the output reaches GITHUB_OUTPUT" "stopped-early=true" "$(cat "$T/out" 2>/dev/null || true)"
exit_code() { local rc=0; env "$@" bash "$DETECT" >/dev/null 2>&1 || rc=$?; printf '%s' "$rc"; }
assert_eq "RESULT_FILE unset → 2" "2" "$(exit_code RESULT_FILE=)"
assert_eq "missing file → 64" "64" "$(exit_code "RESULT_FILE=$T/nope.json")"
printf 'not json' > "$T/bad.json"
assert_eq "not JSON → 65" "65" "$(exit_code "RESULT_FILE=$T/bad.json")"
cp "$FIXTURES/result-stopped-early.json" "$T/r4.json"
assert_eq "decided → 0" "0" "$(exit_code "RESULT_FILE=$T/r4.json")"
cp "$FIXTURES/result-stopped-early.json" "$T/r5.json"
assert_eq "LC_ALL=C decides the same" "true" \
  "$(field "$(LC_ALL=C RESULT_FILE="$T/r5.json" bash "$DETECT" 2>/dev/null || true)" stopped-early)"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed: %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
