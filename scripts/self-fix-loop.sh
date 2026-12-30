#!/usr/bin/env bash
#
# self-fix-loop.sh — the review flows' self-fix pass (#81 / ADR-004
# follow-up). On a `request_changes` verdict from the first review, runs
# up to MAX_ITERATIONS fix→re-review cycles: FIX_CMD applies and commits
# a fix, then REVIEW_SCRIPT re-reviews the new HEAD. Stops early on
# `approve` or `block`. Invoked by whichever review job runs
# (ai_review_ai_merge or ai_review_human_merge) only when the first
# verdict is `request_changes` and self-fix is enabled — a `block`,
# `review_failed` or `approve` first verdict never reaches here.
#
# Required environment variables:
#   PR_NUMBER         PR number
#   REPO              owner/repo
#   HEAD_SHA          initial PR head SHA (from the first review)
#   HEAD_REF          PR head branch name (passed through to FIX_CMD)
#   INITIAL_VERDICT   verdict from the first review-pr.sh run
#   MAX_ITERATIONS    self-fix-max-iterations input (non-negative integer;
#                     0 means self-fix is trivially exhausted -- the loop
#                     never runs, verdict stays INITIAL_VERDICT)
#   CONCERNS_FILE     validated review JSON from the first review-pr.sh
#                     run. Not required when STUB_VERDICT_SEQUENCE is set.
#
# Optional environment variables:
#   FIX_CMD        Override for the fix invocation. Contract:
#                    $FIX_CMD <pr-number> <concerns-json-file>
#                  (ITERATION, REPO, HEAD_REF, AGENT, MODEL,
#                  SELF_FIX_SHA_FILE, SELF_FIX_SCOPE_FILE, FIX_AGENT_DEADLINE
#                  passed via env per call — AGENT/MODEL
#                  come from FIX_AGENT/FIX_MODEL below, not from this
#                  script's own inherited AGENT/MODEL, which the
#                  REVIEW_SCRIPT call below needs to stay at the fixed
#                  review-agent identity.) The command writes the pushed
#                  commit SHA to $SELF_FIX_SHA_FILE; that SHA is what gets
#                  re-reviewed, and without it the iteration aborts (#738).
#                  It may write the plan tasks and acceptance criteria the PR
#                  must cover to $SELF_FIX_SCOPE_FILE; the re-review is given
#                  that file as PLAN_SCOPE_FILE (#1064).
#                  $FIX_AGENT_DEADLINE is the epoch second by which its agent
#                  must finish, empty for no deadline. Exit code 124 means the
#                  agent ran out of time and nothing was pushed (#1109).
#                  Default: <script-dir>/self-fix-pr.sh.
#   FIX_AGENT      claude | opencode — forwarded to FIX_CMD as AGENT.
#                  Default: claude.
#   FIX_MODEL      Forwarded to FIX_CMD as MODEL. Default: this script's own
#                  inherited MODEL (the caller's review-model), so a caller
#                  that only sets MODEL (not FIX_MODEL) keeps the fix call's
#                  --model flag unchanged from before FIX_MODEL existed.
#   REVIEW_SCRIPT  Override path to review-pr.sh (default: sibling
#                  script). Re-review calls reuse review-pr.sh's own env
#                  contract (AGENT, AGENT_CMD, MODEL, etc.) inherited
#                  unmodified from this script's own environment — the
#                  caller job sets those to the fixed review-agent
#                  identity (AGENT=claude), which is intentionally
#                  independent of FIX_AGENT.
#   FORGE          github (default) | azdo. Selects how the head SHA is read
#                  back after each fix (forge_pr_head_sha) and is exported to
#                  the FIX_CMD / REVIEW_SCRIPT children.
#   NEW_HEAD_SHA   Test seam: stands in for the forge read-back that confirms
#                  the PR shows the pushed head; it is never the SHA that
#                  gets reviewed. Used by Layer-1 tests.
#   SELF_FIX_HEAD_WAIT_SECONDS
#                  How long to wait for the PR's head to reach the pushed
#                  commit before aborting the iteration. Default: 30. 0 means
#                  one look, no sleep.
#   SELF_FIX_HEAD_POLL_SECONDS
#                  Interval between those looks. Default: 3.
#   STUB_VERDICT_SEQUENCE
#                  Test-only. Comma-separated verdicts (e.g.
#                  "request_changes,approve") consumed one per iteration
#                  instead of really invoking FIX_CMD/REVIEW_SCRIPT. Used
#                  by Layer-2 act tests (real fix/review behavior is
#                  covered by Layer-1 tests of self-fix-pr.sh /
#                  review-pr.sh directly).
#   SELF_FIX_DEADLINE_SECONDS
#                  Budget in seconds from this script's own start (#1109).
#                  Default: 1680 (2 minutes below agent-implement.yml's
#                  30-minute self-fix step cap); 0 on FORGE=azdo. 0 means no
#                  deadline -- the loop behaves exactly as before. A fix pass
#                  only starts with at least SELF_FIX_MIN_FIX_SECONDS +
#                  SELF_FIX_REVIEW_RESERVE_SECONDS left; the fix command gets
#                  FIX_AGENT_DEADLINE (the deadline minus the reserve) as an
#                  epoch second, and a 124 exit from it is treated as a time
#                  stop, not a crash. The re-review's AGENT_TIMEOUT_SECONDS is
#                  capped to the time left; with none left the re-review is
#                  skipped. Every time stop writes all outputs and then posts
#                  one PR comment explaining why (forge_pr_comment) -- a failed
#                  comment is only a warning. The verdict stays the last real
#                  one, except when the re-review itself was cut off: that is
#                  review_failed.
#   SELF_FIX_REVIEW_RESERVE_SECONDS
#                  Seconds of the deadline kept free for the re-review.
#                  Default: 480.
#   SELF_FIX_MIN_FIX_SECONDS
#                  Shortest fix pass worth starting. Default: 480.
#
# Output ($GITHUB_OUTPUT):
#   verdict           final verdict (INITIAL_VERDICT unchanged if no
#                     iteration completed)
#   iterations-used   integer, 0 if no iteration completed
#   head-sha          final PR head SHA (unchanged if no iteration ran)
#   unverifiable      one-line JSON array from the latest review's concerns
#                     file (#263); [] when none
#
# Exit codes:
#   0   always — verdict/iterations-used/head-sha carry the outcome
#   2   required env missing, MAX_ITERATIONS not a non-negative integer, or
#       one of the SELF_FIX_*_SECONDS variables not a non-negative integer
set -euo pipefail
IFS=$'\n\t'

