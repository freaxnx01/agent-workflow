# Per-ref callee concurrency in test runs (#1028) Implementation Plan

> **For agentic workers:** Implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Test runs of different PRs no longer cancel each other through the called workflows' concurrency groups.

**Architecture:** Four reusable workflows key their concurrency group on an issue or PR number, and the test workflows pass fixed stub numbers. In stub runs the group gets the caller's ref appended. Real runs keep their exact group.

**Tech Stack:** GitHub Actions YAML; Bash and `python3` with PyYAML for the Layer-1 test.

**Spec:** `docs/superpowers/specs/2026-12-22-test-callee-concurrency-design.md`

## Global Constraints

- Real (non-stub) runs keep their exact group string: the suffix must evaluate to `''`.
- Do not change any `cancel-in-progress` value, stub number or `permissions:` block.
- Do not add a workflow input.
- Do not change the `*.test.yml` workflows' own concurrency groups. They are already per ref.
- `actionlint` and `shellcheck -x -e SC1091` must pass.

## Review Focus

- `stub-claude: true` with `dry-run: false` can write to a real issue, so it must keep the per-issue group.
- A new test caller that forgets the stub inputs would share a group across PRs again. The test must catch it.
- `backlog-milestone.yml` has its concurrency block on the job, not on the workflow.

---

### Task 1: Append the ref to the callee groups in stub runs

**Files:** `.github/workflows/agent-implement.yml`, `.github/workflows/agent-review.yml`, `.github/workflows/chain-dispatch.yml`, `.github/workflows/backlog-milestone.yml`, `.github/workflows/agent-review.test.yml`, `tests/run-test-callee-concurrency-tests.sh`, `CHANGELOG.md`

- Create: `tests/run-test-callee-concurrency-tests.sh`
- Modify: `.github/workflows/agent-implement.yml`
- Modify: `.github/workflows/agent-review.yml`
- Modify: `.github/workflows/chain-dispatch.yml`
- Modify: `.github/workflows/backlog-milestone.yml`
- Modify: `.github/workflows/agent-review.test.yml`
- Modify: `CHANGELOG.md`

- [ ] **Step 1: Write the failing test**

Create `tests/run-test-callee-concurrency-tests.sh` and make it executable. `tests/run-all.sh` finds it by name.

```bash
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
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash tests/run-test-callee-concurrency-tests.sh`
Expected: exit 1. The four assertions of the first section fail; all others pass.

- [ ] **Step 3: Change the four groups**

Replace only the `group:` line of each file. In `backlog-milestone.yml` it is on the `milestone` job.

`.github/workflows/agent-implement.yml`, with this comment above `concurrency:`:

```yaml
# Stub runs (agent-implement.test.yml) pass fixed issue numbers, so their group
# also carries the ref. Otherwise one PR's test run cancels another's (#1028).
# Real runs get no suffix and stay exclusive per issue.
concurrency:
  group: claude-implement-${{ github.repository }}-${{ inputs.issue-number }}${{ inputs.dry-run && inputs.stub-claude && format('-{0}', github.ref) || '' }}
```

`.github/workflows/agent-review.yml`:

```yaml
  group: agent-review-${{ github.repository }}-${{ inputs.pr-number }}${{ inputs.stub-review-verdict != '' && format('-{0}', github.ref) || '' }}
```

`.github/workflows/chain-dispatch.yml`:

```yaml
  group: chain-dispatch-${{ github.repository }}-${{ inputs.closed-pr-number }}${{ inputs.stub-mode && format('-{0}', github.ref) || '' }}
```

`.github/workflows/backlog-milestone.yml`:

```yaml
      group: backlog-milestone-${{ github.repository }}-${{ inputs.issue-number }}${{ inputs.stub-mode && format('-{0}', github.ref) || '' }}
```

In the last three files, put this comment above the `concurrency:` key, at the key's indentation:

```yaml
# Stub runs pass fixed numbers, so their group also carries the ref (#1028).
```

- [ ] **Step 4: Correct the header of `agent-review.test.yml`**

Replace the paragraph that starts with `# The numbers 9101–9106 are fixed` and ends with `# cancelled one; it is a collision, not a failure of the workflow under test.` with:

```yaml
# The numbers 9101–9106 are fixed, but in stub runs the callee's group also
# carries the ref, so runs of different PRs do not collide (#1028).
```

Keep the paragraph above it. Numbers must still be unique within one run.

- [ ] **Step 5: Run the tests and lint**

Run: `bash tests/run-test-callee-concurrency-tests.sh`
Expected: `failed: 0`, exit 0.

Run: `bash tests/run-all.sh`
Expected: exit 0.

Run: `just lint-shell`
Expected: `shellcheck` and `actionlint` pass. If `pre-commit` is missing, run `shellcheck -x -e SC1091 tests/run-test-callee-concurrency-tests.sh` and `actionlint` directly.

- [ ] **Step 6: Add the changelog entry**

In `CHANGELOG.md`, add under `## [Unreleased]` → `### Fixed` at the **top** of the file. Create both headings above the newest release if they are missing. Do not use an older `## [Unreleased]` further down.

```markdown
- **ci:** Layer-2 test runs of different PRs no longer cancel each other. The
  called workflows' concurrency groups were keyed on fixed stub numbers; in stub
  runs they now also carry the ref. Real runs are unchanged (#1028).
```

- [ ] **Step 7: Commit**

```bash
git add .github/workflows/agent-implement.yml .github/workflows/agent-review.yml \
  .github/workflows/chain-dispatch.yml .github/workflows/backlog-milestone.yml \
  .github/workflows/agent-review.test.yml \
  tests/run-test-callee-concurrency-tests.sh CHANGELOG.md
git commit -m "fix(ci): stop test runs of different PRs cancelling each other"
```

### Task 2: Hand over the live check

**Files:** none (verification only)

- [ ] **Step 1: Note the live check in the PR description**

Layer 1 cannot prove how GitHub schedules runs. Add this to the PR's Testing section for the reviewer:

- Two overlapping `agent-implement-test` runs on different branches that both contain this change finish without a `Canceling since a higher priority waiting request` annotation.
- A second push to one of these branches' PRs cancels that PR's older run.
- An open PR whose last run predates this change needs a new run before it stops colliding.
