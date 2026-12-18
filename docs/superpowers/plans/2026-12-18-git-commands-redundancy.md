# git-sync vs commit + push — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make clear in the docs and in the `/` menu that `/git-sync` (inbound) and `/commit` + `/push` (outbound) are complementary. No command is removed.

**Architecture:** This is a docs-only change. It adds front-matter to one project-scoped command and updates three stale listings that still name only `commit, push`. Command behaviour does not change.

**Tech Stack:** Markdown, one bash comment.

**Spec:** [`docs/superpowers/specs/2026-12-18-git-commands-redundancy-design.md`](../specs/2026-12-18-git-commands-redundancy-design.md)

## Global Constraints

- Do not remove, rename or merge any command.
- Do not edit `.claude/commands/commit.md` or `.claude/commands/push.md`. `ai-instructions` owns them through `/sync-ai-instructions`.
- Do not edit `docs/DECISIONS.md`. ADR-005 is historical.
- Below the new front-matter, the body of `.claude/commands/git-sync.md` stays byte-identical.
- Do not add a new test runner. Verify with the `rg` checks given in each task.

## Review Focus

- The front-matter must be the first line of the file (`---` on line 1). Otherwise Claude Code ignores it and the menu still shows "Git Sync — Slash Command". This is pinned in Task 1, Step 1.
- The README must still say that `ai-instructions` ships only `/commit` and `/push`. `/git-sync` must not end up attributed to `ai-instructions`. This is pinned in Task 2, Step 1.
- `setup/link-commands.sh` must still pass shellcheck after the comment edit. This is pinned in Task 2, Step 4.

---

### Task 1: Give `/git-sync` a description that states its direction

**Files:** `.claude/commands/git-sync.md`

- [ ] **Step 1: Run the check and confirm it fails**

```bash
head -n1 .claude/commands/git-sync.md | grep -qx -- '---' \
  && sed -n '2,/^---$/p' .claude/commands/git-sync.md | grep -q '^description: .*never commits or pushes' \
  && echo PASS || echo FAIL
```

Expected: `FAIL`. The file starts with `# Git Sync — Slash Command`.

- [ ] **Step 2: Prepend the front-matter.** Copy this exactly, and leave the rest of the file untouched:

```yaml
---
description: Bring the local clone up to date with its remote (fetch + fast-forward pull only) — never commits or pushes
---
```

- [ ] **Step 3: Re-run the check in Step 1.** Expected: `PASS`. Then run `git diff --stat`. Expected: 3 insertions, 0 deletions in `git-sync.md`.

- [ ] **Step 4: Commit**

```bash
git add .claude/commands/git-sync.md
git commit -m "docs(commands): describe /git-sync as inbound-only (#201)"
```

### Task 2: List all three project-scoped commands in the docs

**Files:** `README.md`, `commands/README.md`, `setup/link-commands.sh`

- [ ] **Step 1: Run the check and confirm it fails**

```bash
rg -q 'ships `/commit`, `/push` and `/git-sync`' README.md \
  && rg -q '`ai-instructions` ships only `/commit` and `/push`' README.md \
  && rg -q '\(`commit`, `push`, `git-sync`\)' commands/README.md \
  && rg -q '\(commit, push, git-sync\)' setup/link-commands.sh \
  && echo PASS || echo FAIL
```

Expected: `FAIL`.

- [ ] **Step 2: Edit the docs**

  - `README.md` §4 (around line 261): replace the "This repo ships `/commit` and `/push` in …" sentence. The new sentence starts `This repo ships `/commit`, `/push` and `/git-sync` in [`.claude/commands/`](.claude/commands/)`. Follow it with one sentence on the split: `/git-sync` brings remote changes in (fetch plus fast-forward pull only), while `/commit` and `/push` send local work out, so none of them replaces another. Then state: `` `ai-instructions` ships only `/commit` and `/push` `` plus `/release-notes`. Keep the `ui-*` parenthetical.
  - `commands/README.md:10`: change `` (`commit`, `push`) `` to `` (`commit`, `push`, `git-sync`) ``.
  - `setup/link-commands.sh:6`: change `(commit, push)` to `(commit, push, git-sync)`. This is the comment only. If the line gets longer than the surrounding comment lines, rewrap it.

- [ ] **Step 3: Re-run the check in Step 1.** Expected: `PASS`.

- [ ] **Step 4: Lint and run the suite**

Run: `shellcheck -x -e SC1091 setup/link-commands.sh && bash tests/run-all.sh`
Expected: shellcheck prints nothing, and every runner passes.

- [ ] **Step 5: Commit**

```bash
git add README.md commands/README.md setup/link-commands.sh
git commit -m "docs(commands): list /git-sync alongside /commit and /push (#201)"
```
