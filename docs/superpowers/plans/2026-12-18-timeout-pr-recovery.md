# Timeout PR Recovery Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When the agent step is killed by its wall-clock cap, open the draft PR for the branch the agent already pushed. Also tell the agent (contract) and the planner (`/enrich`) never to wait on a check that cannot finish headless.

**Architecture:** The rule "the cap was spent" moves from `detect-agent-timeout.sh` into a sourced helper. `verify-or-recover-pr.sh` gains a `TIMEOUT_RECOVERY` mode that uses the helper, bypasses the `IS_ERROR` short-circuit and never salvages. A new implement-job step runs that mode after a failed agent step. Two prompt documents each gain one rule.

**Tech Stack:** Bash 5 (`set -euo pipefail`), GitHub Actions YAML, Layer-1 bash tests with `tests/mocks/` `gh`.

**Spec:** `docs/superpowers/specs/2026-12-18-timeout-pr-recovery-design.md`

### Global Constraints

- Every new script starts with `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'` (a sourced lib omits `set`/`IFS`, matching `scripts/lib/*.sh`).
- `verify-or-recover-pr.sh` with `TIMEOUT_RECOVERY` unset or `false` behaves exactly as today. Every existing assertion in `tests/run-script-tests.sh` stays green, unmodified.
- `tests/run-agent-timeout-tests.sh` stays green, unmodified.
- Recovery PR body, verbatim, with `<cap>` and `<N>` substituted: `Recovered by pipeline after the agent step hit its wall-clock cap (<cap> min). Pushed tasks are below; remaining plan tasks were not done. Closes #<N>.`
- Cap validity is the existing rule: a positive base-10 integer, no leading zero (`^[1-9][0-9]*$`). The start value must match `^[0-9]+$`.
- `actionlint` and `shellcheck -x -e SC1091` pass on every touched file.
- No gate (`implement_gate`) code changes.

### Review Focus

- **Crash, not timeout.** The agent step fails before the cap with pushed commits. Expect no PR (crash stays owned by existing handling). Pinned in Task 2.
- **Empty or garbage `AGENT_STARTED_AT`** (agent_reached skipped). Expect a no-op, never a PR. Pinned in Task 1 and Task 2.
- **Timeout with a dirty worktree and no pushed branch.** Expect no salvage branch and no PR. Pinned in Task 2.
- **Timeout where the agent already opened the PR.** Expect `pr-present=true` and no second `pr create`. Pinned in Task 2.
- **SDK runtime timeout where `verify_pr` ran and returned `pr-present=false`.** The new step must still run. The `if:` uses `pr-present != 'true'`, not `outcome == 'skipped'`. Pinned in Task 3.

---

### Task 1: Shared "cap spent" helper

**Files:** `scripts/lib/agent-timeout.sh`, `scripts/detect-agent-timeout.sh`, `tests/run-agent-timeout-lib-tests.sh`

- Create: `scripts/lib/agent-timeout.sh`
- Modify: `scripts/detect-agent-timeout.sh:44-63`
- Create: `tests/run-agent-timeout-lib-tests.sh`

**Interfaces:**
- Produces: `agent_cap_spent STARTED CAP_MINUTES NOW` is a predicate. It returns 0 when `STARTED =~ ^[0-9]+$`, `CAP_MINUTES =~ ^[1-9][0-9]*$`, `NOW =~ ^[0-9]+$` and `NOW - STARTED >= CAP_MINUTES*60`. Otherwise it returns 1. No output.

- [ ] **Step 1: Write the failing test** `tests/run-agent-timeout-lib-tests.sh`. Copy the harness style of `tests/run-agent-timeout-tests.sh` (pass/fail/summary, exit 1 on any failure). Source the lib and assert:

