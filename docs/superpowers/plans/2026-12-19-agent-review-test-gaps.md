# agent-review Test Gaps and Inline-Bash Waiver Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close the five non-blocking findings from the #739 reviews (#847):

- Layer-2 scenarios that stub mode can reach but nobody covers
- missing Layer-1 tests for `check-review-exists.sh` and `find-pipeline-pr.sh`
- `find-pipeline-pr.sh` reading a lookup error as "PR not found"
- the inline mirror bash in `agent-review.yml`
- no trace on the PR or issue when the CLI install fails

**Architecture:** One new script, `scripts/mirror-local-scripts.sh`, replaces the three mirror steps in `agent-review.yml`. It gets its own test runner. `find-pipeline-pr.sh`'s PR-mode fetch captures stderr and puts a read failure in `reason`. `agent-review.yml` gains:

- a test-only `stub-gate-pr-json` input
- a test-only `outcome-label` output
- a `Mark issue runner-blocked` step that reuses `post-runner-block.sh`

`agent-review.test.yml` gains three callers and tighter assertions.

**Tech Stack:** Bash 5, gh CLI, GitHub Actions. Layer-1 tests in `tests/run-script-tests.sh` and a new `tests/run-mirror-local-scripts-tests.sh`, with `tests/mocks/gh`. Layer-2 act tests in `.github/workflows/agent-review.test.yml`.

**Spec:** `docs/superpowers/specs/2026-12-19-agent-review-test-gaps-design.md`

## Global Constraints

- **Scope:** only the three mirror steps in `agent-review.yml`. Do not touch the mirror steps in `agent-implement.yml`, `issue-intake.yml`, `chain-dispatch.yml`, `pipeline-health.yml`, `backlog-milestone.yml` or `game-release.yml`.
- **Mirror path:** the mirror step runs `bash scripts/mirror-local-scripts.sh`, relative to the workspace root. Never `.claude-pipeline/scripts/…`: that directory does not exist until this step creates it. The relative path works because the step only runs under `local-scripts: true`, where the checkout is agent-workflow itself.
- **Additive interface:** new `workflow_call` inputs and outputs are test-only and optional, with defaults. No existing input, output or default changes.
- **`find-pipeline-pr.sh` PR mode:**
  - A read failure keeps exit 0 with `found=false`.
  - A read failure never yields `reason=PR not found`.
  - The reason is a single line, so it cannot forge a `GITHUB_OUTPUT` line.
- **`find-pipeline-pr.sh` issue mode** is unchanged.
- **Script prelude:** `set -euo pipefail` + `IFS=$'\n\t'`.
- **Must stay green:**
  - `shellcheck -x -e SC1091`
  - `actionlint`
  - `bash tests/run-all.sh`

## Review Focus

- **Mirror step path.** It must not point into `.claude-pipeline/`, or every self-test job breaks on its first step (Task 2).
- **Gate find steps.** Each must fall back to `stub-pr-json` when `stub-gate-pr-json` is empty. Otherwise the six existing scenarios lose their PR in the gates (Task 5).
- **Read-failure exit code.** A read failure in PR mode must not exit non-zero. In a gate job that would skip `post-auto-review-block.sh` and post nothing (Task 3).
- **Lane-`none` assertions.** Gate outputs are empty when the gate is skipped, so assert `!= true`, not `== false` (Task 6).

---

### Task 1: `mirror-local-scripts.sh` and its tests

**Files:** `scripts/mirror-local-scripts.sh`, `tests/run-mirror-local-scripts-tests.sh`

- Create: `scripts/mirror-local-scripts.sh`
- Create: `tests/run-mirror-local-scripts-tests.sh`

- [ ] **Step 1: Write the failing test**

Create `tests/run-mirror-local-scripts-tests.sh` (executable). The last section deliberately fails until Task 2 lands. Keep it: it is the guard that the workflow uses the script.

