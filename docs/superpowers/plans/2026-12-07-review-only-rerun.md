# Review-only Re-run Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A new reusable workflow `agent-review.yml`, dispatched with `pr-number`, reviews an existing pipeline PR's current head as the pipeline identity and applies the lane's existing gate. It does not implement and does not self-fix.

**Architecture:** One review job (find PR → pre-check for an existing review → lane → `review-pr.sh`) and two gate jobs on the gate runner (human-merge, ai-merge) that repeat `agent-implement.yml`'s gate steps. `find-pipeline-pr.sh` gains a PR-number mode. A shared `head_has_usable_review` helper backs both the pre-check and `review-pr.sh`'s duplicate check. `agent-implement.yml` is not edited.

**Tech Stack:** Bash 5, `jq`, `gh`, GitHub Actions reusable workflows, `act` for Layer 2, `actionlint` + `shellcheck`.

**Spec:** `docs/superpowers/specs/2026-12-07-review-only-rerun-design.md`

## Global Constraints

- Do **not** edit `.github/workflows/agent-implement.yml`, `scripts/self-fix-loop.sh` or `scripts/self-fix-pr.sh` (#738 changes the last two in parallel).
- Every new script starts with `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`, and a header documenting env, outputs and exit codes.
- No inline bash longer than 5 lines in a new YAML step.
- Actions pinned by full SHA, the same SHAs `agent-implement.yml` uses (`actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683  # v4.2.2`, `actions/create-github-app-token@fee1f7d63c2ff003460e3d139729b119787bc349  # v2.2.2`).
- Workflow-level `permissions: contents: read`; escalate per job.
- Layer-1 tests are hermetic: use the `PIPELINE_PR_JSON` / `EXISTING_COMMENTS` seams, never the network.
- Lint a new file only after `git add` (pre-commit `--files` skips untracked files).
- Run `bash tests/run-all.sh`, `actionlint` and `shellcheck -x` before each commit.

## Review Focus

1. The review job must make **no agent call** for a refused PR or an already-reviewed head: check the `if:` of the install, review and stub steps.
2. `review-pr.sh` must still skip a second post at a head with a usable (non-`review_failed`) review: the existing idempotency test at `tests/run-script-tests.sh` ("existing marker for HEAD_SHA → posted=false") must stay green.
3. A fork PR is refused even when its author is allowlisted.
4. The gate jobs re-find the PR on their own runner and bind the verdict with `check-verdict-binding.sh`; they never trust the review job's head SHA alone.
5. The test caller's `permissions:` equals the union of `agent-review.yml`'s job permissions.

---

### Task 1: Usable-review helper, `check-review-exists.sh`, and `review-pr.sh`

**Files:**

- Create: `scripts/lib/review-marker.sh`
- Create: `scripts/check-review-exists.sh`
- Modify: `scripts/review-pr.sh` (source the lib; `post_or_skip`)
- Test: `tests/run-script-tests.sh` (new section after the existing "review-pr — verdict paths + idempotency + oversized diff" section)

**Interfaces:**

- Produces: `head_has_usable_review <sha>` — comment bodies on stdin; returns 0 when a review comment for `<sha>` exists whose `<!-- ai-review: … -->` verdict is not `review_failed`, or which carries no `ai-review` marker at all (pre-#593 / azdo comments).
- Produces: `scripts/check-review-exists.sh` — env `PR_NUMBER`, `HEAD_SHA`, `REPO` (default `$GITHUB_REPOSITORY`), optional `EXISTING_COMMENTS`; writes `exists=true|false` to stdout and `$GITHUB_OUTPUT`. Exit 0 ok, 1 comment fetch failed, 2 env missing.

- [ ] **Step 1: Write the failing tests**

Append to `tests/run-script-tests.sh`, directly after the existing `review-pr` section (reuse its `$REVIEW`, `$AGENT_MOCK`, `$FIXTURES`, `$TINY_DIFF`):

```bash
section "review-marker — a review_failed review does not block a retry (#739)"

# shellcheck source=scripts/lib/review-marker.sh
source "$ROOT/scripts/lib/review-marker.sh"
SHA_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
SHA_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
usable_comment() {
  printf '<!-- review-pr:%s -->\n\n## Automated review — verdict: `%s`\n<!-- ai-review: {"v":1,"verdict":"%s","head_sha":"%s"} -->\n' "$1" "$2" "$2" "$1"
}
if usable_comment "$SHA_A" approve | head_has_usable_review "$SHA_A"; then pass "approve at head → usable"; else fail "approve at head → usable"; fi
if usable_comment "$SHA_A" request_changes | head_has_usable_review "$SHA_A"; then pass "request_changes at head → usable"; else fail "request_changes at head → usable"; fi
if usable_comment "$SHA_A" review_failed | head_has_usable_review "$SHA_A"; then fail "review_failed at head → not usable"; else pass "review_failed at head → not usable"; fi
if usable_comment "$SHA_B" approve | head_has_usable_review "$SHA_A"; then fail "review of another head → not usable"; else pass "review of another head → not usable"; fi
if printf '' | head_has_usable_review "$SHA_A"; then fail "no comments → not usable"; else pass "no comments → not usable"; fi
if printf '<!-- review-pr:%s -->\nlegacy body\n' "$SHA_A" | head_has_usable_review "$SHA_A"; then pass "legacy comment without ai-review marker → usable"; else fail "legacy comment without ai-review marker → usable"; fi
if { usable_comment "$SHA_A" review_failed; usable_comment "$SHA_A" approve; } | head_has_usable_review "$SHA_A"; then pass "failed then approve at head → usable"; else fail "failed then approve at head → usable"; fi

section "check-review-exists — pre-check before any agent call (#739)"

EXISTS="$ROOT/scripts/check-review-exists.sh"
exists_run() {
  local go; go="$(mktemp)"
  GITHUB_OUTPUT="$go" "$@" bash "$EXISTS" >/dev/null
  cat "$go"; rm -f "$go"
}
out="$(exists_run env PR_NUMBER=5 REPO=o/r HEAD_SHA="$SHA_A" EXISTING_COMMENTS="$(usable_comment "$SHA_A" approve)")"
assert_contains "$out" 'exists=true' "usable review at head → exists=true"
out="$(exists_run env PR_NUMBER=5 REPO=o/r HEAD_SHA="$SHA_A" EXISTING_COMMENTS="$(usable_comment "$SHA_A" review_failed)")"
assert_contains "$out" 'exists=false' "review_failed at head → exists=false"
out="$(exists_run env PR_NUMBER=5 REPO=o/r HEAD_SHA="$SHA_A" EXISTING_COMMENTS="$(usable_comment "$SHA_B" approve)")"
assert_contains "$out" 'exists=false' "review of an older head → exists=false"
rc=0; env -u PR_NUMBER REPO=o/r HEAD_SHA="$SHA_A" bash "$EXISTS" >/dev/null 2>&1 || rc=$?
assert_equals "$rc" "2" "missing PR_NUMBER → exit 2"

section "review-pr — a prior review_failed at the same head is re-posted (#739)"

out="$(PR_NUMBER=42 REPO=o/r AGENT=claude HEAD_SHA="$SHA_A" DIFF_FILE="$TINY_DIFF" \
  EXISTING_COMMENTS="$(usable_comment "$SHA_A" review_failed)" DRY_RUN=1 \
  AGENT_CMD="$AGENT_MOCK" AGENT_FIXTURE="$FIXTURES/review-approve.json" \
  bash "$REVIEW" 2>/dev/null)"
assert_contains "$out" 'dry-run: would post comment' "review_failed at head does not block the new post"
assert_not_contains "$out" 'skip-post:' "no skip-post over a review_failed comment"
```

`pass`, `fail`, `assert_contains`, `assert_not_contains` and `assert_equals` are the file's own helpers (haystack first).

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -20`
Expected: FAIL — `scripts/lib/review-marker.sh` and `scripts/check-review-exists.sh` do not exist.

- [ ] **Step 3: Write `scripts/lib/review-marker.sh`**

```bash
#!/usr/bin/env bash
#
# review-marker.sh — read review-pr.sh's per-head markers out of PR comment
# text. Sourced, not executed.
#
# review-pr.sh opens each review comment with `<!-- review-pr:<sha> -->` and,
# on GitHub, ends it with `<!-- ai-review: {...} -->` (ADR-022). The comment
# text arrives as every body concatenated (forge_pr_comments_json), so a block
# runs from one `review-pr:` marker to its `ai-review:` line, the next
# `review-pr:` marker, or EOF.

# head_has_usable_review <sha>
#   stdin: PR comment bodies. Returns 0 when a review of <sha> exists that is
#   not `review_failed` (#739: a failed review must not block a retry at the
#   same head). A block without an ai-review line counts as usable: comments
#   from before #593 and the azdo forge carry no such line.
head_has_usable_review() {
  local sha="${1:?head_has_usable_review requires a head SHA}"
  awk -v open="<!-- review-pr:${sha} -->" '
    function close_block() {
      if (inblock && verdict != "review_failed") found = 1
      inblock = 0; verdict = ""
    }
    index($0, "<!-- review-pr:") { close_block() }
    index($0, open) { inblock = 1; next }
    inblock && index($0, "<!-- ai-review:") {
      v = $0; sub(/.*"verdict":"/, "", v); sub(/".*/, "", v)
      verdict = v; close_block()
    }
    END { close_block(); exit(found ? 0 : 1) }'
}
```

- [ ] **Step 4: Write `scripts/check-review-exists.sh`**

```bash
#!/usr/bin/env bash
#
# check-review-exists.sh — Does the PR's current head already carry a usable
# AI review? Run by agent-review.yml before any agent call, so a second
# dispatch for the same head spends nothing and posts nothing (#739).
#
# Required environment variables:
#   PR_NUMBER   PR to inspect
#   HEAD_SHA    PR head SHA the review must be bound to
#   REPO        owner/repo (default: $GITHUB_REPOSITORY)
#   GH_TOKEN    (or ambient gh auth) — unless EXISTING_COMMENTS is set
#
# Optional environment variables:
#   EXISTING_COMMENTS  Comment bodies; skips the gh call. Used by tests.
#
# Output ($GITHUB_OUTPUT and stdout):
#   exists   true | false
#
# Exit codes:
#   0  evaluated
#   1  the PR's comments could not be read
#   2  required env missing
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/review-marker.sh
source "$SCRIPT_DIR/lib/review-marker.sh"

for name in PR_NUMBER HEAD_SHA; do
  if [[ -z "${!name:-}" ]]; then
    printf 'error: %s must be set\n' "$name" >&2
    exit 2
  fi
done
REPO="${REPO:-${GITHUB_REPOSITORY:-}}"
if [[ -z "$REPO" ]]; then
  printf 'error: REPO or GITHUB_REPOSITORY must be set\n' >&2
  exit 2
fi

read_comments() {
  if [[ -n "${EXISTING_COMMENTS:-}" ]]; then
    printf '%s' "$EXISTING_COMMENTS"
    return 0
  fi
  gh pr view "$PR_NUMBER" --repo "$REPO" --json comments --jq '.comments[].body'
}

if ! comments="$(read_comments)"; then
  printf 'error: could not read the comments of PR #%s\n' "$PR_NUMBER" >&2
  exit 1
fi

exists=false
if printf '%s' "$comments" | head_has_usable_review "$HEAD_SHA"; then
  exists=true
fi
printf 'exists=%s\n' "$exists"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'exists=%s\n' "$exists" >> "$GITHUB_OUTPUT"
fi
```

- [ ] **Step 5: Use the helper in `scripts/review-pr.sh`**

After the existing `source "$SCRIPT_DIR/lib/forge.sh"` line add:

```bash
# shellcheck source=scripts/lib/review-marker.sh
source "$SCRIPT_DIR/lib/review-marker.sh"
```

In `post_or_skip`, replace

```bash
  if printf '%s' "$existing" | grep -qF "$(marker)"; then
```

with

```bash
  # #739: a review_failed comment at this head does not count — a retry at the
  # same SHA must be able to post a real verdict.
  if printf '%s' "$existing" | head_has_usable_review "$HEAD_SHA"; then
```

Leave `marker()` in place: `render_comment` still uses it.

- [ ] **Step 6: Run the tests to verify they pass**

Run: `bash tests/run-all.sh`
Expected: PASS, including the pre-existing "existing marker for HEAD_SHA → posted=false" assertion.

- [ ] **Step 7: Lint and commit**

```bash
git add scripts/lib/review-marker.sh scripts/check-review-exists.sh scripts/review-pr.sh tests/run-script-tests.sh
shellcheck -x -e SC1091 scripts/lib/review-marker.sh scripts/check-review-exists.sh scripts/review-pr.sh
git commit -m "feat(review): let a retry re-review a head whose review failed"
```

### Task 2: PR-number mode in `find-pipeline-pr.sh`

**Files:**

- Modify: `scripts/find-pipeline-pr.sh`
- Test: `tests/run-script-tests.sh` (extend the "find-pipeline-pr — discover the draft PR opened for an issue" section)

**Interfaces:**

- Produces: with `PR_NUMBER` set (and `ISSUE_NUMBER` unset or ignored), the script reads that one PR (`gh pr view`, or the `PIPELINE_PR_JSON` seam: one PR object), refuses it with a `reason` when it is not found, is a fork (`isCrossRepository == true`), is not open, is not a draft, closes zero or several issues in `$REPO`, or has an author outside `AUTHOR_ALLOWLIST`. Otherwise `found=true`.
- Produces: two new outputs in **both** modes: `issue-number` (derived in PR mode, `$ISSUE_NUMBER` in issue mode) and `reason` (empty when found or in issue mode).
- Consumes: the existing `select_from_json` filter, unchanged.

- [ ] **Step 1: Write the failing tests**

Append to the `find-pipeline-pr` section of `tests/run-script-tests.sh` (it already defines `find_pr_run`):

```bash
# --- PR-number mode (#739) ---
pr_json() {  # <author> <isDraft> <isCrossRepository> <state> <closing-refs-json> <body>
  jq -nc --arg a "$1" --argjson d "$2" --argjson x "$3" --arg s "$4" --argjson c "$5" --arg b "$6" \
    '{number:17,state:$s,isDraft:$d,isCrossRepository:$x,headRefOid:"deadbeef",headRefName:"feat/x",
      author:{login:$a},body:$b,closingIssuesReferences:$c}'
}
REF42='[{"number":42,"repository":{"name":"r","owner":{"login":"o"}}}]'

out="$(find_pr_run env -u ISSUE_NUMBER PR_NUMBER=17 REPO=o/r \
  PIPELINE_PR_JSON="$(pr_json 'app/github-actions' true false OPEN "$REF42" '')")"
assert_contains "$out" 'found=true'      "PR mode: allowlisted draft closing one issue → found"
assert_contains "$out" 'issue-number=42' "PR mode: issue derived from closingIssuesReferences"
assert_contains "$out" 'head-sha=deadbeef' "PR mode: emits the PR's current head"

out="$(find_pr_run env -u ISSUE_NUMBER PR_NUMBER=17 REPO=o/r \
  PIPELINE_PR_JSON="$(pr_json 'github-actions[bot]' true false OPEN '[]' 'Closes #42')")"
assert_contains "$out" 'issue-number=42' "PR mode: body keyword fallback when no closing reference"

out="$(find_pr_run env -u ISSUE_NUMBER PR_NUMBER=17 REPO=o/r \
  PIPELINE_PR_JSON="$(pr_json 'github-actions[bot]' true true OPEN "$REF42" '')")"
assert_contains "$out" 'found=false'          "PR mode: fork refused even with an allowlisted author"
assert_contains "$out" 'reason=PR is from a fork' "PR mode: fork reason"

out="$(find_pr_run env -u ISSUE_NUMBER PR_NUMBER=17 REPO=o/r \
  PIPELINE_PR_JSON="$(pr_json 'some-human' true false OPEN "$REF42" '')")"
assert_contains "$out" 'found=false' "PR mode: non-allowlisted author refused"
assert_contains "$out" 'reason=PR author is not in the pipeline author allowlist' "PR mode: author reason"

out="$(find_pr_run env -u ISSUE_NUMBER PR_NUMBER=17 REPO=o/r \
  PIPELINE_PR_JSON="$(pr_json 'github-actions[bot]' false false OPEN "$REF42" '')")"
assert_contains "$out" 'reason=PR is not a draft' "PR mode: ready PR refused (A5)"

out="$(find_pr_run env -u ISSUE_NUMBER PR_NUMBER=17 REPO=o/r \
  PIPELINE_PR_JSON="$(pr_json 'github-actions[bot]' true false CLOSED "$REF42" '')")"
assert_contains "$out" 'reason=PR is not open' "PR mode: closed PR refused"

out="$(find_pr_run env -u ISSUE_NUMBER PR_NUMBER=17 REPO=o/r \
  PIPELINE_PR_JSON="$(pr_json 'github-actions[bot]' true false OPEN '[]' 'Closes #42 and closes #43')")"
assert_contains "$out" 'reason=PR does not close exactly one issue in o/r' "PR mode: two issues refused"

out="$(find_pr_run env -u ISSUE_NUMBER PR_NUMBER=17 REPO=o/r \
  PIPELINE_PR_JSON="$(pr_json 'github-actions[bot]' true false OPEN '[{"number":42,"repository":{"name":"other","owner":{"login":"o"}}}]' '')")"
assert_contains "$out" 'found=false' "PR mode: a closing reference in another repo does not count"

out="$(find_pr_run env -u ISSUE_NUMBER PR_NUMBER=17 REPO=o/r PIPELINE_PR_JSON='{}')"
assert_contains "$out" 'reason=PR not found' "PR mode: unknown PR refused"

rc=0; env -u ISSUE_NUMBER -u PR_NUMBER REPO=o/r bash "$FIND_PR" >/dev/null 2>&1 || rc=$?
assert_equals "$rc" "2" "neither ISSUE_NUMBER nor PR_NUMBER → exit 2"
rc=0; env -u ISSUE_NUMBER PR_NUMBER=abc REPO=o/r bash "$FIND_PR" >/dev/null 2>&1 || rc=$?
assert_equals "$rc" "2" "non-numeric PR_NUMBER → exit 2"
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E 'PR mode|FAIL' | head`
Expected: FAIL — exit 2 on missing `ISSUE_NUMBER`, no `issue-number` / `reason` outputs.

- [ ] **Step 3: Implement**

In the header, document `PR_NUMBER`, `PIPELINE_PR_JSON` and the two new outputs. Replace the `ISSUE_NUMBER` guard with:

```bash
PR_NUMBER="${PR_NUMBER:-}"
if [[ -n "$PR_NUMBER" && ! "$PR_NUMBER" =~ ^[0-9]+$ ]]; then
  printf 'error: PR_NUMBER must be a number (got %q)\n' "$PR_NUMBER" >&2
  exit 2
fi
if [[ -z "$PR_NUMBER" && -z "${ISSUE_NUMBER:-}" ]]; then
  printf 'error: ISSUE_NUMBER or PR_NUMBER must be set\n' >&2
  exit 2
fi
```

Add after `ALLOWED_JSON=…`:

```bash
# --- PR-number mode (#739): one named PR, for agent-review.yml ---------------
fetch_pr() {
  if [[ -n "${PIPELINE_PR_JSON:-}" ]]; then
    printf '%s' "$PIPELINE_PR_JSON"
    return
  fi
  gh pr view "$PR_NUMBER" --repo "$REPO" \
    --json number,state,isDraft,isCrossRepository,headRefOid,headRefName,author,body,closingIssuesReferences \
    2>/dev/null || printf '{}'
}

# pr_refusal <pr-json> → why the PR is refused before the allowlist, or "".
# The fork check comes first: an allowlisted author name says nothing about
# where the head branch lives.
pr_refusal() {
  printf '%s' "$1" | jq -r '
    if (.number // null) == null then "PR not found"
    elif .isCrossRepository == true then "PR is from a fork"
    elif (.state // "OPEN") != "OPEN" then "PR is not open"
    elif .isDraft != true then "PR is not a draft"
    else "" end'
}

# issue_of_pr <pr-json> <repo> → the one issue the PR closes in <repo>, or "".
# Same two signals as closes_issue above, in the same order.
issue_of_pr() {
  printf '%s' "$1" | jq -r --arg repo "$2" '
    ([(.closingIssuesReferences // [])[]
        | select((.repository.owner.login + "/" + .repository.name) == $repo)
        | .number] | unique) as $refs
    | (if ($refs | length) > 0 then $refs
       else [(.body // "")
             | scan("(?i)\\b(?:close[sd]?|fix(?:es|ed)?|resolve[sd]?)\\s+#([0-9]+)\\b")
             | .[0] | tonumber] | unique
       end)
    | if length == 1 then (.[0] | tostring) else "" end'
}

select_by_pr() {
  local pr_json reason=''
  pr_json="$(fetch_pr)"
  reason="$(pr_refusal "$pr_json")"
  if [[ -z "$reason" ]]; then
    ISSUE_NUMBER="$(issue_of_pr "$pr_json" "$REPO")"
    [[ -n "$ISSUE_NUMBER" ]] || reason="PR does not close exactly one issue in $REPO"
  fi
  SELECTED='{}'
  if [[ -z "$reason" ]]; then
    SELECTED="$(select_from_json "[$pr_json]" "$ALLOWED_JSON" "$ISSUE_NUMBER" "$REPO")"
    [[ -n "$(printf '%s' "$SELECTED" | jq -r '.number // ""')" ]] \
      || reason='PR author is not in the pipeline author allowlist'
  fi
  REASON="$reason"
}
```

Wrap the existing selection: `REASON=''`, then `if [[ -n "$PR_NUMBER" ]]; then select_by_pr; elif [[ -n "${PIPELINE_PRS_JSON:-}" ]]; then … (existing) … else … (existing retry loop) … fi`. Set `ISSUE_NUMBER="${ISSUE_NUMBER:-}"` before the outputs. Extend the stdout line and the `$GITHUB_OUTPUT` block with:

```bash
    printf 'issue-number=%s\n' "$ISSUE_NUMBER"
    printf 'reason=%s\n'       "$REASON"
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bash tests/run-all.sh`
Expected: PASS, including every pre-existing `find-pipeline-pr` assertion.

- [ ] **Step 5: Lint and commit**

```bash
git add scripts/find-pipeline-pr.sh tests/run-script-tests.sh
shellcheck -x -e SC1091 scripts/find-pipeline-pr.sh
git commit -m "feat(review): find a pipeline PR by its number"
```

### Task 3: `agent-review.yml` and its Layer-2 test

**Files:**

- Create: `.github/workflows/agent-review.yml`
- Create: `.github/workflows/agent-review.test.yml`
- Test: `tests/run-script-tests.sh` (new section next to "agent-implement.test.yml — caller permissions cover the callee (#435)")

**Interfaces:**

- Consumes: `find-pipeline-pr.sh` PR-number mode (Task 2), `check-review-exists.sh` (Task 1), existing `check-human-merge-gate.sh`, `check-ai-merge-gate.sh`, `install-claude-cli.sh`, `review-pr.sh`, `check-verdict-binding.sh`, `plan-coverage-step.sh`, `check-merge-envelope.sh`, `post-auto-review-block.sh`, `verify-gh-mock-merge.sh`.
- Produces: reusable workflow `agent-review.yml`. Inputs: `pr-number` (number, required), `ai-review-human-merge` (boolean, false), `ai-review-ai-merge` (boolean, false), `pipeline-author-allowlist` (string, `github-actions[bot]`), `review-model` (string, `claude-opus-5`), `runner-labels` (string, `'["ubuntu-latest"]'`), `gate-runner-labels` (string, `''`), `pipeline-repo` (string, `freaxnx01/agent-workflow`), `pipeline-ref` (string, `main`), `local-scripts` (boolean, false), test-only `stub-review-verdict`, `stub-pr-json`, `stub-issue-labels`, `stub-existing-comments`, `stub-pr-files` (strings, `''`). Secrets: `CLAUDE_CODE_OAUTH_TOKEN` (required), `PIPELINE_APP_ID`, `PIPELINE_APP_PRIVATE_KEY` (optional). Outputs: `found`, `refusal-reason`, `already-reviewed`, `lane`, `verdict`, `ready-attempted`, `merge-attempted`.

- [ ] **Step 1: Write the failing permission test**

Add to `tests/run-script-tests.sh`, right after the `agent-implement.test.yml` permission section (it defines `perm_union` and `perm_caller`):

```bash
section "agent-review.test.yml — caller permissions cover the callee (#739)"

REVIEW_CALLEE="$ROOT/.github/workflows/agent-review.yml"
REVIEW_CALLER="$ROOT/.github/workflows/agent-review.test.yml"
assert_equals "$(perm_caller "$REVIEW_CALLER")" "$(perm_union "$REVIEW_CALLEE")" \
  "the agent-review test caller grants exactly the union of the callee's job permissions"
review_wf="$(cat "$REVIEW_CALLEE")"
assert_contains "$review_wf" 'cancel-in-progress: false' \
  "a second dispatch queues behind the first instead of racing the pre-check"
assert_not_contains "$review_wf" 'self-fix-loop.sh' "the review-only run never self-fixes (A2)"
```

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5` — Expected: FAIL (files missing).

- [ ] **Step 2: Write `.github/workflows/agent-review.yml`**

Header comment: what it is (#739), that it never implements or self-fixes, and the consumer trigger `gh workflow run agent-review.yml -f pr-number=N`. Then `on: workflow_call` with the inputs/secrets/outputs listed under **Interfaces**. Map outputs as:

```yaml
    outputs:
      found:            { value: "${{ jobs.review.outputs.found }}" }
      refusal-reason:   { value: "${{ jobs.review.outputs.refusal-reason }}" }
      already-reviewed: { value: "${{ jobs.review.outputs.already-reviewed }}" }
      lane:             { value: "${{ jobs.review.outputs.lane }}" }
      verdict:          { value: "${{ jobs.review.outputs.verdict }}" }
      ready-attempted:  { value: "${{ jobs.gate_human_merge.outputs.ready-attempted || jobs.gate_ai_merge.outputs.ready-attempted }}" }
      merge-attempted:  { value: "${{ jobs.gate_human_merge.outputs.merge-attempted || jobs.gate_ai_merge.outputs.merge-attempted }}" }
```

(Write them in the block style `agent-implement.yml` uses, each with a `description:`.)

Top level:

```yaml
permissions:
  contents: read

concurrency:
  group: agent-review-${{ github.repository }}-${{ inputs.pr-number }}
  cancel-in-progress: false
```

**Job `review`:**

```yaml
  review:
    name: AI review — PR #${{ inputs.pr-number }}
    runs-on: ${{ fromJSON(inputs.runner-labels) }}
    # review-pr.sh caps its agent at 10 minutes (#490); the rest is setup.
    timeout-minutes: 20
    env:
      PIPELINE_APP_ID: ${{ secrets.PIPELINE_APP_ID }}
    permissions:
      contents: read
      pull-requests: write
      issues: write
    outputs:
      found:            ${{ steps.find_pr.outputs.found }}
      refusal-reason:   ${{ steps.find_pr.outputs.reason }}
      pr-number:        ${{ steps.find_pr.outputs.pr-number }}
      head-sha:         ${{ steps.find_pr.outputs.head-sha }}
      issue-number:     ${{ steps.find_pr.outputs.issue-number }}
      already-reviewed: ${{ steps.exists.outputs.exists }}
      lane:             ${{ steps.lane.outputs.lane }}
      self-mod-blocked: ${{ steps.self_mod_guard.outputs.blocked }}
      verdict:          ${{ steps.verdict.outputs.value }}
      reason:           ${{ steps.review.outputs.reason || steps.review_stub.outputs.reason }}
```

Steps, in order:

1. **Mint pipeline App token (optional)** — copy the `app_token` step of `ai_review_human_merge` in `agent-implement.yml` verbatim (`if: ${{ env.PIPELINE_APP_ID != '' }}`, `uses: actions/create-github-app-token@fee1f7d…`, `app-id` / `private-key` from secrets).
2. **Checkout consumer repo** — `actions/checkout@11bd719…` with `persist-credentials: false`.
3. **Checkout agent-workflow scripts** and **Mirror local scripts to .claude-pipeline (self-test mode)** — copy both from `ai_review_human_merge_gate` in `agent-implement.yml` verbatim (including `persist-credentials: false`).
4. **Wire gh mock (test mode)**:

```yaml
      - name: Wire gh mock (test mode)
        if: inputs.stub-review-verdict != ''
        run: |
          log="$RUNNER_TEMP/gh-mock.log"; : > "$log"
          printf 'PATH=%s/.claude-pipeline/tests/mocks:%s\n' "$GITHUB_WORKSPACE" "$PATH" >> "$GITHUB_ENV"
          printf 'GH_MOCK_LOG=%s\n' "$log" >> "$GITHUB_ENV"
```

5. **Find the pipeline PR**:

```yaml
      - name: Find the pipeline PR
        id: find_pr
        env:
          GH_TOKEN: ${{ github.token }}
          REPO: ${{ github.repository }}
          PR_NUMBER: ${{ inputs.pr-number }}
          AUTHOR_ALLOWLIST: ${{ inputs.pipeline-author-allowlist }}
          PIPELINE_PR_JSON: ${{ inputs.stub-pr-json }}
        run: bash .claude-pipeline/scripts/find-pipeline-pr.sh
```

6. **Report a refused PR** (`if: steps.find_pr.outputs.found != 'true'`, env `PR_NUMBER`, `REASON: ${{ steps.find_pr.outputs.reason }}`):

```yaml
        run: |
          printf '::error::PR #%s refused, no review run: %s\n' "$PR_NUMBER" "$REASON"
          printf 'Review refused for PR #%s: %s\n' "$PR_NUMBER" "$REASON" >> "$GITHUB_STEP_SUMMARY"
```

7. **Check for an existing review of this head** — `id: exists`, `if: steps.find_pr.outputs.found == 'true'`, env `GH_TOKEN: ${{ github.token }}`, `REPO`, `PR_NUMBER: ${{ steps.find_pr.outputs.pr-number }}`, `HEAD_SHA: ${{ steps.find_pr.outputs.head-sha }}`, `EXISTING_COMMENTS: ${{ inputs.stub-existing-comments }}`; `run: bash .claude-pipeline/scripts/check-review-exists.sh`.

From here every step's `if:` starts with `steps.find_pr.outputs.found == 'true' && steps.exists.outputs.exists == 'false'` (written below as **PROCEED**; spell it out in the YAML).

8. **Check human-merge lane** — `id: human_gate`, `if:` PROCEED, env `GH_TOKEN: ${{ github.token }}`, `REPO`, `ISSUE_NUMBER: ${{ steps.find_pr.outputs.issue-number }}`, `INPUT_AI_REVIEW_HUMAN_MERGE: ${{ inputs.ai-review-human-merge }}`, `ISSUE_LABELS: ${{ inputs.stub-issue-labels }}`; `run: bash .claude-pipeline/scripts/check-human-merge-gate.sh`.
9. **Check AI-merge lane** — same with `id: ai_gate`, `INPUT_AI_REVIEW_AI_MERGE: ${{ inputs.ai-review-ai-merge }}`, `check-ai-merge-gate.sh`.
10. **Resolve the lane** (human-merge wins, as in `agent-implement.yml`):

```yaml
      - name: Resolve the lane
        id: lane
        if: steps.find_pr.outputs.found == 'true' && steps.exists.outputs.exists == 'false'
        env:
          HUMAN: ${{ steps.human_gate.outputs.enabled }}
          AI: ${{ steps.ai_gate.outputs.enabled }}
        run: |
          lane=none
          if [[ "$AI" == true ]]; then lane=ai-merge; fi
          if [[ "$HUMAN" == true ]]; then lane=human-merge; fi
          printf 'lane=%s\n' "$lane" >> "$GITHUB_OUTPUT"
```

11. **Self-modification guard (ADR-002 — agent-workflow itself)** — `id: self_mod_guard`, `if: steps.lane.outputs.lane == 'ai-merge'`, env `REPO: ${{ github.repository }}`, `STUB: ${{ inputs.stub-review-verdict }}`; same rule as `agent-implement.yml`'s guard, in 3 lines:

```yaml
        run: |
          blocked=false
          if [[ -z "$STUB" && "$REPO" == 'freaxnx01/agent-workflow' ]]; then blocked=true; fi
          printf 'blocked=%s\n' "$blocked" >> "$GITHUB_OUTPUT"
```

12. **Install Claude Code CLI** — `id: install_cli`, `if:` PROCEED `&& inputs.stub-review-verdict == ''`, `run: bash .claude-pipeline/scripts/install-claude-cli.sh`.
13. **Run agent review** — `id: review`, `if:` PROCEED `&& inputs.stub-review-verdict == ''`:

```yaml
        env:
          # A3: the App identity when configured, so bridge sees a pipeline author.
          GH_TOKEN: ${{ steps.app_token.outputs.token || github.token }}
          REPO: ${{ github.repository }}
          PR_NUMBER: ${{ steps.find_pr.outputs.pr-number }}
          # The head this run just looked up, never one carried from an earlier run.
          HEAD_SHA: ${{ steps.find_pr.outputs.head-sha }}
          AGENT: claude
          AGENT_CMD: ${{ github.workspace }}/.claude-pipeline/scripts/lib/agent-cmd-claude.sh
          MODEL: ${{ inputs.review-model }}
          CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
        run: bash .claude-pipeline/scripts/review-pr.sh
```

14. **Stub agent review (test mode)** — `id: review_stub`, `if:` PROCEED `&& inputs.stub-review-verdict != ''`, env `VERDICT: ${{ inputs.stub-review-verdict }}`; writes `verdict=$VERDICT` and `reason=stubbed verdict for test mode` to `$GITHUB_OUTPUT` (2 printf lines).
15. **Resolve review verdict** — `id: verdict`, `if:` PROCEED, env `REAL`/`STUB` from the two steps; `run: printf 'value=%s\n' "${REAL:-$STUB}" >> "$GITHUB_OUTPUT"`.

**Job `gate_human_merge`:**

```yaml
  gate_human_merge:
    # ADR-020: the promotion decision, on its own runner, never an agent.
    name: Gate human merge — PR #${{ inputs.pr-number }}
    needs: review
    if: ${{ !cancelled() && needs.review.result == 'success' && needs.review.outputs.lane == 'human-merge' && needs.review.outputs.verdict != '' }}
    runs-on: ${{ fromJSON(inputs.gate-runner-labels != '' && inputs.gate-runner-labels || inputs.runner-labels) }}
    timeout-minutes: 15
    permissions:
      contents: read
      pull-requests: write
      issues: write
    outputs:
      merge-attempted: ${{ steps.verify_mock.outputs.merge-attempted }}
      ready-attempted: ${{ steps.verify_mock.outputs.ready-attempted }}
```

Steps: the same checkout / scripts checkout / mirror / **Wire gh mock (test mode)** as the review job, then:

- **Find the pipeline PR** — `id: find_pr`, identical to the review job's step 5 (re-found on this runner, #535).
- **Check verdict binding** — `id: binding`, `if: needs.review.outputs.verdict == 'approve'`, env `REVIEW_PR_NUMBER: ${{ needs.review.outputs.pr-number }}`, `CLAIMED_HEAD_SHA: ${{ needs.review.outputs.head-sha }}`, `GATE_FOUND`, `GATE_PR_NUMBER`, `GATE_HEAD_SHA` from this job's `find_pr`; `run: bash .claude-pipeline/scripts/check-verdict-binding.sh`.
- **Recheck plan coverage** — `id: coverage`, `continue-on-error: true`, `if: steps.binding.outputs.bound == 'true' && inputs.stub-review-verdict == ''`, env `REPO`, `ISSUE_NUMBER: ${{ needs.review.outputs.issue-number }}`, `PR_NUMBER: ${{ steps.find_pr.outputs.pr-number }}`, `GH_TOKEN: ${{ github.token }}`; `run: bash .claude-pipeline/scripts/plan-coverage-step.sh`.
- **Promote draft to ready (human-merge — no auto-merge)** — `if: steps.binding.outputs.bound == 'true' && steps.coverage.outputs.coverage != 'partial'`; the same two-command body as `agent-implement.yml`'s step of that name (`gh pr ready … || true`, then the "Reviewed ✓ — promoted to ready. Merge is yours." comment).
- **Mark issue blocked when review refuses** — `if: needs.review.outputs.verdict != 'approve' || steps.binding.outputs.bound != 'true' || steps.coverage.outputs.coverage == 'partial'`, env `GH_TOKEN: ${{ github.token }}`, `REPO`, `ISSUE_NUMBER: ${{ needs.review.outputs.issue-number }}`, `PR_NUMBER: ${{ needs.review.outputs.pr-number }}`, `FOUND: 'true'`, `VERDICT: ${{ needs.review.outputs.verdict }}`, `REVIEW_REASON: ${{ needs.review.outputs.reason }}`, `SELF_FIX_OUTCOME: skipped`, `BINDING_REASON: ${{ steps.binding.outputs.reason }}`, `PLAN_COVERAGE: ${{ steps.coverage.outputs.coverage == 'partial' && 'partial' || '' }}`, `MODE: human-merge`; `run: bash .claude-pipeline/scripts/post-auto-review-block.sh`.
- **Verify gh mock log (test mode)** — `id: verify_mock`, `if: inputs.stub-review-verdict != '' && always()`, `run: bash .claude-pipeline/scripts/verify-gh-mock-merge.sh`.

**Job `gate_ai_merge`:** same shape, `if:` with `lane == 'ai-merge'`, `permissions: contents: write, pull-requests: write, issues: write`, `env: PIPELINE_APP_ID: ${{ secrets.PIPELINE_APP_ID }}`, outputs `merge-attempted`, `ready-attempted`. Steps: App-token mint (copy), checkouts, mirror, wire mock, find PR, then copy from `ai_review_ai_merge_gate` in `agent-implement.yml` with these substitutions:

- **Check verdict binding** — `if: needs.review.outputs.self-mod-blocked != 'true' && needs.review.outputs.verdict == 'approve'`; env as in the human-merge gate.
- **Recheck plan coverage** — as in the human-merge gate, but `GH_TOKEN: ${{ steps.app_token.outputs.token || github.token }}`.
- No "Wait for required checks" step (it exists only for self-fix pushes).
- **Check merge envelope** — `if: steps.binding.outputs.bound == 'true' && (inputs.stub-review-verdict != '' || steps.coverage.outputs.coverage == 'complete')`; env copied verbatim from `agent-implement.yml`, with `PR_FILES: ${{ inputs.stub-pr-files }}` and every `stub-review-verdict` seam unchanged.
- **Promote draft to ready + enable auto-merge** — verbatim, with `HEAD_SHA: ${{ steps.find_pr.outputs.head-sha }}`.
- **Mark issue blocked when review or envelope refuses** — `if: needs.review.outputs.self-mod-blocked == 'true' || needs.review.outputs.verdict != 'approve' || steps.binding.outputs.bound != 'true' || (inputs.stub-review-verdict == '' && steps.coverage.outputs.coverage != 'complete') || steps.envelope.outputs.envelope != 'pass'`; env as `agent-implement.yml`'s step, with `ISSUE_NUMBER`/`PR_NUMBER`/`VERDICT`/`REVIEW_REASON` from `needs.review.outputs`, `FOUND: 'true'`, `SELF_FIX_OUTCOME: skipped`, `SELF_MOD_BLOCKED: ${{ needs.review.outputs.self-mod-blocked }}`, and no `SELF_FIX_ITERATIONS` / `SELF_FIX_MAX`.
- **Verify gh mock log (test mode)** — as above.

With lane `none`, neither gate runs: the review comment is the whole outcome (A8).

- [ ] **Step 3: Write `.github/workflows/agent-review.test.yml`**

```yaml
name: agent-review-test

# Layer-2 test for agent-review.yml (#739). Every scenario stubs the agent
# (stub-review-verdict) and the PR (stub-pr-json), so nothing reaches GitHub:
# tests/mocks/gh is on PATH in every job.

on:
  workflow_dispatch:
  pull_request:
    paths:
      - .github/workflows/agent-review.yml
      - .github/workflows/agent-review.test.yml
      - scripts/**
      - tests/**

# Must equal the union of agent-review.yml's job permissions (#34, #435);
# tests/run-script-tests.sh asserts it.
permissions:
  contents: write
  pull-requests: write
  issues: write

concurrency:
  group: agent-review-test-${{ github.ref }}
  cancel-in-progress: true

jobs:
  call-approve:
    name: Review-only — human-merge approve
    uses: ./.github/workflows/agent-review.yml
    with:
      pr-number: 9101
      local-scripts: true
      ai-review-human-merge: true
      stub-issue-labels: ai-review-human-merge
      stub-review-verdict: approve
      stub-pr-json: '{"number":9101,"state":"OPEN","isDraft":true,"isCrossRepository":false,"headRefOid":"0123456789abcdef0123456789abcdef01234567","headRefName":"stub-branch","author":{"login":"github-actions[bot]"},"body":"Closes #9100","closingIssuesReferences":[]}'
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: not-used-by-stub
```

Add four more callers on the same template:

| job | change from `call-approve` |
|---|---|
| `call-request-changes` | `stub-review-verdict: request_changes` |
| `call-refused-author` | author `"some-human"` |
| `call-refused-fork` | `"isCrossRepository":true` |
| `call-idempotent` | `stub-existing-comments` = `<!-- review-pr:0123456789abcdef0123456789abcdef01234567 -->` + newline + `<!-- ai-review: {"v":1,"verdict":"approve","head_sha":"0123456789abcdef0123456789abcdef01234567"} -->` (use a `\|` block scalar) |
| `call-ai-merge-approve` | `ai-review-ai-merge: true` instead of human-merge, `stub-issue-labels: ai-review-ai-merge`, `stub-pr-files: \|` with `src/foo.ts` and `tests/foo.test.ts` |

The body keyword (`Closes #9100`) is used instead of `closingIssuesReferences` so the fixture names no repository.

Assert jobs (`runs-on: ubuntu-latest`, `timeout-minutes: 5`, `permissions: contents: read`, values passed via `env:`, at most 5 lines of bash each):

| job | needs | asserts |
|---|---|---|
| `verify-approve` | `call-approve` | `lane == human-merge`, `verdict == approve`, `ready-attempted == true`, `merge-attempted == false` |
| `verify-request-changes` | `call-request-changes` | `verdict == request_changes`, `ready-attempted == false`, `merge-attempted == false` |
| `verify-refused-author` | `call-refused-author` | `found == false`, `refusal-reason` contains `allowlist`, `verdict == ''` |
| `verify-refused-fork` | `call-refused-fork` | `found == false`, `refusal-reason == 'PR is from a fork'`, `verdict == ''` |
| `verify-idempotent` | `call-idempotent` | `found == true`, `already-reviewed == true`, `verdict == ''`, `ready-attempted != true` |
| `verify-ai-merge-approve` | `call-ai-merge-approve` | `lane == ai-merge`, `merge-attempted == true` |

Example assert step:

```yaml
  verify-refused-fork:
    name: Assert a fork PR is refused before any review
    needs: call-refused-fork
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions:
      contents: read
    env:
      FOUND:   ${{ needs.call-refused-fork.outputs.found }}
      REASON:  ${{ needs.call-refused-fork.outputs.refusal-reason }}
      VERDICT: ${{ needs.call-refused-fork.outputs.verdict }}
    steps:
      - name: Assert refused, no verdict
        run: |
          [[ "$FOUND" == "false" ]] || { echo "::error::found=$FOUND (want false)"; exit 1; }
          [[ "$REASON" == "PR is from a fork" ]] || { echo "::error::reason=$REASON"; exit 1; }
          [[ -z "$VERDICT" ]] || { echo "::error::verdict=$VERDICT (want none — no review may run)"; exit 1; }
```

- [ ] **Step 4: Run the checks**

```bash
git add .github/workflows/agent-review.yml .github/workflows/agent-review.test.yml tests/run-script-tests.sh
actionlint .github/workflows/agent-review.yml .github/workflows/agent-review.test.yml
bash tests/run-all.sh
```

Expected: actionlint clean; Layer-1 PASS including the new permission section. If `act` is available, also run `act workflow_dispatch -W .github/workflows/agent-review.test.yml` and expect every `verify-*` job green; otherwise the PR's own `pull_request` run is the Layer-2 evidence.

- [ ] **Step 5: Commit**

```bash
git commit -m "feat(review): add the review-only agent-review workflow"
```

### Task 4: Consumer stub, dogfood stub, and docs

**Files:**

- Modify: `scripts/onboard-consumer.sh` (`build_review_yml`, emitted in both stub branches when a review lane is on)
- Create: `.github/workflows/review.yml` (this repo's dogfood stub)
- Modify: `docs/CONSUMER-SETUP.md` (new section)
- Test: `tests/run-onboard-stub-tests.sh`

**Interfaces:**

- Consumes: `agent-review.yml` inputs from Task 3.
- Produces: `build_review_yml` — echoes a stub that runs on `workflow_dispatch` with a required `pr-number` input and calls `$PIPELINE_REPO/.github/workflows/agent-review.yml@$REF`.

- [ ] **Step 1: Write the failing tests**

In `tests/run-onboard-stub-tests.sh`, add a `review_stub` helper next to `health_stub` (same extraction trick, with `AI_MERGE`/`HUMAN_MERGE` settable) and a section:

```bash
# review_stub [AI_MERGE] [HUMAN_MERGE] — echoes the generated agent-review.yml (#739).
review_stub() {
  # shellcheck disable=SC2034
  (
    REF='v2'
    PIPELINE_REPO='freaxnx01/agent-workflow'
    AI_MERGE="${1:-false}"
    HUMAN_MERGE="${2:-true}"
    # shellcheck disable=SC1090
    source <(sed -n '/^build_review_yml()/,/^}/p' "$SRC")
    build_review_yml
  )
}

section "review stub — review-only re-run of an existing PR (#739)"

review="$(review_stub false true)"
assert_contains 'uses: freaxnx01/agent-workflow/.github/workflows/agent-review.yml@v2' \
  "$review" "calls the review workflow at the pinned ref"
assert_contains 'workflow_dispatch:' "$review" "runs on a manual dispatch"
assert_contains 'pr-number:' "$review" "takes the PR number as input"
assert_contains 'pr-number: ${{ inputs.pr-number }}' "$review" "passes the PR number through"
assert_contains 'ai-review-human-merge: true' "$review" "mirrors the human-merge lane"
assert_not_contains 'ai-review-ai-merge: true' "$review" "no ai-merge lane unless asked"
assert_contains 'pipeline-ref: v2' "$review" "scripts come from the same ref"
assert_contains 'CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}' "$review" "forwards the review token"
assert_contains 'PIPELINE_APP_ID: ${{ secrets.PIPELINE_APP_ID }}' "$review" "forwards the App id (A3)"
assert_contains $'permissions:\n  contents: write\n  pull-requests: write\n  issues: write' \
  "$review" "grants the union of the callee's job permissions"
review="$(review_stub true false)"
assert_contains 'ai-review-ai-merge: true' "$review" "mirrors the ai-merge lane"
```

This file's `assert_contains` / `assert_not_contains` take the needle first. Run: `bash tests/run-onboard-stub-tests.sh` — Expected: FAIL (`build_review_yml` missing).

- [ ] **Step 2: Implement `build_review_yml`**

In `scripts/onboard-consumer.sh`, after `build_chain_yml`:

```bash
# The review-only re-run (#739): reviews an existing pipeline PR's current head
# again, as the pipeline identity, without re-implementing. Only useful with a
# review lane, so it is emitted only when one is on.
build_review_yml() {
  local lanes=''
  [[ "$AI_MERGE" == true ]] && lanes+=$'\n      ai-review-ai-merge: true'
  [[ "$HUMAN_MERGE" == true ]] && lanes+=$'\n      ai-review-human-merge: true'
  cat <<YAML
name: Agent review
on:
  workflow_dispatch:
    inputs:
      pr-number:
        description: Pipeline PR to review again (its current head)
        required: true
        type: number

permissions:            # the union of agent-review.yml's job permissions;
  contents: write       # less fails the run at startup_failure
  pull-requests: write
  issues: write

jobs:
  review:
    uses: $PIPELINE_REPO/.github/workflows/agent-review.yml@$REF
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: \${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
      PIPELINE_APP_ID: \${{ secrets.PIPELINE_APP_ID }}
      PIPELINE_APP_PRIVATE_KEY: \${{ secrets.PIPELINE_APP_PRIVATE_KEY }}
    with:
      pr-number: \${{ inputs.pr-number }}
      pipeline-ref: $REF$lanes
YAML
}
```

In both stub branches (direct-to-main and PR), after the `CHAIN` block, add:

```bash
  if [[ "$AI_MERGE" == true || "$HUMAN_MERGE" == true ]]; then
    build_review_yml | put_file ".github/workflows/agent-review.yml" \
      "ci(agent-workflow): add review-only re-run stub"
  fi
```

Document the new file in the script header's step-5 list.

- [ ] **Step 3: Write the dogfood stub `.github/workflows/review.yml`**

```yaml
# Review-only re-run (#739) for this repo's own pipeline PRs:
#   gh workflow run review.yml -f pr-number=N
# Same lane and allowlist as agent.yml; local-scripts as in agent.yml.
name: Agent review

on:
  workflow_dispatch:
    inputs:
      pr-number:
        description: Pipeline PR to review again (its current head)
        required: true
        type: number

permissions:
  contents: write
  pull-requests: write
  issues: write

jobs:
  review:
    uses: ./.github/workflows/agent-review.yml
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
      PIPELINE_APP_ID: ${{ secrets.PIPELINE_APP_ID }}
      PIPELINE_APP_PRIVATE_KEY: ${{ secrets.PIPELINE_APP_PRIVATE_KEY }}
    with:
      pr-number: ${{ inputs.pr-number }}
      local-scripts: true
      ai-review-human-merge: true
      pipeline-author-allowlist: freaxnx01-pipeline[bot]
```

- [ ] **Step 4: Document it in `docs/CONSUMER-SETUP.md`**

Add a section `## 2b. Re-running the AI review on an existing PR` after section 2's last subsection (`### Kill switches`). Content: when to use it (implement run failed after opening the PR, a human pushed to the pipeline branch, a stale or `review_failed` verdict); the stub from Step 2 as a copy-paste block (with `ai-review-human-merge: true` as the example lane and a note to mirror the lane inputs and `pipeline-author-allowlist` of the repo's `agent.yml`); the trigger `gh workflow run agent-review.yml -f pr-number=N`; what it refuses (forks, closed or ready PRs, authors outside the allowlist, PRs that do not close exactly one issue) and that the refusal is an `::error::` annotation on a green run; that a second dispatch for an already-reviewed head posts nothing; that it never self-fixes; and a pointer to "Release ordering matters" — the stub needs a `pipeline-ref` whose release contains `agent-review.yml`.

- [ ] **Step 5: Run the checks**

```bash
git add scripts/onboard-consumer.sh .github/workflows/review.yml docs/CONSUMER-SETUP.md tests/run-onboard-stub-tests.sh
bash tests/run-all.sh
actionlint .github/workflows/review.yml
shellcheck -x -e SC1091 scripts/onboard-consumer.sh
pre-commit run --files docs/CONSUMER-SETUP.md .github/workflows/review.yml
```

Expected: all PASS.

- [ ] **Step 6: Commit**

```bash
git commit -m "feat(review): add the consumer stub and docs for the review-only run"
```
