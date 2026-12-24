#!/usr/bin/env bash
#
# run-self-fix-plan-tests.sh — Layer-1 tests for the self-fix plan guard
# (#1064). A self-fix iteration reverted a whole plan task to satisfy a
# low-severity scope note (#1059); these tests pin the parts that stop it:
# scripts/lib/plan-scope.sh, scripts/check-plan-loss.sh, the push guard in
# scripts/self-fix-pr.sh, and the plan section both prompts now carry.
#
# No network: gh is mocked, and the "remote" is a local bare repo.
#
# Usage: tests/run-self-fix-plan-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOSS="$ROOT/scripts/check-plan-loss.sh"
COVERAGE="$ROOT/scripts/check-plan-coverage.sh"
BODY="$ROOT/tests/fixtures/issue-body-self-fix-plan-loss.md"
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
assert_ne() {
  if [[ "$3" != "$2" ]]; then pass "$1"; else fail "$1" "expected anything but: $2"; fi
}
assert_contains() {
  if [[ "$3" == *"$2"* ]]; then pass "$1"; else fail "$1" "missing: $2 | in: $3"; fi
}
assert_not_contains() {
  if [[ "$3" != *"$2"* ]]; then pass "$1"; else fail "$1" "unexpected: $2 | in: $3"; fi
}

# shellcheck source=scripts/lib/plan-scope.sh
source "$ROOT/scripts/lib/plan-scope.sh"

# ---------------------------------------------------------------------------
section "check-plan-loss.sh — which plan files a fix dropped"

# The five paths tasks 1 and 3 name, as a PR that implements the whole plan
# would have changed them (`scripts/probe.sh:3-9` without its line range).
printf '%s\n' \
  scripts/exclude.sh \
  tests/run-exclude-tests.sh \
  tests/run-scrub-tests.sh \
  scripts/probe.sh \
  docs/hardening.md > "$T/all.txt"

# loss <before-file> <after-file> [body-file]
loss() {
  ISSUE_BODY_FILE="${3:-$BODY}" BEFORE_FILES_FILE="$1" AFTER_FILES_FILE="$2" bash "$LOSS"
}

printf '%s\n' scripts/exclude.sh tests/run-exclude-tests.sh > "$T/after-task1.txt"
assert_eq "a fix that reverts all of Task 3 names its three files" \
  "$(printf '3\tdocs/hardening.md\n3\tscripts/probe.sh\n3\ttests/run-scrub-tests.sh')" \
  "$(loss "$T/all.txt" "$T/after-task1.txt")"

grep -vxF -- 'scripts/probe.sh' "$T/all.txt" > "$T/after-no-probe.txt"
assert_eq "reverting one planned file names that file only" \
  "$(printf '3\tscripts/probe.sh')" \
  "$(loss "$T/all.txt" "$T/after-no-probe.txt")"

cat "$T/all.txt" > "$T/after-extra.txt"
printf 'extra.txt\n' >> "$T/after-extra.txt"
assert_eq "a fix that only adds a file loses nothing" "" \
  "$(loss "$T/all.txt" "$T/after-extra.txt")"

grep -vxF -- 'docs/hardening.md' "$T/all.txt" > "$T/before-partial.txt"
assert_eq "a planned file the PR never touched is not a loss" "" \
  "$(loss "$T/before-partial.txt" "$T/before-partial.txt")"

cat "$T/all.txt" > "$T/before-unplanned.txt"
printf 'unplanned.txt\n' >> "$T/before-unplanned.txt"
assert_eq "dropping an unplanned file is not a loss" "" \
  "$(loss "$T/before-unplanned.txt" "$T/all.txt")"

cat > "$T/body-shared.md" <<'EOF'
## Implementation Plan

### Task 1: Code

**Files:** `scripts/a.sh`

### Task 2: More code

**Files:** `scripts/a.sh`
EOF
printf 'scripts/a.sh\n' > "$T/before-shared.txt"
: > "$T/after-shared.txt"
assert_eq "a file two tasks name is reported for both" \
  "$(printf '1\tscripts/a.sh\n2\tscripts/a.sh')" \
  "$(loss "$T/before-shared.txt" "$T/after-shared.txt" "$T/body-shared.md")"

