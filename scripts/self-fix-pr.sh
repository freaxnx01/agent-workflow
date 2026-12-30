#!/usr/bin/env bash
#
# self-fix-pr.sh — self-fix-loop.sh's default FIX_CMD. Checks out the PR's
# head branch, runs the agent agentically against the prior review's
# concerns (scripts/lib/self-fix-prompt.md), then commits the fix. Part of
# the review flows' self-fix pass (#81 / ADR-004 follow-up).
#
# Contract: self-fix-pr.sh <pr-number> <concerns-json-file>
#
# Required environment variables:
#   REPO        owner/repo
#   HEAD_REF    PR head branch name — checked out and pushed to
#   ITERATION   integer, used in the commit message
#   GH_TOKEN    Required unless SKIP_CLONE=1. Injected into the clone's
#               remote URL so `git push` has credentials — `gh repo clone`
#               does not write a credential.helper into the fresh clone.
#
# Optional environment variables:
#   AGENT             claude | opencode — which agent implemented the
#                     issue (needs.implement.outputs.agent). Default:
#                     claude. Selects the default FIX_AGENT_CMD wrapper
#                     (ignored when FIX_AGENT_CMD is set explicitly).
#   FIX_AGENT_CMD     Override the agent invocation entirely. Contract:
#                       $FIX_AGENT_CMD <prompt-file>
#                     Agent edits files directly in the CWD. Takes
#                     precedence over AGENT-based resolution.
#   FIX_AGENT_DEADLINE  Epoch second by which the agent must finish (#1109).
#                     Empty (default) means no deadline. Only the agent call
#                     is bounded -- clone, commit and push run outside it, so
#                     a push is never cut off before its SHA is reported. When
#                     time runs out nothing is committed or pushed and the
#                     script exits 124.
#   FIX_LIB_DIR       Directory the AGENT-based default resolves wrapper
#                     scripts from. Default: <script-dir>/lib. Test seam —
#                     lets Layer-1 tests point AGENT resolution at mock
#                     wrappers without touching the real lib/ scripts.
#   MODEL             Model id passed to FIX_AGENT_CMD.
#   PROMPT_TEMPLATE   Override path to lib/self-fix-prompt.md.
#   WORK_DIR          Directory to operate in. Default: mktemp -d, removed
#                     on exit. Caller-supplied WORK_DIR is never deleted
#                     (Layer-1 tests pass it explicitly and assert against
#                     it after the script returns).
#   SKIP_CLONE        "1" to skip `gh repo clone` / `git fetch` and operate
#                     directly in WORK_DIR (already a checked-out git repo
#                     on HEAD_REF). Used by Layer-1 tests.
#   FIX_GIT_NAME      Author/committer name of the fix commit.
#                     Default: github-actions[bot].
#   FIX_GIT_EMAIL     Author/committer email of the fix commit.
#                     Default: github-actions[bot]@users.noreply.github.com.
#   SKIP_PUSH         "1" to skip `git push` (Layer-1 tests assert the
#                     local commit instead of a network push).
#   SELF_FIX_SHA_FILE File that receives the pushed commit SHA after a
#                     successful push. Not written with SKIP_PUSH=1, because
#                     HEAD is then not the pushed commit. Used by
#                     self-fix-loop.sh as the SHA to re-review (#738).
#   SKIP_COMMIT       "1" to skip the "agent made no changes" check and the
#                     commit: the caller owns both. Used by the Azure DevOps
#                     pipeline path, where the agent commits inside the user
#                     boundary (#591) and WORK_DIR is clean by construction.
#   ISSUE_BODY_FILE   The body of the issue the PR closes, carrying the
#                     Implementation Plan. Filled by fetch-pr-plan.sh after the
#                     clone; set directly by Layer-1 tests. Without it the plan
#                     guard below is off and the prompt says no plan was read.
#   PR_BASE_REF       The PR's base branch. Filled alongside ISSUE_BODY_FILE;
#                     the guard counts a file as changed by the PR while it
#                     differs from both `git merge-base origin/$PR_BASE_REF
#                     HEAD` and the tip of origin/$PR_BASE_REF.
#   SELF_FIX_SCOPE_FILE
#                     File that receives the plan tasks and acceptance criteria
#                     as Markdown (empty when no plan is known).
#                     self-fix-loop.sh hands the same file to the re-review as
#                     PLAN_SCOPE_FILE (#1064).
#
# Exit codes:
#   0    fix committed (and pushed, unless SKIP_PUSH=1)
#   1    checkout / agent / commit / push failure, or agent made no changes
#   2    required env or args missing, or AGENT invalid
#   3    the fix would drop plan work — nothing pushed, the PR is commented on
#   124  FIX_AGENT_DEADLINE passed before the agent finished — nothing pushed
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/plan-scope.sh
source "$SCRIPT_DIR/lib/plan-scope.sh"

