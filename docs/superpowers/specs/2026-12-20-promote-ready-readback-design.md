# Human-merge promotion: post "promoted to ready" only after a read-back (#981)

## Problem

In the `ai-review-human-merge` flow the pipeline posts
"Reviewed ✓ — promoted to ready. Merge is yours." while the PR stays a draft.
Seen in game-rhyflitzer on 2026-12-20: PR#2341 and PR#2355.

## Root cause (measured)

The gate job log for PR#2341 (run 50621317368, job 156200794462, "Gate human
merge") shows:

```text
GITHUB_TOKEN Permissions: Contents: read, Issues: write, Metadata: read, PullRequests: write
Run gh pr ready "$PR_NUMBER" --repo "$REPO" || true
API call failed: GraphQL: Resource not accessible by integration (markPullRequestReadyForReview)
https://github.com/freaxnx01/game-rhyflitzer/pull/2341#issuecomment-…
```

There are two defects:

1. **A swallowed failure.** The promote step runs `gh pr ready … || true`, then
   posts the comment unconditionally. This is `agent-implement.yml:2727-2729` and
   `agent-review.yml:491-493`. A failed promotion still reports success.
2. **A permission regression.** #763 (commit `13073de`, 2026-12-07) moved the
   promotion out of `ai_review_human_merge` (`contents: write`) into the new gate
   jobs `ai_review_human_merge_gate` (`agent-implement.yml:2603-2606`) and
   `gate_human_merge` (`agent-review.yml:400-403`). Both gate jobs run with
   `contents: read`. With that, `github.token` cannot run
   `markPullRequestReadyForReview`. The AI-merge gates (`contents: write`, App
   token preferred: `agent-implement.yml:2059`, `:2274`) are not affected.

The issue's guess that the call runs "before checks settled" is ruled out: the
error is an authorization error.

## Scope

**Part A, in this plan.** Make the promotion honest:

- Extract the promote step into `scripts/promote-draft-ready.sh`, shared by both
  workflows.
- The script calls `gh pr ready` and records its error text. It then reads back
  `gh pr view --json isDraft`.
- `isDraft == false` → post the existing comment, exit 0.
- Anything else (`true`, empty, or the read-back failing) → post an honest
  comment that promotion failed, includes the `gh pr ready` error and the
  manual command, emits `::error::`, and exits 1.
- Layer-1 fixture tests with the gh mock (`GH_MOCK_FAIL_MAP`,
  `GH_MOCK_STDOUT_MAP`).
- The act test wiring of both gate jobs maps `pr view` to an `isDraft: false`
  fixture. Without it the approve scenario (`agent-implement.test.yml:687`)
  would go red.

**Part B, blocked on a human decision.** Make the promotion *succeed* again.
It changes which permission or credential a write call uses. That is a one-way
door under `/enrich`'s rules, so it is not decided here. The options:

1. Raise the two human-merge gate jobs to `contents: write`. This restores what
   the promotion had before #763 and matches the AI-merge gate.
2. Mint the pipeline App token in the human-merge gates, as
   `ai_review_ai_merge_gate` does. This helps only consumers with an App;
   others still fail, so option 1 is still needed as a fallback.

Recommendation: option 1. The gate jobs run only pipeline scripts, never an
agent, and check out with `persist-credentials: false`, so the #535 isolation
property (no agent holds a write token) is kept. Part A is independently useful
and safe to ship first, because it turns today's silent failure into a visible
one.

## Out of scope

PR#2348 carried `ai:checks-blocked`. Whether it was held on purpose is a
separate question.

## Testing

- `tests/run-promote-draft-ready-tests.sh` covers: promotion succeeded; ready
  call failed and the PR is still a draft; ready call failed but the PR is
  already ready (a redundant call); the read-back failed or was empty.
- `actionlint` and `shellcheck` stay clean. The act approve and block scenarios
  still assert `ready-attempted=true` / `false`.
