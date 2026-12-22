# Continue a turn-capped run on its own PR, and report the retry honestly — design

**Issue:** #619 · **Status:** approved (quick mode, headless, 2026-12-22; B1 and B2 decided by the operator on the issue)
**Related:** #694 (plan size labels and split), #567 (agent timeout graded partial),
#393 (contract reaches the prompt), #457 (plan coverage), #351 (consumer stubs cannot service a retry dispatch)

## Intent

bridge#387 had an 11-task plan. Its implement run hit the turn cap (161/160, $25.86)
during task 11, with tasks 1–10 pushed. Nothing continued it: the issue stalled all
weekend and was finished by hand. After this change such a run is graded
`ai:partial`, names what is missing, and is continued **once** on its own PR. When the
continuation cannot be dispatched, the report says so instead of claiming a retry.

## What the evidence shows

- **Splitting is already shipped (#694).** `scripts/lib/plan-size.sh` gives `size:l` from
  8 tasks, and `/enrich` Step 5.6 splits or escalates. bridge#387 would be caught today.
- **The stall was a failed retry dispatch.** bridge run 43435774568 decided `retry`, then
  `gh workflow run` failed with `HTTP 422: Workflow does not have 'workflow_dispatch'
  trigger`. `retry-dispatch.sh` had already emitted `decision=retry`, so the `ai-run`
  marker claimed a retry that never happened.
- **A retry restarts from scratch.** `build-agent-prompt.sh` tells every run to work on a
  new branch and open a new draft PR.
- **`error_max_turns` is graded `ai:failed` even with a pushed PR**, while a timeout with
  a PR is `ai:partial` (#567).
- **An unflagged turn cap counts as a success downstream.** The Claude CLI reports
  `error_max_turns` with `is_error: false`. The gate's `outcome` output reads only
  `is_error`, so it says `success` and the review jobs may start on the unfinished PR.
  With a continuation pushing to the same branch, that becomes a race.

## Goals

1. `decision` in the job output and the run marker states what happened, not what was planned.
2. `error_max_turns` with a pipeline PR is graded `ai:partial` and names the missing tasks.
3. An automatic retry that finds an open pipeline draft PR continues on its head branch.

## Non-goals

- A new splitter or new size thresholds.
- A live checklist in the PR body. The run report's missing-task list is the record (B2).
- Changing consumer stubs, `onboard-consumer.sh` or this repo's `agent.yml`. #351 owns those.
- The Azure DevOps driver, which retries in-job.
- Continuing a PR on a fresh `ai-implement` label dispatch (attempt 1).

## Approaches

- **Chosen: derive the continuation from state.** The implement job looks for the open
  pipeline PR when `inputs.attempt > 1`. It needs no new input and no new record.
- **Rejected: pass the PR through `gh workflow run -f`.** Stubs that declare only
  `issue-number` and `attempt` would refuse the unknown input with a 422, so every retry
  would break in exactly the repos that service one today.
- **Rejected: check the PR branch out before the agent starts.** The agent CLI would then
  load project settings and hooks written by the previous agent run at startup. The agent
  switches branch itself, from a checkout of the default branch.

## Design

### D1: `retry-dispatch.sh` reports the outcome

`decision` and `delay-seconds` are emitted after `gh workflow run` returns. On failure
the script emits `decision=stop`, `delay-seconds=0` and exits 1, as today. `DRY_RUN=1`
still emits the planned decision. A failure whose text says the workflow has no
`workflow_dispatch` trigger, or got unexpected inputs, gets a hint naming what the stub
needs: the trigger, the inputs `issue-number` and `attempt`, a job guard that lets a
dispatch event through, and `fromJSON()` on both inputs.

### D2: grading and gating a turn-capped run

- `post-run-report.sh`: `error_max_turns` with `PR_PRESENT=true` renders
  `:warning: stopped at the turn cap (error_max_turns): …` and `ai:partial`. The text
  depends on plan coverage, as for a timeout. If the decision is `retry` it adds that a
  continuation run was dispatched. Without a PR nothing changes.
- `agent-implement.yml`, gate job:
  - `outcome` is `failed` for every `error_*` subtype, the rule the classifier and the
    report already use. The review jobs therefore never start on a turn-capped PR.
  - A boolean `max-turns-hit` lets the PR lookup and coverage run on that failure.
  - `Plan retry` moves to directly before `Post run report`. The dispatched run shares a
    `cancel-in-progress` group with this one, and a lookup killed halfway would be
    reported as "no PR".

### D3: the continuation

- New `scripts/find-continuation.sh` runs in the implement job before the prompt is built.
  With `ATTEMPT > 1` it reuses `find-pipeline-pr.sh` and `plan-coverage-step.sh` and emits
  `continue-pr`, `continue-branch` and `continue-missing-tasks`. On attempt 1, without a
  PR, on a failed lookup or on a branch name outside `[A-Za-z0-9._/-]`, all three are
  empty and the run starts fresh, as today.
- `build-agent-prompt.sh` (GitHub path only) swaps the "new branch, new draft PR"
  instructions for continuation instructions: fetch and check out the branch, compare the
  PR's commits and diff with the plan, do only the remaining tasks, push to the same
  branch, open no second PR. It states that this overrides an issue comment asking for a
  new PR, because the prompt otherwise says comments govern.
- The missing-task list is a **hint**. Coverage counts a task as landed when one of its
  files is on the PR, so a half-finished task can read as done. `complete` coverage does
  not suppress the continuation.
- The bound is the existing one: `task_failure` retries once (`MAX_RETRIES_TASK=1`).
  `retry-policy.sh` is unchanged.

## Testing

Layer 1 only: the retry script against the `gh` mock, a golden file for the new report,
prompt fixtures with a byte-identity check for the default, fixtures for the lookup
script, and a wiring test that reads the workflow YAML and executes the gate's own `jq`
step on the unflagged turn-cap fixture.

## Assumptions

- **A1** [high] Proposal 1 needs no work here.
  Rejected: a second, turn-budget-based splitter.
  Evidence: `scripts/lib/plan-size.sh:33-36`, `commands/enrich.md` Step 5.6.
- **A2** [med] The 6–7-task band stays as it is: `classify-turns.sh` gives the 160-turn cap
  from 6 tasks, `size:l` starts at 8.
  Rejected: lowering the threshold on one data point, an overrun at 11 tasks.
- **A3** [med] Every automatic retry with an open pipeline PR continues it, not only one
  after `error_max_turns`. That includes `transient`, `rate_limit` and `token_expired`.
  Rejected: carrying the previous class into the new run, which needs a new input or a
  read of the previous report, and that report may not be posted yet. No extra run is
  dispatched by this.
- **A4** [med] An unflagged `error_max_turns` now yields `outcome=failed`, so the job is red
  and no AI review runs on that PR.
  Rejected: blocking the review jobs only while a retry is pending, which would let a PR
  graded `ai:partial` be AI-merged after the second cap.
  Evidence: `agent-implement.yml` "Extract job outputs from result.json"; #567 behaves so.
- **A5** [high] The continuation gets the normal turn budget from `classify-turns.sh`.
  Rejected: a smaller budget from the missing-task count, which is only a hint.

## Operator decisions

- **B1:** option B, grade `ai:partial` and re-dispatch once on the PR's head branch.
- **B2:** option B, no new write path into the PR body.

## Consequences

- **The continuation is inert wherever the consumer stub lacks `workflow_dispatch`.** That
  is every stub `onboard-consumer.sh` generates, and this repo's own `agent.yml`, until
  #351 lands. Those repos get `ai:partial` with `decision: stop`: honest, not automatic.
- A continuation counts toward `max-attempts` (default 2). An issue that already used an
  attempt is parked instead of continued.
- A continued run can cost about as much as the first one.
- bridge's dispatcher sees `ai:partial` with `retry` or `stop` where it saw `ai:failed`
  with `retry`. Both values already exist in the marker (`token_expired` with a PR).
- `find-pipeline-pr.sh` selects drafts only. If the first run marked its PR ready, the
  retry starts from scratch as today.
- On attempt 2 `classify-agent.sh` may escalate to another agent, which then continues
  work it did not write.
