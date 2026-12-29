#!/usr/bin/env bash
#
# enrich-resume.sh — sourced, not executed. Decides whether /enrich may resume an
# earlier run's draft (commands/enrich.md, Step 2.6; #455).
#   enrich_basis <issue>                       fingerprint of what the issue asks for
#   enrich_resume_route <issue> <branch-sha>   filter: `gh pr list` JSON to a route
#
# One rule: a draft is resumed only if the issue still reads exactly as it did
# when the draft's run read it. That run records the fingerprint in its spec as
#   <!-- enrich-basis: <sha256> -->
# An amendment, a comment, an escalation to a human and a completed run (Step 6
# rewrites the body) all change the fingerprint. Everything unclear, a failed call
# included, is `route=fresh`: redoing work is safe, shipping a stale plan is not.
set -euo pipefail
IFS=$'\n\t'

# enrich_basis <issue> — sha256 over the title, the body, every comment except
# the run's own lock comments, and every time `needs-human` was applied (the event,
# because the label is gone by the time a human re-dispatches). Returns 1, printing
# nothing, if the issue cannot be read.
enrich_basis() {
  local issue="$1" content escalations
  content="$(gh issue view "$issue" --json title,body,comments --jq '
    select((.title // "") != "")
    | [.title, .body, [.comments[].body | select(test(
        "^🔒 Enrichment lock (re-)?acquired at [0-9TZ:-]+( \\(previous lock stale, [^()]* old\\))?\\s*$"
        + "|^🔓 Enrichment lock released at [0-9TZ:-]+( \\(lost race to the lock acquired at [^()]*\\))?\\s*$"
      ) | not)]] | tojson')" || return 1
  [[ -n "$content" ]] || return 1
  escalations="$(gh api "repos/{owner}/{repo}/issues/$issue/events" --paginate --jq '
    .[] | select(.event == "labeled" and .label.name == "needs-human") | .id')" || return 1
  printf '%s\n%s\n' "$content" "$escalations" | sha256sum | cut -d' ' -f1
}

_enrich_fresh() { printf 'route=fresh reason=%s\n' "$1"; }

# enrich_resume_route <issue> <branch-sha> < pr-list-json — prints one of
#   route=plan spec=<path> plan=<path>             resume the branch at Step 5
#   route=spec spec=<path>                         resume the branch at Step 4
#   route=merged pr=<n> spec=<path> plan=<path>    already on main: Step 5.5
#   route=fresh reason=<text>                      start over at Step 3
# <branch-sha> is empty when origin has no draft branch. Always returns 0.
enrich_resume_route() {
  local issue="$1" branch="$2" merged pr='' head='' ref files file basis spec='' plan=''
  merged="$(jq -r '[.[] | select(.state == "MERGED")] | max_by(.mergedAt)
    | if . == null then "none" else "\(.number) \(.headRefOid)" end')" || merged=''
  [[ -n "$merged" ]] || { _enrich_fresh 'the PR list could not be read'; return 0; }
  [[ "$merged" == none ]] || { pr="${merged%% *}"; head="${merged##* }"; }

  # A branch still at the merged PR's head is that PR's leftover, not a draft.
  if [[ -n "$branch" && "$branch" != "$head" ]]; then
    pr='' ref="$branch"
    files="$(git diff --name-only --diff-filter=d "origin/main...$ref")" \
      || { _enrich_fresh 'the draft branch could not be read'; return 0; }
  elif [[ -n "$pr" ]]; then
    ref=origin/main
    files="$(gh pr diff "$pr" --name-only)" \
      || { _enrich_fresh "the files of PR $pr could not be read"; return 0; }
  else
    _enrich_fresh 'no earlier draft'; return 0
  fi

  basis="$(enrich_basis "$issue")" || { _enrich_fresh 'the issue could not be read'; return 0; }
  while IFS= read -r file; do
    [[ "$file" == *.md ]] || continue
    if git show "$ref:$file" 2>/dev/null | grep -cxF -- "<!-- enrich-basis: $basis -->" >/dev/null; then
      [[ -z "$spec" ]] || { _enrich_fresh 'more than one matching spec'; return 0; }
      spec="$file"
    elif git show "$ref:$file" 2>/dev/null | grep -cE '^#{2,3} Task [0-9]+' >/dev/null; then
      [[ -z "$plan" ]] || { _enrich_fresh 'more than one plan'; return 0; }
      plan="$file"
    fi
  done <<< "$files"

  if [[ -z "$spec" ]]; then
    _enrich_fresh 'the issue changed since the draft, or the draft does not say what it was based on'
  elif [[ -n "$pr" && -n "$plan" ]]; then
    printf 'route=merged pr=%s spec=%s plan=%s\n' "$pr" "$spec" "$plan"
  elif [[ -n "$pr" ]]; then
    _enrich_fresh "PR $pr has no plan"
  elif [[ -n "$plan" ]]; then
    printf 'route=plan spec=%s plan=%s\n' "$spec" "$plan"
  else
    printf 'route=spec spec=%s\n' "$spec"
  fi
}
