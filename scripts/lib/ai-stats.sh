#!/usr/bin/env bash
#
# ai-stats.sh — ai-implement dispatch statistics across one or many repos.
#
# Reconstructs every ai-implement dispatch from two GitHub sources that the
# pipeline already writes, so no extra bookkeeping is needed:
#
#   1. `ai-implement` LabeledEvent timeline entries  → one per dispatch attempt
#   2. `## ai-implement run` issue comments          → outcome, agent, model,
#      turns and cost per attempt (rendered by scripts/post-run-report.sh)
#
# An issue "shipped" when a pull request that closed it was merged. That is read
# from TWO sources and unioned, because neither alone is complete:
#
#   ClosedEvent.closer                 catches a PR authored by app/github-actions,
#                                      for which GitHub forms NO closing reference —
#                                      i.e. every PR this pipeline opens (#319).
#   closedByPullRequestsReferences     catches an issue closed by hand that a merged
#                                      PR still points at.
#
# Three further raw inputs carry dispatch provenance (#843). They are collected
# here and derived into lane / source / enrichment_source in grade_program, so a
# `--from` dump and the fixtures exercise the derivation without the network:
#
#   review_events     review-label Labeled/Unlabeled history → the dispatch LANE
#   dispatch_markers  `<!-- dispatched-by: … -->` comments    → WHO dispatched
#   enrichment        `<!-- enriched-by: …; mode: … -->` under the issue body's
#                     `## Implementation Plan`                → HOW the plan was made
#
# Comments are read `last:100`, not `first:60`: each dispatch now adds a marker
# comment, which on a churned issue would push the run reports out of a
# first-60 window — and the newest comments are the ones this report needs.
#
# That leaves the two windows paging in OPPOSITE directions: label events are
# `first:100` (oldest-biased), comments `last:100` (newest-biased). On an issue
# past BOTH caps the per-issue row mixes two disjoint stretches of the timeline
# — `attempts` counts the oldest label events while `cost`, `ok`/`bad`, `model`
# and `grade` come from the newest run reports, so cost-per-attempt is not a
# ratio of the same dispatches. Both caps are deliberate and each is right for
# its own side (an early dispatch is still a dispatch; a stale run report is
# not), so the asymmetry is documented rather than resolved: an issue with 100+
# label events AND 100+ comments is far past the point where a per-issue grade
# means anything.
#
# The ClosedEvent selection is aliased and queried separately with `last:`, not
# folded into the LABELED_EVENT window: a ClosedEvent is late in an issue's
# timeline, so sharing a `first:100` page with label events would let a heavily
# relabelled issue push the closer off the page and silently reintroduce the
# undercount.
#
# Two more raw inputs feed lead time and the change failure rate (#1099):
#
#   prs           the same PRs as shipped_prs, carrying created_at/merged_at
#   failure_refs  bug issues whose `<!-- caused-by: owner/repo#N -->` marker
#                 names this record's own issue or one of its prs
#
# failure_refs is attached by a second pass (attach_program), after every
# repo's bug issues (bugs_program) have been collected: a cause naming a PR in
# a DIFFERENT repo still has to resolve, so it cannot be computed per-repo.
#
# Usage:
#   ai-stats.sh                      # current repo (from git remote)
#   ai-stats.sh --repo owner/name    # a named repo (repeatable)
#   ai-stats.sh --all                # every repo under --owner
#   ai-stats.sh --since 30d          # only dispatches in the last 30 days
#   ai-stats.sh --json               # raw per-issue records, no report
#   ai-stats.sh --from records.json  # render a previously collected --json dump
#
# Options:
#   --repo <owner/name>  Repo to scan. Repeatable. Default: the current clone.
#   --all                Scan every non-archived repo under --owner.
#   --owner <login>      Owner for --all. Default: the authenticated gh user.
#   --since <spec>       ISO date (2026-08-01) or Nd / Nw / Nm relative window.
#   --json               Emit the collected records as JSON and exit.
#   --from <file>        Skip collection; render the report from <file>.
#   --limit <n>          Rows in the per-issue table. Default 40. `all` for every row.
#   --exclude <glob>     Drop repos matching <glob> from the totals. Repeatable.
#                        Default: *-sandbox — a sandbox exists to absorb failed
#                        runs, so its zeroes are noise, not signal. Excluded
#                        repos are still listed at the foot of the report.
#   --no-exclude         Keep every repo, including the defaults above.
#
# Env:
#   AI_STATS_NOW  ISO time to use as "now" when deriving the change failure
#                 rate's 14-day window. Test seam; defaults to the real time.
#
# Requires: gh (authenticated), jq.
#
# Exit codes:
#   0  success
#   2  usage error
#   3  missing dependency (gh or jq)
#   4  no repo could be determined
set -euo pipefail
IFS=$'\n\t'

