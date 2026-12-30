#!/usr/bin/env bash
#
# classify-failure.sh — Read a Claude run's result.json and classify the
# outcome into a retry-policy bucket. Mirrors the pattern from
# classify-task.sh (heuristic now; a Haiku classifier is a future swap-in).
#
# Required environment variables:
#   RESULT_FILE  Path to result.json from the Claude run.
#
# Optional environment variables:
#   OPENROUTER_API_KEY  Lets the classifier confirm a provider refusal
#                       against the budget's own state
#                       (check-openrouter-budget.sh). Unset means "not
#                       confirmed": never out_of_credits.
#
# Output (stdout two lines; the same keys to GITHUB_OUTPUT when set):
#   class=success | out_of_credits | claude_billing | model_not_found |
#         permission_rejected | rate_limit | api_auth | transient |
#         task_failure | agent_timeout | token_expired |
#         agent_stopped_early | bug
#   pause=true | false   — true exactly for a pause class
#                          (scripts/lib/pause-reasons.sh), so a caller does not
#                          hard-code the pause list (#797)
#
#   - success      → no retry, post-run-report handles it
#   - out_of_credits → the provider refused its OWN call AND the budget check
#                    confirms it: a 402 when it reads exhausted or warn (key
#                    limit or account balance), a 403 only when it reads
#                    exhausted — pauses the whole pipeline
#                    (scripts/lib/pause-reasons.sh), no retry
#   - claude_billing → Anthropic refused the call for billing: an API key's
#                    spend limit, or a subscription's spend / usage limit
#                    (#797) — pauses the whole pipeline, no retry
#   - model_not_found → the model id is not on OpenRouter's list — operator
#                    fixes the id; no retry, not an attempt, one ntfy push
#   - permission_rejected → opencode asked for a permission a headless run
#                    cannot grant and the rejected ask ended the session (#525)
#                    — the injected permission config misses a key, so no retry
#                    can succeed; not an attempt, no pause, no alert
#   - rate_limit   → 429 / quota exceeded, a provider 402 the budget check
#                    did not confirm, or a 402 with no provider host whose text
#                    does not read as a billing exhaustion (#168) — retry
#                    after delay
#   - api_auth     → 401 / invalid token, or a provider 403 the budget check
#                    did not confirm (a low budget does not) — operator
#                    intervention, no retry
#   - transient    → 5xx / network / timeout, or an opencode run cut off after
#                    a tool-calls step (#558) — retry with exponential backoff
#   - task_failure → max-turns or similar Claude-side failure — at most one retry
#   - agent_timeout → no retry: the agent step hit its wall-clock cap (#567)
#   - token_expired → the pipeline App token expired mid-run and the agent
#                    stopped at the refused push (#974) — one retry, because
#                    the redispatch mints a fresh token
#   - agent_stopped_early → no retry: the agent ended its turn to wait for a
#                    command, which ends a headless session (#775)
#   - bug          → unclassified is_error=true — no retry, ping operator
#
# Exit codes:
#   0   classification produced (regardless of class)
#   2   RESULT_FILE unset
#   64  RESULT_FILE unreadable
#   65  RESULT_FILE not valid JSON
set -euo pipefail
IFS=$'\n\t'

_CF_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ -z "${RESULT_FILE:-}" ]]; then
  printf 'error: RESULT_FILE must be set\n' >&2
  exit 2
fi
[[ -r "$RESULT_FILE" ]] || { printf 'error: RESULT_FILE not readable: %s\n' "$RESULT_FILE" >&2; exit 64; }
jq -e . "$RESULT_FILE" >/dev/null 2>&1 || { printf 'error: RESULT_FILE not valid JSON\n' >&2; exit 65; }

is_error="$(jq -r '.is_error // false' "$RESULT_FILE")"
subtype="$(jq -r '.subtype // ""' "$RESULT_FILE")"
result_text="$(jq -r '.result // ""' "$RESULT_FILE")"
# The PROVIDER-CALL EVIDENCE, kept apart from every text channel: the HTTP
# status and the request host of the provider's own failed call, lifted by
# adapt-opencode-result.sh from opencode's `APIError` event. No message text is
# read for out_of_credits — `.result` and `.api_error` both carry words an
# issue author or a tool output can put there, and a pause stops the whole
# repo (#521).
api_status="$(jq -r '.api_error_status // ""' "$RESULT_FILE")"
api_host="$(jq -r '.api_error_host // ""' "$RESULT_FILE")"
# Why the run ended, as the Claude CLI reports it — `api_error` means the call
# itself was refused, which no agent text can claim (#797).
terminal_reason="$(jq -r '.terminal_reason // ""' "$RESULT_FILE")"
# A constant, not derived from OPENROUTER_API_BASE: an env-derived allowlist is
# one more thing to get wrong, and no consumer sets another base (spec A10).
PROVIDER_HOST='openrouter.ai'
num_turns="$(jq -r '.num_turns // ""' "$RESULT_FILE")"

