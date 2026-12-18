# Attempt-cap reset marker Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a re-enriched issue be dispatched again: the attempt cap counts only real run reports posted after the most recent `## enrichment revised` comment, and `/enrich` posts that comment when it rewrites an already-dispatched issue.

**Architecture:** `scripts/check-attempt-cap.sh` cuts the comment array at the last marker before counting real attempts (non-starts stay counted over everything). A new sourced lib, `scripts/lib/enrichment-revised.sh`, posts the marker only when there is at least one run report since the last marker; `commands/enrich.md` (GitHub Step 6) and `commands/enrich-phased.md` (Phase `issue`) call it after the body write. The park comment and the cheat sheet name the real sequence.

**Tech Stack:** Bash 5, `jq`, `gh` (mocked by `tests/mocks/gh`), Layer-1 tests.

**Spec:** [`docs/superpowers/specs/2026-12-18-attempt-cap-reset-marker-design.md`](../specs/2026-12-18-attempt-cap-reset-marker-design.md)

## Global Constraints

- Marker = a comment whose body **starts with** `## enrichment revised` (exact string, same match style as `startswith("## ai-implement run")`).
- Only real attempts are scoped by the marker; `non-starts` keep counting over **all** comments.
- "After the marker" = later array position in the comments JSON. No timestamps.
- No run-report comment is ever edited or deleted.
- No edit under `.github/workflows/`.
- Script prelude `set -euo pipefail` + `IFS=$'\n\t'` for executables; every external CLI call is mocked in tests.

## Review Focus

- Two markers, reports between and after them → only reports after the **last** marker count (Task 1 test "two markers").
- A comment that merely *mentions* `## enrichment revised` mid-body is not a marker (Task 1 test "quoted marker").
- A comment with `"body": null` must not crash the cut (Task 1 test "null body").
- `/enrich` run twice with no dispatch in between posts only one marker (Task 2 test "no report since marker → skipped").
- Marker post fails after the body was rewritten → `/enrich` still finishes and says how to post it by hand (Task 3 doc assertion).

---

### Task 1: Cap counts real attempts since the last marker; park comment names the mechanism

**Files:** `scripts/check-attempt-cap.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Produces: unchanged outputs (`proceed`, `attempt`, `max-attempts`, `non-starts`, `max-non-starts`); new reset rule keyed on `## enrichment revised`.

- [ ] **Step 1: Write the failing tests** — append to the `check-attempt-cap` section of `tests/run-script-tests.sh`, after the non-start block (reuse `cap_run`, `real_report`, `nonstart_report`):

