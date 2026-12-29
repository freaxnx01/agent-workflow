# ai-stats Lead Time and Change Failure Rate Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `/ai-stats` reports how long a dispatched change takes to merge and how often a merged one needs a fix.

**Architecture:** The collector in `scripts/lib/ai-stats.sh` gains PR timestamps and reads `caused-by` markers from bug issues, then joins the two into raw per-issue inputs. `grade_program` derives the new fields from those inputs, so `--from` dumps and fixtures exercise it offline. The issue commands write the marker.

**Tech Stack:** Bash, jq, GitHub GraphQL.

**Spec:** `docs/superpowers/specs/2026-12-29-ai-stats-lead-time-cfr-design.md`

## Global Constraints

- `--json` stays an array of per-issue records. Existing fields keep name, type and meaning; `shipped_prs` stays an array of numbers.
- Failure window: 14 days (1209600 seconds), both ends inclusive.
- Marker: `<!-- caused-by: owner/repo#N -->` on its own line. Compare refs case-insensitively.
- Missing data is JSON `null` for durations and `"unknown"` for states. Never 0, never `"none"`.
- `ai-stats.sh` keeps its `--from`, `--since`, `--exclude` and exit-code behaviour.
- Tests use no network. All existing assertions in `tests/run-ai-stats-tests.sh` stay unchanged and pass.
- `shellcheck -x` is clean on every script touched.

## Review Focus

- Issue closed by a PR in another repo: match failures on the PR's own repo. Pinned in Task 1.
- Marker quoted in prose or inside an inlined plan: ignored. Pinned in Task 1.
- Dump taken before this change: still renders, new fields unknown. Pinned in Tasks 2 and 3.
- `--since` that cuts off the first dispatch: lead time still starts at the first dispatch. Pinned in Task 2.
- No shipped issue in scope: the tables render without a division error. Pinned in Task 3.

---

### Task 1: Collect PR timestamps and caused-by markers

**Files:** `scripts/lib/ai-stats.sh`, `tests/run-ai-stats-tests.sh`, `tests/fixtures/ai-stats-graphql-failures.json`

**Interfaces:**
- Produces, on each record from `shape_program`: `prs`, an array of `{repo, number, created_at, merged_at}` for the same PRs as `shipped_prs`, unique by repo and number. Timestamps are `null` when absent from the page.
- Produces `bugs_program()`: prints a jq program with the same input and `--arg repo` as `shape_program`. It emits one `{repo, issue, at, causes}` per bug issue, dispatched or not. `at` is the issue's `createdAt`; `causes` is a sorted, unique array of lower-cased `owner/repo#n`.
- Produces `attach_program()`: prints a jq program with input `{records, bugs}`. It emits the records array, each with `failure_refs`: `[{ref, at, merged_at}]`. `ref` is the bug issue as `owner/repo#n`, `merged_at` the merge time of the PR it names.
- `collect()` prints one object `{records, bugs}` for all repos. `main` runs `attach_program` on it, writes the result to `$RECORDS` and keeps the bugs in `$RECORDS.bugs`. With `--from`, `$RECORDS.bugs` holds `null`.

- [ ] **Step 1: Create the fixture** `tests/fixtures/ai-stats-graphql-failures.json`, one GraphQL page shaped like `ai-stats-graphql.json`. Issues 501 to 503 carry one `ai-implement` label event at `2026-11-01T10:00:00Z`; the others have none. PR nodes carry `number`, `merged`, `createdAt`, `mergedAt` and `repository.nameWithOwner`.

| Issue | Title | `createdAt` | Content |
|---|---|---|---|
| 501 | `feat: a` | `2026-11-01T09:00:00Z` | closed by merged PR acme/alpha#901, created `2026-11-01T10:30:00Z`, merged `2026-11-01T12:00:00Z`; the same PR is also in `closedByPullRequestsReferences` |
| 502 | `feat: b` | `2026-11-01T09:00:00Z` | closed by merged PR **acme/beta**#902, same times |
| 503 | `feat: c` | `2026-11-01T09:00:00Z` | closed by a merged PR 903 without `createdAt`, `mergedAt` and `repository` |
| 510 | `fix: broken` | `2026-11-05T10:00:00Z` | body: a sentence, blank line, `<!-- caused-by: Acme/alpha#901 -->` |
| 511 | `fix(x)!: cross repo` | `2026-11-06T10:00:00Z` | body with CRLF line ends and two marker lines: `acme/beta#902`, `acme/alpha#501` |
| 512 | `fix: malformed` | `2026-11-06T10:00:00Z` | body: `<!-- caused-by: #901 -->` |
| 513 | `fix: quoted` | `2026-11-06T10:00:00Z` | the marker for `acme/alpha#901` in backticks inside a sentence, and again on its own line below `## Implementation Plan` |
| 514 | `chore: tidy` | `2026-11-06T10:00:00Z` | no marker, not a bug |
| 515 | `Something broke` | `2026-11-06T10:00:00Z` | label `bug`, `body` is `null` |

