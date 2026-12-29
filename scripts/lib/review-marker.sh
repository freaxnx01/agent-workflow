#!/usr/bin/env bash
#
# review-marker.sh — read review-pr.sh's per-head markers out of PR comment
# text. Sourced, not executed.
#
# review-pr.sh opens each review comment with `<!-- review-pr:<sha> -->` and,
# on GitHub, ends it with `<!-- ai-review: {...} -->` (ADR-022). The comment
# text arrives as every body concatenated (forge_pr_comments_json), so a block
# runs from one `review-pr:` marker to its `ai-review:` line, the next
# `review-pr:` marker, or EOF.

# head_has_usable_review <sha>
#   stdin: PR comment bodies. Returns 0 when a review of <sha> exists that is
#   not `review_failed` (#739: a failed review must not block a retry at the
#   same head). A block without an ai-review line counts as usable: comments
#   from before #593 and the azdo forge carry no such line.
head_has_usable_review() {
  local sha="${1:?head_has_usable_review requires a head SHA}"
  awk -v open="<!-- review-pr:${sha} -->" '
    function close_block() {
      if (inblock && verdict != "review_failed") found = 1
      inblock = 0; verdict = ""
    }
    index($0, "<!-- review-pr:") { close_block() }
    index($0, open) { inblock = 1; next }
    inblock && index($0, "<!-- ai-review:") {
      v = $0; sub(/.*"verdict":"/, "", v); sub(/".*/, "", v)
      verdict = v; close_block()
    }
    END { close_block(); exit(found ? 0 : 1) }'
}

# head_has_review_with_verdict <sha> <verdict>
#   stdin: PR comment bodies. Returns 0 when the *latest* review of <sha>
#   carries exactly <verdict> (#507: a re-run at the same head must post when
#   its verdict differs from what is already there). The `ai-review` line's
#   verdict wins; failing that the verdict comes from the `## Automated review`
#   heading, which render_comment always writes — pre-#593 and azdo comments
#   have no `ai-review` line. A block with neither has no verdict and never
#   matches.
#
#   Latest, not any: a head can carry several review comments now, and ADR-022
#   item 5 makes the last marker for a head the verdict. Matching an older
#   block would let a run that reproduces a superseded verdict post nothing and
#   leave the newer, wrong marker standing as the PR's answer.
head_has_review_with_verdict() {
  local sha="${1:?head_has_review_with_verdict requires a head SHA}"
  local want="${2:?head_has_review_with_verdict requires a verdict}"
  awk -v open="<!-- review-pr:${sha} -->" -v want="$want" '
    function close_block() {
      if (inblock) latest = verdict
      inblock = 0; verdict = ""
    }
    index($0, "<!-- review-pr:") { close_block() }
    index($0, open) { inblock = 1; next }
    inblock && index($0, "## Automated review") && verdict == "" {
      v = $0
      if (sub(/^[^`]*`/, "", v) && sub(/`.*/, "", v)) verdict = v
      next
    }
    inblock && index($0, "<!-- ai-review:") {
      v = $0; sub(/.*"verdict":"/, "", v); sub(/".*/, "", v)
      verdict = v; close_block()
    }
    END { close_block(); exit(latest == want ? 0 : 1) }'
}
