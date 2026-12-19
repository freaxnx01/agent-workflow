#!/usr/bin/env bash
#
# agent-cmd-enrich.sh — autopilot.sh's default ENRICH_CMD wrapper.
#   Contract: ENRICH_CMD <issue-number>
#
# Runs ONE headless quick-mode enrichment of one issue in a nested Claude
# session. The caller (autopilot.sh) has already synced and cd'd into the target
# repo's managed clone, so this inherits the working directory — /enrich commits
# and pushes from there.
#
# The prompt carries --autopilot, which tells /enrich to record
# `enriched-by: autopilot` in the plan section so /ai-stats can tell an
# auto-enriched plan from a hand-written one (#843).
#
# Mirrors agent-cmd-claude-fix.sh: `claude --print` with a tool allowlist, the
# prompt on stdin, MODEL passed through the blocked-models denylist first. One
# nested session per issue, never one per run: a single long-lived session would
# share one context across every issue in the batch, and a mid-run context
# exhaustion would lose all of them. See ADR-015.
#
# CLAUDE_CODE_OAUTH_TOKEN must be in the environment (the CLI reads it
# directly). Under systemd that comes from the unit's EnvironmentFile, since a
# --user unit inherits nothing from an interactive shell.
#
# ENRICH_ACCEPT_LOW=1 (set by autopilot.sh for repos the operator lists as
# accept_low= in autopilot.conf) appends --accept-low, so headless enrich
# records [low] assumptions and continues (#550). Only the exact value 1 turns
# it on; anything else is the strict default.
#
# stdout/stderr go to $AUTOPILOT_LOG_DIR/enrich-<n>.log rather than being
# discarded, so a failed enrichment leaves a trace the driver's log line can
# point at. Diagnostics only — it does not change the exit-code contract.
#
# The prompt is fed via a here-string, not a pipe: a pipe under
# `set -o pipefail` reports the rightmost non-zero status, so if `claude`
# exited 0 without draining stdin and the feeding command took SIGPIPE, the
# pipeline would report that command's status instead of the session's.
# The session's exit status is passed through verbatim, with one exception:
# when `claude` failed AND its output says the subscription usage limit (the
# 5-hour window) is spent, the wrapper exits 76. That refusal is not the
# issue's fault and every further issue would hit it too, so autopilot.sh
# stops the run without escalating — the CLI counterpart of the SDK wrapper's
# 75. Only a failed session is inspected, and only its last non-empty line,
# where the CLI prints its refusal: limit text anywhere else is the model or
# the issue talking, and must not turn a real crash into a silent skip.
#
# Exits with the nested session's status; 76 on the usage limit; 2 on usage
# error.
set -euo pipefail
IFS=$'\n\t'

# shellcheck source=scripts/lib/blocked-models.sh disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/blocked-models.sh"

issue="${1:-}"
if ! [[ "$issue" =~ ^[0-9]+$ ]]; then
  printf 'usage: %s <issue-number>\n' "$(basename "$0")" >&2
  exit 2
fi

MODEL="$(allowed_model_or_fallback "${MODEL:-}")"

args=(--print --allowedTools 'Edit,Write,Read,Glob,Grep,MultiEdit,TodoWrite,Bash')
[[ -n "${MODEL:-}" ]] && args+=(--model "$MODEL")

log_dir="${AUTOPILOT_LOG_DIR:-${TMPDIR:-/tmp}}"
mkdir -p "$log_dir"

prompt="/enrich $issue --quick --headless --autopilot"
if [[ "${ENRICH_ACCEPT_LOW:-0}" == "1" ]]; then
  prompt+=" --accept-low"
fi

USAGE_LIMIT_RE='usage limit reached|hit your (usage )?limit|[0-9]+-hour limit reached|limit will reset'

rc=0
claude "${args[@]}" <<< "$prompt" > "$log_dir/enrich-$issue.log" 2>&1 || rc=$?
last_line="$(grep -v '^[[:space:]]*$' "$log_dir/enrich-$issue.log" | tail -n 1 || true)"
if (( rc != 0 )) && grep -qiE "$USAGE_LIMIT_RE" <<< "$last_line"; then
  exit 76
fi
exit "$rc"
