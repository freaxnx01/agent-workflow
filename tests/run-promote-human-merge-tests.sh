#!/usr/bin/env bash
#
# run-promote-human-merge-tests.sh — Layer-1 tests for
# scripts/promote-human-merge.sh (#263).
#
# Drives the script against the shared `gh` mock (tests/mocks/gh), reading both
# its argv log and its GH_MOCK_BODY_LOG (the `--body-file` contents) — the
# promotion comment's wording is the behaviour under test, and the argv log
# only records the temp path.
#
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SCRIPT="$ROOT/scripts/promote-human-merge.sh"
MOCKS="$HERE/mocks"

# Hermetic by contract: a GitHub Actions runner exports these and the script
# would otherwise inherit the pipeline's own repo/token.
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
  local hay="$1" needle="$2" name="$3"
  if [[ "$hay" == *"$needle"* ]]; then pass "$name"
  else fail "$name" "expected substring not found: $needle"; fi
}
assert_not_contains() {
  local hay="$1" needle="$2" name="$3"
  if [[ "$hay" != *"$needle"* ]]; then pass "$name"
  else fail "$name" "unexpected substring present: $needle"; fi
}
assert_equals() {
  if [[ "$1" == "$2" ]]; then pass "$3"
  else fail "$3" "expected '$2' got '$1'"; fi
}

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

promote_run() {
  # args: <unverifiable-json> [env VAR=value ...]
  # Prints the gh argv log, then a ---BODY--- separator, then every posted body.
  local owed="$1"; shift
  local log="$tmp/gh.log" body="$tmp/body.log"
  : > "$log"; : > "$body"
  PATH="$MOCKS:$PATH" GH_MOCK_LOG="$log" GH_MOCK_BODY_LOG="$body" \
  GH_TOKEN=x REPO=o/r PR_NUMBER=42 UNVERIFIABLE="$owed" "$@" \
    bash "$SCRIPT"
  cat "$log"
  printf -- '---BODY---\n'
  cat "$body"
}

body_of() { sed -n '/^---BODY---$/,$p' <<<"$1" | sed 1d; }

section "nothing owed — repos with machine gates are unaffected"

for owed in '' '[]'; do
  out="$(promote_run "$owed")"
  assert_contains "$out" 'pr ready 42 --repo o/r' "UNVERIFIABLE='$owed' → promotes"
  assert_not_contains "$out" 'pr edit' "UNVERIFIABLE='$owed' → no label edit"
  assert_not_contains "$out" 'label create' "UNVERIFIABLE='$owed' → no label create"
  assert_equals "$(body_of "$out")" 'Reviewed ✓ — promoted to ready. Merge is yours.' \
    "UNVERIFIABLE='$owed' → exact pre-#263 wording"
done

section "verification owed — label and name what is owed"

out="$(promote_run '[{"item":"Manual playtest","reason":"manual gate"},{"item":"Console empty","reason":"needs a browser"}]')"
assert_contains "$out" 'pr ready 42 --repo o/r' "owed → still promotes"
assert_contains "$out" 'label create needs-manual-verification' "owed → ensures the label exists"
assert_contains "$out" 'pr edit 42 --repo o/r --add-label needs-manual-verification' "owed → labels the PR"
assert_contains "$out" 'verification is still owed' "owed → comment says verification is owed"
assert_contains "$out" '- **Manual playtest** — manual gate' "owed → comment names item 1"
assert_contains "$out" '- **Console empty** — needs a browser' "owed → comment names item 2"
assert_not_contains "$out" 'Reviewed ✓ — promoted to ready. Merge is yours.' "owed → not the unqualified wording"

# A `%` in an item must reach the comment verbatim, not be read as a printf
# format directive.
out="$(promote_run '[{"item":"100% of the checklist","reason":"manual gate"}]')"
assert_contains "$out" '- **100% of the checklist** — manual gate' "a % in an item survives verbatim"

section "malformed UNVERIFIABLE — fail towards the label"

out="$(promote_run 'not json')"
assert_contains "$out" 'pr edit 42 --repo o/r --add-label needs-manual-verification' "malformed → labels (fail towards the label)"
assert_contains "$out" 'its list could not be read' "malformed → fallback line"

out="$(promote_run '{"item":"x"}')"
assert_contains "$out" 'pr edit 42 --repo o/r --add-label needs-manual-verification' "JSON but not an array → labels"
assert_contains "$out" 'its list could not be read' "JSON but not an array → fallback line"

# A non-empty array holding nothing readable is still "owed" — the list is the
# part that was lost, not the signal.
out="$(promote_run '["playtest"]')"
assert_contains "$out" 'pr edit 42 --repo o/r --add-label needs-manual-verification' "array of non-objects → labels"
assert_contains "$out" 'its list could not be read' "array of non-objects → fallback line"

# A forged item cannot break the list into extra bullets.
out="$(promote_run '[{"item":"a\nb","reason":"c"}]')"
assert_contains "$out" '- **a b** — c' "a newline in an item is collapsed to a space"

section "a failing label edit never costs the comment"

printf 'pr edit\n' > "$tmp/fail-edit.txt"
out="$(promote_run '[{"item":"x","reason":"y"}]' env GH_MOCK_FAIL_MAP="$tmp/fail-edit.txt")"
assert_contains "$out" 'verification is still owed' "pr edit fails → comment still posted"
assert_contains "$out" '::warning title=Label not applied::' "pr edit fails → warns"

printf 'pr ready\n' > "$tmp/fail-ready.txt"
out="$(promote_run '[]' env GH_MOCK_FAIL_MAP="$tmp/fail-ready.txt")"
assert_contains "$out" 'Reviewed ✓ — promoted to ready. Merge is yours.' \
  "a redundant gh pr ready is tolerated — the comment still posts"

section "required env"

# `-u` has to precede the NAME=VALUE pairs: env stops reading options at the
# first assignment and would run `-u` as the command (exit 127).
ec=0
env -u REPO PATH="$MOCKS:$PATH" GH_MOCK_LOG="$tmp/gh.log" \
  GH_TOKEN=x PR_NUMBER=42 bash "$SCRIPT" >/dev/null 2>&1 || ec=$?
assert_equals "$ec" "2" "missing REPO → exit 2"

ec=0
env -u PR_NUMBER PATH="$MOCKS:$PATH" GH_MOCK_LOG="$tmp/gh.log" \
  GH_TOKEN=x REPO=o/r bash "$SCRIPT" >/dev/null 2>&1 || ec=$?
assert_equals "$ec" "2" "missing PR_NUMBER → exit 2"

section "the label is defined where the pipeline creates labels"

assert_contains "$(cat "$ROOT/scripts/ensure-issue-labels.sh")" 'create needs-manual-verification' \
  "ensure-issue-labels.sh defines needs-manual-verification"

# --- summary ---------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'; printf '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
