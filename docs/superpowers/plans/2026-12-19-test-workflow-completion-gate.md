# Layer-2 completion gate Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `agent-implement.test.yml` show a red check whenever any scenario job was cancelled, skipped or failed, so a scenario that never ran can't pass for a green one (#530).

**Architecture:** A script `scripts/check-needs-results.sh` judges a `toJSON(needs)` object. A final job `all-scenarios-completed` (`if: always()`, `needs:` every other job) runs it. A Layer-1 runner tests the script against fixtures. It also asserts that the gate's `needs:` covers every job in the workflow.

**Tech Stack:** Bash 5, `jq`, `python3` + PyYAML (already used by `tests/run-script-tests.sh`), GitHub Actions.

**Spec:** [docs/superpowers/specs/2026-12-19-test-workflow-completion-gate-design.md](../specs/2026-12-19-test-workflow-completion-gate-design.md)

## Global Constraints

- Script prelude: `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`. Exit codes documented in the header comment.
- Exit codes: `0` all `success`; `1` at least one job not `success`; `2` `NEEDS_JSON` unset, not a JSON object, or an empty object.
- The gate job uses `if: always()`, **not** `!cancelled()`.
- Pin the checkout by the SHA already in the file: `actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683  # v4.2.2`.
- Gate job `permissions: contents: read`, `timeout-minutes: 5`, `runs-on: ubuntu-latest`.
- No inline bash longer than 5 lines in the YAML step.
- `actionlint` and `shellcheck -x` must pass.

## Review Focus

- A job result of `skipped` (call job failed, so its verify job never ran) must fail the gate just like `cancelled`. Pinned by the `needs-one-skipped.json` case in Task 1.
- `NEEDS_JSON` of `{}` (the gate wired with no `needs:`) must not pass. Pinned by the empty-object case in Task 1.
- A job present in the workflow but missing from the gate's `needs:` must fail Layer 1. Pinned by the coverage assertion in Task 2.
- The gate must not list itself in `needs:` (actionlint rejects a cycle). The coverage set excludes the gate's own id in Task 2.
- Several offenders must all be named, not just the first. Pinned by the multi-offender case in Task 1.

---

### Task 1: `check-needs-results.sh` with fixture tests

**Files:** `scripts/check-needs-results.sh`, `tests/run-test-workflow-gate-tests.sh`, `tests/fixtures/needs-all-success.json`, `tests/fixtures/needs-one-cancelled.json`, `tests/fixtures/needs-one-skipped.json`, `tests/fixtures/needs-mixed.json`

- Create: `scripts/check-needs-results.sh`, `tests/run-test-workflow-gate-tests.sh`
- Create: `tests/fixtures/needs-all-success.json`, `tests/fixtures/needs-one-cancelled.json`, `tests/fixtures/needs-one-skipped.json`, `tests/fixtures/needs-mixed.json`

**Interfaces:**
- Produces: `scripts/check-needs-results.sh`. Env `NEEDS_JSON` (string, the `toJSON(needs)` object: `{"<job-id>": {"result": "...", "outputs": {...}}, ...}`). Stdout: one `::error::<job-id> result=<result>` line per job whose `result != "success"`, sorted by job id. On exit 0 it prints `all <n> jobs succeeded`.
- Produces: `tests/run-test-workflow-gate-tests.sh`. A self-contained runner with the same `section`/`pass`/`fail`/`assert_*` helpers and the same exit convention as `tests/run-all-discovery-tests.sh`. Task 2 adds a section to it.

- [ ] **Step 1: Write the fixtures**

`needs-all-success.json`: two jobs `call-a` and `verify-a`, both `"result": "success"`.
`needs-one-cancelled.json`: `call-a` `cancelled`, `verify-a` `skipped`.
`needs-one-skipped.json`: `call-a` `success`, `verify-a` `skipped`.
`needs-mixed.json`: `call-a` `success`, `call-b` `failure`, `verify-b` `skipped`, `call-c` `cancelled`.

- [ ] **Step 2: Write the failing tests in `tests/run-test-workflow-gate-tests.sh`**