# Whole-line matches on both sides: `scripts/a.sh.bak` is not `scripts/a.sh`.
printf '%s\n' scripts/a.sh scripts/a.sh.bak > "$T/before-bak.txt"
printf 'scripts/a.sh.bak\n' > "$T/after-bak.txt"
assert_eq "a dropped file is lost even when a longer path still changes" \
  "$(printf '1\tscripts/a.sh\n2\tscripts/a.sh')" \
  "$(loss "$T/before-bak.txt" "$T/after-bak.txt" "$T/body-shared.md")"
: > "$T/after-none.txt"
assert_eq "a longer path the PR changed does not stand in for a planned one" "" \
  "$(loss "$T/after-bak.txt" "$T/after-none.txt" "$T/body-shared.md")"

printf 'Just a description, no plan.\n' > "$T/plain.md"
rc=0
out="$(loss "$T/all.txt" "$T/after-task1.txt" "$T/plain.md")" || rc=$?
assert_eq "a body without a plan reports nothing" "" "$out"
assert_eq "a body without a plan still exits 0" "0" "$rc"

rc=0
ISSUE_BODY_FILE="$BODY" BEFORE_FILES_FILE="$T/all.txt" bash "$LOSS" >/dev/null 2>&1 || rc=$?
assert_eq "an unset AFTER_FILES_FILE exits 2" "2" "$rc"

# ---------------------------------------------------------------------------
section "check-plan-coverage.sh still grades the incident the same way"

grade() { ISSUE_BODY_FILE="$BODY" CHANGED_FILES_FILE="$1" bash "$COVERAGE"; }
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

out="$(grade "$T/all.txt")"
assert_eq "the whole plan grades complete" "complete" "$(field "$out" coverage)"
out="$(grade "$T/after-task1.txt")"
assert_eq "the shrunken diff grades partial" "partial" "$(field "$out" coverage)"
assert_eq "the shrunken diff names Task 3" "3" "$(field "$out" missing-tasks)"

# ---------------------------------------------------------------------------
section "plan_scope_markdown — the plan as both prompts see it"

scope="$(plan_scope_markdown "$BODY")"
# The needles below are Markdown: the backticks are code spans and the
# backslash is part of a criterion's text, so they stay single-quoted.
# shellcheck disable=SC2016
assert_contains "scope lists task 3 with its files" \
  '- Task 3: Review leftovers — files: `tests/run-scrub-tests.sh`, `scripts/probe.sh`, `docs/hardening.md`' "$scope"
assert_contains "a task without files says so" '- Task 2: Run the suite — files: none named' "$scope"
# shellcheck disable=SC2016
assert_contains "scope keeps a criterion verbatim" \
  '- [ ] The prompt names R&D paths such as `a\nb` and {{DIFF}} literally.' "$scope"
assert_not_contains "scope stops before the spec section" 'docs/spec.md' "$scope"
assert_eq "no plan and no criteria renders nothing" "" "$(plan_scope_markdown "$T/plain.md")"

# ---------------------------------------------------------------------------
section "fetch-pr-plan.sh — the plan behind a PR (gh mocked)"

FETCH_PLAN="$ROOT/scripts/fetch-pr-plan.sh"
MOCKS="$ROOT/tests/mocks"

cat > "$T/pr.json" <<'EOF'
{
  "number": 99,
  "state": "OPEN",
  "isDraft": true,
  "isCrossRepository": false,
  "headRefOid": "1111111111111111111111111111111111111111",
  "headRefName": "fix-branch",
  "author": { "login": "app/github-actions" },
  "body": "Closes #1020",
  "closingIssuesReferences": [
    { "number": 1020, "repository": { "name": "r", "owner": { "login": "o" } } }
  ]
}
EOF
cat > "$T/pr-two-issues.json" <<'EOF'
{
  "number": 99,
  "state": "OPEN",
  "isDraft": true,
  "isCrossRepository": false,
  "headRefOid": "1111111111111111111111111111111111111111",
  "headRefName": "fix-branch",
  "author": { "login": "app/github-actions" },
  "body": "Closes #1020 and closes #1021",
  "closingIssuesReferences": [
    { "number": 1020, "repository": { "name": "r", "owner": { "login": "o" } } },
    { "number": 1021, "repository": { "name": "r", "owner": { "login": "o" } } }
  ]
}
EOF
printf 'main\n' > "$T/base-ref.txt"

