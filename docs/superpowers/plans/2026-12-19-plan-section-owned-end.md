# plan_section owned-heading end Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `plan_section` keeps reading past a plan's own `## Global Constraints` / `## Review Focus` headings, so `/gh:implement`'s workflow-file guard sees the tasks' file lists again (#839).

**Architecture:** In `scripts/lib/plan-workflows.sh`, `plan_section` stops ending its section at any `## ` heading and instead ends only at the headings `/enrich` writes around the plan. Those headings are `enrich_body_strip_markdown`'s owned set minus `Implementation Plan`, matched exactly. The set lives in one shell variable, `PLAN_SECTION_END_HEADINGS`, passed to awk with `-v`. A parity test pins it to the set in `scripts/lib/enrich-body.sh`.

**Tech Stack:** Bash 5, awk (POSIX, must run under mawk and gawk), existing Layer-1 test file.

**Spec:** [docs/superpowers/specs/2026-12-19-plan-section-owned-end-design.md](../specs/2026-12-19-plan-section-owned-end-design.md)

## Global Constraints

- Do not change the section **start** contract: a case-insensitive `^## implementation plan` prefix outside a fence (`plan-workflows.sh:72-79`).
- Do not edit or delete any existing assertion in `tests/run-plan-workflows-tests.sh`. Only add new ones.
- Build every new body fixture with `printf '%s\n' …`, never a heredoc. No `## ` heading may sit at column 0 of the test file (see the comment at `tests/run-plan-workflows-tests.sh:144-147`).
- No `| grep -q`, `| grep -m` or `| awk '…exit…'` pipes. `tests/run-no-grep-q-pipe-tests.sh` rejects them.
- `shellcheck -x` must pass on both changed files.
- No CHANGELOG edit: it is generated at release by git-cliff.

## Review Focus

- A `##` heading that is not in the end set must keep the section open. Task 1 pins this with the writing-plans-shaped fixture.
- `## Spec` still ends the section. The existing assertion at `tests/run-plan-workflows-tests.sh:155-156` must still pass unchanged.
- The end set and `enrich_body_strip_markdown`'s owned set must not drift apart silently. Task 1's parity assertion pins this.

---

### Task 1: End plan_section only at enrich-owned headings

**Files:** `scripts/lib/plan-workflows.sh`, `tests/run-plan-workflows-tests.sh`

- Modify: `scripts/lib/plan-workflows.sh` (`plan_section` and its doc comment, new `PLAN_SECTION_END_HEADINGS` variable above it)
- Modify: `tests/run-plan-workflows-tests.sh` (new assertions at the end of the `plan_section` section, after the heading loop that ends at line 167; one new guard assertion after `assert_eq "a clean plan passes silently" …`)

**Interfaces:**
- Produces: `PLAN_SECTION_END_HEADINGS`, a newline-separated list of heading texts without the `## ` prefix: `Acceptance Criteria`, `Assumptions`, `Consequences`, `Spec`, `Spec & Implementation Plan`.
- `plan_section`: same signature (stdin body → stdout section). Only its end condition changes.

- [ ] **Step 1: Write the failing tests**

In `tests/run-plan-workflows-tests.sh`, append to the `plan_section` section, directly after the `for heading in …; done` loop:

```bash
# writing-plans puts its own level-2 sections between the plan header and the
# tasks (#839). They are part of the plan: only a heading /enrich writes around
# the plan ends the section.
printf '%s\n' \
  'Original description.' \
  '' '## Implementation Plan' '' \
  '# Some Plan' '' '**Goal:** fix it.' '' \
  '## Global Constraints' '' '- Keep it small.' '' \
  '## Review Focus' '' '- Check the edge.' '' \
  '---' '' '### Task 1: Do it' '' \
  '**Files:** `.github/workflows/in-task.yml`' '' \
  '- Modify: `.github/workflows/in-task.yml`' '' \
  '## Spec' '' \
  '- Create: `.github/workflows/after-plan.yml`' > "$WORK/body-plan-headings.md"
got="$(plan_section < "$WORK/body-plan-headings.md" | plan_workflow_paths)"
assert_eq "a plan's own ## sections do not end the section (#839)" ".github/workflows/in-task.yml" "$got"

# Every heading /enrich writes around the plan ends it — each one, on its own.
while IFS= read -r end_heading; do
  printf '%s\n' '## Implementation Plan' '' '- Create: `.github/workflows/in-plan.yml`' '' \
    "## $end_heading" '' '- Create: `.github/workflows/after.yml`' > "$WORK/body-end.md"
  got="$(plan_section < "$WORK/body-end.md" | plan_workflow_paths)"
  assert_eq "'## $end_heading' ends the section" ".github/workflows/in-plan.yml" "$got"
done <<< "$PLAN_SECTION_END_HEADINGS"

# Trailing blanks and a CRLF line end still end it — a body edited on Windows.
printf '## Implementation Plan\r\n- Create: `.github/workflows/in-plan.yml`\r\n## Spec  \r\n- Create: `.github/workflows/after.yml`\r\n' \
  > "$WORK/body-crlf.md"
got="$(plan_section < "$WORK/body-crlf.md" | plan_workflow_paths)"
assert_eq "'## Spec' with trailing blanks and CRLF ends the section" ".github/workflows/in-plan.yml" "$got"

# Matching is exact: a plan heading that merely starts like an owned one stays inside.
printf '%s\n' '## Implementation Plan' '' '## Spec coverage' '' \
  '- Create: `.github/workflows/still-plan.yml`' > "$WORK/body-prefix.md"
got="$(plan_section < "$WORK/body-prefix.md" | plan_workflow_paths)"
assert_eq "'## Spec coverage' does not end the section" ".github/workflows/still-plan.yml" "$got"

# The end set is enrich_body_strip_markdown's owned set minus the heading that
# opens the section. If one side changes, this fails.
owned="$(awk '/^OWNED = re.compile\(/{on=1; next} on && /^\)/{on=0} on' "$ROOT/scripts/lib/enrich-body.sh" \
  | sed -nE 's/^[[:space:]]*r"\|?([A-Z][^"]*)"$/\1/p' \
  | { grep -vx 'Implementation Plan' || true; } | sort)"
assert_eq "the end set matches enrich-body.sh's owned headings" \
  "$owned" "$(printf '%s\n' "$PLAN_SECTION_END_HEADINGS" | sort)"
```

