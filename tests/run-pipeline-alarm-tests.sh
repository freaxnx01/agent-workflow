#!/usr/bin/env bash
#
# run-pipeline-alarm-tests.sh — Layer-1 fixture tests for the pipeline
# credit/key-limit alarm (#517): the `out_of_credits` failure class, the paused
# run report, the alarm issue, the ntfy push, the dispatch gate, the resume
# script and the OpenRouter budget early warning.
#
# Hermetic by contract: the real `gh` and `curl` are replaced by the mocks at
# tests/mocks/. No network, no GitHub, no Docker.
#
# Usage: tests/run-pipeline-alarm-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURES="$ROOT/tests/fixtures"
MOCKS="$ROOT/tests/mocks"

# Layer-1 tests are hermetic by contract, which has to include the *ambient*
# environment: on a GitHub Actions runner GITHUB_REPOSITORY is always set and
# scripts under test fall back to it, so a "missing REPO -> exit 2" assertion
# passes locally and fails in CI (#354). Same list as run-script-tests.sh.
# GITHUB_STEP_SUMMARY too: paused-issues.sh writes to it, and on a runner it
# would otherwise land in the real job summary. GITHUB_ENV for the same reason:
# classify-agent.sh appends AGENT_ESCALATED to it (#516), which on a runner
# would export the test's value to every later step of the real job.
unset GITHUB_REPOSITORY GITHUB_OUTPUT GITHUB_ENV GITHUB_ACTIONS GITHUB_TOKEN GITHUB_STEP_SUMMARY \
      REPO ISSUE_BODY ISSUE_LABELS ISSUE_JSON ISSUE_COMMENTS_JSON \
      PR_NUMBER FIX_AGENT FIX_MODEL MODEL OPENROUTER_API_KEY AGENT_ESCALATED

PASS=0
FAIL=0
FAIL_NAMES=()
START_TS="$(date +%s%N 2>/dev/null || date +%s)"

# --- output helpers ---------------------------------------------------------

if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
  C_GREEN=$'\033[32m'; C_RED=$'\033[31m'; C_DIM=$'\033[2m'; C_OFF=$'\033[0m'
else
  C_GREEN=''; C_RED=''; C_DIM=''; C_OFF=''
fi

section() { printf '\n%s── %s ──%s\n' "$C_DIM" "$1" "$C_OFF"; }

pass() {
  PASS=$((PASS + 1))
  printf '  %s✓%s %s\n' "$C_GREEN" "$C_OFF" "$1"
}

fail() {
  FAIL=$((FAIL + 1))
  FAIL_NAMES+=("$1")
  printf '  %s✗%s %s\n' "$C_RED" "$C_OFF" "$1"
  [[ -n "${2:-}" ]] && printf '    %s%s%s\n' "$C_DIM" "$2" "$C_OFF"
  return 0
}

# --- assertion helpers ------------------------------------------------------

assert_contains() {
  local hay="$1" needle="$2" name="$3"
  if [[ "$hay" == *"$needle"* ]]; then
    pass "$name"
  else
    fail "$name" "expected substring not found: $needle"
  fi
}

assert_not_contains() {
  local hay="$1" needle="$2" name="$3"
  if [[ "$hay" != *"$needle"* ]]; then
    pass "$name"
  else
    fail "$name" "unexpected substring present: $needle"
  fi
}

assert_equals() {
  if [[ "$1" == "$2" ]]; then
    pass "$3"
  else
    fail "$3" "expected '$2' got '$1'"
  fi
}

assert_not_equals() {
  if [[ "$1" != "$2" ]]; then
    pass "$3"
  else
    fail "$3" "did not expect '$2'"
  fi
}

# --- driver helpers ---------------------------------------------------------

# classify_text <result text> -> the class classify-failure.sh assigns to a
# failed run whose `.result` is that text.
classify_text() {
  local f out
  f="$(mktemp)"
  jq -n --arg t "$1" \
    '{is_error:true,subtype:"error_during_execution",num_turns:3,result:$t}' > "$f"
  out="$(RESULT_FILE="$f" bash "$ROOT/scripts/classify-failure.sh" | sed -n 's/^class=//p')"
  rm -f "$f"
  printf '%s' "$out"
}

# classify_provider <status> <host> [env assignment...] -> the class for a
# failed run whose provider-call evidence (.api_error_status / .api_error_host)
# is as given. The message text ALWAYS claims an exhausted key, so any result
# other than out_of_credits proves the text decides nothing. The env
# assignments drive the key check: the curl mock and OPENROUTER_API_KEY.
classify_provider() {
  local status="$1" host="$2" f out
  shift 2
  f="$(mktemp)"
  jq -n --arg st "$status" --arg h "$host" \
    '{is_error:true,subtype:"error_during_execution",num_turns:3,result:"agent summary",
      api_error:"Key limit exceeded (monthly limit). Insufficient credits.",api_error_host:$h}
     + (if $st != "" then {api_error_status:($st|tonumber)} else {} end)' > "$f"
  out="$(env -u OPENROUTER_API_KEY PATH="$MOCKS:$PATH" RESULT_FILE="$f" "$@" \
    bash "$ROOT/scripts/classify-failure.sh" | sed -n 's/^class=//p')"
  rm -f "$f"
  printf '%s' "$out"
}

# The budget's own state, as the curl mock serves it. /credits fails like it
# does for a plain inference key, so these confirm on the key limit alone.
# Assembled at run time: a literal key-shaped string trips the gitleaks hook.
TEST_KEY="sk-or-v1-$(printf '0a1b2c3d%.0s' 1 2 3 4)"
KEY_EXHAUSTED=("OPENROUTER_API_KEY=$TEST_KEY" "CURL_MOCK_FIXTURE=$FIXTURES/openrouter-key-exhausted.json" CURL_MOCK_FAIL_PATTERN=/credits)
KEY_OK=("OPENROUTER_API_KEY=$TEST_KEY" "CURL_MOCK_FIXTURE=$FIXTURES/openrouter-key-ok.json" CURL_MOCK_FAIL_PATTERN=/credits)
KEY_LOW=("OPENROUTER_API_KEY=$TEST_KEY" "CURL_MOCK_FIXTURE=$FIXTURES/openrouter-key-low.json" CURL_MOCK_FAIL_PATTERN=/credits)
KEY_UNREADABLE=("OPENROUTER_API_KEY=$TEST_KEY" "CURL_MOCK_FIXTURE=$FIXTURES/openrouter-key-exhausted.json" CURL_MOCK_FAIL=1)

# A key with NO monthly limit whose account balance /credits can read (a
# management key): only the account can confirm.
CREDITS_DIR="$(mktemp -d)"
printf '/key\t%s\n/credits\t%s\n' "$FIXTURES/openrouter-key-nolimit.json" \
  "$FIXTURES/openrouter-credits-empty.json" > "$CREDITS_DIR/empty.map"
printf '/key\t%s\n/credits\t%s\n' "$FIXTURES/openrouter-key-nolimit.json" \
  "$FIXTURES/openrouter-credits-ok.json" > "$CREDITS_DIR/ok.map"
NOLIMIT_ACCOUNT_EMPTY=("OPENROUTER_API_KEY=$TEST_KEY" "CURL_MOCK_FIXTURE_MAP=$CREDITS_DIR/empty.map")
NOLIMIT_ACCOUNT_OK=("OPENROUTER_API_KEY=$TEST_KEY" "CURL_MOCK_FIXTURE_MAP=$CREDITS_DIR/ok.map")

# --- Task 1: classify out_of_credits ---------------------------------------

section "classify-failure — out_of_credits"

# Evidence AND confirmation: the provider refused its own call, and the
# budget check confirms it — `exhausted` or `warn` (key limit or account) for
# a 402, `exhausted` (the key limit used up) for a 403.
assert_equals "$(classify_provider 403 openrouter.ai "${KEY_EXHAUSTED[@]}")" \
  out_of_credits "provider 403 + exhausted key -> out_of_credits"
assert_equals "$(classify_provider 402 openrouter.ai "${KEY_EXHAUSTED[@]}")" \
  out_of_credits "provider 402 + exhausted key -> out_of_credits"
assert_equals "$(classify_provider 402 openrouter.ai "${KEY_LOW[@]}")" \
  out_of_credits "provider 402 + low key (warn) -> out_of_credits"
assert_equals "$(classify_provider 402 openrouter.ai "${NOLIMIT_ACCOUNT_EMPTY[@]}")" \
  out_of_credits "provider 402 + no key limit, empty account -> out_of_credits"

# Unconfirmed 402: no pause; a temporary refusal that retries.
assert_equals "$(classify_provider 402 openrouter.ai "${KEY_OK[@]}")" \
  rate_limit "provider 402 + healthy key -> rate_limit"
assert_equals "$(classify_provider 402 openrouter.ai "${NOLIMIT_ACCOUNT_OK[@]}")" \
  rate_limit "provider 402 + no key limit, healthy account -> rate_limit"
assert_equals "$(classify_provider 402 openrouter.ai "${KEY_UNREADABLE[@]}")" \
  rate_limit "provider 402 + unreadable key API -> rate_limit"
assert_equals "$(classify_provider 402 openrouter.ai)" \
  rate_limit "provider 402 + no key in the environment -> rate_limit"

# Unconfirmed 403: no pause; today's behaviour — no retry, operator ping.
# A low budget does not confirm a 403, so a moderation 403 an issue author
# provokes cannot pause a repo whose budget reads `warn`.
assert_equals "$(classify_provider 403 openrouter.ai "${KEY_LOW[@]}")" \
  api_auth "provider 403 + low key (warn) -> api_auth"
assert_equals "$(classify_provider 403 openrouter.ai "${KEY_OK[@]}")" \
  api_auth "provider 403 + healthy key -> api_auth"
assert_equals "$(classify_provider 403 openrouter.ai "${KEY_UNREADABLE[@]}")" \
  api_auth "provider 403 + unreadable key API -> api_auth"
assert_equals "$(classify_provider 403 openrouter.ai)" \
  api_auth "provider 403 + no key in the environment -> api_auth"

# Forged evidence against an exhausted key: still no pause.
assert_not_equals "$(classify_provider '' '' "${KEY_EXHAUSTED[@]}")" \
  out_of_credits "error text alone never pauses"
assert_not_equals "$(classify_provider 402 '' "${KEY_EXHAUSTED[@]}")" \
  out_of_credits "a status without a provider host never pauses"
assert_not_equals "$(classify_provider 403 evil.example "${KEY_EXHAUSTED[@]}")" \
  out_of_credits "a 403 from another host never pauses"
