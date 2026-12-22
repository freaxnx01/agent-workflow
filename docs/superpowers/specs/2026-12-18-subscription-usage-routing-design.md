# Subscription usage in `/route` — design

Issue: #192. Status: approved by the operator decision of 2026-12-22
([comment](https://github.com/freaxnx01/agent-workflow/issues/192#issuecomment-7945404347)).
This replaces the draft of 2026-12-18, which was blocked on the usage source.

## Problem

`/route` recommends a route, an agent and a model from the shape of the work
only. Weekly Claude subscription usage of 90% with the reset days away gets the
same advice as usage of 5%. The operator can see usage in Claude Code's `/usage`
view, but nothing in `/route` asks for it or acts on it.

## Decisions

- **D1, usage source: option C.** The pipeline gets no automatic usage source.
  The operator reads `/usage` and states the figure; `/route` shows it back.
  Throttling dispatch on usage belongs to freaxnx01/bridge#371.
- **D2, thresholds.** Pressure is `high` at 80% or more used with the reset more
  than 48 hours away, or at 95% or more used whatever the reset.
- **D3, effect.** High pressure prefers OpenCode and does not escalate to Opus.
  It never defers an issue.

D2 and D3 apply to `/route` output only.

## Goals and non-goals

- Goal: `/route` states the usage it was given and adjusts its recommendation
  under high pressure.
- Goal: no reading means exactly today's recommendation.
- Non-goal: `classify-agent.sh`, `classify-task.sh`, the workflows and the
  autopilot. The issue's original wording asks for `classify-task.sh`; D1
  supersedes that.
- Non-goal: reading a credential, calling a usage endpoint, storing a reading.
- Non-goal: Forgejo and Azure DevOps sections. Forgejo offers one local route and
  no model choice; Azure DevOps has no model step.

## Design

### Threshold function

`scripts/lib/usage-pressure.sh` holds the thresholds and one pure function:
`usage_pressure_for <used-percent> <hours-to-reset>` prints `ok`, `high` or
`unknown` and returns 0. The session extracts the two numbers from what the
operator typed. Bash does not parse text such as "resets Jul 31, 10am", because
GNU `date` rejects it and it carries no year.

| Input | Result |
|---|---|
| used at least 95, reset known or empty | `high` |
| used 80 to 94, reset more than 48 h away | `high` |
| used 80 to 94, reset at most 48 h away | `ok` |
| used 80 to 94, reset empty | `unknown` |
| used below 80, reset known or empty | `ok` |
| used empty or malformed | `unknown` |
| reset malformed or negative (a reading from before the reset) | `unknown` |

Decimals are truncated and a trailing `%` on the percentage is accepted.

### `/route`, GitHub section

A new Step 3b sits between the assessment and the route table, because usage
affects the route (Step 4) as well as the model (Step 4b). It runs only for
issues that passed the readiness gate.

- It uses a figure the operator already gave in the session, and otherwise asks
  once. No answer, or "skip", is `unknown`.
- Under `high`:
  - Small or mechanical work goes to `/gh:implement` with OpenCode rather than
    `/gh:assign <N> claude`.
  - `model:opus` is not recommended; `model:sonnet` takes its place.
  - The Step 4b caveat no longer moves work to Claude unless it is ambiguous,
    high-stakes or a large refactor.
- Unchanged under `high`: ambiguous, high-stakes and large-refactor work stays on
  Claude; the check that the repo can run OpenCode still falls back to Claude
  Sonnet; work that needs the operator's machine stays on `/work`; an `agent:*`
  or `model:*` label already on the issue wins.
- Under `ok` or `unknown` nothing changes.
- Step 5 always prints a usage line.

## Approaches considered

- **A. OAuth usage endpoint.** Automatic, but sends the subscription credential
  to an undocumented endpoint. Rejected by the operator.
- **B. An Actions variable kept by hand.** No credential, but goes stale and
  widens the `@v1` workflow interface. Rejected by the operator.
- **C. The operator states it in `/route`.** Chosen. The unattended lanes stay
  blind to usage, which bridge covers.

## Testing

A Layer-1 runner covers every row of the table, both boundaries included, and
asserts the `/route` text. There is no external source, so no mock is needed.
