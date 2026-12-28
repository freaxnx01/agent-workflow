#!/usr/bin/env bash
#
# run-milestone-filter-tests.sh — Layer-1 tests for `--milestone` on /issues,
# /triage, /queue and /done (#1003).
#
# These run the commands' own text rather than grep it: each case pulls the
# ```bash fences out of a command's section and executes them against fixture
# JSON, with `gh` and `tea` replaced by stubs that serve the fixtures through
# the real jq and log every call. The Azure DevOps fences run against the real
# scripts/lib/azdo.sh with tests/mocks/az behind it, so the WIQL is asserted as
# the server would receive it.
#
# Every forge is covered scoped AND unscoped, because the acceptance criterion
# has two halves: a scoped run shows one milestone, and an unscoped run is
# byte-for-byte the command that ran before.
#
# Usage: tests/run-milestone-filter-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CMDS="$ROOT/commands"
MOCKS="$ROOT/tests/mocks"
FIXTURES="$ROOT/tests/fixtures"
LIB="$ROOT/scripts/lib/azdo.sh"

PASS=0
FAIL=0
FAIL_NAMES=()

if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
  C_GREEN=$'\033[32m'; C_RED=$'\033[31m'; C_DIM=$'\033[2m'; C_OFF=$'\033[0m'
else
  C_GREEN=''; C_RED=''; C_DIM=''; C_OFF=''
fi

SECTION=''
section() { SECTION="$1"; printf '\n%s── %s ──%s\n' "$C_DIM" "$1" "$C_OFF"; }
pass() { PASS=$((PASS + 1)); printf '  %s✓%s %s\n' "$C_GREEN" "$C_OFF" "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$SECTION — $1")
  printf '  %s✗%s %s\n' "$C_RED" "$C_OFF" "$1"
  [ $# -gt 1 ] && printf '      %s\n' "$2"
  return 0
}
# ok <name> <detail> <command...> — pass when the command succeeds
ok() { local name="$1" detail="$2"; shift 2; if "$@"; then pass "$name"; else fail "$name" "$detail"; fi; }
# no <name> <detail> <command...> — pass when the command fails
no() { local name="$1" detail="$2"; shift 2; if "$@"; then fail "$name" "$detail"; else pass "$name"; fi; }
has() { [[ "$1" == *"$2"* ]]; }
# before <text> <a> <b> — true when <a> occurs in <text> ahead of <b>.
before() { [[ "$1" == *"$3"* ]] && [[ "${1%%"$3"*}" == *"$2"* ]]; }

# fail_closed — the stubs reject a call they do not recognise, but the extracted
# command text runs without errexit, so that rejection would otherwise leave RC
# at 0 and a mistyped forge call would still read as "runs cleanly".
fail_closed() {
  case "$OUT" in
    *"unexpected gh call"*|*"unexpected tea call"*|*"az mock: no fixture for"*)
      fail "no unrecognised forge call" "$OUT" ;;
  esac
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# --- extracting the command text --------------------------------------------

# blocks <file> <h2 title> <h3 title> [index] — the ```bash fences under
# "## <h2>" > "### <h3>", concatenated; with an index, only that fence (1-based).
blocks() {
  awk -v h2="## $2" -v h3="### $3" -v want="${4:-0}" '
    $0 == h2 { in2 = 1; next }
    in2 && /^## / { in2 = 0 }
    in2 && $0 == h3 { in3 = 1; next }
    in3 && /^##+ / { in3 = 0 }
    in3 && /^```bash$/ { code = 1; n++; next }
    code && /^```$/ { code = 0; next }
    code && (want == 0 || n == want) { print }
  ' "$1"
}

# fence <file> <h2 title> <n> — the n-th ```bash fence under "## <h2>", whatever
# h3 it sits under (1-based). /issues, /queue and /triage keep their listing
# fences directly under "## GitHub" with no "###" above them, so `blocks` on its
# own cannot reach them.
fence() {
  awk -v h2="## $2" -v want="$3" '
    $0 == h2 { in2 = 1; next }
    in2 && /^## / { in2 = 0 }
    in2 && /^```bash$/ { code = 1; n++; next }
    code && /^```$/ { code = 0; next }
    code && n == want { print }
  ' "$1"
}