- [ ] **Step 2: Write the failing tests** in a new section `shaping — PRs and caused-by (#1099)`, after the #843 shaping section:

```bash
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

COLLECTED="$(gh() { cat "$FAIL_FIXTURE"; }; REPOS=(acme/alpha); collect)"
assert_eq "$(jq -c '[(.records | length), (.bugs | length)]' <<< "$COLLECTED")" '[3,5]' \
  "collect returns records and bugs from one read of the pages"
```

- [ ] **Step 3: Run and see it fail**

Run: `bash tests/run-ai-stats-tests.sh`
Expected: FAIL, `bugs_program: command not found`.

- [ ] **Step 4: Extend `issue_query`.** Add `createdAt` and `labels(first:20){nodes{name}}` to the issue node. Add `createdAt mergedAt repository{nameWithOwner}` to the PR selection in both `closedEvents` and `closedByPullRequestsReferences`.

- [ ] **Step 5: Implement `prs`, `bugs_program`, `attach_program` and the `collect` / `main` wiring** as described under Interfaces.

- Older fixtures have no `createdAt`, `labels` or `repository`; default them with `//` or `?`.
- Read the pages of one repo once and run both programs on them. Keep the current behaviour that a repo which cannot be read is skipped.
- A bug issue is one whose title matches `^fix(\\([^)]*\\))?!?:`, that carries the label `bug`, or whose `causes` is not empty.
- `attach_program`: a cause matches a record when it equals `repo#number` of one of its `prs`, or `repo#issue` of the record itself. In the second case use the latest `merged_at` among its `prs`. Skip a bug that names itself. Emit each `ref` once per record, sorted by `ref`.
- Read the causes with this function, which was checked against every case in the table:

```jq
def causes: ("\n" + (. // "")) | gsub("\r"; "")
  | (split("\n## (Acceptance Criteria|Assumptions|Consequences|Implementation Plan|Spec)[ \t]*\n"; null) | first)
  | [ scan("\n[ \t]*<!--\\s*caused-by:\\s*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+)\\s*-->") | first | ascii_downcase ]
  | unique;
```

- Extend the `trap` in `main` so `$RECORDS.bugs` is removed too. Describe `prs`, `failure_refs` and the marker in the header comment, next to the #843 inputs.

- [ ] **Step 6: Run and see it pass**

Run: `bash tests/run-ai-stats-tests.sh && shellcheck -x scripts/lib/ai-stats.sh tests/run-ai-stats-tests.sh`
Expected: `0 failed`, no shellcheck output.

- [ ] **Step 7: Commit**

```bash
git add scripts/lib/ai-stats.sh tests/run-ai-stats-tests.sh tests/fixtures/ai-stats-graphql-failures.json
git commit -m "feat(ai-stats): collect PR timestamps and caused-by markers"
```

### Task 2: Derive lead time and failure state

**Files:** `scripts/lib/ai-stats.sh`, `tests/run-ai-stats-tests.sh`, `commands/ai-stats.md`

**Interfaces:**
- Consumes: `prs` and `failure_refs` from Task 1.
- Produces, on each graded record and so in `--json`:

| Field | Type | Meaning |
|---|---|---|
| `dispatch_to_pr_s` | number or null | seconds from the first dispatch to the earliest `created_at` in `prs` |
| `pr_to_merge_s` | number or null | seconds from that `created_at` to the latest `merged_at` |
| `failure` | string | `failed` \| `none` \| `unknown` |
| `failure_window` | string | `open` \| `closed` \| `unknown` |
| `failed_by` | array of strings | bug issues opened within 14 days after the merge, as `owner/repo#n` |

- `grade_program` takes a new `--arg now` (ISO time). `main` passes `${AI_STATS_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}`; the variable is a test seam and is documented in the header.

- [ ] **Step 1: Write the failing tests** in a new section `derivation — lead time and failure (#1099)`:

```bash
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
```

- [ ] **Step 2: Run and see it fail**

