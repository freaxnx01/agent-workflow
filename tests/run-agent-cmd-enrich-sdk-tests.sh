#!/usr/bin/env bash
#
# run-agent-cmd-enrich-sdk-tests.sh — Layer-1 fixture tests for
# scripts/lib/agent-cmd-enrich-sdk.sh (no network; a stub `node` on PATH
# stands in for the SDK runner, so this is hermetic).
#
# Usage: tests/run-agent-cmd-enrich-sdk-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMPDIR_T="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_T"' EXIT

PASS=0
FAIL=0
FAIL_NAMES=()

if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
  C_GREEN=$'\033[32m'; C_RED=$'\033[31m'; C_DIM=$'\033[2m'; C_OFF=$'\033[0m'
else
  C_GREEN=''; C_RED=''; C_DIM=''; C_OFF=''
fi

section() { printf '\n%s── %s ──%s\n' "$C_DIM" "$1" "$C_OFF"; }
pass() { PASS=$((PASS + 1)); printf '  %s✓%s %s\n' "$C_GREEN" "$C_OFF" "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  %s✗%s %s\n' "$C_RED" "$C_OFF" "$1"
  [ $# -gt 1 ] && printf '      %s\n' "$2"
  return 0
}

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    pass "$name"
  else
    fail "$name" "expected: $expected | actual: $actual"
  fi
}

WRAPPER="$ROOT/scripts/lib/agent-cmd-enrich-sdk.sh"

# A `node` stub on PATH: records the runner path, the env the runner would
# see and the prompt file, exits $STUB_RC.
mkdir -p "$TMPDIR_T/bin"
cat > "$TMPDIR_T/bin/node" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'runner=%s\n' "$1"
  printf 'key=%s\n' "${ANTHROPIC_API_KEY-unset}"
  printf 'oauth=%s\n' "${CLAUDE_CODE_OAUTH_TOKEN-unset}"
  printf 'autopilot_key=%s\n' "${AUTOPILOT_ANTHROPIC_API_KEY-unset}"
  printf 'model=%s\n' "$MODEL"
  printf 'turns=%s\n' "$MAX_TURNS"
  printf 'tools=%s\n' "$ALLOWED_TOOLS"
  printf 'sources=%s\n' "$SETTING_SOURCES"
  printf 'output=%s\n' "$OUTPUT_FILE"
} > "$NODE_STUB_ENV"
cp "$PROMPT_FILE" "$NODE_STUB_PROMPT"
exit "${STUB_RC:-0}"
STUB
chmod +x "$TMPDIR_T/bin/node"
export PATH="$TMPDIR_T/bin:$PATH"
export NODE_STUB_ENV="$TMPDIR_T/env" NODE_STUB_PROMPT="$TMPDIR_T/prompt"
export AUTOPILOT_LOG_DIR="$TMPDIR_T/logs"
export AUTOPILOT_ANTHROPIC_API_KEY='sk-test-key'
export CLAUDE_CODE_OAUTH_TOKEN='oauth-test'
unset MODEL ENRICH_ACCEPT_LOW ENRICH_MAX_TURNS ENRICH_SDK_RUNNER

field() { sed -n "s/^$1=//p" "$NODE_STUB_ENV"; }

section "the prompt"

rc=0; "$WRAPPER" 758 || rc=$?
assert_eq "returns 0 when the runner succeeds" "0" "$rc"
assert_eq "prompt is the headless enrich command" "/enrich 758 --quick --headless --autopilot" "$(cat "$NODE_STUB_PROMPT")"
rc=0; ENRICH_ACCEPT_LOW=1 "$WRAPPER" 758 || rc=$?
assert_eq "ENRICH_ACCEPT_LOW=1 adds --accept-low" "/enrich 758 --quick --headless --autopilot --accept-low" "$(cat "$NODE_STUB_PROMPT")"
for v in 0 yes ''; do
  rc=0; ENRICH_ACCEPT_LOW="$v" "$WRAPPER" 758 || rc=$?
  assert_eq "ENRICH_ACCEPT_LOW='$v' stays strict" "/enrich 758 --quick --headless --autopilot" "$(cat "$NODE_STUB_PROMPT")"
done

section "the runner env"

