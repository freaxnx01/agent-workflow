# Oversized plans: split, continue after the turn cap, keep the PR checklist current — design

**Issue:** #619 · **Status:** draft, escalated to `needs-human` (quick mode, headless, 2026-12-19)
**Related:** #694 (plan size labels and split), #567 (agent timeout graded partial),
#393 (contract reaches the prompt), #457 (plan coverage)

## Problem, as filed

bridge#387 had an 11-task plan. Its implement run hit the turn cap (161/160, $25.86)
during task 11, with tasks 1–10 pushed. The PR checklist showed only task 1. The
dispatcher skipped the issue as `retry never reported`, so it stalled until it was
finished by hand. The issue proposes three changes:

1. split oversized plans in `/enrich`,
2. treat a `max_turns` failure with a pushed draft PR as a continuation,
3. have the agent keep the PR checklist current.

## What the evidence shows

### Proposal 1 is already shipped (#694)

- `scripts/lib/plan-size.sh` sizes every plan. It gives `size:l` at 8 or more tasks
  or 30 or more files.
- `commands/enrich.md`, Step 5.6, acts on `size:l`:
  - an interactive or `--quick` run proposes a split into chained sub-issues;
  - a `--headless` run escalates to `needs-human` and never dispatches.
- bridge#387, with 11 tasks, would be caught today.

One band is left open. `scripts/classify-turns.sh:130` gives the 160-turn cap from
6 tasks, but `size:l` starts at 8. A 6- or 7-task plan is dispatched at the cap that
bridge#387 overran. Whether to lower `PLAN_SIZE_L_MIN_TASKS` is a tuning question
with one data point. It is recorded below, not decided.

### The stall had a different cause: the retry dispatch failed

Here is the log of bridge run 43435774568, from the "Plan retry" step:

```text
decision=retry
could not create workflow dispatch event: HTTP 422: Workflow does not have
'workflow_dispatch' trigger
```

- bridge's `.github/workflows/agent.yml` triggers only on `issues: labeled`, so
  `scripts/retry-dispatch.sh` cannot re-dispatch it.
- Two defects in this repo turned that failure into a silent stall:
  1. `retry-dispatch.sh:70-73` emits `decision=retry` **before** the
     `gh workflow run` call, at `:96-106`. The run report and the `ai-run` marker
     therefore recorded `"decision":"retry"` for a retry that never happened.
     bridge's dispatch table (row 14) shows that marker as `retry never reported`
     once it is 3 hours old.
  2. `retry-dispatch.sh:101-105` explains a 403 (missing `actions: write`) but not a
     422 (missing `workflow_dispatch`). The 422 surfaces only as a raw API error in
     the step log.
- The missing trigger itself is a bug in bridge's consumer stub and belongs to that
  repo. It is not changed here.

### A successful retry would still have restarted from scratch

`scripts/build-agent-prompt.sh:130-145` tells every run, retries included:
"Implement the change on a new branch and open a DRAFT pull request". Nothing tells
attempt 2 about the PR that attempt 1 pushed. The script's own header (`:16-17`)
records the result: a re-dispatch "opened a second PR and redid finished work". A
retry of bridge#387 would have spent a second budget of about the same size and
redone tasks 1–10.

### `max_turns` with a pushed PR grades as a plain failure

`scripts/post-run-report.sh` grades two similar endings differently:

