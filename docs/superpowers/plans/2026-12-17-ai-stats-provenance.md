# ai-stats provenance (lane, source, enrichment source) Implementation Plan

> **For agentic workers:** implement task-by-task, TDD: write the failing test, watch it
> fail, implement, watch it pass, commit, push. Steps use checkbox (`- [ ]`) syntax.

**Goal:** `ai-stats.sh` tells, per dispatch and per issue, which review lane a dispatch
went into, who dispatched it (manual / autopilot / bridge) and how its plan was made
(autopilot / headless / interactive, quick / full), with stable `--json` fields for the
bridge cockpit Stats tab.

**Architecture:** three signals, each written by the tool that knows it and read back by
`scripts/lib/ai-stats.sh`. Lane is derived from review-label state at each dispatch (no
marker). Source is a hidden `<!-- dispatched-by: … -->` marker in a comment the dispatcher
posts right before `ai-implement`. Enrichment source is a hidden
`<!-- enriched-by: …; mode: … -->` first line of the issue body's `## Implementation Plan`.
`shape_program` keeps the raw inputs; `grade_program` derives the fields, so `--from`
dumps and fixtures cover the derivation offline.

**Tech Stack:** bash 5, jq, gh GraphQL; Layer-1 fixture tests under `tests/`.

**Spec:** `docs/superpowers/specs/2026-12-17-ai-stats-provenance-design.md`

## Global constraints

- `--json` change is **additive**: every existing field keeps its name, type and meaning.
  `dispatches` stays an array of ISO timestamps.
- Value sets are exact and closed. Anything outside a set is `unknown`, never guessed:
  - `lane`: `ai-merge` | `human-merge` | `none` | `unknown`
  - `source`: `manual` | `autopilot` | `bridge` | `unknown`
  - `enrichment_source`: `autopilot` | `headless` | `interactive` | `unknown`
  - `enrichment_mode`: `quick` | `full` | `unknown`
- Marker syntax, exactly: `<!-- dispatched-by: <source> -->` and
  `<!-- enriched-by: <source>; mode: <mode> -->`.
- No `.github/workflows/` edits. Bridge's own marker writer is out of scope (another repo).
- Every script keeps `set -euo pipefail` + `IFS=$'\n\t'`. `tests/run-all.sh` must pass
  at the end, and `shellcheck -x -e SC1091` must stay clean on changed scripts.

---

### Task 1: `parse_enrich_args` resolves enrichment provenance

**Files:** `scripts/lib/parse-enrich-args.sh`, `tests/run-parse-enrich-args-tests.sh`

`/enrich` cannot know autopilot called it, so autopilot passes a new boolean flag
`--autopilot`. The parser turns flags into two new output lines, appended after
`ACCEPT_LOW=` (on stdout on success, on stderr on the failure path, like the others):

- `ENRICHED_BY=autopilot` when `--autopilot` is present; else `ENRICHED_BY=headless`
  when `HEADLESS=yes`; else `ENRICHED_BY=interactive`.
- `ENRICH_MODE=quick` when `QUICK=yes` (after the `--headless` implication); else
  `ENRICH_MODE=full`.

