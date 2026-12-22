#!/usr/bin/env bash
#
# skew-tombstone.sh — the one annotation a retired script name still owes its
# callers (#323).
#
# A consumer that pins `uses: …/agent-implement.yml@vN` but leaves the
# `pipeline-ref` input at its default (`main`) runs vN's *workflow* against
# main's *scripts*. When a script the pinned workflow calls was renamed on
# `main`, the run dies with `bash: …: No such file or directory` and `exit 127`
# — nothing in that points at version skew, so every affected repo rediscovers
# the cause by hand.
#
# The `v1` line is frozen (see scripts/check-major-drift.sh), so no
# workflow-side fix ever reaches a `@v1` consumer; main's scripts are the only
# half still in reach. A tombstone at the retired name turns the bare 127 into
# a named, actionable failure.
#
# Usage:
#   source "$(dirname "${BASH_SOURCE[0]}")/lib/skew-tombstone.sh"
#   skew_tombstone <retired-script-name> <successor-script-name>
#
# Environment:
#   PIPELINE_REF  The ref main's scripts came from, echoed back to the reader
#                 so the message names the half that needs changing. Defaults
#                 to `main`, the input's own default.
#
# Exit codes: never returns — always exits 1.
set -euo pipefail
IFS=$'\n\t'

# skew_tombstone RETIRED SUCCESSOR — print one `::error::` naming the skew and
# exit 1. Deliberately prints no `enabled=true|false` line: callers branch on
# that, and a verdict here would read as a working gate rather than a failure.
skew_tombstone() {
  local retired="$1" successor="$2" ref="${PIPELINE_REF:-main}"

  # No backticks in the text: an annotation is plain text, and they would only
  # cost a blanket SC2016 suppression here.
  printf '::error title=agent-workflow version skew::%s was retired (ADR-009) and now only exists to report this: your workflow calls it, but pipeline-ref=%s ships %s instead. Your uses: ref and pipeline-ref name different versions — pass pipeline-ref matching the ref in your uses: line. See docs/CONSUMER-SETUP.md, "Pinning".\n' \
    "$retired" "$ref" "$successor"
  exit 1
}
