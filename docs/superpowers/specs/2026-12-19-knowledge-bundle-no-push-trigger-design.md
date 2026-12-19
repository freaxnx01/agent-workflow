# Knowledge bundle: drop the `push` trigger (#609)

Status: approved (headless quick-mode enrichment, 2026-12-19)

## Intent

`.github/workflows/knowledge-bundle.yml` (#601) runs on `push` to `main` for
`README.md` / `docs/**`. Every docs merge therefore produces a
`chore/knowledge-bundle` regen PR that squash-auto-merges and moves `main` a
second time. `main` requires branches to be up to date, so every open PR goes
BEHIND after each regen and needs an extra `update-branch` round plus a fresh CI
run before it can merge (seen on #607). The bundle is a Claude Project knowledge
file; a lag of up to a day is fine.

## Goals

- Docs merges to `main` no longer trigger a bundle regen.
- The bundle still regenerates nightly (`schedule`) and on demand
  (`workflow_dispatch`).
- Tests and README describe the new trigger set.

## Non-goals

- No change to `scripts/build-knowledge-bundle.sh` or
  `scripts/publish-knowledge-bundle.sh`.
- No change to the cron time, the concurrency group, the job `if:` guard or
  permissions.
- No change to `main`'s branch protection ("require up to date" stays).
- The historical #601 spec/plan under `docs/superpowers/` is not rewritten.

## Anti-goals

- Re-introducing a different event-driven trigger that again moves `main`
  after every merge (e.g. `workflow_run` on CI completion).

## Approaches

1. **Drop the `push` trigger** (chosen) — the issue's own proposal. Smallest
   change; regen moves `main` at most once a day, at 03:17 UTC, when few PRs
   are in flight.
2. **Keep `push`, but stop auto-merging the regen PR** — `main` would only move
   when a human merges it; adds a manual chore per docs merge and lets the
   bundle drift indefinitely. Rejected.
3. **Relax "require branches up to date" on `main`** — fixes the symptom for
   every PR, but weakens a protection rule for all changes to serve one
   generated file. Rejected (also a repo-settings change, out of scope).

## Design

- Remove the `push:` block (lines 25–31: `branches: [main]` and the `paths:`
  list) from the `on:` map of `.github/workflows/knowledge-bundle.yml`.
- Add a short note to the header comment: no `push` trigger, because every
  regen PR moves `main` and leaves open PRs BEHIND (#609).
- `tests/run-knowledge-bundle-tests.sh` "workflow — structure": replace the two
  push-path assertions (`!docs/generated/**`, `docs/knowledge-bundle.txt`) with
  one assertion that the workflow has no `push:` trigger. Keep the
  `workflow_dispatch:` and `schedule:` assertions.
- `README.md` "Regeneration" bullet: "runs nightly and on demand", and say a
  docs change appears in the bundle by the next nightly run (or dispatch the
  workflow to refresh sooner).

## Left to the builder

- Exact wording of the header comment and the README sentence.
