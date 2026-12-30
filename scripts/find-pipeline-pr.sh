#!/usr/bin/env bash
#
# find-pipeline-pr.sh — Locate the draft PR the pipeline opened for an
# issue.
#
# The implement job invokes the agent which calls `gh pr create`; the PR
# number isn't returned as a workflow output. This script searches for the
# draft PR that closes the issue and is authored by the pipeline.
#
# Required environment variables (one of the two):
#   ISSUE_NUMBER  GitHub issue number the run was implementing (issue mode).
#   PR_NUMBER     Name one PR instead (PR mode, #739): it is read directly and
#                 refused with a `reason` when it is missing, a fork, not open,
#                 not a draft, does not close exactly one issue in $REPO, or
#                 its author is outside AUTHOR_ALLOWLIST. Takes precedence over
#                 ISSUE_NUMBER; the issue is derived from the PR.
#   REPO          owner/repo (default: $GITHUB_REPOSITORY).
#   GH_TOKEN      (or ambient gh auth).
#
# Optional environment variables:
#   AUTHOR_ALLOWLIST   Newline-separated allowed pr.user.login values.
#                      Default: 'github-actions[bot]'. ADR-002 gate 1 also
#                      enforces this in check-merge-envelope.sh; we apply
#                      it here so that an unrelated higher-numbered draft
#                      PR (e.g. opened by a third party to hijack the
#                      review target) is filtered out before we
#                      ever spend an agent turn on it.
#   SKIP_FORK_PRS      1: issue mode passes over PRs whose head is not known to
#                      be in $REPO (#743), for a caller that checks the head
#                      branch out by name. Default: selection unchanged.
#   PR_NUMBER_ABOVE    Issue mode only (#1102): select only PRs numbered above
#                      this. Empty or unset: selection unchanged. A PR that was
#                      passed over because of this is reported with a
#                      ::warning:: on stderr naming it.
#   PIPELINE_PR_JSON   PR mode: one PR object, replaces `gh pr view` (tests).
#   PIPELINE_PRS_JSON  Skip the `gh pr list` call and parse this JSON
#                      blob instead. Used by Layer-1 tests.
#   PIPELINE_PRS_JSON_SEQUENCE_CMD  Path to an executable that replaces
#                      the `gh pr list` call when set. Each retry re-invokes it.
#   FIND_PR_RETRY_MAX  Max total attempts (including the first). Default: 3.
#   FIND_PR_RETRY_BASE_SLEEP  Base sleep duration in seconds. Default: 2.
#   FIND_PR_RETRY_SLEEP_CMD  Command to sleep; default: sleep.
#
# Output:
#   pr-number  PR number (empty if none found)
#   head-sha   PR head commit SHA (empty if none found)
#   head-ref   PR head branch name (empty if none found)
#   found      true | false
#   issue-number  Issue the PR closes (derived in PR mode, $ISSUE_NUMBER otherwise)
#   reason     Why the PR was refused (PR mode only; empty when found). A gh
#              read failure other than "no such PR" gives
#              "could not read PR #<n>: <first stderr line>" (#847).
#   lookup-failed  `true`, in $GITHUB_OUTPUT only and only when the last attempt
#              to list the PRs failed, so found=false does not mean "no PR"
#              (#743). Absent otherwise.
#
# Exit codes:
#   0  success — `found` may be true or false
#   2  required env missing
set -euo pipefail
IFS=$'\n\t'

PR_NUMBER="${PR_NUMBER:-}"
if [[ -n "$PR_NUMBER" && ! "$PR_NUMBER" =~ ^[0-9]+$ ]]; then
  printf 'error: PR_NUMBER must be a number (got %q)\n' "$PR_NUMBER" >&2
  exit 2
fi
if [[ -z "$PR_NUMBER" && -z "${ISSUE_NUMBER:-}" ]]; then
  printf 'error: ISSUE_NUMBER or PR_NUMBER must be set\n' >&2
  exit 2