# #1109: 2 minutes below the 30-minute self-fix step cap in
# agent-implement.yml, leaving room for the 30s kill grace and for posting
# the time-stop comment. A test ties this to the workflow file directly.
DEFAULT_DEADLINE_SECONDS=1680

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=scripts/lib/detect-forge.sh
source "$SCRIPT_DIR/lib/detect-forge.sh"
# shellcheck source=scripts/lib/forge.sh
source "$SCRIPT_DIR/lib/forge.sh"
# Exported so the REVIEW_SCRIPT / FIX_CMD children inherit the forge.
FORGE="${FORGE:-github}"
export FORGE

require_env() {
  if [[ -z "${!1:-}" ]]; then
    printf 'error: %s must be set\n' "$1" >&2
    exit 2
  fi
}

require_env PR_NUMBER
require_env REPO
require_env HEAD_SHA
require_env HEAD_REF
require_env INITIAL_VERDICT
require_env MAX_ITERATIONS

if ! [[ "$MAX_ITERATIONS" =~ ^[0-9]+$ ]]; then
  printf 'error: MAX_ITERATIONS must be a non-negative integer (got %q)\n' "$MAX_ITERATIONS" >&2
  exit 2
fi
# MAX_ITERATIONS=0 is not an error -- a misconfigured consumer (self-fix:
# true, self-fix-max-iterations: 0) should get self-fix trivially exhausted
# (loop never runs, verdict stays INITIAL_VERDICT, iterations-used=0, exit
# 0) rather than a red CI job (#81 review finding 12). The `for` loops
# below already no-op when MAX_ITERATIONS is 0 -- no further branching
# needed.

