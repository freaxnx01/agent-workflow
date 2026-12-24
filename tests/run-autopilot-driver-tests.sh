#!/usr/bin/env bash
#
# run-autopilot-driver-tests.sh — Layer-1 fixture tests for
# scripts/autopilot.sh (no network, gh mocked). Asserts the driver's guards
# (usage, deps, disable flag, run lock), config-driven repo/issue selection,
# and that a dry run writes nothing.
#
# Usage: tests/run-autopilot-driver-tests.sh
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

DRIVER="$ROOT/scripts/autopilot.sh"

export PATH="$ROOT/tests/mocks:$PATH"
export GH_MOCK_LOG="$TMPDIR_T/gh.log"
export AUTOPILOT_CACHE_DIR="$TMPDIR_T/cache"
export AUTOPILOT_DISABLE_FLAG="$TMPDIR_T/disabled"

# The driver refuses to run without GH_TOKEN (#509). A dummy is enough: gh is
# mocked, and the guard checks presence, never validity.
export GH_TOKEN=test-token-not-real

# Never read the real host.conf of the machine running the tests (#824): a
# team or personal host would otherwise change every dispatch assertion.
# Cases that test the billing label point this at their own temp file.
export AGENT_WORKFLOW_HOST_CONF="$TMPDIR_T/no-host.conf"

# Config: one allowlisted repo.
printf 'max_per_run=2\nrepo=o/r:ci.yml\n' > "$TMPDIR_T/ap.conf"

# gh responses: an eligible repo and three enrichable issues.
#
# ORDER MATTERS (#381): repo_eligible makes two run queries and both contain
# `actions/workflows/`, and the mock returns the FIRST matching line — so the
# event=pull_request key must precede it. The branches/<default>/protection key
# must likewise precede the catch-all `repos/o/...` line, or the protection
# request is served repo-meta.json, whose contexts length is 0, and every repo
# is refused with "main has no required status checks".
{
  printf 'contents/.github/workflows/agent.yml\t%s\n' "$FIX/agent-yml-good.yml"
  printf 'event=pull_request\t%s\n' "$FIX/runs-one.json"
  printf 'actions/workflows/\t%s\n' "$FIX/runs-one.json"
  printf 'branches/main/protection\t%s\n' "$FIX/protection-required.json"
  printf 'issue list\t%s\n' "$FIX/issues-mixed.json"
  printf 'repos/o/r\t%s\n' "$FIX/repo-meta.json"
} > "$TMPDIR_T/gh.map"
export GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh.map"

section "usage and dependencies"

rc=0; "$DRIVER" --nonsense >/dev/null 2>&1 || rc=$?
assert_eq "unknown flag is a usage error" "2" "$rc"

rc=0; "$DRIVER" --config "$TMPDIR_T/nope.conf" >/dev/null 2>&1 || rc=$?
assert_eq "unreadable config exits 4" "4" "$rc"

out="$("$DRIVER" --help)"
case "$out" in
  *--dry-run*) pass "help documents --dry-run" ;;
  *) fail "help documents --dry-run" "help was: $out" ;;
esac
# usage() prints a hardcoded line range of this file's own header, so the two
# edges of that range need pinning or the next header edit shifts them
# silently: the last documented exit code proves the range still reaches the
# end of the header, and `set -euo pipefail` (the first line after it) proves
# it stops there instead of leaking code into the help text.
case "$out" in
  *"5  GH_TOKEN is not set"*"Passbolt was unreachable"*)
    pass "help reaches the last exit code (range not truncated)" ;;
  *) fail "help reaches the last exit code (range not truncated)" "help was: $out" ;;
esac
case "$out" in
  *"set -euo pipefail"*) fail "help stops at the header (no code leaked)" "help was: $out" ;;
  *) pass "help stops at the header (no code leaked)" ;;
esac
case "$out" in
  *"enrich_runtime=cli also claude"*) pass "help lists claude under exit 3" ;;
  *) fail "help lists claude under exit 3" "help was: $out" ;;
esac

section "the disable flag"

: > "$AUTOPILOT_DISABLE_FLAG"
: > "$GH_MOCK_LOG"
rc=0; out="$("$DRIVER" --config "$TMPDIR_T/ap.conf" 2>&1)" || rc=$?
assert_eq "disabled exits 0" "0" "$rc"
case "$out" in
  *disabled*) pass "disabled is logged" ;;
  *) fail "disabled is logged" "output was: $out" ;;
esac
assert_eq "disabled makes no gh calls at all" "" "$(cat "$GH_MOCK_LOG")"
rm -f "$AUTOPILOT_DISABLE_FLAG"

section "GH_TOKEN comes from direnv, never a fallback (#509)"

: > "$GH_MOCK_LOG"
rc=0; out="$(env -u GH_TOKEN "$DRIVER" --config "$TMPDIR_T/ap.conf" 2>&1)" || rc=$?
assert_eq "no GH_TOKEN exits 5" "5" "$rc"
case "$out" in
  *"GH_TOKEN is not set"*"direnv exec"*) pass "the error names GH_TOKEN and direnv" ;;
  *) fail "the error names GH_TOKEN and direnv" "output was: $out" ;;
esac
assert_eq "no GH_TOKEN makes no gh calls at all" "" "$(cat "$GH_MOCK_LOG")"

rc=0; GH_TOKEN='' "$DRIVER" --config "$TMPDIR_T/ap.conf" >/dev/null 2>&1 || rc=$?
assert_eq "an empty GH_TOKEN (passbolt unreachable) exits 5" "5" "$rc"

rc=0; env -u GH_TOKEN "$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run >/dev/null 2>&1 || rc=$?
assert_eq "a dry run without GH_TOKEN exits 5 too" "5" "$rc"

: > "$AUTOPILOT_DISABLE_FLAG"
rc=0; out="$(env -u GH_TOKEN "$DRIVER" --config "$TMPDIR_T/ap.conf" 2>&1)" || rc=$?
assert_eq "the kill switch still works without GH_TOKEN (exit 0)" "0" "$rc"
case "$out" in
  *disabled*) pass "the kill switch is logged even without GH_TOKEN" ;;
  *) fail "the kill switch is logged even without GH_TOKEN" "output was: $out" ;;
esac
rm -f "$AUTOPILOT_DISABLE_FLAG"

# A stored gh login must not stand in for the direnv PAT: with GH_TOKEN unset
# the driver refuses even though `gh` (the mock) would answer every call.
rc=0; env -u GH_TOKEN GH_MOCK_AUTH_HOSTS=github.com "$DRIVER" --config "$TMPDIR_T/ap.conf" >/dev/null 2>&1 || rc=$?
assert_eq "an ambient gh login is not a fallback for GH_TOKEN" "5" "$rc"

section "dry run"

: > "$GH_MOCK_LOG"
out="$("$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run)"

case "$out" in
  *"o/r#41"*) pass "names the oldest candidate" ;;
  *) fail "names the oldest candidate" "output was: $out" ;;
esac
case "$out" in
  *would:*) pass "dry-run lines are marked 'would:'" ;;
  *) fail "dry-run lines are marked 'would:'" "output was: $out" ;;
esac
assert_eq "dry run honours the cap" "2" "$(printf '%s\n' "$out" | grep -c 'would:')"
case "$out" in
  *"o/r#50"*) fail "cap excludes the third candidate" "50 appeared" ;;
  *) pass "cap excludes the third candidate" ;;
esac
# Paired positive assertion (Fix 9): a driver that silently produced no
# output at all would also pass the absence check above — confirm the two
# candidates the cap *should* include are actually there.
case "$out" in
  *"o/r#49"*) pass "the cap still includes the second-oldest candidate" ;;
  *) fail "the cap still includes the second-oldest candidate" "output was: $out" ;;
esac

if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "dry run writes no labels" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "dry run writes no labels"
fi
if grep -q 'issue comment' "$GH_MOCK_LOG"; then
  fail "dry run posts no comments" "$(grep 'issue comment' "$GH_MOCK_LOG")"
else
  pass "dry run posts no comments"
