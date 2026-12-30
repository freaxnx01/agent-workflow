#!/usr/bin/env bash
#
# clear-review-blocked.sh — Take the stale refusal label off the originating
# issue once a gate has promoted its PR (#846). The counterpart of
# post-auto-review-block.sh, which stamps `ai:review-blocked` or
# `ai:review-failed` (#490); a promotion makes either one untrue.
# `ai:runner-blocked` is a different signal (runner toolchain) and stays.
#
# The edit is unconditional: removing a label the issue does not carry is a
# no-op. A label missing from the REPO is not: gh then refuses the whole edit,
# so both are created first, best effort.
#
# Required environment variables:
#   REPO          owner/repo
#
# Optional environment variables:
#   ISSUE_NUMBER  Originating issue. Empty → nothing to clear.
#   GH_TOKEN      (or ambient gh auth) Not required: it is empty under act,
#                 where the gh mock carries the calls.
#
# Exit codes:
#   0  cleared, nothing to clear, or gh failed (a ::warning:: says so — the
#      promotion has already happened and must not be reported as failed)
#   2  REPO missing
set -euo pipefail
IFS=$'\n\t'

if [[ -z "${REPO:-}" ]]; then
  printf 'error: REPO must be set\n' >&2
  exit 2
fi

ISSUE_NUMBER="${ISSUE_NUMBER:-}"
if [[ -z "$ISSUE_NUMBER" ]]; then
  printf 'clear-review-blocked: no issue number — skipping\n'
  exit 0
fi

# Same colour and descriptions as ensure-issue-labels.sh.
ensure_label() {
  gh label create "$1" --repo "$REPO" --color D73A4A --description "$2" \
    >/dev/null 2>&1 || true
}

ensure_label ai:review-blocked 'Auto-review left the PR draft; human action required'
ensure_label ai:review-failed 'Review could not run to a verdict; human look needed'

if ! err="$(gh issue edit "$ISSUE_NUMBER" --repo "$REPO" \
     --remove-label ai:review-blocked --remove-label ai:review-failed 2>&1 >/dev/null)"; then
  # One line: a newline would end the workflow command and lose the rest.
  printf '::warning::could not clear review-block labels on #%s: %s\n' \
    "$ISSUE_NUMBER" "$(tr -s '\r\n' '  ' <<<"$err")"
fi
