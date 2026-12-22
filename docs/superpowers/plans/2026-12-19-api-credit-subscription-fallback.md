# API Credit → Subscription Fallback Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When the API-key (Agent SDK) implement run is refused for billing before any tool call, re-run the implement step once on the subscription in the same job, and say so in the run report.

**Architecture:** A new step script `scripts/run-agent-sdk-step.sh` wraps the SDK runner, reads its exit code (75 = billing refusal, #758) and the execution log, and emits `subscription-fallback=true|false`. The SDK steps move before `Run Claude Code`, whose gate widens to "no API key, or the SDK step asked for a fallback". `post-run-report.sh` renders the fallback in the Billing field.

**Tech Stack:** Bash 5, jq, GitHub Actions YAML, Python 3 + PyYAML (existing workflow-structure tests).

**Spec:** `docs/superpowers/specs/2026-12-19-api-credit-subscription-fallback-design.md`

## Global Constraints

- Every new script starts with `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`.
- No inline bash > 5 lines in YAML; no new `workflow_call` inputs or secrets.
- `ANTHROPIC_API_KEY` is never passed to `Run Claude Code` and never printed.
- Report text, verbatim: `**Billing:** subscription (API credit exhausted — retried on subscription)`.
- Fallback rule: `subscription-fallback=true` iff SDK exit code is `75` **and** the execution file has no `assistant` message with a `tool_use` content block (missing / empty / invalid file counts as "no tool calls").
- Step script exits `0` when `subscription-fallback=true`, otherwise the SDK runner's exit code unchanged.
- Run `shellcheck -x` and `actionlint` on everything touched.

## Review Focus

- SDK exit 75 with an execution file that is a JSON object or `null`, not an array → treat as "no tool calls" (fallback), not a jq crash. Pinned in Task 1.
- `tool_use` nested in `message.content[]` of an `assistant` message (the SDK shape) vs. a `tool_result` in a `user` message → only the former blocks the fallback. Pinned in Task 1.
- The SDK step succeeding (exit 0) must **not** run `Run Claude Code` too → gate is on the output, which is `false` on exit 0. Pinned in Task 1 (rc 0 → `false`) and Task 2 (gate string).
- A repo without the key: SDK steps skipped, `steps.claude_sdk_run.outputs.subscription-fallback` empty, base action still runs via the `has-api-key != 'true'` branch. Pinned in Task 2.
- `SUBSCRIPTION_FALLBACK=true` leaking into an opencode or no-key report → unchanged text. Pinned in Task 3.

---

### Task 1: SDK step script with fallback decision

**Files:** `scripts/run-agent-sdk-step.sh`, `tests/run-sdk-fallback-step-tests.sh`, `tests/fixtures/sdk-exec-billing-no-tools.json`, `tests/fixtures/sdk-exec-billing-after-tools.json`

- Create: `scripts/run-agent-sdk-step.sh`
- Create: `tests/run-sdk-fallback-step-tests.sh`
- Create: `tests/fixtures/sdk-exec-billing-no-tools.json`
- Create: `tests/fixtures/sdk-exec-billing-after-tools.json`

**Interfaces:**
- Produces: `scripts/run-agent-sdk-step.sh`. Env in: `SDK_RUNNER` (default `.claude-pipeline/scripts/sdk-runner/run-agent-sdk.mjs`), `RUNNER_TEMP`, `GITHUB_OUTPUT` (optional; stdout when unset), plus everything `run-agent-sdk.mjs` reads (passed through). Outputs, one `key=value` line each: `execution_file=<path>` (written **before** node runs), `exit-code=<rc>`, `subscription-fallback=true|false`. Exit: `0` on fallback, else `rc`.
- Execution file path: `${RUNNER_TEMP:-/tmp}/claude-sdk-execution.json` (unchanged from today's inline step).

- [ ] **Step 1: Write the fixtures**

`sdk-exec-billing-no-tools.json`: a JSON array — `{"type":"system","subtype":"init","model":"claude-sonnet-5"}`, `{"type":"assistant","error":"billing_error","message":{"content":[{"type":"text","text":"Credit balance is too low"}]}}`, `{"type":"result","subtype":"success","is_error":true,"num_turns":1,"total_cost_usd":0,"result":"Credit balance is too low"}`.

`sdk-exec-billing-after-tools.json`: same, plus before the billing message an `{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Edit","input":{}}]}}` and a `{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}`.

- [ ] **Step 2: Write the failing test runner**

`tests/run-sdk-fallback-step-tests.sh` (discovered by `tests/run-all.sh`): builds a temp dir with a mock `node` on `PATH` that copies `$MOCK_EXEC` (if set and non-empty) to `$OUTPUT_FILE` and exits `$MOCK_RC`; runs the script with `RUNNER_TEMP=<tmp>`, `GITHUB_OUTPUT=<tmp file>`. Cases (name → assertions):

```text
fallback_rc75_noToolCalls_true          MOCK_RC=75, no-tools fixture  → exit 0, outputs exit-code=75, subscription-fallback=true
fallback_rc75_afterToolCalls_false      MOCK_RC=75, after-tools       → exit 75, subscription-fallback=false
fallback_rc75_noFile_true               MOCK_RC=75, MOCK_EXEC unset   → exit 0,  subscription-fallback=true
fallback_rc75_invalidJson_true          MOCK_RC=75, file "not json"   → exit 0,  subscription-fallback=true
fallback_rc75_objectNotArray_true       MOCK_RC=75, file '{"type":"result"}' → exit 0, subscription-fallback=true
fallback_rc0_false                      MOCK_RC=0,  no-tools fixture  → exit 0,  subscription-fallback=false
fallback_rc1_false                      MOCK_RC=1,  no-tools fixture  → exit 1,  subscription-fallback=false
execution_file_written_first            every case: GITHUB_OUTPUT's first line is execution_file=<RUNNER_TEMP>/claude-sdk-execution.json
never_prints_key                        ANTHROPIC_API_KEY=sk-secret-test set → string absent from stdout+stderr
```

- [ ] **Step 3: Run it to verify it fails**

Run: `bash tests/run-sdk-fallback-step-tests.sh`
Expected: FAIL (script missing).

- [ ] **Step 4: Implement `scripts/run-agent-sdk-step.sh`**

Header comment documents env, outputs and exit codes as above and cites #713/#758. Run node with `rc=0; OUTPUT_FILE="$out" node "$SDK_RUNNER" || rc=$?`. Tool-call check via jq, failing closed to "no tool calls":
`jq -e 'type=="array" and any(.[]; .type=="assistant" and any((.message.content // [])[]?; .type=="tool_use"))'`. Print one `::notice::` line with the decision and reason (`billing refusal before any tool call` / `billing refusal after tool calls — no fallback`), only when `rc == 75`.

- [ ] **Step 5: Run tests and shellcheck**

Run: `bash tests/run-sdk-fallback-step-tests.sh && shellcheck -x -e SC1091 scripts/run-agent-sdk-step.sh tests/run-sdk-fallback-step-tests.sh`
Expected: all PASS, no shellcheck findings.

- [ ] **Step 6: Commit**

```bash
git add scripts/run-agent-sdk-step.sh tests/run-sdk-fallback-step-tests.sh tests/fixtures/sdk-exec-billing-*.json
git commit -m "feat(implement): decide a subscription fallback after an SDK billing refusal (#713)"
```

### Task 2: Wire the fallback into agent-implement.yml

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-api-key-billing-tests.sh`

- Modify: `.github/workflows/agent-implement.yml` (implement job outputs ~line 492; steps `Detect API key` … `Run Claude Agent SDK`, ~lines 860-985; `Post run report` env ~line 1661)
- Modify: `tests/run-api-key-billing-tests.sh`

**Interfaces:**
- Consumes: Task 1's step outputs `subscription-fallback`, `exit-code`, `execution_file`.
- Produces: implement-job output `subscription-fallback`; Post run report env `SUBSCRIPTION_FALLBACK: ${{ needs.implement.outputs.subscription-fallback }}` (consumed by Task 3).

- [ ] **Step 1: Write the failing structure assertions**

In `check_workflows` of `tests/run-api-key-billing-tests.sh` add:
- `Run Claude Agent SDK` comes **before** `Run Claude Code` in the implement job's step list → else `"Run Claude Agent SDK: must run before Run Claude Code"`.
- `Run Claude Code`'s `if` contains `steps.claude_sdk_run.outputs.subscription-fallback == 'true'` → else `"Run Claude Code: if does not allow the subscription fallback"`.
- `Run Claude Agent SDK`'s `run` contains `run-agent-sdk-step.sh` → else `"Run Claude Agent SDK: does not run run-agent-sdk-step.sh"`.

Add mutations and their expected messages to the mutation loop: `fallback-ungated` (drop the `subscription-fallback` clause from `Run Claude Code`'s `if`), `sdk-after-base` (move `Run Claude Agent SDK` after `Run Claude Code`). Update the `base-action-ungated` mutation's replaced string to the new parenthesised gate so it still removes the key gate.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/run-api-key-billing-tests.sh`
Expected: FAIL on the three new assertions for the shipped workflow.

- [ ] **Step 3: Edit the workflow**

- Move `Set up Node for Agent SDK`, `Install Agent SDK`, `Run Claude Agent SDK` (with their comments) directly after `Detect API key`, before `Run Claude Code`. Gates, ids, env and `timeout-minutes` unchanged.
- `Run Claude Agent SDK`: `run: bash .claude-pipeline/scripts/run-agent-sdk-step.sh`; extend its comment with one line on #713.
- `Run Claude Code`'s `if:` — replace `&& steps.api_key.outputs.has-api-key != 'true'` with `&& (steps.api_key.outputs.has-api-key != 'true' || steps.claude_sdk_run.outputs.subscription-fallback == 'true')`; add a comment: subscription-only, so it never falls back itself (#713).
- Implement job outputs, under the "Evidence" comment: `subscription-fallback: ${{ steps.claude_sdk_run.outputs.subscription-fallback }}`.
- `Post run report` env, next to `HAS_API_KEY`: `SUBSCRIPTION_FALLBACK: ${{ needs.implement.outputs.subscription-fallback }}`.

- [ ] **Step 4: Verify**

Run: `bash tests/run-api-key-billing-tests.sh && actionlint .github/workflows/agent-implement.yml`
Expected: PASS, no actionlint findings.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/agent-implement.yml tests/run-api-key-billing-tests.sh
git commit -m "feat(implement): retry on the subscription when the API credit is exhausted (#713)"
```

### Task 3: Report the fallback in the run report

**Files:** `scripts/post-run-report.sh`, `tests/run-script-tests.sh`, `tests/run-run-report-golden-tests.sh`

- Modify: `scripts/post-run-report.sh` (header env docs ~line 81; Billing `case` ~line 415)
- Test: `tests/run-script-tests.sh` (Billing block ~line 4450)
- Test: `tests/run-run-report-golden-tests.sh` ("workflow wiring" loop ~line 330)

**Interfaces:**
- Consumes: env `SUBSCRIPTION_FALLBACK` (`"true"` or anything else) from Task 2.

- [ ] **Step 1: Write the failing tests**

In `tests/run-script-tests.sh`, after the existing `billing_report` cases:

```bash
out="$(billing_report env AGENT=claude HAS_API_KEY=true SUBSCRIPTION_FALLBACK=true)"
assert_contains "$out" '**Plan:** enriched · **Billing:** subscription (API credit exhausted — retried on subscription)' "claude + key + fallback → Billing names the retry"
out="$(billing_report env AGENT=claude HAS_API_KEY=true SUBSCRIPTION_FALLBACK=false)"
assert_contains "$out" '**Billing:** API key' "fallback=false → Billing: API key"
out="$(billing_report env AGENT=claude HAS_API_KEY=false SUBSCRIPTION_FALLBACK=true)"
assert_not_contains "$out" 'retried on subscription' "no key → fallback flag ignored"
out="$(billing_report env AGENT=opencode HAS_API_KEY=true SUBSCRIPTION_FALLBACK=true)"
assert_contains "$out" '**Billing:** OpenRouter' "opencode → fallback flag ignored"
```

In `tests/run-run-report-golden-tests.sh` add `'SUBSCRIPTION_FALLBACK: ${{ needs.implement.outputs.subscription-fallback }}'` to the wiring loop.

- [ ] **Step 2: Run to verify they fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E 'FAIL.*(fallback|retried)'; bash tests/run-run-report-golden-tests.sh`
Expected: the new Billing case fails (Task 2 already wired the env, so the wiring case may pass).

- [ ] **Step 3: Implement**

`post-run-report.sh`: read `SUBSCRIPTION_FALLBACK="${SUBSCRIPTION_FALLBACK:-}"`; document it in the header next to `HAS_API_KEY` (#713). In the Billing `case`, `claude:true` appends `· **Billing:** subscription (API credit exhausted — retried on subscription)` when `SUBSCRIPTION_FALLBACK == true`, else `· **Billing:** API key`. Golden files must not change.

- [ ] **Step 4: Verify**

Run: `bash tests/run-script-tests.sh && bash tests/run-run-report-golden-tests.sh && shellcheck -x -e SC1091 scripts/post-run-report.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add scripts/post-run-report.sh tests/run-script-tests.sh tests/run-run-report-golden-tests.sh
git commit -m "feat(report): name the subscription fallback in the Billing field (#713)"
```

### Task 4: Docs — ADR-001 amendment, consumer setup, changelog

**Files:** `docs/DECISIONS.md`, `docs/CONSUMER-SETUP.md`, `CHANGELOG.md`

- Modify: `docs/DECISIONS.md` (ADR-001 §3 "Mutex execution", ~line 82)
- Modify: `docs/CONSUMER-SETUP.md` (section "Optional: bill Claude implement runs to API credit", ~line 76-115)
- Modify: `CHANGELOG.md` (`## [Unreleased]`)

- [ ] **Step 1: ADR-001 §3 amendment**

Append under §3: `**Amendment (2026-12-19, #713):** the mutex is between agents (claude vs opencode) and still holds. Within the claude agent, an API-key (Agent SDK) run refused for billing before any tool call is followed by exactly one subscription run in the same job. There is no cross-agent fallback.`

- [ ] **Step 2: Consumer setup**

Add one bullet: when the API credit is exhausted (or the key's spend limit is hit) before the agent did any work, the run retries once on the subscription and the report shows `**Billing:** subscription (API credit exhausted — retried on subscription)`; every run tries the key first again, so topping up needs no further step. A refusal mid-run still pauses the pipeline (`claude_billing`).

- [ ] **Step 3: Changelog**

Under `## [Unreleased]` add (create `### Changed` if missing): `- **implement:** An API-key run refused for billing before any tool call retries once on the subscription (#713)`.

- [ ] **Step 4: Commit**

```bash
git add docs/DECISIONS.md docs/CONSUMER-SETUP.md CHANGELOG.md
git commit -m "docs: document the subscription fallback and amend ADR-001 §3 (#713)"
```

### Task 5: Full-suite verification

**Files:** none (verification only)

- [ ] **Step 1: Run lint and the full Layer-1 suite**

Run: `just lint && bash tests/run-all.sh`
Expected: exit 0, no failures.
