#!/usr/bin/env bash
#
# autopilot-candidates.sh — sourced, not executed.
#   autopilot_candidates <owner/repo> <limit>
#
# Writes the issue numbers the unattended lane may enrich, one per line, at most
# <limit> of them. Query-only: reads GitHub and writes nothing.
#
# Order: issues in the milestone with the earliest due date first, then later
# due dates, then undated milestones and no milestone; oldest first within each
# group. bridge dispatch only dispatches the earliest-due open milestone, so
# enriching in age order spends the lane on issues nothing will implement.
#
# An issue is a candidate iff all of:
#   - open, and carries needs-enrichment              (both filtered server-side)
#   - carries none of: parked, enrichment-ongoing, needs-human, ai-implement,
#     roadmap (deferred on purpose; /roadmap promotes it into a milestone first)
#   - has a non-whitespace body
#
# enrichment-ongoing is an *exclusion only*. /enrich owns that lock and acquires
# it itself; a caller that pre-applied it would make every enrich session think
# it had lost a race. needs-human is what stops the lane re-enriching an issue a
# human has already been asked to decide on.
#
# Returns non-zero if the gh query fails. Requires: gh (authenticated), jq.
set -euo pipefail
IFS=$'\n\t'

autopilot_candidates() {
  local repo="$1" limit="$2" json

  json="$(gh issue list --repo "$repo" --state open --label needs-enrichment \
            --limit 500 --json number,body,createdAt,labels,milestone)" || return 1

  printf '%s' "$json" | jq -r --argjson limit "$limit" '
    [ .[]
      | select(((.body // "") | gsub("\\s"; "") | length) > 0)
      | select(
          [.labels[].name]
          | any(. == "parked"
                or . == "enrichment-ongoing"
                or . == "needs-human"
                or . == "ai-implement"
                or . == "roadmap")
          | not
        )
    ]
    | sort_by([(.milestone.dueOn // "9999"), .createdAt])
    | .[:$limit]
    | .[].number
  '
}
