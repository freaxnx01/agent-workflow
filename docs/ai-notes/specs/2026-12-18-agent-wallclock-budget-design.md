# Agent wall-clock cap scales with the turn budget — Design

**Issue:** #311 · **Status:** approved (quick mode, headless)

## Problem

`classify-turns.sh` sizes the agent's turn budget from the plan (50 / 80 / 120 /
160), but the wall-clock cap on the agent step is `inputs.claude-timeout-minutes`,
default **10**, regardless of that budget (`agent-implement.yml:83-94`, used at
`:900` and `:972`). A 120-turn budget cannot be spent in 10 minutes:
BI-ArchiveUploader#322 used 46 of 120 turns and was killed at 10m14s.

## What is already fixed (#567)

Proposals 2–4 of #311 are covered by #567 (closed 2026-12-07):

- A killed agent step is detected in the gate (`scripts/detect-agent-timeout.sh`,
  `agent-implement.yml:1482-1495`) and reported as `error_agent_timeout`, never
  `success`, with the elapsed time as the duration.
- The gate's PR lookup runs on a timeout (`agent-implement.yml:1603`), so the
  report links and grades the pushed PR (`ai:partial`).
- Review on a timed-out run was deliberately *not* added — #567's design point 6
  keeps the PR draft for a human (`docs/superpowers/specs/2026-10-26-agent-timeout-report-design.md`).

So this design covers **proposal 1 only**: derive the wall-clock cap from the
same signal as the turn budget, and print the pairing in the run log.

## Goals / non-goals

- Goal: a consumer that does not set `claude-timeout-minutes` gets a cap that
  grows with the turn budget.
- Goal: the run log states the turn budget and wall-clock cap side by side, and
  warns when the cap had to be clamped below its tier.
- Non-goal: changing an explicitly set `claude-timeout-minutes` — a consumer who
  set it keeps exactly that value (this repo's own `agent.yml:98` sets 55).
- Non-goal: changing the job-level `timeout-minutes` default (30).
- Non-goal: OpenCode — `Run OpenCode` has no step-level cap.
- Non-goal: running review on a timed-out run (#567 decided against it).

## Approaches

1. **`0` = auto default, explicit value wins (chosen).** The input default
   becomes `0`. A new pre-agent step computes the effective cap: an explicit
   positive input is used verbatim; `0` derives it from the turn tier, clamped
   below the job cap. Mirrors classify-turns.sh's "label overrides heuristic".
2. **Floor semantics** — effective = max(input, tier). Rejected: it silently
   lengthens runs for consumers who set a short cap on purpose.
3. **Log the mismatch only.** Rejected: makes the problem visible but leaves
   every planned 4+ task run killed at 10 minutes.

## Design

### `scripts/classify-agent-timeout.sh` (new)

Pure arithmetic over env, no `gh`, so it runs on every path including
`stub-claude` and the step expressions always have a value.

- Env: `TURNS` (may be empty), `CLAUDE_TIMEOUT_MINUTES` (required, integer ≥ 0),
  `JOB_TIMEOUT_MINUTES` (required, integer ≥ 1). Exit 2 on missing/invalid.
- `CLAUDE_TIMEOUT_MINUTES > 0` → `minutes` = that value,
  `reason` = `input claude-timeout-minutes`. No clamp (unchanged behaviour).
- `CLAUDE_TIMEOUT_MINUTES == 0` → tier from `TURNS`:
  empty / non-integer / ≤ 50 → 10; ≤ 80 → 20; ≤ 120 → 30; else 40.
  Ceiling = `JOB_TIMEOUT_MINUTES − 5`, minimum 1. Tier above ceiling →
  `minutes` = ceiling and a `::warning` naming tier, ceiling and the job cap.
  `reason` = `auto: <TURNS> turns` (plus `, clamped to job cap` when clamped).
- Always prints `::notice title=Agent budget::<TURNS> turns, <minutes>-minute
  wall-clock cap (<reason>)`.
- Outputs `minutes=` and `reason=` to `$GITHUB_OUTPUT`, and to stdout.

### `agent-implement.yml`

- `claude-timeout-minutes` default `10` → `0`; description documents `0` = auto
  and the tier table.
- New step `Triage wall-clock cap` (`id: wallclock`) right after `Triage turns`,
  no `if:`, env `TURNS`, `CLAUDE_TIMEOUT_MINUTES`, `JOB_TIMEOUT_MINUTES`.
- `Run Claude Code` and `Run Claude Agent SDK`:
  `timeout-minutes: ${{ fromJSON(steps.wallclock.outputs.minutes) }}`.
- New trusted implement output `agent-timeout-minutes` (computed pre-agent).
- Gate `Detect an agent wall-clock timeout`:
  `AGENT_TIMEOUT_MINUTES: ${{ needs.implement.outputs.agent-timeout-minutes }}`
  so detection and the report's "N-minute cap" use the effective value.

### Docs

`docs/COMMAND-CHEATSHEET.md:239` — the Duration row stops calling the cap
"unlinked from the turn budget".

## Constraints

- Auto cap stays below the job cap so the agent step trips first and the gate
  still reports (existing rule, `agent-implement.yml:92-93`).
- `detect-agent-timeout.sh` rejects a cap of 0 (`is_cap`), so the gate must get
  the effective value, never the raw `0` input.

## Left to the builder

Exact wording of the notice/warning and the input description.
