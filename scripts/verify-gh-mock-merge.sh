#!/usr/bin/env bash
#
# verify-gh-mock-merge.sh — Inspect the gh-mock invocation log and emit
# `merge-attempted=true|false`, `ready-attempted=true|false`,
# `outcome-label=<label>` and `cleared-labels=<label,…>` to
# $GITHUB_OUTPUT. Called by the `ai_review_ai_merge` job's final step under
# stub-review-verdict mode (the issue-#16 act test's assertion surface).
# The ai_review_human_merge job uses `ready-attempted` to distinguish the
# approve path (ready=true, merge=false) from the block path (both false).
#
# The mock log is written by tests/mocks/gh (one space-joined argv line
# per invocation, always exits 0). We grep for an invocation that starts
# with `pr merge ` or `pr ready ` — exact-match-at-line-start so those
# subcommands in any other position (e.g. inside a body string) don't
# false-positive.
#
# Required environment variables:
#   GH_MOCK_LOG  Path to the mock log file.
#
# Exit codes:
#   0  evaluated cleanly (merge-attempted, ready-attempted, outcome-label and
#      cleared-labels reflect the log)
set -euo pipefail
IFS=$'\n\t'

log="${GH_MOCK_LOG:-}"

if [[ -n "$log" && -r "$log" ]] && grep -qE '^pr merge ' "$log"; then
  attempted=true
else
  attempted=false
fi

printf 'merge-attempted=%s\n' "$attempted"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'merge-attempted=%s\n' "$attempted" >> "$GITHUB_OUTPUT"
fi

# The human-merge flow promotes the draft with `gh pr ready` (no merge). Report
# whether that happened so the act assertions can distinguish the
# approve path (ready=true, merge=false) from the block path (both false).
if [[ -n "$log" && -r "$log" ]] && grep -qE '^pr ready ' "$log"; then
  ready=true
else
  ready=false
fi

printf 'ready-attempted=%s\n' "$ready"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'ready-attempted=%s\n' "$ready" >> "$GITHUB_OUTPUT"
fi

# post-auto-review-block.sh picks one of ai:review-blocked / ai:review-failed
# depending on WHY the refusal happened (#490). Report which one it applied so
# an act scenario can assert the distinction instead of only "no merge".
outcome_label=''
if [[ -n "$log" && -r "$log" ]]; then
  outcome_label="$(sed -n 's/^issue edit .* --add-label \([^ ]*\).*/\1/p' "$log" | tail -n1)"
fi

printf 'outcome-label=%s\n' "$outcome_label"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'outcome-label=%s\n' "$outcome_label" >> "$GITHUB_OUTPUT"
fi

# clear-review-blocked.sh takes stale outcome labels off after a promotion
# (#846). Every label removed from an issue, in log order, comma-joined.
cleared_labels=''
if [[ -n "$log" && -r "$log" ]]; then
  cleared_labels="$(awk '/^issue edit / {
      for (i = 1; i < NF; i++)
        if ($i == "--remove-label" && !seen[$(i + 1)]++) out = out (out ? "," : "") $(i + 1)
    } END { print out }' "$log")"
fi

printf 'cleared-labels=%s\n' "$cleared_labels"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'cleared-labels=%s\n' "$cleared_labels" >> "$GITHUB_OUTPUT"
fi

printf 'gh-mock log contents:\n'
if [[ -r "$log" ]]; then
  cat "$log"
else
  printf '(empty or unreadable)\n'
fi