# section_text <file> <h2 title> — everything under "## <h2>", prose included.
section_text() {
  awk -v h2="## $2" '
    $0 == h2 { in2 = 1; next }
    in2 && /^## / { in2 = 0 }
    in2 { print }
  ' "$1"
}

# arg_section <file> — the text of "## Argument — optional milestone scope".
arg_section() {
  awk '
    /^## Argument/ { in1 = 1; next }
    in1 && /^## / { in1 = 0 }
    in1 { print }
  ' "$1"
}

# --- rewriting a fence into its scoped / unscoped form -----------------------
#
# The commands are prompts: they carry the scoped form with a `<placeholder>` an
# agent fills in, and say in prose which line to drop when unscoped. These
# apply exactly those two instructions, so what runs here is what the command
# tells an agent to run — not a paraphrase of it.

# sed_escape <text> — <text> safe as a sed replacement. An iteration path is
# `MyProject\Sprint 1`, and an unescaped backslash is eaten by sed.
sed_escape() { printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'; }

# unscoped — the doc's own "omit the milestone flag" form of a scoped fence.
unscoped() { sed -e '/-f ms=/d' -e '/--milestone "<resolved title>"/d'; }
scope_ms()        { sed -e "s|<resolved milestone number>|$(sed_escape "$1")|g"; }
scope_title()     { sed -e "s|<resolved title>|$(sed_escape "$1")|g"; }
scope_want()      { sed -e "s|want = \"\"|want = \"$(sed_escape "$1")\"|"; }
scope_iteration() { sed -e "s|^iteration=\"\".*|iteration='$(sed_escape "$1")'|"; }
# wipstate — the Forgejo fences stash the WIP issue numbers in a fixed
# `/tmp/fj_wip.txt`; move it under $WORK so a run neither clobbers a
# developer's own file nor races a second runner.
wipstate() { sed -e "s|/tmp/fj_wip.txt|$WORK/fj_wip.txt|g"; }

# --- fixtures ---------------------------------------------------------------
#
# Four issues, one table, three forge shapes:
#
#   1, 2  milestone `v1.2 · goal` (number 7)
#   3     milestone `backlog` (number 3)
#   4     no milestone
#
# A scoped run must show exactly 1,2 — not 1,2,3 (a filter that lets `backlog`
# through) and not 1,2,3,4 (no filter at all). An unscoped run must show all
# four, which is the "output is unchanged" half of the acceptance criterion.
MILESTONES_JSON='[
  {"number": 7, "title": "v1.2 · goal", "due_on": null, "open_issues": 2},
  {"number": 3, "title": "backlog", "due_on": null, "open_issues": 1}
]'
ISSUES_JSON='[
  {"number": 1, "milestone": "v1.2 · goal"},
  {"number": 2, "milestone": "v1.2 · goal"},
  {"number": 3, "milestone": "backlog"},
  {"number": 4, "milestone": null}
]'

FIX_MS="$WORK/ms.json"
FIX_ISSUES_GH="$WORK/issues-gh.json"
FIX_GRAPHQL="$WORK/graphql.json"
FIX_ISSUES_FJ="$WORK/issues-fj.json"

printf '%s\n' "$MILESTONES_JSON" > "$FIX_MS"

# `gh issue list --json ...` shape: labels are [{name}], due date is camelCase.
printf '%s' "$ISSUES_JSON" | jq '[.[] | {
  number,
  title: "issue \(.number)",
  labels: [],
  milestone: (if .milestone then {title: .milestone, dueOn: null} else null end),
  createdAt: "2026-01-0\(.number)T00:00:00Z",
  closedAt: "2026-02-0\(.number)T00:00:00Z",
  stateReason: "COMPLETED",
  body: "body of \(.number)"}]' > "$FIX_ISSUES_GH"

