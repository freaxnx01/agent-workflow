# opencode headless permissions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop opencode's `ask` permissions from ending headless pipeline runs. A run
that still dies on a rejected ask gets its own class: it is not retried and does not
count as an attempt.

**Architecture:** One sourced lib produces the headless `permission` block. Both
injection sites (`opencode-model-config.sh`, which the implement job already calls, and
the self-fix wrapper) emit it via `OPENCODE_CONFIG_CONTENT`. The adapter recognises a
rejected ask structurally and emits a new subtype. The classifier, retry policy, run
report and attempt cap handle the new class `permission_rejected`.

**Tech Stack:** Bash 5, jq, Layer-1 fixture tests (`tests/run-*-tests.sh`).

**Spec:** `docs/superpowers/specs/2026-12-19-opencode-headless-permissions-design.md`

## Global Constraints

- opencode pin is `OPENCODE_VERSION=1.15.13` (`scripts/ensure-toolchain.sh:47`). Do not change it.
- Do **not** edit anything under `.github/workflows/`.
- Every new script: `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`, and a header comment with exit codes.
- Rejection strings, verbatim from opencode 1.15.13:
  `The user rejected permission to use this specific tool call.` and
  `The user dismissed this question`.
- Error names, verbatim: `PermissionRejectedError` and `QuestionRejectedError`.
- New subtype `error_permission_rejected`; new class `permission_rejected`; report status text `failed: permission_rejected`.
- No classification may key on `.result` or `text` events (#521).
- Run `shellcheck -x -e SC1091` on every touched script, and run `tests/run-all.sh` at the end.

## Review Focus

- A stream with a rejection **and** another error event (for example an APIError rate limit) must keep `error_during_execution`. Errors win, as in #558. Tested in Task 3.
- A rejection on a `tool_use` whose `state.error` merely *contains* the string inside longer text (for example tool output) must not match. The match is exact equality. Tested in Task 3.
- The self-fix wrapper without a `MODEL` must still inject permissions. Tested in Task 2.
- A `permission_rejected` report must not consume an attempt, but repeated ones must still hit `MAX_NON_STARTS`. Tested in Task 5.
- `read` of `.env.example` must stay `allow` even though it matches `*.env.*`. This depends on key order. Tested in Task 1.

---

### Task 1: Headless permission block and the effective-rule test

**Files:** `scripts/lib/opencode-permissions.sh`, `scripts/opencode-permission-config.sh`, `scripts/opencode-model-config.sh`, `tests/fixtures/opencode-default-permissions-1.15.13.json`, `tests/run-opencode-model-tests.sh`

**Interfaces:**
- Produces: `opencode_headless_permissions_json` (sourced function, no args). It prints one line of JSON, exactly
  `{"doom_loop":"allow","external_directory":"allow","read":{"*.env":"deny","*.env.*":"deny","*.env.example":"allow"},"question":"deny"}`.
- Produces: `scripts/opencode-permission-config.sh` (no env). It prints `{"permission":<the block>}` and exits 0.
- Produces: `scripts/opencode-model-config.sh` output becomes `{"provider":{"openrouter":{"models":{<id>:{}}}},"permission":<the block>}`. `MODEL` stays required (exit 2).

- [ ] **Step 1: Add the defaults fixture.** `tests/fixtures/opencode-default-permissions-1.15.13.json` holds the build agent's effective defaults in opencode's config shape. They are measured; the spec has the `strings` commands to re-check them.

```json
[
  {"*":"allow","doom_loop":"ask",
   "external_directory":{"*":"ask","/home/runner/.local/share/opencode/*":"allow","/tmp/opencode/*":"allow"},
   "question":"deny","plan_enter":"deny","plan_exit":"deny","repo_clone":"deny","repo_overview":"deny",
   "read":{"*":"allow","*.env":"ask","*.env.*":"ask","*.env.example":"allow"}},
  {"question":"allow","plan_enter":"allow"}
]
```

- [ ] **Step 2: Write the failing tests.** In `tests/run-opencode-model-tests.sh`, add a section `opencode permissions — no ask survives in a headless run (#525)`.

  It needs a jq evaluator, `resolve <rulesets-json-array> <permission> <pattern>`, that mirrors opencode's logic:
  - flatten each object with opencode's `fromConfig` rules: a string value becomes `{permission:k, pattern:"*", action:v}`, and an object becomes one rule per entry, in key order;
  - concatenate the rulesets;
  - `findLast` where both `permission` and `pattern` match;
  - each glob is matched as an anchored regex, with `*` → `.*` and every other character escaped;
  - no match → `"ask"`.

  Assertions:
  - The `OPENCODE_VERSION` parsed from `scripts/ensure-toolchain.sh` has a fixture `opencode-default-permissions-$OPENCODE_VERSION.json`. Name: "defaults fixture matches the pinned opencode".
  - Baseline (defaults only): `resolve doom_loop read` = `ask`. This proves the evaluator can fail.
  - With the injected block appended (`defaults + [block]`), each of these resolves to anything but `ask`:
    - `doom_loop read`
    - `external_directory /tmp/x`
    - `external_directory /home/runner/work/_temp/x`
    - `read repo/.env`
    - `read repo/.env.local`
    - `read repo/.env.example`
    - `read src/main.sh`
    - `question *`
  - Exact values:
    - `read repo/.env` → `deny`
    - `read repo/.env.local` → `deny`
    - `read repo/.env.example` → `allow`
    - `question *` → `deny`
    - `doom_loop read` → `allow`
    - `external_directory /tmp/x` → `allow`
  - `[.. | strings] | index("ask")` is null on `opencode-model-config.sh` output and on `opencode-permission-config.sh` output.
  - Replace `WANT_CONFIG` with the new full shape, so the existing three equality asserts for `opencode-model-config.sh` still hold. This is an intended contract change: the output now carries `.permission`.

- [ ] **Step 3: Run and confirm failure.**
  Run: `bash tests/run-opencode-model-tests.sh`
  Expected: FAIL. The lib and script are missing, `.permission` is absent, and `WANT_CONFIG` differs.

- [ ] **Step 4: Implement.**
  - `scripts/lib/opencode-permissions.sh` defines `opencode_headless_permissions_json`. Build it with `jq -nc` so the key order is the one above. The header comment cites #525 and explains each choice:
    - `doom_loop` allow: chunked reads are legitimate, and the wall-clock cap bounds a real loop.
    - `external_directory` allow: bash is already unrestricted, and runner containment is ADR-020's job.
    - `.env` deny: keeps secrets from the provider, and deny returns an error to the model instead of ending the run.
    - `question` deny: no one can answer it.
  - `scripts/opencode-permission-config.sh` sources the lib.
  - `scripts/opencode-model-config.sh` sources the lib and adds `permission`.

- [ ] **Step 5: Run and confirm pass.**
  Run: `bash tests/run-opencode-model-tests.sh && shellcheck -x -e SC1091 scripts/lib/opencode-permissions.sh scripts/opencode-permission-config.sh scripts/opencode-model-config.sh`
  Expected: all pass.

- [ ] **Step 6: Commit** with the message `fix(opencode): resolve every headless ask permission in the injected config (#525)`.

### Task 2: Self-fix wrapper always injects permissions

**Files:** `scripts/lib/agent-cmd-opencode-fix.sh`, `tests/run-opencode-model-tests.sh`

**Interfaces:**
- Consumes: `scripts/opencode-permission-config.sh` and `scripts/opencode-model-config.sh` (Task 1).

- [ ] **Step 1: Change the failing test.** Replace the assertion "self-fix without a model → nothing injected" with `assert_equals "$(opencode_fix_env '')" "$(bash "$ROOT/scripts/opencode-permission-config.sh")" "self-fix without a model → permissions still injected (#525)"`. This is an intended behaviour change, not a test bent to green. The two model cases keep comparing against the new `WANT_CONFIG`.

- [ ] **Step 2: Run and confirm failure.**
  Run: `bash tests/run-opencode-model-tests.sh`
  Expected: FAIL on the no-model assertion, because the actual value is empty.

- [ ] **Step 3: Implement.** When `oc_model` is empty, export `OPENCODE_CONFIG_CONTENT` from `opencode-permission-config.sh`. Otherwise keep the model config, which now includes permissions. Update the header comment.

- [ ] **Step 4: Run and confirm pass.**
  Run: `bash tests/run-opencode-model-tests.sh`
  Expected: PASS.

- [ ] **Step 5: Commit** with the message `fix(opencode): self-fix runs get the headless permissions without a model (#525)`.

### Task 3: Adapter emits `error_permission_rejected`

**Files:** `scripts/adapt-opencode-result.sh`, `tests/fixtures/opencode-permission-rejected-tool.json`, `tests/fixtures/opencode-permission-rejected-error.json`, `tests/fixtures/opencode-cut-after-tool-calls.json`, `tests/fixtures/result-opencode-permission-rejected.json`, `tests/run-script-tests.sh`

**Interfaces:**
- Produces: the adapter emits `subtype: "error_permission_rejected"` and `is_error: true`. Its `result` is exactly
  `OpenCode asked for a permission in a headless run and the ask was rejected; the run ended. Tool: <tool>. Model: <MODEL>`.
  `<tool>` is the rejected `tool_use`'s `.part.tool`, or `unknown` for the error-event shape. All other fields are computed as today.

- [ ] **Step 1: Fixtures.**
  - `opencode-permission-rejected-tool.json` is a verbatim copy of today's `opencode-cut-after-tool-calls.json`. That is the real 1.15.x rejection shape from game-rhyflitzer run 39326381307.
  - `opencode-permission-rejected-error.json` uses the shape reconstructed from the #525 log (run artifacts expired). Say so in a test comment. It contains:
    - one `step_start`;
    - one `tool_use` `read` completed;
    - one `step_finish` `reason:"tool-calls"`;
    - one `{"type":"error",…,"error":{"name":"UnknownError","data":{"message":"The user rejected permission to use this specific tool call."}}}`.
  - In `opencode-cut-after-tool-calls.json`, change the first `tool_use`'s `state.error` to `File not found: /home/runner/work/x/notes.md`. It stays a pure cut-off fixture, and its expected results do not change.
  - `result-opencode-permission-rejected.json` is the adapter's canonical output for the tool fixture with `MODEL=z-ai/glm-5.3`. Task 4 uses it.

- [ ] **Step 2: Write the failing tests.** Add them in `tests/run-script-tests.sh` next to the #558 block.
  - Tool fixture → `subtype` = `error_permission_rejected`, `is_error` = `true`, `num_turns` = `1`, `usage.input_tokens` = `7133`. The result equals the exact string with `Tool: read. Model: z-ai/glm-5.3`.
  - Error fixture → `subtype` = `error_permission_rejected`, with `Tool: unknown`.
  - An error event named `QuestionRejectedError` with message `The user dismissed this question` → `error_permission_rejected`.
  - Rejection plus an extra APIError `Rate limit exceeded` event, appended to the tool fixture → `error_during_execution`. Errors win.
  - A `tool_use` whose `state.error` is `bash: The user rejected permission to use this specific tool call. (echoed)` and whose last step is `tool-calls` → `error_agent_cut_off`. That is not exact equality, so it is not a rejection.
  - A `text` event carrying the rejection string, with a last step of `stop` → `success`.
  - The existing #558 cut-off assertions still pass on the edited cut-off fixture.

- [ ] **Step 3: Run and confirm failure.**
  Run: `bash tests/run-script-tests.sh`
  Expected: FAIL on the new assertions.

- [ ] **Step 4: Implement in the jq aggregate.**
  - `$rej_tools` = `tool_use` events with `.part.state.status=="error"` and `.part.state.error` IN the two strings.
  - `$rej_errs` = error events whose `.error.name` IN the two names, or whose `.error.data.message` IN the two strings.
  - `$rejected` = (`$rej_tools` or `$rej_errs` non-empty) and (`$errs` minus `$rej_errs` is empty).
  - Subtype precedence: `$rejected` → `error_permission_rejected`; else errors → `error_during_execution`; else cut → `error_agent_cut_off`; else `success`.
  - `is_error` is true for `$rejected` too.
  - Update the header comment.

- [ ] **Step 5: Run and confirm pass.**
  Run: `bash tests/run-script-tests.sh`
  Expected: PASS.

- [ ] **Step 6: Commit** with the message `fix(opencode): recognise a rejected headless ask as its own subtype (#525)`.

### Task 4: Classifier and retry policy

**Files:** `scripts/classify-failure.sh`, `scripts/lib/retry-policy.sh`, `tests/run-script-tests.sh`, `tests/run-retry-policy-tests.sh`

**Interfaces:**
- Consumes: subtype `error_permission_rejected` (Task 3) and `tests/fixtures/result-opencode-permission-rejected.json`.
- Produces: `class=permission_rejected` and `pause=false`; `retry_policy permission_rejected <n>` → `stop`.

- [ ] **Step 1: Write the failing tests.**
  - `RESULT_FILE=result-opencode-permission-rejected.json` → contains `class=permission_rejected` and `pause=false`.
  - The adapter→classifier chain on `opencode-permission-rejected-tool.json` → `class=permission_rejected`.
  - `result-opencode-cut-after-tool-calls.json` → still `class=transient`.
  - In `run-retry-policy-tests.sh`, add `permission_rejected` to the stop-class loop at line 65, for attempts 1 and 2.

- [ ] **Step 2: Run and confirm failure.**
  Run: `bash tests/run-script-tests.sh; bash tests/run-retry-policy-tests.sh`
  Expected: FAIL. The class comes out as `bug`, and retry policy warns about an unknown class.

- [ ] **Step 3: Implement.**
  - In `classify-failure.sh`, add `elif [[ "$subtype" == "error_permission_rejected" ]]; then class=permission_rejected` directly after the `success` branch, with a comment citing #525.
  - Add the class to the header's class list and explanation.
  - In `retry-policy.sh`, add `permission_rejected` to the operator-intervention `stop` arm, with a comment line: a recurrence means the injected config misses a permission.

- [ ] **Step 4: Run and confirm pass.**
  Run: `bash tests/run-script-tests.sh && bash tests/run-retry-policy-tests.sh`
  Expected: PASS.

- [ ] **Step 5: Commit** with the message `fix(opencode): classify a rejected headless ask as permission_rejected, no retry (#525)`.

### Task 5: Run report and attempt cap

**Files:** `scripts/post-run-report.sh`, `scripts/check-attempt-cap.sh`, `tests/fixtures/run-report-golden/permission-rejected.txt`, `tests/run-run-report-golden-tests.sh`, `tests/run-opencode-model-tests.sh`

**Interfaces:**
- Consumes: `FAILURE_CLASS=permission_rejected` and `result-opencode-permission-rejected.json`.
- Produces: a report whose Outcome line is `**Outcome:** :x: failed: permission_rejected` and whose labels are `ai:failed`. It has a `> [!WARNING]` block naming:
  - that opencode asked for a permission a headless run cannot grant;
  - the `opencode-raw-output` artifact's `opencode-output.log`, which is where to find the `service=permission … asking` line;
  - `scripts/lib/opencode-permissions.sh`;
  - the sentence `The run does not count as an attempt.`

- [ ] **Step 1: Write the failing tests.**
  - Add a golden case for the report, following the existing `model-not-found.txt` case in `run-run-report-golden-tests.sh`, with Model `z-ai/glm-5.3`.
  - In `run-opencode-model-tests.sh`, add a section `permission_rejected is not an attempt (#525)`. It feeds the rendered comment (as at line 308) to `check-attempt-cap.sh` via `ISSUE_COMMENTS_JSON` and asserts:
    - `attempt=1`, `non-starts=1` and `proceed=true`;
    - with 5 such reports (`MAX_NON_STARTS` default 5), `proceed=false`. That bound matters.
    - one real report (Turns 3, Cost $0.10, Outcome `failed: …` of another class) still counts as `attempt=2`.

- [ ] **Step 2: Run and confirm failure.**
  Run: `bash tests/run-run-report-golden-tests.sh; bash tests/run-opencode-model-tests.sh`
  Expected: FAIL.

- [ ] **Step 3: Implement.**
  - In `post-run-report.sh`, add an `elif [[ "$FAILURE_CLASS" == "permission_rejected" ]]` arm next to `model_not_found`. It sets `failed: permission_rejected` and `ai:failed`, and it adds the warning block, built the way `MODEL_FIX_BLOCK` is.
  - In `check-attempt-cap.sh`, extend the jq `nonstart` def: `… or (.body | contains("**Outcome:** :x: failed: permission_rejected"))`. Add a comment that it is a pipeline config gap, not evidence about the plan, and that `MAX_NON_STARTS` bounds it. Update the header's non-start description.

- [ ] **Step 4: Run and confirm pass.**
  Run: `bash tests/run-run-report-golden-tests.sh && bash tests/run-opencode-model-tests.sh`
  Expected: PASS.

- [ ] **Step 5: Commit** with the message `fix(opencode): report permission_rejected and keep it off the attempt cap (#525)`.

### Task 6: Full verification

**Files:** none (verification only)

- [ ] **Step 1:** Run `bash tests/run-all.sh`. Expected: every runner passes.
- [ ] **Step 2:** Run `mapfile -t f < <(find scripts tests -type f -name '*.sh' | sort); shellcheck -x -e SC1091 "${f[@]}"`. Expected: no findings.
- [ ] **Step 3:** Run `git diff --name-only origin/main -- .github/workflows`. Expected: empty.