# First match in argv wins, so the PR lookup (which carries
# closingIssuesReferences) is listed before the narrower baseRefName call.
write_plan_map() {
  { printf 'closingIssuesReferences\t%s\n' "$1"
    printf 'issue view 1020\t%s\n' "$BODY"
    printf 'baseRefName\t%s\n' "$T/base-ref.txt"
  } > "$T/plan.map"
}

# fetch_plan <plan-dir> [extra env assignments...] → RC, OUT
fetch_plan() {
  local dir="$1"; shift
  RC=0
  OUT="$(env PATH="$MOCKS:$PATH" GH_MOCK_LOG="$T/gh.log" GH_MOCK_STDOUT_MAP="$T/plan.map" \
    REPO=o/r PR_NUMBER=99 PLAN_DIR="$dir" "$@" \
    bash "$FETCH_PLAN" 2>&1)" || RC=$?
}

write_plan_map "$T/pr.json"
fetch_plan "$T/plan-ok"
assert_eq "a pipeline draft PR yields its issue's plan" "0" "$RC"
assert_eq "the issue body is written verbatim" "$(cat "$BODY")" "$(cat "$T/plan-ok/issue-body.md" 2>/dev/null || true)"
assert_eq "the PR's base branch is written" "main" "$(cat "$T/plan-ok/base-ref" 2>/dev/null || true)"

: > "$T/step-output.txt"
fetch_plan "$T/plan-go" GITHUB_OUTPUT="$T/step-output.txt"
assert_eq "the lookup leaks nothing into the calling step's outputs" "" "$(cat "$T/step-output.txt")"

write_plan_map "$T/pr-two-issues.json"
fetch_plan "$T/plan-two"
assert_eq "a PR closing two issues has no single plan" "1" "$RC"

write_plan_map "$T/pr.json"
printf 'issue view 1020\n' > "$T/plan-fail.map"
fetch_plan "$T/plan-fail" GH_MOCK_FAIL_MAP="$T/plan-fail.map"
assert_eq "an unreadable issue body is not available" "1" "$RC"

rc=0
env PATH="$MOCKS:$PATH" GH_MOCK_LOG="$T/gh.log" REPO=o/r PLAN_DIR="$T/plan-env" \
  bash "$FETCH_PLAN" >/dev/null 2>&1 || rc=$?
assert_eq "a missing PR_NUMBER exits 2" "2" "$rc"

# ---------------------------------------------------------------------------
section "self-fix-pr.sh — a fix that drops plan work is not pushed"

SELF_FIX_PR="$ROOT/scripts/self-fix-pr.sh"
CONCERNS="$T/concerns.json"
printf '%s' '{"verdict":"request_changes","summary":"x","concerns":[{"severity":"low","message":"mixed scope: the #1024 leftovers belong in their own PR"}]}' \
  > "$CONCERNS"

PLAN_FILES=(scripts/exclude.sh tests/run-exclude-tests.sh tests/run-scrub-tests.sh scripts/probe.sh docs/hardening.md)

# A bare "remote" plus a work repo whose fix-branch changes all five plan
# files and adds one file no task names.
make_pr_repo() {
  WORK="$(mktemp -d "$T/work.XXXXXX")"
  REMOTE="$(mktemp -d "$T/remote.XXXXXX")"
  git init --bare -q -b main "$REMOTE"
  git init -q -b main "$WORK"
  (
    cd "$WORK"
    git remote add origin "$REMOTE"
    for f in "${PLAN_FILES[@]}"; do mkdir -p "$(dirname "$f")"; printf 'base\n' > "$f"; done
    printf 'base\n' > other.txt
    git add -A
    git -c user.email=t@e -c user.name=t commit -q -m init
    git push -q origin main
    git checkout -q -b fix-branch
    for f in "${PLAN_FILES[@]}"; do printf 'fixed\n' >> "$f"; done
    printf 'notes\n' > notes.txt
    git add -A
    git -c user.email=t@e -c user.name=t commit -q -m 'the PR'
    git push -q origin fix-branch
  )
}

