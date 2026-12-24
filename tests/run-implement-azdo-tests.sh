#!/usr/bin/env bash
#
# run-implement-azdo-tests.sh — Layer-1 tests for how scripts/implement-azdo.sh
# obtains its Azure DevOps token (explicit PAT vs. the CI-host adapter).
# `az` is mocked via tests/mocks/az; DRY_RUN=1 stops the driver before the agent.
#
# Usage: tests/run-implement-azdo-tests.sh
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

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

REPO_AZ="$TMP/repo"
mkdir "$REPO_AZ"
git -C "$REPO_AZ" init -q -b main
git -C "$REPO_AZ" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
git -C "$REPO_AZ" remote add origin 'https://dev.azure.com/contoso/MyProject/_git/my-repo'

AZ_MAP="$TMP/map"
printf 'work-item show\t%s/forge-workitem-azdo.json\n' "$FIXTURES" > "$AZ_MAP"
printf 'resource comments\t%s/forge-comments-azdo.json\n' "$FIXTURES" >> "$AZ_MAP"

# run_driver [VAR=value ...] — runs the driver dry against the fake ADO repo
# under a scrubbed environment; sets RC, OUT (stdout) and ERR (stderr).
RC=0; OUT=''; ERR=''
run_driver() {
  RC=0
  local map="$AZ_MAP"
  if [[ -n "${AZ_COMMENTS:-}" ]]; then   # AZ_COMMENTS=<fixture> feeds other comments
    map="$TMP/map-comments"
    { printf 'work-item show\t%s/forge-workitem-azdo.json\n' "$FIXTURES"
      printf 'resource comments\t%s/%s\n' "$FIXTURES" "$AZ_COMMENTS"; } > "$map"
  fi
  # shellcheck disable=SC2016  # $1/$2 are for the inner bash, not this one
  env -i HOME="$TMP" PATH="$MOCKS:$PATH" \
    ISSUE_NUMBER=7 DRY_RUN=1 AZ_MOCK_FIXTURE="$FIXTURES/forge-workitem-azdo.json" AZ_MOCK_MAP="$map" \
    "$@" bash -c 'cd "$1" && bash "$2"' _ "$REPO_AZ" "$ROOT/scripts/implement-azdo.sh" \
    >"$TMP/out" 2>"$TMP/err" || RC=$?
  OUT="$(cat "$TMP/out")"; ERR="$(cat "$TMP/err")"
}

# run_agent_driver [VAR=value ...] — runs the driver for real (no DRY_RUN) with the
# mock claude. GIT_ALLOW_PROTOCOL=file makes ls-remote/push to the fake https
# origin fail at once, so nothing touches the network. Resets the repo first;
# DROP_ORIGIN_MAIN=1 (set in the caller's env) deletes origin/main after the
# reset. Sets RC, OUT and ERR.
run_agent_driver() {
  RC=0
  git -C "$REPO_AZ" checkout -q main
  git -C "$REPO_AZ" branch -q -D agent/test 2>/dev/null || true
  git -C "$REPO_AZ" update-ref refs/remotes/origin/main main
  [[ -z "${DROP_ORIGIN_MAIN:-}" ]] || git -C "$REPO_AZ" update-ref -d refs/remotes/origin/main
  : > "$TMP/az.log"
  # shellcheck disable=SC2016  # $1/$2 are for the inner bash, not this one
  env -i HOME="$TMP" PATH="$MOCKS:$PATH" \
    ISSUE_NUMBER=7 AZ_MOCK_FIXTURE="$FIXTURES/forge-workitem-azdo.json" AZ_MOCK_MAP="$AZ_MAP" \
    AZURE_DEVOPS_EXT_PAT=pat CLAUDE_MOCK_RESULT="$FIXTURES/result-success-cheap.json" \
    AZ_MOCK_LOG="$TMP/az.log" GIT_ALLOW_PROTOCOL=file \
    GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid \
    GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid \
    "$@" bash -c 'cd "$1" && bash "$2"' _ "$REPO_AZ" "$ROOT/scripts/implement-azdo.sh" \
    >"$TMP/out" 2>"$TMP/err" || RC=$?
  OUT="$(cat "$TMP/out")"; ERR="$(cat "$TMP/err")"
}

# run_loop <steps-csv> [VAR=value ...] — runs the driver for real against a fresh
# bare origin (clone in $WORK, so origin/HEAD exists) with the scripted claude
# mock (tests/mocks/claude, step mode) and the origin shim, which makes detect_forge
# see an Azure DevOps remote while pushes go to the bare repo. Sets RC, OUT, ERR,
# AZLOG (az argv log), CLAUDELOG (agent call log), WORK and BARE.
LOOP_N=0
RC=0; OUT=''; ERR=''; AZLOG=''; CLAUDELOG=''; WORK=''; BARE=''; LOOPDIR=''
run_loop() {
  local steps="$1" dir seed
  shift
  LOOP_N=$((LOOP_N + 1))
  dir="$TMP/loop-$LOOP_N"; BARE="$dir/bare.git"; WORK="$dir/work"; seed="$dir/seed"
  mkdir -p "$dir"
  git init -q --bare -b main "$BARE"
  git init -q -b main "$seed"
  git -C "$seed" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
  git -C "$seed" push -q "$BARE" main
  # LOOP_SEED_FILES='<path>…' commits those paths on main before the run. The
  # private-feed cases need it: the pre-restore refuses a seed with nothing to
  # restore (#682), so a case that reaches `dotnet restore` names a solution.
  if [[ -n "${LOOP_SEED_FILES:-}" ]]; then
    local file files
    IFS=' ' read -r -a files <<<"$LOOP_SEED_FILES"
    for file in "${files[@]}"; do
      mkdir -p "$(dirname "$seed/$file")"
      printf '<Solution/>\n' > "$seed/$file"
    done
    git -C "$seed" add -A
    git -C "$seed" -c user.name=t -c user.email=t@example.invalid commit -q -m solutions
    git -C "$seed" push -q "$BARE" main
  fi
  # LOOP_SEED_BRANCH=<name> puts a foreign commit on that branch of the origin
  # before the run, as a human's salvage of an earlier run would.
  if [[ -n "${LOOP_SEED_BRANCH:-}" ]]; then
    git -C "$seed" checkout -q -b "$LOOP_SEED_BRANCH"
    printf 'foreign\n' > "$seed/foreign.txt"
    git -C "$seed" add foreign.txt
    git -C "$seed" -c user.name=t -c user.email=t@example.invalid commit -q -m foreign
    git -C "$seed" push -q "$BARE" "$LOOP_SEED_BRANCH"
  fi
  git clone -q "$BARE" "$WORK" 2>/dev/null
  # Identity lives in the clone's config, not GIT_AUTHOR_* env: the environment
  # would override the `-c user.name` the self-fix commit sets.
  git -C "$WORK" config user.name test
  git -C "$WORK" config user.email t@example.invalid
  # Azure Pipelines checks out a detached HEAD; LOOP_DETACH=1 reproduces that.
  [[ -z "${LOOP_DETACH:-}" ]] || git -C "$WORK" checkout -q --detach
  # LOOP_PERSIST_CREDENTIALS=1 is what `persistCredentials: true` leaves behind.
  [[ -z "${LOOP_PERSIST_CREDENTIALS:-}" ]] ||
    git -C "$WORK" config http.extraheader 'Authorization: Basic c2VjcmV0'
  tr ',' '\n' <<<"$steps" > "$dir/steps"
  : > "$dir/az.log"; : > "$dir/claude.log"; : > "$dir/az.stdin"
  : > "$dir/fix.log"; : > "$dir/review.log"
  {
    printf 'work-item show\t%s/forge-workitem-azdo.json\n' "$FIXTURES"
    printf 'work-item update\t%s/forge-workitem-azdo.json\n' "$FIXTURES"
    printf 'repos pr create\t%s/azdo-pr-create.tsv\n' "$FIXTURES"
    printf -- '--http-method POST\t%s/%s\n' "$FIXTURES" "${AZ_THREAD_POST:-azdo-pr-thread-created.json}"
    printf 'pullRequestThreads\t%s/azdo-pr-threads-empty.json\n' "$FIXTURES"
    printf 'resource comments\t%s/%s\n' "$FIXTURES" "${AZ_COMMENTS:-forge-comments-azdo.json}"
  } > "$dir/map"
  RC=0
  # shellcheck disable=SC2016  # $1/$2 are for the inner bash, not this one
  env -i HOME="$TMP" PATH="$MOCKS/git-origin:$MOCKS:$PATH" \
    GIT_MOCK_REAL="$(command -v git)" \
    GIT_MOCK_ORIGIN_URL=https://dev.azure.com/contoso/MyProject/_git/my-repo \
    AZURE_DEVOPS_EXT_PAT=pat ISSUE_NUMBER=7 DELAY_OVERRIDE_SEC=0 \
    AZ_MOCK_STDIN_LOG="$dir/az.stdin" GIT_MOCK_LOG="$dir/git.log" \
    CLAUDE_MOCK_FIX_LOG="$dir/fix.log" CLAUDE_MOCK_REVIEW_LOG="$dir/review.log" \
    CLAUDE_MOCK_REVIEW_DIR="$dir" \
    AZ_MOCK_FIXTURE="$FIXTURES/forge-workitem-azdo.json" AZ_MOCK_MAP="$dir/map" AZ_MOCK_LOG="$dir/az.log" \
    CLAUDE_MOCK_STEPS="$dir/steps" CLAUDE_MOCK_STATE="$dir/claude.state" CLAUDE_MOCK_LOG="$dir/claude.log" \
    AI_REVIEW=0 "$@" bash -c 'cd "$1" && bash "$2" --test-hooks' _ "$WORK" "$ROOT/scripts/implement-azdo.sh" \
    >"$dir/out" 2>"$dir/err" || RC=$?
  OUT="$(cat "$dir/out")"; ERR="$(cat "$dir/err")"
  AZLOG="$(cat "$dir/az.log")"
  LOOPDIR="$dir"
  # shellcheck disable=SC2034  # CLAUDELOG is read by the retry-loop tests
  CLAUDELOG="$(cat "$dir/claude.log")"
}

count_reports() { grep -c 'ai-implement run (local, Azure DevOps) — attempt' <<<"$1" || true; }
count_pipeline_reports() { grep -c 'ai-implement run (pipeline, Azure DevOps) — attempt' <<<"$1" || true; }

