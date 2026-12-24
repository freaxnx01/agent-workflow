#!/usr/bin/env bash
#
# check-plan-loss.sh — name the plan files a self-fix dropped (#1064). Query
# only: no network, no writes.
#
# A self-fix iteration reverted a whole plan task to satisfy a low-severity
# "mixed scope" note, and the re-review approved the shrunken diff because it
# no longer saw what was gone (#1059). This compares the PR's changed files
# before and after the fix against the paths the issue's Implementation Plan
# names: a path the PR used to change and no longer does is work the fix
# removed.
#
# Per file, not per task, on purpose: check-plan-coverage.sh counts a task as
# landed when any one of its files changed, so a partly reverted task grades
# complete there and is still caught here.
#
# Env (required):
#   ISSUE_BODY_FILE    the issue body carrying the plan
#   BEFORE_FILES_FILE  the PR's changed paths before the fix, one per line
#   AFTER_FILES_FILE   the PR's changed paths after the fix, one per line
#
# Stdout:
#   one `<task><TAB><path>` line per plan path that is in BEFORE and not in
#   AFTER, sorted by task number then path, without duplicates. Empty when the
#   fix lost nothing — including when the body has no readable plan.
#
# Exit codes:
#   0  checked (lost anything or not)
#   2  usage error: an input unset or unreadable
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/plan-scope.sh
source "$SCRIPT_DIR/lib/plan-scope.sh"

usage_error() { printf 'error: %s\n' "$1" >&2; exit 2; }

for var in ISSUE_BODY_FILE BEFORE_FILES_FILE AFTER_FILES_FILE; do
  [[ -n "${!var:-}" && -r "${!var:-}" ]] \
    || usage_error "$var must name a readable file"
done

lost() {
  local kind task path records
  records="$(plan_records "$ISSUE_BODY_FILE")"
  while IFS=$'\t' read -r kind task path; do
    [[ "$kind" == "F" && -n "$path" ]] || continue
    # Whole-line literal matches: a plan path is a repo-relative path, and a
    # substring match would read `scripts/a.sh` as still changed because
    # `scripts/a.sh.bak` is.
    grep -qxF -- "$path" "$BEFORE_FILES_FILE" || continue
    grep -qxF -- "$path" "$AFTER_FILES_FILE" && continue
    printf '%s\t%s\n' "$task" "$path"
  done <<< "$records"
}

lost | sort -t$'\t' -k1,1n -k2,2 -u
