#!/usr/bin/env bash
#
# run-push-agent-commits-tests.sh — Layer-1 tests for
# scripts/push-agent-commits.sh (#1026). Every push goes to a local bare repo
# under a temp dir; nothing reaches a network remote.
#
# Usage: tests/run-push-agent-commits-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'
unset GITHUB_OUTPUT GITHUB_ACTIONS GITHUB_SERVER_URL GIT_CONFIG_COUNT \
  GIT_PUSH_TOKEN PUSH_APPLY DEFAULT_BRANCH
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PUSH="$ROOT/scripts/push-agent-commits.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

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
assert_contains() {
  if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "missing: $3 | in: $2"; fi
}
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | tail -1; }

# fresh_case <name> — a bare remote with one commit on main, cloned to work.
# Sets SRV, REMOTE and WORK. The remote sits at $SRV/o/r.git: with a token the
# script pushes to PIPELINE_SERVER_URL/REPO.git, never to the checkout's origin
# (#1026 hardening), and run_push points that at the same bare repo.
fresh_case() {
  local dir="$T/$1"
  mkdir -p "$dir/srv/o"
  SRV="$dir/srv"
  REMOTE="$SRV/o/r.git"
  WORK="$dir/work"
  git init -q --bare -b main "$REMOTE"
  git clone -q "$REMOTE" "$dir/seed" 2>/dev/null
  git -C "$dir/seed" checkout -q -b main
  git -C "$dir/seed" commit -q --allow-empty -m base
  git -C "$dir/seed" push -q origin main
  git clone -q "$REMOTE" "$WORK"
}
commit_in() { git -C "$1" commit -q --allow-empty -m "$2"; }
remote_tip() { git -C "$REMOTE" rev-parse --verify -q "refs/heads/$1" || printf 'absent'; }

# run_push [VAR=value ...] — runs the script inside $WORK. The cd is checked so
# a failed cd can never run a PUSH_APPLY=1 push from this repo's own checkout.
# Prints the script's stdout; the exit code goes to $T/ec.
run_push() {
  local ec=0
  (
    cd "$WORK" || exit 99
    env DEFAULT_BRANCH=main PUSH_APPLY=1 PIPELINE_SERVER_URL="file://$SRV" REPO=o/r \
      "$@" bash "$PUSH" 2>"$T/stderr"
  ) || ec=$?
  printf '%s' "$ec" > "$T/ec"
}

section "a branch the agent never pushed is created on the remote"
fresh_case never_pushed
git -C "$WORK" checkout -q -b ai/issue-7
commit_in "$WORK" one; commit_in "$WORK" two
out="$(run_push)"
assert_eq "never_pushed_branch_is_pushed: pushed=true" "true" "$(field "$out" pushed)"
assert_eq "never_pushed_branch_is_pushed: remote tip" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"

section "an existing remote branch gets the commits made after the expiry"
fresh_case existing
git -C "$WORK" checkout -q -b ai/issue-7
commit_in "$WORK" one
git -C "$WORK" push -q origin ai/issue-7
commit_in "$WORK" two; commit_in "$WORK" three
out="$(run_push)"
assert_eq "existing_branch_gets_new_commits: pushed=true" "true" "$(field "$out" pushed)"
assert_eq "existing_branch_gets_new_commits: remote tip" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"

section "an up-to-date branch is a no-op push"
fresh_case uptodate
git -C "$WORK" checkout -q -b ai/issue-7
commit_in "$WORK" one
git -C "$WORK" push -q origin ai/issue-7
before="$(remote_tip ai/issue-7)"
out="$(run_push)"
assert_eq "up_to_date_branch_is_noop: pushed=true" "true" "$(field "$out" pushed)"
assert_eq "up_to_date_branch_is_noop: remote tip unchanged" "$before" "$(remote_tip ai/issue-7)"

section "the default branch is never pushed"
fresh_case default
before="$(remote_tip main)"
commit_in "$WORK" on-main
out="$(run_push)"
assert_eq "default_branch_is_never_pushed: pushed=none" "none" "$(field "$out" pushed)"
assert_contains "default_branch_is_never_pushed: warns" "$out" "::warning"
assert_contains "default_branch_is_never_pushed: names the count" "$out" "1 commit"
assert_eq "default_branch_is_never_pushed: remote main unchanged" "$before" "$(remote_tip main)"

section "a detached HEAD is skipped"
fresh_case detached
git -C "$WORK" checkout -q -b ai/issue-7
commit_in "$WORK" one
git -C "$WORK" checkout -q --detach
out="$(run_push)"
assert_eq "detached_head_is_skipped: pushed=none" "none" "$(field "$out" pushed)"
assert_eq "detached_head_is_skipped: no remote branch" "absent" "$(remote_tip ai/issue-7)"
assert_eq "detached_head_is_skipped: no HEAD branch" "absent" "$(remote_tip HEAD)"

