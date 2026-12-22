# plan_section ends at enrich-owned headings only — design (#839)

## Problem

`/gh:implement`'s workflow-file guard (#664) scans only the issue body's
`## Implementation Plan` section:
`plan_section < issue-body.md | plan_workflow_paths` (`commands/gh/implement.md:95`).
`plan_section` (`scripts/lib/plan-workflows.sh:80-85`) ends that section at
**any** level-2 heading outside a fence. A writing-plans plan puts
`## Global Constraints` and `## Review Focus` right after its header, before
every `### Task N`. So the section ends before the first task, the guard finds
no `- Create:` / `- Modify:` lines, and the dispatch goes through. That is the
#646 outcome the guard exists to prevent: a rejected push and an incomplete PR.

Measured on #739's body on 2026-12-19 (996 lines; level-2 headings at lines
1, 12, 21, 30, 34, 80, 93 `Implementation Plan`, 105 `Global Constraints`,
116 `Review Focus`, 993 `Spec`):

- `plan_section | wc -l` → 12
- `plan_section | plan_workflow_paths` → empty
- `plan_workflow_paths` on the whole body → `.github/workflows/agent-review.test.yml`,
  `.github/workflows/agent-review.yml`, `.github/workflows/review.yml`

## Design

The section still **starts** where it does today: at a level-2 heading outside a
fence whose text is a case-insensitive `## implementation plan` prefix. That
contract is shared with `classify-turns.sh:117`, `build-agent-prompt.sh:163`
and `ai-funnel.sh:145-149` (`plan-workflows.sh:72-79`) and is unchanged.

The section **ends** only at a level-2 heading outside a fence that is one of
the headings `/enrich` itself writes around the plan, matched exactly and
case-sensitively, with trailing spaces/tabs and a trailing `\r` tolerated:

- `## Acceptance Criteria`
- `## Assumptions`
- `## Consequences`
- `## Spec`
- `## Spec & Implementation Plan`

This is `enrich_body_strip_markdown`'s owned set (`scripts/lib/enrich-body.sh:45-54`)
minus `Implementation Plan`, which opens the section rather than closing it.
Every other level-2 heading — `## Global Constraints`, `## Review Focus`,
`## File Structure`, anything a plan carries — stays inside the section.

A later heading that matches the start prefix again (re-)opens the section, as
today.

Failure direction: an unknown heading now over-reads (the scan continues),
which can at worst stop a dispatch that a human then clears. It never under-reads.

## Acceptance criteria

- A body with `## Global Constraints` and `## Review Focus` between
  `## Implementation Plan` and its tasks yields the workflow path from a task's
  file list.
- A workflow path after `## Spec` is still excluded (the existing test
  `tests/run-plan-workflows-tests.sh:149-156` passes unchanged).
- Each of the five end headings ends the section.
- The case-insensitive start-prefix tests (`tests/run-plan-workflows-tests.sh:158-167`)
  pass unchanged.
- A test fails if the end set in `plan-workflows.sh` drifts from
  `enrich_body_strip_markdown`'s owned set.
- `tests/run-plan-workflows-tests.sh`, `shellcheck` and the full suite pass.

## Assumptions

- **A1** [high] End the section at the enrich-owned set, not at end of body.
  Rejected: scanning to end of body. The existing test at
  `tests/run-plan-workflows-tests.sh:149-156` asserts a path after `## Spec` is
  excluded, and tests are not edited to go green.
- **A2** [high] Exact, case-sensitive match for the end headings.
  Rejected: case-insensitive prefix. A plan's own `## Spec coverage` heading
  would end the section early, which is this bug again. Exact matching is what
  `enrich_body_strip_markdown` does (`scripts/lib/enrich-body.sh:32-33`), and
  an unmatched variant only over-reads.
- **A3** [med] The list is duplicated in awk with a parity test against
  `enrich-body.sh`, rather than shared. `plan-workflows.sh` is awk and
  `enrich-body.sh` is Python, so there is no natural shared constant
  (`plan-workflows.sh:81-84`, `enrich-body.sh:42-54`). The parity test makes drift fail CI.
- **A4** [high] `## Dispatch warning: workflow files` is not in the end set.
  `/enrich` writes it **before** the plan (`commands/enrich.md`, Step 6 item 4), so it never follows one.

## Consequences

- A hand-written body with a non-enrich `##` section after its plan (e.g.
  `## Notes` containing `- Create: .github/workflows/x.yml`) is now scanned
  through that section. Such a path stops the dispatch. A human can clear it,
  and this failure is the safe direction.
- `scripts/check-plan-coverage.sh:101` also cuts at `^## `, but only after the
  first task is seen, so `## Global Constraints` before the tasks does not
  affect it. No follow-up needed for this bug.
- `/enrich` Step 5.5 scans the plan file directly and is unaffected.
