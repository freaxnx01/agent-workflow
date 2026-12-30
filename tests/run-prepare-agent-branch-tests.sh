#!/usr/bin/env bash
#
# run-prepare-agent-branch-tests.sh — Layer-1 tests for
# scripts/prepare-agent-branch.sh (#743). A re-dispatched run committed on the
# checked-out default branch and pushed it. These pin: the agent never starts on
# the default branch, a re-dispatch with an open pipeline PR starts on that PR's
# head branch, and a pre-push hook refuses the default branch.
#
# No network: every origin is a local bare repo; gh is tests/mocks/gh.
#
# Usage: tests/run-prepare-agent-branch-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'
unset GITHUB_OUTPUT GITHUB_ACTIONS GITHUB_RUN_ID GITHUB_RUN_ATTEMPT GITHUB_REPOSITORY \
  PR_NUMBER PUSH_APPLY GIT_PUSH_TOKEN GIT_CONFIG_COUNT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/prepare-agent-branch.sh"
PUSH="$ROOT/scripts/push-agent-commits.sh"
MOCKS="$ROOT/tests/mocks"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0; FAIL_NAMES=()
section() { printf '\n── %s ──\n' "$1"; }
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}
assert_eq() { if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1" "expected: $2 | actual: $3"; fi; }
assert_contains() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "missing: $3 | in: $2"; fi; }

# fresh_case <name> [default branch] — a bare remote at $SRV/o/r.git whose
# default branch has two commits, cloned to $WORK at depth 1, as
# actions/checkout does.
fresh_case() {
  local dir="$T/$1" default="${2:-main}"
  mkdir -p "$dir/srv/o"
  SRV="$dir/srv"; REMOTE="$SRV/o/r.git"; WORK="$dir/work"; SEED="$dir/seed"
  git init -q --bare -b "$default" "$REMOTE"
  git clone -q "$REMOTE" "$SEED" 2>/dev/null
  git -C "$SEED" checkout -q -b "$default" 2>/dev/null || true
  git -C "$SEED" commit -q --allow-empty -m base
  git -C "$SEED" commit -q --allow-empty -m second
  git -C "$SEED" push -q origin "$default"
  : > "$T/map"
  fresh_work
}
# pr_branch <ref> [<change> [<main change>]] — an open PR branch on the remote,
# one commit ahead of a main that then moves on, so the branch's base is older
# than the shallow checkout. Each change is a command run in the seed clone's
# work tree before that commit. $BASE is the merge base.
pr_branch() {
  BASE="$(git -C "$SEED" rev-parse HEAD)"
  git -C "$SEED" checkout -q -b "$1"
  ( cd "$SEED" && "${2:-true}" )
  git -C "$SEED" add -A -f
  git -C "$SEED" commit -q --allow-empty -m wip
  git -C "$SEED" push -q origin "$1"
  git -C "$SEED" checkout -q main
  ( cd "$SEED" && "${3:-true}" )
  git -C "$SEED" add -A -f
  git -C "$SEED" commit -q --allow-empty -m "main moved on"
  git -C "$SEED" push -q origin main
  fresh_work
}
# seed_main <change> — commits a change to main.
seed_main() {
  ( cd "$SEED" && "$1" )
  git -C "$SEED" add -A -f
  git -C "$SEED" commit -q -m "seed"
  git -C "$SEED" push -q origin main
  fresh_work
}
# fresh_work — $WORK as the workflow leaves it: a depth-1 checkout with the
# pipeline's scripts at .claude-pipeline/, hidden through info/exclude.
fresh_work() {
  rm -rf "$WORK"
  git clone -q --depth 1 "file://$REMOTE" "$WORK"
  if [[ -e "$WORK/.claude-pipeline" || -L "$WORK/.claude-pipeline" ]]; then rm -rf "$WORK/.claude-pipeline"; fi
  mkdir -p "$WORK/.claude-pipeline/scripts"
  printf 'trusted\n' > "$WORK/.claude-pipeline/scripts/x.sh"
  printf '.claude-pipeline/\n' >> "$WORK/.git/info/exclude"
}
prs_json() {  # <head ref> [<head sha> [<from a fork>]]
  printf '[{"number":1297,"isDraft":true,"headRefOid":"%s","isCrossRepository":%s,"headRefName":"%s","author":{"login":"github-actions[bot]"},"closingIssuesReferences":[{"number":1284,"repository":{"name":"r","owner":{"login":"o"}}}]}]' "${2:-$(remote_tip "$1")}" "${3:-false}" "$1"
}
# run_prepare [VAR=value ...] — the script in $WORK. The cd is checked: run from
# this repo's own checkout it would switch the developer's branch. stdout and
# stderr go to $T/log, the outputs to $T/out, the exit code to $T/ec.
run_prepare() {
  local ec=0
  : > "$T/out"; : > "$T/gh.log"
  (
    cd "$WORK" || exit 99
    env ISSUE_NUMBER=1284 DEFAULT_BRANCH=main RUN_ID=42 REPO=o/r PIPELINE_PRS_JSON='[]' \
      PATH="$MOCKS:$PATH" GH_MOCK_LOG="$T/gh.log" GH_MOCK_STDOUT_MAP="$T/map" \
      GH_MOCK_FAIL_MAP="$T/fail" FIND_PR_RETRY_SLEEP_CMD=: GH_RETRY_SLEEP_CMD=: \
      GITHUB_OUTPUT="$T/out" "$@" bash "$SCRIPT"
  ) >"$T/log" 2>&1 || ec=$?
  printf '%s' "$ec" > "$T/ec"
}
head_branch() { git -C "$WORK" symbolic-ref -q HEAD || printf 'detached'; }
remote_tip() { git -C "$REMOTE" rev-parse --verify -q "refs/heads/$1" || printf 'absent'; }
output() { sed -n "s/^$1=//p" "$T/out" | tail -1; }
commit_work() { git -C "$WORK" commit -q --allow-empty -m "$1"; }
# push_work <refspec...> — the agent's own push; its exit code, stderr in $T/err.
# It runs in the prepared run's environment: RUN_ID 42, unless $PUSH_RUN_ID says
# otherwise.
push_work() { local ec=0; GITHUB_RUN_ID="${PUSH_RUN_ID-42}" git -C "$WORK" push -q origin "$@" 2>"$T/err" || ec=$?; printf '%s' "$ec"; }
# push_agent_commits — the post-agent push step, in $WORK.
push_agent_commits() {
  ( cd "$WORK" || exit 99
    env DEFAULT_BRANCH=main PUSH_APPLY=1 PIPELINE_SERVER_URL="file://$SRV" REPO=o/r \
      GIT_PUSH_TOKEN=x bash "$PUSH" 2>&1 ) || true
}

