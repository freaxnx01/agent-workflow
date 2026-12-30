#!/usr/bin/env bash
#
# run-azdo-review-tests.sh — Layer-1 tests for review-pr.sh and self-fix-loop.sh
# on Azure DevOps (FORGE=azdo). The PR diff, head SHA and comments go through
# the forge verbs; `az` is mocked via tests/mocks/az, and no `gh` is ever
# called (the gh mock exits non-zero without GH_MOCK_LOG).
#
# Usage: tests/run-azdo-review-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MOCKS="$ROOT/tests/mocks"
FIXTURES="$ROOT/tests/fixtures"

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
  if [[ "$actual" == "$expected" ]]; then pass "$name"; else fail "$name" "expected: $expected | actual: $actual"; fi
}
assert_contains() {
  local name="$1" needle="$2" haystack="$3"
  if [[ "$haystack" == *"$needle"* ]]; then pass "$name"; else fail "$name" "missing: $needle"; fi
}
assert_not_contains() {
  local name="$1" needle="$2" haystack="$3"
  if [[ "$haystack" != *"$needle"* ]]; then pass "$name"; else fail "$name" "unexpected: $needle"; fi
}

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

R="$T/repo"
mkdir "$R"
git -C "$R" init -q -b main
git -C "$R" config user.name t
git -C "$R" config user.email t@example.invalid
git -C "$R" remote add origin 'https://dev.azure.com/contoso/MyProject/_git/my-repo'
git -C "$R" commit -q --allow-empty -m base
git -C "$R" update-ref refs/remotes/origin/main HEAD
git -C "$R" checkout -q -b agent/x
mkdir "$R/src"
printf 'hello\n' > "$R/src/a.txt"
git -C "$R" add src/a.txt
git -C "$R" commit -q -m 'add a'

# az_map <file> <fixture-for-POST> <fixture-for-GET> — first match wins.
az_map() {
  printf -- '--http-method POST\t%s\n' "$2" > "$1"
  printf 'pullRequestThreads\t%s\n' "$3" >> "$1"
}

# review_azdo [VAR=value ...] — runs review-pr.sh in the fake ADO repo; sets
# RC, GO (the GITHUB_OUTPUT file content) and AZLOG (the az argv log).
RC=0; GO=''; AZLOG=''
review_azdo() {
  RC=0
  rm -rf "$T/go" "$T/az.log" "$T/rt"
  mkdir "$T/rt"
  ( cd "$R" && env \
      PATH="$MOCKS:$PATH" FORGE=azdo DEFAULT_BRANCH=main \
      PR_NUMBER=42 REPO=MyProject/my-repo HEAD_SHA=abc123 AGENT=claude \
      AGENT_CMD="$MOCKS/agent-review" AGENT_FIXTURE="$FIXTURES/review-approve.json" \
      AGENT_PROMPT_COPY="$T/prompt" \
      AZ_MOCK_MAP="$T/map" AZ_MOCK_LOG="$T/az.log" AZ_MOCK_STDIN_LOG="$T/stdin.log" \
      GITHUB_OUTPUT="$T/go" RUNNER_TEMP="$T/rt" \
      "$@" \
      bash "$ROOT/scripts/review-pr.sh" ) >"$T/out" 2>"$T/err" || RC=$?
  GO="$(cat "$T/go" 2>/dev/null || true)"
  AZLOG="$(cat "$T/az.log" 2>/dev/null || true)"
}

post_count() { printf '%s\n' "$AZLOG" | grep -c -e '--http-method POST' || true; }

section "review-pr.sh on azdo"

