#!/usr/bin/env bash
#
# run-focus-doc-tests.sh — contract tests for /focus.
#
# The command is a prompt, so there is no runtime to drive. These checks pin the promises
# that make it useful: few active projects, one next step, no work started, nothing leaked.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CMD="$ROOT/commands/focus.md"
pass=0
fail=0

check() { # <name> <file> <fixed string>
  if grep -qF -- "$3" "$2"; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL: %s\n  missing in %s: %s\n' "$1" "${2#"$ROOT"/}" "$3"
  fi
}

check "at most 3 active projects" "$CMD" "at most 3: one main, up to two side"
check "exactly one next step" "$CMD" "exactly **one**"
check "never starts work" "$CMD" "**Never start work from here**"
check "focus file stays private" "$CMD" "Never copy its text into a public repo"
check "unreadable source is named" "$CMD" "instead of showing the number as zero"
check "no fourth project" "$CMD" "No fourth project"
for verb in idea switch review; do
  check "verb $verb has a section" "$CMD" "## /focus $verb"
done
for doc in README.md commands/README.md commands/commands.md docs/COMMAND-CHEATSHEET.md; do
  check "$doc lists /focus" "$ROOT/$doc" "/focus"
done

printf '%d passed, %d failed\n' "$pass" "$fail"
[[ "$fail" -eq 0 ]]