# GraphQL shape: labels are .labels.nodes[].name, and /issues and /queue each
# read a different timeline alias off the same node.
printf '%s' "$ISSUES_JSON" | jq '{data: {repository: {issues: {
  totalCount: length,
  nodes: [.[] | {
    number,
    title: "issue \(.number)",
    createdAt: "2026-01-0\(.number)T00:00:00Z",
    author: {login: "alice"},
    body: "body of \(.number)",
    labels: {nodes: []},
    milestone: (if .milestone then {title: .milestone, dueOn: null} else null end),
    timelineItems: {nodes: []},
    linked: {nodes: []},
    mentioned: {nodes: []}}]}}}}' > "$FIX_GRAPHQL"

# Forgejo shape: snake_case due_on/created_at, author under .user.
printf '%s' "$ISSUES_JSON" | jq '[.[] | {
  number,
  title: "issue \(.number)",
  labels: [],
  milestone: (if .milestone then {title: .milestone, due_on: null} else null end),
  created_at: "2026-01-0\(.number)T00:00:00Z",
  closed_at: "2026-02-0\(.number)T00:00:00Z",
  user: {login: "alice"},
  body: "body of \(.number)"}]' > "$FIX_ISSUES_FJ"

# --- stubs ------------------------------------------------------------------
#
# Every call is logged one bracket per argument — `gh [issue] [list]
# [--milestone] [v1.2 · goal]` — because that is the only way the log can tell
# a correctly quoted "$title" from a word-split one, and a milestone title with
# a space in it is exactly where that breaks. Reads are served from fixtures
# through the real jq, so the command's own --jq filter is what is under test.
# shellcheck disable=SC2016  # STUBS is code for a child bash; it must not expand here
STUBS='
IFS=$'"'"' \t\n'"'"'
repo=owner/repo
log_call() { printf "%s" "$1"; shift; printf " [%s]" "$@"; printf "\n"; }
gh() {
  log_call gh "$@" >> "$LOG"
  local jqf="." i args=("$@")
  for ((i = 0; i < ${#args[@]}; i++)); do
    case "${args[i]}" in --jq|-q) jqf="${args[i+1]}" ;; esac
  done
  case "$*" in
    "repo view"*) printf "owner/repo\n" ;;
    "api repos/owner/repo/milestones"*) jq -r "$jqf" "$FIX_MS" ;;
    "api graphql"*) jq -r "$jqf" "$FIX_GRAPHQL" ;;
    "issue list"*) jq -r "$jqf" "$FIX_ISSUES" ;;
    "issue view"*) jq -r "$jqf" "$FIX_ISSUES" ;;
    *) printf "unexpected gh call: %s\n" "$*" >&2; return 99 ;;
  esac
}
tea() {
  log_call tea "$@" >> "$LOG"
  case "$*" in
    *"/pulls?"*) printf "[]\n" ;;
    *"/milestones?"*) cat "$FIX_MS" ;;
    *"/issues?"*) cat "$FIX_ISSUES" ;;
    *) printf "unexpected tea call: %s\n" "$*" >&2; return 99 ;;
  esac
}
'

# run <code> — runs code with the stubs; sets OUT, RC and LOG.
run() {
  LOG="$WORK/log.$RANDOM"; : > "$LOG"
  RC=0
  OUT="$(LOG="$LOG" FIX_MS="$FIX_MS" FIX_GRAPHQL="$FIX_GRAPHQL" \
    FIX_ISSUES="${ISSUES:-$FIX_ISSUES_GH}" \
    bash -c "$STUBS$1" 2>&1)" || RC=$?
  fail_closed
}

