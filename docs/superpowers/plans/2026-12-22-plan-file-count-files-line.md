# plan_file_count reads the Files line (#1012) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `plan_file_count` counts the paths a plan lists on or under a `**Files:**` line.

**Architecture:** The awk program in `plan_file_count` gains a small block state (`in_files`, `listed`). The labelled-line rule, the path filter and the de-duplication stay as they are.

**Tech Stack:** Bash 5, awk (must run on mawk, no gawk extensions), Layer-1 bash tests.

**Spec:** `docs/superpowers/specs/2026-12-22-plan-file-count-files-line-design.md`

## Global Constraints

- Do not change the `PLAN_SIZE_*` thresholds, `_FENCE_AWK` or `plan_workflow_paths`.
- Existing assertions in `tests/run-plan-size-tests.sh` stay unmodified and green.
- In the test file, build task headings with `$h`, never as literal heading lines (see its header comment).
- Scripts stay clean under `shellcheck -x -e SC1091`.

## Review Focus

Each line is pinned by a test in Task 1.

- A blank line between `**Files:**` and its list (Markdown linters add one): the list still counts.
- A one-line `**Files:**` followed by a blank line and `- [ ]` steps: paths in the steps do not count.
- `**Files:** none (see ...)` that mentions a path: counts 0.
- A `Do not modify` or `Read` bullet in the block: does not count, and later bullets still do.
- The same path in a Files list and on a `Modify:` line: counts once.

---

### Task 1: Count paths in Files blocks

**Files:** `scripts/lib/plan-size.sh`, `tests/run-plan-size-tests.sh`, `commands/enrich.md`

**Interfaces:**

- Consumes: `_FENCE_AWK` from `scripts/lib/plan-workflows.sh` (sets `skip`).
- Produces: `plan_file_count`, unchanged signature: plan on stdin, one integer on stdout.

- [ ] **Step 1: Write the failing tests.** In `tests/run-plan-size-tests.sh`, insert after the assertion `an empty plan has 0 files`:

```bash
# files_in <want> <label> <line>... — the plan made of these lines counts <want> files.
files_in() {
  local want="$1" label="$2"
  shift 2
  assert_eq "$label" "$want" "$(printf '%s\n' "$@" | plan_file_count)"
}

files_in 3 "bare bullets under a Files line count" \
  '**Files:**' '- `a/one.sh`' '- `a/two.sh:3-9` (new)' '- a/three.sh'
files_in 2 "a blank line between the Files line and its list is fine" \
  '**Files:**' '' '- `a/one.sh`' '- `a/two.sh`'
files_in 2 "backticked paths on the Files line count, other tokens do not" \
  '**Files:** `a/one.sh` (`some_function`), `two.md`'
files_in 1 "a Files label with a parenthetical counts" '**Files (per concept):** `a/one.sh`'
files_in 0 "a none line that mentions a path counts 0" '**Files:** none (see `a/one.sh`)'
files_in 1 "the block ends at a blank line after the list" \
  '**Files:**' '- `a/one.sh`' '' '- `not/listed.sh`'
files_in 1 "the block ends at a heading" \
  '**Files:**' '- `a/one.sh`' "$h Notes" '- `not/listed.sh`'
files_in 1 "the block ends at a checkbox step" \
  '**Files:**' '- `a/one.sh`' '- [ ] `not/listed.sh`' '- `not/either.sh`'
files_in 1 "steps after a one-line Files entry do not count" \
  '**Files:** `a/one.sh`' '' '- [ ] **Step 1:** run `tests/x.sh`' '- `not/listed.sh`'
files_in 2 "read-only and prose bullets are skipped without ending the block" \
  '**Files:**' '- `a/one.sh`' '- Read: `r/no.sh`' '- **Do not modify:** `n/no.sh`' \
  '- source `lib/no.sh` first' '- `a/two.sh`'
files_in 1 "a write verb with a parenthetical counts inside the block" \
  '**Files:**' '- Modify (docs only): `a/one.md`'
files_in 1 "the same path in a Files list and on a Modify line counts once" \
  '**Files:** `a/one.sh`' '' '- Modify: `a/one.sh:10`'
files_in 1 "a Files block inside a fence does not count" \
  '**Files:** `a/one.sh`' '```markdown' '**Files:**' '- `b/two.sh`' '```'
```

Then insert at the end of the `size from fixture plans` section, after its loop:

```bash
{
  printf '%s Task 1: a\n\n**Files:**\n' "$h"
  for (( i = 1; i <= 30; i++ )); do printf -- '- `scripts/f%d.sh`\n' "$i"; done
  printf '\n%s Task 2: b\n\n**Files:** none (verification only)\n' "$h"
} > "$WORK/plan.md"
assert_eq "2 tasks with 30 paths under a Files line → l" "l" \
  "$(plan_size_for "$(plan_task_count < "$WORK/plan.md")" "$(plan_file_count < "$WORK/plan.md")")"
```

- [ ] **Step 2: Run the tests.** Run `bash tests/run-plan-size-tests.sh`. Expected: FAIL, among others `bare bullets under a Files line count` with `expected: 3 | actual: 0`. All older assertions pass.

- [ ] **Step 3: Implement.** In `scripts/lib/plan-size.sh`, replace the comment above `plan_file_count` and the function with the listing below. The block rules were measured against all committed plans, so keep them as written:

```bash
# Counts the paths a plan writes, in the two forms plans use (#1012):
#   - labelled lines, as plan_workflow_paths reads them, plus `Test:` (test files
#     are written too);
#   - a `**Files:**` line and the bullet list under it. A bullet counts only when
#     it starts with a path or a write verb, so `Read:` and prose bullets do not.
#     A blank line ends the block only once something was listed.
# Only path-like tokens count, so a backticked note on a file line (`HAS_PLAN=`,
# a heading quoted as an anchor) is not a file.
plan_file_count() {
  awk "$_FENCE_AWK"'
    function emit_paths(line) {
      sub(/[[:space:]](—|–|--)[[:space:]].*$/, "", line)
      if (line !~ /`/) { print line; return }
      while (match(line, /`[^`]+`/)) {
        print substr(line, RSTART + 1, RLENGTH - 2)
        line = substr(line, RSTART + RLENGTH)
      }
    }
    function after_label(line) { sub(/^[^:]*:\**[[:space:]]*/, "", line); return line }
    skip { next }
    /^[[:space:]]*[-*]?[[:space:]]*\**(Create|Modify|Edit|Delete|Rename|Test)\**:/ {
      listed = 1; emit_paths(after_label($0)); next
    }
    tolower($0) ~ /^\**files( \([^)]*\))?\**:/ {
      rest = after_label($0)
      in_files = 1; listed = (rest != "")
      if (rest ~ /`/ && tolower(rest) !~ /^none/) emit_paths(rest)
      next
    }
    !in_files { next }
    /^[[:space:]]*$/ { if (listed) in_files = 0; next }
    /^[[:space:]]*[-*][[:space:]]+\[[ xX]\]/ { in_files = 0; next }
    /^[[:space:]]*[-*][[:space:]]/ {
      listed = 1
      item = $0; sub(/^[[:space:]]*[-*][[:space:]]+/, "", item)
      if (item ~ /^\**(Create|Modify|Edit|Delete|Rename|Test) \([^)]*\)\**:/) emit_paths(after_label(item))
      else if (item ~ /^\**`/ || item ~ /^[A-Za-z0-9_.\/-]+([[:space:]]+(—|–|--)[[:space:]].*)?$/) emit_paths(item)
      next
    }
    /^[[:space:]]/ { next }
    { in_files = 0 }
  ' | sed -E 's/:[0-9]+(-[0-9]+)?$//' \
    | { grep -E '^[A-Za-z0-9_./-]+$' || true; } \
    | { grep -E '[./]' || true; } \
    | sort -u | wc -l | tr -d ' '
}
```

In the same file's header, change the `plan_file_count` line to `stdin plan -> number of distinct paths on file-list lines and in **Files:** blocks. Query.`

- [ ] **Step 4: Update the command text.** In `commands/enrich.md`, Step 5.6, replace the **files** bullet with:

```markdown
- **files**: distinct paths on the file-list lines (`Create:`, `Modify:`,
  `Edit:`, `Delete:`, `Rename:`, `Test:`), on a `**Files:**` line, and in the
  bullet list under it
```

- [ ] **Step 5: Verify.** Run `bash tests/run-plan-size-tests.sh`, `bash tests/run-plan-workflows-tests.sh` and `shellcheck -x -e SC1091 scripts/lib/plan-size.sh tests/run-plan-size-tests.sh`. Expected: all assertions pass, no shellcheck output. Then run the full suite with `bash tests/run-all.sh`. Expected: all green.

- [ ] **Step 6: Commit.**

```bash
git add scripts/lib/plan-size.sh tests/run-plan-size-tests.sh commands/enrich.md
git commit -m "fix(plan-size): count paths listed under Files lines" -m "Closes #1012"
```
