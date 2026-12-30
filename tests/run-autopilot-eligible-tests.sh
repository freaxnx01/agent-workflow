#!/usr/bin/env bash
#
# run-autopilot-eligible-tests.sh — Layer-1 fixture tests for
# scripts/lib/autopilot-eligible.sh (no network, gh mocked). Asserts the
# repo-eligibility gate: ai-review-ai-merge, and #263 (the gate — now passed
# in as an argument, named by the host's autopilot.conf — must have at least
# one completed run).
#
# Usage: tests/run-autopilot-eligible-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIX="$ROOT/tests/fixtures/autopilot"
TMPDIR_T="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_T"' EXIT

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
  if [[ "$actual" == "$expected" ]]; then
    pass "$name"
  else
    fail "$name" "expected: $expected | actual: $actual"
  fi
}

export PATH="$ROOT/tests/mocks:$PATH"
export GH_MOCK_LOG="$TMPDIR_T/gh.log"
: > "$GH_MOCK_LOG"

# shellcheck source=scripts/lib/autopilot-eligible.sh disable=SC1091
source "$ROOT/scripts/lib/autopilot-eligible.sh"

# The gh calls repo_eligible makes, distinguished by these substrings.
#
# ORDER MATTERS: the mock returns the FIRST matching line, and both run queries
# contain `actions/workflows/`. The event=pull_request line must come first or
# it can never be reached — and the pull-request check would silently read the
# branch query's fixture instead of its own.
write_map() {
  local agent_yml="$1" runs="$2" dest="$3"
  local pr_runs="${4:-$FIX/runs-one.json}"
  local protection="${5:-$FIX/protection-required.json}"
  local rules="${6:-$FIX/rules-none.json}"
  {
    printf 'event=pull_request\t%s\n'                      "$pr_runs"
    printf 'contents/.github/workflows/agent.yml\t%s\n'    "$agent_yml"
    printf 'actions/workflows/\t%s\n'                      "$runs"
    printf 'branches/main/protection\t%s\n'                "$protection"
    # Before the `repos/o/r` catch-all: that substring matches the rules URL
    # too, and the mock serves the FIRST match (#512).
    printf 'rules/branches/main\t%s\n'                     "$rules"
    printf 'repos/o/r\t%s\n'                               "$FIX/repo-meta.json"
  } > "$dest"
}

# True when the last call under test consulted the rulesets endpoint. Callers
# truncate $GH_MOCK_LOG first, so the log holds only that call's gh invocations.
rules_called() { grep -q 'rules/branches' "$GH_MOCK_LOG"; }

section "eligible"

write_map "$FIX/agent-yml-good.yml" "$FIX/runs-one.json" "$TMPDIR_T/good.map"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/good.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "all conditions met returns 0" "0" "$rc"
case "$reason" in
  *eligible*) pass "reason says eligible" ;;
  *) fail "reason says eligible" "reason was: $reason" ;;
esac
case "$reason" in
  *ci.yml*) pass "reason names the gate" ;;
  *) fail "reason names the gate" "reason was: $reason" ;;
esac

section "ai-review-ai-merge not set"

write_map "$FIX/agent-yml-no-merge.yml" "$FIX/runs-one.json" "$TMPDIR_T/nomerge.map"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/nomerge.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "ai-review-ai-merge false returns 1" "1" "$rc"
case "$reason" in
  *ai-review-ai-merge*) pass "reason names ai-review-ai-merge" ;;
  *) fail "reason names ai-review-ai-merge" "reason was: $reason" ;;
esac

section "test gate has never run"

write_map "$FIX/agent-yml-good.yml" "$FIX/runs-none.json" "$TMPDIR_T/noruns.map"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/noruns.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "zero completed runs returns 1" "1" "$rc"
case "$reason" in
  *"never completed"*) pass "reason says the gate never ran" ;;
  *) fail "reason says the gate never ran" "reason was: $reason" ;;
esac

section "default branch unreadable"