# run_azdo <az fixture> <code> — runs code with the real scripts/lib/azdo.sh
# sourced, `az` served by tests/mocks/az and the AZDO_* context pre-set; sets
# OUT, RC, AZ_LOG (argv per call) and AZ_STDIN (the WIQL request body).
#
# $AZ_MAP, when set, names a "<argv substring>\t<fixture>" file that picks the
# fixture per call — needed once a section makes several different az calls,
# which one fixture cannot serve.
run_azdo() {
  AZ_LOG="$WORK/az.log.$RANDOM"; AZ_STDIN="$WORK/az.stdin.$RANDOM"
  : > "$AZ_LOG"; : > "$AZ_STDIN"
  RC=0
  OUT="$(
    export PATH="$MOCKS:$PATH" AZ_MOCK_FIXTURE="$1" AZ_MOCK_LOG="$AZ_LOG" \
      AZ_MOCK_STDIN_LOG="$AZ_STDIN" AZ_MOCK_MAP="${AZ_MAP:-}" AZDO_ORG=contoso \
      AZDO_PROJECT=MyProject AZDO_REPO=my-repo AZURE_DEVOPS_EXT_PAT=not-a-real-token
    bash -c "source '$LIB'
$2" 2>&1
  )" || RC=$?
  fail_closed
}

# wiql — the query as the WIQL parser would receive it, decoded from the body
# the fence posted. PARSE-FAILED when the body is not the JSON it must be.
wiql() {
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["query"])' "$AZ_STDIN" \
    2>/dev/null || printf 'PARSE-FAILED\n'
}

# The WIQL fences interpolate $org_url and $closed, which step 1 derives. Both
# are a prelude here rather than part of the fence under test.
AZ_PRELUDE='org_url=https://dev.azure.com/contoso
closed="'"'"'Done'"'"'"
'

# numbers <text> — the issue numbers at the start of a line, sorted.
numbers() { grep -oE '^[0-9]+' <<<"$1" | sort -n | paste -sd, -; }
# json_numbers <text> — the same, for the fences whose jq emits JSON objects.
json_numbers() {
  grep -oE '"number": *[0-9]+' <<<"$1" | grep -oE '[0-9]+' | sort -n | paste -sd, -
}

# --- the argument section, identical in all four commands --------------------
#
# The four files repeat the table rather than linking one copy, because a slash
# command is read on its own. These assertions are what keeps the copies the
# same, and what pins the two rules that make the flag safe: the name is
# everything after the flag (so a title with spaces needs no quoting), and the
# lookup always runs (so a typo cannot read as "nothing open").
ARG_HINT='argument-hint: "[<milestone> | --milestone <name> | pick]"'

# shellcheck disable=SC2016  # the backticks are literal markdown, not expansions
check_args() { # <command>
  local cmd="$1" file="$CMDS/$1.md" s
  s="$(arg_section "$file")"
  ok "$cmd: the hint offers the flag" "$(grep -n 'argument-hint' "$file" || true)" \
    grep -qxF "$ARG_HINT" "$file"
  ok "$cmd: documents --milestone=<name>" "$s" has "$s" '`--milestone=<name>`'
  ok "$cmd: the name is everything after the flag" "$s" has "$s" 'everything after the flag'
  ok "$cmd: always looks the name up" "$s" has "$s" 'Always look the name up'
  ok "$cmd: a bare --milestone falls into pick" "$s" has "$s" '`--milestone` with no name'
}

# ============================================================================
# /issues
# ============================================================================

section "/issues — arguments"
check_args issues

section "/issues — GitHub"
run "$(fence "$CMDS/issues.md" GitHub 2 | scope_ms 7)"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "passes the resolved milestone NUMBER" "$(cat "$LOG")" grep -qF -- '[ms=7]' "$LOG"
# shellcheck disable=SC2016  # $ms is GraphQL variable syntax, not a shell expansion
ok "filters server-side by milestoneNumber" "$(cat "$LOG")" \
  grep -qF -- 'filterBy:{milestoneNumber:$ms}' "$LOG"

run "$(fence "$CMDS/issues.md" GitHub 2 | unscoped)"
ok "unscoped runs cleanly" "$OUT" test "$RC" -eq 0
# An EMPTY -f ms= matches nothing at all, so the unscoped form must omit the
# whole flag rather than pass it empty — the trap the command documents.
no "unscoped passes no ms flag at all" "$(cat "$LOG")" grep -qF -- '[ms=' "$LOG"
ok "unscoped lists every issue" "got: $(json_numbers "$OUT")" \
  test "$(json_numbers "$OUT")" = "1,2,3,4"

