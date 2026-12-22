# Label-event trigger guard (#365) Implementation Plan

> **For agentic workers:** Implement task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Guard the invariant behind #365's AC with a regression test. Every `issues: labeled` caller of `agent-implement.yml` that this repo ships or documents must filter its job on the `ai-implement` label and carry no workflow-level `concurrency:`. With both in place, a non-trigger label event cannot cancel a live implement or review run.

**Architecture:** Test-only change. Add one section to `tests/run-caller-permissions-tests.sh`, which already enumerates all three caller sources: the `docs/CONSUMER-SETUP.md` fences via `yaml_fences`, the `scripts/onboard-consumer.sh` stub via `onboard_stub`, and `.github/workflows/agent.yml`. No workflow file changes.

**Tech Stack:** Bash 5, Layer-1 fixture tests (`tests/run-all.sh` discovers `run-*-tests.sh`).

**Global Constraints:**
- Do not edit any file under `.github/workflows/`. The root cause of #365, the review job's former 10-minute cap, is already fixed by #474/#476 and guarded at `tests/run-script-tests.sh:1942`.
- Do not change `/gh:implement`'s separate `gh issue edit` calls (#301, AC 4).
- Match the file's existing `pass` / `fail` helper style. `set -euo pipefail` stays.

---

### Task 1: Assert the trigger filter and no workflow-level concurrency on every agent caller

**Files:** `tests/run-caller-permissions-tests.sh`

**Interfaces:** new helper `assert_trigger_guarded <name>`, which reads a caller workflow on stdin.

- [ ] **Step 1: Write the test**

Insert this block in `tests/run-caller-permissions-tests.sh` directly **before** the `# --- summary ---` line:

```bash
# --- #365: a non-trigger label event cannot evict a live run -------------
#
# Every `issues: labeled` caller of agent-implement.yml must
#   1. skip its job unless the label is ai-implement, and
#   2. carry NO workflow-level `concurrency:`.
# A caller job skipped by its `if:` never expands the reusable workflow, so it
# never enters the callee's `claude-implement-<repo>-<issue>` group. A
# workflow-level group on the caller would be evaluated before the job `if:`
# and let every skipped label run cancel the live one, which is what #365
# feared. (#365's actual cancellation was the review job's old 10-minute cap,
# fixed by #474/#476.)
section "#365 trigger filter"

assert_trigger_guarded() {  # <name> — caller workflow on stdin
  local body
  body="$(cat)"
  if [[ "$body" == *"if: github.event.label.name == 'ai-implement'"* ]]; then
    pass "$1: job filtered on the ai-implement label"
  else
    fail "$1: job filtered on the ai-implement label" "no ai-implement label filter"
  fi
  if grep -q '^concurrency:' <<<"$body"; then
    fail "$1: no workflow-level concurrency" "found a top-level concurrency: block"
  else
    pass "$1: no workflow-level concurrency"
  fi
}

n=0
while IFS= read -r -d '' stub; do
  n=$((n + 1))
  assert_trigger_guarded "CONSUMER-SETUP.md agent stub #$n" < <(printf '%s' "$stub")
done < <(yaml_fences "$ROOT/docs/CONSUMER-SETUP.md" 'agent-implement[.]yml@')
if (( n >= 1 )); then pass "#365: found the documented agent stub"; else fail "#365: found the documented agent stub" "no fence matched"; fi

assert_trigger_guarded "onboard-consumer.sh agent stub" < <(onboard_stub build_agent_yml)
assert_trigger_guarded "this repo's own agent.yml" < "$ROOT/.github/workflows/agent.yml"
```

- [ ] **Step 2: Run it and confirm it passes on current `main`**

Run: `bash tests/run-caller-permissions-tests.sh`
Expected: the `#365 trigger filter` section prints 7 `✓` lines (2 per caller × 3 callers + the fence-found check) and the file exits 0. This is a regression guard for an invariant that already holds, so it is green from the start. Step 3 proves it can fail.

- [ ] **Step 3: Prove each assertion can fail (mutation check, then revert)**

Temporarily add `concurrency:\n  group: x` at the top level of `.github/workflows/agent.yml` and run the file again. Expected: `this repo's own agent.yml: no workflow-level concurrency` fails and the exit code is 1. Revert with `git checkout -- .github/workflows/agent.yml`. Then temporarily change `'ai-implement'` in `agent.yml`'s `if:` to `'ai-implementx'`. Expected: the label-filter assertion fails. Revert again. **Do not commit either mutation.** `git status` must show only the test file modified.

- [ ] **Step 4: Update the file header comment**

In the header comment at the top of `tests/run-caller-permissions-tests.sh`, after the paragraph ending `…and 38 consumer stubs did not.`, add:

```bash
#
# It also guards #365's trigger invariant: every agent caller filters its job
# on the ai-implement label and has no workflow-level concurrency, so a
# non-trigger label event cannot cancel a live implement/review run.
```

- [ ] **Step 5: Run the full suite and lint**

Run: `bash tests/run-all.sh` and `shellcheck -x -e SC1091 tests/run-caller-permissions-tests.sh`
Expected: all pass, no shellcheck findings.

- [ ] **Step 6: Commit**

```bash
git add tests/run-caller-permissions-tests.sh
git commit -m "test(pipeline): guard the ai-implement trigger filter on every agent caller (#365)"
```

### Task 2: Verify the acceptance criteria against the evidence

**Files:** none (verification only)

- [ ] **Step 1: Confirm the review-job cap guard is still present**

Run: `grep -nE '^    timeout-minutes: 45$' .github/workflows/agent-implement.yml`
Expected: two lines, one per review job. They are covered by `tests/run-script-tests.sh:1942`.

- [ ] **Step 2: In the PR description, map each AC to its evidence**

- AC 1, one working run per dispatch: the label filter (Task 1). The sibling runs end `skipped`.
- AC 2, no eviction by other label events: the filter plus no workflow-level concurrency (Task 1).
- AC 3, the review completes: the 45-minute cap (#474/#476). The #359 incident was the old 10-minute cap (check run 105114820046: "exceeded the maximum execution time of 10m0s").
- AC 4, the #301 guidance holds: no change to `/gh:implement`.
