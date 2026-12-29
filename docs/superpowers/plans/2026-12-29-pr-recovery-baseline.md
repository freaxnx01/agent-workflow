# PR Recovery Baseline Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** After a run on a fresh branch, no PR lookup returns a pull request that existed before the run.

**Architecture:** `prepare-agent-branch.sh` records the repo's newest issue/PR number before the agent starts. `find-pipeline-pr.sh` can be told to select only higher numbers. The workflow passes the number to both verify steps and to all five later lookups.

**Tech Stack:** Bash, jq, `gh`, GitHub Actions YAML.

**Spec:** `docs/superpowers/specs/2026-12-29-pr-recovery-baseline-design.md`

## Global Constraints

- Step and job output name: `pr-baseline`. Environment variable name: `PR_NUMBER_ABOVE`.
- `PR_NUMBER_ABOVE` empty or unset: `find-pipeline-pr.sh` behaves exactly as today. PR mode (`PR_NUMBER` set) ignores it.
- `pr-baseline` is empty when a PR is continued.
- A failed read of the newest number never stops the run.
- Existing assertions stay unchanged and pass. Tests use no network.
- `shellcheck -x` and `actionlint` are clean on every file touched.
- Update each script's header comment for the new variable or output.

## Review Focus

- Two stale drafts, the newer one refused: neither is returned. Pinned in Task 1.
- An old PR from a fork with a higher number than the refused one: not returned. Pinned in Task 1.
- The agent opened its own PR: that one is returned, not a second one opened. Pinned in Task 3.
- `gh pr create` fails during recovery: the run reports no PR, not the old one. Pinned in Task 3.
- Under Actions the environment is scrubbed: the variable must survive. Pinned in Task 3.

---

### Task 1: `find-pipeline-pr.sh` can ignore older PRs