{
  printf 'contents/.github/workflows/agent.yml\t%s\n' "$FIX/agent-yml-good.yml"
  printf 'actions/workflows/\t%s\n' "$FIX/runs-one.json"
  printf 'repos/o/r\t%s\n' "$FIX/repo-meta-no-branch.json"
} > "$TMPDIR_T/nobranch.map"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/nobranch.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "missing default_branch returns 1" "1" "$rc"
case "$reason" in
  *"could not read the default branch"*) pass "reason says the default branch could not be read" ;;
  *) fail "reason says the default branch could not be read" "reason was: $reason" ;;
esac

section "test gate total_count missing"

write_map "$FIX/agent-yml-good.yml" "$FIX/runs-null.json" "$TMPDIR_T/nullruns.map"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/nullruns.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "missing total_count returns 1" "1" "$rc"
case "$reason" in
  *"not found"*) pass "reason says the gate was not found" ;;
  *) fail "reason says the gate was not found" "reason was: $reason" ;;
esac

section "test gate does not exist (a genuine 404)"

# The stderr signature is what makes this a real absence rather than a `gh`
# outage; without it this case asserted the conflation #381 fixes — see "gate
# runs query unreadable" below.
write_map "$FIX/agent-yml-good.yml" "$FIX/runs-one.json" "$TMPDIR_T/gate404.map"
printf 'actions/workflows/\tHTTP 404: Not Found\n' > "$TMPDIR_T/gate404.fail"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gate404.map" GH_MOCK_FAIL_MAP="$TMPDIR_T/gate404.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "gate 404 returns 1" "1" "$rc"
case "$reason" in
  *"not found"*) pass "reason says the gate was not found" ;;
  *) fail "reason says the gate was not found" "reason was: $reason" ;;
esac

section "no agent.yml at all (a genuine 404)"

printf 'contents/.github/workflows/agent.yml\tHTTP 404: Not Found\n' > "$TMPDIR_T/noyml.fail"
rc=0
reason="$(GH_MOCK_FAIL_MAP="$TMPDIR_T/noyml.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "no agent.yml returns 1" "1" "$rc"
case "$reason" in
  *agent.yml*) pass "reason names the missing agent.yml" ;;
  *) fail "reason names the missing agent.yml" "reason was: $reason" ;;
esac

section "gh outage reading agent.yml (D5 — not the same as a missing file)"

# No stderr on this failure, unlike the 404 above — an opaque `gh` failure
# (outage, auth) must NOT be reported as "no .github/workflows/agent.yml":
# that reads as "this repo isn't onboarded" when the real problem is `gh`
# itself, and sends whoever's debugging at 3am down the wrong path.
printf 'contents/.github/workflows/agent.yml\n' > "$TMPDIR_T/outage.fail"
rc=0
reason="$(GH_MOCK_FAIL_MAP="$TMPDIR_T/outage.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "a gh outage returns 1" "1" "$rc"
case "$reason" in
  *"eligibility check failed"*) pass "reason says the check failed, not that the file is missing" ;;
  *) fail "reason says the check failed, not that the file is missing" "reason was: $reason" ;;
esac
case "$reason" in
  *"no .github/workflows/agent.yml"*)
    fail "an outage is not reported as a missing file" "reason was: $reason" ;;
  *) pass "an outage is not reported as a missing file" ;;
esac

section "gate has never run on a pull request (#381)"

# The condition exists to satisfy #263 — no auto-merge on an unrun gate. A
# workflow_dispatch-only workflow satisfies "has completed a run on the default
# branch" while gating nothing: observed on agent-action-sandbox, whose gate
# file's own header read "Manual only. Not part of the agent pipeline".
write_map "$FIX/agent-yml-good.yml" "$FIX/runs-one.json" "$TMPDIR_T/noprruns.map" \
  "$FIX/runs-none.json"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/noprruns.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "gate with no pull_request runs returns 1" "1" "$rc"
case "$reason" in
  *"pull request"*) pass "reason names the pull request" ;;
  *) fail "reason names the pull request" "reason was: $reason" ;;
esac

section "default branch has no required status checks (#381)"

write_map "$FIX/agent-yml-good.yml" "$FIX/runs-one.json" "$TMPDIR_T/nocontexts.map" \
  "$FIX/runs-one.json" "$FIX/protection-no-contexts.json"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/nocontexts.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "protection with empty contexts returns 1" "1" "$rc"