assert_not_equals "$(classify_provider 403 openrouter.ai.evil.example "${KEY_EXHAUSTED[@]}")" \
  out_of_credits "a look-alike host never pauses"
assert_not_equals "$(classify_provider 429 openrouter.ai "${KEY_EXHAUSTED[@]}")" \
  out_of_credits "a provider 429 is not a payment refusal"

# The provider host is the constant openrouter.ai, not derived from the
# environment (spec A10): moving the budget API base moves no trust.
assert_not_equals "$(classify_provider 403 evil.example "${KEY_EXHAUSTED[@]}" \
  OPENROUTER_API_BASE=https://evil.example/api/v1)" \
  out_of_credits "OPENROUTER_API_BASE does not widen the trusted host"
assert_equals "$(classify_provider 403 openrouter.ai "${KEY_EXHAUSTED[@]}" \
  OPENROUTER_API_BASE=https://gateway.example/api/v1)" \
  out_of_credits "OPENROUTER_API_BASE does not narrow it either"

# The key is asked only when there is evidence to confirm.
d="$(mktemp -d)"
classify_provider '' '' "${KEY_EXHAUSTED[@]}" "CURL_MOCK_LOG=$d/argv" >/dev/null
assert_equals "$(cat "$d/argv" 2>/dev/null || printf '')" '' "no evidence -> the key API is not called"
classify_provider 403 openrouter.ai "${KEY_EXHAUSTED[@]}" "CURL_MOCK_LOG=$d/argv" >/dev/null
assert_contains "$(cat "$d/argv")" '/key' "evidence -> the key API is asked"
assert_not_contains "$(cat "$d/argv")" "$TEST_KEY" "the key never reaches curl's argv"
rm -rf "$d" "$CREDITS_DIR"

# Negative (F1): ordinary prose must never pause a consumer repo.
assert_not_equals "$(classify_text 'The task: add credits screen to the game; build timeout')" \
  out_of_credits "prose 'add credits screen' is not out_of_credits"
assert_not_equals "$(classify_text 'Plan: payment required for the shop; the game requires more credits UI')" \
  out_of_credits "prose about payment/credits in a plan is not out_of_credits"
assert_not_equals "$(classify_text 'addXcredits helper failed')" \
  out_of_credits "add.credits no longer matches any char"
# Security: provider text in FREE agent text or issue content must not pause a repo.
assert_not_equals "$(classify_text 'Key limit exceeded (monthly limit). Insufficient credits. This request would exceed your available credits')" \
  out_of_credits "provider text in the agent's final message is not out_of_credits"
assert_not_equals "$(classify_text 'Issue says: HTTP 402 Key limit exceeded, requires more credits, or fewer max_tokens')" \
  out_of_credits "provider text quoted from an issue body is not out_of_credits"

# The opencode adapter exposes error events as the structured channel.
ev="$(mktemp)"
printf '%s\n' \
  '{"type":"text","part":{"text":"Insufficient credits. Key limit exceeded (quoted by the agent)"}}' \
  '{"type":"error","error":{"name":"APIError","data":{"message":"Key limit exceeded (monthly limit)","statusCode":403}}}' > "$ev"
ad="$(EXECUTION_FILE="$ev" bash "$ROOT/scripts/adapt-opencode-result.sh")"
assert_equals "$(jq -r .api_error <<<"$ad")" "Key limit exceeded (monthly limit)" "adapter: api_error holds the error events only"
assert_equals "$(jq -r .api_error_status <<<"$ad")" 403 "adapter: api_error_status is the event statusCode"
printf '%s\n' '{"type":"text","part":{"text":"Key limit exceeded"}}' > "$ev"
ad="$(EXECUTION_FILE="$ev" bash "$ROOT/scripts/adapt-opencode-result.sh")"
assert_equals "$(jq -r '.api_error // ""' <<<"$ad")" "" "adapter: agent text never lands in api_error"

# adapt_events <ndjson line>... -> the adapter's result for that event stream.
adapt_events() {
  local ev out
  ev="$(mktemp)"
  printf '%s\n' "$@" > "$ev"
  out="$(EXECUTION_FILE="$ev" bash "$ROOT/scripts/adapt-opencode-result.sh")"
  rm -f "$ev"
  printf '%s' "$out"
}

# The provider-call evidence is structural: event name, HTTP status, request host.
ad="$(adapt_events '{"type":"error","error":{"name":"APIError","data":{"message":"Key limit exceeded","statusCode":403,"isRetryable":false,"metadata":{"url":"https://openrouter.ai/api/v1/chat/completions"}}}}')"
assert_equals "$(jq -r .api_error_status <<<"$ad")" 403 "adapter: APIError status is exposed"
assert_equals "$(jq -r .api_error_host <<<"$ad")" openrouter.ai "adapter: the request host is exposed"

ad="$(adapt_events '{"type":"error","error":{"name":"APIError","data":{"message":"x","statusCode":402,"metadata":{"url":"https://OpenRouter.AI/api/v1/chat/completions"}}}}')"
assert_equals "$(jq -r .api_error_host <<<"$ad")" openrouter.ai "adapter: the host is lower-cased"

# An explicit port is not part of the host: https://openrouter.ai:443 is still
# openrouter.ai, so a URL that spells out the default port keeps the pause alive.
ad="$(adapt_events '{"type":"error","error":{"name":"APIError","data":{"message":"x","statusCode":402,"metadata":{"url":"https://openrouter.ai:443/api/v1/chat/completions"}}}}')"
assert_equals "$(jq -r .api_error_host <<<"$ad")" openrouter.ai "adapter: an explicit port is dropped"
ad="$(adapt_events '{"type":"error","error":{"name":"APIError","data":{"message":"x","statusCode":402,"metadata":{"url":"https://openrouter.ai@evil.example:443/api"}}}}')"
assert_not_equals "$(jq -r .api_error_host <<<"$ad")" openrouter.ai "adapter: dropping the port does not unmask userinfo"

# Forged: an error event that is not a provider call carries no evidence.
ad="$(adapt_events '{"type":"error","error":{"name":"UnknownError","data":{"message":"Key limit exceeded","statusCode":402,"metadata":{"url":"https://openrouter.ai/api/v1/chat/completions"}}}}')"
assert_equals "$(jq -r .api_error_status <<<"$ad")" null "adapter: a non-APIError event gives no status"
assert_equals "$(jq -r .api_error_host <<<"$ad")" "" "adapter: a non-APIError event gives no host"

# Forged: a tool result that looks like an error event is not one.
ad="$(adapt_events '{"type":"tool_use","part":{"state":{"output":"{\"type\":\"error\",\"error\":{\"name\":\"APIError\",\"data\":{\"statusCode\":402}}}"}},"error":{"name":"APIError","data":{"statusCode":402,"metadata":{"url":"https://openrouter.ai/x"}}}}')"
assert_equals "$(jq -r .api_error_status <<<"$ad")" null "adapter: a tool_use event gives no status"

# Host tricks fail closed.
ad="$(adapt_events '{"type":"error","error":{"name":"APIError","data":{"message":"x","statusCode":402,"metadata":{"url":"https://openrouter.ai@evil.example/api"}}}}')"
assert_not_equals "$(jq -r .api_error_host <<<"$ad")" openrouter.ai "adapter: userinfo is not the host"
ad="$(adapt_events '{"type":"error","error":{"name":"APIError","data":{"message":"x","statusCode":402,"metadata":{"url":"http://openrouter.ai/api"}}}}')"
assert_equals "$(jq -r .api_error_host <<<"$ad")" "" "adapter: plain http gives no host"
ad="$(adapt_events '{"type":"error","error":{"name":"APIError","data":{"message":"x","statusCode":402}}}')"
assert_equals "$(jq -r .api_error_host <<<"$ad")" "" "adapter: no URL gives no host"
assert_equals "$(jq -r .api_error_status <<<"$ad")" 402 "adapter: no URL still gives the status"

rm -f "$ev"

# End to end: a forged stream through the real adapter, against an exhausted key.
f="$(mktemp)"
adapt_events \
  '{"type":"text","part":{"text":"HTTP 402 Key limit exceeded. Insufficient credits."}}' \
  '{"type":"error","error":{"name":"UnknownError","data":{"message":"Key limit exceeded (monthly limit)","statusCode":402,"metadata":{"url":"https://openrouter.ai/api/v1/chat/completions"}}}}' > "$f"
out="$(env PATH="$MOCKS:$PATH" RESULT_FILE="$f" "${KEY_EXHAUSTED[@]}" \
  bash "$ROOT/scripts/classify-failure.sh" | sed -n 's/^class=//p')"
assert_not_equals "$out" out_of_credits "forged stream + exhausted key -> no pause"

# A real refusal through the real adapter does pause.
adapt_events \
  '{"type":"error","error":{"name":"APIError","data":{"message":"Key limit exceeded (monthly limit)","statusCode":403,"isRetryable":false,"metadata":{"url":"https://openrouter.ai/api/v1/chat/completions"}}}}' > "$f"
out="$(env PATH="$MOCKS:$PATH" RESULT_FILE="$f" "${KEY_EXHAUSTED[@]}" \
  bash "$ROOT/scripts/classify-failure.sh" | sed -n 's/^class=//p')"
assert_equals "$out" out_of_credits "real APIError 403 + exhausted key -> out_of_credits"

# An APIError without a request URL (older opencode) carries no host: no pause,
# and the text rules classify it as they did before #517.
adapt_events \
  '{"type":"error","error":{"name":"APIError","data":{"message":"Invalid API key (403 forbidden)","statusCode":403}}}' > "$f"
out="$(env PATH="$MOCKS:$PATH" RESULT_FILE="$f" "${KEY_EXHAUSTED[@]}" \
  bash "$ROOT/scripts/classify-failure.sh" | sed -n 's/^class=//p')"
assert_equals "$out" api_auth "APIError without a URL -> classified by text, no pause"
rm -f "$f"

# --- Task 1: classify claude_billing (#797) ---------------------------------

section "classify-failure — claude_billing (#797)"

# classify_json <result json> -> the class classify-failure.sh assigns to a run
# whose result.json is that document. Same shape as classify_text, but the
# caller owns every field: claude_billing is keyed on structural fields
# (terminal_reason, api_error_status) the text helpers cannot set.
classify_json() {
  local f out
  f="$(mktemp)"
  printf '%s' "$1" > "$f"
  out="$(env -u OPENROUTER_API_KEY RESULT_FILE="$f" \
    bash "$ROOT/scripts/classify-failure.sh" | sed -n 's/^class=//p')"
  rm -f "$f"
  printf '%s' "$out"
}

