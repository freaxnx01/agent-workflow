# Reconcile `main`'s review requirement with the docs (#246) — design

Status: **approved**. The operator decided on 2026-12-22 that the docs follow
reality: `main` has no required review, and `CLAUDE.md` and the instruction
sources are corrected. Requiring an approval would block the auto-merge of
app-authored pipeline PRs.

## Intent

The docs and the live branch protection on `main` disagree about whether a PR
needs an approving review. Pick which one is right, then make the other one
match.

## Evidence (2026-12-18)

- **Live protection:**

  ```text
  $ gh api repos/freaxnx01/agent-workflow/branches/main/protection \
      --jq '{reviews: .required_pull_request_reviews, checks: .required_status_checks.contexts, enforce_admins: .enforce_admins.enabled}'
  {"checks":["gate-selftest","test"],"enforce_admins":false,"reviews":null}
  ```

- **Generated docs say 1 review.** `CLAUDE.md:144`, `SKILL.md:144` and
  `.github/copilot-instructions.md:144` all say "at least 1 PR review". They are
  rebuilt from the vendored `.ai/base-instructions.md:138` by
  `/sync-ai-instructions` (`CLAUDE.md:1`). Any local edit to them is
  overwritten on the next sync.
- **The repo-local override is also stale.** In `AGENT-NOTES.md`, the
  "Branch protection" section says the setting is "configured correctly" and
  lists "Required approving reviews | 1". It also lists only `gate-selftest` as a
  required check. The live API shows `reviews: null`, and both `gate-selftest`
  and `test` are required.
- **It was probably on once.** Commit `f40ab6d` (2026-07-21) says "That is
  configured" about the 1-review rule. No commit, ADR or `docs/DECISIONS.md`
  entry records it being removed, or says it was never intended. So nothing in
  the repo tells us which side the maintainer meant.
- **The maintainer works alone.** `gh api …/collaborators` lists only
  `freaxnx01`. GitHub does not let a PR author approve their own PR.
- **The pipeline merges without a GitHub approval.** The AI-merge path calls
  `gh pr merge --auto --squash --match-head-commit`
  (`.github/workflows/agent-implement.yml:2281`,
  `.github/workflows/agent-review.yml:663`). The review verdict is a PR comment
  marker, not an `APPROVED` review. `scripts/check-merge-envelope.sh:387` reads
  `/reviews` only for CODEOWNERS paths.

## Approaches considered

1. **Docs follow reality (chosen).** Keep the protection as it is and correct
   the docs. Costs nothing on the merge path.
2. **Settings follow the docs: require 1 approval.** Rejected by the operator.
   With `enforce_admins: false` it would bind only app-authored pipeline PRs,
   whose `--auto` merge would then wait for an approval nobody submits.

## Design

- **Instruction files.** The line becomes
  `` - `main` requires: passing CI, no direct push `` in all four in-repo copies:
  `.ai/base-instructions.md`, `CLAUDE.md`, `SKILL.md` and
  `.github/copilot-instructions.md`. The wording is neutral; the reasons are
  specific to this repo and go in `AGENT-NOTES.md`. The copies are edited by
  hand, because a re-sync would pull the old line back from upstream.
- **`AGENT-NOTES.md`, "Branch protection" section.** Correct the intro and the
  table (no required reviews; checks `gate-selftest` and `test`), make the prose
  about the single check plural, and say why there is no required review. Say that
  this section wins if a later sync restores the old line.
- **Backlog.** Tick off the two entries this resolves, in `TODO.md` and
  `docs/TODO.md`.

## Upstream follow-up (manual, not in the plan)

`freaxnx01/ai-instructions` has the same line in `.ai/base-instructions.md`.
Until it changes there, the next `/sync-ai-instructions` reverts the four edits.
The pipeline cannot change another repo, so the maintainer has to do this.

## Non-goals

- No change to branch protection.
- No change to the merge path or the merge envelope.
- No edit to `docs/generated/`: its own workflow regenerates it.
