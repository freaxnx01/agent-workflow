# pipeline-resume.sh re-label re-dispatch Implementation Plan

> **For agentic workers:** implement task-by-task with TDD. Steps use `- [ ]` checkboxes.

**Issue:** #684 · **Spec:** `docs/superpowers/specs/2026-12-07-resume-relabel-redispatch-design.md`

**Goal:** `pipeline-resume.sh` re-dispatches by removing and re-adding `ai-implement` (no `gh workflow run`), and a resume that could not re-dispatch every issue reopens the alarm it closed and exits 1.

**Architecture:** Only `scripts/pipeline-resume.sh` changes behaviour. `scripts/lib/paused-issues.sh` is untouched. Tests live in `tests/run-pipeline-alarm-tests.sh` (section "Task 6: pipeline-resume.sh" at ~line 837), driven by the `gh` mock (`tests/mocks/gh`, `GH_MOCK_FAIL_MAP`).

## Global Constraints

- Bash prelude `set -euo pipefail` + `IFS=$'\n\t'`; shellcheck clean (`shellcheck -x -e SC1091`).
- Keep the #536 order: `ai:paused` is removed BEFORE the issue is re-dispatched.
- Keep: the alarm is closed BEFORE any issue is re-dispatched.
- No `gh workflow run` and no `CONSUMER_WORKFLOW` left in `pipeline-resume.sh`.
- Do not touch `scripts/retry-dispatch.sh` (spec: out of scope, follow-up).
- Never modify an assertion just to turn it green; the assertions below change because the specified behaviour changed.

## Verification command

```bash
bash tests/run-pipeline-alarm-tests.sh && shellcheck -x -e SC1091 scripts/pipeline-resume.sh tests/run-pipeline-alarm-tests.sh
```

### Task 1: Rewrite the resume tests for the new behaviour (red)

**Files:** Modify `tests/run-pipeline-alarm-tests.sh` (section `pipeline-resume`, ~lines 837-995).

**Interfaces:** the dispatch signal in the gh log is now the line `issue edit <n> --repo freaxnx01/game-rhyflitzer --add-label ai-implement`; the old signals `workflow run` / `issue-number=<n>` must never appear.

- [ ] **Step 1: Update the existing assertions**

Mapping; every one keeps its meaning:

| Old | New |
|---|---|
| `grep -c 'workflow run'` equals 1 (only the queued issue) | `grep -c -- '--add-label ai-implement'` equals 1 |
| `assert_contains "$gh_log" 'issue-number=12'` | `assert_contains "$gh_log" 'issue edit 12 --repo freaxnx01/game-rhyflitzer --add-label ai-implement'` |
| `assert_not_contains ... 'issue-number=34'` | same with `issue edit 34 ... --add-label ai-implement` |
| `run_line` / `issue-number=12` greps (ordering tests) | grep `'issue edit 12 .*--add-label ai-implement'` |
| `grep -c 'workflow run'` equals 0 (no alarm, dry run, unreadable list) | `grep -c -- '--add-label ai-implement'` equals 0 |
| forged-alarm `issue-number=666` / `667` not dispatched | `issue edit 666 ` / `issue edit 667 ` not in the log |
| fail-map `workflow run` (failed dispatch tests) | `--add-label ai-implement` |
| "failed clear -> still exit 0" | `assert_equals "$ec" 1` (a dispatchable issue was not dispatched) |

- [ ] **Step 2: Add the failing tests for the new behaviour**

