# Workflow Guard Reads Files Lines Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A workflow file named on a plan's Files line, or in the list under it, triggers the `/enrich` warning and the `/gh:implement` stop.

**Architecture:** The Files-block parser moves from `plan_file_count` into a shared awk program in `plan-workflows.sh`. `plan_workflow_paths` and `plan_file_count` both run it, and each keeps its own path filter.

**Tech Stack:** Bash, awk.

**Spec:** `docs/superpowers/specs/2026-12-29-plan-workflow-paths-files-line-design.md`

## Global Constraints

- The shared program lives in `plan-workflows.sh`, not in a new file: the command fences source only that file.
- `Test:` entries count for `plan_file_count` and never for `plan_workflow_paths`.
- Do not change `_FENCE_AWK`, `plan_section`, the warning and stop texts, the size thresholds or `plan-scope.sh`.
- Existing assertions stay unchanged and pass. Tests use no network.
- `shellcheck -x -e SC1091` is clean on every file touched.
- In test fixtures, build plan headings with `printf`, never as literal heading lines at column 0.

## Review Focus

- A workflow file the plan only reads, nested under a `Read:` bullet: no stop. Pinned in Task 1.
- An unquoted path on the Files line: still a write. Pinned in Tasks 1 and 2.
- `none (see …)` naming a workflow file: no stop. Pinned in Task 1.
- A bullet after the Files block has ended: not a write. Pinned in Task 1.
- A Files block inside a fenced example: not a write. Pinned in Task 1.

---

### Task 1: Shared parser and the workflow guard

**Files:** `scripts/lib/plan-workflows.sh`, `tests/run-plan-workflows-tests.sh`, `CHANGELOG.md`

**Interfaces:**

- Produces: `_PLAN_FILE_ENTRIES_AWK`, a shell variable holding an awk program that includes `_FENCE_AWK`. Run it as `awk -v with_tests=0|1 "$_PLAN_FILE_ENTRIES_AWK"`; it reads a plan on stdin and prints one raw path token per line.
- `plan_workflow_paths` keeps its interface: stdin text, stdout unique workflow paths, one per line, exit 0 when there are none.

- [ ] **Step 1: Write the failing tests**

In `tests/run-plan-workflows-tests.sh`, directly above `section "plan_section"`:

```bash
section "plan_workflow_paths reads Files blocks (#1106)"

# writes_in <label> <want> <line>... — the workflow paths of a plan made of these lines.
writes_in() {
  local label="$1" want="$2"
  shift 2
  assert_eq "$label" "$want" "$(printf '%s\n' "$@" | plan_workflow_paths)"
}

wf='.github/workflows'
writes_in "a path on a one-line Files entry is a write" "$wf/a.yml" \
  "**Files:** \`$wf/a.yml\`, \`tests/x.sh\`"
writes_in "an unquoted path on the Files line is a write" "$wf/a.yml" "**Files:** $wf/a.yml"
writes_in "bullets under a Files line are writes" "$wf/a.yml"$'\n'"$wf/b.yml"$'\n'"$wf/c.yml" \
  '**Files:**' '' "- \`$wf/a.yml\`" "- $wf/b.yml" "- Modify (docs only): \`$wf/c.yml\`"
writes_in "paths nested under a Create bullet are writes" "$wf/a.yml" \
  '**Files:**' '' '- Create:' "  - \`$wf/a.yml\`"
writes_in "a none line that names a workflow is not a write" "" "**Files:** none (see \`$wf/a.yml\`)"
writes_in "Read, Test and Do-not-modify bullets are not writes" "" \
  '**Files:**' "- Read: \`$wf/a.yml\`" "- Test: \`$wf/b.yml\`" "- Test (e2e): \`$wf/c.yml\`" \
  "- **Do not modify:** \`$wf/d.yml\`" '- `scripts/x.sh`'
writes_in "paths nested under Read and Test bullets are not writes" "" \
  '**Files:**' '- Read:' "  - \`$wf/a.yml\`" '- Test:' "  - \`$wf/b.yml\`"
writes_in "commentary on the Files line is not a write" "" "**Files:** \`scripts/x.sh\` — see \`$wf/a.yml\`"
writes_in "a bullet after the block is not a write" "" \
  '**Files:**' '- `scripts/x.sh`' '' "- \`$wf/a.yml\`"
writes_in "a Files block inside a fence is not a write" "" \
  '```markdown' '**Files:**' "- \`$wf/a.yml\`" '```'
```

