#!/usr/bin/env bash
#
# mirror-local-scripts.sh — Self-test mode only (`local-scripts: true`): copy
# this checkout's scripts/, tests/mocks/ and tests/fixtures/ into
# .claude-pipeline/, where every later step expects the pipeline scripts.
# Replaces the inline mirror bash in agent-review.yml (#847).
#
# Run it by a path relative to the checkout root (bash scripts/…), never
# from .claude-pipeline/: this script is what creates that directory.
#
# Optional environment variables:
#   SRC_ROOT  checkout to copy from (default: .)
#   DEST      mirror target (default: .claude-pipeline)
#
# Exit codes:
#   0  mirrored (absent tests/mocks or tests/fixtures are skipped; their
#      target directories are still created)
#   2  $SRC_ROOT/scripts does not exist
set -euo pipefail
IFS=$'\n\t'

SRC_ROOT="${SRC_ROOT:-.}"
DEST="${DEST:-.claude-pipeline}"

if [[ ! -d "$SRC_ROOT/scripts" ]]; then
  printf 'error: %s/scripts not found — run from the agent-workflow checkout\n' "$SRC_ROOT" >&2
  exit 2
fi

# mirror_dir <relative-dir> — create the target, copy the source when present.
mirror_dir() {
  mkdir -p "$DEST/$1"
  [[ -d "$SRC_ROOT/$1" ]] || return 0
  cp -r "$SRC_ROOT/$1/." "$DEST/$1/"
}

mirror_dir scripts
mirror_dir tests/mocks
mirror_dir tests/fixtures
