#!/usr/bin/env bash
#
# run-sdk-runner-tests.sh — Layer-1 unit tests for scripts/sdk-runner (#752).
#
# The tests inject a fake query(), so they need neither node_modules nor
# network: CI's test job never runs `npm ci`.
#
# Usage: tests/run-sdk-runner-tests.sh
# Exit codes: 0 all pass; 1 a test failed or node is missing.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if ! command -v node >/dev/null 2>&1; then
  printf 'error: node not found; scripts/sdk-runner tests need Node 22+\n' >&2
  exit 1
fi
node --test "$ROOT/scripts/sdk-runner/run-agent-sdk.test.mjs"
