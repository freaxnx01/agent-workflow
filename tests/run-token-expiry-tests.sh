#!/usr/bin/env bash
#
# run-token-expiry-tests.sh — Layer-1 tests for scripts/detect-token-expiry.sh
# (#974). No network, no gh.
#
# Usage: tests/run-token-expiry-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'
unset GITHUB_OUTPUT

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DETECT="$ROOT/scripts/detect-token-expiry.sh"
CLASSIFY="$ROOT/scripts/classify-failure.sh"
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

# clean_result <path> <result-text> — the shape the Claude CLI writes for a run
# that ended without an error. The agent's stop on an expired token produces
# exactly this, which is the whole problem the script exists to solve.
clean_result() {
  jq -n --arg r "$2" \
    '{type:"result", subtype:"success", is_error:false, duration_ms:3600000,
      num_turns:42, total_cost_usd:7.28, session_id:"s", result:$r,
      usage:{input_tokens:1200, output_tokens:900,
             cache_creation_input_tokens:0, cache_read_input_tokens:0}}' > "$1"
}

detect() { RESULT_FILE="$1" bash "$DETECT"; }

section "the marker on the first line relabels the run as failed"
clean_result "$T/r1.json" $'PIPELINE-TOKEN-EXPIRED\ngit push -u origin fix/974 failed: HTTP 401 Bad credentials.'
out="$(detect "$T/r1.json")"
assert_eq "token-expired=true" "true" "$(field "$out" token-expired)"
assert_eq "subtype rewritten" "error_token_expired" "$(jq -r .subtype "$T/r1.json")"
assert_eq "now an error" "true" "$(jq -r .is_error "$T/r1.json")"
# The run did real turns and spent real money; the run report and its ADR-021
# marker record those numbers, so the patch must not blank them.
assert_eq "turns preserved" "42" "$(jq -r .num_turns "$T/r1.json")"
assert_eq "cost preserved" "7.28" "$(jq -r .total_cost_usd "$T/r1.json")"
assert_eq "the agent's text is kept" "true" \
  "$([[ "$(jq -r .result "$T/r1.json")" == *"HTTP 401 Bad credentials"* ]] && printf true || printf false)"

section "classify-failure agrees with the relabelled result"
# The two have to agree or the retry the class promises never happens.
out="$(RESULT_FILE="$T/r1.json" bash "$CLASSIFY")"
assert_eq "class=token_expired" "token_expired" "$(field "$out" class)"
assert_eq "not a pause class" "false" "$(field "$out" pause)"

section "the marker is tolerated with the emphasis an agent adds"
# shellcheck disable=SC2016  # the backticks are markdown an agent typed, not a
# command substitution: single quotes are exactly what keeps them literal.
for line in '`PIPELINE-TOKEN-EXPIRED`' '**PIPELINE-TOKEN-EXPIRED**' '  PIPELINE-TOKEN-EXPIRED  '; do
  clean_result "$T/em.json" "$line"$'\ngh pr create failed: HTTP 401'
  out="$(detect "$T/em.json")"
  assert_eq "marker as '$line' → token-expired=true" "true" "$(field "$out" token-expired)"
done

section "the marker line may carry the failed command and markdown framing"
# The prompt asks the agent to name the failed command and its error, and an
# agent folds that onto the marker line, or frames the line as a heading or a
# bullet, about as often as it keeps the marker alone. Missing any of them
# reads the stop as a success and hands the half-finished draft to review.
# shellcheck disable=SC2016  # backticks are markdown, not a command substitution
for line in \
  'PIPELINE-TOKEN-EXPIRED: git push -u origin fix/974 failed (HTTP 401)' \
  '**PIPELINE-TOKEN-EXPIRED:** git push failed: HTTP 401' \
  '`PIPELINE-TOKEN-EXPIRED` — gh pr create failed: HTTP 401' \
  'PIPELINE-TOKEN-EXPIRED - git push failed' \
  'PIPELINE-TOKEN-EXPIRED (git push: HTTP 401)' \
  '## PIPELINE-TOKEN-EXPIRED' \
  '# PIPELINE-TOKEN-EXPIRED: git push failed' \
  '- PIPELINE-TOKEN-EXPIRED' \
  '* PIPELINE-TOKEN-EXPIRED: git push failed' \
  '> PIPELINE-TOKEN-EXPIRED'; do
  clean_result "$T/fr.json" "$line"$'\nNothing else was pushed.'
  out="$(detect "$T/fr.json")"
  assert_eq "marker as '$line' → token-expired=true" "true" "$(field "$out" token-expired)"