"$WRAPPER" 758
assert_eq "runs the SDK runner" "$ROOT/scripts/lib/../sdk-runner/run-agent-sdk.mjs" "$(field runner)"
assert_eq "maps the key to ANTHROPIC_API_KEY" "sk-test-key" "$(field key)"
assert_eq "drops the OAuth token" "unset" "$(field oauth)"
assert_eq "does not pass AUTOPILOT_ANTHROPIC_API_KEY on" "unset" "$(field autopilot_key)"
assert_eq "loads user, project and local settings" "user,project,local" "$(field sources)"
assert_eq "default model is Sonnet" "claude-sonnet-5" "$(field model)"
assert_eq "default turn budget" "300" "$(field turns)"
assert_eq "tool allowlist matches the CLI wrapper" "Edit,Write,Read,Glob,Grep,MultiEdit,TodoWrite,Bash" "$(field tools)"
assert_eq "execution log path" "$AUTOPILOT_LOG_DIR/enrich-758.json" "$(field output)"
assert_eq "the log dir is private (the full execution log holds repo contents)" "700" \
  "$(stat -c '%a' "$AUTOPILOT_LOG_DIR" 2>/dev/null || stat -f '%OLp' "$AUTOPILOT_LOG_DIR")"

MODEL=claude-opus-5 ENRICH_MAX_TURNS=120 "$WRAPPER" 758
assert_eq "MODEL overrides the default" "claude-opus-5" "$(field model)"
assert_eq "ENRICH_MAX_TURNS overrides the budget" "120" "$(field turns)"
MODEL=claude-fable-5-1 "$WRAPPER" 758 2>/dev/null
assert_eq "a blocked model falls back" "claude-sonnet-5" "$(field model)"
ENRICH_SDK_RUNNER=/x/runner.mjs "$WRAPPER" 758
assert_eq "ENRICH_SDK_RUNNER overrides the runner" "/x/runner.mjs" "$(field runner)"

section "exit status"

rc=0; STUB_RC=75 "$WRAPPER" 758 || rc=$?
assert_eq "a billing refusal (75) passes through" "75" "$rc"
rc=0; STUB_RC=1 "$WRAPPER" 758 || rc=$?
assert_eq "a runner failure passes through" "1" "$rc"

section "the log directory"

mkdir -p "$TMPDIR_T/tmp"
chmod 755 "$TMPDIR_T/tmp"
env -u AUTOPILOT_LOG_DIR TMPDIR="$TMPDIR_T/tmp" "$WRAPPER" 758
out_path="$(field output)"
case "$out_path" in
  "$TMPDIR_T/tmp/agent-workflow-enrich."??????"/enrich-758.json") pass "without AUTOPILOT_LOG_DIR the output lands in a fresh mktemp dir" ;;
  *) fail "without AUTOPILOT_LOG_DIR the output lands in a fresh mktemp dir" "was: $out_path" ;;
esac
assert_eq "the inherited temp dir keeps its mode" "755" "$(stat -c %a "$TMPDIR_T/tmp")"
assert_eq "the fallback dir is private" "700" "$(stat -c %a "$(dirname "$out_path")")"
assert_eq "the prompt file is private" "600" "$(stat -c %a "$(dirname "$out_path")/enrich-758.prompt")"
mkdir -p "$TMPDIR_T/tmp/agent-workflow-enrich"
env -u AUTOPILOT_LOG_DIR TMPDIR="$TMPDIR_T/tmp" "$WRAPPER" 758
case "$(field output)" in
  "$TMPDIR_T/tmp/agent-workflow-enrich/"*) fail "a pre-created predictable dir is never used" "was: $(field output)" ;;
  *) pass "a pre-created predictable dir is never used" ;;
esac

section "usage"

rc=0; "$WRAPPER" >/dev/null 2>&1 || rc=$?
assert_eq "missing issue number is a usage error" "2" "$rc"
rc=0; "$WRAPPER" abc >/dev/null 2>&1 || rc=$?
assert_eq "non-numeric issue is a usage error" "2" "$rc"
rm -f "$NODE_STUB_ENV"
rc=0; AUTOPILOT_ANTHROPIC_API_KEY='' "$WRAPPER" 758 >/dev/null 2>&1 || rc=$?
assert_eq "a missing key exits 2" "2" "$rc"
if [[ -e "$NODE_STUB_ENV" ]]; then fail "a missing key never starts the runner"; else pass "a missing key never starts the runner"; fi
if grep -rq 'sk-test-key' "$AUTOPILOT_LOG_DIR"; then fail "the key is not written to the log dir"; else pass "the key is not written to the log dir"; fi

printf '\n%s──────────%s\n' "$C_DIM" "$C_OFF"
printf 'passed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