- [ ] **Step 1: Write the failing tests.** The four existing exact-string cases in
  section "basic cases" (`"256"`, `"256 --quick"`, `"--quick 256"`, `"#256"`,
  `"#256 --quick"`) gain the two new lines, e.g.:

  ```bash
  assert_eq "issue number only" \
    "ISSUE=256
  QUICK=no
  HEADLESS=no
  ACCEPT_LOW=no
  ENRICHED_BY=interactive
  ENRICH_MODE=full" \
    "$(run_parse "256")"
  ```

  (`--quick` variants expect `ENRICHED_BY=interactive` / `ENRICH_MODE=quick`.) Then add
  a new section before the error cases' summary:

  ```bash
  section "--autopilot (enrichment provenance, #843)"

  # shellcheck disable=SC1090
  out="$(source "$LIB"; parse_enrich_args "373 --quick --headless --autopilot")"
  assert_eq "--autopilot -> ENRICHED_BY=autopilot" "ENRICHED_BY=autopilot" "$(printf '%s\n' "$out" | grep '^ENRICHED_BY=')"
  assert_eq "--autopilot keeps quick mode" "ENRICH_MODE=quick" "$(printf '%s\n' "$out" | grep '^ENRICH_MODE=')"
  assert_eq "--autopilot keeps the issue number" "ISSUE=373" "$(printf '%s\n' "$out" | grep '^ISSUE=')"

  # shellcheck disable=SC1090
  out="$(source "$LIB"; parse_enrich_args "373 --headless")"
  assert_eq "--headless without --autopilot -> headless" "ENRICHED_BY=headless" "$(printf '%s\n' "$out" | grep '^ENRICHED_BY=')"
  assert_eq "--headless implies quick mode" "ENRICH_MODE=quick" "$(printf '%s\n' "$out" | grep '^ENRICH_MODE=')"

  # shellcheck disable=SC1090
  out="$(source "$LIB"; parse_enrich_args "373")"
  assert_eq "no flags -> interactive" "ENRICHED_BY=interactive" "$(printf '%s\n' "$out" | grep '^ENRICHED_BY=')"
  assert_eq "no flags -> full mode" "ENRICH_MODE=full" "$(printf '%s\n' "$out" | grep '^ENRICH_MODE=')"

  # shellcheck disable=SC1090
  out="$(source "$LIB"; parse_enrich_args "373 --autopilot --accept-low --headless")"
  assert_eq "--autopilot does not disturb --accept-low" "ACCEPT_LOW=yes" "$(printf '%s\n' "$out" | grep '^ACCEPT_LOW=')"

  # shellcheck disable=SC1090
  err="$(source "$LIB"; parse_enrich_args "--autopilot" 2>&1 1>/dev/null || true)"
  assert_eq "missing issue still reports ENRICHED_BY" "ENRICHED_BY=autopilot" "$(printf '%s\n' "$err" | grep '^ENRICHED_BY=')"
  ```

- [ ] **Step 2: Run, expect failures.** `bash tests/run-parse-enrich-args-tests.sh`
- [ ] **Step 3: Implement.** In `parse_enrich_args`: declare `autopilot enriched_by mode`;
  `autopilot=$(echo "$args" | grep -q -- '--autopilot' && echo yes || echo no)`; after the
  headless→quick implication compute `enriched_by` and `mode` per the rule above; echo
  `ENRICHED_BY=` and `ENRICH_MODE=` after `ACCEPT_LOW=` on both paths. Update the header
  comment (`Parses:` and `Outputs:` lines) to name `--autopilot` and the two new lines.
- [ ] **Step 4: Run, expect pass.** `bash tests/run-parse-enrich-args-tests.sh`
- [ ] **Step 5: Commit and push.** `feat(enrich): resolve enrichment provenance in parse_enrich_args (#843)`

### Task 2: autopilot's enrich wrappers pass `--autopilot`

**Files:** `scripts/lib/agent-cmd-enrich.sh`, `scripts/lib/agent-cmd-enrich-sdk.sh`, `tests/run-agent-cmd-enrich-tests.sh`, `tests/run-agent-cmd-enrich-sdk-tests.sh`

Both wrappers build `prompt="/enrich $issue --quick --headless"`
(`agent-cmd-enrich.sh:62`, `agent-cmd-enrich-sdk.sh:62`). They become
`prompt="/enrich $issue --quick --headless --autopilot"`; `--accept-low` still appends
after it.