write_agent() {
  local path="$T/$1"; shift
  { printf '#!/usr/bin/env bash\nset -euo pipefail\n'; printf '%s\n' "$@"; } > "$path"
  chmod +x "$path"
}

write_agent agent-revert-task3 \
  'git checkout origin/main -- tests/run-scrub-tests.sh scripts/probe.sh docs/hardening.md' \
  "printf 'more\\n' >> scripts/exclude.sh"
write_agent agent-revert-probe \
  'git checkout origin/main -- scripts/probe.sh' \
  "printf 'more\\n' >> scripts/exclude.sh"
write_agent agent-edit-probe "printf 'more\\n' >> scripts/probe.sh"
write_agent agent-delete-unplanned 'git rm -q notes.txt'
write_agent agent-edit-exclude "printf 'more\\n' >> scripts/exclude.sh"
write_agent agent-restore-tip-hardening \
  'git checkout origin/main -- docs/hardening.md' \
  "printf 'more\\n' >> scripts/exclude.sh"
# The agent's own command substitution, run inside the agent, not here.
# shellcheck disable=SC2016
write_agent agent-restore-mergebase-hardening \
  'git checkout "$(git merge-base origin/main HEAD)" -- docs/hardening.md' \
  "printf 'more\\n' >> scripts/exclude.sh"
write_agent agent-remove-plan \
  "rm -f '$T/body-gone.md'" \
  "printf 'more\\n' >> scripts/exclude.sh"
write_agent agent-capture-prompt \
  "cp \"\$1\" '$T/prompt.txt'" \
  "printf 'more\\n' >> scripts/exclude.sh"

# run_fix <agent> [extra env assignments...] → RC, OUT, $T/sha.txt, $T/scope.txt,
# $T/gh-body.log. A later assignment of the same name wins, so a case can turn
# ISSUE_BODY_FILE off with `ISSUE_BODY_FILE=`.
run_fix() {
  local agent="$T/$1"; shift
  : > "$T/sha.txt"; : > "$T/scope.txt"; : > "$T/gh.log"; : > "$T/gh-body.log"
  rm -f "$T/prompt.txt"
  RC=0
  OUT="$(env PATH="$MOCKS:$PATH" GH_MOCK_LOG="$T/gh.log" GH_MOCK_BODY_LOG="$T/gh-body.log" \
    WORK_DIR="$WORK" SKIP_CLONE=1 REPO=o/r HEAD_REF=fix-branch ITERATION=1 \
    ISSUE_BODY_FILE="$BODY" PR_BASE_REF=main \
    SELF_FIX_SHA_FILE="$T/sha.txt" SELF_FIX_SCOPE_FILE="$T/scope.txt" \
    FIX_AGENT_CMD="$agent" "$@" \
    bash "$SELF_FIX_PR" 99 "$CONCERNS" 2>&1)" || RC=$?
}

remote_head() { git -C "$REMOTE" rev-parse fix-branch; }

make_pr_repo
before="$(remote_head)"
run_fix agent-revert-task3
comment="$(cat "$T/gh-body.log")"
assert_eq "reverting a plan task exits 3" "3" "$RC"
assert_eq "the branch on the remote did not move" "$before" "$(remote_head)"
assert_eq "no pushed SHA is reported" "" "$(cat "$T/sha.txt")"
assert_contains "the run is annotated as an error" '::error::self-fix-pr: fix not pushed' "$OUT"
assert_contains "the error names the task" 'Task 3' "$OUT"
assert_contains "the comment names the task" 'Task 3' "$comment"
assert_contains "the comment names the scrub test" 'tests/run-scrub-tests.sh' "$comment"
assert_contains "the comment names the probe" 'scripts/probe.sh' "$comment"
assert_contains "the comment names the hardening doc" 'docs/hardening.md' "$comment"
assert_not_contains "the comment does not name the task that survived" 'Task 1' "$comment"

make_pr_repo
run_fix agent-revert-probe
comment="$(cat "$T/gh-body.log")"
assert_eq "reverting one planned file also exits 3" "3" "$RC"
assert_contains "the comment names the reverted file" 'scripts/probe.sh' "$comment"
assert_not_contains "the comment stays to what was lost" 'docs/hardening.md' "$comment"

