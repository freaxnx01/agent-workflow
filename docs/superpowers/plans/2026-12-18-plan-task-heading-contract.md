# Plan task-heading contract — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `/enrich` states the `## Task N` / `### Task N` heading contract that `classify-turns.sh` and three other readers depend on, gates a zero-task plan at enrich time, and `/ai-funnel` counts exactly what `classify-turns.sh` counts (#334).

**Architecture:** Docs-and-tooling only. `commands/enrich.md` gains a contract paragraph plus a one-line `grep -cE` gate in both Step 4 sections (GitHub, Forgejo). A new Layer-1 doc test pins that text. `scripts/lib/ai-funnel.sh`'s jq `tasks` regex widens from h3 to h2/h3 (matching `classify-turns.sh:129`), and `loose_tasks` now means "looks like a task but scores zero" (`# Task N`, `### 1. …`). Docs that say `## Task N` scores zero are corrected.

**Tech Stack:** Markdown, Bash 5 (`set -euo pipefail`, `IFS=$'\n\t'`), jq, Layer-1 tests under `tests/`.

**Spec:** [`docs/superpowers/specs/2026-12-18-plan-task-heading-contract-design.md`](../specs/2026-12-18-plan-task-heading-contract-design.md)

## Global Constraints

- The counted shape is exactly `^#{2,3} Task [0-9]+` (`scripts/classify-turns.sh:129`). Do not change `classify-turns.sh`, `check-plan-coverage.sh`, `scripts/lib/plan-size.sh`, or any `.github/workflows/` file.
- `commands/enrich.md` must not gain any `$0`, `$1`, … `$9` or `$ARGUMENTS` token in new text: Claude Code substitutes positional arguments in command files. Use `<plan-file>` placeholders.
- Edit **both** Step 4 sections of `commands/enrich.md` (GitHub `### Step 4 — Write implementation plan` near line 357, Forgejo near line 957) identically.
- No CHANGELOG edit (git-cliff generates it from the commit).
- Must pass `bash tests/run-all.sh` and `shellcheck -x -e SC1091` on every changed `.sh`.

## Review Focus

- Both Step 4 copies carry the same contract paragraph and gate; the doc test fails if either is missing.
- `/ai-funnel`'s `budget` tier for a `## Task N` plan now equals what `classify-turns.sh` would pick for the same body.
- The ai-funnel miscount warning no longer calls `## Task N` wrong.

---

### Task 1: State the heading contract and gate in `/enrich` Step 4

**Files:** `commands/enrich.md`, `tests/run-enrich-plan-headings-doc-tests.sh`

- Create: `tests/run-enrich-plan-headings-doc-tests.sh`
- Modify: `commands/enrich.md` — both `### Step 4 — Write implementation plan` sections

- [ ] **Step 1: Write the failing test**

Create `tests/run-enrich-plan-headings-doc-tests.sh` (mode 755). It is picked up by `tests/run-all.sh` automatically (`find … -name 'run-*-tests.sh'`).

