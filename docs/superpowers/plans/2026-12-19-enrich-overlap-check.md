# `/enrich` overlap check Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `/enrich` and `/enrich-phased` treat issue comments as design input, check what landed on `origin/main` since the issue was filed before designing, and re-check `origin/main` right before writing the plan (#620).

**Architecture:** One new top-level `## Overlap check` section in `commands/enrich.md` (after `## Cost rules`, before `## GitHub`), linked as `(#overlap-check)` from the GitHub and Forgejo Step 3 and Step 4, and referenced from `commands/enrich-phased.md`'s `spec` and `plan` phases on both forges. The query is forge-neutral `git log` on `origin/main`. A Layer-1 doc test pins the shape.

**Tech Stack:** Markdown command prompts, Bash doc test (`set -euo pipefail`, `grep`/`awk`).

**Spec:** `docs/superpowers/specs/2026-12-19-enrich-overlap-check-design.md`

## Global Constraints

- Do not renumber any step. "Step 2.5" is referenced by `scripts/autopilot.sh`, `docs/AUTOPILOT.md` and `tests/run-autopilot-driver-tests.sh`.
- `commands/enrich.md` must keep exactly two `(#cost-rules)` links (`tests/run-enrich-cost-rules-doc-tests.sh`).
- No new script, label or escalation trigger beyond the spec's: a **supersedes** finding is a ⛔ Blocked item; **build on** is an Assumption; nothing else stops the run.
- Query paths are scoped — never list every merge since the issue was created without `-- <paths>`.
- A failed `git fetch` is handled by the existing rules (interactive: tell the user; headless: `[Never wait](#never-wait)`), never read as "nothing found".
- Test script starts with `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`, and must pass `shellcheck -x`.

## Review Focus

- An issue with no comments besides the lock line: the section must still produce the "None found" line rather than skipping the spec section.
- A comment referencing a PR that is still open (not merged): relation is still judged; the section must not say "merged PRs only".
- A Forgejo issue: `createdAt` comes from the issue's `created_at`; the section names both.
- `<base-sha>` must be captured in the pre-design check so the pre-plan re-check has a range; `enrich-phased` runs these in different phases after `/clear`, so its `spec` phase must save `<base-sha>` in its state file.
- `git fetch` failure in headless mode routes to Never wait.

---

### Task 1: Doc test for the overlap check (failing first)

**Files:**
- Create: `tests/run-enrich-overlap-doc-tests.sh`

**Interfaces:**
- Produces: a runner discovered by `tests/run-all.sh` (name matches `run-*-tests.sh`); exit 0 all pass, 1 any fail.

- [ ] **Step 1: Write the test**, modelled on `tests/run-enrich-cost-rules-doc-tests.sh` (same `pass`/`fail`/`check` helpers, section extracted with `awk '/^## Overlap check$/{on=1; print; next} on && /^## /{exit} on{print}'`). Assertions:

```text
section "## Overlap check" exists in commands/enrich.md
section matches: 'design input'
section matches: 'git fetch origin'
section matches: 'git log --since='
section matches: 'origin/main'
section matches: 'createdAt'
section matches: 'created_at'
section matches: '<base-sha>\.\.origin/main'
section matches: 'Prior art / overlap'
section matches: 'None found'
section matches: 'supersedes'   and   '⛔'
section matches: '(#never-wait)'
the section sits between '## Cost rules' and '## GitHub' (line-number order)
grep -c '(#overlap-check)' commands/enrich.md == 4
  - one inside each '### Step 3 — Brainstorm spec' (2), one inside each '### Step 4 — Write implementation plan' (2)
    (count per step with the awk pattern the cost-rules test uses at its "both Step 3 sections link" check)
grep -c '(#cost-rules)' commands/enrich.md == 2   (unchanged)
grep -c 'overlap-check' commands/enrich-phased.md >= 4
  - at least one inside each '### Phase `spec`' and each '### Phase `plan`' section (both forges)
commands/enrich-phased.md Phase `spec` sections mention '<base-sha>' (saved for the plan phase)
```

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run-enrich-overlap-doc-tests.sh`
Expected: FAIL — `the Overlap check section exists` fails.

- [ ] **Step 3: Commit**

```bash
git add tests/run-enrich-overlap-doc-tests.sh
git commit -m "test(enrich): pin the overlap check shape (#620)"
```

### Task 2: Add the `## Overlap check` section and link it from `/enrich`

