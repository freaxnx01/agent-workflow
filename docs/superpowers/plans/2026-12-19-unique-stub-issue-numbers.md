# Unique stub issue numbers Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the Layer-1 suite fail when two Layer-2 callers share a stub `issue-number` (`agent-implement.test.yml`) or `pr-number` (`agent-review.test.yml`), so a caller can no longer be cancelled at startup by a duplicate concurrency group unnoticed (#531).

**Architecture:** A new section in `tests/run-script-tests.sh`, placed directly after the `agent-review.test.yml — caller permissions cover the callee (#739)` section. A `python3` + PyYAML helper lists `<job-id> <value>` for each caller of the callee; an `awk` helper reports values used more than once. A fixture with a known duplicate is the negative control.

**Tech Stack:** Bash 5, `python3` + PyYAML (already used by `perm_union` in the same file), `awk`.

**Spec:** [docs/superpowers/specs/2026-12-19-unique-stub-issue-numbers-design.md](../specs/2026-12-19-unique-stub-issue-numbers-design.md)

## Global Constraints

- No workflow file changes. Do not renumber any stub job: the current numbers are unique.
- Use the file's existing `section`, `assert_equals`, `assert_contains` helpers; no new assertion helpers.
- No `| grep -q`, `| grep -m` or `| awk '…exit…'` pipes — `tests/run-no-grep-q-pipe-tests.sh` rejects them (#660, #831).
- `shellcheck -x` must pass on `tests/run-script-tests.sh`.

## Review Focus

- A job that calls a *different* workflow with the same number must not count as a duplicate. Pinned by the `call-other` job in the fixture (Task 1).
- A parser that returns nothing must not pass. Pinned by the fixture assertion and the "at least one caller" assertions (Task 1).
- The failure must name the jobs, not just the number. Pinned by the exact fixture output `9014: call-a call-b` (Task 1).

---

### Task 1: Duplicate stub number check with fixture

**Files:** `tests/run-script-tests.sh`, `tests/fixtures/test-workflow-duplicate-stub-numbers.yml`

- Create: `tests/fixtures/test-workflow-duplicate-stub-numbers.yml`
- Modify: `tests/run-script-tests.sh` (new section after the `#739` permissions section, before `section "agent-implement.yml — a failed agent run fails the implement gate job (#439)"`)

**Interfaces:**
- Produces: `stub_numbers FILE CALLEE KEY` — stdout one `<job-id> <value>` line per job in `FILE` whose `uses:` ends with `CALLEE` and whose `with:` contains `KEY`, in file order.
- Produces: `stub_number_dupes` — reads `stub_numbers` output on stdin; stdout one `<value>: <job-id> <job-id>…` line per value seen more than once, job ids in input order, lines sorted by value. Empty when all unique.

- [ ] **Step 1: Write the fixture**

`tests/fixtures/test-workflow-duplicate-stub-numbers.yml`:

```yaml
name: fixture-duplicate-stub-numbers
on: workflow_dispatch
jobs:
  call-a:
    uses: ./.github/workflows/agent-implement.yml
    with:
      issue-number: 9014
  call-b:
    uses: ./.github/workflows/agent-implement.yml
    with:
      issue-number: 9014
  call-c:
    uses: ./.github/workflows/agent-implement.yml
    with:
      issue-number: 9015
  call-other:
    uses: ./.github/workflows/agent-review.yml
    with:
      issue-number: 9014
```

- [ ] **Step 2: Write the failing assertions**

```bash
section "Layer-2 test callers use unique stub numbers (#531)"

# Both callees key their concurrency group on this input, so two callers that
# pass the same number share a group and one cancels the other at startup.
# #527 shipped call-opencode-model-not-found with issue-number 9014, already
# taken; it was cancelled on every run until a344d27 renumbered it.
DUP_FIXTURE="$FIXTURES/test-workflow-duplicate-stub-numbers.yml"
assert_equals "$(stub_numbers "$DUP_FIXTURE" agent-implement.yml issue-number | stub_number_dupes)" \
  "9014: call-a call-b" \
  "the check reports a duplicated stub number and names both jobs (negative control)"

impl_numbers="$(stub_numbers "$ROOT/.github/workflows/agent-implement.test.yml" agent-implement.yml issue-number)"
assert_equals "$([[ -n "$impl_numbers" ]] && echo yes || echo no)" "yes" \
  "agent-implement.test.yml callers are found"
assert_equals "$(stub_number_dupes <<< "$impl_numbers")" "" \
  "every agent-implement.test.yml caller passes its own issue-number"

review_numbers="$(stub_numbers "$ROOT/.github/workflows/agent-review.test.yml" agent-review.yml pr-number)"
assert_equals "$([[ -n "$review_numbers" ]] && echo yes || echo no)" "yes" \
  "agent-review.test.yml callers are found"
assert_equals "$(stub_number_dupes <<< "$review_numbers")" "" \
  "every agent-review.test.yml caller passes its own pr-number"
```

- [ ] **Step 3: Run to verify it fails**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -20`
Expected: FAIL — `stub_numbers: command not found` and the negative-control assertion fails.

- [ ] **Step 4: Implement the two helpers above the assertions in the same section**

`stub_numbers` follows the `perm_union` pattern: `python3 -c '…' "$1" "$2" "$3"` with `yaml.safe_load`, iterating `(d.get("jobs") or {}).items()`, keeping jobs where `str(job.get("uses", "")).endswith(callee)` and `key in (job.get("with") or {})`, printing `job_id` and `str(value)` separated by a space. Use only double quotes inside the Python (the program is single-quoted in bash).

`stub_number_dupes` is a single `awk` program with no `exit`, followed by `sort`:

```bash
stub_number_dupes() {
  awk '{ n[$2]++; jobs[$2] = jobs[$2] " " $1 }
       END { for (v in n) if (n[v] > 1) print v ":" jobs[v] }' | sort
}
```

- [ ] **Step 5: Run to verify it passes**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5`
Expected: the five new assertions pass; summary line `✓ N/N tests passed`.

- [ ] **Step 6: Commit**

```bash
git add tests/run-script-tests.sh tests/fixtures/test-workflow-duplicate-stub-numbers.yml
git commit -m "test(act): detect duplicate stub numbers in Layer-2 test callers (#531)"
```

### Task 2: Full-suite verification

**Files:** none (verification only)

- [ ] **Step 1: Run the full Layer-1 suite**

Run: `bash tests/run-all.sh`
Expected: exit 0 (includes `run-no-grep-q-pipe-tests.sh`, which scans the new section).

- [ ] **Step 2: Lint**

Run: `shellcheck -x -e SC1091 tests/run-script-tests.sh`
Expected: no output, exit 0.
