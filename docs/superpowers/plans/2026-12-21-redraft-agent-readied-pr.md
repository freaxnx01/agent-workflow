# Re-draft an agent-readied pipeline PR (#985) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When the implementing agent marks its own pipeline PR ready for review, `verify-or-recover-pr.sh` turns it back into a draft so the gate finds it and the run reaches review instead of `ai:failed`.

**Architecture:** `find-pipeline-pr.sh` gets an opt-in `ACCEPT_READY` input (still a pure query, now also reporting `is-draft`). `forge.sh` gets a `forge_pr_mark_draft` verb. `verify-or-recover-pr.sh` runs a second, ready-accepting lookup when the draft lookup finds nothing, and re-drafts what it finds. No workflow file changes; no token permission changes.

**Tech Stack:** Bash 5, `jq`, `gh` CLI; Layer-1 tests with the `tests/mocks/gh` mock.

**Spec:** `docs/superpowers/specs/2026-12-21-redraft-agent-readied-pr-design.md`

## Global Constraints

- Do not edit any file under `.github/workflows/`; do not change any job's `permissions:` or App-token `permission-*` inputs.
- `find-pipeline-pr.sh` without `ACCEPT_READY=true` must behave exactly as today (drafts only).
- The allowlist and closes-issue verification in `find-pipeline-pr.sh` stay single-sourced in `select_from_json` — `ACCEPT_READY` only drops the `isDraft == true` term.
- Every script keeps `set -euo pipefail` + `IFS=$'\n\t'`; `shellcheck -x -e SC1091` must stay clean.
- PR mode (`PR_NUMBER` set) is untouched: it still refuses a non-draft PR.

## Review Focus

- A draft PR **and** a ready PR both exist for the issue → the draft wins, nothing is re-drafted (Task 3 test "draft present → no pr ready call").
- The ready PR is authored by a non-allowlisted login (e.g. a human) → never re-drafted (Task 1 and Task 3 tests).
- `gh pr ready --undo` fails → no recovery `gh pr create` and no salvage, `pr-present=false`, `redrafted=false` (Task 3 test).
- `IS_ERROR=true` → no lookup and no `pr ready` call at all (Task 3 test).
- Existing `verify-or-recover-pr` tests keep passing with the added `redrafted=` output line (Task 3 step "run full section").

---

### Task 1: `ACCEPT_READY` input and `is-draft` output in `find-pipeline-pr.sh`

**Files:** `scripts/find-pipeline-pr.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Produces: env input `ACCEPT_READY` (`true` | anything else = false, default `false`); new output field `is-draft=<true|false|empty>` on the stdout line (append after `reason=`) and in `$GITHUB_OUTPUT` (`is-draft=`). Empty when nothing found.
- `select_from_json` gains a 5th argument `<accept_ready>` (`true`/`false`) passed to jq as `--arg ready`; the filter becomes `select(($ready == "true" or .isDraft == true) and <allowlist> and closes_issue(...))`. PR mode passes `false`.

- [ ] **Step 1: Write the failing tests** — add to `tests/run-script-tests.sh` next to the existing `find-pipeline-pr` tests (find them with `grep -n 'find-pipeline-pr' tests/run-script-tests.sh`):

```bash
FPP="$ROOT/scripts/find-pipeline-pr.sh"
READY_JSON='[{"number":30,"isDraft":false,"headRefOid":"r","headRefName":"ai/issue-42","author":{"login":"app/freaxnx01-pipeline"},"body":"Closes #42"}]'
out="$(ISSUE_NUMBER=42 REPO=o/r AUTHOR_ALLOWLIST='freaxnx01-pipeline[bot]' PIPELINE_PRS_JSON="$READY_JSON" bash "$FPP")"
assert_contains "$out" 'found=false' "find-pipeline-pr: ready PR not accepted by default (#985)"
out="$(ISSUE_NUMBER=42 REPO=o/r AUTHOR_ALLOWLIST='freaxnx01-pipeline[bot]' ACCEPT_READY=true PIPELINE_PRS_JSON="$READY_JSON" bash "$FPP")"
assert_contains "$out" 'found=true' "find-pipeline-pr: ACCEPT_READY accepts a ready PR (#985)"
assert_contains "$out" 'pr-number=30' "find-pipeline-pr: ACCEPT_READY reports its number (#985)"
assert_contains "$out" 'is-draft=false' "find-pipeline-pr: ACCEPT_READY reports is-draft=false (#985)"
out="$(ISSUE_NUMBER=42 REPO=o/r AUTHOR_ALLOWLIST='freaxnx01-pipeline[bot]' ACCEPT_READY=true \
  PIPELINE_PRS_JSON='[{"number":31,"isDraft":false,"headRefOid":"h","author":{"login":"someone"},"body":"Closes #42"}]' bash "$FPP")"
