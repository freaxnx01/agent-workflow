# Workflow-file guard reads `**Files:**` lines (#1106)

<!-- enrich-basis: 23c8b16a6aff1be80b28dade130cc3b7ed175bac90c95561d24c00b7c17029d5 -->

**Status:** approved (quick mode, headless `/enrich`)

## Problem

`plan_workflow_paths` (`scripts/lib/plan-workflows.sh:58-70`) reads only lines labelled `Create:`,
`Modify:`, `Edit:`, `Delete:` or `Rename:`. `/enrich` Step 4 tells plans to name their files on a
`**Files:**` line. A workflow file named only there passes the `/enrich` Step 5.5 warning and the
`/gh:implement` stop. The run then ends in a rejected push and an incomplete PR, which #664 was meant to
prevent. #1012 fixed the same gap in `plan_file_count`.

## Goal and non-goals

Goal: a workflow path on a `**Files:**` line, or in the list under it, counts as a write.

Non-goals: the App token's scope, the warning and stop texts, `_FENCE_AWK`, `plan_section`, the size
thresholds, and `scripts/lib/plan-scope.sh` with its merge-gate grading.

## Approaches

1. **One shared parser for both readers (chosen).** The Files-block parser from `plan_file_count` moves to
   `plan-workflows.sh`, which `plan-size.sh` already sources. Each reader keeps its own path filter.
2. Copy the Files-block rules into `plan_workflow_paths`. Rejected: this bug exists because #1012 fixed only
   one of two copies.
3. Use `plan_records` from `plan-scope.sh`. Rejected: it needs a `## Implementation Plan` heading, which the
   plan file scanned in Step 5.5 does not have. It also skips bare bullets and includes `Test:` paths.

## Design

A shared awk program, `_PLAN_FILE_ENTRIES_AWK`, prints the path tokens of a plan's file entries. The variable
`with_tests` decides whether `Test:` entries count: 1 for `plan_file_count`, 0 for `plan_workflow_paths`.

Outside fences:

1. A line labelled with a write verb is read as today, inside or outside a Files block.
2. A `Files:` line (any case, optional bold, optional parenthetical) opens a block. Its paths are read unless
   the text after the label starts with `none`. A line without backticks is read whole.
3. Inside a block, a bullet is read when it starts with a backticked token, is a plain path, or starts with a
   write verb plus a parenthetical such as `Modify (docs only):`.
4. `Read…:` and `Do not …:` bullets are skipped together with the bullets nested under them. With
   `with_tests=0` the same holds for `Test:` bullets.
5. The block ends as it does today: at a blank line after the list, at a `- [ ]` step, or at an unindented
   line that is not a bullet.

Text after a spaced dash (` — `) is commentary and is cut, as today.

## Measured effect

A prototype ran over the 244 committed plans. Seven plans that returned nothing now return their workflow
paths, and all seven do write those files. No plan loses a path, and no `plan_file_count` result changes.

## Testing

Layer-1 cases in `tests/run-plan-workflows-tests.sh` cover each accepted and skipped form, plus a
Files-line-only plan through both command fences. `tests/run-plan-size-tests.sh` stays green and gains two cases.

## Assumptions

- **A1** [high] Both readers share one parser in `scripts/lib/plan-workflows.sh`.
  Rejected: a second copy of the rules. `scripts/lib/plan-size.sh:33` already sources that file.
- **A2** [high] The list under a `**Files:**` line counts too, not only the line itself.
  Rejected: reading the line alone. `scripts/lib/plan-size.sh:50` treats both as one form.
- **A3** [high] `Test:` entries still do not count for the guard, inside a block as well.
  Rejected: counting them. `tests/run-plan-workflows-tests.sh:77` pins a `Test:` workflow path as not a write.
- **A4** [med] An unquoted path on a `**Files:**` line counts, for the guard and for the size.
  Rejected: requiring backticks as `scripts/lib/plan-size.sh:75` does. The guard's own rule is that missing a
  real write is the unsafe direction (`scripts/lib/plan-workflows.sh:56-57`).
- **A5** [med] Bullets nested under a `Read:` or `Do not …:` bullet do not count.
  Rejected: counting them as `plan_file_count` does today, because a false hit in the guard blocks a dispatch.
- **A6** [med] A backticked workflow path in brackets on a `**Files:**` line counts as a write.
  Rejected: cutting bracketed text, which could hide a real write.

## Consequences

- `/gh:implement` now stops on open issues whose plan names a workflow file only on a `**Files:**` line,
  #1102 among them, unless the repo has opted in.
- Issues enriched earlier carry no warning section. Their first signal is the stop at dispatch.
- The guard works for a repo's operator only after the installed copy in `~/.claude/scripts/lib/` is updated
  (`/update-commands`).
