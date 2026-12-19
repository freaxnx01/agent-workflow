# Layer-2 completion gate — a cancelled scenario must not read green (#530)

## Intent

In `.github/workflows/agent-implement.test.yml` every `verify-*` job `needs:`
its `call-*` job. When the call job is cancelled (or fails), the verify job is
**skipped**, and a skipped check reads as passing. On PR #527 (#518) the new
`call-opencode-model-not-found` scenario was cancelled within a second, its
assert was skipped, and the PR looked fully tested although the path never ran
(run 38515877857). The fix: the run must surface a red check whenever any
scenario did not run to completion.

## Goals

- A red check on the PR whenever any `call-*` or `verify-*` job in the test
  workflow ends as `cancelled`, `failure` or `skipped`.
- The failing check names every job that did not succeed, with its result.
- Adding a new scenario cannot silently escape the gate: a Layer-1 test fails
  if any job in the workflow is missing from the gate's `needs:`.

## Non-goals

- Fixing the duplicate stub issue numbers that caused the cancellation
  (separate issue).
- Making the test workflow a required status check (branch-protection change;
  out of scope — see Consequences).
- Changing any existing `verify-*` assertion.

## Approaches

1. **One final gate job (chosen).** `all-scenarios-completed`, `if: always()`,
   `needs:` every other job, passes `toJSON(needs)` to a script that fails on
   any result other than `success`. One addition, one check to look at, and a
   Layer-1 test keeps its `needs:` list complete.
2. **`if: always()` on each of the 24 `verify-*` jobs plus a first step
   asserting `needs.<call>.result == 'success'`.** Turns the individual check
   red, which is nicer to read, but edits ~24 jobs, and every new scenario has
   to remember the same boilerplate — the same drift this issue is about.
3. **Both.** Most explicit, but doubles the surface for no extra protection.

## Design

- `scripts/check-needs-results.sh` — reads `NEEDS_JSON` (the
  `toJSON(needs)` object). Exit 0 when every entry's `result` is `success`;
  exit 1 printing one `::error::<job> result=<result>` line per offender;
  exit 2 when `NEEDS_JSON` is unset, not JSON, or an empty object (a gate that
  checks nothing must not pass). `jq` only.
- New job `all-scenarios-completed` at the end of the test workflow:
  `if: always()` (not `!cancelled()` — a run whose conclusion is already
  `cancelled` would skip the gate and recreate the bug), `needs:` all 40
  existing jobs, `permissions: contents: read`, `timeout-minutes: 5`, sparse
  checkout of `scripts/check-needs-results.sh` with the SHA already pinned in
  the file (`actions/checkout@11bd719…  # v4.2.2`), then runs the script with
  `NEEDS_JSON: ${{ toJSON(needs) }}`.
- `tests/run-test-workflow-gate-tests.sh` (auto-discovered by `run-all.sh`):
  fixture tests for the script (all success, one cancelled, one skipped, one
  failure, empty object, invalid JSON, unset) and a structural assertion that
  the gate's `needs:` equals the set of every other job id in the workflow and
  that its `if:` is `always()`.
- Fixtures under `tests/fixtures/needs-*.json`.

## Left to the builder

Exact wording of the error lines; fixture contents beyond the cases above.
