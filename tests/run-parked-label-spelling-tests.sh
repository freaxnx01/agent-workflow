#!/usr/bin/env bash
#
# run-parked-label-spelling-tests.sh — Layer-1 tests for the parked/roadmap
# label *spelling* (#579).
#
# `freaxnx01/bridge` spells the label `🧊 parked`, not `parked`, and its
# dispatch hard-codes that spelling — so the commands have to accept both. These
# tests run the command text rather than grep it: each one pulls the ```bash
# fences out of a command's section and executes them against fixture JSON, with
# `gh` and `tea` replaced by stubs that serve the fixtures through the real jq
# and log every call. That way the command's own filter is what gets tested.
#
# The Azure DevOps sections are deliberately not covered: ADO cannot store an
# emoji tag (ADR-016), so `CONTAINS 'parked'` is already a whole-tag match.
#
# Usage: tests/run-parked-label-spelling-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CMDS="$ROOT/commands"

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

# fail_closed — the stubs reject a call they do not recognise, but the extracted
# command text runs without errexit, so that rejection would otherwise leave RC
# at 0 and a mistyped forge call would still read as "runs cleanly".
fail_closed() {
  case "$OUT" in
    *"unexpected gh call"*|*"unexpected tea call"*)
      fail "no unrecognised forge call" "$OUT" ;;
  esac
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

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

# --- fixtures ---------------------------------------------------------------
#
# One table, three forge shapes. Every issue sits in the `backlog` milestone so
# that /milestone triage filters the same set the other four commands do.
#
#   1 (none)  2 parked  3 🧊 parked  4 unparked
#   5 parked-later  6 roadmap  7 🗺️ roadmap  8 not parked  9 -parked
#   10 !parked  11 ¬parked
#
# 3 and 7 are the bug. 4, 5 and 8 are the lookalikes that must stay out of the
# parked/roadmap buckets — 8 especially, since a `\S+ ` prefix would swallow it.
# 9-11 pin the matcher's deliberate breadth: the prefix token is "any run of
# non-space, non-alphanumeric characters" so that no emoji has to be enumerated,
# which also means a punctuation-prefixed name counts as parked. See the design
# doc — it is accepted by design, not an oversight.
LABELS_JSON='[
  {"number": 1, "labels": []},
  {"number": 2, "labels": ["parked"]},
  {"number": 3, "labels": ["🧊 parked"]},
  {"number": 4, "labels": ["unparked"]},
  {"number": 5, "labels": ["parked-later"]},
  {"number": 6, "labels": ["roadmap"]},
  {"number": 7, "labels": ["🗺️ roadmap"]},
  {"number": 8, "labels": ["not parked"]},
  {"number": 9, "labels": ["-parked"]},
  {"number": 10, "labels": ["!parked"]},
  {"number": 11, "labels": ["¬parked"]}
]'

FIX_ISSUES_GH="$WORK/issues-gh.json"
FIX_GRAPHQL="$WORK/graphql.json"
FIX_ISSUES_FJ="$WORK/issues-fj.json"

# `gh issue list --json ...` shape: labels are [{name}], due date is camelCase.
printf '%s' "$LABELS_JSON" | jq '[.[] | {
  number,
  title: "issue \(.number)",
  labels: [.labels[] | {name: .}],
  milestone: {title: "backlog", dueOn: null},
  createdAt: "2026-01-\(100 + .number | tostring | .[1:])T00:00:00Z",
  body: "body of \(.number)"}]' > "$FIX_ISSUES_GH"

# GraphQL shape: labels are .labels.nodes[].name, and /issues, /queue, /parked
# and /roadmap each read a different timeline/comment alias off the same node.
printf '%s' "$LABELS_JSON" | jq '{data: {repository: {issues: {
  totalCount: length,
  nodes: [.[] | {
    number,
    title: "issue \(.number)",
    createdAt: "2026-01-\(100 + .number | tostring | .[1:])T00:00:00Z",
    author: {login: "alice"},
    body: "body of \(.number)",
    labels: {nodes: [.labels[] | {name: .}]},
    milestone: {title: "backlog", dueOn: null},
    timelineItems: {nodes: []},
    linked: {nodes: []},
    mentioned: {nodes: []},
    comments: {nodes: []}}]}}}}' > "$FIX_GRAPHQL"

