#!/usr/bin/env bash
#
# implement-azdo.sh — run the implement sequence against an Azure DevOps work
# item, locally or as the driver step of an Azure Pipelines run. Step 4 of #253.
#
# The GitHub path is a workflow triggered by a label. Azure DevOps has no
# equivalent trigger in this design, so this is invoked explicitly. It composes
# the same pipeline scripts the GitHub job runs, through the forge adapter.
#
# RETRY. Retry happens in the job, not by re-dispatch: retry-dispatch.sh needs
# `gh workflow run`, which has no Azure DevOps equivalent. The decision table is
# lib/retry-policy.sh and the attempt cap comes from check-attempt-cap.sh.
# Escalate-on-retry is a no-op here: this path only ever runs Claude.
#
# WHAT THIS DOES NOT DO, and cannot:
#
#   * No auto-merge. check-merge-envelope.sh is GitHub-specific reasoning about
#     required status checks and review decisions; Azure DevOps expresses those
#     as branch policies and reviewer votes, which is a different model and its
#     own design. The run opens a draft PR, reviews it (AI_REVIEW), optionally
#     fixes what the review found (SELF_FIX), and stops. The agent NEVER votes,
#     approves, completes or publishes the PR: the review is a PR thread plus a
#     work-item comment, and a human reviews, votes and completes.
#   * No label-and-walk-away. This is the cost the issue anticipated.
#
# So the shape is: invoke -> agent implements -> draft PR opens -> AI review ->
# (opt-in self-fix) -> a human reviews and merges. That is less than the GitHub
# path and deliberately so; pretending otherwise would be the expensive mistake.
#
# Required environment:
#   ISSUE_NUMBER            the work item id
#   AZURE_DEVOPS_EXT_PAT    a PAT with work-item and code scopes. May be left
#                           unset on Azure Pipelines: SYSTEM_ACCESSTOKEN is used
#                           instead (lib/ci-host.sh, ci_host_export_azdo_pat).
#                           A PAT that is set always wins. On any other host it
#                           must be set explicitly.
#   ANTHROPIC_API_KEY       or CLAUDE_CODE_OAUTH_TOKEN, for the agent
#
# Optional:
#   IMPLEMENT_TIMEOUT_MIN  wall-clock limit per agent attempt, in minutes
#               (decimals allowed). Default 45. On expiry the agent is killed
#               (SIGKILL after a 30 s grace) and the attempt counts as transient.
#   MAX_ATTEMPTS  attempts allowed before the work item is parked. Default 2,
#               read by check-attempt-cap.sh.
#   MAX_RETRIES_RATE, MAX_RETRIES_TRANS, MAX_RETRIES_TASK  per-class retry limits
#               within one run (defaults 3, 3, 1), read by lib/retry-policy.sh.
#   AI_REVIEW   1 (default) reviews the draft PR once it is open; 0 skips it.
#   SELF_FIX    0 (default) | 1: on a request_changes verdict, fix and re-review.
#   SELF_FIX_MAX_ITERATIONS  bound on fix/re-review cycles. Default 2.
#               These only reduce or bound work; none of them reaches the
#               pipeline-file guard, which runs before every self-fix push.
#               The review runs after the PR opens and never changes the exit
#               code or triggers a retry: a failure is reported as a verdict.
#   DRY_RUN=1   resolve, classify and report what WOULD run; invoke no agent
#               and write nothing. Use this first on any new project.
#
# Pipeline-file guard:
#   Before pushing, the driver refuses (exit 1) if the agent's commits touch
#   pipeline definitions (azure-pipelines*.yml, .azure-pipelines/, .azuredevops/,
#   plus PIPELINE_FILE_GLOBS, comma-separated). A diff that cannot be computed
#   also refuses. See lib/pipeline-file-guard.sh.
#
# Exit codes: 0 completed, or parked at the attempt cap (also mid-run, after
# failed attempts); 1 error; 2 required env missing or not an ADO remote.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/detect-forge.sh
source "$HERE/lib/detect-forge.sh"
# shellcheck source=scripts/lib/forge.sh
source "$HERE/lib/forge.sh"
# shellcheck source=scripts/lib/azdo.sh
source "$HERE/lib/azdo.sh"
# shellcheck source=scripts/lib/azdo-plan-pointer.sh
source "$HERE/lib/azdo-plan-pointer.sh"
# shellcheck source=scripts/lib/azdo-pr-text.sh
source "$HERE/lib/azdo-pr-text.sh"
# shellcheck source=scripts/lib/ci-host.sh
source "$HERE/lib/ci-host.sh"
# shellcheck source=scripts/lib/pipeline-file-guard.sh
source "$HERE/lib/pipeline-file-guard.sh"
# shellcheck source=scripts/lib/retry-policy.sh
source "$HERE/lib/retry-policy.sh"
# shellcheck source=scripts/lib/agent-boundary.sh
source "$HERE/lib/agent-boundary.sh"
# shellcheck source=scripts/lib/private-feed-restore.sh
source "$HERE/lib/private-feed-restore.sh"

# Run state. Initialised here so the file can be sourced under `set -u`.
DRY_RUN="${DRY_RUN:-0}"
MODEL="${MODEL:-claude-sonnet-5}"
RUN_CONTEXT=''       # pipeline | local
DEFAULT_BRANCH=''
RUN_ATTEMPT=1        # 1-based attempt number within this run
CAP_ATTEMPT=''       # attempt number counted from the work item's reports
CAP_SCRIPT_ATTEMPT=''
CAP_SCRIPT_PROCEED=''
RETRY_DECISION=''    # retry | stop, from retry_policy
RETRY_DELAY=0
PR_ID=''             # empty until open_draft_pr succeeds
HEAD_BRANCH=''       # the branch the attempt ended on
AGENT_RC=''
ATTEMPT_CLASS=''
ATTEMPT_SECONDS=''
ATTEMPT_ERROR=''     # why a PR step failed, one line
AGENT_NAME=''
TURNS_BUDGET=''
PLAN_FALLBACK_REASON='' # why the budget could not be sized from a plan file
WORK_DIR=''
REVIEW_VERDICT=''
REVIEW_NOTE=''
REVIEW_SUMMARY_FILE=''
REVIEW_HEAD_SHA=''
SELF_FIX_ITERATIONS=''
SELF_FIX_STOP=''
PROMPT_FILE=''
RESULT_FILE=''
AGENT_WORKSPACE=''   # the agent's own workspace in pipeline mode; empty locally
EVIDENCE_ERROR=''    # why this attempt's evidence cannot be trusted, one line
BOUNDARY_REFUSAL=''  # why preflight refuses to start an agent in pipeline mode
REFUSAL_SECTION=''   # the setup-doc section that refusal points to; empty = §13
FEED_CACHE_CHECKED=0 # 1 once preflight_cache accepted the package cache
RESULT_MAX_BYTES=65536   # 64 KiB, as the GitHub gate caps it (#571)
declare -A RUN_PUSHED=()   # branch -> tip a failed attempt of THIS run left on the server

