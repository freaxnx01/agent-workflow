# Re-draft a pipeline PR the agent marked ready (#985) — design

## Intent

The implementing agent sometimes marks its own pipeline PR **ready for review**
at the end of the run, against the contract. Every pipeline PR lookup
(`scripts/find-pipeline-pr.sh:129`, `select(.isDraft == true …)`) accepts only
drafts, so the gate's own lookup reports no PR, the run is reported as
`failed: run completed but no PR was opened`, labelled `ai:failed`, and the AI
review is skipped. A finished, green PR then needs a human
(game-rhyflitzer PR#2365, PR#2370, 2026-12-20).

Goal: such a run ends exactly like one whose agent left the PR a draft —
`ai:done`, review, auto-merge where eligible.

## Goals / non-goals

- Goal: after the agent step, an open, non-draft PR that closes the issue and
  is authored by an allowlisted pipeline author is turned back into a draft,
  so the gate's lookup and the review job find it.
- Non-goal: changing the agent prompt or contract.
- Non-goal: letting `agent-review.yml` accept ready PRs (#851 owns that stub).
- Anti-goal: widening any job's token permissions. The gate is deliberately
  PR-read-only (`.github/workflows/agent-implement.yml:1357`, `:1397-1405`,
  #592 F8).

## Approaches

1. **Re-draft in `verify-or-recover-pr.sh` (chosen).** It already runs in the
   implement job after the agent, with a token that holds
   `pull-requests: write` (`agent-implement.yml:536`), and it already writes
   PRs (recovery, salvage). It runs before the gate, so the gate's
   `find-pipeline-pr.sh` lookup (`agent-implement.yml:1598-1609`) then sees a
   draft. No workflow change.
2. **Re-draft in the gate before its lookup.** Rejected: needs
   `pull-requests: write` on the gate's token, which #592 F8 explicitly keeps
   read-only.
3. **Teach every lookup to accept ready PRs.** Rejected: the review job, plan
   coverage and the merge envelope all assume a draft; a ready PR also exposes
   the run to human-merge semantics before review.

## Design

- `scripts/find-pipeline-pr.sh` gains an optional input `ACCEPT_READY`
  (default `false`). When `true`, the issue-mode selection drops the
  `isDraft == true` requirement; allowlist and closes-issue verification stay
  identical. It also emits `is-draft=<bool>` for the selected PR. Still a
  pure query.
- `scripts/lib/forge.sh` gains `forge_pr_mark_draft <pr>`: GitHub →
  `gh pr ready <pr> --repo "$REPO" --undo`; other forges → the usual
  no-adapter refusal (exit 2).
- `scripts/verify-or-recover-pr.sh`, after the existing draft lookup finds
  nothing: call `find-pipeline-pr.sh` again with `ACCEPT_READY=true` and
  `FIND_PR_RETRY_MAX=1` (the first lookup already waited out search-index
  lag). If it finds a non-draft PR:
  - run `forge_pr_mark_draft` (through `with_backoff`);
  - success → print a `::warning::` annotation naming the PR and emit
    `found=true pr-present=true recovered=false redrafted=true` with the
    PR number;
  - failure → `::warning::` and emit `found=false pr-present=false`, and
    do **not** go on to recovery or salvage (a PR exists; creating one would
    only hit "already exists").
- `emit` gains the `redrafted=<bool>` output (a global like `PR_NUMBER_OUT`,
  default `false`), so every existing call site stays unchanged.

## Left to the builder

Test names and exact annotation wording. Layer-1 tests go in the existing
`verify-or-recover-pr` section of `tests/run-script-tests.sh`, using the
`PIPELINE_PRS_JSON` seam and the `gh` mock's argv log / `GH_MOCK_FAIL_MAP`.