**Files:**
- Modify: `commands/enrich.md`

**Interfaces:**
- Consumes: Task 1's test.
- Produces: anchor `#overlap-check` in `commands/enrich.md`, used by Task 3.

- [ ] **Step 1: Add `## Overlap check`** between `## Cost rules` and `## GitHub`, with the four parts from the spec's Design section, in this order: *Comments are design input*; *Before designing — what landed since the issue was filed* (the `git fetch origin` / `git rev-parse origin/main` → `<base-sha>` / `git log --since=<issue createdAt> --format='%h %ad %s' --date=short origin/main -- <paths>` block; `createdAt` via `gh issue view $ISSUE --json createdAt -q .createdAt`, Forgejo `created_at`); *Record it* (spec section `## Prior art / overlap`, relations **build on** / **supersedes this issue** / **unrelated**, the exact line `None found — checked comments and origin/main since <createdAt> on <paths>.`, build-on/supersedes → Assumption, supersedes → ⛔ Blocked); *Before the plan — re-check `origin/main`* (`git fetch origin` then `git log --format='%h %ad %s' --date=short <base-sha>..origin/main -- <paths the plan will change>`; amend the spec in the same commit if the design changes); and *Failure is not "nothing found"* linking `[Never wait](#never-wait)`. Open comments-referenced items that are open PRs too — the relation is judged regardless of merge state.

- [ ] **Step 2: Link it.** In the GitHub `### Step 3 — Brainstorm spec` and the Forgejo `### Step 3 — Brainstorm spec`, add one sentence before the brainstorming invocation: run the comment and pre-design parts of the [Overlap check](#overlap-check) once exploration has named the paths, before approaches are proposed. In both `### Step 4 — Write implementation plan`, add one sentence before writing-plans is invoked: run the re-check from the [Overlap check](#overlap-check). Do not touch the `(#cost-rules)` sentences. <!-- markdownlint-disable-line MD051 -- verbatim quote of commands/enrich.md, where Task 1 adds the anchor -->

- [ ] **Step 3: Run the test** — `bash tests/run-enrich-overlap-doc-tests.sh`. Expected: every `commands/enrich.md` assertion passes; the `enrich-phased.md` ones still fail.

- [ ] **Step 4: Run neighbouring doc tests** — `bash tests/run-enrich-cost-rules-doc-tests.sh && bash tests/run-enrich-headless-doc-tests.sh && bash tests/run-enrich-reenrich-doc-tests.sh`. Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add commands/enrich.md
git commit -m "feat(enrich): check comments and recent merges for overlap before designing (#620)"
```

### Task 3: Reference the overlap check from `/enrich-phased`

**Files:**
- Modify: `commands/enrich-phased.md`

**Interfaces:**
- Consumes: anchor `#overlap-check` from Task 2 (link as `enrich.md#overlap-check` or by name, matching how the file already refers to `/enrich` Step 6).

- [ ] **Step 1: Phase `spec` (GitHub and Forgejo):** before the "Invoke **superpowers:brainstorming**" item, add an item that runs the comment and pre-design parts of `/enrich`'s Overlap check, and saves `<base-sha>` in the phase state file so the `plan` phase (after `/clear`) can use it.

- [ ] **Step 2: Phase `plan` (GitHub and Forgejo):** before writing-plans is invoked, add an item that runs the Overlap check's re-check using the saved `<base-sha>`.

- [ ] **Step 3: Run the test** — `bash tests/run-enrich-overlap-doc-tests.sh`. Expected: all pass.

- [ ] **Step 4: Commit**

```bash
git add commands/enrich-phased.md
git commit -m "feat(enrich-phased): run the overlap check in the spec and plan phases (#620)"
```

### Task 4: Full verification

**Files:** none (verification only)

- [ ] **Step 1:** `bash tests/run-all.sh` — expected exit 0.
- [ ] **Step 2:** `shellcheck -x -e SC1091 tests/run-enrich-overlap-doc-tests.sh` — expected no output.
