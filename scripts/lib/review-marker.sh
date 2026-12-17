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
