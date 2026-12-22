#!/usr/bin/env bash
#
# run-parse-enrich-args-tests.sh — Layer-1 fixture tests for scripts/lib/parse-enrich-args.sh
# (no network). Sources the script and asserts parse_enrich_args's output.
#
# Usage: tests/run-parse-enrich-args-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/parse-enrich-args.sh"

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
  if [[ "$actual" == "$expected" ]]; then
    pass "$name"
  else
    fail "$name" "expected: $expected | actual: $actual"
  fi
}

# run_parse <args>  — parses and returns "ISSUE=<n>|QUICK=yes|no"
run_parse() {
  local args="$1"
  # shellcheck disable=SC1090
  source "$LIB"
  local output
  output=$(parse_enrich_args "$args" 2>&1) || true
  echo "$output"
}

run_parse_exit() {
  local args="$1"
  # shellcheck disable=SC1090
  source "$LIB"
  parse_enrich_args "$args" >/dev/null 2>&1 && echo "0" || echo "1"
}

# --- cases -----------------------------------------------------------------

section "basic cases"

assert_eq "issue number only" \
  "ISSUE=256
QUICK=no
HEADLESS=no
ACCEPT_LOW=no
ENRICHED_BY=interactive
ENRICH_MODE=full" \
  "$(run_parse "256")"

assert_eq "issue with --quick flag" \
  "ISSUE=256
QUICK=yes
HEADLESS=no
ACCEPT_LOW=no
ENRICHED_BY=interactive
ENRICH_MODE=quick" \
  "$(run_parse "256 --quick")"

assert_eq "--quick before issue" \
  "ISSUE=256
QUICK=yes
HEADLESS=no
ACCEPT_LOW=no
ENRICHED_BY=interactive
ENRICH_MODE=quick" \
  "$(run_parse "--quick 256")"

assert_eq "issue with leading #" \
  "ISSUE=256
QUICK=no
HEADLESS=no
ACCEPT_LOW=no
ENRICHED_BY=interactive
ENRICH_MODE=full" \
  "$(run_parse "#256")"

assert_eq "issue with # and --quick" \
  "ISSUE=256
QUICK=yes
HEADLESS=no
ACCEPT_LOW=no
ENRICHED_BY=interactive
ENRICH_MODE=quick" \
  "$(run_parse "#256 --quick")"

section "error cases"

assert_eq "no issue number, exit 1" \
  "1" \
  "$(run_parse_exit "--quick")"

assert_eq "no issue number, no flag, exit 1" \
  "1" \
  "$(run_parse_exit "")"

assert_eq "non-numeric issue, exit 1" \
  "1" \
  "$(run_parse_exit "abc")"

section "--headless"

# shellcheck disable=SC1090
out="$(source "$LIB"; parse_enrich_args "373")"
assert_eq "no flags -> HEADLESS=no" "HEADLESS=no" "$(printf '%s\n' "$out" | sed -n 's/^HEADLESS=/HEADLESS=/p')"

# shellcheck disable=SC1090
out="$(source "$LIB"; parse_enrich_args "373 --headless")"
assert_eq "--headless -> HEADLESS=yes" "HEADLESS=yes" "$(printf '%s\n' "$out" | grep '^HEADLESS=')"
assert_eq "--headless implies QUICK=yes" "QUICK=yes" "$(printf '%s\n' "$out" | grep '^QUICK=')"
assert_eq "--headless keeps the issue number" "ISSUE=373" "$(printf '%s\n' "$out" | grep '^ISSUE=')"

# shellcheck disable=SC1090
out="$(source "$LIB"; parse_enrich_args "373 --quick --headless")"
assert_eq "--quick --headless -> QUICK=yes" "QUICK=yes" "$(printf '%s\n' "$out" | grep '^QUICK=')"
assert_eq "--quick --headless -> HEADLESS=yes" "HEADLESS=yes" "$(printf '%s\n' "$out" | grep '^HEADLESS=')"

# shellcheck disable=SC1090
out="$(source "$LIB"; parse_enrich_args "--headless 373")"
assert_eq "flag before issue still parses" "ISSUE=373" "$(printf '%s\n' "$out" | grep '^ISSUE=')"

