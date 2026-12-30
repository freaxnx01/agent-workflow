#!/usr/bin/env bash
#
# run-agent-wallclock-tests.sh — Layer-1 tests for
# scripts/classify-agent-timeout.sh (#311). No network, no gh.
#
# Usage: tests/run-agent-wallclock-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'
unset GITHUB_OUTPUT TURNS CLAUDE_TIMEOUT_MINUTES JOB_TIMEOUT_MINUTES

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLASSIFY="$ROOT/scripts/classify-agent-timeout.sh"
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
assert_has() {
  if [[ "$3" == *"$2"* ]]; then pass "$1"; else fail "$1" "missing: $2 | actual: $3"; fi
}
assert_lacks() {
  if [[ "$3" != *"$2"* ]]; then pass "$1"; else fail "$1" "unexpected: $2"; fi
}
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

# run <VAR=value>... → stdout; a failing script yields whatever it printed
run() { env "$@" bash "$CLASSIFY" 2>/dev/null || true; }
# exit_code <VAR=value>... → the script's exit code
exit_code() {
  local rc=0
  env "$@" bash "$CLASSIFY" >/dev/null 2>&1 || rc=$?
  printf '%s\n' "$rc"
}
# auto_minutes <turns> <job-cap> → the derived cap
auto_minutes() {
  field "$(run "TURNS=$1" CLAUDE_TIMEOUT_MINUTES=0 "JOB_TIMEOUT_MINUTES=$2")" minutes
}

section "auto: the cap follows the turn budget"
for spec in 1:10 50:10 51:20 80:20 81:30 120:30 121:40 160:40; do
  assert_eq "${spec%%:*} turns → ${spec#*:} min" "${spec#*:}" "$(auto_minutes "${spec%%:*}" 60)"
done
out="$(run TURNS=120 CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)"
assert_eq "auto reason" "auto: 120 turns" "$(field "$out" reason)"
assert_lacks "no warning without a clamp" "::warning" "$out"

section "auto: no usable turn budget → 10"
for turns in '' abc 12.5 -80; do
  out="$(run "TURNS=$turns" CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)"
  assert_eq "turns '$turns' → 10" "10" "$(field "$out" minutes)"
  assert_eq "turns '$turns' reason" "auto: no turn budget" "$(field "$out" reason)"
done
assert_eq "unset turns → 10" "10" \
  "$(field "$(run CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)" minutes)"
assert_eq "leading-zero turns are base 10" "20" "$(auto_minutes 080 60)"

section "auto: clamped to 5 minutes below the job cap"
out="$(run TURNS=160 CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=30)"
assert_eq "160 turns, job cap 30 → 25" "25" "$(field "$out" minutes)"
assert_eq "clamp reason" "auto: 160 turns, clamped to job cap" "$(field "$out" reason)"
warning="$(grep '^::warning title=Agent wall-clock clamped::' <<< "$out" || true)"
assert_has "warning names the tier" "40" "$warning"
assert_has "warning names the ceiling" "25" "$warning"
assert_has "warning names the job cap" "30" "$warning"
assert_eq "tier equal to the ceiling is not clamped" "auto: 160 turns" \
  "$(field "$(run TURNS=160 CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=45)" reason)"
assert_eq "no budget is clamped too" "5" "$(auto_minutes '' 10)"
for job_cap in 1 3 5 6; do
  assert_eq "job cap $job_cap → 1, never 0" "1" "$(auto_minutes 50 "$job_cap")"
done

section "an explicit cap wins, unclamped"
for cap in 5 55 90; do
  out="$(run TURNS=160 "CLAUDE_TIMEOUT_MINUTES=$cap" JOB_TIMEOUT_MINUTES=60)"
  assert_eq "explicit $cap kept" "$cap" "$(field "$out" minutes)"
  assert_eq "explicit $cap reason" "input claude-timeout-minutes" "$(field "$out" reason)"
  assert_lacks "explicit $cap is not warned about" "::warning" "$out"
done

section "the pairing is always in the run log"
assert_has "auto notice" \
  "::notice title=Agent budget::120 turns, 30-minute wall-clock cap (auto: 120 turns)" \
  "$(run TURNS=120 CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)"
assert_has "explicit notice" \
  "::notice title=Agent budget::120 turns, 55-minute wall-clock cap (input claude-timeout-minutes)" \
  "$(run TURNS=120 CLAUDE_TIMEOUT_MINUTES=55 JOB_TIMEOUT_MINUTES=60)"
assert_has "notice without a budget" "::notice title=Agent budget::? turns, 10-minute wall-clock cap" \
  "$(run TURNS= CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)"

section "GITHUB_OUTPUT"
run TURNS=80 CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60 "GITHUB_OUTPUT=$T/out" >/dev/null
assert_eq "only minutes and reason are written" $'minutes=20\nreason=auto: 80 turns' \
  "$(cat "$T/out" 2>/dev/null || true)"

section "usage errors → exit 2"
assert_eq "valid input exits 0" "0" "$(exit_code CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=30)"
assert_eq "missing CLAUDE_TIMEOUT_MINUTES" "2" "$(exit_code JOB_TIMEOUT_MINUTES=30)"
assert_eq "missing JOB_TIMEOUT_MINUTES" "2" "$(exit_code CLAUDE_TIMEOUT_MINUTES=0)"
for cap in 08 -1 2.5 ten; do
  assert_eq "CLAUDE_TIMEOUT_MINUTES=$cap" "2" \
    "$(exit_code "CLAUDE_TIMEOUT_MINUTES=$cap" JOB_TIMEOUT_MINUTES=30)"
done
for cap in 0 08 -1 ten; do
  assert_eq "JOB_TIMEOUT_MINUTES=$cap" "2" \
    "$(exit_code CLAUDE_TIMEOUT_MINUTES=0 "JOB_TIMEOUT_MINUTES=$cap")"
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed: %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
