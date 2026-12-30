#!/usr/bin/env bash
#
# run-mirror-local-scripts-tests.sh — Layer-1 tests for
# scripts/mirror-local-scripts.sh (#847). Temp dirs only; no network.
#
# Usage: tests/run-mirror-local-scripts-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/mirror-local-scripts.sh"
REVIEW_WORKFLOW="$ROOT/.github/workflows/agent-review.yml"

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

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# make_src <dir> [extra-subdir...] — a fake agent-workflow checkout.
make_src() {
  local dir="$1"; shift
  mkdir -p "$dir/scripts/lib"
  printf 'a\n' > "$dir/scripts/a.sh"
  printf 'b\n' > "$dir/scripts/lib/b.sh"
  local sub
  for sub in "$@"; do
    mkdir -p "$dir/$sub"
    printf 'x\n' > "$dir/$sub/x.txt"
  done
}

section "full copy"
src="$WORK/full"; make_src "$src" tests/mocks tests/fixtures
rc=0; SRC_ROOT="$src" DEST="$src/.claude-pipeline" bash "$SCRIPT" || rc=$?
assert_eq "full_copy_exit_0" "0" "$rc"
assert_eq "full_copy_scripts" "a" "$(cat "$src/.claude-pipeline/scripts/a.sh")"
assert_eq "full_copy_nested_lib" "b" "$(cat "$src/.claude-pipeline/scripts/lib/b.sh")"
assert_eq "full_copy_mocks" "x" "$(cat "$src/.claude-pipeline/tests/mocks/x.txt")"
assert_eq "full_copy_fixtures" "x" "$(cat "$src/.claude-pipeline/tests/fixtures/x.txt")"

section "tests/mocks absent"
src="$WORK/nomocks"; make_src "$src" tests/fixtures
rc=0; SRC_ROOT="$src" DEST="$src/.claude-pipeline" bash "$SCRIPT" || rc=$?
assert_eq "no_mocks_exit_0" "0" "$rc"
assert_eq "no_mocks_dest_dir_still_created" "yes" "$([[ -d "$src/.claude-pipeline/tests/mocks" ]] && echo yes || echo no)"
assert_eq "no_mocks_fixtures_copied" "x" "$(cat "$src/.claude-pipeline/tests/fixtures/x.txt")"

section "tests/fixtures absent"
src="$WORK/nofixtures"; make_src "$src" tests/mocks
rc=0; SRC_ROOT="$src" DEST="$src/.claude-pipeline" bash "$SCRIPT" || rc=$?
assert_eq "no_fixtures_exit_0" "0" "$rc"
assert_eq "no_fixtures_dest_dir_still_created" "yes" "$([[ -d "$src/.claude-pipeline/tests/fixtures" ]] && echo yes || echo no)"
assert_eq "no_fixtures_mocks_copied" "x" "$(cat "$src/.claude-pipeline/tests/mocks/x.txt")"

section "defaults — run from the checkout root"
src="$WORK/defaults"; make_src "$src" tests/mocks tests/fixtures
rc=0; (cd "$src" && env -u SRC_ROOT -u DEST bash "$SCRIPT") || rc=$?
assert_eq "defaults_exit_0" "0" "$rc"
assert_eq "defaults_dest_is_claude_pipeline" "a" "$(cat "$src/.claude-pipeline/scripts/a.sh")"

section "scripts/ missing → exit 2"
src="$WORK/empty"; mkdir -p "$src"
rc=0; SRC_ROOT="$src" DEST="$src/.claude-pipeline" bash "$SCRIPT" 2>/dev/null || rc=$?
assert_eq "missing_scripts_exit_2" "2" "$rc"

section "agent-review.yml mirrors through the script"
count="$(grep -c 'run: bash scripts/mirror-local-scripts.sh' "$REVIEW_WORKFLOW" || true)"
assert_eq "agent_review_three_mirror_steps_use_script" "3" "$count"
inline="$(grep -c 'cp -r scripts/\. \.claude-pipeline' "$REVIEW_WORKFLOW" || true)"
assert_eq "agent_review_no_inline_mirror_left" "0" "$inline"

printf '\n%s─────%s\n' "$C_DIM" "$C_OFF"
printf '  %s%d passed%s' "$C_GREEN" "$PASS" "$C_OFF"
if [ "$FAIL" -gt 0 ]; then
  printf ', %s%d failed%s\n' "$C_RED" "$FAIL" "$C_OFF"
  printf '\nFailed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf '  - %s\n' "$n"; done
  exit 1
fi
printf '\n'
exit 0
