#!/usr/bin/env bash
#
# agent-cmd-opencode-fix.sh — self-fix-pr.sh's OpenCode FIX_AGENT_CMD
# wrapper (AGENT=opencode). Contract: FIX_AGENT_CMD <prompt-file>.
#
# Mirrors the `implement` job's "Run OpenCode" step (agent-implement.yml)
# but operates on the already-checked-out PR branch instead of a fresh
# clone, and lets the agent edit files directly rather than emitting a
# --format json result for adapt-opencode-result.sh to parse — the caller
# (self-fix-pr.sh) commits/pushes afterward, same division of labor as
# agent-cmd-claude-fix.sh (#193).
#
# MODEL is optional; prefixed with openrouter/ unless already prefixed,
# same rule as the implement job's Run OpenCode step.
#
# OPENCODE_CONFIG_CONTENT is always injected. With a MODEL it is
# scripts/opencode-model-config.sh, which declares the id (#518) and carries the
# headless permission block; without one it is
# scripts/opencode-permission-config.sh, the block alone — a self-fix run left
# on opencode's defaults dies on the first `ask` just like an implement run
# (#525).
#
# EXPERIMENTAL (see #58): reuses the same unverified opencode agentic-edit
# surface as the implement job's OpenCode path — not new risk, but not
# independently re-verified end-to-end either.
#
# stdout/stderr are captured to $RUNNER_TEMP/self-fix-agent-output.log
# (falls back to /tmp), same diagnostics precedent as
# agent-cmd-claude-fix.sh.
set -euo pipefail
IFS=$'\n\t'

prompt="$1"

oc_model="${MODEL:-}"
case "$oc_model" in
  ''|openrouter/*) ;;
  *) oc_model="openrouter/${oc_model}" ;;
esac

scripts_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

args=(run --format json --print-logs)
if [[ -n "$oc_model" ]]; then
  args+=(--model "$oc_model")
  # Same injection as the implement job's Run OpenCode step (#518): without it
  # a model newer than the pinned opencode's bundled catalog resolves only when
  # the catalog download wins a race against startup.
  OPENCODE_CONFIG_CONTENT="$(MODEL="$oc_model" bash "$scripts_dir/opencode-model-config.sh")"
else
  # No model to declare, but the permissions still have to reach opencode (#525).
  OPENCODE_CONFIG_CONTENT="$(bash "$scripts_dir/opencode-permission-config.sh")"
fi
export OPENCODE_CONFIG_CONTENT

opencode "${args[@]}" -- "$(cat "$prompt")" > "${RUNNER_TEMP:-/tmp}/self-fix-agent-output.log" 2>&1