Section `check-needs-results.sh (#530)`. Run the script with `NEEDS_JSON="$(cat fixture)"`, capture stdout and exit code, then assert:

| Input | Exit | Output assertion |
|---|---|---|
| `needs-all-success.json` | 0 | contains `all 2 jobs succeeded` |
| `needs-one-cancelled.json` | 1 | contains `::error::call-a result=cancelled` and `::error::verify-a result=skipped` |
| `needs-one-skipped.json` | 1 | contains `::error::verify-a result=skipped`, does not contain `call-a` |
| `needs-mixed.json` | 1 | exactly 3 `::error::` lines; names `call-b`, `verify-b`, `call-c` |
| `NEEDS_JSON='{}'` | 2 | — |
| `NEEDS_JSON='not json'` | 2 | — |
| `NEEDS_JSON='[]'` | 2 | — |
| `NEEDS_JSON` unset | 2 | — |

- [ ] **Step 3: Run it to confirm it fails**

Run: `bash tests/run-test-workflow-gate-tests.sh`
Expected: FAIL, because the script does not exist yet.

- [ ] **Step 4: Implement `scripts/check-needs-results.sh`**

Check with `jq -e 'type == "object" and length > 0'` before anything else, and exit 2 if that fails. Then print the offenders with `jq -r 'to_entries | sort_by(.key)[] | select(.value.result != "success") | "::error::\(.key) result=\(.value.result)"'`. Exit 1 if any were printed. Header comment names #530 and the exit codes.

- [ ] **Step 5: Run the tests and shellcheck**

Run: `bash tests/run-test-workflow-gate-tests.sh && shellcheck -x scripts/check-needs-results.sh tests/run-test-workflow-gate-tests.sh`
Expected: all pass, no shellcheck findings.

- [ ] **Step 6: Commit**

`git commit -m "test(layer2): add check-needs-results.sh for the completion gate (#530)"`

### Task 2: `all-scenarios-completed` gate job and the coverage assertion

**Files:** `.github/workflows/agent-implement.test.yml`, `tests/run-test-workflow-gate-tests.sh`

- Modify: `.github/workflows/agent-implement.test.yml`
- Modify: `tests/run-test-workflow-gate-tests.sh`

**Interfaces:**
- Consumes: `scripts/check-needs-results.sh` with env `NEEDS_JSON` (Task 1).

- [ ] **Step 1: Write the failing structural test**

Add section `agent-implement.test.yml — completion gate covers every job (#530)` to `tests/run-test-workflow-gate-tests.sh`. Use `python3` + `yaml.safe_load` on the workflow and assert:
- job `all-scenarios-completed` exists;
- its `if` is `always()` or `${{ always() }}`;
- `sorted(needs)` equals `sorted(every job id except all-scenarios-completed)`; on mismatch the failure message lists the missing and the extra ids;
- one of its steps has `env.NEEDS_JSON` equal to `${{ toJSON(needs) }}`, and a `run` that invokes `scripts/check-needs-results.sh`.

- [ ] **Step 2: Run it to confirm it fails**

Run: `bash tests/run-test-workflow-gate-tests.sh`
Expected: FAIL, `job all-scenarios-completed not found`.

- [ ] **Step 3: Add the job at the end of `.github/workflows/agent-implement.test.yml`**

Add `name: All Layer-2 scenarios ran to completion`, `if: always()`, and `needs:` listing all 40 existing job ids, one per line. Keep the constraints from Global Constraints. Use a sparse checkout of `scripts/check-needs-results.sh`, then a step `run: bash scripts/check-needs-results.sh` with `env: NEEDS_JSON: ${{ toJSON(needs) }}`. Add a comment above the job that cites #530 and says why it is `always()` and not `!cancelled()`: a run whose conclusion is already `cancelled` would skip the gate.

- [ ] **Step 4: Run the tests and lint**

Run: `bash tests/run-test-workflow-gate-tests.sh && actionlint .github/workflows/agent-implement.test.yml && bash tests/run-all.sh`
Expected: all pass.

- [ ] **Step 5: Commit**

`git commit -m "fix(test): fail Layer-2 run when a scenario was cancelled or skipped (#530)"`
