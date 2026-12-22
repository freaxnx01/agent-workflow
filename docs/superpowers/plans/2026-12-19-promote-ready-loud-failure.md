# Human-merge promote step: App token + loud failure Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** In the `ai-review-human-merge` lane, the gate either really promotes the draft PR to ready, or fails the step and never posts "promoted to ready".

**Architecture:** A new `scripts/promote-pr-ready.sh` reads `isDraft`, runs `gh pr ready` only on a draft, reads `isDraft` back, and posts the success comment only when the read-back is `false`. Both human-merge gate jobs (`agent-implement.yml` `ai_review_human_merge_gate`, `agent-review.yml` `gate_human_merge`) mint the pipeline App token the same way their AI-merge siblings do, and call the script with it. Root cause, measured: run `47853468552` logged `GraphQL: Resource not accessible by integration (markPullRequestReadyForReview)` for `github.token` on the App-authored PR #780, and `|| true` hid it.

**Tech Stack:** Bash 5, GitHub Actions YAML, Layer-1 tests with `tests/mocks/gh`, Layer-2 `act` workflows.

**Spec:** `docs/superpowers/specs/2026-12-19-promote-ready-loud-failure-design.md`

## Global Constraints

- New script starts `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`.
- Inline bash in YAML stays ≤5 lines per step body you add or change.
- `actionlint` and `shellcheck -x -e SC1091` clean on every touched file.
- The success comment text stays exactly `Reviewed ✓ — promoted to ready. Merge is yours.` and is posted with `github.token` (author `github-actions[bot]`); `commands/gh/review.md:17-19` keys on it.
- The App-token step is copied from the AI-merge gate verbatim: same pinned SHA `actions/create-github-app-token@fee1f7d63c2ff003460e3d139729b119787bc349  # v2.2.2`, same `if: ${{ env.PIPELINE_APP_ID != '' }}`. Do not widen any job's `permissions:`.
- Do not touch the AI-merge gates or `scripts/post-auto-review-block.sh`.
- No CHANGELOG edit: git-cliff generates it.

## Review Focus

- No code path posts the success comment after a failed `gh pr ready` or a read-back other than `false`. Task 1 pins every branch.
- An already-ready PR still succeeds without calling `gh pr ready` (the case the old `|| true` existed for).
- The existing act approve scenarios still see `ready-attempted=true`, because Task 2/3 serve `isDraft` `true` then `false` through the mock.

---

### Task 1: `scripts/promote-pr-ready.sh` with Layer-1 tests

**Files:** `scripts/promote-pr-ready.sh`, `tests/run-promote-pr-ready-tests.sh`, `tests/run-agent-isolation-tests.sh`

- Create: `scripts/promote-pr-ready.sh`
- Create: `tests/run-promote-pr-ready-tests.sh`
- Modify: `tests/run-agent-isolation-tests.sh`

- [ ] **Step 1: Write the failing test**

Create `tests/run-promote-pr-ready-tests.sh` (executable). `tests/run-all.sh` discovers `run-*-tests.sh` by itself; no registration.

