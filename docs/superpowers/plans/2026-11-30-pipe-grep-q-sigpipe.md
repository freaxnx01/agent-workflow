# No `printf | grep -q` under pipefail in tests/ — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove every `… | grep -q` pipe from `tests/run-*-tests.sh` so no match can be turned into a failure by SIGPIPE under `set -o pipefail`, and keep it that way with a guard runner.

**Architecture:** Mechanical conversion of 53 sites in 15 runners to here-strings (`grep -q… -- "$pat" <<< "$text"`), multi-stage pipes via a command substitution. One new guard runner (`tests/run-no-grep-q-pipe-tests.sh`), picked up by `tests/run-all.sh` discovery.

**Tech Stack:** Bash 5, `grep`, the repo's Layer-1 test conventions (`pass`/`fail` helpers, exit 0/1).

**Spec:** `docs/superpowers/specs/2026-11-30-pipe-grep-q-sigpipe-design.md`

## Global Constraints

- Do not loosen, remove or reword any assertion: each converted site keeps its pattern, grep flags and failure message.
- Do not edit `scripts/` (out of scope, see spec Discoveries) or any file outside `tests/`.
- Test scripts keep `set -euo pipefail` and `IFS=$'\n\t'`; quote every expansion.
- The SIGPIPE is statistical. One green run proves nothing: verify by repetition and under parallel load.
- Run `shellcheck -x -e SC1091` on every file you touch.

## File Structure

- Create: `tests/run-no-grep-q-pipe-tests.sh` — the guard.
- Modify (conversion only): the 15 runners reported by the guard's own output, for example `tests/run-enrich-batch-doc-tests.sh`, `tests/run-enrich-headless-doc-tests.sh`, `tests/run-azdo-cutover-doc-tests.sh`, `tests/run-azdo-validation-pool-tests.sh`, `tests/run-autopilot-driver-tests.sh`, `tests/run-azdo-markdown-doc-tests.sh`, `tests/run-enrich-cost-rules-doc-tests.sh`, and the single-site runners.

### Task 1: Guard runner that fails on the shape (RED)

**Files:**
- Create: `tests/run-no-grep-q-pipe-tests.sh`

**Interfaces:** none. Exit 0 when no runner contains the shape, 1 otherwise, listing `file:line: text` for every hit.

- [ ] **Step 1: Write the failing test**

```bash
#!/usr/bin/env bash
#
# run-no-grep-q-pipe-tests.sh — guard for #660.
#
# `producer | grep -q` under `set -o pipefail` is a flaky false failure:
# grep -q exits on the first match, the producer takes SIGPIPE (141) before it
# finishes writing, and pipefail turns the match into a failure. Same class as
# #280 (scripts/classify-turns.sh). Feed grep a here-string instead:
#   grep -q -- "$pattern" <<< "$text"
#
# Usage: tests/run-no-grep-q-pipe-tests.sh [DIR]   (DIR defaults to this directory)
# Exit codes: 0 no runner contains the shape; 1 at least one does.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIR="${1:-$HERE}"
SELF="$(basename "${BASH_SOURCE[0]}")"
# A pipe into grep with a -q flag cluster (-q, -qF, -Eq, -qx, ...) or --quiet.
SHAPE='\|[[:space:]]*grep([[:space:]]+-[A-Za-z-]+)*[[:space:]]+(-[A-Za-z]*q[A-Za-z]*|--quiet)'

hits=()
while IFS= read -r f; do
  [[ "$(basename "$f")" == "$SELF" ]] && continue
  while IFS= read -r line; do
    hits+=("$line")
  done < <(grep -nE "$SHAPE" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | sed "s|^|$(basename "$f"):|" || true)
done < <(find "$DIR" -maxdepth 1 -type f -name 'run-*-tests.sh' | sort)

if [[ ${#hits[@]} -eq 0 ]]; then
  printf '  ✓ no "| grep -q" pipe in run-*-tests.sh\n'
  exit 0
fi
printf '  ✗ %d "| grep -q" pipe(s) found; use a here-string (#660):\n' "${#hits[@]}"
printf '      %s\n' "${hits[@]}"
exit 1
```