case "$reason" in
  *"required status checks"*) pass "reason names required status checks" ;;
  *) fail "reason names required status checks" "reason was: $reason" ;;
esac

section "branch protection absent vs unreadable (#381)"

# A genuine 404 means the branch is unprotected. Both refuse — the distinction
# is what the operator reads at 3am. Reporting an outage as "no protection"
# sends them to configure something already configured.
write_map "$FIX/agent-yml-good.yml" "$FIX/runs-one.json" "$TMPDIR_T/prot404.map"
printf 'branches/main/protection\tHTTP 404: Not Found\n' > "$TMPDIR_T/prot404.fail"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/prot404.map" \
          GH_MOCK_FAIL_MAP="$TMPDIR_T/prot404.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "protection 404 returns 1" "1" "$rc"
case "$reason" in
  *"no branch protection"*) pass "404 reads as unprotected" ;;
  *) fail "404 reads as unprotected" "reason was: $reason" ;;
esac

# No stderr message at all — an opaque gh failure, i.e. an outage.
printf 'branches/main/protection\n' > "$TMPDIR_T/protdown.fail"
: > "$GH_MOCK_LOG"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/prot404.map" \
          GH_MOCK_FAIL_MAP="$TMPDIR_T/protdown.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "protection outage returns 1" "1" "$rc"
case "$reason" in
  *"check failed"*) pass "an outage reads as a failed check" ;;
  *) fail "an outage reads as a failed check" "reason was: $reason" ;;
esac
case "$reason" in
  *"no branch protection"*) fail "an outage is not reported as unprotected" "reason was: $reason" ;;
  *) pass "an outage is not reported as unprotected" ;;
esac
if rules_called; then
  fail "a classic outage does not fall through to rulesets"
else
  pass "a classic outage does not fall through to rulesets"
fi

section "gate runs query unreadable is not 'gate not found' (#381)"

# The same conflation, three lines above the one the agent.yml check fixes.
printf 'actions/workflows/\n' > "$TMPDIR_T/runsdown.fail"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/prot404.map" \
          GH_MOCK_FAIL_MAP="$TMPDIR_T/runsdown.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "gate runs outage returns 1" "1" "$rc"
case "$reason" in
  *"check failed"*) pass "a runs outage reads as a failed check" ;;
  *) fail "a runs outage reads as a failed check" "reason was: $reason" ;;
esac
case "$reason" in
  *"not found"*) fail "a runs outage is not reported as 'gate not found'" "reason was: $reason" ;;
  *) pass "a runs outage is not reported as 'gate not found'" ;;
esac

section "pull-request runs query absent vs unreadable (#381)"

# The third gh call deserves the same absent-vs-unreadable pair as the other
# two. The fail-map key matches only this query: the branch-runs URL carries
# no `event=` parameter.
printf 'event=pull_request\n' > "$TMPDIR_T/prrunsdown.fail"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/prot404.map" \
          GH_MOCK_FAIL_MAP="$TMPDIR_T/prrunsdown.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "pull-request runs outage returns 1" "1" "$rc"
case "$reason" in
  *"check failed (gate pull-request runs)"*) pass "a pull-request runs outage reads as a failed check" ;;
  *) fail "a pull-request runs outage reads as a failed check" "reason was: $reason" ;;
esac
case "$reason" in
  *"never run on a pull request"*)
    fail "an outage is not reported as 'never ran on a pull request'" "reason was: $reason" ;;
  *) pass "an outage is not reported as 'never ran on a pull request'" ;;
esac

# A genuine 404 means the gate was deleted between the two run queries.
printf 'event=pull_request\tHTTP 404: Not Found\n' > "$TMPDIR_T/prruns404.fail"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/prot404.map" \
          GH_MOCK_FAIL_MAP="$TMPDIR_T/prruns404.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "pull-request runs 404 returns 1" "1" "$rc"
case "$reason" in
  *"not found"*) pass "404 on the pull-request query reads as a missing gate" ;;
  *) fail "404 on the pull-request query reads as a missing gate" "reason was: $reason" ;;
esac

section "classic protection readable — rules endpoint not consulted (#512)"

