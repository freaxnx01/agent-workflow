# Post-agent fresh App token (#1026) Implementation Plan

> **For agentic workers:** Implement this plan task by task, in order. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** After the agent step, the `implement` job mints a fresh App token outside the agent's env and uses it to push the agent's unpushed commits and to run `Verify or recover PR`, so runs longer than the one-hour token lifetime lose no committed work.

**Architecture:** A sourced lib overrides the `extraheader` that `actions/checkout` persisted, per process, through `GIT_CONFIG_COUNT` env (no `.git/config` write). A new script pushes the current branch, non-forced. Two new workflow steps (fresh mint, push) sit after the last agent step; `Verify or recover PR` gets the fresh token. The agent prompt now says: on an auth error keep committing locally, the pipeline pushes.

**Tech Stack:** Bash 5, git ≥ 2.31 (`GIT_CONFIG_COUNT`), `jq`, Python 3 (test-only HTTP listener and YAML checks), GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-12-23-post-agent-fresh-token-design.md`

## Global Constraints

- The agent steps (`Run Claude Code`, `Run Claude Agent SDK`, `Run OpenCode`, stub) gain no new env, secret or credential. Nothing references `steps.post_agent_token` before the last agent step.
- Never force-push. Never push the default branch or a detached `HEAD`.
- Never write a token to `.git/config`, `$GITHUB_ENV`, `$GITHUB_OUTPUT`, a log line or a file. Mask the base64 header value with `::add-mask::`.
- The new mint pins `actions/create-github-app-token@fee1f7d63c2ff003460e3d139729b119787bc349  # v2.2.2`, is `continue-on-error: true`, and is scoped to exactly `permission-contents: write`, `permission-pull-requests: write`, `permission-workflows: ${{ inputs.app-token-workflows-write && 'write' || '' }}`.
- No new workflow input, secret or caller permission. `implement` job id and `name:` unchanged.
- `IS_ERROR` handling in `verify-or-recover-pr.sh`, `detect-token-expiry.sh`, the `PIPELINE-TOKEN-EXPIRED` literal and the `implement_gate` job stay as they are.
- New scripts start with `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'` and a header comment listing env, outputs and exit codes, mode 0755 like their neighbours. Tests never reach a real remote: every push test pins `PUSH_APPLY`/`SALVAGE_APPLY` or runs against a local bare repo.
- An existing assertion may only change where a task names it.

## Review Focus