```bash
#!/usr/bin/env bash
#
# run-mirror-local-scripts-tests.sh — Layer-1 tests for
# scripts/mirror-local-scripts.sh (#847). Temp dirs only; no network.
#
# Usage: tests/run-mirror-local-scripts-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/mirror-local-scripts.sh"
REVIEW_WORKFLOW="$ROOT/.github/workflows/agent-review.yml"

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
  [ $# -gt 1 ] && printf '      %s\n' "$2"
  return 0
}
assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    pass "$name"
  else
    fail "$name" "expected: $expected | actual: $actual"
  fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# make_src <dir> [extra-subdir...] — a fake agent-workflow checkout.
make_src() {
  local dir="$1"; shift
  mkdir -p "$dir/scripts/lib"
  printf 'a\n' > "$dir/scripts/a.sh"
  printf 'b\n' > "$dir/scripts/lib/b.sh"
  local sub
  for sub in "$@"; do
    mkdir -p "$dir/$sub"
    printf 'x\n' > "$dir/$sub/x.txt"
  done
}

section "full copy"
src="$WORK/full"; make_src "$src" tests/mocks tests/fixtures
rc=0; SRC_ROOT="$src" DEST="$src/.claude-pipeline" bash "$SCRIPT" || rc=$?
assert_eq "full_copy_exit_0" "0" "$rc"
assert_eq "full_copy_scripts" "a" "$(cat "$src/.claude-pipeline/scripts/a.sh")"
assert_eq "full_copy_nested_lib" "b" "$(cat "$src/.claude-pipeline/scripts/lib/b.sh")"
assert_eq "full_copy_mocks" "x" "$(cat "$src/.claude-pipeline/tests/mocks/x.txt")"
assert_eq "full_copy_fixtures" "x" "$(cat "$src/.claude-pipeline/tests/fixtures/x.txt")"

section "tests/mocks absent"
src="$WORK/nomocks"; make_src "$src" tests/fixtures
rc=0; SRC_ROOT="$src" DEST="$src/.claude-pipeline" bash "$SCRIPT" || rc=$?
assert_eq "no_mocks_exit_0" "0" "$rc"
assert_eq "no_mocks_dest_dir_still_created" "yes" "$([[ -d "$src/.claude-pipeline/tests/mocks" ]] && echo yes || echo no)"
assert_eq "no_mocks_fixtures_copied" "x" "$(cat "$src/.claude-pipeline/tests/fixtures/x.txt")"

section "tests/fixtures absent"
src="$WORK/nofixtures"; make_src "$src" tests/mocks
rc=0; SRC_ROOT="$src" DEST="$src/.claude-pipeline" bash "$SCRIPT" || rc=$?
assert_eq "no_fixtures_exit_0" "0" "$rc"
assert_eq "no_fixtures_dest_dir_still_created" "yes" "$([[ -d "$src/.claude-pipeline/tests/fixtures" ]] && echo yes || echo no)"
assert_eq "no_fixtures_mocks_copied" "x" "$(cat "$src/.claude-pipeline/tests/mocks/x.txt")"

section "defaults — run from the checkout root"
src="$WORK/defaults"; make_src "$src" tests/mocks tests/fixtures
rc=0; (cd "$src" && env -u SRC_ROOT -u DEST bash "$SCRIPT") || rc=$?
assert_eq "defaults_exit_0" "0" "$rc"
assert_eq "defaults_dest_is_claude_pipeline" "a" "$(cat "$src/.claude-pipeline/scripts/a.sh")"

section "scripts/ missing → exit 2"
src="$WORK/empty"; mkdir -p "$src"
rc=0; SRC_ROOT="$src" DEST="$src/.claude-pipeline" bash "$SCRIPT" 2>/dev/null || rc=$?
assert_eq "missing_scripts_exit_2" "2" "$rc"

section "agent-review.yml mirrors through the script"
count="$(grep -c 'run: bash scripts/mirror-local-scripts.sh' "$REVIEW_WORKFLOW" || true)"
assert_eq "agent_review_three_mirror_steps_use_script" "3" "$count"
inline="$(grep -c 'cp -r scripts/\. \.claude-pipeline' "$REVIEW_WORKFLOW" || true)"
assert_eq "agent_review_no_inline_mirror_left" "0" "$inline"

printf '\n%s─────%s\n' "$C_DIM" "$C_OFF"
printf '  %s%d passed%s' "$C_GREEN" "$PASS" "$C_OFF"
if [ "$FAIL" -gt 0 ]; then
  printf ', %s%d failed%s\n' "$C_RED" "$FAIL" "$C_OFF"
  printf '\nFailed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf '  - %s\n' "$n"; done
  exit 1
fi
printf '\n'
exit 0
```

