#!/usr/bin/env bash
#
# prepare-agent-branch.sh — before any agent step, move HEAD off the default
# branch (#743).
#
# WHY. actions/checkout leaves HEAD on the default branch, and the only thing
# that told the agent to leave it was a line in the prompt. A re-dispatched run
# ignored that line, committed on `main` and pushed it: no PR, no CI, no
# review. So the pipeline picks the branch, not the agent:
#
#   * an open pipeline draft PR for the issue: its head branch, at the remote
#     tip, so a re-dispatch continues the work instead of redoing it;
#   * otherwise a fresh ai/issue-<N>-<run-id> branch. The run id keeps it clear
#     of a branch an earlier, closed attempt left on the remote, where a push
#     would not fast-forward. "Re-run jobs" keeps the run id, so from the second
#     attempt on the attempt number is appended.
#
# It also installs a pre-push hook in .git/hooks (untracked) that refuses the
# default branch. An existing pre-push hook (git-lfs, or one kept on a
# self-hosted runner's checkout) is moved to pre-push.consumer and run after
# ours. With core.hooksPath set git reads no hook from .git/hooks, and
# redirecting it would switch the consumer's own hooks off, so nothing is
# written. The hook only stops accidents: --no-verify, a tool that sets
# core.hooksPath during the run (husky) or replaces the hook gets past it. The
# check after the agent (check-default-branch-untouched.sh) still applies.
# The hook writes nothing and reads no git config: in the Claude sandbox
# .git/config and .git/hooks are read-only.
#
# Runs before the agent, so the checkout and its git config are still trusted.
#
# cwd: the consumer checkout.
# Env:
#   ISSUE_NUMBER      required.
#   DEFAULT_BRANCH    required — the branch the agent must not start on.
#   RUN_ID            default $GITHUB_RUN_ID, else `local`.
#   GITHUB_RUN_ATTEMPT  read when set (see above).
#   REPO, AUTHOR_ALLOWLIST, GH_TOKEN, PIPELINE_PRS_JSON  passed through to
#                     find-pipeline-pr.sh.
# Output, on stdout and in $GITHUB_OUTPUT:
#   branch=<name>       the branch HEAD is on now
#   pr-number=<n>       the PR being continued; empty for a fresh branch
#   default-sha=<sha>   the remote default branch before the agent ran, for
#                       check-default-branch-untouched.sh
# Exit codes: 0 HEAD is on a work branch; 1 it could not leave the default
# branch (the job must not reach the agent); 2 required env missing.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ -z "${ISSUE_NUMBER:-}" || -z "${DEFAULT_BRANCH:-}" ]]; then
  printf 'error: ISSUE_NUMBER and DEFAULT_BRANCH must be set\n' >&2
  exit 2
fi
RUN_ID="${RUN_ID:-${GITHUB_RUN_ID:-local}}"

finder_out="$(mktemp)"
trap 'rm -f "$finder_out"' EXIT

warn() { printf '::warning title=Work branch::%s\n' "$1"; }

emit() {
  printf '%s=%s\n' "$1" "$2"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"; fi
}

finder_field() { sed -n "s/^$1=//p" "$finder_out" | tail -1; }

# find_open_pr — fills $finder_out. PR_NUMBER is dropped: it would switch the
# finder to its named-PR mode.
find_open_pr() {
  env -u PR_NUMBER GITHUB_OUTPUT="$finder_out" bash "$HERE/find-pipeline-pr.sh" >&2 && return 0
  warn "the lookup of an open pipeline PR for issue ${ISSUE_NUMBER} failed; starting on a fresh branch."
  : > "$finder_out"
}

# checkout_pr_branch <ref> — HEAD on <ref> at its remote tip. --no-track: an
# upstream would be written to .git/config, and nothing reads it (#835).
checkout_pr_branch() {
  local ref="$1"
  git check-ref-format --branch "$ref" >/dev/null 2>&1 \
    && git fetch -q --no-tags origin "+refs/heads/${ref}:refs/remotes/origin/${ref}" \
    && git checkout -q --no-track -B "$ref" "refs/remotes/origin/${ref}"
}

checkout_fresh_branch() {
  local name="ai/issue-${ISSUE_NUMBER}-${RUN_ID}"
  if [[ "${GITHUB_RUN_ATTEMPT:-1}" != 1 ]]; then name="${name}-${GITHUB_RUN_ATTEMPT}"; fi
  git checkout -q -B "$name"
}

