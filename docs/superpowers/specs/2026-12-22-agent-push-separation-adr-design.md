# Record the decision to separate the push from the agent (#469)

Status: **approved** (operator decisions of 2026-12-22 on #469, #554 and #974).

## Intent

#469 asks how much of a live App token an agent fed with untrusted input may hold.
Option 1 (scope the mint) shipped for the `implement` job in #640. Option 2 (the
agent commits, something else pushes) needed a human decision. The operator has
adopted it. This issue records that decision as an ADR; #554 implements it.

## Goals

- One new ADR in `docs/DECISIONS.md` that states the decision, its shape, what was
  rejected and what risk remains.
- The ADR says plainly that the change has **not shipped** and that #554 tracks it.

## Non-goals

- Any workflow, script, prompt or test change. Those belong to #554 (the push job)
  and #1026 (token lifetime, #974 Part B), which share one push job.
- Scoping the review-job mints. #554 already covers the self-fix agents.

## What is true today

- `implement` mints a token scoped to contents, pull requests and issues (write),
  plus workflows by opt-in, and `actions/checkout` persists it in `.git/config`.
- `ai_review_ai_merge` and `ai_review_human_merge` mint with no `permission-*`
  input, so those tokens carry every permission of the installation.
  `scripts/self-fix-pr.sh` puts that token into the clone's remote URL before the
  fix agent runs there.

## Approaches

1. **New ADR, no edit to older ones (chosen).** `docs/DECISIONS.md` says entries are
   immutable and that a follow-on entry captures supersession.
2. **Amend ADR-020's residual-risk paragraph.** Rejected: it breaks that rule.
3. **Wait and write the ADR with #554's implementation.** Rejected: the operator
   asked for the record here, and #554's plan can then cite it.

## Decisions in the ADR

- The push runs in a **separate job**, not a later step of the agent's job. #469
  says "a later non-agent step"; #554 (A3, B1) settled on a job, because an agent
  can plant hooks or change `$GITHUB_ENV` for every later step of its own job.
- Hand-off is a `git bundle`; the push job verifies it before pushing.
- The agent keeps a read-only token (#554 B2).
- Implement and self-fix are covered; Azure DevOps is deferred (#554 A4).

## Left to the builder

The ADR number (next free one) and the date.

## Testing

Docs only: the repo's lint gate, and a check that the diff only adds lines.