fi
PR_NUMBER_ABOVE="${PR_NUMBER_ABOVE:-}"
if [[ -n "$PR_NUMBER_ABOVE" && ! "$PR_NUMBER_ABOVE" =~ ^[0-9]+$ ]]; then
  printf 'error: PR_NUMBER_ABOVE must be a number (got %q)\n' "$PR_NUMBER_ABOVE" >&2
  exit 2
fi
REPO="${REPO:-${GITHUB_REPOSITORY:-}}"
if [[ -z "$REPO" ]]; then
  printf 'error: REPO or GITHUB_REPOSITORY must be set\n' >&2
  exit 2
fi

AUTHOR_ALLOWLIST="${AUTHOR_ALLOWLIST:-github-actions[bot]}"

FIND_PR_RETRY_MAX="${FIND_PR_RETRY_MAX:-3}"
[[ "$FIND_PR_RETRY_MAX" =~ ^[0-9]+$ ]] || FIND_PR_RETRY_MAX=3
FIND_PR_RETRY_BASE_SLEEP="${FIND_PR_RETRY_BASE_SLEEP:-2}"
[[ "$FIND_PR_RETRY_BASE_SLEEP" =~ ^[0-9]+$ ]] || FIND_PR_RETRY_BASE_SLEEP=2
FIND_PR_RETRY_SLEEP_CMD="${FIND_PR_RETRY_SLEEP_CMD:-sleep}"

# fetch_prs — the open PRs; fails when they could not be listed.
fetch_prs() {
  if [[ -n "${PIPELINE_PRS_JSON_SEQUENCE_CMD:-}" ]]; then
    "$PIPELINE_PRS_JSON_SEQUENCE_CMD"
    return
  fi
  gh pr list \
    --repo "$REPO" \
    --state open \
    --search "closes #${ISSUE_NUMBER} in:body" \
    --json number,isDraft,headRefOid,headRefName,isCrossRepository,author,body,closingIssuesReferences \
    --limit 10 2>/dev/null
}

