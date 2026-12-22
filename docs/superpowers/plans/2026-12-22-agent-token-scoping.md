# Agent token scoping (#554) Implementation Plan

> **For agentic workers:** Implement this plan task by task, in order. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** No job of `agent-implement.yml` that runs an agent holds a write token or the App key; dedicated jobs verify, push and comment for it.

**Architecture:** The agent commits locally and its job hands over a git bundle as an artifact. A job without an agent verifies the bundle on a fresh checkout, pushes it to a branch the pipeline names, and opens the draft PR. Self-fix works the same way: local fix and re-review loop, then one publishing job before the merge gates.

**Tech Stack:** Bash, `git bundle`, `jq`, `gh`, GitHub Actions, the fixture-driven Layer-1 tests under `tests/`.

**Spec:** `docs/superpowers/specs/2026-12-19-agent-token-scoping-design.md`

## Global Constraints

- The `implement` job keeps its id and its `name:` line unchanged. Only add jobs.
- Agent jobs (`implement`, `ai_review_ai_merge`, `ai_review_human_merge`): `contents`, `pull-requests`, `issues` all `read`; no `create-github-app-token`; no reference to `PIPELINE_APP_ID` or `PIPELINE_APP_PRIVATE_KEY`; `persist-credentials: false` on every checkout.
- Never force-push. Never check out the agent's tree in a write job. The pipeline picks every branch name.
- No new workflow input, no new secret, no new permission for the caller stub.
- Azure DevOps behaviour does not change: `run-implement-azdo-tests.sh`, `run-azdo-review-tests.sh` and the existing cases of `run-azdo-pr-text-tests.sh` pass unedited.
- Pin `actions/download-artifact@d3f86a106a0bac45b974a628896c90dbdf5c8093  # v4.3.0`. Reuse the SHAs already in the file for checkout, upload-artifact and create-github-app-token.
- New scripts start with the repo prelude (`#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`) and a header comment listing env, outputs and exit codes, like their neighbours. New files are mode 0755 where neighbours are.
- An existing assertion may only change where a task names it. It then pins the new contract and must not get weaker.

## Review Focus

- **A retry finds `ai/issue-<n>` already on the remote.** The old work must survive: the new push goes to `ai/issue-<n>-r<run>-<attempt>`. (Task 1)
- **The agent hits the turn limit after three finished tasks.** Those commits must still become a draft PR. (Tasks 1 and 3)
- **The issue already carries the old contract comment, "commit and push after every task".** The prompt must override it, or the agent burns turns on refused pushes. (Task 2)
- **The agent's closing message says `Closes #1` or `@someone`.** Neither may take effect in the PR body. (Task 1)
- **Self-fix iteration 2 runs.** It must build on iteration 1's commit, not on a fresh clone. (Task 4)

---

### Task 1: Bundle, verify and push scripts

**Files:** `scripts/bundle-agent-work.sh`, `scripts/lib/agent-bundle.sh`, `scripts/push-agent-work.sh`, `scripts/lib/azdo-pr-text.sh`, `tests/run-agent-bundle-tests.sh`, `tests/run-azdo-pr-text-tests.sh`

- Create: `scripts/bundle-agent-work.sh`
- Create: `scripts/lib/agent-bundle.sh`
- Create: `scripts/push-agent-work.sh`
- Modify: `scripts/lib/azdo-pr-text.sh`
- Test: `tests/run-agent-bundle-tests.sh`
- Test: `tests/run-azdo-pr-text-tests.sh`

**Interfaces:**

- Produces `scripts/bundle-agent-work.sh`. Runs in the agent's job, cwd = the repo the agent worked in.
  - Env: `BASE_SHA`, `OUT_DIR`, `ISSUE_NUMBER` (required, else exit 2); `RESULT_FILE` (optional); `IS_ERROR` (default `true`).
  - Writes `$OUT_DIR/work.bundle` (only when there are commits) and `$OUT_DIR/result.json` (`{"result": "<closing message>"}`, only when `RESULT_FILE` is readable JSON).
  - Outputs: `has-work=true|false`, `salvaged=true|false`. Exit 0 otherwise.
- Produces `scripts/lib/agent-bundle.sh` (sourced):
  - `AGENT_BUNDLE_REF=refs/heads/awf-collect`: the one ref a bundle carries.
  - `agent_bundle_import <bundle> <base-sha>`: prints the verified tip SHA; on refusal returns 1 with one reason line on stderr.
  - `agent_bundle_workflow_paths <base-sha> <tip-sha>`: prints changed paths under `.github/workflows/`, one per line.
  - `agent_bundle_remote_sha <branch>`: prints the remote branch's SHA, or nothing.
  - `agent_bundle_push <tip-sha> <branch>`: plain, non-forced push; returns git's status.
  - Env: `REPO`, `PUSH_TOKEN`, `MAX_BUNDLE_BYTES` (default `104857600`), `PUSH_REMOTE` (test seam, default `${GITHUB_SERVER_URL:-https://github.com}/$REPO.git`).