require_env() {
  if [[ -z "${!1:-}" ]]; then
    printf 'error: %s must be set\n' "$1" >&2
    exit 2
  fi
}

PR_NUMBER="${1:-}"
CONCERNS_FILE="${2:-}"
if [[ -z "$PR_NUMBER" || -z "$CONCERNS_FILE" ]]; then
  printf 'error: usage: self-fix-pr.sh <pr-number> <concerns-json-file>\n' >&2
  exit 2
fi

require_env REPO
require_env HEAD_REF
require_env ITERATION

AGENT="${AGENT:-claude}"
# Only validated when it actually drives wrapper resolution below -- an
# explicit FIX_AGENT_CMD bypasses AGENT entirely (per the header comment),
# so an unrelated/nonstandard AGENT value must not block a caller who
# overrode the wrapper directly.
if [[ -z "${FIX_AGENT_CMD:-}" ]]; then
  case "$AGENT" in
    claude|opencode) ;;
    *)
      printf 'error: AGENT must be one of: claude | opencode (got %q)\n' "$AGENT" >&2
      exit 2
      ;;
  esac
fi

if [[ ! -r "$CONCERNS_FILE" ]]; then
  printf 'error: concerns file not readable: %s\n' "$CONCERNS_FILE" >&2
  exit 2
fi

FIX_AGENT_DEADLINE="${FIX_AGENT_DEADLINE:-}"
if [[ -n "$FIX_AGENT_DEADLINE" && ! "$FIX_AGENT_DEADLINE" =~ ^[0-9]+$ ]]; then
  printf 'error: FIX_AGENT_DEADLINE must be an epoch second (got %q)\n' "$FIX_AGENT_DEADLINE" >&2
  exit 2
fi

PROMPT_TEMPLATE="${PROMPT_TEMPLATE:-$SCRIPT_DIR/lib/self-fix-prompt.md}"
if [[ ! -r "$PROMPT_TEMPLATE" ]]; then
  printf 'error: prompt template not readable: %s\n' "$PROMPT_TEMPLATE" >&2
  exit 2
fi

WORK_DIR_SUPPLIED=1
if [[ -z "${WORK_DIR:-}" ]]; then
  WORK_DIR_SUPPLIED=0
  WORK_DIR="$(mktemp -d)"
fi

# One scratch directory for everything this script writes, outside WORK_DIR so
# it never lands in the fix commit. A caller-supplied WORK_DIR is still never
# deleted -- Layer-1 tests assert against it after the script returns.
TMP_ROOT="$(mktemp -d)"
# `|| true`: under `set -e` a failing rm would replace the exit code, and a child
# of a stopped agent can still be writing here -- 124 must reach the loop (#1109).
cleanup() {
  rm -rf "$TMP_ROOT" || true
  [[ "$WORK_DIR_SUPPLIED" == "0" ]] && { rm -rf "$WORK_DIR" || true; }
  return 0
}
trap cleanup EXIT

PROMPT_FILE="$TMP_ROOT/prompt.md"

