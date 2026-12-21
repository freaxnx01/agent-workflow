#!/usr/bin/env bash
#
# gh-token-store.sh — move a freshly copied GitHub token from the clipboard into
# Passbolt (and optionally onto a target host), then clear the clipboard.
#
# Run by the USER, never by Claude: Claude does not enter tokens anywhere. The
# gh-token skill clicks GitHub's copy button and prints this command.
#
# Usage:
#   gh-token-store.sh "<passbolt name>" [--description "<text>"] [--to <target>]
#     <target> = <ssh-host>:<path>  or  pct:<ctid>@<pve-ssh-host>:<path>
#
# Exit codes: 0 ok; 2 clipboard is not a GitHub token; 3 Passbolt name is
# ambiguous; 4 Passbolt error; 5 target write failed; 64 usage.
#
# The token value is never printed. go-passbolt-cli only takes the secret as an
# argument, so it is briefly visible in the local process list; acceptable on
# the user's single-user desktop.
#
# Seams (tests): GH_TOKEN_STORE_CLIP_READ, GH_TOKEN_STORE_CLIP_CLEAR,
# PASSBOLT_BIN, SSH_BIN.
set -euo pipefail

PASSBOLT_BIN="${PASSBOLT_BIN:-passbolt}"
SSH_BIN="${SSH_BIN:-ssh}"

usage() {
  echo 'usage: gh-token-store.sh "<passbolt name>" [--description "<text>"] [--to <target>]' >&2
  exit 64
}

default_clip_read() {
  if command -v powershell.exe >/dev/null 2>&1; then
    echo 'powershell.exe -NoProfile -Command Get-Clipboard'
  elif command -v wl-paste >/dev/null 2>&1; then
    echo 'wl-paste -n'
  else
    echo 'xclip -o -selection clipboard'
  fi
}

default_clip_clear() {
  if command -v cmd.exe >/dev/null 2>&1; then
    echo 'cmd.exe /c "echo off | clip"'
  elif command -v wl-copy >/dev/null 2>&1; then
    echo 'wl-copy --clear'
  else
    echo 'printf "" | xclip -selection clipboard'
  fi
}

CLIP_READ="${GH_TOKEN_STORE_CLIP_READ:-$(default_clip_read)}"
CLIP_CLEAR="${GH_TOKEN_STORE_CLIP_CLEAR:-$(default_clip_clear)}"

clear_clipboard() { bash -c "$CLIP_CLEAR" >/dev/null 2>&1 || true; }

read_token() {
  local raw
  raw="$(bash -c "$CLIP_READ" 2>/dev/null || true)"
  raw="${raw//$'\r'/}"
  raw="${raw%$'\n'}"
  if [[ ! "$raw" =~ ^(ghp_|github_pat_)[A-Za-z0-9_]+$ ]]; then
    echo "clipboard does not look like a GitHub token; copy it again from GitHub" >&2
    exit 2
  fi
  printf '%s' "$raw"
}

# Prints the id of the one resource named $1, nothing if none; exits 3/4 otherwise.
find_resource_id() {
  local json ids count
  json="$("$PASSBOLT_BIN" list resource --filter "Name == \"$1\"" --column ID --json)" || {
    echo "passbolt lookup failed" >&2; exit 4; }
  ids="$(jq -r '.[].id // .[].ID' <<< "${json:-[]}")"
  count="$(grep -c . <<< "$ids" || true)"
  if (( count > 1 )); then
    echo "Passbolt has $count resources named \"$1\"; rename one, nothing changed" >&2
    exit 3
  fi
  printf '%s' "$ids"
}

store_in_passbolt() {
  local name="$1" token="$2" description="$3" id
  id="$(find_resource_id "$name")"
  if [[ -z "$id" ]]; then
    "$PASSBOLT_BIN" create resource --name "$name" --password "$token" \
      --description "${description:-created by gh-token-store $(date +%F)}" >/dev/null \
      || { echo "passbolt create failed" >&2; exit 4; }
  elif [[ -n "$description" ]]; then
    "$PASSBOLT_BIN" update resource --id "$id" --password "$token" --description "$description" >/dev/null \
      || { echo "passbolt update failed" >&2; exit 4; }
  else
    "$PASSBOLT_BIN" update resource --id "$id" --password "$token" >/dev/null \
      || { echo "passbolt update failed" >&2; exit 4; }
  fi
  echo "stored in Passbolt: $name"
}

# umask only covers new files; touch + chmod forces 600 on an existing one too.
secure_write_cmd() { printf 'umask 077; touch %s && chmod 600 %s && cat > %s' "$1" "$1" "$1"; }

write_target() {
  local target="$1" token="$2" host path ct remote write
  if [[ "$target" =~ ^pct:([0-9]+)@([^:]+):(.+)$ ]]; then
    ct="${BASH_REMATCH[1]}"; host="${BASH_REMATCH[2]}"; path="${BASH_REMATCH[3]}"
    write="$(secure_write_cmd "$path")"
    remote="pct exec $ct -- sh -c '$write'"
  elif [[ "$target" =~ ^([^:]+):(.+)$ ]]; then
    host="${BASH_REMATCH[1]}"; path="${BASH_REMATCH[2]}"
    remote="$(secure_write_cmd "$path")"
  else
    echo "bad --to target: $target" >&2; exit 64
  fi
  if ! printf '%s' "$token" | "$SSH_BIN" "$host" "$remote"; then
    echo "writing to $target failed; Passbolt already updated, re-run with --to only after fixing" >&2
    exit 5
  fi
  echo "written to $target"
}

main() {
  local name="" description="" target="" token
  [[ $# -ge 1 && "$1" != --* ]] || usage
  name="$1"; shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --description) [[ $# -ge 2 ]] || usage; description="$2"; shift 2 ;;
      --to) [[ $# -ge 2 ]] || usage; target="$2"; shift 2 ;;
      *) usage ;;
    esac
  done
  trap clear_clipboard EXIT
  token="$(read_token)"
  store_in_passbolt "$name" "$token" "$description"
  [[ -z "$target" ]] || write_target "$target" "$token"
}

main "$@"
