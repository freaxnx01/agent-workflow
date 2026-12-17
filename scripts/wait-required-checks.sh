#!/usr/bin/env bash
#
# wait-required-checks.sh — Wait, bounded, for a PR's required status checks
# to reach a terminal state before the merge envelope reads them.
#
# Gate 5 of check-merge-envelope.sh treats a pending required check as failing
# (ADR-002 §2.5). On a consumer whose required check runs longer than
# implement + review (game-rhyflitzer: `tests` ~20 min, review done ~7 min
# after the PR opens), every approve reached gate 5 with the check pending, so
# the envelope never merged anything.
#
# Why not `gh pr checks --required --watch`: it only sees required checks that
# have already reported. A required job that `needs:` other jobs (rhyflitzer's
# `tests` aggregates the browser shards) has no check run at all until those
# finish, so `--watch` returned at once with nothing to wait for. This script
# takes the required context NAMES from the base branch (classic protection and
# rulesets) and waits until each one is present and completed on the PR head.
#
# NEVER BLOCKS AND NEVER DECIDES. Exit is 0 on every path except a usage error;
# the workflow step also carries continue-on-error. The envelope runs its own
# live query afterwards, so a red check stays red and a timeout still fails
# gate 5 exactly as without this wait. It returns early once a required check
# has failed: waiting longer cannot turn that green.
#
# Required environment variables:
#   PR_NUMBER      The pull request to wait on.
#   REPO           owner/repo. Default: $GITHUB_REPOSITORY.
#
# Optional environment variables:
#   WAIT_TIMEOUT   Seconds to wait at most. Default 3000 (50 min). 0 = probe once.
#   POLL_INTERVAL  Seconds between polls. Default 30. Tests set 0.
#   GITHUB_OUTPUT  When set, the output key is appended to it.
#
# Output (stdout, and $GITHUB_OUTPUT when set):
#   checks-wait=pass|fail|timeout|none|unknown
#     pass     every required check completed without failing
#     fail     a required check completed with a failing conclusion
#     timeout  WAIT_TIMEOUT elapsed with a required check missing or running
#     none     the base branch has no required checks
#     unknown  the PR's base branch could not be read
#
# Exit codes:
#   0   wait finished (any result above)
#   2   required env missing
set -euo pipefail
IFS=$'\n\t'

REPO="${REPO:-${GITHUB_REPOSITORY:-}}"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-3000}"
POLL_INTERVAL="${POLL_INTERVAL:-30}"

require_env() {
  if [[ -z "${PR_NUMBER:-}" ]]; then
    printf 'error: PR_NUMBER must be set\n' >&2; exit 2
  fi
  if [[ -z "$REPO" ]]; then
    printf 'error: REPO (or GITHUB_REPOSITORY) must be set\n' >&2; exit 2
  fi
}

emit() {
  printf 'checks-wait=%s\n' "$1"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'checks-wait=%s\n' "$1" >> "$GITHUB_OUTPUT"
  fi
}

base_branch() {
  gh pr view "$PR_NUMBER" --repo "$REPO" --json baseRefName \
    --jq '.baseRefName' 2>/dev/null || true
}

# Union of the classic branch protection contexts and any ruleset's. Both
# endpoints are readable without admin rights. A failing call contributes
# nothing; if both fail the result is "none" and the envelope decides alone.
required_contexts() {
  local base="$1"
  {
    gh api "repos/$REPO/rules/branches/$base" --jq \
      '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context' \
      2>/dev/null || true
    gh api "repos/$REPO/branches/$base" \
      --jq '.protection.required_status_checks.contexts[]?' 2>/dev/null || true
  } | sed '/^[[:space:]]*$/d' | sort -u
}

# One line per check on the PR head: name<TAB>status<TAB>conclusion, with a
# commit status mapped onto the check-run vocabulary.
rollup_lines() {
  gh pr view "$PR_NUMBER" --repo "$REPO" --json statusCheckRollup --jq '
    .statusCheckRollup[]
    | if .__typename == "StatusContext"
      then [.context, (if (.state == "PENDING" or .state == "EXPECTED") then "PENDING" else "COMPLETED" end), .state]
      else [.name, .status, (.conclusion // "")] end
    | @tsv' 2>/dev/null || true
}

is_failing_conclusion() {
  case "$1" in
    SUCCESS|NEUTRAL|SKIPPED) return 1 ;;
    *) return 0 ;;
  esac
}

# Prints pass|fail|pending for the required contexts against one rollup.
classify() {
  local rollup="$1"; shift
  local context name status conclusion seen result=pass
  for context in "$@"; do
    seen=false
    while IFS=$'\t' read -r name status conclusion; do
      [[ "$name" == "$context" ]] || continue
      seen=true
      if [[ "$status" != COMPLETED ]]; then result=pending; continue; fi
      if is_failing_conclusion "$conclusion"; then printf 'fail'; return; fi
    done <<< "$rollup"
    [[ "$seen" == true ]] || result=pending
  done
  printf '%s' "$result"
}

wait_for() {
  local deadline state
  deadline=$(( $(date +%s) + WAIT_TIMEOUT ))
  while :; do
    state="$(classify "$(rollup_lines)" "$@")"
    if [[ "$state" != pending ]]; then printf '%s' "$state"; return; fi
    if (( $(date +%s) >= deadline )); then printf 'timeout'; return; fi
    sleep "$POLL_INTERVAL"
  done
}

main() {
  require_env
  local base
  base="$(base_branch | tr -d '[:space:]')"
  if [[ -z "$base" ]]; then
    printf 'could not read the base branch of PR #%s; not waiting\n' "$PR_NUMBER" >&2
    emit unknown; return
  fi
  local -a contexts
  mapfile -t contexts < <(required_contexts "$base")
  if (( ${#contexts[@]} == 0 )); then
    printf 'no required checks on %s; not waiting\n' "$base" >&2
    emit none; return
  fi
  printf 'waiting up to %ss for required checks on PR #%s: %s\n' \
    "$WAIT_TIMEOUT" "$PR_NUMBER" "$(IFS=' '; printf '%s' "${contexts[*]}")" >&2
  emit "$(wait_for "${contexts[@]}")"
}

main
