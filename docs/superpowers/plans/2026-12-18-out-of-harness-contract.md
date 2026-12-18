# Out-of-harness Implementation Contract — Implementation Plan (#320)

> **For agentic workers:** Implement task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a fourth implementation-contract variant, `out-of-harness`. It covers a source change in a repo that has a test harness, where no configured test target reaches the changed files. `/enrich` records that fact with a fixed marker, and the contract selector reads the marker.

**Architecture:** This is a documentation-product change. The edits are in `commands/gh/implementation-contract.md` (new rule 5, fallback renumbered to rule 6, new trap entry, new variant body), `commands/enrich.md` (the marker paragraph, in both the GitHub and the Forgejo Step 4), and two count-free rewordings in `commands/gh/{implement,assign}.md`. A new Layer-1 doc test drives all of it. `tests/run-all.sh` discovers the test automatically.

**Tech Stack:** Bash 5 (`set -euo pipefail`), `grep -F`, Markdown.

**Spec:** `docs/ai-notes/specs/2026-12-18-out-of-harness-contract-design.md`

## Global Constraints

- Do **not** change the code variant's text. `tests/run-build-agent-prompt-tests.sh:93-95` asserts on `TDD Required`, `Commit and push after every task` and `Open the draft PR after the first`.
- Do **not** change the docs-only or buildless bodies. The change is additive.
- Do **not** hand-edit `CHANGELOG.md`. git-cliff generates it (`cliff.toml`).
- The marker string is exactly `**Out of harness reach:**`, the same in every file.
- Cite the consumer repo as `BI-ArchiveUploader#259` / `#261`, as the issue does.

---

### Task 1: Failing doc test

**Files:** `tests/run-implementation-contract-doc-tests.sh`

- [ ] **Step 1: Write the failing test**

Create `tests/run-implementation-contract-doc-tests.sh` and make it executable (`chmod +x`):

```bash
#!/usr/bin/env bash
#
# run-implementation-contract-doc-tests.sh — Layer-1 checks on the
# implementation-contract rule and variants (#320). Asserts the out-of-harness
# variant exists with its selection rule, disqualifiers, trap examples and a
# body that does not claim the repo is buildless; that /enrich documents the
# marker the rule reads; and that the code variant still carries the strings
# run-build-agent-prompt-tests.sh depends on.
#
# Usage: tests/run-implementation-contract-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONTRACT="$ROOT/commands/gh/implementation-contract.md"
ENRICH="$ROOT/commands/enrich.md"
IMPLEMENT="$ROOT/commands/gh/implement.md"
ASSIGN="$ROOT/commands/gh/assign.md"
MARKER='**Out of harness reach:**'

PASS=0
FAIL=0
FAIL_NAMES=()

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  return 0
}

# has NAME FILE FIXED-STRING — assert the file contains the string.
has() {
  if grep -qF -- "$3" "$2"; then pass "$1"; else fail "$1"; fi
}

# lacks NAME FILE FIXED-STRING — assert the file does not contain the string.
lacks() {
  if grep -qF -- "$3" "$2"; then fail "$1"; else pass "$1"; fi
}

# section FILE HEADING — print the lines from HEADING up to the closing
# "Replace `<N>` ..." line. Not "up to the next ## ": the variant body itself
# contains "## " headings inside its code fence.
section() {
  awk -v h="$2" '$0 == h {p=1; print; next} p && /^Replace `<N>`/ {exit} p' "$1"
}

# --- selection rule ---
has "contract lists the out-of-harness variant" "$CONTRACT" '**out-of-harness**'
has "rule 5 is the out-of-harness rule" "$CONTRACT" '5. **Change is out of harness reach**'
has "fallback is renumbered to rule 6" "$CONTRACT" '6. **Anything else, including ambiguity → code.**'
has "rule reads the enrich marker" "$CONTRACT" "$MARKER"
has "disqualifier: merely omitting tests" "$CONTRACT" 'merely *omits* tests'
has "disqualifier: mixed change" "$CONTRACT" '**Mixed change.**'
has "frontmatter names four variants" "$CONTRACT" 'docs-only, buildless, and out-of-harness variants'

# --- trap list ---
has "trap list counts five" "$CONTRACT" 'Five traps worth naming'
has "trap names BI-ArchiveUploader#259" "$CONTRACT" 'BI-ArchiveUploader#259'
has "trap names #261" "$CONTRACT" '#261'

# --- variant body ---
body="$(mktemp)"
trap 'rm -f "$body"' EXIT
section "$CONTRACT" '## Out-of-harness variant' > "$body"
has "out-of-harness body exists" "$body" '## Implementation contract — change outside the test harness'
has "body says the repo has a harness" "$body" 'does** have a test harness'
lacks "body does not claim no test runner" "$body" 'no test runner'
lacks "body does not claim buildless" "$body" 'buildless repo'
has "body forbids new test infrastructure" "$body" 'do not add a test project'
has "body keeps before/after evidence" "$body" '**BEFORE:**'
has "body keeps git diff --name-only" "$body" 'git diff --name-only'
has "body keeps turn budget section" "$body" '## Turn budget discipline — non-negotiable'

# --- code variant unchanged (run-build-agent-prompt-tests.sh:93-95) ---
has "code variant keeps TDD Required" "$CONTRACT" 'TDD Required'
has "code variant keeps push rule" "$CONTRACT" 'Commit and push after every task'
has "code variant keeps draft-PR rule" "$CONTRACT" 'Open the draft PR after the first'

# --- /enrich records the marker ---
marker_count="$(grep -cF -- "$MARKER" "$ENRICH" || true)"
if (( marker_count >= 2 )); then
  pass "enrich documents the marker in GitHub and Forgejo Step 4"
else
  fail "enrich documents the marker in GitHub and Forgejo Step 4"
fi

# --- no stale variant counts ---
lacks "implement.md has no variant count" "$IMPLEMENT" 'the two contract'
lacks "assign.md has no variant count" "$ASSIGN" 'the two contract'

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
```

