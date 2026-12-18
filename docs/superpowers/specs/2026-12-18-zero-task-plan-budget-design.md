# Zero-task plan budgets for discovery, not the floor (#297) — Design

## Problem

`scripts/classify-turns.sh` sizes the implement run's turn budget. #296 made an
issue with **no** `## Implementation Plan` section take `UNPLANNED_MAX_TURNS` (120)
instead of the `DEFAULT_MAX_TURNS` floor (50). The twin case is still wrong: a body
that **has** the section but zero countable task headings still lands on the floor
(`scripts/classify-turns.sh:133-141`), with the reason
`heuristic: 0 plan task(s), default budget enough`. Zero matches does not mean
"small plan". It means the plan could not be measured, the same state #296 decided
to budget up.

### What has already changed since the issue was filed

- #359 widened the count from `^### Task` to `^#{2,3} Task [0-9]+`
  (`scripts/classify-turns.sh:129`), so writing-plans' natural h2 output already
  counts. This settles most of the reporter's second point (the comment on #297
  about verbatim inlining producing `## Task N`).
- #359 also added a stderr warning and an `::warning::` annotation on the zero
  branch (`scripts/classify-turns.sh:135-141`). The *budget* on that branch is
  still the floor, and the reason still reads as a size.
- `commands/enrich.md:496` already documents the `## Task N` / `### Task N`
  contract.

## Design

### 1. `classify-turns.sh` — zero tasks take the discovery budget

Split the `else` branch:

- `task_count == 0` → `chosen="$UNPLANNED_MAX_TURNS"`, and
  `reason='heuristic: plan present but no countable task headings, budgeting for discovery'`.
  The reason reads as a miss, not a size, and parallels the no-plan branch's
  `budgeting for discovery`. Both warnings (stderr and `::warning::`) keep firing
  and report the new value.
- `task_count == 1` → unchanged: `DEFAULT_MAX_TURNS`, same reason string as today.

Stage 1 (a `turns:<N>` label) is untouched and still wins.

### 2. Keep `DEFAULT_MAX_TURNS`

It keeps a real use: a one-task plan (`task_count == 1`) lands on it, pinned by the
existing `h3: 1 task → default` test. Removing it would also mean removing the
`max-turns` input of the reusable workflows — a public interface consumers set.
So it stays. Its header comment changes from "plan holds no task headings" to
"plan holds exactly one task".

### 3. Precondition 5 of `/gh:implement` counts tasks too

`commands/gh/implement.md` precondition 5 only greps for `^## Implementation Plan`.
Add a second mechanical check in the same precondition: count
`^#{2,3} Task [0-9]+`, the same regex as `classify-turns.sh:129`. Zero → **stop**.
Tell the user the plan has no countable task headings and to fix the heading level
or re-run `/enrich`. A zero-task plan also has no per-task `**Files:**` line, so
`check-plan-coverage.sh` calls the plan `unverifiable` and the AI-merge job never
runs (`commands/enrich.md` Step 4). Dispatching it buys a PR that sits unmerged.
Also correct the `### Task N` wording at `commands/gh/implement.md:57`.

### 4. Bring `ai-funnel` back in line with `classify-turns.sh`

`scripts/lib/ai-funnel.sh` claims to report "the tier the pipeline will actually
pick", but has drifted since #359:

- `tasks` counts `^### Task` only (`ai-funnel.sh:150`) → change to `^#{2,3} Task`.
- `loose_tasks` counts `^#{1,2} Task` (`:151`) → change to `^# Task` only, the one
  level `classify-turns.sh` still misses. `miscounted` keeps its definition
  (`has_plan and tasks == 0 and loose_tasks > 0`).
- Budget (`:214-218`): `has_plan and tasks == 0` → a new label
  `unmeasured (120)`, rendered in the budget table (`:299`) alongside the existing
  labels. `tasks == 1` keeps `floor (50)`.
- The rendered miscount warning (`:303-309`) and `commands/ai-funnel.md`'s
  turn-budget bullet and "#297 warning" section describe the new behaviour:
  `# Task N` headings are not counted, and the run gets the 120-turn discovery
  budget instead of a measured tier.

h4 (`#### Task`) is **not** added. `plan-size.sh` pins h4 as not counted
(`tests/run-plan-size-tests.sh:73`), and the zero-count fix already budgets a
miscount sensibly.

## Out of scope

- The `<<<` here-string (#280) and the `|| true` crash guard (`2a3690c`) — untouched.
- The 2/4/6-task tier boundaries — untouched.
- `.github/workflows/agent-implement.yml`'s `max-turns` input description
  (`:98-109`) becomes inaccurate ("used only when the plan holds no countable
  task headings"). This repo's dispatch does not opt into
  `app-token-workflows-write`, so a plan that edits it could not be pushed. It is a
  manual follow-up after merge.

## Testing

Layer 1 only (`just test`):

- `tests/run-script-tests.sh`: the zero-task case now expects `chosen: 120` with
  the new reason and still exits 0 and warns. The `DEFAULT_MAX_TURNS=30` override
  test moves to a one-task plan. A `turns:50` label beats a zero-task plan.
  `UNPLANNED_MAX_TURNS` applies on the zero-task branch.
- `tests/run-ai-funnel-tests.sh`: h2 counts as tasks, h1 is loose, a zero-task plan
  shows `unmeasured (120)`, and fixture 106 (`## Task 1`, `## Task 2`, `# Task 3`)
  now counts 2 tasks and 1 loose and is not a miscount.
