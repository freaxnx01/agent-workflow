#!/usr/bin/env bash
#
# run-ai-stats-tests.sh — Layer-1 fixture tests for scripts/lib/ai-stats.sh.
#
# Drives the grading and rendering halves of ai-stats.sh from a curated records
# fixture via --from, so no network, no gh and no GitHub API are involved. The
# collection half (GraphQL) is covered by Layer 3, not here.
#
# Usage: tests/run-ai-stats-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/lib/ai-stats.sh"
FIXTURE="$ROOT/tests/fixtures/ai-stats-records.json"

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
  [[ -n "${2:-}" ]] && printf '    %s%s%s\n' "$C_DIM" "$2" "$C_OFF"
  return 0
}

assert_contains() {
  local hay="$1" needle="$2" name="$3"
  if [[ "$hay" == *"$needle"* ]]; then pass "$name"
  else fail "$name" "expected substring not found: $needle"; fi
}

assert_not_contains() {
  local hay="$1" needle="$2" name="$3"
  if [[ "$hay" != *"$needle"* ]]; then pass "$name"
  else fail "$name" "unexpected substring present: $needle"; fi
}

assert_eq() {
  local got="$1" want="$2" name="$3"
  if [[ "$got" == "$want" ]]; then pass "$name"
  else fail "$name" "want [$want], got [$got]"; fi
}

grade_of() {
  jq -r --argjson n "$2" '.[] | select(.issue == $n) | .grade' <<< "$1"
}

# --- shaping (the GraphQL half) ---------------------------------------------
#
# The grading tests below start from already-shaped records, so they never run
# shape_program -- and shipped-detection lives there. A record whose
# shipped_prs is already populated grades non-F without exercising the union at
# all, so this section drives shape_program directly from a raw-GraphQL fixture.
# The BASH_SOURCE guard in ai-stats.sh makes sourcing safe: main() does not run.

section "shaping — shipped detection (#319)"

# shellcheck source=../scripts/lib/ai-stats.sh disable=SC1091
source "$SCRIPT"

GRAPHQL_FIXTURE="$ROOT/tests/fixtures/ai-stats-graphql.json"
SHAPED="$(jq -rs --arg repo "acme/alpha" "$(shape_program)" "$GRAPHQL_FIXTURE" | jq -s '.')"

shipped_of() {
  jq -r --argjson n "$1" '.[] | select(.issue == $n) | .shipped_prs | tostring' <<< "$SHAPED"
}

assert_eq "$(shipped_of 201)" "[901]" \
  "a merged agent PR is found via ClosedEvent.closer with an empty reference list"
assert_eq "$(shipped_of 202)" "[902]" \
  "a PR named by BOTH sources is counted once, not twice"
assert_eq "$(shipped_of 203)" "[]" \
  "closed by hand with a null closer is not shipped"
assert_eq "$(shipped_of 204)" "[]" \
  "a ClosedEvent whose closer is a Commit is not shipped"
assert_eq "$(shipped_of 205)" "[]" \
  "an unmerged PR is not shipped, from either source"
assert_eq "$(shipped_of 206)" "[906]" \
  "the reference list still works on its own, for a human-authored PR"

assert_eq "$(jq -r 'length | tostring' <<< "$SHAPED")" "6" \
  "an issue that was never dispatched produces no record, however it closed"
assert_eq "$(jq -r '[.[] | select(.issue == 207)] | length | tostring' <<< "$SHAPED")" "0" \
  "issue 207 shipped but never carried ai-implement, so it is out of scope"

# The grade gates on shipped, so the union has to reach it end to end. This is
# what #319 actually cost: issues that shipped cleanly were reading F.
SHAPED_FILE="$(mktemp)"
trap 'rm -f "$SHAPED_FILE"' EXIT
printf '%s' "$SHAPED" > "$SHAPED_FILE"
SHAPED_GRADED="$(bash "$SCRIPT" --from "$SHAPED_FILE" --json)"

assert_eq "$(grade_of "$SHAPED_GRADED" 201)" "A" \
  "an agent-shipped issue grades A, not F — the defect #319 describes"
assert_eq "$(grade_of "$SHAPED_GRADED" 203)" "F" \
  "a genuinely unshipped issue still grades F — the guard is not weakened"

# --- shaping: the raw provenance inputs (#843) -------------------------------
#
# shape_program only COLLECTS these; grade_program derives lane/source from
# them in the next section. Splitting it that way is what lets a --from dump
# and these fixtures exercise the derivation with no network.

section "shaping — provenance inputs (#843)"

