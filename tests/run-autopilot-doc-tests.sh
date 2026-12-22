#!/usr/bin/env bash
#
# run-autopilot-doc-tests.sh — Layer-1 checks on the autopilot operator docs
# (#824). Asserts the host billing config and the .envrc edit point are
# documented, and that the unit file marks its edit points.
#
# Usage: tests/run-autopilot-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$ROOT/docs/AUTOPILOT.md"
UNIT="$ROOT/setup/agent-autopilot.service"

PASS=0
FAIL=0
FAIL_NAMES=()

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  return 0
}

# has NAME FILE FIXED-STRING — assert the file contains the string.
has() {
  if grep -qF -- "$3" "$2"; then pass "$1"; else fail "$1"; fi
}

has "AUTOPILOT.md documents host.conf" "$DOC" 'host.conf'
has "AUTOPILOT.md documents billing:team" "$DOC" 'billing:team'
has "AUTOPILOT.md documents billing:personal" "$DOC" 'billing:personal'
has "AUTOPILOT.md marks the .envrc directory as an edit point" "$DOC" 'EDIT POINT'
has "AUTOPILOT.md notes link-commands.sh for /gh:implement" "$DOC" 'link-commands.sh'
has "agent-autopilot.service marks EDIT POINT" "$UNIT" 'EDIT POINT'
has "agent-autopilot.service puts ~/.local/bin on PATH (#825)" "$UNIT" 'Environment=PATH=%h/.local/bin:'
has "AUTOPILOT.md documents the host setup error line (#825)" "$DOC" 'skipped (host setup error — enrich exited <126'
# shellcheck disable=SC2016  # the backticks are markdown code spans in the needle, not a substitution
has "AUTOPILOT.md lists claude under exit 3 (#825)" "$DOC" '`claude` with `enrich_runtime=cli`'
has "AUTOPILOT.md explains the unit PATH (#825)" "$DOC" 'Environment=PATH='

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