section "/issues — Forgejo"
ISSUES="$FIX_ISSUES_FJ" run "$(blocks "$CMDS/issues.md" Forgejo Approach | wipstate | scope_want 'v1.2 · goal')"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "lists exactly 1,2" "got: $(numbers "$OUT")" test "$(numbers "$OUT")" = "1,2"

ISSUES="$FIX_ISSUES_FJ" run "$(blocks "$CMDS/issues.md" Forgejo Approach | wipstate)"
ok "unscoped runs cleanly" "$OUT" test "$RC" -eq 0
ok "unscoped lists exactly 1,2,3,4" "got: $(numbers "$OUT")" \
  test "$(numbers "$OUT")" = "1,2,3,4"

section "/issues — Azure DevOps"
code="$(blocks "$CMDS/issues.md" "Azure DevOps" 'Step 2 — WIQL for the candidate work items' 1)"
run_azdo "$FIXTURES/azdo-wiql-rows.json" "$AZ_PRELUDE$code"
q="$(wiql)"
ok "unscoped runs cleanly" "$OUT" test "$RC" -eq 0
no "unscoped adds no iteration clause" "$q" has "$q" "IterationPath"

run_azdo "$FIXTURES/azdo-wiql-rows.json" "$AZ_PRELUDE$(scope_iteration 'MyProject\Sprint 1' <<<"$code")"
q="$(wiql)"
ok "scoped runs cleanly" "$OUT" test "$RC" -eq 0
ok "scoped filters UNDER the sprint" "$q" \
  has "$q" "AND [System.IterationPath] UNDER 'MyProject\\Sprint 1'"
# WIQL rejects a condition after ORDER BY, so where the clause lands is the
# difference between a scoped query and a parse error.
ok "the clause precedes ORDER BY" "$q" before "$q" "IterationPath" "ORDER BY"

# Without azdo.sh in the shell the clause helper is undefined, and a scoped run
# would silently send the unscoped query. The fence has to stop before az runs.
nolib_log="$WORK/az.log.nolib"; : > "$nolib_log"; RC=0
OUT="$(env PATH="$MOCKS:/usr/local/bin:/usr/bin:/bin" AZ_MOCK_FIXTURE="$FIXTURES/azdo-wiql-rows.json" \
  AZ_MOCK_LOG="$nolib_log" AZ_MOCK_STDIN_LOG=/dev/null AZDO_ORG=contoso \
  AZDO_PROJECT=MyProject AZDO_REPO=my-repo \
  bash -c "$AZ_PRELUDE$(scope_iteration 'MyProject\Sprint 1' <<<"$code")" 2>&1)" || RC=$?
ok "scoped without azdo.sh fails" "rc=$RC: $OUT" test "$RC" -ne 0
ok "scoped without azdo.sh never calls az" "$(cat "$nolib_log")" test ! -s "$nolib_log"

az_section="$(section_text "$CMDS/issues.md" "Azure DevOps")"
ok "step 5 resolves through azdo_iteration_dates" "not in the section" \
  has "$az_section" 'azdo_iteration_dates'
# The old listing returned first-level nodes with their RAW path, which neither
# reaches a nested sprint nor matches what a work item stores.
no "step 5 no longer lists raw first-level paths" "still in the section" \
  has "$az_section" 'children[].{name:name,path:path}'

# ============================================================================
# /triage
# ============================================================================

section "/triage — arguments"
check_args triage

section "/triage — GitHub"
run "$(fence "$CMDS/triage.md" GitHub 2 | scope_title 'v1.2 · goal')"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
# One bracket per argument: joining them with a space would render the correctly
# quoted "$title" and a word-split $title identically, and a milestone title
# with a space is exactly where that breaks.
ok "passes the resolved title as ONE argument" "$(cat "$LOG")" \
  grep -qF -- '[--milestone] [v1.2 · goal]' "$LOG"

