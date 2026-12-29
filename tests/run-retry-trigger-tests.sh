#!/usr/bin/env bash
#
# run-retry-trigger-tests.sh — Layer-1 test: can scripts/retry-dispatch.sh
# actually start this repo's own agent.yml (#351)?
#
# retry-dispatch.sh ends in `gh workflow run agent.yml -f issue-number=N
# -f attempt=M`. Without a workflow_dispatch trigger GitHub answers HTTP 422,
# the retry never starts, and the issue stays on `ai:failed` for good.
#
# Usage: tests/run-retry-trigger-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
# shellcheck disable=SC2016  # `${{ }}` is Actions expression syntax, not shell
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CALLER="$ROOT/.github/workflows/agent.yml"
RETRY="$ROOT/scripts/retry-dispatch.sh"

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n      %s\n' "$1" "$2"; }

assert_has() {  # <haystack> <needle> <name>
  if [[ "$1" == *"$2"* ]]; then pass "$3"; else fail "$3" "missing: $2"; fi
}

# block <key> — the body of a top-level key in agent.yml, comments dropped.
block() {
  awk -v key="$1:" '
    /^[[:space:]]*#/ { next }
    /^[^[:space:]]/  { inside = ($1 == key); next }
    inside' "$CALLER"
}

triggers="$(block on)"
permissions="$(block permissions)"
jobs="$(block jobs)"

assert_has "$triggers" '  workflow_dispatch:' "agent.yml has a workflow_dispatch trigger"
assert_has "$permissions" 'actions: write' "agent.yml grants actions: write"

# The names come from the script, so a new -f there fails here until the
# caller declares and forwards it.
mapfile -t sent < <(grep -oE -- '-f [a-z-]+=' "$RETRY" | sed -E 's/^-f (.*)=$/\1/' | sort -u)
if [[ "${#sent[@]}" -ge 2 ]]; then
  pass "found the inputs retry-dispatch.sh sends"
else
  fail "found the inputs retry-dispatch.sh sends" "got ${#sent[@]}: ${sent[*]:-}"
fi

for name in "${sent[@]}"; do
  assert_has "$triggers" "      $name:" "input '$name' is declared"
  # Dispatched inputs are strings; agent-implement.yml types both as number (#851).
  assert_has "$jobs" "$name: \${{ inputs.$name && fromJSON(inputs.$name) || " \
    "input '$name' is forwarded as a number"
done

# github.event.label is null on a dispatch, so the guard must admit the event.
# It must keep the label check, or any label on any issue starts a run.
assert_has "$jobs" \
  "if: github.event_name == 'workflow_dispatch' || github.event.label.name == 'ai-implement'" \
  "the job guard admits a dispatch and still checks the label"
assert_has "$jobs" '|| github.event.issue.number }}' "a label event still supplies the issue number"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