```bash
source "$ROOT/scripts/lib/agent-timeout.sh"
ok()  { if "$@"; then pass "$*"; else fail "$*"; fi; }
nok() { if "$@"; then fail "NOT $*"; else pass "NOT $*"; fi; }
ok  agent_cap_spent 1000 10 1600     # exactly the cap → spent
ok  agent_cap_spent 1000 10 9999
nok agent_cap_spent 1000 10 1599     # one second short
nok agent_cap_spent ''   10 9999     # no start marker
nok agent_cap_spent abc  10 9999
nok agent_cap_spent 1000 0  9999     # zero cap never counts
nok agent_cap_spent 1000 08 9999     # leading zero rejected
nok agent_cap_spent 1000 '' 9999
nok agent_cap_spent 1000 10 ''
```

- [ ] **Step 2: Run** `bash tests/run-agent-timeout-lib-tests.sh`. Expected: it fails because `scripts/lib/agent-timeout.sh` does not exist.

- [ ] **Step 3: Implement** `agent_cap_spent` in `scripts/lib/agent-timeout.sh`. Give it a header comment naming #437 and #567. Then make `detect-agent-timeout.sh` source it (`"$(dirname "${BASH_SOURCE[0]}")/lib/agent-timeout.sh"`) and replace its inline `is_integer`/`is_cap`/elapsed checks with `agent_cap_spent "$started" "$AGENT_TIMEOUT_MINUTES" "$now"`. Keep its `EVIDENCE_VALID`/`AGENT` conditions and its `elapsed` value for `duration_ms`.

- [ ] **Step 4: Run** `bash tests/run-agent-timeout-lib-tests.sh && bash tests/run-agent-timeout-tests.sh`. Expected: both report 0 failures.

- [ ] **Step 5: Commit** — `refactor(timeout): share the cap-spent rule as a lib (#437)`.

### Task 2: `verify-or-recover-pr.sh` timeout mode

**Files:** `scripts/verify-or-recover-pr.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/verify-or-recover-pr.sh` (header env docs; before step 1 at `:96-100`; salvage branch at `:160-178`; step 4 body at `:181`)
- Modify: `tests/run-script-tests.sh` (verify-or-recover section, after the `#478` workflow-block assertion near `:4418`)

**Interfaces:**
- Consumes: `agent_cap_spent` (Task 1).
- Produces: env `TIMEOUT_RECOVERY` (`true`|`false`, default `false`), `AGENT_STARTED_AT`, `AGENT_TIMEOUT_MINUTES`, `NOW` (test seam, default `date +%s`). The output contract is unchanged.

- [ ] **Step 1: Write the failing tests.** Append them to the verify-or-recover section, using the existing `verify_run` helper:

```bash
# #437: timeout mode — cap spent, pushed branch, no PR → recovered, timeout body.
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=true DEFAULT_BRANCH=main \
        TIMEOUT_RECOVERY=true AGENT_STARTED_AT=1000 AGENT_TIMEOUT_MINUTES=90 NOW=6400 \
        PIPELINE_PRS_JSON='[]' BRANCH=feature/42-x BRANCH_REMOTE_EXISTS=true BRANCH_AHEAD=true)"
assert_contains "$out" 'recovered=true'  "timeout mode, cap spent → recovered (IS_ERROR ignored) (#437)"
assert_contains "$out" 'pr create'       "timeout mode → calls gh pr create (#437)"
assert_contains "$out" 'wall-clock cap (90 min)' "timeout mode → timeout body text (#437)"
assert_contains "$out" 'Closes #42'      "timeout mode → body closes the issue (#437)"

# Cap not spent (a crash) → no-op.
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=true DEFAULT_BRANCH=main \
        TIMEOUT_RECOVERY=true AGENT_STARTED_AT=1000 AGENT_TIMEOUT_MINUTES=90 NOW=2000 \
        PIPELINE_PRS_JSON='[]' BRANCH=feature/42-x BRANCH_REMOTE_EXISTS=true BRANCH_AHEAD=true)"
assert_contains "$out" 'pr-present=false' "timeout mode, cap not spent → no-op (#437)"
assert_not_contains "$out" 'pr create'    "timeout mode, cap not spent → no gh pr create (#437)"

# Missing start marker → no-op.
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main \
        TIMEOUT_RECOVERY=true AGENT_STARTED_AT= AGENT_TIMEOUT_MINUTES=90 NOW=999999 \
        PIPELINE_PRS_JSON='[]' BRANCH=feature/42-x BRANCH_REMOTE_EXISTS=true BRANCH_AHEAD=true)"
assert_not_contains "$out" 'pr create'    "timeout mode, no start marker → no gh pr create (#437)"

# PR already opened by the agent → present, no second create.
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=true \
        TIMEOUT_RECOVERY=true AGENT_STARTED_AT=1000 AGENT_TIMEOUT_MINUTES=90 NOW=6400 \
        PIPELINE_PRS_JSON='[{"number":17,"isDraft":true,"headRefOid":"x","author":{"login":"github-actions[bot]"},"body":"Closes #42"}]')"
assert_contains "$out" 'pr-present=true'  "timeout mode, existing PR → present (#437)"
assert_not_contains "$out" 'pr create'    "timeout mode, existing PR → no gh pr create (#437)"

# Unusable branch + dirty worktree → no salvage.
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=true DEFAULT_BRANCH=main \
        TIMEOUT_RECOVERY=true AGENT_STARTED_AT=1000 AGENT_TIMEOUT_MINUTES=90 NOW=6400 \
        PIPELINE_PRS_JSON='[]' BRANCH=main BRANCH_REMOTE_EXISTS=true BRANCH_AHEAD=true \
        WORKTREE_DIRTY=true SALVAGE_APPLY=0)"
assert_contains "$out" 'salvaged=false'   "timeout mode, dirty + no branch → no salvage (#437)"
assert_not_contains "$out" 'pr create'    "timeout mode, dirty + no branch → no gh pr create (#437)"
```

- [ ] **Step 2: Run** `bash tests/run-script-tests.sh`. Expected: the new `#437` assertions fail (the first case gets `recovered=false` because of the `IS_ERROR` short-circuit). All older assertions pass.

- [ ] **Step 3: Implement.** In `verify-or-recover-pr.sh`:
  - Source `lib/agent-timeout.sh` and read `TIMEOUT_RECOVERY="${TIMEOUT_RECOVERY:-false}"`.
  - Before step 1, when `TIMEOUT_RECOVERY == true`, check `agent_cap_spent "${AGENT_STARTED_AT:-}" "${AGENT_TIMEOUT_MINUTES:-}" "${NOW:-$(date +%s)}"`. If it is false, `emit false false false false; exit 0`.
  - Make step 1's `IS_ERROR` short-circuit apply only when not in timeout mode.
  - In the unusable-branch block, when in timeout mode, `emit false false false false; exit 0` before any salvage.
  - In step 4, use the timeout body from Global Constraints when in timeout mode.
  - Document the new env in the header.

- [ ] **Step 4: Run** `bash tests/run-script-tests.sh`. Expected: 0 failures.

- [ ] **Step 5: Commit** — `fix(implement): open the draft PR for pushed work after an agent timeout (#437)`.

### Task 3: Wire the recovery step into the implement job

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-script-tests.sh`

- Modify: `.github/workflows/agent-implement.yml` (new step directly after `Verify or recover PR`, `:1222-1232`)
- Modify: `tests/run-script-tests.sh` (after Task 2's assertions)

**Interfaces:**
- Consumes: the Task 2 env contract. Step outputs: `steps.agent_reached.outputs.started-at`, `steps.claude_run.outcome`, `steps.claude_sdk_run.outcome`, `steps.verify_pr.outputs.pr-present`.
- Produces: step `id: timeout_pr`.

- [ ] **Step 1: Write the failing test.** Extract the block the same way the `#478` assertion does (`awk '/^        id: timeout_pr$/{on=1} on&&/^      - name: /{on=0} on'`) and assert it contains, literally:
  - `steps.claude_run.outcome == 'failure' || steps.claude_sdk_run.outcome == 'failure'`
  - `steps.verify_pr.outputs.pr-present != 'true'`
  - `TIMEOUT_RECOVERY: 'true'`
  - `AGENT_STARTED_AT: ${{ steps.agent_reached.outputs.started-at }}`
  - `AGENT_TIMEOUT_MINUTES: ${{ inputs.claude-timeout-minutes }}`
  - `AUTHOR_ALLOWLIST: ${{ inputs.pipeline-author-allowlist }}`
  - `run: bash .claude-pipeline/scripts/verify-or-recover-pr.sh`

  Each assertion carries a `# shellcheck disable=SC2016` comment, as at `:4416`.