PROV_FIXTURE="$ROOT/tests/fixtures/ai-stats-graphql-provenance.json"
PROV="$(jq -rs --arg repo "acme/alpha" "$(shape_program)" "$PROV_FIXTURE" | jq -s '.')"

field_of() {
  jq -c --argjson n "$1" ".[] | select(.issue == \$n) | $2" <<< "$PROV"
}

assert_eq "$(field_of 301 '.enrichment')" '{"source":"interactive","mode":"full"}' \
  "the enriched-by line under ## Implementation Plan is read"
assert_eq "$(field_of 303 '.enrichment')" '{"source":"unknown","mode":"unknown"}' \
  "no marker reads unknown"
assert_eq "$(field_of 305 '.enrichment')" '{"source":"unknown","mode":"unknown"}' \
  "a marker above the plan heading does not count"
assert_eq "$(field_of 302 '[.dispatch_markers[].source]')" '["autopilot","autopilot"]' \
  "dispatched-by markers are collected from comments"
assert_eq "$(field_of 305 '[.dispatch_markers[].source]')" '["unknown"]' \
  "a marker value outside the set reads unknown"
assert_eq "$(field_of 305 '[.review_events[] | "\(.label):\(.added)"]')" \
  '["ai-review-ai-merge:true","ai-review-ai-merge:false"]' \
  "review label adds and removes are merged in time order"
assert_eq "$(field_of 301 '[.review_events[].label]')" '["ai-review-human-merge"]' \
  "ai-implement is not a review event"
assert_eq "$(field_of 301 '.label_events_capped')" 'false' \
  "a label-event page below the cap is not flagged as capped"

# A full label-event page means newer events were dropped, so "no review label
# seen" stops meaning "no review lane". Synthesised rather than committed as a
# fixture: the only thing under test is the node count at the cap.
CAPPED_PAGE="$(jq -n '{data:{repository:{issues:{nodes:[{
  number: 306, title: "capped", state: "OPEN", body: "",
  timelineItems: {nodes: [range(0;100) | {createdAt: "2026-11-01T10:00:00Z", label: {name: "ai-implement"}}]},
  unlabeledEvents: {nodes: []}, closedEvents: {nodes: []},
  closedByPullRequestsReferences: {nodes: []}, comments: {nodes: []}}]}}}}')"
assert_eq "$(jq -rs --arg repo "acme/alpha" "$(shape_program)" <<< "$CAPPED_PAGE" \
            | jq -c '.label_events_capped')" 'true' \
  "a full label-event page is flagged as capped"

# --- shaping: PRs and caused-by (#1099) --------------------------------------

section "shaping — PRs and caused-by (#1099)"

FAIL_FIXTURE="$ROOT/tests/fixtures/ai-stats-graphql-failures.json"
FAIL_RECORDS="$(jq -rs --arg repo "acme/alpha" "$(shape_program)" "$FAIL_FIXTURE" | jq -s '.')"
FAIL_BUGS="$(jq -rs --arg repo "acme/alpha" "$(bugs_program)" "$FAIL_FIXTURE" | jq -s '.')"
ATTACHED="$(jq -n --argjson r "$FAIL_RECORDS" --argjson b "$FAIL_BUGS" '{records:$r, bugs:$b}' | jq "$(attach_program)")"

rec() { jq -c --argjson n "$1" ".[] | select(.issue == \$n) | $2" <<< "$ATTACHED"; }
bug() { jq -c --argjson n "$1" '.[] | select(.issue == $n) | .causes' <<< "$FAIL_BUGS"; }

assert_eq "$(rec 501 .prs)" \
  '[{"repo":"acme/alpha","number":901,"created_at":"2026-11-01T10:30:00Z","merged_at":"2026-11-01T12:00:00Z"}]' \
  "a PR named by both sources yields one prs entry with its timestamps"
assert_eq "$(rec 501 .shipped_prs)" '[901]' "shipped_prs stays an array of numbers"
assert_eq "$(rec 502 '.prs[0].repo')" '"acme/beta"' "a PR in another repo keeps its own repo"
assert_eq "$(rec 503 .prs)" '[{"repo":"acme/alpha","number":903,"created_at":null,"merged_at":null}]' \
  "missing timestamps are null and the repo falls back to the scanned one"
assert_eq "$(jq -c 'map(.issue)' <<< "$FAIL_BUGS")" '[510,511,512,513,515]' \
  "fix titles and the bug label make a bug issue, a chore does not"
