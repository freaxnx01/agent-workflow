# Human-merge promotion marks verification still owed (#263) — design

**Issue:** #263 · **Related:** #260 (AC-aware review — shares the "unverifiable" mechanism), ADR-004 (pre-preview), ADR-020 (#535, gate on its own runner), ADR-022 (ai-review marker)

## Problem

The human-merge lane (pre-preview, ADR-004) promotes a draft PR to ready on an
`approve` verdict and comments `Reviewed ✓ — promoted to ready. Merge is yours.`
(`.github/workflows/agent-implement.yml:2724-2729`, and the identical step in
`.github/workflows/agent-review.yml:488-493`).

In a repo whose test gate is a **human action** — the `browser-game` stack's
documented manual playtest — the reviewer can see that the gate was never run,
but the only place it can say so is a `low` concern in prose. Nothing in the PR's
*state* distinguishes "reviewed and verified" from "reviewed, verification still
owed" (observed: game-geography-quiz PR #19).

## Decision (maintainer, 2026-08-18)

Option 1, **label-and-promote**: on an `approve` where the reviewer reports an
unrunnable test gate, stamp `needs-manual-verification` on the PR and name what is
owed in the promotion comment; still promote. Share the "unverifiable" mechanism
with #260 instead of inventing a second one.

## Design

### 1. Review output: a top-level `unverifiable` array

`scripts/lib/review-prompt.md` gains one optional field in the reply object:

```json
{
  "verdict": "approve",
  "summary": "…",
  "concerns": [],
  "unverifiable": [
    { "item": "Manual playtest: seas mode renders straits in en/de", "reason": "the repo's test gate is a manual in-browser playtest (CLAUDE.md), which this review cannot run" }
  ]
}
```

- It is **not** a severity and **not** a verdict — the verdict vocabulary stays
  `approve` / `request_changes` / `block` (issue: *Do NOT touch*).
- The prompt tells the reviewer: list an item only when the repo's documented
  test gate (its `CLAUDE.md` / stack overlay) is a human action this review cannot
  perform; leave it empty or absent when machine checks are the gate.
- The prompt says explicitly that unverifiable items **do not prevent `approve`**
  and must not be duplicated as concerns. Otherwise the reviewer returns
  `request_changes` and self-fix loops on work no agent can do.
- The name and shape are chosen for #260: its AC items the reviewer cannot
  verify from the diff go into the **same array** with the same `{item, reason}`
  shape. #260 itself (loading the linked issue) is out of scope here.

### 2. `scripts/review-pr.sh` normalises, renders and emits it

- After a usable reply, normalise `.unverifiable` in `review-result.json`: keep
  only objects with a non-empty `item`; coerce `item`/`reason` to strings,
  collapse `\r`/`\n` runs to a single space, cut each to 300 characters, keep at
  most 10 entries. A missing or non-array value becomes `[]`. The normalised array
  is written back into the result file, so `summary-file` carries it.
- `write_failed_result` writes `"unverifiable": []`.
- The PR comment gains a `### Verification owed` section (only when the array is
  non-empty), one bullet per entry: `- **<item>** — <reason>`.
- New `$GITHUB_OUTPUT` key `unverifiable=<jq -c array>`, always emitted (`[]`
  when empty). One line via `jq -c`, which escapes newlines inside strings — the
  same output-injection concern documented at `review-pr.sh:150-155`.
