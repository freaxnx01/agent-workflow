# Review stub number input (#851) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the `review.yml` re-run stub (and every shipped copy of it) start when dispatched from the CLI/API, and add a Layer-1 check that catches a dispatch `type: number` input forwarded raw into a reusable workflow.

**Architecture:** A `gh workflow run -f pr-number=850` dispatch hands the stub the string `'850'`; forwarding `${{ inputs.pr-number }}` into `agent-review.yml`'s `type: number` input fails at startup with `Unexpected value '850'`. Wrap it in `fromJSON(...)` in every copy. A new awk-based checker, modelled on `scripts/check-caller-permissions.sh`, flags the raw form; a new test runner applies it to every shipped copy.

**Tech Stack:** Bash 5, awk, GitHub Actions YAML; Layer-1 tests discovered by `tests/run-all.sh`.

**Spec:** `docs/superpowers/specs/2026-12-19-review-stub-number-input-design.md`

## Global Constraints

- Do **not** change `agent-review.yml`'s `pr-number` input type (public interface).
- Scripts start with `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`.
- Checker exit codes: `0` clean, `1` findings, `2` bad arguments / unreadable file.
- Finding line format, verbatim: `<key>: forwards number input '<name>' as a string — wrap it in fromJSON()`
- The fixed form is exactly `pr-number: ${{ fromJSON(inputs.pr-number) }}` in all three copies.
- `actionlint` and `shellcheck -x` must stay clean.

## Review Focus

- A raw reference written as `${{ github.event.inputs.pr-number }}` must also be flagged — covered in Task 1 Step 1.
- A number input referenced inside a larger expression without `fromJSON` (e.g. `${{ inputs.n || 1 }}`) must be flagged; one wrapped in `fromJSON(` must not — Task 1 Step 1.
- A `type: string` or `type: boolean` dispatch input forwarded raw must **not** be flagged — Task 1 Step 1.
- A caller with no `workflow_dispatch` at all (e.g. `agent.yml`) is clean — Task 1 Step 1.
- The invariant must not pass vacuously when the doc fence or the generator function is renamed — "found" guards in Task 1 Step 1.

---

### Task 1: Checker, its tests, and the fix in all three stub copies

**Files:** `scripts/check-dispatch-number-inputs.sh`, `tests/run-dispatch-number-inputs-tests.sh`, `.github/workflows/review.yml`, `scripts/onboard-consumer.sh`, `docs/CONSUMER-SETUP.md`

- Create: `scripts/check-dispatch-number-inputs.sh`
- Create: `tests/run-dispatch-number-inputs-tests.sh`
- Modify: `.github/workflows/review.yml:29`
- Modify: `scripts/onboard-consumer.sh:514` (`build_review_yml`)
- Modify: `docs/CONSUMER-SETUP.md:489` (agent-review stub fence) and the trigger section after `:498`

**Interfaces:**
- Produces: `scripts/check-dispatch-number-inputs.sh <caller.yml|->` — `-` reads stdin; prints one finding line per offending `with:` key; exit codes per Global Constraints.

- [ ] **Step 1: Write the failing test runner `tests/run-dispatch-number-inputs-tests.sh`**

Copy the harness of `tests/run-caller-permissions-tests.sh` (section/pass/fail, `check` reading stdin via `< <(...)`, summary with exit 1 on failure, `yaml_fences` and `onboard_stub` helpers from its lines 92-115). `check()` runs `bash "$CHECK" - 2>&1` and sets `OUT`/`RC`. Cases (caller fed inline with `printf`):

```bash
DISPATCH=$'on:\n  workflow_dispatch:\n    inputs:\n      pr-number:\n        required: true\n        type: number\n      note:\n        type: string\n      dry:\n        type: boolean\njobs:\n  review:\n    uses: ./.github/workflows/agent-review.yml\n    with:\n'

check < <(printf '%s      pr-number: ${{ inputs.pr-number }}\n' "$DISPATCH")
assert_gap "pr-number: forwards number input 'pr-number' as a string — wrap it in fromJSON()" "a raw number input is reported (the #851 shape)"

check < <(printf '%s      pr-number: ${{ github.event.inputs.pr-number }}\n' "$DISPATCH")
assert_gap "forwards number input 'pr-number'" "github.event.inputs is reported too"

check < <(printf '%s      pr-number: ${{ inputs.pr-number || 1 }}\n' "$DISPATCH")
assert_gap "forwards number input 'pr-number'" "a raw reference inside a larger expression is reported"

check < <(printf '%s      pr-number: ${{ fromJSON(inputs.pr-number) }}\n' "$DISPATCH")
assert_clean "a fromJSON-wrapped number input passes"

check < <(printf '%s      note: ${{ inputs.note }}\n      dry: ${{ inputs.dry }}\n' "$DISPATCH")
assert_clean "string and boolean inputs are not reported"

check < "$ROOT/.github/workflows/agent.yml"
assert_clean "a caller without workflow_dispatch is clean"

RC=0; bash "$CHECK" >/dev/null 2>&1 || RC=$?   # expect 2
RC=0; bash "$CHECK" /nonexistent.yml >/dev/null 2>&1 || RC=$?   # expect 2
```