assert_eq "$(bug 510)" '["acme/alpha#901"]' "a marker is read and lower-cased"
assert_eq "$(bug 511)" '["acme/alpha#501","acme/beta#902"]' "several markers are read, CRLF included"
assert_eq "$(bug 512)" '[]' "a ref without owner/repo is not a marker"
assert_eq "$(bug 513)" '[]' "a marker in prose or below an enrich heading is ignored"
assert_eq "$(bug 515)" '[]' "a null body is an unmarked bug"
assert_eq "$(rec 501 '[.failure_refs[].ref]')" '["acme/alpha#510","acme/alpha#511"]' \
  "a cause may name the PR or the issue it closed"
assert_eq "$(rec 502 .failure_refs)" \
  '[{"ref":"acme/alpha#511","at":"2026-11-06T10:00:00Z","merged_at":"2026-11-01T12:00:00Z"}]' \
  "a cross-repo cause is matched on the PR's repo"
assert_eq "$(rec 503 .failure_refs)" '[]' "no marker, no failure ref"

# shellcheck disable=SC2329,SC2034  # gh and REPOS are used by collect(), sourced from ai-stats.sh
COLLECTED="$(gh() { cat "$FAIL_FIXTURE"; }; REPOS=(acme/alpha); collect)"
assert_eq "$(jq -c '[(.records | length), (.bugs | length)]' <<< "$COLLECTED")" '[3,5]' \
  "collect returns records and bugs from one read of the pages"

# --- derivation: lane, source, enrichment (#843) -----------------------------

section "derivation — lane, source, enrichment (#843)"

PROV_FILE="$(mktemp)"
printf '%s' "$PROV" > "$PROV_FILE"
PROV_GRADED="$(bash "$SCRIPT" --from "$PROV_FILE" --json)"
rm -f "$PROV_FILE"

g() { jq -c --argjson n "$1" ".[] | select(.issue == \$n) | $2" <<< "$PROV_GRADED"; }

assert_eq "$(g 301 '[.lane,.source,.enrichment_source,.enrichment_mode]')" \
  '["human-merge","manual","interactive","full"]' \
  "a /gh:implement dispatch: review label added 5s later still counts"
assert_eq "$(g 302 '[.dispatch_events[] | "\(.lane)/\(.source)"]')" \
  '["ai-merge/autopilot","ai-merge/autopilot"]' \
  "a redispatch with the review label already on keeps its lane"
assert_eq "$(g 303 '[.lane,.source,.enrichment_source]')" '["none","unknown","unknown"]' \
  "no review label is none; no marker is unknown"

# `none` is a claim ("deliberately no review lane"), so it may only be made from
# a complete page. On a capped page an unseen review label may simply have been
# dropped, and the closed value set says that reads unknown, never a guess.
capped_lane() {
  local file; file="$(mktemp)"
  jq -n --argjson capped "$1" '[{repo:"acme/alpha", issue:306, title:"t", state:"OPEN",
    dispatches:["2026-11-01T10:00:00Z"], shipped_prs:[], runs:[],
    review_events:[], label_events_capped:$capped, dispatch_markers:[],
    enrichment:{source:"unknown",mode:"unknown"}}]' > "$file"
  bash "$SCRIPT" --from "$file" --json | jq -r '.[0].lane'
  rm -f "$file"
}
assert_eq "$(capped_lane true)" "unknown" \
  "no review label on a capped page reads unknown, not none"
assert_eq "$(capped_lane false)" "none" \
  "no review label on a complete page still reads none"
assert_eq "$(g 304 '[.lane,.source]')" '["human-merge","unknown"]' \
  "human-merge wins over ai-merge; a marker 2h before the dispatch is an orphan"
assert_eq "$(g 305 '[.dispatch_events[].lane]')" '["ai-merge","none"]' \
  "an unlabel between dispatches changes the second dispatch's lane"
assert_eq "$(g 302 '[.dispatched_at,.last_dispatched_at]')" \
  '["2026-11-01T10:00:02Z","2026-11-01T12:00:00Z"]' \
  "records carry first and last dispatch timestamps"
assert_eq "$(g 302 '.dispatches | length')" "2" "dispatches stays a timestamp array"

# A hand-edited or third-party dump may list dispatches out of order. first/last
# and lane/source must still describe the same (chronologically last) dispatch.
UNSORTED_FILE="$(mktemp)"
jq -n '[{repo:"acme/alpha", issue:307, title:"t", state:"OPEN",
  dispatches:["2026-11-01T12:00:00Z","2026-11-01T10:00:00Z"], shipped_prs:[], runs:[],
  review_events:[{at:"2026-11-01T11:00:00Z", label:"ai-review-ai-merge", added:true}],
  label_events_capped:false, dispatch_markers:[], enrichment:{source:"unknown",mode:"unknown"}}]' > "$UNSORTED_FILE"
