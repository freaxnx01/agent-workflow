# `/enrich` headless blockers — design (#455)

**Issue:** [#455](https://github.com/freaxnx01/agent-workflow/issues/455). It lists
blockers hit running `/enrich --headless` in practice (game-rhyflitzer, 2026-10-02/03).
**Scope:** `commands/enrich.md`, GitHub section and Headless mode section only, plus
Layer-1 doc tests. The Forgejo and Azure DevOps sections are not touched.

## Status of the issue's items on `main` (2026-12-18)

| Item | Status |
|---|---|
| `needs-human` missing in a consumer repo | **Done** (#458): created before the escalation edit, pinned by `tests/run-enrich-headless-doc-tests.sh` |
| Never hang | **Done** (#458): `### Never wait` in Headless mode |
| Removing `❓ to-be-defined` prints errors | **Done**: its own line with `2>/dev/null \|\| true` (`commands/enrich.md:747`) |
| Multi-label atomicity | **Done**: Step 6 removes each optional label on its own line, and headless creates `needs-human` before the one edit that applies it |
| Spec links dangle until the docs PR merges | **Done**: Step 5 already requires the merge before Step 6, or a stop with the lock released |
| Step 5: direct push to an unprotected `main` is refused | **Open**, see D1 |
| `gh issue view --comments` (text mode) is flaky | **Open**, see D2 (`commands/enrich.md:224`, `:310`) |
| No retry on label calls | **Open**, see D3 |
| Scratch files are shared between parallel runs | **Open**, see D4 |
| Headless resume of a cut-off run | **Open**, see D5 |
| Sandbox rules reject some snippet shapes | **Open**, see D6 |

## D1 — Step 5 always goes through a PR

Remove the "Unprotected → push at main directly" branch. Every run pushes the spec and
plan on a branch named `docs/enrich-<n>`, opens a PR against `main`, and merges it:

- **Protected `main`:** wait for the required checks, then merge.
- **Unprotected `main`:** merge right away. The run checks first that the PR touches
  only the spec and plan files it wrote.

This also settles how Step 5 fits the base rule (ai-instructions#51). The vendored
`CLAUDE.md` now says: *"All changes go through a PR, including docs-only ones. There is
no trivial-edit exception."* So the direct-push branch contradicted the rule. It is
also the push the auto-mode permission classifier refuses as "Merge Without Review".
The branch name matches what the last runs on this repo already used (PRs #907-#911,
`docs/enrich-<n>`). D5 depends on that name.

## D2 — Read comments as JSON

Steps 1 and 2.5 replace `gh issue view $ISSUE --comments` with:

```bash
gh issue view $ISSUE --json comments --jq '.comments[] | .createdAt + " " + .body'
```

Text mode intermittently returns empty output with exit 0. That reads as "no lock
comment", which wrongly treats a held lock as stale. Step 1 still needs the title,
body, state and labels, so it reads those with `--json` as well.

## D3 — Retry label edits, and read them back

Wrap every `gh issue edit … --add-label/--remove-label` in `with_backoff` from
`scripts/lib/gh-retry.sh`. That helper is already installed to `~/.claude/scripts/lib`,
and its transient pattern (`timeout`) matches `dial tcp … i/o timeout`. The wrap
covers:

- the Step 2.5 lock add;
- the *Releasing early* lock release;
- the Step 6 size-label write;
- the Step 6 label clear;
- the headless escalation edit.

**Comments are not wrapped.** A retried `gh issue comment` can post a second lock
comment, and Step 2.5's race check would then read it as a competitor. After the
lock add and the Step 6 release, read the labels back with
`gh issue view --json labels --jq …` (no `| grep -q`, see
`tests/run-no-grep-q-pipe-tests.sh`).

## D4 — Per-issue scratchpad subfolder

The snippets' own files are not the shared ones. Step 5.5, Step 5.6 and Step 6 write
`workflow-warning.md`, `plan-size.txt`, `orig-body.md`, `kept-body.md` and `err.txt`
into the run's own checkout. `/enrich-batch` gives each subagent its own worktree,
and the unattended lane runs one issue at a time. `tests/run-plan-size-tests.sh` and
`tests/run-plan-workflows-tests.sh` run those fences with the run's directory as
working directory, so moving the files would rewrite those tests for no gain.

What is shared is the **session scratchpad**. Parallel subagents inherit the same one
and put their ad-hoc scripts and dumps there. Add a short `### Scratch files` rule to
the GitHub section, before Step 1:

- Ad-hoc files go in `<scratchpad>/enrich-<n>/`, never in the scratchpad root.
- Never name a helper script after a standard-library module. An `inspect.py` in the
  shared directory broke `numpy` imports for other agents. If the helper is Python,
  run it with `python3 -I`.
- Delete the subfolder at Step 7.

## D5 — Resume from a pushed draft

The unattended lane cannot keep local drafts. `scripts/lib/autopilot-clone.sh:57-65`
runs `checkout -B`, `reset --hard` and `clean -qfdx` before every run. So resume can
only come from pushed state:

- **Checkpoint pushes.** After the spec is committed (end of Step 3), and again after
  the plan (end of Step 4), push the branch `docs/enrich-<n>`. This is a branch, not
  `main`, so D1 still holds.
- **Step 2.6 — Resume check.** After the lock is acquired, check two things:
  `git ls-remote --heads origin docs/enrich-<n>`, and
  `gh pr list --head docs/enrich-<n> --state all`.
  - **Merged PR:** the spec and plan are on `main`. Go to Step 5.5.
  - **Branch or open PR with a spec and plan:** check out the branch and go to Step 5.
  - **Spec only:** go to Step 4.
  - **Nothing:** go to Step 3.
- **Assumptions survive in the spec.** In quick mode the spec carries its own
  `## Assumptions` and `## Consequences` sections, so a resumed run can copy them
  into the issue body instead of re-deriving them.

## D6 — Permission-layer refusals of compound snippets

The blocker could not be reproduced: `source` and `&&` chains ran without a prompt in
the 2026-12-18 enrichment session. So keep the snippets as they are; rewriting all of
them would collide with the existing doc tests. Add a short rule to `### Never wait`
instead. If the permission layer refuses a **compound** snippet (`source`, `&&`
chains, `for` loops calling `gh`), run its parts once as separate plain commands.
That is splitting, not retrying with variations. If a single plain command is
refused, the existing Never-wait rule applies.

## Testing

A new runner, `tests/run-enrich-robustness-doc-tests.sh`, asserts the shape of each
change in `commands/enrich.md`, in the style of the existing `run-enrich-*-doc-tests.sh`
runners. `tests/run-all.sh` finds it automatically. No existing test changes:
`tests/run-enrich-headless-doc-tests.sh` matches `gh issue edit .*--add-label needs-human`,
which a `with_backoff gh issue edit …` line still matches.

## Assumptions

- **A1** [high] Step 5 always opens a PR; the direct-push branch is removed.
  Rejected: keeping direct push for unprotected repos and documenting the classifier
  refusal. `CLAUDE.md` ("All changes go through a PR, including docs-only ones") makes
  that branch a rule violation.
- **A2** [high] Comments are read with `--json comments`. Rejected: retrying text mode
  on empty output. An issue with no comments is also empty, so the retry cannot tell
  the two apart.
- **A3** [med] Retries reuse `with_backoff` (`scripts/lib/gh-retry.sh:28-46`) on label
  edits only. Rejected: a new retry loop per snippet, or retrying comments too, which
  causes double lock comments.
- **A4** [med] The fix is a rule for the session scratchpad (`<scratchpad>/enrich-<n>/`,
  no stdlib-named scripts). The snippets' own files stay in the run's checkout.
  Rejected: moving `plan-size.txt`, `workflow-warning.md` and the body files to a
  temp dir. That checkout is already per run, and `tests/run-plan-size-tests.sh:186-192`
  and `tests/run-plan-workflows-tests.sh:264` execute those fences in the run's
  directory.
- **A5** [med] Resume comes from a pushed `docs/enrich-<n>` branch with checkpoint
  pushes after Steps 3 and 4. Rejected: local draft detection, which
  `autopilot-clone.sh:57-65` wipes before every unattended run.
- **A6** [med] The sandbox item gets a rule (split once, then Never wait) and no snippet
  rewrite. Rejected: rewriting every snippet as single plain commands. The issue
  offers "or note the restriction", and the refusal did not reproduce here.
- **A7** [high] Forgejo and Azure DevOps sections stay unchanged. Headless is
  GitHub-only, and every reported blocker came from the GitHub path.

## Consequences

- Every enrich run leaves a `docs/enrich-<n>` branch and PR, including runs on
  unprotected personal repos. That is one more PR per enriched issue, which batching
  callers (`/enrich-batch`) already produce.
- A cut-off run leaves a pushed branch behind. Until a later run resumes it, it shows
  up in `git branch -r`.
- The Forgejo section keeps plain label writes with no retry. Bringing it in line
  is not part of this change.