Invariant section: `check < "$ROOT/.github/workflows/review.yml"` → `assert_clean "this repo's review.yml forwards pr-number via fromJSON"`; `check < <(onboard_stub build_review_yml)` → clean; loop over `yaml_fences "$ROOT/docs/CONSUMER-SETUP.md" 'agent-review[.]yml@'` → each clean, then `(( n >= 1 ))` guard "found the documented review stub". Also guard that `onboard_stub build_review_yml` output contains `agent-review.yml@` (non-vacuous extraction).

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run-dispatch-number-inputs-tests.sh`
Expected: FAIL — the checker does not exist yet (every case fails).

- [ ] **Step 3: Implement `scripts/check-dispatch-number-inputs.sh`**

Header comment in the style of `check-caller-permissions.sh:1-25` citing #851 and the annotation text `Unexpected value '850'`. One awk pass, indentation-tracked like `permission_entries`: collect input names whose block under `on: > workflow_dispatch: > inputs:` has `type: number`; inside any job's `with:` block, for each `key: value` line where the value matches `(github\.event\.)?inputs\.<name>` for a collected name (whole-name match, so `pr-number-x` does not match `pr-number`) and the value does not contain `fromJSON(`, print the finding line. Since the number names are only known after the `on:` block, collect `with:` lines into an array and emit at `END`. Strip trailing `# comments` before matching.

- [ ] **Step 4: Run it — semantics pass, invariant still fails**

Run: `bash tests/run-dispatch-number-inputs-tests.sh`
Expected: semantics cases PASS; the three invariant cases FAIL with the #851 finding line.

- [ ] **Step 5: Fix the three stub copies**

In `.github/workflows/review.yml`, `scripts/onboard-consumer.sh` (`build_review_yml`, escaped as `\${{ fromJSON(inputs.pr-number) }}`) and the `docs/CONSUMER-SETUP.md` fence, replace the `pr-number:` line with `pr-number: ${{ fromJSON(inputs.pr-number) }}`, preceded by a comment line: `# A CLI/API dispatch delivers the number as a string; agent-review.yml's input is type: number (#851).` In `docs/CONSUMER-SETUP.md`, after the `gh workflow run agent-review.yml -f pr-number=N` block, add a bullet: **In agent-workflow itself** the stub is `review.yml` — `gh workflow run review.yml -f pr-number=N`; `agent-review.yml` is `workflow_call` only, so dispatching it returns 422.

- [ ] **Step 6: Run the full suite and lint**

Run: `bash tests/run-dispatch-number-inputs-tests.sh && bash tests/run-all.sh && actionlint && shellcheck -x -e SC1091 scripts/check-dispatch-number-inputs.sh tests/run-dispatch-number-inputs-tests.sh`
Expected: all pass, no lint output. `tests/run-onboard-stub-tests.sh` and `tests/run-caller-permissions-tests.sh` must still pass (they read the same generator).

- [ ] **Step 7: Commit**

```bash
git add scripts/check-dispatch-number-inputs.sh tests/run-dispatch-number-inputs-tests.sh .github/workflows/review.yml scripts/onboard-consumer.sh docs/CONSUMER-SETUP.md
git commit -m "fix(review): forward the dispatched pr-number through fromJSON

Closes #851"
```

### Task 2: Real dispatch after merge

**Files:** none (verification only)

- [ ] **Step 1: Dispatch against a non-pipeline PR**

Run (operator, after merge to `main`): `gh workflow run review.yml -f pr-number=<an open PR not authored by freaxnx01-pipeline[bot]>`
Expected: the run creates jobs and ends green with the refusal `::error::` annotation (author not allowlisted) — no agent call, no `startup_failure`.
