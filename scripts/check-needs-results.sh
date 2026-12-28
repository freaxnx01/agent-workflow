#!/usr/bin/env bash
#
# check-needs-results.sh — fail unless every job in a `needs` object succeeded.
#
# GitHub skips a job whose `needs:` was cancelled, and a skipped job reads as a
# passing check, so a test scenario that never ran looks green (#530). A final
# gate job runs this over all the others; anything but `success` is an offender.
#
# Env:
#   NEEDS_JSON  the `toJSON(needs)` object:
#               {"<job-id>": {"result": "...", "outputs": {...}}, ...}
#
# Stdout: one `::error::<job-id> result=<result>` line per offender, sorted by
# job id, or `all <n> jobs succeeded`.
#
# Exit codes:
#   0  every job's result is `success`
#   1  at least one job's result is not `success`
#   2  NEEDS_JSON is unset, not a JSON object, or empty — a gate wired to
#      nothing must not look like success
set -euo pipefail
IFS=$'\n\t'

NEEDS_JSON="${NEEDS_JSON:-}"

# The explicit empty check: `jq -e` on empty input exits 0 on jq < 1.7.
if [[ -z "$NEEDS_JSON" ]] ||
  ! jq -e 'type == "object" and length > 0' <<<"$NEEDS_JSON" >/dev/null 2>&1; then
  printf 'error: NEEDS_JSON must be a non-empty JSON object (toJSON(needs))\n' >&2
  exit 2
fi

offenders="$(jq -r '
  to_entries | sort_by(.key)[]
  | select(.value.result != "success")
  | "::error::\(.key) result=\(.value.result)"
' <<<"$NEEDS_JSON")"

if [[ -n "$offenders" ]]; then
  printf '%s\n' "$offenders"
  exit 1
fi

printf 'all %d jobs succeeded\n' "$(jq 'length' <<<"$NEEDS_JSON")"