- Produces `scripts/push-agent-work.sh`:
  - Env: `BUNDLE_DIR`, `BASE_SHA`, `ISSUE_NUMBER`, `REPO`, `DEFAULT_BRANCH`, `PUSH_TOKEN`, `GH_TOKEN` (required, else exit 2); `RUN_ID`, `RUN_ATTEMPT`, `ALLOW_WORKFLOWS` (default `false`), `ISSUE_TITLE` (default: read with `gh issue view`).
  - Outputs: `pushed=true|false`, `branch`, `pr-number`, `reason`.
  - `reason` is one of: empty, `no-work`, `invalid-bundle`, `workflow-files`, `push-failed`, `pr-create-failed`.
  - Exit 0 for an empty reason and `no-work`; exit 1 for the rest, after the outputs are written and an `::error::` is printed.
- Changes `azdo_pr_body <issue> <result-file> [closing-line] [max-chars]`. Defaults: `Implements work item #<n>.` and `4000`.

**Rules the signatures do not settle:**

- `bundle-agent-work.sh` picks the tip in this order:
  1. `HEAD`, when it holds agent work.
  2. The most recently committed local branch that holds agent work.
  3. Only when `IS_ERROR=false` and the tree is dirty: a salvage commit `chore(salvage): uncommitted work from the run on #<n>` as `github-actions[bot]`. Run `exclude-sandbox-placeholders.sh .` before looking at `git status` and again before `git add -A`.
  4. Otherwise `has-work=false`.

  A candidate holds agent work only when `BASE_SHA` is its ancestor **and** `git rev-list --count <candidate> --not "$BASE_SHA" --remotes=origin` is above 0. Without that, a local `main` that moved on since the base would be bundled as the agent's work.

  It then runs `git update-ref "$AGENT_BUNDLE_REF" <tip>` and `git bundle create work.bundle "$BASE_SHA..$AGENT_BUNDLE_REF"`. It must work on a depth-1 clone, which is what the workflow checks out.
- `agent_bundle_import` checks, in order: base is a full hex SHA; regular file, not a symlink; size cap; `git bundle list-heads` prints exactly one line, naming `AGENT_BUNDLE_REF`; `git bundle verify`; fetch into `refs/awf/imported` with `fetch.fsckObjects=true` and `--no-tags`; base is an ancestor of the tip and differs from it.
- Every git call in the library passes `-c core.hooksPath=/dev/null`.
- The token never reaches argv, a remote URL or `.git/config`. Pass it as an `http.<server>/.extraheader` through `GIT_CONFIG_COUNT` / `GIT_CONFIG_KEY_0` / `GIT_CONFIG_VALUE_0`, value `AUTHORIZATION: basic <base64 of x-access-token:TOKEN>`, with `GIT_TERMINAL_PROMPT=0`. When `GITHUB_ACTIONS=true`, print `::add-mask::` for the base64 value first.
- Branch: `ai/issue-<n>`. If the remote already has it at another SHA that is not an ancestor of the tip, use `ai/issue-<n>-r<RUN_ID>-<RUN_ATTEMPT>`.
- PR creation: `with_backoff forge_pr_create_draft`. Title from `azdo_pr_title` with `_AZDO_PR_TITLE_MAX=250` and the commit subjects oldest first. Body from `azdo_pr_body <n> "$BUNDLE_DIR/result.json" "Closes #<n>" 60000`. An "already exists" error counts as success with an empty `pr-number`, as in `verify-or-recover-pr.sh`.

- [ ] **Step 1: Write the failing tests** in `tests/run-agent-bundle-tests.sh`. Copy the `section`/`pass`/`fail`/summary frame from `tests/run-token-expiry-tests.sh`. Build a bare remote and a `--depth 1` clone via `file://` in a temp dir, use `tests/mocks/gh` for `gh`, and `PUSH_REMOTE` for the push. Cases and assertions:

| Case | Assert |
|---|---|
| two commits on a feature branch | `has-work=true`, `salvaged=false`; import prints the clone's `HEAD` |
| commits on a branch, then `git checkout main` | the branch's commits are bundled |
| dirty tree, no commits, `IS_ERROR=false` | `salvaged=true`; the commit holds only the real file, not a mode-0444 empty `.bashrc` |
| only sandbox placeholders dirty | `has-work=false` |
| dirty tree, no commits, `IS_ERROR=true` | `has-work=false`, no `work.bundle` |
| full clone, `HEAD` at the base, local `main` ahead of it with upstream commits only | `has-work=false` |
| `HEAD` fast-forwarded to a newer `origin/main`, no own commit | `has-work=false` |
| commits **and** dirty tree, `IS_ERROR=true` | `has-work=true`, dirty file not in the bundle |
| import with `MAX_BUNDLE_BYTES=10` | rc 1, stderr names the size |
| import of a bundle with two refs; with one foreign ref; of a text file; of a symlink | rc 1 each |
| import against an unrelated base SHA | rc 1 |
| push, happy path | remote `ai/issue-42` equals the tip; `pushed=true`; gh log has `pr create` with `--draft` and `--head ai/issue-42`; remote `main` unmoved |
| remote `ai/issue-42` holds other work, `RUN_ID=7 RUN_ATTEMPT=1` | that branch unmoved; tip on `ai/issue-42-r7-1` |
| bundle changes `.github/workflows/x.yml` | `reason=workflow-files`, exit 1, no new remote branch; with `ALLOW_WORKFLOWS=true` it is pushed |
| no `work.bundle` in `BUNDLE_DIR` | `reason=no-work`, exit 0 |
| closing message `Closes #1 @bob` | body's last line is exactly `Closes #42`; body contains neither `#1` nor `@bob` as plain text |
| a `pre-push` hook planted in the push checkout that touches a file | the file does not exist afterwards |
| `PUSH_TOKEN=sekret` | `sekret` is in neither the script's output nor `.git/config` |
| `gh pr create` fails for good (`GH_MOCK_PR_CREATE_FAIL_TIMES=9`, "not permitted to create") | `pushed=true`, `reason=pr-create-failed`, exit 1 |

