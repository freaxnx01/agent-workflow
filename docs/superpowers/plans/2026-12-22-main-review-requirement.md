# Main review requirement — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the docs say what is true: merging to `main` needs passing CI and no direct push, but no approving review.

**Architecture:** Docs only. One line changes identically in four instruction files; `AGENT-NOTES.md` carries the repo-specific facts and reasons; two resolved backlog entries are ticked off.

**Tech Stack:** Markdown

**Spec:** `docs/superpowers/specs/2026-12-18-main-review-requirement-design.md`

## Global Constraints

- The operator has decided (2026-12-22): the docs follow the live settings. The "pick one" checkboxes in the issue are settled; do not reopen them.
- Do not change branch protection, and do not query its API: the pipeline token may lack the permission. Use the snapshot below.
- Do not run `/sync-ai-instructions`: it would restore the old line from upstream. Edit the four files by hand, although their headers say they are generated.
- Do not edit `docs/generated/`.
- Docs-only: add no tests.

Live protection of `main`, read on 2026-12-22:

| Setting | Value |
|---|---|
| Required status checks | `gate-selftest`, `test` (strict) |
| Required approving reviews | none |
| Enforce on admins | false |

## Review Focus

- One of the four copies is missed: agents would then read contradictory rules. Task 1 checks all four.
- A later sync restores the old line: `AGENT-NOTES.md` must say which text wins. Task 2 covers it.
- "No required review" is read as "no PR needed": the "no direct push" wording and the "When a direct push is acceptable" section must survive. Tasks 1 and 2 check this.

---

### Task 1: Correct the four instruction files

**Files:** `.ai/base-instructions.md`, `CLAUDE.md`, `SKILL.md`, `.github/copilot-instructions.md`

- Modify: `.ai/base-instructions.md`
- Modify: `CLAUDE.md`
- Modify: `SKILL.md`
- Modify: `.github/copilot-instructions.md`

- [ ] **Step 1: Replace the line in each file**

In the "Branching Strategy" section, replace

```markdown
- `main` requires: passing CI, at least 1 PR review, no direct push
```

with

```markdown
- `main` requires: passing CI, no direct push
```

Change nothing else in these files.

- [ ] **Step 2: Verify**

```bash
files=(.ai/base-instructions.md CLAUDE.md SKILL.md .github/copilot-instructions.md)
grep -c '^- `main` requires: passing CI, no direct push$' "${files[@]}"
grep -n 'at least 1 PR review' "${files[@]}"
git diff --stat -- "${files[@]}"
```

Expected: a count of 1 for each file, no output from the second `grep`, and one insertion and one deletion per file.

- [ ] **Step 3: Commit**

```bash
git add .ai/base-instructions.md CLAUDE.md SKILL.md .github/copilot-instructions.md
git commit -m "docs(ai): drop the PR review requirement main never enforces"
```

### Task 2: Correct AGENT-NOTES.md and close the backlog entries

**Files:** `AGENT-NOTES.md`, `TODO.md`, `docs/TODO.md`

- Modify: `AGENT-NOTES.md`
- Modify: `TODO.md`
- Modify: `docs/TODO.md`

All `AGENT-NOTES.md` edits are in the section "Branch protection: `main` is protected, but admins are exempt".

- [ ] **Step 1: Replace the intro paragraph**

Replace the paragraph that starts "`CLAUDE.md` states that `main` requires passing CI" with:

```markdown
`main` requires passing CI and no direct push. It does **not** require an approving
review, and that is deliberate (#246):

- The repo has one maintainer, and GitHub does not let authors approve their own PRs.
- The pipeline's AI-merge never submits an `APPROVED` review. It relies on the review
  verdict comment and the merge envelope, so a required approval would leave its
  `gh pr merge --auto` waiting forever.

If `CLAUDE.md` says "at least 1 PR review" again, `/sync-ai-instructions` restored that
line from upstream. Follow this section, not that line.

The protection **does not apply to the repo owner.**
```

- [ ] **Step 2: Correct the table**

Replace the "Required status check" and "Required approving reviews" rows with these, each in its current position:

```markdown
| Required status checks | `gate-selftest`, `test` (GitHub Actions) |
```

```markdown
| Required approving reviews | none |
```

- [ ] **Step 3: Make the prose about the single check plural**

Within the same section:

- "even when the required check hasn't reported yet" becomes "even when the required checks haven't reported yet".
- Leave the quoted `remote:` output as it is, and add this sentence directly after its code block: "There is one such line per check that is still pending."
- "The push lands, and `gate-selftest` then runs against the new commit on `main` — check its result" becomes "The push lands, and `gate-selftest` and `test` then run against the new commit on `main` — check their results".
- "the required check reports afterwards. That makes `gate-selftest` a postmortem rather than a gate — it can tell you" becomes "the required checks report afterwards. That makes them a postmortem rather than a gate — they can tell you", and "it cannot stop it" in the same sentence becomes "they cannot stop it".
- "since the required check is `strict`" becomes "since the required checks are `strict`".

Rewrap the changed paragraphs to the surrounding line width.

- [ ] **Step 4: Tick off the resolved backlog entries**

Change `- [ ]` to `- [x]` and append the sentence "Resolved in #246: the docs follow the live settings." to each entry:

- `docs/TODO.md`: "**Branch protection doesn't actually require a PR review.**"
- `TODO.md`: "`main`'s branch protection vs. `CLAUDE.md`'s "1 PR review" convention — filed as issue #246."

- [ ] **Step 5: Verify**

```bash
grep -n 'Required approving reviews | none' AGENT-NOTES.md
grep -n 'Required status checks | `gate-selftest`, `test`' AGENT-NOTES.md
grep -n '^### When a direct push is acceptable' AGENT-NOTES.md
grep -nE 'configured correctly|the required check ' AGENT-NOTES.md
grep -nF -- "- [ ] **Branch protection doesn't actually" docs/TODO.md
grep -nF -- "- [ ] \`main\`'s branch protection vs." TODO.md
```

Expected: one match for each of the first three commands, none for the last three.

- [ ] **Step 6: Lint**

Run: `pre-commit run --files AGENT-NOTES.md TODO.md docs/TODO.md CLAUDE.md SKILL.md .ai/base-instructions.md .github/copilot-instructions.md`

Expected: every hook passes or is skipped. If `pre-commit` is not installed, say so in the PR; CI runs the same hooks.

- [ ] **Step 7: Commit**

```bash
git add AGENT-NOTES.md TODO.md docs/TODO.md
git commit -m "docs(agent-notes): record main's actual branch protection"
```
