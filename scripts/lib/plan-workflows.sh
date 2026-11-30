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
# `- Delete:`, `- Rename:`, `- Edit:`), outside code fences. A path mentioned in
# prose, in a `Test:`/`Read:` line or inside an example block is not a write.
#
# Functions:
#   plan_workflow_paths                stdin text -> unique workflow paths, one per line. Query.
#   plan_section                       stdin issue body -> its "## Implementation Plan" section. Query.
#   agent_yml_sets_workflows_write     stdin agent.yml -> exit 0 when the input is true. Query.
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

plan_workflow_paths() {
  awk "$_FENCE_AWK"'
    !skip && /^[[:space:]]*[-*]?[[:space:]]*\**(Create|Modify|Edit|Delete|Rename)\**:/ { print }
  ' | { grep -oE '\.github/workflows/[A-Za-z0-9._*/-]+' || true; } | sed -E 's/[.,;:]+$//' | sort -u
}

# stdin issue body -> its `## Implementation Plan` section, fences included (up
# to the next level-2 heading outside a fence). The original description above
# it may quote workflow paths without the plan writing them.
plan_section() {
  awk "$_FENCE_AWK"'
    !skip && /^## / { on = ($0 ~ /^## Implementation Plan[[:space:]]*$/) }
    on { print }
  '
}

agent_yml_sets_workflows_write() {
  grep -qE '^[[:space:]]*app-token-workflows-write:[[:space:]]*true([[:space:]]|$)'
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

workflow_warning_enrich() {
  cat <<TEXT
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
