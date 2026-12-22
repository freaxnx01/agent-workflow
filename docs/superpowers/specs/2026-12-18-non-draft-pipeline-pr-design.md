# Review a ready-for-review pipeline PR instead of dropping it (#322) — Design

**Issue:** [#322](https://github.com/freaxnx01/agent-workflow/issues/322)
**Date:** 2026-12-18
**Status:** approved (quick-mode enrichment)

## Problem

`scripts/find-pipeline-pr.sh` selects a PR only when `isDraft == true`
(`scripts/find-pipeline-pr.sh:129`). When the implementing agent opens its PR
ready-for-review, the selector returns `{}`, both review jobs are held, and
`post-auto-review-block.sh:95` posts a reason that names the two conditions
that passed (closing reference, allowlisted author) and says nothing about the
draft flag that failed. Seen on `BI-ArchiveUploader#259` → PR #400: complete,
correct implementation, never reviewed.

## Decisions

1. **Issue mode accepts a non-draft PR.** The jq selector drops the
   `isDraft == true` condition. The author allowlist and the closing-reference
   check stay exactly as they are; the allowlist is the hijack gate, draft-ness
   never was.
2. **Drafts still win a tie.** Among valid candidates, sort drafts before
   non-drafts, then highest number first. A non-draft is selected only when no
   valid draft exists. This keeps a fresh draft from losing to an older,
   already-promoted PR left open by a previous run.
3. **Warn on the deviation.** When the selected PR is not a draft, the script
   prints a GitHub Actions `::warning title=…::` line on stdout naming the PR
   and the contract it deviated from. The runner turns it into a run
   annotation, so no workflow edit is needed.
4. **`found=false` says why (issue mode).** The `reason` output, empty in issue
   mode today, gets a diagnosis computed from the last candidate list:
   - no candidates → `no open PR mentions #N in its body`
   - candidates, none closes the issue → names them, says none carries a
     closing keyword or link for `#N`
   - closing candidates, none allowlisted → names each as `#P by <login>` and
     says no author is in the pipeline author allowlist

   The same text is also printed as a `::warning::` annotation. With decision 1,
   draft state can no longer be the failing condition in issue mode.
5. **PR mode is unchanged.** `PR_NUMBER` mode (#739, used by
   `agent-review.yml`) still refuses a non-draft with `PR is not a draft`
   (acceptance item A5 of #739, `tests/run-script-tests.sh:3295`). That path
   reviews a PR someone named, and a ready PR there usually means one the
   pipeline already promoted.
6. **The held-review comment stops claiming "draft".** `post-auto-review-block.sh`'s
   `FOUND != true` wording drops the word "draft" and points at the find step's
   annotation for the failed condition. Getting the find reason into the comment
   itself would mean passing a new output through `agent-implement.yml`. This
   repo's dispatch cannot push workflow files, so that is left as a follow-up.
7. **The contract keeps `--draft`.** `commands/gh/implementation-contract.md`
   already says `gh pr create --draft` explicitly (#352, lines 102 and 196), so
   that acceptance criterion is already met. Its justification ("selects only
   drafts, so a ready PR gets no pipeline review at all") becomes false. It is
   reworded to say that a ready PR is still reviewed but gets a warning.
   `scripts/lib/forge.sh:319-321` carries the same claim in a comment and is
   reworded the same way.
8. **Time-bound docs are retired.** The `Review "held", PR exists` row in
   `docs/COMMAND-CHEATSHEET.md` is deleted, and the time-bound callout above
   it stops naming #322. `docs/PIPELINE-APP-SETUP.md` quotes the old message
   at lines 89 and 137, and those quotes are updated to the new wording.

## Consequences

- **Salvage is skipped when a stale ready PR exists.** `verify-or-recover-pr.sh:103-111` treats `found=true` as "a PR exists". If an earlier run's PR was promoted and is still open, and a re-dispatched run pushes a branch without opening a PR, the old PR is selected and salvage does not run. Drafts-first ordering only helps when the new run opened a draft.
- **A ready PR now goes down the ai-merge path,** which runs `gh pr ready` without `|| true` (`agent-implement.yml:2280`, `agent-review.yml:662`). gh prints "already ready for review" and exits 0 for a non-draft PR, so nothing breaks. Hardening those calls is a workflow-file follow-up.

## Out of scope

- Any edit under `.github/workflows/`.
- Wiring `find_pr.outputs.reason` into `post-auto-review-block.sh` (needs a
  workflow edit; follow-up).
- Changing PR-mode refusal semantics.

## Testing

Layer-1 fixtures in `tests/run-script-tests.sh`, in the existing
`find-pipeline-pr` and `post-auto-review-block` sections:

- non-draft, allowlisted, closes the issue → `found=true`, warning emitted
- non-draft, non-allowlisted, closes the issue → `found=false`, reason names
  the PR and the author
- draft and higher-numbered non-draft both valid → the draft is selected
- draft selected → no warning
- empty list / non-closing candidates → the corresponding reason
- `found=true` → empty reason
- the existing "only non-draft → found=false" fixture flips to `found=true`.
  The acceptance criterion requires this; it is not a test bent to fit.
- the post-block issue comment for `FOUND=false` no longer contains "draft"