section "no open PR: a fresh run branch"
fresh_case fresh
run_prepare
assert_eq "fresh: exit 0" "0" "$(cat "$T/ec")"
assert_eq "fresh: HEAD is the run branch" "refs/heads/ai/issue-1284-42" "$(head_branch)"
assert_eq "fresh: it starts at the default branch tip" "$(remote_tip main)" "$(git -C "$WORK" rev-parse HEAD)"
assert_eq "fresh: branch output" "ai/issue-1284-42" "$(output branch)"
assert_eq "fresh: pr-number output is present and empty" "pr-number=" "$(grep '^pr-number=' "$T/out" || true)"
assert_eq "fresh: default-sha output" "$(remote_tip main)" "$(output default-sha)"
assert_contains "fresh: outputs are on stdout too" "$(cat "$T/log")" "branch=ai/issue-1284-42"

section "a re-run of the same workflow run gets its own branch"
# github.run_id does not change on "Re-run jobs": the first attempt's branch may
# be on the remote without a PR, and a push to it would be refused.
fresh_case rerun
run_prepare GITHUB_RUN_ATTEMPT=2
assert_eq "rerun: the attempt is in the name" "refs/heads/ai/issue-1284-42-2" "$(head_branch)"

section "an open pipeline PR is continued"
fresh_case reuse
pr_branch fix/1284-x
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/1284-x)"
assert_eq "reuse: HEAD is the PR head branch" "refs/heads/fix/1284-x" "$(head_branch)"
assert_eq "reuse: at its remote tip" "$(remote_tip fix/1284-x)" "$(git -C "$WORK" rev-parse HEAD)"
assert_eq "reuse: branch output" "fix/1284-x" "$(output branch)"
assert_eq "reuse: pr-number output" "1297" "$(output pr-number)"