OWNER=''
SINCE=''
OUTPUT_JSON=0
FROM_FILE=''
ROW_LIMIT=40
SCAN_ALL=0
REPOS=()
EXCLUDES=('*-sandbox')
EXCLUDES_CLEARED=0

die() { printf 'error: %s\n' "$1" >&2; exit "${2:-2}"; }

# --- argument parsing -------------------------------------------------------

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo)  [[ -n "${2:-}" ]] || die "--repo needs owner/name"; REPOS+=("$2"); shift 2 ;;
      --all)   SCAN_ALL=1; shift ;;
      --owner) [[ -n "${2:-}" ]] || die "--owner needs a login"; OWNER="$2"; shift 2 ;;
      --since) [[ -n "${2:-}" ]] || die "--since needs a date or Nd/Nw/Nm"; SINCE="$(to_iso_date "$2")"; shift 2 ;;
      --json)  OUTPUT_JSON=1; shift ;;
      --from)  [[ -r "${2:-}" ]] || die "--from file not readable: ${2:-}"; FROM_FILE="$2"; shift 2 ;;
      --limit) [[ -n "${2:-}" ]] || die "--limit needs a number or 'all'"; ROW_LIMIT="$2"; shift 2 ;;
      --exclude)
        [[ -n "${2:-}" ]] || die "--exclude needs a glob"
        (( EXCLUDES_CLEARED )) || { EXCLUDES=(); EXCLUDES_CLEARED=1; }
        EXCLUDES+=("$2"); shift 2 ;;
      --no-exclude) EXCLUDES=(); EXCLUDES_CLEARED=1; shift ;;
      # The whole header, stopping at the first line that is not a comment. A
      # hardcoded line range silently truncated the options list the moment the
      # header grew (#843).
      -h|--help) awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
      *) die "unknown option: $1" ;;
    esac
  done
}

to_iso_date() {
  local spec="$1"
  case "$spec" in
    *d) date -u -d "${spec%d} days ago"   +%Y-%m-%d ;;
    *w) date -u -d "${spec%w} weeks ago"  +%Y-%m-%d ;;
    *m) date -u -d "${spec%m} months ago" +%Y-%m-%d ;;
    *)  printf '%s' "$spec" ;;
  esac
}

require_tools() {
  command -v gh >/dev/null 2>&1 || die "gh CLI not found" 3
  command -v jq >/dev/null 2>&1 || die "jq not found" 3
}

# --- repo discovery ---------------------------------------------------------

current_repo() {
  gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null || true
}

# Repos worth scanning are the ones that carry the `ai-implement` label at all;
# asking for the label by exact name is the only cheap pre-filter (the GraphQL
# `labels(query:)` search is fuzzy and matches almost everything).
discover_repos() {
  local owner="$1" names query i=0
  names="$(gh repo list "$owner" --limit 300 --no-archived --json name -q '.[].name')"
  query='{'
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    i=$((i + 1))
    query+="a${i}: repository(owner:\"${owner}\",name:\"${name}\"){nameWithOwner issues{totalCount} label(name:\"ai-implement\"){name}} "
  done <<< "$names"
  query+='}'
  gh api graphql -f query="$query" \
    -q '.data|to_entries[]|.value|select(.!=null)|select(.label!=null and .issues.totalCount>0)|.nameWithOwner'
}

