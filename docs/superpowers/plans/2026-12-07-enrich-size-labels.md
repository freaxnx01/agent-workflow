# Size labels written by /enrich (#694) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `/enrich` measures the committed plan, writes exactly one of `size:s` / `size:m` / `size:l`, proposes a split for `size:l` when a human is present, and escalates `size:l` to `needs-human` under `--headless`; `ensure-issue-labels.sh` creates the three labels.

**Architecture:** A sourced, fence-aware library `scripts/lib/plan-size.sh` (on top of `plan-workflows.sh`'s `_FENCE_AWK`) counts plan tasks and plan files, maps them to a size, and owns the label colours and descriptions. `ensure-issue-labels.sh` and `/enrich` both source it. `/enrich` gains Step 5.6 (measure, write `plan-size.txt`, split or escalate on `l`) and a Step 6 subsection that writes the label. Tests run the library directly and execute the command's bash fences against the `gh` mock.

**Tech Stack:** Bash 5, awk, Markdown command text, fixture-driven Layer-1 bash tests (`tests/mocks/gh`).

**Spec:** `docs/superpowers/specs/2026-12-07-enrich-size-labels-design.md`

## Global Constraints

- Labels are exactly `size:s`, `size:m`, `size:l` (lowercase): bridge `sizeRank` knows only these. No `size:xl`.
- Thresholds: `l` = tasks ≥ 8 or files ≥ 30; `s` = tasks ≤ 2 and files ≤ 5; `m` otherwise. They live in `scripts/lib/plan-size.sh` and the Step 5.6 table only.
- Colours and descriptions live only in `scripts/lib/plan-size.sh` (`size_label_color`, `size_label_desc`); no hard-coded copy in `ensure-issue-labels.sh` or `commands/enrich.md`.
- GitHub section of `commands/enrich.md` only. Do not touch the Forgejo or Azure DevOps sections.
- Every edit to `commands/enrich.md` is additive. Existing strings asserted by `tests/run-enrich-headless-doc-tests.sh`, `tests/run-plan-workflows-tests.sh` and `tests/run-enrich-cost-rules-doc-tests.sh` must stay byte-identical.
- No post-implement diff-size backstop, no `agent.yml` input, no run-report change: that is #781.
- Test fixture plans are built with `printf` and a `"$h"` heading prefix, never as literal task-heading lines (`classify-turns.sh` counts task headings anywhere in an issue body).
- Every script keeps `set -euo pipefail` and `IFS=$'\n\t'`; the sourced library sets no shell options (same as `plan-workflows.sh`).

## Review Focus

- `plan_file_count` must ignore backticked non-path notes on file lines (`HAS_PLAN=`, prose in parentheses) and fenced examples; Task 1 tests cover both.
- The Step 6 label write must create the labels before the edit and remove the two other sizes in the same `gh issue edit` call; Task 3 asserts the order and the exact argv.
- Headless `size:l` must not dispatch: the trigger bullet in `## Headless mode` and the Accept-low bullet are both asserted in Task 3. `scripts/autopilot.sh:349-362` already refuses dispatch while `needs-human` is set; do not change the driver.
- Step 5.6 must sit between Step 5.5 and Step 6 of the **GitHub** section, not the Forgejo one (both sections have a `### Step 6 — Update the issue body` heading and an `**Also clear the readiness labels**` paragraph; edit the first occurrence of each).

---

### Task 1: Sizing library `scripts/lib/plan-size.sh`

**Files:**
- Create: `scripts/lib/plan-size.sh`
- Test: `tests/run-plan-size-tests.sh` (new; picked up by `tests/run-all.sh` automatically)

**Interfaces:**
- Consumes: `_FENCE_AWK` from `scripts/lib/plan-workflows.sh` (sourced by path relative to this file).
- Produces: `plan_task_count` (stdin → int), `plan_file_count` (stdin → int), `plan_size_for <tasks> <files>` (→ `s|m|l`), `size_label_color <s|m|l>`, `size_label_desc <s|m|l>` (unknown size → stderr + return 2), constants `PLAN_SIZE_L_MIN_TASKS=8`, `PLAN_SIZE_L_MIN_FILES=30`, `PLAN_SIZE_S_MAX_TASKS=2`, `PLAN_SIZE_S_MAX_FILES=5`.

- [ ] **Step 1: Write the failing test**

Create `tests/run-plan-size-tests.sh` with exactly this content and make it executable (`chmod +x`):

```bash
#!/usr/bin/env bash
#
# run-plan-size-tests.sh — Layer-1 tests for scripts/lib/plan-size.sh and the
# command text that uses it (#694): /enrich Step 5.6 sizes the plan, Step 6
# writes exactly one size label, headless mode escalates size:l, and
# ensure-issue-labels.sh creates the three labels.
#
# Fixture plans are built with printf and a "$h" heading prefix, never as
# literal heading lines: classify-turns.sh counts task headings anywhere in an
# issue body, and this file's content is quoted in #694's plan.
#
# Usage: tests/run-plan-size-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
# shellcheck disable=SC2016  # backticks and $vars in single quotes are literal text
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/plan-size.sh"
WORKFLOWS_LIB="$ROOT/scripts/lib/plan-workflows.sh"
ENRICH="$ROOT/commands/enrich.md"
LABELS="$ROOT/scripts/ensure-issue-labels.sh"

PASS=0
FAIL=0
FAIL_NAMES=()

section() { printf '\n── %s ──\n' "$1"; }
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}
assert_eq() {
  if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1" "expected: $2 | actual: $3"; fi
}
assert_has() {
  if [[ "$3" == *"$2"* ]]; then pass "$1"; else fail "$1" "missing: $2 | in: $3"; fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# shellcheck source=../scripts/lib/plan-size.sh
source "$LIB"

h='###'
h2='##'

# plan_with <tasks> <files> — a plan with N task headings and M distinct files.
plan_with() {
  local tasks="$1" files="$2" i
  printf '# Plan\n\n'
  for (( i = 1; i <= tasks; i++ )); do
    printf '%s Task %d: step %d\n\n**Files:**\n' "$h" "$i" "$i"
    if (( i == 1 )); then
      local j
      for (( j = 1; j <= files; j++ )); do
        printf -- '- Modify: `scripts/f%d.sh`\n' "$j"
      done
    fi
    printf '\n'
  done
}

section "plan_task_count"

assert_eq "counts h3 task headings" "3" "$(plan_with 3 1 | plan_task_count)"
assert_eq "counts h2 task headings too" "2" "$(printf '%s Task 1: a\n%s Task 2: b\n' "$h2" "$h2" | plan_task_count)"
assert_eq "an empty plan has 0 tasks" "0" "$(plan_task_count < /dev/null)"
assert_eq "a task heading inside a fence is not counted" "1" \
  "$(printf '%s Task 1: real\n```markdown\n%s Task 2: example\n```\n' "$h" "$h" | plan_task_count)"
assert_eq "h4 and un-numbered headings are not tasks" "0" \
  "$(printf '####%s Task 1: deep\n%s Task list\n' '' "$h" | plan_task_count)"

section "plan_file_count"

assert_eq "counts distinct files" "4" "$(plan_with 1 4 | plan_file_count)"
assert_eq "Create, Modify, Delete, Rename and Test lines all count" "6" "$(printf '%s\n' \
  '- Create: `a/one.sh`' '- Modify: `a/two.sh`' '- Delete: `a/three.sh`' \
  '- Rename: `a/four.sh` → `a/five.sh`' '- Test: `tests/six.sh`' | plan_file_count)"
assert_eq "the same file on two lines counts once, line suffixes stripped" "1" "$(printf '%s\n' \
  '- Modify: `scripts/x.sh:10-30`' '- Modify: `scripts/x.sh` (header)' | plan_file_count)"
assert_eq "trailing commentary and non-path tokens do not count" "1" "$(printf '%s\n' \
  '- Modify: `scripts/x.sh` (after `HAS_PLAN=`) — see `docs/other.md`' | plan_file_count)"
assert_eq "a file line inside a fence does not count" "1" "$(printf '%s\n' \
  '- Create: `real.sh`' '```markdown' '- Create: `example.sh`' '```' | plan_file_count)"
assert_eq "a file line without backticks is read whole" "1" \
  "$(printf '%s\n' '- Create: scripts/plain.sh' | plan_file_count)"
assert_eq "an empty plan has 0 files" "0" "$(plan_file_count < /dev/null)"

section "plan_size_for"

assert_eq "2 tasks, 5 files → s" "s" "$(plan_size_for 2 5)"
assert_eq "2 tasks, 6 files → m" "m" "$(plan_size_for 2 6)"
assert_eq "3 tasks, 1 file → m" "m" "$(plan_size_for 3 1)"
assert_eq "7 tasks, 29 files → m" "m" "$(plan_size_for 7 29)"
assert_eq "8 tasks → l" "l" "$(plan_size_for 8 1)"
assert_eq "30 files → l" "l" "$(plan_size_for 1 30)"

section "size from fixture plans"

for spec in "1 3 s" "4 10 m" "9 4 l" "2 31 l"; do
  IFS=' ' read -r t f want <<< "$spec"
  plan_with "$t" "$f" > "$WORK/plan.md"
  got="$(plan_size_for "$(plan_task_count < "$WORK/plan.md")" "$(plan_file_count < "$WORK/plan.md")")"
  assert_eq "plan with $t tasks and $f files → $want" "$want" "$got"
done

section "label colours and descriptions"

for s in s m l; do
  if [[ "$(size_label_color "$s")" =~ ^[0-9A-F]{6}$ ]]; then
    pass "size:$s has a hex colour"
  else
    fail "size:$s has a hex colour" "$(size_label_color "$s")"
  fi
  assert_has "size:$s description names /enrich" "(set by /enrich)" "$(size_label_desc "$s")"
done
if size_label_color xl >/dev/null 2>&1; then
  fail "an unknown size is refused"
else
  pass "an unknown size is refused"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'; printf '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
```

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run-plan-size-tests.sh`
Expected: exits non-zero at `source "$LIB"` (`scripts/lib/plan-size.sh: No such file or directory`).

- [ ] **Step 3: Write the library**

Create `scripts/lib/plan-size.sh` with exactly this content:

```bash
#!/usr/bin/env bash
#
# plan-size.sh — size an implementation plan as s, m or l (#694). Sourced by
# /enrich (Step 5.6 measures the plan, Step 6 writes the label) and by
# scripts/ensure-issue-labels.sh (creates the three labels).
#
# Bridge's dispatch ladder sorts by size:s|m|l (internal/dispatch/order.go
# sizeRank, unlabelled = m). These are the only three sizes it knows: a
# size:xl would rank as m, ahead of size:l. size:l means "split before
# dispatch": interactive /enrich proposes a split, headless /enrich escalates
# to needs-human.
#
# Thresholds (measured on the 116 plans in docs/superpowers/plans/ on
# 2026-12-07: s=20, m=84, l=12):
#   l  tasks >= PLAN_SIZE_L_MIN_TASKS or files >= PLAN_SIZE_L_MIN_FILES
#   s  tasks <= PLAN_SIZE_S_MAX_TASKS and files <= PLAN_SIZE_S_MAX_FILES
#   m  everything else
#
# Counting ignores fenced blocks (the _FENCE_AWK prelude of plan-workflows.sh),
# so a plan's example code never inflates its size.
#
# Functions:
#   plan_task_count           stdin plan -> number of "## Task N" / "### Task N" headings. Query.
#   plan_file_count           stdin plan -> number of distinct paths on file-list lines. Query.
#   plan_size_for <t> <f>     task and file counts -> s|m|l. Query.
#   size_label_color <size>   s|m|l -> label colour. Query.
#   size_label_desc <size>    s|m|l -> label description. Query.

# shellcheck source=scripts/lib/plan-workflows.sh
source "$(dirname "${BASH_SOURCE[0]}")/plan-workflows.sh"

PLAN_SIZE_L_MIN_TASKS=8
PLAN_SIZE_L_MIN_FILES=30
PLAN_SIZE_S_MAX_TASKS=2
PLAN_SIZE_S_MAX_FILES=5

# Same heading contract as classify-turns.sh: writing-plans emits h2, a
# hand-written plan may use h3 (#359).
plan_task_count() {
  awk "$_FENCE_AWK"'
    !skip && /^###? Task [0-9]/ { n++ }
    END { print n + 0 }
  '
}

# File-list lines as plan_workflow_paths reads them, plus `Test:` (test files
# are written too). Only path-like tokens count, so a backticked note on a file
# line (`HAS_PLAN=`, a heading quoted as an anchor) is not a file.
plan_file_count() {
  awk "$_FENCE_AWK"'
    !skip && /^[[:space:]]*[-*]?[[:space:]]*\**(Create|Modify|Edit|Delete|Rename|Test)\**:/ {
      line = $0
      sub(/[[:space:]](—|–|--)[[:space:]].*$/, "", line)
      if (line !~ /`/) { sub(/^[^:]*:[[:space:]]*/, "", line); print line; next }
      while (match(line, /`[^`]+`/)) {
        print substr(line, RSTART + 1, RLENGTH - 2)
        line = substr(line, RSTART + RLENGTH)
      }
    }
  ' | sed -E 's/:[0-9]+(-[0-9]+)?$//' \
    | { grep -E '^[A-Za-z0-9_./-]+$' || true; } \
    | { grep -E '[./]' || true; } \
    | sort -u | wc -l | tr -d ' '
}

plan_size_for() {
  local tasks="$1" files="$2"
  if (( tasks >= PLAN_SIZE_L_MIN_TASKS || files >= PLAN_SIZE_L_MIN_FILES )); then
    printf 'l\n'
  elif (( tasks <= PLAN_SIZE_S_MAX_TASKS && files <= PLAN_SIZE_S_MAX_FILES )); then
    printf 's\n'
  else
    printf 'm\n'
  fi
}

size_label_color() {
  case "$1" in
    s) printf 'C2E0C6\n' ;;
    m) printf 'FEF2C0\n' ;;
    l) printf 'F9D0C4\n' ;;
    *) printf 'error: unknown size %s\n' "$1" >&2; return 2 ;;
  esac
}