```bash
# #684: no workflow_dispatch anywhere — the label event is the dispatch.
d="$(mktemp -d)"
resume_run "$d" resume-alarm.json resume-paused-issues.json >/dev/null
assert_equals "$(grep -c 'workflow run' "$d/gh" || true)" 0 "no gh workflow run (#684)"
assert_contains "$(cat "$d/gh")" 'issue edit 12 --repo freaxnx01/game-rhyflitzer --remove-label ai-implement' \
  "the dispatch label is removed first (#684)"
rm -rf "$d"

# #684: remove ai-implement strictly before the add.
d="$(mktemp -d)"
resume_run "$d" resume-alarm.json resume-paused-issues.json >/dev/null
rm_line="$(grep -n 'issue edit 12 .*--remove-label ai-implement' "$d/gh" | head -1 | cut -d: -f1)"
add_line="$(grep -n 'issue edit 12 .*--add-label ai-implement' "$d/gh" | head -1 | cut -d: -f1)"
if [[ -n "$rm_line" && -n "$add_line" ]] && (( rm_line < add_line )); then
  pass "ai-implement is removed before it is re-added (#684)"
else
  fail "ai-implement is removed before it is re-added (#684)" "remove at ${rm_line:-none}, add at ${add_line:-none}"
fi
rm -rf "$d"

# #684: a successful resume exits 0 and leaves the alarm closed.
d="$(mktemp -d)"
ec=0
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json)" || ec=$?
assert_equals "$ec" 0 "full success -> exit 0 (#684)"
assert_equals "$(grep -c 'issue reopen' "$d/gh" || true)" 0 "full success -> alarm stays closed (#684)"
rm -rf "$d"

# #684: an issue that cannot be re-labelled -> alarm reopened, exit 1, issue named.
d="$(mktemp -d)"
printf -- 'issue edit 12 --repo freaxnx01/game-rhyflitzer --add-label ai-implement\n' > "$d/fail-map"
ec=0
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json GH_MOCK_FAIL_MAP="$d/fail-map")" || ec=$?
assert_equals "$ec" 1 "failed re-dispatch -> exit 1 (#684)"
assert_contains "$(cat "$d/gh")" 'issue reopen 7' "failed re-dispatch -> the alarm it closed is reopened (#684)"
assert_contains "$out" '#12' "failed re-dispatch -> names the issue (#684)"
assert_not_contains "$out" 'resumed 0 issue(s) in' "failed re-dispatch -> never the bare success line (#684)"
close_line="$(grep -n 'issue close 7' "$d/gh" | head -1 | cut -d: -f1)"
reopen_line="$(grep -n 'issue reopen 7' "$d/gh" | head -1 | cut -d: -f1)"
if [[ -n "$close_line" && -n "$reopen_line" ]] && (( close_line < reopen_line )); then
  pass "the alarm is still closed first, reopened after the loop (#684)"
else
  fail "the alarm is still closed first, reopened after the loop (#684)" "close ${close_line:-none}, reopen ${reopen_line:-none}"
fi
rm -rf "$d"

# #684: no open alarm (closed by hand) + a failure -> nothing to reopen, still exit 1.
d="$(mktemp -d)"
printf -- '--add-label ai-implement\n' > "$d/fail-map"
ec=0
out="$(resume_run "$d" alarm-list-empty.json resume-paused-issues.json GH_MOCK_FAIL_MAP="$d/fail-map")" || ec=$?
assert_equals "$ec" 1 "failure without an alarm -> exit 1 (#684)"
assert_equals "$(grep -c 'issue reopen' "$d/gh" || true)" 0 "failure without an alarm -> nothing to reopen (#684)"
rm -rf "$d"

# #684: a skipped issue (no ai-implement) is not a failure.
d="$(mktemp -d)"
ec=0
out="$(resume_run "$d" resume-alarm.json resume-paused-issues.json)" || ec=$?
assert_contains "$out" 'skipping #34' "skipped issue is still reported (#684)"
assert_equals "$ec" 0 "a skipped issue does not fail the resume (#684)"
rm -rf "$d"
```

- [ ] **Step 3: Run `bash tests/run-pipeline-alarm-tests.sh`.** Expected: the new and updated resume assertions FAIL (the script still calls `gh workflow run`); earlier sections still pass.

### Task 2: Implement the re-label dispatch and the failure policy (green)

**Files:** Modify `scripts/pipeline-resume.sh`.

**Interfaces:** `redispatch_issue <n>` still returns 0 only when the issue was dispatched; new helper `relabel_dispatch <n>`; new variables `closed_alarms` and `failed_issues` (arrays).

