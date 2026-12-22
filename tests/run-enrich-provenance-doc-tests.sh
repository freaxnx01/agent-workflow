#!/usr/bin/env bash
#
# run-enrich-provenance-doc-tests.sh — Layer-1 checks on the enrichment
# provenance marker (#843). /enrich and /enrich-phased are prompts, not
# scripts, so these assert the shape /ai-stats parses:
#   - /enrich reads ENRICHED_BY and ENRICH_MODE out of parse_enrich_args;
#   - it writes the hidden <!-- enriched-by: ...; mode: ... --> line;
#   - it documents the --autopilot flag that resolves the source;
#   - /enrich-phased, always an interactive full run, writes the fixed line.
#
# Usage: tests/run-enrich-provenance-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$ROOT/commands/enrich.md"
PHASED="$ROOT/commands/enrich-phased.md"

PASS=0
FAIL=0
FAIL_NAMES=()

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}

assert_file_contains() {
  local file="$1" needle="$2" name="$3"
  if grep -qF -- "$needle" "$file"; then
    pass "$name"
  else
    fail "$name" "not found in $(basename "$file"): $needle"
  fi
}

# shellcheck disable=SC2016  # the needles are literal doc text, not expansions
{
  assert_file_contains "$DOC" 'ENRICHED_BY=$(echo "$parsed" | sed -n '"'"'s/^ENRICHED_BY=//p'"'"')' \
    "the argument-parsing block reads ENRICHED_BY"
  assert_file_contains "$DOC" 'ENRICH_MODE=$(echo "$parsed" | sed -n '"'"'s/^ENRICH_MODE=//p'"'"')' \
    "the argument-parsing block reads ENRICH_MODE"
  assert_file_contains "$DOC" '<!-- enriched-by: $ENRICHED_BY; mode: $ENRICH_MODE -->' \
    "/enrich writes the provenance line with the parsed values"
  assert_file_contains "$DOC" '--autopilot' \
    "/enrich documents the --autopilot flag"
  assert_file_contains "$PHASED" '<!-- enriched-by: interactive; mode: full -->' \
    "/enrich-phased writes the interactive full-mode provenance line"
}

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
