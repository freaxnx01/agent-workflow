#!/usr/bin/env bash
#
# run-test-callee-concurrency-tests.sh — Layer-1 tests for the concurrency
# groups of the reusable workflows that the *.test.yml workflows call (#1028).
# The callers pass fixed stub numbers, so a group keyed on the number alone is
# shared by every PR's test run. No network, no gh.
#
# Usage: tests/run-test-callee-concurrency-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WF="$ROOT/.github/workflows"

PASS=0
FAIL=0

section() { printf '\n── %s ──\n' "$1"; }
assert_eq() {
  if [[ "$3" == "$2" ]]; then
    PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"
  else
    FAIL=$((FAIL + 1)); printf '  ✗ %s\n      expected: %s\n      actual:   %s\n' "$1" "$2" "$3"
  fi
}

# concurrency_groups <workflow> — every concurrency group, workflow and job level.
concurrency_groups() {
  python3 - "$1" <<'PY'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for block in [d, *d["jobs"].values()]:
    if "concurrency" in block:
        print(block["concurrency"]["group"])
PY
}

# callers_missing <test-workflow> <callee-file> <input>... — "ok" when at least
# one job calls the callee and all of them set every input to a truthy value;
# otherwise the offending job ids, or "no callers".
callers_missing() {
  python3 - "$@" <<'PY'
import sys, yaml
path, callee, *inputs = sys.argv[1:]
jobs = yaml.safe_load(open(path))["jobs"]
callers = {n: j.get("with") or {} for n, j in jobs.items()
           if j.get("uses", "").endswith("/" + callee)}
bad = [n for n, w in callers.items() if not all(w.get(i) for i in inputs)]
print("no callers" if not callers else " ".join(bad) or "ok")
PY
}

section "stub runs append the ref; real runs keep the group"
# shellcheck disable=SC2016  # literal GitHub Actions expressions, not shell
{
  assert_eq "agent-implement.yml" \
    'claude-implement-${{ github.repository }}-${{ inputs.issue-number }}${{ inputs.dry-run && inputs.stub-claude && format('"'-{0}'"', github.ref) || '"''"' }}' \
    "$(concurrency_groups "$WF/agent-implement.yml")"
  assert_eq "agent-review.yml" \
    'agent-review-${{ github.repository }}-${{ inputs.pr-number }}${{ inputs.stub-review-verdict != '"''"' && format('"'-{0}'"', github.ref) || '"''"' }}' \
    "$(concurrency_groups "$WF/agent-review.yml")"
  assert_eq "chain-dispatch.yml" \
    'chain-dispatch-${{ github.repository }}-${{ inputs.closed-pr-number }}${{ inputs.stub-mode && format('"'-{0}'"', github.ref) || '"''"' }}' \
    "$(concurrency_groups "$WF/chain-dispatch.yml")"
  assert_eq "backlog-milestone.yml" \
    'backlog-milestone-${{ github.repository }}-${{ inputs.issue-number }}${{ inputs.stub-mode && format('"'-{0}'"', github.ref) || '"''"' }}' \
    "$(concurrency_groups "$WF/backlog-milestone.yml")"
}

section "every test caller sets the inputs that switch the ref suffix on"
assert_eq "agent-implement.test.yml" "ok" \
  "$(callers_missing "$WF/agent-implement.test.yml" agent-implement.yml dry-run stub-claude)"
assert_eq "agent-review.test.yml" "ok" \
  "$(callers_missing "$WF/agent-review.test.yml" agent-review.yml stub-review-verdict)"
assert_eq "chain-dispatch.test.yml" "ok" \
  "$(callers_missing "$WF/chain-dispatch.test.yml" chain-dispatch.yml stub-mode)"
assert_eq "backlog-milestone.test.yml" "ok" \
  "$(callers_missing "$WF/backlog-milestone.test.yml" backlog-milestone.yml stub-mode)"

section "the caller check reports what it should"
assert_eq "a caller without the input is named" "call-single-blocker call-multi-blocker-partial call-depth-cap call-paused" \
  "$(callers_missing "$WF/chain-dispatch.test.yml" chain-dispatch.yml no-such-input)"
assert_eq "a workflow without callers is not ok" "no callers" \
  "$(callers_missing "$WF/chain-dispatch.test.yml" no-such-workflow.yml stub-mode)"

section "the test workflows' own groups cancel an older run of the same ref"
for name in agent-implement agent-review chain-dispatch backlog-milestone; do
  own="$(python3 -c '
import sys, yaml
c = yaml.safe_load(open(sys.argv[1]))["concurrency"]
print("github.ref" in c["group"], c["cancel-in-progress"])
' "$WF/$name.test.yml")"
  assert_eq "$name.test.yml" "True True" "$own"
done

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