fi
# The cache root always exists after any run (acquire_run_lock mkdir -p's it
# to place run.lock) — the real assertion is that the per-repo clone dir was
# never created, i.e. sync_autopilot_clone was never called.
clone_dir="$(AUTOPILOT_CACHE_DIR="$AUTOPILOT_CACHE_DIR" bash -c '. "'"$ROOT"'/scripts/lib/autopilot-clone.sh"; autopilot_clone_dir o/r')"
if [[ -d "$clone_dir" ]]; then
  fail "dry run syncs no clones" "$clone_dir was created"
else
  pass "dry run syncs no clones"
fi

section "--max overrides the config"

out="$("$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run --max 1)"
assert_eq "--max 1 yields one line" "1" "$(printf '%s\n' "$out" | grep -c 'would:')"

section "an ineligible repo is skipped with its reason"

{
  printf 'contents/.github/workflows/agent.yml\t%s\n' "$FIX/agent-yml-no-merge.yml"
  printf 'issue list\t%s\n' "$FIX/issues-mixed.json"
  printf 'repos/o/r\t%s\n' "$FIX/repo-meta.json"
} > "$TMPDIR_T/gh-noeligible.map"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-noeligible.map" "$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run)"
case "$out" in
  *"ai-review-ai-merge"*) pass "logs the eligibility reason verbatim" ;;
  *) fail "logs the eligibility reason verbatim" "output was: $out" ;;
esac
case "$out" in
  *would:*) fail "an ineligible repo yields no candidates" "output was: $out" ;;
  *) pass "an ineligible repo yields no candidates" ;;
esac
# Paired positive assertion (Fix 9): confirm the run actually reached and
# logged the repo-level skip, not merely that it produced no "would:" lines
# (silent, empty output would also pass the absence check above).
case "$out" in
  *"o/r skipped"*) pass "the ineligible repo's skip is actually logged" ;;
  *) fail "the ineligible repo's skip is actually logged" "output was: $out" ;;
esac

section "a candidate query failure is distinct from an eligibility failure (R2)"

# The repo passes repo_eligible (good agent.yml, a completed gate run) but
# `gh issue list` itself fails. Before the fix this outcome and repo_eligible's
# own "eligibility check failed (could not read agent.yml)" reason collapsed
# onto the same phrase; they are unrelated failures and must log distinctly.
{
  printf 'contents/.github/workflows/agent.yml\t%s\n' "$FIX/agent-yml-good.yml"
  printf 'event=pull_request\t%s\n' "$FIX/runs-one.json"
  printf 'actions/workflows/\t%s\n' "$FIX/runs-one.json"
  printf 'branches/main/protection\t%s\n' "$FIX/protection-required.json"
  printf 'repos/o/r\t%s\n' "$FIX/repo-meta.json"
} > "$TMPDIR_T/gh-candfail.map"
printf 'issue list\n' > "$TMPDIR_T/gh-candfail-fail.map"
: > "$GH_MOCK_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-candfail.map" GH_MOCK_FAIL_MAP="$TMPDIR_T/gh-candfail-fail.map" \
  "$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run 2>&1)"
case "$out" in
  *"o/r skipped (candidate query failed)"*)
    pass "a failed candidate query logs its own distinct outcome (R2)" ;;
  *) fail "a failed candidate query logs its own distinct outcome (R2)" "output was: $out" ;;
esac
case "$out" in
  *"eligibility check failed"*)
    fail "the candidate-query outcome does not reuse the eligibility-check phrase (R2)" "output was: $out" ;;
  *) pass "the candidate-query outcome does not reuse the eligibility-check phrase (R2)" ;;
esac
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "a candidate query failure never edits an issue" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "a candidate query failure never edits an issue"
fi

section "the run lock"

# Hold the lock, then confirm a second run stands down instead of piling on.
lock="$AUTOPILOT_CACHE_DIR/run.lock"
mkdir -p "$AUTOPILOT_CACHE_DIR"
exec 8>"$lock"
flock -n 8
rc=0; out="$("$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run 2>&1)" || rc=$?
exec 8>&-
assert_eq "a concurrent run exits 0" "0" "$rc"
case "$out" in
  *"already running"*) pass "a concurrent run says so" ;;
  *) fail "a concurrent run says so" "output was: $out" ;;
esac

section "the log line format"

rm -rf "$AUTOPILOT_CACHE_DIR"
# Capture the full run first, then take its first line — this asserts the
# LOG FORMAT, its actual subject, without piping the driver straight into
# `head -1` and racing its EPIPE/SIGPIPE teardown (that race is covered
# deterministically below, "SIGPIPE re-scoping").
full_out="$("$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run)"
out="$(head -1 <<< "$full_out")"
if [[ "$out" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\  ]]; then
  pass "log lines start with an ISO-8601 UTC timestamp"
else
  fail "log lines start with an ISO-8601 UTC timestamp" "line was: $out"
fi

section "the write path"

# A local origin so sync_autopilot_clone works without network.
mkdir -p "$TMPDIR_T/origins/o"
git init --quiet --bare --initial-branch=main "$TMPDIR_T/origins/o/r.git"
git init --quiet --initial-branch=main "$TMPDIR_T/seed"
git -C "$TMPDIR_T/seed" -c user.email=t@t -c user.name=t commit --quiet --allow-empty -m init
git -C "$TMPDIR_T/seed" remote add origin "$TMPDIR_T/origins/o/r.git"
git -C "$TMPDIR_T/seed" push --quiet origin main
export AUTOPILOT_CLONE_URL_BASE="file://$TMPDIR_T/origins"

# ENRICH_CMD stub: records the issues it was asked for, exits $ENRICH_RC.
cat > "$TMPDIR_T/enrich-stub.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$1" >> "$ENRICH_STUB_LOG"
exit "${ENRICH_RC:-0}"
STUB
chmod +x "$TMPDIR_T/enrich-stub.sh"
export ENRICH_CMD="$TMPDIR_T/enrich-stub.sh"
export ENRICH_STUB_LOG="$TMPDIR_T/enrich.log"

# shellcheck disable=SC2120  # every call site here passes no extra args, by design
run_driver() {
  rm -rf "$AUTOPILOT_CACHE_DIR"
  : > "$GH_MOCK_LOG"
  : > "$ENRICH_STUB_LOG"
  "$DRIVER" --config "$TMPDIR_T/ap.conf" --max 1 "$@" 2>&1
}

# --- the happy path: enrich genuinely completed. /enrich removes
#     needs-enrichment only on a real success (commands/enrich.md), so a
#     genuinely-enriched issue's re-read must show it gone — a fixture that
#     still carries needs-enrichment is exactly the fail-open bug (Fix 1):
#     `claude --print` exiting 0 is not evidence anything was enriched. ---
printf '{"labels":[]}\n' > "$TMPDIR_T/labels-clean.json"
{
  printf 'contents/.github/workflows/agent.yml\t%s\n' "$FIX/agent-yml-good.yml"
  printf 'event=pull_request\t%s\n' "$FIX/runs-one.json"
  printf 'actions/workflows/\t%s\n' "$FIX/runs-one.json"
  printf 'branches/main/protection\t%s\n' "$FIX/protection-required.json"
  printf 'issue list\t%s\n' "$FIX/issues-mixed.json"
  printf 'issue view\t%s\n' "$TMPDIR_T/labels-clean.json"
  printf 'repos/o/r\t%s\n' "$FIX/repo-meta.json"
} > "$TMPDIR_T/gh-clean.map"

out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" run_driver)"
assert_eq "the enrich stub was asked for the oldest issue" "41" "$(cat "$ENRICH_STUB_LOG")"
case "$out" in
  *"o/r#41 enriched"*) pass "a clean enrich logs 'enriched'" ;;
  *) fail "a clean enrich logs 'enriched'" "output was: $out" ;;
esac

edits="$(grep 'issue edit' "$GH_MOCK_LOG" || true)"
assert_eq "exactly one label write" "1" "$(printf '%s\n' "$edits" | grep -c 'issue edit')"
case "$edits" in
  *"--add-label ai-implement,ai-review-ai-merge"*) pass "both labels in one call (#365)" ;;
  *) fail "both labels in one call (#365)" "edits were: $edits" ;;
esac
# Scoped to 'issue edit' lines (not the whole log, #380): ensure-issue-labels.sh
# creates an enrichment-ongoing LABEL as part of bootstrapping the repo's
# label registry, which legitimately puts the substring in the log — the
# thing under test is that the driver's own issue-edit writes never touch it.
if grep -q 'enrichment-ongoing' <<< "$(grep 'issue edit' "$GH_MOCK_LOG")"; then
  fail "the driver never touches enrichment-ongoing on success" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "the driver never touches enrichment-ongoing on success"