# provider_refused_payment — the provider's own call came back 402 or 403.
# OpenRouter reports an empty balance as 402 and a monthly key limit as 403.
provider_refused_payment() {
  [[ "$api_host" == "$PROVIDER_HOST" ]] || return 1
  [[ "$api_status" == "402" || "$api_status" == "403" ]]
}

# budget_confirms_refusal — the budget's own state backs the refusal
# (#521). One run's error is a claim; this is the check no run can reach.
#   402 → check-openrouter-budget.sh reads `exhausted` or `warn`, on the key
#         limit or the account balance: a forged 402 can only pause a repo
#         whose money is in fact nearly gone.
#   403 → it reads `exhausted`: the key limit is used up (only the key can
#         read `exhausted`). A moderation 403 in a low repo is not a pause.
# Fail safe: no key, an unreadable API, `ok` and `unknown` are all "not
# confirmed". GITHUB_OUTPUT is blanked so the budget script's outputs do not
# become this step's outputs.
budget_confirms_refusal() {
  [[ -n "${OPENROUTER_API_KEY:-}" ]] || return 1
  local verdict
  verdict="$(GITHUB_OUTPUT='' bash "$_CF_HERE/check-openrouter-budget.sh" 2>/dev/null \
    | sed -n 's/^verdict=//p' | head -1)" || return 1
  [[ "$verdict" == "exhausted" ]] && return 0
  [[ "$api_status" == "402" && "$verdict" == "warn" ]]
}

# claude_refused_billing — Anthropic refused the call because the account is
# out of budget: an API key past its spend limit (400), a subscription past its
# monthly spend or weekly usage limit (429), or an empty credit balance (402).
#
# Two gates, and both are needed (#521). The STRUCTURAL one — a terminal
# `api_error` with a billing-shaped status, from a call that is not the
# OpenRouter one `provider_refused_payment` already owns — is what an issue
# body or a tool output cannot forge, because only the CLI writes it. The TEXT
# one is what separates billing from the other refusals that share those codes:
# a plain 429 rate limit has the same shape and must stay retryable. Unlike
# out_of_credits there is no budget API to confirm against — Anthropic exposes
# no spend endpoint — so the text carries the distinction the status cannot.
claude_refused_billing() {
  [[ "$terminal_reason" == "api_error" ]] || return 1
  [[ "$api_host" != "$PROVIDER_HOST" ]] || return 1
  [[ "$api_status" == "400" || "$api_status" == "402" || "$api_status" == "429" ]] || return 1
  reads_as_billing_exhaustion
}

# reads_as_billing_exhaustion — the result text names an account out of budget.
# TEXT, so never evidence on its own: it is claude_refused_billing's second gate
# above, and it is also what keeps the host-less 402 branch below from quietly
# retrying a billing refusal whose structural gate did not fire (#168).
reads_as_billing_exhaustion() {
  grep -qiE 'usage limits?|spend limit|credit balance is too low|hit your .{0,40}limit|usage limit reached' <<< "$result_text"
}

# A terminal `subtype` of error_* is authoritative even when is_error is false:
# the CLI reports `error_max_turns` with `"is_error": false`, so keying off
# is_error alone buckets a turn-budget exhaustion as a success and no retry is
# ever offered. Mirrors the same guard in post-run-report.sh. An error_* subtype
# the regexes below don't recognise falls through to `bug` — operator attention,
# which is the right default for an outcome we cannot name.
if [[ "$is_error" != "true" && "$subtype" != error_* ]]; then
  class=success
elif [[ "$subtype" == "error_permission_rejected" ]]; then
  # opencode asked for a permission a headless run cannot grant, the ask was
  # rejected, and the session ended (#525). Keyed on the structural subtype
  # adapt-opencode-result.sh derives from opencode-written channels only, never
  # on result text (#521). Placed BEFORE error_agent_cut_off, whose stream shape
  # this one shares: as `transient` it bought three retries that each died the
  # same way. Not a pause and not a verdict on the issue — the injected
  # permission config is missing a key, which is an operator fix.
  class=permission_rejected
elif [[ "$subtype" == "error_agent_cut_off" ]]; then
  # opencode stopped after a tool-calls step, before the model answered
  # (#558). adapt-opencode-result.sh emits this subtype only for a stream with
  # no error event, so there is no provider evidence for the branches below to
  # weigh. Keyed on the structural subtype, never on result text (#521). A
  # hiccup, not a verdict on the issue: retry within the transient cap.
  class=transient
elif [[ "$subtype" == "error_agent_timeout" ]]; then
  # The agent step used its whole wall-clock cap (#567). detect-agent-timeout.sh
  # writes this subtype in the gate from trusted inputs only. Not retried: a
  # retry is a second full-length run that starts from the issue, while the
  # first run's work already sits on the PR.
  class=agent_timeout
elif [[ "$subtype" == "error_token_expired" ]]; then
  # The pipeline App token expired mid-run and the agent stopped at the refused
  # push instead of hunting for another credential (#974). The run itself ends
  # cleanly, so the subtype is detect-token-expiry.sh's work — this branch only
  # has to agree with it. Retried, unlike the operator-intervention classes: the
  # credential is the pipeline's own and a redispatch mints a fresh one, so one
  # more run is the whole fix available until #974 Part B keeps the token alive.
  class=token_expired