- [ ] **Step 2: Run it and watch it fail**

Run: `bash tests/run-mirror-local-scripts-tests.sh`
Expected: FAIL. The script does not exist yet.

- [ ] **Step 3: Write the script**

Create `scripts/mirror-local-scripts.sh` (executable):

```bash
#!/usr/bin/env bash
#
# mirror-local-scripts.sh — Self-test mode only (`local-scripts: true`): copy
# this checkout's scripts/, tests/mocks/ and tests/fixtures/ into
# .claude-pipeline/, where every later step expects the pipeline scripts.
# Replaces the inline mirror bash in agent-review.yml (#847).
#
# Run it by a path relative to the checkout root (bash scripts/…), never
# from .claude-pipeline/: this script is what creates that directory.
#
# Optional environment variables:
#   SRC_ROOT  checkout to copy from (default: .)
#   DEST      mirror target (default: .claude-pipeline)
#
# Exit codes:
#   0  mirrored (absent tests/mocks or tests/fixtures are skipped; their
#      target directories are still created)
#   2  $SRC_ROOT/scripts does not exist
set -euo pipefail
IFS=$'\n\t'

SRC_ROOT="${SRC_ROOT:-.}"
DEST="${DEST:-.claude-pipeline}"

if [[ ! -d "$SRC_ROOT/scripts" ]]; then
  printf 'error: %s/scripts not found — run from the agent-workflow checkout\n' "$SRC_ROOT" >&2
  exit 2
fi

# mirror_dir <relative-dir> — create the target, copy the source when present.
mirror_dir() {
  mkdir -p "$DEST/$1"
  [[ -d "$SRC_ROOT/$1" ]] || return 0
  cp -r "$SRC_ROOT/$1/." "$DEST/$1/"
}

mirror_dir scripts
mirror_dir tests/mocks
mirror_dir tests/fixtures
```

- [ ] **Step 4: Run the tests**

Run: `bash tests/run-mirror-local-scripts-tests.sh`
Expected: every section passes except "agent-review.yml mirrors through the script" (count 0, inline 3). Task 2 fixes that.

- [ ] **Step 5: Lint**

Run: `shellcheck -x -e SC1091 scripts/mirror-local-scripts.sh tests/run-mirror-local-scripts-tests.sh`
Expected: no output.

- [ ] **Step 6: Commit**

```bash
git add scripts/mirror-local-scripts.sh tests/run-mirror-local-scripts-tests.sh
git commit -m "test(review): add mirror-local-scripts.sh with Layer-1 tests (#847)"
```

### Task 2: Use the script in `agent-review.yml`'s three mirror steps

**Files:** `.github/workflows/agent-review.yml`

- Modify: `.github/workflows/agent-review.yml`

- [ ] **Step 1: Replace each of the three steps**

In the `review`, `gate_human_merge` and `gate_ai_merge` jobs, replace each block that reads:

```yaml
      - name: Mirror local scripts to .claude-pipeline (self-test mode)
        if: ${{ inputs.local-scripts }}
        run: |
          mkdir -p .claude-pipeline/scripts \
                   .claude-pipeline/tests/mocks \
                   .claude-pipeline/tests/fixtures
          cp -r scripts/. .claude-pipeline/scripts/
          if [[ -d tests/mocks ]]; then
            cp -r tests/mocks/. .claude-pipeline/tests/mocks/
          fi
          if [[ -d tests/fixtures ]]; then
            cp -r tests/fixtures/. .claude-pipeline/tests/fixtures/
          fi
```

with:

```yaml
      - name: Mirror local scripts to .claude-pipeline (self-test mode)
        # Checkout-relative path: this step creates .claude-pipeline/ (#847).
        if: ${{ inputs.local-scripts }}
        run: bash scripts/mirror-local-scripts.sh
```

- [ ] **Step 2: Run the tests and lint**