# run_pipeline <steps-csv> [VAR=value ...] — run_loop in pipeline mode, with the
# agent user boundary in place: tests/mocks/sudo stands in for sudo and
# tests/mocks/awf-boundary for the image's entry point dir (the git and reap
# entry points are the real ones). Each run gets its own workspace root, so a
# seed never meets a workspace an earlier run left. Sets PIPE_WS, PIPE_SUDO and
# PIPE_AGENT_ENV on top of run_loop's own variables.
PIPE_N=0
PIPE_WS=''; PIPE_SUDO=''; PIPE_AGENT_ENV=''
PIPE_PAT='tok-SECRET-9f3a'
# What the mock sudo passes through on top of the production allowlist: the test
# mocks' own configuration, which the real rule has no reason to carry.
PIPE_SUDO_KEEP='CLAUDE_MOCK_STEPS,CLAUDE_MOCK_STATE,CLAUDE_MOCK_LOG,CLAUDE_MOCK_FIX_LOG,CLAUDE_MOCK_FIX_TOUCH,CLAUDE_MOCK_FIX_FAIL,CLAUDE_MOCK_REVIEWS,CLAUDE_MOCK_REVIEW_LOG,CLAUDE_MOCK_REVIEW_DIR,CLAUDE_MOCK_DROP_ORIGIN_MAIN,GIT_MOCK_REAL,GIT_MOCK_ORIGIN_URL,GIT_MOCK_LOG'
# The package cache every pipeline run uses (see AWF_TEST_CACHE_ROOT below).
FEED_CACHE="$TMP/root/var/cache/awf-nuget"

run_pipeline() {
  local steps="$1"; shift
  PIPE_N=$((PIPE_N + 1))
  local dir="$TMP/pipe-$PIPE_N"
  PIPE_WS="$dir/ws"; PIPE_SUDO="$dir/sudo.log"; PIPE_AGENT_ENV="$dir/agent-env.log"
  PIPE_CACHE_SEEN="$dir/cache-seen.log"
  mkdir -p "$PIPE_WS"
  : > "$PIPE_SUDO"; : > "$PIPE_AGENT_ENV"; : > "$PIPE_CACHE_SEEN"
  # AWF_TEST_CACHE_ROOT: no pipeline test ever touches the host's real
  # /var/cache/awf-nuget; the driver uses $TMP/root/var/cache/awf-nuget instead.
  # run_loop passes --test-hooks, without which the driver ignores it (#725).
  run_loop "$steps" TF_BUILD=True SYSTEM_ACCESSTOKEN="$PIPE_PAT" \
    AZURE_DEVOPS_EXT_PAT="$PIPE_PAT" \
    AWF_BOUNDARY_DIR="${PIPE_BOUNDARY_DIR:-$MOCKS/awf-boundary}" \
    AWF_WS_ROOT="$PIPE_WS" AWF_RUN_ID="p$PIPE_N" \
    AWF_RUN_ENV_LOG="$PIPE_AGENT_ENV" \
    AWF_TEST_CACHE_ROOT="$TMP/root" \
    AWF_RUN_CACHE_DIR="$FEED_CACHE" AWF_RUN_CACHE_LOG="$PIPE_CACHE_SEEN" \
    SUDO_LOG="$PIPE_SUDO" SUDO_MOCK_KEEP="$PIPE_SUDO_KEEP" "$@"
}

section "token source"

SENTINEL="tok-SECRET-9f3a"

run_driver TF_BUILD=True SYSTEM_ACCESSTOKEN="$SENTINEL"
assert_eq "pipelines_token_used_when_pat_unset: rc" "0" "$RC"
assert_contains "pipelines_token_used_when_pat_unset: dry run reached" "DRY_RUN=1" "$OUT"
assert_not_contains "token_never_printed" "$SENTINEL" "$OUT$ERR"

run_driver AZURE_DEVOPS_EXT_PAT=pat TF_BUILD=True SYSTEM_ACCESSTOKEN="$SENTINEL"
assert_eq "explicit_pat_wins: rc" "0" "$RC"

run_driver AZURE_DEVOPS_EXT_PAT=pat TF_BUILD=True
assert_eq "explicit_pat_wins_without_system_accesstoken: rc" "0" "$RC"

run_driver TF_BUILD=True SYSTEM_ACCESSTOKEN=
assert_eq "pipelines_empty_token_exits_2: rc" "2" "$RC"

run_driver GITHUB_ACTIONS=true GITHUB_TOKEN="$SENTINEL"
assert_eq "actions_github_token_not_used_as_pat: rc" "2" "$RC"
assert_contains "actions_github_token_not_used_as_pat: message" "AZURE_DEVOPS_EXT_PAT must be set" "$ERR"
assert_not_contains "actions_github_token_never_printed" "$SENTINEL" "$OUT$ERR"

run_driver
assert_eq "local_without_pat_exits_2: rc" "2" "$RC"
assert_contains "local_without_pat_exits_2: message" "AZURE_DEVOPS_EXT_PAT must be set" "$ERR"

run_driver AZURE_DEVOPS_EXT_PAT=pat
assert_contains "dry_run_cap_preview_proceeds" "cap   : attempt 1 of 2" "$OUT"
assert_not_contains "dry_run_cap_preview_proceeds: not parked" "would park" "$OUT"
AZ_COMMENTS=azdo-comments-two-reports.json run_driver AZURE_DEVOPS_EXT_PAT=pat
assert_eq "dry_run_cap_preview_parks: rc" "0" "$RC"
assert_contains "dry_run_cap_preview_parks: line" "cap   : would park (attempt" "$OUT"
assert_not_contains "dry_run_cap_preview_parks: nothing written" "parked comment" "$OUT"

section "run context label"

run_driver TF_BUILD=True SYSTEM_ACCESSTOKEN="$SENTINEL"
assert_contains "pipeline_run_labelled_pipeline" "implement (pipeline, Azure DevOps)" "$OUT"

run_driver AZURE_DEVOPS_EXT_PAT=pat
assert_contains "local_run_labelled_local" "implement (local, Azure DevOps)" "$OUT"

section "pipeline-file guard"

run_agent_driver CLAUDE_MOCK_TOUCH=azure-pipelines-pr.yml
assert_eq "pipeline_file_blocks_run: rc" "1" "$RC"
assert_contains "pipeline_file_blocks_run: message" "refusing to push or open a PR" "$ERR"
assert_contains "pipeline_file_blocks_run: names file" "azure-pipelines-pr.yml" "$ERR"
heading_line="$(printf '%s\n' "$ERR" | grep -n 'refusing to push or open a PR' | head -1 | cut -d: -f1)"
path_line="$(printf '%s\n' "$ERR" | grep -n '^ *azure-pipelines-pr.yml$' | head -1 | cut -d: -f1)"
assert_eq "pipeline_file_blocks_run: heading precedes path" "1" \
  "$([[ -n "$heading_line" && -n "$path_line" && "$heading_line" -lt "$path_line" ]] && echo 1 || echo 0)"
assert_not_contains "pipeline_file_blocks_run: no PR" "repos pr create" "$(cat "$TMP/az.log")"
assert_not_contains "pipeline_file_blocks_run: no push attempt" "could not push" "$ERR"

run_agent_driver CLAUDE_MOCK_TOUCH=src/app.cs
assert_not_contains "src_only_proceeds_past_guard: not blocked" "pipeline files" "$ERR"
assert_contains "src_only_proceeds_past_guard: reached push" "could not push" "$ERR"
assert_eq "src_only_proceeds_past_guard: rc" "1" "$RC"

run_agent_driver CLAUDE_MOCK_TOUCH=deploy/build.yml PIPELINE_FILE_GLOBS='deploy/**'
assert_eq "extra_glob_blocks_run: rc" "1" "$RC"
assert_contains "extra_glob_blocks_run: names file" "deploy/build.yml" "$ERR"
assert_not_contains "extra_glob_blocks_run: no PR" "repos pr create" "$(cat "$TMP/az.log")"

DROP_ORIGIN_MAIN=1 run_agent_driver CLAUDE_MOCK_TOUCH=src/app.cs
assert_eq "missing_base_ref_blocks_run: rc" "1" "$RC"
assert_contains "missing_base_ref_blocks_run: message" "cannot diff" "$ERR"
assert_not_contains "missing_base_ref_blocks_run: no push attempt" "could not push" "$ERR"

section "one attempt"

run_loop success
assert_eq "attempt_success: rc" "0" "$RC"
assert_contains "attempt_success: PR created" "repos pr create" "$AZLOG"
assert_contains "attempt_success: work item linked" "--work-items 7" "$AZLOG"
assert_eq "attempt_success: one report" "1" "$(count_reports "$AZLOG")"
assert_contains "attempt_success: report heading" "— attempt 1" "$AZLOG"
assert_contains "attempt_success: outcome" "**Outcome:** success" "$AZLOG"
assert_contains "attempt_success: turns" "**Turns:** 4 / cap" "$AZLOG"
# shellcheck disable=SC2016  # literal dollar sign
assert_contains "attempt_success: cost" '**Cost:** $0.0042' "$AZLOG"
assert_contains "attempt_success: PR in report" "draft PR: !42" "$AZLOG"
assert_contains "attempt_success: branch pushed" "ai/7-ok-1" "$(git -C "$BARE" branch --list 'ai/7-ok-1')"
assert_contains "attempt_success: draft PR line" "draft PR  : #42" "$OUT"

# The PR text (#821): neither the work-item title ("Do the thing") nor the mock's
# commit subject ("mock agent change") is Conventional Commits, so the title
# falls back; the body carries the agent's closing message from the result JSON.
assert_contains "attempt_success_PrTitle_FallsBackToWorkItemTitle" \
  "--title Implement #7: Do the thing" "$AZLOG"
assert_contains "attempt_success_PrBody_CarriesAgentSummary" \
  "--description=Added the requested hello.md file at the repo root." "$AZLOG"
assert_contains "attempt_success_PrBody_EndsWithWorkItemLine" "Implements work item #7." "$AZLOG"
assert_contains "attempt_success_PrStillLinked" "--work-items 7" "$AZLOG"

run_loop api_auth
assert_eq "attempt_api_auth: rc" "1" "$RC"
assert_eq "attempt_api_auth: one report" "1" "$(count_reports "$AZLOG")"
assert_contains "attempt_api_auth: outcome" "**Outcome:** failed: api_auth" "$AZLOG"
assert_not_contains "attempt_api_auth: no PR" "repos pr create" "$AZLOG"
assert_not_contains "attempt_api_auth: no branch-left line" "branch left on the server" "$AZLOG"
assert_contains "attempt_api_auth: stop message" "Stopping: api_auth does not retry (or the retry budget is spent)." "$ERR"

run_loop pipeline-file
assert_eq "attempt_pipeline_file: rc" "1" "$RC"
assert_not_contains "attempt_pipeline_file: no PR" "repos pr create" "$AZLOG"
assert_eq "attempt_pipeline_file: branch not pushed" "" "$(git -C "$BARE" branch --list 'ai/7-pf-1')"
assert_eq "attempt_pipeline_file: one report" "1" "$(count_reports "$AZLOG")"
assert_contains "attempt_pipeline_file: report names file" "azure-pipelines.yml" "$AZLOG"

run_loop success
assert_not_contains "g5_banner_no_longer_unavailable" "retry            : unavailable" "$OUT"
assert_contains "g5_banner_names_policy" "lib/retry-policy.sh" "$OUT"
assert_not_contains "g5_report_no_unavailable_text" "Retry and auto-merge are unavailable" "$AZLOG"