run "$(fence "$CMDS/triage.md" GitHub 2 | unscoped)"
ok "unscoped runs cleanly" "$OUT" test "$RC" -eq 0
no "unscoped passes no --milestone at all" "$(cat "$LOG")" grep -qF -- '[--milestone]' "$LOG"
ok "unscoped lists every issue" "got: $(numbers "$OUT")" test "$(numbers "$OUT")" = "1,2,3,4"

section "/triage — Azure DevOps"
# The fence derives the closed states first, so two different az calls: one map
# per resource. `--resource wiql` and `workitemtypes` cannot collide in argv.
printf 'workitemtypes\t%s\n--resource wiql\t%s\n' \
  "$FIXTURES/azdo-workitemtypes-basic.json" "$FIXTURES/azdo-wiql-rows.json" > "$WORK/az-map-wiql"
code="$(blocks "$CMDS/triage.md" "Azure DevOps" 'Bugs first means work-item TYPE, not a label' 1)"

AZ_MAP="$WORK/az-map-wiql" run_azdo "$FIXTURES/azdo-wiql-rows.json" "$code"
q="$(wiql)"
ok "unscoped runs cleanly" "$OUT" test "$RC" -eq 0
no "unscoped adds no iteration clause" "$q" has "$q" "IterationPath"

AZ_MAP="$WORK/az-map-wiql" run_azdo "$FIXTURES/azdo-wiql-rows.json" \
  "$(scope_iteration 'MyProject\Sprint 1' <<<"$code")"
q="$(wiql)"
ok "a sprint filters UNDER it" "$q" \
  has "$q" "AND [System.IterationPath] UNDER 'MyProject\\Sprint 1'"
ok "the clause precedes ORDER BY" "$q" before "$q" "IterationPath" "ORDER BY"

# `backlog` on this forge is the project ROOT, and UNDER the root is every work
# item in the project — the opposite of a scope. It has to be `=`.
AZ_MAP="$WORK/az-map-wiql" run_azdo "$FIXTURES/azdo-wiql-rows.json" \
  "$(scope_iteration 'MyProject' <<<"$code")"
q="$(wiql)"
ok "the project root uses =, not UNDER" "$q" \
  has "$q" "AND [System.IterationPath] = 'MyProject'"
no "the project root never uses UNDER" "$q" has "$q" "[System.IterationPath] UNDER"

# ============================================================================
# /queue
# ============================================================================

section "/queue — arguments"
check_args queue
# The file used to refuse arguments outright and point at /triage and /issues.
# #1003 names /queue, so that sentence has to go rather than sit beside a table
# contradicting it.
no "no longer claims it takes no arguments" "the refusal is still in the file" \
  grep -qF -- 'takes **no arguments**' "$CMDS/queue.md"
# shellcheck disable=SC2016  # $ARGUMENTS is the prompt's own placeholder, not an expansion
ok "reads \$ARGUMENTS" "no \$ARGUMENTS in the file" \
  grep -qF -- '$ARGUMENTS' "$CMDS/queue.md"

section "/queue — GitHub"
run "$(fence "$CMDS/queue.md" GitHub 1 | scope_ms 7)"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "passes the resolved milestone NUMBER" "$(cat "$LOG")" grep -qF -- '[ms=7]' "$LOG"
# shellcheck disable=SC2016  # $ms is GraphQL variable syntax, not a shell expansion
ok "filters server-side by milestoneNumber" "$(cat "$LOG")" \
  grep -qF -- 'filterBy:{milestoneNumber:$ms}' "$LOG"

run "$(fence "$CMDS/queue.md" GitHub 1 | unscoped)"
ok "unscoped runs cleanly" "$OUT" test "$RC" -eq 0
no "unscoped passes no ms flag at all" "$(cat "$LOG")" grep -qF -- '[ms=' "$LOG"
ok "unscoped lists every issue" "got: $(json_numbers "$OUT")" \
  test "$(json_numbers "$OUT")" = "1,2,3,4"

section "/queue — Forgejo"
ISSUES="$FIX_ISSUES_FJ" run "$(fence "$CMDS/queue.md" Forgejo 1 | scope_want 'v1.2 · goal')"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "lists exactly 1,2" "got: $(numbers "$OUT")" test "$(numbers "$OUT")" = "1,2"