# The rulesets endpoint is a fallback for a classic 404, not a second opinion:
# a readable classic rule decides on its own, as it always has.
: > "$GH_MOCK_LOG"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/good.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "classic-only returns 0" "0" "$rc"
if rules_called; then
  fail "classic-only makes no rules call"
else
  pass "classic-only makes no rules call"
fi

# Both sources present: the classic rule still answers, so the reason carries no
# ruleset suffix and the rules endpoint stays untouched.
write_map "$FIX/agent-yml-good.yml" "$FIX/runs-one.json" "$TMPDIR_T/both.map" \
  "$FIX/runs-one.json" "$FIX/protection-required.json" "$FIX/rules-required.json"
: > "$GH_MOCK_LOG"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/both.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "classic plus ruleset returns 0" "0" "$rc"
case "$reason" in
  *"via ruleset"*) fail "classic protection is not credited to the ruleset" "reason was: $reason" ;;
  *) pass "classic protection is not credited to the ruleset" ;;
esac
if rules_called; then
  fail "a readable classic rule makes no rules call"
else
  pass "a readable classic rule makes no rules call"
fi

section "ruleset-only protection (#512)"

# The #512 case: no classic rule, so the classic endpoint 404s, but an active
# ruleset requires a check. That branch IS protected — it must not read as bare.
write_map "$FIX/agent-yml-good.yml" "$FIX/runs-one.json" "$TMPDIR_T/rulesonly.map" \
  "$FIX/runs-one.json" "$FIX/protection-required.json" "$FIX/rules-required.json"
printf 'branches/main/protection\tHTTP 404: Not Found\n' > "$TMPDIR_T/rulesonly.fail"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/rulesonly.map" \
          GH_MOCK_FAIL_MAP="$TMPDIR_T/rulesonly.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "ruleset-only returns 0" "0" "$rc"
case "$reason" in
  *"via ruleset"*) pass "reason names the ruleset as the source" ;;
  *) fail "reason names the ruleset as the source" "reason was: $reason" ;;
esac
# Two rulesets both require `ci`; that is one required check, not two.
case "$reason" in
  *"requires 1 check(s)"*) pass "a context required by two rulesets counts once" ;;
  *) fail "a context required by two rulesets counts once" "reason was: $reason" ;;
esac

section "neither classic nor ruleset protection (#512)"

# An empty rules list is the documented "nothing applies to this branch".
write_map "$FIX/agent-yml-good.yml" "$FIX/runs-one.json" "$TMPDIR_T/neither.map"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/neither.map" \
          GH_MOCK_FAIL_MAP="$TMPDIR_T/rulesonly.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "classic 404 plus no rules returns 1" "1" "$rc"
case "$reason" in
  *"no branch protection"*) pass "neither source reads as unprotected" ;;
  *) fail "neither source reads as unprotected" "reason was: $reason" ;;
esac
case "$reason" in
  *ruleset*) pass "the refusal says the ruleset was looked at too" ;;
  *) fail "the refusal says the ruleset was looked at too" "reason was: $reason" ;;
esac

# Rules exist, but none of them require a status check.
write_map "$FIX/agent-yml-good.yml" "$FIX/runs-one.json" "$TMPDIR_T/otherrules.map" \
  "$FIX/runs-one.json" "$FIX/protection-required.json" "$FIX/rules-other-only.json"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/otherrules.map" \
          GH_MOCK_FAIL_MAP="$TMPDIR_T/rulesonly.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "rules without required_status_checks returns 1" "1" "$rc"
case "$reason" in
  *"no branch protection"*) pass "a pull_request-only ruleset reads as unprotected" ;;
  *) fail "a pull_request-only ruleset reads as unprotected" "reason was: $reason" ;;
esac

section "rules endpoint unreadable (#512)"

# Same absent-vs-unreadable split the other calls get: an outage on the fallback
# must not be reported as "this branch has nothing protecting it".
printf 'branches/main/protection\tHTTP 404: Not Found\nrules/branches\n' \
  > "$TMPDIR_T/rulesdown.fail"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/rulesonly.map" \
          GH_MOCK_FAIL_MAP="$TMPDIR_T/rulesdown.fail" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "rules outage returns 1" "1" "$rc"