Next to the existing `run_enrich` assertions, after the `plan-workflow.md` ones:

```bash
printf '**Files:** `.github/workflows/files-line.yml`, `tests/x.sh`\n' > "$WORK/plan-files-line.md"
out="$(run_enrich "$WORK/plan-files-line.md")"
assert_has "a workflow file named only on a Files line is warned about (#1106)" '.github/workflows/files-line.yml' "$out"
```

After the existing `out="$(run_guard "$WORK/body-clean.md" …)"` assertion:

```bash
{ printf 'Original description.\n\n## Implementation Plan\n\n'; cat "$WORK/plan-files-line.md"; } > "$WORK/body-files-line.md"
out="$(run_guard "$WORK/body-files-line.md" "$WORK/stub-default.yml")"
assert_has "the guard stops on a workflow file named only on a Files line (#1106)" 'STOP: not labelling' "$out"
assert_has "that stop lists the file" '.github/workflows/files-line.yml' "$out"
```

- [ ] **Step 2: Run the suite and see it fail**

Run: `bash tests/run-plan-workflows-tests.sh`
Expected: the "is a write" / "are writes" cases on the Files line and its bullets fail, and so do the three command-fence assertions. The "not a write" cases already pass.

- [ ] **Step 3: Add the shared parser**

In `scripts/lib/plan-workflows.sh`, below `_FENCE_AWK`, with a comment that states: what counts as a file entry, that a line without backticks is read whole because missing a real write is the unsafe direction, that ` — ` commentary is cut, and that `Read…:` and `Do not …:` bullets hide the bullets nested under them. Keep the reason now given above `plan_workflow_paths` (a path in a comment must not become a hard stop).

```bash
_PLAN_FILE_ENTRIES_AWK="$_FENCE_AWK"'
  function emit_paths(line) {
    sub(/[[:space:]](—|–|--)[[:space:]].*$/, "", line)
    if (line !~ /`/) { print line; return }
    while (match(line, /`[^`]+`/)) {
      print substr(line, RSTART + 1, RLENGTH - 2)
      line = substr(line, RSTART + RLENGTH)
    }
  }
  function after_label(line) { sub(/^[^:]*:\**[[:space:]]*/, "", line); return line }
  function indent_of(line) { return match(line, /[^[:space:]]/) - 1 }
  # A labelled entry: a write, or a `Test:` entry the caller does not want.
  function labelled(line, text) {
    if (!with_tests && text ~ /^\**Test/) { unwritten = indent_of(line); return }
    unwritten = -1; emit_paths(after_label(text))
  }
  BEGIN { unwritten = -1 }
  skip { next }
  /^[[:space:]]*[-*]?[[:space:]]*\**(Create|Modify|Edit|Delete|Rename|Test)\**:/ {
    text = $0; sub(/^[[:space:]]*([-*][[:space:]]+)?/, "", text)
    listed = 1; labelled($0, text); next
  }
  tolower($0) ~ /^\**files( \([^)]*\))?\**:/ {
    rest = after_label($0)
    in_files = 1; listed = (rest != ""); unwritten = -1
    if (tolower(rest) !~ /^none/) emit_paths(rest)
    next
  }
  !in_files { next }
  /^[[:space:]]*$/ { if (listed) in_files = 0; next }
  /^[[:space:]]*[-*][[:space:]]+\[[ xX]\]/ { in_files = 0; next }
  /^[[:space:]]*[-*][[:space:]]/ {
    listed = 1
    if (unwritten >= 0 && indent_of($0) > unwritten) next
    unwritten = -1
    item = $0; sub(/^[[:space:]]*[-*][[:space:]]+/, "", item)
    if (item ~ /^\**(Create|Modify|Edit|Delete|Rename|Test) \([^)]*\)\**:/) labelled($0, item)
    else if (item ~ /^\**(Read|Do not )[^:]*:/) unwritten = indent_of($0)
    else if (item ~ /^\**`/ || item ~ /^[A-Za-z0-9_.*\/-]+([[:space:]]+(—|–|--)[[:space:]].*)?$/) emit_paths(item)
    next
  }
  /^[[:space:]]/ { next }
  { in_files = 0 }
