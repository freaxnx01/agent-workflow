# OpenRouter 402 seen only in opencode's log reaches the canonical result — design

Issue: #168. Enriched headless (quick mode), 2026-12-18. No owner decisions
were taken live. Every call below is an assumption, listed in the issue body
with a confidence marker.

## What changed since the issue was filed (2026-07-26)

#517 and #521 rebuilt credit handling on structural evidence:

- `adapt-opencode-result.sh` lifts `api_error_status` / `api_error_host` from the
  first `APIError` event on opencode's stdout stream.
- `classify-failure.sh` buckets a 402 from `openrouter.ai` as `out_of_credits` (a
  pause, `counts:false`) when `check-openrouter-budget.sh` confirms the budget is
  low. Without that confirmation it buckets as `rate_limit`.
- The `insufficient.credits` text rule the issue cites is gone on purpose. #521
  stopped classifying credits from text, because an issue body or a tool output
  can put any words into the result.

The 2026-09-18 comment's case (a 402 `APIError` **on stdout**, on opencode
1.15.13) is now handled end to end. Measured on game-rhyflitzer run 49879910549
(2026-12-16): its `opencode-output.json` holds an `APIError` with
`statusCode: 402` and `metadata.url: https://openrouter.ai/api/v1/chat/completions`.
The adapter yields `api_error_status: 402, api_error_host: openrouter.ai`, and the
run report reads "paused: OpenRouter key limit / credits exhausted",
`"class":"out_of_credits","counts":false`.

## What is still open

The issue's original shape: **a 402 that appears only in `opencode-output.log`**
(stderr, `--print-logs`) and never as an `error` event on stdout. The adapter
never reads the log, so such a run looks like a success. With no PR it is then
reported as "run completed but no PR was opened".

Whether opencode 1.15.13 still drops a main-model 402 from stdout is unknown.
The one 402 sample we have reached stdout. So this fix is a defensive net, kept
small.

## Log format (measured, opencode 1.15.13, three runs 2026-12-16)

A provider call failure is one `ERROR` line:

```text
ERROR 2026-12-16T19:15:24 +278ms service=llm providerID=openrouter modelID=z-ai/glm-5.2 session.id=ses_… small=false agent=build mode=primary error={"error":{"name":"AI_APICallError","url":"https://openrouter.ai/api/v1/chat/completions","statusCode":402,"isRetryable":false,…}} stack=…
```

- `small=true agent=title` marks the sidecar title generator on
  `anthropic/claude-haiku-4.5`. `small=false agent=build` marks the main model.
- The JSON after `error=` parses with `jq`. Text follows it on the same line
  (` stack=…`), so read only the first JSON value. The line can be ~700 KB long,
  because it embeds `requestBodyValues` (the whole prompt).
- **The log is forgeable.** `service=permission` lines log agent-authored bash
  commands raw, newlines included (e.g. a heredoc `gh pr create --body "$(cat <<'EOF' …`).
  An agent steered by an issue body can therefore start a line with a fake
  `ERROR … service=llm …`.

## Design

### Adapter (`scripts/adapt-opencode-result.sh`)

- New optional input `LOG_FILE`. It defaults to the `.log` sibling of
  `EXECUTION_FILE` (`${EXECUTION_FILE%.json}.log`). The workflow already writes
  both files side by side in `RUNNER_TEMP`, so `agent-implement.yml` stays
  untouched. A missing or unreadable log means no log evidence; it is never an
  error.
- The log is consulted **only** when the stdout stream has no `error` event and
  was not cut off (`$cut`). Stdout evidence always wins.
- **Log evidence** is the first line where all of these hold:
  - it starts with `ERROR ` and carries ` service=llm `, ` providerID=openrouter `
    and ` small=false `;
  - its `modelID=` equals `MODEL` (with any `openrouter/` prefix stripped);
  - the first JSON value after ` error=` has `.error.statusCode == 402`.

  Sidecar calls (`small=true`, e.g. the title agent) are ignored. A refused title
  call does not stop the main model, so counting it would misreport a run that
  genuinely succeeded (AC4).
- When log evidence is found, the result becomes:
  - `is_error: true`, `subtype: "error_during_execution"`;
  - `api_error_status: 402`, `api_error_host: ""`. The host is **never** taken
    from the log, so log evidence can never reach `out_of_credits` or pause the
    repo;
  - `result` and `api_error`: a fixed sentence, with nothing copied from the
    log: `OpenRouter refused the main model call with HTTP 402 (insufficient
    credits or key limit) — found in opencode's log, not on its event stream.
    Top up credits or raise the key limit. Model: <MODEL>`.
  - Usage, cost, turns and duration are aggregated from the stream as today.
