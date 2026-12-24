#!/usr/bin/env bash
#
# classify-turns.sh — Pick max_turns for an issue. Two-stage decision,
# mirroring classify-task.sh's model triage:
#
#   1. Explicit override via a `turns:<N>` label on the issue (N one of
#      50/80/120/160). This always wins.
#   2. Heuristic over the issue body — counts `## Task` or `### Task`
#      headings under an `## Implementation Plan` section (writing-plans, the
#      skill /enrich invokes, emits h2; a hand-written or pasted-in plan may
#      use h3). More tasks means more file edits + test runs + a regression
#      pass before the agent can commit/push/open a PR, so it needs a bigger
#      budget. An issue with NO Implementation Plan section at all (never
#      enriched) gets UNPLANNED_MAX_TURNS instead -- and so does a plan
#      section with zero countable task headings (#297), since its size is
#      equally unknown -- see below.
#
# An un-enriched issue is not a small issue. With no plan, the agent has to do
# the discovery an enriched plan would have handed it -- reading the codebase,
# deciding the approach, sizing the change -- before it can edit anything, so
# it needs MORE budget than a planned issue, not less. #260 and #262 were both
# dispatched with no Implementation Plan, both landed on the 50-turn default,
# and both burned 50/50 turns without opening a PR ($4.62 for nothing). Hence
# UNPLANNED_MAX_TURNS (120), matching the 4-task tier rather than the floor.
# An explicit `turns:<N>` label still wins, so an operator who knows an
# un-enriched issue really is a one-liner can size it back down.
#
# Tiers tuned from one real run (game-tschau-sepp#9): a 4-task enriched plan
# actually used 110 turns to succeed, after failing outright at a 30-turn
# cap (all edits done, nothing committed — see agent-implement.yml's
# max-turns description for the full story). Thin evidence (n=1), but the
# cost is asymmetric: running out loses all uncommitted work, overshooting
# just costs a bit more compute. Err generous; revisit as more real runs land.
#
# Required environment variables:
#   ISSUE_NUMBER  GitHub issue number
#   REPO          owner/repo (default: $GITHUB_REPOSITORY)
#   GH_TOKEN      (or ambient gh auth)
#
# Optional environment variables:
#   DEFAULT_MAX_TURNS  Budget for an Implementation Plan holding exactly one
#                      task heading.
#                      Default: 50 (matches agent-implement.yml's own default).
#   UNPLANNED_MAX_TURNS  Budget when the issue has no Implementation Plan
#                      section, or one with no countable task headings.
#                      Default: 120.
#   ISSUE_LABELS       Newline- or space-separated labels. If set, skips the
#                      `gh issue view --json labels` call. Used by tests.
#   ISSUE_BODY         Free-form issue title+body string. If set, skips the
#                      `gh issue view --json title,body` call. Used by tests.
#
# Output:
#   Writes `turns=<N>` and `reason=<text>` to $GITHUB_OUTPUT when set,
#   and prints a one-line `chosen: <N> (<reason>)` summary to stdout.
#
# Exit codes:
#   0  success
#   2  required env missing
set -euo pipefail
IFS=$'\n\t'

require_env() {
  if [[ -z "${!1:-}" ]]; then
    printf 'error: %s must be set\n' "$1" >&2
    exit 2
  fi
}

require_env ISSUE_NUMBER
REPO="${REPO:-${GITHUB_REPOSITORY:-}}"
if [[ -z "$REPO" ]]; then
  printf 'error: REPO or GITHUB_REPOSITORY must be set\n' >&2
  exit 2
fi

DEFAULT_MAX_TURNS="${DEFAULT_MAX_TURNS:-50}"
UNPLANNED_MAX_TURNS="${UNPLANNED_MAX_TURNS:-120}"

# --- 1) explicit override label -------------------------------------------

# `+x` tests whether the variable is SET, not whether it is non-empty.
# An issue with no labels -- or an Azure DevOps work item with no tags or
# description -- yields an empty but injected value, and `-z` would treat
# that as "not injected" and fall back to a forge call. On GitHub that is a
# wasted round trip; on a forge gh cannot reach it is fatal. See #253.
if [[ -z "${ISSUE_LABELS+x}" ]]; then
  ISSUE_LABELS="$(gh issue view "$ISSUE_NUMBER" --repo "$REPO" --json labels --jq '.labels[].name')"