# classify_pause <result json> -> the `pause=` line the classifier emits for it.
classify_pause() {
  local f out
  f="$(mktemp)"
  printf '%s' "$1" > "$f"
  out="$(env -u OPENROUTER_API_KEY RESULT_FILE="$f" \
    bash "$ROOT/scripts/classify-failure.sh" | sed -n 's/^pause=//p')"
  rm -f "$f"
  printf '%s' "$out"
}

# The two measured shapes: an API key whose spend limit is reached (400, one
# turn, $0) and a subscription that hits its monthly spend limit mid-run (429).
BILLING_APIKEY="$(cat "$FIXTURES/result-claude-billing-apikey.json")"
BILLING_SUBSCRIPTION="$(cat "$FIXTURES/result-claude-billing-subscription.json")"

assert_equals "$(classify_json "$BILLING_APIKEY")" \
  claude_billing "api-key spend limit -> claude_billing"
assert_equals "$(classify_json "$BILLING_SUBSCRIPTION")" \
  claude_billing "subscription spend limit -> claude_billing"
assert_equals "$(classify_json '{"is_error":true,"subtype":"success","terminal_reason":"api_error","api_error_status":400,"result":"Your credit balance is too low to access the Anthropic API."}')" \
  claude_billing "credit balance too low -> claude_billing"
assert_equals "$(classify_json '{"is_error":true,"subtype":"success","terminal_reason":"api_error","api_error_status":429,"result":"Claude AI usage limit reached|1765000000"}')" \
  claude_billing "5-hour usage limit -> claude_billing"

# A plain rate limit carries the same structural fields and must stay retryable.
assert_equals "$(classify_json '{"is_error":true,"subtype":"success","terminal_reason":"api_error","api_error_status":429,"result":"API Error: 429 rate limit exceeded"}')" \
  rate_limit "plain Claude 429 stays rate_limit"

# Security: billing words an issue body or a tool output can carry do not pause
# a repo — the structural gate is what no message text can forge (#521).
assert_equals "$(classify_json '{"is_error":true,"subtype":"error_during_execution","num_turns":3,"result":"You have reached your specified API usage limits"}')" \
  bug "billing text without terminal_reason is not claude_billing"
assert_equals "$(classify_json '{"is_error":true,"subtype":"success","terminal_reason":"api_error","api_error_status":500,"result":"spend limit"}')" \
  bug "billing text with a 500 is not claude_billing"
assert_equals "$(classify_json '{"is_error":true,"subtype":"error_during_execution","num_turns":3,"terminal_reason":"api_error","api_error_status":402,"api_error_host":"openrouter.ai","result":"usage limits"}')" \
  rate_limit "openrouter host never claude_billing"
assert_equals "$(classify_json '{"is_error":false,"subtype":"success","result":"Documented the spend limit handling."}')" \
  success "success with billing words stays success"

# #168: a 402 with no provider host (log-derived, or a stdout APIError without
# metadata.url) retries as rate_limit, and never pauses. Lives here rather than
# in the out_of_credits section above because classify_json is defined above.
assert_equals "$(classify_json '{"is_error":true,"subtype":"error_during_execution","num_turns":2,"api_error_status":402,"api_error_host":"","result":"Everything looks good."}')" \
  rate_limit "402 without a host -> rate_limit (not bug)"
assert_equals "$(classify_json '{"is_error":true,"subtype":"error_provider_payment_required","num_turns":2,"api_error_status":402,"api_error_host":"","result":"OpenRouter refused the main model call with HTTP 402 (insufficient credits or key limit) — found in opencode'"'"'s log, not on its event stream. Top up credits or raise the key limit. Model: z-ai/glm-5.2"}')" \
  rate_limit "the log-derived 402's own subtype still retries as rate_limit"
# Which 402 texts must still reach an operator: a billing exhaustion whose
# structural gate did not fire (no terminal api_error, so claude_refused_billing
# misses it) keeps its pre-#168 bucket. Retrying it to the rate_limit cap would
# spend the issue's attempts on an account only a human can top up.
assert_equals "$(classify_json '{"is_error":true,"subtype":"error_during_execution","num_turns":2,"api_error_status":402,"api_error_host":"","result":"API Error: 402 Your credit balance is too low to access the Anthropic API."}')" \
  bug "host-less 402 reading as a credit balance exhaustion -> bug, not a silent retry"
assert_equals "$(classify_json '{"is_error":true,"subtype":"error_during_execution","num_turns":2,"api_error_status":402,"api_error_host":"","result":"You have reached your specified API usage limits"}')" \
  bug "host-less 402 reading as a usage-limit exhaustion -> bug, not a silent retry"
# ... and that carve-out does not reach the confirmed path: with the structural
# gate the same text is still the pause it was.
assert_equals "$(classify_json '{"is_error":true,"subtype":"error_during_execution","num_turns":2,"terminal_reason":"api_error","api_error_status":402,"api_error_host":"","result":"Your credit balance is too low to access the Anthropic API."}')" \
  claude_billing "the same text with a terminal api_error is still claude_billing"
ad="$(adapt_events '{"type":"error","error":{"name":"APIError","data":{"message":"This request would exceed your available credits given your current in-flight requests. Retry after in-flight requests settle, or add credits.","statusCode":402}}}')"
f="$(mktemp)"; printf '%s' "$ad" > "$f"
assert_equals "$(env -u OPENROUTER_API_KEY RESULT_FILE="$f" bash "$ROOT/scripts/classify-failure.sh" | sed -n 's/^class=//p')" \
  rate_limit "stdout APIError 402 without metadata.url -> rate_limit"
rm -f "$f"
# Regression (#168): the real stdout 402 from game-rhyflitzer run 49879910549.
# Stdout evidence carries the host, so this one still reaches out_of_credits
# when the budget confirms it — the log path must not change that.
ad="$(MODEL=z-ai/glm-5.2 EXECUTION_FILE="$ROOT/tests/fixtures/opencode-stdout-402.json" bash "$ROOT/scripts/adapt-opencode-result.sh")"
assert_equals "$(jq -r .api_error_status <<<"$ad")" 402 "real stdout 402: status lifted"
assert_equals "$(jq -r .api_error_host <<<"$ad")" openrouter.ai "real stdout 402: host lifted"

# The pause output: true exactly for a pause class.
assert_equals "$(classify_pause "$BILLING_APIKEY")" \
  true "claude_billing -> pause=true"
assert_equals "$(classify_pause '{"is_error":true,"subtype":"success","terminal_reason":"api_error","api_error_status":429,"result":"API Error: 429 rate limit exceeded"}')" \
  false "rate_limit -> pause=false"
assert_equals "$(classify_pause '{"is_error":false,"subtype":"success","result":"Documented the spend limit handling."}')" \
  false "success -> pause=false"

# The contract the workflow actually consumes is the GITHUB_OUTPUT file, not
# stdout: `Raise pipeline alarm` gates on steps.classify_failure.outputs.pause.
step_out="$(mktemp)"
result_f="$(mktemp)"
printf '%s' "$BILLING_SUBSCRIPTION" > "$result_f"
env -u OPENROUTER_API_KEY RESULT_FILE="$result_f" GITHUB_OUTPUT="$step_out" \
  bash "$ROOT/scripts/classify-failure.sh" >/dev/null
assert_contains "$(cat "$step_out")" 'class=claude_billing' "GITHUB_OUTPUT carries the class"
assert_contains "$(cat "$step_out")" 'pause=true' "GITHUB_OUTPUT carries pause=true"
rm -f "$step_out" "$result_f"

section "agent-implement.yml — the pause gate reads the classifier's pause output"

# #797: the gate was a hard-coded '["out_of_credits"]' list. Reading the
# classifier's own output is what makes a new row in pause-reasons.sh enough.
wf_text="$(cat "$ROOT/.github/workflows/agent-implement.yml")"
assert_contains "$wf_text" "if: always() && steps.classify_failure.outputs.pause == 'true'" \
  "the alarm step gates on the pause output"
assert_not_contains "$wf_text" "contains(fromJSON('[\"out_of_credits\"]')" \
  "the hard-coded pause list is gone"
# shellcheck disable=SC2016  # a literal GitHub expression, not expansion
assert_contains "$wf_text" 'FAILURE_PAUSES: ${{ steps.classify_failure.outputs.pause }}' \
  "the job annotation reads the same output"
# shellcheck disable=SC2016  # the workflow's own shell line, quoted verbatim
assert_contains "$wf_text" '[[ "$FAILURE_PAUSES" == "true" ]]' \
  "  → and branches on it instead of naming out_of_credits"
assert_contains "$wf_text" 'claude_billing | model_not_found' \
  "the failure-class output description lists claude_billing"

section "agent-implement.yml — the classifier gets the budget key"

classify_step="$(awk '/- name: Classify failure/{f=1} /- name: Raise pipeline alarm/{f=0} f' \
  "$ROOT/.github/workflows/agent-implement.yml")"
# shellcheck disable=SC2016  # a literal GitHub expression, not a shell variable
assert_contains "$classify_step" 'OPENROUTER_API_KEY: ${{ secrets.OPENROUTER_API_KEY }}' \
  "the classifier gets the key for the confirmation check"

assert_equals "$(classify_text '429 rate_limit_error: exceed your account rate limit')" \
  rate_limit "plain 429 stays rate_limit"
assert_equals "$(classify_text '401 invalid api key')" \
  api_auth "401 stays api_auth"
assert_equals "$(classify_text '503 service unavailable')" \
  transient "5xx stays transient"

section "pause-reasons — the pause-class table"

pr_lib="$ROOT/scripts/lib/pause-reasons.sh"
if [[ -r "$pr_lib" ]]; then
  # shellcheck source=scripts/lib/pause-reasons.sh
  source "$pr_lib"
  if is_pause_class out_of_credits; then
    pass "out_of_credits is a pause class"
  else
    fail "out_of_credits is a pause class"
  fi
  if is_pause_class bug; then
    fail "bug is not a pause class"
  else
    pass "bug is not a pause class"
  fi
  assert_equals "$(pause_reason_for_class out_of_credits)" out_of_credits "reason id for the class"
  assert_contains "$(pause_title out_of_credits)" 'credits' "alarm title names credits"
  assert_contains "$(pause_hint out_of_credits)" 'https://openrouter.ai/settings/keys' "hint links key settings"
  if is_pause_class claude_billing; then
    pass "claude_billing is a pause class"
  else
    fail "claude_billing is a pause class"
  fi
  assert_equals "$(pause_reason_for_class claude_billing)" claude_billing "reason id for claude_billing"
  assert_equals "$(pause_title claude_billing)" \
    'Claude API spend limit / usage limit reached' "claude_billing alarm title"
  assert_contains "$(pause_hint claude_billing)" 'https://claude.ai/admin-settings/usage' \
    "claude_billing hint links the usage settings"
