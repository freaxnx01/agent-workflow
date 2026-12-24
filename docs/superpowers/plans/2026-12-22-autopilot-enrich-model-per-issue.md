# Autopilot enrich model per issue Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The unattended enrich lane picks Sonnet or Opus for each issue, passes the pick to the enrich wrapper as `MODEL`, and logs it with its reason.

**Architecture:** A new query-only lib, `scripts/lib/autopilot-model.sh`, maps labels and text to a model and a reason. `scripts/autopilot.sh` reads the issue once before the nested session, calls the lib, logs a `model:` line and sets `MODEL` for that one `ENRICH_CMD` call. The wrappers are unchanged: both already read `MODEL`.

**Tech Stack:** Bash 5, `jq`, Layer-1 tests with `tests/mocks/gh` and an `ENRICH_CMD` stub.

**Spec:** `docs/superpowers/specs/2026-12-18-autopilot-enrich-model-per-issue-design.md`

## Global Constraints

- Scripts start with `set -euo pipefail` and `IFS=$'\n\t'`; `shellcheck -x -e SC1091` is clean on every touched `.sh`.
- Model ids are exactly `claude-opus-5` and `claude-sonnet-5`, as in `scripts/classify-task.sh`. The classifier returns no other id.
- The `ENRICH_CMD <issue-number>` contract and both `agent-cmd-enrich*.sh` wrappers stay unchanged.
- Never assign the global `MODEL` in the driver: the first issue's pick would become a pin for the rest of the run.
- A failed issue read or a failed body strip never aborts the lane and never escalates an issue.
- `usage()` prints `sed -n '3,55p'` of the driver header. Header edits replace lines in place; the line count must not change.
- Use `grep … <<< "$text"`, never `printf … | grep -q`: under `pipefail` a large body can SIGPIPE and read as "no match".
- No CHANGELOG edit (git-cliff generates it). Do not edit `docs/generated/`.

## Review Focus

- A re-enriched issue whose old plan contains "Architecture" is judged on its own description only (Task 2, "previous enrichment" test).
- Two issues in one run get independent picks (Task 2, "no leak" test).
- A label that merely contains `bug`, such as `debug`, does not pick Opus (Task 1).
- `gh` answering with exit 0 and empty output is treated as a failed read (Task 2, "empty answer" test).
- A Fable pin is logged as the model that actually runs (Task 2, "Fable pin" test).

---

### Task 1: The classifier lib

**Files:** `scripts/lib/autopilot-model.sh`, `tests/run-autopilot-model-tests.sh`

- Create: `scripts/lib/autopilot-model.sh`
- Create: `tests/run-autopilot-model-tests.sh`

**Interfaces:**
- Produces: `autopilot_enrich_model <labels> <text>`. `<labels>` is newline-separated, `<text>` is title plus body. Prints one line, `<model>` TAB `<reason>`, and returns 0.

- [ ] **Step 1: Write the failing test**

Create `tests/run-autopilot-model-tests.sh` (mode 755). `tests/run-all.sh` discovers it by name. Copy the prelude, `pass`/`fail`/`assert_eq` helpers and the closing summary block from `tests/run-plan-size-tests.sh`, then source the lib and assert:

```bash
OPUS=claude-opus-5
SONNET=claude-sonnet-5
T=$'\t'

# check NAME EXPECTED LABELS TEXT
check() { assert_eq "$1" "$2" "$(autopilot_enrich_model "$3" "$4")"; }

check "model:opus label"    "$OPUS${T}label model:opus"     'model:opus'   'fix a typo'
check "model:sonnet label"  "$SONNET${T}label model:sonnet" 'model:sonnet' 'redesign it all'
check "model:haiku is clamped to Sonnet" \
  "$SONNET${T}label model:haiku, clamped to Sonnet" 'model:haiku' 'redesign it all'
check "model:fable falls back to Opus" \
  "$OPUS${T}label model:fable, Opus for enrich" 'model:fable' 'draw a boat'
check "opus wins over fable" "$OPUS${T}label model:opus" $'model:fable\nmodel:opus' ''
check "a model label wins over bug" "$SONNET${T}label model:sonnet" $'bug\nmodel:sonnet' ''
check "an OpenRouter label is ignored" "$SONNET${T}default" 'model:glm' 'add a button'

check "bug label picks Opus" "$OPUS${T}label bug" $'needs-enrichment\nbug' 'button is dead'
check "debug is not bug"     "$SONNET${T}default" 'debug' 'add a button'

for word in refactor redesign architecture migrate migration complex cross-cutting ARCHITECTURE; do
  check "keyword $word picks Opus" "$OPUS${T}heuristic: architecture keywords" '' "please $word this"
done
check "no signal picks Sonnet"    "$SONNET${T}default" 'needs-enrichment' 'add a button'
check "empty input picks Sonnet"  "$SONNET${T}default" '' ''

# A keyword at the start of a body far larger than a pipe buffer still matches.
big="refactor $(printf 'x%.0s' {1..200000})"
check "a large body still matches" "$OPUS${T}heuristic: architecture keywords" '' "$big"
```

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run-autopilot-model-tests.sh`
Expected: non-zero exit, `scripts/lib/autopilot-model.sh: No such file or directory`.

- [ ] **Step 3: Implement `autopilot_enrich_model` in `scripts/lib/autopilot-model.sh`**

First match wins, in this order:

| Stage | Match | Model | Reason |
|---|---|---|---|
| 1 | label `model:opus` | `claude-opus-5` | `label model:opus` |
| 2 | label `model:sonnet` | `claude-sonnet-5` | `label model:sonnet` |
| 3 | label `model:haiku` | `claude-sonnet-5` | `label model:haiku, clamped to Sonnet` |
| 4 | label `model:fable` | `claude-opus-5` | `label model:fable, Opus for enrich` |
| 5 | label `bug` | `claude-opus-5` | `label bug` |
| 6 | text matches `refactor\|redesign\|architecture\|migrat[ei]\|complex\|cross-cutting`, case-insensitive | `claude-opus-5` | `heuristic: architecture keywords` |
| 7 | nothing | `claude-sonnet-5` | `default` |

Compare labels as whole lines (`grep -qxF -- "$label" <<< "$labels"`). In the table `\|` is a plain ERE alternation `|`. The header comment says the file is sourced, names #486 and #456, and says the regex mirrors `scripts/classify-task.sh` and that `model:fable` goes to Opus here because Fable is refused on unattended routes while the label stays for the implement run.

- [ ] **Step 4: Run the tests and the linter**

Run: `bash tests/run-autopilot-model-tests.sh && shellcheck -x -e SC1091 scripts/lib/autopilot-model.sh tests/run-autopilot-model-tests.sh`
Expected: `failed: 0`, no shellcheck output.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/autopilot-model.sh tests/run-autopilot-model-tests.sh
git commit -m "feat(autopilot): classify the enrich model per issue"
```

---

### Task 2: The driver picks, logs and passes the model

**Files:** `scripts/autopilot.sh`, `tests/run-autopilot-driver-tests.sh`

- Modify: `scripts/autopilot.sh`
- Modify: `tests/run-autopilot-driver-tests.sh`

**Interfaces:**
- Consumes: `autopilot_enrich_model <labels> <text>` from Task 1; `allowed_model_or_fallback <model>` from `scripts/lib/blocked-models.sh`; `enrich_body_strip_markdown` (stdin to stdout) from `scripts/lib/enrich-body.sh`.
- Produces: `resolve_issue_model <repo> <n>` in the driver. Prints `<model>` TAB `<reason>`, always returns 0.
- Produces: the log line `<timestamp> <repo>#<n> model: <model> (<reason>)`.

- [ ] **Step 1: Make the driver tests independent of the caller's `MODEL`**

Next to the other environment lines at the top of `tests/run-autopilot-driver-tests.sh` (after `export AGENT_WORKFLOW_HOST_CONF=…`), add:

```bash
# A MODEL in the caller's environment is a pin for every issue (#486).
unset MODEL
```

- [ ] **Step 2: Write the failing tests**

Add this section directly before `section "SIGPIPE re-scoping: …"`. The `labels,title,body` map key matches only the pre-enrich read, because the later label re-reads ask for `--json labels` alone. It must come before the `issue view` line that `gh-clean.map` already has.

