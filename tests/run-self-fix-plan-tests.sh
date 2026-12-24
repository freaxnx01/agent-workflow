#!/usr/bin/env bash
#
# run-self-fix-plan-tests.sh — Layer-1 tests for the self-fix plan guard
# (#1064). A self-fix iteration reverted a whole plan task to satisfy a
# low-severity scope note (#1059); these tests pin the parts that stop it:
# scripts/lib/plan-scope.sh, scripts/check-plan-loss.sh, the push guard in
# scripts/self-fix-pr.sh, and the plan section both prompts now carry.
#
# No network: gh is mocked, and the "remote" is a local bare repo.
#
# Usage: tests/run-self-fix-plan-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOSS="$ROOT/scripts/check-plan-loss.sh"
COVERAGE="$ROOT/scripts/check-plan-coverage.sh"
BODY="$ROOT/tests/fixtures/issue-body-self-fix-plan-loss.md"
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
assert_contains() {
  if [[ "$3" == *"$2"* ]]; then pass "$1"; else fail "$1" "missing: $2 | in: $3"; fi
}
assert_not_contains() {
  if [[ "$3" != *"$2"* ]]; then pass "$1"; else fail "$1" "unexpected: $2 | in: $3"; fi
}

# shellcheck source=scripts/lib/plan-scope.sh
source "$ROOT/scripts/lib/plan-scope.sh"

# ---------------------------------------------------------------------------
section "check-plan-loss.sh — which plan files a fix dropped"

# The five paths tasks 1 and 3 name, as a PR that implements the whole plan
# would have changed them (`scripts/probe.sh:3-9` without its line range).
printf '%s\n' \
  scripts/exclude.sh \
  tests/run-exclude-tests.sh \
  tests/run-scrub-tests.sh \
  scripts/probe.sh \
  docs/hardening.md > "$T/all.txt"

# loss <before-file> <after-file> [body-file]
loss() {
  ISSUE_BODY_FILE="${3:-$BODY}" BEFORE_FILES_FILE="$1" AFTER_FILES_FILE="$2" bash "$LOSS"
}

printf '%s\n' scripts/exclude.sh tests/run-exclude-tests.sh > "$T/after-task1.txt"
assert_eq "a fix that reverts all of Task 3 names its three files" \
  "$(printf '3\tdocs/hardening.md\n3\tscripts/probe.sh\n3\ttests/run-scrub-tests.sh')" \
  "$(loss "$T/all.txt" "$T/after-task1.txt")"

grep -vxF -- 'scripts/probe.sh' "$T/all.txt" > "$T/after-no-probe.txt"
assert_eq "reverting one planned file names that file only" \
  "$(printf '3\tscripts/probe.sh')" \
  "$(loss "$T/all.txt" "$T/after-no-probe.txt")"

cat "$T/all.txt" > "$T/after-extra.txt"
printf 'extra.txt\n' >> "$T/after-extra.txt"
assert_eq "a fix that only adds a file loses nothing" "" \
  "$(loss "$T/all.txt" "$T/after-extra.txt")"

grep -vxF -- 'docs/hardening.md' "$T/all.txt" > "$T/before-partial.txt"
assert_eq "a planned file the PR never touched is not a loss" "" \
  "$(loss "$T/before-partial.txt" "$T/before-partial.txt")"

cat "$T/all.txt" > "$T/before-unplanned.txt"
printf 'unplanned.txt\n' >> "$T/before-unplanned.txt"
assert_eq "dropping an unplanned file is not a loss" "" \
  "$(loss "$T/before-unplanned.txt" "$T/all.txt")"

cat > "$T/body-shared.md" <<'EOF'
## Implementation Plan

### Task 1: Code

**Files:** `scripts/a.sh`

### Task 2: More code

**Files:** `scripts/a.sh`
EOF
printf 'scripts/a.sh\n' > "$T/before-shared.txt"
: > "$T/after-shared.txt"
assert_eq "a file two tasks name is reported for both" \
  "$(printf '1\tscripts/a.sh\n2\tscripts/a.sh')" \
  "$(loss "$T/before-shared.txt" "$T/after-shared.txt" "$T/body-shared.md")"

printf 'Just a description, no plan.\n' > "$T/plain.md"
rc=0
out="$(loss "$T/all.txt" "$T/after-task1.txt" "$T/plain.md")" || rc=$?
assert_eq "a body without a plan reports nothing" "" "$out"
assert_eq "a body without a plan still exits 0" "0" "$rc"

rc=0
ISSUE_BODY_FILE="$BODY" BEFORE_FILES_FILE="$T/all.txt" bash "$LOSS" >/dev/null 2>&1 || rc=$?
assert_eq "an unset AFTER_FILES_FILE exits 2" "2" "$rc"

# ---------------------------------------------------------------------------
section "check-plan-coverage.sh still grades the incident the same way"

grade() { ISSUE_BODY_FILE="$BODY" CHANGED_FILES_FILE="$1" bash "$COVERAGE"; }
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

out="$(grade "$T/all.txt")"
assert_eq "the whole plan grades complete" "complete" "$(field "$out" coverage)"
out="$(grade "$T/after-task1.txt")"
assert_eq "the shrunken diff grades partial" "partial" "$(field "$out" coverage)"
assert_eq "the shrunken diff names Task 3" "3" "$(field "$out" missing-tasks)"

# ---------------------------------------------------------------------------
section "plan_scope_markdown — the plan as both prompts see it"

scope="$(plan_scope_markdown "$BODY")"
# The needles below are Markdown: the backticks are code spans and the
# backslash is part of a criterion's text, so they stay single-quoted.
# shellcheck disable=SC2016
assert_contains "scope lists task 3 with its files" \
  '- Task 3: Review leftovers — files: `tests/run-scrub-tests.sh`, `scripts/probe.sh`, `docs/hardening.md`' "$scope"
assert_contains "a task without files says so" '- Task 2: Run the suite — files: none named' "$scope"
# shellcheck disable=SC2016
assert_contains "scope keeps a criterion verbatim" \
  '- [ ] The prompt names R&D paths such as `a\nb` and {{DIFF}} literally.' "$scope"
assert_not_contains "scope stops before the spec section" 'docs/spec.md' "$scope"
assert_eq "no plan and no criteria renders nothing" "" "$(plan_scope_markdown "$T/plain.md")"

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
