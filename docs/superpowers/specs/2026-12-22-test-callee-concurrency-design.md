# Test runs of different PRs must not cancel each other (#1028)

**Status:** approved (quick mode, headless `/enrich`)

## Problem

`agent-implement-test` runs of one PR are cancelled by another PR's runs.

The issue suspects the test workflow's own concurrency group. That group is
already per ref (`.github/workflows/agent-implement.test.yml:33-35`). The
collision is in the **called** workflow: `agent-implement.yml:462-464` uses
`claude-implement-<repo>-<issue-number>` with `cancel-in-progress: true`, and
the test callers pass fixed stub numbers (9001, 9002, …). Every PR's test run
therefore shares the same groups.

Evidence: run 51091615552 (`fix/835-bwrap-fallback`) was cancelled right after a
`fix/974-stop-on-auth-failure` run started. Its annotations read
`Canceling since a higher priority waiting request for claude-implement-freaxnx01/agent-workflow-9017 exists`.

Three more callees key their group on a fixed stub number:

- `agent-review.yml:146-148`
- `chain-dispatch.yml`
- `backlog-milestone.yml:71-73` (job level)

They use `cancel-in-progress: false`, so two runs queue, but a third evicts the
pending one. `agent-review.test.yml:12-15` documents this as a known collision.

## Goals

- Test runs of different refs never share a callee concurrency group.
- A new push to a PR still cancels that PR's older test run.
- The groups of real (non-stub) runs stay exactly as they are.

## Non-goals

- Changing any `cancel-in-progress` value or stub number.
- The uniqueness check for stub numbers within one test workflow (#531).
- `issue-intake.yml`, which has no concurrency block.

## Approaches

1. **Append the ref to the callee's group in stub runs only (chosen).** The
   condition uses inputs that already exist. A real run gets an empty suffix.
2. A new `concurrency-suffix` input. Rejected: it adds public interface to four
   reusable workflows for a test-only need.
3. Append the ref always. Rejected: two real runs for one issue, started from
   different refs, would no longer exclude each other.
4. Per-PR stub numbers in the callers. Rejected: Actions expressions have no
   arithmetic, and `stub-pr-json` in `agent-review.test.yml` repeats the numbers.

## Design

Each group gets this suffix, with the condition from the table:

`${{ <condition> && format('-{0}', github.ref) || '' }}`

| Callee | Condition |
|---|---|
| `agent-implement.yml` | `inputs.dry-run && inputs.stub-claude` |
| `agent-review.yml` | `inputs.stub-review-verdict != ''` |
| `chain-dispatch.yml` | `inputs.stub-mode` |
| `backlog-milestone.yml` | `inputs.stub-mode` |

`github.ref` in a called workflow is the caller's ref: `refs/pull/<n>/merge` for a
pull request. Runs of the same PR therefore still share a group, and the test
workflows' own per-ref groups already cancel the older run.

`agent-implement.yml` needs both flags because `stub-claude` alone can still write
to a real issue. Such a run must keep the per-issue group.

## Verification

- Layer 1: a new runner pins the four group strings and checks that every caller
  in the four test workflows sets the inputs that switch the suffix on.
- Live, after merge: two overlapping runs on different branches both finish.
  Layer 1 cannot prove this.

## Left to the builder

Nothing material.
