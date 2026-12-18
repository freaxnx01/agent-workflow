# Correct the "github-actions PRs form no closing reference" premise (#303) — design

**Issue:** [#303](https://github.com/freaxnx01/agent-workflow/issues/303)
**Size:** small change: comment, doc and warning-text corrections, with one test update

## Intent

#303 claimed that GitHub forms no closing-issue reference for a PR authored by
`app/github-actions`. The claim had two consequences: merging a pipeline PR never
closes its issue, and `/ai-stats` reads that issue as unshipped. The owner's latest
comment on #303 disputes the claim. Eight `game-wipfelkratzer` pipeline PRs all carry
the reference, and merging #26 auto-closed `#16`. The owner also asks that the
workflow comment repeating the claim be corrected in any case.

The issue's fix proposals have meanwhile shipped:

- the `ClosedEvent.closer` union in `/ai-stats` (#319, `scripts/lib/ai-stats.sh:154-155`)
  and in `/ai-funnel` (`scripts/lib/ai-funnel.sh:114-116`);
- the missing-link diagnostic `scripts/check-issue-link.sh`, wired at
  `.github/workflows/agent-implement.yml:1881` and `:2451`;
- the missing-App warning at `.github/workflows/agent-implement.yml:553-563` (#364).

What is left is to make the code and docs state what was actually measured.

## Measured evidence (2026-12-18)

The probe covered every `app/github-actions`-authored PR whose body contains a closing
keyword, across all `freaxnx01/*` repos (up to 100 PRs per repo):

- **199 PRs, 192 with a closing reference.** That includes every merged pipeline PR in
  `game-wipfelkratzer` from 2026-09-12 to 2026-09-28 (48 PRs).
- **7 PRs without one:**
  - **4 closed and never merged** (`agent-action-sandbox` #18, #14, #4, #2). A closed PR
    loses its reference, which matches #303's own cause 1.
  - **1 with a malformed keyword** (`quotes` #20). Its body contains a literal
    `\n\nCloses #14`, so the keyword has no word boundary and GitHub never parsed it.
  - **2 merged, well-formed, never closed or reopened** (`agent-action-sandbox` #12 and
    #10, July 2026). Both show no reference today. Yet their issues #11 and #9 were
    **auto-closed by those PRs** one second after the merge: `ClosedEvent.closer` is
    the PR. This is the same shape as #307/#384 in the issue body.
- **No case was found of a merged pipeline PR that failed to close its issue.** The
  example in the first comment, `anim-bossinfo-ch#258`, had an approved PR that had
  only been promoted to ready, not merged. The `BI-ArchiveUploader` PRs (#389–#391)
  cannot be reached from this account, so that observation stays unexplained.

**What the evidence supports:** the PR author is not the cause. GitHub usually forms
the reference for a pipeline PR. The reference can be missing at read time for three
known reasons: the PR was closed, the keyword is malformed, or (rarely) it is absent
after a merge that did close the issue. `ClosedEvent.closer` is the record that holds
up, and the code already reads it.

## Goals

- Every comment and doc that says "GitHub does not form a reference for a
  github-actions PR" instead states the measured behaviour and the real causes.
- The `check-issue-link.sh` warning stops naming `PIPELINE_APP_ID` as the remedy. That
  remedy is unsupported. The warning names remedies that work instead: make sure the
  body has a well-formed `Closes #N`, re-save the PR body so GitHub re-parses it, or
  close the issue by hand if it is still open after the merge.
- ADR-014's "Signal 2 is the only signal that ever fires" gets a dated amendment.

## Non-goals

- Changing any detection logic. The closer union, the body fallback in
  `find-pipeline-pr.sh`, and `check-issue-link.sh`'s linked/unlinked decision stay as
  they are, because each is correct whatever the root cause.
- Closing the issue explicitly when the PR merges (#303's revised proposal 1).
- Regenerating `docs/generated/software-factory-knowledge.md`. The `knowledge-bundle`
  workflow rebuilds it.

## Approaches

1. **Correct the text, keep the defences (chosen).** A small change, and it matches the
   evidence.
2. **Correct the text and also add an explicit issue-close on merge.** This guards
   against a failure that was never observed, and it adds a mutating step to the merge
   path. Rejected.
3. **Remove the defences as redundant.** Rejected: closed PRs and the merged sandbox PRs
   show that the reference really can be missing, so the closer union is what keeps
   `/ai-stats` correct.

## Files touched

- `.github/workflows/agent-implement.yml`: the comment on both "Check the PR will close
  its issue" steps.
- `scripts/check-issue-link.sh`: the header comment and the `::warning::` text.
- `tests/run-script-tests.sh`: the check-issue-link section comment, the remedy
  assertion, and the comment near line 3123.
- `scripts/lib/ai-stats.sh` and `scripts/lib/ai-funnel.sh`: header comments only.
- `commands/ai-stats.md`, `commands/ai-funnel.md` and `docs/COMMAND-CHEATSHEET.md`: the
  "shipped" explanations.
- `docs/DECISIONS.md`: an amendment to ADR-014.

## Left to the builder

The exact wording, provided each corrected passage (a) does not attribute the missing
reference to the PR author, and (b) cites #303 for the measured evidence.
