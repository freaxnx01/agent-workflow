#!/usr/bin/env bash
#
# check-issue-link.sh — Warn when the pipeline's PR will not auto-close its issue.
#
# GitHub forms a PR's closing-issue reference by parsing `Closes #N` from the PR
# description, and normally does so for a pipeline PR whichever identity opened it.
# It can still be missing (#303):
#   - the keyword is malformed, e.g. glued to a literal `\n`;
#   - every GITHUB_TOKEN-authored PR in one private sandbox repository had none,
#     while App-authored PRs there and GITHUB_TOKEN-authored PRs in public
#     repositories had theirs. The cause is not established.
#
# Without the reference the merge may not close the issue. It is no proof either way:
# two of those sandbox PRs were merged and did close their issues. /ai-stats copes,
# because it also reads `ClosedEvent.closer`, which records what a merge really closed.
#
# This script only reports. It never edits the PR or the issue: there is no API to
# create a closing reference, and closing the issue here would be wrong on the
# human-merge path, where the PR has not been merged yet. On the AI-merge path the
# enforcing half is ADR-002 gate 8 in check-merge-envelope.sh, which refuses to merge
# an unlinked PR (#385); this script stays a warning on every path.
#
# Required environment variables:
#   ISSUE_NUMBER  GitHub issue number
#   PR_NUMBER     The pipeline's pull request number
#   REPO          owner/repo (default: $GITHUB_REPOSITORY)
#   GH_TOKEN      (or ambient gh auth)
#
# Optional environment variables:
#   CLOSING_REFS  Newline- or space-separated issue numbers the PR closes. When
#                 set (even empty), the gh query is skipped — this is how the
#                 tests drive the script without a network call, mirroring
#                 check-human-merge-gate.sh's ISSUE_LABELS override.
#
# Output (stdout one line; GITHUB_OUTPUT key=value when set):
#   linked=true|false
#
# A `false` also emits a ::warning:: naming the risk and what to check.
#
# Exit codes:
#   0   check completed (regardless of linked=)
#   2   ISSUE_NUMBER or PR_NUMBER unset
#   3   REPO unset and GITHUB_REPOSITORY unset
set -euo pipefail
IFS=$'\n\t'

if [[ -z "${ISSUE_NUMBER:-}" || -z "${PR_NUMBER:-}" ]]; then
  printf 'error: ISSUE_NUMBER and PR_NUMBER must be set\n' >&2
  exit 2
fi

REPO="${REPO:-${GITHUB_REPOSITORY:-}}"
if [[ -z "$REPO" ]]; then
  printf 'error: REPO or GITHUB_REPOSITORY must be set\n' >&2
  exit 3
fi

if [[ -z "${CLOSING_REFS+x}" ]]; then
  # `|| true`: a transient API failure must not fail the run over a diagnostic.
  # An unreachable API is indistinguishable from "no refs" here, and reporting
  # linked=false in that case is the safe direction — it over-warns rather than
  # letting a genuinely unlinked PR through silently.
  CLOSING_REFS="$(gh api graphql -f query="
    {
      repository(owner: \"${REPO%%/*}\", name: \"${REPO##*/}\") {
        pullRequest(number: $PR_NUMBER) {
          closingIssuesReferences(first: 20) { nodes { number } }
        }
      }
    }" --jq '.data.repository.pullRequest.closingIssuesReferences.nodes[].number' 2>/dev/null || true)"
fi

linked=false
# Split on spaces as well as newlines. The gh query yields newline-separated numbers,
# but a hand-passed or test-passed CLOSING_REFS is naturally space-separated, and this
# script's file-wide `IFS=$'\n\t'` excludes space — so a space-separated list would
# never split and every entry would miss.
saved_ifs="$IFS"
IFS=$' \n\t'
for n in $CLOSING_REFS; do
  if [[ "$n" == "$ISSUE_NUMBER" ]]; then
    linked=true
    break
  fi
done
IFS="$saved_ifs"

if [[ "$linked" != "true" ]]; then
  # shellcheck disable=SC2016  # the backticks are markdown, not a command
  printf '::warning::PR #%s has no closing-issue reference to #%s yet, so merging it may not close the issue. Check that the PR body says `Closes #%s` as a separate word, re-save the body (gh pr edit %s --body-file <file>) so GitHub re-parses it, or close the issue by hand after merging if it stays open.\n' \
    "$PR_NUMBER" "$ISSUE_NUMBER" "$ISSUE_NUMBER" "$PR_NUMBER"
fi

printf 'linked=%s\n' "$linked"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'linked=%s\n' "$linked" >> "$GITHUB_OUTPUT"
fi