ISSUES="$FIX_ISSUES_FJ" run "$(fence "$CMDS/queue.md" Forgejo 1)"
ok "unscoped runs cleanly" "$OUT" test "$RC" -eq 0
ok "unscoped lists exactly 1,2,3,4" "got: $(numbers "$OUT")" \
  test "$(numbers "$OUT")" = "1,2,3,4"

section "/queue — Azure DevOps"
# This fence also collects the in-flight ids, so a third resource to serve.
printf 'workitemtypes\t%s\n--resource wiql\t%s\nrepos pr list\t%s\n' \
  "$FIXTURES/azdo-workitemtypes-basic.json" "$FIXTURES/azdo-wiql-rows.json" \
  "$FIXTURES/azdo-pr-list-empty.tsv" > "$WORK/az-map-queue"
code="$(fence "$CMDS/queue.md" "Azure DevOps" 2)"

AZ_MAP="$WORK/az-map-queue" run_azdo "$FIXTURES/azdo-wiql-rows.json" "$code"
q="$(wiql)"
ok "unscoped runs cleanly" "$OUT" test "$RC" -eq 0
no "unscoped adds no iteration clause" "$q" has "$q" "IterationPath"

AZ_MAP="$WORK/az-map-queue" run_azdo "$FIXTURES/azdo-wiql-rows.json" \
  "$(scope_iteration 'MyProject\Sprint 1' <<<"$code")"
q="$(wiql)"
ok "a sprint filters UNDER it" "$q" \
  has "$q" "AND [System.IterationPath] UNDER 'MyProject\\Sprint 1'"
ok "the clause precedes ORDER BY" "$q" before "$q" "IterationPath" "ORDER BY"

AZ_MAP="$WORK/az-map-queue" run_azdo "$FIXTURES/azdo-wiql-rows.json" \
  "$(scope_iteration 'MyProject' <<<"$code")"
q="$(wiql)"
ok "the project root uses =, not UNDER" "$q" \
  has "$q" "AND [System.IterationPath] = 'MyProject'"
no "the project root never uses UNDER" "$q" has "$q" "[System.IterationPath] UNDER"

section "/queue — a blocker outside the milestone"
# A scoped fetch does not contain blockers from other milestones. The unscoped
# rule reads "absent from the list" as "the blocker is gone", which would mark a
# still-blocked issue ready to start — the one way this filter can mislead.
ordering="$(section_text "$CMDS/queue.md" Ordering)"
ok "names the case" "not in ## Ordering" has "$ordering" 'outside the milestone'
ok "says how to look the blocker up" "not in ## Ordering" \
  has "$ordering" 'gh issue view <n> --json state,milestone'

# ============================================================================
# /done
# ============================================================================
#
# /done is the one command whose LIMITS have to move with the scope. It fetches
# 30 rows (GitHub, Forgejo) or 30 days (Azure DevOps), and a milestone finished
# months ago would come back all but empty through either.

section "/done — arguments"
check_args 'done'   # quoted: bare `done` is a shell keyword
# shellcheck disable=SC2016  # $ARGUMENTS is the prompt's own placeholder, not an expansion
ok "reads \$ARGUMENTS" "no \$ARGUMENTS in the file" \
  grep -qF -- '$ARGUMENTS' "$CMDS/done.md"
# A finished batch is usually a CLOSED milestone, so `state=open` would fail to
# resolve exactly the names this command is asked for.
gh_section="$(section_text "$CMDS/done.md" GitHub)"
fj_section="$(section_text "$CMDS/done.md" Forgejo)"
ok "the GitHub lookup covers closed milestones" "not state=all" \
  has "$gh_section" 'milestones?state=all'
ok "the Forgejo lookup covers closed milestones" "not state=all" \
  has "$fj_section" 'milestones?state=all'

section "/done — GitHub"
# The unscoped command is left exactly as it was — that is the "output is
# unchanged without the flag" half of the acceptance criterion.
ok "the unscoped command is untouched" "the 30-row command is gone" \
  grep -qF -- 'gh issue list --state closed --limit 30 --json number,title,closedAt,labels,stateReason' \
    "$CMDS/done.md"

