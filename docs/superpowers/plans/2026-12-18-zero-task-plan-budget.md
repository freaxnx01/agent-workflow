**Zero-task plan budgets for discovery, not the floor (#297) — Implementation Plan**

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An issue body with an `## Implementation Plan` section but zero countable task headings gets `UNPLANNED_MAX_TURNS` (120) from `classify-turns.sh`, with a reason that reads as a miss. `/gh:implement` refuses to dispatch such a plan, and `ai-funnel` reports the budget the pipeline really picks.

**Architecture:** One branch split in `scripts/classify-turns.sh` (zero tasks vs. one task). A mechanical task count added to precondition 5 in `commands/gh/implement.md`. The jq mirror in `scripts/lib/ai-funnel.sh` is realigned to the same heading regex and budget. Tests first in each Layer-1 runner.

**Tech Stack:** Bash 5, jq, Markdown.

**Spec:** [`docs/superpowers/specs/2026-12-18-zero-task-plan-budget-design.md`](../specs/2026-12-18-zero-task-plan-budget-design.md)

### Global constraints

- Do NOT touch the `<<<` here-strings (#280) or the `grep -c ... || true` crash guard (`2a3690c`) in `classify-turns.sh`.
- Do NOT change the 2/4/6-task tier boundaries.
- Do NOT edit any file under `.github/workflows/` — this repo's dispatch cannot push workflow changes. The stale `max-turns` description in `agent-implement.yml` is a manual follow-up.
- Keep `DEFAULT_MAX_TURNS` and its input plumbing: a one-task plan still uses it.
- Task-heading regex is `^#{2,3} Task [0-9]+` everywhere (no h1, no h4).
- `shellcheck -x -e SC1091` must pass on every changed `.sh`; `just test` must pass in full.

### Review focus

- The zero-task branch picks `$UNPLANNED_MAX_TURNS`, not a hardcoded 120, and both warnings report that value.
- `task_count == 1` behaviour is byte-identical to before (same value, same reason).
- `ai-funnel`'s `tasks` regex is identical to `classify-turns.sh:129`.

---

### Task 1: `classify-turns.sh` — zero tasks take the discovery budget

**Files:** `tests/run-script-tests.sh`, `scripts/classify-turns.sh`

- Modify: `tests/run-script-tests.sh` (classify-turns section, ~lines 653-700)
- Modify: `scripts/classify-turns.sh`

- [ ] **Step 1: Write the failing tests**

In `tests/run-script-tests.sh`, replace the block from the comment
`# A plan section with no countable tasks at all is almost always a` through the
`DEFAULT_MAX_TURNS env override applied` assertion with:

```bash
# A plan section with no countable tasks at all is almost always a
# heading-level bug (#359), not a genuinely task-free plan. Its size is
# unknown, exactly like a missing plan, so it takes the discovery budget
# (#297) — and it must say so, not claim "default budget enough". This is
# also the #193 regression: a plan with no countable headings once crashed
# the script outright, so the exit-0 check stays.
nostasks="$(printf '## Implementation Plan\n\nProse only, no numbered tasks.\n')"
ec="$(run_capture_ec env ISSUE_LABELS='ai-implement' ISSUE_NUMBER=1 REPO=o/r \
       ISSUE_BODY="$nostasks" bash "$CLASSIFY_TURNS")"
assert_equals "$ec" "0" "zero-task plan → exit 0, no crash"
out="$(ISSUE_LABELS='ai-implement' ISSUE_NUMBER=1 REPO=o/r ISSUE_BODY="$nostasks" \
       bash "$CLASSIFY_TURNS" 2>&1)"
assert_contains "$out" \
  'chosen: 120 (heuristic: plan present but no countable task headings, budgeting for discovery)' \
  "zero-task plan → discovery budget, not the floor"
assert_not_contains "$out" 'default budget enough' "zero-task plan does not claim a size"
assert_contains "$out" 'no countable' "zero-task plan warns"
assert_contains "$out" '::warning::'  "zero-task plan emits an Actions annotation"
assert_contains "$out" 'budget defaulted to 120 turns' "the annotation reports the budget actually chosen"

# UNPLANNED_MAX_TURNS env override applies on the zero-task branch too.
out="$(ISSUE_LABELS='ai-implement' ISSUE_NUMBER=1 REPO=o/r ISSUE_BODY="$nostasks" \
       UNPLANNED_MAX_TURNS=160 bash "$CLASSIFY_TURNS" 2>/dev/null)"
assert_contains "$out" 'chosen: 160 (heuristic: plan present but no countable task headings' \
  "UNPLANNED_MAX_TURNS env override applied on a zero-task plan"

# An explicit turns:* label still beats a zero-task plan (stage 1 wins).
out="$(ISSUE_LABELS=$'ai-implement\nturns:50' ISSUE_NUMBER=1 REPO=o/r ISSUE_BODY="$nostasks" \
       bash "$CLASSIFY_TURNS" 2>/dev/null)"
assert_contains "$out" 'chosen: 50 (label turns:50)' "turns:50 label beats a zero-task plan"

# ...and a plan that does size must NOT warn.
out="$(ISSUE_LABELS='ai-implement' ISSUE_NUMBER=1 REPO=o/r \
       ISSUE_BODY="$(plan_body '###' 4)" bash "$CLASSIFY_TURNS" 2>&1)"
assert_not_contains "$out" '::warning::' "a sized plan warns about nothing"

# DEFAULT_MAX_TURNS keeps exactly one use: a one-task plan, whose size IS known
# to be small. The env override still applies there.
out="$(ISSUE_LABELS='ai-implement' ISSUE_NUMBER=1 REPO=o/r \
       ISSUE_BODY="$(plan_body '###' 1)" DEFAULT_MAX_TURNS=30 bash "$CLASSIFY_TURNS" 2>/dev/null)"
assert_contains "$out" 'chosen: 30 (heuristic: 1 plan task(s), default budget enough)' \
  "DEFAULT_MAX_TURNS env override applied on a one-task plan"
```

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E 'FAIL|zero-task'`
Expected: FAIL on `zero-task plan → discovery budget, not the floor` (still prints `chosen: 50`).

- [ ] **Step 3: Implement**

In `scripts/classify-turns.sh`, replace the `else ... fi` block of the task tiers
(currently the `chosen="$DEFAULT_MAX_TURNS"` branch with its nested
`if (( task_count == 0 ))`) with:

```bash
    elif (( task_count == 1 )); then
      chosen="$DEFAULT_MAX_TURNS"; reason="heuristic: ${task_count} plan task(s), default budget enough"
    else
      # An Implementation Plan with no countable tasks is nearly always a
      # heading-level mismatch (#359), not a genuinely task-free plan. Its
      # size is unknown, exactly like a missing plan, so budget it up like
      # one (#297) -- the floor here is what let #354 burn a run. Say so too:
      # silence is what made the old floor invisible.
      chosen="$UNPLANNED_MAX_TURNS"
      reason='heuristic: plan present but no countable task headings, budgeting for discovery'
      printf 'warn: an Implementation Plan section is present but has no countable "## Task N" / "### Task N" headings; using the discovery budget of %s\n' \
        "$UNPLANNED_MAX_TURNS" >&2
      printf '::warning::Implementation Plan has no countable task headings; budget defaulted to %s turns\n' \
        "$UNPLANNED_MAX_TURNS"
    fi
```

Then update the header comment:

- In the stage-2 paragraph (lines ~8-14), after "An issue with NO Implementation
  Plan section at all (never enriched) gets UNPLANNED_MAX_TURNS instead", add: "and
  so does a plan section with zero countable task headings (#297) — its size is
  equally unknown".
- In the optional-env block, change `DEFAULT_MAX_TURNS`'s description to:
  "Budget for an Implementation Plan holding exactly one task heading. Default: 50
  (matches agent-implement.yml's own default)." and `UNPLANNED_MAX_TURNS`'s to:
  "Budget when the issue has no Implementation Plan section, or one with no
  countable task headings. Default: 120."
- In the `#359` comment above the `grep -cE`, change "silently take
  DEFAULT_MAX_TURNS" to "silently take the floor budget".

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5` and `shellcheck -x -e SC1091 scripts/classify-turns.sh`
Expected: all classify-turns assertions pass; shellcheck clean.

- [ ] **Step 5: Commit**

```bash
git add scripts/classify-turns.sh tests/run-script-tests.sh
git commit -m "fix(turns): budget a plan with no countable tasks for discovery

Closes #297"
```

### Task 2: `/gh:implement` precondition 5 counts task headings

**Files:** `commands/gh/implement.md`

- Modify: `commands/gh/implement.md` (precondition 5, ~lines 43-66)

- [ ] **Step 1: Add the task-count check**

Directly after the existing `If it prints NO PLAN, **stop**…` paragraph, add:

````markdown
   Then count the plan's task headings, with the same regex `classify-turns.sh` uses:

   ```bash
   gh issue view <N> --repo <owner/repo> --json body --jq .body \
     | grep -cE '^#{2,3} Task [0-9]+' || true
   ```

   If it prints `0`, **stop** — do not label. The plan section exists but holds no
   `## Task N` / `### Task N` headings (usually a heading-level slip, e.g. `# Task N`
   or `#### Task N`). Tell the user to fix the heading levels or re-run
   `/enrich <N>`. Dispatching anyway buys a run sized blind at
   `UNPLANNED_MAX_TURNS`, and — since there is no task to carry a `**Files:**` line —
   a plan `check-plan-coverage.sh` calls `unverifiable`, so the AI-merge job never
   runs and the PR sits unmerged.
````

- [ ] **Step 2: Fix the stale wording**

In the bullet list below, change
"`classify-turns.sh` sizes the turn budget from the `### Task N` headings under it.
No section means no size estimate, and the run falls back to `UNPLANNED_MAX_TURNS`
— a blind guess, not a measurement."
to
"`classify-turns.sh` sizes the turn budget from the `## Task N` / `### Task N`
headings under it. No section — or a section with no countable headings — means no
size estimate, and the run falls back to `UNPLANNED_MAX_TURNS`: a blind guess, not a
measurement."

- [ ] **Step 3: Verify**

Run: `just test` (catches any command-file lint/consistency runner)
Expected: green.

- [ ] **Step 4: Commit**

```bash
git add commands/gh/implement.md
git commit -m "docs(implement): stop dispatch on a plan with no countable task headings"
```

### Task 3: Realign `ai-funnel` with `classify-turns.sh`

**Files:** `tests/run-ai-funnel-tests.sh`, `scripts/lib/ai-funnel.sh`, `commands/ai-funnel.md`

- Modify: `tests/run-ai-funnel-tests.sh`
- Modify: `scripts/lib/ai-funnel.sh`
- Modify: `commands/ai-funnel.md`

Fixture 106 in `tests/fixtures/ai-funnel-graphql.json` has the body
`## Task 1`, `## Task 2`, `# Task 3` under `## Implementation Plan` — it stays as is.
Records fixture issue 9 (`tests/fixtures/ai-funnel-records.json`) has
`has_plan: true, tasks: 0, loose_tasks: 7` — it stays as is.

- [ ] **Step 1: Write the failing tests**

In `tests/run-ai-funnel-tests.sh`, replace the task-counting assertions:

```bash
# Task counting — the turn budget depends on it, so it must match
# classify-turns.sh's `^#{2,3} Task [0-9]+` exactly (#359, #297).
assert_eq "$(shaped_of 101 tasks)"       "3" "### Task N headings are counted"
assert_eq "$(shaped_of 106 tasks)"       "2" "## Task N headings are counted too, as classify-turns.sh does"
assert_eq "$(shaped_of 106 loose_tasks)" "1" "only # Task N is a wrong-level heading"
assert_eq "$(shaped_of 101 loose_tasks)" "0" "### Task N is not also counted as a loose task"
```

Replace the two round-trip assertions on issue 106:

```bash
assert_eq "$(jq -r '.[] | select(.issue == 106) | .miscounted | tostring' <<< "$ROUNDTRIP")" "false" \
  "a plan with countable h2 tasks is not a miscount, end to end from raw GraphQL"
assert_eq "$(jq -r '.[] | select(.issue == 106) | .budget' <<< "$ROUNDTRIP")" "80" \
  "two h2 tasks size to the 80-turn tier, as classify-turns.sh sizes them"
```

Replace the zero-task budget assertion in the `turn budget` section:

```bash
assert_eq "$(field_of "$ALL" 9 budget)"  "unmeasured (120)" "a plan with zero countable tasks -> the discovery budget (#297)"
```

and add, in the rendering section (wherever the Markdown output is asserted — find
the existing `assert_contains`/`grep` on the rendered report), an assertion that
the rendered budget table contains a row `| unmeasured (120) |`.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/run-ai-funnel-tests.sh 2>&1 | grep -E 'FAIL'`
Expected: FAILs on the 106 task count, loose count, budget, and issue 9 budget.

- [ ] **Step 3: Implement in `scripts/lib/ai-funnel.sh`**

- Line ~150: `tasks: ($body | [match("(?m)^#{2,3} Task [0-9]+"; "g")] | length),`
- Line ~151: `loose_tasks: ($body | [match("(?m)^# Task [0-9]+"; "g")] | length),`
- Comment above `shape_program` (~lines 127-131): `tasks` counts `## Task N` /
  `### Task N` exactly as `classify-turns.sh` does; `loose_tasks` counts `# Task N`,
  which it does not count, so such a plan is budgeted blind (#297).
- Budget (~lines 214-218):

  ```jq
      budget: (if .has_plan | not     then "unplanned (120)"
               elif .tasks >= 6       then "160"
               elif .tasks >= 4       then "120"
               elif .tasks >= 2       then "80"
               elif .tasks == 1       then "floor (50)"
               else                        "unmeasured (120)" end),
  ```

  and change the `miscounted` comment to: a plan whose task headings are at the
  wrong level counts zero and gets the blind 120-turn discovery budget instead of a
  measured tier.
- Render list (~line 299): `(["160","120","80","floor (50)","unmeasured (120)","unplanned (120)"][] as $b`
- Render text (~lines 294-309): "Counted from `## Task N` / `### Task N` headings under
  `## Implementation Plan`, exactly as `classify-turns.sh` counts them." and the
  miscount warning:
  `"> **N plan(s) will be miscounted.** The task headings are"`,
  `"> \`# Task N\`, not \`## Task N\` / \`### Task N\`, so \`classify-turns.sh\` cannot"`,
  `"> measure them and the run gets the blind 120-turn discovery budget:"`.

- [ ] **Step 4: Update `commands/ai-funnel.md`**

- The **Turn budget** bullet (~line 69): "`## Task N` / `### Task N` headings counted
  exactly as `classify-turns.sh` counts them, so the tier shown is the tier a
  dispatch will really get." (drop the stale `:113` line reference).
- The "## The #297 warning" section: a plan whose task headings are `# Task N`
  instead of `## Task N` / `### Task N` scores zero in `classify-turns.sh`, and the
  run gets the 120-turn discovery budget — sized blind rather than measured — and
  `/gh:implement` refuses to dispatch it. The report calls those out by issue number.

- [ ] **Step 5: Run to verify it passes**

Run: `bash tests/run-ai-funnel-tests.sh 2>&1 | tail -5` and `shellcheck -x -e SC1091 scripts/lib/ai-funnel.sh`
Expected: all pass; shellcheck clean.

- [ ] **Step 6: Commit**

```bash
git add scripts/lib/ai-funnel.sh tests/run-ai-funnel-tests.sh commands/ai-funnel.md
git commit -m "fix(ai-funnel): mirror classify-turns heading count and zero-task budget"
```

### Task 4: Changelog and full-suite verification

**Files:** `CHANGELOG.md`

- Modify: `CHANGELOG.md`

- [ ] **Step 1: Add the entry**

Under `## [Unreleased]`, add a `### Fixed` section (after `### Changed`, if no
`### Fixed` exists yet in Unreleased) with:

```markdown
- **pipeline:** an issue whose `## Implementation Plan` holds no countable
  `## Task N` / `### Task N` headings now gets `UNPLANNED_MAX_TURNS` (120) instead of
  the `max-turns` floor (50), with a reason that says the plan could not be measured.
  `/gh:implement` refuses to dispatch such a plan, and `/ai-funnel` reports the
  budget `classify-turns.sh` really picks (#297).
```

- [ ] **Step 2: Full suite**

Run: `just test` and `just lint`
Expected: both green. If `run-implement-azdo-tests.sh` fails, it compares against
`classify-turns.sh` output dynamically and should not — investigate rather than edit
its expectations.

- [ ] **Step 3: Commit**

```bash
git add CHANGELOG.md
git commit -m "docs(changelog): note the zero-task plan budget fix (#297)"
```
