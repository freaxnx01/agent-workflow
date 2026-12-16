#!/usr/bin/env bash
#
# host-billing.sh — sourced, not executed. (#824)
#   host_billing_label        prints billing:team, billing:personal or nothing
#   host_billing_other_label  prints the opposite label, or nothing
#
# Which Claude subscription this host's dispatches bill: a team host sets
# `billing=team`, a personal host `billing=personal`. The dispatchers put the
# matching label on the issue, and agent-implement.yml picks the OAuth secret
# from it. Absent file or absent key means no label — the repo's default token.
#
# Reads $AGENT_WORKFLOW_HOST_CONF, else ~/.config/agent-workflow/host.conf.
# Syntax: key=value, '#' comments and blank lines ignored, surrounding
# whitespace trimmed. Keys other than `billing` are ignored: host.conf is a
# shared file. setup/host.conf.example documents the shape.
#
# An invalid value (anything but team or personal, wrong case and empty
# included) or an unreadable file is a hard error: a silent fallback would bill
# the wrong subscription. Prints 'error: <file>: …' to stderr, returns 4.
set -euo pipefail
IFS=$'\n\t'

# _host_billing_value → prints the validated value (team|personal) or nothing.
_host_billing_value() {
  local file="${AGENT_WORKFLOW_HOST_CONF:-$HOME/.config/agent-workflow/host.conf}"
  local line key value found=""

  [[ -e "$file" ]] || return 0
  if [[ ! -f "$file" || ! -r "$file" ]]; then
    printf 'error: %s: not a readable file\n' "$file" >&2
    return 4
  fi

  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" == *=* ]] || continue
    key="${line%%=*}"
    value="${line#*=}"
    key="${key%"${key##*[![:space:]]}"}"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    [[ "$key" == billing ]] || continue
    found="$value"
  done <"$file"

  case "$found" in
    team | personal) printf '%s' "$found" ;;
    "")
      # Distinguish "no billing key" from "billing=": rescan only if a key exists.
      if grep -Eq '^[[:space:]]*billing[[:space:]]*=' "$file"; then
        printf 'error: %s: billing must be team or personal, got an empty value\n' "$file" >&2
        return 4
      fi
      ;;
    *)
      printf 'error: %s: billing must be team or personal: %s\n' "$file" "$found" >&2
      return 4
      ;;
  esac
}

host_billing_label() {
  local value
  value="$(_host_billing_value)" || return 4
  [[ -n "$value" ]] || return 0
  printf 'billing:%s\n' "$value"
}

host_billing_other_label() {
  local value
  value="$(_host_billing_value)" || return 4
  case "$value" in
    team) printf 'billing:personal\n' ;;
    personal) printf 'billing:team\n' ;;
  esac
}