- [ ] **Step 2: Run it and confirm it fails for the right reason**

Run: `bash tests/run-implementation-contract-doc-tests.sh`
Expected: exit 1. The rule, trap, body, enrich and count assertions fail. Only the three "code variant keeps …" assertions pass, because those strings already exist. Every assertion about new text must fail.

- [ ] **Step 3: shellcheck**

Run: `shellcheck -x -e SC1091 tests/run-implementation-contract-doc-tests.sh`
Expected: no output.

- [ ] **Step 4: Commit and push**

```bash
git add tests/run-implementation-contract-doc-tests.sh
git commit -m "test(contract): add failing doc test for the out-of-harness variant (#320)"
git push
```

---

### Task 2: Contract rule, trap and variant body

**Files:** `commands/gh/implementation-contract.md`

- [ ] **Step 1: Frontmatter and intro**

Line 2 becomes:

```markdown
description: The implementation contract posted onto an issue before dispatch — code (TDD), docs-only, buildless, and out-of-harness variants
```

Lines 6-7 ("Three variants; **pick exactly one** …") become:

```markdown
to a coding agent. Four variants; **pick exactly one** using the rule below, and say
which one you picked and why before posting it.
```

- [ ] **Step 2: Insert rule 5 and renumber the fallback**

Replace the current rule 5 block (lines 47-48):

```markdown
5. **Anything else, including ambiguity → code.** Defaulting to TDD is the safe
   direction: a spurious test costs less than a silently untested change.
```

with:

```markdown
5. **Change is out of harness reach** → **out-of-harness**. The repo has a test
   runner, so rule 4 did not fire, but the issue records that *this change's*
   files sit outside every configured test target. Both of:
   - The issue body contains a line starting with the marker
     `**Out of harness reach:**` that names the changed files and why no test
     target reaches them. `/enrich` writes it into the plan header when it plans
     a change with no failing-test step in a tested repo.
   - The issue's plan contains no "Write the failing test" step.

   Disqualifiers. Any one of them drops through to rule 6:
   - **No marker.** An issue that merely *omits* tests, or whose plan has no
     test step without saying why, is not this case. Missing tests are what the
     code contract exists to catch.
   - **An AC mandates tests**, e.g. "new tests cover X" or "the suite passes with
     a new test for Y".
   - **Mixed change.** The marker covers only some of the changed files, or the
     plan also edits files a test target does reach. Use code: the reachable part
     gets its test, and the agent names the untested files in the PR.

6. **Anything else, including ambiguity → code.** Defaulting to TDD is the safe
   direction: a spurious test costs less than a silently untested change.
```