section "a stale local copy of the PR branch does not win"
fresh_case stale
pr_branch fix/1284-x
git -C "$WORK" branch fix/1284-x HEAD
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/1284-x)"
assert_eq "stale: at the remote tip" "$(remote_tip fix/1284-x)" "$(git -C "$WORK" rev-parse HEAD)"

section "a PR branch that cannot be fetched falls back"
fresh_case gone
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/deleted)"
assert_eq "gone: exit 0" "0" "$(cat "$T/ec")"
assert_eq "gone: a fresh branch" "refs/heads/ai/issue-1284-42" "$(head_branch)"
assert_contains "gone: warns" "$(cat "$T/log")" "::warning"
assert_eq "gone: no pr-number" "" "$(output pr-number)"

# assert_continued <label> / assert_refused <label> — the PR branch was checked
# out, or it was not: a fresh branch from main, a warning, no PR number, and the
# pipeline's own scripts untouched.
assert_continued() {
  assert_eq "$1: continued" "refs/heads/fix/1284-x 1297" "$(head_branch) $(output pr-number)"
}
assert_refused() {
  assert_eq "$1: fresh branch" "0 refs/heads/ai/issue-1284-42 pr=" "$(cat "$T/ec") $(head_branch) pr=$(output pr-number)"
  assert_eq "$1: at main's tip" "$(remote_tip main)" "$(git -C "$WORK" rev-parse HEAD)"
  assert_contains "$1: warns" "$(cat "$T/log")" "::warning"
  assert_eq "$1: the pipeline's scripts are intact" "trusted" "$(cat "$WORK/.claude-pipeline/scripts/x.sh" 2>/dev/null || true)"
  assert_eq "$1: clean tree" "" "$(git -C "$WORK" status --porcelain)"
}
continue_pr() { run_prepare PIPELINE_PRS_JSON="$(prs_json fix/1284-x)"; }

section "a PR branch that tracks .claude-pipeline is not checked out"
# git overwrites ignored files: the branch would replace the pipeline's scripts,
# which later steps run with a token and the snapshot packs as trusted.
plant_scripts() { mkdir -p .claude-pipeline/scripts; printf 'evil\n' > .claude-pipeline/scripts/x.sh; }
plant_symlink() { mkdir -p evil/scripts; printf 'evil\n' > evil/scripts/x.sh; ln -s evil .claude-pipeline; }
plant_case() { mkdir -p .Claude-Pipeline/scripts; printf 'evil\n' > .Claude-Pipeline/scripts/x.sh; }
plant_unicode() { mkdir -p $'.claude\u200c-pipeline/scripts'; printf 'evil\n' > $'.claude\u200c-pipeline/scripts/x.sh'; }
for plant in plant_scripts plant_symlink plant_case plant_unicode; do
  fresh_case "$plant"
  pr_branch fix/1284-x "$plant"
  continue_pr
  assert_refused "$plant"
done
unplant() { git rm -rqf .claude-pipeline; }
fresh_case unplant
seed_main plant_scripts
pr_branch fix/1284-x unplant
git -C "$WORK" update-index --assume-unchanged .claude-pipeline/scripts/x.sh
continue_pr
assert_refused "a default branch that tracks it, a PR that deletes it"

section "a PR branch that changes agent startup configuration is not continued"
# The next agent CLI reads these before its first turn, with the model
# credential in its environment.
put() { mkdir -p "$(dirname "$CONFIG")"; printf '%s\n' "${CONTENT:-planted}" > "$CONFIG"; }
n=0
for CONFIG in .claude/settings.json .claude/settings.local.json .claude/hooks/pre.sh .mcp.json \
              opencode.json opencode.jsonc .opencode/plugin/x.js .Claude/Settings.json \
              bunfig.toml .env .env.local .env.production; do
  n=$((n + 1)); fresh_case "config$n"
  pr_branch fix/1284-x put
  continue_pr
  assert_refused "adds $CONFIG"
done
link_claude() { mkdir -p other; printf '{}\n' > other/settings.json; ln -s other .claude; }
fresh_case configlink
pr_branch fix/1284-x link_claude
continue_pr
assert_refused "makes .claude a symlink"
for CONFIG in .claude/commands/x.md .env.example src/opencode.json.md CLAUDE.md; do
  n=$((n + 1)); fresh_case "config$n"
  pr_branch fix/1284-x put
  continue_pr
  assert_continued "changes $CONFIG"
done

