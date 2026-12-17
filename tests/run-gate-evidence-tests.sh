#!/usr/bin/env bash
#
# run-gate-evidence-tests.sh — Layer-1 tests for the evidence hand-over between
# an agent job and its gate job (#535): export-result-output.sh,
# import-result-output.sh, check-verdict-binding.sh.
set -euo pipefail
IFS=$'\n\t'
unset GITHUB_OUTPUT GITHUB_REPOSITORY GITHUB_ACTIONS GITHUB_TOKEN

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIX="$ROOT/tests/fixtures"
EXPORT="$ROOT/scripts/export-result-output.sh"
IMPORT="$ROOT/scripts/import-result-output.sh"
BIND="$ROOT/scripts/check-verdict-binding.sh"
BLOCK="$ROOT/scripts/post-auto-review-block.sh"
MOCKS="$ROOT/tests/mocks"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0; FAIL_NAMES=()
section() { printf '\n── %s ──\n' "$1"; }
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '      %s\n' "$2"; return 0; }
assert_eq() { if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1" "expected: $2 | actual: $3"; fi; }
assert_has() { if [[ "$3" == *"$2"* ]]; then pass "$1"; else fail "$1" "missing: $2 | in: $3"; fi; }
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

section "export: a normal result passes through compact"
out="$(RESULT_FILE="$FIX/result-success-cheap.json" bash "$EXPORT")"
assert_eq "result-json is the compact result" "$(jq -c . "$FIX/result-success-cheap.json")" "$(field "$out" result-json)"
assert_eq "is-error=false on success" "false" "$(field "$out" is-error)"
assert_eq "no execution file → empty usage (#571 F3)" "" "$(field "$out" execution-usage)"

section "export: is-error is the .is_error hint only (salvage, pre-#535 semantics)"
out="$(RESULT_FILE="$FIX/result-max-turns-unflagged.json" bash "$EXPORT")"
assert_eq "error_max_turns with is_error:false → is-error=false" "false" "$(field "$out" is-error)"
out="$(RESULT_FILE="$FIX/result-max-turns.json" bash "$EXPORT")"
assert_eq "is_error:true result → is-error=true" "$(jq -r '.is_error == true' "$FIX/result-max-turns.json")" "$(field "$out" is-error)"

section "export: a long result text is elided head+tail"
jq --arg t "$(printf 'A%.0s' $(seq 1 6000))$(printf 'Z%.0s' $(seq 1 6000))" '.result = $t' \
  "$FIX/result-success-cheap.json" > "$T/long.json"
rj="$(field "$(RESULT_FILE="$T/long.json" bash "$EXPORT")" result-json)"
text="$(printf '%s' "$rj" | jq -r .result)"
assert_eq "head kept" "$(printf 'A%.0s' $(seq 1 4000))" "${text:0:4000}"
assert_eq "tail kept" "$(printf 'Z%.0s' $(seq 1 4000))" "${text: -4000}"
if [[ "$text" == *"elided by export-result-output.sh"* ]]; then pass "elision is marked"; else fail "elision is marked"; fi

section "export: usage ships as a fixed-size aggregate, both stream shapes (#571 F1)"
u="$(field "$(RESULT_FILE="$FIX/result-success-cheap.json" EXECUTION_FILE="$FIX/exec-high-context.ndjson" bash "$EXPORT")" execution-usage)"
assert_eq "claude NDJSON → usage_aggregate with the stream's sums and max" \
  "$(jq -cs '[.[] | select(.type=="assistant") | .message.usage] as $u
    | {type:"usage_aggregate", events:($u|length),
       max_prompt_tokens:([$u[] | .input_tokens + .cache_read_input_tokens + .cache_creation_input_tokens] | max),
       input_tokens:([$u[].input_tokens]|add), output_tokens:([$u[].output_tokens]|add),
       cache_read_input_tokens:([$u[].cache_read_input_tokens]|add),
       cache_creation_input_tokens:([$u[].cache_creation_input_tokens]|add)}' "$FIX/exec-high-context.ndjson")" "$u"
u="$(field "$(RESULT_FILE="$FIX/result-opencode-success.json" EXECUTION_FILE="$FIX/opencode-success.json" bash "$EXPORT")" execution-usage)"
assert_eq "opencode stream → usage_aggregate with the stream's sums and max" \
  "$(jq -cs '[.[] | select(.type=="step_finish") | .part.tokens] as $t
    | {type:"usage_aggregate", events:($t|length),
       max_prompt_tokens:([$t[] | .input + .cache.read + .cache.write] | max),
       input_tokens:([$t[].input]|add), output_tokens:([$t[].output]|add),
       cache_read_input_tokens:([$t[].cache.read]|add),
       cache_creation_input_tokens:([$t[].cache.write]|add)}' "$FIX/opencode-success.json")" "$u"
printf 'not json at all\n' > "$T/garbage.txt"
assert_eq "unparseable stream → empty" "" "$(field "$(RESULT_FILE="$FIX/result-success-cheap.json" EXECUTION_FILE="$T/garbage.txt" bash "$EXPORT")" execution-usage)"
printf '{"type":"system"}\n{"type":"user"}\n' > "$T/no-usage.ndjson"
assert_eq "stream without usage events → empty, not zeros" "" "$(field "$(RESULT_FILE="$FIX/result-success-cheap.json" EXECUTION_FILE="$T/no-usage.ndjson" bash "$EXPORT")" execution-usage)"

section "export: a 1000-event stream stays small (#571 F1)"
jq -nc 'range(1000) | {type:"assistant", message:{id:"msg_\(.)", model:"claude-sonnet-5",
  usage:{input_tokens:(. + 1), cache_creation_input_tokens:2, cache_read_input_tokens:(. * 10),
         output_tokens:3, service_tier:"standard",
         cache_creation:{ephemeral_5m_input_tokens:2, ephemeral_1h_input_tokens:0},
         server_tool_use:{web_search_requests:0, web_fetch_requests:0}}}}' > "$T/claude-1000.ndjson"
