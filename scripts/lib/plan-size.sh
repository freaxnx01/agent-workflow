#!/usr/bin/env bash
#
# plan-size.sh — size an implementation plan as s, m or l (#694). Sourced by
# /enrich (Step 5.6 measures the plan, Step 6 writes the label) and by
# scripts/ensure-issue-labels.sh (creates the three labels).
#
# Bridge's dispatch ladder sorts by size:s|m|l (internal/dispatch/order.go
# sizeRank, unlabelled = m). These are the only three sizes it knows: a
# size:xl would rank as m, ahead of size:l. size:l means "split before
# dispatch": interactive /enrich proposes a split, headless /enrich escalates
# to needs-human.
#
# Thresholds (measured on the 116 plans in docs/superpowers/plans/ on
# 2026-12-07: s=20, m=84, l=12):
#   l  tasks >= PLAN_SIZE_L_MIN_TASKS or files >= PLAN_SIZE_L_MIN_FILES
#   s  tasks <= PLAN_SIZE_S_MAX_TASKS and files <= PLAN_SIZE_S_MAX_FILES
#   m  everything else
#
# Counting ignores fenced blocks (the _FENCE_AWK prelude of plan-workflows.sh),
# so a plan's example code never inflates its size.
#
# Functions:
#   plan_task_count           stdin plan -> number of "## Task N" / "### Task N" headings. Query.
#   plan_file_count           stdin plan -> number of distinct paths on file-list lines and in **Files:** blocks. Query.
#   plan_size_for <t> <f>     task and file counts -> s|m|l; returns 2 on a
#                             non-numeric count. Query.
#   size_label_color <size>   s|m|l -> label colour. Query.
#   size_label_desc <size>    s|m|l -> label description. Query.

# shellcheck source=scripts/lib/plan-workflows.sh
source "$(dirname "${BASH_SOURCE[0]}")/plan-workflows.sh"

PLAN_SIZE_L_MIN_TASKS=8
PLAN_SIZE_L_MIN_FILES=30
PLAN_SIZE_S_MAX_TASKS=2
PLAN_SIZE_S_MAX_FILES=5

# Same heading contract as classify-turns.sh: writing-plans emits h2, a
# hand-written plan may use h3 (#359).
plan_task_count() {
  awk "$_FENCE_AWK"'
    !skip && /^###? Task [0-9]/ { n++ }
    END { print n + 0 }
  '
}

# Counts the paths a plan writes, in the two forms plans use (#1012):
#   - labelled lines, as plan_workflow_paths reads them, plus `Test:` (test files
#     are written too);
#   - a `**Files:**` line and the bullet list under it. A bullet counts only when
#     it starts with a path or a write verb, so `Read:` and prose bullets do not.
#     A blank line ends the block only once something was listed.
# Only path-like tokens count, so a backticked note on a file line (`HAS_PLAN=`,
# a heading quoted as an anchor) is not a file.
plan_file_count() {
  awk "$_FENCE_AWK"'
    function emit_paths(line) {
      sub(/[[:space:]](—|–|--)[[:space:]].*$/, "", line)
      if (line !~ /`/) { print line; return }
      while (match(line, /`[^`]+`/)) {
        print substr(line, RSTART + 1, RLENGTH - 2)
        line = substr(line, RSTART + RLENGTH)
      }
    }
    function after_label(line) { sub(/^[^:]*:\**[[:space:]]*/, "", line); return line }
    skip { next }
    /^[[:space:]]*[-*]?[[:space:]]*\**(Create|Modify|Edit|Delete|Rename|Test)\**:/ {
      listed = 1; emit_paths(after_label($0)); next
    }
    tolower($0) ~ /^\**files( \([^)]*\))?\**:/ {
      rest = after_label($0)
      in_files = 1; listed = (rest != "")
      if (rest ~ /`/ && tolower(rest) !~ /^none/) emit_paths(rest)
      next
    }
    !in_files { next }
    /^[[:space:]]*$/ { if (listed) in_files = 0; next }
    /^[[:space:]]*[-*][[:space:]]+\[[ xX]\]/ { in_files = 0; next }
    /^[[:space:]]*[-*][[:space:]]/ {
      listed = 1
      item = $0; sub(/^[[:space:]]*[-*][[:space:]]+/, "", item)
      if (item ~ /^\**(Create|Modify|Edit|Delete|Rename|Test) \([^)]*\)\**:/) emit_paths(after_label(item))
      else if (item ~ /^\**`/ || item ~ /^[A-Za-z0-9_.\/-]+([[:space:]]+(—|–|--)[[:space:]].*)?$/) emit_paths(item)
      next
    }
    /^[[:space:]]/ { next }
    { in_files = 0 }
  ' | sed -E 's/:[0-9]+(-[0-9]+)?$//' \
    | { grep -E '^[A-Za-z0-9_./-]+$' || true; } \
    | { grep -E '[./]' || true; } \
    | sort -u | wc -l | tr -d ' '
}

plan_size_for() {
  local tasks="${1:-}" files="${2:-}"
  # Reject anything non-numeric rather than let arithmetic read it as 0: an
  # empty count (a missing plan file upstream) would otherwise satisfy the s
  # rule and label an unmeasured plan size:s — the cheapest size in bridge's
  # ladder, and the one that never triggers the size:l split.
  if [[ ! "$tasks" =~ ^[0-9]+$ || ! "$files" =~ ^[0-9]+$ ]]; then
    printf 'error: plan_size_for needs two counts, got tasks=%s files=%s\n' "$tasks" "$files" >&2
    return 2
  fi
  if (( tasks >= PLAN_SIZE_L_MIN_TASKS || files >= PLAN_SIZE_L_MIN_FILES )); then
    printf 'l\n'
  elif (( tasks <= PLAN_SIZE_S_MAX_TASKS && files <= PLAN_SIZE_S_MAX_FILES )); then
    printf 's\n'
  else
    printf 'm\n'
  fi
}

size_label_color() {
  case "$1" in
    s) printf 'C2E0C6\n' ;;
    m) printf 'FEF2C0\n' ;;
    l) printf 'F9D0C4\n' ;;
    *) printf 'error: unknown size %s\n' "$1" >&2; return 2 ;;
  esac
}

size_label_desc() {
  case "$1" in
    s) printf 'Small plan: at most 2 tasks and 5 files (set by /enrich)\n' ;;
    m) printf 'Medium plan: between size:s and size:l (set by /enrich)\n' ;;
    l) printf 'Large plan: 8+ tasks or 30+ files, split before dispatch (set by /enrich)\n' ;;
    *) printf 'error: unknown size %s\n' "$1" >&2; return 2 ;;
  esac
}
