#!/usr/bin/env bash
#
# run-sandbox-placeholder-tests.sh — Layer-1 tests for
# scripts/exclude-sandbox-placeholders.sh and the two pipeline-side `git add -A`
# sites that rely on it (#835 / PR #1015 review).
#
# With CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1 the CLI runs the agent's Bash inside
# bubblewrap. For every protected path that does not exist (.bashrc, .mcp.json,
# .vscode, ...) bwrap creates a mount point on the host: an EMPTY regular file
# with mode 0444. Those files outlive the agent, so a later `git add -A` would
# commit them into the PR. The tests build that exact state with real git.
#
# Usage: tests/run-sandbox-placeholder-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EXCLUDE="$ROOT/scripts/exclude-sandbox-placeholders.sh"
SELF_FIX_PR="$ROOT/scripts/self-fix-pr.sh"
VERIFY="$ROOT/scripts/verify-or-recover-pr.sh"
MOCKS="$ROOT/tests/mocks"
T="$(mktemp -d)"
trap 'chmod -R u+w "$T" 2>/dev/null || true; rm -rf "$T"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '%s\n' "$2" | sed 's/^/      /'; return 0; }
# shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
assert_line()    { grep -qxF -- "$2" <<< "$1" && pass "$3" || fail "$3" "missing line: $2"$'\n'"got: $1"; }
# shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
assert_no_line() { ! grep -qxF -- "$2" <<< "$1" && pass "$3" || fail "$3" "unexpected line: $2"$'\n'"got: $1"; }
# shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
assert_equals()  { [[ "$1" == "$2" ]] && pass "$3" || fail "$3" "expected: $2"$'\n'"got: $1"; }

# The names seen as untracked files in the sandbox run (#835 evidence), plus
# the rest of sandbox-runtime's DANGEROUS_FILES.
PLACEHOLDERS=(.bash_profile .bashrc .gitconfig .gitmodules .idea .mcp.json .profile
              .ripgreprc .vscode .zprofile .zshrc scripts)

# placeholder <path> — what bwrap leaves on the host: empty, mode 0444.
placeholder() { : > "$1"; chmod 0444 "$1"; }

make_repo() {
  local dir="$1"
  git init --quiet -b main "$dir"
  git -C "$dir" config user.email test@example.com
  git -C "$dir" config user.name test
  printf 'hello\n' > "$dir/file.txt"
  mkdir -p "$dir/.vscode"
  printf '{}\n' > "$dir/.vscode/extensions.json"
  printf '{}\n' > "$dir/.mcp.json"
  git -C "$dir" add -A
  git -C "$dir" commit --quiet -m init
}

staged() { git -C "$1" diff --cached --name-only; }

printf 'exclude script — placeholders are never staged\n'
R="$T/unit"; make_repo "$R"
# The tracked .mcp.json and .vscode/ make the case that matters: those names
# are protected AND tracked here, so the files exist and get no placeholder,
# but `.vscode` must not hide a real new file beside them.
for p in "${PLACEHOLDERS[@]}"; do
  [[ -e "$R/$p" ]] || placeholder "$R/$p"
done
mkdir -p "$R/.claude"; placeholder "$R/.claude/commands"; placeholder "$R/.claude/agents"
placeholder "$R/.some-future-protected-name"
placeholder "$R/.claude/settings.json"; placeholder "$R/.claude/settings.local.json"
: > "$R/.umask-077-placeholder"; chmod 0400 "$R/.umask-077-placeholder"
printf 'changed\n' > "$R/.mcp.json"
printf '{"x":1}\n' > "$R/.vscode/settings.json"
mkdir -p "$R/src"; printf 'code\n' > "$R/src/new.sh"
: > "$R/.gitkeep"
rc=0; bash "$EXCLUDE" "$R" >/dev/null 2>&1 || rc=$?
assert_equals "$rc" "0" "exits 0"
git -C "$R" add -A
s="$(staged "$R")"
for p in "${PLACEHOLDERS[@]}"; do
  [[ "$p" == ".mcp.json" ]] && continue
  assert_no_line "$s" "$p" "placeholder $p is not staged"
