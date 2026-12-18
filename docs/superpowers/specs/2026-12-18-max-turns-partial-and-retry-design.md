# error_max_turns: grade salvaged work as partial, stop or bump the retry — design

Issue: #250. Enriched headless (`/enrich --quick --headless`) on 2026-12-18.

## What #250 asked for, and what already shipped since it was filed

#250 was filed from `BI-ArchiveUploader#240` (2026-08-11/12). The pipeline has
moved since then, so this spec separates what is still missing from what is
done.

| #250 insight | State on `main` today | Evidence |
|---|---|---|
| 2. Salvage uncommitted work on `error_max_turns` | **Shipped.** A clean-exit run (`is_error != true`) with no usable branch and a dirty worktree is committed to `salvage/issue-<n>` and opened as a draft PR. The CLI writes `error_max_turns` with `is_error:false`, so it takes this path. | `scripts/verify-or-recover-pr.sh:160-185`, `scripts/export-result-output.sh:102-109`, CHANGELOG "salvages uncommitted work" |
| 3a. `classify-failure.sh` reported `class=success` for max-turns | **Fixed.** An `error_*` subtype is authoritative even with `is_error:false`; max-turns is `task_failure`. | `scripts/classify-failure.sh:178-185, 260-261`, `tests/run-script-tests.sh:3790` |
| 3b. Max-turns gets the same `ai:failed` as a crash | **Still open.** The `IS_ERROR \|\| SUBTYPE == error_*` branch runs before the `SALVAGED` branch, so a max-turns run whose work salvage turned into a draft PR is still labelled `ai:failed` — the #240 symptom, with salvage in place. | `scripts/post-run-report.sh:494-498` vs `:511-518` |
| 4. Retry with the same budget repeats the failure | **Still open.** `task_failure` retries once (`lib/retry-policy.sh`), and `classify-turns.sh` has no attempt input, so the retry gets the identical cap. If a salvage PR exists, the cold retry also duplicates the work. | `scripts/lib/retry-policy.sh` `task_failure)`, `.github/workflows/agent-implement.yml` step `Triage turns` (no `ATTEMPT`) |
| 1. Structural commit checkpoints | **Deferred** (see A6). | — |

## Design

Three changes, all small, all following an existing precedent.

### 1. Report: max-turns with a PR is `ai:partial`

In `post-run-report.sh`, add an `error_max_turns` branch directly after the
`error_agent_timeout` one (#567) and modelled on it:

- `PR_PRESENT=true` → `:warning:`, `ai:partial`, text by plan coverage:
  - `partial`: `ran out of turns at the <N>-turn cap: plan task(s) <list> have no file in the PR`
  - `complete`: `ran out of turns at the <N>-turn cap: every plan task has a file in the PR, but the run did not finish`
  - otherwise: `ran out of turns at the <N>-turn cap: work was pushed to the PR; plan coverage unverifiable`
  - `<N>` is `$MAX_TURNS` when set; with no cap known the phrase is `ran out of turns`.
- No PR → unchanged: `:x: failed: error_max_turns`, `ai:failed`.

No new label. `ai:partial` already means "work landed, the run did not finish"
and is created by `ensure-issue-labels.sh`.

### 2. Retry: a max-turns failure with a pipeline PR is not retried

`retry-dispatch.sh` already decides from `CLASS` and `ATTEMPT`. Before it emits
the decision, when the policy says `retry` **and** `CLASS=task_failure`, it runs
`find-pipeline-pr.sh` for the issue. `found=true` turns the decision into
`stop` and emits `reason=pr-present`. The PR holds the work; a cold retry would
start from the issue and open a second PR — the same reasoning that makes
`agent_timeout` a stop class (`lib/retry-policy.sh`, #567).

`retry-dispatch.sh` passes through `PIPELINE_PRS_JSON` (test seam) and
`AUTHOR_ALLOWLIST`. The workflow's `Plan retry` step gains
`AUTHOR_ALLOWLIST: ${{ inputs.pipeline-author-allowlist }}` so an App-authored
PR is recognised. A failed lookup (`found=false` for any reason) keeps the
policy's `retry` — the pre-change behaviour.

### 3. Turns: a retry gets one tier more

`classify-turns.sh` reads an optional `ATTEMPT` (default 1). When
`ATTEMPT > 1` and the budget came from the **heuristic** (not a `turns:<N>`
label), it moves one tier up the ladder `50 → 80 → 120 → 160`; 160 stays 160.
Any other value (a non-ladder `DEFAULT_MAX_TURNS`) goes to the next ladder
value above it, or 160. The reason gains `, +1 tier on retry (attempt <N>)`.

The workflow's `Triage turns` step gains
`ATTEMPT: ${{ steps.attempt_cap.outputs.attempt || 1 }}`, the same expression
`Classify agent` and `Triage model` already use.

## Acceptance criteria

- A max-turns result with `PR_PRESENT=true` renders `:warning:` and labels
  `ai:partial`, naming the turn cap; with no PR it is still `ai:failed`.
- `retry-dispatch.sh` with `CLASS=task_failure ATTEMPT=1` and a pipeline PR for
  the issue emits `decision=stop` and `reason=pr-present`; without a PR it
  still emits `decision=retry`.
- Other classes never run the PR lookup.
- `classify-turns.sh` with `ATTEMPT=2` returns the next tier for a heuristic
  budget, leaves 160 at 160, and does not bump a `turns:<N>` label.
- `ATTEMPT` unset or `1` gives exactly today's result.
- `agent-implement.yml` passes `ATTEMPT` to `Triage turns` and
  `AUTHOR_ALLOWLIST` to `Plan retry`.
- `just lint` and `tests/run-script-tests.sh` and
  `tests/run-implement-azdo-tests.sh` pass.

## Out of scope

- **Insight 1** (pipeline-scaffolded TODO list / auto-commit hook): see A6.
- An uncommitted tail on an agent branch that *was* pushed: salvage only runs
  when the branch is unusable (`verify-or-recover-pr.sh:160`). Not the #240
  case; a separate issue if it is ever observed.
- Resuming the prior session instead of a cold retry (#250 insight 4's second
  option): needs session persistence across workflow runs.
- The act stub at `agent-implement.yml:1147` writes `is_error:true` for
  max-turns, unlike the real CLI. Left as is.