# The report must round-trip through check-attempt-cap.sh: it counts a failed
# attempt, and an unknown or zero-turn report is still counted correctly.
cap_roundtrip() {
  local result="$1" body comments
  # shellcheck disable=SC2016  # $1/$2 are for the inner bash, not this one
  body="$(env -i HOME="$TMP" PATH="$PATH" bash -c '
    source "$1"
    ATTEMPT_SECONDS=5 TURNS_BUDGET=80 RUN_CONTEXT=pipeline RUN_ATTEMPT=1 RESULT_FILE="$2"
    render_report "failed: task_failure" "next: stopping"' _ "$ROOT/scripts/implement-azdo.sh" "$result")"
  comments="$(jq -Rs '[{body: .}]' <<<"$body")"
  env -i HOME="$TMP" PATH="$PATH" ISSUE_NUMBER=7 REPO=contoso/my-repo DRY_RUN=1 \
    ISSUE_COMMENTS_JSON="$comments" bash "$ROOT/scripts/check-attempt-cap.sh"
}
# A boundary refusal starts no agent, so its report is a non-start (#393), not
# an attempt: a misconfigured image must not park the work item.
# shellcheck disable=SC2016  # $1/$2 are for the inner bash, not this one
env -i HOME="$TMP" PATH="$PATH" bash -c '
  source "$1"
  REFUSAL_OUT="$2"
  forge_issue_comment() { cp "$2" "$REFUSAL_OUT"; }
  remote_branch_exists() { return 1; }
  WORK_DIR="$(mktemp -d)" ISSUE_NUMBER=7 RUN_CONTEXT=pipeline RUN_ATTEMPT=1 TURNS_BUDGET=80
  BOUNDARY_REFUSAL="the agent user boundary is not available: sudo: a password is required"
  refuse_without_boundary' _ "$ROOT/scripts/implement-azdo.sh" "$TMP/refusal.md" >/dev/null 2>&1 || true
refusal_body="$(cat "$TMP/refusal.md" 2>/dev/null || true)"
cap_out="$(env -i HOME="$TMP" PATH="$PATH" ISSUE_NUMBER=7 REPO=contoso/my-repo DRY_RUN=1 \
  ISSUE_COMMENTS_JSON="$(jq -Rs '[{body: .}]' <<<"$refusal_body")" \
  bash "$ROOT/scripts/check-attempt-cap.sh")"
assert_contains "refusalReport_IsANonStart: names the refusal" \
  "the agent user boundary is not available" "$refusal_body"
assert_contains "refusalReport_IsANonStart: attempt not consumed" "attempt=1" "$cap_out"
assert_contains "refusalReport_IsANonStart: counted as a non-start" "non-starts=1" "$cap_out"

cap_out="$(cap_roundtrip "$FIXTURES/result-max-turns.json")"
assert_contains "cap_roundtrip_max_turns: attempt" "attempt=2" "$cap_out"
assert_contains "cap_roundtrip_max_turns: non-starts" "non-starts=0" "$cap_out"
cap_out="$(cap_roundtrip "$FIXTURES/result-api-auth.json")"
assert_contains "cap_roundtrip_api_auth: attempt" "attempt=2" "$cap_out"

# report_metrics_line writes the word unknown, never 0, when the result has no data.
printf 'not json' > "$TMP/notjson.txt"
printf '{"type":"result"}' > "$TMP/nofields.json"
for case_file in "$TMP/missing.json" "$TMP/notjson.txt" "$TMP/nofields.json"; do
  # shellcheck disable=SC2016  # $1/$2 are for the inner bash, not this one
  line="$(env -i HOME="$TMP" PATH="$PATH" bash -c 'source "$1"; ATTEMPT_SECONDS=5 TURNS_BUDGET=80; report_metrics_line "$2"' \
    _ "$ROOT/scripts/implement-azdo.sh" "$case_file")"
  assert_contains "metrics_unknown_$(basename "$case_file"): turns" "**Turns:** unknown / cap 80" "$line"
  assert_contains "metrics_unknown_$(basename "$case_file"): cost" "**Cost:** unknown" "$line"
done

# post_report fails closed: the report is counted even when the forge refuses it.
# shellcheck disable=SC2016  # $1 is for the inner bash, not this one
post_out="$(env -i HOME="$TMP" PATH="$PATH" bash -c '
  source "$1"
  forge_issue_comment() { return 1; }
  WORK_DIR="$(mktemp -d)"; ISSUE_NUMBER=7 RUN_CONTEXT=local RUN_ATTEMPT=1 ATTEMPT_SECONDS=1 TURNS_BUDGET=80
  RESULT_FILE=/nonexistent ISSUE_COMMENTS_JSON="[]"
  post_report "failed: bug" "next: stopping" 2>/dev/null; rc=$?
  printf "rc=%s count=%s\n" "$rc" "$(jq length <<<"$ISSUE_COMMENTS_JSON")"
  rm -rf "$WORK_DIR"' _ "$ROOT/scripts/implement-azdo.sh")"
assert_eq "post_report_failed_post_still_counted" "rc=0 count=1" "$post_out"

section "retry loop"

run_loop transient,success
assert_eq "retry_transient_then_success: rc" "0" "$RC"
assert_eq "retry_transient_then_success: two reports" "2" "$(count_reports "$AZLOG")"
assert_contains "retry_transient_then_success: attempt 1" "— attempt 1" "$AZLOG"
assert_contains "retry_transient_then_success: attempt 2" "— attempt 2" "$AZLOG"
assert_contains "retry_transient_then_success: first failed" "failed: transient" "$AZLOG"
assert_contains "retry_transient_then_success: retry line" "next: retrying in 0s" "$AZLOG"
assert_contains "retry_transient_then_success: cap line" "- cap: attempt 2 of 2" "$AZLOG"
assert_eq "retry_transient_then_success: one PR" "1" "$(grep -c 'repos pr create' <<<"$AZLOG" || true)"
assert_eq "retry_transient_then_success: second call starts clean" "call 2 branch=main dirty=0" "$(sed -n 2p <<<"$CLAUDELOG")"
assert_eq "retry_transient_then_success: failed branch deleted" "" "$(git -C "$WORK" branch --list 'ai/7-try-1')"

run_loop task_failure,task_failure
assert_eq "retry_task_failure_twice: rc" "1" "$RC"
assert_eq "retry_task_failure_twice: two reports" "2" "$(count_reports "$AZLOG")"
assert_contains "retry_task_failure_twice: second stops" "next: stopping" "$AZLOG"
assert_not_contains "retry_task_failure_twice: no PR" "repos pr create" "$AZLOG"

run_loop api_auth,success
assert_eq "retry_api_auth_not_retried: rc" "1" "$RC"
assert_eq "retry_api_auth_not_retried: one report" "1" "$(count_reports "$AZLOG")"
assert_eq "retry_api_auth_not_retried: one agent call" "1" "$(grep -c . <<<"$CLAUDELOG" || true)"

AZ_COMMENTS=azdo-comments-two-reports.json run_loop success
assert_eq "cap_reached_at_start: rc" "0" "$RC"
assert_eq "cap_reached_at_start: no agent call" "" "$CLAUDELOG"
assert_contains "cap_reached_at_start: parked comment" "## ai-implement parked" "$AZLOG"
assert_eq "cap_reached_at_start: no attempt report" "0" "$(count_reports "$AZLOG")"
assert_contains "cap_reached_at_start: output" "parked" "$OUT"