```bash
# --- re-enrichment reset marker (#321) ---------------------------------------
marker='{"body":"## enrichment revised\n\nThe spec and plan were rewritten."}'

# Marker after N reports: the cap starts over.
out="$(cap_run env ISSUE_NUMBER=42 REPO=o/r \
        ISSUE_COMMENTS_JSON="[$real_report,$real_report,$marker]")"
assert_contains "$out" 'proceed=true'  "marker after two reports → proceed"
assert_contains "$out" 'attempt=1'     "marker after two reports → attempt 1"

# Marker before N reports: the guard still holds at the same threshold.
out="$(cap_run env ISSUE_NUMBER=42 REPO=o/r \
        ISSUE_COMMENTS_JSON="[$real_report,$marker,$real_report,$real_report]")"
assert_contains "$out" 'proceed=false' "two reports after the marker → park"
assert_contains "$out" 'attempt=3'     "only reports after the marker count"

# No marker at all: unchanged behaviour.
out="$(cap_run env ISSUE_NUMBER=42 REPO=o/r \
        ISSUE_COMMENTS_JSON="[$real_report,$real_report]")"
assert_contains "$out" 'proceed=false' "no marker → parked at the same threshold"

# Two markers: the last one wins.
out="$(cap_run env ISSUE_NUMBER=42 REPO=o/r \
        ISSUE_COMMENTS_JSON="[$real_report,$marker,$real_report,$real_report,$marker,$real_report]")"
assert_contains "$out" 'proceed=true'  "two markers → counted from the last"
assert_contains "$out" 'attempt=2'     "two markers → one report since the last"

# A quoted marker is not a marker.
quoted='{"body":"see the earlier\n## enrichment revised\ncomment"}'
out="$(cap_run env ISSUE_NUMBER=42 REPO=o/r \
        ISSUE_COMMENTS_JSON="[$real_report,$real_report,$quoted]")"
assert_contains "$out" 'proceed=false' "a marker not on the first line does not reset"

# A null body does not crash the cut.
out="$(cap_run env ISSUE_NUMBER=42 REPO=o/r \
        ISSUE_COMMENTS_JSON="[$real_report,{\"body\":null},$marker]")"
assert_contains "$out" 'attempt=1'     "null comment body → still cut at the marker"

# Non-starts are NOT reset by the marker — they are a credential problem.
out="$(cap_run env ISSUE_NUMBER=42 REPO=o/r \
        ISSUE_COMMENTS_JSON="[$nonstart_report,$nonstart_report,$nonstart_report,$marker,$nonstart_report,$nonstart_report]")"
assert_contains "$out" 'non-starts=5'  "non-starts count across the marker"
assert_contains "$out" 'proceed=false' "the non-start ceiling survives a re-enrichment"

# The attempt park comment names the mechanism.
pc_log="$(mktemp)"; pc_body="$(mktemp)"
GH_MOCK_LOG="$pc_log" GH_MOCK_BODY_LOG="$pc_body" PATH="$MOCKS:$PATH" \
  ISSUE_NUMBER=42 REPO=o/r ISSUE_COMMENTS_JSON="[$real_report,$real_report]" \
  bash "$CAP" >/dev/null 2>&1 || true
park_text="$(cat "$pc_body")"; rm -f "$pc_log" "$pc_body"
assert_contains "$park_text" '## enrichment revised' "park comment names the reset marker"
assert_contains "$park_text" '/parked unpark 42'     "park comment names the unpark step"
assert_contains "$park_text" '/enrich 42'            "park comment names the re-enrich step"
assert_contains "$park_text" '/gh:implement 42'      "park comment names the redispatch step"
```