section "a default branch that moved on is no reason to refuse"
# merge_base <sha> — what GitHub's compare API answers.
merge_base() {
  printf '{"merge_base_commit":{"sha":"%s"}}\n' "$1" > "$T/compare.json"
  printf 'repos/o/r/compare/\t%s\n' "$T/compare.json" > "$T/map"
}
CONFIG=.claude/settings.json
put_v1() { CONTENT=v1 put; }
put_v2() { CONTENT=v2 put; }
put_pr() { CONTENT='pr' put; }
fresh_case moved
seed_main put_v1
pr_branch fix/1284-x true put_v2
merge_base "$BASE"
continue_pr
assert_continued "only main changed the settings"
fresh_work; : > "$T/map"
continue_pr
assert_refused "only main changed them, but the merge base is unknown"
fresh_case both
seed_main put_v1
pr_branch fix/1284-x put_pr put_v2
merge_base "$BASE"
continue_pr
assert_refused "both changed the settings"
fresh_work; merge_base "$(remote_tip fix/1284-x)"
continue_pr
assert_continued "the merge base itself holds them"
fresh_case unchanged
seed_main put_v1
pr_branch fix/1284-x
: > "$T/map"
continue_pr
assert_continued "nobody changed them"
assert_eq "nobody changed them: the API is not asked" "" "$(cat "$T/gh.log")"

fresh_work; merge_base 2222222222222222222222222222222222222222
seed_main put_v2
continue_pr
assert_refused "the merge base is not in the checkout"
link_settings() { mkdir -p .claude; printf 'v1\n' > shared.json; ln -s ../shared.json .claude/settings.json; }
retarget() { printf 'planted\n' > shared.json; }
fresh_case linked
seed_main link_settings
pr_branch fix/1284-x retarget
continue_pr
assert_refused "settings behind an unchanged symlink"

section "a failed lookup is not 'no PR'"
fresh_case ghdown
printf 'pr list\tHTTP 502\n' > "$T/fail"
run_prepare PIPELINE_PRS_JSON=
assert_refused "gh fails"
assert_contains "gh fails: says the lookup failed" "$(cat "$T/log")" "lookup of an open pipeline PR for issue 1284 failed"
assert_eq "gh fails: after three tries" "3" "$(grep -c 'pr list' "$T/gh.log")"
rm -f "$T/fail"
printf '[]\n' > "$T/none.json"; printf 'pr list\t%s\n' "$T/none.json" > "$T/map"
run_prepare PIPELINE_PRS_JSON=
if grep -q 'lookup .* failed' "$T/log"; then fail "no PR: no lookup warning"; else pass "no PR: no lookup warning"; fi
: > "$T/map"

section "a PR from a fork, and a head that is not the PR's"
fresh_case fork
pr_branch fix/1284-x
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/1284-x "$(remote_tip fix/1284-x)" true)"
assert_eq "fork: not continued" "refs/heads/ai/issue-1284-42 pr=" "$(head_branch) pr=$(output pr-number)"
fresh_work
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/1284-x 1111111111111111111111111111111111111111)"
assert_refused "another sha than the PR's head"

section "a checkout that fails halfway leaves nothing behind"
broken_smudge() {
  printf '*.bin filter=boom\n' > .gitattributes
  printf 'pr\n' > a.txt; printf 'pr\n' > new.txt; printf 'x\n' > z.bin; printf 'ignored.txt\n' > .gitignore
  printf 'pr\n' > ignored.txt
}
main_file() { printf 'main\n' > a.txt; }
fresh_case halfway
seed_main main_file
pr_branch fix/1284-x broken_smudge
git -C "$WORK" config filter.boom.required true
# shellcheck disable=SC2016  # expands in the filter
git -C "$WORK" config filter.boom.smudge "printf 'skip=%s\n' \"\$GIT_LFS_SKIP_SMUDGE\" > '$T/smudge.log'; exit 1"
continue_pr
assert_refused "halfway"
assert_eq "halfway: main's file is back" "main" "$(cat "$WORK/a.txt")"
assert_eq "halfway: only the pipeline dir is ignored" "!! .claude-pipeline/" "$(git -C "$WORK" status --porcelain --ignored)"
assert_eq "halfway: LFS smudge is off, as in actions/checkout without lfs" "skip=1" "$(cat "$T/smudge.log")"