case "$reason" in
  *"check failed (rulesets)"*) pass "a rules outage reads as a failed check" ;;
  *) fail "a rules outage reads as a failed check" "reason was: $reason" ;;
esac
case "$reason" in
  *"no branch protection"*) fail "a rules outage is not reported as unprotected" "reason was: $reason" ;;
  *) pass "a rules outage is not reported as unprotected" ;;
esac

section "pipeline App forwarded (#508)"

# eligible cases
for f in agent-yml-app-explicit agent-yml-app-inherit-block; do
  write_map "$FIX/$f.yml" "$FIX/runs-one.json" "$TMPDIR_T/$f.map"
  rc=0
  reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/$f.map" repo_eligible o/r ci.yml)" || rc=$?
  assert_eq "$f is eligible" "0" "$rc"
done

# refused: secrets
for f in agent-yml-no-app agent-yml-app-id-only agent-yml-app-commented; do
  write_map "$FIX/$f.yml" "$FIX/runs-one.json" "$TMPDIR_T/$f.map"
  rc=0
  reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/$f.map" repo_eligible o/r ci.yml)" || rc=$?
  assert_eq "$f returns 1" "1" "$rc"
  assert_eq "$f names the unforwarded secrets" \
    "no pipeline App — checks cannot run unattended (agent.yml does not forward PIPELINE_APP_ID and PIPELINE_APP_PRIVATE_KEY)" "$reason"
done

# refused: allowlist
for f in agent-yml-no-allowlist agent-yml-allowlist-default agent-yml-allowlist-default-block; do
  write_map "$FIX/$f.yml" "$FIX/runs-one.json" "$TMPDIR_T/$f.map"
  rc=0
  reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/$f.map" repo_eligible o/r ci.yml)" || rc=$?
  assert_eq "$f returns 1" "1" "$rc"
  assert_eq "$f names the missing allowlist" \
    "no pipeline App — checks cannot run unattended (agent.yml has no pipeline-author-allowlist naming the App bot)" "$reason"
done

# "Makes no extra gh call" is asserted on the whole call list, not one endpoint:
# a refusal stops after reading agent.yml, and the eligible path makes exactly
# the calls it made before the pipeline-App check existed.
for f in agent-yml-no-app agent-yml-no-allowlist; do
  : > "$GH_MOCK_LOG"
  GH_MOCK_STDOUT_MAP="$TMPDIR_T/$f.map" repo_eligible o/r ci.yml >/dev/null 2>&1 || true
  protection_calls="$(grep -c 'protection' "$GH_MOCK_LOG" || true)"
  assert_eq "$f refusal makes no protection call" "0" "$protection_calls"
  assert_eq "$f refusal makes only the agent.yml call" \
    "repos/o/r/contents/.github/workflows/agent.yml" "$(grep -oE 'repos/o/r[^ ]*' "$GH_MOCK_LOG")"
  assert_eq "$f refusal makes one gh call in total" "1" "$(wc -l < "$GH_MOCK_LOG")"
done

: > "$GH_MOCK_LOG"
rc=0
GH_MOCK_STDOUT_MAP="$TMPDIR_T/agent-yml-app-explicit.map" repo_eligible o/r ci.yml >/dev/null || rc=$?
assert_eq "call-list run is eligible" "0" "$rc"
expected_calls='repos/o/r/contents/.github/workflows/agent.yml
repos/o/r
repos/o/r/actions/workflows/ci.yml/runs?branch=main&status=completed&per_page=1
repos/o/r/actions/workflows/ci.yml/runs?event=pull_request&status=completed&per_page=1
repos/o/r/branches/main/protection'
assert_eq "eligible path makes exactly the pre-existing gh calls" \
  "$expected_calls" "$(grep -oE 'repos/o/r[^ ]*' "$GH_MOCK_LOG")"
assert_eq "eligible path makes five gh calls in total" "5" "$(wc -l < "$GH_MOCK_LOG")"

section "pipeline-author-allowlist parsing (#508)"

# allowlist_verdict <yaml> — "app-bot" or "default-only".
allowlist_verdict() {
  if agent_yml_allowlists_app_bot "$1"; then printf 'app-bot'; else printf 'default-only'; fi
}