# Pipeline mode is where the user boundary applies: the agent runs as
# `awf-agent`, never as this driver (#591, ADR-024). A local run is a human at a
# terminal in a repo they chose, and keeps today's behaviour.
pipeline_mode() { [[ "$(ci_host)" == "pipelines" ]]; }

# --- phases ------------------------------------------------------------------

# Applies the review defaults and rejects values that are not what they say.
validate_review_config() {
  AI_REVIEW="${AI_REVIEW:-1}"
  SELF_FIX="${SELF_FIX:-0}"
  SELF_FIX_MAX_ITERATIONS="${SELF_FIX_MAX_ITERATIONS:-2}"
  if [[ ! "$AI_REVIEW" =~ ^[01]$ ]]; then
    printf 'error: AI_REVIEW must be 0 or 1\n' >&2
    exit 2
  fi
  if [[ ! "$SELF_FIX" =~ ^[01]$ ]]; then
    printf 'error: SELF_FIX must be 0 or 1\n' >&2
    exit 2
  fi
  if [[ ! "$SELF_FIX_MAX_ITERATIONS" =~ ^[0-9]+$ ]]; then
    printf 'error: SELF_FIX_MAX_ITERATIONS must be a non-negative integer\n' >&2
    exit 2
  fi
}

preflight() {
  : "${ISSUE_NUMBER:?ISSUE_NUMBER must be set (the work item id)}"

  local forge
  forge="$(detect_forge | awk '{print $1}')"
  if [[ "$forge" != "azdo" ]]; then
    printf 'error: this entry point is for Azure DevOps remotes; detected "%s".\n' "$forge" >&2
    printf '       On GitHub, label the issue ai-implement and let the pipeline run.\n' >&2
    exit 2
  fi

  if [[ ! "${IMPLEMENT_TIMEOUT_MIN:-45}" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf 'error: IMPLEMENT_TIMEOUT_MIN must be a number of minutes\n' >&2
    exit 2
  fi

  validate_review_config

  ci_host_export_azdo_pat || exit 2
  if [[ -z "${AZURE_DEVOPS_EXT_PAT:-}" ]]; then
    printf 'error: AZURE_DEVOPS_EXT_PAT must be set — prefer an allowed .envrc reached with direnv exec\n' >&2
    exit 2
  fi
  resolve_azdo_context || { printf 'error: could not resolve the ADO context from origin\n' >&2; exit 2; }

  # Where this run happens, for the banner and the work-item report.
  RUN_CONTEXT=local
  pipeline_mode && RUN_CONTEXT=pipeline
  # A dry run starts no agent, so it needs no boundary to put one behind.
  [[ "$RUN_CONTEXT" != pipeline || "$DRY_RUN" == 1 ]] || preflight_boundary
  [[ "$RUN_CONTEXT" != pipeline || "$DRY_RUN" == 1 ]] || preflight_cache
  [[ "$RUN_CONTEXT" != pipeline || "$DRY_RUN" == 1 ]] || preflight_restore
  return 0
}

# Both checks fail the whole run closed before any agent starts: in pipeline
# mode there is no fallback to running the agent as the driver, which is the
# weakness #591 closes. The refusal is recorded here and reported by
# refuse_without_boundary, once the work item is read.
preflight_boundary() {
  if checkout_has_credentials; then
    BOUNDARY_REFUSAL='the checkout carries a credential (persistCredentials must be false); refusing to run the agent'
    return 0
  fi
  local cause
  if ! cause="$(boundary_check 2>&1)"; then
    BOUNDARY_REFUSAL="the agent user boundary is not available: $(printf '%s' "$cause" | head -n1)"
    return 0
  fi
  # The container outlives the job: a crashed earlier run can have left an
  # agent process behind, and nothing authenticated runs while one exists.
  boundary_reap >/dev/null 2>&1 ||
    BOUNDARY_REFUSAL='an agent process from an earlier run survived the reap'
  return 0
}

# The package cache the driver empties and fills (#641) is fixed in a pipeline.
# The check itself is feed_cache_path_check in the library, shared with the PR
# validation restore (#699), so both paths refuse the same values with the same
# words. It runs in this shell: it sets AWF_NUGET_CACHE, and only after it
# accepted may the EXIT trap empty that folder. Its stderr is dropped because
# the refusal travels on the work item, not in the log.
preflight_cache() {
  if ! feed_cache_path_check 2>/dev/null; then
    [[ -n "$BOUNDARY_REFUSAL" ]] || {
      BOUNDARY_REFUSAL="private feed setup: $FEED_CACHE_CAUSE"
      REFUSAL_SECTION='§14'
    }
    return 0
  fi
  FEED_CACHE_CHECKED=1
  return 0
}

# The cheap half of the private-feed pre-restore (#641): `dotnet` is present,
# every feed URL is an Azure DevOps one, so the token is never written for any
# other host, and every AWF_NUGET_RESTORE entry is a relative solution or
# project path (#682). It runs before WORK_DIR and the seed worktree exist, so
# the targets are checked for syntax only, and like preflight_boundary it only
# records the refusal. An earlier refusal is kept: it is the first thing to fix.
preflight_restore() {
  feed_restore_enabled || return 0
  [[ -z "$BOUNDARY_REFUSAL" ]] || return 0
  local cause
  if ! cause="$(feed_restore_config_check 2>&1)" ||
     ! cause="$(feed_restore_targets_syntax_check 2>&1)"; then
    BOUNDARY_REFUSAL="private feed setup: $(printf '%s' "$cause" | head -n1)"
    REFUSAL_SECTION='§14'
  fi
  return 0
}

# The credentialed restore into the agent's read-only package folder, on a
# detached worktree of the commit the agent is seeded from. It holds the
# driver's token, so it runs before any agent exists, and a failure refuses the
# run: an agent that cannot restore would only burn an attempt.
# Without feeds the cache is still emptied: an earlier job on this agent may
# have left its private packages there.
restore_private_feeds() {
  pipeline_mode || return 0
  if ! feed_restore_enabled; then
    feed_cache_clear && return 0
    BOUNDARY_REFUSAL="private feed setup: could not empty the package cache $AWF_NUGET_CACHE"
    refuse_without_boundary '§14'
  fi
  # The cause goes to a file rather than into a command substitution: the job
  # log must keep `dotnet restore`'s own error, which §14.6 sends the operator
  # to read. Only the first line becomes the refusal.
  local cause_file="$WORK_DIR/feed-restore.err" rc=0
  feed_pre_restore "origin/$DEFAULT_BRANCH" "$WORK_DIR" 2>"$cause_file" || rc=$?
  if [[ -s "$cause_file" ]]; then cat "$cause_file" >&2; fi
  [[ "$rc" -ne 0 ]] || return 0
  if [[ "$rc" -eq 2 ]]; then
    # Nothing to restore (#682): the restore never ran, so the Feed Reader role
    # is not the cause and naming it would send the operator the wrong way.
    BOUNDARY_REFUSAL="private feed restore: $(head -n1 "$cause_file")"
  else
    BOUNDARY_REFUSAL="private feed restore failed (${FEED_URLS[0]}): check that the build service has the Feed Reader role on the feed"
  fi
  refuse_without_boundary '§14'
}

# Exits 1 with a run report on the work item when preflight refused the run.
# No agent ran, so the report states 0 turns and $0.00: check-attempt-cap.sh
# counts that as a non-start (#393), and a misconfigured image does not use up
# the work item's attempts. [section] is the setup-doc section the `next:` line
# points to: REFUSAL_SECTION when preflight set one, else §13.
refuse_without_boundary() {
  [[ -n "$BOUNDARY_REFUSAL" ]] || return 0
  local section="${1:-${REFUSAL_SECTION:-§13}}"
  printf 'error: %s\n' "$BOUNDARY_REFUSAL" >&2
  RESULT_FILE="$WORK_DIR/no-agent-ran.json"
  printf '{"num_turns":0,"total_cost_usd":0}\n' > "$RESULT_FILE"
  post_report "failed: $BOUNDARY_REFUSAL" "next: stopping, no agent ran (see AZDO-PIPELINE-SETUP.md $section)"
  exit 1
}

print_banner() {
  printf '== implement (%s, Azure DevOps) ==\n' "$RUN_CONTEXT"
  printf '   org/project/repo : %s / %s / %s\n' "$AZDO_ORG" "$AZDO_PROJECT" "$AZDO_REPO"
  printf '   work item        : #%s\n' "$ISSUE_NUMBER"
  printf '   retry            : in-job, per lib/retry-policy.sh (cap MAX_ATTEMPTS=%s)\n' "${MAX_ATTEMPTS:-2}"
  printf '   review / merge   : human, after the draft PR opens\n'
  printf '   ai review        : %s, self-fix: %s\n\n' \
    "$([[ "$AI_REVIEW" == 1 ]] && echo on || echo off)" \
    "$([[ "$SELF_FIX" == 1 ]] && echo "on (max $SELF_FIX_MAX_ITERATIONS)" || echo off)"
}

# Fills ISSUE_LABELS / ISSUE_BODY / ISSUE_JSON / ISSUE_COMMENTS_JSON, which is
# what lets the unchanged classifiers run on this forge at all.
read_work_item() {
  REPO="${AZDO_PROJECT}/${AZDO_REPO}"   # the classifiers want it set; unused on ADO
  export REPO
  forge_export_issue "$ISSUE_NUMBER" || { printf 'error: could not read work item #%s\n' "$ISSUE_NUMBER" >&2; exit 1; }

  printf 'tags  : %s\n' "$(printf '%s' "$ISSUE_LABELS" | tr '\n' ' ')"
  printf 'title : %s\n' "$(printf '%s' "$ISSUE_JSON" | python3 -c 'import sys,json; print(json.load(sys.stdin)["title"])')"
}

# plan_body_for_classify — print the body classify-turns.sh should size this
# work item from: the pointed-to plan file under an `## Implementation Plan`
# heading, which is the exact shape /enrich inlines into a GitHub issue.
#
# For HTML items only. ADR-017 keeps the plan out of an HTML
# `System.Description`, so that body carries no plan section and
# classify-turns.sh would score the run as un-enriched: 120 turns for a one-task
# item, 120 for a twelve-task one (#651). The pointer is the only thing it does
# carry. classify_issue sizes a body with an inline plan (ADR-025) before it
# gets here (#1056).
#
# The plan is read from HEAD, never from the working tree: on a retry the agent
# has already edited the checkout, and its own edits must not resize its budget.
#
# Returns 1 and sets PLAN_FALLBACK_REASON when there is nothing to size from.
# Call it with stdout redirected to a file, NOT in a command substitution: a
# subshell would throw the reason away.
plan_body_for_classify() {
  local path
  PLAN_FALLBACK_REASON=''
  path="$(azdo_plan_pointer "$ISSUE_BODY")" || {
    PLAN_FALLBACK_REASON='no plan pointer'
    return 1
  }
  # The group's status is `git show`'s, so a pointer to a path that is not in
  # this checkout -- a plan committed to another branch, or never committed --
  # falls back instead of sizing from an empty body.
  { printf '%s\n## Implementation Plan\n' "${ISSUE_BODY%%$'\n'*}"
    git show "HEAD:$path"; } 2>/dev/null || {
    PLAN_FALLBACK_REASON="$path not in checkout"
    return 1
  }
}

# These scripts are untouched. They take their injected path because
# forge_export_issue filled the variables they already prefer.
classify_issue() {
  local out agent turns plan_body suffix=''
  local -a sizing_env=()
  out="$WORK_DIR/classify.out"
  plan_body="$WORK_DIR/classify-plan-body.txt"
  export ATTEMPT="$RUN_ATTEMPT"
  GITHUB_OUTPUT="$out" bash "$HERE/classify-agent.sh" >/dev/null 2>&1 || true

  # The plan body is injected into THIS call only. The agent's prompt reads
  # ISSUE_JSON and classify-agent.sh reads the tags; both keep the work item's
  # own content, and the global ISSUE_BODY is left exactly as it was read.
  # An inline plan wins over a pointer (#1056): a Markdown work item carries its
  # own plan (ADR-025), and a plan path elsewhere in its text may be another
  # item's. It is sized as it stands, from the inherited ISSUE_BODY.
  if grep -qi '^## Implementation Plan' <<<"$ISSUE_BODY"; then
    :
  elif plan_body_for_classify > "$plan_body"; then
    sizing_env=(ISSUE_BODY="$(< "$plan_body")")
  else
    suffix=" (unplanned default: $PLAN_FALLBACK_REASON)"
  fi
  env GITHUB_OUTPUT="$out" "${sizing_env[@]}" bash "$HERE/classify-turns.sh" >/dev/null 2>&1 || true

  agent="$(sed -n 's/^agent=//p' "$out" | tail -1)"
  turns="$(sed -n 's/^turns=//p' "$out" | tail -1)"
  AGENT_NAME="${agent:-claude}"
  TURNS_BUDGET="${turns:-80}"
  printf 'agent : %s\nturns : %s%s\n\n' "$AGENT_NAME" "${turns:-?}" "$suffix"
}

# `|| true` is load-bearing. origin/HEAD is only set by `git clone`, not by
# `git remote add` -- so in a clone built by hand it is absent, symbolic-ref
# exits 1, and under `set -e` the assignment kills the script. With stderr sent
# to /dev/null that failure is completely silent: the run ends at exit 0 having
# implemented the change and opened nothing. Observed on the first real run.
resolve_default_branch() {
  local branch
  branch="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)"
  printf '%s\n' "${branch:-main}"
}

# Same wrapper the GitHub job uses, same contract: AGENT_CMD <prompt> <result>.
# agent-cmd-claude.sh is review-pr.sh's wrapper: --print with no tool
# permissions. Pointed at an implement prompt it reads the task, cannot write a
# file, and exits 0 having done nothing -- observed on the first real run here.
run_attempt() {
  EVIDENCE_ERROR=''
  AGENT_WORKSPACE=''
  PROMPT_FILE="$WORK_DIR/prompt.md"
  RESULT_FILE="$WORK_DIR/result.json"
  : > "$RESULT_FILE"
  if pipeline_mode; then
    run_attempt_boundary
  else
    run_attempt_local
  fi
  ATTEMPT_CLASS="$(classify_attempt "$AGENT_RC" "$RESULT_FILE")"
  # Evidence that cannot be trusted is not a verdict about the work: the run
  # reports `bug`, which lib/retry-policy.sh does not retry.
  [[ -z "$EVIDENCE_ERROR" ]] || ATTEMPT_CLASS=bug
  printf '\noutcome: %s (agent rc=%s)\n' "$ATTEMPT_CLASS" "$AGENT_RC"
}

# The agent works in the driver's own checkout and the driver reads the result
# straight out of it. That is the trust model of a human at a terminal.
run_attempt_local() {
  # build-agent-prompt takes its injected ISSUE_JSON path, so it reads the work
  # item's description and comments without ever calling gh.
  PROMPT_FILE="$PROMPT_FILE" PROMPT_FORGE=azdo bash "$HERE/build-agent-prompt.sh" >/dev/null
  invoke_agent "$RESULT_FILE"
  # Empty on a detached HEAD, which is how Azure Pipelines checks out: there is
  # no branch called HEAD to push, report or delete.
  HEAD_BRANCH="$(git symbolic-ref --quiet --short HEAD || true)"
}

# The agent works as `awf-agent` in a workspace of its own, seeded from a bundle
# of this checkout, and everything that comes back is treated as hostile data.
run_attempt_boundary() {
  HEAD_BRANCH=''
  AGENT_WORKSPACE="$(boundary_new_workspace "$RUN_ATTEMPT")"
  if ! boundary_seed "$AGENT_WORKSPACE" "$WORK_DIR/handoff" "origin/$DEFAULT_BRANCH"; then
    note_evidence_error 'the agent workspace could not be prepared'
    AGENT_RC=1
    ATTEMPT_SECONDS=0
    return 0
  fi
  PROMPT_FILE="$PROMPT_FILE" PROMPT_FORGE=azdo PROMPT_PUSH=0 \
    bash "$HERE/build-agent-prompt.sh" >/dev/null
  invoke_agent "$WORK_DIR/raw-result.json"
  # Nothing the agent left is read while a process of its own can still run.
  if ! boundary_reap; then
    note_evidence_error 'an agent process survived the attempt'
    return 0
  fi
  import_agent_result || return 0
  collect_agent_commits || return 0
}

# Records the first thing that made this attempt's evidence untrustworthy; the
# report names it on one line.
note_evidence_error() {
  [[ -z "$EVIDENCE_ERROR" ]] || return 0
  EVIDENCE_ERROR="$1"
}

# Same wrapper, same timeout, same arguments as a local run. AGENT_WORKSPACE —
# empty locally — is what sends the call through the boundary.
invoke_agent() {
  local result="$1"
  printf 'running the agent (max %s turns)...\n\n' "$TURNS_BUDGET"
  AGENT_RC=0
  SECONDS=0
  MODEL="$MODEL" MAX_TURNS="$TURNS_BUDGET" AGENT_WORKSPACE="$AGENT_WORKSPACE" \
    timeout --kill-after=30s "${IMPLEMENT_TIMEOUT_MIN:-45}m" \
    bash "$HERE/lib/agent-cmd-claude-implement.sh" "$PROMPT_FILE" "$result" || AGENT_RC=$?
  ATTEMPT_SECONDS="$SECONDS"
}

# The agent's result JSON never reaches a consumer as it was written: it is
# size-capped here and rebuilt field by field, with strict types, by
# import-result-output.sh — the same gate the GitHub path uses (#571).
import_agent_result() {
  local raw="$WORK_DIR/raw-result.json" out="$WORK_DIR/import" valid
  mkdir -p "$out"
  : > "$out/outputs"
  if ! cap_file_bytes "$raw" "$RESULT_MAX_BYTES"; then
    printf 'warning: the agent result is missing or over %s bytes; treating it as empty\n' \
      "$RESULT_MAX_BYTES" >&2
    : > "$raw"
  fi
  RESULT_JSON_FILE="$raw" OUT_DIR="$out" GITHUB_OUTPUT="$out/outputs" \
    bash "$HERE/import-result-output.sh" >/dev/null 2>&1 || true
  RESULT_FILE="$(_output_value result-file "$out/outputs")"
  valid="$(_output_value valid "$out/outputs")"
  if [[ -z "$RESULT_FILE" || ! -r "$RESULT_FILE" || "$valid" != true ]]; then
    [[ -n "$RESULT_FILE" && -r "$RESULT_FILE" ]] || RESULT_FILE="$WORK_DIR/result.json"
    note_evidence_error 'the agent handed over no valid result evidence'
    return 1
  fi
  return 0
}

# The agent's commits come back only as a verified bundle, on a branch name the
# driver has validated. Sets HEAD_BRANCH and puts the commits on that branch in
# this checkout, which the agent cannot write.
collect_agent_commits() {
  local branch rc=0
  branch="$(boundary_collect "$AGENT_WORKSPACE" "$(git rev-parse "origin/$DEFAULT_BRANCH")" \
    "$WORK_DIR/handoff")" || rc=$?
  case "$rc" in
    0) ;;
    3) # The agent committed nothing, which is a run outcome and not bad
       # evidence: open_draft_pr reports that there is nothing to PR.
       printf 'error: the agent committed nothing in its workspace; nothing to PR.\n' >&2
       return 0 ;;
    4) note_evidence_error 'the agent named an unusable branch'; return 1 ;;
    *) note_evidence_error 'the agent commits could not be verified'; return 1 ;;
  esac
  if ! valid_branch_name "$branch"; then
    note_evidence_error 'the agent named an unusable branch'
    return 1
  fi
  if ! git checkout -B "$branch" refs/awf/collected >/dev/null 2>&1; then
    note_evidence_error 'the agent commits could not be put on their branch'
    return 1
  fi
  HEAD_BRANCH="$branch"
  return 0
}

