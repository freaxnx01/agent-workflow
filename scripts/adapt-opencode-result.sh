#!/usr/bin/env bash
#
# adapt-opencode-result.sh — Translate OpenCode's run output into the
# canonical `claude-result.json` shape per ADR-001 §2. Mirror role to
# the inline `Adapt execution_file -> result.json` step that handles
# the Claude path. Downstream scripts (classify-failure.sh,
# post-run-report.sh, retry-dispatch.sh) operate purely on the
# canonical shape — they never see "this came from OpenCode".
#
# Required environment variables:
#   EXECUTION_FILE  Path to OpenCode's raw output file.
#
# Optional environment variables:
#   MODEL           OpenRouter model id used for the run (e.g.
#                   `mistralai/mistral-large-latest`). Echoed into
#                   `result` on error so classify-failure.sh has
#                   provenance for bucketing.
#   LOG_FILE        Path to OpenCode's stderr log (`--print-logs`). Defaults to
#                   the `.log` sibling of EXECUTION_FILE, which is where
#                   agent-implement.yml already writes it. Read ONLY as a last
#                   resort (see "Log evidence" below). Missing or unreadable is
#                   "no log evidence" — never an error.
#
# Output (stdout):
#   A single JSON object matching the keys ADR-001 §2 requires:
#     type, subtype, is_error, duration_ms, num_turns,
#     total_cost_usd, result, usage{input,output,cache_*}_tokens,
#     session_id
#
# Exit codes:
#   0   adapter ran (output JSON is on stdout even on error paths —
#       the canonical shape encodes success/failure via `is_error`,
#       not via the script's exit code)
#   2   required env missing
#   64  EXECUTION_FILE unreadable
#
# OpenCode output format (verified against opencode-ai@1.15.13 `run --format
# json`): an NDJSON stream of events, each `{type, timestamp, sessionID, ...}`:
#   - step_finish — carries .part.tokens.{input,output,reasoning,cache.{read,
#     write}} and .part.cost. Summed across steps for usage + cost; the count
#     is num_turns.
#   - text        — assistant output; the LAST one's .part.text is the result.
#   - error       — failure; flips is_error. EVERY error event's
#     .error.data.message (falling back to .error.name) is joined, in stream
#     order, into the result: opencode may follow the meaningful error with a
#     generic "Unexpected server error", so keeping only the last one threw away
#     the only line the classifier can bucket (#439). step_start / tool_use are
#     informational. The same messages are also exposed as `.api_error` —
#     display text for the alarm, never a classifier input. The provider-call
#     EVIDENCE is separate and structural (#521): `.api_error_status` and
#     `.api_error_host` come from the first error event named `APIError` (how
#     opencode surfaces the AI SDK's APICallError) — its `.error.data.statusCode`
#     and the host of `.error.data.metadata.url`. classify-failure.sh trusts
#     only those two for out_of_credits.
#   A stream with no error event whose LAST step_finish has reason
#   "tool-calls" was cut off before the model answered (#558): subtype
#   error_agent_cut_off, is_error true, a fixed result naming the model.
#   classify-failure.sh retries it as transient. Earlier tool-calls steps are
#   normal — only the last one counts.
#   A REJECTED HEADLESS ASK takes precedence over the cut-off (#525). opencode
#   asks whenever a permission resolves to `ask`; nobody answers in a pipeline
#   run, so the ask counts as rejected and the session ends — which otherwise
#   looks exactly like a cut-off and gets retried three times. It is recognised
#   as either a `tool_use` whose `.part.state.error` EQUALS one of opencode's
#   two rejection strings, or an error event named PermissionRejectedError /
#   QuestionRejectedError (or carrying one of those strings). Equality, not
#   `contains`: a tool that quotes the sentence in its output has not been
#   rejected. Only opencode-written channels are read — never `.result` or a
#   `text` event, which the model itself fills (#521). Another error event
#   alongside the rejection wins, so the provider evidence the classifier needs
#   is never hidden. Subtype error_permission_rejected, is_error true, a fixed
#   result naming the rejected tool and the model; classify-failure.sh gives it
#   its own class and no retry.
#
# Log evidence (#168): opencode has been seen to refuse a provider call with
# HTTP 402 (OpenRouter: no credits / key limit reached) and write it ONLY to
# its stderr log — the stdout stream then looks like a clean success, and with
# no PR the run is reported as "no PR was opened". So when the stream carries no
# error event AND was not cut off, LOG_FILE is scanned for the MAIN model's
# refusal: an `ERROR ` line with ` service=llm `, ` providerID=openrouter `,
# ` small=false ` and this run's `modelID=`, whose JSON after ` error=` has
# `.error.statusCode == 402`. That line shape is MEASURED, not guessed —
# opencode-ai@1.15.13, three runs on 2026-12-16; the 402 line itself is from
# game-rhyflitzer run 49879910549, whose refusal also reached stdout
# (tests/fixtures/opencode-stdout-402.json). The captured shape is quoted in
# docs/superpowers/specs/2026-12-18-opencode-log-402-design.md §Log format, and
# the .log fixtures are built from it. A future opencode that renames, drops or
# reorders one of those tokens means "no evidence" and #168 regresses silently;
# that is the accepted cost of a defensive net (1.15.13's own 402 reached
# stdout). Only `modelID=` tolerates variation, because it is the one token the
# shape puts no guaranteed text after: it may end the line.
# Sidecar calls (`small=true agent=title`, on anthropic/claude-haiku-4.5) are
# ignored: a refused title call does not stop the main model, and flipping
# is_error there would turn a genuinely successful run into a failure and block
# PR salvage (verify-or-recover-pr.sh).
# Stdout evidence always wins — the log is consulted only when there is none.
# `api_error_host` is NEVER taken from the log, so log evidence can never reach
# out_of_credits and pause the repo: the log is forgeable, because
# `service=permission` lines record agent-authored bash commands raw, newlines
# included, so an agent can start a line with a fake `ERROR … service=llm …`.
# An unknown-host 402 classifies as rate_limit — at most one retry, no pause.
# The subtype is its OWN value, `error_provider_payment_required`, not the
# generic `error_during_execution`: a main-model 402 lands mid-run, commonly
# after the agent has already pushed its branch and opened the draft PR, so the
# run has the shape error_agent_timeout has (work pushed, run cut short) rather
# than the shape of a run that produced nothing. The gate's PR lookup and
# post-run-report.sh both key on it, so such a run is graded against the PR it
# left behind (ai:partial) instead of being reported as "no PR was opened".
# On a parse failure (opencode errored before emitting events and wrote plain
# text) we emit an error_during_execution result with the raw bytes inlined so
# classify-failure.sh can bucket it and an operator can diagnose.
set -euo pipefail
IFS=$'\n\t'