assert_eq "inline: both defaults on one line" "default-only" \
  "$(allowlist_verdict '      pipeline-author-allowlist: github-actions[bot] app/github-actions')"
# find-pipeline-pr.sh and check-merge-envelope.sh take one login per LINE of the
# decoded value, so two logins on one line match no author at all.
assert_eq "inline: default plus an App bot on one line" "default-only" \
  "$(allowlist_verdict '      pipeline-author-allowlist: "github-actions[bot] my-app[bot]"')"
assert_eq "inline: App bot only in a trailing comment" "default-only" \
  "$(allowlist_verdict '      pipeline-author-allowlist: github-actions[bot] # my-app[bot]')"
assert_eq "empty value, next key follows" "default-only" \
  "$(allowlist_verdict $'      pipeline-author-allowlist:\n      agent: claude')"
assert_eq "commented-out key" "default-only" \
  "$(allowlist_verdict '      # pipeline-author-allowlist: my-app[bot]')"
assert_eq "block: defaults only, ending at end of file" "default-only" \
  "$(allowlist_verdict $'      pipeline-author-allowlist: |\n        github-actions[bot]\n        app/github-actions')"
assert_eq "block: both defaults on one line" "default-only" \
  "$(allowlist_verdict $'      pipeline-author-allowlist: >\n        github-actions[bot] app/github-actions')"
assert_eq "block: quoted default" "default-only" \
  "$(allowlist_verdict $'      pipeline-author-allowlist: |\n        \'github-actions[bot]\'')"
assert_eq "inline: quoted App bot with a comment" "app-bot" \
  "$(allowlist_verdict "      pipeline-author-allowlist: 'my-app[bot]' # ours")"
assert_eq "inline: the unfilled placeholder" "default-only" \
  "$(allowlist_verdict '      pipeline-author-allowlist: <app-name>[bot]')"
assert_eq "inline: bare spelling of the default" "default-only" \
  "$(allowlist_verdict '      pipeline-author-allowlist: github-actions')"
assert_eq "literal block: default plus an App bot on one line" "default-only" \
  "$(allowlist_verdict $'      pipeline-author-allowlist: |\n        github-actions[bot] my-app[bot]')"
assert_eq "literal block: a # comment is part of the entry" "default-only" \
  "$(allowlist_verdict $'      pipeline-author-allowlist: |\n        my-app[bot] # ours')"
assert_eq "literal block with a chomping indicator" "app-bot" \
  "$(allowlist_verdict $'      pipeline-author-allowlist: |-\n        github-actions[bot]\n        my-app[bot]\n      agent: claude')"
assert_eq "folded block: lines are joined into one entry" "default-only" \
  "$(allowlist_verdict $'      pipeline-author-allowlist: >\n        github-actions[bot]\n        my-app[bot]')"
assert_eq "folded block: a single login" "app-bot" \
  "$(allowlist_verdict $'      pipeline-author-allowlist: >-\n        my-app[bot]\n      agent: claude')"
assert_eq "block: App bot after a blank line" "app-bot" \
  "$(allowlist_verdict $'      pipeline-author-allowlist: |\n        github-actions[bot]\n\n        my-app[bot]')"

section "App secret forwarding (#508)"

# forwards_verdict <yaml> — "yes" or "no".
forwards_verdict() {
  if agent_yml_forwards_app_secrets "$1"; then printf 'yes'; else printf 'no'; fi
}

# shellcheck disable=SC2016  # literal Actions expressions
assert_eq "a non-secrets expression does not count" "no" \
  "$(forwards_verdict $'      PIPELINE_APP_ID: ${{ inputs.app-id }}\n      PIPELINE_APP_PRIVATE_KEY: ${{ secrets.PIPELINE_APP_PRIVATE_KEY }}')"
# shellcheck disable=SC2016  # literal Actions expressions
assert_eq "a differently named repo secret counts" "yes" \
  "$(forwards_verdict $'      PIPELINE_APP_ID: ${{ secrets.MY_ID }}\n      PIPELINE_APP_PRIVATE_KEY: ${{secrets.MY_KEY}}')"