fi

# --- #843: the dispatch source marker. /ai-stats cannot tell an autopilot
#     dispatch from a manual one — the label event's actor is the same PAT —
#     so the dispatcher says so itself, in a comment posted BEFORE the label
#     that the collector pairs with the dispatch it precedes. ---
# -A2: the mock logs argv space-joined on one line, but the marker body carries
# its own newlines, so the hidden comment lands two lines below the invocation.
comments="$(grep -A2 'issue comment' "$GH_MOCK_LOG" || true)"
case "$comments" in
  *"dispatched-by: autopilot"*) pass "the dispatch posts an autopilot source marker (#843)" ;;
  *) fail "the dispatch posts an autopilot source marker (#843)" "comments were: $comments" ;;
esac
marker_line="$(grep -n 'dispatched-by: autopilot' "$GH_MOCK_LOG" | head -1 | cut -d: -f1 || true)"
label_line="$(grep -n -- '--add-label ai-implement' "$GH_MOCK_LOG" | head -1 | cut -d: -f1 || true)"
if [[ -n "$marker_line" && -n "$label_line" ]] && (( marker_line < label_line )); then
  pass "the marker comment precedes the dispatch labels"
else
  fail "the marker comment precedes the dispatch labels" "marker@$marker_line label@$label_line"
fi

# --- #843: the marker is best-effort. A missing statistic is cheaper than a
#     stalled lane, so a failed comment is logged and the dispatch goes ahead
#     — unlike the dispatch-label call, which escalates to needs-human. ---
printf 'issue comment\n' > "$TMPDIR_T/gh-marker-fail.map"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" GH_MOCK_FAIL_MAP="$TMPDIR_T/gh-marker-fail.map" run_driver)"
case "$out" in
  *"o/r#41 enriched"*) pass "a failed marker comment still dispatches (#843)" ;;
  *) fail "a failed marker comment still dispatches (#843)" "output was: $out" ;;
esac
if grep -q -- '--add-label ai-implement,ai-review-ai-merge' "$GH_MOCK_LOG"; then
  pass "a failed marker comment still writes the dispatch labels (#843)"
else
  fail "a failed marker comment still writes the dispatch labels (#843)" \
    "$(grep 'issue edit' "$GH_MOCK_LOG" || true)"
fi
case "$out" in
  *"marker comment failed"*) pass "a failed marker comment is logged (#843)" ;;
  *) fail "a failed marker comment is logged (#843)" "output was: $out" ;;
esac

# --- Fix 1: rc==0 from the nested session is NOT evidence of enrichment. A
#     session that answered as prose, hit a tool denial, or no-op'd still
#     exits 0 — but never removed needs-enrichment. The driver must refuse to
#     dispatch on this positive-evidence check, not just on the absence of
#     needs-human. ---
#     Since #458 it also escalates: the state is exactly what a session that
#     stopped on an error (or whose own needs-human write failed) leaves
#     behind, and skipping it left enrichment-ongoing set with no human told.
printf '{"labels":[{"name":"needs-enrichment"}]}\n' > "$TMPDIR_T/labels-not-enriched.json"
{
  printf 'contents/.github/workflows/agent.yml\t%s\n' "$FIX/agent-yml-good.yml"
  printf 'event=pull_request\t%s\n' "$FIX/runs-one.json"
  printf 'actions/workflows/\t%s\n' "$FIX/runs-one.json"
  printf 'branches/main/protection\t%s\n' "$FIX/protection-required.json"
  printf 'issue list\t%s\n' "$FIX/issues-mixed.json"
  printf 'issue view\t%s\n' "$TMPDIR_T/labels-not-enriched.json"
  printf 'repos/o/r\t%s\n' "$FIX/repo-meta.json"
} > "$TMPDIR_T/gh-not-enriched.map"

out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-not-enriched.map" run_driver)"
case "$out" in
  *"o/r#41 failed (enrich did not complete)"*)
    pass "rc==0 with needs-enrichment still present is logged as a failure (#458)" ;;
  *) fail "rc==0 with needs-enrichment still present is logged as a failure (#458)" "output was: $out" ;;
esac
edits="$(grep 'issue edit' "$GH_MOCK_LOG" || true)"
assert_eq "an incomplete enrich escalates in a single call (#458)" "1" \
  "$(printf '%s\n' "$edits" | grep -c 'issue edit')"
case "$edits" in
  *"--add-label needs-human"*"--remove-label enrichment-ongoing"*)
    pass "an incomplete enrich adds needs-human and releases the lock (#458)" ;;
  *) fail "an incomplete enrich adds needs-human and releases the lock (#458)" "edits were: $edits" ;;
esac
if grep -q 'ai-implement' <<< "$edits"; then
  fail "an incomplete enrich dispatches nothing (Fix 1)" "$edits"
else
  pass "an incomplete enrich dispatches nothing (Fix 1)"
fi

# --- #458: the same incomplete enrich, and the escalation write fails too.
#     Must be called out distinctly, and still never dispatch. ---
printf 'issue edit\n' > "$TMPDIR_T/gh-fail-edit-458.map"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-not-enriched.map" \
  GH_MOCK_FAIL_MAP="$TMPDIR_T/gh-fail-edit-458.map" GH_RETRY_MAX=1 run_driver)"
case "$out" in
  *"failed (enrich did not complete); ESCALATION FAILED: needs-human not applied, enrichment-ongoing may still be set"*)
    pass "a failed escalation of an incomplete enrich is called out (#458)" ;;
  *) fail "a failed escalation of an incomplete enrich is called out (#458)" "output was: $out" ;;
esac
if grep -q 'ai-implement' <<< "$(grep 'issue edit' "$GH_MOCK_LOG")"; then
  fail "a failed escalation of an incomplete enrich dispatches nothing (#458)" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "a failed escalation of an incomplete enrich dispatches nothing (#458)"
fi

# --- #458 amendment: the session stood down because ANOTHER session holds the
#     lock (Step 1.5 / lost race at 2.5). Same labels as an incomplete enrich,
#     plus enrichment-ongoing. The driver must not touch someone else's lock. ---
printf '{"labels":[{"name":"needs-enrichment"},{"name":"enrichment-ongoing"}]}\n' > "$TMPDIR_T/labels-held-lock.json"
sed "s#labels-not-enriched.json#labels-held-lock.json#" "$TMPDIR_T/gh-not-enriched.map" > "$TMPDIR_T/gh-held-lock.map"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-held-lock.map" run_driver)"
case "$out" in
  *"o/r#41 skipped (enrichment-ongoing still set — may be another session's lock)"*)
    pass "an incomplete enrich with the lock still set is skipped, not escalated (#458)" ;;
  *) fail "an incomplete enrich with the lock still set is skipped, not escalated (#458)" "output was: $out" ;;
esac
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "a held lock is never released by the driver (#458)" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "a held lock is never released by the driver (#458)"
fi

# --- Fix 3: a human parks the issue while the (up to 30-minute) nested
#     session is still running. The post-enrich re-read must catch it. ---
printf '{"labels":[{"name":"parked"}]}\n' > "$TMPDIR_T/labels-parked.json"
{
  printf 'contents/.github/workflows/agent.yml\t%s\n' "$FIX/agent-yml-good.yml"
  printf 'event=pull_request\t%s\n' "$FIX/runs-one.json"
  printf 'actions/workflows/\t%s\n' "$FIX/runs-one.json"
  printf 'branches/main/protection\t%s\n' "$FIX/protection-required.json"
  printf 'issue list\t%s\n' "$FIX/issues-mixed.json"
  printf 'issue view\t%s\n' "$TMPDIR_T/labels-parked.json"
  printf 'repos/o/r\t%s\n' "$FIX/repo-meta.json"
} > "$TMPDIR_T/gh-parked.map"

out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-parked.map" run_driver)"
case "$out" in
  *"skipped (parked during enrich — not dispatching)"*)
    pass "a parked-during-enrich issue refuses to dispatch (Fix 3)" ;;
  *) fail "a parked-during-enrich issue refuses to dispatch (Fix 3)" "output was: $out" ;;
