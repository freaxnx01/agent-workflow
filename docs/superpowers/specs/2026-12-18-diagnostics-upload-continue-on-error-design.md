# Diagnostics artifact uploads must not fail the implement job (#404)

Short design (small change). Written under `/enrich --quick --headless`, so every
decision below is the agent's call — see the issue's `## Assumptions`.

## Intent

When the account's Actions artifact storage quota is full, the two diagnostics
uploads in `.github/workflows/agent-implement.yml` fail, which marks job
`implement` failed and **skips** both review jobs (`ai_review_human_merge`,
`ai_review_ai_merge`). The implementation itself succeeded (observed:
`anim-bossinfo-ch/BI-ArchiveUploader` run 35859319356, PR#564 left in draft,
unreviewed). The raw-output artifacts are diagnostics only; losing one must not
cost the run its review.

## Goals

- A failed diagnostics upload leaves the `implement` job's conclusion unchanged,
  so the review jobs still run.
- The upload is still attempted, and a failure stays visible in the run.

## Non-goals

- Reducing artifact usage, changing retention, or detecting the quota up front.
- Touching any other step's failure semantics.

## Current state

The issue's line numbers have drifted. Today:

- `agent-implement.yml:985` — `Upload raw Claude output (diagnostics)`
  (`actions/upload-artifact@ea165f8…`, `if-no-files-found: ignore`,
  `retention-days: 7`, no `continue-on-error`).
- `agent-implement.yml:1095` — `Upload raw OpenCode output (diagnostics)`, same
  shape.

These are the only two `upload-artifact` uses under `.github/workflows/`.
`continue-on-error: true` is already this file's idiom for diagnostic-only steps
(e.g. the `#364` diagnostic step near line 1630).

## Approaches

1. **`continue-on-error: true` on both steps (chosen).** One line each. The step
   still runs and its failure is shown on the step (annotated, ✗ on the step) while
   the job concludes `success`. Matches the issue's proposal and the file's idiom.
2. **Wrap the upload in a script that swallows the error and prints `::warning::`.**
   Rejected: `upload-artifact` is an action, not a shell command; wrapping it means
   re-implementing the upload or adding a follow-up step keyed on `outcome`, which
   is more code for the same result.
3. **Pre-check the quota and skip the upload.** Rejected: there is no cheap API for
   the remaining artifact quota, and a check that can itself fail reintroduces the
   problem.

## Design

- Add `continue-on-error: true` to both diagnostics upload steps, placed with the
  step's other keys (after `if:`, before `uses:`), plus a one-line comment citing
  #404.
- Add a layer-1 structural test, `tests/run-diagnostics-upload-tests.sh`, in the
  style of `tests/run-billing-label-workflow-tests.sh`: parse the workflow with
  PyYAML and assert that **every** step in `agent-implement.yml` whose `uses:` is
  `actions/upload-artifact@…` has `continue-on-error: true`, and that at least two
  such steps exist (guards against the test passing vacuously). Drive the check
  against a mutated copy with the key removed and assert the failure appears.
  `tests/run-all.sh` discovers `run-*-tests.sh` by `find`, so no registration is
  needed.

## Left to the builder

- Exact comment wording.
- Test helper structure, as long as it follows the repo's bash prelude
  (`set -euo pipefail`, `IFS=$'\n\t'`) and passes `shellcheck -x`.