```bash
section "the enrich model is picked per issue (#486)"

cat > "$TMPDIR_T/enrich-model-stub.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s %s\n' "$1" "${MODEL:-unset}" >> "$ENRICH_MODEL_LOG"
STUB
chmod +x "$TMPDIR_T/enrich-model-stub.sh"
export ENRICH_MODEL_LOG="$TMPDIR_T/enrich-model.log"

# model_run ISSUE_JSON_FILE [driver args…] — one run whose pre-enrich read
# returns that file. Sets $out and fills $ENRICH_MODEL_LOG.
model_run() {
  local json="$1"; shift
  { printf 'labels,title,body\t%s\n' "$json"; cat "$TMPDIR_T/gh-clean.map"; } > "$TMPDIR_T/gh-model.map"
  rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_MODEL_LOG"
  out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-model.map" ENRICH_CMD="$TMPDIR_T/enrich-model-stub.sh" \
    "$DRIVER" --config "$TMPDIR_T/ap.conf" --max 1 "$@" 2>&1)"
}
# has_line NAME TEXT — $out contains TEXT.
has_line() { case "$out" in *"$2"*) pass "$1" ;; *) fail "$1" "output was: $out" ;; esac; }

printf '{"labels":[{"name":"bug"}],"title":"dead button","body":"x"}\n' > "$TMPDIR_T/issue-bug.json"
printf '{"labels":[],"title":"add a button","body":null}\n' > "$TMPDIR_T/issue-plain.json"
printf '{"labels":[],"title":"add a button","body":"small\\n\\n## Implementation Plan\\n\\n**Architecture:** a lib"}\n' \
  > "$TMPDIR_T/issue-reenriched.json"
printf '{"labels":[],"title":"redesign the menu","body":""}\n' > "$TMPDIR_T/issue-title.json"
: > "$TMPDIR_T/issue-empty.json"

model_run "$TMPDIR_T/issue-bug.json"
assert_eq "a bug issue runs enrich on Opus" "41 claude-opus-5" "$(cat "$ENRICH_MODEL_LOG")"
has_line "the pick and its reason are logged" "o/r#41 model: claude-opus-5 (label bug)"

model_run "$TMPDIR_T/issue-plain.json"
assert_eq "a plain issue runs enrich on Sonnet" "41 claude-sonnet-5" "$(cat "$ENRICH_MODEL_LOG")"
has_line "the default is logged" "o/r#41 model: claude-sonnet-5 (default)"

model_run "$TMPDIR_T/issue-title.json"
has_line "the title counts for the heuristic" "model: claude-opus-5 (heuristic: architecture keywords)"

model_run "$TMPDIR_T/issue-reenriched.json"
has_line "a previous enrichment does not count" "model: claude-sonnet-5 (default)"

model_run "$TMPDIR_T/issue-empty.json"
assert_eq "an empty answer still runs enrich, on Sonnet" "41 claude-sonnet-5" "$(cat "$ENRICH_MODEL_LOG")"
has_line "an empty answer is a failed read" "model: claude-sonnet-5 (default (issue read failed))"

printf 'labels,title,body\n' > "$TMPDIR_T/gh-fail-model-read.map"
GH_MOCK_FAIL_MAP="$TMPDIR_T/gh-fail-model-read.map" model_run "$TMPDIR_T/issue-bug.json"
has_line "a failed read falls back to Sonnet" "model: claude-sonnet-5 (default (issue read failed))"
has_line "a failed read still dispatches" "o/r#41 enriched"

model_run "$TMPDIR_T/issue-bug.json" --dry-run
has_line "a dry run logs the pick" "o/r#41 model: claude-opus-5 (label bug)"
assert_eq "a dry run starts no session" "" "$(cat "$ENRICH_MODEL_LOG")"

# An operator pin wins, and needs no issue read.
MODEL=claude-sonnet-5 model_run "$TMPDIR_T/issue-bug.json"
assert_eq "a pinned MODEL reaches enrich" "41 claude-sonnet-5" "$(cat "$ENRICH_MODEL_LOG")"
has_line "a pin is logged as a pin" "model: claude-sonnet-5 (MODEL pinned)"
assert_eq "a pin makes no pre-enrich read" "0" "$(grep -c 'labels,title,body' "$GH_MOCK_LOG" || true)"
MODEL=claude-fable-5-1 model_run "$TMPDIR_T/issue-bug.json"
has_line "a Fable pin logs the model that runs" "model: claude-sonnet-5 (MODEL pinned)"

# Two issues in one run: the first pick must not leak into the second.
{ printf 'issue view 41 --repo o/r --json labels,title,body\t%s\n' "$TMPDIR_T/issue-bug.json"
  printf 'issue view 49 --repo o/r --json labels,title,body\t%s\n' "$TMPDIR_T/issue-plain.json"
  cat "$TMPDIR_T/gh-clean.map"; } > "$TMPDIR_T/gh-model-two.map"
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_MODEL_LOG"
GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-model-two.map" ENRICH_CMD="$TMPDIR_T/enrich-model-stub.sh" \
  "$DRIVER" --config "$TMPDIR_T/ap.conf" --max 2 >/dev/null 2>&1
assert_eq "each issue gets its own pick" $'41 claude-opus-5\n49 claude-sonnet-5' "$(cat "$ENRICH_MODEL_LOG")"
```

