# Claude Billing Pause Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Claude run that Anthropic refuses for billing (API-key spend limit, subscription spend or usage limit) classifies as the new pause class `claude_billing` instead of `bug`, so it pauses the pipeline and never counts as an attempt.

**Architecture:** One new branch in `scripts/classify-failure.sh`, keyed on structural result fields plus the billing text; one new row in `scripts/lib/pause-reasons.sh`; one new case in `scripts/lib/retry-policy.sh`. The classifier also emits `pause=true|false` so a follow-up workflow PR (not part of this plan) can stop hard-coding the pause list. `post-run-report.sh` and `check-attempt-cap.sh` already handle any pause class and are not changed.

**Tech Stack:** Bash 5, `jq`; layer-1 tests in `tests/run-pipeline-alarm-tests.sh` and `tests/run-retry-policy-tests.sh`.

**Spec:** `docs/superpowers/specs/2026-12-16-claude-billing-pause-design.md`

## Global Constraints

- Do **not** edit anything under `.github/workflows/` — the implement run cannot push workflow files here; the wiring is a separate operator PR (spec, "Workflow wiring").
- Do **not** edit `tests/run-script-tests.sh` (issues #738 and #739 change it concurrently). New assertions go into `tests/run-pipeline-alarm-tests.sh` and `tests/run-retry-policy-tests.sh`.
- Do not change `check-attempt-cap.sh`, `post-run-report.sh` or `pipeline-pause.sh`.
- The class name is exactly `claude_billing`; reason id the same.
- Alarm title, verbatim: `Claude API spend limit / usage limit reached`
- Alarm hint, verbatim: `Raise the limit (subscription: https://claude.ai/admin-settings/usage; API key: the Anthropic Console limits page) or wait for the reset the error names, then resume.`
- Billing text regex (ERE, case-insensitive), verbatim: `usage limits?|spend limit|credit balance is too low|hit your .{0,40}limit|usage limit reached`
- Bash prelude and style per `CLAUDE.md` (`set -euo pipefail`, quoted expansions, `[[ ]]`).

## Review Focus

1. A plain 429 rate limit (`terminal_reason: api_error`, status 429, text "rate limit exceeded") must stay `rate_limit` — Task 1 test `plain Claude 429 stays rate_limit`.
2. Billing text without the structural fields (an issue body or tool output quoting "usage limits") must not pause — Task 1 test `billing text without terminal_reason is not claude_billing`.
3. An OpenRouter refusal carrying billing-like text must keep the OpenRouter rule — Task 1 test `openrouter host never claude_billing`.
4. A successful run whose summary mentions a spend limit must stay `success` — Task 1 test `success with billing words stays success`.
5. The `pause` output must be `false` for every non-pause class, including `out_of_credits`'s neighbours — Task 1 tests on `pause=`.

---

### Task 1: Classify `claude_billing` and emit `pause`

**Files:** `scripts/classify-failure.sh`, `scripts/lib/pause-reasons.sh`, `tests/run-pipeline-alarm-tests.sh`, `tests/fixtures/result-claude-billing-apikey.json`, `tests/fixtures/result-claude-billing-subscription.json`

**Interfaces:**

- Consumes: `is_pause_class <class>` from `scripts/lib/pause-reasons.sh` (exists).
- Produces: `classify-failure.sh` prints two lines, `class=<class>` then `pause=true|false`, and appends both to `$GITHUB_OUTPUT` when set. `pause_title claude_billing` / `pause_hint claude_billing` return the Global Constraints strings.

- [ ] **Step 1: Add the two fixtures**

`tests/fixtures/result-claude-billing-apikey.json` — the measured API-key shape:

```json
{"type":"result","subtype":"success","is_error":true,"num_turns":1,"total_cost_usd":0,"terminal_reason":"api_error","api_error_status":400,"api_error_type":"invalid_request_error","result":"API Error: 400 You have reached your specified API usage limits. You will regain access on 2027-01-01 at 00:00 UTC."}
```

`tests/fixtures/result-claude-billing-subscription.json` — the measured subscription shape:

```json
{"type":"result","subtype":"success","is_error":true,"num_turns":16,"total_cost_usd":0.58,"terminal_reason":"api_error","api_error_status":429,"result":"You've hit your org's monthly spend limit · ask your admin to raise it at claude.ai/admin-settings/usage · your weekly limit resets Dec 18, 8am (UTC)"}
```

- [ ] **Step 2: Write the failing tests**

New section `classify-failure — claude_billing (#797)` in `tests/run-pipeline-alarm-tests.sh`, after the existing `classify-failure — out_of_credits` section. A local helper `classify_json '<json>'` writes the JSON to a temp file and prints the `class=` value (same shape as the existing `classify_text`); a second helper `classify_pause '<json>'` prints the `pause=` value. Run both with `env -u OPENROUTER_API_KEY`.

Assertions (`assert_equals actual expected name`):

| Name | Input | Expected |
|---|---|---|
| `api-key spend limit -> claude_billing` | fixture `result-claude-billing-apikey.json` | `claude_billing` |
| `subscription spend limit -> claude_billing` | fixture `result-claude-billing-subscription.json` | `claude_billing` |
| `credit balance too low -> claude_billing` | `{is_error:true,subtype:"success",terminal_reason:"api_error",api_error_status:400,result:"Your credit balance is too low to access the Anthropic API."}` | `claude_billing` |
| `5-hour usage limit -> claude_billing` | `{is_error:true,subtype:"success",terminal_reason:"api_error",api_error_status:429,result:"Claude AI usage limit reached\|1765000000"}` | `claude_billing` |
| `plain Claude 429 stays rate_limit` | `{is_error:true,subtype:"success",terminal_reason:"api_error",api_error_status:429,result:"API Error: 429 rate limit exceeded"}` | `rate_limit` |
| `billing text without terminal_reason is not claude_billing` | `{is_error:true,subtype:"error_during_execution",num_turns:3,result:"You have reached your specified API usage limits"}` | `bug` |
| `billing text with a 500 is not claude_billing` | `{is_error:true,subtype:"success",terminal_reason:"api_error",api_error_status:500,result:"spend limit"}` | `bug` (status gate fails; the text carries no 5xx) |
| `openrouter host never claude_billing` | `{is_error:true,subtype:"error_during_execution",num_turns:3,terminal_reason:"api_error",api_error_status:402,api_error_host:"openrouter.ai",result:"usage limits"}` | `rate_limit` (unconfirmed 402, no key in env) |
| `success with billing words stays success` | `{is_error:false,subtype:"success",result:"Documented the spend limit handling."}` | `success` |

`pause=` assertions: `claude_billing` fixture (API key) → `true`; `plain Claude 429` input → `false`; `success` input → `false`.

In the existing `pause-reasons — the pause-class table` section, add: `is_pause_class claude_billing` passes; `pause_reason_for_class claude_billing` equals `claude_billing`; `pause_title claude_billing` equals the Global Constraints title; `pause_hint claude_billing` contains `https://claude.ai/admin-settings/usage`.

In the `post-run-report — a paused run reports as paused` section, add: `render_report claude_billing` contains `## ai-implement paused` and does not contain `ai:failed`.

- [ ] **Step 3: Run the tests to see them fail**

Run: `bash tests/run-pipeline-alarm-tests.sh`
Expected: FAIL on the new `claude_billing`, `pause=` and pause-reasons assertions; every pre-existing assertion still passes.

- [ ] **Step 4: Implement**

- `scripts/lib/pause-reasons.sh`: append the row `claude_billing|claude_billing|<title>|<hint>` to `PAUSE_REASONS` with the Global Constraints strings; extend the header comment's list.
- `scripts/classify-failure.sh`:
  - read `terminal_reason="$(jq -r '.terminal_reason // ""' "$RESULT_FILE")"`;
  - add `claude_refused_billing()` — true when `terminal_reason == api_error`, `api_host != "$PROVIDER_HOST"`, `api_status` ∈ {400, 402, 429}, and `result_text` matches the Global Constraints regex (`grep -qiE`);
  - add `elif claude_refused_billing; then class=claude_billing` **after** the `provider_refused_payment` branches and **before** the `model_not_found` branch, with a comment citing #797 and why both the structural gate and the text are required (#521);
  - source `"$_CF_HERE/lib/pause-reasons.sh"`, compute `pause=true` when `is_pause_class "$class"` else `false`, print `pause=<v>` after `class=<v>` and append it to `$GITHUB_OUTPUT` when set;
  - add `claude_billing` and the `pause=` line to the header's Output section.

- [ ] **Step 5: Run the tests to see them pass**

Run: `bash tests/run-pipeline-alarm-tests.sh && bash tests/run-all.sh`
Expected: all pass.

- [ ] **Step 6: Lint, commit, push**

```bash
git add scripts/classify-failure.sh scripts/lib/pause-reasons.sh tests/run-pipeline-alarm-tests.sh tests/fixtures/result-claude-billing-*.json
pre-commit run --files scripts/classify-failure.sh scripts/lib/pause-reasons.sh tests/run-pipeline-alarm-tests.sh tests/fixtures/result-claude-billing-*.json
git commit -m "fix(pipeline): classify a Claude billing refusal as the claude_billing pause class (#797)"
git push
```

### Task 2: Never retry `claude_billing`

**Files:** `scripts/lib/retry-policy.sh`, `tests/run-retry-policy-tests.sh`, `tests/run-pipeline-alarm-tests.sh`

**Interfaces:**

- Consumes: class name `claude_billing` from Task 1.
- Produces: `retry_policy claude_billing <n>` → `decision=stop`, `delay=0`, no stderr.

- [ ] **Step 1: Write the failing tests**

- `tests/run-retry-policy-tests.sh`: add `claude_billing` to the `for cls in out_of_credits model_not_found api_auth bug` loop (stop, delay 0, empty stderr).
- `tests/run-pipeline-alarm-tests.sh`, section `retry-dispatch — a pause class never retries`: run `retry-dispatch.sh` with `CLASS=claude_billing`; assert `decision=stop`, `delay-seconds=0`, and no `unknown CLASS`.

- [ ] **Step 2: Run the tests to see them fail**

Run: `bash tests/run-retry-policy-tests.sh; bash tests/run-pipeline-alarm-tests.sh`
Expected: FAIL — stderr carries `unknown CLASS "claude_billing"`.

- [ ] **Step 3: Implement**

In `scripts/lib/retry-policy.sh`, add `claude_billing` to the `out_of_credits|model_not_found|api_auth|agent_timeout|bug)` case and one comment line: a pause class like `out_of_credits`, re-dispatched on resume.

- [ ] **Step 4: Run the tests to see them pass**

Run: `bash tests/run-all.sh`
Expected: all pass.

- [ ] **Step 5: Commit and push**

```bash
git add scripts/lib/retry-policy.sh tests/run-retry-policy-tests.sh tests/run-pipeline-alarm-tests.sh
git commit -m "fix(pipeline): never retry the claude_billing pause class (#797)"
git push
```

### Task 3: Document the class and the pending workflow wiring

**Files:** `docs/ALARMS.md`, `docs/CONSUMER-SETUP.md`

**Interfaces:**

- Consumes: Tasks 1–2.
- Produces: nothing code reads.

- [ ] **Step 1: Edit `docs/ALARMS.md`**

- Add a `claude_billing` row to the table at `:17` (trigger: `terminal_reason: api_error` with HTTP 400/402/429 from a non-OpenRouter call **and** a billing phrase in the result; raised by `classify-failure.sh`).
- Replace the sentence at `:27` that says a Claude result can never be `out_of_credits` so it no longer implies Claude refusals never pause: Claude billing refusals pause as `claude_billing`.
- In the trust-boundary list (`:183`), add one bullet: `claude_billing` needs the structural `terminal_reason` / status fields, which message text cannot set.
- One line noting that the alarm step in `agent-implement.yml` raises it only once the workflow reads the classifier's `pause` output (follow-up to #797).

- [ ] **Step 2: Edit `docs/CONSUMER-SETUP.md` §3b**

After the `out_of_credits` paragraph (`:535`), one paragraph: a Claude billing refusal (API-key spend limit, subscription spend or usage limit) is the `claude_billing` pause class with the same alarm, push and resume flow; it needs no extra secret.

- [ ] **Step 3: Verify**

Run: `grep -n 'claude_billing' docs/ALARMS.md docs/CONSUMER-SETUP.md && git add docs/ALARMS.md docs/CONSUMER-SETUP.md && pre-commit run --files docs/ALARMS.md docs/CONSUMER-SETUP.md`
Expected: at least one hit per file; all hooks Passed.

- [ ] **Step 4: Commit and push**

```bash
git commit -m "docs(alarms): document the claude_billing pause class (#797)"
git push
```