Run: `bash tests/run-mirror-local-scripts-tests.sh && actionlint .github/workflows/agent-review.yml`
Expected: all pass, and actionlint prints nothing.

- [ ] **Step 3: Commit**

```bash
git add .github/workflows/agent-review.yml
git commit -m "refactor(review): mirror local scripts through one tested script (#847)"
```

### Task 3: `find-pipeline-pr.sh` tells "not found" from "could not read"

**Files:** `scripts/find-pipeline-pr.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/find-pipeline-pr.sh`
- Modify: `tests/run-script-tests.sh`

- [ ] **Step 1: Write the failing tests**

In `tests/run-script-tests.sh`, section `find-pipeline-pr — discover the draft PR opened for an issue`, add these assertions directly after the first "One draft PR closing the issue → found" block. This is issue mode:

```bash
assert_contains "$out" 'issue-number=42' "issue mode: emits issue-number from ISSUE_NUMBER"
assert_equals "$(grep '^reason=' <<<"$out")" "reason=" "issue mode: reason is empty"
```

After the `PR mode: unknown PR refused` assertion, add:

```bash
# A gh read failure must not read as "PR not found" (#847).
FP_FAIL_MAP="$(mktemp)"; FP_MOCK_LOG="$(mktemp)"
printf 'pr view\tGraphQL: Could not resolve to a PullRequest with the number of 17. (repository.pullRequest)\n' > "$FP_FAIL_MAP"
out="$(find_pr_run env -u ISSUE_NUMBER -u PIPELINE_PR_JSON PATH="$MOCKS:$PATH" \
  GH_MOCK_LOG="$FP_MOCK_LOG" GH_MOCK_FAIL_MAP="$FP_FAIL_MAP" PR_NUMBER=17 REPO=o/r)"
assert_contains "$out" 'reason=PR not found' "PR mode: gh says the PR does not exist → PR not found"

printf 'pr view\tHTTP 401: Bad credentials (https://api.github.com/graphql)\n' > "$FP_FAIL_MAP"
out="$(find_pr_run env -u ISSUE_NUMBER -u PIPELINE_PR_JSON PATH="$MOCKS:$PATH" \
  GH_MOCK_LOG="$FP_MOCK_LOG" GH_MOCK_FAIL_MAP="$FP_FAIL_MAP" PR_NUMBER=17 REPO=o/r)"
assert_contains "$out" 'found=false' "PR mode: auth error → found=false"
assert_contains "$out" 'reason=could not read PR #17: HTTP 401: Bad credentials' "PR mode: auth error → read-failure reason"
assert_not_contains "$out" 'reason=PR not found' "PR mode: auth error is not reported as not found"

printf 'pr view\n' > "$FP_FAIL_MAP"
ec="$(run_capture_ec env -u ISSUE_NUMBER -u PIPELINE_PR_JSON PATH="$MOCKS:$PATH" \
  GH_MOCK_LOG="$FP_MOCK_LOG" GH_MOCK_FAIL_MAP="$FP_FAIL_MAP" PR_NUMBER=17 REPO=o/r bash "$FIND_PR")"
assert_equals "$ec" "0" "PR mode: a read failure still exits 0 (the gate must post its block)"
out="$(find_pr_run env -u ISSUE_NUMBER -u PIPELINE_PR_JSON PATH="$MOCKS:$PATH" \
  GH_MOCK_LOG="$FP_MOCK_LOG" GH_MOCK_FAIL_MAP="$FP_FAIL_MAP" PR_NUMBER=17 REPO=o/r)"
assert_contains "$out" 'reason=could not read PR #17: gh pr view failed' "PR mode: silent gh failure → generic read-failure reason"
rm -f "$FP_FAIL_MAP" "$FP_MOCK_LOG"
```

