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
# "This run did it" means: the new sha is in the checkout's object store. The
# pipeline fetches nothing between recording DEFAULT_SHA_BEFORE and this check,
# so a commit someone else pushed is not there. Known limits: an agent that
# itself fetched a concurrent foreign push trips the check, and a move through
# the API (`gh pr merge`), or one that someone else already pushed on top of,
# only gets the notice.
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
#   GH_TOKEN            reads the remote branch; needs contents: read only.
#   PIPELINE_SERVER_URL, REPO, PIPELINE_HARDENED, PIPELINE_TRUSTED_PATH  see
#                       lib/post-agent-git.sh.
#   RESULT_JSON         the agent's result evidence, for the output below.
#   GITHUB_OUTPUT, GITHUB_STEP_SUMMARY  written when set.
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

# remote_sha — the default branch's sha on the remote, asked twice: one dropped
# connection must not leave a run unchecked.
remote_sha() {
  post_agent_ls_remote_branch_sha "$DEFAULT_BRANCH" "$token" && return 0
  sleep 2
  post_agent_ls_remote_branch_sha "$DEFAULT_BRANCH" "$token"
}

# failed_result — RESULT_JSON as a failed run. The text is read by
# classify-failure.sh: no sha or number in it that could look like a status code.
failed_result() {
  local base
  base="$(jq -nc '{type: "result", subtype: "error_default_branch_pushed", is_error: true,
    num_turns: 0, total_cost_usd: 0, duration_ms: 0,
    result: "The run pushed commits straight to the default branch, without a pull request or review. They are still there: a human has to check or revert them."}')"
  # Slurped: evidence holding two JSON values must not become two output lines.
  jq -sce --argjson base "$base" \
    '(.[0] // {}) | {num_turns, total_cost_usd, duration_ms, session_id, usage}
     | $base + with_entries(select(.value != null))' \
    <<<"${RESULT_JSON:-}" 2>/dev/null || printf '%s\n' "$base"
}

report_tripped() {
  printf '::error title=Run pushed to the default branch::%s moved %s..%s during this run, to a commit this run holds. It was not reverted: check it by hand.\n' \
    "$DEFAULT_BRANCH" "$before" "$now"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    # shellcheck disable=SC2016  # the backticks are Markdown
    printf '> [!CAUTION]\n> This run moved the default branch `%s` from `%s` to `%s`, without a PR or review. Nothing was reverted: check those commits by hand. (If the agent only fetched a push someone else made during the run, this is a false alarm.)\n' \
      "$DEFAULT_BRANCH" "$before" "$now" >> "$GITHUB_STEP_SUMMARY"
  fi
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'result-json=%s\n' "$(failed_result)" >> "$GITHUB_OUTPUT"
  fi
}

now="$(remote_sha)" || now=''
if [[ -z "$now" ]]; then
  printf '::warning title=Default branch not checked::%s could not be read from the remote, so a push to it by this run would go unnoticed.\n' "$DEFAULT_BRANCH"
elif [[ "$now" == "$before" ]]; then
  printf 'default branch untouched\n'
elif post_agent_lacks_commit "$PWD" "$now"; then
  printf '::notice::%s moved during the run, but not by this run\n' "$DEFAULT_BRANCH"
else
  report_tripped
  exit 1
fi