- `error_agent_timeout` with a PR is graded `ai:partial`, and coverage names the
  missing tasks (`:476-495`, #567).
- `error_max_turns` falls through to the generic `error_*` branch, `ai:failed`
  (`:496-499`). That happens whether or not a PR with pushed tasks exists.

The gate's PR lookup (`.github/workflows/agent-implement.yml:1603`) runs only on
success or timeout. It runs on `max_turns` only because the CLI happens to report
that subtype with `is_error: false` (`scripts/classify-failure.sh:127-132`).

The retry policy treats the two cases differently as well:

- `agent_timeout` never retries, because "its work is on the PR, and a retry would
  repeat the most expensive kind of run from scratch" (`scripts/lib/retry-policy.sh:66-68`).
- `task_failure`, which is the class of `error_max_turns`, retries once, from
  scratch (`:48-52`).

### Proposal 3 is already in the contract; the agent did not follow it

`commands/gh/implementation-contract.md:101-105` already says to describe the tasks
that are done and the tasks that remain in the PR body, "and update that as you go".
Since #393 the contract reaches the prompt (`build-agent-prompt.sh:9-20`). The text
was there and was ignored. More wording will not fix that. A real fix means the
pipeline writes the progress itself, which is a new behaviour.

## Candidate design (pending the blocked decisions)

### D1: make the retry report honest (unblocked)

In `retry-dispatch.sh`, emit `decision` after the dispatch outcome is known. If
`gh workflow run` fails, write `decision=stop` (existing vocabulary) and exit
non-zero as today. Also add a 422 / "does not have 'workflow_dispatch' trigger"
hint that names the missing trigger and points to `docs/CONSUMER-SETUP.md`. A run
whose retry could not be dispatched then reads as a stop, not as a pending retry.

### D2: `max_turns` with a pushed PR (blocked, see ⛔ B1)

- **Option A, label it partial.** Mirror #567:
  - run the gate's PR lookup and coverage on `class == task_failure` too;
  - grade `error_max_turns` with a PR as `ai:partial`, naming the missing tasks;
  - when a PR exists, stop the `task_failure` retry instead of restarting from
    scratch. To do that, move "Plan retry" after "Find pipeline-opened PR" and pass
    `PR_PRESENT`.

  This is cheap and needs no new agent behaviour. It changes the marker that
  bridge's dispatcher reads for this case, from `ai:failed` / `retry` to
  `ai:partial` / `stop`.
- **Option B, continuation re-dispatch.** As option A, but when a PR exists, retry
  once as a continuation. `build-agent-prompt.sh` would tell attempt 2 to check out
  the PR's head branch, read the PR's diff against the plan, do the remaining
  tasks, and push to the same PR without opening a new one. It is bounded by the
  existing `MAX_RETRIES_TASK=1`. This works only where the consumer stub accepts
  `workflow_dispatch`.

### D3: PR progress the operator can trust (blocked, see ⛔ B2)

- **Option A.** After plan coverage, the gate writes or replaces a fenced
  `<!-- plan-progress -->` block in the PR body. The block lists each plan task as
  ticked or open, based on whether its `**Files:**` paths are on the PR. It is
  derived, not agent-authored, so it cannot go stale.
- **Option B.** Rely on the run report alone. Under D2-A the report already names
  the missing tasks. The PR body stays agent-authored.

### D4: the 6–7-task band (open, see A3)

Lower `PLAN_SIZE_L_MIN_TASKS` from 8 to 6 so `size:l` matches the 160-turn tier,
or leave it alone.

## Assumptions

- **A1** [high] Proposal 1 needs no new split logic. #694 already sizes, splits
  (interactive) and escalates (headless).
  Rejected: a second, turn-budget-based splitter in `/enrich`.
  Evidence: `scripts/lib/plan-size.sh:33-36`, `commands/enrich.md` Step 5.6.
- **A2** [high] The `retry never reported` stall is fixed in this repo by D1, and
  in bridge by adding `workflow_dispatch` to its stub. The stub fix is out of scope
  here.
  Rejected: working around a consumer stub without the trigger.
  Evidence: bridge run 43435774568, "Plan retry" log; `retry-dispatch.sh:70-106`.
- **A3** [med] The 6–7-task band is left for the human: one overrun at 11 tasks
  does not show that 6 is too many. The #694 thresholds were measured on 116 plans
  (`plan-size.sh:13-14`).
- ⛔ **B1** Blocked, D2 option A vs B. Option A changes the run marker values that
  bridge's dispatcher keys on for this case: row 12 `partial` instead of row 14/18.
  That is an interface another repo depends on. Option B spends a second
  Opus-sized budget per oversized run ($25.86 on bridge#387). Both are one-way
  doors under `/enrich`'s rules, so a human picks.
- ⛔ **B2** Blocked, D3 option A vs B. Option A has the pipeline write into an
  agent-authored PR body, which is a new write path on every implement run. The
  issue asks for the checklist explicitly, so it should not be dropped for option
  B without a human.

## Consequences

- Escalating leaves #619 without an implementation plan until B1 and B2 are
  answered. Re-run `/enrich 619` afterwards to write the plan.
- Until bridge's stub gains `workflow_dispatch`, every retry decision on bridge,
  for `transient` and `rate_limit` as well, fails the same way. Its markers keep
  reading `retry` until D1 ships.
- The Azure DevOps driver shares `retry-policy.sh` but retries in-job
  (`scripts/lib/retry-policy.sh:6-7`). D1 and D2 as sketched touch only the GitHub
  path.
