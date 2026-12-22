# Pre-agent setup script (#984) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add an optional `agent-setup-script` input that runs a consumer script
(for example, one that starts the GPU Chromium) before the implementing agent
and before the self-fix agent.

**Architecture:** A new wrapper, `scripts/run-agent-setup.sh`, validates a
repo-relative path and runs it with `bash`. One step in `implement` and one in
each review job calls the wrapper. The script exports its variables through
`$GITHUB_ENV`, so they reach the agent subprocesses. The setup step gets no
secrets.

**Tech Stack:** Bash 5, GitHub Actions YAML, Python 3 + PyYAML (structural
tests), actionlint, shellcheck.

**Spec:** `docs/superpowers/specs/2026-12-21-agent-setup-script-gpu-runners-design.md`

## Global Constraints

- Input name: `agent-setup-script`, type `string`, default `''`. Declare it in
  `agent-implement.yml` and `claude-implement.yml`; the shim forwards it
  verbatim.
- The env of every setup step holds only
  `AGENT_SETUP_SCRIPT: ${{ inputs.agent-setup-script }}`. No `secrets.*`, no
  `GH_TOKEN`, no `steps.app_token.*`.
- Do not interpolate the input into `run:`. The run line is exactly
  `bash .claude-pipeline/scripts/run-agent-setup.sh`.
- Wrapper exit codes:
  - `0`: empty input, or the script succeeded.
  - `2`: usage error (bad path, unset `GITHUB_WORKSPACE`).
  - otherwise: the script's own exit code.
- The `implement` step has `timeout-minutes: 10`. Each review-job setup step
  has `continue-on-error: true` and `timeout-minutes: 5`, and both review jobs'
  own cap goes from 45 to 50.
- Docs rule, in these words in all three places (input description,
  `docs/CONSUMER-SETUP.md`, `docs/RUNNER-REQUIREMENTS.md`): "Public repos must
  not run the agent job on self-hosted runners". It is documentation only: add
  no runtime check for it.
- The script prelude is `set -euo pipefail` + `IFS=$'\n\t'`. No `eval`.
- Do not change `runner-labels` in `.github/workflows/agent.yml` (this repo
  dogfoods on `ubuntu-latest`).

## Review Focus

- A path with spaces (`ci/gpu setup.sh`) must work. Pin it with a wrapper test
  (Task 1).
- A symlink inside the repo that points outside the workspace must be refused
  with exit 2. Pin it with a wrapper test (Task 1).
- A script that backgrounds Chromium must not hang the step: the wrapper must
  not wait on children beyond the script's own exit. Pin it with a test whose
  script starts `sleep 30 &` and the wrapper returns in under 5 s (Task 1).
- Paused or attempt-capped runs must not run setup. Pin the `if:` in the
  structural test (Task 2).
- Self-fix must not run after a failed setup. Pin the `self_fix` gate in the
  structural test (Task 2).
