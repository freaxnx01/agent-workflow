# Make `CLAUDE_CODE_OAUTH_TOKEN` optional for API-key-only repos (#714)

> **Status: approved (2026-12-22).** The operator answered the open question
> on the issue: **C now, B as a follow-up.** With no OAuth token, AI review and
> self-fix are skipped, the PR goes to a human, nothing is AI-merged, and no
> purchased credit is spent. The remaining design was settled by
> `/enrich 714 --headless`. Plan:
> `docs/superpowers/plans/2026-12-22-oauth-token-optional.md`.

## Intent

After #540/#752 a repo that sets `ANTHROPIC_API_KEY` runs the Claude implement
step through the Agent SDK, which the Max plan's monthly API credit covers. But
`CLAUDE_CODE_OAUTH_TOKEN` is still `required: true`, because review and
self-fix authenticate with it. A repo that wants to run on API credit alone
cannot drop the OAuth token. This change lets it, at the price of AI review.

## Goals

- A repo with only `ANTHROPIC_API_KEY` can call the pipeline and gets a draft PR.
- The skipped review is visible on the issue, not silent.
- A Claude run with neither credential fails before the agent starts, with a
  message that names the fix.
- `/integration` reports a key-only repo as what it is.

## Non-goals

- Billing review or self-fix to the API key, in any form. `ANTHROPIC_API_KEY`
  stays confined to `Detect API key` and `Run Claude Agent SDK`.
- Porting review and self-fix to the Agent SDK (option B, its own issue).
- Azure DevOps, Forgejo, and the autopilot enrich lane.
- New `workflow_call` inputs or outputs.

## Approaches

| Option | Effect | Outcome |
|---|---|---|
| **A**: review and self-fix on the API key through the `claude` CLI | Keeps the full lane | Rejected: the CLI is not covered by the included credit (#752), so it spends purchased credit |
| **B**: port review and self-fix to the Agent SDK runner | Keeps the full lane on included credit | Deferred to a follow-up issue: large scope |
| **C**: OAuth optional; without it, skip review and self-fix | PR goes to a human, no AI merge | **Picked by the operator** |
| **D**: keep `required: true` | Nothing changes | Rejected |

## Design

### Is there an OAuth token?

One boolean, `has-oauth-token`, per run. It is true when the token the run would
use is non-empty: `classify-billing.sh` answered `team` or `personal` (it only
does so when that secret is set), or `CLAUDE_CODE_OAUTH_TOKEN` is set. A repo
with only a `_TEAM` token therefore still gets reviews on `billing:team` issues.

In `agent-implement.yml` it is a trusted output of the `implement` job, computed
before any agent runs.

### Implement job

`Detect API key` moves up, directly after `Classify billing`. Two new steps
follow it: `Detect OAuth token` and `Check Claude credentials`. The check runs
`scripts/check-claude-credentials.sh` and fails the job when the agent is
`claude` and neither credential is there. It sits before
`Mark the agent step reached`, so `implement_prefail` reports it and the run
costs no attempt. Paused and capped runs skip the check and stay green, and so
do `opencode` runs.

### Review jobs

`ai_review_ai_merge` and `ai_review_human_merge` get one more condition:
`needs.implement.outputs.has-oauth-token == 'true'`. Their gate jobs need the
review job's `success`, so they skip on their own. The PR stays a draft.

### Run report

When a lane was enabled, the token is absent, the run succeeded and a PR exists,
the run report carries a note: AI review was skipped, why, and that the PR waits
for a human. In every other case the report is byte-identical to today's.

### `agent-review.yml`

`required: false` as well. Without a token the run writes an `::error::`
annotation and a step summary and ends green, like its other refusals. No CLI is
installed, no review runs, and both gates skip on the empty verdict.

### `integration-status.sh`

| Credentials | Finding | Severity |
|---|---|---|
| OAuth token set | none (as today) | |
| No OAuth, API key set and forwarded | `claude-api-key-only`: no AI review, self-fix or AI merge | degraded |
| No OAuth, API key set but not forwarded | `auth-secret-missing` | broken |
| Neither, `agent: opencode` with a usable OpenRouter key | `claude-credential-missing`: opencode runs, but no AI review, and an `agent:claude` label fails | degraded |
| Neither, otherwise | `auth-secret-missing` | broken |

### Docs

ADR-001 §4 is amended: it still describes the secret as required and says the
workflow does not validate credentials. `CONSUMER-SETUP.md` gets a key-only
setup, including that the pinned release must contain this change.

## Testing

- Layer 1: the check script, the workflow structure (with mutations), the report
  note, the integration findings.
- Layer 2: a no-OAuth case in `agent-implement.test.yml` and in
  `agent-review.test.yml`. The gate outputs must be **empty**: `false` would
  mean a gate ran.