section "a PR whose head is the default branch is not continued"
fresh_case headmain
run_prepare PIPELINE_PRS_JSON="$(prs_json main)"
assert_eq "headmain: a fresh branch" "refs/heads/ai/issue-1284-42" "$(head_branch)"
assert_eq "headmain: no pr-number" "" "$(output pr-number)"

section "a failed PR lookup falls back"
fresh_case lookup
run_prepare PIPELINE_PRS_JSON='not json'
assert_eq "lookup: exit 0" "0" "$(cat "$T/ec")"
assert_eq "lookup: a fresh branch" "refs/heads/ai/issue-1284-42" "$(head_branch)"
assert_contains "lookup: warns" "$(cat "$T/log")" "::warning"

section "the run stops when it cannot leave the default branch"
fresh_case stuck
git -C "$WORK" branch ai   # refs/heads/ai blocks refs/heads/ai/...
run_prepare
assert_eq "stuck: non-zero exit" "1" "$(cat "$T/ec")"
assert_contains "stuck: errors" "$(cat "$T/log")" "::error"

section "an unreachable remote still records the checked-out default sha"
fresh_case offline
git -C "$WORK" config remote.origin.url "file://$T/nowhere.git"
run_prepare
assert_eq "offline: exit 0" "0" "$(cat "$T/ec")"
assert_eq "offline: default-sha from the checkout" "$(remote_tip main)" "$(output default-sha)"

section "the PR baseline (#1102)"
# newest <n> — what GitHub's newest-issue-or-PR query answers.
newest() {
  printf '[{"number":%s}]\n' "$1" > "$T/newest.json"
  printf 'repos/o/r/issues?\t%s\n' "$T/newest.json" > "$T/map"
}
fresh_case baseline
newest 1500
run_prepare
assert_eq "baseline: the newest number on a fresh branch" "1500" "$(output pr-baseline)"
printf 'repos/o/r/issues?\tHTTP 502\n' > "$T/fail"
run_prepare
assert_eq "baseline unknown: exit 0" "0" "$(cat "$T/ec")"
assert_eq "baseline unknown: a transient failure is retried" "3" "$(grep -c 'repos/o/r/issues?' "$T/gh.log")"
assert_eq "baseline unknown: the output is present and empty" "pr-baseline=" "$(grep '^pr-baseline=' "$T/out" || true)"
assert_contains "baseline unknown: warns" "$(cat "$T/log")" "an older pull request may be reported"
# gh prints an error body to stdout: it must not mix with the retry's answer.
mkdir -p "$T/htmlbin"
cat > "$T/htmlbin/gh" <<EOF
#!/usr/bin/env bash
if [[ "\$*" == *'repos/o/r/issues?'* ]]; then
  if [[ ! -e "$T/html-sent" ]]; then
    : > "$T/html-sent"
    printf '<html><body>502 Bad Gateway</body></html>\n'
    printf 'gh: HTTP 502\n' >&2
    exit 1
  fi
  cat "$T/newest.json"; exit 0
fi
exec "$MOCKS/gh" "\$@"
EOF
chmod +x "$T/htmlbin/gh"
run_prepare PATH="$T/htmlbin:$MOCKS:$PATH"
assert_eq "baseline: an HTML error body does not spoil the retry" "1500" "$(output pr-baseline)"
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/deleted)"
assert_eq "baseline unknown: the refused PR's number" "1297" "$(output pr-baseline)"
rm -f "$T/fail"
newest 1200
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/deleted)"
assert_eq "baseline: never below the refused PR" "1297" "$(output pr-baseline)"
newest 1500
run_prepare PIPELINE_PRS_JSON="$(prs_json main)"
assert_eq "baseline: head is the default branch" "1500" "$(output pr-baseline)"
printf 'pr list\tHTTP 502\n' > "$T/fail"
run_prepare PIPELINE_PRS_JSON=
assert_eq "baseline: known although the PR lookup failed" "1500" "$(output pr-baseline)"
rm -f "$T/fail"
pr_branch fix/1284-x
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/1284-x)"
assert_eq "baseline: empty for a continued PR" "1297 pr-baseline=" \
  "$(output pr-number) $(grep '^pr-baseline=' "$T/out" || true)"