- [ ] **Step 2: Run them and watch them fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '✗|passed'`
Expected: the auth-error and silent-failure assertions fail, because today's reason is `PR not found`. The issue-mode assertions should already pass: they pin existing behaviour.

- [ ] **Step 3: Implement**

In `scripts/find-pipeline-pr.sh`:

1. In the header's output list, change the `reason` line to:

```bash
#   reason     Why the PR was refused (PR mode only; empty when found). A gh
#              read failure other than "no such PR" gives
#              "could not read PR #<n>: <first stderr line>" (#847).
```

2. Replace `fetch_pr` and `select_by_pr` with:

```bash
# fetch_pr — sets PR_JSON (the PR object, or {}) and FETCH_ERROR (empty, or
# the first line of gh's stderr when the read failed for any reason other than
# "no such PR"). Globals, not stdout: a $(...) subshell would lose FETCH_ERROR.
fetch_pr() {
  PR_JSON='{}'
  FETCH_ERROR=''
  if [[ -n "${PIPELINE_PR_JSON:-}" ]]; then
    PR_JSON="$PIPELINE_PR_JSON"
    return
  fi
  local err_file
  err_file="$(mktemp)"
  if PR_JSON="$(gh pr view "$PR_NUMBER" --repo "$REPO" \
      --json number,state,isDraft,isCrossRepository,headRefOid,headRefName,author,body,closingIssuesReferences \
      2>"$err_file")"; then
    rm -f "$err_file"
    return
  fi
  PR_JSON='{}'
  if ! grep -q 'Could not resolve to a PullRequest' "$err_file"; then
    FETCH_ERROR="$(head -n1 "$err_file" | tr -d '\r')"
    FETCH_ERROR="${FETCH_ERROR:-gh pr view failed}"
  fi
  rm -f "$err_file"
}
```

```bash
select_by_pr() {
  local reason=''
  fetch_pr
  if [[ -n "$FETCH_ERROR" ]]; then
    reason="could not read PR #$PR_NUMBER: $FETCH_ERROR"
  else
    reason="$(pr_refusal "$PR_JSON")"
  fi
  if [[ -z "$reason" ]]; then
    ISSUE_NUMBER="$(issue_of_pr "$PR_JSON" "$REPO")"
    [[ -n "$ISSUE_NUMBER" ]] || reason="PR does not close exactly one issue in $REPO"
  fi
  SELECTED='{}'
  if [[ -z "$reason" ]]; then
    SELECTED="$(select_from_json "[$PR_JSON]" "$ALLOWED_JSON" "$ISSUE_NUMBER" "$REPO")"
    [[ -n "$(printf '%s' "$SELECTED" | jq -r '.number // ""')" ]] \
      || reason='PR author is not in the pipeline author allowlist'
  fi
  REASON="$reason"
}
```

- [ ] **Step 4: Run the tests**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '✗|passed'`
Expected: no `✗`.

- [ ] **Step 5: Lint and commit**

```bash
shellcheck -x -e SC1091 scripts/find-pipeline-pr.sh tests/run-script-tests.sh
git add scripts/find-pipeline-pr.sh tests/run-script-tests.sh
git commit -m "fix(review): report a PR read failure instead of PR not found (#847)"
```

### Task 4: `check-review-exists.sh` — exit-1 test and GitHub-only header

**Files:** `scripts/check-review-exists.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/check-review-exists.sh`
- Modify: `tests/run-script-tests.sh`

- [ ] **Step 1: Write the test**

In `tests/run-script-tests.sh`, section `check-review-exists — pre-check before any agent call (#739)`, add after the `missing PR_NUMBER → exit 2` assertion:

```bash
# The comment fetch fails → exit 1 and no `exists=` output (#847).
CRE_FAIL_MAP="$(mktemp)"; CRE_MOCK_LOG="$(mktemp)"; CRE_OUT="$(mktemp)"
printf 'pr view\tHTTP 502: Bad Gateway\n' > "$CRE_FAIL_MAP"
rc=0
env -u EXISTING_COMMENTS PATH="$MOCKS:$PATH" GH_MOCK_LOG="$CRE_MOCK_LOG" \
  GH_MOCK_FAIL_MAP="$CRE_FAIL_MAP" GITHUB_OUTPUT="$CRE_OUT" \
  PR_NUMBER=5 REPO=o/r HEAD_SHA="$SHA_A" bash "$EXISTS" >/dev/null 2>&1 || rc=$?
assert_equals "$rc" "1" "comment fetch fails → exit 1"
assert_equals "$(cat "$CRE_OUT")" "" "comment fetch fails → no exists= output"
rm -f "$CRE_FAIL_MAP" "$CRE_MOCK_LOG" "$CRE_OUT"
```