```bash
#!/usr/bin/env bash
#
# run-enrich-plan-headings-doc-tests.sh — Layer-1 checks that both Step 4
# sections of commands/enrich.md state the task-heading contract that
# classify-turns.sh, check-plan-coverage.sh, plan-size.sh and Step 6 read,
# and carry the zero-task gate (#334).
#
# Usage: tests/run-enrich-plan-headings-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$ROOT/commands/enrich.md"

PASS=0
FAIL=0
FAIL_NAMES=()

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}

# step4 N — print the Nth "### Step 4 — Write implementation plan" section.
step4() {
  awk -v want="$1" '
    /^### Step 4 — Write implementation plan$/ { n++; on = (n == want); next }
    on && /^###? / { exit }
    on { print }' "$DOC"
}

# check SECTION_NAME TEXT NAME PATTERN — assert fixed-string PATTERN in TEXT.
check() {
  local where="$1" text="$2" name="$3" pattern="$4"
  if grep -qF -- "$pattern" <<< "$text"; then
    pass "$where: $name"
  else
    fail "$where: $name" "no match for: $pattern"
  fi
}

for idx in 1 2; do
  where="Step 4 #$idx"
  text="$(step4 "$idx")"
  if [[ -z "$text" ]]; then
    fail "$where exists" "fewer than $idx Step 4 sections in $DOC"
    continue
  fi
  check "$where" "$text" "states the contract heading" '**Task headings are a contract'
  check "$where" "$text" "names ## Task N"              '`## Task N`'
  check "$where" "$text" "names ### Task N"             '`### Task N`'
  check "$where" "$text" "names classify-turns.sh"      'classify-turns.sh'
  check "$where" "$text" "names check-plan-coverage.sh" 'check-plan-coverage.sh'
  check "$where" "$text" "names plan-size.sh"           'plan-size.sh'
  check "$where" "$text" "names ### 1. as zero"         '`### 1. …`'
  check "$where" "$text" "carries the gate"             "grep -cE '^#{2,3} Task [0-9]+' \"<plan-file>\""
  if grep -qE '\$[0-9]|\$ARGUMENTS' <<< "$text"; then
    fail "$where: no positional-argument tokens" "Claude Code would substitute them"
  else
    pass "$where: no positional-argument tokens"
  fi
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'; printf '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
```

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/run-enrich-plan-headings-doc-tests.sh`
Expected: FAIL on "states the contract heading", "names plan-size.sh", "names ### 1. as zero", "carries the gate" in both sections.

- [ ] **Step 3: Add the contract paragraph and gate to both Step 4 sections**

In each `### Step 4 — Write implementation plan` section of `commands/enrich.md`, insert directly **before** the paragraph starting `**Every task carries a \`**Files:**\` line`:

