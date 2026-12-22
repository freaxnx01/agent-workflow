# Review-model policy — pre-review does not scale with complexity (#191)

Status: **approved**. D1 = option A, document only (operator comment on #191,
2026-12-22). First drafted 2026-12-18.

## Intent

The issue asks three things about the automated pre-review that runs on a PR
before the operator reviews it:

1. Does a pre-review already check the implementation? **Yes.**
2. How is its feedback handled? **Automatically.** It is posted as a PR comment
   and gates auto-merge (ADR-002 gate 4).
3. Should the pre-review model be picked by complexity, the way `/route` picks
   the implementation model, and what would it cost? **No.** The strong model
   reviews every PR. This spec records why and what it costs.

## What exists today (corrects the issue's premise)

The issue says `review-pr.sh` "always reuses the same agent/model that did the
implementation". That is no longer true:

- **Separate review model.** The `review-model` input defaults to
  `claude-opus-5` and is "deliberately independent of the implementation model"
  (`.github/workflows/agent-implement.yml:53-65`, `agent-review.yml:48-51`).

- **Agent hard-coded to Claude.** Every review step sets `AGENT: claude` with
  `MODEL: ${{ inputs.review-model }}` (`agent-implement.yml:1977-1979`,
  `:2062-2064`, `:2548-2550`, `:2626-2628`; `agent-review.yml:378-380`). A
  review on OpenRouter is impossible without a workflow change.

- **Repo-wide only.** There is no per-issue review label.

- **Self-fix is split.** The re-review inside the self-fix loop uses
  `review-model`. The fix call uses the agent and model that implemented the
  issue: `FIX_AGENT` / `FIX_MODEL` come from `needs.implement.outputs`
  (`agent-implement.yml:2065-2066`, `:2629-2630`; `docs/DECISIONS.md:783-790`).
  Inheriting `MODEL` is only the fallback for a caller that does not set
  `FIX_MODEL` (`scripts/self-fix-loop.sh:145-150`). The 2026-12-18 draft of this
  spec, and `docs/DEFAULT-MODEL-CHEATSHEET.md:39`, had this wrong.

- **Cost guard applies.** A Fable `review-model` is substituted
  (`docs/DEFAULT-MODEL-CHEATSHEET.md:39`).

## Pricing

- **Review costs quota, not dollars.** It authenticates with a
  `CLAUDE_CODE_OAUTH_TOKEN*` secret, the flat-rate subscription. The `billing`
  output picks the default, `_TEAM` or `_PERSONAL` token
  (`agent-implement.yml:1988`, `agent-review.yml:382`).

- **What it competes with.** Everything else on the same subscription: Claude
  implement runs, self-fix passes of Claude-implemented issues, and enrichment
  (#456). Implement runs on OpenCode are paid through OpenRouter and do not
  compete.

- **GPT-5.4 is left unknown.** The repo has no price source for it, and the
  chosen option does not use it.

## Goals / non-goals / anti-goals

- **Goal.** A written, findable answer to "which model reviews my PR, why, and
  what does it cost".
- **Non-goal.** Changing any workflow, input, label or script; changing how the
  verdict gates merges or how feedback is posted.
- **Anti-goal.** A cheaper reviewer that waves bugs through. The review is a
  merge gate, so a weaker reviewer lowers the bar for unattended merges.

## Approaches

| # | Approach | Trade-off |
|---|---|---|
| **A (chosen)** | **Document only.** Keep one repo-wide `review-model`. Add an ADR, a "Review cost" section in the cheat sheet, and a pointer from `/route` Step 4b. | No interface change. Does not relieve quota pressure. |
| B | Per-issue `review-model:*` label picked by `/route`. | Extends the public `@v1` workflow interface; weakens review exactly where nobody looks closely. |
| C | OpenRouter review via a `review-agent` input. | Per-token spend, new wiring, new failure modes for the JSON verdict. |

## Constraints

- ADR entries are immutable (`docs/DECISIONS.md:3-5`): append, never edit.
- Several queued plans expect ADR-027. The number is the next free one at
  implementation time.
- `commands/route.md` is installed into `~/.claude/commands/`, so its link to
  the ADR must be an absolute GitHub URL, as its model-comparison link is.

## Left to the builder

Nothing beyond the ADR number. The plan fixes the wording.
