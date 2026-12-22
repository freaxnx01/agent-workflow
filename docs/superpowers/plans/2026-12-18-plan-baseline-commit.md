**Record the baseline commit in enrich plans — Implementation Plan (#274)**

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make every plan written by `/enrich` and `/enrich-phased` open its Global Constraints with a `Baseline is origin/main at <sha>` line plus a drift-check command, and make `/enrich` Step 6 refuse to write a body whose inlined plan lacks it.

**Architecture:** This changes prompts only, in `commands/enrich.md` and `commands/enrich-phased.md`. A new Layer-1 doc test, `tests/run-enrich-baseline-doc-tests.sh`, pins the wording. `tests/run-all.sh` discovers it automatically.

**Tech Stack:** Markdown command prompts, Bash 5, awk, grep.

**Spec:** [`docs/superpowers/specs/2026-12-18-plan-baseline-commit-design.md`](../specs/2026-12-18-plan-baseline-commit-design.md)

### Global Constraints

- **Baseline is `origin/main` at `4bd72428968b9abc67e44117759bae208c0e32aa`.** Before implementing, check the plan
  still applies: `git log --oneline 4bd72428968b9abc67e44117759bae208c0e32aa..origin/main -- . ':!docs/superpowers/specs' ':!docs/superpowers/plans'`
  — empty output means nothing outside the enrichment docs has changed since the
  plan was written; otherwise re-read the files the listed commits touch.
- Commands resolve the baseline with exactly `git fetch origin && git merge-base HEAD origin/main`.
- The line written into plans has exactly this template. `<sha>` is the full 40-hex SHA, and `<specs-dir>`/`<plans-dir>` are the dirs Step 4 resolved:

  ```markdown
  - **Baseline is `origin/main` at `<sha>`.** Before implementing, check the plan
    still applies: `git log --oneline <sha>..origin/main -- . ':!<specs-dir>' ':!<plans-dir>'`
    — empty output means nothing outside the enrichment docs has changed since the
    plan was written; otherwise re-read the files the listed commits touch.
  ```

- Do not change `commands/gh/implement.md`, `commands/gh/implementation-contract.md`, any workflow file, or `CHANGELOG.md`, which git-cliff generates.
- Edits are surgical. Leave the surrounding Step 4/Step 6 prose alone.
- The test follows the repo prelude (`set -euo pipefail`, `IFS=$'\n\t'`). It never pipes into `grep -q`, which `tests/run-no-grep-q-pipe-tests.sh` forbids. Use `grep -q -- "$p" <<< "$text"` instead.
- `shellcheck -x -e SC1091` passes on the new test.

### Review Focus

- The Step 6 assertion must not use `producer | grep -q`, because it flakes under `pipefail`.
- The drift check must exclude the specs/plans dirs. Without that exclusion it is never empty, because the plan's own docs commit is always newer than the baseline.
- The baseline must come from `merge-base HEAD origin/main`, not `HEAD`. `HEAD` holds the unpushed spec commit.
- Both Step 4 sections in `enrich.md` (GitHub and Forgejo) and both Phase `plan` sections in `enrich-phased.md` carry the rule. Fixing only the first match is the likely miss.

---

### Task 1: Doc test plus the `/enrich` rule

**Files:** `tests/run-enrich-baseline-doc-tests.sh`, `commands/enrich.md`

- Create: `tests/run-enrich-baseline-doc-tests.sh`
- Modify: `commands/enrich.md`

**Interfaces:**
- Produces: the test file Task 2 extends, and the helper `nth_section FILE HEADING N`. It prints the body of the Nth occurrence of the exact line `HEADING`, up to the next line that starts with `### ` or `## `. `#### ` subsections stay inside, because Step 6's elision rules live in one of them.

- [ ] **Step 1: Write the failing test**

Create `tests/run-enrich-baseline-doc-tests.sh` (mode 755). Copy the header comment, the `pass`/`fail` counters and the summary/exit block from `tests/run-enrich-cost-rules-doc-tests.sh`. Exit codes: 0 all pass, 1 any failure. Assertions:

```bash
ENRICH="$ROOT/commands/enrich.md"

nth_section() {  # FILE HEADING N
  awk -v h="$2" -v n="$3" '
    $0 == h { c++; if (c == n) { on = 1; next } }
    on && /^(## |### )/ { exit }
    on { print }' "$1"
}

# check NAME TEXT PATTERN — fixed-string match of PATTERN in TEXT.
check() {
  if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1" "missing: $3"; fi
}

for n in 1 2; do
  label=$([[ $n == 1 ]] && echo GitHub || echo Forgejo)
  s4="$(nth_section "$ENRICH" '### Step 4 — Write implementation plan' "$n")"
  [[ -n "$s4" ]] && pass "$label Step 4 exists" || fail "$label Step 4 exists"
  check "$label Step 4 resolves the baseline with merge-base" "$s4" 'git fetch origin && git merge-base HEAD origin/main'
  check "$label Step 4 gives the baseline line" "$s4" '- **Baseline is `origin/main` at `<sha>`.**'
  check "$label Step 4 drift check excludes the docs dirs" "$s4" "git log --oneline <sha>..origin/main -- . ':!<specs-dir>' ':!<plans-dir>'"
  check "$label Step 4 tells writing-plans the baseline rule" "$s4" 'Tell writing-plans the baseline rule explicitly'
done

s6="$(nth_section "$ENRICH" '### Step 6 — Update the issue body' 1)"
check "Step 6 asserts the baseline line survives into the body" "$s6" 'Baseline is `origin/main` at `[0-9a-f]{40}`'
check "Step 6 elision still keeps Global Constraints" "$s6" 'Global Constraints'
if grep -qE -- '\| *grep -[a-zA-Z]*q' <<< "$(grep -F 'Baseline is' <<< "$s6")"; then
  fail "Step 6 baseline assertion does not pipe into grep -q"
else
  pass "Step 6 baseline assertion does not pipe into grep -q"
fi
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-enrich-baseline-doc-tests.sh`
Expected: exit 1. The `merge-base`, baseline-line, drift-check and Step 6 assertions fail. The "Step N exists" and "keeps Global Constraints" assertions pass.

- [ ] **Step 3: Add the rule to both Step 4 sections of `commands/enrich.md`**

Do this in the GitHub Step 4 (`### Step 4 — Write implementation plan` under `## GitHub`) and the Forgejo one (same heading under `## Forgejo`). Put a new paragraph right after the `**Files:**` paragraph, the one ending "Tell writing-plans this rule explicitly.", opening with **"The plan records the commit it was written against."** It contains:

- one sentence on why: a queued run implements a stale plan verbatim, and the contract tells the agent to trust line numbers (#274);
- a bash block holding `git fetch origin && git merge-base HEAD origin/main`, run before invoking writing-plans. Give one line each on why not `HEAD` (it carries the unpushed spec commit) and why not the post-push SHA (a file cannot contain its own commit's SHA);
- the line template from Global Constraints above, verbatim, stated as the first bullet of the plan's Global Constraints section;
- one sentence on why the specs/plans dirs are excluded (the plan's own docs commit lands after the baseline);
- the closing sentence `Tell writing-plans the baseline rule explicitly.`

- [ ] **Step 4: Add the Step 6 assertion in `commands/enrich.md`**

In GitHub Step 6, right after the `**Files:**` awk check paragraph ("If it prints a task, add the line…"), add a paragraph and block. It asserts that the inlined plan carries the baseline line and prints nothing when it does:

```bash
[[ $(sed -n '/^## Implementation Plan/,$p' <composed-body-file> \
     | grep -Ec '^- \*\*Baseline is `origin/main` at `[0-9a-f]{40}`\.\*\*') -ge 1 ]] \
  || echo "plan has no baseline line — add it (Step 4) to the plan file and the body"
```

State that the elision rules already keep Global Constraints, so an elided body passes too.

- [ ] **Step 5: Run the test and confirm it passes**

Run: `bash tests/run-enrich-baseline-doc-tests.sh`
Expected: exit 0, all ✓.

- [ ] **Step 6: Commit**

```bash
git add tests/run-enrich-baseline-doc-tests.sh commands/enrich.md
git commit -m "feat(enrich): record the baseline commit in the plan (#274)"
```

### Task 2: Same rule in `/enrich-phased`

**Files:** `tests/run-enrich-baseline-doc-tests.sh`, `commands/enrich-phased.md`

- Modify: `tests/run-enrich-baseline-doc-tests.sh`
- Modify: `commands/enrich-phased.md`

**Interfaces:**
- Consumes: `nth_section` and `check` from Task 1.

- [ ] **Step 1: Write the failing test**

Append to the test, before the summary block:

```bash
PHASED="$ROOT/commands/enrich-phased.md"
for n in 1 2; do
  label=$([[ $n == 1 ]] && echo GitHub || echo Forgejo)
  pp="$(nth_section "$PHASED" '### Phase `plan`' "$n")"
  [[ -n "$pp" ]] && pass "phased $label Phase plan exists" || fail "phased $label Phase plan exists"
  check "phased $label Phase plan requires the baseline line" "$pp" 'Baseline is `origin/main` at `<sha>`'
  check "phased $label Phase plan points at /enrich Step 4" "$pp" '`/enrich` Step 4'
done
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-enrich-baseline-doc-tests.sh`
Expected: exit 1. Only the four new "requires the baseline line" and "points at /enrich Step 4" checks fail.

- [ ] **Step 3: Edit both `### Phase \`plan\`` sections in `commands/enrich-phased.md`**

Add one sentence to step 2 of each list (the GitHub one around line 178, the Forgejo one around line 462). Resolve the baseline and open the plan's Global Constraints with the `- **Baseline is \`origin/main\` at \`<sha>\`.**` line, exactly as `/enrich` Step 4 specifies, since that is the source of truth for the command and template. Tell writing-plans explicitly.

- [ ] **Step 4: Run the test and confirm it passes**

Run: `bash tests/run-enrich-baseline-doc-tests.sh`
Expected: exit 0.

- [ ] **Step 5: Commit**

```bash
git add tests/run-enrich-baseline-doc-tests.sh commands/enrich-phased.md
git commit -m "feat(enrich-phased): record the baseline commit in the plan (#274)"
```

### Task 3: Full suite and lint

**Files:** none (verification only)

- [ ] **Step 1: Lint the new test**

Run: `shellcheck -x -e SC1091 tests/run-enrich-baseline-doc-tests.sh`
Expected: no output, exit 0.

- [ ] **Step 2: Run the full Layer-1 suite**

Run: `bash tests/run-all.sh`
Expected: exit 0. Pay particular attention to `run-no-grep-q-pipe-tests.sh`, `run-enrich-*-doc-tests.sh` and `run-plan-workflows-tests.sh`, which also read `commands/enrich.md`.