size_label_desc() {
  case "$1" in
    s) printf 'Small plan: at most 2 tasks and 5 files (set by /enrich)\n' ;;
    m) printf 'Medium plan: between size:s and size:l (set by /enrich)\n' ;;
    l) printf 'Large plan: 8+ tasks or 30+ files, split before dispatch (set by /enrich)\n' ;;
    *) printf 'error: unknown size %s\n' "$1" >&2; return 2 ;;
  esac
}
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash tests/run-plan-size-tests.sh`
Expected: `29 passed, 0 failed`.

- [ ] **Step 5: Lint and commit**

Run: `git add scripts/lib/plan-size.sh tests/run-plan-size-tests.sh && shellcheck -x -e SC1091 scripts/lib/plan-size.sh tests/run-plan-size-tests.sh`
Expected: no output.

```bash
git commit -m "feat(enrich): add plan-size library for size labels (#694)"
```

### Task 2: `ensure-issue-labels.sh` creates the size labels

**Files:**
- Modify: `scripts/ensure-issue-labels.sh` (category header comment after the `coordination` block, a `source` line after the `intake-label.sh` source, a loop at the end of the file)
- Test: `tests/run-plan-size-tests.sh` (new section before the final `printf '\n%d passed, %d failed\n'` line)

**Interfaces:**
- Consumes: `size_label_color`, `size_label_desc` from Task 1.
- Produces: `gh label create size:<s|m|l> --repo <REPO> --color <colour> --description <desc>` for each size.

- [ ] **Step 1: Write the failing test**

In `tests/run-plan-size-tests.sh`, insert directly before the line `printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"`:

```bash
# --- ensure-issue-labels.sh -------------------------------------------------

section "ensure-issue-labels creates the size labels"

d="$WORK/labels"; mkdir -p "$d"
env PATH="$ROOT/tests/mocks:$PATH" GH_MOCK_LOG="$d/gh" REPO=owner/repo \
  bash "$LABELS" >/dev/null 2>&1 || true
for s in s m l; do
  line="$(grep "label create size:$s " "$d/gh" || true)"
  assert_has "size:$s is created" "label create size:$s" "$line"
  assert_has "size:$s uses the library colour" "--color $(size_label_color "$s")" "$line"
  assert_has "size:$s uses the library description" "$(size_label_desc "$s")" "$line"
done

```

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run-plan-size-tests.sh`
Expected: the nine `size:<s|m|l> is created / uses the library …` assertions fail; the 29 from Task 1 pass.

- [ ] **Step 3: Register the labels**

In `scripts/ensure-issue-labels.sh`:

1. In the header comment, directly after the line `#                instead of flagging a human` (end of the `coordination` category) and before the `#` blank comment line, add:

```bash
#   sizing     size:s, size:m, size:l
#              — written by /enrich (Step 6) from the plan's task and file
#                counts, read by bridge's dispatch ladder (sizeRank). Colours,
#                descriptions and thresholds are defined in lib/plan-size.sh so
#                /enrich and this script cannot drift (#694)
```

