# Reconcile `main`'s review requirement with the docs (#246) — design (blocked)

Status: **blocked — handed to a human** by `/enrich 246 --quick --headless`.
No implementation plan was written; see *Why this is blocked*.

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

## Why this is blocked

The issue itself says "Resolution (pick one)". The two options are policy for
how this repo is governed, and nothing in the repo answers that. Confidence
that the human would agree with either choice is **[low]**. Headless mode
without `--accept-low` routes that to a human.

Option 1 is also a **repository-settings change**, not a file change. The
implement pipeline cannot carry it out. It also changes a gate that the
unattended merge path depends on.

## Options for the human

1. **Docs follow reality: no required review (likely the right call).** Keep
   protection as it is: status checks only, admins exempt. Fix `AGENT-NOTES.md`:
   correct the table (`reviews: none`, checks `gate-selftest` + `test`) and say
   plainly that the generated "at least 1 PR review" line does not apply here,
   and why: a solo maintainer can't approve their own PRs, and AI-merge relies on
   the review-verdict comment plus the merge envelope. Do not edit `CLAUDE.md`,
   `SKILL.md`, `.github/copilot-instructions.md` or `.ai/base-instructions.md`,
   because they are generated. The pipeline can implement this as a docs-only
   PR.
2. **Settings follow the docs: require 1 approval.** Set
   `required_pull_request_reviews.required_approving_review_count: 1` by hand.
   With `enforce_admins: false`, the requirement would bind only app-authored
   pipeline PRs. Their `--auto` merge would then wait for an approval that
   nobody submits, which stalls the unattended lane, unless the pipeline is
   also changed to submit an `APPROVED` review, or a bypass actor is added.
   That makes it a design change to the merge path, not a toggle.
3. **Change the generic rule upstream.** Make the "1 PR review" line in
   `freaxnx01/ai-instructions` conditional (e.g. "for multi-maintainer repos"),
   then re-sync. This can be combined with option 1. It is out of scope for
   this repo's pipeline.

## Non-goals

- No branch-protection change made by this enrichment run.
- No edits to generated instruction files.
