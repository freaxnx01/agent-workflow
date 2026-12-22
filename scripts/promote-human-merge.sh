#!/usr/bin/env bash
#
# promote-human-merge.sh — human-merge lane promotion (ADR-004, #263).
#
# Promotes the draft PR to ready and comments. When the reviewer reported
# test-gate checks it could not run (UNVERIFIABLE, a JSON array of
# {item, reason}), it also labels the PR needs-manual-verification and names
# what is owed. With nothing owed the comment is exactly the pre-#263 wording,
# so repos whose gate is machine checks see no change at all.
#
# The label is advisory, never a gate: after a self-fix pass UNVERIFIABLE comes
# from a job an agent ran in and is therefore forgeable (#535). Forging it can
# only add or suppress a label and some comment text — a human still merges in
# this lane — so nothing here decides whether to promote.
#
# Required environment variables:
#   REPO        owner/repo
#   PR_NUMBER   PR to promote
#
# Optional environment variables:
#   GH_TOKEN      token for `gh` (or ambient gh auth), as for every other
#                 gh-calling script here. Not required: `act` runs the gates
#                 with no GITHUB_TOKEN, so `${{ github.token }}` is empty there
#                 and the gh mock carries the call — a hard requirement would
#                 fail the whole Layer-2 gate job on a token it never needs.
#   UNVERIFIABLE  JSON array of {item, reason}. Empty or `[]` means nothing is
#                 owed. Anything set but unreadable is treated as owed — the
#                 conservative side of a signal that only adds a label.
#
# Exit codes:
#   0   promoted (a redundant `gh pr ready` and a failed label write are
#       tolerated — a human merges, so neither may fail the job)
#   2   required env missing
set -euo pipefail
IFS=$'\n\t'

require_env() {
  if [[ -z "${!1:-}" ]]; then
    printf 'error: %s must be set\n' "$1" >&2
    exit 2
  fi
}

require_env REPO
require_env PR_NUMBER

LABEL=needs-manual-verification
LABEL_COLOR=FBCA04
LABEL_DESCRIPTION="Promoted to ready, but the repo's manual test gate has not been run — verify before merging"
PLAIN_COMMENT='Reviewed ✓ — promoted to ready. Merge is yours.'

LOST_LIST='- the review reported verification owed, but its list could not be read'

CAP=10
FIELD_CHARS=300

# One bullet line per owed check, or nothing at all when nothing is owed.
# review-pr.sh already bounds the array it emits; this bounds it again because a
# forged job output reaches here too (#535) and the result becomes an API
# request body. A value that is set but holds no readable item still earns the
# label, with a line saying the list was lost — failing towards the label is the
# conservative side of an advisory signal.
#
# What either bound dropped is said out loud — a trailing count for the items,
# a `…` for a clipped field. A human reading the PR cannot act on owed check 11
# without being told it exists.
owed_items() {
  local owed="${UNVERIFIABLE:-}"
  [[ -n "$owed" ]] || return 0
  if ! jq -e 'type == "array"' <<<"$owed" >/dev/null 2>&1; then
    printf '%s\n' "$LOST_LIST"
    return 0
  fi
  jq -r --arg lost "$LOST_LIST" --argjson cap "$CAP" --argjson chars "$FIELD_CHARS" '
    def clip: tostring | gsub("[\\r\\n]+"; " ")
      | if length > $chars then .[0:($chars - 1)] + "…" else . end;
    if length == 0 then empty
    else
      [ .[]
        | select(type == "object")
        | "- **\(.item // "" | clip)** — \(.reason // "" | clip)" ] as $lines
      | if ($lines | length) == 0 then [$lost]
        elif ($lines | length) > $cap then
          ($lines | .[0:$cap])
          + ["- _(… and \(($lines | length) - $cap) more owed — this list is capped at \($cap).)_"]
        else $lines end
      | .[]
    end' <<<"$owed" 2>/dev/null || printf '%s\n' "$LOST_LIST"
}

BODY_FILE="$(mktemp)"
trap 'rm -f "$BODY_FILE"' EXIT

# --body-file, not --body: the body is multi-line and carries agent text, and
# `printf '%s'` keeps a `%` in an item from being read as a format directive.
post_comment() {
  printf '%s' "$1" > "$BODY_FILE"
  gh pr comment "$PR_NUMBER" --repo "$REPO" --body-file "$BODY_FILE" >/dev/null
}

# A label that does not exist yet fails the whole `pr edit` (#455/#458), so
# create it first. Both calls are best-effort: an unlabelled ready PR is a
# worse outcome than a failed job only for the human reading it, and the
# comment below says the same thing in prose.
label_pr() {
  gh label create "$LABEL" --repo "$REPO" \
    --color "$LABEL_COLOR" --description "$LABEL_DESCRIPTION" >/dev/null 2>&1 || true
  if ! gh pr edit "$PR_NUMBER" --repo "$REPO" --add-label "$LABEL" >/dev/null 2>&1; then
    printf '::warning title=Label not applied::could not add %s to PR #%s\n' "$LABEL" "$PR_NUMBER"
  fi
}

owed_comment() {
  printf '%s\n\n%s\n\n%s\n' \
    "Reviewed ✓ — promoted to ready, but verification is still owed: this repo's test gate could not be run by the reviewer." \
    "$1" \
    "Labelled \`$LABEL\` — remove the label once the items above are verified. Merge is yours."
}

# Tolerate a redundant `gh pr ready` (e.g. PR already ready) — a human still
# merges, so this must not fail the job.
gh pr ready "$PR_NUMBER" --repo "$REPO" || true

items="$(owed_items)"
if [[ -z "$items" ]]; then
  post_comment "$PLAIN_COMMENT"
  exit 0
fi

label_pr
post_comment "$(owed_comment "$items")"
