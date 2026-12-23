#!/usr/bin/env bash
#
# exclude-sandbox-placeholders.sh — keep bubblewrap's mount-point placeholders
# out of every `git add` (#835).
#
# With CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1 the Claude CLI runs the agent's Bash
# inside bubblewrap and masks protected paths with /dev/null. For each one that
# does not exist, bwrap creates a mount point on the host: an EMPTY regular file
# with mode 0444 (less under a tighter umask). Those files outlive the agent, so the pipeline's `git add -A`
# (self-fix, salvage) would commit them into the PR; inside the session they
# are character devices that make the agent's own `git add -A` fail.
#
# Two layers, both written to .git/info/exclude (local, never committed, and
# never hiding a TRACKED file):
#   1. A fixed list, root-anchored: sandbox-runtime's DANGEROUS_FILES and
#      dangerous directories, plus names seen in a sandbox run. Directory names
#      are excluded as files only (`/x` then `!/x/`), so a real new directory
#      of that name is still staged.
#   2. A sweep: every untracked, empty regular file with no write bit —
#      for names a newer CLI adds to the list. Run it before each `git add`.
#      Each path it excludes is logged to stderr, so a real file dropped this
#      way shows in the run log (#1020).
#
# Usage: exclude-sandbox-placeholders.sh [repo-dir]   (default: cwd)
# Exit codes: always 0 — a failure here must never block the run.
set -euo pipefail
IFS=$'\n\t'

# Files: sandbox-runtime DANGEROUS_FILES, plus the Claude settings files the
# CLI protects on top of them.
PLACEHOLDER_FILES=(.bash_profile .bashrc .gitconfig .gitmodules .mcp.json .profile
                   .ripgreprc .zprofile .zshrc
                   .claude/settings.json .claude/settings.local.json)
# Normally directories: sandbox-runtime's dangerous directories, and `scripts`,
# which the sandbox run of #835 left as a placeholder file.
PLACEHOLDER_DIRS=(.claude .claude/agents .claude/commands .idea .vscode scripts)

warn() { printf '::warning::%s\n' "$1"; }

# Lines the exclude file must hold, in order.
wanted_patterns() {
  local name
  for name in "${PLACEHOLDER_FILES[@]}"; do printf '/%s\n' "$name"; done
  for name in "${PLACEHOLDER_DIRS[@]}"; do printf '/%s\n!/%s/\n' "$name" "$name"; done
}

# Untracked, empty regular files with no write bit: what bwrap leaves behind
# (created 0444, then narrowed by the umask).
swept_patterns() {
  local path mode
  while IFS= read -r -d '' path; do
    [[ -f "$path" && ! -L "$path" && ! -s "$path" ]] || continue
    mode="$(stat -c '%a' -- "$path")"
    (( (8#$mode & 8#222) == 0 )) || continue
    # stderr: stdout is the pattern list and goes into the exclude file.
    printf 'sandbox placeholder excluded from git: %q\n' "$path" >&2
    printf '/%s\n' "$path"
  done < <(git ls-files --others --exclude-standard -z)
}

append_missing() {
  local file="$1" line
  while IFS= read -r line; do
    grep -qxF -- "$line" "$file" 2>/dev/null || printf '%s\n' "$line" >> "$file"
  done
}

main() {
  local dir="${1:-.}" exclude_file
  if ! command -v git >/dev/null || ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
    warn "not a git checkout: $dir — sandbox placeholders not excluded"
    return 0
  fi
  cd "$dir"
  exclude_file="$(git rev-parse --git-path info/exclude)"
  mkdir -p "$(dirname "$exclude_file")"
  wanted_patterns | append_missing "$exclude_file"
  swept_patterns | append_missing "$exclude_file"
}

main "$@" || warn "could not update the git exclude file: sandbox placeholders may show as untracked"
exit 0