run "$(blocks "$CMDS/done.md" GitHub 'Scoped to a milestone' 2 | scope_title 'v1.2 · goal')"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "passes the resolved title as ONE argument" "$(cat "$LOG")" \
  grep -qF -- '[--milestone] [v1.2 · goal]' "$LOG"
ok "a scoped run is not cut to 30 rows" "$(cat "$LOG")" grep -qF -- '[--limit] [100]' "$LOG"

section "/done — Forgejo"
code="$(fence "$CMDS/done.md" Forgejo 2)"
ISSUES="$FIX_ISSUES_FJ" run "$code"
ok "unscoped runs cleanly" "$OUT" test "$RC" -eq 0
ok "unscoped still fetches 30" "$(cat "$LOG")" grep -qF -- 'limit=30' "$LOG"
ok "unscoped lists exactly 1,2,3,4" "got: $(numbers "$OUT")" \
  test "$(numbers "$OUT")" = "1,2,3,4"

ISSUES="$FIX_ISSUES_FJ" run \
  "$(scope_want 'v1.2 · goal' <<<"$code" | sed -e 's|^limit=30|limit=100|')"
ok "scoped runs cleanly" "$OUT" test "$RC" -eq 0
ok "scoped fetches 100" "$(cat "$LOG")" grep -qF -- 'limit=100' "$LOG"
ok "scoped lists exactly 1,2" "got: $(numbers "$OUT")" test "$(numbers "$OUT")" = "1,2"
# The filter is client-side, so the only honest truncation signal is how many
# rows the server returned BEFORE it ran — not how many survived.
ok "reports the pre-filter row count" "$OUT" has "$OUT" 'fetched=4'

section "/done — Azure DevOps"
printf 'workitemtypes\t%s\n--resource wiql\t%s\n' \
  "$FIXTURES/azdo-workitemtypes-basic.json" "$FIXTURES/azdo-wiql-rows.json" > "$WORK/az-map-done"
code="$(fence "$CMDS/done.md" "Azure DevOps" 2)"

AZ_MAP="$WORK/az-map-done" run_azdo "$FIXTURES/azdo-wiql-rows.json" "$code"
q="$(wiql)"
ok "unscoped runs cleanly" "$OUT" test "$RC" -eq 0
ok "unscoped keeps the 30-day window" "$q" has "$q" '@today - 30'
no "unscoped adds no iteration clause" "$q" has "$q" 'IterationPath'

AZ_MAP="$WORK/az-map-done" run_azdo "$FIXTURES/azdo-wiql-rows.json" \
  "$(scope_iteration 'MyProject\Sprint 1' <<<"$code" | sed -e 's|^recency=.*|recency=""|')"
q="$(wiql)"
ok "scoped runs cleanly" "$OUT" test "$RC" -eq 0
ok "scoped filters UNDER the sprint" "$q" \
  has "$q" "AND [System.IterationPath] UNDER 'MyProject\\Sprint 1'"
# The milestone IS the limit. A sprint that closed in March has nothing in the
# last 30 days, so keeping the window would report it as empty.
no "scoped drops the 30-day window" "$q" has "$q" '@today'
ok "the clause precedes ORDER BY" "$q" before "$q" "IterationPath" "ORDER BY"

section "docs"
ok "commands/README.md documents the flag" "not in the README" \
  grep -qF -- '--milestone <name>' "$CMDS/README.md"

# --- summary ----------------------------------------------------------------

printf '\n%s─────%s\n' "$C_DIM" "$C_OFF"
printf '  %s%d passed%s' "$C_GREEN" "$PASS" "$C_OFF"
[ "$FAIL" -gt 0 ] && printf ', %s%d failed%s' "$C_RED" "$FAIL" "$C_OFF"
printf '\n'
if [ "$FAIL" -gt 0 ]; then
  printf '\n  failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf '    - %s\n' "$n"; done
  exit 1
fi
