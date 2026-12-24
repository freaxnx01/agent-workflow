#!/usr/bin/env bash
#
# ensure-issue-labels.sh — Ensure the labels the pipeline reads or writes exist
# on the target repository.
#
# Categories:
#   trigger    ai-implement
#              — the user-applied label the consumer `agent.yml` keys its
#                `if:` on to start a run; the pipeline reads it, so ensure it
#                exists (else the very first run can't be triggered)
#   lifecycle  ai:running, ai:done, ai:failed, ai:partial, ctx:medium, ctx:high
#              — written by post-run-report.sh after each run
#   selectors  agent:claude, agent:opencode
#              — read by classify-agent.sh to override the workflow input
#                (see ADR-001 in docs/DECISIONS.md)
#   gates      ai-review-ai-merge, ai-review-human-merge, ai-chain, ai:chain-paused
#              — read by the review flows (epic #3, ADR-009) and
#                chain-dispatch (epic #4) workflows; user-applied opt-ins /
#                kill switch. The pre-ADR-009 names ai-auto-review and
#                ai-pre-preview are still honoured by the gates until v3,
#                but are no longer created here.
#   budget     turns:50, turns:80, turns:120, turns:160
#              — read by classify-turns.sh as an explicit stage-1 override of
#                the task-count heuristic; `gh issue edit --add-label` fails
#                outright on a label that does not exist, so the documented
#                override is unusable until these are created
#   outcome    ai:review-blocked, ai:review-failed, ai:runner-blocked,
#              ai:checks-blocked
#              — ai:review-blocked is written by either review job (ADR-002,
#                epic #3) when the safety envelope or verdict leaves the PR
#                draft. ai:review-failed is written by the same job when the
#                reviewer ran but produced no usable verdict (#490), so the PR
#                has had no review at all. ai:runner-blocked is written when
#                the reviewer never started because the runner toolchain was
#                unmet (#384). ai:checks-blocked is written by post-run-report.sh when
#                the PR's required status checks could not run at all (#364) —
#                a repo misconfiguration, not a verdict, so it is additive and
#                the run's outcome stays ai:done
#   alarm      pipeline-paused, ai:paused
#              — written by pipeline-pause.sh and read by
#                check-pipeline-pause.sh. An OPEN issue carrying this label is
#                the pause state itself (ADR-018): while one exists, no new
#                agent run starts in the repo. The label must exist before the
#                first alarm — `gh issue create --label` fails outright on a
#                missing label, and a failed alarm means a dry key keeps
#                burning dispatches silently (#517). ai:paused marks each
#                issue a pause stopped — the list pipeline-resume.sh
#                re-dispatches (ADR-019); defined in lib/paused-issues.sh
#   intake     needs-enrichment
#              — the intake stamp: written by issue-intake.sh when an issue is
#                opened by hand, by bridge and by /new at creation time, and
#                read by autopilot-candidates.sh as the lane's entry ticket.
#                Defined in lib/intake-label.sh so the two writers cannot
#                drift; seeded here so the per-issue create in issue-intake.sh
#                is a fallback rather than the only definition (#549)
#   coordination enrichment-ongoing, needs-human
#              — enrichment-ongoing is read/written by /enrich (Step 1.5 / 2.5 / 6)
#                to prevent two sessions from concurrently enriching the same issue.
#                needs-human is written by the unattended /autopilot lane (headless
#                /enrich hitting a one-way door, a blocked assumption, or a
#                [low]-confidence assumption; scripts/autopilot.sh's crash/timeout
#                escalation; a failed post-enrichment dispatch write) via
#                `gh issue edit --add-label`, which fails outright on a label that
#                does not exist — so without it the escalation silently drops
#                instead of flagging a human
#   sizing     size:s, size:m, size:l
#              — written by /enrich (Step 6) from the plan's task and file
#                counts, read by bridge's dispatch ladder (sizeRank). Colours,
#                descriptions and thresholds are defined in lib/plan-size.sh so
#                /enrich and this script cannot drift (#694)
#
# Idempotent: existing labels are preserved unchanged (`gh label create` errors
# when the label exists; we never pass `--force`, so consumers who customized
# colors aren't overridden).
#
# One line per label, in three flavours:
#   created: <name>           the create call succeeded
#   present: <name>           the create failed and the label is there already
#   failed: <name>: <reason>  the create failed and the label is NOT there
#
# Which of the last two a failed create gets is decided by ONE forge_label_names
# read after all the creates, never by matching `gh`'s error text — that text is
# not an API, and a wording change would read every existing label as failed
# (#383). If that read itself fails, every failed create counts as `failed:`:
# "could not tell" is reported as the expensive outcome, not the benign one.
# So `present:` and `failed:` lines come after all the `created:` ones, rather
# than inline in registry order.
#
# Required environment variables:
#   REPO      owner/repo (e.g. $GITHUB_REPOSITORY).
#   GH_TOKEN  (or ambient `gh auth`).
#
# Optional environment variables:
#   ENSURE_LABELS_STRICT  set to 1 to exit 64 when any label is `failed:`.
#                         scripts/autopilot.sh sets it, so a repo whose labels
#                         cannot be created is skipped before a paid enrich
#                         session. The implement-job step
#                         (agent-implement.yml "Ensure issue labels exist") and
#                         onboard-consumer.sh leave it unset and keep exiting 0:
#                         `pipeline-ref` defaults to main, so a tag-pinned
#                         consumer can run this script under older workflow
#                         YAML that has no continue-on-error for it.
#
# Exit codes:
#   0   done; without ENSURE_LABELS_STRICT=1 also when a label is `failed:`
#   2   REPO unset
#   64  ENSURE_LABELS_STRICT=1 and at least one label is `failed:` (#383)
set -euo pipefail
IFS=$'\n\t'