2. Directly after the line `source "$_EIL_HERE/lib/intake-label.sh"`, add:

```bash
# shellcheck source=scripts/lib/plan-size.sh
source "$_EIL_HERE/lib/plan-size.sh"
```

3. At the end of the file, after the `create needs-human …` line, add a blank line and:

```bash
for size in s m l; do
  create "size:$size" "$(size_label_color "$size")" "$(size_label_desc "$size")"
done
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bash tests/run-plan-size-tests.sh && bash tests/run-pipeline-alarm-tests.sh && bash tests/run-enrich-headless-doc-tests.sh`
Expected: `38 passed, 0 failed` for the first; the other two pass unchanged.

- [ ] **Step 5: Lint and commit**

Run: `shellcheck -x -e SC1091 scripts/ensure-issue-labels.sh tests/run-plan-size-tests.sh`
Expected: no output.

```bash
git add scripts/ensure-issue-labels.sh tests/run-plan-size-tests.sh
git commit -m "feat(labels): create size:s/m/l in ensure-issue-labels (#694)"
```

### Task 3: `/enrich` sizes the plan, writes the label, splits or escalates `size:l`

**Files:**
- Modify: `commands/enrich.md` (GitHub section: `## Headless mode` trigger list and `### Accept-low policy`; new `### Step 5.6 — Size the plan` between Step 5.5 and Step 6; new `#### Write the size label` subsection in Step 6; a note on the readiness-label block; Step 7 lines)
- Test: `tests/run-plan-size-tests.sh` (new sections before the final summary `printf`)