- [ ] **Step 1: Replace the dispatch step.** Add above `redispatch_issue`:

```bash
# relabel_dispatch <n> — start a run the way every consumer stub is triggered:
# the `labeled` event of DISPATCH_LABEL. Removing it first makes the add a real
# new event even when the label is still on the issue. Returns 0 when both
# writes succeeded (#684).
relabel_dispatch() {
  local issue="$1"
  gh issue edit "$issue" --repo "$REPO" --remove-label "$DISPATCH_LABEL" >/dev/null 2>&1 || return 1
  gh issue edit "$issue" --repo "$REPO" --add-label "$DISPATCH_LABEL" >/dev/null 2>&1
}
```

In `redispatch_issue`, replace the `gh workflow run ... if/fi` block with `if relabel_dispatch "$issue"; then printf 're-dispatched #%s as attempt 1\n' "$issue"; return 0; fi`. Keep the `paused_issue_mark "$issue" || true` re-mark, and change the warning text to `warning: could not re-dispatch #%s — it keeps %s; re-add %s by hand if it is missing, or run this again`.

- [ ] **Step 2: Track failures and closed alarms.** Initialise `closed_alarms=()` and `failed_issues=()` before the close loop. Append an alarm to `closed_alarms` only when `gh issue close` succeeded. In the main loop use `if redispatch_issue "$issue"; then resumed=$((resumed + 1)); else failed_issues+=("$issue"); fi`. The skipped branch (no `ai-implement`) keeps its `continue` and is not a failure.

- [ ] **Step 3: Add the end-of-run policy**, replacing the final `printf`:

```bash
if (( ${#failed_issues[@]} > 0 )); then
  failed_list=''
  for issue in "${failed_issues[@]}"; do failed_list+=" #${issue}"; done
  for alarm in ${closed_alarms[@]+"${closed_alarms[@]}"}; do
    gh issue reopen "$alarm" --repo "$REPO" \
      --comment "\`pipeline-resume.sh\` could not re-dispatch${failed_list} — the pause is back on until a resume re-dispatches them." \
      >/dev/null 2>&1 || printf 'warning: could not reopen alarm #%s\n' "$alarm" >&2
  done
  printf 'pipeline-resume: resumed %d issue(s), %d could not be re-dispatched:%s\n' \
    "$resumed" "${#failed_issues[@]}" "$failed_list" >&2
  exit 1
fi
printf 'pipeline-resume: resumed %d issue(s) in %s\n' "$resumed" "$REPO"
```

- [ ] **Step 4: Header and env cleanup.** Remove `CONSUMER_WORKFLOW` (variable and header line) and the `actions: write` mention; the DRY_RUN message says "re-label". Document exit code 1 as "the ai:paused list could not be read, OR at least one issue could not be re-dispatched (the alarm is reopened)". Keep the "alarm closed FIRST" paragraph and add why it is reopened on failure.

- [ ] **Step 5: Run the verification command.** All resume assertions pass; shellcheck is clean.

### Task 3: Docs

**Files:** Modify `docs/ALARMS.md` ("How to resume", ~lines 53-80).

- [ ] **Step 1:** Replace the "dispatches second" and "Nothing is dispatched with `-f attempt=`" wording with the re-label behaviour: each issue loses and regains `ai-implement`; the `labeled` run is attempt 1; if any issue cannot be re-dispatched the script reopens the alarm it closed, names the issues and exits 1 — fix the cause and run it again.
- [ ] **Step 2:** Add a sentence: run it with a login or PAT, not a workflow's default `GITHUB_TOKEN` — events caused by that token do not start runs.
- [ ] **Step 3:** After `git add`, run `pre-commit run --files docs/ALARMS.md scripts/pipeline-resume.sh tests/run-pipeline-alarm-tests.sh`.

### Task 4: Full suite

- [ ] **Step 1:** Run `bash tests/run-script-tests.sh` (the full layer-1 suite).
- [ ] **Step 2:** `grep -n "CONSUMER_WORKFLOW\|workflow run" scripts/pipeline-resume.sh` prints nothing.