done
assert_no_line "$s" ".claude/commands"             "placeholder .claude/commands is not staged"
assert_no_line "$s" ".claude/agents"               "placeholder .claude/agents is not staged"
assert_no_line "$s" ".some-future-protected-name"  "an unlisted empty 0444 file is not staged"
assert_no_line "$s" ".umask-077-placeholder"       "an unlisted empty 0400 file is not staged"
assert_no_line "$s" ".claude/settings.json"        "placeholder .claude/settings.json is not staged"
assert_no_line "$s" ".claude/settings.local.json"  "placeholder .claude/settings.local.json is not staged"
assert_line    "$s" ".mcp.json"                    "an edit to a tracked protected file is staged"
assert_line    "$s" ".vscode/settings.json"        "a new file under a tracked .vscode/ is staged"
assert_line    "$s" "src/new.sh"                   "a new source file is staged"
assert_line    "$s" ".gitkeep"                     "a writable empty file is staged"

printf 'exclude script — directories of the protected names still work\n'
R2="$T/dirs"; git init --quiet -b main "$R2"
mkdir -p "$R2/scripts" "$R2/.idea" "$R2/.claude/commands"
printf 'x\n' > "$R2/scripts/run.sh"
printf 'x\n' > "$R2/.idea/misc.xml"
printf 'x\n' > "$R2/.claude/commands/go.md"
bash "$EXCLUDE" "$R2" >/dev/null 2>&1
git -C "$R2" add -A
s="$(staged "$R2")"
assert_line "$s" "scripts/run.sh"          "a new scripts/ directory is staged"
assert_line "$s" ".idea/misc.xml"          "a new .idea/ directory is staged"
assert_line "$s" ".claude/commands/go.md"  "a new .claude/commands/ directory is staged"

printf 'exclude script — idempotent, local-only\n'
bash "$EXCLUDE" "$R" >/dev/null 2>&1
bash "$EXCLUDE" "$R" >/dev/null 2>&1
dups="$(sort "$R/.git/info/exclude" | uniq -d | grep -v '^#' || true)"
assert_equals "$dups" "" "running it again adds no duplicate lines"
assert_equals "$(git -C "$R" ls-files .gitignore)" "" "nothing is written to a tracked .gitignore"

printf 'exclude script — every swept path is logged\n'
R7="$T/log"; make_repo "$R7"
mkdir -p "$R7/pkg"
placeholder "$R7/pkg/ro.py"
placeholder "$R7/with"$'\n'"::error::newline"
: > "$R7/.gitkeep"
log="$(bash "$EXCLUDE" "$R7" 2>&1 >/dev/null)"
assert_line "$log" "sandbox placeholder excluded from git: pkg/ro.py" "a swept path is logged on stderr"
assert_equals "$(grep -c '^::' <<< "$log" || true)" "0" "a newline in a name starts no workflow command"
assert_equals "$(grep -c 'gitkeep' <<< "$log" || true)" "0" "a writable empty file is not logged"
excluded="$(cat "$R7/.git/info/exclude")"
assert_line "$excluded" "/pkg/ro.py" "the swept path is in the exclude file"
assert_equals "$(grep -c 'sandbox placeholder' <<< "$excluded" || true)" "0" "no log text in the exclude file"
# The script runs before every `git add`; the log reports a new exclusion, not a state.
log="$(bash "$EXCLUDE" "$R7" 2>&1 >/dev/null)"
assert_equals "$(grep -c 'sandbox placeholder' <<< "$log" || true)" "0" "a re-run does not repeat the log"

printf 'exclude script — a real file on the fixed list is warned about\n'
R8="$T/real-file"; make_repo "$R8"
printf 'x\n' > "$R8/.gitmodules"                             # real, new, hidden by the list
placeholder "$R8/.bashrc"                                    # a placeholder on the same list
mkdir -p "$R8/scripts"; printf 'x\n' > "$R8/scripts/run.sh"  # a real directory of a listed name
out="$(bash "$EXCLUDE" "$R8" 2>&1)"
assert_line "$out" \
  "::warning::.gitmodules is excluded from git but is not a sandbox placeholder -- stage it with: git add -f .gitmodules" \
  "a real file on the fixed list is warned about"
