#!/usr/bin/env bash
#
# run-check-default-branch-untouched-tests.sh — Layer-1 tests for
# scripts/check-default-branch-untouched.sh (#743): after the agent, a default
# branch that moved to a commit this run holds fails the job; a foreign push
# only gets a notice. The checkout is agent-written, so its git config must
# neither hide the move nor run a program that sees the token.
#
# No network: remotes are local bare repos.
#
# Usage: tests/run-check-default-branch-untouched-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'
unset GITHUB_OUTPUT GITHUB_ACTIONS GITHUB_SERVER_URL GITHUB_REPOSITORY GITHUB_STEP_SUMMARY \
  GIT_CONFIG_COUNT GH_TOKEN REPO PIPELINE_HARDENED PIPELINE_SERVER_URL PIPELINE_TRUSTED_PATH \
  OPENROUTER_API_KEY
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/check-default-branch-untouched.sh"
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

# fresh_case <name> — $SRV/o/r.git with one commit on main, a depth-1 clone in
# $WORK (the run) and a full one in $HUMAN; $BEFORE is main's sha.
fresh_case() {
  local dir="$T/$1"
  mkdir -p "$dir/srv/o"
  SRV="$dir/srv"; REMOTE="$SRV/o/r.git"; WORK="$dir/work"; HUMAN="$dir/human"
  git init -q --bare -b main "$REMOTE"
  git clone -q "$REMOTE" "$HUMAN" 2>/dev/null
  git -C "$HUMAN" checkout -q -b main 2>/dev/null || true
  git -C "$HUMAN" commit -q --allow-empty -m base
  git -C "$HUMAN" push -q origin main
  git clone -q --depth 1 "file://$REMOTE" "$WORK"
  git -C "$WORK" checkout -q -b ai/issue-1-2
  BEFORE="$(git -C "$REMOTE" rev-parse main)"
}
agent_pushes_main() {
  git -C "$WORK" commit -q --allow-empty -m agent
  git -C "$WORK" push -q --no-verify origin HEAD:main
}
human_pushes_main() {
  git -C "$HUMAN" commit -q --allow-empty -m human
  git -C "$HUMAN" push -q origin main
}
# check [VAR=value ...] — the script in $WORK; stdout and stderr in $T/log, the
# exit code in $T/ec, outputs in $T/out, the step summary in $T/summary.
check() {
  local ec=0
  : > "$T/out"; : > "$T/summary"
  ( cd "$WORK" || exit 99
    env DEFAULT_BRANCH=main DEFAULT_SHA_BEFORE="$BEFORE" PIPELINE_SERVER_URL="file://$SRV" \
      REPO=o/r GITHUB_OUTPUT="$T/out" GITHUB_STEP_SUMMARY="$T/summary" "$@" bash "$SCRIPT"
  ) >"$T/log" 2>&1 || ec=$?
  printf '%s' "$ec" > "$T/ec"
}
ec() { cat "$T/ec"; }
log() { cat "$T/log"; }
result_json() { sed -n 's/^result-json=//p' "$T/out"; }

section "untouched"
fresh_case untouched
check
assert_eq "untouched: exit 0" "0" "$(ec)"
assert_contains "untouched: says so" "$(log)" "default branch untouched"
assert_eq "untouched: no output" "" "$(cat "$T/out")"

section "a foreign concurrent push passes with a notice"
fresh_case foreign
human_pushes_main
check
assert_eq "foreign: exit 0" "0" "$(ec)"
assert_contains "foreign: notice" "$(log)" "::notice::main moved during the run, but not by this run"
assert_eq "foreign: no output" "" "$(cat "$T/out")"

section "a push made by this run fails"
fresh_case own
agent_pushes_main
check RESULT_JSON='{"type":"result","subtype":"success","is_error":false,"num_turns":77,"total_cost_usd":0.95,"duration_ms":9,"result":"done","api_error_status":429,"usage":{"input_tokens":5}}'
now="$(git -C "$REMOTE" rev-parse main)"
assert_eq "own: exit 1" "1" "$(ec)"
assert_contains "own: error annotation" "$(log)" "::error title=Run pushed to the default branch::"
assert_contains "own: names the range" "$(log)" "$BEFORE..$now"
assert_contains "own: step summary caution" "$(cat "$T/summary")" "[!CAUTION]"

