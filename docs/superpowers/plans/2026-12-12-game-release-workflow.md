# Game release workflow — Implementation Plan

**Goal:** A reusable workflow that, on every push to a browser game's `main`,
tags and releases each changed game by its `release.json` channel and deploys
Pages with `version.js` and `release-notes.json` written into the artifact.

**Architecture:** Logic in `scripts/lib/game-release.sh` (pure functions) and
`scripts/game-release.sh` (one game end to end); the YAML only loops over games
and deploys. Contract: spec `docs/superpowers/specs/2026-12-12-game-release-workflow-design.md`
and the ai-instructions spec it links (schemas, bump table, membership).

**Global constraints:** bash + git + jq + awk only (no Python, no npm);
`set -euo pipefail`; shellcheck clean; nothing is ever committed to the
consumer's `main`; dates in Europe/Zurich.

## Tasks

### Task 1: failing tests

**Files:** `tests/run-game-release-tests.sh`

- [ ] Copy the harness (pass/fail/assert_eq/assert_contains, summary, exit
      code) from `tests/run-ai-stats-tests.sh`. Source `scripts/lib/game-release.sh`.
- [ ] Fixture helper `mk_repo`: `git init` in a `mktemp -d`, commit a
      `release.json`, `version.js`, `CHANGELOG.md`, optionally a second game in
      `sub/` with `{"channel":"beta","tagPrefix":"sub-v","paths":["sub"]}`.
- [ ] Cases (one assertion each, name `gr_<fn>_<state>_<expected>`):
  - `gr_bump_level`: `feat: x` -> minor; `fix: x` -> patch; `perf(a): x` ->
    patch; `feat!: x` -> major; body `BREAKING CHANGE: y` -> major;
    `chore: x\0docs: y` -> none; mixed fix+feat -> minor.
  - `gr_next_version`: beta `0.2.0` minor -> `0.3.0`; beta `0.2.0` major ->
    `0.3.0`; beta `0.2.0` patch -> `0.2.1`; beta none -> empty; beta no tag ->
    `0.1.0`; stable `1.2.3` major -> `2.0.0`; stable `0.9.0` patch ->
    `1.0.0`; stable no tag -> `1.0.0`.
  - `gr_latest_tag`: tags `v0.2.0 v0.10.0 sub-v0.1.0` -> `v` gives `v0.10.0`,
    `sub-v` gives `sub-v0.1.0`.
  - `gr_commit_messages` respects `paths`: a `feat` touching only `sub/` gives
    none for the root game with `paths [".", ":(exclude)sub"]`.
  - `gr_release_body`: previous changelog has entry A; head has A, B (with
    `  - en:` line) under `### Added` and C under `### Fixed` -> body has B
    with its en line and C, both headings, not A. No previous -> all.
    Nothing new -> `No player-visible changes.` 3000 entries of 60 chars ->
    body <= 100,000 chars, ends with `… and N more entries`.
  - `gr_notes_json` from a fixture `GR_RELEASES_JSON` (2 releases, one
    bilingual entry, one legacy entry): `.current`, `.releases[0].version`,
    `.releases[0].entries[0].de/.en`, legacy entry has `de == en`, `notes=1`
    keeps one release.
  - `gr_write_version`: `window.GAME_VERSION = "0.2.0";` and
    `export const VERSION = "1.0.0";` both get `0.3.0`, rest of file intact.
  - `gr_read_config`: missing `channel` and `"channel":"gamma"` fail non-zero.
- [ ] Run `bash tests/run-game-release-tests.sh` -> fails (lib missing).

### Task 2: library

**Files:** `scripts/lib/game-release.sh`