done

# Leading blank lines are layout, not content: the first non-blank line counts.
clean_result "$T/bl.json" $'\n\nPIPELINE-TOKEN-EXPIRED: git push failed (HTTP 401)'
out="$(detect "$T/bl.json")"
assert_eq "marker after leading blank lines → token-expired=true" "true" "$(field "$out" token-expired)"

section "the marker quoted in prose on the first line is not the marker"
# A successful run that edited this repo's prompt talks ABOUT the marker. The
# delimiter rule after the literal is what keeps a sentence that merely starts
# with it from tripping the detector.
# shellcheck disable=SC2016  # backticks are markdown, not a command substitution
for line in \
  'Added the PIPELINE-TOKEN-EXPIRED marker to the prompt.' \
  'The agent now prints `PIPELINE-TOKEN-EXPIRED` when push fails: tests pass.' \
  'PIPELINE-TOKEN-EXPIRED marker added to the prompt.' \
  '- added PIPELINE-TOKEN-EXPIRED to the prompt' \
  'PIPELINE-TOKEN-EXPIRED_V2' \
  'PIPELINE-TOKEN-EXPIREDX: nope'; do
  clean_result "$T/neg.json" "$line"$'\nAll tests pass.'
  out="$(detect "$T/neg.json")"
  assert_eq "prose '$line' → token-expired=false" "false" "$(field "$out" token-expired)"
  assert_eq "prose '$line' → subtype untouched" "success" "$(jq -r .subtype "$T/neg.json")"
done

section "a leading fence line is skipped and . or , may follow the marker"
# shellcheck disable=SC2016  # backticks are markdown, not a command substitution
for text in \
  $'```\nPIPELINE-TOKEN-EXPIRED\n```\ngit push failed: HTTP 401' \
  $'```text\n\nPIPELINE-TOKEN-EXPIRED\n```' \
  $'~~~\nPIPELINE-TOKEN-EXPIRED\n~~~' \
  '```PIPELINE-TOKEN-EXPIRED```' \
  $'```PIPELINE-TOKEN-EXPIRED\ngit push failed' \
  'PIPELINE-TOKEN-EXPIRED.' \
  'PIPELINE-TOKEN-EXPIRED, git push failed: HTTP 401' \
  '**PIPELINE-TOKEN-EXPIRED.** git push failed: HTTP 401'; do
  clean_result "$T/fence.json" "$text"
  out="$(detect "$T/fence.json")"
  assert_eq "$(printf '%q' "$text") → token-expired=true" "true" "$(field "$out" token-expired)"
done

# Decided in #1023: accepted. It has the syntax of a real stop, and a false match
# costs one retry while a miss sends unfinished work to review.
# shellcheck disable=SC2016  # backticks are markdown, not a command substitution
clean_result "$T/tick.json" '`PIPELINE-TOKEN-EXPIRED`: new marker added to the prompt.'
out="$(detect "$T/tick.json")"
assert_eq "backticked marker followed by prose → token-expired=true" "true" "$(field "$out" token-expired)"

section "only one fence line is skipped, and a file name is not the marker"
# shellcheck disable=SC2016  # backticks are markdown, not a command substitution
for text in \
  $'```sh\ngit push\n```\nPIPELINE-TOKEN-EXPIRED' \
  $'```\n```\nPIPELINE-TOKEN-EXPIRED' \
  '```' \
  'PIPELINE-TOKEN-EXPIRED.md added'; do
  clean_result "$T/nofence.json" "$text"
  out="$(detect "$T/nofence.json")"
  assert_eq "$(printf '%q' "$text") → token-expired=false" "false" "$(field "$out" token-expired)"
  assert_eq "$(printf '%q' "$text") → subtype untouched" "success" "$(jq -r .subtype "$T/nofence.json")"
