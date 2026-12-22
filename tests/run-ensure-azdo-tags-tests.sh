#!/usr/bin/env bash
#
# run-ensure-azdo-tags-tests.sh — Layer-1 tests for scripts/ensure-azdo-tags.sh.
# curl is mocked via tests/mocks/curl; no network, no live organization.
#
# Usage: tests/run-ensure-azdo-tags-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/ensure-azdo-tags.sh"
MOCKS="$ROOT/tests/mocks"
FIXTURES="$ROOT/tests/fixtures"

PASS=0
FAIL=0
FAIL_NAMES=()
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); printf '  ✗ %s\n' "$1"; [ $# -gt 1 ] && printf '      %s\n' "$2"; return 0; }
assert_eq() { if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1" "expected: $2 | actual: $3"; fi; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# run_script <fixture>... -- [env assignments...]
run_script() {
  local fixtures=()
  while [[ $# -gt 0 && "$1" != "--" ]]; do fixtures+=("$FIXTURES/$1"); shift; done
  [[ $# -gt 0 ]] && shift
  printf '%s\n' "${fixtures[@]}" > "$WORK/seq.txt"
  : > "$WORK/body.txt"; : > "$WORK/argv.txt"
  env PATH="$MOCKS:$PATH" CURL_MOCK_SEQUENCE="$WORK/seq.txt" \
    CURL_MOCK_BODY_LOG="$WORK/body.txt" CURL_MOCK_LOG="$WORK/argv.txt" \
    AZDO_ORG=contoso AZDO_PROJECT='Contoso Project' AZURE_DEVOPS_EXT_PAT=not-a-real-token \
    "$@" bash "$SCRIPT"
}

printf '\n── ensure-azdo-tags ──\n'

rc=0; out=$(run_script azdo-project.json azdo-tag-created.json azdo-tag-exists.json \
              azdo-tag-created.json azdo-tag-created.json -- 2>&1) || rc=$?
assert_eq "EnsureAzdoTags_AllCreatedOrPresent_Exits0" "0" "$rc"
assert_eq "EnsureAzdoTags_CreatesEveryWorkflowTag" \
  '{"name": "ai-implement"},{"name": "enrichment-ongoing"},{"name": "parked"},{"name": "roadmap"}' \
  "$(paste -sd, "$WORK/body.txt")"
assert_eq "EnsureAzdoTags_ResolvesTheProjectOnce" "1" "$(grep -c '_apis/projects/' "$WORK/argv.txt")"
case "$out" in
  *"ai-implement"*"roadmap"*) pass "EnsureAzdoTags_ReportsEachTag" ;;
  *) fail "EnsureAzdoTags_ReportsEachTag" "$out" ;;
esac

rc=0; run_script azdo-project.json azdo-tag-created.json azdo-tag-created.json -- TRIGGER_TAG=go-agent >/dev/null 2>&1 || rc=$?
assert_eq "EnsureAzdoTags_HonoursTriggerTag" '{"name": "go-agent"}' "$(head -n1 "$WORK/body.txt")"

rc=0; run_script azdo-project.json azdo-tag-create-denied.json -- >/dev/null 2>&1 || rc=$?
assert_eq "EnsureAzdoTags_CreateFails_Exits1" "1" "$rc"

rc=0; env -u AZDO_ORG -u AZDO_PROJECT PATH="$MOCKS:$PATH" AZURE_DEVOPS_EXT_PAT=x \
  bash -c "cd '$WORK' && bash '$SCRIPT'" >/dev/null 2>&1 || rc=$?
assert_eq "EnsureAzdoTags_NoContext_Exits2" "2" "$rc"

if grep -q 'not-a-real-token' "$WORK/argv.txt"; then
  fail "EnsureAzdoTags_PatNotInArgv" "found the PAT in argv"
else
  pass "EnsureAzdoTags_PatNotInArgv"
fi

printf '\n  %d passed' "$PASS"
if [ "$FAIL" -gt 0 ]; then
  printf ', %d failed\n' "$FAIL"; printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1
fi
printf '\n'