make_pr_repo
before="$(remote_head)"
run_fix agent-edit-probe
assert_eq "editing a planned file further is a normal fix" "0" "$RC"
assert_ne "a normal fix reaches the remote" "$before" "$(remote_head)"

make_pr_repo
before="$(remote_head)"
run_fix agent-delete-unplanned
assert_eq "deleting an unplanned file the PR added is allowed" "0" "$RC"
assert_ne "deleting an unplanned file reaches the remote" "$before" "$(remote_head)"

make_pr_repo
before="$(remote_head)"
printf 'pr comment\n' > "$T/comment-fail.map"
run_fix agent-revert-task3 GH_MOCK_FAIL_MAP="$T/comment-fail.map"
assert_eq "a comment that cannot be posted still holds the fix" "3" "$RC"
assert_eq "and the branch still did not move" "$before" "$(remote_head)"
assert_contains "the failed comment is annotated" '::warning::' "$OUT"

make_pr_repo
before="$(remote_head)"
run_fix agent-revert-task3 ISSUE_BODY_FILE=
assert_eq "without a plan the fix goes ahead" "0" "$RC"
assert_ne "without a plan the fix reaches the remote" "$before" "$(remote_head)"

make_pr_repo
run_fix agent-revert-task3 PR_BASE_REF=no-such-branch
assert_eq "an unresolvable base branch does not block the fix" "0" "$RC"
assert_contains "an unresolvable base branch is annotated" '::warning::' "$OUT"
assert_contains "and says the guard is off" 'plan guard is off' "$OUT"

make_pr_repo
(
  cd "$WORK"
  git checkout -q main
  printf 'moved\n' >> other.txt
  git add -A
  git -c user.email=t@e -c user.name=t commit -q -m 'base moved on'
  git push -q origin main
  git checkout -q fix-branch
  git fetch -q origin
)
run_fix agent-edit-probe
assert_eq "a base branch that moved on does not fire the guard" "0" "$RC"

# move_base <file> <line>: main moves on by one more line in <file>, after the
# PR branched off.
move_base() {
  (
    cd "$WORK"
    git checkout -q main
    printf '%s\n' "$2" >> "$1"
    git add -A
    git -c user.email=t@e -c user.name=t commit -q -m 'base moved on'
    git push -q origin main
    git checkout -q fix-branch
    git fetch -q origin
  )
}

# The PR leaves <file> as main had it when the PR branched off.
unplan_file() {
  (
    cd "$WORK"
    git checkout -q origin/main -- "$1"
    git -c user.email=t@e -c user.name=t commit -q -m "drop $1 from the PR"
    git push -q origin fix-branch
  )
}

make_pr_repo
move_base docs/hardening.md main-moved
before="$(remote_head)"
run_fix agent-restore-tip-hardening
comment="$(cat "$T/gh-body.log")"
assert_eq "restoring a planned file to the moved base tip exits 3" "3" "$RC"
assert_eq "and the branch on the remote did not move" "$before" "$(remote_head)"
assert_contains "and the comment names the restored file" 'docs/hardening.md' "$comment"

make_pr_repo
move_base docs/hardening.md main-moved
before="$(remote_head)"
run_fix agent-restore-mergebase-hardening
assert_eq "restoring a planned file to the merge base exits 3 when the base moved" "3" "$RC"
assert_eq "and that branch did not move either" "$before" "$(remote_head)"

make_pr_repo
unplan_file docs/hardening.md
move_base docs/hardening.md main-moved
before="$(remote_head)"
run_fix agent-restore-tip-hardening
assert_eq "syncing a planned file the PR never changed is a normal fix" "0" "$RC"
assert_ne "and it reaches the remote" "$before" "$(remote_head)"

make_pr_repo
move_base scripts/probe.sh fixed
run_fix agent-edit-exclude
assert_eq "a planned change main already has is no work to lose" "0" "$RC"

