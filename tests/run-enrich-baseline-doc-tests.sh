#!/usr/bin/env bash
#
# run-enrich-baseline-doc-tests.sh — Layer-1 checks pinning the baseline-commit
# rule (#274): every plan `/enrich` and `/enrich-phased` write must open its
# Global Constraints with the commit it was written against, and `/enrich`
# Step 6 must flag (and have you fix) a composed body whose inlined plan lacks
# that line, the same warn-and-fix pattern as the neighbouring Files-line check.
#
# Usage: tests/run-enrich-baseline-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENRICH="$ROOT/commands/enrich.md"
PHASED="$ROOT/commands/enrich-phased.md"

PASS=0
FAIL=0
FAIL_NAMES=()

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}

# nth_section FILE HEADING N — print the body of the Nth occurrence of the
# exact line HEADING, up to the next line starting with "### " or "## ".
# "#### " subsections stay inside, because Step 6's elision rules live in one.
nth_section() {
  awk -v h="$2" -v n="$3" '
    $0 == h { c++; if (c == n) { on = 1; next } }
    on && /^(## |### )/ { exit }
    on { print }' "$1"
}

# check NAME TEXT PATTERN — fixed-string match of PATTERN in TEXT.
check() {
  if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1" "missing: $3"; fi
}

for n in 1 2; do
  label=$([[ $n == 1 ]] && echo GitHub || echo Forgejo)
  # shellcheck disable=SC2016  # the backticks are markdown code spans in the needle, not a substitution
  s4="$(nth_section "$ENRICH" '### Step 4 — Write implementation plan' "$n")"
  if [[ -n "$s4" ]]; then pass "$label Step 4 exists"; else fail "$label Step 4 exists"; fi
  check "$label Step 4 resolves the baseline with merge-base" "$s4" 'git fetch origin && git merge-base HEAD origin/main'
  # shellcheck disable=SC2016  # the backticks are markdown code spans in the needle, not a substitution
  check "$label Step 4 gives the baseline line" "$s4" '- **Baseline is `origin/main` at `<sha>`.**'
  check "$label Step 4 drift check excludes the docs dirs" "$s4" "git log --oneline <sha>..origin/main -- . ':!<specs-dir>' ':!<plans-dir>'"
  check "$label Step 4 tells writing-plans the baseline rule" "$s4" 'Tell writing-plans the baseline rule explicitly'
done

s6="$(nth_section "$ENRICH" '### Step 6 — Update the issue body' 1)"
# shellcheck disable=SC2016  # the backticks are markdown code spans in the needle, not a substitution
check "Step 6 asserts the baseline line survives into the body" "$s6" 'Baseline is `origin/main` at `[0-9a-f]{40}`'
check "Step 6 elision still keeps Global Constraints" "$s6" 'Global Constraints'
if grep -qE -- '\| *grep -[a-zA-Z]*q' <<< "$(grep -F 'Baseline is' <<< "$s6")"; then
  fail "Step 6 baseline assertion does not pipe into grep -q"
else
  pass "Step 6 baseline assertion does not pipe into grep -q"
fi

for n in 1 2; do
  label=$([[ $n == 1 ]] && echo GitHub || echo Forgejo)
  # shellcheck disable=SC2016  # the backticks are markdown code spans in the needle, not a substitution
  pp="$(nth_section "$PHASED" '### Phase `plan`' "$n")"
  if [[ -n "$pp" ]]; then pass "phased $label Phase plan exists"; else fail "phased $label Phase plan exists"; fi
  # shellcheck disable=SC2016  # the backticks are markdown code spans in the needle, not a substitution
  check "phased $label Phase plan requires the baseline line" "$pp" 'Baseline is `origin/main` at `<sha>`'
  # shellcheck disable=SC2016  # the backticks are markdown code spans in the needle, not a substitution
  check "phased $label Phase plan points at /enrich Step 4" "$pp" '`/enrich` Step 4'
done

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
