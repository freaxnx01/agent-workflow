# API credit exhausted → fall back to the subscription (#713)

## Intent

With #540/#752 a repo that sets `ANTHROPIC_API_KEY` runs the Claude implement
step through the Agent SDK and bills that key. The operator wants such a repo to
**use up the API credit first and then continue on the subscription**
(`CLAUDE_CODE_OAUTH_TOKEN`, or the `billing:*` label's token from #824) — without
a human deleting the secret, and without the run being parked or classified as
`bug`.

## What already exists (and is not redone here)

- **Detection signal.** `scripts/sdk-runner/run-agent-sdk.mjs` (#758) exits
  **75** (`EXIT_API_UNAVAILABLE`) when the API refused for billing. It keys on the
  SDK's structural `assistant.error === "billing_error"` field, on a result whose
  text *opens* with the API error, or on the SDK's own thrown error text — not on
  anything the agent can write mid-text (`run-agent-sdk.mjs:28-56,152-159`). That
  is the independent signal the issue asks for.
- **Classification.** `classify-failure.sh`'s `claude_refused_billing` (#797)
  turns a result-shaped Anthropic billing refusal into `claude_billing`, a pause
  class (`scripts/lib/pause-reasons.sh`). Fixture:
  `tests/fixtures/result-claude-billing-apikey.json`.

**The gap:** nothing in `.github/workflows/agent-implement.yml` reads exit 75. The
`Run Claude Agent SDK` step (`agent-implement.yml:961-985`) just fails, and the run
ends paused (`claude_billing`) or — when the SDK threw with no result message —
as invalid evidence / `bug`.

## Goals

1. When the API-key run is refused for billing **before the agent did any work**,
   the same job re-runs the implement step once on the subscription.
2. The issue's run report says so: `API credit exhausted — retried on subscription`.
3. The fallback cannot loop: a run already on the subscription never falls back.

## Non-goals

- Remembering "credit exhausted" across runs (see A2 — stateless).
- Falling back after a **mid-run** refusal (the agent already made tool calls).
  That keeps today's behaviour (`claude_billing` pause, or `bug` for a thrown
  error with no result).
- The autopilot enrich SDK path (`scripts/lib/agent-cmd-enrich-sdk.sh`, #758).
- Azure DevOps (`implement-azdo.sh`).
- Any new `workflow_call` input or secret.

## Anti-goals

- Spending subscription usage on a run whose workspace the refused SDK run already
  modified (edits, a branch, a pushed PR) — the fallback agent would start from a
  dirty, half-done state.
- Any fallback triggered by agent-written text.

## Approaches

1. **In-job fallback, by step order (chosen).** Move the SDK steps (`Set up Node
   for Agent SDK`, `Install Agent SDK`, `Run Claude Agent SDK`) **before**
   `Run Claude Code`, and widen `Run Claude Code`'s gate to "no API key **or** the
   SDK step asked for a subscription fallback". One base-action step, one config
   block, no duplication; the existing `execution_file` expressions already prefer
   `steps.claude_run`, so upload/adapt pick up the fallback run's log unchanged.
2. **In-job fallback, separate step.** A copy of `Run Claude Code` named
   `… (subscription fallback)` after the SDK step. Same behaviour, but duplicates
   the large `with:`/`claude_args` block — every later change would have to be
   made twice (#339/#341 show how silently that block drifts).
3. **Re-dispatch** via `retry-dispatch.sh` with a "skip the API key" flag. Needs a
   new `workflow_dispatch` input on every consumer's `agent.yml` — a public
   interface change — and a whole second job. Rejected.

## Design

### Decision script — `scripts/run-agent-sdk-step.sh`

Replaces the inline `run:` of `Run Claude Agent SDK` (the stack rule forbids
>5 lines inline). It:

1. Publishes `execution_file=<path>` to `$GITHUB_OUTPUT` before running (as today).
2. Runs `node "$SDK_RUNNER"` (default
   `.claude-pipeline/scripts/sdk-runner/run-agent-sdk.mjs`) with
   `OUTPUT_FILE=<path>`, capturing the exit code `rc` without aborting.
3. Writes `exit-code=<rc>`.
4. Decides `subscription-fallback`:
   - `true` iff `rc == 75` **and** the execution file is a JSON array with **no**
     `assistant` message carrying a `tool_use` content block (missing or
     unparsable file with `rc == 75` counts as "no tool calls": the SDK threw
     before any message, which is the common "credit is gone" case).
   - otherwise `false`.
5. Exit status: `0` when `subscription-fallback=true` (so the next step's implicit
   `success()` holds); otherwise `rc` unchanged — today's behaviour.
6. Prints one `::notice::` line naming the decision and reason; never prints the
   key.

### Workflow — `.github/workflows/agent-implement.yml`

- Move the three SDK steps above `Run Claude Code` (after `Detect API key`).
- `Run Claude Agent SDK`: `run: bash .claude-pipeline/scripts/run-agent-sdk-step.sh`;
  env, gate, id (`claude_sdk_run`) and `timeout-minutes` unchanged.
- `Run Claude Code`'s `if:` replaces
  `&& steps.api_key.outputs.has-api-key != 'true'` with
  `&& (steps.api_key.outputs.has-api-key != 'true' || steps.claude_sdk_run.outputs.subscription-fallback == 'true')`.
  No `anthropic_api_key` is ever passed to it (unchanged).
- New implement-job output `subscription-fallback: ${{ steps.claude_sdk_run.outputs.subscription-fallback }}`,
  under the "Evidence" comment (it is produced after an agent ran; display only).
- The report step passes `SUBSCRIPTION_FALLBACK: ${{ needs.implement.outputs.subscription-fallback }}`.

**No loop:** the base action is the last agent step and is subscription-only; the
only path into it from the API-key branch is the SDK step's output.

### Report — `scripts/post-run-report.sh`

New optional env `SUBSCRIPTION_FALLBACK`. With `AGENT=claude`, `HAS_API_KEY=true`
and `SUBSCRIPTION_FALLBACK=true` the Billing field reads
`**Billing:** subscription (API credit exhausted — retried on subscription)`.
Every other combination is unchanged.

### ADR-001 §3 amendment — `docs/DECISIONS.md`

§3 says "Exactly one agent step runs per job … no fallback chain." Add an
amendment note: the mutex is between **agents** (claude vs opencode) and still
holds; within the claude agent, a billing refusal of the API-key (SDK) step before
any tool call may be followed by exactly one subscription run (#713). No
cross-agent fallback.

### Docs

`docs/CONSUMER-SETUP.md` (the `ANTHROPIC_API_KEY` paragraph) gets one sentence on
the fallback; `CHANGELOG.md` `[Unreleased]` gets a `Changed` entry.

## Tests (Layer 1)

- `tests/run-sdk-fallback-step-tests.sh` (new) drives `run-agent-sdk-step.sh` with
  a mock `node` on `PATH` (exits with a chosen code, writes a chosen fixture to
  `OUTPUT_FILE`) and fixtures under `tests/fixtures/`:
  - rc 75 + no tool calls → `subscription-fallback=true`, exit 0
  - rc 75 + a `tool_use` block → `false`, exit 75
  - rc 75 + no/empty/invalid file → `true`, exit 0
  - rc 0 → `false`, exit 0; rc 1 → `false`, exit 1
- `tests/run-api-key-billing-tests.sh`: assert SDK step precedes `Run Claude Code`;
  assert `Run Claude Code`'s `if` contains the fallback output; mutations
  "fallback not gated" and "SDK step after base action" must be caught; fix the
  `base-action-ungated` mutation to the new string.
- `tests/run-script-tests.sh` (the Billing-field block, ~line 4450): fallback
  text for claude+key+fallback; `SUBSCRIPTION_FALLBACK=true` changes nothing for
  claude without key or for opencode.
- `tests/run-run-report-golden-tests.sh` ("workflow wiring" loop): the
  `SUBSCRIPTION_FALLBACK: ${{ needs.implement.outputs.subscription-fallback }}`
  line reaches the Post run report step.

## Left to the builder

Exact fixture file names, the `::notice::` wording, the mock-`node` mechanics.