# shellcheck disable=SC1090
out="$(source "$LIB"; parse_enrich_args "373 --quick")"
assert_eq "--quick alone leaves HEADLESS=no" "HEADLESS=no" "$(printf '%s\n' "$out" | grep '^HEADLESS=')"

# The failure path must still emit all four lines, on stderr, and return 1.
# shellcheck disable=SC1090
err="$(source "$LIB"; parse_enrich_args "--headless" 2>&1 1>/dev/null || true)"
assert_eq "missing issue still reports HEADLESS" "HEADLESS=yes" "$(printf '%s\n' "$err" | grep '^HEADLESS=')"
# shellcheck disable=SC1090
rc=$( (source "$LIB"; parse_enrich_args "--headless" >/dev/null 2>&1 && echo 0) || echo 1 )
assert_eq "missing issue returns 1" "1" "$rc"

section "--accept-low (#550)"

# shellcheck disable=SC1090
out="$(source "$LIB"; parse_enrich_args "373 --quick --headless --accept-low")"
assert_eq "--accept-low -> ACCEPT_LOW=yes" "ACCEPT_LOW=yes" "$(printf '%s\n' "$out" | grep '^ACCEPT_LOW=')"
assert_eq "--accept-low keeps the issue number" "ISSUE=373" "$(printf '%s\n' "$out" | grep '^ISSUE=')"
assert_eq "--accept-low keeps HEADLESS" "HEADLESS=yes" "$(printf '%s\n' "$out" | grep '^HEADLESS=')"

# shellcheck disable=SC1090
out="$(source "$LIB"; parse_enrich_args "373 --headless")"
assert_eq "no --accept-low -> ACCEPT_LOW=no" "ACCEPT_LOW=no" "$(printf '%s\n' "$out" | grep '^ACCEPT_LOW=')"

# shellcheck disable=SC1090
err="$(source "$LIB"; parse_enrich_args "--accept-low" 2>&1 1>/dev/null || true)"
assert_eq "missing issue still reports ACCEPT_LOW" "ACCEPT_LOW=yes" "$(printf '%s\n' "$err" | grep '^ACCEPT_LOW=')"

section "--autopilot (enrichment provenance, #843)"

# shellcheck disable=SC1090
out="$(source "$LIB"; parse_enrich_args "373 --quick --headless --autopilot")"
assert_eq "--autopilot -> ENRICHED_BY=autopilot" "ENRICHED_BY=autopilot" "$(printf '%s\n' "$out" | grep '^ENRICHED_BY=')"
assert_eq "--autopilot keeps quick mode" "ENRICH_MODE=quick" "$(printf '%s\n' "$out" | grep '^ENRICH_MODE=')"
assert_eq "--autopilot keeps the issue number" "ISSUE=373" "$(printf '%s\n' "$out" | grep '^ISSUE=')"

# shellcheck disable=SC1090
out="$(source "$LIB"; parse_enrich_args "373 --headless")"
assert_eq "--headless without --autopilot -> headless" "ENRICHED_BY=headless" "$(printf '%s\n' "$out" | grep '^ENRICHED_BY=')"
assert_eq "--headless implies quick mode" "ENRICH_MODE=quick" "$(printf '%s\n' "$out" | grep '^ENRICH_MODE=')"

# shellcheck disable=SC1090
out="$(source "$LIB"; parse_enrich_args "373")"
assert_eq "no flags -> interactive" "ENRICHED_BY=interactive" "$(printf '%s\n' "$out" | grep '^ENRICHED_BY=')"
assert_eq "no flags -> full mode" "ENRICH_MODE=full" "$(printf '%s\n' "$out" | grep '^ENRICH_MODE=')"

# shellcheck disable=SC1090
out="$(source "$LIB"; parse_enrich_args "373 --autopilot --accept-low --headless")"
assert_eq "--autopilot does not disturb --accept-low" "ACCEPT_LOW=yes" "$(printf '%s\n' "$out" | grep '^ACCEPT_LOW=')"

# shellcheck disable=SC1090
err="$(source "$LIB"; parse_enrich_args "--autopilot" 2>&1 1>/dev/null || true)"
assert_eq "missing issue still reports ENRICHED_BY" "ENRICHED_BY=autopilot" "$(printf '%s\n' "$err" | grep '^ENRICHED_BY=')"

# --- summary ---------------------------------------------------------------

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
