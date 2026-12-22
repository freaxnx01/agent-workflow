#!/usr/bin/env bash
#
# opencode-permission-config.sh — Print the opencode config that resolves every
# `ask` permission a headless run can hit (#525).
#
# The block itself, and why each key is set the way it is, lives in
# scripts/lib/opencode-permissions.sh. This script is the model-less entry
# point: callers that have no MODEL to declare still have to inject the
# permissions, or the run dies on the first repeated read.
#
# Callers export the output as OPENCODE_CONFIG_CONTENT for the opencode
# process. No file is written, so nothing lands in the agent's checkout.
# A caller that DOES have a MODEL uses opencode-model-config.sh instead, which
# carries the same block next to the provider entry.
#
# No environment is read.
#
# Output (stdout): one line of JSON.
#
# Exit codes:
#   0   config printed
set -euo pipefail
IFS=$'\n\t'

# shellcheck source=scripts/lib/opencode-permissions.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/opencode-permissions.sh"

jq -nc --argjson permission "$(opencode_headless_permissions_json)" \
  '{permission: $permission}'
