# plan_file_count reads the `**Files:**` line (#1012)

**Status:** approved (quick mode, headless `/enrich`)

## Problem

`plan_file_count` (`scripts/lib/plan-size.sh:49-63`) reads only lines labelled
`Create:`, `Modify:`, `Edit:`, `Delete:`, `Rename:` or `Test:`. A plan that names
its files on or under a `**Files:**` line counts 0 files, so its size comes from
the task count alone and an oversized plan can miss `size:l`, the split trigger.

This is the common form, not an edge case: `/enrich` Step 4 tells writing-plans to
put the paths on a one-line `**Files:**`. Of the 232 plans in
`docs/superpowers/plans/` on 2026-12-22, 67 count 0 files.

## Goal and non-goals

Goal: count those paths, with the same path filter and de-duplication as today.

Non-goals: new thresholds, a change to `_FENCE_AWK`, a change to
`plan_workflow_paths` (see Follow-up), a change to `check-plan-coverage.sh`.

## Approaches

1. **Track a Files block inside the existing awk program (chosen).** One pass, one
   path filter, and the labelled lines keep their current rule.
2. Reuse the parser of `check-plan-coverage.sh`. Rejected: it needs an issue body
   with an `## Implementation Plan` heading and does not read bare bullets.
3. Count every backticked path in a task. Rejected: step prose names files that the
   task only reads or runs.

## Design

Outside fences, in this order:

1. A line labelled with a write verb is read as today, inside or outside a block.
2. A `Files:` line (any case, optional bold, optional parenthetical such as
   `**Files (per concept):**`) opens a block. Its own backticked tokens are read,
   unless the text after the label starts with `none`.
3. Inside a block, a bullet is read when its text starts with a backticked token, is
   a plain path, or starts with a write verb plus a parenthetical
   (`Modify (docs only):`). Any other bullet (`Read:`, `Do not modify:`, prose) is
   skipped but does not end the block.
4. A block ends at a blank line once something was listed, at a heading or other
   unindented non-bullet line, and at a `- [ ]` step. A blank line directly after a
   bare `**Files:**` does not end it. Indented continuation lines are skipped.

Trailing ` — ` commentary is cut and the path filter is unchanged.

## Measured effect

A prototype of this rule over the 232 committed plans: 73 counts rise, none fall, and
plans counting 0 drop from 67 to 3. Six plans move from `s` to `m`; none move to `l`.
The thresholds therefore stay.

## Testing

Layer-1 cases in `tests/run-plan-size-tests.sh`: each accepted form, each skipped
form, each block end, fences, de-duplication, and a two-task plan with 30 paths
under `**Files:**` that must size `l`.

## Follow-up, not in scope

`plan_workflow_paths` (`scripts/lib/plan-workflows.sh`) has the same blind spot: a
workflow file named only on a `**Files:**` line passes the Step 5.5 warning and the
`/gh:implement` stop. It needs its own issue, because a false hit there blocks a
dispatch instead of nudging a size.
