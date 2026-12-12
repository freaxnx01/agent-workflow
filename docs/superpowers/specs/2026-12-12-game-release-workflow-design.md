# Reusable workflow: release a browser game on every push to main

Issue: #813. Contract (schemas, bump table, membership, protected-main
decision): freaxnx01/ai-instructions
[`docs/superpowers/specs/2026-12-12-browser-game-release-design.md`](https://github.com/freaxnx01/ai-instructions/blob/main/docs/superpowers/specs/2026-12-12-browser-game-release-design.md).
Pilot consumer: freaxnx01/game-rhyflitzer#1918.

## What it does

On every push to a game repo's `main`, for each game folder listed in the
`games` input:

1. Read `<dir>/release.json` (`channel`, `tagPrefix` = `v`, `paths` =
   `[<dir>]`, `notes` = 10).
2. Find the latest tag `^<prefix>[0-9]+\.[0-9]+\.[0-9]+$` (version sort). If it
   already points at `HEAD`, skip to step 6 (a re-run is idempotent).
3. Bump level from `git log <prev>..HEAD -- <paths>` messages: breaking
   (`type!:` or `BREAKING CHANGE:`) > `feat` > `fix`/`perf` > none.
4. Next version by channel (contract table). None -> no release.
5. Release: tag `HEAD` as `<prefix>X.Y.Z`, push the tag, `gh release create`
   with title `<prefix>X.Y.Z`, body = release entries (contract: entries under
   `[Unreleased]` at `HEAD` whose main line is absent from `CHANGELOG.md` at the
   previous tag; `### Added/Changed/Fixed` groups kept; empty -> one line
   "No player-visible changes."), `--latest` only when `prefix == "v"`.
   GitHub caps a Release body at 125,000 characters: a body over 100,000
   is cut at an entry boundary and ends with `… and N more entries: see
   CHANGELOG.md` linking the file at the tag (game-rhyflitzer's first release
   carries ~162 KB of `[Unreleased]`).
6. Build: rewrite the first string literal in `<dir>/version.js` to the latest
   tag's version (no tag -> leave it) and write `<dir>/release-notes.json` from
   the last `notes` GitHub Releases of that prefix (newest first; date =
   `published_at` in Europe/Zurich; entries parsed from the body: main line ->
   `de`, indented `- en:` -> `en`, no `en` line -> both = main line).

Then the whole working tree (minus `.git`, `.github` and the pipeline
checkout) is uploaded with `actions/upload-pages-artifact` and deployed with
`actions/deploy-pages`. **It deploys on every push, release or not** — once a
repo's Pages source is "GitHub Actions", this workflow is its only deploy.

Nothing is committed to `main` (protected-main decision in the contract).

## Interface

`.github/workflows/game-release.yml`, `on: workflow_call`:

| Input | Default | Meaning |
|---|---|---|
| `games` | `.` | Newline-separated game folders, each with a `release.json` |
| `pipeline-repo` | `freaxnx01/agent-workflow` | Scripts checkout |
| `pipeline-ref` | `v2` | Scripts ref |
| `local-scripts` | `false` | Use the caller's own `scripts/` (self-test) |

Jobs: `release` (`contents: write`) builds the artifact; `deploy` (`pages:
write`, `id-token: write`, environment `github-pages`) needs it. Concurrency
`game-release-${{ github.repository }}`, `cancel-in-progress: false`, so two
quick pushes release in order.

Caller stub (consumer repo, `.github/workflows/release.yml`):

```yaml
name: Release
on:
  push:
    branches: [main]
permissions:
  contents: write
  pages: write
  id-token: write
jobs:
  release:
    uses: freaxnx01/agent-workflow/.github/workflows/game-release.yml@v2
    with:
      games: |
        .
```

## Code layout

- `scripts/lib/game-release.sh` — pure, sourced functions (bash + git + jq +
  awk, like the rest of `scripts/lib`): config, latest tag, bump level, next
  version, entry extraction, release body, notes JSON, version.js rewrite.
- `scripts/game-release.sh` — orchestrator: `game-release.sh <dir>` runs steps
  1-6 for one game; `GR_DRY_RUN=1` prints what it would tag/release and still
  builds. `gh` reads go through `GR_RELEASES_JSON` when set (test seam).
- `tests/run-game-release-tests.sh` — Layer-1 tests on a throwaway git repo
  fixture; discovered by `tests/run-all.sh`.
- `docs/GAME-RELEASE.md` — consumer setup: `release.json`, caller stub, Pages
  source switch (`gh api -X PUT repos/<o>/<r>/pages -f build_type=workflow`),
  first-run behaviour.

## Error handling

Fail the job (no deploy) on: missing/invalid `release.json`, unknown
`channel`, `gh release create` failure. A tag push that fails because the tag
exists (concurrent run) fails too; the next push recovers.