if [[ -z "${EXECUTION_FILE:-}" ]]; then
  printf 'error: EXECUTION_FILE must be set\n' >&2
  exit 2
fi
if [[ ! -r "$EXECUTION_FILE" ]]; then
  printf 'error: EXECUTION_FILE not readable: %s\n' "$EXECUTION_FILE" >&2
  exit 64
fi

MODEL="${MODEL:-unknown}"

# OpenCode `--format json` emits an NDJSON stream of events (verified against
# opencode-ai@1.15.13): step_start / tool_use / step_finish / text / error.
# Per-step token usage and cost live on `step_finish` events
# (.part.tokens.{input,output,cache.{read,write}}, .part.cost); the final
# assistant text is the last `text` event (.part.text); failures appear as
# `error` events (.error.data.message). We aggregate the whole stream into the
# canonical (Claude) result shape.
#
# If the file is neither JSON nor NDJSON (opencode errored before emitting any
# events and wrote a plain-text message), fall back to a bug-bucket result with
# the raw bytes inlined so classify-failure.sh can bucket it and an operator can
# diagnose.
if ! jq -e -s 'type == "array"' "$EXECUTION_FILE" >/dev/null 2>&1; then
  raw="$(head -c 4000 "$EXECUTION_FILE" | tr -d '\000')"
  jq -nc \
    --arg model "$MODEL" \
    --arg raw "$raw" \
    '{
      type: "result",
      subtype: "error_during_execution",
      is_error: true,
      duration_ms: 0,
      num_turns: 0,
      total_cost_usd: 0,
      session_id: "opencode-unparseable",
      result: ("OpenCode output was not parseable JSON. Model: " + $model + "\n\nFirst 4KB:\n" + $raw),
      usage: {
        input_tokens: 0,
        output_tokens: 0,
        cache_creation_input_tokens: 0,
        cache_read_input_tokens: 0
      }
    }'
  exit 0
