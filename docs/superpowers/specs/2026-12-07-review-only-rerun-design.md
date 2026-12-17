# Review-only re-run for an existing pipeline PR — design

Issue: #739. Related: #738 (re-review stamped with a stale head SHA).

## Problem

The AI review runs only inside `agent-implement.yml`, after an implement run.
An existing pipeline PR cannot be reviewed again without re-implementing the
issue. A PR whose implement run failed after opening it, whose branch a human
pushed fixes to, whose review returned `review_failed`, or whose verdict is
stamped with a stale SHA is left with no usable verdict on its current head. A
review run by hand with `scripts/review-pr.sh` posts under the operator's
identity, which bridge's merge card ignores.

## Design

A new reusable workflow, `.github/workflows/agent-review.yml`, triggered by a
small consumer stub with `workflow_dispatch` and input `pr-number`. It runs
only: find the PR → pre-check for an existing review → `review-pr.sh` → the
lane's existing gate (promote / envelope / block labels). No implement step, no
self-fix. `agent-implement.yml` is not changed.

### Jobs

1. **`review`** (agent runner, `runner-labels`). Mints the pipeline App token
   when configured, then:
   - `find-pipeline-pr.sh` in a new **PR-number mode** (`PR_NUMBER` set,
     `ISSUE_NUMBER` unset). It reads the one PR, refuses a fork
     (`isCrossRepository == true`), a closed PR, a non-draft PR or an author
     outside the allowlist, and derives the issue number from the PR's closing
     reference. It outputs `found`, `pr-number`, `head-sha`, `head-ref`,
     `issue-number` and, when refused, a `reason`.
   - On `found != true`: an `::error::` annotation plus a step-summary line
     with the reason, and nothing else — no agent call, no comment, no label.
   - `check-review-exists.sh`: reads the PR's comments and outputs
     `exists=true` when a usable review for the current head SHA is already
     posted. A comment whose ADR-022 marker says `review_failed` does not count.
     On `exists=true` the job stops: no agent call, no gate.
   - Lane: `check-human-merge-gate.sh` and `check-ai-merge-gate.sh` against the
     derived issue, with this workflow's own `ai-review-human-merge` /
     `ai-review-ai-merge` inputs. Human-merge wins. Neither → lane `none`.
   - Self-modification guard (ADR-002) on the ai-merge lane, copied from
     `agent-implement.yml:1803-1825`.
   - `review-pr.sh` with `HEAD_SHA` from the find step and
     `GH_TOKEN = App token || github.token`, so the comment is authored by
     `freaxnx01-pipeline[bot]` when the App is configured and
     `github-actions[bot]` otherwise.
2. **`gate_human_merge`** / **`gate_ai_merge`** (gate runner,
   `gate-runner-labels`). Same steps as `ai_review_human_merge_gate` /
   `ai_review_ai_merge_gate` in `agent-implement.yml`: re-find the PR on their
   own runner (PR-number mode), `check-verdict-binding.sh`,
   `plan-coverage-step.sh`, then promote (human-merge) or envelope + promote +
   auto-merge (ai-merge), else `post-auto-review-block.sh`. The self-fix
   "wait for required checks" step is dropped: no self-fix runs here.

### Shared marker logic

`scripts/lib/review-marker.sh` gets one function,
`head_has_usable_review <sha>` (comment bodies on stdin). Both
`check-review-exists.sh` and `review-pr.sh`'s `post_or_skip` use it, so a
same-SHA retry after `review_failed` posts a fresh review in both workflows.

### Concurrency

`agent-review-${{ github.repository }}-${{ inputs.pr-number }}`,
`cancel-in-progress: false`: a second dispatch for the same PR queues behind
the first and then hits the pre-check, instead of racing past it.

### Consumer side

- `scripts/onboard-consumer.sh` gets `build_review_yml`, emitted as
  `.github/workflows/agent-review.yml` when a review lane is enabled
  (`--ai-review-ai-merge` or `--ai-review-human-merge`).
- This repo gets its own dogfood stub, `.github/workflows/review.yml`, calling
  `./.github/workflows/agent-review.yml` with `local-scripts: true` and the
  same lane and allowlist values as `agent.yml`.
- `docs/CONSUMER-SETUP.md` gets a section "Re-running the AI review on an
  existing PR" with the stub and `gh workflow run agent-review.yml -f pr-number=N`.

### Tests

