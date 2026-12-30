#!/usr/bin/env bash
#
# check-review-exists.sh — Does the PR's current head already carry a usable
# AI review? Run by agent-review.yml before any agent call, so a second
# dispatch for the same head spends nothing and posts nothing (#739).
#
# GitHub-only: it reads comments with `gh pr view`, not the forge-neutral
# `forge_pr_comments_json` (scripts/lib/forge.sh), as agent-review.yml is.
#
# Required environment variables:
#   PR_NUMBER   PR to inspect
#   HEAD_SHA    PR head SHA the review must be bound to
#   REPO        owner/repo (default: $GITHUB_REPOSITORY)
#   GH_TOKEN    (or ambient gh auth) — unless EXISTING_COMMENTS is set
#
# Optional environment variables:
#   EXISTING_COMMENTS  Comment bodies; skips the gh call. Used by tests.
#
# Output ($GITHUB_OUTPUT and stdout):
#   exists   true | false
#
# Exit codes:
#   0  evaluated
#   1  the PR's comments could not be read
#   2  required env missing
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/review-marker.sh
source "$SCRIPT_DIR/lib/review-marker.sh"

for name in PR_NUMBER HEAD_SHA; do
  if [[ -z "${!name:-}" ]]; then
    printf 'error: %s must be set\n' "$name" >&2
    exit 2
  fi
done
REPO="${REPO:-${GITHUB_REPOSITORY:-}}"
if [[ -z "$REPO" ]]; then
  printf 'error: REPO or GITHUB_REPOSITORY must be set\n' >&2
  exit 2
fi

read_comments() {
  if [[ -n "${EXISTING_COMMENTS:-}" ]]; then
    printf '%s' "$EXISTING_COMMENTS"
    return 0
  fi
  gh pr view "$PR_NUMBER" --repo "$REPO" --json comments --jq '.comments[].body'
}

if ! comments="$(read_comments)"; then
  printf 'error: could not read the comments of PR #%s\n' "$PR_NUMBER" >&2
  exit 1
fi

exists=false
if printf '%s' "$comments" | head_has_usable_review "$HEAD_SHA"; then
  exists=true
fi
printf 'exists=%s\n' "$exists"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'exists=%s\n' "$exists" >> "$GITHUB_OUTPUT"
fi