fi

# log_main_model_402 — print "402" when LOG_FILE records the MAIN model's call
# being refused with HTTP 402, nothing otherwise. Never fails: a missing or
# unreadable log, a log with no such line, or a line whose `error=` payload does
# not parse all mean "no evidence". See "Log evidence" in the header.
log_main_model_402() {
  local log="${LOG_FILE:-${EXECUTION_FILE%.json}.log}"
  [[ -r "$log" ]] || return 0
  # The pipeline declares the model to opencode with an `openrouter/` provider
  # prefix, which the log omits — compare on the bare id.
  local model_id="${MODEL#openrouter/}"
  local line payload status
  # Fixed-string pre-filter: a log can run to tens of thousands of lines and a
  # single provider-error line to ~700 KB (it embeds the whole prompt), so jq
  # only ever sees the handful of lines that can possibly match.
  while IFS= read -r line; do
    [[ "$line" == "ERROR "* ]] || continue
    # The pre-filter matches `modelID=` as a prefix, so `glm-5.2` also pulls in
    # `glm-5.2-pro`. Padding the line demands the exact id with a delimiter on
    # each side — and accepts an id that ENDS the line, where the trailing space
    # a `grep -F " modelID=$id "` needs is absent.
    [[ " $line " == *" modelID=$model_id "* ]] || continue
    payload="${line#* error=}"
    [[ "$payload" != "$line" ]] || continue
    # The JSON is followed by more text on the same line (` stack=…`), so read
    # only the first value and ignore whatever jq makes of the rest.
    status="$(printf '%s' "$payload" | jq -cn 'first(inputs) | .error.statusCode' 2>/dev/null || true)"
    if [[ "$status" == "402" ]]; then
      printf '402'
      return 0
    fi
  done < <(grep -F ' providerID=openrouter ' "$log" 2>/dev/null \
    | grep -F ' service=llm ' \
    | grep -F ' small=false ' \
    | grep -F " modelID=$model_id" || true)
  return 0
}

