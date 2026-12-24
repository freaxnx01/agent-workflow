#!/usr/bin/env bash
#
# push-agent-commits.sh — after the agent step, push the commits the agent made
# but could not push, with a freshly minted App token (#1026).
#
# The App token minted at job start lives one hour. An agent step that runs
# longer loses `git push`; the prompt tells it to keep committing locally, and
# this step pushes those commits to the agent's own branch. It runs before
# `Verify or recover PR` and whatever that script decides, so commits reach the
# branch of a draft PR that already exists, and a branch the agent never pushed
# is created so verify can open the PR. It does not read the result file, so a
# run that hit its wall-clock timeout is pushed too.
#
# Never force-pushes (a diverged remote branch fails and is reported), never
# pushes the default branch or a detached HEAD, never writes .git/config.
#
# The token never reaches git in the agent's checkout: the agent wrote its
# .git/config and could name a program there (core.sshCommand, an ext:: URL,
# a credential helper ...) that git would run with the token in its
# environment. With a token, the commits are fetched out of the checkout with
# no token and pushed from a bare repo the pipeline configured, to the URL
# built from PIPELINE_SERVER_URL and REPO (lib/post-agent-git.sh). Under
# Actions the script first re-execs itself under `env -i` with an allowlist.
#
# cwd: the consumer checkout.
# Env:
#   DEFAULT_BRANCH  required — the repo's default branch, never pushed.
#   GIT_PUSH_TOKEN  optional — the fresh App token. Empty: `git push origin`
#                   in the checkout with the header checkout persisted (the
#                   behaviour before #1026; it hands the agent nothing new).
#   PIPELINE_SERVER_URL, REPO  the trusted remote, with a token (see
#                   lib/post-agent-git.sh). PIPELINE_HARDENED, PIPELINE_TRUSTED_PATH
#                   are set by the workflow step.
#   PUSH_APPLY      optional — 1 pushes, 0 only decides. Defaults to on ONLY
#                   inside GitHub Actions (GITHUB_ACTIONS=true), the same rule
#                   as verify-or-recover-pr.sh's SALVAGE_APPLY: on a developer
#                   machine this is someone's working tree.
#   GITHUB_SERVER_URL, GITHUB_OUTPUT  read when set.
# Output: `pushed=<true|failed|dry|none>` on stdout, and in $GITHUB_OUTPUT.
#   true    pushed, or the remote branch was already up to date
#   failed  the push was refused (warned, with git's error)
#   dry     there was something to push, writes are disabled
#   none    nothing to push: default branch, detached HEAD, or no new commits
# Exit codes: 0 in every decided case; 2 DEFAULT_BRANCH missing.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/post-agent-git.sh
source "$HERE/lib/post-agent-git.sh"

if [[ "${1:-}" == --env-scrubbed ]]; then
  shift
  post_agent_read_secrets GIT_PUSH_TOKEN
else
  post_agent_scrub_env "${BASH_SOURCE[0]}" GIT_PUSH_TOKEN DEFAULT_BRANCH REPO PUSH_APPLY
fi
# The token stays in this shell only: no child process inherits it.
push_token="${GIT_PUSH_TOKEN:-}"
unset GIT_PUSH_TOKEN
post_agent_init
trap post_agent_cleanup EXIT

if [[ -z "${DEFAULT_BRANCH:-}" ]]; then
  printf 'error: DEFAULT_BRANCH must be set\n' >&2
  exit 2
fi

emit() {
  printf 'pushed=%s\n' "$1"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'pushed=%s\n' "$1" >> "$GITHUB_OUTPUT"
  fi
}

# warn <message> — one workflow annotation. Escapes what the runner would read
# as the end of the annotation, so a multi-line git error stays in it.
warn() {
  local msg="$1"
  msg="${msg//'%'/'%25'}"
  msg="${msg//$'\r'/'%0D'}"
  msg="${msg//$'\n'/'%0A'}"
  printf '::warning title=Push of the agent commits::%s\n' "$msg"
}

push_apply_enabled() {
  if [[ -n "${PUSH_APPLY:-}" ]]; then
    [[ "$PUSH_APPLY" == "1" ]]
    return
  fi
  [[ "${GITHUB_ACTIONS:-}" == "true" ]]
}

# Commits on HEAD that origin/<default> lacks; empty when that ref is missing.
ahead_count() {
  git rev-list --count "refs/remotes/origin/${DEFAULT_BRANCH}..HEAD" 2>/dev/null || printf ''
}

# The mask line goes out before anything else the step prints. A subshell:
# the exports it makes must not outlive it.
(git_fresh_auth_export "$push_token")

# The full ref, stripped by hand: with a tag named like the branch, both
# `rev-parse --abbrev-ref` and `symbolic-ref --short` print `heads/<branch>`.
# A detached HEAD reads as HEAD.
ref="$(git symbolic-ref -q HEAD 2>/dev/null || printf '')"
branch="${ref#refs/heads/}"
[[ -n "$ref" && "$ref" == refs/heads/* ]] || branch=HEAD
ahead="$(ahead_count)"

if [[ "$branch" == "HEAD" || "$branch" == "$DEFAULT_BRANCH" ]]; then
  if [[ "${ahead:-0}" -gt 0 ]]; then
    where='a detached HEAD'
    [[ "$branch" == "HEAD" ]] || where="the default branch ${DEFAULT_BRANCH}"
    warn "${ahead} commit(s) on ${where} are not pushed: the pipeline only pushes the agent's own branch."
  fi
  emit none
  exit 0
fi

if [[ -z "$ahead" ]]; then
  # No origin/<default> to compare with: do not guess 0 and drop the commits.
  warn "origin/${DEFAULT_BRANCH} is missing, so the commits ahead of it are unknown; pushing ${branch} anyway."
elif (( ahead == 0 )); then
  emit none
  exit 0
fi

if ! push_apply_enabled; then
  printf 'push: not applying git writes (set PUSH_APPLY=1 to force)\n' >&2
  emit dry
  exit 0
fi

# An explicit refspec without `+`, no --force and no -u: -u would write the
# upstream into .git/config (#835 lock placeholder) and nothing reads it.
push_branch() {
  if [[ -n "$push_token" ]]; then
    post_agent_push "$PWD" "$branch" "$push_token"
  else
    git push origin "refs/heads/${branch}:refs/heads/${branch}"
  fi
}

if err="$(push_branch 2>&1)"; then
  emit true
else
  warn "git push of ${branch} failed; its commits stay unpushed: ${err}"
  emit failed
fi
exit 0
