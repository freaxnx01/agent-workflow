#!/usr/bin/env bash
#
# classify-billing.sh — Pick which Claude OAuth secret an issue's run bills to
# (#824), from its `billing:*` labels.
#
#   billing:team      -> team   (CLAUDE_CODE_OAUTH_TOKEN_TEAM)
#   billing:personal  -> personal (CLAUDE_CODE_OAUTH_TOKEN_PERSONAL)
#   anything else     -> default (CLAUDE_CODE_OAUTH_TOKEN)
#
# Falls back to `default` — with a `::warning::` annotation, never a failure —
# when both labels are present, or when the labelled secret is not configured.
# The script only sees presence flags, never a token value.
#
# Optional environment variables:
#   ISSUE_LABELS        Newline- or space-separated labels. If set (even empty),
#                       skips the `gh issue view` call. Used by Layer-1 tests.
#   ISSUE_NUMBER        Issue number; required when ISSUE_LABELS is unset.
#   REPO                owner/repo (default: $GITHUB_REPOSITORY).
#   HAS_TEAM_TOKEN      "true"/"false": CLAUDE_CODE_OAUTH_TOKEN_TEAM is set.
#   HAS_PERSONAL_TOKEN  "true"/"false": CLAUDE_CODE_OAUTH_TOKEN_PERSONAL is set.
#                       Unset counts as "false".
#
# Output:
#   Writes `billing=<team|personal|default>` and `reason=<text>` to
#   $GITHUB_OUTPUT when set, and prints `chosen: <billing> (<reason>)`.
#
# Exit codes:
#   0  success
#   2  neither ISSUE_LABELS nor ISSUE_NUMBER set (or REPO missing when fetching)
set -euo pipefail
IFS=$'\n\t'

if [[ -z "${ISSUE_LABELS+x}" ]]; then
  if [[ -z "${ISSUE_NUMBER:-}" ]]; then
    printf 'error: ISSUE_LABELS or ISSUE_NUMBER must be set\n' >&2
    exit 2
  fi
  REPO="${REPO:-${GITHUB_REPOSITORY:-}}"
  if [[ -z "$REPO" ]]; then
    printf 'error: REPO or GITHUB_REPOSITORY must be set\n' >&2
    exit 2
  fi
  ISSUE_LABELS="$(gh issue view "$ISSUE_NUMBER" --repo "$REPO" --json labels --jq '.labels[].name')"
fi

want_team=false
want_personal=false
while IFS= read -r label; do
  # IFS excludes space; split space-separated labels explicitly.
  for word in ${label//[[:space:]]/$'\n'}; do
    case "$word" in
      billing:team)     want_team=true ;;
      billing:personal) want_personal=true ;;
    esac
  done
done <<< "$ISSUE_LABELS"

chosen=default
reason='no billing label'

if [[ "$want_team" == true && "$want_personal" == true ]]; then
  reason='conflicting billing:team and billing:personal labels'
  printf '::warning::%s; using the default token\n' "$reason"
elif [[ "$want_team" == true ]]; then
  if [[ "${HAS_TEAM_TOKEN:-false}" == true ]]; then
    chosen=team; reason='label billing:team'
  else
    reason='billing:team set but CLAUDE_CODE_OAUTH_TOKEN_TEAM is not configured'
    printf '::warning::%s; using the default token\n' "$reason"
  fi
elif [[ "$want_personal" == true ]]; then
  if [[ "${HAS_PERSONAL_TOKEN:-false}" == true ]]; then
    chosen=personal; reason='label billing:personal'
  else
    reason='billing:personal set but CLAUDE_CODE_OAUTH_TOKEN_PERSONAL is not configured'
    printf '::warning::%s; using the default token\n' "$reason"
  fi
fi

printf 'chosen: %s (%s)\n' "$chosen" "$reason"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'billing=%s\n' "$chosen" >> "$GITHUB_OUTPUT"
  printf 'reason=%s\n' "$reason" >> "$GITHUB_OUTPUT"
fi
