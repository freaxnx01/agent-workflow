#!/usr/bin/env bash
#
# agent-cmd-enrich-sdk.sh — autopilot.sh's ENRICH_CMD for enrich_runtime=sdk (#758).
#   Contract: ENRICH_CMD <issue-number>   (the same as agent-cmd-enrich.sh)
#
# Runs ONE headless quick-mode enrichment through the Claude Agent SDK
# (scripts/sdk-runner/run-agent-sdk.mjs) instead of `claude --print`. The Max
# plan's monthly API credit covers the Agent SDK but not Claude Code, so this
# path bills the credit, not the subscription.
#
# The prompt carries --autopilot, which tells /enrich to record
# `enriched-by: autopilot` in the plan section so /ai-stats can tell an
# auto-enriched plan from a hand-written one (#843).
#
# The unit strips ANTHROPIC_API_KEY so CLI sessions never see it. The key comes
# in as AUTOPILOT_ANTHROPIC_API_KEY (autopilot.env) and is exported as
# ANTHROPIC_API_KEY for the runner only, with CLAUDE_CODE_OAUTH_TOKEN removed.
# Exported, never passed as `env KEY=…`, so it stays out of argv.
#
# Settings user,project,local load the user-level /enrich command,
# ~/.claude/CLAUDE.md and the enabled plugins, as the CLI does.
#
# Env: AUTOPILOT_ANTHROPIC_API_KEY (required), MODEL (default claude-sonnet-5,
# through the blocked-models denylist), ENRICH_ACCEPT_LOW (1 appends
# --accept-low, #550), ENRICH_MAX_TURNS (default 300), AUTOPILOT_LOG_DIR,
# ENRICH_SDK_RUNNER (default: the runner in this clone).
#
# Writes $AUTOPILOT_LOG_DIR/enrich-<n>.prompt, .log (sanitized summary and
# runner stderr) and .json (full execution log).
#
# Exits with the runner's status (75 = the API refused for billing); 2 on usage
# error or a missing key.
set -euo pipefail
IFS=$'\n\t'

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/blocked-models.sh disable=SC1091
source "$LIB_DIR/blocked-models.sh"

issue="${1:-}"
if ! [[ "$issue" =~ ^[0-9]+$ ]]; then
  printf 'usage: %s <issue-number>\n' "$(basename "$0")" >&2
  exit 2
fi
if [[ -z "${AUTOPILOT_ANTHROPIC_API_KEY:-}" ]]; then
  printf 'error: AUTOPILOT_ANTHROPIC_API_KEY is not set (see docs/AUTOPILOT.md)\n' >&2
  exit 2
fi

model="$(allowed_model_or_fallback "${MODEL:-claude-sonnet-5}")"
runner="${ENRICH_SDK_RUNNER:-$LIB_DIR/../sdk-runner/run-agent-sdk.mjs}"
# Unlike the CLI wrapper's enrich-<n>.log (the model's printed text only),
# enrich-<n>.json below is the runner's FULL execution log: every message,
# including Bash/Read tool inputs and outputs from the target repo. umask 077
# keeps what this script creates private without chmod'ing a directory it may
# not own. Without AUTOPILOT_LOG_DIR (autopilot.sh always sets it) the fallback
# is a fresh mktemp -d, never a predictable path another user could pre-create.
umask 077
if [[ -n "${AUTOPILOT_LOG_DIR:-}" ]]; then
  log_dir="$AUTOPILOT_LOG_DIR"
  mkdir -p "$log_dir"
else
  log_dir="$(mktemp -d "${TMPDIR:-/tmp}/agent-workflow-enrich.XXXXXX")"
fi

prompt="/enrich $issue --quick --headless --autopilot"
if [[ "${ENRICH_ACCEPT_LOW:-0}" == "1" ]]; then
  prompt+=" --accept-low"
fi
printf '%s' "$prompt" > "$log_dir/enrich-$issue.prompt"

export ANTHROPIC_API_KEY="$AUTOPILOT_ANTHROPIC_API_KEY"
unset AUTOPILOT_ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN

PROMPT_FILE="$log_dir/enrich-$issue.prompt" \
MODEL="$model" \
MAX_TURNS="${ENRICH_MAX_TURNS:-300}" \
ALLOWED_TOOLS='Edit,Write,Read,Glob,Grep,MultiEdit,TodoWrite,Bash' \
SETTING_SOURCES='user,project,local' \
OUTPUT_FILE="$log_dir/enrich-$issue.json" \
  node "$runner" > "$log_dir/enrich-$issue.log" 2>&1
