# Size an Azure DevOps run from the inline plan first (#1056)

## Problem

`classify_issue` (`scripts/implement-azdo.sh`) asks `plan_body_for_classify` for
a plan pointer first, and looks for an inline `## Implementation Plan` only when
that fails. `azdo_plan_pointer` returns the first `docs/…plans/….md` path
**anywhere** in the description. A Markdown work item that carries its own plan
and mentions an older one in another section is sized from the older one.

Measured on `main` at `1c1ee89`, with a 6-task inline plan and the older path in
`## Consequences`:

| Pointed-to plan | Turns now | Turns expected |
|---|---|---|
| one `## Task 1` heading | 50 | 160 |
| only `### Task A.1` style headings | 120 | 160 |

The issue reports 50 for the second row. Since #297, `classify-turns.sh` gives a
plan without countable headings 120 turns, so that row is now less bad, but it
is still sized from the wrong file.

## Goals

- A body with an inline `## Implementation Plan` is sized from that body.
- A body without one is sized from the pointed-to file, as today (ADR-017).

## Non-goals

- Counting `### Task A.1` headings in `classify-turns.sh`.
- Changing which path `azdo_plan_pointer` picks.
- Changing the agent prompt or `classify-agent.sh`.

## Approaches

1. **Check the inline heading first (chosen).** Reorder the branches of
   `classify_issue`. The test is the one `classify-turns.sh` uses itself, so the
   two scripts cannot disagree about whether a plan is present.
2. Look for the pointer only inside `## Spec` / `## Spec & Plan`. Rejected: it
   needs section parsing for both HTML and Markdown, and a plan path linked in
   that section would still beat the inline plan.

## Design

`classify_issue` decides in this order:

1. `ISSUE_BODY` has a line starting with `## Implementation Plan`
   (case-insensitive): run `classify-turns.sh` on the inherited body. No suffix.
2. `plan_body_for_classify` succeeds: inject the pointed-to plan into that call.
3. Otherwise: the unplanned default, with the reason as a suffix.

A `turns:<N>` tag still wins over all three, inside `classify-turns.sh`.

This reverses one bullet of ADR-025, "A pointer still wins", which was a
deliberate choice: the committed file was considered the source of truth. The
agent is given the work item body, though, so the inline plan is the one it
implements. ADR-025 gets a dated amendment.

## Testing

`tests/run-implement-azdo-tests.sh`:

- `classify_issue_PointerWinsOverInline` pins the reversed behaviour and is
  replaced by an inline-wins case.
- New: the path is mentioned in a section before the inline plan.
- The HTML pointer cases stay unchanged and cover ADR-017 items.

## Acceptance criteria

- [ ] A Markdown body with an inline `## Implementation Plan` of N tasks and a
      plan path in another section gets the tier for N tasks, whether the path
      comes before or after the plan.
- [ ] An HTML body with only a plan pointer is still sized from that file.
- [ ] Both are covered in `tests/run-implement-azdo-tests.sh`.
- [ ] ADR-025 records that the inline plan now wins.