u="$(field "$(RESULT_FILE="$FIX/result-success-cheap.json" EXECUTION_FILE="$T/claude-1000.ndjson" bash "$EXPORT")" execution-usage)"
if (( ${#u} < 4096 )); then pass "claude 1000 events → under 4 KiB (${#u} B)"; else fail "claude 1000 events → under 4 KiB" "${#u} bytes"; fi
assert_eq "claude 1000 events → correct sums and max" \
  '{"type":"usage_aggregate","events":1000,"max_prompt_tokens":10992,"input_tokens":500500,"output_tokens":3000,"cache_read_input_tokens":4995000,"cache_creation_input_tokens":2000}' "$u"
jq -nc 'range(1000) | {type:"step_finish", sessionID:"ses", part:{type:"step-finish", reason:"tool-calls",
  tokens:{total:0, input:(. + 1), output:3, reasoning:0, cache:{write:2, read:(. * 10)}}, cost:0.001}}' > "$T/opencode-1000.ndjson"
u="$(field "$(RESULT_FILE="$FIX/result-opencode-success.json" EXECUTION_FILE="$T/opencode-1000.ndjson" bash "$EXPORT")" execution-usage)"
if (( ${#u} < 4096 )); then pass "opencode 1000 events → under 4 KiB (${#u} B)"; else fail "opencode 1000 events → under 4 KiB" "${#u} bytes"; fi
assert_eq "opencode 1000 events → correct sums and max" \
  '{"type":"usage_aggregate","events":1000,"max_prompt_tokens":10992,"input_tokens":500500,"output_tokens":3000,"cache_read_input_tokens":4995000,"cache_creation_input_tokens":2000}' "$u"

section "export: result-json stays bounded (#571 F1)"
jq '.permission_denials = [range(5000) | {tool_name:"Bash", tool_use_id:"toolu_\(.)", tool_input:{command:"rm -rf /tmp/x\(.)"}}]
    | .modelUsage = ([range(3000) | {key:"model-\(.)", value:{inputTokens:1, outputTokens:1, costUSD:0.1}}] | from_entries)' \
  "$FIX/result-success-cheap.json" > "$T/huge.json"
rj="$(field "$(RESULT_FILE="$T/huge.json" bash "$EXPORT")" result-json)"
bytes() { printf '%s' "$1" | wc -c | tr -d ' '; }
n="$(bytes "$rj")"
if (( n < 65536 )); then pass "huge permission_denials/modelUsage → under 64 KiB ($n B)"; else fail "huge permission_denials/modelUsage → under 64 KiB" "$n bytes"; fi
assert_eq "bounded result keeps what the gate reads" \
  "$(jq -c '{type, subtype, is_error, num_turns, total_cost_usd, usage}' "$FIX/result-success-cheap.json")" \
  "$(printf '%s' "$rj" | jq -c '{type, subtype, is_error, num_turns, total_cost_usd, usage}')"
head -c 200000 /dev/zero | tr '\0' 'E' > "$T/big.txt"
jq --rawfile t "$T/big.txt" '.api_error = $t | .extra_blob = $t' \
  "$FIX/result-opencode-rate-limit.json" > "$T/huge-strings.json"
rj="$(field "$(RESULT_FILE="$T/huge-strings.json" bash "$EXPORT")" result-json)"
assert_eq "huge unknown string fields → still a result" "result" "$(printf '%s' "$rj" | jq -r .type)"
n="$(bytes "$rj")"
if (( n < 65536 )); then pass "huge unknown string fields → under 64 KiB ($n B)"; else fail "huge unknown string fields → under 64 KiB" "$n bytes"; fi
assert_eq "a bounded rate limit still classifies" "class=rate_limit" \
  "$(printf '%s' "$rj" > "$T/rl.json"; RESULT_FILE="$T/rl.json" bash "$ROOT/scripts/classify-failure.sh" | sed -n '/^class=/p')"
# Bytes, not characters: MAX_ARG_STRLEN is a byte limit, and a 4-byte UTF-8
# character counts once in ${#var} under a UTF-8 locale.
jq -n '[range(20000) | "\ud83d\ude00"] | join("")' > "$T/emoji.json"
jq --slurpfile e "$T/emoji.json" '.extra_blob = $e[0]' "$FIX/result-success-cheap.json" > "$T/mb1.json"
rj="$(field "$(RESULT_FILE="$T/mb1.json" bash "$EXPORT")" result-json)"; n="$(bytes "$rj")"
assert_eq "multibyte unknown field → still a result" "result success" "$(printf '%s' "$rj" | jq -r '"\(.type) \(.subtype)"')"
if (( n < 65536 )); then pass "multibyte unknown field → under 64 KiB in bytes ($n B)"; else fail "multibyte unknown field → under 64 KiB in bytes" "$n bytes"; fi
jq --slurpfile e "$T/emoji.json" '.extra_blob = $e[0] | .result = $e[0] | .api_error = $e[0] | .subtype = $e[0]
    | .session_id = $e[0] | .api_error_host = $e[0] | .api_error_status = $e[0] | .type = "result"' \
  "$FIX/result-success-cheap.json" > "$T/mb2.json"
rj="$(field "$(RESULT_FILE="$T/mb2.json" bash "$EXPORT")" result-json)"; n="$(bytes "$rj")"
assert_eq "every kept string multibyte → still a result" "result false" "$(printf '%s' "$rj" | jq -r '"\(.type) \(.is_error)"')"
if (( n < 65536 )); then pass "every kept string multibyte → under 64 KiB in bytes ($n B)"; else fail "every kept string multibyte → under 64 KiB in bytes" "$n bytes"; fi

section "export: the report renders the same from the aggregate as from the raw stream"
render() { RESULT_FILE="$FIX/$1" ISSUE_NUMBER=42 WORKFLOW_RUN_URL=https://example.test/run/1 \
  RENDER_ONLY=1 MODEL=claude-sonnet-5 AGENT="$2" EXECUTION_FILE="$3" bash "$ROOT/scripts/post-run-report.sh"; }
for case in "result-success-cheap.json claude exec-high-context.ndjson" \
            "result-lastturn.json claude exec-multiturn.ndjson" \
            "result-opencode-success.json opencode opencode-success.json"; do
  IFS=' ' read -r res agent stream <<< "$case"
  field "$(RESULT_FILE="$FIX/$res" EXECUTION_FILE="$FIX/$stream" bash "$EXPORT")" execution-usage > "$T/agg-$stream"
  assert_eq "same report from raw $stream and its aggregate" \
    "$(render "$res" "$agent" "$FIX/$stream")" "$(render "$res" "$agent" "$T/agg-$stream")"
done

section "post-run-report: no execution file → n/a and result.json's tokens (#571 F3)"
out="$(render result-success-expensive.json claude '')"
if [[ "$out" == *"n/a (no execution log provided)"* ]]; then pass "context row is n/a"; else fail "context row is n/a"; fi
if [[ "$out" == *"| Input tokens | 8,500 |"* ]]; then pass "input tokens come from result.json"; else fail "input tokens come from result.json"; fi

section "post-run-report: a hostile aggregate never reaches shell arithmetic"
# shellcheck disable=SC2016  # the literal $(…) is the payload under test
printf '{"type":"usage_aggregate","events":1,"max_prompt_tokens":"a[$(touch %s)]","input_tokens":1,"output_tokens":1,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}\n' "$T/pwned" > "$T/evil-agg.json"
render result-success-cheap.json claude "$T/evil-agg.json" > /dev/null 2>&1 || true
if [[ ! -e "$T/pwned" ]]; then pass "string field is not evaluated"; else fail "string field is not evaluated"; fi
out="$(render result-success-cheap.json claude "$T/evil-agg.json" 2>/dev/null || true)"
if [[ "$out" == *"n/a (no execution log provided)"* ]]; then pass "malformed aggregate degrades to n/a"; else fail "malformed aggregate degrades to n/a"; fi

section "export: bad input"
printf '{not json' > "$T/bad.json"
out="$(RESULT_FILE="$T/bad.json" bash "$EXPORT")"
assert_eq "invalid result → empty result-json" "" "$(field "$out" result-json)"
assert_eq "invalid result → is-error=true" "true" "$(field "$out" is-error)"
rc=0; RESULT_FILE='' bash "$EXPORT" >/dev/null 2>&1 || rc=$?
assert_eq "missing RESULT_FILE → exit 2" "2" "$rc"
: > "$T/go"; GITHUB_OUTPUT="$T/go" RESULT_FILE="$FIX/result-success-cheap.json" bash "$EXPORT" >/dev/null
assert_eq "writes exactly three single-line outputs" "3" "$(wc -l < "$T/go" | tr -d ' ')"

# imp <dir> <result-json|-> <usage|-> — run import with its inputs as files ("-" = no file)
imp() {
  local d="$T/$1"; mkdir -p "$d/in"
  local rf="$d/in/result.raw" uf="$d/in/usage.raw"
  if [[ "$2" == "-" ]]; then rf="$d/in/missing-result"; else printf '%s' "$2" > "$rf"; fi
  if [[ "$3" == "-" ]]; then uf="$d/in/missing-usage"; else printf '%s' "$3" > "$uf"; fi
  RESULT_JSON_FILE="$rf" EXECUTION_USAGE_FILE="$uf" OUT_DIR="$d" bash "$IMPORT" 2>/dev/null
}
AGG='{"type":"usage_aggregate","events":3,"max_prompt_tokens":15500,"input_tokens":4100,"output_tokens":2100,"cache_read_input_tokens":12000,"cache_creation_input_tokens":12000}'

# The fields the gate's consumers read (classify-failure.sh, post-run-report.sh,
# the workflow's alarm and `Extract job outputs` steps), nulls dropped.
ALLOWED='{type, subtype, is_error, duration_ms, num_turns, total_cost_usd, session_id,
  result, api_error, api_error_status, api_error_host,
  usage: (.usage | if type == "object" then {input_tokens, output_tokens,
    cache_read_input_tokens, cache_creation_input_tokens} | with_entries(select(.value != null)) else null end)}
  | with_entries(select(.value != null))'

section "import: a valid result round-trips as its allowlisted fields (#571 N1, deliberate contract change)"
rj="$(jq -c . "$FIX/result-success-cheap.json")"
out="$(imp imp1 "$rj" "$AGG")"
assert_eq "valid=true" "true" "$(field "$out" valid)"
assert_eq "result file holds the result's allowlisted fields" "$(jq -c "$ALLOWED" <<< "$rj")" \
  "$(jq -c . "$(field "$out" result-file)")"
assert_eq "an aggregate yields an execution file holding it" "$AGG" "$(jq -c . "$(field "$out" execution-file)")"

section "import: no usage data → no execution file (#571 F3, deliberate contract change)"
out="$(imp imp-empty "$rj" '')"
assert_eq "empty usage → no execution file" "" "$(field "$out" execution-file)"
out="$(imp imp-nousage "$rj" -)"
assert_eq "missing usage file → no execution file" "" "$(field "$out" execution-file)"
assert_eq "missing usage file → result still valid" "true" "$(field "$out" valid)"
out="$(imp imp-arr "$rj" '[]')"
assert_eq "an empty usage array → no execution file" "" "$(field "$out" execution-file)"

section "import: a malformed aggregate is dropped, never trusted"
for bad in '{"x":1}' '[{"type":"assistant","message":{"usage":{"input_tokens":1}}}]' \
           "${AGG/\"input_tokens\":4100/\"input_tokens\":\"4100\"}" \
           "${AGG/\"output_tokens\":2100/\"output_tokens\":-1}" \
           "${AGG/\"output_tokens\":2100/\"output_tokens\":1.5}" \
           "${AGG/usage_aggregate/result}" \
           "${AGG/\"events\":3/\"events\":0}" \
           "${AGG/\"max_prompt_tokens\":15500,/}" \
           "$AGG$AGG" '"usage_aggregate"' '{not json'; do
  out="$(imp imp-badagg "$rj" "$bad")"
  assert_eq "no execution file for: $bad" "" "$(field "$out" execution-file)"
  assert_eq "result still valid for: $bad" "true" "$(field "$out" valid)"
done
out="$(imp imp-extra "$rj" "${AGG%\}},\"note\":\"\$(id)\"}")"
assert_eq "extra aggregate fields are not passed through" "$AGG" "$(jq -c . "$(field "$out" execution-file)")"

section "import: anything else becomes a synthetic failure"
for bad in '' '{not json' '[]' '{"type":"assistant","is_error":false}' '{"type":"result","is_error":"no"}' "$rj$rj"; do
  out="$(imp imp-bad "$bad" -)"
  rf="$(field "$out" result-file)"
  assert_eq "valid=false for: ${bad:-<empty>}" "false" "$(field "$out" valid)"
  assert_eq "synthetic result is an error for: ${bad:-<empty>}" "true error_invalid_evidence" \
    "$(jq -r '"\(.is_error) \(.subtype)"' "$rf")"
  assert_eq "classifies as bug for: ${bad:-<empty>}" "class=bug" \
    "$(RESULT_FILE="$rf" bash "$ROOT/scripts/classify-failure.sh" | sed -n '/^class=/p')"
done
out="$(imp imp-missing - "$AGG")"
assert_eq "missing RESULT_JSON_FILE → valid=false" "false" "$(field "$out" valid)"
assert_eq "missing RESULT_JSON_FILE → error_invalid_evidence" "error_invalid_evidence" \
  "$(jq -r .subtype "$(field "$out" result-file)")"
out="$(OUT_DIR="$T/imp-noenv" bash "$IMPORT" 2>/dev/null)"
assert_eq "no input env at all → valid=false" "false" "$(field "$out" valid)"
assert_eq "no input env at all → no execution file" "" "$(field "$out" execution-file)"

section "import: the no-evidence warning names masking (#592 F6)"
# GitHub drops a job output whose value contains a masked secret — a numeric
# PIPELINE_APP_ID matches digits anywhere in the result — and the gate then sees
# the same empty value as a run that reported nothing. The warning has to name
# that cause, or a good run reads as error_invalid_evidence with no explanation.
out="$(imp imp-mask '' -)"
assert_has "the warning names secret masking" "secret-masked" "$out"
assert_has "the warning names PIPELINE_APP_ID" "PIPELINE_APP_ID" "$out"

section "import → post-run-report: a hostile result field never reaches the shell (#571 N1)"
# report_from <import-output> — render the gate's report from what import wrote.
report_from() {
  RESULT_FILE="$(field "$1" result-file)" EXECUTION_FILE="$(field "$1" execution-file)" \
    ISSUE_NUMBER=42 WORKFLOW_RUN_URL=https://example.test/run/1 RENDER_ONLY=1 \
    MODEL=claude-sonnet-5 AGENT=claude bash "$ROOT/scripts/post-run-report.sh" >/dev/null 2>&1 || true
}
for path in duration_ms num_turns total_cost_usd usage.input_tokens usage.output_tokens \
            usage.cache_read_input_tokens usage.cache_creation_input_tokens; do
  marker="$T/pwned-import-$path"
  # shellcheck disable=SC2016  # the literal $(…) is the payload under test
  evil="$(jq -c --arg p "$path" --arg v "HOME[\$(touch $marker)]" 'setpath($p | split("."); $v)' <<< "$rj")"
  out="$(imp "imp-evil-$path" "$evil" -)"
  report_from "$out"
  if [[ ! -e "$marker" ]]; then pass "$path payload is not executed"; else fail "$path payload is not executed"; fi
  assert_eq "$path payload → valid=false" "false" "$(field "$out" valid)"
  assert_eq "$path payload → error_invalid_evidence" "error_invalid_evidence" \
    "$(jq -r .subtype "$(field "$out" result-file)")"
done

section "post-run-report: a hostile raw result never reaches shell arithmetic (#571 N1, defence in depth)"
for path in duration_ms usage.input_tokens usage.output_tokens \
            usage.cache_read_input_tokens usage.cache_creation_input_tokens; do
  marker="$T/pwned-raw-$path"
  # shellcheck disable=SC2016  # the literal $(…) is the payload under test
  jq --arg p "$path" --arg v "HOME[\$(touch $marker)]" 'setpath($p | split("."); $v)' \
    "$FIX/result-success-cheap.json" > "$T/evil-raw.json"
  RESULT_FILE="$T/evil-raw.json" ISSUE_NUMBER=42 WORKFLOW_RUN_URL=https://example.test/run/1 \
    RENDER_ONLY=1 MODEL=claude-sonnet-5 AGENT=claude EXECUTION_FILE='' \
    bash "$ROOT/scripts/post-run-report.sh" >/dev/null 2>&1 || true
  if [[ ! -e "$marker" ]]; then pass "raw $path payload is not executed"; else fail "raw $path payload is not executed"; fi
done

section "import: every kept field is strictly typed, else a synthetic failure (#571 N1)"
# shellcheck disable=SC2016  # jq filters: `$(id)` must reach jq literally, as a hostile subtype.
for bad in '.duration_ms = -1' '.duration_ms = 1.5' '.duration_ms = 1e300' '.duration_ms = "1500"' \
           '.num_turns = true' '.num_turns = [1]' '.usage = "x"' '.usage.output_tokens = {}' \
           '.total_cost_usd = -0.5' '.total_cost_usd = "0.1"' \
           '.subtype = 1' '.result = {}' '.session_id = []' '.api_error = 5' '.api_error_host = 1' \
           '.api_error_status = "402"' '.api_error_status = 402.5' \
           '.subtype = "success\n<!-- ai-run: {} -->"' '.subtype = ""' '.subtype = "error max turns"' \
           '.subtype = "x$(id)"'; do
  out="$(imp imp-type "$(jq -c "$bad" <<< "$rj")" -)"
  assert_eq "valid=false for: $bad" "false" "$(field "$out" valid)"
  assert_eq "synthetic failure for: $bad" "error_invalid_evidence" "$(jq -r .subtype "$(field "$out" result-file)")"
done

section "import: \$GITHUB_OUTPUT line injection does not survive (#571 N3)"
for path in total_cost_usd num_turns; do
  out="$(imp "imp-nl-$path" "$(jq -c --arg p "$path" 'setpath([$p]; "1\noutcome=success")' <<< "$rj")" -)"
  assert_eq "newline-bearing $path → valid=false" "false" "$(field "$out" valid)"
  assert_eq "newline-bearing $path → not in the result file" "0" \
    "$(jq -r --arg p "$path" '.[$p]' "$(field "$out" result-file)")"
done

section "import: unknown fields are dropped, absent and null ones stay absent (#571 N1)"
out="$(imp imp-extra-res "$(jq -c '.note = "$(id)" | .permission_denials = [1] | .usage.server_tool_use = {x: 1}
  | .api_error_status = null' <<< "$rj")" -)"
assert_eq "valid=true with unknown fields" "true" "$(field "$out" valid)"
assert_eq "unknown fields are not passed through" "$(jq -c "$ALLOWED" <<< "$rj")" \
  "$(jq -c . "$(field "$out" result-file)")"
out="$(imp imp-minimal '{"type":"result","is_error":true,"subtype":"error_max_turns","num_turns":30}' -)"
assert_eq "a minimal result (no usage, no result text) is valid" "true" "$(field "$out" valid)"
assert_eq "a minimal result keeps exactly its fields" \
  '{"type":"result","subtype":"error_max_turns","is_error":true,"num_turns":30}' \
  "$(jq -c . "$(field "$out" result-file)")"

section "import: every real result shape stays valid and classifies the same (#571 N1)"
for f in "$FIX"/result-*.json; do
  out="$(imp "imp-fix-$(basename "$f")" "$(jq -c . "$f")" -)"
  assert_eq "$(basename "$f") → valid=true" "true" "$(field "$out" valid)"
  assert_eq "$(basename "$f") → same class" "$(RESULT_FILE="$f" bash "$ROOT/scripts/classify-failure.sh" | sed -n '/^class=/p')" \
    "$(RESULT_FILE="$(field "$out" result-file)" bash "$ROOT/scripts/classify-failure.sh" | sed -n '/^class=/p')"
done
for f in "$FIX"/opencode-*.json; do
  EXECUTION_FILE="$f" MODEL=x/y bash "$ROOT/scripts/adapt-opencode-result.sh" > "$T/adapted.json"
  out="$(imp "imp-adapt-$(basename "$f")" "$(jq -c . "$T/adapted.json")" -)"
  assert_eq "adapter output for $(basename "$f") → valid=true" "true" "$(field "$out" valid)"
  assert_eq "adapter output for $(basename "$f") → same class" \
    "$(RESULT_FILE="$T/adapted.json" bash "$ROOT/scripts/classify-failure.sh" | sed -n '/^class=/p')" \
    "$(RESULT_FILE="$(field "$out" result-file)" bash "$ROOT/scripts/classify-failure.sh" | sed -n '/^class=/p')"
done

section "export → import end to end"
ex="$(RESULT_FILE="$FIX/result-opencode-rate-limit.json" bash "$EXPORT")"
out="$(imp imp4 "$(field "$ex" result-json)" "$(field "$ex" execution-usage)")"
assert_eq "a rate limit survives the hand-over" "class=rate_limit" \
  "$(RESULT_FILE="$(field "$out" result-file)" bash "$ROOT/scripts/classify-failure.sh" | sed -n '/^class=/p')"
ex="$(RESULT_FILE="$FIX/result-success-cheap.json" EXECUTION_FILE="$T/claude-1000.ndjson" bash "$EXPORT")"
out="$(imp imp5 "$(field "$ex" result-json)" "$(field "$ex" execution-usage)")"
assert_eq "a 1000-event aggregate survives the hand-over" "$(field "$ex" execution-usage)" \
  "$(jq -c . "$(field "$out" execution-file)")"

section "the oversized stand-in hands over evidence too large to carry (#592 F9)"
# tests/mocks/export-result-output-oversized.sh is what agent-implement.yml's
# `evidence_oversized` arm copies over the workspace export script, playing the
# agent that rewrote it (#535). The act scenario only proves anything while the
# payload still exceeds the 128 KiB per-string env cap and still looks like a
# normal success — so check both here, where it costs milliseconds.
out="$(bash "$ROOT/tests/mocks/export-result-output-oversized.sh")"
rj="$(field "$out" result-json)"
assert_eq "is-error=false — the evidence looks fine" "false" "$(field "$out" is-error)"
assert_eq "result-json is a canonical result" "result" "$(printf '%s' "$rj" | jq -r .type)"
assert_eq "it claims a turn the gate must not believe" "1" "$(printf '%s' "$rj" | jq -r .num_turns)"
if (( ${#rj} > 131072 )); then
  pass "result-json is past the 128 KiB env cap"
else
  fail "result-json is past the 128 KiB env cap" "${#rj} bytes"
fi

section "binding"
# The review job's PR number is trusted (found before any agent ran); its head
# SHA is evidence. The gate re-derives both and refuses when they disagree.
bind() { env REVIEW_PR_NUMBER=7 CLAIMED_HEAD_SHA=abc1234567 GATE_FOUND=true GATE_PR_NUMBER=7 GATE_HEAD_SHA=abc1234567 "$@" bash "$BIND"; }
assert_eq "same PR, same head → bound" "true" "$(field "$(bind)" bound)"
assert_eq "bound → empty reason" "" "$(field "$(bind)" reason)"
out="$(bind GATE_HEAD_SHA=def7654321)"
assert_eq "head moved → not bound" "false" "$(field "$out" bound)"
assert_eq "head moved → reason names both heads" "PR head moved: reviewed abc1234, now def7654" "$(field "$out" reason)"
assert_eq "other PR → not bound" "the review job reviewed PR #7, the gate found PR #8" "$(field "$(bind GATE_PR_NUMBER=8)" reason)"
assert_eq "gate found none → not bound" "the gate found no pipeline PR for the issue" "$(field "$(bind GATE_FOUND=false)" reason)"
assert_eq "no claimed head → not bound" "the review job reported no head SHA" "$(field "$(bind CLAIMED_HEAD_SHA=)" reason)"
assert_eq "gate reports no head SHA → not bound" "the gate found PR #7 but it reports no head SHA" \
  "$(field "$(bind GATE_HEAD_SHA=)" reason)"
rc=0; env REVIEW_PR_NUMBER= bash "$BIND" >/dev/null 2>&1 || rc=$?
assert_eq "missing REVIEW_PR_NUMBER → exit 2" "2" "$rc"

: > "$T/bindout"
env REVIEW_PR_NUMBER=7 CLAIMED_HEAD_SHA=abc1234567 GATE_FOUND=true GATE_PR_NUMBER=7 GATE_HEAD_SHA=abc1234567 \
  GITHUB_OUTPUT="$T/bindout" bash "$BIND" >/dev/null
assert_eq "writes exactly two single-line outputs" "2" "$(wc -l < "$T/bindout" | tr -d ' ')"

section "binding: hostile evidence never forges \$GITHUB_OUTPUT (#571 N3)"
# A 7-char CLAIMED_HEAD_SHA of newline+"bound=" survives the ${claimed:0:7}
# truncation unchanged, so without a shape guard it would append a forged
# bound=... line once embedded in the reason text (overriding the real
# bound=false emitted ahead of it).
evil=$'\nbound='
out="$(bind CLAIMED_HEAD_SHA="$evil" GATE_HEAD_SHA=def7654321)"
assert_eq "malformed head SHA → not bound" "false" "$(field "$out" bound)"
assert_eq "injected newline never produces a second bound= line" "1" "$(grep -c '^bound=' <<< "$out")"
rc=0; out="$(env REVIEW_PR_NUMBER=$'7\nbound=true' CLAIMED_HEAD_SHA=abc1234567 GATE_FOUND=true GATE_PR_NUMBER=7 GATE_HEAD_SHA=abc1234567 bash "$BIND" 2>&1)" || rc=$?
assert_eq "malformed REVIEW_PR_NUMBER → exit 0 (fails closed, not a usage error)" "0" "$rc"
assert_eq "malformed REVIEW_PR_NUMBER → not bound" "false" "$(field "$out" bound)"
assert_eq "injected newline in REVIEW_PR_NUMBER never produces a second bound= line" "1" "$(grep -c '^bound=' <<< "$out")"
out="$(bind GATE_PR_NUMBER=$'7\nbound=true')"
assert_eq "malformed GATE_PR_NUMBER → not bound" "false" "$(field "$out" bound)"
assert_eq "injected newline in GATE_PR_NUMBER never produces a second bound= line" "1" "$(grep -c '^bound=' <<< "$out")"
out="$(bind GATE_HEAD_SHA="$evil")"
assert_eq "malformed GATE_HEAD_SHA → not bound" "false" "$(field "$out" bound)"
assert_eq "injected newline in GATE_HEAD_SHA never produces a second bound= line" "1" "$(grep -c '^bound=' <<< "$out")"

section "block reasons"
block() { local log="$T/gh.log"; : > "$log"; env PATH="$MOCKS:$PATH" GH_MOCK_LOG="$log" REPO=o/r ISSUE_NUMBER=42 PR_NUMBER=100 FOUND=true VERDICT=approve "$@" bash "$BLOCK" >/dev/null; cat "$log"; }
calls="$(block BINDING_REASON='PR head moved: reviewed abc1234, now def7654')"
if [[ "$calls" == *'Auto-merge held: verdict not bound to the PR head — PR head moved: reviewed abc1234, now def7654'* ]]; then pass "binding failure is the reason"; else fail "binding failure is the reason" "$calls"; fi
calls="$(block PLAN_COVERAGE=partial)"
if [[ "$calls" == *'Auto-merge held: plan coverage on the final head is partial'* ]]; then pass "coverage is the reason"; else fail "coverage is the reason" "$calls"; fi
calls="$(block VERDICT=block BINDING_REASON=x)"
if [[ "$calls" == *'agent review verdict: block (gate 4)'* ]]; then pass "a non-approve verdict still wins"; else fail "a non-approve verdict still wins" "$calls"; fi
calls="$(block PLAN_COVERAGE=complete ENVELOPE=fail ENVELOPE_REASON=checks)"
if [[ "$calls" == *'merge-envelope failed: checks'* ]]; then pass "complete coverage falls through to the envelope"; else fail "complete coverage falls through to the envelope" "$calls"; fi
calls="$(block MODE=human-merge PLAN_COVERAGE=partial)"
if [[ "$calls" == *'Review held: plan coverage on the final head is partial. PR stays draft for human review.'* ]]; then pass "human-merge: partial coverage is the reason (#568)"; else fail "human-merge: partial coverage is the reason (#568)" "$calls"; fi
if [[ "$calls" == *'--add-label ai:review-blocked'* ]]; then pass "human-merge: partial coverage labels ai:review-blocked (#568)"; else fail "human-merge: partial coverage labels ai:review-blocked (#568)" "$calls"; fi
calls="$(block MODE=human-merge VERDICT=block PLAN_COVERAGE=partial)"
if [[ "$calls" == *'Review held: agent review verdict: block (gate 4)'* ]]; then pass "human-merge: a non-approve verdict still wins over coverage (#568)"; else fail "human-merge: a non-approve verdict still wins over coverage (#568)" "$calls"; fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