# #1109: the loop's own time budget. 0 means no deadline, kept off by default
# on Azure DevOps (azdo-self-fix.sh already caps a fix at 20 minutes on its
# own, docs/AZDO-PIPELINE-SETUP.md budgets two full passes).
default_deadline_seconds="$DEFAULT_DEADLINE_SECONDS"
[[ "$FORGE" == "azdo" ]] && default_deadline_seconds=0
SELF_FIX_DEADLINE_SECONDS="${SELF_FIX_DEADLINE_SECONDS:-$default_deadline_seconds}"
SELF_FIX_REVIEW_RESERVE_SECONDS="${SELF_FIX_REVIEW_RESERVE_SECONDS:-480}"
SELF_FIX_MIN_FIX_SECONDS="${SELF_FIX_MIN_FIX_SECONDS:-480}"
for _var in SELF_FIX_DEADLINE_SECONDS SELF_FIX_REVIEW_RESERVE_SECONDS SELF_FIX_MIN_FIX_SECONDS; do
  if ! [[ "${!_var}" =~ ^[0-9]+$ ]]; then
    printf 'error: %s must be a non-negative integer (got %q)\n' "$_var" "${!_var}" >&2
    exit 2
  fi
done

loop_deadline=0
if (( SELF_FIX_DEADLINE_SECONDS > 0 )); then
  loop_deadline=$(( $(date +%s) + SELF_FIX_DEADLINE_SECONDS ))
fi

# seconds left until loop_deadline (may be negative); only meaningful while a
# deadline is set.
time_left() {
  printf '%s' "$(( loop_deadline - $(date +%s) ))"
}

if [[ -z "${STUB_VERDICT_SEQUENCE:-}" ]]; then
  require_env CONCERNS_FILE
fi

emit_output() {
  local key="$1" value="$2"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf '%s=%s\n' "$key" "$value" >> "$GITHUB_OUTPUT"
  fi
}

# Set by stop_for_time; the PR comment is posted from it after the outputs are
# written.
time_stop_reason=''

verdict="$INITIAL_VERDICT"
# shellcheck disable=SC2153 # HEAD_SHA (env) seeds local head_sha; not a typo
head_sha="$HEAD_SHA"
iterations_used=0