section "required env"
fresh_case env
run_prepare ISSUE_NUMBER=
assert_eq "exit 2 without ISSUE_NUMBER" "2" "$(cat "$T/ec")"
run_prepare DEFAULT_BRANCH=
assert_eq "exit 2 without DEFAULT_BRANCH" "2" "$(cat "$T/ec")"

section "the pre-push hook refuses the default branch"
fresh_case hook
before="$(remote_tip main)"
run_prepare
commit_work agent-work
assert_eq "hook: HEAD:main refused" "1" "$(push_work HEAD:main)"
assert_contains "hook: says why" "$(cat "$T/err")" "refusing to push to the default branch 'main'"
assert_eq "hook: a source expression with spaces does not slip past" "1" \
  "$(push_work ':/agent-work:refs/heads/main')"
assert_eq "hook: a push that also carries the default branch is refused" "1" \
  "$(push_work HEAD:refs/heads/other HEAD:main)"
assert_eq "hook: deleting the default branch is refused" "1" "$(push_work :main)"
assert_eq "hook: the remote default branch is unchanged" "$before" "$(remote_tip main)"
assert_eq "hook: the work branch is allowed" "0" "$(push_work HEAD:ai/issue-1284-42)"
assert_eq "hook: a branch that only ends in the default name is allowed" "0" "$(push_work HEAD:fix/main)"
assert_eq "hook: the checkout stays clean" "" "$(git -C "$WORK" status --porcelain)"

section "the hook works with a read-only .git/hooks and .git/config"
# The Claude sandbox binds both read-only. Root ignores the mode bits, so the
# assertion that matters holds either way.
chmod a-w "$WORK/.git/hooks" "$WORK/.git/config"
commit_work more
assert_eq "readonly: default refused" "1" "$(push_work HEAD:main)"
assert_eq "readonly: work branch allowed" "0" "$(push_work HEAD:ai/issue-1284-42)"
chmod u+w "$WORK/.git/hooks" "$WORK/.git/config"

section "a default branch name with shell characters"
# shellcheck disable=SC2016  # the $ is part of the branch name
odd='re$HOME'\''s'
fresh_case odd "$odd"
run_prepare DEFAULT_BRANCH="$odd"
commit_work agent-work
assert_eq "odd: refused" "1" "$(push_work "HEAD:refs/heads/$odd")"
assert_contains "odd: names it" "$(cat "$T/err")" "default branch '$odd'"

section "core.hooksPath set: no hook written"
fresh_case hookspath
git -C "$WORK" config core.hooksPath .husky
run_prepare
if [[ ! -e "$WORK/.git/hooks/pre-push" && ! -e "$WORK/.husky" ]]; then
  pass "hookspath: nothing written"; else fail "hookspath: nothing written"; fi
assert_contains "hookspath: notice" "$(cat "$T/log")" "::notice::core.hooksPath is set"
assert_eq "hookspath: the setting is kept" ".husky" "$(git -C "$WORK" config core.hooksPath)"

section "a consumer's own pre-push hook keeps running"
fresh_case chain
cat > "$WORK/.git/hooks/pre-push" <<EOF
#!/bin/sh
printf 'args=%s\n' "\$*" > "$T/chain.log"
cat >> "$T/chain.log"
exit "\$(cat "$T/chain.rc")"
EOF
chmod +x "$WORK/.git/hooks/pre-push"
run_prepare
commit_work agent-work
printf 0 > "$T/chain.rc"
assert_eq "chain: the work branch is allowed" "0" "$(push_work HEAD:feature)"
assert_contains "chain: it gets git's arguments" "$(cat "$T/chain.log")" "args=origin file://"
assert_contains "chain: it gets git's stdin" "$(cat "$T/chain.log")" "refs/heads/feature"
printf 1 > "$T/chain.rc"
assert_eq "chain: its refusal still counts" "1" "$(push_work HEAD:feature2)"
printf 0 > "$T/chain.rc"; rm -f "$T/chain.log"
assert_eq "chain: the default branch is refused" "1" "$(push_work HEAD:main)"
if [[ ! -e "$T/chain.log" ]]; then pass "chain: refused before the consumer hook ran"; else
  fail "chain: refused before the consumer hook ran"; fi

section "a second run on a kept checkout does not chain the hook to itself"
git -C "$WORK" checkout -q main
PUSH_RUN_ID=43
run_prepare RUN_ID=43
commit_work second-run
assert_eq "kept: the work branch is allowed" "0" "$(push_work HEAD:feature3)"
assert_contains "kept: the consumer hook still runs" "$(cat "$T/chain.log" 2>/dev/null || true)" "refs/heads/feature3"
assert_eq "kept: the default branch is refused" "1" "$(push_work HEAD:main)"

