#!/usr/bin/env bash
#
# run-host-billing-tests.sh — Layer-1 fixture tests for scripts/lib/host-billing.sh
# (no network). Sources the lib and asserts which billing label this host maps
# to, and what it refuses (#824).
#
# Usage: tests/run-host-billing-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/host-billing.sh"
TMPDIR_T="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_T"' EXIT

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

# shellcheck source=scripts/lib/host-billing.sh disable=SC1091
source "$LIB"

# run_fn <function> <conf-content|-> : prints "<stdout>|<rc>"; '-' = no file.
run_fn() {
  local fn="$1" content="$2" conf="$TMPDIR_T/host.conf" out rc=0
  rm -f "$conf"
  [[ "$content" == "-" ]] || printf '%s' "$content" >"$conf"
  out="$(AGENT_WORKFLOW_HOST_CONF="$conf" "$fn" 2>/dev/null)" || rc=$?
  printf '%s|%s' "$out" "$rc"
}

section "no config"
assert_eq "no file: label empty, rc 0" "|0" "$(run_fn host_billing_label -)"
assert_eq "no file: other empty, rc 0" "|0" "$(run_fn host_billing_other_label -)"

section "valid values"
assert_eq "team" "billing:team|0" "$(run_fn host_billing_label $'billing=team\n')"
assert_eq "team: other is personal" "billing:personal|0" "$(run_fn host_billing_other_label $'billing=team\n')"
assert_eq "personal" "billing:personal|0" "$(run_fn host_billing_label $'billing=personal\n')"
assert_eq "personal: other is team" "billing:team|0" "$(run_fn host_billing_other_label $'billing=personal\n')"
assert_eq "comments, blanks, whitespace" "billing:team|0" \
  "$(run_fn host_billing_label $'# a comment\n\n  # indented\n billing = team \n')"
assert_eq "no trailing newline" "billing:team|0" "$(run_fn host_billing_label 'billing=team')"

section "tolerated"
assert_eq "unrelated key only: empty, rc 0" "|0" "$(run_fn host_billing_label $'other=1\n')"
assert_eq "unrelated key only: other empty, rc 0" "|0" "$(run_fn host_billing_other_label $'other=1\n')"
assert_eq "unknown key beside billing" "billing:personal|0" \
  "$(run_fn host_billing_label $'other=1\nbilling=personal\n')"

section "refused"
assert_eq "wrong case: rc 4" "|4" "$(run_fn host_billing_label $'billing=Team\n')"
assert_eq "empty value: rc 4" "|4" "$(run_fn host_billing_label $'billing=\n')"
assert_eq "bad value: other rc 4" "|4" "$(run_fn host_billing_other_label $'billing=Team\n')"
assert_eq "unreadable file: rc 4" "|4" "$(
  conf="$TMPDIR_T/dir.conf"; mkdir -p "$conf"
  out="$(AGENT_WORKFLOW_HOST_CONF="$conf" host_billing_label 2>/dev/null)" || rc=$?
  printf '%s|%s' "$out" "${rc:-0}")"
err="$(printf 'billing=Team\n' >"$TMPDIR_T/e.conf"; AGENT_WORKFLOW_HOST_CONF="$TMPDIR_T/e.conf" host_billing_label 2>&1 || true)"
case "$err" in
  *"e.conf"*"Team"*) pass "the error names file and value" ;;
  *) fail "the error names file and value" "error was: $err" ;;
esac

printf '\n%s──────────%s\n' "$C_DIM" "$C_OFF"
printf 'passed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