- A setup script that hangs in a review job must not cancel the job, which would
  leave the issue with no verdict (#474). Pin the 5-minute step cap in the
  structural test and the 50-minute job cap in `run-script-tests.sh` (Task 2).

---

### Task 1: Wrapper script `run-agent-setup.sh`

**Files:**
- Create: `scripts/run-agent-setup.sh`
- Create: `tests/run-agent-setup-tests.sh`

**Interfaces:**
- Consumes: env `AGENT_SETUP_SCRIPT` (may be empty), `GITHUB_WORKSPACE`,
  optionally `GITHUB_ENV`.
- Produces: `scripts/run-agent-setup.sh`, run as `bash scripts/run-agent-setup.sh`.
  Exit codes as in Global Constraints. Usage errors print
  `::error title=Agent setup script::<reason>`. A non-zero script exit prints
  `::error title=Agent setup script::<path> exited <code>` and exits with that
  code.

- [ ] **Step 1: Write the failing tests**

  Add `tests/run-agent-setup-tests.sh` in the same harness style as
  `tests/run-gate-runner-isolation-tests.sh`: `pass`/`fail` counters,
  `mktemp -d` workspace, `trap` cleanup. Each case sets
  `GITHUB_WORKSPACE=$T/ws` and `GITHUB_ENV=$T/env`, then asserts the exit code
  and the output:

  | Case | Setup | Expect |
  |---|---|---|
  | `empty_input_noop` | `AGENT_SETUP_SCRIPT=''` | exit 0, no `::error` |
  | `absolute_path_refused` | `/etc/passwd` | exit 2, `::error title=Agent setup script::` |
  | `dotdot_refused` | `ci/../../x.sh` | exit 2 |
  | `missing_file_refused` | `ci/nope.sh` | exit 2 |
  | `directory_refused` | `ci` (a dir) | exit 2 |
  | `symlink_escape_refused` | `ci/link.sh` → `$T/outside.sh` | exit 2, outside script not run (marker file absent) |
  | `unset_workspace_refused` | `GITHUB_WORKSPACE` unset | exit 2 |
  | `exports_reach_github_env` | script does `echo PW_CDP_ENDPOINT=http://127.0.0.1:9222 >> "$GITHUB_ENV"` | exit 0, `$GITHUB_ENV` contains that line |
  | `runs_from_workspace` | script writes `$PWD` to a file | file holds `$T/ws` |
  | `path_with_spaces` | `ci/gpu setup.sh` | exit 0, script ran |
  | `exit_code_propagated` | script `exit 7` | exit 7, `::error title=Agent setup script::ci/fail.sh exited 7` |
  | `background_child_does_not_block` | script `sleep 30 >/dev/null 2>&1 & disown` | wrapper returns in under 5 s |

- [ ] **Step 2: Run to verify failure**

  Run: `bash tests/run-agent-setup-tests.sh`
  Expected: FAIL (script missing).

- [ ] **Step 3: Implement `scripts/run-agent-setup.sh`**

  Use guard clauses in this order:
  1. Empty input → print `no agent-setup-script configured` and exit 0.
  2. `: "${GITHUB_WORKSPACE:?…}"` handled as exit 2.
  3. Absolute path → exit 2.
  4. Any `..` path segment → exit 2.
  5. `realpath -e` the joined path. It must be a regular file whose resolved
     path starts with the `realpath` of `GITHUB_WORKSPACE` plus `/`; otherwise
     exit 2.

  Then `cd "$GITHUB_WORKSPACE"` and `bash "$resolved"`, capturing the exit code
  with `|| rc=$?`. Add a header comment documenting the env vars and exit codes,
  as `ensure-toolchain.sh` does.

- [ ] **Step 4: Run to verify pass, then lint**

  Run: `bash tests/run-agent-setup-tests.sh && shellcheck -x scripts/run-agent-setup.sh tests/run-agent-setup-tests.sh`
  Expected: all cases pass; shellcheck prints nothing.

- [ ] **Step 5: Commit**

  ```bash
  git add scripts/run-agent-setup.sh tests/run-agent-setup-tests.sh
  git commit -m "feat(pipeline): add run-agent-setup.sh wrapper (#984)"
  ```

### Task 2: Wire the input into the workflows, and document it

**Files:**
- Modify: `.github/workflows/agent-implement.yml`
- Modify: `.github/workflows/claude-implement.yml`
- Create: `tests/run-agent-setup-workflow-tests.sh`
- Modify: `tests/run-pipeline-alarm-tests.sh`
- Modify: `tests/run-script-tests.sh`
- Modify: `docs/CONSUMER-SETUP.md`
- Modify: `docs/RUNNER-REQUIREMENTS.md`

**Interfaces:**
- Consumes: `scripts/run-agent-setup.sh` from Task 1.
- Produces: input `agent-setup-script`, and step `id: agent_setup` in jobs
  `implement`, `ai_review_ai_merge` and `ai_review_human_merge`.

- [ ] **Step 1: Write the failing structural test**

  Add `tests/run-agent-setup-workflow-tests.sh`. Copy the shape of
  `tests/run-billing-label-workflow-tests.sh`: a python `check_workflows <wf>
  <shim>` that prints one problem per line, then mutation deltas against a
  broken copy. Assertions:

  1. `on.workflow_call.inputs.agent-setup-script` exists in both files with
     `type: string` and `default: ''`. The shim's `jobs.forward.with` maps it to
     `${{ inputs.agent-setup-script }}`.
  2. In `jobs.implement.steps`, the step with `id: agent_setup` comes after
     ids `gate_runner_isolation`, `pause_gate` and `attempt_cap`, and before
     `agent_reached`. Its `if` contains `inputs.agent-setup-script != ''`,
     `steps.attempt_cap.outputs.proceed != 'false'` and
     `steps.pause_gate.outputs.paused != 'true'`, and does not contain
     `stub-claude`. It has `timeout-minutes: 10`.
  3. In each of `ai_review_ai_merge` and `ai_review_human_merge`:
     - `agent_setup` comes before `self_fix`;
     - split on `&&`, its `if` clauses minus `inputs.agent-setup-script != ''`
       equal the `self_fix` clauses minus
       `steps.agent_setup.outcome != 'failure'`, and both removed clauses are
       present;
     - it has `continue-on-error: true` and `timeout-minutes: 5`.
  4. Every `agent_setup` step:
     - `run` equals `bash .claude-pipeline/scripts/run-agent-setup.sh`;
     - `env` keys equal `{"AGENT_SETUP_SCRIPT"}`;
     - the env value is `${{ inputs.agent-setup-script }}`;
     - no env value contains `secrets.`, `GH_TOKEN` or `app_token`.
  5. The sentence "Public repos must not run the agent job on self-hosted
     runners" is in the input's description, `docs/CONSUMER-SETUP.md` and
     `docs/RUNNER-REQUIREMENTS.md`. Collapse whitespace before comparing.

  Mutations, each asserting that its problem line appears only after the
  mutation:
  - drop the shim forward;
  - move `agent_setup` after `agent_reached`;
  - remove the pause clause;
  - add `GH_TOKEN: ${{ secrets.X }}` to the env;
  - drop the `self_fix` outcome gate;
  - drop `continue-on-error`;
  - drop the review step's `timeout-minutes`;
  - drop `steps.find_pr.outputs.found == 'true'` from a review setup `if`.

  Then update two existing pins. They record an inventory this task changes on
  purpose, so this is not weakening a test to make it pass:
  - `tests/run-pipeline-alarm-tests.sh`: the count of
    `steps.pause_gate.outputs.paused != 'true'` goes from 9 to 10; add "the
    agent setup script (#984)" to the message.
  - `tests/run-script-tests.sh`: `^    timeout-minutes: 45$` becomes
    `^    timeout-minutes: 50$` (still 2 matches); the message says 50 minutes
    (#474, #984).

- [ ] **Step 2: Run to verify failure**

  Run each on its own: `bash tests/run-agent-setup-workflow-tests.sh`,
  `bash tests/run-pipeline-alarm-tests.sh`, `bash tests/run-script-tests.sh`
  Expected: all three FAIL: the missing input and steps, the count 9 instead of
  10, and no job capped at 50.

- [ ] **Step 3: Edit `agent-implement.yml`**

  - Add the input after `allow-shared-gate-runner`. Its description says: a
    repo-relative path to a bash script run before the agent and before
    self-fix. It may export to `$GITHUB_ENV` (e.g. `PW_CDP_ENDPOINT`). It
    receives no secrets. It runs from the default-branch checkout. Example
    `ci/start-gpu-chromium.sh`. It ends with the docs rule sentence from Global
    Constraints.
  - `implement`: insert the step "Run agent setup script" (`id: agent_setup`)
    directly before "Mark the agent step reached". Add a comment: pre-agent
    and trusted (#535); a failure lands in `implement_prefail` (#597).
  - Both review jobs: insert "Run agent setup script (self-fix)" directly
    before "Ensure OpenCode toolchain (self-fix)". Give it that step's `if`
    minus the opencode clause, plus the input clause. Add
    `&& steps.agent_setup.outcome != 'failure'` to the "Self-fix loop" `if`.
    The two jobs differ: only `ai_review_ai_merge` has the `self_mod_guard`
    clause.
  - Both review jobs: raise the job's `timeout-minutes` from 45 to 50 and add
    the 5-minute setup cap to the comment above it that explains the budget.

- [ ] **Step 4: Edit `claude-implement.yml`**

  Declare `agent-setup-script` (`type: string`, `default: ''`) and forward it in
  `jobs.forward.with`.

- [ ] **Step 5: Document it**

  - `docs/CONSUMER-SETUP.md`: add an `agent-setup-script` row to the
    "Isolation inputs (#592)" table. Add a short subsection, "Pre-agent setup
    (GPU browser tests, #984)", covering:
    - the contract: a repo-relative path run with bash, exports via
      `$GITHUB_ENV`, no secrets, a 10-min cap, and a failure reported
      pre-agent;
    - in review jobs, a failed setup skips self-fix and keeps the
      `request_changes` verdict;
    - the rule, first and in bold: the docs rule sentence from Global
      Constraints. Reason in one line: the job runs an LLM with Bash and write
      tokens on a machine that can reach the LAN;
    - a stub snippet, introduced as "private repos only", with `runner-labels`,
      `gate-runner-labels: '["ubuntu-latest"]'` and `agent-setup-script`;
    - the sandbox (#835): with the env scrub on, agent subprocesses run in their
      own PID namespace, so a restart command that uses `pkill` cannot reach a
      browser the setup script started. Loopback access to the CDP port from
      inside the sandbox is unverified; check it on the first run. Do not
      suggest turning the scrub off.
  - `docs/RUNNER-REQUIREMENTS.md`: under "Provisioning self-hosted runners",
    add "Job-container runners". On a runner whose jobs run in a container
    image (e.g. an ephemeral GPU image), that image must satisfy
    `ensure-toolchain.sh`. That means `rg jq gh` are present, or apt works as
    the job user. It also needs the agent CLI prerequisites from "When
    `AGENT=…`". In the section's opening paragraph, next to the ADR-001 caveat,
    add the docs rule sentence.

- [ ] **Step 6: Run tests and lint**

  Run: `bash tests/run-agent-setup-workflow-tests.sh && bash tests/run-agent-isolation-tests.sh && bash tests/run-billing-label-workflow-tests.sh && bash tests/run-subprocess-env-scrub-tests.sh && bash tests/run-pipeline-alarm-tests.sh && bash tests/run-script-tests.sh && shellcheck -x -e SC1091 tests/run-agent-setup-workflow-tests.sh && actionlint .github/workflows/agent-implement.yml .github/workflows/claude-implement.yml`
  Expected: all pass; actionlint prints nothing.

- [ ] **Step 7: Commit**

  ```bash
  git add .github/workflows/agent-implement.yml .github/workflows/claude-implement.yml \
    tests/run-agent-setup-workflow-tests.sh tests/run-pipeline-alarm-tests.sh \
    tests/run-script-tests.sh docs/CONSUMER-SETUP.md docs/RUNNER-REQUIREMENTS.md
  git commit -m "feat(pipeline): add agent-setup-script input for GPU runners (#984)"
  ```

### Task 3: Full suite

**Files:** none (verification only)

- [ ] **Step 1: Run everything**

  Run: `bash tests/run-all.sh`
  Expected: `failed: 0`.
