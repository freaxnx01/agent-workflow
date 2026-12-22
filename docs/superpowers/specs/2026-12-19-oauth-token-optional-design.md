# Make `CLAUDE_CODE_OAUTH_TOKEN` optional for API-key-only repos (#714)

> **Status: blocked on a human decision.** Written by `/enrich 714 --headless`.
> The core question is a [one-way door](../../glossary.md#one-way-door): it
> decides whether the pipeline spends purchased API credit. There is no
> implementation plan until a human picks an option in the
> [Decision](#decision-needed) section.

## Intent

After #540/#752 a repo that sets `ANTHROPIC_API_KEY` runs the Claude implement
step through the Agent SDK, which the Max plan's monthly API credit covers. But
`CLAUDE_CODE_OAUTH_TOKEN` is still `required: true`, because review and
self-fix still authenticate with it. A repo that wants to run on API credit
alone cannot drop the OAuth token.

## What exists today

- `agent-implement.yml:321-323` declares `CLAUDE_CODE_OAUTH_TOKEN` with
  `required: true`. `ANTHROPIC_API_KEY` (`:337-345`) is optional, and its
  description says "Review and self-fix stay on CLAUDE_CODE_OAUTH_TOKEN".
- `agent-review.yml:97-99` declares the same OAuth secret with `required: true`.
  That is a second public interface with the same constraint.
- Implement runtime split: `Detect API key` (`agent-implement.yml:860-869`)
  switches between `Run Claude Code` (base action, OAuth only) and
  `Run Claude Agent SDK` (`:961-`, API key).
- OAuth consumers inside `agent-implement.yml`:
  - `Run agent review`, at `:1949` (job `ai_review_ai_merge`) and `:2507` (job
    `ai_review_human_merge`).
  - `Self-fix loop`, at `:2026` and `:2577`.
  - All four run the `claude` CLI.
- The base-action comment at `agent-implement.yml:903-907` records the
  measurement from #752: the Max plan's API credit does **not** cover Claude
  Code. A key handed to the CLI spends purchased credit (measured on
  agent-action-sandbox#30).
- `tests/run-api-key-billing-tests.sh` exists so the key never reaches review,
  self-fix or job-level env. It deliberately pins #540's design.
- `scripts/lib/integration-status.sh:94-100` lists `CLAUDE_CODE_OAUTH_TOKEN`
  among the secrets the pipeline reads.
- #713 (spec `2026-12-19-api-credit-subscription-fallback-design.md`, open)
  falls back from an exhausted API credit to the subscription token.

## Decision needed

**Should review and self-fix ever bill the API key? If not, what does a repo
with no OAuth token get?**

| Option | Effect | Cost / risk |
|---|---|---|
| **A** — review + self-fix on the API key through the `claude` CLI | OAuth optional. A key-only repo keeps the full AI-review / AI-merge lane. | **Spends purchased credit** (the CLI is not covered, #752), at the review's default model `claude-opus-5`. Removes the invariant that `run-api-key-billing-tests.sh` enforces. |
| **B** — port review + self-fix to the Agent SDK runner (`scripts/sdk-runner/`) | OAuth optional. Covered by the included API credit. | Large scope: two new SDK entry points, review output parity, and a new set of tests. Probably needs its own issue. |
| **C** — OAuth optional; with no token, skip AI review and self-fix | A key-only repo runs implement only. The PR goes to a human (no AI-merge). | Changes the merge-gate behaviour for those repos. No money spent. |
| **D** — keep `required: true`, close #714 as won't-fix | Nothing changes. | A key-only repo still needs a subscription token. |

The agent's lean, if asked: **C now, B as a separate follow-up issue.** It
spends nothing and keeps every existing invariant. Only a human can accept the
loss of AI review on those repos. This is not a decision.

## Parts that hold for A, B and C

- Flip `required: true` → `false` on `CLAUDE_CODE_OAUTH_TOKEN` in
  `agent-implement.yml`, `claude-implement.yml` (shim) and `agent-review.yml`.
  Loosening `required` cannot break an existing caller.
- Fail fast when **neither** credential is set and the agent is `claude`. A
  pre-flight step errors with a clear message, so the base action does not die
  on an empty token.
- `integration-status.sh`: "OAuth or API key" satisfies the credential check.
  Neither is `broken`. API key only is reported as a distinct, non-broken state
  that names what the repo gives up (per the option chosen).
- A new `agent-implement.test.yml` stub case with no OAuth token. Every existing
  case passes it (`agent-implement.test.yml:50`, …).
- `docs/CONSUMER-SETUP.md` and `scripts/onboard-consumer.sh` (`--no-secret`
  already skips the OAuth secret, `:281`) document the key-only setup.

## Non-goals

- Azure DevOps and Forgejo paths.
- The autopilot enrich lane.