assert_eq "$(bash "$SCRIPT" --from "$UNSORTED_FILE" --json \
              | jq -c '.[0] | [.dispatched_at, .last_dispatched_at, .lane]')" \
  '["2026-11-01T10:00:00Z","2026-11-01T12:00:00Z","ai-merge"]' \
  "out-of-order dispatches still yield first/last and a lane from the last one"
rm -f "$UNSORTED_FILE"

# A dump taken before #843 has none of the raw inputs. It must still grade
# exactly as it did, with every new field reading unknown — never guessed.
OLD="$(bash "$SCRIPT" --from "$FIXTURE" --json)"
assert_eq "$(jq -c '.[] | select(.issue == 1) | [.lane,.source,.enrichment_source,.enrichment_mode,(.dispatch_events|length)]' <<< "$OLD")" \
  '["unknown","unknown","unknown","unknown",1]' \
  "a dump from before #843 grades with every new field unknown"
assert_eq "$(grade_of "$OLD" 1)" "A" "old dumps still grade as before"

# --- derivation: lead time and failure (#1099) -------------------------------

section "derivation — lead time and failure (#1099)"

derive() { # <record overrides as JSON> [extra ai-stats args...] -> the five fields
  local file overrides="$1"; shift; file="$(mktemp)"
  jq -n --argjson o "$overrides" '[{repo:"acme/alpha", issue:1, title:"t", state:"CLOSED",
    dispatches:["2026-11-01T10:00:00Z"], shipped_prs:[901], runs:[],
    prs:[{repo:"acme/alpha",number:901,created_at:"2026-11-01T10:30:00Z",merged_at:"2026-11-01T12:00:00Z"}],
    failure_refs:[]} + $o]' > "$file"
  AI_STATS_NOW="${NOW:-2026-12-01T00:00:00Z}" bash "$SCRIPT" --from "$file" --json "$@" \
    | jq -c '.[0] | [.dispatch_to_pr_s, .pr_to_merge_s, .failure, .failure_window, .failed_by]'
  rm -f "$file"
}
ref_at() { printf '{"failure_refs":[{"ref":"acme/alpha#9","at":"%s","merged_at":"2026-11-01T12:00:00Z"}]}' "$1"; }

assert_eq "$(derive '{}')" '[1800,5400,"none","closed",[]]' "shipped, window closed, no known failure"
assert_eq "$(derive "$(ref_at 2026-11-05T10:00:00Z)")" '[1800,5400,"failed","closed",["acme/alpha#9"]]' \
  "a bug opened inside the window is a failure"
assert_eq "$(derive "$(ref_at 2026-11-15T12:00:00Z)")" '[1800,5400,"failed","closed",["acme/alpha#9"]]' \
  "exactly 14 days still counts"
assert_eq "$(derive "$(ref_at 2026-11-15T12:00:01Z)")" '[1800,5400,"none","closed",[]]' \
  "one second later does not"
assert_eq "$(derive "$(ref_at 2026-11-01T11:00:00Z)")" '[1800,5400,"none","closed",[]]' \
  "a bug opened before the merge does not count"
assert_eq "$(NOW=2026-11-05T00:00:00Z derive '{}')" '[1800,5400,"none","open",[]]' \
  "a recent merge has an open window"
assert_eq "$(derive '{"prs":[
    {"repo":"acme/alpha","number":901,"created_at":"2026-11-01T10:30:00Z","merged_at":"2026-11-01T12:00:00Z"},
    {"repo":"acme/alpha","number":902,"created_at":"2026-11-01T11:00:00Z","merged_at":"2026-11-01T13:30:00Z"}]}')" \
  '[1800,10800,"none","closed",[]]' "several PRs: earliest creation, latest merge"
assert_eq "$(derive '{"dispatches":["2026-11-01T10:00:00Z","2026-11-01T10:20:00Z"]}' --since 2026-11-01T10:10:00Z)" \
  '[1800,5400,"none","closed",[]]' "--since does not move the start of the lead time"
assert_eq "$(derive '{"prs":[{"repo":"acme/alpha","number":901,"created_at":null,"merged_at":null}]}')" \
  '[null,null,"unknown","unknown",[]]' "missing timestamps read unknown"
assert_eq "$(derive '{"dispatches":["2026-11-01T11:00:00Z"]}')" '[null,5400,"none","closed",[]]' \
  "a PR older than the first dispatch has no dispatch-to-PR time"
assert_eq "$(derive '{"shipped_prs":[],"prs":[]}')" '[null,null,"unknown","unknown",[]]' \
  "an unshipped issue has no lead time and no failure state"
