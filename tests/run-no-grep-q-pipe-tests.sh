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
# #728 widened the scope: the bug class lives in production code too (#280 was
# scripts/classify-turns.sh), so the scan covers tests/run-*-tests.sh,
# scripts/**/*.sh and the shell files under tests/mocks/ and tests/lib/ — never
# tests/fixtures/, never a non-shell file under scripts/ (a *.md prompt or a
# *.mjs quoting example code is not executed). Sites are converted, never
# allowlisted: there is no "documented safe" annotation syntax.
#
# `| head -N` stays out of the regex (#831's decision). SIGPIPE needs a writer
# that writes *again after* the reader exits: an external stdio-buffered tool
# (grep, sed, find) with a few lines of output writes once, at exit, so head
# cannot cut it short, and a substitution in argument position
# (assert_eq … "$(… | head -1)") never reaches `set -e` anyway. A shell
# function or a builtin loop writes per printf and can be cut short — those
# sites read to EOF with `sed -n '1,Np'` instead.
#
# Usage: tests/run-no-grep-q-pipe-tests.sh [ROOT]
#   With ROOT, scans that repo-shaped root only and exits — this is how the
#   self-test below drives the guard against fixtures. Without ROOT, scans the
#   repo root and then runs the self-test.
#
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="$(basename "${BASH_SOURCE[0]}")"

# An optional run of `NAME=value ` assignments between the pipe and the reader
# (#728): `… | LC_ALL=C grep -q …` is the same shape.
ENVPFX='([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
# A pipe into grep carrying a -q flag cluster (-q, -qF, -Eq, -qxF, ...) or
# --quiet. `(^|[^|])` keeps `||` out: that is an or-list, not a pipe.
SHAPE="(^|[^|])\\|[[:space:]]*${ENVPFX}grep([[:space:]]+-[A-Za-z-]+)*[[:space:]]+(-[A-Za-z]*q[A-Za-z]*|--quiet)"
# #831: the same race with grep -m (a flag cluster such as -nEm1 or -m 1) and
# an awk program that calls exit — the section slicers that read whole docs.
SHAPE+="|(^|[^|])\\|[[:space:]]*${ENVPFX}grep([[:space:]]+-[A-Za-z-]+)*[[:space:]]+-[A-Za-z]*m"
SHAPE+="|(^|[^|])\\|[[:space:]]*${ENVPFX}awk[^|]*[{;][[:space:]]*exit"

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

# has_shell_shebang FILE — true when the first line is a bash/sh shebang.
has_shell_shebang() {
  local first=''
  IFS= read -r first < "$1" || true
  grep -qE '^#!.*[/ ](bash|sh)([[:space:]]|$)' <<< "$first"
}

# shell_files ROOT — every file the guard scans under ROOT, one path per line.
shell_files() {
  local root="$1" dir file
  if [[ -d "$root/tests" ]]; then
    find "$root/tests" -maxdepth 1 -type f -name 'run-*-tests.sh' ! -name "$SELF"
  fi
  if [[ -d "$root/scripts" ]]; then
    find "$root/scripts" -type f -name '*.sh'
  fi
  for dir in "$root/tests/mocks" "$root/tests/lib"; do
    [[ -d "$dir" ]] || continue
    while IFS= read -r file; do
      if [[ "$file" == *.sh ]] || has_shell_shebang "$file"; then
        printf '%s\n' "$file"
      fi
    done < <(find "$dir" -type f)
  done
}

# prepass FILE — print "LINENO:code" per line, comments stripped and a line
# continued by a trailing `|` or `\` joined with the next one. The reported
# number stays that of the first line of the join.
prepass() {
  awk '
    function cut(s,   at) {
      if (s ~ /^[[:space:]]*#/) return ""
      at = match(s, /[[:space:]]#/)
      if (at > 0) s = substr(s, 1, at - 1)
      return s
    }
    { raw[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        text = cut(raw[i])
        if (i < NR && text ~ /(\||\\)[[:space:]]*$/) {
          sub(/\\[[:space:]]*$/, "", text)
          text = text " " cut(raw[i + 1])
        }
        print i ":" text
      }
    }
  ' "$1"
}

# scan ROOT — report every pipe-into-an-early-exiting-reader hit under ROOT.
# Returns 0 when clean, 1 when at least one file carries the shape.
scan() {
  local root="$1" file hit
  local hits=()
  while IFS= read -r file; do
    while IFS= read -r hit; do
      hits+=("${file#"$root"/}:$hit")
    done < <(prepass "$file" | grep -E "$SHAPE" || true)
  done < <(shell_files "$root" | sort)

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
if scan "$(cd "$HERE/.." && pwd)"; then
  pass "no pipe into an early-exiting reader in runners, scripts/ or mocks"
else
  fail "no pipe into an early-exiting reader in runners, scripts/ or mocks"
fi

# ── Self-test ──────────────────────────────────────────────────────────────
# A guard nobody has seen fail is not a guard. Drive it against fixtures that
# do and do not carry the shape.
printf '\n── the guard itself ──\n'

FIXTURE_DIR="$(mktemp -d)"
trap 'rm -rf "$FIXTURE_DIR"' EXIT

# fixture REL-PATH BODY — a file at REL-PATH under a fresh root, root echoed.
fixture() {
  local root
  root="$(mktemp -d "$FIXTURE_DIR/XXXXXX")"
  mkdir -p "$(dirname "$root/$1")"
  printf '%s\n' "$2" > "$root/$1"
  printf '%s' "$root"
}

# assert_guard NAME ROOT EXPECTED-EXIT
assert_guard() {
  local name="$1" root="$2" expected="$3" actual=0
  bash "$HERE/$SELF" "$root" > /dev/null 2>&1 || actual=$?
  if [[ "$actual" -eq "$expected" ]]; then pass "$name"
  else fail "$name" "expected exit $expected | actual exit $actual"; fi
}

assert_guard "fails on a runner with the pipe shape" \
  "$(fixture tests/run-x-tests.sh "printf '%s\\n' \"\$t\" | grep -q foo")" 1

assert_guard "fails on an echo pipe into a -q flag cluster" \
  "$(fixture tests/run-x-tests.sh "echo \"\$t\" | grep -qxF -- \"\$p\"")" 1

assert_guard "fails on --quiet" \
  "$(fixture tests/run-x-tests.sh "cat f | grep --quiet foo")" 1

assert_guard "fails on a pipe into grep -m (#831)" \
  "$(fixture tests/run-x-tests.sh "printf '%s\\n' \"\$t\" | grep -nEm1 -- foo")" 1

