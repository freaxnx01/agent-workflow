# Review Aggregate-Claims Check Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the agent PR review check counting/quantified summary statements against the set of items it has just verified individually (#348).

**Architecture:** One new section in the review prompt template `scripts/lib/review-prompt.md` (consumed by `scripts/review-pr.sh:135`), pinned by one presence assertion in `tests/run-script-tests.sh`, mirroring the existing #490 assertion at `tests/run-script-tests.sh:1311`.

**Tech Stack:** Markdown prompt template, Bash fixture tests.

**Spec:** [`docs/superpowers/specs/2026-12-18-review-aggregate-claims-design.md`](../specs/2026-12-18-review-aggregate-claims-design.md)

## Global Constraints

- Section heading, verbatim: `## Aggregate claims — check the rollup`
- Placement: after the "Focus on" list / "Do not flag style preferences…" line, before `## Automatic-block patterns (ADR-002 §2.4)`.
- Do not change the JSON reply schema, the verdict semantics, or the three auto-block rules.
- A false aggregate claim is an ordinary concern — never an auto-block.

## Review Focus

- The new section must not read as a fourth auto-block pattern: it sits above that section and says nothing about `block`.
- Quantifier list must include at least `all`, `both`, `every`, `none`, and explicit counts ("N things") — the shapes seen in #348.
- Severity guidance must say "same as the itemised error it implies", not a fixed `high`, so docs drift does not escalate verdicts to `block`.
- Existing prompt assertions (ADR-002 header, rule markers, elided-lines note) must still pass.

---

### Task 1: Add the aggregate-claims section to the review prompt

**Files:** `scripts/lib/review-prompt.md`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: the heading string `Aggregate claims — check the rollup` in `scripts/lib/review-prompt.md`.

- [ ] **Step 1: Write the failing test**

In `tests/run-script-tests.sh`, directly after the #490 assertion (`assert_contains "$(cat "$ROOT/scripts/lib/review-prompt.md")" 'elided by review-pr.sh' …`, line ~1311), add:

```bash
# The prompt tells the reviewer to recount summary claims against the
# items it verified one by one (#348).
review_prompt_text="$(cat "$ROOT/scripts/lib/review-prompt.md")"
assert_contains "$review_prompt_text" 'Aggregate claims — check the rollup' "review prompt has the rollup-check section (#348)"
assert_contains "$review_prompt_text" 'Four recipes, four fixtures' "rollup section carries the #348 worked example"
```

- [ ] **Step 2: Run the tests to verify the new assertions fail**

Run: `bash tests/run-script-tests.sh 2>&1 | rg '#348'`
Expected: both `#348` assertions reported as FAIL.

- [ ] **Step 3: Add the section to `scripts/lib/review-prompt.md`**

Insert between line 16 ("Do not flag style preferences…") and `## Automatic-block patterns (ADR-002 §2.4)`. Content (wording may be tightened, meaning may not change):

```markdown
## Aggregate claims — check the rollup

Once you have verified a set of items one by one (recipes, endpoints, files,
options, rows of a table), go back to every statement in the diff that
summarises that set: a count ("four fixtures", "three options"), or a
quantifier such as `all`, `both`, `every`, `each`, `none`, `only`. Recount it
against your own per-item findings. Headings and opening sentences count —
they are where the summary usually lives.

Example: the diff says "Four recipes, four fixtures.", but your per-recipe
check found one recipe covers two fixtures — so there are three fixtures, and
the sentence is wrong even though every row below it is right.

Report a mismatch as a concern with `file:line`, at the severity you would give
the itemised error it implies (a wrong count in user-facing docs is usually
`medium`). It is never an automatic block.
```

- [ ] **Step 4: Run the full suite**

Run: `just test`
Expected: all assertions pass, including both `#348` lines and the existing `review-prompt — ADR-002 §2.4` section.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/review-prompt.md tests/run-script-tests.sh
git commit -m "fix(review): check aggregate claims against the verified set (#348)"
```