run_loop transient,transient,success MAX_ATTEMPTS=2
assert_eq "cap_reached_mid_run: rc" "0" "$RC"
assert_eq "cap_reached_mid_run: two agent calls" "2" "$(wc -l <<<"$CLAUDELOG")"
assert_eq "cap_reached_mid_run: two reports" "2" "$(count_reports "$AZLOG")"
assert_contains "cap_reached_mid_run: parked" "## ai-implement parked" "$AZLOG"
second_report="$(awk '/— attempt 2/ {f = 1} f && /## ai-implement parked/ {exit} f' <<<"$AZLOG")"
assert_contains "cap_reached_mid_run: second report found" "— attempt 2" "$second_report"
assert_not_contains "cap_reached_mid_run: no retry promise" "retrying" "$second_report"
assert_contains "cap_reached_mid_run: second report stops" "next: stopping (attempt cap reached)" "$AZLOG"
assert_eq "cap_reached_mid_run: parked comes last" "1" \
  "$([[ "${AZLOG##*— attempt 2}" == *"## ai-implement parked"* ]] && echo 1 || echo 0)"

run_loop transient-pushed,success
assert_contains "retry_names_remote_branch" "branch left on the server: ai/7-try-1" "$AZLOG"

run_loop transient-pushed-fixed,success-fixed
assert_eq "reused_branch: rc" "0" "$RC"
assert_eq "reused_branch: one PR" "1" "$(grep -c 'repos pr create' <<<"$AZLOG" || true)"
assert_contains "reused_branch: remote tip is attempt 2" "HELLO.md" "$(git -C "$BARE" ls-tree -r --name-only ai/7-same)"
assert_not_contains "reused_branch: stale commit gone" "a.txt" "$(git -C "$BARE" ls-tree -r --name-only ai/7-same)"

# A branch that existed on the server before the run is a collision: reported,
# never overwritten.
# The agent pushed its branch, then committed once more and succeeded: the
# server's tip is behind HEAD, so a plain fast-forward push, not a collision.
run_loop success-pushed-then-more
assert_eq "agent_pushed_then_committed: rc" "0" "$RC"
assert_eq "agent_pushed_then_committed: one PR" "1" "$(grep -c 'repos pr create' <<<"$AZLOG" || true)"
assert_contains "agent_pushed_then_committed: server has the follow-up" "MORE.md" \
  "$(git -C "$BARE" ls-tree --name-only ai/7-ok-1)"

LOOP_SEED_BRANCH=ai/7-same run_loop success-fixed
assert_eq "preexisting_branch: rc" "1" "$RC"
assert_not_contains "preexisting_branch: no PR" "repos pr create" "$AZLOG"
assert_contains "preexisting_branch: foreign commit kept" "foreign.txt" "$(git -C "$BARE" ls-tree -r --name-only ai/7-same)"
assert_not_contains "preexisting_branch: not overwritten" "HELLO.md" "$(git -C "$BARE" ls-tree -r --name-only ai/7-same)"
assert_contains "preexisting_branch: report says why" "already exists on the server" "$AZLOG"

# reset_workspace keeps ignored files locally and wipes them on a pipeline agent.

# Found live (run 42): on a detached checkout the attempt "ended on" HEAD, and
# the reset tried `git branch -D HEAD`.
LOOP_DETACH=1 run_loop transient-nobranch,success
assert_eq "retry_detached_checkout: rc" "0" "$RC"
assert_eq "retry_detached_checkout: two reports" "2" "$(count_reports "$AZLOG")"
assert_not_contains "retry_detached_checkout: no reset error" "could not reset" "$ERR"
LOOP_DETACH=1 run_loop api_auth
assert_not_contains "detached_no_branch: no branch-left line" "branch left on the server" "$AZLOG"
LOOP_DETACH=1 run_loop success-nobranch
assert_eq "detached_no_branch_success: rc" "1" "$RC"
assert_not_contains "detached_no_branch_success: no PR" "repos pr create" "$AZLOG"
assert_contains "detached_no_branch_success: says why" "did not branch" "$AZLOG"

# Found live (run 50): the agent branched, left its edits uncommitted and
# reported success. The driver pushed the empty branch and opened an empty PR.
run_loop success-nocommit
assert_eq "no_commit_success: rc" "1" "$RC"
assert_not_contains "no_commit_success: no PR" "repos pr create" "$AZLOG"
assert_contains "no_commit_success: says why" "committed nothing" "$AZLOG"
assert_contains "no_commit_success: mentions leftovers" "uncommitted changes" "$AZLOG"
assert_eq "no_commit_success: branch not pushed" "" "$(git -C "$BARE" branch --list 'ai/7-nc-1')"
assert_contains "no_commit_success: logs what the agent said" "Added the requested hello.md file" "$ERR"
# The agent succeeds but origin/main is gone: no_new_commits falls through and
# the pipeline-file guard fails closed with its own message.
run_loop success CLAUDE_MOCK_DROP_ORIGIN_MAIN=1 MAX_ATTEMPTS=1
assert_not_contains "no_base_ref_fails_closed: not a no-commit verdict" "committed nothing" "$AZLOG$ERR"
assert_contains "no_base_ref_fails_closed: guard message" "could not verify the agent left pipeline files alone" "$AZLOG"
assert_not_contains "no_base_ref_fails_closed: no PR" "repos pr create" "$AZLOG"
# A failing cap preview must not read as "attempt cap reached".
# shellcheck disable=SC2016  # $1 is for the inner bash, not this one
preview_out="$(env -i HOME="$TMP" PATH="$PATH" bash -c '
  source "$1"
  run_cap_script() { return 2; }
  WORK_DIR="$(mktemp -d)"; POSTED="$WORK_DIR/posted"
  forge_issue_comment() { cat "$2" >> "$POSTED"; }
  trap '"'"'cat "$POSTED"; rm -rf "$WORK_DIR"'"'"' EXIT
  ISSUE_NUMBER=7 RUN_CONTEXT=local RUN_ATTEMPT=1 ATTEMPT_SECONDS=1 TURNS_BUDGET=80
  RESULT_FILE=/nonexistent ISSUE_COMMENTS_JSON="[]" ATTEMPT_CLASS=transient
  report_failed_attempt 2>/dev/null' _ "$ROOT/scripts/implement-azdo.sh")" || preview_rc=$?
assert_contains "preview_error: report wording" "next: stopping (could not check the attempt cap)" "$preview_out"
assert_not_contains "preview_error: not cap reached" "attempt cap reached" "$preview_out"
assert_eq "preview_error: exits 1" "1" "${preview_rc:-0}"

section "agent timeout"

run_loop hang,success IMPLEMENT_TIMEOUT_MIN=0.02
assert_eq "timeout_hang_then_success: rc" "0" "$RC"
assert_eq "timeout_hang_then_success: two reports" "2" "$(count_reports "$AZLOG")"
assert_contains "timeout_hang_then_success: first failed transient" "failed: transient" "$AZLOG"
assert_contains "timeout_hang_then_success: turns unknown" "**Turns:** unknown" "$AZLOG"
assert_contains "timeout_hang_then_success: cost unknown" "**Cost:** unknown" "$AZLOG"

# A report written after a timeout (empty result file) still counts as an attempt.
# shellcheck disable=SC2016  # $1/$2 are for the inner bash, not this one
timeout_body="$(env -i HOME="$TMP" PATH="$PATH" bash -c '
  source "$1"
  : > "$2"
  ATTEMPT_SECONDS=1 TURNS_BUDGET=80 RUN_CONTEXT=pipeline RUN_ATTEMPT=1 RESULT_FILE="$2"
  render_report "failed: transient" "next: stopping"' _ "$ROOT/scripts/implement-azdo.sh" "$TMP/empty-result.json")"
timeout_comments="$(jq -Rs '[{body: .}]' <<<"$timeout_body")"
cap_out="$(env -i HOME="$TMP" PATH="$PATH" ISSUE_NUMBER=7 REPO=contoso/my-repo DRY_RUN=1 \
  ISSUE_COMMENTS_JSON="$timeout_comments" bash "$ROOT/scripts/check-attempt-cap.sh")"
assert_contains "timeout_cap_roundtrip: attempt" "attempt=2" "$cap_out"
assert_contains "timeout_cap_roundtrip: non-starts" "non-starts=0" "$cap_out"

run_driver IMPLEMENT_TIMEOUT_MIN=abc AZURE_DEVOPS_EXT_PAT=pat
assert_eq "timeout_invalid: rc" "2" "$RC"
assert_contains "timeout_invalid: message" "IMPLEMENT_TIMEOUT_MIN must be a number of minutes" "$ERR"

# Clones $BARE, the bare repo of the most recent run_loop (run one first).
reset_ignored_file_survives() {
  local tf="$1" dir="$TMP/reset-$2"
  git clone -q "$BARE" "$dir" 2>/dev/null
  if [[ ! -e "$dir/.gitignore" ]]; then
    printf '.envrc\n' > "$dir/.gitignore"
    git -C "$dir" add .gitignore
    git -C "$dir" -c user.name=t -c user.email=t@example.invalid commit -q -m ignore
    git -C "$dir" update-ref refs/remotes/origin/main main
  fi
  git -C "$dir" checkout -q -b ai/x
  printf 'secret\n' > "$dir/.envrc"; printf 'junk\n' > "$dir/junk.txt"
  # shellcheck disable=SC2016  # $1..$3 are for the inner bash
  env -i HOME="$TMP" PATH="$PATH" ${tf:+TF_BUILD="$tf"} bash -c '
    source "$1"; cd "$2"; DEFAULT_BRANCH=main HEAD_BRANCH=ai/x
    reset_workspace' _ "$ROOT/scripts/implement-azdo.sh" "$dir" >/dev/null 2>&1 || return 2
  [[ -e "$dir/.envrc" ]] && printf 'kept' || printf 'removed'
}
run_loop success
assert_eq "reset_local_keeps_ignored_file" "kept" "$(reset_ignored_file_survives '' local)"
assert_eq "reset_pipeline_removes_ignored_file" "removed" "$(reset_ignored_file_survives True pipe)"
assert_eq "reset_untracked_file_removed" "" "$([[ -e "$TMP/reset-local/junk.txt" ]] && echo present)"
assert_eq "reset_branch_deleted" "" "$(git -C "$TMP/reset-local" branch --list ai/x)"

section "AI review"

# Thread POSTs carry the review marker in their body; the bodies are in az.stdin.
thread_posts() { grep -c 'pullRequestThreads.*--http-method POST' <<<"$AZLOG" || true; }
thread_markers() { grep -o 'review-pr:[0-9a-f]\{40\}' "$LOOPDIR/az.stdin" || true; }

run_loop success
assert_not_contains "review_off_by_default_in_harness: no thread" "pullRequestThreads" "$AZLOG"
assert_eq "review_off_by_default_in_harness: no review call" "" "$(cat "$LOOPDIR/review.log")"

run_loop success AI_REVIEW=1 CLAUDE_MOCK_REVIEWS=review-approve.json
assert_eq "review_posts_thread_and_verdict: rc" "0" "$RC"
assert_eq "review_posts_thread_and_verdict: one thread POST" "1" "$(thread_posts)"
assert_contains "review_posts_thread_and_verdict: pullRequestId" "pullRequestId=42" "$AZLOG"
assert_eq "review_posts_thread_and_verdict: marker is HEAD" "review-pr:$(git -C "$WORK" rev-parse HEAD)" "$(thread_markers)"
assert_contains "review_posts_thread_and_verdict: verdict comment" "## ai-review verdict: approve" "$AZLOG"
assert_contains "review_posts_thread_and_verdict: names PR" "- draft PR: !42" "$AZLOG"
assert_contains "review_posts_thread_and_verdict: output" "ai review : approve" "$OUT"
assert_contains "review_posts_thread_and_verdict: banner" "ai review        : on, self-fix: off" "$OUT"
review_line="$(sed -n 1p "$LOOPDIR/review.log")"
assert_contains "review_call_has_no_tools: print" "--print" "$review_line"
assert_not_contains "review_call_has_no_tools: no allowedTools" "--allowedTools" "$review_line"
assert_not_contains "review_call_has_no_tools: no bypass" "bypassPermissions" "$review_line"
assert_not_contains "review_never_votes" "--vote" "$AZLOG"

run_loop success AI_REVIEW=1 SELF_FIX=1 CLAUDE_MOCK_REVIEWS=review-request-changes.json,review-approve.json
assert_eq "self_fix_round_trip: rc" "0" "$RC"
assert_eq "self_fix_round_trip: two thread POSTs" "2" "$(thread_posts)"
assert_eq "self_fix_round_trip: second marker is post-fix HEAD" "review-pr:$(git -C "$WORK" rev-parse HEAD)" "$(thread_markers | sed -n 2p)"
assert_eq "self_fix_round_trip: markers differ" "2" "$(thread_markers | sort -u | wc -l)"
assert_contains "self_fix_round_trip: re-review sees the fix" "FIX.md" "$(cat "$LOOPDIR/review-2.md")"
assert_not_contains "self_fix_round_trip: first review does not" "FIX.md" "$(cat "$LOOPDIR/review-1.md")"
assert_eq "self_fix_round_trip: server tip is HEAD" "$(git -C "$WORK" rev-parse HEAD)" "$(git -C "$BARE" rev-parse ai/7-ok-1)"
assert_eq "self_fix_round_trip: fix author" "ai-implement" "$(git -C "$BARE" log -1 --format=%an ai/7-ok-1)"
assert_contains "self_fix_round_trip: verdict approve" "## ai-review verdict: approve" "$AZLOG"
assert_contains "self_fix_round_trip: iterations" "self-fix: 1 iteration(s)" "$AZLOG"

run_loop success AI_REVIEW=1 SELF_FIX=1 SELF_FIX_MAX_ITERATIONS=2 CLAUDE_MOCK_REVIEWS=review-request-changes.json
assert_eq "self_fix_bounded: three thread POSTs" "3" "$(thread_posts)"
assert_eq "self_fix_bounded: two fixes" "2" "$(grep -c . "$LOOPDIR/fix.log" || true)"
assert_contains "self_fix_bounded: verdict" "## ai-review verdict: request_changes" "$AZLOG"
assert_contains "self_fix_bounded: iterations" "self-fix: 2 iteration(s)" "$AZLOG"

run_loop success AI_REVIEW=1 SELF_FIX=1 CLAUDE_MOCK_FIX_TOUCH=azure-pipelines.yml CLAUDE_MOCK_REVIEWS=review-request-changes.json
assert_eq "self_fix_guard_reported: rc" "0" "$RC"
assert_eq "self_fix_guard_reported: one thread POST" "1" "$(thread_posts)"
assert_contains "self_fix_guard_reported: not run" "self-fix: not run" "$AZLOG"
assert_contains "self_fix_guard_reported: names file" "the fix changed pipeline files: azure-pipelines.yml" "$AZLOG"

run_loop success AI_REVIEW=1 SELF_FIX=1 CLAUDE_MOCK_FIX_FAIL=1 CLAUDE_MOCK_REVIEWS=review-request-changes.json
assert_eq "self_fix_failure_explained: rc" "0" "$RC"
assert_contains "self_fix_failure_explained: not run" "self-fix: not run" "$AZLOG"
assert_contains "self_fix_failure_explained: reason" "self-fix stopped: the fix failed" "$AZLOG"

run_loop success-dirty AI_REVIEW=1 SELF_FIX=1 CLAUDE_MOCK_REVIEWS=review-request-changes.json
assert_eq "self_fix_skipped_on_dirty_checkout: no fix call" "" "$(cat "$LOOPDIR/fix.log")"
assert_contains "self_fix_skipped_on_dirty_checkout: not run" "self-fix: not run" "$AZLOG"
assert_contains "self_fix_skipped_on_dirty_checkout: reported" "self-fix skipped" "$AZLOG"
assert_contains "self_fix_skipped_on_dirty_checkout: names the leftovers" "?? junk.txt" "$ERR"

run_loop success AI_REVIEW=1 CLAUDE_MOCK_REVIEWS=review-approve.json AZ_THREAD_POST=azdo-pr-thread-error.txt
assert_eq "review_failure_stays_green: rc" "0" "$RC"
assert_eq "review_failure_stays_green: one attempt report" "1" "$(count_reports "$AZLOG")"
assert_contains "review_failure_stays_green: verdict comment" "## ai-review verdict:" "$AZLOG"
assert_eq "review_failure_stays_green: no retry" "1" "$(grep -c . <<<"$CLAUDELOG" || true)"

for bad in AI_REVIEW=yes SELF_FIX=2 SELF_FIX_MAX_ITERATIONS=-1; do
  run_driver "$bad" AZURE_DEVOPS_EXT_PAT=pat
  assert_eq "config_rejected_${bad}: rc" "2" "$RC"
  assert_contains "config_rejected_${bad}: message" "${bad%%=*} must be" "$ERR"
done

# shellcheck disable=SC2016  # $1 is for the inner bash, not this one
verdict_body="$(env -i HOME="$TMP" PATH="$PATH" bash -c '
  source "$1"
  REVIEW_VERDICT=approve PR_ID=42 REVIEW_HEAD_SHA=abc SELF_FIX=0
  render_review_report' _ "$ROOT/scripts/implement-azdo.sh")"
verdict_comments="$(jq -Rs '[{body: .}]' <<<"$verdict_body")"
cap_check() {
  env -i HOME="$TMP" PATH="$PATH" ISSUE_NUMBER=42 REPO=o/r DRY_RUN=1 \
    ISSUE_COMMENTS_JSON="$1" bash "$ROOT/scripts/check-attempt-cap.sh"
}
assert_contains "verdict_comment_not_counted_by_cap: alone" "attempt=1" "$(cap_check "$verdict_comments")"
# shellcheck disable=SC2016  # $1/$2 are for the inner bash, not this one
attempt_body="$(env -i HOME="$TMP" PATH="$PATH" bash -c '
  source "$1"
  ATTEMPT_SECONDS=5 TURNS_BUDGET=80 RUN_CONTEXT=local RUN_ATTEMPT=1 RESULT_FILE="$2"
  render_report success "next: x"' _ "$ROOT/scripts/implement-azdo.sh" "$FIXTURES/result-max-turns.json")"
both_comments="$(jq -s '.[0] + .[1]' <(jq -Rs '[{body: .}]' <<<"$attempt_body") <<<"$verdict_comments")"
assert_contains "verdict_comment_not_counted_by_cap: with one attempt" "attempt=2" "$(cap_check "$both_comments")"

section "pipeline mode: the agent runs behind the user boundary (#591)"

# The boundary is a requirement, not a preference. A sudo that exists but
# refuses must stop the run before the agent starts — never fall back to
# running the agent as the driver, which is the weakness #591 closes.
run_pipeline success SUDO_MOCK_DENY=1
assert_eq "preflight_BoundaryRefused_ExitsBeforeAgent: rc" "1" "$RC"
assert_contains "preflight_BoundaryRefused_ExitsBeforeAgent: names the boundary" \
  "the agent user boundary is not available" "$ERR"
assert_contains "preflight_BoundaryRefused_ExitsBeforeAgent: names sudo as the cause" "sudo" "$ERR"
assert_eq "preflight_BoundaryRefused_ExitsBeforeAgent: the agent never ran" "" "$CLAUDELOG"
# Spec acceptance: "exits 1 with a report when the boundary is missing".
assert_contains "preflight_BoundaryRefused_ExitsBeforeAgent: a run report is posted" \
  "ai-implement run" "$AZLOG"
assert_contains "preflight_BoundaryRefused_ExitsBeforeAgent: the report says why" \
  "the agent user boundary is not available" "$AZLOG"

# `persistCredentials: true` leaves an http.extraheader in the checkout, and
# nothing in this repo can enforce that setting on the consumer's YAML.
LOOP_PERSIST_CREDENTIALS=1 run_pipeline success
assert_eq "preflight_CheckoutHasCredentials_Refuses: rc" "1" "$RC"
assert_contains "preflight_CheckoutHasCredentials_Refuses: names the setting" \
  "persistCredentials must be false" "$ERR"
assert_eq "preflight_CheckoutHasCredentials_Refuses: the agent never ran" "" "$CLAUDELOG"
assert_contains "preflight_CheckoutHasCredentials_Refuses: the report says why" \
  "persistCredentials must be false" "$AZLOG"

run_pipeline success
assert_eq "attempt_Success_PushesCollectedBranch: rc" "0" "$RC"
assert_contains "attempt_Success_PushesCollectedBranch: the agent ran through the boundary" \
  "awf-agent-run $PIPE_WS/p3-1 --" "$(cat "$PIPE_SUDO")"
assert_contains "attempt_Success_PushesCollectedBranch: as awf-agent, non-interactively" \
  "-n -u awf-agent" "$(cat "$PIPE_SUDO")"
assert_contains "attempt_Success_PushesCollectedBranch: the collected branch is pushed" \
  "ai/7-ok-1" "$(git -C "$BARE" branch --list 'ai/7-ok-1')"
assert_contains "attempt_Success_PushesCollectedBranch: PR created" "repos pr create" "$AZLOG"
assert_eq "attempt_Success_PushesCollectedBranch: one report" "1" "$(count_pipeline_reports "$AZLOG")"
assert_contains "attempt_Success_PushesCollectedBranch: outcome" "**Outcome:** success" "$AZLOG"
assert_contains "attempt_Success_PushesCollectedBranch: the imported result still carries the metrics" \
  "**Turns:** 4 / cap" "$AZLOG"
assert_not_contains "attempt_Success_PushesCollectedBranch: no evidence line on a clean run" \
  "- evidence:" "$AZLOG"
assert_eq "attempt_Success_PushesCollectedBranch: the driver ends on the agent's branch" \
  "ai/7-ok-1" "$(git -C "$WORK" symbolic-ref --quiet --short HEAD)"
for leak in AZURE_DEVOPS_EXT_PAT SYSTEM_ACCESSTOKEN "$PIPE_PAT"; do
  assert_not_contains "attempt_Success_PushesCollectedBranch: the agent could not read $leak" \
    "$leak" "$(cat "$PIPE_AGENT_ENV")"
done
assert_contains "attempt_Success_PushesCollectedBranch: the agent only ever saw its own workspace" \
  "PWD=$PIPE_WS/p3-1" "$(cat "$PIPE_AGENT_ENV")"
assert_not_contains "authGit_TokenNeverInArgv: no git call carried the token" \
  "$PIPE_PAT" "$(cat "$LOOPDIR/git.log")"
assert_not_contains 'authGit_TokenNeverInArgv: no git -c header either' \
  "-c http.extraheader" "$(cat "$LOOPDIR/git.log")"
assert_contains "authGit_HeaderTravelsInTheEnvironment" "env:GIT_CONFIG_KEY_0=http.extraheader" \
  "$(grep -E '(^| )push ' "$LOOPDIR/git.log" || true)"

# A second attempt gets a workspace of its own: an attempt never inherits what
# the previous agent left behind.
run_pipeline transient,success
assert_eq "retry_Pipeline_UsesAFreshWorkspace: rc" "0" "$RC"
assert_eq "retry_Pipeline_UsesAFreshWorkspace: two reports" "2" "$(count_pipeline_reports "$AZLOG")"
assert_contains "retry_Pipeline_UsesAFreshWorkspace: first workspace" "$PIPE_WS/p4-1 --" "$(cat "$PIPE_SUDO")"
assert_contains "retry_Pipeline_UsesAFreshWorkspace: second workspace" "$PIPE_WS/p4-2 --" "$(cat "$PIPE_SUDO")"
assert_contains "retry_Pipeline_UsesAFreshWorkspace: the second attempt's branch is pushed" \
  "ai/7-ok-2" "$(git -C "$BARE" branch --list 'ai/7-ok-2')"
assert_eq "retry_Pipeline_UsesAFreshWorkspace: refs/awf/collected is not left behind" "" \
  "$(git -C "$WORK" for-each-ref --format='%(refname)' 'refs/awf/collected' | grep -v 'refs/awf/collected$' || true)"

# A reap that reports survivors fails the attempt closed: nothing the agent
# left is used, nothing is pushed, and the class does not retry.
SURVIVOR_DIR="$TMP/boundary-survivor"
mkdir -p "$SURVIVOR_DIR"
printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$MOCKS/awf-boundary/awf-agent-run" > "$SURVIVOR_DIR/awf-agent-run"
printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$ROOT/docker/azp-agent/boundary/awf-agent-git" > "$SURVIVOR_DIR/awf-agent-git"
# The preflight reap finds nothing; every reap after it reports survivors.
# shellcheck disable=SC2016  # the $1 belongs to the generated reap, not to this shell
printf '#!/usr/bin/env bash\n[[ "${1:-}" != --protocol ]] || { printf "2\\n"; exit 0; }\ncount=%q\nn=$(( $(cat "$count" 2>/dev/null || echo 0) + 1 ))\nprintf "%%s\\n" "$n" > "$count"\n(( n > 1 )) || { printf "0\\n"; exit 0; }\nprintf "2\\n"\nexit 1\n' \
  "$TMP/survivor-reap.count" > "$SURVIVOR_DIR/awf-agent-reap"
chmod +x "$SURVIVOR_DIR"/*
PIPE_BOUNDARY_DIR="$SURVIVOR_DIR"
rm -f "$TMP/survivor-reap.count"
run_pipeline success
PIPE_BOUNDARY_DIR=''
assert_eq "attempt_ReapFails_InvalidEvidence: rc" "1" "$RC"
assert_contains "attempt_ReapFails_InvalidEvidence: outcome" "**Outcome:** failed: bug" "$AZLOG"
assert_contains "attempt_ReapFails_InvalidEvidence: evidence line" \
  "- evidence: an agent process survived the attempt" "$AZLOG"
assert_not_contains "attempt_ReapFails_InvalidEvidence: no PR" "repos pr create" "$AZLOG"
assert_eq "attempt_ReapFails_InvalidEvidence: nothing pushed" "" "$(git -C "$BARE" branch --list 'ai/7-ok-1')"
assert_eq "attempt_ReapFails_InvalidEvidence: no retry" "1" "$(grep -c . <<<"$CLAUDELOG" || true)"

# The agent names its own branch, so the name is hostile input. One git would
# accept but the driver will not must fail the attempt, not reach a push.
run_pipeline success-longbranch
assert_eq "attempt_HostileBranchName_InvalidEvidence: rc" "1" "$RC"
assert_contains "attempt_HostileBranchName_InvalidEvidence: outcome" "**Outcome:** failed: bug" "$AZLOG"
assert_contains "attempt_HostileBranchName_InvalidEvidence: evidence line" \
  "- evidence: the agent named an unusable branch" "$AZLOG"
assert_not_contains "attempt_HostileBranchName_InvalidEvidence: no PR" "repos pr create" "$AZLOG"
assert_eq "attempt_HostileBranchName_InvalidEvidence: nothing pushed" "" \
  "$(git -C "$BARE" branch --list 'ai/7-ok-x*')"

run_pipeline success-oversized
assert_eq "attempt_OversizedResult_InvalidEvidence: rc" "1" "$RC"
assert_contains "attempt_OversizedResult_InvalidEvidence: outcome" "**Outcome:** failed: bug" "$AZLOG"
assert_contains "attempt_OversizedResult_InvalidEvidence: evidence line" \
  "- evidence: the agent handed over no valid result evidence" "$AZLOG"
assert_not_contains "attempt_OversizedResult_InvalidEvidence: no PR" "repos pr create" "$AZLOG"

# The pipeline-file guard still runs on what came back through the boundary.
run_pipeline pipeline-file
assert_eq "attempt_PipelineFileInBundle_Refused: rc" "1" "$RC"
assert_contains "attempt_PipelineFileInBundle_Refused: names the file" "azure-pipelines.yml" "$AZLOG"
assert_not_contains "attempt_PipelineFileInBundle_Refused: no PR" "repos pr create" "$AZLOG"
assert_eq "attempt_PipelineFileInBundle_Refused: nothing pushed" "" \
  "$(git -C "$BARE" branch --list 'ai/7-pf-1')"

# A crashed earlier job can leave an agent process on the long-lived container:
# it is reaped before anything authenticated runs.
run_pipeline success
first_call="$(grep -v -- '--protocol' "$PIPE_SUDO" | head -n1)"
assert_contains "preflight_ReapsLeftoversBeforeTheRun: first boundary call is the reap" \
  "awf-agent-reap" "$first_call"

LEFTOVER_DIR="$TMP/boundary-leftover"
mkdir -p "$LEFTOVER_DIR"
cp "$SURVIVOR_DIR/awf-agent-run" "$SURVIVOR_DIR/awf-agent-git" "$LEFTOVER_DIR/"
# shellcheck disable=SC2016  # the $1 belongs to the generated reap, not to this shell
printf '#!/usr/bin/env bash\n[[ "${1:-}" != --protocol ]] || { printf "2\\n"; exit 0; }\nprintf "1\\n"\nexit 1\n' > "$LEFTOVER_DIR/awf-agent-reap"
chmod +x "$LEFTOVER_DIR"/*
PIPE_BOUNDARY_DIR="$LEFTOVER_DIR"
run_pipeline success
PIPE_BOUNDARY_DIR=''
assert_eq "preflight_LeftoverSurvivesReap_Refuses: rc" "1" "$RC"
assert_contains "preflight_LeftoverSurvivesReap_Refuses: the report says why" \
  "an agent process from an earlier run survived the reap" "$AZLOG"
assert_eq "preflight_LeftoverSurvivesReap_Refuses: the agent never ran" "" "$CLAUDELOG"

# Nothing posts the review verdict while the fix agent could still be running.
run_pipeline success AI_REVIEW=1 SELF_FIX=1 \
  CLAUDE_MOCK_REVIEWS=review-request-changes.json,review-approve.json
last_call="$(grep -v -- '--protocol' "$PIPE_SUDO" | tail -n1)"
assert_eq "selfFix_Pipeline_ReapsBeforeTheVerdict: rc" "0" "$RC"
assert_contains "selfFix_Pipeline_ReapsBeforeTheVerdict: the fix ran in the boundary" \
  "awf-agent-run" "$(grep -c 'awf-agent-run' "$PIPE_SUDO" | awk '$1 >= 2 {print "awf-agent-run"}')"
assert_contains "selfFix_Pipeline_ReapsBeforeTheVerdict: last boundary call is the reap" \
  "awf-agent-reap" "$last_call"

section "pipeline mode: private feeds are restored before the agent (#641)"

# tests/mocks/dotnet is on PATH in every run_pipeline call, so "no dotnet call"
# is a real observation, not an absent binary. An agent run is matched by its
# workspace argument: preflight's `awf-agent-run --protocol` probe is no agent.
FEED_URL='https://pkgs.dev.azure.com/contoso/_packaging/feed/nuget/v3/index.json'
mkdir -p "$FEED_CACHE"
# seed_cache — a package an earlier job on the same agent left behind.
seed_cache() { mkdir -p "$FEED_CACHE/stale/1.0.0"; : > "$FEED_CACHE/stale/1.0.0/stale.1.0.0.nupkg"; }
cache_left() { find "$FEED_CACHE" -mindepth 1 | head -n1; }
FEED_DOTNET_LOG="$TMP/feed-dotnet.log"

: > "$FEED_DOTNET_LOG"
run_pipeline success DOTNET_LOG="$FEED_DOTNET_LOG"
assert_eq "implement_NoFeeds_NoDotnetCall: rc" "0" "$RC"
assert_eq "implement_NoFeeds_NoDotnetCall: dotnet never ran" "" "$(cat "$FEED_DOTNET_LOG")"
assert_contains "implement_NoFeeds_NoDotnetCall: the agent ran as before" \
  "awf-agent-run $PIPE_WS/" "$(cat "$PIPE_SUDO")"

# The container outlives the job: an earlier job's private packages must be
# gone before an agent without feeds starts, and gone again after every run.
seed_cache
run_pipeline success
assert_eq "implement_NoFeeds_ClearsStaleCacheBeforeAgent: rc" "0" "$RC"
assert_contains "implement_NoFeeds_ClearsStaleCacheBeforeAgent: the agent started" \
  "agent-start" "$(cat "$PIPE_CACHE_SEEN")"
assert_not_contains "implement_NoFeeds_ClearsStaleCacheBeforeAgent: no stale package at agent start" \
  "stale" "$(cat "$PIPE_CACHE_SEEN")"
assert_eq "implement_NoFeeds_ClearsStaleCacheBeforeAgent: the cache is empty after the run" "" \
  "$(cache_left)"

seed_cache
PIPE_BOUNDARY_DIR="$LEFTOVER_DIR"
run_pipeline success
PIPE_BOUNDARY_DIR=''
assert_eq "implement_Refusal_ClearsCacheAfterRun: rc" "1" "$RC"
assert_eq "implement_Refusal_ClearsCacheAfterRun: the agent never ran" "" "$CLAUDELOG"
assert_eq "implement_Refusal_ClearsCacheAfterRun: the cache is empty after the run" "" \
  "$(cache_left)"

# AWF_NUGET_CACHE is not the pipeline's to choose: `find -delete` and `chmod -R`
# act on it. Another value refuses before anything is deleted.
EVIL_CACHE="$TMP/evil-cache"
mkdir -p "$EVIL_CACHE"; : > "$EVIL_CACHE/keep"
run_pipeline success AWF_NUGET_CACHE="$EVIL_CACHE"
assert_eq "implement_ForeignCachePath_Refuses: rc" "1" "$RC"
assert_contains "implement_ForeignCachePath_Refuses: the report says why" \
  "AWF_NUGET_CACHE" "$AZLOG"
assert_contains "implement_ForeignCachePath_Refuses: points to the feed section" \
  "AZDO-PIPELINE-SETUP.md §14" "$AZLOG"
assert_eq "implement_ForeignCachePath_Refuses: no agent call" "" "$CLAUDELOG"
assert_eq "implement_ForeignCachePath_Refuses: nothing was deleted" "1" \
  "$([[ -f "$EVIL_CACHE/keep" ]] && echo 1 || echo 0)"

run_pipeline success AWF_NUGET_CACHE=/var/cache/awf-nuget
assert_eq "implement_DefaultCachePathSpelledOut_Runs: rc" "0" "$RC"

# A symlinked cache would point `find -delete` at its target.
mv "$FEED_CACHE" "$FEED_CACHE.real"
LINK_TARGET="$TMP/cache-link-target"
mkdir -p "$LINK_TARGET"; : > "$LINK_TARGET/keep"
ln -s "$LINK_TARGET" "$FEED_CACHE"
run_pipeline success
rm "$FEED_CACHE"; mv "$FEED_CACHE.real" "$FEED_CACHE"
assert_eq "implement_SymlinkedCache_Refuses: rc" "1" "$RC"
assert_contains "implement_SymlinkedCache_Refuses: the report says why" "symlink" "$AZLOG"
assert_contains "implement_SymlinkedCache_Refuses: points to the feed section" \
  "AZDO-PIPELINE-SETUP.md §14" "$AZLOG"
assert_eq "implement_SymlinkedCache_Refuses: no agent call" "" "$CLAUDELOG"
assert_eq "implement_SymlinkedCache_Refuses: the target is untouched" "1" \
  "$([[ -f "$LINK_TARGET/keep" ]] && echo 1 || echo 0)"

: > "$FEED_DOTNET_LOG"
LOOP_SEED_FILES='App.sln' run_pipeline success DOTNET_LOG="$FEED_DOTNET_LOG" \
  DOTNET_MOCK_FAIL=1 AWF_NUGET_FEEDS="$FEED_URL"
assert_eq "implement_FeedRestoreFails_RefusesBeforeAgent: rc" "1" "$RC"
assert_contains "implement_FeedRestoreFails_RefusesBeforeAgent: the restore was tried" \
  "argv=restore" "$(cat "$FEED_DOTNET_LOG")"
assert_not_contains "implement_FeedRestoreFails_RefusesBeforeAgent: the agent never ran" \
  "awf-agent-run $PIPE_WS/" "$(cat "$PIPE_SUDO")"
assert_eq "implement_FeedRestoreFails_RefusesBeforeAgent: no agent call" "" "$CLAUDELOG"
assert_contains "implement_FeedRestoreFails_RefusesBeforeAgent: the report names the feed" \
  "private feed restore failed ($FEED_URL)" "$AZLOG"
assert_contains "implement_FeedRestoreFails_RefusesBeforeAgent: the report names the role" \
  "Feed Reader" "$AZLOG"
assert_contains "implement_FeedRestoreFails_RefusesBeforeAgent: points to the feed section" \
  "see AZDO-PIPELINE-SETUP.md §14" "$AZLOG"
assert_not_contains "implement_FeedRestoreFails_RefusesBeforeAgent: no PR" "repos pr create" "$AZLOG"

: > "$FEED_DOTNET_LOG"
run_pipeline success DOTNET_LOG="$FEED_DOTNET_LOG" \
  AWF_NUGET_FEEDS='https://nuget.contoso.example/v3/index.json'
assert_eq "implement_ForeignFeedUrl_RefusesBeforeAgent: rc" "1" "$RC"
assert_eq "implement_ForeignFeedUrl_RefusesBeforeAgent: dotnet never ran" "" "$(cat "$FEED_DOTNET_LOG")"
assert_contains "implement_ForeignFeedUrl_RefusesBeforeAgent: the report says why" \
  "private feed setup:" "$AZLOG"
assert_contains "implement_ForeignFeedUrl_RefusesBeforeAgent: points to the feed section" \
  "see AZDO-PIPELINE-SETUP.md §14" "$AZLOG"
assert_eq "implement_ForeignFeedUrl_RefusesBeforeAgent: no agent call" "" "$CLAUDELOG"
assert_not_contains "implement_ForeignFeedUrl_RefusesBeforeAgent: the agent never ran" \
  "awf-agent-run $PIPE_WS/" "$(cat "$PIPE_SUDO")"

# One ordered log: the dotnet mock appends to the same file the sudo mock does,
# so the line order is the call order.
next_sudo_log="$TMP/pipe-$((PIPE_N + 1))/sudo.log"
LOOP_SEED_FILES='App.sln' run_pipeline success DOTNET_LOG="$next_sudo_log" \
  AWF_NUGET_FEEDS="$FEED_URL"
assert_eq "implement_FeedRestoreOk_AgentRuns: rc" "0" "$RC"
restore_line="$(grep -n '^argv=restore' "$PIPE_SUDO" | head -n1 | cut -d: -f1 || true)"
agent_line="$(grep -n -F "awf-agent-run $PIPE_WS/" "$PIPE_SUDO" | head -n1 | cut -d: -f1 || true)"
assert_eq "implement_FeedRestoreOk_AgentRuns: the restore ran, then the agent" "1" \
  "$([[ -n "$restore_line" && -n "$agent_line" && "$restore_line" -lt "$agent_line" ]] && echo 1 || echo 0)"
assert_contains "implement_FeedRestoreOk_AgentRuns: the package is in the cache when the agent starts" \
  "testpkg.1.0.0.nupkg" "$(cat "$PIPE_CACHE_SEEN")"
assert_eq "implement_FeedRestoreOk_AgentRuns: the cache is empty after the run" "" \
  "$(cache_left)"
assert_not_contains "implement_FeedRestoreOk_AgentRuns: the token is not in the restore argv" \
  "$PIPE_PAT" "$(grep '^argv=' "$PIPE_SUDO" || true)"

: > "$FEED_DOTNET_LOG"
run_pipeline success DRY_RUN=1 DOTNET_LOG="$FEED_DOTNET_LOG" \
  AWF_NUGET_FEEDS="$FEED_URL"
assert_eq "implement_DryRun_NoRestore: rc" "0" "$RC"
assert_eq "implement_DryRun_NoRestore: dotnet never ran" "" "$(cat "$FEED_DOTNET_LOG")"

seed_cache
run_pipeline success DRY_RUN=1
assert_eq "implement_DryRun_LeavesCacheAlone: rc" "0" "$RC"
assert_contains "implement_DryRun_LeavesCacheAlone: nothing was deleted" "stale" "$(cache_left)"
rm -rf "${FEED_CACHE:?}"/*

section "pipeline mode: what the pre-restore restores (#682)"

# A solution in a subdirectory is named by AWF_NUGET_RESTORE. A bad value is
# refused in preflight, and a seed with nothing to restore before the agent.
: > "$FEED_DOTNET_LOG"
run_pipeline success DOTNET_LOG="$FEED_DOTNET_LOG" AWF_NUGET_FEEDS="$FEED_URL" \
  AWF_NUGET_RESTORE='/abs.sln'
assert_eq "implement_RestoreBadSyntax_RefusedInPreflight: rc" "1" "$RC"
assert_contains "implement_RestoreBadSyntax_RefusedInPreflight: the report names the entry" \
  "private feed setup: AWF_NUGET_RESTORE entry '/abs.sln'" "$AZLOG"
assert_contains "implement_RestoreBadSyntax_RefusedInPreflight: points to the feed section" \
  "see AZDO-PIPELINE-SETUP.md §14" "$AZLOG"
assert_eq "implement_RestoreBadSyntax_RefusedInPreflight: dotnet never ran" "" \
  "$(cat "$FEED_DOTNET_LOG")"
assert_not_contains "implement_RestoreBadSyntax_RefusedInPreflight: the agent never ran" \
  "awf-agent-run $PIPE_WS/" "$(cat "$PIPE_SUDO")"

: > "$FEED_DOTNET_LOG"
run_pipeline success DOTNET_LOG="$FEED_DOTNET_LOG" AWF_NUGET_FEEDS="$FEED_URL"
assert_eq "implement_NoRootSolution_RefusedWithHint: rc" "1" "$RC"
assert_contains "implement_NoRootSolution_RefusedWithHint: the report says what to set" \
  "private feed restore: no solution or project at the repository root; set AWF_NUGET_RESTORE" "$AZLOG"
assert_contains "implement_NoRootSolution_RefusedWithHint: points to the feed section" \
  "see AZDO-PIPELINE-SETUP.md §14" "$AZLOG"
assert_not_contains "implement_NoRootSolution_RefusedWithHint: not the Feed Reader cause" \
  "Feed Reader" "$AZLOG"
assert_eq "implement_NoRootSolution_RefusedWithHint: dotnet never ran" "" \
  "$(cat "$FEED_DOTNET_LOG")"
assert_eq "implement_NoRootSolution_RefusedWithHint: no agent call" "" "$CLAUDELOG"

next_sudo_log="$TMP/pipe-$((PIPE_N + 1))/sudo.log"
LOOP_SEED_FILES='samples/dotnet/Sample.sln' run_pipeline success \
  DOTNET_LOG="$next_sudo_log" AWF_NUGET_FEEDS="$FEED_URL" \
  AWF_NUGET_RESTORE='samples/dotnet/Sample.sln'
assert_eq "implement_ExplicitTarget_AgentRuns: rc" "0" "$RC"
assert_contains "implement_ExplicitTarget_AgentRuns: the named solution was restored" \
  "argv=restore samples/dotnet/Sample.sln " "$(cat "$PIPE_SUDO")"
restore_line="$(grep -n '^argv=restore' "$PIPE_SUDO" | head -n1 | cut -d: -f1 || true)"
agent_line="$(grep -n -F "awf-agent-run $PIPE_WS/" "$PIPE_SUDO" | head -n1 | cut -d: -f1 || true)"
assert_eq "implement_ExplicitTarget_AgentRuns: the restore ran, then the agent" "1" \
  "$([[ -n "$restore_line" && -n "$agent_line" && "$restore_line" -lt "$agent_line" ]] && echo 1 || echo 0)"

# A restore that fails on a named target is a restore failure, not a missing
# target: the Feed-Reader hint is still the right one.
LOOP_SEED_FILES='samples/dotnet/Sample.sln' run_pipeline success \
  DOTNET_MOCK_FAIL=1 AWF_NUGET_FEEDS="$FEED_URL" \
  AWF_NUGET_RESTORE='samples/dotnet/Sample.sln'
assert_eq "implement_RestoreFailure_KeepsFeedReaderText: rc" "1" "$RC"
assert_contains "implement_RestoreFailure_KeepsFeedReaderText: the report names the role" \
  "Feed Reader" "$AZLOG"
assert_eq "implement_RestoreFailure_KeepsFeedReaderText: no agent call" "" "$CLAUDELOG"
assert_contains "implement_RestoreFailure_StderrReachesJobLog" \
  "error NU1301: unable to load the service index (mock)" "$ERR"

# Without feeds there is no restore, so the variable is not even checked.
: > "$FEED_DOTNET_LOG"
run_pipeline success DOTNET_LOG="$FEED_DOTNET_LOG" AWF_NUGET_RESTORE='/abs.sln'
assert_eq "implement_RestoreVarWithoutFeeds_Ignored: rc" "0" "$RC"
assert_eq "implement_RestoreVarWithoutFeeds_Ignored: dotnet never ran" "" \
  "$(cat "$FEED_DOTNET_LOG")"
assert_contains "implement_RestoreVarWithoutFeeds_Ignored: the agent ran as before" \
  "awf-agent-run $PIPE_WS/" "$(cat "$PIPE_SUDO")"

# Local mode is untouched: no sudo, no boundary, today's behaviour.
: > "$TMP/local-sudo.log"
run_loop success SUDO_LOG="$TMP/local-sudo.log"
assert_eq "local_Mode_Unchanged: rc" "0" "$RC"
assert_eq "local_Mode_Unchanged: no sudo call" "" "$(cat "$TMP/local-sudo.log")"
assert_eq "local_Mode_Unchanged: one report" "1" "$(count_reports "$AZLOG")"
assert_contains "local_Mode_Unchanged: branch pushed" "ai/7-ok-1" \
  "$(git -C "$BARE" branch --list 'ai/7-ok-1')"

section "turn budget sized from the pointed-to plan file (#651)"

# ADR-017 keeps the plan out of the HTML description, so the budget has to come
# from the file the work item points to. The expected tiers are never hard-coded
# here: each one is whatever classify-turns.sh returns for the same plan inlined
# into a GitHub issue, which is the parity the issue asks for.

# plan_checkout <name> <task-count> — a checkout whose HEAD holds a plan at
# docs/superpowers/plans/p.md with <task-count> `## Task N:` headings.
plan_checkout() {
  local dir="$TMP/$1" count="$2" i
  mkdir -p "$dir/docs/superpowers/plans"
  { printf '# Plan\n\n'
    for ((i = 1; i <= count; i++)); do printf '## Task %d: step %d\n\nDo it.\n\n' "$i" "$i"; done
  } > "$dir/docs/superpowers/plans/p.md"
  git -C "$dir" init -q -b main
  git -C "$dir" add -A
  git -C "$dir" -c user.name=t -c user.email=t@example.invalid commit -q -m plan
  printf '%s' "$dir"
}

# inlined_budget <task-count> — the budget classify-turns.sh gives a GitHub
# issue carrying the same plan inline.
inlined_budget() {
  local count="$1" i body out="$TMP/inlined-$1.out"
  body="$(printf 'the title\n## Implementation Plan\n'
          for ((i = 1; i <= count; i++)); do printf '## Task %d: step %d\n' "$i" "$i"; done)"
  : > "$out"
  env -i HOME="$TMP" PATH="$PATH" ISSUE_NUMBER=7 REPO=contoso/my-repo \
    ISSUE_LABELS='' ISSUE_BODY="$body" GITHUB_OUTPUT="$out" \
    bash "$ROOT/scripts/classify-turns.sh" >/dev/null 2>&1 || true
  sed -n 's/^turns=//p' "$out" | tail -1
}

# classify_in <checkout> <body> [tags] — calls classify_issue with the driver
# sourced, in <checkout>; sets OUT, BUDGET and BODY_UNCHANGED.
BUDGET=''; BODY_UNCHANGED=''
classify_in() {
  local dir="$1" body="$2" tags="${3-}" work
  work="$(mktemp -d "$TMP/classify-XXXXXX")"
  # shellcheck disable=SC2016  # $1/$2/$3 are for the inner bash, not this one
  OUT="$(env -i HOME="$TMP" PATH="$MOCKS:$PATH" \
    ISSUE_NUMBER=7 REPO=MyProject/my-repo ISSUE_BODY="$body" ISSUE_LABELS="$tags" \
    bash -c 'cd "$1" && source "$2"
      WORK_DIR="$3" RUN_ATTEMPT=1
      before="$ISSUE_BODY"
      classify_issue
      printf "budget=%s\nbody_unchanged=%s\n" "$TURNS_BUDGET" \
        "$([[ "$ISSUE_BODY" == "$before" ]] && printf yes || printf no)"' \
    _ "$dir" "$ROOT/scripts/implement-azdo.sh" "$work" 2>&1)" || true
  BUDGET="$(sed -n 's/^budget=//p' <<<"$OUT" | tail -1)"
  BODY_UNCHANGED="$(sed -n 's/^body_unchanged=//p' <<<"$OUT" | tail -1)"
}

POINTER_BODY='Do the thing
<p>Plan: <code>docs/superpowers/plans/p.md</code></p>'

small_repo="$(plan_checkout plan-small 1)"
large_repo="$(plan_checkout plan-large 6)"

classify_in "$small_repo" "$POINTER_BODY"
assert_eq "classify_issue_SizesFromPlanFile: matches the inlined tier" \
  "$(inlined_budget 1)" "$BUDGET"

classify_in "$large_repo" "$POINTER_BODY"
assert_eq "classify_issue_LargePlan: matches the inlined tier" "$(inlined_budget 6)" "$BUDGET"
# A positive control: without this the two cases could both be passing on 120.
assert_eq "classify_issue_LargePlan: a 6-task plan outranks a 1-task one" "1" \
  "$([[ "$(inlined_budget 6)" -gt "$(inlined_budget 1)" ]] && printf 1 || printf 0)"

classify_in "$large_repo" 'Do the thing
<p>No plan here, just <code>scripts/x.sh</code>.</p>'
assert_eq "classify_issue_NoPointer: unplanned default" "120" "$BUDGET"
assert_contains "classify_issue_NoPointer: says why" "(unplanned default: no plan pointer)" "$OUT"

classify_in "$large_repo" 'Do the thing
<p>Plan: <code>docs/superpowers/plans/missing.md</code></p>'
assert_eq "classify_issue_MissingFile: unplanned default" "120" "$BUDGET"
assert_contains "classify_issue_MissingFile: names the path" \
  "(unplanned default: docs/superpowers/plans/missing.md not in checkout)" "$OUT"

# The agent's own uncommitted edits must not resize its budget mid-run.
printf '## Task 1: a\n## Task 2: b\n## Task 3: c\n## Task 4: d\n## Task 5: e\n## Task 6: f\n' \
  > "$small_repo/docs/superpowers/plans/untracked.md"
classify_in "$small_repo" 'Do the thing
<p>Plan: <code>docs/superpowers/plans/untracked.md</code></p>'
assert_eq "classify_issue_UncommittedFileIgnored: unplanned default" "120" "$BUDGET"
assert_contains "classify_issue_UncommittedFileIgnored: names the path" \
  "docs/superpowers/plans/untracked.md not in checkout" "$OUT"

# A traversing pointer is refused before any read, so a plan that really exists
# outside the repository cannot size the run.
mkdir -p "$TMP/outside/plans"
printf '## Task 1: a\n## Task 2: b\n## Task 3: c\n## Task 4: d\n## Task 5: e\n## Task 6: f\n' \
  > "$TMP/outside/plans/p.md"
classify_in "$small_repo" 'Do the thing
<p>Plan: <code>docs/../../outside/plans/p.md</code></p>'
assert_eq "classify_issue_TraversalIgnored: unplanned default" "120" "$BUDGET"
assert_contains "classify_issue_TraversalIgnored: says no pointer" \
  "(unplanned default: no plan pointer)" "$OUT"

classify_in "$large_repo" "$POINTER_BODY" 'turns:50'
assert_eq "classify_issue_TagWins: tag beats the plan file" "50" "$BUDGET"

classify_in "$large_repo" "$POINTER_BODY"
assert_eq "classify_issue_LeavesBodyAlone: ISSUE_BODY untouched" "yes" "$BODY_UNCHANGED"
assert_contains "classify_issue_LeavesBodyAlone: no fallback suffix when sized" \
  "turns : $(inlined_budget 6)" "$OUT"

# A Markdown work item carries the plan inline (#683, ADR-025), exactly like a
# GitHub issue body, so classify-turns.sh can size it as it stands.
inline_body() {
  local count="$1" i
  printf 'the title\n## Implementation Plan\n'
  for ((i = 1; i <= count; i++)); do printf '## Task %d: step %d\n' "$i" "$i"; done
}

classify_in "$small_repo" "$(inline_body 6)"
assert_eq "classify_issue_InlinePlanNoPointer: matches the inlined tier" \
  "$(inlined_budget 6)" "$BUDGET"
assert_not_contains "classify_issue_InlinePlanNoPointer: no fallback suffix" \
  "unplanned default" "$OUT"

# The inline plan wins (#1056): a plan path elsewhere in the body may belong to
# another item. $small_repo's p.md has 1 task, so a pointer win would show.
classify_in "$small_repo" "$(printf '%s\n<p>Plan: <code>docs/superpowers/plans/p.md</code></p>' "$(inline_body 6)")"
assert_eq "classify_issue_InlineWinsOverLaterPointer: sized from the 6 inline tasks" \
  "$(inlined_budget 6)" "$BUDGET"

classify_in "$small_repo" "$(printf 'the title\n## Consequences\nReplaces docs/superpowers/plans/p.md.\n%s' "$(inline_body 6)")"
assert_eq "classify_issue_InlineWinsOverEarlierPointer: sized from the 6 inline tasks" \
  "$(inlined_budget 6)" "$BUDGET"

classify_in "$small_repo" "$(printf 'the title\n## Consequences\nReplaces docs/superpowers/plans/missing.md.\n%s' "$(inline_body 6)")"
assert_eq "classify_issue_InlineIgnoresMissingPointer: sized from the 6 inline tasks" \
  "$(inlined_budget 6)" "$BUDGET"
assert_not_contains "classify_issue_InlineIgnoresMissingPointer: no fallback suffix" \
  "unplanned default" "$OUT"

classify_in "$small_repo" "$(inline_body 6)" 'turns:50'
assert_eq "classify_issue_TagWinsOverInline: tag beats the inline plan" "50" "$BUDGET"

classify_in "$small_repo" 'Do the thing, no plan anywhere'
assert_contains "classify_issue_NeitherKeepsSuffix: suffix stays" \
  "(unplanned default: no plan pointer)" "$OUT"

section "B6: never vote"

# The agent never votes, completes or publishes a PR. Every pattern is a call
# that would; plain `--draft` (opening the PR as a draft) deliberately matches none.
FORBIDDEN_PATTERNS=(
  'set-vote'
  'repos pr reviewer'
  'repos pr update'
  'autoCompleteSetBy'
  '--auto-complete'
  'isDraft'
  '--draft[ =]false'
  '"vote"'
  'pullRequestReviewers'
  '/reviewers'
  '--resource pullRequests( |$)'
  '"status" *: *"completed"'
)
forbidden_regex() { local IFS='|'; printf '%s' "${FORBIDDEN_PATTERNS[*]}"; }
# forbidden_hits <file>... — file:line:text per hit in source files; comment lines are skipped.
forbidden_hits() {
  grep -nHE -e "$(forbidden_regex)" "$@" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true
}
# forbidden_hits_raw <file>... — the same for logs, raw: the az argv log carries
# multi-line --discussion bodies whose lines start with ##.
forbidden_hits_raw() {
  grep -nHE -e "$(forbidden_regex)" "$@" || true
}

canary_file="$TMP/canaries.txt"
cat > "$canary_file" <<'CANARIES'
az repos pr set-vote --id 1 --vote 10
az repos pr reviewer add --id 1 --reviewers me
az repos pr update --id 1 --status completed
{"autoCompleteSetBy": {"id": "x"}}
az repos pr update --id 1 --auto-complete true
{"isDraft": false}
az repos pr create --draft false
{"vote": 10}
az devops invoke --area git --resource pullRequestReviewers
curl -X PUT https://example.invalid/pullRequests/1/reviewers/me
az devops invoke --area git --resource pullRequests --route-parameters id=1
{"status": "completed"}
CANARIES
canary_commented="$TMP/canaries-commented.txt"
sed 's/^/  # /' "$canary_file" > "$canary_commented"
assert_eq "canaries_detected: one hit per pattern" "${#FORBIDDEN_PATTERNS[@]}" "$(forbidden_hits "$canary_file" | grep -c . || true)"
assert_eq "canaries_detected: raw grep agrees" "${#FORBIDDEN_PATTERNS[@]}" "$(forbidden_hits_raw "$canary_file" | grep -c . || true)"
assert_eq "canaries_detected: commented source lines are skipped" "" "$(forbidden_hits "$canary_commented")"
assert_eq "canaries_detected: plain --draft is not a hit" "" "$(printf 'az repos pr create --draft true\n' > "$TMP/draft.txt"; forbidden_hits "$TMP/draft.txt")"

assert_eq "azdo_sources_clean" "" "$(cd "$ROOT" && forbidden_hits \
  scripts/implement-azdo.sh scripts/azdo-self-fix.sh scripts/lib/forge.sh scripts/lib/azdo.sh \
  scripts/review-pr.sh scripts/self-fix-loop.sh scripts/self-fix-pr.sh)"

printf '{}\n' > "$TMP/empty.json"
mkdir -p "$TMP/b6-curl"
: > "$TMP/b6-curl/argv.log"; : > "$TMP/b6-curl/body.log"
run_loop success AI_REVIEW=1 SELF_FIX=1 \
  CLAUDE_MOCK_REVIEWS=review-request-changes.json,review-approve.json \
  CURL_MOCK_FIXTURE="$TMP/empty.json" \
  CURL_MOCK_LOG="$TMP/b6-curl/argv.log" CURL_MOCK_BODY_LOG="$TMP/b6-curl/body.log"
# Positive control: a clean log only means something if the review and fix ran.
assert_eq "e2e_run_never_votes: rc" "0" "$RC"
assert_eq "e2e_run_never_votes: control, two thread POSTs" "2" "$(thread_posts)"
assert_eq "e2e_run_never_votes: control, initial push plus fix push" "1" "$([[ "$(grep -c 'push' "$LOOPDIR/git.log" || true)" -ge 2 ]] && echo 1 || echo 0)"
assert_contains "e2e_run_never_votes: control, verdict comment" "## ai-review verdict" "$AZLOG"
assert_eq "e2e_run_never_votes: no forbidden call in any log" "" "$(forbidden_hits_raw \
  "$LOOPDIR/az.log" "$LOOPDIR/az.stdin" "$TMP/b6-curl/argv.log" "$TMP/b6-curl/body.log" "$LOOPDIR/git.log")"
assert_eq "e2e_run_never_votes: only repos pr create" "" "$(grep -E 'repos pr' <<<"$AZLOG" | grep -v 'repos pr create' || true)"
assert_eq "e2e_run_never_votes: every PR is a draft" "" "$(grep 'repos pr create' <<<"$AZLOG" | grep -v -e '--draft' || true)"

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