```bash
#!/usr/bin/env bash
#
# run-promote-pr-ready-tests.sh — Layer-1 tests for scripts/promote-pr-ready.sh
# (#788). Drives the script against tests/mocks/gh: GH_MOCK_STDOUT_MAP serves the
# isDraft reads (a "first|then" fixture pair serves the before/after reads),
# GH_MOCK_FAIL_MAP fails chosen calls.
#
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../scripts/promote-pr-ready.sh"
MOCKS="$HERE/mocks"

unset GITHUB_REPOSITORY GITHUB_OUTPUT GITHUB_ACTIONS GITHUB_TOKEN

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n    %s\n' "$1" "${2:-}"; return 0; }
assert_equals() { if [[ "$1" == "$2" ]]; then pass "$3"; else fail "$3" "expected '$2' got '$1'"; fi; }
assert_contains() { if [[ "$1" == *"$2"* ]]; then pass "$3"; else fail "$3" "missing: $2"; fi; }
assert_not_contains() { if [[ "$1" != *"$2"* ]]; then pass "$3"; else fail "$3" "unexpected: $2"; fi; }

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
printf 'true\n'  > "$tmp/true.txt"
printf 'false\n' > "$tmp/false.txt"
printf '\n'      > "$tmp/empty.txt"

case_n=0
# run_case <isDraft-fixture-spec> <fail-map-lines> [VAR=value ...]
# Sets globals: ec, out, log.
run_case() {
  local spec="$1" fails="$2"; shift 2
  case_n=$((case_n + 1))
  local dir="$tmp/c$case_n"; mkdir -p "$dir"
  printf -- '--json isDraft\t%s\n' "$spec" > "$dir/stdout.tsv"
  printf '%s' "$fails" > "$dir/fail.tsv"
  log="$dir/gh.log"; : > "$log"
  ec=0
  out="$(env PATH="$MOCKS:$PATH" GH_MOCK_LOG="$log" \
    GH_MOCK_STDOUT_MAP="$dir/stdout.tsv" GH_MOCK_FAIL_MAP="$dir/fail.tsv" \
    REPO=o/r PR_NUMBER=42 GH_TOKEN=app-tok "$@" bash "$SCRIPT" 2>&1)" || ec=$?
  log="$(cat "$log")"
}

printf '\n── usage ──\n'
ec=0; out="$(env -u REPO PR_NUMBER=42 bash "$SCRIPT" 2>&1)" || ec=$?
assert_equals "$ec" "2" "PromoteReady_MissingRepo_Exits2"
ec=0; out="$(env -u PR_NUMBER REPO=o/r bash "$SCRIPT" 2>&1)" || ec=$?
assert_equals "$ec" "2" "PromoteReady_MissingPrNumber_Exits2"

printf '\n── draft promoted ──\n'
run_case "$tmp/true.txt|$tmp/false.txt" ""
assert_equals "$ec" "0" "PromoteReady_DraftThenReady_Exits0"
assert_contains "$log" "pr ready 42 --repo o/r" "PromoteReady_DraftThenReady_CallsGhPrReady"
assert_contains "$log" "Reviewed ✓ — promoted to ready. Merge is yours." "PromoteReady_DraftThenReady_PostsSuccessComment"

printf '\n── already ready ──\n'
run_case "$tmp/false.txt" ""
assert_equals "$ec" "0" "PromoteReady_AlreadyReady_Exits0"
assert_not_contains "$log" "pr ready" "PromoteReady_AlreadyReady_SkipsGhPrReady"
assert_contains "$log" "promoted to ready. Merge is yours." "PromoteReady_AlreadyReady_PostsSuccessComment"

printf '\n── gh pr ready fails (#788) ──\n'
run_case "$tmp/true.txt|$tmp/true.txt" \
  $'pr ready\tGraphQL: Resource not accessible by integration (markPullRequestReadyForReview)\n'
assert_equals "$ec" "1" "PromoteReady_ReadyCallFails_Exits1"
assert_contains "$out" "::error::" "PromoteReady_ReadyCallFails_EmitsError"
assert_contains "$out" "Resource not accessible by integration" "PromoteReady_ReadyCallFails_SurfacesGhStderr"
assert_not_contains "$log" "promoted to ready. Merge is yours." "PromoteReady_ReadyCallFails_NoSuccessComment"
assert_contains "$log" "promoting this PR to ready failed" "PromoteReady_ReadyCallFails_PostsFailureComment"

printf '\n── read-back still draft ──\n'
run_case "$tmp/true.txt|$tmp/true.txt" ""
assert_equals "$ec" "1" "PromoteReady_StillDraftAfterReady_Exits1"
assert_not_contains "$log" "promoted to ready. Merge is yours." "PromoteReady_StillDraftAfterReady_NoSuccessComment"

printf '\n── read-back empty ──\n'
run_case "$tmp/true.txt|$tmp/empty.txt" ""
assert_equals "$ec" "1" "PromoteReady_EmptyReadBack_Exits1"
assert_not_contains "$log" "promoted to ready. Merge is yours." "PromoteReady_EmptyReadBack_NoSuccessComment"

printf '\n── isDraft read fails ──\n'
run_case "$tmp/true.txt" $'--json isDraft\tHTTP 502\n'
assert_equals "$ec" "1" "PromoteReady_ViewFails_Exits1"
assert_not_contains "$log" "pr ready" "PromoteReady_ViewFails_SkipsGhPrReady"
assert_not_contains "$log" "promoted to ready. Merge is yours." "PromoteReady_ViewFails_NoSuccessComment"

printf '\n── failure comment cannot be posted ──\n'
run_case "$tmp/true.txt|$tmp/true.txt" $'pr ready\tboom\npr comment\tcomment boom\n'
assert_equals "$ec" "1" "PromoteReady_FailureCommentFails_StillExits1"
assert_contains "$out" "comment boom" "PromoteReady_FailureCommentFails_ReportsIt"

printf '\n── success comment fails ──\n'
run_case "$tmp/true.txt|$tmp/false.txt" $'pr comment\tcomment boom\n'
assert_equals "$ec" "1" "PromoteReady_SuccessCommentFails_Exits1"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
```