# Pick the highest-numbered draft PR that closes the issue AND whose
# author is in the allowlist. Highest-numbered acts as a most-recent
# tiebreaker if a previous failed run left a stale draft. The author
# filter blocks a third-party-opened higher-numbered draft from
# hijacking the review target.
#
# Author logins are normalized before the allowlist check: `gh pr list --json
# author` reports the GitHub-Actions bot as `app/github-actions`, while the REST
# `user.login` (and the configured allowlist) use `github-actions[bot]`. Without
# normalizing, gate 1 never matches a GITHUB_TOKEN-authored PR (#54). The same
# maps any App, e.g. `app/my-app` ⇄ `my-app[bot]`.
#
# The search query is a PREFILTER, not an answer. GitHub tokenises
# `closes #N in:body` and drops the `#`, so the result set contains every open
# PR whose body mentions the bare number anywhere — a line number, a cell
# index, a viewport width. Accepting one of those made verify-or-recover-pr.sh
# believe a PR already existed and skip salvage, losing the run's work (#343).
#
# So verify each candidate. Two signals, either is sufficient:
#   1. closingIssuesReferences — GitHub's own computed link, scoped to this
#      repo so the same number in another repo does not count. Definitive.
#   2. a closing keyword for the issue in the body — covers the window before
#      the link is computed. Without this fallback, a link that has not
#      materialised yet becomes a false negative, which is what #249's retry
#      loop exists to prevent.
#
# select_from_json <json> <allowed_json> <issue_number> <repo> [<above>] → the
# selected PR object (or {}). <above>, when given, excludes PR numbers at or
# below it (#1102).
select_from_json() {
  local above="${5:-0}"
  above=$(( 10#$above ))
  printf '%s' "$1" \
    | jq -c --argjson allow "$2" --arg issue "$3" --arg repo "$4" --argjson above "$above" \
        --arg skip_forks "${SKIP_FORK_PRS:-}" '
      def norm: (. // "") | sub("^app/"; "") | sub("\\[bot\\]$"; "");
      def closes_issue($n; $r):
        ((.closingIssuesReferences // [])
           | any(.number == ($n | tonumber)
                 and ((.repository.owner.login + "/" + .repository.name) == $r)))
        or ((.body // "")
              | test("(?i)\\b(close[sd]?|fix(es|ed)?|resolve[sd]?)\\s+#" + $n + "\\b"));
      ($allow | map(norm)) as $a
      | [ .[]
          | select($skip_forks != "1" or .isCrossRepository == false)
          | select(.number > $above)
          | select(.isDraft == true
                   and ((.author.login | norm) as $au | ($a | index($au)) != null)
                   and closes_issue($issue; $repo)) ]
      | sort_by(-.number) | .[0] // {}'
}

# Build a JSON array of allowed authors to pass into jq.
ALLOWED_JSON="$(printf '%s\n' "$AUTHOR_ALLOWLIST" \
  | awk 'NF > 0' \
  | jq -R . | jq -sc .)"

# --- PR-number mode (#739): one named PR, for agent-review.yml ---------------
# fetch_pr — sets PR_JSON (the PR object, or {}) and FETCH_ERROR (empty, or
# the first line of gh's stderr when the read failed for any reason other than
# "no such PR"). Globals, not stdout: a $(...) subshell would lose FETCH_ERROR.
fetch_pr() {
  PR_JSON='{}'
  FETCH_ERROR=''
  if [[ -n "${PIPELINE_PR_JSON:-}" ]]; then
    PR_JSON="$PIPELINE_PR_JSON"
    return
  fi
  local err_file
  err_file="$(mktemp)"
  if PR_JSON="$(gh pr view "$PR_NUMBER" --repo "$REPO" \
      --json number,state,isDraft,isCrossRepository,headRefOid,headRefName,author,body,closingIssuesReferences \
      2>"$err_file")"; then
    rm -f "$err_file"
    return
  fi
  PR_JSON='{}'
  if ! grep -q 'Could not resolve to a PullRequest' "$err_file"; then
    FETCH_ERROR="$(head -n1 "$err_file" | tr -d '\r')"
    FETCH_ERROR="${FETCH_ERROR:-gh pr view failed}"
  fi
  rm -f "$err_file"
}

# pr_refusal <pr-json> -> why the PR is refused before the allowlist, or "".
# The fork check comes first: an allowlisted author name says nothing about
# where the head branch lives.
pr_refusal() {
  printf '%s' "$1" | jq -r '
    if (.number // null) == null then "PR not found"
    elif .isCrossRepository != false then "PR is from a fork"
    elif .state != "OPEN" then "PR is not open"
    elif .isDraft != true then "PR is not a draft"
    else "" end'
}

# issue_of_pr <pr-json> <repo> -> the one issue the PR closes in <repo>, or "".
# Same two signals as closes_issue above, in the same order.
issue_of_pr() {
  printf '%s' "$1" | jq -r --arg repo "$2" '
    ([(.closingIssuesReferences // [])[]
        | select((.repository.owner.login + "/" + .repository.name) == $repo)
        | .number] | unique) as $refs
    | (if ($refs | length) > 0 then $refs
       else [(.body // "")
             | scan("(?i)\\b(?:close[sd]?|fix(?:es|ed)?|resolve[sd]?)\\s+#([0-9]+)\\b")
             | .[0] | tonumber] | unique
       end)
    | if length == 1 then (.[0] | tostring) else "" end'
}

select_by_pr() {
  local reason=''
  fetch_pr
  if [[ -n "$FETCH_ERROR" ]]; then
    reason="could not read PR #$PR_NUMBER: $FETCH_ERROR"
  else
    reason="$(pr_refusal "$PR_JSON")"
  fi
  if [[ -z "$reason" ]]; then
    ISSUE_NUMBER="$(issue_of_pr "$PR_JSON" "$REPO")"
    [[ -n "$ISSUE_NUMBER" ]] || reason="PR does not close exactly one issue in $REPO"
  fi
  SELECTED='{}'
  if [[ -z "$reason" ]]; then
    SELECTED="$(select_from_json "[$PR_JSON]" "$ALLOWED_JSON" "$ISSUE_NUMBER" "$REPO")"
    [[ -n "$(printf '%s' "$SELECTED" | jq -r '.number // ""')" ]] \
      || reason='PR author is not in the pipeline author allowlist'
  fi
  REASON="$reason"
}

REASON=''
LOOKUP_FAILED=''
PRS_JSON_SEEN=''
if [[ -n "$PR_NUMBER" ]]; then
  select_by_pr
elif [[ -n "${PIPELINE_PRS_JSON:-}" ]]; then
  # Explicit static seam — used by every non-retry test. No retry: a caller
  # that already knows the exact JSON to return doesn't want the loop.
  PRS_JSON_SEEN="$PIPELINE_PRS_JSON"
  SELECTED="$(select_from_json "$PIPELINE_PRS_JSON" "$ALLOWED_JSON" "$ISSUE_NUMBER" "$REPO" "$PR_NUMBER_ABOVE")"
else
  attempt=1
  SELECTED='{}'
  while :; do
    LOOKUP_FAILED=''
    PRS_JSON="$(fetch_prs)" || { PRS_JSON='[]'; LOOKUP_FAILED=true; }
    PRS_JSON_SEEN="$PRS_JSON"
    SELECTED="$(select_from_json "$PRS_JSON" "$ALLOWED_JSON" "$ISSUE_NUMBER" "$REPO" "$PR_NUMBER_ABOVE")"
    [[ "$(printf '%s' "$SELECTED" | jq -r '.number // ""')" ]] && break
    (( attempt >= FIND_PR_RETRY_MAX )) && break
    "$FIND_PR_RETRY_SLEEP_CMD" "$(( FIND_PR_RETRY_BASE_SLEEP * attempt ))"
    attempt=$(( attempt + 1 ))
  done
fi
if [[ -z "$PR_NUMBER" && -n "$PR_NUMBER_ABOVE" \
      && -z "$(printf '%s' "$SELECTED" | jq -r '.number // ""')" ]]; then
  ignored="$(select_from_json "$PRS_JSON_SEEN" "$ALLOWED_JSON" "$ISSUE_NUMBER" "$REPO")"
  ignored_number="$(printf '%s' "$ignored" | jq -r '.number // ""')"
  if [[ -n "$ignored_number" ]]; then
    printf '::warning title=Older pull request ignored::PR %s closes issue %s but was opened before this run, so it does not hold this run'"'"'s work.\n' \
      "$ignored_number" "$ISSUE_NUMBER" >&2
  fi
fi
ISSUE_NUMBER="${ISSUE_NUMBER:-}"
pr_number="$(printf '%s' "$SELECTED" | jq -r '.number // ""')"
head_sha="$(printf '%s' "$SELECTED" | jq -r '.headRefOid // ""')"
head_ref="$(printf '%s' "$SELECTED" | jq -r '.headRefName // ""')"

if [[ -n "$pr_number" ]]; then
  found=true
else
  found=false
fi

printf 'found=%s pr-number=%s head-sha=%s head-ref=%s issue-number=%s reason=%s\n' \
  "$found" "$pr_number" "$head_sha" "$head_ref" "$ISSUE_NUMBER" "$REASON"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    printf 'found=%s\n'     "$found"
    printf 'pr-number=%s\n' "$pr_number"
    printf 'head-sha=%s\n'  "$head_sha"
    printf 'head-ref=%s\n'  "$head_ref"
    printf 'issue-number=%s\n' "$ISSUE_NUMBER"
    printf 'reason=%s\n'       "$REASON"
    if [[ -n "$LOOKUP_FAILED" ]]; then printf 'lookup-failed=true\n'; fi
  } >> "$GITHUB_OUTPUT"
fi