# Forgejo shape: snake_case due_on/created_at, author under .user.
printf '%s' "$LABELS_JSON" | jq '[.[] | {
  number,
  title: "issue \(.number)",
  labels: [.labels[] | {name: .}],
  milestone: {title: "backlog", due_on: null},
  created_at: "2026-01-\(100 + .number | tostring | .[1:])T00:00:00Z",
  user: {login: "alice"},
  body: "body of \(.number)"}]' > "$FIX_ISSUES_FJ"

printf '%s\n' '[{"number": 1, "title": "backlog", "due_on": null, "open_issues": 11}]' > "$WORK/ms.json"
printf '%s\n' '[]' > "$WORK/empty.json"

# Single-issue fixtures for the write paths. Each carries a milestone so the
# read-backs in unpark/promote have something to report.
issue_fixture() { # <file> <label json array>
  printf '{"number": 42, "title": "issue 42", "labels": %s, "milestone": {"title": "v1.2 · goal", "dueOn": null, "due_on": null}}\n' \
    "$2" > "$1"
}
issue_fixture "$WORK/issue-emoji-parked.json" '[{"name": "🧊 parked"}, {"name": "bug"}]'
issue_fixture "$WORK/issue-plain-parked.json" '[{"name": "parked"}]'
issue_fixture "$WORK/issue-both-parked.json"  '[{"name": "parked"}, {"name": "🧊 parked"}]'
issue_fixture "$WORK/issue-unparked.json"     '[{"name": "unparked"}]'
issue_fixture "$WORK/issue-emoji-roadmap.json" '[{"name": "🗺️ roadmap"}]'
issue_fixture "$WORK/issue-plain-roadmap.json" '[{"name": "roadmap"}]'

# --- stubs ------------------------------------------------------------------
#
# Every call is logged one bracket per argument — `gh [issue] [edit] [42]
# [--remove-label] [🧊 parked]` — because that is the only way the log can tell
# a correctly quoted "$name" from a word-split one: joining the arguments with a
# space (`"gh $*"`) renders `--remove-label "🧊 parked"` and the broken
# `--remove-label $name` identically, and word-splitting an emoji label is
# exactly the silent failure the commands warn about. Reads are served from
# fixtures through the real jq, so the command's own --jq filter is what is
# under test.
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
    "issue view 42 --json comments"*) jq -r "$jqf" "$FIX_COMMENTS" ;;
    "issue view 42 --json"*) jq -r "$jqf" "$FIX_ISSUE" ;;
    "issue comment"*|"issue edit"*) : ;;
    *) printf "unexpected gh call: %s\n" "$*" >&2; return 99 ;;
  esac
}
tea() {
  log_call tea "$@" >> "$LOG"
  case "$*" in
    *"/pulls?"*) printf "[]\n" ;;
    *"/milestones?"*) cat "$FIX_MS" ;;
    *"/comments"*) printf "[]\n" ;;
    *"/issues?"*) cat "$FIX_ISSUES" ;;
    *"/issues/"*) cat "$FIX_ISSUE" ;;
    "comment "*|"milestones issues add"*|"issues edit"*) : ;;
    *) printf "unexpected tea call: %s\n" "$*" >&2; return 99 ;;
  esac
}
'

# run <code> — runs code with the stubs; sets OUT, RC and LOG. $ISSUE, when set,
# replaces the single-issue fixture the write paths read back.
run() {
  LOG="$WORK/log.$RANDOM"; : > "$LOG"
  RC=0
  OUT="$(LOG="$LOG" FIX_MS="$WORK/ms.json" FIX_GRAPHQL="$FIX_GRAPHQL" \
    FIX_ISSUE="${ISSUE:-$WORK/issue-plain-parked.json}" \
    FIX_ISSUES="${ISSUES:-$FIX_ISSUES_GH}" FIX_COMMENTS="$WORK/empty.json" \
    bash -c "$STUBS$1" 2>&1)" || RC=$?
  fail_closed
}