The mock logs argv only, not env, so `COMMENT_TOKEN` routing is pinned by review of the script, not by a test.

- [ ] **Step 2: Run it and watch it fail**

Run: `bash tests/run-promote-pr-ready-tests.sh`
Expected: failures, because `scripts/promote-pr-ready.sh` does not exist.

- [ ] **Step 3: Write the script**

Create `scripts/promote-pr-ready.sh` (executable):

```bash
#!/usr/bin/env bash
#
# promote-pr-ready.sh — promote a reviewed draft PR to ready in the human-merge
# lane, and say so only when it really happened (#788).
#
# Run 47853468552 posted "promoted to ready" while `gh pr ready` had failed with
# "Resource not accessible by integration" under github.token on an
# App-authored PR; an inline `|| true` hid it. This script verifies isDraft
# before and after and never posts the success comment on a failure path.
#
# Env:
#   REPO, PR_NUMBER  required
#   GH_TOKEN         token for `gh pr view` / `gh pr ready` (the App token when
#                    the consumer configured one)
#   COMMENT_TOKEN    token for the PR comment; defaults to GH_TOKEN. The
#                    workflows pass github.token so the comment author stays
#                    github-actions[bot] (commands/gh/review.md keys on it).
#
# Exit codes: 0 promoted (or already ready); 1 promote failed; 2 usage.
set -euo pipefail
IFS=$'\n\t'

[[ -n "${REPO:-}" ]]      || { printf 'REPO must be set\n' >&2; exit 2; }
[[ -n "${PR_NUMBER:-}" ]] || { printf 'PR_NUMBER must be set\n' >&2; exit 2; }
```

Then complete it so that:

- missing `REPO` or `PR_NUMBER` prints which one and exits **2** (use explicit `[[ -z ... ]]` guards, not `:?`, which exits 1);
- `read_is_draft` runs `gh pr view "$PR_NUMBER" --repo "$REPO" --json isDraft --jq .isDraft` and returns its trimmed stdout, failing on a non-zero exit;
- `post_comment <body>` runs `GH_TOKEN="${COMMENT_TOKEN:-$GH_TOKEN}" gh pr comment "$PR_NUMBER" --repo "$REPO" --body "$body"`;
- `fail_promote <reason>` prints `::error::Promote to ready failed for PR #$PR_NUMBER: <reason>`, then tries `post_comment "Reviewed ✓ — but promoting this PR to ready failed: <reason>. Mark it ready by hand (\`gh pr ready $PR_NUMBER\`); merge is yours."`, printing a warning with gh's stderr if that fails, and exits **1** either way;
- main: read isDraft (failure → `fail_promote "could not read isDraft: <stderr>"`); if `true`, run `gh pr ready "$PR_NUMBER" --repo "$REPO"` capturing stderr (failure → `fail_promote "<stderr>"`); any value other than `true`/`false` → `fail_promote "unexpected isDraft '<v>'"`; read isDraft again, anything but `false` → `fail_promote "PR is still draft after gh pr ready (isDraft='<v>')"`; finally `post_comment "Reviewed ✓ — promoted to ready. Merge is yours."` — if that fails, `::error::` and exit 1 (the promote happened, but the human gets no signal).

