# Review commands naming clarity — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make it obvious at a glance which of the three review entries applies. `/gh:review` is the pipeline review against the issue's AC. `/code-review` (built-in) and `/code-review:code-review` (plugin) are generic code reviews.

**Architecture:** This is a docs-only change plus one Layer-1 doc test. It changes one `description:` line, adds one paragraph to the cheatsheet and adds one gloss to `commands/README.md`. No command behaviour changes.

**Tech Stack:** Markdown, bash (test).

**Spec:** [`docs/superpowers/specs/2026-12-18-review-commands-naming-design.md`](../specs/2026-12-18-review-commands-naming-design.md)

## Global Constraints

- Do not rename `/gh:review` or any other command.
- In `commands/gh/review.md`, change only line 2 (`description:`). Every other byte stays identical.
- Do not edit `README.md` or anything under `docs/generated/`.
- Do not touch plugin files or `~/.claude/settings.json`.
- The test script follows the repo's bash prelude (`set -euo pipefail`, `IFS=$'\n\t'`). It must be named `tests/run-*-tests.sh` so `tests/run-all.sh` finds it.

## Review Focus

- The `description:` stays one YAML line inside the front-matter. Line 1 stays `---`.
- The cheatsheet paragraph names all three entries and does not call `/code-review:code-review` a built-in.

---

### Task 1: Write the failing doc test

**Files:** `tests/run-review-naming-doc-tests.sh`

- [ ] **Step 1: Write the failing test**

Create `tests/run-review-naming-doc-tests.sh` (mode 755):

```bash
#!/usr/bin/env bash
#
# run-review-naming-doc-tests.sh — Layer-1 checks for #202: the docs and the
# /gh:review description tell the three review entries apart.
#
# Usage: tests/run-review-naming-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REVIEW="$ROOT/commands/gh/review.md"
CHEATSHEET="$ROOT/docs/COMMAND-CHEATSHEET.md"
LISTING="$ROOT/commands/README.md"

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; }

# check NAME FILE FIXED-STRING — assert FILE contains FIXED-STRING.
check() {
  if grep -qF -- "$3" "$2"; then pass "$1"; else fail "$1"; fi
}

description="$(sed -n '2p' "$REVIEW")"
if [[ "$(sed -n '1p' "$REVIEW")" == '---' && "$description" == description:* ]]; then
  pass "review.md front-matter starts on line 1 with description on line 2"
else
  fail "review.md front-matter starts on line 1 with description on line 2"
fi
if grep -qF 'acceptance criteria' <<< "$description"; then
  pass "description names the acceptance-criteria check"
else
  fail "description names the acceptance-criteria check"
fi
if grep -qF '/code-review' <<< "$description"; then
  pass "description points at /code-review"
else
  fail "description points at /code-review"
fi

check "cheatsheet has the Which review? paragraph" "$CHEATSHEET" '**Which review?**'
check "cheatsheet names /gh:review" "$CHEATSHEET" '`/gh:review`'
check "cheatsheet names the built-in /code-review" "$CHEATSHEET" 'built-in `/code-review`'
check "cheatsheet names the plugin /code-review:code-review" "$CHEATSHEET" '`/code-review:code-review`'
check "commands/README.md points from /gh:review to /code-review" "$LISTING" 'for a generic code review use the built-in `/code-review`'

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-review-naming-doc-tests.sh`
Expected: exit 1. The description checks and the cheatsheet/README checks fail. The line-1/line-2 front-matter check passes.

- [ ] **Step 3: Commit**

```bash
git add tests/run-review-naming-doc-tests.sh
git commit -m "test(docs): pin review-command disambiguation (#202)"
```

### Task 2: Sharpen the `/gh:review` description

**Files:** `commands/gh/review.md`

- [ ] **Step 1: Replace line 2 only**

Old:

```yaml
description: Pre-review PRs against their issue's AC, then trigger Claude to fix (Copilot disabled)
```

New:

```yaml
description: Pre-review agent PRs against their issue's acceptance criteria, then nudge the agent to fix — for a generic code review of a diff or PR use /code-review
```

- [ ] **Step 2: Verify only line 2 changed**

Run: `git diff --stat commands/gh/review.md && git diff -U0 commands/gh/review.md`
Expected: `1 insertion(+), 1 deletion(-)`, and the hunk is `@@ -2 +2 @@`.

- [ ] **Step 3: Commit**

```bash
git add commands/gh/review.md
git commit -m "docs(gh): say how /gh:review differs from /code-review (#202)"
```

### Task 3: Add the disambiguation to both listings

**Files:** `docs/COMMAND-CHEATSHEET.md`, `commands/README.md`

- [ ] **Step 1: Cheatsheet paragraph**

In `docs/COMMAND-CHEATSHEET.md`, insert this paragraph, set off by blank lines, directly after the path table that ends with the `| Close | /done <N> | …` row and before the `**Nothing is un-milestoned.**` paragraph:

```markdown
**Which review?** `/gh:review` checks an agent PR against **its issue's acceptance
criteria** and nudges the agent to fix. For a generic code review, use the
built-in `/code-review` (local diff, or a PR / branch / path) or the plugin's
`/code-review:code-review` (one PR). Neither of those reads the issue.
```

- [ ] **Step 2: README gloss**

In `commands/README.md`, in the **GitHub-only** paragraph, replace

```markdown
`/gh:implementation-contract` · `/gh:review` · `/autopilot` — the unattended
```

with

```markdown
`/gh:implementation-contract` · `/gh:review` — checks agent PRs against their
issue's AC (for a generic code review use the built-in `/code-review`) ·
`/autopilot` — the unattended
```

Leave the rest of the paragraph unchanged.

- [ ] **Step 3: Run the doc test**

Run: `bash tests/run-review-naming-doc-tests.sh`
Expected: `failed: 0`, exit 0.

- [ ] **Step 4: Commit**

```bash
git add docs/COMMAND-CHEATSHEET.md commands/README.md
git commit -m "docs(commands): add which-review disambiguation (#202)"
```

### Task 4: Full verification

**Files:** none (verification only)

- [ ] **Step 1:** Run `just lint`. Expected: actionlint and shellcheck pass, including the new test script.
- [ ] **Step 2:** Run `just test`. Expected: every runner passes, and `run-review-naming-doc-tests.sh` appears in the output.