**Files:** `scripts/find-pipeline-pr.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: env `PR_NUMBER_ABOVE=<n>`; issue mode selects only PRs with `.number > n`.

- [ ] **Step 1: Write the failing tests** in `tests/run-script-tests.sh`, directly after the `SKIP_FORK_PRS` cases

```bash
# PR_NUMBER_ABOVE (#1102): a run on a fresh branch must not get a PR that
# existed before it. 51 is a fork's.
fp_stale='[{"number":40,"isDraft":true,"isCrossRepository":false,"headRefOid":"a","author":{"login":"github-actions[bot]"},"body":"Closes #42"},{"number":50,"isDraft":true,"isCrossRepository":false,"headRefOid":"b","author":{"login":"github-actions[bot]"},"body":"Closes #42"},{"number":51,"isDraft":true,"isCrossRepository":true,"headRefOid":"c","author":{"login":"github-actions[bot]"},"body":"Closes #42"}]'
fp_new="$(jq -c '. + [.[0] | .number = 61 | .headRefOid = "new"]' <<<"$fp_stale")"
out="$(find_pr_run env ISSUE_NUMBER=42 REPO=o/r PR_NUMBER_ABOVE=60 PIPELINE_PRS_JSON="$fp_stale" 2>/dev/null)"
assert_contains "$out" 'found=false' "PR_NUMBER_ABOVE passes over every older PR (#1102)"
out="$(find_pr_run env ISSUE_NUMBER=42 REPO=o/r PR_NUMBER_ABOVE=51 PIPELINE_PRS_JSON="$fp_stale" 2>/dev/null)"
assert_contains "$out" 'found=false' "PR_NUMBER_ABOVE excludes the number itself (#1102)"
out="$(find_pr_run env ISSUE_NUMBER=42 REPO=o/r PR_NUMBER_ABOVE=60 PIPELINE_PRS_JSON="$fp_new")"
assert_contains "$out" 'pr-number=61' "PR_NUMBER_ABOVE keeps a newer PR (#1102)"
out="$(find_pr_run env ISSUE_NUMBER=42 REPO=o/r PR_NUMBER_ABOVE= PIPELINE_PRS_JSON="$fp_stale")"
assert_contains "$out" 'pr-number=51' "an empty PR_NUMBER_ABOVE changes nothing (#1102)"
err="$(ISSUE_NUMBER=42 REPO=o/r PR_NUMBER_ABOVE=60 PIPELINE_PRS_JSON="$fp_stale" bash "$FIND_PR" 2>&1 >/dev/null)"
assert_contains "$err" '::warning' "a passed-over older PR is reported (#1102)"
assert_contains "$err" '51' "the warning names the older PR (#1102)"
err="$(ISSUE_NUMBER=42 REPO=o/r PR_NUMBER_ABOVE=60 PIPELINE_PRS_JSON='[]' bash "$FIND_PR" 2>&1 >/dev/null)"
assert_equals "$err" "" "no older PR, no warning (#1102)"
ec="$(run_capture_ec env ISSUE_NUMBER=42 REPO=o/r PR_NUMBER_ABOVE=x PIPELINE_PRS_JSON='[]' bash "$FIND_PR")"
assert_equals "$ec" "2" "PR_NUMBER_ABOVE that is not a number exits 2 (#1102)"
```

Add this after the first successful PR-mode case, reusing that case's environment and expected number:
the same call with `PR_NUMBER_ABOVE=999999` still finds the PR (`PR mode ignores PR_NUMBER_ABOVE (#1102)`).

- [ ] **Step 2: Run the tests to see them fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep '✗'`
Expected: the new `(#1102)` cases that filter, warn or exit 2 fail; nothing else does.

- [ ] **Step 3: Implement**

- Validate `PR_NUMBER_ABOVE` beside the `PR_NUMBER` check: non-empty and not `^[0-9]+$` prints an error and exits 2.
- `select_from_json` gets a fifth, optional parameter `<above>` (default `0`), passed with `--argjson`, and adds `select(.number > $above)`. Normalise the value to base 10 (`$((10#$n))`) first, because jq rejects leading zeros. The two issue-mode calls pass it; the call in `select_by_pr` does not.
- After issue-mode selection, if nothing was selected and `PR_NUMBER_ABOVE` is set, run the selection again over the same JSON without the limit. If that yields a PR, print to stderr:
  `::warning title=Older pull request ignored::PR <n> closes issue <issue> but was opened before this run, so it does not hold this run's work.`

- [ ] **Step 4: Run the tests**

Run: `bash tests/run-script-tests.sh && shellcheck -x -e SC1091 scripts/find-pipeline-pr.sh`
Expected: 0 failed, no shellcheck output.

- [ ] **Step 5: Commit**

```bash
git add scripts/find-pipeline-pr.sh tests/run-script-tests.sh
git commit -m "fix(pipeline): let the PR lookup ignore older pull requests"
```

### Task 2: `prepare-agent-branch.sh` records the baseline

**Files:** `scripts/prepare-agent-branch.sh`, `tests/run-prepare-agent-branch-tests.sh`

**Interfaces:**
- Consumes: nothing from Task 1 at run time.
- Produces: output `pr-baseline=<n|empty>` on stdout and in `$GITHUB_OUTPUT`.

- [ ] **Step 1: Write the failing tests** in a new section before `section "required env"`

```bash
section "the PR baseline (#1102)"
# newest <n> — what GitHub's newest-issue-or-PR query answers.
newest() {
  printf '[{"number":%s}]\n' "$1" > "$T/newest.json"
  printf 'repos/o/r/issues?\t%s\n' "$T/newest.json" > "$T/map"
}
fresh_case baseline
newest 1500
run_prepare
assert_eq "baseline: the newest number on a fresh branch" "1500" "$(output pr-baseline)"
printf 'repos/o/r/issues?\tHTTP 502\n' > "$T/fail"
run_prepare
assert_eq "baseline unknown: exit 0" "0" "$(cat "$T/ec")"
assert_eq "baseline unknown: the output is present and empty" "pr-baseline=" "$(grep '^pr-baseline=' "$T/out" || true)"
assert_contains "baseline unknown: warns" "$(cat "$T/log")" "an older pull request may be reported"
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/deleted)"
assert_eq "baseline unknown: the refused PR's number" "1297" "$(output pr-baseline)"
rm -f "$T/fail"
newest 1200
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/deleted)"
assert_eq "baseline: never below the refused PR" "1297" "$(output pr-baseline)"
newest 1500
run_prepare PIPELINE_PRS_JSON="$(prs_json main)"
assert_eq "baseline: head is the default branch" "1500" "$(output pr-baseline)"
printf 'pr list\tHTTP 502\n' > "$T/fail"
run_prepare PIPELINE_PRS_JSON=
assert_eq "baseline: known although the PR lookup failed" "1500" "$(output pr-baseline)"
rm -f "$T/fail"
pr_branch fix/1284-x
run_prepare PIPELINE_PRS_JSON="$(prs_json fix/1284-x)"
assert_eq "baseline: empty for a continued PR" "1297 pr-baseline=" \
  "$(output pr-number) $(grep '^pr-baseline=' "$T/out" || true)"
```

- [ ] **Step 2: Run the tests to see them fail**

Run: `bash tests/run-prepare-agent-branch-tests.sh | grep '✗'`
Expected: only `baseline` cases fail.

- [ ] **Step 3: Implement**

- `newest_number()`: prints the newest issue/PR number, or returns 1. Query exactly `gh api "repos/${REPO:-${GITHUB_REPOSITORY:-}}/issues?state=all&sort=created&direction=desc&per_page=1"`, parse with `jq -r '.[0].number // ""'`, accept only `^[0-9]+$`. Same error handling as `merge_base()`.
- `pr_baseline <refused number|''>`: prints the higher of the two known numbers, or nothing. When neither is known it calls `warn "the newest issue or PR number is unknown; an older pull request may be reported as this run's."` with stdout sent to stderr (`>&2`), because the function's stdout is the value.
- In the main part, keep the PR number the lookup returned in `refused_number` before `pr_number` is cleared. After the branch is settled: a continued PR gives an empty baseline and makes no API call; otherwise call `pr_baseline "$refused_number"`.
- `emit pr-baseline "$baseline"` next to the other outputs.
- In `find_open_pr`, change `env -u PR_NUMBER` to `env -u PR_NUMBER -u PR_NUMBER_ABOVE`.

- [ ] **Step 4: Run the tests**

Run: `bash tests/run-prepare-agent-branch-tests.sh && shellcheck -x -e SC1091 scripts/prepare-agent-branch.sh`
Expected: 0 failed, including the unchanged "the API is not asked" case.

- [ ] **Step 5: Commit**

```bash
git add scripts/prepare-agent-branch.sh tests/run-prepare-agent-branch-tests.sh
git commit -m "fix(pipeline): record the newest PR number before the agent runs"
```

### Task 3: `verify-or-recover-pr.sh` recovers instead of reporting the old PR

**Files:** `scripts/verify-or-recover-pr.sh`, `tests/run-script-tests.sh`, `tests/run-post-agent-hardening-tests.sh`

**Interfaces:**
- Consumes: `PR_NUMBER_ABOVE` of `find-pipeline-pr.sh` (Task 1).
- Produces: `verify-or-recover-pr.sh` reads the same variable from its environment.

- [ ] **Step 1: Write the failing tests** in `tests/run-script-tests.sh`, before the "Missing required env" case of the verify section

```bash
# #1102: the run refused old PR 17 and worked on a fresh branch.
vr_old='[{"number":17,"isDraft":true,"headRefOid":"x","author":{"login":"github-actions[bot]"},"body":"Closes #42"}]'
vr_fresh() { verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main PR_NUMBER_ABOVE=20 \
  BRANCH=ai/issue-42-7 BRANCH_REMOTE_EXISTS=true BRANCH_AHEAD=true WORKTREE_DIRTY=false \
  GH_RETRY_SLEEP_CMD=: GH_RETRY_NO_JITTER=1 PIPELINE_PRS_JSON="$vr_old" "$@"; }
out="$(vr_fresh)"
assert_contains "$out" 'recovered=true'        "old PR + pushed branch → a PR is opened (#1102)"
assert_contains "$out" '--head ai/issue-42-7'  "the new PR is for this run's branch (#1102)"
assert_not_contains "$out" 'pr-number=17'      "the old PR is not reported (#1102)"
ctr_1102="$(mktemp)"
out="$(vr_fresh GH_MOCK_PR_CREATE_FAIL_TIMES=9 GH_MOCK_PR_CREATE_CTR="$ctr_1102" \
        GH_MOCK_PR_CREATE_STDERR='not permitted to create or approve pull requests')"
rm -f "$ctr_1102"
assert_contains "$out" 'pr-present=false'      "old PR + failed create → no PR reported (#1102)"
out="$(vr_fresh BRANCH_AHEAD=false)"
assert_contains "$out" 'pr-present=false'      "old PR + no new work → no PR reported (#1102)"
out="$(vr_fresh PIPELINE_PRS_JSON="$(jq -c '. + [.[0] | .number = 21]' <<<"$vr_old")")"
assert_contains "$out" 'pr-number=21'          "the agent's own new PR is reported (#1102)"
assert_not_contains "$out" 'pr create'         "  → and no second one is opened (#1102)"
```

- [ ] **Step 2: Write the failing scrub test** in `tests/run-post-agent-hardening-tests.sh`, in the verify part after the "gh never runs in the agent's checkout" section

The scrubbed environment drops the mock's variables, so this `gh` stub has its paths built in.

```bash
section "the PR baseline survives the scrubbed environment (#1102)"
fresh_case baseline
mkdir -p "$T/basebin"
# shellcheck disable=SC2016  # expands in the stub, not here
printf '#!/bin/sh\n[ "$1 $2" = "pr list" ] && cat "%s"\nexit 0\n' "$T/old-prs.json" > "$T/basebin/gh"
printf '#!/bin/sh\nexit 0\n' > "$T/basebin/sleep"
chmod +x "$T/basebin/gh" "$T/basebin/sleep"
printf '%s\n' '[{"number":17,"isDraft":true,"headRefOid":"x","author":{"login":"github-actions[bot]"},"body":"Closes #42"}]' > "$T/old-prs.json"
out="$(run_verify PIPELINE_HARDENED=true PIPELINE_TRUSTED_PATH="$T/basebin:$PATH")"
assert_eq "control: without a baseline the old PR is found" "17" "$(field "$out" pr-number)"
out="$(run_verify PIPELINE_HARDENED=true PIPELINE_TRUSTED_PATH="$T/basebin:$PATH" PR_NUMBER_ABOVE=20)"
assert_eq "with a baseline it is not" "false" "$(field "$out" found)"
```

- [ ] **Step 3: Run both to see them fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep '✗'; bash tests/run-post-agent-hardening-tests.sh | grep '✗'`
Expected: the new cases fail, except the control and the agent's-own-PR case.

- [ ] **Step 4: Implement**

- Add `PR_NUMBER_ABOVE` to the variable names given to `post_agent_scrub_env`.
- Pass `PR_NUMBER_ABOVE="${PR_NUMBER_ABOVE:-}"` in the `env` of the step 2 lookup.
- Header comment: name it as optional env, and say that empty means any PR counts.

- [ ] **Step 5: Run the tests**

Run: `bash tests/run-script-tests.sh && bash tests/run-post-agent-hardening-tests.sh && shellcheck -x -e SC1091 scripts/verify-or-recover-pr.sh`
Expected: 0 failed in both.

- [ ] **Step 6: Commit**

```bash
git add scripts/verify-or-recover-pr.sh tests/run-script-tests.sh tests/run-post-agent-hardening-tests.sh
git commit -m "fix(pipeline): recover a PR for the new branch, not the refused one"
```

### Task 4: Wire the baseline through the workflow and document it

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-script-tests.sh`, `docs/CONSUMER-SETUP.md`, `CHANGELOG.md`

**Interfaces:**
- Consumes: output `pr-baseline` (Task 2), env `PR_NUMBER_ABOVE` (Tasks 1 and 3).
- Produces: `needs.implement.outputs.pr-baseline`.

- [ ] **Step 1: Write the failing test** in `tests/run-script-tests.sh`, after the `verify_pr` allowlist assertion (#478)

```bash
# #1102: every lookup by issue number gets the baseline, or the gate and the
# review jobs would still pick up the PR that this run refused.
wf1102="$ROOT/.github/workflows/agent-implement.yml"
# shellcheck disable=SC2016  # literal GitHub Actions expressions, not shell
{
  assert_equals "$(grep -c 'PR_NUMBER_ABOVE: ${{ steps.agent_branch.outputs.pr-baseline }}' "$wf1102" || true)" "2" \
    "both verify steps pass the PR baseline (#1102)"
  assert_equals "$(grep -c 'PR_NUMBER_ABOVE: ${{ needs.implement.outputs.pr-baseline }}' "$wf1102" || true)" \
    "$(grep -c 'run: bash .claude-pipeline/scripts/find-pipeline-pr.sh' "$wf1102" || true)" \
    "every later PR lookup passes the PR baseline (#1102)"
  assert_equals "$(grep -cE '^      pr-baseline: +\$\{\{ steps\.agent_branch\.outputs\.pr-baseline \}\}$' "$wf1102" || true)" "1" \
    "implement exposes the PR baseline (#1102)"
}
```

- [ ] **Step 2: Run it to see it fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep '✗'`
Expected: the three new assertions fail.

- [ ] **Step 3: Edit the workflow**

- `implement.outputs`, in the trusted group after `agent-started-at`: `pr-baseline: ${{ steps.agent_branch.outputs.pr-baseline }}`, with a comment that it is set before the agent runs and empty when a PR is continued (#1102).
- `env` of `verify_pr` and `verify_pr_fallback`: `PR_NUMBER_ABOVE: ${{ steps.agent_branch.outputs.pr-baseline }}`.
- `env` of the five `Find pipeline-opened PR` steps (`implement_gate`, `ai_review_ai_merge`, `ai_review_ai_merge_gate`, `ai_review_human_merge`, `ai_review_human_merge_gate`): `PR_NUMBER_ABOVE: ${{ needs.implement.outputs.pr-baseline }}`. All five already list `implement` in `needs`.
- Change no permission, condition or token.

- [ ] **Step 4: Document**

- `docs/CONSUMER-SETUP.md`, "Recommended: protect the default branch", after the list of reasons an open PR is not continued: such a run opens a new PR; the old one is neither reviewed nor merged by that run and stays open for a human to close; if no new PR can be opened, the run fails.
- `CHANGELOG.md`, `[Unreleased]` → `### Fixed`: "**pipeline:** a run that did not continue the issue's open PR no longer reports, reviews or merges that old PR. Its own branch gets a PR, or the run fails (#1102)."

- [ ] **Step 5: Run the full gate**

Run: `just test && just lint-shell`
Expected: every runner passes; shellcheck and actionlint are clean.

- [ ] **Step 6: Commit**

```bash
git add .github/workflows/agent-implement.yml tests/run-script-tests.sh docs/CONSUMER-SETUP.md CHANGELOG.md
git commit -m "fix(pipeline): pass the PR baseline to every PR lookup"
```