Delete the placeholder `:?` line above once the explicit guards are in. Keep each function ≤20 lines.

- [ ] **Step 4: Keep the ADR-020 isolation check covering the promote**

`tests/run-agent-isolation-tests.sh` finds decision steps by literal markers in the step text (its `DECIDE` tuple, which lists `"gh pr ready"`). Once the call lives in the script, that marker no longer appears in the workflow, so add `"promote-pr-ready.sh"` to `DECIDE` next to `"gh pr ready"`. Do not remove `"gh pr ready"` — the AI-merge gates still call it inline.

- [ ] **Step 5: Run the tests and lint**

Run: `bash tests/run-promote-pr-ready-tests.sh && bash tests/run-agent-isolation-tests.sh && shellcheck -x -e SC1091 scripts/promote-pr-ready.sh tests/run-promote-pr-ready-tests.sh`
Expected: all pass, shellcheck silent.

- [ ] **Step 6: Commit**

```bash
git add scripts/promote-pr-ready.sh tests/run-promote-pr-ready-tests.sh tests/run-agent-isolation-tests.sh
git commit -m "fix(gate): verify promote-to-ready before claiming it (#788)"
```

### Task 2: Wire the script and the App token into `agent-implement.yml`

**Files:** `.github/workflows/agent-implement.yml`

- Modify: `.github/workflows/agent-implement.yml`

- [ ] **Step 1: Job env + App token step**

In job `ai_review_human_merge_gate` (currently `agent-implement.yml:2595`), add between `timeout-minutes: 15` and `permissions:`:

```yaml
    env:
      PIPELINE_APP_ID: ${{ secrets.PIPELINE_APP_ID }}
```

and make this the job's first step, before *Checkout consumer repo*:

```yaml
      - name: Mint pipeline App token (optional)
        # #788: github.token is refused markPullRequestReadyForReview on an
        # App-authored PR. The gate never pushes; the App token is used only to
        # promote. Each job mints its own: a job output is not secret-masked.
        id: app_token
        if: ${{ env.PIPELINE_APP_ID != '' }}
        uses: actions/create-github-app-token@fee1f7d63c2ff003460e3d139729b119787bc349  # v2.2.2
        with:
          app-id: ${{ secrets.PIPELINE_APP_ID }}
          private-key: ${{ secrets.PIPELINE_APP_PRIVATE_KEY }}
```

- [ ] **Step 2: Replace the promote step body**

Replace step *Promote draft to ready (human-merge — no auto-merge)* (currently `:2718-2729`), keeping its `if:` unchanged, with:

```yaml
      - name: Promote draft to ready (human-merge — no auto-merge)
        if: steps.binding.outputs.bound == 'true' && (inputs.dry-run || steps.coverage.outputs.coverage != 'partial')
        env:
          # #788: the App token promotes; the comment stays on github.token.
          GH_TOKEN: ${{ steps.app_token.outputs.token || github.token }}
          COMMENT_TOKEN: ${{ github.token }}
          REPO: ${{ github.repository }}
          PR_NUMBER: ${{ steps.find_pr.outputs.pr-number }}
        run: bash .claude-pipeline/scripts/promote-pr-ready.sh
```

- [ ] **Step 3: Serve `isDraft` in test mode**