assert_contains "$out" 'found=false' "find-pipeline-pr: ACCEPT_READY still enforces the allowlist (#985)"
out="$(ISSUE_NUMBER=42 REPO=o/r PIPELINE_PRS_JSON='[{"number":17,"isDraft":true,"headRefOid":"x","author":{"login":"github-actions[bot]"},"body":"Closes #42"}]' bash "$FPP")"
assert_contains "$out" 'is-draft=true' "find-pipeline-pr: a draft reports is-draft=true (#985)"
```

- [ ] **Step 2: Run and confirm they fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep '#985'`
Expected: the `ACCEPT_READY` and `is-draft` assertions FAIL; "not accepted by default" passes.

- [ ] **Step 3: Implement** — read `ACCEPT_READY` next to `AUTHOR_ALLOWLIST`, thread it into `select_from_json` as described in Interfaces (issue mode passes `$ACCEPT_READY`, `select_by_pr` passes `false`), compute `is_draft` with `jq -r 'if has("isDraft") then (.isDraft|tostring) else "" end'` on `$SELECTED`, add `is-draft=` to both outputs. Document `ACCEPT_READY` and `is-draft` in the header comment.

- [ ] **Step 4: Run and confirm they pass**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5`
Expected: no FAIL lines; summary reports all passed.

- [ ] **Step 5: Commit** — `git commit -m "feat(pipeline): let find-pipeline-pr accept a ready PR on request (#985)"`

### Task 2: `forge_pr_mark_draft` verb

**Files:** `scripts/lib/forge.sh`, `tests/run-forge-adapter-tests.sh`

**Interfaces:**
- Produces: `forge_pr_mark_draft <pr>` — github: `gh pr ready "$pr" --repo "$REPO" --undo`, returns gh's status; any other forge: `_forge_no_pr_adapter` (exit 2). Uses `_forge_kind` like the other PR verbs; requires `REPO`.

- [ ] **Step 1: Write the failing tests** — after the `github pr comments argv` assertion in `tests/run-forge-adapter-tests.sh`:

```bash
pr_reset; pr_run "$PR_NOGIT" github forge_pr_mark_draft 42 >/dev/null
assert_eq "github pr mark draft argv (#985)" "pr ready 42 --repo o/r --undo" "$(cat "$PR_LOG_DIR/gh.log")"
pr_reset; pr_run "$PR_NOGIT" forgejo forge_pr_mark_draft 42 >/dev/null
assert_eq "pr mark draft refuses an unknown forge (#985)" "2" "$(pr_rc)"
```

- [ ] **Step 2: Run and confirm they fail**

Run: `bash tests/run-forge-adapter-tests.sh 2>&1 | grep '#985'`
Expected: FAIL (command not found / wrong argv).

- [ ] **Step 3: Implement `forge_pr_mark_draft` in `scripts/lib/forge.sh`** in the `--- PR verbs ---` section, after `forge_pr_head_sha`, with a comment pointing at #985 (the agent un-drafting its own PR).

- [ ] **Step 4: Run and confirm they pass**

Run: `bash tests/run-forge-adapter-tests.sh 2>&1 | tail -3`
Expected: no FAIL lines.

- [ ] **Step 5: Commit** — `git commit -m "feat(forge): add forge_pr_mark_draft verb (#985)"`

### Task 3: Re-draft in `verify-or-recover-pr.sh`

**Files:** `scripts/verify-or-recover-pr.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: `ACCEPT_READY` / `is-draft` from Task 1; `forge_pr_mark_draft <pr>` from Task 2.
- Produces: new output `redrafted=<bool>` on the stdout line (after `salvaged=`) and in `$GITHUB_OUTPUT`, via a global `REDRAFTED_OUT` (default `false`) — `emit`'s positional signature does not change.

- [ ] **Step 1: Write the failing tests** — in the `verify-or-recover-pr — make run status PR-aware` section, using the existing `verify_run` helper:

