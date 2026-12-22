# Enrich lock review nits (#236) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Explain in the docs why the Step 2.5 add-label call in `commands/enrich.md` has no error guard, and use one tie-break phrase for same-second lock races across both forges in `commands/enrich.md` and `commands/enrich-phased.md`.

**Architecture:** This is a prose-only change to two prompt files. A new Layer-1 doc test, `tests/run-enrich-lock-doc-tests.sh`, protects both fixes. `tests/run-all.sh` finds it automatically, so it runs under `just test` and in the CI `test` job.

**Tech Stack:** Markdown and Bash 5 (`grep`, `awk`).

**Spec:** [`docs/superpowers/specs/2026-12-18-enrich-lock-review-nits-design.md`](../specs/2026-12-18-enrich-lock-review-nits-design.md)

## Global Constraints

- No behaviour change: the commands, their order and their flags in both files stay byte-identical. Only the prose changes.
- Do not add `2>/dev/null || true` to `gh issue edit $ISSUE --add-label enrichment-ongoing`. The call must keep failing closed.
- The unified phrase is exactly `the earlier-created comment wins`.
- GitHub forge hint: ``(the one listed first in `gh issue view --comments`)``. Forgejo forge hint: ``(the lower comment `id`)``.
- Leave the Azure DevOps section alone. It has no tie-break.
- New scripts start with `#!/usr/bin/env bash`, `set -euo pipefail` and `IFS=$'\n\t'`, and must pass `shellcheck -x -e SC1091`.

## Review Focus

- A line wrapped in the middle of the phrase, e.g. `the earlier-created\ncomment wins`. A grep on a single line would miss it. The test counts occurrences, so a wrapped phrase fails the count of 2. Keep the phrase on one line.
- An edit that adds the guard instead of the rationale. The test asserts that the add-label line has no `|| true`.
- The rationale placed somewhere other than between the add-label block and `**Then re-check for a competitor.**`. The test slices exactly that region.
- `enrich-phased.md` updated on only one forge. The test counts per file.
- Code fences or commands changed by accident. Check with `git diff --word-diff` in Task 3.

---

### Task 1: Doc test plus both doc fixes

**Files:** `tests/run-enrich-lock-doc-tests.sh`, `commands/enrich.md`, `commands/enrich-phased.md`

**Interfaces:**
- Produces: `tests/run-enrich-lock-doc-tests.sh`, which exits 0 when every check passes and 1 when any check fails. It follows the `pass`/`fail`/summary pattern of `tests/run-enrich-cost-rules-doc-tests.sh`.

- [ ] **Step 1: Write the failing test** `tests/run-enrich-lock-doc-tests.sh` (executable)

Use the same prelude, `ROOT`, and `pass`/`fail` helpers and closing summary as `tests/run-enrich-cost-rules-doc-tests.sh`. Assertions:

```bash
ENRICH="$ROOT/commands/enrich.md"
PHASED="$ROOT/commands/enrich-phased.md"
PHRASE='the earlier-created comment wins'

for doc in "$ENRICH" "$PHASED"; do
  name="${doc#"$ROOT"/}"
  if grep -q 'listed first wins' "$doc"; then fail "$name: no 'listed first wins'"; else pass "$name: no 'listed first wins'"; fi
  if grep -qF 'lowest comment `id` wins' "$doc"; then fail "$name: no 'lowest comment id wins'"; else pass "$name: no 'lowest comment id wins'"; fi
  n="$(grep -cF "$PHRASE" "$doc" || true)"
  if [[ "$n" -eq 2 ]]; then pass "$name: unified tie-break phrase appears twice"; else fail "$name: unified tie-break phrase appears twice" "found $n"; fi
done

# GitHub Step 2.5 in enrich.md: from the add-label line to the race re-check.
region="$(awk '/^gh issue edit \$ISSUE --add-label enrichment-ongoing$/{on=1} on && /^\*\*Then re-check for a competitor\.\*\*/{exit} on{print}' "$ENRICH")"
if [[ -n "$region" ]]; then pass "enrich.md: Step 2.5 add-label line found"; else fail "enrich.md: Step 2.5 add-label line found"; fi
if grep -qF -- '--add-label enrichment-ongoing 2>/dev/null' <<< "$region" || grep -qF '|| true' <<< "$(head -1 <<< "$region")"; then
  fail "enrich.md: add-label stays unguarded (fails closed)"
else
  pass "enrich.md: add-label stays unguarded (fails closed)"
fi
if grep -qF '2>/dev/null || true' <<< "$region" && grep -q 'lock' <<< "$(tail -n +2 <<< "$region")"; then
  pass "enrich.md: rationale for the missing guard follows the add-label block"
else
  fail "enrich.md: rationale for the missing guard follows the add-label block"
fi
```

- [ ] **Step 2: Run the test and confirm it fails**

Run: `bash tests/run-enrich-lock-doc-tests.sh`
Expected: exit 1. The failures are: `no 'listed first wins'` in both files, `no 'lowest comment id wins'` in both files, the phrase count in both files (`found 0`), and the rationale check for `enrich.md`.

- [ ] **Step 3: Edit `commands/enrich.md`**

- Directly after the closing fence of the Step 2.5 block `gh issue edit $ISSUE --add-label enrichment-ongoing` (around line 301), and before `**Then re-check for a competitor.**`, add this paragraph, reflowed to about 85 columns:

  > No `2>/dev/null || true` here, unlike the readiness-label removals in Step 6 — deliberately. If this call fails the run does not hold the lock, even though the timestamp comment says it does, so continuing would brainstorm unlocked. Stop without brainstorming, and tell the user the lock could not be acquired.

- Around line 315, replace `(same second → the one listed first wins)` with ``(same second → the earlier-created comment wins — the one listed first in `gh issue view --comments`)``.
- Around line 913, replace ``(same second → lowest comment `id` wins)`` with ``(same second → the earlier-created comment wins — the lower comment `id`)``.
- Reflow the surrounding paragraph lines as needed. Keep `the earlier-created comment wins` on one line.

- [ ] **Step 4: Edit `commands/enrich-phased.md`**

Make the same two replacements, around line 144 (GitHub) and line 426 (Forgejo). The paragraphs there are indented with three spaces, so keep that indentation. The nit-1 rationale already exists in this file ("Verify this succeeded before continuing"), so leave it as it is.

- [ ] **Step 5: Run the test and confirm it passes**

Run: `bash tests/run-enrich-lock-doc-tests.sh`
Expected: exit 0, with every line ✓.

- [ ] **Step 6: Commit**

```bash
git add tests/run-enrich-lock-doc-tests.sh commands/enrich.md commands/enrich-phased.md
git commit -m "docs(enrich): document fail-closed lock acquire, unify tie-break wording

Closes #236"
```

### Task 2: Full suite and lint

**Files:** none (verification only)

- [ ] **Step 1: Lint the new script**

Run: `shellcheck -x -e SC1091 tests/run-enrich-lock-doc-tests.sh`
Expected: no output, exit 0.

- [ ] **Step 2: Check that only prose changed**

Run: `git diff --word-diff origin/main -- commands/enrich.md commands/enrich-phased.md`
Expected: changes only in prose lines (the tie-break sentences and the new paragraph). No changes inside a ```` ```bash ```` fence.

- [ ] **Step 3: Run the full Layer-1 suite**

Run: `bash tests/run-all.sh`
Expected: exit 0. In particular, `run-enrich-headless-doc-tests.sh`, `run-enrich-reenrich-doc-tests.sh` and `run-enrich-cost-rules-doc-tests.sh` still pass.