# The `secrets: inherit` pattern also lives in integration-status.sh, which is
# installed and run on its own. Pin the two copies to the same answers.
integration_verdict() {
  (
    # shellcheck source=../scripts/lib/integration-status.sh disable=SC1091
    source "$ROOT/scripts/lib/integration-status.sh"
    if [[ "$(detect_forwarded_secrets "$1")" == '["*"]' ]]; then printf 'yes'; else printf 'no'; fi
  )
}
for spelling in '    secrets: inherit' '    secrets:   inherit  # all' '    # secrets: inherit' \
                '    secrets: inherited' '    secrets: "inherit"'; do
  assert_eq "inherit parity with integration-status.sh: [$spelling]" \
    "$(integration_verdict "$spelling")" "$(forwards_verdict "$spelling")"
done

section "the onboarding stub against the gate (#508)"

# Generated by the shipped build_agent_yml, extracted as in
# run-onboard-stub-tests.sh, so generator and gate cannot disagree unnoticed.
onboard_stub() {
  # shellcheck disable=SC2034  # inputs of the sourced generator
  (
    AGENT=claude MODEL=claude-sonnet-5 REF=v2 RUNNER_LABELS='["ubuntu-latest"]'
    PIPELINE_REPO=freaxnx01/agent-workflow AI_MERGE=true HUMAN_MERGE=false
    # shellcheck disable=SC1090
    source <(sed -n '/^build_agent_yml()/,/^}/p' "$ROOT/scripts/onboard-consumer.sh")
    build_agent_yml
  )
}

onboard_stub > "$TMPDIR_T/onboard.yml"
write_map "$TMPDIR_T/onboard.yml" "$FIX/runs-one.json" "$TMPDIR_T/onboard.map"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/onboard.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "a freshly generated stub is refused" "1" "$rc"
assert_eq "because it does not forward the App secrets" \
  "no pipeline App — checks cannot run unattended (agent.yml does not forward PIPELINE_APP_ID and PIPELINE_APP_PRIVATE_KEY)" "$reason"

# enable_app_block <key>... — uncomments and fills in the named lines of the
# generated App block on stdin, as the operator would.
enable_app_block() {
  local key value script=''
  for key in "$@"; do
    value="\${{ secrets.$key }}"
    [[ "$key" == pipeline-author-allowlist ]] && value='my-app[bot]'
    script+="s/^\\( *\\)# $key: .*/\\1$key: $value/;"
  done
  sed "$script"
}

enable_app_block PIPELINE_APP_ID PIPELINE_APP_PRIVATE_KEY pipeline-author-allowlist \
  < "$TMPDIR_T/onboard.yml" > "$TMPDIR_T/onboard-filled.yml"
write_map "$TMPDIR_T/onboard-filled.yml" "$FIX/runs-one.json" "$TMPDIR_T/onboard-filled.map"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/onboard-filled.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "enabling the whole block makes it eligible" "0" "$rc"

enable_app_block PIPELINE_APP_ID PIPELINE_APP_PRIVATE_KEY \
  < "$TMPDIR_T/onboard.yml" > "$TMPDIR_T/onboard-half.yml"
write_map "$TMPDIR_T/onboard-half.yml" "$FIX/runs-one.json" "$TMPDIR_T/onboard-half.map"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/onboard-half.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "enabling only the secrets is still refused" "1" "$rc"
assert_eq "and names the missing allowlist" \
  "no pipeline App — checks cannot run unattended (agent.yml has no pipeline-author-allowlist naming the App bot)" "$reason"

# detect_forwarded_secrets counts commented lines too, so the block must not
# spell out a secrets expression, or /integration would report the App as wired.
assert_eq "integration-status.sh does not see the App secrets as forwarded" "[]" "$(
  # shellcheck source=../scripts/lib/integration-status.sh disable=SC1091
  source "$ROOT/scripts/lib/integration-status.sh"
  detect_forwarded_secrets "$(cat "$TMPDIR_T/onboard.yml")" | jq -c 'map(select(startswith("PIPELINE_APP")))'
)"

printf '\n%s──────────%s\n' "$C_DIM" "$C_OFF"
printf 'passed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
