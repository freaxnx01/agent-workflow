# Closing-link merge gate — design (#385)

## Intent

A pipeline PR whose body says `Closes #N` but which GitHub did not link to #N
must never be AI-merged. Merging it leaves the issue open with `ai:done`, which
means the lane's candidate query never selects it again, and `/ai-stats` reads it
as never shipped. Today `scripts/check-issue-link.sh` only warns
(`agent-implement.yml:1880-1894`, `continue-on-error: true`), and the AI-merge
gate job (`ai_review_ai_merge_gate`) never asks.

## Cause (AC 1) — reproduced

The PR's **author** decides it, not its body. On `freaxnx01/agent-action-sandbox`,
`gh pr list --state all --json number,author,closingIssuesReferences,body`
(2026-12-18) shows:

| Author | PRs | Closing reference |
|---|---|---|
| `app/github-actions` (`GITHUB_TOKEN`) | #2, #4, #10, #12, #14, #18 | **none**, including the merged #10 and #12. Their issues #9 and #11 show `closedByPullRequestsReferences: []` |
| `app/freaxnx01-pipeline` (App token) | #22, #25, #28, #32, #36 | **all linked**, including the closed-unmerged #22 and #25 |

All of them are in the same private repo and end with the same `Closes #N` line.
That rules out each candidate the issue lists:

- **Edit-after-create:** App PRs follow the same create path and still link.
- **Formatting:** it is the same body template, a plain trailing line (`cat -A` of #14 shows `Closes #13$` on its own line).
- **Private-repo restriction:** the App PRs are in the same private repo.

The PR #14's timeline has no `connected` or `cross-referenced` event towards #13.
`check-issue-link.sh:5-10` already recorded this cause in #303. The issue's
"unexplained" part was a gap in the triager's knowledge, not in the repo.

## Goals

- The AI-merge gate refuses to promote or arm auto-merge on a PR that has no
  closing reference to its own issue **in this repo**.
- The refusal goes through the existing block path: the PR stays draft,
  `ai:review-blocked` is applied, and a reason names the missing link and the
  App remedy.
- A Layer-1 test covers linked, unlinked, cross-repo-only and unreadable references.

## Non-goals

- Making `GITHUB_TOKEN`-authored PRs link. There is no API that creates a closing
  reference (`check-issue-link.sh:17-18`). The App path already links
  (`agent-implement.yml:881`, #55).
- Changing the human-merge path. AC 3 is scoped to AI-merge, so the
  `ai_review_human_merge` job keeps its warning.
- Touching `find-pipeline-pr.sh`'s body-keyword fallback. It covers #249's
  link-computation window when the PR is *found*, and is not a merge decision.

## Approaches

1. **Gate 8 in `check-merge-envelope.sh` (chosen).** The envelope is ADR-002's
   single source of truth for merge gates. An `envelope != 'pass'` result already
   blocks promotion and already reaches `post-auto-review-block.sh`, carrying
   `failed-gates` and `reason`. The workflow change is two `env:` lines.
2. **A separate gate-job step running `check-issue-link.sh`.** This would need new
   `if:` terms on both the promote step and the "Mark issue blocked" step, plus a
   new reason in `post-auto-review-block.sh`. Missing the blocked `if:` would
   recreate the silent stall this issue is about. Rejected.
3. **Re-edit the PR body after creation to force relinking.** Rejected: the cause
   is authorship, and the App PRs show that the body is fine.

## Design

**Gate 8 — "PR closes its issue"** in `scripts/check-merge-envelope.sh`:

- New required input `ISSUE_NUMBER`. If it is missing, the script exits 2, the
  same as `PR_NUMBER`.
- It reads `closingIssuesReferences(first: 20) { nodes { number repository { name owner { login } } } }`
  through `gh api graphql`. It passes only when a node has `number == ISSUE_NUMBER`
  **and** `owner/name == REPO`. A cross-repo `Closes other/repo#N` does not count,
  matching `find-pipeline-pr.sh:120-125`.
- The read is retried 3 times, with a sleep through `LINK_RETRY_SLEEP_CMD` (default
  `sleep`, base 2s). If every attempt fails, the gate **fails closed** with a
  distinct reason: `could not read closing references for PR #<pr>`.
- Unlinked reason: `PR #<pr> has no closing reference to #<issue> — merging would
  not close the issue (a PR authored by github-actions never gets one; set
  PIPELINE_APP_ID)`.
- Test seam `PR_CLOSING_REFS`, following the envelope's empty-means-live convention
  (`PR_AUTHOR`). Empty or unset means a live query. `none` means no references.
  Otherwise it is a space-separated list of `owner/name#N` entries.
- `check-issue-link.sh` is **not** reused here. It compares bare numbers and treats
  set-but-empty `CLOSING_REFS` as "no refs", which in YAML
  (`${{ cond && x || '' }}`) would force every live run to unlinked.

**Workflow** (`agent-implement.yml`, "Check merge envelope" step in
`ai_review_ai_merge_gate`) gets two env lines:

```yaml
ISSUE_NUMBER: ${{ inputs.issue-number }}
PR_CLOSING_REFS: ${{ inputs.stub-review-verdict != '' && format('{0}#{1}', github.repository, inputs.issue-number) || '' }}
```

The AI-merge lane of the review-only rerun (`agent-review.yml`, #739) is the envelope's second caller. It gets the same two lines, with `steps.find_pr.outputs.issue-number` in place of `inputs.issue-number`.

Under the stub, this keeps the act approve path linked. Live, it is empty, so the
script queries.

**Docs**

- ADR-002 in `docs/DECISIONS.md` gains gate 8, and its "gates 1, 2, 3, 5, 6, 7"
  lists are updated.
- `docs/CONSUMER-SETUP.md`'s AI-merge section notes that an unlinked PR is
  refused, and that only an App-authored PR links.
- `check-issue-link.sh`'s header points at gate 8 as the enforcing half.

## Left to the builder

- Exact wording of comments.
- The helper's internal structure (≤20-line functions).
