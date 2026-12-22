# Headless stopped-early guard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop headless implement runs from ending themselves to "wait" for a backgrounded command, and grade any run that still does — or whose PR body lists remaining plan tasks — as not done.

**Architecture:** Prevention is prompt text in `build-agent-prompt.sh`'s footer and the implementation contract. Detection has two parts. A gate step (`detect-stopped-early.sh`) rewrites a success result into `error_agent_stopped_early`, the same way `detect-agent-timeout.sh` does for #567, so every downstream step sees a failure. `plan-coverage-step.sh` downgrades `complete` to `partial` when the PR body declares tasks remaining.

**Tech Stack:** Bash 5, jq, GitHub Actions YAML, Layer-1 fixture tests with `tests/mocks/gh`.

**Spec:** `docs/superpowers/specs/2026-12-19-headless-stopped-early-guard-design.md`

## Global Constraints

- Every new script starts `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`.
- Inline bash in YAML stays ≤5 lines. Logic lives in `scripts/`.
- `actionlint` and `shellcheck -x -e SC1091` are clean on every touched file.
- Both detectors only **downgrade**. Agent text can never turn a failure into a success.
- New class name: `agent_stopped_early`. New subtype: `error_agent_stopped_early`. New step output: `stopped-early=true|false`. New coverage reason: `pr-body-remaining`.
- No CHANGELOG edit: git-cliff generates it.

## Review Focus

- A success summary in the past tense ("Waited for the full suite in the foreground; 71/71 pass.") must stay `success`. Task 2 pins it.
- A PR body that says "Remaining: none", or that has an unchecked *testing* checklist item with no `Task N`, must not downgrade. Task 4 pins both.
- An empty PR body is not a fetch failure. Task 4 pins it.
- The #746 message carries digits (`41/71`). `classify-failure.sh` must key on the subtype before its digit-matching text branches. Task 3 pins it.
- A result that is already an error (e.g. `error_max_turns` with `is_error: false`) is never rewritten. Task 2 pins it.

---

### Task 1: Tell the agent it runs unattended

**Files:** `scripts/build-agent-prompt.sh`, `tests/run-build-agent-prompt-tests.sh`, `commands/gh/implementation-contract.md`

**Interfaces:**
- Produces: a footer paragraph present for every `PROMPT_FORGE`/`PROMPT_PUSH` combination.

- [ ] **Step 1: Write the failing test.** In `tests/run-build-agent-prompt-tests.sh`, add a section `"unattended-run rule (#775)"`. For the GitHub default, `PROMPT_FORGE=azdo`, and `PROMPT_FORGE=azdo PROMPT_PUSH=0`, assert the prompt contains each of these:
  - `run_in_background`
  - `nohup`
  - `foreground`
  - `never end your turn to wait`

- [ ] **Step 2: Run** `bash tests/run-build-agent-prompt-tests.sh`. Expected: the new assertions FAIL.

- [ ] **Step 3: Implement.** In `scripts/build-agent-prompt.sh`, directly after `printf 'Read CLAUDE.md and follow the house rules.\n'`, add a forge-independent paragraph headed `You run unattended.` It states:
  - There is no next turn. When you stop replying, the session ends and unfinished plan tasks are lost.
  - Never background a command (`run_in_background`, a trailing `&`, `nohup`), and never end your turn to wait for one.
  - Run long test suites in the foreground with an adequate timeout.
  - Finish every plan task before your final message.

  Add a comment citing #775 / run 47140222910.

- [ ] **Step 4: Update the contract.** In `commands/gh/implementation-contract.md`, add one bullet with the same rule to both `## Turn budget discipline — non-negotiable` sections (currently lines 90 and 186). Use backslash-escaped backticks, as the surrounding text inside the quoted contract does.

- [ ] **Step 5: Run** `bash tests/run-build-agent-prompt-tests.sh`. Expected: all pass.

- [ ] **Step 6: Commit and push.** Use the message `fix(pipeline): tell headless agents never to background and wait (#775)`.

### Task 2: Detect a run that stopped to wait

**Files:** `scripts/detect-stopped-early.sh`, `tests/run-stopped-early-tests.sh`, `tests/fixtures/result-stopped-early.json`