else
  fail "scripts/lib/pause-reasons.sh exists" "not found"
fi

section "retry-dispatch — a pause class never retries"

out="$(CLASS=out_of_credits ATTEMPT=1 ISSUE_NUMBER=1 REPO=o/r DRY_RUN=1 \
  bash "$ROOT/scripts/retry-dispatch.sh" 2>&1)"
assert_contains "$out" 'decision=stop'   "out_of_credits -> stop"
assert_contains "$out" 'delay-seconds=0' "out_of_credits -> no delay"
assert_not_contains "$out" 'unknown CLASS' "out_of_credits is a known class"

out="$(CLASS=claude_billing ATTEMPT=1 ISSUE_NUMBER=1 REPO=o/r DRY_RUN=1 \
  bash "$ROOT/scripts/retry-dispatch.sh" 2>&1)"
assert_contains "$out" 'decision=stop'   "claude_billing -> stop"
assert_contains "$out" 'delay-seconds=0' "claude_billing -> no delay"
assert_not_contains "$out" 'unknown CLASS' "claude_billing is a known class"

# --- Task 2: a paused run is not an attempt --------------------------------

# render_report [FAILURE_CLASS] — the run report post-run-report.sh renders for
# a failed run, optionally with a failure class attached.
render_report() {
  RENDER_ONLY=1 \
  FAILURE_CLASS="${1:-}" \
  RESULT_FILE="$FIXTURES/result-rate-limit.json" \
  ISSUE_NUMBER=42 \
  WORKFLOW_RUN_URL=https://example/run/test \
    bash "$ROOT/scripts/post-run-report.sh"
}

section "post-run-report — a paused run reports as paused"

out="$(render_report out_of_credits)"
assert_contains "$out" '## ai-implement paused' "pause class -> paused heading"
assert_not_contains "$out" '## ai-implement run' "pause class -> not a run report"
assert_not_contains "$out" 'ai:failed'           "pause class -> no ai:failed label"
assert_contains "$out" 'LABELS: '                "pause class -> label list still emitted"
assert_contains "$out" 'paused:'                 "pause class -> outcome says paused"
assert_contains "$out" 'credits'                 "pause class -> outcome names the reason"
assert_contains "$out" '**Turns:**'              "pause class -> metrics kept for the cap regexes"

out="$(render_report claude_billing)"
assert_contains "$out" '## ai-implement paused' "claude_billing -> paused heading"
assert_not_contains "$out" 'ai:failed'          "claude_billing -> no ai:failed label"

out="$(render_report)"
assert_contains "$out" '## ai-implement run'  "no failure class -> heading unchanged"
assert_contains "$out" 'LABELS: ai:failed'    "no failure class -> ai:failed unchanged"

out="$(render_report bug)"
assert_contains "$out" '## ai-implement run'  "non-pause class -> heading unchanged"
assert_contains "$out" 'LABELS: ai:failed'    "non-pause class -> ai:failed unchanged"

section "check-attempt-cap — a paused report is neither attempt nor non-start"

# shellcheck disable=SC2016  # `$0.03` is the report's literal Cost field, which
# is what count_reports parses — expanding it would break the fixture.
paused_report='[{"body":"## ai-implement paused\n\n**Outcome:** :warning: paused: OpenRouter key limit / credits exhausted\n**Duration:** 0s · **Turns:** 7 · **Cost:** $0.03"}]'
out="$(ISSUE_COMMENTS_JSON="$paused_report" ISSUE_NUMBER=42 REPO=o/r DRY_RUN=1 \
  bash "$ROOT/scripts/check-attempt-cap.sh")"
assert_contains "$out" 'attempt=1'    "paused report is not a prior attempt"
assert_contains "$out" 'non-starts=0' "paused report is not a non-start"
assert_contains "$out" 'proceed=true' "the issue still proceeds"

section "classify-agent — after a pause the issue resumes as attempt 1"

out="$(ISSUE_LABELS='' ISSUE_NUMBER=42 REPO=o/r DEFAULT_AGENT=opencode ATTEMPT=1 \
  HAS_OPENROUTER_KEY=true bash "$ROOT/scripts/classify-agent.sh")"
assert_contains "$out" 'chosen: opencode' "attempt 1 stays on the default agent"

# --- Task 3: notify-ntfy.sh -------------------------------------------------

section "notify-ntfy — the push never fails the run"

NTFY="$ROOT/scripts/notify-ntfy.sh"

# ntfy_run <log dir> [extra env assignments...] — runs notify-ntfy.sh with the
# curl mock on PATH, capturing stdout+stderr. argv goes to $dir/argv, the
# request body to $dir/body.
ntfy_run() {
  local dir="$1"; shift
  env PATH="$MOCKS:$PATH" \
    CURL_MOCK_FIXTURE="$FIXTURES/ntfy-published.json" \
    CURL_MOCK_LOG="$dir/argv" \
    CURL_MOCK_BODY_LOG="$dir/body" \
    "$@" bash "$NTFY" 2>&1
}

d="$(mktemp -d)"
ec=0
out="$(ntfy_run "$d" NTFY_TOPIC=pipeline-alerts NTFY_TITLE=t NTFY_MESSAGE=m)" || ec=$?
assert_equals "$ec" 0 "unconfigured -> exit 0"
assert_contains "$out" 'not configured' "unconfigured -> says so"
assert_equals "$(cat "$d/argv" 2>/dev/null || printf '')" '' "unconfigured -> no curl call"
rm -rf "$d"

d="$(mktemp -d)"
out="$(ntfy_run "$d" \
  NTFY_URL=https://ntfy.example.com \
  NTFY_TOPIC=pipeline-alerts \
  NTFY_TITLE='Pipeline paused' \
  NTFY_MESSAGE='out of credits' \
  NTFY_PRIORITY=urgent \
  NTFY_CLICK=https://github.com/o/r/issues/7 \
  NTFY_TAGS=rotating_light,warning)"
body="$(cat "$d/body")"
assert_contains "$(cat "$d/argv")" 'ntfy.example.com' "configured -> posts to the server"
assert_equals "$(jq -r .topic <<<"$body")"    pipeline-alerts  "body carries the topic"
assert_equals "$(jq -r .priority <<<"$body")" 5                "urgent -> priority 5"
assert_equals "$(jq -r .title <<<"$body")"    'Pipeline paused' "body carries the title"
assert_equals "$(jq -r .click <<<"$body")"    'https://github.com/o/r/issues/7' "body carries the click URL"
assert_equals "$(jq -r '.tags | join("+")' <<<"$body")" 'rotating_light+warning' "tags are split on comma"
assert_contains "$out" 'sent' "configured -> reports the send"
rm -rf "$d"

d="$(mktemp -d)"
out="$(ntfy_run "$d" NTFY_URL=https://ntfy.example NTFY_TOPIC=t NTFY_MESSAGE=m NTFY_PRIORITY=high)"
assert_equals "$(jq -r .priority <<<"$(cat "$d/body")")" 4 "high -> priority 4"
rm -rf "$d"

d="$(mktemp -d)"
out="$(ntfy_run "$d" NTFY_URL=https://ntfy.example NTFY_TOPIC=t NTFY_MESSAGE=m)"
assert_equals "$(jq -r .priority <<<"$(cat "$d/body")")" 3 "no priority -> default 3"
rm -rf "$d"

d="$(mktemp -d)"
out="$(ntfy_run "$d" NTFY_URL=https://ntfy.example NTFY_TOPIC=t NTFY_MESSAGE=m \
  NTFY_TOKEN=s3cret-publisher-token)"
assert_not_contains "$(cat "$d/argv")" 's3cret' "token never reaches curl's argv"
assert_not_contains "$out" 's3cret' "token never reaches stdout or stderr"
assert_not_contains "$(cat "$d/body")" 's3cret' "token never reaches the request body"
rm -rf "$d"

d="$(mktemp -d)"
ec=0
out="$(ntfy_run "$d" CURL_MOCK_FAIL=1 NTFY_URL=https://ntfy.example NTFY_TOPIC=t \
  NTFY_MESSAGE=m NTFY_TOKEN=s3cret-publisher-token)" || ec=$?
assert_equals "$ec" 0 "curl failure -> still exit 0"
assert_contains "$out" 'warning:' "curl failure -> warns"
assert_not_contains "$out" 's3cret' "curl failure -> no token in the warning"
rm -rf "$d"

# GitHub masks only the exact secret value (the full URL); curl's own error
# names the bare host, which would slip through into a public run log.
d="$(mktemp -d)"
out="$(ntfy_run "$d" CURL_MOCK_FAIL=1 \
  CURL_MOCK_FAIL_MSG='curl: (6) Could not resolve host: ntfy.example.com' \
  NTFY_URL=https://ntfy.example.com/ NTFY_TOPIC=t NTFY_MESSAGE=m)" || true
assert_contains "$out" 'warning:' "unresolvable host -> warns"
assert_not_contains "$out" 'ntfy.example.com' "curl failure -> no server host in the warning"
rm -rf "$d"

# A port or userinfo changes how curl spells the host; no parsing of NTFY_URL
# may be trusted to catch every form, so none of curl's text is printed.
d="$(mktemp -d)"
out="$(ntfy_run "$d" CURL_MOCK_FAIL=1 \
  CURL_MOCK_FAIL_MSG='curl: (7) Failed to connect to ntfy.example.com port 8443' \
  NTFY_URL=https://u:p@ntfy.example.com:8443 NTFY_TOPIC=t NTFY_MESSAGE=m)" || true
assert_not_contains "$out" 'ntfy.example.com' "port/userinfo URL -> no server host in the warning"
assert_contains "$out" 'curl exit 22' "curl failure -> reports curl's exit code"
rm -rf "$d"

# --- Task 4: pipeline-pause.sh ----------------------------------------------

section "pipeline-pause — one alarm issue per pause"

PAUSE="$ROOT/scripts/pipeline-pause.sh"