# The forge write verbs (#253).
_EIL_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/detect-forge.sh
source "$_EIL_HERE/lib/detect-forge.sh"
# shellcheck source=scripts/lib/forge.sh
source "$_EIL_HERE/lib/forge.sh"
# shellcheck source=scripts/lib/paused-issues.sh
source "$_EIL_HERE/lib/paused-issues.sh"
# shellcheck source=scripts/lib/intake-label.sh
source "$_EIL_HERE/lib/intake-label.sh"
# shellcheck source=scripts/lib/plan-size.sh
source "$_EIL_HERE/lib/plan-size.sh"

if [[ -z "${REPO:-}" ]]; then
  printf 'error: REPO must be set\n' >&2
  exit 2
fi

# Names whose create call failed, and the first stderr line of each. A failed
# create is not yet a verdict: "already exists" fails too. report_failed_creates
# settles each one by reading the label list once (#383).
FAILED_NAMES=()
declare -A FAILED_REASON=()
MISSING=0

create() {
  local name="$1" color="$2" desc="$3" err
  if err="$(forge_label_ensure "$name" "$color" "$desc" 2>&1 >/dev/null)"; then
    printf 'created: %s\n' "$name"
    return 0
  fi
  FAILED_NAMES+=("$name")
  FAILED_REASON["$name"]="${err%%$'\n'*}"
}

report_failed_creates() {
  (( ${#FAILED_NAMES[@]} > 0 )) || return 0
  local names suffix="" name
  if ! names="$(forge_label_names 2>/dev/null)"; then
    names=""
    suffix=" (label list unreadable)"
  fi
  for name in "${FAILED_NAMES[@]}"; do
    if [[ -z "$suffix" ]] && grep -qxF -- "$name" <<<"$names"; then
      printf 'present: %s\n' "$name"
    else
      printf 'failed: %s: %s%s\n' "$name" "${FAILED_REASON[$name]:-unknown error}" "$suffix"
      MISSING=$((MISSING + 1))
    fi
  done
}

create ai-implement 1D76DB 'Trigger the agent-workflow to implement this issue'

create ai:running FBCA04 'Pipeline run in progress'
create ai:done    0E8A16 'Pipeline run completed successfully'
create ai:failed  D73A4A 'Pipeline run failed'
create ai:partial FBCA04 'Pipeline run ended cleanly but plan tasks are missing from the PR'
create ctx:medium FBCA04 'Peak context utilization 50-74%'
create ctx:high   D73A4A 'Peak context utilization 75%+ (consider trimming)'

create agent:claude    0075CA 'Force the Claude Code agent for this run'
create agent:opencode  0075CA 'Force the OpenCode (OpenRouter) agent for this run'

create ai-review-ai-merge     0E8A16 'AI reviews the PR and auto-merges on approve+green'
create ai-review-human-merge  1D76DB 'AI reviews the PR and promotes it to ready; a human merges'
# #263: promote-human-merge.sh stamps this when the reviewer reports a test gate
# it could not run. Same color and description there — keep the two in step.
create needs-manual-verification FBCA04 "Promoted to ready, but the repo's manual test gate has not been run — verify before merging"
create ai-chain        0E8A16 'Eligible for chain-dispatch when blockers resolve'
create ai:chain-paused D73A4A 'Repo-wide kill switch for chain-dispatch'

create 'parked' BFD4F2 'Parked for a human — agent attempt cap reached'

create pipeline-paused B60205 'Pipeline paused — an open issue with this label stops new dispatches'
create "$PAUSED_ISSUE_LABEL" "$PAUSED_ISSUE_LABEL_COLOR" "$PAUSED_ISSUE_LABEL_DESC"

create turns:50  5319E7 'Override the agent turn budget to 50 (classify-turns.sh stage 1)'
create turns:80  5319E7 'Override the agent turn budget to 80 (classify-turns.sh stage 1)'
create turns:120 5319E7 'Override the agent turn budget to 120 (classify-turns.sh stage 1)'
create turns:160 5319E7 'Override the agent turn budget to 160 (classify-turns.sh stage 1)'

# Billing labels (#824): the dispatchers put the host's one on the issue and
# remove the other in the same edit, so both must exist before any dispatch.
create billing:team     C5DEF5 'Bill this run to the team Claude subscription'
create billing:personal C5DEF5 'Bill this run to the personal Claude subscription'

create ai:review-blocked D73A4A 'Auto-review left the PR draft; human action required'

# Four blocked states, deliberately distinct:
#   ai:review-blocked  — the reviewer RAN and refused to promote the PR
#   ai:review-failed   — the reviewer ran but produced no usable verdict (#490)
#   ai:runner-blocked  — the reviewer NEVER STARTED; runner toolchain unmet (#384)
#   ai:checks-blocked  — the PR is fine; its required checks cannot run (#364)
create ai:review-failed D73A4A 'Review could not run to a verdict; human look needed'
create ai:runner-blocked D73A4A 'Review never started — runner toolchain unmet'
create ai:checks-blocked D73A4A 'Required checks cannot run on the pipeline PR'

create "$INTAKE_LABEL" "$INTAKE_LABEL_COLOR" "$INTAKE_LABEL_DESC"

create enrichment-ongoing FBCA04 'Another /enrich session is actively enriching this issue — do not start a second one'
create needs-human D93F0B 'Autopilot could not decide this unattended — a human must resolve it'

for size in s m l; do
  create "size:$size" "$(size_label_color "$size")" "$(size_label_desc "$size")"
done

report_failed_creates
if (( MISSING > 0 )) && [[ "${ENSURE_LABELS_STRICT:-}" == "1" ]]; then
  exit 64
fi
