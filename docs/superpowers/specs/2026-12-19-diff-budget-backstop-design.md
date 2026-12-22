# Post-implement diff-size backstop in `implement_gate` — design (#781)

**Status:** approved (quick/headless enrich, 2026-12-19)
**Issue:** [#781](https://github.com/freaxnx01/agent-workflow/issues/781), split from #694
**Related:** ADR-002, ADR-020, ADR-021, ADR-023

## Problem

An oversized change is only caught at review time: `scripts/review-pr.sh`
refuses diffs above `MAX_DIFF_BYTES` (default 320000, `review-pr.sh:119,376`)
and the run ends `review_failed`. By then the implement run has spent its
tokens, and nothing in the run report says "this was too big" in a form a
consumer can act on. A consumer that wants a tighter ceiling has no knob.

## Goal

An opt-in, per-consumer **diff budget** judged in `implement_gate`. Over budget:

- the PR stays draft (neither review job runs, so neither `gh pr ready` fires),
- the run report reads `:warning: partial: diff is N lines, over this repo's max-diff-lines budget of M — PR left draft for a human` and stamps `ai:partial`,
- the run marker carries the new additive `class` value **`diff_over_budget`**, which bridge's retry model treats as "failed, not retryable by class" (ADR-023 item 4).

Off by default: with the input unset every existing run report stays
byte-identical.

## Non-goals

- Not added to `scripts/check-merge-envelope.sh`. ADR-002 makes the envelope
  "exactly these checks"; changing it needs a superseding ADR.
- `review-pr.sh`'s `MAX_DIFF_BYTES` is unchanged and still applies independently.
- No prevention: the agent still spends its tokens. Prevention is #694's
  enrichment-side size labels.
- No Azure DevOps path (its report path is separate, ADR-021 item 9).

## Design

### 1. Input

`agent-implement.yml` gains a `workflow_call` input, mirrored verbatim in the
deprecated shim `claude-implement.yml` (which must stay in lockstep,
`claude-implement.yml:14-16`):

```yaml
max-diff-lines:
  description: |
    Post-implement diff budget (#781): the PR's additions + deletions, as
    GitHub counts them. Over it, implement_gate leaves the PR draft (no review
    job runs), stamps ai:partial, and the run marker carries class
    `diff_over_budget`, which is never retried. 0 = off.
  type: number
  default: 0
```

### 2. Measuring — `scripts/check-diff-budget.sh`

New script, run by a new `implement_gate` step **after** `Find pipeline-opened
PR`. It reads only the gate's own lookup (`steps.find_pr.outputs.pr-number`)
and the gate's own token — never an implement-job output (ADR-020).

- Env: `MAX_DIFF_LINES` (required, may be `0`), `REPO`, `PR_NUMBER`;
  optional `GITHUB_OUTPUT`, `GH_TOKEN`.
- Fetch: `gh pr view "$PR_NUMBER" --repo "$REPO" --json additions,deletions --jq '.additions + .deletions'`.
- Writes three keys to `$GITHUB_OUTPUT`: `budget`, `lines`, `max`.

| Situation | `budget` | `lines` |
|---|---|---|
| `MAX_DIFF_LINES` is `0` or empty | `off` | empty |
| `PR_NUMBER` empty | `unverifiable` | empty |
| fetch fails, or the answer is not `^[0-9]+$` | `unverifiable` | empty |
| lines ≤ max | `within` | N |
| lines > max | `over` | N |

- Exits 0 on every grade; exit 2 only on usage (`MAX_DIFF_LINES` not a
  non-negative integer, or `REPO` unset when the budget is on). The step is
  `continue-on-error: true` anyway, like `Check plan coverage`.
- gh's stderr goes to the step log prefixed `diff-budget: gh:`, as
  `plan-coverage-step.sh` does.

The step's `if:` is
`always() && !inputs.dry-run && steps.outputs.outputs.outcome == 'success' && steps.find_pr.outputs.found == 'true'`.
A timed-out run already never reaches a review job (`outcome` is `failed`,
`agent-implement.yml:1730`), so it is not measured.

### 3. Gating — the PR stays draft

New `implement_gate` output `diff-budget: ${{ steps.diff_budget.outputs.budget }}`.

- `ai_review_ai_merge` `if:` gains
  `&& needs.implement_gate.outputs.diff-budget != 'over' && needs.implement_gate.outputs.diff-budget != 'unverifiable'`.
- `ai_review_human_merge` `if:` gains
  `&& needs.implement_gate.outputs.diff-budget != 'over'`.

Negative matches on purpose: under `dry-run` `find_pr` is skipped, the output is
empty, and the act suite's stub-verdict review runs must still happen.

`unverifiable` (budget on, but the size could not be read) keeps the PR out of
AI-merge only — fail closed where nobody would look, the same rule
`plan-coverage-step.sh:6-9` follows. A human merging still gets the review.

### 4. Class plumbing

`classify_failure` runs before the PR is known (`agent-implement.yml:1497` vs
`:1597`), so it cannot produce the new class. The `PRE_AGENT_STEP` precedent
(`post-run-report.sh:605-606`) applies instead: the report derives `class`
from its own env.

- The gate's `failure-class` output becomes
  `${{ steps.diff_budget.outputs.budget == 'over' && 'diff_over_budget' || steps.classify_failure.outputs.class }}`
  so the workflow output and the marker agree.
- `Plan retry` does not run (classify said `success`), so `decision` is absent
  from the marker and nothing redispatches. `retry-policy.sh` would also stop on
  an unknown class (its default `decision=stop`).
- `diff_over_budget` is not a pause class (`scripts/lib/pause-reasons.sh`).

### 5. Report — `post-run-report.sh`

New optional env: `DIFF_BUDGET`, `DIFF_LINES`, `MAX_DIFF_LINES` (wired from
`steps.diff_budget.outputs.*`).

- Status: a new branch directly **before** the `PLAN_COVERAGE == partial`
  branch (after the error / no-PR branches):

  ```bash
  elif [[ "$DIFF_BUDGET" == "over" ]]; then
    STATUS_EMOJI=':warning:'
    STATUS_TEXT="partial: diff is $(format_int "$DIFF_LINES") lines, over this repo's max-diff-lines budget of $(format_int "$MAX_DIFF_LINES") — PR left draft for a human"
    STATUS_LABEL='ai:partial'
  ```

- Meta line when `DIFF_BUDGET == unverifiable`:
  `**Diff budget:** not checked — the PR's size could not be read`.
- Marker: `render_run_marker` sets `class='diff_over_budget'` when
  `DIFF_BUDGET == over`. No new marker field: ADR-021's table is not amended.
- Unset / `off` / `within`: no byte of the report changes. The existing goldens
  under `tests/fixtures/run-report-golden/` are not regenerated; a new
  `over-budget` case gets its own golden file.

### 6. ADR

`docs/DECISIONS.md` gains **ADR-027 — An opt-in diff budget is judged in
`implement_gate`**, recording: gate placement (ADR-020), not the envelope
(ADR-002), the additive class (ADR-023 item 4 precedent), both review jobs
gated, `unverifiable` fail-closed for AI-merge only.

### 7. Consumer docs

`docs/CONSUMER-SETUP.md` documents `max-diff-lines` next to the other optional
inputs, with a note that #694's `size:` labels are the data for calibrating it.

## Testing

- `tests/run-diff-budget-tests.sh` (new, discovered by `tests/run-all.sh`):
  script grades with gh mocked (off, within, at the limit, over, fetch fail,
  non-numeric answer, empty PR number, bad `MAX_DIFF_LINES`); report status,
  label and marker class for `over`; meta line for `unverifiable`; byte-identity
  of the default report with `DIFF_BUDGET` unset vs `off` vs `within`; workflow
  wiring greps (input in both workflows, the step, the output, both review
  `if:`s, the report env, the `failure-class` override).
- `tests/run-run-report-golden-tests.sh`: new `over-budget` case.
- `actionlint`, `shellcheck`, `tests/run-agent-isolation-tests.sh` stay green.

## Self-review

- Placeholders: none. Every behaviour has a test named above.
- Consistency: class name `diff_over_budget`, output name `diff-budget`, input
  name `max-diff-lines` used throughout.
- Scope: one feature; envelope and `MAX_DIFF_BYTES` explicitly untouched.