done

section "a mention anywhere but the first line is not the marker"
# This repo's own prompt carries the literal, so an agent editing
# build-agent-prompt.sh ends its run talking about PIPELINE-TOKEN-EXPIRED. That
# run succeeded and must stay a success.
clean_result "$T/r2.json" $'Added the PIPELINE-TOKEN-EXPIRED marker to the prompt.\nAll tests pass.'
out="$(detect "$T/r2.json")"
assert_eq "first line is prose → token-expired=false" "false" "$(field "$out" token-expired)"
assert_eq "subtype untouched" "success" "$(jq -r .subtype "$T/r2.json")"

clean_result "$T/r3.json" $'Done.\nPIPELINE-TOKEN-EXPIRED\n'
out="$(detect "$T/r3.json")"
assert_eq "marker on a later line → token-expired=false" "false" "$(field "$out" token-expired)"
assert_eq "subtype untouched" "success" "$(jq -r .subtype "$T/r3.json")"

section "an ordinary clean run is never touched"
clean_result "$T/ok.json" "Implemented the change and opened the draft PR."
out="$(detect "$T/ok.json")"
assert_eq "no marker → token-expired=false" "false" "$(field "$out" token-expired)"
assert_eq "subtype untouched" "success" "$(jq -r .subtype "$T/ok.json")"
out="$(RESULT_FILE="$T/ok.json" bash "$CLASSIFY")"
assert_eq "still classified as success" "success" "$(field "$out" class)"

section "a run that already failed keeps the subtype naming its cause"
# error_max_turns, error_agent_timeout and error_permission_rejected each have
# their own branch in classify-failure.sh; overwriting them would lose the cause.
jq -n '{type:"result", subtype:"error_max_turns", is_error:false, num_turns:80,
        total_cost_usd:1, result:"PIPELINE-TOKEN-EXPIRED"}' > "$T/mt.json"
out="$(detect "$T/mt.json")"
assert_eq "error_* subtype → token-expired=false" "false" "$(field "$out" token-expired)"
assert_eq "subtype untouched" "error_max_turns" "$(jq -r .subtype "$T/mt.json")"

jq -n '{type:"result", subtype:"success", is_error:true, num_turns:5,
        total_cost_usd:1, result:"PIPELINE-TOKEN-EXPIRED"}' > "$T/er.json"
out="$(detect "$T/er.json")"
assert_eq "is_error=true → token-expired=false" "false" "$(field "$out" token-expired)"

section "a result without a .result field is not a crash"
jq -n '{type:"result", subtype:"success", is_error:false}' > "$T/bare.json"
rc=0; out="$(detect "$T/bare.json")" || rc=$?
assert_eq "no result text → exit 0" "0" "$rc"
assert_eq "no result text → token-expired=false" "false" "$(field "$out" token-expired)"

section "error paths"
rc=0; env -u RESULT_FILE bash "$DETECT" >/dev/null 2>&1 || rc=$?
assert_eq "missing RESULT_FILE → exit 2" "2" "$rc"
rc=0; RESULT_FILE=/no/such/file bash "$DETECT" >/dev/null 2>&1 || rc=$?
assert_eq "unreadable RESULT_FILE → exit 64" "64" "$rc"
printf 'not json' > "$T/bad.json"
rc=0; RESULT_FILE="$T/bad.json" bash "$DETECT" >/dev/null 2>&1 || rc=$?
assert_eq "invalid JSON → exit 65" "65" "$rc"

section "GITHUB_OUTPUT receives the decision"
clean_result "$T/r4.json" $'PIPELINE-TOKEN-EXPIRED\ngit push failed: HTTP 401'
: > "$T/gho"
GITHUB_OUTPUT="$T/gho" RESULT_FILE="$T/r4.json" bash "$DETECT" >/dev/null
assert_eq "output file holds token-expired=true" "token-expired=true" "$(cat "$T/gho")"

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
