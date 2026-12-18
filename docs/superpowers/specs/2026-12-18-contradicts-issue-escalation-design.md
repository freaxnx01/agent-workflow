# Headless enrich escalates assumptions that contradict the issue (#388)

## Problem

Headless `/enrich` hands an issue to `needs-human` on a one-way door, a ⛔
Blocked entry, a `[low]` assumption (unless `--accept-low`), or a `size:l` plan
(`commands/enrich.md:73-81`). Nothing in that list covers an enricher who finds
that **what the issue asks for is wrong**.

On agent-action-sandbox#13 (first live run of #373), the session recorded a
`[med]` assumption saying the issue's premise was false: the issue wanted the
docs to call `dind-smoke.yml` the repo's test gate, but that workflow's header
says it is manual-only and `main` is unprotected. `[med]` is not a trigger, so
the issue was dispatched anyway.

Confidence measures how likely a human is to disagree with a guess. It does not
measure how much the guess matters. A correct "this issue is wrong" is a stop
signal at any confidence.

## Decision

Escalation gets a **category**, not a new threshold.

1. **Explicit tag, written by the enricher.** An assumption that contradicts the
   issue's premise carries `[contradicts-issue]` directly after its confidence
   marker:
   `- **A2** [med] [contradicts-issue] …`. The ⛔ marker is the precedent: the
   marker is set when the entry is written, not classified afterwards.
   Already-enriched issues need no reclassification, because a re-run strips the
   old Assumptions block (`scripts/lib/enrich-body.sh:46-53`) and writes a new
   one.
2. **One owner: `commands/enrich.md`.** The enricher already applies
   `needs-human` itself (`commands/enrich.md:84-95`). The driver already refuses
   to dispatch an issue that carries it (`scripts/autopilot.sh:373-376`). So
   `scripts/autopilot.sh` does not change.
3. **A deterministic gate for the marker-based triggers.**
   `scripts/lib/assumptions-gate.sh` exposes `assumptions_escalations
   <accept-low>`. It reads an Assumptions block on stdin and prints one
   `<id> <reason>` line for each entry that must escalate:
   - `blocked` for ⛔
   - `contradicts-issue` for the new tag, at any confidence and whatever the
     accept-low setting
   - `low` for `[low]`, only when accept-low is `no`

   Headless mode runs the gate on the Assumptions entries before Step 6. Any
   output means escalate. The gate **only adds** escalations: an empty result
   never overrides an entry the run can see is a one-way door, Blocked, `[low]`
   or a contradiction, even with its marker out of position
   (`commands/enrich.md:1106` allows "⛔ or similar"). This gives the routing a
   fixture-testable floor without making the existing triggers fail-open.
4. **`--accept-low` does not loosen the new category.** A contradiction is not a
   confidence level.
5. **Attended quick mode is unchanged.** It writes the tag and shows the entry
   like any other entry, and routes nothing.

### Gate contract

- An entry is a list line whose head is `- **A<n>**`. A ⛔ may come before the
  id.
- Markers are the ⛔ before the id, plus the run of `[...]` / ⛔ tokens directly
  after it. Evidence prose later on the line, or on continuation lines, is not
  read, so an entry that *quotes* `[low]` does not escalate.
- Lines inside fenced blocks are ignored.
- Return value: 0 with the lines on stdout (empty output means no escalation),
  or 2 if `<accept-low>` is not exactly `yes` or `no`.

## Acceptance Criteria

- A headless enrich whose Assumptions block contains a contradiction of the
  issue's premise applies `needs-human` and withholds `ai-implement`, at any
  confidence.
- `commands/enrich.md` defines the category with an example.
- A fixture test reproduces the sandbox#13 shape: `[med]` + contradiction →
  escalated.
- Attended quick mode is unchanged.

## Out of scope

- Settling #252. This change records one concrete data point for it: async
  review of an Assumptions block is not enough when an entry says the issue
  itself is wrong.
- `scripts/autopilot.sh`, which already stops on `needs-human`.
- Moving the one-way-door or `size:l` decisions into the gate. A one-way door is
  already recorded as a ⛔ entry. `size:l` is measured by Step 5.6.