# classify-failure.sh is the one pipeline script that was already forge-agnostic.
# No OPENROUTER_API_KEY on purpose: this path runs Claude, whose result carries
# no provider request host, so it can never be out_of_credits and the budget
# check would have nothing to confirm (#521, spec A9).
classify_attempt() {
  local agent_rc="$1" result_file="$2" class
  if [[ "$agent_rc" == 124 || "$agent_rc" == 137 ]]; then
    printf 'transient\n'
    return 0
  fi
  class="$(RESULT_FILE="$result_file" IS_ERROR=false bash "$HERE/classify-failure.sh" 2>/dev/null \
           | sed -n 's/^class=//p' | tail -1)" || class=''
  if [[ -z "$class" || ( "$class" == success && "$agent_rc" != 0 ) ]]; then
    class=bug
  fi
  printf '%s\n' "$class"
}

# `ls-remote` against an https origin needs the same Basic auth as the push, or
# it fails on the server and the "branch left on the server" line never appears.
# azdo_git (lib/agent-boundary.sh) carries that header in the environment, not
# in argv: /proc/<pid>/cmdline is world readable and the agent user can read it.
remote_branch_exists() {
  azdo_git ls-remote --exit-code --heads origin "refs/heads/$1" >/dev/null 2>&1
}

# Prints the branch's SHA on the server, or nothing when it is absent.
remote_branch_sha() {
  azdo_git ls-remote --heads origin "refs/heads/$1" 2>/dev/null | awk 'NR == 1 {print $1}'
}

