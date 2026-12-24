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
# grep reads the file directly — no producer process to SIGPIPE (#660).
assert_file_matches() {
  local file="$1" pattern="$2" name="$3"
  if grep -qE -- "$pattern" "$file"; then pass "$name"
  else fail "$name" "no line matching: $pattern"; fi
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

# GH_TOKEN is not required: `just test-act` runs the gates with no
# GITHUB_TOKEN, so the step's `${{ github.token }}` is empty there and the gh
# mock carries the call. Requiring it would fail the whole Layer-2 gate job.
ec=0
: > "$tmp/gh.log"
env -u GH_TOKEN PATH="$MOCKS:$PATH" GH_MOCK_LOG="$tmp/gh.log" \
  REPO=o/r PR_NUMBER=42 bash "$SCRIPT" >/dev/null 2>&1 || ec=$?
assert_equals "$ec" "0" "no GH_TOKEN (ambient gh auth) → still exits 0"
assert_contains "$(cat "$tmp/gh.log")" 'pr ready 42 --repo o/r' "no GH_TOKEN → still promotes"

section "truncation is named, never silent"

# review-pr.sh caps the array at 10 and each field at 300 characters, and this
# script caps again. A reader who is not told cannot act on owed check 11.
long_item="$(printf 'x%.0s' {1..320})"
out="$(promote_run "$(jq -nc --arg i "$long_item" '[{item: $i, reason: "manual gate"}]')")"
assert_contains "$out" '…** — manual gate' "an over-long item is clipped with an ellipsis"

out="$(promote_run "$(jq -nc '[range(10) | {item: "check \(.)", reason: "manual gate"}]')")"
assert_contains "$out" '- **check 9** — manual gate' "exactly at the cap → every item is listed"
assert_not_contains "$out" 'this list is capped' "exactly at the cap → no truncation line"

out="$(promote_run "$(jq -nc '[range(12) | {item: "check \(.)", reason: "manual gate"}]')")"
assert_contains "$out" '- **check 9** — manual gate' "over the cap → the 10th item is listed"
assert_not_contains "$out" '- **check 10** — manual gate' "over the cap → the 11th item is dropped"
assert_contains "$out" '… and 2 more owed — this list is capped at 10' \
  "over the cap → the comment counts what it dropped"

section "the label is defined where the pipeline creates labels"

# The script and ensure-issue-labels.sh must agree on name, colour and
# description — the header comment in both says "keep the two in step", and
# only this assertion makes that enforceable. The behavioural check that the
# label is actually created lives with the other labels, in
# tests/run-script-tests.sh's `ensure-issue-labels` section.
script_color="$(sed -n 's/^LABEL_COLOR=//p' "$SCRIPT")"
script_description="$(sed -n 's/^LABEL_DESCRIPTION="\(.*\)"$/\1/p' "$SCRIPT")"
labels_line="$(sed -n 's/^create needs-manual-verification *//p' "$ROOT/scripts/ensure-issue-labels.sh")"
assert_equals "$labels_line" "$script_color \"$script_description\"" \
  "ensure-issue-labels.sh defines needs-manual-verification with the same colour and description"

section "workflow wiring — both human-merge gates promote through the script"

# The step body of `Promote draft to ready`, up to the next step. awk reads the
# file directly, so its `exit` has no producer to SIGPIPE (#831).
promotion_step() {
  awk '/- name: Promote draft to ready \(human-merge/{on = 1; print; next}
       on && /^      - name: /{exit}
       on' "$1"
}

for wf in agent-implement.yml agent-review.yml; do
  step="$(promotion_step "$ROOT/.github/workflows/$wf")"
  assert_contains "$step" 'run: bash .claude-pipeline/scripts/promote-human-merge.sh' \
    "$wf promotes through promote-human-merge.sh"
  assert_contains "$step" 'UNVERIFIABLE:' "$wf passes the owed list to the script"
  assert_not_contains "$step" 'gh pr comment' "$wf keeps no inline promotion comment"
  # Agent-controlled text reaches the script through `env:` only: a `${{ }}`
  # inside `run:` is substituted into the script source before bash sees it.
  # shellcheck disable=SC2016  # GitHub Actions expression syntax, searched
  # for literally in the workflow — not a shell expansion.
  assert_not_contains "$(sed -n 's/^ *run: //p' <<<"$step")" '${{' \
    "$wf promotion run: interpolates no expression"
done

# Without the producer job's output the env above is always empty, and the
# label could never be applied in a real run.
assert_file_matches "$ROOT/.github/workflows/agent-implement.yml" \
  '^ +unverifiable: +\$\{\{ steps\.self_fix\.outputs\.unverifiable \|\| steps\.review\.outputs\.unverifiable \}\}$' \
  "ai_review_human_merge exports the final review's owed list (self-fix wins)"
assert_file_matches "$ROOT/.github/workflows/agent-implement.yml" \
  '^ +UNVERIFIABLE: +\$\{\{ needs\.ai_review_human_merge\.outputs\.unverifiable \}\}$' \
  "the implement gate reads the owed list from its producer job"
assert_file_matches "$ROOT/.github/workflows/agent-review.yml" \
  '^ +unverifiable: +\$\{\{ steps\.review\.outputs\.unverifiable \}\}$' \
  "the review job exports the review's owed list"
assert_file_matches "$ROOT/.github/workflows/agent-review.yml" \
  '^ +UNVERIFIABLE: +\$\{\{ needs\.review\.outputs\.unverifiable \}\}$' \
  "the review gate reads the owed list from its producer job"

# --- summary ---------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'; printf '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
