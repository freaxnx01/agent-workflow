#!/usr/bin/env bash
#
# verify-or-recover-pr.sh — after an implement run, ensure a draft PR exists
# for the issue. If the run looked successful but no PR was opened (e.g. a
# `gh pr create` secondary-rate-limit race, issue #100), recover by opening
# the PR for the agent's pushed branch. Reports whether a PR is now present
# so post-run-report.sh can pick ai:done vs ai:failed accurately.
#
# If the run exited cleanly but never committed, the work is still sitting
# uncommitted in the workspace. That is the largest measured failure mode
# ("run completed but no PR was opened" — 24 of 48 failures across the fleet),
# and bailing there threw the work away. Salvage commits and pushes it to a
# dedicated branch so the run ends in a reviewable draft PR instead. Salvage is
# deliberately scoped to the clean-exit case; a genuine agent error
# (IS_ERROR=true) is still owned by the existing handling.
#
# Required env: ISSUE_NUMBER. Optional: REPO (default $GITHUB_REPOSITORY),
# DEFAULT_BRANCH, IS_ERROR (default false), GH_TOKEN/ambient, GIT_PUSH_TOKEN
# (#1026: the App token minted after the agent, for the remote-branch probe and
# the salvage push. Empty: both run in the checkout with the header checkout
# persisted, as before #1026), PIPELINE_SERVER_URL (the trusted remote),
# PR_NUMBER_ABOVE (#1102: prepare-agent-branch.sh's pr-baseline output —
# passed through to find-pipeline-pr.sh's step 2 lookup so a run on a fresh
# branch does not report a PR that predates it; empty means any PR counts. The
# same holds for a PR `gh pr create` says already exists for the branch).
#
# #1026 hardening: the agent wrote this checkout's .git/config and attributes,
# so no git command that runs in it ever has a token in its environment. Both
# tokens are read into shell variables and unset before anything runs. The
# probe and the push with GIT_PUSH_TOKEN go through lib/post-agent-git.sh (a
# bare repo the pipeline configured, an explicit https URL); every gh call runs
# in that lib's sandbox (cwd, GIT_DIR, GH_CONFIG_DIR). Under Actions the script
# first re-execs itself under `env -i` with an allowlist that drops the seams.
# Seams (tests): PIPELINE_PRS_JSON, BRANCH, BRANCH_REMOTE_EXISTS, BRANCH_AHEAD,
#                WORKTREE_DIRTY, SALVAGE_APPLY.
#
# SALVAGE_APPLY gates the git writes and defaults to ON ONLY inside GitHub
# Actions ($GITHUB_ACTIONS == true). Salvage commits, branches and pushes — on a
# developer machine that is someone's working tree, not a disposable runner
# checkout. Defaulting it on everywhere meant a single unpinned test run
# committed and pushed a real branch out of this repo. Set SALVAGE_APPLY=1
# explicitly to force it elsewhere.
#
# Output: found=<bool> pr-present=<bool> recovered=<bool> salvaged=<bool>
#         pr-number=<n|empty>
# Exit: 0 success; 2 required env missing.
set -euo pipefail
IFS=$'\n\t'

# The forge PR verb (#253).
_VRP_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/detect-forge.sh
source "$_VRP_HERE/lib/detect-forge.sh"
# shellcheck source=scripts/lib/forge.sh
source "$_VRP_HERE/lib/forge.sh"

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/gh-retry.sh disable=SC1091  # hook runs without -x; SC1091 is conventionally suppressed
source "$HERE/lib/gh-retry.sh"
# shellcheck source=scripts/lib/post-agent-git.sh
source "$HERE/lib/post-agent-git.sh"

if [[ "${1:-}" == --env-scrubbed ]]; then
  shift
  post_agent_read_secrets GH_TOKEN,GIT_PUSH_TOKEN
else
  post_agent_scrub_env "${BASH_SOURCE[0]}" GH_TOKEN,GIT_PUSH_TOKEN ISSUE_NUMBER REPO \
    DEFAULT_BRANCH IS_ERROR AUTHOR_ALLOWLIST SALVAGE_APPLY PR_NUMBER_ABOVE
fi

if [[ -z "${ISSUE_NUMBER:-}" ]]; then
  printf 'error: ISSUE_NUMBER must be set\n' >&2
  exit 2
fi
# #1026: no child process inherits either token; gh and the trusted push get
# them explicitly.
# shellcheck disable=SC2031  # post_agent_gh sets GH_TOKEN in its own subshell only
gh_token="${GH_TOKEN:-}"
push_token="${GIT_PUSH_TOKEN:-}"
unset GH_TOKEN GIT_PUSH_TOKEN
post_agent_init
trap post_agent_cleanup EXIT
(git_fresh_auth_export "$push_token")
REPO="${REPO:-${GITHUB_REPOSITORY:-}}"
IS_ERROR="${IS_ERROR:-false}"