make_pr_repo
before="$(remote_head)"
cp "$BODY" "$T/body-gone.md"
run_fix agent-remove-plan ISSUE_BODY_FILE="$T/body-gone.md"
assert_eq "a guard that cannot check the fix holds it" "1" "$RC"
assert_contains "and says it is not pushing" 'could not check the fix against the plan' "$OUT"
assert_eq "and the branch did not move" "$before" "$(remote_head)"

make_pr_repo
before="$(remote_head)"
run_fix agent-revert-task3 ISSUE_BODY_FILE="$T/plain.md"
assert_eq "a body without a plan lets the fix go ahead" "0" "$RC"
assert_contains "a body without a plan says the guard is off" \
  '::warning::self-fix-pr: could not read the plan; the plan guard is off' "$OUT"
assert_ne "and the fix reaches the remote" "$before" "$(remote_head)"

# ---------------------------------------------------------------------------
section "self-fix-pr.sh — the clone path reads the plan itself"

# gh clones from the local bare remote; every other call goes to the shared
# mock. The script points origin at github.com with the token in it -- the
# insteadOf rewrite sends that URL back to the local remote, so nothing here
# can reach the network.
mkdir -p "$T/clone-bin"
cat > "$T/clone-bin/gh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [[ "\${1:-} \${2:-}" == "repo clone" ]]; then
  exec git clone -q "\$CLONE_REMOTE" "\$4"
fi
exec '$MOCKS/gh' "\$@"
EOF
chmod +x "$T/clone-bin/gh"

# run_clone_fix <agent> [extra env assignments...] → RC, OUT
run_clone_fix() {
  local agent="$T/$1"; shift
  local dir; dir="$(mktemp -d "$T/clone.XXXXXX")"
  : > "$T/gh.log"; : > "$T/gh-body.log"; rm -f "$T/plan.map.seen"
  RC=0
  OUT="$(env PATH="$T/clone-bin:$MOCKS:$PATH" CLONE_REMOTE="$REMOTE" \
    GH_MOCK_LOG="$T/gh.log" GH_MOCK_BODY_LOG="$T/gh-body.log" GH_MOCK_STDOUT_MAP="$T/plan.map" \
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$REMOTE.insteadOf" \
    GIT_CONFIG_VALUE_0="https://x-access-token:test-token@github.com/o/r.git" \
    GH_TOKEN=test-token WORK_DIR="$dir" SKIP_CLONE=0 REPO=o/r HEAD_REF=fix-branch ITERATION=1 \
    ISSUE_BODY_FILE= PR_BASE_REF= FIX_AGENT_CMD="$agent" "$@" \
    bash "$SELF_FIX_PR" 99 "$CONCERNS" 2>&1)" || RC=$?
}

write_plan_map "$T/pr.json"
make_pr_repo
before="$(remote_head)"
run_clone_fix agent-revert-task3
assert_eq "a cloned fix that reverts a plan task exits 3" "3" "$RC"
assert_eq "and the branch on the remote did not move" "$before" "$(remote_head)"
assert_contains "and the comment names the task" 'Task 3' "$(cat "$T/gh-body.log")"

make_pr_repo
before="$(remote_head)"
run_clone_fix agent-edit-probe
assert_eq "a cloned normal fix exits 0" "0" "$RC"
assert_ne "and is pushed" "$before" "$(remote_head)"

make_pr_repo
before="$(remote_head)"
run_clone_fix agent-revert-task3 GH_MOCK_FAIL_MAP="$T/plan-fail.map"
assert_eq "a plan that cannot be fetched does not block the fix" "0" "$RC"
assert_contains "and is annotated" \
  '::warning::self-fix-pr: could not read the plan; the plan guard is off' "$OUT"
assert_ne "and the fix is pushed" "$before" "$(remote_head)"

# ---------------------------------------------------------------------------
section "self-fix prompt — the plan the fix agent must not revert"

