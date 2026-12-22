# The plan task-heading contract: state it, gate it at enrich time, make ai-funnel agree — Design

Issue: #334

## Intent

The turn budget for an enriched issue is derived by counting task headings
(`scripts/classify-turns.sh:129`, `grep -cE '^#{2,3} Task [0-9]+'`). The same
shape is read by `scripts/check-plan-coverage.sh:95` (`/^###? Task [0-9]+/`),
`scripts/lib/plan-size.sh:42` and `/enrich`'s own Step 6 awk check
(`commands/enrich.md:668`). But `commands/enrich.md` never states the shape as a
contract: Step 4 mentions `### Task N` only in passing, for the `**Files:**` rule
(`commands/enrich.md:363`, `:963`). An enriching agent that writes `### 1. …` or a
numbered list gets a plan that looks complete and is counted as zero tasks.

## What the issue reported vs. what is still broken

- **Already fixed (#359, commit cf076c1, 2026-09-17):** `## Task N` headings are
  counted (`classify-turns.sh:124-129`), and a plan section with zero countable
  tasks prints a `warn:` line plus a `::warning::` annotation
  (`classify-turns.sh:133-143`). The issue's `## Task N — …` rows (#15 #16 #17
  #19) and its "report what it found" suggestion are covered by that change. The
  wipfelkratzer runs predate it or ran on an older pinned pipeline ref.
- **Still broken:**
  1. `commands/enrich.md` does not state the heading contract.
  2. `### N. …` and plain numbered lists still count as zero, and nothing at
     enrich time catches it. The Step 6 awk check only inspects headings that
     already match `###? Task N`, so a plan with no such heading passes it.
  3. `/ai-funnel` drifted from the contract: `scripts/lib/ai-funnel.sh:150-151`
     counts only `### Task N` and treats `## Task N` as "wrong level";
     `commands/ai-funnel.md:73-77` and `scripts/lib/ai-funnel.sh:294-305` say
     `## Task N` scores zero; `tests/run-ai-funnel-tests.sh:105` asserts that.
     `commands/gh/implement.md:57` names `### Task N` only.

## Goals

- `commands/enrich.md` Step 4 (GitHub and Forgejo copies) states the contract:
  each task heading is `## Task N` or `### Task N` — the literal word `Task`
  followed by a number — and names everything that reads it
  (`classify-turns.sh`, `check-plan-coverage.sh`, `plan-size.sh`, the Step 6
  check). It names the shapes that count as zero (`### 1. …`, `## Step 1`,
  numbered lists).
- Step 4 adds an enrich-time gate: after writing the plan, count matching
  headings in the committed plan file; zero means fix the plan before Step 5.
- `/ai-funnel` counts exactly what `classify-turns.sh` counts
  (`^#{2,3} Task [0-9]+`), and flags as "miscounted" the shapes that score zero
  but look like tasks: `# Task N` and `##`/`###` numbered headings (`### 1. …`).
- `commands/gh/implement.md:57` names both levels.

## Non-goals

- Widening `classify-turns.sh` to accept `### N. …`. Four readers agree on
  `###? Task N`; widening one would split them, and widening all four is a
  pipeline-interface change for every consumer.
- Making `classify-turns.sh` fail on zero tasks. It runs in every consumer's
  implement job; failing there blocks dispatches in other repos. The hard stop
  belongs at enrich time.
- Fixing the `$0` substitution in Step 6's awk (see Consequences).

## Design

### 1. Contract paragraph in Step 4 (both forges)

Insert, directly before the existing `**Every task carries a \`**Files:**\` line**`
paragraph in each Step 4, a paragraph headed
`**Task headings are a contract — \`## Task N\` or \`### Task N\`, nothing else.**`
It says: the literal word `Task`, a space, a number; h2 or h3; readers are
`scripts/classify-turns.sh` (turn budget), `scripts/check-plan-coverage.sh`
(merge gate), `scripts/lib/plan-size.sh` (`size:*` label) and the Step 6 check;
`### 1. …`, `## Step 1`, `#### Task 1` and plain numbered lists count as **zero**,
so the run gets the default budget however large the plan is (#334: two runs,
$1.91, no PR). Tell writing-plans this rule explicitly.

Then a gate block, written so it contains no `$0`/`$1` (Claude Code substitutes
positional arguments in command files):

```bash
grep -cE '^#{2,3} Task [0-9]+' "<plan-file>"
```

"If it prints `0`, rewrite the task headings before Step 5."

### 2. ai-funnel alignment

- `tasks`: `(?m)^#{2,3} Task [0-9]+`.
- `loose_tasks`: `(?m)^(# Task [0-9]+|#{2,3} [0-9]+[.)] )` — headings that look like
  tasks but score zero.
- Comments, the `## Turn budget` caption and the miscount note say `## Task N` /
  `### Task N` are counted and `# Task N` / `### 1.` are not.
- `commands/ai-funnel.md`: "Turn budget" bullet and "The #297 warning" section
  match.

### 3. Tests

- New `tests/run-enrich-plan-headings-doc-tests.sh` (auto-discovered by
  `tests/run-all.sh:53`): both Step 4 sections carry the contract heading, name
  the four readers, name `### 1.` as zero, contain the gate `grep -cE` line, and
  neither section contains `$0`.
- `tests/fixtures/ai-funnel-graphql.json`: issue 106 body becomes
  `# Task 1 — one`, `### 2. two`, `### 3. three` (still tasks 0, loose 3,
  miscounted, floor — existing assertions at `tests/run-ai-funnel-tests.sh:130-132`
  hold). Issue 105 body becomes two `## Task N` headings; new assertion: tasks 2.
- `tests/run-ai-funnel-tests.sh:105` message updated.

## Acceptance Criteria

- `commands/enrich.md` Step 4 in both the GitHub and Forgejo sections states the
  `## Task N` / `### Task N` contract, lists its four readers and the zero-count
  shapes, and carries the zero-task gate.
- The doc test passes and fails if either Step 4 loses the contract or the gate.
- `/ai-funnel` counts `## Task N` as tasks and flags `### N. …` / `# Task N` as
  miscounted; `tests/run-ai-funnel-tests.sh` covers both.
- `commands/ai-funnel.md` and `commands/gh/implement.md` no longer say `## Task N`
  scores zero or name `### Task N` alone.
- `classify-turns.sh`, `check-plan-coverage.sh`, `plan-size.sh` are unchanged.
- `tests/run-all.sh`, `shellcheck`, and `actionlint` pass.
