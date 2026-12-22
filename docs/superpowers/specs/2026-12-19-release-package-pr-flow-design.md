# `/release-package`: PR flow for protected `main`, optional `package` — design (#662)

## Problem

`/release-package` (`commands/release-package.md`) assumes one release shape:

- `package` is a required recipe (`commands/release-package.md:42`). CI-stack
  repos such as agent-workflow have nothing to package and no `package` recipe,
  so Step 1 stops the command before it does anything.
- The flow ends with `just push-release`, which is `git push origin main v<x>`
  (`justfile:128-132`). That is a direct push to `main`. On a protected `main`
  it is a rule violation, so it is wrong even where it happens to work.
- `release` commits and tags in one step (`justfile:114-125`). On a release
  branch the tag lands on the branch commit. A rebase or squash merge then
  gives that commit a new SHA, so the tag is not on `main`. #300 documents the
  result.

agent-workflow's `main` is protected: `gh api repos/{owner}/{repo}/branches/main
--jq .protected` prints `true`, and the required checks are `gate-selftest` and
`test`. Its releases are therefore cut by hand. PR #829 (`chore/release-v2.11.0`)
records the steps: bump plus git-cliff on a branch, then a PR and its merge, then
an annotated tag on the merged commit and a tag-only push. `release.yml` then
publishes the release and moves the major tag. Cutting v2.3.0 (#657) meant
abandoning the command halfway.

## Dependency: #300's recipe split

#300 (spec `docs/superpowers/specs/2026-12-18-release-tags-on-main-design.md`,
§1) changes agent-workflow's recipes to encode exactly this flow:

| Recipe | Runs on | Does |
|---|---|---|
| `release` | a release branch, never `main` | changelog, commit `chore(release): vX.Y.Z`, **no tag** |
| `tag-release` (new) | `main`, after the release PR merged | lineage check, annotated tag `vX.Y.Z` |
| `push-release` | anywhere | lineage check, pushes **only the tag** |

The command's own rule is to drive the recipes and never re-implement them with
raw `git tag` or `git-cliff` (`commands/release-package.md:9-12`). The PR flow
therefore calls #300's recipes and does not edit `justfile`. #300's plan already
edits `justfile`, and a second plan touching it would conflict.

AC 1 ("on agent-workflow, produces a release PR and, after merge, pushes only
the tag") can only be demonstrated once #300 has merged. Until then the command
detects that `tag-release` is missing and stops with a clear message instead of
running the old recipes on a protected branch.

## Design

### 1. Pick the flow in Step 1

Two signals decide the flow:

- **Protected `main`.** Use `gh api "repos/{owner}/{repo}/branches/main" --jq
  .protected`. This endpoint needs only read access. The
  `/branches/main/protection` endpoint that `/enrich` uses needs admin rights
  and reports `404` (read as "unprotected") to everyone else.
- **The `tag-release` recipe** (from `just --summary`).

| Protected | `tag-release` | Flow |
|---|---|---|
| no | any | **direct flow**: today's steps, unchanged |
| yes | yes | **PR flow** (§3) |
| yes | no | **stop**. The repo's recipes would tag off-`main` and push to a protected `main`. Name the missing recipe and point at `/sync-ai-instructions` and agent-workflow #300 for the split recipe set. Run nothing. |
| unknown (`gh` fails: not GitHub, no auth, offline) | any | ask with `AskUserQuestion` which flow to use. Recommend the direct flow when `tag-release` is absent and the PR flow when it is present. Never guess silently. |

Required recipes become:

- **Direct flow:** `version`, `bump-auto`, `release`, `push-release`.
- **PR flow:** the direct-flow set plus `tag-release`.
- Plus `bump-major` with `--major` and `version-set` with `--version`, as today.

**`package` and `release-scope` become optional.** The customer-parameter
check on `package` only runs when `package` exists.

### 2. Optional `package`

When `package` is absent:

- Step 6 (direct) or the tag phase (PR) skips it and prints one line: "No
  `package` recipe — nothing to package, skipping."
- Step 7 drops the artifact-path check and the artifact line in the summary.
- Step 3's resume prompt offers only "resume with push-release".

A customer argument given to a repo without `package` is still honoured by
`release-scope` (Step 4), if that recipe exists. When neither `package` nor
`release-scope` exists, the argument has no effect. Say so in one line and
continue.

### 3. PR flow

The PR flow runs in two phases. The merge belongs to the human (or the repo's
merge gate), so the command cannot wait for it. It **ends after opening the
PR**, and a second `/release-package` run on `main` picks up the tag phase
through resume detection.

**Phase A: prepare (start on `main`)**

1. Step 2 preflight, unchanged: main checkout, on `main`, clean tree, not
   behind `origin/main`.
2. **Open-release-PR check.** `gh pr list --state open --search
   "head:chore/release-v" --json number,headRefName,url`. If it finds one, a
   release is already in flight. Show the PR and stop. Do not bump a second
   time.
3. Step 3 resume detection (§4). If it finds nothing, continue.
4. Step 4 customer scope, unchanged.
5. Step 5 bump, unchanged. The bump only edits `VERSION`, so it can run on
   `main` while the tree stays uncommitted.
6. `git switch -c "chore/release-v<new>"`. The uncommitted `VERSION` change
   moves to the new branch. This naming matches the hand-run PRs #590, #657
   and #829.
7. `just release`. Under #300 this commits on the branch and creates no tag.
   It also refuses to run on `main`, which is why step 6 comes first.
8. Verify: `HEAD` subject is `chore(release): v<new>`, and **no** tag
   `v<new>` exists locally. If a tag does exist, the repo's `release` still
   tags (pre-#300 recipe). Stop, and quote the recovery table row for it.
9. Ask with `AskUserQuestion` whether to push the branch and open the PR now
   (recommended) or leave the branch local. This is outward-facing, and the
   hard rule "never push without asking" applies.
10. On yes: `git push -u origin "chore/release-v<new>"`, then `gh pr create
    --base main --title "chore(release): v<new>"`. The body carries the
    version (old → new), `git log --oneline <prev tag>..HEAD~1`, and the
    line "After merge: run `/release-package` again on `main` to tag the
    merge commit and push the tag."
11. End with the PR URL and that same instruction. **Do not merge**, and do
    not poll checks.

**Phase B: tag (a later run, on `main`, after the merge)**

Entered from Step 3 resume detection (§4) when the merged release has no tag
yet:

1. `git switch main` was already required by preflight. Preflight's "not
   behind" check guarantees the merge is pulled; when behind, the command
   tells the user to pull, as today.
2. `just tag-release`. #300's lineage check refuses a commit that is not on
   `origin/main` or whose `VERSION` does not match.
3. `just package [<customer>]` when present (§2).
4. Step 7 verify, unchanged except for optional `package`: the tag exists and
   points at `HEAD`, the notes section exists (if `RELEASENOTES.md` exists),
   and the artifact exists (if packaged).
5. Ask with `AskUserQuestion` whether to run `just push-release`. Under #300
   that pushes the tag only. On yes, run it and confirm with `git ls-remote
   --tags origin refs/tags/v<version>`. `release.yml` takes over from the tag
   push.

### 4. Step 3 resume detection gains a PR-flow case

Today's two cases stay. The PR flow adds one:

- **PR flow, `VERSION` has no tag at all** (neither local nor on origin), on a
  clean, up-to-date `main` → a release PR has merged and is waiting for its tag.
  Go to Phase B. In the direct flow this state cannot arise on a clean tree,
  because `release` commits and tags in one recipe. The new case therefore
  applies to the PR flow only.
- **PR flow, tag exists locally but not on origin** → Phase B from step 3
  (`package` if present), then the push question. This is the same as today's
  resume, minus `tag-release`.

### 5. Recovery table additions

| Symptom | Recovery |
| --- | --- |
| PR flow: `just release` created a tag on the release branch | The repo's `release` predates the split (#300). Nothing is pushed yet. Show the user the stray tag and branch and let them decide: deleting a tag is on the hard-rule list. Then sync the recipes. |
| PR flow: `tag-release` lineage check fails | The release PR has not merged, or local `main` is stale. Pull `main` and re-run. Never tag a branch commit. |
| PR flow: an open `chore/release-v*` PR exists | A release is in flight. Merge or close it first. |

### 6. Hard rules

The hard rules are amended, not loosened:

- "Never push without asking" now covers the release-branch push and PR
  creation as well as `push-release`.
- "Never merge the release PR" is added.

## Non-goals

- **No `justfile` change.** The split recipes are #300's deliverable.
- **No auto-merge and no waiting on checks.** Merging stays a human or
  merge-gate decision, so the command stops after the PR.
- **No forge abstraction.** Protection is detected through `gh` only. Other
  forges fall into the "unknown → ask" row.
- **No fix for the off-main `v2.11.1` tag** (only in `origin/hotfix/v2.11.1`).
  That belongs to #300 and is recorded there.
- **No edits to `CLAUDE.md`, `SKILL.md` or `.ai/`.** They are regenerated from
  upstream.

## Testing

`tests/run-release-package-doc-tests.sh`, a Layer-1 doc-contract test in the
`has()` style of `tests/run-autopilot-doc-tests.sh`, picked up by
`tests/run-all.sh` automatically. It asserts that `commands/release-package.md`:

- lists `package` as optional and no longer as required
- names `tag-release` and the protected-branch check (`.protected`)
- names the `chore/release-v` branch, `gh pr create`, and the "run
  `/release-package` again" hand-off
- contains the Phase B resume case ("no tag")
- contains the stop row for protected-without-`tag-release`, pointing at `#300`
- states "Never merge"

It also asserts that `release-package.md`'s required-recipe line no longer
contains `package`. This is a negative check, so a later edit cannot silently
make `package` required again.
