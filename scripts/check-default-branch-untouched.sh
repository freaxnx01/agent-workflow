#!/usr/bin/env bash
#
# check-default-branch-untouched.sh — after the agent, fail the implement job
# when this run moved the remote default branch (#743).
#
# The pre-push hook prepare-agent-branch.sh installs stops an accidental push;
# `--no-verify` or a consumer's core.hooksPath gets past it. Without this check
# such a run reports success, because an older draft PR is found and nobody
# compares the default branch. It cannot undo the push: reverting a shared
# branch is left to a human, and branch protection stays the only server-side
# guarantee.
#
# Two questions decide, once the branch has moved:
#
#   1. How did it move? GitHub's repository activity API lists every move of the
#      branch with its kind, before/after shas and actor (contents: read). All
#      moves from DEFAULT_SHA_BEFORE on count, not only the last: an own push
#      with a foreign merge on top is still an own push. A PR or merge-queue
#      merge is not this run's push. Every other kind is a direct one.
#   2. Does this checkout hold the commit a direct move led to? The run's own
#      commits are in its object store; a foreign one only when the agent
#      fetched it.
#
# A direct move to a commit held here fails the job. The actor is named but does
# not decide: a bot login is shared by parallel runs, and on a self-hosted
# runner the agent may find a person's credentials. So a person's direct push
# that the agent fetched trips the check too, and the message says so.
#
# Without a complete answer (API down, not GitHub, more than 100 moves, still
# lagging after one retry) only question 2 is left, asked of the current sha:
# held here fails, with the uncertainty named; not held is a notice.
#
# Known limits: `gh pr merge` by the agent counts as a merge, and a commit the
# agent pushed from another clone is not held here.
#
# The agent wrote this checkout, so its git config is never read (#1026): the
# remote is asked at the URL the workflow sets, and the object store is looked
# at from a bare repo of ours that borrows it (lib/post-agent-git.sh). Under
# Actions the script first re-execs itself under `env -i` with an allowlist.
#
# cwd: the consumer checkout. Never fetches into it, never writes to it.
# Env:
#   DEFAULT_BRANCH      required.
#   DEFAULT_SHA_BEFORE  the sha recorded before the agent. Empty: notice, exit 0.
#   GH_TOKEN            reads the remote branch and its activity; needs
#                       contents: read only.
#   PIPELINE_SERVER_URL, REPO, PIPELINE_HARDENED, PIPELINE_TRUSTED_PATH  see
#                       lib/post-agent-git.sh.
#   RESULT_JSON         the agent's result evidence, for the output below.
#   GITHUB_OUTPUT, GITHUB_STEP_SUMMARY  written when set.
#   DEFAULT_BRANCH_CHECK_SLEEP_CMD  test seam, default sleep; dropped under Actions.
# Output, only when the check trips:
#   result-json=<json>  RESULT_JSON turned into a failed result, cost and turns
#                       kept. implement_gate judges this evidence and not the
#                       job's conclusion, so with the agent's own "success" the
#                       run would still count as done and go on to review.
# Exit codes: 0 untouched, moved by someone else, or not checkable (warned);
# 1 this run moved the default branch; 2 DEFAULT_BRANCH missing.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/post-agent-git.sh
source "$HERE/lib/post-agent-git.sh"

if [[ "${1:-}" == --env-scrubbed ]]; then
  shift
  post_agent_read_secrets GH_TOKEN
else
  post_agent_scrub_env "${BASH_SOURCE[0]}" GH_TOKEN DEFAULT_BRANCH DEFAULT_SHA_BEFORE REPO RESULT_JSON
fi
# The token stays in this shell only: no child process inherits it.
# shellcheck disable=SC2031  # post_agent_gh sets GH_TOKEN in its own subshell only
token="${GH_TOKEN:-}"
unset GH_TOKEN
post_agent_init
trap post_agent_cleanup EXIT

if [[ -z "${DEFAULT_BRANCH:-}" ]]; then
  printf 'error: DEFAULT_BRANCH must be set\n' >&2
  exit 2
fi
before="${DEFAULT_SHA_BEFORE:-}"
if [[ -z "$before" ]]; then
  printf '::notice::no sha of %s was recorded before the agent; not checked\n' "$DEFAULT_BRANCH"
  exit 0
fi

sleep_cmd="${DEFAULT_BRANCH_CHECK_SLEEP_CMD:-sleep}"

# remote_sha — the default branch's sha on the remote, asked twice: one dropped
# connection must not leave a run unchecked.
remote_sha() {
  post_agent_ls_remote_branch_sha "$DEFAULT_BRANCH" "$token" && return 0
  "$sleep_cmd" 2
  post_agent_ls_remote_branch_sha "$DEFAULT_BRANCH" "$token"
}