In the same job's *Wire gh mock + stub PR JSON (test mode)* step (currently `:2643-2665`), inside the existing `{ … } >> "$GITHUB_ENV"` group, append the map so the promote script sees a draft, then a ready PR. Before the group:

```bash
          printf 'true\n' > "$RUNNER_TEMP_DIR/isdraft-true.txt"
          printf 'false\n' > "$RUNNER_TEMP_DIR/isdraft-false.txt"
          printf -- '--json isDraft\t%s|%s\n' "$RUNNER_TEMP_DIR/isdraft-true.txt" "$RUNNER_TEMP_DIR/isdraft-false.txt" > "$RUNNER_TEMP_DIR/gh-stdout.tsv"
```

and inside the group: `printf 'GH_MOCK_STDOUT_MAP=%s\n' "$RUNNER_TEMP_DIR/gh-stdout.tsv"`.

- [ ] **Step 4: Lint**

Run: `actionlint .github/workflows/agent-implement.yml`
Expected: clean.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/agent-implement.yml
git commit -m "fix(gate): promote human-merge PRs with the App token (#788)"
```

### Task 3: Wire the script and the App token into `agent-review.yml`

**Files:** `.github/workflows/agent-review.yml`

- Modify: `.github/workflows/agent-review.yml`

- [ ] **Step 1: Job env + App token step**

In job `gate_human_merge` (currently `agent-review.yml:392`), add the same job-level `env: PIPELINE_APP_ID: ${{ secrets.PIPELINE_APP_ID }}` and the same *Mint pipeline App token (optional)* first step as Task 2 Step 1 (copy it, including the #788 comment).

- [ ] **Step 2: Replace the promote step body**

Replace step *Promote draft to ready (human-merge — no auto-merge)* (currently `:481-493`), keeping its `if:` unchanged, with the same `env:` block and `run: bash .claude-pipeline/scripts/promote-pr-ready.sh` as Task 2 Step 2.

- [ ] **Step 3: Serve `isDraft` in test mode**

The *Wire gh mock (test mode)* step (currently `:440-445`) is at its 5-line limit after this change, so make it exactly:

```yaml
        run: |
          log="$RUNNER_TEMP/gh-mock.log"; : > "$log"; printf 'true\n' > "$RUNNER_TEMP/isdraft-true.txt"; printf 'false\n' > "$RUNNER_TEMP/isdraft-false.txt"
          printf -- '--json isDraft\t%s|%s\n' "$RUNNER_TEMP/isdraft-true.txt" "$RUNNER_TEMP/isdraft-false.txt" > "$RUNNER_TEMP/gh-stdout.tsv"
          printf 'PATH=%s/.claude-pipeline/tests/mocks:%s\n' "$GITHUB_WORKSPACE" "$PATH" >> "$GITHUB_ENV"
          printf 'GH_MOCK_LOG=%s\nGH_MOCK_STDOUT_MAP=%s\n' "$log" "$RUNNER_TEMP/gh-stdout.tsv" >> "$GITHUB_ENV"
```

- [ ] **Step 4: Lint**

Run: `actionlint .github/workflows/agent-review.yml`
Expected: clean.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/agent-review.yml
git commit -m "fix(review): promote human-merge PRs with the App token (#788)"
```

### Task 4: Full verification

**Files:** none (verification only)

- [ ] **Step 1: Layer 0 + Layer 1**

Run: `just lint && just test`
Expected: green, including `run-promote-pr-ready-tests.sh` and `run-agent-isolation-tests.sh` (now matching `promote-pr-ready.sh` as a decision marker, Task 1 Step 4).

- [ ] **Step 2: Layer 2 (when `act` is available)**

Run: `act -W .github/workflows/agent-implement.test.yml -j verify-human-merge-approve` and the `agent-review.test.yml` human-merge approve job.
Expected: `ready-attempted=true`, `merge-attempted=false`, as before.
