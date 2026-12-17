#!/usr/bin/env bash
# azdo-pr-text.sh — the title and description the Azure DevOps driver opens its
# ai-implement draft PR with (#821).
#
# Source this file, then call:
#   azdo_pr_title <issue-number> <work-item-title>   # commit subjects on stdin
#   azdo_pr_body  <issue-number> <result-file>
#
# On GitHub the agent runs `gh pr create` itself and writes summary, changes and
# testing into the body. On Azure DevOps the driver opens the PR, and before this
# the PR said only "Implement #N" / "Implements work item #N." -- a reviewer had
# to open the pipeline log to learn what changed.
#
# Both caps come from Azure DevOps, which rejects anything over them, and both
# count CHARACTERS, not bytes:
#   * a PR description of more than 4000 characters;
#   * a PR title of more than 400 characters.
# A multibyte summary (umlauts, emoji) therefore cannot be cut with byte
# arithmetic -- that would both miscount and split a code point -- so the cutting
# is done in python3, which indexes strings by character.
#
# Agent text is untrusted: control characters are stripped before anything
# reaches `az`. In the body newline and tab survive (it is Markdown); in the
# title every whitespace run collapses to a single space, so a work-item title
# written across several lines still yields one line. "Control characters"
# covers C0, DEL, C1 and the bidi overrides/isolates, which can reorder what a
# reviewer sees. Input that is not UTF-8 is decoded with replacement rather than
# failing: an empty title would stop the PR from opening at all.
#
# Azure DevOps acts on what a PR description says: `@name` notifies people and
# `#<id>` links (or, with a keyword, transitions) work items. A word joiner
# (U+2060) after `@` and after a `#` that precedes a digit keeps the text
# readable but inert. The driver's own `Implements work item #<n>.` line is
# appended afterwards and keeps its link.

# 4000 chars total, including the work-item line, which is never cut.
_AZDO_PR_BODY_MAX=4000
_AZDO_PR_TITLE_MAX=400
_AZDO_PR_STRIP_RE='[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]'
_AZDO_PR_CC_RE='^(feat|fix|perf|refactor|docs|test|chore|ci|build|style|revert)(\([^)]+\))?!?: .+'

# azdo_pr_title <issue-number> <work-item-title>
#
# Reads commit subjects (oldest first, one per line) on stdin and prints the
# title on stdout, without a trailing newline. Always exits 0.
#
# First match wins: a Conventional Commits work-item title; else the first
# non-`test` Conventional Commits commit subject (a TDD plan's first commit is
# usually `test: …`, which describes the test and not the PR); else
# `Implement #<n>: <work item title>`, or `Implement #<n>` with no title.
azdo_pr_title() {
  local issue="${1:?azdo_pr_title requires an issue number}" title="${2-}"
  python3 -c '
import os, re, sys

issue, work_item_title, cc_pattern, limit, strip = sys.argv[1:6]
# argv arrives surrogate-escaped when it is not UTF-8; writing that out would fail.
work_item_title = os.fsencode(work_item_title).decode("utf-8", "replace")
limit = int(limit)
cc = re.compile(cc_pattern)

def clean(text):
    # Tab, newline and carriage return are whitespace here and collapse below;
    # every other control character is dropped outright.
    text = re.sub(strip, "", text)
    text = re.sub(r"@(?=\w)", "@\u2060", re.sub(r"#(?=\d)", "#\u2060", text))
    return " ".join(text.split())

# Read stdin before deciding anything, even when the work-item title already
# answers: the caller pipes git log in under "set -o pipefail", where a producer
# killed by SIGPIPE turns a successful title into a failed pipeline (#660, same
# class as #280 and #547).
subjects = sys.stdin.buffer.read().decode("utf-8", "replace").splitlines()

def chosen():
    work_item = clean(work_item_title)
    if cc.match(work_item):
        return work_item
    for line in subjects:
        subject = clean(line)
        if cc.match(subject) and not subject.startswith("test"):
            return subject
    if work_item:
        return "Implement #%s: %s" % (issue, work_item)
    return "Implement #%s" % issue

title = chosen()
if len(title) > limit:
    title = title[:limit - 1] + "…"
sys.stdout.write(title)
' "$issue" "$title" "$_AZDO_PR_CC_RE" "$_AZDO_PR_TITLE_MAX" "$_AZDO_PR_STRIP_RE"
}

# azdo_pr_body <issue-number> <result-file>
#
# Prints the PR description on stdout: the agent's closing message (`.result` of
# the imported result JSON), a blank line, then `Implements work item #<n>.`.
# With an empty, whitespace-only, missing or unparsable result the description is
# that last line alone -- exactly what the PR carried before #821. Always exits 0.
azdo_pr_body() {
  local issue="${1:?azdo_pr_body requires an issue number}" result_file="${2-}"
  local text=''
  # Unparsable or unreadable is an answer, not an error: the body then falls back
  # to the work-item line rather than failing the run that produced the commits.
  if [[ -n "$result_file" && -r "$result_file" ]]; then
    text="$(jq -r '.result // empty' "$result_file" 2>/dev/null || true)"
  fi
  printf '%s' "$text" | python3 -c '
import re, sys

issue, limit, strip = sys.argv[1], int(sys.argv[2]), sys.argv[3]
work_item_line = "Implements work item #%s." % issue
marker = "\n\n_[truncated; the full agent summary is in the pipeline log]_"
tail = "\n\n" + work_item_line

# Keep tab and newline: the summary is Markdown and its headings matter. Carriage
# return is dropped too, as before.
text = sys.stdin.buffer.read().decode("utf-8", "replace")
text = re.sub(strip, "", text.replace("\r", "")).strip()
text = re.sub(r"@(?=\w)", "@\u2060", re.sub(r"#(?=\d)", "#\u2060", text))
if not text:
    sys.stdout.write(work_item_line)
elif len(text) + len(tail) <= limit:
    sys.stdout.write(text + tail)
else:
    keep = limit - len(marker) - len(tail)
    sys.stdout.write(text[:keep] + marker + tail)
' "$issue" "$_AZDO_PR_BODY_MAX" "$_AZDO_PR_STRIP_RE"
}
