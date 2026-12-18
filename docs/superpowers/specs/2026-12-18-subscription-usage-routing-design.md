# Subscription usage in agent/model routing — draft design

Issue: #192. Status: **draft, blocked on D1** (headless `/enrich`, 2026-12-18).
No implementation plan yet. Write one once D1–D3 are decided.

## Problem

Agent and model choice is driven by task shape only:

- `scripts/classify-agent.sh` picks `claude | opencode` from labels, the retry
  escalation and `DEFAULT_AGENT`. It is called from `.github/workflows/agent-implement.yml:739`.
- `scripts/classify-task.sh` picks the model from labels and a keyword heuristic.
  It is called from `.github/workflows/agent-implement.yml:796`.
- `/route` Step 4b (`commands/route.md:73-101`) recommends `agent:*` and
  `model:*` labels by task shape.

None of them knows how much of the weekly Claude subscription quota is already
used. Usage at 78% with a reset days away is routed exactly like usage at 5%.

## What already exists (scope boundary)

The **reactive** side is covered. When the limit is actually hit:

- `scripts/classify-failure.sh:109` classifies the refusal as `claude_billing`.
- `scripts/lib/pause-reasons.sh:33` pauses the pipeline.
- The autopilot stops on exit 76 (`scripts/autopilot.sh:338-342`, `scripts/lib/agent-cmd-enrich.sh:36-76`).

This design covers only the **proactive** side: shifting routing *before* the
limit is reached.

The closest precedent for a proactive check is `scripts/check-openrouter-budget.sh`.
It reads a budget, emits `verdict=ok|warn|exhausted|unknown`, and treats
`unknown` as a normal outcome rather than an error.

## Proposed shape (pending D1)

1. **Reader.** A new `scripts/check-claude-usage.sh` modelled on
   `check-openrouter-budget.sh`. It emits `weekly_pct`, `resets_at` and
   `verdict=ok|high|unknown`. The source depends on D1.
2. **Policy.** A pure function: `(weekly_pct, hours_to_reset) → pressure`
   (`none | high`). The thresholds are D2.
3. **Routing hook.** On `pressure=high`:
   - `classify-agent.sh` prefers `opencode` over `claude` (D3). This applies
     only when no `agent:*` label is set and an OpenRouter key is available.
   - `classify-task.sh` does not escalate to Opus off keywords.
   - Explicit labels always win.
   - The retry escalation to Claude is unchanged.
4. **`/route` Step 4b.** Shows the current usage line, and under `high` pressure
   recommends the OpenCode row for every task shape except "Ambiguous / high-stakes".
5. **Fail-open.** An `unknown` verdict means routing is unchanged. An unreadable
   usage source must never block or reroute a dispatch.

## Open decisions

- **D1 — usage source** (⛔ one-way door). The options are below.
  - **A.** The undocumented OAuth usage endpoint, called with
    `CLAUDE_CODE_OAUTH_TOKEN` (the one Claude Code's `/usage` view reads).
    - It is automatic and accurate.
    - It sends the subscription credential to an endpoint with no stability
      promise.
    - It can break silently on any CLI release.
  - **B.** An operator-maintained value, such as a repo or org Actions
    variable `CLAUDE_WEEKLY_USAGE` (`<pct>@<iso-reset>`), set by hand or by a
    host-local job.
    - No credential is involved.
    - It goes stale between updates.
    - It adds a new consumer-facing input to the `@v1` reusable workflow.
  - **C.** No automatic source. Usage awareness is limited to `/route`
    Step 4b, where the interactive operator reads `/usage` and states it.
    - No pipeline change.
    - The unattended `ai-implement` and autopilot lanes stay blind.
- **D2 — thresholds** (`[low]`). The proposal is `high` when
  `weekly_pct ≥ 80` and the reset is more than 48 h away, or `weekly_pct ≥ 95`
  regardless of the reset. The repo has no data to calibrate this.
- **D3 — what "high" changes** (`[low]`). The proposal is to prefer OpenCode
  and suppress the Opus escalation. Deferring non-urgent issues is left out:
  that is a dispatch-scheduling concern (the autopilot), not a classifier output.

## Testing (once decided)

- Layer-1 fixtures for the reader: `ok`, `high`, `unknown`, and a malformed
  response.
- Classifier fixtures: `pressure=high` combined with no label, an `agent:`
  label, a `model:` label, no OpenRouter key, and attempt 2.
- A mock for the external source (`tests/mocks/`).