assert_eq "$(jq -c '.[] | select(.issue == 1 and .repo == "acme/alpha")
    | [.dispatch_to_pr_s,.pr_to_merge_s,.failure,.failure_window,.failed_by]' <<< "$OLD")" \
  '[null,null,"unknown","unknown",[]]' "a dump from before #1099 reads unknown throughout"

# --- report rendering: the provenance tables (#843) --------------------------
#
# The main report fixture predates #843, so every provenance field reads unknown
# and each table renders one row at most. These render from records that carry
# real values, and compare whole rows: the section headings are emitted
# unconditionally, so asserting on them proves nothing about group_rows.

section "report rendering — provenance tables (#843)"

# The data rows of one "## <heading>" table: lines starting "| " after the
# header + separator, up to the next heading.
table_rows() {
  awk -v h="## $2" '
    $0 == h { on = 1; next }
    on && /^## / { exit }
    on && /^\| / && !/^\| (Lane|Source|Enrichment source) \|/ { print }
  ' <<< "$1"
}

# 1) the derivation fixture above: five issues, none shipped, all cost 0.
PROV_FILE="$(mktemp)"
printf '%s' "$PROV" > "$PROV_FILE"
PROV_REPORT="$(bash "$SCRIPT" --from "$PROV_FILE" --limit all)"
rm -f "$PROV_FILE"

assert_eq "$(table_rows "$PROV_REPORT" "By lane")" \
"| ai-merge | 1 | 0 | 0% | 2 | \$0.00 |
| human-merge | 2 | 0 | 0% | 1 | \$0.00 |
| none | 2 | 0 | 0% | 1.5 | \$0.00 |" \
  "By lane: one row per populated lane, in set order, with correct counts"
assert_eq "$(table_rows "$PROV_REPORT" "By source")" \
"| manual | 1 | 0 | 0% | 1 | \$0.00 |
| autopilot | 1 | 0 | 0% | 2 | \$0.00 |
| unknown | 3 | 0 | 0% | 1.3 | \$0.00 |" \
  "By source: populated buckets only — bridge is empty and skipped"
assert_eq "$(table_rows "$PROV_REPORT" "By enrichment source")" \
"| autopilot | 1 | 0 | 0% | 2 | \$0.00 |
| interactive | 1 | 0 | 0% | 1 | \$0.00 |
| unknown | 3 | 0 | 0% | 1.3 | \$0.00 |" \
  "By enrichment source: populated buckets only — headless is empty and skipped"
assert_not_contains "$(table_rows "$PROV_REPORT" "By lane")" "| unknown |" \
  "By lane: an empty unknown bucket is skipped"

# 2) shipped issues and real costs, to pin the Shipped, Rate and Cost columns.
MONEY_FILE="$(mktemp)"
jq -n '
  def rec($n; $label; $src; $enr; $ships; $disp; $cost): {
    repo: "acme/alpha", issue: $n, title: "t\($n)", state: "OPEN",
    dispatches: $disp, shipped_prs: (if $ships then [$n] else [] end),
    runs: [{at: "2026-11-02T10:05:00Z", ok: $ships, reason: "x", agent: "claude",
            model: "m", turns: 1, cost: $cost, plan: "enriched"}],
    review_events: [{at: "2026-11-02T09:00:00Z", label: $label, added: true}],
    label_events_capped: false,
    dispatch_markers: [ $disp[] | {at: ., source: $src} ],
    enrichment: {source: $enr, mode: "full"}};
  [ rec(401; "ai-review-human-merge"; "manual";    "interactive"; true;  ["2026-11-02T10:00:00Z"]; 1.25),
    rec(402; "ai-review-human-merge"; "manual";    "interactive"; false; ["2026-11-02T10:00:00Z","2026-11-02T11:00:00Z"]; 2.5),
    rec(403; "ai-review-ai-merge";    "autopilot"; "autopilot";   true;  ["2026-11-02T10:00:00Z"]; 0.5) ]' > "$MONEY_FILE"
MONEY_REPORT="$(bash "$SCRIPT" --from "$MONEY_FILE" --limit all)"
rm -f "$MONEY_FILE"

assert_eq "$(table_rows "$MONEY_REPORT" "By lane")" \
"| ai-merge | 1 | 1 | 100% | 1 | \$0.50 |
| human-merge | 2 | 1 | 50% | 1.5 | \$3.75 |" \
  "By lane: shipped count, rate, mean attempts and summed cost are right"
assert_eq "$(table_rows "$MONEY_REPORT" "By source")" \
"| manual | 2 | 1 | 50% | 1.5 | \$3.75 |
| autopilot | 1 | 1 | 100% | 1 | \$0.50 |" \
  "By source: manual vs autopilot split with correct sums"