if [[ -n "${STUB_VERDICT_SEQUENCE:-}" ]]; then
  # Layer-2 test seam: bypass FIX_CMD/REVIEW_SCRIPT entirely and just
  # consume the stubbed sequence, one verdict per iteration.
  IFS=',' read -ra stub_verdicts <<< "$STUB_VERDICT_SEQUENCE"
  for (( i = 1; i <= MAX_ITERATIONS && i <= ${#stub_verdicts[@]}; i++ )); do
    verdict="${stub_verdicts[$((i - 1))]}"
    iterations_used=$i
    [[ "$verdict" == "approve" || "$verdict" == "block" || "$verdict" == "review_failed" ]] && break
  done
else
  FIX_CMD="${FIX_CMD:-$SCRIPT_DIR/self-fix-pr.sh}"
  REVIEW_SCRIPT="${REVIEW_SCRIPT:-$SCRIPT_DIR/review-pr.sh}"
  FIX_AGENT="${FIX_AGENT:-claude}"
  # Default to this script's own inherited MODEL (the caller's review-model,
  # e.g. the workflow's existing `MODEL: ${{ inputs.review-model }}` on the
  # self-fix step) rather than empty -- otherwise a caller that hasn't been
  # updated to set FIX_MODEL explicitly silently loses its --model flag on
  # the fix call (PR #232 review finding).
  FIX_MODEL="${FIX_MODEL:-${MODEL:-}}"
  # shellcheck disable=SC2153 # CONCERNS_FILE (env) seeds local concerns_file; not a typo
  concerns_file="$CONCERNS_FILE"

  sha_file="$(mktemp)"
  # #1064: the plan the fix read, handed on to the re-review so it can tell a
  # diff that lost a task from one that never had it.
  scope_file="$(mktemp)"
  trap 'rm -f "$sha_file" "$scope_file"' EXIT

  # review_budget <seconds left> — the re-review's agent budget (#1109). Never
  # raises the inherited one, only lowers it to the time left. An inherited
  # value that isn't a plain positive integer is passed through unchanged, so
  # review-pr.sh's own validation still rejects it instead of this script
  # silently overwriting it.
  review_budget() {
    local left="$1" inherited="${AGENT_TIMEOUT_SECONDS:-600}"
    [[ "$inherited" =~ ^[1-9][0-9]*$ ]] || { printf '%s' "$inherited"; return; }
    if (( left < inherited )); then printf '%s' "$left"; else printf '%s' "$inherited"; fi
  }

  # #1109: annotates the time stop and remembers its reason for the PR comment.
  # The caller leaves the loop.
  stop_for_time() {
    time_stop_reason="$1"
    printf 'self-fix-loop: %s\n' "$time_stop_reason" >&2
    printf '::warning::self-fix-loop: %s\n' "$time_stop_reason"
  }

  # The reviewed SHA is the one the fix pushed, reported by FIX_CMD through
  # SELF_FIX_SHA_FILE. forge_pr_head_sha only confirms the PR shows it: on
  # GitHub the API can still return the pre-push head right after a push, which
  # stamped a re-review's verdict onto the previous commit (#738).
  pushed_sha() {
    local sha; sha="$(head -n1 "$sha_file" 2>/dev/null || true)"
    [[ "$sha" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || return 1
    printf '%s' "$sha"
  }

  # Bounded wait for the forge to catch up. review-pr.sh reads the diff from the
  # same lagging API, so reviewing before the PR shows the pushed head would
  # pair the new SHA with the old diff.
  pr_shows_head() {
    local want="$1" waited=0 seen
    local limit="${SELF_FIX_HEAD_WAIT_SECONDS:-30}" step="${SELF_FIX_HEAD_POLL_SECONDS:-3}"
    while :; do
      if [[ -n "${NEW_HEAD_SHA:-}" ]]; then
        seen="$NEW_HEAD_SHA"
      else
        seen="$(forge_pr_head_sha "$PR_NUMBER" 2>/dev/null || true)"
      fi
      [[ "$seen" == "$want" ]] && return 0
      (( waited < limit )) || return 1
      if (( step > 0 )); then
        sleep "$step"
        waited=$(( waited + step ))
      else
        # A zero poll interval still has to spend the budget, or this never ends.
        waited=$(( waited + 1 ))
      fi
    done
  }

  abort_iteration() {
    # A fix or re-review failure under `set -e` would otherwise crash this
    # whole script before it writes anything to $GITHUB_OUTPUT — the
    # workflow's downstream promote/block steps key off find_pr's output
    # only, so a crash here silently skips ALL of them (no PR comment, no
    # ai:review-blocked label). Degrade instead: stop the loop, keep the
    # last known verdict, and annotate loudly so this doesn't look
    # identical to "self-fix simply wasn't configured" (#81 review
    # findings 4/5).
    printf 'self-fix-loop: %s (iteration %s) -- stopping\n' "$1" "$2" >&2
    printf '::warning::self-fix-loop: aborted due to a failed fix/review attempt (iteration %s)\n' "$2"
  }

  for (( i = 1; i <= MAX_ITERATIONS; i++ )); do
    : > "$sha_file"
    # Emptied per iteration, like sha_file: a fix that reports no plan must not
    # leave the previous iteration's list in front of this re-review.
    : > "$scope_file"

    # #1109: don't start a pass that cannot finish.
    if (( SELF_FIX_DEADLINE_SECONDS > 0 )) \
         && (( $(time_left) < SELF_FIX_MIN_FIX_SECONDS + SELF_FIX_REVIEW_RESERVE_SECONDS )); then
      stop_for_time "too little time is left for fix pass $i and its re-review. The last review of this PR still applies."
      break
    fi

    fix_agent_deadline=''
    (( SELF_FIX_DEADLINE_SECONDS > 0 )) && fix_agent_deadline=$(( loop_deadline - SELF_FIX_REVIEW_RESERVE_SECONDS ))

    fix_rc=0
    ITERATION="$i" REPO="$REPO" HEAD_REF="$HEAD_REF" AGENT="$FIX_AGENT" MODEL="$FIX_MODEL" \
         SELF_FIX_SHA_FILE="$sha_file" SELF_FIX_SCOPE_FILE="$scope_file" \
         FIX_AGENT_DEADLINE="$fix_agent_deadline" \
         "$FIX_CMD" "$PR_NUMBER" "$concerns_file" || fix_rc=$?
    if (( fix_rc == 124 )) && (( SELF_FIX_DEADLINE_SECONDS > 0 )); then
      stop_for_time "the time budget ran out during fix pass $i, so its unfinished changes were not pushed. The last review of this PR still applies."
      break
    elif (( fix_rc != 0 )); then
      abort_iteration "fix attempt failed" "$i"
      break
    fi
    iterations_used=$i

    prev_head_sha="$head_sha"
    if ! head_sha="$(pushed_sha)"; then
      # A failed assignment leaves head_sha empty; the output still has to name
      # a commit, and the last one it knew of is the honest answer.
      head_sha="$prev_head_sha"
      abort_iteration "pushed SHA unknown after fix" "$i"
      break
    fi
    if ! pr_shows_head "$head_sha"; then
      abort_iteration "PR head did not reach the pushed commit" "$i"
      break
    fi

    # #1109: the push itself may have used up what was left. One clock reading
    # decides both whether to re-review and for how long: a second one could
    # already say 0, which review-pr.sh rejects.
    review_limit=()
    if (( SELF_FIX_DEADLINE_SECONDS > 0 )); then
      seconds_left="$(time_left)"
      if (( seconds_left <= 0 )); then
        stop_for_time "fix pass $i was pushed as ${head_sha:0:7}, but no time is left to re-review it. That commit has not been reviewed."
        break
      fi
      review_limit=(AGENT_TIMEOUT_SECONDS="$(review_budget "$seconds_left")")
    fi

    review_go="$(mktemp)"
    # SELF_FIX_MAX: review-pr.sh reports the cap alongside ITERATION in its
    # ai-review marker (ADR-022, #593), so a consumer can tell "held at the cap"
    # from "one pass left" without re-deriving the loop's bounds.
    if ! env GITHUB_OUTPUT="$review_go" ITERATION="$i" SELF_FIX_MAX="$MAX_ITERATIONS" \
         PR_NUMBER="$PR_NUMBER" REPO="$REPO" HEAD_SHA="$head_sha" \
         PLAN_SCOPE_FILE="$scope_file" "${review_limit[@]}" \
         bash "$REVIEW_SCRIPT" >/dev/null; then
      abort_iteration "re-review failed" "$i"
      rm -f "$review_go"
      break
    fi
    verdict="$(grep '^verdict=' "$review_go" | tail -n1 | cut -d= -f2-)"
    new_concerns="$(grep '^summary-file=' "$review_go" | tail -n1 | cut -d= -f2-)"
    rm -f "$review_go"
    [[ -n "$new_concerns" && -r "$new_concerns" ]] && concerns_file="$new_concerns"

    # review_failed (#490): the re-review produced no usable verdict, so its
    # concerns file says nothing a further fix could act on — stop.
    if [[ "$verdict" == "review_failed" ]] && (( SELF_FIX_DEADLINE_SECONDS > 0 )) && (( $(time_left) <= 0 )); then
      stop_for_time "the time budget ran out during the re-review of fix pass $i (${head_sha:0:7}). There is no verdict on that commit."
    fi
    if [[ "$verdict" == "approve" || "$verdict" == "block" || "$verdict" == "review_failed" ]]; then
      break
    fi
  done
fi

# #263: forward the latest review's unverifiable list so the gate labels on the
# review that produced the final verdict, not on one that no longer describes
# the head being promoted.
unverifiable='[]'
if [[ -n "${concerns_file:-}" && -r "$concerns_file" ]]; then
  unverifiable="$(jq -c '.unverifiable // [] | if type == "array" then . else [] end' "$concerns_file" 2>/dev/null || printf '[]')"
fi

printf 'verdict=%s\n' "$verdict"
printf 'iterations-used=%s\n' "$iterations_used"
printf 'head-sha=%s\n' "$head_sha"

emit_output verdict "$verdict"
emit_output iterations-used "$iterations_used"
emit_output head-sha "$head_sha"
emit_output unverifiable "$unverifiable"

# #1109: last, so that a hanging or failing comment cannot cost the outputs.
if [[ -n "$time_stop_reason" ]]; then
  comment_file="$(mktemp)"
  printf 'Self-fix stopped: %s\n' "$time_stop_reason" > "$comment_file"
  forge_pr_comment "$PR_NUMBER" "$comment_file" >/dev/null ||
    printf '::warning::self-fix-loop: could not comment on PR #%s about the time stop\n' "$PR_NUMBER"
  rm -f "$comment_file"
fi