```bash
# #985: the agent marked its own PR ready → it goes back to draft, run continues.
READY_PR='{"number":30,"isDraft":false,"headRefOid":"r","headRefName":"ai/issue-42","author":{"login":"app/freaxnx01-pipeline"},"body":"Closes #42"}'
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false AUTHOR_ALLOWLIST='freaxnx01-pipeline[bot]' \
        PIPELINE_PRS_JSON="[$READY_PR]")"
assert_contains "$out" 'pr ready 30 --repo o/r --undo' "ready pipeline PR → re-drafted (#985)"
assert_contains "$out" 'redrafted=true'   "ready pipeline PR → redrafted=true (#985)"
assert_contains "$out" 'pr-present=true'  "ready pipeline PR → pr-present=true (#985)"
assert_contains "$out" 'pr-number=30'     "ready pipeline PR → pr-number=30 (#985)"
assert_not_contains "$out" 'pr create'    "ready pipeline PR → no recovery PR (#985)"

# A draft alongside it wins; nothing is re-drafted.
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false AUTHOR_ALLOWLIST='freaxnx01-pipeline[bot]' \
        PIPELINE_PRS_JSON="[$READY_PR,{\"number\":29,\"isDraft\":true,\"headRefOid\":\"d\",\"author\":{\"login\":\"app/freaxnx01-pipeline\"},\"body\":\"Closes #42\"}]")"
assert_not_contains "$out" 'pr ready'     "draft present → no pr ready call (#985)"
assert_contains "$out" 'redrafted=false'  "draft present → redrafted=false (#985)"

# A ready PR from outside the allowlist is never touched.
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main \
        PIPELINE_PRS_JSON='[{"number":31,"isDraft":false,"headRefOid":"h","author":{"login":"someone"},"body":"Closes #42"}]' \
        BRANCH=main WORKTREE_DIRTY=false)"
assert_not_contains "$out" 'pr ready'     "non-allowlisted ready PR → not re-drafted (#985)"

# The undo fails → no recovery, no salvage, nothing claimed.
fm985="$(mktemp)"; printf 'pr ready\n' > "$fm985"
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false AUTHOR_ALLOWLIST='freaxnx01-pipeline[bot]' \
        GH_RETRY_SLEEP_CMD=: GH_RETRY_NO_JITTER=1 GH_MOCK_FAIL_MAP="$fm985" \
        PIPELINE_PRS_JSON="[$READY_PR]" WORKTREE_DIRTY=true SALVAGE_APPLY=0)"
assert_contains "$out" 'pr-present=false' "undo fails → pr-present=false (#985)"
assert_contains "$out" 'redrafted=false'  "undo fails → redrafted=false (#985)"
assert_not_contains "$out" 'pr create'    "undo fails → no recovery or salvage PR (#985)"

# Agent error → no lookup and no pr ready call.
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=true PIPELINE_PRS_JSON="[$READY_PR]")"
assert_not_contains "$out" 'pr ready'     "IS_ERROR=true → no pr ready call (#985)"
rm -f "$fm985"
```

- [ ] **Step 2: Run and confirm they fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep '#985'`
Expected: the re-draft assertions FAIL (no `pr ready` call, no `redrafted=` field).

- [ ] **Step 3: Implement** — in `scripts/verify-or-recover-pr.sh`:
  - add `REDRAFTED_OUT=false` next to `PR_NUMBER_OUT`, print `redrafted=%s` in both outputs of `emit`; update the header's `Output:` line;
  - after step 2 (the draft lookup) and before step 3, add step 2b: run `find-pipeline-pr.sh` again with `ACCEPT_READY=true FIND_PR_RETRY_MAX=1` (same env as step 2, same `|| printf 'found=false'` fallback); if it reports `found=true` and `is-draft=false`, set `PR_NUMBER_OUT` from its `pr-number=` and call `with_backoff forge_pr_mark_draft "$PR_NUMBER_OUT"`.
    - success → `printf '::warning title=PR re-drafted::The agent marked PR #%s ready for review; the pipeline turned it back into a draft so review runs (#985)\n'`, set `REDRAFTED_OUT=true`, `emit true true false`, `exit 0`;
    - failure → a `::warning::` saying the PR could not be re-drafted and needs a human, set `PR_NUMBER_OUT=''`, `emit false false false`, `exit 0` (no recovery, no salvage).

- [ ] **Step 4: Run the full section and confirm it passes**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5`
Expected: no FAIL lines — the existing `verify-or-recover-pr` assertions included.

- [ ] **Step 5: Commit** — `git commit -m "fix(pipeline): re-draft a pipeline PR the agent marked ready (#985)"`

### Task 4: Lint and full suite

**Files:** none (verification only)

- [ ] **Step 1: Lint**

Run: `shellcheck -x -e SC1091 scripts/find-pipeline-pr.sh scripts/verify-or-recover-pr.sh scripts/lib/forge.sh tests/run-script-tests.sh tests/run-forge-adapter-tests.sh`
Expected: no output, exit 0.

- [ ] **Step 2: Full suite**

Run: `bash tests/run-all.sh`
Expected: all suites pass.