# push_branch <branch> [<expected-remote-sha>]: with a SHA, overwrite only that
# exact remote state (a stale branch an earlier attempt left behind).
push_branch() {
  local lease=()
  [[ -z "${2:-}" ]] || lease=("--force-with-lease=refs/heads/$1:$2")
  azdo_git push -q -u "${lease[@]}" origin "$1"
}

# Remembers the tip a failed attempt left on the server, so a later attempt of
# the same run may replace it. Called before reset_workspace drops the branch.
record_pushed_tip() {
  local remote_sha
  [[ -n "$HEAD_BRANCH" ]] || return 0
  remote_sha="$(remote_branch_sha "$HEAD_BRANCH")"
  [[ -n "$remote_sha" && "$remote_sha" == "$(git rev-parse HEAD)" ]] || return 0
  RUN_PUSHED["$HEAD_BRANCH"]="$remote_sha"
}

# Gets HEAD onto the server. Absent, or behind HEAD (the agent pushed, then
# committed more): plain push. Already HEAD: nothing to do. A diverged tip is
# replaced only when this run's own failed attempt left it (and then only that
# exact state); any other branch of that name is a collision.
# Sets ATTEMPT_ERROR and returns 1 on failure.
push_for_pr() {
  local remote_sha
  remote_sha="$(remote_branch_sha "$HEAD_BRANCH")"
  [[ "$remote_sha" != "$(git rev-parse HEAD)" ]] || return 0
  if [[ -n "$remote_sha" ]] && git merge-base --is-ancestor "$remote_sha" HEAD 2>/dev/null; then
    remote_sha=''
  fi
  if [[ -n "$remote_sha" && "${RUN_PUSHED[$HEAD_BRANCH]:-}" != "$remote_sha" ]]; then
    ATTEMPT_ERROR="branch $HEAD_BRANCH already exists on the server with other commits; not overwriting it"
    printf 'error: branch %s already exists on the server with other commits; not overwriting it\n' "$HEAD_BRANCH" >&2
    return 1
  fi
  printf 'pushing  : %s (the server does not have this commit)\n' "$HEAD_BRANCH"
  if ! push_branch "$HEAD_BRANCH" "$remote_sha"; then
    ATTEMPT_ERROR="could not push $HEAD_BRANCH"
    printf 'error: could not push %s\n' "$HEAD_BRANCH" >&2
    return 1
  fi
}

