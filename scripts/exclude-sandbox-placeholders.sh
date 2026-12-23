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
#      Each path it newly excludes is logged to stderr (#1020).
#
# The sweep tests for a placeholder, so by construction it only ever hides one.
# The fixed list does not test: it hides its names whatever they hold, so a real
# untracked file on one of them would vanish from `git add -A` with no trace at
# all. Each of those gets a `::warning::` naming it and the `git add -f` that
# stages it anyway (#1020).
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

# What bwrap leaves behind: an empty regular file with no write bit (created
# 0444, then narrowed by the umask).
is_placeholder() {
  local path="$1" mode
  [[ -f "$path" && ! -L "$path" && ! -s "$path" ]] || return 1
  mode="$(stat -c '%a' -- "$path")"
  (( (8#$mode & 8#222) == 0 ))
}

has_line() { grep -qxF -- "$2" "$1" 2>/dev/null; }

# Untracked placeholder files, for names a newer CLI adds to the list.
swept_patterns() {
  local exclude_file="$1" path pattern
  while IFS= read -r -d '' path; do
    is_placeholder "$path" || continue
    pattern="/$path"
    # Only on a new line: the script runs before every `git add`, and a log line
    # repeated on each of those runs says nothing. stderr, because stdout is the
    # pattern list and goes into the exclude file.
    has_line "$exclude_file" "$pattern" ||
      printf 'sandbox placeholder excluded from git: %q\n' "$path" >&2
    printf '%s\n' "$pattern"
  done < <(git ls-files --others --exclude-standard -z)
}

append_missing() {
  local file="$1" line
  while IFS= read -r line; do
    has_line "$file" "$line" || printf '%s\n' "$line" >> "$file"
  done
}

# True when the exclude file written here is what hides the path. A repo whose
# own .gitignore covers the name ignores it on purpose (.mcp.json, .idea, ...),
# and .gitignore outranks info/exclude, so check-ignore names the winner.
hidden_by_exclude_file() {
  local source
  source="$(git check-ignore -v -- "$1" 2>/dev/null | cut -f1 | cut -d: -f1)" || return 1
  [[ "$source" == *info/exclude ]]
}

# A fixed-list name that holds a real file: untracked, so the list now hides it
# from `git add -A`, and not a placeholder, so the sweep's log never names it.
# This is the one case the exclude file drops in silence (#1020).
warn_real_files_on_fixed_list() {
  local name
  for name in "${PLACEHOLDER_FILES[@]}" "${PLACEHOLDER_DIRS[@]}"; do
    [[ -f "$name" && ! -L "$name" ]] || continue
    ! is_placeholder "$name" || continue
    ! git ls-files --error-unmatch -- "$name" >/dev/null 2>&1 || continue
    hidden_by_exclude_file "$name" || continue
    warn "$name is excluded from git but is not a sandbox placeholder -- stage it with: git add -f $name"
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
  swept_patterns "$exclude_file" | append_missing "$exclude_file"
  warn_real_files_on_fixed_list
}

main "$@" || warn "could not update the git exclude file: sandbox placeholders may show as untracked"
exit 0
