#!/usr/bin/env bash
#
# promote-human-merge.sh — human-merge lane promotion (ADR-004, #263).
#
# Promotes the draft PR to ready and comments. It claims the promotion only after
# isDraft reads back false (#788): github.token is refused
# markPullRequestReadyForReview on an App-authored PR, and a swallowed failure
# told the human "promoted to ready" about a PR that was still a draft. When the reviewer reported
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
#   GH_TOKEN      token for reading isDraft and for `gh pr ready` (or ambient gh
#                 auth) — the App token where the consumer configured one. Not required: `act` runs the gates
#                 with no GITHUB_TOKEN, so `${{ github.token }}` is empty there
#                 and the gh mock carries the call — a hard requirement would
#                 fail the whole Layer-2 gate job on a token it never needs.
#   COMMENT_TOKEN token for the comment and the label; defaults to GH_TOKEN. The
#                 workflows pass github.token, so the comment's author stays
#                 github-actions[bot].
#   UNVERIFIABLE  JSON array of {item, reason}. Empty or `[]` means nothing is
#                 owed. Anything set but unreadable is treated as owed — the
#                 conservative side of a signal that only adds a label.
#
# Exit codes:
#   0   promoted, or already ready (a failed label write is tolerated — a human
#       merges, so it may not fail the job)
#   1   not promoted, or not provably so; or the comment could not be posted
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
ERR_FILE="$(mktemp)"
trap 'rm -f "$BODY_FILE" "$ERR_FILE"' EXIT

# Everything a reader sees goes out as COMMENT_TOKEN; see the header.
bot_gh() { GH_TOKEN="${COMMENT_TOKEN:-${GH_TOKEN:-}}" gh "$@"; }

# --body-file, not --body: the body is multi-line and carries agent text, and
# `printf '%s'` keeps a `%` in an item from being read as a format directive.
post_comment() {
  printf '%s' "$1" > "$BODY_FILE"
  bot_gh pr comment "$PR_NUMBER" --repo "$REPO" --body-file "$BODY_FILE" >/dev/null
}

# A label that does not exist yet fails the whole `pr edit` (#455/#458), so
# create it first. Both calls are best-effort: an unlabelled ready PR is a
# worse outcome than a failed job only for the human reading it, and the
# comment below says the same thing in prose.
label_pr() {
  bot_gh label create "$LABEL" --repo "$REPO" \
    --color "$LABEL_COLOR" --description "$LABEL_DESCRIPTION" >/dev/null 2>&1 || true
  if ! bot_gh pr edit "$PR_NUMBER" --repo "$REPO" --add-label "$LABEL" >/dev/null 2>&1; then
    printf '::warning title=Label not applied::could not add %s to PR #%s\n' "$LABEL" "$PR_NUMBER"
  fi
}

owed_comment() {
  printf '%s\n\n%s\n\n%s\n' \
    "Reviewed ✓ — promoted to ready, but verification is still owed: this repo's test gate could not be run by the reviewer." \
    "$1" \
    "Labelled \`$LABEL\` — remove the label once the items above are verified. Merge is yours."
}

failure_comment() {
  printf 'Reviewed ✓ — but promoting this PR to ready failed: %s\n\n' "$1"
  if [[ -n "$items" ]]; then
    printf "Verification is also still owed: this repo's test gate could not be run by the reviewer.\n\n%s\n\n" "$items"
  fi
  # shellcheck disable=SC2016  # literal Markdown backticks
  printf 'Mark it ready by hand (`gh pr ready %s`). Merge is yours.\n' "$PR_NUMBER"
}

# One line: a newline would end the workflow command and lose the rest.
last_error() { tr -s '\r\n' '  ' < "$ERR_FILE" | sed 's/ *$//'; }

fail_promotion() {
  local reason="${1:-gh gave no error text}"
  printf '::error title=Promote to ready failed::PR #%s: %s\n' "$PR_NUMBER" "${reason//%/%25}"
  # The human promotes and merges from here, so what is owed must not be lost.
  if [[ -n "$items" ]]; then label_pr; fi
  if ! post_comment "$(failure_comment "$reason")" 2>"$ERR_FILE"; then
    printf '::warning title=Comment not posted::%s\n' "$(last_error)"
  fi
  exit 1
}

read_is_draft() {
  gh pr view "$PR_NUMBER" --repo "$REPO" --json isDraft --jq .isDraft 2>"$ERR_FILE"
}

ensure_ready() {
  local draft
  draft="$(read_is_draft)" || fail_promotion "could not read isDraft: $(last_error)"
  if [[ "$draft" == false ]]; then return 0; fi
  [[ "$draft" == true ]] || fail_promotion "unexpected isDraft value '$draft'"
  gh pr ready "$PR_NUMBER" --repo "$REPO" 2>"$ERR_FILE" || fail_promotion "$(last_error)"
  draft="$(read_is_draft)" || fail_promotion "could not read isDraft back: $(last_error)"
  [[ "$draft" == false ]] || fail_promotion "still a draft after gh pr ready (isDraft '$draft')"
}

items="$(owed_items)"
ensure_ready

if [[ -z "$items" ]]; then
  post_comment "$PLAIN_COMMENT"
  exit 0
fi

label_pr
post_comment "$(owed_comment "$items")"