- [ ] **Step 3: Update the trap list**

- Change `Four traps worth naming:` to `Five traps worth naming:`.

- In the existing last trap, change `- Rule 5 used to be rule 4, and it silently swallowed buildless repos:` to `- The fallback (now rule 6) used to be rule 4, and it silently swallowed buildless repos:`.

- Append this trap after it:

```markdown
- Rule 4 is a **whole-repo** test, and a tested repo can still contain files no
  harness reaches. `BI-ArchiveUploader` has xUnit, bUnit and three Pester
  suites, so rule 4 never fires there. Two issues from the same day fell through
  to code anyway:
  - `BI-ArchiveUploader#259` guards a `just lint-yaml` recipe and changes only
    `justfile` and `AGENT-NOTES.md`. The only CI job that runs Pester has no
    `just` installed, so a Pester test shelling out to `just` would fail in the
    one place it runs.
  - `#261` resolves `<BaseConfig>` inheritance in a console tool that has no test
    project. Its spec deliberately added none, because the logic it calls is
    already covered by `BaseConfigResolverTests`.

  In both, the code contract contradicted the issue's own approved plan, and the
  agent had to pick which instruction to disobey, unattended and invisibly. Both
  were dispatched with a per-issue superseding comment instead. Rule 5 exists to
  catch them before dispatch. It keys on `/enrich`'s explicit marker, not on the
  absence of a test step, so a plan that merely forgot its tests still gets code.
```

- [ ] **Step 4: Add the variant body**

Insert this section after the `## Buildless variant` section's closing fence and before `Replace \`<N>\` with the actual issue number.`:

````markdown
## Out-of-harness variant

Source changes in a repo that **does** have a test harness, where no configured
test target reaches the changed files. The evidence discipline is buildless's,
but this variant does **not** claim the repo is untested. The claim is scoped to
this change.

Fill the `<...>` placeholders from the issue's `**Out of harness reach:**` line
and its plan before posting. If the plan has no verification commands, that is a
gap in the plan: say so and stop, rather than posting a contract with nothing to
verify against.

```bash
gh issue comment <N> --body "## Implementation contract — change outside the test harness

This repo **does** have a test harness, but the files this change edits
(<files>) are outside every configured test target: <why no test target reaches
them>. The standard TDD contract does **not** apply to them. To reach them,
do not add a test project, test framework or other new test infrastructure, and
do not modify existing tests. A PR that does is wrong and will be rejected.

If the plan names an existing test that already covers the logic this change
calls, run it and paste its output. Do not duplicate it.

The equivalent evidence requirement still holds — verify with commands, not
assertions:

- **BEFORE:** run the plan's verification commands and paste the output showing
  the pre-change state (expect: <expected before-state>).
- **AFTER:** run the same commands and paste the output showing the AC is
  satisfied (expect: <expected after-state>).

Your PR description must include:

- The before/after output of **every** verification command
- \`git diff --name-only\` output confirming only the files the Acceptance
  Criteria names were changed
- One line restating why these files are out of harness reach, so the reviewer
  can check the claim

If the plan lists a manual check, do **not** claim you ran it. List it in the PR
description as the outstanding human verification step.

If a stated acceptance criterion contradicts what you actually observe in the
repo, do **not** bend the implementation to satisfy the wrong number. Implement
what the plan's concrete deliverable specifies and document the discrepancy in
the PR description.

## Turn budget discipline — non-negotiable

You are running with a finite turn budget and a wall-clock cap in an unattended
pipeline, and either can end the run without warning. Anything that has not been
**pushed** is lost — the runner is discarded, so a commit that never left it
counts for exactly as much as an unsaved edit.

- **Commit and push as soon as a step's verification commands pass** — do not
  batch every task into one final push. A local commit dies with the runner.
- **Open the draft PR after the first task, not at the end** — with
  \`gh pr create --draft\`, never ready-for-review, since \`find-pipeline-pr.sh\`
  selects only drafts (#322) — and note in its
  description which tasks are done. A truncated run then leaves reviewable work
  rather than nothing.
- **Trust the plan's line numbers and diffs.** Only re-read a file if a step's
  actual command output contradicts what the plan expected.

Do not \"improve\" adjacent code that the Acceptance Criteria does not name."
```
````