rm -f "$T/stdin.log"
az_map "$T/map" "$FIXTURES/azdo-pr-thread-created.json" "$FIXTURES/azdo-pr-threads-empty.json"
review_azdo
assert_eq "azdo_review_posts_one_thread: exit 0" "0" "$RC"
assert_contains "azdo_review_posts_one_thread: posted=true" "posted=true" "$GO"
assert_contains "azdo_review_posts_one_thread: verdict=approve" "verdict=approve" "$GO"
assert_eq "azdo_review_posts_one_thread: one POST" "1" "$(post_count)"
assert_eq "azdo_review_posts_one_thread: marker leads the thread content" "yes" \
  "$(jq -r 'if (.comments[0].content | startswith("<!-- review-pr:abc123 -->")) then "yes" else "no" end' "$T/stdin.log")"
assert_contains "azdo_review_posts_one_thread: prompt holds the forge_pr_diff diff" "src/a.txt" "$(cat "$T/prompt")"

# Round-trip: the POST body, read back as the GET response, marks the head.
jq -s '{value: ., count: length}' "$T/stdin.log" > "$T/threads-posted.json"
cp "$T/stdin.log" "$T/stdin-first.log"

rm -f "$T/stdin.log"
az_map "$T/map" "$FIXTURES/azdo-pr-thread-created.json" "$T/threads-posted.json"
review_azdo
assert_contains "azdo_review_same_sha_posts_nothing: posted=false" "posted=false" "$GO"
assert_eq "azdo_review_same_sha_posts_nothing: no POST" "0" "$(post_count)"

rm -f "$T/stdin.log"
review_azdo HEAD_SHA=def456
assert_contains "azdo_review_new_sha_posts_again: posted=true" "posted=true" "$GO"
assert_eq "azdo_review_new_sha_posts_again: one POST" "1" "$(post_count)"

rm -f "$T/stdin.log"
az_map "$T/map" "$FIXTURES/azdo-pr-thread-created.json" "$FIXTURES/azdo-pr-threads-empty.json"
review_azdo -u DEFAULT_BRANCH
if (( RC != 0 )); then pass "azdo_review_diff_failure_is_loud: non-zero exit"; else fail "azdo_review_diff_failure_is_loud: non-zero exit" "exit 0"; fi
assert_eq "azdo_review_diff_failure_is_loud: no POST" "0" "$(post_count)"

section "self-fix-loop.sh on azdo"

printf '{"verdict":"request_changes","summary":"x","concerns":[]}' > "$T/concerns.json"
rm -f "$T/go" "$T/fix.log"
( cd "$R" && env \
    FORGE=azdo PR_NUMBER=42 REPO=MyProject/my-repo HEAD_SHA=initsha HEAD_REF=agent/x \
    INITIAL_VERDICT=request_changes CONCERNS_FILE="$T/concerns.json" MAX_ITERATIONS=2 \
    FIX_CMD="$MOCKS/self-fix-loop-fix-stub" FIX_LOG="$T/fix.log" \
    FIX_PUSHED_SHA="$(git -C "$R" rev-parse HEAD)" \
    REVIEW_SCRIPT="$MOCKS/self-fix-loop-review-stub" REVIEW_VERDICTS=request_changes,approve \
    GITHUB_OUTPUT="$T/go" \
    FIX_DEADLINE_LOG="$T/deadline.log" REVIEW_BUDGET_LOG="$T/budget.log" AGENT_TIMEOUT_SECONDS=1200 \
    bash "$ROOT/scripts/self-fix-loop.sh" ) >/dev/null 2>&1 || true
LOOP_GO="$(cat "$T/go" 2>/dev/null || true)"
assert_contains "azdo_loop_head_sha_from_git: head-sha is the checkout HEAD" \
  "head-sha=$(git -C "$R" rev-parse HEAD)" "$LOOP_GO"
assert_contains "azdo_loop_head_sha_from_git: verdict=approve" "verdict=approve" "$LOOP_GO"
assert_contains "azdo_loop_head_sha_from_git: iterations-used=2" "iterations-used=2" "$LOOP_GO"
assert_contains "azdo loop: the fix gets no deadline (#1109)" "$(printf 'iteration=1 deadline=\niteration=2')" "$(cat "$T/deadline.log")"
assert_contains "azdo loop: the review budget is untouched (#1109)" "iteration=1 budget=1200" "$(cat "$T/budget.log")"

