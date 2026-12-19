# ADR Numbering Check Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fail the PR test job when the `## ADR-NNN` headings in `docs/DECISIONS.md` are not numbered 1, 2, 3, … with no gap, duplicate or reordering.

**Architecture:** A standalone `scripts/check-adr-sequence.sh <file>` holds the logic. A new Layer-1 runner, `tests/run-adr-sequence-tests.sh`, drives it against fixture files and against the real `docs/DECISIONS.md`. `tests/run-all.sh` discovers the runner by name, and `.github/workflows/lint.yml:58` runs `run-all.sh` on every PR, so no workflow edit is needed.

**Tech Stack:** Bash 5, awk, the house Layer-1 test style (see `tests/run-milestone-due-tests.sh`).

**Spec:** `docs/superpowers/specs/2026-12-19-adr-sequence-check-design.md`

## Global Constraints

- **Do not edit `docs/DECISIONS.md`.** ADR-020 already exists at `docs/DECISIONS.md:1806` (landed in #763), and the file is append-only. #637 amends ADR-020 separately.
- Do not edit `.github/workflows/*`. The new runner is discovered automatically.
- The script prelude is `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`. The script must pass `shellcheck -x`.
- Exit codes: `0` contiguous; `1` sequence broken or no ADR headings; `2` usage error (missing argument or unreadable file).
- Heading match is `^## ADR-([0-9]+)` only. Leading zeros are allowed (`ADR-001` is 1).

## Review Focus

- A `### ADR-…` sub-heading or an `ADR-020` reference in prose must **not** count as an entry. Covered by the `prose-refs.md` fixture.
- A duplicated number (two `## ADR-020` blocks, e.g. from re-running the #637 amendment as a new block) must fail. Covered by `duplicate.md`.
- An empty or wrong file must fail, not pass vacuously. Covered by `no-headings.md`.
- Numbers ≥ 100 (`ADR-100`) must parse as decimal, not octal. `08`/`09` would break `$((10#…))` handling if done in bash arithmetic without base 10. Covered by `contiguous.md` running through ADR-010.
- The failure message names the file, the line, and the expected number, so whoever hits it at PR time can fix it without reading the script.

---

### Task 1: ADR sequence check script with fixture tests

**Files:** `scripts/check-adr-sequence.sh`, `tests/run-adr-sequence-tests.sh`, `tests/fixtures/adr-sequence/contiguous.md`, `tests/fixtures/adr-sequence/gap.md`, `tests/fixtures/adr-sequence/duplicate.md`, `tests/fixtures/adr-sequence/out-of-order.md`, `tests/fixtures/adr-sequence/starts-at-two.md`, `tests/fixtures/adr-sequence/no-headings.md`, `tests/fixtures/adr-sequence/prose-refs.md`

**Interfaces:**
- Produces: `scripts/check-adr-sequence.sh <decisions-file>`. On success it prints `ok: ADR-001..ADR-NNN (N entries)` to stdout and exits 0. On a break it prints one line per break to stderr, in the form `<file>:<line>: ADR-<got> follows ADR-<prev> (expected ADR-<want>)`. For the first heading the form is `<file>:<line>: first entry is ADR-<got> (expected ADR-001)`. It then exits 1. With no headings it prints `<file>: no '## ADR-NNN' headings found` and exits 1. Numbers print zero-padded to 3 digits.

- [ ] **Step 1: Write the fixtures**

Each fixture is a minimal markdown file with `## ADR-NNN — Title (2026-01-01)` headings and one line of body under each.
- `contiguous.md`: ADR-001 to ADR-010.
- `gap.md`: 001, 002, 004.
- `duplicate.md`: 001, 002, 002, 003.
- `out-of-order.md`: 001, 003, 002.
- `starts-at-two.md`: 002, 003.
- `no-headings.md`: `# Architecture Decisions` and a paragraph, no ADR headings.
- `prose-refs.md`: headings 001 and 002. The body of 002 contains `see ADR-007` and a `### ADR-009 notes` sub-heading.

- [ ] **Step 2: Write the failing test runner**

Create `tests/run-adr-sequence-tests.sh` in the house style of `tests/run-milestone-due-tests.sh`: the same `section`/`pass`/`fail` helpers and summary, exit 1 on any failure. `SCRIPT="$ROOT/scripts/check-adr-sequence.sh"`, `FX="$ROOT/tests/fixtures/adr-sequence"`. Capture the exit code with `rc=0; out=$(bash "$SCRIPT" … 2>&1) || rc=$?`. Assertions:

| Case | Expected rc | Output must contain |
|---|---|---|
| `contiguous.md` | 0 | `ok: ADR-001..ADR-010` |
| `prose-refs.md` | 0 | `ok: ADR-001..ADR-002` |
| `gap.md` | 1 | `ADR-004 follows ADR-002 (expected ADR-003)` |
| `duplicate.md` | 1 | `ADR-002 follows ADR-002 (expected ADR-003)` |
| `out-of-order.md` | 1 | `ADR-003 follows ADR-001 (expected ADR-002)` |
| `starts-at-two.md` | 1 | `first entry is ADR-002 (expected ADR-001)` |
| `no-headings.md` | 1 | `no '## ADR-NNN' headings found` |
| no argument | 2 | — |
| `$FX/does-not-exist.md` | 2 | — |
| `$ROOT/docs/DECISIONS.md` | 0 | `ok: ADR-001..` |

Also assert that the `gap.md` failure line starts with `$FX/gap.md:` followed by the line number of the ADR-004 heading. Compute that number in the test with `grep -n '^## ADR-004' "$FX/gap.md" | cut -d: -f1`.

- [ ] **Step 3: Run it and confirm it fails**

Run: `bash tests/run-adr-sequence-tests.sh`
Expected: exit 1. Every case fails because `scripts/check-adr-sequence.sh` does not exist yet.

- [ ] **Step 4: Implement `scripts/check-adr-sequence.sh`**

Put a header comment in the style of `scripts/check-major-drift.sh`. It says why the script exists (ADR-020 went missing while ADR-023/024 cited it, #697), documents the exit codes, and gives usage. Guard with `[[ $# -eq 1 && -r "$1" ]]`; otherwise print usage to stderr and exit 2. Do the scan in a single `awk` pass that matches `/^## ADR-[0-9]+/`, extracts the digits, converts them with `+0` (decimal, so no octal trap), and compares against `prev+1`. Print the messages exactly as in the Interfaces block, and let awk's exit status carry 0 or 1.

- [ ] **Step 5: Run the tests and confirm they pass**

Run: `bash tests/run-adr-sequence-tests.sh && shellcheck -x -e SC1091 scripts/check-adr-sequence.sh tests/run-adr-sequence-tests.sh`
Expected: every case passes, exit 0, and no shellcheck output.

- [ ] **Step 6: Commit**

```bash
git add scripts/check-adr-sequence.sh tests/run-adr-sequence-tests.sh tests/fixtures/adr-sequence/
git commit -m "test(decisions): fail when ADR numbers in DECISIONS.md have a gap (#697)"
```

### Task 2: Full-suite verification

**Files:** none (verification only)

- [ ] **Step 1: Run the full Layer-1 suite**

Run: `bash tests/run-all.sh`
Expected: exit 0, and the output lists `run-adr-sequence-tests.sh` among the discovered runners.

- [ ] **Step 2: Confirm DECISIONS.md is untouched**

Run: `git diff --stat origin/main -- docs/DECISIONS.md .github/workflows/`
Expected: no output.