# True (and sets ATTEMPT_ERROR) when the branch holds no commit beyond the
# default branch. Found live: an agent branched, left its edits uncommitted and
# reported success, and an empty PR opened.
no_new_commits() {
  local leftovers='' ahead
  # No base ref to count against: leave it to the pipeline-file guard, which
  # fails closed on that and says so.
  ahead="$(git rev-list --count "origin/$DEFAULT_BRANCH..HEAD" 2>/dev/null)" || return 1
  [[ "$ahead" == 0 ]] || return 1
  [[ -z "$(git status --porcelain)" ]] || leftovers=' (uncommitted changes were left in the checkout)'
  ATTEMPT_ERROR="the agent committed nothing on $HEAD_BRANCH$leftovers; nothing to PR"
  printf 'error: %s.\n' "$ATTEMPT_ERROR" >&2
  print_agent_summary
}

# The agent's own closing message, so a run that ends without a commit says why.
print_agent_summary() {
  local text
  text="$(jq -r '.result // empty' "$RESULT_FILE" 2>/dev/null | head -c 2000)" || text=''
  [[ -n "$text" ]] || return 0
  printf -- '--- agent summary (first 2000 bytes) ---\n%s\n--- end ---\n' "$text" >&2
}

# Through the adapter, so the work item and the PR are linked -- Azure DevOps
# has no "Closes #N" convention, the --work-items association IS the link.
# Sets PR_ID and returns 0; on failure sets ATTEMPT_ERROR and returns 1.
open_draft_pr() {
  ATTEMPT_ERROR=''
  if [[ -z "$HEAD_BRANCH" || "$HEAD_BRANCH" == "$DEFAULT_BRANCH" ]]; then
    ATTEMPT_ERROR="still on ${HEAD_BRANCH:-a detached HEAD}; the agent did not branch, so there is nothing to PR"
    printf 'error: still on %s — the agent did not branch, so there is nothing to PR.\n' "${HEAD_BRANCH:-a detached HEAD}" >&2
    return 1
  fi
  no_new_commits && return 1

  # The agent must not alter the pipeline definitions that validate its own PR.
  # Any non-zero is fatal: 1 = a pipeline file changed (the guard lists them on
  # stderr), 2 = the diff could not be computed, which fails closed.
  local guard_rc=0 guard_err guard_text
  guard_err="$(mktemp -p "$WORK_DIR")"
  pipeline_file_guard "origin/$DEFAULT_BRANCH" 2>"$guard_err" || guard_rc=$?
  if [[ "$guard_rc" -ne 0 ]]; then
    guard_text="$(tr '\n' ' ' < "$guard_err" | sed 's/  */ /g; s/^ //; s/ $//')"
    if [[ "$guard_rc" -eq 1 ]]; then
      ATTEMPT_ERROR="the agent changed pipeline files: $guard_text"
      printf 'error: the agent changed pipeline files; refusing to push or open a PR:\n' >&2
    else
      ATTEMPT_ERROR="could not verify the agent left pipeline files alone: $guard_text"
      printf 'error: could not verify the agent left pipeline files alone; refusing to push or open a PR.\n' >&2
    fi
    cat "$guard_err" >&2
    return 1
  fi

  push_for_pr || return 1

  # The PR text (#821). Both come from evidence the driver already holds: the
  # work-item title, the commits it just verified, and the agent's closing
  # message in the imported result -- no new channel across the #591 boundary.
  local wi_title pr_title pr_body
  wi_title="$(printf '%s' "$ISSUE_JSON" | jq -r '.title // empty' 2>/dev/null || true)"
  pr_title="$(git log --reverse --format=%s "origin/$DEFAULT_BRANCH..HEAD" |
    azdo_pr_title "$ISSUE_NUMBER" "$wi_title")"
  # Never open a PR without a title: az refuses it and the commits get no PR.
  [[ -n "$pr_title" ]] || pr_title="Implement #${ISSUE_NUMBER}"
  pr_body="$(azdo_pr_body "$ISSUE_NUMBER" "$RESULT_FILE")"

  if ! PR_ID="$(forge_pr_create_draft "$HEAD_BRANCH" "$DEFAULT_BRANCH" \
        "$pr_title" "$pr_body" "$ISSUE_NUMBER")"; then
    PR_ID=''
    ATTEMPT_ERROR='could not open the draft PR'
    printf 'error: could not open the draft PR\n' >&2
    return 1
  fi
  printf 'draft PR  : #%s (work item #%s linked)\n' "$PR_ID" "$ISSUE_NUMBER"
  return 0
}

