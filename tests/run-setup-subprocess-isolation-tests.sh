#!/usr/bin/env bash
#
# run-setup-subprocess-isolation-tests.sh — Layer-1 tests for
# scripts/setup-subprocess-isolation.sh (#835). Every external command is a mock
# on a PATH that holds nothing else, so a missing mock reads as "not installed".
#
# Usage: tests/run-setup-subprocess-isolation-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/setup-subprocess-isolation.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '%s\n' "$2" | sed 's/^/      /'; return 0; }
# shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
assert_contains()     { [[ "$1" == *"$2"* ]] && pass "$3" || fail "$3" "missing: $2"$'\n'"got: $1"; }
# shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
assert_not_contains() { [[ "$1" != *"$2"* ]] && pass "$3" || fail "$3" "unexpected: $2"$'\n'"got: $1"; }

# make_bin <dir> <tool>... — mocks; each logs "<tool> <args>" to $CALLS.
make_bin() {
  local dir="$1"; shift
  mkdir -p "$dir"
  local tool
  for tool in "$@"; do
    # shellcheck disable=SC2016  # mock bodies are written literally; they expand when run
  case "$tool" in
      uname)   printf '#!%s\necho "${MOCK_UNAME:-Linux}"\n' "$BASH" > "$dir/uname" ;;
      sudo)    printf '#!%s\necho "sudo $*" >> "$CALLS"\nexec "$@"\n' "$BASH" > "$dir/sudo" ;;
      apt-get) printf '#!%s\necho "apt-get $*" >> "$CALLS"\nexit "${MOCK_APT_RC:-0}"\n' "$BASH" > "$dir/apt-get" ;;
      *)       printf '#!%s\necho "%s $*" >> "$CALLS"\n' "$BASH" "$tool" > "$dir/$tool" ;;
    esac
    chmod +x "$dir/$tool"
  done
}

# run_case <name> <runner-environment> <tools...> — prints stdout+stderr, then
# "rc=<n>", then the call log.
run_case() {
  local name="$1" runner_env="$2"; shift 2
  local bin="$T/$name/bin"; export CALLS="$T/$name/calls"
  make_bin "$bin" uname sleep "$@"
  : > "$CALLS"
  local out rc=0
  out="$(env -i PATH="$bin" CALLS="$CALLS" RUNNER_ENVIRONMENT="$runner_env" \
           USERNS_SYSCTL="${USERNS_SYSCTL:-$T/no-such-sysctl}" \
           MOCK_UNAME="${MOCK_UNAME:-Linux}" MOCK_APT_RC="${MOCK_APT_RC:-0}" \
           ${SCRUB+CLAUDE_CODE_SUBPROCESS_ENV_SCRUB="$SCRUB"} \
           "$BASH" "$SCRIPT" 2>&1)" || rc=$?
  printf '%s\nrc=%s\n%s\n' "$out" "$rc" "$(cat "$CALLS")"
}

touch "$T/sysctl-present"

printf 'opt-out\n'
out="$(SCRUB=0 run_case optout github-hosted sudo apt-get sysctl)"
assert_contains     "$out" "rc=0"                       "opt-out exits 0"
assert_contains     "$out" "opted out"                  "opt-out says so"
assert_not_contains "$out" "apt-get install"            "opt-out installs nothing"

printf 'non-Linux\n'
out="$(MOCK_UNAME=Darwin run_case darwin github-hosted sudo apt-get sysctl)"
assert_contains     "$out" "rc=0"                       "non-Linux exits 0"
assert_not_contains "$out" "apt-get"                    "non-Linux installs nothing"

printf 'hosted\n'
out="$(USERNS_SYSCTL="$T/sysctl-present" run_case hosted github-hosted sudo apt-get sysctl)"
assert_contains     "$out" "rc=0"                                                  "hosted exits 0"
assert_contains     "$out" "apt-get install -y --no-install-recommends bubblewrap socat" "hosted installs bubblewrap + socat"
assert_contains     "$out" "sysctl -w kernel.apparmor_restrict_unprivileged_userns=0"    "hosted lifts the AppArmor userns limit"

printf 'hosted, no AppArmor sysctl\n'
out="$(run_case hosted-nosysctl github-hosted sudo apt-get sysctl)"
assert_not_contains "$out" "sysctl -w"                  "no sysctl file → sysctl not called"

printf 'hosted, install fails\n'
out="$(MOCK_APT_RC=100 USERNS_SYSCTL="$T/sysctl-present" run_case hosted-fail github-hosted sudo apt-get sysctl)"
assert_contains     "$out" "rc=0"                       "failed install still exits 0"
assert_contains     "$out" "::warning::"                "failed install warns"
assert_not_contains "$out" "sysctl -w"                  "failed install skips the sysctl"
assert_contains     "$(grep -c '^sleep ' <<< "$out")" "2" "3 failed tries sleep twice, not after the last"

printf 'hosted, no sudo\n'
out="$(run_case hosted-nosudo github-hosted apt-get)"
assert_contains     "$out" "rc=0"                       "no sudo exits 0"
assert_contains     "$out" "::warning::"                "no sudo warns"

printf 'self-hosted, bwrap missing\n'
out="$(USERNS_SYSCTL="$T/sysctl-present" run_case self-nobwrap self-hosted sudo apt-get sysctl)"
assert_contains     "$out" "rc=0"                       "self-hosted exits 0"
assert_not_contains "$out" "apt-get"                    "self-hosted installs nothing"
assert_not_contains "$out" "sysctl"                     "self-hosted changes no kernel setting"
assert_contains     "$out" "::warning::"                "self-hosted without bwrap warns"
assert_contains     "$out" "RUNNER-REQUIREMENTS.md"     "warning points at the runner contract"

printf 'self-hosted, bwrap present\n'
out="$(run_case self-bwrap self-hosted bwrap)"
assert_contains     "$out" "rc=0"                       "self-hosted with bwrap exits 0"
assert_not_contains "$out" "::warning::"                "self-hosted with bwrap does not warn"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
