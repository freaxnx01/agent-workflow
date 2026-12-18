# #247: the round-4 redispatch timeout, findings

Status: findings only. Headless `/enrich` stopped at a ⛔ disposition decision: no plan.
Date: 2026-12-18

## Question

On 2026-08-05, run [30984270650](https://github.com/freaxnx01/agent-workflow/actions/runs/30984270650)
was the round-4 redispatch of #237. It died with `exit 124` and
`error: RESULT_FILE not valid JSON`: no PR, no review. The issue raises three items:

1. Does issue-body size (#237 had grown to about 765 lines) correlate with the timeout?
2. Should redispatch guidance summarize prior rounds instead of appending them?
3. Was the 10-minute timeout set on purpose (by a `ctx:high`-style classifier, say)?

## Findings

### 3. The 10-minute cap was the action's default, not a classification

- At the time, the workflow didn't pass a process wall-clock to the Claude action, so
  the action's built-in 10-minute default applied. The workflow's own job cap was 30.
  Nothing chose the lower value.
- The input was exposed in `5287459` (2026-08-25). Its description still documents the
  default: `.github/workflows/agent-implement.yml:83-95`.
- This repo's caller now sets `claude-timeout-minutes: 55` and `timeout-minutes: 60`.
  The rationale is measured: #280's 8-task plan reached only task 3 of 8 under a
  25-minute cap. See `.github/workflows/agent.yml:90-101` (`3c1bfc6`, #294, 2026-09-07).
- `74e5c89` (#291) pushes after every plan task, so a timeout now costs one task
  instead of the whole run.

### 1. Correlation: unverifiable, and moot

- The run's logs are gone. `gh run view 30984270650 --log-failed` returns `HTTP 410`.
  The "6 failed" `just test` result can't be attributed to pre-existing failures or to
  the change any more.
- Body size can't be separated from the cause we know about: a 10-minute cap on a
  multi-task redispatch. #280 hit the same cap twice with a normal-sized body.
- No recurrence check is needed. The opaque symptom is gone.
  `scripts/detect-agent-timeout.sh` (wired at `.github/workflows/agent-implement.yml:1495`)
  rewrites the result as `error_agent_timeout`. `scripts/classify-failure.sh:142-147`
  then classifies it as `agent_timeout`, and the run report says "timed out"
  (`6fcba81`, #567, 2026-12-07). A future timeout names itself instead of surfacing as
  `RESULT_FILE not valid JSON`.

### 2. Appending redispatch rounds: no command does this, and it can no longer pile up

- `rg -i "redispatch round|address prior review findings"` over this repo and
  `~/.claude/commands` finds nothing. #237's appended rounds were written by hand in
  a session, not by a command.
- `scripts/check-attempt-cap.sh` (wired at `.github/workflows/agent-implement.yml:725`)
  parks an issue after `MAX_ATTEMPTS` attempts, default 2 (`scripts/check-attempt-cap.sh:21`).
  A four-round redispatch chain can't happen any more.
- `/enrich` now replaces a previous enrichment instead of appending one
  (`scripts/lib/enrich-body.sh:40`, `e29793b`, #634).
- `docs/COMMAND-CHEATSHEET.md:265` already says to re-enrich rather than redispatch when
  a review faults the plan.

## Conclusion

All three checklist items are answered by work merged after the issue was filed. No
code change is proposed. The open question is only whether to close #247 on these
findings, and closing is the human's call.
