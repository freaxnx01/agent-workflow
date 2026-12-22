# #305: gap analysis against loop and graph engineering patterns

Status: blocked. Headless `/enrich` stopped at a ⛔ item because neither reference source could be read. There is no plan.
Date: 2026-12-18

## Question

#305 asks for a comparison of agent-workflow's pipeline with the loop and graph patterns described in two sources:

- https://claude.com/blog/getting-started-with-loops
- "Loop & Graph Engineering: Das LETZTE Video was du sehen musst": https://www.youtube.com/watch?v=bKt-GZicIlM

It also asks for a concrete written list of what the pipeline would need to add to reach that level. The result is a document. It changes no code.

## Intended deliverable (once unblocked)

- A note at `docs/ai-notes/YYYY-MM-DD-loop-graph-gap-analysis.md`. It follows the shape of `docs/ai-notes/2026-08-19-coding-agent-to-software-factory.md`, which is the earlier distillation of an outside source:
  - core framing
  - already covered here
  - genuinely new
  - diverges from decisions already taken
- Every gap names the stage it belongs to (intake, enrich, dispatch, implement, review, merge or feedback) and gives a rough size.
- Gaps worth pursuing are captured as `docs/ideas.md` entries, not as issues. Issues get filed only when a human decides to pursue one.
- Non-goal: building anything. This is analysis only.

## Current state (the "today" half of the comparison)

The issue describes the pipeline as "largely one-shot per issue". That is only partly true. These loops already exist:

- **Enrich lane:** a timer-driven loop over `needs-enrichment` issues. Each issue is enriched headlessly in its own nested session and dispatched if clean, or handed to a human with `needs-human` (`scripts/autopilot.sh:3-8`, `docs/AUTOPILOT.md`).
- **Retry on failure:** `scripts/classify-failure.sh` classifies the failure. `scripts/retry-dispatch.sh:3-6` then re-dispatches with `attempt=N+1` after a policy delay.
- **Attempt cap:** `scripts/check-attempt-cap.sh:67` (`MAX_ATTEMPTS` defaults to 2) parks the issue for a human instead of looping again.
- **Review → merge gate:** `.github/workflows/agent-implement.yml:1722` (AI review and AI merge) and `:2339` (AI review and human merge).
- **Plan-coverage grading:** `scripts/check-plan-coverage.sh:3-9` checks the PR's changed files against each plan task's `**Files:**` line.

What the pipeline does not have is a loop *inside* the implement run. Review findings, for example, are not fed back into the same run for another pass. It also has no explicit graph of dependent issues and runs them as independent units. Both are hypotheses to test against the sources, not conclusions.

## Assumptions

- **A1** ⛔ Blocked: the loop and graph half of the comparison has no source.
  - In this headless session WebFetch was denied for both URLs: "Claude requested permissions to use WebFetch, but you haven't granted it yet."
  - The implementing pipeline agent cannot fetch them either: its tool list is `Edit,Write,Read,Glob,Grep,MultiEdit,TodoWrite,Bash` (`.github/workflows/agent-implement.yml:940`).
  - A YouTube video's content is not retrievable as text without a transcript in any case.
  - Rejected: writing the pattern side from general knowledge, or from the loop tooling Claude Code ships (`/loop`, scheduled wakeups, workflows). That would be a comparison against what the agent guesses the sources say, not against the sources the issue names.
  - To unblock, do either of these:
    1. Paste the blog's text and the video's transcript or notes into the issue body, then re-run `/enrich 305`.
    2. Re-run `/enrich 305` interactively with WebFetch allowed, and supply the video notes by hand.
- **A2** [high] The deliverable is an `ai-notes` document plus `ideas.md` entries, not new issues.
  - Rejected: filing an issue per gap.
  - The repo's convention for outside-source distillations is a note in `docs/ai-notes/` (`docs/ai-notes/2026-08-19-coding-agent-to-software-factory.md:1-15`), and #305 is typed `chore`.

## Consequences

- The issue stays `needs-enrichment`. It also gets `needs-human`, so the autopilot lane skips it until a human supplies the sources.

## Plan

None. A plan written without the sources would have to invent the content of its main task.