Then, in the `/gh:implement` guard part of the same file, directly after `assert_eq "a clean plan passes silently" "" "$out"`:

```bash
# End to end: the guard reads the tasks of a writing-plans-shaped plan (#839).
out="$(run_guard "$WORK/body-plan-headings.md" "$WORK/stub-default.yml")"
assert_has "the guard stops on a plan with its own ## sections" 'STOP: not labelling' "$out"
assert_has "the stop lists the task's workflow file" '.github/workflows/in-task.yml' "$out"
assert_lacks "the stop does not list a path after ## Spec" 'after-plan.yml' "$out"
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-plan-workflows-tests.sh`
Expected: FAIL on "a plan's own ## sections do not end the section (#839)" (got empty), "'## Spec coverage' does not end the section", the parity assertion (`PLAN_SECTION_END_HEADINGS` is unset, so with `set -u` the script may abort there; either outcome is a failure), and "the guard stops on a plan with its own ## sections".

- [ ] **Step 3: Implement**

In `scripts/lib/plan-workflows.sh`, update the `Functions:` header line for `plan_section` to:

```bash
#   plan_section                       stdin issue body -> its "## Implementation Plan" section (to the next /enrich-owned heading). Query.
```

Replace the `plan_section` doc comment and function (`plan-workflows.sh:68-85`) with:

```bash
# The level-2 headings /enrich writes around the plan: enrich_body_strip_markdown's
# owned set (scripts/lib/enrich-body.sh) minus `Implementation Plan`, which opens
# the section. One per line, without the `## `. A parity test pins the two lists.
PLAN_SECTION_END_HEADINGS=$'Acceptance Criteria\nAssumptions\nConsequences\nSpec\nSpec & Implementation Plan'

# stdin issue body -> its `## Implementation Plan` section, fences included. The
# original description above it may quote workflow paths without the plan
# writing them.
#
# The section starts at a heading matched as a case-insensitive prefix — exactly
# `grep -qi '^## Implementation Plan'`, the contract shared by
# `classify-turns.sh`, `ai-funnel.sh` and precondition 5 of
# `commands/gh/implement.md`. Anchoring it exactly would let a body headed
# `## Implementation plan` or `## Implementation Plan (revised)` pass
# precondition 5, get a turn budget from its tasks, and then yield no section
# here: the guard finds zero paths and the dispatch goes through — the #646
# outcome it exists to prevent, silently.
#
# It ends only at one of PLAN_SECTION_END_HEADINGS, outside a fence, matched
# exactly (trailing blanks and `\r` ignored). Not at any `## `: a writing-plans
# plan carries `## Global Constraints` and `## Review Focus` above its tasks, and
# ending there hid every task's file list from the guard (#839). An unknown
# heading keeps the section open — over-reading can only stop a dispatch.
plan_section() {
  awk -v ends="$PLAN_SECTION_END_HEADINGS" "$_FENCE_AWK"'
    BEGIN { n = split(ends, names, "\n"); for (i = 1; i <= n; i++) end_heading["## " names[i]] = 1 }
    !skip && /^## / {
      h = $0; sub(/\r$/, "", h); sub(/[ \t]+$/, "", h)
      if (tolower(h) ~ /^## implementation plan/) on = 1
      else if (h in end_heading) on = 0
    }
    on { print }
  '
}
```

The `BEGIN` block sits after the `_FENCE_AWK` prelude in the program text. awk runs every `BEGIN` before the first record whatever its position, so the order is fine.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bash tests/run-plan-workflows-tests.sh`
Expected: PASS, 0 failures, including the pre-existing "only the Implementation Plan section is scanned" and the three case-insensitive heading assertions.

- [ ] **Step 5: Lint and run the full suite**

Run: `shellcheck -x -e SC1091 scripts/lib/plan-workflows.sh tests/run-plan-workflows-tests.sh && bash tests/run-all.sh`
Expected: shellcheck prints nothing; the suite reports no failures. `tests/run-plan-size-tests.sh` sources this library too and must stay green.

- [ ] **Step 6: Commit**

```bash
git add scripts/lib/plan-workflows.sh tests/run-plan-workflows-tests.sh
git commit -m "fix(implement): end the workflow-guard plan section at enrich-owned headings

plan_section ended at any level-2 heading, so a writing-plans plan's own
## Global Constraints / ## Review Focus cut the section before its first
task and the guard saw no file lists.

Closes #839"
```