section "the evidence for the gate becomes a failed run"
# implement_gate judges the result-json output, not the job's conclusion: with
# the agent's own "success" it would report ai:done and go on to review.
printf '%s' "$(result_json)" > "$T/result.raw"
assert_eq "evidence: is_error" "true" "$(jq -r .is_error "$T/result.raw")"
assert_eq "evidence: cost is kept" "0.95" "$(jq -r .total_cost_usd "$T/result.raw")"
assert_eq "evidence: turns are kept" "77" "$(jq -r .num_turns "$T/result.raw")"
# gate_class — what the gate's own scripts make of the output.
gate_class() {
  RESULT_JSON_FILE="$T/result.raw" OUT_DIR="$T/gate" bash "$ROOT/scripts/import-result-output.sh" > "$T/import"
  RESULT_FILE="$T/gate/claude-result.json" bash "$ROOT/scripts/classify-failure.sh" | sed -n 's/^class=//p'
}
assert_eq "evidence: the gate classifies it as a bug, which is not retried" "bug" "$(gate_class)"
assert_contains "evidence: the gate accepts it" "$(cat "$T/import")" "valid=true"

check RESULT_JSON=''
assert_eq "evidence: without a result the numbers are 0, never null" "0 0 0" \
  "$(result_json | jq -r '"\(.num_turns) \(.total_cost_usd) \(.duration_ms)"')"

for evidence in '' 'not json' '[1]' '{"num_turns":"x"}' '{"num_turns":1}{"num_turns":2}'; do
  check RESULT_JSON="$evidence"
  printf '%s' "$(result_json)" > "$T/result.raw"
  assert_eq "evidence '${evidence}': one output line" "1" "$(grep -c '' "$T/out")"
  # An empty output would let the agent's own evidence through again.
  assert_contains "evidence '${evidence}': the output is never empty" "$(cat "$T/result.raw")" '"is_error":true'
  assert_eq "evidence '${evidence}': still a failed run" "bug" "$(gate_class)"
done

section "the agent's git config cannot hide the move"
fresh_case hide
git clone -q --bare "$REMOTE" "$T/hide/decoy.git"
agent_pushes_main
git -C "$WORK" config remote.origin.url "file://$T/hide/decoy.git"
git -C "$WORK" config "url.file://$T/hide/decoy.git.insteadOf" "file://$REMOTE"
assert_eq "control: the checkout's origin shows the old sha" "$BEFORE" \
  "$(git -C "$WORK" ls-remote origin refs/heads/main | cut -f1)"
check
assert_eq "hide: exit 1" "1" "$(ec)"

section "the agent's git config never sees the token"
fresh_case spy
human_pushes_main
printf '#!/bin/sh\nenv >> "%s"\nexit 1\n' "$T/spy.log" > "$T/spy.sh"; chmod +x "$T/spy.sh"
git -C "$WORK" config remote.origin.url 'git@github.com:o/r.git'
git -C "$WORK" config core.sshCommand "$T/spy.sh"
git -C "$WORK" config core.fsmonitor "$T/spy.sh"
# A promisor remote makes git fetch a missing object on demand: that would run
# the spy, or turn a foreign commit into a local one.
git -C "$WORK" config extensions.partialClone origin
git -C "$WORK" config remote.origin.promisor true
GH_TOKEN=ghs_secret git -C "$WORK" cat-file -e "$(git -C "$REMOTE" rev-parse main)" 2>/dev/null || true
if [[ -s "$T/spy.log" ]]; then pass "control: the plant is live"; else fail "control: the plant is live"; fi
rm -f "$T/spy.log"
check GH_TOKEN=ghs_secret
assert_eq "spy: exit 0" "0" "$(ec)"
if [[ ! -e "$T/spy.log" ]]; then pass "spy: no planted program ran"; else fail "spy: no planted program ran"; fi
if [[ "$(log)" != *ghs_secret* ]]; then pass "spy: the token is not printed"; else fail "spy: the token is not printed"; fi

section "a promisor remote does not turn a foreign push into this run's"
git -C "$WORK" config remote.origin.url "file://$REMOTE"
git -C "$WORK" config --unset core.sshCommand
check
assert_eq "promisor: exit 0" "0" "$(ec)"

section "a missing object store fails closed"
fresh_case noobjects
human_pushes_main
mv "$WORK/.git/objects" "$T/noobjects/elsewhere"
check
assert_eq "noobjects: exit 1" "1" "$(ec)"

section "nothing to compare"
fresh_case skip
check DEFAULT_SHA_BEFORE=
assert_eq "no recorded sha: exit 0" "0" "$(ec)"
assert_contains "no recorded sha: notice" "$(log)" "::notice::"
check PIPELINE_SERVER_URL="file://$T/nowhere"
assert_eq "unreachable remote: exit 0" "0" "$(ec)"
assert_contains "unreachable remote: warns" "$(log)" "::warning"
check DEFAULT_BRANCH=
assert_eq "exit 2 without DEFAULT_BRANCH" "2" "$(ec)"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
