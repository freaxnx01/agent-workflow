#!/usr/bin/env bash
#
# run-prepare-agent-branch-tests.sh — Layer-1 tests for
# scripts/prepare-agent-branch.sh (#743). A re-dispatched run committed on the
# checked-out default branch and pushed it. These pin: the agent never starts on
# the default branch, a re-dispatch with an open pipeline PR starts on that PR's
# head branch, and a pre-push hook refuses the default branch.
#
# No network: every origin is a local bare repo; gh is never called.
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
  git clone -q --depth 1 "file://$REMOTE" "$WORK"
}
# pr_branch <ref> — an open PR branch on the remote, one commit ahead of a main
# that then moves on, so the branch's base is older than the shallow checkout.
pr_branch() {
  git -C "$SEED" checkout -q -b "$1"
  git -C "$SEED" commit -q --allow-empty -m wip
  git -C "$SEED" push -q origin "$1"
  git -C "$SEED" checkout -q main
  git -C "$SEED" commit -q --allow-empty -m "main moved on"
  git -C "$SEED" push -q origin main
  rm -rf "$WORK"
  git clone -q --depth 1 "file://$REMOTE" "$WORK"
}
prs_json() {  # <head ref>
  printf '[{"number":1297,"isDraft":true,"headRefOid":"x","headRefName":"%s","author":{"login":"github-actions[bot]"},"closingIssuesReferences":[{"number":1284,"repository":{"name":"r","owner":{"login":"o"}}}]}]' "$1"
}
# run_prepare [VAR=value ...] — the script in $WORK. The cd is checked: run from
# this repo's own checkout it would switch the developer's branch. stdout and
# stderr go to $T/log, the outputs to $T/out, the exit code to $T/ec.
run_prepare() {
  local ec=0
  : > "$T/out"
  (
    cd "$WORK" || exit 99
    env ISSUE_NUMBER=1284 DEFAULT_BRANCH=main RUN_ID=42 REPO=o/r PIPELINE_PRS_JSON='[]' \
      GITHUB_OUTPUT="$T/out" "$@" bash "$SCRIPT"
  ) >"$T/log" 2>&1 || ec=$?
  printf '%s' "$ec" > "$T/ec"
}
head_branch() { git -C "$WORK" symbolic-ref -q HEAD || printf 'detached'; }
remote_tip() { git -C "$REMOTE" rev-parse --verify -q "refs/heads/$1" || printf 'absent'; }
output() { sed -n "s/^$1=//p" "$T/out" | tail -1; }
commit_work() { git -C "$WORK" commit -q --allow-empty -m "$1"; }
# push_work <refspec...> — the agent's own push; its exit code, stderr in $T/err.
push_work() { local ec=0; git -C "$WORK" push -q origin "$@" 2>"$T/err" || ec=$?; printf '%s' "$ec"; }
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
run_prepare RUN_ID=43
commit_work second-run
assert_eq "kept: the work branch is allowed" "0" "$(push_work HEAD:feature3)"
assert_contains "kept: the consumer hook still runs" "$(cat "$T/chain.log" 2>/dev/null || true)" "refs/heads/feature3"
assert_eq "kept: the default branch is refused" "1" "$(push_work HEAD:main)"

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
