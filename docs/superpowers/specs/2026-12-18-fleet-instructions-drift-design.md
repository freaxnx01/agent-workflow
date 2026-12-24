# Fleet instructions drift — classify before acting (#464)

Status: approved (headless `/enrich`, 2026-12-22), after the operator decisions
recorded on the issue the same day. Replaces the 2026-12-18 draft.

## Intent

The first `/integration --all` sweep found 44 repos whose `.ai/` files differ
from `freaxnx01/ai-instructions@main` and 23 with no `.ai/` at all. A blob-SHA
mismatch at HEAD cannot tell "behind upstream" from "edited locally", so a blind
fleet re-sync would silently discard real local edits. Make the two cases
distinguishable, then act per repo.

## Operator decisions (2026-12-22)

1. **Locally edited repos:** upstream the useful edits into `ai-instructions`,
   then resync those repos.
2. **Repos without `.ai/`:** sync every active repo. Archived or dead repos are
   skipped. No opt-out marker.
3. **Split:** the pipeline ships the classifier in this repo. The sweep, the
   report and the per-repo PRs are an operator follow-up.

## Goals

- A reproducible classifier over an `integration-status.sh --json` dump.
- A runbook the operator follows for the fleet work.
- `/integration` points at both instead of calling the cases indistinguishable.

## Non-goals / anti-goals

- No writes to other repos, no `--fix` mode, no opt-out marker.
- No list of private repo names in this repo, which is public.
- Not a replacement for the provenance stamp (`freaxnx01/agent-skills#10`).

## Classification

Input: the dump, plus a full clone of `ai-instructions`. The clone, not the
dump's `upstream` SHA, defines what is current.

| Bucket | Rule | Action |
|---|---|---|
| `current` | local blob equals the clone's `HEAD:<path>` | `none` |
| `behind` | local blob equals an older blob of the same path | `sync` |
| `absent` | no `.ai/base-instructions.md` in the repo | `sync` |
| `edited` | path exists at HEAD, local blob was never upstream at that path | `review` |
| `not-upstream` | path does not exist at the clone's HEAD (renamed, removed or local-only overlay) | `review` |
| `unreadable` | the dump could not read the repo | `retry` |

The action is per **repo**: the strongest of its rows, `retry` > `review` >
`sync` > `none`. A repo with one edited file must not be synced because its
other file is merely behind.

Probed on 2026-12-22: this repo's `.ai/base-instructions.md` and
`.ai/stacks/ci.md` both match older upstream blobs, so both are `behind`.

**Fail closed.** A shallow clone, or one that lacks an `upstream` blob named in
the dump (stale clone or wrong repo), would turn `behind` into `edited`. Both
abort with exit 64.

**Limit.** The dump compares only the base file and the stack overlay. A sync also
rewrites `CLAUDE.md`, `.github/copilot-instructions.md` and `SKILL.md`; hand
edits there are invisible to the classifier. `sync` therefore means "no edit in
the compared files", and every resync PR's diff still needs a look.

## Approaches

- **A. Separate script reading a dump (chosen).** No API calls, testable against
  a throwaway git repo, sweep cost unchanged.
- **B. A mode inside `integration-status.sh`.** Couples a clone and a history
  walk to an already large collector.
- **C. `--fix` that resyncs the behind bucket.** Writes to dozens of repos from a
  reporting tool.

## Report privacy

The classifier writes TSV to stdout, never into the repo. `--all` can include
private repos, so a report committed here holds counts for everything and names
only for public repos.

## Operator follow-up (not pipeline work)

Sweep, classify, record the report, upstream edits, one resync PR per repo,
re-sweep. The steps live in `docs/INSTRUCTIONS-RESYNC.md`, which the pipeline
writes. `/propose-ai-instructions` currently scans only `justfile` recipes, so
edits to `.ai/*.md` are carried upstream by a hand-made PR until it grows.
