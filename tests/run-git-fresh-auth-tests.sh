#!/usr/bin/env bash
#
# run-git-fresh-auth-tests.sh — Layer-1 tests for scripts/lib/git-fresh-auth.sh
# (#1026). No network: the header test talks to a local Python listener only.
#
# Usage: tests/run-git-fresh-auth-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
#
# Each case runs in its own subshell on purpose, so its exports cannot leak into
# the next case; the GIT_CONFIG_KEY_n names are set by the sourced lib.
# shellcheck disable=SC2030,SC2031,SC2153
set -euo pipefail
IFS=$'\n\t'
unset GITHUB_OUTPUT GITHUB_SERVER_URL GIT_CONFIG_COUNT GIT_PUSH_TOKEN \
  http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/git-fresh-auth.sh"
T="$(mktemp -d)"
SERVER_PID=''
cleanup() {
  if [[ -n "$SERVER_PID" ]]; then kill "$SERVER_PID" 2>/dev/null || true; fi
  rm -rf "$T"
}
trap cleanup EXIT

PASS=0
FAIL=0
FAIL_NAMES=()

section() { printf '\n── %s ──\n' "$1"; }
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}
assert_eq() {
  if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1" "expected: $2 | actual: $3"; fi
}

# Every case runs in its own subshell, so the exports of one case never leak
# into the next. The lib is sourced inside it; a missing lib fails the case.
# The function is never called inside $(...): its exports would die with that
# subshell. Its stdout goes to a file instead.

section "empty token exports nothing"
got="$(
  # shellcheck source=scripts/lib/git-fresh-auth.sh
  source "$LIB" || exit 1
  git_fresh_auth_export '' > "$T/empty.out"
  printf '%s|%s' "${GIT_CONFIG_COUNT-unset}" "$(cat "$T/empty.out")"
)" || got='lib missing'
assert_eq "export_empty_token_exports_nothing" "unset|" "$got"

section "a token exports three pairs"
got="$(
  # shellcheck source=scripts/lib/git-fresh-auth.sh
  source "$LIB" || exit 1
  export GITHUB_SERVER_URL=https://github.com
  git_fresh_auth_export tok123 > /dev/null
  printf '%s\n' "$GIT_CONFIG_COUNT" "$GIT_CONFIG_KEY_0" "[${GIT_CONFIG_VALUE_0-unset}]" \
    "$GIT_CONFIG_KEY_1" "$GIT_CONFIG_VALUE_1" "$GIT_CONFIG_KEY_2" "$GIT_CONFIG_VALUE_2"
)" || got='lib missing'
want_header="AUTHORIZATION: basic $(printf 'x-access-token:tok123' | base64 -w0)"
want="$(printf '%s\n' 3 'http.https://github.com/.extraheader' '[]' \
  'http.https://github.com/.extraheader' "$want_header" core.hooksPath /dev/null)"
assert_eq "export_sets_three_pairs" "$want" "$got"

section "existing GIT_CONFIG_* pairs are kept"
got="$(
  # shellcheck source=scripts/lib/git-fresh-auth.sh
  source "$LIB" || exit 1
  export GITHUB_SERVER_URL=https://github.com
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=x
  git_fresh_auth_export tok123 > /dev/null
  printf '%s\n' "$GIT_CONFIG_COUNT" "$GIT_CONFIG_KEY_0" "$GIT_CONFIG_VALUE_0" \
    "$GIT_CONFIG_KEY_1" "[$GIT_CONFIG_VALUE_1]" "$GIT_CONFIG_VALUE_2" "$GIT_CONFIG_KEY_3"
)" || got='lib missing'
want="$(printf '%s\n' 4 user.name x 'http.https://github.com/.extraheader' '[]' \
  "$want_header" core.hooksPath)"
assert_eq "export_appends_after_existing_pairs" "$want" "$got"

section "stdout masks the header, never prints the token"
(
  # shellcheck source=scripts/lib/git-fresh-auth.sh
  source "$LIB" || exit 1
  git_fresh_auth_export tok123
) > "$T/mask.out" 2> "$T/mask.err" || : > "$T/mask.out"
b64="$(printf 'x-access-token:tok123' | base64 -w0)"
assert_eq "export_masks_header_not_token" "::add-mask::$b64" "$(cat "$T/mask.out")"
if grep -q tok123 "$T/mask.out" "$T/mask.err"; then
  fail "export_never_prints_the_token" "tok123 found in the lib's output"