assert_eq "$(table_rows "$MONEY_REPORT" "By enrichment source")" \
"| autopilot | 1 | 1 | 100% | 1 | \$0.50 |
| interactive | 2 | 1 | 50% | 1.5 | \$3.75 |" \
  "By enrichment source: autopilot vs interactive split with correct sums"

# --- grading ----------------------------------------------------------------

section "grading"

GRADED="$(bash "$SCRIPT" --from "$FIXTURE" --json)"

assert_eq "$(grade_of "$GRADED" 1)" "A" "shipped on one cheap attempt grades A"
assert_eq "$(grade_of "$GRADED" 2)" "B" "shipped on the second attempt grades B"
assert_eq "$(grade_of "$GRADED" 3)" "B" "one attempt over the cheap threshold grades B"
assert_eq "$(grade_of "$GRADED" 4)" "C" "shipped on the third attempt grades C"
assert_eq "$(grade_of "$GRADED" 5)" "D" "shipped but costly grades D"
assert_eq "$(grade_of "$GRADED" 6)" "F" "never shipped grades F"

assert_eq "$(jq -r '.[] | select(.issue == 4) | .attempts | tostring' <<< "$GRADED")" "3" \
  "attempts counts every ai-implement label event"
assert_eq "$(jq -r '.[] | select(.issue == 4) | .cost | tostring' <<< "$GRADED")" "0.4" \
  "cost sums every run report on the issue"

# --- --since windowing ------------------------------------------------------

section "--since windowing"

WINDOWED="$(bash "$SCRIPT" --from "$FIXTURE" --since 2026-08-01 --json)"

assert_eq "$(jq -r 'length | tostring' <<< "$WINDOWED")" "6" \
  "--since drops issues whose dispatches all predate the window"
assert_not_contains "$WINDOWED" "claude-haiku-4-5" \
  "--since drops the run reports of excluded issues"

# --- report rendering -------------------------------------------------------

section "report rendering"

REPORT="$(bash "$SCRIPT" --from "$FIXTURE" --limit all)"

assert_contains "$REPORT" "**Repos:** 2"        "report counts distinct repos"
assert_contains "$REPORT" "**Issues:** 7"       "report counts dispatched issues"
assert_contains "$REPORT" "**Dispatches:** 11"  "report counts dispatch attempts"
assert_contains "$REPORT" "**Shipped:** 5"      "report counts shipped issues"
assert_contains "$REPORT" "| Issue shipped | 71% (5/7) |" "report derives the issue ship rate"
assert_contains "$REPORT" "| Per dispatch shipped | 45% (5/11) |" "report derives the per-dispatch rate"
assert_contains "$REPORT" "| A | 1 |"           "grade table counts A issues"
assert_contains "$REPORT" "| F | 2 |"           "grade table counts F issues"
assert_contains "$REPORT" "| claude |"          "agent table lists claude"
assert_contains "$REPORT" "| opencode |"        "agent table lists opencode"
assert_contains "$REPORT" "| openai/gpt-oss-120b |" "model table lists the OpenRouter model"
assert_contains "$REPORT" "acme/beta#5"         "per-issue table names repo and issue"

# Money is always rendered with two decimals — $0.4 / $12.8 read as truncated.
# shellcheck disable=SC2016  # literal dollar amounts, not expansions
assert_contains "$REPORT" '$0.40'               "money renders trailing cents"
# shellcheck disable=SC2016  # literal dollar amounts, not expansions
assert_not_contains "$REPORT" '$0.4 '           "money never renders a single decimal"

# --- report rendering: lead time and failure (#1099) -------------------------

section "report rendering — lead time and failure (#1099)"

DORA_FILE="$(mktemp)"
jq -n '
  def rec($n; $lane; $merged; $refs): {repo:"acme/alpha", issue:$n, title:"t", state:"CLOSED",
    dispatches:["2026-11-01T10:00:00Z"], shipped_prs:[$n], runs:[],
    prs:[{repo:"acme/alpha", number:$n, created_at:"2026-11-01T10:10:00Z", merged_at:$merged}],
    failure_refs:[$refs[] | {ref:"acme/alpha#99", at:., merged_at:$merged}],
    review_events:[{at:"2026-11-01T09:00:00Z", label:$lane, added:true}],
    label_events_capped:false, dispatch_markers:[]};
  [ rec(1; "ai-review-ai-merge";    "2026-11-01T11:10:00Z"; []),
    rec(2; "ai-review-ai-merge";    "2026-11-01T12:10:00Z"; ["2026-11-02T00:00:00Z"]),
    rec(3; "ai-review-ai-merge";    "2026-11-25T10:10:00Z"; ["2026-11-26T00:00:00Z"]),
    rec(4; "ai-review-human-merge"; "2026-11-04T10:10:00Z"; []),
    rec(5; "ai-review-human-merge"; null;                   []),
    (rec(6; "ai-review-human-merge"; "2026-11-04T10:10:00Z"; []) | del(.failure_refs)) ]' > "$DORA_FILE"
