#!/usr/bin/env bash
#
# detect-token-expiry.sh — implement_gate's "Detect a pipeline-token expiry"
# step (#974).
#
# The pipeline App token minted at job start lives one hour; an agent step may
# run longer. Past the expiry `git push` and `gh` fail with 401, and the prompt
# (build-agent-prompt.sh) tells the agent to STOP there rather than go looking
# for another credential. Stopping is the right thing to do and it is also the
# problem: the run then ends cleanly — `is_error:false`, `subtype:"success"` —
# so classify-failure.sh buckets it as a success, "Plan retry" is skipped, and
# the gate looks up the half-finished draft PR and hands it to review and
# auto-merge as finished work.
#
# This script is what tells the two apart. The agent announces the stop with a
# marker as the FIRST line of its closing message; on a match the result is
# relabelled `error_token_expired` + `is_error:true`, which is the shape every
# consumer downstream already reads as a failed run.
#
# The marker is agent-authored text, so it is deliberately never evidence for
# anything expensive: this class pauses nothing and escalates nothing, and the
# worst a forged or echoed marker can do is fail its own run, spend one retry,
# and be booked as a non-start rather than an attempt — which MAX_NON_STARTS in
# check-attempt-cap.sh still bounds. The first-line anchor is what keeps a run that merely *mentions* the
# marker — an agent editing this repo's own prompt, say — from tripping it.
#
# The literal is duplicated in build-agent-prompt.sh, which has to print it to
# the agent; tests/run-build-agent-prompt-tests.sh pins the two together.
#
# Required environment variables:
#   RESULT_FILE  Path to result.json from the agent run.
#
# Output (stdout, and $GITHUB_OUTPUT when set):
#   token-expired=true|false
#
# Exit codes:
#   0   decided (RESULT_FILE rewritten when true)
#   2   RESULT_FILE unset
#   64  RESULT_FILE unreadable
#   65  RESULT_FILE not valid JSON
set -euo pipefail
IFS=$'\n\t'

MARKER='PIPELINE-TOKEN-EXPIRED'

if [[ -z "${RESULT_FILE:-}" ]]; then
  printf 'error: RESULT_FILE must be set\n' >&2
  exit 2
fi
[[ -r "$RESULT_FILE" ]] || { printf 'error: RESULT_FILE not readable: %s\n' "$RESULT_FILE" >&2; exit 64; }
jq -e . "$RESULT_FILE" >/dev/null 2>&1 || { printf 'error: RESULT_FILE not valid JSON\n' >&2; exit 65; }

emit() {
  printf 'token-expired=%s\n' "$1"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then printf 'token-expired=%s\n' "$1" >> "$GITHUB_OUTPUT"; fi
}

is_error="$(jq -r '.is_error // false' "$RESULT_FILE")"
subtype="$(jq -r '.subtype // ""' "$RESULT_FILE")"

# A run that already reports a failure keeps the subtype it came with: that one
# names the cause the CLI itself saw, and classify-failure.sh has branches that
# depend on it (error_max_turns, error_agent_timeout, error_permission_rejected).
if [[ "$is_error" == "true" || "$subtype" == error_* ]]; then
  emit false
  exit 0
fi

# The first non-blank line only, and no pipe into an early-exiting reader
# (#660); jq picks the line, so leading blank lines are layout, not content.
#
# The prompt asks for the marker alone and then for the failed command, and an
# agent folds the two together or frames the line in markdown about as often as
# it complies to the letter — so the line may open with a heading, bullet or
# quote prefix, wrap the literal in emphasis, and carry the error after it. What
# keeps prose out is the TRAILER: after the literal comes the end of the line, a
# colon, an opening parenthesis or a spaced dash, never a plain word. "Added
# the PIPELINE-TOKEN-EXPIRED marker" fails the anchor and "PIPELINE-TOKEN-EXPIRED
# marker added" fails the trailer. The dashes are an alternation, not a bracket:
# a multibyte character in a bracket breaks under LC_ALL=C.
lead='^[[:space:]]*((#{1,6}|[-*+>])[[:space:]]+)?[`*_]*'
trail='[`*_]*[[:space:]]*($|:|\(|(-|–|—)([[:space:]]|$))'
first_line="$(jq -r '(.result // "") | split("\n") | map(select(test("\\S"))) | .[0] // ""' "$RESULT_FILE")"
if [[ ! "$first_line" =~ ${lead}${MARKER}${trail} ]]; then
  emit false
  exit 0
fi

# Patched in place rather than rewritten from scratch (unlike
# detect-agent-timeout.sh, whose run left no result at all): this run did real
# turns and spent real money, and the run report and its ADR-021 marker record
# those numbers. The attempt cap does not charge them: it excuses the run on
# the report's `token_expired` outcome line instead. The agent's own text is kept — it names the command
# that failed, which is what the operator needs.
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
jq '.is_error = true | .subtype = "error_token_expired"' "$RESULT_FILE" > "$tmp"
mv "$tmp" "$RESULT_FILE"
printf '::warning title=Pipeline token expired::the agent stopped at an expired pipeline token; redispatching mints a fresh one\n'
emit true
