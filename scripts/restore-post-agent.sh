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
# A changed tool is not proof of tampering: an apt upgrade during a long agent
# run changes git too. So it does not fail closed: it warns and reports
# mode=fallback, and the workflow runs verify the pre-#1026 way (the first App
# token, no fresh token, no push step).
#
# Usage: restore-post-agent.sh <dir>
# Env: GITHUB_OUTPUT (optional).
# Output, on stdout and in $GITHUB_OUTPUT:
#   mode=trusted, dir=<dir>, path=<dir>/bin:/usr/local/bin:/usr/bin:/bin
#   mode=fallback  (a tool changed since the snapshot; one ::warning:: line)
# Exit codes: 0 decided (either mode); 2 usage.
set -euo pipefail
IFS=$'\n\t'

dir="${1:-}"
if [[ -z "$dir" || ! -f "$dir/tools.tsv" || ! -d "$dir/scripts" ]]; then
  printf 'usage: restore-post-agent.sh <dir with scripts/ and tools.tsv>\n' >&2
  exit 2
fi

emit() {
  printf '%s\n' "$1"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then printf '%s\n' "$1" >> "$GITHUB_OUTPUT"; fi
}

mkdir -p "$dir/bin"
while IFS=$'\t' read -r tool path want; do
  [[ -n "$tool" ]] || continue
  got="$(sha256sum "$path" 2>/dev/null | cut -d' ' -f1 || printf '')"
  if [[ "$got" != "$want" ]]; then
    printf '::warning title=Post-agent tools changed::%s (%s) is not the binary recorded before the agent ran. No fresh token and no push of the agent commits; Verify or recover PR runs the pre-#1026 way with the first App token.\n' "$tool" "$path"
    emit mode=fallback
    exit 0
  fi
  ln -s "$path" "$dir/bin/$tool"
done < "$dir/tools.tsv"

emit "dir=$dir"
emit "path=$dir/bin:/usr/local/bin:/usr/bin:/bin"
emit mode=trusted