# The PR number, once known. A global rather than a fifth positional parameter:
# emit() has nine call sites and widening its signature would mean editing all
# of them. Empty whenever there is no PR — never stale (#364).
PR_NUMBER_OUT=''

emit() {
  local salvaged="${4:-false}"
  printf 'found=%s pr-present=%s recovered=%s salvaged=%s pr-number=%s\n' \
    "$1" "$2" "$3" "$salvaged" "$PR_NUMBER_OUT"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    {
      printf 'found=%s\n' "$1"
      printf 'pr-present=%s\n' "$2"
      printf 'recovered=%s\n' "$3"
      printf 'salvaged=%s\n' "$salvaged"
      printf 'pr-number=%s\n' "$PR_NUMBER_OUT"
    } >> "$GITHUB_OUTPUT"
  fi
}

# existing_pr_counts <gh output> — may the PR that `gh pr create` says already
# exists be reported as this run's? With a baseline only when its number is
# known and higher (#1102): the agent may have pushed to a refused PR's branch.
# Sets PR_NUMBER_OUT then. Without a baseline any PR counts, as before.
existing_pr_counts() {
  [[ -n "${PR_NUMBER_ABOVE:-}" ]] || return 0
  local number
  number="$(sed -n 's#.*/pull/\([0-9][0-9]*\).*#\1#p' <<< "$1" | tail -1)"
  if [[ -n "$number" ]] && (( 10#$number > 10#$PR_NUMBER_ABOVE )); then
    PR_NUMBER_OUT="$number"
    return 0
  fi
  printf '::warning title=Older pull request ignored::PR %s already exists for the branch of this run but is not known to be opened by it, so it is not reported.\n' \
    "${number:-(unknown number)}" >&2
  return 1
}

# Open the draft PR for $1 (head branch) with body $2. Echoes nothing; returns
# the classification via the global PR_CREATE_RESULT: created | exists | failed.
open_draft_pr() {
  local head="$1" body="$2" out ec=0
  set +x
  # forge_pr_create_draft echoes the PR NUMBER, not a URL: each forge reports a
  # created PR differently and normalising that is the adapter's job, not this
  # script's. The regex guard below still matters -- on the `exists` and
  # `failed` paths $out is an error message, not a number.
  out="$(post_agent_gh "$gh_token" with_backoff \
    forge_pr_create_draft "$head" "$default_branch" \
      "Implement #${ISSUE_NUMBER}" "$body" "$ISSUE_NUMBER" 2>&1)" || ec=$?
  if [[ "$ec" -eq 0 ]]; then
    PR_CREATE_RESULT=created
    PR_NUMBER_OUT="$(printf '%s' "$out" | tr -d '[:space:]')"
    [[ "$PR_NUMBER_OUT" =~ ^[0-9]+$ ]] || PR_NUMBER_OUT=''
  elif grep -qi 'already exists' <<< "$out"; then
    PR_CREATE_RESULT=exists
    existing_pr_counts "$out" || PR_CREATE_RESULT=failed
  else
    PR_CREATE_RESULT=failed
  fi
}

# 1. Genuine agent failure — existing handling owns it.
if [[ "$IS_ERROR" == "true" ]]; then
  emit false false false
  exit 0
fi

# 2. Does a pipeline PR already exist?
pr_out="$(post_agent_gh "$gh_token" env ISSUE_NUMBER="$ISSUE_NUMBER" REPO="$REPO" \
  PIPELINE_PRS_JSON="${PIPELINE_PRS_JSON:-}" PR_NUMBER_ABOVE="${PR_NUMBER_ABOVE:-}" \
  bash "$HERE/find-pipeline-pr.sh" || printf 'found=false')"
if [[ "$pr_out" == *"found=true"* ]]; then
  # find-pipeline-pr.sh already knows the number; it reports all four fields on
  # a single space-separated line, so match `pr-number=` anywhere on it.
  PR_NUMBER_OUT="$(printf '%s\n' "$pr_out" \
    | sed -n 's/.*[[:space:]]pr-number=\([0-9][0-9]*\).*/\1/p' | head -1)"
  emit true true false
  exit 0
fi

# 3. Recovery eligibility — discover the agent's branch from the live checkout
#    (the workflow leaves HEAD on the branch the agent created and pushed).
# The full ref, stripped by hand: with a tag named like the branch,
# `rev-parse --abbrev-ref` and `symbolic-ref --short` both print heads/<branch>.
head_ref="$(git symbolic-ref -q HEAD 2>/dev/null || printf '')"
[[ "$head_ref" == refs/heads/* ]] && head_ref="${head_ref#refs/heads/}" || head_ref=HEAD
branch="${BRANCH:-$head_ref}"
default_branch="${DEFAULT_BRANCH:-}"

remote_exists() {
  [[ -n "${BRANCH_REMOTE_EXISTS:-}" ]] && { [[ "$BRANCH_REMOTE_EXISTS" == "true" ]]; return; }
  if [[ -n "$push_token" ]]; then
    post_agent_ls_remote_has_branch "$branch" "$push_token" 2>/dev/null
  else
    git ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1
  fi
}
branch_ahead() {
  [[ -n "${BRANCH_AHEAD:-}" ]] && { [[ "$BRANCH_AHEAD" == "true" ]]; return; }
  [[ -n "$default_branch" ]] || return 1
  # Full ref names: a tag named like the branch would otherwise win.
  local n
  n="$(git rev-list --count "refs/remotes/origin/${default_branch}..refs/heads/${branch}" 2>/dev/null || printf 0)"
  (( n > 0 ))
}

worktree_dirty() {
  [[ -n "${WORKTREE_DIRTY:-}" ]] && { [[ "$WORKTREE_DIRTY" == "true" ]]; return; }
  # #835: bubblewrap placeholders left by the sandboxed agent are not work.
  bash "$HERE/exclude-sandbox-placeholders.sh" . >&2
  [[ -n "$(git status --porcelain 2>/dev/null)" ]]
}

# Commit whatever the agent left behind onto a dedicated salvage branch and
# push it. SALVAGE_APPLY=0 skips the writes so Layer-1 tests can drive the
# decision path without a real repo.
salvage_apply_enabled() {
  if [[ -n "${SALVAGE_APPLY:-}" ]]; then
    [[ "$SALVAGE_APPLY" == "1" ]]
    return
  fi
  [[ "${GITHUB_ACTIONS:-}" == "true" ]]
}

salvage_worktree() {
  local head="$1"
  salvage_apply_enabled || {
    printf 'salvage: not applying git writes (set SALVAGE_APPLY=1 to force)\n' >&2
    return 0
  }
  # No token in these commands' environment (#1026): the agent's filters,
  # fsmonitor or gpg.program may still run, but get nothing. Hooks and commit
  # signing are off: the pipeline's own commit needs neither.
  local -a ws=(-c core.hooksPath=/dev/null -c commit.gpgsign=false)
  git "${ws[@]}" checkout -b "$head" >/dev/null 2>&1 \
    || git "${ws[@]}" checkout "$head" >/dev/null 2>&1 || return 1
  bash "$HERE/exclude-sandbox-placeholders.sh" . >&2
  git "${ws[@]}" add -A || return 1
  git "${ws[@]}" -c user.name="${SALVAGE_AUTHOR_NAME:-github-actions[bot]}" \
      -c user.email="${SALVAGE_AUTHOR_EMAIL:-github-actions[bot]@users.noreply.github.com}" \
      commit -m "chore(salvage): uncommitted work from the run on #${ISSUE_NUMBER}" || return 1
  # No -u: setting the upstream writes .git/config, and a .git/config.lock
  # placeholder left by the sandboxed agent (#835) makes git print a lock
  # error after the push. Nothing here reads the upstream.
  if [[ -n "$push_token" ]]; then
    post_agent_push "$PWD" "$head" "$push_token" || return 1
  else
    git push origin "HEAD:refs/heads/$head" || return 1
  fi
}

if [[ -z "$branch" || "$branch" == "HEAD" || "$branch" == "$default_branch" ]] \
   || ! remote_exists || ! branch_ahead; then
  # The branch is unusable, but the run may still have left work behind.
  if ! worktree_dirty; then
    emit false false false false
    exit 0
  fi

  salvage_branch="salvage/issue-${ISSUE_NUMBER}"
  if ! salvage_worktree "$salvage_branch"; then
    emit false false false false
    exit 0
  fi

  open_draft_pr "$salvage_branch" \
    "Salvaged by pipeline: the run finished without opening a PR, so its uncommitted work was committed here for review. Closes #${ISSUE_NUMBER}."
  case "$PR_CREATE_RESULT" in
    created) emit false true true true ;;
    exists)  emit false true false false ;;
    *)       emit false false false false ;;
  esac
  exit 0
fi

# 4. Recover — open the draft PR with retry/backoff.
open_draft_pr "$branch" "Recovered by pipeline. Closes #${ISSUE_NUMBER}."
case "$PR_CREATE_RESULT" in
  created) emit false true true ;;
  # PR already existed — the search index lagged; treat as present but not recovered.
  exists)  emit false true false ;;
  *)       emit false false false ;;
esac
exit 0
