#!/usr/bin/env bash
#
# run-usage-pressure-tests.sh — Layer-1 tests for scripts/lib/usage-pressure.sh
# and the /route command text that uses it (#192).
#
# Usage: tests/run-usage-pressure-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
# shellcheck disable=SC2016  # backticks and $vars in single quotes are literal text
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/usage-pressure.sh"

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
assert_has() {
  if [[ "$3" == *"$2"* ]]; then pass "$1"; else fail "$1" "missing: $2 | in: $3"; fi
}

# shellcheck source=../scripts/lib/usage-pressure.sh
source "$LIB"

section "usage_pressure_for"
while IFS='|' read -r pct hours want; do
  assert_eq "used='$pct' hours='$hours' -> $want" "$want" "$(usage_pressure_for "$pct" "$hours")"
done <<'CASES'
0|100|ok
79|100|ok
79.9|100|ok
80|49|high
80|48|ok
80%|49|high
94|10|ok
95|1|high
95||high
100|0|high
50||ok
80||unknown
94||unknown
08|100|ok
|100|unknown
abc|100|unknown
-5|100|unknown
80|soon|unknown
96|-3|unknown
50|-3|unknown
150|100|unknown
CASES
assert_eq "no arguments -> unknown" "unknown" "$(usage_pressure_for)"

section "/route text"
# The GitHub section only, joined to one line so wrapping does not matter.
github="$(sed -n '/^## GitHub$/,/^## Forgejo$/p' "$ROOT/commands/route.md" | tr '\n' ' ' | tr -s ' ')"
step3b="${github#*### Step 3b}"; step3b="${step3b%%### Step 4 *}"
step5="${github#*### Step 5}"

assert_has "Step 3b exists" '### Step 3b — Check weekly Claude usage' "$github"
assert_has "Step 3b sources the library" 'scripts/lib/usage-pressure.sh' "$step3b"
assert_has "Step 3b calls the function" 'usage_pressure_for' "$step3b"
assert_has "no answer is unknown" 'No answer or "skip" is `unknown`' "$step3b"
assert_has "unknown changes nothing" 'On `ok` or `unknown`, change nothing' "$step3b"
assert_has "high prefers OpenCode" 'instead of `/gh:assign <N> claude`' "$step3b"
assert_has "high drops Opus" 'recommend `model:sonnet` where Step 4b says `model:opus`' "$step3b"
assert_has "existing labels win" 'label already on the issue wins' "$step3b"
assert_has "fallback stays" 'falls back to `agent:claude` + `model:sonnet`' "$step3b"
assert_has "Step 5 prints usage" 'Weekly Claude usage:' "$step5"
if grep -qE '\$[0-9]' "$ROOT/commands/route.md"; then
  fail "route.md has no positional parameters"
else
  pass "route.md has no positional parameters"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'; printf '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
