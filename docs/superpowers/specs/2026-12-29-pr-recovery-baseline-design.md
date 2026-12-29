# PR lookups ignore pull requests that predate a fresh-branch run

<!-- enrich-basis: 51f961a083c04326deda6e296c990d72451005634514bce96608df6e5ed06e41 -->

Issue: #1102. Related: #743, #1100, #362, #535.

## Problem

`prepare-agent-branch.sh` may refuse to continue an issue's open PR and put the agent on a fresh
branch. If the agent pushes that branch but opens no PR, `verify-or-recover-pr.sh` step 2 finds the old
PR, reports it and never reaches recovery. The new work is orphaned.

Reproduced with mocks: an old PR 17 in `PIPELINE_PRS_JSON`, a pushed branch `ai/issue-42-7` that is
ahead. Output: `found=true pr-present=true recovered=false pr-number=17`; `gh pr create` is never called.

`agent-implement.yml` repeats the lookup in five more places: `implement_gate`, both review jobs and
both merge gates. They ignore verify's outputs on purpose (#535). Fixing verify alone would still let the
gate report success on the old PR, and the review jobs review and merge it.

## Goal

After a run on a fresh branch, every lookup returns a PR opened during or after that run, or none. If the
agent pushed a branch without a PR, recovery opens one. If that fails, the run ends as failed.

Non-goals: closing or commenting on the old PR; changing when a PR is continued; `agent-review.yml`
(it names its PR); Azure DevOps.

## Approaches

1. **Number baseline (chosen).** Issues and PRs share one increasing number sequence. Before the agent
   starts, record the newest number. On a fresh branch only a higher-numbered PR can be this run's.
2. Exclude the refused PR's number. Selection then falls through to the next older stale PR, and the
   number is unknown for a fork PR or a failed lookup.
3. Require the PR's head to be the prepared branch. Breaks a valid PR the agent opened from a branch of
   its own.
4. Require the PR's head commit in the checkout. `continue_pr` fetches the old head before refusing it,
   so the old PR would pass.
5. Compare `createdAt` with the run's start. Depends on a self-hosted runner's clock.

## Design

- **`prepare-agent-branch.sh`** emits `pr-baseline`. Continued PR: empty. Fresh branch: the higher of the
  newest issue/PR number in the repo and the refused PR's number. The newest number comes from
  `gh api "repos/$REPO/issues?state=all&sort=created&direction=desc&per_page=1"`, whose list includes PRs.
  If that call fails, the refused PR's number is used; if there is none either, the output is empty and a
  warning says that an older PR may be reported. A failed call never stops the run.
- **`find-pipeline-pr.sh`** reads optional `PR_NUMBER_ABOVE`. Issue mode then selects only PRs with a
  higher number. Empty or unset: unchanged. Not a number: exit 2. PR mode ignores it. When it finds
  nothing but would have found an older PR, it says so in a `::warning` on stderr, so the gate's log
  names the reason.
- **`verify-or-recover-pr.sh`** passes `PR_NUMBER_ABOVE` to the finder and keeps it in the
  `post_agent_scrub_env` allowlist; without that it is dropped under Actions.
- **`agent-implement.yml`** exposes `pr-baseline` as an `implement` output, set before the agent runs and
  so trusted like `max-turns`. Both verify steps and all five `find_pr` steps pass it on. Stub runs skip
  the branch step, so the value is empty there.

## Testing

Layer-1 fixture tests with the mocked `gh`: the baseline's value on each path, the finder's filter, verify's
recovery and its failed create, the scrubbed environment, and the workflow wiring.

## Assumptions

- **A1** [high] All five later lookups in `agent-implement.yml` get the baseline, not only verify.
  Rejected: fixing `verify-or-recover-pr.sh` alone. `.github/workflows/agent-implement.yml:1946-1966` is
  the gate's own lookup and does not read verify's result.
- **A2** [high] The baseline is the repo's newest issue/PR number.
  Rejected: excluding just the refused PR, which `scripts/find-pipeline-pr.sh` would replace with the next
  older stale draft.
- **A3** [med] The baseline applies to every fresh branch, not only after a refusal. This also covers a
  failed lookup and fork PRs, which `scripts/prepare-agent-branch.sh` skips and verify does not.
  Rejected: setting it only when a PR was refused.
- **A4** [med] If the number cannot be read and no refused PR is known, the run continues with today's
  behaviour and a warning. Rejected: stopping the run before the agent over a failed read.
- **A5** [med] The run report keeps its text "failed: run completed but no PR was opened"; the older PR is
  named in the gate's log. Rejected: a new report status, because the report text is read by other tools.

## Consequences

- A re-dispatch that refuses the old PR and produces nothing now ends as `ai:failed`. It used to report
  success on the old PR.
- If the agent pushes to the refused PR's branch anyway, that PR is not reported and the run fails.
- The old PR stays open beside the new one. A human closes it.
- Salvage becomes reachable while an old PR is open. If the remote already has `salvage/issue-<N>` from an
  earlier run, the unforced push is refused and the run fails. The uncommitted work is lost then, as it
  is today.
- One more GitHub API read per run on a fresh branch.