# --- the per-attempt work-item report ----------------------------------------

report_metrics_line() {
  local result_file="$1" turns cost
  turns="$(jq -r 'if (.num_turns | type) == "number" then .num_turns else empty end' "$result_file" 2>/dev/null)" || turns=''
  cost="$(jq -r 'if (.total_cost_usd | type) == "number" then .total_cost_usd else empty end' "$result_file" 2>/dev/null)" || cost=''
  [[ -n "$turns" ]] || turns=unknown
  if [[ -n "$cost" ]]; then
    cost="$(awk -v v="$cost" 'BEGIN {
      if (v + 0 == 0)        printf "$0.00";
      else if (v + 0 < 0.01) printf "$%.4g", v;
      else                   printf "$%.2f", v;
    }')"
  else
    cost=unknown
  fi
  printf '**Duration:** %ss · **Turns:** %s / cap %s · **Cost:** %s\n' \
    "$ATTEMPT_SECONDS" "$turns" "$TURNS_BUDGET" "$cost"
}

render_report() {
  local outcome="$1" next_line="$2"
  printf '## ai-implement run (%s, Azure DevOps) — attempt %s\n\n' "$RUN_CONTEXT" "$RUN_ATTEMPT"
  printf '**Outcome:** %s\n' "$outcome"
  report_metrics_line "$RESULT_FILE"
  [[ -z "$EVIDENCE_ERROR" ]] || printf -- '- evidence: %s\n' "$EVIDENCE_ERROR"
  printf -- '- agent: %s, model: %s\n' "$AGENT_NAME" "$MODEL"
  printf -- '- cap: attempt %s of %s\n' "${CAP_ATTEMPT:-?}" "${MAX_ATTEMPTS:-2}"
  [[ -z "$PR_ID" ]] || printf -- '- draft PR: !%s\n' "$PR_ID"
  if [[ "$outcome" == failed* && -n "$HEAD_BRANCH" && "$HEAD_BRANCH" != "$DEFAULT_BRANCH" ]] \
     && remote_branch_exists "$HEAD_BRANCH"; then
    printf -- '- branch left on the server: %s\n' "$HEAD_BRANCH"
  fi
  printf -- '- %s\n' "$next_line"
}

# Appends the report to ISSUE_COMMENTS_JSON even when the post fails (fail
# closed): the attempt cap must count a report the forge never stored.
post_report() {
  local outcome="$1" next_line="$2" report_file body updated
  report_file="$(mktemp -p "$WORK_DIR")"
  render_report "$outcome" "$next_line" > "$report_file"
  if forge_issue_comment "$ISSUE_NUMBER" "$report_file" >/dev/null; then
    printf 'reported  : comment posted on #%s\n' "$ISSUE_NUMBER"
  else
    printf 'warning: could not post the report on #%s\n' "$ISSUE_NUMBER" >&2
  fi
  body="$(cat "$report_file")"
  if updated="$(jq -c --arg b "$body" '. + [{body: $b}]' <<<"${ISSUE_COMMENTS_JSON:-[]}")"; then
    ISSUE_COMMENTS_JSON="$updated"
  fi
  return 0
}

# --- the attempt loop --------------------------------------------------------

# Runs check-attempt-cap.sh against the reports counted so far (post_report
# keeps ISSUE_COMMENTS_JSON current). Returns 0 to proceed, 1 when it parked the
# item; a failure of the script itself stops the run.
check_cap() {
  run_cap_script "$ISSUE_COMMENTS_JSON" 0 || exit 1
  CAP_ATTEMPT="$CAP_SCRIPT_ATTEMPT"
  [[ "$CAP_SCRIPT_PROCEED" == true ]]
}

# Sets CAP_SCRIPT_ATTEMPT / CAP_SCRIPT_PROCEED for the given comments. With
# DRY_RUN=1 the script decides but parks nothing; its chatter is dropped then.
run_cap_script() {
  local comments="$1" dry="$2" out="$WORK_DIR/cap.out" rc=0
  : > "$out"
  if [[ "$dry" == 1 ]]; then
    GITHUB_OUTPUT="$out" REPO="$REPO" ISSUE_COMMENTS_JSON="$comments" DRY_RUN=1 \
      MAX_ATTEMPTS="${MAX_ATTEMPTS:-2}" bash "$HERE/check-attempt-cap.sh" >/dev/null || rc=$?
  else
    GITHUB_OUTPUT="$out" REPO="$REPO" ISSUE_COMMENTS_JSON="$comments" DRY_RUN=0 \
      MAX_ATTEMPTS="${MAX_ATTEMPTS:-2}" bash "$HERE/check-attempt-cap.sh" || rc=$?
  fi
  if [[ "$rc" -ne 0 ]]; then
    printf 'error: the attempt cap check failed\n' >&2
    return 1
  fi
  CAP_SCRIPT_ATTEMPT="$(sed -n 's/^attempt=//p' "$out" | tail -1)"
  CAP_SCRIPT_PROCEED="$(sed -n 's/^proceed=//p' "$out" | tail -1)"
}

