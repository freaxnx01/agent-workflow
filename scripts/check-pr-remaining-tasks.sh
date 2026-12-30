#!/usr/bin/env bash
#
# check-pr-remaining-tasks.sh — list the plan tasks a PR body declares as
# remaining (#775). Query only: no network, no writes.
#
# The implementation contract tells the agent to keep its PR description current
# with the tasks that are done and the ones that remain. check-plan-coverage.sh
# grades files and cannot see a missing task that shares its files with a landed
# one (#746); the agent's own list can.
#
# A task counts as remaining when its label OPENS one of these:
#   - an unchecked box:            - [ ] Task 2: detector
#   - a list item under a heading that says only "Remaining", "Not yet done",
#     "Pending tasks" or the like
#   - an inline label:             Remaining: Task 2, Task 3
#   - a line or table row that ends its label or title in a status:
#                                  Task 2: not started
# Only opening labels count, so a test step that mentions a task is not one, and
# neither is a title such as "Task 2 — retry-pending guard". Checked boxes, code
# fences, code spans and HTML comments are ignored, and "None." ends a Remaining
# list. Known limit: a fence nested in a longer fence closes it early.
#
# Plain POSIX awk (mawk on some runners): no \b, no {m,n}.
#
# Required environment variables:
#   PR_BODY_FILE  the PR body, Markdown; may be empty
#
# Stdout: one line, the ascending comma-separated task numbers; empty for none.
#
# Exit codes: 0 listed; 2 PR_BODY_FILE unset or unreadable.
set -euo pipefail
IFS=$'\n\t'

if [[ -z "${PR_BODY_FILE:-}" || ! -r "$PR_BODY_FILE" ]]; then
  printf 'error: PR_BODY_FILE must name a readable file\n' >&2
  exit 2
fi

# remaining_tasks — one task number per line, in body order
remaining_tasks() {
  awk '
    BEGIN {
      open_words = "(remaining|outstanding|pending|to ?do|not (yet )?(done|started|implemented|finished))"
      only_open  = "^(still )?" open_words "( plan)?( tasks?| work| steps?| items?)?"
      not_done   = "not (yet )?(done|started|implemented|finished)"
      status     = "(still )?(" not_done "|remaining|outstanding|pending|to ?do)"
      sep        = "( +(-|–|—) +|: *| *[(])"
      line_end   = "( yet)?[ .)-]*$"
    }

    # take(s): print the task numbers s opens with ("task 2, task 3", "tasks 2
    # and 3") and return what follows them; "" when s opens with no task.
    function take(s) {
      if (!match(s, /^tasks? #?[0-9]+/)) return ""
      found = substr(s, 1, RLENGTH)
      s = substr(s, RLENGTH + 1)
      while (match(s, /^( *, *(and )?| +and +| *& *)(tasks? )?#?[0-9]+/)) {
        found = found " " substr(s, 1, RLENGTH)
        s = substr(s, RLENGTH + 1)
      }
      return s " "
    }
    function report(   parts, n, i) {
      gsub(/[^0-9]+/, " ", found)
      n = split(found, parts, " ")
      for (i = 1; i <= n; i++) print parts[i]
    }

    {
      line = tolower($0)
      sub(/\r$/, "", line)
    }
    line ~ /^ *(```|~~~)/ { fenced = !fenced; next }
    fenced { next }
    in_comment {
      if (!(end = index(line, "-->"))) next
      line = substr(line, end + 3)
      in_comment = 0
    }
    {
      gsub(/`[^`]*`/, "", line)
      gsub(/<!--([^-]|-[^-])*-->/, "", line)
      if (start = index(line, "<!--")) { line = substr(line, 1, start - 1); in_comment = 1 }
    }
    {
      bold = line ~ /^ *(\*\*|__).*(\*\*|__):? *$/
      gsub(/\*\*|__/, "", line)
      heading = bold || line ~ /^ *#+ /
      is_row = line ~ /^ *[|]/
      gsub(/[|]/, " - ", line)
      if (is_row) sub(/^[ -]+/, "", line)
      sub(/^ *#+ +/, "", line)
      is_item = is_row || line ~ /^[ \t]*([-*+]|[0-9]+[.)])[ \t]/
      sub(/^[ \t]*([-*+]|[0-9]+[.)])[ \t]+/, "", line)
      sub(/^[ \t]+/, "", line)
    }

    line ~ /^none[. ]*$/ { in_remaining = 0; next }
    line ~ /^\[x\]/ { next }
    line ~ /^\[ \]/ {
      sub(/^\[ \][ \t]*/, "", line)
      if (take(line) != "") report()
      next
    }
    !is_item && (heading || line ~ /: *$/) && line ~ ("^[^:]*:? *$") {
      in_remaining = line ~ (only_open "[:. ]*$")
      if (heading || in_remaining) next
    }
    line ~ (only_open ": *tasks? ") {
      sub(/^[^:]*: */, "", line)
      if (take(line) != "") report()
      next
    }
    {
      rest = take(line)
      if (rest == "") next
      if (is_item && in_remaining) { report(); next }
      if (rest ~ ("^( *(is|are))? +" not_done "[ .,;:)]") \
          || rest ~ ("^" sep not_done "[ .,;:)]") \
          || rest ~ (sep "((is|are) )?" status line_end)) report()
    }
  ' "$PR_BODY_FILE"
}

remaining_tasks | sort -nu | paste -sd, -