````markdown
**Task headings are a contract — `## Task N` or `### Task N`, nothing else.**
Each task heading is h2 or h3, then the literal word `Task`, a space and a number:
`### Task 3 — Wire the button`. Four readers depend on that exact shape:
`scripts/classify-turns.sh` sizes the turn budget from it,
`scripts/check-plan-coverage.sh` grades the PR against it,
`scripts/lib/plan-size.sh` picks the `size:*` label from it, and Step 6's
`**Files:**` check walks it. Anything else — `### 1. …`, `## Step 1`,
`#### Task 1`, a plain numbered list — counts as **zero** tasks, and the run gets
the default budget however large the plan is: `game-wipfelkratzer#17` ran out of
turns twice on a five-task plan counted as zero, $1.91 and no PR (#334). Tell
writing-plans this rule explicitly, then check the committed plan file:

```bash
grep -cE '^#{2,3} Task [0-9]+' "<plan-file>"
```

If it prints `0`, rewrite the task headings to `### Task N` and commit again
before Step 5.

````

The two sections must end up with identical inserted text.

- [ ] **Step 4: Run tests**

Run: `bash tests/run-enrich-plan-headings-doc-tests.sh && bash tests/run-all.sh`
Expected: all pass (the existing enrich doc tests included).

- [ ] **Step 5: Commit**

```bash
git add commands/enrich.md tests/run-enrich-plan-headings-doc-tests.sh
git commit -m "docs(enrich): state the plan task-heading contract and gate zero-task plans (#334)"
```

---

### Task 2: Make `/ai-funnel` count what `classify-turns.sh` counts

**Files:** `scripts/lib/ai-funnel.sh`, `tests/fixtures/ai-funnel-graphql.json`, `tests/run-ai-funnel-tests.sh`, `commands/ai-funnel.md`, `commands/gh/implement.md`

- Modify: `scripts/lib/ai-funnel.sh:127-131` (comment), `:150-151` (regexes), `:219-221` (comment), `:294-308` (report text)
- Modify: `tests/fixtures/ai-funnel-graphql.json` — bodies of issues 105 and 106
- Modify: `tests/run-ai-funnel-tests.sh:104-106`
- Modify: `commands/ai-funnel.md:69-77`, `commands/gh/implement.md:57`

**Interfaces:**
- Produces: `tasks` (count of `^#{2,3} Task [0-9]+`) and `loose_tasks` (count of `^# Task [0-9]+` or `^#{2,3} [0-9]+[.)] `) per shaped record. Field names unchanged; `miscounted` / `budget` formulas unchanged.

- [ ] **Step 1: Write the failing tests**

In `tests/fixtures/ai-funnel-graphql.json`:
- issue **105** `"body"` → `"## Implementation Plan\n\n## Task 1 — a\n\n## Task 2 — b\n"` (issue 105 is only used for `shipped_prs`; its plan was the same two tasks at h3).
- issue **106** `"body"` → `"## Implementation Plan\n\n# Task 1 — one\n\n### 2. two\n\n### 3. three\n"`, and its `"title"` → `"task headings classify-turns.sh cannot count — scores zero"`.

In `tests/run-ai-funnel-tests.sh`, replace lines 104-106 with:

```bash
assert_eq "$(shaped_of 101 tasks)"       "3" "### Task N headings are counted"
assert_eq "$(shaped_of 105 tasks)"       "2" "## Task N headings are counted too, as classify-turns.sh:129 does"
assert_eq "$(shaped_of 106 tasks)"       "0" "# Task N and ### N. score zero, as classify-turns.sh does"
assert_eq "$(shaped_of 106 loose_tasks)" "3" "the uncountable task-like headings are counted separately so they can be reported"
assert_eq "$(shaped_of 105 loose_tasks)" "0" "## Task N is not also counted as a loose task"
```

Keep the existing `shaped_of 101 loose_tasks` = `0` assertion and the issue-106 end-to-end `miscounted`/`floor (50)` assertions (lines ~130-132) unchanged — they must still pass.

- [ ] **Step 2: Run to verify they fail**

Run: `bash tests/run-ai-funnel-tests.sh`
Expected: FAIL on `shaped_of 105 tasks` (gets 0), and on `shaped_of 106 loose_tasks` (gets 1).

- [ ] **Step 3: Implement**

`scripts/lib/ai-funnel.sh`:
- line 150: `tasks: ($body | [match("(?m)^#{2,3} Task [0-9]+"; "g")] | length),`
- line 151: `loose_tasks: ($body | [match("(?m)^(# Task [0-9]+|#{2,3} [0-9]+[.)] )"; "g")] | length),`
- comment at 127-131: `tasks` counts `## Task N` / `### Task N` exactly as `classify-turns.sh` does; `loose_tasks` counts headings that look like tasks but score zero there (`# Task N`, `### 1. …`) — #297, #334.
- comment at ~219: "a plan whose task headings classify-turns.sh cannot count".
- report text ~294-308: caption "Counted from `## Task N` / `### Task N` headings under `## Implementation Plan`, exactly as `classify-turns.sh` counts them."; miscount note "> The task headings are not `## Task N` or `### Task N` (e.g. `# Task N`, `### 1. …`), so `classify-turns.sh` scores them"; row text "task-like heading(s) it cannot count".

`commands/ai-funnel.md`:
- "Turn budget" bullet: `## Task N` / `### Task N` headings counted exactly as `classify-turns.sh` counts them.
- "## The #297 warning" paragraph: headings that are not `## Task N` / `### Task N` — `# Task N`, `### 1. …` — score zero; the contract is stated in `/enrich` Step 4 (#334).

`commands/gh/implement.md:57`: "sizes the turn budget from the `## Task N` / `### Task N` headings under it."

- [ ] **Step 4: Run tests and lint**

Run: `bash tests/run-ai-funnel-tests.sh && bash tests/run-all.sh && shellcheck -x -e SC1091 scripts/lib/ai-funnel.sh tests/run-ai-funnel-tests.sh`
Expected: all pass; the "plan(s) will be miscounted" report assertions still pass.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/ai-funnel.sh tests/fixtures/ai-funnel-graphql.json tests/run-ai-funnel-tests.sh commands/ai-funnel.md commands/gh/implement.md
git commit -m "fix(ai-funnel): count ## Task N like classify-turns.sh and flag numbered headings (#334)

Closes #334"
```