Run: `bash tests/run-ai-stats-tests.sh`
Expected: the new assertions FAIL with `null` fields; all others pass.

- [ ] **Step 3: Implement the derivation in `grade_program`**, reusing its `epoch` helper.

- Take the first dispatch from the record's own `.dispatches`, before the `--since` filter.
- If any PR in `prs` lacks a timestamp, both durations are `null` and both states `unknown`. A negative duration is `null`.
- A record without `failure_refs` reads `unknown` for `failure`, even when it shipped.
- `failure_window` is `open` while `now` is less than 14 days after the latest merge. `failed_by` compares each ref with its own `merged_at`. Ignore a ref whose `merged_at` is `null`.

- [ ] **Step 4: Document it in `commands/ai-stats.md`.** Add the five fields to the "JSON fields" table and `prs` and `failure_refs` to the list of internal inputs. Add a "Change failure rate" section with the failure definition, the marker's exact form, the lower-bound caveat, and that cross-repo causes need `--all`. State that `null` means unknown for the two durations.

- [ ] **Step 5: Run and see it pass**

Run: `bash tests/run-ai-stats-tests.sh && shellcheck -x scripts/lib/ai-stats.sh tests/run-ai-stats-tests.sh`
Expected: `0 failed`, no shellcheck output.

- [ ] **Step 6: Commit**

```bash
git add scripts/lib/ai-stats.sh tests/run-ai-stats-tests.sh commands/ai-stats.md
git commit -m "feat(ai-stats): derive lead time and failure state per issue"
```

### Task 3: Report lead time and change failure rate

**Files:** `scripts/lib/ai-stats.sh`, `tests/run-ai-stats-tests.sh`, `commands/ai-stats.md`, `docs/COMMAND-CHEATSHEET.md`, `CHANGELOG.md`

**Interfaces:**
- Consumes: the five fields from Task 2 and `$RECORDS.bugs` from Task 1.
- Produces two report sections, `## Lead time` and `## Change failure rate`, after the grades table and before `## By agent`.

- [ ] **Step 1: Write the failing tests** in a new section `report rendering — lead time and failure (#1099)`. Place it after the existing `report rendering` section, which defines `$REPORT`.

```bash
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
    rec(5; "ai-review-human-merge"; null;                   []) ]' > "$DORA_FILE"
DORA_REPORT="$(AI_STATS_NOW=2026-12-01T00:00:00Z bash "$SCRIPT" --from "$DORA_FILE")"
rm -f "$DORA_FILE"

assert_contains "$DORA_REPORT" "| Dispatch → PR opened | 10m | 10m | 4 | 1 |" "lead time: first segment, one unknown"
assert_contains "$DORA_REPORT" "| PR opened → merged | 2h | 24d | 4 | 1 |"     "lead time: second segment"
assert_contains "$DORA_REPORT" "| ai-merge | 1 | 2 | 50% | 1 (1) | 0 |"        "failure rate counts closed windows only"
assert_contains "$DORA_REPORT" "| human-merge | 0 | 1 | 0% | 0 (0) | 1 |"      "unknown stays out of the rate"
assert_contains "$DORA_REPORT" "Unmarked bug issues: not recorded in this dump" "--from has no bug count"

assert_contains "$REPORT" "| Dispatch → PR opened | - | - | 0 | 5 |" "an old dump renders with unknown lead times"

LIVE_REPORT="$(gh() { cat "$FAIL_FIXTURE"; }; AI_STATS_NOW=2026-12-01T00:00:00Z main --repo acme/alpha)"
assert_contains "$LIVE_REPORT" "Unmarked bug issues: 3 of 5" "a live report counts bugs without a valid marker"
LIVE_SINCE="$(gh() { cat "$FAIL_FIXTURE"; }; AI_STATS_NOW=2026-12-01T00:00:00Z main --repo acme/alpha --since 2026-11-06)"
assert_contains "$LIVE_SINCE" "Unmarked bug issues: 3 of 4" "--since applies to the bug issue's creation date"

EMPTY_FILE="$(mktemp)"; echo '[]' > "$EMPTY_FILE"
assert_contains "$(bash "$SCRIPT" --from "$EMPTY_FILE")" "| PR opened → merged | - | - | 0 | 0 |" "no records, no division error"
rm -f "$EMPTY_FILE"
```

- [ ] **Step 2: Run and see it fail**

Run: `bash tests/run-ai-stats-tests.sh`
Expected: the new assertions FAIL.

- [ ] **Step 3: Implement both sections in `render_report`.**