section "azdo self-fix command"

PAT='tok-SECRET-5e1c'
PAT_B64="$(printf ':%s' "$PAT" | base64 -w0)"

# fresh_world — bare repo B (main) plus clone W on agent/x with one pushed commit.
B=''; W=''
fresh_world() {
  rm -rf "$T/world"; mkdir "$T/world"
  B="$T/world/B.git"; W="$T/world/W"
  git init -q --bare -b main "$B"
  git clone -q "$B" "$W" 2>/dev/null
  git -C "$W" config user.name t
  git -C "$W" config user.email t@example.invalid
  git -C "$W" checkout -q -b main
  printf 'base\n' > "$W/file.txt"
  git -C "$W" add file.txt
  git -C "$W" commit -q -m base
  git -C "$W" push -q origin main
  git -C "$W" checkout -q -b agent/x
  printf 'work\n' >> "$W/file.txt"
  git -C "$W" commit -q -am work
  git -C "$W" push -q origin agent/x
}

# selffix_azdo <fix-agent-mock> [VAR=value ...] — sets RC, SF_LOG (git argv log),
# SF_OUT (stdout+stderr) and SF_STOP (stop-file content).
RC=0; SF_LOG=''; SF_OUT=''; SF_STOP=''
selffix_azdo() {
  local agent="$1"; shift
  RC=0
  rm -f "$T/git.log" "$T/stop"
  ( cd "$W" && env \
      PATH="$MOCKS/git-origin:$MOCKS:$PATH" GIT_MOCK_REAL="$(command -v git)" \
      GIT_MOCK_ORIGIN_URL='https://dev.azure.com/contoso/MyProject/_git/my-repo' \
      GIT_MOCK_LOG="$T/git.log" AZURE_DEVOPS_EXT_PAT="$PAT" \
      HEAD_REF=agent/x ITERATION=1 REPO=MyProject/my-repo DEFAULT_BRANCH=main \
      SELF_FIX_STOP_FILE="$T/stop" FIX_AGENT_CMD="$MOCKS/$agent" \
      "$@" \
      bash "$ROOT/scripts/azdo-self-fix.sh" 42 "$T/concerns.json" ) >"$T/sf.out" 2>&1 || RC=$?
  SF_LOG="$(cat "$T/git.log" 2>/dev/null || true)"
  SF_OUT="$(cat "$T/sf.out")"
  SF_STOP="$(cat "$T/stop" 2>/dev/null || true)"
}

fresh_world
rm -f "$T/sha"; : > "$T/sha"
selffix_azdo self-fix-agent SELF_FIX_SHA_FILE="$T/sha"
assert_eq "self_fix_pushes_with_extraheader: exit 0" "0" "$RC"
# #738: the loop re-reviews the SHA this push produced, so it has to be reported.
assert_eq "self_fix_reports_pushed_sha: sha file holds the pushed commit" \
  "$(git -C "$B" rev-parse agent/x)" "$(cat "$T/sha")"
assert_eq "self_fix_pushes_with_extraheader: remote has the fix commit" \
  "$(git -C "$W" rev-parse HEAD)" "$(git -C "$B" rev-parse agent/x)"
assert_eq "self_fix_pushes_with_extraheader: author is ai-implement" \
  "ai-implement <ai-implement@noreply.invalid>" "$(git -C "$W" log -1 --format='%an <%ae>')"
# Since #591 the header reaches git through GIT_CONFIG_* instead of `git -c`, so
# the token is in the push's environment and not in its argv; the shim logs the
# key, never the value.
assert_contains "self_fix_pushes_with_extraheader: push was authenticated" \
  "env:GIT_CONFIG_KEY_0=http.extraheader" "$(printf '%s\n' "$SF_LOG" | grep -E '(^| )push ' || true)"
