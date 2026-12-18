# A review job that does not finish still reaches its gate (#375)

## Problem, re-scoped

#375 reports a run (`freaxnx01/bridge` run 35646819794, 2026-09-21) where the
human-merge job's self-fix loop was cancelled and the steps that report the
outcome were skipped, so the issue never got `ai:review-blocked`.

That exact mechanism has since been fixed:

- **#476 (closes #474)** gave both self-fix steps their own
  `timeout-minutes: 30` and `continue-on-error: true`
  (`.github/workflows/agent-implement.yml:2010-2011`, `:2561-2562`), raised both
  review jobs to 45 minutes, and made `post-auto-review-block.sh` name a self-fix
  that timed out or crashed (`SELF_FIX_OUTCOME == failure`).
- "Resolve final verdict" falls back to the first verdict when the loop
  produced none (`:2582-2593`, `${LOOP_VERDICT:-$FIRST_VERDICT}`).
- **#535 / #571** moved promotion and "Mark issue blocked" into separate gate
  jobs (`ai_review_ai_merge_gate`, `ai_review_human_merge_gate`).

The reported run was on the pre-#476 layout: its review job ran 20:01:25 →
20:11:41, which is the old 10-minute job cap, and promotion and mark-blocked
were steps in the same job.

**The gap that is left.** Both gate jobs run only when
`needs.<review job>.result == 'success'` (`:2051`, `:2600`). If the review job
ends any other way, the whole gate is skipped. That can happen when the
45-minute job cap fires, when the runner is lost, or when a step without
`continue-on-error` fails after the verdict. In that case nobody labels the
issue and the PR stays draft. That is the silent state #375 describes, and it
affects both merge lanes, which answers the issue's "audit the AI-merge job"
AC.

## Design

1. **Gate `if:`, both lanes.** Replace `needs.<review>.result == 'success'`
   with `needs.<review>.result != 'skipped'`, and keep `!cancelled()`.
   - A review job that did not run at all stays out of the gate.
   - A review job that ended `success`, `failure` or `cancelled` reaches it.
   - `!cancelled()` stays on purpose (#571 N2, `:1346-1349`). A run superseded
     through the per-issue concurrency group (`cancel-in-progress: true`,
     `:464`) must not stamp labels over the newer run.
2. **Resolve gated verdict, both gates.** Read the review job's result as
   `REVIEW_JOB_RESULT`. If it is not `success`, emit `value=incomplete`
   instead of any verdict the job managed to output. A job that died after
   writing `approve` must never promote. Because `incomplete` is not
   `approve`, the binding, coverage, envelope and promote steps skip through
   their existing guards, and the "Mark issue blocked" step fires through its
   existing `steps.verdict.outputs.value != 'approve'` clause.
3. **`post-auto-review-block.sh`** gets two new optional inputs,
   `REVIEW_JOB_RESULT` and `REVIEW_FIRST_VERDICT`.
   - When `REVIEW_JOB_RESULT` is set and is not `success`, the reason reads:
     `the review job did not finish (job result: <result>; first review
     verdict: <v or <none>>) — the PR was not promoted; see the run`.
   - This check comes after the self-mod guard and before the
     missing-PR check, because a job that died early also has
     `FOUND != true`.
   - The label stays `ai:review-blocked`, since `VERDICT` is `incomplete`,
     not `review_failed`.
4. **Both "Mark issue blocked" steps** pass
   `REVIEW_JOB_RESULT: ${{ needs.<review>.result }}` and
   `REVIEW_FIRST_VERDICT: ${{ needs.<review>.outputs.first-verdict }}`.

### Rejected

- **`always()` on the gate, as the issue suggests.** It would run the gate on
  a superseded run and stamp `ai:review-blocked` over the newer run. #571 N2
  rejected `always()` for exactly that reason.
- **Raising the 45-minute job cap.** There was no recent successful
  human-merge review job to measure setup overhead against, so any new number
  would be a guess. Change 1 already covers a job-cap cancel, as long as
  GitHub keeps `cancelled()` false downstream of a single job's timeout (see
  Consequences).
- **Reusing the self-fix branch of the reason chain.** A job-level death is
  not a self-fix outcome, because the step outcome may be empty. Folding it in
  would mislabel a lost runner as "self-fix exhausted".

## Acceptance criteria

- Both gate jobs' `if:` keep `!cancelled()` and test
  `needs.<review>.result != 'skipped'`. Neither requires `== 'success'`.
- If the review job's result is not `success`, both gates resolve the verdict
  to `incomplete`, so no promotion, auto-merge or envelope step runs.
- `post-auto-review-block.sh` with `REVIEW_JOB_RESULT=cancelled` and
  `REVIEW_FIRST_VERDICT=request_changes` comments a reason naming the job
  result and the first verdict, and labels `ai:review-blocked`.
- `post-auto-review-block.sh` with `REVIEW_JOB_RESULT=success`, or with it
  unset, produces exactly today's reasons, so there is no regression on the
  self-fix-succeeded or plain-refusal paths.
- Both "Mark issue blocked" steps pass `REVIEW_JOB_RESULT` and
  `REVIEW_FIRST_VERDICT`.
- `tests/run-all.sh`, `actionlint` and `shellcheck` pass.