else
  pass "export_never_prints_the_token"
fi

section "exactly one Authorization header reaches the server"
# A local listener logs how many Authorization headers each request carried and
# the value of the first. The repo has the header actions/checkout persists,
# with the stale token. Without the override git must send STALE (the control:
# proves the listener sees the persisted header), with it only FRESH.
cat > "$T/server.py" <<'PY'
import sys, http.server
log, portfile = sys.argv[1], sys.argv[2]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        values = self.headers.get_all("Authorization") or []
        with open(log, "a") as f:
            f.write(f"{len(values)} {values[0] if values else ''}\n")
        self.send_response(404); self.end_headers()
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
open(portfile, "w").write(str(srv.server_port))
srv.serve_forever()
PY
python3 "$T/server.py" "$T/requests.log" "$T/port" &
SERVER_PID=$!
for _ in $(seq 50); do [[ -s "$T/port" ]] && break; sleep 0.1; done
port="$(cat "$T/port" 2>/dev/null || printf '')"
base="http://127.0.0.1:$port"
git init -q "$T/hdr"
git -C "$T/hdr" config "http.$base/.extraheader" \
  "AUTHORIZATION: basic $(printf 'x-access-token:STALE' | base64 -w0)"

first_request() { head -1 "$T/requests.log" 2>/dev/null || printf ''; }
decode() { printf '%s' "${1##* }" | base64 -d 2>/dev/null || printf ''; }

: > "$T/requests.log"
(
  cd "$T/hdr"
  GIT_TERMINAL_PROMPT=0 git ls-remote "$base/o/r.git" >/dev/null 2>&1 || true
)
req="$(first_request)"
assert_eq "control: without the override the stale header is sent" \
  "1 x-access-token:STALE" "${req%% *} $(decode "$req")"

: > "$T/requests.log"
(
  cd "$T/hdr"
  # shellcheck source=scripts/lib/git-fresh-auth.sh
  source "$LIB" || exit 1
  export GITHUB_SERVER_URL="$base"
  git_fresh_auth_export FRESH > /dev/null
  GIT_TERMINAL_PROMPT=0 git ls-remote "$base/o/r.git" >/dev/null 2>&1 || true
) || true
req="$(first_request)"
assert_eq "single_authorization_header_sent" "1 x-access-token:FRESH" \
  "${req%% *} $(decode "$req")"
kill "$SERVER_PID" 2>/dev/null || true
SERVER_PID=''

section "repo hooks are disabled"
git init -q "$T/hooks"
printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$T" > "$T/hooks/.git/hooks/pre-commit"
chmod +x "$T/hooks/.git/hooks/pre-commit"
( cd "$T/hooks" && git commit -q --allow-empty -m control )
if [[ -e "$T/hook-ran" ]]; then
  pass "control: the planted hook runs without the override"
else
  fail "control: the planted hook runs without the override"
fi
rm -f "$T/hook-ran"
(
  cd "$T/hooks"
  # shellcheck source=scripts/lib/git-fresh-auth.sh
  source "$LIB" || exit 1
  git_fresh_auth_export tok > /dev/null
  git commit -q --allow-empty -m x
) || true
if [[ -e "$T/hook-ran" ]]; then
  fail "hooks_disabled" "the pre-commit hook ran with the override exported"
elif [[ "$(git -C "$T/hooks" rev-list --count HEAD)" != 2 ]]; then
  fail "hooks_disabled" "the commit under the override did not happen"
else
  pass "hooks_disabled"
fi

section "the override never writes .git/config"
before="$(git -C "$T/hooks" config --local --list | sort)"
(
  cd "$T/hooks"
  # shellcheck source=scripts/lib/git-fresh-auth.sh
  source "$LIB" || exit 1
  git_fresh_auth_export tok > /dev/null
  git status --porcelain >/dev/null
) || true
assert_eq "export_leaves_git_config_untouched" "$before" \
  "$(git -C "$T/hooks" config --local --list | sort)"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
