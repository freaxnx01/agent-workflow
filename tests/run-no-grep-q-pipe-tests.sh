#!/usr/bin/env bash
#
# run-no-grep-q-pipe-tests.sh — guard for #660 and #831.
#
# `producer | grep -q` under `set -o pipefail` is a flaky false failure:
# grep -q exits on the first match, the producer takes SIGPIPE (141) before it
# has finished writing, and pipefail turns the successful match into a failed
# condition. Measured on commands/enrich-batch.md (9 KB): 1.45 % of 2000 idle
# runs, 55-59 % under CPU contention, every failure exit status 141. Same class
# as #280 (scripts/classify-turns.sh) and #547. Feed grep a here-string
# instead — no pipe, no writer to signal:
#
#   grep -q -- "$pattern" <<< "$text"
#
# Multi-stage producers capture the earlier stage first:
#
#   grep -qF -- "$pattern" <<< "$(tr -s '[:space:]' ' ' <<< "$text")"
#
# #831 is the same race with other readers that stop before EOF: `grep -m`
# and an `awk` program that calls `exit` (tests/run-enrich-reenrich-doc-tests.sh
# slice() failed most CI runs once commands/enrich.md grew). Same fix:
#
#   awk '... /stop/{exit} ...' <<< "$text"
#
# `grep -q FILE` after a `||` or `&&` is not this shape: grep reads the file
# directly, there is no producer process to kill.
#
# Usage: tests/run-no-grep-q-pipe-tests.sh [DIR]
#   With DIR, scans that directory only and exits — this is how the self-test
#   below drives the guard against fixtures. Without DIR, scans this directory
#   and then runs the self-test.
#
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="$(basename "${BASH_SOURCE[0]}")"

# A pipe into grep carrying a -q flag cluster (-q, -qF, -Eq, -qxF, ...) or
# --quiet. `(^|[^|])` keeps `||` out: that is an or-list, not a pipe.
SHAPE='(^|[^|])\|[[:space:]]*grep([[:space:]]+-[A-Za-z-]+)*[[:space:]]+(-[A-Za-z]*q[A-Za-z]*|--quiet)'
# #831: the same race with grep -m (a flag cluster such as -nEm1 or -m 1) and
# an awk program that calls exit — the section slicers that read whole docs.
# Only a single-line awk is seen; a program continued on the next line is not.
# `| head` is left out on purpose: the race needs a producer that writes in
# several chunks, and the ~90 `| head` sites in the suite cut short outputs.
SHAPE+='|(^|[^|])\|[[:space:]]*grep([[:space:]]+-[A-Za-z-]+)*[[:space:]]+-[A-Za-z]*m'
SHAPE+='|(^|[^|])\|[[:space:]]*awk[^|]*[{;][[:space:]]*exit'

PASS=0
FAIL=0
FAIL_NAMES=()

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}

# scan DIR — report every `| grep -q` hit in DIR/run-*-tests.sh.
# Returns 0 when clean, 1 when at least one runner carries the shape.
scan() {
  local dir="$1" f line
  local hits=()
  while IFS= read -r f; do
    [[ "$(basename "$f")" == "$SELF" ]] && continue
    while IFS= read -r line; do
      hits+=("$(basename "$f"):$line")
    done < <(grep -nE "$SHAPE" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' || true)
  done < <(find "$dir" -maxdepth 1 -type f -name 'run-*-tests.sh' | sort)

  if [[ ${#hits[@]} -eq 0 ]]; then
    return 0
  fi
  printf '      %d pipe(s) into an early-exiting reader; use a here-string (#660, #831):\n' "${#hits[@]}"
  printf '        %s\n' "${hits[@]}"
  return 1
}

# Scan-only mode: the self-test drives the guard through this path.
if [[ $# -gt 0 ]]; then
  scan "$1" && exit 0
  exit 1
fi

printf '\n── the tree ──\n'
if scan "$HERE"; then
  pass "no pipe into an early-exiting reader in run-*-tests.sh"
else
  fail "no pipe into an early-exiting reader in run-*-tests.sh"
fi

# ── Self-test ──────────────────────────────────────────────────────────────
# A guard nobody has seen fail is not a guard. Drive it against fixtures that
# do and do not carry the shape.
printf '\n── the guard itself ──\n'

FIXTURE_DIR="$(mktemp -d)"
trap 'rm -rf "$FIXTURE_DIR"' EXIT

# fixture NAME BODY — a fake runner in its own directory, path echoed.
fixture() {
  local dir
  dir="$(mktemp -d "$FIXTURE_DIR/XXXXXX")"
  printf '%s\n' "$2" > "$dir/$1"
  printf '%s' "$dir"
}

# assert_guard NAME DIR EXPECTED-EXIT
assert_guard() {
  local name="$1" dir="$2" expected="$3" actual=0
  bash "$HERE/$SELF" "$dir" > /dev/null 2>&1 || actual=$?
  if [[ "$actual" -eq "$expected" ]]; then pass "$name"
  else fail "$name" "expected exit $expected | actual exit $actual"; fi
}

assert_guard "fails on a runner with the pipe shape" \
  "$(fixture run-x-tests.sh "printf '%s\\n' \"\$t\" | grep -q foo")" 1

assert_guard "fails on an echo pipe into a -q flag cluster" \
  "$(fixture run-x-tests.sh "echo \"\$t\" | grep -qxF -- \"\$p\"")" 1

assert_guard "fails on --quiet" \
  "$(fixture run-x-tests.sh "cat f | grep --quiet foo")" 1

assert_guard "fails on a pipe into grep -m (#831)" \
  "$(fixture run-x-tests.sh "printf '%s\\n' \"\$t\" | grep -nEm1 -- foo")" 1

assert_guard "fails on a pipe into an awk that exits early (#831)" \
  "$(fixture run-x-tests.sh "printf '%s\\n' \"\$t\" | awk '/a/{f=1} f && /b/{exit} f'")" 1

assert_guard "passes on a pipe into an awk that reads to the end" \
  "$(fixture run-x-tests.sh "printf '%s\\n' \"\$t\" | awk '{print \$1}'")" 0

assert_guard "passes on an early-exit reader fed a here-string" \
  "$(fixture run-x-tests.sh "out=\"\$(head -1 <<< \"\$t\")\"")" 0

assert_guard "passes on a here-string" \
  "$(fixture run-x-tests.sh "grep -q -- \"\$p\" <<< \"\$t\"")" 0

assert_guard "passes on the shape inside a comment" \
  "$(fixture run-x-tests.sh "# printf '%s\\n' \"\$t\" | grep -q foo is the bug")" 0

assert_guard "passes on \"|| grep -q FILE\" — an or-list, not a pipe" \
  "$(fixture run-x-tests.sh "grep -q -- \"\$p\" <<< \"\$t\" || grep -q -- \"\$p\" \"\$LOG\"")" 0

assert_guard "passes on a pipe into grep without -q" \
  "$(fixture run-x-tests.sh "printf '%s\\n' \"\$t\" | grep -c foo")" 0

assert_guard "ignores files that are not runners" \
  "$(fixture helper.sh "printf '%s\\n' \"\$t\" | grep -q foo")" 0

printf '\n===============================\n'
printf 'passed: %d   failed: %d\n' "$PASS" "$FAIL"
if [[ "$FAIL" -gt 0 ]]; then
  printf 'failed:\n'
  printf -- '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
exit 0