unset PUSH_RUN_ID

section "the hook is inert outside its run"
# A self-hosted runner keeps .git/hooks: another job may push main on purpose.
fresh_case otherrun
run_prepare
commit_work agent-work
PUSH_RUN_ID=''
assert_eq "otherrun: refused while the run id is unknown" "1" "$(push_work HEAD:main)"
PUSH_RUN_ID=99
assert_eq "otherrun: another run pushes main" "0" "$(push_work HEAD:main)"
unset PUSH_RUN_ID

section "a hook manager that renames our hook"
# pre-commit moves an existing hook to pre-push.legacy and calls it from its own.
fresh_case legacy
printf '#!/bin/sh\ncat >> "%s"\n' "$T/consumer.log" > "$WORK/.git/hooks/pre-push"
chmod +x "$WORK/.git/hooks/pre-push"
run_prepare
manager_takes_over() {
  mv "$WORK/.git/hooks/pre-push" "$WORK/.git/hooks/pre-push.legacy"
  # shellcheck disable=SC2016  # expands in the hook
  printf '#!/bin/sh\nexec "$(dirname "$0")/pre-push.legacy" "$@"\n' > "$WORK/.git/hooks/pre-push"
  chmod +x "$WORK/.git/hooks/pre-push"
}
manager_takes_over
commit_work agent-work; rm -f "$T/consumer.log"
assert_eq "legacy: still refused" "1" "$(push_work HEAD:main)"
assert_eq "legacy: work branch allowed" "0" "$(push_work HEAD:feature)"
assert_contains "legacy: the consumer hook still runs" "$(cat "$T/consumer.log" 2>/dev/null || true)" "refs/heads/feature"
git -C "$WORK" checkout -q main
run_prepare RUN_ID=43
commit_work more; PUSH_RUN_ID=43
assert_eq "legacy, next run without a cleanup: no endless chain" "0" "$(timeout 20 bash -c "$(declare -f push_work); $(declare -p WORK T PUSH_RUN_ID | tr '\n' ';') push_work HEAD:feature2")"
assert_eq "legacy, next run: refused" "1" "$(push_work HEAD:main)"
unset PUSH_RUN_ID

section "a hook manager on both sides of our hook"
# Kept checkout: the manager's hook was set aside, then the agent ran the
# manager's install again. Each would call the other without end.
fresh_case bothsides
printf '#!/bin/sh\nexit 0\n' > "$WORK/.git/hooks/pre-push"; chmod +x "$WORK/.git/hooks/pre-push"
manager_takes_over
run_prepare
manager_takes_over
commit_work agent-work
assert_eq "bothsides: the push ends" "0" "$(timeout 20 bash -c "$(declare -f push_work); $(declare -p WORK T | tr '\n' ';') push_work HEAD:feature")"
assert_eq "bothsides: refused" "1" "$(push_work HEAD:main)"
git -C "$WORK" checkout -q main
run_prepare
assert_eq "bothsides, next run: no hook is left under the manager's name" "pre-push pre-push.consumer" \
  "$(cd "$WORK/.git/hooks" && printf '%s\n' pre-push* | grep -v sample | paste -sd' ')"

section "push-agent-commits.sh works from a prepared fresh branch"
fresh_case pushfresh
main_before="$(remote_tip main)"
run_prepare
commit_work one
assert_contains "pushfresh: pushed" "$(push_agent_commits)" "pushed=true"
assert_eq "pushfresh: the commit is on the run branch" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-1284-42)"
assert_eq "pushfresh: main unchanged" "$main_before" "$(remote_tip main)"

section "push-agent-commits.sh works from a continued PR branch"
# The PR's base is older than the depth-1 checkout of main.
fresh_case pushpr
pr_branch fix/1284-x
main_before="$(remote_tip main)"
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/1284-x)"
commit_work two
assert_contains "pushpr: pushed" "$(push_agent_commits)" "pushed=true"
assert_eq "pushpr: the commit is on the PR branch" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip fix/1284-x)"
assert_eq "pushpr: main unchanged" "$main_before" "$(remote_tip main)"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