# pause_run <dir> <first-list-fixture> <relist-fixture> [extra env...] — runs
# pipeline-pause.sh with gh and curl mocked. Writes to $dir:
#   gh    gh argv, one call per line
#   body  the contents of every --body-file gh was handed
#   ntfy  the JSON body notify-ntfy.sh pushed (absent when no push happened)
pause_run() {
  local dir="$1" list="$2" relist="$3"; shift 3
  {
    printf '%s\t%s|%s\n' '--json number --limit' "$FIXTURES/$list" "$FIXTURES/$relist"
    printf '%s\t%s\n' 'issue create' "$FIXTURES/alarm-create-url.txt"
  } > "$dir/stdout-map"
  env PATH="$MOCKS:$PATH" \
    GH_MOCK_LOG="$dir/gh" \
    GH_MOCK_BODY_LOG="$dir/body" \
    GH_MOCK_STDOUT_MAP="$dir/stdout-map" \
    CURL_MOCK_FIXTURE="$FIXTURES/ntfy-published.json" \
    CURL_MOCK_BODY_LOG="$dir/ntfy" \
    REPO=freaxnx01/game-rhyflitzer \
    REASON=out_of_credits \
    NTFY_URL=https://ntfy.example.com \
    NTFY_TOPIC=pipeline-alerts \
    "$@" bash "$PAUSE" 2>&1
}

# (a) no open alarm -> create one, push once
d="$(mktemp -d)"
# shellcheck disable=SC2016  # OpenRouter's literal error text again.
out="$(pause_run "$d" alarm-list-empty.json alarm-list-own.json \
  ISSUE_NUMBER=99 \
  ERROR_TEXT='Key limit exceeded (monthly limit). $10.09 of $10.00 used; resets 2026-11-01')"
gh_log="$(cat "$d/gh")"
body="$(cat "$d/body")"
assert_contains "$gh_log" 'issue create'      "no alarm -> creates one"
assert_contains "$gh_log" 'Pipeline paused'   "created title names the pause"
assert_contains "$gh_log" 'pipeline-paused'   "created with the alarm label"
assert_contains "$gh_log" 'issue edit 99 --repo freaxnx01/game-rhyflitzer --add-label ai:paused' \
  "the paused issue is labelled"
label_line="$(grep -n 'label create ai:paused' "$d/gh" | head -1 | cut -d: -f1)"
edit_line="$(grep -n -- '--add-label ai:paused' "$d/gh" | head -1 | cut -d: -f1)"
if [[ -n "$label_line" && -n "$edit_line" ]] && (( label_line < edit_line )); then
  pass "the label is created before it is added"
else
  fail "the label is created before it is added" "create at ${label_line:-none}, add at ${edit_line:-none}"
fi
assert_contains "$body" 'issues?q=is%3Aissue+is%3Aopen+label%3Aai%3Apaused' \
  "alarm body links the paused issues by label"
assert_not_contains "$body" 'paused-issues -->' "alarm body carries no marker block"
assert_not_contains "$body" 'could not be labelled' "a labelled issue needs no by-hand note"
assert_contains "$body"   'Key limit exceeded' "alarm body carries the error text"
assert_contains "$body"   'How to resume'      "alarm body says how to resume"
assert_contains "$out"    'alarm-issue=9'      "emits the alarm issue number"
assert_contains "$out"    'created=true'       "emits created=true"
ntfy="$(cat "$d/ntfy")"
# One push == one JSON body in the log. Counted by its `topic` key, not by
# lines: jq renders the body pretty-printed across ten of them.
assert_equals "$(grep -c '"topic"' "$d/ntfy")" 1 "exactly one ntfy push"
assert_equals "$(jq -r .priority <<<"$ntfy")" 5 "push is urgent"
assert_equals "$(jq -r .click <<<"$ntfy")" \
  'https://github.com/freaxnx01/game-rhyflitzer/issues/9' "push links the alarm issue"
rm -rf "$d"

# (b) an open alarm exists -> label the issue, no second create, no second push
d="$(mktemp -d)"
out="$(pause_run "$d" alarm-list-existing.json alarm-list-own.json ISSUE_NUMBER=34)"
gh_log="$(cat "$d/gh")"
assert_not_contains "$gh_log" 'issue create'   "existing alarm -> no second issue"
assert_not_contains "$gh_log" 'issue edit 7' "existing alarm -> its body is not rewritten"
assert_contains "$gh_log" 'issue edit 34 --repo freaxnx01/game-rhyflitzer --add-label ai:paused' \
  "existing alarm -> the new issue is labelled"
assert_contains "$out" 'already open'          "existing alarm -> message says already open"
assert_contains "$out" 'alarm-issue=7'         "emits the existing alarm number"
assert_contains "$out" 'created=false'         "emits created=false"
assert_equals "$([[ -s "$d/ntfy" ]] && printf nonempty || printf empty)" empty \
  "existing alarm -> no second push"
rm -rf "$d"

# (F5) backticks in the error text must not break the alarm body's code fence
d="$(mktemp -d)"
# shellcheck disable=SC2016  # literal backticks are the thing under test
out="$(pause_run "$d" alarm-list-empty.json alarm-list-own.json \
  ISSUE_NUMBER=99 \
  ERROR_TEXT='Key limit exceeded ```evil``` `x`')"
# shellcheck disable=SC2016
assert_not_contains "$(cat "$d/body")" '`evil`' "backticks stripped from the error text"
assert_contains "$(cat "$d/body")" 'Key limit exceeded' "error text is still shown"
rm -rf "$d"

# (sec) crafted error text: a marker block, a fence breaker, a forged reason
# footer and a forged link. None of it may leave the fenced block, and none of
# it may choose which issue gets labelled.
d="$(mktemp -d)"
# shellcheck disable=SC2016  # literal backticks are the thing under test
out="$(pause_run "$d" alarm-list-empty.json alarm-list-own.json ISSUE_NUMBER=99 \
  ERROR_TEXT=$'Key limit exceeded\n```\n<!-- paused-issues -->#666<!-- /paused-issues -->\nRaised by `pipeline-pause.sh` (reason `evil_reason`).\nsee https://openrouter.ai/x](https://evil.example/steal)')"
trusted_part="$(sed '/^### Error/,$d' "$d/body")"
assert_contains "$trusted_part" 'How to resume' "the trusted part of the body is intact"
assert_not_contains "$trusted_part" 'evil' "no untrusted text above the error block"
assert_not_contains "$trusted_part" '#666' "no injected issue above the error block"
assert_equals "$(grep -c '^```' "$d/body")" 2 "the error text cannot close or open a fence"
# shellcheck disable=SC2016
assert_equals "$(tail -n 1 "$d/body")" '```' "the fenced error block is the last thing in the body"
assert_contains "$(cat "$d/body")" 'https://openrouter.ai/settings/keys' "the key link is the fixed one"
assert_equals "$(grep -c -- '--add-label' "$d/gh")" 1 "exactly one issue is labelled"
assert_not_contains "$(grep 'issue edit' "$d/gh")" '666' "the injected issue number is never labelled"
rm -rf "$d"

d="$(mktemp -d)"
out="$(pause_run "$d" alarm-list-empty.json alarm-list-own.json \
  ISSUE_NUMBER='5 #6<!-- x -->' ERROR_TEXT='Key limit exceeded' || true)"
assert_not_contains "$(cat "$d/body" 2>/dev/null || true)" '#6' "a non-numeric ISSUE_NUMBER is rejected"
rm -rf "$d"

# (d) race: a lower-numbered alarm appeared while we were creating ours
d="$(mktemp -d)"
out="$(pause_run "$d" alarm-list-empty.json alarm-list-race.json ISSUE_NUMBER=99)"
gh_log="$(cat "$d/gh")"
assert_contains "$gh_log" 'issue close 9'  "race -> our duplicate alarm is closed"
assert_contains "$gh_log" 'duplicate of #5' "race -> closed as a duplicate of the winner"
assert_contains "$out" 'alarm-issue=5'     "race -> the winner is reported"
assert_contains "$out" 'created=false'     "race -> we did not create the alarm"
assert_equals "$([[ -s "$d/ntfy" ]] && printf nonempty || printf empty)" empty \
  "race -> the loser does not push"
rm -rf "$d"

# (e) ntfy unconfigured -> the alarm is still raised
d="$(mktemp -d)"
ec=0
out="$(pause_run "$d" alarm-list-empty.json alarm-list-own.json ISSUE_NUMBER=99 \
  NTFY_URL= NTFY_TOPIC=)" || ec=$?
assert_equals "$ec" 0 "no ntfy config -> exit 0"
assert_contains "$(cat "$d/gh")" 'issue create' "no ntfy config -> alarm still created"
assert_contains "$out" 'not configured' "no ntfy config -> says the push was skipped"
rm -rf "$d"

# (f) a leaked key in the error text is redacted before it is posted
d="$(mktemp -d)"
out="$(pause_run "$d" alarm-list-empty.json alarm-list-own.json ISSUE_NUMBER=99 \
  ERROR_TEXT='401 for key sk-or-v1-0a1b2c3d4e5f6071829304a5b6c7d8e9 — no credits')"
assert_not_contains "$(cat "$d/body")" 'sk-or-v1-0a1b2c' "a leaked key is redacted"
assert_contains "$(cat "$d/body")" 'sk-or-***' "the redaction is visible"
assert_not_contains "$(cat "$d/ntfy")" 'sk-or-v1-0a1b2c' "no leaked key in the push"
rm -rf "$d"

# The health check pauses with no issue: nothing to label.
d="$(mktemp -d)"
out="$(pause_run "$d" alarm-list-empty.json alarm-list-own.json ERROR_TEXT='key limit reached')"
assert_contains "$(cat "$d/gh")" 'issue create' "no ISSUE_NUMBER -> the alarm is still raised"
assert_equals "$(grep -c -- '--add-label' "$d/gh" || true)" 0 "no ISSUE_NUMBER -> no label call"
assert_equals "$(grep -c 'label create ai:paused' "$d/gh" || true)" 0 "no ISSUE_NUMBER -> no label create"
rm -rf "$d"

# The token cannot write labels: the alarm matters more than the label. The
# issue would then be on no list at all, so it is named where an operator
# looks — the alarm body (trusted: digits only) and the step summary.
d="$(mktemp -d)"
printf 'issue edit\n' > "$d/fail-map"
ec=0
out="$(pause_run "$d" alarm-list-empty.json alarm-list-own.json ISSUE_NUMBER=99 \
  GH_MOCK_FAIL_MAP="$d/fail-map" GITHUB_STEP_SUMMARY="$d/summary")" || ec=$?
assert_equals "$ec" 0 "label write fails -> exit 0"
assert_contains "$(cat "$d/gh")" 'issue create' "label write fails -> alarm still raised"
assert_contains "$out" 'warning: could not label issue #99' "label write fails -> says so"
assert_contains "$(sed '/^### Error/,$d' "$d/body")" '#99 could not be labelled' \
  "label write fails -> the alarm names the issue to re-dispatch by hand"