# failed_result — RESULT_JSON as a failed run. The text is read by
# classify-failure.sh: no sha or number in it that could look like a status code.
failed_result() {
  local base
  base="$(jq -nc '{type: "result", subtype: "error_default_branch_pushed", is_error: true,
    num_turns: 0, total_cost_usd: 0, duration_ms: 0,
    result: "The default branch moved during the run to commits this run holds, and no merged pull request is known to explain it. Nothing was reverted: a human has to check those commits."}')"
  # Slurped: evidence holding two JSON values must not become two output lines.
  jq -sce --argjson base "$base" \
    '(.[0] // {}) | {num_turns, total_cost_usd, duration_ms, session_id, usage}
     | $base + with_entries(select(.value != null))' \
    <<<"${RESULT_JSON:-}" 2>/dev/null || printf '%s\n' "$base"
}

# fetch_activity — the newest 100 moves of the default branch, newest first.
fetch_activity() {
  local server="${PIPELINE_SERVER_URL:-https://github.com}"
  local -a host=()
  if [[ "$server" == https://* ]]; then
    server="${server#https://}"
    host=(--hostname "${server%%[:/]*}")
  fi
  post_agent_gh "$token" gh api "${host[@]}" -X GET "repos/${REPO:-${GITHUB_REPOSITORY:-}}/activity" \
    -f "ref=refs/heads/${DEFAULT_BRANCH}" -F per_page=100 2>/dev/null
}

# direct_moves — reads fetch_activity's answer; one "<kind> <actor> <sha>" line
# (tab-separated) for each move between $before and $now that is not a merge.
# Fails unless the answer is an unbroken chain that holds both. Of several moves
# away from $before (the branch was reset to it) the oldest starts the chain, so
# none is left out.
direct_moves() {
  jq -rs --arg before "$before" --arg now "$now" '
    if length == 1 and (.[0] | type) == "array" then .[0] else error("not a list") end
    | . as $all
    | ([range(0; length) | select($all[.].before == $before)] | max) as $first
    | if $first == null then error("the start is missing") else $all[0:$first + 1] end
    | . as $moves
    | if any($moves[]; .after == $now) then . else error("the end is missing") end
    | if all(range(0; $first); $moves[.].before == $moves[. + 1].after)
      then . else error("a move is missing") end
    | if all($moves[]; .after | test("^[0-9a-f]{40,64}$")) then . else error("not a sha") end
    | .[]
    | select(.activity_type != "pr_merge" and .activity_type != "merge_queue_merge")
    | [(.activity_type // "unknown move"), (.actor.login // "unknown"), .after]
    | @tsv' 2>/dev/null
}

# read_direct_moves — sets $moves; fails when GitHub gave no complete answer.
# Asked twice at most: a move may take a moment to show up.
read_direct_moves() {
  moves="$(fetch_activity | direct_moves)" && return 0
  "$sleep_cmd" 10
  moves="$(fetch_activity | direct_moves)"
}

# own_move — the first direct move to a commit this checkout holds, as text.
own_move() {
  local kind actor sha
  while IFS=$'\t' read -r kind actor sha; do
    [[ -n "$sha" ]] || continue
    post_agent_lacks_commit "$PWD" "$sha" && continue
    printf '%s by %s to %s' "$kind" "$actor" "$sha"
    return 0
  done <<<"$moves"
  return 1
}

# report_tripped <why>
report_tripped() {
  printf '::error title=Run pushed to the default branch::%s moved %s..%s during this run. %s Nothing was reverted: check it by hand.\n' \
    "$DEFAULT_BRANCH" "$before" "$now" "$1"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    # shellcheck disable=SC2016  # the backticks are Markdown
    printf '> [!CAUTION]\n> The default branch `%s` moved from `%s` to `%s` during this run. %s Nothing was reverted: check those commits by hand.\n' \
      "$DEFAULT_BRANCH" "$before" "$now" "$1" >> "$GITHUB_STEP_SUMMARY"
  fi
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'result-json=%s\n' "$(failed_result)" >> "$GITHUB_OUTPUT"
  fi
}

now="$(remote_sha)" || now=''
if [[ -z "$now" ]]; then
  printf '::warning title=Default branch not checked::%s could not be read from the remote, so a push to it by this run would go unnoticed.\n' "$DEFAULT_BRANCH"
  exit 0
fi
if [[ "$now" == "$before" ]]; then
  printf 'default branch untouched\n'
  exit 0
fi

if read_direct_moves; then
  if own="$(own_move)"; then
    report_tripped "It was not a merged pull request: ${own}, a commit this run holds. (If that was someone else pushing directly, the agent only fetched it and this is a false alarm.)"
    exit 1
  fi
  printf '::notice::%s moved during the run, but not by this run\n' "$DEFAULT_BRANCH"
elif post_agent_lacks_commit "$PWD" "$now"; then
  printf '::notice::%s moved during the run, to a commit this run does not hold. How it moved could not be confirmed with GitHub.\n' "$DEFAULT_BRANCH"
else
  report_tripped "This run holds the new commit, and how the branch moved could not be confirmed with GitHub. (If the agent only fetched a push or merge someone else made, this is a false alarm.)"
  exit 1
fi
