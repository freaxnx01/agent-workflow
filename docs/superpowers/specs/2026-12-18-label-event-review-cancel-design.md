# Label events and the cancelled review job (#365) — design

Date: 2026-12-18 · Issue: #365 · Mode: `/enrich --quick --headless`

## Intent

#365 reports that on #359's dispatch the implement job succeeded but the
"AI review, human merge" job ended `cancelled` after ten minutes, so the draft PR
was never promoted. The issue suspects that the extra `issues: labeled` runs
(one per separate `gh issue edit` call in `/gh:implement`) entered the
`claude-implement-<repo>-<issue>` concurrency group and evicted the live run.
It flags the exact trigger as unconfirmed.

The goal is that one dispatch yields one working run whose review job completes.
The AC below are kept unchanged.

## What the evidence shows

The cancellation was a **job timeout**, not a concurrency eviction.

- Check run `105114820046` (the review job of run `35194022174`) carries the
  annotation `The job has exceeded the maximum execution time of 10m0s`.
  Started 07:27:34, completed 07:37:48, which is 10m14s. That also explains the
  timing the issue could not reconcile.
- At the incident commit `9801449`, the `ai_review_human_merge` job had
  `timeout-minutes: 10` (`git show 9801449:.github/workflows/agent-implement.yml`).
- The sibling runs did not interfere. `35194020552` (07:20:13→07:20:14) and
  `35194025005` (07:20:16→07:20:25) for #359 both finished `skipped` within
  seconds, long before 07:37. `35194384276` (07:24:36) belongs to a different
  issue (#362).
- The trigger filter the issue prefers already exists, and did then too.
  `.github/workflows/agent.yml:38` reads
  `if: github.event.label.name == 'ai-implement'`, and `agent.yml` has no
  workflow-level `concurrency:`. A caller job skipped by its `if:` never expands
  the reusable workflow, so it never enters the callee's concurrency group
  (`agent-implement.yml:462-464`). The live run kept running after both #359
  siblings had finished, which shows this directly.
- The timeout has since been fixed. #474/#476 (commit `7bc4ec5`, 2026-10-04)
  raised both review jobs to `timeout-minutes: 45`
  (`agent-implement.yml:2355` and its AI-merge twin). This is guarded by
  `tests/run-script-tests.sh:1942`.

So AC 1–4 already hold on `main`. What is missing is a guard that keeps them
holding. The property the issue cares about rests on two lines nobody tests:

- the trigger filter on this repo's own `agent.yml`,
- the absence of a workflow-level `concurrency:` there, which would be evaluated
  *before* the job `if:` and so *would* let a skipped run evict a live one.

The onboard-generated stub's filter is already asserted
(`tests/run-onboard-stub-tests.sh:263`). The stubs documented in
`docs/CONSUMER-SETUP.md` are not.

## Goals

- Lock in the AC with Layer-1 regression guards, so a future edit to a caller
  stub cannot reintroduce the race the issue feared.
- Record the corrected diagnosis on the issue.

## Non-goals

- `action_required` checks on agent PRs (#364).
- Changing `/gh:implement`'s separate-calls labelling (#301). AC 4 forbids it,
  and it is not the cause.

## Anti-goals

- Changing working workflow code (concurrency group, label order) to fix a
  mechanism the evidence refutes.

## Approaches

1. **Regression guards only (chosen).** Assert the filter and the
   no-workflow-concurrency invariant on every `issues: labeled` caller of
   `agent-implement.yml` that this repo ships or documents. No workflow edits.
   It is cheap and protects exactly the property the AC describe.
2. **Narrow the concurrency group** (issue option 1). This changes a working
   group that also serves the deliberate supersede-on-retry behaviour
   (`agent-implement.yml:1346-1349`) to defend against an eviction that does not
   happen. Rejected.
3. **Reorder labels in `/gh:implement`** (issue option 3). This is fragile
   ordering by convention and addresses nothing real. Rejected.
4. **Close the issue as already fixed, no code.** It is defensible, but it
   leaves the invariant unguarded. That gap is exactly how the issue's fear
   could become true later. Rejected in favour of 1.

## Design

Add a `#365` section to `tests/run-caller-permissions-tests.sh`. That file
already enumerates every caller stub of `agent-implement.yml`: the
CONSUMER-SETUP fences via `yaml_fences`, the onboard stub via `onboard_stub`,
and this repo's `agent.yml`. Reusing those helpers means a newly documented
stub is picked up without editing the test. For each caller:

- it contains `if: github.event.label.name == 'ai-implement'`,
- it has no line matching `^concurrency:` (workflow level).

Update the file's header comment to say it also guards the #365 trigger
invariant. Keep the vacuous-pass check: if no fence matched, fail.

## Left to the builder

- Exact assertion helper names (match the file's `pass`/`fail` style).
