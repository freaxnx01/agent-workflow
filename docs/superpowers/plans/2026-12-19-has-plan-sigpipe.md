# has-plan SIGPIPE fix Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `build-agent-prompt.sh` report `has-plan=true` on every run whose issue body has `## Implementation Plan`, so run reports stop saying `Plan: none` for enriched issues (#532).

**Architecture:** One line changes: the `printf | grep -q` pipe at `scripts/build-agent-prompt.sh:163` becomes a here-string, which removes the SIGPIPE-under-`pipefail` race. This is the same fix #280 applied in `classify-turns.sh:110-117`. A repeated-run regression test on the 57 KB fixture pins it.

**Tech Stack:** Bash 5, jq, Layer-1 bash tests.

**Spec:** `docs/superpowers/specs/2026-12-19-has-plan-sigpipe-design.md`

## Global Constraints

- **No edits under `.github/workflows/`.**
- **Do not touch `scripts/classify-task.sh`.** #516 owns its `printf | grep -q` sites.
- **Leave the other `printf | grep -q` sites alone** (`classify-failure.sh`, `verify-or-recover-pr.sh`, `integration-status.sh`). They are out of scope.
- **Do not change the prompt text, the comment filter or the forge branches** in `build-agent-prompt.sh`.

## Review Focus

- **A body over the 64 KB pipe buffer whose heading comes early** (the #521 shape) → `has-plan=true`. The 57 KB fixture's heading sits at line 37, which covers this.
- **A body without the heading** → still `has-plan=false`. The existing test covers this; it must stay green.
- **The heading quoted only in a comment** → still `false`. The existing test covers this.
- **A body with CRLF line endings** → `^## Implementation Plan` still matches, because the heading text sits before the `\r`. This behaviour is unchanged and no new test is needed.

---

### Task 1: SIGPIPE-safe has-plan detection

**Files:** `scripts/build-agent-prompt.sh`, `tests/run-build-agent-prompt-tests.sh`

**Interfaces:**
- Consumes: the existing `ISSUE_JSON` seam (an env var holding the `{title, body, comments}` JSON) and the `GITHUB_OUTPUT` line `has-plan=true|false`.
- Produces: no interface change. `has-plan` simply becomes correct.

- [ ] **Step 1: Write the failing test**

Append the following to `tests/run-build-agent-prompt-tests.sh`, at the end of the `has-plan output (/ai-stats depends on it)` section, right after the `plan heading only in a comment → still false` assertion and before the `ISSUE_JSON seam` section:

```bash
# Regression (#532): a LARGE enriched body must report has-plan=true EVERY
# time. `printf "$body" | grep -q` lets grep exit on its first match while
# printf is still writing; printf dies of SIGPIPE and pipefail turns the match
# into false. Same race as #280 in classify-turns.sh. It hit 25/25 locally on
# this 57KB fixture. One run proves nothing, so assert over repeated runs.
big_json="$(jq -n --rawfile b "$HERE/fixtures/issue-body-large-plan.md" \
  '{title: "big", body: $b, comments: []}')"
big_dir="$(mktemp -d)"
big_stable=true
big_got=''
for _i in $(seq 1 25); do
  : > "$big_dir/ghout"
  env ISSUE_JSON="$big_json" ISSUE_NUMBER=42 REPO=o/r \
    PROMPT_FILE="$big_dir/prompt.md" GITHUB_OUTPUT="$big_dir/ghout" \
    bash "$SCRIPT" >/dev/null 2>&1
  big_got="$(cat "$big_dir/ghout")"
  if [[ "$big_got" != *'has-plan=true'* ]]; then
    big_stable=false
    break
  fi
done
rm -rf "$big_dir"
if [[ "$big_stable" == true ]]; then
  pass "57KB enriched body → has-plan=true on all 25 runs (no SIGPIPE race)"
else
  fail "57KB enriched body → has-plan=true on all 25 runs (no SIGPIPE race)" "got: $big_got"
fi
```

- [ ] **Step 2: Run the test and confirm it fails**

Run: `bash tests/run-build-agent-prompt-tests.sh 2>&1 | grep -E 'SIGPIPE|passed'`
Expected: `✗ 57KB enriched body → has-plan=true on all 25 runs (no SIGPIPE race)` with `got: … has-plan=false`, and a non-zero failed count.

- [ ] **Step 3: Fix the detection in `scripts/build-agent-prompt.sh:162-165`**

Replace the pipe with a here-string, and leave the rest of the block as it is:

```bash
if grep -qi '^## Implementation Plan' <<< "$body"; then
```

Extend the comment above `has_plan=false` by one or two lines saying that this must be a here-string and not `printf | grep -q`, because of the SIGPIPE race under `pipefail`. Cite `classify-turns.sh` (#280) and #532.

- [ ] **Step 4: Run the test file and confirm everything passes**

Run: `bash tests/run-build-agent-prompt-tests.sh`
Expected: `0 failed`, and the new SIGPIPE assertion shows `✓`.

- [ ] **Step 5: Run lint and the full suite**

Run: `shellcheck -x -e SC1091 scripts/build-agent-prompt.sh tests/run-build-agent-prompt-tests.sh && bash tests/run-all.sh`
Expected: shellcheck prints nothing, and `run-all.sh` exits 0.

- [ ] **Step 6: Commit**

```bash
git add scripts/build-agent-prompt.sh tests/run-build-agent-prompt-tests.sh
git commit -m "fix(report): detect the plan heading without a SIGPIPE race

Closes #532"
```
