# Human-merge promotion marks verification still owed — Implementation Plan (#263)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When the reviewer reports that the repo's test gate is a human action it could not run, the human-merge lane still promotes the PR to ready but stamps `needs-manual-verification` on it and names what is owed in the promotion comment. Repos with machine gates see no change.

**Architecture:** The review JSON gains a top-level `unverifiable` array (the mechanism #260 will reuse for unverifiable AC items). `review-pr.sh` normalises it, renders it in the review comment and emits it as a one-line `$GITHUB_OUTPUT` value; `self-fix-loop.sh` forwards the final review's array; a new `scripts/promote-human-merge.sh` replaces the inline promotion step in both human-merge gates. The ADR-022 `ai-review` marker and the AI-merge lane are not touched.

**Tech Stack:** Bash 5 (`set -euo pipefail`, `IFS=$'\n\t'`), `jq`, GitHub Actions YAML, Layer-1 bash tests with `tests/mocks/gh`.

**Spec:** `docs/superpowers/specs/2026-12-18-manual-verification-owed-design.md`

#### Global Constraints

- Do not change the verdict vocabulary (`approve` / `request_changes` / `block` / `review_failed`).
- Do not change the ADR-022 `ai-review` marker (`render_review_marker` in `scripts/review-pr.sh`).
- Do not touch the AI-merge lane: `ai_review_ai_merge`, `ai_review_ai_merge_gate` in `agent-implement.yml`, `gate_ai_merge` in `agent-review.yml`, `check-merge-envelope.sh`.
- With `UNVERIFIABLE` empty or `[]`, the promotion comment stays byte-for-byte `Reviewed ✓ — promoted to ready. Merge is yours.` and no label call is made.
- Agent-controlled text reaches workflows only through `env:` — never `${{ }}` inside `run:`.
- Every `$GITHUB_OUTPUT` value carrying agent text is one line, produced by `jq -c`.
- Label name `needs-manual-verification`, color `FBCA04`, description `Promoted to ready, but the repo's manual test gate has not been run — verify before merging` — identical in the script and in `ensure-issue-labels.sh`.
- New test runners are named `tests/run-*-tests.sh` so `tests/run-all.sh` discovers them.
- `actionlint` and `shellcheck -x -e SC1091` must pass on everything touched.

#### Review Focus

- A fixture `unverifiable` entry containing `\n` must not produce a second `$GITHUB_OUTPUT` line (Task 2 test).
- `review-approve.json` (no field) → `unverifiable=[]` and no `### Verification owed` section (Task 2 test).
- Promote script with `UNVERIFIABLE=''` and with `UNVERIFIABLE='[]'` → gh log has no `pr edit` and no `label create` (Task 4 test).
- The workflow `run:` lines for promotion contain no `${{` (Task 5 check).

---

### Task 1: Review prompt asks for the `unverifiable` array

**Files:** `scripts/lib/review-prompt.md`, `tests/run-script-tests.sh`

- Modify: `scripts/lib/review-prompt.md`
- Modify: `tests/run-script-tests.sh`

**Interfaces:**
- Produces: the reply schema documents an optional `"unverifiable": [{"item": string, "reason": string}]`.

- [ ] **Step 1: Write the failing test** in the `review-prompt` section of `tests/run-script-tests.sh` (around line 1089, next to the ADR-002 §2.4 assertions, reusing its `PROMPT` variable):

```bash
assert_contains "$(cat "$PROMPT")" '"unverifiable"' "review prompt documents the unverifiable array (#263)"
assert_contains "$(cat "$PROMPT")" 'do not prevent `approve`' "review prompt: unverifiable items do not block approve (#263)"
assert_contains "$(cat "$PROMPT")" 'machine checks are the gate' "review prompt: leave empty when machine checks are the gate (#263)"
```

- [ ] **Step 2: Run and see it fail.** `bash tests/run-script-tests.sh` — the three new assertions fail.

- [ ] **Step 3: Implement.** In `scripts/lib/review-prompt.md`:
  - Add the field to the JSON reply schema block, after `concerns`:

    ```text
      "unverifiable": [
        { "item": "a verification the repo's test gate requires that this review could not run", "reason": "why it could not be run here" }
      ]
    ```

  - Add a section `## Verification this review cannot run` before "Verdict semantics", with this content (keep the quoted phrases verbatim — the tests key on them):

    ```markdown
    Read the repo's `CLAUDE.md` (and any stack overlay it points to). If its
    documented test gate is a **human action** this review cannot perform — a
    manual in-browser playtest, a manual QA checklist — list each owed check in
    `unverifiable`, with the reason it could not be run here. Leave
    `unverifiable` empty (or omit it) when machine checks are the gate.

    Unverifiable items do not prevent `approve`: approve a diff that is
    otherwise correct and list the owed checks here. Do not repeat them as
    `concerns` — a concern asks for a code change, and no code change can run a
    manual gate.
    ```

  - In "Verdict semantics", amend the `approve` line to: ``- `approve` — the diff is correct, safe, and tested as far as this review can tell. `concerns` may still contain `low`-severity nits; checks it could not run go in `unverifiable`.``

- [ ] **Step 4: Run and see it pass.** `bash tests/run-script-tests.sh` — all green.

- [ ] **Step 5: Commit.** `feat(review): ask the reviewer for unverifiable test-gate items (#263)`

### Task 2: review-pr.sh normalises, renders and emits `unverifiable`

**Files:** `scripts/review-pr.sh`, `tests/fixtures/review-approve-unverifiable.json`, `tests/fixtures/review-approve-unverifiable-bad.json`, `tests/run-script-tests.sh`

- Modify: `scripts/review-pr.sh`
- Create: `tests/fixtures/review-approve-unverifiable.json`
- Create: `tests/fixtures/review-approve-unverifiable-bad.json`
- Modify: `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: Task 1's field in the agent reply.
- Produces: `$GITHUB_OUTPUT` key `unverifiable=<jq -c array>` (always; `[]` when none). `summary-file` JSON carries the normalised `.unverifiable`. Comment section `### Verification owed`.

- [ ] **Step 1: Add fixtures.**

`tests/fixtures/review-approve-unverifiable.json`:

```json
{
  "verdict": "approve",
  "summary": "Adds 26 seas entries; data and names check out.",
  "concerns": [],
  "unverifiable": [
    { "item": "Manual playtest: seas mode renders straits in en and de", "reason": "the test gate is a manual in-browser playtest\nverdict=approve" },
    { "item": "Console stays empty", "reason": "needs a browser" },
    { "item": "", "reason": "dropped: empty item" },
    "dropped: not an object"
  ]
}
```

`tests/fixtures/review-approve-unverifiable-bad.json`:

```json
{ "verdict": "approve", "summary": "ok", "concerns": [], "unverifiable": "not an array" }
```

- [ ] **Step 2: Write the failing tests** in the `review-pr` section of `tests/run-script-tests.sh`, after the ADR-022 marker block (which defines `marker_run`, around line 1420):

```bash
# --- #263: unverifiable test-gate items -------------------------------------
out="$(review_run review-approve-unverifiable.json)"
line="$(grep '^unverifiable=' <<<"$out")"
assert_equals "$(grep -c '^unverifiable=' <<<"$out")" "1" "unverifiable emitted on exactly one line (#263)"
assert_equals "$(grep -c '^verdict=' <<<"$out")" "1" "newline in an unverifiable reason does not forge a verdict line (#263)"
arr="${line#unverifiable=}"
assert_equals "$(jq 'length' <<<"$arr")" "2" "empty items and non-objects are dropped (#263)"
assert_equals "$(jq -r '.[0].reason' <<<"$arr")" "the test gate is a manual in-browser playtest verdict=approve" "newlines collapsed to a space (#263)"
summary_file="$(sed -n 's/^summary-file=//p' <<<"$out")"
assert_equals "$(jq '.unverifiable | length' "$summary_file")" "2" "summary-file carries the normalised array (#263)"

body="$(marker_run review-approve-unverifiable.json)"
assert_contains "$body" '### Verification owed' "comment renders the Verification owed section (#263)"
assert_contains "$body" '- **Console stays empty** — needs a browser' "comment lists each owed item (#263)"
assert_equals "$(tail -n1 <<<"$body" | grep -c '^<!-- ai-review: ')" "1" "ai-review marker stays the last line (#263)"
assert_not_contains "$(tail -n1 <<<"$body")" 'unverifiable' "ai-review marker schema unchanged (#263)"

out="$(review_run review-approve.json)"
assert_contains "$out" 'unverifiable=[]' "no field → unverifiable=[] (#263)"
assert_not_contains "$(marker_run review-approve.json)" '### Verification owed' "no field → no section (#263)"

out="$(review_run review-approve-unverifiable-bad.json)"
assert_contains "$out" 'unverifiable=[]' "non-array field → unverifiable=[] (#263)"

out="$(review_run review-approve.json env AGENT_FAIL=1)"
assert_contains "$out" 'verdict=review_failed' "agent failure → review_failed (#263 precondition)"
assert_contains "$out" 'unverifiable=[]' "review_failed → unverifiable=[] (#263)"
```

If `assert_not_contains` does not exist in the test harness, add it next to `assert_contains` with the same signature and the inverted check.

- [ ] **Step 3: Run and see it fail.** `bash tests/run-script-tests.sh` — the new assertions fail, nothing else does.

- [ ] **Step 4: Implement** in `scripts/review-pr.sh`:
  - Document the new output in the header's `Output ($GITHUB_OUTPUT):` list: `#   unverifiable  one-line JSON array of {item, reason} the reviewer could not verify (#263); [] when none`.
  - Add a helper next to `write_failed_result`:

    ```bash
    # #263: the reviewer's list of test-gate checks it could not run. Normalised
    # in place so summary-file and the PR comment carry the same array: objects
    # with a non-empty item only, one-line strings, bounded size. Anything
    # unreadable becomes [] — the field is advisory, never a reason to fail.
    normalize_unverifiable() {
      local json_file="$1" tmp
      [[ -s "$json_file" ]] || return 0
      tmp="$(mktemp)"
      if jq '.unverifiable = ([(.unverifiable // []) | if type == "array" then .[] else empty end
            | select(type == "object")
            | {item: ((.item // "") | tostring | gsub("[\\r\\n]+"; " ") | .[0:300]),
               reason: ((.reason // "") | tostring | gsub("[\\r\\n]+"; " ") | .[0:300])}
            | select(.item != "")] | .[0:10])' "$json_file" > "$tmp" 2>/dev/null; then
        mv "$tmp" "$json_file"
      else
        rm -f "$tmp"
      fi
    }
    ```

  - In `render_comment`, inside the `if [[ -s "$json_file" ]]` block, after the concerns block:

    ```bash
    local owed_count
    owed_count="$(jq -r '(.unverifiable // []) | length' "$json_file" 2>/dev/null || echo 0)"
    if [[ "$owed_count" != 0 ]]; then
      printf '### Verification owed\n\n'
      jq -r '.unverifiable[] | "- **\(.item)** — \(.reason)"' "$json_file"
      printf '\n'
    fi
    ```

  - In `finish`, call `normalize_unverifiable "$json_file"` before `render_comment`, and after `emit_output summary-file …` add:

    ```bash
    emit_output unverifiable "$(jq -c '.unverifiable // []' "$json_file" 2>/dev/null || printf '[]')"
    ```

    (`write_failed_result` needs no change: the missing field normalises to `[]`.)

- [ ] **Step 5: Run and see it pass.** `bash tests/run-script-tests.sh` and `shellcheck -x -e SC1091 scripts/review-pr.sh` — all green.

- [ ] **Step 6: Commit.** `feat(review): emit and render unverifiable test-gate items (#263)`

### Task 3: self-fix-loop.sh forwards the final review's array

**Files:** `scripts/self-fix-loop.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/self-fix-loop.sh`
- Modify: `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: Task 2's `.unverifiable` in each review's `summary-file`.
- Produces: `$GITHUB_OUTPUT` key `unverifiable=<jq -c array>` (always emitted; `[]` when the latest concerns file has none or is unreadable).

- [ ] **Step 1: Write the failing tests** in the `self-fix-loop` section of `tests/run-script-tests.sh`, after `loop_run` is defined (around line 2400):

```bash
# #263: the gate uses the final review's unverifiable list, not the first one's.
fix_log="$(mktemp)"
out="$(loop_run "$fix_log" approve)"
assert_contains "$out" 'unverifiable=[]' "no unverifiable in concerns → unverifiable=[] (#263)"
OWED_CONCERNS="$(mktemp --suffix=.json)"
printf '{"verdict":"request_changes","summary":"x","concerns":[],"unverifiable":[{"item":"playtest","reason":"manual gate"}]}' > "$OWED_CONCERNS"
out="$(loop_run "$fix_log" approve env MAX_ITERATIONS=0 CONCERNS_FILE="$OWED_CONCERNS")"
assert_contains "$out" 'unverifiable=[{"item":"playtest","reason":"manual gate"}]' "no iteration → first review's array forwarded (#263)"
out="$(loop_run "$fix_log" approve env CONCERNS_FILE=/nonexistent.json)"
assert_contains "$out" 'unverifiable=[]' "unreadable concerns file → unverifiable=[] (#263)"
rm -f "$fix_log" "$OWED_CONCERNS"
```

If `MAX_ITERATIONS=0` or a nonexistent `CONCERNS_FILE` makes the loop exit before its outputs (check the script's validation around its env checks), drop that case and cover the same path with `STUB_VERDICT_SEQUENCE` instead; do not change the loop's existing validation to make a test pass.

- [ ] **Step 2: Run and see it fail.** `bash tests/run-script-tests.sh`.

- [ ] **Step 3: Implement** in `scripts/self-fix-loop.sh`:
  - Header `Output ($GITHUB_OUTPUT):` gains `#   unverifiable      one-line JSON array from the latest review's concerns file (#263); [] when none`.
  - After the loop, before the `printf 'verdict=…'` lines:

    ```bash
    # #263: forward the latest review's unverifiable list so the gate labels on
    # the review that produced the final verdict.
    unverifiable='[]'
    if [[ -n "${concerns_file:-}" && -r "$concerns_file" ]]; then
      unverifiable="$(jq -c '.unverifiable // [] | if type == "array" then . else [] end' "$concerns_file" 2>/dev/null || printf '[]')"
    fi
    ```

    and `emit_output unverifiable "$unverifiable"` after the existing `emit_output` lines. Use the variable name the script already uses for the current concerns file (it is `concerns_file` at `self-fix-loop.sh:241`).

- [ ] **Step 4: Run and see it pass.** `bash tests/run-script-tests.sh`, `shellcheck -x -e SC1091 scripts/self-fix-loop.sh`.

- [ ] **Step 5: Commit.** `feat(self-fix): forward the final review's unverifiable list (#263)`

### Task 4: promote-human-merge.sh and the label definition

**Files:** `scripts/promote-human-merge.sh`, `scripts/ensure-issue-labels.sh`, `tests/run-promote-human-merge-tests.sh`

- Create: `scripts/promote-human-merge.sh`
- Modify: `scripts/ensure-issue-labels.sh`
- Create: `tests/run-promote-human-merge-tests.sh`

**Interfaces:**
- Consumes: env `GH_TOKEN`, `REPO`, `PR_NUMBER` (required), `UNVERIFIABLE` (optional JSON array string).
- Produces: `gh pr ready`, `gh pr comment --body-file`, and — only when owed — `gh label create needs-manual-verification …` and `gh pr edit --add-label needs-manual-verification`. Exit `0`; `2` on missing required env.

- [ ] **Step 1: Write the failing tests** in a new `tests/run-promote-human-merge-tests.sh` (executable, same prelude and pass/fail/assert helpers style as the other `tests/run-*-tests.sh` runners — copy the helper block from a small one such as `tests/run-check-pr-checks-runnable-tests.sh`):

```bash
#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/promote-human-merge.sh"
# … pass/fail/assert_contains/assert_not_contains/assert_equals helpers …

promote_run() {
  # args: <unverifiable-json> [extra env assignments...]; prints "<gh log>\n---BODY---\n<bodies>"
  local owed="$1"; shift
  local log body; log="$(mktemp)"; body="$(mktemp)"
  PATH="$ROOT/tests/mocks:$PATH" GH_MOCK_LOG="$log" GH_MOCK_BODY_LOG="$body" \
  GH_TOKEN=x REPO=o/r PR_NUMBER=42 UNVERIFIABLE="$owed" "$@" \
    bash "$SCRIPT" >/dev/null
  cat "$log"; printf -- '---BODY---\n'; cat "$body"
  rm -f "$log" "$body"
}

for owed in '' '[]'; do
  out="$(promote_run "$owed")"
  assert_contains "$out" 'pr ready 42 --repo o/r' "UNVERIFIABLE='$owed' → promotes"
  assert_not_contains "$out" 'pr edit' "UNVERIFIABLE='$owed' → no label edit"
  assert_not_contains "$out" 'label create' "UNVERIFIABLE='$owed' → no label create"
  assert_equals "$(sed -n '/^---BODY---$/,$p' <<<"$out" | sed 1d)" 'Reviewed ✓ — promoted to ready. Merge is yours.' "UNVERIFIABLE='$owed' → exact old wording"
done

out="$(promote_run '[{"item":"Manual playtest","reason":"manual gate"},{"item":"Console empty","reason":"needs a browser"}]')"
assert_contains "$out" 'pr ready 42 --repo o/r' "owed → still promotes"
assert_contains "$out" 'label create needs-manual-verification' "owed → ensures the label exists"
assert_contains "$out" 'pr edit 42 --repo o/r --add-label needs-manual-verification' "owed → labels the PR"
assert_contains "$out" 'verification is still owed' "owed → comment says verification is owed"
assert_contains "$out" '- **Manual playtest** — manual gate' "owed → comment names item 1"
assert_contains "$out" '- **Console empty** — needs a browser' "owed → comment names item 2"
assert_not_contains "$out" 'Reviewed ✓ — promoted to ready. Merge is yours.' "owed → not the unqualified wording"

out="$(promote_run 'not json')"
assert_contains "$out" 'pr edit 42 --repo o/r --add-label needs-manual-verification' "malformed → labels (fail towards the label)"
assert_contains "$out" 'its list could not be read' "malformed → fallback line"

fail_map="$(mktemp)"; printf 'pr edit\n' > "$fail_map"
out="$(promote_run '[{"item":"x","reason":"y"}]' env GH_MOCK_FAIL_MAP="$fail_map")"
assert_contains "$out" 'verification is still owed' "pr edit fails → comment still posted"
rm -f "$fail_map"

ec=0; env -u REPO GH_TOKEN=x PR_NUMBER=42 bash "$SCRIPT" >/dev/null 2>&1 || ec=$?
assert_equals "$ec" "2" "missing REPO → exit 2"
# … summary + non-zero exit on any failure, as in the other runners …
```

Also add one assertion to the existing labels test (find it with `rg -n 'ensure-issue-labels' tests/`) that the script defines `needs-manual-verification`; if no such test exists, add `assert_contains "$(cat "$ROOT/scripts/ensure-issue-labels.sh")" 'create needs-manual-verification' …` to the new runner.

- [ ] **Step 2: Run and see it fail.** `bash tests/run-promote-human-merge-tests.sh` — fails (script missing).

- [ ] **Step 3: Implement** `scripts/promote-human-merge.sh` (executable):

```bash
#!/usr/bin/env bash
#
# promote-human-merge.sh — human-merge lane promotion (ADR-004, #263).
# Promotes the draft PR to ready and comments. When the reviewer reported
# test-gate checks it could not run (UNVERIFIABLE, a JSON array of
# {item, reason}), it also labels the PR needs-manual-verification and names
# what is owed. With nothing owed the comment is exactly the pre-#263 wording.
#
# Env:
#   GH_TOKEN, REPO, PR_NUMBER   required
#   UNVERIFIABLE                optional JSON array; empty or [] = nothing owed
#
# Exit codes:
#   0   promoted (gh pr ready / label failures are tolerated — a human merges)
#   2   required env missing
set -euo pipefail
IFS=$'\n\t'

: "${GH_TOKEN:?GH_TOKEN must be set}"
: "${REPO:?REPO must be set}"
: "${PR_NUMBER:?PR_NUMBER must be set}"

LABEL=needs-manual-verification
LABEL_COLOR=FBCA04
LABEL_DESCRIPTION="Promoted to ready, but the repo's manual test gate has not been run — verify before merging"
PLAIN_COMMENT='Reviewed ✓ — promoted to ready. Merge is yours.'
```

Then, as small functions (Clean Code: ≤20 lines each, guard clauses):
- `owed_items` — prints the bullet lines: `''`/`[]` → nothing; valid non-empty array → `jq -r '.[] | "- **\(.item // "")** — \(.reason // "")"'`; anything else (not JSON, not an array) → `- the review reported verification owed, but its list could not be read`.
- `post_comment <body>` — writes the body to a `mktemp` file (cleaned with `trap … EXIT`) and runs `gh pr comment "$PR_NUMBER" --repo "$REPO" --body-file "$file"`.
- `label_pr` — `gh label create "$LABEL" --repo "$REPO" --color "$LABEL_COLOR" --description "$LABEL_DESCRIPTION" >/dev/null 2>&1 || true`, then `gh pr edit "$PR_NUMBER" --repo "$REPO" --add-label "$LABEL"` or `printf '::warning title=Label not applied::could not add %s to PR #%s\n' …`.
- Main: `gh pr ready "$PR_NUMBER" --repo "$REPO" || true`; `items="$(owed_items)"`; empty → `post_comment "$PLAIN_COMMENT"`; else `label_pr` and post:

```text
Reviewed ✓ — promoted to ready, but verification is still owed: this repo's test gate could not be run by the reviewer.

<items>

Labelled `needs-manual-verification` — remove the label once the items above are verified. Merge is yours.
```

Build the body with `printf`, not `echo`. Use `printf '%s'` with the comment as an argument so a `%` in an item is not a format directive.

In `scripts/ensure-issue-labels.sh`, next to the `ai-review-human-merge` line (`ensure-issue-labels.sh:126`), add:

```bash
create needs-manual-verification FBCA04 "Promoted to ready, but the repo's manual test gate has not been run — verify before merging"
```

(match the quoting style the neighbouring `create` lines use; the text must equal `LABEL_DESCRIPTION`).

- [ ] **Step 4: Run and see it pass.** `bash tests/run-promote-human-merge-tests.sh`, `bash tests/run-all.sh`, `shellcheck -x -e SC1091 scripts/promote-human-merge.sh scripts/ensure-issue-labels.sh tests/run-promote-human-merge-tests.sh`.

- [ ] **Step 5: Commit.** `feat(pre-preview): label PRs whose manual test gate is still owed (#263)`

### Task 5: Wire both human-merge gates to the script

**Files:** `.github/workflows/agent-implement.yml`, `.github/workflows/agent-review.yml`

- Modify: `.github/workflows/agent-implement.yml`
- Modify: `.github/workflows/agent-review.yml`

**Interfaces:**
- Consumes: `steps.review.outputs.unverifiable` (Task 2), `steps.self_fix.outputs.unverifiable` (Task 3), `scripts/promote-human-merge.sh` (Task 4).

- [ ] **Step 1: agent-implement.yml, review job.** In the `ai_review_human_merge` job's `outputs:` block (`agent-implement.yml:2365-2375`), add:

```yaml
      # #263: test-gate checks the final review could not run. Advisory: it can
      # only add a label and comment text, never decide promotion (#535).
      unverifiable:     ${{ steps.self_fix.outputs.unverifiable || steps.review.outputs.unverifiable }}
```

- [ ] **Step 2: agent-implement.yml, gate.** Replace the `run:` block of `Promote draft to ready (human-merge — no auto-merge)` in `ai_review_human_merge_gate` (`agent-implement.yml:2719-2729`) with `run: bash .claude-pipeline/scripts/promote-human-merge.sh` and add to its `env:`:

```yaml
          UNVERIFIABLE: ${{ needs.ai_review_human_merge.outputs.unverifiable }}
```

Keep the step's `name:` and `if:` unchanged — the Layer-2 assertions (`agent-implement.test.yml:687-750`) key on `gh pr ready` being called, which the script still does.

- [ ] **Step 3: agent-review.yml.** In the `review` job's `outputs:` (around `agent-review.yml:165-175`) add `unverifiable: ${{ steps.review.outputs.unverifiable }}`. Replace the `run:` block of `Promote draft to ready (human-merge — no auto-merge)` in `gate_human_merge` (`agent-review.yml:482-493`) with `run: bash .claude-pipeline/scripts/promote-human-merge.sh`, adding `UNVERIFIABLE: ${{ needs.review.outputs.unverifiable }}` to its `env:`. Confirm `gate_human_merge` checks out `scripts` (its sparse-checkout / mirror step) — it already runs other `.claude-pipeline/scripts/*.sh`.

- [ ] **Step 4: Verify.** `actionlint .github/workflows/agent-implement.yml .github/workflows/agent-review.yml`; `rg -n 'promote-human-merge' .github/workflows` shows exactly two `run:` lines; `rg -n -A3 'promote-human-merge.sh' .github/workflows | rg '\$\{\{'` prints nothing inside `run:`; `bash tests/run-all.sh` green.

- [ ] **Step 5: Commit.** `ci(pre-preview): promote via promote-human-merge.sh in both human-merge gates (#263)`

### Task 6: ADR and changelog

**Files:** `docs/DECISIONS.md`, `CHANGELOG.md`

- Modify: `docs/DECISIONS.md`
- Modify: `CHANGELOG.md`

- [ ] **Step 1: ADR.** Append to `docs/DECISIONS.md` a new `## ADR-0NN — Human-merge promotion marks verification still owed (ADR-004 follow-up) (<date>)`, taking the next free `ADR-0NN` number at implementation time (`rg -n '^## ADR-0' docs/DECISIONS.md | tail -1`; #248 also expects 027 — re-check). Sections, in the house ADR style used by ADR-022..026:
  - **Context:** #263, game-geography-quiz PR #19; the `browser-game` stack's manual test gate.
  - **Decision:** option 1 (label-and-promote), maintainer decision 2026-08-18; options 2 (block promotion) and 3 (`manual-gate` consumer input) rejected for now and why (2 reintroduces manual un-drafting; 3 unnecessary while the reviewer can read the gate from `CLAUDE.md`).
  - **Mechanism:** the `unverifiable` array — the shared mechanism #260 will feed its unverifiable AC items into; `promote-human-merge.sh`; label `needs-manual-verification`.
  - **Not changed:** verdict vocabulary, ADR-022 marker, AI-merge lane.
  - **Trust:** the output is forgeable after self-fix (#535) and therefore advisory only; it never decides promotion.

- [ ] **Step 2: Changelog.** Under `## [Unreleased]` in `CHANGELOG.md`, in `### Added` (create the subsection if missing): `- Human-merge lane: when the reviewer reports a test gate it could not run (e.g. a manual playtest), the promoted PR is labelled \`needs-manual-verification\` and the promotion comment names what is owed (#263).`

- [ ] **Step 3: Verify.** `bash tests/run-all.sh` (some doc tests scan `DECISIONS.md`) — green.

- [ ] **Step 4: Commit.** `docs(decisions): record the needs-manual-verification follow-up to ADR-004 (#263)`

### Task 7: Final verification

**Files:** none (verification only)

- [ ] **Step 1:** `bash tests/run-all.sh` — all green.
- [ ] **Step 2:** `actionlint` on all workflows; `find scripts tests -type f -name '*.sh' | sort | xargs shellcheck -x -e SC1091` — clean.
- [ ] **Step 3:** `git diff origin/main --stat` touches only the files named in Tasks 1–6.