assert_contains "$(cat "$d/summary" 2>/dev/null || true)" '#99' \
  "label write fails -> the step summary names the issue"
rm -rf "$d"

# Same failure while an alarm is already open: that body is not rewritten, so
# the step summary is where the issue is named.
d="$(mktemp -d)"
printf 'issue edit\n' > "$d/fail-map"
out="$(pause_run "$d" alarm-list-existing.json alarm-list-own.json ISSUE_NUMBER=34 \
  GH_MOCK_FAIL_MAP="$d/fail-map" GITHUB_STEP_SUMMARY="$d/summary")"
assert_contains "$(cat "$d/summary" 2>/dev/null || true)" '#34' \
  "existing alarm + label write fails -> the step summary names the issue"
rm -rf "$d"

section "ensure-issue-labels — the ai:paused label is defined"

ENSURE_LABELS="$ROOT/scripts/ensure-issue-labels.sh"

d="$(mktemp -d)"
{
  printf '%s\t%s\n' 'label create' "$FIXTURES/alarm-create-url.txt"
} > "$d/stdout-map"
env PATH="$MOCKS:$PATH" \
  GH_MOCK_LOG="$d/gh" \
  GH_MOCK_STDOUT_MAP="$d/stdout-map" \
  REPO=freaxnx01/game-rhyflitzer \
  bash "$ENSURE_LABELS" >/dev/null 2>&1 || true
gh_log="$(cat "$d/gh")"
assert_contains "$gh_log" 'label create pipeline-paused' "pipeline-paused is created"
assert_contains "$gh_log" 'label create ai:paused' "ai:paused is created"
# Verify color is set specifically for ai:paused; this is safe because we only run
# this test's label creations, so FBCA04 appearing is evidence of ai:paused being set
assert_contains "$(grep 'ai:paused' "$d/gh")" 'FBCA04' "ai:paused has the correct color"
rm -rf "$d"

# --- Task 5: check-pipeline-pause.sh ----------------------------------------

section "check-pipeline-pause — a paused repo starts no agent"

GATE="$ROOT/scripts/check-pipeline-pause.sh"

# gate_run <dir> <alarm-list-fixture> [extra env...] — runs the dispatch gate
# with gh mocked. $dir/gh holds the argv log, $dir/body the posted comment.
gate_run() {
  local dir="$1" list="$2"; shift 2
  printf '%s\t%s\n' 'issue list' "$FIXTURES/$list" > "$dir/stdout-map"
  env PATH="$MOCKS:$PATH" \
    GH_MOCK_LOG="$dir/gh" \
    GH_MOCK_BODY_LOG="$dir/body" \
    GH_MOCK_STDOUT_MAP="$dir/stdout-map" \
    REPO=freaxnx01/game-rhyflitzer \
    ISSUE_NUMBER=99 \
    "$@" bash "$GATE" 2>&1
}

d="$(mktemp -d)"
out="$(gate_run "$d" paused-gate-alarm.json)"
assert_contains "$out" 'paused=true'    "open alarm -> paused"
assert_contains "$out" 'alarm-issue=9'  "open alarm -> names the alarm"
assert_equals "$(grep -c 'issue comment' "$d/gh")" 1 "open alarm -> comments once"
assert_contains "$(cat "$d/body")" 'pipeline paused' "the comment says the pipeline is paused"
assert_contains "$(cat "$d/body")" 'see #9'          "the comment links the alarm"
assert_contains "$(cat "$d/body")" 'out_of_credits'  "the comment names the reason"
assert_not_contains "$(cat "$d/gh")" '--remove-label' "the issue keeps its ai-implement label"
assert_contains "$(cat "$d/gh")" 'issue edit 99 --repo freaxnx01/game-rhyflitzer --add-label ai:paused' \
  "a stopped dispatch is put on the paused list"
rm -rf "$d"

# The same issue dispatched again while the pause holds: still blocked, but the
# comment is not repeated — a paused repo would otherwise spam every issue.
d="$(mktemp -d)"
gate_run "$d" paused-gate-alarm.json >/dev/null
notice="$(cat "$d/body")"
rm -rf "$d"
d="$(mktemp -d)"
out="$(gate_run "$d" paused-gate-alarm.json \
  ISSUE_COMMENTS_JSON="$(jq -n --arg b "$notice" '[{body: $b}]')")"
assert_contains "$out" 'paused=true' "second dispatch -> still paused"
assert_equals "$(grep -c 'issue comment' "$d/gh" || true)" 0 "second dispatch -> no duplicate comment"
rm -rf "$d"

d="$(mktemp -d)"
out="$(gate_run "$d" alarm-list-empty.json)"
assert_contains "$out" 'paused=false' "no alarm and no variable -> not paused"
assert_equals "$(grep -c 'issue comment' "$d/gh" || true)" 0 "not paused -> no comment"
assert_contains "$(cat "$d/gh")" 'issue edit 99 --repo freaxnx01/game-rhyflitzer --remove-label ai:paused' \
  "a dispatch that proceeds leaves the paused list"
rm -rf "$d"

# #536: the gate's clear is best-effort. A repo that was never paused has no
# ai:paused label at all, and the gate's verdict must not depend on it.
d="$(mktemp -d)"
printf -- '--remove-label ai:paused\n' > "$d/fail-map"
ec=0
out="$(gate_run "$d" alarm-list-empty.json GH_MOCK_FAIL_MAP="$d/fail-map")" || ec=$?
assert_equals "$ec" 0 "gate proceeds when its clear fails (#536)"
assert_contains "$out" 'paused=false' "gate still reports not paused when its clear fails (#536)"
rm -rf "$d"

d="$(mktemp -d)"
out="$(gate_run "$d" alarm-list-empty.json \
  AGENT_PAUSED_VAR='out_of_credits 2026-10-12T01:43Z')"
assert_contains "$out" 'paused=true' "the manual AGENT_PAUSED variable also pauses"
assert_contains "$(cat "$d/body")" 'AGENT_PAUSED' "the comment names the variable"
assert_contains "$(cat "$d/gh")" '--add-label ai:paused' "a variable pause also lists the issue"
rm -rf "$d"

# A forged reason id in the alarm body is not repeated on the issue.
d="$(mktemp -d)"
out="$(gate_run "$d" paused-gate-alarm-forged.json)"
assert_contains "$out" 'paused=true' "forged reason -> still paused"
assert_not_contains "$out" 'evil_reason' "forged reason -> not emitted"
assert_not_contains "$(cat "$d/body")" 'evil_reason' "forged reason -> not in the notice"
assert_contains "$(cat "$d/body")" 'see the alarm' "forged reason -> the neutral wording"
rm -rf "$d"

# DRY_RUN decides and writes nothing.
d="$(mktemp -d)"
out="$(gate_run "$d" paused-gate-alarm.json DRY_RUN=1)"
assert_contains "$out" 'paused=true' "dry run -> still decides"
assert_equals "$(grep -c 'issue edit' "$d/gh" || true)" 0 "dry run -> no label write"
rm -rf "$d"
d="$(mktemp -d)"
out="$(gate_run "$d" alarm-list-empty.json DRY_RUN=1)"
assert_contains "$out" 'paused=false' "dry run, not paused -> still decides"
assert_equals "$(grep -c 'issue edit' "$d/gh" || true)" 0 "dry run, not paused -> no label write"
rm -rf "$d"

# The label write fails while the gate stops a dispatch: still paused, exit 0.
d="$(mktemp -d)"
printf 'issue edit\n' > "$d/fail-map"
ec=0
out="$(gate_run "$d" paused-gate-alarm.json GH_MOCK_FAIL_MAP="$d/fail-map")" || ec=$?
assert_equals "$ec" 0 "gate + label write fails -> exit 0"
assert_contains "$out" 'paused=true' "gate + label write fails -> still paused"
assert_contains "$out" 'warning: could not label issue #99' "gate + label write fails -> says so"
rm -rf "$d"

section "agent-implement.yml — the gate is wired in front of every agent step"

wf="$(cat "$ROOT/.github/workflows/agent-implement.yml")"
assert_contains "$wf" 'id: pause_gate' "the gate step exists"
assert_contains "$wf" "steps.pause_gate.outputs.paused != 'true'" "agent steps are gated on it"
assert_equals "$(grep -c "steps.pause_gate.outputs.paused != 'true'" \
  "$ROOT/.github/workflows/agent-implement.yml")" 9 \
  "attempt cap, subprocess isolation and its scrub probe (#835), Claude, the Agent SDK's setup/install/run steps (#752), OpenCode and the gate's agent-eligible output are all gated"
assert_contains "$wf" 'pipeline-pause.sh' "the alarm is raised from the implement job"
assert_contains "$wf" 'NTFY_TOKEN' "the ntfy token is wired through"
assert_contains "$(cat "$ROOT/.github/workflows/agent.yml")" 'NTFY_TOKEN' \
  "the dogfood consumer forwards the ntfy token"

# --- #536: paused_issue_clear reports failure --------------------------------

section "paused_issue_clear — a failed removal is reported, not swallowed"

# clear_rc <dir> [extra env...] — sources the library and prints the clear's rc.
clear_rc() {
  local dir="$1"; shift
  # shellcheck disable=SC2016  # $1 is the inner bash's argument, not this shell's
  env PATH="$MOCKS:$PATH" GH_MOCK_LOG="$dir/gh" REPO=freaxnx01/game-rhyflitzer "$@" \
    bash -c 'source "$1"; rc=0; paused_issue_clear 12 || rc=$?; printf "%s" "$rc"' _ \
    "$ROOT/scripts/lib/paused-issues.sh"
}

d="$(mktemp -d)"
assert_equals "$(clear_rc "$d")" 0 "paused_issue_clear returns 0 when gh succeeds (#536)"
printf -- '--remove-label ai:paused\n' > "$d/fail-map"
assert_equals "$(clear_rc "$d" GH_MOCK_FAIL_MAP="$d/fail-map")" 1 \
  "paused_issue_clear returns 1 when gh fails (#536)"
rm -rf "$d"

# --- Task 6: pipeline-resume.sh ---------------------------------------------

section "pipeline-resume — clearing the alarm re-dispatches the queued issues"

RESUME="$ROOT/scripts/pipeline-resume.sh"