esac
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "a parked-during-enrich issue dispatches nothing (Fix 3)" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "a parked-during-enrich issue dispatches nothing (Fix 3)"
fi

# --- Fix 2: the dispatch write itself fails (even after with_backoff's
#     retries). Left alone, the issue is fully enriched (needs-enrichment
#     already gone) with no needs-human and no dispatch labels — invisible to
#     both the lane and a human. Must escalate to needs-human instead. ---
printf '%s\n' '--add-label ai-implement' > "$TMPDIR_T/gh-fail-dispatch.map"
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" GH_MOCK_FAIL_MAP="$TMPDIR_T/gh-fail-dispatch.map" \
  GH_RETRY_MAX=1 run_driver)"
case "$out" in
  *"failed (dispatch labels not applied); escalated to needs-human"*)
    pass "a failed dispatch write escalates to needs-human (Fix 2)" ;;
  *) fail "a failed dispatch write escalates to needs-human (Fix 2)" "output was: $out" ;;
esac
edits="$(grep 'issue edit' "$GH_MOCK_LOG" || true)"
case "$edits" in
  *"--add-label needs-human"*) pass "the escalation write is visible in the gh log (Fix 2)" ;;
  *) fail "the escalation write is visible in the gh log (Fix 2)" "edits were: $edits" ;;
esac

# --- needs-human: the enrich session labelled it itself ---
printf '{"labels":[{"name":"needs-enrichment"},{"name":"needs-human"}]}\n' > "$TMPDIR_T/labels-human.json"
{
  printf 'contents/.github/workflows/agent.yml\t%s\n' "$FIX/agent-yml-good.yml"
  printf 'event=pull_request\t%s\n' "$FIX/runs-one.json"
  printf 'actions/workflows/\t%s\n' "$FIX/runs-one.json"
  printf 'branches/main/protection\t%s\n' "$FIX/protection-required.json"
  printf 'issue list\t%s\n' "$FIX/issues-mixed.json"
  printf 'issue view\t%s\n' "$TMPDIR_T/labels-human.json"
  printf 'repos/o/r\t%s\n' "$FIX/repo-meta.json"
} > "$TMPDIR_T/gh-human.map"

out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-human.map" run_driver)"
case "$out" in
  *"o/r#41 needs-human"*) pass "needs-human is logged" ;;
  *) fail "needs-human is logged" "output was: $out" ;;
esac
# Scoped to 'issue edit' lines (not the whole log, #380): ensure-issue-labels.sh
# creates the ai-implement LABEL as part of bootstrapping the repo's label
# registry, which legitimately puts the substring in the log.
if grep -q 'ai-implement' <<< "$(grep 'issue edit' "$GH_MOCK_LOG")"; then
  fail "needs-human withholds ai-implement" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "needs-human withholds ai-implement"
fi

# --- a failed enrich session ---
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" ENRICH_RC=7 run_driver)"
case "$out" in
  *"failed (enrich exited 7)"*) pass "a failed session is logged with its status" ;;
  *) fail "a failed session is logged with its status" "output was: $out" ;;
esac
edits="$(grep 'issue edit' "$GH_MOCK_LOG" || true)"
case "$edits" in
  *"--add-label needs-human"*) pass "a failed session escalates to needs-human" ;;
  *) fail "a failed session escalates to needs-human" "edits were: $edits" ;;
esac
case "$edits" in
  *"--remove-label enrichment-ongoing"*) pass "a failed session releases the lock" ;;
  *) fail "a failed session releases the lock" "edits were: $edits" ;;
esac
assert_eq "the failure escalation is a single call" "1" "$(printf '%s\n' "$edits" | grep -c 'issue edit')"
# Scoped to $edits (already filtered to 'issue edit' lines, #380): the
# ai-implement LABEL created by ensure-issue-labels.sh's bootstrap
# legitimately puts the substring elsewhere in the raw log.
if grep -q 'ai-implement' <<< "$edits"; then
  fail "a failed session withholds ai-implement" "$edits"
else
  pass "a failed session withholds ai-implement"
fi

# --- a timeout, which is exit 124 from `timeout` ---
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" ENRICH_RC=124 run_driver)"
case "$out" in
  *"timed out"*) pass "a timeout is logged as a timeout, not a bare exit code" ;;
  *) fail "a timeout is logged as a timeout, not a bare exit code" "output was: $out" ;;
esac

section "ensure-issue-labels wiring (#380)"

# --- 1. --dry-run makes NO `gh label create` call at all. A dry run that
#     mutates the target repo is a defect (issue #380, non-negotiable). ---
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"
"$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run >/dev/null 2>&1
if grep -q 'label create' "$GH_MOCK_LOG"; then
  fail "a dry run creates no labels (#380)" "$(grep 'label create' "$GH_MOCK_LOG")"
else
  pass "a dry run creates no labels (#380)"
fi

# --- 2. a real run ensures labels before the first dispatch write, in log
#     order — not just "both happened somewhere in the run". ---
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" run_driver >/dev/null 2>&1
label_line="$(grep -n 'label create ai-implement --repo o/r' "$GH_MOCK_LOG" | head -1 | cut -d: -f1)" || true
edit_line="$(grep -n 'issue edit' "$GH_MOCK_LOG" | head -1 | cut -d: -f1)" || true
if [[ -n "$label_line" && -n "$edit_line" ]] && (( label_line < edit_line )); then
  pass "labels are ensured before the first dispatch write (#380)"
else
  fail "labels are ensured before the first dispatch write (#380)" \
    "label_line=${label_line:-<missing>} edit_line=${edit_line:-<missing>}"
fi

# --- 3. a label-ensure failure skips the repo with its own outcome, and
#     never reaches the (paid) enrich session or a dispatch write. Forced by
#     sourcing the driver and stubbing ensure_repo_labels, which pins the
#     driver's handling of a non-zero return on its own. Test 4 below proves
#     the real script produces one (#383). ---
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" bash -c '
  set -euo pipefail
  source "'"$DRIVER"'"
  ensure_repo_labels() { return 1; }
  main --config "'"$TMPDIR_T"'/ap.conf" --max 1
' 2>&1)"
case "$out" in
  *"o/r skipped (label ensure failed)"*)
    pass "a label-ensure failure logs its own distinct outcome (#380)" ;;
  *) fail "a label-ensure failure logs its own distinct outcome (#380)" "output was: $out" ;;
esac
assert_eq "a label-ensure failure never runs the (paid) enrich session (#380)" "" "$(cat "$ENRICH_STUB_LOG")"
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "a label-ensure failure dispatches nothing (#380)" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "a label-ensure failure dispatches nothing (#380)"
fi

# --- 4. the REAL ensure-issue-labels.sh, one label failing with a 403 (#383).
#     Before #383 create() reported every failure as `present:` and exited 0,
#     so this exact case enriched the issue and then failed the dispatch. ---
printf 'label create needs-human\tHTTP 403: Resource not accessible by integration\n' \
  > "$TMPDIR_T/gh-fail-label-383.map"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" \
  GH_MOCK_FAIL_MAP="$TMPDIR_T/gh-fail-label-383.map" run_driver)"
case "$out" in
  *"o/r skipped (label ensure failed)"*)
    pass "a genuine per-label failure trips the pre-dispatch guard (#383)" ;;
  *) fail "a genuine per-label failure trips the pre-dispatch guard (#383)" "output was: $out" ;;
esac
assert_eq "a per-label failure never runs the (paid) enrich session (#383)" "" "$(cat "$ENRICH_STUB_LOG")"
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "a per-label failure dispatches nothing (#383)" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "a per-label failure dispatches nothing (#383)"
fi

# --- a clone that cannot be synced ---
printf 'max_per_run=1\nrepo=o/missing:ci.yml\n' > "$TMPDIR_T/ap-missing.conf"
{
  printf 'contents/.github/workflows/agent.yml\t%s\n' "$FIX/agent-yml-good.yml"
  printf 'event=pull_request\t%s\n' "$FIX/runs-one.json"
  printf 'actions/workflows/\t%s\n' "$FIX/runs-one.json"
  printf 'branches/main/protection\t%s\n' "$FIX/protection-required.json"
  printf 'issue list\t%s\n' "$FIX/issues-mixed.json"
  printf 'repos/o/missing\t%s\n' "$FIX/repo-meta.json"
} > "$TMPDIR_T/gh-missing.map"
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-missing.map" "$DRIVER" --config "$TMPDIR_T/ap-missing.conf" --max 1 2>&1)"
case "$out" in
  *"failed (clone sync)"*) pass "a clone-sync failure is logged" ;;
  *) fail "a clone-sync failure is logged" "output was: $out" ;;