# remote_default_sha — the default branch's sha on the remote; the checked-out
# one when the remote does not answer.
remote_default_sha() {
  local line
  line="$(git ls-remote origin "refs/heads/${DEFAULT_BRANCH}")" || line=''
  if [[ -n "$line" ]]; then
    printf '%s' "${line%%$'\t'*}"
  else
    git rev-parse -q --verify "refs/remotes/origin/${DEFAULT_BRANCH}" || true
  fi
}

# The line that tells our hook from a consumer's. The workflow's "Remove the
# default-branch pre-push hook" step greps for it too.
HOOK_MARKER='# agent-workflow: default-branch guard'

# hook_text — the pre-push hook, with the default branch baked in.
hook_text() {
  printf '#!/usr/bin/env bash\n%s\n' "$HOOK_MARKER"
  printf 'default_branch=%q\n' "$DEFAULT_BRANCH"
  cat <<'HOOK'
# Written by prepare-agent-branch.sh for this run; refuses pushes to the default
# branch, then hands over to the consumer's own hook, if there is one.
set -euo pipefail
IFS=$'\n\t'
refs="$(cat)"
while IFS= read -r line; do
  # <local-ref> <local-sha> <remote-ref> <remote-sha>, read from the right: the
  # local ref is what the user typed and may hold spaces.
  line="${line% *}"
  if [[ "${line##* }" == "refs/heads/${default_branch}" ]]; then
    printf "pre-push: refusing to push to the default branch '%s' from an ai-implement run -- push your work branch instead\n" \
      "$default_branch" >&2
    exit 1
  fi
done < <(printf '%s\n' "$refs")
consumer_hook="${BASH_SOURCE[0]}.consumer"
[[ -x "$consumer_hook" ]] || exit 0
exec "$consumer_hook" "$@" < <([[ -z "$refs" ]] || printf '%s\n' "$refs")
HOOK
}

# write_hook <path> — keeps a hook that is not ours, then puts ours in place by
# rename, so a symlinked hook is moved and never written through.
write_hook() {
  local hook="$1"
  mkdir -p "$(dirname "$hook")" || return 1
  if [[ -e "$hook" || -L "$hook" ]] && ! grep -qsxF -- "$HOOK_MARKER" "$hook"; then
    mv -f "$hook" "$hook.consumer" || return 1
  fi
  hook_text > "$hook.new" && chmod 755 "$hook.new" && mv -f "$hook.new" "$hook"
}

install_pre_push_hook() {
  if git config --get core.hooksPath >/dev/null; then
    printf '::notice::core.hooksPath is set — default-branch pre-push hook not installed; the post-run tripwire still applies\n'
    return 0
  fi
  write_hook "$(git rev-parse --git-path hooks/pre-push)" \
    || warn 'the default-branch pre-push hook could not be written; the post-run tripwire still applies.'
}

find_open_pr
pr_number="$(finder_field pr-number)"
pr_ref="$(finder_field head-ref)"
if [[ -z "$pr_number" || -z "$pr_ref" ]]; then
  pr_number=''
elif [[ "$pr_ref" == "$DEFAULT_BRANCH" ]]; then
  warn "the head of PR ${pr_number} is the default branch; starting on a fresh branch."
  pr_number=''
elif ! checkout_pr_branch "$pr_ref"; then
  warn "branch ${pr_ref} of PR ${pr_number} could not be checked out; starting on a fresh branch."
  pr_number=''
fi
[[ -n "$pr_number" ]] || checkout_fresh_branch || true

# The one promise of this script, checked on the result and not on the path
# that led here.
head_ref="$(git symbolic-ref -q HEAD || true)"
if [[ "$head_ref" != refs/heads/* || "$head_ref" == "refs/heads/${DEFAULT_BRANCH}" ]]; then
  printf '::error title=Work branch::HEAD could not be moved off the default branch; the agent is not started.\n'
  exit 1
fi

install_pre_push_hook

default_sha="$(remote_default_sha)"
[[ -n "$default_sha" ]] \
  || warn "the sha of ${DEFAULT_BRANCH} is unknown; the check after the agent cannot run."

emit branch "${head_ref#refs/heads/}"
emit pr-number "$pr_number"
emit default-sha "$default_sha"