# numbers <text> — the issue numbers at the start of a line, sorted.
numbers() { grep -oE '^[0-9]+' <<<"$1" | sort -n | paste -sd, -; }
# json_numbers <text> — the same, for the fences whose jq emits JSON objects.
json_numbers() {
  grep -oE '"number": *[0-9]+' <<<"$1" | grep -oE '[0-9]+' | sort -n | paste -sd, -
}
subst() { sed -e 's/<n>/42/g' -e 's/<reason>/waiting on vendor/g' -e 's/<milestone>/v1.2 · goal/g'; }
# unscoped — the doc's own "omit the milestone flag" form of a scoped fence.
unscoped() { sed -e '/-f ms=/d' -e '/--milestone "<resolved title>"/d'; }
# wipstate — the Forgejo fences of /issues and /parked list stash the WIP issue
# numbers in a fixed `/tmp/fj_wip.txt`; move it under $WORK so a run neither
# clobbers a developer's own file nor races a second runner.
wipstate() { sed -e "s|/tmp/fj_wip.txt|$WORK/fj_wip.txt|g"; }

# gh_listing <name> <expected numbers> <extractor> <code> — a GitHub list fence.
gh_listing() {
  section "$1"
  local want="$2" extract="$3"
  ISSUES="$FIX_ISSUES_GH" run "$4"
  ok "runs cleanly" "$OUT" test "$RC" -eq 0
  ok "lists exactly $want" "got: $("$extract" "$OUT")" test "$("$extract" "$OUT")" = "$want"
}

# fj_listing <name> <expected numbers> <code> — a Forgejo list fence. Forgejo
# has no GraphQL, so every one of them prints `<number> | ...` rows.
fj_listing() {
  section "$1"
  local want="$2"
  ISSUES="$FIX_ISSUES_FJ" run "$3"
  ok "runs cleanly" "$OUT" test "$RC" -eq 0
  ok "lists exactly $want" "got: $(numbers "$OUT")" test "$(numbers "$OUT")" = "$want"
}

# --- the four list commands exclude both spellings --------------------------

gh_listing "/issues — GitHub" 1,4,5,8 json_numbers \
  "$(fence "$CMDS/issues.md" GitHub 2 | unscoped)"
fj_listing "/issues — Forgejo" 1,4,5,8 \
  "$(blocks "$CMDS/issues.md" Forgejo Approach | wipstate)"
gh_listing "/queue — GitHub" 1,4,5,8 json_numbers \
  "$(fence "$CMDS/queue.md" GitHub 1)"
fj_listing "/queue — Forgejo" 1,4,5,8 \
  "$(fence "$CMDS/queue.md" Forgejo 1)"
gh_listing "/triage — GitHub" 1,4,5,8 numbers \
  "$(fence "$CMDS/triage.md" GitHub 2 | unscoped)"
fj_listing "/triage — Forgejo" 1,4,5,8 \
  "$(fence "$CMDS/triage.md" Forgejo 1)"
gh_listing "/milestone triage — GitHub" 1,4,5,8 numbers \
  "$(blocks "$CMDS/milestone.md" GitHub triage 1)"
fj_listing "/milestone triage — Forgejo" 1,4,5,8 \
  "$(blocks "$CMDS/milestone.md" Forgejo triage 1)"

# --- the two bucket commands include both spellings -------------------------
#
# 9-11 (`-parked`, `!parked`, `¬parked`) are in the parked bucket on purpose — see the fixture table.

gh_listing "/parked list — GitHub" 2,3,9,10,11 numbers \
  "$(blocks "$CMDS/parked.md" GitHub list)"
fj_listing "/parked list — Forgejo" 2,3,9,10,11 \
  "$(blocks "$CMDS/parked.md" Forgejo list 1 | wipstate)"
gh_listing "/roadmap list — GitHub" 6,7 numbers \
  "$(blocks "$CMDS/roadmap.md" GitHub list)"
fj_listing "/roadmap list — Forgejo" 6,7 \
  "$(blocks "$CMDS/roadmap.md" Forgejo list 1)"

# --- the removals strip the spelling the issue actually carries -------------