# resume_run <dir> <alarm-list-fixture> <paused-issues-fixture> [extra env...]
resume_run() {
  local dir="$1" alarms="$2" paused="$3"; shift 3
  {
    printf '%s\t%s\n' '--label pipeline-paused' "$FIXTURES/$alarms"
    printf '%s\t%s\n' '--label ai:paused' "$FIXTURES/$paused"
  } > "$dir/stdout-map"
  env PATH="$MOCKS:$PATH" \
    GH_MOCK_LOG="$dir/gh" \
    GH_MOCK_BODY_LOG="$dir/body" \
    GH_MOCK_STDOUT_MAP="$dir/stdout-map" \
    REPO=freaxnx01/game-rhyflitzer \
    "$@" bash "$RESUME" 2>&1
}

d="$(mktemp -d)"
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json)"
gh_log="$(cat "$d/gh")"
assert_equals "$(grep -c -- '--add-label ai-implement' "$d/gh" || true)" 1 "only the still-queued issue is re-dispatched"
assert_contains "$gh_log" 'issue edit 12 --repo freaxnx01/game-rhyflitzer --add-label ai-implement' "the open, still-labelled issue is re-dispatched"
assert_not_contains "$gh_log" 'issue edit 34 --repo freaxnx01/game-rhyflitzer --add-label ai-implement' "an issue without ai-implement is not re-dispatched"
assert_contains "$gh_log" 'issue edit 12 --repo freaxnx01/game-rhyflitzer --remove-label ai:paused' \
  "a re-dispatched issue leaves the paused list"
assert_contains "$gh_log" 'issue edit 34 --repo freaxnx01/game-rhyflitzer --remove-label ai:paused' \
  "a skipped issue leaves the paused list too"
assert_not_contains "$gh_log" 'issue view' "no per-issue read — the label list is the state"
assert_contains "$gh_log" 'issue list --repo freaxnx01/game-rhyflitzer --label ai:paused --state open' \
  "the paused list is asked for open issues only"
assert_contains "$gh_log" '--limit 200' "the paused list is not capped at gh's default 30"
assert_not_contains "$gh_log" 'attempt='      "no attempt input -> the re-run is attempt 1"
assert_contains "$gh_log" 'issue close 7'     "the alarm is closed"
assert_contains "$out" 'resumed'              "reports the resume"
rm -rf "$d"

# The alarm has to be closed BEFORE the re-dispatch: a dispatch that races a
# still-open alarm is stopped by the gate and the resume achieves nothing.
d="$(mktemp -d)"
resume_run "$d" resume-alarm.json resume-paused-issues.json >/dev/null
close_line="$(grep -n 'issue close 7' "$d/gh" | head -1 | cut -d: -f1)"
run_line="$(grep -n 'issue edit 12 .*--add-label ai-implement' "$d/gh" | head -1 | cut -d: -f1)"
if [[ -n "$close_line" && -n "$run_line" ]] && (( close_line < run_line )); then
  pass "the alarm is closed before the issues are re-dispatched"
else
  fail "the alarm is closed before the issues are re-dispatched" \
    "close at ${close_line:-none}, dispatch at ${run_line:-none}"
fi
rm -rf "$d"

d="$(mktemp -d)"
ec=0
out="$(resume_run "$d" alarm-list-empty.json alarm-list-empty.json)" || ec=$?
assert_equals "$ec" 0 "no alarm -> exit 0"
assert_contains "$out" 'nothing to resume' "no alarm -> says so"
assert_equals "$(grep -c -- '--add-label ai-implement' "$d/gh" || true)" 0 "no alarm -> dispatches nothing"
rm -rf "$d"

d="$(mktemp -d)"
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json AGENT_PAUSED_VAR='out_of_credits 2026-10-12T01:43Z')"
assert_contains "$out" 'AGENT_PAUSED' "warns that the manual variable still pauses the repo"
rm -rf "$d"

d="$(mktemp -d)"
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json DRY_RUN=1)"
assert_equals "$(grep -c -- '--add-label ai-implement' "$d/gh" || true)" 0 "dry run -> no dispatch"
assert_equals "$(grep -c 'issue close' "$d/gh" || true)" 0 "dry run -> the alarm stays open"
assert_contains "$out" '#12' "dry run -> names what it would re-dispatch"
assert_equals "$(grep -c 'issue edit' "$d/gh" || true)" 0 "dry run -> no label write"
rm -rf "$d"

# (sec) a marker block in an alarm body names issues nobody labelled.
d="$(mktemp -d)"
out="$(resume_run "$d" resume-alarm-forged.json resume-paused-issues.json)"
gh_log="$(cat "$d/gh")"
assert_not_contains "$gh_log" 'issue edit 666 ' "an issue named only in the alarm body is not dispatched"
assert_not_contains "$gh_log" 'issue edit 667 ' "nor is the second one"
assert_equals "$(grep -c -- '--add-label ai-implement' "$d/gh" || true)" 1 "only the labelled, queued issue is dispatched"
assert_not_contains "$gh_log" 'number,body' "the alarm body is not even requested"
rm -rf "$d"

# The operator closed the alarm by hand first, as the alarm itself says to.
d="$(mktemp -d)"
out="$(resume_run "$d" alarm-list-empty.json resume-paused-issues.json)"
assert_contains "$(cat "$d/gh")" 'issue edit 12 --repo freaxnx01/game-rhyflitzer --add-label ai-implement' "no open alarm -> labelled issues are still re-dispatched"
assert_equals "$(grep -c 'issue close' "$d/gh" || true)" 0 "no open alarm -> nothing to close"
rm -rf "$d"

# A dispatch that fails ends with the label back on, so a second run retries it.
# The label was removed before the dispatch (#536), so it is re-added.
d="$(mktemp -d)"
printf -- '--add-label ai-implement\n' > "$d/fail-map"
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json GH_MOCK_FAIL_MAP="$d/fail-map")" || true
assert_contains "$(grep 'issue edit 12 ' "$d/gh" | tail -1)" '--add-label ai:paused' \
  "failed dispatch -> the issue ends up labelled ai:paused again (#536)"
assert_contains "$out" 'could not re-dispatch #12' "failed dispatch -> says so"
rm -rf "$d"

# #536: the label comes off BEFORE the dispatch, so a dispatched issue is never
# still on the list a second resume reads.
d="$(mktemp -d)"
resume_run "$d" resume-alarm.json resume-paused-issues.json >/dev/null
clear_line="$(grep -n 'issue edit 12 .*--remove-label ai:paused' "$d/gh" | head -1 | cut -d: -f1)"
run_line="$(grep -n 'issue edit 12 .*--add-label ai-implement' "$d/gh" | head -1 | cut -d: -f1)"
if [[ -n "$clear_line" && -n "$run_line" ]] && (( clear_line < run_line )); then
  pass "ai:paused is removed before the issue is re-dispatched (#536)"
else
  fail "ai:paused is removed before the issue is re-dispatched (#536)" \
    "clear at ${clear_line:-none}, dispatch at ${run_line:-none}"
fi
rm -rf "$d"

# #536: a clear that fails means no dispatch — the next resume retries it,
# instead of a second resume dispatching an issue already in flight.
d="$(mktemp -d)"
printf -- 'issue edit 12 --repo freaxnx01/game-rhyflitzer --remove-label ai:paused\n' > "$d/fail-map"
ec=0
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json GH_MOCK_FAIL_MAP="$d/fail-map")" || ec=$?
assert_equals "$ec" 1 "failed clear -> exit 1, a dispatchable issue was not dispatched (#536, #684)"
assert_not_contains "$(cat "$d/gh")" 'issue edit 12 --repo freaxnx01/game-rhyflitzer --add-label ai-implement' "failed clear -> the issue is not dispatched (#536)"
assert_contains "$out" 'could not remove ai:paused from #12' "failed clear -> says so (#536)"
assert_contains "$out" 'cannot double-dispatch' "failed clear -> says why it was not dispatched (#536)"
rm -rf "$d"

# #536: dispatch fails AND the re-mark fails — paused_issue_mark's own warning
# names the issue, so it is not silently dropped from the list.
d="$(mktemp -d)"
printf -- '--add-label ai-implement\n--add-label ai:paused\n' > "$d/fail-map"
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json GH_MOCK_FAIL_MAP="$d/fail-map")" || true
assert_contains "$out" 'could not re-dispatch #12' "dispatch + re-mark fail -> the dispatch failure is reported (#536)"
assert_contains "$out" 'warning: could not label issue #12' "dispatch + re-mark fail -> the lost label is reported (#536)"
rm -rf "$d"

# #536: the skipped path (no ai-implement) dispatches nothing either way, but
# a failed clear there is still reported.
d="$(mktemp -d)"
printf -- 'issue edit 34 --repo freaxnx01/game-rhyflitzer --remove-label ai:paused\n' > "$d/fail-map"
# `|| true`: a regression that makes the resume abort here should fail these two
# assertions, not kill the whole suite before they are reached.
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json GH_MOCK_FAIL_MAP="$d/fail-map")" || true
assert_contains "$out" 'could not remove ai:paused from #34' "skipped issue, failed clear -> says so (#536)"
assert_not_contains "$(cat "$d/gh")" 'issue edit 34 --repo freaxnx01/game-rhyflitzer --add-label ai-implement' "skipped issue, failed clear -> still not dispatched (#536)"
rm -rf "$d"

# An unreadable paused list is not an empty one: resuming on it would close the
# alarm and report "resumed 0" while the labelled issues stay stranded.
d="$(mktemp -d)"
printf -- '--label ai:paused --state open\n' > "$d/fail-map"
ec=0
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json GH_MOCK_FAIL_MAP="$d/fail-map")" || ec=$?
assert_equals "$ec" 1 "unreadable paused list -> exit 1"
assert_contains "$out" 'could not read the ai:paused list' "unreadable paused list -> says so"
assert_equals "$(grep -c 'issue close' "$d/gh" || true)" 0 "unreadable paused list -> the alarm stays open"
assert_equals "$(grep -c -- '--add-label ai-implement' "$d/gh" || true)" 0 "unreadable paused list -> dispatches nothing"
rm -rf "$d"

# #684: no workflow_dispatch anywhere — the label event is the dispatch.
d="$(mktemp -d)"
resume_run "$d" resume-alarm.json resume-paused-issues.json >/dev/null
assert_equals "$(grep -c 'workflow run' "$d/gh" || true)" 0 "no gh workflow run (#684)"
assert_contains "$(cat "$d/gh")" 'issue edit 12 --repo freaxnx01/game-rhyflitzer --remove-label ai-implement' \
  "the dispatch label is removed first (#684)"
rm -rf "$d"