- The ADR-022 `ai-review` marker is **unchanged** (consumed externally,
  bridge#382). The signal travels through job outputs only.

### 3. `scripts/self-fix-loop.sh` forwards the final review's array

When self-fix runs, the verdict the gate uses is the final re-review's
(`agent-implement.yml:2676-2683`), so the array must be too. The loop already
tracks the latest `concerns_file` (`self-fix-loop.sh:239-241`); at the end it
emits `unverifiable=$(jq -c '.unverifiable // []' "$concerns_file")`, falling
back to `[]` when the file is missing or unreadable. `self-fix-pr.sh` reads only
`.concerns` (`self-fix-pr.sh:130`), so the fix agent never sees these items.

### 4. One promotion script for both human-merge gates

`scripts/promote-human-merge.sh` replaces the inline `run:` block in both
promotion steps (the new logic would exceed the stack's 5-line inline-bash cap).

Env: `GH_TOKEN`, `REPO`, `PR_NUMBER` (required), `UNVERIFIABLE` (optional JSON
array string).

1. `gh pr ready "$PR_NUMBER" --repo "$REPO" || true` (unchanged tolerance).
2. `UNVERIFIABLE` empty or `[]` → post exactly
   `Reviewed ✓ — promoted to ready. Merge is yours.` and nothing else. No label
   call. This is the "runnable-gate repos are unaffected" guarantee.
3. Non-empty array →
   - `gh label create needs-manual-verification --color FBCA04 --description … || true`
     (a missing label fails the whole edit — #455/#458),
   - `gh pr edit "$PR_NUMBER" --repo "$REPO" --add-label needs-manual-verification`
     (failure → `::warning::`, the comment still posts),
   - comment via `--body-file`:

     ```text
     Reviewed ✓ — promoted to ready, but verification is still owed: this repo's test gate could not be run by the reviewer.

     - **<item>** — <reason>

     Labelled `needs-manual-verification` — remove the label once the items above are verified. Merge is yours.
     ```

4. `UNVERIFIABLE` set but not a JSON array (only reachable by a forged output)
   → treated as owed: label + the same comment with a single line
   `- the review reported verification owed, but its list could not be read`.
   Failing towards the label is the conservative side.

Exit `0` on every path above; `2` when a required env var is missing.

### 5. Workflow wiring

- `agent-implement.yml` `ai_review_human_merge` job: new output
  `unverifiable: ${{ steps.self_fix.outputs.unverifiable || steps.review.outputs.unverifiable }}`
  (self-fix always emits a value when it ran, `[]` included; the stub review
  emits none, so stub runs keep today's wording).
- `agent-implement.yml` `ai_review_human_merge_gate` promotion step:
  `run: bash .claude-pipeline/scripts/promote-human-merge.sh`, with
  `UNVERIFIABLE: ${{ needs.ai_review_human_merge.outputs.unverifiable }}` in `env:`
  — never `${{ }}` inside `run:`.
- `agent-review.yml`: `review` job output
  `unverifiable: ${{ steps.review.outputs.unverifiable }}`; the `gate_human_merge`
  promotion step calls the same script with the same env.
- The AI-merge lane (`ai_review_ai_merge*`, `gate_ai_merge`) is **not touched**.

### 6. Label definition

`scripts/ensure-issue-labels.sh` gains
`create needs-manual-verification FBCA04 "Promoted to ready, but the repo's manual test gate has not been run — verify before merging"`
(same color/description the promote script uses).

### 7. ADR

A new ADR in `docs/DECISIONS.md` (next free number at implementation time —
#248's plan also expects ADR-027), titled as an ADR-004 follow-up, recording:
option 1 chosen, the `unverifiable` array as the shared #260 mechanism, the
marker left unchanged, the AI-merge lane unchanged, and the trust note below.

## Trust model (#535)

After self-fix the `unverifiable` output is produced by a job in which an agent
ran, so it is forgeable. Forging it can only (a) add a label and a comment, or
(b) suppress them. (b) restores exactly today's behaviour, and a human still
merges in this lane, so the label is **advisory**, not a gate. The gate never
reads it to decide whether to promote.

## Testing

Layer 1 only:

- `review-pr.sh`: a fixture with two `unverifiable` entries (one with an
  embedded newline) → `unverifiable=` output is one line, normalised, and the
  comment has `### Verification owed`; the existing `review-approve.json`
  → `unverifiable=[]`, no section; a non-array value → `[]`; `review_failed`
  → `[]`.
- `self-fix-loop.sh`: final concerns file carries the array → emitted; no
  array → `[]`.
- `promote-human-merge.sh` (new `tests/run-promote-human-merge-tests.sh`,
  gh mock): empty / `[]` → exact old comment, no `pr edit`, no `label create`;
  non-empty → label create + `pr edit --add-label` + body names each item;
  malformed → label + fallback line; `pr edit` failure → comment still posted.
- No new Layer-2 act scenario and no new test-only workflow input.

## Out of scope

- #260 (loading the linked issue, AC walk).
- Removing the label automatically when a later review reports nothing owed.
- The AI-merge lane's merge envelope.
- The ai-review marker schema.