esac
assert_eq "a clone-sync failure runs no enrich" "" "$(cat "$ENRICH_STUB_LOG")"
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "a clone-sync failure touches no labels" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "a clone-sync failure touches no labels"
fi

section "non-allowlisted repos are never touched (Fix 10 / R1 safety coverage)"

# The allowlist is the one gate that cannot be flipped from inside a consumer
# repo (docs/AUTOPILOT.md). $TMPDIR_T/ap.conf allowlists exactly one repo,
# o/r. Asserting the log lacks a specific, otherwise-unreachable name (e.g.
# "o/shadow", which appears in no fixture, no config and no mock) is vacuous
# — no driver behaviour could ever make that string appear, so the assertion
# can never fail. Instead extract every repo-identifying token the log
# ACTUALLY contains — each `--repo <x>` value (issue list/view/edit) and each
# `repos/<owner>/<name>` API path segment (the three `gh api` calls) — and
# assert every single one names the allowlisted repo. A driver that iterated
# any other repo at all, whatever its name, fails this.
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"
"$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run >/dev/null 2>&1

repo_tokens="$(
  {
    grep -oE -- '--repo [^ ]+' "$GH_MOCK_LOG" | awk '{print $2}'
    grep -oE 'repos/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+' "$GH_MOCK_LOG" | sed 's#^repos/##'
  } | sort -u
)"

if [[ -n "$repo_tokens" ]]; then
  pass "the run actually named at least one repo (the check has teeth)"
else
  fail "the run actually named at least one repo (the check has teeth)" "GH_MOCK_LOG had no repo tokens at all"
fi

bad_tokens="$(printf '%s\n' "$repo_tokens" | grep -v '^o/r$' || true)"
if [[ -z "$bad_tokens" ]]; then
  pass "every repo token in the log is the allowlisted repo"
else
  fail "every repo token in the log is the allowlisted repo" "unexpected repos: $bad_tokens"
fi

if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "a dry run touching only the allowlist writes nothing" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "a dry run touching only the allowlist writes nothing"
fi

section "default-closed on an unexpected label state (Fix 5)"

# issue_label_state's own contract guarantees 0/1/2, but the safety-critical
# dispatch gate must never assume "a state I don't recognize == proceed":
# stub the helper to return an unmodeled state and confirm the driver refuses
# via the catch-all arm rather than falling through into a dispatch. This
# calls process_issue directly (sourcing the driver rather than exec'ing it)
# because no real gh response can produce a fourth state — issue_label_state
# itself guarantees only 0/1/2, so this is the only way to exercise the
# catch-all arm at all.
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(bash -c '
  set -euo pipefail
  source "'"$DRIVER"'"
  issue_label_state() { return 3; }
  AUTOPILOT_ENRICH_TIMEOUT=5
  DRY_RUN=0
  process_issue o/r 41
' 2>&1)"
case "$out" in
  *"could not read labels"*) pass "an unexpected label state refuses to dispatch" ;;
  *) fail "an unexpected label state refuses to dispatch" "output was: $out" ;;
esac
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "an unexpected label state dispatches nothing" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "an unexpected label state dispatches nothing"
fi

section "fail-closed on an unreadable label state (Critical 1)"

# `gh issue view` (the needs-human re-read after a clean enrich) fails. The
# driver must NOT fall through and dispatch — that would send an issue the
# enrich session flagged needs-human straight into unattended auto-merge.
printf 'issue view\n' > "$TMPDIR_T/gh-fail-view.map"
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" GH_MOCK_FAIL_MAP="$TMPDIR_T/gh-fail-view.map" run_driver)"
case "$out" in
  *"could not read labels"*) pass "an unreadable label state is logged distinctly" ;;
  *) fail "an unreadable label state is logged distinctly" "output was: $out" ;;
esac
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "an unreadable label state dispatches nothing" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "an unreadable label state dispatches nothing"
fi

section "the escalation write failure is visible (Critical 2)"

# The enrich session fails AND the escalating `gh issue edit` also fails. The
# log line must say so distinctly from an ordinary "failed (enrich exited N)"
# line — an operator reading journald needs to see that needs-human was NOT
# applied and enrichment-ongoing may still be set (the issue can silently drop
# out of the lane otherwise).
printf 'issue edit\n' > "$TMPDIR_T/gh-fail-edit.map"
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" GH_MOCK_FAIL_MAP="$TMPDIR_T/gh-fail-edit.map" \
  GH_RETRY_MAX=1 ENRICH_RC=7 run_driver)"
case "$out" in
  *"ESCALATION FAILED"*) pass "a failed escalation write is called out distinctly" ;;
  *) fail "a failed escalation write is called out distinctly" "output was: $out" ;;
esac
case "$out" in
  *"needs-human not applied"*"enrichment-ongoing may still be set"*)
    pass "the log names both consequences" ;;
  *) fail "the log names both consequences" "output was: $out" ;;
esac

section "the accept-low policy reaches the nested enrich (#550)"

cat > "$TMPDIR_T/enrich-env-stub.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s %s\n' "$1" "${ENRICH_ACCEPT_LOW:-unset}" >> "$ENRICH_ENV_LOG"
exit 0
STUB
chmod +x "$TMPDIR_T/enrich-env-stub.sh"
export ENRICH_ENV_LOG="$TMPDIR_T/enrich-env.log"

printf 'max_per_run=1\nrepo=o/r:ci.yml\naccept_low=o/r\n' > "$TMPDIR_T/ap-low.conf"

rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_ENV_LOG"
GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" ENRICH_CMD="$TMPDIR_T/enrich-env-stub.sh" \
  "$DRIVER" --config "$TMPDIR_T/ap-low.conf" >/dev/null 2>&1
assert_eq "an accept_low repo runs enrich with ENRICH_ACCEPT_LOW=1" "41 1" "$(cat "$ENRICH_ENV_LOG")"

rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_ENV_LOG"
GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" ENRICH_CMD="$TMPDIR_T/enrich-env-stub.sh" \
  "$DRIVER" --config "$TMPDIR_T/ap.conf" --max 1 >/dev/null 2>&1
assert_eq "a repo without accept_low runs enrich with ENRICH_ACCEPT_LOW=0" "41 0" "$(cat "$ENRICH_ENV_LOG")"

out="$("$DRIVER" --config "$TMPDIR_T/ap-low.conf" --dry-run 2>&1)"
case "$out" in
  *"would: enrich headless --accept-low, then dispatch"*) pass "the dry run names the policy" ;;
  *) fail "the dry run names the policy" "output was: $out" ;;
esac
out="$("$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run --max 1 2>&1)"
case "$out" in
  *"--accept-low"*) fail "a strict repo's dry run does not mention the policy" "output was: $out" ;;
  *) pass "a strict repo's dry run does not mention the policy" ;;
esac

section "SIGPIPE re-scoping: partial-but-mutating runs must not report success"

# Deterministic SIGPIPE, no scheduling involved: fd 3 is wired to a pipe whose
# read end belongs to a process-substitution subshell running `:`. We `wait`
# for that subshell by its PID before writing a single byte, so the read end
# is already closed before the driver's first write attempt — every run here
# gets a real, reproducible SIGPIPE on its very first byte of output, not a
# maybe-it-lands-maybe-it-doesn't race against a real reader.
run_with_dead_stdout() {
  local rc
  exec 3> >(:)
  wait "$!" 2>/dev/null || true
  "$@" >&3 2>&1
  rc=$?
  exec 3>&-
  return "$rc"
}

# --- nothing written yet: a dry run never mutates, so its first (and only,
#     --max 1) log write is the one that eats the SIGPIPE. Must exit 0. ---
rc=0
run_with_dead_stdout "$DRIVER" --config "$TMPDIR_T/ap.conf" --max 1 --dry-run || rc=$?
assert_eq "SIGPIPE before any write exits 0" "0" "$rc"

