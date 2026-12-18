# Correct the closing-reference premise (#303) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop the code and docs from claiming GitHub forms no closing-issue reference for `app/github-actions`-authored PRs. State the measured behaviour and the real causes instead, and give the `check-issue-link.sh` warning remedies that actually work.

**Architecture:** This changes text only, plus one warning string and its test. No detection logic changes. The `ClosedEvent.closer` union in `/ai-stats` and `/ai-funnel`, the body fallback in `find-pipeline-pr.sh`, and the linked/unlinked decision in `check-issue-link.sh` all stay exactly as they are.

**Tech Stack:** Bash, GitHub Actions YAML, Markdown. Tests use `tests/run-script-tests.sh` (`assert_contains` / `assert_not_contains`).

**Spec:** [`docs/superpowers/specs/2026-12-18-closing-reference-premise-design.md`](../specs/2026-12-18-closing-reference-premise-design.md)

## Global Constraints

- No corrected passage may attribute a missing closing reference to the PR **author** (`github-actions` vs. an App).
- Corrected passages cite #303 for the measured evidence.
- The measured facts to use when a passage needs them:
  - 192 of 199 `app/github-actions` PRs that carry a closing keyword do have the reference.
  - The ones without it were closed and never merged, had a malformed keyword, or (rarely) lost it after a merge that did close the issue (`agent-action-sandbox` #10 and #12).
  - No merged pipeline PR has been observed failing to close its issue.
- Do not change detection logic, jq filters, GraphQL queries or exit codes.
- Do not edit `docs/generated/software-factory-knowledge.md`. The `knowledge-bundle` workflow regenerates it.
- Do not change any `PIPELINE_APP_ID` wiring or the existing "Warn when no pipeline App token is configured" step (`agent-implement.yml:553-563`). The App token stays recommended for checks (#364). Only the claim that it fixes the closing reference goes.

## Review Focus

- **A doc passage still says the App token makes the reference form.** Expected: no passage ties the reference to the App. Task 5's `rg` sweep pins this.
- **The new warning still says `/ai-stats` will read the issue as "never shipped".** Expected: it does not, because the closer union counts a PR that closed the issue on merge. Pinned by an `assert_not_contains` in Task 1.
- **The warning text breaks the `::warning::` annotation.** It needs a single line with no unescaped `%` beyond the printf arguments. Expected: the output still starts with `::warning::`. The existing assertion stays.
- **The linked case starts warning.** Expected: no annotation. The existing `assert_equals ... "0"` stays untouched.
- **ADR-014's accepted text gets rewritten.** Expected: the original text stays, and a dated amendment follows it (Task 4).

---

### Task 1: Correct the `check-issue-link.sh` warning and header

**Files:** `scripts/check-issue-link.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: the same output contract (`linked=true|false`, a `::warning::` only when unlinked, the same exit codes).

- [ ] **Step 1: Change the test first.** In `tests/run-script-tests.sh`, in the section `check-issue-link — warn when the PR will not auto-close its issue (#303)` (around line 3921):
  - Rewrite the section's leading comment so it no longer says GitHub never forms the reference for a github-actions PR. Say instead that the reference is usually formed, can be missing (closed/reopened PR, malformed keyword, rarely after merge), and that the script warns so the operator can check (#303).
  - Replace the three warning-text assertions in the `CLOSING_REFS=''` case (`'will NOT close the issue'`, `'never shipped'`, `'PIPELINE_APP_ID'`) with these:

```bash
assert_contains     "$out" 'may not close the issue'      "warning names the merge risk"
assert_contains     "$out" 'Closes #307'                  "warning names the keyword to check"
assert_contains     "$out" 'gh pr edit 384 --body-file'   "warning names the re-parse remedy"
assert_contains     "$out" 'close the issue by hand'      "warning names the fallback"
assert_not_contains "$out" 'PIPELINE_APP_ID'              "warning does not blame the PR author"
assert_not_contains "$out" 'never shipped'                "warning does not claim /ai-stats misses it"
```

  Keep the `linked=false` and `::warning::` assertions, and leave every other case unchanged.

- [ ] **Step 2: Run the tests and confirm they fail.**
  Run: `just test`
  Expected: FAIL on `warning names the merge risk` (and the other new assertions).

- [ ] **Step 3: Change the warning in `scripts/check-issue-link.sh`.** Replace the `printf '::warning::…'` with this single-line message. The arguments are PR, issue, issue and PR, in that order:

```text
::warning::PR #%s has no closing-issue reference to #%s yet, so merging it may not close the issue. Check that the PR body says `Closes #%s` as a separate word, re-save the body (gh pr edit %s --body-file <file>) so GitHub re-parses it, or close the issue by hand after merging if it stays open.
```

  Rewrite the header comment (lines 3–19) to match. GitHub forms the reference by parsing the keyword, and normally does so for pipeline PRs whoever authored them. The header lists when the reference is missing:
  - a closed PR (closing it drops the reference);
  - a malformed keyword;
  - rarely, after a merge, even though the merge closed the issue.

  It also names `ClosedEvent.closer` as what `/ai-stats` reads, cites #303, and keeps the paragraph "This script only reports…".

- [ ] **Step 4: Run the tests and confirm they pass.**
  Run: `just test`
  Expected: PASS, the whole suite.

- [ ] **Step 5: Commit.**

```bash
git add scripts/check-issue-link.sh tests/run-script-tests.sh
git commit -m "fix(pipeline): stop blaming the PR author in the missing-link warning (#303)"
```

### Task 2: Correct the workflow step comments

**Files:** `.github/workflows/agent-implement.yml`
- Modify: `.github/workflows/agent-implement.yml` (comment lines only, around 1882-1886 and 2452-2456)

**Interfaces:**
- Consumes: Task 1's wording (the comment summarises what the script now says).
- Produces: nothing.

- [ ] **Step 1: Rewrite the comment on both `Check the PR will close its issue` steps** (around lines 1882–1886 and 2452–2456). Replace the sentence "GitHub does not form a closing-issue reference for a PR authored by the github-actions app, so `Closes #N` in a pipeline PR body is inert…" with this: GitHub usually forms the reference from the body's `Closes #N`, but it can be missing (closed/reopened PR, malformed keyword), and this step warns while there is still time to fix the body. Keep "Diagnostic only, never fatal." and the `(#303)` citation. Both comments say the same thing. Change only comment lines.

- [ ] **Step 2: Lint.**
  Run: `just lint`
  Expected: actionlint and shellcheck pass.

- [ ] **Step 3: Commit.**

```bash
git add .github/workflows/agent-implement.yml
git commit -m "docs(pipeline): correct the closing-reference premise in workflow comments (#303)"
```

### Task 3: Correct the script comments that repeat the premise

**Files:** `scripts/lib/ai-stats.sh`, `scripts/lib/ai-funnel.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: nothing. Comments only.

- [ ] **Step 1: Edit `scripts/lib/ai-stats.sh` lines 12–19.** Keep the union explanation. Replace "catches a PR authored by app/github-actions, for which GitHub forms NO closing reference — i.e. every PR this pipeline opens (#319)" with: catches a merged PR that closed the issue even when its closing reference is missing at read time. That happens after a PR was closed and reopened, and occasionally after a merge (#303, #319).

- [ ] **Step 2: Edit `scripts/lib/ai-funnel.sh` lines 91–98 the same way.** Keep the work-uploader #263/#328/#258 observation as an observation, but drop "GitHub forms no closing reference for a PR authored by `app/github-actions`, which is every PR this pipeline opens".

- [ ] **Step 3: Edit the find-pipeline-pr comment in `tests/run-script-tests.sh`** (around lines 3120–3124, "It is also the ONLY signal on a real pipeline run…"). Replace it with: the body fallback also covers a PR whose reference is missing (closed/reopened, malformed keyword; #303). Leave the fixture and the assertion as they are.

- [ ] **Step 4: Run the tests.**
  Run: `just test && just lint`
  Expected: PASS.

- [ ] **Step 5: Commit.**

```bash
git add scripts/lib/ai-stats.sh scripts/lib/ai-funnel.sh tests/run-script-tests.sh
git commit -m "docs(ai-stats): correct the closing-reference premise in script comments (#303)"
```

### Task 4: Correct the operator docs and amend ADR-014

**Files:** `commands/ai-stats.md`, `commands/ai-funnel.md`, `docs/COMMAND-CHEATSHEET.md`, `docs/DECISIONS.md`

**Interfaces:**
- Consumes: nothing.
- Produces: nothing.

- [ ] **Step 1: Edit `commands/ai-stats.md` (around line 48) and `commands/ai-funnel.md` (lines 55–59).** Describe `ClosedEvent.closer` as catching a merged PR that closed the issue even when the closing reference is missing at read time. Do not say github-actions PRs never get one.

- [ ] **Step 2: Edit `docs/COMMAND-CHEATSHEET.md`.**
  - **Around 196–202, "A PR that never linked its issue never counts".** If the merge closed the issue, the closer union counts it. A PR whose merge did not close the issue, with the issue then closed by hand, shows as *shipped by hand*. The warning's remedy is the one from Task 1, not `PIPELINE_APP_ID`.
  - **Around 206–208.** Same correction as Step 1.
  - **Around 216–218, the "Setting `PIPELINE_APP_ID`… so GitHub forms the closing reference" paragraph.** Keep the App recommendation, but give its real reason: required checks run on the PR (#364). Drop the closing-reference claim.
  - **Around 243–248, the re-triggering note.** Keep the empty-commit advice. Replace "GitHub never forms one for an `app/github-actions`-authored PR… nothing for a reopen to break" with: closing a PR drops its closing reference (observed on every closed, unmerged pipeline PR in #303's probe), so close/reopen can lose it, which is another reason to use the empty commit.

- [ ] **Step 3: Amend ADR-014 in `docs/DECISIONS.md`.** Leave its existing text untouched. Directly after its `### Consequences` list, before `## ADR-015`, add:

```markdown
**Amendment (2026-12-18, [#303](https://github.com/freaxnx01/agent-workflow/issues/303)):**
the consequence "Signal 2 is the only signal that ever fires" rested on a premise that
measurement did not confirm. 192 of 199 `app/github-actions`-authored PRs with a closing
keyword carry the reference, so Signal 1 normally fires on pipeline PRs too. Signal 2
stays required: the reference is missing on a closed PR, on a malformed keyword, and
occasionally after a merge. The decision itself is unchanged.
```

- [ ] **Step 4: Commit.**

```bash
git add commands/ai-stats.md commands/ai-funnel.md docs/COMMAND-CHEATSHEET.md docs/DECISIONS.md
git commit -m "docs: correct the closing-reference premise in operator docs, amend ADR-014 (#303)"
```

### Task 5: Sweep and verify

**Files:** none (verification only)

**Interfaces:**
- Consumes: Tasks 1–4.
- Produces: nothing.

- [ ] **Step 1: Sweep for leftovers.**
  Run:

```bash
rg -n -i "forms? no closing|does not form a closing|never forms one|no closing reference|GitHub forms the reference normally|so GitHub forms the closing reference" \
  scripts commands docs .github tests --glob '!docs/generated/**' --glob '!docs/superpowers/**'
```

  Expected: no output. If a hit is a genuine statement of the old premise, fix it in the owning file and amend that task's commit.

- [ ] **Step 2: Run the full suite and lint.**
  Run: `just test && just lint`
  Expected: both pass.