- [ ] **Step 2: Run** `bash tests/run-script-tests.sh`. Expected: the new assertions fail (the block is empty).

- [ ] **Step 3: Implement.** Add the step:
  - Name: `Recover PR after an agent timeout`.
  - `if: always() && !inputs.dry-run && (steps.claude_run.outcome == 'failure' || steps.claude_sdk_run.outcome == 'failure') && steps.verify_pr.outputs.pr-present != 'true'`.
  - Env: `ISSUE_NUMBER`, `REPO`, `DEFAULT_BRANCH`, `GH_TOKEN` and `AUTHOR_ALLOWLIST`, exactly as `verify_pr`, plus the three timeout vars above.
  - Add a comment citing #437: the killed base action leaves no `execution_file`, so `verify_pr` is skipped. The gate's `find_pr` (#567) grades what this step opens.

- [ ] **Step 4: Run** `bash tests/run-script-tests.sh && actionlint .github/workflows/agent-implement.yml`. Expected: 0 failures and no actionlint output.

- [ ] **Step 5: Commit** — `fix(implement): run PR recovery when the agent step times out (#437)`.

### Task 4: Contract and `/enrich` rules for checks that cannot finish headless

**Files:** `commands/gh/implementation-contract.md`, `commands/enrich.md`, `tests/run-headless-check-doc-tests.sh`

- Modify: `commands/gh/implementation-contract.md` (both "Turn budget discipline" lists: code variant `:96-113`, buildless variant `:190-201`)
- Modify: `commands/enrich.md` (GitHub Step 4 after the `**Files:**` paragraph near `:362-371`; Forgejo Step 4 near `:962-971`)
- Create: `tests/run-headless-check-doc-tests.sh`

- [ ] **Step 1: Write the failing test** `tests/run-headless-check-doc-tests.sh`, in the style of `tests/run-enrich-cost-rules-doc-tests.sh`:
  - `grep -c 'Never wait on a check that cannot finish here' commands/gh/implementation-contract.md` equals `2`.
  - `grep -c 'No in-game browser steps for an app that does not boot headless' commands/enrich.md` equals `2`.
  - The contract text contains `manual check still owed`.

- [ ] **Step 2: Run** `bash tests/run-headless-check-doc-tests.sh`. Expected: FAIL (counts are 0).

- [ ] **Step 3: Implement.** Insert the contract bullet from spec §4 verbatim into both lists, after the "Open the draft PR…" bullet. Inside the contract's `--body "…"` strings, escape backticks and double quotes the way the neighbouring bullets do. Insert the `/enrich` paragraph from spec §5 verbatim into both Step 4 sections.

- [ ] **Step 4: Run** `bash tests/run-headless-check-doc-tests.sh && bash tests/run-build-agent-prompt-tests.sh`. Expected: 0 failures.

- [ ] **Step 5: Commit** — `docs(contract): never wait on a check that cannot finish headless (#437)`.

### Task 5: Full verification

**Files:** none (verification only)

- [ ] **Step 1:** Run `just lint`. Expected: actionlint and shellcheck are clean.
- [ ] **Step 2:** Run `just test`. Expected: every `run-*-tests.sh` reports 0 failures.
- [ ] **Step 3:** In the PR description, list the manual check still owed: on the next real base-action timeout, confirm that the run shows `Recover PR after an agent timeout` succeeding and that the issue report is `ai:partial` with the PR linked.
