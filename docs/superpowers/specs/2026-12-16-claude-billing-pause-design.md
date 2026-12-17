# A Claude billing refusal pauses the pipeline — design

Issue: #797. Decided with the owner 2026-12-16: pause (not just "don't count"),
and the workflow-file change ships as a separate small PR after the pipeline PR.

## Problem

When Anthropic refuses a Claude run for billing, the pipeline treats it as a
broken issue: `classify-failure.sh` returns `bug`, the issue gets `ai:failed`,
the report is headed `## ai-implement run` and counts as an attempt, and the
next dispatch in the repo hits the same wall. Two shapes, both measured:

| Billing | Result JSON (fields that matter) |
|---|---|
| API key spend limit (run 48521103626, 2026-12-10) | `is_error: true`, `subtype: success`, `terminal_reason: "api_error"`, `api_error_status: 400`, `num_turns: 1`, `total_cost_usd: 0`, `result: "API Error: 400 You have reached your specified API usage limits. You will regain access on 2027-01-01 at 00:00 UTC."` |
| Subscription org spend limit (run 49761438946, 2026-12-16) | `is_error: true`, `subtype: success`, `terminal_reason: "api_error"`, `api_error_status: 429`, `num_turns: 16`, `total_cost_usd: 0.58`, `result: "You've hit your org's monthly spend limit · ask your admin to raise it at claude.ai/admin-settings/usage · your weekly limit resets Dec 18, 8am (UTC)"` |

Why `bug`: the only billing branch is OpenRouter's (`provider_refused_payment`
requires `api_error_host == openrouter.ai`, `scripts/classify-failure.sh:76-79`),
and the `rate_limit` text regex (`:151`) matches neither result text.
game-rhyflitzer #1165 / #1417 (2026-12-08) showed the API-key shape too.

## Decision

A new **pause class `claude_billing`**, handled exactly like `out_of_credits`
(#517): one alarm issue, one ntfy push, no retry, no attempt counted, no
`ai:failed`, dispatches gated until the operator closes the alarm and runs
`scripts/pipeline-resume.sh`.

Problem 1 of #797 (billing failures count as attempts) needs no change to
`check-attempt-cap.sh`: a pause-class report is headed `## ai-implement paused`
(`scripts/post-run-report.sh:456-457`), which the cap does not count
(`tests/run-pipeline-alarm-tests.sh`, section "check-attempt-cap — a paused
report is neither attempt nor non-start").

## Classification rule

`claude_billing` when **all** hold:

1. the run failed (`is_error == true` or an `error_*` subtype — the existing
   success guard runs first);
2. `terminal_reason == "api_error"` — a field the Claude CLI/SDK writes, not
   message text an issue author or tool output can supply;
3. `api_error_host` is **not** `openrouter.ai` (the OpenRouter path keeps its
   own budget-confirmed rule);
4. `api_error_status` is `400`, `402` or `429`;
5. `result` matches the billing phrases, case-insensitive:
   `usage limits?|spend limit|credit balance is too low|hit your .{0,40}limit|usage limit reached`.

Structural gate (2–4) **and** text (5): neither alone pauses a repo. The text
alone is forgeable (#521); the status alone is ambiguous (a plain 429 is a
rate limit, a 400 can be a bad request). The branch sits after the
`error_agent_cut_off` / `error_agent_timeout` / OpenRouter branches and
**before** `model_not_found`, `rate_limit` and `api_auth`.

A result without `terminal_reason` (older CLI, opencode) never reaches the
branch — unchanged behaviour.

## Alarm text

`pause-reasons.sh` row:

- class / reason id: `claude_billing`
- title: `Claude API spend limit / usage limit reached`
- hint: `Raise the limit (subscription: https://claude.ai/admin-settings/usage; API key: the Anthropic Console limits page) or wait for the reset the error names, then resume.`

## Workflow wiring (separate PR, not the pipeline's)

`agent-implement.yml` hard-codes the pause list in two places (the "Raise
pipeline alarm" `if:` at `:1481` and the judge's warning at `:1663`). The
implement run's App token cannot push workflow files here
(`app-token-workflows-write` is not set). So:

- **Pipeline PR:** `classify-failure.sh` additionally emits `pause=true|false`
  (via `is_pause_class`) on stdout and to `GITHUB_OUTPUT`.
- **Follow-up PR (operator, in session, after the pipeline PR merges):** both
  places read `steps.classify_failure.outputs.pause == 'true'` instead of the
  hard-coded list; the class list in the `failure-class` output description
  gains `claude_billing`. After that, a new pause class needs no workflow edit.

Between the two merges a `claude_billing` run reports as paused (not counted)
but raises no alarm, and the judge prints `::error`. Acceptable: the window is
one PR.

## Goals

- Both measured shapes classify `claude_billing`; neither counts as an attempt.
- `retry-policy.sh` stops on `claude_billing`.
- `pause-reasons.sh` knows the class; `pipeline-pause.sh` needs no change.
- `docs/ALARMS.md` and `docs/CONSUMER-SETUP.md` §3b name the new class.

## Non-goals

- Changing `check-attempt-cap.sh`'s non-start rule (#797's proposed "≤1 turn and
  $0.00"): the pause class already keeps both shapes out of the count.
- Auto-resume when the limit resets — resume stays manual (#517).
- Neutralising the already-counted reports on #738 / #694 — a manual operator
  step.
- The autopilot CLI wrapper's `USAGE_LIMIT_RE` (`scripts/lib/agent-cmd-enrich.sh:70`)
  does not match "hit your org's monthly spend limit" either; out of scope here,
  noted for a separate issue.
- Azure DevOps (`implement-azdo.sh`) — its own classifier path.

## Approaches

1. **New pause class + `pause` output, workflow PR separate (chosen).**
2. Reuse `out_of_credits` — rejected: its alarm text and `pipeline-health.yml`'s
   "key healthy again" comment are OpenRouter-specific and would tell the
   operator to resume while the Claude limit still holds.
3. Let the pipeline edit the workflow (`app-token-workflows-write: true`) —
   rejected by the owner: widens the App token permanently for a two-line edit.
