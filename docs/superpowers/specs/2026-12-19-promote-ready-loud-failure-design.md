# Human-merge promote step: promote with the App token, fail loudly — design

Issue: #788

## Problem

In the `ai-review-human-merge` lane the gate posts "Reviewed ✓ — promoted to
ready. Merge is yours." while the PR stays draft.

## Root cause (measured)

Run `47853468552`, job *Gate human merge — PR for issue* (issue #745 → PR #780),
step *Promote draft to ready*:

```text
2026-12-07T15:34:02.1596927Z API call failed: GraphQL: Resource not accessible by integration (markPullRequestReadyForReview)
```

- The step runs `gh pr ready` with `GH_TOKEN: ${{ github.token }}`
  (`.github/workflows/agent-implement.yml:2721`). PR #780 was opened by
  `app/freaxnx01-pipeline`, and `github.token` is refused the
  `markPullRequestReadyForReview` mutation on it, even with `pull-requests: write`
  on the job (`agent-implement.yml:2603-2606`).
- `gh pr ready … || true` (`agent-implement.yml:2727`) swallows the failure, and
  the success comment posts unconditionally (`:2728-2729`).
- The PR timeline shows no `ready_for_review` event until a human did it at
  2026-12-08T10:11:21Z.
- The review-only path has the identical step:
  `.github/workflows/agent-review.yml:481-493`, job `gate_human_merge` (`:392`).

The AI-merge gates do not have this bug: they mint the App token and run
`gh pr ready` with `steps.app_token.outputs.token || github.token`
(`agent-implement.yml:2056-2079,2275`; `agent-review.yml:533-553,657`).

## Design

Two parts. Both are needed: loud failure alone would make the lane fail on every
run in any repo whose pipeline PRs are App-authored.

### 1. Promote with the App token

Both human-merge gate jobs (`ai_review_human_merge_gate` in
`agent-implement.yml`, `gate_human_merge` in `agent-review.yml`) get the same
shape the AI-merge gate jobs already have:

- job-level `env: PIPELINE_APP_ID: ${{ secrets.PIPELINE_APP_ID }}`;
- a first step *Mint pipeline App token (optional)*, `id: app_token`,
  `if: ${{ env.PIPELINE_APP_ID != '' }}`, using the same pinned
  `actions/create-github-app-token@fee1f7d…  # v2.2.2`.

No new secret, no wider job permissions. Without `PIPELINE_APP_ID` the step
falls back to `github.token`, as everywhere else.

### 2. One script, verified, no swallowed errors

New `scripts/promote-pr-ready.sh` replaces the inline step body in both workflows.

Env:

| Var | Meaning |
|---|---|
| `REPO`, `PR_NUMBER` | required — exit 2 if missing |
| `GH_TOKEN` | token for `gh pr view` / `gh pr ready` (App token when available) |
| `COMMENT_TOKEN` | token for the PR comment; defaults to `GH_TOKEN`. The workflows pass `github.token`, so the comment author stays `github-actions[bot]` — `commands/gh/review.md:17-19` keys on that comment. |

Flow:

1. Read `isDraft` (`gh pr view "$PR_NUMBER" --repo "$REPO" --json isDraft --jq .isDraft`).
   Read failure → fail (below).
2. `true` → `gh pr ready`. Non-zero exit → fail, with gh's stderr in the message.
   `false` → skip `gh pr ready` (the "already ready" case the old `|| true` existed for).
3. Read `isDraft` again. Anything but `false` → fail.
4. Post `Reviewed ✓ — promoted to ready. Merge is yours.` (text unchanged), exit 0.

Fail = print `::error::` with the reason, post a best-effort PR comment
`Reviewed ✓ — but promoting this PR to ready failed: <reason>. Mark it ready by hand (gh pr ready <N>); merge is yours.`
(a failure to post it is reported but does not change the exit code), exit 1.
The success comment is never posted on a failure path.

Exit codes: `0` promoted (or already ready), `1` promote failed, `2` usage.

### Test seams

- Layer 1: `tests/run-promote-pr-ready-tests.sh` drives the script against
  `tests/mocks/gh` using `GH_MOCK_STDOUT_MAP` (with its `first|then` sequence
  for the before/after `isDraft` reads) and `GH_MOCK_FAIL_MAP` (failing
  `pr ready`, `pr view`, `pr comment`). Every branch has a case.
- Layer 2: the gh mock prints nothing for an unmapped call, so the read-back
  would see an empty `isDraft` and fail the existing approve scenarios. Each
  human-merge gate's *Wire gh mock* step therefore also exports a
  `GH_MOCK_STDOUT_MAP` that serves `true` then `false` for `--json isDraft`.
  The existing asserts (`agent-implement.test.yml:687,706` and the
  `agent-review.test.yml` equivalents) stay as they are.

## Out of scope

- A Layer-2 scenario where `gh pr ready` fails: it would need a new test-only
  `workflow_call` input on both public workflows. Layer 1 covers that branch.
- Labelling the issue `ai:review-blocked` on a promote failure: the review did
  approve; `post-auto-review-block.sh` is for refusals.
- The AI-merge gates: already on the App token and already fail loudly.
