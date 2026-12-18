# Agent Wall-Clock Cap Scales With the Turn Budget — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a consumer leaves `claude-timeout-minutes` unset, derive the agent step's wall-clock cap from the turn budget (50/80/120/160 → 10/20/30/40 min, clamped below the job cap) and print the pairing in the run log.

**Architecture:** A new pure-bash script `scripts/classify-agent-timeout.sh` turns (turns, input, job cap) into an effective cap. `agent-implement.yml` runs it right after `Triage turns`, feeds its output to both Claude agent steps' `timeout-minutes`, and exposes it as a trusted implement output that the gate's timeout detector reads instead of the raw input.

**Tech Stack:** Bash 5, GitHub Actions YAML, `actionlint`, `shellcheck`, Layer-1 tests (`tests/run-all.sh` auto-discovers `tests/run-*-tests.sh`).

**Spec:** `docs/ai-notes/specs/2026-12-18-agent-wallclock-budget-design.md`

## Global Constraints

- Script prelude: `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`.
- Exit codes: `0` decided; `2` missing/invalid required env.
- `claude-timeout-minutes` input default becomes `0` (= auto). Any positive value is used verbatim, unclamped.
- Tier table (auto only): `TURNS` empty / non-integer / ≤ 50 → 10; ≤ 80 → 20; ≤ 120 → 30; > 120 → 40.
- Auto ceiling: `JOB_TIMEOUT_MINUTES − 5`, never below 1.
- OpenCode path unchanged. Job-level `timeout-minutes` default (30) unchanged.
- No new actions, no new packages.

## Review Focus

