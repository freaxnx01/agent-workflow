#!/usr/bin/env bash
#
# run-classify-billing-tests.sh — Layer-1 tests for scripts/classify-billing.sh
# (#824). Labels are injected via ISSUE_LABELS, so no network is touched.
#
# Usage: tests/run-classify-billing-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/classify-billing.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0; FAIL_NAMES=()
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '%s\n' "$2" | sed 's/^/      /'; return 0; }

# run_case <labels> <has_team> <has_personal> — sets OUT (stdout), BILLING.
run_case() {
  local out_file="$T/github-output"
  : > "$out_file"
  OUT="$(ISSUE_LABELS="$1" HAS_TEAM_TOKEN="$2" HAS_PERSONAL_TOKEN="$3" \
    GITHUB_OUTPUT="$out_file" bash "$SCRIPT" 2>&1)"
  BILLING="$(sed -n 's/^billing=//p' "$out_file")"
}

assert_billing() { # name want
  if [[ "$BILLING" == "$2" ]]; then pass "$1"; else fail "$1" "want billing=$2, got '$BILLING'"$'\n'"$OUT"; fi
}
assert_warns() { # name pattern
  if grep -q '^::warning::.*'"$2" <<< "$OUT"; then pass "$1"; else fail "$1" "no ::warning:: matching $2"$'\n'"$OUT"; fi
}
assert_no_warn() {
  if grep -q '::warning::' <<< "$OUT"; then fail "$1" "$OUT"; else pass "$1"; fi
}

echo "classify-billing.sh"

run_case $'bug\nenhancement' true true
assert_billing "no billing label -> default" default
assert_no_warn "no billing label -> no warning"

run_case 'billing:team' true false
assert_billing "billing:team with team token -> team" team

run_case 'billing:personal' false true
assert_billing "billing:personal with personal token -> personal" personal

run_case $'billing:team\nbilling:personal' true true
assert_billing "both labels -> default" default
assert_warns "both labels -> warning" 'billing:team'

run_case 'billing:team' false true
assert_billing "team label, team token missing -> default" default
assert_warns "team label, team token missing -> warning names secret" 'CLAUDE_CODE_OAUTH_TOKEN_TEAM'

run_case 'billing:personal' true false
assert_billing "personal label, token missing -> default" default
assert_warns "personal label, token missing -> warning names secret" 'CLAUDE_CODE_OAUTH_TOKEN_PERSONAL'

run_case 'billing:foo' true true
assert_billing "unknown billing:foo -> default" default

run_case $'ai-implement\nbilling:team\nagent:claude' true false
assert_billing "unrelated labels alongside are ignored" team

run_case 'billing:team billing:personal' true true
assert_billing "space-separated labels parsed" default

run_case '' true true
assert_billing "empty ISSUE_LABELS means no labels" default

# unset token flags behave as false
OUT="$(ISSUE_LABELS='billing:team' GITHUB_OUTPUT="$T/o2" bash "$SCRIPT" 2>&1)"
if grep -q '^billing=default' "$T/o2"; then pass "unset HAS_* treated as false"; else fail "unset HAS_* treated as false" "$OUT"; fi

# usage error
rc=0
env -u ISSUE_LABELS -u ISSUE_NUMBER bash "$SCRIPT" >/dev/null 2>&1 || rc=$?
if [[ "$rc" -eq 2 ]]; then pass "neither ISSUE_LABELS nor ISSUE_NUMBER -> exit 2"; else fail "neither ISSUE_LABELS nor ISSUE_NUMBER -> exit 2" "got $rc"; fi

echo
printf 'passed: %d  failed: %d\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]] || { printf 'failed: %s\n' "${FAIL_NAMES[*]}"; exit 1; }
