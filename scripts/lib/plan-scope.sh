#!/usr/bin/env bash
#
# plan-scope.sh — read an issue's Implementation Plan (#1064). Sourced by
# scripts/check-plan-coverage.sh (grades a PR against the plan),
# scripts/check-plan-loss.sh (which plan files a self-fix dropped) and
# scripts/self-fix-pr.sh (renders the plan into the fix and re-review prompts).
#
# Sourced, so it sets no shell options of its own (as lib/plan-size.sh).
#
# Functions:
#   plan_records <issue-body-file>        the plan as a record stream. Query.
#   plan_scope_markdown <issue-body-file> the plan tasks and the issue's
#                                         acceptance criteria as Markdown, empty
#                                         when it has neither. Query.

# One record per line:
#   P                   the plan heading was seen
#   T<TAB>n<TAB>title   a task heading; title is the heading text after the
#                       number (e.g. ": Review leftovers"), tabs squashed to
#                       spaces
#   N<TAB>n             task n says `**Files:** none`
#   F<TAB>n<TAB>p       task n names path p
#
# Parsing rules:
#   - only from a `## Implementation Plan` heading onward (a suffix such as
#     "(revised)" is fine); once a task has been seen, the next non-task h2
#     (e.g. `## Spec`) ends the plan. h2s before the first task
#     (`## Global Constraints`) do not;
#   - lines inside fenced code blocks are ignored (a fence closes on a line of
#     at least as many backticks as opened it, so ```` can wrap ```);
#   - file lines are `- Create|Modify|Test|Delete|Rename: ...`; each backticked
#     token on the line counts when it is path-shaped (contains `/` or ends in
#     a `.ext`), with a trailing `:<digit>...` line range stripped. A Rename
#     line contributes both paths. A one-line `**Files:** ...` (with or
#     without a verb in front of the paths) is read the same way.
plan_records() {
  awk '
    function ticks(s,   n) { n = 0; while (substr(s, n + 1, 1) == "`") n++; return n }
    function paths(line, task,   path) {
      while (match(line, /`[^`]+`/)) {
        path = substr(line, RSTART + 1, RLENGTH - 2)
        line = substr(line, RSTART + RLENGTH)
        sub(/:[0-9].*$/, "", path)
        if (path ~ /\// || path ~ /\.[A-Za-z0-9]+$/) print "F\t" task "\t" path
      }
    }
    {
      t = ticks($0)
      if (infence) { if (t >= flen && $0 ~ /^`+[[:space:]]*$/) infence = 0; next }
      if (t >= 3) { infence = 1; flen = t; next }
    }
    !inplan && tolower($0) ~ /^## implementation plan/ { inplan = 1; print "P"; next }
    !inplan { next }
    /^###? Task [0-9]+/ {
      match($0, /Task [0-9]+/)
      task = substr($0, RSTART + 5, RLENGTH - 5)
      title = substr($0, RSTART + RLENGTH)
      gsub(/\t/, " ", title)
      print "T\t" task "\t" title
      next
    }
    /^## / && task != "" { exit }
    task != "" && tolower($0) ~ /^\*\*files:\*\*[[:space:]]*none/ { print "N\t" task; next }
    task != "" && /^- (Create|Modify|Test|Delete|Rename): / { paths($0, task); next }
    # One-line forms, as headless /enrich writes them in some repos:
    #   **Files:** modify `game.js` (line 1987, ...) and create `docs/x.md`   (game-rhyflitzer #454)
    #   **Files:** `world.js` (`cutNetwork`, `world.js:425-431`), `tests/x.mjs` (#147, #449)
    # The prose is free; only backticked tokens that look like paths count.
    task != "" && tolower($0) ~ /^\*\*files:\*\*/ { paths($0, task); next }
  ' "$1"
}

# The issue's acceptance criteria: the non-empty lines of every h2 section
# above the plan heading whose title starts with "acceptance criteria" (#1020
# had two). Fenced blocks are skipped, so a heading inside an example is not
# one.
_plan_criteria() {
  awk '
    function ticks(s,   n) { n = 0; while (substr(s, n + 1, 1) == "`") n++; return n }
    {
      t = ticks($0)
      if (infence) { if (t >= flen && $0 ~ /^`+[[:space:]]*$/) infence = 0; next }
      if (t >= 3) { infence = 1; flen = t; next }
    }
    tolower($0) ~ /^## implementation plan/ { exit }
    /^## / { incrit = (tolower($0) ~ /^##[[:space:]]*acceptance criteria/); next }
    incrit && NF { print }
  ' "$1"
}

plan_scope_markdown() {
  local body="$1" records criteria kind task title path
  records="$(plan_records "$body")"

  local tasks_md='' files_md
  while IFS=$'\t' read -r kind task title; do
    [[ "$kind" == "T" ]] || continue
    files_md=''
    while IFS= read -r path; do
      [[ -n "$path" ]] || continue
      [[ -n "$files_md" ]] && files_md+=', '
      files_md+="\`$path\`"
    done <<< "$(awk -F'\t' -v t="$task" '$1 == "F" && $2 == t { print $3 }' <<< "$records")"
    [[ -n "$files_md" ]] || files_md='none named'
    tasks_md+="- Task ${task}${title} — files: ${files_md}"$'\n'
  done <<< "$records"

  criteria="$(_plan_criteria "$body")"

  if [[ -n "$tasks_md" ]]; then
    printf 'Plan tasks:\n\n%s' "$tasks_md"
    [[ -n "$criteria" ]] && printf '\n'
  fi
  if [[ -n "$criteria" ]]; then
    printf 'Acceptance criteria:\n\n%s\n' "$criteria"
  fi
}
