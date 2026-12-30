# The self-fix loop ends on its own deadline

<!-- enrich-basis: d89cba624642c42e633d956ce4b7f065a12cf761c2cd7349afac89813ba4c65e -->

Issue: #1109. Related: #375, #474, #707, #738, #1064.

## Problem

Both review jobs of `agent-implement.yml` cap the self-fix step at 30 minutes. When the cap hits, the
step is killed mid-fix or mid-review. `self-fix-loop.sh` writes its outputs only at the end, so the
PR stays draft without a verdict on its last state. 9 of 16 self-fix steps since 2026-12-20 ended so.

## Goal

The loop finishes before the step cap, with outputs written and the reason on the PR.

Not goals: changing the step cap or the job cap, changing `self-fix-max-iterations`, keeping a
timed-out fix's partial work, any change to the Azure DevOps path.

## Constraint: no workflow file changes

This repo's `agent.yml` does not set `app-token-workflows-write`, so an implement run cannot push
changes under `.github/workflows/`. The deadline is therefore a default inside the script, and the
reason reaches the PR as a comment from the loop, as `hold_fix` in `self-fix-pr.sh` already does.

## Design

### Time budget (`scripts/self-fix-loop.sh`)

| Variable | Default | Meaning |
|---|---|---|
| `SELF_FIX_DEADLINE_SECONDS` | 1680; 0 when `FORGE=azdo` | Budget from script start. 0 means no deadline |
| `SELF_FIX_REVIEW_RESERVE_SECONDS` | 480 | Time kept free for the re-review |
| `SELF_FIX_MIN_FIX_SECONDS` | 480 | Shortest fix worth starting |

1680 s leaves 2 minutes below the 30-minute cap for the 30 s kill grace and for posting. A test ties
the default to the workflow's `timeout-minutes`.

Per iteration:

1. **Start check.** Less than minimum fix + reserve (960 s) left: do not start, stop.
2. **Fix.** The fix command gets `FIX_AGENT_DEADLINE`, an epoch second: deadline minus reserve. An
   absolute time also counts the clone and the plan fetch.
3. **Re-review.** `AGENT_TIMEOUT_SECONDS` becomes the smaller of the inherited value (600 if unset) and
   the time left. No time left: skip the re-review and stop.
4. **Cut-off review.** Verdict `review_failed` with the deadline reached: stop as today, and say why.

With no deadline, nothing changes: `FIX_AGENT_DEADLINE` is empty and `AGENT_TIMEOUT_SECONDS` is untouched.

### Bounded fix agent (`scripts/self-fix-pr.sh`)

With `FIX_AGENT_DEADLINE` set, only the agent call runs under `timeout -k 30s`. Clone, commit and push
stay outside, so a push is never cut off before the pushed SHA is recorded. When time runs out, the
script pushes nothing and exits 124. `azdo-self-fix.sh` already uses 3 and 4.

### Reporting

On a time stop the loop keeps the last real verdict, writes all outputs, exits 0 and posts one PR
comment naming the pass and what was or was not reviewed. A failed comment is a `::warning::` only.

`post-auto-review-block.sh` says "self-fix stopped after 1/2 iteration(s)" when fewer passes ran than
allowed. "Exhausted" stays for a used-up cap.

### Check against the measured runs

| PR | Today | With the deadline |
|---|---|---|
| #1089 | 17:44 + 6:55, fix 2 killed | fix and re-review complete, 201 s left, stop |
| #1094 | 8:00 + 4:11, fix 2 killed | fix and re-review complete, 949 s left, stop |
| #1095 | 26:21, re-review killed | fix stopped at 20:00, nothing pushed, reason posted |
| #1096 | 19:48 + 8:00, fix 2 killed | fix and re-review complete, 12 s left, stop |

## Approaches

- **Deadline in the loop, absolute deadline for the fix agent (chosen).** The step always ends itself.
- **`timeout` around the whole fix command.** Simpler, but could kill between push and SHA report.
- **Deadline and stop reason through workflow inputs and outputs.** Cleaner wiring, but the pipeline
  could not push it, and the reason would cross a job an agent ran in.

## Assumptions

- **A1** [med] The re-review reserve is 480 s, the longest completed re-review in the issue's table
  (#1096). Rejected: 600 s or more, which would also stop #1096's 19:48 fix.
- **A2** [med] A fix that runs out of time is discarded. Rejected: pushing partial work, which could
  leave the branch broken with no time to correct it. `scripts/self-fix-pr.sh` pushes nothing on
  other failures either (header, exit codes 1 and 3).
- **A3** [med] A new pass needs 960 s left: the shortest completed fix (8:00, #1094) plus the
  reserve. Rejected: a lower bar, which starts passes that no measured run would have finished.
- **A4** [high] The default lives in the script and no workflow file changes. Rejected: `env:` on the
  step; `.github/workflows/agent.yml` does not opt in to workflow pushes.
- **A5** [high] Azure DevOps keeps no deadline. `scripts/azdo-self-fix.sh:60` already caps a fix at 20
  minutes, and `docs/AZDO-PIPELINE-SETUP.md:546` budgets two full passes.
- **A6** [high] The reason is a separate PR comment. Rejected: only the gate's comment, which has no
  input for it.

## Consequences

- With `self-fix-max-iterations: 2`, a second pass starts only when the first fix and re-review took
  at most 12 minutes. None of the four measured runs would start one.
- A fix that needs more than about 20 minutes, like #1095's, ends without a push. Its tokens are spent.
- A re-review cut off by the deadline ends as `review_failed`, so the issue gets `ai:review-failed`.
- After a time stop the PR has two comments: the loop's reason and the gate's "Review held".
- The `ai-review` marker can say `exhausted: false` on a held PR. ADR-022 item 6 already tells consumers
  not to read it as "held".
- The step cap remains as a backstop, for example when a `gh` call hangs.
