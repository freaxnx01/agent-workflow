# Self-fix keeps plan work — design

Issue: #1064

## Why

On PR #1059 the self-fix pass reverted a whole plan task to satisfy a low-severity
"mixed scope" note (`eec5fa5`). The re-review approved the smaller diff. Only the
gate's coverage recheck held the PR, and a human had to restore the work (`c7abfc2`).

Three gaps caused it:

- The fix agent never sees the plan. `scripts/lib/self-fix-prompt.md` tells it to
  "resolve every concern below".
- Nothing compares the PR before and after a fix.
- The re-review never sees the plan either, so it cannot notice a lost task.

## Goals

- A fix that removes all changes to a file named by a plan task is never pushed.
  The run holds, and a PR comment names the task.
- The fix agent and the re-review both get the plan tasks and acceptance criteria.

## Non-goals

- No edit under `.github/workflows/` (the App token cannot push those).
- The first review does not get the plan. The issue asks for the re-review only.
- No guard on Azure DevOps. That path has no coverage grading today.

## Design

### Reading the plan

`scripts/fetch-pr-plan.sh` finds the issue the PR closes (through
`find-pipeline-pr.sh` in PR mode) and writes the issue body and the PR's base
branch into a directory. The self-fix step has no `ISSUE_NUMBER`, so the issue has
to come from the PR. `self-fix-pr.sh` calls it right after the clone, before the
agent runs.

The plan parser moves from `check-plan-coverage.sh` to `scripts/lib/plan-scope.sh`,
so the coverage grade and the guard read a plan the same way. The library also
renders the tasks, their files and the acceptance criteria as Markdown.

### The guard

`self-fix-pr.sh` lists the files the PR changes against its merge base, before the
agent runs and again after the fix commit. `scripts/check-plan-loss.sh` prints each
plan path that was in the first list and is missing from the second, with its task.

If anything is printed, the script does not push. It comments on the PR with the
tasks and files, prints an `::error::` line and exits 3. `self-fix-loop.sh` already
treats a failed fix as "stop, keep the last verdict". That verdict is
`request_changes`, so the gate holds the PR.

The check is per file, which is stricter than the coverage grade: the grade only
turns `partial` when every file of a task is gone.

When the plan cannot be read, the guard is off for that run and says so with a
`::warning::`. The gate's coverage recheck still applies.

### The prompts

The self-fix prompt says that plan tasks and acceptance criteria are in scope by
definition and must not be reverted for a review note, that a `low` concern never
justifies deleting or reverting implementation, and that a scope objection is
answered by quoting the task or criterion. The task list follows.

`self-fix-pr.sh` writes the same list to `SELF_FIX_SCOPE_FILE`, a temp file owned by
the loop. The loop passes it to `review-pr.sh` as `PLAN_SCOPE_FILE`. With a
non-empty file the review prompt gains a "Required plan work" section. Without one,
the prompt has no such section.

## Approaches considered

1. **Guard before the push, in `self-fix-pr.sh`** (chosen). The branch keeps the
   complete work, so nothing has to be restored. It costs the good part of a mixed fix.
2. **Compare after the push, in the loop.** Works on both forges, but leaves the bad
   commit on the PR, which is the manual repair from the incident.
3. **Restore the lost files automatically.** Keeps the good fixes, but can combine a
   restored file with code changed around it, and nobody would have looked at that.

## Testing

Layer-1, no network: `tests/run-self-fix-plan-tests.sh` with a fixture shaped like
#1020's plan. It uses a local bare remote to prove the branch did not move, and runs
the real loop, fix script and guard together for the incident case.