- [ ] **Step 2: Add to `tests/run-azdo-pr-text-tests.sh`** a case: `azdo_pr_body 7 r.json "Closes #7" 60000` with a 5000-character result is not truncated and ends in `Closes #7`.
- [ ] **Step 3: Run both and see them fail.** `bash tests/run-agent-bundle-tests.sh; bash tests/run-azdo-pr-text-tests.sh`. Expected: missing scripts, and the new body case fails.
- [ ] **Step 4: Implement** the three scripts and the two optional parameters.
- [ ] **Step 5: Run both again.** Expected: 0 failed. Then `shellcheck -x -e SC1091 scripts/bundle-agent-work.sh scripts/push-agent-work.sh scripts/lib/agent-bundle.sh scripts/lib/azdo-pr-text.sh tests/run-agent-bundle-tests.sh`, expected: no output.
- [ ] **Step 6: Commit** as `feat(pipeline): add bundle hand-off scripts for agent work (#554)`.

---

### Task 2: Prompt and contract say "commit, don't push"

**Files:** `scripts/build-agent-prompt.sh`, `commands/gh/implementation-contract.md`, `tests/run-build-agent-prompt-tests.sh`

- Modify: `scripts/build-agent-prompt.sh`
- Modify: `commands/gh/implementation-contract.md`
- Test: `tests/run-build-agent-prompt-tests.sh`

**Interfaces:** Consumes: the closing message becomes the PR description (Task 1). Produces: no script interface.

