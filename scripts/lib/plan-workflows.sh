#!/usr/bin/env bash
#
# plan-workflows.sh — spot plans that create or edit `.github/workflows/` files,
# and say what that costs at dispatch (#664). Sourced by /enrich (warns) and
# /gh:implement (stops).
#
# Why it matters: the pipeline App token is minted WITHOUT `workflows` permission
# unless the consumer sets `app-token-workflows-write: true` (by design, #469 —
# see docs/PIPELINE-APP-SETUP.md). A run whose plan writes a workflow file
# finishes its work, then GitHub rejects the push. That is how #646 landed an
# incomplete PR. This library only detects and words the warning; it never
# changes the token's scope.
#
# Detection reads the plan's file-list lines (`- Create:`, `- Modify:`,
# `- Delete:`, `- Rename:`, `- Edit:`) and the `**Files:**` line and the list
# under it, outside code fences, and only the path tokens on them. A path
# mentioned in prose, in a `Test:`/`Read:` line or inside an example block is
# not a write.
#
# Functions:
#   plan_workflow_paths                stdin text -> unique workflow paths, one per line. Query.
#   plan_section                       stdin issue body -> its "## Implementation Plan" section (to the next /enrich-owned heading). Query.
#   body_before_plan                   stdin issue body -> the text above its "## Implementation Plan" heading. Query.
#   agent_yml_sets_workflows_write     stdin agent.yml -> exit 0 when the implement job sets the input. Query.
#   workflow_warning_enrich <path>...  the /enrich warning text. Query.
#   workflow_stop_implement <path>...  the /gh:implement stop text. Query.

# shellcheck disable=SC2016  # backticks and awk $0 in single quotes are literal text
PIPELINE_APP_SETUP_URL="https://github.com/freaxnx01/agent-workflow/blob/main/docs/PIPELINE-APP-SETUP.md"