**Interfaces:**
- Produces: `scripts/detect-stopped-early.sh`.
  - Env: `RESULT_FILE`.
  - Stdout, and `$GITHUB_OUTPUT` when set: `stopped-early=true|false`.
  - Exit codes: 0 decided, 2 `RESULT_FILE` unset, 64 unreadable, 65 not JSON.
  - On true it rewrites `RESULT_FILE` in place: `.is_error=true`, `.subtype="error_agent_stopped_early"`, `.original_subtype=<old subtype>`. Every other field is kept, including `.result`, `.num_turns` and `.total_cost_usd`.

- [ ] **Step 1: Add the fixture.** Create `tests/fixtures/result-stopped-early.json`, shaped like `result-success-cheap.json`:
  - `subtype: "success"`, `is_error: false`, `num_turns: 78`, `total_cost_usd: 4.75`
  - `.result`: `"41/71 runners green so far. I'll resume when the background waiter reports the suite summary."`

- [ ] **Step 2: Write the failing tests.** Create `tests/run-stopped-early-tests.sh`, using `tests/run-agent-timeout-tests.sh`'s harness (`unset GITHUB_OUTPUT`, `assert_eq`, `field`, temp copies of fixtures). Cases:
  - The #746 fixture → `stopped-early=true`. Subtype is `error_agent_stopped_early`. `is_error` is `true`. `original_subtype` is `success`. `num_turns` is still `78`. `.result` is unchanged.
  - Text `"Tests are running. I will continue once they finish."` → true.
  - Text `"Waiting for the background test job to complete."` → true.
  - `result-success-cheap.json` → false, and the file is byte-identical afterwards (`cmp`).
  - Text `"Waited for the full suite in the foreground; 71/71 pass. PR opened."` → false.
  - Text `"All tasks done. The CI suite will continue to run on the PR."` → false. It is not first person.
  - `result-max-turns-unflagged.json` with its `.result` replaced by the #746 text → false. The subtype is not `success`.
  - `RESULT_FILE` unset → exit 2. Missing file → exit 64. Non-JSON → exit 65.
  - With `GITHUB_OUTPUT` set to a temp file, the file holds `stopped-early=true`.

- [ ] **Step 3: Run** `bash tests/run-stopped-early-tests.sh`. Expected: FAIL, because the script is missing.

- [ ] **Step 4: Implement `scripts/detect-stopped-early.sh`.**
  - Act only when `.is_error != true` and `.subtype == "success"`.
  - Match `.result` case-insensitively with `grep -qiE` against both of these ERE patterns. `’` is the typographic apostrophe:
    - `\bI(['’]ll| will) (resume|continue|proceed|check back|follow up|pick (it|this) up)\b`
    - `\b(waiting|wait) (for|on|until)\b[^.]{0,80}\b(background|waiter|suite|tests?|runners?|job|command|process)\b`
  - Feed the text with `printf '%s'`, not `<<<`, to avoid the SIGPIPE pattern guarded in #728.
  - Rewrite through a `mktemp` file plus `mv`.
  - On true, print `::warning title=Agent stopped early::the agent ended its turn to wait for a command; grading the pushed work`.
  - The header comment cites #775 and explains why text-keying is acceptable here but not for pause classes (#521): it can only downgrade a run.

- [ ] **Step 5: Run** `bash tests/run-stopped-early-tests.sh` and `shellcheck -x scripts/detect-stopped-early.sh tests/run-stopped-early-tests.sh`. Expected: all pass, no findings.

- [ ] **Step 6: Commit and push.** Use the message `fix(pipeline): detect a headless run that ended itself to wait (#775)`.

### Task 3: Classify, stop retrying, and report the new subtype

