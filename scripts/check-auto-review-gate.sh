#!/usr/bin/env bash
#
# check-auto-review-gate.sh — tombstone, not a gate (#323).
#
# ADR-009 (#280) renamed this script to check-ai-merge-gate.sh. It exists here
# only for consumers pinned to the frozen `v1` line who left `pipeline-ref` at
# its default: v1's workflow still calls this name, main no longer ships the
# script, and the run used to die at a bare `exit 127`. See
# scripts/lib/skew-tombstone.sh for the full reasoning.
#
# Do not reimplement the gate here — the semantics changed with the rename, so
# a working script at this name would quietly run the wrong flow.
#
# Exit codes: always 1.
set -euo pipefail
IFS=$'\n\t'

# shellcheck source=lib/skew-tombstone.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/skew-tombstone.sh"

skew_tombstone check-auto-review-gate.sh check-ai-merge-gate.sh
