# Azure DevOps inline plan first (#1056) Implementation Plan

> **For agentic workers:** Implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Size an Azure DevOps run from the inline `## Implementation Plan` when the work item has one, and from a plan pointer only when it does not.

**Architecture:** Reorder the three branches in `classify_issue`. The pointer library and `classify-turns.sh` stay as they are.

**Tech Stack:** Bash; Layer-1 tests.

**Spec:** `docs/superpowers/specs/2026-12-23-azdo-inline-plan-first-design.md`

## Global Constraints

- Do not change `scripts/lib/azdo-plan-pointer.sh` or `scripts/classify-turns.sh`.
- Do not edit `docs/generated/software-factory-knowledge.md`; a workflow regenerates it.
- Feed `grep -q` with a here-string, never a pipe (SIGPIPE under `pipefail`).
- Only neutral names in fixtures (`contoso`, `MyProject`).
- `shellcheck -x -e SC1091` must pass on every changed script.

## Review Focus

- A plan path before the inline plan and one after it must give the same result.
- An HTML item with only a pointer must still be sized from the file.
- An inline plan must not print the `unplanned default` suffix, even if the mentioned file is missing.
- A `turns:<N>` tag must still win.

---

### Task 1: Prefer the inline plan in `classify_issue`

**Files:** `scripts/implement-azdo.sh`, `tests/run-implement-azdo-tests.sh`, `docs/DECISIONS.md`, `CHANGELOG.md`

- Modify: `scripts/implement-azdo.sh`
- Modify: `docs/DECISIONS.md`
- Modify: `CHANGELOG.md`
- Test: `tests/run-implement-azdo-tests.sh`

- [ ] **Step 1: Write the failing tests**

In `tests/run-implement-azdo-tests.sh`, **replace** the block that starts with the comment `# The pointer wins: the committed file is the source of truth.` and ends with the `classify_issue_PointerWinsOverInline` assertion. That case pins the behaviour #1056 reverses, so replacing it is intended here and is not a test bent to pass. Change no other existing case.

```bash
# The inline plan wins (#1056): a plan path elsewhere in the body may belong to
# another item. $small_repo's p.md has 1 task, so a pointer win would show.
classify_in "$small_repo" "$(printf '%s\n<p>Plan: <code>docs/superpowers/plans/p.md</code></p>' "$(inline_body 6)")"
assert_eq "classify_issue_InlineWinsOverLaterPointer: sized from the 6 inline tasks" \
  "$(inlined_budget 6)" "$BUDGET"

classify_in "$small_repo" "$(printf 'the title\n## Consequences\nReplaces docs/superpowers/plans/p.md.\n%s' "$(inline_body 6)")"
assert_eq "classify_issue_InlineWinsOverEarlierPointer: sized from the 6 inline tasks" \
  "$(inlined_budget 6)" "$BUDGET"

classify_in "$small_repo" "$(printf 'the title\n## Consequences\nReplaces docs/superpowers/plans/missing.md.\n%s' "$(inline_body 6)")"
assert_eq "classify_issue_InlineIgnoresMissingPointer: sized from the 6 inline tasks" \
  "$(inlined_budget 6)" "$BUDGET"
assert_not_contains "classify_issue_InlineIgnoresMissingPointer: no fallback suffix" \
  "unplanned default" "$OUT"

classify_in "$small_repo" "$(inline_body 6)" 'turns:50'
assert_eq "classify_issue_TagWinsOverInline: tag beats the inline plan" "50" "$BUDGET"
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `bash tests/run-implement-azdo-tests.sh`

Expected: exactly `classify_issue_InlineWinsOverLaterPointer` and `classify_issue_InlineWinsOverEarlierPointer` fail (`160` expected, `50` found). The other new cases pass already and guard against regressions.

- [ ] **Step 3: Reorder the branches**

In `classify_issue` in `scripts/implement-azdo.sh`, replace the `if plan_body_for_classify … fi` block with:

```bash
  # An inline plan wins over a pointer (#1056): a Markdown work item carries its
  # own plan (ADR-025), and a plan path elsewhere in its text may be another
  # item's. It is sized as it stands, from the inherited ISSUE_BODY.
  if grep -qi '^## Implementation Plan' <<<"$ISSUE_BODY"; then
    :
  elif plan_body_for_classify > "$plan_body"; then
    sizing_env=(ISSUE_BODY="$(< "$plan_body")")
  else
    suffix=" (unplanned default: $PLAN_FALLBACK_REASON)"
  fi
```

In the comment above `plan_body_for_classify`, replace the paragraph that starts with `ADR-017 keeps the plan out of` with:

```bash
# For HTML items only. ADR-017 keeps the plan out of an HTML
# `System.Description`, so that body carries no plan section and
# classify-turns.sh would score the run as un-enriched: 120 turns for a one-task
# item, 120 for a twelve-task one (#651). The pointer is the only thing it does
# carry. classify_issue sizes a body with an inline plan (ADR-025) before it
# gets here (#1056).
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `bash tests/run-implement-azdo-tests.sh && shellcheck -x -e SC1091 scripts/implement-azdo.sh tests/run-implement-azdo-tests.sh`

Expected: 0 failed, no shellcheck output.

- [ ] **Step 5: Amend ADR-025**

In `docs/DECISIONS.md`, leave the ADR-025 decision bullets as they are and insert before that ADR's `**Source:**` line:

```markdown
**Amendment (2026-12-23, #1056).** "A pointer still wins" is reversed: when the
body has an inline `## Implementation Plan`, `classify_issue` sizes from it and
does not look for a pointer. `azdo_plan_pointer` takes the first plan path
anywhere in the description, so an item that merely mentioned an older plan was
sized from that one. The pointer now applies only to a body without an inline
plan, which is the HTML item of ADR-017.
```

- [ ] **Step 6: Add the changelog entry**

In `CHANGELOG.md`, add this under `## [Unreleased]` → `### Fixed`. Create both headings above the newest release if they are missing:

```markdown
- **implement-azdo:** a work item with an inline `## Implementation Plan` is sized
  from that plan, even when its description mentions another plan file (#1056).
```

- [ ] **Step 7: Run the full suite and commit**

Run: `just test && just lint`

Expected: both pass.

```bash
git add scripts/implement-azdo.sh tests/run-implement-azdo-tests.sh docs/DECISIONS.md CHANGELOG.md
git commit -m "fix(implement-azdo): size from the inline plan before a pointer" -m "Closes #1056"
```