assert_not_contains "self_fix_pushes_with_extraheader: no header in the push argv" \
  "http.extraheader=Authorization" "$(printf '%s\n' "$SF_LOG" | grep -E '(^| )push ' || true)"
assert_eq "self_fix_pushes_with_extraheader: stop file empty" "" "$SF_STOP"

assert_not_contains "self_fix_secret_never_persisted: git log" "$PAT" "$SF_LOG"
assert_not_contains "self_fix_secret_never_persisted: git log (base64)" "$PAT_B64" "$SF_LOG"
assert_not_contains "self_fix_secret_never_persisted: output" "$PAT" "$SF_OUT"
assert_not_contains "self_fix_secret_never_persisted: output (base64)" "$PAT_B64" "$SF_OUT"
SF_CFG="$(git -C "$W" config --list; git -C "$W" remote -v)"
assert_not_contains "self_fix_secret_never_persisted: config and remotes" "$PAT" "$SF_CFG"
assert_not_contains "self_fix_secret_never_persisted: config and remotes (base64)" "$PAT_B64" "$SF_CFG"
assert_eq "self_fix_secret_never_persisted: no extraheader in config" "" \
  "$(git -C "$W" config --get-all http.extraheader || true)"

fresh_world
selffix_azdo self-fix-agent GIT_AUTHOR_NAME=someone GIT_AUTHOR_EMAIL=someone@example.invalid \
  GIT_COMMITTER_NAME=someone GIT_COMMITTER_EMAIL=someone@example.invalid
assert_eq "self_fix_identity_survives_env_override: author and committer" \
  "ai-implement <ai-implement@noreply.invalid> / ai-implement <ai-implement@noreply.invalid>" \
  "$(git -C "$W" log -1 --format='%an <%ae> / %cn <%ce>')"

fresh_world
BEFORE="$(git -C "$B" rev-parse agent/x)"
rm -f "$T/sha"; : > "$T/sha"
selffix_azdo self-fix-agent-pipeline SELF_FIX_SHA_FILE="$T/sha"
assert_eq "self_fix_guard_blocks_pipeline_file: exit 3" "3" "$RC"
assert_eq "self_fix_guard_blocks_pipeline_file: no SHA reported (nothing pushed, #738)" \
  "0" "$(wc -c < "$T/sha" | tr -d ' ')"
assert_eq "self_fix_guard_blocks_pipeline_file: remote unchanged" "$BEFORE" "$(git -C "$B" rev-parse agent/x)"
assert_not_contains "self_fix_guard_blocks_pipeline_file: no push" " push " "$SF_LOG"
assert_contains "self_fix_guard_blocks_pipeline_file: stop file names the path" \
  "the fix changed pipeline files: azure-pipelines.yml" "$SF_STOP"
assert_contains "self_fix_guard_blocks_pipeline_file: stderr carries the line" \
  "self-fix stopped: the fix changed pipeline files: azure-pipelines.yml" "$SF_OUT"

fresh_world
git -C "$W" update-ref -d refs/remotes/origin/main
BEFORE="$(git -C "$B" rev-parse agent/x)"
selffix_azdo self-fix-agent
assert_eq "self_fix_guard_fails_closed: exit 3" "3" "$RC"
assert_eq "self_fix_guard_fails_closed: remote unchanged" "$BEFORE" "$(git -C "$B" rev-parse agent/x)"
assert_not_contains "self_fix_guard_fails_closed: no push" " push " "$SF_LOG"
assert_eq "self_fix_guard_fails_closed: stop file says it could not check" \
  "self-fix stopped: could not check the fix for pipeline files" "$SF_STOP"
assert_not_contains "self_fix_guard_fails_closed: not blamed on the fix" "the fix changed pipeline files" "$SF_OUT"

