#!/usr/bin/env bash
#
# run-azdo-pr-text-tests.sh — Layer-1 tests for scripts/lib/azdo-pr-text.sh
# (#821, Task 1), the draft PR title and description the Azure DevOps driver
# opens its PR with.
#
# Both helpers are pure: no az, no network. The title comes from the work-item
# title or the PR's commit subjects, the body from the agent's closing message in
# the imported result JSON -- the only agent-authored text that crosses the #591
# boundary.
#
# Usage: tests/run-azdo-pr-text-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/azdo-pr-text.sh"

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
  if [[ "$actual" == "$expected" ]]; then pass "$name"; else
    fail "$name" "expected: $expected | actual: $actual"; fi
}
assert_contains() {
  local name="$1" needle="$2" haystack="$3"
  if [[ "$haystack" == *"$needle"* ]]; then pass "$name"; else
    fail "$name" "missing: $needle"; fi
}
assert_not_contains() {
  local name="$1" needle="$2" haystack="$3"
  if [[ "$haystack" != *"$needle"* ]]; then pass "$name"; else
    fail "$name" "unexpected: $needle"; fi
}
# assert_le <name> <limit> <actual> — numeric actual <= limit.
assert_le() {
  local name="$1" limit="$2" actual="$3"
  if (( actual <= limit )); then pass "$name"; else
    fail "$name" "expected <= $limit | actual: $actual"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# shellcheck source=scripts/lib/azdo-pr-text.sh
source "$LIB"

section "azdo_pr_title"

assert_eq "azdo_pr_title_CcWorkItemTitle_UsesIt" "fix(azdo): richer PR text" \
  "$(printf 'test: add failing test\nfeat: x\n' | azdo_pr_title 7 'fix(azdo): richer PR text')"
assert_eq "azdo_pr_title_PlainTitle_UsesFirstNonTestCcCommit" "feat(pr): build body" \
  "$(printf 'test: add failing test\nfeat(pr): build body\nfix: y\n' | azdo_pr_title 7 'Do the thing')"
assert_eq "azdo_pr_title_NoCcAnywhere_FallsBack" "Implement #7: Do the thing" \
  "$(printf 'mock agent change\n' | azdo_pr_title 7 'Do the thing')"
assert_eq "azdo_pr_title_EmptyTitleNoCommits_Bare" "Implement #7" \
  "$(printf '' | azdo_pr_title 7 '')"
assert_eq "azdo_pr_title_ControlCharsInTitle_Stripped" "Implement #7: Do the thing" \
  "$(printf '' | azdo_pr_title 7 $'Do\nthe\x07 thing')"

# A Conventional Commits work-item title answers without needing the commit
# subjects -- but the helper must still drain stdin. The driver pipes `git log`
# into it under `set -o pipefail`, where a producer killed by SIGPIPE turns a
# successful title into a failed pipeline (#660, same class as #280 and #547).
printf 'mock agent change %s\n' 1 2 3 > "$TMP/subjects"
assert_eq "azdo_pr_title_CcTitle_DrainsStdin" "fix(azdo): richer PR text|leftover:" \
  "$( { azdo_pr_title 7 'fix(azdo): richer PR text'; printf '|leftover:'; cat; } < "$TMP/subjects" )"

long="feat: $(printf 'a%.0s' {1..500})"
out="$(printf '' | azdo_pr_title 7 "$long")"
assert_eq "azdo_pr_title_Long_CutTo400" "400" \
  "$(printf '%s' "$out" | python3 -c 'import sys;print(len(sys.stdin.read()))')"
assert_eq "azdo_pr_title_Long_EndsWithEllipsis" "…" "${out: -1}"

section "azdo_pr_body"

# body_for <text> — writes {result:<text>} and runs the helper against it.
body_for() { jq -n --arg r "$1" '{result:$r}' > "$TMP/r.json"; azdo_pr_body 7 "$TMP/r.json"; }
chars() { python3 -c 'import sys;print(len(sys.stdin.buffer.read().decode("utf-8")))'; }
tail_line=$'\n\nImplements work item #7.'
marker=$'\n\n_[truncated; the full agent summary is in the pipeline log]_'

assert_eq "azdo_pr_body_Result_ThenWorkItemLine" \
  $'## Summary\nDid it.\n\nImplements work item #7.' "$(body_for $'## Summary\nDid it.')"
assert_eq "azdo_pr_body_MissingFile_OneLiner" "Implements work item #7." \
  "$(azdo_pr_body 7 "$TMP/nope.json")"
printf 'not json' > "$TMP/bad.json"
assert_eq "azdo_pr_body_NotJson_OneLiner" "Implements work item #7." \
  "$(azdo_pr_body 7 "$TMP/bad.json")"
assert_eq "azdo_pr_body_WhitespaceOnly_FallsBack" "Implements work item #7." \
  "$(body_for $'  \n\t ')"
assert_eq "azdo_pr_body_ControlCharsInResult_Stripped" \
  $'abc\nd\n\nImplements work item #7.' "$(body_for $'a\x1bb\x7fc\nd')"

at_cap="$(printf 'x%.0s' $(seq 1 $(( 4000 - ${#tail_line} ))))"
out="$(body_for "$at_cap")"
assert_eq "azdo_pr_body_ExactlyAtCap_NotTruncated" "4000" "$(printf '%s' "$out" | chars)"
assert_not_contains "azdo_pr_body_ExactlyAtCap_NoMarker" "truncated;" "$out"

out="$(body_for "${at_cap}x")"
assert_le "azdo_pr_body_OneOverCap_Truncated: length" "4000" "$(printf '%s' "$out" | chars)"
assert_eq "azdo_pr_body_OneOverCap_Truncated: ends with marker + line" \
  "${marker}${tail_line}" "${out: -$(( ${#marker} + ${#tail_line} ))}"

# Umlauts at the cut point: the cut counts characters, so it can neither
# overshoot the 4000-character limit nor split a code point.
out="$(body_for "$(printf 'ä%.0s' $(seq 1 5000))")"
assert_le "azdo_pr_body_MultibyteAtCut_CountsCharacters: length" "4000" \
  "$(printf '%s' "$out" | chars)"
assert_contains "azdo_pr_body_MultibyteAtCut_CountsCharacters: marker" "truncated;" "$out"

section "review fixes (#823)"

WJ=$'⁠'
# A Latin-1 commit subject is not UTF-8: the title must still come out.
out="$(printf 'feat: gr\xe4ss\n' | azdo_pr_title 7 'Do the thing'; printf '|rc=%s' "$?")"
assert_eq "azdo_pr_title_NonUtf8Subject_StillTitles" "feat: gr�ss|rc=0" "$out"
out="$(printf '' | azdo_pr_title 7 $'Do the \xe4 thing'; printf '|rc=%s' "$?")"
assert_eq "azdo_pr_title_NonUtf8WorkItemTitle_StillTitles" "Implement #7: Do the � thing|rc=0" "$out"
assert_eq "azdo_pr_title_C1AndBidi_Stripped" "Implement #7: Do the thing" \
  "$(printf '' | azdo_pr_title 7 $'Do\u0085 the‮ thing⁦')"
assert_eq "azdo_pr_title_MentionAndWorkItemRef_Neutralized" "fix: close #${WJ}4711 for @${WJ}lead" \
  "$(printf 'fix: close #4711 for @lead\n' | azdo_pr_title 7 'Do the thing')"
assert_eq "azdo_pr_body_C1AndBidi_Stripped" $'abc\n\nImplements work item #7.' \
  "$(body_for $'a\u0090b‭c⁩')"
assert_eq "azdo_pr_body_MentionAndWorkItemRef_Neutralized" \
  "Fixes #${WJ}4711, ping @${WJ}lead-dev
## Summary kept

Implements work item #7." \
  "$(body_for $'Fixes #4711, ping @lead-dev\n## Summary kept')"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf 'Failed: %s\n' "${FAIL_NAMES[*]}"; exit 1; fi
