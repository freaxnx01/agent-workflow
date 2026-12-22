# Review-model policy — should pre-review scale with complexity? (#191)

Status: **draft, waiting on a human decision** (headless `/enrich`, 2026-12-18).
No implementation plan yet: the plan depends on decision D1 below.

## Intent

The issue asks three things about the automated pre-review that runs on a PR
before the operator reviews it:

1. Does a pre-review already check the implementation? **Yes.**
2. How is its feedback handled? **Automatically.** It is posted as a PR comment
   and gates auto-merge.
3. Should the pre-review model be picked by complexity, the way `/route`
   picks the implementation model, and what would it cost? **Open.** This spec
   is about this question.

## What exists today (corrects the issue's premise)

The issue says `review-pr.sh` "always reuses the same agent/model that did the
implementation". That is no longer true:

- **Separate review model.** The `review-model` input on the reusable workflow
  defaults to `claude-opus-5` and is described as "deliberately independent of
  the implementation model". The description argues that a reviewer *stronger*
  than the implementer is the right default (`.github/workflows/agent-implement.yml:53-65`).

- **Agent hard-coded to Claude.** Every review step sets `AGENT: claude` with
  `MODEL: ${{ inputs.review-model }}`:
  - `.github/workflows/agent-implement.yml:1938-1940`, `:2021-2023`, `:2496-2498`, `:2572-2574`
  - `.github/workflows/agent-review.yml:365-367`

  A review on OpenRouter (GPT-5.4 or any other model) is therefore impossible
  today without a workflow change. `review-model` can only name a Claude model.

- **Not wired end-to-end for OpenCode.** `review-pr.sh` accepts
  `AGENT=opencode`, but only its ad-hoc default path does anything with it
  (`scripts/review-pr.sh:402-435`, "Real wiring per agent lands in #15").

- **Repo-wide only.** `review-model` is set once per consumer repo. The
  implementation side has per-issue `agent:*` / `model:*` labels; review has
  nothing equivalent.

- **Self-fix shares the model.** The self-fix loop inherits `review-model`
  (`scripts/self-fix-loop.sh:39,145`, `scripts/lib/agent-cmd-claude-fix.sh:29`).
  Changing the review model changes the re-review model too.

- **Denylist applies.** Blocked models are substituted on the review path as
  well (`docs/DEFAULT-MODEL-CHEATSHEET.md:39,50-52`).

## Pricing — what the repo can actually say

- **Claude review (today).** Review is billed through `CLAUDE_CODE_OAUTH_TOKEN`,
  the flat-rate subscription, not per token
  (`.github/workflows/agent-implement.yml:1949`). Its cost is **quota**. An Opus
  review draws on the same 5-hour quota that enrichment and Claude implement
  runs use. That quota was exhausted twice in one day (#456).

- **OpenRouter models.** The only in-repo per-token figures are in
  `docs/model-comparison.md:56,106` and `commands/route.md:88`:
  - gpt-oss-120b ~$0.03/$0.15 per M tokens
  - gemini-flash ~$0.10/$0.40 per M tokens
  - qwen3.6-27b ~$0.29/$2.40 per M tokens

- **GPT-5.4.** The issue names it, but the repo has **no pricing source** for it.
  It is left unknown on purpose; nothing here guesses a price.

## Goals / non-goals / anti-goals

- **Goal.** A written, findable answer to "which model reviews my PR, why, and
  what it costs". The operator should not have to ask again.
- **Goal (only if D1 = scale).** A review-model choice that follows the same
  shape-based policy as `/route` Step 4b.
- **Non-goal.** Changing how the verdict gates merges (ADR-002 gate 4) or how
  feedback is posted.
- **Anti-goal.** A cheaper reviewer that waves bugs through. The review is the
  merge gate, so a weaker reviewer lowers the bar for code that lands
  unattended.

## Approaches

| # | Approach | Trade-off |
|---|---|---|
| A | **Document only (no scaling).** Keep `review-model: claude-opus-5` repo-wide. Add an ADR recording why review is decoupled and Claude-only, and a "Review cost" section in `DEFAULT-MODEL-CHEATSHEET.md` (quota, not dollars; the self-fix coupling). Point `/route` Step 4b at it. | Docs-only, no interface change. Does not relieve #456 quota pressure. |
| B | **Per-issue `review-model:*` label**, picked by `/route` alongside `model:*` (for example `review-model:sonnet` for small mechanical work, Opus for high-stakes). | New label set and a new resolution step on the `@v1` reusable workflow, which is a public interface. Saves quota on small PRs, at the cost of weaker review exactly where nobody looks closely. |
| C | **Allow OpenRouter review** (`review-agent` input, wire `opencode` through `review-pr.sh`), optionally scaled as in B. | Turns review into per-token spend. Needs #15-style wiring and new failure modes (JSON verdict compliance of OpenCode models). Largest change. |

**Recommendation: A.** The workflow's own input description argues for a
stronger reviewer (`agent-implement.yml:55-61`). The review is the only
automated check before an unattended merge. Quota pressure (#456) is better
handled where it starts, in enrichment and implementation (Cost rules in
`commands/enrich.md`). This recommendation is a judgement, not something the
repo settles, so it is marked `[low]` below.

## Decisions for a human

- **D1 (⛔).** Choose A, B, or C.
  - B adds an input or label to the public `@v1` workflow.
  - C routes review to paid per-token OpenRouter spend.

  Both are one-way doors under `/enrich`'s rules. A is reversible docs.

- **D2 (only if C).** Which OpenRouter model reviews, and what it costs. No
  in-repo price exists for GPT-5.4.

## Left to the builder (once D1 is made)

- **If A:** ADR number and placement in `docs/DECISIONS.md`, and the wording of
  the cheatsheet section.
- **If B or C:** label names, precedence (label beats the repo-wide
  `review-model`), fixture tests for the resolver, and whether the self-fix loop
  follows the review label. It inherits today, see above.
