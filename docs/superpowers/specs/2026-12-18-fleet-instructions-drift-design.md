# Fleet instructions drift — classify before acting (#464)

Status: **draft, escalated to a human** (headless `/enrich`, 2026-12-18). The
classification method below is settled; the policy questions at the end are not,
and no implementation plan exists until they are.

## Intent

The first `/integration --all` sweep found 44 repos whose `.ai/` files differ
from `freaxnx01/ai-instructions@main` and 23 with no `.ai/` at all. A blob-SHA
mismatch cannot tell "behind upstream" from "deliberately edited locally"
(`scripts/lib/integration-status.sh:850-852`), so a blind fleet re-sync would
silently discard real local edits. The goal is to make the two cases
distinguishable, record the buckets, and only then act per repo.

## Goals

- A reproducible classifier that buckets every drifted file into **behind**
  (safe to re-sync) or **locally edited** (needs review).
- A recorded decision for the 23 `instructions-absent` repos.
- A way for `/integration` to stop reporting repos that are deliberately opted
  out, so the finding stops being noise.

## Non-goals / anti-goals

- No blind bulk re-sync. Overwriting a local edit without review is the failure
  this issue exists to prevent.
- No direct pushes to other repos' `main` — any fleet change goes through one PR
  per repo, like the `--rename-flow` migration.
- Not a replacement for the provenance stamp
  (`freaxnx01/agent-skills#10`); that fixes the problem going forward, this
  classifies the repos that predate it.

## Classification method (settled)

Provenance can be recovered from upstream history without a stamp:

1. Clone `freaxnx01/ai-instructions` once.
2. For each tracked path (`.ai/base-instructions.md`, `.ai/stacks/<stack>.md`),
   build the set of every blob SHA that path has ever had:
   `git log --format=%H -- <path>` then `git rev-parse <commit>:<path>`.
3. For each drifted repo/file, take the local blob SHA (already fetched by
   `integration-status.sh`, see `:719-736`):
   - in the historical set → **behind** (it is byte-identical to some past
     upstream version);
   - not in the set → **locally edited** (or edited after a sync).
4. Emit one row per repo/file: repo, path, bucket, and for **behind** the
   upstream commit it matches (its sync date, roughly).

Caveat: a file whose upstream path was renamed matches nothing and lands in
**locally edited** — a false positive toward review, which is the safe side.

## Approaches considered for the deliverable

- **A. Classifier script in this repo + report** (recommended): a
  `scripts/classify-instructions-drift.sh` reading `integration-status.sh`
  output, fixture-tested with mocked `gh`/`git`; results committed as a report
  under `docs/ai-notes/`. Cheap, reproducible, no writes to other repos.
- **B. A `--classify` mode inside `integration-status.sh`**: one tool, but grows
  an already large script and couples the slow history walk to every sweep.
- **C. `--fix` mode that re-syncs the behind bucket automatically**: fastest to
  the end state, but writes to ~40 repos from a reporting tool; deferred until
  the buckets have been looked at.

## Opt-out marker

`/integration` currently has no way to mark a repo as deliberately without
instructions (no such option in `integration-status.sh`). Proposed: a repo-root
marker (e.g. `.ai/OPT-OUT` or an entry in `WORKFLOW-ROLE.md`) that turns
`instructions-absent` into an `ok`/`skipped` line. Shape is open — see below.

## Open — needs a human

1. **Fleet goal (issue Q2).** For the locally-edited bucket: upstream the edits
   into `ai-instructions`, keep them as permanent local overrides, or overwrite?
   This decides whether any follow-up PRs go to the fleet or to
   `ai-instructions`.
2. **The 23 absent repos (issue Q3).** Sync them, or opt them out? Which ones?
   Nothing in this repo says whether game repos want instructions.
3. **Scope of the pipeline run.** AC 1–4 are mostly operational across ~82 other
   repos; the `ai-implement` pipeline works inside this repo only. Proposed split:
   the pipeline ships the classifier + opt-out support here; the sweep, the
   bucket report and the per-repo PRs are an operator follow-up.
4. **Opt-out marker shape**, if opt-out is chosen — it becomes a convention every
   consumer repo can use, so it is an interface decision.