if [[ "${SKIP_CLONE:-0}" != "1" ]]; then
  gh repo clone "$REPO" "$WORK_DIR" -- --quiet
  ( cd "$WORK_DIR" && git fetch --quiet origin "$HEAD_REF" && git checkout --quiet "$HEAD_REF" )
  # `gh repo clone` does not persist push credentials into the clone's
  # .git/config (no credential.helper entry) -- without this, `git push`
  # below has no credentials on a real runner. Inject the token into the
  # remote URL instead. Never log it (no set -x, no echoing the URL).
  : "${GH_TOKEN:?GH_TOKEN must be set to push (or GITHUB_TOKEN via gh env)}"
  ( cd "$WORK_DIR" && git remote set-url origin "https://x-access-token:${GH_TOKEN}@github.com/${REPO}.git" )

  # The review flow knows the PR, never the issue, so the plan is derived from
  # the PR (#1064). Not having one is not fatal: the fix still runs, with the
  # guard below off.
  if REPO="$REPO" PR_NUMBER="$PR_NUMBER" PLAN_DIR="$TMP_ROOT/plan" \
       bash "$SCRIPT_DIR/fetch-pr-plan.sh"; then
    ISSUE_BODY_FILE="$TMP_ROOT/plan/issue-body.md"
    PR_BASE_REF="$(cat "$TMP_ROOT/plan/base-ref")"
  else
    printf '::warning::self-fix-pr: could not read the plan; the plan guard is off for this fix\n'
  fi
fi

# --- the plan work the fix must not revert (#1064) ------------------------

SCOPE_FILE="$TMP_ROOT/plan-scope.md"
: > "$SCOPE_FILE"
if [[ -n "${ISSUE_BODY_FILE:-}" && -r "${ISSUE_BODY_FILE:-}" ]]; then
  plan_scope_markdown "$ISSUE_BODY_FILE" > "$SCOPE_FILE"
fi
# The loop forwards this to the re-review, which must see exactly what the fix
# agent saw -- and nothing at all when no plan was read.
if [[ -n "${SELF_FIX_SCOPE_FILE:-}" ]]; then
  cat "$SCOPE_FILE" > "$SELF_FIX_SCOPE_FILE"
fi

PROMPT_SCOPE_FILE="$SCOPE_FILE"
if [[ ! -s "$SCOPE_FILE" ]]; then
  PROMPT_SCOPE_FILE="$TMP_ROOT/plan-scope-missing.md"
  printf '(No plan could be read for this pull request.)\n' > "$PROMPT_SCOPE_FILE"
fi

concerns_md="$(jq -r '.concerns[] | "- **\(.severity)**: \(.message)"' "$CONCERNS_FILE" 2>/dev/null || true)"
[[ -z "$concerns_md" ]] && concerns_md="(no concerns listed)"

# The plan is spliced from a file, not passed with -v: awk expands escape
# sequences in a -v value, so a criterion naming a path such as `a\nb` would
# reach the agent as two lines (review-pr.sh splices {{DIFF}} the same way).
awk -v repo="$REPO" -v pr="$PR_NUMBER" -v ref="$HEAD_REF" -v concerns="$concerns_md" \
    -v scope_path="$PROMPT_SCOPE_FILE" '
  {
    gsub(/\{\{REPO\}\}/, repo)
    gsub(/\{\{PR_NUMBER\}\}/, pr)
    gsub(/\{\{HEAD_REF\}\}/, ref)
    if (index($0, "{{PLAN_SCOPE}}")) {
      while ((getline line < scope_path) > 0) print line
      close(scope_path)
    } else if (index($0, "{{CONCERNS}}")) {
      print concerns
    } else {
      print
    }
  }
' "$PROMPT_TEMPLATE" > "$PROMPT_FILE"

if [[ -z "${FIX_AGENT_CMD:-}" ]]; then
  FIX_LIB_DIR="${FIX_LIB_DIR:-$SCRIPT_DIR/lib}"
  case "$AGENT" in
    claude)   FIX_AGENT_CMD="$FIX_LIB_DIR/agent-cmd-claude-fix.sh" ;;
    opencode) FIX_AGENT_CMD="$FIX_LIB_DIR/agent-cmd-opencode-fix.sh" ;;
  esac
