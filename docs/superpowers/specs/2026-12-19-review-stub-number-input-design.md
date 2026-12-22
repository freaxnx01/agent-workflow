# Review re-run stub: forward the dispatched PR number as a number (#851)

## Intent

`review.yml` is how an operator of this repo asks for a fresh AI review of a
pipeline PR (`gh workflow run review.yml -f pr-number=N`, #739/#844). Its only
run so far (run 50081463679, 2026-12-17, `-f pr-number=850`) failed at startup
with zero jobs. A PR that was fixed by hand after `ai:review-blocked` therefore
cannot get a new review. Fix the stub, fix every other shipped copy of it, and
add a Layer-1 check so a stub that cannot start is caught before anyone
dispatches it.

## Root cause (measured)

The run's annotation (only visible via the web UI's `annotations_partial`):

```text
evaluate reusable workflow inputs: .github/workflows/review.yml (Line: 29, Col: 18): Unexpected value '850'
```

Line 29 is `pr-number: ${{ inputs.pr-number }}`. The dispatch input is declared
`type: number` (`review.yml:9-12`), but a dispatch through the API / `gh workflow
run -f` delivers the value as the **string** `'850'`. `agent-review.yml`'s
`workflow_call` input `pr-number` is `type: number` (`agent-review.yml:24-27`),
and GitHub refuses a string there while it evaluates the reusable workflow's
inputs — before any job exists. `actionlint` cannot see this: statically the
types match.

Nothing in the test suite exercises that path: `agent-review.test.yml:42`,
`:55`, … call the reusable workflow with literal numbers (`9101`, …), never
through a dispatch `inputs` value.

## Goals

- `review.yml` starts for a CLI/API dispatch.
- The same defect is fixed wherever this repo ships or documents the stub:
  `scripts/onboard-consumer.sh:514` (`build_review_yml`) and the documented
  stub fence in `docs/CONSUMER-SETUP.md:489`.
- A Layer-1 static check fails when a `workflow_dispatch` input of
  `type: number` is forwarded raw (`${{ inputs.X }}` / `${{
  github.event.inputs.X }}`) into a reusable workflow call's `with:` — run over
  every shipped copy of the review stub, with a guard against a vacuous pass.
- `docs/CONSUMER-SETUP.md` tells operators of *this* repo that the stub here is
  `review.yml` (`agent-review.yml` is `workflow_call` only, so dispatching it
  returns 422).

## Non-goals

- Changing `agent-review.yml`'s `pr-number` input type. It is the public
  interface consumer stubs call; changing it is a breaking change.
- Repairing review stubs already generated into consumer repos (a cross-repo
  rollout is its own issue).
- An `act` layer: `act` feeds the inputs it is given and does not apply
  GitHub's dispatch-string-versus-`type: number` check, so it would pass the
  broken stub.

## Approaches

1. **Wrap the forwarded value in `fromJSON(...)` in the caller** (chosen):
   `pr-number: ${{ fromJSON(inputs.pr-number) }}`. `fromJSON` turns `'850'`
   into the number 850 and leaves a UI dispatch's number unchanged. One-token
   change per copy, no interface change.
2. Change the dispatch input to `type: string` — still a string at the call
   site, so the same error; rejected.
3. Change `agent-review.yml`'s input to `type: string` — breaks every consumer
   stub that passes a number (e.g. `agent-review.test.yml:42`); rejected as a
   public-interface change.

## Design

- `review.yml:29`, `onboard-consumer.sh:514`, `CONSUMER-SETUP.md` fence:
  `pr-number: ${{ fromJSON(inputs.pr-number) }}`, with a one-line comment
  saying why.
- New `scripts/check-dispatch-number-inputs.sh <caller.yml|->`: reads the
  caller's `on.workflow_dispatch.inputs` entries with `type: number`, then every
  `with:` value under a job with `uses:`. A value that references a number
  input via `inputs.<name>` or `github.event.inputs.<name>` without a
  `fromJSON(` wrapper is a finding, one line each:
  `<key>: forwards number input '<name>' as a string — wrap it in fromJSON()`.
  Exit 0 clean, 1 findings, 2 bad arguments/unreadable file. Awk-based like
  `scripts/check-caller-permissions.sh`.
- New `tests/run-dispatch-number-inputs-tests.sh` (picked up by
  `tests/run-all.sh`): semantics cases on inline callers, then the invariant
  over `review.yml`, the generated `build_review_yml` output (same `sed`
  extraction as `tests/run-caller-permissions-tests.sh:104-115`) and every
  `CONSUMER-SETUP.md` fence that `uses:` `agent-review.yml@`, with a
  "found at least one" guard.
- `CONSUMER-SETUP.md`: after the trigger command, a bullet for operators of
  agent-workflow itself: the stub here is `review.yml`.

## Left to the builder

Exact awk structure, test case wording, comment text.

## Verification after merge

Dispatch `gh workflow run review.yml -f pr-number=<a non-pipeline PR>`: the run
must create jobs and end on the refusal annotation (no agent call), not at
startup_failure.
