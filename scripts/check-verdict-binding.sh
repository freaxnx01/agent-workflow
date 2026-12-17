#!/usr/bin/env bash
#
# check-verdict-binding.sh — binds a review verdict to the PR the gate itself
# sees (#535, ADR-020). REVIEW_PR_NUMBER is trusted (found before any agent ran);
# CLAIMED_HEAD_SHA is evidence (after self-fix it comes from the agent's job).
# The gate's own find-pipeline-pr.sh lookup must agree with both.
#
# All of these are typed before they ever reach `emit` (#571 N3): a value is embedded
# in the reason text below, and `$GITHUB_OUTPUT` is one key=value per line, so
# an untyped value carrying a newline could forge its own `bound=` or
# `reason=` line — a 7-char CLAIMED_HEAD_SHA of newline+"bound=" survives the
# `${claimed:0:7}` truncation unchanged. A malformed value fails closed to
# bound=false rather than reaching that text.
#
# Required env: REVIEW_PR_NUMBER
# Optional env: CLAIMED_HEAD_SHA, GATE_FOUND, GATE_PR_NUMBER, GATE_HEAD_SHA
# Outputs: bound=true|false, reason=<text, empty when bound>
# Exit: 0; 2 REVIEW_PR_NUMBER unset.
set -euo pipefail
IFS=$'\n\t'

if [[ -z "${REVIEW_PR_NUMBER:-}" ]]; then
  printf 'error: REVIEW_PR_NUMBER must be set\n' >&2
  exit 2
fi

emit() {
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    { printf 'bound=%s\n' "$1"; printf 'reason=%s\n' "$2"; } >> "$GITHUB_OUTPUT"
  fi
  printf 'bound=%s\nreason=%s\n' "$1" "$2"
}

claimed="${CLAIMED_HEAD_SHA:-}"
gate_head="${GATE_HEAD_SHA:-}"

if [[ ! "$REVIEW_PR_NUMBER" =~ ^[0-9]+$ ]]; then
  emit false "REVIEW_PR_NUMBER is not a plain PR number"
elif [[ -n "$claimed" && ! "$claimed" =~ ^[0-9a-f]{7,40}$ ]]; then
  emit false "the review job reported a malformed head SHA"
elif [[ "${GATE_FOUND:-false}" != "true" ]]; then
  emit false "the gate found no pipeline PR for the issue"
elif [[ ! "${GATE_PR_NUMBER:-}" =~ ^[0-9]+$ ]]; then
  emit false "the gate reported a malformed PR number"
elif [[ "$GATE_PR_NUMBER" != "$REVIEW_PR_NUMBER" ]]; then
  emit false "the review job reviewed PR #${REVIEW_PR_NUMBER}, the gate found PR #${GATE_PR_NUMBER}"
elif [[ -z "$claimed" ]]; then
  emit false "the review job reported no head SHA"
elif [[ -z "$gate_head" ]]; then
  emit false "the gate found PR #${REVIEW_PR_NUMBER} but it reports no head SHA"
elif [[ ! "$gate_head" =~ ^[0-9a-f]{7,40}$ ]]; then
  emit false "the gate reported a malformed head SHA"
elif [[ "$claimed" != "$gate_head" ]]; then
  emit false "PR head moved: reviewed ${claimed:0:7}, now ${gate_head:0:7}"
else
  emit true ""
fi
