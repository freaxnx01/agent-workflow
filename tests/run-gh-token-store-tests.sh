#!/usr/bin/env bash
#
# run-gh-token-store-tests.sh — Layer-1 tests for skills/gh-token/scripts/gh-token-store.sh.
#
# The clipboard, passbolt and ssh are replaced by mocks through the script's
# env seams, so no real secret store, clipboard or host is touched.
#
# Usage: tests/run-gh-token-store-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/skills/gh-token/scripts/gh-token-store.sh"
FAKE='github_pat_FAKE123'

PASS=0
FAIL=0
FAIL_NAMES=()

section() { printf '\n── %s ──\n' "$1"; }
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ -n "${2:-}" ]] && printf '    %s\n' "$2"
  return 0
}
assert_eq() { if [[ "$1" == "$2" ]]; then pass "$3"; else fail "$3" "want [$2], got [$1]"; fi; }
assert_contains() { if [[ "$1" == *"$2"* ]]; then pass "$3"; else fail "$3" "missing: $2 in [$1]"; fi; }
assert_not_contains() { if [[ "$1" != *"$2"* ]]; then pass "$3"; else fail "$3" "unexpected: $2"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# setup <clipboard content> <passbolt list json> [ssh exit code]
setup() {
  rm -rf "$TMP/case"; mkdir -p "$TMP/case/bin"
  local d="$TMP/case"
  printf '%b' "$1" > "$d/clip"
  printf '%s' "$2" > "$d/list.json"
  printf '%s' "${3:-0}" > "$d/ssh.exit"
  cat > "$d/bin/passbolt" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$d/pb.log"
if [[ "\$1" == list ]]; then cat "$d/list.json"; fi
EOF
  cat > "$d/bin/ssh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$d/ssh.log"
cat > "$d/ssh.stdin"
exit "\$(cat "$d/ssh.exit")"
EOF
  chmod +x "$d/bin/passbolt" "$d/bin/ssh"
}

# run_store <args...>; sets RC and OUT (stdout+stderr)
run_store() {
  local d="$TMP/case"
  set +e
  OUT="$(GH_TOKEN_STORE_CLIP_READ="cat $d/clip" \
         GH_TOKEN_STORE_CLIP_CLEAR="touch $d/cleared" \
         PASSBOLT_BIN="$d/bin/passbolt" SSH_BIN="$d/bin/ssh" \
         bash "$SCRIPT" "$@" 2>&1)"
  RC=$?
  set -e
  ALL_OUT+="$OUT"$'\n'
}
pb_log() { cat "$TMP/case/pb.log" 2>/dev/null || true; }
ALL_OUT=''

section store_new_resource_creates_in_passbolt
setup "$FAKE\r\n" '[]'
run_store "X"
assert_eq "$RC" 0 "exit 0"
assert_contains "$(pb_log)" "create resource --name X --password $FAKE" "passbolt create called"
assert_eq "$OUT" "stored in Passbolt: X" "prints only the stored line"
assert_eq "$([[ -f $TMP/case/cleared ]] && echo yes)" yes "clipboard cleared"

section store_existing_resource_updates_by_id
setup "$FAKE" '[{"id":"abc-1"}]'
run_store "X"
assert_eq "$RC" 0 "exit 0"
assert_contains "$(pb_log)" "update resource --id abc-1 --password $FAKE" "passbolt update by id"
assert_not_contains "$(pb_log)" "create resource" "no create"

section store_ambiguous_name_exits_3
setup "$FAKE" '[{"id":"a"},{"id":"b"}]'
run_store "X"
assert_eq "$RC" 3 "exit 3"
assert_not_contains "$(pb_log)" "create resource" "no create"
assert_not_contains "$(pb_log)" "update resource" "no update"

section store_bad_clipboard_exits_2
setup "" '[]'
run_store "X"
assert_eq "$RC" 2 "empty clipboard exit 2"
assert_eq "$(pb_log)" "" "passbolt not called (empty)"
setup 'hello world\nsecond' '[]'
run_store "X"
assert_eq "$RC" 2 "text clipboard exit 2"
assert_contains "$OUT" "clipboard does not look like a GitHub token" "message"
assert_eq "$(pb_log)" "" "passbolt not called (text)"

section store_to_ssh_target_pipes_token_on_stdin
setup "$FAKE" '[]'
run_store "X" --to h:/etc/x
assert_eq "$RC" 0 "exit 0"
assert_eq "$(cat "$TMP/case/ssh.log")" "h umask 077; touch /etc/x && chmod 600 /etc/x && cat > /etc/x" "ssh command enforces 600 on existing file"
assert_eq "$(cat "$TMP/case/ssh.stdin")" "$FAKE" "token on stdin"
assert_contains "$OUT" "written to h:/etc/x" "prints target line"

section store_to_pct_target
setup "$FAKE" '[]'
run_store "X" --to pct:142@cirrus-pve:/etc/gh-runner/dispatch-pat
assert_eq "$RC" 0 "exit 0"
assert_eq "$(cat "$TMP/case/ssh.log")" \
  "cirrus-pve pct exec 142 -- sh -c 'umask 077; touch /etc/gh-runner/dispatch-pat && chmod 600 /etc/gh-runner/dispatch-pat && cat > /etc/gh-runner/dispatch-pat'" "pct ssh command enforces 600"
assert_eq "$(cat "$TMP/case/ssh.stdin")" "$FAKE" "token on stdin"

section target_failure_exits_5_and_clears
setup "$FAKE" '[]' 1
run_store "X" --to h:/etc/x
assert_eq "$RC" 5 "exit 5"
assert_contains "$OUT" "Passbolt already updated" "says passbolt is done"
assert_eq "$([[ -f $TMP/case/cleared ]] && echo yes)" yes "clipboard cleared"

section usage_without_name_exits_64
setup "$FAKE" '[]'
run_store
assert_eq "$RC" 64 "exit 64"

section token_never_printed
assert_not_contains "$ALL_OUT" "FAKE123" "no case printed the token"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