**Interfaces:**
- Consumes: `plan-size.sh` installed at `$HOME/.claude/scripts/lib/` (`setup/link-commands.sh` installs every `scripts/lib/*.sh`); `<plan-file>` from Step 4; `$ISSUE`.
- Produces: `plan-size.txt` in the working directory, one line `size=<s|m|l> tasks=<n> files=<n>`; one `gh issue edit $ISSUE --add-label size:<x> --remove-label <other two>`; for headless `size:l` one `gh issue comment` with the reason before the headless escalation.

- [ ] **Step 1: Write the failing tests**

In `tests/run-plan-size-tests.sh`, insert directly before the line `printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"`:

```bash
# --- the /enrich fences -----------------------------------------------------

# first_fence <file> <heading> — the first ```bash fence under the heading whose
# text starts with <heading> (any level), up to the next heading of the same or
# higher level.
first_fence() {
  awk -v want="$2" '
    /^##+ / {
      level = match($0, /[^#]/) - 1
      if (on && level <= onlevel) exit
      if (index($0, substr($0, 1, level) " " want) == 1) { on = 1; onlevel = level }
    }
    on && /^```bash$/ { code = 1; next }
    code && /^```$/ { exit }
    code && on { print }
  ' "$1"
}

mkdir -p "$WORK/home/.claude/scripts/lib"
cp "$LIB" "$WORK/home/.claude/scripts/lib/plan-size.sh"
cp "$WORKFLOWS_LIB" "$WORK/home/.claude/scripts/lib/plan-workflows.sh"

# run_fence <fence> <dir> [<plan-file>] — run a doc fence the way /enrich does,
# with `gh` replaced by the logging mock.
run_fence() {
  local fence="$1" dir="$2" plan="${3:-}"
  ( cd "$dir" \
    && env HOME="$WORK/home" PATH="$ROOT/tests/mocks:$PATH" GH_MOCK_LOG="$dir/gh.log" ISSUE=694 \
      bash -c "$(printf '%s\n' "$fence" | sed "s#<plan-file>#$plan#g")" 2>&1 )
}

section "/enrich Step 5.6 measures the plan"

measure="$(first_fence "$ENRICH" "Step 5.6")"
assert_has "Step 5.6 has a bash fence that sources plan-size.sh" 'plan-size.sh' "$measure"
for spec in "1 3 s" "4 10 m" "9 4 l"; do
  IFS=' ' read -r t f want <<< "$spec"
  dir="$WORK/measure-$want"; mkdir -p "$dir"
  plan_with "$t" "$f" > "$dir/plan.md"
  run_fence "$measure" "$dir" "$dir/plan.md" >/dev/null
  assert_eq "Step 5.6 writes plan-size.txt for a $want plan" \
    "size=$want tasks=$t files=$f" "$(cat "$dir/plan-size.txt" 2>/dev/null || true)"
done

section "/enrich Step 6 writes exactly one size label"

write_label="$(first_fence "$ENRICH" "Write the size label")"
dir="$WORK/label-m"; mkdir -p "$dir"
printf 'size=m tasks=4 files=10\n' > "$dir/plan-size.txt"
run_fence "$write_label" "$dir" >/dev/null || true
log="$(cat "$dir/gh.log" 2>/dev/null || true)"
assert_has "the edit adds size:m and removes the other two" \
  'issue edit 694 --add-label size:m --remove-label size:s,size:l' "$log"
create_l="$(grep -n 'label create size:l' "$dir/gh.log" | cut -d: -f1 || true)"
edit_n="$(grep -n 'issue edit' "$dir/gh.log" | cut -d: -f1 || true)"
if [[ -n "$create_l" && -n "$edit_n" ]] && (( create_l < edit_n )); then
  pass "the labels are created before the edit"
else
  fail "the labels are created before the edit" "create=$create_l edit=$edit_n"
fi

dir="$WORK/label-none"; mkdir -p "$dir"
if run_fence "$write_label" "$dir" >/dev/null; then
  fail "a missing plan-size.txt stops the label write"
else
  pass "a missing plan-size.txt stops the label write"
fi
assert_eq "a missing plan-size.txt makes no gh call" "" "$(cat "$dir/gh.log" 2>/dev/null || true)"

section "/enrich headless size:l posts the reason"

reason="$(first_fence "$ENRICH" '`size:l` under')"
dir="$WORK/reason"; mkdir -p "$dir"
printf 'size=l tasks=9 files=4\n' > "$dir/plan-size.txt"
run_fence "$reason" "$dir" >/dev/null || true
assert_has "the comment names the size and the counts" \
  'issue comment 694 --body ⚠️ size:l (9 tasks, 4 files)' "$(cat "$dir/gh.log" 2>/dev/null || true)"

section "/enrich command text"

doc="$(cat "$ENRICH")"
headless="$(awk '/^## Headless mode$/{on=1; print; next} on && /^## /{exit} on{print}' "$ENRICH")"
policy="$(printf '%s\n' "$headless" | awk '/^### Accept-low policy$/{on=1; print; next} on && /^### /{exit} on{print}')"
assert_has "headless mode lists size:l as a trigger" '- **a `size:l` plan**' "$headless"
assert_has "the accept-low policy keeps size:l escalating" '`size:l` plan** (Step 5.6) still escalates' "$policy"
assert_has "a human-present size:l run proposes a split" 'Split into sub-issues (Recommended)' "$doc"
assert_has "split parts are chained with ADR-003 markers" '`Blocked by: #<number of part k-1>`' "$doc"
assert_has "split parts get their own enrichment" '--label needs-enrichment --body-file part-<k>.md' "$doc"
assert_has "Step 5.6 documents the l threshold" '| `size:l` | 8 or more tasks, **or** 30 or more files |' "$doc"
assert_has "Step 5.6 documents the s threshold" '| `size:s` | at most 2 tasks **and** at most 5 files |' "$doc"
if [[ "$PLAN_SIZE_L_MIN_TASKS/$PLAN_SIZE_L_MIN_FILES/$PLAN_SIZE_S_MAX_TASKS/$PLAN_SIZE_S_MAX_FILES" == "8/30/2/5" ]]; then
  pass "the documented thresholds match the library"
else
  fail "the documented thresholds match the library"
fi
```

- [ ] **Step 2: Run them to verify they fail**

Run: `bash tests/run-plan-size-tests.sh`
Expected: the Step 5.6, Step 6, headless-reason and command-text assertions fail (no such sections yet); the 38 earlier ones pass.

- [ ] **Step 3: Add the headless trigger and the Accept-low note**

In `commands/enrich.md`, `## Headless mode`, directly after the bullet

```markdown
- **any `[low]`-confidence assumption** — unless `$ACCEPT_LOW` is `yes`
  (see [Accept-low policy](#accept-low-policy)),
```

add:

```markdown
- **a `size:l` plan** (see [Step 5.6](#step-56--size-the-plan)): this one
  completes Step 6 first, then escalates,
```

In `### Accept-low policy`, directly after the line `  the flag. The policy loosens `[low]` and nothing else.`, add:

```markdown
- A **`size:l` plan** (Step 5.6) still escalates too: plan size is not a
  confidence level.
```

- [ ] **Step 4: Add Step 5.6**

In the **GitHub** section, directly before the first `### Step 6 — Update the issue body` heading (after Step 5.5's last paragraph), insert, followed by one blank line:

````markdown
### Step 5.6 — Size the plan

Bridge's dispatch ladder sorts by `size:s` / `size:m` / `size:l` (unlabelled
counts as `m`), and `size:l` means "split before dispatch" (#694). Measure the
committed plan file (`<plan-file>` is the plan path from Step 4). Only lines
outside fenced blocks count:

- **tasks**: `## Task N` / `### Task N` headings, the `classify-turns.sh` contract
- **files**: distinct paths on the file-list lines (`Create:`, `Modify:`,
  `Edit:`, `Delete:`, `Rename:`, `Test:`)

| Size | Rule |
|---|---|
| `size:l` | 8 or more tasks, **or** 30 or more files |
| `size:s` | at most 2 tasks **and** at most 5 files |
| `size:m` | everything else |

The thresholds live in `scripts/lib/plan-size.sh`. Change them there and in this
table together.

```bash
source "$HOME/.claude/scripts/lib/plan-size.sh"
tasks=$(plan_task_count < "<plan-file>")
files=$(plan_file_count < "<plan-file>")
size=$(plan_size_for "$tasks" "$files")
printf 'size=%s tasks=%s files=%s\n' "$size" "$tasks" "$files" | tee plan-size.txt
```

Step 6 writes the label from `plan-size.txt`. For `s` and `m` nothing else
happens here. For `l`, one of the two subsections below applies.

#### `size:l` with a human present: propose a split

Interactive and `--quick` runs (not `--headless`) ask one `AskUserQuestion`
before Step 6:

- **Split into sub-issues (Recommended)**: show the proposed parts, consecutive
  task ranges of the plan, each small enough to size `m` or below, never cutting
  a task's test from its implementation.
- **Keep as one issue**: Step 6 runs unchanged and writes `size:l`.

On **Split**, create one issue per part, in order, each labelled
`needs-enrichment` so it gets its own `/enrich`:

```bash
gh issue create --title "<parent title> — part <k>/<n>: <summary>" \
  --label needs-enrichment --body-file part-<k>.md
```

`part-<k>.md` names the parent issue, the parent's spec and plan paths, and the
task range the part covers. A part that depends on the part before it gets an
ADR-003 marker on a line of its own, `Blocked by: #<number of part k-1>`, so
chain-dispatch walks the parts in order. Then Step 6 on the parent puts a
`## Split into` list of the part issues where the `## Implementation Plan`
section would go, still writes `size:l`, and clears the readiness labels as
usual: the parent is a tracking issue now, not a dispatch target. Step 7 lists
the part URLs and says to run `/enrich` on each.

#### `size:l` under `--headless`: escalate, never split

`size:l` is a [headless escalation trigger](#headless-mode), and `--accept-low`
does not loosen it. The run still completes Step 6 in full (body with the inlined
plan, the `size:l` label, readiness labels cleared), so the human arrives at a
complete plan and only has to choose between splitting it and dispatching it as
is. At the end of Step 6, in place of the plain lock release, post the reason:

```bash
read -r size tasks files < <(sed -E 's/^size=([sml]) tasks=([0-9]+) files=([0-9]+)$/\1 \2 \3/' plan-size.txt)
gh issue comment $ISSUE --body "⚠️ size:$size ($tasks tasks, $files files): split into sub-issues or dispatch by hand — headless /enrich does not split on its own."
```

Then run the escalation from [Headless mode](#headless-mode): `needs-human`
added and `enrichment-ongoing` removed in one `gh issue edit`, then the
read-back. `scripts/autopilot.sh` does not dispatch an issue that carries
`needs-human`.
````

- [ ] **Step 5: Add the label write to Step 6**

In the GitHub section's Step 6, directly before the first line starting `**Also clear the readiness labels** — ` (it follows the `#### When the plan does not fit …` subsection), insert:

````markdown
#### Write the size label

Write the size from Step 5.6 before the readiness labels go. Create the three
labels first: a repo that has never run `ensure-issue-labels.sh` lacks them, and
one missing label fails the whole edit (#455, #458). Then add this size and
remove the other two in one call, so a re-enriched issue never carries two sizes
(bridge's `sizeRank` takes the first match):

```bash
source "$HOME/.claude/scripts/lib/plan-size.sh"
size=$(sed -n 's/^size=\([sml]\) .*/\1/p' plan-size.txt)
[[ -n "$size" ]] || { echo "plan-size.txt missing or malformed, run Step 5.6 first" >&2; exit 1; }
for s in s m l; do
  gh label create "size:$s" --color "$(size_label_color "$s")" \
    --description "$(size_label_desc "$s")" 2>/dev/null || true
done
others=$(for s in s m l; do [[ "$s" == "$size" ]] || printf 'size:%s,' "$s"; done)
gh issue edit $ISSUE --add-label "size:$size" --remove-label "${others%,}"
```

#### Clear the readiness labels and release the lock
````

Then, in the same block, directly after the paragraph that ends ``then never be what leaves the issue in `/gh:implement`'s hard-stop state.``, add a blank line and:

```markdown
A headless `size:l` run (Step 5.6) does not run the third line on its own: it
posts the size reason and then releases the lock through the headless
escalation, `needs-human` and the lock removal in one edit.
```

- [ ] **Step 6: Extend Step 7**

In the GitHub section's `### Step 7 — Confirm` list, directly before the line `- "Issue is ready — run `/gh:implement $ISSUE` to trigger the agent-workflow."`, add:

```markdown
- The size from Step 5.6: `size:<s|m|l>` with its task and file counts
- After a split (Step 5.6): the part issue URLs, and in place of the line below:
  "Issue is split — run `/enrich` on each part."
- After a headless `size:l` escalation: in place of the line below: "Issue is
  enriched but `size:l` — escalated to `needs-human`."
```

- [ ] **Step 7: Run the tests to verify they pass**

Run: `bash tests/run-plan-size-tests.sh && bash tests/run-enrich-headless-doc-tests.sh && bash tests/run-plan-workflows-tests.sh && bash tests/run-enrich-cost-rules-doc-tests.sh`
Expected: `55 passed, 0 failed` for the first; the other three pass unchanged.

- [ ] **Step 8: Full suite, lint, commit**

Run: `bash tests/run-all.sh`
Expected: all suites pass.

Run: `pre-commit run --files commands/enrich.md tests/run-plan-size-tests.sh` (after `git add`; untracked files are skipped)
Expected: all hooks pass.

```bash
git add commands/enrich.md tests/run-plan-size-tests.sh
git commit -m "feat(enrich): write size labels and stop oversized plans (#694)"
```