'
```

- [ ] **Step 4: Use it in `plan_workflow_paths`**

Replace the function's awk program. The `grep`, `sed` and `sort` stages stay as they are:

```bash
plan_workflow_paths() {
  awk -v with_tests=0 "$_PLAN_FILE_ENTRIES_AWK" \
    | { grep -oE '\.github/workflows/[A-Za-z0-9._*/-]+' || true; } | sed -E 's/[.,;:]+$//' | sort -u
}
```

Update the "Detection reads …" paragraph in the file header: it now also reads the Files line and the list under it.

- [ ] **Step 5: Run the tests and lint**

Run: `bash tests/run-plan-workflows-tests.sh && bash tests/run-plan-size-tests.sh && shellcheck -x -e SC1091 scripts/lib/plan-workflows.sh tests/run-plan-workflows-tests.sh`
Expected: `0 failed` in both suites, no shellcheck output.

- [ ] **Step 6: Changelog and commit**

Add under `## [Unreleased]` / `### Fixed` in `CHANGELOG.md`:

```markdown
- **enrich:** the workflow-file guard also reads a plan's `**Files:**` line and the
  list under it. A workflow file named only there used to pass both the `/enrich`
  warning and the `/gh:implement` stop, and the run ended in a rejected push (#1106).
```

```bash
git add scripts/lib/plan-workflows.sh tests/run-plan-workflows-tests.sh CHANGELOG.md
git commit -m "fix(enrich): read Files lines in the workflow-file guard" -m "Closes #1106"
```

### Task 2: `plan_file_count` uses the shared parser

**Files:** `scripts/lib/plan-size.sh`, `tests/run-plan-size-tests.sh`

**Interfaces:**

- Consumes: `_PLAN_FILE_ENTRIES_AWK` from Task 1, with `with_tests=1`.
- `plan_file_count` keeps its interface: plan on stdin, a number on stdout.

- [ ] **Step 1: Write the failing tests**

In `tests/run-plan-size-tests.sh`, after the last `files_in` case:

```bash
files_in 1 "an unquoted path on the Files line counts" '**Files:** a/one.sh'
files_in 1 "paths nested under a Read bullet do not count" \
  '**Files:**' '- Read:' '  - `r/no.sh`' '- `a/one.sh`'
```

- [ ] **Step 2: Run the suite and see both fail**

Run: `bash tests/run-plan-size-tests.sh`
Expected: 2 failed, with actual counts 0 and 2.

- [ ] **Step 3: Replace the inline awk program**

In `plan_file_count`, replace the whole `awk "$_FENCE_AWK"'…'` program with the line below. The `sed`, `grep`, `sort` and `wc` stages stay as they are:

```bash
awk -v with_tests=1 "$_PLAN_FILE_ENTRIES_AWK"
```

Shorten the comment above the function: point to `_PLAN_FILE_ENTRIES_AWK` for what counts as an entry, and keep the note that only path-like tokens count and that `Test:` files are included.

- [ ] **Step 4: Run all tests and lint**

Run: `bash tests/run-all.sh && shellcheck -x -e SC1091 scripts/lib/plan-size.sh tests/run-plan-size-tests.sh`
Expected: every suite passes, no shellcheck output.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/plan-size.sh tests/run-plan-size-tests.sh
git commit -m "refactor(plan-size): share the file-entry parser with the workflow guard" -m "Refs #1106"
```
