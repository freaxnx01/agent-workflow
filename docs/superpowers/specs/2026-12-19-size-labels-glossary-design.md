# Size labels: glossary definition and the remainder of #578 (design)

## Background

#578 asked for the issue-size labels to be defined centrally in agent-workflow:
a `sizing` category in `scripts/ensure-issue-labels.sh`, a definition in
`docs/glossary.md`, and `/enrich` setting the size.

#694 has since shipped most of it, in a different shape
(`docs/superpowers/specs/2026-12-07-enrich-size-labels-design.md`, "Relation to #578"):

- Three lowercase labels `size:s`, `size:m`, `size:l`, with no `size:xl`. Bridge's
  `sizeRank` (`internal/dispatch/order.go`) is the only consumer and knows exactly
  those three. `size:l` now carries #578's `size:XL` meaning: split before dispatch.
- Colours, descriptions and thresholds live in `scripts/lib/plan-size.sh`, and
  `scripts/ensure-issue-labels.sh` creates the labels (`sizing` category).
- `/enrich` Step 5.6 (`commands/enrich.md`) measures the plan and writes exactly
  one size label.

According to the #694 spec, #578 stays open for three things:

1. The glossary definition.
2. Whether the size should feed the turn budget (`scripts/classify-turns.sh`).
3. Tidying the hand-made `size:S/M/L/XL` labels in `freaxnx01/game-rhyflitzer`.

## Scope

In scope:

- (1) A `## Size label` entry in `docs/glossary.md`, pinned by a Layer-1 doc test.
- (2) A decision, recorded in that entry: the size stays informational for the turn budget.

Out of scope for the pipeline:

- (3) The game-rhyflitzer tidy. It mutates another repository's issue labels, so it
  is a ⛔ one-way door that a human must resolve (see below). The implement run's
  token is scoped to agent-workflow and could not do it anyway.

## Design

### Glossary entry

Add `## Size label` at the end of `docs/glossary.md`, after `## SDLC`, so the
entries stay in alphabetical order. The entry states:

- The three labels and what each means. `size:l` means "split before dispatch".
- **Who sets it:** `/enrich` Step 5.6, measured from the committed plan's task and
  file counts. A human may still set or override it by hand.
- **Who reads it:** bridge's dispatch ladder (`sizeRank`), which lowercases the
  name and counts an unlabelled issue as `m`.
- **Why there is no `xl`:** `sizeRank` would rank it as `m`, ahead of `size:l`.
- **Not a turn budget:** `classify-turns.sh` counts the plan's task headings itself
  and takes an explicit `turns:<N>` override, so the size does not feed it.
- **Thresholds:** stated by reference to `scripts/lib/plan-size.sh` only. Copying the
  numbers would add a third place to keep in sync, after `plan-size.sh` and
  `commands/enrich.md`'s Step 5.6 table.

### Doc test

Add `tests/run-glossary-size-doc-tests.sh`, which `tests/run-all.sh` discovers by its
`run-*-tests.sh` name. It extracts the `## Size label` section and asserts that it:

- names `size:s`, `size:m` and `size:l`
- names `scripts/lib/plan-size.sh`
- says `split before dispatch`
- mentions `classify-turns.sh`
- contains no `size:xl` except inside the sentence that explains why it does not exist

The last check is kept simple: the section must contain the literal phrase `no \`size:xl\``.

### Turn budget: stays informational

`classify-turns.sh` stage 2 counts `## Task` / `### Task` headings under
`## Implementation Plan`, and `plan_task_count` in `plan-size.sh` reads the same
heading contract ("Same heading contract as classify-turns.sh"). Size is a function
of that task count plus a file count. Feeding it into the budget would count the
same signal twice and add a third override path next to `turns:<N>`.

## Open decision: game-rhyflitzer (⛔ for a human)

Measured on 2026-12-19:

- GitHub label names are case-insensitive. `gh api repos/freaxnx01/game-rhyflitzer/labels/size:s`
  returns `size:S`. So `ensure-issue-labels.sh` reports `present` there and keeps the
  game-specific descriptions, including "a new 3D model".
- Bridge's `sizeRank` lowercases (`strings.ToLower`), so `size:S/M/L` already rank
  correctly.
- `size:XL` is on 21 issues (S 129, M 140, L 83, all states). `sizeRank` does not
  match it and falls through to `m`. Those 21 epic-sized issues therefore rank
  ahead of `size:L`, the wrong way round.
- These are human estimates, not plan measurements. Relabelling them changes what
  the labels mean.

A human has to choose between:

- relabelling the 21 `size:XL` issues to `size:L` and deleting `size:XL`
  (irreversible: the label is removed from the issues),
- keeping `size:XL` and accepting that it ranks wrongly,
- re-describing `size:S/M/L` to the generic text from `plan-size.sh` (cosmetic and
  reversible).