assert_equals "$(grep -c '\.bashrc' <<< "$out" || true)"  "0" "a placeholder on the fixed list is not warned about"
assert_equals "$(grep -c 'scripts' <<< "$out" || true)"   "0" "a real directory of a listed name is not warned about"
assert_equals "$(grep -c '\.mcp\.json' <<< "$out" || true)" "0" "a tracked file on the fixed list is not warned about"
printf '{"x":1}\n' > "$R8/.mcp.json"
out="$(bash "$EXCLUDE" "$R8" 2>&1)"
assert_equals "$(grep -c '\.mcp\.json' <<< "$out" || true)" "0" "an edit to a tracked file on the list is not warned about"
git -C "$R8" add -f .gitmodules
out="$(bash "$EXCLUDE" "$R8" 2>&1)"
assert_equals "$(grep -c '\.gitmodules' <<< "$out" || true)" "0" "a force-staged file is no longer warned about"
# A repo that ignores one of the names itself means it; `git add -f` is wrong there.
R9="$T/self-ignored"; make_repo "$R9"
printf '/.ripgreprc\n' > "$R9/.gitignore"
printf 'x\n' > "$R9/.ripgreprc"
out="$(bash "$EXCLUDE" "$R9" 2>&1)"
assert_equals "$(grep -c '\.ripgreprc' <<< "$out" || true)" "0" "a file the repo's own .gitignore covers is not warned about"

printf 'docs — CONSUMER-SETUP item 8 lists every excluded path\n'
git init --quiet "$T/names"
bash "$EXCLUDE" "$T/names" >/dev/null 2>&1
item8="$(awk '/^8\. /{p=1} /^## /{p=0} p' "$ROOT/docs/CONSUMER-SETUP.md")"
while IFS= read -r name; do
  # shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
  [[ "$item8" == *"\`$name\`"* ]] && pass "item 8 lists $name" || fail "item 8 lists $name"
done < <(sed -n 's#^/##p' "$T/names/.git/info/exclude")

printf 'exclude script — not a git repo\n'
mkdir -p "$T/plain"
rc=0; out="$(bash "$EXCLUDE" "$T/plain" 2>&1)" || rc=$?
assert_equals "$rc" "0" "a non-repo directory exits 0"
assert_line "$(grep -o '::warning::' <<< "$out" | head -1)" "::warning::" "a non-repo directory warns"

# --- self-fix-pr.sh ----------------------------------------------------------
CONCERNS="$T/concerns.json"
printf '{"verdict":"request_changes","summary":"x","concerns":[{"severity":"high","message":"fix"}]}' > "$CONCERNS"

# mock_agent <path> <real-edit: 0|1> — leaves bwrap placeholders, maybe an edit.
mock_agent() {
  {
    printf '#!%s\nset -euo pipefail\n' "$BASH"
    # shellcheck disable=SC2016  # the mock body is written literally; it expands when run
    printf 'for p in .bashrc .gitconfig .mcp.json .ripgreprc .zshrc scripts; do [[ -e "$p" ]] || { : > "$p"; chmod 0444 "$p"; }; done\n'
    [[ "$2" == "1" ]] && printf 'printf "fixed\\n" >> file.txt\n'
  } > "$1"
  chmod +x "$1"
}

printf 'self-fix — placeholders stay out of the fix commit\n'
R3="$T/selffix"; git init --quiet -b main "$R3"
git -C "$R3" config user.email t@e.com; git -C "$R3" config user.name t
printf 'hello\n' > "$R3/file.txt"; git -C "$R3" add -A; git -C "$R3" commit --quiet -m init
mock_agent "$T/agent-edit" 1
out="$(WORK_DIR="$R3" SKIP_CLONE=1 SKIP_PUSH=1 REPO=o/r HEAD_REF=fix ITERATION=1 \
       FIX_AGENT_CMD="$T/agent-edit" bash "$SELF_FIX_PR" 99 "$CONCERNS" 2>&1)" || true
assert_line "$(grep -x 'fixed=true' <<< "$out" || true)" "fixed=true" "a real edit is still committed"
files="$(git -C "$R3" show --name-only --format= HEAD)"
assert_equals "$files" "file.txt" "the fix commit holds the edit and no placeholder"