resolve_repos() {
  if (( SCAN_ALL )); then
    [[ -n "$OWNER" ]] || OWNER="$(gh api user -q .login)"
    mapfile -t REPOS < <(discover_repos "$OWNER")
  elif [[ ${#REPOS[@]} -eq 0 ]]; then
    local here; here="$(current_repo)"
    [[ -n "$here" ]] || die "not in a GitHub repo — pass --repo or --all" 4
    REPOS=("$here")
  fi
  [[ ${#REPOS[@]} -gt 0 ]] || die "no repos to scan" 4
}

# --- collection -------------------------------------------------------------

issue_query() {
  cat <<EOF
query(\$endCursor:String){
  repository(owner:"$1",name:"$2"){
    issues(first:25, after:\$endCursor){
      pageInfo{hasNextPage endCursor}
      nodes{ number title state body createdAt
        labels(first:20){nodes{name}}
        timelineItems(first:100, itemTypes:[LABELED_EVENT]){nodes{... on LabeledEvent{createdAt label{name}}}}
        unlabeledEvents: timelineItems(first:100, itemTypes:[UNLABELED_EVENT]){nodes{... on UnlabeledEvent{createdAt label{name}}}}
        closedEvents: timelineItems(last:10, itemTypes:[CLOSED_EVENT]){nodes{... on ClosedEvent{closer{__typename ... on PullRequest{number merged createdAt mergedAt repository{nameWithOwner}}}}}}
        closedByPullRequestsReferences(first:10, includeClosedPrs:true){nodes{number merged createdAt mergedAt repository{nameWithOwner}}}
        comments(last:100){nodes{createdAt body}}
      }
    }
  }
}
EOF
}

# Turn one repo's raw GraphQL pages into one record per dispatched issue.
# Kept as a jq program so the same shaping is testable from a fixture.
shape_program() {
  cat <<'EOF'
["ai-review-human-merge","ai-pre-preview","ai-review-ai-merge","ai-auto-review"] as $review
| [.[].data.repository.issues.nodes] | flatten | .[] | . as $i
| { repo: $repo,
    issue: $i.number,
    title: $i.title,
    state: $i.state,
    dispatches: [ $i.timelineItems.nodes[]
                  | select(.label.name == "ai-implement")
                  | .createdAt ],
    shipped_prs: ( [ $i.closedEvents.nodes[]
                     | .closer
                     | select(. != null and .__typename == "PullRequest" and .merged)
                     | .number ]
                 + [ $i.closedByPullRequestsReferences.nodes[]
                     | select(.merged) | .number ]
                 | unique ),
    # Same PRs as shipped_prs, carrying the timestamps lead time is derived
    # from (#1099). A PR missing its own repo (an older page shape) falls back
    # to the repo being scanned, never left blank.
    prs: ( [ $i.closedEvents.nodes[]
             | .closer
             | select(. != null and .__typename == "PullRequest" and .merged)
             | {repo: (.repository.nameWithOwner // $repo), number,
                created_at: .createdAt, merged_at: .mergedAt} ]
         + [ $i.closedByPullRequestsReferences.nodes[]
             | select(.merged)
             | {repo: (.repository.nameWithOwner // $repo), number,
                created_at: .createdAt, merged_at: .mergedAt} ]
         | unique_by([.repo, .number]) ),
    runs: [ $i.comments.nodes[]
            | select(.body | startswith("## ai-implement run"))
            | { at: .createdAt,
                ok: (.body | test("Outcome:\\*\\* :white_check_mark:")),
                reason: ((.body | capture("Outcome:\\*\\* :[a-z_]+: (?<r>[^\n]*)").r) // "unknown"),
                agent: ((.body | capture("\\*\\*Agent:\\*\\* (?<a>[^\n ]+)").a) // "unknown"),
                model: ((.body | capture("\\*\\*Model:\\*\\* (?<m>[^ \n]+)").m) // "unknown"),
                turns: ((.body | capture("Turns:\\*\\* (?<t>[0-9]+)").t | tonumber) // 0),
                cost:  ((.body | capture("Cost:\\*\\* \\$(?<c>[0-9.]+)").c | tonumber) // 0),
                plan:  ((.body | capture("\\*\\*Plan:\\*\\* (?<p>[^ \n]+)").p) // "unknown") } ],
    review_events: ( [ $i.timelineItems.nodes[]
                       | select(.label.name | IN($review[]))
                       | {at: .createdAt, label: .label.name, added: true} ]
                   + [ ($i.unlabeledEvents.nodes // [])[]
                       | select(.label.name | IN($review[]))
                       | {at: .createdAt, label: .label.name, added: false} ]
                   | sort_by(.at) ),
    # Both label windows are capped at 100. A full page means newer events were
    # dropped, so "no review label seen" stops meaning "no review lane" — the
    # lane derivation reads this and says `unknown` instead of guessing `none`.
    label_events_capped: ( ($i.timelineItems.nodes | length) >= 100
                        or ((($i.unlabeledEvents.nodes // []) | length) >= 100) ),
    dispatch_markers: [ $i.comments.nodes[]
                        | .createdAt as $at
                        | (.body | capture("<!--\\s*dispatched-by:\\s*(?<s>[a-z-]+)\\s*-->").s) as $s
                        | {at: $at,
                           source: (if $s | IN("manual","autopilot","bridge") then $s else "unknown" end)} ],
    enrichment: ( ((($i.body // "")
                    | capture("## Implementation Plan[\\s\\S]*?<!--\\s*enriched-by:\\s*(?<source>[a-z-]+)\\s*;\\s*mode:\\s*(?<mode>[a-z-]+)\\s*-->"))
                   // {source: "unknown", mode: "unknown"})
                  | {source: (if .source | IN("autopilot","headless","interactive") then .source else "unknown" end),
                     mode:   (if .mode   | IN("quick","full") then .mode else "unknown" end) } ) }
| select(.dispatches | length > 0)
EOF
}

# One {repo, issue, at, causes} per bug issue in a repo's pages, dispatched or
# not: a bug is counted toward the change failure rate whether or not it was
# ever itself dispatched. A bug issue is a fix(...)!: title, the `bug` label,
# or a non-empty causes list — whichever of the three fires first.
bugs_program() {
  cat <<'EOF'
def causes: ("\n" + (. // "")) | gsub("\r"; "")
  | (split("\n## (Acceptance Criteria|Assumptions|Consequences|Implementation Plan|Spec)[ \t]*\n"; null) | first)
  | [ scan("\n[ \t]*<!--\\s*caused-by:\\s*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+)\\s*-->") | first | ascii_downcase ]
  | unique;
[.[].data.repository.issues.nodes] | flatten | .[] | . as $i
| ($i.body | causes) as $c
| select( ($i.title | test("^fix(\\([^)]*\\))?!?:"))
          or ( (($i.labels.nodes // []) | any(.name == "bug")) )
          or ( ($c | length) > 0 ) )
| { repo: $repo, issue: $i.number, at: $i.createdAt, causes: $c }
EOF
}

# Joins shaped records to the bug issues that name them: input {records, bugs}
# -> the records array, each with a failure_refs: [{ref, at, merged_at}] built
# from the bugs whose caused-by marker points at this record, either by naming
# one of its PRs directly or by naming the record's own issue (in which case
# the latest merge among its PRs stands in for "the PR it names").
attach_program() {
  cat <<'EOF'
def norm($repo; $n): ($repo + "#" + ($n | tostring) | ascii_downcase);
# Bugs indexed by the ref they name, so the join is not records x bugs.
(reduce (.bugs[] | . as $b | .causes[] | {key: ., bug: $b}) as $e ({}; .[$e.key] += [$e.bug])) as $by_cause
| .records
| map(
    . as $r
    | ($r.prs // []) as $prs
    | ([ $prs[].merged_at | select(. != null) ] | max) as $latest_merge
    # A named PR comes before the issue itself: group_by is stable, so `first`
    # keeps that PR's own merge time when a bug names both.
    | ( [ $prs[] | {key: norm(.repo; .number), merged_at} ]
      + [ {key: norm($r.repo; $r.issue), merged_at: $latest_merge} ] ) as $targets
    | $r + { failure_refs: (
        [ $targets[] as $t
          | ($by_cause[$t.key] // [])[]
          | select((.repo == $r.repo and .issue == $r.issue) | not)
          | {ref: "\(.repo)#\(.issue)", at, merged_at: $t.merged_at} ]
        | group_by(.ref) | map(first) )
      }
  )
EOF
}

# Reads each repo's pages once and runs both shape_program and bugs_program
# over them, so a repo that cannot be read is skipped for both (#1099).
collect() {
  local repo owner name pages records_all='' bugs_all=''
  for repo in "${REPOS[@]}"; do
    owner="${repo%%/*}"; name="${repo#*/}"
    pages="$(gh api graphql --paginate -f query="$(issue_query "$owner" "$name")" 2>/dev/null)" \
      || printf 'ai-stats: could not read all of %s, its numbers are incomplete\n' "$repo" >&2
    # Keep the pages that did arrive; drop an error page or a cut-off last one.
    pages="$(jq -c 'select(.data.repository.issues.nodes != null)' <<< "$pages" 2>/dev/null)" || true
    [[ -n "$pages" ]] || continue
    records_all+="$(jq -rs --arg repo "$repo" "$(shape_program)" <<< "$pages" | jq -s '.')"$'\n'
    bugs_all+="$(jq -rs --arg repo "$repo" "$(bugs_program)" <<< "$pages" | jq -s '.')"$'\n'
  done
  # Files, not --argjson: Linux caps one argument at 128 KiB, which two repos
  # already exceed.
  jq -n --slurpfile records <(printf '%s' "$records_all") \
        --slurpfile bugs <(printf '%s' "$bugs_all") \
        '{records: ($records | add // []), bugs: ($bugs | add // [])}'
}

# --- grading ----------------------------------------------------------------

# A–F per issue. Attempts and money are the two things a dispatch actually
# costs, so the grade is a function of both, gated on whether it shipped.
#
# This is also where the provenance fields (#843) are derived from the raw
# inputs shape_program collected. A record that carries none of them — a --from
# dump taken before #843 — reads `unknown` throughout rather than a guess.
grade_program() {
  cat <<'EOF'
def cheap: 2;      # USD — an A must also have been cheap
def costly: 10;    # USD — enough money to cap the grade at D
def day14: 1209600; # seconds — the change failure rate's follow-up window
def epoch: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
def notneg: if . < 0 then null else . end;

# The review labels present at $until, replayed from the add/remove history.
# Human-merge wins when both are set, as the pipeline itself decides it. The
# deprecated ai-pre-preview / ai-auto-review spellings map per ADR-009.
#
# `none` is a claim, not a default: it means the replay saw this issue's review
# labels and none was set. When the label page was capped ($capped) and the
# replay saw no review event at all, the add may simply have fallen off the
# page, so the lane is `unknown` — "could not tell", not "deliberately no lane".
def lane_at($events; $until; $capped):
  (reduce ($events[] | select((.at | epoch) <= $until)) as $e ({}; .[$e.label] = $e.added)) as $at
  | if   ($at["ai-review-human-merge"] or $at["ai-pre-preview"]) then "human-merge"
    elif ($at["ai-review-ai-merge"]    or $at["ai-auto-review"]) then "ai-merge"
    elif ($capped and ($at | length) == 0)                       then "unknown"
    else "none" end;

# The marker comment that belongs to the dispatch at $t: posted after the
# previous dispatch, no more than 10 min before and 2 min after this one, and
# before the next. Closest wins. A marker whose label edit failed pairs with
# nothing and drops out rather than being pinned on an unrelated dispatch.
def source_at($markers; $t; $prev; $next):
  [ $markers[] | (.at | epoch) as $m
    | select($m > $prev and $m > $t - 600 and $m <= $t + 120 and $m < $next)
    | {source, d: (($m - $t) | fabs)} ]
  | sort_by(.d) | (first | .source) // "unknown";

# One {at, lane, source} per dispatch, over ALL dispatches — the --since window
# filters the result, so a windowed-out neighbour still bounds the pairing.
def events_of($r):
  ($r.dispatches | sort | map(epoch)) as $ts
  | [ range(0; $ts | length) as $k
      | ($ts[$k]) as $t
      | (if $k == 0                   then -1e18 else $ts[$k - 1] end) as $prev
      | (if $k == ($ts | length) - 1  then  1e18 else $ts[$k + 1] end) as $next
      | { at: ($r.dispatches | sort | .[$k]),
          lane: (if $r | has("review_events")
                 # +60s of slack: /gh:implement applies the review label in a
                 # second call after ai-implement. Never past the next dispatch.
                 then lane_at($r.review_events;
                              ([$t + 60, $next - 1] | min);
                              ($r.label_events_capped // false))
                 else "unknown" end),
          source: (if $r | has("dispatch_markers")
                   then source_at($r.dispatch_markers; $t; $prev; $next)
                   else "unknown" end) } ];
map(
  . as $i
  | (if $since == "" then (.dispatches | sort) else [.dispatches[] | select(. >= $since)] | sort end) as $d
  | select($d | length > 0)
  | (if $since == "" then .runs else [.runs[] | select(.at >= $since)] end) as $r
  | (events_of(.) | if $since == "" then . else map(select(.at >= $since)) end) as $ev
  | ($d | length) as $attempts
  | ([$r[].cost] | add // 0) as $cost
  | ((.shipped_prs | length) > 0) as $shipped
  | (.dispatches | sort | first | epoch) as $first_dispatch
  | (.prs // []) as $prs
  | ( ($prs | length) > 0 and all($prs[]; .created_at != null and .merged_at != null) ) as $pr_ts_known
  | (if $pr_ts_known then ($prs | map(.created_at | epoch) | min) else null end) as $earliest_created
  | (if $pr_ts_known then ($prs | map(.merged_at   | epoch) | max) else null end) as $latest_merged
  | (if $pr_ts_known then (($earliest_created - $first_dispatch) | notneg) else null end) as $dispatch_to_pr_s
  | (if $pr_ts_known then (($latest_merged - $earliest_created)   | notneg) else null end) as $pr_to_merge_s
  | (has("failure_refs")) as $has_refs
  | (if $pr_ts_known then (if (($now | epoch) - $latest_merged) < day14 then "open" else "closed" end)
     else "unknown" end) as $failure_window
  | (if $pr_ts_known and $has_refs
     then [ .failure_refs[]
            | select(.merged_at != null)
            | select((((.at | epoch) - (.merged_at | epoch)) as $diff | $diff >= 0 and $diff <= day14))
            | .ref ]
     else [] end) as $failed_by
  | (if   ($pr_ts_known | not) then "unknown"
     elif ($has_refs | not)    then "unknown"
     elif ($failed_by | length) > 0 then "failed"
     else "none" end) as $failure
  | $i + {
      dispatches: $d, runs: $r, attempts: $attempts,
      dispatch_events: $ev,
      dispatched_at: ($d | first),
      last_dispatched_at: ($d | last),
      lane:   (($ev | last | .lane)   // "unknown"),
      source: (($ev | last | .source) // "unknown"),
      enrichment_source: (.enrichment.source // "unknown"),
      enrichment_mode:   (.enrichment.mode   // "unknown"),
      cost: ($cost * 100 | round / 100),
      shipped: $shipped,
      plan: ([$r[].plan // "unknown"] | (map(select(. != "unknown")) | first) // "unknown"),
      dispatch_to_pr_s: $dispatch_to_pr_s,
      pr_to_merge_s: $pr_to_merge_s,
      failure: $failure,
      failure_window: $failure_window,
      failed_by: $failed_by,
      grade: (if   $shipped | not      then "F"
              elif $attempts > 3
                or $cost >= costly     then "D"
              elif $attempts >= 3      then "C"
              elif $attempts == 2      then "B"
              elif $cost < cheap       then "A"
              else                          "B" end) } )
EOF
}

# Split the graded records into the ones that count and the ones excluded by
# glob. Excluded repos are reported separately rather than dropped silently — a
# number that quietly omits repos is worse than the noise it removes.
partition_program() {
  cat <<'EOF'
def matches($globs): . as $repo
  | ($repo | split("/") | last) as $name
  | any($globs[]; . as $g
        | ($g | gsub("\\."; "\\\\.") | gsub("\\*"; ".*")) as $re
        | ($name | test("^" + $re + "$")) or ($repo | test("^" + $re + "$")));
{ kept:     map(select((.repo | matches($excludes)) and (.repo | IN($named[])) == false | not)),
  excluded: map(select((.repo | matches($excludes)) and (.repo | IN($named[])) == false)) }
EOF
}

# --- rendering --------------------------------------------------------------

render_report() {
  local records="$1" bugs_file="$2"
  jq -r --arg since "$SINCE" --arg limit "$ROW_LIMIT" --slurpfile bugs_doc "$bugs_file" '
    def pct(n; d): if d == 0 then "n/a" else "\((n / d * 100) | round)%" end;
    def sum(f): [.[] | f] | add // 0;
    def money(v): (v * 100 | round) as $c
      | "$\($c / 100 | floor).\($c % 100 | tostring | if length == 1 then "0" + . else . end)";
    # One row per value of f, in the given order, empty buckets skipped. The
    # three provenance tables (#843) differ only in f and the value set.
    def group_rows($set; f; $keys):
      $keys[] as $k
      | ($set | map(select(f == $k))) as $g
      | if ($g | length) == 0 then empty else
          "| \($k) | \($g | length) | \($g | map(select(.shipped)) | length) | \(pct(($g | map(select(.shipped)) | length); ($g | length))) | \((($g | map(.attempts) | add) / ($g | length) * 10 | round / 10)) | \(money($g | map(.cost) | add)) |"
        end;
    # Nearest-rank percentile, and a human duration for the lead-time table (#1099).
    def pctl($p): sort | if length == 0 then null else .[((length * $p) | ceil) - 1] end;
    def dur: if . == null then "-"
      elif . < 5400   then "\(. / 60 | round)m"
      elif . < 172800 then "\(. / 360 | round / 10)h"
      else "\(. / 8640 | round / 10)d" end;
    def lead_row($recs; $label; f):
      ($recs | map(f)) as $vals
      | ($vals | map(select(. != null))) as $known
      | "| \($label) | \($known | pctl(0.5) | dur) | \($known | pctl(0.9) | dur) | \($known | length) | \(($vals | length) - ($known | length)) |";
    # One row per lane, over shipped issues whose failure state is known.
    # "Shipped, window closed" and Failed only count closed windows, so a
    # fresh dispatch cannot drag the rate down before it could possibly fail.
    def cfr_rows($set; $keys):
      $keys[] as $k
      | ($set | map(select(.lane == $k))) as $g
      | if ($g | length) == 0 then empty else
          ($g | map(select(.failure != "unknown"))) as $known
          | ($known | map(select(.failure_window == "closed"))) as $closed
          | ($known | map(select(.failure_window == "open")))   as $openw
          | ($closed | map(select(.failure == "failed")) | length) as $failed
          | ($openw  | map(select(.failure == "failed")) | length) as $failed_open
          | ($g | map(select(.failure == "unknown")) | length) as $unk
          | "| \($k) | \($failed) | \($closed | length) | \(pct($failed; $closed | length)) | \($openw | length) (\($failed_open)) | \($unk) |"
        end;

    $bugs_doc[0] as $bugs
    | .kept as $all
    | .excluded as $excluded
    | $all
    | (map(.runs[]))                                  as $runs
    | (sum(.attempts))                                as $dispatches
    | (map(select(.shipped)) | length)                as $shipped
    | ([$runs[] | select(.ok)] | length)              as $ok
    | ([$runs[] | select(.ok | not)] | length)        as $bad
    | (sum(.cost))                                    as $cost
    | (map(.dispatches[]) | sort)                     as $dates
    | (if ($limit == "all") then 10000 else ($limit | tonumber) end) as $rows
    | (map(select(.shipped)))                         as $shipped_all
    |
      "# ai-implement stats"
    , ""
    , "**Repos:** \(map(.repo) | unique | length) · **Issues:** \($all | length) · **Dispatches:** \($dispatches) · **Shipped:** \($shipped)"
    , "**Window:** \(if $since == "" then "all time" else "since \($since)" end) · \((($dates | first) // "-")[:10]) → \((($dates | last) // "-")[:10])"
    , "**Spend:** \(money($cost)) · \(money(if $shipped == 0 then 0 else $cost / $shipped end)) per shipped issue"
    , ""
    , "| Rate | Value |"
    , "|---|---|"
    , "| Issue shipped | \(pct($shipped; $all | length)) (\($shipped)/\($all | length)) |"
    , "| Per dispatch shipped | \(pct($shipped; $dispatches)) (\($shipped)/\($dispatches)) |"
    , "| Run verdict ok | \(pct($ok; $ok + $bad)) (\($ok)/\($ok + $bad)) |"
    , "| First-attempt shipped | \(pct((map(select(.attempts == 1 and .shipped)) | length); (map(select(.attempts == 1)) | length))) |"
    , "| Attempts per issue | \(if ($all | length) == 0 then 0 else (($dispatches / ($all | length)) * 10 | round / 10) end) |"
    , ""
    , "## Grades"
    , ""
    , "| Grade | Issues | Meaning |"
    , "|---|---|---|"
    , (["A","B","C","D","F"] as $g
       | {A:"shipped first try, cheap", B:"shipped in 1-2 attempts",
          C:"shipped, 3 attempts", D:"shipped, >3 attempts or costly",
          F:"never shipped"} as $meaning
       | $g[] as $k
       | "| \($k) | \(map(select(.grade == $k)) | length) | \($meaning[$k]) |")
    , ""
    , "## Lead time"
    , ""
    , "| Segment | Median | p90 | Issues | Unknown |"
    , "|---|---|---|---|---|"
    , lead_row($shipped_all; "Dispatch → PR opened"; .dispatch_to_pr_s)
    , lead_row($shipped_all; "PR opened → merged";   .pr_to_merge_s)
    , ""
    , "## Change failure rate"
    , ""
    , "| Lane | Failed | Shipped, window closed | Rate | Window open (failed so far) | Unknown |"
    , "|---|---|---|---|---|---|"
    , cfr_rows($shipped_all; ["ai-merge","human-merge","none","unknown"])
    , ""
    , (if $bugs == null then
         "Unmarked bug issues: not recorded in this dump."
       else
         ($bugs | length) as $bug_total
         | ($bugs | map(select(.causes | length == 0)) | length) as $bug_unmarked
         | "Unmarked bug issues: \($bug_unmarked) of \($bug_total). The rate is a lower bound: a failure nobody marked is not in it."
       end)
    , ""
    , "## By agent"
    , ""
    , "| Agent | Runs | OK | Rate | Cost | Avg turns |"
    , "|---|---|---|---|---|---|"
    , ($runs | group_by(.agent)[]
       | "| \(.[0].agent) | \(length) | \([.[] | select(.ok)] | length) | \(pct(([.[] | select(.ok)] | length); length)) | \(money([.[].cost] | add)) | \(([.[].turns] | add / length) | round) |")
    , ""
    , "## By model"
    , ""
    , "| Model | Runs | OK | Rate | Cost | Avg turns |"
    , "|---|---|---|---|---|---|"
    , ($runs | group_by(.model) | sort_by(-length)[]
       | "| \(.[0].model) | \(length) | \([.[] | select(.ok)] | length) | \(pct(([.[] | select(.ok)] | length); length)) | \(money([.[].cost] | add)) | \(([.[].turns] | add / length) | round) |")
    , ""
    , "## By enrichment"
    , ""
    , "Did the issue carry an `## Implementation Plan` when it was dispatched?"
    , ""
    , "| Plan | Issues | Shipped | Rate | Attempts/issue |"
    , "|---|---|---|---|---|"
    , (["enriched","none","unknown"][] as $k
       | ($all | map(select(.plan == $k))) as $g
       | if ($g | length) == 0 then empty else
           "| \($k) | \($g | length) | \($g | map(select(.shipped)) | length) | \(pct(($g | map(select(.shipped)) | length); ($g | length))) | \((($g | map(.attempts) | add) / ($g | length) * 10 | round / 10)) |"
         end)
    , ""
    , "## By lane"
    , ""
    , "Review lane at dispatch, from the review label on the issue. Counted on the latest dispatch."
    , ""
    , "| Lane | Issues | Shipped | Rate | Attempts/issue | Cost |"
    , "|---|---|---|---|---|---|"
    , group_rows($all; .lane; ["ai-merge","human-merge","none","unknown"])
    , ""
    , "## By source"
    , ""
    , "Who dispatched it, from the `dispatched-by` marker comment. Counted on the latest dispatch."
    , ""
    , "| Source | Issues | Shipped | Rate | Attempts/issue | Cost |"
    , "|---|---|---|---|---|---|"
    , group_rows($all; .source; ["manual","autopilot","bridge","unknown"])
    , ""
    , "## By enrichment source"
    , ""
    , "How the plan was made, from the `enriched-by` line in the plan section."
    , ""
    , "| Enrichment source | Issues | Shipped | Rate | Attempts/issue | Cost |"
    , "|---|---|---|---|---|---|"
    , group_rows($all; .enrichment_source; ["autopilot","headless","interactive","unknown"])
    , ""
    , "## By repo"
    , ""
    , "| Repo | Issues | Dispatches | Shipped | Rate | Cost |"
    , "|---|---|---|---|---|---|"
    , ($all | group_by(.repo) | sort_by(-(sum(.attempts)))[]
       | "| \(.[0].repo) | \(length) | \(sum(.attempts)) | \(map(select(.shipped)) | length) | \(pct((map(select(.shipped)) | length); length)) | \(money(sum(.cost))) |")
    , ""
    , "## Per issue"
    , ""
    , "| Grade | Issue | Attempts | Cost | Agent/model | Title |"
    , "|---|---|---|---|---|---|"
    , ($all
       | sort_by(.grade, -.attempts, -.cost)
       | .[:$rows][]
       | "| \(.grade) | \(.repo)#\(.issue) | \(.attempts) | \(money(.cost)) | \((.runs | last | if . == null then "-" else "\(.agent)/\(.model)" end)) | \(.title[:52]) |")
    , (if ($excluded | length) == 0 then empty else
        ""
        , "## Excluded"
        , ""
        , "Not counted above (`--no-exclude` to include them):"
        , ""
        , ($excluded | group_by(.repo)[]
           | "- **\(.[0].repo)** — \(length) issues, \(sum(.attempts)) dispatches, \(map(select(.shipped)) | length) shipped, \(money(sum(.cost)))")
       end)
  ' "$records"
}

# --- main -------------------------------------------------------------------

main() {
  parse_args "$@"
  require_tools

  RECORDS="$(mktemp)"
  trap 'rm -f "${RECORDS:-}" "${RECORDS:-}.graded" "${RECORDS:-}.bugs" "${RECORDS:-}.bugs.kept"' EXIT

  if [[ -n "$FROM_FILE" ]]; then
    cp "$FROM_FILE" "$RECORDS"
    printf 'null' > "$RECORDS.bugs"
  else
    resolve_repos
    local collected
    collected="$(collect)"
    jq "$(attach_program)" <<< "$collected" > "$RECORDS"
    jq '.bugs' <<< "$collected" > "$RECORDS.bugs"
  fi

  local excludes_json named_json now
  excludes_json="$(printf '%s\n' "${EXCLUDES[@]+"${EXCLUDES[@]}"}" | jq -Rs 'split("\n") | map(select(. != ""))')"
  named_json="$(printf '%s\n' "${REPOS[@]+"${REPOS[@]}"}" | jq -Rs 'split("\n") | map(select(. != ""))')"
  # Test seam: AI_STATS_NOW pins "now" for the change failure rate so a test
  # does not drift as real time passes (#1099).
  now="${AI_STATS_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"

  jq --arg since "$SINCE" --arg now "$now" "$(grade_program)" "$RECORDS" \
    | jq --argjson excludes "$excludes_json" --argjson named "$named_json" "$(partition_program)" \
    > "$RECORDS.graded"

  # Bug issues get the same --since and repo-exclusion treatment as records,
  # so the "Unmarked bug issues" count matches what the tables above cover.
  if [[ "$(cat "$RECORDS.bugs")" == "null" ]]; then
    printf 'null' > "$RECORDS.bugs.kept"
  else
    jq --arg since "$SINCE" 'if $since == "" then . else map(select(.at >= $since)) end' "$RECORDS.bugs" \
      | jq --argjson excludes "$excludes_json" --argjson named "$named_json" "$(partition_program)" \
      | jq '.kept' > "$RECORDS.bugs.kept"
  fi

  if (( OUTPUT_JSON )); then
    jq '.kept' "$RECORDS.graded"
  else
    render_report "$RECORDS.graded" "$RECORDS.bugs.kept"
  fi
}

# Only run when executed, not when sourced — link-commands.sh installs every
# scripts/lib/*.sh, and some of those are sourced by slash commands.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
