# Review re-run posts a differing verdict — design (#507)

## Intent

A re-review of the same PR head whose verdict differs from the verdict already
posted for that head must be visible on the PR. Today `review-pr.sh`'s
`post_or_skip()` skips posting whenever *any* usable review comment marks the
head. On freaxnx01/game-rhyflitzer PR #245 the real `request_changes` findings
existed only in `$RUNNER_TEMP/review-result.json` on a discarded runner. The
self-fix loop ran on them, and the PR was merged without anyone seeing them.

## What already changed since the issue was filed

- #490: an agent crash (`agent invocation failed`) is retried once and then
  normalized to `verdict=review_failed` (`scripts/review-pr.sh:516-531`). It is
  no longer posted as `block`.
- #739: `head_has_usable_review` (`scripts/lib/review-marker.sh:17-31`) ignores
  `review_failed` comments, so a retry after a failed review already posts
  (test: `tests/run-script-tests.sh:1612-1619`).

So the exact sequence from the issue (failure stub → real verdict) is fixed for
new comments. Two gaps remain:

1. **A different real verdict at the same head.** For example, the first run
   says `block` (a real agent `block`, or a pre-#490 "agent invocation failed"
   stub, which carries verdict `block`) and the re-run says `request_changes`.
   `head_has_usable_review` returns true and the new findings are dropped.
2. **Legacy/azdo comments with no `ai-review:` line** always count as usable,
   whatever their verdict.

## Goals

- `post_or_skip` skips only when a comment at this head already carries the
  **same verdict** as this run.
- A `review_failed` result still never posts over a usable review at the same
  head. This keeps today's behaviour, and a failed retry must not bury a real
  verdict.
- A verdict is read from the `ai-review:` line when present. Otherwise it comes
  from the `## Automated review — verdict: \`<v>\`` heading that every
  `render_comment` output carries (`scripts/review-pr.sh:220`), including
  azdo and pre-#593 comments.

## Non-goals

- Editing the existing comment in place. The issue offered it as an
  alternative. A new comment keeps the history (`block` then `request_changes`)
  readable and needs no new forge verb in `scripts/lib/forge.sh`.
- Uploading `review-result.json` as a run artifact. This is deferred: it edits
  `.github/workflows/agent-implement.yml` / `agent-review.yml`, which the
  implement run's App token cannot push by default (#469/#646). Once every
  differing verdict is posted, the findings are in the PR comment anyway.
- Changing `check-review-exists.sh` / `head_has_usable_review`. The pre-check
  before any agent call keeps its semantics: any usable review at the head
  means no new agent run.

## Anti-goals

- Duplicate comments on a plain re-run that reaches the same verdict.
- A `review_failed` stub appearing after a real verdict at the same head.

## Approaches

1. **Same-verdict dedupe (chosen).** Add a helper
   `head_has_review_with_verdict <sha> <verdict>` to `review-marker.sh` and use
   it in `post_or_skip`. It is small, uses the same awk block parser, and needs
   no forge changes.
2. Edit the marked comment in place. This needs a new `forge_pr_comment_edit`
   for GitHub and azdo, plus comment-id plumbing. It also hides the earlier
   verdict.
3. Always post on every run. This is the simplest, but it breaks the
   documented idempotency ("repeated invocations against the same SHA do not
   duplicate the comment").

## Design

`scripts/lib/review-marker.sh` gains:

```bash
# head_has_review_with_verdict <sha> <verdict>
#   stdin: PR comment bodies. Returns 0 when a review block of <sha> carries
#   <verdict> — read from its ai-review line, else from its
#   "## Automated review — verdict: `<v>`" heading.
```

Within a block, the `ai-review:` verdict wins over the heading. A block that
has neither has an empty verdict and matches nothing.

`post_or_skip` in `scripts/review-pr.sh` takes the run's verdict
(`finish` passes it) and skips when either of these holds:

- `head_has_review_with_verdict "$HEAD_SHA" "$verdict"` is true, or
- the verdict is `review_failed` **and** `head_has_usable_review "$HEAD_SHA"`
  is true.

The skip log line names the verdict:
`skip-post: existing comment already marks head <sha> with verdict <v>`.
The header comment's idempotency sentence is updated to say "per head SHA and
verdict".

## Left to the builder

The awk details, and where exactly the tests go within the existing
`review-marker` / `review-pr` sections of `tests/run-script-tests.sh`.