assert_guard "fails on a pipe into an awk that exits early (#831)" \
  "$(fixture tests/run-x-tests.sh "printf '%s\\n' \"\$t\" | awk '/a/{f=1} f && /b/{exit} f'")" 1

assert_guard "passes on a pipe into an awk that reads to the end" \
  "$(fixture tests/run-x-tests.sh "printf '%s\\n' \"\$t\" | awk '{print \$1}'")" 0

assert_guard "passes on an early-exit reader fed a here-string" \
  "$(fixture tests/run-x-tests.sh "out=\"\$(head -1 <<< \"\$t\")\"")" 0

assert_guard "passes on a here-string" \
  "$(fixture tests/run-x-tests.sh "grep -q -- \"\$p\" <<< \"\$t\"")" 0

assert_guard "passes on the shape inside a comment" \
  "$(fixture tests/run-x-tests.sh "# printf '%s\\n' \"\$t\" | grep -q foo is the bug")" 0

assert_guard "passes on \"|| grep -q FILE\" — an or-list, not a pipe" \
  "$(fixture tests/run-x-tests.sh "grep -q -- \"\$p\" <<< \"\$t\" || grep -q -- \"\$p\" \"\$LOG\"")" 0

assert_guard "passes on a pipe into grep without -q" \
  "$(fixture tests/run-x-tests.sh "printf '%s\\n' \"\$t\" | grep -c foo")" 0

assert_guard "ignores files that are not runners" \
  "$(fixture tests/helper.sh "printf '%s\\n' \"\$t\" | grep -q foo")" 0

# ── #728: scope beyond tests/run-*-tests.sh ────────────────────────────────
assert_guard "fails on a scripts/ site" \
  "$(fixture scripts/x.sh "printf '%s\\n' \"\$t\" | grep -q foo")" 1

assert_guard "fails on a nested scripts/lib site" \
  "$(fixture scripts/lib/x.sh "printf '%s\\n' \"\$t\" | grep -q foo")" 1

assert_guard "fails on an extensionless shebang mock" \
  "$(fixture tests/mocks/gh "#!/usr/bin/env bash
printf '%s\\n' \"\$t\" | grep -q foo")" 1

assert_guard "fails on a nested mock dir" \
  "$(fixture tests/mocks/sub/x.sh "printf '%s\\n' \"\$t\" | grep -q foo")" 1

assert_guard "passes on a mock data file without a shebang" \
  "$(fixture tests/mocks/sub/data.json "{\"a\": \"x | grep -q y\"}")" 0

assert_guard "passes on a non-shell file under scripts/" \
  "$(fixture scripts/lib/prompt.md "printf x | grep -q foo")" 0

assert_guard "ignores tests/fixtures" \
  "$(fixture tests/fixtures/x.sh "printf '%s\\n' \"\$t\" | grep -q foo")" 0

# ── #728: forms the single-line scan missed ────────────────────────────────
assert_guard "fails on a pipe at line end with the reader on the next line" \
  "$(fixture tests/run-x-tests.sh "printf '%s\\n' \"\$t\" |
  grep -q foo")" 1

assert_guard "fails on a backslash continuation into | grep -q" \
  "$(fixture scripts/x.sh "printf '%s' \"\$t\" \\
  | grep -qiE 'a|b'")" 1

assert_guard "fails on an env-prefixed reader" \
  "$(fixture tests/run-x-tests.sh "printf '%s\\n' \"\$t\" | LC_ALL=C grep -q foo")" 1

assert_guard "passes on the shape inside a trailing comment" \
  "$(fixture tests/run-x-tests.sh "grep -q foo <<< \"\$t\"  # was: printf \"\$t\" | grep -q foo")" 0

assert_guard "still fails when # sits inside a regex" \
  "$(fixture scripts/x.sh "printf '%s\\n' \"\$t\" | grep -qE \"^a:(#|\$)\"")" 1

printf '\n===============================\n'
printf 'passed: %d   failed: %d\n' "$PASS" "$FAIL"
if [[ "$FAIL" -gt 0 ]]; then
  printf 'failed:\n'
  printf -- '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
exit 0
