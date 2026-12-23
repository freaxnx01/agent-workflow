# Push and open the PR with a fresh App token after the agent (#1026)

Status: **approved** (owner decision A3 of 2026-12-23 on #1026; headless enrichment).

## Intent

The pipeline App token minted at the start of the `implement` job lives about one
hour. An agent step may run longer (`claude-timeout-minutes` allows 100 min on
some consumers). Past the expiry the agent loses `git push` and `gh`, and so does
every later step of the job that reuses the same token, `Verify or recover PR`
included. Part A (#974, #1016) only makes the agent stop and say so
(`PIPELINE-TOKEN-EXPIRED`); the work committed after expiry is lost with the
runner.

The owner picked a **light variant of option 4**: the agent keeps committing (and
pushing while its token is valid) as today. After the agent step the pipeline
mints a **fresh** App token outside the agent's env and uses it for the
post-agent steps: push any unpushed commits, then open or update the PR
(`Verify or recover PR` and its salvage). The agent gets no new credential.

## Goals

- Commits the agent made after its token expired reach the remote branch.
- `Verify or recover PR` (PR lookup, recovery, salvage push) works after a run
  longer than one hour.
- The agent, after an auth failure, keeps working and committing locally instead
  of stopping, because the pipeline now pushes for it.

## Non-goals

- Options 1/2 (App key readable by the agent) and 3 (a hard cap below 60 min):
  rejected by the owner.
- Full option 4 / #554 (pipeline owns every push, separate push job, bundle
  hand-off, read-only agent token). This change is the interim fix; #554 replaces
  the mint and push steps added here when it lands.
- Changing `IS_ERROR` handling of `verify-or-recover-pr.sh`, the `implement_gate`
  job (it already mints its own token), Azure DevOps, or the review jobs.

## Anti-goals

- The agent step's env, `.git/config` or prompt gains a credential it does not
  hold today.
- A force push, or a push to the default branch.
- Rewriting `.git/config` (the sandbox can leave a `.git/config.lock`
  placeholder, #835).

## What is true today

- Mint: `agent-implement.yml` step `Mint pipeline App token (optional)`
  (`id: app_token`), scoped contents/pull-requests/issues write + workflows by
  opt-in (#592 F8), `continue-on-error: true`.
- `Checkout consumer repo` persists that token as
  `http.<server>/.extraheader` in `.git/config`; every later `git push` /
  `ls-remote` in the job uses it.
- `Verify or recover PR` (`id: verify_pr`) runs `scripts/verify-or-recover-pr.sh`
  with `GH_TOKEN: steps.app_token.outputs.token || github.token`, only when a
  result file exists. It exits early on `IS_ERROR=true` and when a PR already
  exists, so it never pushes commits onto an existing PR's branch; a committed but
  never-pushed branch with a clean tree ends `pr-present=false`.
- `scripts/build-agent-prompt.sh` tells the agent: on a 401 stop, "anything
  committed only in this workspace is discarded with the runner", first line
  `PIPELINE-TOKEN-EXPIRED`. `tests/run-build-agent-prompt-tests.sh:154` pins the
  "Commits you already pushed are kept" wording.
- `tests/run-agent-isolation-tests.sh` checks only the **first** mint per job
  (`next(...)`).

## Approaches

1. **Fresh mint + a dedicated push step + per-process git auth override
   (chosen).** A new mint step after the last agent step, a new
   `scripts/push-agent-commits.sh` step that pushes the current branch, and a lib
   that overrides the persisted `extraheader` through `GIT_CONFIG_COUNT` env for
   the push and for `verify-or-recover-pr.sh`.
2. **Only swap `GH_TOKEN` on `Verify or recover PR`.** Rejected: `git push` and
   `ls-remote` use the persisted header, not `GH_TOKEN`, and the script never
   pushes when a PR exists.
3. **Put the push inside `verify-or-recover-pr.sh`.** Rejected: its early exits
   would have to be reordered, and its tests drive fake `BRANCH` seams while CI
   sets `GITHUB_ACTIONS=true` (writes default on), so a push there is one seam
   away from hitting the real origin.

## Design

### Fresh mint

New step `Mint a fresh App token for the post-agent steps` (`id:
post_agent_token`), placed after every agent step and before the new push step.

- Same action and pinned SHA as the existing mints,
  `continue-on-error: true`.
- Scope: `permission-contents: write`, `permission-pull-requests: write`,
  `permission-workflows` by the same opt-in expression. No `issues` — the
  post-agent steps only push and create a draft PR (`forge_pr_create_draft`
  passes no labels).
- `if: always() && env.PIPELINE_APP_ID != '' && steps.agent_reached.outputs.reached == 'true' && !inputs.dry-run`.
  Not gated on the result file: an agent wall-clock timeout leaves none, and
  long runs are exactly the ones that time out.
- No agent step references `steps.post_agent_token` (asserted).

### Git auth override — `scripts/lib/git-fresh-auth.sh`

`git_fresh_auth_export <token>` exports, appending after any existing
`GIT_CONFIG_COUNT` pairs:

1. `http.<server>/.extraheader` = empty — resets the list (documented in
   `git help config`), so the stale persisted header is not sent alongside.
2. `http.<server>/.extraheader` = `AUTHORIZATION: basic <base64(x-access-token:<token>)>`.
3. `core.hooksPath` = `/dev/null` — a hook left by the agent can neither block
   the push nor see the token.

`<server>` is `${GITHUB_SERVER_URL:-https://github.com}/` (the key checkout
writes). It prints `::add-mask::` for the base64 value. Empty token → returns 0
and exports nothing (degrades to today's behaviour). Nothing is written to
`.git/config` or `$GITHUB_ENV`.

### Push step — `scripts/push-agent-commits.sh`

New step `Push the agent's unpushed commits` (`id: push_commits`), after the
fresh mint, before `Export result for the gate`/`Verify or recover PR`, with the
same `if:` as the mint minus the `PIPELINE_APP_ID` term. Env: `GIT_PUSH_TOKEN:
steps.post_agent_token.outputs.token`, `DEFAULT_BRANCH`.

- Current branch from `git rev-parse --abbrev-ref HEAD`. Skip (`pushed=none`,
  `::warning::` when commits are ahead) on detached `HEAD` or the default branch.
- Skip (`pushed=none`) when the branch has no commits ahead of
  `origin/<default>`.
- Otherwise `git push origin "refs/heads/<b>:refs/heads/<b>"` — never `--force`;
  a no-op when nothing new. Success → `pushed=true`. Rejection (non-fast-forward,
  workflow file without the opt-in, auth) → `::warning::` with git's message,
  `pushed=failed`, exit 0.
- Writes gated by the same rule as salvage: on only in GitHub Actions or with
  `PUSH_APPLY=1`; `PUSH_APPLY=0` → `pushed=dry`.
- Output `pushed=true|failed|dry|none` to stdout and `$GITHUB_OUTPUT`. Exit 2 on
  missing `DEFAULT_BRANCH`.

### `Verify or recover PR`

- `GH_TOKEN: steps.post_agent_token.outputs.token || steps.app_token.outputs.token || github.token`.
- New env `GIT_PUSH_TOKEN: steps.post_agent_token.outputs.token`;
  `verify-or-recover-pr.sh` calls `git_fresh_auth_export "${GIT_PUSH_TOKEN:-}"`
  near the top, so `ls-remote` and the salvage push use the fresh token.
- Its `if:` is unchanged.

### Prompt

Replace the "Stop working … discarded with the runner" text with: on an auth
error do not look for other credentials; keep working, commit each finished task
locally, make no further `git push`/`gh` calls; after the run the pipeline
pushes the commits and opens or updates the draft PR. Only when the task cannot
be finished without `gh`/push, end with the `PIPELINE-TOKEN-EXPIRED` first line
(the marker literal and `detect-token-expiry.sh` stay).

## Testing

- Layer 1, `tests/run-git-fresh-auth-tests.sh`: env composition; append after
  existing pairs; empty token exports nothing; a local Python HTTP listener
  records that `git ls-remote` with a persisted stale header plus the override
  sends **exactly one** `Authorization` header, carrying the fresh token.
- Layer 1, `tests/run-push-agent-commits-tests.sh`, against a local bare repo:
  never-pushed branch → pushed; branch with an existing remote and new local
  commits → pushed; up to date → no-op true; default branch → none; detached →
  none; non-fast-forward → failed, exit 0, remote unchanged; `PUSH_APPLY=0` →
  dry. The test pins `PUSH_APPLY` so it can never reach a real origin.
- `tests/run-agent-isolation-tests.sh`: every mint in `implement` is checked
  (scope per mint id, `continue-on-error`, SHA); the post-agent mint sits after
  the last agent step; no agent step references `post_agent_token`; mutators for
  each.
- `tests/run-script-tests.sh`: workflow-shape assertions for the push step and
  `verify_pr` env; `verify_run` pins `SALVAGE_APPLY=0`.
- `tests/run-build-agent-prompt-tests.sh`: new wording; marker still pinned.

## Consequences

- Residual risk: the fresh token and the App key are used in the agent's own job
  after the agent ran. A process the agent left running as the same user could
  read them via `/proc`, and the scripts run from the agent-writable workspace.
  The token's scope is no wider than the one the agent already held; #554 A3
  rejected same-job writes for this reason and supersedes this change.
- A run that finishes after expiry now counts as a success instead of
  `token_expired`; the marker only fires when the task could not be finished.
- On an agent wall-clock timeout the commits are pushed, but no PR is opened
  (`Verify or recover PR` still needs a result file).
- Commits made on the default branch or a detached HEAD are still not pushed;
  the step warns.
- #554 and #1026 edit the same files; they must not run concurrently.

## Left to the builder

Exact step comments and wording of warnings.
