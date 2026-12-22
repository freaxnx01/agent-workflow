# Enrich lock: manual verification runbook (#245) — design

Status: **approved.** The first headless run (2026-12-18) stopped here because
running the scenarios needs a person. The operator chose option A2 on #245
(2026-12-22): the pipeline writes a runbook, the operator executes it.

## Intent

The `enrichment-ongoing` lock in `/enrich` and `/enrich-phased` has never been
exercised against real issues. #245 lists 12 scenarios from
`2026-08-04-enrich-lock-design.md` (5) and
`2026-08-04-enrich-phased-lock-design.md` (7). The runbook turns each into
copy-paste steps with an expected result, so the operator can run the campaign
in one sitting with little quota.

## Goals

- One file, `docs/ai-notes/enrich-lock-verification-runbook.md`, covers all 12
  scenarios: setup, seed commands, action, expected state, cleanup.
- Lock states are seeded with `gh`, so no scenario waits 24 hours and the lost
  race does not depend on hitting a window of a few seconds.
- About two full brainstorm runs in total. Other scenarios reuse those runs, or
  stop as soon as the behaviour is visible.
- Deviations end in a bug report, not a workaround.

## Non-goals

- Running any scenario, creating scratch issues or invoking `/enrich` from the
  pipeline. That stays with the operator.
- Changing `commands/enrich.md` or `commands/enrich-phased.md`.
- Automated tests of the lock. The commands are instructions to a model; a text
  assertion would not show that the behaviour works.

## Approaches

1. Operator runs the campaign straight from the two specs. No pipeline work, but
   every seed command has to be improvised.
2. Layer-1 doc tests. Automatable, but they check wording, not behaviour.
3. **Runbook written by the pipeline, run by the operator (chosen, A2).**

## Design decisions

- **Age comes from the comment text.** Both commands parse the timestamp in the
  lock comment's body (`commands/enrich.md` Step 1.5), so a stale lock is a new
  comment carrying an old timestamp. No comment editing.
- **Lost race through the takeover prompt.** The commands stand down when they
  see a lock comment that was absent at detection and is older than their own.
  With a stale lock seeded, the command pauses at the takeover question, after
  detection and before acquisition. A competitor comment posted during that pause
  is new and older by construction. A plain fresh run would need a comment
  inserted between two back-to-back calls.
- **Early exits release only in Phase `spec`.** The abandoned-resume scenario
  therefore needs `phase=spec` in the state file. Seeding the state file, label
  and comment by hand avoids a brainstorm.
- **Scratch issues are deliberately incomplete.** A complete issue stops at the
  readiness check, before the lock is acquired. The one exception is the
  "already complete" half of P7.
- **Sandbox without a pipeline.** A private throwaway repo, not
  `agent-action-sandbox`, which is wired up and could dispatch a real run.
- **Two clones.** `/enrich-phased` keeps its state file per checkout, so a second
  session needs its own clone.

## Known discrepancies the runbook must state

- #245 says label and comment are "both cleared" at Step 6. The spec and the
  command clear the label only; the comment stays as an audit trail. The runbook
  expects the latter.
- In `commands/enrich-phased.md`, Phase `spec` step 1 releases the lock on a
  resume whose issue was closed, but does not say to delete the state file (step 3
  does). The runbook asks the operator to record whether the file is left behind.