# Would one more attempt be allowed once the report for the failed one is posted?
# Asks the cap script itself (dry), so the counting rules live in one place.
# Returns 0 allowed, 1 the cap is reached, 2 the preview itself failed.
next_attempt_allowed() {
  local comments
  comments="$(jq -c --arg b "$(render_report "failed: $ATTEMPT_CLASS" 'next: retrying')" \
    '. + [{body: $b}]' <<<"$ISSUE_COMMENTS_JSON")" || return 2
  run_cap_script "$comments" 1 || return 2
  [[ "$CAP_SCRIPT_PROCEED" == true ]]
}

# DRY_RUN=1: say what the cap would do for this work item, without writing.
print_cap_preview() {
  run_cap_script "$ISSUE_COMMENTS_JSON" 1 || exit 1
  if [[ "$CAP_SCRIPT_PROCEED" == true ]]; then
    printf 'cap   : attempt %s of %s\n' "$CAP_SCRIPT_ATTEMPT" "${MAX_ATTEMPTS:-2}"
  else
    printf 'cap   : would park (attempt %s of %s)\n' "$CAP_SCRIPT_ATTEMPT" "${MAX_ATTEMPTS:-2}"
  fi
}

# One retry_policy call, so an unknown class warns once.
decide_retry() {
  local policy
  policy="$(retry_policy "$1" "$2")" || policy=''
  RETRY_DECISION="$(sed -n 's/^decision=//p' <<<"$policy" | tail -1)"
  RETRY_DELAY="$(sed -n 's/^delay=//p' <<<"$policy" | tail -1)"
  [[ "$RETRY_DECISION" == retry ]] || RETRY_DECISION=stop
  [[ "$RETRY_DELAY" =~ ^[0-9]+$ ]] || RETRY_DELAY=0
}

# Back to a clean default branch so the next attempt starts from scratch. A local
# run keeps ignored files (.envrc); a pipeline checkout is disposable.
reset_workspace() {
  local clean_flags=-ffd
  ! pipeline_mode || clean_flags=-ffdx
  git checkout --force "$DEFAULT_BRANCH" || return 1
  git reset --hard "origin/$DEFAULT_BRANCH" || return 1
  git clean "$clean_flags" || return 1
  # The next attempt collects into this ref again, and gets a workspace of its
  # own: nothing of the last agent's is inherited.
  git update-ref -d refs/awf/collected 2>/dev/null || true
  if [[ -n "$HEAD_BRANCH" && "$HEAD_BRANCH" != "$DEFAULT_BRANCH" ]]; then
    git branch -D "$HEAD_BRANCH" || return 1
  fi
  return 0
}

finish_success() {
  if ! open_draft_pr; then
    post_report "failed: $ATTEMPT_ERROR" "next: stopping"
    exit 1
  fi
  post_report success "next: review and merge !$PR_ID"
  review_draft_pr || printf 'warning: AI review step failed; the PR is open\n' >&2
  printf '\nDone. Review and merge !%s when ready.\n' "$PR_ID"
  exit 0
}

# --- AI review of the draft PR -----------------------------------------------

# Reads one key from a GITHUB_OUTPUT-style file.
_output_value() {
  sed -n "s/^$1=//p" "$2" 2>/dev/null | tail -1
}

# Reviews the PR with review-pr.sh, which posts the thread. Always returns 0.
run_review() {
  local rc=0 out="$WORK_DIR/review.out"
  mkdir -p "$WORK_DIR/review"
  : > "$out"
  REVIEW_HEAD_SHA="$(forge_pr_head_sha "$PR_ID")" || REVIEW_HEAD_SHA=''
  FORGE=azdo DEFAULT_BRANCH="$DEFAULT_BRANCH" REPO="$REPO" PR_NUMBER="$PR_ID" \
    HEAD_SHA="$REVIEW_HEAD_SHA" AGENT=claude AGENT_CMD="$HERE/lib/agent-cmd-claude.sh" \
    MODEL="${MODEL:-claude-sonnet-5}" RUNNER_TEMP="$WORK_DIR/review" GITHUB_OUTPUT="$out" \
    bash "$HERE/review-pr.sh" >/dev/null || rc=$?
  REVIEW_VERDICT="$(_output_value verdict "$out")"
  REVIEW_SUMMARY_FILE="$(_output_value summary-file "$out")"
  if [[ "$rc" -ne 0 || -z "$REVIEW_VERDICT" ]]; then
    REVIEW_VERDICT=review_failed
    REVIEW_NOTE="review-pr.sh exited $rc"
  fi
  return 0
}

# Fixes what the review found, then re-reviews, up to the bound. Always returns 0.
# A checkout with leftovers is skipped: the fix commits with `git add -A`.
run_self_fix() {
  local out="$WORK_DIR/self-fix.out" stop="$WORK_DIR/self-fix-stop" value
  local model="${MODEL:-claude-sonnet-5}"
  if [[ -n "$(git status --porcelain)" ]]; then
    SELF_FIX_STOP="self-fix skipped: the checkout has uncommitted or untracked files"
    printf 'self-fix skipped; git status --porcelain (first 20 lines):\n' >&2
    git status --porcelain | head -n 20 >&2 || true
    return 0
  fi
  : > "$out"; : > "$stop"
  FORGE=azdo DEFAULT_BRANCH="$DEFAULT_BRANCH" PR_NUMBER="$PR_ID" REPO="$REPO" \
    HEAD_SHA="$REVIEW_HEAD_SHA" HEAD_REF="$HEAD_BRANCH" INITIAL_VERDICT="$REVIEW_VERDICT" \
    CONCERNS_FILE="$REVIEW_SUMMARY_FILE" MAX_ITERATIONS="$SELF_FIX_MAX_ITERATIONS" \
    FIX_CMD="$HERE/azdo-self-fix.sh" FIX_AGENT=claude FIX_MODEL="$model" \
    AGENT=claude AGENT_CMD="$HERE/lib/agent-cmd-claude.sh" MODEL="$model" \
    RUNNER_TEMP="$WORK_DIR/review" SELF_FIX_STOP_FILE="$stop" GITHUB_OUTPUT="$out" \
    bash "$HERE/self-fix-loop.sh" >/dev/null || true
  value="$(_output_value verdict "$out")"
  [[ -z "$value" ]] || REVIEW_VERDICT="$value"
  SELF_FIX_ITERATIONS="$(_output_value iterations-used "$out")"
  value="$(_output_value head-sha "$out")"
  [[ -z "$value" ]] || REVIEW_HEAD_SHA="$value"
  SELF_FIX_STOP="$(head -n1 "$stop" 2>/dev/null || true)"
  return 0
}