- No new result keys, so `export-result-output.sh` and `import-result-output.sh`
  are unchanged.

### Classifier (`scripts/classify-failure.sh`)

- New branch, after `claude_refused_billing` and before `model_not_found`: if
  `api_error_status == 402` and `api_error_host` is empty, the class is
  `rate_limit` (retry after delay, as for an unconfirmed provider 402). This
  also covers the comment's shape: a stdout `APIError` 402 without
  `metadata.url`, which today falls through to `bug`.

## Approaches considered

1. **Text phrase in `result` for the classifier**, as the issue suggests. Rejected:
   it is the text-trust path #521 removed, and `insufficient.credits` is no longer
   matched at all.
2. **Record log evidence without flipping `is_error`, and act on it only when no
   PR exists.** Rejected: it needs a new allowlisted result key (export + import),
   `PR_PRESENT` wired into the classifier step (which runs before `find_pr`), and
   a `post-run-report.sh` branch. That is a large spread for a defensive net. It
   also fails AC1 (`is_error: true`).
3. **Picked: main-model-only log scan in the adapter, structural status without
   a host, plus one classifier branch.** Smallest change that meets all four
   ACs. It keeps salvage working on real successes because sidecar 402s are
   ignored.

## Acceptance criteria (rebased on #517/#521)

- A run whose only failure signal is a main-model 402 in the opencode log gives
  a canonical result with `is_error: true`, `api_error_status: 402`, an empty
  `api_error_host`, and a `result` naming the credit/limit problem.
- That result classifies as `rate_limit` — not `bug`, not `out_of_credits`, and
  not a bare "no PR was opened".
- A 402 on the stdout stream is unchanged: from `openrouter.ai` it is
  `out_of_credits` when the budget confirms it, `rate_limit` otherwise. A new
  regression fixture is trimmed from run 49879910549.
- A stdout `APIError` 402 without a URL classifies as `rate_limit`.
- A run with a sidecar-only (`small=true`) 402 in the log and a clean stream
  stays `success`. So does a run whose log has a 402 for a different `modelID`,
  and a run with no log file at all.
- Layer-1 fixtures cover each case. Existing fixtures and tests pass unchanged.

## Amended in review (2026-12-18)

Three points the automated review of the implementation raised, and what the
code does now — this section overrides the shapes above where they differ.

1. **The run is graded against the PR it already pushed.** A main-model 402
   lands mid-run, and an agent opens its draft PR early, so the refusal commonly
   hits a run whose work is on a PR. The subtype is therefore
   `error_provider_payment_required`, not `error_during_execution`: the gate's
   PR lookup runs on it (one more boolean output, `provider-payment-refused`,
   alongside `#567`'s `timed-out`) and `post-run-report.sh` grades an existing
   PR `ai:partial` instead of reporting "no PR was opened" over it. This is the
   `error_agent_timeout` carve-out (#567), reached for the same reason. The
   class is unchanged (`rate_limit`), so the retry policy is as designed.
   This makes the fix touch `agent-implement.yml` after all, against the
   non-goal below.
2. **The classifier branch no longer claims a billing exhaustion.** A host-less
   402 whose result text reads as one ("credit balance is too low", "spend
   limit") keeps its pre-#168 bucket, `bug` — no retry, operator ping. A pause
   needs `claude_refused_billing`'s structural gate (a terminal `api_error`);
   without it the account still needs a human, and retrying to the `rate_limit`
   cap would spend the issue's attempts before anyone is told.
3. **The log format's provenance is in the adapter header**, next to the
   stdout format's `opencode-ai@1.15.13` note, pointing back at §Log format
   above. `modelID=` is matched exactly but may end the line — it is the one
   token the measured shape puts no guaranteed text after.

## Non-goals

- Exempting an unconfirmed 402 (`rate_limit`) from `MAX_ATTEMPTS`, as the
  2026-09-18 comment asks. A budget-confirmed 402 is already a pause with
  `counts:false`. Changing attempt accounting touches `check-attempt-cap.sh` and
  the report contract, so it is a follow-up.
- Parsing `retry-after` / `isRetryable` into retry timing.
- Any workflow-file change.