- **The draft PR already exists and the agent committed two more tasks after the expiry.** Those commits must reach the PR branch (Task 2: existing-remote case; Task 4: the push step runs before `Verify or recover PR` whatever that script decides).
- **The agent never pushed at all (token expired before its first push).** The branch must be created on the remote so `Verify or recover PR` can open the PR (Task 2: never-pushed case).
- **The agent hit `claude-timeout-minutes` and left no result file.** Commits must still be pushed (Task 4: the push step's `if:` does not read the result file).
- **Two Authorization headers.** The stale persisted header must not be sent alongside the fresh one (Task 1: HTTP listener test).
- **The agent left a `pre-push` hook.** It must not run with the fresh token (Task 1: `core.hooksPath=/dev/null` asserted; Task 2: hook-planted case).

---

### Task 1: Per-process git auth override lib

**Files:** `scripts/lib/git-fresh-auth.sh`, `tests/run-git-fresh-auth-tests.sh`

- Create: `scripts/lib/git-fresh-auth.sh`
- Test: `tests/run-git-fresh-auth-tests.sh`

**Interfaces:**

- Produces `git_fresh_auth_export <token>` (sourced). Empty token → returns 0, exports nothing. Otherwise reads `GIT_CONFIG_COUNT` (unset/empty = 0) as `n` and exports three pairs at `n`, `n+1`, `n+2`, then `GIT_CONFIG_COUNT=n+3`:
  1. `http.${GITHUB_SERVER_URL:-https://github.com}/.extraheader` = `` (empty, resets the list)
  2. same key = `AUTHORIZATION: basic <base64 -w0 of "x-access-token:<token>">`
  3. `core.hooksPath` = `/dev/null`
- Prints `::add-mask::<base64 value>` to stdout. Prints nothing else, never the token.

- [ ] **Step 1: Write the failing tests** in `tests/run-git-fresh-auth-tests.sh` (copy the pass/fail/summary scaffolding of `tests/run-token-expiry-tests.sh`):
  - `export_empty_token_exports_nothing`: `GIT_CONFIG_COUNT` stays unset.
  - `export_sets_three_pairs`: after `git_fresh_auth_export tok123` with `GITHUB_SERVER_URL=https://github.com`: `GIT_CONFIG_COUNT=3`, `GIT_CONFIG_KEY_0=http.https://github.com/.extraheader`, `GIT_CONFIG_VALUE_0=` (empty), `GIT_CONFIG_VALUE_1="AUTHORIZATION: basic $(printf 'x-access-token:tok123' | base64 -w0)"`, `GIT_CONFIG_KEY_2=core.hooksPath`, `GIT_CONFIG_VALUE_2=/dev/null`.
  - `export_appends_after_existing_pairs`: with `GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=x` preset → `GIT_CONFIG_COUNT=4`, `GIT_CONFIG_KEY_0` still `user.name`, new pairs at 1..3.
  - `export_masks_header_not_token`: stdout contains `::add-mask::` + the base64 value and does not contain `tok123`.
  - `single_authorization_header_sent`: start a Python `http.server` on `127.0.0.1:0` in the background whose `do_GET` appends `len(self.headers.get_all('Authorization') or [])` and the header value to a file and answers 404; init a repo whose `.git/config` has `http.http://127.0.0.1:<port>/.extraheader = AUTHORIZATION: basic <base64 of x-access-token:STALE>`; with `GITHUB_SERVER_URL=http://127.0.0.1:<port>` and `GIT_TERMINAL_PROMPT=0`, export `FRESH` and run `git ls-remote http://127.0.0.1:<port>/o/r.git || true`. Assert the first logged request has count `1` and its value decodes to `x-access-token:FRESH`. Kill the server in the `trap`.
  - `hooks_disabled`: in a repo with an executable `.git/hooks/pre-commit` that writes a marker file, after export, `git commit --allow-empty -m x` leaves no marker.

- [ ] **Step 2: Run** `bash tests/run-git-fresh-auth-tests.sh` — expected: FAIL (lib missing).
- [ ] **Step 3: Implement** `git_fresh_auth_export` in `scripts/lib/git-fresh-auth.sh`; header comment cites #1026 and the `git help config` reset rule.
- [ ] **Step 4: Run** `bash tests/run-git-fresh-auth-tests.sh` and `shellcheck -x scripts/lib/git-fresh-auth.sh tests/run-git-fresh-auth-tests.sh` — expected: all pass, no findings.
- [ ] **Step 5: Commit** `feat(pipeline): add a per-process git auth override for post-agent steps (#1026)`.

### Task 2: Push the agent's unpushed commits

**Files:** `scripts/push-agent-commits.sh`, `tests/run-push-agent-commits-tests.sh`

- Create: `scripts/push-agent-commits.sh`
- Test: `tests/run-push-agent-commits-tests.sh`

**Interfaces:**

- Consumes: `git_fresh_auth_export` (Task 1), called with `${GIT_PUSH_TOKEN:-}` before any git network call.
- Produces `scripts/push-agent-commits.sh`, cwd = the consumer checkout.
  - Env: `DEFAULT_BRANCH` (required, else exit 2); `GIT_PUSH_TOKEN` (optional); `PUSH_APPLY` (`1`/`0`; default on only when `GITHUB_ACTIONS=true`).
  - Output line `pushed=<true|failed|dry|none>` on stdout and appended to `$GITHUB_OUTPUT` when set. Exit 0 in every decided case.
  - Decision order: branch = `git rev-parse --abbrev-ref HEAD`; `HEAD` or `$DEFAULT_BRANCH` → `none` (plus `::warning::` naming the count when `git rev-list --count origin/$DEFAULT_BRANCH..HEAD` > 0); no commits ahead of `origin/$DEFAULT_BRANCH` → `none`; writes disabled → `dry`; `git push origin "refs/heads/$b:refs/heads/$b"` (no `--force`, no `-u`) → `true`, else `::warning::` with git's stderr → `failed`.

- [ ] **Step 1: Write the failing tests** in `tests/run-push-agent-commits-tests.sh`. Each case builds a bare repo `remote.git` with one commit on `main` and clones it to `work`, runs the script there with `PUSH_APPLY=1` unless stated, and inspects the bare repo:
  - `never_pushed_branch_is_pushed`: `git checkout -b ai/issue-7`, two commits → `pushed=true`, `git -C remote.git rev-parse ai/issue-7` equals local `HEAD`.
  - `existing_branch_gets_new_commits`: push `ai/issue-7` once, add a commit locally → `pushed=true`, remote tip = local `HEAD`.
  - `up_to_date_branch_is_noop`: nothing new → `pushed=true`, remote tip unchanged.
  - `default_branch_is_never_pushed`: commit on `main` → `pushed=none`, stdout has `::warning::`, remote `main` unchanged.
  - `detached_head_is_skipped`: `git checkout --detach` → `pushed=none`.
  - `no_commits_ahead_is_none`: branch at `origin/main` → `pushed=none`, no remote branch created.
  - `non_fast_forward_fails_softly`: remote `ai/issue-7` advanced by another clone → `pushed=failed`, exit 0, remote tip unchanged (proves no force).
  - `apply_off_is_dry`: `PUSH_APPLY=0` → `pushed=dry`, no remote branch.
  - `planted_pre_push_hook_is_ignored`: with `GIT_PUSH_TOKEN=x`, an executable `.git/hooks/pre-push` that `exit 1`s → `pushed=true` (file:// remote ignores the auth header; the hook path override is what's tested).
  - `missing_default_branch_exits_2`.
  - `github_output_written`: with `GITHUB_OUTPUT=$T/out`, the file contains `pushed=true`.
- [ ] **Step 2: Run** `bash tests/run-push-agent-commits-tests.sh` — expected: FAIL (script missing).
- [ ] **Step 3: Implement** `scripts/push-agent-commits.sh` per the interface; source the lib via `$(dirname "${BASH_SOURCE[0]}")/lib/git-fresh-auth.sh`; send the `::add-mask::` line to stdout before anything else.
- [ ] **Step 4: Run** the test file and `shellcheck -x` on both files — expected: all pass.
- [ ] **Step 5: Commit** `feat(pipeline): push the agent's unpushed commits after the run (#1026)`.

### Task 3: Fresh auth in verify-or-recover-pr.sh

**Files:** `scripts/verify-or-recover-pr.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/verify-or-recover-pr.sh`
- Test: `tests/run-script-tests.sh`

**Interfaces:**

- Consumes: `git_fresh_auth_export` (Task 1).
- Produces: `verify-or-recover-pr.sh` reads optional env `GIT_PUSH_TOKEN` and calls `git_fresh_auth_export "${GIT_PUSH_TOKEN:-}"` right after the `ISSUE_NUMBER` guard. Outputs and exit codes unchanged.

- [ ] **Step 1: Write the failing test** in the `verify-or-recover-pr` section of `tests/run-script-tests.sh`: put a stub `git` first on `PATH` that appends `GIT_CONFIG_COUNT=${GIT_CONFIG_COUNT:-}` to a log and exits 1 (it never execs the real git, so no case reaches a network remote); run `verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main PIPELINE_PRS_JSON='[]' BRANCH=ai/issue-42 BRANCH_AHEAD=true WORKTREE_DIRTY=false GIT_PUSH_TOKEN=tok` with `BRANCH_REMOTE_EXISTS` unset so `ls-remote` runs; assert the log contains `GIT_CONFIG_COUNT=3` (`verify_pr uses the fresh token for git (#1026)`). Also edit `verify_run` to prefix `SALVAGE_APPLY=0` before `"$@"` (a caller's `env SALVAGE_APPLY=…` still wins), so no case can push from the CI checkout.
- [ ] **Step 2: Run** `bash tests/run-script-tests.sh` — expected: the new assertion fails, all others pass.
- [ ] **Step 3: Implement** the source + call in `verify-or-recover-pr.sh`; add `GIT_PUSH_TOKEN` to its header's optional env list.
- [ ] **Step 4: Run** `bash tests/run-script-tests.sh` — expected: PASS.
- [ ] **Step 5: Commit** `fix(pipeline): verify-or-recover-pr uses the fresh token for git (#1026)`.

### Task 4: Workflow wiring and the isolation guard

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-agent-isolation-tests.sh`, `tests/run-script-tests.sh`

- Modify: `.github/workflows/agent-implement.yml`
- Test: `tests/run-agent-isolation-tests.sh`
- Test: `tests/run-script-tests.sh`

**Interfaces:**

- Consumes: `scripts/push-agent-commits.sh` (Task 2), `GIT_PUSH_TOKEN` in `verify-or-recover-pr.sh` (Task 3).
- Produces, in the `implement` job, between `Adapt execution_file -> result.json` and `Export result for the gate`:
  - `Mint a fresh App token for the post-agent steps`, `id: post_agent_token`, `if: ${{ always() && env.PIPELINE_APP_ID != '' && steps.agent_reached.outputs.reached == 'true' && !inputs.dry-run }}`, scope per Global Constraints.
  - `Push the agent's unpushed commits`, `id: push_commits`, `if: ${{ always() && steps.agent_reached.outputs.reached == 'true' && !inputs.dry-run }}`, env `DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}`, `GIT_PUSH_TOKEN: ${{ steps.post_agent_token.outputs.token }}`, `run: bash .claude-pipeline/scripts/push-agent-commits.sh`.
  - `Verify or recover PR`: `GH_TOKEN: ${{ steps.post_agent_token.outputs.token || steps.app_token.outputs.token || github.token }}` and `GIT_PUSH_TOKEN: ${{ steps.post_agent_token.outputs.token }}`; its `if:` unchanged.

- [ ] **Step 1: Write the failing guard** in `tests/run-agent-isolation-tests.sh`:
  - Replace `WANT_MINTS` with a map keyed by `(job, step id)`: `("implement","app_token")` keeps its current scope, `("implement","post_agent_token")` gets the three-key scope, `("implement_gate","app_token")` unchanged. Check every listed mint for scope, `continue-on-error: true` and `VERIFIED_APP_TOKEN_SHA`; also fail when the `implement` job holds a mint whose id is not listed.
  - Add: `post_agent_token` sits after the last `implement` step matching `AGENT`; no step at or before the last agent step mentions `post_agent_token` in `env`, `with` or `run`.
  - Add mutators, each must be caught: `mutate_post_mint_issues` (add `permission-issues: write` to the second mint only), `mutate_post_mint_before_agent` (move the mint above `Run Claude Code` via the YAML re-serialize pattern of `mutate_check_before_toolchain`), `mutate_agent_reads_post_token` (add `GIT_PUSH_TOKEN: ${{ steps.post_agent_token.outputs.token }}` to `Run Claude Code`'s env), `mutate_post_mint_fatal` (drop only the second mint's `continue-on-error`).
  - In `tests/run-script-tests.sh` next to the #478 `verify_pr_block` check: the `verify_pr` block contains `GIT_PUSH_TOKEN: ${{ steps.post_agent_token.outputs.token }}` and the three-way `GH_TOKEN`; the `push_commits` block exists, sits before `id: verify_pr`, and its `if:` does not contain `result-file`.
- [ ] **Step 2: Run** `bash tests/run-agent-isolation-tests.sh` and `bash tests/run-script-tests.sh` — expected: the positive checks fail (steps missing), mutators may pass vacuously.
- [ ] **Step 3: Edit** `.github/workflows/agent-implement.yml` per the interface; the mint's comment states why it exists (#1026: the first token may be past its one-hour life) and that no agent step may read it (#592 F8).
- [ ] **Step 4: Run** `bash tests/run-agent-isolation-tests.sh`, `bash tests/run-script-tests.sh`, `actionlint .github/workflows/agent-implement.yml` — expected: all pass, every mutator caught.
- [ ] **Step 5: Commit** `fix(pipeline): mint a fresh App token for the post-agent push and PR steps (#1026)`.

### Task 5: Prompt, changelog

**Files:** `scripts/build-agent-prompt.sh`, `tests/run-build-agent-prompt-tests.sh`, `CHANGELOG.md`

- Modify: `scripts/build-agent-prompt.sh`
- Modify: `CHANGELOG.md`
- Test: `tests/run-build-agent-prompt-tests.sh`

**Interfaces:**

- Consumes: nothing new. The `PIPELINE-TOKEN-EXPIRED` literal stays byte-identical.

- [ ] **Step 1: Update the tests** in `tests/run-build-agent-prompt-tests.sh` (the #974 block around line 150, named by this task): replace the `Commits you already pushed are kept` assertion with `assert_contains "$p" "keep working and commit each finished task locally"` and `assert_contains "$p" "the pipeline pushes your commits"`; add `assert_not_contains "$p" "discarded with the runner"`; keep `do NOT look for other credentials`, `authentication error`, `name the failed command` and the marker-pinning assertions.
- [ ] **Step 2: Run** `bash tests/run-build-agent-prompt-tests.sh` — expected: the new assertions fail.
- [ ] **Step 3: Edit** the GitHub branch of `build-agent-prompt.sh` (the `printf` block after the #974 comment): on an auth error do not look for other credentials; keep working and commit each finished task locally; make no further `git push` or `gh` calls; the pipeline pushes your commits and opens or updates the draft PR after you finish. Only if the task cannot be finished without `gh` or a push, end with the closing message whose first line is the marker, then name the failed command and its error. Update the code comment above it (no longer "this does not keep the token alive").
- [ ] **Step 4: Add** a `### Fixed` entry under `## [Unreleased]` in `CHANGELOG.md`: "**pipeline:** an agent run longer than the one-hour App token no longer loses work: after the agent, the pipeline mints a fresh token, pushes the agent's unpushed commits and opens or updates the draft PR with it (#1026)."
- [ ] **Step 5: Run** `bash tests/run-build-agent-prompt-tests.sh` — expected: PASS.
- [ ] **Step 6: Commit** `fix(pipeline): tell the agent to keep committing after a token expiry (#1026)`.

### Task 6: Full verification

**Files:** none (verification only)

- [ ] **Step 1: Run** `bash tests/run-all.sh` — expected: every suite passes.
- [ ] **Step 2: Run** `just lint` (actionlint + shellcheck) — expected: clean.
- [ ] **Step 3: Check** `git diff origin/main --stat` lists only the files named in Tasks 1–5.