# --- something already written: the clean-enrich run's ONLY stdout line is
#     its final 'enriched' log line, emitted strictly after the dispatch
#     gh issue edit already landed — so this SIGPIPE always lands post-write.
#     Must exit non-zero: a truncated run that already mutated an issue is not
#     a success. ---
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
rc=0
GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" \
  run_with_dead_stdout "$DRIVER" --config "$TMPDIR_T/ap.conf" --max 1 || rc=$?
assert_eq "the issue edit before the SIGPIPE really landed" "1" \
  "$(grep -c 'issue edit' "$GH_MOCK_LOG")"
# Fix 9: exactly 1, the documented exit code — not merely "non-zero". Bash's
# default death-by-signal exit is 141 (128+13); asserting only "non-zero"
# would still pass if the whole AUTOPILOT_WROTE/trap mechanism were deleted
# and the process just died by the raw signal instead of the trap's `exit 1`.
assert_eq "SIGPIPE after a write exits exactly 1" "1" "$rc"

section "enrich-only repos (#737)"

printf 'max_per_run=1\nenrich=o/r\n' > "$TMPDIR_T/ap-enrich.conf"

# --- the merge gates are skipped, not passed: this map would FAIL every one of
#     them (agent.yml without ai-review-ai-merge, no protection key at all), so
#     reaching the enrich stub alone does not prove much — the mock log must
#     also show no gate query was ever made. ---
{
  printf 'contents/.github/workflows/agent.yml\t%s\n' "$FIX/agent-yml-no-merge.yml"
  printf 'issue list\t%s\n' "$FIX/issues-mixed.json"
  printf 'issue view\t%s\n' "$TMPDIR_T/labels-clean.json"
  printf 'repos/o/r\t%s\n' "$FIX/repo-meta.json"
} > "$TMPDIR_T/gh-enrich-nogates.map"
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-enrich-nogates.map" \
  "$DRIVER" --config "$TMPDIR_T/ap-enrich.conf" 2>&1)"
assert_eq "an enrich-only repo still reaches the enrich stub" "41" "$(cat "$ENRICH_STUB_LOG")"
gate_calls="$(grep -E 'agent\.yml|actions/workflows|protection' "$GH_MOCK_LOG" || true)"
assert_eq "an enrich-only repo makes no merge-gate query" "" "$gate_calls"

# --- a clean enrich: no dispatch write at all ---
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" \
  "$DRIVER" --config "$TMPDIR_T/ap-enrich.conf" 2>&1)"
assert_eq "a clean enrich-only run writes no issue labels" "0" "$(grep -c 'issue edit' "$GH_MOCK_LOG" || true)"
case "$out" in
  *"o/r#41 enriched (enrich-only, not dispatched)"*) pass "a clean enrich-only run logs 'not dispatched'" ;;
  *) fail "a clean enrich-only run logs 'not dispatched'" "output was: $out" ;;
esac

# --- the dry run says what it would and would not do ---
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" \
  "$DRIVER" --config "$TMPDIR_T/ap-enrich.conf" --dry-run 2>&1)"
case "$out" in
  *"would: enrich headless (enrich-only)"*) pass "the dry run names enrich-only" ;;
  *) fail "the dry run names enrich-only" "output was: $out" ;;
esac
case "$out" in
  *"then dispatch"*) fail "the dry run does not promise a dispatch" "output was: $out" ;;
  *) pass "the dry run does not promise a dispatch" ;;
esac

# --- parity: the escalation path is shared code ---
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" ENRICH_RC=7 \
  "$DRIVER" --config "$TMPDIR_T/ap-enrich.conf" 2>&1)"
edits="$(grep 'issue edit' "$GH_MOCK_LOG" || true)"
assert_eq "a failed enrich-only session escalates in one call" "1" "$(grep -c 'issue edit' <<< "$edits" || true)"
case "$edits" in
  *"--add-label needs-human"*) pass "a failed enrich-only session gets needs-human" ;;
  *) fail "a failed enrich-only session gets needs-human" "edits were: $edits" ;;
esac

# --- a repo listed both ways is a config error ---
printf 'repo=o/r:ci.yml\nenrich=o/r\n' > "$TMPDIR_T/ap-both.conf"
rc=0; "$DRIVER" --config "$TMPDIR_T/ap-both.conf" --dry-run >/dev/null 2>&1 || rc=$?
assert_eq "a repo listed as both repo= and enrich= exits 4" "4" "$rc"

section "the SDK runtime (#758)"

printf 'max_per_run=2\nenrich_runtime=sdk\nrepo=o/r:ci.yml\n' > "$TMPDIR_T/ap-sdk.conf"
mkdir -p "$TMPDIR_T/sdk-empty" "$TMPDIR_T/sdk-ok/node_modules/@anthropic-ai/claude-agent-sdk"

rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"
rc=0; out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" env -u ENRICH_CMD -u AUTOPILOT_ANTHROPIC_API_KEY \
  AUTOPILOT_SDK_RUNNER_DIR="$TMPDIR_T/sdk-ok" "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" 2>&1)" || rc=$?
assert_eq "sdk without the key exits 4" "4" "$rc"
case "$out" in
  *AUTOPILOT_ANTHROPIC_API_KEY*) pass "the error names the key variable" ;;
  *) fail "the error names the key variable" "output was: $out" ;;
esac
if grep -q 'issue edit' "$GH_MOCK_LOG"; then fail "no issue write without the key"; else pass "no issue write without the key"; fi

rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"
rc=0; GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" env -u ENRICH_CMD AUTOPILOT_ANTHROPIC_API_KEY=k \
  AUTOPILOT_SDK_RUNNER_DIR="$TMPDIR_T/sdk-empty" "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" >/dev/null 2>&1 || rc=$?
assert_eq "sdk without the runner's node_modules exits 3" "3" "$rc"

rm -rf "$AUTOPILOT_CACHE_DIR"
rc=0; out="$(env -u ENRICH_CMD -u AUTOPILOT_ANTHROPIC_API_KEY \
  "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" --dry-run 2>&1)" || rc=$?
assert_eq "a dry run with sdk and no key still exits 0" "0" "$rc"
case "$out" in
  *"would: enrich headless via sdk, then dispatch"*) pass "the dry run names the sdk runtime" ;;
  *) fail "the dry run names the sdk runtime" "output was: $out" ;;
esac

rm -rf "$AUTOPILOT_CACHE_DIR"
out="$("$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run --max 1 2>&1)"
case "$out" in
  *"via sdk"*) fail "a cli dry run does not mention sdk" "output was: $out" ;;
  *) pass "a cli dry run does not mention sdk" ;;
esac

# An explicit ENRICH_CMD wins: no key or deps check, the stub runs, and the
# log must say what actually ran — not what enrich_runtime says (#758).
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
rc=0; GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" env -u AUTOPILOT_ANTHROPIC_API_KEY \
  "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" --max 1 >/dev/null 2>&1 || rc=$?
assert_eq "an explicit ENRICH_CMD skips the sdk checks" "0" "$rc"
assert_eq "an explicit ENRICH_CMD is the command that runs" "41" "$(cat "$ENRICH_STUB_LOG")"
# The runtime suffix only reaches the dry-run lines, so assert it there.
rm -rf "$AUTOPILOT_CACHE_DIR"
out="$(env -u AUTOPILOT_ANTHROPIC_API_KEY "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" --max 1 --dry-run 2>&1)"
case "$out" in
  *"via sdk"*) fail "an explicit ENRICH_CMD override is not logged as sdk" "output was: $out" ;;
  *) pass "an explicit ENRICH_CMD override is not logged as sdk" ;;
esac

# cli runtime, exit 75: undocumented for `claude --print`, not a billing
# signal — must escalate like any other crash, not silently skip (#758).
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" ENRICH_RC=75 run_driver)"
case "$out" in
  *"o/r#41 failed (enrich exited 75)"*) pass "a cli-runtime exit 75 is a generic crash, not a billing refusal" ;;
  *) fail "a cli-runtime exit 75 is a generic crash, not a billing refusal" "output was: $out" ;;
esac
edits="$(grep 'issue edit' "$GH_MOCK_LOG" || true)"
case "$edits" in
  *"--add-label needs-human"*"--remove-label enrichment-ongoing"*)
    pass "a cli-runtime exit 75 escalates to needs-human" ;;
  *) fail "a cli-runtime exit 75 escalates to needs-human" "edits were: $edits" ;;