make_pr_repo
run_fix agent-capture-prompt
prompt="$(cat "$T/prompt.txt")"
assert_contains "fix prompt lists the plan tasks" '- Task 3: Review leftovers' "$prompt"
# Markdown needles: the backticks are code spans, the backslash is the
# criterion's own text.
# shellcheck disable=SC2016
assert_contains "fix prompt keeps a criterion verbatim" 'R&D paths such as `a\nb` and {{DIFF}} literally' "$prompt"
assert_contains "fix prompt: plan work is in scope" 'in scope by definition' "$prompt"
assert_contains "fix prompt: no revert for a note" 'Never revert or delete it to satisfy a concern' "$prompt"
assert_contains "fix prompt: low severity" 'never justifies deleting or reverting' "$prompt"
assert_not_contains "no placeholder is left" '{{PLAN_SCOPE}}' "$prompt"
assert_eq "the scope file carries the same list" \
  "$(plan_scope_markdown "$BODY")" "$(cat "$T/scope.txt")"

make_pr_repo
run_fix agent-capture-prompt ISSUE_BODY_FILE=
prompt="$(cat "$T/prompt.txt")"
assert_contains "without a plan the prompt says so" \
  '(No plan could be read for this pull request.)' "$prompt"
assert_not_contains "and leaves no placeholder" '{{PLAN_SCOPE}}' "$prompt"
assert_eq "and the scope file stays empty" "" "$(cat "$T/scope.txt")"

# ---------------------------------------------------------------------------
section "review prompt — the plan work a re-review must still find"

REVIEW_PR="$ROOT/scripts/review-pr.sh"
printf 'diff --git a/foo b/foo\n--- a/foo\n+++ b/foo\n@@ -1 +1 @@\n-old\n+new\n' > "$T/tiny.diff"

# review_prompt [extra env assignments...] → the prompt the reviewer was given
review_prompt() {
  mkdir -p "$T/runner-temp"
  rm -f "$T/review-prompt.txt"
  env RUNNER_TEMP="$T/runner-temp" GITHUB_OUTPUT="$T/review-out.txt" \
    PR_NUMBER=42 REPO=o/r AGENT=claude HEAD_SHA=abc123 \
    DIFF_FILE="$T/tiny.diff" EXISTING_COMMENTS='' DRY_RUN=1 \
    AGENT_CMD="$ROOT/tests/mocks/agent-review" \
    AGENT_FIXTURE="$ROOT/tests/fixtures/review-approve.json" \
    AGENT_PROMPT_COPY="$T/review-prompt.txt" "$@" \
    bash "$REVIEW_PR" >/dev/null
  cat "$T/review-prompt.txt"
}

plan_scope_markdown "$BODY" > "$T/review-scope.md"
prompt="$(review_prompt PLAN_SCOPE_FILE="$T/review-scope.md")"
assert_contains "the re-review prompt has a plan section" '## Required plan work' "$prompt"
assert_contains "the re-review prompt lists the tasks" '- Task 3: Review leftovers' "$prompt"
# shellcheck disable=SC2016  # Markdown: the backticks are a code span
assert_contains "the re-review prompt keeps a criterion verbatim" \
  'R&D paths such as `a\nb` and {{DIFF}} literally' "$prompt"
assert_eq "the plan section stands before the diff" "1" \
  "$(awk '/^## Required plan work$/ { seen = 1 } /^\+new$/ { print (seen ? 1 : 0); exit }' <<< "$prompt")"
assert_eq "the diff is spliced exactly once" "1" \
  "$(grep -cxF -- '+new' <<< "$prompt")"

prompt="$(review_prompt)"
assert_not_contains "without a plan file there is no plan section" '## Required plan work' "$prompt"
assert_not_contains "and no placeholder is left" '{{PLAN_SCOPE}}' "$prompt"

: > "$T/review-scope-empty.md"
prompt="$(review_prompt PLAN_SCOPE_FILE="$T/review-scope-empty.md")"
assert_not_contains "an empty plan file adds no section" '## Required plan work' "$prompt"
assert_not_contains "an empty plan file leaves no placeholder" '{{PLAN_SCOPE}}' "$prompt"

# ---------------------------------------------------------------------------
section "self-fix-loop.sh — the #1059 case, end to end"

SELF_FIX_LOOP="$ROOT/scripts/self-fix-loop.sh"

make_pr_repo
before="$(remote_head)"
: > "$T/gh.log"; : > "$T/gh-body.log"; : > "$T/review-calls.log"

