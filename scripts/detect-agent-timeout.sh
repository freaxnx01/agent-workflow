#!/usr/bin/env bash
#
# detect-agent-timeout.sh — implement_gate's "Detect an agent wall-clock
# timeout" step (#567).
#
# When `Run Claude Code` hits its step-level timeout-minutes, the runner kills
# it before the action writes a result, so the gate imports no evidence and
# import-result-output.sh writes a synthetic error_invalid_evidence result.
# This script tells that case apart from a crash: no valid result, the Claude
# agent, and the time since the trusted pre-agent start marker at or past the
# cap. Every input is trusted (pre-agent outputs, this clock);
# elapsed time includes the post-agent steps, so it can only overstate.
#
# On a timeout it rewrites RESULT_FILE as error_agent_timeout. The result text
# carries no digits (classify-failure.sh reads 5xx as transient); the cap and
# the elapsed time go in their own fields.
#
# Required env:
#   RESULT_FILE            imported result (import-result-output.sh)
#   EVIDENCE_VALID         true|false (import-result-output.sh `valid`)
#   AGENT                  claude|opencode
#   AGENT_TIMEOUT_MINUTES  effective cap (classify-agent-timeout.sh), never the
#                          raw input, whose 0 means auto (#311)
# Optional env:
#   AGENT_STARTED_AT       epoch seconds from the implement job; empty or
#                          non-numeric disables detection
#   NOW                    epoch seconds (tests); default: date +%s
# Outputs ($GITHUB_OUTPUT when set, always stdout):
#   timed-out=true|false
# Exit codes: 0 decided; 2 missing required env.
set -euo pipefail
IFS=$'\n\t'

for v in RESULT_FILE EVIDENCE_VALID AGENT AGENT_TIMEOUT_MINUTES; do
  if [[ -z "${!v:-}" ]]; then
    printf '%s must be set\n' "$v" >&2
    exit 2
  fi
done

emit() {
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then printf 'timed-out=%s\n' "$1" >> "$GITHUB_OUTPUT"; fi
  printf 'timed-out=%s\n' "$1"
}

is_integer() { [[ "$1" =~ ^[0-9]+$ ]]; }
# The cap must be a positive base-10 integer: 0 would turn every invalid-evidence
# run into a timeout, and a leading zero (08) is an octal error in (( )).
is_cap() { [[ "$1" =~ ^[1-9][0-9]*$ ]]; }

started="${AGENT_STARTED_AT:-}"
now="${NOW:-$(date +%s)}"

if [[ "$EVIDENCE_VALID" == "true" || "$AGENT" != "claude" ]] \
   || ! is_integer "$started" || ! is_cap "$AGENT_TIMEOUT_MINUTES"; then
  emit false
  exit 0
fi

elapsed=$(( now - started ))
if (( elapsed < AGENT_TIMEOUT_MINUTES * 60 )); then
  emit false
  exit 0
fi

jq -n --argjson ms "$(( elapsed * 1000 ))" --argjson cap "$AGENT_TIMEOUT_MINUTES" \
  '{type: "result", subtype: "error_agent_timeout", is_error: true,
    duration_ms: $ms, num_turns: 0, total_cost_usd: 0, timeout_minutes: $cap,
    session_id: "gate",
    result: "The agent step hit its wall-clock cap and was stopped before it reported a result.",
    usage: {input_tokens: 0, output_tokens: 0,
            cache_creation_input_tokens: 0, cache_read_input_tokens: 0}}' > "$RESULT_FILE"
printf '::warning title=Agent timed out::the agent step used its whole wall-clock cap; grading the pushed work\n'
emit true