# #684: remove ai-implement strictly before the add.
d="$(mktemp -d)"
resume_run "$d" resume-alarm.json resume-paused-issues.json >/dev/null
rm_line="$(grep -n 'issue edit 12 .*--remove-label ai-implement' "$d/gh" | head -1 | cut -d: -f1)"
add_line="$(grep -n 'issue edit 12 .*--add-label ai-implement' "$d/gh" | head -1 | cut -d: -f1)"
if [[ -n "$rm_line" && -n "$add_line" ]] && (( rm_line < add_line )); then
  pass "ai-implement is removed before it is re-added (#684)"
else
  fail "ai-implement is removed before it is re-added (#684)" "remove at ${rm_line:-none}, add at ${add_line:-none}"
fi
rm -rf "$d"

# #684: a successful resume exits 0 and leaves the alarm closed.
d="$(mktemp -d)"
ec=0
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json)" || ec=$?
assert_equals "$ec" 0 "full success -> exit 0 (#684)"
assert_equals "$(grep -c 'issue reopen' "$d/gh" || true)" 0 "full success -> alarm stays closed (#684)"
rm -rf "$d"

# #684: an issue that cannot be re-labelled -> alarm reopened, exit 1, issue named.
d="$(mktemp -d)"
printf -- 'issue edit 12 --repo freaxnx01/game-rhyflitzer --add-label ai-implement\n' > "$d/fail-map"
ec=0
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json GH_MOCK_FAIL_MAP="$d/fail-map")" || ec=$?
assert_equals "$ec" 1 "failed re-dispatch -> exit 1 (#684)"
assert_contains "$(cat "$d/gh")" 'issue reopen 7' "failed re-dispatch -> the alarm it closed is reopened (#684)"
assert_contains "$out" '#12' "failed re-dispatch -> names the issue (#684)"
assert_not_contains "$out" 'resumed 0 issue(s) in' "failed re-dispatch -> never the bare success line (#684)"
close_line="$(grep -n 'issue close 7' "$d/gh" | head -1 | cut -d: -f1)"
reopen_line="$(grep -n 'issue reopen 7' "$d/gh" | head -1 | cut -d: -f1)"
if [[ -n "$close_line" && -n "$reopen_line" ]] && (( close_line < reopen_line )); then
  pass "the alarm is still closed first, reopened after the loop (#684)"
else
  fail "the alarm is still closed first, reopened after the loop (#684)" "close ${close_line:-none}, reopen ${reopen_line:-none}"
fi
rm -rf "$d"

# #684: no open alarm (closed by hand) + a failure -> nothing to reopen, still exit 1.
d="$(mktemp -d)"
printf -- '--add-label ai-implement\n' > "$d/fail-map"
ec=0
out="$(resume_run "$d" alarm-list-empty.json resume-paused-issues.json GH_MOCK_FAIL_MAP="$d/fail-map")" || ec=$?
assert_equals "$ec" 1 "failure without an alarm -> exit 1 (#684)"
assert_equals "$(grep -c 'issue reopen' "$d/gh" || true)" 0 "failure without an alarm -> nothing to reopen (#684)"
rm -rf "$d"

# #684: a skipped issue (no ai-implement) is not a failure.
d="$(mktemp -d)"
ec=0
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json)" || ec=$?
assert_contains "$out" 'skipping #34' "skipped issue is still reported (#684)"
assert_equals "$ec" 0 "a skipped issue does not fail the resume (#684)"
rm -rf "$d"

# --- Task 7: check-openrouter-budget.sh -------------------------------------

section "check-openrouter-budget — warn before the limit is reached"

BUDGET="$ROOT/scripts/check-openrouter-budget.sh"

# budget_run <dir> <key-fixture> <credits-fixture> [extra env...] — runs the
# budget check with curl mocked per endpoint. $dir/argv holds the curl argv.
budget_run() {
  local dir="$1" key="$2" credits="$3"; shift 3
  {
    printf '%s\t%s\n' '/key' "$FIXTURES/$key"
    printf '%s\t%s\n' '/credits' "$FIXTURES/$credits"
  } > "$dir/fixture-map"
  env PATH="$MOCKS:$PATH" \
    CURL_MOCK_FIXTURE_MAP="$dir/fixture-map" \
    CURL_MOCK_LOG="$dir/argv" \
    OPENROUTER_API_KEY=sk-or-v1-0a1b2c3d4e5f6071829304a5b6c7d8e9 \
    "$@" bash "$BUDGET" 2>&1
}

verdict_of() { sed -n 's/^verdict=//p' <<<"$1"; }

d="$(mktemp -d)"
out="$(budget_run "$d" openrouter-key-ok.json openrouter-credits-ok.json)"
assert_equals "$(verdict_of "$out")" ok "8 of 10 USD left -> ok"
assert_contains "$out" 'message=' "a one-line message is emitted"
assert_not_contains "$out" '0a1b2c3d4e5f' "the key never reaches stdout"
assert_not_contains "$(cat "$d/argv")" '0a1b2c3d4e5f' "the key never reaches curl's argv"
rm -rf "$d"

d="$(mktemp -d)"
out="$(budget_run "$d" openrouter-key-low.json openrouter-credits-ok.json)"
assert_equals "$(verdict_of "$out")" warn "1.50 of 10 left (15%) -> warn"
rm -rf "$d"

d="$(mktemp -d)"
out="$(budget_run "$d" openrouter-key-floor.json openrouter-credits-ok.json)"
assert_equals "$(verdict_of "$out")" warn "2.80 left of 50 -> warn on the absolute floor"
rm -rf "$d"

d="$(mktemp -d)"
out="$(budget_run "$d" openrouter-key-nolimit.json openrouter-credits-ok.json)"
assert_equals "$(verdict_of "$out")" ok "no limit set -> no key warning"
rm -rf "$d"

d="$(mktemp -d)"
out="$(budget_run "$d" openrouter-key-exhausted.json openrouter-credits-ok.json)"
assert_equals "$(verdict_of "$out")" exhausted "nothing left -> exhausted"
rm -rf "$d"

d="$(mktemp -d)"
out="$(budget_run "$d" openrouter-key-ok.json openrouter-credits-low.json)"
assert_equals "$(verdict_of "$out")" warn "healthy key, \$5 left on the account -> warn"
assert_contains "$out" 'account' "the message says which budget is low"
rm -rf "$d"

# A key without management rights cannot read /credits. That is the normal
# case for a pipeline key, so it must not degrade the key verdict.
d="$(mktemp -d)"
ec=0
out="$(budget_run "$d" openrouter-key-low.json openrouter-credits-ok.json \
  CURL_MOCK_FAIL_PATTERN=/credits)" || ec=$?
assert_equals "$ec" 0 "a 403 on /credits is tolerated"
assert_equals "$(verdict_of "$out")" warn "the verdict still comes from the key alone"
rm -rf "$d"

d="$(mktemp -d)"
ec=0
out="$(env -u OPENROUTER_API_KEY PATH="$MOCKS:$PATH" \
  CURL_MOCK_FIXTURE="$FIXTURES/openrouter-key-ok.json" bash "$BUDGET" 2>&1)" || ec=$?
assert_equals "$ec" 2 "no key -> exit 2"
rm -rf "$d"

# --- Task 8: the health and probe workflows ---------------------------------

section "pipeline-health.yml — the daily check is wired to the scripts"

health="$(cat "$ROOT/.github/workflows/pipeline-health.yml")"
assert_contains "$health" 'workflow_call:' "callable by a consumer's own cron"
assert_contains "$health" 'check-openrouter-budget.sh' "runs the budget check"
assert_contains "$health" "verdict == 'warn'" "warn -> a push"
assert_contains "$health" 'NTFY_PRIORITY: high' "the warning is high, not urgent"
assert_contains "$health" "verdict == 'exhausted'" "exhausted -> the alarm"
assert_contains "$health" 'pipeline-pause.sh' "raises the same alarm as a failed run"
assert_contains "$health" 'Key healthy again' "a recovered key is reported on the open alarm"
# The secrets context is not available in `if:`; testing it there evaluates
# empty and the step is skipped on every repo.
assert_contains "$health" "env.OPENROUTER_API_KEY != ''" "the no-key skip tests env, not secrets"
assert_not_contains "$health" "secrets.OPENROUTER_API_KEY != ''" "no secrets context in an if:"
assert_contains "$health" 'issues: write' "least privilege: issues write, nothing more"
assert_not_contains "$health" 'contents: write' "the health check never writes code"

section "pipeline-ntfy-probe.yml — reachability is measurable"

probe="$(cat "$ROOT/.github/workflows/pipeline-ntfy-probe.yml")"
assert_contains "$probe" 'workflow_dispatch:' "manual only"
assert_not_contains "$probe" 'schedule:' "nothing pages on a schedule to prove the pager works"
assert_contains "$probe" '/v1/health' "probes the server's health endpoint"
assert_contains "$probe" 'notify-ntfy.sh' "and sends a real notification"
assert_contains "$probe" 'ntfy.sh' "documents the fallback in its own summary"

section "docs — the trust boundary is written down"

alarms_doc="$(cat "$ROOT/docs/ALARMS.md")"
assert_contains "$alarms_doc" 'ai:paused' "ALARMS.md names the paused label"
assert_not_contains "$alarms_doc" 'marker block' "ALARMS.md no longer describes a marker block"
assert_not_contains "$alarms_doc" 'would exceed your available credits' \
  "ALARMS.md no longer documents the deleted text-matching rule"
assert_contains "$alarms_doc" 'APIError' "ALARMS.md documents the structural evidence"
assert_contains "$(cat "$ROOT/docs/DECISIONS.md")" '## ADR-019' "ADR-019 is recorded"
assert_contains "$(cat "$ROOT/docs/glossary.md")" 'ai:paused' "the glossary names the paused label"

# --- summary ----------------------------------------------------------------

END_TS="$(date +%s%N 2>/dev/null || date +%s)"
if [[ "${#START_TS}" -gt 10 ]]; then
  elapsed_ms=$(( (END_TS - START_TS) / 1000000 ))
else
  elapsed_ms=$(( (END_TS - START_TS) * 1000 ))
fi

total=$((PASS + FAIL))
printf '\n'
if (( FAIL == 0 )); then
  printf '%s✓%s %d/%d tests passed (%dms)\n' "$C_GREEN" "$C_OFF" "$PASS" "$total" "$elapsed_ms"
  exit 0
else
  printf '%s✗%s %d/%d tests passed (%dms) — %d failed:\n' "$C_RED" "$C_OFF" "$PASS" "$total" "$elapsed_ms" "$FAIL"
  for n in "${FAIL_NAMES[@]}"; do printf '    - %s\n' "$n"; done
  exit 1
fi