DORA_REPORT="$(AI_STATS_NOW=2026-12-01T00:00:00Z bash "$SCRIPT" --from "$DORA_FILE")"
rm -f "$DORA_FILE"

assert_contains "$DORA_REPORT" "| Dispatch → PR opened | 10m | 10m | 5 | 1 |" "lead time: first segment, one unknown"
assert_contains "$DORA_REPORT" "| PR opened → merged | 3d | 24d | 5 | 1 |"     "lead time: second segment"
assert_contains "$DORA_REPORT" "| ai-merge | 1 | 2 | 50% | 1 (1) | 0 |"        "failure rate counts closed windows only"
assert_contains "$DORA_REPORT" "| human-merge | 0 | 1 | 0% | 0 (0) | 2 |"      "unknown stays out of the rate"
assert_contains "$DORA_REPORT" "Unmarked bug issues: not recorded in this dump" "--from has no bug count"

assert_contains "$REPORT" "| Dispatch → PR opened | - | - | 0 | 5 |" "an old dump renders with unknown lead times"

# shellcheck disable=SC2329  # gh is used by collect(), sourced from ai-stats.sh
LIVE_REPORT="$(gh() { cat "$FAIL_FIXTURE"; }; AI_STATS_NOW=2026-12-01T00:00:00Z main --repo acme/alpha)"
assert_contains "$LIVE_REPORT" "Unmarked bug issues: 3 of 5" "a live report counts bugs without a valid marker"
# shellcheck disable=SC2329  # gh is used by collect(), sourced from ai-stats.sh
LIVE_SINCE="$(gh() { cat "$FAIL_FIXTURE"; }; AI_STATS_NOW=2026-12-01T00:00:00Z main --repo acme/alpha --since 2026-11-06)"
assert_contains "$LIVE_SINCE" "Unmarked bug issues: 3 of 4" "--since applies to the bug issue's creation date"

# Linux caps a single argument at 128 KiB. Two real repos already exceed that,
# so records and bugs must reach jq through files, never through --argjson.
BIG_FIXTURE="$(mktemp)"
jq -c '.data.repository.issues.nodes |= [range(0; 400) as $k | .[]
         | .number += $k * 1000 | if $k > 0 then .body = null else . end]' \
  "$FAIL_FIXTURE" > "$BIG_FIXTURE"
# shellcheck disable=SC2317,SC2329  # gh is a mock, called inside main
BIG_REPORT="$(gh() { cat "$BIG_FIXTURE"; }; AI_STATS_NOW=2026-12-01T00:00:00Z main --repo acme/alpha 2>&1)" || true
rm -f "$BIG_FIXTURE"
assert_contains "$BIG_REPORT" "**Issues:** 1200" "collection survives more data than one argument can hold"
assert_contains "$BIG_REPORT" "Unmarked bug issues: 1998 of 2000" "the bug list survives it too"

# gh prints the pages it already has before a later page fails.
PARTIAL_ERR="$(mktemp)"
# shellcheck disable=SC2317,SC2329  # gh is a mock, called inside main
PARTIAL_REPORT="$(gh() { cat "$FAIL_FIXTURE"; printf '{"data":{"repository":null}}\n{"data":'; return 1; }
  AI_STATS_NOW=2026-12-01T00:00:00Z main --repo acme/alpha 2>"$PARTIAL_ERR")" || true
assert_contains "$PARTIAL_REPORT" "**Issues:** 3" "a failure on a later page keeps the pages already read"
assert_contains "$PARTIAL_REPORT" "Unmarked bug issues: 3 of 5" "and keeps their bug issues"
assert_contains "$(cat "$PARTIAL_ERR")" "acme/alpha" "and warns that the repo is incomplete"
rm -f "$PARTIAL_ERR"

EMPTY_FILE="$(mktemp)"; echo '[]' > "$EMPTY_FILE"
assert_contains "$(bash "$SCRIPT" --from "$EMPTY_FILE")" "| PR opened → merged | - | - | 0 | 0 |" "no records, no division error"
rm -f "$EMPTY_FILE"

# --- enrichment correlation -------------------------------------------------

section "enrichment correlation"

