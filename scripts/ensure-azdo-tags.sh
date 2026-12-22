#!/usr/bin/env bash
#
# ensure-azdo-tags.sh — make sure an Azure DevOps project has a definition for
# every tag agent-workflow writes, the Azure DevOps counterpart of
# ensure-issue-labels.sh.
#
# Tags:
#   trigger      ai-implement (or $TRIGGER_TAG) — added by hand to dispatch a run,
#                read by azdo-tag-guard.sh; a human picks it from the existing
#                tags, so it has to be defined before the first run
#   coordination enrichment-ongoing — the /enrich lock (Step 2.5 / 6)
#   backlog      parked, roadmap — written by /parked and /roadmap (ADR-016)
#
# The library heals a missing definition on its own when a write hits
# TagDefinitionNotFoundException (see azdo.sh, _azdo_retry_after_tag_heal);
# this script removes the first-use failure and the hand-tag case, which no
# library call sees. Idempotent: a tag that already exists counts as success.
#
# Env:
#   AZURE_DEVOPS_EXT_PAT  required
#   AZDO_ORG, AZDO_PROJECT
#                         optional; read from the origin remote of the current
#                         directory when unset
#   TRIGGER_TAG           optional, default ai-implement (as in azdo-tag-guard.sh)
#
# Exit codes: 0 every tag defined; 1 a create or the project read failed;
#             2 no Azure DevOps context or no PAT.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/detect-forge.sh
source "$HERE/lib/detect-forge.sh"
# shellcheck source=scripts/lib/azdo.sh
source "$HERE/lib/azdo.sh"

if [[ -z "${AZURE_DEVOPS_EXT_PAT:-}" ]]; then
  echo "ensure-azdo-tags: AZURE_DEVOPS_EXT_PAT must be set" >&2
  exit 2
fi
if [[ -z "${AZDO_ORG:-}" || -z "${AZDO_PROJECT:-}" ]]; then
  resolve_azdo_context 2>/dev/null || {
    echo "ensure-azdo-tags: set AZDO_ORG and AZDO_PROJECT, or run inside an Azure DevOps checkout" >&2
    exit 2
  }
fi

TAGS=("${TRIGGER_TAG:-ai-implement}" enrichment-ongoing parked roadmap)

azdo_ensure_tag "${TAGS[@]}" || exit 1
(IFS=" "; printf 'ensure-azdo-tags: defined in %s: %s\n' "$AZDO_PROJECT" "${TAGS[*]}")
