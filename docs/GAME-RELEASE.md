# Game release: every push to main is a release

[`game-release.yml`](../.github/workflows/game-release.yml) is a reusable
workflow for buildless browser games (`game-*` repos). On every push to `main`
it releases each listed game whose commits warrant it and deploys the repo to
GitHub Pages. The player clicks the version badge in the game and reads what
changed, in DE or EN.

The rules it implements (bump table, release membership, schemas) are the
contract in freaxnx01/ai-instructions:
[`release.md`](https://github.com/freaxnx01/ai-instructions/blob/main/.ai/references/browser-game/release.md),
[`changelog.md`](https://github.com/freaxnx01/ai-instructions/blob/main/.ai/references/browser-game/changelog.md),
[`release-notes-js.md`](https://github.com/freaxnx01/ai-instructions/blob/main/.ai/references/browser-game/release-notes-js.md).

## What a run does

For each folder in the `games` input
([`scripts/game-release.sh`](../scripts/game-release.sh)):

1. Reads `<folder>/release.json`.
2. Finds the game's latest `<tagPrefix>X.Y.Z` tag. If it already points at
   `HEAD` (a re-run), it skips to step 5.
3. Takes the commits since that tag that touch the game's `paths` and picks the
   bump: breaking > `feat` > `fix`/`perf`. Only `chore`/`docs`/`test`/`ci`/
   `refactor` means no release.
4. On a release: tags `HEAD`, pushes **only the tag**, and creates a GitHub
   Release whose body is the `[Unreleased]` entries that are new since the
   previous tag (or "No player-visible changes."). A body over 100,000
   characters is cut at an entry boundary and ends with "… and N more
   entries", linking `CHANGELOG.md` at the tag.
5. Writes the current version into `<folder>/version.js` (first version string
   literal) and generates `<folder>/release-notes.json` from the last `notes`
   GitHub Releases of that prefix.

Then the checkout (without `.git`, `.github` and other dot-paths) is uploaded as
the Pages artifact and deployed. **It deploys on every push, release or not.**

**It never commits to `main`.** `version.js` and `release-notes.json` exist only
in the deployed site; the committed `version.js` is not kept in sync, which is
expected.

| channel | breaking | feat | fix/perf | other only |
|---|---|---|---|---|
| `beta` | minor | minor | patch | no release |
| `stable` | major | minor | patch | no release |

First release: no tag yet gives `0.1.0` (`beta`) or `1.0.0` (`stable`). Flipping
`beta` to `stable` makes the next release `1.0.0`.

## `release.json`

One per game folder, committed, next to `version.js` and `CHANGELOG.md`:

```json
{ "channel": "beta", "tagPrefix": "v", "paths": ["."], "notes": 10 }
```

| Key | Required | Default | Meaning |
|---|---|---|---|
| `channel` | yes | | `"beta"` or `"stable"` |
| `tagPrefix` | no | `"v"` | Tag is `<tagPrefix>X.Y.Z`. A second game in the repo needs its own, e.g. `"zuerich-v"` |
| `paths` | no | `[<folder>]` | git pathspecs relative to the **repo root** whose commits count for this game; `":(exclude)poc"` allowed |
| `notes` | no | `10` | Releases kept in `release-notes.json` |

An invalid or missing `release.json` fails the run, and nothing is deployed.
Only the `v` prefix is marked "latest" on GitHub.

Add `release-notes.json` to the repo's `.gitignore`: it is build output.

## Setup in a game repo

Do these in this order: switch Pages first, so the first run of the stub can
deploy.

1. Switch the Pages source to **GitHub Actions** (otherwise the branch deploy
   keeps serving the repo as-is):

   ```bash
   gh api -X PUT repos/<owner>/<repo>/pages -f build_type=workflow
   # or: Settings → Pages → Source → "GitHub Actions"
   ```

2. Commit a `release.json` in each game folder and the caller stub as
   `.github/workflows/release.yml`:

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

Until a repo does both, nothing changes for it.

### Several games in one repo

List every game folder; give each its own `tagPrefix` and `paths`, so a commit
counts only for the game it touches:

```yaml
      games: |
        .
        poc/zuerich
```

```json
{ "channel": "beta", "tagPrefix": "v", "paths": [".", ":(exclude)poc/zuerich"] }
```

```json
{ "channel": "beta", "tagPrefix": "zuerich-v", "paths": ["poc/zuerich"] }
```

## Behaviour worth knowing

- Two quick pushes release in order: runs are serialized per repo and never
  cancelled.
- A failed deploy leaves the tag and the Release in place; the next push
  deploys again and does not release twice.
- A tag push that fails because the tag already exists fails the run; the next
  push recovers.
- Rewording a changelog entry's main line after it shipped makes it appear in
  the next release again (its identity changed).

## Testing

`tests/run-game-release-tests.sh` (Layer 1, part of `bash tests/run-all.sh`)
drives the library and the script on throwaway git repos. To see what a real
repo would get without pushing anything:

```bash
GR_DRY_RUN=1 GITHUB_REPOSITORY=<owner>/<repo> \
  bash <agent-workflow>/scripts/game-release.sh .
```

This still writes `version.js` and `release-notes.json` into the working tree;
reset them afterwards.
