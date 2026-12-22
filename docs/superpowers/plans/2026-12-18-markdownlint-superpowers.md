# markdownlint on docs/superpowers Implementation Plan

> **For agentic workers:** Implement task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bring `docs/superpowers/**` back under markdownlint. Turn off the four rules this tree trips by design (MD001, MD018, MD032, MD038) for that path only, and clear the existing backlog once.

**Architecture:** Two config edits and a one-time cleanup. Remove the root `ignores:` entry, and add a subdirectory `.markdownlint-cli2.yaml`. markdownlint-cli2 merges that file's `config:` into the root config. Then fix the backlog: autofix first, then fix the remainder by hand.

**Tech Stack:** pre-commit, `DavidAnson/markdownlint-cli2` v0.22.1.

**Spec:** `docs/superpowers/specs/2026-12-18-markdownlint-superpowers-design.md`

## Global Constraints

- The subdirectory file must be `docs/superpowers/.markdownlint-cli2.yaml` with a `config:` key. Do not use `.markdownlint.yaml`: that file **replaces** the root config instead of merging into it, which turns MD013 back on and produces about 9,199 errors.
- Turn off exactly MD001, MD018, MD032 and MD038. Leave every other rule on.
- **Never run `--fix` while MD018 is on.** It turns line-leading `#NNN` issue references into H1 headings. Add the subdirectory config before running any autofix.
- Leave the `docs/ai-notes/**` ignore unchanged.
- Do not edit `CHANGELOG.md` by hand. git-cliff generates it from the commit message.

## Review Focus

- A line-leading `#NNN` issue reference must still be plain text after the fix, not a heading. Task 1 Step 6 checks this.
- A code span whose spaces are deliberate (`` `## ` ``) must be byte-identical after the fix. MD038 is off, so autofix leaves it alone. Task 1 Step 6 checks this with `git diff`.
- `scripts/check-plan-coverage.sh` must still read every plan's `**Files:**` block after the blank lines are added. The spec verified this on all 123 affected plans. Task 2 re-checks one plan.
- Specs or plans that land on `main` after 2026-12-18 may add new violations. Fix whatever the hook reports at implementation time. The file list below is a snapshot.

---

### Task 1: Lint docs/superpowers with path-scoped rule exceptions and clear the backlog

**Files:** `.markdownlint-cli2.yaml`, `docs/superpowers/.markdownlint-cli2.yaml`, `docs/superpowers/plans/2026-08-04-enrich-lock.md`, `docs/superpowers/plans/2026-12-07-review-only-rerun.md`, `docs/superpowers/plans/2026-12-16-claude-billing-pause.md`, `docs/superpowers/plans/2026-12-18-contradicts-issue-escalation.md`, `docs/superpowers/plans/2026-12-18-enrich-headless-blockers.md`

The backlog cleanup also touches about 55 other files under `docs/superpowers/specs/` and `docs/superpowers/plans/`, whichever ones the hook reports. Everything goes into one commit, because the hook fails on any intermediate state.

- [ ] **Step 1: Write the failing probe (the gap)**

```bash
printf '# Probe\n\n```\nbare fence\n```\n' > docs/superpowers/plans/zz-probe.md
pre-commit run markdownlint-cli2 --files docs/superpowers/plans/zz-probe.md
```

Expected: `Passed`, because the file is ignored. This passing result is the bug.

- [ ] **Step 2: Remove the ignore and add the scoped config**

In `.markdownlint-cli2.yaml`, delete the `- "docs/superpowers/**"` entry and its comment. Change the `docs/ai-notes/**` comment so it no longer says "same rationale as the superpowers docs above" and gives its own reason instead. Write a short comment where the old entry was:

```yaml
  # docs/superpowers/** is linted again (#497): /enrich inlines its plans into
  # issue bodies, so they render. Path-scoped rule exceptions live in
  # docs/superpowers/.markdownlint-cli2.yaml.
```

Create `docs/superpowers/.markdownlint-cli2.yaml`:

```yaml
# Rule exceptions for specs and plans (#497). markdownlint-cli2 merges this
# `config:` into the root one; a .markdownlint.yaml here would replace it.
config:
  MD001: false  # plans jump `# Title` → `### Task N`: /enrich inlines them under the issue's `## Implementation Plan`
  MD018: false  # wrapped `#NNN` issue refs at line start; GitHub does not render them as headings, and --fix would
  MD032: false  # writing-plans' `**Files:**` paragraph + list; GFM lets a list interrupt a paragraph
  MD038: false  # code spans quote literal text whose spaces are the content (`## `); --fix would alter it
```

- [ ] **Step 3: Re-run the probe to see it fail**

Run: `pre-commit run markdownlint-cli2 --files docs/superpowers/plans/zz-probe.md`
Expected: `Failed`, with `MD040/fenced-code-language`. Then `rm docs/superpowers/plans/zz-probe.md`.

- [ ] **Step 4: Autofix the mechanical violations**

Run `markdownlint-cli2 --fix "docs/superpowers/**/*.md"` from the repo root. If there is no binary on `PATH`, use the pre-commit cache: `PATH=<cache>/node_env-default/bin:$PATH`. This fixes MD031, MD007, MD022, MD034, MD012 and MD005, about 143 errors in about 27 files as of 2026-12-18.

- [ ] **Step 5: Fix the residual violations by hand**

Run `pre-commit run markdownlint-cli2 --all-files` and fix each remaining violation. There were about 85 as of 2026-12-18:

- MD040: add a language to each bare fence. Use `text` when none fits.
- MD036: turn the bold line into a real heading at the right level.
- MD048 (`plans/2026-12-18-contradicts-issue-escalation.md`) and MD046: convert to backtick fences.
- MD056 (`plans/2026-12-07-review-only-rerun.md`, `plans/2026-12-16-claude-billing-pause.md`, `specs/2026-10-19-resume-clear-before-dispatch-design.md`): escape the stray `|` inside the cell as `\|`.
- MD024 (`plans/2026-08-04-enrich-lock.md`) and MD051 (`plans/2026-12-18-enrich-headless-blockers.md`): these quote `commands/enrich.md` verbatim. Put `<!-- markdownlint-disable-next-line MD024 -- verbatim quote of commands/enrich.md -->` (or `MD051`) above each one instead of rewriting the quote.
- MD051 (`specs/2026-12-18-gpt-oss-round4-design.md:59`, `#retired-models`): if the anchor points at a heading in another document, apply the same verbatim-quote disable. If the heading exists in this file under a different slug, fix the fragment instead.

- [ ] **Step 6: Verify nothing was corrupted**

```bash
pre-commit run markdownlint-cli2 --all-files
git diff -U0 -- docs/superpowers | grep -E '^\+#+ ?[0-9]+\b' || echo "no issue ref became a heading"
git diff -U0 -- docs/superpowers | grep -E '^[-+].*`## `' || echo "literal code spans untouched"
```

Expected: the hook prints `Passed`, and both greps print their `echo` fallback.

- [ ] **Step 7: Commit**

```bash
git add .markdownlint-cli2.yaml docs/superpowers
git commit -m "ci(pre-commit): lint docs/superpowers with path-scoped rule exceptions

Closes #497"
```

### Task 2: Full gate and parser regression check

**Files:** none (verification only)

- [ ] **Step 1: Full pre-commit gate**

Run: `pre-commit run --all-files`
Expected: every hook prints `Passed` or `Skipped`.

- [ ] **Step 2: Plan parser still reads a cleaned plan**

```bash
f=docs/superpowers/plans/2026-07-21-consolidate-claude-provisioning.md
{ echo "## Implementation Plan"; cat "$f"; } > /tmp/body.md; : > /tmp/changed
ISSUE_BODY_FILE=/tmp/body.md CHANGED_FILES_FILE=/tmp/changed bash scripts/check-plan-coverage.sh
rm -f /tmp/body.md /tmp/changed
```

Expected: `coverage=partial` and no `reason=task-without-files`. Nothing is in the changed set, so every task is graded but none has landed. The point of the check is that the tasks are still parsed.

- [ ] **Step 3: Script tests**

Run: `just test`
Expected: the run ends with no failures.