fi

# #835: the sandboxed agent leaves bubblewrap placeholders (.bashrc, .mcp.json,
# ...) in the checkout. Excluded before the run, so the agent's own `git add`
# skips them, and swept again after it, so they are neither "changes" nor part
# of the fix commit.
bash "$SCRIPT_DIR/exclude-sandbox-placeholders.sh" "$WORK_DIR"

# --- plan guard: the PR's own changed files, before the fix (#1064) -------

# A file the PR still changes differs from the merge base AND from the base
# branch tip. The merge base alone keeps other people's files out once the base
# moved on (dropping one of those is no work this fix removed). The tip catches
# a fix that restores a planned file to what the base has now: that file still
# differs from the merge base, yet merging the PR would add nothing to it. The
# tip is read on every call, so an agent that fetched is measured against what
# it fetched.
paths_changed_since() {
  ( cd "$WORK_DIR" && git -c core.quotePath=false diff --name-only --no-renames "$1" HEAD ) \
    | LC_ALL=C sort -u
}

changed_files() {
  local since_base="$TMP_ROOT/changed-since-base.txt" since_tip="$TMP_ROOT/changed-since-tip.txt"
  paths_changed_since "$MERGE_BASE" > "$since_base"
  paths_changed_since "origin/$PR_BASE_REF" > "$since_tip"
  LC_ALL=C comm -12 "$since_base" "$since_tip"
}

# The guard needs a plan that names files: a body without one has nothing to
# compare, and saying nothing would read as "checked, nothing lost".
plan_names_files() {
  local records
  records="$(plan_records "$1")"
  [[ "$records" == F$'\t'* || "$records" == *$'\n'F$'\t'* ]]
}

PLAN_GUARD=0
MERGE_BASE=''
BEFORE_FILES="$TMP_ROOT/files-before.txt"
if [[ -n "${ISSUE_BODY_FILE:-}" && -r "${ISSUE_BODY_FILE:-}" ]]; then
  if ! plan_names_files "$ISSUE_BODY_FILE"; then
    printf '::warning::self-fix-pr: could not read the plan; the plan guard is off for this fix\n'
  elif MERGE_BASE="$( cd "$WORK_DIR" && git merge-base "origin/${PR_BASE_REF:-}" HEAD 2>/dev/null )" \
     && [[ -n "$MERGE_BASE" ]]; then
    changed_files > "$BEFORE_FILES"
    PLAN_GUARD=1
  else
    printf '::warning::self-fix-pr: no merge base against origin/%s; the plan guard is off for this fix\n' \
      "${PR_BASE_REF:-<unset>}"
  fi
fi

# A fix that removes every change to a planned file is dropped whole, good
# parts included: restoring single files would pair a restored file with code
# the agent changed around it, and nobody would have looked at that (#1064).
hold_fix() {
  local lost="$1" body="$TMP_ROOT/plan-loss-comment.md" tasks task path
  tasks="$(awk -F'\t' '!seen[$1]++ { printf "%sTask %s", (n++ ? ", " : ""), $1 } END { print "" }' "$lost")"
  {
    printf 'Self-fix held: iteration %s would have removed work the plan requires, so the fix was not pushed.\n\n' \
      "$ITERATION"
    while IFS=$'\t' read -r task path; do
      # Backticks below are a Markdown code span, not a command substitution.
      # shellcheck disable=SC2016
      printf -- '- Task %s: `%s`\n' "$task" "$path"
    done < "$lost"
    printf '\n%s\n' "The branch still has the complete work. Decide on the review's concerns by hand, or correct the plan in the issue if this work is no longer wanted."
  } > "$body"
  if ! gh pr comment "$PR_NUMBER" --repo "$REPO" --body-file "$body" >/dev/null 2>&1; then
    printf '::warning::self-fix-pr: could not comment on PR #%s about the held fix\n' "$PR_NUMBER"
  fi
  printf '::error::self-fix-pr: fix not pushed, it removes all changes to files of plan %s\n' "$tasks"
  exit 3
}

