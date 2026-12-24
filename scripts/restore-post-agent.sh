#!/usr/bin/env bash
#
# restore-post-agent.sh — after the agent, finish restoring the pre-agent
# snapshot (snapshot-post-agent.sh) into a fresh directory (#1026).
#
# The workflow step that calls this has already checked the tar's sha256
# against the snapshot step's output and extracted it into <dir>, so this
# script is the snapshot's copy, not the checkout's. It re-checks each tool in
# tools.tsv against its recorded sha256 and links the matching ones into
# <dir>/bin, which leads the PATH the post-agent steps use.
#
# Usage: restore-post-agent.sh <dir>
# Env: GITHUB_OUTPUT (optional).
# Output: `dir=<dir>` and `path=<dir>/bin:/usr/local/bin:/usr/bin:/bin`, on
#   stdout and in $GITHUB_OUTPUT. Nothing is written when a tool changed.
# Exit codes: 0 restored; 1 a tool changed since the snapshot; 2 usage.
set -euo pipefail
IFS=$'\n\t'

dir="${1:-}"
if [[ -z "$dir" || ! -f "$dir/tools.tsv" || ! -d "$dir/scripts" ]]; then
  printf 'usage: restore-post-agent.sh <dir with scripts/ and tools.tsv>\n' >&2
  exit 2
fi

mkdir -p "$dir/bin"
while IFS=$'\t' read -r tool path want; do
  [[ -n "$tool" ]] || continue
  got="$(sha256sum "$path" 2>/dev/null | cut -d' ' -f1 || printf '')"
  if [[ "$got" != "$want" ]]; then
    printf '::error title=Post-agent tools changed::%s (%s) is not the binary recorded before the agent ran; the post-agent push and PR steps are skipped.\n' "$tool" "$path"
    exit 1
  fi
  ln -s "$path" "$dir/bin/$tool"
done < "$dir/tools.tsv"

out="$(printf 'dir=%s\npath=%s/bin:/usr/local/bin:/usr/bin:/bin\n' "$dir" "$dir")"
printf '%s\n' "$out"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf '%s\n' "$out" >> "$GITHUB_OUTPUT"
fi