- [ ] **Step 5: Run the doc test**

Run: `bash tests/run-implementation-contract-doc-tests.sh`
Expected: every rule, trap, body and code-variant assertion passes. Only the three assertions owned by Tasks 3 and 4 still fail: the enrich marker and the two stale-count assertions.

- [ ] **Step 6: Commit and push, then open the draft PR**

```bash
git add commands/gh/implementation-contract.md
git commit -m "feat(contract): add out-of-harness variant for untestable changes in tested repos (#320)"
git push
```

---

### Task 3: `/enrich` records the marker

**Files:** `commands/enrich.md`

- [ ] **Step 1: Add the paragraph in both Step 4 sections**

In the GitHub section, insert this paragraph directly before `**Do not stop at writing-plans' own handoff prompt — don't even print it.**` (around line 373). In the Forgejo section, insert it before the same sentence (around line 973):

```markdown
**A plan with no failing-test step in a tested repo must say why.** If the repo
has a test runner but the plan deliberately contains no "Write the failing test"
step, because no configured test target reaches the changed files, put one line
in the plan header, under the Goal/Architecture lines:

`**Out of harness reach:** <changed files> — <why no test target reaches them>`

`/gh:implement` reads exactly this marker to pick the out-of-harness contract
(`commands/gh/implementation-contract.md`, rule 5). Without it the issue gets the
code contract, which demands a failing test the plan has no way to write
(BI-ArchiveUploader#259, #261). In quick mode, also record the decision as an
Assumption, with the `file:line` evidence: the CI job that lacks the tool, the
project with no test target. Never write the marker merely because the plan
forgot its tests.
```

- [ ] **Step 2: Run the doc test**

Run: `bash tests/run-implementation-contract-doc-tests.sh`
Expected: the enrich-marker assertion passes. Only the two stale-count assertions fail.

- [ ] **Step 3: Commit and push**

```bash
git add commands/enrich.md
git commit -m "docs(enrich): record the out-of-harness marker for untestable plans (#320)"
git push
```

---

### Task 4: Drop stale variant counts

**Files:** `commands/gh/implement.md`, `commands/gh/assign.md`

- [ ] **Step 1: Reword both**

In `commands/gh/implement.md` (lines 139-140) and `commands/gh/assign.md` (lines 34-35), replace:

```markdown
That file is the single source of truth for both the rule and the two contract
bodies — do not restate either here.
```

with:

```markdown
That file is the single source of truth for both the rule and every contract
body — do not restate either here.
```

- [ ] **Step 2: Run the doc test**

Run: `bash tests/run-implementation-contract-doc-tests.sh`
Expected: `failed: 0`, exit 0.

- [ ] **Step 3: Commit and push**

```bash
git add commands/gh/implement.md commands/gh/assign.md
git commit -m "docs(gh): stop counting contract variants in implement and assign (#320)"
git push
```

---

### Task 5: Full verification

**Files:** none (verification only)

- [ ] **Step 1: Full Layer-1 suite**

Run: `bash tests/run-all.sh`
Expected: exit 0. This includes `run-build-agent-prompt-tests.sh` (code variant strings) and the new doc test.

- [ ] **Step 2: Lint**

Run: `mapfile -t f < <(find scripts tests -type f -name '*.sh' | sort); shellcheck -x -e SC1091 "${f[@]}"`
Expected: no output.

- [ ] **Step 3: Scope check**

Run: `git diff --name-only origin/main...HEAD`
Expected: exactly `commands/enrich.md`, `commands/gh/assign.md`, `commands/gh/implement.md`, `commands/gh/implementation-contract.md`, `tests/run-implementation-contract-doc-tests.sh`.

- [ ] **Step 4: Update the draft PR description** with the task status and the RED/GREEN evidence from Tasks 1 and 4.