fresh_world
selffix_azdo self-fix-agent-fail
assert_eq "self_fix_agent_failure: exit 1" "1" "$RC"
assert_not_contains "self_fix_agent_failure: no push" " push " "$SF_LOG"
assert_eq "self_fix_agent_failure: stop file explains" \
  "self-fix stopped: the fix failed, timed out or made no change" "$SF_STOP"

fresh_world
BEFORE="$(git -C "$B" rev-parse agent/x)"
selffix_azdo self-fix-agent-switch
assert_eq "self_fix_off_branch: exit 4" "4" "$RC"
assert_eq "self_fix_off_branch: remote unchanged" "$BEFORE" "$(git -C "$B" rev-parse agent/x)"
assert_not_contains "self_fix_off_branch: no push" " push " "$SF_LOG"
assert_eq "self_fix_off_branch: stop file" \
  "self-fix stopped: the fix left the checkout off agent/x" "$SF_STOP"

fresh_world
selffix_azdo self-fix-agent-env ENV_RECORD="$T/env-record" SYSTEM_ACCESSTOKEN=sys-tok
assert_eq "self_fix_agent_has_no_credentials: exit 0" "0" "$RC"
assert_eq "self_fix_agent_has_no_credentials: agent saw neither token" "unset/unset" "$(cat "$T/env-record")"
assert_eq "self_fix_agent_has_no_credentials: push still succeeds" \
  "$(git -C "$W" rev-parse HEAD)" "$(git -C "$B" rev-parse agent/x)"

fresh_world
RC=0
( cd "$W" && env REPO=MyProject/my-repo HEAD_REF=agent/x ITERATION=1 SKIP_CLONE=1 SKIP_PUSH=1 \
    WORK_DIR="$W" FIX_AGENT_CMD="$MOCKS/self-fix-agent" \
    bash "$ROOT/scripts/self-fix-pr.sh" 42 "$T/concerns.json" ) >/dev/null 2>&1 || RC=$?
assert_eq "self_fix_pr_default_identity_unchanged: exit 0" "0" "$RC"
assert_eq "self_fix_pr_default_identity_unchanged: author" \
  "github-actions[bot] <github-actions[bot]@users.noreply.github.com>" \
  "$(git -C "$W" log -1 --format='%an <%ae>')"

section "azdo self-fix behind the agent user boundary (#591)"

# selffix_pipeline <agent-mock> [VAR=value ...] — selffix_azdo in pipeline mode.
# FIX_AGENT_CMD is cleared so the real wrapper resolves and honours
# AGENT_WORKSPACE; the mock the fix agent actually is arrives as
# AWF_AGENT_CLAUDE, exec'd by the boundary inside the agent's own workspace.
# Each call gets its own workspace root. Sets SFP_WS and SFP_SUDO.
SFP_N=0
SFP_WS=''; SFP_SUDO=''; SFP_BOUNDARY_DIR=''
selffix_pipeline() {
  local agent="$1"; shift
  SFP_N=$((SFP_N + 1))
  SFP_WS="$T/sfp-$SFP_N/ws"; SFP_SUDO="$T/sfp-$SFP_N/sudo.log"
  mkdir -p "$SFP_WS"; : > "$SFP_SUDO"
  selffix_azdo "$agent" FIX_AGENT_CMD= AGENT=claude \
    TF_BUILD=True SYSTEM_ACCESSTOKEN="$PAT" \
    AWF_BOUNDARY_DIR="${SFP_BOUNDARY_DIR:-$MOCKS/awf-boundary}" \
    AWF_WS_ROOT="$SFP_WS" AWF_RUN_ID="sf$SFP_N" AWF_AGENT_CLAUDE="$MOCKS/$agent" \
    SUDO_LOG="$SFP_SUDO" SUDO_MOCK_KEEP='GIT_MOCK_REAL,GIT_MOCK_ORIGIN_URL,GIT_MOCK_LOG' "$@"
}