The guard must also prove it can fail. Add a self-test at the end that builds a temp dir (`mktemp -d`, removed by `trap`), writes one file `run-x-tests.sh` containing `printf '%s\n' "$t" | grep -q foo` and one containing a here-string, runs the guard against that dir and asserts exit 1 and exit 0 respectively. A guard that is never seen failing is not a guard.

- [ ] **Step 2: Run it, expect FAIL**

Run: `bash tests/run-no-grep-q-pipe-tests.sh`
Expected: exit 1, 53 hits in 15 files (the count is the baseline for Task 2).

- [ ] **Step 3: Commit**

`git add tests/run-no-grep-q-pipe-tests.sh` first (pre-commit lints tracked files only), then commit `test(tests): add guard against grep -q pipes under pipefail (#660)`.

### Task 2: Convert every site to a here-string (GREEN)

**Files:**
- Modify: every runner the guard lists.

**Interfaces:** none.

Conversion rules, apply per site and keep the surrounding `if`/`&&` structure:

- `printf '%s\n' "$x" | grep -q… -- PAT` becomes `grep -q… -- PAT <<< "$x"`.
- `echo "$x" | grep -q… PAT` becomes `grep -q… PAT <<< "$x"`.
- Negation stays in front: `! printf … | grep -qF P` becomes `! grep -qF P <<< "$x"`.
- Multi-stage producers: capture the first stages, then here-string the result, for example
  `printf '%s\n' "$x" | tr -s '[:space:]' ' ' | grep -qF P` becomes
  `grep -qF P <<< "$(tr -s '[:space:]' ' ' <<< "$x")"`, and
  `printf '%s\n' "$x" | grep -A3 'gh label create' | grep -qF '|| true'` becomes
  `grep -qF '|| true' <<< "$(grep -A3 'gh label create' <<< "$x")"`.
- Keep `grep` flags, `--`, and the pattern argument exactly as they are. In `check()` of `tests/run-enrich-batch-doc-tests.sh` the line becomes `if grep -q "$flags" -- "$pattern" <<< "$text"; then`.
- A site inside `$(… && echo yes || echo no)` (`tests/run-new-milestone-tests.sh:74`) keeps that outer shape.
- `grep -c`, `grep -n | head -1` and other non-`-q` consumers are not touched (spec Discoveries).

- [ ] **Step 1: Convert `tests/run-enrich-batch-doc-tests.sh` first and measure**

Apply the rule to `check()` (line 35). Then verify the actual failure is gone, under load, because a quiet run proves nothing:

```bash
for j in 1 2 3 4 5 6; do
  ( f=0; for i in $(seq 1 15); do bash tests/run-enrich-batch-doc-tests.sh >/dev/null 2>&1 || f=$((f+1)); done; echo "failing_runs=$f/15" ) &
done; wait
```

Expected: six lines of `failing_runs=0/15` (before the fix: `15/15` each).

- [ ] **Step 2: Convert the remaining 14 runners**

Work through the guard's output list until it is empty. After each file run that runner once and confirm its pass count is unchanged from before the edit (record the count first with `bash <runner> | tail -3`).

- [ ] **Step 3: Run the guard and shellcheck**

Run: `bash tests/run-no-grep-q-pipe-tests.sh` — Expected: exit 0.
Run: `shellcheck -x -e SC1091 tests/run-*-tests.sh` — Expected: no new findings.

- [ ] **Step 4: Commit**

`fix(tests): feed grep -q a here-string, not a pipe, under pipefail (#660)` — body: the SIGPIPE mechanism, exit 141, the before/after numbers from the spec. Do not put `Closes #660` in any commit except the one intended to close it.

### Task 3: Verify by repetition

**Files:** none.

- [ ] **Step 1: `tests/run-all.sh` 20 times in a row**

```bash
for i in $(seq 1 20); do bash tests/run-all.sh >/dev/null 2>&1 || { echo "FAIL on run $i"; break; }; done; echo done
```

Expected: `done` with no `FAIL`.

- [ ] **Step 2: Same 20 runs with 3 copies in parallel**

Run three of the Step 1 loops at once. Expected: no `FAIL`. Report the numbers (runs, failures) in the PR body next to the before numbers from the spec.

- [ ] **Step 3: Confirm no assertion was dropped**

For each runner, the `✓` count from before and after must match, plus the one new guard runner. Report any difference.
