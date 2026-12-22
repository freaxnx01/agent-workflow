# ADR numbering check — design

**Issue:** #697 · **Related:** #535 / #763 (where ADR-020 landed), #637 (ADR-020 amendment)

## Intent

`docs/DECISIONS.md` once jumped from ADR-019 to ADR-021 while ADR-023 and ADR-024
cited ADR-020. Nobody noticed for weeks, because nothing checks the numbering.
The issue asks for the missing entry and for a check that catches the next gap
at PR time.

## Current state

The missing entry is no longer missing. `## ADR-020 — Agents produce evidence; a
fresh gate job decides (2026-10-19)` sits at `docs/DECISIONS.md:1806`, between
ADR-019 and ADR-021. It landed with #763 (commit `13073de`, merged 2026-12-07),
dated as originally decided. The headings run 001 to 026 with no gap today. So
acceptance criteria 1–3 are already met, and this work is criterion 4 only.

## Goals

- A Layer-1 check that fails when the `## ADR-NNN` headings in a decisions file
  do not run 1, 2, 3, … in order.
- It runs on every PR. `tests/run-all.sh` discovers every `tests/run-*-tests.sh`,
  and the `test` job in `.github/workflows/lint.yml:58` runs `run-all.sh`, so a new
  runner is in CI with no workflow edit.

## Non-goals

- Editing `docs/DECISIONS.md`. The file is append-only, ADR-020 already exists,
  and #637 amends ADR-020 separately. A second ADR-020 block would itself break
  the new check.
- Checking ADR references in prose (`see ADR-020`) resolve. Useful, but not asked.
- Any change to the gate design (the issue's own out-of-scope).

## Approaches

1. **`scripts/check-adr-sequence.sh` + `tests/run-adr-sequence-tests.sh` with
   fixtures (chosen).** The script takes the file path as an argument, so fixture
   files cover each branch. The runner also runs it against the real file. This is
   what the CI stack overlay asks for: logic in `scripts/`, one fixture per branch.
2. **Inline step in `lint.yml`.** Rejected: the overlay forbids inline bash over
   5 lines in YAML and wants fixture tests; it would also need a workflow edit.
3. **An assertion in `tests/run-script-tests.sh`.** Rejected: that file is over
   5,600 lines, and the check has no fixtures that way.

## Design

`scripts/check-adr-sequence.sh <decisions-file>`:

- Reads headings matching `^## ADR-([0-9]+)` only. References in prose and
  `### ` sub-headings are ignored.
- The first number must be 1, and each next number must be the previous plus 1.
  This one rule catches a gap, a duplicate, and a misordered entry.
- Exit 0: the sequence is contiguous, and it prints `ok: ADR-001..ADR-NNN`.
- Exit 1: a break. It prints each break to stderr with its line number, e.g.
  `docs/DECISIONS.md:1845: ADR-021 follows ADR-019 (expected ADR-020)`.
- Exit 1 as well when the file has no ADR headings. An empty or wrong file must
  not pass.
- Exit 2: usage error (no argument, or the file does not exist).

Fixtures under `tests/fixtures/adr-sequence/`: contiguous, gap, duplicate,
out-of-order, no headings, and starts at 2.

## Self-review

- Every branch has a fixture. The real file passes today (001–026 checked by hand).
- No placeholders. Nothing here needs a person to decide.