elif [[ "$subtype" == "error_agent_stopped_early" ]]; then
  # The agent ended its turn to wait for a command (#775). The subtype is
  # detect-stopped-early.sh's work. Placed before the text branches: the message
  # usually carries test counts, which they could read as an HTTP status.
  class=agent_stopped_early
elif provider_refused_payment && ! budget_confirms_refusal; then
  # The provider refused its own call, but the budget does not confirm it.
  # Matched BEFORE rate_limit and api_auth, which would otherwise claim these
  # by their text. A 402 is a temporary refusal and retries, as before #517
  # (#514); a real exhaustion is confirmed by the check on the next run. A 403
  # — also one in a repo whose budget only reads low — keeps the pre-#517
  # behaviour: no retry, operator ping (#521).
  if [[ "$api_status" == "402" ]]; then
    class=rate_limit
  else
    class=api_auth
  fi
elif provider_refused_payment; then
  # Evidence AND confirmation: the provider refused its own call and the
  # budget backs it (a 402: exhausted or low; a 403: exhausted). The money
  # ran out (or nearly), so every
  # dispatch in the repo fails the same way until an operator tops up — a
  # pipeline pause, not a per-issue failure (#517, #521). The budget check ran
  # once, in the branch above.
  class=out_of_credits
elif claude_refused_billing; then
  # Anthropic refused the call for billing (#797). Matched AFTER the
  # out_of_credits branches, which own the OpenRouter host, and BEFORE
  # rate_limit and api_auth, whose text rules would otherwise claim the 429 and
  # 402 shapes. Every dispatch in the repo fails the same way until the limit
  # is raised or resets, so it pauses the pipeline rather than failing one
  # issue — and, as a pause class, never counts as an attempt.
  class=claude_billing
elif [[ "$api_status" == "402" && -z "$api_host" ]] && ! reads_as_billing_exhaustion; then
  # A 402 whose request host is unknown (#168): from opencode's log, or a
  # stdout APIError without metadata.url. Not evidence enough to pause (only
  # an openrouter.ai host is), but a payment refusal, not a bug — retry.
  #
  # Text that reads as a billing exhaustion is deliberately NOT claimed here:
  # claude_refused_billing above needs a terminal `api_error` to make that a
  # pause, and a 402 that carries "credit balance is too low" without one is an
  # account an operator has to top up. It keeps its pre-#168 bucket (`bug`) —
  # no retry, operator ping — rather than retrying to the rate_limit cap with
  # nobody told.
  class=rate_limit
elif [[ "$num_turns" == "0" ]] && grep -qiE 'model not found|ProviderModelNotFoundError' <<< "$result_text"; then
  # The model id is not one OpenRouter lists (check-opencode-model.sh's
  # preflight event), or opencode itself could not resolve it. A configuration
  # error on the workflow input or the issue's `model:` label — no retry can
  # fix it and it is not a verdict on the issue (#518, replacing the
  # `transient` bucket from #439: the pipeline now declares the model to
  # opencode, so the catalog miss that bucket retried cannot occur).
  # Matched BEFORE rate_limit, api_auth and transient: those match bare digit
  # runs and this message carries the model id — `mistral-small-2503` contains
  # `503`. The 0-turn guard keeps a mid-run model error in `bug`. The #164
  # missing-key preflight says nothing about a model not being found, so it
  # still reaches api_auth.
  class=model_not_found
elif grep -qiE 'rate.?limit|"?429"?|too many requests|quota.?exceed' <<< "$result_text"; then
  class=rate_limit
elif grep -qiE '"?401"?|"?403"?|invalid.bearer|authentication.error|unauthorized|invalid.api.key|forbidden|api.key.is.not.set' <<< "$result_text"; then
  # `403` / `forbidden` / `invalid api key` cover OpenRouter auth-fail
  # variants alongside Claude's `401` / `invalid bearer`;
  # `api.key.is.not.set` catches the missing-secret preflight (#164) —
  # an unset key is operator intervention, same as a rejected one.
  class=api_auth
elif grep -qiE '"?5[0-9]{2}"?|service.unavailable|timeout|econn|network|upstream.error|provider.error' <<< "$result_text"; then
  # `upstream.error` / `provider.error` cover OpenRouter's pass-through
  # failures from the underlying model provider.
  class=transient
elif [[ "$subtype" == "error_max_turns" ]]; then
  class=task_failure
else
  class=bug
fi

# shellcheck source=scripts/lib/pause-reasons.sh
source "$_CF_HERE/lib/pause-reasons.sh"
if is_pause_class "$class"; then pause=true; else pause=false; fi

printf 'class=%s\n' "$class"
printf 'pause=%s\n' "$pause"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'class=%s\n' "$class" >> "$GITHUB_OUTPUT"
  printf 'pause=%s\n' "$pause" >> "$GITHUB_OUTPUT"
fi