section "a branch with no commits ahead is not created"
fresh_case noahead
git -C "$WORK" checkout -q -b ai/issue-7
out="$(run_push)"
assert_eq "no_commits_ahead_is_none: pushed=none" "none" "$(field "$out" pushed)"
assert_eq "no_commits_ahead_is_none: no remote branch" "absent" "$(remote_tip ai/issue-7)"

section "a diverged remote branch fails softly and is never forced"
fresh_case nonff
git -C "$WORK" checkout -q -b ai/issue-7
commit_in "$WORK" one
git -C "$WORK" push -q origin ai/issue-7
git clone -q "$REMOTE" "$T/nonff/other"
git -C "$T/nonff/other" checkout -q ai/issue-7
commit_in "$T/nonff/other" theirs
git -C "$T/nonff/other" push -q origin ai/issue-7
theirs="$(remote_tip ai/issue-7)"
commit_in "$WORK" ours
out="$(run_push)"
assert_eq "non_fast_forward_fails_softly: pushed=failed" "failed" "$(field "$out" pushed)"
assert_eq "non_fast_forward_fails_softly: exit 0" "0" "$(cat "$T/ec")"
assert_contains "non_fast_forward_fails_softly: warns" "$out" "::warning"
assert_eq "non_fast_forward_fails_softly: remote tip unchanged" "$theirs" "$(remote_tip ai/issue-7)"
warning="$(grep '::warning' <<<"$out" || true)"
assert_eq "non_fast_forward_fails_softly: the warning is one annotation line" \
  "1" "$(grep -c '::warning' <<<"$warning")"
assert_contains "non_fast_forward_fails_softly: git's newlines are escaped" "$warning" "%0A"

section "writes off is a dry run"
fresh_case dry
git -C "$WORK" checkout -q -b ai/issue-7
commit_in "$WORK" one
out="$(run_push PUSH_APPLY=0)"
assert_eq "apply_off_is_dry: pushed=dry" "dry" "$(field "$out" pushed)"
assert_eq "apply_off_is_dry: no remote branch" "absent" "$(remote_tip ai/issue-7)"

section "writes default off outside GitHub Actions"
out="$( (cd "$WORK" && env -u PUSH_APPLY DEFAULT_BRANCH=main bash "$PUSH" 2>/dev/null) || true)"
assert_eq "apply_unset_outside_actions_is_dry" "dry" "$(field "$out" pushed)"
assert_eq "apply_unset_outside_actions: no remote branch" "absent" "$(remote_tip ai/issue-7)"

section "a planted pre-push hook does not run with the fresh token"
fresh_case hook
git -C "$WORK" checkout -q -b ai/issue-7
commit_in "$WORK" one
printf '#!/bin/sh\nexit 1\n' > "$WORK/.git/hooks/pre-push"
chmod +x "$WORK/.git/hooks/pre-push"
out="$(run_push)"
assert_eq "control: without a token the planted hook blocks the push" \
  "failed" "$(field "$out" pushed)"
out="$(run_push GIT_PUSH_TOKEN=x)"
assert_eq "planted_pre_push_hook_is_ignored: pushed=true" "true" "$(field "$out" pushed)"
assert_eq "planted_pre_push_hook_is_ignored: remote tip" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"
assert_contains "planted_pre_push_hook_is_ignored: header masked" "$out" "::add-mask::"
if grep -q 'x-access-token' <<<"$out$(cat "$T/stderr")"; then
  fail "the token never reaches the output"
else
  pass "the token never reaches the output"
fi

section "the push does not write .git/config"
fresh_case noconfig
git -C "$WORK" checkout -q -b ai/issue-7
commit_in "$WORK" one
before="$(git -C "$WORK" config --local --list | sort)"
out="$(run_push GIT_PUSH_TOKEN=x)"
assert_eq "push_leaves_git_config_untouched: pushed=true" "true" "$(field "$out" pushed)"
assert_eq "push_leaves_git_config_untouched" "$before" \
  "$(git -C "$WORK" config --local --list | sort)"

section "a missing origin/<default> ref still pushes the agent's branch"
fresh_case noref
git -C "$WORK" checkout -q -b ai/issue-7
commit_in "$WORK" one
git -C "$WORK" update-ref -d refs/remotes/origin/main
out="$(run_push)"
assert_eq "missing_default_ref_still_pushes: pushed=true" "true" "$(field "$out" pushed)"
assert_contains "missing_default_ref_still_pushes: warns" "$out" "::warning"
assert_eq "missing_default_ref_still_pushes: remote tip" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"

section "DEFAULT_BRANCH is required"
fresh_case nodefault
out="$( (cd "$WORK" && env -u DEFAULT_BRANCH PUSH_APPLY=1 bash "$PUSH" >/dev/null 2>&1); printf '%s' "$?")"
assert_eq "missing_default_branch_exits_2" "2" "$out"

section "the result lands in GITHUB_OUTPUT"
fresh_case ghout
git -C "$WORK" checkout -q -b ai/issue-7
commit_in "$WORK" one
run_push GITHUB_OUTPUT="$T/out" >/dev/null
assert_eq "github_output_written" "pushed=true" "$(cat "$T/out" 2>/dev/null || printf 'missing')"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