- [ ] **Step 2: Run to verify failure**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '✗.*(marker|park comment)'`
Expected: the "marker after two reports", "two markers", "null comment body" and the four park-comment assertions fail.

- [ ] **Step 3: Implement in `scripts/check-attempt-cap.sh`**

- In `count_reports`, take a second argument `scope` (`since-marker` | `all`). For `since-marker`, drop every element up to and including the last one whose `(.body // "")` starts with `## enrichment revised`, then apply the existing run-report/non-start filter. Use `(.body // "")` everywhere in that jq so a null body cannot error.
- `prior_attempts="$(count_reports 0 since-marker)"`, `non_starts="$(count_reports 1 all)"`.
- Update the header comment: the count is "since the most recent `## enrichment revised` comment (#321)".
- Replace the last paragraph of the attempts `park_body` with exact copy:

```markdown
Parked for a human. If the problem is the plan, re-enrich it — the cap counts only
run reports posted after the most recent `## enrichment revised` comment:

1. `/parked unpark ${ISSUE_NUMBER}`
2. `/enrich ${ISSUE_NUMBER}` — rewrites the spec and plan and posts the
   `## enrichment revised` comment for you
3. `/gh:implement ${ISSUE_NUMBER}`

If you rewrote the issue body by hand instead, post a comment whose first line is
`## enrichment revised` before redispatching. Redispatching without either is
parked again by the same count.
```

- [ ] **Step 4: Run to verify pass**

Run: `bash tests/run-script-tests.sh` — Expected: 0 failures. Also `bash tests/run-implement-azdo-tests.sh` and `bash tests/run-forge-adapter-tests.sh` (they call the cap) — Expected: 0 failures.

- [ ] **Step 5: Commit**

```bash
git add scripts/check-attempt-cap.sh tests/run-script-tests.sh
git commit -m "fix(attempt-cap): count attempts since the last enrichment revised marker"
```

### Task 2: `enrichment_revised_post` lib

**Files:** `scripts/lib/enrichment-revised.sh`, `tests/run-enrichment-revised-tests.sh`, `tests/fixtures/enrichment-revised/comments-none.json`, `tests/fixtures/enrichment-revised/comments-report.json`, `tests/fixtures/enrichment-revised/comments-report-then-marker.json`

**Interfaces:**
- Consumes: the marker string from Task 1.
- Produces: `enrichment_revised_post <issue-number>` (sourced function). Reads `gh issue view <n> --json comments --jq '.comments'` in the current repo. Posts with `gh issue comment <n> --body-file <tmp>` **only if** at least one comment starting `## ai-implement run` sits after the last comment starting `## enrichment revised`. Prints `posted` or `skipped: <reason>` to stdout; returns 0 on both, 1 when the read or the post fails (message on stderr). Body: exactly the marker text in the spec's "The marker" section.

- [ ] **Step 1: Write the failing tests** in a new `tests/run-enrichment-revised-tests.sh` (copy the `section`/`pass`/`fail` header of `tests/run-enrich-body-tests.sh`; it is auto-discovered by `tests/run-all.sh`). Drive the function with `PATH="$ROOT/tests/mocks:$PATH"`, `GH_MOCK_LOG`, `GH_MOCK_BODY_LOG`, and a `GH_MOCK_STDOUT_MAP` line `issue view\t<fixture>`. Fixtures are `[]`, `[{"body":"## ai-implement run\n..."}]`, and that report followed by a marker. Cases:
  - `comments-none` → stdout starts `skipped:`, no `issue comment` in the log, return 0.
  - `comments-report` → stdout `posted`, log has `issue comment 42`, body log starts with `## enrichment revised`, return 0.
  - `comments-report-then-marker` → `skipped:`, no `issue comment` (no stacking), return 0.
  - `GH_MOCK_FAIL_MAP` containing `issue view` → return 1, no `issue comment`.
  - `GH_MOCK_FAIL_MAP` containing `issue comment` with `comments-report` → return 1.
  - Round trip: feed `[report, report, <body from the posted body log as a comment>]` to `scripts/check-attempt-cap.sh` with `DRY_RUN=1` → `attempt=1`.

- [ ] **Step 2: Run to verify failure**

Run: `bash tests/run-enrichment-revised-tests.sh` — Expected: fails with "missing library".

- [ ] **Step 3: Implement `scripts/lib/enrichment-revised.sh`** — sourced lib (no `set -e` at top level, like `scripts/lib/enrich-body.sh`), `mktemp` + cleanup for the body file, the same "after the last marker" jq cut as Task 1 with `(.body // "")`.

- [ ] **Step 4: Run to verify pass**

Run: `bash tests/run-enrichment-revised-tests.sh && shellcheck -x scripts/lib/enrichment-revised.sh tests/run-enrichment-revised-tests.sh` — Expected: all pass, no shellcheck findings.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/enrichment-revised.sh tests/run-enrichment-revised-tests.sh tests/fixtures/enrichment-revised/
git commit -m "feat(enrich): add enrichment_revised_post to mark a re-enriched issue"
```

### Task 3: Wire the marker into `/enrich` and `/enrich-phased`

**Files:** `commands/enrich.md`, `commands/enrich-phased.md`, `tests/run-enrichment-revised-tests.sh`

**Interfaces:**
- Consumes: `enrichment_revised_post` from Task 2, sourced from `$HOME/.claude/scripts/lib/enrichment-revised.sh`.

- [ ] **Step 1: Write the failing doc assertions** — add a section to `tests/run-enrichment-revised-tests.sh`:
  - `commands/enrich.md` contains `enrichment-revised.sh` and `enrichment_revised_post`, and the call appears **between** the `gh issue edit $ISSUE --body-file` line and the `**Also clear the readiness labels**` line of the GitHub section (compare `grep -n` line numbers).
  - `commands/enrich.md` mentions the manual fallback text `## enrichment revised` in its Step 7 (GitHub section, between `### Step 7 — Confirm` and the next `## ` heading).
  - `commands/enrich-phased.md` contains `enrichment_revised_post`.

- [ ] **Step 2: Run to verify failure** — `bash tests/run-enrichment-revised-tests.sh` — the new assertions fail.

- [ ] **Step 3: Edit the commands**
  - `commands/enrich.md`, GitHub Step 6, right after the `gh issue edit $ISSUE --body-file <composed-body-file>` block: a short paragraph — "If the issue was dispatched before, mark the rewrite so the attempt cap (#321) starts over" — and the block
    `source "$HOME/.claude/scripts/lib/enrichment-revised.sh"` / `enrichment_revised_post $ISSUE`. State that it posts only when a run report exists since the last marker, and that a non-zero exit does **not** stop the run: the body is already rewritten; carry the error to Step 7. Headless included — it is not an escalation trigger.
  - `commands/enrich.md` GitHub Step 7: add a bullet — whether `## enrichment revised` was posted, skipped, or failed; on failure, tell the user to post a comment whose first line is `## enrichment revised` by hand before redispatching.
  - `commands/enrich-phased.md` Phase `issue`: a step after the body replacement calling the same two lines, with the same non-fatal rule.

- [ ] **Step 4: Run to verify pass** — `bash tests/run-enrichment-revised-tests.sh` — Expected: 0 failures.

- [ ] **Step 5: Commit**

```bash
git add commands/enrich.md commands/enrich-phased.md tests/run-enrichment-revised-tests.sh
git commit -m "feat(enrich): post the enrichment revised marker after rewriting a dispatched issue"
```

### Task 4: Retire the cheat-sheet interim procedure

**Files:** `docs/COMMAND-CHEATSHEET.md`, `tests/run-enrichment-revised-tests.sh`

- [ ] **Step 1: Write the failing assertions** in `tests/run-enrichment-revised-tests.sh`: `docs/COMMAND-CHEATSHEET.md` does **not** contain `raise \`max-attempts\` by one` and does **not** contain `(#321)`; its `parked` after N runs row contains `/parked unpark` and `## enrichment revised`.

- [ ] **Step 2: Run to verify failure** — the assertions fail.

- [ ] **Step 3: Edit `docs/COMMAND-CHEATSHEET.md`**
  - Row `` `parked` after N runs `` (around line 267): Fix becomes `` `/parked unpark <N>` → `/enrich <N>` (posts `## enrichment revised`, which restarts the cap's count) → `/gh:implement <N>`. Rewrote the body by hand? Post a comment starting `## enrichment revised` yourself ``.
  - Callout (around line 159): only the review-held row (#322) stays time-bound; add #321 to the parenthetical that records #319's removal.

- [ ] **Step 4: Run to verify pass** — `bash tests/run-enrichment-revised-tests.sh && bash tests/run-advisor-tests.sh && bash tests/run-enrich-batch-doc-tests.sh` — 0 failures.

- [ ] **Step 5: Commit**

```bash
git add docs/COMMAND-CHEATSHEET.md tests/run-enrichment-revised-tests.sh
git commit -m "docs(cheatsheet): replace the max-attempts bump with the re-enrichment marker"
```

### Task 5: Full verification

**Files:** none (verification only)

- [ ] **Step 1:** `bash tests/run-all.sh` — Expected: every suite passes.
- [ ] **Step 2:** `mapfile -t f < <(find scripts tests -type f -name '*.sh' | sort); shellcheck -x -e SC1091 "${f[@]}"` — Expected: no output.
- [ ] **Step 3:** `git diff --name-only origin/main -- .github/workflows` — Expected: empty.
