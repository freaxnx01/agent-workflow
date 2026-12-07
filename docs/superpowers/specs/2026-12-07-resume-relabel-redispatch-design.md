# pipeline-resume.sh re-dispatches by re-labelling, and never reports a failed resume as success — design

**Issue:** #684 · **Date:** 2026-12-07 · **Status:** approved (quick + headless enrich)

## Problem

`scripts/pipeline-resume.sh` re-dispatches each `ai:paused` issue with
`gh workflow run "$CONSUMER_WORKFLOW" -f issue-number=N`
(`scripts/pipeline-resume.sh:131`). That call is a `workflow_dispatch`, and the
consumer stub the docs tell a consumer to copy has only
`on: issues: types: [labeled]` (`docs/CONSUMER-SETUP.md:204-207`). GitHub answers
`HTTP 422: Workflow does not have 'workflow_dispatch' trigger`, so on such a
consumer **every** re-dispatch fails.

Observed 2026-11-23 on `freaxnx01/game-rhyflitzer` after an OpenRouter credit
pause (alarm game-rhyflitzer#1163), and earlier on 2026-11-09
(game-rhyflitzer#553 — the evidence the now-closed duplicates #574 and #583 were
filed with). The failure is then silent:

- the alarm is closed first (`pipeline-resume.sh:106-111`),
- the failed dispatch puts `ai:paused` back (`:133-139`),
- the script prints a stderr warning, then `resumed 0 issue(s)` and exits 0
  (`:157-158`).

So after every resume the paused issues stay parked and the operator is told it
worked. The manual workaround was: remove `ai-implement` and `ai:paused`, add
`ai-implement` again — the `labeled` event started both runs.

## Goal

1. Re-dispatch the way every consumer is actually triggered: the
   `ai-implement` `labeled` event.
2. A resume that could not re-dispatch every issue is not a success: non-zero
   exit, the alarm open again, the failed issues named.

## Design

### 1. Re-dispatch = re-apply the dispatch label

`redispatch_issue <n>` keeps its #536 order and replaces only the dispatch step:

1. `paused_issue_clear <n>` — as today. On failure: not dispatched, warn, return 1.
2. `gh issue edit <n> --remove-label "$DISPATCH_LABEL"`
3. `gh issue edit <n> --add-label "$DISPATCH_LABEL"` — the `labeled` event starts
   the run, which is attempt 1 (the stub's `attempt` input defaults to 1).

If step 2 or 3 fails: re-mark `ai:paused` (`paused_issue_mark`, as today), warn
`could not re-dispatch #<n>`, return 1.

The `gh workflow run` path, the `CONSUMER_WORKFLOW` variable and the `actions:
write` requirement are removed from this script: there is one path, and the
`labeled` trigger is the one every stub has. There is no 422 fallback.

### 2. A failed resume leaves the alarm open and exits 1

The alarm is still closed **first**, because `check-pipeline-pause.sh` reads the
open alarm as the pause state (header comment, `:13-16`) and would stop the
re-dispatched runs at the gate.

The script now remembers which alarms **it** closed and counts issues that
could not be re-dispatched (`failed`). After the loop, if `failed > 0`:

1. reopen each alarm this run closed
   (`gh issue reopen <alarm> --comment "…<n> issue(s) could not be re-dispatched: #a #b — the pause is back on until the next resume re-dispatches them"`);
2. print `pipeline-resume: resumed R issue(s), F could not be re-dispatched: #a #b` to stderr;
3. exit 1.

Why reopen rather than "close last": closing last would let the label events
race a still-open alarm and be gated, defeating the resume. Closing first and
reopening on failure keeps the safe ordering and still leaves the pause visible
when the resume was incomplete. Runs already started past the gate are
unaffected; later dispatches are paused again until the operator re-runs the
resume, which is idempotent (failed issues carry `ai:paused` again).

What counts as a failure: a failed `paused_issue_clear` on a dispatchable issue
(it was not dispatched) and a failed re-label. A skipped issue (no
`ai-implement`, parked or handled by hand) is **not** a failure, as today.

### 3. Docs and the `retry-dispatch.sh` check

`docs/ALARMS.md` ("How to resume") is updated: re-label instead of dispatch, the
exit code and reopened-alarm behaviour, and the token requirement below.
The header comment of `scripts/pipeline-resume.sh` (exit codes, env) is updated.

`scripts/retry-dispatch.sh` has the same assumption
(`gh workflow run "$CONSUMER_WORKFLOW" … -f attempt=N+1`, `:100`), and the
workflow even says the consumer "now accepts workflow_dispatch"
(`.github/workflows/agent-implement.yml:1538`) while the documented stub does
not. It is **out of scope**: its retry carries an `attempt` input that a label
event cannot carry, so the same re-label fix does not apply; it needs its own
design. Follow-up, not done here.

## Out of scope

- `retry-dispatch.sh` (above).
- Adding `workflow_dispatch` to the consumer stub or to `onboard-consumer.sh`.
- Changing `check-pipeline-pause.sh` or the alarm semantics.

## Assumptions

Accept-low policy: not set — no `[low]` items below.

- **A1** [confirmed] Re-dispatch path. Answer: "Always re-label: remove ai:paused
  and ai-implement, then add ai-implement again. Works for every consumer because
  the label trigger is the one trigger every stub has. One path, no 422 fallback
  logic." Rejected: keep `workflow_dispatch` with a 422 fallback.
- **A2** [confirmed] Failure policy. Answer: "Alarm stays open, exit 1: the script
  no longer reports 'resumed 0' as success; the alarm stays open until every issue
  is dispatched again." Rejected: exit 0 with a warning (today).
- **A3** [confirmed] Duplicates #574 and #583 were closed as duplicates of #684;
  their evidence (game-rhyflitzer#553, 2026-11-09) is cited in Problem.
- **A4** [high] Ordering is kept: close the alarm first, reopen on failure.
  Rejected: close last. `pipeline-resume.sh:13-16` and `check-pipeline-pause.sh`
  read the open alarm as the pause, so closing last would gate the resumed runs.
- **A5** [high] Only alarms closed by this run are reopened. An alarm the operator
  closed by hand beforehand stays closed; the script still exits 1 and names the
  issues on stderr, since there is nothing to reopen.
- **A6** [med] Exit code 1 is shared with "could not read the paused list" (that
  case closes and dispatches nothing). The two are told apart by the message, not
  by a new code, because the answer specified exit 1.
- **A7** [med] Re-label sequence is remove `ai:paused`, remove `ai-implement`,
  add `ai-implement` as three calls (removing `ai-implement` alone fires no run:
  the stub listens for `labeled` only). A failure on the add leaves the issue with
  `ai:paused` but without `ai-implement`; the next resume would then treat it as
  "parked or handled by hand" and drop `ai:paused`. The failure message therefore
  tells the operator to re-add `ai-implement` by hand. Rejected: restoring
  `ai-implement` in the failure path, because a successful restore fires a run
  while the alarm is closed and the label would then double-dispatch.
- **A8** [med] The re-label only starts a run when the label is applied by a token
  that is not the workflow's default `GITHUB_TOKEN` (GitHub does not start runs
  from events that token causes). `pipeline-resume.sh` is operator-run with a
  personal login or PAT (`.github/workflows/pipeline-health.yml:159`), so this is
  documented in `docs/ALARMS.md` rather than handled in code.
- **A9** [high] `retry-dispatch.sh` has the same 422 assumption but is deferred: its
  `attempt` input cannot ride a label event.

## Consequences

- A resume now opens a `labeled` run per issue, so each shows in the consumer's
  Actions list as an `issues` event rather than `workflow_dispatch`.
- A pipeline with a persistent failure keeps its alarm reopening on every resume
  attempt; each reopen adds one comment to the alarm.
- `actions: write` on the operator's token is no longer needed for the resume.
