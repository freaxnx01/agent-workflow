# Headless `/enrich` Step 7 dispatch line Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `--headless` `/enrich` run no longer ends by telling the reader to run `/gh:implement`. GitHub Step 7 prints a headless line instead, and the doc test pins it.

**Architecture:** Doc-only change to two prompt files (`commands/enrich.md` GitHub Step 7, `commands/enrich-batch.md` Scope boundary), plus new Layer-1 assertions in `tests/run-enrich-headless-doc-tests.sh` that extract the **GitHub** Step 7 block (the Forgejo section has its own Step 7 and no headless mode).

**Tech Stack:** Markdown prompts, Bash 5 doc tests (`tests/run-all.sh` discovers `run-*-tests.sh` automatically).

**Spec:** `docs/superpowers/specs/2026-12-19-enrich-headless-dispatch-line-design.md`

## Global Constraints

- The headless message, verbatim (one line in the doc, so `grep -F` matches it):
  `Issue is enriched. Headless run — this session applied no dispatch label; dispatch is left to whatever launched it.`
- Do not say "the caller dispatches": `commands/enrich-batch.md` never dispatches and `scripts/autopilot.sh` skips dispatch on enrich-only repos.
- Do not edit the Forgejo `### Step 7 — Confirm`.
- Do not touch `scripts/autopilot.sh`.
- Anchor edits on text, not line numbers (the issue's `enrich.md:531` is stale).
- Never modify existing test assertions to make them green. Script prelude stays `set -euo pipefail` / `IFS=$'\n\t'`; shellcheck clean (`shellcheck -x -e SC1091`).

---

### Task 1: Failing doc-test assertions

**Files:** `tests/run-enrich-headless-doc-tests.sh`

- [ ] **Step 1: Write the failing test**

Insert this block immediately before the final `printf '\npassed: %d   failed: %d\n'` line:

```bash
# --- #511: headless Step 7 names no manual dispatch ---------------------------

# GitHub's Step 7 only: from "## GitHub" to the next level-2 heading. Forgejo
# has its own Step 7 and no headless mode, so it must never be matched.
step7="$(awk '/^## GitHub$/{g=1; next} g && /^## /{exit} g && /^### Step 7 — Confirm$/{on=1} on{print}' "$DOC")"
HEADLESS_MSG='Issue is enriched. Headless run — this session applied no dispatch label; dispatch is left to whatever launched it.'
BATCH="$ROOT/commands/enrich-batch.md"

if [[ -n "$step7" ]]; then
  pass "the GitHub section has a Step 7"
else
  fail "the GitHub section has a Step 7"
fi

# shellcheck disable=SC2016  # backticked markdown is doc text, not an expansion
if grep -qF -- '- Under `--headless`' <<< "$step7"; then
  pass "GitHub Step 7 has a --headless bullet"
else
  fail "GitHub Step 7 has a --headless bullet"
fi

if grep -qF -- "$HEADLESS_MSG" <<< "$step7"; then
  pass "the headless bullet prints the no-dispatch-label line"
else
  fail "the headless bullet prints the no-dispatch-label line" "expected: $HEADLESS_MSG"
fi

# shellcheck disable=SC2016  # as above: doc text
if grep -qF -- '- Without `--headless`: "Issue is ready — run `/gh:implement $ISSUE` to trigger the agent-workflow."' <<< "$step7"; then
  pass "the /gh:implement closing line is scoped to non-headless runs"
else
  fail "the /gh:implement closing line is scoped to non-headless runs"
fi

# shellcheck disable=SC2016  # as above: doc text
if grep -qF 'Step 7 ends with "run `/gh:implement`"' "$BATCH"; then
  fail "enrich-batch no longer says Step 7 always ends with /gh:implement"
else
  pass "enrich-batch no longer says Step 7 always ends with /gh:implement"
fi
```

- [ ] **Step 2: Run it and watch the new assertions fail**

Run: `bash tests/run-enrich-headless-doc-tests.sh`
Expected: exit 1; the four new assertions after "the GitHub section has a Step 7" fail; every pre-existing assertion still passes.

- [ ] **Step 3: shellcheck**

Run: `shellcheck -x -e SC1091 tests/run-enrich-headless-doc-tests.sh`
Expected: no output.

### Task 2: Headless line in GitHub Step 7

**Files:** `commands/enrich.md`

- [ ] **Step 1: Edit the GitHub section's Step 7 bullets**

In the `## GitHub` section's `### Step 7 — Confirm` (not Forgejo's), replace the last bullet:

```markdown
- "Issue is ready — run `/gh:implement $ISSUE` to trigger the agent-workflow."
```

with:

```markdown
- Under `--headless`, in place of the line below — and in place of the
  workflow-file line above, whose warning text is still printed:
  "Issue is enriched. Headless run — this session applied no dispatch label; dispatch is left to whatever launched it."
  Do not print `/gh:implement`: the autopilot driver applies the dispatch
  labels itself (or, on an enrich-only repo, leaves them to `bridge dispatch`),
  and `/enrich-batch` leaves dispatch to its own session. A headless `size:l`
  escalation keeps its own line above.
- Without `--headless`: "Issue is ready — run `/gh:implement $ISSUE` to trigger the agent-workflow."
```

Keep the headless message on a single line (the test greps it with `-F`).

- [ ] **Step 2: Confirm the Forgejo Step 7 is untouched**

Run: `git diff commands/enrich.md`
Expected: one hunk, inside the `## GitHub` section only.

### Task 3: Unstale the enrich-batch note

**Files:** `commands/enrich-batch.md`

- [ ] **Step 1: Edit the Scope boundary paragraph**

Under `### Scope boundary`, replace:

```markdown
`/enrich`'s Step 7 ends with "run `/gh:implement`". Do not relay that as a
next step.
```

with:

```markdown
`/enrich --headless` does not print a dispatch step, but if a subagent's report
mentions `/gh:implement` anyway, do not relay that as a next step.
```

(Keep the rest of that paragraph — the "Close with **Notes for the implement session**…" sentence — unchanged. If the existing line break falls differently, match on the sentence text, not the wrapping.)

### Task 4: Full suite

**Files:** none (verification only)

- [ ] **Step 1: Run the doc test**

Run: `bash tests/run-enrich-headless-doc-tests.sh`
Expected: exit 0, `failed: 0`.

- [ ] **Step 2: Run the whole Layer-1 suite and lint**

Run: `just test && just lint`
Expected: both exit 0.