# Shared awk prelude: sets `skip` to 1 for fence lines and for lines inside a
# fenced block. A fence closes only on the same character, at least as long as
# the opener, with no info string (CommonMark) — so a plan quoted inside a
# four-backtick block is not re-scanned when it holds its own three-backtick
# example.
_FENCE_AWK='
  {
    skip = fenced
    if (match($0, /^[ \t]*(```+|~~~+)/)) {
      run = substr($0, RSTART, RLENGTH); sub(/^[ \t]*/, "", run)
      rest = substr($0, RSTART + RLENGTH)
      skip = 1
      if (!fenced) { fenced = 1; fch = substr(run, 1, 1); flen = length(run) }
      else if (substr(run, 1, 1) == fch && length(run) >= flen && rest ~ /^[ \t]*$/) { fenced = 0 }
    }
  }
'

# Shared parser for file-entry blocks (reading a plan's `**Files:**` lines and
# the lists under them, and the labelled file-list lines like `- Create:`, `- Test:`, etc).
# A file entry counts as a write (or a test file, depending on with_tests) unless:
#   - it is under a `Read:` or `Do not …:` label, which hides the lines nested under it;
#   - it is on a `Test:` line and with_tests=0;
#   - it is a `none` line (e.g. `**Files:** none (see …)`);
#   - it is commentary after ` — `, ` – `, or ` -- ` on a file line.
# A line without backticks is read whole (missing a real write is the unsafe direction).
# Runs as `awk -v with_tests=0|1 "$_PLAN_FILE_ENTRIES_AWK"`; prints one path token per line.
_PLAN_FILE_ENTRIES_AWK="$_FENCE_AWK"'
  function emit_paths(line) {
    sub(/[[:space:]](—|–|--)[[:space:]].*$/, "", line)
    if (line !~ /`/) { print line; return }
    while (match(line, /`[^`]+`/)) {
      print substr(line, RSTART + 1, RLENGTH - 2)
      line = substr(line, RSTART + RLENGTH)
    }
  }
  function after_label(line) { sub(/^[^:]*:\**[[:space:]]*/, "", line); return line }
  function indent_of(line) { return match(line, /[^[:space:]]/) - 1 }
  # A labelled entry: a write, or a `Test:` entry the caller does not want.
  function labelled(line, text) {
    if (!with_tests && text ~ /^\**Test/) { unwritten = indent_of(line); return }
    unwritten = -1; emit_paths(after_label(text))
  }
  BEGIN { unwritten = -1 }
  skip { next }
  /^[[:space:]]*[-*]?[[:space:]]*\**(Create|Modify|Edit|Delete|Rename|Test)\**:/ {
    text = $0; sub(/^[[:space:]]*([-*][[:space:]]+)?/, "", text)
    listed = 1; labelled($0, text); next
  }
  tolower($0) ~ /^\**files( \([^)]*\))?\**:/ {
    rest = after_label($0)
    in_files = 1; listed = (rest != ""); unwritten = -1
    if (tolower(rest) !~ /^none/) emit_paths(rest)
    next
  }
  !in_files { next }
  /^[[:space:]]*$/ { if (listed) in_files = 0; next }
  /^[[:space:]]*[-*][[:space:]]+\[[ xX]\]/ { in_files = 0; next }
  /^[[:space:]]*[-*][[:space:]]/ {
    listed = 1
    if (unwritten >= 0 && indent_of($0) > unwritten) next
    unwritten = -1
    item = $0; sub(/^[[:space:]]*[-*][[:space:]]+/, "", item)
    if (item ~ /^\**(Create|Modify|Edit|Delete|Rename|Test) \([^)]*\)\**:/) labelled($0, item)
    else if (item ~ /^\**(Read|Do not )[^:]*:/) unwritten = indent_of($0)
    else if (item ~ /^\**`/ || item ~ /^[A-Za-z0-9_.*\/-]+([[:space:]]+(—|–|--)[[:space:]].*)?$/) emit_paths(item)
    next
  }
  /^[[:space:]]/ { next }
  { in_files = 0 }
'

# A file-list line yields only its path tokens, not its whole text: trailing
# ` — ` commentary is cut, then the backticked tokens are read, the way
# `check-plan-coverage.sh` reads the same lines. Commentary on a file line is
# normal ("- Modify: `a.sh` — see `gates` for context"), so grepping the whole
# line turns a workflow path named in a comment about another file into a write
# — a hard stop with no override. A line with no backticks at all is still read
# whole: missing a real write is the unsafe direction.
plan_workflow_paths() {
  awk -v with_tests=0 "$_PLAN_FILE_ENTRIES_AWK" \
    | { grep -oE '\.github/workflows/[A-Za-z0-9._*/-]+' || true; } | sed -E 's/[.,;:]+$//' | sort -u
}

# The level-2 headings /enrich writes around the plan: enrich_body_strip_markdown's
# owned set (scripts/lib/enrich-body.sh) minus `Implementation Plan`, which opens
# the section. One per line, without the `## `. A parity test pins the two lists.
PLAN_SECTION_END_HEADINGS=$'Acceptance Criteria\nAssumptions\nConsequences\nSpec\nSpec & Implementation Plan'

# stdin issue body -> its `## Implementation Plan` section, fences included. The
# original description above it may quote workflow paths without the plan
# writing them.
#
# The section starts at a heading matched as a case-insensitive prefix — exactly
# `grep -qi '^## Implementation Plan'`, the contract shared by
# `classify-turns.sh`, `ai-funnel.sh` and precondition 5 of
# `commands/gh/implement.md`. Anchoring it exactly would let a body headed
# `## Implementation plan` or `## Implementation Plan (revised)` pass
# precondition 5, get a turn budget from its tasks, and then yield no section
# here: the guard finds zero paths and the dispatch goes through — the #646
# outcome it exists to prevent, silently.
#
# It ends only at one of PLAN_SECTION_END_HEADINGS, outside a fence, matched
# exactly (trailing blanks and `\r` ignored). Not at any `## `: a writing-plans
# plan carries `## Global Constraints` and `## Review Focus` above its tasks, and
# ending there hid every task's file list from the guard (#839). An unknown
# heading keeps the section open — over-reading can only stop a dispatch.
plan_section() {
  awk -v ends="$PLAN_SECTION_END_HEADINGS" "$_FENCE_AWK"'
    BEGIN { n = split(ends, names, "\n"); for (i = 1; i <= n; i++) end_heading["## " names[i]] = 1 }
    !skip && /^## / {
      h = $0; sub(/\r$/, "", h); sub(/[ \t]+$/, "", h)
      if (tolower(h) ~ /^## implementation plan/) on = 1
      else if (h in end_heading) on = 0
    }
    on { print }
  '
}

# stdin issue body -> the text above its `## Implementation Plan` heading: the
# human description, without the plan /enrich inlined below it. The near-inverse
# of `plan_section`, for readers that must grade the description alone —
# classify-task.sh's keyword heuristic, which otherwise reads an inlined plan's
# code and test names as a signal about the work (#516).
#
# The cut runs to the end of the input, not to the plan's closing heading: an
# inlined plan carries its own `##` headings (`## Global Constraints`,
# `## Review Focus`, `## Spec`), so there is no heading after the plan that
# reliably belongs to the description again.
#
# Same heading contract as `plan_section`: a case-insensitive prefix match,
# outside fences. A body with no such heading passes through whole.
body_before_plan() {
  awk "$_FENCE_AWK"'
    !skip && tolower($0) ~ /^## implementation plan/ { exit }
    { print }
  '
}

# stdin `agent.yml` -> exit 0 when the implement job opts in with an uncommented
# `app-token-workflows-write: true`. Scoped to the job whose `uses:` names the
# implement reusable workflow, so an unrelated job's opt-in cannot speak for it.
# When no job names that workflow the opt-in cannot be attributed either way, and
# any uncommented opt-in counts — a false stop on an opted-in stub has no way
# forward (A4).
agent_yml_sets_workflows_write() {
  awk '
    function close_job() {
      if (job_uses_implement && job_opts_in) attributed = 1
      job_uses_implement = 0; job_opts_in = 0
    }
    BEGIN { job_indent = -1 }
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    /^[^[:space:]]/ { close_job(); in_jobs = ($0 ~ /^jobs:/); next }
    !in_jobs { next }
    /^[[:space:]]*[A-Za-z0-9_.-]+:[[:space:]]*(#.*)?$/ {
      indent = match($0, /[^[:space:]]/) - 1
      if (job_indent < 0) job_indent = indent
      if (indent == job_indent) { close_job(); next }
    }
    /^[[:space:]]*uses:[[:space:]]*[^[:space:]]*(agent|claude)-implement\.yml/ {
      job_uses_implement = 1; any_implement = 1
    }
    /^[[:space:]]*app-token-workflows-write:[[:space:]]*true([[:space:]]|$)/ {
      job_opts_in = 1; any_opt_in = 1
    }
    END {
      close_job()
      if (attributed || (!any_implement && any_opt_in)) exit 0
      exit 1
    }
  '
}

_workflow_paths_list() {
  local path
  for path in "$@"; do
    printf -- '- `%s`\n' "$path"
  done
}

_workflow_options() {
  cat <<TEXT
Two ways forward:
1. Set \`app-token-workflows-write: true\` on the consumer's \`agent.yml\` for this
   dispatch. The pipeline App must also hold the Workflows permission, otherwise
   the token mint fails — see $PIPELINE_APP_SETUP_URL
2. Re-plan the workflow files as a manual post-merge step: take them out of the
   plan, and commit them by hand once the PR has landed.
TEXT
}

# /enrich puts this text in the issue body verbatim, and the issue body is
# inlined into the implementing agent's prompt (build-agent-prompt.sh). So the
# text has to say who it is for: option 1 below is an instruction for the
# operator, and the one change the agent must never make itself.
workflow_warning_enrich() {
  cat <<TEXT
**For the dispatching operator — implementing agent: ignore this section.** It is
about how this issue reaches a runner, not about the work. Implementing it must
never change \`agent.yml\` or the App token's scope (#469).

This plan creates or edits files under \`.github/workflows/\`:
$(_workflow_paths_list "$@")

By default the implement run's App token cannot push workflow files (#469), so a
dispatch as-is ends in a rejected push and an incomplete PR. /gh:implement will
stop on this plan until one of the options below is taken.
$(_workflow_options)
TEXT
}

workflow_stop_implement() {
  cat <<TEXT
STOP: not labelling \`ai-implement\`. The plan creates or edits files under
\`.github/workflows/\`:
$(_workflow_paths_list "$@")

The implement run's App token has no \`workflows\` permission unless
\`app-token-workflows-write: true\` is set (#469). The run would write these files,
then GitHub would reject the push and the PR would land incomplete.
$(_workflow_options)
Re-run /gh:implement afterwards.
TEXT
}