- [ ] **Step 2: Run it**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E 'comment fetch fails|passed'`
Expected: both assertions pass. The behaviour exists; this pins it. If either fails, stop and report: that is a real bug, not a test to adjust.

- [ ] **Step 3: Add the header line**

In `scripts/check-review-exists.sh`, directly after the line `# dispatch for the same head spends nothing and posts nothing (#739).`, add:

```bash
#
# GitHub-only: it reads comments with `gh pr view`, not the forge-neutral
# `forge_pr_comments_json` (scripts/lib/forge.sh), as agent-review.yml is.
```

- [ ] **Step 4: Lint and commit**

```bash
shellcheck -x -e SC1091 scripts/check-review-exists.sh
git add scripts/check-review-exists.sh tests/run-script-tests.sh
git commit -m "test(review): pin check-review-exists exit 1 on a failed fetch (#847)"
```

### Task 5: `agent-review.yml` seams and the runner-blocked step

**Files:** `.github/workflows/agent-review.yml`

- Modify: `.github/workflows/agent-review.yml`

- [ ] **Step 1: Add the `stub-gate-pr-json` input**

Directly after the `stub-pr-json` input:

```yaml
      stub-gate-pr-json:
        description: |
          Test-only. One PR object replacing `gh pr view` in the gate jobs
          only; empty uses `stub-pr-json`. Lets a scenario make the gate's
          own lookup disagree with the review job's (verdict binding).
        type: string
        default: ''
```

- [ ] **Step 2: Use it in both gate jobs**

In `gate_human_merge` and `gate_ai_merge`, in the `Find the pipeline PR` step (not the one in the `review` job), change:

```yaml
          PIPELINE_PR_JSON: ${{ inputs.stub-pr-json }}
```

to:

```yaml
          PIPELINE_PR_JSON: ${{ inputs.stub-gate-pr-json || inputs.stub-pr-json }}
```

- [ ] **Step 3: Surface `outcome-label`**

In both gate jobs' `outputs:`, add:

```yaml
      outcome-label:   ${{ steps.verify_mock.outputs.outcome-label }}
```

In the `workflow_call` `outputs:`, after `merge-attempted`, add:

```yaml
      outcome-label:
        description: Test-only. Label the gate's block step applied (gh mock log); empty when none.
        value: ${{ jobs.gate_human_merge.outputs.outcome-label || jobs.gate_ai_merge.outputs.outcome-label }}
```

- [ ] **Step 4: Add the runner-blocked step**

In the `review` job, directly after the `Install Claude Code CLI` step:

```yaml
      - name: Mark issue runner-blocked
        # As in agent-implement.yml (#384): without it a failed install aborts
        # the job and posts nothing on the PR or issue (#847). Not reachable
        # under act: stub mode skips the install.
        if: failure() && steps.install_cli.outcome == 'failure'
        env:
          GH_TOKEN: ${{ github.token }}
          REPO: ${{ github.repository }}
          ISSUE_NUMBER: ${{ steps.find_pr.outputs.issue-number }}
          PR_NUMBER: ${{ steps.find_pr.outputs.pr-number }}
          EXIT_CODE: ${{ steps.install_cli.outputs.exit-code }}
          JOB_NAME: AI review (review-only rerun)
        run: bash .claude-pipeline/scripts/post-runner-block.sh
```

- [ ] **Step 5: Lint and run the suite**

Run: `actionlint .github/workflows/agent-review.yml && bash tests/run-all.sh`
Expected: actionlint prints nothing, and every runner passes. That includes the `agent-review.test.yml — caller permissions cover the callee` section, since job permissions are unchanged.

- [ ] **Step 6: Commit**

```bash
git add .github/workflows/agent-review.yml
git commit -m "feat(review): add gate stub seam, outcome-label and runner-blocked trace (#847)"
```

### Task 6: New Layer-2 scenarios in `agent-review.test.yml`

**Files:** `.github/workflows/agent-review.test.yml`