- Layer 1 (`tests/run-script-tests.sh`): PR-number mode of
  `find-pipeline-pr.sh` (accepted, fork, wrong author, closed, not draft, no or
  ambiguous closing reference, body-keyword fallback); `head_has_usable_review`
  and `check-review-exists.sh`; `review-pr.sh` posts again after a prior
  `review_failed` at the same SHA; the new test caller grants the union of
  `agent-review.yml`'s job permissions; onboarding stub
  (`tests/run-onboard-stub-tests.sh`).
- Layer 2 (`.github/workflows/agent-review.test.yml`, stubbed agent):
  approve (human-merge → ready attempted, no merge), request_changes (no
  promote), refused author, refused fork, idempotent (existing marker → no
  review, no gate).

## Assumptions

- **A1** [confirmed] Entry point: a separate reusable workflow. Answer quoted:
  "Own agent-review.yml: a separate reusable workflow with input pr-number:
  find_pr → review-pr.sh → promote/labels. Its own least-privilege
  permissions, no new inputs on agent-implement.yml, consumers add a small
  stub."
- **A2** [high] No self-fix in the review-only run, and no `self-fix` input.
  Rejected: the issue's optional `self-fix: false` input. A1's pipeline names
  no self-fix step, and leaving it out keeps the run off
  `self-fix-loop.sh` / `self-fix-pr.sh`, which #738 changes.
- **A3** [high] The review comment is posted with the App token when it can be
  minted, else `github.token`. The issue says "posts the ADR-022 marker as
  `freaxnx01-pipeline[bot]` (or `github-actions[bot]` without the App)". The
  in-pipeline review posts with `github.token`
  (`agent-implement.yml:2428`); this run deliberately differs.
- **A4** [high] PR-number mode is added to `find-pipeline-pr.sh` instead of a
  new script. Rejected: a separate resolver. The issue's guard is "only PRs
  that `find-pipeline-pr.sh` accepts", and the same `select_from_json` filter
  (`find-pipeline-pr.sh:104-120`) then applies to both workflows.
- **A5** [med] Only **draft** PRs are accepted, as `find-pipeline-pr.sh`
  already requires (`isDraft == true`, `find-pipeline-pr.sh:116`). A PR the
  human-merge gate already promoted to ready is refused with a clear reason.
  Rejected: accepting ready PRs, which would need a second filter and
  re-promoting semantics. Every failure case in the issue leaves the PR draft;
  a human push onto an already-promoted PR is the case this does not cover.
- **A6** [med] A `review_failed` verdict at the same head does not count as a
  review: the pre-check and `review-pr.sh`'s `post_or_skip`
  (`review-pr.sh:241-263`) both let a new review post over it. This also
  changes `agent-implement.yml`'s behaviour, where nothing re-reviews the same
  SHA today. Rejected: leaving `post_or_skip` alone, which would make
  "a review times out or returns `review_failed`" — one of the issue's own
  cases — unfixable at the same SHA.
- **A7** [med] A refused PR ends the run **green**, with an `::error::`
  annotation and a step-summary line. Rejected: failing the job, which a
  Layer-2 caller cannot assert on (a failed callee fails the caller job).
- **A8** [med] With neither lane enabled for the issue, the run reviews and
  comments, and applies no promote and no label. Rejected: refusing to run.
  The verdict on the head is still what bridge reads.
- **A9** [med] The issue number comes from the PR's same-repo
  `closingIssuesReferences`, falling back to a closing keyword in the body
  (`find-pipeline-pr.sh:84-102` explains why the fallback exists). Zero or more
  than one distinct issue → refused.
- **A10** [med] The consumer stub is emitted by `onboard-consumer.sh` only when
  a review lane is enabled. Rejected: always emitting it.

## Consequences

- Onboarding pins the stub to `$REF` (the released major). Until a release
  carrying `agent-review.yml` moves `v2`, a freshly onboarded stub points at a
  workflow that does not exist at that ref and fails when dispatched — the
  "Release ordering matters" note in `docs/CONSUMER-SETUP.md` applies.
- A review-only run spends one review on the subscription
  (`CLAUDE_CODE_OAUTH_TOKEN`) per dispatch that passes the pre-check.
- In `agent-implement.yml`, a re-run of the review step at a SHA that only
  carries a `review_failed` comment now posts a second comment.
- Independence from #738: the head SHA comes from a fresh lookup in this run
  and no self-fix script is touched, so this does not wait for #738.
