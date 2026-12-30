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
#     tip, so a re-dispatch continues the work instead of redoing it. Not when
#     the branch is a fork's, is not at the PR's head commit, tracks
#     .claude-pipeline/ (it would replace the pipeline's scripts) or changes
#     agent startup configuration (the CLI would run it with the model
#     credential): an earlier agent wrote that branch and nobody reviewed it.
#     Not covered: a script that unchanged settings already run as a hook;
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
# A hook left behind refuses nothing in another run (it compares GITHUB_RUN_ID).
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
#                     find-pipeline-pr.sh. REPO and GH_TOKEN also read the
#                     merge base of the PR and the default branch, and the
#                     newest issue/PR number.
# Output, on stdout and in $GITHUB_OUTPUT:
#   branch=<name>       the branch HEAD is on now
#   pr-number=<n>       the PR being continued; empty for a fresh branch
#   default-sha=<sha>   the remote default branch before the agent ran, for
#                       check-default-branch-untouched.sh
#   pr-baseline=<n>     the newest issue/PR number known before the agent ran,
#                       or a refused PR's number if that lookup failed; empty
#                       when a PR is continued or neither number is known
#                       (#1102). Passed as PR_NUMBER_ABOVE to later PR lookups
#                       so none of them picks up a PR that predates this run.
# Exit codes: 0 HEAD is on a work branch; 1 it could not leave the default
# branch, or not restore the work tree after a failed checkout (the job must not
# reach the agent); 2 required env missing.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/gh-retry.sh
source "$HERE/lib/gh-retry.sh"

if [[ -z "${ISSUE_NUMBER:-}" || -z "${DEFAULT_BRANCH:-}" ]]; then
  printf 'error: ISSUE_NUMBER and DEFAULT_BRANCH must be set\n' >&2
  exit 2
fi
RUN_ID="${RUN_ID:-${GITHUB_RUN_ID:-local}}"

finder_out="$(mktemp)"
tree_list="$(mktemp)"
trap 'rm -f "$finder_out" "$tree_list"' EXIT
start_sha="$(git rev-parse --verify 'HEAD^{commit}')"

warn() { printf '::warning title=Work branch::%s\n' "$1"; }

emit() {
  printf '%s=%s\n' "$1" "$2"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"; fi
}

finder_field() { sed -n "s/^$1=//p" "$finder_out" | tail -1; }

# find_open_pr — fills $finder_out. PR_NUMBER is dropped: it would switch the
# finder to its named-PR mode.
find_open_pr() {
  if env -u PR_NUMBER -u PR_NUMBER_ABOVE SKIP_FORK_PRS=1 GITHUB_OUTPUT="$finder_out" bash "$HERE/find-pipeline-pr.sh" >&2 \
    && [[ "$(finder_field lookup-failed)" != true ]]; then
    return 0
  fi
  warn "the lookup of an open pipeline PR for issue ${ISSUE_NUMBER} failed; starting on a fresh branch."
  : > "$finder_out"
}

# --- May this PR branch be checked out? --------------------------------------
# These run in conditions, where set -e is off: every step returns its failure
# explicitly, and a failure means "do not continue the PR".

# plain_path <path> — sets $plain: lower case, without non-ASCII bytes. A
# case-insensitive or Unicode-folding filesystem opens such names as one file.
plain_path() {
  local LC_ALL=C
  plain="${1//[^ -~]/}"
  plain="${plain,,}"
}