fresh_world
selffix_pipeline self-fix-agent
assert_eq "selfFix_Pipeline_CommitsAsAgentAndPushes: exit 0" "0" "$RC"
assert_contains "selfFix_Pipeline_CommitsAsAgentAndPushes: the fix ran through the boundary" \
  "awf-agent-run $SFP_WS/sf1-sf1 --" "$(cat "$SFP_SUDO")"
assert_eq "selfFix_Pipeline_CommitsAsAgentAndPushes: remote has the fix commit" \
  "$(git -C "$W" rev-parse HEAD)" "$(git -C "$B" rev-parse agent/x)"
assert_contains "selfFix_Pipeline_CommitsAsAgentAndPushes: the fix is in the pushed tree" \
  "fixed" "$(git -C "$W" show HEAD:file.txt)"
assert_eq "selfFix_Pipeline_CommitsAsAgentAndPushes: author is ai-implement" \
  "ai-implement <ai-implement@noreply.invalid>" "$(git -C "$W" log -1 --format='%an <%ae>')"
assert_eq "selfFix_Pipeline_CommitsAsAgentAndPushes: still on the PR branch" "agent/x" \
  "$(git -C "$W" symbolic-ref --quiet --short HEAD)"
assert_eq "selfFix_Pipeline_CommitsAsAgentAndPushes: stop file empty" "" "$SF_STOP"
assert_not_contains "selfFix_Pipeline_CommitsAsAgentAndPushes: no credential in the output" \
  "$PAT" "$SF_OUT"

fresh_world
BEFORE="$(git -C "$B" rev-parse agent/x)"
selffix_pipeline self-fix-agent-noop
assert_eq "selfFix_Pipeline_NoChange_StopsWithTodayWording: exit 1" "1" "$RC"
assert_eq "selfFix_Pipeline_NoChange_StopsWithTodayWording: stop file" \
  "self-fix stopped: the fix failed, timed out or made no change" "$SF_STOP"
assert_eq "selfFix_Pipeline_NoChange_StopsWithTodayWording: remote unchanged" \
  "$BEFORE" "$(git -C "$B" rev-parse agent/x)"
# An early stop still reaps: the review report posts with the token right after.
assert_contains "selfFix_Pipeline_NoChange_StillReaps: reap ran" \
  "awf-agent-reap" "$(grep -v -- '--protocol' "$SFP_SUDO")"