- [ ] **Step 3: Give the post-write SIGPIPE test a stdout that closes later**

The case "something already written" states that the `enriched` line is the run's only stdout line. The new `model:` line comes before any write, so with a stdout that is dead from byte one the run now correctly exits 0 before it spends anything. The case must still prove the post-write half, so only its **setup** changes: the reader takes one line and closes, and the enrich stub waits for that before it returns. Do not touch its two `assert_eq` lines. Replace the comment and the run between `# --- something already written:` and those assertions with:

```bash
# --- something already written: the reader takes the `model:` line and then
#     closes the pipe. The enrich stub waits for that close, so the next log
#     line ('enriched', emitted strictly after the dispatch gh issue edit
#     landed) always hits a dead pipe. Must exit non-zero: a truncated run
#     that already mutated an issue is not a success. ---
cat > "$TMPDIR_T/enrich-wait-stub.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
for _ in $(seq 100); do
  [[ -e "$READER_GONE" ]] && exit 0
  sleep 0.05
done
exit 9
STUB
chmod +x "$TMPDIR_T/enrich-wait-stub.sh"
export READER_GONE="$TMPDIR_T/reader-gone"
rm -rf "$AUTOPILOT_CACHE_DIR" "$READER_GONE"; : > "$GH_MOCK_LOG"
rc=0
exec 3> >(IFS= read -r _; exec 0<&-; : > "$READER_GONE")
GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" ENRICH_CMD="$TMPDIR_T/enrich-wait-stub.sh" \
  "$DRIVER" --config "$TMPDIR_T/ap.conf" --max 1 >&3 2>&1 || rc=$?
exec 3>&-
```

- [ ] **Step 4: Run the driver tests to verify the new ones fail**

Run: `bash tests/run-autopilot-driver-tests.sh`
Expected: FAIL for the assertions of the #486 section (`41 unset` instead of a model, no `model:` line).

- [ ] **Step 5: Implement the driver change in `scripts/autopilot.sh`**

- Source `autopilot-model.sh`, `blocked-models.sh` and `enrich-body.sh` next to the other libs, each with the same `# shellcheck source=…` line.
- Replace header line 36 in place: `#   MODEL                   pins one model for every issue. Unset: picked per issue (#486)`.
- Add `resolve_issue_model <repo> <n>` above `process_issue`:
  1. `${MODEL:-}` not empty: print `$(allowed_model_or_fallback "$MODEL")` and `MODEL pinned`; no `gh` call.
  2. Read `gh issue view "$n" --repo "$repo" --json labels,title,body`, in exactly this argument order (the tests match on it), stderr discarded.
  3. A failed call, empty output or output `jq -e .labels` rejects: print `claude-sonnet-5` and `default (issue read failed)`.
  4. Otherwise pass the label names (one per line) and title plus newline plus body to `autopilot_enrich_model`. A null title or body is an empty string. The body goes through `enrich_body_strip_markdown` first; if that fails, use the unstripped body.
