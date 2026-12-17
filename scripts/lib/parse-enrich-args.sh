#!/usr/bin/env bash
#
# parse-enrich-args.sh — sourced, not executed.
#   parse_enrich_args <arguments>
#   Parses: <issue-number> [--quick] [--headless] [--accept-low] [--autopilot]
#   Outputs: "ISSUE=<n>", "QUICK=yes|no", "HEADLESS=yes|no",
#   "ACCEPT_LOW=yes|no", "ENRICHED_BY=autopilot|headless|interactive" and
#   "ENRICH_MODE=quick|full" on separate lines.
#   --headless implies --quick. --accept-low only matters with --headless (#550).
#   --autopilot only marks the enrichment's provenance, which /enrich records in
#   the plan section for /ai-stats (#843).
#   Returns 1 if issue number is missing or non-numeric; 0 on success.
set -euo pipefail
IFS=$'\n\t'

parse_enrich_args() {
  local args="$1"
  local issue quick headless accept_low autopilot enriched_by mode

  # Extract issue number: remove flags, strip leading #
  issue=$(echo "$args" | tr ' ' '\n' | grep -v '^--' | tr -d '#' | head -1)

  # Check for --quick flag
  quick=$(echo "$args" | grep -q -- '--quick' && echo yes || echo no)

  # Check for --headless flag
  headless=$(echo "$args" | grep -q -- '--headless' && echo yes || echo no)

  # Check for --accept-low (#550): the per-repo [low] policy, passed by the
  # autopilot driver from the operator's host config.
  accept_low=$(echo "$args" | grep -q -- '--accept-low' && echo yes || echo no)

  # Check for --autopilot (#843): set only by the autopilot enrich wrappers, so
  # that /enrich can stamp the plan section with who made it.
  autopilot=$(echo "$args" | grep -q -- '--autopilot' && echo yes || echo no)

  # --headless implies --quick. Headless cannot answer the approval gate, so
  # the non-quick combination would block forever with nobody there to unblock
  # it; making it unrepresentable is cheaper than detecting it later.
  [[ "$headless" == yes ]] && quick=yes

  # Enrichment provenance (#843). Resolved here rather than in /enrich so the
  # precedence lives in one tested place: an autopilot run is also headless, and
  # the more specific source wins.
  if [[ "$autopilot" == yes ]]; then
    enriched_by=autopilot
  elif [[ "$headless" == yes ]]; then
    enriched_by=headless
  else
    enriched_by=interactive
  fi
  if [[ "$quick" == yes ]]; then mode=quick; else mode=full; fi

  # Validate issue is numeric
  if [[ -z "$issue" ]] || ! [[ "$issue" =~ ^[0-9]+$ ]]; then
    echo "ISSUE=" >&2
    echo "QUICK=$quick" >&2
    echo "HEADLESS=$headless" >&2
    echo "ACCEPT_LOW=$accept_low" >&2
    echo "ENRICHED_BY=$enriched_by" >&2
    echo "ENRICH_MODE=$mode" >&2
    return 1
  fi

  echo "ISSUE=$issue"
  echo "QUICK=$quick"
  echo "HEADLESS=$headless"
  echo "ACCEPT_LOW=$accept_low"
  echo "ENRICHED_BY=$enriched_by"
  echo "ENRICH_MODE=$mode"
}
