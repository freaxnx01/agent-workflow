#!/usr/bin/env bash
#
# snapshot-post-agent.sh — before the agent runs, pack the pipeline scripts and
# record the git, gh and jq binaries, so the steps that run after the agent
# with the fresh App token do not run anything the agent could change (#1026).
#
# The agent can write .claude-pipeline/scripts/ in the checkout. The post-agent
# steps instead run a copy restored from this tar, and only when the tar still
# has the sha256 this step put in its outputs: step outputs are held by the
# runner, the agent cannot rewrite them. tools.tsv in the tar names each tool's
# resolved path and sha256; restore-post-agent.sh re-checks them, so a binary
# the agent replaced, or a look-alike it put earlier on PATH through
# $GITHUB_PATH, is never what the post-agent steps run.
#
# Usage: snapshot-post-agent.sh [scripts-dir]   (default .claude-pipeline/scripts)
# Env: RUNNER_TEMP (default /tmp), GITHUB_OUTPUT (optional).
# Output: `tar=<path>` and `digest=<sha256>` on stdout and in $GITHUB_OUTPUT.
# Exit codes: 0 written; 1 the scripts dir is missing or packing failed.
set -euo pipefail
IFS=$'\n\t'

src="${1:-.claude-pipeline/scripts}"
if [[ ! -d "$src" ]]; then
  printf 'error: %s is not a directory\n' "$src" >&2
  exit 1
fi

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp -R "$src" "$stage/scripts"

# One line per tool found: name, resolved path, sha256. A missing tool is left
# out; the restored PATH then falls back to the system dirs for it.
for tool in git gh jq; do
  path="$(command -v "$tool" 2>/dev/null)" || continue
  real="$(readlink -f "$path")"
  printf '%s\t%s\t%s\n' "$tool" "$real" "$(sha256sum "$real" | cut -d' ' -f1)"
done > "$stage/tools.tsv"

tar_path="$(mktemp "${RUNNER_TEMP:-/tmp}/post-agent-snapshot.XXXXXX")"
tar -cf "$tar_path" -C "$stage" scripts tools.tsv
digest="$(sha256sum "$tar_path" | cut -d' ' -f1)"

printf 'tar=%s\ndigest=%s\n' "$tar_path" "$digest"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'tar=%s\ndigest=%s\n' "$tar_path" "$digest" >> "$GITHUB_OUTPUT"
fi