cat > "$T/loop-fix-real" <<EOF
#!/usr/bin/env bash
set -euo pipefail
exec env WORK_DIR='$WORK' SKIP_CLONE=1 ISSUE_BODY_FILE='$BODY' PR_BASE_REF=main \\
  FIX_AGENT_CMD='$T/agent-revert-task3' \\
  bash '$SELF_FIX_PR' "\$@"
EOF
cat > "$T/loop-review-approve" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'called iteration=%s\\n' "\${ITERATION:-}" >> '$T/review-calls.log'
printf 'verdict=approve\\nsummary-file=\\n' >> "\$GITHUB_OUTPUT"
EOF
chmod +x "$T/loop-fix-real" "$T/loop-review-approve"

printf '%s' '{"verdict":"request_changes","summary":"x","concerns":[]}' > "$T/loop-concerns.json"
loop_rc=0
loop_out="$(env PATH="$MOCKS:$PATH" GH_MOCK_LOG="$T/gh.log" GH_MOCK_BODY_LOG="$T/gh-body.log" \
  GITHUB_OUTPUT="$T/loop-output.txt" \
  PR_NUMBER=99 REPO=o/r HEAD_SHA=oldhead HEAD_REF=fix-branch \
  INITIAL_VERDICT=request_changes MAX_ITERATIONS=2 CONCERNS_FILE="$T/loop-concerns.json" \
  FIX_CMD="$T/loop-fix-real" REVIEW_SCRIPT="$T/loop-review-approve" \
  bash "$SELF_FIX_LOOP" 2>&1)" || loop_rc=$?

assert_eq "the loop still exits 0" "0" "$loop_rc"
assert_contains "the held fix keeps the request_changes verdict" 'verdict=request_changes' "$loop_out"
assert_contains "no iteration completed" 'iterations-used=0' "$loop_out"
assert_contains "the head stays the reviewed one" 'head-sha=oldhead' "$loop_out"
assert_eq "the branch on the remote did not move" "$before" "$(remote_head)"
assert_eq "the shrunken diff is never re-reviewed" "" "$(cat "$T/review-calls.log")"
assert_contains "the PR comment names the task" 'Task 3' "$(cat "$T/gh-body.log")"

# ---------------------------------------------------------------------------
section "self-fix-loop.sh — the plan list reaches the re-review"

: > "$T/scope-seen.log"
SHA40=1111111111111111111111111111111111111111
cat > "$T/loop-fix-scope" <<EOF
#!/usr/bin/env bash
set -euo pipefail
# Only the first iteration reports a plan; the second must not inherit it.
if [[ "\${ITERATION:-}" == "1" ]]; then
  printf 'scope-1\\n' > "\$SELF_FIX_SCOPE_FILE"
fi
printf '%s\\n' '$SHA40' > "\$SELF_FIX_SHA_FILE"
EOF
cat > "$T/loop-review-log-scope" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'iteration=%s scope=[%s]\\n' "\$ITERATION" \\
  "\$(cat "\${PLAN_SCOPE_FILE:-/dev/null}" 2>/dev/null || true)" >> '$T/scope-seen.log'
verdict=approve
[[ "\$ITERATION" == "1" ]] && verdict=request_changes
printf 'verdict=%s\\nsummary-file=\\n' "\$verdict" >> "\$GITHUB_OUTPUT"
EOF
chmod +x "$T/loop-fix-scope" "$T/loop-review-log-scope"

loop_out="$(env GITHUB_OUTPUT="$T/loop-output.txt" \
  PR_NUMBER=99 REPO=o/r HEAD_SHA=oldhead HEAD_REF=fix-branch \
  INITIAL_VERDICT=request_changes MAX_ITERATIONS=2 CONCERNS_FILE="$T/loop-concerns.json" \
  NEW_HEAD_SHA="$SHA40" \
  FIX_CMD="$T/loop-fix-scope" REVIEW_SCRIPT="$T/loop-review-log-scope" \
  bash "$SELF_FIX_LOOP" 2>&1)"
assert_contains "two iterations ran" 'iterations-used=2' "$loop_out"
assert_eq "each re-review sees its own iteration's plan" \
  "$(printf 'iteration=1 scope=[scope-1]\niteration=2 scope=[]')" \
  "$(cat "$T/scope-seen.log")"

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