esac

# sdk runtime, a genuine billing refusal through the real wrapper (a stubbed
# `node` stands in for the SDK runner): logged, not escalated, run stops.
mkdir -p "$TMPDIR_T/node-bin"
cat > "$TMPDIR_T/node-bin/node" <<'STUB'
#!/usr/bin/env bash
exit "${NODE_STUB_RC:-0}"
STUB
chmod +x "$TMPDIR_T/node-bin/node"

rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" env -u ENRICH_CMD \
  AUTOPILOT_ANTHROPIC_API_KEY=k AUTOPILOT_SDK_RUNNER_DIR="$TMPDIR_T/sdk-ok" \
  NODE_STUB_RC=75 PATH="$TMPDIR_T/node-bin:$PATH" \
  "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" --max 2 2>&1)"
case "$out" in
  *"o/r#41 skipped (API unavailable — spend limit or credit; not escalated)"*)
    pass "a genuine sdk billing refusal logs the skip" ;;
  *) fail "a genuine sdk billing refusal logs the skip" "output was: $out" ;;
esac
case "$out" in
  *"#49"*) fail "a genuine sdk billing refusal stops before the next issue" "output was: $out" ;;
  *) pass "a genuine sdk billing refusal stops before the next issue" ;;
esac
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "a genuine sdk billing refusal writes no label" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "a genuine sdk billing refusal writes no label"
fi

# Same refusal, but THIS session had already taken the enrichment-ongoing
# lock (/enrich Step 2.5) before the API refused — the skip line must name
# that explicitly so a wedged issue is visible without reading the spec.
sed "s#labels-clean.json#labels-held-lock.json#" "$TMPDIR_T/gh-clean.map" > "$TMPDIR_T/gh-sdk-locked.map"
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-sdk-locked.map" env -u ENRICH_CMD \
  AUTOPILOT_ANTHROPIC_API_KEY=k AUTOPILOT_SDK_RUNNER_DIR="$TMPDIR_T/sdk-ok" \
  NODE_STUB_RC=75 PATH="$TMPDIR_T/node-bin:$PATH" \
  "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" --max 1 2>&1)"
case "$out" in
  *"o/r#41 skipped (API unavailable — spend limit or credit; not escalated; enrichment-ongoing still set)"*)
    pass "a billing refusal with the lock still held says so" ;;
  *) fail "a billing refusal with the lock still held says so" "output was: $out" ;;
esac

# Same refusal, and the label read fails: "unknown", never "no lock".
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" GH_MOCK_FAIL_MAP="$TMPDIR_T/gh-fail-view.map" \
  GH_RETRY_MAX=1 env -u ENRICH_CMD \
  AUTOPILOT_ANTHROPIC_API_KEY=k AUTOPILOT_SDK_RUNNER_DIR="$TMPDIR_T/sdk-ok" \
  NODE_STUB_RC=75 PATH="$TMPDIR_T/node-bin:$PATH" \
  "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" --max 1 2>&1)"
case "$out" in
  *"o/r#41 skipped (API unavailable — spend limit or credit; not escalated; enrichment-ongoing state unknown)"*)
    pass "a billing refusal with unreadable labels says the lock state is unknown" ;;
  *) fail "a billing refusal with unreadable labels says the lock state is unknown" "output was: $out" ;;
esac

# cli runtime, the 5-hour subscription window spent: the real CLI wrapper
# (a stubbed `claude` prints the limit message and exits 1) maps it to 76.
# Logged, not escalated, and the run stops before the next issue.
mkdir -p "$TMPDIR_T/claude-bin"
cat > "$TMPDIR_T/claude-bin/claude" <<'STUB'
#!/usr/bin/env bash
cat > /dev/null
printf 'Claude AI usage limit reached|1765000000\n'
exit 1
STUB
chmod +x "$TMPDIR_T/claude-bin/claude"

rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" env -u ENRICH_CMD \
  PATH="$TMPDIR_T/claude-bin:$PATH" \
  "$DRIVER" --config "$TMPDIR_T/ap.conf" --max 2 2>&1)"
case "$out" in
  *"o/r#41 skipped (usage limit — subscription window spent; not escalated)"*)
    pass "a cli usage limit logs the skip" ;;
  *) fail "a cli usage limit logs the skip" "output was: $out" ;;
esac
case "$out" in
  *"#49"*) fail "a cli usage limit stops before the next issue" "output was: $out" ;;
  *) pass "a cli usage limit stops before the next issue" ;;
esac
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "a cli usage limit writes no label" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "a cli usage limit writes no label"
fi
case "$out" in
  *"stopping: usage limit — subscription window spent"*)
    pass "a cli usage limit names its reason in the stop line" ;;
  *) fail "a cli usage limit names its reason in the stop line" "output was: $out" ;;
esac

# 76 from anything but the resolved CLI wrapper is not a usage-limit signal.
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" ENRICH_RC=76 run_driver)"
case "$out" in
  *"o/r#41 failed (enrich exited 76)"*) pass "an override's exit 76 is a generic crash" ;;
  *) fail "an override's exit 76 is a generic crash" "output was: $out" ;;
esac

# 126/127 (#825): the host cannot run the enrich command — `claude` not on
# the unit's PATH, or not executable. Not the issue's fault: logged, never
# escalated, and the run stops before the next issue. Any ENRICH_CMD, not just
# the resolved CLI wrapper — these are shell/timeout conventions.
for host_rc in 127 126; do
  case "$host_rc" in
    127) host_what='command not found' ;;
    126) host_what='command not executable' ;;
  esac
  rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
  out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" ENRICH_RC="$host_rc" \
    "$DRIVER" --config "$TMPDIR_T/ap.conf" --max 2 2>&1)"
  case "$out" in
    *"o/r#41 skipped (host setup error — enrich exited $host_rc, $host_what; not escalated)"*)
      pass "exit $host_rc logs a host setup error" ;;
    *) fail "exit $host_rc logs a host setup error" "output was: $out" ;;
  esac
  case "$out" in
    *"stopping: host setup error — enrich exited $host_rc, $host_what"*)
      pass "exit $host_rc names its reason in the stop line" ;;
    *) fail "exit $host_rc names its reason in the stop line" "output was: $out" ;;
  esac
  assert_eq "exit $host_rc stops before the next issue" "41" "$(cat "$ENRICH_STUB_LOG")"
  if grep -q 'issue edit' "$GH_MOCK_LOG"; then
    fail "exit $host_rc writes no label" "$(grep 'issue edit' "$GH_MOCK_LOG")"
  else
    pass "exit $host_rc writes no label"
  fi
done

# resolve_enrich_cmd, called on the sourced driver.
resolved="$(ENRICH_CMD='' bash -c 'source "$1"; AUTOPILOT_ENRICH_RUNTIME=sdk; resolve_enrich_cmd; printf %s "$ENRICH_CMD"' _ "$DRIVER")"
assert_eq "sdk resolves to the SDK wrapper" "$ROOT/scripts/lib/agent-cmd-enrich-sdk.sh" "$resolved"
resolved="$(ENRICH_CMD='' bash -c 'source "$1"; AUTOPILOT_ENRICH_RUNTIME=cli; resolve_enrich_cmd; printf %s "$ENRICH_CMD"' _ "$DRIVER")"
assert_eq "cli resolves to the CLI wrapper" "$ROOT/scripts/lib/agent-cmd-enrich.sh" "$resolved"

# require_cli_runtime (#825): with the CLI wrapper, a real run refuses up
# front (exit 3) when `claude` is not on PATH — the systemd --user unit case.
# tests/mocks/ holds a `claude` stub, so these call the function on the
# sourced driver with PATH set *after* sourcing.
# shellcheck disable=SC2016  # expanded by the inner bash
rc=0; err="$(bash -c 'source "$1"; ENRICH_CMD="$CLI_ENRICH_CMD"; PATH=/nonexistent; require_cli_runtime' _ "$DRIVER" 2>&1)" || rc=$?
assert_eq "cli runtime without claude on PATH exits 3" "3" "$rc"
case "$err" in
  *"missing dependency: claude"*) pass "the missing-claude error names claude" ;;
  *) fail "the missing-claude error names claude" "stderr was: $err" ;;