# #1109: only the agent is bounded. Commit and push run outside the timeout, so
# a push is never cut off before its SHA is reported.
run_fix_agent() {
  if [[ -z "$FIX_AGENT_DEADLINE" ]]; then
    "$FIX_AGENT_CMD" "$PROMPT_FILE"
    return
  fi
  local rc=0 budget
  budget=$(( FIX_AGENT_DEADLINE - $(date +%s) ))
  (( budget > 0 )) || return 124
  # -k: an agent that ignores SIGTERM is killed 30s later.
  timeout -k 30s "${budget}s" "$FIX_AGENT_CMD" "$PROMPT_FILE" || rc=$?
  # 137 is that SIGKILL, but only once the deadline has passed. Before it,
  # something else killed the agent (out of memory, say): a crash.
  if (( rc == 137 && $(date +%s) >= FIX_AGENT_DEADLINE )); then rc=124; fi
  return "$rc"
}

fix_rc=0
( cd "$WORK_DIR" && run_fix_agent ) || fix_rc=$?
rm -f "$PROMPT_FILE"
if (( fix_rc == 124 )) && [[ -n "$FIX_AGENT_DEADLINE" ]]; then
  printf 'error: fix agent ran out of time -- nothing pushed\n' >&2
  exit 124
elif (( fix_rc != 0 )); then
  printf 'error: fix agent invocation failed\n' >&2
  exit 1
fi

# SKIP_COMMIT=1: the caller owns both the no-change verdict and the commit. The
# Azure DevOps pipeline path needs that, because the agent worked in a workspace
# of its own behind the user boundary (#591) — this checkout is clean by
# construction, and the commit has to be made where the changes are.
if [[ "${SKIP_COMMIT:-0}" != "1" ]]; then
  bash "$SCRIPT_DIR/exclude-sandbox-placeholders.sh" "$WORK_DIR"
  if [[ -z "$( cd "$WORK_DIR" && git status --porcelain )" ]]; then
    printf 'error: agent made no changes -- nothing to commit\n' >&2
    exit 1
  fi

  FIX_GIT_NAME="${FIX_GIT_NAME:-github-actions[bot]}"
  FIX_GIT_EMAIL="${FIX_GIT_EMAIL:-github-actions[bot]@users.noreply.github.com}"
  ( cd "$WORK_DIR" && git add -A && git -c user.name="$FIX_GIT_NAME" -c user.email="$FIX_GIT_EMAIL" commit --quiet -m "address self-review (iteration $ITERATION)" )
fi

# --- plan guard: what the fix took away (#1064) ---------------------------

if (( PLAN_GUARD == 1 )); then
  AFTER_FILES="$TMP_ROOT/files-after.txt"
  LOST_FILES="$TMP_ROOT/plan-loss.tsv"
  changed_files > "$AFTER_FILES"
  if ! ISSUE_BODY_FILE="$ISSUE_BODY_FILE" \
       BEFORE_FILES_FILE="$BEFORE_FILES" AFTER_FILES_FILE="$AFTER_FILES" \
       bash "$SCRIPT_DIR/check-plan-loss.sh" > "$LOST_FILES"; then
    printf 'error: could not check the fix against the plan -- not pushing\n' >&2
    exit 1
  fi
  if [[ -s "$LOST_FILES" ]]; then
    hold_fix "$LOST_FILES"
  fi
fi

if [[ "${SKIP_PUSH:-0}" != "1" ]]; then
  ( cd "$WORK_DIR" && git push --quiet origin "HEAD:$HEAD_REF" )
  if [[ -n "${SELF_FIX_SHA_FILE:-}" ]]; then
    ( cd "$WORK_DIR" && git rev-parse HEAD ) > "$SELF_FIX_SHA_FILE"
  fi
fi

printf 'fixed=true\n'