- In `process_issue`, after the `via sdk` block and before the `DRY_RUN` branch, read the result into two **local** variables (`IFS=$'\t' read -r model model_reason <<< …`) and call `log_issue "$repo" "$n" "model: $model ($model_reason)"`. `process_issue` already declares a `reason` in its crash branch, so name the locals `model` and `model_reason`.
- Extend the subshell call to `MODEL="$model" ENRICH_ACCEPT_LOW="$accept_low" timeout …`.

- [ ] **Step 6: Run the driver tests and the linter**

Run: `bash tests/run-autopilot-driver-tests.sh && shellcheck -x -e SC1091 scripts/autopilot.sh tests/run-autopilot-driver-tests.sh`
Expected: `failed: 0`, no shellcheck output. The two help-text tests pass unchanged, which proves the header kept its length.

- [ ] **Step 7: Commit**

```bash
git add scripts/autopilot.sh tests/run-autopilot-driver-tests.sh
git commit -m "feat(autopilot): pick the enrich model per issue and log it"
```

---

### Task 3: Operator docs

**Files:** `docs/AUTOPILOT.md`, `commands/enrich.md`, `tests/run-autopilot-doc-tests.sh`

- Modify: `docs/AUTOPILOT.md`
- Modify: `commands/enrich.md`
- Modify: `tests/run-autopilot-doc-tests.sh`

**Interfaces:**
- Consumes: the reasons from Task 1 and the log line from Task 2.

- [ ] **Step 1: Write the failing doc checks**

Append to the `has` list in `tests/run-autopilot-doc-tests.sh`:

```bash
has "AUTOPILOT.md has a section on the enrich model (#486)" "$DOC" '## Which model enriches an issue'
has "AUTOPILOT.md documents the model log line (#486)" "$DOC" 'model: <model> (<reason>)'
has "AUTOPILOT.md documents the failed-read fallback (#486)" "$DOC" 'default (issue read failed)'
```

Run: `bash tests/run-autopilot-doc-tests.sh`
Expected: exactly these three fail.

- [ ] **Step 2: Update `docs/AUTOPILOT.md`**

- Add `## Which model enriches an issue` directly before `## Enriching on the API credit (SDK runtime)`. It holds for both runtimes. Content: the seven stages from Task 1's table preceded by the `MODEL` pin from `autopilot.env`; that a `model:fable` label stays on the issue so the implement run still uses Fable; that a previous enrichment in the body is ignored; that a failed read gives Sonnet with `default (issue read failed)`; that Fable and Haiku are never picked here; and that Opus sessions run longer and use up the subscription window or API credit faster, so raise `enrich_timeout` if they time out.
- In the SDK section, replace the paragraph starting ``Model: `claude-sonnet-5` unless `MODEL` is set`` with one sentence that points to the new section.
- Add this row to the log table, directly above the `would: enrich headless[ --accept-low], then dispatch …` row:

```markdown
| `model: <model> (<reason>)` | The model picked for this issue's enrich session and why, in real and `--dry-run` runs; always followed by the issue's outcome line. See "Which model enriches an issue" (#486) |
```

- [ ] **Step 3: Update `commands/enrich.md`**

In "Model by issue size", replace the sentence that starts "The unattended lane is the exception: it takes one `MODEL` per run" (through "`scripts/lib/blocked-models.sh`.") with:

```markdown
The unattended lane picks per issue too, by label and keyword
(`scripts/lib/autopilot-model.sh`, #486): Sonnet or Opus only, because Fable is
refused there by `scripts/lib/blocked-models.sh`. A `MODEL` in `autopilot.env`
pins one model for the whole run.
```

- [ ] **Step 4: Run the full suite**

Run: `just lint && just test`
Expected: both exit 0.

- [ ] **Step 5: Commit**

```bash
git add docs/AUTOPILOT.md commands/enrich.md tests/run-autopilot-doc-tests.sh
git commit -m "docs(autopilot): document the per-issue enrich model"
```