- [ ] **Step 1: Update the failing expectations.** Every expected prompt string in both
  test files gains ` --autopilot` right after `--headless`:
  - `tests/run-agent-cmd-enrich-tests.sh:74`: `"/enrich 373 --quick --headless --autopilot"`
  - `:146`: `"/enrich 550 --quick --headless --autopilot --accept-low"`
  - `:150`, `:154`: `"/enrich 550 --quick --headless --autopilot"`
  - `tests/run-agent-cmd-enrich-sdk-tests.sh:80`: `"/enrich 758 --quick --headless --autopilot"`
  - `:82`: `"/enrich 758 --quick --headless --autopilot --accept-low"`
  - `:85`: `"/enrich 758 --quick --headless --autopilot"`
  (`grep -n 'quick --headless' tests/run-agent-cmd-enrich*-tests.sh` finds them all.)
- [ ] **Step 2: Run, expect failures.** `bash tests/run-agent-cmd-enrich-tests.sh; bash tests/run-agent-cmd-enrich-sdk-tests.sh`
- [ ] **Step 3: Implement.** Change the two `prompt=` lines. In each header comment, add
  one sentence: `--autopilot` tells `/enrich` to record `enriched-by: autopilot` in the
  plan section (#843).
- [ ] **Step 4: Run, expect pass.** Same commands.
- [ ] **Step 5: Commit and push.** `feat(autopilot): mark autopilot enrichments with --autopilot (#843)`

### Task 3: `/enrich` and `/enrich-phased` write the enriched-by line

**Files:** `commands/enrich.md`, `commands/enrich-phased.md`, `tests/run-enrich-provenance-doc-tests.sh`

- [ ] **Step 1: Write the failing doc test** `tests/run-enrich-provenance-doc-tests.sh`
  (executable; same prelude and pass/fail/summary helpers as
  `tests/run-enrich-headless-doc-tests.sh`). It asserts with `grep -qF`:
  - `commands/enrich.md` contains `ENRICHED_BY=$(echo "$parsed" | sed -n 's/^ENRICHED_BY=//p')`
  - `commands/enrich.md` contains `ENRICH_MODE=$(echo "$parsed" | sed -n 's/^ENRICH_MODE=//p')`
  - `commands/enrich.md` contains `<!-- enriched-by: $ENRICHED_BY; mode: $ENRICH_MODE -->`
  - `commands/enrich.md` contains `--autopilot`
  - `commands/enrich-phased.md` contains `<!-- enriched-by: interactive; mode: full -->`
- [ ] **Step 2: Run, expect failure.** `bash tests/run-enrich-provenance-doc-tests.sh`
- [ ] **Step 3: Edit `commands/enrich.md`.**
  - **Argument parsing:** the intro line names `--autopilot` among the flags. In the
    parsing block, after the `ACCEPT_LOW=` line, add:

    ```bash
    ENRICHED_BY=$(echo "$parsed" | sed -n 's/^ENRICHED_BY=//p')
    ENRICH_MODE=$(echo "$parsed" | sed -n 's/^ENRICH_MODE=//p')
    ```

    and add `$ENRICHED_BY` / `$ENRICH_MODE` to the sentence listing variables that do not
    persist between blocks. Add a short paragraph: `--autopilot` is passed only by the
    autopilot wrappers (`scripts/lib/agent-cmd-enrich*.sh`); like `--accept-low` it is read
    only from the arguments, never inferred from the issue or repo. It changes nothing but
    the provenance line.
  - **GitHub Step 6, item 5** (the `## Implementation Plan` item): add that the section's
    first line, directly under the heading and before any elision note, is the hidden
    provenance line with the parsed values substituted:

    ```markdown
    <!-- enriched-by: $ENRICHED_BY; mode: $ENRICH_MODE -->
    ```

    One sentence on why: `/ai-stats` reads it to split ship rate by enrichment source
    (#843); it is overwritten on re-enrichment because the strip cuts the whole section.
- [ ] **Step 4: Edit `commands/enrich-phased.md`.** In the GitHub body-write list (the
  `an ## Implementation Plan section with the full plan content inlined verbatim` bullet,
  ~line 204), add that its first line is `<!-- enriched-by: interactive; mode: full -->`
  (phased runs are always interactive, full mode). Forgejo and Azure DevOps paths stay
  unchanged: `/ai-stats` is GitHub-only.
- [ ] **Step 5: Run, expect pass.** `bash tests/run-enrich-provenance-doc-tests.sh` plus the
  existing doc tests that read `enrich.md`: `bash tests/run-enrich-headless-doc-tests.sh;
  bash tests/run-enrich-reenrich-doc-tests.sh; bash tests/run-enrich-batch-doc-tests.sh;
  bash tests/run-enrich-cost-rules-doc-tests.sh`
- [ ] **Step 6: Commit and push.** `feat(enrich): record enrichment provenance in the plan section (#843)`

### Task 4: dispatchers post a `dispatched-by` marker

**Files:** `scripts/autopilot.sh`, `tests/run-autopilot-driver-tests.sh`, `commands/gh/implement.md`

- [ ] **Step 1: Write the failing driver tests** in `tests/run-autopilot-driver-tests.sh`,
  next to the happy-path block (~line 340, after `exactly one label write`):

  ```bash
  comments="$(grep 'issue comment' "$GH_MOCK_LOG" || true)"
  case "$comments" in
    *"dispatched-by: autopilot"*) pass "the dispatch posts an autopilot source marker (#843)" ;;
    *) fail "the dispatch posts an autopilot source marker (#843)" "comments were: $comments" ;;
  esac
  marker_line="$(grep -n 'dispatched-by: autopilot' "$GH_MOCK_LOG" | head -1 | cut -d: -f1)"
  label_line="$(grep -n -- '--add-label ai-implement' "$GH_MOCK_LOG" | head -1 | cut -d: -f1)"
  if [[ -n "$marker_line" && -n "$label_line" ]] && (( marker_line < label_line )); then
    pass "the marker comment precedes the dispatch labels"
  else
    fail "the marker comment precedes the dispatch labels" "marker@$marker_line label@$label_line"
  fi
  ```

  And a new block: same clean map, plus `GH_MOCK_FAIL_MAP` containing `issue comment`;
  assert the output still contains `o/r#41 enriched`, the log still has
  `--add-label ai-implement,ai-review-ai-merge`, and the output mentions
  `marker comment failed`. The existing "dry run posts no comments" assertion (~line 186)
  must keep passing unchanged. If the marker body is passed via `--body-file`, assert on
  `GH_MOCK_BODY_LOG` instead of the argv log; prefer `--body` so the argv log holds it.
- [ ] **Step 2: Run, expect failure.** `bash tests/run-autopilot-driver-tests.sh`
- [ ] **Step 3: Implement in `scripts/autopilot.sh`.** Directly before the dispatch-label
  call (`AUTOPILOT_WROTE=1` / `with_backoff gh issue edit … --add-label "$dispatch_labels"`,
  ~line 438), after `AUTOPILOT_WROTE=1`, add:

  ```bash
  # Source marker for /ai-stats (#843): posted BEFORE the label so the collector can
  # pair it with this dispatch. Best-effort — a missing statistic must not stall the
  # lane, so a failure is logged and the dispatch goes ahead.
  local marker_body
  marker_body=$'🚀 Dispatched to `ai-implement` by autopilot.\n\n<!-- dispatched-by: autopilot -->'
  if ! with_backoff gh issue comment "$n" --repo "$repo" --body "$marker_body" >/dev/null 2>&1; then
    log_issue "$repo" "$n" "marker comment failed (dispatching anyway; /ai-stats will read source: unknown)"
  fi
  ```

  The enrich-only branch (`return 0` before this point) posts nothing — it does not dispatch.
- [ ] **Step 4: Edit `commands/gh/implement.md`.** In **Apply the label(s)**, before the
  `gh issue edit <N> --add-label ai-implement` call (both the wired and the plain variant),
  add a **Post the source marker** paragraph: on **every** dispatch, including a redispatch,
  post

  ```bash
  gh issue comment <N> --body $'🚀 Dispatched to `ai-implement` by /gh:implement (manual).\n\n<!-- dispatched-by: manual -->'
  ```

  immediately before the trigger label. Explain in two sentences: `/ai-stats` pairs the
  marker with the next `ai-implement` event to split manual / autopilot / bridge dispatches
  (#843); the implementation contract cannot carry it because it is not re-posted on a
  redispatch. A failed marker comment does not stop the dispatch — say so in the report.
  Note that `scripts/retry-dispatch.sh` redispatches via `gh workflow run`, creates no label
  event, and so needs no marker.
- [ ] **Step 5: Run, expect pass.** `bash tests/run-autopilot-driver-tests.sh`
- [ ] **Step 6: Commit and push.** `feat(dispatch): post a dispatched-by marker before ai-implement (#843)`

### Task 5: collector fetches and shapes the raw provenance inputs

**Files:** `scripts/lib/ai-stats.sh`, `tests/fixtures/ai-stats-graphql-provenance.json`, `tests/run-ai-stats-tests.sh`

- [ ] **Step 1: Write the fixture** `tests/fixtures/ai-stats-graphql-provenance.json`: one
  page, same shape as `tests/fixtures/ai-stats-graphql.json`, each node with `number`,
  `title`, `state`, `body`, `timelineItems.nodes` (LabeledEvents), `unlabeledEvents.nodes`,
  `closedEvents.nodes: []`, `closedByPullRequestsReferences.nodes: []`, `comments.nodes`.
  Issues (all dates 2026-11-01):

  | # | Labeled events | Unlabeled | Comments (createdAt: body) | Body |
  |---|---|---|---|---|
  | 301 | ai-implement 10:00:00, ai-review-human-merge 10:00:05 | – | 09:59:58: `… <!-- dispatched-by: manual -->` | `desc\n\n## Implementation Plan\n<!-- enriched-by: interactive; mode: full -->\n…` |
  | 302 | ai-implement 10:00:02, ai-review-ai-merge 10:00:02, ai-implement 12:00:00 | – | 10:00:00 `<!-- dispatched-by: autopilot -->`, 11:59:59 `<!-- dispatched-by: autopilot -->` | plan with `<!-- enriched-by: autopilot; mode: quick -->` |
  | 303 | ai-implement 10:00:00 | – | – | `no plan here` |
  | 304 | ai-review-ai-merge 09:00:00, ai-review-human-merge 09:00:01, ai-implement 10:00:00 | – | 08:00:00 `<!-- dispatched-by: bridge -->` (orphan) | – |
  | 305 | ai-review-ai-merge 09:00:00, ai-implement 10:00:00, ai-implement 12:00:00 | ai-review-ai-merge 11:00:00 | 09:59:59 `<!-- dispatched-by: robot -->` | `<!-- enriched-by: autopilot; mode: quick -->` above any plan heading, then `## Implementation Plan\n…` with no marker |

- [ ] **Step 2: Write the failing shaping tests** in `tests/run-ai-stats-tests.sh`, a new
  section after "shaping — shipped detection":

  ```bash
  section "shaping — provenance inputs (#843)"
  PROV_FIXTURE="$ROOT/tests/fixtures/ai-stats-graphql-provenance.json"
  PROV="$(jq -rs --arg repo "acme/alpha" "$(shape_program)" "$PROV_FIXTURE" | jq -s '.')"
  field_of() { jq -c --argjson n "$1" ".[] | select(.issue == \$n) | $2" <<< "$PROV"; }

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
  ```

  The existing shipped-detection section must still pass on the old fixture, which has no
  `body` / `unlabeledEvents` — the shaping must tolerate their absence.
- [ ] **Step 3: Run, expect failure.** `bash tests/run-ai-stats-tests.sh`
- [ ] **Step 4: Implement.**
  - `issue_query`: add `body` to the node selection; add
    `unlabeledEvents: timelineItems(first:100, itemTypes:[UNLABELED_EVENT]){nodes{... on UnlabeledEvent{createdAt label{name}}}}`;
    change `comments(first:60)` to `comments(last:100)` (marker comments add one per
    dispatch; the newest comments are the ones the report needs).
  - `shape_program`: add three fields to the record:

    ```jq
    review_events: ( [ $i.timelineItems.nodes[]
                       | select(.label.name | IN($review[]))
                       | {at: .createdAt, label: .label.name, added: true} ]
                   + [ ($i.unlabeledEvents.nodes // [])[]
                       | select(.label.name | IN($review[]))
                       | {at: .createdAt, label: .label.name, added: false} ]
                   | sort_by(.at) ),
    dispatch_markers: [ $i.comments.nodes[]
                        | .createdAt as $at
                        | (.body | capture("<!--\\s*dispatched-by:\\s*(?<s>[a-z-]+)\\s*-->").s) as $s
                        | {at: $at, source: (if $s | IN("manual","autopilot","bridge") then $s else "unknown" end)} ],
    enrichment: ( (($i.body // "")
                   | capture("## Implementation Plan[\\s\\S]*?<!--\\s*enriched-by:\\s*(?<source>[a-z-]+)\\s*;\\s*mode:\\s*(?<mode>[a-z-]+)\\s*-->"))
                  // {source: "unknown", mode: "unknown"}
                  | {source: (if .source | IN("autopilot","headless","interactive") then .source else "unknown" end),
                     mode:   (if .mode   | IN("quick","full") then .mode else "unknown" end)} )
    ```

    with `["ai-review-human-merge","ai-pre-preview","ai-review-ai-merge","ai-auto-review"] as $review`
    bound at the top of the program. Note the `## Implementation Plan` anchor: a marker
    above the heading must not match (issue 305).
  - Header comment: mention the three new raw inputs and why comments are read `last:100`.
- [ ] **Step 5: Run, expect pass.** `bash tests/run-ai-stats-tests.sh`
- [ ] **Step 6: Commit and push.** `feat(ai-stats): collect review-label history and provenance markers (#843)`

### Task 6: derive lane / source / enrichment fields and render the tables

**Files:** `scripts/lib/ai-stats.sh`, `tests/run-ai-stats-tests.sh`

Rules (spec, section Design):

- **Lane** of dispatch `t`: replay `review_events` with epoch ≤ `min(t + 60, next_dispatch - 1)`
  into a label→present map. `ai-review-human-merge` or `ai-pre-preview` present →
  `human-merge`; else `ai-review-ai-merge` or `ai-auto-review` → `ai-merge`; else `none`.
  A record without a `review_events` key (old dump) → `unknown`.
- **Source** of dispatch `t`: markers with epoch `m` where `m > prev_dispatch`,
  `m > t - 600`, `m ≤ t + 120` and `m < next_dispatch`; the one with the smallest
  `|m - t|` wins; none → `unknown`. A record without `dispatch_markers` → `unknown`.
- prev/next are taken over **all** dispatches, then the `--since` window filters the events.
- Record level: `dispatch_events` = windowed `[{at, lane, source}]`; `dispatched_at` /
  `last_dispatched_at` = first / last windowed dispatch; `lane` / `source` from the last
  windowed event; `enrichment_source` / `enrichment_mode` from `.enrichment`, default
  `unknown`.

- [ ] **Step 1: Write the failing tests** (new section after the Task 5 section; reuses `PROV`):

  ```bash
  section "derivation — lane, source, enrichment (#843)"
  PROV_FILE="$(mktemp)"; printf '%s' "$PROV" > "$PROV_FILE"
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
  assert_eq "$(g 304 '[.lane,.source]')" '["human-merge","unknown"]' \
    "human-merge wins over ai-merge; a marker 2h before the dispatch is an orphan"
  assert_eq "$(g 305 '[.dispatch_events[].lane]')" '["ai-merge","none"]' \
    "an unlabel between dispatches changes the second dispatch's lane"
  assert_eq "$(g 302 '[.dispatched_at,.last_dispatched_at]')" \
    '["2026-11-01T10:00:02Z","2026-11-01T12:00:00Z"]' \
    "records carry first and last dispatch timestamps"
  assert_eq "$(g 302 '.dispatches | length')" "2" "dispatches stays a timestamp array"

  OLD="$(bash "$SCRIPT" --from "$FIXTURE" --json)"
  assert_eq "$(jq -c '.[] | select(.issue == 1) | [.lane,.source,.enrichment_source,.enrichment_mode,(.dispatch_events|length)]' <<< "$OLD")" \
    '["unknown","unknown","unknown","unknown",1]' \
    "a dump from before #843 grades with every new field unknown"
  assert_eq "$(grade_of "$OLD" 1)" "A" "old dumps still grade as before"

  assert_contains "$REPORT" "## By lane"              "report has a lane table"
  assert_contains "$REPORT" "## By source"            "report has a source table"
  assert_contains "$REPORT" "## By enrichment source" "report has an enrichment-source table"
  assert_contains "$REPORT" "| unknown |"             "old records land in the unknown rows"
  ```

  Place the four `$REPORT` assertions after `REPORT` is set (section "report rendering").
- [ ] **Step 2: Run, expect failure.** `bash tests/run-ai-stats-tests.sh`
- [ ] **Step 3: Implement `grade_program`.** Add defs at the top:

  ```jq
  def epoch: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
  def lane_at($events; $until):
    reduce ($events[] | select((.at | epoch) <= $until)) as $e ({}; .[$e.label] = $e.added)
    | if (.["ai-review-human-merge"] or .["ai-pre-preview"]) then "human-merge"
      elif (.["ai-review-ai-merge"] or .["ai-auto-review"]) then "ai-merge"
      else "none" end;
  def source_at($markers; $t; $prev; $next):
    [ $markers[] | (.at | epoch) as $m
      | select($m > $prev and $m > $t - 600 and $m <= $t + 120 and $m < $next)
      | {source, d: (($m - $t) | fabs)} ]
    | sort_by(.d) | (first | .source) // "unknown";
  def events_of($r):
    ($r.dispatches | map(epoch)) as $ts
    | [ range(0; $ts | length) as $k
        | ($ts[$k]) as $t
        | (if $k == 0 then -1e18 else $ts[$k - 1] end) as $prev
        | (if $k == ($ts | length) - 1 then 1e18 else $ts[$k + 1] end) as $next
        | { at: $r.dispatches[$k],
            lane: (if $r | has("review_events")
                   then lane_at($r.review_events; ([$t + 60, $next - 1] | min))
                   else "unknown" end),
            source: (if $r | has("dispatch_markers")
                     then source_at($r.dispatch_markers; $t; $prev; $next)
                     else "unknown" end) } ];
  ```

  Inside the `map(...)`, compute `(events_of(.) | if $since == "" then . else map(select(.at >= $since)) end) as $ev`
  **before** `.dispatches` is replaced by the windowed `$d`, and add to the merged object:
  `dispatch_events: $ev, dispatched_at: ($d | first), last_dispatched_at: ($d | last),
  lane: (($ev | last | .lane) // "unknown"), source: (($ev | last | .source) // "unknown"),
  enrichment_source: (.enrichment.source // "unknown"), enrichment_mode: (.enrichment.mode // "unknown")`.
  Assumes `dispatches` is in time order, as the timeline returns it; sort it once
  (`.dispatches | sort`) at the start of `events_of` if a fixture says otherwise.
- [ ] **Step 4: Implement the tables** in `render_report`, right after **By enrichment**,
  with one helper so the three tables do not repeat the row logic:

  ```jq
  def group_rows(f; $keys):
    $keys[] as $k
    | ($all | map(select(f == $k))) as $g
    | if ($g | length) == 0 then empty else
        "| \($k) | \($g | length) | \($g | map(select(.shipped)) | length) | \(pct(($g | map(select(.shipped)) | length); ($g | length))) | \((($g | map(.attempts) | add) / ($g | length) * 10 | round / 10)) | \(money($g | map(.cost) | add)) |"
      end;
  ```

  Define it after `$all` is bound (it closes over `$all`, `pct`, `money`). Emit:
  `## By lane` (intro line: "Review lane at dispatch, from the review label on the issue."),
  header `| Lane | Issues | Shipped | Rate | Attempts/issue | Cost |`, rows
  `group_rows(.lane; ["ai-merge","human-merge","none","unknown"])`; `## By source`
  ("Who dispatched it, from the `dispatched-by` marker comment.") with
  `["manual","autopilot","bridge","unknown"]`; `## By enrichment source` ("How the plan was
  made, from the `enriched-by` line in the plan section.") with
  `["autopilot","headless","interactive","unknown"]`. Lane and source are the issue's
  latest dispatch.
- [ ] **Step 5: Run, expect pass.** `bash tests/run-ai-stats-tests.sh`
- [ ] **Step 6: Commit and push.** `feat(ai-stats): break down by lane, dispatch source and enrichment source (#843)`

### Task 7: document the JSON contract and verify

**Files:** `commands/ai-stats.md`, `docs/AUTOPILOT.md`

- [ ] **Step 1: `commands/ai-stats.md`.**
  - Under **Where the numbers come from**, add bullets for **Lane** (review-label state at
    each dispatch, 60s slack, human-merge wins, old label names per ADR-009), **Source**
    (`<!-- dispatched-by: … -->` comment posted right before `ai-implement` by
    `/gh:implement`, `scripts/autopilot.sh` and bridge; pairing window 10 min before to
    2 min after the dispatch; retries via `gh workflow run` are not dispatches) and
    **Enrichment source** (`<!-- enriched-by: …; mode: … -->` first line of
    `## Implementation Plan`, read from the **current** body, so a re-enrichment
    re-attributes earlier attempts).
  - New section `## JSON fields`: the main consumer is the bridge cockpit Stats tab, so
    `--json` is the contract and the Markdown is only the CLI view. A table of every record
    field — existing (`repo`, `issue`, `title`, `state`, `dispatches`, `shipped_prs`,
    `runs`, `attempts`, `cost`, `shipped`, `plan`, `grade`) and new (`dispatch_events`,
    `dispatched_at`, `last_dispatched_at`, `lane`, `source`, `enrichment_source`,
    `enrichment_mode`) — with type and value set. State that value sets are closed, that
    anything unrecognised is `unknown`, that new fields are only ever added, and that the
    raw inputs (`review_events`, `dispatch_markers`, `enrichment`) are internal and may
    change. Give the bridge writer's contract: post
    `<!-- dispatched-by: bridge -->` in a comment immediately before applying `ai-implement`.
  - Extend the "Reading it back" paragraph: call out a lane or source whose ship rate is far
    off the others; say most history is `unknown` until markers accumulate.
- [ ] **Step 2: `docs/AUTOPILOT.md`.** One short paragraph where the dispatch step is
  described: autopilot posts a `dispatched-by: autopilot` marker comment before the dispatch
  labels, best-effort, and passes `--autopilot` to `/enrich` so the plan records
  `enriched-by: autopilot`. Both feed `/ai-stats` (#843).
- [ ] **Step 3: Verify.**
  - `bash tests/run-all.sh` — all suites pass.
  - `shellcheck -x -e SC1091 scripts/lib/ai-stats.sh scripts/lib/parse-enrich-args.sh scripts/lib/agent-cmd-enrich.sh scripts/lib/agent-cmd-enrich-sdk.sh scripts/autopilot.sh tests/run-ai-stats-tests.sh tests/run-parse-enrich-args-tests.sh tests/run-enrich-provenance-doc-tests.sh tests/run-autopilot-driver-tests.sh`
  - `bash scripts/lib/ai-stats.sh --from tests/fixtures/ai-stats-records.json --limit all` renders
    the three new tables.
- [ ] **Step 4: Commit and push.** `docs(ai-stats): document the --json provenance fields (#843)`