**Files:** `scripts/classify-failure.sh`, `scripts/lib/retry-policy.sh`, `scripts/post-run-report.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: the rewritten result shape from Task 2, i.e. `tests/fixtures/result-stopped-early.json` after `detect-stopped-early.sh`.
- Produces: `class=agent_stopped_early`, `pause=false`. `retry_policy agent_stopped_early 1` prints `decision=stop`.

- [ ] **Step 1: Write the failing tests** in `tests/run-script-tests.sh`.
  - In section `classify-failure — buckets per fixture`, copy the Task 2 fixture to a temp file, run the detector on it, then the classifier. Assert `class=agent_stopped_early` and `pause=false`. The digits in `41/71` must not produce `transient`.
  - Next to the `agent_timeout` retry assertions (≈line 4022), add: `CLASS=agent_stopped_early ATTEMPT=1 … DRY_RUN=1` → `decision=stop`, and no `unknown CLASS`.
  - In the post-run-report render-only tests, use the rewritten fixture:
    - With `PR_PRESENT=true PLAN_COVERAGE=complete`, assert `:warning:`, `ai:partial` and `stopped early`.
    - With `PR_PRESENT=false`, assert `:x:` and `ai:failed`.
    - Assert the rendered turns are `78`, a real number and not `unknown`.

- [ ] **Step 2: Run** `bash tests/run-script-tests.sh 2>&1 | grep -E '✗'`. Expected: the new assertions fail.

- [ ] **Step 3: Implement.**
  - **`classify-failure.sh`:** add `elif [[ "$subtype" == "error_agent_stopped_early" ]]; then class=agent_stopped_early` directly after the `error_agent_timeout` branch. Add the class to the header's class list.
  - **`retry-policy.sh`:** add `agent_stopped_early` to the `out_of_credits|…|agent_timeout|bug)` stop row, with a comment: the work is on the PR, and a retry repeats a full run from the issue.
  - **`post-run-report.sh`:** add a branch right after the `error_agent_timeout` one (≈line 477), mirroring its PR-present / no-PR split.
    - PR present: `STATUS_TEXT` is `stopped early: the agent ended its turn to wait for a command` followed by the coverage detail (`: plan task(s) … have no file in the PR` when partial). Label `ai:partial`.
    - No PR: `failed: stopped early before a PR was opened`, `ai:failed`.
    - Leave the timeout-only `unknown` turns/cost handling untouched.

- [ ] **Step 4: Run** `bash tests/run-script-tests.sh`. Expected: all pass.

- [ ] **Step 5: Commit and push.** Use the message `fix(pipeline): grade a stopped-early run partial, never retry it (#775)`.

### Task 4: Downgrade coverage when the PR body lists remaining tasks

**Files:** `scripts/check-pr-remaining-tasks.sh`, `scripts/plan-coverage-step.sh`, `tests/run-plan-coverage-tests.sh`

**Interfaces:**
- Produces: `scripts/check-pr-remaining-tasks.sh`.
  - Env: `PR_BODY_FILE`.
  - Stdout: one line, the ascending, de-duplicated, comma-separated task numbers. Empty when there are none.
  - Exit codes: 0, or 2 when `PR_BODY_FILE` is unset or unreadable.
- Produces: `plan-coverage-step.sh` writes `coverage=partial`, `missing-tasks=<list>`, `unparsed-tasks=` and `reason=pr-body-remaining` when the structural grade was `complete` and the list is non-empty.

- [ ] **Step 1: Write the failing tests** in `tests/run-plan-coverage-tests.sh`, in a new section `check-pr-remaining-tasks.sh (#775)`. Each body is written to `$T` with `printf`.
  - `- [x] Task 1: prompt\n- [ ] Task 2: detector` → `2`
  - `## Remaining\n- Task 2 — wiring\n- Task 3\n## Testing\n- Task 1 tested` → `2,3`
  - `**Not yet done:**\n- Task 4` → `4`
  - `Task 2: not started` → `2`
  - `Remaining: none\n- [x] Task 1\n- [x] Task 2` → empty
  - `## Testing\n- [ ] manual playtest owed` → empty
  - `## Remaining risks\nNone.` → empty
  - `PR_BODY_FILE` unset → exit 2

- [ ] **Step 2: Write the failing step tests** in the `plan-coverage-step.sh (gh mocked)` section.
  - Map `pr view` to a body file containing `- [ ] Task 2`. Use issue and changed-file fixtures that grade `complete` (`$T/changed-all.txt`). Assert `coverage=partial`, `missing-tasks=2` and `reason=pr-body-remaining`.
  - Map `pr view` to an empty file → the grade stays `complete`.
  - Map `pr view` to a failure in `GH_MOCK_FAIL_MAP` → `unverifiable` / `fetch-failed`.
  - The existing partial case (`2,3`) stays `2,3`. Assert that the gh log contains `pr view 7`.

- [ ] **Step 3: Run** `bash tests/run-plan-coverage-tests.sh`. Expected: the new assertions FAIL.

- [ ] **Step 4: Implement `check-pr-remaining-tasks.sh`** as a single `awk` pass (case-insensitive via `tolower`).
  - A line that is an unchecked box (`^[[:space:]]*[-*][[:space:]]+\[ \]`) and names `task[[:space:]]+[0-9]+` → that number.
  - A heading line (`^#+ ` or a line that is wholly `**…**`) sets a flag. The flag is on when the heading matches `remaining|not (yet )?(done|started)|outstanding|todo|to do|pending`, and is cleared by the next heading. While it is on, list items naming `Task N` count.
  - A line naming `Task N` and then, later in the same line, `not (yet )?(started|done|implemented)|remaining|pending|todo` → that number.
  - Output: `sort -nu | paste -sd,`.

- [ ] **Step 5: Wire into `plan-coverage-step.sh`.**
  - After the existing grade lands in `$work/grade.txt`, fetch with `gh pr view "$PR_NUMBER" --repo "$REPO" --json body --jq .body > "$work/pr-body.md"`, or call `fetch_failed` on error. An empty body is fine.
  - If `grade.txt` holds `coverage=complete` and the remaining list is non-empty, write the four partial keys instead of `grade.txt`. Otherwise `cat` `grade.txt` as today.
  - Update the header comment.

- [ ] **Step 6: Run** `bash tests/run-plan-coverage-tests.sh` and `shellcheck -x` on both scripts. Expected: all pass.

- [ ] **Step 7: Commit and push.** Use the message `fix(pipeline): grade partial when the PR body lists remaining tasks (#775)`.

### Task 5: Wire the detector into the gate

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: `scripts/detect-stopped-early.sh` (Task 2) and the `agent_stopped_early` class (Task 3).

- [ ] **Step 1: Write the failing tests.** In `tests/run-script-tests.sh`, after section `agent timeout wiring (#567)`, add section `stopped-early wiring (#775)`. Reuse `$gate535` and `first_line`, and assert:
  - `run: bash .claude-pipeline/scripts/detect-stopped-early.sh` is in the gate.
  - `steps.stopped_early.outputs.stopped-early == 'true'` is in the gate. This is the `find_pr` condition.
  - Line order: `id: agent_timeout` < `id: stopped_early` < `id: classify_failure`.
  - The workflow's `failure-class` output description mentions `agent_stopped_early`.

- [ ] **Step 2: Run** `bash tests/run-script-tests.sh 2>&1 | grep -E '✗'`. Expected: the new assertions fail.

- [ ] **Step 3: Implement** in `.github/workflows/agent-implement.yml`.
  - In `implement_gate`, between `Detect an agent wall-clock timeout` and `Classify failure`, add step `Detect a run that stopped to wait`:
    - `id: stopped_early`
    - `if: always() && steps.result.outputs.result-file != ''`
    - `env: RESULT_FILE: ${{ steps.result.outputs.result-file }}`
    - `run: bash .claude-pipeline/scripts/detect-stopped-early.sh`
    - A comment citing #775 / run 47140222910.
  - Extend the gate's `find_pr` `if:` (≈line 1603) with `|| steps.stopped_early.outputs.stopped-early == 'true'`.
  - Add `agent_stopped_early` to the class list in the `failure-class` output description (≈line 394).

- [ ] **Step 4: Run** `actionlint .github/workflows/agent-implement.yml` and `bash tests/run-script-tests.sh`. Expected: clean, all pass.

- [ ] **Step 5: Commit and push.** Use the message `fix(pipeline): run the stopped-early detector in the implement gate (#775)`.

### Task 6: Full-suite verification

**Files:** none (verification only)

- [ ] **Step 1: Run** `just lint` and `bash tests/run-all.sh`. Expected: no shellcheck/actionlint findings, and every runner green, including the new `run-stopped-early-tests.sh`, which `run-all.sh` discovers automatically.

- [ ] **Step 2: Update the draft PR.** Its description lists Tasks 1–5 as done, with no remaining tasks.