# Does the stdout stream already say how the run ended? "errors" (at least one
# error event) and "cut" (#558) are both verdicts of their own, and stdout
# always wins — only a "clean" stream is worth checking the log for.
stream_verdict="$(jq -s -r '
  (map(select(.type == "error")) | length) as $n |
  if $n > 0 then "errors"
  elif ((map(select(.type == "step_finish")) | last | .part.reason?) // "") == "tool-calls" then "cut"
  else "clean" end' "$EXECUTION_FILE")"
log_status=''
if [[ "$stream_verdict" == "clean" ]]; then
  log_status="$(log_main_model_402)"
fi

# Aggregate the event stream into the canonical result shape.
jq -s -c \
  --arg model "$MODEL" \
  --arg log_status "$log_status" \
  '
  (map(select(.type == "error")))       as $errs  |
  (map(select(.type == "step_finish"))) as $steps |
  (map(select(.type == "text")))        as $texts |
  (map(.timestamp // empty))            as $ts    |
  # opencode 1.15.13s own rejection strings and error names, verbatim.
  (["The user rejected permission to use this specific tool call.",
    "The user dismissed this question"])                  as $rej_msgs |
  (["PermissionRejectedError", "QuestionRejectedError"])  as $rej_names |
  # A rejected tool call counts only in the final step, and only when that step
  # ended cut off (reason "tool-calls", the shape $cut reads below): an earlier
  # rejection the model recovered from is not what ended the run.
  ([ to_entries[] | select(.value.type == "step_start") | .key ] | last // -1) as $last_start |
  ((($steps | last | .part.reason?) // "tool-calls") == "tool-calls") as $last_cut |
  ([ to_entries[] | select(.key > $last_start) | .value
     | select(.type == "tool_use")
     | select(.part.state.status? == "error")
     | select(.part.state.error? as $e | $rej_msgs | any(. == $e))
     | select($last_cut) ]) as $rej_tools |
  ([ $errs[] | . as $ev
     | select(($ev.error.name?         as $n | $rej_names | any(. == $n))
              or ($ev.error.data.message? as $m | $rej_msgs | any(. == $m))) ]) as $rej_errs |
  # A rejection is the outcome only when nothing else failed: another error
  # event carries evidence the classifier needs, so it wins.
  ((($rej_tools | length) > 0 or ($rej_errs | length) > 0)
   and (($errs | length) == ($rej_errs | length)))        as $rejected |
  (($rej_tools | first | .part.tool?) // "unknown")       as $rej_tool |
  (($errs | length) == 0
   and (($steps | last | .part.reason?) // "") == "tool-calls") as $cut |
  ([ $errs[] | .error
     | select(.name? == "APIError")
     | select((.data.statusCode? | type) == "number") ] | first) as $call |
  (($log_status == "402") and ($errs | length) == 0 and ($cut | not)) as $log402 |
  ("OpenRouter refused the main model call with HTTP 402 (insufficient credits "
   + "or key limit) — found in opencode'"'"'s log, not on its event stream. "
   + "Top up credits or raise the key limit. Model: " + $model) as $log_msg |
  {
    type: "result",
    subtype: (if $rejected then "error_permission_rejected"
              elif ($errs | length) > 0 then "error_during_execution"
              elif $cut then "error_agent_cut_off"
              elif $log402 then "error_provider_payment_required"
              else "success" end),
    is_error: ((($errs | length) > 0) or $cut or $rejected or $log402),
    duration_ms: (if ($ts | length) > 0 then (($ts | max) - ($ts | min)) else 0 end),
    num_turns: ($steps | length),
    total_cost_usd: ([ $steps[] | (.part.cost // 0) ] | add // 0),
    api_error: (if ($errs | length) > 0
                then [ $errs[] | (.error.data.message // .error.name // empty) ] | join("\n")
                elif $log402 then $log_msg
                else "" end),
    api_error_status: (if $log402 then 402 else ($call.data.statusCode // null) end),
    api_error_host: (($call.data.metadata.url? // "")
                     | if type == "string"
                       then (capture("^https://(?<authority>[^/?#]+)").authority // ""
                             | sub(":[0-9]+$"; ""))
                       else "" end
                     | ascii_downcase),
    session_id: ((.[0].sessionID // null) // ("opencode-" + ($model | gsub("/"; "-")))),
    result: (
      if $rejected
      then "OpenCode asked for a permission in a headless run and the ask was rejected; the run ended. Tool: "
           + $rej_tool + ". Model: " + $model
      elif $cut
      then "OpenCode stopped after a tool-calls step, before the model answered (agent loop cut off). Model: " + $model
      elif $log402 then $log_msg
      else
        ($texts | last | .part.text)
        // (if ($errs | length) > 0
            then [ $errs[] | (.error.data.message // .error.name // empty) ] | join("\n")
            else null end)
        // ""
      end
    ),
    usage: {
      input_tokens:  ([ $steps[] | (.part.tokens.input  // 0) ] | add // 0),
      output_tokens: ([ $steps[] | (.part.tokens.output // 0) ] | add // 0),
      cache_creation_input_tokens: ([ $steps[] | (.part.tokens.cache.write // 0) ] | add // 0),
      cache_read_input_tokens:     ([ $steps[] | (.part.tokens.cache.read  // 0) ] | add // 0)
    }
  }' "$EXECUTION_FILE"
