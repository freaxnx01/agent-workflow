#!/usr/bin/env bash
#
# classify-agent-timeout.sh — pick the agent step's wall-clock cap (#311).
#
# classify-turns.sh sizes the turn budget from the plan, but the wall-clock cap
# used to be a fixed 10 minutes. A 120-turn run was killed on time after 46
# turns. This derives the cap from the turn budget instead:
#
#   turns   <= 50 or unknown   <= 80   <= 120   > 120
#   minutes 10                 20      30       40
#
# The derived cap stays 5 minutes below the job cap, so the agent step trips
# first and the rest of the job still runs. An explicit claude-timeout-minutes
# always wins and is not clamped, like classify-turns.sh's label override.
#
# Pure arithmetic, no gh: it runs on every path, stub mode included, so the
# step timeouts that read its output always have a value.
#
# Required env:
#   CLAUDE_TIMEOUT_MINUTES  inputs.claude-timeout-minutes; 0 = derive the cap
#   JOB_TIMEOUT_MINUTES     inputs.timeout-minutes, a positive integer
# Optional env:
#   TURNS                   turn budget from classify-turns.sh; empty or
#                           non-integer counts as unknown
# Outputs ($GITHUB_OUTPUT when set, always stdout):
#   minutes=<N>, reason=<text>
# Exit codes: 0 decided; 2 missing or invalid required env.
set -euo pipefail
IFS=$'\n\t'

JOB_MARGIN_MINUTES=5

usage_error() {
  printf 'error: %s\n' "$1" >&2
  exit 2
}

# No leading zeros: (( )) and the runner would read 08 differently.
if [[ ! "${CLAUDE_TIMEOUT_MINUTES:-}" =~ ^(0|[1-9][0-9]*)$ ]]; then
  usage_error 'CLAUDE_TIMEOUT_MINUTES must be 0 (auto) or a positive integer'
fi
if [[ ! "${JOB_TIMEOUT_MINUTES:-}" =~ ^[1-9][0-9]*$ ]]; then
  usage_error 'JOB_TIMEOUT_MINUTES must be a positive integer'
fi

TURNS="${TURNS:-}"
if [[ "$TURNS" =~ ^[0-9]+$ ]]; then TURNS="$((10#$TURNS))"; else TURNS=''; fi

# tier_minutes <turns> — the table above; an empty budget is the lowest tier
tier_minutes() {
  local turns="${1:-0}"
  if   (( turns <= 50 ));  then printf '10\n'
  elif (( turns <= 80 ));  then printf '20\n'
  elif (( turns <= 120 )); then printf '30\n'
  else                          printf '40\n'
  fi
}

# ceiling_minutes — the longest derived cap the job leaves room for, at least 1
ceiling_minutes() {
  local ceiling=$(( JOB_TIMEOUT_MINUTES - JOB_MARGIN_MINUTES ))
  if (( ceiling < 1 )); then ceiling=1; fi
  printf '%s\n' "$ceiling"
}

# emit <minutes> <reason>
emit() {
  printf '::notice title=Agent budget::%s turns, %s-minute wall-clock cap (%s)\n' \
    "${TURNS:-?}" "$1" "$2"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'minutes=%s\nreason=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"
  fi
  printf 'minutes=%s\nreason=%s\n' "$1" "$2"
}

if [[ "$CLAUDE_TIMEOUT_MINUTES" != 0 ]]; then
  emit "$CLAUDE_TIMEOUT_MINUTES" 'input claude-timeout-minutes'
  exit 0
fi

minutes="$(tier_minutes "$TURNS")"
ceiling="$(ceiling_minutes)"
reason='auto: no turn budget'
if [[ -n "$TURNS" ]]; then reason="auto: $TURNS turns"; fi

if (( minutes > ceiling )); then
  printf '::warning title=Agent wall-clock clamped::the turn budget asks for %s minutes, but the job cap (timeout-minutes: %s) leaves only %s; raise timeout-minutes to give the agent the full time\n' \
    "$minutes" "$JOB_TIMEOUT_MINUTES" "$ceiling"
  minutes="$ceiling"
  reason="$reason, clamped to job cap"
fi
emit "$minutes" "$reason"
