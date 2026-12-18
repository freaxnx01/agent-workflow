# A review job that does not finish leaves a marker — design

**Issue:** #446 · **Date:** 2026-12-18 · **Status:** approved (quick/headless enrichment)

## Where #446 stands

#446 was filed on 2026-10-02 against a 10-minute human-merge review job. Most of
it shipped two days later under #474 (PR #476, commit `7bc4ec5`):

| #446 AC | State on `main` |
|---|---|
| Both review jobs' timeouts consistent and documented | **Done.** `ai_review_ai_merge` (`agent-implement.yml:1741`) and `ai_review_human_merge` (`:2355`) are both `timeout-minutes: 45`, with the derivation in the comment above each (`:1735-1740`, `:2349-2354`). |
| Cap fits review + self-fix, or self-fix gets its own inner budget | **Done, via the inner budget.** The self-fix step has its own `timeout-minutes: 30` and `continue-on-error: true` (`:2010`, `:2561`). The review step is bounded by `review-pr.sh`'s 10-minute `AGENT_TIMEOUT_SECONDS` budget (#490). |
| A review killed mid-self-fix leaves a visible marker | **Done for a step timeout.** The gate job passes `SELF_FIX_OUTCOME` to `post-auto-review-block.sh` (`:2745`), which appends "self-fix did not finish (timed out or crashed)" and labels `ai:review-blocked` (`post-auto-review-block.sh:116-118`). |
| Tests cover the marker | **Done** for the step-timeout path (`tests/run-script-tests.sh:1877-1898`). |

The freaxnx01/bridge data point in the issue comment (run 36978578987,
2026-10-02) predates that fix too.

## What is still open

The marker covers the self-fix **step** timing out. It does not cover the review
**job** ending without `success`:

- the job hits its own 45-minute cap (review ≤10 + self-fix ≤30 + setup can
  exceed 45 on a slow runner),
- the runner is lost, or a setup step fails.

In each case `needs.ai_review_*.result` is `cancelled` or `failure`, so the gate
job's `if: !cancelled() && needs.ai_review_*.result == 'success'`
(`:2051`, `:2600`) skips it and nothing marks the PR or the issue. That is the
silent outcome #446 describes, still reachable one layer up. No job in
`agent-implement.yml` handles a review job result of `cancelled` or `failure`.

## Design

### One follow-on job for both modes

A new job `ai_review_unfinished`, `needs: [ai_review_ai_merge, ai_review_human_merge]`,
runs when either review job ended `cancelled` or `failure`:

```yaml
if: |
  !cancelled()
  && (contains(fromJSON('["cancelled","failure"]'), needs.ai_review_ai_merge.result)
      || contains(fromJSON('["cancelled","failure"]'), needs.ai_review_human_merge.result))
```

Only one review job runs per dispatch (they are mutually exclusive on
`ai-review-*-enabled`), so the job derives `MODE` from which one did not
succeed. It is never an agent job: no Claude, no App token, `contents: read`,
`pull-requests: write`, `issues: write` — the same ceiling as the gate jobs, so
`tests/run-caller-permissions-tests.sh` stays green.

`!cancelled()` follows the repo convention (#571 N2, `:1346-1349`): a run
superseded through the per-issue concurrency group must not stamp the issue
over a newer run.

### Steps

1. Checkout the scripts (same sparse checkout + local-scripts mirror as the gate jobs).
2. `find-pipeline-pr.sh` — re-find the PR on this runner. Job outputs from a
   cancelled job may be empty, so the producer's `pr-number` is not relied on.
3. `post-auto-review-block.sh` with a new input `REVIEW_JOB_RESULT`.

### `post-auto-review-block.sh`: new reason

`REVIEW_JOB_RESULT` (optional, default empty). When it is `cancelled` or
`failure`, it is the reason — checked right after the self-mod guard and before
`FOUND`, since a review that did not finish says nothing about the verdict:

- `cancelled` → `the review job did not finish (cancelled — most likely its timeout-minutes cap) — no verdict on the current head; see the run`
- `failure` → `the review job did not finish (failed) — no verdict on the current head; see the run`

Label stays `ai:review-blocked`. Comment goes on the PR when found, else on the
issue — the existing addressing. Empty `REVIEW_JOB_RESULT` changes nothing.

### Out of scope

- Deriving the job cap from `self-fix-max-iterations`. The 30-minute inner cap
  is a fixed budget; a run that exhausts it is already reported (#474).
- A new label such as `ai:review-truncated`.
- Changing either 45-minute cap or the 30-minute self-fix cap.
- Closing #449 (same report, also pre-#474).

## Testing

- Layer 1 (`tests/run-script-tests.sh`): `post-auto-review-block.sh` with
  `REVIEW_JOB_RESULT=cancelled` / `failure` / empty — reason text, label, PR vs
  issue addressing, and precedence over `FOUND=false`.
- Layer 1 wiring greps: the new job exists, its `if:` keys on both review jobs'
  `cancelled`/`failure`, uses `!cancelled()`, passes `REVIEW_JOB_RESULT`, and
  has `timeout-minutes`.
- `actionlint`, `shellcheck -x -e SC1091`, `tests/run-all.sh` green. No `CHANGELOG.md` edit (git-cliff at release).

An act scenario is not added: act cannot make a job hit its `timeout-minutes`
in a stub run, so the wiring grep is the Layer-1/2 coverage, and the first real
overrun is the Layer-4 check.
