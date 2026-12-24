#!/usr/bin/env bash
#
# run-adr-sequence-tests.sh — Layer-1 contract tests for check-adr-sequence.sh.
#
# ADR-020 went missing from docs/DECISIONS.md while ADR-023 and ADR-024 both
# cited it, and nothing noticed until a reader followed the reference and found
# a hole (#697). These tests pin the check that surfaces the next one, and they
# run it against the real docs/DECISIONS.md so the guarantee is about this repo,
# not only about fixtures.
#
# How far that guarantee reaches: the suite runs in the lint.yml `test` job on
# every PR, but that job is not in main's `required_status_checks` (only
# `gate-selftest` is), so a reintroduced gap turns the run red without blocking
# the merge. Making it a hard gate is a repo-settings change — add `test` to the
# required checks, or register scripts/check-adr-sequence.sh as a `repo: local`
# pre-commit hook on `^docs/DECISIONS\.md$` so the gap never reaches a commit.
#
# Usage: tests/run-adr-sequence-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/check-adr-sequence.sh"
FX="$ROOT/tests/fixtures/adr-sequence"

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

# Runs the check and leaves its exit code in RC and its merged output in OUT.
run_check() {
  RC=0
  OUT="$(bash "$SCRIPT" "$@" 2>&1)" || RC=$?
}

# assert_case <name> <expected-rc> <expected-substring|-> <arg...>
assert_case() {
  local name="$1" want_rc="$2" want_text="$3"; shift 3
  run_check "$@"
  if [[ "$RC" -ne "$want_rc" ]]; then
    fail "$name" "expected exit $want_rc, got $RC: $OUT"
    return 0
  fi
  if [[ "$want_text" != '-' && "$OUT" != *"$want_text"* ]]; then
    fail "$name" "output lacks '$want_text': $OUT"
    return 0
  fi
  pass "$name"
}

section "a contiguous file passes"
assert_case "ADR-001..ADR-010 is ok" 0 'ok: ADR-001..ADR-010' "$FX/contiguous.md"
assert_case "prose refs and sub-headings are not entries" 0 'ok: ADR-001..ADR-002' \
  "$FX/prose-refs.md"

section "a broken sequence fails"
assert_case "a gap is reported" 1 'ADR-004 follows ADR-002 (expected ADR-003)' \
  "$FX/gap.md"
assert_case "a duplicate is reported" 1 'ADR-002 follows ADR-002 (expected ADR-003)' \
  "$FX/duplicate.md"
assert_case "a misordered entry is reported" 1 'ADR-003 follows ADR-001 (expected ADR-002)' \
  "$FX/out-of-order.md"
assert_case "a first entry other than ADR-001 is reported" 1 \
  'first entry is ADR-002 (expected ADR-001)' "$FX/starts-at-two.md"
assert_case "a file with no ADR headings fails" 1 "no '## ADR-NNN' headings found" \
  "$FX/no-headings.md"

section "the failure line names the file and the line"
gap_line="$(grep -n '^## ADR-004' "$FX/gap.md" | cut -d: -f1)"
run_check "$FX/gap.md"
if [[ "$OUT" == "$FX/gap.md:$gap_line: "* ]]; then
  pass "gap.md break is anchored at $FX/gap.md:$gap_line"
else
  fail "gap.md break is anchored at $FX/gap.md:$gap_line" "$OUT"
fi

section "usage errors exit 2"
assert_case "no argument is a usage error" 2 '-'
assert_case "an unreadable file is a usage error" 2 '-' "$FX/does-not-exist.md"

section "the real DECISIONS.md is contiguous"
assert_case "docs/DECISIONS.md has no gap" 0 'ok: ADR-001..' "$ROOT/docs/DECISIONS.md"

# --- summary ---------------------------------------------------------------

printf '\n%s─────%s\n' "$C_DIM" "$C_OFF"
printf '  %s%d passed%s' "$C_GREEN" "$PASS" "$C_OFF"
[ "$FAIL" -gt 0 ] && printf ', %s%d failed%s' "$C_RED" "$FAIL" "$C_OFF"
printf '\n'
if [ "$FAIL" -gt 0 ]; then
  printf '\n  failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf '    - %s\n' "$n"; done
  exit 1
fi
