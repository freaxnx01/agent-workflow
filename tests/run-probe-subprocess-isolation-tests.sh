#!/usr/bin/env bash
#
# run-probe-subprocess-isolation-tests.sh — Layer-1 tests for
# scripts/probe-subprocess-isolation.sh (#835). Every external command is a mock
# on a PATH that holds nothing else, so a missing mock reads as "not installed".
#
# Usage: tests/run-probe-subprocess-isolation-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/probe-subprocess-isolation.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '%s\n' "$2" | sed 's/^/      /'; return 0; }
# shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
assert_contains()     { [[ "$1" == *"$2"* ]] && pass "$3" || fail "$3" "missing: $2"$'\n'"got: $1"; }
# shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
assert_not_contains() { [[ "$1" != *"$2"* ]] && pass "$3" || fail "$3" "unexpected: $2"$'\n'"got: $1"; }
# shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
assert_eq()           { [[ "$1" == "$2" ]] && pass "$3" || fail "$3" "want: $2"$'\n'"got: $1"; }

# make_bin <dir> <tool>... — mocks; each logs "<tool> <args>" to $CALLS.
make_bin() {
  local dir="$1"; shift
  mkdir -p "$dir"
  local tool
  for tool in "$@"; do
    # shellcheck disable=SC2016  # mock bodies are written literally; they expand when run
    case "$tool" in
      uname) printf '#!%s\necho "${MOCK_UNAME:-Linux}"\n' "$BASH" > "$dir/uname" ;;
      bwrap) printf '#!%s\necho "bwrap $*" >> "$CALLS"\n[[ "${MOCK_BWRAP_RC:-0}" == 0 ]] || echo "bwrap: setting up uid map: Permission denied" >&2\nexit "${MOCK_BWRAP_RC:-0}"\n' "$BASH" > "$dir/bwrap" ;;
      *)     printf '#!%s\necho "%s $*" >> "$CALLS"\n' "$BASH" "$tool" > "$dir/$tool" ;;
    esac
    chmod +x "$dir/$tool"
  done
}

# run_case <name> <runner-environment> <tools...> — sets OUT (stdout+stderr and
# the call log), ENV_FILE and OUTPUT_FILE (paths), RC.
run_case() {
  local name="$1" runner_env="$2"; shift 2
  local bin="$T/$name/bin"; export CALLS="$T/$name/calls"
  ENV_FILE="$T/$name/github_env"; OUTPUT_FILE="$T/$name/github_output"
  make_bin "$bin" uname "$@"
  : > "$CALLS"; : > "$ENV_FILE"; : > "$OUTPUT_FILE"
  RC=0
  OUT="$(env -i PATH="$bin" CALLS="$CALLS" RUNNER_ENVIRONMENT="$runner_env" \
           GITHUB_ENV="$ENV_FILE" GITHUB_OUTPUT="$OUTPUT_FILE" \
           MOCK_UNAME="${MOCK_UNAME:-Linux}" MOCK_BWRAP_RC="${MOCK_BWRAP_RC:-0}" \
           ${SCRUB+CLAUDE_CODE_SUBPROCESS_ENV_SCRUB="$SCRUB"} \
           "$BASH" "$SCRIPT" 2>&1)" || RC=$?
  OUT="$OUT"$'\n'"$(cat "$CALLS")"
}

# decided <file> <key> — the value that wins: the last line for the key.
decided() { grep "^$2=" "$1" | tail -n 1 | cut -d= -f2; }

printf 'bwrap usable (self-hosted)\n'
run_case self-ok self-hosted bwrap socat
assert_eq       "$RC" "0"                                           "exits 0"
assert_eq       "$(decided "$ENV_FILE" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB)" "1" "GITHUB_ENV gets scrub 1"
assert_eq       "$(decided "$OUTPUT_FILE" scrub)" "1"               "output scrub=1"
assert_contains "$OUT" "--unshare-user --unshare-pid"               "probe uses the CLI's namespace flags"
assert_contains "$OUT" "--proc /proc"                               "probe mounts a fresh /proc like the CLI"
assert_not_contains "$OUT" "::warning::"                            "no warning"

printf 'bwrap usable (hosted)\n'
run_case hosted-ok github-hosted bwrap socat
assert_eq       "$(decided "$ENV_FILE" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB)" "1" "hosted with bwrap → 1"

printf 'bwrap missing (self-hosted)\n'
run_case self-missing self-hosted socat
assert_eq       "$RC" "0"                                           "exits 0"
assert_eq       "$(decided "$ENV_FILE" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB)" "0" "GITHUB_ENV gets scrub 0"
assert_eq       "$(decided "$OUTPUT_FILE" scrub)" "0"               "output scrub=0"
assert_contains "$OUT" "::warning::subprocess env scrub OFF"        "warns that the scrub is off"
assert_contains "$OUT" "exposed to the agent's subprocesses"        "warning says the token is exposed"
assert_contains "$OUT" "install bubblewrap and socat"               "self-hosted warning says what to install"
assert_contains "$OUT" "unprivileged user namespaces"               "self-hosted warning names the userns setting"

printf 'bwrap missing (hosted)\n'
run_case hosted-missing github-hosted socat
assert_eq       "$(decided "$ENV_FILE" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB)" "0" "hosted without bwrap → 0"
assert_contains "$OUT" "Set up subprocess isolation"                "hosted warning points at the setup step"

printf 'bwrap present, probe fails\n'
MOCK_BWRAP_RC=1 run_case self-broken self-hosted bwrap socat
assert_eq       "$RC" "0"                                           "exits 0"
assert_eq       "$(decided "$ENV_FILE" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB)" "0" "GITHUB_ENV gets scrub 0"
assert_contains "$OUT" "::warning::subprocess env scrub OFF"        "warns that the scrub is off"
assert_contains "$OUT" "cannot create a sandbox"                    "warning says bwrap is unusable"
assert_contains "$OUT" "Permission denied"                          "bwrap's own error is logged"

printf 'bwrap usable, socat missing\n'
run_case self-nosocat self-hosted bwrap
assert_eq       "$RC" "0"                                           "exits 0"
assert_eq       "$(decided "$ENV_FILE" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB)" "0" "GITHUB_ENV gets scrub 0"
assert_eq       "$(decided "$OUTPUT_FILE" scrub)" "0"               "output scrub=0"
assert_contains "$OUT" "::warning::subprocess env scrub OFF"        "warns that the scrub is off"
assert_contains "$OUT" "socat is not installed"                     "warning names socat"

printf 'opt-out\n'

SCRUB=0 run_case optout self-hosted bwrap socat
assert_eq       "$(decided "$ENV_FILE" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB)" "0" "opt-out → 0"
assert_contains "$OUT" "opted out"                                  "opt-out says so"
assert_not_contains "$OUT" "bwrap --"                               "opt-out does not probe"

printf 'non-Linux\n'
MOCK_UNAME=Darwin run_case darwin github-hosted bwrap socat
assert_eq       "$(decided "$ENV_FILE" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB)" "0" "non-Linux → 0"
assert_contains "$OUT" "::warning::"                                "non-Linux warns"

printf 'safe default first\n'
run_case order self-hosted bwrap socat
assert_eq       "$(head -n 1 "$ENV_FILE")" "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=0" "0 is written before probing"

printf 'no GITHUB_ENV (local run)\n'
rc=0; env -i PATH="$T/self-ok/bin" CALLS="$T/self-ok/calls" "$BASH" "$SCRIPT" >/dev/null 2>&1 || rc=$?
assert_eq       "$rc" "0"                                           "runs without GITHUB_ENV/GITHUB_OUTPUT"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