fi

chosen=''
reason=''
while IFS= read -r label; do
  case "$label" in
    turns:50)  chosen=50;  reason='label turns:50' ;;
    turns:80)  chosen=80;  reason='label turns:80' ;;
    turns:120) chosen=120; reason='label turns:120' ;;
    turns:160) chosen=160; reason='label turns:160' ;;
  esac
done <<< "$ISSUE_LABELS"

# --- 2) heuristic over title+body -----------------------------------------

if [[ -z "$chosen" ]]; then
  # `+x` tests whether the variable is SET, not whether it is non-empty.
  # An issue with no labels -- or an Azure DevOps work item with no tags or
  # description -- yields an empty but injected value, and `-z` would treat
  # that as "not injected" and fall back to a forge call. On GitHub that is a
  # wasted round trip; on a forge gh cannot reach it is fatal. See #253.
  if [[ -z "${ISSUE_BODY+x}" ]]; then
    ISSUE_BODY="$(gh issue view "$ISSUE_NUMBER" --repo "$REPO" --json title,body --jq '.title + "\n" + .body')"
  fi

  # Feed grep via a here-string, NOT `printf ... | grep -q`. `grep -q` exits
  # on its first match, so the writer is often still going: printf then dies
  # of SIGPIPE and `set -o pipefail` turns a SUCCESSFUL match into a false
  # condition, silently downgrading a big enriched plan to the default
  # budget. Lost ~42% of the time on the 57KB body of #280 (which burned a
  # full run at 50 turns instead of 160). A here-string has no pipe and no
  # race. See tests/fixtures/issue-body-large-plan.md.
  if grep -qi '^## Implementation Plan' <<< "$ISSUE_BODY"; then
    # `grep -c` exits 1 on zero matches (a plan with no numbered task headings
    # at all) -- under set -euo pipefail that would kill this whole script
    # silently before it writes anything to $GITHUB_OUTPUT, aborting the
    # implement job before the implementer ever runs. `-c` still prints "0"
    # on no match; the `|| true` only neutralizes the exit code.
    #
    # Accept `## Task N` as well as `### Task N`. writing-plans emits h2 and
    # the pipeline counted h3 only, so a fully enriched plan could land with
    # task_count=0 and silently take the floor budget -- #354 died at 51
    # turns against a 50 cap with a 6-task plan that should have earned 160
    # (#359).
    task_count="$(grep -cE '^#{2,3} Task [0-9]+' <<< "$ISSUE_BODY" || true)"
    if   (( task_count >= 6 )); then chosen=160; reason="heuristic: ${task_count} plan tasks"
    elif (( task_count >= 4 )); then chosen=120; reason="heuristic: ${task_count} plan tasks"
    elif (( task_count >= 2 )); then chosen=80;  reason="heuristic: ${task_count} plan tasks"
    elif (( task_count == 1 )); then
      chosen="$DEFAULT_MAX_TURNS"; reason="heuristic: ${task_count} plan task(s), default budget enough"
    else
      # An Implementation Plan with no countable tasks is nearly always a
      # heading-level mismatch (#359), not a genuinely task-free plan. Its
      # size is unknown, exactly like a missing plan, so budget it up like
      # one (#297) -- the floor here is what let #354 burn a run. Say so too:
      # silence is what made the old floor invisible.
      chosen="$UNPLANNED_MAX_TURNS"
      reason='heuristic: plan present but no countable task headings, budgeting for discovery'
      printf 'warn: an Implementation Plan section is present but has no countable "## Task N" / "### Task N" headings; using the discovery budget of %s\n' \
        "$UNPLANNED_MAX_TURNS" >&2
      printf '::warning::Implementation Plan has no countable task headings; budget defaulted to %s turns\n' \
        "$UNPLANNED_MAX_TURNS"
    fi
  else
    chosen="$UNPLANNED_MAX_TURNS"
    reason='heuristic: no Implementation Plan section found, budgeting for discovery'
  fi
fi

printf 'chosen: %s (%s)\n' "$chosen" "$reason"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'turns=%s\n'  "$chosen" >> "$GITHUB_OUTPUT"
  printf 'reason=%s\n' "$reason" >> "$GITHUB_OUTPUT"
fi