# A fix agent that leaves a process behind must not have its commit pushed.
SFP_SURVIVOR="$T/sfp-survivor"
mkdir -p "$SFP_SURVIVOR"
printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$MOCKS/awf-boundary/awf-agent-run" > "$SFP_SURVIVOR/awf-agent-run"
printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$ROOT/docker/azp-agent/boundary/awf-agent-git" > "$SFP_SURVIVOR/awf-agent-git"
# shellcheck disable=SC2016  # the $1 belongs to the generated reap, not to this shell
printf '#!/usr/bin/env bash\n[[ "${1:-}" != --protocol ]] || { printf "2\\n"; exit 0; }\nprintf "2\\n"\nexit 1\n' > "$SFP_SURVIVOR/awf-agent-reap"
chmod +x "$SFP_SURVIVOR"/*

fresh_world
BEFORE="$(git -C "$B" rev-parse agent/x)"
SFP_BOUNDARY_DIR="$SFP_SURVIVOR"
selffix_pipeline self-fix-agent
SFP_BOUNDARY_DIR=''
assert_eq "selfFix_Pipeline_ReapFails_Stops: exit 1" "1" "$RC"
assert_eq "selfFix_Pipeline_ReapFails_Stops: stop file" \
  "self-fix stopped: an agent process survived the fix" "$SF_STOP"
assert_eq "selfFix_Pipeline_ReapFails_Stops: remote unchanged" \
  "$BEFORE" "$(git -C "$B" rev-parse agent/x)"
assert_eq "selfFix_Pipeline_ReapFails_Stops: nothing merged into the PR branch" \
  "$BEFORE" "$(git -C "$W" rev-parse agent/x)"

fresh_world
BEFORE="$(git -C "$B" rev-parse agent/x)"
selffix_pipeline self-fix-agent SUDO_MOCK_DENY=1
assert_eq "selfFix_Pipeline_BoundaryMissing_Stops: exit 1" "1" "$RC"
assert_eq "selfFix_Pipeline_BoundaryMissing_Stops: stop file" \
  "self-fix stopped: the agent user boundary is not available" "$SF_STOP"
assert_eq "selfFix_Pipeline_BoundaryMissing_Stops: remote unchanged" \
  "$BEFORE" "$(git -C "$B" rev-parse agent/x)"
assert_eq "selfFix_Pipeline_BoundaryMissing_Stops: the checkout was never touched" "" \
  "$(git -C "$W" status --porcelain)"

fresh_world
BEFORE="$(git -C "$B" rev-parse agent/x)"
selffix_pipeline self-fix-agent-pipeline
assert_eq "selfFix_Pipeline_PipelineFile_Refused: exit 3" "3" "$RC"
assert_contains "selfFix_Pipeline_PipelineFile_Refused: stop file names the path" \
  "the fix changed pipeline files: azure-pipelines.yml" "$SF_STOP"
assert_eq "selfFix_Pipeline_PipelineFile_Refused: remote unchanged" \
  "$BEFORE" "$(git -C "$B" rev-parse agent/x)"

# Local mode is untouched: no boundary, no sudo, today's behaviour.
fresh_world
: > "$T/local-sudo.log"
selffix_azdo self-fix-agent SUDO_LOG="$T/local-sudo.log"
assert_eq "selfFix_Local_Unchanged: exit 0" "0" "$RC"
assert_eq "selfFix_Local_Unchanged: no sudo call" "" "$(cat "$T/local-sudo.log")"
assert_eq "selfFix_Local_Unchanged: remote has the fix commit" \
  "$(git -C "$W" rev-parse HEAD)" "$(git -C "$B" rev-parse agent/x)"

# SKIP_COMMIT hands both the no-change verdict and the commit to the caller,
# which is what lets the commit be made inside the boundary.
fresh_world
BEFORE="$(git -C "$W" rev-parse HEAD)"
RC=0
( cd "$W" && env REPO=MyProject/my-repo HEAD_REF=agent/x ITERATION=1 SKIP_CLONE=1 SKIP_PUSH=1 \
    SKIP_COMMIT=1 WORK_DIR="$W" FIX_AGENT_CMD="$MOCKS/self-fix-agent" \
    bash "$ROOT/scripts/self-fix-pr.sh" 42 "$T/concerns.json" ) >/dev/null 2>&1 || RC=$?
assert_eq "selfFixPr_SkipCommit_DoesNotCommit: exit 0" "0" "$RC"
assert_eq "selfFixPr_SkipCommit_DoesNotCommit: nothing committed" "$BEFORE" "$(git -C "$W" rev-parse HEAD)"
assert_contains "selfFixPr_SkipCommit_DoesNotCommit: the edit is left in the tree" \
  "file.txt" "$(git -C "$W" status --porcelain)"

fresh_world
RC=0
( cd "$W" && env REPO=MyProject/my-repo HEAD_REF=agent/x ITERATION=1 SKIP_CLONE=1 SKIP_PUSH=1 \
    SKIP_COMMIT=1 WORK_DIR="$W" FIX_AGENT_CMD="$MOCKS/self-fix-agent-noop" \
    bash "$ROOT/scripts/self-fix-pr.sh" 42 "$T/concerns.json" ) >/dev/null 2>&1 || RC=$?
assert_eq "selfFixPr_SkipCommit_NoChangeIsNotAnError: exit 0" "0" "$RC"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf 'failed: %s\n' "${FAIL_NAMES[*]}"; exit 1; fi
