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
case "\$1" in
  list) cat "$d/list.json" ;;
  get) cat "$d/get.json" ;;
  create|update)
    if [[ -f "$d/pb.fail" ]]; then echo "Error: rejected \$*" >&2; exit 1; fi ;;
esac
EOF
  # ssh mock: records host, then runs the remote command locally (with a pct
  # mock on PATH), so quoting is tested by behaviour, not by string.
  cat > "$d/bin/ssh" <<EOF
#!/usr/bin/env bash
[[ "\$1" == -- ]] && { echo "dashdash" >> "$d/ssh.log"; shift; }
printf 'host=%s\n' "\$1" >> "$d/ssh.log"
code="\$(cat "$d/ssh.exit")"
[[ "\$code" == 0 ]] || exit "\$code"
PATH="$d/bin:\$PATH" bash -c "\$2"
EOF
  cat > "$d/bin/pct" <<EOF
#!/usr/bin/env bash
printf 'pct %s %s\n' "\$1" "\$2" >> "$d/ssh.log"
shift 3
exec "\$@"
EOF
  chmod +x "$d/bin/passbolt" "$d/bin/ssh" "$d/bin/pct"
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

file_mode() { stat -c %a "$1"; }

section store_to_ssh_target_with_spaces_writes_600
setup "$FAKE" '[]'
mkdir -p "$TMP/case/out dir"; tgt="$TMP/case/out dir/tok file"
printf 'old' > "$tgt"; chmod 644 "$tgt"
run_store "X" --to "h:$tgt"
assert_eq "$RC" 0 "exit 0"
assert_eq "$(cat "$tgt")" "$FAKE" "token written to the path with spaces"
assert_eq "$(file_mode "$tgt")" 600 "existing 644 file tightened to 600"
assert_contains "$(cat "$TMP/case/ssh.log")" "dashdash" "ssh gets -- before the host"
assert_contains "$(cat "$TMP/case/ssh.log")" "host=h" "ssh host"
assert_contains "$OUT" "written to h:$tgt" "prints target line"

section store_to_pct_target_with_quote_writes_600
setup "$FAKE" '[]'
mkdir -p "$TMP/case/it's"; tgt="$TMP/case/it's/dispatch-pat"
run_store "X" --to "pct:142@cirrus-pve:$tgt"
assert_eq "$RC" 0 "exit 0"
assert_eq "$(cat "$tgt")" "$FAKE" "token written through pct"
assert_eq "$(file_mode "$tgt")" 600 "mode 600"
assert_contains "$(cat "$TMP/case/ssh.log")" "host=cirrus-pve" "ssh to the pve host"
assert_contains "$(cat "$TMP/case/ssh.log")" "pct exec 142" "pct exec on the container"

section bad_targets_exit_64_before_passbolt
setup "$FAKE" '[]'
run_store "X" --to "h:relative/path"
assert_eq "$RC" 64 "relative path exit 64"
run_store "X" --to "-oProxyCommand=x:/tmp/x"
assert_eq "$RC" 64 "dash host exit 64"
assert_eq "$(pb_log)" "" "passbolt not called"

section target_failure_exits_5_and_clears
setup "$FAKE" '[]' 1
run_store "X" --to h:/tmp/x
assert_eq "$RC" 5 "exit 5"
assert_contains "$OUT" "Passbolt already updated" "says passbolt is done"
assert_contains "$OUT" "--from-passbolt --to h:/tmp/x" "names the working recovery command"
assert_eq "$([[ -f $TMP/case/cleared ]] && echo yes)" yes "clipboard cleared"

section from_passbolt_writes_target_only
setup "" '[{"id":"abc-1"}]'
printf '{"password":"%s"}' "$FAKE" > "$TMP/case/get.json"
tgt="$TMP/case/recovered"
run_store "X" --from-passbolt --to "h:$tgt"
assert_eq "$RC" 0 "exit 0"
assert_eq "$(cat "$tgt")" "$FAKE" "token from passbolt written"
assert_contains "$(pb_log)" "get resource --id abc-1" "reads by id"
assert_not_contains "$(pb_log)" "update resource" "no passbolt write"
assert_not_contains "$(pb_log)" "create resource" "no passbolt create"

section from_passbolt_needs_to
setup "" '[{"id":"abc-1"}]'
run_store "X" --from-passbolt
assert_eq "$RC" 64 "exit 64"

section passbolt_error_hides_its_stderr
setup "$FAKE" '[]'
touch "$TMP/case/pb.fail"
run_store "X"
assert_eq "$RC" 4 "exit 4"
assert_contains "$OUT" "passbolt create failed" "fixed message"

section usage_without_name_exits_64
setup "$FAKE" '[]'
run_store
assert_eq "$RC" 64 "exit 64"

section token_never_printed
assert_not_contains "$ALL_OUT" "FAKE123" "no case printed the token"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
