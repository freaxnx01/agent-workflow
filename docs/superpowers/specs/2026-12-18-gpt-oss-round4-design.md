# Record the gpt-oss-120b zero-output failure as Round 4 — design

**Issue:** #167 · **Date:** 2026-12-18 · **Scope:** docs only (`docs/model-comparison.md`)

## Context

Issue #167 (filed 2026-07-26) asked to stop recommending `gpt-oss-120b`. Most of that has
landed since, in #294 (2026-09-03):

- `docs/model-comparison.md:122-128` has a *Retired models* section that retires
  `gpt-oss-120b` because it shipped 2 of 10 runs fleet-wide.
- The CRUD row of the selection policy (`docs/model-comparison.md:135`) and of `/route`
  (`commands/route.md:87`, the file the issue calls `commands/gh/route.md`) now recommend
  `model:minimax-m2`.
- `docs/CONSUMER-SETUP.md:546` strikes through the label.

Still missing, and still worth having:

1. The **head-to-head evidence** the issue reports has no Round entry, so the doc has
   nothing to show for the 2026-07-26 failure.
2. The **failure class** (a model that resolves and bills but never drives opencode's
   agent loop) isn't named anywhere. The tool-use failure list
   (`docs/model-comparison.md:112-118`) covers "no tool endpoint" and "malformed tool
   calls", not "no output at all".
3. The CRUD row says "see the fleet note **below**", but *Retired models*
   (`:122`) sits **above** the table.

## Design

### 1. Round 4 section

A new `## Round 4` section goes directly above `## Round 3` (`:33`). The file is
newest-first, which is why Round 3 sits above Round 2. It carries:

- the date (2026-07-26), the stack (static site, vanilla JS), and provenance:
  `freaxnx01/freaxnx01.github.io` issue #10 and workflow runs 30218277684 / 30218971014;
- the task: a `/` keyboard shortcut in `games/filter.js`, single file, explicit AC.
  This is the first round that isn't a .NET CRUD endpoint;
- the issue's two-row table (turns, output tokens, cost, result);
- findings:
  - gpt-oss-120b failed twice, with and without the 402 credit ceiling, so credits don't
    explain it;
  - zero output tokens means an agent-loop incompatibility, not a capability gap;
  - glm-flash in Round 2 (`:91`) is a similar no-edit outcome, though it did print an
    intro;
  - the regression's cause (opencode version, OpenRouter serving, prompt shape) was not
    investigated;
  - the model was retired later on fleet data (link to *Retired models*).

### 2. Failure-mode bullet

Add a third bullet to the Key findings #3 failure list (after the `codestral` bullet,
`:117`). It says that resolving the model and billing, then ending with zero output and
no edits, is a third failure mode. Name gpt-oss-120b (Round 4) as the example. Cheap
models seem prone to it, so one benchmark pass is not enough to admit a model.

### 3. Pointer direction fix

`:135`: "see the fleet note below" → "see [Retired models](#retired-models) above". <!-- markdownlint-disable-line MD051 -- verbatim quote of the replacement text for another document -->

## Non-goals

- No change to `commands/route.md`, `CONSUMER-SETUP.md` or `scripts/classify-task.sh`:
  all three already reflect the retirement.
- The Bugfix row (`:137`) stays on the repo `default-model` rather than switching to
  `minimax-m2`. The fleet default is now `glm` (15 of 18 shipped,
  `docs/CONSUMER-SETUP.md:547`), which is newer evidence than the issue's.
- No download of the `opencode-raw-output` artifacts, and no root-causing the
  regression.
- `docs/TODO.md:136-148` (the GLM evaluation) stays open. It is separate work.
- No `CHANGELOG.md` edit, because git-cliff generates it.

## Acceptance

- `docs/model-comparison.md` has a `## Round 4` section above `## Round 3`, with the
  provenance links, the two-row table and the findings above.
- Key findings #3 lists the zero-output failure mode.
- The CRUD row links to `#retired-models` and says "above".
- `pre-commit run markdownlint-cli2 --files docs/model-comparison.md` passes (or
  `just lint`).