- [ ] Implement the functions above, each small:
  - `gr_read_config DIR` -> prints `channel prefix notes` and the paths
    (one per line after a separator), defaults per spec; exit 1 with a message
    on invalid input.
  - `gr_latest_tag PREFIX` -> `git tag -l` filtered by
    `^<escaped prefix>[0-9]+\.[0-9]+\.[0-9]+$`, `sort -V | tail -1`.
  - `gr_commit_messages PREV PATHS...` -> `git log --format=%B%x00
    [PREV..]HEAD -- PATHS`.
  - `gr_bump_level` (stdin, NUL-separated) -> `major|minor|patch|none`;
    subject regex `^[a-z]+(\([^)]*\))?(!)?: `.
  - `gr_next_version CHANNEL PREV_VERSION LEVEL` per the contract table.
  - `gr_entries FILE [unreleased|all]` -> awk: an entry starts at
    ``^- `[0-9-]+ [0-9:]+` ``, continues over indented lines; `unreleased`
    limits to the `## [Unreleased]` section and prefixes each with its
    `###` group.
  - `gr_release_body HEAD_FILE PREV_FILE_OR_EMPTY [CHANGELOG_URL]` — caps
    at 100,000 chars on an entry boundary (spec step 5).
  - `gr_notes_json PREFIX NOTES` -> reads `GR_RELEASES_JSON` file or
    `gh api repos/$GITHUB_REPOSITORY/releases --paginate`, filters by tag
    regex, sorts by version desc, parses bodies, prints the JSON.
  - `gr_write_version FILE VERSION` -> replace the first `"[0-9][^"]*"`.
- [ ] `bash tests/run-game-release-tests.sh` -> all pass;
      `shellcheck scripts/lib/game-release.sh`.

### Task 3: orchestrator

**Files:** `scripts/game-release.sh`, `tests/run-game-release-tests.sh`

- [ ] Add failing cases: on the fixture with `GR_DRY_RUN=1` and
      `GR_RELEASES_JSON`, `scripts/game-release.sh .` prints
      `would release v0.3.0` after a `feat` commit, `no release` after only
      `docs`, `already released` when the latest tag is at `HEAD`; in all three
      it rewrites `version.js` and writes `release-notes.json`.
- [ ] Implement: steps 1-6 of the spec. Real run: `git tag`, `git push origin
      <tag>`, `gh release create <tag> --title <tag> --notes-file <tmp>
      [--latest=false]`. Log a sentence before and after each step
      (`echo "Releasing ..."`, `echo "Released ..."`).
- [ ] Tests pass; shellcheck clean.

### Task 4: reusable workflow

**Files:** `.github/workflows/game-release.yml`

- [ ] `on: workflow_call` with inputs `games`, `pipeline-repo`,
      `pipeline-ref`, `local-scripts` (spec table). Top-level
      `permissions: {}`; concurrency per spec.
- [ ] Job `release` (`contents: write`, ubuntu-latest, timeout 15): checkout
      with `fetch-depth: 0`; scripts checkout to `.claude-pipeline` (copy the
      sparse-checkout step from `agent-implement.yml`, pinned SHA); for each
      non-empty line of `games` run `scripts/game-release.sh "$dir"` with
      `GH_TOKEN: ${{ github.token }}`; `rm -rf .claude-pipeline`;
      `actions/configure-pages` and `actions/upload-pages-artifact` (path `.`),
      pinned by SHA with a version comment like the other workflows.
- [ ] Job `deploy` (`needs: release`, `pages: write`, `id-token: write`,
      `environment: { name: github-pages, url: ... }`): `actions/deploy-pages`.
- [ ] `actionlint .github/workflows/game-release.yml` (or the repo's lint
      job command from `lint.yml`) passes.

### Task 5: consumer doc

**Files:** `docs/GAME-RELEASE.md`, `README.md`

- [ ] `docs/GAME-RELEASE.md`: what it does, `release.json` table, the caller
      stub from the spec, one-time setup (Pages source -> GitHub Actions via
      `gh api -X PUT repos/<o>/<r>/pages -f build_type=workflow`; do it
      **before** merging the stub so the first run can deploy), multi-game
      example (`games: |` with `.` and `poc/x`), first release behaviour (no
      tag -> `0.1.0` beta / `1.0.0` stable).
- [ ] One line in `README.md` where the other reusable workflows are listed,
      linking the doc.

### Task 6: full suite

**Files:** none (verification only)

- [ ] `bash tests/run-all.sh` passes.