is_pipeline_path() { [[ "$1" == .claude-pipeline || "$1" == .claude-pipeline/* ]]; }

# is_startup_config <plain path> — files an agent CLI (Claude Code, OpenCode and
# its Bun runtime) reads or runs before its first turn.
is_startup_config() {
  case "$1" in
    .env.example) return 1 ;;
    .claude | .claude/settings*.json | .claude/hooks | .claude/hooks/*) return 0 ;;
    .mcp.json | opencode.json | opencode.jsonc | .opencode | .opencode/*) return 0 ;;
    bunfig.toml | .env | .env.*) return 0 ;;
    *) return 1 ;;
  esac
}

# tree_entries <commit> <predicate> — the tree's entries (mode, type, sha, path;
# one shell-quoted line each) whose plain path satisfies the predicate.
tree_entries() {
  local entry plain
  git ls-tree -r -z --full-tree "$1" > "$tree_list" || return 1
  while IFS= read -r -d '' entry; do
    plain_path "${entry#*$'\t'}"
    if "$2" "$plain"; then printf '%q\n' "$entry"; fi
  done < "$tree_list"
}

# merge_base <a> <b> — asked of GitHub: the checkout is shallow.
merge_base() {
  local sha
  sha="$(gh api "repos/${REPO:-${GITHUB_REPOSITORY:-}}/compare/$1...$2?per_page=1" 2>/dev/null \
    | jq -r '.merge_base_commit.sha // ""' 2>/dev/null)" || return 1
  [[ "$sha" =~ ^[0-9a-f]{40,64}$ ]] || return 1
  printf '%s' "$sha"
}

# read_newest_number — one attempt at the repo's newest issue or PR number. Prints
# it, or nothing and fails: gh writes an error body to stdout, which must not
# reach the output of the next attempt. gh's stderr decides about a retry.
read_newest_number() {
  local json n
  json="$(gh api "repos/${REPO:-${GITHUB_REPOSITORY:-}}/issues?state=all&sort=created&direction=desc&per_page=1")" || return 1
  n="$(jq -r '.[0].number // ""' <<< "$json" 2>/dev/null)" || return 1
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  printf '%s' "$n"
}

# newest_number — the same, retried: without it an older PR may be taken for
# this run's.
newest_number() { with_backoff read_newest_number 2>/dev/null; }

# pr_baseline <refused number|''> — the higher of the refused PR's number and
# the repo's newest issue/PR number, or nothing when neither is known (#1102).
pr_baseline() {
  local refused="$1" newest=''
  newest="$(newest_number)" || newest=''
  if [[ -z "$newest" && -z "$refused" ]]; then
    warn 'the newest issue or PR number is unknown; an older pull request may be reported as this run'"'"'s.' >&2
    return 0
  elif [[ -z "$newest" ]]; then
    printf '%s' "$refused"
  elif [[ -z "$refused" || "$refused" -le "$newest" ]]; then
    printf '%s' "$newest"
  else
    printf '%s' "$refused"
  fi
}

# startup_config_unchanged <pr sha> — the PR brings no startup configuration of
# its own: it has what the default branch has, or, when that moved on, what it
# branched off from. A symlink is refused: its target can change unseen.
startup_config_unchanged() {
  local theirs ours base
  theirs="$(tree_entries "$1" is_startup_config)" || return 1
  # %q writes an entry as $'<mode> ...', because of the tab in it.
  [[ "$theirs" != *"\$'120000 "* ]] || return 1
  ours="$(tree_entries "$start_sha" is_startup_config)" || return 1
  [[ "$theirs" != "$ours" ]] || return 0
  base="$(merge_base "$start_sha" "$1")" || return 1
  ours="$(tree_entries "$base" is_startup_config 2>/dev/null)" || return 1
  [[ "$theirs" == "$ours" ]]
}

# pr_refusal <pr sha> — why the fetched commit must not be checked out, or "".
# .claude-pipeline/ holds the scripts later steps run with a token. It is
# ignored, and git overwrites ignored files, so a branch that tracks it would
# replace them; so would leaving a default branch that tracks it.
pr_refusal() {
  local in_pr in_start
  if ! in_pr="$(tree_entries "$1" is_pipeline_path)" \
    || ! in_start="$(tree_entries "$start_sha" is_pipeline_path)"; then
    printf 'its files could not be listed'
  elif [[ -n "$in_pr$in_start" ]]; then
    printf 'it or the default branch tracks .claude-pipeline, where the pipeline keeps its own scripts'
  elif ! startup_config_unchanged "$1"; then
    printf 'it changes agent startup configuration (.claude/settings*.json, .claude/hooks, .mcp.json, opencode.json, .opencode, bunfig.toml, .env*), or that could not be ruled out'
  fi
}

# restore_start — undoes a checkout that failed halfway. Clean comes first, so
# that the PR's .gitattributes and .gitignore are gone when reset runs.
restore_start() {
  git clean -ffdxq -e /.claude-pipeline \
    && GIT_LFS_SKIP_SMUDGE=1 git reset -q --hard "$start_sha" \
    && [[ -z "$(git status --porcelain || printf 'unknown')" ]]
}

# continue_pr <number> <ref> <sha> — HEAD on <ref> at its remote tip, which must
# be <sha>, the head the PR lookup returned. Otherwise warns and fails, with the
# work tree as it was. --no-track: an upstream would be written to .git/config,
# and nothing reads it (#835).
continue_pr() {
  local number="$1" ref="$2" sha="$3" reason='' tip="refs/remotes/origin/$2"
  if ! git check-ref-format --branch "$ref" >/dev/null 2>&1 \
    || ! git fetch -q --no-tags origin "+refs/heads/${ref}:${tip}"; then
    reason='it could not be fetched'
  elif [[ -z "$sha" || "$(git rev-parse -q --verify "${tip}^{commit}")" != "$sha" ]]; then
    reason='its tip is not the head commit of the PR'
  else
    reason="$(pr_refusal "$sha")" || reason='it could not be checked'
  fi
  if [[ -z "$reason" ]]; then
    GIT_LFS_SKIP_SMUDGE=1 git checkout -q --no-track -B "$ref" "$sha" && return 0
    reason='the checkout failed'
    if ! restore_start; then
      printf '::error title=Work branch::checking out the branch of PR %s failed and the work tree could not be restored; the agent is not started.\n' "$number"
      exit 1
    fi
  fi
  warn "branch ${ref} of PR ${number} is not continued: ${reason}. Starting on a fresh branch."
  return 1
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

# hook_text — the pre-push hook, with the default branch and run id baked in.
hook_text() {
  printf '#!/usr/bin/env bash\n%s\n' "$HOOK_MARKER"
  printf 'default_branch=%q\nrun_id=%q\n' "$DEFAULT_BRANCH" "$RUN_ID"
  cat <<'HOOK'
# Written by prepare-agent-branch.sh for this run; refuses pushes to the default
# branch, then hands over to the consumer's own hook, if there is one.
set -euo pipefail
IFS=$'\n\t'
refs="$(cat)"
# Another run on a kept checkout may push the default branch on purpose. An
# unknown run id still refuses.
other_run=''
if [[ -n "${GITHUB_RUN_ID:-}" && "$GITHUB_RUN_ID" != "$run_id" ]]; then other_run=true; fi
while IFS= read -r line; do
  # <local-ref> <local-sha> <remote-ref> <remote-sha>, read from the right: the
  # local ref is what the user typed and may hold spaces.
  line="${line% *}"
  if [[ -z "$other_run" && "${line##* }" == "refs/heads/${default_branch}" ]]; then
    printf "pre-push: refusing to push to the default branch '%s' from an ai-implement run -- push your work branch instead\n" \
      "$default_branch" >&2
    exit 1
  fi
done < <(printf '%s\n' "$refs")
# By fixed name: a hook manager may have renamed this file (pre-push.legacy) and
# call it from its own hook. When the consumer hook is such a manager too, it
# would call this one again without end; the variable stops that.
consumer_hook="$(dirname "${BASH_SOURCE[0]}")/pre-push.consumer"
[[ -x "$consumer_hook" && -z "${AGENT_WORKFLOW_PRE_PUSH_CHAINED:-}" ]] || exit 0
export AGENT_WORKFLOW_PRE_PUSH_CHAINED=1
exec "$consumer_hook" "$@" < <([[ -z "$refs" ]] || printf '%s\n' "$refs")
HOOK
}

# remove_old_hook <path> — undoes an earlier run's install that was not cleaned
# up, also where a hook manager renamed our hook: the consumer's hook goes back
# to where ours is, unless it is the manager's own hook, already back in place:
# that one would then call itself without end. The workflow's removal step does the same.
remove_old_hook() {
  local hook="$1" file
  for file in "$hook"*; do
    grep -qsxF -- "$HOOK_MARKER" "$file" || continue
    if [[ -e "$hook.consumer" || -L "$hook.consumer" ]] && ! cmp -s "$hook.consumer" "$hook"; then
      mv -f "$hook.consumer" "$file" || return 1
    else
      rm -f "$file" "$hook.consumer" || return 1
    fi
  done
}

# write_hook <path> — keeps a hook that is not ours, then puts ours in place by
# rename, so a symlinked hook is moved and never written through.
write_hook() {
  local hook="$1"
  mkdir -p "$(dirname "$hook")" || return 1
  remove_old_hook "$hook" || return 1
  if [[ -e "$hook" || -L "$hook" ]]; then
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
refused_number=''
if [[ -z "$pr_number" || -z "$pr_ref" ]]; then
  pr_number=''
elif [[ "$pr_ref" == "$DEFAULT_BRANCH" ]]; then
  warn "the head of PR ${pr_number} is the default branch; starting on a fresh branch."
  refused_number="$pr_number"
  pr_number=''
elif ! continue_pr "$pr_number" "$pr_ref" "$(finder_field head-sha)"; then
  refused_number="$pr_number"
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

baseline=''
[[ -n "$pr_number" ]] || baseline="$(pr_baseline "$refused_number")"

emit branch "${head_ref#refs/heads/}"
emit pr-number "$pr_number"
emit default-sha "$default_sha"
emit pr-baseline "$baseline"