- Lead-time columns: `Segment | Median | p90 | Issues | Unknown`. `Issues` counts non-null values, `Unknown` counts shipped issues with a null value.
- Failure columns: `Lane | Failed | Shipped, window closed | Rate | Window open (failed so far) | Unknown`. Count shipped issues only, lanes in the order `ai-merge`, `human-merge`, `none`, `unknown`, empty lanes skipped. `Unknown` counts issues whose `failure` is `unknown`; they are in no other column.
- Below the table, one line: `Unmarked bug issues: X of Y. The rate is a lower bound: a failure nobody marked is not in it.` Apply `--since` to the bug's `at`, and apply the same repo exclusion as for the records by running `partition_program` on the bugs. When the bugs are `null`: `Unmarked bug issues: not recorded in this dump.`
- Use these two helpers. Percentiles are nearest-rank:

```jq
def pctl($p): sort | if length == 0 then null else .[((length * $p) | ceil) - 1] end;
def dur: if . == null then "-"
  elif . < 5400   then "\(. / 60 | round)m"
  elif . < 172800 then "\(. / 360 | round / 10)h"
  else "\(. / 8640 | round / 10)d" end;
```

- [ ] **Step 4: Update the docs.** In `commands/ai-stats.md`, "Reading it back": name the slower lead-time segment, and never quote the failure rate without its sample size and the unmarked count. In `docs/COMMAND-CHEATSHEET.md`, add both metrics to the table that defines `Issue shipped`. In `CHANGELOG.md`, add under `[Unreleased]` → `### Added`:

```markdown
- `/ai-stats` reports lead time (dispatch → PR, PR → merge) and a change failure rate per review lane, based on `caused-by` markers in bug issues (#1099)
```

- [ ] **Step 5: Run and see it pass**

Run: `bash tests/run-ai-stats-tests.sh && shellcheck -x scripts/lib/ai-stats.sh tests/run-ai-stats-tests.sh`
Expected: `0 failed`, no shellcheck output.

- [ ] **Step 6: Commit**

```bash
git add scripts/lib/ai-stats.sh tests/run-ai-stats-tests.sh commands/ai-stats.md docs/COMMAND-CHEATSHEET.md CHANGELOG.md
git commit -m "feat(ai-stats): report lead time and change failure rate"
```

### Task 4: Let the issue commands write the marker

**Files:** `commands/new.md`, `commands/enrich.md`, `commands/enrich-phased.md`, `tests/run-enrich-provenance-doc-tests.sh`

**Interfaces:**
- Consumes: the marker format from Global Constraints.

- [ ] **Step 1: Write the failing tests** in `tests/run-enrich-provenance-doc-tests.sh`. Define `NEW="$ROOT/commands/new.md"` next to `DOC`, and mention the marker in the header comment.

```bash
for f in "$NEW" "$DOC" "$PHASED"; do
  assert_file_contains "$f" '<!-- caused-by: owner/repo#N -->' "$(basename "$f") documents the caused-by marker"
  assert_file_contains "$f" 'Never guess the cause' "$(basename "$f") forbids guessing the cause"
done
```

- [ ] **Step 2: Run and see it fail**

Run: `bash tests/run-enrich-provenance-doc-tests.sh`
Expected: 6 new failures.

- [ ] **Step 3: Add the rule to the three commands, GitHub sections only.** Each states: a bug issue whose causing PR is established gets `<!-- caused-by: owner/repo#N -->` on its own line at the end of the original description, one line per cause, with the full `owner/repo`. `/ai-stats` reads it for the change failure rate (#1099). "Never guess the cause": without evidence leave the marker out, and don't ask for it.

- `commands/new.md`: a bullet after **Body**. Established means my notes name the PR or issue.
- `commands/enrich.md`, Step 6: in item 1 of the body list. Established means the investigation traced the defect to a merged PR. The line goes at the end of `kept-body.md`, above `## Acceptance Criteria`, so a re-run keeps it. Do not add a second line for the same cause.
- `commands/enrich-phased.md`, GitHub Phase `issue`: the same rule, pointing at `/enrich` Step 6.

- [ ] **Step 4: Run the full suite**

Run: `bash tests/run-enrich-provenance-doc-tests.sh && bash tests/run-all.sh`
Expected: `failed: 0`, and `run-all.sh` exits 0.

- [ ] **Step 5: Commit**

```bash
git add commands/new.md commands/enrich.md commands/enrich-phased.md tests/run-enrich-provenance-doc-tests.sh
git commit -m "feat(commands): record the causing PR on bug issues"
```
