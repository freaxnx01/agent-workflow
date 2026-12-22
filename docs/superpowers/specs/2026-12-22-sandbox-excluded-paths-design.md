# New files on sandbox-excluded paths are no longer dropped silently (#1020)

**Status:** approved (quick mode, headless `/enrich`)

## Problem

`scripts/exclude-sandbox-placeholders.sh` writes the names of bubblewrap's
placeholder files into `.git/info/exclude`, so no `git add -A` commits them. Two
real cases are hidden with them:

1. A genuinely new `.mcp.json`, `.claude/settings.json` or similar is skipped by
   the agent's `git add -A` and by the salvage commit. The PR ships without it and
   nothing says so. The agent prompt never mentions it, and
   `docs/CONSUMER-SETUP.md` item 8 lists only part of the paths.
2. The sweep excludes every untracked, empty file without a write bit. A real file
   of that kind is dropped without a trace in the run log.

The issue comment adds three leftovers from the review of #1024: a missing order
check in `tests/run-subprocess-env-scrub-tests.sh`, a wrong exit-code comment in
`scripts/probe-subprocess-isolation.sh`, and an old spec that still claims an
env-only fallback.

## Goal and non-goals

Goal: the agent knows the paths and how to stage them, and every file the sweep
hides is visible in the log.

Non-goals: changing which paths are excluded, limiting the sweep, editing any
workflow file, the Azure DevOps implement prompt (that path does not run the
exclude script before the implementing agent).

## What was measured

In a bubblewrap sandbox with the CLI's namespace flags (2026-12-22):

- `git add -f` on a real file that is bound read-only works.
- `git add -f` on a path masked with `/dev/null` fails:
  `can only add regular files, symbolic links or git-directories`. A shell write to
  such a path goes to `/dev/null` and is lost.

So `git add -f` alone is not a sufficient rule. Not measured: whether the file tools
of the pinned CLI 2.1.270 can create every one of these paths with the scrub on. The
prompt therefore also says what to do when git refuses.

## Approaches

1. **Prompt rule plus a sweep log (chosen).** Small, and it matches the acceptance
   criteria.
2. Limit the sweep to paths outside tracked directories. Rejected: a placeholder of
   a newer CLI inside a tracked directory would be committed again, and a dropped
   file elsewhere would stay invisible.
3. Drop non-empty files from the exclude list after the agent ran. Rejected: it does
   not help the agent's own `git add -A`, which runs earlier.

## Design

1. **Implement prompt.** `scripts/build-agent-prompt.sh`, GitHub branch only, for
   every agent (the workflow runs the exclude script for all of them). A new
   paragraph after the `git push` one names all 11 excluded files and the 6 names
   excluded only as plain files. It says:
   - create such a file with the file-editing tool, not from the shell
   - stage it by name with `git add -f <path>`, as a separate command
   - only for files the task creates: empty ones the agent did not write are
     placeholders and stay out
   - when git refuses the file, name it in the PR body
2. **Self-fix prompt.** `scripts/lib/self-fix-prompt.md` gets the same rule in short.
   The script commits afterwards with `git add -A`, which keeps what is already
   staged.
3. **Sweep log.** For each path it excludes, the sweep prints
   `sandbox placeholder excluded from git: <path>` to **stderr**. Stdout of that
   function is the pattern list and ends up in the exclude file. The path is printed
   with `%q`, so a newline in a file name cannot start a `::command::` line.
4. **CONSUMER-SETUP item 8** lists all paths and mentions the log line.
5. **No drift.** The tests take the names from the exclude file that the script
   really writes, and check them, in backticks, against both prompts and item 8.
6. **Order check.** `check()` in `tests/run-subprocess-env-scrub-tests.sh` reports a
   probe step that no setup step precedes in its job. A mutation swaps the two.
7. **Probe header.** Exit 0 on every decision; non-zero only when writing
   `GITHUB_ENV` or `GITHUB_OUTPUT` fails. That is safe: the step has
   `continue-on-error`, and the Claude steps fall back to `'0'`.
8. **Old spec.** The three env-only claims in
   `docs/ai-notes/specs/2026-12-19-agent-secret-and-comment-hardening-design.md`
   are corrected, and its status names #1024.

## Consequences

- When the agent ignores the rule, a new file on the fixed list is still missing from
  a salvage commit. The sweep log does not show it: it covers only swept paths, not
  the fixed list.
- A path is logged once per checkout. After that it is in the exclude file and the
  next sweep no longer sees it.
- Every GitHub implement prompt grows by about 15 lines.
