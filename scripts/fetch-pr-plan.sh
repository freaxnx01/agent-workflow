#!/usr/bin/env bash
#
# fetch-pr-plan.sh — read the plan behind a pull request (#1064).
#
# The self-fix step knows the PR, not the issue: it runs from the review flow,
# which never carried an ISSUE_NUMBER. find-pipeline-pr.sh in PR mode already
# derives the one issue a pipeline PR closes, so this wraps it and fetches the
# issue body plus the PR's base branch — the two things scripts/self-fix-pr.sh
# needs to tell planned work apart from the rest of a diff.
#
# Query only against the forge; the only writes are the two files below.
#
# Required environment variables:
#   REPO       owner/repo
#   PR_NUMBER  the pull request
#   PLAN_DIR   directory to write into (created if missing)
#   GH_TOKEN   (or ambient gh auth)
#
# Writes, both or neither:
#   $PLAN_DIR/issue-body.md  the closed issue's body
#   $PLAN_DIR/base-ref       the PR's base branch name
#
# Exit codes:
#   0  both files written
#   1  no plan available (reason on stderr) — the caller carries on without one
#   2  required env missing
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

require_env() {
  if [[ -z "${!1:-}" ]]; then
    printf 'error: %s must be set\n' "$1" >&2
    exit 2
  fi
}

require_env REPO
require_env PR_NUMBER
require_env PLAN_DIR

unavailable() { printf 'fetch-pr-plan: %s\n' "$1" >&2; exit 1; }

FIND_OUTPUT="$(mktemp)"
trap 'rm -f "$FIND_OUTPUT"' EXIT

# GITHUB_OUTPUT is redirected at the temp file on purpose: find-pipeline-pr.sh
# appends its own six outputs, and this script is called from inside a step
# that publishes outputs of its own. ISSUE_NUMBER is cleared so an inherited
# one cannot stand in for the issue this PR actually closes.
GITHUB_OUTPUT="$FIND_OUTPUT" PR_NUMBER="$PR_NUMBER" REPO="$REPO" ISSUE_NUMBER='' \
  bash "$SCRIPT_DIR/find-pipeline-pr.sh" >/dev/null 2>&1 || true

issue_number="$(sed -n 's/^issue-number=//p' "$FIND_OUTPUT" | tail -n1)"
[[ "$issue_number" =~ ^[0-9]+$ ]] \
  || unavailable "PR #${PR_NUMBER} does not name exactly one issue in ${REPO}"

issue_body="$(gh issue view "$issue_number" --repo "$REPO" --json body --jq .body 2>/dev/null || true)"
[[ -n "$issue_body" ]] || unavailable "could not read the body of issue #${issue_number}"

base_ref="$(gh pr view "$PR_NUMBER" --repo "$REPO" --json baseRefName --jq .baseRefName 2>/dev/null || true)"
[[ -n "$base_ref" ]] || unavailable "could not read the base branch of PR #${PR_NUMBER}"

mkdir -p "$PLAN_DIR"
printf '%s\n' "$issue_body" > "$PLAN_DIR/issue-body.md"
printf '%s\n' "$base_ref" > "$PLAN_DIR/base-ref"