gh_unpark="$(blocks "$CMDS/parked.md" GitHub unpark 1 | subst)"
fj_unpark="$(blocks "$CMDS/parked.md" Forgejo unpark 1 | subst)"
gh_promote="$(blocks "$CMDS/roadmap.md" GitHub promote 1 | subst)"
fj_promote="$(blocks "$CMDS/roadmap.md" Forgejo promote 1 | subst)"

section "/parked unpark — GitHub, emoji spelling"
ISSUE="$WORK/issue-emoji-parked.json" run "$gh_unpark"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "removes the label the issue carries, as one argument" "$(cat "$LOG")" \
  grep -qFx 'gh [issue] [edit] [42] [--remove-label] [🧊 parked]' "$LOG"
no "does not remove a label the issue does not carry" "$(cat "$LOG")" \
  grep -qFx 'gh [issue] [edit] [42] [--remove-label] [parked]' "$LOG"
no "leaves the unrelated label alone" "$(cat "$LOG")" \
  grep -qF -- '[--remove-label] [bug]' "$LOG"

section "/parked unpark — GitHub, plain spelling"
ISSUE="$WORK/issue-plain-parked.json" run "$gh_unpark"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "removes the label the issue carries" "$(cat "$LOG")" \
  grep -qFx 'gh [issue] [edit] [42] [--remove-label] [parked]' "$LOG"

section "/parked unpark — GitHub, both spellings"
ISSUE="$WORK/issue-both-parked.json" run "$gh_unpark"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "removes the plain spelling" "$(cat "$LOG")" \
  grep -qFx 'gh [issue] [edit] [42] [--remove-label] [parked]' "$LOG"
ok "removes the emoji spelling too, as one argument" "$(cat "$LOG")" \
  grep -qFx 'gh [issue] [edit] [42] [--remove-label] [🧊 parked]' "$LOG"

section "/parked unpark — GitHub, lookalike only"
ISSUE="$WORK/issue-unparked.json" run "$gh_unpark"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
no "writes nothing when only unparked is present" "$(cat "$LOG")" \
  grep -qE '^gh \[issue\] \[edit\]' "$LOG"

section "/parked unpark — Forgejo, emoji spelling"
ISSUE="$WORK/issue-emoji-parked.json" run "$fj_unpark"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "removes the label the issue carries, as one argument" "$(cat "$LOG")" \
  grep -qFx 'tea [issues] [edit] [42] [--login] [git-home] [--remove-labels] [🧊 parked]' "$LOG"
no "does not remove a label the issue does not carry" "$(cat "$LOG")" \
  grep -qFx 'tea [issues] [edit] [42] [--login] [git-home] [--remove-labels] [parked]' "$LOG"

section "/parked unpark — Forgejo, lookalike only"
ISSUE="$WORK/issue-unparked.json" run "$fj_unpark"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
no "writes nothing when only unparked is present" "$(cat "$LOG")" \
  grep -qE '^tea \[issues\] \[edit\]' "$LOG"

section "/roadmap promote — GitHub, emoji spelling"
ISSUE="$WORK/issue-emoji-roadmap.json" run "$gh_promote"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "removes the label the issue carries, as one argument" "$(cat "$LOG")" \
  grep -qFx 'gh [issue] [edit] [42] [--remove-label] [🗺️ roadmap]' "$LOG"
ok "still schedules the milestone first" "$(cat "$LOG")" \
  grep -qF -- '[--milestone] [v1.2 · goal]' "$LOG"

section "/roadmap promote — GitHub, plain spelling"
ISSUE="$WORK/issue-plain-roadmap.json" run "$gh_promote"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "removes the label the issue carries" "$(cat "$LOG")" \
  grep -qFx 'gh [issue] [edit] [42] [--remove-label] [roadmap]' "$LOG"

section "/roadmap promote — Forgejo, emoji spelling"
ISSUE="$WORK/issue-emoji-roadmap.json" run "$fj_promote"
ok "runs cleanly" "$OUT" test "$RC" -eq 0
ok "removes the label the issue carries, as one argument" "$(cat "$LOG")" \
  grep -qFx 'tea [issues] [edit] [42] [--login] [git-home] [--remove-labels] [🗺️ roadmap]' "$LOG"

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
