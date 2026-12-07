#!/usr/bin/env bash
#
# run-agent-timeout-tests.sh — Layer-1 tests for scripts/detect-agent-timeout.sh
# (#567). No network, no gh.
#
# Usage: tests/run-agent-timeout-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'
unset GITHUB_OUTPUT

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DETECT="$ROOT/scripts/detect-agent-timeout.sh"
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

# invalid_result <path> — what import-result-output.sh writes for missing evidence
invalid_result() {
  jq -n '{type:"result", subtype:"error_invalid_evidence", is_error:true, duration_ms:0,
          num_turns:0, total_cost_usd:0, session_id:"gate",
          result:"The gate received no valid result evidence from the implement job.",
          usage:{input_tokens:0, output_tokens:0, cache_creation_input_tokens:0, cache_read_input_tokens:0}}' > "$1"
}

# detect <result-file> <valid> <agent> <started-at> <now> [cap] → stdout
detect() {
  RESULT_FILE="$1" EVIDENCE_VALID="$2" AGENT="$3" AGENT_STARTED_AT="$4" NOW="$5" \
    AGENT_TIMEOUT_MINUTES="${6:-100}" bash "$DETECT"
}

section "a Claude run with no result past its cap is a timeout"
invalid_result "$T/r1.json"
out="$(detect "$T/r1.json" false claude 1000 $((1000 + 100 * 60 + 90)))"
assert_eq "timed-out=true" "true" "$(field "$out" timed-out)"
assert_eq "subtype rewritten" "error_agent_timeout" "$(jq -r .subtype "$T/r1.json")"
assert_eq "still an error" "true" "$(jq -r .is_error "$T/r1.json")"
assert_eq "duration is the elapsed time" "6090000" "$(jq -r .duration_ms "$T/r1.json")"
assert_eq "cap is recorded" "100" "$(jq -r .timeout_minutes "$T/r1.json")"
assert_eq "result text carries no digits" "" "$(jq -r .result "$T/r1.json" | tr -cd '0-9')"

section "exactly at the cap counts"
invalid_result "$T/r2.json"
out="$(detect "$T/r2.json" false claude 1000 $((1000 + 10 * 60)) 10)"
assert_eq "elapsed == cap → timed-out" "true" "$(field "$out" timed-out)"

section "a valid result is never relabelled (Review Focus 1)"
jq -n '{type:"result", subtype:"success", is_error:false, result:"done"}' > "$T/ok.json"
out="$(detect "$T/ok.json" true claude 1000 $((1000 + 200 * 60)))"
assert_eq "valid → timed-out=false" "false" "$(field "$out" timed-out)"
assert_eq "valid result untouched" "success" "$(jq -r .subtype "$T/ok.json")"

section "no result well before the cap stays invalid evidence (Review Focus 2)"
invalid_result "$T/r3.json"
out="$(detect "$T/r3.json" false claude 1000 $((1000 + 5 * 60)))"
assert_eq "early crash → timed-out=false" "false" "$(field "$out" timed-out)"
assert_eq "subtype untouched" "error_invalid_evidence" "$(jq -r .subtype "$T/r3.json")"

section "OpenCode has no step cap (Review Focus 3)"
invalid_result "$T/r4.json"
out="$(detect "$T/r4.json" false opencode 1000 $((1000 + 200 * 60)))"
assert_eq "opencode → timed-out=false" "false" "$(field "$out" timed-out)"
assert_eq "subtype untouched" "error_invalid_evidence" "$(jq -r .subtype "$T/r4.json")"

section "no usable start time disables detection (Review Focus 4)"
invalid_result "$T/r5.json"
out="$(detect "$T/r5.json" false claude '' 999999)"
assert_eq "empty start → timed-out=false" "false" "$(field "$out" timed-out)"
out="$(detect "$T/r5.json" false claude 'abc' 999999)"
assert_eq "non-numeric start → timed-out=false" "false" "$(field "$out" timed-out)"
assert_eq "subtype untouched" "error_invalid_evidence" "$(jq -r .subtype "$T/r5.json")"

section "a cap that is not a positive base-10 integer disables detection"
for badcap in 0 08 abc; do
  invalid_result "$T/cap.json"; cp "$T/cap.json" "$T/cap.before"
  rc=0; out="$(detect "$T/cap.json" false claude 1000 999999 "$badcap")" || rc=$?
  assert_eq "cap '$badcap' → exit 0" "0" "$rc"
  assert_eq "cap '$badcap' → timed-out=false" "false" "$(field "$out" timed-out)"
  assert_eq "cap '$badcap' → file untouched" "" "$(cmp "$T/cap.json" "$T/cap.before" 2>&1)"
done

section "missing required env"
rc=0; RESULT_FILE="$T/r5.json" EVIDENCE_VALID=false AGENT=claude bash "$DETECT" >/dev/null 2>&1 || rc=$?
assert_eq "no AGENT_TIMEOUT_MINUTES → exit 2" "2" "$rc"

section "GITHUB_OUTPUT receives the decision"
invalid_result "$T/r6.json"
: > "$T/gho"
GITHUB_OUTPUT="$T/gho" RESULT_FILE="$T/r6.json" EVIDENCE_VALID=false AGENT=claude \
  AGENT_STARTED_AT=1000 NOW=$((1000 + 100 * 60)) AGENT_TIMEOUT_MINUTES=100 bash "$DETECT" >/dev/null
assert_eq "output file holds timed-out=true" "timed-out=true" "$(cat "$T/gho")"

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