esac
mkdir -p "$TMPDIR_T/only-claude"
printf '#!/bin/sh\nexit 0\n' > "$TMPDIR_T/only-claude/claude"
chmod +x "$TMPDIR_T/only-claude/claude"
# shellcheck disable=SC2016
rc=0; bash -c 'source "$1"; ENRICH_CMD="$CLI_ENRICH_CMD"; PATH="$2"; require_cli_runtime' _ "$DRIVER" "$TMPDIR_T/only-claude" >/dev/null 2>&1 || rc=$?
assert_eq "cli runtime with claude on PATH passes" "0" "$rc"
# shellcheck disable=SC2016
rc=0; bash -c 'source "$1"; ENRICH_CMD="$SDK_ENRICH_CMD"; PATH=/nonexistent; require_cli_runtime' _ "$DRIVER" >/dev/null 2>&1 || rc=$?
assert_eq "the sdk runtime does not need claude" "0" "$rc"
# shellcheck disable=SC2016
rc=0; bash -c 'source "$1"; ENRICH_CMD=/some/override; PATH=/nonexistent; require_cli_runtime' _ "$DRIVER" >/dev/null 2>&1 || rc=$?
assert_eq "an ENRICH_CMD override does not need claude" "0" "$rc"

section "the host's billing label rides on the dispatch (#824)"

# No host.conf: the dispatch call is exactly what it was before #824.
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" run_driver)"
edits="$(grep 'issue edit' "$GH_MOCK_LOG" || true)"
case "$edits" in
  *"--add-label ai-implement,ai-review-ai-merge") pass "no host.conf: dispatch carries no billing label" ;;
  *) fail "no host.conf: dispatch carries no billing label" "edits were: $edits" ;;
esac
case "$edits" in
  *billing*) fail "no host.conf: no billing label anywhere in the edit" "edits were: $edits" ;;
  *) pass "no host.conf: no billing label anywhere in the edit" ;;
esac

# billing=team: the label and the removal of the stale opposite label share
# the one dispatch call (#365 — a second call spawns a racing run).
printf '# team host\nbilling = team\n' > "$TMPDIR_T/host-team.conf"
out="$(AGENT_WORKFLOW_HOST_CONF="$TMPDIR_T/host-team.conf" GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" run_driver)"
edits="$(grep 'issue edit' "$GH_MOCK_LOG" || true)"
assert_eq "billing=team: still exactly one label write" "1" "$(printf '%s\n' "$edits" | grep -c 'issue edit')"
case "$edits" in
  *"--add-label ai-implement,ai-review-ai-merge,billing:team --remove-label billing:personal")
    pass "billing=team: one call adds billing:team and removes billing:personal" ;;
  *) fail "billing=team: one call adds billing:team and removes billing:personal" "edits were: $edits" ;;
esac

printf 'billing=personal\n' > "$TMPDIR_T/host-personal.conf"
out="$(AGENT_WORKFLOW_HOST_CONF="$TMPDIR_T/host-personal.conf" GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" run_driver)"
edits="$(grep 'issue edit' "$GH_MOCK_LOG" || true)"
case "$edits" in
  *"--add-label ai-implement,ai-review-ai-merge,billing:personal --remove-label billing:team")
    pass "billing=personal: one call adds billing:personal and removes billing:team" ;;
  *) fail "billing=personal: one call adds billing:personal and removes billing:team" "edits were: $edits" ;;
esac

# --dry-run says which billing label a real run would apply.
out="$(AGENT_WORKFLOW_HOST_CONF="$TMPDIR_T/host-team.conf" "$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run 2>&1)"
case "$out" in
  *"billing label: billing:team"*) pass "dry-run logs the billing label (team)" ;;
  *) fail "dry-run logs the billing label (team)" "output was: $out" ;;
esac
out="$("$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run 2>&1)"
case "$out" in
  *"billing label: none"*) pass "dry-run logs billing label none without host.conf" ;;
  *) fail "dry-run logs billing label none without host.conf" "output was: $out" ;;
esac

# An invalid value bills nobody silently: exit 4 before any write.
printf 'billing=Team\n' > "$TMPDIR_T/host-bad.conf"
rc=0; out="$(AGENT_WORKFLOW_HOST_CONF="$TMPDIR_T/host-bad.conf" GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" run_driver)" || rc=$?
assert_eq "invalid host.conf exits 4" "4" "$rc"
case "$out" in
  *"$TMPDIR_T/host-bad.conf"*) pass "the error names the host.conf" ;;
  *) fail "the error names the host.conf" "output was: $out" ;;
esac
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "invalid host.conf: no issue write" "$(cat "$GH_MOCK_LOG")"
else
  pass "invalid host.conf: no issue write"
fi
if grep -q 'label create' "$GH_MOCK_LOG"; then
  fail "invalid host.conf: no label create" "$(cat "$GH_MOCK_LOG")"
else
  pass "invalid host.conf: no label create"
fi
assert_eq "invalid host.conf: the enrich session never ran" "" "$(cat "$ENRICH_STUB_LOG")"

section "the unit loads GH_TOKEN through direnv (#509)"

UNIT="$ROOT/setup/agent-autopilot.service"
exec_start="$(grep -E '^ExecStart=' "$UNIT")"
case "$exec_start" in
  *"direnv exec "*"scripts/autopilot.sh"*) pass "ExecStart runs the driver under direnv exec" ;;
  *) fail "ExecStart runs the driver under direnv exec" "was: $exec_start" ;;
esac
case "$exec_start" in
  *'$'*) fail "ExecStart has no \$ (systemd would expand it)" "was: $exec_start" ;;
  *) pass "ExecStart has no \$ (systemd would expand it)" ;;
esac
case "$exec_start" in
  *"bash -c"*) fail "ExecStart needs no shell" "was: $exec_start" ;;
  *) pass "ExecStart needs no shell" ;;
esac
# direnv exec imports the whole .envrc environment, so the one variable known
# to live in the operator's tree and to outrank autopilot.env's OAuth token
# has to be stripped back out between direnv and the driver.
case "$exec_start" in
  *"direnv exec "*"env -u ANTHROPIC_API_KEY"*"scripts/autopilot.sh"*)
    pass "ExecStart drops ANTHROPIC_API_KEY after direnv" ;;
  *) fail "ExecStart drops ANTHROPIC_API_KEY after direnv" "was: $exec_start" ;;
esac
if grep -qE '^#.*GH_TOKEN=' "$UNIT"; then
  fail "the unit no longer tells you to copy GH_TOKEN into autopilot.env" "$(grep -nE 'GH_TOKEN=' "$UNIT")"
else
  pass "the unit no longer tells you to copy GH_TOKEN into autopilot.env"
fi
if grep -q 'direnv allow' "$UNIT"; then
  pass "the unit documents the direnv allow prerequisite"
else
  fail "the unit documents the direnv allow prerequisite"
fi

DOC="$ROOT/docs/AUTOPILOT.md"
# Step 2 only: exit BEFORE printing step 3, whose own text says `direnv exec`
# and would satisfy the assertion below even if step 2 lost the mention.
creds="$(awk '/\*\*Credentials\.\*\*/{on=1} on && /^3\. /{exit} on{print}' "$DOC")"
case "$creds" in
  *'GH_TOKEN='*) fail "AUTOPILOT.md no longer says to put GH_TOKEN= in autopilot.env" "$creds" ;;
  *) pass "AUTOPILOT.md no longer says to put GH_TOKEN= in autopilot.env" ;;
esac
case "$creds" in
  *'direnv exec'*) pass "AUTOPILOT.md's credentials step names direnv exec" ;;
  *) fail "AUTOPILOT.md's credentials step names direnv exec" "$creds" ;;
esac
# shellcheck disable=SC2016  # the backticks are the docs' markdown code spans
if grep -qE '^\| `5` \|' "$DOC"; then
  pass "AUTOPILOT.md documents exit code 5"
else
  fail "AUTOPILOT.md documents exit code 5"
fi
# shellcheck disable=SC2016  # ditto
if grep -qE '^- `5`' "$ROOT/commands/autopilot.md"; then
  pass "/autopilot documents exit code 5"
else
  fail "/autopilot documents exit code 5"
fi

printf '\n%s──────────%s\n' "$C_DIM" "$C_OFF"
printf 'passed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