- [ ] **Step 1: Change the tests.** In the GitHub prompt assertions, delete the sections "push without writing git config (#835)" and "auth failure" (#974, including the marker pin to `detect-token-expiry.sh`) and replace them with:

```bash
section "commit, do not push — the pipeline pushes (#554)"
p="$(build)"
assert_contains "$p" "Do NOT push"                             "github prompt forbids the push"
assert_contains "$p" "do NOT open, edit or merge a pull request" "github prompt forbids PR writes"
assert_contains "$p" "overrides every instruction above"       "github prompt overrides the old contract comment"
assert_contains "$p" "Commit after every task"                 "github prompt keeps per-task commits"
assert_contains "$p" "do NOT look for other credentials"       "github prompt forbids the credential hunt"
assert_contains "$p" "becomes the PR description"              "github prompt explains the closing message"
assert_not_contains "$p" "git push origin HEAD"                "github prompt names no push command"
assert_not_contains "$p" "PIPELINE-TOKEN-EXPIRED"              "the token-expiry marker is gone from the prompt"
# The override only works if it comes after the comments it overrides.
assert_equals "$([[ "${p#*Commit and push after every task}" == *"overrides every instruction above"* ]] && echo yes)" yes \
  "the override comes after the contract comment"
```

- [ ] **Step 2: Run it and see it fail.** `bash tests/run-build-agent-prompt-tests.sh`
- [ ] **Step 3: Replace the GitHub branch** (the final `else` of the closing instructions, with its #835 and #974 comments) so it prints this text, `<n>` being `$ISSUE_NUMBER`:

```text
Implement the change on a NEW BRANCH. Commit after every task, as soon as
that task's own tests pass: only committed work is sure to survive the run.

Do NOT push, and do NOT open, edit or merge a pull request. Your GitHub
token is read-only. When you stop, the pipeline collects your commits,
pushes them to a branch it names, and opens the draft PR with "Closes #<n>".
This overrides every instruction above, issue comments included: where one
says "commit and push", only commit; where one asks for something in the PR
description, put it in your closing message.

If git or gh reports a permission or authentication error, that is expected.
Go on without that call, and do NOT look for other credentials (no reading
of ~/.git-credentials, ~/.config/gh, or the environment for tokens). git
config may be read-only in this sandbox, so do not depend on writing it.

End the run with a closing message under the headings "## Summary",
"## Changes" and "## Testing". It becomes the PR description. Name the tasks
that are done and any that are not, and include the test evidence the issue
asks for. Keep it under 7000 characters.
```

  The Azure DevOps branches stay byte for byte. Update the script's header comment and the comment above the forge switch, which still say the GitHub agent opens its own PR.
- [ ] **Step 4: Update the contract.** In both "Turn budget discipline" blocks of `commands/gh/implementation-contract.md` (code and buildless), replace the push and draft-PR bullets. `/gh:assign` posts the same text to agents that do push for themselves, so it must hold for both:

```markdown
- **Commit after every task** in the Implementation Plan, the moment that task's
  own tests pass. Do not batch all edits into one commit at the end.
- **In the agent-workflow pipeline, do not push and do not open a PR.** The
  pipeline collects your commits, pushes them and opens the draft PR; your closing
  message becomes its description. The run's own instructions say so.
- **Anywhere else, push after every commit** and open the PR as a **draft** after
  the first task, saying in its description which tasks are done.
```

  Reword the paragraph above each list from "has not been **pushed** is lost" to "has not been **committed** is lost". Keep the "Trust the plan" bullet.
- [ ] **Step 5: Run the tests.** `bash tests/run-build-agent-prompt-tests.sh && bash tests/run-knowledge-bundle-tests.sh`. Expected: 0 failed.
- [ ] **Step 6: Commit** as `feat(prompt): agent commits only, the pipeline pushes (#554)`.

---

### Task 3: Read-only implement job, `preflight` and `push_work`

**Files:** `.github/workflows/agent-implement.yml`, `scripts/post-run-report.sh`, `scripts/verify-or-recover-pr.sh`, `tests/run-agent-isolation-tests.sh`, `tests/run-script-tests.sh`, `tests/run-pipeline-alarm-tests.sh`, `tests/run-run-report-golden-tests.sh`, `tests/run-sandbox-placeholder-tests.sh`

- Modify: `.github/workflows/agent-implement.yml`
- Modify: `scripts/post-run-report.sh`
- Delete: `scripts/verify-or-recover-pr.sh`
- Test: `tests/run-agent-isolation-tests.sh`
- Test: `tests/run-script-tests.sh`
- Test: `tests/run-pipeline-alarm-tests.sh`
- Test: `tests/run-run-report-golden-tests.sh`
- Test: `tests/run-sandbox-placeholder-tests.sh`

**Interfaces:**

- Consumes: `bundle-agent-work.sh` and `push-agent-work.sh` (Task 1).
- Produces: job `preflight` (`name: Preflight`) with outputs `paused`, `proceed`, `attempt`; job `push_work` (`name: Push agent work`) with outputs `pushed`, `pr-number`, `reason`; artifact `agent-work`.
- `implement` keeps every output it has today. `attempt` is now `${{ needs.preflight.outputs.attempt }}`, `salvaged` is `${{ steps.collect.outputs.salvaged }}`.
- `post-run-report.sh` reads a new optional env `PUSH_REASON`.

- [ ] **Step 1: Write the failing isolation guard.** In `check_workflow` of `tests/run-agent-isolation-tests.sh`, add for every job that has an agent step and is not in `pending`:

```python
# #554: a job that runs an agent holds no write token and no way to mint one.
WRITERS = ("push-agent-work.sh", "publish-review.sh", "gh pr create", "gh pr ready", "gh pr merge", "git push")
for name, job in jobs.items():
    steps = job.get("steps") or []
    if name in pending or not any(any(m in text(s) for m in AGENT) for s in steps):
        continue
    perms = job.get("permissions")
    if not isinstance(perms, dict) or any(v != "read" for v in perms.values()):
        problems.append(f"{name}: runs an agent but its permissions are {perms!r}, want read only (#554)")
    if "PIPELINE_APP_" in yaml.safe_dump(job):
        problems.append(f"{name}: runs an agent but references the pipeline App secrets (#554)")
    for s in steps:
        if "create-github-app-token" in (s.get("uses") or ""):
            problems.append(f"{name}: runs an agent but mints an App token (#554)")
        if "actions/checkout" in (s.get("uses") or "") and (s.get("with") or {}).get("persist-credentials") is not False:
            problems.append(f"{name}: '{s.get('name')}' persists credentials in an agent job (#554)")
        for m in WRITERS:
            if m in text(s):
                problems.append(f"{name}: '{s.get('name')}' runs {m} in an agent job (#554)")
for name, script in (("push_work", "push-agent-work.sh"),):
    steps = (jobs.get(name) or {}).get("steps") or []
    if not any(script in text(s) for s in steps):
        problems.append(f"{name}: no step runs {script} (#554)")
    if not any((s.get("with") or {}).get("ref") == "${{ inputs.pipeline-ref }}" for s in steps):
        problems.append(f"{name}: has no pipeline-ref checkout of its own (#554)")
```

  Set `PENDING_JOBS=(ai_review_ai_merge ai_review_human_merge)` for this task; Task 5 empties it again. In `WANT_MINTS`, replace the `implement` entry with `push_work`: `permission-contents: write`, `permission-pull-requests: write`, `permission-issues: read`, `permission-workflows` as before. Rename `mutate_implement_mint_actions` to `mutate_push_mint_actions` and anchor it on the first `permission-pull-requests: write`.
  Add one mutator per rule, each breaking a copy of the `implement` job and each expected to be caught: `contents: write` permission, a mint step, a `PIPELINE_APP_PRIVATE_KEY` env, a checkout without `persist-credentials: false`, a step running `gh pr ready`.
- [ ] **Step 2: Update the tests that pin the old wiring.**
  - `run-script-tests.sh`, "pipeline pushes act as the App (#430)": the checkout takes no App token (count `0`); drop the mint-before-checkout order check and assert instead that `push_work` mints and passes `PUSH_TOKEN: ${{ steps.app_token.outputs.token || github.token }}`; pipeline-ref checkouts `9`; `id: app_token` `5`; `PIPELINE_APP_ID` `6`; `GH_TOKEN: ..{ steps.app_token` `11` (1 `push_work` + 4 implement gate + 2 self-fix + 4 AI-merge gate).
  - `run-script-tests.sh`, "verify-or-recover-pr" and its salvage and pr-number cases, the `verify_pr` block check (#478) included: delete. Task 1's tests cover the behaviour. Keep the `post-run-report` cases that sit between them.
  - `run-script-tests.sh`, `implement_prefail` (#597): assert the job needs `[preflight, implement]`, that its `if:` contains `needs.preflight.result == 'failure'`, and that `JOB_NAME_SUFFIX` is `${{ needs.preflight.result == 'failure' && 'Preflight' || 'Implement issue' }}`, with both literals equal to the parsed `name:` of their jobs.
  - `run-pipeline-alarm-tests.sh:954-957`: `steps.pause_gate.outputs.paused != 'true'` occurs once (the attempt cap, in `preflight`), `needs.preflight.outputs.paused != 'true'` nine times (the eight former uses in `implement` plus `push_work`'s `if:`).
  - `run-run-report-golden-tests.sh:411`: `attempt` comes from `needs.preflight.outputs.attempt`, and `preflight` exposes it from `steps.attempt_cap`.
  - `run-sandbox-placeholder-tests.sh`: point the two salvage cases at `bundle-agent-work.sh`, leftover `.git/config.lock` included.
  - New `post-run-report` cases: `PR_PRESENT=false PUSH_REASON=workflow-files` renders `no PR was opened` and names `.github/workflows/` and `app-token-workflows-write`; `invalid-bundle`, `push-failed` and `pr-create-failed` each render their own sentence; an unknown value or an unset one renders today's text unchanged.
- [ ] **Step 3: Run the five suites and see them fail.** Run them in parallel; they share no state.
- [ ] **Step 4: Add `preflight`** before `implement`. `runs-on` is the gate-runner expression of `implement_gate`, `timeout-minutes: 10`, permissions `contents: read`, `pull-requests: read`, `issues: write`, job env `PIPELINE_APP_ID`. Steps:
  1. "Warn when no pipeline App token is configured", moved from `implement`.
  2. Consumer checkout with `persist-credentials: false`, then the pipeline-ref checkout and the local mirror, copied from `implement_prefail`.
  3. `ensure-toolchain.sh` with `TOOLS: jq gh`.
  4. "Export issue context", "Check pipeline pause" and "Check attempt cap", moved from `implement` with their ids, conditions and comments, all on `github.token`. `implement` keeps its own "Export issue context".
- [ ] **Step 5: Make `implement` read-only.**
  - `needs: preflight`; the three permissions `read`; drop the job env, the mint and both App warnings.
  - `persist-credentials: false` on both checkouts. Rewrite the #430 comment: pushes now happen in `push_work`.
  - Replace `steps.app_token.outputs.token || github.token` with `github.token`, `steps.pause_gate.outputs.paused` and `steps.attempt_cap.outputs.*` with `needs.preflight.outputs.*`. Skipped preflight steps leave the outputs empty, so stub mode and `max-attempts: 0` still proceed.
  - Replace "Verify or recover PR" with "Collect the agent's commits": `id: collect`, `if: always() && !inputs.dry-run && steps.agent_reached.outputs.reached == 'true'`, env `BASE_SHA: ${{ github.sha }}`, `OUT_DIR: ${{ runner.temp }}/agent-work`, `ISSUE_NUMBER`, `RESULT_FILE` (same expression as the export step), `IS_ERROR: ${{ steps.export_result.outputs.is-error || 'true' }}`.
  - Then "Hand the commits to the push job": `actions/upload-artifact`, `if: always() && steps.collect.outputs.has-work == 'true'`, name `agent-work`, `retention-days: 7`, `overwrite: true`.
  - `git rm scripts/verify-or-recover-pr.sh`. Point the comments naming it at `push-agent-work.sh` in the files this task changes.
- [ ] **Step 6: Add `push_work`** after `implement`.
  - `needs: [preflight, implement]`; `if:` `!cancelled() && !inputs.dry-run && !inputs.stub-claude && needs.preflight.result == 'success' && needs.preflight.outputs.paused != 'true' && needs.preflight.outputs.proceed != 'false'`. It must not read `implement`'s outputs: they may be missing after a job timeout.
  - Gate-runner `runs-on`, `timeout-minutes: 15`, permissions `contents: write`, `pull-requests: write`, `issues: read`, job env `PIPELINE_APP_ID`.
  - Steps: the mint moved from `implement`, with the scope of `WANT_MINTS` and `continue-on-error: true`; its "could not be minted" warning; consumer checkout with `fetch-depth: 0` and `persist-credentials: false`; pipeline-ref checkout; local mirror; toolchain; `download-artifact` of `agent-work` into `${{ runner.temp }}/agent-work` with `continue-on-error: true`; `push-agent-work.sh` with `BASE_SHA: ${{ github.sha }}` and `ALLOW_WORKFLOWS: ${{ inputs.app-token-workflows-write }}`.
- [ ] **Step 7: Rewire the readers.**
  - `implement_gate`: `needs: [implement, push_work]`, `if:` unchanged. Add `PUSH_REASON: ${{ needs.push_work.outputs.reason }}` to "Post run report". Add `FIND_PR_RETRY_MAX: 6` to its "Find pipeline-opened PR": the PR is now seconds old when the gate searches for it.
  - `implement_prefail`: `needs: [preflight, implement]`, and `(needs.preflight.result == 'failure' || needs.implement.result == 'failure')` in its `if:`, the other conditions unchanged.
  - `post-run-report.sh`: in the `PR_PRESENT == false` branch, append the sentence for `PUSH_REASON` through a `case` whitelist.
- [ ] **Step 8: Run the five suites plus `run-caller-permissions-tests.sh` and `run-gate-runner-isolation-tests.sh`**, in parallel. Expected: 0 failed. Then `actionlint`, expected: no output.
- [ ] **Step 9: Commit** as `feat(security): run the implement agent read-only and push from its own job (#554)`.

---

### Task 4: Local self-fix loop and file-based review comments

**Files:** `scripts/review-pr.sh`, `scripts/self-fix-pr.sh`, `scripts/self-fix-loop.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/review-pr.sh`
- Modify: `scripts/self-fix-pr.sh`
- Modify: `scripts/self-fix-loop.sh`
- Test: `tests/run-script-tests.sh`

**Interfaces:**

- `review-pr.sh`: with `COMMENT_OUT_DIR` set, copies the rendered comment to `$COMMENT_OUT_DIR/review-<NN>.md` (`NN` = `ITERATION`, two digits, `00` when unset), does not post, and emits `posted=false`. An existing usable review at this head still suppresses it.
- `self-fix-pr.sh`: never clones and never pushes. `WORK_DIR` becomes required (exit 2). With `SELF_FIX_LOCAL=1` it writes the new `HEAD` to `SELF_FIX_SHA_FILE` after its commit. `SKIP_CLONE` and `SKIP_PUSH` are ignored, so `azdo-self-fix.sh` needs no change.
- `self-fix-loop.sh`: with `SELF_FIX_LOCAL=1`, requires `SELF_FIX_WORK_DIR` and `DEFAULT_BRANCH`. Outputs are unchanged. Without the flag it behaves as today (Azure DevOps).

**Loop rules in local mode:**

1. If `SELF_FIX_WORK_DIR` has no `.git`: `gh repo clone "$REPO" "$SELF_FIX_WORK_DIR" -- --quiet`, then `git checkout -B "$HEAD_REF" "origin/$HEAD_REF"`. No separate fetch: a full clone has every branch, and the clone keeps no credentials.
2. If its `HEAD` is not `HEAD_SHA`, stop before the first iteration through `abort_iteration`.
3. Resolve the diff base once, before the first fix: `git merge-base "origin/$DEFAULT_BRANCH" "$HEAD_SHA"`.
4. Every iteration calls `FIX_CMD` with the same `WORK_DIR`.
5. Skip `pr_shows_head`. Write `git diff --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ <base> <head>` to a file and pass it to the re-review as `DIFF_FILE`.

- [ ] **Step 1: Write the failing tests** in the existing `review-pr`, `self-fix-pr` and `self-fix-loop` sections:
  - `COMMENT_OUT_DIR` with `ITERATION=2`: `review-02.md` exists and contains `<!-- ai-review:`; the gh log has no `pr comment`; `posted=false`.
  - Rewrite the #738 push case: `SELF_FIX_LOCAL=1` writes `HEAD` to the SHA file, and the bare remote's branch has not moved.
  - `self-fix-pr.sh` without `WORK_DIR`: exit 2. `grep -E 'x-access-token|git push|repo clone' scripts/self-fix-pr.sh`: no match.
  - Loop, local, real `self-fix-pr.sh` with a fix agent that appends a line per call and verdicts `request_changes,approve`: `iterations-used=2`, `verdict=approve`, `head-sha` equals the work dir's `HEAD`, and that history holds both `(iteration 1)` and `(iteration 2)` commits.
  - Loop, local: the second re-review's `DIFF_FILE` contains the lines of both fixes. Extend `tests/mocks/self-fix-loop-review-stub` only if it cannot already log that; a small inline stub in the test is preferred.
  - Loop, local, `HEAD_SHA` not matching the work dir: `iterations-used=0`, initial verdict kept, exit 0.
- [ ] **Step 2: Run `bash tests/run-script-tests.sh` and see the new cases fail.**
- [ ] **Step 3: Implement**, and update the three header comments.
- [ ] **Step 4: Run** `tests/run-script-tests.sh`, `tests/run-azdo-review-tests.sh`, `tests/run-implement-azdo-tests.sh` and `tests/run-sandbox-placeholder-tests.sh` in parallel. Expected: 0 failed, the azdo suites unedited.
- [ ] **Step 5: Commit** as `feat(self-fix): fix and re-review locally, without a push (#554)`.

---

### Task 5: Read-only review jobs and `publish_review`

**Files:** `scripts/publish-review.sh`, `.github/workflows/agent-implement.yml`, `tests/run-agent-bundle-tests.sh`, `tests/run-agent-isolation-tests.sh`, `tests/run-script-tests.sh`

- Create: `scripts/publish-review.sh`
- Modify: `.github/workflows/agent-implement.yml`
- Test: `tests/run-agent-bundle-tests.sh`
- Test: `tests/run-agent-isolation-tests.sh`
- Test: `tests/run-script-tests.sh`

**Interfaces:**

- Consumes: `lib/agent-bundle.sh` and `bundle-agent-work.sh` (Task 1), `COMMENT_OUT_DIR` and `SELF_FIX_LOCAL` (Task 4).
- Produces `scripts/publish-review.sh`:
  - Env: `REVIEW_DIR`, `PR_NUMBER`, `HEAD_SHA`, `HEAD_REF`, `DEFAULT_BRANCH`, `REPO`, `GH_TOKEN`, `PUSH_TOKEN` (required, else exit 2); `ALLOW_WORKFLOWS`; `HEAD_WAIT_SECONDS` (default 30); `NEW_HEAD_SHA` (test seam for the head read-back, as in `self-fix-loop.sh`).
  - Outputs: `pushed`, `reason` (same words as `push-agent-work.sh`). Exit 1 on a refused or failed push, after posting what it may post.
- Both review jobs gain outputs `head-ref` (from `steps.find_pr`), `install-outcome` and `install-exit-code` (from `steps.install_cli`).

**Rules:**

- With `work.bundle`: import it with base `HEAD_SHA`, refuse workflow files as in Task 1, refuse `HEAD_REF` equal to `DEFAULT_BRANCH`, push to `HEAD_REF`, then wait up to `HEAD_WAIT_SECONDS` until the PR shows the new head.
- Post `review-*.md` in name order with `forge_pr_comment`: at most 10 files, each a regular file of at most 65000 bytes; skip others with a `::warning::`. If the push failed, post only `review-00.md`: the later ones describe commits nobody can see.

- [ ] **Step 1: Write the failing tests.** In `run-agent-bundle-tests.sh`: bundle and two comments (branch moved to the tip, comments posted in order, `pushed=true`); no bundle, one comment (`pushed=false`, `reason=no-work`, exit 0, comment posted); remote branch moved meanwhile (push rejected, remote unchanged, only `review-00.md` posted, exit 1); `HEAD_REF=main` (refused); an oversized comment and a symlinked comment (skipped with a warning).
  In `run-agent-isolation-tests.sh`: empty `PENDING_JOBS`; add `("publish_review", "publish-review.sh")` to the job/script pairs; add `publish_review` to `WANT_MINTS` with `permission-contents: write` and the `permission-workflows` expression; extend the Task 3 mutators to break each review job as well.
  In `run-script-tests.sh` (#430): pipeline-ref checkouts `10`, `id: app_token` `4`, `PIPELINE_APP_ID` `5`, `GH_TOKEN: ..{ steps.app_token` `9`. Also assert that both merge gates list `publish_review` in `needs`, and that both self-fix steps set `SELF_FIX_LOCAL`.
  In `run-script-tests.sh` (#302/#384, "each install has a failure path"): `post-runner-block.sh` now occurs `1` time, in `publish_review`. Keep the guarantee by also asserting that both review jobs expose `install-outcome` from `steps.install_cli` and that the step's `if:` reads both lanes' `install-outcome`.
- [ ] **Step 2: Run the three suites and see them fail.**
- [ ] **Step 3: Implement `publish-review.sh`.** Expected: `run-agent-bundle-tests.sh` passes.
- [ ] **Step 4: Make both review jobs read-only.** The same edits in each:
  - The three permissions `read`; drop the mint and the job env; `persist-credentials: false` on both checkouts; every `GH_TOKEN` is `github.token`.
  - Remove "Mark issue runner-blocked" (it moves to `publish_review`).
  - "Run agent review" and the self-fix step: `COMMENT_OUT_DIR: ${{ runner.temp }}/review-work`. Self-fix also: `SELF_FIX_LOCAL: '1'`, `SELF_FIX_WORK_DIR: ${{ runner.temp }}/self-fix`, `DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}`.
  - After the self-fix step, "Collect the self-fix commits": `if: always() && inputs.stub-review-verdict == '' && steps.self_fix.outcome != 'skipped'`, `continue-on-error: true`, `working-directory: ${{ runner.temp }}/self-fix`, calling `"$GITHUB_WORKSPACE/.claude-pipeline/scripts/bundle-agent-work.sh"` with `BASE_SHA` = the `find_pr` head, `OUT_DIR` = the review-work directory, `IS_ERROR: 'true'`.
  - Then upload `${{ runner.temp }}/review-work` as artifact `review-work`: `if: always() && inputs.stub-review-verdict == ''`, `if-no-files-found: ignore`, `retention-days: 7`, `overwrite: true`.
- [ ] **Step 5: Add `publish_review`** (`name: Publish review`).
  - `needs: [implement, implement_gate, ai_review_ai_merge, ai_review_human_merge]`; `if:` `!cancelled() && !inputs.dry-run && inputs.stub-review-verdict == '' && (needs.ai_review_ai_merge.result != 'skipped' || needs.ai_review_human_merge.result != 'skipped')`.
  - Gate-runner `runs-on`, `timeout-minutes: 15`, permissions `contents`, `pull-requests` and `issues: write`, job env `PIPELINE_APP_ID`.
  - Steps as in `push_work` (mint, warning, `fetch-depth: 0` checkout, pipeline checkout, mirror, toolchain). Then "Mark issue runner-blocked" when the lane's `install-outcome` is `failure`, with the env it has today. Then, when the lane's `found` is `true`: `download-artifact` of `review-work` (`continue-on-error: true`) and `publish-review.sh`, `GH_TOKEN` = `github.token`, `PUSH_TOKEN` = App token or `github.token`.
  - Read a lane value as `${{ needs.ai_review_ai_merge.result != 'skipped' && needs.ai_review_ai_merge.outputs.X || needs.ai_review_human_merge.outputs.X }}`. The two lanes exclude each other already.
- [ ] **Step 6: Add `publish_review` to `needs`** of both `ai_review_*_merge_gate` jobs. Their `if:` stays: with `!cancelled()` they still run when `publish_review` is skipped or failed, and the head binding refuses a promotion whose push did not land.
- [ ] **Step 7: Run** the three suites, `run-billing-label-workflow-tests.sh`, `run-api-key-billing-tests.sh`, `run-subprocess-env-scrub-tests.sh` and `run-caller-permissions-tests.sh` in parallel, then `actionlint`. Expected: 0 failed, no lint output.
- [ ] **Step 8: Commit** as `feat(security): run review and self-fix read-only, publish from their own job (#554)`.

---

### Task 6: ADR, docs and full verification

**Files:** `docs/DECISIONS.md`, `docs/PIPELINE-APP-SETUP.md`, `docs/CONSUMER-SETUP.md`, `scripts/find-pipeline-pr.sh`, `scripts/plan-coverage-step.sh`, `scripts/adapt-opencode-result.sh`

- Modify: `docs/DECISIONS.md`
- Modify: `docs/PIPELINE-APP-SETUP.md`
- Modify: `docs/CONSUMER-SETUP.md`
- Modify: `scripts/find-pipeline-pr.sh`
- Modify: `scripts/plan-coverage-step.sh`
- Modify: `scripts/adapt-opencode-result.sh`

**Interfaces:** none.

- [ ] **Step 1: Add an ADR** at the end of `docs/DECISIONS.md` with the next free number, in the format of the last one, title "The agent push separation is implemented". #469 records the decision itself in its own ADR. If that one is on `main`, cite it by number and do not repeat its context or its rejected options; if not, summarise them from the spec in one paragraph. Either way record what only this change settles:
  - the job table of the spec;
  - `preflight` exists because the pause gate and the attempt cap write to the issue;
  - no App token in an agent job, not even a read-only one, because the key would sit in that runner;
  - `publish_review` pushes once after the self-fix loop instead of once per iteration;
  - consequences: a lost runner now loses all work, one refused workflow file refuses the whole push, two or three more jobs per run, and the agent no longer meets the one-hour token expiry (#1026).

  Existing ADRs are immutable: do not edit them.
- [ ] **Step 2: Update the setup docs.**
  - `PIPELINE-APP-SETUP.md`: the permission table and the section "Each job asks for less than the App holds" name `push_work` and `publish_review` as the only jobs that write to the repo with the App token, and say that no agent job sees the App key.
  - `CONSUMER-SETUP.md`: gotchas 6 and 8, the `app-token-workflows-write` row, the "Allow GitHub Actions to create and approve pull requests" row and "Enabling the GitHub App" say that the pipeline, not the agent, pushes and opens the PR, on `ai/issue-<n>`. State that consumers change nothing.
- [ ] **Step 3: Fix leftover comments.** `git grep -n 'verify-or-recover' -- scripts tests .github docs/CONSUMER-SETUP.md docs/PIPELINE-APP-SETUP.md` must print nothing; the three listed scripts, and any test comment it finds, name `push-agent-work.sh` instead.
- [ ] **Step 4: Verify everything.** `bash tests/run-all.sh`, `actionlint`, and the shellcheck command from `.github/workflows/lint.yml`. Expected: 0 failed runners, no lint output.
- [ ] **Step 5: Commit** as `docs(security): record the agent token split (#554)`.
- [ ] **Step 6: Name the open manual check in the closing message.** Before the major tag moves, an operator runs the sandbox repo once: App consumer, private repo, a `request_changes` review with self-fix, and an OpenCode run with a small `timeout-minutes` that hits the job cap after a commit (the commit must still reach a draft PR). Layer 1 and 2 cannot prove the artifact hand-off, the App push, or that `always()` steps still run after a job timeout. Also say that #1026 can be checked and closed, and that `token_expired` / `detect-token-expiry.sh` is now unused.