- `JOB_TIMEOUT_MINUTES` ≤ 5 → ceiling 1, not 0 or negative (a 0 step timeout must never be emitted). Test in Task 1.
- `TURNS` empty (stub-claude path, `Triage turns` skipped) → 10, no error. Test in Task 1.
- Leading-zero input like `08` must not be read as octal. Test in Task 1 (expect exit 2 for `CLAUDE_TIMEOUT_MINUTES=08`; accept only `0` or `^[1-9][0-9]*$`).
- Gate detector must receive the effective cap, never `0` (`detect-agent-timeout.sh` treats 0 as "no cap" and would never fire). Asserted in Task 2.
- Explicit consumer value larger than the job cap stays unclamped (unchanged behaviour, consumer's responsibility). Test in Task 1.

---

### Task 1: `classify-agent-timeout.sh` with Layer-1 tests

**Files:** `scripts/classify-agent-timeout.sh`, `tests/run-agent-wallclock-tests.sh`

- Create: `scripts/classify-agent-timeout.sh`
- Create: `tests/run-agent-wallclock-tests.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: `scripts/classify-agent-timeout.sh`. Env: `TURNS` (optional), `CLAUDE_TIMEOUT_MINUTES` (required, `0` or `^[1-9][0-9]*$`), `JOB_TIMEOUT_MINUTES` (required, `^[1-9][0-9]*$`). Writes `minutes=<N>` and `reason=<text>` to `$GITHUB_OUTPUT` when set, and always to stdout. Prints `::notice title=Agent budget::<TURNS or ?> turns, <N>-minute wall-clock cap (<reason>)`; on clamp also `::warning title=Agent wall-clock clamped::...` naming the tier, the ceiling and the job cap.
- Reasons: `input claude-timeout-minutes`; `auto: <TURNS> turns`; `auto: <TURNS> turns, clamped to job cap`; `auto: no turn budget` when `TURNS` is empty/non-integer.

- [ ] **Step 1: Write the failing test** — `tests/run-agent-wallclock-tests.sh`, modelled on `tests/run-agent-timeout-tests.sh` (same `pass`/`fail`/`assert_eq`/`field` helpers, `unset GITHUB_OUTPUT`, exit 1 on any failure). Cases (`run` = invoke the script with the given env, capture stdout and exit code):

```bash
# auto tiers, job cap 60 (ceiling 55, no clamp)
assert_eq "50 turns → 10"   10 "$(field "$(run TURNS=50  CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)" minutes)"
assert_eq "80 turns → 20"   20 "$(field "$(run TURNS=80  CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)" minutes)"
assert_eq "120 turns → 30"  30 "$(field "$(run TURNS=120 CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)" minutes)"
assert_eq "160 turns → 40"  40 "$(field "$(run TURNS=160 CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)" minutes)"
assert_eq "70 turns → 20"   20 "$(field "$(run TURNS=70  CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)" minutes)"
assert_eq "empty turns → 10" 10 "$(field "$(run TURNS=   CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)" minutes)"
assert_eq "empty turns reason" "auto: no turn budget" "$(field "$(run TURNS= CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=60)" reason)"
# clamp at default job cap 30 → ceiling 25
out=$(run TURNS=160 CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=30)
assert_eq "160 turns clamped to 25" 25 "$(field "$out" minutes)"
assert_eq "clamp reason" "auto: 160 turns, clamped to job cap" "$(field "$out" reason)"
# assert stdout contains '::warning title=Agent wall-clock clamped::'
assert_eq "tiny job cap → 1" 1 "$(field "$(run TURNS=50 CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=3)" minutes)"
# explicit input wins, unclamped
assert_eq "explicit 55 kept"     55 "$(field "$(run TURNS=160 CLAUDE_TIMEOUT_MINUTES=55 JOB_TIMEOUT_MINUTES=60)" minutes)"
assert_eq "explicit 90 unclamped" 90 "$(field "$(run TURNS=50 CLAUDE_TIMEOUT_MINUTES=90 JOB_TIMEOUT_MINUTES=60)" minutes)"
assert_eq "explicit reason" "input claude-timeout-minutes" "$(field "$(run TURNS=50 CLAUDE_TIMEOUT_MINUTES=12 JOB_TIMEOUT_MINUTES=60)" reason)"
# notice always printed: stdout contains '::notice title=Agent budget::120 turns, 30-minute wall-clock cap'
# GITHUB_OUTPUT gets minutes= and reason= lines when set
# usage errors → exit 2
assert_eq "missing CLAUDE_TIMEOUT_MINUTES" 2 "$(exit_code JOB_TIMEOUT_MINUTES=30)"
assert_eq "missing JOB_TIMEOUT_MINUTES"    2 "$(exit_code CLAUDE_TIMEOUT_MINUTES=0)"
assert_eq "octal-looking input"            2 "$(exit_code CLAUDE_TIMEOUT_MINUTES=08 JOB_TIMEOUT_MINUTES=30)"
assert_eq "job cap 0"                      2 "$(exit_code CLAUDE_TIMEOUT_MINUTES=0 JOB_TIMEOUT_MINUTES=0)"
```

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run-agent-wallclock-tests.sh`
Expected: FAIL (script does not exist).

- [ ] **Step 3: Implement `scripts/classify-agent-timeout.sh`** per the Interfaces block and the Global Constraints tier table. Header comment explains #311 (budgets were unlinked) and that an explicit input wins, like classify-turns.sh's label override. Small functions: `tier_minutes <turns>`, `emit <minutes> <reason>`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `bash tests/run-agent-wallclock-tests.sh && shellcheck -x scripts/classify-agent-timeout.sh tests/run-agent-wallclock-tests.sh`
Expected: all ✓, exit 0, no shellcheck findings.

- [ ] **Step 5: Commit**

```bash
git add scripts/classify-agent-timeout.sh tests/run-agent-wallclock-tests.sh
git commit -m "feat(pipeline): derive the agent wall-clock cap from the turn budget (#311)"
```

### Task 2: Wire the effective cap into `agent-implement.yml`

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-script-tests.sh`

- Modify: `.github/workflows/agent-implement.yml`
- Modify: `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: `scripts/classify-agent-timeout.sh` (Task 1), outputs `minutes`, `reason`.
- Produces: step `id: wallclock`; implement job output `agent-timeout-minutes`.

- [ ] **Step 1: Write the failing test** — in `tests/run-script-tests.sh`, in the `#567` block (~line 5570), replace the assertion on `AGENT_TIMEOUT_MINUTES: ${{ inputs.claude-timeout-minutes }}` and add the #311 assertions (same `assert_contains` style, `# shellcheck disable=SC2016` already in scope):

```bash
assert_contains "$gate535" 'AGENT_TIMEOUT_MINUTES: ${{ needs.implement.outputs.agent-timeout-minutes }}' \
  "the detector gets the effective cap through env (#311)"
assert_not_contains "$gate535" 'AGENT_TIMEOUT_MINUTES: ${{ inputs.claude-timeout-minutes }}' \
  "the detector never sees the raw 0 = auto input (#311)"
assert_contains "$wf567" 'run: bash .claude-pipeline/scripts/classify-agent-timeout.sh' \
  "implement derives the wall-clock cap (#311)"
assert_contains "$wf567" 'agent-timeout-minutes: ${{ steps.wallclock.outputs.minutes }}' \
  "the effective cap is a trusted implement output (#311)"
# both agent steps use it — count exactly 2 occurrences:
#   'timeout-minutes: ${{ fromJSON(steps.wallclock.outputs.minutes) }}'
# and zero occurrences of 'timeout-minutes: ${{ inputs.claude-timeout-minutes }}'
```

If `assert_not_contains` does not exist in the file, use the existing negative-assertion helper there (grep for `not_contains`/`assert_absent`); do not add a second helper with the same meaning.

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -20`
Expected: the #311 assertions fail.

- [ ] **Step 3: Edit `agent-implement.yml`**
  - Input `claude-timeout-minutes` (`:83-94`): `default: 0`; description says `0` (default) derives the cap from the turn budget (tier table above, clamped to `timeout-minutes − 5`), a positive value is used as-is, and keeps the "keep it below `timeout-minutes`" advice for explicit values.
  - After `Triage turns` (`:798-806`) and **before `Mark the agent step reached` (`id: agent_reached`, `:853`)** — so any run the gate treats as agent-eligible already has the output — add step `Triage wall-clock cap`, `id: wallclock`, **no `if:`**, env `TURNS: ${{ steps.triage_turns.outputs.turns }}`, `CLAUDE_TIMEOUT_MINUTES: ${{ inputs.claude-timeout-minutes }}`, `JOB_TIMEOUT_MINUTES: ${{ inputs.timeout-minutes }}`, `run: bash .claude-pipeline/scripts/classify-agent-timeout.sh`.
  - `Run Claude Code` (`:900`) and `Run Claude Agent SDK` (`:972`): `timeout-minutes: ${{ fromJSON(steps.wallclock.outputs.minutes) }}`. Update the comment above `:900` to say the cap now comes from `wallclock` (#311).
  - Implement job `outputs:` (next to `agent-started-at`, under the "Trusted" comment): `agent-timeout-minutes: ${{ steps.wallclock.outputs.minutes }}`.
  - Gate step `Detect an agent wall-clock timeout` (`:1494`): `AGENT_TIMEOUT_MINUTES: ${{ needs.implement.outputs.agent-timeout-minutes }}`.

- [ ] **Step 4: Run tests and lint to verify they pass**

Run: `actionlint .github/workflows/agent-implement.yml && bash tests/run-all.sh`
Expected: actionlint silent; all suites pass.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/agent-implement.yml tests/run-script-tests.sh
git commit -m "feat(pipeline): scale the agent step's wall-clock cap with its turn budget (#311)"
```

### Task 3: Document the linked budgets

**Files:** `docs/COMMAND-CHEATSHEET.md`, `CHANGELOG.md`

- Modify: `docs/COMMAND-CHEATSHEET.md`
- Modify: `CHANGELOG.md`

**Interfaces:**
- Consumes: tier table and `0` = auto semantics (Tasks 1–2).
- Produces: nothing.

- [ ] **Step 1: Edit the Duration row** (`docs/COMMAND-CHEATSHEET.md:239`): compare against the wall-clock cap, which by default follows the turn budget (50/80/120/160 turns → 10/20/30/40 min, clamped below the job's `timeout-minutes`); an explicit `claude-timeout-minutes` overrides it; the run log's `Agent budget` notice shows the pairing.

- [ ] **Step 2: Changelog entry.** Under `## [Unreleased]` at the top of `CHANGELOG.md` (create that heading above the newest release if it is absent), add a `### Changed` section with:

```markdown
- **pipeline:** `claude-timeout-minutes` now defaults to `0` (auto): the agent
  step's wall-clock cap follows the turn budget (50/80/120/160 turns →
  10/20/30/40 minutes), clamped to 5 minutes below the job's `timeout-minutes`.
  An explicitly set value is used unchanged (#311).
```

- [ ] **Step 3: Verify**

Run: `rg -n "unlinked from the turn budget" docs/ || echo clean` and `bash tests/run-all.sh`
Expected: `clean`; all suites pass.

- [ ] **Step 4: Commit**

```bash
git add docs/COMMAND-CHEATSHEET.md CHANGELOG.md
git commit -m "docs(pipeline): the agent wall-clock cap follows the turn budget (#311)"
```