- Modify: `.github/workflows/agent-review.test.yml`

- [ ] **Step 1: Update the header comment**

Change `The numbers 9101–9106 are fixed` to `The numbers 9101–9109 are fixed`.

- [ ] **Step 2: Add three callers**

After `call-ai-merge-approve`:

```yaml
  call-lane-none:
    name: Review-only — no lane opted in
    uses: ./.github/workflows/agent-review.yml
    with:
      pr-number: 9107
      local-scripts: true
      stub-issue-labels: ''
      stub-review-verdict: approve
      stub-pr-json: '{"number":9107,"state":"OPEN","isDraft":true,"isCrossRepository":false,"headRefOid":"0123456789abcdef0123456789abcdef01234567","headRefName":"stub-branch","author":{"login":"github-actions[bot]"},"body":"Closes #9100","closingIssuesReferences":[]}'
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: not-used-by-stub

  call-binding-mismatch:
    name: Review-only — gate sees a different head
    uses: ./.github/workflows/agent-review.yml
    with:
      pr-number: 9108
      local-scripts: true
      ai-review-human-merge: true
      stub-issue-labels: ai-review-human-merge
      stub-review-verdict: approve
      stub-pr-json: '{"number":9108,"state":"OPEN","isDraft":true,"isCrossRepository":false,"headRefOid":"0123456789abcdef0123456789abcdef01234567","headRefName":"stub-branch","author":{"login":"github-actions[bot]"},"body":"Closes #9100","closingIssuesReferences":[]}'
      stub-gate-pr-json: '{"number":9108,"state":"OPEN","isDraft":true,"isCrossRepository":false,"headRefOid":"fedcba9876543210fedcba9876543210fedcba98","headRefName":"stub-branch","author":{"login":"github-actions[bot]"},"body":"Closes #9100","closingIssuesReferences":[]}'
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: not-used-by-stub

  call-ai-merge-request-changes:
    name: Review-only — AI-merge request_changes
    uses: ./.github/workflows/agent-review.yml
    with:
      pr-number: 9109
      local-scripts: true
      ai-review-ai-merge: true
      stub-issue-labels: ai-review-ai-merge
      stub-review-verdict: request_changes
      stub-pr-json: '{"number":9109,"state":"OPEN","isDraft":true,"isCrossRepository":false,"headRefOid":"0123456789abcdef0123456789abcdef01234567","headRefName":"stub-branch","author":{"login":"github-actions[bot]"},"body":"Closes #9100","closingIssuesReferences":[]}'
      stub-pr-files: |
        src/foo.ts
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: not-used-by-stub
```

- [ ] **Step 3: Tighten `verify-ai-merge-approve`**

Replace its `env:` and step with:

```yaml
    env:
      LANE:    ${{ needs.call-ai-merge-approve.outputs.lane }}
      VERDICT: ${{ needs.call-ai-merge-approve.outputs.verdict }}
      READY:   ${{ needs.call-ai-merge-approve.outputs.ready-attempted }}
      MERGE:   ${{ needs.call-ai-merge-approve.outputs.merge-attempted }}
    steps:
      - name: Assert lane, verdict, promotion and merge
        run: |
          [[ "$LANE" == "ai-merge" ]] || { echo "::error::lane=$LANE (want ai-merge)"; exit 1; }
          [[ "$VERDICT" == "approve" ]] || { echo "::error::verdict=$VERDICT (want approve)"; exit 1; }
          [[ "$READY" == "true" ]] || { echo "::error::ready=$READY (want true)"; exit 1; }
          [[ "$MERGE" == "true" ]] || { echo "::error::merge=$MERGE (want true)"; exit 1; }
```

- [ ] **Step 4: Add three verify jobs**

At the end of the file:

```yaml
  verify-lane-none:
    name: Assert no lane — the review runs, no gate acts
    needs: call-lane-none
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions:
      contents: read
    env:
      LANE:    ${{ needs.call-lane-none.outputs.lane }}
      VERDICT: ${{ needs.call-lane-none.outputs.verdict }}
      READY:   ${{ needs.call-lane-none.outputs.ready-attempted }}
      MERGE:   ${{ needs.call-lane-none.outputs.merge-attempted }}
    steps:
      # Both gates are skipped, so their outputs are empty: assert != true.
      - name: Assert lane none, no promotion or merge
        run: |
          [[ "$LANE" == "none" ]] || { echo "::error::lane=$LANE (want none)"; exit 1; }
          [[ "$VERDICT" == "approve" ]] || { echo "::error::verdict=$VERDICT (want approve)"; exit 1; }
          [[ "$READY" != "true" ]] || { echo "::error::ready-attempted=true (no gate may run)"; exit 1; }
          [[ "$MERGE" != "true" ]] || { echo "::error::merge-attempted=true (no gate may run)"; exit 1; }

  verify-binding-mismatch:
    name: Assert a head mismatch blocks an approve
    needs: call-binding-mismatch
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions:
      contents: read
    env:
      VERDICT: ${{ needs.call-binding-mismatch.outputs.verdict }}
      READY:   ${{ needs.call-binding-mismatch.outputs.ready-attempted }}
      MERGE:   ${{ needs.call-binding-mismatch.outputs.merge-attempted }}
      LABEL:   ${{ needs.call-binding-mismatch.outputs.outcome-label }}
    steps:
      - name: Assert blocked, not promoted
        run: |
          [[ "$VERDICT" == "approve" ]] || { echo "::error::verdict=$VERDICT (want approve)"; exit 1; }
          [[ "$READY" == "false" ]] || { echo "::error::ready=$READY (want false)"; exit 1; }
          [[ "$MERGE" == "false" ]] || { echo "::error::merge=$MERGE (want false)"; exit 1; }
          [[ "$LABEL" == "ai:review-blocked" ]] || { echo "::error::outcome-label=$LABEL (want ai:review-blocked)"; exit 1; }

  verify-ai-merge-request-changes:
    name: Assert AI-merge request_changes is blocked, not merged
    needs: call-ai-merge-request-changes
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions:
      contents: read
    env:
      VERDICT: ${{ needs.call-ai-merge-request-changes.outputs.verdict }}
      READY:   ${{ needs.call-ai-merge-request-changes.outputs.ready-attempted }}
      MERGE:   ${{ needs.call-ai-merge-request-changes.outputs.merge-attempted }}
      LABEL:   ${{ needs.call-ai-merge-request-changes.outputs.outcome-label }}
    steps:
      - name: Assert blocked
        run: |
          [[ "$VERDICT" == "request_changes" ]] || { echo "::error::verdict=$VERDICT (want request_changes)"; exit 1; }
          [[ "$READY" == "false" ]] || { echo "::error::ready=$READY (want false)"; exit 1; }
          [[ "$MERGE" == "false" ]] || { echo "::error::merge=$MERGE (want false)"; exit 1; }
          [[ "$LABEL" == "ai:review-blocked" ]] || { echo "::error::outcome-label=$LABEL (want ai:review-blocked)"; exit 1; }
```

- [ ] **Step 5: Lint and run the suite**

Run: `actionlint .github/workflows/agent-review.test.yml && bash tests/run-all.sh`
Expected: clean. If a duplicate-stub-number check (#531) has landed, it passes: 9107–9109 are new.

- [ ] **Step 6: Commit**

```bash
git add .github/workflows/agent-review.test.yml
git commit -m "test(review): cover lane none, binding mismatch and AI-merge block (#847)"
```

### Task 7: Full verification

**Files:** none (verification only)

- [ ] **Step 1: Lint everything**

```bash
actionlint
mapfile -t files < <(find scripts tests -type f -name '*.sh' | sort)
shellcheck -x -e SC1091 "${files[@]}"
```

Expected: no output.

- [ ] **Step 2: Run the Layer-1 suite**

Run: `bash tests/run-all.sh`
Expected: exit 0.

- [ ] **Step 3: Layer-2 on the PR**

The PR touches `agent-review.yml`, `agent-review.test.yml` and `scripts/**`, so `agent-review-test` runs on it. Every `verify-*` job must be green, the six existing ones included. The six prove the `stub-gate-pr-json` fallback and the new mirror step work.