# "not needed" only when the review did not ask for changes; "not run" when a
# fix was wanted but no iteration completed (dirty skip, guard refusal, max 0).
self_fix_line() {
  if [[ -n "$SELF_FIX_ITERATIONS" && "$SELF_FIX_ITERATIONS" != 0 ]]; then
    printf '%s iteration(s)\n' "$SELF_FIX_ITERATIONS"
  elif [[ "$REVIEW_VERDICT" == request_changes ]]; then
    printf 'not run\n'
  else
    printf 'not needed\n'
  fi
}

# Starts `## ai-review verdict`, not `## ai-implement run`: the attempt cap
# counts only the latter, so this comment never costs an attempt.
render_review_report() {
  local fix_line=off
  if [[ "${SELF_FIX:-0}" == 1 ]]; then
    fix_line="$(self_fix_line)"
  fi
  printf '## ai-review verdict: %s\n\n' "$REVIEW_VERDICT"
  printf -- '- draft PR: !%s\n' "$PR_ID"
  printf -- '- head: %s\n' "$REVIEW_HEAD_SHA"
  printf -- '- self-fix: %s\n' "$fix_line"
  [[ -z "$REVIEW_NOTE" ]] || printf -- '- %s\n' "$REVIEW_NOTE"
  [[ -z "$SELF_FIX_STOP" ]] || printf -- '- %s\n' "$SELF_FIX_STOP"
  printf -- '- The PR stays a draft; a human reviews, votes and completes it.\n'
}

# Never changes the exit code and is never part of the retry decision. Its
# comment is not appended to ISSUE_COMMENTS_JSON.
review_draft_pr() {
  [[ "${AI_REVIEW:-0}" == 1 && -n "$PR_ID" ]] || return 0
  local report_file
  run_review
  if [[ "${SELF_FIX:-0}" == 1 && "$REVIEW_VERDICT" == request_changes \
        && "$SELF_FIX_MAX_ITERATIONS" -gt 0 ]]; then
    run_self_fix
    # The fix agent's own stop paths reap, but a timeout or a crash of the
    # self-fix script does not reach them; the verdict posts with the token.
    if pipeline_mode && ! boundary_reap >/dev/null 2>&1; then
      SELF_FIX_STOP="${SELF_FIX_STOP:+$SELF_FIX_STOP; }an agent process survived the self-fix"
    fi
  fi
  report_file="$(mktemp -p "$WORK_DIR")"
  render_review_report > "$report_file"
  if ! forge_issue_comment "$ISSUE_NUMBER" "$report_file" >/dev/null; then
    printf 'warning: could not post the review verdict on #%s\n' "$ISSUE_NUMBER" >&2
  fi
  printf 'ai review : %s\n' "$REVIEW_VERDICT"
  return 0
}

exit_parked() {
  printf 'parked: cap reached (attempt %s of %s)\n' "$CAP_ATTEMPT" "${MAX_ATTEMPTS:-2}"
  exit 0
}

# Posts the report for a failed attempt. Returns 0 when another attempt follows,
# 1 when the cap forbids it (the caller parks); exits 1 when the class is final.
report_failed_attempt() {
  decide_retry "$ATTEMPT_CLASS" "$RUN_ATTEMPT"
  if [[ "$RETRY_DECISION" != retry ]]; then
    post_report "failed: $ATTEMPT_CLASS" "next: stopping"
    printf 'Stopping: %s does not retry (or the retry budget is spent).\n' "$ATTEMPT_CLASS" >&2
    exit 1
  fi
  local preview_rc=0
  next_attempt_allowed || preview_rc=$?
  if [[ "$preview_rc" -eq 2 ]]; then
    post_report "failed: $ATTEMPT_CLASS" "next: stopping (could not check the attempt cap)"
    exit 1
  fi
  if [[ "$preview_rc" -ne 0 ]]; then
    post_report "failed: $ATTEMPT_CLASS" "next: stopping (attempt cap reached)"
    return 1
  fi
  post_report "failed: $ATTEMPT_CLASS" "next: retrying in ${RETRY_DELAY}s"
}

attempt_loop() {
  RUN_ATTEMPT=1
  while true; do
    check_cap || exit_parked
    printf 'cap   : attempt %s of %s\n' "$CAP_ATTEMPT" "${MAX_ATTEMPTS:-2}"
    classify_issue
    run_attempt
    [[ "$ATTEMPT_CLASS" != success ]] || finish_success
    record_pushed_tip
    if ! report_failed_attempt; then
      check_cap && { printf 'error: cap preview and cap check disagree\n' >&2; exit 1; }
      exit_parked
    fi
    sleep "$RETRY_DELAY"
    reset_workspace || { printf 'error: could not reset the workspace; not retrying\n' >&2; exit 1; }
    RUN_ATTEMPT=$((RUN_ATTEMPT + 1))
  done
}

# The EXIT trap: the work dir always goes; the package cache is emptied again
# only once preflight_cache accepted it, so a refused path is never touched.
cleanup_on_exit() {
  [[ -z "$WORK_DIR" ]] || rm -rf "$WORK_DIR"
  [[ "$FEED_CACHE_CHECKED" != 1 ]] || feed_cache_clear >/dev/null 2>&1 || true
}

main() {
  test_hooks_gate "$@"
  preflight
  print_banner
  read_work_item
  umask 077
  WORK_DIR="$(mktemp -d)"
  trap cleanup_on_exit EXIT
  # 0711, so the agent user can reach the one file it is given
  # (handoff/seed.bundle, mode 0644) and can neither list nor read the prompt,
  # the result or anything else the driver keeps here.
  ! pipeline_mode || chmod 0711 "$WORK_DIR"
  RUN_ATTEMPT=1
  classify_issue
  refuse_without_boundary

  if [[ "$DRY_RUN" == "1" ]]; then
    print_cap_preview
    printf 'DRY_RUN=1 — stopping before the agent runs. Nothing was written.\n'
    exit 0
  fi

  DEFAULT_BRANCH="$(resolve_default_branch)"
  restore_private_feeds
  attempt_loop
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