assert_contains "$REPORT" "## By lane"              "report has a lane table"
assert_contains "$REPORT" "## By source"            "report has a source table"
assert_contains "$REPORT" "## By enrichment source" "report has an enrichment-source table"
assert_contains "$REPORT" "| unknown |"             "old records land in the unknown rows"

assert_contains "$REPORT" "## By enrichment"  "report has an enrichment section"
assert_contains "$REPORT" "| enriched |"      "enrichment table lists enriched issues"
assert_contains "$REPORT" "| none |"          "enrichment table lists unenriched issues"
assert_contains "$REPORT" "| unknown |"       "runs predating the Plan stamp are counted separately"

assert_eq "$(bash "$SCRIPT" --from "$FIXTURE" --json \
              | jq -r '.[] | select(.issue == 1) | .plan')" "enriched" \
  "an issue whose run reported a plan is marked enriched"
assert_eq "$(bash "$SCRIPT" --from "$FIXTURE" --json \
              | jq -r '.[] | select(.issue == 6) | .plan')" "none" \
  "an issue whose run reported no plan is marked none"
assert_eq "$(bash "$SCRIPT" --from "$FIXTURE" --json \
              | jq -r '.[] | select(.issue == 3) | .plan')" "unknown" \
  "an issue with no Plan field is marked unknown"

# --- repo exclusion ---------------------------------------------------------

section "repo exclusion"

# A sandbox repo exists to absorb failed runs; counting its zeroes drags every
# fleet number down for no signal. Excluded by default, but reported, never
# silently dropped.
assert_not_contains "$REPORT" "acme/demo-sandbox#8" "sandbox issues stay out of the per-issue table"
assert_contains "$REPORT" "## Excluded"             "excluded repos get their own section"
assert_contains "$REPORT" "acme/demo-sandbox"       "the excluded repo is named"
assert_contains "$REPORT" "3 dispatches"            "the excluded repo's dispatches are still reported"

KEPT_JSON="$(bash "$SCRIPT" --from "$FIXTURE" --json)"
assert_eq "$(jq -r '[.[] | select(.repo == "acme/demo-sandbox")] | length | tostring' <<< "$KEPT_JSON")" "0" \
  "--json emits only the kept records"

ALL_REPOS="$(bash "$SCRIPT" --from "$FIXTURE" --no-exclude)"
assert_contains "$ALL_REPOS" "**Repos:** 3"        "--no-exclude counts the sandbox"
assert_contains "$ALL_REPOS" "**Dispatches:** 14"  "--no-exclude counts the sandbox dispatches"
assert_not_contains "$ALL_REPOS" "## Excluded"     "--no-exclude has nothing to exclude"

CUSTOM="$(bash "$SCRIPT" --from "$FIXTURE" --exclude 'beta')"
assert_contains "$CUSTOM" "**Repos:** 2"           "--exclude replaces the default globs"
assert_contains "$CUSTOM" "acme/beta"              "--exclude names what it dropped"
assert_contains "$CUSTOM" "acme/demo-sandbox#8"    "--exclude 'beta' lets the sandbox back in"

# A repo named explicitly on the command line always counts, glob or not.
NAMED="$(bash "$SCRIPT" --from "$FIXTURE" --repo acme/demo-sandbox)"
assert_contains "$NAMED" "acme/demo-sandbox#8"     "an explicitly named repo is never excluded"

# --- row limit --------------------------------------------------------------

section "row limit"

LIMITED="$(bash "$SCRIPT" --from "$FIXTURE" --limit 2)"
assert_eq "$(awk '/^## Per issue/{f=1} f && /^\| [A-F] \|/{n++} END{print n+0}' <<< "$LIMITED")" "2" \
  "--limit caps the per-issue table"

# --- usage errors -----------------------------------------------------------

section "usage errors"

set +e
bash "$SCRIPT" --nope >/dev/null 2>&1; rc_unknown=$?
bash "$SCRIPT" --from /nonexistent.json >/dev/null 2>&1; rc_missing=$?
set -e
assert_eq "$rc_unknown" "2" "unknown option exits 2"
assert_eq "$rc_missing" "2" "unreadable --from file exits 2"

# --help prints this file's own header. A hardcoded line range silently
# truncates the moment the header grows, which is exactly what adding the
# provenance notes did (#843) — pin both edges of the documented set instead.
HELP="$(bash "$SCRIPT" --help)"
assert_contains "$HELP" "--since <spec>"   "--help documents the options"
assert_contains "$HELP" "4  no repo could be determined" \
  "--help reaches the last exit code (range not truncated)"
assert_not_contains "$HELP" "set -euo pipefail" \
  "--help stops at the header (no code leaked)"

# --- summary ----------------------------------------------------------------

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf '  - %s\n' "$n"; done
  exit 1
fi