printf 'self-fix — a file staged with git add -f is committed\n'
R3F="$T/selffix-force"; git init --quiet -b main "$R3F"
git -C "$R3F" config user.email t@e.com; git -C "$R3F" config user.name t
printf 'hello\n' > "$R3F/file.txt"; git -C "$R3F" add -A; git -C "$R3F" commit --quiet -m init
{
  printf '#!%s\nset -euo pipefail\n' "$BASH"
  printf 'printf "{}\\n" > .mcp.json\ngit add -f .mcp.json\n'
} > "$T/agent-force"
chmod +x "$T/agent-force"
out="$(WORK_DIR="$R3F" SKIP_CLONE=1 SKIP_PUSH=1 REPO=o/r HEAD_REF=fix ITERATION=1 \
       FIX_AGENT_CMD="$T/agent-force" bash "$SELF_FIX_PR" 99 "$CONCERNS" 2>&1)" || true
assert_equals "$(git -C "$R3F" show --name-only --format= HEAD)" ".mcp.json" \
  "the fix commit holds the force-staged .mcp.json"

printf 'self-fix — placeholders alone are no change\n'
R4="$T/selffix-noop"; git init --quiet -b main "$R4"
git -C "$R4" config user.email t@e.com; git -C "$R4" config user.name t
printf 'hello\n' > "$R4/file.txt"; git -C "$R4" add -A; git -C "$R4" commit --quiet -m init
mock_agent "$T/agent-noop" 0
rc=0; out="$(WORK_DIR="$R4" SKIP_CLONE=1 SKIP_PUSH=1 REPO=o/r HEAD_REF=fix ITERATION=1 \
       FIX_AGENT_CMD="$T/agent-noop" bash "$SELF_FIX_PR" 99 "$CONCERNS" 2>&1)" || rc=$?
assert_equals "$rc" "1" "placeholders only → exit 1"
assert_line "$(grep -o 'agent made no changes' <<< "$out" | head -1)" "agent made no changes" \
  "placeholders only → 'agent made no changes'"

# --- verify-or-recover-pr.sh salvage -----------------------------------------
# salvage_case <dir> <bare> — a run that left work uncommitted on main, with the
# placeholders and a leftover .git/config.lock (the bwrap mask on .git/config).
salvage_case() {
  local dir="$1" bare="$2"
  git init --quiet --bare -b main "$bare"
  git init --quiet -b main "$dir"
  git -C "$dir" config user.email t@e.com; git -C "$dir" config user.name t
  printf 'hello\n' > "$dir/file.txt"; git -C "$dir" add -A; git -C "$dir" commit --quiet -m init
  git -C "$dir" remote add origin "$bare"
  git -C "$dir" push --quiet origin main
  local p; for p in .bashrc .gitconfig .mcp.json .ripgreprc scripts; do placeholder "$dir/$p"; done
  placeholder "$dir/.git/config.lock"
}
run_verify() {
  ( cd "$1" && env -u GITHUB_ACTIONS PATH="$MOCKS:$PATH" GH_MOCK_LOG="$T/gh.log" \
      ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main PIPELINE_PRS_JSON='[]' \
      SALVAGE_APPLY=1 bash "$VERIFY" 2>&1 )
}

printf 'salvage — placeholders stay out of the salvage commit\n'
R5="$T/salvage"; salvage_case "$R5" "$T/salvage.git"
printf 'work\n' >> "$R5/file.txt"
out="$(run_verify "$R5")" || true
assert_line "$(grep -o 'salvaged=true' <<< "$out" | head -1)" "salvaged=true" \
  "salvage succeeds with a leftover .git/config.lock"
pushed="$(git -C "$T/salvage.git" show --name-only --format= salvage/issue-42 2>/dev/null || true)"
assert_equals "$pushed" "file.txt" "the salvage branch is pushed and holds only the real work"

printf 'salvage — placeholders alone are not work\n'
R6="$T/salvage-noop"; salvage_case "$R6" "$T/salvage-noop.git"
out="$(run_verify "$R6")" || true
assert_line "$(grep -o 'salvaged=false' <<< "$out" | head -1)" "salvaged=false" "no salvage for placeholders alone"
assert_equals "$(git -C "$T/salvage-noop.git" branch --list 'salvage/*')" "" "no salvage branch is pushed"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
